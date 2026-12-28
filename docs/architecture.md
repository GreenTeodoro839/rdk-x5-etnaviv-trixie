# Architecture

The framework separates configuration, board data, custom packages, rootfs stages, and host orchestration.

## Directory map

| Path | Role |
| --- | --- |
| `configs/versions.env` | Single source of truth for upstream versions (`DEBIAN_SUITE`, `TARGET_ARCH`, `MESA_VERSION`, `WAYLAND_PROTOCOLS_VERSION`, `HOBOT_DNN_VERSION`) |
| `configs/common.mk` | Includes `versions.env` before `local.mk`; repo-local directory defaults, APT mirrors, `BOARD_PASSWORD_FILE`, `REFRESH_BOOTSTRAP`, cross compiler, vendor inputs (`VENDOR_FW_DIR`, `VENDOR_RDK_IMAGE`, `VENDOR_MODULE_DIR`) |
| `configs/profiles/*.mk` | Ordered `STAGES` lists for `minimal`, `kiosk`, `desktop` |
| `local.mk` (gitignored) | User-local path overrides (`WORK_DIR`, `CACHE_DIR`, `OUT_DIR`, `KERNEL_SRC`, vendor inputs, etc.) |
| `boards/rdk-x5/` | `board.mk` (`BOARD_HOSTNAME`, `BOARD_USER`, `BOARD_PASSWORD`, kernel defconfig/fragment, DTB, partition sizes), `boot/boot.cmd`, board `overlay/` |
| `packages/` | Self-contained package recipes: `mesa/` (Docker cross-build), `hobot-bpu/` (closed-source BPU runtime extracted from the official image), `python310/` (standalone CPython 3.10 for the official `hbm_runtime` extension), `rdk-rpcc-about/` (`Makefile`), `rdk-wayvnc-compat/` (`DEBIAN/control` + `build.sh`) |
| `stages/` | Rootfs stages (`00-bootstrap`, `10-base`, `20-hardware`, `25-bpu`, `30-graphics`, `40-kiosk`, `50-desktop`, `90-finalize`) |
| `lib/` | Sourced helpers for mounting/chroot/APT, overlays/services, and read-only image verification |
| `scripts/` | Entry scripts called by `Makefile` (`build-kernel.sh`, `build-rootfs.sh`, `build-image.sh`, `verify-image.sh`, `deploy-board.sh`, `doctor.sh`) |
| `tests/hardware/` | On-board benchmarks/verification tools deployed only via `make deploy-tools` |

## Profiles → stages matrix

| Stage | `minimal` | `kiosk` | `desktop` |
| --- | :---: | :---: | :---: |
| `00-bootstrap` | ✓ | ✓ | ✓ |
| `10-base` | ✓ | ✓ | ✓ |
| `20-hardware` | ✓ | ✓ | ✓ |
| `25-bpu` (Hobot BPU runtime + models) | ✓ | ✓ | ✓ |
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

`00-bootstrap` runs `debootstrap --variant=minbase` once per suite/arch and stores a compressed archive at `$CACHE_DIR/bootstrap/${DEBIAN_SUITE}-${TARGET_ARCH}.tar.zst` (written atomically via `.tmp` rename). Alongside it, `$CACHE_DIR/bootstrap/${DEBIAN_SUITE}-${TARGET_ARCH}.meta.json` records `debian_suite`, `target_arch`, `variant` (`minbase`), `mirror`, `created_utc`, `tar_sha256`, and `base_packages` (package → version parsed from the clean minbase `dpkg/status`). `make rootfs REFRESH_BOOTSTRAP=1` forces a clean rebuild of both the tarball and metadata; a pre-existing tarball without `.meta.json` gets metadata generated from the unpacked clean rootfs. Every rootfs build wipes `$ROOTFS` and unpacks this pristine tarball — no rootfs is reused across builds, which is why stages need zero migration code.

Chroot `/proc`, `/sys`, `/dev`, `/dev/pts`, `/run` and `/var/cache/apt/archives` (bound to `$APT_CACHE_DIR`, default `$CACHE_DIR/apt`) are mounted for stage execution. `90-finalize` clears `/etc/machine-id`, removes `policy-rc.d`, purges apt package lists and `/tmp`, writes `/etc/rdk-x5-rootfs.json` via `python3` `json.dump` (`board`, `profile`, `stages` list, `debian_suite`, `target_arch`, `mesa_version`, `hobot_dnn_version`, `board_hostname`, `board_user`, `bootstrap_sha256`, `rootfs_built_utc`), and exports `packages.txt`. It intentionally does not run `apt-get clean` while the host cache is bind-mounted. Nothing ever `source`s metadata from a rootfs or image.

## Board overlays & packages

Static target files live in `boards/<board>/overlay/` and `stages/<stage>/overlay/` at exact target paths; parameterized templates live in `templates/` (for example `stages/50-desktop/templates/greetd.config.toml` with `@BOARD_USER@`). Board overlay covers fstab/module policy/Wi-Fi antenna and rootfs-grow services/scripts and `boot.cmd`. Dynamic values are written by stage scripts from parameters: `/etc/hostname`, `/etc/hosts`, and `/etc/sudoers.d/10-<BOARD_USER>` (`0440 root:root`) from `BOARD_HOSTNAME`/`BOARD_USER`, `/etc/greetd/config.toml` rendered from the template for `BOARD_USER`, and user passwords read from `BOARD_PASSWORD_FILE` (falling back to `BOARD_PASSWORD` only for standalone runs without a password file). `make rootfs` never echoes or passes `BOARD_PASSWORD` on `sudo`'s command line: it uses `BOARD_PASSWORD_FILE` directly or writes a temporary `0600` file cleaned up by a trap. All scripts load versions via `load_versions` (`lib/common.sh`) from `configs/versions.env`, and `json_get` safely reads JSON metadata via `python3`.

Custom compiled artifacts are produced by `packages/`:
- `packages/hobot-bpu/build.sh` extracts the closed-source BPU runtime from the official RDK X5 Ubuntu image named by `VENDOR_RDK_IMAGE` (read-only `losetup -rP` mount of partition 2). It refuses an image whose `hobot-dnn` upstream version differs from `HOBOT_DNN_VERSION` (`configs/versions.env`; official dpkg versions carry a `-YYYYMMDDHHMMSS` suffix that is stripped before comparing) and copies only the pure-inference closure: `libdnn.so`, `libhbrt_bayes_aarch64.so`, `libcnn_intf`, `libhbmem`, `libalog` (with their soname symlinks) into `usr/local/lib`, `hrt_model_exec`/`hrt_bin_dump` into `usr/local/bin`, `/usr/include/dnn` into `usr/local/include/dnn`, and `/opt/hobot/model/x5/basic/*.bin`. `overlay/` contributes `etc/udev/rules.d/60-hobot-bpu.rules` (`/dev/bpu*` and `/dev/ion` mode 0666, as on the official image). The result lands in `HOBOT_BPU_ROOT` with `SOURCES.txt` (image path/size and the `hobot-*` package versions it came from) and `manifest.sha256` (per-file SHA-256); `.hobot-bpu-build.sha256` is the input hash of `HOBOT_DNN_VERSION` plus `build.sh` and `overlay/`, so `make bpu` skips an up-to-date tree and `25-bpu/post-install.sh` refuses a stale one before rsyncing `usr`, `etc`, `opt` into the rootfs and running `ldconfig`. The same overlay ships `usr/local/share/hobot-bpu/wheels/hbm_runtime-3.0.9-py3-none-any.whl`, `requirements.txt` (numpy/opencv-python/scipy pins of the official `pydev_demo` samples) and `venv-setup.sh`. Because `HB_HBMRuntime.so` is built against the CPython 3.10 ABI and Trixie ships Python 3.13, `packages/python310/build.sh` downloads the python-build-standalone `cpython-${PYTHON310_VERSION}+${PYTHON310_RELEASE}-aarch64-unknown-linux-gnu-install_only` tarball (`PYTHON310_VERSION`/`PYTHON310_RELEASE` from `configs/versions.env`, SHA-256 pinned in `packages/python310/sha256`, cached under `CACHE_DIR/downloads`) into `PYTHON310_ROOT/opt/python310` with its own `.python310-build.sha256` input hash. The stage rsyncs that tree to `/opt/python310` and runs `venv-setup.sh` in the chroot (through qemu-user, like every other chroot command): it creates `/opt/hobot/bpu/venv` and pip-installs the wheel plus `requirements.txt` from `PYPI_INDEX_URL` (default `https://pypi.org/simple`). Nothing from `/usr/hobot/lib` is copied: that directory mixes the needed libs with Vivante `libEGL`/`libGLESv2`/`libgbm`/`libNano2D` and must never enter the loader path. The kernel half of BPU is `extra/bpu_hw_io_x5.ko`, a prebuilt vendor module: `scripts/build-kernel.sh` installs every `*.ko` from `VENDOR_MODULE_DIR` into `KERNEL_OUT/modules/lib/modules/<kver>/extra/` after checking each module's vermagic against an in-tree module, `depmod` wires it to `bpu_cores.ko`/`bpu_framework.ko`, the build manifest records its SHA-256, and `boards/rdk-x5/overlay/etc/modules-load.d/rdk-x5.conf` loads it at boot. `25-bpu/verify.sh` checks the overlay, the loader cache, the module against `KERNEL_OUT`, the modules-load entry, `/opt/python310/bin/python3.10`, and that the venv's site-packages contains `hbm_runtime`, `numpy`, `cv2` and `scipy`. `docs/research/official-suite-inventory.md` records why this module is ABI-compatible with the in-tree BPU framework.
- `packages/mesa/build.sh` cross-builds Mesa in Docker with `patches/*.patch`, caches the upstream tarball under `CACHE_DIR/downloads`, and installs into `MESA_ROOT` (an overlay tree with `usr/local/...`, `00-rdk-mesa.conf` in `etc/ld.so.conf.d/`, and `10_rdk_mesa.json` in glvnd `egl_vendor.d`). It hashes `MESA_VERSION`, `WAYLAND_PROTOCOLS_VERSION`, `MESA_TARBALL_URL`, and the sorted relative paths + SHA-256 of `Dockerfile`, `aarch64-cross.ini`, `build.sh`, `patches/`, and `overlay/`. `make mesa` skips rebuilding only when `.mesa-build.sha256` matches and `libgallium-${MESA_VERSION}.so` + `libGLX_mesa.so.0` exist; `make mesa-rebuild` (`FORCE_REBUILD=1`) forces a build. Before installing, stale `usr/`, `etc/`, and the old stamp are removed so deleted patches/files never linger, and the stamp is written atomically. `30-graphics` recomputes the expected hash via `packages/mesa/build.sh --print-hash`, refuses missing/stale overlays, and rsyncs only `usr` and `etc` into the rootfs (never `.mesa-build.sha256`). `30-graphics/verify.sh` checks `packages/mesa/overlay` with `check_overlay_matches`.
- `packages/rdk-rpcc-about/Makefile` cross-compiles `librpcc_about.so` against rootfs `SYSROOT` libraries and checks `readelf -d` for leaked sysroot paths. `50-desktop` diverts upstream RPi `librpcc_about.so` outside `rpcc/` and installs ours.
- `packages/rdk-wayvnc-compat/build.sh` produces the zero-file `rdk-wayvnc-no-raspi-config` `.deb` (`Provides: raspi-config (= 99999999+1)`) so RPi wayvnc's unused dependency resolves cleanly without `raspi-config`.

## Image packing & verification flow

`make all` runs `kernel` → (`python310` and `bpu` if `25-bpu` is in `STAGES`) → (`mesa` if `30-graphics` is in `STAGES`) → `rootfs` → `image` → `verify` sequentially (safe under `make -j`).

- `scripts/build-image.sh` requires `/etc/rdk-x5-rootfs.json` and parses `board`, `profile`, `mesa_version`, `hobot_dnn_version`, and `bootstrap_sha256` with `json_get` (never `source`). It asserts `board == BOARD`, `profile == PROFILE`, `mesa_version == MESA_VERSION`, and `hobot_dnn_version == HOBOT_DNN_VERSION` before packing, then sizes a sparse MBR image (256 MiB FAT32 `CONFIG` + rootfs/modules/kernel + headroom ext4 `rootfs`), rsyncs rootfs preserving ACLs/xattrs (`-aHAX --numeric-ids`), installs `Image`, `x5-*.dtb`, and kernel modules, runs host `depmod -b`, writes `/etc/rdk-x5-build-manifest.txt` (toolkit/kernel commits, `sha256_libgallium`, and `image_bootstrap_sha256` when non-empty), and writes `.sha256`, `.manifest.txt`, and `.packages.txt` sidecars. It does not touch `machine-id` (`90-finalize` owns that invariant).
- `make verify` passes expected `BOARD`, `PROFILE`, `STAGES`, `DEBIAN_SUITE`, `TARGET_ARCH`, `MESA_VERSION`, `HOBOT_DNN_VERSION`, `BOARD_HOSTNAME`, `BOARD_USER`, `PRIMARY_DTB`, and `KERNEL_OUT` explicitly to `scripts/verify-image.sh`. The script never `source`s files from the image: it parses `/etc/rdk-x5-rootfs.json` with `json_get` and strictly asserts `board`, `profile`, `stages`, `mesa_version`, `hobot_dnn_version`, `board_hostname`, and `board_user` equal the caller/repo expected values (standalone runs without `STAGES` read it from `configs/profiles/$PROFILE.mk`, never from the image). Only after all seven match does it run `verify.sh` for each stage in the repository's expected `STAGES`. Consequently `make PROFILE=desktop IMG=kiosk.img verify` fails immediately with a profile mismatch instead of validating the image as kiosk.
