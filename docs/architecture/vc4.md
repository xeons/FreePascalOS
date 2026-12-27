# The Raspberry Pi 5's display (vc4)

<!-- summary: the vc4 KMS driver on the BCM2712: the units, the HVS display lists and allocators, the HDMI encoder and CRTC order, brcmstb-i2c DDC and SCDC, the bind order, atomic commits, vblank and hotplug, the firmware hand-over and the HVS IOMMU, HDMI audio's link hook, the tests, what the driver logs on a Pi 5 and what is left -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md). The graphics framework the
driver plugs into is [docs/Graphics.md](../Graphics.md); the board, its
boot and `config.txt` are in [aarch64.md](aarch64.md); HDMI audio is in
[sound.md](sound.md), "HDMI audio (Raspberry Pi 5)".

Translated from Linux 7.3.7's `drivers/gpu/drm/vc4/` (`vc4_drv.c`,
`vc4_kms.c`, `vc4_crtc.c`, `vc4_hvs.c`, `vc4_plane.c`, `vc4_hdmi.c`,
`vc4_hdmi_phy.c`) and `drivers/i2c/busses/i2c-brcmstb.c`, the BCM2712
(gen 6) paths only. V3D (the 3D engine) is a driver of its own, not yet
built. Untested on the board so far.

## The units

| Unit | What it is |
|---|---|
| `Drivers.Vc4Registers` | the BCM2712 HVS, pixel valve, HDMI and PHY registers, C and D steppings, and ten of Linux's functions behind a register callback (`vc6_hvs_hw_init`, the filter kernel upload, the pixel valve, the HDMI PHY, the scheduler, the timings) |
| `Drivers.Vc4Tables.inc` | the tables generated from Linux's code (`hvs_formats`, the PHY's tables, the filter kernel) |
| `Drivers.Vc4Planes` | `drm_mm`'s best fit, `vc6_plane_mode_set`'s display lists (clipping and scaling as `drm_atomic_helper_check_plane_state`, unity and PPF/TPZ scaling, reflections, the LBM and UPM), `vc4_hvs_atomic_check` and `vc4_hvs_atomic_flush` |
| `Drivers.Vc4Program` | the HDMI encoder hooks (`vc5_hdmi_reset`, runtime resume and suspend, `pre_crtc_configure`, `pre_crtc_enable`, `post_crtc_enable`, `post_crtc_disable`, `post_crtc_powerdown`, the infoframes) and `vc4_crtc_atomic_enable` / `vc4_crtc_disable`'s order |
| `Drivers.BrcmstbI2c` | `brcmstb_i2c_xfer` in polling mode, `drm_do_probe_ddc_edid`, the SCDC helpers |
| `Drivers.Vc4Kms` | the driver: bind, KMS objects, atomic check and commit, buffers, vblank, hotplug, start and stop |
| `Graphics.DisplayLinks` | the display driver's mode sets told to an audio driver on the same port |

## Binding

The module `vc4` (`rule dt dt:brcm,bcm2712-vc6`, arm64) binds the tree's
`gpu` node. It starts as Intel's driver does (docs/Graphics.md, "How
drivers plug in"): at the console step, or later when the firmware's
display is still untaken, and not when `gpu.disable=vc4` (or `all`)
names it. It needs the VideoCore mailbox (the clocks are the
firmware's). The order is `vc4_drm_bind`'s:

1. *the firmware's display held* for the driver whatever its address
   (`aperture_remove_all_conflicting_devices`: the firmware's
   framebuffer is RAM it set aside, not in the device, so
   `RemoveAnyFirmwareDisplay`); given back if the driver fails;
2. `RPI_FIRMWARE_NOTIFY_DISPLAY_DONE`;
3. *the HVS* (`brcm,bcm2712-hvs`): the D stepping from the gpu's
   `brcm,bcm2712d0-vc6` or from `SCALER6_VERSION` (0x54: D0, as
   `vc4_hvs_bind` upgrades it); the list memory `SCALER6_CXM_SIZE`
   words at +0x4000 (no more than is mapped);
4. *each port*: `brcm,bcm2712-hdmi0`/`-hdmi1` and
   `brcm,bcm2712-pixelvalve0`/`-pixelvalve1`; the HDMI blocks by
   `reg-names` (`hdmi`, `hd`, `cec`, `csc`, `dvp`, `phy`, `packet`,
   `rm`); the clocks `hdmi` (firmware 13) and `bvb` (14); the DVP behind
   `resets` (its audio gate the `audio` clock's cell); the `ddc` bus
   (`brcm,brcmstb-i2c`, its `clock-frequency`, 97500 Hz by default); a
   port whose nodes are missing or disabled is left out;
5. *the firmware's lists and the HVS's IOMMU* logged (below);
6. *the HVS clocks*: `core` (4) and `disp` (16) prepared; the core's
   maximum rate decides HDMI 2.0 rates (550 MHz) and 4096-wide modes
   (600 MHz) as `vc4_hvs_bind` does;
7. `vc4_crtc_disable_at_boot`: a pixel valve the firmware left running
   (`PV_CONTROL` EN, `PV_V_CONTROL` VIDEN, clock select 0: HDMI) is
   stopped as `vc4_crtc_disable` does it, its HDMI resumed first; the
   ports start as scrambling (`vc4_hdmi_bind`: above HDMI 1.4's 340 MHz),
   so the first power-down tells the sink to stop;
8. `vc6_hvs_hw_init` and the filter kernel;
9. *the KMS objects*: CRTC 0 is pixel valve 0, HDMI0 and HVS channel 0;
   CRTC 1 is pixel valve 1, HDMI1 and channel 1; each has a primary and a
   cursor plane, and 16 overlays may go on either
   (`vc4_plane_create_additional_planes`: zpos primary 0, overlays 1 to
   16, cursor 17); the formats are the RGB ones of `hvs_formats`; an
   HDMI-A connector on a TMDS encoder per port; limits 8192 x 8192, a
   64 x 64 cursor, preferred depth 24, async page flips;
10. *the sinks*: hot plug, the EDID over DDC, CTA's VICs, then the
    device is registered and the display emulation started (the console
    moves onto it);
11. *the pixel valves' interrupts* and the hotplug thread.

## Commits

`AtomicCheck` and `AtomicCommit` follow `vc4_atomic_commit_tail` for gen
6: each plane's state is duplicated (the LBM dropped, the UPM shared, as
`vc4_plane_duplicate_state`), `vc4_plane_atomic_check` writes its list
words, and each touched CRTC gets a list of 1 + its planes' words from
`drm_mm` (planes in zpos order, ties by their default zpos). A mode is
refused for double scan, above 600 MHz, above 340 MHz without HDMI 2.0
rates, above the sink's maximum TMDS rate, or wider than 3840 without
4096-wide modes (`vc4_hdmi_encoder_clock_valid` and `mode_valid`).

The commit: the CRTCs that go dark or change mode are disabled
(`vc4_crtc_disable`: the HDMI's post disable, the pixel valve, the
channel, the power-down, then the runtime suspend); HVS channel 1 is
pointed at HDMI1 (`vc6_hvs_pv_muxing_commit`); each touched CRTC's list
is written and, if the CRTC was and is active, installed
(`vc4_hvs_atomic_flush`); then the CRTCs that light are enabled
(`vc4_crtc_atomic_enable`: runtime resume, the HDMI's pre configure with
the clocks, scrambling and PHY, the pixel valve, the HVS channel, the
HDMI's post enable with the AVI, SPD and vendor infoframes). CRTCs and
planes the commit does not name keep their states and lists. After a
CRTC lights or goes dark, `Graphics.DisplayLinks` tells the port's
audio driver (hdmi-audio sets N, CTS and its audio InfoFrame again).

Buffers: the HVS reads one physically contiguous run, so the device sets
`TKmsDevice.ScanoutContiguous` and dumb buffers are made contiguous; they
are cleaned from the caches when made and the console's damage when
flushed, and programs map them write-combined.

Vblank: the pixel valve's front porch start interrupt (`PV_INTEN`),
acknowledged in the handler and passed on through a deferred call (no
logging, locks or heap there); a flip has landed when the channel's
active list pointer is the new list.

Hot plug: Linux polls HDMI hot plug every 10 s without its interrupt;
here a thread looks every second, reads the EDID again on a change and
re-publishes the connector. The same thread keeps scrambling: a sink
that lost it (`SCDC` status) is told again (`vc4_hdmi_scrambling_wq`).

## The firmware and the IOMMU

The firmware's display lists (channels 0 to 2: `LPTRS` and `DL`) are
logged. The Pi 5's tree gives the HVS `iommus = <&iommu4>`; mainline
Linux 7.3.7 has no BCM2712 IOMMU driver (the downstream
`bcm2712-iommu.c` has), so mainline's HVS reads whatever the firmware
left. The driver logs the IOMMU's `CTRL`, `PT_PA_BASE`, `BYPASS_START`,
`BYPASS_END` and `DEBUG_INFO`, and when the firmware left translation on
without bypass it turns bypass on, so the HVS reads the physical
addresses the lists hold.

## Tests

- `make vc4-test`: Linux's functions compiled on the host with a
  register recorder (the HVS and PHY programming, 18 planes on both
  steppings, four allocator runs, eight commit sequences, seven full
  modesets and the runtime resume, the clocks, SCDC and reset calls
  recorded): 4112 checks;
- `make brcmstb-i2c-test`: `i2c-brcmstb.c` and `drm_edid.c`'s DDC read
  with a model of the controller, an E-DDC EEPROM and an SCDC sink,
  sixteen scenarios replayed access by access: 3438 checks;
- QEMU's `raspi4b` (aarch64.md): the kernel boots and vc4 stays quiet
  (no BCM2712 nodes).

## What the driver logs on a Pi 5

With `dtoverlay=vc4-kms-v3d-pi5` and an HDMI monitor on HDMI0, in order
(`[vc4]` lines; a port's lines start `HDMIn:`):

1. `HVS at 0x...00, SCALER6_VERSION 0x.. (C|D stepping), list memory N
   words`: the HVS found. *not started: no enabled brcm,bcm2712-hvs
   node* means the overlay is not loaded;
2. per port, problems only: a missing node, a `reg-names` block that
   could not be mapped, no DDC bus, *its DVP reset line is held* (the
   firmware held the port: Linux leaves it so, the port stays dark);
3. `firmware's lists: ch0 LPTRS .. DL .. ...`: what the firmware showed;
4. `the HVS has no "iommus"` or `HVS IOMMU at ..: CTRL ..`; *TRANSLATING
   ... bypass turned on* means the firmware left the IOMMU on and the
   driver bypassed it (if the screen stays black after this line, the
   bypass is the suspect);
5. `core clock up to N MHz: HDMI 2.0 rates|no HDMI 2.0 rates, ...`;
6. `HDMIn: the firmware's output stopped (PV_CONTROL was ..)`: the
   firmware's console released;
7. per port: `no sink (HOTPLUG says none)` or `sink connected, N EDID
   block(s), HDMI|DVI[ with SCDC scrambling][, audio]; M modes, first
   WxH at K kHz`; `no EDID` (DDC failed) falls back to 1024x768;
8. `HDMIn: mode set WxH at K kHz, HDMI|DVI[, scrambled] (list at word
   N)`: the console's mode lit. *FAILED: ...* with the SCHEDULER_CONTROL,
   VID_CTL and PV_CONTROL values means a clock refused (the mailbox
   lines say which) or the scheduler did not follow;
9. `commit refused (plane N): <reason>`: a program's commit the
   hardware cannot do, with Linux's reason;
10. hdmi-audio: `the display's mode changed: N .., CTS ..`.

## What is left

- CEC; YUV formats and the T-format and SAND tilings; the
  writeback connector; the txp; DSI and DPI encoders; HDMI 2.0's
  YUV 4:2:0 output and 10/12-bit deep colour; the content type and
  broadcast RGB properties;
- the HDMI hot plug interrupt (polled instead) and the DDC interrupt
  mode (polled: same register sequence);
- suspend and resume of the display (the framework's commit shows
  everything again; the HDMI runtime power is per commit);
- V3D;
- checks on the board.
