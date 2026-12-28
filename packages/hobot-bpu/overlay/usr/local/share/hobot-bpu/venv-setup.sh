#!/bin/bash
# Create /opt/hobot/bpu/venv on the target system with the official hbm_runtime
# wheel plus the Python deps of the official samples. Runs inside the target
# rootfs (stage chroot or a live board); honors PIP_INDEX_URL.
set -euo pipefail

PREFIX=/usr/local/share/hobot-bpu
VENV=/opt/hobot/bpu/venv

[ -x /opt/python310/bin/python3 ] || { echo "ERROR: /opt/python310/bin/python3 missing (python310 overlay not installed)" >&2; exit 1; }
[ -d "$VENV" ] || /opt/python310/bin/python3 -m venv "$VENV"
exec "$VENV/bin/python" -m pip install --no-cache-dir --disable-pip-version-check \
    "$PREFIX"/wheels/hbm_runtime-*.whl -r "$PREFIX/requirements.txt"
