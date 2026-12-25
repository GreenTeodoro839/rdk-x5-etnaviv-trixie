#!/usr/bin/env bash
set -euo pipefail

apply_overlay "$STAGE_DIR/apt-overlay"

apt_install -t "${DEBIAN_SUITE}-backports" -- \
    libegl-mesa0 libgl1-mesa-dri libgbm1 mesa-libgallium libglx-mesa0
