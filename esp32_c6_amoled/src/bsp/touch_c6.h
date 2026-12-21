#pragma once
#include <Arduino.h>
#include <driver/gpio.h>
#include <esp_timer.h>
#include "i2c_bsp.h"
#include "../config_c6.h"

extern volatile bool gSerialVerbose;

enum TouchGesture : uint8_t {
  GESTURE_NONE = 0,
  GESTURE_DOWN,
  GESTURE_DRAG,
  GESTURE_TAP,
  GESTURE_SWIPE_LEFT,
  GESTURE_SWIPE_RIGHT,
  GESTURE_RELEASE
};

struct TouchEvent {
  TouchGesture gesture = GESTURE_NONE;
  int16_t x = 0;
  int16_t y = 0;
  int16_t startX = 0;
  int16_t startY = 0;
  int16_t dx = 0;
  int16_t dy = 0;
  uint32_t durMs = 0;
  bool isDown = false;
};

class TouchCst9217 {
public:
  bool begin(I2cMasterBus* bus) {
    bus_ = bus;
    i2c_device_config_t dev_cfg = {};
    dev_cfg.dev_addr_length = I2C_ADDR_BIT_LEN_7;
    dev_cfg.scl_speed_hz = 400000;
    dev_cfg.device_address = TOUCH_I2C_ADDR;
    if (i2c_master_bus_add_device(bus_->Get_I2cBusHandle(), &dev_cfg, &dev_) != ESP_OK) {
      Serial.println("[Touch] Failed to add CST9217 I2C device");
      return false;
    }

    gpio_config_t io = {};
    io.intr_type = GPIO_INTR_DISABLE;
    io.mode = GPIO_MODE_OUTPUT;
    io.pin_bit_mask = (1ULL << PIN_TP_RST);
    io.pull_up_en = GPIO_PULLUP_ENABLE;
    gpio_config(&io);

    gpio_config_t intIo = {};
    intIo.intr_type = GPIO_INTR_NEGEDGE;
    intIo.mode = GPIO_MODE_INPUT;
    intIo.pin_bit_mask = (1ULL << PIN_TP_INT);
    intIo.pull_up_en = GPIO_PULLUP_ENABLE;
    gpio_config(&intIo);

    sTouchIrqCount_ = 0;
    sTouchIrqPending_ = false;
    attachInterrupt(digitalPinToInterrupt(PIN_TP_INT), onTouchIntStatic, FALLING);

    resetChip();

    // Probe CST9217/9220 over I2C to verify responsiveness on boot
    uint8_t reg[2] = { 0xD0, 0x00 };
    uint8_t probe[10] = { 0 };
    int rc = bus_->i2c_master_write_read_dev(dev_, reg, 2, probe, 10);
    ready_ = true;
    Serial.printf("[Touch] CST9217 initialized (0x5A, INT=GPIO%d, probe rc=%d b5=0x%02X b6=0x%02X int=%d)\n",
                  PIN_TP_INT, rc, probe[5], probe[6], gpio_get_level((gpio_num_t)PIN_TP_INT));
    return true;
  }

  bool isDown() const { return down_; }
  void setAckEnabled(bool en) { ackEnabled_ = en; }
  uint32_t lastIrqMs() const { return (uint32_t)(sLastIrqUs_ / 1000ULL); }
  uint32_t irqCount() const { return sTouchIrqCount_; }

  void printDiag() {
    uint8_t reg[2] = { 0xD0, 0x00 };
    uint8_t live[10] = { 0 };
    int liveRc = ready_ ? bus_->i2c_master_write_read_dev(dev_, reg, 2, live, 10) : -99;
    Serial.printf(
        "{\"touchDiag\":true,\"down\":%d,\"swipeFired\":%d,\"intPin\":%d,\"irqs\":%lu,"
        "\"lastRc\":%d,\"lastAckRc\":%d,\"liveRc\":%d,\"ok\":%lu,\"err\":%lu,\"resets\":%lu,"
        "\"live\":\"%02X %02X %02X %02X %02X %02X %02X %02X\","
        "\"last\":\"%02X %02X %02X %02X %02X %02X %02X %02X\"}\n",
        down_ ? 1 : 0, swipeFired_ ? 1 : 0, gpio_get_level((gpio_num_t)PIN_TP_INT), (unsigned long)sTouchIrqCount_,
        lastRc_, lastAckRc_, liveRc, (unsigned long)okCount_, (unsigned long)errCount_, (unsigned long)resetCount_,
        live[0], live[1], live[2], live[3], live[4], live[5], live[6], live[7],
        lastRaw_[0], lastRaw_[1], lastRaw_[2], lastRaw_[3], lastRaw_[4], lastRaw_[5], lastRaw_[6], lastRaw_[7]);
  }

  TouchEvent poll(uint32_t nowMs, bool rotate180) {
    TouchEvent ev;
    if (!ready_) return ev;

    // Gentle Waveshare-spec polling + INSTANT 0ms wakeup on GPIO5 INT edge for new touches!
    bool irqHit = sTouchIrqPending_;
    if (irqHit) {
      if (!down_ || (nowMs - lastPollMs_ >= 12UL)) {
        sTouchIrqPending_ = false;
      } else {
        return ev;
      }
    } else if (nowMs - lastPollMs_ < (down_ ? 24UL : 32UL)) {
      return ev;
    }
    lastPollMs_ = nowMs;

    uint16_t rx = 0, ry = 0;
    bool pressed = readRawPoint(&rx, &ry, nowMs);

    if (pressed) {
      if (rotate180) {
        rx = (SCREEN_W - 1) - rx;
        ry = (SCREEN_H - 1) - ry;
      }
      lastSeenMs_ = nowMs;
      if (!down_) {
        down_ = true;
        swipeFired_ = false;
        startX_ = rx;
        startY_ = ry;
        lastX_ = rx;
        lastY_ = ry;
        startMs_ = nowMs;
        lastMoveMs_ = nowMs;
        ev.gesture = GESTURE_DOWN;
        ev.x = rx;
        ev.y = ry;
        ev.startX = startX_;
        ev.startY = startY_;
        ev.isDown = true;
        if (gSerialVerbose && Serial.availableForWrite() >= 96) {
          Serial.printf("[Touch] DOWN (%d,%d) raw=%02X %02X %02X %02X %02X %02X %02X\n",
                        (int)rx, (int)ry,
                        lastRaw_[0], lastRaw_[1], lastRaw_[2], lastRaw_[3], lastRaw_[4], lastRaw_[5], lastRaw_[6]);
        }
      } else {
        if (abs((int)rx - (int)lastX_) >= 2 || abs((int)ry - (int)lastY_) >= 2) {
          lastMoveMs_ = nowMs;
        }
        lastX_ = rx;
        lastY_ = ry;
        int16_t dx = lastX_ - startX_;
        int16_t dy = lastY_ - startY_;
        uint32_t dur = nowMs - startMs_;
        ev.x = lastX_;
        ev.y = lastY_;
        ev.startX = startX_;
        ev.startY = startY_;
        ev.dx = dx;
        ev.dy = dy;
        ev.durMs = dur;
        ev.isDown = true;

        // Ultra-responsive mid-swipe trigger at >=22px horizontal travel (~30ms response!)
        if (!swipeFired_ && abs(dx) >= 22 && abs(dx) > abs(dy)) {
          swipeFired_ = true;
          ev.gesture = (dx < 0) ? GESTURE_SWIPE_LEFT : GESTURE_SWIPE_RIGHT;
          if (gSerialVerbose && Serial.availableForWrite() >= 96) {
            Serial.printf("[Touch] SWIPE_%c (%d,%d)->(%d,%d) dx=%d dy=%d dur=%lums\n",
                          (dx < 0) ? 'L' : 'R',
                          (int)startX_, (int)startY_, (int)lastX_, (int)lastY_,
                          (int)dx, (int)dy, (unsigned long)dur);
          }
        } else if (swipeFired_ && (nowMs - lastMoveMs_ > 220UL)) {
          // Safety anti-latch: if CST9217 ever keeps reporting the same stale coordinate after swipe,
          // automatically unlock down_ so subsequent touches ALWAYS work!
          down_ = false;
          swipeFired_ = false;
          ev.gesture = GESTURE_RELEASE;
          if (gSerialVerbose && Serial.availableForWrite() >= 64) {
            Serial.println("[Touch] Anti-latch unlock after stale post-swipe frame");
          }
        } else {
          ev.gesture = GESTURE_DRAG;
        }
      }
    } else if (down_ && (nowMs - lastSeenMs_ > 55UL)) {
      // Proven 55ms release debounce (ignores any single transient status!=0x06 glitch mid-swipe!)
      down_ = false;
      bool alreadySwiped = swipeFired_;
      swipeFired_ = false;
      if (alreadySwiped) {
        ev.gesture = GESTURE_RELEASE;
        return ev;
      }
      int16_t dx = lastX_ - startX_;
      int16_t dy = lastY_ - startY_;
      uint32_t dur = nowMs - startMs_;
      ev.x = lastX_;
      ev.y = lastY_;
      ev.startX = startX_;
      ev.startY = startY_;
      ev.dx = dx;
      ev.dy = dy;
      ev.durMs = dur;
      if (abs(dx) >= 16 && abs(dx) > abs(dy) && dur < 1400UL) {
        ev.gesture = (dx < 0) ? GESTURE_SWIPE_LEFT : GESTURE_SWIPE_RIGHT;
      } else if (abs(dx) < 22 && abs(dy) < 22 && dur >= 8UL && dur < 1400UL) {
        ev.gesture = GESTURE_TAP;
      } else {
        ev.gesture = GESTURE_RELEASE;
      }
      if (gSerialVerbose && Serial.availableForWrite() >= 96) {
        Serial.printf("[Touch] END g=%u (%d,%d)->(%d,%d) dx=%d dy=%d dur=%lums\n",
                      (unsigned)ev.gesture, (int)startX_, (int)startY_,
                      (int)lastX_, (int)lastY_, (int)dx, (int)dy, (unsigned long)dur);
      }
    }
    return ev;
  }

private:
  static inline volatile bool sTouchIrqPending_ = false;
  static inline volatile uint32_t sTouchIrqCount_ = 0;
  static inline volatile int64_t sLastIrqUs_ = 0;

  static void IRAM_ATTR onTouchIntStatic() {
    sTouchIrqPending_ = true;
    sTouchIrqCount_ = sTouchIrqCount_ + 1;
    sLastIrqUs_ = esp_timer_get_time();
  }

  I2cMasterBus* bus_ = nullptr;
  i2c_master_dev_handle_t dev_ = nullptr;
  bool ready_ = false;
  bool down_ = false;
  bool swipeFired_ = false;
  int16_t startX_ = 0, startY_ = 0, lastX_ = 0, lastY_ = 0;
  uint32_t startMs_ = 0, lastSeenMs_ = 0, lastMoveMs_ = 0, lastPollMs_ = 0;
  int lastRc_ = 0, lastAckRc_ = 0;
  // IMPORTANT: Waveshare's CST9217 firmware treats 0xD000 as read-only report RAM;
  // writing {0xD0, 0x00, 0xAB} overwrites data[0] (0x06 -> 0xAB) and kills touch responsiveness!
  // Matches Waveshare official 09_LVGL_V9_Test/lcd_touch.cpp (read-only 0xD000).
  bool ackEnabled_ = false;
  uint32_t okCount_ = 0, errCount_ = 0, consecErr_ = 0, resetCount_ = 0, lastErrLogMs_ = 0;
  uint8_t lastRaw_[10] = { 0 };

  void resetChip() {
    gpio_set_level((gpio_num_t)PIN_TP_RST, 1);
    vTaskDelay(pdMS_TO_TICKS(50));
    gpio_set_level((gpio_num_t)PIN_TP_RST, 0);
    vTaskDelay(pdMS_TO_TICKS(200));
    gpio_set_level((gpio_num_t)PIN_TP_RST, 1);
    vTaskDelay(pdMS_TO_TICKS(200));
  }

  bool readRawPoint(uint16_t* x, uint16_t* y, uint32_t nowMs) {
    uint8_t reg[2] = { 0xD0, 0x00 };
    uint8_t data[10] = { 0 };
    int rc = bus_->i2c_master_write_read_dev(dev_, reg, 2, data, 10);
    lastRc_ = rc;
    if (rc != ESP_OK) {
      errCount_++;
      consecErr_++;
      if (nowMs - lastErrLogMs_ > 1000UL) {
        lastErrLogMs_ = nowMs;
        Serial.printf("[Touch] I2C read err rc=%d (consec=%lu)\n", rc, (unsigned long)consecErr_);
      }
      if (consecErr_ == 12) {
        consecErr_ = 0;
        resetCount_++;
        Serial.printf("[Touch] I2C err rc=%d x12 -> resetting CST9217 (#%lu)\n", rc, (unsigned long)resetCount_);
        resetChip();
      }
      return false;
    }
    consecErr_ = 0;
    okCount_++;
    if (data[6] != 0xAB) return false;

    memcpy(lastRaw_, data, sizeof(lastRaw_));

    // Acknowledge CST9217/9220 read frame so chip immediately refreshes next touch packet
    if (ackEnabled_) {
      uint8_t ack[3] = { 0xD0, 0x00, 0xAB };
      lastAckRc_ = bus_->i2c_write_buff(dev_, -1, ack, 3);
    }

    uint8_t pts = data[5] & 0x7F;
    uint8_t status = data[0] & 0x0F;
    if (pts == 0 || status != 0x06) return false;

    // Matches SH8601 MADCTL=0x30 orientation with operator precedence bug fixed
    uint16_t py = ((uint16_t)data[1] << 4) | (data[3] >> 4);
    uint16_t pxRaw = ((uint16_t)data[2] << 4) | (data[3] & 0x0F);
    uint16_t px = (pxRaw < SCREEN_W) ? (uint16_t)(SCREEN_W - 1 - pxRaw) : 0;
    *x = min<uint16_t>(px, SCREEN_W - 1);
    *y = min<uint16_t>(py, SCREEN_H - 1);
    return true;
  }
};
