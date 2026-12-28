#!/usr/bin/env bash
# Reproducible kernel builder & exporter for D-Robotics RDK X5 (etnaviv-wayland)
set -euo pipefail

export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${REPO_ROOT:-$(cd "$SCRIPT_DIR/.." && pwd)}"
# shellcheck source=lib/common.sh
source "$REPO_ROOT/lib/common.sh"

CACHE_DIR="${CACHE_DIR:-$REPO_ROOT/cache}"
WORK_DIR="${WORK_DIR:-$REPO_ROOT/work}"
OUT_DIR="${OUT_DIR:-$REPO_ROOT/out}"

KERNEL_SRC="${KERNEL_SRC:-$CACHE_DIR/sources/x5-kernel}"
KERNEL_BUILD="${KERNEL_BUILD:-$WORK_DIR/kernel}"
KERNEL_OUT="${KERNEL_OUT:-$OUT_DIR/kernel}"
HOBOT_DRIVERS_SRC="${HOBOT_DRIVERS_SRC:-$CACHE_DIR/sources/x5-hobot-drivers}"
VENDOR_MODULE_DIR="${VENDOR_MODULE_DIR:-}"
KERNEL_DEFCONFIG="${KERNEL_DEFCONFIG:-hobot_x5_rdk_ubuntu_defconfig}"
KERNEL_FRAGMENT="${KERNEL_FRAGMENT:-rdk_x5_etnaviv.fragment}"
PRIMARY_DTB="${PRIMARY_DTB:-x5-rdk-v1p0.dtb}"
CROSS_COMPILE="${CROSS_COMPILE:-aarch64-linux-gnu-}"
JOBS="${JOBS:-$(nproc)}"
RECONFIG="${RECONFIG:-0}"
REQUIRE_CLEAN="${REQUIRE_CLEAN:-0}"
BUILD_TARGETS="${BUILD_TARGETS:-Image dtbs modules}"

[ -d "$KERNEL_SRC/.git" ] || die "KERNEL_SRC is not a git repo: $KERNEL_SRC"
command -v "${CROSS_COMPILE}gcc" >/dev/null 2>&1 || die "Cross compiler not found: ${CROSS_COMPILE}gcc"

if [ -f "$KERNEL_FRAGMENT" ]; then
    FRAGMENT_PATH="$KERNEL_FRAGMENT"
elif [ -f "$KERNEL_SRC/arch/arm64/configs/$KERNEL_FRAGMENT" ]; then
    FRAGMENT_PATH="$KERNEL_SRC/arch/arm64/configs/$KERNEL_FRAGMENT"
else
    die "KERNEL_FRAGMENT not found: $KERNEL_FRAGMENT"
fi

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

if [ ! -f "$KERNEL_BUILD/.config" ] || [ "$RECONFIG" = "1" ]; then
    log "Configuring kernel: $KERNEL_DEFCONFIG + $KERNEL_FRAGMENT ..."
    make -C "$KERNEL_SRC" O="$KERNEL_BUILD" ARCH=arm64 CROSS_COMPILE="$CROSS_COMPILE" \
        "$KERNEL_DEFCONFIG"
    "$KERNEL_SRC/scripts/kconfig/merge_config.sh" -m -O "$KERNEL_BUILD" \
        "$KERNEL_BUILD/.config" "$FRAGMENT_PATH"
    make -C "$KERNEL_SRC" O="$KERNEL_BUILD" ARCH=arm64 CROSS_COMPILE="$CROSS_COMPILE" \
        olddefconfig
fi

log "Building targets: $BUILD_TARGETS (jobs=$JOBS) ..."
# shellcheck disable=SC2086
make -C "$KERNEL_SRC" O="$KERNEL_BUILD" ARCH=arm64 CROSS_COMPILE="$CROSS_COMPILE" \
    -j"$JOBS" $BUILD_TARGETS

KREL="$(cat "$KERNEL_BUILD/include/config/kernel.release")"
log "Kernel release: $KREL"

mkdir -p "$KERNEL_OUT/dtbs" "$KERNEL_OUT/modules"
if [ -f "$KERNEL_BUILD/arch/arm64/boot/Image" ]; then
    install -m 0644 "$KERNEL_BUILD/arch/arm64/boot/Image" "$KERNEL_OUT/Image"
fi
for dtb in "$KERNEL_BUILD"/arch/arm64/boot/dts/hobot/x5-*.dtb; do
    [ -f "$dtb" ] || continue
    install -m 0644 "$dtb" "$KERNEL_OUT/dtbs/$(basename "$dtb")"
done
[ -f "$KERNEL_OUT/dtbs/$PRIMARY_DTB" ] || die "$PRIMARY_DTB missing after build"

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

# Prebuilt vendor modules (e.g. the closed-source bpu_hw_io_x5.ko from the official
# image). They are only usable with the exact kernel just built, so check vermagic
# against an in-tree module instead of trusting the directory contents.
if [ -n "$VENDOR_MODULE_DIR" ] && [ -d "$VENDOR_MODULE_DIR" ]; then
    REFERENCE_KO="$(find "$MOD_DIR/kernel" -name '*.ko' -type f -print -quit)"
    [ -n "$REFERENCE_KO" ] || die "no in-tree module found to read vermagic from"
    EXPECTED_VERMAGIC="$(sed -n 's/^vermagic=//p' <<<"$(strings "$REFERENCE_KO")")"
    [ -n "$EXPECTED_VERMAGIC" ] || die "cannot read vermagic from $REFERENCE_KO"
    mkdir -p "$MOD_DIR/extra"
    for ko in "$VENDOR_MODULE_DIR"/*.ko; do
        [ -f "$ko" ] || die "no *.ko in VENDOR_MODULE_DIR: $VENDOR_MODULE_DIR"
        VERMAGIC="$(sed -n 's/^vermagic=//p' <<<"$(strings "$ko")")"
        [ "$VERMAGIC" = "$EXPECTED_VERMAGIC" ] \
            || die "vendor module $(basename "$ko") vermagic '$VERMAGIC' != kernel '$EXPECTED_VERMAGIC'"
        install -m 0644 "$ko" "$MOD_DIR/extra/"
        log "Installed vendor module: extra/$(basename "$ko")"
    done
fi

depmod -b "$KERNEL_OUT/modules" -a "$KREL"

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
    echo "sha256_dtb_primary=$(sha256sum "$KERNEL_OUT/dtbs/$PRIMARY_DTB" | awk '{print $1}')"
    for mod in \
        "kernel/drivers/gpu/drm/etnaviv/etnaviv.ko" \
        "kernel/drivers/gpu/drm/verisilicon/vs_drm.ko" \
        "extra/bpu_hw_io_x5.ko"; do
        if [ -f "$MOD_DIR/$mod" ]; then
            key="$(basename "$mod" .ko)"
            echo "sha256_${key}=$(sha256sum "$MOD_DIR/$mod" | awk '{print $1}')"
        fi
    done
} > "$MANIFEST"

log "Kernel export complete: $KERNEL_OUT"
cat "$MANIFEST"
