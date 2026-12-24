#!/bin/bash
# Cross-build Mesa 26.3.3 (etnaviv + kmsro vs-drm + M1 TS guard + render-surface sync) into ./mesa-26.3.3-root
set -euo pipefail
MESA_DIR="$(cd -- "$(dirname -- "$0")" && pwd)"
OUT_ROOT="${1:-$MESA_DIR/mesa-26.3.3-root}"

LOCAL_TARBALL="${MESA_TARBALL:-/mnt/rdk-build/mesa-26.3/mesa-26.3.3.tar.xz}"
if [ ! -f "$MESA_DIR/mesa-26.3.3.tar.xz" ]; then
    if [ -f "$LOCAL_TARBALL" ]; then
        echo "Using local tarball: $LOCAL_TARBALL"
        cp "$LOCAL_TARBALL" "$MESA_DIR/mesa-26.3.3.tar.xz"
    else
        echo "Downloading mesa-26.3.3.tar.xz ..."
        curl -fsSL -o "$MESA_DIR/mesa-26.3.3.tar.xz" \
            https://archive.mesa3d.org/mesa-26.3.3.tar.xz
    fi
fi

docker build -t rdk-x5-mesa-26.3.3 "$MESA_DIR"
mkdir -p "$OUT_ROOT/usr/share/glvnd/egl_vendor.d" "$OUT_ROOT/etc/ld.so.conf.d"
docker run --rm -v "$OUT_ROOT:/out" rdk-x5-mesa-26.3.3 bash -euo pipefail -c '
    meson setup /tmp/build /src/mesa-26.3.3 \
        -Dplatforms=wayland,x11 -Dglx=dri -Degl=enabled -Dgbm=enabled \
        -Dgles1=disabled -Dgles2=enabled -Dopengl=true -Dglvnd=enabled \
        -Dgallium-drivers=etnaviv,softpipe -Dvulkan-drivers= -Dllvm=disabled \
        -Dvideo-codecs= -Dgallium-va=disabled -Dtools= -Dbuild-tests=false \
        -Dxlib-lease=disabled -Dprefix=/usr/local -Dlibdir=lib/aarch64-linux-gnu \
        -Dbuildtype=release --cross-file=/src/aarch64-cross.ini
    ninja -C /tmp/build -j"$(nproc)"
    DESTDIR=/out ninja -C /tmp/build install
    aarch64-linux-gnu-strip --strip-unneeded \
        /out/usr/local/lib/aarch64-linux-gnu/libgallium-26.3.3.so \
        /out/usr/local/lib/aarch64-linux-gnu/libGLX_mesa.so.0.0.0 \
        /out/usr/local/lib/aarch64-linux-gnu/libEGL_mesa.so.0.0.0 \
        /out/usr/local/lib/aarch64-linux-gnu/libgbm.so.1.0.0 \
        /out/usr/local/lib/aarch64-linux-gnu/gbm/dri_gbm.so \
        /out/usr/local/lib/aarch64-linux-gnu/dri/libdril_dri.so || true
'
install -D -m 0644 "$MESA_DIR/00-mesa263.conf" "$OUT_ROOT/etc/ld.so.conf.d/00-mesa263.conf"
install -D -m 0644 "$MESA_DIR/10_mesa263.json" "$OUT_ROOT/usr/share/glvnd/egl_vendor.d/10_mesa263.json"
echo "Mesa 26.3.3 overlay ready at: $OUT_ROOT"
