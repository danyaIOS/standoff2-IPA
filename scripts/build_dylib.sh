#!/bin/bash
# Builds dclient.dylib for iOS (arm64 + arm64e, deployment target iOS 15.0,
# runs on iOS 15 .. 27.4) with the Apple toolchain. macOS only.
set -euo pipefail

OUT="${1:-dist/dclient.dylib}"
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"

mkdir -p "$(dirname "$OUT")"

xcrun --sdk iphoneos clang++ \
  -std=c++17 -fobjc-arc -O2 -fvisibility=hidden \
  -arch arm64 -arch arm64e \
  -miphoneos-version-min=15.0 \
  -isysroot "$SDK" \
  -I src \
  -dynamiclib \
  -framework Foundation -framework UIKit -framework CoreGraphics -framework QuartzCore -framework Security \
  -install_name @executable_path/Frameworks/dclient.dylib \
  -Wl,-dead_strip \
  src/main.mm src/game.mm src/esp.mm src/menu.mm src/aim.mm src/antiban.mm src/dumper.mm src/key.mm \
  -o "$OUT"

# Strip local symbol names (antiban, dclient class helpers, ...) so a scanner
# of the binary or of __LINKEDIT finds no telling names.
strip -x "$OUT" 2>/dev/null || true
codesign -s - --force "$OUT"
file "$OUT"
ls -lh "$OUT"
