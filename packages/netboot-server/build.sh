#!/usr/bin/env bash
# Build the Docker image serving TFTP + NFSv3 rootfs for RDK X5 network boot.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${REPO_ROOT:-$(cd "$SCRIPT_DIR/../.." && pwd)}"
# shellcheck source=lib/common.sh
source "$REPO_ROOT/lib/common.sh"
load_versions

require_cmd docker

NETBOOT_IMAGE="${NETBOOT_IMAGE:-rdk-x5-netboot-server:${DEBIAN_SUITE}}"

log "Building netboot server image ${NETBOOT_IMAGE} (DEBIAN_SUITE=${DEBIAN_SUITE})"
docker build \
    --build-arg "DEBIAN_SUITE=${DEBIAN_SUITE}" \
    -t "$NETBOOT_IMAGE" \
    "$SCRIPT_DIR"
