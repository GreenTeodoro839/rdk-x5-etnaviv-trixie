# RDK X5 · Debian 13 (Trixie) + etnaviv GPU + Wayland 镜像构建框架

> **GPU-only 分支**。仅集成 etnaviv GPU、vs-drm 显示及相关修复；不集成 Wave5 VPU、camsys 或 GC820/N2D。官方多媒体和摄像头支持需另行移植。

面向 D-Robotics RDK X5（Horizon Sunrise 5，Vivante GC8000L rev `0x6214` + `vs-drm` `dc8000Nano`）的轻量级 Debian 13 (Trixie) arm64 镜像构建框架：以开源内核 `etnaviv` + Mesa 26.3.3（`kmsro` / `vs-drm`）替代闭源 `galcore` + X11，实现稳定无闪烁的 Wayland 硬件合成与 Chromium WebGL 硬件加速。

- **配套内核仓库**：[GreenTeodoro839/x5-kernel](https://github.com/GreenTeodoro839/x5-kernel)（`etnaviv-gpu-only` 分支，基于 `D-Robotics/x5-kernel` `3.5.0` 6.1.83，仅含 GPU、显示及复位修复）
- **核心特性**：干净的 `debootstrap` 缓存 tarball（每次构建全新 rootfs，零历史迁移逻辑）、Profile 驱动的阶段化 rootfs 构建、严格的 APT pin 白名单、逐字节 stage 镜像校验。
- **默认桌面**（`PROFILE=desktop`）：labwc 0.20.2 + 树莓派 OS (Trixie) Wayland 桌面壳（`wf-panel-pi` / `pcmanfm-pi` / `PiXtrix` 主题）+ greetd 自动登录 + wayvnc 0.10.x 远程桌面（支持无显示器 Headless VNC）+ XWayland/GLX，零 Xfce 组件。

## 实测性能与验收结果

测试条件：Debian 13 arm64、Linux 6.1.83（`etnaviv-wayland` @ `2a095d4f8`）、Mesa 26.3.3（M1 + `ETNA_MESA_DEBUG=no_ts`）、Chromium + ANGLE GLES，`webgl-bench.html` 10 万粒子 + 24 光晕块，冷启动直接开测，并经独立 USB HDMI 采集卡校验物理线端画面：

| 输出模式 | 合成器 / 扫描格式 | 平均 fps | 中位 / p95 帧时间 | `bands` 8 帧像素误差 | MMU / Hang / Underflow |
| --- | --- | ---: | --- | --- | --- |
| `1280x720@60Hz` | Cage / `XR24` | **56.2** | 16.7 / 16.8 ms | `0/13659` × 8 | 0 / 0 / 0 |
| `1920x1080@30Hz` | Cage / `XR24` | **28.3** | 33.3 / 33.4 ms | `0/31284` × 8 | 0 / 0 / 0 |
| `1920x1080@60Hz` | Weston / `RG16` | **40.0** | 16.7 / 50.1 ms | `0/31284` × 8 | 0 / 0 / 0 |

## 仓库目录结构

```text
.
├── Makefile                     # 统一构建/部署/打包/校验入口（通过 PROFILE 选择镜像形态）
├── configs/
│   ├── versions.env             # 唯一上游版本来源（DEBIAN_SUITE、TARGET_ARCH、MESA_VERSION、WAYLAND_PROTOCOLS_VERSION、HOBOT_DNN_VERSION、PYTHON310_VERSION/RELEASE）
│   ├── common.mk                # 引入 versions.env 与 local.mk，定义仓库内默认路径与默认参数
│   └── profiles/                # minimal.mk / kiosk.mk / desktop.mk（定义 STAGES 列表）
├── boards/rdk-x5/               # 板级 board.mk（BOARD_HOSTNAME/BOARD_USER 等）、boot.cmd 与板级 overlay/（fstab/模块/固件扩容服务等）
├── packages/                    # 自定义编译产物配方（绝不内联在 stage 脚本里直接调编译器）
│   ├── mesa/                    # Dockerfile + patches/ + overlay/（00-rdk-mesa.conf、10_rdk_mesa.json）+ 内容哈希 build.sh
│   ├── hobot-bpu/               # 从官方镜像只读提取闭源 BPU 运行时（libdnn 闭包、hrt_model_exec、hbm_runtime wheel、头文件、模型）+ overlay/（udev 规则、venv 脚本）
│   ├── python310/               # 独立 CPython 3.10（python-build-standalone，sha256 校验）供 hbm_runtime 使用
│   ├── rdk-rpcc-about/          # RDK X5 原生 rpcc About 插件（Makefile 交叉编译 + 防路径泄漏校验）
│   └── rdk-wayvnc-compat/       # 空虚拟包 rdk-wayvnc-no-raspi-config（满足 RPi wayvnc 依赖）
├── stages/                      # Rootfs 阶段：overlay/（或 templates/）+ packages.list + services.list + pre/post-install.sh + verify.sh
│   ├── 00-bootstrap/            # 生成/复用缓存 debootstrap tarball 与 .meta.json，全新解包 rootfs
│   ├── 10-base/                 # Debian 源、基础系统包、按 BOARD_HOSTNAME/BOARD_USER 生成 hostname/hosts/sudoers/密码
│   ├── 20-hardware/             # 板级 overlay、boot.scr、固件、growpart 扩容服务
│   ├── 25-bpu/                  # 经哈希校验的 Hobot BPU 运行时 overlay（lib/工具/头文件/模型 + udev 规则）与独立 Python 3.10 venv
│   ├── 30-graphics/             # Mesa backports、seatd、Chromium、Wayland 工具与经哈希校验的 Mesa overlay
│   ├── 40-kiosk/                # Weston + Cage（kiosk profile 专用）
│   ├── 50-desktop/              # labwc 0.20.2 + RPi Wayland 桌面 + wayvnc 0.10.x + 模板渲染的 greetd（desktop 专用）
│   └── 90-finalize/             # 清理 machine-id/apt lists/policy-rc.d，写入纯 JSON rdk-x5-rootfs.json 与软件包清单
├── lib/                         # common.sh / chroot.sh / overlay.sh / verify.sh 共享库
├── scripts/                     # 由 Makefile 调用的构建/打包/校验/部署脚本（另含 doctor.sh）
├── tests/hardware/              # 板上 Wayland/WebGL 验收与压测工具（按需 `make deploy-tools` 推送，不预装进镜像）
├── local.mk.example             # 本地路径覆盖模板（复制为 local.mk，已被 gitignore）
└── docs/                        # architecture.md / desktop.md / hardware/ / research/
```

### Mesa 26.3.3 补丁（`packages/mesa/patches/`）

1. `0001-dril-add-vs-drm-display-driver.patch`：为 dril/kmsro 注册 `vs-drm` 显示后端。
2. `0002-etnaviv-guard-ts-compress-with-ts-valid.patch`：校验 level TS 有效性后再启用压缩位（配合 `ETNA_MESA_DEBUG=no_ts` 规避 GC8000L 同进程 TS 页表花屏）。
3. `0003-etnaviv-update-render-surfaces-before-draw-and-clear.patch`：绘制与清屏前同步渲染表面状态。

## 快速开始与统一工作流

版本常量唯一来源是 `configs/versions.env`（由 `configs/common.mk` 在 `local.mk` 之前 `include`，并由脚本中的 `load_versions` 读取）；默认构建目录均在仓库内（`work/`、`cache/`、`out/`）。如需放到独立磁盘，复制 `local.mk.example` 为 `local.mk` 并修改路径（`local.mk` 已被 `.gitignore` 忽略）。

- **Mesa 内容哈希缓存**：`make mesa` 由 `packages/mesa/build.sh` 计算 `MESA_VERSION`、`WAYLAND_PROTOCOLS_VERSION`、`MESA_TARBALL_URL` 及 `Dockerfile`/`aarch64-cross.ini`/`build.sh`/`patches/`/`overlay/` 全部相对路径与 SHA-256 的摘要；只有 `.mesa-build.sha256` 与当前摘要一致且 `libgallium-${MESA_VERSION}.so`、`libGLX_mesa.so.0` 存在时才跳过编译。重建前会清理旧 `usr/`、`etc/` 与旧戳记，构建后原子写入戳记；`make mesa-rebuild` 强制重编。`30-graphics` 安装前会用 `build.sh --print-hash` 严格校验戳记，只同步 `usr`/`etc`（不会把 `.mesa-build.sha256` 带进 rootfs），`30-graphics/verify.sh` 校验 `packages/mesa/overlay`（含 `00-rdk-mesa.conf`、`10_rdk_mesa.json`）。
- **BPU 运行时提取缓存**：`make bpu` 由 `packages/hobot-bpu/build.sh` 以只读 loop 挂载 `VENDOR_RDK_IMAGE` 指向的官方镜像，校验其中 `hobot-dnn` 版本等于 `HOBOT_DNN_VERSION` 后只提取纯推理闭包（见下文“BPU”一节）；`.hobot-bpu-build.sha256` 记录 `HOBOT_DNN_VERSION` 与 `build.sh`/`overlay/` 的摘要，`25-bpu` 安装前用 `--print-hash` 严格校验，只同步 `usr`/`etc`/`opt`。`bpu_hw_io_x5.ko` 不在包里，而是由 `make kernel` 从 `VENDOR_MODULE_DIR` 装进 `KERNEL_OUT`（逐个校验 vermagic），详见 `docs/research/official-suite-inventory.md`。
- **主机名、用户与密码**：`/etc/hostname`、`/etc/hosts`（含 tab 分隔的 `127.0.1.1` 条目）、`/etc/sudoers.d/10-${BOARD_USER}`（`0440`）均由 `BOARD_HOSTNAME`/`BOARD_USER` 动态生成；greetd 从 `stages/50-desktop/templates/greetd.config.toml` 替换 `@BOARD_USER@` 渲染到 `/etc/greetd/config.toml` 并在 `verify.sh` 中比对。`make rootfs` 不会回显或向 `sudo` 命令行传 `BOARD_PASSWORD=...`：若指定 `BOARD_PASSWORD_FILE` 则直接传给脚本，否则把 `BOARD_PASSWORD` 写入临时 `0600` 文件并用 `trap` 清理。独立直接运行脚本时，无 `BOARD_PASSWORD_FILE` 才回退到 `BOARD_PASSWORD`（默认 `sunrise`）。
- **Bootstrap 缓存元数据**：`00-bootstrap` 维护 `cache/bootstrap/${DEBIAN_SUITE}-${TARGET_ARCH}.meta.json`（suite、arch、`minbase` variant、mirror、`created_utc`、`tar_sha256` 及干净 rootfs 的包版本字典）。执行 `make rootfs REFRESH_BOOTSTRAP=1` 可强制重建 tarball 与元数据；已有 tarball 缺元数据时会从解包后的干净 rootfs 补齐。
- **纯 JSON 元数据与严格镜像校验**：`90-finalize` 用 `python3` 生成 `/etc/rdk-x5-rootfs.json`（记录 `board`、`profile`、`stages` 数组、`mesa_version`、`board_hostname`、`board_user`、`bootstrap_sha256` 等），全流程绝不 `source` rootfs/镜像里的文件。`make image` 打包前用 `json_get` 校验 `board`/`profile`/`mesa_version` 与当前参数一致，并在 manifest 中写入 `image_bootstrap_sha256`；`make verify` 显式传入期望的 `BOARD`、`PROFILE`、`STAGES`、`MESA_VERSION`、`BOARD_HOSTNAME`、`BOARD_USER` 等，由 `verify-image.sh` 用 `json_get` 严格比对一致后才按仓库期望的 `STAGES` 逐阶段执行 `verify.sh`（例如 `make PROFILE=desktop IMG=kiosk.img verify` 会立即报不匹配）。

```bash
# 0. 检查宿主机依赖工具与当前配置（缺少工具时退出码为 1）
make doctor

# 查看两个仓库（x5-kernel 与本仓库）的 git 状态与最新内核构建清单
make status

# 一键全量构建：kernel -> (python310 -> bpu) -> (mesa) -> rootfs -> image -> verify（按所选 profile 自动裁剪）
make all

# 或分步执行（默认 PROFILE=desktop）：
make kernel [RECONFIG=1]
make mesa
make python310
make bpu
make rootfs
# 可选：BOARD_PASSWORD_FILE=/path/to/0600-file 指定密码文件；REFRESH_BOOTSTRAP=1 重建干净 minbase 缓存
# make rootfs BOARD_PASSWORD_FILE=/path/to/pwfile REFRESH_BOOTSTRAP=1
make image
make verify

# 选择不同 profile（rootfs 与镜像路径按 profile 隔离，互不覆盖）：
make PROFILE=minimal all     # 纯 Debian CLI + 硬件驱动 + 自动扩容
make PROFILE=kiosk all       # minimal + Mesa/Wayland/Weston/Cage/Chromium（纯 Debian 源）
make PROFILE=desktop all     # graphics + labwc/RPi Wayland 桌面 + wayvnc + greetd（默认）

# 正式发布构建：要求工作树干净，并强制内核 REQUIRE_CLEAN=1
make release

# 从构建产物/本仓库部署到在线开发板（TARGET=user@ip）：
make deploy-kernel TARGET=sunrise@192.168.0.100
make deploy-module MODULE=kernel/drivers/gpu/drm/etnaviv/etnaviv.ko TARGET=sunrise@192.168.0.100
make deploy-mesa TARGET=sunrise@192.168.0.100
make deploy-bpu TARGET=sunrise@192.168.0.100   # 库、工具、头文件、udev 规则、Python 3.10 + venv（不含模型，pip 需联网）
make deploy-tools TARGET=sunrise@192.168.0.100

# 清理：clean 仅删 WORK_DIR；distclean 删 WORK_DIR 和 OUT_DIR（保留 CACHE_DIR）
make clean
make distclean
```

> - 内核源码默认位于 `$(CACHE_DIR)/sources/x5-kernel`，请在执行 `make kernel` 前将 `x5-kernel` 克隆到该路径（或在 `local.mk` 中指向已有内核仓库）。
> - `VENDOR_FW_DIR`（板载 Wi-Fi/BT 固件目录）可在 `local.mk` 中指定；未提供时自动跳过。
> - `VENDOR_RDK_IMAGE`（官方 RDK X5 Ubuntu 镜像路径）与 `VENDOR_MODULE_DIR`（从官方镜像提取的预编译 `.ko` 目录）在 `local.mk` 中指定；BPU 已进入所有 profile，未设置 `VENDOR_RDK_IMAGE` 时 `make bpu` 会明确报错。
> - `make image` 会在镜像旁生成 `.sha256`、`.manifest.txt`、`.packages.txt` sidecar 文件，并在 rootfs 内嵌入 `/etc/rdk-x5-build-manifest.txt`。

## BPU（所有 profile 默认包含）

官方镜像里的 BPU 相关内容是闭源二进制，本仓库只移植纯推理链路，且不把官方 `/usr/hobot/lib` 整体带进来（它混有与 etnaviv/Mesa 冲突的 Vivante `libEGL`/`libGLESv2`/`libgbm`/`libNano2D`）：

| 内容 | 镜像内路径 | 来源 |
| --- | --- | --- |
| `bpu_framework.ko`、`bpu_cores.ko` | `/lib/modules/6.1.83/kernel/drivers/soc/hobot/bpu/` | 本仓库内核源码编译 |
| `bpu_hw_io_x5.ko` | `/lib/modules/6.1.83/extra/` | 官方镜像预编译模块，经 `VENDOR_MODULE_DIR` 由 `make kernel` 注入并校验 vermagic |
| `libdnn.so`、`libhbrt_bayes_aarch64.so`、`libcnn_intf.so.1`、`libhbmem.so.1`、`libalog.so.1` | `/usr/local/lib/` | `VENDOR_RDK_IMAGE` 提取（`make bpu`） |
| `hrt_model_exec`、`hrt_bin_dump`、`hrut_bpuprofile` | `/usr/local/bin/` | 同上 |
| `hb_dnn.h` 等头文件 | `/usr/local/include/dnn/` | 同上 |
| 34 个 `.bin` 量化模型 | `/opt/hobot/model/x5/basic/` | 同上 |
| 独立 CPython 3.10.22（python-build-standalone） | `/opt/python310/` | `make python310` 下载并校验 sha256 |
| `hbm_runtime` 3.0.9 + numpy 1.26.4 + opencv-python 4.11.0 + scipy 1.15.3 | `/opt/hobot/bpu/venv/` | 官方 wheel 由 `make bpu` 提取，其余在镜像构建时 pip 安装到该 venv |

开机时 `bpu_hw_io_x5` 由 `modules-load.d` 加载并自动带上 BPU framework，`/dev/bpu*`、`/dev/ion` 对所有用户开放。板上验证：

```bash
ls -l /dev/bpu* /dev/ion
lsmod | grep bpu
hrt_model_exec model_info --model_file /opt/hobot/model/x5/basic/resnet18_224x224_nv12.bin
hrt_model_exec infer --model_file /opt/hobot/model/x5/basic/resnet18_224x224_nv12.bin \
    --input_file_path <NV12 文件> --input_format yuv420_nv12 --model_input_height 224 --model_input_width 224
```

C/C++ 开发只需 `#include <dnn/hb_dnn.h>` 并链接 `-ldnn`（`/usr/local/include`、`/usr/local/lib` 在工具链默认搜索路径中）。性能分析用 `sudo hrut_bpuprofile -b 0 -r 1`（BPU 占用率）或 `-t`（各 FC 耗时）。BPU 和官方镜像一样固定在 996 MHz（devfreq governor 为 `performance`）；厂商的 `bpu_ondemand` governor 在本内核上不会随负载升频，实测会让推理慢约 40%，因此不启用，详见 `docs/research/official-suite-inventory.md` 第 6 节。

官方 Python 示例依赖 `hbm_runtime`，其扩展绑定 CPython 3.10 ABI，Debian 13 的 Python 3.13 无法加载。镜像内置独立的 CPython 3.10 与预装好的 venv，直接用它运行官方 `pydev_demo` / `rdk_model_zoo` 的 Python 示例：

```bash
/opt/hobot/bpu/venv/bin/python your_sample.py --model_path /opt/hobot/model/x5/basic/resnet18_224x224_nv12.bin
/opt/hobot/bpu/venv/bin/python -c "import hbm_runtime, numpy, cv2, scipy; print(hbm_runtime.HB_HBMRuntime.version)"
```

需要额外 Python 依赖时用 `/opt/python310/bin/python3 -m venv --system-site-packages ~/venv` 再建一个 venv，或者直接向 `/opt/hobot/bpu/venv` 里 pip 安装。镜像构建时 pip 从 `PYPI_INDEX_URL`（默认 `https://pypi.org/simple`，可在 `local.mk` 覆盖）下载，重新创建 venv 可运行 `sudo /usr/local/share/hobot-bpu/venv-setup.sh`。

## 网络启动（Docker TFTP + NFS rootfs，免刷 SD 卡）

内核已内置 `CONFIG_ROOT_NFS` / `CONFIG_IP_PNP_DHCP` 与有线网卡驱动（`STMMAC` 等均为 `=y`），无需 initramfs 即可挂载 NFS 根文件系统。本功能由 `packages/netboot-server/`（Docker 镜像配方）+ `scripts/netboot.sh` + 模板 `boards/rdk-x5/boot/netboot.cmd` 组成，**不改 `boot.cmd`、不影响 SD 镜像 `make verify`**，也**不在宿主机安装 NFS/TFTP 软件包、不写宿主机 `/etc/exports` 或调用宿主机 `rpcbind`**。

服务端架构（两个容器共用 `rdk-x5-netboot-server:<suite>` 镜像，由 `make netboot` 自动构建启动）：

- `rdk-x5-netboot-nfs`：独立 bridge 网络命名空间（`--privileged`）跑内核 `nfsd` 与容器内部 `rpcbind`，仅映射固定 `2049`（NFS）和 `20048`（mountd）端口；`nfsroot` 显式指定 `port`/`mountport` 绕过宿主机 111 端口 `rpcbind`。停止时自动 `exportfs -ua` 并 `rpc.nfsd 0`（保持容器 `rpcbind` 到最后，避免内核服务注销 RPC 10s 超时卡死退出），清理后内核无残留导出。
- `rdk-x5-netboot-tftp`：`network_mode: host` 直绑宿主机网卡 IP 的 UDP/69（非 `--privileged`），避免 TFTP 随机 TID 源端口经过 bridge NAT 丢包；只读挂载 TFTP 目录。

使用步骤（板子需接**有线网线**到本机所在局域网；U-Boot 与内核挂载 NFS 根分区都不走 Wi-Fi）：

```bash
# 1. 同步现有 KERNEL_OUT / ROOTFS 产物、生成 netboot boot.scr、构建镜像并启动容器
make netboot
# 服务 IP 默认按宿主默认路由自动探测；可显式指定：make netboot NETBOOT_SERVER_IP=192.168.0.10

# 2. 一次性把网络引导脚本写入现有 SD 卡（二选一）：
#    a) 板子先用 SD 正常开机联网，通过 SSH 安装（自动把 /boot/boot.scr 备份为 /boot/boot.scr.sd）：
make netboot-install-sd TARGET=sunrise@192.168.0.x
#    b) 或用读卡器把 SD ext4 根分区挂到本机后安装：
# make netboot-install-sd SD_ROOT=/path/to/mounted-rootfs

# 3. 板子重启即走网络启动：TFTP 拉 Image + DTB，NFS 挂 WORK_DIR/netboot/rootfs 作为 /。
#    TFTP/DTB 下载失败会自动 source SD 上的 /boot/boot.scr.sd 回退到原 SD 系统。
```

日常迭代（容器 bind mount 目录，同步即对容器实时生效，无需重启容器）：

- **改内核**：`make kernel && make netboot-sync`，然后板端 `sudo reboot`。`netboot-sync` 同时把新 `Image`/`hobot/*.dtb` 放进 TFTP、把模块同步进 NFS rootfs 并跑 `depmod`（模块与内核自动保持一致）。
- **改 rootfs**：直接改本机导出目录 `$WORK_DIR/netboot/rootfs`（与构建用 `$ROOTFS` 隔离，默认增量同步不会删你在板上对 NFS rootfs 装的软件/配置）。需要从构建 rootfs 完全重建导出副本时加 `SYNC_ROOTFS=1`。
- **IP 策略**：U-Boot TFTP 阶段默认用静态 IP（默认取服务器同网段 `.77`，避免部分路由器不应答 U-Boot DHCP 导致几分钟超时；可用 `NETBOOT_UBOOT_IP=192.168.0.x` 指定，或 `NETBOOT_UBOOT_IP=dhcp` 切回 U-Boot DHCP）。进入 Linux 内核后默认用 `ip=dhcp` 从局域网网关获取板端 IP（NFS 服务器地址写死为本机 IP，不依赖 DHCP `serverip`）。想固定板端 Linux IP 可加 `NETBOOT_IP=192.168.0.x`（生成 `ip=<ip>::<gateway>:<netmask>:rdk-x5:eth0:off` 传给内核，可用 `make netboot-install-sd` 把更新后的脚本写回 SD 卡）。
- **彻底拔掉 SD 卡验证（不落 U-Boot env 改动）**：进 U-Boot 命令行执行（或串口操作）：
  `setenv ipaddr <未被占用的同网段静态IP>; setenv serverip <本机IP>; tftp ${scriptaddr} boot.scr; source ${scriptaddr}`
  （脚本会先用 TFTP 拉 DTB，无 SD 时跳过 `config.txt` overlay）。验证稳定后再考虑改 SPI NAND 上的 U-Boot `bootcmd` 持久化。
- **回退与关停**：恢复 SD 引导执行 `make netboot-restore-sd TARGET=sunrise@<板子IP>`（会把 SD 卡上的 `boot.scr.sd` 还原回 `boot.scr`，板子当前从 NFS 运行时也会自动找到并临时挂载 SD 分区操作），然后板子重启；本机关停服务用 `make netboot-down`，查看状态用 `make netboot-status`。

## 板上启动与验收

镜像默认保持 `/home/sunrise` 干净。需要压测或扫描线验收时，先执行 `make deploy-tools TARGET=sunrise@192.168.0.x` 推送工具，再在板上运行：

```bash
~/rdk-wayland/run-chromium
RDK_MODE=1920x1080@30Hz ~/rdk-wayland/run-chromium
RDK_MODE=1920x1080@60Hz ~/rdk-wayland/run-chromium

~/rdk-wayland/verify bands
~/rdk-wayland/verify heavy 20
```

若桌面正在占用 DRM（greetd 桌面 profile），先 `sudo systemctl stop greetd` 再跑独立基准，跑完 `sudo systemctl start greetd` 恢复。

## 桌面与远程桌面摘要（`PROFILE=desktop`）

- **登录与会话**：greetd 在 VT1 首次自动登录 `$BOARD_USER`（默认 `sunrise`，由 `templates/greetd.config.toml` 渲染）进入 `/usr/local/bin/rdk-desktop-session`（labwc 0.20.2 + `wf-panel-pi` + `pcmanfm-pi` + `lxterminal` + `geany` + `lxpolkit` + `xsettingsd` + PipeWire 音频，PiXtrix 主题），注销后回到图形登录界面 `gtkgreet`（在轻量 `labwc` greeter 会话 `/usr/local/bin/rdk-greeter-session` 中运行，由 `_greetd` 用户执行）；`getty@tty1` 已 mask。首次构建即写入干净的 `~/.config` 种子（源自 `/etc` 配置），无任何旧桌面迁移逻辑。
- **APT 白名单 pin**：默认 `archive.raspberrypi.com` 优先级 `-1`，仅白名单（`labwc`、`libwlroots-0.20`、`wayvnc 0.10.x` 及配套 `libneatvnc1`/`libaml1`/FFmpeg、面板插件、`pcmanfm-pi`、`PiXtrix` 等）以 `990` 放行；`libwayland*` 单独从 `trixie-backports` 以 `990` 安装；Mesa、Chromium 等保持 Debian 源。`gpgv` 在安装 RPi 源之前装好并通过 `99rpi-gpgv` 验签。
- **显示与 Headless VNC**：默认 `RDK_DESKTOP_MODE=1280x720@60Hz`（`dc8000Nano` 0-underflow 实测模式），autostart 通过 `wlr-randr` 和 kanshi 处理热插拔模式保持。未接 HDMI 时自动切 `WLR_BACKENDS=headless` + `NOOP-fallback` 虚拟输出，wayvnc 仍可 GPU 合成抓屏。
- **wayvnc 0.10.x**：采用 RPi 原生 systemd 服务与 `SCM_RIGHTS` fd 传递附着桌面 Wayland socket；首次开机由 `wayvnc-generate-keys.service` 生成独立密钥（镜像内不预生成 `.pem`）。认证启用 PAM 系统账号密码（`pam_unix` + `pam_allow_desktopuser.so`），监听 `5900`（`::` 双栈），支持 RSA-AES 与 VeNCrypt/TLS（`relax_encryption=true`，兼容 TigerVNC/RealVNC/Remmina/macOS 屏幕共享）。登录凭据为 Linux 账号（如 `sunrise` 及其密码）。

```bash
systemctl status wayvnc wayvnc-control
sudo wayvncctl -S /run/wayvnc/wayvncctl.sock output-list
sudo systemctl restart wayvnc
```

## 深入文档

- [架构与构建流程说明](docs/architecture.md)
- [桌面栈设计与 APT pin 细节](docs/desktop.md)
- [开源 GPU / 显示栈排查与修复说明](docs/hardware/etnaviv-x5.md)
- [RDK 官方生态兼容性审计](docs/research/rdk-ecosystem-compatibility.md)
- [官方套件组成清单与移植分级](docs/research/official-suite-inventory.md)
- [看门狗硬复位进 BootROM 根因审计](docs/research/hard-reset-bootrom-audit.md)
- [GC8000L TS / MMUv2 现场取证报告](docs/research/gc8000l-forensic-report.md)
