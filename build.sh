#!/bin/bash
# Builds Crate.app into ./build
#   Local:  ./build.sh  (or double-click build.command) — quits the running copy, rebuilds, reopens.
#   CI:     CI=true CRATE_BUILD=<commit count> ./build.sh — versioned release build, nothing opened.
set -euo pipefail
# Sign with this Mac's Apple Development identity so Keychain "Always Allow" and Little Snitch
# rules survive rebuilds: ad-hoc and self-signed builds are tied to each build's cdhash, a Team ID
# is not. Falls back to ad-hoc when there's no such identity (e.g. CI).
# SIGN_ID=- asks for ad-hoc: public releases, because the certificate contains an email address.
if [ -z "${SIGN_ID:-}" ]; then
  SIGN_ID="-"
  DEV_ID="$(security find-identity -v -p codesigning 2>/dev/null | awk '/"Apple Development:/{print $2; exit}' || true)"
  if [ -n "$DEV_ID" ]; then SIGN_ID="$DEV_ID"; fi
fi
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

# Release builds are numbered by commit count (0.4.<n>, build <n>); local builds are build 0, so any release counts as newer.
BUILD="${CRATE_BUILD:-0}"
BASE="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Support/Info.plist)"
if [ "$BUILD" != "0" ]; then VERSION="$BASE.$BUILD"; else VERSION="$BASE-dev"; fi
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"
echo "→ version $VERSION (build $BUILD)"
# App icon (from the Adonis repo, icons/final). AppIcon.icns shows on every macOS; compiling AppIcon.icon
# (needs Xcode 26 or later) adds the glass look with dark and tinted modes. If that step fails, the .icns is used.
# actool needs full paths: it resolves relative ones against its own background helper's folder.
mkdir -p "$APP/Contents/Resources"
RES="$(cd "$APP/Contents/Resources" && pwd)"
if [ -d Support/AppIcon.icon ] && xcrun actool "$PWD/Support/AppIcon.icon" --compile "$RES" --app-icon AppIcon \
     --include-all-app-icons --platform macosx --target-device mac --minimum-deployment-target 14.0 \
     --output-partial-info-plist "$(mktemp -d)/icon.plist" --output-format human-readable-text >/dev/null 2>&1 \
   && [ -f "$RES/Assets.car" ]; then
  /usr/libexec/PlistBuddy -c "Add :CFBundleIconName string AppIcon" "$APP/Contents/Info.plist"
else
  rm -f "$RES/Assets.car"
fi
if [ -f Support/AppIcon.icns ]; then
  cp Support/AppIcon.icns "$RES/AppIcon.icns"
  /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$APP/Contents/Info.plist"
fi
codesign --force --deep --sign "$SIGN_ID" "$APP" >/dev/null

echo "✓ build/Crate.app"
[ "${CI:-}" = "true" ] || open "$APP"
