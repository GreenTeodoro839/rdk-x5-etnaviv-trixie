#!/usr/bin/env bash
set -euo pipefail

install -d -m 0755 "$WORK_DIR/$PROFILE"
# shellcheck disable=SC2016
in_chroot dpkg-query -W -f='${Package}\t${Version}\n' | sort > "$WORK_DIR/$PROFILE/packages.txt"

{
    printf 'BOARD=%q\n' "$BOARD"
    printf 'PROFILE=%q\n' "$PROFILE"
    printf 'STAGES=%q\n' "${STAGES:-}"
    printf 'MESA_VERSION=%q\n' "${MESA_VERSION:-}"
    printf 'ROOTFS_BUILT_UTC=%q\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
} > "$ROOTFS/etc/rdk-x5-rootfs.env"

chmod 0644 "$ROOTFS/etc/machine-id" 2>/dev/null || true
: > "$ROOTFS/etc/machine-id"
chmod 0444 "$ROOTFS/etc/machine-id"
if [ -d "$ROOTFS/var/lib/dbus" ]; then
    ln -sfn /etc/machine-id "$ROOTFS/var/lib/dbus/machine-id"
fi

rm -f "$ROOTFS/usr/sbin/policy-rc.d"
rm -rf "$ROOTFS/var/lib/apt/lists/"* "$ROOTFS/tmp/"* "$ROOTFS/var/tmp/"*
