#!/bin/bash
# Sets this Mac up to publish Crate's releases (see tools/release.sh). Needs Xcode and a signed-in `gh`.
#   tools/install-releaser.sh           install or refresh
#   tools/install-releaser.sh remove    stop and remove
# Release now: launchctl kickstart gui/$(id -u)/local.crate.releaser     Log: ~/Library/Logs/crate-releaser.log
set -euo pipefail
LABEL=local.crate.releaser
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
ROOT="$HOME/Library/Application Support/crate-release"
LOG="$HOME/Library/Logs/crate-releaser.log"
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
if [ "${1:-}" = remove ]; then rm -f "$PLIST"; echo "removed (the clone stays in $ROOT)"; exit 0; fi

mkdir -p "$ROOT" "$HOME/Library/LaunchAgents"
[ -d "$ROOT/src/.git" ] || git clone -q https://github.com/choselala/Crate.git "$ROOT/src"
cat > "$PLIST" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array><string>/bin/bash</string><string>-c</string>
  <string>cd "$ROOT/src" &amp;&amp; /usr/bin/git fetch -q --tags origin main &amp;&amp; /usr/bin/git reset -q --hard origin/main &amp;&amp; exec tools/release.sh</string></array>
  <key>RunAtLoad</key><true/>
  <key>StartInterval</key><integer>300</integer>
  <key>Nice</key><integer>10</integer>
  <key>StandardOutPath</key><string>$LOG</string>
  <key>StandardErrorPath</key><string>$LOG</string>
</dict>
</plist>
P
plutil -lint -s "$PLIST"
launchctl bootstrap "gui/$(id -u)" "$PLIST"
echo "installed: checks every 5 minutes, log in $LOG"
