#pragma once
#include <Arduino.h>
#include <WiFiClient.h>
#include <esp_heap_caps.h>
#include "i2c_bsp.h"
#include "codec_board/codec_board.h"
#include "codec_board/codec_init.h"
#include "esp_codec_dev/include/esp_codec_dev.h"

extern volatile bool gAudioStreamingActive;

struct AudioPlayDiag {
  uint32_t ringCap = 0;
  uint32_t prefilled = 0;
  uint32_t expectedBytes = 0;
  uint32_t rxBytes = 0;
  uint32_t underruns = 0;
  uint32_t maxWriteMs = 0;
  uint32_t durMs = 0;
  bool ok = false;
};

class AudioC6 {
public:
  bool begin() {
    set_codec_board_type("C6_AMOLED_2_16");
    codec_init_cfg_t cfg = {};
    cfg.in_mode = CODEC_I2S_MODE_TDM;
    cfg.out_mode = CODEC_I2S_MODE_TDM;
    cfg.in_use_tdm = false;
    cfg.reuse_dev = false;
    if (init_codec(&cfg) != 0) {
      Serial.println("[Audio] init_codec failed!");
      return false;
    }

    speaker_ = get_playback_handle();
    mic_ = get_record_handle();
    if (!speaker_ || !mic_) {
      Serial.println("[Audio] Null speaker/mic handle!");
      return false;
    }

    // Verify open once on boot, then immediately enter low-power standby (~15-25mA battery saved when idle!)
    if (!ensureOpen(true)) {
      return false;
    }
    ready_ = true;
    enterStandby();
    Serial.println("[Audio] ES8311 + ES7210 16kHz TDM ready (on-demand power gating active)");
    return true;
  }

  bool isReady() const { return ready_; }
  const AudioPlayDiag& lastDiag() const { return lastDiag_; }

  // Wake ES8311 speaker (and optionally ES7210 mic) on demand
  bool ensureOpen(bool needMic) {
    if (!speaker_ || !mic_) return false;
    esp_codec_dev_sample_info_t fs = {};
    fs.sample_rate = 16000;
    fs.channel = 2;
    fs.bits_per_sample = 16;

    bool justOpened = false;
    if (!speakerOpen_) {
      if (esp_codec_dev_open(speaker_, &fs) != ESP_CODEC_DEV_OK) {
        Serial.println("[Audio] Failed to open ES8311 speaker");
        return false;
      }
      esp_codec_dev_set_out_vol(speaker_, 95);
      speakerOpen_ = true;
      justOpened = true;
    }
    if (needMic && !micOpen_) {
      if (esp_codec_dev_open(mic_, &fs) != ESP_CODEC_DEV_OK) {
        Serial.println("[Audio] Failed to open ES7210 mic");
        return false;
      }
      esp_codec_dev_set_in_gain(mic_, 34.0f);
      micOpen_ = true;
      justOpened = true;
    }
    if (justOpened) {
      // Brief settle for ES8311/ES7210 analog VMID/PA so startup never pops
      vTaskDelay(pdMS_TO_TICKS(18));
    }
    return true;
  }

  // Close ES7210 mic while keeping ES8311 speaker warm (eliminates RX I2S DMA interrupts during playback!)
  void closeMicOnly() {
    if (mic_ && micOpen_) {
      esp_codec_dev_close(mic_);
      micOpen_ = false;
    }
  }

  // Put both ES7210 mic and ES8311 speaker/PA into low-power suspend when idle
  void enterStandby() {
    closeMicOnly();
    if (speaker_ && speakerOpen_) {
      esp_codec_dev_close(speaker_);
      speakerOpen_ = false;
    }
  }

  // Short gentle chime beep (16kHz stereo, priority-protected so screen redraws never stutter the chime)
  void playTone(float freqHz, uint16_t durMs, float amp = 0.16f, bool autoStandby = false) {
    if (!ready_ || !ensureOpen(false)) return;
    UBaseType_t origPrio = uxTaskPriorityGet(nullptr);
    vTaskPrioritySet(nullptr, 4);

    int totalSamples = (16000 * durMs) / 1000;
    int16_t stereo[256]; // 128 stereo frames = 8ms
    int done = 0;
    while (done < totalSamples) {
      int chunk = min(128, totalSamples - done);
      for (int i = 0; i < chunk; i++) {
        int n = done + i;
        float env = 1.0f;
        if (n < 80) env = n / 80.0f;
        else if (n > totalSamples - 120) env = (totalSamples - n) / 120.0f;
        float s = sinf(2.0f * 3.1415926f * freqHz * n / 16000.0f) * env * amp;
        int16_t v = (int16_t)(s * 32767.0f);
        stereo[i * 2] = v;
        stereo[i * 2 + 1] = v;
      }
      esp_codec_dev_write(speaker_, stereo, chunk * 4);
      done += chunk;
    }
    // Flush 16ms of clean silence so DAC settles quietly
    memset(stereo, 0, sizeof(stereo));
    esp_codec_dev_write(speaker_, stereo, sizeof(stereo));
    esp_codec_dev_write(speaker_, stereo, sizeof(stereo));

    vTaskPrioritySet(nullptr, origPrio);
    if (autoStandby) enterStandby();
  }

  void playStartChime() {
    if (!ready_ || !ensureOpen(true)) return;
    playTone(660.0f, 65, 0.14f, false);
    playTone(990.0f, 80, 0.14f, false);
  }

  void playEndChime() {
    playTone(580.0f, 60, 0.11f, false);
  }

  // Record 16kHz 16-bit mono PCM into caller-provided buffer with live amplitude callback & VAD stop.
  size_t recordMono16k(
      uint8_t* outMonoBuf,
      size_t maxMonoBytes,
      uint32_t maxDurationMs,
      void (*onLevel)(uint8_t level0to100),
      bool (*shouldStopNow)() = nullptr) {
    if (!ready_ || !outMonoBuf || maxMonoBytes < 1024 || !ensureOpen(true)) return 0;

    UBaseType_t origPrio = uxTaskPriorityGet(nullptr);
    vTaskPrioritySet(nullptr, 4);

    // Drain any stale I2S DMA frames (~48ms)
    int16_t stereoChunk[256]; // 128 stereo frames = 512 bytes = 8ms
    for (int d = 0; d < 6; d++) {
      esp_codec_dev_read(mic_, stereoChunk, sizeof(stereoChunk));
    }

    size_t written = 0;
    uint32_t startMs = millis();
    bool speechDetected = false;
    uint32_t lastVoiceMs = startMs;
    uint32_t lastLevelCbMs = 0;

    while (written + 256 <= maxMonoBytes) {
      uint32_t now = millis();
      uint32_t elapsed = now - startMs;
      if (elapsed >= maxDurationMs) break;
      if (shouldStopNow && elapsed > 280UL && shouldStopNow()) {
        Serial.println("[Audio] Manual early stop requested");
        break;
      }

      if (esp_codec_dev_read(mic_, stereoChunk, sizeof(stereoChunk)) != ESP_CODEC_DEV_OK) {
        vTaskDelay(pdMS_TO_TICKS(2));
        continue;
      }

      int16_t* dst = (int16_t*)(outMonoBuf + written);
      uint32_t energySum = 0;
      for (int i = 0; i < 128; i++) {
        int32_t l = stereoChunk[i * 2];
        int32_t r = stereoChunk[i * 2 + 1];
        int32_t m = (abs(l) >= abs(r)) ? l : r;
        int16_t sample = (int16_t)constrain(m, -32768, 32767);
        dst[i] = sample;
        energySum += (uint32_t)abs(sample);
      }
      written += 256;

      uint32_t avgAmp = energySum / 128;
      if (avgAmp > 480) {
        speechDetected = true;
        lastVoiceMs = now;
      }

      if (onLevel && (now - lastLevelCbMs >= 75UL)) {
        lastLevelCbMs = now;
        uint8_t lvl = (uint8_t)constrain((int)((avgAmp * 100) / 3600), 6, 100);
        onLevel(lvl);
      }

      if (speechDetected && elapsed > 1000UL && (now - lastVoiceMs) > 580UL) {
        break;
      }
    }

    vTaskPrioritySet(nullptr, origPrio);
    // Shut down ES7210 + RX DMA immediately after recording so playback has zero RX ISR contention
    closeMicOnly();
    if (onLevel) onLevel(0);
    Serial.printf("[Audio] Recorded %u bytes (%.2fs, speech=%d)\n",
                  (unsigned)written, written / 32000.0f, speechDetected ? 1 : 0);
    return written;
  }

  // Zero-stutter 16kHz 16-bit mono WAV playback from WiFiClient -> ES8311 speaker:
  // - Raises task priority to 4 BEFORE prefill and pauses loopTask Flash/QSPI activity (gAudioStreamingActive)
  // - Allocates up to 48 KB RAM ring buffer (1.5s cushion) with 24 KB (750ms) pre-buffer
  // - Writes in 16ms chunks (512B mono -> 1024B stereo) to drain ESP32's 5.7KB LwIP TCP window smoothly
  // - Records full telemetry (underruns, ringCap, rxBytes, maxWriteMs) for live verification
  bool playMonoWavFromClient(WiFiClient& client, int contentLength, void (*onLevel)(uint8_t)) {
    lastDiag_ = AudioPlayDiag{};
    if (!ready_ || !ensureOpen(false)) return false;
    closeMicOnly();
    client.setNoDelay(true);

    // Pause UI LittleFS Flash reads & QSPI DMA so single-core ESP32-C6 has zero Flash XIP cache stalls!
    gAudioStreamingActive = true;
    UBaseType_t origPrio = uxTaskPriorityGet(nullptr);
    vTaskPrioritySet(nullptr, 4);

    auto cleanup = [&](uint8_t* ringBuf, bool ok) -> bool {
      if (ringBuf) free(ringBuf);
      vTaskPrioritySet(nullptr, origPrio);
      gAudioStreamingActive = false;
      enterStandby();
      if (onLevel) onLevel(0);
      lastDiag_.ok = ok;
      Serial.printf("[Audio] Play done ok=%d ring=%u pre=%u rx=%u/%u underruns=%u maxWr=%ums dur=%ums\n",
                    ok ? 1 : 0, (unsigned)lastDiag_.ringCap, (unsigned)lastDiag_.prefilled,
                    (unsigned)lastDiag_.rxBytes, (unsigned)lastDiag_.expectedBytes,
                    (unsigned)lastDiag_.underruns, (unsigned)lastDiag_.maxWriteMs, (unsigned)lastDiag_.durMs);
      return ok;
    };

    // 1. Parse RIFF/WAVE chunks cleanly until "data" chunk
    uint8_t riff[12];
    if (readExact(client, riff, 12, 4000) < 12) return cleanup(nullptr, false);
    int streamRemain = (contentLength > 12) ? (contentLength - 12) : (2 * 1024 * 1024);
    int dataBytes = streamRemain;

    if (memcmp(riff, "RIFF", 4) == 0 && memcmp(riff + 8, "WAVE", 4) == 0) {
      int skipped = 0;
      while (streamRemain >= 8 && skipped < 16384) {
        uint8_t chHdr[8];
        if (readExact(client, chHdr, 8, 3000) < 8) return cleanup(nullptr, false);
        streamRemain -= 8;
        uint32_t chSize = (uint32_t)chHdr[4] | ((uint32_t)chHdr[5] << 8) |
                          ((uint32_t)chHdr[6] << 16) | ((uint32_t)chHdr[7] << 24);
        if (memcmp(chHdr, "data", 4) == 0) {
          dataBytes = (chSize > 0 && (int)chSize <= streamRemain) ? (int)chSize : streamRemain;
          break;
        }
        int toSkip = min<int>((int)chSize, streamRemain);
        uint8_t dump[256];
        while (toSkip > 0) {
          int step = min<int>(toSkip, (int)sizeof(dump));
          int got = readExact(client, dump, step, 2000);
          if (got <= 0) return cleanup(nullptr, false);
          toSkip -= got;
          streamRemain -= got;
          skipped += got;
        }
      }
    }

    if (dataBytes <= 0) return cleanup(nullptr, false);
    lastDiag_.expectedBytes = (uint32_t)dataBytes;

    // 2. Allocate temporary RAM ring buffer (48KB = 1.5s cushion)
    size_t ringCap = 48 * 1024;
    uint8_t* ring = (uint8_t*)malloc(ringCap);
    if (!ring) { ringCap = 32 * 1024; ring = (uint8_t*)malloc(ringCap); }
    if (!ring) { ringCap = 16 * 1024; ring = (uint8_t*)malloc(ringCap); }
    if (!ring) { ringCap = 8 * 1024;  ring = (uint8_t*)malloc(ringCap); }
    if (!ring) return cleanup(nullptr, false);
    lastDiag_.ringCap = (uint32_t)ringCap;

    size_t rHead = 0, rTail = 0, rCount = 0;
    int netRemain = dataBytes;
    bool netDone = false;

    auto refillRing = [&](bool blockBrief) {
      int loops = 0;
      while (!netDone && netRemain > 0 && rCount < ringCap && loops < 16) {
        int avail = client.available();
        if (avail <= 0) {
          if (!client.connected()) { netDone = true; break; }
          if (!blockBrief) break;
          vTaskDelay(pdMS_TO_TICKS(2));
          loops++;
          continue;
        }
        size_t freeSpace = ringCap - rCount;
        size_t contig = min<size_t>(freeSpace, ringCap - rHead);
        size_t want = min<size_t>(contig, (size_t)min<int>(avail, netRemain));
        want = min<size_t>(want, 4096);
        int n = client.read(ring + rHead, want);
        if (n <= 0) break;
        rHead = (rHead + (size_t)n) % ringCap;
        rCount += (size_t)n;
        netRemain -= n;
        lastDiag_.rxBytes += (uint32_t)n;
        if (netRemain <= 0) netDone = true;
        loops++;
      }
    };

    // 3. Pre-buffer up to 24 KB (~750ms cushion!) before starting ES8311 DMA playback
    size_t prefillTarget = min<size_t>((size_t)dataBytes, min<size_t>(ringCap / 2, 24576));
    uint32_t preStart = millis();
    while (rCount < prefillTarget && !netDone && (millis() - preStart) < 1800UL) {
      refillRing(true);
    }
    lastDiag_.prefilled = (uint32_t)rCount;

    static constexpr int kMonoChunkBytes = 512; // 256 mono samples = 16ms per I2S DMA write (keeps 5.7KB TCP window open!)
    uint8_t monoBuf[kMonoChunkBytes];
    int16_t stereoBuf[kMonoChunkBytes];         // 256 stereo frames = 1024 bytes
    uint32_t playStartMs = millis();
    bool firstChunk = true;
    uint32_t emptySinceMs = 0;

    while (rCount >= 2 || (!netDone && netRemain > 0)) {
      refillRing(false);

      if (rCount < 2) {
        if (netDone || netRemain <= 0) break;
        if (emptySinceMs == 0) {
          emptySinceMs = millis();
          lastDiag_.underruns++;
        }
        if (millis() - emptySinceMs > 3000UL) break;
        refillRing(true);
        continue;
      }
      emptySinceMs = 0;

      size_t take = min<size_t>(rCount, (size_t)kMonoChunkBytes);
      take &= ~((size_t)1);
      if (take == 0) continue;

      size_t firstPart = min<size_t>(take, ringCap - rTail);
      memcpy(monoBuf, ring + rTail, firstPart);
      if (take > firstPart) {
        memcpy(monoBuf + firstPart, ring, take - firstPart);
      }
      rTail = (rTail + take) % ringCap;
      rCount -= take;

      int samples = (int)(take / 2);
      int16_t* src = (int16_t*)monoBuf;
      bool isFinalChunk = (netDone || netRemain <= 0) && (rCount < 2);

      for (int i = 0; i < samples; i++) {
        int32_t s = src[i];
        if (firstChunk && i < 96) {
          s = (s * i) / 96; // 6ms smooth fade-in
        }
        if (isFinalChunk && samples > 96 && i >= samples - 96) {
          s = (s * (samples - 1 - i)) / 96; // 6ms smooth fade-out
        }
        int16_t v = (int16_t)s;
        stereoBuf[i * 2] = v;
        stereoBuf[i * 2 + 1] = v;
      }
      firstChunk = false;

      refillRing(false);
      uint32_t w0 = millis();
      esp_codec_dev_write(speaker_, stereoBuf, samples * 4);
      uint32_t wDur = millis() - w0;
      if (wDur > lastDiag_.maxWriteMs) lastDiag_.maxWriteMs = wDur;
    }

    // Flush 48ms of clean silence so ES8311 DAC settles silently before standby
    memset(stereoBuf, 0, sizeof(stereoBuf));
    esp_codec_dev_write(speaker_, stereoBuf, sizeof(stereoBuf));
    esp_codec_dev_write(speaker_, stereoBuf, sizeof(stereoBuf));
    esp_codec_dev_write(speaker_, stereoBuf, sizeof(stereoBuf));

    lastDiag_.durMs = millis() - playStartMs;
    return cleanup(ring, lastDiag_.rxBytes > 0);
  }

private:
  esp_codec_dev_handle_t speaker_ = nullptr;
  esp_codec_dev_handle_t mic_ = nullptr;
  bool ready_ = false;
  bool speakerOpen_ = false;
  bool micOpen_ = false;
  AudioPlayDiag lastDiag_;

  static int readExact(WiFiClient& client, uint8_t* dst, int len, uint32_t timeoutMs) {
    int total = 0;
    uint32_t start = millis();
    while (total < len && (millis() - start) < timeoutMs) {
      int avail = client.available();
      if (avail > 0) {
        int n = client.read(dst + total, min(avail, len - total));
        if (n > 0) {
          total += n;
          start = millis();
        }
      } else if (!client.connected()) {
        break;
      } else {
        vTaskDelay(pdMS_TO_TICKS(2));
      }
    }
    return total;
  }
};
