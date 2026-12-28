#!/usr/bin/env bash
set -euo pipefail

export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${REPO_ROOT:-$(cd "$SCRIPT_DIR/.." && pwd)}"
# shellcheck source=lib/common.sh
source "$REPO_ROOT/lib/common.sh"
load_versions

BOARD="${BOARD:-rdk-x5}"
BOARD_DIR="${BOARD_DIR:-$REPO_ROOT/boards/$BOARD}"
PROFILE="${PROFILE:-desktop}"
WORK_DIR="${WORK_DIR:-$REPO_ROOT/work}"
CACHE_DIR="${CACHE_DIR:-$REPO_ROOT/cache}"
OUT_DIR="${OUT_DIR:-$REPO_ROOT/out}"
KERNEL_SRC="${KERNEL_SRC:-$CACHE_DIR/sources/x5-kernel}"
HOBOT_DRIVERS_SRC="${HOBOT_DRIVERS_SRC:-$CACHE_DIR/sources/x5-hobot-drivers}"
KERNEL_BUILD="${KERNEL_BUILD:-$WORK_DIR/kernel}"
KERNEL_OUT="${KERNEL_OUT:-$OUT_DIR/kernel}"
MESA_ROOT="${MESA_ROOT:-$OUT_DIR/mesa-$MESA_VERSION}"
HOBOT_BPU_ROOT="${HOBOT_BPU_ROOT:-$OUT_DIR/hobot-bpu-$HOBOT_DNN_VERSION}"
PYTHON310_ROOT="${PYTHON310_ROOT:-$OUT_DIR/python-$PYTHON310_VERSION-$PYTHON310_RELEASE}"
PYPI_INDEX_URL="${PYPI_INDEX_URL:-https://pypi.org/simple}"
VENDOR_FW_DIR="${VENDOR_FW_DIR:-}"
VENDOR_RDK_IMAGE="${VENDOR_RDK_IMAGE:-}"
VENDOR_MODULE_DIR="${VENDOR_MODULE_DIR:-}"

if [ -z "${STAGES:-}" ] && [ -f "$REPO_ROOT/configs/profiles/$PROFILE.mk" ]; then
    STAGES="$(sed -n 's/^STAGES[[:space:]]*:=[[:space:]]*//p' "$REPO_ROOT/configs/profiles/$PROFILE.mk")"
fi
STAGES="${STAGES:-}"

echo "=== Host tool check ==="
REQUIRED_TOOLS=(debootstrap mkimage aarch64-linux-gnu-gcc zstd parted mkfs.vfat mkfs.ext4 \
    losetup rsync docker dpkg-deb python3 depmod qemu-aarch64-static curl)
missing=0
for t in "${REQUIRED_TOOLS[@]}"; do
    if command -v "$t" >/dev/null 2>&1; then
        printf '  [OK]      %s\n' "$t"
    else
        printf '  [MISSING] %s\n' "$t"
        missing=$((missing + 1))
    fi
done
for t in shellcheck sshpass; do
    if command -v "$t" >/dev/null 2>&1; then
        printf '  [OK]      %s (optional)\n' "$t"
    else
        printf '  [MISSING] %s (optional)\n' "$t"
    fi
done

echo
echo "=== Active configuration ==="
printf '  BOARD              = %s\n' "$BOARD"
printf '  PROFILE            = %s\n' "$PROFILE"
printf '  STAGES             = %s\n' "$STAGES"
printf '  DEBIAN_SUITE       = %s (%s)\n' "$DEBIAN_SUITE" "$TARGET_ARCH"
printf '  WORK_DIR           = %s\n' "$WORK_DIR"
printf '  CACHE_DIR          = %s\n' "$CACHE_DIR"
printf '  OUT_DIR            = %s\n' "$OUT_DIR"
printf '  BOARD_DIR          = %s (%s)\n' "$BOARD_DIR" "$([ -d "$BOARD_DIR" ] && echo present || echo missing)"

if [ -d "$KERNEL_SRC/.git" ]; then
    kbranch="$(git -C "$KERNEL_SRC" rev-parse --abbrev-ref HEAD 2>/dev/null || echo unknown)"
    ksha="$(git -C "$KERNEL_SRC" rev-parse --short HEAD 2>/dev/null || echo unknown)"
    printf '  KERNEL_SRC         = %s (branch=%s sha=%s)\n' "$KERNEL_SRC" "$kbranch" "$ksha"
else
    printf '  KERNEL_SRC         = %s (not a git checkout yet)\n' "$KERNEL_SRC"
fi
printf '  HOBOT_DRIVERS_SRC  = %s (%s)\n' "$HOBOT_DRIVERS_SRC" "$([ -d "$HOBOT_DRIVERS_SRC" ] && echo present || echo missing)"
printf '  KERNEL_BUILD       = %s\n' "$KERNEL_BUILD"
printf '  KERNEL_OUT         = %s (Image: %s, BUILD_MANIFEST.txt: %s)\n' "$KERNEL_OUT" \
    "$([ -f "$KERNEL_OUT/Image" ] && echo present || echo missing)" \
    "$([ -f "$KERNEL_OUT/BUILD_MANIFEST.txt" ] && echo present || echo missing)"
printf '  MESA_ROOT          = %s (libgallium-%s.so: %s)\n' "$MESA_ROOT" "$MESA_VERSION" \
    "$([ -f "$MESA_ROOT/usr/local/lib/aarch64-linux-gnu/libgallium-$MESA_VERSION.so" ] && echo present || echo missing)"
printf '  VENDOR_FW_DIR      = %s\n' "${VENDOR_FW_DIR:-(unset)}"
printf '  VENDOR_RDK_IMAGE   = %s\n' "${VENDOR_RDK_IMAGE:-(unset)}"
printf '  VENDOR_MODULE_DIR  = %s\n' "${VENDOR_MODULE_DIR:-(unset)}"
printf '  HOBOT_BPU_ROOT     = %s (libdnn.so: %s)\n' "$HOBOT_BPU_ROOT" \
    "$([ -f "$HOBOT_BPU_ROOT/usr/local/lib/libdnn.so" ] && echo present || echo missing)"
printf '  PYTHON310_ROOT     = %s (python3.10: %s)\n' "$PYTHON310_ROOT" \
    "$([ -x "$PYTHON310_ROOT/opt/python310/bin/python3.10" ] && echo present || echo missing)"
printf '  PYPI_INDEX_URL     = %s\n' "$PYPI_INDEX_URL"

if [ "$missing" -gt 0 ]; then
    die "$missing required host tool(s) missing"
fi
log "Doctor check passed."
