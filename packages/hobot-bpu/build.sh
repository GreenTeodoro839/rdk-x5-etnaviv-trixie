#!/bin/bash
# Extract the closed-source BPU runtime closure from an official RDK X5 Ubuntu image
# into an overlay tree (usr/, etc/, opt/) that stages/25-bpu installs into the rootfs.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${REPO_ROOT:-$(cd "$SCRIPT_DIR/../.." && pwd)}"
# shellcheck source=lib/common.sh
source "$REPO_ROOT/lib/common.sh"
load_versions
VENDOR_RDK_IMAGE="${VENDOR_RDK_IMAGE:-}"

compute_input_hash() {
    (
        cd "$SCRIPT_DIR"
        {
            printf 'HOBOT_DNN_VERSION=%s\n' "$HOBOT_DNN_VERSION"
            while IFS= read -r rel; do
                sha256sum "$rel"
            done < <({
                printf '%s\n' build.sh
                find overlay -type f
            } | LC_ALL=C sort)
        } | sha256sum | awk '{print $1}'
    )
}

if [ "${1:-}" = "--print-hash" ]; then
    compute_input_hash
    exit 0
fi

INPUT_HASH="$(compute_input_hash)"
OUT_ROOT="${1:-${HOBOT_BPU_ROOT:-$REPO_ROOT/out/hobot-bpu-$HOBOT_DNN_VERSION}}"
STAMP_FILE=".hobot-bpu-build.sha256"
LIB_DIR="usr/local/lib"
MODEL_DIR="opt/hobot/model/x5/basic"

if [ -z "$OUT_ROOT" ] || [ "$OUT_ROOT" = "/" ]; then
    die "unsafe OUT_ROOT '$OUT_ROOT'"
fi
if [ "${FORCE_REBUILD:-0}" != "1" ] \
    && [ -f "$OUT_ROOT/$STAMP_FILE" ] \
    && [ "$(cat "$OUT_ROOT/$STAMP_FILE")" = "$INPUT_HASH" ] \
    && [ -f "$OUT_ROOT/$LIB_DIR/libdnn.so" ] \
    && [ -d "$OUT_ROOT/$MODEL_DIR" ]; then
    log "Hobot BPU runtime ${HOBOT_DNN_VERSION} overlay is up to date (hash=${INPUT_HASH:0:12}); skipping extraction."
    exit 0
fi

[ -n "$VENDOR_RDK_IMAGE" ] || die "VENDOR_RDK_IMAGE is unset (path to the official RDK X5 Ubuntu .img; set it in local.mk)"
[ -f "$VENDOR_RDK_IMAGE" ] || die "official image not found: $VENDOR_RDK_IMAGE"
require_root
require_cmd losetup mount strings

LOOP=""
MNT=""
cleanup() {
    local rc=$?
    set +e
    if [ -n "$MNT" ]; then
        umount "$MNT" 2>/dev/null || umount -l "$MNT" 2>/dev/null
        rmdir "$MNT" 2>/dev/null
    fi
    if [ -n "$LOOP" ]; then
        losetup -d "$LOOP" 2>/dev/null
    fi
    exit "$rc"
}
trap cleanup EXIT

log "Mounting official image read-only: $VENDOR_RDK_IMAGE"
LOOP="$(losetup -rPf --show "$VENDOR_RDK_IMAGE")"
for _ in $(seq 1 30); do
    [ -b "${LOOP}p2" ] && break
    sleep 0.2
done
[ -b "${LOOP}p2" ] || die "rootfs partition ${LOOP}p2 not found in $VENDOR_RDK_IMAGE"
MNT="$(mktemp -d)"
mount -o ro "${LOOP}p2" "$MNT"

STATUS="$MNT/var/lib/dpkg/status"
[ -f "$STATUS" ] || die "dpkg status not found in image (not an RDK rootfs?)"
# Upstream package versions carry a build datestamp suffix (3.0.4-20260409110123); compare the upstream part.
IMAGE_DNN_VERSION="$(awk -v RS='' 'index($0, "Package: hobot-dnn\n") == 1' "$STATUS" | sed -n 's/^Version: //p' | head -n1 | sed -E 's/-[0-9]{14}$//')"
[ "$IMAGE_DNN_VERSION" = "$HOBOT_DNN_VERSION" ] \
    || die "image ships hobot-dnn ${IMAGE_DNN_VERSION:-unknown}, expected $HOBOT_DNN_VERSION (adjust HOBOT_DNN_VERSION in configs/versions.env)"

copy_file() {
    local src="$MNT/$1" dst="$OUT_ROOT/$2"
    [ -e "$src" ] || die "missing in official image: /$1"
    install -D -m "${3:-0644}" "$src" "$dst"
}
copy_symlink() {
    local src="$MNT/$1" dst="$OUT_ROOT/$2"
    [ -L "$src" ] || die "expected symlink in official image: /$1"
    ln -sfn "$(readlink "$src")" "$dst"
}

rm -rf "${OUT_ROOT:?}/usr" "${OUT_ROOT:?}/etc" "${OUT_ROOT:?}/opt" "${OUT_ROOT:?}/$STAMP_FILE"

# libdnn -> libhbrt / libcnn_intf / libhbmem / libalog is the whole DT_NEEDED closure.
copy_file usr/lib/libdnn.so "$LIB_DIR/libdnn.so" 0755
copy_file usr/lib/libhbrt_bayes_aarch64.so "$LIB_DIR/libhbrt_bayes_aarch64.so" 0755
copy_file usr/hobot/lib/libalog.so.1.0.1 "$LIB_DIR/libalog.so.1.0.1" 0755
copy_symlink usr/hobot/lib/libalog.so.1 "$LIB_DIR/libalog.so.1"
copy_symlink usr/hobot/lib/libalog.so "$LIB_DIR/libalog.so"
copy_file usr/hobot/lib/libcnn_intf.so.1.3.6 "$LIB_DIR/libcnn_intf.so.1.3.6" 0755
copy_symlink usr/hobot/lib/libcnn_intf.so.1 "$LIB_DIR/libcnn_intf.so.1"
copy_symlink usr/hobot/lib/libcnn_intf.so "$LIB_DIR/libcnn_intf.so"
copy_file usr/hobot/lib/libhbmem.so.1.0.0 "$LIB_DIR/libhbmem.so.1.0.0" 0755
copy_symlink usr/hobot/lib/libhbmem.so.1 "$LIB_DIR/libhbmem.so.1"
copy_symlink usr/hobot/lib/libhbmem.so "$LIB_DIR/libhbmem.so"

copy_file usr/sbin/hrt_model_exec usr/local/bin/hrt_model_exec 0755
copy_file usr/sbin/hrt_bin_dump usr/local/bin/hrt_bin_dump 0755
copy_file usr/bin/hrut_bpuprofile usr/local/bin/hrut_bpuprofile 0755
install -d -m 0755 "$OUT_ROOT/usr/local/include"
cp -a "$MNT/usr/include/dnn" "$OUT_ROOT/usr/local/include/dnn"
chown -R root:root "$OUT_ROOT/usr/local/include/dnn"

# hbm_runtime is the official Python binding for libdnn (CPython 3.10 ABI); the
# stage installs it into a venv from this wheel together with requirements.txt.
install -d -m 0755 "$OUT_ROOT/usr/local/share/hobot-bpu/wheels"
copy_file usr/lib/hobot_spdev/hbm_runtime-3.0.9-py3-none-any.whl \
    usr/local/share/hobot-bpu/wheels/hbm_runtime-3.0.9-py3-none-any.whl

install -d -m 0755 "$OUT_ROOT/$MODEL_DIR"
for model in "$MNT/$MODEL_DIR"/*.bin; do
    [ -f "$model" ] || die "no models under /$MODEL_DIR in image"
    install -m 0644 "$model" "$OUT_ROOT/$MODEL_DIR/"
done

rsync -a --no-owner --no-group --chown=root:root "$SCRIPT_DIR/overlay/" "$OUT_ROOT/"

for f in "$LIB_DIR/libalog.so.1" "$LIB_DIR/libcnn_intf.so.1" "$LIB_DIR/libhbmem.so.1"; do
    [ -f "$OUT_ROOT/$f" ] || die "soname symlink $f does not resolve after extraction"
done

{
    printf 'source_image=%s\n' "$VENDOR_RDK_IMAGE"
    printf 'source_image_bytes=%s\n' "$(stat -c %s "$VENDOR_RDK_IMAGE")"
    printf 'hobot_dnn_version=%s\n' "$HOBOT_DNN_VERSION"
    for pkg in hobot-dnn hobot-multimedia hobot-sp-samples hobot-models-basic; do
        printf '%s=%s\n' "$pkg" "$(awk -v RS='' -v p="Package: $pkg\n" 'index($0, p) == 1' "$STATUS" | sed -n 's/^Version: //p' | head -n1)"
    done
} > "$OUT_ROOT/SOURCES.txt"

umount "$MNT"; rmdir "$MNT"; MNT=""
losetup -d "$LOOP"; LOOP=""

(
    cd "$OUT_ROOT"
    find usr etc opt \( -type f -o -type l \) | LC_ALL=C sort | while IFS= read -r f; do
        if [ -L "$f" ]; then printf '%s -> %s\n' "$f" "$(readlink "$f")"
        else sha256sum "$f"; fi
    done
) > "$OUT_ROOT/manifest.sha256"

printf '%s\n' "$INPUT_HASH" > "$OUT_ROOT/$STAMP_FILE.tmp"
mv "$OUT_ROOT/$STAMP_FILE.tmp" "$OUT_ROOT/$STAMP_FILE"
log "Hobot BPU runtime ${HOBOT_DNN_VERSION} overlay ready: $OUT_ROOT ($(wc -l < "$OUT_ROOT/manifest.sha256") files)"
