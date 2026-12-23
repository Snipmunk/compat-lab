#!/usr/bin/env bash
# Installs the published package the way a person would, in the running desktop session, and records the access rights
# right afterwards (no setfacl, no groups: whatever the package brings).
set -euo pipefail
distro="$1"
dir="$(mktemp -d)"; chmod 755 "$dir"; cd "$dir"
curl -fsSL --retry 5 -o feed.json https://snipmunk.app/desktop/latest-download.json
case "$distro" in
  ubuntu*|debian*) key=linuxDeb ;;
  fedora|opensuse) key=linuxRpm ;;
  *) key=linuxAppImage ;;
esac
path=$(python3 -I -c 'import json,sys;d=json.load(open("feed.json"));print(d["files"][sys.argv[1]])' "$key")
sum=$(python3 -I -c 'import json,sys;d=json.load(open("feed.json"));print(d["sha256"][sys.argv[1]])' "$key")
file="${path##*/}"
curl -fsSL --retry 5 -o "$file" "https://snipmunk.app$path"
echo "$sum  $file" | sha256sum -c
chmod 644 "$file"
case "$key" in
  linuxDeb) sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -o Dpkg::Use-Pty=0 "./$file" 2>&1 | tail -15 ;;
  linuxRpm) if [ "$distro" = opensuse ]; then sudo zypper -n --no-gpg-checks install "./$file" 2>&1 | tail -15
            else sudo dnf install -y "./$file" 2>&1 | tail -15; fi ;;
  linuxAppImage) install -D -m 755 "$file" "$HOME/Applications/Snipmunk.AppImage" ;;
esac
echo "--- rights right after installing, same login:"
desk-session vm_app rights
