# RDK X5 · Debian 13 (Trixie) + 开源 GPU（etnaviv / Mesa 26.3.3）+ Wayland

面向 D-Robotics RDK X5（Horizon Sunrise 5，Vivante GC8000L rev `0x6214` + `vs-drm` `dc8000Nano`）的开源图形栈与 Debian 13 (Trixie) arm64 构建脚本、Mesa 交叉构建配方、Wayland/Chromium 验收工具与技术取证文档。

- **配套内核仓库**：[GreenTeodoro839/x5-kernel](https://github.com/GreenTeodoro839/x5-kernel)（`etnaviv-wayland` 分支，基于 `D-Robotics/x5-kernel` `3.5.0` 6.1.83）
- **核心目标**：以开源内核 `etnaviv` + Mesa 26.3.3（`kmsro` / `vs-drm`）替代闭源 `galcore` + X11，实现稳定无闪烁的 Wayland（Cage / Weston）硬件合成与 Chromium WebGL 硬件渲染，并修复 RDK X5 `sudo reboot` 掉入 BootROM、冷启动 Weston 选错 YUV-only CRTC、GC8000L 跨 PTA MMUv2/BLT/TS 隔离等问题。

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
├── scripts/
│   ├── build-trixie-rootfs.sh   # 幂等构建 Debian 13 (Trixie) arm64 rootfs（支持叠加 Mesa 与 Wayland 工具）
│   └── pack-sdcard.sh           # 生成 MBR (p1 CONFIG FAT32 + p2 rootfs ext4) 可刷写 SD 卡镜像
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
├── systemd/                     # RDK X5 板载 Wi-Fi 天线切换服务与脚本
├── docs/
│   ├── ETNAVIV-X5.md                  # 开源 GPU / 显示栈排查、修复与验收总文档
│   ├── fable-forensic-report.md       # GC8000L TS/MMUv2 devcoredump 取证分析
│   ├── rdk-ecosystem-compatibility.md # RDK 官方生态（BPU / MIPI camsys / N2D / TROS）兼容性审计
│   └── hard-reset-bootrom-audit.md    # 看门狗硬复位进 BootROM 与官方系统对比审计
└── legacy-x11-galcore/          # 早期官方 Ubuntu 22.04 + 闭源 galcore X11 方案留档（仅参考）
```

## 快速构建流程

### 1. 编译内核（`etnaviv-wayland` 分支）
```bash
git clone -b etnaviv-wayland https://github.com/GreenTeodoro839/x5-kernel.git
ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- make -C x5-kernel O=kbuild \
    hobot_x5_rdk_ubuntu_defconfig etnaviv.config
ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- make -C x5-kernel O=kbuild -j$(nproc) Image dtbs modules
```
按需将 `Image`、`arch/arm64/boot/dts/hobot/x5-*.dtb` 和 `INSTALL_MOD_STRIP=1 modules_install` 产物导出到 `out/kernel/`。

### 2. 交叉编译 Mesa 26.3.3
```bash
./mesa/build-mesa.sh ./out/mesa-26.3.3-root
```

### 3. 构建 Debian 13 (Trixie) Rootfs 并打包 SD 卡镜像
```bash
sudo ROOTFS=/path/to/rootfs-trixie \
     BOARD_REF=/path/to/board-ref \
     MESA_ROOT=./out/mesa-26.3.3-root \
     ./scripts/build-trixie-rootfs.sh

sudo ./scripts/pack-sdcard.sh /path/to/out/kernel /path/to/rootfs-trixie ./rdk-x5-trixie-etnaviv.img
```
> **说明**：
> - `BOARD_REF/firmware` 用于从官方系统复制板载 Wi-Fi/BT 闭源固件（本仓库不直接分发厂商闭源二进制固件）；
> - `tools/rdk-wayland/run-chromium` 在 Cage 模式下依赖 `wlr-randr`（在 Debian Trixie 板上执行 `sudo apt install wlr-randr` 即可，或将其 arm64 二进制放在 `~/rdk-wayland/` 同目录）；
> - 系统默认在 `/etc/environment` 写入 `ETNA_MESA_DEBUG=no_ts` 以规避 Mesa GC8000L rev `0x6214` 同进程 TS 页表/花屏问题，排查时可通过 `ETNA_MESA_DEBUG=""` 临时覆盖。

## 板上启动与验收

```bash
~/rdk-wayland/run-chromium
RDK_MODE=1920x1080@30Hz ~/rdk-wayland/run-chromium
RDK_MODE=1920x1080@60Hz ~/rdk-wayland/run-chromium

# 自动化回归验收
~/rdk-wayland/verify bands
~/rdk-wayland/verify heavy 20
RDK_MODE=1920x1080@60Hz ~/rdk-wayland/verify bands
```

## 深入文档

- [开源 GPU / 显示栈排查与修复说明](docs/ETNAVIV-X5.md)
- [RDK 官方生态（BPU / MIPI 摄像头 / N2D / TROS）兼容性审计](docs/rdk-ecosystem-compatibility.md)
- [看门狗硬复位进 BootROM 根因审计](docs/hard-reset-bootrom-audit.md)
- [GC8000L TS / MMUv2 现场取证报告](docs/fable-forensic-report.md)
