#!/bin/bash
# Builds Heartbeat.app (and optionally a .dmg) from the Swift package.
#   Scripts/build-app.sh            -> build/Heartbeat.app
#   Scripts/build-app.sh --dmg      -> also build/Heartbeat-<version>.dmg
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)
APP=build/Heartbeat.app

# Universal binary (Apple silicon + Intel) unless HEARTBEAT_ARCH=native.
ARCHS=(--arch arm64 --arch x86_64)
[[ "${HEARTBEAT_ARCH:-}" == "native" ]] && ARCHS=()
swift build -c release "${ARCHS[@]}" --product HeartbeatApp
swift build -c release "${ARCHS[@]}" --product heartbeat
BIN=$(swift build -c release "${ARCHS[@]}" --show-bin-path)

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp "$BIN/HeartbeatApp" "$APP/Contents/MacOS/Heartbeat"
cp "$BIN/heartbeat" "$APP/Contents/Resources/heartbeat"
cp LICENSE "$APP/Contents/Resources/LICENSE"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# Ad-hoc signature: free, no Apple developer account. First launch needs right-click > Open.
codesign --force --sign - "$APP/Contents/Resources/heartbeat"
codesign --force --sign - "$APP"
echo "Built $APP ($VERSION)"

if [[ "${1:-}" == "--dmg" ]]; then
  DMG="build/Heartbeat-$VERSION.dmg"
  STAGE=$(mktemp -d)
  cp -R "$APP" "$STAGE/"
  ln -s /Applications "$STAGE/Applications"
  rm -f "$DMG"
  hdiutil create -volname "Heartbeat" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
  rm -rf "$STAGE"
  echo "Built $DMG"
fi
