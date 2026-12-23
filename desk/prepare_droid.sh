#!/usr/bin/env bash
# Android desk: starts the emulator set-up in the background so that the control server is reachable at once.
# DESK_ARGS = "<api> <default|google_apis|google_apis_playstore> <device>"   Progress: $RUNNER_TEMP/desk/droid.log
set -euo pipefail
work="$RUNNER_TEMP/desk/droid"; mkdir -p "$work"
echo booting > "$work/state"
here="$(cd "$(dirname "$0")" && pwd)"
env -u LAB_TOKEN setsid nohup bash "$here/droid_boot.sh" > "$RUNNER_TEMP/desk/droid.log" 2>&1 < /dev/null &
