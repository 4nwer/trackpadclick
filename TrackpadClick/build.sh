#!/bin/bash
# Builds TrackpadClick.app (universal: Apple Silicon + Intel) next to this script.
set -e
cd "$(dirname "$0")"
APP=TrackpadClick.app
rm -rf "$APP" build && mkdir -p build "$APP/Contents/MacOS"
swiftc -Osize -target arm64-apple-macos11.0  main.swift -o build/arm64
swiftc -Osize -target x86_64-apple-macos11.0 main.swift -o build/x86_64
lipo -create build/arm64 build/x86_64 -output "$APP/Contents/MacOS/TrackpadClick"
cp Info.plist "$APP/Contents/Info.plist"
# App icon: turn icon/icon_1024.png into AppIcon.icns with macOS's own tools.
mkdir -p "$APP/Contents/Resources" build/AppIcon.iconset
for s in 16 32 128 256 512; do
  sips -z $s $s icon/icon_1024.png --out build/AppIcon.iconset/icon_${s}x${s}.png >/dev/null
  sips -z $((s*2)) $((s*2)) icon/icon_1024.png --out build/AppIcon.iconset/icon_${s}x${s}@2x.png >/dev/null
done
iconutil -c icns build/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
codesign --force --deep --sign - "$APP"
rm -rf build
echo "Built $APP"
