#!/usr/bin/env bash
# Builds the helper APK with the SDK's own tools (no Gradle): build.sh OUTPUT.apk
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; out="$(realpath "$1")"
tmp="$(mktemp -d)"
jar="$(ls -d "$ANDROID_HOME"/platforms/android-*/android.jar | sort -V | tail -1)"
tools="$(ls -d "$ANDROID_HOME"/build-tools/* | sort -V | tail -1)"
javac -nowarn -source 8 -target 8 -classpath "$jar" -d "$tmp/classes" "$here"/*.java 2>&1 | grep -v '^warning' || true
"$tools/d8" --min-api 29 --lib "$jar" --output "$tmp" $(find "$tmp/classes" -name '*.class')
"$tools/aapt2" link -I "$jar" --manifest "$here/AndroidManifest.xml" -o "$tmp/base.apk"
(cd "$tmp" && zip -q base.apk classes.dex)
"$tools/zipalign" -f 4 "$tmp/base.apk" "$tmp/aligned.apk"
keytool -genkeypair -keystore "$tmp/key.jks" -storepass android -keypass android -alias key \
  -keyalg RSA -keysize 2048 -validity 30 -dname CN=desk >/dev/null 2>&1
"$tools/apksigner" sign --ks "$tmp/key.jks" --ks-pass pass:android --out "$out" "$tmp/aligned.apk"
rm -rf "$tmp"
