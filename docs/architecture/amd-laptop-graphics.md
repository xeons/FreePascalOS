# AMD graphics on laptops

<!-- summary: The AMD driver on hybrid laptops: stage 0, the PCI path and ACPI power, Phoenix's display -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md). The driver itself is in
[docs/architecture/amd-graphics.md](amd-graphics.md).

## Two GPUs: what can stop the machine

The Framework Laptop 16 has two AMD GPUs: Phoenix's integrated Radeon
780M (1002:15BF, GC 11.0.1, DCN 3.1.4, MMHUB 3.0.1, PSP/SMU 13.0.4) on
the processor's own bus, which drives the eDP panel and shows the
GOP's framebuffer, and an RX 7700S (1002:7480, Navi 33) on an expansion
bay module, behind a root port (00:01.1) and the Navi switch's upstream
and downstream ports (01:00.0, 02:00.0), which drives no display.

With the AMD driver's stage 1 the default, the laptop turned itself off
during the boot, with no log, while `gpu=safe` (no native driver) went
on. Stage 1 was the only difference: on the RX 7700S it sized the BARs
by writing them (memory decoding off for a moment), mapped them,
enabled the ROM BAR and read the expansion ROM (a laptop's discrete GPU
has no ROM chip: its video BIOS is in the system firmware, ATRM/VFCT),
read the PSP's mailbox, RCC_CONFIG_MEMSIZE, the discovery table through
MM_INDEX/MM_DATA and every display pipe's HUBP registers, power-gated
ones too. A read the GPU does not complete (a function in D3cold, a
power-gated block, a ROM decode with nothing behind it) ends in a PCIe
completion timeout; AMD platforms escalate an uncorrected error to a
sync flood, which resets or turns the machine off at once, before the
boot log is written. Which of the reads it was is not known (no log
reached the disk); the driver now avoids all of them unless asked and
checks each first.

## Stage 0 and what stage 1 checks first

`amdgpu.stage` now defaults to 0 (`AmdStageIdentify`,
`AmdGpu.Probe`): configuration space and ACPI only, no register of any
AMD GPU is read on a boot that did not ask. Stage 0 logs:

- the BARs as the firmware assigned them, their sizes those measured
  at start (`Io.PciSizes.ReadRecordedPciBar`: nothing is written, so a
  GPU never stops decoding while the console is on it);
- the path from the root port down (`AmdGpu.PciPath`): each bridge
  above the GPU (found by its secondary bus), from the root port down,
  with its power state, memory decoding, link (width, speed, and for a
  port that reports it whether the data link layer is active) and
  windows (`AmdGpu.BusPath`, pure: decoded and checked against BAR 5),
  then the GPU's own power state and command register. A bridge that
  reads all ones, is not in D0, has its link down or does not forward
  the register BAR makes the GPU unreachable: it is left alone. A GPU
  not in D0 behind an open path is "powered down";
- what ACPI offers for it (`AmdGpu.PlatformPower`): the GPU's node,
  `_PR0`/`_PR3`, `_PS0`/`_PS3`, ATPX, ATRM, ATIF, ATCS, the root port's
  power resources, and whether the platform can cut the GPU's power
  (`_PR3` or ATPX: runtime D3cold);
- where the console is (in this GPU's VRAM aperture or not).

With `amdgpu.stage=1` or more the bring-up thread then waits (at most
30 s, `Io.BootLogFile.WaitForBootLogFile`) until the boot log file is
being written, so that `FlushBootLogFile` before every risky step
(`AmdAnnounceStep`) really puts the log on the disk; a powered-down GPU
is powered up (`PowerUpAmdGpu`: `_PR0`'s resources `_ON`, `_PS0`, 100
ms, PMCSR to D0, 10 ms, the BARs and command register restored if the
function lost them, then checked again); then the registers are mapped
(memory decoding turned on only if it was off) and stage 1 runs, its
steps announced: the video BIOS, the first register reads and
discovery, the memory hub and the pipes.

In stage 1 now:

- the video BIOS comes from the VFCT, then ACPI's ATRM (4 KiB a call,
  up to 256 KiB, `ReadAmdAtrmBios`), and the ROM BAR only on the GPU
  that shows the console (or with `amdgpu.rombar=on`);
- HUBP registers are read only for pipes whose timing generator is on;
- a GPU the firmware did not post (`AsicInitDone`) is posted at stage 4
  through the AtomBIOS interpreter (`AmdGpu.AsicInit`) before the PSP is
  started, and the PSP is left alone if that fails;
- the hardware report (`AmdGpu.Report`) uses the recorded BARs too and
  reads no register of a GPU whose path is not open or that is not in
  D0.

What the log looked like before a power-off is what stage 0 makes
visible; on the live installer image the log is in the RAM overlay and
lost at the reset (TODO.md).

## Phoenix (RDNA3 integrated)

`AmdGenerationRdna3Apu` (`AmdGpu.ChipFamilies`): Phoenix (15BF, GC
11.0.1), Phoenix 2 (15C8, GC 11.0.4) and Hawk Point (1900, 1901), named
by their PCI id and confirmed by IP discovery (a mismatch is refused).
An integrated GPU's discovery table is read the same way (Linux's
`amdgpu_discovery_read_binary_from_mem`: the carve-out's top via
RCC_CONFIG_MEMSIZE and MM_INDEX). Its registers: MMHUB 3.0.1 (Phoenix)
or 3.3.x (Phoenix 2, Hawk Point) for VRAM's place
(`AmdGpu.VramLocation`), DCN 3.1.4's OTG/HUBP and DMCUB registers
(`AmdGpu.DisplayRegisters`, generated lists `dcn314.list`,
`mmhub301.list`, `mmhub330.list`); stage 1 logs whether DMCUB runs and
its boot status. Firmware names (`AmdGpu.FirmwareNames`):
`dcn_3_1_4_dmcub.bin`, `psp_13_0_4_toc.bin`, GC 11.0.1's, SDMA 6.0.1,
VCN 4.0.2; no secure OS or SMU file (the processor's PSP and SMU run
them). `scripts/gpu-firmware.list` fetches them.

The bus interface, interrupts, PSP, SMU and memory stages (2 to 6)
belong to the platform on an integrated GPU and are not run.

**VRAM is the carve-out.** An integrated GPU's "VRAM" is memory the
firmware set aside; MMHUB's MC_VM_FB_OFFSET says where it is physically
(MMHUB 3.0.1 on Phoenix), and the driver reaches it there
(`VramCpuPhysical`, as Linux's `gmc.aper_base` on x86 APUs), not
through BAR 0: the VRAM window, KMS buffers and the console's place
(`AmdVramOffsetOf`: through BAR 0 or the carve-out) all use it.

**The sinks.** The display stage first asks each of DCN 3.1.4's five
AUX engines (`AmdGpu.DisplayAux`, translated from DC's `dce_aux.c`:
the arbiter taken for software unless DMCUB holds it, the request's
bytes into the engine's buffer, deferred replies sent again) for the
DPCD's receiver capabilities (`AmdGpu.Panel`); an engine that answers
has a sink, whose EDID is read over I2C over AUX. A sink whose
`EDP_CONFIGURATION_CAP` is set is the panel; its eDP registers (700h)
say whether its backlight is set through the DPCD (eDP 1.4's 720h-723h:
`SetAmdPanelBrightness`) or by the PWM pin, which on DCN 3.1 only
DMCUB drives. The log says each sink's DPCD revision, lanes, rate,
EDID size and backlight control. The AUX messages and the DPCD's
layouts are pure (`AmdGpu.DpMessages`).

**DMCUB.** On DCN 3.1 the panel's power sequencing, its PWM backlight
(ABM) and PSR belong to DMCUB, the display's microcontroller. When the
firmware left it running (`DMCUB_CNTL` enabled, `DMCUB_SCRATCH0`'s boot
status saying the firmware and its mailbox are ready), `AmdGpu.Dmcub`
finds its command ring, inbox 1: DMCUB sees it at
`INBOX1_BASE_ADDRESS` inside memory window 4, whose offset registers
give its MC address; inside the carve-out the processor maps it. A
command is 64 bytes (`AmdGpu.DmcubCommands`: header and payload, pure)
written at the write pointer; `INBOX1_WPTR` starts it and the read
pointer catching up says DMCUB took it. `SetAmdPanelBrightness` uses
ABM's `SET_BACKLIGHT` for a panel whose backlight is not the DPCD's.

**USB-C paths.** The encoder caps record in the VBIOS says which paths
are USB-C. For each one, DMCUB's TRANSMITTER_QUERY_DP_ALT says whether
its PHY is in DP alternate mode and whether it has two lanes or four
(`AmdGpu.UsbcPorts`, from `dcn31_dio_link_encoder.c`). The display
stage logs the answers ("USB-C display paths"). See
[usb-typec-displayport.md](usb-typec-displayport.md), "AMD: DCN 3.1's
USB-C paths".

**KMS.** The display stage takes the pipes the GOP lit as on a
discrete card (`AmdGpu.Kms`: surface flips on the lit pipe, DMCUB left
as the firmware started it), after checking that the console is where
a lit pipe scans out (`ConsoleMatchesPipes`). A pipe whose size is a
sink's EDID's preferred mode gets that sink's connector: eDP or
DisplayPort, its EDID (programs see the panel's name and size) and the
EDID's exact timing when it is what the timing generator runs. The
menu's "AMD graphics: the firmware's display as KMS" (`gpu.only=amdgpu
amdgpu.stage=7`) tries it.

Not done (TODO.md): loading DMCUB when the firmware did not (its
firmware through PSP 13.0.4, the windows set up; then panel power
sequencing and PSR commands), the display clocks through SMU 13.0.4's messages,
eDP and DP link training and mode setting (OTG, OPTC, DPP, MPC, OPP,
DIO, DCCG programming) for other modes than the firmware's, USB-C
DisplayPort outputs the firmware did not light, a system brightness
path (none exists yet: no backlight device or keys), posting an
unposted discrete GPU.

## Tests

`make amdgpu-logic-test`: Phoenix's ids, generation, discovery
classification, DCN 3.1.4 and MMHUB 3.0.1/3.3 registers, a carve-out's
location, Phoenix's firmware names and linux-firmware's Phoenix files'
headers; `BusPathTests`: the RX 7700S path's bridge windows (32-bit,
64-bit prefetchable, closed), forwarding, power states, link states, a
missing function; `DisplayPortTests`: AUX requests and replies, an eDP
1.4 panel's and a DisplayPort monitor's capabilities, the backlight's.
