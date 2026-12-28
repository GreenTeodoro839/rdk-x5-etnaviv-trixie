#!/usr/bin/env bash
# Generic profile-driven rootfs stage runner.
set -euo pipefail

export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${REPO_ROOT:-$(cd "$SCRIPT_DIR/.." && pwd)}"
# shellcheck source=lib/common.sh
source "$REPO_ROOT/lib/common.sh"
load_versions
# shellcheck source=lib/chroot.sh
source "$REPO_ROOT/lib/chroot.sh"
# shellcheck source=lib/overlay.sh
source "$REPO_ROOT/lib/overlay.sh"

require_root

BOARD="${BOARD:-rdk-x5}"
BOARD_DIR="${BOARD_DIR:-$REPO_ROOT/boards/$BOARD}"
BOARD_HOSTNAME="${BOARD_HOSTNAME:-rdk-x5}"
PROFILE="${PROFILE:-desktop}"
WORK_DIR="${WORK_DIR:-$REPO_ROOT/work}"
CACHE_DIR="${CACHE_DIR:-$REPO_ROOT/cache}"
OUT_DIR="${OUT_DIR:-$REPO_ROOT/out}"
ROOTFS="${ROOTFS:-$WORK_DIR/$PROFILE/rootfs}"
APT_CACHE_DIR="${APT_CACHE_DIR:-$CACHE_DIR/apt}"
MIRROR="${MIRROR:-https://deb.debian.org/debian}"
SEC_MIRROR="${SEC_MIRROR:-https://deb.debian.org/debian-security}"
MESA_ROOT="${MESA_ROOT:-$OUT_DIR/mesa-$MESA_VERSION}"
MESA_TARBALL_URL="${MESA_TARBALL_URL:-https://archive.mesa3d.org/mesa-${MESA_VERSION}.tar.xz}"
HOBOT_BPU_ROOT="${HOBOT_BPU_ROOT:-$OUT_DIR/hobot-bpu-$HOBOT_DNN_VERSION}"
PYTHON310_ROOT="${PYTHON310_ROOT:-$OUT_DIR/python-$PYTHON310_VERSION-$PYTHON310_RELEASE}"
PYPI_INDEX_URL="${PYPI_INDEX_URL:-https://pypi.org/simple}"
BOARD_USER="${BOARD_USER:-sunrise}"
BOARD_TIMEZONE="${BOARD_TIMEZONE:-Asia/Shanghai}"
BOARD_PASSWORD_FILE="${BOARD_PASSWORD_FILE:-}"
REFRESH_BOOTSTRAP="${REFRESH_BOOTSTRAP:-0}"
CROSS_CC="${CROSS_CC:-aarch64-linux-gnu-gcc}"
VENDOR_FW_DIR="${VENDOR_FW_DIR:-}"
STAGES="${STAGES:-}"

if [ -n "$BOARD_PASSWORD_FILE" ]; then
    [ -r "$BOARD_PASSWORD_FILE" ] || die "BOARD_PASSWORD_FILE is not readable: $BOARD_PASSWORD_FILE"
fi

[ -n "$STAGES" ] || die "STAGES is empty (include a profile from configs/profiles/*.mk)"
[ -d "$BOARD_DIR" ] || die "BOARD_DIR not found: $BOARD_DIR"
validate_rootfs_path "$ROOTFS"
require_cmd rsync chroot mount umount debootstrap tar zstd mkimage

export REPO_ROOT BOARD BOARD_DIR BOARD_HOSTNAME PROFILE DEBIAN_SUITE TARGET_ARCH \
    WORK_DIR CACHE_DIR OUT_DIR ROOTFS APT_CACHE_DIR MIRROR SEC_MIRROR \
    MESA_VERSION WAYLAND_PROTOCOLS_VERSION MESA_TARBALL_URL MESA_ROOT \
    HOBOT_DNN_VERSION HOBOT_BPU_ROOT PYTHON310_ROOT PYPI_INDEX_URL \
    BOARD_USER BOARD_TIMEZONE BOARD_PASSWORD_FILE REFRESH_BOOTSTRAP CROSS_CC \
    VENDOR_FW_DIR STAGES

trap cleanup_mounts EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

read -r -a stage_list <<< "$STAGES"
for stage in "${stage_list[@]}"; do
    [ -d "$REPO_ROOT/stages/$stage" ] \
        || die "stage directory not found: $REPO_ROOT/stages/$stage"
done

run_stage_script() {
    local script="$1" stage_dir="$2"
    ( export STAGE_DIR="$stage_dir"; set -euo pipefail; # shellcheck disable=SC1090
      source "$script" )
}

MOUNTS_READY=0
for stage in "${stage_list[@]}"; do
    stage_dir="$REPO_ROOT/stages/$stage"
    log "=== Stage: $stage ==="
    if [ -f "$stage_dir/run.sh" ]; then
        run_stage_script "$stage_dir/run.sh" "$stage_dir"
        if [ "$stage" = "00-bootstrap" ]; then
            setup_mounts
            MOUNTS_READY=1
        fi
    else
        if [ "$MOUNTS_READY" -ne 1 ]; then
            setup_mounts
            MOUNTS_READY=1
        fi
        if [ -f "$stage_dir/pre-install.sh" ]; then
            run_stage_script "$stage_dir/pre-install.sh" "$stage_dir"
        fi
        if [ -f "$stage_dir/packages.list" ]; then
            mapfile -t pkgs < <(read_pkg_list "$stage_dir/packages.list")
            if [ "${#pkgs[@]}" -gt 0 ]; then
                apt_install "${pkgs[@]}"
            fi
        fi
        if [ -d "$stage_dir/overlay" ]; then
            apply_overlay "$stage_dir/overlay"
        fi
        if [ -f "$stage_dir/post-install.sh" ]; then
            run_stage_script "$stage_dir/post-install.sh" "$stage_dir"
        fi
        if [ -f "$stage_dir/services.list" ]; then
            apply_services "$stage_dir/services.list"
        fi
    fi
done

cleanup_mounts
trap - EXIT INT TERM
assert_no_mounts

rm -rf "$ROOTFS/var/cache/apt/archives/"*.deb "$ROOTFS/var/cache/apt/archives/partial"
log "Rootfs size: $(du -sh "$ROOTFS" | cut -f1)"
log "Rootfs build complete: $ROOTFS (profile=$PROFILE)"
