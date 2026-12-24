# Mesa 26.3.3 cross-build for D-Robotics RDK X5 (Debian 13 trixie arm64)
# Builds etnaviv + kmsro + softpipe, glvnd EGL/GBM/GLES2 (OpenGL ES 3.0) for /usr/local.
FROM debian:trixie

ENV DEBIAN_FRONTEND=noninteractive

# ---------------------------------------------------------------------------
# 1. Toolchain + arm64 cross development libraries (multiarch)
#    The board runs wayland 1.26.0-1~bpo13+1 (trixie-backports), so the
#    wayland dev headers are taken from trixie-backports too (exact match).
# ---------------------------------------------------------------------------
RUN dpkg --add-architecture arm64 && \
    printf 'deb http://deb.debian.org/debian trixie-backports main\n' \
        > /etc/apt/sources.list.d/backports.list && \
    apt-get update && \
    apt-get install -y --no-install-recommends \
        ca-certificates curl xz-utils patch file \
        build-essential \
        gcc-aarch64-linux-gnu g++-aarch64-linux-gnu binutils-aarch64-linux-gnu \
        meson ninja-build pkg-config pkgconf \
        python3 python3-mako python3-yaml python3-packaging python3-pycparser \
        perl flex bison \
        libc6-dev:arm64 \
        libdrm-dev:arm64 zlib1g-dev:arm64 \
        libglvnd-dev:arm64 libegl-dev:arm64 libgles-dev:arm64 \
        libexpat1-dev:arm64 \
        libx11-dev:arm64 libx11-xcb-dev:arm64 \
        libxext-dev:arm64 libxfixes-dev:arm64 libxdamage-dev:arm64 \
        libxxf86vm-dev:arm64 libxrandr-dev:arm64 x11proto-dev \
        libxcb1-dev:arm64 libxcb-glx0-dev:arm64 \
        libxcb-randr0-dev:arm64 libxcb-dri3-dev:arm64 \
        libxcb-present-dev:arm64 libxcb-shm0-dev:arm64 libxcb-sync-dev:arm64 \
        libxcb-xfixes0-dev:arm64 libxshmfence-dev:arm64 \
    && apt-get install -y --no-install-recommends -t trixie-backports \
        libwayland-dev:arm64 libwayland-egl-backend-dev:arm64 libwayland-bin \
    && (file -L /usr/bin/wayland-scanner | grep -q 'x86-64' || \
        { cd /tmp && apt-get download -qq libwayland-bin:amd64 && \
          mkdir -p /tmp/wl-bin && dpkg-deb -x /tmp/libwayland-bin_*_amd64.deb /tmp/wl-bin && \
          install -m 0755 /tmp/wl-bin/usr/bin/wayland-scanner /usr/local/bin/wayland-scanner && \
          rm -rf /tmp/wl-bin /tmp/libwayland-bin_*_amd64.deb; }) \
    && rm -rf /var/lib/apt/lists/* \
    && printf '%s\n' '--- toolchain / libs check ---' \
    && aarch64-linux-gnu-gcc --version | head -1 \
    && file -L /usr/bin/wayland-scanner && \
    { file -L /usr/local/bin/wayland-scanner 2>/dev/null || true; }

# ---------------------------------------------------------------------------
# 2. wayland-protocols 1.49 (Mesa 26.3.3 requires >= 1.49; trixie ships 1.44)
# ---------------------------------------------------------------------------
RUN cd /tmp && \
    curl -fsSL --retry 3 -o wayland-protocols-1.49.tar.xz \
        https://gitlab.freedesktop.org/wayland/wayland-protocols/-/releases/1.49/downloads/wayland-protocols-1.49.tar.xz && \
    tar -xJf wayland-protocols-1.49.tar.xz && \
    cd wayland-protocols-1.49 && \
    meson setup _build --prefix=/usr --libdir=lib/x86_64-linux-gnu -Dtests=false && \
    ninja -C _build install && \
    cd / && rm -rf /tmp/wayland-protocols-1.49 /tmp/wayland-protocols-1.49.tar.xz && \
    PKG_CONFIG_LIBDIR=/usr/share/pkgconfig pkg-config --modversion wayland-protocols

# ---------------------------------------------------------------------------
# 3. Mesa 26.3.3 source + local cross-build fixups
# ---------------------------------------------------------------------------
ADD mesa-26.3.3.tar.xz /src/
COPY 0001-dril-add-vs-drm-display-driver.patch /src/
COPY 0002-etnaviv-guard-ts-compress-with-ts-valid.patch /src/
COPY 0003-etnaviv-update-render-surfaces-before-draw-and-clear.patch /src/
COPY aarch64-cross.ini /src/

RUN cd /src/mesa-26.3.3 && \
    patch -p1 --forward < /src/0001-dril-add-vs-drm-display-driver.patch && \
    patch -p1 --forward < /src/0002-etnaviv-guard-ts-compress-with-ts-valid.patch && \
    patch -p1 --forward < /src/0003-etnaviv-update-render-surfaces-before-draw-and-clear.patch && \
    echo "mesa 26.3.3 source prepared"

WORKDIR /src/mesa-26.3.3
