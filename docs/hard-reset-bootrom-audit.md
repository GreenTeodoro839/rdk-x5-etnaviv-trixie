# 结论：硬复位（raw 看门狗咬死）掉 BootROM，在原版系统上**从未发生过也从未被测过** —— 这不是我们 Trixie 内核引入的回归，但也**不是**“原版也会这样”的正常行为

## 一、先回答你的疑问：为什么 `1f16db202` 在 init 里恢复了 `ECC_EN=1`，硬复位还是掉 BootROM？

**因为这次 ECC_EN 根本不是出错的那一位。** 复位瞬间 flash 的 REG_CFG 状态是 `ECC_EN=1`（=POR）、`OTP_EN=0`（=POR）、`QE=1`（≠POR 0）—— 我们 init 恢复把 flash 侧拉到只差 QE 一位。而 **QE=1 不是凶手的证据来自原版系统本身**：

| 证据 | 来源 |
|---|---|
| 原版内核 = 同一棵 `D-Robotics/x5-kernel` 6.1.83（SD 卡 `/lib/modules` 确认），`core.c`/`spi-dw-mmio.c` 除我们的两个 commit 外零改动（`a42162c18` 只是仓库导入边界） | git 历史 |
| 原版 DTB `x5-rdk-v1p0.dtb` 的 `spi-flash@0` 同样是 `spi-tx/rx-bus-width = <4>`（50 MHz）—— 原版 `spinand_init_quad_enable()` 同样在 **probe 时就置 QE=1**，且**没有任何 shutdown 钩子**去清它（反编译确认，与 `x5-rdk.dtsi:819-826` 一致） | `/tmp/rdkx5-stock/x5-rdk-v1p0.dts`（已从 ro 挂载拷出） |
| GD5F1GQ5 datasheet：QE = B0h[0]，volatile，POR=0，**`0xFF` reset 也不恢复**（1f16db202 commit 里那条"FF 复位不清 REG_CFG"的断言被 datasheet 证实）；QE 只 gate quad 输出（6Bh/EBh/32h/EEh），ROM 冷启动用的单/双 lane 读不受影响 | GD5F1GQ5UExxG Rev1.6MT |
| 原版 idle 时 flash 是 `QE=1` + `ECC_EN=0`（upstream `spinand_init` 在 `core.c:1265` 清 ECC；原版没有 fw_env.config、没有任何东西读 `/dev/mtd*`）—— **两位都≠POR，却照样活了** | 原版 journal |

## 二、原版系统到底怎么表现（SD 卡 journal 的硬证据）

原版 journal 完整记录了 18 次启动的 `hobotboot.reason=`（`boot.cmd` 里 U-Boot 从 AON_STATUS_REG1[7:4] 取值传给内核 cmdline）：

- **`COLD_BOOT` × 多次、`REBOOT_CMD` × 2**（含 kernel `syscon-reboot-mode` 写的 reason=2）
- **`PANIC` × 1** —— 就是 12-23 那次 vs-drm underflow 风暴后的死机。kernel log 最后是无限 `underflow count NNN` 刷屏然后死寂，但 AON 里记的是 **PANIC 而不是 WDT**：说明原版那次冻结走了 **pretimeout→panic→emergency restart** 这条*有序*路径（panic notifier 写 reason=3 → `panic_timeout` 重启），**没有走 raw 硬件咬死**。这次跳过全部 `.shutdown` 的不优雅复位**成功回来了**。
- **`WDT` × 0 —— 原版历史上从未发生过一次 raw 看门狗硬复位。**

所以对你的原问题：“硬复位进 BootROM 正常吗？”——
1. **原版没掉过 BootROM**，它唯一一次不优雅复位（panic 路径）带着和我们完全相同的 QE=1/dw 残留照样起来了。不能说“原版也这样、所以正常”。
2. 但这个失败模式是 **X5 平台级脆弱路径**，不是我们的回归：vendor 自己在 3.4.1 release note 里写"significantly increasing cold boot and warm reboot success rates"、2026-03 的 U-Boot `c9e59ff5` 加防御性 QSPI controller reset（"Ensure SPI MASTER mode in init"）——mask ROM V4.1 没有防御、永远修不了；第三方项目也报过 [warm reboot → BL2 校验失败 → 反复进 BootROM 停在 DFU，冷启动正常](https://github.com/xuguosheng110/rdk-x5-fnos/pull/9)。
3. 我们的内核侧状态在**每一个可验证维度**上要么与原版完全一致，要么**更接近 POR**（ECC_EN=1 init 恢复、shutdown 清 QE/pulse dw reset、GPU park）。

## 三、那这次到底是什么坏掉的？（root cause 分层）

**已证死**（不是凶手）：`ECC_EN`（=POR 1）、`QE=1`（原版共享且活着）、dw syscon CS bits=0x1 + CTRLR0 残留（原版共享且活着）。

**真正的判别因素是复位那一刻的 SoC 全局状态**：raw WDT 咬死发生在 `modprobe -r wave5` 的 **NOC/LPI idle 死锁**中间。vendor 自己的 idle 机制（`drivers/power/hobot/idle.c`，0x31032000 的 QREQ/QACCEPT 握手，`IDLE_ACK_TIMEOUT=3000`）覆盖的 idle-dev 里包括 **`hpsclks`（QSPI core/bus 时钟的来源）、`aonclks`、乃至 `aonrst`（AON 复位控制器本身）**，idle 域表里有 **`ISO_PD_HSIO = 0x400`（QSPI 所在的电源岛）**。也就是说那次 rmmod 把 ROM 读 flash 依赖的、且**软复位后唯一存活的 AON/CRM 时钟-复位-控制器域**卡在了半个低功耗切换状态（既不是 POR 也不是普通 Linux 残留），外加未 park 的 etnaviv。mask ROM V4.1 不做防御性再初始化 → 读不出 BL2 → `CheckSum failed to load extension FW ID 1` → UART xmodem `CCCC`。

还有一条**我们与原版在复位路径上的实打实差异**：我们的内核 config **没开 `CONFIG_WATCHDOG_PRETIMEOUT_GOV`**（`/mnt/rdk-build/out/kbuild/.config:3473`）—— 原版把看门狗场景转成了 panic 紧急重启（实测能活），我们直接 raw 咬死，什么软件都没跑。诚实说明：raw 复位瞬间哪些具体寄存器导致 ROM 读失败无法事后取证（那一次没有串口 log 之外的任何 dump），但候选被上面三条已证死的排除法 + 存活域分析收窄到 AON/HSIO/QSPI 时钟复位域与 GPU 域。

## 四、能不能让 raw WDT 也干净启动？（+ tradeoffs）

**`shutdown()` 类修复在 raw 咬死场景结构性无效** —— 没有任何“复位前软件瞬间”可利用。可行与不可行：

1. **最有价值：开 `CONFIG_WATCHDOG_PRETIMEOUT_GOV_PANIC`**（+ `pretimeout_governor=panic`、保留 `panic_timeout`）。把“看门狗要咬”转成原版实测存活的那条 panic→紧急重启路径，还顺带留下 reason=PANIC 与 pstore 取证机会。tradeoff：真死锁到 IRQ 都进不来时仍会 raw 咬死（NOC 死锁是否到那个程度取决于具体 wedge）。
2. **别在生产上 `rmmod` vpu 系模块**（或给 idle 握手加 bail-out）——消除这个触发器本身。
3. 顺手补一个已发现的缺口：`spinand_mtd_resume()`（`core.c:1203`）resume 后会重新把 ECC 清零，`1f16db202` 只修了 init 没修 resume。
4. **QE 不用动**：与原版共享、证据无害；把 DTB 改成 single-lane 没有收益（ROM 冷启动读法本来就不用 quad）。ECC/QE/dw 的 POR 卫生我们已经做得比原版好。
5. **别指望升级 miniboot/U-Boot 解决这个失败点** —— `c9e59ff5` 的防御在 mask ROM **之后**才跑；ROM 读的就是 NAND 里的 miniboot/BL2，本内容完好无需 XBurn。恢复手段不变：断电冷启（POR 把 flash 位与 AON 域全部归位）。

关于你问的“SoC WDT 复位到底重不重 SPI controller/pinmux”：不重——这正是 `da9801bc2` 存在的原因（CRM/复位控制寄存器在 AON 域、软复位存活），且原版同样残留也证明这不是充分条件；off-chip NAND 的 volatile 位连 `0xFF` 都清不掉，只有断电。串口那条 `CheckSum failed to load extension FW ID 1` 就是 BL1（mask ROM 内）读 BL2/extension FW 校验失败后的 UART 下载 fallback，与 [原版论坛上 BootROM V4.1 失败链路](https://forum.d-robotics.cc/t/topic/35354/5)同款。

（SD 卡全程 `mount -o ro,noload` + 同命令内 `trap umount`，共 4 次挂载全部即时卸载；内核树只读。）

Sources: [GD5F1GQ5UExxG Rev1.6MT datasheet](https://www.gigadevice.com.cn/Public/Uploads/uploadfile/files/20241012/DS-SP00888-GD5F1GQ5UExxG-Rev1.6MT-107.pdf) · [GD5F2GQ5 QE/reset 默认值 datasheet](https://www.gigadevice.com.cn/Public/Uploads/uploadfile/files/20241012/DS-SP00890-GD5F2GQ5UExxG-Rev1.7MT-416.pdf) · [rdk-x5-fnos PR#9（warm reboot BL2 校验失败→BootROM/DFU）](https://github.com/xuguosheng110/rdk-x5-fnos/pull/9) · [D-Robotics 论坛 X5 BootROM V4.1 启动失败链路](https://forum.d-robotics.cc/t/topic/35354/5) · [Upgrade miniboot 用户手册](https://d-robotics.github.io/rdk_x_doc/en/Quick_start/system-burn/upgrade-miniboot/?p=RDK+X5&v=3.5.0) · [NuttX gd5f.c QE 位定义](https://codeberg.org/lupyuen/incubator-nuttx/src/commit/8b92305265280d15a787486c1ea7a36e5c209401e/drivers/mtd/gd5f.c)