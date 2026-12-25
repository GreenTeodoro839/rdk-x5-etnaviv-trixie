#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
[ $# -ge 1 ] || { echo "Usage: $0 <output.deb>" >&2; exit 1; }
OUT_DEB="$1"
case "$OUT_DEB" in
    /*) ;;
    *) OUT_DEB="$(pwd)/$OUT_DEB" ;;
esac

STAGING="$(mktemp -d)"
trap 'rm -rf "$STAGING"' EXIT

mkdir -p "$STAGING/DEBIAN"
chmod 0755 "$STAGING" "$STAGING/DEBIAN"
cp "$SCRIPT_DIR/DEBIAN/control" "$STAGING/DEBIAN/control"
chmod 0644 "$STAGING/DEBIAN/control"

dpkg-deb --root-owner-group --build "$STAGING" "$OUT_DEB"
