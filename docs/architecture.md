# Architecture

The framework separates configuration, board data, custom packages, rootfs stages, and host orchestration.

## Directory map

| Path | Role |
| --- | --- |
| `configs/common.mk` | Version constants (`DEBIAN_SUITE`, `MESA_VERSION`, `WAYLAND_PROTOCOLS_VERSION`), repo-local directory defaults, APT mirrors, cross compiler |
| `configs/profiles/*.mk` | Ordered `STAGES` lists for `minimal`, `kiosk`, `desktop` |
| `local.mk` (gitignored) | User-local path overrides (`WORK_DIR`, `CACHE_DIR`, `OUT_DIR`, `KERNEL_SRC`, etc.) |
| `boards/rdk-x5/` | `board.mk` (hostname, user, kernel defconfig/fragment, DTB, partition sizes), `boot/boot.cmd`, board `overlay/` |
| `packages/` | Self-contained package recipes: `mesa/` (Docker cross-build), `rdk-rpcc-about/` (`Makefile`), `rdk-wayvnc-compat/` (`DEBIAN/control` + `build.sh`) |
| `stages/` | Rootfs stages (`00-bootstrap`, `10-base`, `20-hardware`, `30-graphics`, `40-kiosk`, `50-desktop`, `90-finalize`) |
| `lib/` | Sourced helpers for mounting/chroot/APT, overlays/services, and read-only image verification |
| `scripts/` | Entry scripts called by `Makefile` (`build-kernel.sh`, `build-rootfs.sh`, `build-image.sh`, `verify-image.sh`, `deploy-board.sh`, `doctor.sh`) |
| `tests/hardware/` | On-board benchmarks/verification tools deployed only via `make deploy-tools` |

## Profiles → stages matrix

| Stage | `minimal` | `kiosk` | `desktop` |
| --- | :---: | :---: | :---: |
| `00-bootstrap` | ✓ | ✓ | ✓ |
| `10-base` | ✓ | ✓ | ✓ |
| `20-hardware` | ✓ | ✓ | ✓ |
| `30-graphics` | — | ✓ | ✓ |
| `40-kiosk` (Weston/Cage) | — | ✓ | — |
| `50-desktop` (labwc/RPi shell/wayvnc/greetd) | — | — | ✓ |
| `90-finalize` | ✓ | ✓ | ✓ |

Each profile builds into its own `ROOTFS` (`$WORK_DIR/$PROFILE/rootfs`) and image (`$OUT_DIR/images/$(BOARD)-$(DEBIAN_SUITE)-$(PROFILE).img`), so profiles never overwrite each other's rootfs or image.

## Stage lifecycle

`scripts/build-rootfs.sh` sources `lib/common.sh`, `lib/chroot.sh`, `lib/overlay.sh`, validates `STAGES` and all stage directories up front, and runs each stage:

- **Lifecycle stages** (`run.sh`: `00-bootstrap`, `90-finalize`): executed in a subshell with `STAGE_DIR` set. `00-bootstrap` wipes and recreates `$ROOTFS` (after unmounting/asserting no mounts), so `build-rootfs.sh` mounts chroot bind mounts immediately after `00-bootstrap` completes.
- **Standard stages** (`10-base` … `50-desktop`), run in order:
  1. `pre-install.sh` (optional, subshell)
  2. `packages.list` (optional, installed via `apt_install` with `--no-install-recommends` and `Keep-Downloaded-Packages=true`)
  3. `overlay/` (optional, `rsync -a --no-owner --no-group --chown=root:root`)
  4. `post-install.sh` (optional, subshell)
  5. `services.list` (optional, `enable`/`disable`/`mask` via `apply_services`)

An EXIT/INT/TERM trap unmounts chroot bind mounts. After `90-finalize` and unmounting, `build-rootfs.sh` deletes `.deb` archives from the rootfs's own `/var/cache/apt/archives` (never touching the host APT cache).

## Cached clean bootstrap + APT cache bind-mount

`00-bootstrap` runs `debootstrap --variant=minbase` once per suite/arch and stores a compressed archive at `$CACHE_DIR/bootstrap/${DEBIAN_SUITE}-${TARGET_ARCH}.tar.zst` (written atomically via `.tmp` rename). Every rootfs build wipes `$ROOTFS` and unpacks this pristine tarball — no rootfs is reused across builds, which is why stages need zero migration code.

Chroot `/proc`, `/sys`, `/dev`, `/dev/pts`, `/run` and `/var/cache/apt/archives` (bound to `$APT_CACHE_DIR`, default `$CACHE_DIR/apt`) are mounted for stage execution. `90-finalize` clears `/etc/machine-id`, removes `policy-rc.d`, purges apt package lists and `/tmp`, writes `/etc/rdk-x5-rootfs.env` (recording `BOARD`, `PROFILE`, `STAGES`, `MESA_VERSION`, `ROOTFS_BUILT_UTC`), and exports `packages.txt`. It intentionally does not run `apt-get clean` while the host cache is bind-mounted.

## Board overlays & packages

Static target files live in `boards/<board>/overlay/` and `stages/<stage>/overlay/` at exact target paths. Board overlay covers hostname/hosts/fstab/module policy/Wi-Fi antenna and rootfs-grow services/scripts and `boot.cmd`. Dynamic values (mirror URLs, locale password choices) are written only by stage scripts.

Custom compiled artifacts are produced by `packages/`:
- `packages/mesa/build.sh` cross-builds Mesa in Docker with `patches/*.patch`, caches the upstream tarball under `CACHE_DIR/downloads`, and installs into `MESA_ROOT` (an overlay tree with `usr/local/...` and `etc/ld.so.conf.d` + glvnd config). `30-graphics` applies `$MESA_ROOT` into the rootfs after Debian Mesa backports packages.
- `packages/rdk-rpcc-about/Makefile` cross-compiles `librpcc_about.so` against rootfs `SYSROOT` libraries and checks `readelf -d` for leaked sysroot paths. `50-desktop` diverts upstream RPi `librpcc_about.so` outside `rpcc/` and installs ours.
- `packages/rdk-wayvnc-compat/build.sh` produces the zero-file `rdk-wayvnc-no-raspi-config` `.deb` (`Provides: raspi-config (= 99999999+1)`) so RPi wayvnc's unused dependency resolves cleanly without `raspi-config`.

## Image packing & verification flow

`make all` runs `kernel` → (`mesa` if `30-graphics` is in `STAGES`) → `rootfs` → `image` → `verify` sequentially (safe under `make -j`).

- `scripts/build-image.sh` sizes a sparse MBR image (256 MiB FAT32 `CONFIG` + rootfs/modules/kernel + headroom ext4 `rootfs`), rsyncs rootfs preserving ACLs/xattrs (`-aHAX --numeric-ids`), installs `Image`, `x5-*.dtb`, and kernel modules, runs host `depmod -b`, writes `/etc/rdk-x5-build-manifest.txt` (toolkit/kernel commits, `sha256_libgallium`), and writes `.sha256`, `.manifest.txt`, and `.packages.txt` sidecars. It does not touch `machine-id` (`90-finalize` owns that invariant).
- `scripts/verify-image.sh` loop-mounts partition 2 read-only, reads `/etc/rdk-x5-rootfs.env` to recover `STAGES`/`BOARD`/`PROFILE`/`MESA_VERSION` (an explicit `STAGES=` env override is honored), sources `lib/common.sh` and `lib/verify.sh`, and runs each stage's `verify.sh` in a subshell with `STAGE_DIR`, `MNT`, `BOARD_DIR`, `KERNEL_OUT`, etc. exported. Because verification is driven by the recorded stage list, minimal, kiosk, and desktop images each get exact, relevant assertions.
