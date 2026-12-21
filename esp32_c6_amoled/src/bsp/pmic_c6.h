#pragma once
#include <Arduino.h>
#include <freertos/FreeRTOS.h>
#include "i2c_bsp.h"

#define XPOWERS_CHIP_AXP2101
#include <XPowersLib.h>

class PmicC6 {
public:
  bool begin(I2cMasterBus* bus, uint8_t addr = 0x34) {
    bus_ = bus;
    addr_ = addr;
    i2c_device_config_t dev_cfg = {};
    dev_cfg.dev_addr_length = I2C_ADDR_BIT_LEN_7;
    dev_cfg.scl_speed_hz = 100000;
    dev_cfg.device_address = addr_;
    if (i2c_master_bus_add_device(bus_->Get_I2cBusHandle(), &dev_cfg, &dev_) != ESP_OK) {
      Serial.println("[PMIC] Failed to add AXP2101 I2C device");
      return false;
    }

    sInstance_ = this;
    if (!pmu_.begin(addr_, readCb, writeCb)) {
      Serial.println("[PMIC] AXP2101 init failed");
      return false;
    }

    pmu_.setVbusCurrentLimit(XPOWERS_AXP2101_VBUS_CUR_LIM_2000MA);
    pmu_.setDC1Voltage(3300);
    pmu_.setALDO1Voltage(3300);
    pmu_.setALDO2Voltage(3300);
    pmu_.setALDO3Voltage(3300);
    pmu_.setALDO4Voltage(3300);

    pmu_.enableALDO1(); // Audio / Mic rail
    pmu_.enableALDO2();
    pmu_.enableALDO3(); // AMOLED panel rail
    pmu_.enableALDO4();

    pmu_.setPrechargeCurr(XPOWERS_AXP2101_PRECHARGE_50MA);
    pmu_.setChargerConstantCurr(XPOWERS_AXP2101_CHG_CUR_500MA);
    pmu_.setChargerTerminationCurr(XPOWERS_AXP2101_CHG_ITERM_25MA);
    pmu_.enableChargerTerminationLimit();
    pmu_.setChargeTargetVoltage(XPOWERS_AXP2101_CHG_VOL_4V2);
    pmu_.enableCellbatteryCharge();
    pmu_.enableBattDetection();
    pmu_.enableVbusVoltageMeasure();
    pmu_.enableBattVoltageMeasure();
    pmu_.enableSystemVoltageMeasure();

    // Configure PWR (PEK) button: 4s long-press hardware power-off, short-press IRQ for screen sleep/brightness
    pmu_.setPowerKeyPressOffTime(XPOWERS_POWEROFF_4S);
    pmu_.setPowerKeyPressOnTime(XPOWERS_POWERON_128MS);
    pmu_.disableIRQ(XPOWERS_AXP2101_ALL_IRQ);
    pmu_.enableIRQ(XPOWERS_AXP2101_PKEY_SHORT_IRQ);
    pmu_.clearIrqStatus();

    ready_ = true;
    Serial.printf("[PMIC] AXP2101 ready. Batt=%d%% (%umV, present=%d) USB=%d (%umV) Chg=%s\n",
                  getBatteryPercent(), (unsigned)getBattVoltageMv(), isBatteryConnected() ? 1 : 0,
                  isUsbPowered() ? 1 : 0, (unsigned)getVbusVoltageMv(), getChargerStatusStr());
    return true;
  }

  // Returns true once per short-press release of the middle PWR button (AXP2101 PEK)
  bool pollPwrShortPress() {
    if (!ready_) return false;
    pmu_.getIrqStatus();
    if (pmu_.isPekeyShortPressIrq()) {
      pmu_.clearIrqStatus();
      return true;
    }
    return false;
  }

  void setAldo3(bool enable) {
    if (!ready_) return;
    if (enable) pmu_.enableALDO3();
    else pmu_.disableALDO3();
  }

  void resetDisplayRail() {
    setAldo3(true);
    vTaskDelay(pdMS_TO_TICKS(100));
    setAldo3(false);
    vTaskDelay(pdMS_TO_TICKS(100));
    setAldo3(true);
    vTaskDelay(pdMS_TO_TICKS(100));
  }

  bool isBatteryConnected() {
    if (!ready_) return false;
    return pmu_.isBatteryConnect();
  }

  int getBatteryPercent() {
    if (!ready_) return 100;
    if (!pmu_.isBatteryConnect()) return 100;
    int pct = pmu_.getBatteryPercent();
    return constrain(pct, 0, 100);
  }

  uint16_t getBattVoltageMv() {
    if (!ready_ || !pmu_.isBatteryConnect()) return 0;
    return pmu_.getBattVoltage();
  }

  uint16_t getVbusVoltageMv() {
    if (!ready_) return 0;
    return pmu_.getVbusVoltage();
  }

  bool isUsbPowered() {
    if (!ready_) return true;
    return pmu_.isVbusIn() || pmu_.isVbusGood();
  }

  bool isCharging() {
    if (!ready_) return false;
    return pmu_.isCharging();
  }

  bool isChargeDone() {
    if (!ready_) return false;
    return pmu_.getChargerStatus() == XPOWERS_AXP2101_CHG_DONE_STATE;
  }

  const char* getChargerStatusStr() {
    if (!ready_) return "off";
    switch (pmu_.getChargerStatus()) {
      case XPOWERS_AXP2101_CHG_TRI_STATE:  return "tri";
      case XPOWERS_AXP2101_CHG_PRE_STATE:  return "pre";
      case XPOWERS_AXP2101_CHG_CC_STATE:   return "cc";
      case XPOWERS_AXP2101_CHG_CV_STATE:   return "cv";
      case XPOWERS_AXP2101_CHG_DONE_STATE: return "done";
      default:                             return "stop";
    }
  }

  void powerOff() {
    if (ready_) pmu_.shutdown();
  }

private:
  I2cMasterBus* bus_ = nullptr;
  i2c_master_dev_handle_t dev_ = nullptr;
  uint8_t addr_ = 0x34;
  XPowersPMU pmu_;
  bool ready_ = false;

  static inline PmicC6* sInstance_ = nullptr;

  static int readCb(uint8_t /*devAddr*/, uint8_t regAddr, uint8_t* data, uint8_t len) {
    if (!sInstance_ || !sInstance_->bus_ || !sInstance_->dev_) return -1;
    for (int i = 0; i < 3; i++) {
      if (sInstance_->bus_->i2c_read_buff(sInstance_->dev_, regAddr, data, len) == ESP_OK) return 0;
      vTaskDelay(pdMS_TO_TICKS(15));
    }
    return -1;
  }

  static int writeCb(uint8_t /*devAddr*/, uint8_t regAddr, uint8_t* data, uint8_t len) {
    if (!sInstance_ || !sInstance_->bus_ || !sInstance_->dev_) return -1;
    for (int i = 0; i < 3; i++) {
      if (sInstance_->bus_->i2c_write_buff(sInstance_->dev_, regAddr, data, len) == ESP_OK) return 0;
      vTaskDelay(pdMS_TO_TICKS(15));
    }
    return -1;
  }
};
