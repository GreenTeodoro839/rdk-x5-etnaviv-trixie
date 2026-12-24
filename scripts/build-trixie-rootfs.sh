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
# DESKTOP=1 (default) additionally installs the labwc + Xfce 4.20 + wayvnc +
# greetd desktop stack from the repo's desktop/ directory (separate ROOTFS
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

log "Configuring /etc/environment (ETNA_MESA_DEBUG=no_ts) ..."
if [ -f "$ROOTFS/etc/environment" ] && grep -q '^ETNA_MESA_DEBUG=' "$ROOTFS/etc/environment"; then
    sed -i 's/^ETNA_MESA_DEBUG=.*/ETNA_MESA_DEBUG=no_ts/' "$ROOTFS/etc/environment"
else
    printf 'ETNA_MESA_DEBUG=no_ts\n' >> "$ROOTFS/etc/environment"
fi
chown root:root "$ROOTFS/etc/environment"
chmod 0644 "$ROOTFS/etc/environment"

# ---------------------------------------------------------------------------
# 7c. Optional desktop stack (DESKTOP=1): labwc + Xfce 4.20 + wayvnc + greetd
#
# All packages are verified Debian 13 (trixie) arm64 main; none pulls in an
# Xorg server (X11 needs are served by labwc's Xwayland dependency).
# ---------------------------------------------------------------------------
if [ "$DESKTOP" = 1 ]; then
    log "DESKTOP=1: installing labwc + Xfce 4.20 + wayvnc + greetd stack ..."
    DESKTOP_PKGS=(
        # Wayland compositor / VNC / login manager
        labwc wayvnc greetd tuigreet
        # Output & session helpers (wlr-randr is also in the base graphics set)
        wlr-randr kanshi swaybg wlrctl grim slurp wl-clipboard
        # XWayland (GLX via the Mesa 26.3.3 overlay's libGLX_mesa.so.0)
        xwayland
        # VNC key/cert generation (wayvnc needs PKCS#1 RSA + self-signed TLS)
        openssl
        # Per-user D-Bus session (systemd user instance bus at $XDG_RUNTIME_DIR/bus)
        dbus-user-session
        # Xfce 4.20 core GTK3 components (Wayland-native panel via layer-shell)
        xfce4-panel xfce4-whiskermenu-plugin xfce4-pulseaudio-plugin
        xfce4-terminal thunar mousepad
        # System tray network status + lightweight GTK polkit agent
        # (policykit-1-gnome was removed from trixie; lxpolkit replaces it)
        network-manager-applet lxpolkit
        # Icons / cursors (Adwaita) and portals
        adwaita-icon-theme hicolor-icon-theme
        # gdk-pixbuf SVG loader: many Xfce/GTK icons are SVG and
        # --no-install-recommends would otherwise omit it (panel/menu icons
        # break with "Unrecognized image file format")
        librsvg2-common
        xdg-desktop-portal-wlr xdg-desktop-portal-gtk xdg-utils
        # Audio (user services are enabled globally by the packages)
        pipewire pipewire-pulse wireplumber pavucontrol
    )
    apt_install "${DESKTOP_PKGS[@]}"

    log "Installing desktop configuration from $REPO_ROOT/desktop ..."
    DESKTOP_SRC="$REPO_ROOT/desktop"

    # --- system-wide files (root:root, always refreshed from the repo) ------
    install -d -o root -g root -m 0755 "$ROOTFS/etc/default" \
        "$ROOTFS/etc/chromium.d" "$ROOTFS/etc/xdg"
    install -o root -g root -m 0644 "$DESKTOP_SRC/rdk-desktop.default" \
        "$ROOTFS/etc/default/rdk-desktop"
    install -D -o root -g root -m 0755 "$DESKTOP_SRC/bin/rdk-desktop-session" \
        "$ROOTFS/usr/local/bin/rdk-desktop-session"
    install -D -o root -g root -m 0755 "$DESKTOP_SRC/bin/rdk-vnc" \
        "$ROOTFS/usr/local/bin/rdk-vnc"
    install -D -o root -g root -m 0644 "$DESKTOP_SRC/wayvnc.config" \
        "$ROOTFS/etc/xdg/rdk-desktop/wayvnc.config"
    install -D -o root -g root -m 0644 "$DESKTOP_SRC/greetd/config.toml" \
        "$ROOTFS/etc/greetd/config.toml"
    install -o root -g root -m 0644 "$DESKTOP_SRC/chromium/rdk-wayland" \
        "$ROOTFS/etc/chromium.d/rdk-wayland"
    install -D -o root -g root -m 0644 "$DESKTOP_SRC/xfce4/xfce4-panel.xml" \
        "$ROOTFS/etc/xdg/xfce4/xfconf/xfce-perchannel-xml/xfce4-panel.xml"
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

    # --- per-user seeds (non-destructive: never clobber existing config) ----
    XDG_HOME="$ROOTFS/home/sunrise/.config"
    install -d -o "$SUNRISE_UID" -g "$SUNRISE_GID" -m 0755 \
        "$XDG_HOME/labwc" \
        "$XDG_HOME/xfce4/xfconf/xfce-perchannel-xml" \
        "$XDG_HOME/gtk-3.0"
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
    seed_user_file "$DESKTOP_SRC/labwc/menu.xml"     ".config/labwc/menu.xml"
    seed_user_file "$DESKTOP_SRC/labwc/environment"  ".config/labwc/environment"
    seed_user_file "$DESKTOP_SRC/labwc/autostart"    ".config/labwc/autostart" 0755
    seed_user_file "$DESKTOP_SRC/xfce4/xfce4-panel.xml" \
        ".config/xfce4/xfconf/xfce-perchannel-xml/xfce4-panel.xml"
    seed_user_file "$DESKTOP_SRC/xfce4/gtk-3.0-settings.ini" \
        ".config/gtk-3.0/settings.ini"

    # `install -d`/`install -D` only chown the *leaf* directory they create,
    # so intermediates created on the way (e.g. ~/.config/xfce4 and
    # ~/.config/xfce4/xfconf) stay root:root. xfce4-panel's xfconfd then
    # segfaults on first boot trying to write into root-owned dirs — fix the
    # whole user config tree (and ~/.local when present) recursively.
    chown -R "$SUNRISE_UID:$SUNRISE_GID" "$ROOTFS/home/sunrise/.config"
    if [ -d "$ROOTFS/home/sunrise/.local" ]; then
        chown -R "$SUNRISE_UID:$SUNRISE_GID" "$ROOTFS/home/sunrise/.local"
    fi

    # Refresh ld.so.cache after desktop package installation so /usr/local
    # Mesa 26.3.3 (EGL + GLX) stays indexed ahead of Debian backports libs.
    in_chroot /sbin/ldconfig

    # --- greetd owns VT1: enable it, stop getty@tty1 from fighting it ------
    log "Enabling greetd.service and masking getty@tty1.service ..."
    in_chroot systemctl enable greetd.service
    in_chroot systemctl disable getty@tty1.service 2>/dev/null || true
    rm -f "$ROOTFS/etc/systemd/system/getty.target.wants/getty@tty1.service"
    in_chroot systemctl mask getty@tty1.service 2>/dev/null \
        || ln -sfn /dev/null "$ROOTFS/etc/systemd/system/getty@tty1.service"
    [ "$(readlink -f "$ROOTFS/etc/systemd/system/getty@tty1.service" 2>/dev/null)" = /dev/null ] \
        || die "failed to mask getty@tty1.service (greetd owns VT1)"

    log "Desktop binaries present in the rootfs:"
    for bin in labwc wayvnc wayvncctl greetd tuigreet Xwayland \
               xfce4-panel xfce4-terminal thunar mousepad pavucontrol \
               nm-applet lxpolkit wlr-randr kanshi swaybg wlrctl grim slurp; do
        if in_chroot bash -c "command -v $bin >/dev/null 2>&1"; then
            printf '  present: %-16s %s\n' "$bin" "$(in_chroot bash -c "command -v $bin")"
        else
            printf '  MISSING: %-16s\n' "$bin"
        fi
    done
else
    log "DESKTOP=0: skipping the labwc/Xfce/wayvnc/greetd desktop stack."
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
for p in labwc wayvnc greetd tuigreet xwayland xfce4-panel \
         xfce4-whiskermenu-plugin xfce4-pulseaudio-plugin thunar \
         xfce4-terminal mousepad network-manager-applet lxpolkit \
         pipewire wireplumber; do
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
