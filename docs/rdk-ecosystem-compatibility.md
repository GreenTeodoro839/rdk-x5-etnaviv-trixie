# 总结论

这套系统并不是“RDK 生态整体失效”，而是明显分成了四条路径：

1. **BPU 硬件和内核链路基本完整，值得优先恢复。**  
   `BPU framework/core、bpu_hw_io_x5、Hobot ION` 都还在，官方 `libdnn/libhbrt` 也不依赖 `galcore`、N2D、摄像头或 VPU。当前主要问题是 **Trixie 根文件系统没有部署 BPU 用户态**，以及官方 Python 扩展绑定 Python 3.10。

2. **官方 MIPI 摄像头链路当前不能运行，缺口在内核，不只是容器或几个库。**  
   相比官方系统，当前恰好缺了 30 个 camsys 模块；而且内核 `Kconfig` 中 camsys 的引入被注释了，现有配置根本没有生成这些选项。必须重新纳入匹配版本的 `x5-drv-camsys` 并针对当前内核补编。

3. **方案 A 的标准 `wave5.ko` 不能替代官方私有 VPU 生态。**  
   标准 FFmpeg/GStreamer/V4L2 客户端可以走 wave5；但官方 `libmultimedia、hobot_codec、hobot_spdev Encoder/Decoder` 直接调用 `hb_mm_mc_*`，没有自动回退到 V4L2 M2M。拉黑 `hobot_vpu.ko` 后，官方 H.264/H.265 编解码应视为不可用，除非保留私有栈或改写客户端。

4. **不做完整官方 `hobot_spdev`，可以大幅降低恢复成本。**  
   “MIPI 采集 → ISP/VSE → ION → BPU”不必然需要 GC820/N2D、Vivante 3D EGL、私有 VPU 或完整 `libmultimedia`。真正与当前开源栈冲突较大的，是原封不动恢复整套闭源 spdev/图形/编解码环境。

下面的“直接可用”主要指**内核和标准接口条件已经存在**；除已经明确标注的 HDMI/etnaviv 实测外，不代表本轮已在板上完成该功能测试。

---

# 一、BPU：内核保留完整，C++ 容易恢复，Python 必须处理 3.10 ABI

## 1. 内核侧

当前配置和产物确认保留了：

- `CONFIG_HOBOT_BPU=y`
- `CONFIG_BPU=m`
- `CONFIG_BPU_CORE=m`
- `bpu_framework.ko`
- `bpu_cores.ko`
- `extra/bpu_hw_io_x5.ko`
- `CONFIG_ION_HOBOT=y`
- `/dev/ion` 由 Hobot ION 驱动创建
- BPU 驱动注册 `/dev/bpu`

`libhbmem` 的字符串也明确使用 `/dev/ion`，因此正常本地路径不需要再寻找一个单独的 `hbmem.ko`。

两边都是 `6.1.83 SMP preempt mod_unload aarch64`，且 `CONFIG_MODVERSIONS` 均未开启。不过，**相同 vermagic 不等于旧模块一定安全**：内核结构体、配置和补丁仍可能不同，其他 out-of-tree 模块仍建议按当前内核重编。

## 2. C/C++ BPU 推理

官方 SD 中：

- `libdnn.so` 所需最高符号版本为 `GLIBC_2.34`
- 所需最高 C++ 符号为 `GLIBCXX_3.4.29`
- `libhbrt_bayes_aarch64.so` 所需最高也是 `GLIBC_2.34`

Debian 13 的 glibc 2.41 和较新的 libstdc++ 在 ABI 后向兼容层面原则上满足。

更重要的是，`libdnn/libhbrt` 的直接依赖中没有：

- `libEGL`、Vivante GAL 库
- `libNano2D`
- `libcam/libvpf`
- `libmultimedia`
- VPU 相关库

所以 **etnaviv、无 N2D、私有 VPU 拉黑，都不会从静态依赖上破坏独立 BPU 推理**。

但当前 Trixie 中没有找到：

- `libdnn.so*`
- `libhbrt*`
- `libcnn_intf*`
- `libhbmem.so*`
- `hbm_runtime`
- `hobot_dnn`

因此不是“已经装好但可能不兼容”，而是**尚未部署用户态**。

建议优先使用版本匹配的独立闭包：

```text
libdnn
libhbrt_bayes_aarch64
libcnn_intf
libhbmem
libalog
及其少量直接依赖
```

可以放到独立 prefix 中，避免覆盖 Debian 系统库；更稳妥的方式是 Ubuntu 22.04 arm64 容器。

## 3. Python BPU

官方 Python 3.13 不能直接加载这些扩展：

- `hobot_dnn` 的 `libdnnpy.so` 明确依赖 `libpython3.10.so.1.0`
- `hbm_runtime` wheel 虽然标成 `py3-none-any`，内部实际包含预编译 `HB_HBMRuntime.so`
- 该扩展引用普通及私有 CPython API、pybind11 internals，并非 `abi3`

因此：

| 路径 | 判断 |
|---|---|
| Trixie Python 3.13 直接 import 官方扩展 | 不可按兼容处理 |
| Ubuntu 22.04 + CPython 3.10 容器 | 推荐 |
| 在 Trixie 中另装完整 aarch64 CPython 3.10 | 可行，但要同时管理解释器、libpython 和扩展依赖 |
| 仅创建 Python 3.13 venv | 不能解决问题 |

恢复顺序建议为 **`libdnn` C++ 推理 → Python 3.10 `hbm_runtime`**。不要一开始就恢复旧 `hobot_dnn/libdnnpy`，因为后者还依赖 `libhbspdev`，会把 Nano2D、EGL、FFmpeg、camera、multimedia 等整个闭包带回来。

`rdk_model_zoo` 也要区分：

- 纯模型、`libdnn/hbm_runtime` 推理示例：随独立 BPU 路径恢复。
- 使用 `hobot_spdev`、MIPI、编解码或完整 `hobot_dnn` 的示例：继承相应摄像头和多媒体限制。
- 模型、运行时和示例版本应与 RDK OS 3.5.0/SD 对应版本匹配。

---

# 二、摄像头：MIPI 必须补编 camsys，USB UVC 是另一条路

## 1. 官方 MIPI 链路当前缺失

当前 `/mnt/rdk-build/src/x5-kernel/drivers/media/platform/horizon/Kconfig` 中：

```text
# source "drivers/media/platform/horizon/camsys/Kconfig"
```

被注释，只剩 codec 的 Kconfig。因此当前不是单纯“少装了几个 `.ko`”，而是**构建系统根本没有纳入 camsys**。

官方与当前模块清单相比，缺少 30 个 camsys 模块，覆盖：

- SIF、CSI、MIPI PHY
- sensor、deserializer
- ISP
- VSE
- GDC
- OSD
- VIN/VIO vnode
- codec vnode
- 相关 native/V4L2 驱动

所以目前官方 MIPI camera、ISP、VSE、GDC、OSD 及建立其上的 `hobot-camera、hobot_mipi_cam、hobot_cv VSE` 都不能运行。

官方 `x5-manifest` 给出的集成方式是把：

```text
x5-drv-camsys
```

放到：

```text
source/kernel/drivers/media/platform/horizon/camsys
```

该公共仓库包含完整 C 源码、Kconfig 和 Makefile，并非只有预编译模块。恢复时应使用与 RDK OS 3.5.0/SD 包匹配的提交，不建议无版本约束直接拉最新 `main`。

## 2. 用户态也不是当前已就绪

Trixie 中未部署完整的：

- `hobot-camera`
- `libcam`
- `libvpf`
- `cam-service`
- ISP/sensor 配套和 tuning 文件

官方 `libcam.so` 的直接依赖很精简：

```text
libm
libcjson
libalog
libvpf
libc
```

`libvpf.so` 的直接依赖也主要是：

```text
libm
libalog
libhbmem
libgdcbin
libcjson
libc
```

它包含大量私有 vnode 路径：

```text
/dev/vin*
/dev/vs-isp*
/dev/vs-vse*
/dev/gdc*
/dev/n2d_*
/dev/codec*
/dev/osd
```

但 `libvpf` **不直接链接 `libNano2D`**。因此，只要实际 pipeline 不创建 N2D vnode，纯采集/ISP/VSE 路径不必因为有 N2D 支持代码就被迫恢复 GC820。

## 3. 推荐的纯 MIPI + BPU 最小路径

```text
camsys / MIPI / sensor / ISP / VSE
              ↓
       libcam + libvpf
              ↓
        Hobot ION / hbmem
              ↓
       libdnn / hbm_runtime
```

这条路径逻辑上不需要：

- `galcore.ko`
- 完整 Vivante EGL
- `libmultimedia`
- `hobot_vpu.ko`
- 标准或私有视频编解码器
- N2D，前提是 pipeline 不使用 N2D vnode

同时应尽量避开完整 `libhbspdev`。官方 `libhbspdev.so` 硬依赖 Nano2D、EGL/GL/X11、libmultimedia、FFmpeg 4.x SONAME、libpython3.10 等，恢复成本远高于独立的 `libcam/libvpf/libdnn` 路径。

## 4. USB UVC

当前内核保留了：

- `CONFIG_USB_VIDEO_CLASS=m`
- V4L2、media controller
- videobuf2
- V4L2 mem2mem 框架

所以标准 USB UVC 摄像头在内核层面不属于此次魔改的受损路径。可以直接使用 Debian 的 `v4l-utils`、GStreamer、FFmpeg、OpenCV V4L2 后端。

但 **TROS `hobot_usb_cam` 节点仍需 Jammy/ROS 用户态**，不能把“UVC 内核支持存在”理解为“完整 TROS USB 相机节点已经可运行”。

---

# 三、GC820/N2D、VPU、JPU 和 hobot_cv

## 1. N2D 与 etnaviv 不是同一块硬件功能

- GC8000L：3D GPU，当前由 `etnaviv.ko` 驱动。
- GC820：2D/N2D，官方通过 `vio_n2d.ko`、`/dev/nano2d`、`libNano2D.so` 使用。

因此二者架构上并非天然互斥。当前 N2D 消失的直接原因是：

```text
CONFIG_VERISILICON_GC_PROC_SUPPORT=n
CONFIG_HOBOT_VIO_N2D=n
```

而不是 etnaviv 在硬件上必然排斥 N2D。

不过，恢复 N2D 不是简单复制 `libNano2D.so`：官方库明确访问 `/dev/nano2d`，当前没有对应内核服务。重新启用还涉及 camsys 头文件、VIO/vs-drm glue 和构建集成；**N2D 与 etnaviv 的实际共存本轮没有板上证据**。

`galcore` 与 `etnaviv` 则不同，它们驱动同一个 GC8000L，不能同时绑定，应按启动配置或镜像二选一。

## 2. 标准 wave5 与官方私有 VPU

官方 `libmultimedia.so` 虽然内嵌大量 `Wave5Vpu*` 用户态函数，但同时出现：

```text
hobot_vpu_user.h
/dev/codec0_src
/dev/codec0_cap
/sys/module/hobot_vpu/parameters/...
```

官方 `hobot_codec` 的 H.264/H.265 编解码直接调用：

```text
hb_mm_mc_initialize
hb_mm_mc_configure
hb_mm_mc_start
hb_mm_mc_queue/dequeue_*
hb_mm_mc_stop
hb_mm_mc_release
```

没有标准 `/dev/video*` V4L2 M2M 回退。

所以：

| 客户端 | 拉黑私有 `hobot_vpu` 后 |
|---|---|
| 标准 GStreamer/FFmpeg V4L2 M2M | 可走 wave5，以方案 A 板上结果为准 |
| 官方 `hobot_codec` H.264/H.265 | 不可用，需保留私有栈或改写 |
| 官方 spdev Encoder/Decoder | 同上 |
| 官方完整 VIO codec pipeline | 还需补回 `hobot_codec_vnode` 等 camsys 部分 |

`hobot_codec_vnode.ko` 创建的是 `codec%d_src/codec%d_cap` 私有 vnode，不是标准 wave5 的替代品。

两套驱动是否能安全同时加载、热切换或反复复用同一硬件，本轮没有实证。最稳妥的是**按 boot 配置选择一套，不做运行中热切换**。

## 3. JPU

JPU 有独立的：

- `hobot_jpu.ko`
- `/dev/jpu`
- `"hobot,hobot_jpu"` compatible

它与 `/dev/vpu` 是不同驱动和字符设备。因此拉黑 `hobot_vpu.ko` 本身不会在内核层面禁用 JPEG 硬件。

官方 JPEG 仍通过 `libmultimedia/hb_mm_mc_*`，所以最终还需在 VPU 拉黑状态下做一次 JPEG 编解码 smoke test，以排除用户态公共初始化意外触碰 VPU。

## 4. hobot_cv

当前 X5 源码的主要路径是：

- crop/resize：VSE
- 部分尺寸和颜色转换：NEON/CPU
- Gaussian BPU 路径：libdnn + BPU + ION
- Nano2D：部分代码处于未编译分支，并非所有算法的共同运行时后端

因此 **无 N2D 不等于 hobot_cv 全部算法失效**。

但官方 CMake 仍把以下库放进链接闭包：

```text
dnn
OpenCV
Nano2D
Nano2Dutil
vpf
hobotcv_neon_blur
```

这会产生两个不同问题：

1. **二进制加载问题**：官方整库可能因为缺少 Nano2D SONAME 而无法加载，即使实际算法不调用 N2D。
2. **运行时硬件问题**：VSE 路径仍需要 camsys，VSE 初始化或处理失败不会自动回退 CPU。

优先级建议是：补回 VSE/camsys，并从匹配版本源码裁剪未使用的 N2D 链接；若必须原封不动使用官方二进制，则只能补齐其链接闭包及实际运行路径所需设备。

---

# 四、显示、音频和 40-pin 外设

| 子系统 | 当前判断 | 说明 |
|---|---|---|
| HDMI + etnaviv + Mesa/Wayland | 已板上实测可用 | 720p60、1080p30、1080p60 均有实测及物理采集校验 |
| 官方 Vivante EGL/X11 应用 | 与当前开源 GPU 路线有冲突 | 标准 GLES 应用可尝试 Mesa；厂商扩展或 galcore 假设不能直接继承 |
| `vs-drm` render node | 已改变 | 去掉 `DRIVER_RENDER` 后，不应再让应用假设显示控制器自身提供 vendor render 接口 |
| MIPI DSI/BT1120 | 不能据现有修改判定被禁用 | 已证明的是 HDMI TMDS 默认绑定 `crtc-dc8000`，不是 DSI/BT1120 驱动被删除 |
| 官方 `hobot_hdmi`/显示包 | 需单独适配测试 | 不能由当前 Wayland HDMI 正常外推官方 X11/闭源组件正常 |
| GPIO/I2C/SPI/PWM | 标准内核接口保留 | 可优先使用 libgpiod、spidev 等 Debian 标准接口 |
| Hobot.GPIO | 补少量文件即可尝试 | 纯 Python，无 CPython C 扩展 ABI 障碍；需验证板型、引脚映射、udev 权限 |
| `hrut_*` | 多数容易恢复 | 多数 ELF 只需 `libm/libalog/libc`，最高 GLIBC 2.34；实际仍依赖对应 sysfs/debugfs/驱动 |
| `srpi-config` | 不应直接运行 | 会修改 `/boot/config.txt`、DTB、ION、显示、音频、摄像头和 systemd 配置 |
| 音频 | 内核支持保留，用户态需补 | 需逐项恢复 codec/DT、ALSA 配置、固件和服务 |
| Wi-Fi/BT | 内核支持保留，固件/服务需核对 | 不建议无差别覆盖官方 `hobot-wifi/hobot-configs` |
| Ethernet/USB | 无本次 GPU/camsys 改动的直接冲突 | 仍按 Debian 13 的固件、udev、NetworkManager 配置验证 |

尤其不要直接恢复整包 `hobot-configs` 或把 `srpi-config` 当作普通查询工具。它包含 `fdtput`、复制 DTB 回 `/boot/hobot`、修改启动和服务等写操作，与当前开源显示及 Debian 13 配置并不完全一致。

---

# 五、TROS / ROS 2 Humble：Jammy 容器可行，但主机内核缺口仍需先补

官方 SD 的 TROS 包全部带有 `jammy` 标识，包括 `dnn-node、mipi-cam、usb-cam、hobot-codec、hobot-cv` 等。因此不建议把这些 deb 直接混装到 Debian 13。

Ubuntu 22.04 arm64 容器可以解决：

- ROS 2 Humble 的 Jammy 用户态依赖
- Python 3.10
- 官方 OpenCV/FFmpeg/Boost 等 SONAME
- TROS 环境变量和包隔离

容器不能解决：

- 缺少的 30 个 camsys 内核模块
- `/dev/nano2d` 不存在
- 私有 `/dev/vpu` 被拉黑
- 主机缺少设备固件、设备树配置或内核驱动

| TROS 功能 | 判断 |
|---|---|
| 纯 CPU、消息、launch、websocket 等 | Jammy 容器中可行性高 |
| `dnn_node` 及多数纯 BPU 算法节点 | 可恢复；主机提供 BPU/ION 设备，容器提供 dnn/TROS 用户态 |
| `hobot_usb_cam` | 主机 UVC + 容器映射 `/dev/video*`、`/dev/media*` |
| `hobot_mipi_cam` | 必须先补编主机 camsys，再部署 camera/vpf 用户态 |
| `hobot_codec` H.264/H.265 | 与方案 A 冲突；需私有 VPU 栈或改写为标准 V4L2 客户端 |
| `hobot_cv` | 需要 VSE/camsys；官方二进制还涉及 Nano2D 链接闭包 |
| 官方 HDMI/visualization 组件 | 需区分纯消息显示、X11、EGL 和厂商接口，不能一概保证 |
| AI 示例集合 | 按输入源、预处理、编解码逐项继承以上限制，不是装上 dnn_node 就全部可用 |

实际部署时还需要映射真实设备节点，并处理设备 cgroup、udev 权限、`/sys`、共享内存和模型/tuning 文件。**先在主机或最小容器验证硬件，再叠加完整 TROS**，否则很难区分 ROS 问题和驱动问题。

---

# 六、最终兼容性总表

分类含义：

- **A：直接可用**——当前内核/标准接口已具备，或已经板上实测。
- **B：补少量文件或容器即可用**——不需要推翻当前开源显示路线。
- **C：需补编 camsys**——除用户态外，主机内核还存在明确缺口。
- **D：与当前路线二选一或需要源码改造**——不能只靠容器解决。

| 功能 | 分类 | 结论 |
|---|---|---|
| etnaviv + Mesa + Wayland + HDMI | A | 已板上实测 |
| 标准 USB UVC/V4L2 | A | 内核支持保留，仍建议板上 smoke test |
| 标准 GPIO/I2C/SPI/PWM 接口 | A | 内核接口保留 |
| BPU C++ `libdnn` 推理 | B | 内核完整，补版本匹配用户态闭包 |
| Python `hbm_runtime` | B | 需要 CPython 3.10，不能直接用 3.13 |
| `rdk_model_zoo` 纯 BPU 示例 | B | 模型和运行时版本需匹配 |
| 旧 `hobot_dnn/libdnnpy` | D，或不推荐的高成本 B | 绑定 Python 3.10 和完整 `libhbspdev` |
| MIPI sensor/CSI/ISP/VSE/GDC/OSD | C | 缺 30 个 camsys 模块，Kconfig 也未纳入 |
| `hobot-camera/libcam/libvpf/cam-service` | C | 补编内核后再部署匹配用户态和 tuning |
| TROS `hobot_mipi_cam` | C | 容器不能补主机 camsys |
| 纯 MIPI 采集 + BPU | C | 不必恢复 galcore、VPU；不用 N2D vnode 时可不恢复 N2D |
| 标准 wave5 + 标准 V4L2 客户端 | A/B，待方案 A 实测闭环 | 与官方私有客户端是不同 ABI |
| 官方 H.264/H.265 `hobot_codec/spdev` | D | 方案 A 下不自动工作，需私有栈或改写 |
| JPU/JPEG | B，预期独立于 VPU | 内核独立；官方用户态仍需 smoke test |
| `hobot_cv` VSE/NEON/BPU 路径 | C，建议源码裁剪 | VSE 需要 camsys；官方整库还有 Nano2D 链接问题 |
| 单独恢复 GC820/N2D | C/D | 需内核/VIO glue，和 etnaviv 共存尚未实测 |
| 完整官方 `hobot_spdev` | D | 同时牵扯 N2D、EGL、Python 3.10、FFmpeg、私有 codec |
| 纯 CPU TROS/ROS 2 Humble | B | 使用 Ubuntu 22.04 容器 |
| TROS `dnn_node` | B | 主机 BPU/ION + Jammy 容器 |
| TROS `hobot_usb_cam` | B | 主机 UVC + 容器设备映射 |
| `hrut_*` | B | 多数 ABI 很轻，补二进制和 libalog 后逐项测 |
| Hobot.GPIO | B | 纯 Python，验证引脚和权限 |
| 音频/Wi-Fi/BT 官方配置 | B，逐项适配 | 内核支持不等于官方服务已部署 |
| `srpi-config` | D/需人工审查适配 | 会写 DTB、启动项和系统服务，不宜直接执行 |

---

# 推荐恢复顺序

1. **先恢复独立 BPU，不碰完整 spdev。**  
   部署匹配版本 `libdnn/libhbrt/libcnn_intf/libhbmem/libalog`，先跑一个 C++ 固定输入模型；随后在 Python 3.10 环境验证 `hbm_runtime`。这是当前成本最低、与显示/VPU 改动隔离最清晰的一条链路。

2. **按匹配版本补编完整 camsys。**  
   恢复 Kconfig source，放入 `x5-drv-camsys`，针对当前内核重建，不直接依赖旧 `.ko`。先验证 sensor 探测、MIPI/ISP/VSE 节点和帧数据，再接入 BPU。

3. **只部署最小 camera 用户态。**  
   优先 `libcam/libvpf/hbmem/alog` 及实际 sensor 的 ISP/tuning/cam-service 配套，避免第一步就引入 `libhbspdev`。

4. **明确编解码路线。**  
   如果标准 V4L2/GStreamer/FFmpeg 足够，就坚持 wave5，并接受官方 `hobot_codec` 需要替换；如果必须运行原官方 TROS codec/spdev，则保留私有 VPU 和必要 codec vnode，按独立 boot 配置管理。JPU 单独保留并测试。

5. **需要 hobot_cv 时，优先裁剪源码，而不是恢复整套 Vivante 3D。**  
   保留 VSE、NEON、BPU 路径，去掉实际不用的 Nano2D 链接；不要用“CPU 会自动回退”作为设计前提。

6. **最后再叠加 TROS Jammy 容器和轻量外设工具。**  
   先硬件 smoke test，再启动 ROS 节点。`hrut_*`、Hobot.GPIO 可逐个补；`srpi-config` 和官方系统配置包最后处理，且必须人工审查写入行为。

如果目标是“原封不动运行完整官方 spdev、闭源图形和全部 TROS 示例”，最省风险的方案反而是**保留一个官方内核/galcore/私有 VPU/Ubuntu 22.04 的独立启动镜像**，而不是把这些组件全部混回当前 Trixie + etnaviv 系统。

本次结论来自内核配置、模块清单、官方 SD ELF ABI、设备字符串及官方源码的只读审计；除已有 HDMI/etnaviv 记录外，BPU、MIPI、JPU、TROS、音频和外设均未在本轮板上实测。

Sources:
- [D-Robotics x5-manifest](https://github.com/D-Robotics/x5-manifest)
- [D-Robotics x5-drv-camsys](https://github.com/D-Robotics/x5-drv-camsys)
- [D-Robotics x5-hobot-drivers](https://github.com/D-Robotics/x5-hobot-drivers)
- [D-Robotics x5-hobot-dnn](https://github.com/D-Robotics/x5-hobot-dnn)
- [D-Robotics x5-hobot-camera](https://github.com/D-Robotics/x5-hobot-camera)
- [D-Robotics x5-hobot-multimedia](https://github.com/D-Robotics/x5-hobot-multimedia)
- [D-Robotics x5-hobot-spdev](https://github.com/D-Robotics/x5-hobot-spdev)
- [D-Robotics hobot_codec](https://github.com/D-Robotics/hobot_codec)
- [D-Robotics hobot_cv](https://github.com/D-Robotics/hobot_cv)
- [D-Robotics hobot_mipi_cam](https://github.com/D-Robotics/hobot_mipi_cam)
- [D-Robotics hobot_usb_cam](https://github.com/D-Robotics/hobot_usb_cam)
- [D-Robotics hobot_dnn](https://github.com/D-Robotics/hobot_dnn)
- [D-Robotics rdk_model_zoo](https://github.com/D-Robotics/rdk_model_zoo)
- [RDK X5 Python 多媒体 API](https://developer.d-robotics.cc/rdk_x_doc/Basic_Application/multi_media_sp_dev_api/RDK_X5/pydev_multimedia_api_x5/ai-python-api)
- [RDK 发布说明](https://developer.d-robotics.cc/rdk_x_doc/Release_Note/release_note)
- [RDK X5 内存与 ION 文档](https://developer.d-robotics.cc/rdk_doc/Advanced_development/linux_development/driver_development_x5/memory)
- [TROS 文档](https://developer.d-robotics.cc/tros_doc/tros)
- [TROS hobot_codec 示例](https://developer.d-robotics.cc/tros_doc/quick_demo/hobot_codec)