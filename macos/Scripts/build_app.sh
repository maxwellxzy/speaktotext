#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MACOS_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
BUILD_DIR="$MACOS_DIR/build"
APP_BUNDLE="$BUILD_DIR/SpeakToText.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_BIN_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

CONFIGURATION="${BUILD_CONFIGURATION:-release}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
BUNDLE_ID="${BUNDLE_ID:-com.speaktotext.mac}"

echo "==> Building SpeakToText (arm64, configuration=$CONFIGURATION)..."
cd "$MACOS_DIR"
swift build --arch arm64 -c "$CONFIGURATION" --product SpeakToText

BIN_PATH="$(swift build --arch arm64 -c "$CONFIGURATION" --show-bin-path)/SpeakToText"
if [[ ! -f "$BIN_PATH" ]]; then
  echo "Error: built binary not found at $BIN_PATH" >&2
  exit 1
fi

echo "==> Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_BIN_DIR" "$RESOURCES_DIR"
cp "$BIN_PATH" "$MACOS_BIN_DIR/SpeakToText"
chmod +x "$MACOS_BIN_DIR/SpeakToText"

cat > "$CONTENTS_DIR/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>zh_CN</string>
  <key>CFBundleExecutable</key>
  <string>SpeakToText</string>
  <key>CFBundleIdentifier</key>
  <string>${BUNDLE_ID}</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>SpeakToText</string>
  <key>CFBundleDisplayName</key>
  <string>SpeakToText</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>1.0.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSMinimumSystemVersion</key>
  <string>15.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSSpeechRecognitionUsageDescription</key>
  <string>SpeakToText 需要使用端侧语音识别将手机实时传输的音频转为文字。</string>
  <key>NSBluetoothAlwaysUsageDescription</key>
  <string>SpeakToText 需要使用经典蓝牙 RFCOMM 与已配对 Android 手机建立低延迟无网直连。</string>
  <key>NSLocalNetworkUsageDescription</key>
  <string>SpeakToText 需要使用本地网络通过 Bonjour 与 TCP 接收 Android 手机的实时语音流。</string>
  <key>NSBonjourServices</key>
  <array>
    <string>_speaktotext._tcp</string>
  </array>
</dict>
</plist>
EOF

echo "==> Code signing ($SIGN_IDENTITY)..."
codesign --force --deep --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
codesign --verify --verbose=2 "$APP_BUNDLE"

echo "==> Done: $APP_BUNDLE"
