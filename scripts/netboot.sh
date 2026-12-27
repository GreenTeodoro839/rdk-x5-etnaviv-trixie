#!/usr/bin/env bash
# Manage Docker-based TFTP + NFS network boot and sync existing kernel/rootfs build artifacts.
set -euo pipefail

export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${REPO_ROOT:-$(cd "$SCRIPT_DIR/.." && pwd)}"
# shellcheck source=lib/common.sh
source "$REPO_ROOT/lib/common.sh"
load_versions

BOARD="${BOARD:-rdk-x5}"
BOARD_DIR="${BOARD_DIR:-$REPO_ROOT/boards/$BOARD}"
KERNEL_OUT="${KERNEL_OUT:-$REPO_ROOT/out/kernel}"
ROOTFS="${ROOTFS:-$REPO_ROOT/work/desktop/rootfs}"
PRIMARY_DTB="${PRIMARY_DTB:-x5-rdk-v1p0.dtb}"
WORK_DIR="${WORK_DIR:-$REPO_ROOT/work}"

NETBOOT_DIR="${NETBOOT_DIR:-$WORK_DIR/netboot}"
NETBOOT_TFTP_DIR="${NETBOOT_TFTP_DIR:-$NETBOOT_DIR/tftp}"
NETBOOT_ROOTFS="${NETBOOT_ROOTFS:-$NETBOOT_DIR/rootfs}"
NETBOOT_IMAGE="${NETBOOT_IMAGE:-rdk-x5-netboot-server:${DEBIAN_SUITE}}"
NETBOOT_CONTAINER="${NETBOOT_CONTAINER:-rdk-x5-netboot}"
NETBOOT_SERVER_IP="${NETBOOT_SERVER_IP:-}"
NETBOOT_IP="${NETBOOT_IP:-}"
NETBOOT_UBOOT_IP="${NETBOOT_UBOOT_IP:-}"
NETBOOT_GATEWAY="${NETBOOT_GATEWAY:-}"
NETBOOT_NETMASK="${NETBOOT_NETMASK:-255.255.255.0}"
NETBOOT_ETHADDR="${NETBOOT_ETHADDR:-02:58:05:00:00:01}"
SYNC_ROOTFS="${SYNC_ROOTFS:-0}"
TARGET="${TARGET:-}"
SD_ROOT="${SD_ROOT:-}"

CONTAINER_EXPORT_PATH="/export/rootfs"
CONTAINER_TFTP_PATH="/srv/tftp"
MOUNTD_PORT="20048"
NFS_PORT="2049"

MODE="${1:-up}"

abs_dir() {
    mkdir -p "$1"
    (cd "$1" && pwd -P)
}

detect_server_ip() {
    if [ -n "$NETBOOT_SERVER_IP" ]; then
        printf '%s\n' "$NETBOOT_SERVER_IP"
        return
    fi
    local detected
    detected="$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for (i=1;i<=NF;i++) if ($i=="src") { print $(i+1); exit }}')"
    if [ -z "$detected" ]; then
        detected="$(ip -4 -o addr show scope global 2>/dev/null | awk '{split($4, a, "/"); print a[1]; exit}')"
    fi
    [ -n "$detected" ] || die "cannot auto-detect server IPv4; set NETBOOT_SERVER_IP=<host-ip>"
    printf '%s\n' "$detected"
}

compute_ip_params() {
    NETBOOT_SERVER_IP="$(detect_server_ip)"
    local prefix="${NETBOOT_SERVER_IP%.*}"
    UBOOT_USE_DHCP="0"
    if [ "$NETBOOT_UBOOT_IP" = "dhcp" ]; then
        UBOOT_USE_DHCP="1"
        UBOOT_IP="${prefix}.77"
    elif [ -z "$NETBOOT_UBOOT_IP" ]; then
        UBOOT_IP="${prefix}.77"
    else
        UBOOT_IP="$NETBOOT_UBOOT_IP"
    fi
    if [ -z "$NETBOOT_GATEWAY" ]; then
        NETBOOT_GATEWAY="${prefix}.1"
    fi
    if [ -n "$NETBOOT_IP" ]; then
        IP_ARG="ip=${NETBOOT_IP}::${NETBOOT_GATEWAY}:${NETBOOT_NETMASK}:rdk-x5:eth0:off"
    else
        IP_ARG="ip=dhcp"
    fi
}

render_boot_script() {
    compute_ip_params
    local template="$BOARD_DIR/boot/netboot.cmd"
    [ -f "$template" ] || die "missing netboot template: $template"

    local text
    text="$(cat "$template")"
    text="${text//@PRIMARY_DTB@/$PRIMARY_DTB}"
    text="${text//@SERVER_IP@/$NETBOOT_SERVER_IP}"
    text="${text//@NFS_ROOT_PATH@/$CONTAINER_EXPORT_PATH}"
    text="${text//@IP_ARG@/$IP_ARG}"
    text="${text//@UBOOT_IP@/$UBOOT_IP}"
    text="${text//@UBOOT_USE_DHCP@/$UBOOT_USE_DHCP}"
    text="${text//@GATEWAY_IP@/$NETBOOT_GATEWAY}"
    text="${text//@NETMASK@/$NETBOOT_NETMASK}"
    text="${text//@NETBOOT_ETHADDR@/$NETBOOT_ETHADDR}"

    if printf '%s' "$text" | grep -qE '@[A-Z][A-Z_]*@'; then
        printf '%s\n' "$text" | grep -E '@[A-Z][A-Z_]*@' >&2 || true
        die "unsubstituted token left in rendered netboot script"
    fi

    printf '%s\n' "$text" > "$NETBOOT_DIR/boot.cmd"
    mkimage -C none -A arm -T script -d "$NETBOOT_DIR/boot.cmd" "$NETBOOT_DIR/boot.scr" >/dev/null
    install -m 0644 "$NETBOOT_DIR/boot.scr" "$NETBOOT_TFTP_DIR/boot.scr"
}

do_sync() {
    require_root
    require_cmd rsync mkimage depmod install ip
    [ -f "$KERNEL_OUT/Image" ] || die "missing kernel Image: $KERNEL_OUT/Image (run 'make kernel' first)"
    [ -d "$KERNEL_OUT/dtbs" ] || die "missing dtbs dir: $KERNEL_OUT/dtbs"
    [ -d "$KERNEL_OUT/modules/lib/modules" ] || die "missing modules dir: $KERNEL_OUT/modules/lib/modules"
    [ -f "$ROOTFS/etc/debian_version" ] || die "rootfs not built: $ROOTFS (run 'make rootfs' first)"
    [ -f "$ROOTFS/etc/fstab" ] || die "rootfs fstab missing: $ROOTFS/etc/fstab"
    [ ! -L "$NETBOOT_ROOTFS" ] || die "refusing symlink NETBOOT_ROOTFS=$NETBOOT_ROOTFS"

    if mountpoint -q "$NETBOOT_ROOTFS" 2>/dev/null; then
        die "$NETBOOT_ROOTFS is mounted; unmount before syncing"
    fi

    NETBOOT_TFTP_DIR="$(abs_dir "$NETBOOT_TFTP_DIR")"
    NETBOOT_ROOTFS="$(abs_dir "$NETBOOT_ROOTFS")"
    local rootfs_real
    rootfs_real="$(cd "$ROOTFS" && pwd -P)"
    [ "$NETBOOT_ROOTFS" != "$rootfs_real" ] \
        || die "NETBOOT_ROOTFS must be a separate directory from ROOTFS ($rootfs_real)"
    mkdir -p "$NETBOOT_TFTP_DIR/hobot" "$NETBOOT_ROOTFS"

    log "Syncing kernel Image and DTBs to TFTP dir: $NETBOOT_TFTP_DIR"
    install -m 0644 "$KERNEL_OUT/Image" "$NETBOOT_TFTP_DIR/Image"
    while IFS= read -r dtb; do
        [ -n "$dtb" ] || continue
        install -m 0644 "$dtb" "$NETBOOT_TFTP_DIR/hobot/$(basename "$dtb")"
    done < <(find "$KERNEL_OUT/dtbs" -type f -name 'x5-*.dtb' | sort)
    [ -f "$NETBOOT_TFTP_DIR/hobot/$PRIMARY_DTB" ] || die "$PRIMARY_DTB not installed to TFTP dir"

    if [ ! -f "$NETBOOT_TFTP_DIR/config.txt" ]; then
        if [ -f "$ROOTFS/boot/config.txt" ]; then
            install -m 0644 "$ROOTFS/boot/config.txt" "$NETBOOT_TFTP_DIR/config.txt"
        else
            install -m 0644 /dev/null "$NETBOOT_TFTP_DIR/config.txt"
        fi
    fi

    render_boot_script

    if [ ! -f "$NETBOOT_ROOTFS/.netboot-initialized" ] || [ "$SYNC_ROOTFS" = "1" ]; then
        log "Copying rootfs -> $NETBOOT_ROOTFS (SYNC_ROOTFS=$SYNC_ROOTFS)"
        local rsync_extra=(--delete)
        rsync -aHAX --numeric-ids "${rsync_extra[@]}" \
            --exclude='/.netboot-initialized' --exclude='/boot/config/*' \
            "$ROOTFS/" "$NETBOOT_ROOTFS/"
        touch "$NETBOOT_ROOTFS/.netboot-initialized"
    fi

    log "Syncing kernel Image, DTBs and modules into NFS rootfs"
    mkdir -p "$NETBOOT_ROOTFS/boot/hobot" "$NETBOOT_ROOTFS/lib/modules"
    install -m 0644 "$KERNEL_OUT/Image" "$NETBOOT_ROOTFS/boot/Image"
    while IFS= read -r dtb; do
        [ -n "$dtb" ] || continue
        install -m 0644 "$dtb" "$NETBOOT_ROOTFS/boot/hobot/$(basename "$dtb")"
    done < <(find "$KERNEL_OUT/dtbs" -type f -name 'x5-*.dtb' | sort)
    rsync -aHAX --numeric-ids "$KERNEL_OUT/modules/lib/modules/" "$NETBOOT_ROOTFS/lib/modules/"

    local kver
    while IFS= read -r kver; do
        [ -n "$kver" ] || continue
        depmod -b "$NETBOOT_ROOTFS" -a "$kver"
        [ -s "$NETBOOT_ROOTFS/lib/modules/$kver/modules.dep" ] || die "modules.dep missing for $kver"
    done < <(find "$KERNEL_OUT/modules/lib/modules" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort)

    sed -i -E 's|^[^#[:space:]][^[:space:]]*[[:space:]]+/[[:space:]]+.*$|/dev/nfs / nfs defaults,nfsvers=3 0 0|' "$NETBOOT_ROOTFS/etc/fstab"
    grep -qE '^/dev/nfs[[:space:]]+/[[:space:]]+nfs' "$NETBOOT_ROOTFS/etc/fstab" \
        || die "failed to update root entry in $NETBOOT_ROOTFS/etc/fstab"

    chmod -R a+rX "$NETBOOT_TFTP_DIR"
    if [ -n "${SUDO_UID:-}" ] && [ -n "${SUDO_GID:-}" ] && [ "${SUDO_UID}" != "0" ]; then
        chown -R "${SUDO_UID}:${SUDO_GID}" "$NETBOOT_TFTP_DIR"
        chown "${SUDO_UID}:${SUDO_GID}" "$NETBOOT_DIR" "$NETBOOT_DIR/boot.cmd" "$NETBOOT_DIR/boot.scr"
    fi

    log "Netboot sync complete:"
    log "  TFTP root:    $NETBOOT_TFTP_DIR (Image, hobot/*.dtb, config.txt, boot.scr)"
    log "  NFS rootfs:   $NETBOOT_ROOTFS -> container $CONTAINER_EXPORT_PATH"
}

container_exists() {
    docker ps -a --format '{{.Names}}' 2>/dev/null | grep -Fxq "$1"
}

NFS_CONTAINER_NAME="${NETBOOT_CONTAINER}-nfs"
TFTP_CONTAINER_NAME="${NETBOOT_CONTAINER}-tftp"

do_up() {
    require_root
    require_cmd docker ss
    do_sync

    env REPO_ROOT="$REPO_ROOT" NETBOOT_IMAGE="$NETBOOT_IMAGE" \
        "$REPO_ROOT/packages/netboot-server/build.sh"

    local name
    for name in "$NFS_CONTAINER_NAME" "$TFTP_CONTAINER_NAME" "$NETBOOT_CONTAINER"; do
        if container_exists "$name"; then
            log "Recreating existing container: $name"
            docker stop -t 20 "$name" >/dev/null || true
            docker rm "$name" >/dev/null
        fi
    done

    docker run -d \
        --name "$NFS_CONTAINER_NAME" \
        --restart unless-stopped \
        --privileged \
        -e "NFS_EXPORT_PATH=${CONTAINER_EXPORT_PATH}" \
        -v "${NETBOOT_ROOTFS}:${CONTAINER_EXPORT_PATH}:rw" \
        -v /lib/modules:/lib/modules:ro \
        -p "${NFS_PORT}:${NFS_PORT}/tcp" -p "${NFS_PORT}:${NFS_PORT}/udp" \
        -p "${MOUNTD_PORT}:${MOUNTD_PORT}/tcp" -p "${MOUNTD_PORT}:${MOUNTD_PORT}/udp" \
        "$NETBOOT_IMAGE" nfs >/dev/null

    docker run -d \
        --name "$TFTP_CONTAINER_NAME" \
        --restart unless-stopped \
        --network host \
        -e "TFTP_BIND_ADDR=${NETBOOT_SERVER_IP}" \
        -e "TFTP_ROOT=${CONTAINER_TFTP_PATH}" \
        -v "${NETBOOT_TFTP_DIR}:${CONTAINER_TFTP_PATH}:ro" \
        "$NETBOOT_IMAGE" tftp >/dev/null

    local ready=0
    for _ in $(seq 1 30); do
        if [ "$(docker inspect -f '{{.State.Running}}' "$NFS_CONTAINER_NAME" 2>/dev/null || true)" != "true" ] \
            || [ "$(docker inspect -f '{{.State.Running}}' "$TFTP_CONTAINER_NAME" 2>/dev/null || true)" != "true" ]; then
            break
        fi
        if docker exec "$NFS_CONTAINER_NAME" exportfs 2>/dev/null | grep -qF "$CONTAINER_EXPORT_PATH" \
            && ss -lnt "sport = :${NFS_PORT}" 2>/dev/null | grep -q ":${NFS_PORT}" \
            && ss -lun "sport = :69" 2>/dev/null | grep -q ":69"; then
            ready=1
            break
        fi
        sleep 1
    done

    if [ "$ready" != "1" ]; then
        docker logs --tail 60 "$NFS_CONTAINER_NAME" >&2 || true
        docker logs --tail 60 "$TFTP_CONTAINER_NAME" >&2 || true
        die "netboot containers failed to become ready"
    fi

    log "Netboot server containers are running: $NFS_CONTAINER_NAME, $TFTP_CONTAINER_NAME"
    log "  TFTP server (UDP/69):       $NETBOOT_SERVER_IP (network_mode=host)"
    log "  NFS rootfs:                 nfsroot=${NETBOOT_SERVER_IP}:${CONTAINER_EXPORT_PATH},nfsvers=3,proto=tcp,port=${NFS_PORT},mountport=${MOUNTD_PORT},mountproto=tcp,nolock,addr=${NETBOOT_SERVER_IP}"
    log ""
    log "Next steps:"
    log "  1. One-time install onto live SD card (backs up /boot/boot.scr -> /boot/boot.scr.sd):"
    log "       make netboot-install-sd TARGET=sunrise@<board-ip>"
    log "     Or copy SD ext4 rootfs /boot/boot.scr.sd + /boot/boot.scr using a card reader (source files in $NETBOOT_DIR)."
    log "  2. After each 'make kernel', update server in seconds with (then reboot the board):"
    log "       make netboot-sync [KERNEL_OUT=/path/to/kernel-out]"
    log "  3. Pure no-SD test from U-Boot prompt:"
    log "       dhcp; setenv serverip ${NETBOOT_SERVER_IP}; tftp \${scriptaddr} boot.scr; source \${scriptaddr}"
}

do_down() {
    require_cmd docker
    local name found=0
    for name in "$NFS_CONTAINER_NAME" "$TFTP_CONTAINER_NAME"; do
        if container_exists "$name"; then
            log "Stopping and removing container: $name"
            docker stop -t 20 "$name" >/dev/null
            docker rm "$name" >/dev/null
            found=1
        fi
    done
    if [ "$found" = "1" ]; then
        log "Containers removed (NFS exports unexported by container cleanup)."
    else
        log "Netboot containers are not present."
    fi
}

do_status() {
    require_cmd docker
    local filter_name
    filter_name="$(printf '%s' "$NETBOOT_CONTAINER" | sed 's/[][\.^$*+?(){}|\\]/\\&/g')"
    docker ps -a --filter "name=^/${filter_name}-(nfs|tftp)$" --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}'
    if container_exists "$NFS_CONTAINER_NAME" \
        && [ "$(docker inspect -f '{{.State.Running}}' "$NFS_CONTAINER_NAME" 2>/dev/null || true)" = "true" ]; then
        docker exec "$NFS_CONTAINER_NAME" exportfs -v || true
    fi
    [ -f "$NETBOOT_DIR/boot.cmd" ] && { grep -E 'netboot_nfsroot|setenv serverip|setenv bootargs' "$NETBOOT_DIR/boot.cmd" || true; }
}

do_install_sd() {
    local action="$1"
    local src_scr="$NETBOOT_TFTP_DIR/boot.scr"
    local src_cmd="$NETBOOT_DIR/boot.cmd"
    [ -s "$src_scr" ] || die "missing $src_scr (run 'make netboot-sync' first)"

    if [ -n "$SD_ROOT" ]; then
        require_root
        [ -d "$SD_ROOT/boot" ] || die "SD_ROOT does not look like ext4 rootfs (no boot/ dir): $SD_ROOT"
        if [ "$action" = "restore-sd" ]; then
            [ -f "$SD_ROOT/boot/boot.scr.sd" ] || die "missing $SD_ROOT/boot/boot.scr.sd"
            cp -a "$SD_ROOT/boot/boot.scr.sd" "$SD_ROOT/boot/boot.scr"
            sync
            log "Restored $SD_ROOT/boot/boot.scr from boot.scr.sd"
        else
            if [ ! -f "$SD_ROOT/boot/boot.scr.sd" ]; then
                [ -f "$SD_ROOT/boot/boot.scr" ] || die "missing $SD_ROOT/boot/boot.scr to back up"
                cp -a "$SD_ROOT/boot/boot.scr" "$SD_ROOT/boot/boot.scr.sd"
            fi
            install -o root -g root -m 0644 "$src_scr" "$SD_ROOT/boot/boot.scr"
            install -o root -g root -m 0644 "$src_cmd" "$SD_ROOT/boot/boot.netboot.cmd"
            sync
            log "Installed netboot boot.scr into $SD_ROOT/boot (backup at $SD_ROOT/boot/boot.scr.sd)"
        fi
        return
    fi

    [ -n "$TARGET" ] || die "set TARGET=sunrise@<board-ip> or SD_ROOT=<mounted-sd-root>"
    # Board IPs are reused across reflashes; never fail on stale host keys in user known_hosts.
    local ssh_opts=(-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=10)
    run_ssh() {
        # shellcheck disable=SC2029
        if [ -n "${BOARD_PASS:-}" ] && command -v sshpass >/dev/null 2>&1; then
            sshpass -p "$BOARD_PASS" ssh "${ssh_opts[@]}" "$TARGET" "$@"
        else
            ssh "${ssh_opts[@]}" "$TARGET" "$@"
        fi
    }
    run_scp() {
        if [ -n "${BOARD_PASS:-}" ] && command -v sshpass >/dev/null 2>&1; then
            sshpass -p "$BOARD_PASS" scp "${ssh_opts[@]}" "$@"
        else
            scp "${ssh_opts[@]}" "$@"
        fi
    }

    if [ "$action" = "restore-sd" ]; then
        log "Restoring original SD boot.scr from boot.scr.sd on board $TARGET"
    else
        log "Installing netboot boot.scr onto SD card on board $TARGET"
        run_scp "$src_scr" "${TARGET}:/tmp/rdk-netboot-boot.scr"
        run_scp "$src_cmd" "${TARGET}:/tmp/rdk-netboot-boot.cmd"
    fi

    # shellcheck disable=SC2016
    run_ssh 'bash -s -- '"$action" <<'REMOTE_SD_EOF'
set -euo pipefail
ACTION="$1"
TMP_SCR=/tmp/rdk-netboot-boot.scr
TMP_CMD=/tmp/rdk-netboot-boot.cmd
MNT=""
cleanup() {
    if [ -n "$MNT" ] && mountpoint -q "$MNT"; then
        sudo umount "$MNT" || true
    fi
    [ -z "$MNT" ] || sudo rmdir "$MNT" 2>/dev/null || true
    rm -f "$TMP_SCR" "$TMP_CMD"
}
trap cleanup EXIT

ROOT_FS="$(findmnt -n -o FSTYPE /)"
if [ "$ROOT_FS" = "nfs" ] || [ "$ROOT_FS" = "nfs4" ]; then
    SD_DEV="$(sudo findfs LABEL=rootfs)"
    [ -b "$SD_DEV" ] || { echo "ERROR: SD rootfs LABEL=rootfs not found" >&2; exit 1; }
    MNT="$(mktemp -d /tmp/sd-boot.XXXXXX)"
    sudo mount -o rw "$SD_DEV" "$MNT"
    DST="$MNT/boot"
else
    DST=/boot
fi

[ -d "$DST" ] || { echo "ERROR: missing $DST" >&2; exit 1; }
if [ "$ACTION" = "restore-sd" ]; then
    [ -f "$DST/boot.scr.sd" ] || { echo "ERROR: $DST/boot.scr.sd missing" >&2; exit 1; }
    sudo cp -a "$DST/boot.scr.sd" "$DST/boot.scr"
    sync
    echo "Restored SD boot.scr:"
else
    [ -f "$DST/boot.scr" ] || { echo "ERROR: $DST/boot.scr missing" >&2; exit 1; }
    [ -f "$DST/boot.scr.sd" ] || sudo cp -a "$DST/boot.scr" "$DST/boot.scr.sd"
    sudo install -o root -g root -m 0644 "$TMP_SCR" "$DST/boot.scr"
    sudo install -o root -g root -m 0644 "$TMP_CMD" "$DST/boot.netboot.cmd"
    sync
    echo "Installed netboot script onto SD:"
fi
ls -la "$DST/boot.scr" "$DST/boot.scr.sd"
REMOTE_SD_EOF

    if [ "$action" = "restore-sd" ]; then
        log "Restored SD card boot.scr. Reboot to boot back from SD rootfs."
    else
        log "Installed netboot script onto SD card (backup at SD /boot/boot.scr.sd)."
        log "To revert permanently: make netboot-restore-sd TARGET=<user@ip> (then reboot)"
    fi
}

case "$MODE" in
    sync)        do_sync ;;
    up|start)    do_up ;;
    down|stop)   do_down ;;
    status)      do_status ;;
    install-sd)  do_install_sd install ;;
    restore-sd)  do_install_sd restore-sd ;;
    *) die "unknown netboot action '$MODE' (expected: up, sync, down, status, install-sd, restore-sd)" ;;
esac
