#!/usr/bin/env bash

declare -a BIND_MOUNTS=()

setup_mounts() {
    mkdir -p "$ROOTFS/proc" "$ROOTFS/sys" "$ROOTFS/dev/pts" "$ROOTFS/run"

    mount -t proc proc "$ROOTFS/proc"
    BIND_MOUNTS+=("$ROOTFS/proc")
    mount --bind /sys "$ROOTFS/sys"
    BIND_MOUNTS+=("$ROOTFS/sys")
    mount --bind /dev "$ROOTFS/dev"
    BIND_MOUNTS+=("$ROOTFS/dev")
    mount --bind /dev/pts "$ROOTFS/dev/pts"
    BIND_MOUNTS+=("$ROOTFS/dev/pts")
    mount --bind /run "$ROOTFS/run"
    BIND_MOUNTS+=("$ROOTFS/run")

    if [ -n "${APT_CACHE_DIR:-}" ]; then
        mkdir -p "$APT_CACHE_DIR" "$ROOTFS/var/cache/apt/archives"
        mount --bind "$APT_CACHE_DIR" "$ROOTFS/var/cache/apt/archives"
        BIND_MOUNTS+=("$ROOTFS/var/cache/apt/archives")
    fi
}

_unmount_under() {
    local base="$1" m
    while IFS= read -r m; do
        [ -n "$m" ] || continue
        umount "$m" 2>/dev/null || umount -l "$m" 2>/dev/null || true
    done < <(awk -v b="$base" '$2 == b || index($2, b "/") == 1 { print length($2), $2 }' /proc/mounts \
        | sort -rn -k1,1 | cut -d' ' -f2-)
}

cleanup_mounts() {
    local i m
    for ((i=${#BIND_MOUNTS[@]} - 1; i>=0; i--)); do
        m="${BIND_MOUNTS[$i]}"
        umount "$m" 2>/dev/null || umount -l "$m" 2>/dev/null || true
    done
    _unmount_under "$ROOTFS"
    BIND_MOUNTS=()
}

assert_no_mounts() {
    local leftover
    leftover="$(awk -v b="$ROOTFS" '$2 == b || index($2, b "/") == 1 { print $2 }' /proc/mounts)"
    [ -z "$leftover" ] || die "mounts still present under $ROOTFS: $leftover"
}

in_chroot() {
    chroot "$ROOTFS" /usr/bin/env -i \
        HOME=/root \
        PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
        DEBIAN_FRONTEND=noninteractive \
        LANG=C.UTF-8 LC_ALL=C.UTF-8 \
        "$@"
}

apt_install() {
    in_chroot apt-get install -y --no-install-recommends \
        -o APT::Keep-Downloaded-Packages=true \
        -o Dpkg::Options::=--force-confdef \
        -o Dpkg::Options::=--force-confold \
        "$@"
}
