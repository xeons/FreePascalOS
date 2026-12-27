# The Intel driver on Gen9 LP

<!-- summary: Broxton/Apollo Lake and Gemini Lake: takeover, panel power and backlight, mode setting and hotplug, DMC, audio, CDCLK; the GT (execlists, workarounds, RC6/RPS) and the i915 uAPI for iris/ANV -->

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
- Hotplug: GEN8_DE_PORT_ISR/IMR/IIR/IER (44440h-4444Ch) bits 3 + port
  (master bit 20); PCH_PORT_HOTPLUG (C4030h) enables each port and
  inverts it where the VBT child says `hpd_invert`
  (`bxt_hpd_detection_setup`); its status fields (A bits 24-25, B 0-1,
  C 8-9; 2 = long pulse) are sticky until written back.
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
| `Drivers.IntelVbtPanel` | the VBT's eDP block (power sequence, bpp, fast link, low swing, `pwm_delays`) and backlight block | `intel_bios.c` |
| `Drivers.IntelPanelPowerTimings` | the panel power delays and register values (pure, host-tested) | `intel_pps.c` |
| `Drivers.IntelPanelPower` | the BXT panel power sequencer: VDD, power on/off, backlight enable | `intel_pps.c` |
| `Drivers.IntelGen9BacklightLevels` | the PWM period, minimum, level maths (pure, host-tested) | `intel_backlight.c` |
| `Drivers.IntelGen9Backlight` | the BXT PWM backlight as the system's | `intel_backlight.c` |
| `Drivers.IntelGen9Ddb` | DDB split and plane allocation, WM_LINETIME (pure, host-tested) | `skl_watermark.c` |
| `Drivers.IntelGen9DdiValues` | DDI register values, step order, DP link choice (pure, host-tested) | `intel_ddi.c`, `intel_display.c`, `intel_dp.c` |
| `Drivers.IntelGen9Ddi` | lighting and darkening a port and its pipe, link training's source side | `intel_ddi.c`, `intel_display.c` |
| `Drivers.IntelGen9Outputs` | outputs from the VBT, detection, modes | `intel_dp.c`, `intel_hdmi.c` |
| `Drivers.IntelGen9Hotplug`, `Drivers.IntelHotplugPulses` | the hotplug thread: pulses, DP short pulses, storms, the poll without an interrupt (pulses pure, host-tested) | `intel_hotplug.c`, `intel_hotplug_irq.c`, `intel_dp.c` |
| `Drivers.IntelGen9PipeBuffers` | the DDB shares and watermarks written, shrinking pipes first | `skl_watermark.c`, `skl_universal_plane.c` |
| `Drivers.IntelGen9Modeset` | the KMS commit on a pipe: CDCLK, link, enable/disable | `intel_display.c`, `intel_cdclk.c` |
| `Drivers.IntelGen9State` | the Gen9 display state the units share | |
| `Drivers.IntelGen9PowerMap` | the BXT/GLK power wells, their domains, get/put by reference, async puts, sanitize and verify (pure, host-tested) | `intel_display_power_map.c`, `intel_display_power.c` |
| `Drivers.IntelGen9DcStates` | DC_STATE_EN writes, DC5 and DC9, DBUF, the PCH reset handshake, display clock gating (pure, host-tested) | `intel_display_power_well.c`, `intel_display_power.c`, `intel_display_clock_gating.c` |
| `Drivers.IntelGen9DisplayCore` | the hsw, DC off and DPIO common well operations, display core init/uninit, suspend_late and resume_early (pure, host-tested) | `intel_display_power_well.c`, `intel_display_power.c` |
| `Drivers.IntelGen9Power` | the wells on the hardware: the lock, the users' domains, the 100 ms delayed puts' thread, the log | `intel_display_power.c` |
| `Drivers.IntelGen9Suspend` | the display's part of a suspend to RAM and resume | `i915_driver.c`, `intel_display_driver.c` |
| `Drivers.IntelGtResume` | the GT after a resume: full reset, init_hw, RPS, engines, RC6 | `gt/intel_gt_pm.c`, `gt/intel_reset.c` |

Changed for Gen9: `Drivers.IntelGpu` (stolen base, options, the GT
skipped), `Drivers.IntelInterrupts` (Gen8 dispatch), `Drivers.IntelPowerWells`,
`Drivers.IntelDisplayReadout` (the eDP transcoder, Gen9's DDI port
field, the plane format), `Drivers.IntelPlanes`, `Drivers.IntelDiagnostics`,
`Drivers.IntelDmc`, `Drivers.IntelAudioPorts`, `Drivers.IntelVbt`
(`hpd_invert`).

### Display takeover

With `intel.modeset=off` (the default) the firmware's modes are kept and
flipped, as on Gen12. The readout finds the eDP transcoder by its input
pipe, else the pipe's own transcoder. The Asus firmware scales an
800x600 frame buffer to the 1366x768 panel with a pipe scaler;
`PrepareIntelPipeUnscale` computes display 10 watermarks for the panel's
width (pcode's latencies, IPC as the firmware set it, the plane's
existing DDB share) and the first flip, inside the vblank evasion,
writes PIPESRC, PLANE_SIZE, detaches the scalers (two on pipes A and B,
one on C) and writes PLANE_WM 0-7 and the transition watermark. If the
DDB share is too small for level 0 the pipe is not taken over and the
firmware's frame buffer stays.

Before the takeover every lit pipe is sanitized as `intel_sanitize_crtc`
does (`Drivers.IntelGen9Sanitize`): the sprite planes the firmware left
on (Broxton two on pipes A and B and one on C, Gemini Lake three) are
turned off with their watermarks and DDB share cleared, a cursor it
left on is turned off, and `SKL_BOTTOM_COLOR` keeps only its gamma and
CSC enables (a black background).

### Panel power and backlight

Whatever drives the modes, an eDP child on port A gets its panel power
sequencer and backlight at bring-up (`StartGen9Panel`). The sequencer
(two on BXT/GLK, C7200h + 100h each, no PP_DIVISOR or port select) is the
VBT's backlight controller when the backlight is a PWM, else the one with
the panel on, then with VDD forced, then 0 (`pps_initial_setup`). The
delays are the larger of the registers' and the VBT's, or the eDP 1.3
limits when both are 0 (T1+T3 210, T8/T9 50, T10 500, T11+T12 510 ms);
PP_ON/PP_OFF get the power up/down delays with 1 for the backlight ones
(the driver waits those itself), BXT_POWER_CYCLE_DELAY the power cycle in
100 ms + 1. Power on, off, VDD and the backlight enable bit follow
`intel_pps.c` (PP_STATUS polled every 10 ms up to 5 s, the power cycle
and backlight delays from timestamps).

The backlight is the BXT PWM (`BXT_BLC_PWM_CTL/FREQ/DUTY` at C8250h,
controller 1 at C8350h through `UTIL_PIN_CTL`): the period is
BXT_BLC_PWM_FREQ's, else 19.2 MHz over the VBT's frequency (200 Hz when
0), the minimum the VBT's (at most 64/255) scaled to the period. It is
registered with `Io.Backlight` as `intel-bxt-pwm` at native priority,
ahead of ACPI's video output, so the brightness keys and settings reach
it; the system's level 0-1000 is a duty between the minimum and the
period; 0 (blanked) turns the PWM off as `bxt_disable_backlight` and the
next level on again as `bxt_enable_backlight`. `intel.backlight=off`
keeps ACPI's. A VBT whose backlight entry is not a PWM (type 2) leaves
the backlight to ACPI, as Linux leaves it unregistered.

### CDCLK

`Gen9PipeMinimumCdclk` is `intel_crtc_min_cdclk` for an unscaled pipe:
the pixel rate over 1 pixel a clock (Broxton) or 2 (Gemini Lake), with
audio at least 2 x 96 MHz and, for DP at HBR2 on four lanes, 432 MHz
(WA #1144, Broxton) or 316.8 MHz (WA #1145, Gemini Lake). The lowest
table entry at least that is chosen (`bxt_calc_cdclk`). `SetGen9Cdclk`
is `bxt_set_cdclk`: pcode's 80000000h request, the DE PLL off and on at
`DIV_ROUND_CLOSEST(vco, 19.2 MHz)` when the VCO changes, CDCLK_CTL (synced
to a pipe's vblank only for a divider change on a named pipe), pcode's
voltage level, read back. Gemini Lake has one VCO (633.6 MHz); on
Broxton only 624 MHz needs the other (1248 MHz), which a mode set does
only with every other pipe dark.

CDCLK is raised before a pipe lights (`intel_set_cdclk_pre_plane_update`)
and lowered after each CRTC commit (`LowerCdclk`,
`intel_set_cdclk_post_plane_update`): `PlanGen9CdclkLowering` takes the
lit pipes' highest need and audio's forced minimum (2 x 96 MHz on Gemini
Lake once the codec is set up, `glk_force_audio_cdclk`), or with no pipe
lit only the forced minimum (`bxt_modeset_calc_cdclk`'s `actual` for no
active pipes). With one pipe lit it goes down only by the CD2X divider on
the same VCO, synced to that pipe's vblank (`intel_cdclk_can_cd2x_update`);
a VCO change with a pipe lit, or any change with two lit, is left (Linux
re-sets the pipes). The log says `intel: CDCLK lowered to 79200 kHz`
(or `CDCLK not lowered: <why>`).

### Watermarks and the DDB

`Drivers.IntelGen9Ddb` is `skl_crtc_allocate_ddb` and
`skl_crtc_allocate_plane_ddb` for a pipe with a primary plane and a
cursor: the DBUF (508 blocks Broxton, 1020 Gemini Lake, one slice) is
split among the active pipes by width; the cursor takes the end of its
pipe's share (32 blocks alone, 8 with other pipes, or what a 256-wide
ARGB cursor needs at the highest level that fits); the primary takes
its blocks at the highest level whose planes all fit plus the rest
(it is the only plane with a data rate); levels above are turned off
when they do not fit and get the level below's blocks and lines
(`skl_need_wm_copy_wa`), the transition watermark dropped likewise.
`WM_LINETIME` is the line time in 1/8 us, halved with IPC (WA #1135).
Before the share, `skl_wm_check_vblank` (`Drivers.IntelGen9Prefill`):
the frame start delay, 20 us of translation walks, a scaler's 4 lines
and the deepest level 0 watermark's lines (none on Broxton), slowed by
the pixel rate to the least CDCLK's ratio, plus a level's latency must
fit the vertical blank; the levels that do not are turned off (their
blocks kept, as Linux) and a pipe whose level 0 does not is refused.

### Mode setting

`intel.modeset=on` turns on the Gen9 LP path (`StartGen9Modeset`): power
well 2 and Gemini Lake's AUX and DDI IO wells requested, the PHYs of the
VBT's ports initialized if dark, pcode's latencies read, the firmware's
lit outputs recorded (their PLL, link and DDI_BUF_CTL), every output
detected. A lit pipe whose plane cannot be flipped as it is (tiled,
another format, scaled without the unscale) is darkened then, for the
first commit to light afresh (`pipe A darkened for a fresh mode set:
...`). KMS gets a CRTC, primary and cursor plane per pipe and a
connector per output; an output the firmware lit can have only its pipe,
the others any pipe the firmware left dark. The emulation's first commit
shows the firmware's mode unchanged (it is the connector's first mode),
so the boot does no mode set.

A commit's CRTC change goes through `ApplyGen9Crtc` (the Gen9 lock held):
a lit pipe that goes dark, changes output or mode is darkened first
(planes, then `hsw_crtc_disable`'s order: eDP backlight enable bit and
its delay, the PWM, transcoder off and waited, DDI function off,
scalers detached, DP sink D3, transcoder clock off, DDI buffer off and
its idle wait, eDP VDD on and panel off, the port PLL off) and the other
pipes get its DDB share. A pipe to light gets its link (DP: 24 bpp, the
VBT's bpp for eDP if lower, 18 for a 6-bit EDID; the lowest of
RBR/HBR/HBR2 the sink and the VBT's `dp_max_link_rate` allow, then the
fewest lanes up to the sink's and the VBT's `dp_max_lane_count`; an eDP
panel before eDP 1.4 (DPCD 700h below 3) the highest rate and most lanes,
as Linux's `use_max_params`; HDMI: 8 bpc, four lanes, HDMI signalling with
infoframes for an HDMI sink and DVI for another, see "HDMI infoframes"), CDCLK raised if needed, the DDB shared out
again (lit pipes that shrink are written first, armed by their PLANE_SURF
and a vblank waited, then those that grow), then `EnableGen9Output` runs
`Gen9EnableSteps`' list: lane optimization, the port PLL, eDP panel
power, signal levels (DP entry 0, HDMI the VBT's level shift), sink D0
(three tries), link training (DOWNSPREAD_CTRL 0 and 8b/10b, then
`Drivers.IntelDpTraining` whose source side here disables a running
buffer, reprograms the PLL for a fallback rate, writes DDI_BUF_CTL and
DP_TP_CTL with TPS1 and waits for the buffer, and on each adjust request
sets every lane's Broxton swing entry; idle then normal pattern at the
end, port A not waiting for idle as on Linux; the equalization pattern
is the highest both ends have at any rate, as `intel_dp_training_pattern`:
TPS3 from DPCD 1.2, TPS4 from 1.4 on Gemini Lake), TRANS_CLK_SEL (not eDP),
HDMI's infoframes, TRANS_MSA_MISC, PIPESRC, PIPE_MISC (6 bpc dithered)
and the pipe CSC (limited range only), M1/N1 and timings,
TRANS_MULT, the frame start delay, TRANSCONF, WM_LINETIME, the DDI
function (HDMI: scrambling and the high TMDS ratio bits), the transcoder
on, for HDMI the sink's SCDC, the signal levels, the DDI buffer and the
wait for the sink to see scrambling, for eDP the PWM then the panel's
backlight enable. Darkening HDMI resets the sink's SCDC after the
planes and turns the infoframes off before the transcoder clock. Last the plane's DDB
share, watermarks and PLANE_SIZE are written; the commit then shows the
plane. A failed step darkens the port again and the commit reports it.

### Outputs and hotplug

An output per VBT child on ports A-C (eDP, DP or HDMI, its AUX channel,
GMBUS pin, lane reversal, level shift and DP rate limit). eDP is always
connected (DPCD and EDID read with VDD forced for the read when the
panel is off; the firmware's EDID if AUX gives none); DP is connected
when the DPCD answers, HDMI when the EDID reads over GMBUS. The modes:
the firmware's (for a lit output) first, the EDID's detailed timings,
its established and standard sizes as CVT reduced-blanking timings, for
an eDP panel without EDID the VBT's panel timing, and 1024x768 if nothing
else; each kept only if the port can make it (`Gen9ModeProblem`: no
interlace, at most 4096x4096; HDMI from 25 MHz up to 300 (Broxton) or
594 MHz (Gemini Lake, scrambled above 340), the VBT's `hdmi_max_data_rate`
(the Asus VBT says 297 MHz for port B), the sink's TMDS limit from its
HDMI blocks or 165 MHz for a monitor that is not HDMI (single-link DVI),
not 223.3-240 MHz nor on Gemini Lake 446.7-480 MHz, within the PLL's
dividers, as `hdmi_port_clock_valid`; an AVI frame that can carry its
picture aspect; DP within a link; CDCLK within the platform's).

### EDID extension blocks

Every block the base block counts (at most seven extensions) is read,
as `_drm_do_get_edid`: GMBUS and I2C-over-AUX write the E-DDC segment
pointer (30h, block / 2) first for blocks 2 on, each block gets four
tries to be valid, a block that does not read loses the EDID, invalid
blocks are dropped (`edid_filter_invalid_blocks`; a CTA block with a bad
checksum stays) and the base's count and checksum fixed. GMBUS on
Broxton/Gemini Lake turns its clock gating off around a transfer
(Display WA #0868, GEN9_CLKGATE_DIS_4 bit 14); GMBUS and AUX each take a
per-GPU mutex (the mode set, hotplug and the audio poll all use them).
`Drivers.EdidCta` walks the CTA data blocks as `drm_parse_cea_ext`:
HDMI's vendor block (an HDMI sink, its TMDS limit, infoframes when the
HDMI video bit is set), the HDMI Forum's (infoframes, SCDC, scrambling
and the low-rate bit, TMDS above 340 MHz), the VCDB's QS bit, the video
and 4:2:0 video blocks, audio. `Drivers.CeaModes` holds the CTA-861
formats and HDMI's four 4K ones, generated from Linux's `drm_edid.c` by
`scripts/make-cea-modes.py`, and matches modes as `drm_match_cea_mode`
(59.94 Hz clocks, the one-line-longer variants of VICs 8-28, aspect).

### HDMI infoframes

An HDMI sink gets HDMI signalling and, through the transcoder's
VIDEO_DIP registers (HSW_TVIDEO_DIP_CTL 60200h and the data buffers, as
`hsw_set_infoframes`): GCP (colour indication above 8 bpc, default phase
when the timings allow), the AVI frame (RGB, underscan, the VIC and its
aspect, VICs over 64 only to an HDMI 2.0 sink or one listing them,
quantization as `drm_hdmi_avi_infoframe_quant_range`), the SPD ("Intel",
"Integrated gfx", a PC) and the vendor frame (HDMI VIC for the 4K
formats) when the sink takes it. Each frame is packed as `hdmi.c` does,
with the DIP's hole at byte 3 and zero padding to 32 bytes. CTA formats
but VIC 1 go out in limited range, as `intel_hdmi_limited_color_range`:
the pipe CSC gets `ilk_csc_matrix_limited_range`, SKL_BOTTOM_COLOR its
CSC bit and the plane its pipe CSC bit. A DVI sink gets none of it.

### HDMI 2.0 scrambling

Gemini Lake's source limit is 594 MHz, so (as
`source_supports_scrambling`) a sink whose HDMI Forum block has SCDC and
a TMDS rate scrambles above 340 MHz with the 1/40 TMDS bit clock ratio,
and also below when it says it can. The sink's SCDC (I2C 54h, TMDS_CONFIG
20h) gets the ratio (then 2 ms) and the scrambling bit over GMBUS before
the DDI buffer goes on, and SCDC 21h is polled for up to 200 ms after;
the transcoder's DDI function gets bits 0 and 4. Darkening resets both.
A sink that does not answer is still lit (Linux only logs it); the lit
line says so.

`Drivers.IntelGen9Hotplug`'s thread waits for the hotplug interrupt
(`bxt_hpd_irq_setup`: GEN8_DE_PORT_IER's hotplug bits on, IMR unmasked
for the DP and HDMI ports; the eDP pin stays masked). The handler
(`TakeGen9PortInterrupts`, `bxt_hpd_irq_handler`) acknowledges
GEN8_DE_PORT_IIR, writes PCH_PORT_HOTPLUG back to clear its status and
ORs the pulsed pins and the long ones into atomics; the deferred call
signals the thread. Per pin (`intel_hpd_irq_handler`,
`intel_dp_hpd_pulse`):

- A short pulse on DP is `intel_dp_short_pulse` (SST): DP_SINK_COUNT and
  DP_DEVICE_SERVICE_IRQ_VECTOR read (and LINK_SERVICE_IRQ_VECTOR_ESI0 at
  DPCD 1.2+), masked to the SST bits and written back when set; a changed
  sink count (kept at detection when `drm_dp_read_sink_count_cap`) or
  RX_CAP_CHANGED is a full detection, and the lit link's lane status
  (202h-207h) is checked (`intel_dp_link_ok`).
- A long pulse, an HDMI pulse or a short pulse that needs it is a full
  detection; one that changes nothing is retried once a second later
  (`intel_ddi_hotplug`'s INTEL_HOTPLUG_RETRY, HPD_RETRY_DELAY).
- Storms (`intel_hpd_irq_storm_detect`): long pulses count 10 within a
  1000 ms period (short ones do not: DP MST turns short storms off);
  past 50 the pin's interrupt is masked and it is polled for two minutes
  (`HPD_STORM_REENABLE_DELAY`).

Without the MSI vector, and for a pin in a storm, the thread polls
GEN8_DE_PORT_ISR's live bits every 250 ms; its first pass compares
them with boot's detection. A detection runs with the Gen9 lock held,
publishes the connector's status,
modes and EDID under the device's Lock, and calls the display
emulation's `ChangeEmulatedConnector`: a new monitor gets a display
device of its own (its preferred mode), one that was unplugged has its
CRTC turned off by a commit (the output stays registered and dark; the
display device layer cannot drop a display) and lit again at its size
when a monitor comes back. With a userland KMS master the emulation does
not commit; the master sees the connector's new state when it asks.

### DMC, audio, hotplug

`intel.dmc=on` loads the platform's file as on Gen12 (the payload is
checked against the platform's DMC size). Display audio starts on ports
the firmware lit with HDMI or DP, or with `intel.modeset=on` on every
HDMI and DP output, each following the pipe the mode set lit it on (an
HDMI sink only: a DVI monitor has no ELD; the poll notices a pipe that
moved or went dark): PW_2 is the audio well, the live state
is GEN8_DE_PORT_ISR's (after hotplug detection is turned on, inverted as
the VBT says: the Asus VBT inverts all three ports), the ELD comes from
every block of the EDID over GMBUS or AUX. Before the codec is powered CDCLK is raised
to the audio minimum by the CD2X divider alone on the running pipe;
Gemini Lake's firmware CDCLK is often 79.2 or 158.4 MHz, Broxton's 144.
A change needing another VCO (every pipe off) is refused and logged.

### Caching without an LLC

Gen9 LP has no LLC but snoops (`has_snoop`), and its GGTT is not
coherent. `Drivers.IntelCacheRules` (pure) is i915's rules: the cache
levels NONE/LLC/L3_LLC/WT map to PAT indices 0-3 (`LEGACY_CACHELEVEL`;
Gen12 `TGL_CACHELEVEL` 3/0/0/2), PPGTT entries get PWT|PCD for NONE (the
private PAT's entry 3, uncached), PCD for WT, the PAT bit (entry 4,
snooped) otherwise (`gen8_pte_encode`), scratch pages uncached. Objects
start at LLC with an LLC and at NONE (uncached) without one, as
`i915_gem_object_create_shmem` (snooping is only by SET_CACHING); SET_CACHING NONE/CACHED/DISPLAY and
GET_CACHING follow `i915_gem_set_caching_ioctl`. Each buffer carries its
read and write domains, coherency and `cache_dirty`; SET_DOMAIN and
SW_FINISH, the execbuffer's moves to the GPU (`eb_move_to_gpu`, then
read domains to GPU, a written object to RENDER) and the scanout pin
(NONE, then `i915_gem_object_flush_if_display`) CLFLUSH exactly where
`i915_gem_clflush_object` would, with the sfence/mfence and the GGTT
write flush (a posting read of RING_TAIL 2030h). MMAP_OFFSET's GTT/WC/
WB/UC kinds get their own fake offsets (WC and UC need PAT, FIXED is
ENODEV for system memory after the handle's lookup); a GTT map of a
snooped object without an LLC is refused (EFAULT, `vm_fault_gtt`'s
SIGBUS); the dumb map is WC without an LLC. Gen12
keeps its cached scanout and flip-time flushes.

### The GT

The render, blitter, video and video-enhance engines (rcs0, bcs0, vcs0,
vecs0: `GEN9_LP_FEATURES`' engine mask) run on Gen8 execlists with the
Gen12 machinery (hardware contexts, PPGTT, execbuffer, the default
image, the self tests); small Gen9 units cover what i915 does
differently. `intel.gt=off` still leaves the GT alone.

What Linux 7.3.7 does on Gen9 LP and this driver follows:

- Forcewake: `FORCEWAKE_RENDER_GEN9` A278h/D84h, `FORCEWAKE_GT_GEN9`
  A188h/130044h, `FORCEWAKE_MEDIA_GEN9` A270h/D88h; registers map to
  domains by `__gen9_fw_ranges` (`Drivers.IntelForcewakeRanges`,
  `Gen9ForcewakeMaskOf`; render 1, GT 2, media 32 as `enum
  forcewake_domains`).
- Topology (`gen9_sseu_info_init`): one slice, up to 3 subslices of 8
  EUs, `GEN8_FUSE2` 9120h (slice enable bits 27:25, subslice disable
  23:20) and `GEN9_EU_DISABLE(0)` 9134h, a byte per subslice. Pooled EUs
  when all three subslices are there; `min_eu_in_pool` 3, 6 or 9.
  Subslice power gating with more than one subslice, EU power gating
  with more than two EUs a subslice. `intel_sseu_make_rpcs` gives
  R_PWR_CLK_STATE (enable, subslice count, EU min/max 8). Timestamps
  (`gen9_read_clock_frequency`): 19.2 MHz crystal shifted by CTC_MODE's
  shift, or `GEN9_TIMESTAMP_OVERRIDE` with the divide logic.
- Engines: bases 2000h, 22000h, 12000h, 1A000h; GDRST bits 1, 3, 2, 4
  (2, 8, 4, 10h); interrupt banks as `gen8_gt_irq_postinstall` (render
  and copy in bank 0 at shifts 0 and 16, vcs0 bank 1, vecs0 bank 3), with
  `GT_CS_MASTER_ERROR_INTERRUPT` and `GT_WAIT_SEMAPHORE_INTERRUPT` below
  Gen11. `RING_MODE_GEN7` takes `GFX_RUN_LIST_ENABLE` (Gen11+'s
  `GEN11_GFX_DISABLE_LEGACY_MODE` is not there).
- Submission: the ELSP at engine + 230h, each port's upper then lower
  dword, the last port first (`execlists_submit_ports`). Six CSB entries,
  the write pointer at status page dword 1Fh (the 3C0h fallback past 6);
  `gen8_csb_parse` promotes on IDLE_ACTIVE or PREEMPTED, the context id
  is the entry's upper dword. The descriptor (`lrc_descriptor`): valid,
  privileged, legacy 64-bit, the ccid `(1 + tag) << 5` in the upper
  dword (bit 37), no engine class or instance.
- Context image: `gen9_rcs_offsets` and `gen9_xcs_offsets` (generated
  from Linux's tables), LRI without `MI_LRI_CS_MMIO`, MI_MODE at 54h,
  BB_OFFSET at 64h, ended by a plain `MI_BATCH_BUFFER_END`; the render
  image's `RCS_INDIRECT_CTX` (1Ah) and offset (1Ch,
  `GEN9_CTX_RCS_INDIRECT_CTX_OFFSET_DEFAULT` 26h << 6) point at
  `gen9_init_indirectctx_bb` (`Drivers.IntelGen9ContextBatch`: the
  coherent L3 flush around a PIPE_CONTROL, WaClearSlmSpaceAtContextSwitch,
  the three chicken bits, `GEN9_MEDIA_POOL_STATE` with pooled EUs).
  CONTEXT_CONTROL also clears `CTX_CTRL_RS_CTX_ENABLE` and save inhibit.
- Commands (`Drivers.IntelGen8RingCommands`): `gen8_emit_flush_rcs`
  (with the Gen9 null PIPE_CONTROL before a VF invalidate) and
  `gen8_emit_flush_xcs`, `gen8_emit_fini_breadcrumb_rcs/xcs` with
  `emit_preempt_busywait` (`MI_SEMAPHORE_WAIT` length 2), secure batches
  without BIT(8). `MI_FLUSH_DW` is `MI_INSTR(0x26, 1)`, four dwords with
  the `+ 1` (the Gen12 path had the three-dword form).
- PPGTT: Gen9 LP has no LLC, so every page table write is flushed
  (`FlushCacheRange`) as `gen8_ppgtt` does with `clflush`.
- Workarounds (`Drivers.IntelGen9WorkaroundLists` holds the values,
  `Drivers.IntelGen9Workarounds` writes them): `gen9_gt_workarounds_init`
  and `gen9_wa_init_mcr` (GAM_ECOCHK, the MCR selector on the first
  enabled subslice, BXT's UCGCTL6), the render engine list merged and
  sorted as `wa_list_apply` sees it, the whitelist (`gen9_whitelist_build`
  plus Gemini Lake's `GEN9_SLICE_COMMON_ECO_CHICKEN1`) with the rest of
  RING_FORCE_TO_NONPRIV set to RING_NOPID, and the nine context
  workarounds in one LRI fenced by EMIT_BARRIER flushes (GEN8_ROW_CHICKEN
  takes STALL_DOP_GATING_DISABLE on Broxton only).
- PAT and MOCS: `chv_setup_private_ppat` (index 0 and 4-7 snooped, 1-3
  uncached; PAT_LO 40h, PAT_HI 40404040h); `broxton_mocs_table` (entries
  0, 1, 2; unused entries take I915_MOCS_PTE's) in each engine's table
  (C800h, CB00h, C900h, CC00h) and the L3 pairs (`LNCFCMOCS`) on render.
- Golden render state (`Drivers.IntelGen9RenderState`):
  `gen9_null_state_batch`, its four relocations, the auxiliary batch with
  `GEN9_MEDIA_POOL_STATE` when EUs are pooled; run once on rcs0 before
  its default image is recorded.
- RC6 (`Drivers.IntelRc6`): `bxt_check_bios_rc6_setup` (RC6 location,
  context base inside `GEN6_STOLEN_RESERVED`, idle times, pushbus, GFX
  pause, misc control; `Drivers.IntelStolenReserved` decodes the reserved
  range), sanitized off, `gen9_rc6_enable`'s values, then the
  NEEDS_RC6_CTX_CORRUPTION_WA: no hardware timers while busy, RC6 entered
  by hand when the GT parks, and `GEN8_RC6_CTX_INFO` checked at enable
  and park.
- RPS: `BXT_RP_STATE_CAP` 138170h (no 50 MHz scaling on LP), CAGF from
  A01Ch bits 31:23, GEN6_RC_VIDEO_FREQ set to RP1 and MEDIA_TURBO in
  RP_CONTROL on Gen9.
- Faults: `GEN8_RING_FAULT_REG` 4094h and `GEN8_FAULT_TLB_DATA0/1`.
- Engine reset: `intel_engine_reset_prepare`'s catastrophic error path,
  50 us after GDRST before the engine is touched.
- uAPI: GETPARAM as `i915_getparam` answers on Gen9 (HAS_LLC 0, POOLED_EU
  and MIN_EU_IN_POOL from the fuses, HAS_CONTEXT_ISOLATION per user
  class, ENODEV for empty topology), the topology query from the Gen9
  masks, and the rest of the Gen12 interface unchanged.

### Display power wells, DC states and suspend

From Linux 7.3.7 (`intel_display_power_map.c`, `intel_display_power.c`,
`intel_display_power_well.c`, `i915_driver.c`, `gt/intel_gt_pm.c`).

The wells, in list order (a get walks it forwards and switches a well on
when its count goes from 0 to 1, a put backwards): always-on (every
domain), PW_1 (no domains: the display core's, HSW index 14, fuses),
DC off (PW_2's domains plus AUX A, GMBUS, GT_IRQ, DC_OFF, INIT), PW_2
(index 15, fuses, holds pipe B/C's interrupt registers: pipes B and C,
their panel fitters, transcoders A-C, DDI lanes B/C, VGA, audio, AUX
B/C, INIT), the DPIO common lane wells (a PHY each: port A's PHY1 and,
on Broxton, PHY0 for B and C; Gemini Lake has PHY0 for B and PHY2 for
C), and on Gemini Lake the AUX A-C wells (indices 8-10) and the DDI IO
A-C wells (1-3, not INIT's). A crtc holds its pipe, transcoder (eDP's
is always-on), DDI lanes and IO, the panel fitter when scaled, and for
DP/eDP the main link's AUX; an AUX transfer its channel's AUX (put 100
ms later), GMBUS its domain, the awake GT GT_IRQ (put 100 ms after it
parks), display audio AUDIO_MMIO and AUDIO_PLAYBACK.

Registers: HSW_PWR_WELL_CTL1-4 at 45400h-4540Ch (BIOS, driver, KVMR,
debug), request bit 2·index+1, state bit 2·index. SKL_FUSE_STATUS
42000h, the gate's bit 27-gate (PW_1 waits for gate 0 before its
request and gate 1 after; PW_2 for gate 2 after). A disable waits 1 ms
for the state to clear only when no other register requests the well
(the DMC keeps PW_1 through the BIOS and debug registers).
DC_STATE_EN 45504h: 0 disable, 1 up to DC5, 8 DC9 (DC6 is not allowed
on GLK/BXT); a write is read back and rewritten until it reads right
seven times in a row, at most 100 rewrites. DBUF_CTL_S0 45008h (request
bit 31, state bit 30, 10 µs). HSW_NDE_RSTWRN_OPT 46408h bit 4 (the PCH
reset handshake) is cleared. The DC off well's enable sets DC_STATE_EN
to 0 and checks DBUF and the PHYs in use; its disable allows DC5 when
the DMC is loaded (with PW_2 off). Without the DMC every well stays on
(Linux holds INIT for it).

Boot: the DC tracking read, `bxt_display_core_init` (DC states off, the
handshake off, PW_1, `bxt_cdclk_init_hw`'s sanitize, DBUF on), every
INIT well on, the BIOS's requests moved to the driver register, the
display clock gating workarounds (CHICKEN_PAR1_1 bit 3, CHICKEN_DCPR_1
bit 13, DISP_ARB_CTL bit 31, GLK's PWM gating off at 46530h bits 13-14;
Broxton's RM_TIMEOUT 950 and DISP_FBC_WM_DIS). The firmware-lit pipes
take their domains at the readout; at the end of the takeover INIT is
given back and wells left on without a user go off.

Suspend (`SuspendIntelGpu`): INIT taken again (every well on), the
hotplug thread held, every lit pipe darkened through the mode set, the
panel's forced VDD off, audio's domains put, the engines waited idle,
the GT parked with RC6 and RPS off, the GGTT kept, every interrupt
reset (the powered pipes, EDP_PSR, DE port, DE misc, PCU), then
`suspend_late`: INIT put, the delayed puts done, `bxt_display_core_uninit`
(DC states off, DBUF off, CDCLK to the 19.2 MHz bypass, PW_1's request
off, 10 µs), the panel sequencer marked for reprogramming, DC9.

Resume: the DC tracking read, DC9 left, `bxt_display_core_init(resume)`
with the DMC program written again, INIT's wells on; the GGTT, the
interrupts, the GT (below), GMBUS reset (GMBUS0 and GMBUS4 to 0), the
panel sequencer's delays programmed again, hotplug detection on, audio's
domains taken, the hotplug thread resynced (every live line compared),
then the KMS core's recommit lights the pipes through `ApplyGen9Crtc` →
`LightPipe` (the backlight at its kept level), and INIT is given back
100 ms later.

The GT (`intel_gt_resume`): every engine readied for reset and the GT
reset whole (GDRST full, twice, 2 ms each, 50 µs settle), forcewake,
RC6 sanitized (PG_ENABLE, RC_CONTROL, RC_STATE to 0), the GT
workarounds with `gtt_write_workarounds` (L3_LRA_1_GPGPU 5FF101FFh, the
64K IPS field, GTT_CACHE_EN F0007FFFh; these were missing at boot too),
the PAT and MOCS L3 pairs, RPS, every engine's workarounds and
whitelist then `execlists_resume` (its MOCS, execlists, the CSB, the
ports emptied; a context still running at the suspend is canceled), the
engine interrupts (with Gen9's master error and semaphore bits), RC6
(the BIOS's RC6 setup is checked only at boot). The golden render state
is not run again (Linux runs it only for the default image, kept in
memory).

Runtime DC5 needs nothing more: it is the DC off well's put when the
last user goes (every DP/eDP pipe dark, no AUX or GMBUS transfer for
100 ms, the GT parked). Runtime DC9 (device runtime suspend) is not
done.

Log lines after a suspend and resume (both laptops; the Acer's list has
`dpio-common-bc` and no AUX/DDI IO wells):

    [intel] suspend: 1 pipes darkened through the mode set, hotplug held
    [intel] display power wells (suspend: display core uninitialized, DC9): always-on on/.. PW_1 off DC_off on PW_2 off ...; DC_STATE_EN 0x08
    [intel] suspend: GT parked (RC6 and RPS off), GGTT kept, display core in DC9
    [intel] display power wells (resume: DC9 left, display core initialized, INIT held): ... PW_2 on/1 dpio-common-a on/1 ...; DC_STATE_EN 0x00
    [intel] resume: GT reset (GDRST full); workarounds, PAT, MOCS, RPS, engines restarted, RC6
    [intel] resume: display core back, hotplug resynced; the pipes are lit by the recommit
    [intel] pipe A lit: 1366x768 at ... kHz on port A (eDP, ...)
    [intel] display power wells (resume: INIT given back after the recommit): ... PW_2 off ...

and at boot `display power wells (display core initialized, INIT
held)`, `display power wells (boot: INIT given back, unused wells off)`
(with `N left on unused by the firmware turned off` when the firmware
left some) and `the main DMC is loaded (DC5 when the display power
wells are all off)`. Trouble: `display power: DC state mismatch`,
`writing the DC state failed`, `a power well did not come on`, `a
power gate's fuses did not load`, `a DDI PHY in use did not come back
from DC5`, `unexpected DBUF power state`, `display power wells (...)`
followed by `<well>: on without a reference` or `off with a reference`,
`CDCLK not initialized`, `resume: GT reset not acknowledged`, or a
pipe that does not light after the resume.

### Log lines to expect

Asus E210MA (Gemini Lake, eDP 1366x768, firmware frame buffer 800x600):

    [intel] Gemini Lake (device 3185, revision ..), graphics 9, display 10, GT0, south bridge ...
    [intel] display power wells (display core initialized, INIT held): always-on on/.. PW_1 on DC_off on/.. PW_2 on/.. ...; DC_STATE_EN 0x00
    [intel] eDP panel power: sequencer 0 (the VBT's), power up 200 ms, backlight on 12 / off 200 ms, power down 50 ms, power cycle 500 ms (PP_ON 0x07D00001, PP_OFF 0x01F40001)
    [intel] backlight: BXT PWM controller 0, period 19200 (the firmware's; the VBT says 1000 Hz), minimum 0, duty N, on
    [backlight] using intel-bxt-pwm (19201 levels ...)   (instead of acpi-video)
    [intel] port A: PHY1 on, PLL at 270000 kHz   (the eDP link's rate, whatever the firmware trained)
    [intel] pipe A: the firmware scales 800x600 to 1366x768; the first commit shows the mode unscaled (watermark levels 0-N)
    [intel] GT: 2 subslices (mask 0x03), 12 EUs, timestamps at 19200000 Hz, engines rcs0 bcs0 vcs0 vecs0 (not started yet)
    [intel] GT power: RC6 on when parked (the RC6 context workaround), RPS host-driven: RP0 ... MHz ...
    [intel] rcs0: started with execlists, store-dword self test passed in N us (with the golden render state)
    [intel] bcs0: started with execlists, store-dword self test passed in N us   (and vcs0, vecs0)
    [intel] bcs0: blit (XY_COLOR_BLT, XY_SRC_COPY_BLT in the PPGTT) self test passed ...
    [intel] rcs0: render batch (PIPE_CONTROL post-sync, MI_STORE_DATA_IMM in the PPGTT) self test passed ...
    [intel] GT running: execbuffer takes jobs
    [intel] 1 pipe(s) taken over, vblanks by MSI
    [intel] display audio: 1 port(s), pipe B HDMI on DDI 1 (ELD, N formats)   (with HDMI plugged at boot)

With `intel.modeset=on` also:

    [intel] Gen9 output 0: eDP on port A, AUX 0
    [intel] Gen9 output 1: HDMI on port B, GMBUS pin 1, level shift 8
    [intel] Gen9 output 2: DP on port C, AUX 2
    [intel] Gen9 LP mode setting on: 3 outputs, CDCLK 79200 kHz, DBUF 1020 blocks
    [intel] hotplug: HDMI on port B connected, EDID read
    [intel] pipe B lit: 1920x1080 at 148500 kHz on port B (HDMI, infoframes, audio, limited range, 24 bpp), CDCLK 316800 kHz, DDB 424-1020
    [intel] pipe B lit: 3840x2160 at 594000 kHz on port B (HDMI, infoframes, audio, limited range, scrambled at 1/40, 24 bpp), CDCLK 316800 kHz, DDB 424-1020
    [intel] pipe B lit: 1280x1024 at 108000 kHz on port B (DVI, 24 bpp), CDCLK 158400 kHz, DDB 424-1020
    [intel] hotplug: HDMI on port B disconnected
    [intel] pipe B darkened
    [intel] DP short pulse on port C: ESI 01 00 02
    [intel] DP short pulse on port C: ESI 01 00 02, the link lost its training (not retrained here)
    [intel] hotplug storm on port B: its interrupt off, polled for 2 minutes
    [intel] hotplug storm on port B over: its interrupt back on

(the period and CDCLK are what the firmware left; the HDMI port's GMBUS
pin and level shift are the VBT's.) A failed light-up says
`pipe B not lit: link training` (or the step that failed).

With `intel.dmc=on`: `i915/glk_dmc_ver1_04.bin: DMC 1.4, 2072 dwords;
loading` and `the main DMC is loaded (DC5 when the display power wells
are all off)`.
Acer (Apollo Lake, 1920x1080 frame buffer): `Broxton (Apollo Lake) (device
5A84, ...), graphics 9, display 9`, the GT line with `3 subslices (mask
0x07), 18 EUs (pooled, at least 9 in a pool)` (fewer on a fused part),
then the same without the unscale line when the firmware's mode is unscaled; the DMC line names
`i915/bxt_dmc_ver1_07.bin: DMC 1.7, 1967 dwords`; the panel power and
backlight lines carry its VBT's delays and frequency, and with
`intel.modeset=on` `DBUF 508 blocks` and a DP or HDMI pipe's line with
`CDCLK 288000 kHz` or more (one pixel a clock). If the takeover goes
wrong, `intel.display=off` leaves the firmware's frame buffer as the
console (`intel.display=off: the display is left to the firmware`).

Lines that mean trouble on either: `RC6 and powersaving disabled by
BIOS: ...` (the firmware did not set RC6 up; the GT still runs), `RC6
context corruption, disabling runtime power management`, any `GT page
fault`, `self test FAILED`, or an engine state dump. `intel.gt=off`
skips the GT.

### Tests

`make intel-gpu-test` (`tools/IntelGpuTest/Gen9Tests.pas`): the IDs and
facts, CDCLK tables, readout and CDCLK_CTL values, display 9 and 10
watermarks (expected values worked out separately from Linux's rules),
a Gemini Lake VBT the test builds (BDB 212, 38-byte children, eDP on A,
HDMI on B, DisplayPort on C, `hpd_invert`, panel type 2, the eDP power
sequence, a 1 kHz backlight), the Asus E210MA's real VBT when
`INTEL_ASUS_VBT` names a hardware report's copy (it is skipped
otherwise: firmware is never kept in the tree), and linux-firmware's glk
and bxt DMC files when the download is there. `Gen9PanelTests.pas`: the
panel power plan (the Asus VBT's 200/12/200/50/500 ms and PP_ON
07D00001h, PP_OFF 01F40001h, cycle field 6; the registers' larger
delays; the eDP limits and their 600 ms cycle), the sequencer choice,
the PWM period (19200 at 1 kHz, 96000 at the 200 Hz default), the VBT
minimum (clamped to 64), levels to duty and back, the CDCLK a mode needs
(1366x768 on Gemini Lake 79.2 MHz, audio 316.8, the HBR2 x4
workarounds, Broxton's 288/576/624 MHz and VCOs). `Gen9PipeTests.pas`:
the DDB split and allocation for 1366x768 on Gemini Lake (988 + 32
blocks, level 5) and 1920x1080 on Broxton (476 + 32, two pipes 254 each
with a 30-block cursor, a 120-block share holding level 3 with level 4
copied), WM_LINETIME, every DDI register value, the enable and disable
step order for eDP, DP and HDMI, the DP link choice, and a scripted sink
stepping swing/pre-emphasis requests through Broxton entries 0, 4, 5, 8,
9 (pre-emphasis capped at swing 3). `Gen9GtTests.pas`: the GT against
Linux's values: `__gen9_fw_ranges` at 28 offsets, the GLK 2x6 and APL
3x6 fuse decodes (masks, totals, pooling, `min_eu_in_pool`, RPCS
80000A88h and 80000B88h, the topology query's bytes), the timestamp
frequency, the MCR selector, `gen8_csb_parse` and a submit/complete
sequence, the gen9 context image (LRI headers, the register at each
offset, MI_MODE 54h, BB_OFFSET 64h, GPRs, the end), CONTEXT_CONTROL, the
indirect context pointers and the descriptor, the gen8 flushes,
breadcrumbs and secure batch start, the nine context workarounds (and
Broxton's ROW_CHICKEN), the indirect context batch dword by dword, the
null render state's relocations and auxiliary batch, PAT, MOCS and L3
pairs, the render workaround list and `wa_list_apply`'s rule, the
whitelist, `BXT_RP_STATE_CAP` and `intel_gpu_freq`, and the stolen
reserved decode with the RC6 context placement. `CacheTests`: cache
levels to PAT indices and PTE bits on Gen9 LP and Gen12, coherency,
domain transitions and when CLFLUSH happens, the scanout rule,
SET/GET_CACHING, the mmap kinds. `HdmiTests`: the CTA format tables and
`drm_match_cea_mode` (59.94 Hz, the alternate timings, aspect, HDMI
VICs), CTA block parsing, extension reading with retries and the
filter, the AVI/SPD/vendor frames byte for byte with their checksums,
the DIP hole, the HDMI plan (HDMI or DVI, range, audio, GCP, scrambling
and the 1/40 ratio), the TMDS limits and PLL holes, and the Asus
E210MA's panel EDID (no extensions). `HotplugTests`: storm counting
(long pulses only, the period, the threshold) and the short pulse's
masks, sink count and RX_CAP_CHANGED. `Gen9PowerTests`: both well lists
against Linux's (names, order, indices, PHYs, domains), the crtc
domains, get order (DC states off before PW_2, PW_2's pipe interrupts,
the PHY after) and put order, nested references, async puts taken over
by a get and flushed, the DC_STATE_EN rewrite loop (3 stale reads, and
one that never sticks), the allowed mask, the DMC mismatch, DC5's
check, DBUF, the handshake, the clock gating values, and the boot, the
suspend (DC off, DBUF, CDCLK, PW_1, 10 µs, the sequencer, DC9) and the
resume (DC9 off, DC off, handshake, PW_1, CDCLK, DBUF, DMC, the INIT
wells) as register traces, with sanitize and verify. QEMU cannot emulate an Intel GPU;
the QEMU graphics tests only show nothing else broke.

### Differences from Linux kept on purpose

- Without `intel.modeset=on` the firmware's DDB split is kept; Linux
  reallocates it. IPC stays as the firmware set it; Linux turns it on.
- CDCLK is not lowered when that needs a pipe re-set (a VCO change with
  a pipe lit, any change with two lit), and audio's forced minimum stays
  once the codec is set up (no `glk_force_audio_cdclk(false)`: the codec
  has no put-power here). A CDCLK on Broxton's other VCO is refused while
  another pipe is lit (Linux re-sets every pipe).
- DP: no MST, no PSR, no DSC, no FEC; at most 8 bits per colour (Linux takes
  10 for a 10-bit monitor); link training falls back inside the commit
  (Linux re-runs the mode set); no sink count or downstream port checks.
- HDMI: 8 bits per colour only (Linux takes 12 for a deep colour sink),
  RGB only (no YCbCr 4:2:0 output), no HDR (DRM) or gamut infoframes,
  no Broadcast RGB / content type / colorspace properties (their
  automatic defaults), no DP++ dual mode adapter handling, no GMBUS
  bit-banging retry, no re-mode set when a sink loses its SCDC settings
  on a hotplug (`intel_hdmi_reset_link`); the cursor does not get the
  pipe CSC bit in limited range. The EDID: no HF-EEODB block count and
  no header repair. A GMBUS NAK waits out the 50 ms timeout. Audio on a
  pipe that goes dark is turned off by the next poll (Linux turns it off
  before the pipe). DP's limited range for CTA formats is not done.
- CDCLK counts audio's minimum for every DP and HDMI pipe (Linux only
  for pipes with audio): a CDCLK at least as high as Linux's.
- Pipe gamma and CSC are not loaded: the planes bypass them (Linux's
  default with no LUT set is the same picture).
- Watermarks and buffers are written for the primary plane and cursor;
  the sprite planes stay off (the takeover turns off any the firmware
  left on, with their watermarks and DDB share).
- VDD for an eDP read is turned off at once (Linux delays it by five
  power cycles), and VDD the firmware left forced is turned off after
  the probe (Linux after init); VDD holds no AUX power reference of its
  own, because ours is forced only inside a probe (whose AUX transfers
  hold AUX A) or a pipe's disable (whose crtc domains hold it). The
  VBT's `pwm_delays` are parsed and not used, as in Linux.
- Hotplug: a DP link that lost its training is logged, not retrained
  (Linux's `intel_dp_retrain_link` re-sets the pipe); automated test
  requests, CP_IRQ (HDCP), CEC, PSR, HDMI link status and DP tunnelling
  in the short pulse are not served, nor MST; a long pulse on DP does
  not re-read the DPRX caps by itself (detection does); a pin in a storm
  is polled every 250 ms (Linux's connector poll every 10 s); the eDP
  pin is masked (Linux takes its short pulses for PSR and the link);
  HDMI's `intel_hdmi_reset_link` after a pulse is not done; storms are
  counted in the thread, so pulses between two wakes count once. An
  output lit on one pipe cannot move to another in one
  commit; display audio ports are the ones the firmware lit.
- Power wells (see "Display power wells, DC states and suspend"): no
  PSR, so DC5 is entered only while every DP/eDP output is dark (an
  eDP pipe holds AUX A, which holds DC off, as in Linux without PSR);
  no runtime suspend of the device (DC9 at runtime), no `disable_power_well`
  option. Display audio holds AUDIO_PLAYBACK from its first power-up to
  the suspend (Linux puts it when the codec idles). The PHYs are checked
  only for being on after DC5 (`bxt_dpio_phy_verify_state` checks every
  register), CDCLK is not compared after DC5, and turning pipe B/C's
  interrupts off before PW_2 goes does not wait for a running handler
  (`intel_parent_irq_synchronize`).
- Suspend needs `intel.modeset=on` (without it nothing could light the
  panel again, so the driver suspend stays off). The GT resume does not
  stop the command streamers before the full reset (S3 powered them off).
- The DSI transcoders (MIPI A/C) are not read: neither laptop has DSI.
- GT: the L3 flush scratch of the indirect context batch is in the
  second page of that batch's object (Linux uses the GT scratch page).
  The golden render state's page is freed after a synchronous wait.
  An engine reset goes on when the prepare step times
  out (Linux skips the first try). No GuC/HuC (Linux does not use the
  GuC for submission on Gen9 either), no OA/perf, no `intel_sseu`
  reconfiguration from user space, no RC6 residency counters, no
  waitboost or RPS interrupts beyond the Gen12 path's host-driven policy.

### Second comparison with Linux 7.3.7

A second reviewer compared commits d73dd8de..36de5e93 with Linux
7.3.7's i915, area by area, for register offsets and bits, values,
order, waits and error paths. Tables were compared by script where
they are tables: the Gen9 forcewake ranges (32 of 32 the same), the
gen9 context image offsets of the render and other engines (the same;
positions of MI_MODE 54h, BB_OFFSET 64h, the indirect context pointer
1Ah and offset 1Ch, RPCS 42h and PDP0 30h/32h computed from Linux's
lists), and the rest by hand from Linux's defines.

The same as Linux: the Broxton PHY (`_bxt_dpio_phy_init`, uninit,
`bxt_dpio_phy_is_enabled`, signal levels, lane optimization, the swing
tables), the port PLLs (`bxt_dp_clk_val`, `chv_find_best_dpll`,
`bxt_ddi_set_dpll_hw_state`, enable and disable), the power well lists
and domains, the DC states (`gen9_write_dc_state`, DC5/DC9 asserts,
DBUF, the PCH handshake, display clock gating), the display core
init/uninit and suspend/resume flow, the panel power sequencer (delays,
power cycle, waits), CDCLK (tables, VCO, voltage, pcode 17h), pcode,
the engine reset (`gen8_engine_reset_prepare`, GDRST), the execlists
enable order, the workarounds (engine, GT, context LRIs, whitelist,
GTT), MOCS, L3CC and the private PAT, the PPGTT PDE/PTE encodings, the
DDI buffer and DP_TP_CTL values, TRANS_DDI_FUNC_CTL, the DDI enable and
disable order for DP and HDMI, link training (TPS3/TPS4, the channel
EQ delay, no LTTPR on Broxton and Gemini Lake), BXT hotplug
(PCH_PORT_HOTPLUG enables, inverts, long pulses), and RC6 (`gen9_rc6_enable`,
`bxt_check_bios_rc6_setup`, park/unpark, the context corruption check).

Fixed by this comparison:

- The PPGTT scratch page is read-only before Gen11
  (`gen8_init_scratch` with `has_read_only`); a half-built scratch chain
  is completed on the next try.
- VDD the firmware left forced is turned off after the eDP probe
  (`pps_vdd_init`, `intel_pps_init_late`).
- eDP 1.4 rate tables: `DP_SUPPORTED_LINK_RATES` read at detection,
  the link set by `LANE_COUNT_SET` and `LINK_RATE_SET`, Broxton's
  intermediate rates (2.16, 2.43, 3.24, 4.32 GHz), 1.62 GHz when the
  DPCD gives no rate, and fallbacks among the common rates.

Not covered by this comparison (judged by the authors only): the
caching rules' domain tracking against `i915_gem_domain.c`, the
execlists CSB handling, the indirect context batch and golden render
state contents, GT topology and RPCS, watermarks and DDB, HDMI
infoframes and scrambling, the backlight, the DMC loader, display
audio, the takeover, GETPARAM and the other uAPI, and the Gen9
suspend unit beyond the display core flow.

### Third comparison with Linux 7.3.7

A third reviewer compared, at 49890b5e, the areas the second left out
with Linux 7.3.7, function by function: offsets and bits, values,
order, waits and timeouts, tables and error paths. Tables were compared
by script where they are tables: the Gen9 golden render state (960
dwords and the relocations at 7A8h, 7B4h, 7BCh and 7CCh the same as
`gen9_renderstate.c`), and the DMC blobs of linux-firmware (bxt 1.07,
glk 1.04: one `*`/`*` stepping entry each, so the wildcard-only match
picks what Linux picks).

| Area | Linux | Ours | Verdict |
|---|---|---|---|
| GEM caching | `i915_gem_domain.c`, `i915_gem_object.c`, `gen8_pte_encode`, `LEGACY_CACHELEVEL` | `Drivers.IntelCacheRules` | same |
| GTT map of a snooped object | `vm_fault_gtt` (EFAULT without an LLC) | `Drivers.IntelGemDomains` | fixed |
| MMAP_OFFSET FIXED | `__assign_mmap_offset` after the lookup | `Drivers.IntelGemDomains` | fixed |
| CLFLUSH ranges | `drm_clflush_virt_range` (fence before and after) | `Drivers.IntelCacheFlush` | fixed |
| CSB parse, ELSP order, reset | `gen8_csb_parse`, `write_desc`, `reset_csb_pointers` | `Drivers.IntelContextStatus`, `Drivers.IntelExeclistPorts`, `Drivers.IntelEngines` | same |
| CSB barriers | `process_csb`'s `rmb()` and the entries' CLFLUSH, the reset's flush | `Drivers.IntelExeclistPorts`, `Drivers.IntelEngines` | fixed |
| Tail that cannot move | `execlists_update_context` (`CTX_DESC_FORCE_RESTORE`, `wmb()`) | `Drivers.IntelExeclistPorts` | fixed |
| Indirect context batch | `gen9_init_indirectctx_bb` | `Drivers.IntelGen9ContextBatch` | same |
| Golden render state | `gen9_renderstate.c`, `render_state_setup` | `Drivers.IntelGen9RenderState` | same (script) |
| Topology, RPCS, timestamp | `gen9_sseu_info_init`, `intel_sseu_make_rpcs`, `gen9_read_clock_frequency` | `Drivers.IntelGtTopology` | same |
| Watermark levels, latencies | `skl_compute_plane_wm`, `adjust_wm_latency` | `Drivers.IntelGen9Watermarks` | same |
| DDB, cursor, linetime | `skl_crtc_allocate_ddb`, `skl_crtc_allocate_plane_ddb` | `Drivers.IntelGen9Ddb` | same |
| Prefill in the vblank | `skl_wm_check_vblank`, `skl_prefill.c` | `Drivers.IntelGen9Prefill` | was missing: added |
| HDMI infoframes, GCP, scrambling, TMDS limits | `intel_hdmi.c`, `drm_hdmi_avi_infoframe_*`, `hdmi_*_pack` | `Drivers.IntelHdmiPlan`, `Drivers.HdmiInfoframes` | same |
| EDID CTA blocks | `drm_parse_cea_ext` | `Drivers.EdidCta` | Y420CMDB was missing: added |
| BXT backlight | `bxt_setup_backlight`, `bxt_enable/disable_backlight`, `scale` | `Drivers.IntelGen9Backlight*` | same |
| DMC loader | `intel_dmc.c` (headers, MMIO ranges, sizes) | `Drivers.IntelDmcFirmware`, `Drivers.IntelDmc` | same |
| Display audio | `hsw_audio_codec_enable/disable`, `intel_audio_min_cdclk`, the N tables | `Drivers.IntelAudio`, `Drivers.IntelAudioPorts` | same |
| Readout | `hsw_enabled_transcoders`, `hsw_get_transcoder_state` | `Drivers.IntelDisplayReadout` | same |
| Takeover sanitize | `intel_sanitize_crtc` (planes but the primary, background colour) | `Drivers.IntelGen9Sanitize` | was missing: added |
| GETPARAM | `i915_getparam_ioctl` | `Drivers.IntelFixedParameters`, `Drivers.IntelQueryIoctls` | fixed |
| Execbuffer checks | `i915_gem_check_execbuffer`, `eb_validate_vma`, `eb_add_vma`, SECURE | `Drivers.IntelExecChecks`, `Drivers.IntelExecbuffer` | fixed |
| Context parameters | `set_proto_ctx_param`, `ctx_setparam`, `validate_priority`, `set_sseu` | `Drivers.IntelContextIoctls` | fixed |
| GT resume, panel and backlight restore, hotplug re-arm | `intel_gt_resume`, `i915_ggtt_resume`, `intel_pps_encoder_reset`, `bxt_hpd_detection_setup` | `Drivers.IntelGtResume`, `Drivers.IntelSuspend`, `Drivers.IntelGen9Suspend`, `Drivers.IntelGen8Interrupts` | same |

Fixed by this comparison: a GTT map of a snooped object without an LLC
is EFAULT; FIXED is refused after the handle's lookup; CLFLUSH ranges
are fenced first; the CSB is read after an `lfence` and its entries
flushed after (and at the reset); the ELSP write follows an `sfence`,
and a context whose tail cannot move is force-restored; the execbuffer
request (illegal flags, cliprects, DR1/DR4, alignment, SECURE, SOL
reset), its objects (unknown flags, NEEDS_GTT, alignment, canonical
offsets, pad) and its batch (written, out of range) are checked, an
object given twice is refused; GETPARAM gives MMAP_GTT_VERSION 5,
PREEMPTION in HAS_SCHEDULER, EOPNOTSUPP for HUC_STATUS before Gen12,
ENODEV for PXP and the old UMS parameters, -EINVAL as the frequency
hint's value, the always-true legacy parameters and the OA timestamp
frequency; context parameters refuse a size on the flags, need the
administrator for a priority above 0 or an unbannable context, need
preemption to stop persisting, give ENODEV for SSEU and refuse RINGSIZE;
the vblank prefill check, the CTA 4:2:0 capability map and the takeover
sanitize were added. The new `I915_PARAM_*` constants are in
`shared/Abi.GraphicsIntel.inc` only (the C headers were not made again:
no C program uses them).

Kept and judged right: relocations refused (Mesa softpins on Gen8 and
later); HAS_USERPTR_PROBE and PERF_REVISION 0 and NUM_FENCES_AVAIL 0
(no userptr, perf or fence registers to offer; Linux says 1, 7 and 32);
HAS_SCHEDULER without SEMAPHORES and BUSY_STATS (none here); the context
SSEU getparam EINVAL; `pad_to_size` checked but not reserved; the
DMC's stepping match by wildcard and no MMIO read-back assert; the
prefill fallback trying level 0 when pcode gave no latencies; the CSB
reset's order (the same values, written in another order); the status
page flushed even when mapped uncached (harmless); the L3 flush scratch
in the indirect batch's object.

Not covered here: the GT workarounds and MOCS tables (the second
comparison's), the mode set's order and PLL programming beyond the
DDB, and anything only the hardware can show: QEMU cannot emulate the
Intel GPU, so these are host-tested or built only.

### Status of Gen9 LP and what is left

Built, host-tested where pure, not yet run on the hardware: platform
recognition, stolen memory, Gen8 interrupts, power wells by reference
with DC5 and DC9, suspend to RAM and resume, the takeover with flips
(and the unscale), the DMC, display audio with CDCLK, hotplug
detection, the eDP panel power sequencer and BXT PWM backlight,
`intel.modeset=on`'s mode setting and hotplug, and the GT (execlists on
all four engines, workarounds, MOCS/PAT, RC6/RPS, the golden render
state, the self tests, GETPARAM). Still to do, in order:

1. On the laptops: boot with `intel.modeset=on`, plug and unplug HDMI
   and DP (USB-C on the Acer if it has DP alt mode through a VBT port),
   check the brightness keys, an HDMI TV (infoframes, audio, limited
   range) and a 4K60 HDMI 2.0 monitor on the Asus (scrambling), suspend
   and resume a few times (the log lines in "Display power wells, DC
   states and suspend"); fix what the hardware says.
2. The GT on the laptops: boot, check the log lines above, then run
   Mesa iris and ANV (glxgears/vkcube-class tests) and fix what the
   hardware says. On the Acer (Apollo Lake, 8086:5A84) every GT self
   test passed and iris made its screen, but OpenGL windows (RetroArch's)
   stayed blank; EGL now refuses a screen whose test clear does not read
   back (intel-graphics.md, "Presenting GPU frames") and its warning says
   what was read. Next: `intel-gpu-check` and the session's log for that
   warning, then `FPOS_EGL_SKIP_DRAW_CHECK=1 gltest` to work on iris's
   3D path (BLORP's clear, the no-LLC staging maps).
3. PSR (DC5 with the panel lit), runtime suspend (DC9 when idle), HDMI
   deep colour, DP link retraining on a short pulse.
