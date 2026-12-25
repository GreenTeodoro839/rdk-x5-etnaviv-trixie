#!/usr/bin/env bash
set -euo pipefail

USER_NAME="${BOARD_USER:-sunrise}"
USER_UID="$(stat -c '%u' "$ROOTFS/home/$USER_NAME")"
USER_GID="$(stat -c '%g' "$ROOTFS/home/$USER_NAME")"

install -d -o "$USER_UID" -g "$USER_GID" -m 0755 "$ROOTFS/home/$USER_NAME/.config"
install -o "$USER_UID" -g "$USER_GID" -m 0644 \
    "$ROOTFS/etc/xdg/weston/weston.ini" \
    "$ROOTFS/home/$USER_NAME/.config/weston.ini"
