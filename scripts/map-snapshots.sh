#!/bin/bash
# Renders the map scenes offscreen through the OrgSceneTests and saves PNGs to .superpowers/maps for a human to read.
# Usage: scripts/map-snapshots.sh
set -euo pipefail
cd "$(dirname "$0")/.."

mkdir -p .superpowers/maps
# A hard deadline on the whole test process tree (scripts/deadline.sh; `timeout` misses swift test's helper).
BRAHMA_MAP_SNAPSHOT_DIR="$PWD/.superpowers/maps" DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  scripts/deadline.sh 900 -- swift test --filter OrgSceneTests
echo
echo "map snapshots:"
ls -1 .superpowers/maps/*.png 2>/dev/null || echo "(none written: no Metal device?)"
