#!/usr/bin/env bash
set -euo pipefail

USER_NAME="${BOARD_USER:-sunrise}"
HOSTNAME_NAME="${BOARD_HOSTNAME:-rdk-x5}"
TIMEZONE_NAME="${BOARD_TIMEZONE:-Asia/Shanghai}"
[[ "$USER_NAME" =~ ^[a-z_][a-z0-9_-]*$ ]] || die "invalid BOARD_USER: '$USER_NAME'"
[[ "$HOSTNAME_NAME" =~ ^[a-zA-Z0-9.-]+$ ]] || die "invalid BOARD_HOSTNAME: '$HOSTNAME_NAME'"
[[ "$TIMEZONE_NAME" =~ ^[A-Za-z0-9._+-]+(/[A-Za-z0-9._+-]+)*$ ]] || die "invalid BOARD_TIMEZONE: '$TIMEZONE_NAME'"
[ -f "$ROOTFS/usr/share/zoneinfo/$TIMEZONE_NAME" ] || die "zoneinfo file missing for BOARD_TIMEZONE '$TIMEZONE_NAME'"
if [ -n "${BOARD_PASSWORD_FILE:-}" ]; then
    [ -r "$BOARD_PASSWORD_FILE" ] || die "BOARD_PASSWORD_FILE is not readable: $BOARD_PASSWORD_FILE"
    USER_PASS="$(head -n 1 "$BOARD_PASSWORD_FILE")"
else
    USER_PASS="${BOARD_PASSWORD:-sunrise}"
fi

printf '%s\n' "$HOSTNAME_NAME" > "$ROOTFS/etc/hostname"
printf '127.0.0.1\tlocalhost\n127.0.1.1\t%s\n::1\tlocalhost ip6-localhost ip6-loopback\nfe00::0\tip6-localnet\nff00::0\tip6-mcastprefix\nff02::1\tip6-allnodes\nff02::2\tip6-allrouters\n' \
    "$HOSTNAME_NAME" > "$ROOTFS/etc/hosts"

if grep -qE '^# *en_US\.UTF-8' "$ROOTFS/etc/locale.gen"; then
    sed -i 's/^# *en_US\.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' "$ROOTFS/etc/locale.gen"
elif ! grep -qE '^en_US\.UTF-8 UTF-8' "$ROOTFS/etc/locale.gen"; then
    echo 'en_US.UTF-8 UTF-8' >> "$ROOTFS/etc/locale.gen"
fi
in_chroot locale-gen

ln -snf "/usr/share/zoneinfo/$TIMEZONE_NAME" "$ROOTFS/etc/localtime"
printf '%s\n' "$TIMEZONE_NAME" > "$ROOTFS/etc/timezone"
chown root:root "$ROOTFS/etc/timezone"
chmod 0644 "$ROOTFS/etc/timezone"

for grp in sudo video render input audio plugdev netdev; do
    in_chroot getent group "$grp" >/dev/null 2>&1 || in_chroot groupadd "$grp"
done

if in_chroot id -u "$USER_NAME" >/dev/null 2>&1; then
    in_chroot usermod -a -G sudo,video,render,input,audio,plugdev,netdev "$USER_NAME"
else
    in_chroot useradd -m -s /bin/bash -G sudo,video,render,input,audio,plugdev,netdev "$USER_NAME"
fi

printf 'root:%s\n%s:%s\n' "$USER_PASS" "$USER_NAME" "$USER_PASS" | in_chroot chpasswd

printf '%s ALL=(ALL) NOPASSWD:ALL\n' "$USER_NAME" > "$ROOTFS/etc/sudoers.d/10-${USER_NAME}"
chown root:root "$ROOTFS/etc/sudoers.d/10-${USER_NAME}"
chmod 0440 "$ROOTFS/etc/sudoers.d/10-${USER_NAME}"
