#!/bin/bash
# Copies the shared code Crate uses out of the private AdonisKit package into Vendor/AdonisKit.
# Crate is public and built by GitHub Actions, which can't fetch a private package, so it carries a copy.
# Never edit the copy: change the package, then run this again.
#
#   tools/sync-adoniskit.sh <tag or commit>          copy from that version
#   tools/sync-adoniskit.sh --check                  compare the copy with the version it came from
#
# ADONIS_REPO points at the package checkout (default ~/Developer/Adonis).
set -euo pipefail
cd "$(dirname "$0")/.."
REPO="${ADONIS_REPO:-$HOME/Developer/Adonis}"
DEST=Vendor/AdonisKit
FILES="AppError AppLog JSONValue Keychain KeysFile Paths PoliteNet SettingsKit"
# Everything here becomes public. Stop at personal details; reword them in the package.
PRIVATE='/Users/|/Volumes/|Adam|\b[Mm][145]\b|\b(10|192\.168|172)\.[0-9]+\.[0-9]+|@[a-z]+\.(com|ca)|ghp_|sk-[A-Za-z0-9]'

[ $# -eq 1 ] || { sed -n 2,10p "$0"; exit 2; }
CHECK=""; REF="$1"
if [ "$1" = "--check" ]; then CHECK=1; REF="$(sed -n 's/^commit: //p' "$DEST/SOURCE.txt")"; fi
SHA="$(git -C "$REPO" rev-parse --verify "$REF^{commit}")"

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
for f in $FILES; do git -C "$REPO" show "$SHA:Sources/AdonisKit/$f.swift" > "$TMP/$f.swift"; done
if grep -nE "$PRIVATE" "$TMP"/*.swift; then echo "✗ Personal details above. Reword them in the package first."; exit 1; fi

if [ -n "$CHECK" ]; then
  diff -r -x SOURCE.txt "$TMP" "$DEST" && echo "✓ Vendor/AdonisKit matches $SHA"
  exit
fi
mkdir -p "$DEST"
rm -f "$DEST"/*.swift
cp "$TMP"/*.swift "$DEST/"
cat > "$DEST/SOURCE.txt" <<T
Copied from the private AdonisKit package by tools/sync-adoniskit.sh. Do not edit these files here.
version: $(git -C "$REPO" describe --tags "$SHA")
commit: $SHA
T
echo "✓ $(sed -n 's/^version: //p' "$DEST/SOURCE.txt") → $DEST"
