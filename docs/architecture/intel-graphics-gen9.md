# The Intel driver on Gen9 LP

<!-- summary: Broxton/Apollo Lake and Gemini Lake: display takeover, DMC, audio, CDCLK; the GT still to do -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md). The driver itself, its
Gen12 parts and its bring-up order are in
[intel-graphics.md](intel-graphics.md); this file covers only what
differs on Gen9 LP.

## Gen9 LP (Broxton, Apollo Lake, Gemini Lake)

Two of the user's laptops have Gen9 LP graphics: an Asus E210MA
(Celeron N4020, Gemini Lake, UHD 600, 8086:3185) and an Acer with a
Pentium N4200 (Apollo Lake, a Broxton, HD 505, 8086:5A84). i915 drives
them as `bxt_info` and `glk_info` (`i915_pci.c`, `GEN9_LP_FEATURES`) and
`bxt_display` / `glk_display` (`display/intel_display_device.c`,
`GEN9_LP_DISPLAY`). The units follow Linux 7.3.7 and keep i915's MIT
notice, as the Gen12 units do.

### What Linux says (the check before)

- IDs (`include/drm/intel/pciids.h`): Broxton 0A84, 1A84, 1A85, 5A84
  (HD 505), 5A85 (HD 500); Gemini Lake 3184, 3185.
- Graphics version 9, display 9 on Broxton and 10 on Gemini Lake. No
  LLC (`has_llc` 0, `has_snoop` 1); engines rcs0, vcs0, bcs0, vecs0;
  48-bit full PPGTT; logical ring contexts (Gen8 execlists, ELSP); no GuC
  or HuC loaded by default.
- Display: three pipes, ports A to C, HSW pipe offsets plus the eDP
  transcoder (registers at 6F000h), DBUF 508 blocks (Broxton) or 1020
  (Gemini Lake), a DMC, IPC.
- Stolen memory: BDSM is the 32-bit word at PCI config 5Ch before Gen11
  (`INTEL_BSM`); GGC and the GGTT's Gen8 entries are as on Gen12.
- Interrupts are Gen8's: the master at 44200h (bit 31 enable, bits 0-6
  the GT: rcs0, bcs0, vcs0, vcs1, PM, GuC, vecs0; 16-18 the pipes, 20 the
  port, 22 misc, 23 PCH, 30 PCU), the GT in four banks at 44300h + 10h n
  (bank 0 rcs0 low / bcs0 high, 1 vcs0 / vcs1, 2 PM, 3 vecs0).
- Power wells: one pair, HSW_PWR_WELL_CTL1/2 (45400h/45404h); PW_2
  (index 15) holds audio; Gemini Lake has AUX A-C (8-10) and DDI IO
  wells. DC states allowed: DC5 and DC9 (`gen9_dc_mask`).
- TRANS_DDI_FUNC_CTL: the port in bits 30:28; the eDP transcoder's input
  pipe in 14:12 (0 A on, 4 A, 5 B, 6 C).
- Planes: the format in PLANE_CTL 27:24 (bit 23 is the pipe CSC on
  display 9); alpha in PLANE_CTL 5:4 before Gemini Lake, which has
  PLANE_COLOR_CTL.
- Watermarks: `skl_watermark.c`'s display 9/10 rules: method 1 + 1
  block on display 10, min(method 1, method 2) on display 9 when the
  latency is above a line time, WA #1126 (one more block on levels 1-7
  on display 9), lines ignored at level 0 on display 9, 31 lines at
  most, X-tiled +15 us (`skl_needs_memory_bw_wa`), no transition
  watermark on display 9 (WaDisableTWM), Gemini Lake's trans_min 14,
  amount 0. Latencies from pcode (GEN9_PCODE_READ_MEM_LATENCY).
- CDCLK (`intel_cdclk.c`): 19.2 MHz reference; Broxton 144, 288, 384,
  576 MHz at ratio 60 and 624 at 65; Gemini Lake 79.2, 158.4, 316.8 at
  ratio 33. CDCLK_CTL: CD2X divider 23:22, pipe 21:20 (3 none), SSA
  precharge bit 16 from 500 MHz, decimal 10:0. Voltage level
  DIV_ROUND_UP(cdclk, 25000), told to pcode with
  HSW_PCODE_DE_WRITE_FREQ_REQ (17h) after a 80000000h prepare.
- Audio needs CDCLK at least 2 x 96 MHz, and 316.8 (GLK) / 432 (BXT)
  MHz for DP at HBR2 on four lanes (WA #1145 / #1144).
- Hotplug: GEN8_DE_PORT_ISR bits 3 + port; PCH_PORT_HOTPLUG (C4030h)
  enables each port and inverts it where the VBT child says
  `hpd_invert` (`bxt_hpd_detection_setup`).
- DMC: `i915/glk_dmc_ver1_04.bin` (at most 4000h bytes),
  `i915/bxt_dmc_ver1_07.bin` (3000h); before display 12 the event
  handlers are not disabled; DC_STATE_DEBUG's two mask bits set after
  loading.

### The units

| Unit | What | Linux |
| --- | --- | --- |
| `Drivers.IntelPlatforms` | the IDs and facts (no LLC, pipes, ports, DMC file and size) | `i915_pci.c`, `intel_display_device.c` |
| `Drivers.IntelGen8Interrupts` | the Gen8 GT banks, the master's GT bits, hotplug detection | `i915_irq.c`, `gt/intel_gt_irq.c`, `intel_hotplug_irq.c` |
| `Drivers.IntelPcode` | the pcode mailbox, read and write | `intel_pcode.c` |
| `Drivers.IntelGen9Watermarks` | display 9/10 watermarks (pure, host-tested) | `skl_watermark.c` |
| `Drivers.IntelPipeUnscale` | showing a scaled firmware mode at the panel's mode | `skl_scaler.c`, `skl_watermark.c` |
| `Drivers.IntelGen9Clocks` | the CDCLK tables and arithmetic (pure, host-tested) | `intel_cdclk.c` |
| `Drivers.IntelGen9Cdclk` | raising CDCLK by the CD2X divider | `intel_cdclk.c` |
| `Drivers.IntelGen9Dpll` | the port PLLs' dividers and register values (pure, host-tested) | `intel_dpll_mgr.c`, `intel_dpll.c` |
| `Drivers.IntelBroxtonPhyTables` | the DDI PHYs' layout and register addresses, the swing tables (pure, host-tested) | `intel_dpio_phy.c`, `bxt_dpio_phy_regs.h`, `intel_ddi_buf_trans.c` |
| `Drivers.IntelBroxtonPhy` | PHY power-up, voltage swing, lane optimization, the port PLLs | `intel_dpio_phy.c`, `intel_dpll_mgr.c` |

Changed for Gen9: `Drivers.IntelGpu` (stolen base, options, the GT
skipped), `Drivers.IntelInterrupts` (Gen8 dispatch), `Drivers.IntelPowerWells`,
`Drivers.IntelDisplayReadout` (the eDP transcoder, Gen9's DDI port
field, the plane format), `Drivers.IntelPlanes`, `Drivers.IntelDiagnostics`,
`Drivers.IntelDmc`, `Drivers.IntelAudioPorts`, `Drivers.IntelVbt`
(`hpd_invert`).

### Display takeover

As on Gen12 the firmware's modes are kept and flipped: `intel.modeset=on`
is refused on Gen9 LP (the mode-set path is Gen12's PLLs and DDI
buffers). The readout finds the eDP transcoder by its input pipe, else
the pipe's own transcoder. The Asus firmware scales an 800x600 frame
buffer to the 1366x768 panel with a pipe scaler; `PrepareIntelPipeUnscale`
computes display 10 watermarks for the panel's width (pcode's
latencies, IPC as the firmware set it, the plane's existing DDB share)
and the first flip, inside the vblank evasion, writes PIPESRC,
PLANE_SIZE, detaches the scalers (two on pipes A and B, one on C) and
writes PLANE_WM 0-7 and the transition watermark. If the DDB share is too
small for level 0 the pipe is not taken over and the firmware's frame
buffer stays.

### Mode setting

Written and host-tested so far, not yet used by a mode change: the DDI
PHYs (Broxton: PHY0 with ports B and C on two channels, PHY1 with port A
and the calibration resistor; Gemini Lake: PHY0 B, PHY1 A, PHY2 C), their
power-up as `bxt_dpio_phy_init` (punit power bit, the reserved bit
polled, IREF offsets E4h, power gating, PHY1's GRC copied, the 20 us
reset delay on Gemini Lake, COMMON_RESET_DIS), the voltage swing
(margin, scale, de-emphasis per lane, the group registers around it) and
lane latency optimization; the port PLLs on the 100 MHz reference: DP
rates from `bxt_dp_clk_val`, HDMI by `chv_find_best_dpll` with
`intel_limits_bxt`, the coefficients by VCO range and the lane stagger
by port clock, enabled and read back as Linux does. The swing table is
HDMI's (entry from the VBT's `hdmi_level_shifter_value`, default 9), eDP's
low swing when the VBT's `edp_vswing_preemph` nibble for the panel is 0,
else DP's. On the takeover each lit port logs its PHY and PLL.

### DMC, audio, hotplug

`intel.dmc=on` loads the platform's file as on Gen12 (the payload is
checked against the platform's DMC size). Display audio starts on ports
the firmware lit with HDMI or DP: PW_2 is the audio well, the live state
is GEN8_DE_PORT_ISR's (after hotplug detection is turned on, inverted as
the VBT says: the Asus VBT inverts all three ports), the ELD comes from
the EDID over GMBUS or AUX. Before the codec is powered CDCLK is raised
to the audio minimum by the CD2X divider alone on the running pipe;
Gemini Lake's firmware CDCLK is often 79.2 or 158.4 MHz, Broxton's 144.
A change needing another VCO (every pipe off) is refused and logged.

### Log lines to expect

Asus E210MA (Gemini Lake, eDP 1366x768, firmware frame buffer 800x600):

    [intel] Gemini Lake (device 3185, revision ..), graphics 9, display 10, GT0, south bridge ...
    [intel] power wells (main): firmware 0x..., driver 0x..., now 0x...
    [intel] port A: PHY1 on, PLL at 270000 kHz   (the eDP link's rate, whatever the firmware trained)
    [intel] pipe A: the firmware scales 800x600 to 1366x768; the first commit shows the mode unscaled (watermark levels 0-N)
    [intel] the Gen9 GT is not driven yet: no render node
    [intel] 1 pipe(s) taken over, vblanks by MSI
    [intel] display audio: 1 port(s), pipe B HDMI on DDI 1 (ELD, N formats)   (with HDMI plugged at boot)

With `intel.dmc=on`: `i915/glk_dmc_ver1_04.bin: DMC 1.4, 2072 dwords;
loading` and `the main DMC is loaded (display C states stay off)`.
Acer (Apollo Lake, 1920x1080 frame buffer): `Broxton (Apollo Lake) (device
5A84, ...), graphics 9, display 9`, then the same without the unscale line when the firmware's mode is unscaled; the DMC line names
`i915/bxt_dmc_ver1_07.bin: DMC 1.7, 1967 dwords`. If the takeover goes
wrong, `intel.display=off` leaves the firmware's frame buffer as the
console (`intel.display=off: the display is left to the firmware`).

### Tests

`make intel-gpu-test` (`tools/IntelGpuTest/Gen9Tests.pas`): the IDs and
facts, CDCLK tables, readout and CDCLK_CTL values, display 9 and 10
watermarks (expected values worked out separately from Linux's rules),
a Gemini Lake VBT the test builds (BDB 212, 38-byte children, eDP on A,
HDMI on B, DisplayPort on C, `hpd_invert`, panel type 2, the eDP power
sequence, a 1 kHz backlight), the Asus E210MA's real VBT when
`INTEL_ASUS_VBT` names a hardware report's copy (it is skipped
otherwise: firmware is never kept in the tree), and linux-firmware's glk
and bxt DMC files when the download is there. QEMU cannot emulate an Intel GPU;
the QEMU graphics tests only show nothing else broke.

### Differences from Linux kept on purpose

- The DDB split the firmware made is kept; Linux reallocates it
  (`skl_allocate_plane_ddb`). IPC stays as the firmware set it; Linux
  turns it on for Broxton and Gemini Lake.
- CDCLK is raised for audio and not lowered when the codec lets power
  go (`glk_force_audio_cdclk(false)`).
- Modes other than the firmware's, hotplug-driven mode sets, and
  suspend/resume are not done on Gen9 LP (driver suspend is off there).
- The DSI transcoders (MIPI A/C) are not read: neither laptop has DSI.

### Status of Gen9 LP and what is left

Built, host-tested where pure, not yet run on the hardware: platform
recognition, stolen memory, Gen8 interrupts, power wells and DC states,
the takeover with flips (and the unscale), the DMC, display audio with
CDCLK, hotplug detection. Still to do, in order:

1. Mode setting, the rest: eDP panel power sequencing (`intel_pps.c`,
   Broxton's PPS registers and the VBT's delays), the BXT backlight
   (`BXT_BLC_PWM_*` at C8250h, the VBT's PWM frequency and its
   `pwm_delays`), CDCLK changes across VCOs (every pipe off), the DDI
   enable sequence using the PHY and PLL units (power domains for the
   port's DDI IO and AUX, DDI_BUF_CTL, TRANS_DDI_FUNC_CTL, DP link
   training with the BXT swing levels, HDMI), then HDMI/DP hotplug mode
   sets.
2. The GT: Gen9 forcewake (FORCEWAKE_RENDER_GEN9 A278h, MEDIA A270h,
   BLITTER A188h and the Gen9 ranges), Gen8 ELSP execlists and their
   CSB, the Gen9 context image layout and descriptor, the BXT/GLK
   workarounds, MOCS (`broxton_mocs_table`), the private PAT
   (`chv_setup_private_ppat`), RC6/RPS, sseu fuses, GDRST reset, the
   self tests.
3. The i915 interface for Mesa's iris/ANV on Gen9: the GT plus the
   non-LLC caching rules (SET_CACHING, WC mmaps, clflush).
