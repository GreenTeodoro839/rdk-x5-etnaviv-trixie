#!/bin/bash
# verify-image.sh — Read-only loop-mount verification of a packed RDK X5 SD card image
#
# Usage: sudo ./scripts/verify-image.sh [IMG] [KERNEL_OUT]
#        (DESKTOP=1 verifies the labwc/Xfce/wayvnc/greetd desktop stack too;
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
strings "$MNT/etc/ld.so.cache" | grep -q '/usr/local/lib/aarch64-linux-gnu/libgallium-26.3.3.so' || die "ld.so.cache does not include Mesa 26.3.3"
echo "  OK: libgallium-26.3.3.so ($(sha256sum "$MNT/usr/local/lib/aarch64-linux-gnu/libgallium-26.3.3.so" | awk '{print substr($1,1,12)}')...) + ld.so.cache"

log "Verifying Mesa 26.3.3 GLX (libGLX_mesa.so.0 for XWayland GLX clients) ..."
[ -f "$MNT/usr/local/lib/aarch64-linux-gnu/libGLX_mesa.so.0" ] || die "libGLX_mesa.so.0 missing (Mesa 26.3.3 built without -Dglx=dri?)"
strings "$MNT/etc/ld.so.cache" | grep -q '/usr/local/lib/aarch64-linux-gnu/libGLX_mesa.so.0' || die "ld.so.cache does not include libGLX_mesa.so.0"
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
    log "Verifying desktop stack (DESKTOP=1): labwc + Xfce + wayvnc + greetd ..."

    for bin in /usr/bin/labwc /usr/bin/wayvnc /usr/bin/wayvncctl /usr/bin/Xwayland \
               /usr/bin/xfce4-panel /usr/bin/xfce4-terminal /usr/bin/thunar \
               /usr/bin/mousepad /usr/bin/wlr-randr /usr/bin/swaybg /usr/bin/wlrctl \
               /usr/bin/grim /usr/bin/slurp /usr/bin/tuigreet \
               /usr/lib/systemd/system/greetd.service; do
        [ -e "$MNT$bin" ] || die "desktop binary missing: $bin"
    done
    echo "  OK: labwc, wayvnc(+ctl), Xwayland, xfce4-panel, terminal/thunar/mousepad,"
    echo "      wlr-randr, swaybg, wlrctl, grim, slurp, tuigreet, greetd.service"

    for f in bin/rdk-desktop-session bin/rdk-vnc; do
        cmp -s "$MNT/usr/local/$f" "$REPO_ROOT/desktop/$f" \
            || die "desktop/$f mismatch (image vs repository)"
    done
    for f in rdk-desktop.default chromium/rdk-wayland wayvnc.config greetd/config.toml; do
        case "$f" in
            rdk-desktop.default) dst=etc/default/rdk-desktop ;;
            chromium/rdk-wayland) dst=etc/chromium.d/rdk-wayland ;;
            wayvnc.config) dst=etc/xdg/rdk-desktop/wayvnc.config ;;
            greetd/config.toml) dst=etc/greetd/config.toml ;;
        esac
        cmp -s "$MNT/$dst" "$REPO_ROOT/desktop/$f" \
            || die "desktop/$f mismatch (image vs repository)"
    done
    echo "  OK: rdk-desktop-session, rdk-vnc, /etc/default/rdk-desktop,"
    echo "      /etc/chromium.d/rdk-wayland, wayvnc.config, /etc/greetd/config.toml"

    for f in rc.xml menu.xml environment autostart; do
        cmp -s "$MNT/etc/xdg/labwc/$f" "$REPO_ROOT/desktop/labwc/$f" \
            || die "desktop/labwc/$f mismatch (image vs repository)"
    done
    echo "  OK: /etc/xdg/labwc/{rc,menu,environment,autostart}"

    cmp -s "$MNT/etc/xdg/xfce4/xfconf/xfce-perchannel-xml/xfce4-panel.xml" \
        "$REPO_ROOT/desktop/xfce4/xfce4-panel.xml" \
        || die "desktop/xfce4/xfce4-panel.xml mismatch (image vs repository)"

    # Seeded user config (non-destructive seeding): rc.xml must match the repo
    # template; the panel config may have been customized by the user, so only
    # require a complete first-boot layout (all expected plugins present).
    cmp -s "$MNT/home/sunrise/.config/labwc/rc.xml" "$REPO_ROOT/desktop/labwc/rc.xml" \
        || die "/home/sunrise/.config/labwc/rc.xml missing or diverged from repository"
    [ -f "$MNT/home/sunrise/.config/xfce4/xfconf/xfce-perchannel-xml/xfce4-panel.xml" ] \
        || die "/home/sunrise/.config/xfce4/xfconf/xfce-perchannel-xml/xfce4-panel.xml missing"
    PANEL_XML="$MNT/home/sunrise/.config/xfce4/xfconf/xfce-perchannel-xml/xfce4-panel.xml"
    for plugin in whiskermenu launcher tasklist separator systray pulseaudio clock; do
        grep -q "value=\"$plugin\"" "$PANEL_XML" \
            || die "xfce4-panel.xml does not reference the '$plugin' plugin"
    done
    [ -f "$MNT/home/sunrise/.config/labwc/environment" ] \
        || die "/home/sunrise/.config/labwc/environment missing"
    grep -q '^LABWC_FALLBACK_OUTPUT=NOOP-fallback' "$MNT/home/sunrise/.config/labwc/environment" \
        || die "LABWC_FALLBACK_OUTPUT=NOOP-fallback missing from labwc environment"
    [ -f "$MNT/home/sunrise/.config/gtk-3.0/settings.ini" ] \
        || die "/home/sunrise/.config/gtk-3.0/settings.ini missing"
    echo "  OK: seeded xfce4-panel (whiskermenu/launchers/tasklist/systray/pulseaudio/clock),"
    echo "      labwc rc.xml + environment (NOOP-fallback), gtk-3.0 settings"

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

    # Headless/VNC support: Chromium wayland flags + wayvnc seed keys present.
    grep -q -- '--ozone-platform=wayland' "$MNT/etc/chromium.d/rdk-wayland" \
        || die "/etc/chromium.d/rdk-wayland lacks --ozone-platform=wayland"
    grep -q '^enable_auth=true' "$MNT/etc/xdg/rdk-desktop/wayvnc.config" \
        || die "wayvnc seed config lacks enable_auth=true"
    echo "  OK: Chromium Wayland flags + wayvnc auth seed"
else
    log "DESKTOP=0 build: skipping desktop stack verification."
fi

log "All image checks PASSED: $IMG"
