# shellcheck shell=sh
# Shared RDK X5 Wayland / DRM / seat environment for rdk-desktop-session and
# rdk-greeter-session. POSIX sh, sourced (not executed) by the session launchers.

RDK_WAYLAND_LOG_TAG="${RDK_WAYLAND_LOG_TAG:-rdk-wayland}"

rdk_wayland_log() {
    printf '[%s] %s\n' "$RDK_WAYLAND_LOG_TAG" "$*" >&2
}

if [ -z "${XDG_RUNTIME_DIR:-}" ]; then
    XDG_RUNTIME_DIR="/run/user/$(id -u)"
    export XDG_RUNTIME_DIR
    if [ ! -d "$XDG_RUNTIME_DIR" ]; then
        mkdir -p "$XDG_RUNTIME_DIR" 2>/dev/null || true
    fi
    chmod 700 "$XDG_RUNTIME_DIR" 2>/dev/null || true
fi

RDK_DESKTOP_MODE=1280x720@60Hz
RDK_DESKTOP_OUTPUT=HDMI-A-1
RDK_HEADLESS_MODE=1280x720@60Hz
if [ -r /etc/default/rdk-desktop ]; then
    # shellcheck source=/dev/null
    . /etc/default/rdk-desktop
fi
export RDK_DESKTOP_MODE RDK_DESKTOP_OUTPUT RDK_HEADLESS_MODE

export XDG_SESSION_TYPE=wayland
export XCURSOR_THEME=PiXtrix
export XCURSOR_SIZE=24
export WLR_RENDERER=gles2
# GC8000L rev 0x6214: avoid same-process TS page-table issues (see docs).
export ETNA_MESA_DEBUG="${ETNA_MESA_DEBUG:-no_ts}"
# Virtual output created by labwc when no physical output exists (wayvnc target).
export LABWC_FALLBACK_OUTPUT=NOOP-fallback

# Under greetd, PAM opens an active logind seat0 session -> leave LIBSEAT_BACKEND
# unset so libseat picks systemd-logind. Otherwise fall back to seatd when running.
if [ -n "${XDG_SESSION_ID:-}" ]; then
    unset LIBSEAT_BACKEND
    rdk_wayland_log "logind session detected (XDG_SESSION_ID=${XDG_SESSION_ID}); using systemd-logind seat"
elif [ -S /run/seatd.sock ]; then
    export LIBSEAT_BACKEND=seatd
    rdk_wayland_log "no logind session; using seatd (/run/seatd.sock)"
else
    unset LIBSEAT_BACKEND
    rdk_wayland_log "WARNING: no logind session and /run/seatd.sock missing; DRM access may fail"
fi

# card0/card1 probe order swaps across boots on split etnaviv + vs-drm: prefer the
# card driving RDK_DESKTOP_OUTPUT, else any connected connector, else headless.
drm_card=""
for pass in 1 2; do
    for conn in /sys/class/drm/card[0-9]*-*; do
        [ -r "$conn/status" ] || continue
        [ "$(cat "$conn/status" 2>/dev/null)" = "connected" ] || continue
        if [ "$pass" = 1 ]; then
            case "${conn##*/}" in
                *-"$RDK_DESKTOP_OUTPUT") ;;
                *) continue ;;
            esac
        fi
        card_name="${conn##*/}"
        drm_card="/dev/dri/${card_name%%-*}"
        break
    done
    if [ -n "$drm_card" ]; then
        break
    fi
done
unset pass conn card_name

if [ -n "$drm_card" ]; then
    unset WLR_BACKENDS WLR_LIBINPUT_NO_DEVICES WLR_RENDER_DRM_DEVICE
    export WLR_DRM_DEVICES="$drm_card"
    rdk_wayland_log "display backend: DRM ($WLR_DRM_DEVICES, connector preference: $RDK_DESKTOP_OUTPUT)"
else
    unset WLR_DRM_DEVICES
    export WLR_BACKENDS=headless
    export WLR_LIBINPUT_NO_DEVICES=1
    # Pin wlroots' headless gles2 renderer to etnaviv's render node.
    for node in /sys/class/drm/renderD[0-9]*; do
        [ -e "$node/device/driver" ] || continue
        if [ "$(readlink -f "$node/device/driver" 2>/dev/null | sed 's|.*/||')" = "etnaviv" ]; then
            export WLR_RENDER_DRM_DEVICE="/dev/dri/${node##*/}"
            break
        fi
    done
    rdk_wayland_log "no connected display found -> HEADLESS backend (GPU: ${WLR_RENDER_DRM_DEVICE:-auto-detected render node})"
    rdk_wayland_log "virtual output NOOP-fallback at $RDK_HEADLESS_MODE"
fi
unset drm_card
