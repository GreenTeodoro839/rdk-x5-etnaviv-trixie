#!/usr/bin/env bash

apply_overlay() {
    local src_dir="$1"
    [ -d "$src_dir" ] || die "overlay directory not found: $src_dir"
    rsync -a --no-owner --no-group --chown=root:root "$src_dir/" "$ROOTFS/"
}

read_pkg_list() {
    local file="$1" line
    [ -f "$file" ] || return 0
    while IFS= read -r line || [ -n "$line" ]; do
        line="${line%%#*}"
        line="${line#"${line%%[![:space:]]*}"}"
        line="${line%"${line##*[![:space:]]}"}"
        [ -n "$line" ] && printf '%s\n' "$line"
    done < "$file"
}

apply_services() {
    local file="$1" action unit
    [ -f "$file" ] || return 0
    while read -r action unit || [ -n "${action:-}" ]; do
        case "${action:-}" in
            ""|\#*) continue ;;
        esac
        [ -n "${unit:-}" ] || die "invalid services.list line in $file: '$action ${unit:-}'"
        case "$action" in
            enable)
                in_chroot systemctl enable "$unit"
                ;;
            disable)
                in_chroot systemctl disable "$unit" 2>/dev/null || true
                ;;
            mask)
                in_chroot systemctl disable "$unit" 2>/dev/null || true
                rm -f "$ROOTFS/etc/systemd/system/"*.wants/"$unit"
                in_chroot systemctl mask "$unit" 2>/dev/null \
                    || ln -sfn /dev/null "$ROOTFS/etc/systemd/system/$unit"
                [ "$(readlink -f "$ROOTFS/etc/systemd/system/$unit" 2>/dev/null)" = /dev/null ] \
                    || die "failed to mask $unit"
                ;;
            *)
                die "unknown service action '$action' in $file"
                ;;
        esac
    done < "$file"
}
