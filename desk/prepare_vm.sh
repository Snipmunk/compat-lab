#!/usr/bin/env bash
# Starts building the virtual machine in the background, so the control server is up at once and the build can be
# followed with: desk NAME run 'tail -30 vm.log' --shell host
set -euo pipefail
work="$RUNNER_TEMP/desk"
mkdir -p "$work/vm"
echo starting > "$work/vm/state"
env -u LAB_TOKEN nohup bash desk/vm_build.sh > "$work/vm.log" 2>&1 < /dev/null &
