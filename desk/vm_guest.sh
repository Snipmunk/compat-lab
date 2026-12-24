#!/usr/bin/env bash
# Runs once in the fresh guest as root: desktop, automatic login, German keyboard, no lock or sleep, helpers.
set -euo pipefail
export NEEDRESTART_SUSPEND=1  # restarting services after apt can hang the SSH session
distro="$1" desktop="$2" options="$3"
here="$(cd "$(dirname "$0")" && pwd)"
export DEBIAN_FRONTEND=noninteractive

case "$distro" in
ubuntu-24.04|debian-13)
  apt-get update -q >/dev/null
  apt-get purge -y -q unattended-upgrades >/dev/null 2>&1 || true
  common="python3-gi gir1.2-atspi-2.0 at-spi2-core wl-clipboard xclip wmctrl acl xdg-utils curl"
  case "$desktop" in
    gnome) if [ "$distro" = debian-13 ]; then pkgs="gnome-core gdm3 gnome-text-editor firefox-esr"
           else pkgs="ubuntu-desktop-minimal gnome-text-editor"; fi ;;
    cinnamon) pkgs="cinnamon-desktop-environment lightdm lightdm-gtk-greeter xorg gedit" ;;
    xfce) if [ "$distro" = debian-13 ]; then pkgs="task-xfce-desktop lightdm mousepad"
          else pkgs="xubuntu-desktop-minimal lightdm mousepad xfce4-terminal xorg"; fi ;;
    kde) pkgs="kde-plasma-desktop sddm kwrite konsole plasma-workspace-wayland" ;;
  esac
  [ "$distro:$desktop" = "debian-13:kde" ] && pkgs="kde-plasma-desktop sddm kwrite konsole"
  apt-get install -y -q -o Dpkg::Use-Pty=0 $pkgs $common | grep -E '^(Setting up (gdm3|sddm|lightdm|firefox)|[0-9]+ upgraded)' || true
  apt-get purge -y -q gnome-initial-setup >/dev/null 2>&1 || true
  sed -i 's/^XKBLAYOUT=.*/XKBLAYOUT="de"/' /etc/default/keyboard ;;
fedora)
  common="python3-gobject at-spi2-core wl-clipboard xclip wmctrl acl xdg-utils curl"
  case "$desktop" in
    gnome) pkgs="@gnome-desktop gdm gnome-text-editor ptyxis nautilus firefox" ;;
    kde) pkgs="@kde-desktop kwrite konsole dolphin firefox" ;;
    cinnamon) pkgs="@cinnamon-desktop lightdm gedit firefox" ;;
    xfce) pkgs="@xfce-desktop lightdm mousepad firefox" ;;
  esac
  dnf install -y -q --setopt=max_parallel_downloads=10 $pkgs $common 2>&1 | tail -5
  dnf remove -y -q plasma-welcome gnome-tour gnome-initial-setup >/dev/null 2>&1 || true ;;
opensuse)
  zypper -n --gpg-auto-import-keys refresh >/dev/null
  common="python3-gobject python3-gobject-Gdk typelib-1_0-Atspi-2_0 at-spi2-core wl-clipboard xclip wmctrl acl xdg-utils curl"
  case "$desktop" in
    kde) zypper -n install -t pattern kde kde_plasma | tail -3; pkgs="sddm kwrite konsole MozillaFirefox kernel-default" ;;
    gnome) zypper -n install -t pattern gnome | tail -3; pkgs="gdm gnome-text-editor MozillaFirefox kernel-default" ;;
  esac
  zypper -n install --force-resolution $pkgs $common | tail -3 ;;
arch)
  common="python-gobject at-spi2-core wl-clipboard xclip wmctrl acl xdg-utils curl"
  case "$desktop" in
    gnome) pkgs="gnome gdm firefox" ;;
    kde) pkgs="plasma-meta sddm kwrite konsole firefox" ;;
  esac
  pacman -Syu --noconfirm --needed $pkgs $common 2>&1 | tail -5 ;;
esac

# A screen that stays on and unlocked.
systemctl mask sleep.target suspend.target hibernate.target hybrid-sleep.target >/dev/null 2>&1
mkdir -p /etc/dconf/profile /etc/dconf/db/local.d /etc/xdg
[ -f /etc/dconf/profile/user ] || printf 'user-db:user\nsystem-db:local\n' > /etc/dconf/profile/user
grep -q '^system-db:local' /etc/dconf/profile/user || echo 'system-db:local' >> /etc/dconf/profile/user
cat > /etc/dconf/db/local.d/00-desk <<'CONF'
[org/gnome/desktop/input-sources]
sources=[('xkb', 'de')]
[org/gnome/desktop/session]
idle-delay=uint32 0
[org/gnome/desktop/screensaver]
lock-enabled=false
[org/gnome/settings-daemon/plugins/power]
sleep-inactive-ac-type='nothing'
idle-dim=false
[org/gnome/shell]
welcome-dialog-last-shown-version='999'
[org/cinnamon/desktop/input-sources]
sources=[('xkb', 'de')]
[org/cinnamon/desktop/session]
idle-delay=uint32 0
[org/cinnamon/desktop/screensaver]
lock-enabled=false
[org/cinnamon/settings-daemon/plugins/power]
sleep-display-ac=0
CONF
dconf update 2>/dev/null || true
printf '[Layout]\nLayoutList=de\nUse=true\n' > /etc/xdg/kxkbrc
printf '[Daemon]\nAutolock=false\nLockOnResume=false\n' > /etc/xdg/kscreenlockerrc
printf '[AC][SuspendAndShutdown]\nAutoSuspendAction=0\n[AC][Display]\nTurnOffDisplayWhenIdle=false\nDimDisplayWhenIdle=false\n' > /etc/xdg/powerdevilrc
printf '[General]\nShowUpdateNotifications=false\n' > /etc/xdg/plasma-welcomerc
localectl set-x11-keymap de 2>/dev/null || true
localectl set-keymap de 2>/dev/null || true
rm -f /etc/xdg/autostart/xfce4-screensaver.desktop /etc/xdg/autostart/light-locker.desktop /etc/xdg/autostart/cinnamon-screensaver*.desktop /etc/xdg/autostart/update-notifier.desktop /etc/xdg/autostart/org.kde.discover.notifier.desktop

# Qt programs publish their fields over AT-SPI only when asked to; do_focus needs that. "a11y-off" leaves it as a
# person has it.
if [ "$desktop" = kde ] && [[ "$options" != *" a11y-off "* ]]; then echo 'QT_LINUX_ACCESSIBILITY_ALWAYS_ON=1' >> /etc/environment; fi

# Fedora KDE: the first-boot wizard (plasma-setup) takes over the display manager and replaces its autologin.
if [ "$desktop" = kde ] && [ -e /usr/lib/systemd/system/plasma-setup.service ]; then
  touch /etc/plasma-setup-done
  systemctl mask plasma-setup.service >/dev/null 2>&1
fi

# Automatic login on the graphical seat.
if [ "$desktop" = kde ] && [ -e /usr/lib/systemd/system/plasmalogin.service ]; then dm=plasmalogin
elif [ "$desktop" = kde ]; then dm=sddm
elif [ "$desktop" = gnome ]; then if [ -d /etc/gdm3 ] || [ -f /usr/sbin/gdm3 ]; then dm=gdm3; else dm=gdm; fi
else dm=lightdm; fi
case "$dm" in
  gdm3) printf '[daemon]\nAutomaticLoginEnable=true\nAutomaticLogin=tester\n' > /etc/gdm3/custom.conf ;;
  gdm) mkdir -p /etc/gdm; printf '[daemon]\nAutomaticLoginEnable=true\nAutomaticLogin=tester\n' > /etc/gdm/custom.conf ;;
  plasmalogin) printf '[Autologin]\nUser=tester\nSession=plasma.desktop\nRelogin=true\n' > /etc/plasmalogin.conf ;;
  sddm) mkdir -p /etc/sddm.conf.d
        printf '[Autologin]\nUser=tester\nSession=plasma\nRelogin=true\n' > /etc/sddm.conf.d/zz-desk.conf ;;
  lightdm) mkdir -p /etc/lightdm/lightdm.conf.d
        groupadd -rf autologin; gpasswd -a tester autologin >/dev/null
        printf '[Seat:*]\nautologin-user=tester\nautologin-user-timeout=0\nautologin-session=%s\nuser-session=%s\n' "$desktop" "$desktop" > /etc/lightdm/lightdm.conf.d/99-desk.conf ;;
esac
systemctl enable --force "$dm.service" >/dev/null 2>&1 || true
systemctl set-default graphical.target >/dev/null
[ -d /etc/cloud ] && touch /etc/cloud/cloud-init.disabled
systemctl disable systemd-networkd-wait-online.service NetworkManager-wait-online.service >/dev/null 2>&1 || true

# The environment of the graphical session, written by the session itself, so SSH commands can join it.
# A file of its own: Plasma starts these entries through systemd, which would escape a $ in the Exec line.
printf '#!/bin/sh\nenv -0 > "$XDG_RUNTIME_DIR/desk-env"\n' > /usr/local/bin/desk-env-save
chmod 755 /usr/local/bin/desk-env-save
cat > /etc/xdg/autostart/desk-env.desktop <<'CONF'
[Desktop Entry]
Type=Application
Name=desk-env
Exec=/usr/local/bin/desk-env-save
NoDisplay=true
CONF
cat > /usr/local/bin/desk-session <<'CONF'
#!/bin/bash
# desk-session COMMAND...: runs it with the environment of the logged-in graphical session.
export XDG_RUNTIME_DIR="/run/user/$(id -u)"
export DBUS_SESSION_BUS_ADDRESS="unix:path=$XDG_RUNTIME_DIR/bus"
if [ -s "$XDG_RUNTIME_DIR/desk-env" ]; then
  while IFS= read -r -d '' pair; do
    case "$pair" in SSH_*|_=*|SHLVL=*|PWD=*|OLDPWD=*) ;; [A-Za-z_]*=*) export "$pair" ;; esac
  done < "$XDG_RUNTIME_DIR/desk-env"
fi
exec "$@"
CONF
chmod 755 /usr/local/bin/desk-session
install -D -m 644 "$here/vm_agent.py" /usr/local/lib/desk/agent.py
install -m 755 "$here/vm_app.sh" /usr/local/bin/vm_app
echo "kernel $(uname -r); uinput: $(modinfo -n uinput 2>&1 | tail -1)"
