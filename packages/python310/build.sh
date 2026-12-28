#!/bin/bash
# Stage a relocatable standalone CPython 3.10 for arm64 (python-build-standalone)
# under opt/python310. Debian 13 ships Python 3.13, but the official Hobot
# hbm_runtime extension is built against the CPython 3.10 ABI.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${REPO_ROOT:-$(cd "$SCRIPT_DIR/../.." && pwd)}"
# shellcheck source=lib/common.sh
source "$REPO_ROOT/lib/common.sh"
load_versions

PYTHON310_TARBALL_URL="${PYTHON310_TARBALL_URL:-https://github.com/astral-sh/python-build-standalone/releases/download/${PYTHON310_RELEASE}/cpython-${PYTHON310_VERSION}+${PYTHON310_RELEASE}-aarch64-unknown-linux-gnu-install_only.tar.gz}"
EXPECTED_SHA256="$(tr -d '[:space:]' < "$SCRIPT_DIR/sha256")"

compute_input_hash() {
    (
        cd "$SCRIPT_DIR"
        {
            printf 'PYTHON310_VERSION=%s\n' "$PYTHON310_VERSION"
            printf 'PYTHON310_RELEASE=%s\n' "$PYTHON310_RELEASE"
            printf 'PYTHON310_TARBALL_URL=%s\n' "$PYTHON310_TARBALL_URL"
            printf 'sha256=%s\n' "$EXPECTED_SHA256"
            sha256sum build.sh
        } | sha256sum | awk '{print $1}'
    )
}

if [ "${1:-}" = "--print-hash" ]; then
    compute_input_hash
    exit 0
fi

INPUT_HASH="$(compute_input_hash)"
OUT_ROOT="${1:-${PYTHON310_ROOT:-$REPO_ROOT/out/python-$PYTHON310_VERSION-$PYTHON310_RELEASE}}"
CACHE_DIR="${CACHE_DIR:-$REPO_ROOT/cache}"
STAMP_FILE=".python310-build.sha256"
TARBALL_NAME="$(basename "$PYTHON310_TARBALL_URL")"

if [ -z "$OUT_ROOT" ] || [ "$OUT_ROOT" = "/" ]; then
    die "unsafe OUT_ROOT '$OUT_ROOT'"
fi
if [ -f "$OUT_ROOT/$STAMP_FILE" ] \
    && [ "$(cat "$OUT_ROOT/$STAMP_FILE")" = "$INPUT_HASH" ] \
    && [ -x "$OUT_ROOT/opt/python310/bin/python3.10" ]; then
    log "CPython $PYTHON310_VERSION ($PYTHON310_RELEASE) overlay is up to date (hash=${INPUT_HASH:0:12}); skipping."
    exit 0
fi
require_cmd curl tar sha256sum

TARBALL="$CACHE_DIR/downloads/$TARBALL_NAME"
if [ ! -f "$TARBALL" ]; then
    mkdir -p "$(dirname "$TARBALL")"
    echo "Downloading $PYTHON310_TARBALL_URL ..."
    curl -fSL --retry 3 -o "$TARBALL.part" "$PYTHON310_TARBALL_URL"
    mv "$TARBALL.part" "$TARBALL"
fi
[ "$(sha256sum "$TARBALL" | awk '{print $1}')" = "$EXPECTED_SHA256" ] \
    || die "sha256 mismatch for $TARBALL (expected $EXPECTED_SHA256 from packages/python310/sha256)"

rm -rf "${OUT_ROOT:?}/opt"
mkdir -p "$OUT_ROOT/opt/python310"
tar -xzf "$TARBALL" -C "$OUT_ROOT/opt/python310" --strip-components=1

printf 'source_url=%s\nsha256=%s\n' "$PYTHON310_TARBALL_URL" "$EXPECTED_SHA256" > "$OUT_ROOT/SOURCES.txt"
printf '%s\n' "$INPUT_HASH" > "$OUT_ROOT/$STAMP_FILE.tmp"
mv "$OUT_ROOT/$STAMP_FILE.tmp" "$OUT_ROOT/$STAMP_FILE"
log "CPython $PYTHON310_VERSION overlay ready: $OUT_ROOT/opt/python310 ($(du -sh "$OUT_ROOT/opt/python310" | cut -f1))"
