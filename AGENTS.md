# Contributor & Agent Rules

This repository is a lightweight Debian 13 (Trixie) image build framework for D-Robotics RDK X5, not a commercial distribution.

## Directory ownership

- `configs/versions.env`: single source of truth for upstream versions (`DEBIAN_SUITE`, `TARGET_ARCH`, `MESA_VERSION`, `WAYLAND_PROTOCOLS_VERSION`), included by `configs/common.mk` and read by `lib/common.sh` (`load_versions`).
- `configs/common.mk`: repo defaults and repo-local path variables (overridable via `local.mk` or CLI). Profile lists live in `configs/profiles/*.mk`. Local path overrides belong in a gitignored `local.mk` (template: `local.mk.example`).
- `boards/<board>/`: board-specific `board.mk` (`BOARD_HOSTNAME`, `BOARD_USER`, etc.), `boot/boot.cmd` (SD image boot script), `boot/netboot.cmd` (Docker netboot template used by `scripts/netboot.sh`, never baked into SD images or checked by stage `verify.sh`), and board `overlay/` (`fstab`, module configs, systemd services, board scripts). Hostname/hosts/sudoers are generated from board variables.
- `packages/`: custom compiled software and standalone package builders (`mesa/`, `hobot-bpu/`, `python310/`, `rdk-rpcc-about/`, `rdk-wayvnc-compat/`, `netboot-server/` Docker TFTP/NFS image). Every package installs from its own directory (`overlay/`, `Makefile`, `build.sh`). Vendor blobs never enter git: `packages/hobot-bpu/build.sh` extracts them from `VENDOR_RDK_IMAGE`, and `build-kernel.sh` installs prebuilt `.ko` files from `VENDOR_MODULE_DIR`.
- `stages/<NN-name>/`: rootfs build stages. Stage order and membership come from `configs/profiles/*.mk`.
- `lib/`: shared shell helpers (`common.sh`, `chroot.sh`, `overlay.sh`, `verify.sh`) sourced by runner/verify scripts.
- `scripts/`: host-side entry scripts invoked by the `Makefile`.
- `tests/hardware/`: on-board benchmarks and diagnostic tools. Deployed on demand via `make deploy-tools TARGET=user@ip`; never baked into rootfs images.
- `docs/`: architecture, desktop, hardware, and research documentation.

## Hard rules

1. **Static target files belong in `overlay/`** using their exact target paths; parameterized templates (such as `50-desktop/templates/greetd.config.toml`) belong in `templates/`. Never embed static config files in shell heredocs. Only dynamic files (`/etc/apt/sources.list` from mirror variables, `/usr/sbin/policy-rc.d`, `/etc/hostname`, `/etc/hosts`, `/etc/sudoers.d/10-<user>`, `/etc/rdk-x5-rootfs.json`, manifests) may be generated inline.
2. **No hardcoded host-specific paths** (no `/mnt/...` or user-specific absolute paths) in tracked scripts, configs, or Makefile. Use `configs/common.mk` repo-local defaults and let users override via `local.mk` or command-line variables.
3. **No historical migration or backward-compatibility shims** in rootfs stages: no `DESKTOP=0/1` flags, no Xfce/rdk-vnc/old-wayvnc cleanups, no XML or stale user-seed migrations. Every rootfs build unpacks a fresh cached clean bootstrap tarball.
4. **Compiled software stays in `packages/`**. Never invoke a C compiler inline in stage scripts — build via a package `Makefile`/`build.sh` and install the result.
5. **Profiles over feature flags**. Use `make PROFILE=minimal|kiosk|desktop` (and `configs/profiles/*.mk`) to select stages, never global `FOO=0/1` feature toggles.
6. **Version single source of truth**. Change upstream versions in `configs/versions.env` only; `configs/common.mk`, `load_versions`, scripts, and Dockerfiles receive them from there. Never duplicate version defaults in scripts. Mesa overlay builds are content-hashed (`.mesa-build.sha256`) and verified by `30-graphics` before installation.
7. **Secrets and cache control**. Passwords are passed via `BOARD_PASSWORD_FILE` (never on `sudo`'s command line as `BOARD_PASSWORD=...`); `REFRESH_BOOTSTRAP=1` rebuilds the cached minbase tarball and its `.meta.json` metadata. Rootfs metadata is pure JSON (`/etc/rdk-x5-rootfs.json`) — never `source` files from an image or rootfs; verification always compares image values against caller/repo expectations.
8. **Verification & lint discipline**. Keep each stage's `verify.sh` in sync with its build logic. Run `shellcheck -x` on all modified shell scripts (watch for `pipefail` SIGPIPE traps — buffer `strings`/`grep` input or use here-strings) and run `make verify` after building an image.
9. Do not commit unless the user explicitly asks.
