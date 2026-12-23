#!/usr/bin/env bash
# Installs the system image, boots one emulator and starts the on-device helper. Run by prepare_droid.sh.
set -euo pipefail
work="$RUNNER_TEMP/desk/droid"; here="$(cd "$(dirname "$0")" && pwd)"
read -r api tag device <<<"${DESK_ARGS:-35 google_apis pixel_7}"
api="${api:-35}"; tag="${tag:-google_apis}"; device="${device:-pixel_7}"
export PATH="$ANDROID_HOME/platform-tools:$ANDROID_HOME/emulator:$ANDROID_HOME/cmdline-tools/latest/bin:$PATH"
export ANDROID_AVD_HOME="$work/avd"; mkdir -p "$ANDROID_AVD_HOME"
started=$(date +%s)
step() { echo "[$(( $(date +%s) - started )) s] $*"; echo "$*" > "$work/state"; }
trap 'echo failed > "$work/state"' ERR

step "downloading system image $api $tag"
{ yes | sdkmanager --licenses >/dev/null 2>&1; } || true
sdkmanager --install platform-tools emulator "system-images;android-$api;$tag;x86_64" | grep -v '^\[' || true
step "creating virtual device"
echo no | avdmanager create avd --force -n desk -k "system-images;android-$api;$tag;x86_64" -d "$device" >/dev/null
ini="$ANDROID_AVD_HOME/desk.avd/config.ini"
sed -i '/^hw.keyboard=/d;/^disk.dataPartition.size=/d;/^hw.ramSize=/d;/^vm.heapSize=/d' "$ini"
printf 'hw.keyboard=no\ndisk.dataPartition.size=8G\nhw.ramSize=4096\nvm.heapSize=512\n' >> "$ini"
step "booting"
setsid nohup emulator -avd desk -no-window -no-audio -no-boot-anim -no-snapshot -gpu swiftshader_indirect -accel on \
  -cores 4 -camera-back none -camera-front none -no-metrics > "$work/emulator.log" 2>&1 < /dev/null &
timeout 600 adb wait-for-device
for _ in $(seq 600); do
  [ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" != 1 ] || break
  sleep 1
done
[ "$(adb shell getprop sys.boot_completed | tr -d '\r')" = 1 ]
step "settling"
for _ in $(seq 120); do adb shell cmd package list packages >/dev/null 2>&1 && break; sleep 1; done
adb shell 'settings put global window_animation_scale 0; settings put global transition_animation_scale 0;
  settings put global animator_duration_scale 0; settings put system screen_off_timeout 2147483647; svc power stayon true;
  settings put secure show_ime_with_hard_keyboard 1; settings put secure stylus_handwriting_enabled 0;
  settings put global package_verifier_user_consent -1; settings put global verifier_verify_adb_installs 0;
  wm dismiss-keyguard; input keyevent 82'
step "building helper"
bash "$here/droidhelper/build.sh" "$work/helper.apk"
adb install -r -g "$work/helper.apk" >/dev/null
step "starting helper"
setsid nohup adb shell am instrument -w lab.desk/.Helper > "$work/helper.log" 2>&1 < /dev/null &
adb forward tcp:8766 localabstract:labdesk >/dev/null
step ready
