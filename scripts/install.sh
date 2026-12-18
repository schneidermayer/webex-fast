#!/bin/sh
set -eu

cd "$(dirname "$0")/.."

swift build -c release --product webex-fast
VERSION=$(.build/release/webex-fast --version)

for proc in webex-lite webex-fast; do
  pkill -x "$proc" 2>/dev/null || true
  i=0
  while pgrep -x "$proc" >/dev/null 2>&1 && [ "$i" -lt 20 ]; do
    sleep 0.1
    i=$((i + 1))
  done
done

rm -rf "$HOME/Applications/webex-lite.app"
APP_DIR="$HOME/Applications/webex-fast.app"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp Sources/WebexFast/AppIcon.icns "$APP_DIR/Contents/Resources/"
strip -x -o "$APP_DIR/Contents/MacOS/webex-fast" .build/release/webex-fast

cat > "$APP_DIR/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>webex-fast</string>
  <key>CFBundleDisplayName</key><string>webex-fast</string>
  <key>CFBundleExecutable</key><string>webex-fast</string>
  <key>CFBundleIconFile</key><string>AppIcon.icns</string>
  <!-- Keep bundle ID so existing Keychain token and mic/camera grants stay valid across the rename. -->
  <key>CFBundleIdentifier</key><string>com.schneidermayer.webex-lite</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSCameraUsageDescription</key><string>webex-fast uses the camera for video calls and meetings.</string>
  <!-- A thumbs-up in a work call should not set off fireworks. People can turn reactions on in Video Effects. -->
  <key>NSCameraReactionEffectGesturesEnabledDefault</key><false/>
  <key>NSMicrophoneUsageDescription</key><string>webex-fast uses the microphone for audio and video calls.</string>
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
