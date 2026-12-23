#!/usr/bin/env bash
# vm_app start|stop|log|rights|first   (in the guest; "desk NAME run 'vm_app start'")
# start: Snipmunk in the background with diagnostics and, if present, the test templates (~/snipmunk/templates.json or
# $SNIPMUNK_TEMPLATES). The app loads them 4 s after its start, give it about 12 s.
dir="$HOME/snipmunk"; mkdir -p "$dir"
log="$dir/app.log"
templates="${SNIPMUNK_TEMPLATES:-$dir/templates.json}"
binary="$(command -v snipmunk || echo "$HOME/Applications/Snipmunk.AppImage")"

stop() {
  systemctl --user stop snipmunk-test.service 2>/dev/null
  pkill -x snipmunk 2>/dev/null
  pkill -f 'Snipmunk.*AppImage' 2>/dev/null
  for _ in $(seq 20); do pgrep -x snipmunk >/dev/null || break; sleep 0.3; done
  pkill -9 -x snipmunk 2>/dev/null
  systemctl --user reset-failed snipmunk-test.service 2>/dev/null
  true
}

start() {  # arguments for snipmunk
  stop
  local set=(--setenv=SNIPMUNK_DEBUG=1)
  [ -f "$templates" ] && set+=("--setenv=SNIPMUNK_E2E_TEMPLATES=$templates")
  for name in DISPLAY XAUTHORITY WAYLAND_DISPLAY XDG_SESSION_TYPE XDG_CURRENT_DESKTOP XDG_SESSION_DESKTOP DESKTOP_SESSION \
              XDG_DATA_DIRS XDG_CONFIG_DIRS LANG KDE_FULL_SESSION KDE_SESSION_VERSION; do
    [ -n "${!name:-}" ] && set+=("--setenv=$name=${!name}")
  done
  : > "$log"
  systemd-run --user --quiet --collect --unit=snipmunk-test -p "StandardOutput=append:$log" -p "StandardError=append:$log" \
    "${set[@]}" "$binary" "$@"
  sleep 1
  if pgrep -f "$binary|^snipmunk" >/dev/null; then
    echo "started$([ -f "$templates" ] && echo " with templates from $templates (ready in ~12 s)" || echo " WITHOUT test templates ($templates missing)")"
  else
    echo "did not stay up:"; tail -20 "$log"; return 1
  fi
}

case "${1:-}" in
  start) start --background ;;
  stop) stop ;;
  log) cat "$log" ;;
  first) start; sleep 25; tail -20 "$log" ;;
  rights)
    echo "session: ${XDG_SESSION_TYPE:-?} ${XDG_CURRENT_DESKTOP:-?}; groups: $(id -nG)"
    loginctl list-sessions --no-legend
    ls /usr/lib/udev/rules.d/*snipmunk* /etc/udev/rules.d/*snipmunk* 2>/dev/null
    for device in /dev/uinput /dev/input/event*; do
      can=""; [ -r "$device" ] && can+=r; [ -w "$device" ] && can+=w
      echo "$device [${can:--}] $(udevadm info -q property "$device" 2>/dev/null | grep -oE '^ID_INPUT_(KEYBOARD|MOUSE|TOUCHPAD)=1' | tr '\n' ' ') $(cat "/sys/class/input/${device##*/}/device/name" 2>/dev/null)"
    done
    ls "$HOME/.local/share/gnome-shell/extensions" 2>/dev/null
    command -v gnome-extensions >/dev/null && gnome-extensions info snipmunk@snipmunk.app 2>&1 | grep -E 'State|Enabled'
    ls "$HOME/.config/autostart" 2>/dev/null
    pgrep -a snipmunk || echo "snipmunk not running" ;;
  *) echo "usage: vm_app start|stop|log|rights"; exit 2 ;;
esac
