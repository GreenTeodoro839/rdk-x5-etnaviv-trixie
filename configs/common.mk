REPO_ROOT ?= $(CURDIR)
-include $(REPO_ROOT)/local.mk

DEBIAN_SUITE ?= trixie
TARGET_ARCH ?= arm64
MESA_VERSION ?= 26.3.3
MESA_TARBALL_URL ?= https://archive.mesa3d.org/mesa-$(MESA_VERSION).tar.xz
WAYLAND_PROTOCOLS_VERSION ?= 1.49

BOARD ?= rdk-x5
PROFILE ?= desktop

WORK_DIR ?= $(REPO_ROOT)/work
CACHE_DIR ?= $(REPO_ROOT)/cache
OUT_DIR ?= $(REPO_ROOT)/out
KERNEL_SRC ?= $(CACHE_DIR)/sources/x5-kernel
HOBOT_DRIVERS_SRC ?= $(CACHE_DIR)/sources/x5-hobot-drivers
VENDOR_FW_DIR ?=
WAVE5_FW ?=
KERNEL_BUILD ?= $(WORK_DIR)/kernel
KERNEL_OUT ?= $(OUT_DIR)/kernel
MESA_ROOT ?= $(OUT_DIR)/mesa-$(MESA_VERSION)
ROOTFS ?= $(WORK_DIR)/$(PROFILE)/rootfs
IMG ?= $(OUT_DIR)/images/$(BOARD)-$(DEBIAN_SUITE)-$(PROFILE).img

MIRROR ?= https://deb.debian.org/debian
SEC_MIRROR ?= https://deb.debian.org/debian-security
CROSS_COMPILE ?= aarch64-linux-gnu-
CROSS_CC ?= aarch64-linux-gnu-gcc
REQUIRE_CLEAN ?= 0
RECONFIG ?= 0

TARGET ?=
MODULE ?=
