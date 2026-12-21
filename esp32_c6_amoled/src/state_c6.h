#pragma once
#include <Arduino.h>
#include <freertos/FreeRTOS.h>
#include <freertos/semphr.h>
#include "config_c6.h"

// UTF-8 safe string copy: guarantees NUL-termination and NEVER slices a multi-byte Chinese glyph in half
inline void copyUtf8Safe(char* dst, size_t dstSize, const char* src) {
  if (!dst || dstSize == 0) return;
  if (!src) { dst[0] = '\0'; return; }
  size_t maxCopy = dstSize - 1;
  size_t len = 0;
  while (len < maxCopy && src[len] != '\0') {
    uint8_t c = (uint8_t)src[len];
    size_t charLen = 1;
    if ((c & 0x80) == 0x00)      charLen = 1;
    else if ((c & 0xE0) == 0xC0) charLen = 2;
    else if ((c & 0xF0) == 0xE0) charLen = 3;
    else if ((c & 0xF8) == 0xF0) charLen = 4;
    else { len++; continue; } // skip stray invalid continuation byte
    if (len + charLen > maxCopy) break;
    // Verify remaining bytes exist before copying the whole sequence
    bool complete = true;
    for (size_t k = 1; k < charLen; k++) {
      if (src[len + k] == '\0') { complete = false; break; }
    }
    if (!complete) break;
    for (size_t k = 0; k < charLen; k++) {
      dst[len + k] = src[len + k];
    }
    len += charLen;
  }
  dst[len] = '\0';
}

enum NetMode : uint8_t {
  NET_CONNECTING = 0,
  NET_WIFI_OK,
  NET_PORTAL_AP,
  NET_OFFLINE
};

enum PendingMacAction : uint8_t {
  MAC_ACT_NONE = 0,
  MAC_ACT_SKIN,
  MAC_ACT_POKE,
  MAC_ACT_MARK_GREEN_READ,
  MAC_ACT_REFRESH,
  MAC_ACT_APPROVE_TASK,
  MAC_ACT_DENY_TASK,
  MAC_ACT_JUMP_TASK
};

struct UsageAppEntry {
  char id[20] = "";
  char label[24] = "";
  uint64_t tokens = 0;
  uint8_t percent = 0;
  float costUSD = 0.0f;
};

struct TaskEntry {
  char key[80] = "";      // uniqueKey e.g. "claude:abc123" / "antigravity:uuid"
  char app[24] = "";
  char state[12] = "";    // "red", "yellow", "green"
  char title[96] = "";
  char subtitle[80] = ""; // e.g. "等待权限审批 (Bash)"
  uint8_t ctxPercent = 0;
  bool canApprove = false;
};

struct C6IslandState {
  // Core Island sync state
  SkinId skin = SKIN_SILVER_COFFEE;
  MoodId mood = MOOD_IDLE;
  uint16_t redCount = 0;
  uint16_t yellowCount = 0;
  uint16_t greenCount = 0;
  char activeApp[32] = "";
  uint32_t pokeNonce = 0;
  uint32_t lastSyncMs = 0;
  bool hasEverSynced = false;

  // Today Token Usage from Mac LocalUsageMonitor
  uint64_t todayTokens = 0;
  uint64_t todayInTokens = 0;
  uint64_t todayOutTokens = 0;
  uint64_t todayCacheTokens = 0;
  float todayCostUSD = 0.0f;
  uint64_t dailyBudget = 0;
  uint8_t appCount = 0;
  UsageAppEntry apps[4];

  // Top 3 Live Tasks
  uint8_t taskCount = 0;
  TaskEntry tasks[3];

  // Mac Local Voice Server endpoint (auto-synced via /api/state)
  char voiceHost[40] = "";
  uint16_t voicePort = 18923;

  // Voice Overlay State
  VoicePhase voicePhase = VOICE_OFF;
  uint8_t voiceLevel = 0;         // 0..100 mic amplitude meter
  uint32_t voicePhaseMs = 0;
  char voiceHeard[160] = "";
  char voiceReply[320] = "";
  char highlightApp0[20] = "";
  char highlightApp1[20] = "";

  // Navigation & UI overlays
  PageId activePage = PAGE_HOME;
  bool dualBootModalOpen = false;
  bool approvalModalOpen = false;
  uint8_t approvalTaskIndex = 0;
  char dismissedApprovalKey[80] = "";
  bool showPortalOverlay = false;
  bool screenAsleep = false;
  uint32_t pokeToastUntilMs = 0;
  char hudToast[64] = "";
  uint32_t hudToastUntilMs = 0;

  // Network & Identity
  NetMode netMode = NET_CONNECTING;
  char wifiSsid[36] = "";
  char ipStr[20] = "";
  int8_t rssi = 0;
  char deviceId[8] = "0000";
  char deviceName[28] = "AINotch-C6";
  char mdnsHost[28] = "ainotch-c6";
  char apSsid[28] = "AINotch-C6";
  char pairCode[8] = "0000";
  bool pairRequired = true;
  char macName[32] = "";

  // Hardware & Prefs (persisted to NVS)
  uint8_t brightness = 90;        // 20..100 (%)
  bool rotate180 = false;
  bool shakeToTalk = true;
  int batteryPct = 100;
  uint16_t batteryMv = 0;
  uint16_t vbusMv = 0;
  bool batteryPresent = false;
  bool isUsbPowered = true;
  bool isCharging = false;
  bool isChargeDone = false;
  bool wifiModemSleep = false;
  char chargerStatus[10] = "stop";
  bool configDirty = false;
  uint32_t configDirtyMs = 0;
  bool forcePortalRequested = false;

  // Cross-task action triggers
  bool voiceTriggerRequested = false;
  bool switchToXiaozhiRequested = false;
  PendingMacAction pendingMacAction = MAC_ACT_NONE;
  SkinId pendingMacSkin = SKIN_SILVER_COFFEE;
  char pendingTaskKey[80] = "";
  char pendingTaskApp[24] = "";
  char pendingTaskTitle[96] = "";

  // Clock fallback from Mac epoch
  int64_t macTimeOffsetSec = 0;
  bool hasMacTime = false;
};

class SharedC6State {
public:
  void begin() {
    mtx_ = xSemaphoreCreateMutex();
  }

  C6IslandState snapshot() {
    C6IslandState copy;
    if (mtx_ && xSemaphoreTake(mtx_, pdMS_TO_TICKS(30)) == pdTRUE) {
      copy = state_;
      xSemaphoreGive(mtx_);
    } else {
      copy = state_;
    }
    return copy;
  }

  template <typename Fn>
  void update(Fn fn) {
    if (mtx_ && xSemaphoreTake(mtx_, pdMS_TO_TICKS(60)) == pdTRUE) {
      fn(state_);
      xSemaphoreGive(mtx_);
    }
  }

private:
  SemaphoreHandle_t mtx_ = nullptr;
  C6IslandState state_;
};

extern SharedC6State gState;
extern volatile bool gVoiceStopFlag;
extern volatile bool gUiBusyFlag;
extern volatile bool gAudioStreamingActive;
extern volatile bool gVoiceReplyRenderPending;
extern volatile uint32_t gLastActivityMs;
