REPO_ROOT ?= $(CURDIR)
include $(REPO_ROOT)/configs/versions.env
-include $(REPO_ROOT)/local.mk

MESA_TARBALL_URL ?= https://archive.mesa3d.org/mesa-$(MESA_VERSION).tar.xz

BOARD ?= rdk-x5
PROFILE ?= desktop

WORK_DIR ?= $(REPO_ROOT)/work
CACHE_DIR ?= $(REPO_ROOT)/cache
OUT_DIR ?= $(REPO_ROOT)/out
KERNEL_SRC ?= $(CACHE_DIR)/sources/x5-kernel
HOBOT_DRIVERS_SRC ?= $(CACHE_DIR)/sources/x5-hobot-drivers
VENDOR_FW_DIR ?=
KERNEL_BUILD ?= $(WORK_DIR)/kernel
KERNEL_OUT ?= $(OUT_DIR)/kernel
MESA_ROOT ?= $(OUT_DIR)/mesa-$(MESA_VERSION)
HOBOT_BPU_ROOT ?= $(OUT_DIR)/hobot-bpu-$(HOBOT_DNN_VERSION)
PYTHON310_ROOT ?= $(OUT_DIR)/python-$(PYTHON310_VERSION)-$(PYTHON310_RELEASE)
ROOTFS ?= $(WORK_DIR)/$(PROFILE)/rootfs
IMG ?= $(OUT_DIR)/images/$(BOARD)-$(DEBIAN_SUITE)-$(PROFILE).img

# Host-side vendor inputs (gitignored blobs extracted from the official RDK X5 image).
VENDOR_RDK_IMAGE ?=
VENDOR_MODULE_DIR ?=

PYPI_INDEX_URL ?= https://pypi.org/simple

MIRROR ?= https://deb.debian.org/debian
SEC_MIRROR ?= https://deb.debian.org/debian-security
CROSS_COMPILE ?= aarch64-linux-gnu-
CROSS_CC ?= aarch64-linux-gnu-gcc
BOARD_PASSWORD_FILE ?=
REFRESH_BOOTSTRAP ?= 0
REQUIRE_CLEAN ?= 0
RECONFIG ?= 0

TARGET ?=
MODULE ?=

NETBOOT_DIR ?= $(WORK_DIR)/netboot
NETBOOT_TFTP_DIR ?= $(NETBOOT_DIR)/tftp
NETBOOT_ROOTFS ?= $(NETBOOT_DIR)/rootfs
NETBOOT_SERVER_IP ?=
NETBOOT_IP ?=
NETBOOT_UBOOT_IP ?=
NETBOOT_GATEWAY ?=
NETBOOT_NETMASK ?= 255.255.255.0
NETBOOT_ETHADDR ?= 02:58:05:00:00:01
NETBOOT_IMAGE ?= rdk-x5-netboot-server:$(DEBIAN_SUITE)
NETBOOT_CONTAINER ?= rdk-x5-netboot
SD_ROOT ?=
SYNC_ROOTFS ?= 0
