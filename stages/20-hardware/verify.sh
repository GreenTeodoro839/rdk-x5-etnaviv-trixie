#!/usr/bin/env bash
set -euo pipefail

DTB_NAME="${PRIMARY_DTB:-x5-rdk-v1p0.dtb}"

check_overlay_matches "$BOARD_DIR/overlay"

cmp -s "$MNT/boot/boot.cmd" "$BOARD_DIR/boot/boot.cmd" || die "/boot/boot.cmd mismatch"
[ -s "$MNT/boot/boot.scr" ] || die "/boot/boot.scr missing or empty"

if [ -n "${KERNEL_OUT:-}" ] && [ -f "$KERNEL_OUT/Image" ]; then
    [ -s "$MNT/boot/Image" ] || die "/boot/Image missing or empty"
    cmp -s "$MNT/boot/Image" "$KERNEL_OUT/Image" || die "/boot/Image differs from KERNEL_OUT/Image"
    [ -s "$MNT/boot/hobot/$DTB_NAME" ] || die "/boot/hobot/$DTB_NAME missing"
    if [ -f "$KERNEL_OUT/dtbs/$DTB_NAME" ]; then
        cmp -s "$MNT/boot/hobot/$DTB_NAME" "$KERNEL_OUT/dtbs/$DTB_NAME" \
            || die "/boot/hobot/$DTB_NAME differs from KERNEL_OUT"
    fi
    KVER="$(find "$KERNEL_OUT/modules/lib/modules" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort | head -n1)"
    [ -n "$KVER" ] || die "no kernel version dir under $KERNEL_OUT/modules/lib/modules"
    for mod in \
        "kernel/drivers/gpu/drm/etnaviv/etnaviv.ko" \
        "kernel/drivers/gpu/drm/verisilicon/vs_drm.ko" \
        "kernel/drivers/misc/verisilicon/gc820/vio_n2d.ko" \
        "kernel/drivers/media/platform/chips-media/wave5/wave5.ko"; do
        cmp -s "$MNT/lib/modules/$KVER/$mod" "$KERNEL_OUT/modules/lib/modules/$KVER/$mod" \
            || die "kernel module mismatch: $mod"
    done
    [ -s "$MNT/lib/modules/$KVER/modules.dep" ] \
        || die "modules.dep missing or empty for $KVER"
fi

for bin in /usr/bin/growpart /usr/sbin/sfdisk /usr/sbin/resize2fs /usr/sbin/dumpe2fs \
           /usr/local/sbin/rdk-grow-rootfs /usr/local/bin/switch_antenna; do
    [ -x "$MNT$bin" ] || die "missing or non-executable binary: $bin"
done

check_service_enabled "local-fs.target.wants/rdk-grow-rootfs.service" "rdk-grow-rootfs.service"
check_service_enabled "multi-user.target.wants/rdk-wifi-antenna.service" "rdk-wifi-antenna.service"

if [ -n "${WAVE5_FW:-}" ] && [ -f "$WAVE5_FW" ]; then
    cmp -s "$MNT/lib/firmware/cnm/wave521cl_x5_codec_fw.bin" "$WAVE5_FW" \
        || die "Wave5 VPU firmware mismatch"
fi
