# RDK X5 desktop packaging (`labwc` + Xfce 4.20 + `wayvnc` + `greetd`)

Templates and scripts for the optional Wayland desktop image (`DESKTOP=1`,
the default). `scripts/build-trixie-rootfs.sh` installs them — every file
here maps to exactly one destination in the rootfs:

| Repository file | Destination (owner) |
| --- | --- |
| `rdk-desktop.default` | `/etc/default/rdk-desktop` (root) — mode/output/VNC knobs |
| `bin/rdk-desktop-session` | `/usr/local/bin/rdk-desktop-session` (root) — session launcher: DRM/headless backend selection, seat handling, env exports, execs `labwc` |
| `bin/rdk-vnc` | `/usr/local/bin/rdk-vnc` (root) — `wayvnc` control CLI (start/stop/status/passwd/…) |
| `labwc/rc.xml` | `/etc/xdg/labwc/` + seeded `~/.config/labwc/` |
| `labwc/menu.xml` | `/etc/xdg/labwc/` + seeded `~/.config/labwc/` |
| `labwc/environment` | `/etc/xdg/labwc/` + seeded `~/.config/labwc/` (incl. `LABWC_FALLBACK_OUTPUT=NOOP-fallback`) |
| `labwc/autostart` | `/etc/xdg/labwc/` + seeded `~/.config/labwc/` — wlr-randr mode, swaybg, xfce4-panel, nm-applet, lxpolkit, `rdk-vnc start` |
| `xfce4/xfce4-panel.xml` | `/etc/xdg/xfce4/xfconf/xfce-perchannel-xml/` + seeded `~/.config/xfce4/xfconf/xfce-perchannel-xml/` — full first-boot panel layout |
| `xfce4/gtk-3.0-settings.ini` | seeded `~/.config/gtk-3.0/settings.ini` |
| `chromium/rdk-wayland` | `/etc/chromium.d/rdk-wayland` (root) — Chromium Wayland/GLES/WebGL flags |
| `wayvnc.config` | `/etc/xdg/rdk-desktop/wayvnc.config` (root) — seed for `~/.config/wayvnc/config` |
| `greetd/config.toml` | `/etc/greetd/config.toml` (root) — `vt = 1`, once-per-boot auto-login, `tuigreet` fallback |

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
