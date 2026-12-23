#!/usr/bin/env bash
# Starts the control server and the tunnel on a macOS or Linux runner; leaves the address in url.txt.
set -euo pipefail
work="$RUNNER_TEMP/desk"; mkdir -p "$work"
python3 -m venv "$work/venv"
"$work/venv/bin/pip" install --quiet --disable-pip-version-check pillow
kind="${DESK_KIND:-auto}"

if [ "$(uname)" = Darwin ]; then
  export DESK_HELPER="$work/macdesk"
  swiftc -O -o "$DESK_HELPER" desk/macdesk.swift
  # GitHub's macOS images allow writing the privacy database; on a user's Mac these are the switches the person sets.
  grant() { # service client client_type
    for db in "/Library/Application Support/com.apple.TCC/TCC.db" "$HOME/Library/Application Support/com.apple.TCC/TCC.db"; do
      sudo sqlite3 "$db" "INSERT OR REPLACE INTO access (service, client, client_type, auth_value, auth_reason, auth_version, flags, last_modified)
        VALUES ('$1', '$2', $3, 2, 4, 1, 0, CAST(strftime('%s','now') AS INTEGER));" 2>/dev/null || true
    done
  }
  for service in kTCCServiceListenEvent kTCCServiceAccessibility kTCCServicePostEvent kTCCServiceScreenCapture; do
    grant "$service" "$DESK_HELPER" 1
    grant "$service" "$(readlink -f "$work/venv/bin/python3" 2>/dev/null || python3 -c 'import os,sys;print(os.path.realpath(sys.executable))')" 1
    grant "$service" /usr/sbin/screencapture 1
    grant "$service" /bin/bash 1
  done
  case "$(uname -m)" in arm64) asset=cloudflared-darwin-arm64.tgz ;; *) asset=cloudflared-darwin-amd64.tgz ;; esac
  curl -fsSL --retry 5 -o "$work/cf.tgz" "https://github.com/cloudflare/cloudflared/releases/latest/download/$asset"
  tar -xzf "$work/cf.tgz" -C "$work"
else
  case "$(uname -m)" in aarch64) asset=cloudflared-linux-arm64 ;; *) asset=cloudflared-linux-amd64 ;; esac
  curl -fsSL --retry 5 -o "$work/cloudflared" "https://github.com/cloudflare/cloudflared/releases/latest/download/$asset"
  chmod +x "$work/cloudflared"
  echo 'KERNEL=="kvm", GROUP="kvm", MODE="0666", OPTIONS+="static_node=kvm"' | sudo tee /etc/udev/rules.d/99-kvm4all.rules >/dev/null
  sudo udevadm control --reload-rules && sudo udevadm trigger --name-match=kvm || true
  if [ -f "desk/prepare_$kind.sh" ]; then bash "desk/prepare_$kind.sh" > "$work/prepare.log" 2>&1 || { tail -5 "$work/prepare.log"; exit 1; }; fi
fi

nohup "$work/venv/bin/python3" desk/server.py > "$work/server.log" 2>&1 &
server=$!
read -r DESK_BOX DESK_SIGN < <(python3 -c 'import hashlib,hmac,os; t=os.environ["LAB_TOKEN"].encode(); n=os.environ["DESK_NAME"]; print(*("lab"+hmac.new(t,(p+":"+n).encode(),hashlib.sha256).hexdigest()[:40] for p in ("desk","sign")))')   # where it leaves new addresses, see tunnel.py
export DESK_BOX DESK_SIGN
unset LAB_TOKEN
nohup "$work/venv/bin/python3" desk/tunnel.py "$work" > "$work/tunnel.log" 2>&1 < /dev/null &
for second in $(seq 420); do
  sleep 1
  ways="$(grep -oE 'https://' "$work/urls.json" 2>/dev/null | wc -l || true)"
  [ "$ways" -gt 0 ] || continue
  first="${first:-$second}"
  if grep -q 'srv\.us' "$work/urls.json" || [ $((second - first)) -ge 20 ]; then break; fi   # that address stays, the others change
done
if [ "${ways:-0}" -eq 0 ]; then
  tail -15 "$work/server.log"
  tail -25 "$work/tunnel.log"
  exit 1
fi
grep -oE 'https://[a-z0-9.-]+' "$work/urls.json" > url.txt
echo "desk is up, $ways tunnels after $second s"
