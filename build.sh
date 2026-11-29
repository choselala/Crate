#!/bin/bash
# Builds Crate.app into ./build
set -euo pipefail
cd "$(dirname "$0")"

# A running copy keeps its old code even after the bundle is replaced, so quit it first.
if pgrep -x Crate >/dev/null; then
  echo "▸ Quitting the running Crate…"
  osascript -e 'quit app "Crate"' >/dev/null 2>&1 || true
  sleep 1
  pkill -x Crate 2>/dev/null || true
fi

echo "▸ Compiling (release)…"
swift build -c release
BIN="$(swift build -c release --show-bin-path)"

APP="build/Crate.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/Crate" "$APP/Contents/MacOS/Crate"
cp Support/Info.plist "$APP/Contents/Info.plist"
BUILD_STAMP="$(date +%Y%m%d.%H%M)"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_STAMP" "$APP/Contents/Info.plist"
echo "→ version $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist") build $BUILD_STAMP"
codesign --force --deep --sign - "$APP" >/dev/null

echo "✓ build/Crate.app"
open "$APP"
