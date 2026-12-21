#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

echo "Building ZhiIsle release binary..."
swift build -c release ${SWIFT_BUILD_FLAGS:-}

BIN_PATH="$ROOT_DIR/.build/release/ZhiIsle"
APP_DIR="$ROOT_DIR/build/ZhiIsle.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$BIN_PATH" "$MACOS_DIR/ZhiIsle"
chmod +x "$MACOS_DIR/ZhiIsle"

if [ -d "$ROOT_DIR/Sources/AITrafficLightApp/Resources" ]; then
    cp -R "$ROOT_DIR/Sources/AITrafficLightApp/Resources/." "$RESOURCES_DIR/"
fi
for bundle in "$ROOT_DIR/.build/release"/*.bundle; do
    if [ -d "$bundle" ]; then
        cp -R "$bundle" "$RESOURCES_DIR/"
    fi
done

cat > "$CONTENTS_DIR/Info.plist" << 'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleExecutable</key>
    <string>ZhiIsle</string>
    <key>CFBundleIdentifier</key>
    <string>com.xiaozhi.notchisland</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>ZhiIsle</string>
    <key>CFBundleDisplayName</key>
    <string>智屿</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSAppSleepDisabled</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsLocalNetworking</key>
        <true/>
    </dict>
    <key>NSLocalNetworkUsageDescription</key>
    <string>智屿需要访问局域网以自动发现并实时同步状态到 ESP32 桌面副屏（ainotch.local）。</string>
    <key>NSBonjourServices</key>
    <array>
        <string>_ainotch._tcp</string>
    </array>
</dict>
</plist>
PLIST

echo "Signing app bundle (ad-hoc)..."
xattr -cr "$APP_DIR"
codesign --force --deep --sign - "$APP_DIR"

echo "Done: $APP_DIR"
