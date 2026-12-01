#!/bin/bash
# The iPhone Duo's inner display, for the App Store set.
#
# fastlane snapshot restarts the simulator, and a restarted Duo is folded,
# so it can only ever capture the outer display (fastlane ios duo). This
# runs the same UI test with xcodebuild on a simulator that is already
# booted and already open, which nothing here restarts.
#
# Before running: boot the iPhone Duo in Device Hub, press Open, and leave
# it on its side (how it opens). Run `fastlane ios screenshots` and
# `fastlane ios duo` first; this adds to fastlane/raw_screenshots.
#
# Usage: scripts/duo_inner_screenshots.sh [locale ...]   (default: all seven)
set -euo pipefail
cd "$(dirname "$0")/.."

if [ "$#" -gt 0 ]; then LOCALES=("$@"); else LOCALES=(en-US de-DE es-ES fr-FR pt-BR ru zh-Hans); fi

SIM="${DUO_SIM:-$(xcrun simctl list devices booted | sed -n 's/.*iPhone Duo (\([0-9A-F-]*\)).*/\1/p' | head -1)}"
if [ -z "$SIM" ]; then
  echo "No booted iPhone Duo. Boot it in Device Hub, press Open, and run again." >&2
  exit 1
fi

CACHE="$HOME/Library/Caches/tools.fastlane"
SHOTS="$CACHE/screenshots"
DERIVED="${TMPDIR:-/tmp}/passpony-duo-inner"
mkdir -p "$SHOTS"

# What SnapshotHelper reads: the language per run, no locale file (it
# derives one from the language), and no extra launch arguments (the test
# adds -seedDemoStore itself).
rm -f "$CACHE/locale.txt"
: > "$CACHE/snapshot-launch_arguments.txt"

# The Snapfile's override_status_bar(true), by hand.
xcrun simctl status_bar "$SIM" override --time 9:41 --dataNetwork wifi --wifiMode active --wifiBars 3 \
  --cellularMode active --cellularBars 4 --batteryState charged --batteryLevel 100
trap 'xcrun simctl status_bar "$SIM" clear' EXIT

echo "Building for the Duo ($SIM)"
xcodebuild build-for-testing -project PassPony.xcodeproj -scheme PassPonySnapshots \
  -destination "id=$SIM" -derivedDataPath "$DERIVED" -quiet

for loc in "${LOCALES[@]}"; do
  echo "== $loc"
  printf '%s' "$loc" > "$CACHE/language.txt"
  rm -f "$SHOTS"/*.png
  xcodebuild test-without-building -project PassPony.xcodeproj -scheme PassPonySnapshots \
    -destination "id=$SIM" -derivedDataPath "$DERIVED" -parallel-testing-enabled NO \
    -only-testing:PassPonyUITests/SnapshotTests -quiet
  mkdir -p "fastlane/raw_screenshots/$loc"
  count=0
  for f in "$SHOTS"/iPhone\ Duo-*.png; do
    [ -e "$f" ] || continue
    name="${f##*/iPhone Duo-}"
    width=$(sips -g pixelWidth "$f" | awk '/pixelWidth/ {print $2}')
    height=$(sips -g pixelHeight "$f" | awk '/pixelHeight/ {print $2}')
    # The inner display comes back a pixel short each way (2852x2006); the
    # framer writes Apple's exact size. Anything near the outer display's
    # 1398x2034 means the phone was folded.
    long=$width; short=$height
    if [ "$height" -gt "$width" ]; then long=$height; short=$width; fi
    if [ "$long" -lt 2850 ] || [ "$short" -lt 2005 ]; then
      echo "  $name is ${width}x${height}, not the inner display (2853x2007). Press Open in Device Hub, check the app is on the big screen, and run again." >&2
      exit 1
    fi
    # The capture is of the panel as it is built, upright; the phone opens
    # on its side, so turn it to how it is held.
    if [ "$height" -gt "$width" ]; then
      sips -r 90 "$f" >/dev/null
      echo "  $name ${height}x${width} (turned)"
    else
      echo "  $name ${width}x${height}"
    fi
    mv "$f" "fastlane/raw_screenshots/$loc/iPhone Duo inner-$name"
    count=$((count + 1))
  done
  if [ "$count" -eq 0 ]; then
    echo "  no captures for $loc" >&2
    exit 1
  fi
  echo "  $count captures"
done

echo "Done. Frame with: bundle exec fastlane ios frame"
