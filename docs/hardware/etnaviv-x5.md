# RDK X5 开源 GPU / 显示栈排查与修复说明

2026-12-24，Debian 13.8 arm64，Linux 6.1.83（`etnaviv-wayland` 分支），Mesa 26.3.3，Wayland（Cage / Weston）+ Chromium + ANGLE GLES。板上 GPU 为 Vivante GC8000L rev `0x6214`（`product_id=0x80002`, `customer_id=0x33`），显示控制器为 `vs-drm`（`dc8000Nano`）。根目录的 `RESTORE.md` 适用于早先的 Ubuntu 22.04 + X11 + 闭源 `galcore`，不适用于这套系统。

## 板上启动

在没有其他桌面占用显示器的 SSH 会话或本机终端运行。默认以 `ETNA_MESA_DEBUG=no_ts` 启动（可通过显式传 `ETNA_MESA_DEBUG=""` 覆盖），保留硬件 WebGL。可在最后传网址，不传时默认跑 20 秒本地基准。使用独立的 `~/.config/chromium-rdk` 用户目录。

- `1280x720@60Hz`（默认）与 `1920x1080@30Hz`：走 **Cage**（`XR24`，74.25 MHz 像素时钟）。
- `1920x1080@60Hz`：走 **Weston**（`kiosk-shell.so` + GL renderer + `weston-rgb565.ini`，`RG16` / RGB565 扫描输出，将 1080p60 扫描带宽减半至 ~249 MB/s 以消除显示欠载；当前固定面向 `HDMI-A-1`，注意 RGB565 在平滑渐变画面上存在 5/6/5-bit 量化色带取舍）。

```bash
~/rdk-wayland/run-chromium
RDK_MODE=1920x1080@30Hz ~/rdk-wayland/run-chromium
RDK_MODE=1920x1080@60Hz ~/rdk-wayland/run-chromium
```

板上的 `~/rdk-wayland` 与 `~/webgl-bench.html` 已同步部署。重新部署到相同驱动环境时，把工作区的 `rdk-wayland-arm64.tar.gz` 复制到板上并在用户主目录解压即可。压缩包共 8 个文件（`rdk-wayland/{run-chromium,verify,check-scanout.py,weston-rgb565.ini,bands.html,wlr-randr,wlr-randr.copyright}` 与 `webgl-bench.html`），不修改系统配置、GPU 频率或 NoC QoS。

```bash
~/rdk-wayland/verify bands
~/rdk-wayland/verify heavy 20
RDK_MODE=1920x1080@30Hz ~/rdk-wayland/verify bands
RDK_MODE=1920x1080@30Hz ~/rdk-wayland/verify heavy 15
RDK_MODE=1920x1080@60Hz ~/rdk-wayland/verify bands
RDK_MODE=1920x1080@60Hz ~/rdk-wayland/verify heavy 20
```

`verify` 使用临时浏览器配置并在结束后自动清理残留进程，需 `sudo` 读取 DRM 状态与 `dmesg`。脚本会检查：
- 输出模式、分辨率（`check-scanout.py` 同时校验目标宽高）、1080p60 下的 `format=RG16` 与 `GL renderer: Vivante GC8000`；
- `bands` 模式下连续抽样 8 帧主平面红/绿/蓝/白四色带内部像素；
- 测试前后 `Underflow cnt` 增量（`underflow_delta=0`）以及 `dmesg` / 浏览器日志中的 MMU fault、GPU hang、context lost、sync_fence 错误；
- 保留 `RDK_KEEP_LOGS=1` 可在排查时保留临时日志目录。

## 最终实测结果（#4 内核 + 最终模块 + 本地 HDMI 采集卡联合校验）

测试条件：10 万粒子、24 个光晕块（`webgl-bench.html`），默认 `ETNA_MESA_DEBUG=no_ts`，冷启动后直接开测（无需先跑 Cage）。

| 输出模式 | 合成器 / 格式 | 基准画布 | 平均 fps | 中位 / p95 帧时间 | `bands` 8 帧像素误差 | 新增 MMU / Hang / Underflow |
| --- | --- | --- | ---: | --- | --- | --- |
| `1280x720@60Hz` | Cage / `XR24` | 1280×633 | 56.2 | 16.7 / 16.8 ms | `0/13659` × 8 | 0 / 0 / 0 |
| `1920x1080@30Hz` | Cage / `XR24` | 1920×993 | 28.3 | 33.3 / 33.4 ms | `0/31284` × 8 | 0 / 0 / 0 |
| `1920x1080@60Hz` | Weston / `RG16` | 1920×1080 | 40.0 | 16.7 / 50.1 ms | `0/31284` × 8 | 0 / 0 / 0 |

同时通过本机 USB HDMI 采集卡（`/dev/video0`）对 1080p60 线端物理信号做了独立校验：
- `bands` 模式 3/3 帧四色带 **100.0% 匹配**；
- `heavy` 模式 240 帧（30 fps 连续采样）：0 黑屏、0 黄块（`0.00%`）、下半屏亮度最大帧间跳变 `0.90`，文字与粒子画面清晰无闪烁。

## 本轮定位与修复的根因汇总

### 1. `sudo reboot` 必掉进 BootROM（`CCCC` / USB DFU）——已彻底修复
- **根因**：Linux `drivers/mtd/nand/spi/core.c:1265` 的 `spinand_init()` 在探测完 GigaDevice SPI-NAND（`GD5F1GQ5RExxG`）后无条件调用 `spinand_ecc_enable(spinand, false)` 关闭了片内 ECC（`REG_CFG 0xB0` bit 4 `ECC_EN=0`），直到第一次非 raw MTD 读取才在 `spinand_ondie_ecc_prepare_io_req()` 中重新打开。SoC 热复位与 SPI-NAND `0xFF` 软复位均不会恢复 `REG_CFG`，因此 Trixie 系统（无官方 `hobot-rc` 开机跑 `hrut_count 0` 读 `/dev/mtd1`）在热重启后让 BootROM BL1 拿到 `reg_status should = 0x8`（而非冷启动的 `0x18`），在关 ECC 状态下读 BL2 连续 8 次 `Failed to checksum image id=1 (-97)` 并掉入 DFU/UART 模式。
- **修复**：修改 `drivers/mtd/nand/spi/core.c`，在 `nanddev_ecc_engine_init()` 选中片内 ECC 后立即恢复 `spinand_ecc_enable(spinand, true)`（保障异常复位也安全），并新增 `spinand_shutdown()` 在关机前恢复 `ECC_EN=1` 并清除 `CFG_QUAD_ENABLE=0`。
- **验证**：串口实测连续 3 次 `sudo reboot` 均输出与冷启动一致的 `reg_status should = 0x18` → `[verify_signature] pass.` → `hobotboot.reason=REBOOT_CMD` 并自动回到 Debian。

### 2. 冷启动直接运行 1080p60 Weston 报 `format RGB565 not supported`——已彻底修复
- **根因**：`vs-drm` 中 `hdmi-encoder` 的 `possible_crtcs=0x3` 同时挂了 `crtc-dc8000`（支持 RGB/RG16/XR24）和 `crtc-bt1120`（仅支持 YUV）。冷启动时 `HDMI-A-1` 尚未绑定 CRTC，Weston 14 逆序遍历 CRTC 列表会先挑中 `crtc-bt1120` 导致立即失败（此前碰巧先跑过 Cage 绑定了 `crtc-dc8000` 才未暴露）。
- **修复**：修改 `drivers/gpu/drm/verisilicon/vs_simple_enc.c`，默认将 `DRM_MODE_ENCODER_TMDS` 约束到 `crtc-dc8000`（新增可逆模块参数 `vs_drm.hdmi_bt1120=0`，设为 `1` 可恢复原 `0x3`）。
- **验证**：`modetest -M vs-drm -e` 确认 TMDS `possible crtcs=0x00000001`，冷启动后直接运行 `RDK_MODE=1920x1080@60Hz ~/rdk-wayland/verify bands` 一次通过。

### 3. 1080p60 `XR24` 显示欠载——官方 SD 卡对照定论
- 只读比对官方 Ubuntu 22.04 SD 卡确认：DTB（除 `gc8000` 节点外逐字节一致）、bootargs、DDRC 锁频（4266 MHz）、CMA/ION、DC8000 配置均完全一致；官方 `S98qos_config.sh` 甚至把 `dc8000_qos` 优先级从 7 降到了 0，且官方自身的 `/var/log/kern.log` 也记录了 280 次 `dc8000Nano` FIFO underflow（39 秒内 226 次）。
- 结论：1080p60 `XR24`（~497 MB/s）在重 WebGL 负载下的欠载是硬件带宽/延迟竞争，非漏配官方参数；1080p60 下采用 Weston `RG16`（~249 MB/s）实现 40 fps + 0 underflow 是当前最优解。

### 4. GC8000L rev `0x6214` Tile Status（TS）MMU fault 与 `etnaviv` 驱动修复
- **内核层已修复项**：
  - **移除坏的 K2（`vendor_ts_flush`）**：实测确认原 `vendor_ts_flush=1` 即便在双端 `no_ts` 下也会每秒挂死一次（`0x7fffbffa`）。
  - **跨 PTA 状态隔离与厂商刷新对齐**（`drivers/gpu/drm/etnaviv/etnaviv_buffer.c`）：在 `decoded` 转储中抓到 Chromium（PTA 6）遗留的 `VIVS_BLT_DEST_TS`/`BLT_SRC_TS=0xfb529000` 被 Cage（PTA 0）内核尾部的 `VIVS_BLT_SET_COMMAND=1` 误解引用导致 `status=0x1` fault。现按 vendor `gc_hal_kernel_context.c` 与 `gc_hal_kernel_hardware.c` 在 PTA 切换时清零 BLT/PE TS 寄存器（跳过 `RT[0]` 别名）、在 MMUv2 flush 后补齐 `BLT_ENABLE` 包裹的 `FE->BLT` stall，并在 `GC8000 rev 0x6214`（`PE_TILE_CACHE_FLUSH_FIX=1`）上跳过旧 `BLT_SET_COMMAND=1`。实测跨 PTA `status=0x1` fault 彻底归零，且 `no_ts` 下零性能损耗。
  - **修复 runtime PM 复位错位**（`drivers/gpu/drm/etnaviv/etnaviv_gpu.c`）：移除 `etnaviv_gpu_clk_disable()` 中每次关钟无条件调用的 `reset_control_assert()`（对齐官方 `galcore`，避免 X5 `ISO_CG_GPU3D` NOC idle 握手错位导致 `rmmod`/重载死锁）。
- **为什么默认启动器仍保留 `ETNA_MESA_DEBUG=no_ts`**：
  - 消除内核跨 PTA `status=0x1` 故障后，开启 Mesa 26.3.3 的 TS（`ETNA_MESA_DEBUG=""`）在 GC8000L rev `0x6214` 上仍存在 **Mesa 用户态同进程 TS 问题**：(a) 偶发同 PTA `status=0x2` 页表错误（如 `0xfcd60e80`/`0xfcd62780`）；(b) HDMI 实景与 `bands` 均出现可见像素/文字 tile 损坏（1080p60 `bands` 报错 `42/31284`）；(c) 重载 WebGL 帧率从 **56.2 fps 跌至 ~30 fps**。因此生产路径默认保持 `ETNA_MESA_DEBUG=no_ts` 兼具最高性能与零花屏。

## 内核提交与全新 SD 卡镜像交付

- 内核源码 `/mnt/rdk-build/src/x5-kernel`（`etnaviv-wayland` 分支）已完成 4 个分类提交，工作树干净：
  - `1f16db202` `mtd: spinand: Restore on-die ECC at init and POR config at shutdown`
  - `fcc0fd0cc` `drm/verisilicon: Bind HDMI encoder to crtc-dc8000 by default and fix plane/underflow helpers`
  - `d53142c0b` `drm/etnaviv: Isolate BLT/TS state across MMUv2 switches and skip legacy BLT flush on GC8000L 0x6214`
  - `2a095d4f8` `drm/etnaviv: Avoid asserting GPU reset in runtime clock disable`
- 全新打包的可刷写 SD 卡镜像：
  - 路径：`/mnt/rdk-build/out/rdk-x5-trixie-etnaviv.img`（名义 `2.9 GiB` / `2900 MiB`，稀疏占用 `1.6 GiB`；p1 `256 MiB` FAT32 `CONFIG`，p2 `2643 MiB` ext4 `rootfs`）
  - SHA-256：`e25579115a72a66b5b24e8c80bd9861cd683cb923548c4e7df6869320da9485e`（同目录附 `.sha256`）
  - 已通过只读 loop 挂载校验内置完整产物：
    - 新构建的 `/boot/Image`（`e0e4ddeb...`）、`/boot/hobot/x5-rdk-v1p0.dtb` 与 `/lib/modules/6.1.83/`（含 `etnaviv.ko` `86727bcb...`、`vs_drm.ko` `48817a54...`、`extra/bpu_hw_io_x5.ko` 及 `modules.dep`）；
    - Mesa 26.3.3（含已验证 M1 `libgallium-26.3.3.so` `5f55a200...`）、`/etc/ld.so.conf.d/00-mesa263.conf`、`/usr/share/glvnd/egl_vendor.d/10_mesa263.json` 并已在 chroot 中刷新 `/etc/ld.so.cache`；
    - `/etc/environment` 默认写入 `ETNA_MESA_DEBUG=no_ts`（系统级开箱即用，需要排查时可显式 `ETNA_MESA_DEBUG=""` 覆盖）；
    - `/home/sunrise/rdk-wayland/` 与 `/home/sunrise/webgl-bench.html`（UID/GID `1000:1000`）。
- 独立启动包 `rdk-wayland-arm64.tar.gz` 内全部 8 个文件与镜像及板端逐一 SHA-256 一致：
  - `96031f63...` `rdk-wayland/bands.html`
  - `12890138...` `rdk-wayland/check-scanout.py`
  - `81d0ddcc...` `rdk-wayland/run-chromium`
  - `11357db5...` `rdk-wayland/verify`
  - `c6284934...` `rdk-wayland/weston-rgb565.ini`
  - `1803679c...` `rdk-wayland/wlr-randr`
  - `74c884dc...` `rdk-wayland/wlr-randr.copyright`
  - `57d11fd0...` `webgl-bench.html`
