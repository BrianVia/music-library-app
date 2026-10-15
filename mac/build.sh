#!/bin/bash
# Build Crate.app with Command Line Tools only (no Xcode). Run on a Mac: ./build.sh [--install]
set -euo pipefail
cd "$(dirname "$0")"
# SDK 27 turns @State into a macro whose plugin only ships with Xcode; 26.x keeps it a property wrapper.
SDK=$(ls -d /Library/Developer/CommandLineTools/SDKs/MacOSX26*.sdk 2>/dev/null | sort -V | tail -1)
export SDKROOT="${SDK:-$(xcrun --show-sdk-path)}"
swift build -c release --arch arm64
APP=build/Crate.app
rm -rf "$APP" && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build -c release --arch arm64 --show-bin-path)/Crate" "$APP/Contents/MacOS/Crate"
cp Info.plist "$APP/Contents/Info.plist"
if [ -f icon.png ]; then
  ICONSET=build/AppIcon.iconset; rm -rf "$ICONSET"; mkdir -p "$ICONSET"
  for s in 16 32 128 256 512; do
    sips -z $s $s icon.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
    sips -z $((s*2)) $((s*2)) icon.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
fi
codesign --force --sign - "$APP"   # ad-hoc: runs on this Mac; no Apple developer account needed
if [ "${1:-}" = "--install" ]; then
  DEST="${INSTALL_DIR:-$HOME/Applications}"   # the MacBook uses INSTALL_DIR=/Applications
  pkill -x Crate || true
  rm -rf "$DEST/Crate.app" && mkdir -p "$DEST" && cp -R "$APP" "$DEST/"
  echo "Installed $DEST/Crate.app"
fi
echo "Built $APP"
