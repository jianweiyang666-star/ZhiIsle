#pragma once
#include <Arduino.h>
#include <LittleFS.h>
#include <esp_heap_caps.h>
#include <rom/miniz.h>
#include "config.h"

struct DecodedSprite {
  uint16_t w = 0;
  uint16_t h = 0;
  // Packed RGB565_LE (2 bytes) + Alpha8 (1 byte) = 3 bytes per pixel, stored in PSRAM
  uint8_t* data = nullptr;

  bool valid() const { return data != nullptr && w > 0 && h > 0; }
};

struct DecodedLabel {
  uint16_t w = 0;
  uint16_t h = 0;
  uint8_t* alpha = nullptr; // w * h 8-bit anti-aliased glyph mask

  bool valid() const { return alpha != nullptr && w > 0 && h > 0; }
};

// Lightweight 54x54 Lanczos mini-mascot sprites for top-right corner accent (~100KB/skin in PSRAM)
struct MiniSkinSprites {
  bool loaded = false;
  DecodedSprite idle;
  DecodedSprite working;
  DecodedSprite attention;
  DecodedSprite done;
  DecodedSprite action[4];
  DecodedSprite dance[4];
};

enum LabelId : uint8_t {
  LBL_SKIN_0 = 0,
  LBL_SKIN_1,
  LBL_SKIN_2,
  LBL_SKIN_3,
  LBL_SKIN_4,
  LBL_SKIN_5,
  LBL_MOOD_IDLE,
  LBL_MOOD_WORKING,
  LBL_MOOD_DONE,
  LBL_MOOD_ATTENTION,
  LBL_MOOD_OFFLINE,
  LBL_SC_MOOD_IDLE,
  LBL_SC_MOOD_WORKING,
  LBL_SC_MOOD_DONE,
  LBL_SC_MOOD_ATTENTION,
  LBL_ROW_ATTENTION,
  LBL_ROW_WORKING,
  LBL_ROW_DONE,
  LBL_ROW_NONE,
  LBL_ROW_NONE_WORK,
  LBL_ROW_NONE_DONE,
  LBL_PAIR_LABEL,
  LBL_PORTAL_TITLE,
  LBL_PORTAL_HINT,
  LBL_WIFI_CONNECTING,
  LBL_BRAND_TITLE,
  LBL_DIGIT_0,
  LBL_DIGIT_1,
  LBL_DIGIT_2,
  LBL_DIGIT_3,
  LBL_DIGIT_4,
  LBL_DIGIT_5,
  LBL_DIGIT_6,
  LBL_DIGIT_7,
  LBL_DIGIT_8,
  LBL_DIGIT_9,
  LBL_TODAY_USAGE,
  LBL_WAITING_USAGE,
  LBL_BRAND_QWEN,
  LBL_PILL_IDLE,
  LBL_PILL_WORKING,
  LBL_PILL_DONE,
  LBL_PILL_ATTENTION,
  LBL_COUNT
};

static const char* kLabelFiles[LBL_COUNT] = {
  "/labels/skin_minimalCat.a8",
  "/labels/skin_pixelPet.a8",
  "/labels/skin_mochiGhost.a8",
  "/labels/skin_appleAura.a8",
  "/labels/skin_deepseekWhale.a8",
  "/labels/skin_silverCoffee.a8",
  "/labels/mood_idle.a8",
  "/labels/mood_working.a8",
  "/labels/mood_done.a8",
  "/labels/mood_attention.a8",
  "/labels/mood_offline.a8",
  "/labels/sc_mood_idle.a8",
  "/labels/sc_mood_working.a8",
  "/labels/sc_mood_done.a8",
  "/labels/sc_mood_attention.a8",
  "/labels/row_attention.a8",
  "/labels/row_working.a8",
  "/labels/row_done.a8",
  "/labels/row_none.a8",
  "/labels/row_none_work.a8",
  "/labels/row_none_done.a8",
  "/labels/pair_label.a8",
  "/labels/portal_title.a8",
  "/labels/portal_hint.a8",
  "/labels/wifi_connecting.a8",
  "/labels/brand_title.a8",
  "/labels/digit_0.a8",
  "/labels/digit_1.a8",
  "/labels/digit_2.a8",
  "/labels/digit_3.a8",
  "/labels/digit_4.a8",
  "/labels/digit_5.a8",
  "/labels/digit_6.a8",
  "/labels/digit_7.a8",
  "/labels/digit_8.a8",
  "/labels/digit_9.a8",
  "/labels/today_usage.a8",
  "/labels/waiting_usage.a8",
  "/labels/brand_qwen.a8",
  "/labels/pill_idle.a8",
  "/labels/pill_working.a8",
  "/labels/pill_done.a8",
  "/labels/pill_attention.a8",
};

class AssetStore {
public:
  bool begin() {
    if (!LittleFS.begin(false)) {
      Serial.println("[Assets] LittleFS mount failed!");
      return false;
    }
    Serial.printf("[Assets] LittleFS mounted. Total=%u KB, Used=%u KB\n",
                  (unsigned)(LittleFS.totalBytes() / 1024),
                  (unsigned)(LittleFS.usedBytes() / 1024));
    loadAllLabels();
    return true;
  }

  // Lazy-loads a crisp 54x54 corner mini-skin into PSRAM (~105 KB each; all 6 fit easily in 8MB PSRAM)
  const MiniSkinSprites& getMiniSkin(SkinId id) {
    uint8_t idx = (id < SKIN_COUNT) ? (uint8_t)id : (uint8_t)SKIN_MINIMAL_CAT;
    if (!miniSkins_[idx].loaded) {
      loadMiniSkin((SkinId)idx);
    }
    return miniSkins_[idx];
  }

  const DecodedLabel& getLabel(LabelId id) const {
    return labels_[(id < LBL_COUNT) ? id : 0];
  }

private:
  MiniSkinSprites miniSkins_[SKIN_COUNT];
  DecodedLabel labels_[LBL_COUNT];

  void loadAllLabels() {
    for (uint8_t i = 0; i < LBL_COUNT; i++) {
      File f = LittleFS.open(kLabelFiles[i], "r");
      if (!f || f.size() < 4) {
        if (f) f.close();
        continue;
      }
      uint16_t hdr[2];
      if (f.read((uint8_t*)hdr, 4) != 4) {
        f.close();
        continue;
      }
      size_t sz = (size_t)hdr[0] * (size_t)hdr[1];
      uint8_t* buf = (uint8_t*)heap_caps_malloc(sz, MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT);
      if (!buf) buf = (uint8_t*)malloc(sz);
      if (buf && f.read(buf, sz) == sz) {
        labels_[i].w = hdr[0];
        labels_[i].h = hdr[1];
        labels_[i].alpha = buf;
      } else if (buf) {
        free(buf);
      }
      f.close();
    }
    Serial.println("[Assets] Chinese UI labels cached in PSRAM.");
  }

  bool loadZsp(const char* path, DecodedSprite& out) {
    File f = LittleFS.open(path, "r");
    if (!f) return false;
    size_t fileSize = f.size();
    if (fileSize <= 8) {
      f.close();
      return false;
    }

    uint8_t hdr[8];
    if (f.read(hdr, 8) != 8 || memcmp(hdr, "ZSP1", 4) != 0) {
      f.close();
      return false;
    }
    uint16_t w = hdr[4] | ((uint16_t)hdr[5] << 8);
    uint16_t h = hdr[6] | ((uint16_t)hdr[7] << 8);
    size_t compLen = fileSize - 8;
    size_t rawLen = (size_t)w * (size_t)h * 3;

    uint8_t* compBuf = (uint8_t*)heap_caps_malloc(compLen, MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT);
    if (!compBuf) {
      f.close();
      return false;
    }
    size_t got = f.read(compBuf, compLen);
    f.close();
    if (got != compLen) {
      free(compBuf);
      return false;
    }

    uint8_t* rawBuf = (uint8_t*)heap_caps_malloc(rawLen, MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT);
    if (!rawBuf) {
      free(compBuf);
      return false;
    }

    tinfl_decompressor* decomp = (tinfl_decompressor*)heap_caps_malloc(
        sizeof(tinfl_decompressor), MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT);
    if (!decomp) decomp = (tinfl_decompressor*)malloc(sizeof(tinfl_decompressor));
    if (!decomp) {
      free(compBuf);
      free(rawBuf);
      return false;
    }

    tinfl_init(decomp);
    size_t inBytes = compLen;
    size_t outBytes = rawLen;
    tinfl_status status = tinfl_decompress(
        decomp,
        compBuf, &inBytes,
        rawBuf, rawBuf, &outBytes,
        TINFL_FLAG_PARSE_ZLIB_HEADER | TINFL_FLAG_USING_NON_WRAPPING_OUTPUT_BUF);
    free(decomp);
    free(compBuf);

    if (status != TINFL_STATUS_DONE || outBytes != rawLen) {
      Serial.printf("[Assets] Decompress failed: %s (status=%d)\n", path, (int)status);
      free(rawBuf);
      return false;
    }

    out.w = w;
    out.h = h;
    out.data = rawBuf;
    return true;
  }

  void loadMiniSkin(SkinId id) {
    const SkinMeta& meta = kSkins[id];
    MiniSkinSprites& s = miniSkins_[id];
    uint32_t t0 = millis();
    char path[64];

    snprintf(path, sizeof(path), "/mini/%s_idle.zsp", meta.prefix);
    loadZsp(path, s.idle);
    snprintf(path, sizeof(path), "/mini/%s_working.zsp", meta.prefix);
    loadZsp(path, s.working);
    snprintf(path, sizeof(path), "/mini/%s_attention.zsp", meta.prefix);
    loadZsp(path, s.attention);
    snprintf(path, sizeof(path), "/mini/%s_done.zsp", meta.prefix);
    loadZsp(path, s.done);

    if (meta.isDuoduo) {
      loadZsp("/mini/duoduo_run.zsp",  s.action[0]);
      loadZsp("/mini/duoduo_jump.zsp", s.action[1]);
      loadZsp("/mini/duoduo_lick.zsp", s.action[2]);
      loadZsp("/mini/duoduo_cute.zsp", s.action[3]);
      s.dance[0] = s.done;
      s.dance[1] = s.action[1];
      s.dance[2] = s.action[3];
      s.dance[3] = s.done;
    } else if (id == SKIN_SILVER_COFFEE) {
      for (int i = 0; i < 4; i++) {
        snprintf(path, sizeof(path), "/mini/sc_code_%d.zsp", i + 1);
        loadZsp(path, s.action[i]);
        snprintf(path, sizeof(path), "/mini/sc_dance_%d.zsp", i + 1);
        loadZsp(path, s.dance[i]);
      }
    } else {
      for (int i = 0; i < 4; i++) {
        snprintf(path, sizeof(path), "/mini/%s_run_%d.zsp", meta.prefix, i + 1);
        loadZsp(path, s.action[i]);
        snprintf(path, sizeof(path), "/mini/%s_dance_%d.zsp", meta.prefix, i + 1);
        loadZsp(path, s.dance[i]);
      }
    }

    s.loaded = true;
    Serial.printf("[Assets] Mini skin '%s' loaded in %lu ms (free PSRAM: %u KB)\n",
                  meta.id, (unsigned long)(millis() - t0),
                  (unsigned)(ESP.getFreePsram() / 1024));
  }
};

extern AssetStore gAssets;
