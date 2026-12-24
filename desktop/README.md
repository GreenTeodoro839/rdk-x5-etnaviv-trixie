# RDK X5 desktop packaging (`labwc` + Xfce 4.20 + `wayvnc` + `greetd`)

Templates and scripts for the optional Wayland desktop image (`DESKTOP=1`,
the default). `scripts/build-trixie-rootfs.sh` installs them — every file
here maps to exactly one destination in the rootfs:

| Repository file | Destination (owner) |
| --- | --- |
| `rdk-desktop.default` | `/etc/default/rdk-desktop` (root) — mode/output/VNC knobs |
| `bin/rdk-desktop-session` | `/usr/local/bin/rdk-desktop-session` (root) — session launcher: DRM/headless backend selection, seat handling, env exports, execs `labwc` |
| `bin/rdk-vnc` | `/usr/local/bin/rdk-vnc` (root) — `wayvnc` control CLI (start/stop/status/passwd/…) with a supervisor that restarts `wayvnc` after HDMI hotplug |
| `labwc/rc.xml` | `/etc/xdg/labwc/` + seeded `~/.config/labwc/` |
| `labwc/menu.xml` | `/etc/xdg/labwc/` + seeded `~/.config/labwc/` |
| `labwc/environment` | `/etc/xdg/labwc/` + seeded `~/.config/labwc/` (incl. `LABWC_FALLBACK_OUTPUT=NOOP-fallback`) |
| `labwc/autostart` | `/etc/xdg/labwc/` + seeded `~/.config/labwc/` — wlr-randr initial mode, kanshi hotplug persistence, swaybg, xfce4-panel, nm-applet, lxpolkit, `rdk-vnc start` |
| `xfce4/xfce4-panel.xml` | `/etc/xdg/xfce4/xfconf/xfce-perchannel-xml/` + seeded `~/.config/xfce4/xfconf/xfce-perchannel-xml/` — full first-boot panel layout |
| `xfce4/gtk-3.0-settings.ini` | seeded `~/.config/gtk-3.0/settings.ini` |
| `chromium/rdk-wayland` | `/etc/chromium.d/rdk-wayland` (root) — Chromium Wayland/GLES/WebGL flags |
| `wayvnc.config` | `/etc/xdg/rdk-desktop/wayvnc.config` (root) — seed for `~/.config/wayvnc/config` |
| `greetd/config.toml` | `/etc/greetd/config.toml` (root) — `vt = 1`, once-per-boot auto-login, `tuigreet` fallback |
| `polkit/50-rdk-networkmanager.rules` | `/etc/polkit-1/rules.d/50-rdk-networkmanager.rules` (root) — allows `netdev`/`sudo` members all `org.freedesktop.NetworkManager.*` actions |

Seeding into `/home/sunrise/.config` is **non-destructive** (existing user
config is never overwritten on rebuilds); system files under `/etc` and
`/usr/local` are always refreshed from this directory.

With `DESKTOP=1` the build also enables `greetd.service` and masks
`getty@tty1.service` (greetd owns VT1).

## Design notes (verified against Debian 13/trixie package versions)

- **Split DRM**: `/dev/dri/card0|1` probe order swaps across boots; the
  session launcher scans `/sys/class/drm/card*/card*-*/status` and exports
  `WLR_DRM_DEVICES` for the card driving the connected connector
  (preferring `RDK_DESKTOP_OUTPUT`).
- **Headless boot (VNC without HDMI)**: when no connector is connected the
  launcher sets `WLR_BACKENDS=headless` + `WLR_LIBINPUT_NO_DEVICES=1`; labwc
  0.8.3 then creates the `LABWC_FALLBACK_OUTPUT=NOOP-fallback` virtual
  output (wlroots' gles2 renderer still opens the etnaviv render node for
  GPU acceleration), which the autostart sizes to `RDK_HEADLESS_MODE` and
  wayvnc captures. The `NOOP-` prefix additionally lets wayvnc resize the
  output to the VNC client's resolution.
- **Display bandwidth**: default `1280x720@60Hz` (0-underflow verified);
  `1920x1080@60Hz` can underflow on `dc8000Nano` under heavy GPU load, so
  switch via `/etc/default/rdk-desktop` (`1920x1080@30Hz` or `native`).
- **Seats**: under greetd the PAM/logind seat0 session is active, so libseat
  uses systemd-logind; the launcher only forces `LIBSEAT_BACKEND=seatd`
  when there is no logind session (sunrise is in the `seatd` group).
- **VNC auth**: `rdk-vnc start` seeds `~/.config/wayvnc/config` and
  generates the RSA-AES key (`openssl genrsa -traditional`, PKCS#1 — the
  only format neatvnc 0.9.1 accepts) plus a self-signed TLS certificate, so
  TigerVNC/RealVNC/Remmina/macOS Screen Sharing clients all work
  (`relax_encryption=true` enables the Apple DH type).
- **GLX**: labwc keeps XWayland persistent; the Mesa 26.3.3 overlay
  provides `libGLX_mesa.so.0` (`-Dglx=dri`), so X11/GLX apps run through
  XWayland with hardware GL.

## First-boot / hotplug fixes (all verified by `scripts/verify-image.sh`)

- **HDMI hotplug mode persistence (kanshi)**: hotplug makes labwc destroy
  and re-create the DRM output at the monitor's *preferred* mode (typically
  1080p60, which underflows `dc8000Nano` under GPU load). The labwc
  autostart generates `$XDG_RUNTIME_DIR/rdk-kanshi.config` (a user-created
  `~/.config/kanshi/config` always wins) with a `desktop` profile that pins
  `RDK_DESKTOP_MODE` on `RDK_DESKTOP_OUTPUT` (plus a profile `exec
  wlr-randr` so the mode is re-applied on every hotplug) and a `headless`
  profile that sizes `NOOP-fallback` with `mode --custom
  $RDK_HEADLESS_MODE`; kanshi runs guarded against duplicate instances.
  `RDK_DESKTOP_MODE`/`RDK_HEADLESS_MODE` are validated as `WxH[@refresh]`
  (or `native`) — malformed values fall back to `native`/`enable` instead
  of ever reaching the generated config. The initial `wlr-randr` call at
  session start is kept so the mode applies immediately, before kanshi
  connects.
- **`rdk-vnc` supervisor recovery**: `rdk-vnc start` now launches `wayvnc`
  under a detached supervisor (internal `__supervise` loop) that restarts
  it when an HDMI hotplug output destroy/recreate kills it — 1s backoff
  doubling up to 5s, reset after a run stays up ≥ 10s. The supervisor
  records the Wayland socket's inode and exits by itself when the
  compositor session ends or restarts on a new socket (a stale supervisor
  from a previous session is also stopped by the next `start`).
  `rdk-vnc stop` stops the supervisor first (no restart race) and then
  `wayvnc`; `status` shows both PIDs as `(pid N, supervisor M)`.
- **GTK3 SVG icons (`librsvg2-common`)**: the desktop package set includes
  `librsvg2-common` for the gdk-pixbuf SVG loader (`libpixbufloader_svg.so`
  + `image/svg+xml` in `loaders.cache`) — without it, `--no-install-recommends`
  omits the loader and many Xfce panel/menu icons render as broken images
  ("Unrecognized image file format").
- **NetworkManager polkit rule**: `polkit/50-rdk-networkmanager.rules`
  grants `polkit.Result.YES` for `org.freedesktop.NetworkManager.*` actions
  to `netdev`/`sudo` members, so nm-applet's boot-time Wi-Fi scan no longer
  pops an lxpolkit "System policy prevents Wi-Fi scans" password dialog.
- **Recursive `~/.config` ownership**: `install -d` only chowns the leaf
  directory, which left intermediates like `~/.config/xfce4` and
  `~/.config/xfce4/xfconf` root-owned — xfconfd/`xfce4-panel` then
  segfaulted on first boot. The build now `chown -R`s `/home/sunrise/.config`
  (and `.local` when present) after seeding the user files.
