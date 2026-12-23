#!/usr/bin/env bash
# The virtual machine itself: real-looking USB keyboard and tablet, 1600x900, SSH only on the runner's loopback.
set -euo pipefail
vm="$1"
rm -f "$vm/qmp.sock"
qemu-system-x86_64 \
  -machine q35,accel=kvm,vmport=off -cpu host -smp 4 -m 10G \
  -drive file="$vm/disk.qcow2",if=virtio,discard=unmap,cache=unsafe \
  -drive file="$vm/seed.img",if=virtio,format=raw,readonly=on \
  -nic user,model=virtio-net-pci,hostfwd=tcp:127.0.0.1:2222-:22 \
  -device virtio-vga,xres=1600,yres=900 -display none \
  -device qemu-xhci -device usb-kbd -device usb-tablet \
  -qmp unix:"$vm/qmp.sock",server=on,wait=off \
  -serial file:"$vm/serial.log" -daemonize -pidfile "$vm/qemu.pid"
