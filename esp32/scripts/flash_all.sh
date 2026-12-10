#!/usr/bin/env bash
set -euo pipefail

if [[ -n "${1:-}" ]]; then
  PORT="$1"
else
  PORT="$(ls /dev/cu.usbserial-* /dev/cu.wchusbserial* 2>/dev/null | head -n 1 || true)"
  PORT="${PORT:-/dev/cu.usbserial-10}"
fi
BAUD="${2:-230400}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ESP32_DIR="$(dirname "$SCRIPT_DIR")"
BUILD_DIR="$ESP32_DIR/.pio/build/esp32s3_s3cam"
BOOT_APP0="$HOME/.platformio/packages/framework-arduinoespressif32/tools/partitions/boot_app0.bin"

for f in "$BUILD_DIR/bootloader.bin" "$BUILD_DIR/partitions.bin" "$BOOT_APP0" "$BUILD_DIR/firmware.bin" "$BUILD_DIR/littlefs.bin"; do
  if [[ ! -f "$f" ]]; then
    echo "Missing binary: $f"
    echo "Run 'pio run' and 'uv run --with littlefs-python python3 scripts/build_littlefs.py' first."
    exit 1
  fi
done

export PATH="$HOME/.local/bin:$PATH"
if command -v esptool >/dev/null 2>&1; then
  ESPTOOL=(esptool)
elif command -v esptool.py >/dev/null 2>&1; then
  ESPTOOL=(esptool.py)
elif command -v uvx >/dev/null 2>&1; then
  ESPTOOL=(uvx --from esptool esptool)
else
  echo "esptool not found. Install via: pip install esptool (or uv tool install esptool)"
  exit 1
fi

echo "Flashing AINotchIsland ESP32-S3 firmware + LittleFS assets to $PORT @ ${BAUD} baud..."
"${ESPTOOL[@]}" \
  --chip esp32s3 \
  --port "$PORT" \
  --baud "$BAUD" \
  --before default-reset \
  --after hard-reset \
  write-flash -z \
  --flash-mode dio \
  --flash-freq 80m \
  --flash-size 16MB \
  0x0      "$BUILD_DIR/bootloader.bin" \
  0x8000   "$BUILD_DIR/partitions.bin" \
  0xe000   "$BOOT_APP0" \
  0x10000  "$BUILD_DIR/firmware.bin" \
  0x810000 "$BUILD_DIR/littlefs.bin"

echo "Flash complete!"
