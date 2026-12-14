#!/bin/sh
set -eu

cd "$(dirname "$0")/.."

RAW_TAG=$(git describe --tags --abbrev=0 2>/dev/null || true)
if [ -n "$RAW_TAG" ]; then
  TAG="${RAW_TAG#v}"
  COUNT=$(git rev-list "${RAW_TAG}..HEAD" --count)
else
  TAG="0.1"
  COUNT=$(git rev-list --count HEAD 2>/dev/null || echo "0")
fi
VERSION="${TAG}-${COUNT}"

swift build -c release --product webex-lite

pkill -x webex-lite 2>/dev/null || true
i=0
while pgrep -x webex-lite >/dev/null 2>&1 && [ "$i" -lt 20 ]; do
  sleep 0.1
  i=$((i + 1))
done

APP_DIR="$HOME/Applications/webex-lite.app"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp Sources/WebexLite/AppIcon.icns "$APP_DIR/Contents/Resources/"
cp -f ".build/release/webex-lite" "$APP_DIR/Contents/MacOS/webex-lite"

cat > "$APP_DIR/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>webex-lite</string>
  <key>CFBundleDisplayName</key><string>webex-lite</string>
  <key>CFBundleExecutable</key><string>webex-lite</string>
  <key>CFBundleIconFile</key><string>AppIcon.icns</string>
  <key>CFBundleIdentifier</key><string>com.schneidermayer.webex-lite</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSCameraUsageDescription</key><string>webex-lite uses the camera for video calls and meetings.</string>
  <key>NSMicrophoneUsageDescription</key><string>webex-lite uses the microphone for audio and video calls.</string>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP_DIR"
open -g "$APP_DIR"
echo "Installed and launched $APP_DIR (version $VERSION)"
