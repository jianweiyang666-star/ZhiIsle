# AINotchIsland ESP32-S3 竖屏桌面状态副屏固件

专为 **GOOUUU ESP32-S3-CAM V1.5（`bread-compact-wifi-s3cam`，16MB Flash + 8MB Octal PSRAM + ST7789 240×320 彩屏）** 打造的极简竖屏桌面状态副屏，与 Mac 端 `AINotchIsland` 状态 100% 统一。

## 特性亮点
- **极简三行状态板 + 右上角迷你角色点缀（30fps PSRAM 双缓冲）**：
  - 顶部左侧大号数字时钟、日期与设备编号，右侧 `60×60` 小方格收拢超清 `54×54` 迷你小猫/角色（6 套角色随状态轻度微动效，不占主画面）；
  - 中部三行极简咖啡状态卡一目了然：**停冲（红）/ 冲泡（黄）/ 满杯（绿）**（空时柔和显示 `静置 / 待冲 / 空杯`），每行明确显示任务数与对应 AI 工具名称（如 `Antigravity x2`、`Claude`、`Cursor`），有任务自动亮起、为 0 静默收暗。
- **一对一认主（防同 WiFi 串台）+ 随时重置换绑**：
  - 每台设备按芯片唯一 MAC 生成专属编号（`AI-XXXX`）与局域网域名（`ainotch-xxxx.local`），同公司 WiFi 下不重名；
  - 内置持久化 **4 位数字配对码**，局域网同步严格校验配对码，陌生电脑一律 `403` 拒收；
  - 支持随时重置换给别人用：**网页一键「重置配对码」** 或 **机身 `BOOT` 键三击** 立即解绑旧电脑并亮出新 4 位码；
  - 同时支持 **USB 数据线直连兜底**（Mac 端自动识别 `/dev/cu.usbserial-*`）。
- **多 WiFi 无感切换 + 预扫描/异步配网**：
  - NVS 最多记忆 **5 个 2.4GHz WiFi**，自动按信号强弱择优连接；
  - 首次开机或长按 `BOOT` 3 秒进入 **`AINotch-Setup`** 热点 Captive Portal（进热点前预扫描缓存附近 WiFi，支持异步刷新不掉线）。

## 硬件引脚（`bread-compact-wifi-s3cam`）
> 注意：该扩展底板将 ESP32-S3 原生 USB 引脚 `GPIO 19 / 20` 复用于屏幕 SPI，烧录与串口通信请固定插在 **`TTL`（CH340C）** 接口。

| 功能 | GPIO |
| :--- | :--- |
| LCD SCLK | `19` |
| LCD MOSI | `20` |
| LCD DC | `47` |
| LCD RST | `21` |
| LCD CS | `45` |
| LCD 背光 (PWM) | `38` |
| BOOT 按键 | `0` |
| 板载 RGB LED | `48` |

## 物理按键（`BOOT`）
- **单击**：退出配网画面 / 屏幕底部亮出 4 位配对码 15 秒
- **双击**：本地轮播预览 4 态（干活 → 完成 → 暂停 → 待机 → 恢复实时）
- **三击**：一键重置 4 位配对码（立即解绑原电脑，方便换人使用）
- **长按 3 秒**：打开 / 关闭 WiFi 配网二维码界面

## 构建与烧录（macOS / Linux）
```bash
cd esp32

# 1.（可选）更新中文抗锯齿标签
python3 scripts/convert_assets.py --labels-only

# 2. 编译固件 & 打包 LittleFS v2.0 分区
uvx --from platformio pio run
uv run --with littlefs-python python3 scripts/build_littlefs.py

# 3. 刷入 ESP32-S3（自动识别 /dev/cu.usbserial-*）
bash scripts/flash_all.sh
```
