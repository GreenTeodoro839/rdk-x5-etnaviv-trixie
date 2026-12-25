#!/usr/bin/env bash

log() { printf '==> [%s] %s\n' "$(date '+%H:%M:%S')" "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
require_root() { [ "$(id -u)" -eq 0 ] || die "must be run as root (use sudo)"; }
require_cmd() { local c; for c in "$@"; do command -v "$c" >/dev/null 2>&1 || die "required command not found: $c"; done; }
validate_rootfs_path() { case "${1:-}" in ""|"/"|"/mnt"|"/home"|"/tmp"|"/var"|"/usr"|"/etc"|"/opt"|"/root"|"/boot") die "refusing unsafe ROOTFS='${1:-}'" ;; esac; }
