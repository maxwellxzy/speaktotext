#!/usr/bin/env bash
# Builds SpeakToText.app (via build_app.sh) and packages it into a drag-to-install DMG.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MACOS_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
ARCH="${ARCH:-arm64}"
export ARCH
if [[ "$ARCH" == "arm64" ]]; then BUILD_DIR="$MACOS_DIR/build"; else BUILD_DIR="$MACOS_DIR/build/$ARCH"; fi
APP_BUNDLE="$BUILD_DIR/SpeakToText.app"

"$SCRIPT_DIR/build_app.sh"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP_BUNDLE/Contents/Info.plist")"
DMG_PATH="$BUILD_DIR/SpeakToText-${VERSION}-macOS-${ARCH}.dmg"
STAGING_DIR="$(mktemp -d)"
trap 'rm -rf "$STAGING_DIR"' EXIT

echo "==> Staging DMG contents..."
cp -R "$APP_BUNDLE" "$STAGING_DIR/"
ln -s /Applications "$STAGING_DIR/Applications"

echo "==> Creating $DMG_PATH..."
rm -f "$DMG_PATH"
hdiutil create -volname "SpeakToText" -srcfolder "$STAGING_DIR" -ov -format UDZO "$DMG_PATH"
hdiutil verify "$DMG_PATH"

echo "==> Done: $DMG_PATH"
