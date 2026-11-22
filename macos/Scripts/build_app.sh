#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MACOS_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
ARCH="${ARCH:-arm64}"
SWIFT_BUILD_ARGS=(--arch "$ARCH")
if [[ "$ARCH" == "arm64" ]]; then
  VENDOR_DIR="$MACOS_DIR/Vendor/sherpa-onnx"
  BUILD_DIR="$MACOS_DIR/build"
else
  # Intel build: separate x64 sherpa dylibs and SwiftPM scratch dir so the arm64 setup is untouched.
  VENDOR_DIR="$MACOS_DIR/Vendor/sherpa-onnx-$ARCH"
  BUILD_DIR="$MACOS_DIR/build/$ARCH"
  SWIFT_BUILD_ARGS+=(--scratch-path "$MACOS_DIR/.build-$ARCH")
  export SHERPA_VENDOR_DIR="$VENDOR_DIR"
fi
VENDOR_LIB_DIR="$VENDOR_DIR/lib"
APP_BUNDLE="$BUILD_DIR/SpeakToText.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_BIN_DIR="$CONTENTS_DIR/MacOS"
FRAMEWORKS_DIR="$CONTENTS_DIR/Frameworks"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

CONFIGURATION="${BUILD_CONFIGURATION:-release}"
BUNDLE_ID="${BUNDLE_ID:-com.speaktotext.mac}"

if [[ -z "${SIGN_IDENTITY:-}" ]]; then
  if security find-identity -v -p codesigning 2>/dev/null | grep -q '"SpeakToText Dev"'; then
    SIGN_IDENTITY="SpeakToText Dev"
  else
    SIGN_IDENTITY="-"
  fi
fi

if [[ ! -f "$VENDOR_LIB_DIR/libsherpa-onnx-c-api.dylib" || ! -f "$VENDOR_LIB_DIR/libonnxruntime.dylib" ]]; then
  if [[ "$ARCH" == "arm64" ]]; then
    echo "==> Vendor sherpa-onnx dylibs missing; running setup_sherpa.sh..."
    "$SCRIPT_DIR/setup_sherpa.sh"
  else
    echo "==> Downloading sherpa-onnx v2.0.2 osx-x64 dylibs into $VENDOR_DIR..."
    SHERPA_ARCHIVE="sherpa-onnx-v2.0.2-osx-x64-shared-no-tts-lib"
    TMP_DIR="$(mktemp -d)"
    curl -fsSL "https://github.com/k2-fsa/sherpa-onnx/releases/download/v2.0.2/$SHERPA_ARCHIVE.tar.bz2" | tar -xj -C "$TMP_DIR"
    mkdir -p "$VENDOR_LIB_DIR" "$VENDOR_DIR/include/sherpa-onnx/c-api"
    cp "$TMP_DIR/$SHERPA_ARCHIVE/lib/libsherpa-onnx-c-api.dylib" "$TMP_DIR/$SHERPA_ARCHIVE/lib/libonnxruntime.dylib" "$VENDOR_LIB_DIR/"
    curl -fsSL "https://raw.githubusercontent.com/k2-fsa/sherpa-onnx/v2.0.2/sherpa-onnx/c-api/c-api.h" -o "$VENDOR_DIR/include/sherpa-onnx/c-api/c-api.h"
    rm -rf "$TMP_DIR"
  fi
fi

echo "==> Building SpeakToText ($ARCH, configuration=$CONFIGURATION)..."
cd "$MACOS_DIR"
swift build "${SWIFT_BUILD_ARGS[@]}" -c "$CONFIGURATION" --product SpeakToText

BIN_PATH="$(swift build "${SWIFT_BUILD_ARGS[@]}" -c "$CONFIGURATION" --show-bin-path)/SpeakToText"
if [[ ! -f "$BIN_PATH" ]]; then
  echo "Error: built binary not found at $BIN_PATH" >&2
  exit 1
fi

echo "==> Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_BIN_DIR" "$FRAMEWORKS_DIR" "$RESOURCES_DIR"
cp "$BIN_PATH" "$MACOS_BIN_DIR/SpeakToText"
chmod +x "$MACOS_BIN_DIR/SpeakToText"

echo "==> Embedding sherpa-onnx & onnxruntime dylibs into Frameworks/..."
cp -a "$VENDOR_LIB_DIR"/*.dylib "$FRAMEWORKS_DIR/"

# Fix install names and rpaths so SpeakToText.app runs completely standalone outside the dev tree.
for dylib in "$FRAMEWORKS_DIR"/*.dylib; do
  [[ -L "$dylib" ]] && continue
  base_name="$(basename "$dylib")"
  chmod u+w "$dylib"
  install_name_tool -id "@rpath/$base_name" "$dylib"
  if ! otool -l "$dylib" | grep -q "@loader_path"; then
    install_name_tool -add_rpath "@loader_path" "$dylib" || true
  fi
done

if otool -L "$FRAMEWORKS_DIR/libsherpa-onnx-c-api.dylib" | grep -q "libonnxruntime"; then
  old_ort="$(otool -L "$FRAMEWORKS_DIR/libsherpa-onnx-c-api.dylib" | awk '/libonnxruntime/{print $1; exit}')"
  if [[ -n "$old_ort" && "$old_ort" != "@rpath/libonnxruntime.dylib" ]]; then
    install_name_tool -change "$old_ort" "@rpath/libonnxruntime.dylib" "$FRAMEWORKS_DIR/libsherpa-onnx-c-api.dylib"
  fi
fi

# Strip any absolute/dev rpaths from main binary and ensure @executable_path/../Frameworks is present.
while IFS= read -r existing_rpath; do
  if [[ "$existing_rpath" != @* ]]; then
    install_name_tool -delete_rpath "$existing_rpath" "$MACOS_BIN_DIR/SpeakToText" || true
  fi
done < <(otool -l "$MACOS_BIN_DIR/SpeakToText" | awk '/cmd LC_RPATH/{getline; getline; print $2}')

if ! otool -l "$MACOS_BIN_DIR/SpeakToText" | grep -q "@executable_path/../Frameworks"; then
  install_name_tool -add_rpath "@executable_path/../Frameworks" "$MACOS_BIN_DIR/SpeakToText"
fi

old_sherpa="$(otool -L "$MACOS_BIN_DIR/SpeakToText" | awk '/libsherpa-onnx-c-api/{print $1; exit}')"
if [[ -n "$old_sherpa" && "$old_sherpa" != "@rpath/libsherpa-onnx-c-api.dylib" ]]; then
  install_name_tool -change "$old_sherpa" "@rpath/libsherpa-onnx-c-api.dylib" "$MACOS_BIN_DIR/SpeakToText"
fi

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
  <key>NSMicrophoneUsageDescription</key>
  <string>SpeakToText 需要使用麦克风录制 4 秒本人声纹样本，用于「仅限本人」抗旁人干扰说话人提取。</string>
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

echo "==> Code signing inside-out ($SIGN_IDENTITY)..."
for dylib in "$FRAMEWORKS_DIR"/*.dylib; do
  [[ -L "$dylib" ]] && continue
  codesign --force --sign "$SIGN_IDENTITY" "$dylib"
done
codesign --force --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"

echo "==> Done: $APP_BUNDLE"
