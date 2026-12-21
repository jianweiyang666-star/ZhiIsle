#pragma once
#include <Arduino.h>
#include <math.h>
#include "i2c_bsp.h"

// Ultra-lightweight QMI8658 6-axis IMU shake detector (I2C 0x6B)
class ImuShakeC6 {
public:
  bool begin(I2cMasterBus* bus, uint8_t addr = 0x6B) {
    bus_ = bus;
    i2c_device_config_t cfg = {};
    cfg.dev_addr_length = I2C_ADDR_BIT_LEN_7;
    cfg.scl_speed_hz = 400000;
    cfg.device_address = addr;
    if (i2c_master_bus_add_device(bus_->Get_I2cBusHandle(), &cfg, &dev_) != ESP_OK) {
      return false;
    }

    uint8_t who = 0;
    if (bus_->i2c_read_buff(dev_, 0x00, &who, 1) != ESP_OK || who != 0x05) {
      Serial.printf("[IMU] QMI8658 not detected (WHO_AM_I=0x%02X)\n", who);
      return false;
    }

    // CTRL1: address auto-increment
    uint8_t v = 0x60;
    bus_->i2c_write_buff(dev_, 0x02, &v, 1);
    // CTRL2: Accel +/- 4g, ODR ~125Hz
    v = 0x16;
    bus_->i2c_write_buff(dev_, 0x03, &v, 1);
    // CTRL7: Enable accelerometer only (low power)
    v = 0x01;
    bus_->i2c_write_buff(dev_, 0x08, &v, 1);

    ready_ = true;
    Serial.println("[IMU] QMI8658 accelerometer ready (shake-to-talk)");
    return true;
  }

  // Returns true once when a deliberate shake is detected (cooldown 2.2s)
  bool pollShake(uint32_t nowMs) {
    if (!ready_) return false;
    if (nowMs - lastPollMs_ < 45UL) return false;
    lastPollMs_ = nowMs;
    if (nowMs - lastTriggerMs_ < 2200UL) return false;

    uint8_t buf[6] = {};
    if (bus_->i2c_read_buff(dev_, 0x35, buf, 6) != ESP_OK) return false;

    int16_t ax = (int16_t)((buf[1] << 8) | buf[0]);
    int16_t ay = (int16_t)((buf[3] << 8) | buf[2]);
    int16_t az = (int16_t)((buf[5] << 8) | buf[4]);
    // At +/- 4g, 1g = 8192 LSB
    float gx = ax / 8192.0f;
    float gy = ay / 8192.0f;
    float gz = az / 8192.0f;
    float mag = sqrtf(gx * gx + gy * gy + gz * gz);

    if (fabsf(mag - 1.0f) > 1.15f) {
      if (nowMs - firstSpikeMs_ > 650UL) {
        spikeCount_ = 1;
        firstSpikeMs_ = nowMs;
      } else {
        spikeCount_++;
        if (spikeCount_ >= 2) {
          spikeCount_ = 0;
          lastTriggerMs_ = nowMs;
          Serial.printf("[IMU] Shake detected (mag=%.2fg)\n", mag);
          return true;
        }
      }
    }
    return false;
  }

private:
  I2cMasterBus* bus_ = nullptr;
  i2c_master_dev_handle_t dev_ = nullptr;
  bool ready_ = false;
  uint32_t lastPollMs_ = 0;
  uint32_t firstSpikeMs_ = 0;
  uint32_t lastTriggerMs_ = 0;
  uint8_t spikeCount_ = 0;
};
