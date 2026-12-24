# RDK X5 — Chromium 硬件合成 恢复包(重装系统后按此恢复)

覆盖 2026-12-22 / 12-23 两个 session 的全部修复:Chromium GPU 合成 + 闪屏修复 + 桌面花屏修复。
所有文件在本目录(`rdk-chromium-egl/`)中,已与板上版本 md5 校验一致。

## 前置条件(官方镜像自带,重装后检查)

1. 官方 Ubuntu 22.04 桌面版镜像,`/usr/hobot/lib` 里的 Vivante 用户态(镜像自带,无需备份)。
2. **GPU 档案已启用**:`/etc/X11/xorg.conf.d/2-dr-accel.conf` 存在(若叫 `2-dr-accel.conf.disable`,
   用 `srpi-config → Display Choice → GPU` 启用或直接改名),然后**必须重启**
   (`S70loadko` 会以 `drm=1` 加载 galcore,vs-drm 成为 card1)。
   重启后验证:`grep "glamor X acceleration" /var/log/Xorg.0.log`
   → 应看到 `glamor X acceleration enabled on Vivante GC8000L`。

## 文件放置

| 本地文件 | 板上目标 | 说明 |
|---|---|---|
| `rdk-vivante-gpu` | `/etc/chromium.d/rdk-vivante-gpu` | Chromium 启动 flags:shim 路径 + `--use-angle=gles-egl` + `--disable-gpu-sandbox` + `VIV_X11_SWAP_INTERVAL=1` |
| `2-dr-accel.conf` | `/etc/X11/xorg.conf.d/2-dr-accel.conf` | 在厂商原版(modesetting+glamor, kmsdev card1)基础上加了 **`Option "PageFlip" "false"`** — 修桌面花屏,禁掉 Xorg 的 flip |
| `libEGL.so.1` | `/usr/local/lib/rdk-chromium-egl/libEGL.so.1` | 编译好的 EGL shim(arm64);目录需自建 |
| `shim.c` `gen_stubs.py` `stubs.inc` `egl-exports.txt` | `/usr/local/src/rdk-chromium-egl/` | shim 源码 + 生成产物(重编译用) |
| `webgl-bench.html` `webgl_server.py` `webgl-test.html` | `/home/sunrise/` | 基准测试页与测试服具 |

放置命令(sunrise 用户,sudo 免密):

```bash
sudo mkdir -p /usr/local/lib/rdk-chromium-egl /usr/local/src/rdk-chromium-egl
sudo cp rdk-vivante-gpu /etc/chromium.d/rdk-vivante-gpu
sudo cp 2-dr-accel.conf /etc/X11/xorg.conf.d/2-dr-accel.conf     # 重启 lightdm 生效
sudo cp libEGL.so.1 /usr/local/lib/rdk-chromium-egl/libEGL.so.1
sudo cp shim.c gen_stubs.py stubs.inc egl-exports.txt /usr/local/src/rdk-chromium-egl/
cp webgl-bench.html webgl_server.py webgl-test.html ~/
sudo systemctl restart lightdm
```

## 运行时设置(不落盘为文件,重装后要重新执行)

```bash
xfconf-query -c xfwm4 -p /general/use_compositing -s false
```

**必须保持 false**:合成 WM → 32 位 ARGB 顶层窗口 → Vivante EGL 无 RGBA 窗口 config
→ Chromium 会静默退回软件呈现(纯呈现开销 ~150ms/帧)。

## 原理速记(为什么是这几个怪招)

- **闭源栈上所有 page-flip 路径都是坏的**(fence 同步):全屏 GL 客户端闪屏、
  桌面未重绘区域显示陈旧显存(花屏),全部绕开 = 客户端交换走拷贝(shim 拦截
  `eglSwapBuffersWithDamageKHR/EXT` → 普通 `eglSwapBuffers`,`eglSwapInterval` clamp ≥1)
  + Xorg 侧禁 flip(`PageFlip false`)。
- `--disable-gpu-sandbox`:GPU 进程的 DRI2/pixmap ioctl 被 sandbox 拦 → exit 256 崩溃循环;
  渲染进程 sandbox 不受影响。
- shim 必须**懒加载** Vivante(不能有 DT_NEEDED 依赖):Vivante 栈加载即开线程,
  会撞 Chromium 沙箱的单线程初始化要求(GPU 进程秒崩,exit 5)。源码见 shim.c 头注释。

## 重新编译 shim(仅当换了驱动版本需要重生成导出表时)

```bash
cd /usr/local/src/rdk-chromium-egl
nm -D --defined-only /usr/hobot/lib/libEGL.so.1 | awk '$2=="T"{print $3}' | grep '^egl' | sort > egl-exports.txt
python3 gen_stubs.py egl-exports.txt /usr/include/EGL/egl.h /usr/include/EGL/eglext.h > stubs.inc
gcc -O2 -fPIC -shared -Wall -o libEGL.so.1 shim.c -Wl,-soname,libEGL.so.1 -lX11 -ldl -lpthread
sudo cp libEGL.so.1 /usr/local/lib/rdk-chromium-egl/libEGL.so.1
```

## 验证清单(恢复后逐项确认)

1. `chromium` 启动 → `chrome://gpu`:
   - `Compositing: Hardware accelerated`
   - WebGL 渲染器:`ANGLE (Vivante Corporation, Vivante GC8000L, OpenGL ES 3.1)`
   - `GPU process crash count: 0`
2. 打开 `~/webgl-bench.html`:`?particles=1000&sprites=4&seconds=10`
   → 期望 **~43-56 fps 均值 / 16.7ms 中位**(≈vsync);`?particles=100000`(默认)→ ~19fps(GPU 填充率上限,正常)。
3. 桌面面板/时钟应全程干净无花屏;若花屏复发,首先确认 `PageFlip "false"` 还在 xorg conf 里。
4. 屏幕出现任何闪烁/花屏时,禁忌排查方向:**不要**开 xfwm 合成、**不要**去掉 shim 或 PageFlip=false —
   这两者分别会退回软件合成和 flip 路径。

## 不需要备份/与本配置无关的东西

- weston、glmark2-es2-wayland(实验用的 apt 包,重装按需 `apt install weston glmark2-es2-wayland`)
- `/tmp` 下的一切辅助脚本(会被重启清空,RESTORE 流程可自建)
- Wayland 路线调研结论见记忆档 `rdk-x5-wayland-routes`(下个 session 讨论)
