#pragma once
#include <Arduino.h>
#include <driver/spi_master.h>
#include <esp_lcd_panel_io.h>
#include <esp_lcd_panel_ops.h>
#include <esp_lcd_panel_vendor.h>
#include <esp_heap_caps.h>
#include <math.h>
#include <time.h>
#include "bsp/externLib/esp_lcd_sh8601.h"
#include "bsp/pmic_c6.h"
#include "bsp/touch_c6.h"
#include "config_c6.h"
#include "state_c6.h"
#include "assets_c6.h"

static const sh8601_lcd_init_cmd_t kSh8601InitCmds[] = {
  // Exact Waveshare 2.16" SH8601 QSPI init timings (600ms sleep-out, 100ms disp-on)
  { 0x11, (uint8_t[]){ 0x00 }, 0, 600 },
  { 0xFE, (uint8_t[]){ 0x20 }, 1, 0 },
  { 0x19, (uint8_t[]){ 0x10 }, 1, 0 },
  { 0x1C, (uint8_t[]){ 0xA0 }, 1, 0 },
  { 0xFE, (uint8_t[]){ 0x00 }, 1, 0 },
  { 0xC4, (uint8_t[]){ 0x80 }, 1, 0 },
  { 0x3A, (uint8_t[]){ 0x55 }, 1, 0 },
  { 0x35, (uint8_t[]){ 0x00 }, 1, 0 },
  { 0x36, (uint8_t[]){ 0x30 }, 1, 0 },
  { 0x53, (uint8_t[]){ 0x20 }, 1, 0 },
  { 0x51, (uint8_t[]){ 0x00 }, 1, 0 },
  { 0x63, (uint8_t[]){ 0xFF }, 1, 0 },
  { 0x2A, (uint8_t[]){ 0x00, 0x00, 0x01, 0xDF }, 4, 0 },
  { 0x2B, (uint8_t[]){ 0x00, 0x00, 0x01, 0xDF }, 4, 0 },
  { 0x29, (uint8_t[]){ 0x00 }, 0, 100 },
};

struct PokeParticle {
  bool active = false;
  float x = 0, y = 0, vx = 0, vy = 0;
  float life = 0, maxLife = 0.72f;
  uint16_t color = 0xFFFF;
  uint8_t radius = 3;
};

// ============================================================================
// Scheme 3: Swiss Typographic Minimalist Renderer (480x480 Pure-Black AMOLED)
// Zero heavy boxes, asymmetric editorial typography, event-driven partial-band
// rendering + full compatibility with IRQ touch, AMOLED sleep, and 3 buttons.
//   Page 0 (PAGE_HOME):     Swiss Typographic Hero (Status/Clock + 82px Token + Segmented Bar + Pet/Dots/Mic)
//   Page 1 (PAGE_TOKENS):   Borderless Token & Task Detail (Hairline dividers + Platform bars + Tasks)
//   Page 2 (PAGE_SETTINGS): Quiet Settings & Dual-Boot (2x3 Skins + Brightness + 180/Shake/WiFi + XiaoZhi)
// ============================================================================
class RendererC6 {
public:
  // Ping-pong double DMA buffers: 2 x (480 * 16 * 2 = 15,360 B) = 30,720 B total DMA RAM
  // Eliminates async QSPI DMA buffer-overwrite race while pipelining CPU draw + SPI DMA!
  static constexpr int kStripH = 16;

  bool begin(PmicC6* pmic) {
    pmic_ = pmic;
    dmaDoneSem_ = xSemaphoreCreateBinary();
    if (!dmaDoneSem_) return false;

    spi_bus_config_t buscfg = {};
    buscfg.sclk_io_num = PIN_LCD_PCLK;
    buscfg.data0_io_num = PIN_LCD_D0;
    buscfg.data1_io_num = PIN_LCD_D1;
    buscfg.data2_io_num = PIN_LCD_D2;
    buscfg.data3_io_num = PIN_LCD_D3;
    buscfg.max_transfer_sz = SCREEN_W * kStripH * 2 + 64;
    ESP_ERROR_CHECK(spi_bus_initialize(SPI2_HOST, &buscfg, SPI_DMA_CH_AUTO));

    esp_lcd_panel_io_spi_config_t io_cfg = {};
    io_cfg.cs_gpio_num = PIN_LCD_CS;
    io_cfg.dc_gpio_num = -1;
    io_cfg.spi_mode = 0;
    io_cfg.pclk_hz = 40 * 1000 * 1000;
    io_cfg.trans_queue_depth = 2;
    io_cfg.on_color_trans_done = onColorTransDone;
    io_cfg.user_ctx = this;
    io_cfg.lcd_cmd_bits = 32;
    io_cfg.lcd_param_bits = 8;
    io_cfg.flags.quad_mode = true;
    ESP_ERROR_CHECK(esp_lcd_new_panel_io_spi((esp_lcd_spi_bus_handle_t)SPI2_HOST, &io_cfg, &ioHandle_));

    sh8601_vendor_config_t vcfg = {};
    vcfg.init_cmds = kSh8601InitCmds;
    vcfg.init_cmds_size = sizeof(kSh8601InitCmds) / sizeof(kSh8601InitCmds[0]);
    vcfg.flags.use_qspi_interface = 1;

    esp_lcd_panel_dev_config_t pcfg = {};
    pcfg.reset_gpio_num = -1;
    pcfg.rgb_ele_order = LCD_RGB_ELEMENT_ORDER_RGB;
    pcfg.bits_per_pixel = 16;
    pcfg.vendor_config = &vcfg;
    ESP_ERROR_CHECK(esp_lcd_new_panel_sh8601(ioHandle_, &pcfg, &panel_));

    if (pmic_) pmic_->resetDisplayRail();
    ESP_ERROR_CHECK(esp_lcd_panel_init(panel_));

    const size_t stripBytes = SCREEN_W * kStripH * sizeof(uint16_t);
    stripBufs_[0] = (uint16_t*)heap_caps_malloc(stripBytes, MALLOC_CAP_DMA);
    stripBufs_[1] = (uint16_t*)heap_caps_malloc(stripBytes, MALLOC_CAP_DMA);
    if (!stripBufs_[0] || !stripBufs_[1]) {
      Serial.println("[LCD] Failed to allocate ping-pong DMA buffers!");
      return false;
    }
    curBuf_ = 0;
    stripBuf_ = stripBufs_[0];
    dmaInFlight_ = false;

    memset(stripBufs_[0], 0, stripBytes);
    memset(stripBufs_[1], 0, stripBytes);
    for (int y = 0; y < SCREEN_H; y += kStripH) {
      flushStripAsync(y);
    }
    waitDmaDone();

    screenOn_ = true;
    setBrightness(90);
    Serial.printf("[LCD] Scheme 3 Swiss Minimalist 480x480 AMOLED ready (ping-pong DMA 2x%uB, free heap=%u KB)\n",
                  (unsigned)stripBytes, (unsigned)(ESP.getFreeHeap() / 1024));
    return true;
  }

  uint32_t frameCount() const { return frameCount_; }
  uint32_t dmaTimeoutCount() const { return dmaTimeoutCount_; }
  bool isSliding(const C6IslandState& /*st*/) const { return false; }
  bool isDraggingControl() const { return draggingSlider_; }
  bool isDraggingSlider() const { return draggingSlider_; }
  bool hasPartialBand() const { return partialBandActive_; }

  bool hasActiveParticles() const {
    for (int i = 0; i < 8; i++) {
      if (particles_[i].active) return true;
    }
    return false;
  }

  // Matches Mac ZhiIsle: periodic in-place XiaoZhi 7-act cameo every 48s for 3.6s
  static bool isCoffeePeriodicCameoActive(const C6IslandState& st, uint32_t nowMs) {
    if (st.skin != SKIN_SILVER_COFFEE) return false;
    uint32_t slot = nowMs % 48000UL;
    return (nowMs >= 16000UL) && (slot < 3600UL);
  }

  static uint8_t periodicCoffeeCameoAction(MoodId mood, uint32_t nowMs) {
    uint32_t cycle = nowMs / 48000UL;
    switch (mood) {
      case MOOD_WORKING:   return (cycle & 1) ? 3 : 2; // code / pour
      case MOOD_ATTENTION: return 1;                   // think
      case MOOD_DONE:      return (cycle & 1) ? 4 : 0; // music / dance
      case MOOD_IDLE:
      default:             return (cycle & 1) ? 5 : 6; // stretch / nap
    }
  }

  void setScreenPower(bool on, uint8_t briPct) {
    if (!ioHandle_) return;
    if (on == screenOn_) {
      if (on) setBrightness(briPct);
      return;
    }
    screenOn_ = on;
    if (!on) {
      sendCmd(0x28, nullptr, 0); // Display OFF
      sendCmd(0x10, nullptr, 0); // Sleep IN
      curBri_ = 0;
    } else {
      sendCmd(0x11, nullptr, 0); // Sleep OUT
      vTaskDelay(pdMS_TO_TICKS(60));
      sendCmd(0x29, nullptr, 0); // Display ON
      curBri_ = 0;
      setBrightness(briPct);
    }
  }

  void setBrightness(uint8_t pct) {
    if (!screenOn_ || !ioHandle_) return;
    pct = constrain(pct, 15, 100);
    if (pct == curBri_) return;
    curBri_ = pct;
    uint8_t val = (uint8_t)((pct * 255) / 100);
    sendCmd(0x51, &val, 1);
  }

  void spawnPokeParticles(SkinId skin) {
    const SkinMeta& m = kSkins[(skin < SKIN_COUNT) ? skin : SKIN_SILVER_COFFEE];
    uint16_t c1 = rgb565(m.r, m.g, m.b);
    uint16_t c2 = rgb565(255, 224, 128);
    for (int i = 0; i < 8; i++) {
      float ang = (6.28318f * i) / 8.0f + (esp_random() % 80) * 0.005f;
      float spd = 48.0f + (esp_random() % 44);
      particles_[i].active = true;
      particles_[i].x = 368.0f;
      particles_[i].y = 148.0f;
      particles_[i].vx = cosf(ang) * spd;
      particles_[i].vy = sinf(ang) * spd - 34.0f;
      particles_[i].life = 0.0f;
      particles_[i].maxLife = 0.65f + (esp_random() % 22) * 0.01f;
      particles_[i].color = (i & 1) ? c1 : c2;
      particles_[i].radius = (i % 3 == 0) ? 4 : 3;
    }
  }

  // Returns true when UI state changed and should redraw immediately
  bool handleTouchEvent(const TouchEvent& ev, uint32_t nowMs) {
    if (ev.gesture == GESTURE_NONE) return false;
    C6IslandState st = gState.snapshot();

    if (ev.gesture == GESTURE_RELEASE) {
      bool wasDrag = draggingSlider_;
      draggingSlider_ = false;
      return wasDrag;
    }

    // 1. Dual-boot confirmation modal intercepts all taps
    if (st.dualBootModalOpen) {
      if (ev.gesture == GESTURE_TAP) {
        if (ev.y >= 286 && ev.y <= 360 && ev.x >= 240) {
          gState.update([](C6IslandState& s) {
            s.dualBootModalOpen = false;
            s.switchToXiaozhiRequested = true;
          });
        } else {
          gState.update([](C6IslandState& s) { s.dualBootModalOpen = false; });
        }
        return true;
      }
      return false;
    }

    // 1b. Red-Light Remote Approval Modal (Approve / Deny / Jump to Mac / Dismiss)
    if (st.approvalModalOpen) {
      if (ev.gesture == GESTURE_SWIPE_LEFT || ev.gesture == GESTURE_SWIPE_RIGHT) {
        gState.update([](C6IslandState& s) {
          if (s.approvalTaskIndex < s.taskCount) {
            const TaskEntry& tk = s.tasks[s.approvalTaskIndex];
            copyUtf8Safe(s.dismissedApprovalKey, sizeof(s.dismissedApprovalKey), tk.key[0] ? tk.key : tk.title);
          }
          s.approvalModalOpen = false;
        });
        return true;
      }
      if (ev.gesture == GESTURE_TAP) {
        uint8_t idx = (st.approvalTaskIndex < st.taskCount) ? st.approvalTaskIndex : 0;
        if (st.taskCount == 0) {
          gState.update([](C6IslandState& s) { s.approvalModalOpen = false; });
          return true;
        }
        const TaskEntry& tk = st.tasks[idx];
        const char* rKey = tk.key[0] ? tk.key : tk.title;
        if (ev.y >= 240 && ev.y <= 306 && ev.x >= 44 && ev.x <= 436) {
          // Primary Green Button: Approve / Confirm execution
          gState.update([idx, rKey, nowMs](C6IslandState& s) {
            if (idx < s.taskCount) {
              copyUtf8Safe(s.pendingTaskKey, sizeof(s.pendingTaskKey), s.tasks[idx].key);
              copyUtf8Safe(s.pendingTaskApp, sizeof(s.pendingTaskApp), s.tasks[idx].app);
              copyUtf8Safe(s.pendingTaskTitle, sizeof(s.pendingTaskTitle), s.tasks[idx].title);
            }
            copyUtf8Safe(s.dismissedApprovalKey, sizeof(s.dismissedApprovalKey), rKey);
            s.approvalModalOpen = false;
            s.pendingMacAction = MAC_ACT_APPROVE_TASK;
            copyUtf8Safe(s.hudToast, sizeof(s.hudToast), "已发送允许确认");
            s.hudToastUntilMs = nowMs + 2000UL;
          });
          return true;
        } else if (ev.y >= 312 && ev.y <= 372 && ev.x >= 44 && ev.x <= 238) {
          // Bottom-Left Button: Reject / Deny
          gState.update([idx, rKey, nowMs](C6IslandState& s) {
            if (idx < s.taskCount) {
              copyUtf8Safe(s.pendingTaskKey, sizeof(s.pendingTaskKey), s.tasks[idx].key);
              copyUtf8Safe(s.pendingTaskApp, sizeof(s.pendingTaskApp), s.tasks[idx].app);
              copyUtf8Safe(s.pendingTaskTitle, sizeof(s.pendingTaskTitle), s.tasks[idx].title);
            }
            copyUtf8Safe(s.dismissedApprovalKey, sizeof(s.dismissedApprovalKey), rKey);
            s.approvalModalOpen = false;
            s.pendingMacAction = MAC_ACT_DENY_TASK;
            copyUtf8Safe(s.hudToast, sizeof(s.hudToast), "已发送拒绝指令");
            s.hudToastUntilMs = nowMs + 2000UL;
          });
          return true;
        } else if (ev.y >= 312 && ev.y <= 372 && ev.x >= 242 && ev.x <= 436) {
          // Bottom-Right Button: Jump to Mac window
          gState.update([idx, rKey, nowMs](C6IslandState& s) {
            if (idx < s.taskCount) {
              copyUtf8Safe(s.pendingTaskKey, sizeof(s.pendingTaskKey), s.tasks[idx].key);
              copyUtf8Safe(s.pendingTaskApp, sizeof(s.pendingTaskApp), s.tasks[idx].app);
              copyUtf8Safe(s.pendingTaskTitle, sizeof(s.pendingTaskTitle), s.tasks[idx].title);
            }
            copyUtf8Safe(s.dismissedApprovalKey, sizeof(s.dismissedApprovalKey), rKey);
            s.approvalModalOpen = false;
            s.pendingMacAction = MAC_ACT_JUMP_TASK;
            copyUtf8Safe(s.hudToast, sizeof(s.hudToast), "已切到 Mac 窗口");
            s.hudToastUntilMs = nowMs + 1800UL;
          });
          return true;
        } else if (ev.y < 64 || ev.y > 376) {
          // Tap scrim or footer to dismiss without taking action
          gState.update([rKey](C6IslandState& s) {
            copyUtf8Safe(s.dismissedApprovalKey, sizeof(s.dismissedApprovalKey), rKey);
            s.approvalModalOpen = false;
          });
          return true;
        }
      }
      return false;
    }

    // 2. Voice overlay active -> tap dismisses when finished, or stops early if listening
    if (st.voicePhase != VOICE_OFF) {
      if (ev.gesture == GESTURE_TAP) {
        if (st.voicePhase == VOICE_LISTENING) {
          gVoiceStopFlag = true;
          return true;
        }
        if (st.voicePhase == VOICE_DONE || st.voicePhase == VOICE_ERROR) {
          gState.update([](C6IslandState& s) { s.voicePhase = VOICE_OFF; });
          return true;
        }
      }
      return false;
    }

    // 3. WiFi Portal overlay -> tap bottom dismisses to offline preview
    if (st.showPortalOverlay) {
      if (ev.gesture == GESTURE_TAP && ev.y >= 368) {
        gState.update([](C6IslandState& s) { s.showPortalOverlay = false; });
        return true;
      }
      return false;
    }

    // 4. Brightness slider live drag on Page 2 Settings
    if (st.activePage == PAGE_SETTINGS &&
        (ev.gesture == GESTURE_DOWN || ev.gesture == GESTURE_DRAG || ev.gesture == GESTURE_TAP)) {
      if (ev.y >= 242 && ev.y <= 300 && ev.x >= 44 && ev.x <= 438) {
        draggingSlider_ = (ev.gesture != GESTURE_TAP);
        int pct = map(constrain(ev.x, 102, 378), 102, 378, 20, 100);
        setBrightness((uint8_t)pct);
        gState.update([pct, nowMs](C6IslandState& s) {
          s.brightness = (uint8_t)pct;
          s.configDirty = true;
          s.configDirtyMs = nowMs;
        });
        partialBandActive_ = true;
        partialY0_ = 224;
        partialY1_ = 320;
        return true;
      }
    }

    // 5. Horizontal swipe between 3 minimalist pages
    if (ev.gesture == GESTURE_SWIPE_LEFT) {
      draggingSlider_ = false;
      partialBandActive_ = false;
      if (st.activePage + 1 < PAGE_COUNT) {
        gState.update([](C6IslandState& s) {
          if (s.activePage + 1 < PAGE_COUNT) s.activePage = (PageId)(s.activePage + 1);
        });
        return true;
      }
      return false;
    }
    if (ev.gesture == GESTURE_SWIPE_RIGHT) {
      draggingSlider_ = false;
      partialBandActive_ = false;
      if (st.activePage > 0) {
        gState.update([](C6IslandState& s) {
          if (s.activePage > 0) s.activePage = (PageId)(s.activePage - 1);
        });
        return true;
      }
      return false;
    }

    if (ev.gesture != GESTURE_TAP) return false;
    draggingSlider_ = false;
    partialBandActive_ = false;

    // 6. Per-page Bento Modular tap targets
    if (st.activePage == PAGE_HOME) {
      if (ev.y >= 370 && ev.x >= 254) {
        // Card 4 bottom voice pill
        gState.update([](C6IslandState& s) { s.voiceTriggerRequested = true; });
        return true;
      } else if (ev.y >= 66 && ev.y <= 264 && ev.x >= 280) {
        // Card 2: Coffee cup / companion stage -> Poke + XiaoZhi cameo
        spawnPokeParticles(st.skin);
        if (st.skin == SKIN_SILVER_COFFEE) {
          coffeePokeAction_ = (uint8_t)((coffeePokeAction_ + 1) % kCoffeeCameoCount);
        }
        gState.update([nowMs](C6IslandState& s) {
          s.pokeNonce++;
          s.pokeToastUntilMs = nowMs + (s.skin == SKIN_SILVER_COFFEE ? 3200UL : 2400UL);
          s.pendingMacAction = MAC_ACT_POKE;
        });
        return true;
      } else if (ev.y >= 306 && ev.y <= 370 && ev.x >= 264 && ev.x <= 324 && st.redCount > 0) {
        // Card 4 Red Signal Tile -> open Red-Light Approval Modal directly!
        gState.update([](C6IslandState& s) {
          int redIdx = -1;
          for (uint8_t i = 0; i < s.taskCount && i < 3; i++) {
            if (strcmp(s.tasks[i].state, "red") == 0) { redIdx = (int)i; break; }
          }
          if (redIdx >= 0) {
            s.approvalTaskIndex = (uint8_t)redIdx;
            s.approvalModalOpen = true;
          } else {
            s.activePage = PAGE_TOKENS;
          }
        });
        return true;
      } else if (ev.y >= 66) {
        // Card 1 (Tokens), Card 3 (Cost), or Card 4 signal tiles -> Jump to Page 1 Detail
        gState.update([](C6IslandState& s) { s.activePage = PAGE_TOKENS; });
        return true;
      }
    } else if (st.activePage == PAGE_TOKENS) {
      if (ev.y <= 108 && ev.x >= 240 && st.greenCount > 0) {
        // Top-Right KPI card turns into "✓ 一键已读" when green tasks exist
        gState.update([nowMs](C6IslandState& s) {
          s.greenCount = 0;
          if (s.redCount == 0 && s.yellowCount == 0) s.mood = MOOD_IDLE;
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
          s.hudToastUntilMs = nowMs + 1800UL;
        });
        return true;
      } else if (ev.y <= 108) {
        // Top KPI bar tap -> Refresh Mac usage
        gState.update([nowMs](C6IslandState& s) {
          s.pendingMacAction = MAC_ACT_REFRESH;
          copyUtf8Safe(s.hudToast, sizeof(s.hudToast), "已刷新今日用量");
          s.hudToastUntilMs = nowMs + 1400UL;
        });
        return true;
      } else if (ev.y >= 274 && ev.y <= 444 && st.taskCount > 0) {
        // Tap a task row inside Bottom Card:
        // Red task -> Open Approval Modal; Yellow/Green task -> Jump straight to Mac conversation!
        uint8_t tappedIdx = (ev.y >= 355 && st.taskCount >= 2) ? 1 : 0;
        if (strcmp(st.tasks[tappedIdx].state, "red") == 0) {
          gState.update([tappedIdx](C6IslandState& s) {
            s.approvalTaskIndex = tappedIdx;
            s.approvalModalOpen = true;
          });
        } else {
          gState.update([tappedIdx, nowMs](C6IslandState& s) {
            if (tappedIdx < s.taskCount) {
              copyUtf8Safe(s.pendingTaskKey, sizeof(s.pendingTaskKey), s.tasks[tappedIdx].key);
              copyUtf8Safe(s.pendingTaskApp, sizeof(s.pendingTaskApp), s.tasks[tappedIdx].app);
              copyUtf8Safe(s.pendingTaskTitle, sizeof(s.pendingTaskTitle), s.tasks[tappedIdx].title);
              s.pendingMacAction = MAC_ACT_JUMP_TASK;
              copyUtf8Safe(s.hudToast, sizeof(s.hudToast), "已切到 Mac 窗口");
              s.hudToastUntilMs = nowMs + 1600UL;
            }
          });
        }
        return true;
      }
    } else if (st.activePage == PAGE_SETTINGS) {
      if (ev.y >= 66 && ev.y <= 236 && ev.x >= 32 && ev.x <= 448) {
        int col = constrain((ev.x - 42) / 134, 0, 2);
        int row = (ev.y < 150) ? 0 : 1;
        SkinId picked = (SkinId)(row * 3 + col);
        if (picked < SKIN_COUNT) {
          gState.update([picked, nowMs](C6IslandState& s) {
            s.skin = picked;
            s.configDirty = true;
            s.configDirtyMs = nowMs;
            s.pendingMacAction = MAC_ACT_SKIN;
            s.pendingMacSkin = picked;
            snprintf(s.hudToast, sizeof(s.hudToast), "已切换：%s", kSkins[picked].displayName);
            s.hudToastUntilMs = nowMs + 1400UL;
          });
          return true;
        }
      } else if (ev.y >= 304 && ev.y <= 358) {
        if (ev.x < 176) {
          gState.update([nowMs](C6IslandState& s) {
            s.rotate180 = !s.rotate180;
            s.configDirty = true;
            s.configDirtyMs = nowMs;
          });
        } else if (ev.x < 326) {
          gState.update([nowMs](C6IslandState& s) {
            s.shakeToTalk = !s.shakeToTalk;
            s.configDirty = true;
            s.configDirtyMs = nowMs;
          });
        } else {
          gState.update([](C6IslandState& s) { s.forcePortalRequested = true; });
        }
        return true;
      } else if (ev.y >= 366 && ev.y <= 426) {
        gState.update([](C6IslandState& s) { s.dualBootModalOpen = true; });
        return true;
      }
    }
    return false;
  }

  uint32_t renderFrame(const C6IslandState& st, uint32_t nowMs, bool fullRedraw = true) {
    if (!panel_ || !stripBuf_ || !screenOn_) return 0;
    uint32_t t0 = millis();
    setBrightness(st.brightness);
    rotate180_ = st.rotate180;

    if ((st.voicePhase == VOICE_DONE || st.voicePhase == VOICE_ERROR) &&
        (nowMs - st.voicePhaseMs > 4400UL)) {
      gState.update([](C6IslandState& s) { s.voicePhase = VOICE_OFF; });
    }

    // Update poke particles
    float dt = (lastFrameMs_ == 0) ? 0.033f : min(0.1f, (nowMs - lastFrameMs_) / 1000.0f);
    lastFrameMs_ = nowMs;
    for (int i = 0; i < 8; i++) {
      if (!particles_[i].active) continue;
      particles_[i].life += dt;
      if (particles_[i].life >= particles_[i].maxLife) {
        particles_[i].active = false;
      } else {
        particles_[i].x += particles_[i].vx * dt;
        particles_[i].y += particles_[i].vy * dt;
        particles_[i].vy += 95.0f * dt;
      }
    }

    const C6SpriteBlob* activePet = nullptr;
    bool isPoke = (nowMs < st.pokeToastUntilMs);
    bool coffeeCameo = !isPoke && isCoffeePeriodicCameoActive(st, nowMs);
    uint8_t cameoAct = isPoke ? coffeePokeAction_ : periodicCoffeeCameoAction(st.mood, nowMs);
    // NEVER touch LittleFS sprite files while any voice phase is active (prevents Flash XIP cache stalls & heap fragmentation!)
    if (st.activePage == PAGE_HOME && st.voicePhase == VOICE_OFF) {
      uint32_t frameMs = isPoke ? 180UL : (coffeeCameo ? 220UL : (st.skin == SKIN_SILVER_COFFEE ? 300UL : 280UL));
      uint8_t phase = (uint8_t)((nowMs / frameMs) & 3);
      activePet = gAssets.getActivePetFrame(st.skin, st.mood, phase, isPoke, coffeeCameo, cameoAct);
    }

    // Decide strip range: fast partial-band refresh (~4ms!) for slider drag or home pet idle animation
    int bandStart = 0;
    int bandEnd = SCREEN_H;
    if (!fullRedraw) {
      if (partialBandActive_) {
        bandStart = partialY0_;
        bandEnd = partialY1_;
        partialBandActive_ = false;
      } else if (st.voicePhase != VOICE_OFF) {
        // Animate ONLY the 7-bar spectrum band (y = 192..256 = 4 strips, ZERO text/Flash I/O = ~2.5ms!)
        // Full Chinese reply text & scrim are already rendered on fullRedraw whenever voicePhase changes.
        bandStart = 192;
        bandEnd = 256;
      } else if (st.activePage == PAGE_HOME && !st.showPortalOverlay && !st.dualBootModalOpen && !st.approvalModalOpen) {
        // Fast partial-band refresh over Bento Card 2 (Coffee Cup / Companion + particles)
        bandStart = 64;
        bandEnd = 272;
      }
    }
    bandStart = (bandStart / kStripH) * kStripH;
    bandEnd = min(SCREEN_H, ((bandEnd + kStripH - 1) / kStripH) * kStripH);

    bool showToast = (nowMs < st.hudToastUntilMs && st.hudToast[0] != '\0');

    for (int y0 = bandStart; y0 < bandEnd; y0 += kStripH) {
      stripY0_ = y0;
      memset(stripBuf_, 0, SCREEN_W * kStripH * sizeof(uint16_t)); // Pure AMOLED black #000000

      if (!fullRedraw && st.voicePhase != VOICE_OFF) {
        // Ultra-fast ZERO-Flash partial redraw of ONLY the 7-bar spectrum band (y=192..256, ~1.2ms)
        drawVoiceWhisperOverlay(st, nowMs);
      } else {
        if (st.showPortalOverlay) {
          drawPortalOverlay(st);
        } else {
          switch (st.activePage) {
            case PAGE_HOME:     drawPageSwissHome(st, nowMs, activePet, isPoke); break;
            case PAGE_TOKENS:   drawPageSwissDetail(st); break;
            case PAGE_SETTINGS: drawPageSwissSettings(st); break;
            default:            drawPageSwissHome(st, nowMs, activePet, isPoke); break;
          }
          drawPageDots(st.activePage);
        }

        if (showToast && st.voicePhase == VOICE_OFF && !st.dualBootModalOpen && !st.approvalModalOpen) {
          drawHudToast(st.hudToast);
        }
        if (st.voicePhase != VOICE_OFF) {
          drawVoiceWhisperOverlay(st, nowMs);
        }
        if (st.approvalModalOpen && !st.dualBootModalOpen && st.voicePhase == VOICE_OFF) {
          drawApprovalModal(st);
        }
        if (st.dualBootModalOpen) {
          drawDualBootModal();
        }
      }

      flushStripAsync(y0);
    }
    waitDmaDone();

    frameCount_++;
    return millis() - t0;
  }

private:
  PmicC6* pmic_ = nullptr;
  esp_lcd_panel_io_handle_t ioHandle_ = nullptr;
  esp_lcd_panel_handle_t panel_ = nullptr;
  uint16_t* stripBufs_[2] = {nullptr, nullptr};
  uint16_t* stripBuf_ = nullptr;
  uint8_t curBuf_ = 0;
  bool dmaInFlight_ = false;
  SemaphoreHandle_t dmaDoneSem_ = nullptr;
  uint32_t dmaTimeoutCount_ = 0;
  int stripY0_ = 0;
  uint8_t curBri_ = 0;
  bool screenOn_ = true;
  bool rotate180_ = false;
  bool draggingSlider_ = false;
  bool partialBandActive_ = false;
  int partialY0_ = 0, partialY1_ = SCREEN_H;
  uint32_t lastFrameMs_ = 0;
  uint32_t frameCount_ = 0;
  uint8_t coffeePokeAction_ = 6; // First tap advances to 0 (dance: 慢品美式)
  PokeParticle particles_[8];

  static bool IRAM_ATTR onColorTransDone(esp_lcd_panel_io_handle_t /*io*/,
                                         esp_lcd_panel_io_event_data_t* /*edata*/,
                                         void* userCtx) {
    RendererC6* self = static_cast<RendererC6*>(userCtx);
    BaseType_t woken = pdFALSE;
    if (self && self->dmaDoneSem_) {
      xSemaphoreGiveFromISR(self->dmaDoneSem_, &woken);
    }
    return woken == pdTRUE;
  }

  void waitDmaDone() {
    if (!dmaInFlight_) return;
    if (dmaDoneSem_) {
      if (xSemaphoreTake(dmaDoneSem_, pdMS_TO_TICKS(150)) != pdTRUE) {
        dmaTimeoutCount_++;
      }
    }
    dmaInFlight_ = false;
  }

  void sendCmd(uint8_t cmdByte, const uint8_t* data, size_t len) {
    waitDmaDone();
    uint32_t cmd = (0x02UL << 24) | ((uint32_t)cmdByte << 8);
    esp_lcd_panel_io_tx_param(ioHandle_, cmd, data, len);
  }

  static inline uint16_t rgb565(uint8_t r, uint8_t g, uint8_t b) {
    uint16_t c = ((uint16_t)(r & 0xF8) << 8) | ((uint16_t)(g & 0xFC) << 3) | (b >> 3);
    return (uint16_t)((c >> 8) | (c << 8));
  }
  static inline uint16_t swap16(uint16_t v) { return (uint16_t)((v >> 8) | (v << 8)); }

  static inline uint16_t blendBE(uint16_t dstBE, uint16_t srcBE, uint8_t a) {
    if (a == 0) return dstBE;
    if (a >= 250) return srcBE;
    uint16_t d = swap16(dstBE);
    uint16_t s = swap16(srcBE);
    uint32_t ia = 255 - a;
    uint32_t r = (((s >> 11) & 0x1F) * a + ((d >> 11) & 0x1F) * ia + 127) / 255;
    uint32_t g = (((s >> 5)  & 0x3F) * a + ((d >> 5)  & 0x3F) * ia + 127) / 255;
    uint32_t b = ((s & 0x1F) * a + (d & 0x1F) * ia + 127) / 255;
    return swap16((uint16_t)((r << 11) | (g << 5) | b));
  }

  void flushStripAsync(int y0) {
    // Wait until the OTHER buffer's DMA transfer finishes so SPI bus is idle & buffer recycling is 100% race-free
    waitDmaDone();

    uint16_t* txBuf = stripBuf_;
    int targetY = y0;
    if (rotate180_) {
      int total = SCREEN_W * kStripH;
      for (int i = 0; i < total / 2; i++) {
        uint16_t tmp = txBuf[i];
        txBuf[i] = txBuf[total - 1 - i];
        txBuf[total - 1 - i] = tmp;
      }
      targetY = SCREEN_H - (y0 + kStripH);
    }

    if (dmaDoneSem_) xSemaphoreTake(dmaDoneSem_, 0);
    dmaInFlight_ = true;
    esp_lcd_panel_draw_bitmap(panel_, 0, targetY, SCREEN_W, targetY + kStripH, txBuf);

    // Hand CPU the idle ping-pong buffer immediately so CPU renders next strip in parallel with QSPI DMA!
    curBuf_ ^= 1;
    stripBuf_ = stripBufs_[curBuf_];
  }

  void fillRect(int x, int y, int w, int h, uint16_t cBE, uint8_t alpha = 255) {
    int yStart = max(y, stripY0_);
    int yEnd = min(y + h, stripY0_ + kStripH);
    if (yStart >= yEnd) return;
    int xStart = max(0, x);
    int xEnd = min(SCREEN_W, x + w);
    if (xStart >= xEnd) return;
    for (int py = yStart; py < yEnd; py++) {
      uint16_t* row = stripBuf_ + (py - stripY0_) * SCREEN_W;
      if (alpha >= 250) {
        for (int px = xStart; px < xEnd; px++) row[px] = cBE;
      } else {
        for (int px = xStart; px < xEnd; px++) row[px] = blendBE(row[px], cBE, alpha);
      }
    }
  }

  void fillRoundRect(int x, int y, int w, int h, int r, uint16_t cBE, uint8_t alpha = 255) {
    int yStart = max(y, stripY0_);
    int yEnd = min(y + h, stripY0_ + kStripH);
    if (yStart >= yEnd || w <= 0 || h <= 0) return;
    r = min(r, min(w / 2, h / 2));
    int r2 = r * r;
    for (int py = yStart; py < yEnd; py++) {
      int inset = 0;
      if (py < y + r) {
        int dy = (y + r) - py;
        inset = r - (int)sqrtf((float)max(0, r2 - dy * dy));
      } else if (py >= y + h - r) {
        int dy = py - (y + h - 1 - r);
        inset = r - (int)sqrtf((float)max(0, r2 - dy * dy));
      }
      int x0 = max(0, x + inset);
      int x1 = min(SCREEN_W, x + w - inset);
      uint16_t* row = stripBuf_ + (py - stripY0_) * SCREEN_W;
      if (alpha >= 250) {
        for (int px = x0; px < x1; px++) row[px] = cBE;
      } else {
        for (int px = x0; px < x1; px++) row[px] = blendBE(row[px], cBE, alpha);
      }
    }
  }

  void drawRoundRectBorder(int x, int y, int w, int h, int r, int thickness, uint16_t cBE, uint8_t alpha = 255) {
    int yStart = max(y, stripY0_);
    int yEnd = min(y + h, stripY0_ + kStripH);
    if (yStart >= yEnd) return;
    r = min(r, min(w / 2, h / 2));
    int rOut2 = r * r;
    int rIn = max(0, r - thickness);
    int rIn2 = rIn * rIn;
    for (int py = yStart; py < yEnd; py++) {
      int outInset = 0;
      int inInset = thickness;
      bool inTopBottomBand = (py < y + thickness || py >= y + h - thickness);
      if (py < y + r) {
        int dy = (y + r) - py;
        outInset = r - (int)sqrtf((float)max(0, rOut2 - dy * dy));
        if (!inTopBottomBand) {
          int dyIn = max(0, (y + r) - py);
          inInset = (dyIn <= rIn) ? (r - (int)sqrtf((float)max(0, rIn2 - dyIn * dyIn))) : r;
        }
      } else if (py >= y + h - r) {
        int dy = py - (y + h - 1 - r);
        outInset = r - (int)sqrtf((float)max(0, rOut2 - dy * dy));
        if (!inTopBottomBand) {
          int dyIn = max(0, py - (y + h - 1 - r));
          inInset = (dyIn <= rIn) ? (r - (int)sqrtf((float)max(0, rIn2 - dyIn * dyIn))) : r;
        }
      }
      uint16_t* row = stripBuf_ + (py - stripY0_) * SCREEN_W;
      int x0 = max(0, x + outInset);
      int x1 = min(SCREEN_W, x + w - outInset);
      if (inTopBottomBand) {
        for (int px = x0; px < x1; px++) row[px] = blendBE(row[px], cBE, alpha);
      } else {
        int lx1 = min(SCREEN_W, x + inInset);
        int rx0 = max(0, x + w - inInset);
        for (int px = x0; px < lx1; px++) row[px] = blendBE(row[px], cBE, alpha);
        for (int px = rx0; px < x1; px++) row[px] = blendBE(row[px], cBE, alpha);
      }
    }
  }

  void fillCircle(int cx, int cy, int r, uint16_t cBE, uint8_t alpha = 255) {
    int yStart = max(cy - r, stripY0_);
    int yEnd = min(cy + r + 1, stripY0_ + kStripH);
    if (yStart >= yEnd) return;
    int r2 = r * r;
    for (int py = yStart; py < yEnd; py++) {
      int dy = py - cy;
      int dx = (int)sqrtf((float)max(0, r2 - dy * dy));
      int x0 = max(0, cx - dx);
      int x1 = min(SCREEN_W, cx + dx + 1);
      uint16_t* row = stripBuf_ + (py - stripY0_) * SCREEN_W;
      if (alpha >= 250) {
        for (int px = x0; px < x1; px++) row[px] = cBE;
      } else {
        for (int px = x0; px < x1; px++) row[px] = blendBE(row[px], cBE, alpha);
      }
    }
  }

  void drawCircleRing(int cx, int cy, int r, int thickness, uint16_t cBE, uint8_t alpha = 255) {
    int rOut = r + 1;
    int yStart = max(cy - rOut, stripY0_);
    int yEnd = min(cy + rOut + 1, stripY0_ + kStripH);
    if (yStart >= yEnd) return;
    int x0 = max(0, cx - rOut);
    int x1 = min(SCREEN_W, cx + rOut + 1);
    float rOut2 = (float)(r * r);
    float rIn2 = (float)((r - thickness) * (r - thickness));
    for (int py = yStart; py < yEnd; py++) {
      float dy = (float)(py - cy);
      float dy2 = dy * dy;
      uint16_t* row = stripBuf_ + (py - stripY0_) * SCREEN_W;
      for (int px = x0; px < x1; px++) {
        float dx = (float)(px - cx);
        float d2 = dx * dx + dy2;
        if (d2 >= rIn2 && d2 <= rOut2) {
          row[px] = (alpha >= 250) ? cBE : blendBE(row[px], cBE, alpha);
        }
      }
    }
  }

  // Minimalist geometric microphone inside hairline ring (zero clunky boxes)
  void drawMinimalMicButton(int cx, int cy) {
    drawCircleRing(cx, cy, 26, 2, rgb565(92, 102, 120));
    uint16_t white = rgb565(242, 246, 255);
    fillRoundRect(cx - 5, cy - 12, 10, 14, 5, white);
    fillRect(cx - 1, cy + 5, 2, 6, white);
    fillRoundRect(cx - 5, cy + 10, 10, 2, 1, white);
    int yStart = max(cy - 2, stripY0_);
    int yEnd = min(cy + 8, stripY0_ + kStripH);
    if (yStart < yEnd) {
      for (int py = yStart; py < yEnd; py++) {
        float dy = (float)(py - (cy - 2));
        uint16_t* row = stripBuf_ + (py - stripY0_) * SCREEN_W;
        for (int px = cx - 10; px <= cx + 10; px++) {
          if (px < 0 || px >= SCREEN_W) continue;
          float dx = (float)(px - cx);
          float d2 = dx * dx + dy * dy;
          if (d2 >= 52.0f && d2 <= 86.0f) row[px] = white;
        }
      }
    }
  }

  void drawSpriteC6S(const C6SpriteBlob* sp, int dstX, int dstY) {
    if (!sp || !sp->valid()) return;
    int yStart = max(dstY, stripY0_);
    int yEnd = min(dstY + (int)sp->h, stripY0_ + kStripH);
    if (yStart >= yEnd) return;
    const uint32_t* rowOffs = sp->rowOffsets();
    const uint8_t* payload = sp->rlePayload();
    for (int py = yStart; py < yEnd; py++) {
      int sy = py - dstY;
      const uint8_t* p = payload + rowOffs[sy];
      uint16_t* dstRow = stripBuf_ + (py - stripY0_) * SCREEN_W;
      int sx = 0;
      while (sx < (int)sp->w) {
        uint8_t tag = *p++;
        int cnt = (tag & 0x7F) + 1;
        if ((tag & 0x80) == 0) {
          sx += cnt;
        } else {
          for (int k = 0; k < cnt; k++, sx++) {
            uint8_t lo = *p++;
            uint8_t hi = *p++;
            uint8_t a  = *p++;
            int dx = dstX + sx;
            if (dx >= 0 && dx < SCREEN_W) {
              uint16_t cBE = (uint16_t)(((uint16_t)lo << 8) | hi);
              if (a >= 250) dstRow[dx] = cBE;
              else if (a > 6) dstRow[dx] = blendBE(dstRow[dx], cBE, a);
            }
          }
        }
      }
    }
  }

  void drawText(FontBF4& font, const char* utf8, int x, int y, uint16_t cBE, uint8_t align = 0) {
    if (!utf8 || !utf8[0] || !font.isReady()) return;
    int lh = font.lineHeight();
    if (y + lh + 16 < stripY0_ || y - 16 >= stripY0_ + kStripH) return;

    int curX = x;
    if (align == 1) curX = x - font.measureWidth(utf8) / 2;
    else if (align == 2) curX = x - font.measureWidth(utf8);

    const uint8_t* p = (const uint8_t*)utf8;
    while (*p) {
      uint32_t cp = FontBF4::nextUtf8(p);
      if (cp == 0) break;
      const Bf4Glyph* g = font.getGlyph(cp);
      if (!g) { curX += lh / 2; continue; }
      if (g->w > 0 && g->h > 0 && g->bitmapPtr) {
        int gx0 = curX + g->xOff;
        int gy0 = y + g->yOff;
        int pyStart = max(gy0, stripY0_);
        int pyEnd = min(gy0 + (int)g->h, stripY0_ + kStripH);
        for (int py = pyStart; py < pyEnd; py++) {
          int rowIdx = (py - gy0) * g->w;
          uint16_t* dstRow = stripBuf_ + (py - stripY0_) * SCREEN_W;
          for (int ix = 0; ix < g->w; ix++) {
            int dx = gx0 + ix;
            if (dx < 0 || dx >= SCREEN_W) continue;
            int idx = rowIdx + ix;
            uint8_t nib = (idx & 1) ? (g->bitmapPtr[idx >> 1] & 0x0F) : (g->bitmapPtr[idx >> 1] >> 4);
            if (nib > 0) {
              uint8_t a = (uint8_t)(nib * 17);
              dstRow[dx] = (a >= 250) ? cBE : blendBE(dstRow[dx], cBE, a);
            }
          }
        }
      }
      curX += g->adv;
    }
  }

  void drawWrappedText(FontBF4& font, const char* utf8, int x, int y, int maxW, int maxLines, uint16_t cBE) {
    if (!utf8 || !utf8[0] || !font.isReady()) return;
    int lh = font.lineHeight() + 5;
    if (y + lh * maxLines < stripY0_ || y - 8 >= stripY0_ + kStripH) return;
    char lineBuf[128];
    const uint8_t* p = (const uint8_t*)utf8;
    int lineIdx = 0;
    while (*p && lineIdx < maxLines) {
      int curW = 0;
      size_t outLen = 0;
      while (*p) {
        const uint8_t* prev = p;
        uint32_t cp = FontBF4::nextUtf8(p);
        if (cp == '\n') break;
        const Bf4Glyph* g = font.getGlyph(cp);
        int adv = g ? g->adv : (font.lineHeight() / 2);
        if (curW + adv > maxW && outLen > 0) { p = prev; break; }
        size_t bytes = (size_t)(p - prev);
        if (outLen + bytes + 4 >= sizeof(lineBuf)) break;
        memcpy(lineBuf + outLen, prev, bytes);
        outLen += bytes;
        curW += adv;
      }
      lineBuf[outLen] = '\0';
      if (lineIdx == maxLines - 1 && *p && outLen + 3 < sizeof(lineBuf)) {
        lineBuf[outLen] = '.'; lineBuf[outLen + 1] = '.'; lineBuf[outLen + 2] = '\0';
      }
      drawText(font, lineBuf, x, y + lineIdx * lh, cBE, 0);
      lineIdx++;
    }
  }

  static void formatCompactTokens(uint64_t n, char* out, size_t outSz) {
    if (n >= 1000000000ULL)     snprintf(out, outSz, "%.2fB", n / 1e9);
    else if (n >= 100000000ULL) snprintf(out, outSz, "%.0fM", n / 1e6);
    else if (n >= 10000000ULL)  snprintf(out, outSz, "%.1fM", n / 1e6);
    else if (n >= 1000000ULL)   snprintf(out, outSz, "%.2fM", n / 1e6);
    else if (n >= 100000ULL)    snprintf(out, outSz, "%.0fK", n / 1e3);
    else if (n >= 1000ULL)      snprintf(out, outSz, "%.1fK", n / 1e3);
    else                        snprintf(out, outSz, "%llu", (unsigned long long)n);
  }

  static void formatClock(const C6IslandState& st, char* out, size_t outSz) {
    time_t nowSec = time(nullptr);
    if (nowSec < 1700000000L && st.hasMacTime) {
      nowSec = (time_t)(st.macTimeOffsetSec + (int64_t)(millis() / 1000UL));
    }
    if (nowSec >= 1700000000L) {
      time_t cst = nowSec + 8 * 3600;
      struct tm tmBuf;
      gmtime_r(&cst, &tmBuf);
      snprintf(out, outSz, "%02d:%02d", tmBuf.tm_hour, tmBuf.tm_min);
    } else {
      snprintf(out, outSz, "--:--");
    }
  }

  // Compact inline microphone glyph for Bento voice pill
  void drawInlineMicIcon(int cx, int cy, uint16_t col) {
    fillRoundRect(cx - 3, cy - 8, 6, 9, 3, col);
    fillRect(cx - 1, cy + 4, 2, 4, col);
    fillRoundRect(cx - 4, cy + 7, 8, 2, 1, col);
    int yStart = max(cy - 1, stripY0_);
    int yEnd = min(cy + 6, stripY0_ + kStripH);
    if (yStart < yEnd) {
      for (int py = yStart; py < yEnd; py++) {
        float dy = (float)(py - (cy - 1));
        uint16_t* row = stripBuf_ + (py - stripY0_) * SCREEN_W;
        for (int px = cx - 7; px <= cx + 7; px++) {
          if (px < 0 || px >= SCREEN_W) continue;
          float dx = (float)(px - cx);
          float d2 = dx * dx + dy * dy;
          if (d2 >= 24.0f && d2 <= 44.0f) row[px] = col;
        }
      }
    }
  }

  static void formatTightTokens(uint64_t n, char* out, size_t outSz) {
    if (n >= 1000000000ULL)     snprintf(out, outSz, "%.1fB", n / 1e9);
    else if (n >= 10000000ULL)  snprintf(out, outSz, "%.0fM", n / 1e6);
    else if (n >= 1000000ULL)   snprintf(out, outSz, "%.1fM", n / 1e6);
    else if (n >= 10000ULL)     snprintf(out, outSz, "%.0fK", n / 1e3);
    else if (n >= 1000ULL)      snprintf(out, outSz, "%.1fK", n / 1e3);
    else                        snprintf(out, outSz, "%llu", (unsigned long long)n);
  }

  static const char* shortPlatformTag(const char* label) {
    if (!label || !label[0]) return "AI";
    if (strncasecmp(label, "Gemini", 6) == 0)      return "GEM";
    if (strncasecmp(label, "Codex", 5) == 0)       return "CDX";
    if (strncasecmp(label, "Claude", 6) == 0)      return "CLD";
    if (strncasecmp(label, "Antigravity", 11) == 0) return "AGY";
    if (strncasecmp(label, "Cursor", 6) == 0)      return "CUR";
    if (strncasecmp(label, "OpenCode", 8) == 0)    return "OCD";
    return label;
  }

  // ==================== PAGE 0: SCHEME B — BENTO MODULAR DASHBOARD ====================
  void drawPageSwissHome(const C6IslandState& st, uint32_t nowMs, const C6SpriteBlob* pet, bool isPoke) {
    bool macLinked = st.hasEverSynced && ((nowMs - st.lastSyncMs) < MAC_LINK_TIMEOUT_MS);
    auto& f20 = gAssets.font20();
    auto& n32 = gAssets.num32();
    auto& n44 = gAssets.num44();
    auto& n56 = gAssets.num56();

    uint8_t mr = 148, mg = 163, mb = 184;
    if (macLinked) {
      if (st.mood == MOOD_WORKING)        { mr = 251; mg = 191; mb = 36; }
      else if (st.mood == MOOD_ATTENTION) { mr = 251; mg = 113; mb = 133; }
      else if (st.mood == MOOD_DONE)      { mr = 52;  mg = 211; mb = 153; }
    }
    uint16_t moodCol = rgb565(mr, mg, mb);
    uint16_t cardBg  = rgb565(14, 18, 26);
    uint16_t cardBd  = rgb565(30, 38, 54);
    uint16_t lblCol  = rgb565(126, 139, 163);

    // 1. Top Capsule Status Strip (inset safely inside R62 rounded bezel)
    fillRoundRect(64, 22, 352, 36, 18, rgb565(14, 17, 24));
    drawRoundRectBorder(64, 22, 352, 36, 18, 1, rgb565(29, 36, 50));

    fillCircle(82, 40, 5, moodCol);
    drawText(f20, macLinked ? moodToHomeTag(st.skin, st.mood) : (st.netMode == NET_WIFI_OK ? "等连线" : "离线"),
             94, 29, moodCol, 0);

    char clk[12];
    formatClock(st, clk, sizeof(clk));
    drawText(n32, clk, 240, 25, rgb565(241, 245, 249), 1);

    if (st.batteryPresent) {
      char bp[10];
      snprintf(bp, sizeof(bp), "%d%%", constrain(st.batteryPct, 0, 100));
      uint16_t bTxtCol = (st.isCharging || (st.isChargeDone && st.isUsbPowered)) ? rgb565(52, 211, 153)
                       : (st.batteryPct <= 20 ? rgb565(251, 113, 133) : rgb565(175, 186, 204));
      drawText(f20, bp, 370, 29, bTxtCol, 2);
      drawMiniBatteryBadge(376, 34, st);
    }

    // 2. Card 1 (Top-Left, 244x188): HERO TOKENS + Platform Bar
    fillRoundRect(28, 70, 244, 188, 26, cardBg);
    drawRoundRectBorder(28, 70, 244, 188, 26, 1, cardBd);
    drawText(f20, "今日 TOKEN", 46, 86, lblCol, 0);

    char heroTok[20];
    formatCompactTokens(st.todayTokens, heroTok, sizeof(heroTok));
    if (n56.measureWidth(heroTok) <= 210) {
      drawText(n56, heroTok, 44, 124, rgb565(255, 255, 255), 0);
    } else {
      drawText(n44, heroTok, 44, 132, rgb565(255, 255, 255), 0);
    }

    const int barX = 46, barY = 198, barW = 208;
    uint16_t segCols[4] = {
      rgb565(129, 140, 248), // Indigo (#1)
      rgb565( 56, 189, 248), // Sky    (#2)
      rgb565(251, 146,  60), // Orange (#3)
      rgb565( 52, 211, 153)  // Mint   (#4)
    };
    if (st.appCount == 0 || st.todayTokens == 0) {
      fillRoundRect(barX, barY, barW, 7, 3, rgb565(30, 36, 48));
      drawText(f20, macLinked ? "今日暂无消耗" : "等待连线", barX, 218, rgb565(100, 116, 139), 0);
    } else {
      int showCnt = min<int>(st.appCount, 3);
      int gap = 4;
      int availW = barW - (showCnt - 1) * gap;
      int curX = barX;
      int sumPct = 0;
      for (int i = 0; i < showCnt; i++) sumPct += max(1, (int)st.apps[i].percent);
      for (int i = 0; i < showCnt; i++) {
        int sw = (i == showCnt - 1) ? max(10, barX + barW - curX)
                                    : max(10, (availW * max(1, (int)st.apps[i].percent)) / max(1, sumPct));
        fillRoundRect(curX, barY, sw, 7, 3, segCols[i]);
        curX += sw + gap;
      }
      int lx = barX;
      for (int i = 0; i < showCnt; i++) {
        char item[24];
        if (showCnt == 1) {
          snprintf(item, sizeof(item), "%s %u%%", st.apps[i].label, (unsigned)st.apps[i].percent);
        } else {
          snprintf(item, sizeof(item), "%s%u%%", shortPlatformTag(st.apps[i].label), (unsigned)st.apps[i].percent);
        }
        int iw = f20.measureWidth(item);
        if (lx + iw > 260 && i > 0) break;
        drawText(f20, item, lx, 218, segCols[i], 0);
        lx += iw + 10;
      }
    }

    // 3. Card 2 (Top-Right, 168x188): COFFEE CUP / COMPANION STAGE
    fillRoundRect(284, 70, 168, 188, 26, cardBg);
    bool activeAccent = macLinked && (st.mood != MOOD_IDLE || isPoke);
    drawRoundRectBorder(284, 70, 168, 188, 26, activeAccent ? 2 : 1,
                        activeAccent ? moodCol : cardBd, activeAccent ? 150 : 255);

    bool showCoffeeCup = (st.skin == SKIN_SILVER_COFFEE) && !isPoke && !isCoffeePeriodicCameoActive(st, nowMs);
    int bobY = 0;
    if (showCoffeeCup) {
      if (st.mood == MOOD_WORKING || st.mood == MOOD_DONE) {
        bobY = (int)roundf(sinf(nowMs * 0.0028f) * 2.0f);
      }
    } else {
      bobY = (int)(sinf(nowMs * (st.mood == MOOD_WORKING ? 0.008f : 0.0035f)) * (isPoke ? 6.0f : 3.0f));
    }
    if (pet) {
      int px = 368 - (int)pet->w / 2;
      int py = 148 - (int)pet->h / 2 + bobY;
      drawSpriteC6S(pet, px, py);
    }

    for (int i = 0; i < 8; i++) {
      if (!particles_[i].active) continue;
      uint8_t a = (uint8_t)(255.0f * (1.0f - particles_[i].life / particles_[i].maxLife));
      fillCircle((int)particles_[i].x, (int)particles_[i].y, particles_[i].radius, particles_[i].color, a);
    }

    const char* cupSub = "离线";
    uint16_t cupSubCol = moodCol;
    if (isPoke) {
      const char* q = (st.skin == SKIN_SILVER_COFFEE)
                    ? kCoffeeCameos[coffeePokeAction_ % kCoffeeCameoCount].quote
                    : kSkins[st.skin].pokeQuote;
      cupSub = (f20.measureWidth(q) <= 148) ? q : kSkins[st.skin].displayName;
      cupSubCol = rgb565(255, 218, 128);
    } else if (macLinked) {
      if (st.skin == SKIN_SILVER_COFFEE) {
        switch (st.mood) {
          case MOOD_WORKING:   cupSub = "冲泡中"; break;
          case MOOD_ATTENTION: cupSub = "待确认"; break;
          case MOOD_DONE:      cupSub = "已满杯"; break;
          default:             cupSub = "静置待机"; break;
        }
      } else {
        switch (st.mood) {
          case MOOD_WORKING:   cupSub = "忙碌中"; break;
          case MOOD_ATTENTION: cupSub = "需确认"; break;
          case MOOD_DONE:      cupSub = "已完成"; break;
          default:             cupSub = "安静待机"; break;
        }
      }
    } else if (st.netMode == NET_WIFI_OK) {
      cupSub = "等待连线";
    }
    drawText(f20, cupSub, 368, 218, cupSubCol, 1);

    // 4. Card 3 (Bottom-Left, 214x164): TODAY COST + IN/OUT
    fillRoundRect(28, 270, 214, 164, 26, cardBg);
    drawRoundRectBorder(28, 270, 214, 164, 26, 1, cardBd);
    drawText(f20, "今日花费", 46, 286, lblCol, 0);

    char costTxt[20];
    if (st.todayCostUSD >= 100.0f) snprintf(costTxt, sizeof(costTxt), "$%.1f", st.todayCostUSD);
    else                           snprintf(costTxt, sizeof(costTxt), "$%.2f", st.todayCostUSD);
    if (n44.measureWidth(costTxt) <= 182) {
      drawText(n44, costTxt, 44, 328, rgb565(110, 231, 183), 0);
    } else {
      drawText(n32, costTxt, 46, 336, rgb565(110, 231, 183), 0);
    }

    char inS[12], outS[12], ioLine[36];
    formatTightTokens(st.todayInTokens, inS, sizeof(inS));
    formatTightTokens(st.todayOutTokens, outS, sizeof(outS));
    snprintf(ioLine, sizeof(ioLine), "入%s 出%s", inS, outS);
    drawText(f20, ioLine, 46, 394, rgb565(100, 116, 139), 0);

    // 5. Card 4 (Bottom-Right, 198x164): AI SIGNAL TILES + VOICE PILL
    fillRoundRect(254, 270, 198, 164, 26, cardBg);
    drawRoundRectBorder(254, 270, 198, 164, 26, 1, cardBd);
    drawText(f20, "AI 任务灯", 272, 286, lblCol, 0);

    struct SigTile { uint16_t cnt; uint16_t col; uint16_t activeBg; };
    SigTile tiles[3] = {
      { st.redCount,    rgb565(251, 113, 133), rgb565(43, 18, 25) },
      { st.yellowCount, rgb565(251, 191,  36), rgb565(42, 33, 13) },
      { st.greenCount,  rgb565( 52, 211, 153), rgb565(13, 38, 31) },
    };
    uint16_t idleTileBg = rgb565(19, 23, 34);
    uint16_t idleDimCol = rgb565(58, 68, 88);
    for (int i = 0; i < 3; i++) {
      int tx = 270 + i * 58;
      bool on = tiles[i].cnt > 0;
      fillRoundRect(tx, 314, 50, 52, 14, on ? tiles[i].activeBg : idleTileBg);
      fillCircle(tx + 25, 324, 4, on ? tiles[i].col : idleDimCol);
      char nbuf[12];
      snprintf(nbuf, sizeof(nbuf), "%u", (unsigned)min<uint16_t>(tiles[i].cnt, 99));
      drawText(n32, nbuf, tx + 25, 333, on ? tiles[i].col : idleDimCol, 1);
    }

    // Voice shortcut pill inside Card 4
    fillRoundRect(270, 380, 166, 38, 19, rgb565(23, 30, 44));
    drawRoundRectBorder(270, 380, 166, 38, 19, 1, rgb565(56, 70, 94));
    drawInlineMicIcon(298, 399, rgb565(226, 232, 240));
    drawText(f20, "语音提问", 316, 388, rgb565(226, 232, 240), 0);
  }

  // ==================== PAGE 1: SCHEME B — BENTO DETAIL & TASKS ====================
  void drawPageSwissDetail(const C6IslandState& st) {
    auto& f20 = gAssets.font20();
    uint16_t cardBg = rgb565(14, 18, 26);
    uint16_t cardBd = rgb565(30, 38, 54);
    uint16_t lblCol = rgb565(126, 139, 163);

    // 1. Top Twin KPI Cards (inset safely inside R62 corners)
    fillRoundRect(40, 26, 194, 76, 20, cardBg);
    drawRoundRectBorder(40, 26, 194, 76, 20, 1, cardBd);
    drawText(f20, "入 / 出", 56, 34, lblCol, 0);
    char inS[12], outS[12], ioVal[36];
    formatTightTokens(st.todayInTokens, inS, sizeof(inS));
    formatTightTokens(st.todayOutTokens, outS, sizeof(outS));
    snprintf(ioVal, sizeof(ioVal), "%s / %s", inS, outS);
    drawText(f20, ioVal, 56, 66, rgb565(238, 244, 252), 0);

    bool doneBtn = (st.greenCount > 0);
    fillRoundRect(246, 26, 194, 76, 20, doneBtn ? rgb565(10, 43, 34) : cardBg);
    drawRoundRectBorder(246, 26, 194, 76, 20, 1, doneBtn ? rgb565(52, 211, 153) : cardBd);
    if (doneBtn) {
      drawText(f20, "✓ 点此已读", 262, 34, rgb565(110, 231, 183), 0);
      char gbuf[24];
      snprintf(gbuf, sizeof(gbuf), "%u 项已完成", (unsigned)st.greenCount);
      drawText(f20, gbuf, 262, 66, rgb565(255, 255, 255), 0);
    } else {
      drawText(f20, "活跃任务", 262, 34, lblCol, 0);
      if (st.taskCount > 0) {
        char tbuf[24];
        snprintf(tbuf, sizeof(tbuf), "%u 项进行中", (unsigned)st.taskCount);
        uint16_t ac = (st.redCount > 0) ? rgb565(251, 113, 133) : rgb565(251, 191, 36);
        drawText(f20, tbuf, 262, 66, ac, 0);
      } else {
        drawText(f20, "当前空闲", 262, 66, rgb565(148, 163, 184), 0);
      }
    }

    // 2. Middle Card: Platform Breakdown (Top 3)
    fillRoundRect(28, 114, 424, 148, 24, cardBg);
    drawRoundRectBorder(28, 114, 424, 148, 24, 1, cardBd);

    uint16_t cols[4] = {
      rgb565(129, 140, 248), rgb565(56, 189, 248),
      rgb565(251, 146, 60),  rgb565(52, 211, 153)
    };
    if (st.appCount == 0) {
      drawText(f20, "今日暂无各平台 Token 消耗", 240, 176, rgb565(100, 116, 139), 1);
    } else {
      int cnt = min<int>(st.appCount, 3);
      for (int i = 0; i < cnt; i++) {
        int ry = 126 + i * 44;
        const auto& a = st.apps[i];
        bool hl = (st.highlightApp0[0] && strcasecmp(a.id, st.highlightApp0) == 0) ||
                  (st.highlightApp1[0] && strcasecmp(a.id, st.highlightApp1) == 0);
        if (hl) {
          fillRoundRect(36, ry - 4, 408, 38, 10, rgb565(14, 38, 60));
        }
        fillCircle(50, ry + 11, 4, cols[i]);
        drawText(f20, a.label, 62, ry, hl ? rgb565(125, 211, 252) : rgb565(241, 245, 249), 0);
        char rt[40], atok[16];
        formatCompactTokens(a.tokens, atok, sizeof(atok));
        snprintf(rt, sizeof(rt), "%s · %u%% · $%.2f", atok, (unsigned)a.percent, a.costUSD);
        drawText(f20, rt, 432, ry, cols[i], 2);

        fillRoundRect(46, ry + 28, 386, 5, 2, rgb565(26, 32, 46));
        int fw = (386 * constrain((int)a.percent, 2, 100)) / 100;
        fillRoundRect(46, ry + 28, fw, 5, 2, cols[i]);
      }
    }

    // 3. Bottom Card: Active AI Tasks with visual CTX mini-bar
    fillRoundRect(28, 274, 424, 168, 24, cardBg);
    drawRoundRectBorder(28, 274, 424, 168, 24, 1, cardBd);

    if (st.taskCount == 0) {
      drawText(f20, "当前无活跃 AI 任务", 240, 346, rgb565(100, 116, 139), 1);
    } else {
      int tcnt = min<int>(st.taskCount, 2);
      for (int i = 0; i < tcnt; i++) {
        int ty = 288 + i * 74;
        if (i > 0) {
          fillRect(46, 354, 388, 1, rgb565(27, 34, 48));
        }
        const auto& t = st.tasks[i];
        bool isRedTask = (strcmp(t.state, "red") == 0);
        uint16_t dc = rgb565(251, 191, 36);
        if (isRedTask)                         dc = rgb565(251, 113, 133);
        else if (strcmp(t.state, "green") == 0) dc = rgb565(52, 211, 153);
        fillCircle(52, ty + 11, 5, dc);
        drawText(f20, t.app, 66, ty, dc, 0);
        if (isRedTask) {
          fillRoundRect(350, ty - 2, 84, 28, 14, rgb565(56, 18, 28));
          drawRoundRectBorder(350, ty - 2, 84, 28, 14, 1, rgb565(251, 113, 133));
          drawText(f20, "去确认", 392, ty + 1, rgb565(253, 164, 175), 1);
        } else if (t.ctxPercent > 0) {
          fillRoundRect(312, ty + 8, 58, 7, 3, rgb565(29, 36, 52));
          int cw = (58 * constrain((int)t.ctxPercent, 4, 100)) / 100;
          fillRoundRect(312, ty + 8, cw, 7, 3, dc);
          char ctx[12];
          snprintf(ctx, sizeof(ctx), "%u%%", (unsigned)t.ctxPercent);
          drawText(f20, ctx, 432, ty, rgb565(148, 163, 184), 2);
        }
        drawWrappedText(f20, t.title, 66, ty + 28, 360, 1, rgb565(220, 228, 240));
      }
    }
  }

  // ==================== PAGE 2: QUIET SETTINGS & DUAL BOOT ====================
  void drawMiniBatteryBadge(int x, int y, const C6IslandState& st) {
    bool chgGreen = st.isCharging || (st.isChargeDone && st.isUsbPowered);
    uint16_t borderCol = chgGreen ? rgb565(52, 211, 153)
                       : (st.batteryPct <= 20 ? rgb565(251, 113, 133) : rgb565(126, 138, 156));
    uint16_t fillCol = chgGreen ? rgb565(52, 211, 153)
                     : (st.batteryPct <= 20 ? rgb565(251, 113, 133) : rgb565(215, 224, 238));
    drawRoundRectBorder(x, y, 26, 13, 3, 1, borderCol);
    fillRect(x + 26, y + 4, 2, 5, borderCol);
    int innerW = (20 * constrain(st.batteryPct, 0, 100)) / 100;
    if (innerW > 0) {
      fillRect(x + 3, y + 3, innerW, 7, fillCol);
    }
    // Crisp tiny charging chevron/bolt accent inside battery bar when actively charging
    if (st.isCharging) {
      uint16_t bolt = rgb565(6, 20, 16);
      fillRect(x + 12, y + 4, 2, 3, bolt);
      fillRect(x + 11, y + 6, 4, 1, bolt);
      fillRect(x + 12, y + 7, 2, 2, bolt);
    }
  }

  void drawPageSwissSettings(const C6IslandState& st) {
    auto& f20 = gAssets.font20();

    char leftHdr[32], rightHdr[40];
    snprintf(leftHdr, sizeof(leftHdr), "PIN %s", st.pairCode);
    uint16_t battCol = rgb565(145, 156, 176);
    if (st.isCharging && st.batteryMv > 0) {
      snprintf(rightHdr, sizeof(rightHdr), "充电中 %d%% · %.2fV", st.batteryPct, st.batteryMv / 1000.0f);
      battCol = rgb565(52, 211, 153);
    } else if (st.isChargeDone && st.isUsbPowered && st.batteryMv > 0) {
      snprintf(rightHdr, sizeof(rightHdr), "已充满 %.2fV", st.batteryMv / 1000.0f);
      battCol = rgb565(52, 211, 153);
    } else if (st.batteryPresent && st.batteryMv > 0) {
      snprintf(rightHdr, sizeof(rightHdr), "电量 %d%% · %.2fV", st.batteryPct, st.batteryMv / 1000.0f);
      if (st.batteryPct <= 20) battCol = rgb565(251, 191, 36);
    } else if (st.batteryPresent) {
      snprintf(rightHdr, sizeof(rightHdr), "电量 %d%%", st.batteryPct);
    } else {
      snprintf(rightHdr, sizeof(rightHdr), "USB 供电");
    }
    drawText(f20, leftHdr, 68, 30, rgb565(104, 210, 255), 0);
    drawText(f20, rightHdr, 412, 30, battCol, 2);

    for (uint8_t i = 0; i < SKIN_COUNT; i++) {
      int col = i % 3;
      int row = i / 3;
      int bx = 42 + col * 134;
      int by = 68 + row * 84;
      bool sel = (st.skin == (SkinId)i);
      drawRoundRectBorder(bx, by, 124, 76, 16, sel ? 2 : 1,
                          sel ? rgb565(245, 248, 255) : rgb565(34, 40, 52));
      const C6SpriteBlob* icon = gAssets.getMiniIcon((SkinId)i);
      if (icon) drawSpriteC6S(icon, bx + 38, by + 2);
      drawText(f20, kSkins[i].displayName, bx + 62, by + 49,
               sel ? rgb565(255, 255, 255) : rgb565(145, 156, 176), 1);
    }

    drawText(f20, "亮度", 46, 260, rgb565(145, 156, 176), 0);
    fillRoundRect(102, 268, 276, 6, 3, rgb565(32, 38, 50));
    int bFill = (276 * constrain((int)st.brightness, 20, 100)) / 100;
    fillRoundRect(102, 268, bFill, 6, 3, rgb565(245, 248, 255));
    fillCircle(102 + bFill, 271, 9, rgb565(255, 255, 255));
    char bTxt[12];
    snprintf(bTxt, sizeof(bTxt), "%u%%", (unsigned)st.brightness);
    drawText(f20, bTxt, 434, 260, rgb565(190, 200, 218), 2);

    drawRoundRectBorder(44, 308, 124, 42, 21, 1, st.rotate180 ? rgb565(245, 248, 255) : rgb565(46, 54, 68));
    drawText(f20, st.rotate180 ? "180° 开" : "180° 关", 106, 317,
             st.rotate180 ? rgb565(255, 255, 255) : rgb565(155, 166, 184), 1);

    drawRoundRectBorder(178, 308, 134, 42, 21, 1, st.shakeToTalk ? rgb565(245, 248, 255) : rgb565(46, 54, 68));
    drawText(f20, st.shakeToTalk ? "摇一摇 开" : "摇一摇 关", 245, 317,
             st.shakeToTalk ? rgb565(255, 255, 255) : rgb565(155, 166, 184), 1);

    drawRoundRectBorder(322, 308, 114, 42, 21, 1, rgb565(46, 54, 68));
    drawText(f20, "配网", 379, 317, rgb565(155, 166, 184), 1);

    drawRoundRectBorder(64, 370, 352, 46, 23, 1, rgb565(168, 118, 255));
    drawText(f20, "切换到原版小智 AI（双系统）", 240, 381, rgb565(216, 184, 255), 1);

    bool macLinked = st.hasEverSynced && ((millis() - st.lastSyncMs) < MAC_LINK_TIMEOUT_MS);
    const char* netFoot = (st.netMode == NET_WIFI_OK)
                          ? st.ipStr
                          : (macLinked ? "USB 已直连 Mac · 点「配网」启无线" : "等待 Mac 配对（USB / WiFi）");
    drawText(f20, netFoot, 240, 426, macLinked ? rgb565(110, 231, 183) : rgb565(110, 122, 142), 1);
  }

  // ==================== OVERLAYS ====================
  void drawPageDots(PageId active) {
    int baseX = 240 - 20;
    for (int i = 0; i < PAGE_COUNT; i++) {
      bool sel = (i == (int)active);
      int w = sel ? 16 : 5;
      fillRoundRect(baseX, 464, w, 4, 2, sel ? rgb565(235, 240, 250) : rgb565(56, 64, 78));
      baseX += w + 8;
    }
  }

  void drawHudToast(const char* msg) {
    auto& f20 = gAssets.font20();
    int tw = f20.measureWidth(msg);
    int pw = constrain(tw + 38, 140, 360);
    int px = 240 - pw / 2;
    fillRoundRect(px, 68, pw, 36, 18, rgb565(18, 22, 32), 235);
    drawRoundRectBorder(px, 68, pw, 36, 18, 1, rgb565(78, 92, 116));
    drawText(f20, msg, 240, 76, rgb565(245, 248, 255), 1);
  }

  void drawVoiceWhisperOverlay(const C6IslandState& st, uint32_t nowMs) {
    auto& f20 = gAssets.font20();
    fillRect(0, 168, SCREEN_W, 312, rgb565(0, 0, 0), 232);
    uint16_t edgeCol = (st.voicePhase == VOICE_ERROR) ? rgb565(251, 113, 133) : rgb565(56, 189, 248);
    drawRoundRectBorder(3, 3, 474, 474, 54, 3, edgeCol, 175);

    uint16_t wCols[7] = {
      rgb565(34, 211, 238), rgb565(56, 189, 248), rgb565(99, 102, 241),
      rgb565(168, 85, 247), rgb565(99, 102, 241), rgb565(56, 189, 248), rgb565(34, 211, 238)
    };
    float amp = (st.voicePhase == VOICE_LISTENING || st.voicePhase == VOICE_SPEAKING)
                ? max(0.28f, st.voiceLevel / 100.0f)
                : (st.voicePhase == VOICE_THINKING ? 0.35f : 0.08f);
    for (int i = 0; i < 7; i++) {
      float wave = 0.5f + 0.5f * sinf(nowMs * 0.012f + i * 0.9f);
      int bh = max(8, (int)((10 + 34 * wave) * amp));
      fillRoundRect(186 + i * 17, 224 - bh / 2, 7, bh, 3, wCols[i]);
    }

    drawWrappedText(f20, st.voiceHeard, 48, 266, 384, 1, rgb565(125, 211, 252));
    drawWrappedText(f20, st.voiceReply, 48, 304, 384, 4, rgb565(248, 250, 255));
  }

  void drawApprovalModal(const C6IslandState& st) {
    if (st.taskCount == 0) return;
    uint8_t idx = (st.approvalTaskIndex < st.taskCount) ? st.approvalTaskIndex : 0;
    const TaskEntry& tk = st.tasks[idx];
    auto& f20 = gAssets.font20();

    fillRect(0, 0, SCREEN_W, SCREEN_H, rgb565(0, 0, 0), 236);
    fillRoundRect(32, 64, 416, 352, 28, rgb565(14, 18, 26));
    drawRoundRectBorder(32, 64, 416, 352, 28, 2, rgb565(251, 113, 133));

    // Header: App + "待确认" crimson pill
    fillCircle(54, 95, 6, rgb565(251, 113, 133));
    drawText(f20, tk.app[0] ? tk.app : "AI 任务", 68, 84, rgb565(251, 113, 133), 0);
    fillRoundRect(346, 80, 84, 28, 14, rgb565(56, 18, 28));
    drawText(f20, "待确认", 388, 83, rgb565(253, 164, 175), 1);

    // Reason / Tool summary
    const char* sub = tk.subtitle[0] ? tk.subtitle : "等待你的操作确认";
    drawWrappedText(f20, sub, 52, 120, 376, 1, rgb565(253, 224, 71));
    fillRect(52, 152, 376, 1, rgb565(30, 38, 54));

    // Task title / command (up to 2 crisp wrapped lines)
    drawWrappedText(f20, tk.title[0] ? tk.title : "请查看 Mac 终端或窗口确认详情",
                    52, 164, 376, 2, rgb565(241, 245, 249));

    // Primary Approve Button
    fillRoundRect(50, 244, 380, 58, 20, rgb565(16, 148, 102));
    drawRoundRectBorder(50, 244, 380, 58, 20, 1, rgb565(110, 231, 183));
    drawText(f20, "✓ 允许 / 确认执行", 240, 261, rgb565(255, 255, 255), 1);

    // Secondary Reject Button (Bottom-Left)
    fillRoundRect(50, 318, 182, 50, 18, rgb565(56, 18, 28));
    drawRoundRectBorder(50, 318, 182, 50, 18, 1, rgb565(251, 113, 133));
    drawText(f20, "✕ 拒绝", 141, 331, rgb565(253, 164, 175), 1);

    // Secondary Jump-to-Mac Button (Bottom-Right)
    fillRoundRect(248, 318, 182, 50, 18, rgb565(23, 30, 44));
    drawRoundRectBorder(248, 318, 182, 50, 18, 1, rgb565(78, 92, 116));
    drawText(f20, "切到 Mac", 339, 331, rgb565(226, 232, 240), 1);

    // Subtle dismiss hint
    drawText(f20, "点空白处可先收起", 240, 384, rgb565(100, 116, 139), 1);
  }

  void drawDualBootModal() {
    auto& f20 = gAssets.font20();
    fillRect(0, 0, SCREEN_W, SCREEN_H, rgb565(0, 0, 0), 232);
    fillRoundRect(54, 126, 372, 236, 28, rgb565(16, 18, 24));
    drawRoundRectBorder(54, 126, 372, 236, 28, 1, rgb565(168, 118, 255));
    drawText(f20, "切换到原版小智 AI？", 240, 156, rgb565(255, 255, 255), 1);
    drawWrappedText(f20, "重启进入出厂原版小智；之后断电重开即可自动回到瑞士极简灵动岛。",
                    80, 198, 320, 3, rgb565(168, 178, 196));
    drawRoundRectBorder(78, 296, 150, 46, 23, 1, rgb565(64, 72, 88));
    drawText(f20, "取消", 153, 309, rgb565(200, 210, 226), 1);
    fillRoundRect(252, 296, 150, 46, 23, rgb565(126, 72, 220));
    drawText(f20, "确认重启", 327, 309, rgb565(255, 255, 255), 1);
  }

  void drawPortalOverlay(const C6IslandState& st) {
    auto& f20 = gAssets.font20();
    drawText(f20, "MAC 配对 · PAIRING", 240, 56, rgb565(125, 211, 252), 1);
    fillRect(68, 94, 344, 1, rgb565(34, 40, 54));

    char line3[64], sub[64];
    snprintf(line3, sizeof(line3), "配对码  %s  ·  插线即自动同步", st.pairCode);
    snprintf(sub, sizeof(sub), "备用热点  %s (192.168.4.1)", st.apSsid);
    drawText(f20, "1. USB 连接 Mac 打开 AI 灵动岛", 58, 134, rgb565(242, 246, 252), 0);
    drawText(f20, "2. 菜单栏点「通过 USB 配网配对」", 58, 186, rgb565(242, 246, 252), 0);
    drawText(f20, line3, 58, 238, rgb565(110, 231, 183), 0);
    drawText(f20, sub, 58, 296, rgb565(138, 150, 172), 0);

    drawRoundRectBorder(96, 384, 288, 48, 24, 1, rgb565(104, 118, 142));
    drawText(f20, "先离线查看方屏主界面", 240, 396, rgb565(240, 246, 255), 1);
  }
};

extern RendererC6 gRenderer;
