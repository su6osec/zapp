#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

BUILD_DIR="$ROOT_DIR/build"
DMG_STAGING="$BUILD_DIR/dmg_staging"
DMG_RW="$BUILD_DIR/Zapp_rw.dmg"
DMG_OUTPUT="$BUILD_DIR/Zapp.dmg"
ZIP_OUTPUT="$BUILD_DIR/Zapp.zip"
BG_DIR="$DMG_STAGING/.background"

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

echo "==> Cleaning previous build artifacts..."
rm -rf "$BUILD_DIR"
mkdir -p "$DMG_STAGING" "$BG_DIR"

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

echo "==> Rendering custom Retina DMG background..."
swift "$ROOT_DIR/scripts/generate_dmg_bg.swift" "$BUILD_DIR/bg_1x.png" "$BUILD_DIR/bg_2x.png"
/usr/bin/tiffutil -cathidpicheck "$BUILD_DIR/bg_1x.png" "$BUILD_DIR/bg_2x.png" -out "$BG_DIR/background.tiff"

echo "==> Staging DMG contents..."
/usr/bin/ditto "$APP_PATH" "$DMG_STAGING/Zapp.app"
ln -s /Applications "$DMG_STAGING/Applications"

echo "==> Creating temporary read-write DMG for Finder layout..."
hdiutil create \
  -volname "Zapp" \
  -srcfolder "$DMG_STAGING" \
  -fs HFS+ \
  -fsargs "-c c=64,a=16,e=16" \
  -format UDRW \
  -size 120m \
  "$DMG_RW"

MOUNT_INFO=$(hdiutil attach -readwrite -noverify -noautoopen "$DMG_RW")
MOUNT_DIR=$(echo "$MOUNT_INFO" | awk -F'\t' '/\/Volumes\// {print $NF; exit}')
DEV_NAME=$(echo "$MOUNT_INFO" | awk '/^\/dev\// {print $1; exit}')
VOL_NAME=$(basename "$MOUNT_DIR")

echo "==> Applying Finder icon-view layout ($VOL_NAME)..."
osascript <<EOF
tell application "Finder"
    tell disk "$VOL_NAME"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set the bounds of container window to {260, 180, 900, 608}
        try
            set sidebar width of container window to 0
        end try
        set viewOptions to the icon view options of container window
        set arrangement of viewOptions to not arranged
        set icon size of viewOptions to 104
        set text size of viewOptions to 13
        set background picture of viewOptions to file ".background:background.tiff"
        set position of item "Zapp.app" of container window to {180, 210}
        set position of item "Applications" of container window to {460, 210}
        close
        open
        update without registering applications
        delay 2
        close
    end tell
end tell
EOF

# Apply custom volume icon & hidden folder attributes AFTER Finder writes .DS_Store,
# because macOS Finder removes .VolumeIcon.icns and clears -a C during window updates.
SETFILE_BIN="$(command -v SetFile || echo "$DEVELOPER_DIR/usr/bin/SetFile")"
if [ -f "$ROOT_DIR/Resources/Icons/Zapp.icns" ] && [ -x "$SETFILE_BIN" ]; then
  cp "$ROOT_DIR/Resources/Icons/Zapp.icns" "$MOUNT_DIR/.VolumeIcon.icns"
  "$SETFILE_BIN" -a C "$MOUNT_DIR"
  "$SETFILE_BIN" -a V "$MOUNT_DIR/.VolumeIcon.icns"
  "$SETFILE_BIN" -a V "$MOUNT_DIR/.background"
fi

sync
hdiutil detach "$DEV_NAME" -quiet || hdiutil detach "$DEV_NAME" -force

echo "==> Converting to compressed Zapp.dmg..."
hdiutil convert "$DMG_RW" -format UDZO -imagekey zlib-level=9 -ov -o "$DMG_OUTPUT"
rm -f "$DMG_RW"

echo "==> Done:"
ls -lh "$DMG_OUTPUT" "$ZIP_OUTPUT"
