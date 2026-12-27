#!/usr/bin/env bash
# Runs inside the netboot Docker container (mode: tftp or nfs).
# Never touches host /etc/exports or host rpcbind: nfs mode uses its own bridge netns rpcbind.
set -euo pipefail

MODE="${1:-nfs}"
NFS_EXPORT_PATH="${NFS_EXPORT_PATH:-/export/rootfs}"
TFTP_ROOT="${TFTP_ROOT:-/srv/tftp}"
NFS_PORT="${NFS_PORT:-2049}"
MOUNTD_PORT="${MOUNTD_PORT:-20048}"

if [ "$MODE" = "tftp" ]; then
    BIND_ADDR="${TFTP_BIND_ADDR:-0.0.0.0}:69"
    exec in.tftpd --foreground --listen --address "$BIND_ADDR" -s "$TFTP_ROOT" -u tftp
fi

[ "$MODE" = "nfs" ] || { echo "ERROR: unknown entrypoint mode '$MODE' (expected tftp or nfs)" >&2; exit 1; }

cleanup() {
    trap - EXIT INT TERM
    # Keep rpcbind alive until PID 1 exits: kernel svc/nfsd unregister calls time out (10s+ per retry)
    # if rpcbind is killed first. Kernel reaps rpcbind with the container pid namespace.
    pkill -TERM -x rpc.mountd >/dev/null 2>&1 || true
    exportfs -ua >/dev/null 2>&1 || true
    rpc.nfsd 0 >/dev/null 2>&1 || true
    exit 0
}
trap cleanup EXIT INT TERM

mkdir -p /run/rpcbind /var/lib/nfs "$NFS_EXPORT_PATH" "$TFTP_ROOT"
chown _rpc /run/rpcbind || true
touch /var/lib/nfs/etab /var/lib/nfs/rmtab /var/lib/nfs/xtab /var/lib/nfs/state

modprobe nfsd || true
if ! awk '$2 == "nfsd" { found=1 } END { exit !found }' /proc/filesystems; then
    echo "ERROR: kernel nfsd filesystem is unavailable" >&2
    exit 1
fi
if ! mountpoint -q /proc/fs/nfsd; then
    mount -t nfsd nfsd /proc/fs/nfsd
fi

printf '%s\n' "${NFS_EXPORT_PATH} *(rw,sync,no_subtree_check,no_root_squash,insecure,sec=sys)" > /etc/exports

rpcbind -w
exportfs -rav
rpc.nfsd --port "$NFS_PORT" 8
rpc.mountd --port "$MOUNTD_PORT"

while true; do
    sleep 3600 &
    wait $!
done
