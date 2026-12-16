#!/bin/sh
# Runs every test on this Mac. The app tests run as a Mac app, so no simulator is needed.
# Fails if any single test takes longer than 3 seconds.
set -e
cd "$(dirname "$0")/.."
log=$(mktemp)
trap 'rm -f "$log"' EXIT

run() {
  echo "$1"; shift
  "$@" > "$log" 2>&1 || { grep -E 'error:|✘|failed' "$log" | grep -v '^20' | sort -u; exit 1; }
  grep -E '✔ Test run' "$log" || { echo "No tests ran"; exit 1; }
  slow=$(sed -nE 's/.*✔ Test (.*) passed after ([0-9.]+) seconds.*/\2 \1/p' "$log" | grep -v 'run with' | awk '$1 > 3')
  [ -z "$slow" ] || { echo "Too slow (seconds, test):"; echo "$slow"; exit 1; }
}

xcodegen generate -q --spec project-tests.yml
run "Package tests" swift test --package-path ListenKit
run "App tests" xcodebuild test -project ReadioTests.xcodeproj -scheme Readio \
  -destination 'platform=macOS,variant=Mac Catalyst' -derivedDataPath DerivedData/tests \
  CODE_SIGNING_ALLOWED=NO
