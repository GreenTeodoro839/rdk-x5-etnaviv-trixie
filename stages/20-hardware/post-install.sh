#!/usr/bin/env bash
set -euo pipefail

apply_overlay "$BOARD_DIR/overlay"

install -d -m 0755 "$ROOTFS/boot/config" "$ROOTFS/boot/hobot"
: > "$ROOTFS/boot/config.txt"
install -m 0644 "$BOARD_DIR/boot/boot.cmd" "$ROOTFS/boot/boot.cmd"
mkimage -C none -A arm -T script -d "$ROOTFS/boot/boot.cmd" "$ROOTFS/boot/boot.scr"

FW_DST="$ROOTFS/lib/firmware"
mkdir -p "$FW_DST"
if [ -n "${VENDOR_FW_DIR:-}" ] && [ -d "$VENDOR_FW_DIR" ]; then
    rsync -a --exclude='/regulatory.db' --exclude='/regulatory.db.p7s' \
        "$VENDOR_FW_DIR/" "$FW_DST/"
    for f in regulatory.db regulatory.db.p7s; do
        src="$VENDOR_FW_DIR/$f"
        dst="$FW_DST/$f"
        [ -e "$src" ] || continue
        if [ ! -e "$dst" ] || [ "$src" -nt "$dst" ]; then
            cp -a "$src" "$dst"
        fi
    done
fi

if [ -n "${WAVE5_FW:-}" ] && [ -f "$WAVE5_FW" ]; then
    install -d -m 0755 "$FW_DST/cnm"
    install -o root -g root -m 0644 "$WAVE5_FW" "$FW_DST/cnm/wave521cl_x5_codec_fw.bin"
fi

chown -R root:root "$FW_DST"
