#!/usr/bin/env bash
set -euo pipefail

USER_NAME="${BOARD_USER:-sunrise}"
if in_chroot getent group seatd >/dev/null 2>&1; then
    in_chroot usermod -a -G seatd "$USER_NAME"
fi

[ -f "${MESA_ROOT:-}/usr/local/lib/aarch64-linux-gnu/libgallium-${MESA_VERSION}.so" ] \
    || die "Mesa ${MESA_VERSION} overlay not found at '${MESA_ROOT:-}' (run 'make mesa' first)"
[ -f "$MESA_ROOT/usr/local/lib/aarch64-linux-gnu/libGLX_mesa.so.0" ] \
    || die "libGLX_mesa.so.0 missing in $MESA_ROOT"

[ ! -d "$MESA_ROOT/usr" ] || \
    rsync -a --no-owner --no-group --chown=root:root "$MESA_ROOT/usr" "$ROOTFS/"
[ ! -d "$MESA_ROOT/etc" ] || \
    rsync -a --no-owner --no-group --chown=root:root "$MESA_ROOT/etc" "$ROOTFS/"

in_chroot /sbin/ldconfig
