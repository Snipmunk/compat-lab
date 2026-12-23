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
unset LAB_TOKEN
# 401 = our own server answered through the public address: the whole way works. Every Cloudflare quick tunnel sits on the
# same two addresses, so no resolver is asked there: they remember "no such name" for minutes. 530 = no DNS record (yet).
reach() {
  local host="${1#https://}" edge code=
  case "$host" in *.lhr.life) curl -s -o /dev/null -m 10 -w '%{http_code}' "$1/ping" || true; return ;; esac
  for edge in 104.16.230.132 104.16.231.132; do
    code="$(curl -s -o /dev/null -m 10 -w '%{http_code}' --resolve "$host:443:$edge" "$1/ping" || true)"
    [ "$code" = 000 ] || break
  done
  echo "$code"
}
address=
for try in $(seq 12); do
  log="$work/tunnel-$try.log"
  if [ $((try % 2)) = 1 ]; then
    nohup "$work/cloudflared" tunnel --no-autoupdate --protocol http2 --url http://127.0.0.1:8765 > "$log" 2>&1 < /dev/null &
    pattern='https://[a-z0-9-]+\.trycloudflare\.com'
  else   # for hours at a time Cloudflare hands out tunnels without a name; this way needs no account either
    nohup ssh -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="$work/known_hosts" -o ServerAliveInterval=30 \
      -o ExitOnForwardFailure=yes -R 80:127.0.0.1:8765 nokey@localhost.run > "$log" 2>&1 < /dev/null &
    pattern='https://[a-z0-9]+\.lhr\.life'
  fi
  tunnel=$!
  found=; code=
  for _ in $(seq 30); do
    sleep 1
    found="$(grep -oE "$pattern" "$log" | head -1 || true)"
    [ -z "$found" ] || break
  done
  if [ -n "$found" ]; then
    for _ in $(seq 8); do   # a tunnel without a name does not get one later (measured: none in four minutes)
      sleep 3
      code="$(reach "$found")"
      [ "$code" != 401 ] || { address="$found"; break; }
    done
  fi
  [ -z "$address" ] || break
  echo "tunnel attempt $try failed (last code $code)"
  kill "$tunnel" 2>/dev/null || true
  sleep $((try < 5 ? 2 * try : 15))
done
if [ -z "$address" ]; then
  tail -15 "$work/server.log"
  tail -15 "$log" | sed -E 's#https://[a-z0-9-]+\.(trycloudflare\.com|lhr\.life)#(address)#g'
  exit 1
fi
echo "$address" > url.txt
echo "desk is up, tunnel attempt $try"
