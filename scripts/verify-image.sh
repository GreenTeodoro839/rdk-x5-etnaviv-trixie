#!/usr/bin/env bash
# Read-only loop-mount verification of a packed RDK X5 SD card image.
set -euo pipefail

export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${REPO_ROOT:-$(cd "$SCRIPT_DIR/.." && pwd)}"
# shellcheck source=lib/common.sh
source "$REPO_ROOT/lib/common.sh"
# shellcheck source=lib/verify.sh
source "$REPO_ROOT/lib/verify.sh"

require_root
require_cmd losetup mount python3 strings

OUT_DIR="${OUT_DIR:-$REPO_ROOT/out}"
IMG="${1:-${IMG:-}}"
KERNEL_OUT="${2:-${KERNEL_OUT:-$OUT_DIR/kernel}}"
[ -n "$IMG" ] || die "image not specified (pass IMG path as \$1 or env)"
[ -f "$IMG" ] || die "image not found: $IMG"

LOOP=""
MNT=""
cleanup() {
    local rc=$?
    set +e
    if [ -n "$MNT" ]; then
        if mountpoint -q "$MNT" 2>/dev/null; then
            umount "$MNT" 2>/dev/null || umount -l "$MNT" 2>/dev/null
        fi
        rmdir "$MNT" 2>/dev/null
        MNT=""
    fi
    if [ -n "$LOOP" ]; then
        losetup -d "$LOOP" 2>/dev/null
        LOOP=""
    fi
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

LOOP="$(losetup -r --find --show --partscan "$IMG")"
for _ in $(seq 1 30); do
    [ -b "${LOOP}p2" ] && break
    sleep 0.2
done
[ -b "${LOOP}p2" ] || die "loop partition ${LOOP}p2 not found"

MNT="$(mktemp -d)"
mount -o ro "${LOOP}p2" "$MNT"

STAGES_OVERRIDE="${STAGES:-}"
BOARD="${BOARD:-}"
PROFILE="${PROFILE:-}"
MESA_VERSION="${MESA_VERSION:-}"
if [ -f "$MNT/etc/rdk-x5-rootfs.env" ]; then
    # shellcheck disable=SC1091
    source "$MNT/etc/rdk-x5-rootfs.env"
fi
STAGES="${STAGES_OVERRIDE:-${STAGES:-}}"
[ -n "$STAGES" ] || die "STAGES is empty (no /etc/rdk-x5-rootfs.env in image and STAGES not set)"

BOARD="${BOARD:-rdk-x5}"
BOARD_DIR="$REPO_ROOT/boards/$BOARD"
MESA_VERSION="${MESA_VERSION:-26.3.3}"
BOARD_USER="${BOARD_USER:-sunrise}"
PRIMARY_DTB="${PRIMARY_DTB:-x5-rdk-v1p0.dtb}"
WAVE5_FW="${WAVE5_FW:-}"
export MNT

if [ -f "$MNT/etc/rdk-x5-build-manifest.txt" ]; then
    log "Image build manifest:"
    sed 's/^/  /' "$MNT/etc/rdk-x5-build-manifest.txt"
fi

read -r -a stage_list <<< "$STAGES"
for stage in "${stage_list[@]}"; do
    stage_dir="$REPO_ROOT/stages/$stage"
    if [ -f "$stage_dir/verify.sh" ]; then
        log "Verifying stage: $stage ..."
        (
            export STAGE_DIR="$stage_dir" MNT REPO_ROOT BOARD BOARD_DIR PROFILE \
                KERNEL_OUT MESA_VERSION WAVE5_FW BOARD_USER PRIMARY_DTB
            set -euo pipefail
            # shellcheck disable=SC1090,SC1091
            source "$stage_dir/verify.sh"
        )
    fi
done

log "All image checks PASSED (board=$BOARD profile=$PROFILE): $IMG"
