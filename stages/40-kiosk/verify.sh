#!/usr/bin/env bash
set -euo pipefail

USER_NAME="${BOARD_USER:-sunrise}"

check_overlay_matches "$STAGE_DIR/overlay"

[ -x "$MNT/usr/bin/weston" ] || die "/usr/bin/weston missing or not executable"
[ -x "$MNT/usr/bin/cage" ] || die "/usr/bin/cage missing or not executable"
[ -f "$MNT/home/$USER_NAME/.config/weston.ini" ] || die "/home/$USER_NAME/.config/weston.ini missing"

for p in /etc/apt/sources.list.d/raspi.sources \
         /etc/apt/preferences.d/20-raspberrypi \
         /etc/apt/preferences.d/11-wayland-backports \
         /etc/apt/apt.conf.d/99rpi-gpgv \
         /usr/share/keyrings/raspberrypi-archive-keyring.gpg; do
    [ ! -e "$MNT$p" ] || die "kiosk image should not contain $p"
done
