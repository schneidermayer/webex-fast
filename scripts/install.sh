#!/bin/sh
set -eu

cd "$(dirname "$0")/.."

swift build -c release --product webex-lite
VERSION=$(.build/release/webex-lite --version)

pkill -x webex-lite 2>/dev/null || true
i=0
while pgrep -x webex-lite >/dev/null 2>&1 && [ "$i" -lt 20 ]; do
  sleep 0.1
  i=$((i + 1))
done

APP_DIR="$HOME/Applications/webex-lite.app"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp Sources/WebexLite/AppIcon.icns "$APP_DIR/Contents/Resources/"
strip -x -o "$APP_DIR/Contents/MacOS/webex-lite" .build/release/webex-lite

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

# A stable identity keeps Keychain, microphone and camera permissions across installs.
IDENTITIES=$(security find-identity -v -p codesigning)
IDENTITY=$(echo "$IDENTITIES" | awk '/Developer ID Application/ { print $2; exit }')
[ -n "$IDENTITY" ] || IDENTITY=$(echo "$IDENTITIES" | awk '/Apple Development/ { print $2; exit }')
codesign --force --timestamp=none --sign "${IDENTITY:--}" "$APP_DIR"
touch "$APP_DIR"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
if [ -x "$LSREGISTER" ]; then
  "$LSREGISTER" -f "$APP_DIR" || echo "Could not refresh app registration" >&2
fi
open -g "$APP_DIR"
echo "Installed and launched $APP_DIR (version $VERSION)"
