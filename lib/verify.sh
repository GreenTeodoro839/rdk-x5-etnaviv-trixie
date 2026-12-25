#!/usr/bin/env bash

dpkg_status_field() {
    local pkg="$1" field="$2"
    awk -v pkg="$pkg" -v fld="$field" '
        /^$/ { in_pkg=0; next }
        $1 == "Package:" && $2 == pkg { in_pkg=1; next }
        in_pkg && index($0, fld ":") == 1 { sub(/^[^:]*:[ \t]*/, ""); print; exit }
    ' "$MNT/var/lib/dpkg/status"
}

dpkg_is_installed() {
    [ "$(dpkg_status_field "$1" Status)" = "install ok installed" ]
}

check_overlay_matches() {
    local overlay_dir="$1" f rel
    [ -d "$overlay_dir" ] || return 0
    while IFS= read -r -d '' f; do
        rel="${f#"$overlay_dir"/}"
        cmp -s "$MNT/$rel" "$overlay_dir/$rel" \
            || die "overlay file mismatch at /$rel (image vs $overlay_dir/$rel)"
    done < <(find "$overlay_dir" -type f -print0)
}

check_service_enabled() {
    local rel_symlink="$1" expected="${2:-}" target
    [ -L "$MNT/etc/systemd/system/$rel_symlink" ] \
        || die "service symlink /etc/systemd/system/$rel_symlink is missing (not enabled)"
    if [ -n "$expected" ]; then
        target="$(readlink "$MNT/etc/systemd/system/$rel_symlink")"
        case "$target" in
            *"$expected"*) ;;
            *) die "/etc/systemd/system/$rel_symlink points to '$target', expected '*$expected*'" ;;
        esac
    fi
}

check_service_masked() {
    local unit="$1"
    [ -L "$MNT/etc/systemd/system/$unit" ] \
        || die "unit /etc/systemd/system/$unit is not masked (not a symlink)"
    [ "$(readlink "$MNT/etc/systemd/system/$unit")" = /dev/null ] \
        || die "unit /etc/systemd/system/$unit is not masked to /dev/null"
}
