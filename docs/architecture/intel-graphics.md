# The Intel driver

<!-- summary: Iris Xe (Gen12): display, DMC, engines, execlists, the i915 render node -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md). The graphics framework the
driver plugs into is in [docs/Graphics.md](../Graphics.md).

## The Intel driver (Iris Xe, Gen12)

The first real GPU: the Iris Xe of Alder Lake-P (GT2, 8086:46A6, graphics
version 12 "Xe-LP", display version 13 "ADL-P"; Raptor Lake-P/U and
Alder Lake-N share it) and, where it costs little, Tiger Lake (the same
graphics, display version 12). Linux drives it with i915
(`drivers/gpu/drm/i915`); its xe driver takes it only with
`force_probe`, and Mesa's iris (OpenGL) and ANV (Vulkan) use i915's
interface on these chips, so that is the interface this driver serves.
Gen9 LP (Broxton/Apollo Lake, Gemini Lake) is in
[intel-graphics-gen9.md](intel-graphics-gen9.md): the display takeover,
DMC and display audio so far, the GT not yet.

### Where it comes from

Nearly all of i915 is MIT licensed (the files say `SPDX-License-Identifier:
MIT` or carry Intel's MIT notice); each derived unit keeps the notice
below this system's GPL header and names the files it follows. What is
GPL-2.0-only in Linux is not translated: the early quirks that find the
stolen memory (`arch/x86/kernel/early-quirks.c`) are written from the
register descriptions (BDSM, GGC in Intel's documentation and in i915's
MIT headers), Linux's `dma-fence`, `dma-resv` and IRQ helpers are the
framework's units. Register names, offsets and fields come from i915's
headers (`i915_reg.h`, `gt/intel_gt_regs.h`, `display/*_regs.h`,
`include/drm/intel/*.h`) and Intel's published Programmer's Reference
Manuals for Tiger Lake and Alder Lake.

| Unit (`kernel/drivers/graphics/intel/`) | What | From |
|---|---|---|
| `Drivers.IntelGpu` | probe, bring-up order, registration, the console's display | `i915_driver.c`, `i915_pci.c` |
| `Drivers.IntelPlatforms` | device IDs, platform and display version | `include/drm/intel/pciids.h`, `intel_device_info.c` |
| `Drivers.IntelRegisters`, `Drivers.IntelDisplayRegisters` | register offsets and fields | the headers above |
| `Drivers.IntelMmio` | register access, waits with timeouts, masked bits | `intel_uncore.c` |
| `Drivers.IntelForcewake` | the GT's power domains held awake | `intel_uncore.c` |
| `Drivers.IntelStolen` | stolen memory and the GGTT's size from PCI configuration | the GGC/BDSM descriptions |
| `Drivers.IntelGgtt` | the global GTT: entries, binding, invalidation | `gt/intel_ggtt.c`, `gt/gen8_ppgtt.c` (entry format) |
| `Drivers.IntelPch` | which south bridge (Tiger Point, Alder Point) | `display/intel_pch.c` |
| `Drivers.IntelVbt` | the video BIOS table (read from the OpRegion by `Io.GraphicsOpRegion`): ports, panel, eDP power sequencing | `display/intel_bios.c`, `intel_vbt_defs.h` |
| `Drivers.IntelPowerWells` | the display's power wells | `display/intel_display_power_well.c` |
| `Drivers.IntelInterrupts` | the master interrupt, display and engine interrupts | `i915_irq.c`, `display/intel_display_irq.c`, `gt/intel_gt_irq.c` |
| `Drivers.IntelDisplayReadout` | the firmware's pipes, transcoders, ports and planes read back | `display/intel_display.c` (state readout), `intel_ddi.c` |
| `Drivers.IntelPlanes` | the first universal plane and the cursor, vblank evasion, latching | `display/skl_universal_plane.c`, `intel_cursor.c` |
| `Drivers.IntelKms` | the framework's KMS operations | `display/intel_atomic*.c`, `intel_display.c` |
| `Drivers.IntelBuffers`, `Drivers.IntelCacheFlush` | buffer objects in the GGTT; CLFLUSH of what the display shows | `gem/i915_gem_*.c` |
| `Drivers.IntelGttEntries`, `Drivers.IntelModeTimings`, `Drivers.IntelGtTopology` | pure encodings: GTT entries, timings as modes, the GT's topology and timestamp frequency (host-tested) | `gt/gen8_ppgtt.c`, `display/intel_display.c`, `gt/intel_sseu.c` |
| `Drivers.IntelGtIdentity` | the GT's fuses read and logged | `gt/intel_engine_cs.c`, `gt/intel_sseu.c` |
| `Drivers.IntelIoctls`, `Drivers.IntelGemIoctls`, `Drivers.IntelContextIoctls`, `Drivers.IntelQueryIoctls` | the i915 ioctls | `gem/i915_gem_*.c`, `i915_getparam.c`, `i915_query.c` |
| `Drivers.IntelDiagnostics` | identity, VBT and register dumps in the log | - |
| `Drivers.IntelEngineRegisters`, `Drivers.IntelRingCommands`, `Drivers.IntelContextImage`, `Drivers.IntelWorkaroundCommands` | pure: engine registers, the commands of a job, the logical ring context's layout and descriptor, the context workarounds (host-tested) | `gt/intel_engine_regs.h`, `gen8_engine_cs.c`, `intel_lrc.c`, `intel_workarounds.c` |
| `Drivers.IntelGgttObjects`, `Drivers.IntelPpgtt`, `Drivers.IntelVmBindings` | the hardware's memory in the GGTT; 48-bit PPGTTs; i915 address spaces and their softpinned bindings | `gt/gen8_ppgtt.c` |
| `Drivers.IntelEngines`, `Drivers.IntelEngineTypes`, `Drivers.IntelHardwareContexts` | execlists: starting engines, submitting, retiring; hardware contexts | `gt/intel_execlists_submission.c`, `intel_lrc.c` |
| `Drivers.IntelEngineReset`, `Drivers.IntelSubmission`, `Drivers.IntelGtStart`, `Drivers.IntelWorkarounds` | engine reset, the scheduler's operations, the GT's start and self tests, workarounds, whitelist, MOCS | `gt/intel_reset.c`, `intel_workarounds.c`, `intel_mocs.c` |
| `Drivers.IntelExecbuffer` | `EXECBUFFER2` | `gem/i915_gem_execbuffer.c` |
| `Drivers.IntelDmcFirmware`, `Drivers.IntelDmc` | the DMC firmware parsed (host-tested) and loaded | `display/intel_dmc.c` |
| `Drivers.IntelSelfTests` | the boot self tests: store-dword, blit, render batch; GT faults | `gt/intel_migrate.c`, `gen8_engine_cs.c`, `intel_gt.c` |
| `Drivers.IntelExeclists`, `Drivers.IntelExeclistPorts`, `Drivers.IntelExeclistPlanner`, `Drivers.IntelContextStatus`, `Drivers.IntelGtWorker` | two-port execlists, preemption, timeslices, the CSB (planner and CSB host-tested), the GT worker | `gt/intel_execlists_submission.c` |
| `Drivers.IntelDefaultImage` | the recorded default context image | `gt/intel_gt.c`, `intel_lrc.c` |
| `Drivers.IntelGtPower`, `Drivers.IntelRpsPolicy`, `Drivers.IntelForcewakeRanges` | park/unpark, RC6, host RPS and its policy, the Gen12 forcewake ranges (pure parts host-tested) | `gt/intel_rc6.c`, `intel_rps.c`, `intel_uncore.c` |
| `Drivers.IntelBindingRanges` | address-space binding ranges (host-tested) | - |
| `Drivers.IntelDisplayClocks`, `Drivers.IntelWatermarks`, `Drivers.IntelDpTraining` | combo PLL, CDCLK, M/N, watermarks, DP link training (host-tested) | `display/intel_dpll_mgr.c`, `intel_cdclk.c`, `skl_watermark.c`, `intel_dp_link_training.c` |
| `Drivers.IntelAux`, `Drivers.IntelGmbus`, `Drivers.IntelModeset` | AUX and GMBUS, the modeset probe and mode changes (`intel.modeset=on`) | `display/intel_dp_aux.c`, `intel_gmbus.c` |
| `Drivers.IntelSuspend` | suspend to RAM | `i915_driver.c`, `gt/intel_ggtt.c` |

### Bring-up order

Every step logs (`[intel] ...`), every hardware wait has a timeout, and
any surprise stops the driver with the firmware's framebuffer left as it
was, so the machine always boots to a picture:

1. **Probe**: an Intel display controller (00:02.0) whose ID is in the
   table; `GraphicsDriverMayStart('intel', ...)`; `intel.display=off`,
   `intel.gt=off` and `intel.dmc=off` narrow what it does. BAR 0
   (GTTMMADR, 16 MiB: registers in the low half, the GGTT's entries from
   8 MiB) is mapped uncached; BAR 2 (GMADR, the aperture) is not used.
2. **Identity**: platform, stepping (the revision), display version,
   the south bridge (the ISA bridge at 00:1F.0: Alder Point, Tiger
   Point), the stolen memory (BDSM at configuration offset C0h, its size
   from GGC at 50h: GMS in 32 MiB units, 4 MiB units from F0h; the GGTT's
   from GGMS) and the fuses (the display's `SKL_FUSE_STATUS`).
3. **The video BIOS tables**: the OpRegion (ASLS, read by
   `Io.GraphicsOpRegion`) and its VBT: the child devices (which DDI port
   is eDP, HDMI, DP or Type-C, their AUX channel and DDC pin), the panel
   type, its eDP power sequencing and backlight, the panel's timings.
4. **Display power**: the power wells the firmware turned on are
   requested by the driver too (the driver's request bits are set for
   every well the firmware's request bits name), so they stay on; DC
   states stay off. The DMC firmware (`i915/adlp_dmc.bin`, else
   `adlp_dmc_ver2_16.bin`; `tgl_dmc_ver2_12.bin`) is parsed, checked and
   loaded into the main and pipe microcontrollers, after the boot log
   is flushed; it is only needed for the DC power states, which come
   later, so a missing or refused file changes nothing else.
5. **Interrupts**: MSI (`ConnectPciMessageInterrupt`); the handler
   disables the master interrupt, takes the display pipes' and the
   engines' identity bits, acknowledges them and queues a deferred call
   that runs the vblank handling and the engine completions.
6. **Display takeover** (Linux's "fastboot"): every enabled transcoder
   is read back (timings, the DDI port and mode, the bits per colour,
   the sync polarities, the link M/N), its pipe's first plane (format,
   tiling, stride, the GGTT address it scans) and the GGTT entries
   behind it. The pixel clock is measured from the pipe's frame counter
   against the kernel's clock when the EDID or VBT cannot name it.
   Each enabled pipe becomes a CRTC with a primary plane (and a cursor
   plane), its port a connector (eDP-1, DP-n, HDMI-A-n from the VBT's
   child devices; the eDP panel's EDID through the firmware's boot
   information or AUX), with the read-back mode as its current and
   preferred mode. The GGTT range the firmware's framebuffer occupies
   is kept out of the allocator until the plane stops showing it.
7. **Registration**: the graphics device (`i915`, so libdrm and Mesa
   know it), then the display emulation, whose first commit moves the
   plane from the firmware's framebuffer to the emulation's (the
   console's) without a modeset; the firmware display is then not
   registered (`Drivers.Displays` asks the Intel driver first, as it
   asks Bochs).
8. **GT**, after the display, in a thread of its own so a hang there
   never holds up the boot: forcewake, the GT's workarounds and MOCS,
   the engines' rings, a context switch to prove the render engine runs
   (a store of a value through the GGTT, read back), then the render
   node.

### Display

- **Takeover first, modesetting second.** The first version keeps the
  firmware's mode, link and clocks and owns the planes: page flips on
  the primary plane (the surface address written, latched at the next
  vblank: the vblank interrupt is the KMS core's vblank, and a commit
  counts as shown only once `PLANE_SURFLIVE` says so, the framework's
  `CommitLatched` operation), the cursor plane (64x64 ARGB, its own DDB
  share and watermarks), `ACTIVE=0` as the plane turned off. A commit
  that would need a different mode is refused (`EINVAL`, logged) unless
  `intel.modeset=on`.
- **Full modesetting** (`intel.modeset=on` until it is proven): the DDI
  enable and disable sequences (`intel_ddi.c`), the combo PHYs and the
  Type-C (Dekel) PHYs, the display PLLs (`intel_dpll_mgr.c`), the CDCLK,
  DisplayPort through AUX (`intel_dp_aux.c`: DPCD, EDID over I2C-over-AUX)
  with link training (`intel_dp_link_training.c`: clock recovery, then
  channel equalization, retried at lower rates and lane counts), eDP
  with panel power sequencing (`intel_pps.c`, the VBT's delays) and the
  backlight, HDMI through GMBUS (EDID over DDC) with TMDS clocks and
  the scrambling rules, the DDB and watermarks (`skl_watermark.c`) for
  every plane. PSR stays off.
- **Type-C ports and MST**: `Drivers.IntelTypecPorts` is `intel_tc.c`
  for display 11 to 13. It covers the FIA and TCSS live status, PHY
  ownership, the modes, connect with its fallback, the lane counts and
  the TC-cold domains. At bring-up, `Drivers.IntelTypecPortSetup` logs
  each VBT Type-C output as the firmware left it ("Type-C ports as the
  firmware left them").
  `Drivers.IntelDpMstStreams` holds the MST stream steps of
  `intel_dp_mst.c` around the payload table and ACT, and
  `Drivers.IntelDpMstConfig` the MST link configuration.
  `Drivers.IntelTypecLinks` has the Type-C encoder hooks, the Dekel
  PHY's DP mode and the TC HPD values. With `intel.modeset=on` on
  display 12/13, `Drivers.IntelTypecDisplay` runs the ports: TC HPD
  interrupts, a detection thread, a topology manager per port, MST
  connectors, the out-of-band hotplug, and suspend and resume. USB-C
  and MST monitors are detected and listed, but a dark port cannot be
  lit until the DDI enable below exists; the atomic check refuses it.
  See
  [usb-typec-displayport.md](usb-typec-displayport.md) and
  [displayport-mst.md](displayport-mst.md).
- **Scanout buffers** are bound into the GGTT at 256 KiB alignment
  (linear and X-tiled; ADL-P scans tiled buffers through a display page
  table, a later step, so it takes linear ones only for now). The
  display does not snoop the processor's caches: buffers drawn by the
  processor are flushed (`clflush`) for the damaged rows on `DIRTYFB`
  and for the whole buffer on a flip without damage.
- **Formats**: XRGB8888, ARGB8888, XBGR8888, ABGR8888 on the primary
  plane (more with overlays later), ARGB8888 on the cursor.

### GT: memory, engines, submission

- **GGTT**: the whole 4 GiB of entries (8 MiB at BAR 0 + 8 MiB), an
  allocator over it (`Graphics.RangeAllocator`) keeping out the
  firmware's framebuffer, the GuC's top (above FEE00000h, unused while
  the GuC is not) and a scratch page every unused entry points at.
  Entries are the page's address with the present bit; after writing
  them the GTT is flushed (`GFX_FLSH_CNTL`).
- **PPGTT**: a 48-bit address space per context (four levels of 512
  entries, `gen8_ppgtt.c`'s format: present, writable, the PAT index
  bits), each level a page of the driver's; unmapped ranges point at a
  scratch page table, so stray accesses read zeros instead of faulting.
  i915's softpin is the binding: execbuffer's objects carry their GPU
  addresses (`EXEC_OBJECT_PINNED`), which the driver maps into the
  context's address space.
- **Submission: execlists first.** Linux defaults to the GuC on
  Alder Lake and to execlists on Tiger Lake; both work on both. Execlists
  (`gt/intel_execlists_submission.c`, `intel_lrc.c`) need no firmware and
  no message protocol with a microcontroller: the driver writes a
  context descriptor to the engine's submit queue and reads the context
  status buffer when the engine switches. The GuC (and the HuC, for
  media) are loaded later when power management (SLPC) or media needs
  them; the firmware files are installed already.
- **Engines**: render (RCS0) first, then the copy engine (BCS0), video
  (VCS0, VCS2) and video enhancement (VECS0). Each has a ring per
  context (in its logical ring context image), a hardware status page,
  and the framework's scheduler (`RunJob` writes the batch start and a
  breadcrumb, the breadcrumb's user interrupt signals the hardware
  fence).
- **Hangs**: the scheduler's timeout (10 s) and a heartbeat; an engine
  reset (`GEN11_GRDOM_RENDER` ...) first, a full GT reset if that fails;
  the guilty context's fence fails with `ECANCELED`.

### The i915 interface served

What Mesa's iris and ANV ask of an i915 node (Linux's `i915_drm.h`,
declared in `shared/Abi.GraphicsIntel.inc`):

| Ioctl | Served as |
|---|---|
| `GETPARAM` | chipset ID, revision, `HAS_EXEC_SOFTPIN`, `HAS_EXEC_FENCE_ARRAY`, `HAS_EXEC_TIMELINE_FENCES`, `HAS_CONTEXT_ISOLATION`, `MMAP_GTT_VERSION`, `MMAP_VERSION`, `CS_TIMESTAMP_FREQUENCY`, `HAS_SCHEDULER`, `SUBSLICE_TOTAL`, `EU_TOTAL`, `HAS_USERPTR_PROBE` 0 ...; what does not depend on the hardware is `Drivers.IntelFixedParameters` (host-tested: MMAP_GTT_VERSION 5, the old UMS parameters ENODEV, HUC_STATUS EOPNOTSUPP before Gen12, PXP ENODEV) |
| `QUERY` | `TOPOLOGY_INFO`, `ENGINE_INFO`, `MEMORY_REGIONS`, `HWCONFIG_BLOB` (empty: no GuC) |
| `GEM_CREATE`, `GEM_CREATE_EXT` | a buffer object in system memory (the `MEMORY_REGIONS` extension naming system memory only) |
| `GEM_MMAP_OFFSET` | the fake offset; WB on these LLC chips, WC asked for is given as WB with flushing at scanout |
| `GEM_SET_DOMAIN`, `GEM_SET_CACHING`, `GEM_GET_CACHING`, `GEM_WAIT`, `GEM_BUSY`, `GEM_MADVISE`, `GEM_SET_TILING`/`GET_TILING` | bookkeeping over the framework's buffers and fences |
| `GEM_CONTEXT_CREATE_EXT`, `DESTROY`, `GETPARAM`, `SETPARAM` | a context with its own PPGTT (`VM`), engines map, priority (above 0 for the administrator), `RECOVERABLE`, `BANNABLE`, `PERSISTENCE`; `SSEU` ENODEV (Gen11 only), `RINGSIZE` and `BAN_PERIOD` EINVAL, as Linux 7.3.7 |
| `GEM_VM_CREATE`, `GEM_VM_DESTROY` | address spaces shared between contexts |
| `GEM_EXECBUFFER2(_WR)` | a job on the engine's scheduler: softpinned objects, `I915_EXEC_FENCE_ARRAY`/timeline fences from sync objects, `FENCE_IN`/`OUT` sync files, `BATCH_FIRST`, `NO_RELOC`; the request, object and batch checks are `Drivers.IntelExecChecks` (host-tested) |
| `REG_READ` | the render engine's timestamp |
| `GET_RESET_STATS` | the context's guilty count |

### Tests

- Host (`make intel-gpu-test`): the GGTT and PPGTT entry encoding, the
  stolen-memory decoding, the VBT parser against a made-up VBT with
  every block it reads (and a real VBT a hardware report saved, when
  one is in `tools/IntelGpuTest/data`), the DMC firmware parser against
  linux-firmware's `adlp_dmc.bin` when the download is there, the mode
  read back from transcoder timings, the DisplayPort link training
  state machine against scripted sinks, the Type-C ports
  (`TypecPortTests`: `intel_tc.c` against a model FIA and TCSS), the
  Type-C hooks and HPD (`TypecLinkTests`), the MST stream steps
  (`MstStreamTests`) and the MST link configuration
  (`MstConfigTests`); 1490 checks.
- QEMU cannot emulate this GPU: `scripts/test-virtio-gpu.py` and the
  other display tests show that nothing else changed.
- On the laptop: the checklist "Intel graphics on real hardware" in
  "Trying drivers on a real PC" of Architecture.md (the USB image's menu
  choice, the log lines to expect, `intel.dump=on` for a register dump
  in the boot log, what to send back).

### Status of the Intel driver

Written, built, host-tested where pure, not yet run on the hardware:

- Display: steps 1-7 of the bring-up, the takeover with flips, vblank
  interrupts, `CommitLatched`, the cursor plane where the firmware left
  it a DDB share, the display emulation as the console, CLFLUSH of shown
  buffers. The main DMC behind `intel.dmc=on`.
- GT bring-up checked against i915: forcewake per domain (render, GT,
  each media box), the Gen12 workarounds (GT, render engine, context,
  among them SAMPLER_MODE's indirect state override Mesa needs, GARBCNTL,
  RING_CMD_CCTL and Wa_14011060649), the private PAT
  (`tgl_setup_private_ppat`), the register whitelist, the MOCS tables,
  RPCS in render contexts, GT page faults logged with their address.
- Boot self tests (`Drivers.IntelSelfTests`): store-dword on every engine
  (gating), a blit on bcs0 (XY_COLOR_BLT and XY_SRC_COPY_BLT in the
  kernel's PPGTT), a render batch on rcs0 (PIPE_CONTROL post-sync write
  and MI_STORE_DATA_IMM from a batch in the PPGTT); `intel.selftest=off`.
- A recorded default context image per engine (`Drivers.IntelDefaultImage`,
  `__engines_record_defaults`): the kernel context's first request runs
  with restore inhibited and the context workarounds (one LRI between two
  EMIT_BARRIERs, `intel_engine_emit_ctx_wa`: the flush PIPE_CONTROL with
  HDC and L3 flushes, then the invalidation with the AUX table's; an
  EMIT_INVALIDATE on rcs0 also starts with that flush, without L3, since
  the AUX table invalidation needs it), the saved image is
  checked and kept, new contexts copy it (`intel.defaultimage=off`
  falls back to restore inhibit).
- Execlists (`Drivers.IntelExeclists`, `Drivers.IntelExeclistPorts`, `Drivers.IntelExeclistPlanner`,
  `Drivers.IntelContextStatus`): per-context timelines and breadcrumbs,
  two ports, Gen12 CSB decoding, lite restores, priority preemption with
  i915's preempt busy-wait, 1 ms timeslices among equal priorities, a
  640 ms preemption timeout and the 10 s job timeout resetting the engine
  and blaming the context the CSB says was running (only its requests
  are canceled), a GT worker thread for passive-level work. Options
  `intel.execlists=single`, `intel.preempt=off`, `intel.timeslice=off`.
- The video engines vcs0, vcs1 (VCS2 in hardware) and vecs0 started with
  the GT's second interrupt dword, offered through ENGINE_INFO and the
  BSD/VEBOX selectors (`intel.video=off`).
- Implicit synchronization with readers (`Graphics.BufferFences`), weak
  address-space bindings unbound when a buffer goes, userptr not offered
  (HAS_USERPTR_PROBE 0: the memory manager has no long-term pin of user
  pages that survives copy-on-write and mapped-file eviction).
- Power (`Drivers.IntelGtPower`): the GT awake while busy and parked
  after 100 ms idle (forcewake let go, RC6 entered), RC6 as
  `gen11_rc6_enable` without the GuC, host-driven RPS with i915's policy
  (`Drivers.IntelRpsPolicy`), the system power profile setting the soft
  limits (Power saver caps the GT at RP1), frequencies and RC6 residency
  in the boot log and through GETPARAM (`DRM_FPOS_I915_PARAM_*`,
  Abi.GraphicsSystem). GuC and HuC are not loaded: host submission and
  host RPS, as i915 without the GuC; no media path needs the HuC yet.
  Options `intel.rc6=off`, `intel.rps=off`, `intel.forcewake=hold`.
- Modesetting groundwork behind `intel.modeset=on` (off by default):
  host-tested combo PHY DPLL settings for DP and HDMI with their read
  back, ADL-P's CDCLK, M/N, plane watermarks and DDB split, DP link
  training against scripted sinks; on the hardware AUX (DPCD, EDID),
  GMBUS EDID, a boot probe of every output, and mode changes on a lit
  DP/eDP pipe within the trained link and CDCLK. Not written yet (needs
  register dumps from the laptop): PLL/PHY programming and link training
  at a new rate, the combo PHY calibration, Type-C (Dekel) PHYs and FIA,
  CDCLK changes (pcode), HDMI modes, enabling dark ports, HPD-driven
  hotplug of new monitors on the combo PHY ports (Type-C ports have
  it), PSR.
- Suspend to RAM (`Drivers.IntelSuspend`): the GT restarted fully, the
  GGTT rewritten; the display replayed from saved registers with eDP fast
  link training (a best effort until full modesetting).
- The render node's ioctls, with `EXECBUFFER2` running softpinned jobs in
  per-context or shared PPGTTs, sync objects (binary and timeline) and
  sync files.
- `make intel-gpu-test`: 365 checks (encodings against i915's, context
  layout, CSB sequences, the planner, forcewake ranges, RPS policy, PLLs,
  CDCLK, M/N, watermarks, link training, bindings, the DMC files);
  `c-abi-layout-test` lays `i915_drm.h` and the system's parameters out.

Next: hardware results from the laptop (`intel-gpu-check`'s report and
the boot log); then full modesetting at new rates and on Type-C ports,
the zero-copy present path, the GuC's SLPC if host RPS proves weak.

**Mesa on the Intel driver.** The Mesa port builds iris and ANV beside
llvmpipe, softpipe and lavapipe, on the DRM path (`system_has_kms_drm`,
libdrm's device discovery through `DRM_IOCTL_FPOS_GET_NODE`). Mesa 26.3
compiles iris's and ANV's internal OpenCL C kernels at build time with
`mesa_clc` and `vtn_bindgen2`, build-machine programs: the port's
`pre_configure` builds SPIRV-LLVM-Translator and a tools-only native Mesa
against the build machine's LLVM and Clang (`files/build-host-tools.sh`)
and the cross build finds them through a meson native file
(`-Dmesa-clc=system`; `-Dintel-rt=disabled`). Patches beyond the
software build's: futexes on the kernel's address waits, the DRM format
modifier field, ANV's `VK_FPOS_window_surface`, the hardware paths of
EGL and the WSI below.

**Presenting GPU frames.** EGL's `freepascalos` platform takes the first
render node whose driver is iris and whose screen draws
(`LIBGL_ALWAYS_SOFTWARE=1` keeps software). The draw check
(`fpos_screen_draws`) runs once per display at `eglInitialize`: a 64x64
image made as a window's back buffer is filled with 123456h through a
map and read back (the CPU's path alone: maps, staging copies, caches),
cleared on the GPU to 3399CCh (`clear_texture`, BLORP's 3D pipeline on
iris), the context flushed and its fence waited for (2 s at most), and
five pixels read back through the map `eglSwapBuffers` uses. When that
image fails, a linear one is checked the same way and both results go
into the warning, so one boot's log says which part loses the pixels:
the maps (writes lost before any draw), a hang (the fence), tiling (the
linear image draws, the tiled one not) or the GPU's drawing itself
(neither draws). A GPU that draws keeps iris; only one whose screen does
not start or does not draw falls back, since its windows would otherwise
stay blank. A screen that fails is torn down and the next node, then llvmpipe, is
tried, with one warning naming what was read (`freepascalos: the iris
driver on /dev/dri/renderD128 does not draw: a clear to 0x3399CC read
back 0x123456 at (0, 0), the image's earlier contents: nothing was
drawn; a linear image: ...; falling back to software`); `FPOS_EGL_SKIP_DRAW_CHECK=1` takes the
screen anyway, to work on the driver. So every EGL program (RetroArch,
GLFW and SDL programs, the GL demos, LWJGL) falls back cleanly on a GPU
whose engines the kernel starts while Mesa's draws do not land: an Acer
with Apollo Lake (Gen9 LP, HD 505) passed every GT self test at boot
(store-dword, blit, render batch), iris made its screen, and every
OpenGL window, RetroArch's among them, stayed blank.
`FPOS_EGL_TEST_GPU_DROPS_DRAWS=1` tries, before the render nodes, a test
GPU that starts and draws nothing (llvmpipe's screen with the clear left
out) and refuses it the same way; `make retroarch-test` runs it. ANV
(Vulkan) has no such check yet. The driver renders into images of its own (the image loader),
and at `eglSwapBuffers` the back image is mapped for reading and copied
into the window's shared surface, which the display server is told is
damaged; resized windows get new images at the next frame; pbuffers get
a front image. ANV's swapchain images are linear and host visible (the
WSI's CPU image path), and presenting waits for the present submission's
fence before copying them into the window. Without an i915 node (QEMU,
virtio-gpu) both fall back to llvmpipe and lavapipe; `vkcube` loads ANV
only on an i915 render node. Not done yet: the zero-copy path (the
display server taking PRIME buffers with fences from clients and
scanning them out or compositing them on the GPU); the copy path costs
a read-back of each frame.
