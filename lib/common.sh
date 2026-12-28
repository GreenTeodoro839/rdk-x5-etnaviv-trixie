#!/usr/bin/env bash

log() { printf '==> [%s] %s\n' "$(date '+%H:%M:%S')" "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
require_root() { [ "$(id -u)" -eq 0 ] || die "must be run as root (use sudo)"; }
require_cmd() { local c; for c in "$@"; do command -v "$c" >/dev/null 2>&1 || die "required command not found: $c"; done; }
validate_rootfs_path() { case "${1:-}" in ""|"/"|"/mnt"|"/home"|"/tmp"|"/var"|"/usr"|"/etc"|"/opt"|"/root"|"/boot") die "refusing unsafe ROOTFS='${1:-}'" ;; esac; }

load_versions() {
    local versions_file="${REPO_ROOT:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)}/configs/versions.env"
    local key value
    [ -f "$versions_file" ] || die "versions file not found: $versions_file"
    while IFS='=' read -r key value || [ -n "$key" ]; do
        case "$key" in
            DEBIAN_SUITE|TARGET_ARCH|MESA_VERSION|WAYLAND_PROTOCOLS_VERSION|HOBOT_DNN_VERSION \
            |PYTHON310_VERSION|PYTHON310_RELEASE)
                if [ -z "${!key:-}" ]; then
                    printf -v "$key" '%s' "$value"
                fi
                ;;
        esac
    done < "$versions_file"
    export DEBIAN_SUITE TARGET_ARCH MESA_VERSION WAYLAND_PROTOCOLS_VERSION HOBOT_DNN_VERSION \
        PYTHON310_VERSION PYTHON310_RELEASE
}

json_get() {
    local file="$1" key="$2"
    python3 - "$file" "$key" <<'PY'
import json
import sys

path, key = sys.argv[1], sys.argv[2]
try:
    with open(path, encoding="utf-8") as fh:
        data = json.load(fh)
except (OSError, ValueError) as exc:
    print(f"json_get: cannot parse {path}: {exc}", file=sys.stderr)
    sys.exit(1)
if not isinstance(data, dict) or key not in data:
    print(f"json_get: key '{key}' missing from {path}", file=sys.stderr)
    sys.exit(1)
value = data[key]
if isinstance(value, list):
    print(" ".join(str(item) for item in value))
elif isinstance(value, (str, int, float)) and not isinstance(value, bool):
    print(value)
else:
    print(f"json_get: unsupported value for key '{key}' in {path}", file=sys.stderr)
    sys.exit(1)
PY
}
