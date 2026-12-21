#pragma once
#include <Arduino.h>
#include <LittleFS.h>
#include <esp_heap_caps.h>
#include "config_c6.h"

struct Bf4Glyph {
  uint32_t cp = 0;
  uint8_t w = 0;
  uint8_t h = 0;
  uint8_t adv = 0;
  int8_t xOff = 0;
  int8_t yOff = 0;
  uint32_t lastUse = 0;
  const uint8_t* bitmapPtr = nullptr; // Points into ramData_ (zero-copy, any size!) or flashCachePool_
};

// Compact 4-bit anti-aliased binary font reader:
// - RAM-preloaded hero fonts (num32/num44/num56): zero-copy direct pointers, tiny ~600B metadata cache
// - Flash UI font (font20): 80-slot LRU cache (eliminates strip-loop Flash thrashing!)
// - Tracks missing codepoints (notFoundCount) separately from LRU cache misses (cacheMissCount)
class FontBF4 {
public:
  static constexpr size_t kMaxFlashGlyphBytes = 420;

  bool beginFromFile(const char* path, bool preloadToRam) {
    path_ = path;
    File f = LittleFS.open(path, "r");
    if (!f || f.size() < 8) {
      if (f) f.close();
      return false;
    }
    fileSize_ = f.size();
    uint8_t hdr[8];
    if (f.read(hdr, 8) != 8 || memcmp(hdr, "BF4\0", 4) != 0) {
      f.close();
      return false;
    }
    count_ = hdr[4] | ((uint16_t)hdr[5] << 8);
    lineHeight_ = hdr[6];
    ascent_ = hdr[7];

    if (preloadToRam && fileSize_ <= 48 * 1024) {
      ramData_ = (uint8_t*)malloc(fileSize_);
      if (ramData_) {
        f.seek(0);
        if (f.read(ramData_, fileSize_) != fileSize_) {
          free(ramData_);
          ramData_ = nullptr;
        }
      }
      f.close();
    } else {
      file_ = f;
    }

    cacheCap_ = ramData_ ? 24 : 80;
    cache_ = (Bf4Glyph*)calloc(cacheCap_, sizeof(Bf4Glyph));
    if (!cache_) {
      cacheCap_ = 0;
      ready_ = false;
      return false;
    }
    if (!ramData_) {
      flashPool_ = (uint8_t*)malloc((size_t)cacheCap_ * kMaxFlashGlyphBytes);
      if (!flashPool_) {
        // Fallback to smaller cache if SRAM is tight
        free(cache_);
        cacheCap_ = 48;
        cache_ = (Bf4Glyph*)calloc(cacheCap_, sizeof(Bf4Glyph));
        flashPool_ = (uint8_t*)malloc((size_t)cacheCap_ * kMaxFlashGlyphBytes);
      }
      if (!cache_ || !flashPool_) {
        ready_ = false;
        return false;
      }
    }

    ready_ = (ramData_ != nullptr) || (bool)file_;
    Serial.printf("[Font] %s ready (%u glyphs, lh=%u, ram=%d, cache=%d, size=%u B)\n",
                  path, (unsigned)count_, (unsigned)lineHeight_,
                  ramData_ ? 1 : 0, cacheCap_, (unsigned)fileSize_);
    return ready_;
  }

  bool isReady() const { return ready_; }
  uint8_t lineHeight() const { return lineHeight_; }
  uint8_t ascent() const { return ascent_; }
  uint32_t missCount() const { return cacheMissCount_; }
  uint32_t cacheMissCount() const { return cacheMissCount_; }
  uint32_t notFoundCount() const { return notFoundCount_; }

  const Bf4Glyph* getGlyph(uint32_t cp) {
    if (!ready_ || !cache_ || cacheCap_ <= 0) return nullptr;
    tick_++;

    int emptySlot = -1;
    int oldestSlot = 0;
    uint32_t oldestTick = 0xFFFFFFFFUL;
    for (int i = 0; i < cacheCap_; i++) {
      if (cache_[i].cp == cp && cache_[i].adv > 0) {
        cache_[i].lastUse = tick_;
        return &cache_[i];
      }
      if (cache_[i].cp == 0 && emptySlot < 0) emptySlot = i;
      if (cache_[i].lastUse < oldestTick) {
        oldestTick = cache_[i].lastUse;
        oldestSlot = i;
      }
    }

    uint32_t offset = findGlyphOffset(cp);
    if (offset == 0) {
      notFoundCount_++;
      if (notFoundCount_ <= 16) {
        Serial.printf("[Font] MISSING GLYPH in %s: U+%04lX\n",
                      path_ ? path_ : "?", (unsigned long)cp);
      }
      return nullptr;
    }
    cacheMissCount_++;

    int slot = (emptySlot >= 0) ? emptySlot : oldestSlot;
    Bf4Glyph& g = cache_[slot];
    g.cp = cp;
    g.lastUse = tick_;

    uint8_t meta[5];
    if (!readAt(offset, meta, 5)) {
      g.cp = 0;
      return nullptr;
    }
    g.w = meta[0];
    g.h = meta[1];
    g.adv = meta[2];
    g.xOff = (int8_t)meta[3];
    g.yOff = (int8_t)meta[4];
    size_t packedLen = ((size_t)g.w * (size_t)g.h + 1) / 2;

    if (ramData_) {
      // Zero-copy direct pointer into RAM font blob (supports arbitrary large hero glyphs like 82px!)
      if (offset + 5 + packedLen > fileSize_) {
        g.cp = 0;
        return nullptr;
      }
      g.bitmapPtr = (packedLen > 0) ? (ramData_ + offset + 5) : nullptr;
      return &g;
    }

    if (packedLen > kMaxFlashGlyphBytes || !flashPool_) {
      g.w = g.h = 0;
      g.bitmapPtr = nullptr;
      return &g;
    }
    uint8_t* dstBuf = flashPool_ + (size_t)slot * kMaxFlashGlyphBytes;
    if (packedLen > 0 && !readAt(offset + 5, dstBuf, packedLen)) {
      g.cp = 0;
      return nullptr;
    }
    g.bitmapPtr = (packedLen > 0) ? dstBuf : nullptr;
    return &g;
  }

  int measureWidth(const char* utf8) {
    if (!utf8 || !ready_) return 0;
    int w = 0;
    const uint8_t* p = (const uint8_t*)utf8;
    while (*p) {
      uint32_t cp = nextUtf8(p);
      if (cp == 0) break;
      const Bf4Glyph* g = getGlyph(cp);
      if (g) w += g->adv;
      else w += lineHeight_ / 2;
    }
    return w;
  }

  static uint32_t nextUtf8(const uint8_t*& p) {
    uint8_t c = *p;
    if (c == 0) return 0;
    if (c < 0x80) { p++; return c; }
    if ((c & 0xE0) == 0xC0 && p[1]) {
      uint32_t cp = ((uint32_t)(c & 0x1F) << 6) | (p[1] & 0x3F);
      p += 2;
      return cp;
    }
    if ((c & 0xF0) == 0xE0 && p[1] && p[2]) {
      uint32_t cp = ((uint32_t)(c & 0x0F) << 12) | ((uint32_t)(p[1] & 0x3F) << 6) | (p[2] & 0x3F);
      p += 3;
      return cp;
    }
    if ((c & 0xF8) == 0xF0 && p[1] && p[2] && p[3]) {
      uint32_t cp = ((uint32_t)(c & 0x07) << 18) | ((uint32_t)(p[1] & 0x3F) << 12) |
                    ((uint32_t)(p[2] & 0x3F) << 6) | (p[3] & 0x3F);
      p += 4;
      return cp;
    }
    p++;
    return '?';
  }

private:
  const char* path_ = nullptr;
  File file_;
  uint8_t* ramData_ = nullptr;
  size_t fileSize_ = 0;
  uint16_t count_ = 0;
  uint8_t lineHeight_ = 25;
  uint8_t ascent_ = 22;
  bool ready_ = false;
  uint32_t tick_ = 1;
  uint32_t cacheMissCount_ = 0;
  uint32_t notFoundCount_ = 0;
  int cacheCap_ = 0;
  Bf4Glyph* cache_ = nullptr;
  uint8_t* flashPool_ = nullptr;

  bool readAt(uint32_t off, uint8_t* dst, size_t len) {
    if (off + len > fileSize_) return false;
    if (ramData_) {
      memcpy(dst, ramData_ + off, len);
      return true;
    }
    if (!file_) return false;
    if (!file_.seek(off)) return false;
    return file_.read(dst, len) == len;
  }

  uint32_t findGlyphOffset(uint32_t targetCp) {
    int lo = 0;
    int hi = (int)count_ - 1;
    while (lo <= hi) {
      int mid = (lo + hi) >> 1;
      uint8_t entry[8];
      if (!readAt(8 + (uint32_t)mid * 8, entry, 8)) return 0;
      uint32_t cp = (uint32_t)entry[0] | ((uint32_t)entry[1] << 8) |
                    ((uint32_t)entry[2] << 16) | ((uint32_t)entry[3] << 24);
      if (cp == targetCp) {
        return (uint32_t)entry[4] | ((uint32_t)entry[5] << 8) |
               ((uint32_t)entry[6] << 16) | ((uint32_t)entry[7] << 24);
      }
      if (cp < targetCp) lo = mid + 1;
      else hi = mid - 1;
    }
    return 0;
  }
};

struct C6SpriteBlob {
  uint16_t w = 0;
  uint16_t h = 0;
  uint8_t* raw = nullptr;
  size_t len = 0;
  char loadedPath[64] = "";

  bool valid() const { return raw != nullptr && w > 0 && h > 0 && len > (8 + (size_t)h * 4); }
  const uint32_t* rowOffsets() const { return (const uint32_t*)(raw + 8); }
  const uint8_t* rlePayload() const { return raw + 8 + (size_t)h * 4; }
};

class AssetsC6 {
public:
  bool begin() {
    if (!LittleFS.begin(false, "/storage", 8, "storage")) {
      Serial.println("[Assets] Failed to mount LittleFS partition 'storage'!");
      return false;
    }
    mounted_ = true;
    Serial.printf("[Assets] Mounted 'storage' LittleFS: total=%u KB, used=%u KB\n",
                  (unsigned)(LittleFS.totalBytes() / 1024),
                  (unsigned)(LittleFS.usedBytes() / 1024));

    font20_.beginFromFile("/font20.bf4", false);
    num32_.beginFromFile("/num32.bf4", true); // ~3.8 KB in RAM (clock, signal counts)
    num44_.beginFromFile("/num44.bf4", true); // ~7.0 KB in RAM (Bento cost hero)
    num56_.beginFromFile("/num56.bf4", true); // ~10.0 KB in RAM (Bento token hero)
    loadMiniIcons();
    return true;
  }

  bool isMounted() const { return mounted_; }
  FontBF4& font20() { return font20_; }
  FontBF4& num32()  { return num32_;  }
  FontBF4& num44()  { return num44_;  }
  FontBF4& num56()  { return num56_;  }

  const C6SpriteBlob* getActivePetFrame(
      SkinId skin,
      MoodId mood,
      uint8_t animPhase,
      bool isPoke,
      bool coffeeCameoActive = false,
      uint8_t coffeeCameoAction = 0) {
    if (!mounted_) return nullptr;
    const SkinMeta& meta = kSkins[(skin < SKIN_COUNT) ? skin : SKIN_SILVER_COFFEE];
    char path[64];

    if (skin == SKIN_SILVER_COFFEE) {
      if (isPoke || coffeeCameoActive) {
        const CoffeeCameoMeta& cm = kCoffeeCameos[coffeeCameoAction % kCoffeeCameoCount];
        snprintf(path, sizeof(path), "/sprites/sc_%s_%u.c6s", cm.action, (unsigned)((animPhase & 3) + 1));
      } else if (mood == MOOD_WORKING) {
        snprintf(path, sizeof(path), "/sprites/coffee_working_%u.c6s", (unsigned)((animPhase & 3) + 1));
      } else if (mood == MOOD_ATTENTION) {
        snprintf(path, sizeof(path), "/sprites/coffee_attention_%u.c6s", (unsigned)((animPhase & 3) + 1));
      } else if (mood == MOOD_DONE) {
        snprintf(path, sizeof(path), "/sprites/coffee_done_%u.c6s", (unsigned)((animPhase & 3) + 1));
      } else {
        snprintf(path, sizeof(path), "/sprites/coffee_idle.c6s");
      }
      if (strcmp(activePet_.loadedPath, path) == 0 && activePet_.valid()) {
        return &activePet_;
      }
      if (loadC6S(path, activePet_)) return &activePet_;
      snprintf(path, sizeof(path), "/sprites/coffee_idle.c6s");
      if (loadC6S(path, activePet_)) return &activePet_;
      snprintf(path, sizeof(path), "/sprites/sc_idle.c6s");
      if (loadC6S(path, activePet_)) return &activePet_;
      return nullptr;
    }

    if (isPoke) {
      if (meta.isDuoduo) {
        const char* frames[4] = {"jump", "cute", "jump", "lick"};
        snprintf(path, sizeof(path), "/sprites/duoduo_%s.c6s", frames[animPhase & 3]);
      } else {
        snprintf(path, sizeof(path), "/sprites/%s_dance_%u.c6s", meta.prefix, (unsigned)((animPhase & 3) + 1));
      }
    } else if (mood == MOOD_WORKING) {
      if (meta.isDuoduo) {
        const char* frames[4] = {"working", "run", "working", "cute"};
        snprintf(path, sizeof(path), "/sprites/duoduo_%s.c6s", frames[animPhase & 3]);
      } else {
        snprintf(path, sizeof(path), "/sprites/%s_run_%u.c6s", meta.prefix, (unsigned)((animPhase & 3) + 1));
      }
    } else if (mood == MOOD_DONE) {
      if (meta.isDuoduo) {
        snprintf(path, sizeof(path), "/sprites/duoduo_%s.c6s", (animPhase & 1) ? "done" : "jump");
      } else {
        snprintf(path, sizeof(path), "/sprites/%s_dance_%u.c6s", meta.prefix, (unsigned)((animPhase & 3) + 1));
      }
    } else if (mood == MOOD_ATTENTION) {
      snprintf(path, sizeof(path), "/sprites/%s_attention.c6s", meta.prefix);
    } else {
      snprintf(path, sizeof(path), "/sprites/%s_idle.c6s", meta.prefix);
    }

    if (strcmp(activePet_.loadedPath, path) == 0 && activePet_.valid()) {
      return &activePet_;
    }
    if (loadC6S(path, activePet_)) return &activePet_;
    snprintf(path, sizeof(path), "/sprites/%s_idle.c6s", meta.prefix);
    if (loadC6S(path, activePet_)) return &activePet_;
    return nullptr;
  }

  const C6SpriteBlob* getMiniIcon(SkinId id) {
    if (!mounted_ || id >= SKIN_COUNT) return nullptr;
    if (!icons_[id].valid()) loadMiniIcons();
    return icons_[id].valid() ? &icons_[id] : nullptr;
  }

  void releaseSpriteCacheForVoice() {
    freeBlob(activePet_);
    for (int i = 0; i < SKIN_COUNT; i++) freeBlob(icons_[i]);
  }

private:
  bool mounted_ = false;
  FontBF4 font20_;
  FontBF4 num32_;
  FontBF4 num44_;
  FontBF4 num56_;
  C6SpriteBlob activePet_;
  C6SpriteBlob icons_[SKIN_COUNT];

  void freeBlob(C6SpriteBlob& b) {
    if (b.raw) { free(b.raw); b.raw = nullptr; }
    b.w = b.h = 0;
    b.len = 0;
    b.loadedPath[0] = '\0';
  }

  bool loadC6S(const char* path, C6SpriteBlob& dst) {
    File f = LittleFS.open(path, "r");
    if (!f) return false;
    size_t sz = f.size();
    if (sz < 16 || sz > 48 * 1024) { f.close(); return false; }
    uint8_t* buf = (uint8_t*)malloc(sz);
    if (!buf) { f.close(); return false; }
    size_t got = f.read(buf, sz);
    f.close();
    if (got != sz || memcmp(buf, "C6S1", 4) != 0) { free(buf); return false; }
    uint16_t w = buf[4] | ((uint16_t)buf[5] << 8);
    uint16_t h = buf[6] | ((uint16_t)buf[7] << 8);
    if (w == 0 || h == 0 || sz <= 8 + (size_t)h * 4) { free(buf); return false; }
    freeBlob(dst);
    dst.raw = buf;
    dst.len = sz;
    dst.w = w;
    dst.h = h;
    strncpy(dst.loadedPath, path, sizeof(dst.loadedPath) - 1);
    dst.loadedPath[sizeof(dst.loadedPath) - 1] = '\0';
    return true;
  }

  void loadMiniIcons() {
    for (uint8_t i = 0; i < SKIN_COUNT; i++) {
      if (icons_[i].valid()) continue;
      char path[48];
      snprintf(path, sizeof(path), "/icons/%s.c6s", kSkins[i].prefix);
      loadC6S(path, icons_[i]);
    }
  }
};

extern AssetsC6 gAssets;
