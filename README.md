# RDK X5 · Debian 13 (Trixie) + 开源 GPU（etnaviv / Mesa 26.3.3）+ Wayland

面向 D-Robotics RDK X5（Horizon Sunrise 5，Vivante GC8000L rev `0x6214` + `vs-drm` `dc8000Nano`）的开源图形栈与 Debian 13 (Trixie) arm64 构建脚本、Mesa 交叉构建配方、Wayland/Chromium 验收工具与技术取证文档。

- **配套内核仓库**：[GreenTeodoro839/x5-kernel](https://github.com/GreenTeodoro839/x5-kernel)（`etnaviv-wayland` 分支，基于 `D-Robotics/x5-kernel` `3.5.0` 6.1.83）
- **核心目标**：以开源内核 `etnaviv` + Mesa 26.3.3（`kmsro` / `vs-drm`）替代闭源 `galcore` + X11，实现稳定无闪烁的 Wayland（Cage / Weston / labwc 桌面）硬件合成与 Chromium WebGL 硬件渲染，并修复 RDK X5 `sudo reboot` 掉入 BootROM、冷启动 Weston 选错 YUV-only CRTC、GC8000L 跨 PTA MMUv2/BLT/TS 隔离等问题。
- **默认桌面**（`DESKTOP=1`）：labwc 0.20.2 + 树莓派 OS (Trixie) Wayland 桌面壳（`wf-panel-pi` / `pcmanfm-pi` / `PiXtrix` 主题图标光标 / `xsettingsd`）+ greetd 自动登录 + wayvnc 远程桌面（支持无显示器 headless VNC 启动）与 XWayland/GLX 兼容层，零 Xfce 组件。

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
├── Makefile                     # 唯一统一构建/部署/打包/校验入口（避免手工命令与发布产物漂移）
├── scripts/
│   ├── build-kernel.sh          # 从 x5-kernel 仓库构建并导出 Image/DTB/modules + BUILD_MANIFEST.txt
│   ├── build-trixie-rootfs.sh   # 幂等构建 Debian 13 (Trixie) arm64 rootfs（DESKTOP=1 默认叠加 labwc+树莓派 Wayland 桌面）
│   ├── pack-sdcard.sh           # 生成 MBR 可刷写 SD 卡镜像、内嵌 /etc/rdk-x5-build-manifest.txt 与 .sha256
│   ├── verify-image.sh          # 只读 loop 挂载逐项校验镜像与仓库/KERNEL_OUT 逐字节一致（含桌面栈与 libGLX）
│   └── deploy-board.sh          # 仅从 KERNEL_OUT 与仓库部署到开发板，不手传临时文件
├── desktop/                     # labwc 0.20.2 + 树莓派 Wayland 桌面壳 + wayvnc + greetd 配置模板（DESKTOP=1 时安装）
│   ├── rdk-desktop.default      # -> /etc/default/rdk-desktop（输出模式 / Headless 虚拟输出分辨率）
│   ├── bin/rdk-desktop-session  # -> /usr/local/bin（DRM/headless 后端选择 + 会话环境 + exec labwc）
│   ├── labwc/                   # rc.xml / menu.xml / environment / autostart -> /etc/xdg/labwc + ~/.config/labwc
│   ├── apt/                     # RPi 源 GPG key、DEB822 raspi.sources、白名单 pin、backports libwayland pin、gpgv 配置
│   ├── wf-panel-pi/             # wf-panel-pi.ini（面板布局）-> /etc/xdg/wf-panel-pi + ~/.config/wf-panel-pi
│   ├── pcmanfm/                 # pcmanfm.conf / desktop-items-0.conf -> /etc/xdg/pcmanfm/default + ~/.config/pcmanfm/default
│   ├── gtk/                     # gtk-3.0-settings.ini（PiXtrix）-> /etc/gtk-3.0 + ~/.config/gtk-3.0
│   ├── xsettingsd/              # xsettingsd.conf -> /etc/xsettingsd + ~/.config/xsettingsd
│   ├── glib-schemas/            # 10_rdk-desktop.gschema.override（PiXtrix 接口默认值）
│   ├── chromium/rdk-wayland     # -> /etc/chromium.d/rdk-wayland（Chromium Wayland/GLES/WebGL 旗标）
│   ├── wayvnc/                  # /etc/wayvnc/config + 极简 wayvnc/wayvnc-control systemd drop-in（直用 RPi wayvnc 0.10.x 原生服务）
│   └── greetd/config.toml       # -> /etc/greetd/config.toml（VT1 自动登录 + tuigreet 登录回退）
├── mesa/
│   ├── Dockerfile               # Debian Trixie 多架构交叉编译环境（含 wayland-protocols 1.49）
│   ├── build-mesa.sh            # 一键交叉编译 Mesa 26.3.3 并打包 overlay 目录
│   ├── aarch64-cross.ini        # Meson aarch64 交叉编译配置
│   ├── 0001-dril-add-vs-drm-display-driver.patch       # 为 dril/kmsro 注册 vs-drm 显示后端
│   ├── 0002-etnaviv-guard-ts-compress-with-ts-valid.patch  # 校验 level TS 有效性再启用压缩位
│   ├── 00-mesa263.conf          # /etc/ld.so.conf.d/00-mesa263.conf
│   └── 10_mesa263.json          # /usr/share/glvnd/egl_vendor.d/10_mesa263.json
├── tools/rdk-wayland/           # 板上 Wayland/Chromium 启动与自动化扫描输出验收工具
│   ├── run-chromium             # 按模式自动选 Cage(720p60/1080p30) 或 Weston RG16(1080p60)
│   ├── verify                   # 自动化回归验收（bands / heavy / underflow / dmesg 检查）
│   ├── check-scanout.py         # DRM 主平面色带像素采样校验
│   ├── weston-rgb565.ini        # 1080p60 RGB565 低带宽配置
│   ├── bands.html               # 四色带扫描验证页
│   └── webgl-bench.html         # 10 万粒子 WebGL 压测页
├── boot/boot.cmd                # RDK X5 U-Boot 启动脚本（用于生成 boot.scr）
├── systemd/                     # RDK X5 板载 Wi-Fi 天线切换 + 首启根分区在线自动扩容服务与脚本
├── docs/
│   ├── ETNAVIV-X5.md                  # 开源 GPU / 显示栈排查、修复与验收总文档
│   ├── fable-forensic-report.md       # GC8000L TS/MMUv2 devcoredump 取证分析
│   ├── rdk-ecosystem-compatibility.md # RDK 官方生态（BPU / MIPI camsys / N2D / TROS）兼容性审计
│   └── hard-reset-bootrom-audit.md    # 看门狗硬复位进 BootROM 与官方系统对比审计
└── legacy-x11-galcore/          # 早期官方 Ubuntu 22.04 + 闭源 galcore X11 方案留档（仅参考）
```

## 统一构建、部署与发布工作流（单一真源）

所有内核编译、Mesa 构建、rootfs 同步、开发板部署和 SD 卡镜像打包统一通过本仓库顶层 [`Makefile`](Makefile) 执行，**避免手工拼接编译命令或在仓库外手改文件导致“板上测试的版本”与“GitHub 发布的版本”漂移**。每次构建与打包都会自动把两个仓库的精确 commit SHA 与产物 SHA-256 写入镜像内的 `/etc/rdk-x5-build-manifest.txt`。

```bash
# 查看两个仓库（x5-kernel 与本仓库）的当前 git 状态与最新构建清单
make status

# 1. 编译并导出内核（首次或改配置时加 RECONFIG=1，自动合并 rdk_x5_etnaviv.fragment）
make kernel

# 2. 交叉编译 Mesa 26.3.3（含 vs-drm + M1 补丁）
make mesa

# 3. 同步/构建 Debian 13 (Trixie) rootfs（DESKTOP=1 默认叠加 labwc 0.20.2 + 树莓派
#    Wayland 桌面壳 + wayvnc + greetd；DESKTOP=0 保持 100% 纯 Debian 最小 Kiosk rootfs）
make rootfs               # DESKTOP=1 -> /mnt/rdk-build/rootfs-trixie-desktop
make rootfs DESKTOP=0    # 最小化  -> /mnt/rdk-build/rootfs-trixie

# 4. 打包 SD 卡镜像并执行只读 loop 挂载校验
make image && make verify-image

# 一键全量构建 + 打包 + 校验（发布正式版请用 make release-all，会强制要求两个仓库工作树干净）
make all
make release-all

# 仅从构建产物/本仓库部署到在线开发板（不手传临时 /tmp/*.ko）
make deploy-kernel BOARD=sunrise@192.168.0.x
make deploy-module MODULE=kernel/drivers/media/platform/chips-media/wave5/wave5.ko BOARD=sunrise@192.168.0.x
make deploy-tools  BOARD=sunrise@192.168.0.x
```

> **说明**：
> - 路径变量均可通过 `KERNEL_SRC=... MESA_ROOT=... ROOTFS=... IMG=... MIRROR=...` 覆盖（默认对接 `/mnt/rdk-build/` 目录布局）；
> - `DESKTOP` 默认为 1（桌面镜像），`DESKTOP=0` 构建最小化 Kiosk 镜像；两种构建自动使用不同的
>   `ROOTFS`/`IMG` 路径（`rootfs-trixie-desktop` / `rdk-x5-trixie-etnaviv-desktop.img` 与
>   `rootfs-trixie` / `rdk-x5-trixie-etnaviv.img`），互不交叉污染；`pack-sdcard.sh` 按实际
>   rootfs 大小 + 1 GiB 预留自动计算镜像尺寸，桌面 rootfs 变大无需任何调整；
> - `BOARD_REF/firmware` 用于从官方系统复制板载 Wi-Fi/BT 闭源固件（本仓库不直接分发厂商闭源二进制固件）；
> - `build-trixie-rootfs.sh` 已将 `wlr-randr` 加入基础图形包，新构 rootfs 原生自带 `/usr/bin/wlr-randr`；
> - 系统默认在 `/etc/environment` 写入 `ETNA_MESA_DEBUG=no_ts` 以规避 Mesa GC8000L rev `0x6214` 同进程 TS 页表/花屏问题，排查时可通过 `ETNA_MESA_DEBUG=""` 临时覆盖；
> - 无论 `DESKTOP=1` 还是 `DESKTOP=0`，系统均内置 `rdk-grow-rootfs.service`（`growpart` + `resize2fs`，挂载于 `local-fs.target` 之前）：刷入更大容量 SD 卡（或迁移至更大卡）后**首次开机自动在线把根分区与 ext4 扩容至整卡容量，无需二次重启**；若磁盘尾部已手动建有其他分区则自动跳过，已扩容后每次开机仅做毫秒级 sysfs 检查无额外写入。

## 板上启动与验收

镜像默认保持 `/home/sunrise` 干净（不预装测试/压测文件）；需要做 Wayland/WebGL 压测或扫描验收时，在开发机执行 `make deploy-tools BOARD=sunrise@192.168.0.x` 按需推送后再运行：

```bash
~/rdk-wayland/run-chromium
RDK_MODE=1920x1080@30Hz ~/rdk-wayland/run-chromium
RDK_MODE=1920x1080@60Hz ~/rdk-wayland/run-chromium

# 自动化回归验收
~/rdk-wayland/verify bands
~/rdk-wayland/verify heavy 20
RDK_MODE=1920x1080@60Hz ~/rdk-wayland/verify bands
```

## 桌面会话：labwc 0.20.2 + 树莓派 Wayland 桌面壳 + wayvnc + greetd（DESKTOP=1 默认）

`DESKTOP=1` 镜像开机即进入完整 Wayland 桌面：**greetd** 在 VT1 首次开机通过
`[initial_session]` 自动以 `sunrise` 登录并启动 `/usr/local/bin/rdk-desktop-session`
（labwc 0.20.2 窗口管理器 + `wf-panel-pi` 面板（smenu 菜单 / 启动器 / 窗口列表 /
托盘 / 蓝牙 / `wfplug-netman` 网络 / `wfplug-volumepulse` 音量 / 时钟）+
`pcmanfm-pi` 桌面图标与壁纸 + `lxterminal` 终端 + `geany` 编辑器 + `lxpolkit`
授权代理 + `xsettingsd` + PipeWire/pavucontrol 音频），GTK/Qt 主题为 PiXtrix。
注销桌面后回到 `tuigreet` 文字登录界面（Debian greetd 的 `_greetd` 系统用户），
再次输入 sunrise 密码即可重新进入桌面。`getty@tty1` 已被 mask，不会与 greetd
抢占 VT1。桌面完全不包含任何 Xfce 组件。

**软件源与严格 APT 白名单 pin**：`DESKTOP=1` 才会写入 `archive.raspberrypi.com`
（`desktop/apt/raspi.sources` DEB822 + `Signed-By` 固定 keyring）与
`20-raspberrypi` pin（默认 `Package: *` 优先级 `-1`，仅白名单内的 `labwc 0.20.2`、
`libwlroots-0.20`、`wayvnc 0.10.x`（及 `libneatvnc1`/`libaml1`/配套 FFmpeg `8:7.1.6`）、
面板插件、`pcmanfm-pi`、`PiXtrix` 等包以 `990` 放行）。`wayvnc` 未使用的 `raspi-config`
依赖通过 0 文件虚拟包 `rdk-wayvnc-no-raspi-config`（`Provides: raspi-config`）满足，
不安装任何 `raspi-config`/`raspi-utils` 包且保持 `apt`/`dpkg` 依赖完全一致；
`mesa*`、`chromium*`、`rpd-common`、`raspi-config*` 均保持屏蔽/Debian 原源；
`libwayland*` 通过 `11-wayland-backports` 单独从 Debian `trixie-backports`（`1.26.0`）
以 `990` 满足 `libwlroots-0.20` 版本要求。另外 Debian Trixie 默认的 `sqv` 会因 2026-02-01
后的 SHA-1 自签策略拒绝 RPi 签名密钥，故 `99rpi-gpgv` 指定 APT 使用 `/usr/bin/gpgv`
完成验签（不关闭任何签名校验）。`DESKTOP=0` 会清理全部 RPi 源/pin/key 文件，保持
100% 纯 Debian Trixie。

**从旧 Xfce 桌面 rootfs 迁移**：构建脚本在 `DESKTOP=1` 下会先通过 `dpkg-query`
筛出已安装的旧 Xfce 包并 `apt-get purge` + `autoremove --purge`，删除
`/etc/xdg/xfce4` 和 `~/.config/xfce4`；若检测到旧版用户种子（`autostart` 含
`xfce4-panel` 或 `gtk-3.0/settings.ini` 为 `Adwaita`），会先删除这四个旧
`labwc` 文件与 `settings.ini` 再重新播种；之后再次构建严格非破坏式保留用户修改。
更多细节见 [`desktop/README.md`](desktop/README.md)。

**显示模式与带宽**：`/etc/default/rdk-desktop` 默认 `RDK_DESKTOP_MODE=1280x720@60Hz`
（`dc8000Nano` 重负载 0-underflow 实测模式），labwc autostart 用 `wlr-randr` 应用；
显示器不支持所选模式时自动回退到仅分辨率或显示器 preferred 模式。可改
`1920x1080@30Hz`（同为实测 0-underflow）或 `native`（保持显示器首选模式；
`1920x1080@60Hz` 重 GPU 负载下可能 underflow，如需 1080p60 请用下文 Kiosk 方式）。

**无显示器 Headless VNC 启动**：开机未接 HDMI 时，`rdk-desktop-session` 扫描
`/sys/class/drm/card*/…status` 发现无已连接连接器，自动改用 `WLR_BACKENDS=headless`
+ `WLR_LIBINPUT_NO_DEVICES=1`，labwc 通过 `LABWC_FALLBACK_OUTPUT=NOOP-fallback`
创建 1280x720@60Hz 虚拟输出（etnaviv 渲染节点仍被 wlroots gles2 正常使用，VNC 画面
仍是 GPU 合成），wayvnc 照常工作——插着网线不接显示器也能远程进桌面。

**wayvnc 远程桌面**：直接采用树莓派 Trixie 源的 **`wayvnc 0.10.2` + `libneatvnc1 1.0.4` + `libaml1 1.0.0`** 及其原生 systemd 服务（`/usr/lib/systemd/system/wayvnc{,-control,-generate-keys}.service`、`/usr/sbin/wayvnc-control.py`、`/etc/pam.d/wayvnc` + `pam_allow_desktopuser.so`），彻底摆脱 Debian 0.9.1-1 的控制协议 SEGV 问题与自维护胶水脚本。开机由 `wayvnc-generate-keys.service` 首次生成独立密钥（`/etc/wayvnc/*.pem`，不预置进镜像）；`wayvnc.service` 通过极简 RDK X5 drop-in（`/etc/systemd/system/wayvnc.service.d/rdk-x5.conf`）设置 `ETNA_MESA_DEBUG=no_ts` 并直接运行 `wayvnc --detached --gpu --render-cursor`（跳过树莓派专用的 `WAYVNC_CMA` 与 `/etc/default/keyboard` 包装脚本）；`wayvnc-control.service` 以 `SCM_RIGHTS` fd 传递方式附着到活跃桌面用户的 Wayland socket（无需 `CAP_DAC_OVERRIDE`），HDMI 热插拔/合成器重启后自动重新附着。

VNC 登录启用 **PAM 系统账号密码认证**（如用户 `sunrise` 及其系统密码，可用 `passwd`
修改）。默认双栈监听 `::` 端口 `5900`（IPv4/IPv6 均可连，改 `/etc/wayvnc/config` 后
`sudo systemctl restart wayvnc`）。同时启用 **RSA-AES**（PKCS#1）与 **VeNCrypt/TLS**
并开放 `relax_encryption`：TigerVNC、RealVNC、Remmina、noVNC 及 macOS「屏幕共享」均可连接。

```bash
systemctl status wayvnc wayvnc-control        # 查看 systemd 常驻服务状态
sudo wayvncctl -S /run/wayvnc/wayvncctl.sock output-list   # 查看当前抓帧输出
sudo wayvncctl -S /run/wayvnc/wayvncctl.sock client-list   # 查看在线客户端
sudo systemctl restart wayvnc                 # 修改 /etc/wayvnc/config 后重启生效
passwd                                        # 修改系统密码（PAM 即时同步到 VNC）
journalctl -u wayvnc -u wayvnc-control -f     # 跟踪 VNC 日志
sudo systemctl disable --now wayvnc wayvnc-control         # 关闭并禁用 VNC
```

**GLX / X11 兼容**：labwc 常驻 XWayland（`<xwaylandPersistence>yes</xwaylandPersistence>`），
配合 Mesa 26.3.3 overlay 的 `libGLX_mesa.so.0`（`-Dglx=dri`），X11/GLX 应用经
XWayland 获得硬件 GL；`verify-image.sh` 会同时校验 `libGLX_mesa.so.0` 及其在
`ld.so.cache` 中的登记。

**跑独立 Kiosk / 1080p60 基准时**：greetd 桌面独占 DRM，需先停掉再从 TTY/SSH 运行
`~/rdk-wayland/verify`：

```bash
sudo systemctl stop greetd      # 释放 VT1 与 DRM（桌面会话一并退出）
~/rdk-wayland/verify bands      # 或 run-chromium 1080p60 Weston RG16 基准
sudo systemctl start greetd     # 跑完恢复自动登录桌面
```

**`DESKTOP=0` 最小化构建**：`make rootfs DESKTOP=0 && make image DESKTOP=0 &&
make verify-image DESKTOP=0` 产出不含桌面栈的原始 Kiosk rootfs/镜像（路径自动切回
`rootfs-trixie` / `rdk-x5-trixie-etnaviv.img`），两种构建互不影响。

## 深入文档

- [开源 GPU / 显示栈排查与修复说明](docs/ETNAVIV-X5.md)
- [RDK 官方生态（BPU / MIPI 摄像头 / N2D / TROS）兼容性审计](docs/rdk-ecosystem-compatibility.md)
- [看门狗硬复位进 BootROM 根因审计](docs/hard-reset-bootrom-audit.md)
- [GC8000L TS / MMUv2 现场取证报告](docs/fable-forensic-report.md)
