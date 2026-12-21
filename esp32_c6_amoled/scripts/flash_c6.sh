#!/usr/bin/env bash
set -euo pipefail

PORT="${1:-}"
BAUD="${2:-460800}"
PROJ_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$PROJ_DIR/.pio/build/esp32_c6_amoled_216"
FW_BIN="$BUILD_DIR/firmware.bin"
FS_BIN="$BUILD_DIR/storage_littlefs.bin"

if [[ -z "$PORT" ]]; then
  PORT="$(ls /dev/cu.usbmodem* 2>/dev/null | head -n 1 || true)"
fi
if [[ -z "$PORT" ]]; then
  echo "ERROR: No /dev/cu.usbmodem* serial port found. Plug in the ESP32-C6 board with a data USB cable." >&2
  exit 1
fi

UV_BIN="$(command -v uv || echo "$HOME/.local/bin/uv")"
UVX_BIN="$(command -v uvx || echo "$HOME/.local/bin/uvx")"
PIO_CMD=("$UVX_BIN" --from platformio pio)
if command -v pio >/dev/null 2>&1; then
  PIO_CMD=("$(command -v pio)")
fi

cd "$PROJ_DIR"

echo "=== 1/4 Building ESP32-C6 firmware (ota_0) ==="
"${PIO_CMD[@]}" run -e esp32_c6_amoled_216

echo "=== 2/4 Building 3MB LittleFS storage assets ==="
"$UV_BIN" run --with pillow --with littlefs-python python3 "$PROJ_DIR/scripts/build_c6_assets.py"

echo "=== 3/4 Running automated pixel-exact UI & encoding self-check ==="
"$UV_BIN" run --with pillow --with littlefs-python python3 "$PROJ_DIR/scripts/selfcheck_c6.py"

echo "=== 4/4 Dual-boot flashing ONLY ota_0 (0x20000) & storage (0xC20000) on $PORT ==="
echo "    (Preserves factory bootloader, partition table, NVS WiFi/PIN, ota_1 XiaoZhi, and assets!)"
"$UVX_BIN" --from esptool esptool \
  --chip esp32c6 \
  --port "$PORT" \
  --baud "$BAUD" \
  --before default-reset \
  --after hard-reset \
  write-flash -z --flash-mode qio --flash-freq 80m --flash-size 16MB \
  0x20000 "$FW_BIN" \
  0xC20000 "$FS_BIN"

echo "Done! Board rebooted into AINotchIsland Square Screen (ota_0) with XiaoZhi preserved in ota_1."
