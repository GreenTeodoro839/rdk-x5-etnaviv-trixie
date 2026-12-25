#!/usr/bin/env bash
set -euo pipefail

USER_NAME="${BOARD_USER:-sunrise}"
USER_PASS="${BOARD_PASSWORD:-sunrise}"

if grep -qE '^# *en_US\.UTF-8' "$ROOTFS/etc/locale.gen"; then
    sed -i 's/^# *en_US\.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' "$ROOTFS/etc/locale.gen"
elif ! grep -qE '^en_US\.UTF-8 UTF-8' "$ROOTFS/etc/locale.gen"; then
    echo 'en_US.UTF-8 UTF-8' >> "$ROOTFS/etc/locale.gen"
fi
in_chroot locale-gen

for grp in sudo video render input audio plugdev netdev; do
    in_chroot getent group "$grp" >/dev/null 2>&1 || in_chroot groupadd "$grp"
done

if in_chroot id -u "$USER_NAME" >/dev/null 2>&1; then
    in_chroot usermod -a -G sudo,video,render,input,audio,plugdev,netdev "$USER_NAME"
else
    in_chroot useradd -m -s /bin/bash -G sudo,video,render,input,audio,plugdev,netdev "$USER_NAME"
fi

printf 'root:%s\n%s:%s\n' "$USER_PASS" "$USER_NAME" "$USER_PASS" | in_chroot chpasswd

chown root:root "$ROOTFS/etc/sudoers.d/10-sunrise"
chmod 0440 "$ROOTFS/etc/sudoers.d/10-sunrise"
