#!/usr/bin/env bash
# Read-only loop-mount verification of a packed RDK X5 SD card image.
set -euo pipefail

export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${REPO_ROOT:-$(cd "$SCRIPT_DIR/.." && pwd)}"
# shellcheck source=lib/common.sh
source "$REPO_ROOT/lib/common.sh"
load_versions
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

BOARD="${BOARD:-rdk-x5}"
PROFILE="${PROFILE:-desktop}"
BOARD_DIR="$REPO_ROOT/boards/$BOARD"
[ -f "$BOARD_DIR/board.mk" ] || die "board.mk not found: $BOARD_DIR/board.mk"

read_mk_var() {
    local file="$1" key="$2"
    sed -n "s/^${key}[[:space:]]*[?:]*=[[:space:]]*//p" "$file" | tail -n 1
}

BOARD_HOSTNAME="${BOARD_HOSTNAME:-$(read_mk_var "$BOARD_DIR/board.mk" BOARD_HOSTNAME)}"
BOARD_USER="${BOARD_USER:-$(read_mk_var "$BOARD_DIR/board.mk" BOARD_USER)}"
BOARD_TIMEZONE="${BOARD_TIMEZONE:-$(read_mk_var "$BOARD_DIR/board.mk" BOARD_TIMEZONE)}"
PRIMARY_DTB="${PRIMARY_DTB:-$(read_mk_var "$BOARD_DIR/board.mk" PRIMARY_DTB)}"
BOARD_HOSTNAME="${BOARD_HOSTNAME:-rdk-x5}"
BOARD_USER="${BOARD_USER:-sunrise}"
BOARD_TIMEZONE="${BOARD_TIMEZONE:-Asia/Shanghai}"
PRIMARY_DTB="${PRIMARY_DTB:-x5-rdk-v1p0.dtb}"

if [ -z "${STAGES:-}" ]; then
    profile_mk="$REPO_ROOT/configs/profiles/$PROFILE.mk"
    [ -f "$profile_mk" ] || die "profile config not found: $profile_mk"
    STAGES="$(read_mk_var "$profile_mk" STAGES)"
fi
[ -n "$STAGES" ] || die "expected STAGES is empty"

META_JSON="$MNT/etc/rdk-x5-rootfs.json"
[ -f "$META_JSON" ] || die "image metadata missing: $META_JSON"

assert_meta_field() {
    local key="$1" expected="$2" actual
    actual="$(json_get "$META_JSON" "$key")" \
        || die "cannot read '$key' from $META_JSON (missing key or invalid JSON)"
    [ "$actual" = "$expected" ] \
        || die "image metadata mismatch for '$key': expected '$expected', got '$actual'"
}

assert_meta_field board "$BOARD"
assert_meta_field profile "$PROFILE"
assert_meta_field stages "$STAGES"
assert_meta_field mesa_version "$MESA_VERSION"
assert_meta_field hobot_dnn_version "$HOBOT_DNN_VERSION"
assert_meta_field board_hostname "$BOARD_HOSTNAME"
assert_meta_field board_user "$BOARD_USER"
assert_meta_field board_timezone "$BOARD_TIMEZONE"
export MNT BOARD_HOSTNAME BOARD_TIMEZONE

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
                KERNEL_OUT DEBIAN_SUITE TARGET_ARCH MESA_VERSION HOBOT_DNN_VERSION \
                BOARD_HOSTNAME BOARD_USER BOARD_TIMEZONE PRIMARY_DTB
            set -euo pipefail
            # shellcheck disable=SC1090,SC1091
            source "$stage_dir/verify.sh"
        )
    fi
done

log "All image checks PASSED (board=$BOARD profile=$PROFILE): $IMG"
