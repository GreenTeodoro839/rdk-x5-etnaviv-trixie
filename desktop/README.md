# RDK X5 desktop packaging (`labwc 0.20.2` + Raspberry Pi Wayland shell + `wayvnc` + `greetd`)

Templates and scripts for the optional Wayland desktop image (`DESKTOP=1`,
the default). The desktop shell is the Raspberry Pi OS (Trixie) Wayland
desktop stack from `archive.raspberrypi.com` (`labwc 0.20.2`, `wf-panel-pi`,
`pcmanfm-pi`, `PiXtrix` theme/icons/cursors, `xsettingsd`, `pipanel`/`rpcc`
appearance settings, `pishutdown`), **with zero Xfce components**.

`scripts/build-trixie-rootfs.sh` installs them — every file here maps to a
destination in the rootfs:

| Repository file | Destination (owner) |
| --- | --- |
| `rdk-desktop.default` | `/etc/default/rdk-desktop` (root) — mode/output/VNC knobs |
| `bin/rdk-desktop-session` | `/usr/local/bin/rdk-desktop-session` (root) — session launcher: DRM/headless backend selection, seat handling, env exports (`XDG_CURRENT_DESKTOP=LXDE`, `XDG_MENU_PREFIX=lxde-`, `XCURSOR_THEME=PiXtrix`), execs `labwc` |
| `bin/rdk-vnc` | `/usr/local/bin/rdk-vnc` (root) — `wayvnc` control CLI (start/stop/status/passwd/…) with a supervisor that restarts `wayvnc` after HDMI hotplug |
| `labwc/rc.xml` | `/etc/xdg/labwc/` + seeded `~/.config/labwc/` — `<openbox_config xmlns="http://openbox.org/3.4/rc">` root (required by `librpcc_pipanel.so`'s XPath `/o:openbox_config/o:theme`; labwc 0.20.2 accepts both roots), PiXtrix theme (`cornerRadius 0`, `Nunito Sans` 11 Light), windowSwitcher icon+title, Root Left Press no-op / Right Press `root-menu`, `Super_L` smenu, terminal/file-manager/audio/Print keybinds |
| `rpcc-about/rdk-rpcc-about.c` | cross-compiled at build time to `/usr/lib/aarch64-linux-gnu/rpcc/librpcc_about.so` (upstream binary diverted to `librpcc_about.so.rpi` under `/usr/lib/aarch64-linux-gnu/rpcc-diverted/` (outside `/usr/lib/aarch64-linux-gnu/rpcc/`, because `rpcc` loads every file in its plugin directory) via `dpkg-divert --package rdk-x5-desktop --add --rename`) — BSD-3-Clause RDK X5 Control Centre About tab reading `/sys/firmware/devicetree/base/model`, `/sys/class/socinfo/{ddr_size,ddr_type,ddr_freq,soc_name,board_id,soc_uid}`, `/etc/machine-id`, `/etc/rdk-x5-build-manifest.txt` and apt history; no compiled `.so` is committed to git |
| `labwc/menu.xml` | `/etc/xdg/labwc/` + seeded `~/.config/labwc/` — root menu (Terminal, Chromium, File Manager, Geany, pavucontrol, Appearance via `rpcc desktop`, VNC Status, Reconfigure, `pishutdown`) |
| `labwc/environment` | `/etc/xdg/labwc/` + seeded `~/.config/labwc/` (`LABWC_FALLBACK_OUTPUT=NOOP-fallback`, `XCURSOR_THEME=PiXtrix`, `XCURSOR_SIZE=24`, `XDG_MENU_PREFIX=lxde-`) |
| `labwc/autostart` | `/etc/xdg/labwc/` + seeded `~/.config/labwc/` (0755, POSIX `sh`) — wlr-randr initial mode, kanshi hotplug persistence, `xsettingsd`, supervised `pcmanfm --desktop` (swaybg fallback only if `pcmanfm` missing), supervised `wf-panel-pi`, `lxpolkit`, `rdk-vnc start` |
| `wf-panel-pi/wf-panel-pi.ini` | `/etc/xdg/wf-panel-pi/` + seeded `~/.config/wf-panel-pi/wf-panel-pi.ini` — panel widget layout (`smenu`, `launchers`, `window-list`, `tray`, `ejecter`, `bluetooth`, `netman`, `volumepulse`, `clock`; `wfplug-cpu` stays installed as an optional plugin) |
| `pcmanfm/pcmanfm.conf`, `pcmanfm/desktop-items-0.conf` | `/etc/xdg/pcmanfm/default/` + seeded `~/.config/pcmanfm/default/` — wallpaper `sunrise.jpg` (`crop`), `Nunito Sans Light 11` desktop font, trash/mounts icons, `lxterminal` terminal, `show_wm_menu=0` |
| `gtk/gtk-3.0-settings.ini` | `/etc/gtk-3.0/settings.ini` + seeded `~/.config/gtk-3.0/settings.ini` — PiXtrix theme/icons/cursor |
| `xsettingsd/xsettingsd.conf` | `/etc/xsettingsd/xsettingsd.conf` + seeded `~/.config/xsettingsd/xsettingsd.conf` |
| `glib-schemas/10_rdk-desktop.gschema.override` | `/usr/share/glib-2.0/schemas/` + `glib-compile-schemas` run in chroot — `org.gnome.desktop.interface` PiXtrix defaults for GTK4/libadwaita-ish apps |
| `apt/raspberrypi-archive-keyring.gpg` (+ `.asc` source) | `/usr/share/keyrings/raspberrypi-archive-keyring.gpg` — RPi archive key (`CF8A 1AF5 02A2 AA2D 763B AE7E 82B1 2992 7FA3 303E`), `DESKTOP=1` only |
| `apt/raspi.sources` | `/etc/apt/sources.list.d/raspi.sources` — DEB822 `https://archive.raspberrypi.com/debian/` `trixie/main` `arm64`, `Signed-By` pinned |
| `apt/20-raspberrypi` | `/etc/apt/preferences.d/20-raspberrypi` — default `Pin-Priority: -1`, allowlist `990` |
| `apt/11-wayland-backports` | `/etc/apt/preferences.d/11-wayland-backports` — `libwayland-{client0,server0,cursor0,egl1}` at `990` from Debian `trixie-backports` |
| `apt/99rpi-gpgv` | `/etc/apt/apt.conf.d/99rpi-gpgv` — `APT::Key::GPGVCommand "/usr/bin/gpgv";` (see below) |
| `chromium/rdk-wayland` | `/etc/chromium.d/rdk-wayland` (root) — Chromium Wayland/GLES/WebGL flags |
| `wayvnc.config` | `/etc/xdg/rdk-desktop/wayvnc.config` (root) — seed for `~/.config/wayvnc/config` |
| `greetd/config.toml` | `/etc/greetd/config.toml` (root) — `vt = 1`, once-per-boot auto-login, `tuigreet` fallback |
| `polkit/50-rdk-networkmanager.rules` | `/etc/polkit-1/rules.d/50-rdk-networkmanager.rules` (root) — allows `netdev`/`sudo` members all `org.freedesktop.NetworkManager.*` actions |

Seeding into `/home/sunrise/.config` is **non-destructive** (existing user
config is never overwritten on rebuilds) with one explicit migration: if a
reused rootfs still has an old Xfce seed (`xfce4-panel` in
`~/.config/labwc/autostart` or `gtk-theme-name=Adwaita` in
`~/.config/gtk-3.0/settings.ini`), those stale `labwc/*` and `settings.ini`
files are removed once so fresh RPi templates are seeded. Existing user
`~/.config/labwc/rc.xml` files that still have a `<labwc_config>` root have only
the opening/closing root tags replaced in place with `<openbox_config
xmlns="http://openbox.org/3.4/rc">` / `</openbox_config>`, preserving all user
keybind/theme edits. The build also
purges installed legacy Xfce packages (`dpkg-query` filter + `apt-get purge`
+ `autoremove --purge`) and deletes `/etc/xdg/xfce4` and
`~/.config/xfce4`. System files under `/etc` and `/usr/local` are always
refreshed from this directory.

With `DESKTOP=1` the build also enables `greetd.service` and masks
`getty@tty1.service` (greetd owns VT1). With `DESKTOP=0` all Raspberry Pi apt
source/pin/key files are removed before `apt-get update`, keeping the minimal
rootfs 100% pure Debian Trixie.

## APT pinning and package-name traps (verified via real `apt-get -s` arm64 resolution)

- **Default deny on RPi origin**: `20-raspberrypi` sets `Package: *` /
  `Pin: origin archive.raspberrypi.com` / `Pin-Priority: -1`, so only packages
  in the `Pin-Priority: 990` allowlists can come from RPi. Mesa (`26.1.6`
  trixie-backports, or the local Mesa 26.3.3 overlay at pin 1001),
  `chromium*`, `raspi-config`, `rpd-common` and **`wayvnc`** are never pulled
  from RPi — `wayvnc` stays Debian `0.9.1-1` (RPi `wayvnc 0.10.2` pulls
  `raspi-config`).
- **`libwayland*` from Debian backports**: `libwlroots-0.20` requires
  `libwayland-server0 >= 1.24` while Debian Trixie main ships `1.23.1` and
  `trixie-backports` ships `1.26.0`. `11-wayland-backports` pins only the
  four `libwayland*` binary packages to `trixie-backports` at `990`.
- **`gpgv` instead of Sequoia `sqv`**: Debian Trixie's default `sqv` rejects
  the RPi signing key's legacy SHA-1 self-signature binding under its
  post-2026-02-01 policy. `/etc/apt/apt.conf.d/99rpi-gpgv` points APT's
  `GPGVCommand` at `/usr/bin/gpgv` (explicitly installed in `DESKTOP_PKGS`),
  which verifies the RPi InRelease signatures cleanly with full `Signed-By`
  keyring verification (no `AllowInsecure` anywhere).
- **`pcmanfm-pi` vs `pcmanfm`**: `pcmanfm-pi` ships `/usr/bin/pcmanfm` and
  `pcmanfm.desktop` and `Breaks`/`Replaces` Debian's `pcmanfm` package
  **without `Provides`**. Only `pcmanfm-pi` is in `DESKTOP_PKGS`; requesting
  `pcmanfm` too causes apt to try to remove `pcmanfm-pi`.
- **`pipanel` has no `pipanel` binary**: it installs the `rpcc` plugin
  `/usr/lib/aarch64-linux-gnu/rpcc/librpcc_pipanel.so`. Both `pipanel` and
  `rpcc` are installed; the Appearance menu entry and pcmanfm `prefs_app` run
  `rpcc desktop`.
- **`menu-cached` path**: shipped by `libmenu-cache-bin` at
  `/usr/lib/menu-cache/menu-cached` (not `/usr/bin`).

## Design notes (preserved RDK X5 specifics)

- **Split DRM**: `/dev/dri/card0|1` probe order swaps across boots; the
  session launcher scans `/sys/class/drm/card*/card*-*/status` and exports
  `WLR_DRM_DEVICES` for the card driving the connected connector
  (preferring `RDK_DESKTOP_OUTPUT`).
- **Headless boot (VNC without HDMI)**: when no connector is connected the
  launcher sets `WLR_BACKENDS=headless` + `WLR_LIBINPUT_NO_DEVICES=1`; labwc
  0.20.2 then creates the `LABWC_FALLBACK_OUTPUT=NOOP-fallback` virtual
  output (wlroots' `WLR_RENDERER=gles2` renderer still opens the etnaviv
  render node for GPU acceleration, with `ETNA_MESA_DEBUG=no_ts`), which the
  autostart sizes to `RDK_HEADLESS_MODE` and wayvnc captures. The `NOOP-`
  prefix additionally lets wayvnc resize the output to the VNC client's
  resolution.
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
- **GLX**: labwc keeps XWayland persistent (`xwaylandPersistence yes`); the
  Mesa 26.3.3 overlay provides `libGLX_mesa.so.0` (`-Dglx=dri`), so X11/GLX
  apps run through XWayland with hardware GL.

## Desktop session supervision & hotplug behaviour (verified by `scripts/verify-image.sh`)

- **Compositor-bound supervision**: `autostart` is pure POSIX `sh`. It
  captures `LABWC_PID` once at top level and runs `pcmanfm --desktop` (with
  `GLIBC_TUNABLES=glibc.malloc.mmap_threshold=131072:glibc.malloc.trim_threshold=131072:glibc.malloc.tcache_count=0`
  and `mkdir -p ~/Desktop`) and `wf-panel-pi` under background respawn loops
  (2s restart backoff) that exit as soon as that `labwc` process exits, so
  supervisors never outlive the session. `pgrep -u "$(id -u)" -x` guards
  prevent duplicate instances on manual re-runs; `swaybg` is only used as a
  fallback when `pcmanfm` is absent. `xsettingsd` is started with the user
  `~/.config/xsettingsd/xsettingsd.conf` or `/etc/xsettingsd/xsettingsd.conf`,
  and `lxpolkit` runs as the GTK polkit agent.
- **HDMI hotplug mode persistence (kanshi)**: hotplug makes labwc destroy
  and re-create the DRM output at the monitor's *preferred* mode (typically
  1080p60, which underflows `dc8000Nano` under GPU load). The labwc
  autostart generates `$XDG_RUNTIME_DIR/rdk-kanshi.config` (a user-created
  `~/.config/kanshi/config` always wins) with a `desktop` profile pinning
  `RDK_DESKTOP_MODE` on `RDK_DESKTOP_OUTPUT` and a `headless` profile sizing
  `NOOP-fallback`; `RDK_DESKTOP_MODE`/`RDK_HEADLESS_MODE` are validated as
  `WxH[@refresh]` (or `native`) before reaching kanshi or `wlr-randr`.
- **`rdk-vnc` supervisor recovery**: `rdk-vnc start` launches `wayvnc` under
  a detached supervisor that restarts it after HDMI hotplug kills it (1s
  backoff doubling up to 5s, reset after ≥10s uptime) and exits when the
  compositor socket disappears or changes.
- **GTK3 SVG icons (`librsvg2-common`)**: provides the gdk-pixbuf SVG loader
  (`libpixbufloader_svg.so` + `image/svg+xml` in `loaders.cache`) so PiXtrix
  SVG icons render in menus and panel widgets.
- **NetworkManager polkit rule**: `polkit/50-rdk-networkmanager.rules`
  grants `polkit.Result.YES` for `org.freedesktop.NetworkManager.*` actions
  to `netdev`/`sudo` members, so `wfplug-netman`'s boot-time Wi-Fi scan does
  not pop an `lxpolkit` password dialog.
- **Recursive `~/.config` ownership**: the build `chown -R`s
  `/home/sunrise/.config` (and `.local` when present, plus `~/Desktop`) to
  `sunrise:sunrise` after seeding so no root-owned intermediate directory can
  break user session daemons on first boot. `scripts/verify-image.sh` checks
  ownership recursively along with binary/plugin presence, dpkg versions,
  Xfce absence, apt pin files and repo/image byte identity.
