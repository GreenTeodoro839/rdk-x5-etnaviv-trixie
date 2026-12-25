# Mesa cross-build for D-Robotics RDK X5 (Debian 13 trixie arm64)
# Builds etnaviv + kmsro + softpipe, glvnd EGL/GBM/GLES2 (OpenGL ES 3.0) for /usr/local.
FROM debian:trixie

ARG MESA_VERSION=26.3.3
ARG WAYLAND_PROTOCOLS_VERSION=1.49

ENV DEBIAN_FRONTEND=noninteractive

# ---------------------------------------------------------------------------
# 1. Toolchain + arm64 cross development libraries (multiarch)
#    The board runs wayland from trixie-backports, so the wayland dev headers
#    are taken from trixie-backports too.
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
# 2. wayland-protocols (trixie ships an older version)
# ---------------------------------------------------------------------------
RUN cd /tmp && \
    curl -fsSL --retry 3 -o wayland-protocols-${WAYLAND_PROTOCOLS_VERSION}.tar.xz \
        https://gitlab.freedesktop.org/wayland/wayland-protocols/-/releases/${WAYLAND_PROTOCOLS_VERSION}/downloads/wayland-protocols-${WAYLAND_PROTOCOLS_VERSION}.tar.xz && \
    tar -xJf wayland-protocols-${WAYLAND_PROTOCOLS_VERSION}.tar.xz && \
    cd wayland-protocols-${WAYLAND_PROTOCOLS_VERSION} && \
    meson setup _build --prefix=/usr --libdir=lib/x86_64-linux-gnu -Dtests=false && \
    ninja -C _build install && \
    cd / && rm -rf /tmp/wayland-protocols-${WAYLAND_PROTOCOLS_VERSION} /tmp/wayland-protocols-${WAYLAND_PROTOCOLS_VERSION}.tar.xz && \
    PKG_CONFIG_LIBDIR=/usr/share/pkgconfig pkg-config --modversion wayland-protocols

# ---------------------------------------------------------------------------
# 3. Mesa source + local cross-build fixups
# ---------------------------------------------------------------------------
ADD mesa-${MESA_VERSION}.tar.xz /src/
COPY patches/ /src/patches/
COPY aarch64-cross.ini /src/

RUN cd /src/mesa-${MESA_VERSION} && \
    for p in /src/patches/*.patch; do \
        patch -p1 --forward < "$p"; \
    done && \
    echo "mesa ${MESA_VERSION} source prepared"

WORKDIR /src/mesa-${MESA_VERSION}
