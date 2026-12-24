#!/bin/bash
# verify-image.sh — Read-only loop-mount verification of a packed RDK X5 SD card image
#
# Usage: sudo ./scripts/verify-image.sh [IMG] [KERNEL_OUT]
set -euo pipefail

export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

SCRIPT_DIR="$(cd -- "$(dirname -- "$(readlink -f -- "$0")")" && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"

IMG="${1:-${IMG:-/mnt/rdk-build/out/rdk-x5-trixie-etnaviv.img}}"
KERNEL_OUT="${2:-${KERNEL_OUT:-/mnt/rdk-build/out/kernel}}"

log() { printf '==> [%s] %s\n' "$(date '+%H:%M:%S')" "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || die "must be run as root (use sudo)"
[ -f "$IMG" ] || die "image not found: $IMG"
[ -f "$KERNEL_OUT/Image" ] || die "KERNEL_OUT/Image not found: $KERNEL_OUT/Image"

LOOP=""
MNT=""
cleanup() {
    local rc=$?
    set +e
    if [ -n "$MNT" ] && mountpoint -q "$MNT" 2>/dev/null; then
        umount "$MNT" 2>/dev/null || umount -l "$MNT" 2>/dev/null
    fi
    [ -n "$MNT" ] && rmdir "$MNT" 2>/dev/null || true
    [ -n "$LOOP" ] && losetup -d "$LOOP" 2>/dev/null || true
    exit "$rc"
}
trap cleanup EXIT

LOOP="$(losetup -r --find --show --partscan "$IMG")"
for _ in $(seq 1 30); do
    [ -b "${LOOP}p2" ] && break
    sleep 0.2
done
[ -b "${LOOP}p2" ] || die "loop partition ${LOOP}p2 not found"

MNT="$(mktemp -d)"
mount -o ro "${LOOP}p2" "$MNT"

KVER="$(find "$KERNEL_OUT/modules/lib/modules" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort | head -n1)"
[ -n "$KVER" ] || die "no kernel version dir under $KERNEL_OUT/modules/lib/modules"

log "Verifying kernel, DTB, and modules ($KVER) ..."
cmp -s "$MNT/boot/Image" "$KERNEL_OUT/Image" || die "/boot/Image mismatch"
cmp -s "$MNT/boot/hobot/x5-rdk-v1p0.dtb" "$KERNEL_OUT/dtbs/x5-rdk-v1p0.dtb" || die "x5-rdk-v1p0.dtb mismatch"
for mod in \
    "kernel/drivers/gpu/drm/etnaviv/etnaviv.ko" \
    "kernel/drivers/gpu/drm/verisilicon/vs_drm.ko" \
    "kernel/drivers/media/platform/chips-media/wave5/wave5.ko"; do
    cmp -s "$MNT/lib/modules/$KVER/$mod" "$KERNEL_OUT/modules/lib/modules/$KVER/$mod" || die "module mismatch: $mod"
done
[ -s "$MNT/lib/modules/$KVER/modules.dep" ] || die "modules.dep missing or empty"
echo "  OK: Image, DTB, etnaviv.ko, vs_drm.ko, wave5.ko, modules.dep"

log "Verifying Mesa 26.3.3, GLVND, and ld.so.cache ..."
[ -f "$MNT/usr/local/lib/aarch64-linux-gnu/libgallium-26.3.3.so" ] || die "Mesa 26.3.3 libgallium missing"
[ -f "$MNT/etc/ld.so.conf.d/00-mesa263.conf" ] || die "00-mesa263.conf missing"
[ -f "$MNT/usr/share/glvnd/egl_vendor.d/10_mesa263.json" ] || die "10_mesa263.json missing"
strings "$MNT/etc/ld.so.cache" | grep -q '/usr/local/lib/aarch64-linux-gnu/libgallium-26.3.3.so' || die "ld.so.cache does not include Mesa 26.3.3"
echo "  OK: libgallium-26.3.3.so ($(sha256sum "$MNT/usr/local/lib/aarch64-linux-gnu/libgallium-26.3.3.so" | awk '{print substr($1,1,12)}')...) + ld.so.cache"

log "Verifying /etc/environment, modprobe blacklists, Wave5 firmware, and rdk-wayland toolkit ..."
grep -qx 'ETNA_MESA_DEBUG=no_ts' "$MNT/etc/environment" || die "ETNA_MESA_DEBUG=no_ts missing from /etc/environment"
grep -qx 'blacklist galcore' "$MNT/etc/modprobe.d/blacklist-galcore.conf" || die "blacklist-galcore.conf missing"
grep -qx 'blacklist hobot_vpu' "$MNT/etc/modprobe.d/blacklist-hobot-vpu.conf" || die "blacklist-hobot-vpu.conf missing"
if [ -n "${WAVE5_FW:-}" ] && [ -f "$WAVE5_FW" ]; then
    cmp -s "$MNT/lib/firmware/cnm/wave521cl_x5_codec_fw.bin" "$WAVE5_FW" || die "Wave5 VPU firmware mismatch"
    echo "  OK: /lib/firmware/cnm/wave521cl_x5_codec_fw.bin matches $WAVE5_FW"
fi
for f in run-chromium verify check-scanout.py weston-rgb565.ini bands.html; do
    cmp -s "$MNT/home/sunrise/rdk-wayland/$f" "$REPO_ROOT/tools/rdk-wayland/$f" || die "rdk-wayland/$f mismatch"
done
[ -f "$MNT/home/sunrise/webgl-bench.html" ] || die "webgl-bench.html missing"
echo "  OK: /etc/environment, blacklists, and rdk-wayland toolkit match repository"

if [ -f "$MNT/etc/rdk-x5-build-manifest.txt" ]; then
    log "Image embedded build manifest (/etc/rdk-x5-build-manifest.txt):"
    sed 's/^/  /' "$MNT/etc/rdk-x5-build-manifest.txt"
fi

log "All image checks PASSED: $IMG"
