#pragma once
#include <Arduino.h>
#include <LovyanGFX.hpp>
#include <math.h>
#include <string.h>
#include <time.h>
#include "config.h"
#include "state.h"
#include "assets.h"

// Subclass ST7789 to keep the display's crisp factory-calibrated VCOM/Gamma
struct Panel_ST7789_Native : public lgfx::Panel_ST7789 {
protected:
  const uint8_t* getInitCommands(uint8_t listno) const override {
    static constexpr uint8_t list0[] = {
      CMD_SLPOUT, 0 + CMD_INIT_DELAY, 120,
      CMD_NORON,  0,
      CMD_IDMOFF, 0,
      CMD_DISPON, 0,
      0xFF, 0xFF,
    };
    return (listno == 0) ? list0 : nullptr;
  }
};

// ============================================================================
// LovyanGFX Display Driver for GOOUUU ESP32-S3-CAM V1.5 + bread-compact-wifi-s3cam
// Physical ST7789 240x320 IPS over SPI3_HOST @ 40MHz DMA -> Rotated to 320x240 Landscape
// ============================================================================
class LGFX_S3Cam : public lgfx::LGFX_Device {
  Panel_ST7789_Native panel_;
  lgfx::Bus_SPI       bus_;
  lgfx::Light_PWM     light_;

public:
  LGFX_S3Cam() {
    {
      auto cfg = bus_.config();
      cfg.spi_host    = SPI3_HOST;
      cfg.spi_mode    = 0;
      cfg.freq_write  = 40000000;
      cfg.freq_read   = 16000000;
      cfg.spi_3wire   = false;
      cfg.use_lock    = true;
      cfg.dma_channel = SPI_DMA_CH_AUTO;
      cfg.pin_sclk    = LCD_PIN_CLK;
      cfg.pin_mosi    = LCD_PIN_MOSI;
      cfg.pin_miso    = -1;
      cfg.pin_dc      = LCD_PIN_DC;
      bus_.config(cfg);
      panel_.setBus(&bus_);
    }
    {
      auto cfg = panel_.config();
      cfg.pin_cs           = LCD_PIN_CS;
      cfg.pin_rst          = LCD_PIN_RST;
      cfg.pin_busy         = -1;
      cfg.panel_width      = PANEL_W;  // Physical 240
      cfg.panel_height     = PANEL_H;  // Physical 320
      cfg.memory_width     = PANEL_W;
      cfg.memory_height    = PANEL_H;
      cfg.offset_x         = 0;
      cfg.offset_y         = 0;
      cfg.offset_rotation  = 0;
      cfg.dummy_read_pixel = 16;
      cfg.dummy_read_bits  = 1;
      cfg.readable         = false;
      cfg.invert           = true;   // IPS panel (DISPLAY_INVERT_COLOR = true)
      cfg.rgb_order        = true;   // Standard RGB order (matches xiaozhi-esp32 DISPLAY_RGB_ORDER = RGB)
      cfg.dlen_16bit       = false;
      cfg.bus_shared       = false;
      panel_.config(cfg);
    }
    {
      auto cfg = light_.config();
      cfg.pin_bl      = LCD_PIN_BLK;
      cfg.invert      = false;
      cfg.freq        = 44100;
      cfg.pwm_channel = 7;
      light_.config(cfg);
      panel_.setLight(&light_);
    }
    setPanel(&panel_);
  }
};

// ============================================================================
// Proposal B: 320x240 Landscape Split-Column Frosted-Glass Desk Dashboard
// - Left column (108px): StandBy Clock + Date + Mascot Stage + Coffee Status Pill + Active/Codex 5h
// - Right top   (184px): Mac-Notch 3-Bulb Traffic-Light Stadium Capsule (停冲 / 冲泡 / 满杯)
// - Right bottom(184px): Today Token Usage & Multi-Platform Brand-Logo Quota Card
//                        (Google 4-Color Gemini, OpenAI Emerald Codex, Anthropic Claude, Qwen, etc.)
// ============================================================================
class IslandRenderer {
public:
  bool begin() {
    tft_.init();
    tft_.setRotation(1); // 320x240 Landscape (rotate180 switches to 3)
    tft_.setBrightness(245);
    tft_.fillScreen(TFT_BLACK);

    canvas_.setColorDepth(16);
    canvas_.setPsram(true);
    if (!canvas_.createSprite(SCREEN_W, SCREEN_H)) {
      Serial.println("[Renderer] Failed to allocate 320x240 PSRAM canvas!");
      return false;
    }
    canvas_.setTextDatum(MC_DATUM);

    // Precompute smooth 320x240 backlit frosted-slate wallpaper in PSRAM
    bgBuf_ = (uint16_t*)heap_caps_malloc((size_t)SCREEN_W * SCREEN_H * 2, MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT);
    if (bgBuf_) {
      buildFrostedWallpaper();
    }

    // Precompute 96x96 smooth radial Gaussian glow LUT for traffic-light halos
    glowLut_ = (uint8_t*)heap_caps_malloc(96 * 96, MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT);
    if (glowLut_) {
      for (int y = 0; y < 96; y++) {
        float dy = (y - 47.5f) / 48.0f;
        for (int x = 0; x < 96; x++) {
          float dx = (x - 47.5f) / 48.0f;
          float d2 = dx * dx + dy * dy;
          if (d2 >= 1.0f) {
            glowLut_[y * 96 + x] = 0;
          } else {
            float f = 1.0f - d2;
            f = f * f * f;
            glowLut_[y * 96 + x] = (uint8_t)(f * 255.0f);
          }
        }
      }
    }

    Serial.println("[Renderer] 320x240 Landscape Split-Column Dashboard (Proposal B) ready.");
    return true;
  }

  void applyHardwarePrefs(uint8_t brightness, bool rot180) {
    if (brightness != curBrightness_) {
      curBrightness_ = brightness;
      tft_.setBrightness(brightness);
    }
    if (rot180 != curRot180_) {
      curRot180_ = rot180;
      tft_.setRotation(rot180 ? 3 : 1);
    }
  }

  void renderFrame(const IslandState& st, uint32_t nowMs) {
    applyHardwarePrefs(st.brightness, st.rotate180);

    if (st.pokeNonce != lastPokeNonce_) {
      lastPokeNonce_ = st.pokeNonce;
      pokeHopStartMs_ = nowMs;
    }

    if (st.netMode == NET_PORTAL_AP && !st.hidePortalOverlay) {
      renderPortalScreen(st, nowMs);
      canvas_.pushSprite(&tft_, 0, 0);
      return;
    }

    float t = nowMs / 1000.0f;
    bool macLinked = (st.linkSource != LINK_NONE) && ((nowMs - st.lastSyncMs) < MAC_LINK_TIMEOUT_MS);
    bool isLocalDemo = st.localPreviewActive;
    MoodId effectiveMood = isLocalDemo ? st.localPreviewMood : (macLinked ? st.mood : MOOD_IDLE);

    uint16_t showRed    = macLinked ? st.redCount    : 0;
    uint16_t showYellow = macLinked ? st.yellowCount : 0;
    uint16_t showGreen  = macLinked ? st.greenCount  : 0;
    const char* redApps    = macLinked ? st.redApps    : "";
    const char* yellowApps = macLinked ? st.yellowApps : "";
    const char* greenApps  = macLinked ? st.greenApps  : "";

    uint64_t showUsageTotal = macLinked ? st.usageTotalTokens : 0;
    uint32_t showCostCents  = macLinked ? st.usageCostCents   : 0;
    uint64_t showBudget     = macLinked ? st.usageDailyBudget : 0;
    int16_t  showCodex5h    = macLinked ? st.codex5hPct       : -1;
    uint8_t  showAppCount   = macLinked ? st.usageAppCount    : 0;
    UsageAppEntry showApps[4];
    for (uint8_t i = 0; i < min<uint8_t>(4, showAppCount); i++) {
      showApps[i] = st.usageApps[i];
    }

    if (isLocalDemo) {
      showRed    = (effectiveMood == MOOD_ATTENTION) ? 1 : 0;
      showYellow = (effectiveMood == MOOD_WORKING)   ? 2 : (effectiveMood == MOOD_ATTENTION ? 1 : 0);
      showGreen  = (effectiveMood == MOOD_DONE)      ? 1 : 0;
      redApps    = (showRed > 0)    ? "Claude" : "";
      yellowApps = (showYellow > 0) ? "Gemini x2" : "";
      greenApps  = (showGreen > 0)  ? "Codex" : "";
      showUsageTotal = 140400000ULL;
      showCostCents  = 11512;
      showBudget     = 0;
      showCodex5h    = 18;
      showAppCount   = 4;
      showApps[0].brand = BRAND_GEMINI; showApps[0].tokens = 89000000ULL; showApps[0].pct = 64;
      showApps[1].brand = BRAND_CODEX;  showApps[1].tokens = 31000000ULL; showApps[1].pct = 22;
      showApps[2].brand = BRAND_CLAUDE; showApps[2].tokens = 14000000ULL; showApps[2].pct = 10;
      showApps[3].brand = BRAND_QWEN;   showApps[3].tokens =  6400000ULL; showApps[3].pct =  4;
    }

    // 1. Copy precomputed backlit frosted-slate 320x240 wallpaper into PSRAM canvas
    uint16_t* fb = (uint16_t*)canvas_.getBuffer();
    if (fb && bgBuf_) {
      memcpy(fb, bgBuf_, (size_t)SCREEN_W * SCREEN_H * 2);
    } else {
      canvas_.fillScreen(rgb565(26, 33, 50));
    }

    // 2. Left Column (x=10..118, y=10..230): Clock + Mascot Stage + Status Pill + Active/Codex5h
    drawLeftColumn(st, effectiveMood, macLinked, isLocalDemo,
                   showRed, showYellow, showGreen, redApps, yellowApps, greenApps,
                   showUsageTotal, showBudget, showCodex5h, t, nowMs);

    // 3. Right Top (x=126..310, y=10..82): Mac-Notch 3-Bulb Traffic-Light Capsule
    drawRightTrafficLights(showRed, showYellow, showGreen, t);

    // 4. Right Bottom (x=126..310, y=90..230): Company-Brand Token Usage & Quota Dashboard
    drawRightUsageDashboard(showUsageTotal, showCostCents, showBudget, showAppCount, showApps);

    // 5. Single 40MHz DMA push — silky 30fps, zero tearing
    canvas_.pushSprite(&tft_, 0, 0);
  }

private:
  LGFX_S3Cam tft_;
  LGFX_Sprite canvas_;
  uint16_t* bgBuf_ = nullptr;
  uint8_t* glowLut_ = nullptr;

  uint8_t curBrightness_ = 245;
  bool curRot180_ = false;
  uint32_t lastPokeNonce_ = 0;
  uint32_t pokeHopStartMs_ = 0;

  static inline uint16_t rgb565(uint8_t r, uint8_t g, uint8_t b) {
    return ((uint16_t)(r & 0xF8) << 8) | ((uint16_t)(g & 0xFC) << 3) | (b >> 3);
  }

  static inline uint16_t blend565(uint16_t bg, uint16_t fg, uint8_t alpha) {
    if (alpha == 0) return bg;
    if (alpha >= 252) return fg;
    uint32_t inv = 255 - alpha;
    uint32_t br = (bg >> 11) & 0x1F, bgc = (bg >> 5) & 0x3F, bb = bg & 0x1F;
    uint32_t fr = (fg >> 11) & 0x1F, fgc = (fg >> 5) & 0x3F, fb = fg & 0x1F;
    uint32_t r = (fr * alpha + br * inv + 127) / 255;
    uint32_t g = (fgc * alpha + bgc * inv + 127) / 255;
    uint32_t b = (fb * alpha + bb * inv + 127) / 255;
    return (uint16_t)((r << 11) | (g << 5) | b);
  }

  static inline uint16_t addGlow565(uint16_t bg, uint8_t gr, uint8_t gg, uint8_t gb, uint8_t alpha) {
    if (alpha < 4) return bg;
    int br = ((bg >> 11) & 0x1F) << 3;
    int bgc = ((bg >> 5) & 0x3F) << 2;
    int bb = (bg & 0x1F) << 3;
    int r = min(255, br + ((gr * alpha) >> 8));
    int g = min(255, bgc + ((gg * alpha) >> 8));
    int b = min(255, bb + ((gb * alpha) >> 8));
    return rgb565((uint8_t)r, (uint8_t)g, (uint8_t)b);
  }

  static inline int frostGrain(int x, int y) {
    uint32_t h = (uint32_t)(x * 374761393U) ^ (uint32_t)(y * 668265263U);
    h = (h ^ (h >> 13)) * 1274126177U;
    return (int)((h >> 24) & 0x07) - 3;
  }

  static inline void formatTokensCompact(uint64_t count, char* buf, size_t len) {
    if (count >= 1000000000ULL) {
      snprintf(buf, len, "%.1fB", (double)count / 1e9);
    } else if (count >= 1000000ULL) {
      double m = (double)count / 1e6;
      if (m >= 100.0) snprintf(buf, len, "%.0fM", m);
      else if (m >= 10.0) snprintf(buf, len, "%.0fM", m);
      else snprintf(buf, len, "%.1fM", m);
    } else if (count >= 1000ULL) {
      double k = (double)count / 1e3;
      if (k >= 100.0) snprintf(buf, len, "%.0fK", k);
      else snprintf(buf, len, "%.1fK", k);
    } else {
      snprintf(buf, len, "%llu", (unsigned long long)count);
    }
  }

  static inline uint16_t sampleBrandBar565(BrandId brand, float t) {
    t = constrain(t, 0.0f, 1.0f);
    if (brand == BRAND_GEMINI) {
      // Unmistakable Google 4-color spectrum: Blue -> Green -> Yellow -> Red
      uint8_t r, g, b;
      if (t < 0.42f) {
        float u = t / 0.42f;
        r = (uint8_t)(66 + (52 - 66) * u);
        g = (uint8_t)(133 + (168 - 133) * u);
        b = (uint8_t)(244 + (83 - 244) * u);
      } else if (t < 0.74f) {
        float u = (t - 0.42f) / 0.32f;
        r = (uint8_t)(52 + (251 - 52) * u);
        g = (uint8_t)(168 + (188 - 168) * u);
        b = (uint8_t)(83 + (4 - 83) * u);
      } else {
        float u = (t - 0.74f) / 0.26f;
        r = (uint8_t)(251 + (234 - 251) * u);
        g = (uint8_t)(188 + (67 - 188) * u);
        b = (uint8_t)(4 + (53 - 4) * u);
      }
      return rgb565(r, g, b);
    }
    const BrandMeta& bm = kBrands[(brand < BRAND_COUNT) ? brand : BRAND_GEMINI];
    uint8_t r = (uint8_t)(bm.r1 + (bm.r2 - bm.r1) * t);
    uint8_t g = (uint8_t)(bm.g1 + (bm.g2 - bm.g1) * t);
    uint8_t b = (uint8_t)(bm.b1 + (bm.b2 - bm.b1) * t);
    return rgb565(r, g, b);
  }

  void buildFrostedWallpaper() {
    for (int y = 0; y < SCREEN_H; y++) {
      float fy = y / (float)(SCREEN_H - 1);
      for (int x = 0; x < SCREEN_W; x++) {
        float fx = x / (float)(SCREEN_W - 1);
        float r = 34.0f - 12.0f * fy + 7.0f * (1.0f - fabsf(fx - 0.65f));
        float g = 42.0f - 14.0f * fy + 9.0f * (1.0f - fabsf(fx - 0.55f));
        float b = 61.0f - 18.0f * fy + 14.0f * (1.0f - fabsf(fx - 0.60f));

        // Ambient cool ice-blue bokeh orb (top-right behind traffic capsule)
        float dx1 = (x - SCREEN_W * 0.80f) / 140.0f;
        float dy1 = (y - SCREEN_H * 0.24f) / 105.0f;
        float d1 = dx1 * dx1 + dy1 * dy1;
        if (d1 < 1.0f) {
          float k = (1.0f - d1);
          k = k * k;
          r += 16.0f * k;
          g += 30.0f * k;
          b += 46.0f * k;
        }

        // Ambient twilight indigo bokeh orb (lower-left behind mascot column)
        float dx2 = (x - SCREEN_W * 0.16f) / 140.0f;
        float dy2 = (y - SCREEN_H * 0.78f) / 110.0f;
        float d2 = dx2 * dx2 + dy2 * dy2;
        if (d2 < 1.0f) {
          float k = (1.0f - d2);
          k = k * k;
          r += 18.0f * k;
          g += 14.0f * k;
          b += 34.0f * k;
        }

        int gr = frostGrain(x, y);
        uint8_t ir = (uint8_t)constrain((int)r + gr, 0, 255);
        uint8_t ig = (uint8_t)constrain((int)g + gr, 0, 255);
        uint8_t ib = (uint8_t)constrain((int)b + gr, 0, 255);
        bgBuf_[y * SCREEN_W + x] = __builtin_bswap16(rgb565(ir, ig, ib));
      }
    }
  }

  void drawFrostedGlassPanel(int x, int y, int w, int h, int rad,
                             uint8_t tintR, uint8_t tintG, uint8_t tintB,
                             uint8_t fillAlpha, uint8_t rimR, uint8_t rimG, uint8_t rimB,
                             uint8_t topRimAlpha = 96, uint8_t botRimAlpha = 42) {
    uint16_t* fb = (uint16_t*)canvas_.getBuffer();
    if (!fb) return;

    int x0 = max(0, x);
    int y0 = max(0, y);
    int x1 = min(SCREEN_W - 1, x + w - 1);
    int y1 = min(SCREEN_H - 1, y + h - 1);
    float rf = (float)rad;

    int innerLeft   = x + rad;
    int innerRight  = x + w - 1 - rad;
    int innerTop    = y + rad;
    int innerBottom = y + h - 1 - rad;

    for (int py = y0; py <= y1; py++) {
      uint16_t* row = fb + py * SCREEN_W;
      float vy = (py - y) / (float)max(1, h - 1);

      int sheen = (vy < 0.32f) ? (int)((1.0f - vy / 0.32f) * 18.0f) : 0;
      uint8_t tr = (uint8_t)min(255, (int)tintR + sheen);
      uint8_t tg = (uint8_t)min(255, (int)tintG + sheen);
      uint8_t tb = (uint8_t)min(255, (int)tintB + sheen);
      uint16_t tintCol = rgb565(tr, tg, tb);
      uint8_t rimA = (uint8_t)(topRimAlpha + (int)((botRimAlpha - topRimAlpha) * vy));
      uint16_t rimCol = rgb565(rimR, rimG, rimB);

      int dyCorner = 0;
      if (py < innerTop) dyCorner = innerTop - py;
      else if (py > innerBottom) dyCorner = py - innerBottom;

      for (int px = x0; px <= x1; px++) {
        int dxCorner = 0;
        if (px < innerLeft) dxCorner = innerLeft - px;
        else if (px > innerRight) dxCorner = px - innerRight;

        float distToEdge;
        if (dxCorner > 0 && dyCorner > 0) {
          distToEdge = sqrtf((float)(dxCorner * dxCorner + dyCorner * dyCorner)) - rf;
        } else {
          int dxEdge = min(px - x, (x + w - 1) - px);
          int dyEdge = min(py - y, (y + h - 1) - py);
          distToEdge = -(float)min(dxEdge, dyEdge);
        }

        if (distToEdge > 0.75f) continue;

        uint16_t bg = __builtin_bswap16(row[px]);
        float cov = constrain(0.75f - distToEdge, 0.0f, 1.0f);
        uint8_t fa = (uint8_t)(fillAlpha * cov);
        uint16_t out = blend565(bg, tintCol, fa);

        if (distToEdge > -1.35f) {
          float rimCov = cov * constrain((distToEdge + 1.35f) / 1.35f, 0.0f, 1.0f);
          out = blend565(out, rimCol, (uint8_t)(rimA * rimCov));
        }

        row[px] = __builtin_bswap16(out);
      }
    }
  }

  void drawRadialGlow(int cx, int cy, int rad, uint8_t cr, uint8_t cg, uint8_t cb, float intensity) {
    if (!glowLut_ || intensity <= 0.01f) return;
    uint16_t* fb = (uint16_t*)canvas_.getBuffer();
    if (!fb) return;

    int x0 = max(0, cx - rad);
    int x1 = min(SCREEN_W - 1, cx + rad - 1);
    int y0 = max(0, cy - rad);
    int y1 = min(SCREEN_H - 1, cy + rad - 1);
    int scale = (int)(intensity * 256.0f);
    int diam = rad * 2;

    for (int y = y0; y <= y1; y++) {
      int ly = ((y - (cy - rad)) * 96) / diam;
      if (ly < 0 || ly >= 96) continue;
      const uint8_t* lutRow = glowLut_ + ly * 96;
      uint16_t* fbRow = fb + y * SCREEN_W;
      for (int x = x0; x <= x1; x++) {
        int lx = ((x - (cx - rad)) * 96) / diam;
        if (lx < 0 || lx >= 96) continue;
        uint32_t a = (lutRow[lx] * scale) >> 8;
        if (a < 5) continue;
        if (a > 255) a = 255;
        uint16_t bg = __builtin_bswap16(fbRow[x]);
        fbRow[x] = __builtin_bswap16(addGlow565(bg, cr, cg, cb, (uint8_t)a));
      }
    }
  }

  // Smooth rounded horizontal brand-gradient bar (direct framebuffer alpha-blended capsule)
  void drawBrandProgressBar(int x, int y, int w, int h, float fillFrac, BrandId brand) {
    uint16_t* fb = (uint16_t*)canvas_.getBuffer();
    if (!fb || w <= 2 || h <= 1) return;

    float rf = h * 0.5f;
    float cy = y + rf - 0.5f;
    int fillW = (fillFrac > 0.0f) ? max(h, (int)roundf(w * constrain(fillFrac, 0.0f, 1.0f))) : 0;

    for (int py = max(0, y); py <= min(SCREEN_H - 1, y + h - 1); py++) {
      uint16_t* row = fb + py * SCREEN_W;
      float dy = py - cy;
      for (int px = max(0, x); px <= min(SCREEN_W - 1, x + w - 1); px++) {
        float dx = 0.0f;
        if (px < x + rf) dx = (x + rf - 0.5f) - px;
        else if (px > x + w - 1 - rf) dx = px - (x + w - 0.5f - rf);
        float dist = (dx > 0.0f) ? (sqrtf(dx * dx + dy * dy) - rf) : (fabsf(dy) - rf);
        if (dist > 0.5f) continue;
        float cov = constrain(0.5f - dist, 0.0f, 1.0f);

        uint16_t bg = __builtin_bswap16(row[px]);
        uint16_t track = blend565(bg, TFT_WHITE, (uint8_t)(28.0f * cov));

        int relX = px - x;
        if (relX < fillW) {
          float t = (fillW > 1) ? (relX / (float)(fillW - 1)) : 0.0f;
          uint16_t fg = sampleBrandBar565(brand, t);
          // Round the right cap of the filled bar cleanly
          float fcov = cov;
          if (relX >= fillW - (int)ceilf(rf)) {
            float fdx = px - (x + fillW - 0.5f - rf);
            if (fdx > 0.0f) {
              float fdist = sqrtf(fdx * fdx + dy * dy) - rf;
              fcov = min(fcov, constrain(0.5f - fdist, 0.0f, 1.0f));
            }
          }
          if (fcov > 0.01f) {
            track = blend565(track, fg, (uint8_t)(255.0f * fcov));
          }
        }
        row[px] = __builtin_bswap16(track);
      }
    }
  }

  // Stacked multi-company usage bar with crisp 2px dark gaps & exact company brand gradients
  void drawStackedBrandUsageBar(int x, int y, int w, int h,
                                uint64_t totalTokens, uint64_t dailyBudget,
                                uint8_t count, const UsageAppEntry* apps) {
    uint16_t* fb = (uint16_t*)canvas_.getBuffer();
    if (!fb || w <= 4 || h <= 2) return;

    float rf = h * 0.5f;
    float cy = y + rf - 0.5f;

    bool exceeded = (dailyBudget > 0 && totalTokens >= dailyBudget);
    int targetW = w;
    if (dailyBudget > 0 && !exceeded) {
      float ratio = (float)((double)totalTokens / (double)dailyBudget);
      targetW = max(h + 2, (int)roundf(w * constrain(ratio, 0.0f, 1.0f)));
    }

    // Precompute horizontal segment spans [segStart[i], segEnd[i]) inside [0, targetW)
    int segStart[4] = {0, 0, 0, 0};
    int segEnd[4]   = {0, 0, 0, 0};
    uint8_t segN = min<uint8_t>(4, count);
    if (!exceeded && totalTokens > 0 && segN > 0) {
      uint64_t shownSum = 0;
      for (uint8_t i = 0; i < segN; i++) shownSum += apps[i].tokens;
      if (shownSum == 0) shownSum = 1;
      int gap = (segN > 1) ? 2 : 0;
      int avail = max(4, targetW - gap * (int)(segN - 1));
      int cur = 0;
      for (uint8_t i = 0; i < segN; i++) {
        int sw = (i == segN - 1)
          ? max(4, targetW - cur)
          : max(4, (int)roundf(avail * (float)((double)apps[i].tokens / (double)shownSum)));
        if (cur + sw > targetW) sw = max(1, targetW - cur);
        segStart[i] = cur;
        segEnd[i] = cur + sw;
        cur += sw + gap;
      }
    }

    uint16_t alertCol = rgb565(255, 69, 59);

    for (int py = max(0, y); py <= min(SCREEN_H - 1, y + h - 1); py++) {
      uint16_t* row = fb + py * SCREEN_W;
      float dy = py - cy;
      for (int px = max(0, x); px <= min(SCREEN_W - 1, x + w - 1); px++) {
        float dx = 0.0f;
        if (px < x + rf) dx = (x + rf - 0.5f) - px;
        else if (px > x + w - 1 - rf) dx = px - (x + w - 0.5f - rf);
        float dist = (dx > 0.0f) ? (sqrtf(dx * dx + dy * dy) - rf) : (fabsf(dy) - rf);
        if (dist > 0.5f) continue;
        float cov = constrain(0.5f - dist, 0.0f, 1.0f);

        uint16_t bg = __builtin_bswap16(row[px]);
        uint16_t out = blend565(bg, TFT_WHITE, (uint8_t)(34.0f * cov));

        int relX = px - x;
        if (exceeded) {
          out = blend565(bg, alertCol, (uint8_t)(255.0f * cov));
        } else if (totalTokens > 0 && segN > 0 && relX < targetW) {
          for (uint8_t i = 0; i < segN; i++) {
            if (relX >= segStart[i] && relX < segEnd[i]) {
              int sw = max(1, segEnd[i] - segStart[i] - 1);
              float t = (relX - segStart[i]) / (float)sw;
              uint16_t fg = sampleBrandBar565(apps[i].brand, t);
              out = blend565(bg, fg, (uint8_t)(255.0f * cov));
              break;
            }
          }
        }
        row[px] = __builtin_bswap16(out);
      }
    }
  }

  // Crisp 11x11 procedural vector company logo icons matching Mac AIAppLogoMark & Windows SVG 1:1
  void drawBrandLogoIcon(BrandId brand, int cx, int cy) {
    switch (brand) {
      case BRAND_GEMINI: {
        // Google 4-color 4-point Gemini sparkle
        const int r = 5;
        canvas_.fillTriangle(cx, cy - r, cx + 2, cy - 1, cx - 2, cy - 1, rgb565(234, 67, 53));   // Top Red
        canvas_.fillTriangle(cx + r, cy, cx + 1, cy - 2, cx + 1, cy + 2, rgb565(251, 188, 4));  // Right Yellow
        canvas_.fillTriangle(cx, cy + r, cx + 2, cy + 1, cx - 2, cy + 1, rgb565(52, 168, 83));  // Bottom Green
        canvas_.fillTriangle(cx - r, cy, cx - 1, cy - 2, cx - 1, cy + 2, rgb565(66, 133, 244)); // Left Blue
        canvas_.fillCircle(cx, cy, 1, rgb565(132, 198, 255));
        break;
      }
      case BRAND_CODEX: {
        // OpenAI 6-petal emerald blossom
        uint16_t c = rgb565(30, 211, 152);
        for (int i = 0; i < 6; i++) {
          float ang = i * 1.0471975f;
          int px = cx + (int)roundf(cosf(ang) * 2.4f);
          int py = cy + (int)roundf(sinf(ang) * 2.4f);
          canvas_.drawCircle(px, py, 2, c);
        }
        break;
      }
      case BRAND_CLAUDE: {
        // Anthropic terracotta 8-ray starburst
        uint16_t c = rgb565(238, 138, 102);
        for (int i = 0; i < 8; i++) {
          float ang = i * 0.785398f + 0.3927f;
          float rr = (i % 2 == 0) ? 5.0f : 4.0f;
          canvas_.drawLine(cx, cy, cx + (int)roundf(cosf(ang) * rr), cy + (int)roundf(sinf(ang) * rr), c);
        }
        canvas_.fillCircle(cx, cy, 1, c);
        break;
      }
      case BRAND_QWEN: {
        // Alibaba Tongyi Qwen indigo-purple 4-point star + white core
        uint16_t c = rgb565(126, 116, 255);
        canvas_.fillTriangle(cx, cy - 5, cx + 2, cy, cx - 2, cy, c);
        canvas_.fillTriangle(cx, cy + 5, cx + 2, cy, cx - 2, cy, c);
        canvas_.fillTriangle(cx - 5, cy, cx, cy - 2, cx, cy + 2, c);
        canvas_.fillTriangle(cx + 5, cy, cx, cy - 2, cx, cy + 2, c);
        canvas_.fillCircle(cx, cy, 1, TFT_WHITE);
        break;
      }
      case BRAND_WORKBUDDY: {
        // Tencent WorkBuddy cat-eared cyan-blue visor bot
        uint16_t c = rgb565(24, 184, 255);
        canvas_.fillTriangle(cx - 4, cy - 2, cx - 3, cy - 5, cx - 1, cy - 3, c);
        canvas_.fillTriangle(cx + 4, cy - 2, cx + 3, cy - 5, cx + 1, cy - 3, c);
        canvas_.fillRoundRect(cx - 5, cy - 3, 10, 8, 2, c);
        canvas_.fillRect(cx - 3, cy - 1, 2, 3, TFT_WHITE);
        canvas_.fillRect(cx + 1, cy - 1, 2, 3, TFT_WHITE);
        break;
      }
      case BRAND_CURSOR: {
        // Cursor 3D monochrome isometric cube (3 facets)
        canvas_.fillTriangle(cx, cy - 5, cx + 4, cy - 2, cx, cy, rgb565(248, 250, 252));
        canvas_.fillTriangle(cx, cy - 5, cx - 4, cy - 2, cx, cy, rgb565(248, 250, 252));
        canvas_.fillTriangle(cx, cy, cx + 4, cy - 2, cx + 4, cy + 2, rgb565(203, 213, 225));
        canvas_.fillTriangle(cx, cy, cx + 4, cy + 2, cx, cy + 5, rgb565(203, 213, 225));
        canvas_.fillTriangle(cx, cy, cx - 4, cy - 2, cx - 4, cy + 2, rgb565(118, 132, 153));
        canvas_.fillTriangle(cx, cy, cx - 4, cy + 2, cx, cy + 5, rgb565(118, 132, 153));
        break;
      }
      case BRAND_OPENCODE: {
        // OpenCode amber terminal frame with >_
        uint16_t c = rgb565(250, 204, 21);
        canvas_.drawRoundRect(cx - 5, cy - 4, 10, 8, 2, c);
        canvas_.drawLine(cx - 3, cy - 2, cx - 1, cy, c);
        canvas_.drawLine(cx - 1, cy, cx - 3, cy + 2, c);
        canvas_.drawFastHLine(cx, cy + 2, 3, c);
        break;
      }
      case BRAND_CLINE:
      default: {
        // Cline / Roo rose-magenta bot head
        uint16_t c = rgb565(244, 63, 142);
        canvas_.drawFastVLine(cx, cy - 5, 3, c);
        canvas_.fillRoundRect(cx - 5, cy - 3, 10, 7, 2, c);
        canvas_.fillCircle(cx - 2, cy, 1, TFT_WHITE);
        canvas_.fillCircle(cx + 2, cy, 1, TFT_WHITE);
        break;
      }
    }
  }

  void drawTrafficBulb(int cx, int cy, float baseR,
                       uint8_t r, uint8_t g, uint8_t b,
                       uint16_t count, bool whiteText, float pulse) {
    uint16_t* fb = (uint16_t*)canvas_.getBuffer();
    if (!fb) return;

    bool active = (count > 0);
    float rad = active ? (baseR * (1.0f + 0.065f * pulse)) : baseR;

    if (active) {
      int glowR = (int)(rad * 2.0f + pulse * 3.5f);
      float glowPower = 0.34f + 0.34f * pulse;
      drawRadialGlow(cx, cy, glowR, r, g, b, glowPower);
    }

    int bound = (int)ceilf(rad + 2.0f);
    int x0 = max(0, cx - bound);
    int x1 = min(SCREEN_W - 1, cx + bound);
    int y0 = max(0, cy - bound);
    int y1 = min(SCREEN_H - 1, cy + bound);

    uint16_t fillCol = rgb565(r, g, b);
    uint16_t ringCol = active
      ? rgb565((uint8_t)min(255, (int)r + 135), (uint8_t)min(255, (int)g + 135), (uint8_t)min(255, (int)b + 135))
      : rgb565((uint8_t)min(255, (int)r * 45 / 100 + 82), (uint8_t)min(255, (int)g * 45 / 100 + 86), (uint8_t)min(255, (int)b * 45 / 100 + 98));

    float innerRingR = active ? (rad - 1.7f) : (rad - 1.15f);
    float innerSq = (innerRingR - 1.0f) * (innerRingR - 1.0f);
    float outerSq = (rad + 1.0f) * (rad + 1.0f);

    for (int py = y0; py <= y1; py++) {
      float dy = (float)(py - cy);
      float dy2 = dy * dy;
      uint16_t* row = fb + py * SCREEN_W;
      for (int px = x0; px <= x1; px++) {
        float dx = (float)(px - cx);
        float d2 = dx * dx + dy2;
        if (d2 >= outerSq) continue;

        uint16_t bg = __builtin_bswap16(row[px]);
        if (d2 <= innerSq) {
          row[px] = active ? __builtin_bswap16(fillCol) : __builtin_bswap16(blend565(bg, fillCol, 72));
          continue;
        }

        float d = sqrtf(d2);
        float cov = constrain(rad + 0.5f - d, 0.0f, 1.0f);
        if (cov <= 0.01f) continue;

        uint16_t col = active
          ? blend565(bg, fillCol, (uint8_t)(255.0f * cov))
          : blend565(bg, fillCol, (uint8_t)(72.0f * cov));

        if (d >= innerRingR) {
          float ringCov = cov * constrain((d - innerRingR) / 0.9f, 0.0f, 1.0f);
          uint8_t ra = active ? (uint8_t)(210.0f * ringCov) : (uint8_t)(96.0f * ringCov);
          col = blend565(col, ringCol, ra);
        }
        row[px] = __builtin_bswap16(col);
      }
    }

    if (active) {
      uint16_t numCol = whiteText ? TFT_WHITE : rgb565(10, 14, 18);
      blitNumberInsideBulb(count, cx, cy, numCol);
    }
  }

  void blitNumberInsideBulb(uint16_t count, int cx, int cy, uint16_t fgColor) {
    char buf[8];
    if (count > 99) count = 99;
    snprintf(buf, sizeof(buf), "%u", (unsigned)count);
    int len = (int)strlen(buf);
    if (len == 0) return;

    int totalW = 0;
    int maxH = 0;
    const int kerning = -1;
    for (int i = 0; i < len; i++) {
      int d = buf[i] - '0';
      if (d < 0 || d > 9) continue;
      const DecodedLabel& gl = gAssets.getLabel((LabelId)(LBL_DIGIT_0 + d));
      if (!gl.valid()) continue;
      totalW += gl.w + (i > 0 ? kerning : 0);
      if (gl.h > maxH) maxH = gl.h;
    }
    if (totalW <= 0) return;

    int curX = cx - totalW / 2;
    int topY = cy - maxH / 2;
    for (int i = 0; i < len; i++) {
      int d = buf[i] - '0';
      if (d < 0 || d > 9) continue;
      LabelId id = (LabelId)(LBL_DIGIT_0 + d);
      const DecodedLabel& gl = gAssets.getLabel(id);
      if (!gl.valid()) continue;
      blitLabelA8(id, curX, topY, fgColor, false);
      curX += gl.w + kerning;
    }
  }

  void blitLabelA8(LabelId id, int x, int y, uint16_t fgColor, bool centerX = false) {
    const DecodedLabel& lbl = gAssets.getLabel(id);
    uint16_t* fb = (uint16_t*)canvas_.getBuffer();
    if (!fb || !lbl.valid()) return;

    int dx = centerX ? (x - lbl.w / 2) : x;
    int dy = y;
    int sx0 = max(0, -dx);
    int sy0 = max(0, -dy);
    int sx1 = min((int)lbl.w, SCREEN_W - dx);
    int sy1 = min((int)lbl.h, SCREEN_H - dy);

    for (int sy = sy0; sy < sy1; sy++) {
      uint16_t* dstRow = fb + (dy + sy) * SCREEN_W;
      const uint8_t* aRow = lbl.alpha + (size_t)sy * lbl.w;
      for (int sx = sx0; sx < sx1; sx++) {
        uint8_t a = aRow[sx];
        if (a < 8) continue;
        if (a >= 250) {
          dstRow[dx + sx] = __builtin_bswap16(fgColor);
        } else {
          uint16_t bg = __builtin_bswap16(dstRow[dx + sx]);
          dstRow[dx + sx] = __builtin_bswap16(blend565(bg, fgColor, a));
        }
      }
    }
  }

  void blitMiniSpriteClipped(const DecodedSprite& sp, int dstX, int dstY,
                             int clipX0, int clipY0, int clipX1, int clipY1) {
    uint16_t* fb = (uint16_t*)canvas_.getBuffer();
    if (!fb || !sp.valid()) return;

    int xStart = max(clipX0, dstX);
    int yStart = max(clipY0, dstY);
    int xEnd   = min(clipX1, dstX + (int)sp.w);
    int yEnd   = min(clipY1, dstY + (int)sp.h);
    if (xStart >= xEnd || yStart >= yEnd) return;

    for (int y = yStart; y < yEnd; y++) {
      int sy = y - dstY;
      uint16_t* dstRow = fb + y * SCREEN_W;
      const uint8_t* srcRow = sp.data + (size_t)sy * sp.w * 3;
      for (int x = xStart; x < xEnd; x++) {
        int sx = x - dstX;
        const uint8_t* p = srcRow + sx * 3;
        uint8_t a = p[2];
        if (a < 6) continue;
        uint16_t fg = (uint16_t)p[0] | ((uint16_t)p[1] << 8);
        if (a >= 250) {
          dstRow[x] = __builtin_bswap16(fg);
        } else {
          uint16_t bg = __builtin_bswap16(dstRow[x]);
          dstRow[x] = __builtin_bswap16(blend565(bg, fg, a));
        }
      }
    }
  }

  // ============================================================================
  // Left Column (x=10..118, y=10..230): Clock + Date + Mascot + Status Pill + Meta
  // ============================================================================
  void drawLeftColumn(const IslandState& st, MoodId mood, bool macLinked, bool isLocalDemo,
                      uint16_t red, uint16_t yellow, uint16_t green,
                      const char* redApps, const char* yellowApps, const char* greenApps,
                      uint64_t usageTotal, uint64_t dailyBudget, int16_t codex5h,
                      float t, uint32_t nowMs) {
    const int lx = 10, ly = 10, lw = 108, lh = 220;
    const int cx = lx + lw / 2; // 64
    drawFrostedGlassPanel(lx, ly, lw, lh, 18, 44, 52, 72, 126, 232, 240, 255, 106, 42);

    // 1. Crisp StandBy Clock centered at top (y=32)
    char timeBuf[16] = "--:--";
    getFormattedTime(st, timeBuf, sizeof(timeBuf));
    canvas_.setFont(&fonts::Font4);
    canvas_.setTextDatum(MC_DATUM);
    canvas_.setTextColor(rgb565(248, 250, 255));
    canvas_.drawString(timeBuf, cx, 32);

    // 2. Link status dot + Date (y=52)
    uint16_t dotCol = rgb565(132, 146, 170);
    if (isLocalDemo) {
      dotCol = rgb565(130, 186, 255);
    } else if (st.linkSource == LINK_USB && macLinked) {
      dotCol = rgb565(76, 228, 255);
    } else if (macLinked) {
      dotCol = rgb565(48, 209, 89);
    } else if (st.netMode == NET_WIFI_OK) {
      dotCol = rgb565(96, 165, 250);
    } else if (st.netMode == NET_PORTAL_AP) {
      dotCol = rgb565(255, 214, 10);
    }
    char dateBuf[12];
    getFormattedDate(st, dateBuf, sizeof(dateBuf));
    char subMeta[20];
    snprintf(subMeta, sizeof(subMeta), "%s %s", dateBuf, st.deviceId);
    canvas_.fillCircle(lx + 14, 53, 3, dotCol);
    canvas_.setFont(&fonts::Font0);
    canvas_.setTextDatum(ML_DATUM);
    canvas_.setTextColor(rgb565(164, 176, 198));
    canvas_.drawString(subMeta, lx + 22, 53);

    // 3. Center Mascot Stage with soft mood halo (y=64..136, center (64, 102))
    uint8_t hr = 110, hg = 148, hb = 210;
    float haloPow = 0.16f;
    if (mood == MOOD_ATTENTION) { hr = 255; hg = 72; hb = 64; haloPow = 0.28f; }
    else if (mood == MOOD_WORKING) { hr = 255; hg = 200; hb = 56; haloPow = 0.22f; }
    else if (mood == MOOD_DONE) { hr = 52; hg = 214; hb = 128; haloPow = 0.24f; }
    drawRadialGlow(cx, 103, 36, hr, hg, hb, haloPow);

    const MiniSkinSprites& mini = gAssets.getMiniSkin(st.skin);
    const DecodedSprite* sp = &mini.idle;
    int offY = 0;

    float hopAge = (pokeHopStartMs_ > 0 && nowMs >= pokeHopStartMs_)
                 ? ((nowMs - pokeHopStartMs_) / 1000.0f) : 99.0f;
    if (hopAge < 0.48f && mini.done.valid()) {
      sp = &mini.done;
      offY = -(int)roundf(sinf((hopAge / 0.48f) * 3.14159f) * 6.0f);
    } else if (mood == MOOD_ATTENTION) {
      sp = mini.attention.valid() ? &mini.attention : &mini.idle;
      float cyc = fmodf(t, 1.6f);
      if (cyc < 0.34f) {
        offY = -(int)roundf(sinf((cyc / 0.34f) * 3.14159f) * 4.5f);
      }
    } else if (mood == MOOD_WORKING) {
      int frame = ((int)(t * 4.5f)) % 4;
      sp = mini.action[frame].valid() ? &mini.action[frame] : &mini.working;
      offY = -(int)roundf(fabsf(sinf(t * 4.5f)) * 2.5f);
    } else if (mood == MOOD_DONE) {
      int frame = ((int)(t * 4.0f)) % 4;
      sp = mini.dance[frame].valid() ? &mini.dance[frame] : &mini.done;
      offY = -(int)roundf(fabsf(sinf(t * 4.0f)) * 3.5f);
    } else {
      sp = &mini.idle;
      offY = (sinf(t * 1.4f) > 0.35f) ? -1 : 0;
    }

    if (sp && sp->valid()) {
      int sx = cx - (int)sp->w / 2;
      int sy = 103 - (int)sp->h / 2 + offY;
      blitMiniSpriteClipped(*sp, sx, sy, lx + 4, 62, lx + lw - 4, 142);
    }

    // 4. Semantic Coffee Status Pill (x=20..108, y=147..173)
    uint8_t pr = 56, pg = 66, pb = 88, pAlpha = 104;
    uint8_t pRimR = 170, pRimG = 186, pRimB = 214, pRimA = 90;
    uint16_t pDotCol = rgb565(132, 144, 168);
    uint16_t pTxtCol = rgb565(202, 212, 232);
    LabelId pLbl = LBL_PILL_IDLE;

    if (mood == MOOD_ATTENTION) {
      pr = 210; pg = 54; pb = 50; pAlpha = 64;
      pRimR = 255; pRimG = 110; pRimB = 104; pRimA = 165;
      pDotCol = rgb565(255, 76, 68);
      pTxtCol = rgb565(255, 198, 194);
      pLbl = LBL_PILL_ATTENTION;
    } else if (mood == MOOD_WORKING) {
      pr = 215; pg = 168; pb = 42; pAlpha = 56;
      pRimR = 255; pRimG = 214; pRimB = 88; pRimA = 155;
      pDotCol = rgb565(255, 214, 10);
      pTxtCol = rgb565(255, 232, 140);
      pLbl = LBL_PILL_WORKING;
    } else if (mood == MOOD_DONE) {
      pr = 36; pg = 184; pb = 108; pAlpha = 58;
      pRimR = 92; pRimG = 236; pRimB = 152; pRimA = 155;
      pDotCol = rgb565(48, 209, 89);
      pTxtCol = rgb565(156, 246, 192);
      pLbl = LBL_PILL_DONE;
    }

    drawFrostedGlassPanel(20, 147, 88, 26, 13, pr, pg, pb, pAlpha, pRimR, pRimG, pRimB, pRimA, pRimA / 2);
    canvas_.fillCircle(34, 160, 3, pDotCol);
    const DecodedLabel& pl = gAssets.getLabel(pLbl);
    int plH = pl.valid() ? pl.h : 14;
    blitLabelA8(pLbl, 70, 160 - plH / 2, pTxtCol, true);

    // 5. Bottom area (y=181..224): Pair Code when requested/unpaired, else Active App + Codex 5h / IP
    bool revealActive = (st.showPairCodeUntilMs > 0) && ((int32_t)(st.showPairCodeUntilMs - nowMs) > 0);
    bool showPairCode = (!st.paired && st.linkSource != LINK_USB) || revealActive;

    if (showPairCode) {
      drawFrostedGlassPanel(16, 182, 96, 42, 12, 36, 72, 136, 158, 138, 198, 255, 165, 88);
      blitLabelA8(LBL_PAIR_LABEL, cx, 186, rgb565(190, 224, 255), true);
      canvas_.setFont(&fonts::Font2);
      canvas_.setTextDatum(MC_DATUM);
      canvas_.setTextColor(TFT_WHITE);
      canvas_.drawString(st.pairCode, cx, 211);
      canvas_.setFont(&fonts::Font0);
      return;
    }

    // Line 1 (y=194): Active task app name (red > yellow > green) or Demo/IP
    char line1[20] = "";
    uint16_t line1Col = rgb565(168, 180, 204);
    if (red > 0 && redApps && redApps[0]) {
      snprintf(line1, sizeof(line1), "%.15s", redApps);
      line1Col = rgb565(255, 136, 130);
    } else if (yellow > 0 && yellowApps && yellowApps[0]) {
      snprintf(line1, sizeof(line1), "%.15s", yellowApps);
      line1Col = rgb565(108, 168, 255);
    } else if (green > 0 && greenApps && greenApps[0]) {
      snprintf(line1, sizeof(line1), "%.15s", greenApps);
      line1Col = rgb565(104, 238, 156);
    } else if (isLocalDemo) {
      snprintf(line1, sizeof(line1), "DEMO MODE");
      line1Col = rgb565(138, 192, 255);
    } else if (st.linkSource == LINK_USB && macLinked) {
      snprintf(line1, sizeof(line1), "USB Direct");
      line1Col = rgb565(96, 226, 255);
    } else if (st.netMode == NET_WIFI_OK && st.ipStr[0]) {
      snprintf(line1, sizeof(line1), "%s", st.ipStr);
      line1Col = rgb565(154, 166, 190);
    } else {
      snprintf(line1, sizeof(line1), "Standby");
    }

    canvas_.setFont(&fonts::Font0);
    canvas_.setTextDatum(MC_DATUM);
    canvas_.setTextColor(line1Col);
    canvas_.drawString(line1, cx, 194);

    // Line 2 (y=212): Codex 5h quota > Daily Budget % > IP address
    char line2[20] = "";
    uint16_t line2Col = rgb565(132, 146, 172);
    if (codex5h >= 0) {
      snprintf(line2, sizeof(line2), "Codex 5h %d%%", (int)codex5h);
      line2Col = (codex5h >= 80) ? rgb565(255, 184, 108) : rgb565(38, 220, 159);
    } else if (dailyBudget > 0 && usageTotal > 0) {
      int pct = (int)round((double)usageTotal / (double)dailyBudget * 100.0);
      snprintf(line2, sizeof(line2), "Budget %d%%", pct);
      line2Col = (pct >= 100) ? rgb565(255, 92, 92) : (pct >= 80 ? rgb565(255, 184, 108) : rgb565(111, 242, 178));
    } else if (st.netMode == NET_WIFI_OK && st.ipStr[0]) {
      snprintf(line2, sizeof(line2), "%s", st.ipStr);
    } else {
      snprintf(line2, sizeof(line2), "x1=Code x2=Demo");
    }
    canvas_.setTextColor(line2Col);
    canvas_.drawString(line2, cx, 212);
  }

  // ============================================================================
  // Right Top (x=126..310, y=10..82): Mac-Notch 3-Bulb Traffic-Light Capsule
  // ============================================================================
  void drawRightTrafficLights(uint16_t red, uint16_t yellow, uint16_t green, float t) {
    drawFrostedGlassPanel(126, 10, 184, 72, 26, 46, 54, 74, 134, 236, 242, 255, 114, 52);

    float redPulse    = 0.5f - 0.5f * cosf(t * (3.1415926f / 0.72f));
    float yellowPulse = 0.5f - 0.5f * cosf(t * (3.1415926f / 1.35f));
    float greenPulse  = 0.5f - 0.5f * cosf(t * (3.1415926f / 0.82f));

    const int cy = 38;
    const float baseR = 16.5f;

    drawTrafficBulb(160, cy, baseR, 255,  69,  59, red,    true,  redPulse);
    drawTrafficBulb(218, cy, baseR, 255, 214,  10, yellow, false, yellowPulse);
    drawTrafficBulb(276, cy, baseR,  48, 209,  89, green,  false, greenPulse);

    // Coffee labels tucked cleanly inside bottom of capsule (停冲 / 冲泡 / 满杯)
    const int ly = 61;
    blitLabelA8(LBL_ROW_ATTENTION, 160, ly, red    > 0 ? rgb565(255, 126, 120) : rgb565(128, 138, 158), true);
    blitLabelA8(LBL_ROW_WORKING,   218, ly, yellow > 0 ? rgb565(255, 224,  96) : rgb565(128, 138, 158), true);
    blitLabelA8(LBL_ROW_DONE,      276, ly, green  > 0 ? rgb565( 98, 236, 146) : rgb565(128, 138, 158), true);
  }

  // ============================================================================
  // Right Bottom (x=126..310, y=90..230): Multi-Platform Brand-Logo Token Quota Card
  // ============================================================================
  void drawRightUsageDashboard(uint64_t totalTokens, uint32_t costCents, uint64_t dailyBudget,
                               uint8_t appCount, const UsageAppEntry* apps) {
    const int rx = 126, ry = 90, rw = 184, rh = 140;
    drawFrostedGlassPanel(rx, ry, rw, rh, 18, 38, 46, 66, 144, 232, 240, 255, 106, 42);

    // Header: "今日用量" (left) + Total tokens & optional $cost (right)
    blitLabelA8(LBL_TODAY_USAGE, rx + 10, ry + 8, rgb565(180, 194, 218), false);

    char totalStr[16];
    formatTokensCompact(totalTokens, totalStr, sizeof(totalStr));
    char rightHdr[24];
    if (costCents >= 100) {
      snprintf(rightHdr, sizeof(rightHdr), "%s $%u", totalStr, (unsigned)((costCents + 50) / 100));
    } else {
      snprintf(rightHdr, sizeof(rightHdr), "%s", totalStr);
    }
    canvas_.setFont(&fonts::Font2);
    canvas_.setTextDatum(MR_DATUM);
    canvas_.setTextColor(totalTokens > 0 ? TFT_WHITE : rgb565(132, 146, 170));
    canvas_.drawString(rightHdr, rx + rw - 10, ry + 15);

    // Wide company-brand stacked usage bar (x=136..300, w=164, y=120..128)
    drawStackedBrandUsageBar(rx + 10, ry + 30, rw - 20, 8, totalTokens, dailyBudget, appCount, apps);

    // Top 4 platform breakdown rows with official company logo marks & brand progress bars
    if (totalTokens == 0 || appCount == 0) {
      blitLabelA8(LBL_WAITING_USAGE, rx + rw / 2, ry + 78, rgb565(130, 142, 166), true);
      canvas_.setFont(&fonts::Font0);
      canvas_.setTextDatum(MC_DATUM);
      canvas_.setTextColor(rgb565(100, 114, 138));
      canvas_.drawString("Mac Auto-Sync / x2=Demo", rx + rw / 2, ry + 102);
      return;
    }

    uint8_t n = min<uint8_t>(4, appCount);
    canvas_.setFont(&fonts::Font0);
    for (uint8_t i = 0; i < n; i++) {
      int rowY = ry + 54 + i * 22; // 144, 166, 188, 210
      BrandId bk = apps[i].brand;
      const BrandMeta& bm = kBrands[(bk < BRAND_COUNT) ? bk : BRAND_GEMINI];

      // 1. Company logo icon (11x11 at x=141)
      drawBrandLogoIcon(bk, rx + 15, rowY);

      // 2. Platform short name (x=151)
      if (bk == BRAND_QWEN && gAssets.getLabel(LBL_BRAND_QWEN).valid()) {
        const DecodedLabel& ql = gAssets.getLabel(LBL_BRAND_QWEN);
        blitLabelA8(LBL_BRAND_QWEN, rx + 25, rowY - ql.h / 2, rgb565(240, 244, 252), false);
      } else {
        canvas_.setTextDatum(ML_DATUM);
        canvas_.setTextColor(rgb565(240, 244, 252));
        canvas_.drawString(bm.shortName, rx + 25, rowY + 1);
      }

      // 3. Individual company-gradient progress bar (x=193..239, w=46, h=5)
      float frac = (totalTokens > 0) ? (float)((double)apps[i].tokens / (double)totalTokens) : 0.0f;
      drawBrandProgressBar(rx + 67, rowY - 2, 46, 5, max(0.08f, frac), bk);

      // 4. Right-aligned "101M 72%" in company brand text tint (x=300)
      char tokStr[12];
      formatTokensCompact(apps[i].tokens, tokStr, sizeof(tokStr));
      char valStr[20];
      snprintf(valStr, sizeof(valStr), "%s %u%%", tokStr, (unsigned)apps[i].pct);
      canvas_.setTextDatum(MR_DATUM);
      canvas_.setTextColor(rgb565(bm.tr, bm.tg, bm.tb));
      canvas_.drawString(valStr, rx + rw - 10, rowY + 1);
    }
    canvas_.setTextDatum(MC_DATUM);
  }

  // Landscape 320x240 WiFi Setup QR Portal Screen
  void renderPortalScreen(const IslandState& st, uint32_t nowMs) {
    (void)st; (void)nowMs;
    uint16_t* fb = (uint16_t*)canvas_.getBuffer();
    if (fb && bgBuf_) {
      memcpy(fb, bgBuf_, (size_t)SCREEN_W * SCREEN_H * 2);
    } else {
      canvas_.fillScreen(rgb565(24, 30, 44));
    }

    // Left: Large crisp QR card (164x164)
    const int qrCard = 164;
    const int qx = 16;
    const int qy = (SCREEN_H - qrCard) / 2;
    canvas_.fillRoundRect(qx, qy, qrCard, qrCard, 14, TFT_WHITE);
    canvas_.qrcode("WIFI:T:nopass;S:" AP_SSID ";;", qx + 10, qy + 10, qrCard - 20, 3, true);

    // Right: Frosted instructions card
    drawFrostedGlassPanel(190, 28, 118, 184, 16, 40, 48, 68, 138, 226, 234, 252, 102, 44);
    blitLabelA8(LBL_PORTAL_TITLE, 249, 44, TFT_WHITE, true);
    blitLabelA8(LBL_PORTAL_HINT, 249, 76, rgb565(174, 216, 255), true);

    canvas_.setFont(&fonts::Font0);
    canvas_.setTextDatum(MC_DATUM);
    canvas_.setTextColor(rgb565(180, 194, 218));
    canvas_.drawString("WiFi SSID:", 249, 106);
    canvas_.setTextColor(TFT_WHITE);
    canvas_.drawString(AP_SSID, 249, 122);
    canvas_.setTextColor(rgb565(130, 200, 255));
    canvas_.drawString("192.168.4.1", 249, 150);
    canvas_.setTextColor(rgb565(142, 156, 182));
    canvas_.drawString("BOOT = Back", 249, 186);
  }

  void getFormattedTime(const IslandState& st, char* buf, size_t len) {
    struct tm tmNow;
    if (getLocalTime(&tmNow, 0) && tmNow.tm_year > (2020 - 1900)) {
      snprintf(buf, len, "%02d:%02d", tmNow.tm_hour, tmNow.tm_min);
      return;
    }
    if (st.hasMacTime) {
      time_t est = (time_t)(st.macTimeOffsetSec + (int64_t)(millis() / 1000UL) + 8 * 3600);
      struct tm* g = gmtime(&est);
      if (g) {
        snprintf(buf, len, "%02d:%02d", g->tm_hour, g->tm_min);
        return;
      }
    }
    snprintf(buf, len, "--:--");
  }

  void getFormattedDate(const IslandState& st, char* buf, size_t len) {
    struct tm tmNow;
    if (getLocalTime(&tmNow, 0) && tmNow.tm_year > (2020 - 1900)) {
      snprintf(buf, len, "%02d/%02d", tmNow.tm_mon + 1, tmNow.tm_mday);
      return;
    }
    if (st.hasMacTime) {
      time_t est = (time_t)(st.macTimeOffsetSec + (int64_t)(millis() / 1000UL) + 8 * 3600);
      struct tm* g = gmtime(&est);
      if (g) {
        snprintf(buf, len, "%02d/%02d", g->tm_mon + 1, g->tm_mday);
        return;
      }
    }
    snprintf(buf, len, "--/--");
  }
};

extern IslandRenderer gRenderer;
