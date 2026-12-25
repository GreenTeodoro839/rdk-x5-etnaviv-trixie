#!/usr/bin/env bash
set -euo pipefail

USER_NAME="${BOARD_USER:-sunrise}"

install -d -o root -g root -m 0755 "$ROOTFS/etc/greetd"
sed "s|@BOARD_USER@|${USER_NAME}|g" "$STAGE_DIR/templates/greetd.config.toml" \
    > "$ROOTFS/etc/greetd/config.toml.tmp"
chown root:root "$ROOTFS/etc/greetd/config.toml.tmp"
chmod 0644 "$ROOTFS/etc/greetd/config.toml.tmp"
mv "$ROOTFS/etc/greetd/config.toml.tmp" "$ROOTFS/etc/greetd/config.toml"

in_chroot id -u _greetd >/dev/null 2>&1 || die "_greetd user missing (greetd package not installed)"
GREETER_GROUPS="video,render,input"
for grp in video render input; do
    in_chroot getent group "$grp" >/dev/null 2>&1 || in_chroot groupadd "$grp"
done
if in_chroot getent group seatd >/dev/null 2>&1; then
    GREETER_GROUPS="${GREETER_GROUPS},seatd"
fi
in_chroot usermod -a -G "$GREETER_GROUPS" _greetd
GREETD_HOME="$(awk -F: '$1 == "_greetd" {print $6; exit}' "$ROOTFS/etc/passwd")"
case "$GREETD_HOME" in
    /var/*|/home/*)
        install -d -m 0700 "$ROOTFS$GREETD_HOME"
        chown "$(in_chroot id -u _greetd):$(in_chroot id -g _greetd)" "$ROOTFS$GREETD_HOME"
        ;;
esac

in_chroot apt-get autoremove --purge -y
in_chroot apt-get check

CROSS_CC="${CROSS_CC:-aarch64-linux-gnu-gcc}"
command -v "$CROSS_CC" >/dev/null 2>&1 \
    || die "CROSS_CC '$CROSS_CC' not found on host (needed to build rpcc About plugin)"

RPCC_TMP="$(mktemp -d /tmp/rdk-rpcc-about.XXXXXX)"
trap 'rm -rf "$RPCC_TMP"' EXIT
RPCC_ABOUT_SO="$RPCC_TMP/librpcc_about.so"
make -B -C "$REPO_ROOT/packages/rdk-rpcc-about" \
    CROSS_CC="$CROSS_CC" SYSROOT="$ROOTFS" OUT="$RPCC_ABOUT_SO"

install -d -o root -g root -m 0755 "$ROOTFS/usr/lib/aarch64-linux-gnu/rpcc-diverted"
in_chroot dpkg-divert --package rdk-x5-desktop --add --rename \
    --divert /usr/lib/aarch64-linux-gnu/rpcc-diverted/librpcc_about.so.rpi \
    /usr/lib/aarch64-linux-gnu/rpcc/librpcc_about.so
install -D -o root -g root -m 0644 "$RPCC_ABOUT_SO" \
    "$ROOTFS/usr/lib/aarch64-linux-gnu/rpcc/librpcc_about.so"
rm -rf "$RPCC_TMP"
trap - EXIT

for grp in shadow render video; do
    in_chroot getent group "$grp" >/dev/null 2>&1 || in_chroot groupadd "$grp"
done
in_chroot systemd-sysusers /usr/lib/sysusers.d/vnc.conf
if ! in_chroot id -u vnc >/dev/null 2>&1; then
    in_chroot useradd -r -d /nonexistent -s /usr/sbin/nologin vnc
fi
in_chroot usermod -a -G shadow,render,video vnc
VNC_GID="$(in_chroot id -g vnc)"
chown 0:"$VNC_GID" "$ROOTFS/etc/wayvnc" "$ROOTFS/etc/wayvnc/config"
chmod 0750 "$ROOTFS/etc/wayvnc"
chmod 0640 "$ROOTFS/etc/wayvnc/config"

[ -x "$ROOTFS/usr/bin/glib-compile-schemas" ] || die "glib-compile-schemas missing"
in_chroot /usr/bin/glib-compile-schemas /usr/share/glib-2.0/schemas

USER_UID="$(stat -c '%u' "$ROOTFS/home/$USER_NAME")"
USER_GID="$(stat -c '%g' "$ROOTFS/home/$USER_NAME")"
HOME_DIR="$ROOTFS/home/$USER_NAME"

for f in rc.xml menu.xml environment autostart; do
    install -D -m 0644 "$ROOTFS/etc/xdg/labwc/$f" "$HOME_DIR/.config/labwc/$f"
done
chmod 0755 "$HOME_DIR/.config/labwc/autostart"

install -D -m 0644 "$ROOTFS/etc/xdg/wf-panel-pi/wf-panel-pi.ini" \
    "$HOME_DIR/.config/wf-panel-pi/wf-panel-pi.ini"
for f in pcmanfm.conf desktop-items-0.conf; do
    install -D -m 0644 "$ROOTFS/etc/xdg/pcmanfm/default/$f" \
        "$HOME_DIR/.config/pcmanfm/default/$f"
done
install -D -m 0644 "$ROOTFS/etc/gtk-3.0/settings.ini" \
    "$HOME_DIR/.config/gtk-3.0/settings.ini"
install -D -m 0644 "$ROOTFS/etc/xsettingsd/xsettingsd.conf" \
    "$HOME_DIR/.config/xsettingsd/xsettingsd.conf"

mkdir -p "$HOME_DIR/Desktop"
chown -R "$USER_UID:$USER_GID" "$HOME_DIR"

in_chroot /sbin/ldconfig
