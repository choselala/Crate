#!/bin/bash
# Builds new auto/** branches (scheduled improvements) and marks the commit green or red on GitHub, where the scheduled
# run reads the result before it moves main. Called by tools/release.sh on the always-on Mac; publishes nothing.
# Only auto/** in this repo, which takes push access: never pull requests or forks.
#   DRY_RUN=1 tools/check-branches.sh   builds, tells GitHub nothing.
set -uo pipefail
cd "$(dirname "$0")/.."
REPO=choselala/Crate
WORK="$(cd .. && pwd)/check"       # its own checkout, so the release clone stays on main
DONE=../checked-commits            # each commit is built once
touch "$DONE"

mark() { # state, text
  [ -n "${DRY_RUN:-}" ] || gh api -X POST "repos/$REPO/statuses/$sha" -f state="$1" -f context="Build check" -f description="$2" >/dev/null || true
}

git fetch -q --prune origin '+refs/heads/auto/*:refs/remotes/origin/auto/*' || exit 0
oldest=$(($(date +%s) - 2 * 86400))
git for-each-ref --format='%(objectname) %(committerdate:unix) %(refname:short)' refs/remotes/origin/auto | while read -r sha when name; do
  [ "$when" -ge "$oldest" ] || continue
  grep -q "$sha" "$DONE" && continue
  git merge-base --is-ancestor "$sha" origin/main && continue
  [ -e "$WORK/.git" ] || { git worktree prune; git worktree add -q --detach "$WORK" "$sha" || exit 1; }
  git -C "$WORK" checkout -q --force --detach "$sha" || exit 1
  mark pending "Building on the release Mac"
  if (cd "$WORK" && CI=true CRATE_BUILD="$(git rev-list --count HEAD)" SIGN_ID=- ./build.sh && codesign --verify --deep --strict build/Crate.app) > ../check.log 2>&1 < /dev/null
  then state=success text="Builds"
  else state=failure
    # Swift colours its output, so the colour codes come off first. The place and the message can be on separate lines.
    plain="$(sed $'s/\x1b\\[[0-9;]*m//g' ../check.log)"
    text="$(grep -m1 -oE '[A-Za-z0-9_+]+\.swift:[0-9]+:[0-9]+: error: .*' <<< "$plain")"
    [ -n "$text" ] || text="$(grep -m1 -oE '[A-Za-z0-9_+]+\.swift:[0-9]+:[0-9]+' <<< "$plain") $(grep -m1 -oE 'error: .*' <<< "$plain")"
    text="$(cut -c1-130 <<< "$text")"; [ "$text" != " " ] || text=""
    text="${text:-Build failed: see check.log on the release Mac}"
  fi
  echo "$sha" >> "$DONE"
  mark "$state" "$text"
  echo "$(date '+%F %T') checked $name ${sha:0:7}: $state ($text)"
done
