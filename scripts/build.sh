#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

VERSION_STR="$(tr -d '[:space:]' < VERSION)"
DIST_DIR="$ROOT_DIR/dist"
APP_DIR="$DIST_DIR/Brok.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

echo "Building Brok Bot v${VERSION_STR} (release)..."
swift build -c release

BIN_DIR="$(swift build -c release --show-bin-path)"

rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$BIN_DIR/Brok" "$MACOS_DIR/Brok"
cp "$BIN_DIR/brok-browser-mcp" "$MACOS_DIR/brok-browser-mcp"
cp "$BIN_DIR/brok-process-host" "$MACOS_DIR/brok-process-host"
cp "$BIN_DIR/brok-mac-guest" "$MACOS_DIR/brok-mac-guest"
cp "$BIN_DIR/brok-mac-provisioner" "$MACOS_DIR/brok-mac-provisioner"
chmod +x "$MACOS_DIR/Brok" "$MACOS_DIR/brok-browser-mcp" "$MACOS_DIR/brok-process-host" "$MACOS_DIR/brok-mac-guest" "$MACOS_DIR/brok-mac-provisioner"

cp "$ROOT_DIR/LICENSE" "$RESOURCES_DIR/LICENSE"
cp "$ROOT_DIR/NOTICE" "$RESOURCES_DIR/NOTICE"

if [ -d "$BIN_DIR/BrokBot_BrokUI.bundle" ]; then
  cp -R "$BIN_DIR/BrokBot_BrokUI.bundle" "$RESOURCES_DIR/"
fi

cat > "$CONTENTS_DIR/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleExecutable</key>
  <string>Brok</string>
  <key>CFBundleIdentifier</key>
  <string>com.brokbot.mac</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>Brok Bot</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>${VERSION_STR}</string>
  <key>CFBundleVersion</key>
  <string>${VERSION_STR}</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>SUFeedURL</key>
  <string>https://github.com/sam-eer12/brok-bot/releases/latest/download/appcast.xml</string>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSMicrophoneUsageDescription</key>
  <string>Brok Bot uses local on-device speech recognition for voice dictation.</string>
  <key>NSSpeechRecognitionUsageDescription</key>
  <string>Brok Bot uses on-device speech recognition for private $0 dictation.</string>
  <key>NSCalendarsFullAccessUsageDescription</key>
  <string>Brok Bot reads and updates Calendar events when explicitly enabled.</string>
  <key>NSRemindersFullAccessUsageDescription</key>
  <string>Brok Bot reads and creates Reminders when explicitly enabled.</string>
  <key>NSAppleEventsUsageDescription</key>
  <string>Brok Bot can interact with Mail and Messages when explicitly enabled.</string>
</dict>
</plist>
PLIST

if command -v codesign >/dev/null 2>&1; then
  SIGN_IDENTITY="${BROK_CODESIGN_IDENTITY:--}"
  codesign --force --deep --sign "$SIGN_IDENTITY" "$APP_DIR"
fi

python3 "$ROOT_DIR/scripts/verify_package.py" --app "$APP_DIR"

if [ "${BROK_CREATE_ZIP:-0}" = "1" ]; then
  ditto -c -k --sequesterRsrc --keepParent "$APP_DIR" "$DIST_DIR/Brok-${VERSION_STR}-macOS.zip"
  echo "Created $DIST_DIR/Brok-${VERSION_STR}-macOS.zip"
fi

echo "Built $APP_DIR successfully."
