#!/bin/bash
# build-trixie-rootfs.sh
# Idempotent builder for a Debian 13 (Trixie) arm64 rootfs for D-Robotics RDK X5
# (Wayland + open-source Mesa etnaviv/kmsro + vendor 6.1.83 kernel).
#
# Run as root:  sudo /mnt/rdk-build/scripts/build-trixie-rootfs.sh
#
# Re-running is safe: debootstrap is skipped when an existing trixie rootfs is present,
# package installation is idempotent, and all configuration files are rewritten atomically.
#
# DESKTOP=1 (default) additionally installs the labwc 0.20.2 + Raspberry Pi
# Wayland shell (wf-panel-pi / pcmanfm-pi / PiXtrix) + wayvnc + greetd desktop
# stack from the repo's desktop/ directory (separate ROOTFS
# recommended: the Makefile defaults to /mnt/rdk-build/rootfs-trixie-desktop
# when DESKTOP=1). DESKTOP=0 keeps the rootfs minimal.
set -euo pipefail

export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

ROOTFS="${ROOTFS:-/mnt/rdk-build/rootfs-trixie}"
SCRIPT_DIR="$(cd -- "$(dirname -- "$(readlink -f -- "$0")")" && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"
MIRROR="${MIRROR:-https://deb.debian.org/debian}"
SEC_MIRROR="${SEC_MIRROR:-https://deb.debian.org/debian-security}"
BOARD_REF="${BOARD_REF:-/mnt/rdk-build/board-ref}"
MESA_ROOT="${MESA_ROOT:-}"
WAVE5_FW="${WAVE5_FW:-/mnt/rdk-build/out/wave521cl_x5_codec_fw.bin}"
WAYLAND_TOOLS="${WAYLAND_TOOLS:-$REPO_ROOT/tools/rdk-wayland}"
BENCH_SRC="${BENCH_SRC:-$REPO_ROOT/legacy-x11-galcore/rdk-chromium-egl}"
DESKTOP="${DESKTOP:-1}"
DESKTOP_SRC="$REPO_ROOT/desktop"
DEBOOTSTRAP="/usr/sbin/debootstrap"

if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: this script must be run as root (use sudo)." >&2
    exit 1
fi
case "$ROOTFS" in
    ""|"/"|"/mnt"|"/mnt/rdk-build") echo "ERROR: refusing unsafe ROOTFS='$ROOTFS'" >&2; exit 1 ;;
esac

log() { printf '==> [%s] %s\n' "$(date '+%H:%M:%S')" "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

# ---------------------------------------------------------------------------
# Chroot bind mounts + guaranteed cleanup via trap (no dangling mounts ever)
# ---------------------------------------------------------------------------
declare -a BIND_MOUNTS=()

cleanup() {
    local rc=$?
    set +e
    # Unmount tracked mounts in reverse order
    local i m
    for (( i=${#BIND_MOUNTS[@]}-1; i>=0; i-- )); do
        m="${BIND_MOUNTS[$i]}"
        if mountpoint -q "$m" 2>/dev/null; then
            umount "$m" 2>/dev/null || umount -l "$m" 2>/dev/null
        fi
    done
    # Safety net: unmount anything still mounted beneath ROOTFS (deepest first)
    if [ -d "$ROOTFS" ]; then
        local tgt
        while IFS= read -r tgt; do
            [ -n "$tgt" ] || continue
            mountpoint -q "$tgt" 2>/dev/null && { umount "$tgt" 2>/dev/null || umount -l "$tgt" 2>/dev/null; }
        done < <(awk -v r="$ROOTFS" 'index($2, r "/") == 1 { print $2 }' /proc/mounts \
                 | awk '{ print length($0), $0 }' | sort -rn | cut -d' ' -f2-)
    fi
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

setup_mounts() {
    mkdir -p "$ROOTFS/proc" "$ROOTFS/sys" "$ROOTFS/dev/pts" "$ROOTFS/run"
    if ! mountpoint -q "$ROOTFS/proc"; then
        mount -t proc proc "$ROOTFS/proc"
        BIND_MOUNTS+=("$ROOTFS/proc")
    fi
    if ! mountpoint -q "$ROOTFS/sys"; then
        mount --bind /sys "$ROOTFS/sys"
        BIND_MOUNTS+=("$ROOTFS/sys")
    fi
    if ! mountpoint -q "$ROOTFS/dev"; then
        mount --bind /dev "$ROOTFS/dev"
        BIND_MOUNTS+=("$ROOTFS/dev")
    fi
    if ! mountpoint -q "$ROOTFS/dev/pts"; then
        mount --bind /dev/pts "$ROOTFS/dev/pts"
        BIND_MOUNTS+=("$ROOTFS/dev/pts")
    fi
    if ! mountpoint -q "$ROOTFS/run"; then
        mount --bind /run "$ROOTFS/run"
        BIND_MOUNTS+=("$ROOTFS/run")
    fi
}

in_chroot() {
    chroot "$ROOTFS" /usr/bin/env -i \
        HOME=/root \
        PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
        DEBIAN_FRONTEND=noninteractive \
        LANG=C.UTF-8 LC_ALL=C.UTF-8 \
        "$@"
}

apt_install() {
    # Usage: apt_install <apt-get extra options...> -- <packages...>
    in_chroot apt-get install -y --no-install-recommends \
        -o Dpkg::Options::=--force-confdef \
        -o Dpkg::Options::=--force-confold \
        "$@"
}

# ---------------------------------------------------------------------------
# 1. debootstrap (skipped if already bootstrapped)
# ---------------------------------------------------------------------------
if [ -f "$ROOTFS/etc/debian_version" ]; then
    log "Existing rootfs found at $ROOTFS ($(cat "$ROOTFS/etc/debian_version")); skipping debootstrap."
else
    log "Bootstrapping Debian 13 (trixie) arm64 into $ROOTFS ..."
    if [ -e "$ROOTFS" ]; then
        log "Removing incomplete rootfs directory $ROOTFS"
        rm -rf "$ROOTFS"
    fi
    "$DEBOOTSTRAP" --arch=arm64 --variant=minbase \
        trixie "$ROOTFS" "$MIRROR"
fi

setup_mounts

# DNS inside chroot
if [ ! -s "$ROOTFS/etc/resolv.conf" ]; then
    cp -L /etc/resolv.conf "$ROOTFS/etc/resolv.conf"
fi

# Block service starts during offline package installation (removed at the end)
cat > "$ROOTFS/usr/sbin/policy-rc.d" <<'EOF'
#!/bin/sh
exit 101
EOF
chmod 0755 "$ROOTFS/usr/sbin/policy-rc.d"

# ---------------------------------------------------------------------------
# 2. APT sources + Mesa backports pin
# ---------------------------------------------------------------------------
log "Configuring /etc/apt/sources.list ..."
rm -f "$ROOTFS/etc/apt/sources.list.d/debian.sources"
cat > "$ROOTFS/etc/apt/sources.list" <<EOF
deb $MIRROR trixie main contrib non-free non-free-firmware
deb $MIRROR trixie-updates main contrib non-free non-free-firmware
deb $SEC_MIRROR trixie-security main contrib non-free non-free-firmware
deb $MIRROR trixie-backports main contrib non-free non-free-firmware
EOF

# Force the Mesa binary packages to consistently come from trixie-backports
cat > "$ROOTFS/etc/apt/preferences.d/10-mesa-backports" <<'EOF'
Package: libegl-mesa0 libgl1-mesa-dri libgbm1 libglx-mesa0 mesa-libgallium
Pin: release n=trixie-backports
Pin-Priority: 1001
EOF

# Always start section 2..5 against pure Debian Trixie sources first so
# BASE_PKGS, Mesa backports and GRAPHICS_PKGS never depend on archive.raspberrypi.com,
# and so /usr/bin/gpgv is guaranteed to be installed BEFORE 99rpi-gpgv /
# raspi.sources are enabled in section 7c (Debian Trixie apt 3.0.4 uses sqv by
# default and does not ship /usr/bin/gpgv in a fresh minbase rootfs).
# For DESKTOP=0 (or if gpgv is absent on a reused rootfs), clear any leftover
# RPi apt config/keyring before the initial apt-get update.
if [ "$DESKTOP" != 1 ] || [ ! -x "$ROOTFS/usr/bin/gpgv" ]; then
    rm -f "$ROOTFS/etc/apt/sources.list.d/raspi.sources" \
        "$ROOTFS/etc/apt/preferences.d/20-raspberrypi" \
        "$ROOTFS/etc/apt/preferences.d/11-wayland-backports" \
        "$ROOTFS/etc/apt/apt.conf.d/99rpi-gpgv" \
        "$ROOTFS/usr/share/keyrings/raspberrypi-archive-keyring.gpg"
fi

log "apt-get update ..."
in_chroot apt-get update

# ---------------------------------------------------------------------------
# 3. Base packages
# ---------------------------------------------------------------------------
BASE_PKGS=(
    systemd systemd-sysv udev dbus kmod locales sudo openssh-server openssh-sftp-server
    ca-certificates curl vim-tiny less htop iproute2 iputils-ping
    network-manager wpasupplicant rfkill wireless-regdb ethtool i2c-tools usbutils pciutils
    seatd libseat1 polkitd systemd-timesyncd libpam-systemd python3
    e2fsprogs fdisk cloud-guest-utils
)
log "Installing base packages ..."
apt_install "${BASE_PKGS[@]}"

# ---------------------------------------------------------------------------
# 4. Mesa from trixie-backports (all packages consistent at 26.1.x)
# ---------------------------------------------------------------------------
log "apt-cache policy (Mesa packages, before backports install):"
in_chroot apt-cache policy libegl-mesa0 libgl1-mesa-dri libgbm1 mesa-libgallium || true

log "Installing Mesa from trixie-backports ..."
apt_install -t trixie-backports -- \
    libegl-mesa0 libgl1-mesa-dri libgbm1 mesa-libgallium libglx-mesa0

# ---------------------------------------------------------------------------
# 5. Wayland / graphics tools + Chromium
# ---------------------------------------------------------------------------
GRAPHICS_PKGS=(
    weston cage wlr-randr wayland-utils mesa-utils kmscube glmark2-es2-wayland libdrm-tests
    chromium fonts-dejavu-core fonts-wqy-microhei
)
log "Installing Wayland/graphics tools and Chromium ..."
apt_install "${GRAPHICS_PKGS[@]}"

log "apt-cache policy (Mesa packages, after install):"
in_chroot apt-cache policy libegl-mesa0 libgl1-mesa-dri libgbm1 mesa-libgallium libglx-mesa0 || true

# ---------------------------------------------------------------------------
# 6. Mesa verification (version + etnaviv/kmsro presence)
# ---------------------------------------------------------------------------
log "Verifying installed Mesa packages:"
in_chroot bash -c 'dpkg -l | grep -iE "mesa|libgallium|libegl-mesa|libglx-mesa|libgbm" | grep "^ii"' || true

log "Verifying Mesa executables:"
for bin in eglinfo glxinfo modetest weston cage chromium kmscube glmark2-es2-wayland; do
    if in_chroot bash -c "command -v $bin >/dev/null 2>&1"; then
        printf '  present: %-22s %s\n' "$bin" "$(in_chroot bash -c "command -v $bin")"
    else
        printf '  MISSING: %-22s\n' "$bin"
    fi
done

log "Inspecting Mesa DRI/libgallium for etnaviv + kmsro + RDK X5 (0x6214) hardware DB:"
in_chroot bash -c '
ls -la /usr/lib/aarch64-linux-gnu/dri/ 2>&1 | grep -E "etnaviv|kmsro|libdril|swrast|total"
ls -la /usr/lib/aarch64-linux-gnu/libgallium*.so* 2>&1
'
MESA_LIB="$(ls "$ROOTFS"/usr/lib/aarch64-linux-gnu/libgallium-*.so 2>/dev/null | head -n1 || true)"
DRIL_LIB="$ROOTFS/usr/lib/aarch64-linux-gnu/dri/libdril_dri.so"
if [ -n "$MESA_LIB" ] && command -v strings >/dev/null 2>&1; then
    for pat in etnaviv kmsro GC8000; do
        n1=$(strings "$MESA_LIB" 2>/dev/null | grep -ic -- "$pat" || true)
        n2=$(strings "$DRIL_LIB" 2>/dev/null | grep -ic -- "$pat" || true)
        printf '  strings "%-8s": libgallium=%s hits, libdril_dri=%s hits\n' "$pat" "$n1" "$n2"
    done
    if [ -L "$ROOTFS/usr/lib/aarch64-linux-gnu/dri/etnaviv_dri.so" ]; then
        echo "  etnaviv_dri.so: present -> $(readlink "$ROOTFS/usr/lib/aarch64-linux-gnu/dri/etnaviv_dri.so")"
    else
        echo "  etnaviv_dri.so: MISSING"
    fi
    if command -v python3 >/dev/null 2>&1; then
        python3 -I - "$MESA_LIB" <<'PY' || true
import struct, sys
d = open(sys.argv[1], 'rb').read()
# etnaviv hwdb identity entries (model, revision) from kernel/Mesa etnaviv_hwdb
checks = [
    ("GC7000 rev 0x6214 (RDK X5 / D-Robotics hwdb)", 0x7000, 0x6214),
    ("GC7000 rev 0x6202", 0x7000, 0x6202),
    ("GC8000 rev 0x8002", 0x8000, 0x8002),
]
for name, model, rev in checks:
    seq = struct.pack('<II', model, rev)
    cnt = d.count(seq)
    print(f"  hwdb identity {name}: {'FOUND' if cnt else 'NOT FOUND'} ({cnt} match(es) in libgallium)")
# X5 feature word from hwdb entry model 0x7000 rev 0x6214
feat = struct.pack('<I', 0xe0287cad)
print(f"  hwdb features 0xe0287cad present: {feat in d}")
PY
    fi
else
    echo "  WARNING: libgallium not found or host 'strings' unavailable; skipping binary scan"
fi

# ---------------------------------------------------------------------------
# 7. System configuration
# ---------------------------------------------------------------------------
log "Configuring hostname, hosts, locale ..."
echo "rdk-x5" > "$ROOTFS/etc/hostname"
cat > "$ROOTFS/etc/hosts" <<'EOF'
127.0.0.1	localhost
127.0.1.1	rdk-x5
::1		localhost ip6-localhost ip6-loopback
ff02::1		ip6-allnodes
ff02::2		ip6-allrouters
EOF

if grep -qE '^# *en_US\.UTF-8' "$ROOTFS/etc/locale.gen"; then
    sed -i 's/^# *en_US\.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' "$ROOTFS/etc/locale.gen"
elif ! grep -qE '^en_US\.UTF-8 UTF-8' "$ROOTFS/etc/locale.gen"; then
    echo 'en_US.UTF-8 UTF-8' >> "$ROOTFS/etc/locale.gen"
fi
in_chroot locale-gen
cat > "$ROOTFS/etc/default/locale" <<'EOF'
LANG=en_US.UTF-8
EOF

log "Configuring users, passwords, sudo ..."
for grp in sudo video render input audio plugdev netdev; do
    in_chroot getent group "$grp" >/dev/null 2>&1 || in_chroot groupadd "$grp"
done
if in_chroot id -u sunrise >/dev/null 2>&1; then
    in_chroot usermod -a -G sudo,video,render,input,audio,plugdev,netdev sunrise
    EXTRA_GROUPS=""
    if in_chroot getent group seatd >/dev/null 2>&1; then
        in_chroot usermod -a -G seatd sunrise
        EXTRA_GROUPS=",seatd"
    fi
else
    EXTRA_GROUPS=""
    if in_chroot getent group seatd >/dev/null 2>&1; then
        EXTRA_GROUPS=",seatd"
    fi
    in_chroot useradd -m -s /bin/bash -G "sudo,video,render,input,audio,plugdev,netdev${EXTRA_GROUPS}" sunrise
fi
printf 'root:sunrise\nsunrise:sunrise\n' | in_chroot chpasswd
cat > "$ROOTFS/etc/sudoers.d/10-sunrise" <<'EOF'
sunrise ALL=(ALL) NOPASSWD:ALL
EOF
chmod 0440 "$ROOTFS/etc/sudoers.d/10-sunrise"
chown root:root "$ROOTFS/etc/sudoers.d/10-sunrise"

log "Enabling services ..."
in_chroot systemctl enable ssh.service NetworkManager.service seatd.service \
    systemd-timesyncd.service serial-getty@ttyS0.service

log "Configuring /etc/fstab ..."
cat > "$ROOTFS/etc/fstab" <<'EOF'
LABEL=rootfs / ext4 defaults,noatime 0 1
LABEL=CONFIG /boot/config vfat defaults,nofail 0 2
EOF

log "Preparing /boot layout (boot.cmd / boot.scr / hobot / config.txt) ..."
mkdir -p "$ROOTFS/boot/config" "$ROOTFS/boot/hobot"
: > "$ROOTFS/boot/config.txt"
if [ -f "$BOARD_REF/boot/boot.cmd" ]; then
    cp -f "$BOARD_REF/boot/boot.cmd" "$ROOTFS/boot/boot.cmd"
else
    cp -f "$REPO_ROOT/boot/boot.cmd" "$ROOTFS/boot/boot.cmd"
fi
mkimage -C none -A arm -T script -d "$ROOTFS/boot/boot.cmd" "$ROOTFS/boot/boot.scr"

log "Copying board firmware into /lib/firmware (preserving symlinks/perms) ..."
FW_DST="$ROOTFS/lib/firmware"
mkdir -p "$FW_DST"
if [ -d "$BOARD_REF/firmware" ]; then
    rsync -a --exclude='/regulatory.db' --exclude='/regulatory.db.p7s' \
        "$BOARD_REF/firmware/" "$FW_DST/"
else
    log "NOTE: $BOARD_REF/firmware not present; skipping vendor Wi-Fi/BT firmware copy"
fi
for f in regulatory.db regulatory.db.p7s; do
    src="$BOARD_REF/firmware/$f"
    dst="$FW_DST/$f"
    [ -e "$src" ] || continue
    if [ ! -e "$dst" ]; then
        cp -a "$src" "$dst"
        log "  installed $f from board firmware"
    elif [ "$src" -nt "$dst" ]; then
        cp -a "$src" "$dst"
        log "  replaced older $f with board firmware version"
    else
        log "  keeping newer existing $f ($(stat -c '%y' "$dst" | cut -d. -f1))"
    fi
done

# Optional Wave521CL VPU firmware (not stored in public git; extract from official RDK X5
# /usr/hobot/lib/firmware/libmm/chagall.bin -> wave521cl_x5_codec_fw.bin)
WAVE5_FW_SRC=""
for cand in \
    "$WAVE5_FW" \
    "$BOARD_REF/firmware/cnm/wave521cl_x5_codec_fw.bin" \
    "$BOARD_REF/vendor-firmware/wave521cl_x5_codec_fw.bin"; do
    if [ -n "$cand" ] && [ -f "$cand" ]; then
        WAVE5_FW_SRC="$cand"
        break
    fi
done
if [ -n "$WAVE5_FW_SRC" ]; then
    install -d -m 0755 "$FW_DST/cnm"
    install -o root -g root -m 0644 "$WAVE5_FW_SRC" "$FW_DST/cnm/wave521cl_x5_codec_fw.bin"
    log "  installed Wave5 VPU firmware -> /lib/firmware/cnm/wave521cl_x5_codec_fw.bin ($(sha256sum "$WAVE5_FW_SRC" | awk '{print substr($1,1,12)}')...)"
else
    log "NOTE: Wave5 VPU firmware not found (WAVE5_FW='$WAVE5_FW'); VPU hardware codec stays inactive until /lib/firmware/cnm/wave521cl_x5_codec_fw.bin is provided."
fi

chown -R root:root "$FW_DST"

log "Writing module config files ..."
mkdir -p "$ROOTFS/etc/modules-load.d" "$ROOTFS/etc/modprobe.d"
cat > "$ROOTFS/etc/modules-load.d/rdk-x5.conf" <<'EOF'
etnaviv
sii902x
vs-x5-syscon-bridge
vs_drm
# bpu_hw_io_x5 omitted: prebuilt bpu_hw_io_x5.o_shipped (2025-01-08) has stale struct bpu_core ABI (1272B vs 1360B)
leds-gpio
rtc-hpu3501
aic8800_fdrv
EOF
cat > "$ROOTFS/etc/modprobe.d/blacklist-galcore.conf" <<'EOF'
blacklist galcore
EOF
cat > "$ROOTFS/etc/modprobe.d/blacklist-hobot-vpu.conf" <<'EOF'
blacklist hobot_vpu
EOF

log "Installing weston.ini, test helper and WebGL benchmark pages ..."
SUNRISE_UID="$(in_chroot id -u sunrise)"
SUNRISE_GID="$(in_chroot id -g sunrise)"
install -d -m 0755 "$ROOTFS/home/sunrise" "$ROOTFS/home/sunrise/.config"
chown "$SUNRISE_UID:$SUNRISE_GID" "$ROOTFS/home/sunrise" "$ROOTFS/home/sunrise/.config"

cat > "$ROOTFS/home/sunrise/.config/weston.ini" <<'EOF'
# Weston configuration for RDK X5 (DRM/KMS + etnaviv via kmsro)
[core]
backend=drm
shell=desktop-shell.so
idle-time=0
require-input=false

[shell]
locking=false
panel-position=none
background-color=0x00000000

[output]
name=HDMI-A-1
mode=preferred
transform=normal
EOF

cat > "$ROOTFS/home/sunrise/test-etnaviv-wayland.sh" <<'EOF'
#!/bin/bash
# RDK X5 etnaviv + Wayland diagnostic / launch helper
# Usage: test-etnaviv-wayland.sh [diag|weston|cage|glmark2|kmscube|chromium|bench]
set -u

export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"

ensure_runtime_dir() {
    mkdir -p "$XDG_RUNTIME_DIR"
    chmod 700 "$XDG_RUNTIME_DIR"
}

diag() {
    echo "=== Kernel ==="
    uname -a
    echo
    echo "=== DRM / etnaviv modules ==="
    for m in etnaviv drm vs_drm vs-x5-syscon-bridge sii902x galcore; do
        mod="${m//-/_}"
        if [ -d "/sys/module/$mod" ]; then
            echo "  loaded:     $m"
        else
            echo "  not loaded: $m"
        fi
    done
    echo
    echo "=== /dev/dri ==="
    ls -l /dev/dri 2>&1
    echo
    echo "=== DRM devices (sysfs) ==="
    for c in /sys/class/drm/card[0-9]*; do
        [ -e "$c" ] || continue
        echo "-- $(basename "$c") --"
        cat "$c/device/uevent" 2>/dev/null
        [ -r "$c/device/gpu" ] && echo "gpu: $(cat "$c/device/gpu")"
        [ -d "$c/device/driver" ] && echo "driver: $(readlink -f "$c/device/driver")"
    done
    echo
    echo "=== Loaded modules (drm/gpu/etnaviv) ==="
    lsmod 2>/dev/null | grep -Ei 'etnaviv|drm|kmsro|galcore|vivante|vs_' || true
    echo
    echo "=== modetest (libdrm-tests) ==="
    if command -v modetest >/dev/null 2>&1; then
        modetest -M etnaviv 2>&1 | head -n 40
    else
        echo "modetest not installed"
    fi
    echo
    echo "=== Firmware / regulator ==="
    dmesg 2>/dev/null | grep -Ei 'etnaviv|kmsro|drm|galcore|firmware' | tail -n 30
    echo
    echo "=== EGL / GL information ==="
    if command -v eglinfo >/dev/null 2>&1; then
        if [ -n "${WAYLAND_DISPLAY:-}" ] && [ -S "$XDG_RUNTIME_DIR/$WAYLAND_DISPLAY" ]; then
            echo "--- eglinfo -p wayland ---"
            eglinfo -p wayland -B 2>&1 | head -n 60
        else
            echo "(no Wayland socket at $XDG_RUNTIME_DIR/${WAYLAND_DISPLAY:-<unset>}; skipping wayland eglinfo)"
        fi
        echo "--- eglinfo -p surfaceless ---"
        eglinfo -p surfaceless -B 2>&1 | head -n 60
    else
        echo "eglinfo not installed (install mesa-utils)"
    fi
    echo
    echo "=== Installed Mesa / graphics versions ==="
    dpkg -l 2>/dev/null | grep -Ei 'mesa|libgallium|weston|cage|chromium|glmark2|kmscube' | grep '^ii' || true
}

run_weston() {
    ensure_runtime_dir
    exec weston --config="$HOME/.config/weston.ini" --log="$HOME/weston.log" "$@"
}

run_cage() {
    ensure_runtime_dir
    if [ "$#" -eq 0 ]; then
        set -- glmark2-es2-wayland
    fi
    exec cage -- "$@"
}

run_glmark2() {
    ensure_runtime_dir
    exec glmark2-es2-wayland "$@"
}

run_kmscube() {
    ensure_runtime_dir
    exec kmscube "$@"
}

run_chromium() {
    ensure_runtime_dir
    exec chromium \
        --ozone-platform=wayland \
        --ignore-gpu-blocklist \
        --use-gl=angle \
        --use-angle=gl-egl \
        --enable-features=UseOzonePlatform \
        "$@"
}

run_bench() {
    ensure_runtime_dir
    local page="${1:-webgl-bench.html}"
    echo "Starting WebGL server on 127.0.0.1:8123 (page: $page) ..."
    ( cd "$HOME" && python3 webgl_server.py ) &
    local spid=$!
    sleep 1
    chromium \
        --ozone-platform=wayland \
        --ignore-gpu-blocklist \
        --use-gl=angle \
        --use-angle=gl-egl \
        --enable-features=UseOzonePlatform \
        "http://127.0.0.1:8123/$page"
    wait "$spid" 2>/dev/null || true
    if [ -f /tmp/webgl-report.json ]; then
        echo "=== /tmp/webgl-report.json ==="
        cat /tmp/webgl-report.json
        echo
    fi
}

case "${1:-diag}" in
    diag|--diag)   diag ;;
    weston)        shift; run_weston "$@" ;;
    cage)          shift; run_cage "$@" ;;
    glmark2|glmark) shift; run_glmark2 "$@" ;;
    kmscube)       shift; run_kmscube "$@" ;;
    chromium)      shift; run_chromium "$@" ;;
    bench)         shift; run_bench "$@" ;;
    -h|--help)
        cat <<'USAGE'
Usage: test-etnaviv-wayland.sh [COMMAND] [ARGS...]

Commands:
  diag      Print kernel/module/DRM/EGL/Mesa diagnostics (default)
  weston    Launch weston with ~/.config/weston.ini (DRM backend)
  cage      Launch cage Wayland kiosk compositor (default app: glmark2-es2-wayland)
  glmark2   Run glmark2-es2-wayland on the current Wayland session
  kmscube   Run kmscube directly on DRM/KMS (no compositor needed)
  chromium  Launch Chromium with Wayland/EGL and GPU blocklist ignored
  bench     Start webgl_server.py and open WebGL benchmark in Chromium
USAGE
        ;;
    *) echo "Unknown command: $1 (try --help)" >&2; exit 2 ;;
esac
EOF
chmod 0755 "$ROOTFS/home/sunrise/test-etnaviv-wayland.sh"
chmod 0644 "$ROOTFS/home/sunrise/.config/weston.ini"

for f in webgl-bench.html webgl-test.html webgl_server.py; do
    if [ -f "$BENCH_SRC/$f" ]; then
        cp -f "$BENCH_SRC/$f" "$ROOTFS/home/sunrise/$f"
    else
        log "WARNING: benchmark file $BENCH_SRC/$f not found, skipping"
    fi
done
chown -R "$SUNRISE_UID:$SUNRISE_GID" "$ROOTFS/home/sunrise"

# ---------------------------------------------------------------------------
# 7b. Optional Mesa 26.3.3 overlay, rdk-wayland toolkit, antenna switch, env
# ---------------------------------------------------------------------------
if [ -n "$MESA_ROOT" ] && [ -d "$MESA_ROOT/usr" ]; then
    log "Overlaying Mesa 26.3.3 from $MESA_ROOT ..."
    rsync -a --no-owner --no-group --chown=root:root "$MESA_ROOT/usr/" "$ROOTFS/usr/"
    [ -d "$MESA_ROOT/etc" ] && rsync -a --no-owner --no-group --chown=root:root "$MESA_ROOT/etc/" "$ROOTFS/etc/"
    in_chroot /sbin/ldconfig
fi

if [ -d "$WAYLAND_TOOLS" ]; then
    log "Installing rdk-wayland toolkit into /home/sunrise/rdk-wayland ..."
    install -d -m 0755 "$ROOTFS/home/sunrise/rdk-wayland"
    for f in run-chromium verify check-scanout.py weston-rgb565.ini bands.html wlr-randr.copyright; do
        [ -f "$WAYLAND_TOOLS/$f" ] && cp -f "$WAYLAND_TOOLS/$f" "$ROOTFS/home/sunrise/rdk-wayland/$f"
    done
    [ -f "$WAYLAND_TOOLS/webgl-bench.html" ] && cp -f "$WAYLAND_TOOLS/webgl-bench.html" "$ROOTFS/home/sunrise/webgl-bench.html"
    chmod 0755 "$ROOTFS/home/sunrise/rdk-wayland"/{run-chromium,verify,check-scanout.py} 2>/dev/null || true
    chown -R "$SUNRISE_UID:$SUNRISE_GID" "$ROOTFS/home/sunrise/rdk-wayland" "$ROOTFS/home/sunrise/webgl-bench.html" 2>/dev/null || true
fi

if [ -f "$REPO_ROOT/systemd/rdk-wifi-antenna.service" ] && [ -f "$REPO_ROOT/systemd/switch_antenna" ]; then
    install -o root -g root -m 0755 "$REPO_ROOT/systemd/switch_antenna" "$ROOTFS/usr/local/bin/switch_antenna"
    install -o root -g root -m 0644 "$REPO_ROOT/systemd/rdk-wifi-antenna.service" "$ROOTFS/etc/systemd/system/rdk-wifi-antenna.service"
    in_chroot systemctl enable rdk-wifi-antenna.service || true
fi

if [ -f "$REPO_ROOT/systemd/rdk-grow-rootfs.service" ] && [ -f "$REPO_ROOT/systemd/rdk-grow-rootfs" ]; then
    log "Installing online first-boot rootfs auto-expansion service ..."
    install -D -o root -g root -m 0755 "$REPO_ROOT/systemd/rdk-grow-rootfs" \
        "$ROOTFS/usr/local/sbin/rdk-grow-rootfs"
    install -D -o root -g root -m 0644 "$REPO_ROOT/systemd/rdk-grow-rootfs.service" \
        "$ROOTFS/etc/systemd/system/rdk-grow-rootfs.service"
    in_chroot systemctl enable rdk-grow-rootfs.service
fi

log "Configuring /etc/environment (ETNA_MESA_DEBUG=no_ts) ..."
if [ -f "$ROOTFS/etc/environment" ] && grep -q '^ETNA_MESA_DEBUG=' "$ROOTFS/etc/environment"; then
    sed -i 's/^ETNA_MESA_DEBUG=.*/ETNA_MESA_DEBUG=no_ts/' "$ROOTFS/etc/environment"
else
    printf 'ETNA_MESA_DEBUG=no_ts\n' >> "$ROOTFS/etc/environment"
fi
chown root:root "$ROOTFS/etc/environment"
chmod 0644 "$ROOTFS/etc/environment"

# ---------------------------------------------------------------------------
# 7c. Optional desktop stack (DESKTOP=1): labwc 0.20.2 + Raspberry Pi Wayland
#     shell (wf-panel-pi / pcmanfm-pi / PiXtrix) + wayvnc 0.10.x + greetd
#
# Strict pin allowlist in /etc/apt/preferences.d/20-raspberrypi pulls labwc
# 0.20.2, libwlroots-0.20, the RPi desktop shell, and RPi's wayvnc 0.10.x
# (+ libneatvnc1 / libaml1 + RPi ffmpeg 8:7.1.6 runtime libs; wayvnc's unused
# raspi-config dependency is satisfied by an empty Provides virtual package)
# while keeping Mesa, chromium, greetd and everything else pure Debian Trixie.
# No Xorg server is installed (X11 needs are served by Xwayland). Zero Xfce
# components remain.
# ---------------------------------------------------------------------------
if [ "$DESKTOP" = 1 ]; then
    log "DESKTOP=1: configuring allowlisted Raspberry Pi APT repository ..."
    # Install gpgv from Debian Trixie FIRST so /usr/bin/gpgv exists before
    # 99rpi-gpgv points APT::Key::GPGVCommand at it (apt 3.0.4 uses sqv by
    # default and does not preinstall gpgv in debootstrap minbase).
    if [ ! -x "$ROOTFS/usr/bin/gpgv" ]; then
        log "Installing gpgv before enabling archive.raspberrypi.com ..."
        apt_install gpgv
    fi
    install -D -o root -g root -m 0644 "$DESKTOP_SRC/apt/raspberrypi-archive-keyring.gpg" \
        "$ROOTFS/usr/share/keyrings/raspberrypi-archive-keyring.gpg"
    install -D -o root -g root -m 0644 "$DESKTOP_SRC/apt/raspi.sources" \
        "$ROOTFS/etc/apt/sources.list.d/raspi.sources"
    install -D -o root -g root -m 0644 "$DESKTOP_SRC/apt/20-raspberrypi" \
        "$ROOTFS/etc/apt/preferences.d/20-raspberrypi"
    install -D -o root -g root -m 0644 "$DESKTOP_SRC/apt/11-wayland-backports" \
        "$ROOTFS/etc/apt/preferences.d/11-wayland-backports"
    install -D -o root -g root -m 0644 "$DESKTOP_SRC/apt/99rpi-gpgv" \
        "$ROOTFS/etc/apt/apt.conf.d/99rpi-gpgv"

    log "DESKTOP=1: updating apt indices (Debian + allowlisted RPi archive) ..."
    in_chroot apt-get update

    # Purge any legacy Xfce packages installed in a pre-existing desktop rootfs
    # before installing the new stack (dpkg-query filter avoids naming packages
    # that were never installed; purge/autoremove clean lib* orphans too).
    log "Purging legacy Xfce packages and removing Xfce configuration ..."
    mapfile -t XFCE_INSTALLED < <(in_chroot dpkg-query -W -f='${Package}\n' 2>/dev/null \
        | grep -E '^(xfce4|libxfce4|libxfconf|xfconf|libgarcon|libthunarx|thunar|mousepad|libmousepad|libexo-|exo-utils|tumbler|libtumbler|gtk2-engines-xfce|network-manager-applet|nm-connection-editor)' || true)
    if [ "${#XFCE_INSTALLED[@]}" -gt 0 ]; then
        log "  purging: ${XFCE_INSTALLED[*]}"
        in_chroot apt-get purge -y "${XFCE_INSTALLED[@]}"
    fi
    in_chroot apt-get autoremove --purge -y
    rm -rf "$ROOTFS/etc/xdg/xfce4" "$ROOTFS/home/sunrise/.config/xfce4"

    # Never let an apt/dpkg hold block labwc/libdrm/libxkbcommon/wayvnc upgrades.
    in_chroot apt-mark unhold labwc libwlroots-0.20 libdrm2 libdrm-common libxkbcommon0 wayvnc \
        >/dev/null 2>&1 || true

    # Migrate away from older custom Debian-0.9.1 wayvnc glue on reused rootfs:
    # remove /etc/systemd/system/wayvnc*.service (which would mask the package
    # units in /usr/lib/systemd/system/), old wants symlinks, libexec helpers,
    # and the pre-0.10 /etc/pam.d/wayvnc so dpkg installs RPi wayvnc's
    # pam_allow_desktopuser.so conffile cleanly instead of keeping the old file
    # under --force-confold.
    rm -f "$ROOTFS/etc/systemd/system/wayvnc.service" \
        "$ROOTFS/etc/systemd/system/wayvnc-control.service" \
        "$ROOTFS/etc/systemd/system/wayvnc-generate-keys.service" \
        "$ROOTFS/etc/systemd/system/multi-user.target.wants/wayvnc.service" \
        "$ROOTFS/etc/systemd/system/wayvnc.service.wants/wayvnc-control.service" \
        "$ROOTFS/usr/local/libexec/wayvnc-control" \
        "$ROOTFS/usr/local/libexec/wayvnc-generate-keys"
    if [ -f "$ROOTFS/etc/pam.d/wayvnc" ] \
            && ! grep -q 'pam_allow_desktopuser.so' "$ROOTFS/etc/pam.d/wayvnc"; then
        rm -f "$ROOTFS/etc/pam.d/wayvnc"
    fi
    if [ -f "$ROOTFS/usr/lib/sysusers.d/vnc.conf" ] \
            && ! in_chroot dpkg -S /usr/lib/sysusers.d/vnc.conf >/dev/null 2>&1; then
        rm -f "$ROOTFS/usr/lib/sysusers.d/vnc.conf"
    fi

    # Satisfy RPi wayvnc's unused `Depends: raspi-config` (only referenced by
    # /usr/sbin/wayvnc-run.sh, which our systemd drop-in overrides) via a tiny
    # 0-file Debian virtual package so raspi-config / raspi-utils-core are never
    # installed and apt/dpkg stay 100% consistent across future upgrades.
    if [ "$(in_chroot dpkg-query -W -f='${Status}\n' rdk-wayvnc-no-raspi-config 2>/dev/null || true)" != "install ok installed" ]; then
        log "Installing empty virtual package rdk-wayvnc-no-raspi-config (Provides: raspi-config) ..."
        DUMMY_DIR="$(mktemp -d "$ROOTFS/tmp/rdk-dummy.XXXXXX")"
        mkdir -p "$DUMMY_DIR/DEBIAN"
        chmod 0755 "$DUMMY_DIR" "$DUMMY_DIR/DEBIAN"
        cat > "$DUMMY_DIR/DEBIAN/control" <<'EOF_DUMMY'
Package: rdk-wayvnc-no-raspi-config
Version: 1.0
Section: misc
Priority: optional
Architecture: all
Multi-Arch: foreign
Provides: raspi-config (= 99999999+1)
Maintainer: RDK X5 Desktop <root@localhost>
Description: Dummy package satisfying RPi wayvnc's unused raspi-config dependency
 RPi's wayvnc Debian package depends on raspi-config solely for its Pi-specific
 /usr/sbin/wayvnc-run.sh wrapper, which RDK X5 overrides via a systemd drop-in.
 This empty package satisfies the dependency cleanly without installing
 raspi-config or raspi-utils-core.
EOF_DUMMY
        chmod 0644 "$DUMMY_DIR/DEBIAN/control"
        in_chroot dpkg-deb --root-owner-group --build \
            "/tmp/$(basename "$DUMMY_DIR")" "/tmp/rdk-wayvnc-no-raspi-config.deb"
        in_chroot dpkg -i /tmp/rdk-wayvnc-no-raspi-config.deb
        rm -rf "$DUMMY_DIR" "$ROOTFS/tmp/rdk-wayvnc-no-raspi-config.deb"
    fi
    # Purge raspi-config / raspi-utils-core if previously installed on a reused rootfs.
    mapfile -t RASPI_CFG_INSTALLED < <(in_chroot dpkg-query -W -f='${Package}\n' 2>/dev/null \
        | grep -E '^(raspi-config|raspi-config-core|raspi-utils-core|libgpiolib0)$' || true)
    if [ "${#RASPI_CFG_INSTALLED[@]}" -gt 0 ]; then
        log "Purging unused raspi-config packages: ${RASPI_CFG_INSTALLED[*]}"
        in_chroot apt-get purge -y "${RASPI_CFG_INSTALLED[@]}"
    fi

    DESKTOP_PKGS=(
        # Compositor + wlroots 0.20 stack (pinned 990 from archive.raspberrypi.com).
        # libdrm* and libxkbcommon* are explicitly included so versions align
        # with libwlroots-0.20's libdrm2 >= 2.4.129 / libxkbcommon0 >= 1.8.0 deps.
        labwc libwlroots-0.20
        libdrm2 libdrm-common libdrm-etnaviv1 libdrm-amdgpu1 libdrm-tegra0
        libdrm-freedreno1 libdrm-intel1 libdrm-nouveau2 libdrm-radeon1 libdrm-tests
        libxkbcommon0 libxkbcommon-x11-0 libliftoff0
        # Raspberry Pi desktop shell + panel plugins (RPi archive, pin 990).
        wf-panel-pi
        wfplug-menu wfplug-netman wfplug-volumepulse wfplug-bluetooth
        wfplug-clock wfplug-ejecter wfplug-cpu wfplug-wlist
        pplug-netman-schema pplug-ejecter-data lp-connection-editor
        libnma0 libnma-common
        # pcmanfm-pi ships /usr/bin/pcmanfm and pcmanfm.desktop and
        # Breaks/Replaces Debian's pcmanfm package — do NOT also request pcmanfm.
        pcmanfm-pi libfm4t64 libfm-gtk3-4t64 libfm-modules libfm-extra4t64
        libfm-data libfm-gtk-data libgtk-layer-shell0 lxmenu-data
        lxterminal pishutdown pipanel rpcc sudopwd
        pixtrix-theme pixtrix-icons gtk2-engines-pixflat fonts-nunito-sans
        rpd-wallpaper-trixie xsettingsd
        # VNC (wayvnc 0.10.x from RPi 990 allowlist) + Wayland tools / greeter (Debian Trixie).
        wayvnc greetd tuigreet
        wlr-randr kanshi swaybg wlrctl grim slurp wl-clipboard
        xwayland openssl dbus-user-session gpgv libglib2.0-bin
        # GTK polkit agent, themes/icons fallbacks and portals.
        lxpolkit adwaita-icon-theme hicolor-icon-theme librsvg2-common
        xdg-desktop-portal-wlr xdg-desktop-portal-gtk xdg-utils
        # Audio (user services are enabled globally by the packages).
        pipewire pipewire-pulse wireplumber pavucontrol
        # GTK3 editor (no Xfce deps), file-manager/VFS/menu/mime helpers.
        geany libmenu-cache-bin desktop-file-utils shared-mime-info
        gvfs gvfs-backends gvfs-fuse
    )
    apt_install "${DESKTOP_PKGS[@]}"
    # Drop orphaned libraries (note: libwlroots-0.18 stays if cage still depends on it).
    in_chroot apt-get autoremove --purge -y
    in_chroot apt-get check

    # RDK X5 native rpcc About plugin (upstream librpcc_about.so reads Pi-only files).
    CROSS_CC="${CROSS_CC:-aarch64-linux-gnu-gcc}"
    command -v "$CROSS_CC" >/dev/null 2>&1 \
        || die "CROSS_CC '$CROSS_CC' not found on host (needed to build rpcc About plugin)"
    RPPC_LIBDIR="$ROOTFS/usr/lib/aarch64-linux-gnu"
    for lib in libgtk-3.so.0 libgobject-2.0.so.0 libglib-2.0.so.0; do
        [ -e "$RPPC_LIBDIR/$lib" ] || die "missing $RPPC_LIBDIR/$lib"
    done
    log "Building RDK X5 rpcc About plugin with $CROSS_CC ..."
    RPCC_ABOUT_SO="$(mktemp /tmp/rdk-librpcc_about.XXXXXX.so)"
    "$CROSS_CC" -shared -fPIC -O2 -Wall -Wextra -Werror \
        -Wl,--no-as-needed -Wl,--allow-shlib-undefined \
        -o "$RPCC_ABOUT_SO" "$DESKTOP_SRC/rpcc-about/rdk-rpcc-about.c" \
        "$RPPC_LIBDIR/libgtk-3.so.0" \
        "$RPPC_LIBDIR/libgobject-2.0.so.0" \
        "$RPPC_LIBDIR/libglib-2.0.so.0"
    if readelf -d "$RPCC_ABOUT_SO" | grep -Fq "$ROOTFS"; then
        rm -f "$RPCC_ABOUT_SO"
        die "built librpcc_about.so embeds a build-root path in its dynamic section"
    fi
    RPCC_PLUGIN_PATH="/usr/lib/aarch64-linux-gnu/rpcc/librpcc_about.so"
    RPCC_DIVERT_DIR="/usr/lib/aarch64-linux-gnu/rpcc-diverted"
    RPCC_DIVERT_PATH="${RPCC_DIVERT_DIR}/librpcc_about.so.rpi"
    # Divert OUTSIDE /usr/lib/aarch64-linux-gnu/rpcc/ because rpcc dlopens every
    # file in its plugin directory (a sibling .rpi file creates a duplicate About tab).
    install -d -o root -g root -m 0755 "$ROOTFS$RPCC_DIVERT_DIR"
    if [ "$(in_chroot dpkg-divert --truename "$RPCC_PLUGIN_PATH")" = "${RPCC_PLUGIN_PATH}.rpi" ]; then
        rm -f "$ROOTFS$RPCC_PLUGIN_PATH"
        in_chroot dpkg-divert --package rdk-x5-desktop --remove --rename "$RPCC_PLUGIN_PATH"
    fi
    if [ -z "$(in_chroot dpkg-divert --list "$RPCC_PLUGIN_PATH")" ]; then
        in_chroot dpkg-divert --package rdk-x5-desktop --add --rename \
            --divert "$RPCC_DIVERT_PATH" "$RPCC_PLUGIN_PATH"
    fi
    install -o root -g root -m 0644 "$RPCC_ABOUT_SO" "$ROOTFS$RPCC_PLUGIN_PATH"
    rm -f "$RPCC_ABOUT_SO"

    log "Installing desktop configuration from $DESKTOP_SRC ..."
    # --- system-wide files (root:root, always refreshed from the repo) ------
    install -d -o root -g root -m 0755 "$ROOTFS/etc/default" \
        "$ROOTFS/etc/chromium.d" "$ROOTFS/etc/xdg"
    install -o root -g root -m 0644 "$DESKTOP_SRC/rdk-desktop.default" \
        "$ROOTFS/etc/default/rdk-desktop"
    install -D -o root -g root -m 0755 "$DESKTOP_SRC/bin/rdk-desktop-session" \
        "$ROOTFS/usr/local/bin/rdk-desktop-session"
    rm -f "$ROOTFS/usr/local/bin/rdk-vnc"

    # RPi wayvnc 0.10.x ships native systemd units (/usr/lib/systemd/system/
    # wayvnc*.service), /usr/sbin/wayvnc-control.py (SCM_RIGHTS fd-passing),
    # /usr/sbin/wayvnc-generate-keys.sh, /etc/pam.d/wayvnc (with
    # pam_allow_desktopuser.so), and /usr/lib/sysusers.d/vnc.conf. We only
    # supply /etc/wayvnc/config and two minimal RDK X5 systemd drop-ins.
    install -D -o root -g root -m 0644 "$DESKTOP_SRC/wayvnc/config" \
        "$ROOTFS/etc/wayvnc/config"
    install -D -o root -g root -m 0644 "$DESKTOP_SRC/wayvnc/wayvnc-rdk-x5.conf" \
        "$ROOTFS/etc/systemd/system/wayvnc.service.d/rdk-x5.conf"
    install -D -o root -g root -m 0644 "$DESKTOP_SRC/wayvnc/wayvnc-control-rdk-x5.conf" \
        "$ROOTFS/etc/systemd/system/wayvnc-control.service.d/rdk-x5.conf"
    rm -f "$ROOTFS/etc/wayvnc"/*.dpkg-* "$ROOTFS/etc/pam.d/wayvnc.dpkg-"*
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
    # Legacy supervisor/per-user config cleanup. Never pre-generate /etc/wayvnc
    # keys in the image: wayvnc-generate-keys.service creates per-board keys on
    # first boot. Also remove any stale keys on a reused rootfs.
    rm -f "$ROOTFS/etc/wayvnc"/*.pem \
        "$ROOTFS/etc/xdg/rdk-desktop/wayvnc.config"
    rmdir "$ROOTFS/etc/xdg/rdk-desktop" 2>/dev/null || true
    rm -rf "$ROOTFS/home/sunrise/.config/wayvnc" \
        "$ROOTFS/home/sunrise/.local/state/rdk-vnc"
    install -D -o root -g root -m 0644 "$DESKTOP_SRC/greetd/config.toml" \
        "$ROOTFS/etc/greetd/config.toml"
    install -o root -g root -m 0644 "$DESKTOP_SRC/chromium/rdk-wayland" \
        "$ROOTFS/etc/chromium.d/rdk-wayland"
    # polkit rule: let netdev/sudo members run NetworkManager actions (Wi-Fi
    # scans, ...) without the lxpolkit "System policy prevents Wi-Fi scans"
    # password dialog popping up at boot.
    install -D -o root -g root -m 0644 \
        "$DESKTOP_SRC/polkit/50-rdk-networkmanager.rules" \
        "$ROOTFS/etc/polkit-1/rules.d/50-rdk-networkmanager.rules"

    # labwc system-wide fallback config (~/.config/labwc wins when seeded)
    install -d -o root -g root -m 0755 "$ROOTFS/etc/xdg/labwc"
    for f in rc.xml menu.xml environment autostart; do
        install -o root -g root -m 0644 "$DESKTOP_SRC/labwc/$f" \
            "$ROOTFS/etc/xdg/labwc/$f"
    done
    # autostart is executed by labwc via `sh`; keep it executable for clarity
    chmod 0755 "$ROOTFS/etc/xdg/labwc/autostart"

    # Raspberry Pi shell / desktop / theme system-wide defaults
    install -D -o root -g root -m 0644 "$DESKTOP_SRC/wf-panel-pi/wf-panel-pi.ini" \
        "$ROOTFS/etc/xdg/wf-panel-pi/wf-panel-pi.ini"
    install -D -o root -g root -m 0644 "$DESKTOP_SRC/pcmanfm/pcmanfm.conf" \
        "$ROOTFS/etc/xdg/pcmanfm/default/pcmanfm.conf"
    install -D -o root -g root -m 0644 "$DESKTOP_SRC/pcmanfm/desktop-items-0.conf" \
        "$ROOTFS/etc/xdg/pcmanfm/default/desktop-items-0.conf"
    install -D -o root -g root -m 0644 "$DESKTOP_SRC/gtk/gtk-3.0-settings.ini" \
        "$ROOTFS/etc/gtk-3.0/settings.ini"
    install -D -o root -g root -m 0644 "$DESKTOP_SRC/xsettingsd/xsettingsd.conf" \
        "$ROOTFS/etc/xsettingsd/xsettingsd.conf"
    install -D -o root -g root -m 0644 \
        "$DESKTOP_SRC/glib-schemas/10_rdk-desktop.gschema.override" \
        "$ROOTFS/usr/share/glib-2.0/schemas/10_rdk-desktop.gschema.override"
    log "Compiling GSettings schemas with the RDK desktop override ..."
    [ -x "$ROOTFS/usr/bin/glib-compile-schemas" ] \
        || die "glib-compile-schemas missing (libglib2.0-bin not installed?)"
    in_chroot /usr/bin/glib-compile-schemas /usr/share/glib-2.0/schemas

    # --- per-user seeds (non-destructive after legacy Xfce migration) --------
    XDG_HOME="$ROOTFS/home/sunrise/.config"

    # One-time migration from the legacy Xfce seeds: only when the per-user
    # config still looks like the old Xfce seed do we remove the stale files
    # so seed_user_file writes fresh RPi desktop templates. Re-running once the
    # RPi desktop is in place never overwrites user customizations.
    if grep -q 'xfce4-panel' "$XDG_HOME/labwc/autostart" 2>/dev/null \
            || grep -q 'gtk-theme-name=Adwaita' "$XDG_HOME/gtk-3.0/settings.ini" 2>/dev/null; then
        log "Migrating legacy Xfce per-user config seeds to Raspberry Pi desktop ..."
        rm -f "$XDG_HOME/labwc/rc.xml" "$XDG_HOME/labwc/menu.xml" \
            "$XDG_HOME/labwc/environment" "$XDG_HOME/labwc/autostart" \
            "$XDG_HOME/gtk-3.0/settings.ini"
    fi
    # Migrate legacy per-user autostart/menu that referenced the removed rdk-vnc script.
    if grep -q 'rdk-vnc start' "$XDG_HOME/labwc/autostart" 2>/dev/null; then
        log "Removing legacy rdk-vnc start seed from ~sunrise/.config/labwc/autostart ..."
        rm -f "$XDG_HOME/labwc/autostart"
    fi
    if grep -q 'rdk-vnc' "$XDG_HOME/labwc/menu.xml" 2>/dev/null; then
        log "Removing legacy rdk-vnc menu seed from ~sunrise/.config/labwc/menu.xml ..."
        rm -f "$XDG_HOME/labwc/menu.xml"
    fi
    # Migrate stale default wf-panel-pi seed that still included the `cpu` widget.
    if grep -qx 'widgets_right=tray spacing2 ejecter spacing2 bluetooth spacing2 netman spacing2 volumepulse spacing2 cpu spacing2 clock' \
            "$XDG_HOME/wf-panel-pi/wf-panel-pi.ini" 2>/dev/null; then
        log "Removing stale cpu-widget seed from ~sunrise/.config/wf-panel-pi/wf-panel-pi.ini ..."
        rm -f "$XDG_HOME/wf-panel-pi/wf-panel-pi.ini"
    fi

    install -d -o "$SUNRISE_UID" -g "$SUNRISE_GID" -m 0755 \
        "$ROOTFS/home/sunrise/Desktop" \
        "$XDG_HOME/labwc" \
        "$XDG_HOME/wf-panel-pi" \
        "$XDG_HOME/pcmanfm/default" \
        "$XDG_HOME/gtk-3.0" \
        "$XDG_HOME/xsettingsd"
    seed_user_file() {
        local src="$1" rel="$2" mode="${3:-0644}"
        local dst="$ROOTFS/home/sunrise/$rel"
        if [ ! -e "$dst" ]; then
            install -D -o "$SUNRISE_UID" -g "$SUNRISE_GID" -m "$mode" \
                "$src" "$dst"
            log "  seeded ~/$rel"
        else
            log "  keeping existing ~/$rel"
        fi
    }
    seed_user_file "$DESKTOP_SRC/labwc/rc.xml"       ".config/labwc/rc.xml"
    # Migrate legacy <labwc_config> root to <openbox_config> so rpcc pipanel's
    # XPath /o:openbox_config/o:theme works, preserving user keybind edits.
    if [ -f "$XDG_HOME/labwc/rc.xml" ] \
            && grep -q '<labwc_config>' "$XDG_HOME/labwc/rc.xml"; then
        sed -i \
            -e 's|<labwc_config>|<openbox_config xmlns="http://openbox.org/3.4/rc">|' \
            -e 's|</labwc_config>|</openbox_config>|' \
            "$XDG_HOME/labwc/rc.xml"
        log "  migrated ~/.config/labwc/rc.xml root tag to openbox_config"
    fi
    seed_user_file "$DESKTOP_SRC/labwc/menu.xml"     ".config/labwc/menu.xml"
    seed_user_file "$DESKTOP_SRC/labwc/environment"  ".config/labwc/environment"
    seed_user_file "$DESKTOP_SRC/labwc/autostart"    ".config/labwc/autostart" 0755
    seed_user_file "$DESKTOP_SRC/wf-panel-pi/wf-panel-pi.ini" \
        ".config/wf-panel-pi/wf-panel-pi.ini"
    seed_user_file "$DESKTOP_SRC/pcmanfm/pcmanfm.conf" \
        ".config/pcmanfm/default/pcmanfm.conf"
    seed_user_file "$DESKTOP_SRC/pcmanfm/desktop-items-0.conf" \
        ".config/pcmanfm/default/desktop-items-0.conf"
    seed_user_file "$DESKTOP_SRC/gtk/gtk-3.0-settings.ini" \
        ".config/gtk-3.0/settings.ini"
    seed_user_file "$DESKTOP_SRC/xsettingsd/xsettingsd.conf" \
        ".config/xsettingsd/xsettingsd.conf"

    # install -d/-D only chown the leaf directory they create; chown the whole
    # per-user config tree (and ~/.local when present) recursively so no
    # root-owned intermediate directory can ever break user daemons.
    chown -R "$SUNRISE_UID:$SUNRISE_GID" "$ROOTFS/home/sunrise/.config"
    chown "$SUNRISE_UID:$SUNRISE_GID" "$ROOTFS/home/sunrise/Desktop"
    if [ -d "$ROOTFS/home/sunrise/.local" ]; then
        chown -R "$SUNRISE_UID:$SUNRISE_GID" "$ROOTFS/home/sunrise/.local"
    fi

    # Refresh ld.so.cache after desktop package installation so /usr/local
    # Mesa 26.3.3 (EGL + GLX) stays indexed ahead of Debian backports libs.
    in_chroot /sbin/ldconfig

    # --- greetd owns VT1: enable it, stop getty@tty1 from fighting it ------
    log "Enabling greetd.service and masking getty@tty1.service ..."
    in_chroot systemctl enable greetd.service wayvnc.service wayvnc-control.service
    in_chroot systemctl disable getty@tty1.service 2>/dev/null || true
    rm -f "$ROOTFS/etc/systemd/system/getty.target.wants/getty@tty1.service"
    in_chroot systemctl mask getty@tty1.service 2>/dev/null \
        || ln -sfn /dev/null "$ROOTFS/etc/systemd/system/getty@tty1.service"
    [ "$(readlink -f "$ROOTFS/etc/systemd/system/getty@tty1.service" 2>/dev/null)" = /dev/null ] \
        || die "failed to mask getty@tty1.service (greetd owns VT1)"

    log "Desktop binaries present in the rootfs:"
    for bin in labwc wayvnc wayvncctl greetd tuigreet Xwayland \
               wf-panel-pi wfpanelctl pcmanfm lxterminal geany pishutdown rpcc \
               pavucontrol lxpolkit xsettingsd wlr-randr kanshi swaybg wlrctl \
               grim slurp; do
        if in_chroot bash -c "command -v $bin >/dev/null 2>&1"; then
            printf '  present: %-16s %s\n' "$bin" "$(in_chroot bash -c "command -v $bin")"
        else
            printf '  MISSING: %-16s\n' "$bin"
        fi
    done
else
    log "DESKTOP=0: skipping the Raspberry Pi desktop / wayvnc / greetd stack."
fi

# ---------------------------------------------------------------------------
# 8. Cleanup
# ---------------------------------------------------------------------------
log "Cleaning apt caches and build-only files ..."
in_chroot apt-get clean
rm -rf "$ROOTFS/var/lib/apt/lists/"*
rm -f "$ROOTFS/usr/sbin/policy-rc.d"
rm -rf "$ROOTFS/tmp/"* "$ROOTFS/var/tmp/"* 2>/dev/null || true

# Report installed versions
log "Installed package versions:"
in_chroot bash -c '
for p in libegl-mesa0 libgl1-mesa-dri libgbm1 mesa-libgallium libglx-mesa0 \
         weston cage chromium kmscube glmark2-es2-wayland mesa-utils \
         libdrm-tests; do
    v=$(dpkg-query -W -f="\${Version}" "$p" 2>/dev/null) && printf "  %-24s %s\n" "$p" "$v" || true
done
'
if [ "$DESKTOP" = 1 ]; then
    in_chroot bash -c '
for p in labwc libwlroots-0.20 wayvnc libneatvnc1 libaml1 greetd tuigreet xwayland \
         wf-panel-pi pcmanfm-pi lxterminal geany pishutdown pipanel rpcc \
         lxpolkit pipewire wireplumber; do
    v=$(dpkg-query -W -f="\${Version}" "$p" 2>/dev/null) && printf "  %-24s %s\n" "$p" "$v" || true
done
    '
fi

# Explicit pre-exit unmount + verification
cleanup_mounts_now() {
    local i m
    for (( i=${#BIND_MOUNTS[@]}-1; i>=0; i-- )); do
        m="${BIND_MOUNTS[$i]}"
        if mountpoint -q "$m" 2>/dev/null; then
            umount "$m" 2>/dev/null || umount -l "$m" 2>/dev/null
        fi
    done
    BIND_MOUNTS=()
}
log "Unmounting chroot bind mounts ..."
cleanup_mounts_now
if awk -v r="$ROOTFS" 'index($2, r "/") == 1 { found=1 } END { exit !found }' /proc/mounts; then
    echo "WARNING: mounts still present under $ROOTFS:" >&2
    awk -v r="$ROOTFS" 'index($2, r "/") == 1' /proc/mounts >&2
    exit 1
fi
log "No mounts remain under $ROOTFS."

log "Rootfs size: $(du -sh "$ROOTFS" | cut -f1)"
log "Rootfs build complete: $ROOTFS (DESKTOP=$DESKTOP)"
