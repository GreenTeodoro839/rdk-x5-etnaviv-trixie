#!/usr/bin/env bash
set -euo pipefail

BPU_ROOT="${HOBOT_BPU_ROOT:-$OUT_DIR/hobot-bpu-$HOBOT_DNN_VERSION}"
EXPECTED_BPU_HASH="$("$REPO_ROOT/packages/hobot-bpu/build.sh" --print-hash)"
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

# Standalone CPython 3.10: the official hbm_runtime extension needs the 3.10 ABI.
PYTHON310_ROOT="${PYTHON310_ROOT:-$OUT_DIR/python-$PYTHON310_VERSION-$PYTHON310_RELEASE}"
EXPECTED_PYTHON_HASH="$("$REPO_ROOT/packages/python310/build.sh" --print-hash)"
[ -f "$PYTHON310_ROOT/.python310-build.sha256" ] \
    || die "CPython $PYTHON310_VERSION overlay at '$PYTHON310_ROOT' is missing or stale relative to packages/python310/; run 'make python310'"
[ "$(cat "$PYTHON310_ROOT/.python310-build.sha256")" = "$EXPECTED_PYTHON_HASH" ] \
    || die "CPython $PYTHON310_VERSION overlay at '$PYTHON310_ROOT' is missing or stale relative to packages/python310/; run 'make python310'"
[ -x "$PYTHON310_ROOT/opt/python310/bin/python3.10" ] \
    || die "$PYTHON310_ROOT/opt/python310/bin/python3.10 missing (run 'make python310' first)"
rsync -a --no-owner --no-group --chown=root:root "$PYTHON310_ROOT/opt" "$ROOTFS/"

in_chroot /sbin/ldconfig
in_chroot env PIP_INDEX_URL="${PYPI_INDEX_URL:-https://pypi.org/simple}" \
    bash /usr/local/share/hobot-bpu/venv-setup.sh
