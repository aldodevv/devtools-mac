#!/bin/bash
# Builds build/DevTools.app. Pass "install" to move it to /Applications.
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/env.sh
swift build -c release
BIN=$(swift build -c release --show-bin-path)
APP=build/DevTools.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Library/LaunchDaemons" "$APP/Contents/Frameworks"
cp "$BIN/DevTools" "$BIN/FanHelper" "$APP/Contents/MacOS/"
strip -x "$APP/Contents/MacOS/DevTools" "$APP/Contents/MacOS/FanHelper"
# arm64e as well: /usr/bin/perl loads this library, and Apple's own programs run as arm64e.
if [ Sources/NowPlayingHelper/nowplaying.m -nt build/NowPlaying.dylib ]; then
  xcrun clang -dynamiclib -fobjc-arc -fvisibility=hidden -Os -arch arm64 -arch arm64e -mmacosx-version-min=26.0 -framework Foundation -framework ImageIO -framework CoreGraphics -framework CoreFoundation \
    Sources/NowPlayingHelper/nowplaying.m -o build/NowPlaying.dylib
fi
cp build/NowPlaying.dylib "$APP/Contents/Frameworks/"
cp Resources/Info.plist "$APP/Contents/"
cp Resources/com.aldodevv.devtools.fan.plist "$APP/Contents/Library/LaunchDaemons/"
if [ scripts/icon.swift -nt build/AppIcon.icns ] || [ Sources/DevToolsCore/ToolMark.swift -nt build/AppIcon.icns ]; then
  cat Sources/DevToolsCore/ToolMark.swift scripts/icon.swift > build/make-icon.swift
  swift build/make-icon.swift build/AppIcon.iconset
  iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns
fi
cp build/AppIcon.icns "$APP/Contents/Resources/"
# A real certificate keeps macOS permissions between builds, and the fan helper requires one.
ID=${SIGN_ID:-$(security find-identity -v -p codesigning | grep "Apple Development" | grep -v REVOKED | awk 'NR==1{print $2}')}
[ -n "$ID" ] || { echo "No Apple Development certificate: signing ad hoc, fan control will not work."; ID=-; }
codesign --force --options runtime --timestamp=none -i com.aldodevv.devtools.nowplaying -s "$ID" "$APP/Contents/Frameworks/NowPlaying.dylib"
codesign --force --options runtime --timestamp=none -i com.aldodevv.devtools.fan -s "$ID" "$APP/Contents/MacOS/FanHelper"
codesign --force --options runtime --timestamp=none --entitlements Resources/DevTools.entitlements -s "$ID" "$APP"
codesign --verify --strict --deep "$APP"
echo "Built $APP ($(du -sh "$APP" | cut -f1))"
if [ "${1:-}" = install ]; then
  osascript -e 'tell application id "com.aldodevv.devtools" to quit' >/dev/null 2>&1 || true
  rm -rf /Applications/DevTools.app && mv "$APP" /Applications/ && open /Applications/DevTools.app
  echo "Installed in /Applications"
fi
