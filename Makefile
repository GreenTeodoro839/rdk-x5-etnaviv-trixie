# Unified build entrypoint for D-Robotics RDK X5 (Debian 13 Trixie + etnaviv).

SHELL := /bin/bash
REPO_ROOT := $(CURDIR)
include configs/common.mk

ifeq ($(wildcard boards/$(BOARD)/board.mk),)
$(error Invalid BOARD '$(BOARD)': boards/$(BOARD)/board.mk not found)
endif
ifeq ($(wildcard configs/profiles/$(PROFILE).mk),)
$(error Invalid PROFILE '$(PROFILE)': configs/profiles/$(PROFILE).mk not found)
endif
include boards/$(BOARD)/board.mk
include configs/profiles/$(PROFILE).mk

MESA_ENV := REPO_ROOT="$(REPO_ROOT)" MESA_VERSION="$(MESA_VERSION)" \
	WAYLAND_PROTOCOLS_VERSION="$(WAYLAND_PROTOCOLS_VERSION)" \
	MESA_TARBALL_URL="$(MESA_TARBALL_URL)" CACHE_DIR="$(CACHE_DIR)"
BPU_ENV := REPO_ROOT="$(REPO_ROOT)" HOBOT_DNN_VERSION="$(HOBOT_DNN_VERSION)" \
	VENDOR_RDK_IMAGE="$(VENDOR_RDK_IMAGE)" HOBOT_BPU_ROOT="$(HOBOT_BPU_ROOT)"
PYTHON310_ENV := REPO_ROOT="$(REPO_ROOT)" PYTHON310_VERSION="$(PYTHON310_VERSION)" \
	PYTHON310_RELEASE="$(PYTHON310_RELEASE)" CACHE_DIR="$(CACHE_DIR)"

.PHONY: help doctor status kernel mesa mesa-rebuild python310 bpu bpu-rebuild rootfs image verify all release \
	deploy-kernel deploy-module deploy-mesa deploy-bpu deploy-tools \
	netboot netboot-up netboot-sync netboot-install-sd netboot-restore-sd netboot-status netboot-down clean distclean

help:
	@printf '%s\n' \
	  'RDK X5 Debian 13 (Trixie) + etnaviv build framework' \
	  '' \
	  '  make doctor                          Check host tools and active build configuration' \
	  '  make status                          Show toolkit/kernel git status and latest kernel manifest' \
	  '  make kernel [RECONFIG=1]             Build & export kernel Image, DTBs, modules + manifest' \
	  '  make mesa                            Cross-build Mesa $(MESA_VERSION) overlay (content-hash cached)' \
	  '  make mesa-rebuild                    Force a fresh Mesa overlay build' \
	  '  make python310                       Stage standalone CPython $(PYTHON310_VERSION) $(PYTHON310_RELEASE) for arm64 into an overlay (hash cached)' \
	  '  make bpu                             Extract the Hobot BPU runtime from VENDOR_RDK_IMAGE into an overlay (hash cached)' \
	  '  make bpu-rebuild                     Force a fresh BPU runtime extraction' \
	  '  make rootfs                          Build rootfs for the selected profile from clean bootstrap' \
	  '  make image                           Pack sparse MBR SD card image + sidecar manifests' \
	  '  make verify                          Read-only loop-mount verification of image stages' \
	  '  make all                             kernel -> (mesa) -> rootfs -> image -> verify' \
	  '  make release                         Clean-tree release build (REQUIRE_CLEAN=1)' \
	  '  make deploy-kernel TARGET=u@ip       Deploy kernel Image/DTBs/modules to a live board' \
	  '  make deploy-module MODULE=... TARGET=u@ip  Deploy a single .ko module to a live board' \
	  '  make deploy-mesa TARGET=u@ip         Deploy Mesa overlay to a live board' \
	  '  make deploy-bpu TARGET=u@ip          Deploy BPU runtime overlay to a live board' \
	  '  make deploy-tools TARGET=u@ip        Deploy hardware verification tools to a live board' \
	  '  make netboot                         Sync artifacts + start Docker TFTP/NFS server (netboot-up)' \
	  '  make netboot-sync                    Fast sync Image/DTB/modules + boot.scr (no container restart)' \
	  '  make netboot-install-sd TARGET=u@ip  Write netboot boot.scr to SD (backs up boot.scr.sd, works from NFS too)' \
	  '  make netboot-restore-sd TARGET=u@ip  Restore SD boot.scr from backup boot.scr.sd (revert to SD boot)' \
	  '  make netboot-status / netboot-down   Show server status / stop & remove server container' \
	  '  make clean                           Remove WORK_DIR' \
	  '  make distclean                       Remove WORK_DIR and OUT_DIR (keeps CACHE_DIR)' \
	  '' \
	  'Profiles (make PROFILE=<name>):' \
	  '  PROFILE=minimal   bootstrap + base + hardware + bpu + finalize (pure Debian CLI)' \
	  '  PROFILE=kiosk     minimal + graphics (Mesa/Wayland/Weston/Cage/Chromium)' \
	  '  PROFILE=desktop   graphics + labwc/RPi Wayland shell + wayvnc + greetd (default)' \
	  '' \
	  'Local path overrides: copy local.mk.example to local.mk (gitignored).'

doctor:
	REPO_ROOT="$(REPO_ROOT)" BOARD="$(BOARD)" PROFILE="$(PROFILE)" STAGES="$(STAGES)" \
	WORK_DIR="$(WORK_DIR)" CACHE_DIR="$(CACHE_DIR)" OUT_DIR="$(OUT_DIR)" \
	KERNEL_SRC="$(KERNEL_SRC)" HOBOT_DRIVERS_SRC="$(HOBOT_DRIVERS_SRC)" \
	KERNEL_BUILD="$(KERNEL_BUILD)" KERNEL_OUT="$(KERNEL_OUT)" \
	MESA_ROOT="$(MESA_ROOT)" MESA_VERSION="$(MESA_VERSION)" \
	HOBOT_BPU_ROOT="$(HOBOT_BPU_ROOT)" HOBOT_DNN_VERSION="$(HOBOT_DNN_VERSION)" \
	PYTHON310_ROOT="$(PYTHON310_ROOT)" PYTHON310_VERSION="$(PYTHON310_VERSION)" \
	PYTHON310_RELEASE="$(PYTHON310_RELEASE)" PYPI_INDEX_URL="$(PYPI_INDEX_URL)" \
	VENDOR_RDK_IMAGE="$(VENDOR_RDK_IMAGE)" VENDOR_MODULE_DIR="$(VENDOR_MODULE_DIR)" \
	VENDOR_FW_DIR="$(VENDOR_FW_DIR)" \
	./scripts/doctor.sh

status:
	@echo "=== toolkit repo ($(REPO_ROOT)) ==="
	@git status -sb
	@git log -1 --oneline
	@echo "=== kernel repo ($(KERNEL_SRC)) ==="
	@if [ -d "$(KERNEL_SRC)/.git" ]; then \
	  git -C "$(KERNEL_SRC)" status -sb; git -C "$(KERNEL_SRC)" log -1 --oneline; \
	else echo "(kernel source not present)"; fi
	@echo "=== latest kernel manifest ==="
	@cat "$(KERNEL_OUT)/BUILD_MANIFEST.txt" 2>/dev/null || echo "(not yet built via make kernel)"

kernel:
	REPO_ROOT="$(REPO_ROOT)" KERNEL_SRC="$(KERNEL_SRC)" \
	KERNEL_BUILD="$(KERNEL_BUILD)" KERNEL_OUT="$(KERNEL_OUT)" \
	HOBOT_DRIVERS_SRC="$(HOBOT_DRIVERS_SRC)" \
	KERNEL_DEFCONFIG="$(KERNEL_DEFCONFIG)" KERNEL_FRAGMENT="$(KERNEL_FRAGMENT)" \
	PRIMARY_DTB="$(PRIMARY_DTB)" CROSS_COMPILE="$(CROSS_COMPILE)" \
	RECONFIG="$(RECONFIG)" REQUIRE_CLEAN="$(REQUIRE_CLEAN)" \
	VENDOR_MODULE_DIR="$(VENDOR_MODULE_DIR)" \
	./scripts/build-kernel.sh

mesa:
	$(MESA_ENV) ./packages/mesa/build.sh "$(MESA_ROOT)"

mesa-rebuild:
	$(MESA_ENV) FORCE_REBUILD=1 ./packages/mesa/build.sh "$(MESA_ROOT)"

python310:
	$(PYTHON310_ENV) ./packages/python310/build.sh "$(PYTHON310_ROOT)"

bpu:
	sudo $(BPU_ENV) ./packages/hobot-bpu/build.sh "$(HOBOT_BPU_ROOT)"

bpu-rebuild:
	sudo $(BPU_ENV) FORCE_REBUILD=1 ./packages/hobot-bpu/build.sh "$(HOBOT_BPU_ROOT)"

rootfs:
	@mkdir -p "$(WORK_DIR)" "$(CACHE_DIR)" "$(OUT_DIR)"
	@pwfile=""; sudo_pwfile="$(BOARD_PASSWORD_FILE)"; \
	if [ -z "$$sudo_pwfile" ]; then \
	  pwfile="$$(mktemp)"; \
	  trap 'rm -f "$$pwfile"' EXIT; \
	  chmod 0600 "$$pwfile"; \
	  printf '%s\n' '$(subst ','\'',$(BOARD_PASSWORD))' > "$$pwfile"; \
	  sudo_pwfile="$$pwfile"; \
	fi; \
	sudo REPO_ROOT="$(REPO_ROOT)" BOARD="$(BOARD)" BOARD_DIR="$(REPO_ROOT)/boards/$(BOARD)" \
	BOARD_HOSTNAME="$(BOARD_HOSTNAME)" BOARD_USER="$(BOARD_USER)" \
	BOARD_TIMEZONE="$(BOARD_TIMEZONE)" BOARD_PASSWORD_FILE="$$sudo_pwfile" \
	PROFILE="$(PROFILE)" STAGES="$(STAGES)" DEBIAN_SUITE="$(DEBIAN_SUITE)" \
	TARGET_ARCH="$(TARGET_ARCH)" WORK_DIR="$(WORK_DIR)" CACHE_DIR="$(CACHE_DIR)" \
	OUT_DIR="$(OUT_DIR)" ROOTFS="$(ROOTFS)" \
	MIRROR="$(MIRROR)" SEC_MIRROR="$(SEC_MIRROR)" \
	MESA_VERSION="$(MESA_VERSION)" WAYLAND_PROTOCOLS_VERSION="$(WAYLAND_PROTOCOLS_VERSION)" \
	MESA_TARBALL_URL="$(MESA_TARBALL_URL)" MESA_ROOT="$(MESA_ROOT)" \
	HOBOT_DNN_VERSION="$(HOBOT_DNN_VERSION)" HOBOT_BPU_ROOT="$(HOBOT_BPU_ROOT)" \
	PYTHON310_ROOT="$(PYTHON310_ROOT)" PYTHON310_VERSION="$(PYTHON310_VERSION)" \
	PYTHON310_RELEASE="$(PYTHON310_RELEASE)" PYPI_INDEX_URL="$(PYPI_INDEX_URL)" \
	REFRESH_BOOTSTRAP="$(REFRESH_BOOTSTRAP)" \
	VENDOR_FW_DIR="$(VENDOR_FW_DIR)" \
	CROSS_CC="$(CROSS_CC)" \
	./scripts/build-rootfs.sh

image:
	@mkdir -p "$(OUT_DIR)" "$(dir $(IMG))"
	sudo REPO_ROOT="$(REPO_ROOT)" BOARD="$(BOARD)" PROFILE="$(PROFILE)" \
	KERNEL_OUT="$(KERNEL_OUT)" ROOTFS="$(ROOTFS)" IMG="$(IMG)" \
	PRIMARY_DTB="$(PRIMARY_DTB)" IMAGE_P1_MB="$(IMAGE_P1_MB)" \
	IMAGE_HEADROOM_MB="$(IMAGE_HEADROOM_MB)" MESA_VERSION="$(MESA_VERSION)" \
	WORK_DIR="$(WORK_DIR)" \
	./scripts/build-image.sh

verify:
	sudo REPO_ROOT="$(REPO_ROOT)" BOARD="$(BOARD)" PROFILE="$(PROFILE)" \
	STAGES="$(STAGES)" DEBIAN_SUITE="$(DEBIAN_SUITE)" TARGET_ARCH="$(TARGET_ARCH)" \
	MESA_VERSION="$(MESA_VERSION)" BOARD_HOSTNAME="$(BOARD_HOSTNAME)" \
	BOARD_USER="$(BOARD_USER)" BOARD_TIMEZONE="$(BOARD_TIMEZONE)" \
	HOBOT_DNN_VERSION="$(HOBOT_DNN_VERSION)" \
	PRIMARY_DTB="$(PRIMARY_DTB)" \
	KERNEL_OUT="$(KERNEL_OUT)" \
	./scripts/verify-image.sh "$(IMG)" "$(KERNEL_OUT)"

all:
	$(MAKE) kernel
	$(if $(filter 25-bpu,$(STAGES)),$(MAKE) python310)
	$(if $(filter 25-bpu,$(STAGES)),$(MAKE) bpu)
	$(if $(filter 30-graphics,$(STAGES)),$(MAKE) mesa)
	$(MAKE) rootfs
	$(MAKE) image
	$(MAKE) verify

release:
	@if ! git diff --quiet || ! git diff --cached --quiet; then \
	  echo "ERROR: toolkit worktree has uncommitted changes; commit before 'make release'." >&2; exit 1; \
	fi
	$(MAKE) REQUIRE_CLEAN=1 all

deploy-kernel:
	@test -n "$(TARGET)" || { echo "ERROR: set TARGET=sunrise@<ip>" >&2; exit 1; }
	KERNEL_OUT="$(KERNEL_OUT)" ./scripts/deploy-board.sh --kernel "$(TARGET)"

deploy-module:
	@test -n "$(TARGET)" || { echo "ERROR: set TARGET=sunrise@<ip>" >&2; exit 1; }
	@test -n "$(MODULE)" || { echo "ERROR: set MODULE=kernel/drivers/.../foo.ko" >&2; exit 1; }
	KERNEL_OUT="$(KERNEL_OUT)" ./scripts/deploy-board.sh --module "$(MODULE)" "$(TARGET)"

deploy-mesa:
	@test -n "$(TARGET)" || { echo "ERROR: set TARGET=sunrise@<ip>" >&2; exit 1; }
	MESA_ROOT="$(MESA_ROOT)" MESA_VERSION="$(MESA_VERSION)" \
	./scripts/deploy-board.sh --mesa "$(TARGET)"

deploy-bpu:
	@test -n "$(TARGET)" || { echo "ERROR: set TARGET=sunrise@<ip>" >&2; exit 1; }
	HOBOT_BPU_ROOT="$(HOBOT_BPU_ROOT)" HOBOT_DNN_VERSION="$(HOBOT_DNN_VERSION)" \
	PYTHON310_ROOT="$(PYTHON310_ROOT)" PYTHON310_VERSION="$(PYTHON310_VERSION)" \
	PYTHON310_RELEASE="$(PYTHON310_RELEASE)" PYPI_INDEX_URL="$(PYPI_INDEX_URL)" \
	./scripts/deploy-board.sh --bpu "$(TARGET)"

deploy-tools:
	@test -n "$(TARGET)" || { echo "ERROR: set TARGET=sunrise@<ip>" >&2; exit 1; }
	./scripts/deploy-board.sh --tools "$(TARGET)"

NETBOOT_ENV = REPO_ROOT="$(REPO_ROOT)" BOARD="$(BOARD)" BOARD_DIR="$(REPO_ROOT)/boards/$(BOARD)" \
	KERNEL_OUT="$(KERNEL_OUT)" ROOTFS="$(ROOTFS)" PRIMARY_DTB="$(PRIMARY_DTB)" WORK_DIR="$(WORK_DIR)" \
	NETBOOT_DIR="$(NETBOOT_DIR)" NETBOOT_TFTP_DIR="$(NETBOOT_TFTP_DIR)" NETBOOT_ROOTFS="$(NETBOOT_ROOTFS)" \
	NETBOOT_SERVER_IP="$(NETBOOT_SERVER_IP)" NETBOOT_IP="$(NETBOOT_IP)" \
	NETBOOT_UBOOT_IP="$(NETBOOT_UBOOT_IP)" NETBOOT_GATEWAY="$(NETBOOT_GATEWAY)" \
	NETBOOT_NETMASK="$(NETBOOT_NETMASK)" NETBOOT_ETHADDR="$(NETBOOT_ETHADDR)" \
	NETBOOT_IMAGE="$(NETBOOT_IMAGE)" NETBOOT_CONTAINER="$(NETBOOT_CONTAINER)" \
	TARGET="$(TARGET)" SD_ROOT="$(SD_ROOT)" SYNC_ROOTFS="$(SYNC_ROOTFS)"

netboot: netboot-up

netboot-up:
	sudo $(NETBOOT_ENV) ./scripts/netboot.sh up

netboot-sync:
	sudo $(NETBOOT_ENV) ./scripts/netboot.sh sync

netboot-install-sd: netboot-sync
	@if [ -n "$(SD_ROOT)" ]; then \
	  sudo $(NETBOOT_ENV) ./scripts/netboot.sh install-sd; \
	else \
	  test -n "$(TARGET)" || { echo "ERROR: set TARGET=sunrise@<ip> or SD_ROOT=<mounted-sd-root>"; exit 1; }; \
	  $(NETBOOT_ENV) ./scripts/netboot.sh install-sd; \
	fi

netboot-restore-sd:
	@if [ -n "$(SD_ROOT)" ]; then \
	  sudo $(NETBOOT_ENV) ./scripts/netboot.sh restore-sd; \
	else \
	  test -n "$(TARGET)" || { echo "ERROR: set TARGET=sunrise@<ip> or SD_ROOT=<mounted-sd-root>"; exit 1; }; \
	  $(NETBOOT_ENV) ./scripts/netboot.sh restore-sd; \
	fi

netboot-status:
	$(NETBOOT_ENV) ./scripts/netboot.sh status

netboot-down:
	$(NETBOOT_ENV) ./scripts/netboot.sh down

clean:
	@case "$(WORK_DIR)" in ""|"/") echo "ERROR: unsafe WORK_DIR '$(WORK_DIR)'" >&2; exit 1 ;; esac
	@if awk -v b="$(WORK_DIR)" '$$2 == b || index($$2, b "/") == 1 { found=1 } END { exit !found }' /proc/mounts; then \
	  echo "ERROR: active mounts remain under $(WORK_DIR); unmount first" >&2; exit 1; \
	fi
	rm -rf "$(WORK_DIR)" 2>/dev/null || sudo rm -rf "$(WORK_DIR)"

distclean:
	@case "$(WORK_DIR)" in ""|"/") echo "ERROR: unsafe WORK_DIR '$(WORK_DIR)'" >&2; exit 1 ;; esac
	@case "$(OUT_DIR)" in ""|"/") echo "ERROR: unsafe OUT_DIR '$(OUT_DIR)'" >&2; exit 1 ;; esac
	@if awk -v b="$(WORK_DIR)" '$$2 == b || index($$2, b "/") == 1 { found=1 } END { exit !found }' /proc/mounts; then \
	  echo "ERROR: active mounts remain under $(WORK_DIR); unmount first" >&2; exit 1; \
	fi
	rm -rf "$(WORK_DIR)" "$(OUT_DIR)" 2>/dev/null || sudo rm -rf "$(WORK_DIR)" "$(OUT_DIR)"
