#!/usr/bin/env bash
set -euo pipefail

validate_rootfs_path "$ROOTFS"
cleanup_mounts
assert_no_mounts

BOOTSTRAP_TAR="$CACHE_DIR/bootstrap/${DEBIAN_SUITE}-${TARGET_ARCH}.tar.zst"
BOOTSTRAP_META="$CACHE_DIR/bootstrap/${DEBIAN_SUITE}-${TARGET_ARCH}.meta.json"

write_bootstrap_meta() {
    local rootfs_dir="$1"
    local tar_sha created_utc
    tar_sha="$(sha256sum "$BOOTSTRAP_TAR")"
    tar_sha="${tar_sha%% *}"
    created_utc="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    python3 - "$BOOTSTRAP_META" "$rootfs_dir/var/lib/dpkg/status" \
        "$DEBIAN_SUITE" "$TARGET_ARCH" "$MIRROR" "$tar_sha" "$created_utc" <<'EOF_PY'
import json
import os
import sys

meta_path, status_path, suite, arch, mirror, tar_sha, created_utc = sys.argv[1:]
base_packages = {}
package = None
version = None
status = None
def flush():
    if package and version and status == "install ok installed":
        base_packages[package] = version
with open(status_path, encoding="utf-8", errors="replace") as fh:
    for raw in fh:
        line = raw.rstrip("\n")
        if not line:
            flush()
            package = version = status = None
            continue
        if line.startswith("Package:"):
            package = line.split(":", 1)[1].strip()
        elif line.startswith("Version:"):
            version = line.split(":", 1)[1].strip()
        elif line.startswith("Status:"):
            status = line.split(":", 1)[1].strip()
flush()

data = {
    "debian_suite": suite,
    "target_arch": arch,
    "variant": "minbase",
    "mirror": mirror,
    "created_utc": created_utc,
    "tar_sha256": tar_sha,
    "base_packages": base_packages,
}
tmp_path = meta_path + ".tmp"
with open(tmp_path, "w", encoding="utf-8") as fh:
    json.dump(data, fh, indent=2, sort_keys=True)
    fh.write("\n")
os.replace(tmp_path, meta_path)
EOF_PY
}

_bs_cleanup() {
    local dir="$1" m
    [ -n "$dir" ] && [ -d "$dir" ] || return 0
    while IFS= read -r m; do
        [ -n "$m" ] || continue
        umount "$m" 2>/dev/null || umount -l "$m" 2>/dev/null || true
    done < <(awk -v b="$dir" '$2 == b || index($2, b "/") == 1 { print length($2), $2 }' /proc/mounts \
        | sort -rn -k1,1 | cut -d' ' -f2-)
    rm -rf "$dir"
}

if [ "${REFRESH_BOOTSTRAP:-0}" = "1" ] || [ ! -f "$BOOTSTRAP_TAR" ]; then
    require_cmd debootstrap tar zstd python3 sha256sum
    mkdir -p "$(dirname "$BOOTSTRAP_TAR")" "$WORK_DIR"
    TMP_BS="$(mktemp -d "$WORK_DIR/bootstrap.XXXXXX")"
    trap '_bs_cleanup "$TMP_BS"' EXIT

    log "Running debootstrap ($DEBIAN_SUITE $TARGET_ARCH) into $TMP_BS ..."
    debootstrap --arch="$TARGET_ARCH" --variant=minbase "$DEBIAN_SUITE" "$TMP_BS" "$MIRROR"

    log "Caching clean bootstrap tarball at $BOOTSTRAP_TAR ..."
    tar --zstd --numeric-owner -C "$TMP_BS" -cf "${BOOTSTRAP_TAR}.tmp" .
    mv -f "${BOOTSTRAP_TAR}.tmp" "$BOOTSTRAP_TAR"
    write_bootstrap_meta "$TMP_BS"

    trap - EXIT
    _bs_cleanup "$TMP_BS"
fi

log "Unpacking clean bootstrap tarball into $ROOTFS ..."
rm -rf "$ROOTFS"
mkdir -p "$ROOTFS"
tar --zstd --numeric-owner -xpf "$BOOTSTRAP_TAR" -C "$ROOTFS"

if [ ! -f "$BOOTSTRAP_META" ]; then
    write_bootstrap_meta "$ROOTFS"
fi

if [ ! -s "$ROOTFS/etc/resolv.conf" ]; then
    cp -L /etc/resolv.conf "$ROOTFS/etc/resolv.conf"
fi

printf '#!/bin/sh\nexit 101\n' > "$ROOTFS/usr/sbin/policy-rc.d"
chmod 0755 "$ROOTFS/usr/sbin/policy-rc.d"
