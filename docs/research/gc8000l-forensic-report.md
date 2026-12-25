All verification is complete — both agent reports are spot-checked, the ION contradiction is resolved, and Issue 1's root cause is now backed by the dump, the vendor DDK, and two upstream 2026 patches. Here is the final report.

---

# RDK X5 · Live-hardware forensic report — Issues 1, 2, 3

**No kernel/Mesa sources were edited and nothing was committed.** Everything below is from static inspection of your tree (`etnaviv-wayland` @ `91175937a`, Mesa 26.3.3 stock), the vendor DDK in-tree (`drivers/misc/verisilicon/gc8000l/`), and the devcoredump `/mnt/rdk-build/out/etnaviv-ts-devcd.bin`.

## 0. Tools delivered (as requested)

```bash
python3 /tmp/decode_etnaviv_dump.py --dump /mnt/rdk-build/out/etnaviv-ts-devcd.bin all --fault 0xfdfd3500
python3 /tmp/decode_etnaviv_dump.py --dump ... cmd --focus 0x2998 --radius 32
python3 /tmp/forensic/ringtrace.py /mnt/rdk-build/out/etnaviv-ts-devcd.bin        # walks the ring like the FE
python3 /tmp/forensic/vendor/simplify.py <file> <first> <last>                    # evaluates vendor DDK bitfield macros
```

Decoder covers: register snapshot, MMU page tables (MTLB/STLB with PTE flags), all BO IOVA ranges + BOMAP cross-check, RING/CMD decode with every TS/BLT/PE/NTE/SAMPLER register write named from the Mesa `*.xml.h` headers.

---

## ISSUE 1 — TS MMU fault storm + yellow tiles (GC8000L rev 0x6214)

### 1.1 What the dump PROVES

| # | Fact | Evidence |
|---|------|----------|
| P1 | Every BO of the hanging submit is fully and correctly mapped | MMU↔BOMAP cross-check: **0 mismatches** over 4336 pages; PTEs = pa\|0x5 (present+writable) |
| P2 | The submit itself never programs the faulting address | All **48** address-valued register writes in the CMD buffer resolve inside this submit's 7 BOs (0 outside). `TS_COLOR_STATUS_BASE=0xff00e000` (BO#3, 16 KiB), `TS_COLOR_SURFACE_BASE/PE_PIPE_COLOR_ADDR=0xff012000` (BO#1, 8 MiB), vertex `0xfef0e000`, VS/PS icache `0xfef0d000/0xfef0c000`, NTE descriptors `0xffffb000`, BLT src/dst = BO#0/BO#1 |
| P3 | The faulting address belongs to **another process's address space** | `0xfdfd3500` is 0x103ab00 *below* the TS buffer and 0x103eb00 below the shadow base; it is in no BO of the submit and not mapped in PTA 0. All 8 logged fault addresses (0xfbdc7000…0xfff7af80) are **128-byte aligned** (5 end in `…f80`) and live in the per-process BO band |
| P4 | The GPU is hung inside the 3D draw, not in a BLT/TS op | `HI_IDLE_STATE=0x7fffbf82`: busy = FE, PE, SH, PA, SE, RA, MC (+AXI_LP); idle = TS, BL, TX, DE. One `DRAW_INSTANCED` (6 verts) at +0x790; copy-out BLT not yet reached |
| P5 | **The FE prefetcher ran past the end of the submitted command stream** | `FE_DMA_ADDRESS=0x2998`, but the submitted stream ends at 0x2880 (kick LINK granted only 272 words from 0x2000). `FE_DMA_LOW/HIGH = 0801021a/00000001` = a *stale* `LOAD_STATE SH_ICACHE_CONTROL←1` word in the slack of the same 4 KiB suballoc granule. `FE_DMA_DEBUG_STATE=0x805`: CMD_STATE=LOAD1, DMA_STATE=IDLE, FETCH_STATE=VALID — fetch DMA parked, FIFO full, decoder blocked behind it |
| P6 | The hanging job is an innocent compositor frame | PTA 0 (first PTA-0 job after the last reset), render-shadow path: BLT copy-in (linear CMA scanout BO#0 → supertiled shadow BO#1) → 1 draw with `TS_MEM_CONFIG=0x480` (COLOR_COMPRESSION\|FORMAT 4, **no** FAST_CLEAR → TS software-invalid) → copy-out with **no TS/compression bits** (raw copy). Ring shows 3 contexts (PTA 0/1/6) alternating jobs; H follows a PTA-6 (Chromium GPU) job |
| P7 | Dumped memory state | Shadow BO#1 all zeros; TS BO#3 all zeros; scanout BO#0 (CMA, pa 0xa4400000) contains 61,548 × `0xfffffc00` (bright yellow), 39,409 × `0xffff0000`, 13,727 × `0x0000ffff` — the on-screen "yellow tiles" are literally these words |
| P8 | Your kernel already contains the 2026 TS-flush fix | `9249172f7 "Always emit the TS cache flush, also when a BLT engine exists"` (= CVE-2026-99604 fix), `a6349ffb6` (shader L1), `915b8e0e2` (flush-seq). The ring's return sequence contains **both** `TS_FLUSH_CACHE←1` and the BLT kick |

### 1.2 What the dump RULES OUT

- **Mesa bug in the stream**: register programming is internally consistent (P2); TS size math is *correct*: 1920×1088, 256 B tiles, 4 bits/tile → 16,320 B → 16 KiB BO ✓ (`etnaviv_resource.c:247-249`, `etnaviv_screen.c:947-950`); `TS_MODE_256B` chosen correctly (stride 0x7800 % 256 == 0); `SINGLE_BUFFER` handled (both `PE_PIPE_COLOR_ADDR` equal); `TS_RT_*`/per-RT path (TS_FC_VULKAN_SUPPORT) unused (1 RT); NTE descriptors and vertex streams fine.
- **MMUv2 setup**: PTA descriptors, `PTA_CONFIG` id, `MMUv2_CONFIGURATION←0x18` flush sequence all match the vendor for this chip; `MC_MMU_{FE,TX,PE,PEZ,RA}_PAGE_TABLE` all read 0 = correct PTA under H.

### 1.3 Root cause

**PROVEN class:** the faulting transactions are issued from **GPU state that does not belong to the running job** — they target 128-byte-aligned IOVAs (TS-cache-line / fetch-burst granularity) that exist only in *other processes'* address spaces, under the *compositor's* page table, exactly matching the "faults blamed on an innocent process" class. This can only happen across the kernel's per-process **PTA switch** that happens between jobs.

**Primary mechanism (strong, upstream-corroborated in Dec 2026):**

1. **The kernel never stalls the FE prefetch engine across the MMUv2 flush.** Your GC8000L reports `chipMinorFeatures5.FE_ALLOW_STALL_PREFETCH_ENG` (bit 0x02000000; confirmed =1 in the vendor DB, `gc_feature_database.h:327` for `gc8000L_V2`). The vendor DDK keeps `hardware->stallFEPrefetch` for exactly this chip (`gc_hal_kernel_hardware.c:2344`) and sets **bits [29:28]=0b11 on both `GL_SEMAPHORE_TOKEN` and `FE_STALL_TOKEN`** in every MMU-flush / page-table-switch path (`gc_hal_kernel_hardware.c:5558, 5655, 6060, 6118, 21073, 21170`). Upstream etnaviv just fixed the same thing: [drm/etnaviv: Stall the FE prefetch on MMUv2 flush](https://patchwork.freedesktop.org/patch/774897/) (Gmeiner, Dec 2026; *"The FE prefetch engine can run ahead of an MMUv2 flush and use stale translations. This shows up as a spurious MMU fault"* — found on a **GC7000L**, same family/rev 0x6214 as ours). Your 6.1.83 tree predates it and emits plain tokens (`etnaviv_buffer.c:371-376`, `129-143`). Your dump independently proves the behavior: **P5 — the fetch DMA is parked 0x118 bytes past the end of the granted prefetch window, in stale granule data.**
2. **TS-cache state leaking across the PTA switch.** The symptom set (128-byte-aligned foreign addresses, faults only when TS is enabled, storm under multi-client load) also matches the [CVE-2026-99604](https://lists.openwall.net/linux-cve-announce/2026/11/20/30) failure mode — *"dirty tile status cache lines survive job end and are written back on the next flush, using that job's page table — writes land in the wrong address space … MMU faults and GPU recoveries blamed on an innocent process, ~1100 per run"*. Your tree already emits both flushes (P8), which closes the known hole; what your tree still lacks vs the vendor for this chip is the **ordering**: the vendor stalls FE→BLT *before* `GL_FLUSH_CACHE`/`TS_FLUSH_CACHE` and does **not** emit the BLT kick on this core (it has `PE_TILE_CACHE_FLUSH_FIX`, so `TS_FLUSH_CACHE` alone is authoritative). etnaviv emits the BLT kick (re-triggering the last user BLT command — on Chromium jobs a **TS-reading** copy with `BLT_SRC_TS` set) *between* the TS flush and the stalls, with no pre-stall. That leaves a window where TS-cache lines referencing the *previous* context's buffers are (re-)cached after the flush and written back under the next job's page table.
3. **Why only Chromium:** it brings ≥3 GPU processes with per-frame PTA alternation, massive BO churn at startup (matches your startup burst), and — uniquely — it consumes the **Vivante TS/DEC400 dmabuf modifiers** that etnaviv advertises (`etnaviv_screen.c:759-762`), enabling the sampler-TS (`VIVS_TS_SAMPLER_*`, `etnaviv_texture.c:109-118`) and TS-copy paths in both the GPU process and the compositor. cage+glmark2 is 2 contexts with modifier-less buffers → the race windows are rarely hit. `no_ts` removes *all* TS metadata (no TS BOs, no TS modifiers advertised, no TS cache use) → 0 faults, binary causation explained.

### 1.4 Exact patch specs

**(K1) Backport "Stall the FE prefetch on MMUv2 flush" — primary fix, minimal and upstream-identical.** All macros already exist in your tree (`cmdstream.xml.h:198-200`, `state.xml.h:260-262`, `common.xml.h:311`):

```diff
--- a/drivers/gpu/drm/etnaviv/etnaviv_buffer.h
+++ b/drivers/gpu/drm/etnaviv/etnaviv_buffer.h
@@ static inline void CMD_STALL(struct etnaviv_cmdbuf *buffer, u32 from, u32 to)
+static inline void CMD_STALL_PREFETCH(struct etnaviv_cmdbuf *buffer, u32 from, u32 to)
+{
+	buffer->user_size = ALIGN(buffer->user_size, 8);
+	OUT(buffer, VIV_FE_STALL_HEADER_OP_STALL);
+	OUT(buffer, VIV_FE_STALL_TOKEN_FROM(from) | VIV_FE_STALL_TOKEN_TO(to) |
+		    VIV_FE_STALL_TOKEN_UNK28(0x3));
+}
+static inline void CMD_SEM_PREFETCH(...)   /* same, or'ing
+	VIVS_GL_SEMAPHORE_TOKEN_UNK28(0x3) into the CMD_LOAD_STATE value */
```
and in `etnaviv_buffer_queue()` gate + use it at the MMUv2 flush (`etnaviv_buffer.c:371-376`) and in `etnaviv_cmd_select_pipe()` (`:129-143`):
```c
	bool stall_fe_prefetch = !!(gpu->identity.minor_features5 &
			chipMinorFeatures5_FE_ALLOW_STALL_PREFETCH_ENG);   /* = true on GC8000L 0x6214 */
```
This mirrors galcore bit-for-bit (bits [29:28]=0b11 on both tokens in MMU-flush paths only — not on every stall, matching the [review feedback on Drake's earlier version](https://patchwork.freedesktop.org/patch/774872/)).

**(K2) Vendor-order end-of-job sequence — optional hardening / experiment B.** In `etnaviv_buffer_queue()`'s return path (`etnaviv_buffer.c:415-437`) and `etnaviv_cmd_flush_ts` (`:171-179`), for cores with the PE tile-cache flush fix: emit `[BLT_ENABLE←1; SEM/STALL FE→BLT; BLT_ENABLE←0]` *before* `GL_FLUSH_CACHE`/`TS_FLUSH_CACHE`, and drop the BLT kick after it (vendor behavior for this exact silicon). Needs a feature test for the fix bit (not currently mapped in etnaviv's headers — hardcode per-chip or add from the vendor DB).

**(M1) Mesa — yellow tiles (display corruption), apply only if tiles persist after K1.** The dump's state combination (P6) is a real correctness hole: with `v4_compression`, `COLOR_COMPRESSION` is enabled for the draw while the software model says TS-invalid, and the copy-out then ignores TS (`etnaviv_blt.c:976` `if (etna_resource_level_ts_valid(src_lev))`) — but the hardware *did* update TS entries and may have compressed tiles it wrote, so the raw copy-out ships compressed data as pixels (the 0xfffffc00 regions, P7). Minimal safe fix — don't enable compression when TS is software-invalid, in `etnaviv_state.c` (~line 336-346):

```c
	if (level->ts_compress_fmt >= 0 && etna_resource_level_ts_valid(level)) {
		cs->PE_COLOR_FORMAT &= ~VIVS_PE_COLOR_FORMAT_OVERWRITE; /* only if !v4_compression */
		ts_mem_config |= VIVS_TS_MEM_CONFIG_COLOR_COMPRESSION |
			VIVS_TS_MEM_CONFIG_COLOR_COMPRESSION_FORMAT(level->ts_compress_fmt);
	}
```
(cost: loses compression on the shadow path only; alternative perf-preserving variant = mark the level TS-valid after any draw into a compressed level, so copy-out uses `src.use_ts=1` — bigger change, keep as plan B).

### 1.5 Discriminating on-hardware tests

1. K1 only, default Mesa, `webgl-test.html`: expect **0 MMU faults**; if faults gone but yellow tiles remain → apply M1.
2. If faults persist with K1 → add K2 (isolates the TS-cache ordering window).
3. Control: cage+glmark2 default TS, 10 min (expect 0 faults — 2 contexts, no TS-modifier buffers).
4. Optional micro-proof: with K1, dump again on any hang — `FE_DMA_ADDRESS` must now sit ≤ end-of-stream; and read `VIVS_MMUv2_EXCEPTION_ADDR` on first fault to confirm the address band changes/disappears.

---

## ISSUE 2 — lower-half HDMI flashing (even under `no_ts`)

**Verdict: `.prepare_fb` is NOT the bug on this kernel — the flicker is not a fence/flip bug at all; the evidence points to Issue 3's display-FIFO underflow.**

Verified in your tree (not just in theory):

- `drivers/gpu/drm/drm_atomic_helper.c:2570-2583`: since 5.15, when `.prepare_fb` is NULL and `DRIVER_GEM` is set, the core calls `drm_gem_plane_helper_prepare_fb()` itself. `vs_drv.c:91` sets `DRIVER_GEM`, `vs_drv.c:178` uses `drm_atomic_helper_commit` → fences are imported and `drm_atomic_helper_wait_for_fences` runs (`drm_atomic_helper.c:1789`). So etnaviv's per-BO WRITE fence (`etnaviv_gem_submit.c:199-211`, `dma_resv_add_fence(..., DMA_RESV_USAGE_WRITE)`) is already waited on by vs-drm today.
- Resv sharing is real both directions: `drm_prime.c:892` (export: `.resv = obj->resv`) and `drm_prime.c:956` (import: `obj->resv = dma_buf->resv`).
- Flip path: DC8000Nano latches all display registers through shadow registers at vblank, gated by `GCREG_PANEL_CONTROL.VALID` (`dc_8000_nano.c:141-148, 232-261, 729-735`); vblank event armed after commit (`vs_crtc.c:327-349`). No mid-frame-update path found. `webgl-test.html` (light load) is perfectly clean — a fence bug would corrupt there too.

**Remaining explanation (strong):** during heavy GPU DMA (100k particles), the DC's layer read FIFO drains mid-frame → underflow → the rest of the frame outputs stale/garbage lines = "lower half flashes". Consistent with: heavy-load-only, lower-half geometry (scanout is top-down; starvation begins mid-frame), and the fact that your `dc8000_qos` priority-7 change reduced underflow counts in the same sessions (92→32).

**Patch spec (recommended, zero behavior change, future-proofing + upstream parity):**
```c
// vs_plane.c:216
static const struct drm_plane_helper_funcs vs_plane_helper_funcs = {
	.atomic_check  = vs_plane_atomic_check,
	.atomic_update = vs_plane_atomic_update,
	.atomic_disable = vs_plane_atomic_disable,
	.prepare_fb    = drm_gem_plane_helper_prepare_fb,   // + #include <drm/drm_gem_atomic_helper.h>
};
```

---

## ISSUE 3 — `dc8000Nano` `underflow count` interrupts

**(1) Exact hardware condition (PROVEN from register docs + code):** `GCREG_DISPLAY_INTR` (0x02138) bit 29 = `PANEL_UNDERFLOW` (read-to-clear), enabled via 0x0213C bit 29 (double-buffered). Source: `GCREG_PANEL_STATE` (0x020F8) bit 1 `VIDEO_UNDER_FLOW` / bit 2 `OVERLAY_UNDER_FLOW` — per the header comments (`dc_8000_nano_reg.h:1152-1161`), **set when a display layer's pixel-fetch FIFO empties during active scanout** — i.e. DDR/AXI read latency for the scanout buffer exceeded the FIFO depth while pixels were needed. Not related to commit timing: commits are fully shadow-gated.

**(2) The `dc_replace_property_blob_from_id` misattribution — PROVEN, it is symbol stripping, not inlining.** `vs_drm.ko` is installed stripped (`--strip-unneeded`): the only local symbols are 25 compiler `$x` markers. `dc_hw_proc_vblank` is a static function living in `.text` 0x378c; the nearest preceding *global* symbol is `dc_replace_property_blob_from_id` at 0x1f2c, next is `get_buffer_addr` at 0x3f20 — so kallsyms attributes everything in that 8 KB range to it. Verified against the built module. Fix: `INSTALL_MOD_STRIP=1` is *not* what you want (that strips more); instead install unstripped, or `nm`-check your module install step — the message really comes from `dc_hw_proc.c:989`.

**(3) Allocation path — one correction to the earlier audit:** the claim "ION dumb path is dead" is wrong at runtime. The shipped `x5-rdk-v1p0.dtb` marks all ion nodes `disabled`, but **U-Boot enables the matching set at boot** ("UBoot will enable corresponding node when ddr size is confirmed", `x5-memory.dtsi:60`), and your dump proves it: the compositor's scanout BO#0 is one **physically contiguous** 8 MiB block at pa 0xa4400000 — inside the `ion_reserved_1g@A4100000` (112 MiB ion-pool) region — exactly what the ION pool heap produces (`vs_gem.c:58` `ion_alloc`; `CONFIG_VERISILICON_GEM_ION=y`). So: display buffers are plain reserved DDR from the ion-pool; the `dma_alloc_attrs`/`DMA_ATTR_*` branch (`vs_gem.c:188`) is unused; no special caching attributes are in play. The underflow is genuine **DDR/AXI bandwidth contention**, not a config artifact.

Also confirmed: the handler at `dc_hw_proc.c:987-997` disables the underflow IRQ on hit and re-enables it at the next vblank — so your "2–4/s" is *underflow-present frames*, real and vblank-rate-limited. QoS side (`drivers/soc/hobot/ddr_monitor/horizon_noc_qos.c`): writing `priority` forces `mode=0` unless `advanced=1` is written first, and `noc_qos_restore` re-clobbers 2-port nodes from port 0 — so make the priority setting permanent via DT (`d-robotics,read-priority` at probe) rather than sysfs, which resets.

**Minor real bug found:** `disp_get_underflow()` (`dc_8000_nano.c:475-480`) returns `!!read(PANEL_STATE)` — including bit 0 `FLIP_IN_PROGRESS` — instead of masking the underflow bits (0x6). Any consumer of that property will report underflow on every flip.

**Recommended fixes (in priority order):**
1. DT/probe-default `dc8000` read priority 7 (+ `cpu_ace_qos=3`) — you already measured 92→32; make it persistent.
2. Rate-limit `DRM_DEV_ERROR` (or demote to `DRM_DEV_WARN_RATELIMITED`) and read `GCREG_PANEL_STATE` bits 1/2 in the handler to name the layer (video vs overlay).
3. Fix `disp_get_underflow` mask to 0x6.
4. Keep DDRC devfreq governor `performance` during the Chromium session (your `x5-ddrc.c` SMC-based DVFS is the other contender for the mid-frame starvation).
5. Longer-term: the `underflow count` message storm and Issue 2's flashing should both quiet down together if DDR arbitration is fixed — use them as one metric.

---

### Confidence summary

| Claim | Status |
|---|---|
| Faulting addresses come from state of *other* processes' contexts, not from the hanging submit | PROVEN (P1–P3) |
| FE prefetcher runs past job-end/prefetch-grant on this chip | PROVEN (P5) |
| Kernel lacks the FE-prefetch-stall bits the vendor sets on this exact chip (upstream fix exists, Dec 2026) | PROVEN (code diff + vendor DB) |
| TS-cache dirty-line write-back across PTA switch is the faulting transaction | STRONG (matches CVE-2026-99604 symptom class + 128 B alignment + no_ts causation); exact microarchitectural path not separable from one dump — K1/K2 tests discriminate |
| Yellow tiles = compression-on-while-TS-invalid + TS-less copy-out | STRONG (P6/P7 mechanism deterministic in dump); apply M1 only if tiles survive K1 |
| Issue 2 not a fence/flip bug; flashing = Issue 3 underflow | PROVEN (fallback + resv + shadow-latch verified) / STRONG (visual mechanism) |
| Issue 3 underflow = layer FIFO starvation; ION alive at runtime; dmesg tag = symbol stripping | PROVEN |

Sources: [CVE-2026-99604 announcement](https://lists.openwall.net/linux-cve-announce/2026/11/20/30) · [Red Hat bug 2577659](https://bugzilla.redhat.com/show_bug.cgi?id=2577659) · [drm/etnaviv: Flush the tile status cache through both the PE and BLT (lore)](https://lore.kernel.org/all/20261102-etna-pe-ts-flush-v1-1-e4454ed86f85@igalia.com/) · [drm/etnaviv: Stall the FE prefetch on MMUv2 flush (patchwork 774897)](https://patchwork.freedesktop.org/patch/774897/) · [drm/etnaviv: set FE stall prefetch bits (patchwork 774872)](https://patchwork.freedesktop.org/patch/774872/) · [lore thread](https://lore.kernel.org/dri-devel/20261201-etnaviv-stall-prefetch-v1-1-1e384b2325a8@baylibre.com/T/) · [Lucas Stach 2016: space out cmdbuf IOVA on MMUv2 (FE stale-TLB precedent)](https://kunit.googlesource.com/linux/+/7c971c62dd543a323a0cabc0c559caea1759f59f%5E%21/) · [Mesa: properly set additional DEC400 compression states](https://gitlab.freedesktop.org/lynxeye/mesa/-/commit/412201169785b63edafe99063df024bb36bddc18) · [NXP forum: Etnaviv MMU fault thread](https://community.nxp.com/t5/i-MX-Processors/Etnaviv-GPU-MMU-fault-Page-not-present/m-p/2262177)

When you're ready to implement, I can write the K1 backport (plus the optional K2 and M1) as proper patches on `etnaviv-wayland` — say the word and I'll prepare them for your review before anything is committed.