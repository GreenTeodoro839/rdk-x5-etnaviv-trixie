#!/usr/bin/env bash
set -euo pipefail

BPU_ROOT="${HOBOT_BPU_ROOT:-$OUT_DIR/hobot-bpu-$HOBOT_DNN_VERSION}"
EXPECTED_BPU_HASH="$(REPO_ROOT="$REPO_ROOT" HOBOT_DNN_VERSION="$HOBOT_DNN_VERSION" "$REPO_ROOT/packages/hobot-bpu/build.sh" --print-hash)"
[ -f "$BPU_ROOT/.hobot-bpu-build.sha256" ] \
    || die "Hobot BPU runtime overlay at '$BPU_ROOT' is missing or stale relative to packages/hobot-bpu/; run 'make bpu'"
[ "$(cat "$BPU_ROOT/.hobot-bpu-build.sha256")" = "$EXPECTED_BPU_HASH" ] \
    || die "Hobot BPU runtime overlay at '$BPU_ROOT' is missing or stale relative to packages/hobot-bpu/; run 'make bpu'"
[ -f "$BPU_ROOT/usr/local/lib/libdnn.so" ] \
    || die "libdnn.so missing in $BPU_ROOT (run 'make bpu' first)"

for dir in usr etc opt; do
    [ -d "$BPU_ROOT/$dir" ] || continue
    rsync -a --no-owner --no-group --chown=root:root "$BPU_ROOT/$dir" "$ROOTFS/"
done

in_chroot /sbin/ldconfig
