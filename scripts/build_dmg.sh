#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

BUILD_DIR="$ROOT_DIR/build"
DMG_STAGING="$BUILD_DIR/dmg_staging"
DMG_OUTPUT="$BUILD_DIR/Zapp.dmg"
ZIP_OUTPUT="$BUILD_DIR/Zapp.zip"

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

echo "==> Cleaning previous build artifacts..."
rm -rf "$BUILD_DIR"
mkdir -p "$DMG_STAGING"

echo "==> Building Release Zapp.app (arm64, macOS 14.0+)..."
xcodebuild \
  -project "$ROOT_DIR/Zapp.xcodeproj" \
  -scheme Zapp \
  -configuration Release \
  -derivedDataPath "$BUILD_DIR/DerivedData" \
  OTHER_SWIFT_FLAGS='$(inherited) -Xfrontend -disable-sandbox' \
  clean build

APP_PATH="$BUILD_DIR/DerivedData/Build/Products/Release/Zapp.app"
if [ ! -d "$APP_PATH" ]; then
  echo "Error: Zapp.app not found at $APP_PATH"
  exit 1
fi

BIN_SIZE=$(stat -f%z "$APP_PATH/Contents/MacOS/Zapp")
echo "==> Compiled binary size: $BIN_SIZE bytes"

echo "==> Packaging Zapp.zip (for GitHub auto-updates)..."
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$APP_PATH" "$ZIP_OUTPUT"

echo "==> Staging DMG contents..."
/usr/bin/ditto "$APP_PATH" "$DMG_STAGING/Zapp.app"
ln -s /Applications "$DMG_STAGING/Applications"
if [ -f "$ROOT_DIR/Resources/Icons/Zapp.icns" ]; then
  cp "$ROOT_DIR/Resources/Icons/Zapp.icns" "$DMG_STAGING/.VolumeIcon.icns"
fi

echo "==> Creating compressed Zapp.dmg..."
hdiutil create \
  -volname "Zapp" \
  -srcfolder "$DMG_STAGING" \
  -ov \
  -format UDZO \
  "$DMG_OUTPUT"

echo "==> Done:"
ls -lh "$DMG_OUTPUT" "$ZIP_OUTPUT"
