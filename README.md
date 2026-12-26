# RDK X5 · Debian 13 (Trixie) + etnaviv GPU + Wayland 镜像构建框架

> **已归档**。自制 rootfs 停止维护。后续项目使用官方 RDK OS，以保留原厂多媒体和硬件支持。以下内容仅记录实验结果，最后收录的 NV12 补丁未随归档重新构建验证。

面向 D-Robotics RDK X5（Horizon Sunrise 5，Vivante GC8000L rev `0x6214` + `vs-drm` `dc8000Nano`）的轻量级 Debian 13 (Trixie) arm64 镜像构建框架：以开源内核 `etnaviv` + Mesa 26.3.3（`kmsro` / `vs-drm`）替代闭源 `galcore` + X11，实现稳定无闪烁的 Wayland 硬件合成与 Chromium WebGL 硬件加速。

- **配套内核仓库**：[GreenTeodoro839/x5-kernel](https://github.com/GreenTeodoro839/x5-kernel)（`etnaviv-wayland` 分支，基于 `D-Robotics/x5-kernel` `3.5.0` 6.1.83）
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
│   ├── versions.env             # 唯一上游版本来源（DEBIAN_SUITE、TARGET_ARCH、MESA_VERSION、WAYLAND_PROTOCOLS_VERSION）
│   ├── common.mk                # 引入 versions.env 与 local.mk，定义仓库内默认路径与默认参数
│   └── profiles/                # minimal.mk / kiosk.mk / desktop.mk（定义 STAGES 列表）
├── boards/rdk-x5/               # 板级 board.mk（BOARD_HOSTNAME/BOARD_USER 等）、boot.cmd 与板级 overlay/（fstab/模块/固件扩容服务等）
├── packages/                    # 自定义编译产物配方（绝不内联在 stage 脚本里直接调编译器）
│   ├── mesa/                    # Dockerfile + patches/ + overlay/（00-rdk-mesa.conf、10_rdk_mesa.json）+ 内容哈希 build.sh
│   ├── rdk-rpcc-about/          # RDK X5 原生 rpcc About 插件（Makefile 交叉编译 + 防路径泄漏校验）
│   └── rdk-wayvnc-compat/       # 空虚拟包 rdk-wayvnc-no-raspi-config（满足 RPi wayvnc 依赖）
├── stages/                      # Rootfs 阶段：overlay/（或 templates/）+ packages.list + services.list + pre/post-install.sh + verify.sh
│   ├── 00-bootstrap/            # 生成/复用缓存 debootstrap tarball 与 .meta.json，全新解包 rootfs
│   ├── 10-base/                 # Debian 源、基础系统包、按 BOARD_HOSTNAME/BOARD_USER 生成 hostname/hosts/sudoers/密码
│   ├── 20-hardware/             # 板级 overlay、boot.scr、固件、growpart 扩容服务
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
- **主机名、用户与密码**：`/etc/hostname`、`/etc/hosts`（含 tab 分隔的 `127.0.1.1` 条目）、`/etc/sudoers.d/10-${BOARD_USER}`（`0440`）均由 `BOARD_HOSTNAME`/`BOARD_USER` 动态生成；greetd 从 `stages/50-desktop/templates/greetd.config.toml` 替换 `@BOARD_USER@` 渲染到 `/etc/greetd/config.toml` 并在 `verify.sh` 中比对。`make rootfs` 不会回显或向 `sudo` 命令行传 `BOARD_PASSWORD=...`：若指定 `BOARD_PASSWORD_FILE` 则直接传给脚本，否则把 `BOARD_PASSWORD` 写入临时 `0600` 文件并用 `trap` 清理。独立直接运行脚本时，无 `BOARD_PASSWORD_FILE` 才回退到 `BOARD_PASSWORD`（默认 `sunrise`）。
- **Bootstrap 缓存元数据**：`00-bootstrap` 维护 `cache/bootstrap/${DEBIAN_SUITE}-${TARGET_ARCH}.meta.json`（suite、arch、`minbase` variant、mirror、`created_utc`、`tar_sha256` 及干净 rootfs 的包版本字典）。执行 `make rootfs REFRESH_BOOTSTRAP=1` 可强制重建 tarball 与元数据；已有 tarball 缺元数据时会从解包后的干净 rootfs 补齐。
- **纯 JSON 元数据与严格镜像校验**：`90-finalize` 用 `python3` 生成 `/etc/rdk-x5-rootfs.json`（记录 `board`、`profile`、`stages` 数组、`mesa_version`、`board_hostname`、`board_user`、`bootstrap_sha256` 等），全流程绝不 `source` rootfs/镜像里的文件。`make image` 打包前用 `json_get` 校验 `board`/`profile`/`mesa_version` 与当前参数一致，并在 manifest 中写入 `image_bootstrap_sha256`；`make verify` 显式传入期望的 `BOARD`、`PROFILE`、`STAGES`、`MESA_VERSION`、`BOARD_HOSTNAME`、`BOARD_USER` 等，由 `verify-image.sh` 用 `json_get` 严格比对一致后才按仓库期望的 `STAGES` 逐阶段执行 `verify.sh`（例如 `make PROFILE=desktop IMG=kiosk.img verify` 会立即报不匹配）。

```bash
# 0. 检查宿主机依赖工具与当前配置（缺少工具时退出码为 1）
make doctor

# 查看两个仓库（x5-kernel 与本仓库）的 git 状态与最新内核构建清单
make status

# 一键全量构建：kernel -> (mesa) -> rootfs -> image -> verify（按所选 profile 自动裁剪）
make all

# 或分步执行（默认 PROFILE=desktop）：
make kernel [RECONFIG=1]
make mesa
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
make deploy-module MODULE=kernel/drivers/media/platform/chips-media/wave5/wave5.ko TARGET=sunrise@192.168.0.100
make deploy-mesa TARGET=sunrise@192.168.0.100
make deploy-tools TARGET=sunrise@192.168.0.100

# 清理：clean 仅删 WORK_DIR；distclean 删 WORK_DIR 和 OUT_DIR（保留 CACHE_DIR）
make clean
make distclean
```

> - 内核源码默认位于 `$(CACHE_DIR)/sources/x5-kernel`，请在执行 `make kernel` 前将 `x5-kernel` 克隆到该路径（或在 `local.mk` 中指向已有内核仓库）。
> - `VENDOR_FW_DIR`（板载 Wi-Fi/BT 固件目录）与 `WAVE5_FW`（Wave5 VPU 固件文件路径）可在 `local.mk` 中指定；未提供时自动跳过。
> - `make image` 会在镜像旁生成 `.sha256`、`.manifest.txt`、`.packages.txt` sidecar 文件，并在 rootfs 内嵌入 `/etc/rdk-x5-build-manifest.txt`。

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
- [看门狗硬复位进 BootROM 根因审计](docs/research/hard-reset-bootrom-audit.md)
- [GC8000L TS / MMUv2 现场取证报告](docs/research/gc8000l-forensic-report.md)
