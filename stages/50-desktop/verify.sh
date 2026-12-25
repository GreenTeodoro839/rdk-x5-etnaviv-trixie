#!/usr/bin/env bash
set -euo pipefail

USER_NAME="${BOARD_USER:-sunrise}"

check_overlay_matches "$STAGE_DIR/apt-overlay"
check_overlay_matches "$STAGE_DIR/overlay"

cmp -s "$MNT/etc/greetd/config.toml" \
    <(sed "s|@BOARD_USER@|${USER_NAME}|g" "$STAGE_DIR/templates/greetd.config.toml") \
    || die "/etc/greetd/config.toml differs from rendered template for user '$USER_NAME'"
[ "$(stat -c '%a' "$MNT/etc/greetd/config.toml")" = "644" ] \
    || die "/etc/greetd/config.toml mode is not 0644"
grep -q '^command = "/usr/local/bin/rdk-greeter-session"$' "$MNT/etc/greetd/config.toml" \
    || die "/etc/greetd/config.toml does not use rdk-greeter-session for default_session"
grep -q '^user = "_greetd"$' "$MNT/etc/greetd/config.toml" \
    || die "/etc/greetd/config.toml default_session user is not _greetd"
for exe in /usr/local/bin/rdk-greeter-session /etc/greetd/labwc/autostart; do
    [ -x "$MNT$exe" ] || die "$exe is not executable"
done
grep -qxF '/usr/local/bin/rdk-desktop-session' "$MNT/etc/greetd/environments" \
    || die "/etc/greetd/environments does not list /usr/local/bin/rdk-desktop-session"
grep -q 'gtkgreet -l' "$MNT/etc/greetd/labwc/autostart" \
    || die "/etc/greetd/labwc/autostart does not launch gtkgreet -l"
grep -q 'labwc --exit' "$MNT/etc/greetd/labwc/autostart" \
    || die "/etc/greetd/labwc/autostart does not exit labwc after gtkgreet finishes"
grep -q '_greetd' "$MNT/etc/passwd" || die "_greetd user missing from /etc/passwd"
for grp in video render input; do
    awk -F: -v g="$grp" -v u=_greetd \
        '$1==g {n=split($4,a,","); for(i=1;i<=n;i++) if(a[i]==u) found=1} END{exit !found}' \
        "$MNT/etc/group" || die "user _greetd missing from group $grp in /etc/group"
done

python3 - "$MNT/etc/greetd/labwc/rc.xml" <<'EOF_PY'
import sys
import xml.etree.ElementTree as ET
ns_uri = 'http://openbox.org/3.4/rc'
root = ET.parse(sys.argv[1]).getroot()
assert root.tag == '{%s}openbox_config' % ns_uri, \
    f'{sys.argv[1]}: root must be {{http://openbox.org/3.4/rc}}openbox_config, got {root.tag}'
EOF_PY

for f in \
    /usr/bin/labwc /usr/bin/wayvnc /usr/bin/wayvncctl /usr/bin/Xwayland \
    /usr/bin/wf-panel-pi /usr/bin/wfpanelctl /usr/bin/pcmanfm /usr/bin/lxterminal \
    /usr/bin/geany /usr/bin/pishutdown /usr/bin/rpcc /usr/bin/pavucontrol \
    /usr/bin/lxpolkit /usr/bin/xsettingsd \
    /usr/bin/wlr-randr /usr/bin/kanshi /usr/bin/swaybg /usr/bin/wlrctl \
    /usr/bin/grim /usr/bin/slurp /usr/bin/gtkgreet /usr/bin/libinput \
    /usr/local/bin/rdk-desktop-session \
    /usr/local/bin/rdk-greeter-session \
    /usr/local/lib/rdk-wayland-env.sh \
    /etc/greetd/gtkgreet.css \
    /etc/greetd/environments \
    /etc/greetd/labwc/rc.xml \
    /etc/greetd/labwc/environment \
    /etc/greetd/labwc/autostart \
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
    /usr/lib/aarch64-linux-gnu/rpcc/librpcc_raindrop.so \
    /usr/lib/aarch64-linux-gnu/rpcc/librpcc_wf-panel-pi.so \
    /usr/share/rpcc/ui/raindrop.ui \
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
    /usr/share/applications/pishutdown.desktop \
    /usr/share/pishutdown/ui/pishutdown.ui \
    /usr/share/themes/PiXtrix/index.theme \
    /usr/share/icons/PiXtrix/index.theme \
    /usr/share/icons/PiXtrix/cursors \
    /usr/share/rpd-wallpaper/sunrise.jpg \
    /etc/xdg/menus/lxde-applications.menu \
    /etc/xdg/menus/rpd-applications.menu; do
    [ -e "$MNT$f" ] || die "desktop file/binary missing: $f"
done
[ -s "$MNT/usr/share/glib-2.0/schemas/gschemas.compiled" ] \
    || die "gschemas.compiled missing or empty"

RPCC_ABOUT_REL="/usr/lib/aarch64-linux-gnu/rpcc/librpcc_about.so"
RPCC_ABOUT_DIV="/usr/lib/aarch64-linux-gnu/rpcc-diverted/librpcc_about.so.rpi"
[ -f "$MNT$RPCC_ABOUT_DIV" ] || die "rpcc About diversion backup missing: $RPCC_ABOUT_DIV"
[ ! -e "$MNT${RPCC_ABOUT_REL}.rpi" ] \
    || die "stray ${RPCC_ABOUT_REL}.rpi inside rpcc plugin dir would create a duplicate About tab"
grep -qa '/sys/class/socinfo/ddr_size' "$MNT$RPCC_ABOUT_REL" \
    || die "librpcc_about.so is not the RDK X5 build (socinfo ddr_size marker missing)"

check_version_prefix() {
    local pkg="$1" prefix="$2" ver
    dpkg_is_installed "$pkg" || die "$pkg is not installed"
    ver="$(dpkg_status_field "$pkg" Version)"
    case "$ver" in
        "$prefix"*) ;;
        *) die "$pkg version is '$ver', expected ${prefix}x" ;;
    esac
}

check_version_prefix labwc "0.20."
check_version_prefix libwlroots-0.20 "0.20."
check_version_prefix wayvnc "0.10."
check_version_prefix libneatvnc1 "1.0."
check_version_prefix libaml1 "1.0."
dpkg_is_installed rdk-wayvnc-no-raspi-config \
    || die "rdk-wayvnc-no-raspi-config dummy provider is not installed"
dpkg_is_installed rdk-raindrop-no-lightdm \
    || die "rdk-raindrop-no-lightdm dummy provider is not installed"
dpkg_is_installed raindrop \
    || die "raindrop (rpcc Screens plugin) is not installed"

for p in raspi-config raspi-config-core raspi-utils-core libgpiolib0 rpd-common pcmanfm \
         lightdm xserver-xorg xserver-xorg-core; do
    if dpkg_is_installed "$p"; then
        die "forbidden package '$p' is installed"
    fi
done

for pref in "$MNT/etc/apt/preferences.d/20-raspberrypi" \
            "$MNT/etc/apt/preferences.d/11-wayland-backports"; do
    if grep -q '^[[:space:]]*//' "$pref"; then
        die "$pref contains invalid '//' comments (apt_preferences requires '#')"
    fi
done
grep -q 'Pin-Priority: -1' "$MNT/etc/apt/preferences.d/20-raspberrypi" \
    || die "20-raspberrypi lacks default Pin-Priority: -1"
grep -qE '^Package:.*\bwayvnc\b' "$MNT/etc/apt/preferences.d/20-raspberrypi" \
    || die "wayvnc must be allowlisted in 20-raspberrypi"
grep -qE '^Package:.*\braindrop\b' "$MNT/etc/apt/preferences.d/20-raspberrypi" \
    || die "raindrop must be allowlisted in 20-raspberrypi"
if grep -qE '^Package:.*\b(mesa|chromium|rpd-common|raspi-config|raspi-utils)\b' \
    "$MNT/etc/apt/preferences.d/20-raspberrypi"; then
    die "mesa/chromium/rpd-common/raspi-config must never be pinned from archive.raspberrypi.com"
fi
grep -qx '\[\*\]' "$MNT/etc/xdg/pcmanfm/default/desktop-items-0.conf" \
    || die "desktop-items-0.conf must use the [*] section header for pcmanfm-pi"

for rel in .config/labwc/rc.xml .config/labwc/menu.xml \
           .config/labwc/environment .config/labwc/autostart \
           .config/wf-panel-pi/wf-panel-pi.ini \
           .config/pcmanfm/default/pcmanfm.conf \
           .config/pcmanfm/default/desktop-items-0.conf \
           .config/gtk-3.0/settings.ini \
           .config/xsettingsd/xsettingsd.conf; do
    [ -f "$MNT/home/$USER_NAME/$rel" ] || die "seeded user file missing: /home/$USER_NAME/$rel"
done
[ -d "$MNT/home/$USER_NAME/Desktop" ] || die "/home/$USER_NAME/Desktop missing"

for pair in \
    ".config/labwc/rc.xml:/etc/xdg/labwc/rc.xml" \
    ".config/labwc/menu.xml:/etc/xdg/labwc/menu.xml" \
    ".config/labwc/environment:/etc/xdg/labwc/environment" \
    ".config/labwc/autostart:/etc/xdg/labwc/autostart" \
    ".config/wf-panel-pi/wf-panel-pi.ini:/etc/xdg/wf-panel-pi/wf-panel-pi.ini" \
    ".config/pcmanfm/default/pcmanfm.conf:/etc/xdg/pcmanfm/default/pcmanfm.conf" \
    ".config/pcmanfm/default/desktop-items-0.conf:/etc/xdg/pcmanfm/default/desktop-items-0.conf" \
    ".config/gtk-3.0/settings.ini:/etc/gtk-3.0/settings.ini" \
    ".config/xsettingsd/xsettingsd.conf:/etc/xsettingsd/xsettingsd.conf"; do
    rel="${pair%%:*}"
    etc_rel="${pair#*:}"
    cmp -s "$MNT/home/$USER_NAME/$rel" "$MNT$etc_rel" \
        || die "seeded /home/$USER_NAME/$rel differs from $etc_rel"
done

grep -q '^LABWC_FALLBACK_OUTPUT=NOOP-fallback' "$MNT/home/$USER_NAME/.config/labwc/environment" \
    || die "LABWC_FALLBACK_OUTPUT=NOOP-fallback missing from labwc environment"
grep -q '^XDG_MENU_PREFIX=rpd-$' "$MNT/home/$USER_NAME/.config/labwc/environment" \
    || die "XDG_MENU_PREFIX=rpd- missing from labwc environment"
grep -q '^export XDG_MENU_PREFIX=rpd-$' "$MNT/usr/local/bin/rdk-desktop-session" \
    || die "export XDG_MENU_PREFIX=rpd- missing from rdk-desktop-session"
grep -q '^Categories=Applications' "$MNT/usr/share/applications/pishutdown.desktop" \
    || die "pishutdown.desktop missing Categories=Applications"
grep -q '^Exec=pishutdown$' "$MNT/usr/share/applications/pishutdown.desktop" \
    || die "pishutdown.desktop missing Exec=pishutdown"
grep -q '^gtk-theme-name=PiXtrix' "$MNT/home/$USER_NAME/.config/gtk-3.0/settings.ini" \
    || die "seeded gtk-3.0/settings.ini does not use PiXtrix"

python3 - "$MNT/etc/xdg/menus/rpd-applications.menu" "$MNT/usr/share/desktop-directories" <<'EOF_PY'
import os
import sys
import xml.etree.ElementTree as ET

menu_path, dir_root = sys.argv[1], sys.argv[2]
root = ET.parse(menu_path).getroot()
assert root.tag == 'Menu', f'{menu_path}: root must be <Menu>, got {root.tag}'

cats = [el.text.strip() for el in root.findall('./Include/Category') if el.text]
assert 'Applications' in cats, \
    f'{menu_path}: top-level <Include><Category>Applications</Category> missing (required for pishutdown)'

layout = root.find('./Layout')
assert layout is not None, f'{menu_path}: top-level <Layout> missing'
layout_items = list(layout)
assert len(layout_items) >= 3, f'{menu_path}: top-level <Layout> too short'
assert layout_items[-1].tag == 'Merge' and layout_items[-1].get('type') == 'files', \
    f'{menu_path}: <Layout> must end with <Merge type="files"/> so pishutdown appears at menu bottom'
assert layout_items[-2].tag == 'Separator', \
    f'{menu_path}: <Layout> must place <Separator/> before bottom <Merge type="files"/>'
assert layout_items[-3].tag == 'Menuname' and (layout_items[-3].text or '').strip() == 'Settings', \
    f'{menu_path}: expected <Menuname>Settings</Menuname> above bottom separator'

for dir_el in root.findall('.//Directory'):
    fname = (dir_el.text or '').strip()
    assert fname, f'{menu_path}: empty <Directory> element'
    assert os.path.isfile(os.path.join(dir_root, fname)), \
        f'{menu_path}: referenced desktop-directory missing: {fname}'
EOF_PY

for f in "$MNT/etc/xdg/labwc/autostart" "$MNT/home/$USER_NAME/.config/labwc/autostart"; do
    grep -q kanshi "$f" || die "$f does not reference kanshi"
    grep -q wf-panel-pi "$f" || die "$f does not start wf-panel-pi"
    grep -q pcmanfm "$f" || die "$f does not start pcmanfm"
done

python3 - "$MNT/etc/xdg/labwc/rc.xml" "$MNT/home/$USER_NAME/.config/labwc/rc.xml" <<'EOF_PY'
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

USER_UIDGID="$(stat -c '%u:%g' "$MNT/home/$USER_NAME")"
USER_UID="${USER_UIDGID%%:*}"
USER_GID="${USER_UIDGID#*:}"
[ "$USER_UID" -gt 0 ] \
    || die "/home/$USER_NAME is owned by uid:gid $USER_UIDGID (must be a real user)"
for d in .config .local Desktop; do
    [ -d "$MNT/home/$USER_NAME/$d" ] || continue
    bad="$(find "$MNT/home/$USER_NAME/$d" \( ! -uid "$USER_UID" -o ! -gid "$USER_GID" \) -print -quit)"
    [ -z "$bad" ] || die "/home/$USER_NAME/$d contains entries not owned by $USER_UIDGID (first: $bad)"
done

check_service_enabled "display-manager.service" "greetd.service"
check_service_masked "getty@tty1.service"

grep -q '^enable_pam=true' "$MNT/etc/wayvnc/config" || die "/etc/wayvnc/config lacks enable_pam=true"
grep -q '^relax_encryption=true' "$MNT/etc/wayvnc/config" \
    || die "/etc/wayvnc/config lacks relax_encryption=true"
grep -q 'pam_allow_desktopuser.so' "$MNT/etc/pam.d/wayvnc" \
    || die "/etc/pam.d/wayvnc missing pam_allow_desktopuser.so"
for key in "$MNT"/etc/wayvnc/*.pem; do
    [ ! -e "$key" ] || die "TLS key/certificate must NOT be pre-generated in image: $key"
done

grep -q '^vnc:' "$MNT/etc/passwd" || die "vnc user missing from /etc/passwd"
for grp in shadow render video; do
    awk -F: -v g="$grp" -v u=vnc \
        '$1==g {n=split($4,a,","); for(i=1;i<=n;i++) if(a[i]==u) found=1} END{exit !found}' \
        "$MNT/etc/group" || die "user vnc missing from group $grp in /etc/group"
done

check_service_enabled "multi-user.target.wants/wayvnc.service" \
    "/usr/lib/systemd/system/wayvnc.service"
if [ -L "$MNT/etc/systemd/system/wayvnc.service.wants/wayvnc-control.service" ]; then
    check_service_enabled "wayvnc.service.wants/wayvnc-control.service" \
        "/usr/lib/systemd/system/wayvnc-control.service"
else
    check_service_enabled "multi-user.target.wants/wayvnc-control.service" \
        "/usr/lib/systemd/system/wayvnc-control.service"
fi

[ "$(stat -c '%a' "$MNT/etc/wayvnc")" = "750" ] || die "/etc/wayvnc mode is not 0750"
[ "$(stat -c '%a' "$MNT/etc/wayvnc/config")" = "640" ] || die "/etc/wayvnc/config mode is not 0640"

SVG_LOADER=""
for f in "$MNT"/usr/lib/aarch64-linux-gnu/gdk-pixbuf-2.0/*/loaders/libpixbufloader*svg*.so; do
    [ -e "$f" ] && SVG_LOADER="$f" && break
done
[ -n "$SVG_LOADER" ] || die "gdk-pixbuf SVG loader missing (librsvg2-common not installed?)"
LOADERS_CACHE=""
for f in "$MNT"/usr/lib/aarch64-linux-gnu/gdk-pixbuf-2.0/*/loaders.cache; do
    [ -f "$f" ] && LOADERS_CACHE="$f" && break
done
[ -n "$LOADERS_CACHE" ] || die "gdk-pixbuf loaders.cache missing"
grep -q 'image/svg+xml' "$LOADERS_CACHE" || die "loaders.cache lacks image/svg+xml"
