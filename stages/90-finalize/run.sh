#!/usr/bin/env bash
set -euo pipefail

install -d -m 0755 "$WORK_DIR/$PROFILE"
# shellcheck disable=SC2016
in_chroot dpkg-query -W -f='${Package}\t${Version}\n' | sort > "$WORK_DIR/$PROFILE/packages.txt"

BOOTSTRAP_META="$CACHE_DIR/bootstrap/${DEBIAN_SUITE}-${TARGET_ARCH}.meta.json"
BOOTSTRAP_SHA256=""
if [ -f "$BOOTSTRAP_META" ]; then
    BOOTSTRAP_SHA256="$(json_get "$BOOTSTRAP_META" tar_sha256 2>/dev/null || true)"
fi
ROOTFS_BUILT_UTC="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

python3 - "$ROOTFS/etc/rdk-x5-rootfs.json" \
    "$BOARD" "$PROFILE" "${STAGES:-}" "$DEBIAN_SUITE" "$TARGET_ARCH" \
    "${MESA_VERSION:-}" "${BOARD_HOSTNAME:-}" "${BOARD_USER:-}" \
    "${BOARD_TIMEZONE:-Asia/Shanghai}" "$BOOTSTRAP_SHA256" "$ROOTFS_BUILT_UTC" \
    "${HOBOT_DNN_VERSION:-}" <<'EOF_PY'
import json
import sys

(path, board, profile, stages, suite, arch, mesa_version, hostname,
 user, timezone, bootstrap_sha256, built_utc, hobot_dnn_version) = sys.argv[1:]
data = {
    "board": board,
    "profile": profile,
    "stages": stages.split(),
    "debian_suite": suite,
    "target_arch": arch,
    "mesa_version": mesa_version,
    "hobot_dnn_version": hobot_dnn_version,
    "board_hostname": hostname,
    "board_user": user,
    "board_timezone": timezone,
    "bootstrap_sha256": bootstrap_sha256,
    "rootfs_built_utc": built_utc,
}
with open(path, "w", encoding="utf-8") as fh:
    json.dump(data, fh, indent=2, sort_keys=True)
    fh.write("\n")
EOF_PY

chmod 0644 "$ROOTFS/etc/machine-id" 2>/dev/null || true
: > "$ROOTFS/etc/machine-id"
chmod 0444 "$ROOTFS/etc/machine-id"
if [ -d "$ROOTFS/var/lib/dbus" ]; then
    ln -sfn /etc/machine-id "$ROOTFS/var/lib/dbus/machine-id"
fi

rm -f "$ROOTFS/usr/sbin/policy-rc.d"
rm -rf "$ROOTFS/var/lib/apt/lists/"* "$ROOTFS/tmp/"* "$ROOTFS/var/tmp/"*
