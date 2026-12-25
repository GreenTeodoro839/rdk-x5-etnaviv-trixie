#!/bin/bash
# verify-image.sh — Read-only loop-mount verification of a packed RDK X5 SD card image
#
# Usage: sudo ./scripts/verify-image.sh [IMG] [KERNEL_OUT]
#        (DESKTOP=1 verifies the labwc 0.20.2/RPi Wayland shell/wayvnc/greetd desktop stack too;
#         it auto-detects the desktop from /etc/greetd/config.toml when unset)
set -euo pipefail

export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

SCRIPT_DIR="$(cd -- "$(dirname -- "$(readlink -f -- "$0")")" && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"

IMG="${1:-${IMG:-/mnt/rdk-build/out/rdk-x5-trixie-etnaviv.img}}"
KERNEL_OUT="${2:-${KERNEL_OUT:-/mnt/rdk-build/out/kernel}}"

log() { printf '==> [%s] %s\n' "$(date '+%H:%M:%S')" "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || die "must be run as root (use sudo)"
[ -f "$IMG" ] || die "image not found: $IMG"
[ -f "$KERNEL_OUT/Image" ] || die "KERNEL_OUT/Image not found: $KERNEL_OUT/Image"

LOOP=""
MNT=""
cleanup() {
    local rc=$?
    set +e
    if [ -n "$MNT" ] && mountpoint -q "$MNT" 2>/dev/null; then
        umount "$MNT" 2>/dev/null || umount -l "$MNT" 2>/dev/null
    fi
    [ -n "$MNT" ] && rmdir "$MNT" 2>/dev/null || true
    [ -n "$LOOP" ] && losetup -d "$LOOP" 2>/dev/null || true
    exit "$rc"
}
trap cleanup EXIT

LOOP="$(losetup -r --find --show --partscan "$IMG")"
for _ in $(seq 1 30); do
    [ -b "${LOOP}p2" ] && break
    sleep 0.2
done
[ -b "${LOOP}p2" ] || die "loop partition ${LOOP}p2 not found"

MNT="$(mktemp -d)"
mount -o ro "${LOOP}p2" "$MNT"

KVER="$(find "$KERNEL_OUT/modules/lib/modules" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort | head -n1)"
[ -n "$KVER" ] || die "no kernel version dir under $KERNEL_OUT/modules/lib/modules"

log "Verifying kernel, DTB, and modules ($KVER) ..."
cmp -s "$MNT/boot/Image" "$KERNEL_OUT/Image" || die "/boot/Image mismatch"
cmp -s "$MNT/boot/hobot/x5-rdk-v1p0.dtb" "$KERNEL_OUT/dtbs/x5-rdk-v1p0.dtb" || die "x5-rdk-v1p0.dtb mismatch"
for mod in \
    "kernel/drivers/gpu/drm/etnaviv/etnaviv.ko" \
    "kernel/drivers/gpu/drm/verisilicon/vs_drm.ko" \
    "kernel/drivers/media/platform/chips-media/wave5/wave5.ko"; do
    cmp -s "$MNT/lib/modules/$KVER/$mod" "$KERNEL_OUT/modules/lib/modules/$KVER/$mod" || die "module mismatch: $mod"
done
[ -s "$MNT/lib/modules/$KVER/modules.dep" ] || die "modules.dep missing or empty"
echo "  OK: Image, DTB, etnaviv.ko, vs_drm.ko, wave5.ko, modules.dep"

log "Verifying Mesa 26.3.3, GLVND, and ld.so.cache ..."
[ -f "$MNT/usr/local/lib/aarch64-linux-gnu/libgallium-26.3.3.so" ] || die "Mesa 26.3.3 libgallium missing"
[ -f "$MNT/etc/ld.so.conf.d/00-mesa263.conf" ] || die "00-mesa263.conf missing"
[ -f "$MNT/usr/share/glvnd/egl_vendor.d/10_mesa263.json" ] || die "10_mesa263.json missing"
# Buffer the strings output once and grep the buffer: `strings ... | grep -q`
# dies with SIGPIPE (exit 141) under `set -o pipefail` as soon as
# ld.so.cache outgrows the 64KB pipe buffer (it does once the desktop
# stack's librsvg2-common & friends are installed).
LD_CACHE_STRINGS="$(strings "$MNT/etc/ld.so.cache")"
grep -Fq '/usr/local/lib/aarch64-linux-gnu/libgallium-26.3.3.so' <<<"$LD_CACHE_STRINGS" \
    || die "ld.so.cache does not include Mesa 26.3.3"
echo "  OK: libgallium-26.3.3.so ($(sha256sum "$MNT/usr/local/lib/aarch64-linux-gnu/libgallium-26.3.3.so" | awk '{print substr($1,1,12)}')...) + ld.so.cache"

log "Verifying Mesa 26.3.3 GLX (libGLX_mesa.so.0 for XWayland GLX clients) ..."
[ -f "$MNT/usr/local/lib/aarch64-linux-gnu/libGLX_mesa.so.0" ] || die "libGLX_mesa.so.0 missing (Mesa 26.3.3 built without -Dglx=dri?)"
grep -Fq '/usr/local/lib/aarch64-linux-gnu/libGLX_mesa.so.0' <<<"$LD_CACHE_STRINGS" \
    || die "ld.so.cache does not include libGLX_mesa.so.0"
echo "  OK: libGLX_mesa.so.0 present + in ld.so.cache"

log "Verifying /etc/environment, modprobe blacklists, Wave5 firmware, and rdk-wayland toolkit ..."
grep -qx 'ETNA_MESA_DEBUG=no_ts' "$MNT/etc/environment" || die "ETNA_MESA_DEBUG=no_ts missing from /etc/environment"
grep -qx 'blacklist galcore' "$MNT/etc/modprobe.d/blacklist-galcore.conf" || die "blacklist-galcore.conf missing"
grep -qx 'blacklist hobot_vpu' "$MNT/etc/modprobe.d/blacklist-hobot-vpu.conf" || die "blacklist-hobot-vpu.conf missing"
if [ -n "${WAVE5_FW:-}" ] && [ -f "$WAVE5_FW" ]; then
    cmp -s "$MNT/lib/firmware/cnm/wave521cl_x5_codec_fw.bin" "$WAVE5_FW" || die "Wave5 VPU firmware mismatch"
    echo "  OK: /lib/firmware/cnm/wave521cl_x5_codec_fw.bin matches $WAVE5_FW"
fi
for f in run-chromium verify check-scanout.py weston-rgb565.ini bands.html; do
    cmp -s "$MNT/home/sunrise/rdk-wayland/$f" "$REPO_ROOT/tools/rdk-wayland/$f" || die "rdk-wayland/$f mismatch"
done
[ -f "$MNT/home/sunrise/webgl-bench.html" ] || die "webgl-bench.html missing"
echo "  OK: /etc/environment, blacklists, and rdk-wayland toolkit match repository"

log "Verifying /etc/machine-id is cleared for unique per-board first-boot ID ..."
[ -f "$MNT/etc/machine-id" ] || die "/etc/machine-id missing"
[ ! -s "$MNT/etc/machine-id" ] || die "/etc/machine-id is non-empty (boards flashed from this image would share machine-id / eth0 MAC)"
if [ -e "$MNT/var/lib/dbus/machine-id" ] || [ -L "$MNT/var/lib/dbus/machine-id" ]; then
    [ -L "$MNT/var/lib/dbus/machine-id" ] && [ "$(readlink "$MNT/var/lib/dbus/machine-id")" = "/etc/machine-id" ] \
        || die "/var/lib/dbus/machine-id is not a symlink to /etc/machine-id"
fi
echo "  OK: /etc/machine-id is empty (0 bytes) and /var/lib/dbus/machine-id symlinks to it"

log "Verifying online first-boot rootfs auto-expansion service (rdk-grow-rootfs) ..."
for bin in /usr/bin/growpart /usr/sbin/sfdisk /usr/sbin/resize2fs /usr/sbin/dumpe2fs; do
    [ -x "$MNT$bin" ] || die "rootfs resize dependency missing: $bin"
done
cmp -s "$MNT/usr/local/sbin/rdk-grow-rootfs" "$REPO_ROOT/systemd/rdk-grow-rootfs" \
    || die "/usr/local/sbin/rdk-grow-rootfs mismatch (image vs repository)"
[ -x "$MNT/usr/local/sbin/rdk-grow-rootfs" ] \
    || die "/usr/local/sbin/rdk-grow-rootfs is not executable"
cmp -s "$MNT/etc/systemd/system/rdk-grow-rootfs.service" "$REPO_ROOT/systemd/rdk-grow-rootfs.service" \
    || die "/etc/systemd/system/rdk-grow-rootfs.service mismatch (image vs repository)"
[ -L "$MNT/etc/systemd/system/local-fs.target.wants/rdk-grow-rootfs.service" ] \
    || die "rdk-grow-rootfs.service is not enabled in local-fs.target.wants"
echo "  OK: growpart/sfdisk/resize2fs + rdk-grow-rootfs.service enabled on local-fs.target"

if [ -f "$MNT/etc/rdk-x5-build-manifest.txt" ]; then
    log "Image embedded build manifest (/etc/rdk-x5-build-manifest.txt):"
    sed 's/^/  /' "$MNT/etc/rdk-x5-build-manifest.txt"
fi

# ---------------------------------------------------------------------------
# Desktop stack verification (DESKTOP=1; auto-detected via greetd config)
# ---------------------------------------------------------------------------
DESKTOP="${DESKTOP:-}"
if [ -z "$DESKTOP" ] && [ -f "$MNT/etc/greetd/config.toml" ] \
        && grep -q 'rdk-desktop-session' "$MNT/etc/greetd/config.toml"; then
    DESKTOP=1
fi
if [ "$DESKTOP" = 1 ]; then
    log "Verifying desktop stack (DESKTOP=1): labwc 0.20.2 + Raspberry Pi Wayland shell + wayvnc + greetd ..."

    for bin in \
        /usr/bin/labwc /usr/bin/wayvnc /usr/bin/wayvncctl /usr/bin/Xwayland \
        /usr/bin/wf-panel-pi /usr/bin/wfpanelctl /usr/bin/pcmanfm /usr/bin/lxterminal \
        /usr/bin/geany /usr/bin/pishutdown /usr/bin/rpcc /usr/bin/pavucontrol \
        /usr/bin/lxpolkit /usr/bin/xsettingsd \
        /usr/bin/wlr-randr /usr/bin/kanshi /usr/bin/swaybg /usr/bin/wlrctl \
        /usr/bin/grim /usr/bin/slurp /usr/bin/tuigreet \
        /usr/lib/systemd/system/greetd.service \
        /usr/lib/systemd/system/wayvnc.service \
        /usr/lib/systemd/system/wayvnc-control.service \
        /usr/lib/systemd/system/wayvnc-generate-keys.service \
        /usr/sbin/wayvnc-control.py \
        /usr/sbin/wayvnc-generate-keys.sh \
        /lib/security/pam_allow_desktopuser.so \
        /etc/pam.d/wayvnc \
        /usr/lib/sysusers.d/vnc.conf \
        /usr/lib/aarch64-linux-gnu/rpcc/librpcc_pipanel.so \
        /usr/lib/aarch64-linux-gnu/rpcc/librpcc_wf-panel-pi.so \
        /usr/lib/aarch64-linux-gnu/wf-panel-pi/libsmenu.so \
        /usr/lib/aarch64-linux-gnu/wf-panel-pi/liblaunchers.so \
        /usr/lib/aarch64-linux-gnu/wf-panel-pi/libtray.so \
        /usr/lib/aarch64-linux-gnu/wf-panel-pi/libwindow-list.so \
        /usr/lib/aarch64-linux-gnu/wf-panel-pi/libspacing.so \
        /usr/lib/aarch64-linux-gnu/wf-panel-pi/libnetman.so \
        /usr/lib/aarch64-linux-gnu/wf-panel-pi/libvolumepulse.so \
        /usr/lib/aarch64-linux-gnu/wf-panel-pi/libbluetooth.so \
        /usr/lib/aarch64-linux-gnu/wf-panel-pi/libclock.so \
        /usr/lib/aarch64-linux-gnu/wf-panel-pi/libejecter.so \
        /usr/lib/aarch64-linux-gnu/wf-panel-pi/libcpu.so \
        /usr/lib/menu-cache/menu-cached \
        /usr/share/applications/pcmanfm.desktop \
        /usr/share/applications/lxterminal.desktop \
        /usr/share/themes/PiXtrix/index.theme \
        /usr/share/icons/PiXtrix/index.theme \
        /usr/share/icons/PiXtrix/cursors \
        /usr/share/rpd-wallpaper/sunrise.jpg \
        /etc/xdg/menus/lxde-applications.menu; do
        [ -e "$MNT$bin" ] || die "desktop file/binary missing: $bin"
    done
    [ -s "$MNT/usr/share/glib-2.0/schemas/gschemas.compiled" ] \
        || die "gschemas.compiled missing or empty"
    RPCC_ABOUT_REL="/usr/lib/aarch64-linux-gnu/rpcc/librpcc_about.so"
    RPCC_ABOUT_DIV="/usr/lib/aarch64-linux-gnu/rpcc-diverted/librpcc_about.so.rpi"
    [ -f "$MNT$RPCC_ABOUT_DIV" ] \
        || die "rpcc About plugin diversion backup missing: $RPCC_ABOUT_DIV"
    [ ! -e "$MNT${RPCC_ABOUT_REL}.rpi" ] \
        || die "stray ${RPCC_ABOUT_REL}.rpi inside rpcc plugin dir would create a duplicate About tab"
    grep -qa '/sys/class/socinfo/ddr_size' "$MNT$RPCC_ABOUT_REL" \
        || die "librpcc_about.so is not the RDK X5 build (socinfo ddr_size marker missing)"
    echo "  OK: labwc, wayvnc(+ctl), Xwayland, wf-panel-pi (+ all configured widgets),"
    echo "      pcmanfm-pi, lxterminal, geany, pishutdown, rpcc + pipanel plugin, lxpolkit,"
    echo "      xsettingsd, PiXtrix theme/icons/cursors, rpd-wallpaper, lxde-applications.menu"

    # dpkg status checks: labwc 0.20.x, RPi wayvnc 0.10.x (+ libneatvnc1 /
    # libaml1), and zero Xfce packages installed.
    dpkg_status_field() {
        awk -v pkg="$1" -v fld="$2" '
            $1 == "Package:" && $2 == pkg { in_pkg=1; next }
            in_pkg && $1 == fld ":" { sub(/^[^:]*:[ \t]*/, ""); print; exit }
            in_pkg && /^$/ { in_pkg=0 }
        ' "$MNT/var/lib/dpkg/status"
    }
    dpkg_status_installed() {
        [ "$(dpkg_status_field "$1" Status)" = "install ok installed" ]
    }

    LABWC_VER="$(dpkg_status_field labwc Version)"
    dpkg_status_installed labwc || die "labwc is not installed in dpkg status"
    case "$LABWC_VER" in
        0.20.*) ;;
        *) die "labwc version is '$LABWC_VER', expected 0.20.x (RPi archive pin broken?)" ;;
    esac
    WLROOTS_VER="$(dpkg_status_field libwlroots-0.20 Version)"
    dpkg_status_installed libwlroots-0.20 || die "libwlroots-0.20 is not installed"
    case "$WLROOTS_VER" in
        0.20.*) ;;
        *) die "libwlroots-0.20 version is '$WLROOTS_VER', expected 0.20.x" ;;
    esac
    WAYVNC_VER="$(dpkg_status_field wayvnc Version)"
    dpkg_status_installed wayvnc || die "wayvnc is not installed in dpkg status"
    case "$WAYVNC_VER" in
        0.10.*) ;;
        *) die "wayvnc version is '$WAYVNC_VER', expected RPi 0.10.x" ;;
    esac
    NEATVNC_VER="$(dpkg_status_field libneatvnc1 Version)"
    dpkg_status_installed libneatvnc1 || die "libneatvnc1 is not installed"
    case "$NEATVNC_VER" in
        1.0.*) ;;
        *) die "libneatvnc1 version is '$NEATVNC_VER', expected 1.0.x" ;;
    esac
    AML_VER="$(dpkg_status_field libaml1 Version)"
    dpkg_status_installed libaml1 || die "libaml1 is not installed"
    case "$AML_VER" in
        1.0.*) ;;
        *) die "libaml1 version is '$AML_VER', expected 1.0.x" ;;
    esac
    dpkg_status_installed rdk-wayvnc-no-raspi-config \
        || die "rdk-wayvnc-no-raspi-config dummy provider is not installed"
    for p in raspi-config raspi-config-core raspi-utils-core libgpiolib0 \
             rpd-common pcmanfm \
             xfce4-panel xfce4-terminal xfce4-settings thunar mousepad exo-utils xfconf \
             network-manager-applet nm-connection-editor; do
        if dpkg_status_installed "$p"; then
            die "forbidden package '$p' is installed (status: install ok installed)"
        fi
    done
    XFCE_LEFT="$(awk '
        /^Package:/ { pkg=$2 }
        /^Status: install ok installed$/ && pkg ~ /^(xfce4|libxfce4|libxfconf|xfconf|libgarcon|libthunarx|thunar|mousepad|libmousepad|libexo-|exo-utils)/ { print pkg }
    ' "$MNT/var/lib/dpkg/status")"
    [ -z "$XFCE_LEFT" ] || die "leftover Xfce packages still installed: $XFCE_LEFT"
    echo "  OK: dpkg versions: labwc=$LABWC_VER, libwlroots-0.20=$WLROOTS_VER, wayvnc=$WAYVNC_VER, libneatvnc1=$NEATVNC_VER, libaml1=$AML_VER"
    echo "      no raspi-config* / raspi-utils-core / rpd-common / pcmanfm conflict / Xfce packages installed"

    # Xfce binaries, system configs and user configs must be completely gone.
    for p in /usr/bin/xfce4-panel /usr/bin/xfce4-terminal /usr/bin/thunar \
             /usr/bin/mousepad /usr/bin/xfce4-settings-manager \
             /etc/xdg/xfce4 /home/sunrise/.config/xfce4 /home/sunrise/.config/xfce4-panel; do
        [ ! -e "$MNT$p" ] && [ ! -L "$MNT$p" ] || die "leftover Xfce path present: $p"
    done
    echo "  OK: zero Xfce binaries, /etc/xdg/xfce4 or sunrise Xfce configs remain"

    # RDK scripts and system-wide desktop config files match repository byte-for-byte.
    cmp -s "$MNT/usr/local/bin/rdk-desktop-session" "$REPO_ROOT/desktop/bin/rdk-desktop-session" \
        || die "desktop/bin/rdk-desktop-session mismatch (image vs repository)"
    [ ! -e "$MNT/usr/local/bin/rdk-vnc" ] \
        || die "legacy /usr/local/bin/rdk-vnc must not exist (removed in favor of native systemd wayvnc)"
    while IFS=' ' read -r src dst; do
        [ -n "$src" ] || continue
        cmp -s "$MNT/$dst" "$REPO_ROOT/desktop/$src" \
            || die "desktop/$src mismatch at /$dst (image vs repository)"
    done <<'EOF_CMP'
labwc/rc.xml etc/xdg/labwc/rc.xml
labwc/menu.xml etc/xdg/labwc/menu.xml
labwc/environment etc/xdg/labwc/environment
labwc/autostart etc/xdg/labwc/autostart
rdk-desktop.default etc/default/rdk-desktop
chromium/rdk-wayland etc/chromium.d/rdk-wayland
wayvnc/config etc/wayvnc/config
wayvnc/wayvnc-rdk-x5.conf etc/systemd/system/wayvnc.service.d/rdk-x5.conf
wayvnc/wayvnc-control-rdk-x5.conf etc/systemd/system/wayvnc-control.service.d/rdk-x5.conf
greetd/config.toml etc/greetd/config.toml
polkit/50-rdk-networkmanager.rules etc/polkit-1/rules.d/50-rdk-networkmanager.rules
apt/raspberrypi-archive-keyring.gpg usr/share/keyrings/raspberrypi-archive-keyring.gpg
apt/raspi.sources etc/apt/sources.list.d/raspi.sources
apt/20-raspberrypi etc/apt/preferences.d/20-raspberrypi
apt/11-wayland-backports etc/apt/preferences.d/11-wayland-backports
apt/99rpi-gpgv etc/apt/apt.conf.d/99rpi-gpgv
wf-panel-pi/wf-panel-pi.ini etc/xdg/wf-panel-pi/wf-panel-pi.ini
pcmanfm/pcmanfm.conf etc/xdg/pcmanfm/default/pcmanfm.conf
pcmanfm/desktop-items-0.conf etc/xdg/pcmanfm/default/desktop-items-0.conf
gtk/gtk-3.0-settings.ini etc/gtk-3.0/settings.ini
xsettingsd/xsettingsd.conf etc/xsettingsd/xsettingsd.conf
glib-schemas/10_rdk-desktop.gschema.override usr/share/glib-2.0/schemas/10_rdk-desktop.gschema.override
EOF_CMP
    echo "  OK: RDK scripts, labwc, wf-panel-pi, pcmanfm, GTK, xsettingsd, glib override,"
    echo "      raspi.sources / pin files / keyring / 99rpi-gpgv and polkit rule match repository"

    # APT pin policy sanity: default RPi pin must be -1, preferences files must
    # not use C++ '//' comments (apt_preferences(5) rejects them), wayvnc must
    # be allowlisted, and mesa/chromium/rpd-common must never be allowlisted.
    for pref in "$MNT/etc/apt/preferences.d/20-raspberrypi" \
                "$MNT/etc/apt/preferences.d/11-wayland-backports"; do
        if grep -q '^[[:space:]]*//' "$pref"; then
            die "$pref contains invalid '//' comments (apt_preferences requires '#')"
        fi
    done
    grep -q 'Pin-Priority: -1' "$MNT/etc/apt/preferences.d/20-raspberrypi" \
        || die "20-raspberrypi lacks default Pin-Priority: -1"
    grep -qE '^Package:.*\bwayvnc\b' "$MNT/etc/apt/preferences.d/20-raspberrypi" \
        || die "wayvnc 0.10.x must be allowlisted in 20-raspberrypi"
    if grep -E '^Package:.*\b(mesa|chromium|rpd-common|raspi-config|raspi-utils)\b' "$MNT/etc/apt/preferences.d/20-raspberrypi"; then
        die "mesa/chromium/rpd-common/raspi-config must never be pinned from archive.raspberrypi.com"
    fi
    grep -qx '\[\*\]' "$MNT/etc/xdg/pcmanfm/default/desktop-items-0.conf" \
        || die "desktop-items-0.conf must use the [*] section header for pcmanfm-pi"

    # Seeded user config files (non-destructive after first-boot seeding).
    for rel in .config/labwc/rc.xml .config/labwc/menu.xml \
               .config/labwc/environment .config/labwc/autostart \
               .config/wf-panel-pi/wf-panel-pi.ini \
               .config/pcmanfm/default/pcmanfm.conf \
               .config/pcmanfm/default/desktop-items-0.conf \
               .config/gtk-3.0/settings.ini \
               .config/xsettingsd/xsettingsd.conf; do
        [ -f "$MNT/home/sunrise/$rel" ] || die "seeded user file missing: /home/sunrise/$rel"
    done
    [ -d "$MNT/home/sunrise/Desktop" ] || die "/home/sunrise/Desktop directory missing"
    cmp -s "$MNT/home/sunrise/.config/labwc/rc.xml" "$REPO_ROOT/desktop/labwc/rc.xml" \
        || die "/home/sunrise/.config/labwc/rc.xml missing or diverged from repository"
    cmp -s "$MNT/home/sunrise/.config/wf-panel-pi/wf-panel-pi.ini" "$REPO_ROOT/desktop/wf-panel-pi/wf-panel-pi.ini" \
        || die "/home/sunrise/.config/wf-panel-pi/wf-panel-pi.ini missing or diverged from repository"
    grep -q '^LABWC_FALLBACK_OUTPUT=NOOP-fallback' "$MNT/home/sunrise/.config/labwc/environment" \
        || die "LABWC_FALLBACK_OUTPUT=NOOP-fallback missing from labwc environment"
    grep -q '^gtk-theme-name=PiXtrix' "$MNT/home/sunrise/.config/gtk-3.0/settings.ini" \
        || die "seeded gtk-3.0/settings.ini does not use PiXtrix"

    # Both the system-wide and seeded autostart must wire kanshi (HDMI hotplug
    # fix), wf-panel-pi and pcmanfm, and never start legacy Xfce/nm-applet.
    for f in "$MNT/etc/xdg/labwc/autostart" "$MNT/home/sunrise/.config/labwc/autostart"; do
        grep -q kanshi "$f" || die "$f does not reference kanshi (HDMI hotplug mode fix missing)"
        grep -q wf-panel-pi "$f" || die "$f does not start wf-panel-pi"
        grep -q pcmanfm "$f" || die "$f does not start pcmanfm"
        if grep -Eq 'xfce4-panel|nm-applet' "$f"; then
            die "$f still references legacy xfce4-panel or nm-applet"
        fi
        if grep -q 'rdk-vnc start' "$f"; then
            die "$f still starts legacy rdk-vnc supervisor (VNC is managed by systemd now)"
        fi
    done

    # Validate labwc 0.20 rc.xml semantics: <openbox_config> root in the Openbox
    # namespace (required by librpcc_pipanel.so's XPath /o:openbox_config/o:theme),
    # PiXtrix theme, and Root Left Press is a no-op (no child <action>) while
    # Root Right Press opens root-menu.
    python3 - "$MNT/etc/xdg/labwc/rc.xml" "$MNT/home/sunrise/.config/labwc/rc.xml" <<'EOF_PY'
import sys
import xml.etree.ElementTree as ET
ns_uri = 'http://openbox.org/3.4/rc'
ns = {'o': ns_uri}
for path in sys.argv[1:]:
    root = ET.parse(path).getroot()
    assert root.tag == '{%s}openbox_config' % ns_uri, \
        f'{path}: root must be {{http://openbox.org/3.4/rc}}openbox_config, got {root.tag}'
    name = root.find('./o:theme/o:name', ns)
    assert name is not None and (name.text or '').strip() == 'PiXtrix', 'theme name must be PiXtrix'
    mouse = root.find('./o:mouse', ns)
    assert mouse is not None and mouse.find('o:default', ns) is not None, 'mouse <default/> missing'
    ctx = mouse.find("./o:context[@name='Root']", ns)
    assert ctx is not None, 'mouse Root context missing'
    left = ctx.find("./o:mousebind[@button='Left'][@action='Press']", ns)
    right = ctx.find("./o:mousebind[@button='Right'][@action='Press']", ns)
    assert left is not None and len(list(left)) == 0, 'Root Left Press must have no child actions'
    assert right is not None, 'Root Right Press missing'
    show = right.find("./o:action[@name='ShowMenu']", ns)
    assert show is not None and show.get('menu') == 'root-menu', 'Root Right Press must ShowMenu root-menu'
EOF_PY
    echo "  OK: seeded user configs, PiXtrix rc.xml (Root Left no-op / Right root-menu),"
    echo "      autostart runs kanshi + wf-panel-pi + pcmanfm (no xfce4-panel / nm-applet)"

    # Every file and directory under /home/sunrise/.config (and .local, when
    # present) must belong to sunrise — root-owned intermediates break user
    # session daemons (pcmanfm, wf-panel-pi, lxpolkit, ...) on first boot.
    SUNRISE_UIDGID="$(stat -c '%u:%g' "$MNT/home/sunrise")"
    SUNRISE_UID="${SUNRISE_UIDGID%%:*}"
    SUNRISE_GID="${SUNRISE_UIDGID#*:}"
    [ "$SUNRISE_UID" -gt 0 ] \
        || die "/home/sunrise is owned by uid:gid $SUNRISE_UIDGID (must be a real user)"
    for d in .config .local Desktop; do
        [ -d "$MNT/home/sunrise/$d" ] || continue
        bad="$(find "$MNT/home/sunrise/$d" \( ! -uid "$SUNRISE_UID" -o ! -gid "$SUNRISE_GID" \) -print -quit)"
        [ -z "$bad" ] \
            || die "/home/sunrise/$d contains entries not owned by $SUNRISE_UIDGID (first: $bad)"
    done
    echo "  OK: /home/sunrise/{.config,.local,Desktop} fully owned by uid:gid $SUNRISE_UIDGID"

    # greetd must own VT1: service enabled (display-manager alias) and the
    # conflicting getty@tty1 masked.
    [ -L "$MNT/etc/systemd/system/display-manager.service" ] \
        || die "greetd.service is not enabled (display-manager.service alias missing)"
    readlink "$MNT/etc/systemd/system/display-manager.service" | grep -q 'greetd.service' \
        || die "display-manager.service does not point at greetd.service"
    [ -L "$MNT/etc/systemd/system/getty@tty1.service" ] \
        || die "getty@tty1.service is not masked"
    [ "$(readlink "$MNT/etc/systemd/system/getty@tty1.service")" = /dev/null ] \
        || die "getty@tty1.service is not masked with /dev/null"
    echo "  OK: greetd enabled (display-manager.service) and getty@tty1 masked"

    # Headless/VNC support: Chromium wayland flags + RPi wayvnc 0.10.x PAM + drop-ins.
    grep -q -- '--ozone-platform=wayland' "$MNT/etc/chromium.d/rdk-wayland" \
        || die "/etc/chromium.d/rdk-wayland lacks --ozone-platform=wayland"
    grep -q '^enable_pam=true' "$MNT/etc/wayvnc/config" \
        || die "/etc/wayvnc/config lacks enable_pam=true"
    grep -q '^relax_encryption=true' "$MNT/etc/wayvnc/config" \
        || die "/etc/wayvnc/config lacks relax_encryption=true"
    grep -q 'pam_allow_desktopuser.so' "$MNT/etc/pam.d/wayvnc" \
        || die "/etc/pam.d/wayvnc missing pam_allow_desktopuser.so (stale pre-0.10 conffile?)"
    for key in rsa_key.pem tls_key.pem tls_cert.pem; do
        [ ! -e "$MNT/etc/wayvnc/$key" ] \
            || die "/etc/wayvnc/$key must NOT be pre-generated in image (per-board first boot generates it)"
    done
    for legacy in \
        /etc/xdg/rdk-desktop/wayvnc.config \
        /etc/systemd/system/wayvnc.service \
        /etc/systemd/system/wayvnc-control.service \
        /etc/systemd/system/wayvnc-generate-keys.service \
        /usr/local/libexec/wayvnc-control \
        /usr/local/libexec/wayvnc-generate-keys; do
        [ ! -e "$MNT$legacy" ] \
            || die "legacy custom wayvnc file still present: $legacy"
    done
    if grep -q 'rdk-vnc' "$MNT/etc/xdg/labwc/menu.xml" "$MNT/home/sunrise/.config/labwc/menu.xml"; then
        die "labwc menu.xml still references removed rdk-vnc command"
    fi
    grep -q '^vnc:' "$MNT/etc/passwd" || die "vnc user missing from /etc/passwd"
    for grp in shadow render video; do
        awk -F: -v g="$grp" -v u=vnc \
            '$1==g {n=split($4,a,","); for(i=1;i<=n;i++) if(a[i]==u) found=1} END{exit !found}' \
            "$MNT/etc/group" || die "user vnc missing from group $grp in /etc/group"
    done
    [ -L "$MNT/etc/systemd/system/multi-user.target.wants/wayvnc.service" ] \
        || die "wayvnc.service is not enabled in multi-user.target.wants"
    [ "$(readlink "$MNT/etc/systemd/system/multi-user.target.wants/wayvnc.service")" = "/usr/lib/systemd/system/wayvnc.service" ] \
        || die "wayvnc.service symlink does not target /usr/lib/systemd/system/wayvnc.service"
    [ -L "$MNT/etc/systemd/system/wayvnc.service.wants/wayvnc-control.service" ] \
        || die "wayvnc-control.service is not enabled in wayvnc.service.wants"
    [ "$(readlink "$MNT/etc/systemd/system/wayvnc.service.wants/wayvnc-control.service")" = "/usr/lib/systemd/system/wayvnc-control.service" ] \
        || die "wayvnc-control.service symlink does not target /usr/lib/systemd/system/wayvnc-control.service"
    echo "  OK: Chromium Wayland flags + RPi wayvnc 0.10.x (PAM + pam_allow_desktopuser, drop-ins, enabled units, per-boot keys)"

    # GTK3 SVG icon fix: librsvg2-common provides the gdk-pixbuf SVG loader
    # (Debian trixie names it libpixbufloader_svg.so) and registers
    # image/svg+xml; without it panel/menu icons fail with
    # "Unrecognized image file format".
    SVG_LOADER=""
    for f in "$MNT"/usr/lib/aarch64-linux-gnu/gdk-pixbuf-2.0/*/loaders/libpixbufloader*svg*.so; do
        [ -e "$f" ] && SVG_LOADER="$f" && break
    done
    [ -n "$SVG_LOADER" ] \
        || die "gdk-pixbuf SVG loader missing (librsvg2-common not installed?)"
    LOADERS_CACHE=""
    for f in "$MNT"/usr/lib/aarch64-linux-gnu/gdk-pixbuf-2.0/*/loaders.cache; do
        [ -f "$f" ] && LOADERS_CACHE="$f" && break
    done
    [ -n "$LOADERS_CACHE" ] || die "gdk-pixbuf loaders.cache missing"
    grep -q 'image/svg+xml' "$LOADERS_CACHE" \
        || die "loaders.cache lacks image/svg+xml (SVG icons would fail to load)"
    echo "  OK: SVG pixbuf loader (${SVG_LOADER#"$MNT"}) + image/svg+xml in loaders.cache"
else
    log "DESKTOP=0 build: verifying minimal image has no RPi APT sources/pins ..."
    for p in /etc/apt/sources.list.d/raspi.sources \
             /etc/apt/preferences.d/20-raspberrypi \
             /etc/apt/preferences.d/11-wayland-backports \
             /etc/apt/apt.conf.d/99rpi-gpgv \
             /usr/share/keyrings/raspberrypi-archive-keyring.gpg; do
        [ ! -e "$MNT$p" ] || die "DESKTOP=0 image should not contain $p"
    done
    echo "  OK: DESKTOP=0 image is pure Debian Trixie (no RPi APT files)"
fi

log "All image checks PASSED: $IMG"
