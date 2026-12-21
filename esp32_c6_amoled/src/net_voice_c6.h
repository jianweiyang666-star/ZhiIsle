#pragma once
#include <Arduino.h>
#include <WiFi.h>
#include <WebServer.h>
#include <DNSServer.h>
#include <ESPmDNS.h>
#include <Preferences.h>
#include <ArduinoJson.h>
#include <esp_mac.h>
#include <esp_system.h>
#include <time.h>
#include <vector>
#include <algorithm>
#include "config_c6.h"
#include "state_c6.h"
#include "assets_c6.h"
#include "bsp/audio_c6.h"
#include "bsp/touch_c6.h"
extern TouchCst9217 gTouch;
extern volatile bool gSerialVerbose;
extern void printPerfJson(bool resetCounters);

struct SavedWifiC6 {
  String ssid;
  String pass;
};

static const char kC6PortalHtml[] PROGMEM = R"rawliteral(<!DOCTYPE html>
<html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>AI 灵动岛 · 方屏语音控制台</title>
<style>
:root{--bg:#0a0b0f;--card:#141720;--border:#262c3a;--text:#f3f5f8;--muted:#8d96a8;--accent:#38bdf8;--green:#34d399;--red:#fb7185}
*{box-sizing:border-box;margin:0;padding:0}body{font-family:-apple-system,BlinkMacSystemFont,"PingFang SC",sans-serif;background:var(--bg);color:var(--text);padding:16px;max-width:440px;margin:0 auto}
h1{font-size:19px;margin-bottom:4px}.sub{font-size:12px;color:var(--muted);margin-bottom:14px}
.card{background:var(--card);border:1px solid var(--border);border-radius:16px;padding:14px;margin-bottom:12px}
.row{display:flex;gap:8px;margin-bottom:8px}input{width:100%;padding:10px 12px;border-radius:10px;border:1px solid var(--border);background:#0d1017;color:var(--text);font-size:14px}
button{padding:10px 14px;border-radius:10px;border:none;background:var(--accent);color:#04121d;font-weight:700;font-size:13px;cursor:pointer}
button.sec{background:#232938;color:var(--text)}button.del{background:rgba(251,113,133,.2);color:var(--red);padding:6px 10px}
.item{display:flex;justify-content:space-between;align-items:center;padding:8px 10px;background:#0d1017;border-radius:10px;margin-bottom:6px;font-size:13px}
.scan{max-height:160px;overflow-y:auto;margin-bottom:8px}.scan div{padding:7px 10px;border-bottom:1px solid #1b202d;cursor:pointer;display:flex;justify-content:space-between;font-size:13px}
</style></head><body>
<h1>🏝️ AI 灵动岛 · 2.16" 方屏语音</h1><div class="sub" id="st">加载中...</div>
<div class="card"><div class="row"><button class="sec" style="width:100%" onclick="scan()">🔍 扫描 2.4GHz WiFi</button></div>
<div class="scan" id="sl"></div>
<div class="row"><input id="ssid" placeholder="WiFi 名称（2.4GHz）"></div>
<div class="row"><input id="pass" type="password" placeholder="WiFi 密码"></div>
<div class="row"><button style="width:100%" onclick="add()">保存并连接</button></div>
<div id="saved"></div></div>
<div class="card"><div class="row"><input id="dname" placeholder="设备名"><button class="sec" onclick="saveDev(false)">改名</button></div>
<div class="row"><input id="pin" placeholder="屏幕 4 位配对码"><button class="del" onclick="saveDev(true)">换新码</button></div></div>
<script>
async function load(){try{const d=await(await fetch('/api/status')).json();
document.getElementById('st').textContent=`${d.deviceName} · ${d.netMode} · ${d.ip} · PIN ${d.pairRequired?'开启':'关闭'}`;
document.getElementById('dname').value=d.deviceName||'';
document.getElementById('saved').innerHTML=(d.savedWifis||[]).map(w=>`<div class="item"><span>📶 ${w}</span><button class="del" onclick="delW('${w.replace(/'/g,"\\'")}')">删</button></div>`).join('');}catch(e){}}
async function scan(){const el=document.getElementById('sl');el.innerHTML='<div>扫描中...</div>';
const list=await(await fetch('/api/wifi/scan')).json();
el.innerHTML=list.map(n=>`<div onclick="document.getElementById('ssid').value='${n.ssid.replace(/'/g,"\\'")}'"><span>${n.ssid}</span><span>${n.rssi}dBm</span></div>`).join('');}
async function add(){await fetch('/api/wifi/add',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({ssid:ssid.value.trim(),pass:pass.value})});setTimeout(load,2500);}
async function delW(s){await fetch('/api/wifi/delete',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({ssid:s})});load();}
async function saveDev(r){const p=pin.value.trim().toUpperCase();await fetch('/api/device',{method:'POST',headers:{'Content-Type':'application/json','X-AINotch-Pair':p},body:JSON.stringify({pair:p,deviceName:dname.value.trim(),regeneratePair:r})});load();}
load();
</script></body></html>)rawliteral";

class NetVoiceManagerC6 {
public:
  void begin(AudioC6* audio) {
    audio_ = audio;
    initIdentity();
    loadPrefs();
    setupRoutes();
    if (savedWifis_.empty()) {
      startPortal();
    } else {
      startStaConnect();
    }
  }

  void loop() {
    if (apActive_) dnsServer_.processNextRequest();
    server_.handleClient();
    pollSerialCmds();

    C6IslandState snap = gState.snapshot();

    if (snap.forcePortalRequested) {
      gState.update([](C6IslandState& s) {
        s.forcePortalRequested = false;
        s.showPortalOverlay = true;
      });
      startPortal();
      return;
    }

    // True trailing debounce: commit NVS Flash ONLY 800ms AFTER last edit AND while user is idle!
    if (snap.configDirty && !gUiBusyFlag) {
      uint32_t nowSave = millis();
      if (nowSave - snap.configDirtyMs >= 800UL) {
        savePrefs(snap.brightness, snap.rotate180, snap.shakeToTalk, snap.skin);
        gState.update([nowSave](C6IslandState& s) {
          // Clear only if no newer edit occurred while savePrefs was writing Flash
          if (nowSave - s.configDirtyMs >= 800UL) s.configDirty = false;
        });
      }
    }

    if (snap.pendingMacAction != MAC_ACT_NONE) {
      PendingMacAction act = snap.pendingMacAction;
      SkinId sk = snap.pendingMacSkin;
      String tKey = snap.pendingTaskKey;
      String tApp = snap.pendingTaskApp;
      String tTitle = snap.pendingTaskTitle;
      gState.update([](C6IslandState& s) {
        s.pendingMacAction = MAC_ACT_NONE;
        s.pendingTaskKey[0] = '\0';
        s.pendingTaskApp[0] = '\0';
        s.pendingTaskTitle[0] = '\0';
      });
      // Queue for BOTH LAN Mac pickup (/api/state + /api/action) and USB-direct pickup!
      queuedAction_ = act;
      queuedActionId_++;
      queuedSkin_ = sk;
      queuedTaskKey_ = tKey;
      queuedTaskApp_ = tApp;
      queuedTaskTitle_ = tTitle;
      queuedAtMs_ = millis();

      if (snap.netMode == NET_WIFI_OK && snap.voiceHost[0] != '\0' && snap.voicePort > 0 &&
          (act == MAC_ACT_SKIN || act == MAC_ACT_POKE || act == MAC_ACT_MARK_GREEN_READ || act == MAC_ACT_REFRESH)) {
        sendActionToMac(snap, act, sk);
      }
      if (audio_ && audio_->isReady()) {
        if (act == MAC_ACT_APPROVE_TASK) {
          audio_->playTone(988.0f, 55, 0.12f, true);
        } else if (act == MAC_ACT_DENY_TASK) {
          audio_->playTone(440.0f, 50, 0.10f, true);
        } else if (act == MAC_ACT_MARK_GREEN_READ || act == MAC_ACT_JUMP_TASK) {
          audio_->playTone(880.0f, 50, 0.10f, true);
        }
      }
    }

    if (snap.voiceTriggerRequested) {
      gState.update([](C6IslandState& s) { s.voiceTriggerRequested = false; });
      runVoiceSession();
      return;
    }

    // Dynamic WiFi Modem Sleep: full-speed (4ms) on USB or during Voice, MIN_MODEM (~40-60mA saved!) on battery idle
    updateWifiPowerSave(snap);

    if (pendingReconnect_) {
      pendingReconnect_ = false;
      startStaConnect();
      return;
    }

    uint32_t now = millis();
    if (connecting_) {
      if (WiFi.status() == WL_CONNECTED) {
        onWifiConnected();
      } else if (now - connectStartMs_ > 12000UL) {
        tryNextWifi();
      }
    } else if (!apActive_) {
      if (now - lastHealthMs_ > 5000UL) {
        lastHealthMs_ = now;
        if (WiFi.status() == WL_CONNECTED) {
          int8_t rssi = WiFi.RSSI();
          gState.update([rssi](C6IslandState& s) { s.rssi = rssi; });
        } else {
          gState.update([](C6IslandState& s) { s.netMode = NET_CONNECTING; });
          startStaConnect();
        }
      }
    } else if (!savedWifis_.empty() && WiFi.softAPgetStationNum() == 0 && (now - lastApRetryMs_ > 60000UL)) {
      lastApRetryMs_ = now;
      startStaConnect();
    }
  }

private:
  AudioC6* audio_ = nullptr;
  WebServer server_{80};
  DNSServer dnsServer_;
  Preferences prefs_;
  std::vector<SavedWifiC6> savedWifis_;
  std::vector<int> connectOrder_;
  size_t connectIdx_ = 0;

  bool apActive_ = false;
  bool connecting_ = false;
  bool pendingReconnect_ = false;
  bool mdnsStarted_ = false;
  bool wifiModemSleep_ = false;
  bool hasRemoteSkin_ = false;
  SkinId lastRemoteSkin_ = SKIN_SILVER_COFFEE;
  uint32_t connectStartMs_ = 0;
  uint32_t lastHealthMs_ = 0;
  uint32_t lastApRetryMs_ = 0;
  String serialLine_;
  PendingMacAction queuedAction_ = MAC_ACT_NONE;
  uint32_t queuedActionId_ = 0;
  uint32_t queuedAtMs_ = 0;
  SkinId queuedSkin_ = SKIN_SILVER_COFFEE;
  String queuedTaskKey_;
  String queuedTaskApp_;
  String queuedTaskTitle_;
  static constexpr uint32_t kQueuedActionTtlMs = 20000UL;

  String deviceId_, deviceName_, mdnsHost_, apSsid_, pairCode_;
  bool pairRequired_ = true;
  String activeOwner_;
  uint32_t lastOwnerSyncMs_ = 0;
  static constexpr uint32_t kOwnerLeaseTimeoutMs = 90000UL;

  static void onMicLevel(uint8_t lvl) {
    gState.update([lvl](C6IslandState& s) { s.voiceLevel = lvl; });
  }

  void initIdentity() {
    uint8_t mac[6] = {};
    esp_read_mac(mac, ESP_MAC_WIFI_STA);
    char idBuf[8], hostBuf[28], apBuf[28];
    snprintf(idBuf, sizeof(idBuf), "%02X%02X", mac[4], mac[5]);
    snprintf(hostBuf, sizeof(hostBuf), "%s-%02x%02x", MDNS_HOSTNAME, mac[4], mac[5]);
    snprintf(apBuf, sizeof(apBuf), "AINotch-%s", idBuf);
    deviceId_ = idBuf;
    mdnsHost_ = hostBuf;
    apSsid_ = apBuf;
    deviceName_ = String("AINotch-") + deviceId_;
    pairCode_ = deviceId_;
  }

  void syncIdentityToState() {
    gState.update([this](C6IslandState& s) {
      strncpy(s.deviceId, deviceId_.c_str(), sizeof(s.deviceId) - 1);
      strncpy(s.deviceName, deviceName_.c_str(), sizeof(s.deviceName) - 1);
      strncpy(s.mdnsHost, mdnsHost_.c_str(), sizeof(s.mdnsHost) - 1);
      strncpy(s.apSsid, apSsid_.c_str(), sizeof(s.apSsid) - 1);
      strncpy(s.pairCode, pairCode_.c_str(), sizeof(s.pairCode) - 1);
      s.pairRequired = pairRequired_;
    });
  }

  void loadPrefs() {
    prefs_.begin("ainotch_c6", true);
    uint8_t bri = prefs_.getUChar("bri", 90);
    bool rot = prefs_.getBool("rot180", false);
    bool shake = prefs_.getBool("shake", true);
    uint8_t skin = prefs_.getUChar("skin", (uint8_t)SKIN_SILVER_COFFEE);
    if (skin >= SKIN_COUNT) skin = SKIN_SILVER_COFFEE;
    String dn = prefs_.getString("dev_name", "");
    dn.trim();
    if (dn.length() > 0 && dn.length() <= 24) deviceName_ = dn;
    String pin = prefs_.getString("pair_code", "");
    pin.trim();
    pin.toUpperCase();
    if (pin.length() >= 4 && pin.length() <= 8) pairCode_ = pin;
    pairRequired_ = prefs_.getBool("pair_req", true);

    savedWifis_.clear();
    uint8_t cnt = min<uint8_t>(prefs_.getUChar("w_cnt", 0), MAX_SAVED_WIFIS);
    for (uint8_t i = 0; i < cnt; i++) {
      char ks[10], kp[10];
      snprintf(ks, sizeof(ks), "w_s%u", i);
      snprintf(kp, sizeof(kp), "w_p%u", i);
      String ss = prefs_.getString(ks, "");
      String pp = prefs_.getString(kp, "");
      if (ss.length() > 0) savedWifis_.push_back({ss, pp});
    }
    prefs_.end();

    // Bonus convenience: if user previously configured WiFi in factory Xiaozhi NVS ("wifi" namespace),
    // auto-import SSID/password so the board connects seamlessly on first boot!
    if (savedWifis_.empty()) {
      Preferences xzPrefs;
      if (xzPrefs.begin("wifi", true)) {
        String s0 = xzPrefs.getString("ssid", "");
        String p0 = xzPrefs.getString("password", "");
        if (s0.isEmpty()) {
          s0 = xzPrefs.getString("ssid0", "");
          p0 = xzPrefs.getString("password0", "");
        }
        xzPrefs.end();
        if (s0.length() > 0) {
          savedWifis_.push_back({s0, p0});
          persistWifis();
          Serial.printf("[WiFi] Auto-imported saved WiFi '%s' from existing NVS!\n", s0.c_str());
        }
      }
    }

    gState.update([bri, rot, shake, skin](C6IslandState& s) {
      s.brightness = constrain(bri, 20, 100);
      s.rotate180 = rot;
      s.shakeToTalk = shake;
      s.skin = (SkinId)skin;
    });
    syncIdentityToState();
    Serial.printf("[Identity] %s (%s.local) PIN=%s WiFis=%u\n",
                  deviceName_.c_str(), mdnsHost_.c_str(), pairCode_.c_str(), (unsigned)savedWifis_.size());
  }

  void savePrefs(uint8_t bri, bool rot, bool shake, SkinId skin) {
    prefs_.begin("ainotch_c6", false);
    if (prefs_.getUChar("bri", 255) != bri)           prefs_.putUChar("bri", bri);
    if (prefs_.getBool("rot180", !rot) != rot)        prefs_.putBool("rot180", rot);
    if (prefs_.getBool("shake", !shake) != shake)     prefs_.putBool("shake", shake);
    if (prefs_.getUChar("skin", 255) != (uint8_t)skin) prefs_.putUChar("skin", (uint8_t)skin);
    prefs_.end();
  }

  void persistIdentity() {
    prefs_.begin("ainotch_c6", false);
    prefs_.putString("dev_name", deviceName_);
    prefs_.putString("pair_code", pairCode_);
    prefs_.putBool("pair_req", pairRequired_);
    prefs_.end();
    syncIdentityToState();
    if (mdnsStarted_) startMdns();
  }

  void persistWifis() {
    prefs_.begin("ainotch_c6", false);
    uint8_t cnt = min<size_t>(savedWifis_.size(), MAX_SAVED_WIFIS);
    prefs_.putUChar("w_cnt", cnt);
    for (uint8_t i = 0; i < cnt; i++) {
      char ks[10], kp[10];
      snprintf(ks, sizeof(ks), "w_s%u", i);
      snprintf(kp, sizeof(kp), "w_p%u", i);
      prefs_.putString(ks, savedWifis_[i].ssid);
      prefs_.putString(kp, savedWifis_[i].pass);
    }
    prefs_.end();
  }

  void addWifi(const String& ssid, const String& pass) {
    if (ssid.isEmpty()) return;
    for (auto it = savedWifis_.begin(); it != savedWifis_.end(); ++it) {
      if (it->ssid == ssid) { savedWifis_.erase(it); break; }
    }
    savedWifis_.insert(savedWifis_.begin(), {ssid, pass});
    if (savedWifis_.size() > MAX_SAVED_WIFIS) savedWifis_.resize(MAX_SAVED_WIFIS);
    persistWifis();
  }

  void delWifi(const String& ssid) {
    for (auto it = savedWifis_.begin(); it != savedWifis_.end(); ++it) {
      if (it->ssid == ssid) { savedWifis_.erase(it); break; }
    }
    persistWifis();
  }

  bool isPairOk(const String& provided) const {
    if (!pairRequired_) return true;
    String p = provided;
    p.trim();
    p.toUpperCase();
    return p.length() > 0 && p.equalsIgnoreCase(pairCode_);
  }

  void startMdns() {
    if (mdnsStarted_) MDNS.end();
    if (MDNS.begin(mdnsHost_.c_str())) {
      MDNS.setInstanceName(deviceName_.c_str());
      MDNS.addService("ainotch", "tcp", 80);
      MDNS.addServiceTxt("ainotch", "tcp", "id", deviceId_.c_str());
      MDNS.addServiceTxt("ainotch", "tcp", "name", deviceName_.c_str());
      MDNS.addServiceTxt("ainotch", "tcp", "host", mdnsHost_.c_str());
      MDNS.addServiceTxt("ainotch", "tcp", "pair", pairRequired_ ? "1" : "0");
      MDNS.addServiceTxt("ainotch", "tcp", "board", "esp32-c6-amoled-2.16");
      MDNS.addServiceTxt("ainotch", "tcp", "ver", "2.1");
      MDNS.addService("http", "tcp", 80);
      mdnsStarted_ = true;
      Serial.printf("[mDNS] Advertising %s (%s.local, board=esp32-c6-amoled-2.16)\n",
                    deviceName_.c_str(), mdnsHost_.c_str());
    }
  }

  void updateWifiPowerSave(const C6IslandState& snap) {
    bool wantSleep = (!snap.isUsbPowered && snap.batteryPresent &&
                      snap.netMode == NET_WIFI_OK && snap.voicePhase == VOICE_OFF &&
                      !apActive_ && !connecting_);
    if (wantSleep != wifiModemSleep_) {
      WiFi.setSleep(wantSleep ? WIFI_PS_MIN_MODEM : WIFI_PS_NONE);
      wifiModemSleep_ = wantSleep;
      gState.update([wantSleep](C6IslandState& s) { s.wifiModemSleep = wantSleep; });
      Serial.printf("[Power] WiFi sleep -> %s\n", wantSleep ? "MIN_MODEM (battery)" : "NONE (full speed)");
    }
  }

  void startStaConnect() {
    if (savedWifis_.empty()) { startPortal(); return; }
    if (apActive_) {
      dnsServer_.stop();
      WiFi.softAPdisconnect(true);
      apActive_ = false;
    }
    WiFi.mode(WIFI_STA);
    WiFi.setAutoReconnect(true);
    WiFi.setSleep(false);
    wifiModemSleep_ = false;
    WiFi.setHostname(mdnsHost_.c_str());
    gState.update([](C6IslandState& s) { s.netMode = NET_CONNECTING; });

    connectOrder_.clear();
    for (int i = 0; i < (int)savedWifis_.size(); i++) connectOrder_.push_back(i);
    connectIdx_ = 0;
    tryNextWifi();
  }

  void tryNextWifi() {
    if (connectIdx_ >= connectOrder_.size()) {
      connecting_ = false;
      startPortal();
      return;
    }
    const auto& w = savedWifis_[connectOrder_[connectIdx_++]];
    Serial.printf("[WiFi] Connecting to '%s'...\n", w.ssid.c_str());
    gState.update([&w](C6IslandState& s) {
      strncpy(s.wifiSsid, w.ssid.c_str(), sizeof(s.wifiSsid) - 1);
    });
    WiFi.disconnect(false);
    WiFi.begin(w.ssid.c_str(), w.pass.c_str());
    connecting_ = true;
    connectStartMs_ = millis();
  }

  void onWifiConnected() {
    connecting_ = false;
    String ip = WiFi.localIP().toString();
    String ssid = WiFi.SSID();
    int8_t rssi = WiFi.RSSI();
    Serial.printf("[WiFi] Connected! SSID=%s IP=%s RSSI=%d\n", ssid.c_str(), ip.c_str(), rssi);
    startMdns();
    configTzTime("CST-8", "ntp.aliyun.com", "cn.pool.ntp.org", "pool.ntp.org");
    server_.begin();
    gState.update([&ip, &ssid, rssi](C6IslandState& s) {
      s.netMode = NET_WIFI_OK;
      s.showPortalOverlay = false;
      strncpy(s.wifiSsid, ssid.c_str(), sizeof(s.wifiSsid) - 1);
      strncpy(s.ipStr, ip.c_str(), sizeof(s.ipStr) - 1);
      s.rssi = rssi;
    });
  }

  void startPortal(bool forceRestart = false) {
    if (apActive_ && !forceRestart) {
      gState.update([](C6IslandState& s) {
        s.netMode = NET_PORTAL_AP;
        s.showPortalOverlay = true;
      });
      return;
    }
    connecting_ = false;
    if (mdnsStarted_) { MDNS.end(); mdnsStarted_ = false; }
    WiFi.disconnect(true);
    WiFi.mode(WIFI_AP_STA);
    WiFi.softAPConfig(IPAddress(192,168,4,1), IPAddress(192,168,4,1), IPAddress(255,255,255,0));
    WiFi.softAP(apSsid_.c_str());
    dnsServer_.setErrorReplyCode(DNSReplyCode::NoError);
    dnsServer_.start(53, "*", IPAddress(192,168,4,1));
    server_.begin();
    apActive_ = true;
    lastApRetryMs_ = millis();
    gState.update([this](C6IslandState& s) {
      s.netMode = NET_PORTAL_AP;
      s.showPortalOverlay = true;
      strncpy(s.wifiSsid, apSsid_.c_str(), sizeof(s.wifiSsid) - 1);
      strncpy(s.ipStr, "192.168.4.1", sizeof(s.ipStr) - 1);
    });
    Serial.printf("[Portal] AP '%s' @ 192.168.4.1 (PIN=%s)\n", apSsid_.c_str(), pairCode_.c_str());
  }

  static const char* pendingActionName(PendingMacAction act) {
    switch (act) {
      case MAC_ACT_SKIN:            return "skin";
      case MAC_ACT_POKE:            return "poke";
      case MAC_ACT_MARK_GREEN_READ: return "markAllGreenRead";
      case MAC_ACT_REFRESH:         return "refresh";
      case MAC_ACT_APPROVE_TASK:    return "approveTask";
      case MAC_ACT_DENY_TASK:       return "denyTask";
      case MAC_ACT_JUMP_TASK:       return "jumpTask";
      default:                      return "";
    }
  }

  void attachAndConsumeQueuedAction(JsonDocument& doc) {
    if (queuedAction_ == MAC_ACT_NONE) return;
    if ((millis() - queuedAtMs_) > kQueuedActionTtlMs) {
      queuedAction_ = MAC_ACT_NONE;
      return;
    }
    doc["pendingAction"] = pendingActionName(queuedAction_);
    doc["actionId"] = queuedActionId_;
    if (queuedAction_ == MAC_ACT_SKIN) {
      doc["pendingSkin"] = kSkins[queuedSkin_].id;
    }
    if (!queuedTaskKey_.isEmpty())   doc["taskKey"] = queuedTaskKey_;
    if (!queuedTaskApp_.isEmpty())   doc["taskApp"] = queuedTaskApp_;
    if (!queuedTaskTitle_.isEmpty()) doc["taskTitle"] = queuedTaskTitle_;
    queuedAction_ = MAC_ACT_NONE;
    queuedTaskKey_ = "";
    queuedTaskApp_ = "";
    queuedTaskTitle_ = "";
  }

  String buildUsbHelloJson() {
    C6IslandState s = gState.snapshot();
    JsonDocument doc;
    doc["usbHello"] = true;
    doc["deviceId"] = s.deviceId;
    doc["deviceName"] = s.deviceName;
    doc["pairCode"] = pairCode_;
    doc["board"] = "esp32-c6-amoled-2.16";
    doc["netMode"] = (s.netMode == NET_WIFI_OK) ? "wifi" : (s.netMode == NET_PORTAL_AP ? "portal" : "connecting");
    doc["ip"] = s.ipStr;
    doc["ssid"] = s.wifiSsid;
    doc["battery"] = s.batteryPct;
    doc["hasEverSynced"] = s.hasEverSynced;
    attachAndConsumeQueuedAction(doc);
    JsonArray arr = doc["savedWifis"].to<JsonArray>();
    for (const auto& w : savedWifis_) arr.add(w.ssid);
    String out;
    serializeJson(doc, out);
    return out;
  }

  void printWifiScanSerialJson() {
    int n = WiFi.scanNetworks(false, false, false, 200);
    struct NetItem { String ssid; int rssi; };
    std::vector<NetItem> list;
    for (int i = 0; i < n; i++) {
      String ss = WiFi.SSID(i);
      if (ss.isEmpty()) continue;
      int rs = WiFi.RSSI(i);
      bool dup = false;
      for (auto& it : list) {
        if (it.ssid == ss) {
          if (rs > it.rssi) it.rssi = rs;
          dup = true;
          break;
        }
      }
      if (!dup) list.push_back({ss, rs});
    }
    WiFi.scanDelete();
    std::sort(list.begin(), list.end(), [](const NetItem& a, const NetItem& b) { return a.rssi > b.rssi; });
    JsonDocument doc;
    JsonArray arr = doc["wifiScan"].to<JsonArray>();
    for (size_t i = 0; i < list.size() && i < 12; i++) {
      JsonObject o = arr.add<JsonObject>();
      o["ssid"] = list[i].ssid;
      o["rssi"] = list[i].rssi;
    }
    String out;
    serializeJson(doc, out);
    Serial.println(out);
  }

  bool checkOrClaimOwner(const JsonDocument& doc, bool fromSerial, bool& switchedOwner, String& claimedHost) {
    switchedOwner = false;
    const char* rawHost = doc["host"].is<const char*>()
                        ? doc["host"].as<const char*>()
                        : (doc["macName"].is<const char*>() ? doc["macName"].as<const char*>() : "");
    String incoming = rawHost ? String(rawHost) : String("");
    incoming.trim();
    if (incoming.length() > 31) incoming = incoming.substring(0, 31);
    claimedHost = incoming;

    if (incoming.isEmpty()) {
      return true; // Legacy client without host identifier
    }

    bool explicitTakeover = fromSerial || (doc["takeover"] | false);
    uint32_t now = millis();
    bool sameOwner = !activeOwner_.isEmpty() && activeOwner_.equalsIgnoreCase(incoming);
    bool ownerExpired = activeOwner_.isEmpty() || ((now - lastOwnerSyncMs_) > kOwnerLeaseTimeoutMs);

    if (sameOwner) {
      lastOwnerSyncMs_ = now;
      return true;
    }
    if (ownerExpired || explicitTakeover) {
      switchedOwner = !activeOwner_.isEmpty();
      activeOwner_ = incoming;
      lastOwnerSyncMs_ = now;
      if (switchedOwner) {
        hasRemoteSkin_ = false; // Immediately apply new owner's skin on takeover
        Serial.printf("[Owner] Switched active host -> %s (%s)\n",
                      activeOwner_.c_str(), fromSerial ? "USB" : (explicitTakeover ? "takeover" : "lease-expired"));
      }
      return true;
    }
    return false;
  }

  bool applyStateJson(const JsonDocument& doc, bool fromSerial = false) {
    const char* cmd = doc["cmd"] | "";
    if (fromSerial && strcmp(cmd, "usb_hello") == 0) {
      Serial.println(buildUsbHelloJson());
      return true;
    }
    if (fromSerial && strcmp(cmd, "wifi_scan") == 0) {
      printWifiScanSerialJson();
      return true;
    }
    if (strcmp(cmd, "wifi_add") == 0) {
      String s = doc["ssid"] | "";
      String p = doc["pass"] | "";
      if (s.length() > 0) {
        addWifi(s, p);
        pendingReconnect_ = true;
        Serial.printf("{\"ok\":true,\"wifi\":\"%s\"}\n", s.c_str());
      }
      return true;
    }
    if (strcmp(cmd, "status") == 0) {
      Serial.println(buildStatusJson());
      return true;
    }
    if (strcmp(cmd, "touch_diag") == 0) {
      gTouch.printDiag();
      return true;
    }
    if (strcmp(cmd, "perf") == 0) {
      printPerfJson((int)(doc["reset"] | 0) != 0);
      return true;
    }
    if (strcmp(cmd, "log") == 0) {
      gSerialVerbose = ((int)(doc["en"] | 0) != 0);
      Serial.printf("{\"serialVerbose\":%d}\n", gSerialVerbose ? 1 : 0);
      return true;
    }
    if (strcmp(cmd, "touch_ack") == 0) {
      gTouch.setAckEnabled((int)(doc["en"] | 1) != 0);
      return true;
    }
    if (strcmp(cmd, "voice") == 0) {
      gState.update([](C6IslandState& s) {
        s.screenAsleep = false;
        s.voiceTriggerRequested = true;
      });
      gLastActivityMs = millis();
      return true;
    }
    if (strcmp(cmd, "audio_beep") == 0) {
      if (audio_ && audio_->isReady()) {
        audio_->playStartChime();
        audio_->enterStandby();
      }
      Serial.println("{\"audioBeep\":true}");
      return true;
    }
    if (strcmp(cmd, "page") == 0) {
      int p = constrain((int)(doc["page"] | 0), 0, (int)PAGE_COUNT - 1);
      int b = doc["brightness"].is<int>() ? constrain(doc["brightness"].as<int>(), 20, 100) : -1;
      gState.update([p, b](C6IslandState& s) {
        s.showPortalOverlay = false;
        s.activePage = (PageId)p;
        if (b >= 20) {
          s.brightness = (uint8_t)b;
          s.configDirty = true;
          s.configDirtyMs = millis();
        }
      });
      return true;
    }

    bool switchedOwner = false;
    String claimedHost;
    if (!checkOrClaimOwner(doc, fromSerial, switchedOwner, claimedHost)) {
      return false;
    }

    bool skinChanged = false;
    SkinId incomingSkin = lastRemoteSkin_;
    if (doc["skin"].is<const char*>()) {
      incomingSkin = parseSkinId(doc["skin"].as<const char*>(), lastRemoteSkin_);
      if (!hasRemoteSkin_ || incomingSkin != lastRemoteSkin_) {
        skinChanged = true;
        hasRemoteSkin_ = true;
        lastRemoteSkin_ = incomingSkin;
      }
    }

    gState.update([&doc, skinChanged, incomingSkin, switchedOwner, &claimedHost](C6IslandState& s) {
      uint16_t prevRed = s.redCount;
      uint16_t prevGreen = s.greenCount;
      bool urgentWake = switchedOwner;
      if (switchedOwner && !claimedHost.isEmpty()) {
        String shortName = claimedHost;
        if (shortName.length() > 14) shortName = shortName.substring(0, 14);
        char toastBuf[64];
        snprintf(toastBuf, sizeof(toastBuf), "已切换至 %s", shortName.c_str());
        copyUtf8Safe(s.hudToast, sizeof(s.hudToast), toastBuf);
        s.hudToastUntilMs = millis() + 2200UL;
      }
      if (skinChanged) s.skin = incomingSkin;
      if (doc["mood"].is<const char*>()) s.mood = parseMoodId(doc["mood"].as<const char*>(), s.mood);
      if (doc["red"].is<int>())    s.redCount    = (uint16_t)max(0, doc["red"].as<int>());
      if (doc["yellow"].is<int>()) s.yellowCount = (uint16_t)max(0, doc["yellow"].as<int>());
      if (doc["green"].is<int>())  s.greenCount  = (uint16_t)max(0, doc["green"].as<int>());
      if (s.redCount > prevRed || s.greenCount > prevGreen) urgentWake = true;
      if (doc["app"].is<const char*>()) {
        copyUtf8Safe(s.activeApp, sizeof(s.activeApp), doc["app"].as<const char*>());
      }
      if (doc["host"].is<const char*>()) {
        const char* h = doc["host"].as<const char*>();
        if (h && h[0]) copyUtf8Safe(s.macName, sizeof(s.macName), h);
      }
      if (doc["poke"].is<uint32_t>() || doc["poke"].is<int>()) {
        uint32_t p = doc["poke"].as<uint32_t>();
        if (p != 0 && p != s.pokeNonce) {
          s.pokeNonce = p;
          s.pokeToastUntilMs = millis() + 2600UL;
          urgentWake = true;
        }
      }
      if (doc["ts"].is<int64_t>() || doc["ts"].is<double>()) {
        int64_t ts = (int64_t)doc["ts"].as<double>();
        if (ts > 1700000000LL) {
          s.macTimeOffsetSec = ts - (int64_t)(millis() / 1000UL);
          s.hasMacTime = true;
        }
      }
      if (doc["voiceHost"].is<const char*>()) {
        const char* vh = doc["voiceHost"].as<const char*>();
        if (vh && vh[0]) strncpy(s.voiceHost, vh, sizeof(s.voiceHost) - 1);
      }
      if (doc["voicePort"].is<int>()) {
        int vp = doc["voicePort"].as<int>();
        if (vp > 0 && vp < 65536) s.voicePort = (uint16_t)vp;
      }

      // Today Token Usage Breakdown
      if (doc["usage"].is<JsonObjectConst>()) {
        JsonObjectConst u = doc["usage"].as<JsonObjectConst>();
        s.todayTokens = (uint64_t)(u["total"] | (uint64_t)0);
        s.todayInTokens = (uint64_t)(u["in"] | (uint64_t)0);
        s.todayOutTokens = (uint64_t)(u["out"] | (uint64_t)0);
        s.todayCacheTokens = (uint64_t)(u["cache"] | (uint64_t)0);
        s.todayCostUSD = u["cost"] | 0.0f;
        s.dailyBudget = (uint64_t)(u["budget"] | (uint64_t)0);

        s.appCount = 0;
        if (u["apps"].is<JsonArrayConst>()) {
          for (JsonObjectConst a : u["apps"].as<JsonArrayConst>()) {
            if (s.appCount >= 4) break;
            UsageAppEntry& dst = s.apps[s.appCount++];
            copyUtf8Safe(dst.id, sizeof(dst.id), a["id"] | "");
            copyUtf8Safe(dst.label, sizeof(dst.label), a["label"] | "");
            dst.tokens = (uint64_t)(a["tokens"] | (uint64_t)0);
            dst.percent = (uint8_t)(a["pct"] | 0);
            dst.costUSD = a["cost"] | 0.0f;
          }
        }
      }

      // Top 3 Tasks (with uniqueKey, subtitle & red-light approval auto-modal trigger)
      if (doc["tasks"].is<JsonArrayConst>()) {
        s.taskCount = 0;
        int firstRedIdx = -1;
        for (JsonObjectConst t : doc["tasks"].as<JsonArrayConst>()) {
          if (s.taskCount >= 3) break;
          TaskEntry& dst = s.tasks[s.taskCount];
          copyUtf8Safe(dst.key, sizeof(dst.key), t["key"] | "");
          copyUtf8Safe(dst.app, sizeof(dst.app), t["app"] | "");
          copyUtf8Safe(dst.state, sizeof(dst.state), t["state"] | "yellow");
          copyUtf8Safe(dst.title, sizeof(dst.title), t["title"] | "");
          copyUtf8Safe(dst.subtitle, sizeof(dst.subtitle), t["subtitle"] | "");
          dst.ctxPercent = (uint8_t)(t["ctx"] | 0);
          dst.canApprove = (t["canApprove"] | (strcmp(dst.state, "red") == 0));
          if (firstRedIdx < 0 && strcmp(dst.state, "red") == 0) {
            firstRedIdx = (int)s.taskCount;
          }
          s.taskCount++;
        }
        if (firstRedIdx >= 0) {
          const char* rKey = s.tasks[firstRedIdx].key[0] ? s.tasks[firstRedIdx].key : s.tasks[firstRedIdx].title;
          bool alreadyDismissed = (rKey[0] && strcmp(s.dismissedApprovalKey, rKey) == 0);
          if (!alreadyDismissed && !s.showPortalOverlay && !s.dualBootModalOpen && s.voicePhase == VOICE_OFF) {
            s.approvalModalOpen = true;
            s.approvalTaskIndex = (uint8_t)firstRedIdx;
          }
        } else {
          s.approvalModalOpen = false;
          s.dismissedApprovalKey[0] = '\0';
        }
      }

      s.lastSyncMs = millis();
      s.hasEverSynced = true;
      if (urgentWake && s.screenAsleep) {
        s.screenAsleep = false;
        gLastActivityMs = millis();
      }
      // Dismiss Mac pairing overlay automatically the moment real Mac data arrives (USB or WiFi!)
      if (s.showPortalOverlay) {
        s.showPortalOverlay = false;
      }
    });

    if (fromSerial) {
      C6IslandState s = gState.snapshot();
      JsonDocument ack;
      ack["usbAck"] = true;
      ack["netMode"] = (s.netMode == NET_WIFI_OK) ? "wifi" : (s.netMode == NET_PORTAL_AP ? "portal" : "connecting");
      ack["ip"] = s.ipStr;
      attachAndConsumeQueuedAction(ack);
      String out;
      serializeJson(ack, out);
      Serial.println(out);
    }
    return true;
  }

  String buildStatusJson() {
    C6IslandState s = gState.snapshot();
    JsonDocument doc;
    doc["deviceId"] = s.deviceId;
    doc["deviceName"] = s.deviceName;
    doc["hostname"] = String(s.mdnsHost) + ".local";
    doc["board"] = "esp32-c6-amoled-2.16";
    doc["page"] = (int)s.activePage;
    doc["pairRequired"] = s.pairRequired;
    doc["skin"] = kSkins[s.skin].id;
    doc["mood"] = moodToString(s.mood);
    doc["red"] = s.redCount;
    doc["yellow"] = s.yellowCount;
    doc["green"] = s.greenCount;
    doc["todayTokens"] = s.todayTokens;
    doc["todayCostUSD"] = s.todayCostUSD;
    doc["voiceHost"] = s.voiceHost;
    doc["voicePort"] = s.voicePort;
    doc["brightness"] = s.brightness;
    doc["rotate180"] = s.rotate180;
    doc["battery"] = s.batteryPct;
    doc["batteryMv"] = s.batteryMv;
    doc["vbusMv"] = s.vbusMv;
    doc["batteryPresent"] = s.batteryPresent;
    doc["usbPowered"] = s.isUsbPowered;
    doc["charging"] = s.isCharging;
    doc["chargeDone"] = s.isChargeDone;
    doc["chargerStatus"] = s.chargerStatus;
    doc["wifiSleep"] = s.wifiModemSleep;
    doc["screenAsleep"] = s.screenAsleep;
    doc["freeHeap"] = (uint32_t)ESP.getFreeHeap();
    doc["largestBlock"] = (uint32_t)heap_caps_get_largest_free_block(MALLOC_CAP_8BIT);
    if (audio_) {
      const AudioPlayDiag& ad = audio_->lastDiag();
      JsonObject ao = doc["audioDiag"].to<JsonObject>();
      ao["ok"] = ad.ok;
      ao["ringCap"] = ad.ringCap;
      ao["prefilled"] = ad.prefilled;
      ao["expectedBytes"] = ad.expectedBytes;
      ao["rxBytes"] = ad.rxBytes;
      ao["underruns"] = ad.underruns;
      ao["maxWriteMs"] = ad.maxWriteMs;
      ao["durMs"] = ad.durMs;
    }
    doc["netMode"] = (s.netMode == NET_WIFI_OK) ? "wifi" : (s.netMode == NET_PORTAL_AP ? "portal" : "connecting");
    doc["ssid"] = s.wifiSsid;
    doc["ip"] = s.ipStr;
    doc["macName"] = s.macName;
    doc["activeOwner"] = activeOwner_;
    doc["taskCount"] = (int)s.taskCount;
    JsonArray arr = doc["savedWifis"].to<JsonArray>();
    for (const auto& w : savedWifis_) arr.add(w.ssid);
    String out;
    serializeJson(doc, out);
    return out;
  }

  void setupRoutes() {
    server_.on("/", HTTP_GET, [this]() { server_.send_P(200, "text/html; charset=utf-8", kC6PortalHtml); });
    server_.on("/api/status", HTTP_GET, [this]() { server_.send(200, "application/json", buildStatusJson()); });

    server_.on("/api/state", HTTP_POST, [this]() {
      String body = server_.arg("plain");
      JsonDocument doc;
      if (deserializeJson(doc, body)) {
        server_.send(400, "application/json", "{\"ok\":false}");
        return;
      }
      String pin = server_.header("X-AINotch-Pair");
      if (pin.isEmpty()) pin = server_.header("X-Pair-Code");
      if (pin.isEmpty() && doc["pair"].is<const char*>()) pin = doc["pair"].as<const char*>();
      if (pin.isEmpty() && doc["pairCode"].is<const char*>()) pin = doc["pairCode"].as<const char*>();
      if (!isPairOk(pin)) {
        server_.send(401, "application/json", "{\"ok\":false,\"error\":\"pair_code_mismatch\"}");
        return;
      }
      if (!applyStateJson(doc)) {
        JsonDocument resp;
        resp["ok"] = false;
        resp["standby"] = true;
        resp["owner"] = activeOwner_;
        String out;
        serializeJson(resp, out);
        server_.send(409, "application/json", out);
        return;
      }
      JsonDocument okResp;
      okResp["ok"] = true;
      okResp["owner"] = activeOwner_;
      attachAndConsumeQueuedAction(okResp);
      String okOut;
      serializeJson(okResp, okOut);
      server_.send(200, "application/json", okOut);
    });

    // Ultra-lightweight PIN + activeOwner authenticated reverse action poll (0ms overhead when idle)
    server_.on("/api/action", HTTP_GET, [this]() {
      String pin = server_.header("X-AINotch-Pair");
      if (pin.isEmpty()) pin = server_.header("X-Pair-Code");
      if (pin.isEmpty() && server_.hasArg("pair")) pin = server_.arg("pair");
      if (!isPairOk(pin)) {
        server_.send(401, "application/json", "{\"ok\":false,\"error\":\"pair_code_mismatch\"}");
        return;
      }
      String host = server_.header("X-Host");
      if (host.isEmpty() && server_.hasArg("host")) host = server_.arg("host");
      host.trim();
      if (!activeOwner_.isEmpty() && !host.isEmpty() && !activeOwner_.equalsIgnoreCase(host)) {
        JsonDocument resp;
        resp["ok"] = false;
        resp["standby"] = true;
        resp["owner"] = activeOwner_;
        String out;
        serializeJson(resp, out);
        server_.send(409, "application/json", out);
        return;
      }
      JsonDocument resp;
      resp["ok"] = true;
      resp["owner"] = activeOwner_;
      attachAndConsumeQueuedAction(resp);
      String out;
      serializeJson(resp, out);
      server_.send(200, "application/json", out);
    });

    server_.on("/api/device", HTTP_POST, [this]() {
      JsonDocument doc;
      if (deserializeJson(doc, server_.arg("plain"))) {
        server_.send(400, "application/json", "{\"ok\":false}");
        return;
      }
      String pin = server_.header("X-AINotch-Pair");
      if (pin.isEmpty() && doc["pair"].is<const char*>()) pin = doc["pair"].as<const char*>();
      if (!isPairOk(pin)) {
        server_.send(401, "application/json", "{\"ok\":false,\"error\":\"pair_code_mismatch\"}");
        return;
      }
      if (doc["deviceName"].is<const char*>()) {
        String dn = doc["deviceName"].as<const char*>();
        dn.trim();
        if (dn.length() > 0 && dn.length() <= 24) deviceName_ = dn;
      }
      if (doc["pairRequired"].is<bool>()) pairRequired_ = doc["pairRequired"].as<bool>();
      if (doc["regeneratePair"] | false) {
        char buf[8];
        snprintf(buf, sizeof(buf), "%04u", (unsigned)(1000 + (esp_random() % 9000)));
        pairCode_ = buf;
      }
      persistIdentity();
      JsonDocument resp;
      resp["ok"] = true;
      resp["pairCode"] = pairCode_;
      String out;
      serializeJson(resp, out);
      server_.send(200, "application/json", out);
    });

    server_.on("/api/wifi/scan", HTTP_GET, [this]() {
      int n = WiFi.scanNetworks(false, false, false, 200);
      JsonDocument doc;
      JsonArray arr = doc.to<JsonArray>();
      for (int i = 0; i < n && i < 15; i++) {
        JsonObject o = arr.add<JsonObject>();
        o["ssid"] = WiFi.SSID(i);
        o["rssi"] = WiFi.RSSI(i);
      }
      WiFi.scanDelete();
      String out;
      serializeJson(doc, out);
      server_.send(200, "application/json", out);
    });

    server_.on("/api/wifi/add", HTTP_POST, [this]() {
      JsonDocument doc;
      if (!deserializeJson(doc, server_.arg("plain"))) {
        addWifi(doc["ssid"] | "", doc["pass"] | "");
        pendingReconnect_ = true;
      }
      server_.send(200, "application/json", "{\"ok\":true}");
    });

    server_.on("/api/wifi/delete", HTTP_POST, [this]() {
      JsonDocument doc;
      if (!deserializeJson(doc, server_.arg("plain"))) delWifi(doc["ssid"] | "");
      server_.send(200, "application/json", "{\"ok\":true}");
    });

    const char* hdrKeys[] = {"X-AINotch-Pair", "X-Pair-Code", "X-Host"};
    server_.collectHeaders(hdrKeys, 3);
    server_.onNotFound([this]() {
      if (apActive_) server_.send_P(200, "text/html; charset=utf-8", kC6PortalHtml);
      else server_.send(404, "application/json", "{\"error\":\"not_found\"}");
    });
  }

  void pollSerialCmds() {
    while (Serial.available()) {
      char c = (char)Serial.read();
      if (c == '\r') continue;
      if (c == '\n') {
        serialLine_.trim();
        if (serialLine_.startsWith("{")) {
          JsonDocument doc;
          if (!deserializeJson(doc, serialLine_)) applyStateJson(doc, true);
        }
        serialLine_ = "";
      } else if (serialLine_.length() < 3072) {
        serialLine_ += c;
      }
    }
  }

  // Send reverse touch actions (skin switch / poke / markAllGreenRead) back to Mac AINotchIsland
  void sendActionToMac(const C6IslandState& st, PendingMacAction act, SkinId skin) {
    if (st.netMode != NET_WIFI_OK || st.voiceHost[0] == '\0' || st.voicePort == 0) return;
    WiFiClient client;
    client.setTimeout(1500);
    if (!client.connect(st.voiceHost, st.voicePort)) return;

    JsonDocument doc;
    if (act == MAC_ACT_SKIN) {
      doc["action"] = "skin";
      doc["skin"] = kSkins[skin].id;
    } else if (act == MAC_ACT_POKE) {
      doc["action"] = "poke";
    } else if (act == MAC_ACT_MARK_GREEN_READ) {
      doc["action"] = "markAllGreenRead";
    } else if (act == MAC_ACT_REFRESH) {
      doc["action"] = "refresh";
    }
    doc["pair"] = pairCode_;
    String body;
    serializeJson(doc, body);

    client.printf("POST /api/island/action HTTP/1.1\r\n"
                  "Host: %s:%u\r\n"
                  "Content-Type: application/json\r\n"
                  "X-AINotch-Pair: %s\r\n"
                  "Content-Length: %u\r\n"
                  "Connection: close\r\n\r\n%s",
                  st.voiceHost, (unsigned)st.voicePort, pairCode_.c_str(),
                  (unsigned)body.length(), body.c_str());
    delay(40);
    client.stop();
  }

  // Complete End-to-End Local Voice Q&A Session:
  // ES7210 16kHz PCM -> Mac HTTP /api/voice/ask -> JSON reply + page switch -> stream WAV to ES8311
  void runVoiceSession() {
    C6IslandState st = gState.snapshot();
    gLastActivityMs = millis();
    if (!audio_ || !audio_->isReady()) {
      setVoiceMsg(VOICE_ERROR, "音频硬件未就绪", "请检查音频初始化日志");
      return;
    }
    // Always run WiFi at full speed (WIFI_PS_NONE) during voice upload & WAV streaming
    if (wifiModemSleep_) {
      WiFi.setSleep(false);
      wifiModemSleep_ = false;
      gState.update([](C6IslandState& s) { s.wifiModemSleep = false; });
    }
    if (st.netMode != NET_WIFI_OK || st.voiceHost[0] == '\0') {
      // Offline / USB-only graceful fallback: explain how to enable WiFi voice via Mac menu bar in 1 click!
      char buf[220];
      if (st.hasEverSynced) {
        snprintf(buf, sizeof(buf), "USB 已同步今日 %llu Token（$%.2f）。语音问答需同局域网 WiFi，请在 Mac 菜单栏点「通过 USB 配网」。",
                 (unsigned long long)st.todayTokens, st.todayCostUSD);
      } else {
        snprintf(buf, sizeof(buf), "尚未连接 Mac 灵动岛。请用 USB 连接 Mac，或在菜单栏点「通过 USB 为方屏配网」（PIN %s）。", st.pairCode);
      }
      setVoiceMsg(VOICE_ERROR, st.hasEverSynced ? "需要 WiFi 启语音" : "未连接 Mac", buf);
      audio_->playTone(360.0f, 120, 0.12f, true);
      return;
    }

    // 1. Enter LISTENING & play chime (on-demand wake of ES8311 + ES7210)
    gState.update([](C6IslandState& s) {
      s.screenAsleep = false;
      s.voicePhase = VOICE_LISTENING;
      s.voicePhaseMs = millis();
      s.voiceLevel = 15;
      copyUtf8Safe(s.voiceHeard, sizeof(s.voiceHeard), "正在聆听，请直接提问...");
      copyUtf8Safe(s.voiceReply, sizeof(s.voiceReply), "例如：「我今天用了多少 Token？」");
      s.highlightApp0[0] = '\0';
      s.highlightApp1[0] = '\0';
    });
    audio_->playStartChime();

    // 2. Release sprite caches briefly so we have clean contiguous SRAM (~96KB = 3.0s @ 16kHz mono)
    gAssets.releaseSpriteCacheForVoice();
    size_t capBytes = 96000; // 3.0s 16kHz 16-bit mono
    uint8_t* pcmBuf = (uint8_t*)malloc(capBytes);
    if (!pcmBuf) {
      capBytes = 64000; // 2.0s fallback
      pcmBuf = (uint8_t*)malloc(capBytes);
    }
    if (!pcmBuf) {
      Serial.printf("[Voice] OOM allocating PCM buf! Free heap=%u\n", (unsigned)ESP.getFreeHeap());
      audio_->enterStandby();
      setVoiceMsg(VOICE_ERROR, "内存不足", "录音缓冲区申请失败，请稍后再试");
      return;
    }

    // 3. Record voice with auto-VAD stop OR instant IO10/tap manual stop
    gVoiceStopFlag = false;
    size_t recBytes = audio_->recordMono16k(
        pcmBuf, capBytes, 3000UL, onMicLevel,
        []() -> bool { return gVoiceStopFlag; });
    gVoiceStopFlag = false;
    audio_->playEndChime();

    if (recBytes < 3200) {
      free(pcmBuf);
      audio_->enterStandby();
      setVoiceMsg(VOICE_ERROR, "声音太短", "没有录到声音，靠近一点再问一次哦");
      return;
    }

    // 4. Upload raw 16kHz mono PCM to Mac LocalVoiceServer
    gState.update([](C6IslandState& s) {
      s.voicePhase = VOICE_THINKING;
      s.voicePhaseMs = millis();
      copyUtf8Safe(s.voiceHeard, sizeof(s.voiceHeard), "已发送至 Mac 语音引擎...");
      copyUtf8Safe(s.voiceReply, sizeof(s.voiceReply), "正在识别中文并查询今日 Token 明细...");
    });

    WiFiClient client;
    client.setNoDelay(true);
    client.setTimeout(9000);
    if (!client.connect(st.voiceHost, st.voicePort)) {
      free(pcmBuf);
      audio_->enterStandby();
      setVoiceMsg(VOICE_ERROR, "连接 Mac 失败", "无法访问 Mac 本地语音端口，请确认 Mac 灵动岛正在运行。");
      return;
    }

    client.printf("POST /api/voice/ask HTTP/1.1\r\n"
                  "Host: %s:%u\r\n"
                  "Content-Type: application/octet-stream\r\n"
                  "X-Audio-Format: pcm16k\r\n"
                  "X-AINotch-Pair: %s\r\n"
                  "Content-Length: %u\r\n"
                  "Connection: close\r\n\r\n",
                  st.voiceHost, (unsigned)st.voicePort, pairCode_.c_str(), (unsigned)recBytes);

    // Stream upload in 4KB chunks for fastest LAN upload (~35ms for 96KB!)
    size_t sent = 0;
    while (sent < recBytes && client.connected()) {
      size_t chunk = min<size_t>(4096, recBytes - sent);
      size_t w = client.write(pcmBuf + sent, chunk);
      if (w == 0) { vTaskDelay(pdMS_TO_TICKS(2)); continue; }
      sent += w;
    }
    free(pcmBuf); // Free 96KB IMMEDIATELY once uploaded!
    pcmBuf = nullptr;

    // 5. Read HTTP JSON response
    String respBody;
    int statusCode = readHttpResponseBody(client, respBody, 9500);
    client.stop();

    if (statusCode != 200 || respBody.isEmpty()) {
      Serial.printf("[Voice] Mac HTTP failed: status=%d\n", statusCode);
      audio_->enterStandby();
      setVoiceMsg(VOICE_ERROR, "识别超时", statusCode == 401 ? "配对码不匹配，请在 Mac 重新绑定。" : "Mac 语音服务无响应，请稍后重试。");
      return;
    }

    JsonDocument resp;
    if (deserializeJson(resp, respBody)) {
      audio_->enterStandby();
      setVoiceMsg(VOICE_ERROR, "解析失败", "返回数据格式异常");
      return;
    }

    const char* heard = resp["heard"] | "";
    const char* reply = resp["reply"] | "已完成查询";
    int targetPage = resp["targetPage"] | (int)st.activePage;
    const char* audioUrl = resp["audioUrl"] | "";
    String hl0 = "", hl1 = "";
    if (resp["highlightApps"].is<JsonArrayConst>()) {
      int idx = 0;
      for (const char* a : resp["highlightApps"].as<JsonArrayConst>()) {
        if (idx == 0 && a) hl0 = a;
        else if (idx == 1 && a) hl1 = a;
        idx++;
      }
    }

    gVoiceReplyRenderPending = true;
    gState.update([heard, reply, targetPage, &hl0, &hl1](C6IslandState& s) {
      s.voicePhase = VOICE_SPEAKING;
      s.voicePhaseMs = millis();
      copyUtf8Safe(s.voiceHeard, sizeof(s.voiceHeard), heard[0] ? heard : "语音提问");
      copyUtf8Safe(s.voiceReply, sizeof(s.voiceReply), reply);
      if (targetPage >= 0) {
        s.activePage = (targetPage == 0) ? PAGE_HOME : PAGE_TOKENS;
      }
      strncpy(s.highlightApp0, hl0.c_str(), sizeof(s.highlightApp0) - 1);
      strncpy(s.highlightApp1, hl1.c_str(), sizeof(s.highlightApp1) - 1);
    });

    // 6. Connect to Mac WAV endpoint while loopTask paints the full Chinese reply text on screen.
    //    Wait for that ONE full screen paint to complete BEFORE starting audio DMA so SPI Flash / QSPI
    //    is 100% idle during the entire voice playback!
    if (audioUrl[0] != '\0') {
      vTaskDelay(pdMS_TO_TICKS(20));
      WiFiClient audioCli;
      audioCli.setNoDelay(true);
      audioCli.setTimeout(9000);
      if (audioCli.connect(st.voiceHost, st.voicePort)) {
        audioCli.printf("GET %s HTTP/1.1\r\n"
                        "Host: %s:%u\r\n"
                        "Connection: close\r\n\r\n",
                        audioUrl, st.voiceHost, (unsigned)st.voicePort);
        int contentLen = 0;
        int code = readHttpHeaders(audioCli, contentLen, 8500);
        if (code == 200) {
          uint32_t waitUiStart = millis();
          while (gVoiceReplyRenderPending && (millis() - waitUiStart) < 550UL) {
            vTaskDelay(pdMS_TO_TICKS(10));
          }
          audio_->playMonoWavFromClient(audioCli, contentLen, onMicLevel);
        } else {
          audio_->enterStandby();
        }
        audioCli.stop();
      } else {
        audio_->enterStandby();
      }
    } else {
      audio_->enterStandby();
    }

    gLastActivityMs = millis();
    gState.update([](C6IslandState& s) {
      s.voicePhase = VOICE_DONE;
      s.voicePhaseMs = millis();
      s.voiceLevel = 0;
    });
  }

  void setVoiceMsg(VoicePhase phase, const char* heard, const char* reply) {
    gState.update([phase, heard, reply](C6IslandState& s) {
      s.voicePhase = phase;
      s.voicePhaseMs = millis();
      s.voiceLevel = 0;
      copyUtf8Safe(s.voiceHeard, sizeof(s.voiceHeard), heard);
      copyUtf8Safe(s.voiceReply, sizeof(s.voiceReply), reply);
    });
  }

  static int readHttpHeaders(WiFiClient& cli, int& contentLength, uint32_t timeoutMs) {
    contentLength = -1;
    int statusCode = 0;
    uint32_t start = millis();
    String line;
    bool firstLine = true;
    while ((millis() - start) < timeoutMs && (cli.connected() || cli.available())) {
      if (!cli.available()) { delay(2); continue; }
      line = cli.readStringUntil('\n');
      line.trim();
      if (firstLine) {
        firstLine = false;
        int sp1 = line.indexOf(' ');
        if (sp1 > 0) statusCode = line.substring(sp1 + 1).toInt();
      } else if (line.isEmpty()) {
        break;
      } else if (line.startsWith("Content-Length:") || line.startsWith("content-length:")) {
        contentLength = line.substring(15).toInt();
      }
    }
    return statusCode;
  }

  static int readHttpResponseBody(WiFiClient& cli, String& outBody, uint32_t timeoutMs) {
    int contentLen = -1;
    int code = readHttpHeaders(cli, contentLen, timeoutMs);
    if (code <= 0) return 0;
    uint32_t start = millis();
    outBody = "";
    while ((millis() - start) < 4000UL && (cli.connected() || cli.available())) {
      while (cli.available()) {
        outBody += (char)cli.read();
        if (contentLen >= 0 && (int)outBody.length() >= contentLen) return code;
      }
      if (!cli.connected()) break;
      delay(2);
    }
    return code;
  }
};

extern NetVoiceManagerC6 gNetVoice;
