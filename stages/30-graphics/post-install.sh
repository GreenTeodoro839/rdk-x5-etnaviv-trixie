#!/usr/bin/env bash
set -euo pipefail

USER_NAME="${BOARD_USER:-sunrise}"
if in_chroot getent group seatd >/dev/null 2>&1; then
    in_chroot usermod -a -G seatd "$USER_NAME"
fi

EXPECTED_MESA_HASH="$(MESA_VERSION="$MESA_VERSION" WAYLAND_PROTOCOLS_VERSION="$WAYLAND_PROTOCOLS_VERSION" MESA_TARBALL_URL="$MESA_TARBALL_URL" "$REPO_ROOT/packages/mesa/build.sh" --print-hash)"
[ -f "$MESA_ROOT/.mesa-build.sha256" ] \
    || die "Mesa overlay at '$MESA_ROOT' is missing or stale relative to packages/mesa/; run 'make mesa'"
[ "$(cat "$MESA_ROOT/.mesa-build.sha256")" = "$EXPECTED_MESA_HASH" ] \
    || die "Mesa overlay at '$MESA_ROOT' is missing or stale relative to packages/mesa/; run 'make mesa'"
[ -f "$MESA_ROOT/usr/local/lib/aarch64-linux-gnu/libgallium-${MESA_VERSION}.so" ] \
    || die "Mesa ${MESA_VERSION} overlay not found at '$MESA_ROOT' (run 'make mesa' first)"
[ -f "$MESA_ROOT/usr/local/lib/aarch64-linux-gnu/libGLX_mesa.so.0" ] \
    || die "libGLX_mesa.so.0 missing in $MESA_ROOT"

[ ! -d "$MESA_ROOT/usr" ] || \
    rsync -a --no-owner --no-group --chown=root:root "$MESA_ROOT/usr" "$ROOTFS/"
[ ! -d "$MESA_ROOT/etc" ] || \
    rsync -a --no-owner --no-group --chown=root:root "$MESA_ROOT/etc" "$ROOTFS/"

in_chroot /sbin/ldconfig
