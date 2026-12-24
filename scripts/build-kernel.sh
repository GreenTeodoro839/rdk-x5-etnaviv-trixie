#!/bin/bash
# build-kernel.sh — Reproducible kernel builder & exporter for D-Robotics RDK X5 (etnaviv-wayland)
#
# Always builds directly from KERNEL_SRC (GreenTeodoro839/x5-kernel), exports Image, DTBs,
# stripped modules (preserving/building extra/bpu_hw_io_x5.ko), runs depmod, and writes
# KERNEL_OUT/BUILD_MANIFEST.txt so deployed/packed artifacts always match exact git commits.
#
# Usage:
#   ./scripts/build-kernel.sh
#   RECONFIG=1 ./scripts/build-kernel.sh
#   REQUIRE_CLEAN=1 ./scripts/build-kernel.sh
set -euo pipefail

export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

SCRIPT_DIR="$(cd -- "$(dirname -- "$(readlink -f -- "$0")")" && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"

KERNEL_SRC="${KERNEL_SRC:-/mnt/rdk-build/src/x5-kernel}"
KERNEL_BUILD="${KERNEL_BUILD:-/mnt/rdk-build/out/kbuild}"
KERNEL_OUT="${KERNEL_OUT:-/mnt/rdk-build/out/kernel}"
HOBOT_DRIVERS_SRC="${HOBOT_DRIVERS_SRC:-/mnt/rdk-build/src/x5-hobot-drivers}"
CROSS_COMPILE="${CROSS_COMPILE:-aarch64-linux-gnu-}"
JOBS="${JOBS:-$(nproc)}"
RECONFIG="${RECONFIG:-0}"
REQUIRE_CLEAN="${REQUIRE_CLEAN:-0}"
BUILD_TARGETS="${BUILD_TARGETS:-Image dtbs modules}"

log() { printf '==> [%s] %s\n' "$(date '+%H:%M:%S')" "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

[ -d "$KERNEL_SRC/.git" ] || die "KERNEL_SRC is not a git repo: $KERNEL_SRC"
command -v "${CROSS_COMPILE}gcc" >/dev/null 2>&1 || die "Cross compiler not found: ${CROSS_COMPILE}gcc"

KERNEL_BRANCH="$(git -C "$KERNEL_SRC" rev-parse --abbrev-ref HEAD)"
KERNEL_SHA="$(git -C "$KERNEL_SRC" rev-parse HEAD)"
KERNEL_DIRTY=""
if ! git -C "$KERNEL_SRC" diff --quiet || ! git -C "$KERNEL_SRC" diff --cached --quiet; then
    KERNEL_DIRTY="-dirty"
fi

if [ "$REQUIRE_CLEAN" = "1" ] && [ -n "$KERNEL_DIRTY" ]; then
    die "KERNEL_SRC ($KERNEL_SRC) has uncommitted changes and REQUIRE_CLEAN=1; commit first."
fi

log "Kernel repo: $KERNEL_SRC (branch=$KERNEL_BRANCH commit=${KERNEL_SHA:0:12}${KERNEL_DIRTY})"
mkdir -p "$KERNEL_BUILD" "$KERNEL_OUT"

# 1. Configure kernel if .config is missing or RECONFIG=1
if [ ! -f "$KERNEL_BUILD/.config" ] || [ "$RECONFIG" = "1" ]; then
    log "Configuring kernel: hobot_x5_rdk_ubuntu_defconfig + rdk_x5_etnaviv.fragment ..."
    make -C "$KERNEL_SRC" O="$KERNEL_BUILD" ARCH=arm64 CROSS_COMPILE="$CROSS_COMPILE" \
        hobot_x5_rdk_ubuntu_defconfig
    "$KERNEL_SRC/scripts/kconfig/merge_config.sh" -m -O "$KERNEL_BUILD" \
        "$KERNEL_BUILD/.config" \
        "$KERNEL_SRC/arch/arm64/configs/rdk_x5_etnaviv.fragment"
    make -C "$KERNEL_SRC" O="$KERNEL_BUILD" ARCH=arm64 CROSS_COMPILE="$CROSS_COMPILE" \
        olddefconfig
fi

# 2. Build full targets (never single-module target so Module.symvers stays consistent)
log "Building targets: $BUILD_TARGETS (jobs=$JOBS) ..."
make -C "$KERNEL_SRC" O="$KERNEL_BUILD" ARCH=arm64 CROSS_COMPILE="$CROSS_COMPILE" \
    -j"$JOBS" $BUILD_TARGETS

KREL="$(cat "$KERNEL_BUILD/include/config/kernel.release")"
log "Kernel release: $KREL"

# 3. Export Image & DTBs
mkdir -p "$KERNEL_OUT/dtbs" "$KERNEL_OUT/modules"
if [ -f "$KERNEL_BUILD/arch/arm64/boot/Image" ]; then
    install -m 0644 "$KERNEL_BUILD/arch/arm64/boot/Image" "$KERNEL_OUT/Image"
fi
for dtb in "$KERNEL_BUILD"/arch/arm64/boot/dts/hobot/x5-*.dtb; do
    [ -f "$dtb" ] || continue
    install -m 0644 "$dtb" "$KERNEL_OUT/dtbs/$(basename "$dtb")"
done
[ -f "$KERNEL_OUT/dtbs/x5-rdk-v1p0.dtb" ] || die "x5-rdk-v1p0.dtb missing after build"

# 4. Export stripped modules (preserving extra/ or rebuilding bpu_hw_io_x5.ko)
MOD_DIR="$KERNEL_OUT/modules/lib/modules/$KREL"
TMP_EXTRA=""
if [ -d "$MOD_DIR/extra" ]; then
    TMP_EXTRA="$(mktemp -d)"
    trap 'rm -rf "$TMP_EXTRA"' EXIT
    cp -a "$MOD_DIR/extra" "$TMP_EXTRA/"
fi

rm -rf "$MOD_DIR/kernel"
log "Installing stripped modules -> $KERNEL_OUT/modules ..."
make -C "$KERNEL_SRC" O="$KERNEL_BUILD" ARCH=arm64 CROSS_COMPILE="$CROSS_COMPILE" \
    INSTALL_MOD_PATH="$KERNEL_OUT/modules" INSTALL_MOD_STRIP=1 modules_install >/dev/null

if [ -n "$TMP_EXTRA" ] && [ -d "$TMP_EXTRA/extra" ]; then
    mkdir -p "$MOD_DIR/extra"
    cp -a "$TMP_EXTRA/extra/." "$MOD_DIR/extra/"
    rm -rf "$TMP_EXTRA"
    trap - EXIT
elif [ -d "$HOBOT_DRIVERS_SRC/bpu-hw_io" ]; then
    log "Building out-of-tree bpu_hw_io_x5.ko from $HOBOT_DRIVERS_SRC/bpu-hw_io ..."
    make -C "$KERNEL_BUILD" M="$HOBOT_DRIVERS_SRC/bpu-hw_io" \
        ARCH=arm64 CROSS_COMPILE="$CROSS_COMPILE" \
        EXTRA_CFLAGS="-I$HOBOT_DRIVERS_SRC/bpu-hw_io -I$KERNEL_SRC/drivers/soc/hobot/bpu -I$KERNEL_SRC/drivers/iommu" \
        INSTALL_MOD_PATH="$KERNEL_OUT/modules" INSTALL_MOD_STRIP=1 \
        modules modules_install >/dev/null
fi

depmod -b "$KERNEL_OUT/modules" -a "$KREL"

# 5. Write reproducible build manifest
MANIFEST="$KERNEL_OUT/BUILD_MANIFEST.txt"
{
    echo "build_time_utc=$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
    echo "kernel_release=$KREL"
    echo "kernel_branch=$KERNEL_BRANCH"
    echo "kernel_commit=${KERNEL_SHA}${KERNEL_DIRTY}"
    if [ -d "$REPO_ROOT/.git" ]; then
        T_SHA="$(git -C "$REPO_ROOT" rev-parse HEAD 2>/dev/null || echo unknown)"
        T_DIRTY=""
        if ! git -C "$REPO_ROOT" diff --quiet 2>/dev/null || ! git -C "$REPO_ROOT" diff --cached --quiet 2>/dev/null; then
            T_DIRTY="-dirty"
        fi
        echo "toolkit_commit=${T_SHA}${T_DIRTY}"
    fi
    echo "sha256_Image=$(sha256sum "$KERNEL_OUT/Image" | awk '{print $1}')"
    echo "sha256_dtb_v1p0=$(sha256sum "$KERNEL_OUT/dtbs/x5-rdk-v1p0.dtb" | awk '{print $1}')"
    for mod in \
        "kernel/drivers/gpu/drm/etnaviv/etnaviv.ko" \
        "kernel/drivers/gpu/drm/verisilicon/vs_drm.ko" \
        "kernel/drivers/media/platform/chips-media/wave5/wave5.ko" \
        "extra/bpu_hw_io_x5.ko"; do
        if [ -f "$MOD_DIR/$mod" ]; then
            key="$(basename "$mod" .ko)"
            echo "sha256_${key}=$(sha256sum "$MOD_DIR/$mod" | awk '{print $1}')"
        fi
    done
} > "$MANIFEST"

log "Kernel export complete: $KERNEL_OUT"
cat "$MANIFEST"
