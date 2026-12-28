# 官方 RDK X5 套件组成清单与移植分级

本文记录对 D-Robotics 官方 RDK X5 镜像的逐包审计结果，作为把官方生态按需移植到本仓库 Debian 13（Trixie）根文件系统的依据。结论来自 dpkg 数据库、ELF 依赖和内核符号的只读检查，不依赖记忆或文档描述。

审计对象：`rdk-x5-ubuntu22-preinstalled-desktop-3.5.0-arm64.img`（Ubuntu 22.04.5，kernel 6.1.83，官方内核提交 `6e685bd2a`）。

从镜像导出的参考文件（构建机本地，不入库）：

| 文件 | 内容 |
|---|---|
| `board-ref/official-dpkg-status` | 官方镜像完整 dpkg status |
| `board-ref/official-vendor-packages.txt` | 按 TROS / hobot 分组的 73 个厂商包清单 |
| `board-ref/kernel-modules/bpu_hw_io_x5.ko` | 从官方镜像 `lib/modules/6.1.83/extra/` 提取的预编译 BPU 硬件 IO 模块 |
| `board-ref/vendor-firmware/` | AIC8800D80 Wi-Fi/BT 固件 |
| `board-ref/running-6.1.83.config` | 官方运行内核配置 |

## 1. 总览

官方套件由 **73 个 dpkg 厂商包**（19 个 `hobot-*` + 54 个 `tros-humble-*`）和少量非 dpkg 内容组成：

| 非 dpkg 内容 | 体积 |
|---|---|
| `/app`（C/C++、Python、多媒体、40-pin 示例） | 424 MB |
| `/usr/local/lib/python3.10/dist-packages`（pip 安装） | 392 MB |
| `/opt/tros/humble`（TROS 节点） | 1.1 GB |
| `/opt/ros/humble`（ROS 2 Humble 基础） | 102 MB |
| `/opt/hobot/model/x5/basic`（34 个 `.bin` 模型） | 471 MB |
| `/usr/hobot/lib`（`hobot-camera` + `hobot-multimedia` 的 332 个库） | 111 MB |

厂商包之外没有散装的私有库或二进制；`/usr/bin`、`/usr/lib` 下不属于任何包的文件都是 Ubuntu 的 alternatives 符号链接或 pip 安装产物。

## 2. 分层清单

### 2.1 内核与启动层（不移植）

| 包 | 内容 |
|---|---|
| `hobot-boot` 3.1.0 | `/boot/Image`、`Image-rt`、948 个 `.ko`、`S70loadko`、`blacklist-x5.conf` |
| `hobot-dtb` 3.0.8 | `/boot/hobot/*.dts|dtb` 全套和 `overlays/*.dtbo` |
| `hobot-miniboot` 3.0.9 | bootloader 固件与更新器 |
| `hobot-kernel-headers` 3.0.4 | 42k 个内核头文件 |

本仓库自行构建内核。官方 `S70loadko` 加载而本仓库内核没有的模块：camsys 全家（`hobot_camsys`、`hobot_vin_vnode/vcon`、`hobot_sensor`、`hobot_mipiphy/mipicsi`、`hobot_deserial`、`hobot_gdc`、`hobot_isi_sensor`、`hobot_osd`、`hobot_lpwm`、`vs_*_nat`、`vs_*_v4l`）、`galcore`、`vio_n2d`、`hobot_vpu`、`hobot_codec_vnode`。官方模块树同时包含 `wave5.ko`。

### 2.2 BPU 运行时（第一优先级移植）

| 来源 | 文件 | 说明 |
|---|---|---|
| `hobot-dnn` 3.0.4 | `/usr/lib/libdnn.so`、`libhbrt_bayes_aarch64.so` | BPU 推理核心与 Bernoulli 运行时 |
| `hobot-dnn` 3.0.4 | `/usr/lib/libopencv_world.so.3.4.5` | 自带 OpenCV，`libdnn` 不依赖它，不移植 |
| `hobot-dnn` 3.0.4 | `/usr/bin/dnn_server`、`/usr/include/dnn/*.h`（11 个） | 推理服务进程、开发头文件 |
| `hobot-multimedia` 3.0.5 | `libhbmem.so.1`、`libcnn_intf.so.1`、`libalog.so.1` | `libdnn` 的三个直接依赖 |
| `hobot-sp-samples` 3.0.7 | `/usr/sbin/hrt_model_exec`、`hrt_bin_dump` | 模型校验与推理命令行工具 |
| `hobot-models-basic` 1.2.0 | `/opt/hobot/model/x5/basic/*.bin`（34 个） | 分类、检测、分割量化模型 |

`readelf -d` 实测：`libdnn.so` 的 DT_NEEDED 只有 `libcnn_intf.so.1`、`libhbmem.so.1`、`libhbrt_bayes_aarch64.so`、`libalog.so.1` 和 libc/libm/libstdc++；`libhbrt`、`libhbmem`、`libcnn_intf`、`libalog` 只依赖 libc/libm。最高符号版本 `GLIBCXX_3.4.29`，Debian 13 可直接加载。

运行时需要的设备节点：`libcnn_intf` 打开 `/dev/bpu`、`/dev/bpu_core%d`；`libhbmem` 打开 `/dev/ion`；`libdnn` 读取 `/sys/devices/system/bpu/bpu0/devfreq/`。`libhbrt` 中的 `libkeros.so`、`libplatform_hbm.so` 字符串在官方镜像里没有对应文件，是无效的 dlopen 回退路径。

`/app/cdev_demo/bpu` 示例链接 `-lspcdev -lopencv_world`，属于 spdev 摄像头闭包，不是纯 BPU 示例，不纳入。

#### 内核侧：`bpu_hw_io_x5.ko` 兼容性

`bpu_hw_io_x5` 是 `x5-hobot-drivers` 仓库中的闭源对象，本仓库此前没有加载它，原因是 GitHub 上那份 `bpu_hw_io_x5.o_shipped`（2025-01-08）编译时的 `struct bpu_core` 为 1272 字节，而当前内核为 1360 字节。

对官方镜像中已编译的 `extra/bpu_hw_io_x5.ko` 做了三项检查，结论是可以直接用于本仓库内核：

1. 官方内核提交 `6e685bd2a` 与本仓库 `x5-kernel` HEAD 之间，`drivers/soc/hobot/bpu/`、`include/soc/hobot/`、`include/uapi/hobot/`、`drivers/staging/android/ion/` 无任何差异。
2. 该模块的 28 个未定义符号（`bpu_hw_io_register`、`bpu_core_power_on`、`bpu_pac_raise_irq` 等）全部能在本仓库内核构建的 `Module.symvers` 和 `bpu_framework.ko`、`bpu_cores.ko` 导出符号中解析。
3. vermagic 均为 `6.1.83 SMP preempt mod_unload aarch64`，两边都没有 `__versions` 节（未开启 `CONFIG_MODVERSIONS`）；内核配置中 `CONFIG_HOBOT_BPU=y`、`CONFIG_BPU=m`、`CONFIG_BPU_CORE=m`、`CONFIG_ION_HOBOT=y` 与官方一致。

因此本仓库的做法是把官方 `bpu_hw_io_x5.ko` 作为厂商预编译模块放进 `KERNEL_OUT/modules/lib/modules/<kver>/extra/`，由 `make kernel` 通过 `VENDOR_MODULE_DIR` 注入并校验 vermagic，而不是从 `x5-hobot-drivers` 编译。

### 2.3 Python（需要 CPython 3.10）

| 位置 | 包 |
|---|---|
| `/usr/lib/hobot_spdev/*.whl`（官方要求手动 pip 安装） | `hbm_runtime-3.0.9`、`hobot_dnn-3.0.9`、`hobot_vio-3.0.9`、`scipy-1.10.1-cp310` |
| `/usr/local/lib/python3.10/dist-packages`（镜像中已安装） | 上述三个 hobot 包，加 `Hobot.GPIO`、`spidev`、`i2cdev`、numpy 1.26.4、opencv-python 4.11.0.86、matplotlib、pillow、protobuf 3.20.1、websockets、gevent |

`hbm_runtime` 的 wheel 标记为 `py3-none-any`，但内含绑定 CPython 3.10 ABI 的 `HB_HBMRuntime.so`（DT_NEEDED 只有 `libdnn.so`、libstdc++、libgcc、libc，不链接 `libpython`）；`hobot_dnn` 的 `libdnnpy.so` 还链接 `libpython3.10.so.1.0`。Debian 13 的 Python 3.13 不能加载。本仓库的做法是内置独立的 CPython 3.10（python-build-standalone `3.10.22+20261009`，最后一个仍发布 3.10 的版本），并把官方 wheel 与 numpy/opencv-python/scipy 预装到 `/opt/hobot/bpu/venv`。`hobot_dnn`、`hobot_vio` 依赖整个 `libhbspdev` 闭包（见 2.5），不在移植范围内。

### 2.4 `hobot-multimedia` 3.0.5（185 个库，必须拆开）

一个包里混合了两类库，不能整体安装：

- 多媒体与内存：`libhbmem`、`libalog`、`libcnn_intf`、`libcjson`、`libboardinfo`、`libcam`、`libvpf`、`libgdcbin`、`libmultimedia`、`libffmedia`、`libhbplayer`、`libpowerctl`、`libsecure_storage`、`libota_common`、`libupdate`、`cam-service`
- Vivante GPU 用户态（与 etnaviv/Mesa 冲突）：`libGAL`、`libEGL`、`libGLESv2`、`libGLES_CL/CM`、`libgbm`、`libgbm_viv`、`libdrm_vivante`、`libOpenCL`、`libSPIRV_viv`、`libvulkan`、`libVDK`、`libVSC`、`libGLSLC`、`libCLC`、`libNano2D`、`libNano2Dutil`

配套的 `hobot-multimedia-dev` 头文件全是 Vivante EGL/GLES/OpenCL/Vulkan/`gc_hal_*`，不移植。

### 2.5 摄像头与 spdev（需要先补 camsys 内核）

| 包 | 内容 |
|---|---|
| `hobot-camera` 3.1.1 | 50 种 sensor 库、25 个 `libcameric_*` ISP 库、`libevent` 2.1、`/usr/hobot/lib/sensor/*_tuning.json`、Apical ISP 调优 web 工具 |
| `hobot-spdev` 3.0.9 | `libhbspdev.so`、`libspcdev.so`、`libsrcampy.so`、`libdnnpy.so`、`libpostprocess.so`、`sp_*.h` |
| `hobot-multimedia-samples` 3.1.1 | `/app/multimedia_samples`（codec、isp、vin、vse、gdc、osd、pipeline 示例，1349 个文件） |

`libhbspdev`、`libspcdev`、`libsrcampy` 的 DT_NEEDED 同时包含 `libNano2D`、`libEGL`、`libX11`、`libavcodec.so.58`、`libpython3.10.so.1.0`、`libmultimedia`、`libcam`、`libvpf`，与开源 GPU 路线冲突，整体不移植。

### 2.6 外设与工具（按需）

| 包 | 内容 | 判断 |
|---|---|---|
| `hobot-utils` 3.0.7 | 12 个 `hrut_*`（boardid、socuid、ddr、ps、resetreason、bpuprofile 等）、`logcat`、tinyalsa 四件套、`perf`、`devmem`、USB gadget 脚本、`hb_pms` | `hrut_*`、`logcat` 只依赖 libalog，可单独移植 |
| `hobot-io` 3.1.4、`hobot-io-samples` 3.0.2 | `Hobot.GPIO`、`hb_gpioinfo`、`hb_dtb_tool`、`srpi-config`、`/app/40pin_samples` | GPIO 库和示例可用；`srpi-config` 会改 DTB 和启动项，不移植 |
| `hobot-audio-config` 3.0.3 | WM8960、ES7210+ES8156 音频 HAT dtbo、`hobot-audio.service` | dtbo 可直接复用 |
| `hobot-display` 3.0.5 | 9 种 Waveshare DSI 面板 dtbo | 可直接复用 |
| `hobot-wifi` 3.0.4 | BCM/RTL8723D/AIC8800 固件、`rtwpriv`、蓝牙脚本、systemd 服务 | 固件已通过 `VENDOR_FW_DIR` 移植 |
| `hobot-configs` 3.1.4 | 首启、resizefs、automount、CPU/LED/挂起、netplan、X11 Vivante xorg、x11vnc、lightdm、sudoers、udev 规则 | 整体不移植；仅借鉴 `90-noroot.rules`、`99-hobot-group-management.rules` 中 `bpu*`、`ion` 的权限规则 |

### 2.7 TROS（容器路线）

54 个 `tros-humble-*` 包全部是 `jammy` 版本，依赖 `/opt/ros/humble` 和 Python 3.10：

- 基础：`tros-humble`、`base`、`websocket`、`hobot-shm`、`img-msgs`、`hbm-img-msgs`、`ai-msgs`、`audio-msg`
- 相机：`mipi-cam`、`hobot-usb-cam`、`hobot-rtsp-client`、`hobot-zed-cam`、`hobot-image-publisher`
- 编码：`hobot-codec`
- AI 节点：`dnn-node`、`dnn-node-example/sample`、`dnn-benchmark-example`、`mono2d-body/trash`、`mono3d-indoor`、`face-age/landmarks`、`hand-gesture/lmk`、`gesture-control`、`hobot-mot`、`hobot-dosod`、`hobot-yolo-world`、`hobot-llamacpp`、`parking-perception/search`、`reid`、`hobot-falldown`、`body-tracking`、`hobot-stereonet`、`dstereo-occnet`、`elevation-net`、`clip-*`
- 工具：`hobot-cv`、`hobot-vio`、`hobot-hdmi`、`hobot-visualization`、`imu-sensor`、`audio-control`、`hobot-audio`、`audio-tracking`、`tros-lowpass-filter`、`tros-perception-fusion`

不混装进 Debian 13；需要时放 Ubuntu 22.04 容器。

## 3. 移植时必须避开的坑

1. 官方 `ld.so.conf.d/hobot-meltimedia.conf` 把 `/usr/hobot/lib` 加入全局库搜索路径。照搬会让 Vivante 的 `libEGL`、`libGLESv2`、`libgbm`、`libvulkan` 覆盖 Mesa。挑出的库必须放在独立路径。
2. `hobot-multimedia` 是单包，需要的库只能从镜像中按文件提取。
3. `hobot-dnn` 自带 `libopencv_world.so.3.4.5`，不要和系统 OpenCV 混放。
4. 所有官方 Python 扩展都是 CPython 3.10 ABI。
5. 官方 `.ko` 与本仓库内核的兼容性以 2.2 节三项检查为准；`x5-hobot-drivers` 公开仓库里的 `.o_shipped` 不能用于当前内核。

## 4. 移植分级

| 级别 | 内容 | 状态 |
|---|---|---|
| 第一级 | BPU 运行时闭包、`hrt_model_exec`、头文件、基础模型、`bpu_hw_io_x5.ko` | 已移植：`packages/hobot-bpu/`、`stages/25-bpu/`、`VENDOR_MODULE_DIR` |
| 第二级 | 独立 CPython 3.10 + `hbm_runtime` + numpy/opencv/scipy、`hrut_bpuprofile` | 已移植：`packages/python310/`、`25-bpu` 的 venv 步骤 |
| 第二级 | `Hobot.GPIO` + 40-pin 示例、其余 `hrut_*` 工具 | 按需 |
| 第三级 | 补编 camsys 内核后移植 `hobot-camera`、`libcam/libvpf`、tuning | 按需 |
| 不移植 | galcore 与 Vivante 用户态、`hobot_vpu` + `libmultimedia` 编解码、spdev、`hobot-multimedia-samples`、`hobot-configs`、`srpi-config`、TROS 整体 | — |

第一级的设计：

- `packages/hobot-bpu/build.sh` 只读 loop 挂载 `VENDOR_RDK_IMAGE` 指向的官方镜像，校验其中 `hobot-dnn` 版本等于 `HOBOT_DNN_VERSION`，把 2.2 节列出的文件提取到 `HOBOT_BPU_ROOT`（`/usr/local/lib`、`/usr/local/bin`、`/usr/local/include/dnn`、`/opt/hobot/model/x5/basic`），并写入每个文件的 SHA-256 清单。
- `stages/25-bpu` 把该目录的 `usr/`、`etc/`、`opt/` rsync 进根文件系统并刷新 `ld.so.cache`；`etc/udev/rules.d/60-hobot-bpu.rules` 放开 `/dev/bpu*`、`/dev/ion` 的权限。
- `bpu_hw_io_x5.ko` 属于内核产物：`make kernel` 把 `VENDOR_MODULE_DIR` 下的 `.ko` 装进 `extra/`，逐个校验 vermagic 与本仓库内核一致。
- `boards/rdk-x5/overlay/etc/modules-load.d/rdk-x5.conf` 在开机时加载 `bpu_hw_io_x5`。
- `packages/python310/build.sh` 下载并校验独立的 CPython 3.10 到 `PYTHON310_ROOT/opt/python310`；`25-bpu` 把它装进 `/opt/python310`，并在 chroot 中运行 `packages/hobot-bpu/overlay/usr/local/share/hobot-bpu/venv-setup.sh` 创建 `/opt/hobot/bpu/venv`，安装官方 `hbm_runtime` wheel 和 `requirements.txt` 中的 numpy/opencv-python/scipy。

### 板上实测（2026-12-28）

RDK X5（`board_id` 302，Debian 13 desktop rootfs，经 netboot NFS 启动），内核 `6.1.83` 由本仓库 `x5-kernel` `ff284f290` 构建：

- `make netboot-sync` 把带 `extra/bpu_hw_io_x5.ko` 的模块树同步进 NFS rootfs，`modules.dep` 生成 `extra/bpu_hw_io_x5.ko: bpu_cores.ko bpu_framework.ko`。
- 运行中 `modprobe bpu_hw_io_x5` 成功，`dmesg` 出现 `bpu-core: hw-io: git commit: 42566cb`，`/sys/class/devfreq/3a000000.bpu` 出现，频率 996 MHz；内核因 `Proprietary` 模块 tainted，属预期。
- `make deploy-bpu` 通过 ssh 部署后，`hrt_model_exec 1.24.5` 报告 `BPU Platform Version(1.3.6)! soc info(x5)`、`HBRT 3.15.55.0`、`DNN Runtime 1.24.5`。
- `resnet18_224x224_nv12.bin`：加载到 DDR 约 335–406 ms；单帧推理 3.3–3.4 ms；200 帧 `perf` 平均 3.55 ms、约 280 FPS（单线程）。
- 重启后 `bpu_hw_io_x5` 由 `modules-load.d` 自动加载，`/dev/bpu`、`/dev/bpu_core0`、`/dev/ion` 权限为 `0666`，普通用户 `sunrise` 不加 `sudo` 即可完成 `model_info`、`infer`、`perf`；greetd 与 wayvnc 正常启动，无回归。

随后用完整重建的 desktop rootfs（`make rootfs`，含 `25-bpu` 全部 34 个模型、Mesa、桌面，2.4 GB）通过 `SYNC_ROOTFS=1 make netboot-sync` 整体替换 NFS rootfs 并重启，`make image` + `make verify` 对 `rdk-x5-trixie-desktop.img` 全部阶段通过。板上 `/etc/rdk-x5-rootfs.json` 为 `desktop` 且含 `25-bpu`，`hobot_dnn_version` 为 `3.0.4`，`/opt/hobot/model/x5/basic` 为 471 MB。普通用户实测：

| 模型 | 结果 |
| --- | --- |
| `mobilenetv2_224x224_nv12.bin` | 单帧 2.78 ms |
| `resnet18_224x224_nv12.bin` | 200 帧平均 3.56 ms，约 280 FPS；`--core_id 0` 与 `--core_id 1` 分别约 279 FPS |
| `yolov8_640x640_nv12.bin` | 100 帧平均 12.1 ms，约 82 FPS |

注意该版本 `hrt_model_exec` 的 `--core_id` 有效值为 0 和 1（帮助文本中"2 for core 1"已过时，传 2 报 `bpuCoreId is invalid`）。整体替换 NFS rootfs 会让板子生成新的 SSH host key，需要 `ssh-keygen -R` 清理旧条目。

Python 与 `hrut_bpuprofile` 实测（同一块板）：

- `/opt/python310/bin/python3` 为 Python 3.10.22；`/opt/hobot/bpu/venv` 中 `hbm_runtime 3.0.9`、`numpy 1.26.4`、`opencv-python 4.11.0`、`scipy 1.15.3` 均可导入，`HB_HBMRuntime.version` 为 `1.24.5_(3.15.55 HBRT)`。
- 用 `HB_HBMRuntime("resnet18_224x224_nv12.bin")` 加载、`(1, 336, 224, 1)` uint8 NV12 输入 `run()` 100 次：3.30 ms/次，约 303 FPS；输出 `(1, 1000, 1, 1)` float32。
- `hrut_bpuprofile -b 0 -t` 列出各 FC 耗时（约 2.3 ms），`-r N` 给出 BPU 占用率：空闲 0%，ResNet18 连续推理时 31%–60%。
- 代价：`/opt/python310` 约 141 MB，venv 约 327 MB。

## 5. 自己转模型（OpenExplorer 工具链）

工具链不在板子上，是 x86 主机的 Docker 镜像。实测（2026-12-28）：

- 版本对应关系：官方文档"算法工具链 V1.2.8"明确对应 RDK X5 系统软件 3.5.0；容器内 `hbdk runtime version: 3.15.55.0` 与板上 HBRT 一致。来源：<https://developer.d-robotics.cc/rdk_x_doc/Advanced_development/toolchain_development/rdk_x5/oe_toolchain_v1_2_8>，手册 <https://developer.d-robotics.cc/oe_x5_doc/cn/index.html>。
- 获取方式：镜像与示例包都不在 Docker Hub/GitHub，而是 OSS 上的 tar 包。`docker_openexplorer_ubuntu_20_x5_cpu_v1.2.8.tar.gz`（1.69 GiB 下载，加载后 10.8 GB，tag `openexplorer/ai_toolchain_ubuntu_20_x5_cpu:v1.2.8-py310`，含 `hb_mapper 1.24.3`、`hbdk 3.49.15`、Python 3.10）；GPU 版 11 GB，转模型不需要。示例包 `D-Robotics_x5_open_explorer_v1.2.8-py310_20240926.tar.gz`（2.03 GB，实际是 xz，用 `tar -xJf`）。
- 转换流程（`horizon_model_convert_sample/03_classification/03_resnet18/mapper`）：`00_init.sh` 经 FTP 下载 caffe 模型 → `01_check.sh` 检查（卷积全部落到 BPU，Softmax/Reshape 在 CPU）→ `02_preprocess.sh` 生成 100 张 float32 BGR 标定数据 → `03_build.sh` 即 `hb_mapper makertbin`，约 24 s。yaml 要点：`march: bayes-e`、`input_type_rt: nv12`、`input_type_train: bgr`、`input_layout_train: NCHW`、`calibration_type: kl`、`compile_mode: latency`、`optimize_level: O3`。
- 板上结果：`model_info` 显示 `model builder version = 1.24.3`，**没有**自带模型那种 3.15.47 与 3.15.55 不一致的告警；`perf` 3.41 ms（291 FPS），自带模型 3.19 ms；用示例 `zebra_cls.jpg` 转 NV12 推理，板上与工具链模拟器都给出 class 340 zebra（0.994 / 0.990），第二名都是 292 tiger。

首次转模型的注意事项：

1. 版本要配对：OE 1.2.8 对应 OS 3.5.0。自带模型是 1.23.5 编译的，用匹配工具链重转可以消除告警。
2. 容器要以 root 运行，否则 `torch` 不在 `PYTHONPATH`；`/open_explorer` 默认为空，要把示例包的 `samples/` 挂到 `/open_explorer/samples`（`01_common`、`data` 是符号链接，挂子目录会断）。容器需要能访问互联网（FTP 下载模型）。
3. 标定数据用约 100 张有代表性的图，预处理必须和训练一致，保存为 float32 二进制；mean/scale 写在 yaml 里。
4. X5 用 `march: bayes-e`（不是 `bernoulli2`），NV12 输入尺寸必须为偶数，`input_layout_rt` 对 nv12 留空，`core_num` 只支持 1，追求性能用 `O3`。板端输入是 Y 平面 + 交错 UV 的 H×W×1.5 字节。
5. 产物与日志保存在构建机 `/mnt/rdk-build/scratch/model-convert/`（不入库）。

## 6. BPU 调频策略

BPU 的 devfreq 设备是 `/sys/class/devfreq/3a000000.bpu`，只有 500 MHz 和 996 MHz 两档。设备树没有指定 governor，内核配置（`CONFIG_BPU_ONDEMAND_GOVERNOR=m`）与官方完全一致，官方系统里也没有任何服务切换 governor，所以官方板子与本仓库镜像默认都是 `performance`，即 BPU 常驻 996 MHz。

在板上对三种 governor 做了实测（ResNet18 单线程 1000 帧、YOLOv8n 640 单线程 300 帧、ResNet18 双线程各 800 帧）：

| governor | 行为 | ResNet18 | YOLOv8n 640 |
| --- | --- | --- | --- |
| `performance`（默认） | 始终 996 MHz | 3.49 ms，287 FPS | 12.1 ms，82 FPS |
| `bpu_ondemand`（厂商模块 `bpu_governor`） | 空闲降到 500 MHz；负载下始终不升频，`busy_thres` 降到 40、双线程并发也停在 500 MHz；负载结束后空闲时反而升到 996 MHz | 5.75 ms，174 FPS | 15.0 ms，67 FPS |
| `simple_ondemand`（通用） | BPU 驱动未提供负载统计，没有 `upthreshold` 等调参文件，始终 996 MHz | 3.49 ms，287 FPS | — |

结论：不启用厂商 governor。它按 BPU 占用率 85% 以上才升频，而单线程推理的 CPU 侧开销使占用率远低于阈值，结果等同于把 BPU 锁在 500 MHz，推理慢约 40%，且升降频方向存在异常。默认保持 `performance`；需要省电时可用 `echo powersave > /sys/class/devfreq/3a000000.bpu/governor` 锁定 500 MHz，或用 `userspace` 配合 `userspace/set_freq` 手动设频。
