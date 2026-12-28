#!/usr/bin/env bash
set -euo pipefail

check_overlay_matches "$REPO_ROOT/packages/hobot-bpu/overlay"

for lib in libdnn.so libhbrt_bayes_aarch64.so libcnn_intf.so.1 libhbmem.so.1 libalog.so.1; do
    [ -s "$MNT/usr/local/lib/$lib" ] || die "missing or empty BPU library: /usr/local/lib/$lib"
done
for bin in /usr/local/bin/hrt_model_exec /usr/local/bin/hrt_bin_dump /usr/local/bin/hrut_bpuprofile; do
    [ -x "$MNT$bin" ] || die "missing or non-executable binary: $bin"
done
[ -f "$MNT/usr/local/include/dnn/hb_dnn.h" ] || die "/usr/local/include/dnn/hb_dnn.h missing"
[ -n "$(find "$MNT/opt/hobot/model/x5/basic" -name '*.bin' -print -quit 2>/dev/null)" ] \
    || die "no BPU models under /opt/hobot/model/x5/basic"

LD_CACHE_STRINGS="$(strings "$MNT/etc/ld.so.cache")"
for lib in libdnn.so libhbrt_bayes_aarch64.so libcnn_intf.so.1 libhbmem.so.1 libalog.so.1; do
    grep -Fq "/usr/local/lib/$lib" <<<"$LD_CACHE_STRINGS" \
        || die "ld.so.cache does not include /usr/local/lib/$lib"
done

[ -x "$MNT/opt/python310/bin/python3.10" ] || die "/opt/python310/bin/python3.10 missing"
# venv/bin/python -> python3 -> /opt/python310/bin/python3 are symlinks whose absolute
# target only resolves inside the image, so check the links instead of the resolved path.
[ -L "$MNT/opt/hobot/bpu/venv/bin/python" ] || die "/opt/hobot/bpu/venv/bin/python symlink missing"
[ "$(readlink "$MNT/opt/hobot/bpu/venv/bin/python")" = "python3" ] \
    || die "/opt/hobot/bpu/venv/bin/python is not a 'python3' symlink"
[ -L "$MNT/opt/hobot/bpu/venv/bin/python3" ] || die "/opt/hobot/bpu/venv/bin/python3 symlink missing"
[ "$(readlink "$MNT/opt/hobot/bpu/venv/bin/python3")" = "/opt/python310/bin/python3" ] \
    || die "/opt/hobot/bpu/venv/bin/python3 does not point to /opt/python310/bin/python3"
grep -q '^version = 3\.10\.' "$MNT/opt/hobot/bpu/venv/pyvenv.cfg" \
    || die "/opt/hobot/bpu/venv/pyvenv.cfg is not a Python 3.10 venv"
VENV_SITE="$MNT/opt/hobot/bpu/venv/lib/python3.10/site-packages"
for pkg in hbm_runtime/HB_HBMRuntime.so numpy cv2 scipy; do
    [ -e "$VENV_SITE/$pkg" ] || die "missing in BPU venv site-packages: $pkg"
done

if [ -n "${KERNEL_OUT:-}" ] && [ -d "$KERNEL_OUT/modules/lib/modules" ]; then
    KVER="$(find "$KERNEL_OUT/modules/lib/modules" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort | head -n1)"
    [ -s "$MNT/lib/modules/$KVER/extra/bpu_hw_io_x5.ko" ] \
        || die "/lib/modules/$KVER/extra/bpu_hw_io_x5.ko missing (set VENDOR_MODULE_DIR and run 'make kernel')"
    cmp -s "$MNT/lib/modules/$KVER/extra/bpu_hw_io_x5.ko" "$KERNEL_OUT/modules/lib/modules/$KVER/extra/bpu_hw_io_x5.ko" \
        || die "bpu_hw_io_x5.ko differs from KERNEL_OUT"
    grep -q "^extra/bpu_hw_io_x5\.ko:" "$MNT/lib/modules/$KVER/modules.dep" \
        || die "modules.dep has no entry for extra/bpu_hw_io_x5.ko"
fi
grep -qx "bpu_hw_io_x5" "$MNT/etc/modules-load.d/rdk-x5.conf" \
    || die "bpu_hw_io_x5 is not listed in /etc/modules-load.d/rdk-x5.conf"
