#!/usr/bin/env bash
set -euo pipefail

if [ ! -x "$ROOTFS/usr/bin/gpgv" ]; then
    apt_install gpgv
fi

apply_overlay "$STAGE_DIR/apt-overlay"
in_chroot apt-get update

"$REPO_ROOT/packages/rdk-wayvnc-compat/build.sh" "$ROOTFS/tmp/rdk-wayvnc-no-raspi-config.deb"
in_chroot dpkg -i /tmp/rdk-wayvnc-no-raspi-config.deb
rm -f "$ROOTFS/tmp/rdk-wayvnc-no-raspi-config.deb"

"$REPO_ROOT/packages/rdk-raindrop-compat/build.sh" "$ROOTFS/tmp/rdk-raindrop-no-lightdm.deb"
in_chroot dpkg -i /tmp/rdk-raindrop-no-lightdm.deb
rm -f "$ROOTFS/tmp/rdk-raindrop-no-lightdm.deb"
