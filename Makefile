# Single source-of-truth build entrypoint for D-Robotics RDK X5 (Debian 13 Trixie + etnaviv)
#
# Always build kernel, Mesa, rootfs, SD card images, and board deployments through this
# Makefile so what is tested on hardware always matches committed repository state.

SHELL := /bin/bash

KERNEL_SRC        ?= /mnt/rdk-build/src/x5-kernel
KERNEL_BUILD      ?= /mnt/rdk-build/out/kbuild
KERNEL_OUT        ?= /mnt/rdk-build/out/kernel
HOBOT_DRIVERS_SRC ?= /mnt/rdk-build/src/x5-hobot-drivers
BOARD_REF         ?= /mnt/rdk-build/board-ref
MESA_ROOT         ?= /mnt/rdk-build/out/mesa-26.3.3-root
WAVE5_FW          ?= /mnt/rdk-build/out/wave521cl_x5_codec_fw.bin
MIRROR            ?= https://deb.debian.org/debian
SEC_MIRROR        ?= https://deb.debian.org/debian-security
REQUIRE_CLEAN     ?= 0
RECONFIG          ?= 0
BOARD             ?=
MODULE            ?=
DESKTOP           ?= 1

# Keep the minimal and desktop builds on separate rootfs/image paths so they
# can never cross-contaminate each other.
ifeq ($(DESKTOP),1)
ROOTFS ?= /mnt/rdk-build/rootfs-trixie-desktop
IMG    ?= /mnt/rdk-build/out/rdk-x5-trixie-etnaviv-desktop.img
else
ROOTFS ?= /mnt/rdk-build/rootfs-trixie
IMG    ?= /mnt/rdk-build/out/rdk-x5-trixie-etnaviv.img
endif

.PHONY: help status kernel mesa rootfs image verify-image all release-all \
        deploy-kernel deploy-module deploy-tools

help:
	@printf '%s\n' \
	  'RDK X5 Debian 13 (Trixie) + etnaviv unified build targets:' \
	  '' \
	  '  make status                       Show git state of both repos & current artifacts' \
	  '  make kernel [RECONFIG=1]          Build & export kernel Image, DTBs, stripped modules + manifest' \
	  '  make mesa                         Cross-build Mesa 26.3.3 (vs-drm + M1 patch) into MESA_ROOT' \
	  '  make rootfs [DESKTOP=1|0]         Build/sync Debian 13 rootfs with Mesa, rootfs grow & env' \
	  '                                    DESKTOP=1 (default) adds labwc 0.20.2 + RPi Wayland shell + wayvnc + greetd' \
	  '  make image                        Pack SD card image + embedded manifest + .sha256' \
	  '  make verify-image                 Read-only loop-mount verification of IMG against repo/KERNEL_OUT' \
	  '  make all                          kernel -> rootfs -> image -> verify-image' \
	  '  make release-all                  Same as all, but fails if either repo has uncommitted changes' \
	  '  make deploy-kernel BOARD=u@ip     Deploy KERNEL_OUT (Image+DTBs+modules+manifest) to live board' \
	  '  make deploy-module MODULE=... BOARD=u@ip  Deploy one built .ko from KERNEL_OUT to live board' \
	  '  make deploy-tools  BOARD=u@ip     Deploy tools/rdk-wayland to live board' \
	  '' \
	  'DESKTOP=1 (default): labwc 0.20.2 + RPi Wayland shell + wayvnc + greetd desktop image' \
	  '  ROOTFS=/mnt/rdk-build/rootfs-trixie-desktop' \
	  '  IMG=/mnt/rdk-build/out/rdk-x5-trixie-etnaviv-desktop.img' \
	  'DESKTOP=0: minimal Wayland/Kiosk image (as before)' \
	  '  ROOTFS=/mnt/rdk-build/rootfs-trixie' \
	  '  IMG=/mnt/rdk-build/out/rdk-x5-trixie-etnaviv.img'

status:
	@echo "=== toolkit repo (rdk-x5-etnaviv-trixie) ==="
	@git status -sb
	@git log -1 --oneline
	@echo "=== kernel repo ($(KERNEL_SRC)) ==="
	@git -C "$(KERNEL_SRC)" status -sb
	@git -C "$(KERNEL_SRC)" log -1 --oneline
	@echo "=== latest kernel manifest ==="
	@cat "$(KERNEL_OUT)/BUILD_MANIFEST.txt" 2>/dev/null || echo "(not yet built via make kernel)"

kernel:
	KERNEL_SRC="$(KERNEL_SRC)" \
	KERNEL_BUILD="$(KERNEL_BUILD)" \
	KERNEL_OUT="$(KERNEL_OUT)" \
	HOBOT_DRIVERS_SRC="$(HOBOT_DRIVERS_SRC)" \
	RECONFIG="$(RECONFIG)" \
	REQUIRE_CLEAN="$(REQUIRE_CLEAN)" \
	./scripts/build-kernel.sh

mesa:
	./mesa/build-mesa.sh "$(MESA_ROOT)"

rootfs:
	sudo \
	  ROOTFS="$(ROOTFS)" \
	  BOARD_REF="$(BOARD_REF)" \
	  MESA_ROOT="$(MESA_ROOT)" \
	  WAVE5_FW="$(WAVE5_FW)" \
	  MIRROR="$(MIRROR)" \
	  SEC_MIRROR="$(SEC_MIRROR)" \
	  DESKTOP="$(DESKTOP)" \
	  ./scripts/build-trixie-rootfs.sh

image:
	sudo \
	  KERNEL_OUT="$(KERNEL_OUT)" \
	  ROOTFS="$(ROOTFS)" \
	  IMG="$(IMG)" \
	  ./scripts/pack-sdcard.sh "$(KERNEL_OUT)" "$(ROOTFS)" "$(IMG)"

verify-image:
	sudo WAVE5_FW="$(WAVE5_FW)" DESKTOP="$(DESKTOP)" \
	  ./scripts/verify-image.sh "$(IMG)" "$(KERNEL_OUT)"

all: kernel rootfs image verify-image

release-all:
	@if ! git diff --quiet || ! git diff --cached --quiet; then \
	  echo "ERROR: rdk-x5-etnaviv-trixie has uncommitted changes; commit before release-all." >&2; exit 1; \
	fi
	@$(MAKE) REQUIRE_CLEAN=1 all

deploy-kernel:
	@test -n "$(BOARD)" || { echo "ERROR: set BOARD=sunrise@<ip>" >&2; exit 1; }
	KERNEL_OUT="$(KERNEL_OUT)" ./scripts/deploy-board.sh --kernel "$(BOARD)"

deploy-module:
	@test -n "$(BOARD)" || { echo "ERROR: set BOARD=sunrise@<ip>" >&2; exit 1; }
	@test -n "$(MODULE)" || { echo "ERROR: set MODULE=kernel/drivers/.../foo.ko" >&2; exit 1; }
	KERNEL_OUT="$(KERNEL_OUT)" ./scripts/deploy-board.sh --module "$(MODULE)" "$(BOARD)"

deploy-tools:
	@test -n "$(BOARD)" || { echo "ERROR: set BOARD=sunrise@<ip>" >&2; exit 1; }
	./scripts/deploy-board.sh --tools "$(BOARD)"
