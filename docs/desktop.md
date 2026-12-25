# RDK X5 desktop packaging (`labwc 0.20.2` + Raspberry Pi Wayland shell + `wayvnc` + `greetd`)

The `desktop` profile (`make PROFILE=desktop ...`, the default profile) builds a
Wayland desktop image using the Raspberry Pi OS (Trixie) desktop stack from
`archive.raspberrypi.com` (`labwc 0.20.2`, `wf-panel-pi`, `pcmanfm-pi`,
`PiXtrix` theme/icons/cursors, `xsettingsd`, `pipanel`/`rpcc` appearance settings,
`pishutdown`) with zero Xfce components.

Stage `stages/50-desktop` installs the packages (`packages.list`), applies
`apt-overlay/` before package installation, and installs the system-wide files
from `stages/50-desktop/overlay/`:

| Source path | Target destination (owner) |
| --- | --- |
| `stages/50-desktop/overlay/etc/default/rdk-desktop` | `/etc/default/rdk-desktop` (root) — output mode/headless fallback knobs (VNC lives in `/etc/wayvnc/config`) |
| `stages/50-desktop/overlay/usr/local/bin/rdk-desktop-session` | `/usr/local/bin/rdk-desktop-session` (root, 0755) — desktop session launcher: sources `rdk-wayland-env.sh`, sets LXDE session identity (`XDG_MENU_PREFIX=rpd-`, `GDK_BACKEND=wayland,x11`, Qt/MOZ/SDL Wayland vars), guarantees D-Bus session bus, execs `labwc` |
| `stages/50-desktop/overlay/usr/local/lib/rdk-wayland-env.sh` | `/usr/local/lib/rdk-wayland-env.sh` (root, 0644) — POSIX `sh` helper shared by `rdk-desktop-session` and `rdk-greeter-session`: `XDG_RUNTIME_DIR` fallback, `/etc/default/rdk-desktop` defaults, `WLR_RENDERER=gles2` / `ETNA_MESA_DEBUG=no_ts` / `LABWC_FALLBACK_OUTPUT=NOOP-fallback`, libseat (`systemd-logind` vs `seatd`) selection, DRM card detection (`WLR_DRM_DEVICES`) and headless etnaviv fallback (`WLR_BACKENDS=headless` + `WLR_RENDER_DRM_DEVICE`) |
| `stages/50-desktop/overlay/usr/local/bin/rdk-greeter-session` | `/usr/local/bin/rdk-greeter-session` (root, 0755) — `greetd` `[default_session]` launcher (`_greetd` user): sources `rdk-wayland-env.sh`, sets `GDK_BACKEND=wayland` (and runtime `XDG_CACHE_HOME` fallback when `_greetd` HOME is unwritable), execs `labwc -C /etc/greetd/labwc` |
| `stages/50-desktop/overlay/etc/greetd/labwc/{rc.xml,environment,autostart}` | `/etc/greetd/labwc/` — minimal PiXtrix `rc.xml` (no root menu, no window switcher), greeter `environment` (`GTK_THEME=PiXtrix`, `XCURSOR_*`, `GDK_BACKEND=wayland`), and executable `autostart` (0755): applies `/etc/xdg/labwc-greeter/config.kanshi` via `kanshi -c` if present, else `/etc/default/rdk-desktop` output mode via `wlr-randr` (`NOOP-fallback` when headless); starts `swaybg` (`sunrise.jpg`), then `( gtkgreet -l -c /usr/local/bin/rdk-desktop-session -s /etc/greetd/gtkgreet.css; labwc --exit ) &` so the greeter compositor exits immediately once `gtkgreet` finishes |
| `stages/50-desktop/overlay/etc/greetd/{gtkgreet.css,environments}` | `/etc/greetd/` — GTK3 stylesheet for `gtkgreet` (`sunrise.jpg` background, translucent `#body` card, valid GTK3 CSS only; icon/font/theme defaults also come from `/etc/gtk-3.0/settings.ini` and `GTK_THEME=PiXtrix`) and session command list (`/usr/local/bin/rdk-desktop-session`) |
| `stages/50-desktop/overlay/etc/xdg/labwc/rc.xml` | `/etc/xdg/labwc/rc.xml` + seeded `~/.config/labwc/rc.xml` — `<openbox_config xmlns="http://openbox.org/3.4/rc">` root (required by `librpcc_pipanel.so`'s XPath `/o:openbox_config/o:theme`), PiXtrix theme (`cornerRadius 0`, `Nunito Sans` 11 Light), Root Left Press no-op / Right Press `root-menu`, `Super_L` smenu |
| `packages/rdk-rpcc-about/src/rdk-rpcc-about.c` | Cross-compiled by `packages/rdk-rpcc-about/Makefile` to `/usr/lib/aarch64-linux-gnu/rpcc/librpcc_about.so`; upstream RPi binary diverted to `/usr/lib/aarch64-linux-gnu/rpcc-diverted/librpcc_about.so.rpi` (outside `rpcc/`, because `rpcc` loads every file in its plugin directory) via `dpkg-divert --package rdk-x5-desktop --add --rename`. Reads `/sys/firmware/devicetree/base/model`, `/sys/class/socinfo/{ddr_size,ddr_type,ddr_freq,soc_name,board_id,soc_uid}`, `/etc/machine-id`, `/etc/rdk-x5-build-manifest.txt` and apt history |
| `stages/50-desktop/overlay/etc/xdg/labwc/menu.xml` | `/etc/xdg/labwc/menu.xml` + seeded `~/.config/labwc/menu.xml` — root menu (Terminal, Chromium, File Manager, Geany, pavucontrol, Appearance via `rpcc desktop`, Reconfigure, `pishutdown`) |
| `stages/50-desktop/overlay/etc/xdg/labwc/environment` | `/etc/xdg/labwc/environment` + seeded `~/.config/labwc/environment` (`LABWC_FALLBACK_OUTPUT=NOOP-fallback`, `XCURSOR_THEME=PiXtrix`, `XCURSOR_SIZE=24`, `XDG_MENU_PREFIX=rpd-`) |
| `stages/50-desktop/overlay/etc/xdg/menus/rpd-applications.menu` | `/etc/xdg/menus/rpd-applications.menu` (root) — Raspberry Pi Desktop menu spec reusing `lxmenu-data`'s localized `lxde-*.directory` files, with top-level `<Include><Category>Applications</Category></Include>` + trailing `<Separator/><Merge type="files"/>` so `pishutdown.desktop` (Logout/Shutdown) renders at the bottom of the `smenu` Start Menu below Preferences |
| `stages/50-desktop/overlay/etc/xdg/labwc/autostart` | `/etc/xdg/labwc/autostart` + seeded `~/.config/labwc/autostart` (0755, POSIX `sh`) — wlr-randr initial mode, kanshi hotplug persistence, `xsettingsd`, supervised `pcmanfm --desktop`, supervised `wf-panel-pi`, `lxpolkit` (VNC is managed by systemd, not autostart) |
| `stages/50-desktop/overlay/etc/xdg/wf-panel-pi/wf-panel-pi.ini` | `/etc/xdg/wf-panel-pi/wf-panel-pi.ini` + seeded `~/.config/wf-panel-pi/wf-panel-pi.ini` — panel layout (`smenu`, `launchers`, `window-list`, `tray`, `ejecter`, `bluetooth`, `netman`, `volumepulse`, `clock`; `wfplug-cpu` stays installed as optional plugin) |
| `stages/50-desktop/overlay/etc/xdg/pcmanfm/default/{pcmanfm.conf,desktop-items-0.conf}` | `/etc/xdg/pcmanfm/default/` + seeded `~/.config/pcmanfm/default/` — wallpaper `sunrise.jpg` (`crop`), `Nunito Sans Light 11`, `lxterminal` terminal, `show_wm_menu=0` |
| `stages/50-desktop/overlay/etc/gtk-3.0/settings.ini` | `/etc/gtk-3.0/settings.ini` + seeded `~/.config/gtk-3.0/settings.ini` — PiXtrix theme/icons/cursor |
| `stages/50-desktop/overlay/etc/xsettingsd/xsettingsd.conf` | `/etc/xsettingsd/xsettingsd.conf` + seeded `~/.config/xsettingsd/xsettingsd.conf` |
| `stages/50-desktop/overlay/usr/share/glib-2.0/schemas/10_rdk-desktop.gschema.override` | `/usr/share/glib-2.0/schemas/` + `glib-compile-schemas` run in chroot — `org.gnome.desktop.interface` PiXtrix defaults |
| `stages/50-desktop/apt-overlay/usr/share/keyrings/raspberrypi-archive-keyring.gpg` (+ `stages/50-desktop/keys/*.asc` armored source) | `/usr/share/keyrings/raspberrypi-archive-keyring.gpg` — RPi archive key (`CF8A 1AF5 02A2 AA2D 763B AE7E 82B1 2992 7FA3 303E`) |
| `stages/50-desktop/apt-overlay/etc/apt/sources.list.d/raspi.sources` | `/etc/apt/sources.list.d/raspi.sources` — DEB822 `https://archive.raspberrypi.com/debian/` `trixie/main` `arm64`, `Signed-By` pinned |
| `stages/50-desktop/apt-overlay/etc/apt/preferences.d/20-raspberrypi` | `/etc/apt/preferences.d/20-raspberrypi` — default `Pin-Priority: -1`, allowlist `990` |
| `stages/50-desktop/apt-overlay/etc/apt/preferences.d/11-wayland-backports` | `/etc/apt/preferences.d/11-wayland-backports` — `libwayland-{client0,server0,cursor0,egl1}` at `990` from Debian `trixie-backports` |
| `stages/50-desktop/apt-overlay/etc/apt/apt.conf.d/99rpi-gpgv` | `/etc/apt/apt.conf.d/99rpi-gpgv` — `APT::Key::GPGVCommand "/usr/bin/gpgv";` |
| `stages/30-graphics/overlay/etc/chromium.d/rdk-wayland` | `/etc/chromium.d/rdk-wayland` (root, installed by `30-graphics`) — Chromium Wayland/GLES/WebGL + Wave5 V4L2 video decode flags |
| `stages/50-desktop/overlay/etc/wayvnc/config` | `/etc/wayvnc/config` (root:vnc 0640, dir 0750) — dual-stack `::` port `5900`, `enable_auth=true`, `enable_pam=true`, `relax_encryption=true` |
| `stages/50-desktop/overlay/etc/systemd/system/wayvnc.service.d/rdk-x5.conf` | Drop-in over RPi `wayvnc.service`: skips `wayvnc-run.sh` (`/etc/default/keyboard` & Pi-only `WAYVNC_CMA`), exports `ETNA_MESA_DEBUG=no_ts`, runs `wayvnc --detached --gpu --render-cursor` directly |
| `stages/50-desktop/overlay/etc/systemd/system/wayvnc-control.service.d/rdk-x5.conf` | Waits briefly for `/run/wayvnc/wayvncctl.sock` and runs `/usr/sbin/wayvnc-control.py` under `/usr/bin/python3` |
| `stages/50-desktop/templates/greetd.config.toml` | Rendered with `sed` substituting `@BOARD_USER@` → `$BOARD_USER` to `/etc/greetd/config.toml` (`root:root 0644`) — `vt = 1`, once-per-boot auto-login of the configured board user (`[initial_session]`), graphical `gtkgreet`-on-`labwc` fallback (`[default_session]`, `command = "/usr/local/bin/rdk-greeter-session"`, `user = "_greetd"`); `verify.sh` compares against the rendered template |
| `stages/50-desktop/overlay/etc/polkit-1/rules.d/50-rdk-networkmanager.rules` | `/etc/polkit-1/rules.d/50-rdk-networkmanager.rules` — allows `netdev`/`sudo` members all `org.freedesktop.NetworkManager.*` actions |
| `packages/rdk-wayvnc-compat/` | Builds and installs the empty `rdk-wayvnc-no-raspi-config` `.deb` (`Provides: raspi-config (= 99999999+1)`) before `packages.list` runs |
| `packages/rdk-raindrop-compat/` | Builds and installs the empty `rdk-raindrop-no-lightdm` `.deb` (`Provides: lightdm (= 99999999+1)`) before `packages.list` runs so `raindrop` (`rpcc` Screens/Display tab) installs cleanly without pulling in real `lightdm` |

Versions come solely from `configs/versions.env` (via `load_versions` and
`common.mk`). `BOARD_HOSTNAME` drives `/etc/hostname` and `/etc/hosts`,
`BOARD_USER` drives the user and `0440 root:root` `/etc/sudoers.d/10-<BOARD_USER>`,
and `BOARD_PASSWORD_FILE` supplies passwords without exposing them on `sudo`'s
command line (or build logs). Rootfs identity is written as pure JSON to
`/etc/rdk-x5-rootfs.json` (including `board_hostname` and `board_user`); `make
image` checks `board`/`profile`/`mesa_version` before packing and `make verify`
strictly compares all expected fields (including `board_hostname` and
`board_user`) before running stage `verify.sh` scripts.

Every rootfs build starts from a fresh clean bootstrap tarball. Per-user files in
`/home/<BOARD_USER>/.config` are seeded once at image build time directly from
the staged `/etc/...` files (no per-user runtime migration), then `chown -R`'d to
the user's uid/gid.

`services.list` enables `greetd.service`, `wayvnc.service`, `wayvnc-control.service`
and masks `getty@tty1.service` so greetd owns VT1. Non-desktop profiles never
receive Raspberry Pi APT source/pin/key files (`40-kiosk/verify.sh` asserts this).

## APT pinning and package-name traps (verified via real `apt-get -s` arm64 resolution)

- **Default deny on RPi origin**: `20-raspberrypi` sets `Package: *` /
  `Pin: origin archive.raspberrypi.com` / `Pin-Priority: -1`, so only packages
  in the `Pin-Priority: 990` allowlists can come from RPi. Mesa (`26.1.x`
  trixie-backports, plus the local `MESA_VERSION` overlay under `/usr/local`
  configured by `00-rdk-mesa.conf` and `10_rdk_mesa.json`),
  `chromium*`, `weston`, `cage`, `raspi-config*`, `raspi-utils*` and
  `rpd-common` stay excluded / pure Debian. `wayvnc` (`0.10.x`),
  `libneatvnc1` (`1.0.x`), `libaml1` (`1.0.x`) and the matching RPi FFmpeg
  runtime libs are allowlisted so we avoid Debian Trixie
  `wayvnc 0.9.1-1`'s control-protocol bugs and use upstream's systemd units and
  `SCM_RIGHTS` `wayvnc-control.py` directly; `wayvnc`'s unused
  `Depends: raspi-config` is satisfied by `packages/rdk-wayvnc-compat/`
  so `apt`/`dpkg` stay 100% consistent without ever installing `raspi-config`.
- **`libwayland*` from Debian backports**: `libwlroots-0.20` requires
  `libwayland-server0 >= 1.24` while Debian Trixie main ships `1.23.1` and
  `trixie-backports` ships `1.26.x`. `11-wayland-backports` pins only the
  `libwayland*` binary packages to `trixie-backports` at `990`.
- **`gpgv` instead of Sequoia `sqv`**: Debian Trixie's default `sqv` rejects
  the RPi signing key's legacy SHA-1 self-signature binding under its
  post-2026-02-01 policy. `50-desktop/pre-install.sh` installs `gpgv` from Debian
  *before* applying `apt-overlay/` (so `99rpi-gpgv` never points at a missing
  binary), and `99rpi-gpgv` points APT's `GPGVCommand` at `/usr/bin/gpgv`
  with full `Signed-By` keyring verification (no `AllowInsecure`).
- **`pcmanfm-pi` vs `pcmanfm`**: `pcmanfm-pi` ships `/usr/bin/pcmanfm` and
  `pcmanfm.desktop` and `Breaks`/`Replaces` Debian's `pcmanfm` package
  **without `Provides`**. Only `pcmanfm-pi` is in `packages.list`; requesting
  `pcmanfm` too would cause apt to remove `pcmanfm-pi`.
- **`pipanel` and `raindrop` are `rpcc` plugins**: `pipanel` installs
  `/usr/lib/aarch64-linux-gnu/rpcc/librpcc_pipanel.so` (Desktop/Theme tabs),
  and `raindrop` installs `/usr/lib/aarch64-linux-gnu/rpcc/librpcc_raindrop.so`
  (Screens/Display tab: resolution, refresh rate, scale, orientation). Both are
  installed alongside `rpcc`; `raindrop`'s unused `Depends: lightdm` is
  satisfied by `packages/rdk-raindrop-compat/` so `greetd` remains the sole
  display manager, while `libinput-tools` stays on Debian Trixie to match
  Debian's `libinput10`.
- **`menu-cached` path**: shipped by `libmenu-cache-bin` at
  `/usr/lib/menu-cache/menu-cached` (not `/usr/bin`).
- **Start Menu shutdown/logout entry (`rpd-applications.menu`)**: upstream
  `pishutdown.desktop` declares `Categories=Applications`, which `lxmenu-data`'s
  `lxde-applications.menu` does not include at top level (burying it under
  `Other`). Because `rpd-common` is excluded (it pulls in `lightdm`,
  `raspi-config`, `firmware-brcm80211`, etc.), `50-desktop/overlay` ships
  `/etc/xdg/menus/rpd-applications.menu` referencing `lxmenu-data`'s localized
  `lxde-*.directory` files and sets `XDG_MENU_PREFIX=rpd-` in both
  `rdk-desktop-session` and `labwc/environment` so `wf-panel-pi` / `wfplug-menu`
  and `pcmanfm-pi` expose `pishutdown` at the bottom of the Start Menu.

## Design notes (RDK X5 specifics)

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
  when there is no logind session (the board user is in the `seatd` group).
- **Graphical greeter on logout (`gtkgreet` on `labwc`)**: boot auto-login stays
  on `[initial_session]` (`@BOARD_USER@` → `rdk-desktop-session`). After logout,
  `[default_session]` runs `/usr/local/bin/rdk-greeter-session` as `_greetd`,
  starting `labwc -C /etc/greetd/labwc` with the same shared DRM/headless/seat
  setup (`rdk-wayland-env.sh`). `_greetd` is added to `video`, `render`, `input`
  (and `seatd` when present) by `post-install.sh`. `gtkgreet` authenticates via
  `greetd` PAM and runs `/usr/local/bin/rdk-desktop-session` directly (`-c`);
  when it exits, autostart's `labwc --exit` tears down the greeter compositor so
  `greetd` can immediately start the user session on VT1. Pure Wayland — neither
  `xserver-xorg` nor `lightdm` is installed (`rdk-raindrop-no-lightdm` remains
  intact, and `verify.sh` checks both forbidden packages).
- **VNC auth & per-board keys**: upstream `wayvnc-generate-keys.service`
  generates per-board PKCS#1 RSA and ECDSA P-384 TLS credentials on first boot
  into `/etc/wayvnc/` (`root:vnc 0640`) — keys are never pre-generated into the
  image. Authentication uses upstream `/etc/pam.d/wayvnc` (`pam_unix.so` +
  `pam_allow_desktopuser.so`, via the `vnc` user's `shadow` group membership);
  log in with a Linux account (e.g. `sunrise` + its system password).
- **Native systemd wayvnc 0.10.x lifecycle**: RPi `wayvnc 0.10.x` ships
  `/usr/lib/systemd/system/wayvnc{,-control,-generate-keys}.service` and
  `/usr/sbin/wayvnc-control.py`, which attaches `wayvnc` to the active `seat0`
  desktop user's Wayland socket via `SCM_RIGHTS` (`socket.send_fds`, verified
  by `SO_PEERCRED` — no `CAP_DAC_OVERRIDE` needed), re-attaches on `detached`
  events, and disconnects mismatched PAM users.
- **GLX**: labwc keeps XWayland persistent (`xwaylandPersistence yes`); the
  Mesa `MESA_VERSION` overlay provides `libGLX_mesa.so.0` (`-Dglx=dri`), so X11/GLX
  apps run through XWayland with hardware GL.

## Desktop session supervision & hotplug behaviour (verified by stage `verify.sh` scripts via `make verify`)

- **Compositor-bound supervision**: `autostart` is pure POSIX `sh`. It
  captures `LABWC_PID` once at top level and runs `pcmanfm --desktop` and
  `wf-panel-pi` under background respawn loops (2s restart backoff) that exit
  as soon as that `labwc` process exits. `pgrep -u "$(id -u)" -x` guards prevent
  duplicate instances; `xsettingsd` and `lxpolkit` also start from `autostart`.
- **HDMI hotplug mode persistence & `rpcc` Screens integration (`kanshi`)**:
  hotplug makes labwc destroy and re-create the DRM output at the monitor's
  *preferred* mode. The labwc autostart seeds `~/.config/kanshi/config` (marked
  with `# Generated by rdk-desktop autostart`) from `/etc/default/rdk-desktop`
  with a `desktop` profile and a `headless` (`NOOP-fallback`) profile, and
  starts `kanshi` without `-c` so `raindrop` (`Control Centre -> Screens`,
  which rewrites `~/.config/kanshi/config` and sends `SIGHUP` to `kanshi`)
  applies changes immediately and persists across reboots. Removing
  `~/.config/kanshi/config` reverts to `/etc/default/rdk-desktop` on next login.
- **Hotplug / compositor restart recovery**: with `--detached`, wayvnc
  survives compositor disconnects and emits `detached`; `wayvnc-control`
  catches that event and re-attaches once a Wayland socket reappears (1s
  retry).
- **GTK3 SVG icons (`librsvg2-common`)**: provides the gdk-pixbuf SVG loader
  (`libpixbufloader_svg.so` + `image/svg+xml` in `loaders.cache`) so PiXtrix
  SVG icons render in menus and panel widgets.
- **NetworkManager polkit rule**: `50-rdk-networkmanager.rules` grants
  `polkit.Result.YES` for `org.freedesktop.NetworkManager.*` actions to
  `netdev`/`sudo` members, so `wfplug-netman`'s boot-time Wi-Fi scan does not
  pop an `lxpolkit` password dialog.
- **Recursive `~/.config` ownership**: `post-install.sh` `chown -R`s the home
  directory after seeding so no root-owned intermediate directory can break
  user session daemons. `stages/50-desktop/verify.sh` checks ownership
  recursively along with binary/plugin presence, dpkg versions, pin policy,
  `rc.xml` XML semantics, seeded-vs-`/etc` parity, and service symlinks.
