#!/usr/bin/env bash
set -euo pipefail

USER_NAME="${BOARD_USER:-sunrise}"

check_overlay_matches "$STAGE_DIR/overlay"

[ -f "$MNT/etc/sudoers.d/10-sunrise" ] || die "/etc/sudoers.d/10-sunrise missing"
[ "$(stat -c '%a' "$MNT/etc/sudoers.d/10-sunrise")" = "440" ] \
    || die "/etc/sudoers.d/10-sunrise mode is not 0440"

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
