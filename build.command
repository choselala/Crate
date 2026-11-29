#!/bin/bash
# Double-click (or open from Finder) to rebuild Crate. Output also goes to build.log.
cd "$(dirname "$0")"
{ echo "=== $(date) ==="; xcode-select -p; swift --version 2>&1 | head -2; ./build.sh; echo "EXIT $?"; } 2>&1 | tee build.log
