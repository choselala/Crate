#!/bin/bash
# Builds Crate.app into ./build
#   Local:  ./build.sh  (or double-click build.command) — quits the running copy, rebuilds, reopens.
#   CI:     CI=true CRATE_BUILD=<run number> ./build.sh — versioned release build, nothing opened.
set -euo pipefail
# Sign with the stable local certificate when this Mac has it, so Keychain "Always Allow"
# survives rebuilds (ad-hoc signatures change every build). Falls back to ad-hoc (e.g. CI).
SIGN_ID="-"
case "$(security find-identity -p codesigning 2>/dev/null)" in *'"Local Code Signing"'*) SIGN_ID="Local Code Signing";; esac
cd "$(dirname "$0")"

if [ "${CI:-}" != "true" ] && pgrep -x Crate >/dev/null; then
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

# Release builds are numbered by CI (0.1.<n>, build <n>); local builds are build 0, so any release counts as newer.
BUILD="${CRATE_BUILD:-0}"
BASE="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Support/Info.plist)"
if [ "$BUILD" != "0" ]; then VERSION="$BASE.$BUILD"; else VERSION="$BASE-dev"; fi
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"
echo "→ version $VERSION (build $BUILD)"
codesign --force --deep --sign "$SIGN_ID" "$APP" >/dev/null

echo "✓ build/Crate.app"
[ "${CI:-}" = "true" ] || open "$APP"
