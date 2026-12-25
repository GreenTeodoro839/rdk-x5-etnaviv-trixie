# Contributor & Agent Rules

This repository is a lightweight Debian 13 (Trixie) image build framework for D-Robotics RDK X5, not a commercial distribution.

## Directory ownership

- `configs/common.mk`: single source of truth for source versions (`DEBIAN_SUITE`, `MESA_VERSION`, `WAYLAND_PROTOCOLS_VERSION`), defaults, and repo-local path variables. Profile lists live in `configs/profiles/*.mk`. Local path overrides belong in a gitignored `local.mk` (template: `local.mk.example`).
- `boards/<board>/`: board-specific `board.mk`, `boot/boot.cmd`, and board `overlay/` (`etc/hostname`, `fstab`, module configs, systemd services, board scripts).
- `packages/`: custom compiled software and standalone package builders (`mesa/`, `rdk-rpcc-about/`, `rdk-wayvnc-compat/`). Every package installs from its own directory (`overlay/`, `Makefile`, `build.sh`).
- `stages/<NN-name>/`: rootfs build stages. Stage order and membership come from `configs/profiles/*.mk`.
- `lib/`: shared shell helpers (`common.sh`, `chroot.sh`, `overlay.sh`, `verify.sh`) sourced by runner/verify scripts.
- `scripts/`: host-side entry scripts invoked by the `Makefile`.
- `tests/hardware/`: on-board benchmarks and diagnostic tools. Deployed on demand via `make deploy-tools TARGET=user@ip`; never baked into rootfs images.
- `docs/`: architecture, desktop, hardware, and research documentation.

## Hard rules

1. **Static target files belong in `overlay/`** using their exact target paths. Never embed static config files in shell heredocs. Only dynamic files (`/etc/apt/sources.list` from mirror variables, `/usr/sbin/policy-rc.d`, `/etc/rdk-x5-rootfs.env`, manifests) may be generated inline.
2. **No hardcoded host-specific paths** (no `/mnt/...` or user-specific absolute paths) in tracked scripts, configs, or Makefile. Use `configs/common.mk` repo-local defaults and let users override via `local.mk` or command-line variables.
3. **No historical migration or backward-compatibility shims** in rootfs stages: no `DESKTOP=0/1` flags, no Xfce/rdk-vnc/old-wayvnc cleanups, no XML or stale user-seed migrations. Every rootfs build unpacks a fresh cached clean bootstrap tarball.
4. **Compiled software stays in `packages/`**. Never invoke a C compiler inline in stage scripts — build via a package `Makefile`/`build.sh` and install the result.
5. **Profiles over feature flags**. Use `make PROFILE=minimal|kiosk|desktop` (and `configs/profiles/*.mk`) to select stages, never global `FOO=0/1` feature toggles.
6. **Version single source of truth**. Change Mesa/wayland-protocols versions in `configs/common.mk` only; scripts and Dockerfiles receive them via arguments/variables.
7. **Verification & lint discipline**. Keep each stage's `verify.sh` in sync with its build logic. Run `shellcheck -x` on all modified shell scripts (watch for `pipefail` SIGPIPE traps — buffer `strings`/`grep` input or use here-strings) and run `make verify` after building an image.
8. Do not commit unless the user explicitly asks.
