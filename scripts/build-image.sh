#!/usr/bin/env bash
# Build a sparse MBR SD card image for RDK X5 from KERNEL_OUT and a built ROOTFS.
set -euo pipefail

export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${REPO_ROOT:-$(cd "$SCRIPT_DIR/.." && pwd)}"
# shellcheck source=lib/common.sh
source "$REPO_ROOT/lib/common.sh"
load_versions

require_root
require_cmd parted mkfs.vfat mkfs.ext4 losetup rsync truncate depmod python3

BOARD="${BOARD:-rdk-x5}"
PROFILE="${PROFILE:-desktop}"
WORK_DIR="${WORK_DIR:-$REPO_ROOT/work}"
OUT_DIR="${OUT_DIR:-$REPO_ROOT/out}"
KERNEL_OUT="${KERNEL_OUT:-$OUT_DIR/kernel}"
ROOTFS="${ROOTFS:-$WORK_DIR/$PROFILE/rootfs}"
IMG="${IMG:-$OUT_DIR/images/$BOARD-${DEBIAN_SUITE}-$PROFILE.img}"
PRIMARY_DTB="${PRIMARY_DTB:-x5-rdk-v1p0.dtb}"
IMAGE_P1_MB="${IMAGE_P1_MB:-256}"
IMAGE_HEADROOM_MB="${IMAGE_HEADROOM_MB:-1024}"

[ -f "$KERNEL_OUT/Image" ] || die "missing kernel: $KERNEL_OUT/Image"
[ -d "$KERNEL_OUT/dtbs" ] || die "missing dtbs dir: $KERNEL_OUT/dtbs"
[ -d "$KERNEL_OUT/modules/lib/modules" ] || die "missing modules dir: $KERNEL_OUT/modules/lib/modules"
[ -f "$KERNEL_OUT/dtbs/$PRIMARY_DTB" ] || die "$PRIMARY_DTB not found in $KERNEL_OUT/dtbs"
[ -f "$ROOTFS/etc/debian_version" ] || die "rootfs not bootstrapped: $ROOTFS"
[ -s "$ROOTFS/boot/boot.scr" ] || die "missing or empty $ROOTFS/boot/boot.scr"

ROOTFS_META="$ROOTFS/etc/rdk-x5-rootfs.json"
[ -f "$ROOTFS_META" ] || die "rootfs metadata missing: $ROOTFS_META"
actual_board="$(json_get "$ROOTFS_META" board)" || die "invalid rootfs metadata: $ROOTFS_META"
actual_profile="$(json_get "$ROOTFS_META" profile)" || die "invalid rootfs metadata: $ROOTFS_META"
actual_mesa_version="$(json_get "$ROOTFS_META" mesa_version)" || die "invalid rootfs metadata: $ROOTFS_META"
actual_hobot_dnn_version="$(json_get "$ROOTFS_META" hobot_dnn_version)" || die "invalid rootfs metadata: $ROOTFS_META"
bootstrap_sha256="$(json_get "$ROOTFS_META" bootstrap_sha256)" || die "invalid rootfs metadata: $ROOTFS_META"
[ "$actual_board" = "$BOARD" ] \
    || die "rootfs board mismatch: expected '$BOARD', got '$actual_board'"
[ "$actual_profile" = "$PROFILE" ] \
    || die "rootfs profile mismatch: expected '$PROFILE', got '$actual_profile'"
[ "$actual_mesa_version" = "$MESA_VERSION" ] \
    || die "rootfs Mesa version mismatch: expected '$MESA_VERSION', got '$actual_mesa_version'"
[ "$actual_hobot_dnn_version" = "$HOBOT_DNN_VERSION" ] \
    || die "rootfs Hobot DNN version mismatch: expected '$HOBOT_DNN_VERSION', got '$actual_hobot_dnn_version'"

mapfile -t KVER_DIRS < <(find "$KERNEL_OUT/modules/lib/modules" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort)
[ "${#KVER_DIRS[@]}" -ge 1 ] || die "no kernel modules directory under $KERNEL_OUT/modules/lib/modules"
log "Target kernel module version(s): ${KVER_DIRS[*]}"

ROOTFS_MB="$(du -sx --block-size=1M "$ROOTFS" | awk '{print $1}')"
MODULES_MB="$(du -sx --block-size=1M "$KERNEL_OUT/modules" | awk '{print $1}')"
EXTRA_KB="$(du -sk "$KERNEL_OUT/Image" "$KERNEL_OUT/dtbs" | awk '{s+=$1} END{print s+0}')"
EXTRA_MB=$(( (EXTRA_KB + 1023) / 1024 + 64 ))
P1_MB="$IMAGE_P1_MB"
P2_MB=$(( ROOTFS_MB + MODULES_MB + EXTRA_MB + IMAGE_HEADROOM_MB ))
TOTAL_MB=$(( 1 + P1_MB + P2_MB ))

log "Layout: p1=${P1_MB}MiB FAT32 (CONFIG), p2=${P2_MB}MiB ext4 (rootfs), total=${TOTAL_MB}MiB"

LOOP=""
MNT=""
TMP_MANIFEST=""
cleanup() {
    local rc=$?
    set +e
    [ -n "$TMP_MANIFEST" ] && rm -f "$TMP_MANIFEST"
    if [ -n "$MNT" ]; then
        if mountpoint -q "$MNT" 2>/dev/null; then
            sync
            umount "$MNT" 2>/dev/null || umount -l "$MNT" 2>/dev/null
        fi
        rmdir "$MNT" 2>/dev/null
        MNT=""
    fi
    if [ -n "$LOOP" ]; then
        sync
        losetup -d "$LOOP" 2>/dev/null
        LOOP=""
    fi
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

mkdir -p "$(dirname "$IMG")"
rm -f "$IMG"
truncate -s "${TOTAL_MB}M" "$IMG"

parted -s "$IMG" mklabel msdos
parted -s "$IMG" mkpart primary fat32 1MiB $(( 1 + P1_MB ))MiB
parted -s "$IMG" mkpart primary ext4 $(( 1 + P1_MB ))MiB 100%
parted -s "$IMG" set 2 boot on
parted -s "$IMG" set 1 lba on

LOOP="$(losetup --find --show --partscan "$IMG")"
log "Attached $IMG -> $LOOP"
if command -v udevadm >/dev/null 2>&1; then
    udevadm settle --timeout=10 >/dev/null 2>&1 || true
fi
for _ in $(seq 1 50); do
    [ -b "${LOOP}p1" ] && [ -b "${LOOP}p2" ] && break
    sleep 0.2
done
[ -b "${LOOP}p1" ] || die "loop partition ${LOOP}p1 not found"
[ -b "${LOOP}p2" ] || die "loop partition ${LOOP}p2 not found"

mkfs.vfat -F 32 -n CONFIG "${LOOP}p1" >/dev/null
mkfs.ext4 -q -F -L rootfs -m 1 -O ^orphan_file "${LOOP}p2" >/dev/null

MNT="$(mktemp -d /tmp/rdk-x5-sd-mnt.XXXXXX)"
mount -o noatime "${LOOP}p2" "$MNT"
log "Copying rootfs -> p2 ..."
rsync -aHAX --numeric-ids "$ROOTFS/" "$MNT/"

log "Installing kernel Image and X5 DTBs ..."
install -D -m 0644 "$KERNEL_OUT/Image" "$MNT/boot/Image"
mkdir -p "$MNT/boot/hobot"
while IFS= read -r dtb; do
    [ -n "$dtb" ] || continue
    install -m 0644 "$dtb" "$MNT/boot/hobot/$(basename "$dtb")"
done < <(find "$KERNEL_OUT/dtbs" -type f -name 'x5-*.dtb' | sort)
[ -f "$MNT/boot/hobot/$PRIMARY_DTB" ] || die "$PRIMARY_DTB was not installed"

mkdir -p "$MNT/lib/modules"
rsync -aHAX --numeric-ids "$KERNEL_OUT/modules/lib/modules/" "$MNT/lib/modules/"
for kver in "${KVER_DIRS[@]}"; do
    depmod -b "$MNT" -a "$kver"
    [ -s "$MNT/lib/modules/$kver/modules.dep" ] || die "modules.dep missing for $kver"
done

MANIFEST_DST="$MNT/etc/rdk-x5-build-manifest.txt"
{
    echo "image_packed_utc=$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
    echo "image_board=${BOARD}"
    echo "image_profile=${PROFILE}"
    if [ -n "$bootstrap_sha256" ]; then
        echo "image_bootstrap_sha256=${bootstrap_sha256}"
    fi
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
    GALLIUM="$MNT/usr/local/lib/aarch64-linux-gnu/libgallium-${MESA_VERSION}.so"
    if [ -f "$GALLIUM" ]; then
        echo "sha256_libgallium=$(sha256sum "$GALLIUM" | awk '{print $1}')"
    fi
} > "$MANIFEST_DST"
chmod 0644 "$MANIFEST_DST"
TMP_MANIFEST="$(mktemp /tmp/rdk-x5-manifest.XXXXXX)"
cp "$MANIFEST_DST" "$TMP_MANIFEST"

sync
umount "$MNT"
rmdir "$MNT" 2>/dev/null || true
MNT=""
sync
losetup -d "$LOOP"
LOOP=""
sync

parted -s "$IMG" unit MiB print
sha256sum "$IMG" > "${IMG}.sha256"
install -m 0644 "$TMP_MANIFEST" "${IMG%.img}.manifest.txt"
rm -f "$TMP_MANIFEST"
TMP_MANIFEST=""
trap - EXIT INT TERM
if [ -f "$WORK_DIR/$PROFILE/packages.txt" ]; then
    cp "$WORK_DIR/$PROFILE/packages.txt" "${IMG%.img}.packages.txt"
fi

log "Image ready: $IMG"
log "SHA-256: $(cat "${IMG}.sha256")"
