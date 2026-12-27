#!/usr/bin/env bash
# ===========================================================================
# rescue-cloudinit -- self-contained builder for a customized SystemRescue ISO
#
# Run on a Linux host (your Proxmox node / Debian / Ubuntu / Arch / WSL):
#
#     sudo bash build-on-linux.sh [source.iso] [output.iso]
#
# No source given -> looks for systemrescue-<VER>-amd64.iso in the Proxmox ISO storage,
# and if none is found downloads it. Both are checked against the SHA-256 of the
# official image; a source.iso you pass yourself is not. The finished ISO is put
# next to the source and, if a Proxmox ISO storage exists, copied there too.
#
# Another SystemRescue version:  sudo SYSRESCUE_VERSION=13.03 bash build-on-linux.sh
#
# The whole recipe (autorun, sysrescue.d, root-tools) is embedded as a base64
# tarball. Boot configs are patched: mask NetworkManager-wait-online (fast boot)
# and restyle the boot menus black/red.
# ===========================================================================
set -euo pipefail

DEFAULT_VER=13.04
DEFAULT_SHA256=0bceef177de6a39b7088a2625ab9100b953470d02948a03fe81f5ee9dba68938
VER="${SYSRESCUE_VERSION:-$DEFAULT_VER}"
# the official server is much faster but only keeps recent versions; SourceForge has all
DL=("https://fastly-cdn.system-rescue.org/releases/${VER}/systemrescue-${VER}-amd64.iso"
    "https://downloads.sourceforge.net/project/systemrescuecd/sysresccd-x86/${VER}/systemrescue-${VER}-amd64.iso")
ISO_DIRS=(/var/lib/vz/template/iso /mnt/pve/*/template/iso)
MASK="systemd.mask=NetworkManager-wait-online.service"

[ "$(id -u)" = 0 ] || { echo "please run as root (sudo bash $0 ...)"; exit 1; }

if ! command -v xorriso >/dev/null 2>&1; then
    echo ">> installing xorriso ..."
    if   command -v apt-get >/dev/null 2>&1; then apt-get update -qq && apt-get install -y xorriso
    elif command -v dnf     >/dev/null 2>&1; then dnf install -y xorriso
    elif command -v pacman  >/dev/null 2>&1; then pacman -Sy --noconfirm libisoburn
    elif command -v zypper  >/dev/null 2>&1; then zypper --non-interactive install xorriso
    else echo "no known package manager -- install xorriso manually"; exit 1; fi
fi

download() {   # suffix, target; tries the servers in order
    local u
    for u in "${DL[@]}"; do curl -fL --retry 3 --connect-timeout 15 -o "$2" "$u$1" && return 0; done
    return 1
}
# the checksum of the default version is built in, others come from the download server
expected_sha256() {
    if [ "$VER" = "$DEFAULT_VER" ]; then echo "$DEFAULT_SHA256"
    else download .sha256 - 2>/dev/null | grep -oiE '^[0-9a-f]{64}'; fi
}
sha_ok() { echo "$SHA256  $1" | sha256sum -c --status -; }

SRC="${1:-}"
if [ -z "$SRC" ]; then
    SHA256="$(expected_sha256)" || { echo "no checksum found for SystemRescue $VER"; exit 1; }
    for d in "${ISO_DIRS[@]}"; do
        [ -f "$d/systemrescue-${VER}-amd64.iso" ] && { SRC="$d/systemrescue-${VER}-amd64.iso"; break; }
    done
fi
if [ -z "$SRC" ]; then
    SRC="/tmp/systemrescue-${VER}-amd64.iso"
fi
if [ -z "${1:-}" ] && [ ! -f "$SRC" ]; then
    echo ">> no source ISO found -- downloading ${VER} ..."
    download "" "$SRC.part" || { echo "download failed"; exit 1; }
    mv "$SRC.part" "$SRC"
fi
[ -f "$SRC" ] || { echo "source ISO not found: $SRC"; exit 1; }
if [ -z "${1:-}" ]; then
    sha_ok "$SRC" || { echo "checksum mismatch: $SRC is damaged or not the official ISO -- delete it and try again"; exit 1; }
    echo ">> checksum ok"
fi
OUT="${2:-${SRC%.iso}-cloudinit.iso}"
echo ">> source : $SRC"
echo ">> output : $OUT"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
base64 -d > "$WORK/recipe.tgz" <<'RECIPE_B64'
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
RECIPE_B64
mkdir -p "$WORK/x" && tar xzf "$WORK/recipe.tgz" -C "$WORK/x"

R="$WORK/x/iso_add"

echo ">> patching boot configs (mask wait-online + black/red menu) ..."
mkdir -p "$WORK/boot"
xorriso -indev "$SRC" -osirrox on \
    -extract /boot/grub/grubsrcd.cfg                     "$WORK/boot/grubsrcd.cfg" \
    -extract /sysresccd/boot/syslinux/sysresccd_sys.cfg  "$WORK/boot/sysresccd_sys.cfg" \
    -extract /sysresccd/boot/syslinux/sysresccd_head.cfg "$WORK/boot/sysresccd_head.cfg" >/dev/null 2>&1 || true
sed -i "s/iomem=relaxed/iomem=relaxed $MASK/g" "$WORK"/boot/grubsrcd.cfg "$WORK"/boot/sysresccd_sys.cfg 2>/dev/null || true
sed -i -e 's|set color_normal=.*|set color_normal=light-gray/black|' \
       -e 's|set color_highlight=.*|set color_highlight=black/red|' \
       -e 's|set menu_color_normal=.*|set menu_color_normal=light-gray/black|' \
       -e 's|set menu_color_highlight=.*|set menu_color_highlight=black/red|' \
       "$WORK/boot/grubsrcd.cfg" 2>/dev/null || true
sed -i -e 's|^MENU BACKGROUND .*|MENU BACKGROUND #ff000000|' \
       -e 's|^MENU color title .*|MENU COLOR title 1;31;40 #ffff3030 #00000000 std|' \
       -e 's|^MENU color sel .*|MENU COLOR sel 7;37;40 #ff000000 #ffcc0000 all|' \
       -e 's|^MENU color unsel .*|MENU COLOR unsel 37;40 #ffdddddd #00000000 none|' \
       -e 's|^MENU COLOR border .*|MENU COLOR border 30;44 #ffaa0000 #00000000 std|' \
       -e 's|^MENU COLOR help .*|MENU COLOR help 37;40 #ff999999 #00000000 std|' \
       -e 's|^MENU COLOR timeout_msg .*|MENU COLOR timeout_msg 37;40 #ffcc0000 #00000000 std|' \
       -e 's|^MENU COLOR timeout .*|MENU COLOR timeout 1;37;40 #ffff3030 #00000000 std|' \
       -e 's|^MENU color tabmsg .*|MENU COLOR tabmsg 1;31;40 #ffcc0000 #00000000 std|' \
       "$WORK/boot/sysresccd_head.cfg" 2>/dev/null || true

echo ">> building customized ISO with xorriso ..."
rm -f "$OUT"
maps=( -map "$R/autorun/autorun"                /autorun/autorun
       -map "$R/sysrescue.d/500-cloudinit.yaml" /sysrescue.d/500-cloudinit.yaml
       -map "$R/root-tools"                      /root-tools )
[ -s "$WORK/boot/grubsrcd.cfg" ]       && maps+=( -map "$WORK/boot/grubsrcd.cfg"       /boot/grub/grubsrcd.cfg )
[ -s "$WORK/boot/sysresccd_sys.cfg" ]  && maps+=( -map "$WORK/boot/sysresccd_sys.cfg"  /sysresccd/boot/syslinux/sysresccd_sys.cfg )
[ -s "$WORK/boot/sysresccd_head.cfg" ] && maps+=( -map "$WORK/boot/sysresccd_head.cfg" /sysresccd/boot/syslinux/sysresccd_head.cfg )
xorriso -indev "$SRC" -outdev "$OUT" \
    -boot_image any replay \
    "${maps[@]}" \
    -chmod 0755 /autorun/autorun -- \
    -chmod_r 0755 /root-tools -- \
    -commit

echo ">> checks:"
xorriso -indev "$OUT" -osirrox on -extract /boot/grub/grubsrcd.cfg "$WORK/_g" >/dev/null 2>&1 || true
grep -q "$MASK" "$WORK/_g" 2>/dev/null && echo "   [ok] wait-online masked" || echo "   [!!] mask missing"
grep -q 'menu_color_highlight=black/red' "$WORK/_g" 2>/dev/null && echo "   [ok] black/red GRUB theme" || echo "   [!!] theme missing"

for d in "${ISO_DIRS[@]}"; do
    if [ -d "$d" ] && [ -w "$d" ]; then
        # nothing to copy if the source was already there
        [ "$OUT" -ef "$d/$(basename "$OUT")" ] && break
        cp -f "$OUT" "$d/" && echo ">> copied to Proxmox ISO storage: $d/$(basename "$OUT")"
        break
    fi
done

echo ">> done: $OUT"
echo "   boot it, then in /root:  ./rescue-menu.sh   (or ./vmcheck.sh etc.)"
