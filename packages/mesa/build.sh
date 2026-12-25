#!/bin/bash
# Cross-build Mesa (etnaviv + kmsro vs-drm) into an overlay directory.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${REPO_ROOT:-$(cd "$SCRIPT_DIR/../.." && pwd)}"
# shellcheck source=lib/common.sh
source "$REPO_ROOT/lib/common.sh"
load_versions
MESA_TARBALL_URL="${MESA_TARBALL_URL:-https://archive.mesa3d.org/mesa-${MESA_VERSION}.tar.xz}"

compute_mesa_input_hash() {
    (
        cd "$SCRIPT_DIR"
        {
            printf 'MESA_VERSION=%s\n' "$MESA_VERSION"
            printf 'WAYLAND_PROTOCOLS_VERSION=%s\n' "$WAYLAND_PROTOCOLS_VERSION"
            printf 'MESA_TARBALL_URL=%s\n' "$MESA_TARBALL_URL"
            while IFS= read -r rel; do
                sha256sum "$rel"
            done < <({
                printf '%s\n' Dockerfile aarch64-cross.ini build.sh
                find patches overlay -type f
            } | LC_ALL=C sort)
        } | sha256sum | awk '{print $1}'
    )
}

if [ "${1:-}" = "--print-hash" ]; then
    compute_mesa_input_hash
    exit 0
fi

INPUT_HASH="$(compute_mesa_input_hash)"
CACHE_DIR="${CACHE_DIR:-$REPO_ROOT/cache}"
OUT_ROOT="${1:-${MESA_ROOT:-$REPO_ROOT/out/mesa-$MESA_VERSION}}"
LIB_DIR="usr/local/lib/aarch64-linux-gnu"
STAMP_FILE=".mesa-build.sha256"

if [ "${FORCE_REBUILD:-0}" != "1" ] \
    && [ -f "$OUT_ROOT/$STAMP_FILE" ] \
    && [ "$(cat "$OUT_ROOT/$STAMP_FILE")" = "$INPUT_HASH" ] \
    && [ -f "$OUT_ROOT/$LIB_DIR/libgallium-${MESA_VERSION}.so" ] \
    && [ -f "$OUT_ROOT/$LIB_DIR/libGLX_mesa.so.0" ]; then
    log "Mesa ${MESA_VERSION} overlay is up to date (hash=${INPUT_HASH:0:12}); skipping rebuild."
    exit 0
fi

if [ -z "$OUT_ROOT" ] || [ "$OUT_ROOT" = "/" ]; then
    die "unsafe OUT_ROOT '$OUT_ROOT'"
fi

if [ -n "${MESA_TARBALL:-}" ]; then
    [ -f "$MESA_TARBALL" ] || { echo "MESA_TARBALL not found: $MESA_TARBALL" >&2; exit 1; }
    TARBALL="$MESA_TARBALL"
else
    TARBALL="$CACHE_DIR/downloads/mesa-${MESA_VERSION}.tar.xz"
    if [ ! -f "$TARBALL" ]; then
        mkdir -p "$(dirname "$TARBALL")"
        echo "Downloading $MESA_TARBALL_URL ..."
        curl -fsSL --retry 3 -o "$TARBALL.part" "$MESA_TARBALL_URL"
        mv "$TARBALL.part" "$TARBALL"
    fi
fi

CTX_DIR="$(mktemp -d)"
trap 'rm -rf "$CTX_DIR"' EXIT

cp "$SCRIPT_DIR/Dockerfile" "$SCRIPT_DIR/aarch64-cross.ini" "$CTX_DIR/"
cp -r "$SCRIPT_DIR/patches" "$CTX_DIR/patches"
ln "$TARBALL" "$CTX_DIR/mesa-${MESA_VERSION}.tar.xz" 2>/dev/null || \
    cp "$TARBALL" "$CTX_DIR/mesa-${MESA_VERSION}.tar.xz"

docker build -t "rdk-x5-mesa-${MESA_VERSION}" \
    --build-arg MESA_VERSION="$MESA_VERSION" \
    --build-arg WAYLAND_PROTOCOLS_VERSION="$WAYLAND_PROTOCOLS_VERSION" \
    "$CTX_DIR"

mkdir -p "$OUT_ROOT"
OUT_ROOT="$(cd "$OUT_ROOT" && pwd)"
rm -f -- "${OUT_ROOT:?}/$STAMP_FILE"
docker run --rm \
    -e MESA_VERSION="$MESA_VERSION" \
    -e HOST_UID="$(id -u)" \
    -e HOST_GID="$(id -g)" \
    -v "$OUT_ROOT:/out" "rdk-x5-mesa-${MESA_VERSION}" bash -euo pipefail -c '
    rm -rf /out/usr /out/etc
    meson setup /tmp/build /src/mesa-${MESA_VERSION} \
        -Dplatforms=wayland,x11 -Dglx=dri -Degl=enabled -Dgbm=enabled \
        -Dgles1=disabled -Dgles2=enabled -Dopengl=true -Dglvnd=enabled \
        -Dgallium-drivers=etnaviv,softpipe -Dvulkan-drivers= -Dllvm=disabled \
        -Dvideo-codecs= -Dgallium-va=disabled -Dtools= -Dbuild-tests=false \
        -Dxlib-lease=disabled -Dprefix=/usr/local -Dlibdir=lib/aarch64-linux-gnu \
        -Dbuildtype=release --cross-file=/src/aarch64-cross.ini
    ninja -C /tmp/build -j"$(nproc)"
    DESTDIR=/out ninja -C /tmp/build install
    aarch64-linux-gnu-strip --strip-unneeded \
        /out/usr/local/lib/aarch64-linux-gnu/libgallium-${MESA_VERSION}.so \
        /out/usr/local/lib/aarch64-linux-gnu/libGLX_mesa.so.0.0.0 \
        /out/usr/local/lib/aarch64-linux-gnu/libEGL_mesa.so.0.0.0 \
        /out/usr/local/lib/aarch64-linux-gnu/libgbm.so.1.0.0 \
        /out/usr/local/lib/aarch64-linux-gnu/gbm/dri_gbm.so \
        /out/usr/local/lib/aarch64-linux-gnu/dri/libdril_dri.so || true
    chown -R "${HOST_UID}:${HOST_GID}" /out
'
rsync -a "$SCRIPT_DIR/overlay/" "$OUT_ROOT/"
printf '%s\n' "$INPUT_HASH" > "$OUT_ROOT/$STAMP_FILE.tmp"
mv -f "$OUT_ROOT/$STAMP_FILE.tmp" "$OUT_ROOT/$STAMP_FILE"
echo "Mesa ${MESA_VERSION} overlay ready at: $OUT_ROOT"
