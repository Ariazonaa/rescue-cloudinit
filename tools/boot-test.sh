#!/usr/bin/env bash
# Boot a built ISO in QEMU next to a Proxmox-style cloud-init drive and check over
# SSH that the key, the static IPs and the /root scripts are there.
#
#   tools/boot-test.sh <cloudinit.iso> [bios|uefi] [output dir]
#
# Needs qemu-system-x86_64, xorriso, socat, ssh (and OVMF for uefi). Leaves
# console.ppm and rescue-cloudinit.log in the output dir.
set -euo pipefail

ISO="${1:?usage: $0 <iso> [bios|uefi] [output dir]}"
FW="${2:-bios}"
OUT="${3:-boot-test}"
MAC=52:54:00:12:34:56
IP4=10.0.2.50
IP6=fd00:10::50
PORT=2222
LIMIT=300

mkdir -p "$OUT"
W="$(mktemp -d)"; QPID=""
trap '[ -n "$QPID" ] && kill "$QPID" 2>/dev/null; rm -rf "$W"' EXIT

ssh-keygen -q -t ed25519 -N '' -C boot-test -f "$W/key"
mkdir "$W/ci"
# the same layout as the drive Proxmox generates from the Cloud-Init tab
cat > "$W/ci/user-data" <<CI
#cloud-config
hostname: boot-test
ssh_authorized_keys:
  - $(cat "$W/key.pub")
CI
echo "instance-id: boot-test" > "$W/ci/meta-data"
cat > "$W/ci/network-config" <<CI
version: 1
config:
    - type: physical
      name: eth0
      mac_address: '$MAC'
      subnets:
      - type: static
        address: '$IP4'
        netmask: '255.255.255.0'
        gateway: '10.0.2.2'
      - type: static6
        address: '$IP6/64'
        gateway: 'fd00:10::2'
    - type: nameserver
      address:
      - '10.0.2.3'
CI
xorriso -as mkisofs -quiet -V cidata -J -r -o "$W/cidata.iso" "$W/ci"

fw=()
if [ "$FW" = uefi ]; then
    cp /usr/share/OVMF/OVMF_VARS_4M.fd "$W/vars.fd"
    fw=(-drive "if=pflash,format=raw,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.fd"
        -drive "if=pflash,format=raw,file=$W/vars.fd")
fi
accel=tcg; [ -w /dev/kvm ] && accel=kvm
echo ">> booting ($FW, $accel)"
# DHCP would hand out 10.0.2.15; the port is forwarded to the static address, so
# SSH only answers if the static config was applied
qemu-system-x86_64 -machine "q35,accel=$accel" -m 3072 -smp 2 -display none -vga std "${fw[@]}" \
    -drive "file=$ISO,media=cdrom,readonly=on" -drive "file=$W/cidata.iso,media=cdrom,readonly=on" \
    -netdev "user,id=n0,ipv6-net=fd00:10::/64,hostfwd=tcp:127.0.0.1:$PORT-$IP4:22" \
    -device "virtio-net-pci,netdev=n0,mac=$MAC" \
    -monitor "unix:$W/mon,server,nowait" &
QPID=$!

mon() { echo "$1" | socat - "UNIX-CONNECT:$W/mon" >/dev/null 2>&1 || true; }
vm()  { ssh -i "$W/key" -p "$PORT" -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=4 -o LogLevel=ERROR \
            -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null root@127.0.0.1 "$@"; }

start=$SECONDS; up=0
while [ $((SECONDS - start)) -lt "$LIMIT" ]; do
    kill -0 "$QPID" 2>/dev/null || { echo "QEMU stopped"; exit 1; }
    [ $((SECONDS - start)) -lt 40 ] && mon "sendkey ret"      # skip the boot menu timeout
    vm true 2>/dev/null && { up=1; break; }
    sleep 3
done
if [ "$up" = 0 ]; then
    mon "screendump $(realpath "$OUT")/console.ppm"; sleep 2
    echo "FAIL no SSH after ${LIMIT}s, see console.ppm"; exit 1
fi
echo ">> SSH answered after $((SECONDS - start))s"
# autorun prints the summary last
for _ in $(seq 20); do vm "grep -q 'ready for remote login' /etc/motd" && break; sleep 1; done
sleep 3

fail=0
check() { if vm "$2" >/dev/null 2>&1; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }
check "static IPv4"                  "ip -4 -o addr | grep -q '$IP4/24'"
check "static IPv6"                  "ip -6 -o addr | grep -q '$IP6/64'"
check "default route"                "ip route show default | grep -q 10.0.2.2"
check "one key installed"            "[ \$(grep -c . /root/.ssh/authorized_keys) = 1 ]"
check "password login off for root"  "sshd -T | grep -qiE '^permitrootlogin (prohibit-password|without-password)'"
check "scripts in /root"             "[ -x /root/rescue-menu.sh ] && [ -x /root/vmcheck.sh ]"
check "wait-online masked"           "grep -q systemd.mask=NetworkManager-wait-online.service /proc/cmdline"
check "summary in /etc/motd"         "grep -q '$IP4' /etc/motd"
check "summary on the login screen"  "grep -q '$IP4' /etc/issue"
check "no warnings in the log"       "! grep -q WARN /var/log/rescue-cloudinit.log"
[ "$FW" = uefi ] && check "booted with UEFI" "[ -d /sys/firmware/efi ]"

vm "cat /var/log/rescue-cloudinit.log" > "$OUT/rescue-cloudinit.log"
mon "screendump $(realpath "$OUT")/console.ppm"; sleep 2
exit "$fail"
