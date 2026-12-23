#!/bin/bash
# Builds and publishes a release when main has code the latest release doesn't (docs, tools and workflow changes don't count).
# Run every 5 minutes on the owner's always-on Mac by a LaunchAgent (tools/install-releaser.sh), in a clone of its
# own that always equals GitHub's main. Only what is already on main is ever built: never pull requests.
#   DRY_RUN=1 tools/release.sh   builds and checks, publishes nothing.
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"
[ -d /Applications/Xcode.app ] && export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
REPO=choselala/Crate
TRIES=../failed-tries            # "<commit> <count>": a commit that won't build isn't retried forever

say() { echo "$(date '+%F %T') $*"; }
status() { # shows a green or red mark beside the commit on GitHub
  [ -n "${DRY_RUN:-}" ] || gh api -X POST "repos/$REPO/statuses/$SHA" -f state="$1" -f context="Release build" -f description="$2" >/dev/null || true
}

main() {
  SHA="$(git rev-parse HEAD)"
  local last build ver notes subjects n=0
  last="$(git tag -l 'v[0-9]*' --sort=-v:refname | head -1)"
  local code=(-- . ':(exclude,glob)**/*.md' ':(exclude).maintenance' ':(exclude)tools' ':(exclude).github')
  if git diff --quiet "$last" HEAD "${code[@]}"; then return 0; fi

  [ -f "$TRIES" ] && read -r was count < "$TRIES" && [ "$was" = "$SHA" ] && n="$count"
  [ "$n" -lt 3 ] || return 0
  echo "$SHA $((n + 1))" > "$TRIES"
  trap 'say "FAILED ${SHA:0:7} (try $((n + 1)) of 3): see build.log"; status failure "Try $((n + 1)) of 3 failed on the release Mac"' ERR
  set -E

  build="$(git rev-list --count HEAD)"
  say "building ${SHA:0:7} as build $build (last release $last)"
  # Ad-hoc signed on purpose: a developer certificate contains the owner's email address, and releases are public.
  CI=true CRATE_BUILD="$build" SIGN_ID=- ./build.sh > ../build.log 2>&1
  codesign --verify --deep --strict build/Crate.app
  ver="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' build/Crate.app/Contents/Info.plist)"
  rm -f build/Crate.zip
  ditto -c -k --keepParent build/Crate.app build/Crate.zip

  # One commit: its message is the release note. Several: their first lines, newest first.
  subjects="$(git log --format='- %s' "$last..HEAD" "${code[@]}")"
  if [ "$(wc -l <<< "$subjects")" -gt 1 ]; then notes="$subjects"
  else notes="$(git log -1 --format=%B "$last..HEAD" "${code[@]}" | grep -v -E '^(Co-Authored-By|Claude-Session):' | head -20)"; fi

  if [ -n "${DRY_RUN:-}" ]; then say "dry run: would publish v$ver"; echo "$notes"; rm -f "$TRIES"; return 0; fi
  gh release create "v$ver" build/Crate.zip -R "$REPO" --target "$SHA" --latest --title "Crate $ver" --notes "$notes"
  trap - ERR
  rm -f "$TRIES"
  status success "Released as $ver"
  say "released v$ver"
  # Optional, outside the repo: tells the owner's other Macs to look for the update now instead of within 5 minutes.
  if [ -f ../after-release.sh ]; then bash ../after-release.sh || say "after-release.sh failed"; fi
}
main "$@"; tools/check-branches.sh; exit
