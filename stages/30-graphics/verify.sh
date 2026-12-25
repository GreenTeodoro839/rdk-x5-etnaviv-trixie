#!/usr/bin/env bash
set -euo pipefail

check_overlay_matches "$STAGE_DIR/apt-overlay"
check_overlay_matches "$STAGE_DIR/overlay"

[ -f "$MNT/usr/local/lib/aarch64-linux-gnu/libgallium-${MESA_VERSION}.so" ] \
    || die "libgallium-${MESA_VERSION}.so missing"
[ -f "$MNT/usr/local/lib/aarch64-linux-gnu/libGLX_mesa.so.0" ] \
    || die "libGLX_mesa.so.0 missing"
[ -f "$MNT/etc/ld.so.conf.d/00-mesa263.conf" ] || die "00-mesa263.conf missing"
[ -f "$MNT/usr/share/glvnd/egl_vendor.d/10_mesa263.json" ] || die "10_mesa263.json missing"

LD_CACHE_STRINGS="$(strings "$MNT/etc/ld.so.cache")"
grep -Fq "/usr/local/lib/aarch64-linux-gnu/libgallium-${MESA_VERSION}.so" <<<"$LD_CACHE_STRINGS" \
    || die "ld.so.cache does not include /usr/local/lib/aarch64-linux-gnu/libgallium-${MESA_VERSION}.so"
grep -Fq "/usr/local/lib/aarch64-linux-gnu/libGLX_mesa.so.0" <<<"$LD_CACHE_STRINGS" \
    || die "ld.so.cache does not include /usr/local/lib/aarch64-linux-gnu/libGLX_mesa.so.0"

check_service_enabled "multi-user.target.wants/seatd.service" "seatd.service"
grep -q -- '--ozone-platform=wayland' "$MNT/etc/chromium.d/rdk-wayland" \
    || die "/etc/chromium.d/rdk-wayland lacks --ozone-platform=wayland"
