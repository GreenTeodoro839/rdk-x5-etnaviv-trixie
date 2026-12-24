#!/bin/bash
# deploy-board.sh — Deploy build artifacts strictly from repo/KERNEL_OUT to a live RDK X5
#
# Avoids ad-hoc /tmp/*.ko copies or hand-edited board files so live testing always
# matches what `make kernel` / `make image` produces.
#
# Usage:
#   ./scripts/deploy-board.sh --kernel sunrise@192.168.0.x
#   ./scripts/deploy-board.sh --module kernel/drivers/media/platform/chips-media/wave5/wave5.ko sunrise@192.168.0.x
#   ./scripts/deploy-board.sh --tools sunrise@192.168.0.x
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "$(readlink -f -- "$0")")" && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"

KERNEL_OUT="${KERNEL_OUT:-/mnt/rdk-build/out/kernel}"
SSH_OPTS=(-o StrictHostKeyChecking=no)

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
log() { printf '==> [%s] %s\n' "$(date '+%H:%M:%S')" "$*"; }

MODE=""
MODULE_REL=""
BOARD=""

while [ $# -gt 0 ]; do
    case "$1" in
        --kernel) MODE="kernel"; shift ;;
        --tools)  MODE="tools"; shift ;;
        --module) MODE="module"; MODULE_REL="${2:-}"; shift 2 ;;
        -h|--help)
            sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'
            exit 0
            ;;
        *)
            if [ -z "$BOARD" ]; then BOARD="$1"; shift; else die "unexpected arg: $1"; fi
            ;;
    esac
done

[ -n "$MODE" ] || die "specify --kernel, --module <relpath>, or --tools"
[ -n "$BOARD" ] || die "specify BOARD (e.g. sunrise@192.168.0.211)"

run_ssh() {
    if [ -n "${BOARD_PASS:-}" ] && command -v sshpass >/dev/null 2>&1; then
        sshpass -p "$BOARD_PASS" ssh "${SSH_OPTS[@]}" "$BOARD" "$@"
    else
        ssh "${SSH_OPTS[@]}" "$BOARD" "$@"
    fi
}

run_scp() {
    if [ -n "${BOARD_PASS:-}" ] && command -v sshpass >/dev/null 2>&1; then
        sshpass -p "$BOARD_PASS" scp "${SSH_OPTS[@]}" "$@"
    else
        scp "${SSH_OPTS[@]}" "$@"
    fi
}

KVER="$(find "$KERNEL_OUT/modules/lib/modules" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort | head -n1)"

case "$MODE" in
    module)
        [ -n "$MODULE_REL" ] || die "--module requires relative path under /lib/modules/$KVER/"
        SRC="$KERNEL_OUT/modules/lib/modules/$KVER/$MODULE_REL"
        [ -f "$SRC" ] || die "built module not found: $SRC (run 'make kernel' first)"
        SHA="$(sha256sum "$SRC" | awk '{print $1}')"
        log "Deploying $MODULE_REL ($SHA) -> $BOARD"
        run_scp "$SRC" "${BOARD}:/tmp/$(basename "$SRC")"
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
        log "Deploying Image, DTBs, modules ($KVER), and BUILD_MANIFEST.txt -> $BOARD"
        TMP_TAR="$(mktemp /tmp/rdk-kernel-deploy.XXXXXX.tar.gz)"
        trap 'rm -f "$TMP_TAR"' EXIT
        tar --owner=0 --group=0 -czf "$TMP_TAR" -C "$KERNEL_OUT" Image dtbs BUILD_MANIFEST.txt -C "$KERNEL_OUT/modules" "lib/modules/$KVER"
        run_scp "$TMP_TAR" "${BOARD}:/tmp/rdk-kernel-deploy.tar.gz"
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
    tools)
        log "Deploying tools/rdk-wayland -> $BOARD:~/rdk-wayland/"
        run_ssh "mkdir -p ~/rdk-wayland"
        run_scp \
            "$REPO_ROOT/tools/rdk-wayland/run-chromium" \
            "$REPO_ROOT/tools/rdk-wayland/verify" \
            "$REPO_ROOT/tools/rdk-wayland/check-scanout.py" \
            "$REPO_ROOT/tools/rdk-wayland/weston-rgb565.ini" \
            "$REPO_ROOT/tools/rdk-wayland/bands.html" \
            "$REPO_ROOT/tools/rdk-wayland/wlr-randr.copyright" \
            "${BOARD}:~/rdk-wayland/"
        run_scp "$REPO_ROOT/tools/rdk-wayland/webgl-bench.html" "${BOARD}:~/webgl-bench.html"
        run_ssh "chmod +x ~/rdk-wayland/{run-chromium,verify,check-scanout.py} && ls -la ~/rdk-wayland/"
        ;;
esac
