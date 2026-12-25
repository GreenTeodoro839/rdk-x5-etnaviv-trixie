#!/usr/bin/env bash
set -euo pipefail

USER_NAME="${BOARD_USER:-sunrise}"
HOSTNAME_NAME="${BOARD_HOSTNAME:-rdk-x5}"
TIMEZONE_NAME="${BOARD_TIMEZONE:-Asia/Shanghai}"

check_overlay_matches "$STAGE_DIR/overlay"

[ -L "$MNT/etc/localtime" ] || die "/etc/localtime is not a symlink"
[ "$(readlink "$MNT/etc/localtime")" = "/usr/share/zoneinfo/$TIMEZONE_NAME" ] \
    || die "/etc/localtime does not point to /usr/share/zoneinfo/$TIMEZONE_NAME"
[ -f "$MNT/usr/share/zoneinfo/$TIMEZONE_NAME" ] \
    || die "zoneinfo target /usr/share/zoneinfo/$TIMEZONE_NAME missing"
[ -f "$MNT/etc/timezone" ] || die "/etc/timezone missing"
[ "$(cat "$MNT/etc/timezone")" = "$TIMEZONE_NAME" ] \
    || die "/etc/timezone does not match BOARD_TIMEZONE '$TIMEZONE_NAME'"
[ "$(stat -c '%a' "$MNT/etc/timezone")" = "644" ] || die "/etc/timezone mode is not 0644"

[ -f "$MNT/etc/hostname" ] || die "/etc/hostname missing"
[ "$(cat "$MNT/etc/hostname")" = "$HOSTNAME_NAME" ] \
    || die "/etc/hostname does not match BOARD_HOSTNAME '$HOSTNAME_NAME'"
grep -qxF $'127.0.1.1\t'"$HOSTNAME_NAME" "$MNT/etc/hosts" \
    || die "/etc/hosts lacks tab-separated 127.0.1.1 entry for '$HOSTNAME_NAME'"

SUDOERS_FILE="$MNT/etc/sudoers.d/10-${USER_NAME}"
[ -f "$SUDOERS_FILE" ] || die "/etc/sudoers.d/10-${USER_NAME} missing"
[ "$(stat -c '%a' "$SUDOERS_FILE")" = "440" ] \
    || die "/etc/sudoers.d/10-${USER_NAME} mode is not 0440"
[ "$(cat "$SUDOERS_FILE")" = "${USER_NAME} ALL=(ALL) NOPASSWD:ALL" ] \
    || die "/etc/sudoers.d/10-${USER_NAME} content mismatch"

[ -f "$MNT/etc/machine-id" ] || die "/etc/machine-id missing"
[ ! -s "$MNT/etc/machine-id" ] || die "/etc/machine-id is non-empty"
if [ -e "$MNT/var/lib/dbus/machine-id" ] || [ -L "$MNT/var/lib/dbus/machine-id" ]; then
    if ! { [ -L "$MNT/var/lib/dbus/machine-id" ] \
        && [ "$(readlink "$MNT/var/lib/dbus/machine-id")" = "/etc/machine-id" ]; }; then
        die "/var/lib/dbus/machine-id is not a symlink to /etc/machine-id"
    fi
fi

grep -q "^${USER_NAME}:" "$MNT/etc/passwd" || die "user $USER_NAME missing from /etc/passwd"
[ -d "$MNT/home/$USER_NAME" ] || die "home directory /home/$USER_NAME missing"
HOME_UID="$(stat -c '%u' "$MNT/home/$USER_NAME")"
[ "$HOME_UID" -ne 0 ] || die "/home/$USER_NAME is owned by root (uid 0)"

check_service_enabled "multi-user.target.wants/ssh.service" "ssh.service"
check_service_enabled "multi-user.target.wants/NetworkManager.service" "NetworkManager.service"
check_service_enabled "sysinit.target.wants/systemd-timesyncd.service" "systemd-timesyncd.service"
check_service_enabled "getty.target.wants/serial-getty@ttyS0.service" "serial-getty@.service"
