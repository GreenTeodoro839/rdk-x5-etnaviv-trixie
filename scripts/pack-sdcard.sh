#!/bin/bash
# pack-sdcard.sh — build a sparse raw SD card image for D-Robotics RDK X5
#
# Defaults:
#   KERNEL_OUT=/mnt/rdk-build/out/kernel
#   ROOTFS=/mnt/rdk-build/rootfs-trixie
#   IMG=/mnt/rdk-build/out/rdk-x5-trixie-etnaviv.img
#
# Usage: sudo ./pack-sdcard.sh [KERNEL_OUT] [ROOTFS] [IMG]
#        (or set KERNEL_OUT / ROOTFS / IMG environment variables)
#
# Partition layout (MBR/DOS, matching RDK X5 U-Boot):
#   p1  256 MiB FAT32  label CONFIG  -> mounted at /boot/config (config.txt overrides)
#   p2  rest    ext4   label rootfs  -> /boot/Image, /boot/boot.scr, /boot/boot.cmd,
#                                       /boot/config.txt, /boot/hobot/*.dtb, /lib/modules/
set -euo pipefail

export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

usage() {
    sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'
}

if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
    usage
    exit 0
fi

log() { printf '==> [%s] %s\n' "$(date '+%H:%M:%S')" "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: this script must be run as root (use sudo)." >&2
    exit 1
fi

KERNEL_OUT="${1:-${KERNEL_OUT:-/mnt/rdk-build/out/kernel}}"
ROOTFS="${2:-${ROOTFS:-/mnt/rdk-build/rootfs-trixie}}"
IMG="${3:-${IMG:-/mnt/rdk-build/out/rdk-x5-trixie-etnaviv.img}}"

# ---- validate inputs and host tools ----
[ -f "$KERNEL_OUT/Image" ] || die "missing kernel: $KERNEL_OUT/Image"
[ -d "$KERNEL_OUT/dtbs" ] || die "missing dtbs dir: $KERNEL_OUT/dtbs"
[ -d "$KERNEL_OUT/modules/lib/modules" ] || die "missing modules dir: $KERNEL_OUT/modules/lib/modules"
[ -f "$ROOTFS/etc/debian_version" ] || die "rootfs not bootstrapped: $ROOTFS"
[ -f "$ROOTFS/boot/boot.scr" ] || die "missing $ROOTFS/boot/boot.scr (run build-trixie-rootfs.sh first)"

for tool in parted mkfs.vfat mkfs.ext4 losetup rsync truncate; do
    command -v "$tool" >/dev/null 2>&1 || die "required tool not found: $tool"
done

V1P0_DTB="$(find "$KERNEL_OUT/dtbs" -type f -name 'x5-rdk-v1p0.dtb' | head -n1 || true)"
[ -n "$V1P0_DTB" ] || die "x5-rdk-v1p0.dtb not found under $KERNEL_OUT/dtbs"

mapfile -t KVER_DIRS < <(find "$KERNEL_OUT/modules/lib/modules" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort)
[ "${#KVER_DIRS[@]}" -ge 1 ] || die "no kernel modules directory under $KERNEL_OUT/modules/lib/modules"
log "Target kernel module version(s): ${KVER_DIRS[*]}"

# ---- compute image size (auto-sized + ~1 GiB headroom) ----
ROOTFS_MB="$(du -sx --block-size=1M "$ROOTFS" | awk '{print $1}')"
MODULES_MB="$(du -sx --block-size=1M "$KERNEL_OUT/modules" | awk '{print $1}')"
EXTRA_KB="$(du -sk "$KERNEL_OUT/Image" "$KERNEL_OUT/dtbs" | awk '{s+=$1} END{print s}')"
EXTRA_MB=$(( (EXTRA_KB + 1023) / 1024 + 64 ))
HEADROOM_MB=1024
P1_MB=256
P2_MB=$(( ROOTFS_MB + MODULES_MB + EXTRA_MB + HEADROOM_MB ))
TOTAL_MB=$(( 1 + P1_MB + P2_MB ))	# 1 MiB alignment gap + p1 + p2

log "Sizes: rootfs=${ROOTFS_MB}MiB modules=${MODULES_MB}MiB kernel+dtbs=${EXTRA_MB}MiB headroom=${HEADROOM_MB}MiB"
log "Layout: p1=${P1_MB}MiB FAT32 (CONFIG), p2=${P2_MB}MiB ext4 (rootfs), total=${TOTAL_MB}MiB"

# ---- loop/mount cleanup trap (detach loop device even on failure) ----
LOOP=""
MNT=""
cleanup() {
    local rc=$?
    set +e
    if [ -n "$MNT" ]; then
        if mountpoint -q "$MNT" 2>/dev/null; then
            sync
            umount "$MNT" 2>/dev/null || umount -l "$MNT" 2>/dev/null
        fi
        rmdir "$MNT" 2>/dev/null
    fi
    if [ -n "$LOOP" ]; then
        sync
        losetup -d "$LOOP" 2>/dev/null
    fi
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# ---- create sparse raw image + MBR partition table ----
mkdir -p "$(dirname "$IMG")"
rm -f "$IMG"
truncate -s "${TOTAL_MB}M" "$IMG"
log "Created sparse image $IMG (${TOTAL_MB} MiB apparent size)"

parted -s "$IMG" mklabel msdos
parted -s "$IMG" mkpart primary fat32 1MiB $(( 1 + P1_MB ))MiB
parted -s "$IMG" mkpart primary ext4 $(( 1 + P1_MB ))MiB 100%
parted -s "$IMG" set 2 boot on
parted -s "$IMG" set 1 lba on

# ---- attach loop device with partition scanning ----
LOOP="$(losetup --find --show --partscan "$IMG")"
log "Attached $IMG -> $LOOP"
if command -v udevadm >/dev/null 2>&1; then
    udevadm settle --timeout=10 >/dev/null 2>&1 || true
fi
for _ in $(seq 1 50); do
    [ -b "${LOOP}p1" ] && [ -b "${LOOP}p2" ] && break
    sleep 0.2
done
if [ ! -b "${LOOP}p2" ]; then
    if command -v partprobe >/dev/null 2>&1; then partprobe "$LOOP" 2>/dev/null || true; fi
    sleep 1
fi
[ -b "${LOOP}p1" ] && [ -b "${LOOP}p2" ] || die "loop partition devices ${LOOP}p1/${LOOP}p2 not found"

# ---- format partitions ----
log "Formatting p1 as FAT32 (label CONFIG) ..."
mkfs.vfat -F 32 -n CONFIG "${LOOP}p1" >/dev/null
log "Formatting p2 as ext4 (label rootfs) ..."
mkfs.ext4 -q -F -L rootfs -m 1 -O ^orphan_file "${LOOP}p2" >/dev/null

# ---- populate p2 with rootfs ----
MNT="$(mktemp -d /tmp/rdk-x5-sd-mnt.XXXXXX)"
mount -o noatime "${LOOP}p2" "$MNT"
log "Copying rootfs ($ROOTFS) -> p2 ..."
rsync -aHAX --numeric-ids "$ROOTFS/" "$MNT/"

# ---- clear per-host machine-id so each flashed board generates its own ----
# Empty (0-byte) /etc/machine-id lets systemd silently initialize a unique ID
# on first boot without triggering interactive systemd-firstboot prompts, so
# multiple boards flashed from the same image get distinct eth0 MAC addresses
# under MACAddressPolicy=persistent when soc_uid is unprogrammed.
log "Clearing /etc/machine-id for unique first-boot generation ..."
chmod 0644 "$MNT/etc/machine-id" 2>/dev/null || true
: > "$MNT/etc/machine-id"
chmod 0444 "$MNT/etc/machine-id"
if [ -d "$MNT/var/lib/dbus" ]; then
    ln -sfn /etc/machine-id "$MNT/var/lib/dbus/machine-id"
fi

# ---- install kernel Image + X5 DTBs ----
log "Installing kernel Image and X5 DTBs ..."
install -D -m 0644 "$KERNEL_OUT/Image" "$MNT/boot/Image"
mkdir -p "$MNT/boot/hobot"
while IFS= read -r dtb; do
    [ -n "$dtb" ] || continue
    install -m 0644 "$dtb" "$MNT/boot/hobot/$(basename "$dtb")"
    log "  dtb: $(basename "$dtb")"
done < <(find "$KERNEL_OUT/dtbs" -type f -name 'x5-*.dtb' | sort)
[ -f "$MNT/boot/hobot/x5-rdk-v1p0.dtb" ] || die "x5-rdk-v1p0.dtb was not installed"

# ---- install kernel modules + depmod ----
log "Installing kernel modules -> /lib/modules/ ..."
mkdir -p "$MNT/lib/modules"
rsync -aHAX --numeric-ids "$KERNEL_OUT/modules/lib/modules/" "$MNT/lib/modules/"

log "Running depmod for target kernel ..."
for kver in "${KVER_DIRS[@]}"; do
    if [ -x /usr/sbin/depmod ]; then
        /usr/sbin/depmod -b "$MNT" -a "$kver"
    else
        chroot "$MNT" /sbin/depmod -a "$kver"
    fi
    [ -s "$MNT/lib/modules/$kver/modules.dep" ] || die "modules.dep missing for $kver"
    log "  depmod OK: $kver"
done

# ---- embed reproducible build manifest ----
SCRIPT_DIR="$(cd -- "$(dirname -- "$(readlink -f -- "$0")")" && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"
MANIFEST_DST="$MNT/etc/rdk-x5-build-manifest.txt"
{
    echo "image_packed_utc=$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
    if [ -d "$REPO_ROOT/.git" ]; then
        T_SHA="$(git -C "$REPO_ROOT" rev-parse HEAD 2>/dev/null || echo unknown)"
        T_DIRTY=""
        if ! git -C "$REPO_ROOT" diff --quiet 2>/dev/null || ! git -C "$REPO_ROOT" diff --cached --quiet 2>/dev/null; then
            T_DIRTY="-dirty"
        fi
        echo "image_toolkit_commit=${T_SHA}${T_DIRTY}"
    fi
    if [ -f "$KERNEL_OUT/BUILD_MANIFEST.txt" ]; then
        cat "$KERNEL_OUT/BUILD_MANIFEST.txt"
    fi
    if [ -f "$MNT/usr/local/lib/aarch64-linux-gnu/libgallium-26.3.3.so" ]; then
        echo "sha256_libgallium=$(sha256sum "$MNT/usr/local/lib/aarch64-linux-gnu/libgallium-26.3.3.so" | awk '{print $1}')"
    fi
} > "$MANIFEST_DST"
chmod 0644 "$MANIFEST_DST"
log "Wrote /etc/rdk-x5-build-manifest.txt"

# ---- sync cleanly, unmount, detach ----
log "Syncing and detaching loop device ..."
sync
umount "$MNT"
rmdir "$MNT" 2>/dev/null || true
MNT=""
sync
parted -s "$IMG" unit MiB print
losetup -d "$LOOP"
LOOP=""
sync

log "Image ready: $IMG"
log "Apparent size: $(ls -lh "$IMG" | awk '{print $5}'), on-disk (sparse): $(du -h "$IMG" | cut -f1)"
sha256sum "$IMG" > "${IMG}.sha256"
log "SHA-256: $(cat "${IMG}.sha256")"
