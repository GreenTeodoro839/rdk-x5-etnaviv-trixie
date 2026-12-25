#!/usr/bin/env bash
set -euo pipefail

validate_rootfs_path "$ROOTFS"
cleanup_mounts
assert_no_mounts

BOOTSTRAP_TAR="$CACHE_DIR/bootstrap/${DEBIAN_SUITE}-${TARGET_ARCH}.tar.zst"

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

if [ ! -f "$BOOTSTRAP_TAR" ]; then
    require_cmd debootstrap tar zstd
    mkdir -p "$(dirname "$BOOTSTRAP_TAR")" "$WORK_DIR"
    TMP_BS="$(mktemp -d "$WORK_DIR/bootstrap.XXXXXX")"
    trap '_bs_cleanup "$TMP_BS"' EXIT

    log "Running debootstrap ($DEBIAN_SUITE $TARGET_ARCH) into $TMP_BS ..."
    debootstrap --arch="$TARGET_ARCH" --variant=minbase "$DEBIAN_SUITE" "$TMP_BS" "$MIRROR"

    log "Caching clean bootstrap tarball at $BOOTSTRAP_TAR ..."
    tar --zstd --numeric-owner -C "$TMP_BS" -cf "${BOOTSTRAP_TAR}.tmp" .
    mv "${BOOTSTRAP_TAR}.tmp" "$BOOTSTRAP_TAR"

    trap - EXIT
    _bs_cleanup "$TMP_BS"
fi

log "Unpacking clean bootstrap tarball into $ROOTFS ..."
rm -rf "$ROOTFS"
mkdir -p "$ROOTFS"
tar --zstd --numeric-owner -xpf "$BOOTSTRAP_TAR" -C "$ROOTFS"

if [ ! -s "$ROOTFS/etc/resolv.conf" ]; then
    cp -L /etc/resolv.conf "$ROOTFS/etc/resolv.conf"
fi

printf '#!/bin/sh\nexit 101\n' > "$ROOTFS/usr/sbin/policy-rc.d"
chmod 0755 "$ROOTFS/usr/sbin/policy-rc.d"
