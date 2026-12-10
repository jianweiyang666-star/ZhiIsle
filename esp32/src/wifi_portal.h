#pragma once
#include <Arduino.h>
#include <WiFi.h>
#include <WebServer.h>
#include <DNSServer.h>
#include <ESPmDNS.h>
#include <Preferences.h>
#include <ArduinoJson.h>
#include <time.h>
#include "config.h"
#include "state.h"

struct SavedWifi {
  String ssid;
  String pass;
};

static const char kWebIndexHtml[] PROGMEM = R"rawliteral(<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no">
<title>AI 灵动岛 · 控制台</title>
<style>
  :root{--bg:#0b0c10;--card:#151821;--border:#262b38;--text:#f3f5f8;--muted:#8d96a8;--accent:#4da3ff;--green:#35de8f;--amber:#fcc23d;--red:#ff5c61;}
  *{box-sizing:border-box;margin:0;padding:0}
  body{font-family:-apple-system,BlinkMacSystemFont,"PingFang SC","Helvetica Neue",sans-serif;background:var(--bg);color:var(--text);padding:16px;max-width:460px;margin:0 auto;line-height:1.5}
  h1{font-size:20px;font-weight:700;display:flex;align-items:center;gap:8px;margin-bottom:4px}
  .sub{font-size:12px;color:var(--muted);margin-bottom:14px}
  .card{background:var(--card);border:1px solid var(--border);border-radius:16px;padding:14px;margin-bottom:12px}
  .title{font-size:14px;font-weight:600;margin-bottom:10px;display:flex;justify-content:space-between;align-items:center}
  .pill{font-size:11px;padding:3px 9px;border-radius:999px;background:#1f2533;color:var(--muted)}
  .pill.ok{background:rgba(53,222,143,.16);color:var(--green)}
  .pill.ap{background:rgba(77,163,255,.16);color:var(--accent)}
  .row{display:flex;gap:8px;align-items:center;margin-bottom:8px}
  input,select{width:100%;padding:10px 12px;border-radius:10px;border:1px solid var(--border);background:#0f1219;color:var(--text);font-size:14px;outline:none}
  input:focus{border-color:var(--accent)}
  button{padding:10px 14px;border-radius:10px;border:none;background:var(--accent);color:#fff;font-weight:600;font-size:13px;cursor:pointer;white-space:nowrap}
  button.sec{background:#232938;color:var(--text)}
  button.del{background:rgba(255,92,97,.18);color:var(--red);padding:6px 10px;font-size:12px}
  button:active{opacity:.8}
  .grid{display:grid;grid-template-columns:repeat(3,1fr);gap:8px}
  .grid4{display:grid;grid-template-columns:repeat(4,1fr);gap:6px}
  .chip{padding:9px 6px;border-radius:10px;background:#1d2230;border:1px solid transparent;color:var(--text);font-size:12px;text-align:center;cursor:pointer}
  .chip.active{border-color:var(--accent);background:rgba(77,163,255,.18);font-weight:600}
  .list-item{display:flex;justify-content:space-between;align-items:center;padding:8px 10px;background:#0f1219;border-radius:10px;margin-bottom:6px;font-size:13px}
  .scan-list{max-height:170px;overflow-y:auto;margin-bottom:10px}
  .scan-item{display:flex;justify-content:space-between;padding:8px 10px;border-radius:8px;cursor:pointer;font-size:13px;border-bottom:1px solid #1a1f2c}
  .scan-item:hover{background:#1c2231}
  .toast{position:fixed;bottom:20px;left:50%;transform:translateX(-50%);background:#232938;border:1px solid var(--border);padding:9px 16px;border-radius:999px;font-size:13px;display:none;z-index:99}
  input[type=range]{padding:0;height:6px;accent-color:var(--accent)}
</style>
</head>
<body>
  <h1>🏝️ AI 桌面状态屏</h1>
  <div class="sub" id="statusLine">正在加载设备状态...</div>

  <div class="card">
    <div class="title">
      <span>设备认主 & 换绑（防同网串台）</span>
      <span class="pill" id="pairBadge">--</span>
    </div>
    <div style="font-size:13px;color:var(--muted);margin-bottom:10px" id="pairDesc">
      设备编号：<b style="color:var(--text)" id="devNameVal">--</b> · 仅认主电脑可同步状态
    </div>
    <div id="newCodeBox" style="display:none;background:#0f1219;border:1px solid var(--accent);border-radius:10px;padding:10px 12px;margin-bottom:10px;font-size:13px">
      新配对码：<b id="newCodeVal" style="font-size:20px;letter-spacing:4px;color:var(--accent)">----</b>
      <div style="font-size:11px;color:var(--muted);margin-top:4px">原电脑已自动解绑，请在新电脑菜单栏输入此 4 位配对码。</div>
    </div>
    <div class="row">
      <button class="sec" style="flex:1" onclick="revealPair()">👁️ 屏幕显示配对码</button>
      <button class="del" style="flex:1;padding:10px 12px;font-size:13px" onclick="resetPair()">🔄 重置配对码（换人用）</button>
    </div>
  </div>

  <div class="card">
    <div class="title">
      <span>WiFi 多网络配网（最多记住 5 个）</span>
      <span class="pill" id="netBadge">--</span>
    </div>
    <div class="row">
      <button class="sec" style="width:100%" onclick="scanWifi()">🔍 扫描附近 2.4GHz WiFi</button>
    </div>
    <div class="scan-list" id="scanList"></div>
    <div class="row"><input id="ssid" placeholder="输入或点击上方 WiFi 名称（仅支持 2.4GHz）"></div>
    <div class="row"><input id="pass" type="password" placeholder="WiFi 密码（无密码留空）"></div>
    <div class="row">
      <button style="width:100%" onclick="saveWifi()">保存并连接 WiFi</button>
    </div>
    <div style="font-size:12px;color:var(--muted);margin:10px 0 6px">已记忆 WiFi（换地方自动择优切换）：</div>
    <div id="savedList"></div>
  </div>

  <div class="card">
    <div class="title">
      <span>右上角小角色 & 三态试看</span>
      <button class="sec" style="padding:5px 10px;font-size:12px" onclick="exitPreview()">恢复实时</button>
    </div>
    <div class="grid" id="skinGrid"></div>
    <div style="height:8px"></div>
    <div class="grid4" id="moodGrid"></div>
  </div>

  <div class="card">
    <div class="title"><span>屏幕与外壳适配</span></div>
    <div class="row" style="justify-content:space-between;font-size:13px">
      <span>屏幕亮度：<b id="briVal">96%</b></span>
      <button class="sec" id="rotBtn" onclick="toggleRot()">竖屏方向：正向</button>
    </div>
    <input type="range" id="briSlider" min="25" max="255" value="245" oninput="onBriInput(this.value)" onchange="saveDisplay()">
    <div style="font-size:11px;color:var(--muted);margin-top:8px">
      专属局域网地址：<b id="hostHint">http://ainotch.local</b>（Mac 菜单栏自动识别编号，三击机身 BOOT 键也可随时重置配对码）
    </div>
  </div>

  <div class="toast" id="toast"></div>
<script>
const SKINS=[
  {id:'minimalCat',name:'多多'},
  {id:'pixelPet',name:'银龙娘'},
  {id:'mochiGhost',name:'星狐娘'},
  {id:'appleAura',name:'焦糖妹'},
  {id:'deepseekWhale',name:'鲸鱼娘'},
  {id:'silverCoffee',name:'银咖君'}
];
const MOODS=[
  {id:'attention',name:'停冲'},
  {id:'working',name:'冲泡'},
  {id:'done',name:'满杯'},
  {id:'idle',name:'静置'}
];
let curState={skin:'minimalCat',mood:'idle',brightness:245,rotate180:false,deviceName:'AI-0000',hostname:'ainotch.local',paired:false};
let scanPollTimer=null;
let scanPollTries=0;

function toast(msg){
  const t=document.getElementById('toast');
  t.textContent=msg;t.style.display='block';
  clearTimeout(window._tt);
  window._tt=setTimeout(()=>t.style.display='none',2600);
}

function renderPickers(){
  document.getElementById('skinGrid').innerHTML=SKINS.map(s=>
    `<div class="chip ${curState.skin===s.id?'active':''}" onclick="selectCornerSkin('${s.id}')">${s.name}</div>`
  ).join('');
  document.getElementById('moodGrid').innerHTML=MOODS.map(m=>
    `<div class="chip ${curState.mood===m.id?'active':''}" onclick="setPreview('${m.id}')">${m.name}</div>`
  ).join('');
  document.getElementById('briSlider').value=curState.brightness;
  document.getElementById('briVal').textContent=Math.round(curState.brightness*100/255)+'%';
  document.getElementById('rotBtn').textContent='竖屏方向：'+(curState.rotate180?'翻转180°':'正向');
  document.getElementById('devNameVal').textContent=curState.deviceName||'--';
  document.getElementById('hostHint').textContent='http://'+(curState.hostname||'ainotch.local');
  const pb=document.getElementById('pairBadge');
  if(curState.paired){pb.className='pill ok';pb.textContent='已认主';}
  else{pb.className='pill ap';pb.textContent='待配对';}
}

async function loadStatus(){
  try{
    const r=await fetch('/api/status',{cache:'no-store'});
    const d=await r.json();
    curState.skin=d.skin||'minimalCat';
    curState.mood=d.mood;
    curState.brightness=d.brightness; curState.rotate180=d.rotate180;
    curState.deviceName=d.deviceName||d.device;
    curState.hostname=d.hostname||'ainotch.local';
    curState.paired=!!d.paired;
    const badge=document.getElementById('netBadge');
    if(d.netMode==='wifi'){
      badge.className='pill ok'; badge.textContent='WiFi 已连接';
      document.getElementById('statusLine').textContent=`${curState.deviceName} · ${d.ssid} · ${d.ip} (${d.rssi} dBm)`;
    }else if(d.netMode==='portal'){
      badge.className='pill ap'; badge.textContent='热点配网中';
      document.getElementById('statusLine').textContent=`${curState.deviceName} · 热点 AINotch-Setup · 请选择下方 WiFi`;
    }else{
      badge.className='pill'; badge.textContent='连接中...';
      document.getElementById('statusLine').textContent=`${curState.deviceName} · 正在连接已保存的 WiFi...`;
    }
    const sl=document.getElementById('savedList');
    sl.textContent='';
    if(!d.savedWifis||d.savedWifis.length===0){
      const empty=document.createElement('div');
      empty.style.cssText='font-size:12px;color:var(--muted)';
      empty.textContent='暂无已保存 WiFi';
      sl.appendChild(empty);
    }else{
      d.savedWifis.forEach(w=>{
        const row=document.createElement('div');
        row.className='list-item';
        const span=document.createElement('span');
        span.textContent='📶 '+w;
        const btn=document.createElement('button');
        btn.className='del';
        btn.textContent='删除';
        btn.addEventListener('click',()=>delWifi(w));
        row.appendChild(span);
        row.appendChild(btn);
        sl.appendChild(row);
      });
    }
    renderPickers();
  }catch(e){}
}

function renderScanList(list,note){
  const box=document.getElementById('scanList');
  box.textContent='';
  if(note){
    const info=document.createElement('div');
    info.style.cssText='font-size:12px;color:var(--muted);padding:6px';
    info.textContent=note;
    box.appendChild(info);
  }
  if(!list||!list.length){
    if(!note){
      const empty=document.createElement('div');
      empty.style.cssText='font-size:12px;color:var(--muted);padding:6px';
      empty.textContent='未扫到 2.4GHz 网络，可重试或下方直接手填名称';
      box.appendChild(empty);
    }
    return;
  }
  list.forEach(n=>{
    const item=document.createElement('div');
    item.className='scan-item';
    item.addEventListener('click',()=>pickSsid(n.ssid));
    const name=document.createElement('span');
    name.textContent=n.ssid;
    const meta=document.createElement('span');
    meta.style.color='var(--muted)';
    meta.textContent=`${n.rssi} dBm ${n.open?'开放':'🔒'}`;
    item.appendChild(name);
    item.appendChild(meta);
    box.appendChild(item);
  });
}

async function fetchScanJson(fresh){
  const url=fresh?'/api/wifi/scan?fresh=1':'/api/wifi/scan';
  const r=await fetch(url,{cache:'no-store'});
  const data=await r.json();
  if(Array.isArray(data)) return {scanning:false,error:'',networks:data};
  return {scanning:!!data.scanning,error:data.error||'',networks:Array.isArray(data.networks)?data.networks:[]};
}

async function loadCachedScan(){
  try{
    const res=await fetchScanJson(false);
    if(res.networks.length) renderScanList(res.networks);
  }catch(e){}
}

function scheduleScanPoll(){
  clearTimeout(scanPollTimer);
  scanPollTimer=setTimeout(async()=>{
    scanPollTries++;
    try{
      const res=await fetchScanJson(false);
      if(res.scanning&&scanPollTries<10){
        renderScanList(res.networks,'正在扫描周围 2.4GHz WiFi...');
        scheduleScanPoll();
        return;
      }
      if(res.error&&!res.networks.length){
        renderScanList([],'扫描未完成（可重试或下方直接手填 2.4GHz WiFi 名称）');
        return;
      }
      renderScanList(res.networks);
    }catch(e){
      if(scanPollTries<10){
        scheduleScanPoll();
      }else{
        renderScanList([],'扫描连接中断（请用手机浏览器打开 http://192.168.4.1 或下方手填）');
      }
    }
  },1200);
}

async function scanWifi(){
  clearTimeout(scanPollTimer);
  scanPollTries=0;
  renderScanList([],'正在扫描周围 2.4GHz WiFi...');
  try{
    const res=await fetchScanJson(true);
    if(res.scanning){
      if(res.networks.length) renderScanList(res.networks,'正在刷新附近 2.4GHz WiFi...');
      scheduleScanPoll();
    }else if(res.error&&!res.networks.length){
      renderScanList([],'扫描失败（请重试或下方直接手填 WiFi 名称）');
    }else{
      renderScanList(res.networks);
    }
  }catch(e){
    scheduleScanPoll();
  }
}

function pickSsid(s){
  document.getElementById('ssid').value=s;
  document.getElementById('pass').focus();
}

async function saveWifi(){
  const ssid=document.getElementById('ssid').value.trim();
  const pass=document.getElementById('pass').value;
  if(!ssid){toast('请先填写或选择 WiFi 名称');return;}
  toast('已保存，正在连接 '+ssid+' ...');
  try{
    await fetch('/api/wifi/add',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({ssid,pass})});
    setTimeout(loadStatus,2500);
  }catch(e){}
}

async function delWifi(ssid){
  await fetch('/api/wifi/delete',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({ssid})});
  toast('已删除 '+ssid);
  loadStatus();
}

async function revealPair(){
  await fetch('/api/pair/reveal',{method:'POST'});
  toast('配对码已在小电视屏幕上显示 15 秒');
}

async function resetPair(){
  if(!confirm('确定要重置配对码吗？原电脑会立刻断开，屏幕将显示新的 4 位配对码。')) return;
  try{
    const r=await fetch('/api/pair/reset',{method:'POST'});
    const d=await r.json();
    if(d.ok&&d.pairCode){
      document.getElementById('newCodeVal').textContent=d.pairCode;
      document.getElementById('newCodeBox').style.display='block';
      toast('已重置配对码：'+d.pairCode);
      loadStatus();
    }
  }catch(e){toast('重置失败，请重试');}
}

async function selectCornerSkin(skin){
  curState.skin=skin; renderPickers();
  await fetch('/api/config',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({skin})});
  toast('已切换右上角小角色');
}

async function setPreview(mood){
  curState.mood=mood; renderPickers();
  await fetch('/api/preview',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({mood})});
}

async function exitPreview(){
  await fetch('/api/preview',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({active:false})});
  toast('已恢复实时状态');
  loadStatus();
}

function onBriInput(v){
  curState.brightness=parseInt(v,10);
  document.getElementById('briVal').textContent=Math.round(curState.brightness*100/255)+'%';
}

function toggleRot(){
  curState.rotate180=!curState.rotate180;
  renderPickers();
  saveDisplay();
}

async function saveDisplay(){
  await fetch('/api/config',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({brightness:curState.brightness,rotate180:curState.rotate180})});
  toast('显示设置已保存');
}

loadStatus();
loadCachedScan();
</script>
</body>
</html>)rawliteral";

class WifiPortalManager {
public:
  void begin() {
    initDeviceIdentity();
    loadConfigFromNvs();
    setupHttpRoutes();
    // Kick off initial connection attempt
    if (savedWifis_.empty()) {
      startCaptivePortal();
    } else {
      startStationConnect();
    }
  }

  void loop() {
    if (apActive_) {
      dnsServer_.processNextRequest();
    }
    server_.handleClient();
    pollSerialBridge();

    IslandState snap = gState.snapshot();
    if (snap.forcePortalRequested) {
      gState.update([](IslandState& s) {
        s.forcePortalRequested = false;
        s.hidePortalOverlay = false;
      });
      manualPortalMode_ = true;
      startCaptivePortal();
      return;
    }

    if (snap.resetPairRequested) {
      gState.update([](IslandState& s) { s.resetPairRequested = false; });
      resetPairCode();
    }

    if (snap.configDirty) {
      saveDisplayPrefs(snap.brightness, snap.rotate180, snap.skin);
      gState.update([](IslandState& s) { s.configDirty = false; });
    }

    uint32_t now = millis();
    if (pendingReconnect_ && ((int32_t)(now - reconnectAtMs_) >= 0)) {
      pendingReconnect_ = false;
      manualPortalMode_ = false;
      startStationConnect();
      return;
    }

    // Start deferred async scan AFTER the HTTP response has flushed to the phone
    if (pendingAsyncScan_ && ((int32_t)(now - pendingScanAtMs_) >= 0)) {
      pendingAsyncScan_ = false;
      startAsyncScanNow();
    }

    // Harvest completed async WiFi scan without blocking WebServer / SoftAP
    if (scanInProgress_) {
      int scanRes = WiFi.scanComplete();
      if (scanRes >= 0) {
        cachedScanJson_ = buildScanJsonFromResults(scanRes);
        scanInProgress_ = false;
        lastScanError_ = "";
        Serial.printf("[WiFi] Async scan finished: %d AP(s) found.\n", scanRes);
      } else if (scanRes == WIFI_SCAN_FAILED) {
        scanInProgress_ = false;
        lastScanError_ = "scan_failed";
        WiFi.scanDelete();
        Serial.println("[WiFi] Async scan failed (WIFI_SCAN_FAILED).");
      } else if ((now - scanStartMs_) > 10000UL) {
        scanInProgress_ = false;
        lastScanError_ = "scan_timeout";
        WiFi.scanDelete();
        Serial.println("[WiFi] Async scan timed out.");
      }
    }

    if (connecting_) {
      wl_status_t st = WiFi.status();
      if (st == WL_CONNECTED) {
        onWifiConnected();
      } else if (now - connectStartMs_ > 12000UL) {
        Serial.println("[WiFi] Connect timed out, trying next saved network...");
        tryNextSavedWifi();
      }
    } else if (!apActive_) {
      // Connected mode: monitor health every 5s
      if (now - lastHealthCheckMs_ > 5000UL) {
        lastHealthCheckMs_ = now;
        if (WiFi.status() == WL_CONNECTED) {
          int8_t rssi = WiFi.RSSI();
          gState.update([rssi](IslandState& s) { s.rssi = rssi; });
        } else {
          Serial.println("[WiFi] Connection lost! Reconnecting...");
          gState.update([](IslandState& s) { s.netMode = NET_CONNECTING; });
          startStationConnect();
        }
      }
    } else {
      // In automatic fallback AP mode (not manually opened), retry saved WiFis every 3 min
      // only when no phone is connected and no scan is in progress.
      if (!manualPortalMode_ && !savedWifis_.empty() &&
          WiFi.softAPgetStationNum() == 0 && !scanInProgress_ && !pendingAsyncScan_ &&
          (now - lastApRetryMs_ > 180000UL)) {
        lastApRetryMs_ = now;
        Serial.println("[WiFi] Auto-retrying saved WiFis while AP is idle...");
        startStationConnect();
      }
    }
  }

  void saveDisplayPrefs(uint8_t brightness, bool rot180, SkinId skin) {
    prefs_.begin("ainotch", false);
    prefs_.putUChar("bri", brightness);
    prefs_.putBool("rot180", rot180);
    prefs_.putUChar("skin", (uint8_t)skin);
    prefs_.end();
  }

private:
  WebServer server_{80};
  DNSServer dnsServer_;
  Preferences prefs_;

  std::vector<SavedWifi> savedWifis_;
  std::vector<int> connectOrder_;
  size_t connectIdx_ = 0;

  bool apActive_ = false;
  bool manualPortalMode_ = false;
  bool connecting_ = false;
  bool pendingReconnect_ = false;
  uint32_t reconnectAtMs_ = 0;
  bool mdnsStarted_ = false;
  bool pendingAsyncScan_ = false;
  uint32_t pendingScanAtMs_ = 0;
  bool scanInProgress_ = false;
  uint32_t scanStartMs_ = 0;
  uint32_t lastScanCacheMs_ = 0;
  String cachedScanJson_ = "[]";
  String lastScanError_ = "";
  uint32_t connectStartMs_ = 0;
  uint32_t lastHealthCheckMs_ = 0;
  uint32_t lastApRetryMs_ = 0;
  String serialLine_;

  String buildScanJsonFromResults(int n) {
    JsonDocument doc;
    JsonArray arr = doc.to<JsonArray>();
    struct NetInfo { String ssid; int rssi; bool open; };
    std::vector<NetInfo> nets;
    for (int i = 0; i < n; i++) {
      String s = WiFi.SSID(i);
      if (s.isEmpty()) continue;
      int r = WiFi.RSSI(i);
      bool open = (WiFi.encryptionType(i) == WIFI_AUTH_OPEN);
      bool merged = false;
      for (auto& existing : nets) {
        if (existing.ssid == s) {
          if (r > existing.rssi) existing.rssi = r;
          merged = true;
          break;
        }
      }
      if (!merged) nets.push_back({s, r, open});
    }
    WiFi.scanDelete();
    std::sort(nets.begin(), nets.end(), [](const NetInfo& a, const NetInfo& b) {
      return a.rssi > b.rssi;
    });
    for (size_t i = 0; i < min<size_t>(nets.size(), 15); i++) {
      JsonObject o = arr.add<JsonObject>();
      o["ssid"] = nets[i].ssid;
      o["rssi"] = nets[i].rssi;
      o["open"] = nets[i].open;
    }
    String out;
    serializeJson(doc, out);
    lastScanCacheMs_ = millis();
    return out;
  }

  String buildScanStatusResponse() {
    String out;
    out.reserve(cachedScanJson_.length() + 64);
    out += "{\"scanning\":";
    out += (scanInProgress_ || pendingAsyncScan_) ? "true" : "false";
    if (!lastScanError_.isEmpty()) {
      out += ",\"error\":\"";
      out += lastScanError_;
      out += "\"";
    }
    out += ",\"networks\":";
    out += cachedScanJson_;
    out += "}";
    return out;
  }

  void startAsyncScanNow() {
    if (scanInProgress_) return;
    WiFi.scanDelete();
    if (apActive_) {
      // Ensure STA interface is enabled alongside SoftAP without tearing down AP
      wifi_mode_t curMode = WiFi.getMode();
      if (curMode != WIFI_STA && curMode != WIFI_AP_STA) {
        WiFi.mode(WIFI_AP_STA);
        delay(50);
      }
      WiFi.disconnect(false);
    }
    // 100ms/channel async active scan keeps SoftAP responsive to phones
    int st = WiFi.scanNetworks(true, false, false, 100);
    if (st == WIFI_SCAN_RUNNING) {
      scanInProgress_ = true;
      scanStartMs_ = millis();
      lastScanError_ = "";
      Serial.println("[WiFi] Async scan started.");
    } else if (st >= 0) {
      cachedScanJson_ = buildScanJsonFromResults(st);
      scanInProgress_ = false;
      lastScanError_ = "";
      Serial.printf("[WiFi] Scan returned %d AP(s) immediately.\n", st);
    } else {
      scanInProgress_ = false;
      lastScanError_ = "scan_failed";
      Serial.printf("[WiFi] Async scan failed to start (code=%d).\n", st);
    }
  }

  void initDeviceIdentity() {
    uint64_t mac = ESP.getEfuseMac();
    uint8_t b4 = (uint8_t)((mac >> 32) & 0xFF);
    uint8_t b5 = (uint8_t)((mac >> 40) & 0xFF);
    char idUp[8], idLo[8], devName[20], host[28];
    snprintf(idUp, sizeof(idUp), "%02X%02X", b4, b5);
    snprintf(idLo, sizeof(idLo), "%02x%02x", b4, b5);
    snprintf(devName, sizeof(devName), "AI-%s", idUp);
    snprintf(host, sizeof(host), "%s-%s", MDNS_HOSTNAME, idLo);
    gState.update([&idUp, &devName, &host](IslandState& s) {
      strncpy(s.deviceId, idUp, sizeof(s.deviceId) - 1);
      s.deviceId[sizeof(s.deviceId) - 1] = '\0';
      strncpy(s.deviceName, devName, sizeof(s.deviceName) - 1);
      s.deviceName[sizeof(s.deviceName) - 1] = '\0';
      strncpy(s.mdnsHost, host, sizeof(s.mdnsHost) - 1);
      s.mdnsHost[sizeof(s.mdnsHost) - 1] = '\0';
    });
    Serial.printf("[Identity] Device=%s Hostname=%s.local\n", devName, host);
  }

  String generateFourDigitCode(const char* avoid = nullptr) {
    char buf[8];
    for (int attempt = 0; attempt < 8; attempt++) {
      uint32_t v = 1000U + (esp_random() % 9000U);
      snprintf(buf, sizeof(buf), "%04u", (unsigned)v);
      if (!avoid || strcmp(buf, avoid) != 0) break;
    }
    return String(buf);
  }

  String resetPairCode() {
    IslandState cur = gState.snapshot();
    String next = generateFourDigitCode(cur.pairCode);
    prefs_.begin("ainotch", false);
    prefs_.putString("pair_code", next);
    prefs_.putBool("pair_bound", false);
    prefs_.end();

    gState.update([&next](IslandState& s) {
      strncpy(s.pairCode, next.c_str(), sizeof(s.pairCode) - 1);
      s.pairCode[sizeof(s.pairCode) - 1] = '\0';
      s.paired = false;
      s.linkSource = LINK_NONE;
      s.lastSyncMs = 0;
      s.mood = MOOD_IDLE;
      s.redCount = 0;
      s.yellowCount = 0;
      s.greenCount = 0;
      s.activeApp[0] = '\0';
      s.redApps[0] = '\0';
      s.yellowApps[0] = '\0';
      s.greenApps[0] = '\0';
      s.usageTotalTokens = 0;
      s.usageCostCents = 0;
      s.usageDailyBudget = 0;
      s.codex5hPct = -1;
      s.usageAppCount = 0;
      s.localPreviewActive = false;
      s.showPairCodeUntilMs = millis() + 60000UL;
    });
    if (mdnsStarted_) {
      MDNS.addServiceTxt("ainotch", "tcp", "paired", "0");
    }
    Serial.printf("[Pair] Reset! New 4-digit pair code: %s\n", next.c_str());
    return next;
  }

  void markPairedInNvs() {
    prefs_.begin("ainotch", false);
    prefs_.putBool("pair_bound", true);
    prefs_.end();
    if (mdnsStarted_) {
      MDNS.addServiceTxt("ainotch", "tcp", "paired", "1");
    }
  }

  void loadConfigFromNvs() {
    prefs_.begin("ainotch", false);
    uint8_t bri = prefs_.getUChar("bri", 245);
    bool rot180 = prefs_.getBool("rot180", false);
    uint8_t skin = prefs_.getUChar("skin", (uint8_t)SKIN_SILVER_COFFEE);
    if (skin >= SKIN_COUNT) skin = SKIN_SILVER_COFFEE;

    String code = prefs_.getString("pair_code", "");
    bool bound = prefs_.getBool("pair_bound", false);
    if (code.length() != 4) {
      code = generateFourDigitCode();
      bound = false;
      prefs_.putString("pair_code", code);
      prefs_.putBool("pair_bound", false);
    }

    gState.update([bri, rot180, skin, &code, bound](IslandState& s) {
      s.brightness = max<uint8_t>(25, bri);
      s.rotate180 = rot180;
      s.skin = (SkinId)skin;
      strncpy(s.pairCode, code.c_str(), sizeof(s.pairCode) - 1);
      s.pairCode[sizeof(s.pairCode) - 1] = '\0';
      s.paired = bound;
    });

    savedWifis_.clear();
    uint8_t count = prefs_.getUChar("w_cnt", 0);
    if (count > MAX_SAVED_WIFIS) count = MAX_SAVED_WIFIS;
    for (uint8_t i = 0; i < count; i++) {
      char ks[12], kp[12];
      snprintf(ks, sizeof(ks), "w_s%u", i);
      snprintf(kp, sizeof(kp), "w_p%u", i);
      String s = prefs_.getString(ks, "");
      String p = prefs_.getString(kp, "");
      if (s.length() > 0) {
        savedWifis_.push_back({s, p});
      }
    }
    prefs_.end();
    Serial.printf("[WiFi] Loaded %u saved WiFi(s). PairCode=%s Paired=%s\n",
                  (unsigned)savedWifis_.size(), code.c_str(), bound ? "yes" : "no");
  }

  void persistWifisToNvs() {
    prefs_.begin("ainotch", false);
    uint8_t count = min<size_t>(savedWifis_.size(), MAX_SAVED_WIFIS);
    prefs_.putUChar("w_cnt", count);
    for (uint8_t i = 0; i < count; i++) {
      char ks[12], kp[12];
      snprintf(ks, sizeof(ks), "w_s%u", i);
      snprintf(kp, sizeof(kp), "w_p%u", i);
      prefs_.putString(ks, savedWifis_[i].ssid);
      prefs_.putString(kp, savedWifis_[i].pass);
    }
    prefs_.end();
  }

  void addOrUpdateWifi(const String& ssid, const String& pass) {
    if (ssid.isEmpty()) return;
    // Remove duplicate if already present, then insert at front (highest priority)
    for (auto it = savedWifis_.begin(); it != savedWifis_.end(); ++it) {
      if (it->ssid == ssid) {
        savedWifis_.erase(it);
        break;
      }
    }
    savedWifis_.insert(savedWifis_.begin(), {ssid, pass});
    if (savedWifis_.size() > MAX_SAVED_WIFIS) {
      savedWifis_.resize(MAX_SAVED_WIFIS);
    }
    persistWifisToNvs();
  }

  void deleteWifi(const String& ssid) {
    for (auto it = savedWifis_.begin(); it != savedWifis_.end(); ++it) {
      if (it->ssid == ssid) {
        savedWifis_.erase(it);
        break;
      }
    }
    persistWifisToNvs();
  }

  void startStationConnect() {
    if (savedWifis_.empty()) {
      startCaptivePortal();
      return;
    }

    if (apActive_) {
      dnsServer_.stop();
      WiFi.softAPdisconnect(true);
      apActive_ = false;
    }
    pendingAsyncScan_ = false;
    scanInProgress_ = false;
    WiFi.scanDelete();

    IslandState snapId = gState.snapshot();
    WiFi.mode(WIFI_STA);
    WiFi.setAutoReconnect(true);
    WiFi.setSleep(false); // Keep low latency for instant Mac updates!
    WiFi.setHostname(snapId.mdnsHost);
    delay(120); // Let WiFi PHY settle on cold boot before scanning/connecting

    gState.update([](IslandState& s) {
      s.netMode = NET_CONNECTING;
      s.ipStr[0] = '\0';
    });

    // Scan once to order saved networks by signal strength (handles Home/Office/Hotspot!)
    connectOrder_.clear();
    int n = WiFi.scanNetworks(false, false, false, 150);
    if (n > 0) {
      struct Cand { int idx; int rssi; };
      std::vector<Cand> found;
      for (int i = 0; i < (int)savedWifis_.size(); i++) {
        int bestRssi = -999;
        for (int j = 0; j < n; j++) {
          if (WiFi.SSID(j) == savedWifis_[i].ssid) {
            bestRssi = max(bestRssi, (int)WiFi.RSSI(j));
          }
        }
        if (bestRssi > -999) {
          found.push_back({i, bestRssi});
        }
      }
      std::sort(found.begin(), found.end(), [](const Cand& a, const Cand& b) {
        return a.rssi > b.rssi;
      });
      for (const auto& c : found) connectOrder_.push_back(c.idx);
      // Cache scan results in case all saved networks fail and we fall back to Portal
      cachedScanJson_ = buildScanJsonFromResults(n);
    } else {
      WiFi.scanDelete();
    }

    // Fallback: if scan missed hidden/busy SSID, still try saved list in priority order
    if (connectOrder_.empty()) {
      for (int i = 0; i < (int)savedWifis_.size(); i++) connectOrder_.push_back(i);
    }
    // Give single-SSID cold boot one automatic retry (handles slow enterprise DHCP!)
    if (connectOrder_.size() == 1) {
      connectOrder_.push_back(connectOrder_[0]);
    }

    connectIdx_ = 0;
    tryNextSavedWifi();
  }

  void tryNextSavedWifi() {
    if (connectIdx_ >= connectOrder_.size()) {
      connecting_ = false;
      Serial.println("[WiFi] All saved networks failed -> starting Captive Portal.");
      startCaptivePortal();
      return;
    }
    const SavedWifi& w = savedWifis_[connectOrder_[connectIdx_++]];
    Serial.printf("[WiFi] Connecting to '%s'...\n", w.ssid.c_str());
    gState.update([&w](IslandState& s) {
      strncpy(s.wifiSsid, w.ssid.c_str(), sizeof(s.wifiSsid) - 1);
      s.wifiSsid[sizeof(s.wifiSsid) - 1] = '\0';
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

    // Start unique mDNS (ainotch-xxxx.local + _ainotch._tcp with unique instance name!)
    IslandState snapId = gState.snapshot();
    if (mdnsStarted_) MDNS.end();
    if (MDNS.begin(snapId.mdnsHost)) {
      MDNS.setInstanceName(snapId.deviceName);
      MDNS.addService("ainotch", "tcp", 80);
      MDNS.addServiceTxt("ainotch", "tcp", "id", (const char*)snapId.deviceId);
      MDNS.addServiceTxt("ainotch", "tcp", "name", (const char*)snapId.deviceName);
      MDNS.addServiceTxt("ainotch", "tcp", "board", "esp32s3-s3cam");
      MDNS.addServiceTxt("ainotch", "tcp", "ver", "2.0");
      MDNS.addServiceTxt("ainotch", "tcp", "paired", snapId.paired ? "1" : "0");
      MDNS.addService("http", "tcp", 80);
      mdnsStarted_ = true;
      Serial.printf("[mDNS] Advertising %s at http://%s.local (_ainotch._tcp)\n",
                    snapId.deviceName, snapId.mdnsHost);
    }

    // NTP time sync (UTC+8 China Standard Time)
    configTzTime("CST-8", "ntp.aliyun.com", "cn.pool.ntp.org", "pool.ntp.org");

    server_.begin();

    gState.update([&ip, &ssid, rssi](IslandState& s) {
      s.netMode = NET_WIFI_OK;
      s.hidePortalOverlay = false;
      strncpy(s.wifiSsid, ssid.c_str(), sizeof(s.wifiSsid) - 1);
      s.wifiSsid[sizeof(s.wifiSsid) - 1] = '\0';
      strncpy(s.ipStr, ip.c_str(), sizeof(s.ipStr) - 1);
      s.ipStr[sizeof(s.ipStr) - 1] = '\0';
      s.rssi = rssi;
      s.wifiConnectedAtMs = millis();
    });
  }

  void startCaptivePortal() {
    connecting_ = false;
    pendingAsyncScan_ = false;
    scanInProgress_ = false;
    if (mdnsStarted_) {
      MDNS.end();
      mdnsStarted_ = false;
    }

    // Pre-scan nearby 2.4GHz networks in clean STA mode BEFORE launching SoftAP,
    // so the portal page displays nearby WiFis instantly without SoftAP radio conflicts!
    bool needPreScan = (cachedScanJson_ == "[]") || (lastScanCacheMs_ == 0) ||
                       ((millis() - lastScanCacheMs_) > 30000UL);
    if (needPreScan) {
      WiFi.mode(WIFI_STA);
      WiFi.disconnect(false);
      delay(80);
      WiFi.scanDelete();
      int n = WiFi.scanNetworks(false, false, false, 120);
      if (n >= 0) {
        cachedScanJson_ = buildScanJsonFromResults(n);
        lastScanError_ = "";
        Serial.printf("[Portal] Pre-scanned %d 2.4GHz network(s) before starting AP.\n", n);
      } else {
        WiFi.scanDelete();
        Serial.printf("[Portal] Pre-scan failed (code=%d).\n", n);
      }
    }

    WiFi.mode(WIFI_AP_STA);
    WiFi.disconnect(false);
    WiFi.softAPConfig(IPAddress(192, 168, 4, 1), IPAddress(192, 168, 4, 1), IPAddress(255, 255, 255, 0));
    WiFi.softAP(AP_SSID);

    dnsServer_.setErrorReplyCode(DNSReplyCode::NoError);
    dnsServer_.start(53, "*", IPAddress(192, 168, 4, 1));
    server_.begin();
    apActive_ = true;
    lastApRetryMs_ = millis();

    gState.update([](IslandState& s) {
      s.netMode = NET_PORTAL_AP;
      strncpy(s.wifiSsid, AP_SSID, sizeof(s.wifiSsid) - 1);
      strncpy(s.ipStr, "192.168.4.1", sizeof(s.ipStr) - 1);
    });
    Serial.printf("[Portal] AP '%s' started at http://192.168.4.1\n", AP_SSID);
  }

  void applyStateJson(const JsonDocument& doc, LinkSource src) {
    // Special commands supported over both HTTP and USB Serial
    const char* cmd = doc["cmd"] | "";
    if (strcmp(cmd, "wifi_add") == 0) {
      String ssid = doc["ssid"] | "";
      String pass = doc["pass"] | "";
      if (ssid.length() > 0) {
        addOrUpdateWifi(ssid, pass);
        pendingReconnect_ = true;
        reconnectAtMs_ = millis() + 250UL;
        Serial.printf("{\"ok\":true,\"msg\":\"wifi_saved\",\"ssid\":\"%s\"}\n", ssid.c_str());
      }
      return;
    }
    if (strcmp(cmd, "portal") == 0) {
      gState.update([](IslandState& s) { s.forcePortalRequested = true; });
      return;
    }
    if (strcmp(cmd, "poke") == 0) {
      gState.update([](IslandState& s) { s.pokeNonce++; });
      return;
    }
    if (strcmp(cmd, "wifi_scan") == 0) {
      if (!scanInProgress_) {
        startAsyncScanNow();
      }
      Serial.println(buildScanStatusResponse());
      return;
    }
    if (strcmp(cmd, "pair_info") == 0 && src == LINK_USB) {
      IslandState s = gState.snapshot();
      JsonDocument info;
      info["deviceId"] = s.deviceId;
      info["deviceName"] = s.deviceName;
      info["hostname"] = String(s.mdnsHost) + ".local";
      info["ip"] = s.ipStr;
      info["pairCode"] = s.pairCode;
      info["paired"] = s.paired;
      String out;
      serializeJson(info, out);
      Serial.println(out);
      return;
    }
    if (strcmp(cmd, "pair_reset") == 0 && src == LINK_USB) {
      String next = resetPairCode();
      Serial.printf("{\"ok\":true,\"pairCode\":\"%s\"}\n", next.c_str());
      return;
    }
    if (strcmp(cmd, "status") == 0) {
      Serial.println(buildStatusJson());
      return;
    }

    bool forceApply = doc["force"] | false;
    bool autoHidePortal = (src == LINK_USB && !manualPortalMode_);
    gState.update([&doc, src, forceApply, autoHidePortal](IslandState& s) {
      if (doc["skin"].is<const char*>()) {
        SkinId incomingSkin = parseSkinId(doc["skin"].as<const char*>(), s.skin);
        // Only overwrite local BOOT skin choice when remote skin actually changes (or Web UI forces)
        if (forceApply || incomingSkin != s.lastRemoteSkin) {
          s.lastRemoteSkin = incomingSkin;
          s.skin = incomingSkin;
        }
      }
      if (doc["mood"].is<const char*>()) {
        MoodId incomingMood = parseMoodId(doc["mood"].as<const char*>(), s.mood);
        if (forceApply || incomingMood != s.lastRemoteMood) {
          s.lastRemoteMood = incomingMood;
          s.localPreviewActive = false; // Real Mac mood change (or Web preview) exits local preview
        }
        s.mood = incomingMood;
      }
      if (doc["red"].is<int>())    s.redCount    = (uint16_t)max(0, doc["red"].as<int>());
      if (doc["yellow"].is<int>()) s.yellowCount = (uint16_t)max(0, doc["yellow"].as<int>());
      if (doc["green"].is<int>())  s.greenCount  = (uint16_t)max(0, doc["green"].as<int>());
      if (doc["app"].is<const char*>()) {
        strncpy(s.activeApp, doc["app"].as<const char*>(), sizeof(s.activeApp) - 1);
        s.activeApp[sizeof(s.activeApp) - 1] = '\0';
      }
      if (doc["redApps"].is<const char*>()) {
        strncpy(s.redApps, doc["redApps"].as<const char*>(), sizeof(s.redApps) - 1);
        s.redApps[sizeof(s.redApps) - 1] = '\0';
      }
      if (doc["yellowApps"].is<const char*>()) {
        strncpy(s.yellowApps, doc["yellowApps"].as<const char*>(), sizeof(s.yellowApps) - 1);
        s.yellowApps[sizeof(s.yellowApps) - 1] = '\0';
      }
      if (doc["greenApps"].is<const char*>()) {
        strncpy(s.greenApps, doc["greenApps"].as<const char*>(), sizeof(s.greenApps) - 1);
        s.greenApps[sizeof(s.greenApps) - 1] = '\0';
      }
      if (doc["usage"].is<JsonObjectConst>()) {
        JsonObjectConst u = doc["usage"].as<JsonObjectConst>();
        if (u["total"].is<uint64_t>() || u["total"].is<int64_t>() || u["total"].is<double>()) {
          double v = u["total"].as<double>();
          s.usageTotalTokens = v > 0 ? (uint64_t)v : 0ULL;
        }
        if (u["costCents"].is<uint32_t>() || u["costCents"].is<int>()) {
          s.usageCostCents = (uint32_t)max(0, u["costCents"].as<int>());
        }
        if (u["budget"].is<uint64_t>() || u["budget"].is<int64_t>() || u["budget"].is<double>()) {
          double b = u["budget"].as<double>();
          s.usageDailyBudget = b > 0 ? (uint64_t)b : 0ULL;
        }
        if (u["codex5h"].is<int>()) {
          int c5 = u["codex5h"].as<int>();
          s.codex5hPct = (c5 >= 0 && c5 <= 100) ? (int16_t)c5 : (int16_t)-1;
        }
        if (u["apps"].is<JsonArrayConst>()) {
          JsonArrayConst arr = u["apps"].as<JsonArrayConst>();
          uint8_t n = 0;
          for (JsonVariantConst item : arr) {
            if (n >= 4) break;
            if (!item.is<JsonObjectConst>()) continue;
            JsonObjectConst ao = item.as<JsonObjectConst>();
            const char* aid = ao["id"] | "";
            double tok = ao["tokens"] | 0.0;
            int pct = ao["pct"] | 0;
            if (tok <= 0) continue;
            s.usageApps[n].brand = parseBrandId(aid);
            s.usageApps[n].tokens = (uint64_t)tok;
            s.usageApps[n].pct = (uint8_t)constrain(pct, 0, 100);
            n++;
          }
          s.usageAppCount = n;
        }
      }
      if (doc["poke"].is<uint32_t>() || doc["poke"].is<int>()) {
        uint32_t p = doc["poke"].as<uint32_t>();
        if (p != 0 && p != s.lastRemotePoke) {
          s.lastRemotePoke = p;
          s.pokeNonce++;
        }
      }
      if (doc["ts"].is<int64_t>() || doc["ts"].is<double>()) {
        int64_t ts = (int64_t)doc["ts"].as<double>();
        if (ts > 1700000000LL) {
          s.macTimeOffsetSec = ts - (int64_t)(millis() / 1000UL);
          s.hasMacTime = true;
        }
      }
      if (doc["brightness"].is<int>()) {
        s.brightness = (uint8_t)constrain(doc["brightness"].as<int>(), 25, 255);
        s.configDirty = true;
      }
      if (doc["rotate180"].is<bool>()) {
        s.rotate180 = doc["rotate180"].as<bool>();
        s.configDirty = true;
      }
      s.lastSyncMs = millis();
      s.linkSource = src;
      if (autoHidePortal) {
        s.hidePortalOverlay = true;
      }
    });
  }

  String buildStatusJson() {
    IslandState s = gState.snapshot();
    JsonDocument doc;
    doc["device"] = "AINotchIsland-ESP32S3";
    doc["deviceId"] = s.deviceId;
    doc["deviceName"] = s.deviceName;
    doc["hostname"] = String(s.mdnsHost) + ".local";
    doc["paired"] = s.paired;
    doc["netMode"] = (s.netMode == NET_WIFI_OK) ? "wifi"
                   : (s.netMode == NET_PORTAL_AP) ? "portal" : "connecting";
    doc["ssid"] = s.wifiSsid;
    doc["ip"] = s.ipStr;
    doc["rssi"] = s.rssi;
    doc["skin"] = kSkins[s.skin].id;
    doc["mood"] = moodToString(s.mood);
    doc["red"] = s.redCount;
    doc["yellow"] = s.yellowCount;
    doc["green"] = s.greenCount;
    doc["redApps"] = s.redApps;
    doc["yellowApps"] = s.yellowApps;
    doc["greenApps"] = s.greenApps;
    doc["usageTotalTokens"] = (double)s.usageTotalTokens;
    doc["usageAppCount"] = s.usageAppCount;
    doc["codex5hPct"] = s.codex5hPct;
    doc["brightness"] = s.brightness;
    doc["rotate180"] = s.rotate180;
    doc["freeHeapKB"] = (uint32_t)(ESP.getFreeHeap() / 1024);
    doc["freePsramKB"] = (uint32_t)(ESP.getFreePsram() / 1024);

    JsonArray arr = doc["savedWifis"].to<JsonArray>();
    for (const auto& w : savedWifis_) arr.add(w.ssid);

    String out;
    serializeJson(doc, out);
    return out;
  }

  void setupHttpRoutes() {
    static const char* kHeaderKeys[] = {"X-Pair-Code"};
    server_.collectHeaders(kHeaderKeys, 1);

    auto sendCors = [this]() {
      server_.sendHeader("Access-Control-Allow-Origin", "*");
      server_.sendHeader("Access-Control-Allow-Methods", "GET,POST,OPTIONS");
      server_.sendHeader("Access-Control-Allow-Headers", "Content-Type,X-Pair-Code");
    };

    server_.on("/", HTTP_GET, [this]() {
      server_.sendHeader("Cache-Control", "no-store");
      server_.send_P(200, "text/html; charset=utf-8", kWebIndexHtml, sizeof(kWebIndexHtml) - 1);
    });

    auto sendNoContent = [this]() { server_.send(204); };
    server_.on("/favicon.ico", HTTP_GET, sendNoContent);
    server_.on("/apple-touch-icon.png", HTTP_GET, sendNoContent);
    server_.on("/apple-touch-icon-precomposed.png", HTTP_GET, sendNoContent);

    // Captive portal probe endpoints (iOS / Android / macOS / Windows)
    auto portalRedirect = [this]() {
      server_.sendHeader("Location", "http://192.168.4.1/", true);
      server_.send(302, "text/plain", "");
    };
    server_.on("/generate_204", HTTP_GET, portalRedirect);
    server_.on("/hotspot-detect.html", HTTP_GET, portalRedirect);
    server_.on("/connecttest.txt", HTTP_GET, portalRedirect);
    server_.on("/ncsi.txt", HTTP_GET, portalRedirect);
    server_.on("/fwlink", HTTP_GET, portalRedirect);

    server_.on("/api/status", HTTP_GET, [this, sendCors]() {
      sendCors();
      server_.send(200, "application/json", buildStatusJson());
    });

    server_.on("/api/state", HTTP_OPTIONS, [this, sendCors]() {
      sendCors();
      server_.send(204);
    });

    server_.on("/api/state", HTTP_POST, [this, sendCors]() {
      sendCors();
      JsonDocument doc;
      DeserializationError err = deserializeJson(doc, server_.arg("plain"));
      if (err) {
        server_.send(400, "application/json", "{\"ok\":false,\"error\":\"invalid_json\"}");
        return;
      }

      // Enforce 4-digit owner pairCode over LAN so colleagues on shared WiFi never overwrite this screen
      String provided = server_.header("X-Pair-Code");
      if (provided.isEmpty()) {
        if (doc["pairCode"].is<const char*>()) {
          provided = doc["pairCode"].as<const char*>();
        } else if (doc["pairCode"].is<int>()) {
          char nb[12];
          snprintf(nb, sizeof(nb), "%04d", doc["pairCode"].as<int>());
          provided = nb;
        }
      }
      provided.trim();

      IslandState cur = gState.snapshot();
      if (provided.length() != 4 || strcmp(provided.c_str(), cur.pairCode) != 0) {
        server_.send(403, "application/json", "{\"ok\":false,\"error\":\"pair_code_mismatch\"}");
        return;
      }
      if (!cur.paired) {
        gState.update([](IslandState& s) {
          s.paired = true;
          s.showPairCodeUntilMs = 0;
        });
        markPairedInNvs();
        Serial.println("[Pair] Owner Mac paired successfully!");
      }

      applyStateJson(doc, LINK_WIFI);
      server_.send(200, "application/json", "{\"ok\":true}");
    });

    server_.on("/api/pair/reveal", HTTP_POST, [this]() {
      gState.update([](IslandState& s) {
        s.showPairCodeUntilMs = millis() + 15000UL;
      });
      server_.send(200, "application/json", "{\"ok\":true}");
    });

    server_.on("/api/pair/reset", HTTP_POST, [this]() {
      String next = resetPairCode();
      IslandState s = gState.snapshot();
      JsonDocument outDoc;
      outDoc["ok"] = true;
      outDoc["pairCode"] = next;
      outDoc["deviceId"] = s.deviceId;
      outDoc["deviceName"] = s.deviceName;
      String out;
      serializeJson(outDoc, out);
      server_.send(200, "application/json", out);
    });

    server_.on("/api/preview", HTTP_POST, [this]() {
      JsonDocument doc;
      if (deserializeJson(doc, server_.arg("plain"))) {
        server_.send(400, "application/json", "{\"ok\":false}");
        return;
      }
      if (doc["active"].is<bool>() && !doc["active"].as<bool>()) {
        gState.update([](IslandState& s) { s.localPreviewActive = false; });
      } else if (doc["mood"].is<const char*>()) {
        MoodId m = parseMoodId(doc["mood"].as<const char*>(), MOOD_IDLE);
        gState.update([m](IslandState& s) {
          s.localPreviewActive = true;
          s.localPreviewMood = m;
        });
      }
      server_.send(200, "application/json", "{\"ok\":true}");
    });

    server_.on("/api/config", HTTP_POST, [this]() {
      JsonDocument doc;
      if (deserializeJson(doc, server_.arg("plain"))) {
        server_.send(400, "application/json", "{\"ok\":false}");
        return;
      }
      gState.update([&doc](IslandState& s) {
        if (doc["brightness"].is<int>()) s.brightness = (uint8_t)constrain(doc["brightness"].as<int>(), 25, 255);
        if (doc["rotate180"].is<bool>()) s.rotate180 = doc["rotate180"].as<bool>();
        if (doc["skin"].is<const char*>()) s.skin = parseSkinId(doc["skin"].as<const char*>(), s.skin);
        s.configDirty = true;
      });
      server_.send(200, "application/json", "{\"ok\":true}");
    });

    server_.on("/api/wifi/scan", HTTP_GET, [this]() {
      server_.sendHeader("Cache-Control", "no-store");
      bool fresh = (server_.arg("fresh") == "1");
      if (fresh && !scanInProgress_ && !pendingAsyncScan_) {
        // Defer async scan by 80ms so this HTTP response flushes over SoftAP first!
        pendingAsyncScan_ = true;
        pendingScanAtMs_ = millis() + 80UL;
        lastScanError_ = "";
      }
      server_.send(200, "application/json", buildScanStatusResponse());
    });

    server_.on("/api/wifi/add", HTTP_POST, [this]() {
      JsonDocument doc;
      if (deserializeJson(doc, server_.arg("plain"))) {
        server_.send(400, "application/json", "{\"ok\":false}");
        return;
      }
      String ssid = doc["ssid"] | "";
      String pass = doc["pass"] | "";
      if (ssid.isEmpty()) {
        server_.send(400, "application/json", "{\"ok\":false,\"error\":\"empty_ssid\"}");
        return;
      }
      addOrUpdateWifi(ssid, pass);
      server_.send(200, "application/json", "{\"ok\":true}");
      pendingReconnect_ = true;
      reconnectAtMs_ = millis() + 450UL;
    });

    server_.on("/api/wifi/delete", HTTP_POST, [this]() {
      JsonDocument doc;
      if (!deserializeJson(doc, server_.arg("plain"))) {
        String ssid = doc["ssid"] | "";
        deleteWifi(ssid);
      }
      server_.send(200, "application/json", "{\"ok\":true}");
    });

    server_.on("/api/wifi/portal", HTTP_POST, [this]() {
      server_.send(200, "application/json", "{\"ok\":true}");
      gState.update([](IslandState& s) { s.forcePortalRequested = true; });
    });

    server_.onNotFound([this]() {
      if (apActive_) {
        server_.sendHeader("Location", "http://192.168.4.1/", true);
        server_.send(302, "text/plain", "");
      } else {
        server_.send(404, "text/plain", "Not Found");
      }
    });
  }

  void pollSerialBridge() {
    while (Serial.available()) {
      char c = (char)Serial.read();
      if (c == '\r') continue;
      if (c == '\n') {
        serialLine_.trim();
        if (serialLine_.startsWith("{")) {
          JsonDocument doc;
          if (!deserializeJson(doc, serialLine_)) {
            applyStateJson(doc, LINK_USB);
          }
        }
        serialLine_ = "";
      } else if (serialLine_.length() < 1024) {
        serialLine_ += c;
      }
    }
  }
};

extern WifiPortalManager gWifiPortal;
