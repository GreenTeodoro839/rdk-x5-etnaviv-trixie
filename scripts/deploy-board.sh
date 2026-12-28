#!/usr/bin/env bash
# Deploy build artifacts from KERNEL_OUT / MESA_ROOT / repo to a live RDK X5.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${REPO_ROOT:-$(cd "$SCRIPT_DIR/.." && pwd)}"
# shellcheck source=lib/common.sh
source "$REPO_ROOT/lib/common.sh"
load_versions

KERNEL_OUT="${KERNEL_OUT:-$REPO_ROOT/out/kernel}"
MESA_ROOT="${MESA_ROOT:-$REPO_ROOT/out/mesa-$MESA_VERSION}"
HOBOT_BPU_ROOT="${HOBOT_BPU_ROOT:-$REPO_ROOT/out/hobot-bpu-$HOBOT_DNN_VERSION}"
PYTHON310_ROOT="${PYTHON310_ROOT:-$REPO_ROOT/out/python-$PYTHON310_VERSION-$PYTHON310_RELEASE}"
PYPI_INDEX_URL="${PYPI_INDEX_URL:-https://pypi.org/simple}"
SSH_OPTS=(-o StrictHostKeyChecking=no)

MODE=""
MODULE_REL=""
TARGET_HOST=""

while [ $# -gt 0 ]; do
    case "$1" in
        --kernel) MODE="kernel"; shift ;;
        --mesa)   MODE="mesa"; shift ;;
        --bpu)    MODE="bpu"; shift ;;
        --tools)  MODE="tools"; shift ;;
        --module) MODE="module"; MODULE_REL="${2:-}"; shift 2 ;;
        -h|--help)
            echo "Usage: $0 (--kernel|--mesa|--bpu|--tools|--module <relpath>) <user@host>"
            exit 0
            ;;
        *)
            if [ -z "$TARGET_HOST" ]; then TARGET_HOST="$1"; shift; else die "unexpected arg: $1"; fi
            ;;
    esac
done

[ -n "$MODE" ] || die "specify --kernel, --mesa, --bpu, --tools, or --module <relpath>"
[ -n "$TARGET_HOST" ] || die "specify target <user@host>"

run_ssh() {
    # shellcheck disable=SC2029
    if [ -n "${BOARD_PASS:-}" ] && command -v sshpass >/dev/null 2>&1; then
        sshpass -p "$BOARD_PASS" ssh "${SSH_OPTS[@]}" "$TARGET_HOST" "$@"
    else
        ssh "${SSH_OPTS[@]}" "$TARGET_HOST" "$@"
    fi
}

run_scp() {
    if [ -n "${BOARD_PASS:-}" ] && command -v sshpass >/dev/null 2>&1; then
        sshpass -p "$BOARD_PASS" scp "${SSH_OPTS[@]}" "$@"
    else
        scp "${SSH_OPTS[@]}" "$@"
    fi
}

KVER="$(find "$KERNEL_OUT/modules/lib/modules" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' 2>/dev/null | sort || true)"
KVER="${KVER%%$'\n'*}"

case "$MODE" in
    module)
        [ -n "$MODULE_REL" ] || die "--module requires relative path under /lib/modules/$KVER/"
        SRC="$KERNEL_OUT/modules/lib/modules/$KVER/$MODULE_REL"
        [ -f "$SRC" ] || die "built module not found: $SRC (run 'make kernel' first)"
        SHA="$(sha256sum "$SRC" | awk '{print $1}')"
        log "Deploying $MODULE_REL ($SHA) -> $TARGET_HOST"
        run_scp "$SRC" "${TARGET_HOST}:/tmp/$(basename "$SRC")"
        run_ssh "set -euo pipefail
            DST='/lib/modules/$KVER/$MODULE_REL'
            [ -f \"\${DST}.orig\" ] || sudo cp \"\$DST\" \"\${DST}.orig\"
            sudo install -o root -g root -m 0644 '/tmp/$(basename "$SRC")' \"\$DST\"
            rm -f '/tmp/$(basename "$SRC")'
            sudo depmod -a '$KVER'
            sync
            sha256sum \"\$DST\"
        "
        ;;
    kernel)
        [ -f "$KERNEL_OUT/Image" ] || die "missing $KERNEL_OUT/Image (run 'make kernel' first)"
        [ -f "$KERNEL_OUT/BUILD_MANIFEST.txt" ] || die "missing $KERNEL_OUT/BUILD_MANIFEST.txt (run 'make kernel' first)"
        log "Deploying Image, DTBs, modules ($KVER), and BUILD_MANIFEST.txt -> $TARGET_HOST"
        TMP_TAR="$(mktemp /tmp/rdk-kernel-deploy.XXXXXX.tar.gz)"
        trap 'rm -f "$TMP_TAR"' EXIT
        tar --owner=0 --group=0 -czf "$TMP_TAR" -C "$KERNEL_OUT" Image dtbs BUILD_MANIFEST.txt -C "$KERNEL_OUT/modules" "lib/modules/$KVER"
        run_scp "$TMP_TAR" "${TARGET_HOST}:/tmp/rdk-kernel-deploy.tar.gz"
        run_ssh "set -euo pipefail
            TMP=\$(mktemp -d)
            trap 'rm -rf \"\$TMP\" /tmp/rdk-kernel-deploy.tar.gz' EXIT
            tar -xzf /tmp/rdk-kernel-deploy.tar.gz -C \"\$TMP\"
            sudo install -m 0644 \"\$TMP/Image\" /boot/Image
            sudo mkdir -p /boot/hobot '/lib/modules/$KVER'
            sudo install -m 0644 \"\$TMP\"/dtbs/x5-*.dtb /boot/hobot/
            sudo cp -a --no-preserve=ownership \"\$TMP/lib/modules/$KVER/.\" \"/lib/modules/$KVER/\"
            sudo install -m 0644 \"\$TMP/BUILD_MANIFEST.txt\" /etc/rdk-x5-build-manifest.txt
            sudo depmod -a '$KVER'
            sync
            cat /etc/rdk-x5-build-manifest.txt
        "
        ;;
    mesa)
        GALLIUM_REL="usr/local/lib/aarch64-linux-gnu/libgallium-${MESA_VERSION}.so"
        [ -f "$MESA_ROOT/$GALLIUM_REL" ] \
            || die "Mesa overlay missing: $MESA_ROOT/$GALLIUM_REL (run 'make mesa' first)"
        log "Deploying Mesa $MESA_VERSION overlay from $MESA_ROOT -> $TARGET_HOST"
        TMP_TAR="$(mktemp /tmp/rdk-mesa-deploy.XXXXXX.tar.gz)"
        trap 'rm -f "$TMP_TAR"' EXIT
        MESA_TAR_ITEMS=(usr)
        if [ -d "$MESA_ROOT/etc" ]; then
            MESA_TAR_ITEMS+=(etc)
        fi
        tar --owner=0 --group=0 -czf "$TMP_TAR" -C "$MESA_ROOT" "${MESA_TAR_ITEMS[@]}"
        run_scp "$TMP_TAR" "${TARGET_HOST}:/tmp/rdk-mesa-deploy.tar.gz"
        run_ssh "set -euo pipefail
            sudo tar --no-same-owner -xzf /tmp/rdk-mesa-deploy.tar.gz -C /
            rm -f /tmp/rdk-mesa-deploy.tar.gz
            sudo ldconfig
            sha256sum '/$GALLIUM_REL'
            sync
        "
        ;;
    bpu)
        [ -f "$HOBOT_BPU_ROOT/usr/local/lib/libdnn.so" ] \
            || die "BPU runtime overlay missing: $HOBOT_BPU_ROOT (run 'make bpu' first)"
        log "Deploying Hobot BPU runtime $HOBOT_DNN_VERSION overlay from $HOBOT_BPU_ROOT -> $TARGET_HOST (libraries, tools, headers, udev rule, Python venv; models are not copied)"
        TMP_TAR="$(mktemp /tmp/rdk-bpu-deploy.XXXXXX.tar.gz)"
        trap 'rm -f "$TMP_TAR"' EXIT
        BPU_TAR_ARGS=(-C "$HOBOT_BPU_ROOT" usr etc)
        if [ -x "$PYTHON310_ROOT/opt/python310/bin/python3.10" ]; then
            BPU_TAR_ARGS+=(-C "$PYTHON310_ROOT" opt)
        fi
        tar --owner=0 --group=0 -czf "$TMP_TAR" "${BPU_TAR_ARGS[@]}"
        run_scp "$TMP_TAR" "${TARGET_HOST}:/tmp/rdk-bpu-deploy.tar.gz"
        run_ssh "set -euo pipefail
            sudo tar --no-same-owner -xzf /tmp/rdk-bpu-deploy.tar.gz -C /
            rm -f /tmp/rdk-bpu-deploy.tar.gz
            sudo ldconfig
            sudo udevadm control --reload 2>/dev/null || true
            sudo env PIP_INDEX_URL='$PYPI_INDEX_URL' bash /usr/local/share/hobot-bpu/venv-setup.sh
            sha256sum /usr/local/lib/libdnn.so
            sync
        "
        ;;
    tools)
        log "Deploying tests/hardware -> $TARGET_HOST:~/rdk-wayland/"
        run_ssh "mkdir -p ~/rdk-wayland"
        run_scp \
            "$REPO_ROOT/tests/hardware/run-chromium" \
            "$REPO_ROOT/tests/hardware/verify" \
            "$REPO_ROOT/tests/hardware/check-scanout.py" \
            "$REPO_ROOT/tests/hardware/weston-rgb565.ini" \
            "$REPO_ROOT/tests/hardware/bands.html" \
            "$REPO_ROOT/tests/hardware/wlr-randr.copyright" \
            "${TARGET_HOST}:~/rdk-wayland/"
        run_scp "$REPO_ROOT/tests/hardware/webgl-bench.html" "${TARGET_HOST}:~/webgl-bench.html"
        run_ssh "chmod +x ~/rdk-wayland/{run-chromium,verify,check-scanout.py} && ls -la ~/rdk-wayland/"
        ;;
esac
