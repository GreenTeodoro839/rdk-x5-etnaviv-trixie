#!/usr/bin/env bash
set -euo pipefail

rm -f "$ROOTFS/etc/apt/sources.list.d/debian.sources"
cat > "$ROOTFS/etc/apt/sources.list" <<EOF
deb $MIRROR $DEBIAN_SUITE main contrib non-free non-free-firmware
deb $MIRROR ${DEBIAN_SUITE}-updates main contrib non-free non-free-firmware
deb $SEC_MIRROR ${DEBIAN_SUITE}-security main contrib non-free non-free-firmware
deb $MIRROR ${DEBIAN_SUITE}-backports main contrib non-free non-free-firmware
EOF

in_chroot apt-get update
