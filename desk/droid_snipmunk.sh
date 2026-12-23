#!/usr/bin/env bash
# Installs an app bundle as universal APK (throw-away key made here): droid_snipmunk.sh APP.aab
# Then droid_setup.py switches the accessibility service on, clicks through the introduction and imports templates.
set -euo pipefail
aab="$(realpath "$1")"; work="$RUNNER_TEMP/desk/droid"; mkdir -p "$work"
export PATH="$ANDROID_HOME/platform-tools:$PATH"
tool="$work/bundletool.jar"
[ -f "$tool" ] || curl -fsSL --retry 5 -o "$tool" https://github.com/google/bundletool/releases/download/1.18.1/bundletool-all-1.18.1.jar
rm -f "$work/app.apks"
[ -f "$work/key.jks" ] || keytool -genkeypair -keystore "$work/key.jks" -storepass android -keypass android -alias key \
  -keyalg RSA -keysize 2048 -validity 30 -dname CN=desk >/dev/null 2>&1
java -jar "$tool" build-apks --mode=universal --bundle="$aab" --output="$work/app.apks" \
  --ks="$work/key.jks" --ks-pass=pass:android --ks-key-alias=key --key-pass=pass:android
unzip -o -q "$work/app.apks" universal.apk -d "$work"
adb install -r "$work/universal.apk"
