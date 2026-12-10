#pragma once
#include <Arduino.h>
#include <freertos/FreeRTOS.h>
#include <freertos/semphr.h>
#include "config.h"

enum NetMode : uint8_t {
  NET_CONNECTING = 0,
  NET_WIFI_OK,
  NET_PORTAL_AP,
  NET_OFFLINE
};

enum LinkSource : uint8_t {
  LINK_NONE = 0,
  LINK_WIFI,
  LINK_USB
};

struct UsageAppEntry {
  BrandId brand = BRAND_GEMINI;
  uint64_t tokens = 0;
  uint8_t pct = 0;
};

struct IslandState {
  // Synced from Mac AINotchIsland (or local preview)
  SkinId skin = SKIN_SILVER_COFFEE;
  MoodId mood = MOOD_IDLE;
  uint16_t redCount = 0;
  uint16_t yellowCount = 0;
  uint16_t greenCount = 0;
  char activeApp[32] = "";
  char redApps[36] = "";
  char yellowApps[36] = "";
  char greenApps[36] = "";
  uint32_t pokeNonce = 0;
  uint32_t lastRemotePoke = 0;
  SkinId lastRemoteSkin = SKIN_COUNT;
  MoodId lastRemoteMood = MOOD_COUNT;
  uint32_t lastSyncMs = 0;
  LinkSource linkSource = LINK_NONE;

  // Live daily Token usage & per-platform quotas synced from Mac LocalUsageMonitor
  uint64_t usageTotalTokens = 0;
  uint32_t usageCostCents = 0;
  uint64_t usageDailyBudget = 0;
  int16_t  codex5hPct = -1; // -1 if unavailable, 0..100 otherwise
  uint8_t  usageAppCount = 0;
  UsageAppEntry usageApps[4];

  // Local on-device demo preview (double-click BOOT cycles working/done/attention/idle)
  bool localPreviewActive = false;
  MoodId localPreviewMood = MOOD_IDLE;

  // Network / Portal status
  NetMode netMode = NET_CONNECTING;
  bool hidePortalOverlay = false; // Short-press BOOT in portal mode toggles preview
  char wifiSsid[36] = "";
  char ipStr[20] = "";
  int8_t rssi = 0;
  uint32_t wifiConnectedAtMs = 0;

  // Display preferences (persisted to NVS)
  uint8_t brightness = 245; // 25..255
  bool rotate180 = false;   // Flip portrait 180 deg for 3D-printed case cable routing
  bool configDirty = false;
  bool forcePortalRequested = false;

  // Per-device identity & 1-to-1 owner pairing (prevents multi-Mac collisions on shared WiFi)
  char deviceId[8] = "0000";          // 4-char uppercase hex suffix from ESP32 eFuse MAC
  char deviceName[20] = "AI-0000";    // Unique display & Bonjour instance name
  char mdnsHost[28] = "ainotch";      // Unique hostname: ainotch-xxxx
  char pairCode[8] = "0000";          // 4-digit numeric pairing code (persisted in NVS)
  bool paired = false;                // True once an owner Mac authenticates with pairCode
  uint32_t showPairCodeUntilMs = 0;   // Non-zero when user requested revealing pairCode on screen
  bool resetPairRequested = false;    // Triggered by triple-click BOOT or Web Console

  // Clock offset fallback from Mac epoch if NTP hasn't synced yet
  int64_t macTimeOffsetSec = 0;
  bool hasMacTime = false;
};

class SharedState {
public:
  void begin() {
    mtx_ = xSemaphoreCreateMutex();
  }

  IslandState snapshot() {
    IslandState copy;
    if (mtx_ && xSemaphoreTake(mtx_, pdMS_TO_TICKS(20)) == pdTRUE) {
      copy = state_;
      xSemaphoreGive(mtx_);
    } else {
      copy = state_;
    }
    return copy;
  }

  template <typename Fn>
  void update(Fn fn) {
    if (mtx_ && xSemaphoreTake(mtx_, pdMS_TO_TICKS(50)) == pdTRUE) {
      fn(state_);
      xSemaphoreGive(mtx_);
    }
  }

private:
  SemaphoreHandle_t mtx_ = nullptr;
  IslandState state_;
};

extern SharedState gState;
