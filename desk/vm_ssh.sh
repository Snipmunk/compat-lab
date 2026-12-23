# Sourced by vm_build.sh: commands in the guest and waiting for it.
SSH=(ssh -q -i "$vm/key" -p 2222 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5 \
  -o ServerAliveInterval=15 -o ServerAliveCountMax=8 tester@127.0.0.1)
guest() { "${SSH[@]}" "$@"; }
wait_ssh() {
  local until=$(( $(date +%s) + $1 ))
  while ! guest true < /dev/null 2>/dev/null; do
    [ "$(date +%s)" -lt "$until" ] || { echo "no SSH"; tail -40 "$vm/serial.log"; return 1; }
    sleep 3
  done
}
reboot_guest() {
  guest 'sudo systemctl reboot' < /dev/null || true
  for _ in $(seq 60); do sleep 2; guest true < /dev/null 2>/dev/null || break; done
  wait_ssh 300
}
wait_session() {  # the graphical session wrote its environment (desk-env autostart entry)
  local until=$(( $(date +%s) + $1 ))
  while ! guest 'test -s /run/user/$(id -u)/desk-env' < /dev/null 2>/dev/null; do
    [ "$(date +%s)" -lt "$until" ] || { echo "no graphical session"; guest 'loginctl; systemctl status display-manager --no-pager; sudo journalctl -b -p err --no-pager | tail -40' < /dev/null || true; return 1; }
    sleep 3
  done
  sleep 8
}
