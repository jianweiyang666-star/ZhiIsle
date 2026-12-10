#pragma once
#include <Arduino.h>

// ============================================================================
// Hardware Pinout: GOOUUU ESP32-S3-CAM V1.5 + bread-compact-wifi-s3cam
// Verified from official 78/xiaozhi-esp32 main/boards/bread-compact-wifi-s3cam
// ============================================================================
#define LCD_PIN_CLK      19   // SPI SCLK (shares ESP32-S3 native USB D-)
#define LCD_PIN_MOSI     20   // SPI MOSI (shares ESP32-S3 native USB D+)
#define LCD_PIN_DC       47   // Data / Command
#define LCD_PIN_RST      21   // Hardware Reset
#define LCD_PIN_CS       45   // Chip Select
#define LCD_PIN_BLK      38   // Backlight PWM (active HIGH)

// Physical ST7789 memory geometry (240x320) vs active Landscape Desk Dashboard (320x240)
#define PANEL_W          240
#define PANEL_H          320
#define SCREEN_W         320
#define SCREEN_H         240

#define PIN_BOOT_BTN     0    // Built-in BOOT button (active LOW)
#define PIN_RGB_LED      48   // Built-in WS2812 RGB LED

// Network & Discovery
#define MDNS_HOSTNAME    "ainotch"
#define AP_SSID          "AINotch-Setup"
#define MAX_SAVED_WIFIS  5

// Timing
#define MAC_LINK_TIMEOUT_MS   45000UL  // Fall back to standalone clock mode after 45s without heartbeat
#define TARGET_FPS            30
#define FRAME_PERIOD_MS       (1000 / TARGET_FPS)

enum SkinId : uint8_t {
  SKIN_MINIMAL_CAT = 0,    // 多多
  SKIN_PIXEL_PET,          // 银龙娘
  SKIN_MOCHI_GHOST,        // 星狐娘
  SKIN_APPLE_AURA,         // 焦糖妹
  SKIN_DEEPSEEK_WHALE,     // 鲸鱼娘
  SKIN_SILVER_COFFEE,      // 银咖君
  SKIN_COUNT
};

enum MoodId : uint8_t {
  MOOD_IDLE = 0,
  MOOD_WORKING,
  MOOD_DONE,
  MOOD_ATTENTION,
  MOOD_COUNT
};

struct SkinMeta {
  const char* id;          // Matches AINotchIsland IslandTheme.rawValue
  const char* prefix;      // Sprite filename prefix in /sprites/
  const char* labelKey;    // Label filename in /labels/
  const char* displayName; // UTF-8 Chinese name for Web UI
  uint8_t r, g, b;         // Theme accent color (IslandTheme.chipAccent)
  bool isDuoduo;           // Duoduo uses special run/jump/lick/cute action set
};

static const SkinMeta kSkins[SKIN_COUNT] = {
  { "minimalCat",    "duoduo", "skin_minimalCat",    "多多",   235, 199, 163, true  },
  { "pixelPet",      "gpt",    "skin_pixelPet",      "银龙娘", 230, 235, 245, false },
  { "mochiGhost",    "gemini", "skin_mochiGhost",    "星狐娘", 143, 122, 255, false },
  { "appleAura",     "claude", "skin_appleAura",     "焦糖妹", 232, 128,  71, false },
  { "deepseekWhale", "whale",  "skin_deepseekWhale", "鲸鱼娘",  77, 112, 255, false },
  { "silverCoffee",  "sc",     "skin_silverCoffee",  "银咖君", 214, 156, 107, false },
};

inline SkinId parseSkinId(const char* name, SkinId fallback = SKIN_SILVER_COFFEE) {
  if (!name) return fallback;
  if (strcasecmp(name, "xiaozhi") == 0) return SKIN_SILVER_COFFEE;
  for (uint8_t i = 0; i < SKIN_COUNT; i++) {
    if (strcasecmp(name, kSkins[i].id) == 0 || strcasecmp(name, kSkins[i].prefix) == 0) {
      return (SkinId)i;
    }
  }
  return fallback;
}

inline MoodId parseMoodId(const char* name, MoodId fallback = MOOD_IDLE) {
  if (!name) return fallback;
  if (strcasecmp(name, "idle") == 0) return MOOD_IDLE;
  if (strcasecmp(name, "working") == 0) return MOOD_WORKING;
  if (strcasecmp(name, "done") == 0) return MOOD_DONE;
  if (strcasecmp(name, "attention") == 0) return MOOD_ATTENTION;
  return fallback;
}

inline const char* moodToString(MoodId m) {
  switch (m) {
    case MOOD_IDLE:      return "idle";
    case MOOD_WORKING:   return "working";
    case MOOD_DONE:      return "done";
    case MOOD_ATTENTION: return "attention";
    default:             return "idle";
  }
}

// Official AI Model Company Brand Identity (synced 1:1 with macOS AIAppBrandStyle & Windows APP_BRAND_STYLES)
enum BrandId : uint8_t {
  BRAND_GEMINI = 0,     // Google Gemini / Antigravity (Google 4-Color)
  BRAND_CODEX,          // OpenAI Codex (OpenAI Emerald)
  BRAND_CLAUDE,         // Anthropic Claude (Terracotta Orange)
  BRAND_WORKBUDDY,      // Tencent WorkBuddy (Tech Cyan-Blue)
  BRAND_CURSOR,         // Cursor (Monochrome Silver-White)
  BRAND_QWEN,           // Alibaba Tongyi Qwen (Indigo-Violet)
  BRAND_OPENCODE,       // OpenCode (Terminal Amber-Gold)
  BRAND_CLINE,          // Cline / Roo (Rose-Magenta)
  BRAND_COUNT
};

struct BrandMeta {
  const char* id;
  const char* shortName; // ASCII display name (Qwen uses Chinese .a8 label when available)
  uint8_t r1, g1, b1;    // Gradient start
  uint8_t r2, g2, b2;    // Gradient end
  uint8_t tr, tg, tb;    // High-legibility text color on dark frosted glass
};

static const BrandMeta kBrands[BRAND_COUNT] = {
  { "antigravity", "Gemini",  66, 133, 244,  234,  67,  53,  108, 168, 255 },
  { "codex",       "Codex",   16, 163, 127,   34, 211, 158,   38, 220, 159 },
  { "claude",      "Claude", 217, 119,  87,  242, 146, 111,  244, 151, 116 },
  { "workbuddy",   "WorkB",    0, 149, 255,   52, 204, 255,   72, 206, 255 },
  { "cursor",      "Cursor", 191, 203, 217,  248, 250, 252,  241, 245, 249 },
  { "qwenwork",    "Qwen",    97,  92, 237,  150, 133, 255,  161, 152, 255 },
  { "opencode",    "OpenC",  234, 179,   8,  253, 224,  71,  252, 211,  77 },
  { "cline",       "Cline",  236,  72, 153,  251, 113, 181,  255, 122, 184 },
};

inline BrandId parseBrandId(const char* name) {
  if (!name) return BRAND_GEMINI;
  for (uint8_t i = 0; i < BRAND_COUNT; i++) {
    if (strcasecmp(name, kBrands[i].id) == 0) return (BrandId)i;
  }
  if (strcasecmp(name, "gemini") == 0) return BRAND_GEMINI;
  if (strcasecmp(name, "qwen") == 0)   return BRAND_QWEN;
  return BRAND_GEMINI;
}
