#pragma once
#include <Arduino.h>

// ============================================================================
// Waveshare ESP32-C6-Touch-AMOLED-2.16 Verified Hardware Pinout
// ============================================================================
#define SCREEN_W            480
#define SCREEN_H            480
#define CORNER_SAFE_X       58   // Horizontal inset for top/bottom rounded bezel corners

// Shared I2C Bus (AXP2101 0x34, CST9217 0x5A, QMI8658 0x6B, ES8311 0x18, ES7210 0x40, PCF85063 0x51)
#define PIN_I2C_SDA         8
#define PIN_I2C_SCL         7

// SH8601 / CO5300 QSPI AMOLED
#define PIN_LCD_CS          15
#define PIN_LCD_PCLK        0
#define PIN_LCD_D0          1
#define PIN_LCD_D1          2
#define PIN_LCD_D2          3
#define PIN_LCD_D3          4

// CST9217 Capacitive Touch
#define PIN_TP_RST          11
#define PIN_TP_INT          5
#define TOUCH_I2C_ADDR      0x5A

// Physical Buttons (active LOW)
#define PIN_BTN_BOOT        9    // ESP32-C6 BOOT button
#define PIN_BTN_IO10        10   // Custom user button (Voice shortcut)

// Network & Discovery
#define MDNS_HOSTNAME       "ainotch"
#define MAX_SAVED_WIFIS     5
#define MAC_LINK_TIMEOUT_MS 45000UL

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

enum PageId : uint8_t {
  PAGE_HOME = 0,
  PAGE_TOKENS = 1,
  PAGE_SETTINGS = 2,
  PAGE_COUNT = 3
};

enum VoicePhase : uint8_t {
  VOICE_OFF = 0,
  VOICE_LISTENING,
  VOICE_THINKING,
  VOICE_SPEAKING,
  VOICE_DONE,
  VOICE_ERROR
};

struct SkinMeta {
  const char* id;
  const char* prefix;
  const char* displayName;
  const char* pokeQuote;
  uint8_t r, g, b;
  bool isDuoduo;
};

static const SkinMeta kSkins[SKIN_COUNT] = {
  { "minimalCat",    "duoduo", "多多",   "呼噜呼噜～再摸摸多多的大白围脖！", 235, 199, 163, true  },
  { "pixelPet",      "gpt",    "银龙娘", "小龙翼扑棱一下，元气瞬间满格！",   220, 230, 248, false },
  { "mochiGhost",    "gemini", "星狐娘", "粉金异瞳闪一闪，灵感瞬间拉满！",   143, 122, 255, false },
  { "appleAura",     "claude", "焦糖妹", "焦糖红茶配星芒，思路瞬间清晰！",   232, 128,  71, false },
  { "deepseekWhale", "whale",  "鲸鱼娘", "来杯鲸鱼热咖啡，元气满格！",       77, 130, 255, false },
  { "silverCoffee",  "sc",     "银咖君", "来口深烘美式，代码思路瞬间在线！", 214, 156, 107, false },
};

inline SkinId parseSkinId(const char* name, SkinId fallback = SKIN_SILVER_COFFEE) {
  if (!name) return fallback;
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

inline const char* moodToSwissTag(MoodId m) {
  switch (m) {
    case MOOD_IDLE:      return "待机";
    case MOOD_WORKING:   return "进行中";
    case MOOD_DONE:      return "已完成";
    case MOOD_ATTENTION: return "待审批";
    default:             return "待机";
  }
}

inline const char* moodToCoffeeTag(MoodId m) {
  switch (m) {
    case MOOD_IDLE:      return "静置";
    case MOOD_WORKING:   return "冲泡";
    case MOOD_DONE:      return "满杯";
    case MOOD_ATTENTION: return "停冲";
    default:             return "静置";
  }
}

inline const char* moodToHomeTag(SkinId skin, MoodId m) {
  return (skin == SKIN_SILVER_COFFEE) ? moodToCoffeeTag(m) : moodToSwissTag(m);
}

struct CoffeeCameoMeta {
  const char* action;
  const char* quote;
};

static constexpr uint8_t kCoffeeCameoCount = 7;
static const CoffeeCameoMeta kCoffeeCameos[kCoffeeCameoCount] = {
  { "dance",   "慢品深烘美式，代码思路在线！" },
  { "think",   "推一下眼镜，灵感灯泡亮了！" },
  { "pour",    "亲手手冲一杯，香气慢慢散开～" },
  { "code",    "专注敲码中，稳步推进每一个需求！" },
  { "music",   "戴上耳机听首歌，节奏拉满！" },
  { "stretch", "伸个大懒腰，满血复活继续干！" },
  { "nap",     "打个小盹充个电，随时待命！" },
};

inline const char* moodToChinese(MoodId m) {
  switch (m) {
    case MOOD_IDLE:      return "空闲打盹中";
    case MOOD_WORKING:   return "进行中 · 认真干活";
    case MOOD_DONE:      return "已完成 · 快来验收";
    case MOOD_ATTENTION: return "待处理 · 等你拍板";
    default:             return "桌面待机中";
  }
}
