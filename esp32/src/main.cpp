#include <Arduino.h>
#include "config.h"
#include "state.h"
#include "assets.h"
#include "wifi_portal.h"
#include "renderer.h"

SharedState       gState;
AssetStore        gAssets;
WifiPortalManager gWifiPortal;
IslandRenderer    gRenderer;

// Core 0 task: handles WiFi, Captive Portal, HTTP server, mDNS, NTP, and USB Serial
// so Core 1's 30fps PSRAM screen rendering NEVER stutters!
static void networkTask(void* /*param*/) {
  gWifiPortal.begin();
  for (;;) {
    gWifiPortal.loop();
    vTaskDelay(pdMS_TO_TICKS(5));
  }
}

// Smooth breathing RGB LED on GPIO 48 synchronized to current/preview mood
static void updateMoodRgbLed(const IslandState& st, uint32_t nowMs) {
  float t = nowMs / 1000.0f;
  bool macLinked = (st.linkSource != LINK_NONE) && ((nowMs - st.lastSyncMs) < MAC_LINK_TIMEOUT_MS);
  bool isDemo = st.localPreviewActive;
  MoodId mood = isDemo ? st.localPreviewMood : (macLinked ? st.mood : MOOD_IDLE);
  uint8_t r = 0, g = 0, b = 0;

  if (st.netMode == NET_PORTAL_AP && !st.hidePortalOverlay) {
    float p = 0.25f + 0.75f * (0.5f + 0.5f * sinf(t * 3.0f));
    r = (uint8_t)(8 * p); g = (uint8_t)(24 * p); b = (uint8_t)(52 * p);
  } else if (!macLinked && !isDemo) {
    float p = 0.2f + 0.5f * (0.5f + 0.5f * sinf(t * 1.2f));
    r = (uint8_t)(10 * p); g = (uint8_t)(12 * p); b = (uint8_t)(18 * p);
  } else {
    switch (mood) {
      case MOOD_ATTENTION: {
        float p = 0.2f + 0.8f * (0.5f + 0.5f * sinf(t * 6.5f));
        r = (uint8_t)(64 * p); g = (uint8_t)(6 * p); b = (uint8_t)(8 * p);
        break;
      }
      case MOOD_WORKING: {
        float p = 0.35f + 0.65f * (0.5f + 0.5f * sinf(t * 2.8f));
        r = (uint8_t)(42 * p); g = (uint8_t)(28 * p); b = (uint8_t)(4 * p);
        break;
      }
      case MOOD_DONE: {
        float p = 0.4f + 0.6f * (0.5f + 0.5f * sinf(t * 2.2f));
        r = (uint8_t)(6 * p); g = (uint8_t)(48 * p); b = (uint8_t)(24 * p);
        break;
      }
      case MOOD_IDLE:
      default: {
        float p = 0.25f + 0.5f * (0.5f + 0.5f * sinf(t * 1.4f));
        r = (uint8_t)(14 * p); g = (uint8_t)(16 * p); b = (uint8_t)(24 * p);
        break;
      }
    }
  }
  static uint8_t lastR = 255, lastG = 255, lastB = 255;
  if (r != lastR || g != lastG || b != lastB) {
    lastR = r; lastG = g; lastB = b;
    neopixelWrite(PIN_RGB_LED, r, g, b);
  }
}

// BOOT button (GPIO 0) 4-gesture controller:
// - Single click: exits portal overlay OR reveals 4-digit pair code on screen for 15s
// - Double click: cycles on-device mood preview (working -> done -> attention -> idle -> live)
// - Triple click: resets 4-digit pair code immediately (unbinds old Mac for handing off)
// - Long press (3s): opens/toggles WiFi Setup QR Portal immediately
static void pollBootButton(uint32_t nowMs) {
  static bool wasPressed = false;
  static uint32_t pressStartMs = 0;
  static bool longTriggered = false;
  static uint8_t clickCount = 0;
  static uint32_t lastReleaseMs = 0;

  bool pressed = (digitalRead(PIN_BOOT_BTN) == LOW);
  if (pressed && !wasPressed) {
    wasPressed = true;
    pressStartMs = nowMs;
    longTriggered = false;
  } else if (pressed && wasPressed) {
    if (!longTriggered && (nowMs - pressStartMs) >= 3000UL) {
      longTriggered = true;
      clickCount = 0;
      Serial.println("[Button] Long press -> toggling WiFi Setup Portal");
      gState.update([](IslandState& s) {
        if (s.netMode == NET_PORTAL_AP && !s.hidePortalOverlay) {
          s.hidePortalOverlay = true;
        } else {
          s.forcePortalRequested = true;
          s.hidePortalOverlay = false;
        }
      });
    }
  } else if (!pressed && wasPressed) {
    wasPressed = false;
    if (!longTriggered && (nowMs - pressStartMs) >= 35UL) {
      clickCount++;
      lastReleaseMs = nowMs;
    }
  }

  // Resolve 1 / 2 / 3 clicks after 320ms multi-click window
  if (clickCount > 0 && !pressed && (nowMs - lastReleaseMs >= 320UL || clickCount >= 3)) {
    uint8_t clicks = clickCount;
    clickCount = 0;
    if (clicks >= 3) {
      gState.update([](IslandState& s) {
        s.hidePortalOverlay = true;
        s.resetPairRequested = true;
      });
      Serial.println("[Button] Triple click -> resetting pair code (unbinding owner)");
    } else if (clicks == 2) {
      gState.update([](IslandState& s) {
        s.hidePortalOverlay = true;
        if (!s.localPreviewActive) {
          s.localPreviewActive = true;
          s.localPreviewMood = MOOD_WORKING;
        } else if (s.localPreviewMood == MOOD_IDLE) {
          // Cycling past IDLE cleanly returns to live Mac state
          s.localPreviewActive = false;
        } else {
          s.localPreviewMood = (MoodId)((s.localPreviewMood + 1) % MOOD_COUNT);
        }
      });
      Serial.println("[Button] Double click -> cycled mood effect preview");
    } else {
      gState.update([nowMs](IslandState& s) {
        if (s.netMode == NET_PORTAL_AP && !s.hidePortalOverlay) {
          s.hidePortalOverlay = true;
        } else {
          s.showPairCodeUntilMs = nowMs + 15000UL;
          s.pokeNonce++;
        }
      });
      Serial.println("[Button] Single click -> revealing pair code for 15s");
    }
  }
}

void setup() {
  Serial.begin(115200);
  delay(150);
  Serial.println("\n=== AINotchIsland ESP32-S3 Portrait Stage v2 Boot ===");
  Serial.printf("Flash: %u MB, PSRAM: %u KB free\n",
                (unsigned)(ESP.getFlashChipSize() / (1024 * 1024)),
                (unsigned)(ESP.getFreePsram() / 1024));

  pinMode(PIN_BOOT_BTN, INPUT_PULLUP);
  neopixelWrite(PIN_RGB_LED, 8, 12, 20);

  gState.begin();
  gAssets.begin();
  gRenderer.begin();

  // Launch WiFi / Portal / HTTP / Serial bridge pinned to Core 0
  xTaskCreatePinnedToCore(networkTask, "net_task", 8192, nullptr, 1, nullptr, 0);
}

void loop() {
  uint32_t frameStart = millis();
  pollBootButton(frameStart);

  IslandState snap = gState.snapshot();
  gRenderer.renderFrame(snap, frameStart);
  updateMoodRgbLed(snap, frameStart);

  uint32_t elapsed = millis() - frameStart;
  if (elapsed < FRAME_PERIOD_MS) {
    delay(FRAME_PERIOD_MS - elapsed);
  }
}
