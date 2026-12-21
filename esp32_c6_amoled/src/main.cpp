#include <Arduino.h>
#include <esp_ota_ops.h>
#include <esp_partition.h>
#include "config_c6.h"
#include "state_c6.h"
#include "bsp/i2c_bsp.h"
#include "bsp/pmic_c6.h"
#include "bsp/touch_c6.h"
#include "bsp/imu_c6.h"
#include "bsp/audio_c6.h"
#include "assets_c6.h"
#include "net_voice_c6.h"
#include "renderer_c6.h"

I2cMasterBus      gI2cBus(PIN_I2C_SCL, PIN_I2C_SDA, I2C_NUM_0);
PmicC6            gPmic;
TouchCst9217      gTouch;
ImuShakeC6        gImu;
AudioC6           gAudio;
SharedC6State     gState;
AssetsC6          gAssets;
NetVoiceManagerC6 gNetVoice;
RendererC6        gRenderer;
volatile bool     gVoiceStopFlag = false;
volatile bool     gUiBusyFlag = false;
volatile bool     gSerialVerbose = false;
volatile bool     gAudioStreamingActive = false;
volatile bool     gVoiceReplyRenderPending = false;
volatile uint32_t gLastActivityMs = 0;

static constexpr uint32_t kBatteryAutoSleepMs = 150000UL;     // 2.5 min idle on battery -> auto AMOLED off
static constexpr uint32_t kBatteryDeepShutdownMs = 1800000UL; // 30 min Mac offline on battery -> AXP2101 shutdown (<0.05mA)

struct PerfTouchRec {
  uint32_t tMs;
  uint8_t gesture;
  int16_t x;
  int16_t y;
  uint16_t irqToDrawMs;
  uint16_t renderMs;
  uint8_t page;
};

static uint32_t gPerfLoopCount = 0;
static uint32_t gPerfLastLoopMs = 0;
static uint32_t gPerfMaxLoopGapMs = 0;
static uint32_t gPerfMaxRenderMs = 0;
static uint32_t gPerfLastRenderMs = 0;
static PerfTouchRec gPerfLog[8] = {};
static uint8_t gPerfLogHead = 0;
static uint8_t gPerfLogCount = 0;

void printPerfJson(bool resetCounters) {
  C6IslandState s = gState.snapshot();
  Serial.printf("{\"perf\":true,\"upMs\":%lu,\"loops\":%lu,\"maxLoopGapMs\":%lu,"
                "\"lastRenderMs\":%lu,\"maxRenderMs\":%lu,\"frames\":%lu,"
                "\"fontNotFound\":%lu,\"fontCacheMiss\":%lu,\"dmaTimeouts\":%lu,"
                "\"page\":%u,\"portal\":%d,\"irqs\":%lu,\"freeHeap\":%u,\"txFree\":%d,\"rec\":[",
                (unsigned long)millis(), (unsigned long)gPerfLoopCount, (unsigned long)gPerfMaxLoopGapMs,
                (unsigned long)gPerfLastRenderMs, (unsigned long)gPerfMaxRenderMs,
                (unsigned long)gRenderer.frameCount(),
                (unsigned long)(gAssets.font20().notFoundCount() + gAssets.num32().notFoundCount() +
                                gAssets.num44().notFoundCount() + gAssets.num56().notFoundCount()),
                (unsigned long)gAssets.font20().cacheMissCount(),
                (unsigned long)gRenderer.dmaTimeoutCount(),
                (unsigned)s.activePage, s.showPortalOverlay ? 1 : 0,
                (unsigned long)gTouch.irqCount(), (unsigned)ESP.getFreeHeap(),
                Serial.availableForWrite());
  uint8_t n = min<uint8_t>(gPerfLogCount, 8);
  uint8_t start = (gPerfLogHead + 8 - n) & 7;
  for (uint8_t i = 0; i < n; i++) {
    const PerfTouchRec& r = gPerfLog[(start + i) & 7];
    Serial.printf("%s{\"t\":%lu,\"g\":%u,\"x\":%d,\"y\":%d,\"e2e\":%u,\"ren\":%u,\"p\":%u}",
                  (i ? "," : ""), (unsigned long)r.tMs, (unsigned)r.gesture,
                  (int)r.x, (int)r.y, (unsigned)r.irqToDrawMs, (unsigned)r.renderMs, (unsigned)r.page);
  }
  Serial.println("]}");
  if (resetCounters) {
    gPerfLoopCount = 0;
    gPerfMaxLoopGapMs = 0;
    gPerfMaxRenderMs = 0;
    gPerfLogCount = 0;
  }
}

static void netVoiceTask(void* /*param*/) {
  gNetVoice.begin(&gAudio);
  for (;;) {
    gNetVoice.loop();
    vTaskDelay(pdMS_TO_TICKS(18));
  }
}

static void switchToFactoryXiaozhiOta1() {
  const esp_partition_t* ota1 = esp_partition_find_first(
      ESP_PARTITION_TYPE_APP, ESP_PARTITION_SUBTYPE_APP_OTA_1, nullptr);
  if (!ota1) {
    Serial.println("[DualBoot] ota_1 partition not found!");
    return;
  }
  Serial.printf("[DualBoot] Switching boot partition to ota_1 (0x%06x)...\n", (unsigned)ota1->address);
  esp_err_t err = esp_ota_set_boot_partition(ota1);
  if (err == ESP_OK) {
    delay(120);
    esp_restart();
  } else {
    Serial.printf("[DualBoot] esp_ota_set_boot_partition failed: %d\n", (int)err);
  }
}

static void pollPhysicalButtons(uint32_t nowMs) {
  // ==========================================================================
  // 1. RIGHT button: IO10 (GPIO 10) — Voice & Token Master Key
  //    - While listening: press once stops recording immediately & sends to Mac
  //    - Single click: Wake + Start Voice Q&A
  //    - Double click: Wake + Jump straight to Today Token Cockpit + Refresh
  //    - Long press (1.5s): Wake + Mark all completed (green) tasks read on Mac
  // ==========================================================================
  static bool io10Down = false;
  static uint32_t io10DownMs = 0;
  static bool io10Long = false;
  static uint8_t io10Clicks = 0;
  static uint32_t io10ReleaseMs = 0;

  bool p10 = (digitalRead(PIN_BTN_IO10) == LOW);
  if (p10 && !io10Down) {
    gLastActivityMs = nowMs;
    io10Down = true;
    io10DownMs = nowMs;
    io10Long = false;
    // Instant early stop if currently recording voice
    C6IslandState snap = gState.snapshot();
    if (snap.voicePhase == VOICE_LISTENING) {
      gVoiceStopFlag = true;
      io10Long = true; // Consume release so it doesn't re-trigger
      io10Clicks = 0;
      Serial.println("[Button] IO10 pressed while listening -> instant stop");
    }
  } else if (p10 && io10Down) {
    if (!io10Long && (nowMs - io10DownMs >= 1500UL)) {
      io10Long = true;
      io10Clicks = 0;
      Serial.println("[Button] IO10 long press -> Mark all green read");
      gState.update([nowMs](C6IslandState& s) {
        s.screenAsleep = false;
        s.greenCount = 0;
        if (s.redCount == 0 && s.yellowCount == 0) s.mood = MOOD_IDLE;
        // Compact non-green tasks locally for immediate visual feedback
        uint8_t kept = 0;
        for (uint8_t i = 0; i < s.taskCount && i < 3; i++) {
          if (strcmp(s.tasks[i].state, "green") != 0) {
            if (kept != i) s.tasks[kept] = s.tasks[i];
            kept++;
          }
        }
        s.taskCount = kept;
        s.pendingMacAction = MAC_ACT_MARK_GREEN_READ;
        copyUtf8Safe(s.hudToast, sizeof(s.hudToast), "已完成任务已标已读");
        s.hudToastUntilMs = nowMs + 2000UL;
      });
    }
  } else if (!p10 && io10Down) {
    io10Down = false;
    if (!io10Long && (nowMs - io10DownMs >= 30UL)) {
      io10Clicks++;
      io10ReleaseMs = nowMs;
    }
  }

  if (io10Clicks > 0 && !p10 && (io10Clicks >= 2 || (nowMs - io10ReleaseMs >= 260UL))) {
    uint8_t clicks = io10Clicks;
    io10Clicks = 0;
    if (clicks >= 2) {
      Serial.println("[Button] IO10 double click -> Jump to Token Cockpit");
      gState.update([nowMs](C6IslandState& s) {
        s.screenAsleep = false;
        s.showPortalOverlay = false;
        s.dualBootModalOpen = false;
        if (s.voicePhase == VOICE_DONE || s.voicePhase == VOICE_ERROR) s.voicePhase = VOICE_OFF;
        s.activePage = PAGE_TOKENS;
        s.pendingMacAction = MAC_ACT_REFRESH;
        copyUtf8Safe(s.hudToast, sizeof(s.hudToast), "今日 Token 大盘");
        s.hudToastUntilMs = nowMs + 1500UL;
      });
    } else {
      Serial.println("[Button] IO10 single click -> Voice Ask");
      gState.update([](C6IslandState& s) {
        s.screenAsleep = false;
        s.showPortalOverlay = false;
        s.dualBootModalOpen = false;
        if (s.voicePhase == VOICE_OFF || s.voicePhase == VOICE_DONE || s.voicePhase == VOICE_ERROR) {
          s.voicePhase = VOICE_OFF;
          s.voiceTriggerRequested = true;
        }
      });
    }
  }

  // ==========================================================================
  // 2. MIDDLE button: PWR (AXP2101 PEK) — Display & Power Key
  //    - Single click: Toggle AMOLED Sleep / Wake
  //    - Double click: Wake + Cycle 3 brightness levels (35% / 70% / 100%)
  //    - Long press (4s): Native AXP2101 hardware power-off
  // ==========================================================================
  static uint32_t lastPwrPollMs = 0;
  static uint8_t pwrClicks = 0;
  static uint32_t pwrLastClickMs = 0;
  if (!gUiBusyFlag && !gAudioStreamingActive && (nowMs - lastPwrPollMs >= 120UL)) {
    lastPwrPollMs = nowMs;
    if (gPmic.pollPwrShortPress()) {
      gLastActivityMs = nowMs;
      pwrClicks++;
      pwrLastClickMs = nowMs;
    }
  }

  if (pwrClicks > 0 && (pwrClicks >= 2 || (nowMs - pwrLastClickMs >= 420UL))) {
    uint8_t clicks = pwrClicks;
    pwrClicks = 0;
    if (clicks >= 2) {
      C6IslandState snap = gState.snapshot();
      uint8_t nextBri = 70;
      const char* lvlTxt = "屏幕亮度：中 70%";
      if (snap.brightness < 55) {
        nextBri = 70;
        lvlTxt = "屏幕亮度：中 70%";
      } else if (snap.brightness < 88) {
        nextBri = 100;
        lvlTxt = "屏幕亮度：亮 100%";
      } else {
        nextBri = 35;
        lvlTxt = "屏幕亮度：暗 35%";
      }
      Serial.printf("[Button] PWR double click -> Brightness %u%%\n", (unsigned)nextBri);
      gState.update([nextBri, lvlTxt, nowMs](C6IslandState& s) {
        s.screenAsleep = false;
        s.brightness = nextBri;
        s.configDirty = true;
        s.configDirtyMs = nowMs;
        copyUtf8Safe(s.hudToast, sizeof(s.hudToast), lvlTxt);
        s.hudToastUntilMs = nowMs + 1800UL;
      });
    } else {
      bool nowAsleep = false;
      gState.update([&nowAsleep](C6IslandState& s) {
        s.screenAsleep = !s.screenAsleep;
        nowAsleep = s.screenAsleep;
      });
      Serial.printf("[Button] PWR single click -> Screen %s\n", nowAsleep ? "SLEEP" : "WAKE");
    }
  }

  // ==========================================================================
  // 3. LEFT button: BOOT (GPIO 9) — Page / Pet / Setup Key
  //    - Single click: Wake or dismiss overlay, else cycle pages (Home->Tokens->Tasks->Control)
  //    - Double click: Wake + Switch next pet skin + Poke particles (synced to Mac)
  //    - Long press (3s): Wake + Open WiFi Setup Captive Portal
  // ==========================================================================
  static bool bootDown = false;
  static uint32_t bootDownMs = 0;
  static bool bootLong = false;
  static uint8_t bootClicks = 0;
  static uint32_t bootReleaseMs = 0;

  bool pBoot = (digitalRead(PIN_BTN_BOOT) == LOW);
  if (pBoot && !bootDown) {
    gLastActivityMs = nowMs;
    bootDown = true;
    bootDownMs = nowMs;
    bootLong = false;
  } else if (pBoot && bootDown) {
    if (!bootLong && (nowMs - bootDownMs >= 3000UL)) {
      bootLong = true;
      bootClicks = 0;
      Serial.println("[Button] BOOT long press -> WiFi Portal");
      gState.update([](C6IslandState& s) {
        s.screenAsleep = false;
        s.forcePortalRequested = true;
      });
    }
  } else if (!pBoot && bootDown) {
    bootDown = false;
    if (!bootLong && (nowMs - bootDownMs >= 35UL)) {
      bootClicks++;
      bootReleaseMs = nowMs;
    }
  }

  if (bootClicks > 0 && !pBoot && (bootClicks >= 2 || (nowMs - bootReleaseMs >= 260UL))) {
    uint8_t clicks = bootClicks;
    bootClicks = 0;
    if (clicks >= 2) {
      SkinId nextSkin = SKIN_SILVER_COFFEE;
      gState.update([&nextSkin, nowMs](C6IslandState& s) {
        s.screenAsleep = false;
        s.showPortalOverlay = false;
        s.dualBootModalOpen = false;
        if (s.voicePhase == VOICE_DONE || s.voicePhase == VOICE_ERROR) s.voicePhase = VOICE_OFF;
        nextSkin = (SkinId)((s.skin + 1) % SKIN_COUNT);
        s.skin = nextSkin;
        s.activePage = PAGE_HOME;
        s.pokeNonce++;
        s.pokeToastUntilMs = nowMs + 2500UL;
        s.configDirty = true;
        s.configDirtyMs = nowMs;
        s.pendingMacAction = MAC_ACT_SKIN;
        s.pendingMacSkin = nextSkin;
        snprintf(s.hudToast, sizeof(s.hudToast), "已切换：%s", kSkins[nextSkin].displayName);
        s.hudToastUntilMs = nowMs + 1600UL;
      });
      gRenderer.spawnPokeParticles(nextSkin);
      Serial.printf("[Button] BOOT double click -> Skin '%s' + Poke\n", kSkins[nextSkin].id);
    } else {
      Serial.println("[Button] BOOT single click -> Next page / Wake");
      gState.update([](C6IslandState& s) {
        if (s.screenAsleep) {
          s.screenAsleep = false;
        } else if (s.dualBootModalOpen) {
          s.dualBootModalOpen = false;
        } else if (s.approvalModalOpen) {
          if (s.approvalTaskIndex < s.taskCount) {
            const TaskEntry& tk = s.tasks[s.approvalTaskIndex];
            copyUtf8Safe(s.dismissedApprovalKey, sizeof(s.dismissedApprovalKey), tk.key[0] ? tk.key : tk.title);
          }
          s.approvalModalOpen = false;
        } else if (s.showPortalOverlay) {
          s.showPortalOverlay = false;
        } else if (s.voicePhase == VOICE_DONE || s.voicePhase == VOICE_ERROR) {
          s.voicePhase = VOICE_OFF;
        } else {
          s.activePage = (PageId)((s.activePage + 1) % PAGE_COUNT);
        }
      });
    }
  }
}

void setup() {
  // CRITICAL FIX for ESP32-C6 HWCDC (USB Serial/JTAG):
  // Default tx_timeout_ms=100 causes HWCDC::write() to block 20x100ms = 2,000ms (EXACTLY 2s!)
  // whenever USB-C is plugged into a host Mac with no serial monitor draining /dev/cu.usbmodem!
  Serial.setRxBufferSize(4096);
  Serial.setTxBufferSize(2048);
  Serial.setTxTimeoutMs(0);
  Serial.begin(115200);
  delay(200);
  Serial.println("\n=== AINotchIsland ESP32-C6 2.16\" Square AMOLED + Voice Boot ===");

  // Mark ota_0 valid so dual-boot jump to ota_1 (factory XiaoZhi) auto-rolls back cleanly on power cycle!
  esp_ota_mark_app_valid_cancel_rollback();

  Serial.printf("Flash: %u MB, Free Heap: %u KB\n",
                (unsigned)(ESP.getFlashChipSize() / (1024 * 1024)),
                (unsigned)(ESP.getFreeHeap() / 1024));

  pinMode(PIN_BTN_BOOT, INPUT_PULLUP);
  pinMode(PIN_BTN_IO10, INPUT_PULLUP);

  gState.begin();
  gPmic.begin(&gI2cBus, 0x34);
  gAssets.begin();
  gRenderer.begin(&gPmic);
  gTouch.begin(&gI2cBus);
  gImu.begin(&gI2cBus, 0x6B);
  gAudio.begin();
  gLastActivityMs = millis();

  // Launch WiFi + HTTP + Voice task (ESP32-C6 is single-core RISC-V, priority 1 yields smoothly)
  xTaskCreate(netVoiceTask, "net_voice", 10240, nullptr, 1, nullptr);
  Serial.printf("[Boot] Ready! Free Heap after init: %u KB (largest=%u KB)\n",
                (unsigned)(ESP.getFreeHeap() / 1024),
                (unsigned)(heap_caps_get_largest_free_block(MALLOC_CAP_8BIT) / 1024));
}

void loop() {
  uint32_t frameStart = millis();
  if (gPerfLastLoopMs != 0) {
    uint32_t gap = frameStart - gPerfLastLoopMs;
    if (gap > gPerfMaxLoopGapMs) gPerfMaxLoopGapMs = gap;
  }
  gPerfLastLoopMs = frameStart;
  gPerfLoopCount++;

  pollPhysicalButtons(frameStart);

  // Zero-interference audio gate: while ES8311 WAV streaming runs at priority 4 in netVoiceTask,
  // suspend ALL LittleFS Flash reads, QSPI DMA, and PMIC I2C polling so audio is 100% glitch-free!
  if (gAudioStreamingActive) {
    vTaskDelay(pdMS_TO_TICKS(15));
    return;
  }

  C6IslandState snap = gState.snapshot();

  // Handle Dual-Boot switch to original XiaoZhi (ota_1)
  if (snap.switchToXiaozhiRequested) {
    gState.update([](C6IslandState& s) { s.switchToXiaozhiRequested = false; });
    switchToFactoryXiaozhiOta1();
  }

  // Periodic AXP2101 battery & charging refresh every 5s (only while user is idle)
  static uint32_t lastBattMs = 0;
  static bool prevUsbPowered = true;
  if (!gUiBusyFlag && (frameStart - lastBattMs >= 5000UL || lastBattMs == 0)) {
    bool firstPoll = (lastBattMs == 0);
    lastBattMs = frameStart;
    bool present = gPmic.isBatteryConnected();
    int pct = gPmic.getBatteryPercent();
    uint16_t battMv = gPmic.getBattVoltageMv();
    uint16_t vbusMv = gPmic.getVbusVoltageMv();
    bool usbPwr = gPmic.isUsbPowered();
    bool chg = gPmic.isCharging();
    bool chgDone = gPmic.isChargeDone();
    const char* chgStr = gPmic.getChargerStatusStr();
    bool justPluggedUsb = (!firstPoll && !prevUsbPowered && usbPwr);
    prevUsbPowered = usbPwr;

    gState.update([present, pct, battMv, vbusMv, usbPwr, chg, chgDone, chgStr, justPluggedUsb](C6IslandState& s) {
      s.batteryPresent = present;
      s.batteryPct = pct;
      s.batteryMv = battMv;
      s.vbusMv = vbusMv;
      s.isUsbPowered = usbPwr;
      s.isCharging = chg;
      s.isChargeDone = chgDone;
      strncpy(s.chargerStatus, chgStr, sizeof(s.chargerStatus) - 1);
      s.chargerStatus[sizeof(s.chargerStatus) - 1] = '\0';
      if (justPluggedUsb && s.screenAsleep) {
        s.screenAsleep = false;
      }
    });
    if (justPluggedUsb) {
      gLastActivityMs = frameStart;
    }
    snap = gState.snapshot();
  }

  // Smart Battery Power Management (active ONLY when running unplugged on battery!):
  // 1) Auto AMOLED screen-off after 2.5 min idle (tap screen / press button / urgent Mac alert wakes instantly!)
  // 2) Hardware AXP2101 shutdown (<0.05mA) if unattended & Mac offline >30 min OR critical low battery (<3.38V)
  if (!snap.isUsbPowered && snap.batteryPresent && snap.voicePhase == VOICE_OFF && !snap.showPortalOverlay) {
    if (snap.batteryMv > 2500 && snap.batteryMv < 3380 && snap.batteryPct <= 3) {
      Serial.printf("[Power] Critical low battery (%d%%, %umV) -> AXP2101 shutdown\n",
                    snap.batteryPct, (unsigned)snap.batteryMv);
      delay(60);
      gPmic.powerOff();
    }
    if (!snap.screenAsleep && (frameStart - gLastActivityMs >= kBatteryAutoSleepMs)) {
      Serial.println("[Power] Battery idle 2.5m -> auto AMOLED sleep");
      gState.update([](C6IslandState& s) { s.screenAsleep = true; });
      snap.screenAsleep = true;
    } else if (snap.screenAsleep) {
      uint32_t macSilentMs = snap.hasEverSynced ? (frameStart - snap.lastSyncMs) : (frameStart - gLastActivityMs);
      if (macSilentMs >= kBatteryDeepShutdownMs && (frameStart - gLastActivityMs >= kBatteryDeepShutdownMs)) {
        Serial.println("[Power] Unattended on battery >30m -> AXP2101 shutdown (<0.05mA)");
        delay(60);
        gPmic.powerOff();
      }
    }
  }

  // Sync AMOLED hardware sleep/wake power state
  static bool prevScreenAsleep = false;
  bool justWokeScreen = (prevScreenAsleep && !snap.screenAsleep);
  prevScreenAsleep = snap.screenAsleep;
  gRenderer.setScreenPower(!snap.screenAsleep, snap.brightness);

  // Low-power AMOLED sleep loop: skip QSPI rendering, keep CST9217 touch IRQ active for tap-to-wake!
  if (snap.screenAsleep) {
    TouchEvent wakeEv = gTouch.poll(frameStart, snap.rotate180);
    if (wakeEv.gesture == GESTURE_DOWN || wakeEv.gesture == GESTURE_TAP) {
      gLastActivityMs = frameStart;
      gState.update([](C6IslandState& s) { s.screenAsleep = false; });
      return;
    }
    vTaskDelay(pdMS_TO_TICKS(55));
    return;
  }

  // Poll CST9217 capacitive touch (instant GPIO5 IRQ wakeup!)
  bool uiInteraction = false;
  uint32_t tapIrqMs = gTouch.lastIrqMs();
  TouchEvent ev = gTouch.poll(frameStart, snap.rotate180);
  if (ev.gesture != GESTURE_NONE) {
    gLastActivityMs = frameStart;
    if (ev.gesture == GESTURE_DOWN) {
      tapIrqMs = gTouch.lastIrqMs();
    }
    if (gRenderer.handleTouchEvent(ev, frameStart)) {
      uiInteraction = true;
    }
    snap = gState.snapshot();
  }

  bool slidingNow = gRenderer.isSliding(snap);
  gUiBusyFlag = gTouch.isDown() || slidingNow || gRenderer.isDraggingControl();

  // Smart event-driven render: instant redraw on ANY state/touch/button change,
  // zero idle churn -> CPU stays 99% free for instant touch!
  static uint32_t lastRenderMs = 0;
  static uint32_t lastStateSig = 0xFFFFFFFFUL;
  static bool wasToastActive = false;
  static bool wasPokeActive = false;
  static bool wasCoffeeCameo = false;

  bool onHomeVisible = (!snap.showPortalOverlay && !snap.dualBootModalOpen && !snap.approvalModalOpen &&
                        snap.voicePhase == VOICE_OFF && snap.activePage == PAGE_HOME);
  bool toastNow = (frameStart < snap.hudToastUntilMs && snap.hudToast[0] != '\0');
  bool pokeNow = onHomeVisible && (frameStart < snap.pokeToastUntilMs);
  bool coffeeCameoNow = onHomeVisible && !pokeNow && RendererC6::isCoffeePeriodicCameoActive(snap, frameStart);

  uint32_t sig = (uint32_t)snap.activePage
               ^ ((uint32_t)snap.skin << 3)
               ^ ((uint32_t)snap.mood << 6)
               ^ ((uint32_t)snap.voicePhase << 9)
               ^ ((uint32_t)snap.approvalModalOpen << 11)
               ^ ((uint32_t)snap.showPortalOverlay << 12)
               ^ ((uint32_t)snap.dualBootModalOpen << 13)
               ^ ((uint32_t)snap.rotate180 << 14)
               ^ ((uint32_t)snap.shakeToTalk << 15)
               ^ ((uint32_t)snap.brightness << 16)
               ^ ((uint32_t)snap.netMode << 24)
               ^ ((uint32_t)snap.redCount * 17u)
               ^ ((uint32_t)snap.yellowCount * 31u)
               ^ ((uint32_t)snap.greenCount * 53u)
               ^ ((uint32_t)snap.taskCount * 67u)
               ^ ((uint32_t)snap.pokeNonce * 97u)
               ^ ((uint32_t)(snap.todayTokens & 0xFFFFu) << 1)
               ^ ((uint32_t)snap.batteryPct * 131u)
               ^ ((uint32_t)(snap.activePage == PAGE_SETTINGS ? (snap.batteryMv / 20u) : 0u) * 197u)
               ^ ((uint32_t)snap.isCharging << 27)
               ^ ((uint32_t)snap.isChargeDone << 28)
               ^ ((uint32_t)snap.isUsbPowered << 29)
               ^ ((uint32_t)snap.voicePhaseMs * 7u)
               ^ ((uint32_t)snap.hudToastUntilMs);

  bool dirty = uiInteraction || justWokeScreen || gVoiceReplyRenderPending
            || (sig != lastStateSig) || (toastNow != wasToastActive) || (pokeNow != wasPokeActive)
            || (coffeeCameoNow != wasCoffeeCameo);
  bool sliding = slidingNow;
  bool partialFast = !justWokeScreen && !gVoiceReplyRenderPending
                  && (gRenderer.isDraggingSlider() || gRenderer.hasPartialBand());
  bool fullNeeded = justWokeScreen || gVoiceReplyRenderPending
                 || (!partialFast && ((sig != lastStateSig) || (toastNow != wasToastActive) || (pokeNow != wasPokeActive)))
                 || sliding;
  if (!fullNeeded && (pokeNow != wasPokeActive) && onHomeVisible) {
    // Poke ended cleanly on Home -> partial-band pet refresh only (~10ms)
    fullNeeded = false;
  }
  bool petOrVoiceAnim = (snap.voicePhase == VOICE_LISTENING || snap.voicePhase == VOICE_SPEAKING || snap.voicePhase == VOICE_THINKING)
                     || pokeNow
                     || coffeeCameoNow
                     || (onHomeVisible && (gRenderer.hasActiveParticles()
                         || snap.mood == MOOD_WORKING || snap.mood == MOOD_DONE || snap.mood == MOOD_ATTENTION));

  uint32_t renderedDur = 0;
  bool didRender = false;
  // During active voice recording/thinking, throttle pure-RAM 7-bar spectrum animation to 90ms (~1.2ms CPU, zero Flash!)
  uint32_t animIntervalMs = (snap.voicePhase == VOICE_LISTENING || snap.voicePhase == VOICE_SPEAKING) ? 90UL : 32UL;
  if (dirty || sliding) {
    lastRenderMs = frameStart;
    lastStateSig = sig;
    wasToastActive = toastNow;
    wasPokeActive = pokeNow;
    wasCoffeeCameo = coffeeCameoNow;
    renderedDur = gRenderer.renderFrame(snap, frameStart, fullNeeded);
    if (fullNeeded && gVoiceReplyRenderPending) {
      gVoiceReplyRenderPending = false;
    }
    didRender = true;
  } else if (petOrVoiceAnim && (frameStart - lastRenderMs >= animIntervalMs)) {
    lastRenderMs = frameStart;
    renderedDur = gRenderer.renderFrame(snap, frameStart, false);
    didRender = true;
  } else if (frameStart - lastRenderMs >= 15000UL) {
    lastRenderMs = frameStart;
    renderedDur = gRenderer.renderFrame(snap, frameStart, true);
    didRender = true;
  }

  if (didRender) {
    gPerfLastRenderMs = renderedDur;
    if (renderedDur > gPerfMaxRenderMs) gPerfMaxRenderMs = renderedDur;
  }

  // Record in-RAM latency trace for every touch-down / swipe action (zero Serial overhead!)
  if (uiInteraction && (ev.gesture == GESTURE_DOWN || ev.gesture == GESTURE_SWIPE_LEFT || ev.gesture == GESTURE_SWIPE_RIGHT)) {
    uint32_t doneMs = millis();
    uint32_t e2e = (tapIrqMs > 0 && doneMs >= tapIrqMs && (doneMs - tapIrqMs) < 5000UL)
                 ? (doneMs - tapIrqMs)
                 : (doneMs - frameStart);
    PerfTouchRec& rec = gPerfLog[gPerfLogHead];
    rec.tMs = doneMs;
    rec.gesture = (uint8_t)ev.gesture;
    rec.x = ev.x;
    rec.y = ev.y;
    rec.irqToDrawMs = (uint16_t)min<uint32_t>(e2e, 65535UL);
    rec.renderMs = (uint16_t)min<uint32_t>(renderedDur, 65535UL);
    rec.page = (uint8_t)snap.activePage;
    gPerfLogHead = (gPerfLogHead + 1) & 7;
    if (gPerfLogCount < 8) gPerfLogCount++;
  }

  vTaskDelay(pdMS_TO_TICKS(5));
}
