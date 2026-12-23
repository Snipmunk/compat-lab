#!/usr/bin/env bash
# Installs apps from f-droid.org on the desk's emulator: droid_install.sh PACKAGE [PACKAGE …]
set -euo pipefail
work="${RUNNER_TEMP:-/tmp}/desk/droid/apks"; mkdir -p "$work"
export PATH="$ANDROID_HOME/platform-tools:$PATH"
for name in "$@"; do
  info="$(curl -fsS --retry 5 "https://f-droid.org/api/v1/packages/$name")"
  # The suggested build first; apps with one APK per processor type need a neighbouring version code.
  codes="$(python3 -c 'import json,sys
d=json.load(sys.stdin); s=d["suggestedVersionCode"]; all=[p["versionCode"] for p in d["packages"]]
near=sorted((c for c in all if c!=s and abs(c-s)<20), key=lambda c: abs(c-s))
print(s,*near[:6])' <<<"$info")"
  done_=
  for code in $codes; do
    apk="$work/${name}_$code.apk"
    [ -f "$apk" ] || curl -fsS --retry 5 -o "$apk" "https://f-droid.org/repo/${name}_$code.apk" || continue
    if out="$(adb install -r -g "$apk" 2>&1)"; then echo "$name $code installed"; done_=1; break; fi
    echo "$out" | grep -q NO_MATCHING_ABIS || { echo "$out" >&2; exit 1; }
  done
  [ -n "$done_" ] || { echo "$name: no matching build" >&2; exit 1; }
done
