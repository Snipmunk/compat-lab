#!/usr/bin/env bash
# Builds the test machine: cloud image, desktop, automatic login, Snipmunk installed as a person would.
# DESK_ARGS: "<distro> <desktop> [a11y-off] [nosnip]"
#   distro: ubuntu-24.04 fedora debian-13 opensuse arch      desktop: gnome kde cinnamon xfce
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
work="$RUNNER_TEMP/desk"; vm="$work/vm"; mkdir -p "$vm"
read -r distro desktop options <<< "${DESK_ARGS:-ubuntu-24.04 gnome}"
options=" ${options:-} "
printf '%s %s %s\n' "$distro" "$desktop" "$options" > "$vm/what"
began=$(date +%s)
state() { echo "$1" > "$vm/state"; echo "=== [$(( $(date +%s) - began ))s] $1"; }
trap 'state "failed: line $LINENO (see vm.log)"' ERR

case "$distro" in
  ubuntu-24.04) url=https://cloud-images.ubuntu.com/noble/current/noble-server-cloudimg-amd64.img ;;
  debian-13)    url=https://cloud.debian.org/images/cloud/trixie/latest/debian-13-generic-amd64.qcow2 ;;
  fedora)
    base=https://dl.fedoraproject.org/pub/fedora/linux/releases
    release=$(curl -fsSL "$base/" | grep -oE 'href="[0-9]+/"' | grep -oE '[0-9]+' | sort -n | tail -1)
    file=$(curl -fsSL "$base/$release/Cloud/x86_64/images/" | grep -oE 'Fedora-Cloud-Base-Generic-[0-9.-]+x86_64\.qcow2' | head -1)
    url="$base/$release/Cloud/x86_64/images/$file" ;;
  opensuse)     url=https://download.opensuse.org/tumbleweed/appliances/openSUSE-Tumbleweed-Minimal-VM.x86_64-Cloud.qcow2 ;;
  arch)         url=https://geo.mirror.pkgbuild.com/images/latest/Arch-Linux-x86_64-cloudimg.qcow2 ;;
  *) echo "unknown distro $distro"; false ;;
esac

state "downloading image and installing qemu"
curl -fsSL --retry 5 -o "$vm/base.img" "$url" & fetch=$!
sudo apt-get update -q >/dev/null
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends qemu-system-x86 qemu-system-modules-opengl qemu-utils cloud-image-utils >/dev/null
wait "$fetch"
ls -l "$vm/base.img"; df -h "$work"

state "creating disk"
qemu-img create -q -f qcow2 -b "$vm/base.img" -F qcow2 "$vm/disk.qcow2" 30G
ssh-keygen -q -t ed25519 -N '' -f "$vm/key"
head -c 18 /dev/urandom | base64 | tr -dc a-z0-9 > "$vm/password"
cat > "$vm/user-data" <<CLOUD
#cloud-config
users:
  - name: tester
    gecos: Test User
    shell: /bin/bash
    lock_passwd: false
    sudo: "ALL=(ALL) NOPASSWD:ALL"
    ssh_authorized_keys: ["$(cat "$vm/key.pub")"]
chpasswd:
  expire: false
  users:
    - {name: tester, password: "$(cat "$vm/password")", type: text}
ssh_pwauth: false
package_update: false
CLOUD
printf 'instance-id: desk\nlocal-hostname: desk\n' > "$vm/meta-data"
cloud-localds "$vm/seed.img" "$vm/user-data" "$vm/meta-data"

state "booting cloud image"
bash "$here/vm_qemu.sh" "$vm"
# shellcheck source=/dev/null
source "$here/vm_ssh.sh"
wait_ssh 300
guest 'sudo cloud-init status --wait' || true

state "installing $desktop on $distro"
tar -C "$here" -cf - vm_guest.sh vm_snipmunk.sh vm_app.sh vm_agent.py | guest 'mkdir -p desk && tar -xf - -C desk'
guest "sudo bash desk/vm_guest.sh '$distro' '$desktop' '$options'"

state "rebooting into the desktop"
reboot_guest
wait_session 420

if [[ "$options" != *" nosnip "* ]]; then
  state "installing Snipmunk in the running session"
  guest "bash desk/vm_snipmunk.sh '$distro'" 2>&1 | tee "$vm/install.log"
  state "first start of Snipmunk"
  guest 'desk-session vm_app first'
  python3 "$here/vm_shot.py" "$vm" "$work/firststart.png" || true
  guest 'desk-session vm_app stop'
  state "new login after installation (reboot)"
  reboot_guest
  wait_session 420
  sleep 15
  guest 'desk-session vm_app rights' | tee "$vm/rights-after-login.txt"
fi
guest 'df -h /' || true
state ready
