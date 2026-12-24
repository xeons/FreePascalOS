# Trying drivers on a real PC

<!-- summary: The USB image, boot options and logs for real machines -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

## Trying drivers on a real PC

Graphics drivers for real cards (AMD's Navi 22 and Navi 48, Intel's Alder
Lake-P) cannot be tried in QEMU: they are tried by booting the machines
themselves from a USB stick. What helps there: a stick that boots
anywhere and keeps what happened, a boot menu with a way back to the
firmware's framebuffer, options naming which drivers may start, and a
report of the hardware to bring back.

**The USB stick.** `make usb-image` (`scripts/make-usb-image.sh`) writes
`build/amd64/usb.img`: a GPT disk with an EFI system partition (FAT32,
256 MiB, label FPOSBOOT: the loader as `\EFI\BOOT\BOOTX64.EFI`, the
kernel, `boot/usb/menu.txt` as the boot menu, an empty
`\FreePascalOS\reports`) and the system volume of `make system-disk`,
taken out of its image, checked and grown with resize2fs to fill the image
(`USB_IMAGE_MIB`, 7400 MiB: any 8 GB stick), for the boot logs, packages
and whatever is tried there. The image is sparse (about 1.1 GiB of its
7.2 GiB hold data; the release's xz file leaves the empty space out). Firmware finds the
loader by the removable media path, so no boot entry is needed; Secure
Boot must be off, as the loader is not signed. The kernel finds the
system volume by its label on the USB disk (`/disk1p2` behind QEMU's
xHCI) and mounts the ESP like any volume (`/volumes/disk1p1`). docs/Building.md's
"Real hardware" has the steps (dd or an image writer, the
firmware's boot menu).

The stick's menu: start as usual; safe graphics (`gpu=safe`); text mode
with safe graphics; write a hardware report and power off (`mode=report
gpu=safe`); AMD or Intel native graphics only (`gpu.only=`); the kernel
debug shell. Every choice but the report adds `panicreset=0`, so a
panic's message stays on the screen.

**When the stick is not found** ("[init] Waiting up to 30 s for the
system volume"): the first program waits for the system volume. After
`rootwait=SECONDS` (30 by default) without it, it writes what storage it
saw: block devices, volumes with their labels, and every xHCI
controller's ports with what is on them (power, USB 2 or 3, speed ID,
link state, device, drivers, the devices behind hubs). A photograph of
that screen says whether the controller was found, whether its ports
had power, whether the stick's port saw a connection and how far its
device got (docs/architecture/io.md, "xHCI on real controllers" and "USB
hubs"). Then it waits on with no end, as Linux's rootwait does: a stick
that comes later still starts the system, and the boot log on it says
how late it came. Only `rootwait=0` gives up at once ("[init] No system
volume").

**The boot log** (`Io.BootLogFile`). Every boot writes its kernel log to
`/var/log/boot-N.log` on the system volume, N one more than the newest
there; logs older than the last 10 are removed (`bootlog=N` keeps N,
`bootlog=off` none) and `boot-latest.log` is a symbolic link to the new
one (relative, so it works with the volume mounted elsewhere). A system
thread started right after the drivers (`StartBootLogFile`, before the
displays, the network and the self tests) looks for the system volume
every 250 ms until it comes (with no end, as the first program
waits), without choosing it
(`Processes.Paths.LocateSystemVolume`: USB storage comes a moment after
its controller), opens the file, writes everything `Debug.LogRing` kept
from line 1 (`[  UPTIME] TEXT`, a line too long for a ring slot joined
again; a full slot that may still be continued waits for the next round;
lines the ring lost are said), and from then on, every second, what is
new, each time with a `SyncFile` (on ext4 a journal commit).
`FlushBootLogFile` asks for it at once and waits until it is on the
disk: for a driver about to do something that may hang the machine, and
for the shutdown (`Processes.Shutdown` calls `FinishBootLogFile` before
`SyncAllVolumes`). A file is not written past 64 MiB. Nothing is written
after a panic - the disk drivers need interrupts and locks a panic
cannot count on - so the file ends at most a second before it; the
screen (`panicreset=0`) and the network log keep the panic itself. A
system volume on the RAM disk (a network boot) gets no file: it is gone
at the next reset. Under `test-exit` there is no boot log unless
`bootlog=` asks for one. A driver that starts before the system volume
is there (the AMD driver's thread starts with the displays) calls
`WaitForBootLogFile` first, which waits until the file is being written
or the search ended, so its flushes before risky steps are not lost.
The live installer image's system volume writes to memory, so a live
system keeps its logs on the stick's EFI system partition instead:
`\FreePascalOS\logs\boot-N.log` (no `boot-latest.log`: FAT has no
links), readable on any machine. `Io.LiveMedium` lets that partition
(the FAT volume labelled FPOSBOOT on the live medium) past the memory
overlay when a boot log is wanted; the FAT32 free cluster count there
may be stale after a power-off (a hint, which other systems recount).

**The user log.** Beside each `boot-N.log` the same thread writes
`user-N.log`, with the same N and at the same moments (every second,
and at the flushes): what the log service kept - the services' output,
the display server's and the session's among it, and what programs
logged - a line a record, `[  UPTIME] SEVERITY SOURCE[PID]: MESSAGE
{FIELDS}`, the uptime the boot log's (diagnostics.md, "The user log").
So on a live system, whose journals are in memory, the programs' side
of a boot survives a reset or power-off too. Old ones go with their
boot logs.

**The network log** for a machine on the desk: `netlog=ADDRESS` in the
menu or options.txt and `scripts/netlog.py --output FILE` on the other
machine (see "Diagnostics over the network"); it needs an Ethernet card
with a driver (Intel e1000/e1000e, Realtek RTL8168/8125).

**Which graphics drivers start** (`Drivers.GraphicsOptions`). `gpu=safe`:
no native graphics driver, the screen is the framebuffer the firmware's
graphics output left (Drivers.Displays registers it as it is);
`gpu.disable=NAME[,NAME]`: these drivers do not start;
`gpu.only=NAME[,NAME]`: only these. The names are the drivers': `bochs`,
`virtio-gpu`, and those being written, `amdgpu` and `intel`
(`GraphicsDriver*`). `gpu=safe` wins over the others, `gpu.disable` over
`gpu.only`. A driver calls `GraphicsDriverMayStart(Name, Device)` once it
has found a device it would drive and before it touches it; False means
it leaves the device as it was, and the log says why, once per device
(`[graphics] virtio-gpu on 00:03.0 not started: gpu.disable names it`).
The Bochs and virtio GPU drivers do so already, so the options can be
tried in QEMU. `InitializeDisplays` first writes a line with the options
in effect. Each display's driver is in its log line (`..., 16 modes,
driver bochs`) and in the hardware report (`TDisplayAdapter.DriverName`).

**Intel graphics on real hardware** (`Drivers.IntelGpu`,
docs/architecture/intel-graphics.md). On Alder Lake-P (and Raptor Lake-P/U, Alder Lake-N,
Tiger Lake) the driver takes the firmware's display over before the
firmware's framebuffer would be registered: it keeps the mode, the link
and the clocks the firmware set and owns the planes, so the console, the
display server and `kmstest` run on `/dev/dri/card0` (driver name i915)
at the panel's resolution and refresh, with page flips on vblank
interrupts. Its options, besides `gpu.disable=intel`, `gpu.only=intel`
and `gpu=safe`: `intel.display=off` (the driver leaves the GPU alone),
`intel.cursor=off` (no cursor plane: the display server draws the pointer
itself; the cursor plane exists only where the firmware gave the cursor
a DDB share), `intel.gt=off` (no GT identity, no render node), `intel.engines=off`
(the GT identified, its engines not started: execbuffer refused),
`intel.dmc=on` (the display microcontroller's main program loaded; off by
default), `intel.dump=on` (the display registers in the log before
and after the takeover). Each new GT feature can be switched off on its
own to isolate a failure: `intel.selftest=off` (no blit and render batch
self tests), `intel.execlists=single` (one context at a time, no
preemption: the first version's submission), `intel.preempt=off`,
`intel.timeslice=off`, `intel.defaultimage=off` (new contexts start with
restore inhibited), `intel.video=off` (no video engines), `intel.rc6=off`,
`intel.rps=off` (the GT stays at the firmware's frequency),
`intel.forcewake=hold` (the GT never sleeps). `intel.modeset=on` tries
mode changes (off by default: only DP/eDP pipes the firmware lit, within
its link and CDCLK; everything else is refused with its reason logged)
and logs the outputs' DPCD and EDID at boot. The checklist for a laptop:

1. `make gpu-firmware usb-image`, write `build/amd64/usb.img` to a stick,
   boot it (Secure Boot off).
2. Menu choice "Native graphics: Intel only" (`gpu.only=intel
   intel.dump=on`): the boot screen should go on without a flicker or a
   mode change; the console's text then comes through the driver. If
   the screen goes black or stays frozen, wait 30 seconds (the boot log
   is flushed before the first commit), power off and boot "Safe
   graphics".
3. In the log (`/var/log/boot-latest.log` on the stick's system volume,
   or `netlog=`): `[intel] Alder Lake-P (device 0x46a6, ...)`, the stolen
   memory and GGTT sizes, `[intel] VBT version ...` with its outputs,
   `[intel] power wells (...)`, `[intel] pipe A: port A, DP SST x4, 8 bpc,
   1920x1080 ... kHz (the EDID), 144 Hz` and the plane's line, then
   `[graphics] i915: connector 0 shown as a display device` and `[intel]
   1 pipe(s) taken over, vblanks by MSI`. A `[intel] pipe A left to the
   firmware: ...` or `not taking the display over` line says why the
   firmware's framebuffer stayed; `FIFO underrun` and `PLANE_SURFLIVE
   never showed` lines are problems to report.
   The GT, in this order: `[intel] GT: 6 dual subslices ..., 96 EUs,
   timestamps at 19200000 Hz, engines rcs0 bcs0 vcs0 vcs2 vecs0`;
   `[intel] execlists: two ports, preemption, 1 ms timeslices`; a
   `GT page fault left by the firmware` line if the firmware left one;
   per engine `[intel] rcs0: started with execlists, store-dword self
   test passed in N us` and `[intel] rcs0: default context image recorded
   (LRI ..., RING_HEAD ..., CONTEXT_CONTROL ...)` (likewise bcs0, vcs0,
   vcs1, vecs0); `[intel] bcs0: blit (XY_COLOR_BLT, XY_SRC_COPY_BLT in the
   PPGTT) self test passed`; `[intel] rcs0: render batch (PIPE_CONTROL
   post-sync, MI_STORE_DATA_IMM in the PPGTT) self test passed`; `[intel]
   GT power: RC6 on, RPS host-driven: RP0 ... MHz, RP1 ... MHz, RPn ...
   MHz, profile range ...; now ... MHz`; `[intel] GT running: execbuffer
   takes jobs`. A failing step says FAILED with the values it read, the
   engine's registers (HEAD, TAIL, ACTHD, EXECLIST_STATUS, ESR, IPEHR,
   INSTDONE, CSB_PTR...) and any GT page fault (address, engine, type):
   send those lines, then boot again with the option of that step off
   (a store-dword failure: `intel.engines=off`; a default image refusal:
   `intel.defaultimage=off`; hangs after a while: `intel.execlists=single`,
   then `intel.rc6=off intel.forcewake=hold`).
4. `intel-gpu-check` in a terminal (as any user): it checks the node, a
   buffer, store-dword through execbuffer on every engine, a blit, an
   OpenGL ES clear through EGL with iris and a Vulkan clear through ANV,
   one PASS/FAIL line each, and ends with a summary line: send all its
   lines. `gltest` (GL_RENDERER should name Mesa Intel graphics, not
   llvmpipe), `glgears` and `vkcube` (it says it uses ANV) in the desktop
   show the 3D path on screen; `LIBGL_ALWAYS_SOFTWARE=1` and
   `VKCUBE_DRIVER=libvulkan_lvp.so` compare with the software path.
5. Start the desktop (or `kmstest`, `kmstest -s 1:1920x1080`): the
   desktop at the panel's resolution, moving windows without tearing.
   Optionally, with `intel.modeset=on`: the log's `modeset probe` lines
   (reference clock, CDCLK, DPLL clocks, panel power, each output's DPCD
   and EDID), then a lower mode on the panel (`kmstest -s 1:1280x720` or
   the Display settings): it works or logs why it was refused.
6. Optionally suspend (`suspend -t 20`): the log's `[intel] suspend:` and
   `[intel] resume:` lines say whether the GT came back and whether each
   pipe's transcoder ran again (the display's resume is a register replay
   until full modesetting exists: a dark panel after waking is expected
   and worth reporting with those lines).
7. Send back `hwreport`'s folder (with `vbt-*.bin`, `opregion-*.bin`, the
   PCI dump and `kernel.log`), the boot logs and `intel-gpu-check`'s
   output; `tools/IntelGpuTest/data/vbt.bin` is where the VBT goes for
   `make intel-gpu-test`.

**The hardware report** (`hwreport`, `userland/commands/hwreport`;
how to make one: [docs/hardware-reports.md](../hardware-reports.md)).
`hwreport` (as root: `su -c hwreport`) writes a folder on the boot volume
- the FAT volume with `FreePascalOS/kernel.elf`, on the system volume's
disk if there are several -
`FreePascalOS/reports/report-YYYYMMDD-HHNNSS-MACHINE/` (MACHINE: SMBIOS
type 1's maker and product, letters and digits with `-` between, at most
48 characters - only the maker's first word when both make more than 40 -
`HardwareReport.Writer.MachineFolderText`; `-2`, `-3` after
it when the name is taken, so a report never overwrites another and one
stick collects several machines' reports; `-o DIRECTORY` elsewhere;
`/var/log/hwreport` without a boot volume) with `report.txt` and the
files it names. `report.txt` starts with the **driver coverage summary**
(`HardwareReport.Coverage`, from libdevices' tree: `/dev/devices` and the
hardware data, the tree `devices report` shows): the counts, then the
devices without a driver, the ones whose driver failed, waits or is
disabled, then every node - PCI functions, USB devices and interfaces,
ACPI devices (`_HID`/`_CID`, those `_STA` shows present), I2C and HID
devices, platform and sub-function nodes (HD Audio codecs), class
devices - with its ids, its driver and its state, problem code and
reason. Then the **index**: every file with its size and what it is, the
total, and the files left out for room. Then the sections:

- the system, the kernel options, the machine from SMBIOS (firmware
  vendor, version and date; system and board maker, product, version;
  `smbios-entry.bin`, `smbios.bin`), the processor (CPUID signature or
  MIDR_EL1), the firmware's memory map;
- the display path: the graphics options, the firmware's framebuffer (GOP
  mode, pitch, pixel format, address and the PCI BAR holding it), each
  display with its driver, mode, framebuffer and size, and every EDID
  (the firmware's, the displays') decoded (maker, product, timings,
  name, range) and saved (`edid-*.bin`);
- each graphics device's video BIOS: its expansion ROM where the firmware
  gave it an address (`vbios-rom-BUS-DEV.FN.rom`, its images listed:
  IDs, x86 or EFI code, length; ATOMBIOS or VBT signatures) and an Intel
  device's OpRegion (`opregion-*.bin`: version, mailboxes) with its VBT
  (`vbt-*.bin`, from mailbox 4 or OpRegion 2.0's separate block);
- each AMD GPU (`HardwareReport.AmdGpu`): its IP discovery binary
  (`amdgpu-discovery-BUS-DEV.FN.bin`, the chip's blocks, versions and
  register bases, which the kernel reads out of VRAM through the
  register window `MM_INDEX`/`MM_DATA`) and the registers the AMD
  driver's first stage reads (`amdgpu-registers-BUS-DEV.FN.txt`, also in
  report.txt: memory size, the PSP's mailboxes, VRAM's place, the display
  pipes the GOP lit; docs/architecture/amd-graphics.md);
- every ACPI table saved as `acpi/SIGNATURE[N].dat` (acpidump's names,
  for `iasl -d`), listed with its revision and makers' IDs; the VFCT's
  AMD video BIOS images saved as `vbios-vfct-*.rom`; the names graphics
  drivers look for in the DSDT and SSDTs (ATRM, `_ROM`, ATIF, ATPX,
  ATCS, OPRG, IGDS, GFX0, PEG0);
- every PCI function: address, vendor and device (named for common
  vendors), revision, class, subsystem, command, status and interrupt,
  BARs (address, measured size, 32 or 64 bits, prefetchable), the
  expansion ROM, a bridge's buses and windows, the capabilities (power
  management states, MSI and MSI-X vectors, PCI Express version, port
  type, payload sizes, link speed and width supported and in use, ASPM,
  the extended capabilities with each resizable BAR's sizes) and the
  configuration space as a hex dump; a graphics device also gets its
  chip family by device ID and whether the firmware files of
  `scripts/gpu-firmware.list` for it are in `/lib/firmware`;
- the platform devices (ACPI or device tree) with their properties and
  resources: memory, I/O, interrupts, and the I2C, SPI and GPIO
  connections of the ACPI `_CRS` (`DescribePlatformResources`);
- USB (`HardwareReport.Usb`, `HardwareReport.UsbText`): the tree per
  controller (root ports, hubs, ports, ids, class, speed, the
  interfaces' drivers) and per device `usb/usb-PLACE.txt` laid out as
  `lsusb -v` (device, every configuration, interfaces and alternate
  settings, endpoints, interface associations, HID and SuperSpeed
  companion descriptors, other class descriptors in hex, BOS
  capabilities, the hub descriptor, the strings) and `usb/usb-PLACE.bin`
  (the descriptors as sent: device, configurations, BOS, hub). The
  configuration the kernel kept is read from the hardware data; the
  others, BOS, the hub descriptor, the strings and HID report
  descriptors are asked of the device now (`HardwareDataUsbDescriptor`:
  GET_DESCRIPTOR only, `Drivers.UsbReport.ReadUsbDescriptorNow`, under
  the controller's port lock and the device's transfer lock, timed out
  like any control transfer). Mass storage devices are not asked: the
  report is being written to one;
- HD Audio (`HardwareReport.HdAudio`, `HardwareReport.CodecText`): every
  codec dumped by the kernel now (`HardwareDataHdAudioCodec`,
  `Drivers.HdAudio.CodecDump`: only "get" verbs and parameters, under the
  controller's command lock; a Realtek codec's 128 processing
  coefficients through node 20h, the index put back) and laid out as
  Linux's `/proc/asound/card*/codec#*` in `hdaudio/codec-SEG-BB-DD.F-ADDR.txt`
  (ids, the function group's PCM, amplifiers, power and GPIOs; per node
  its type and capabilities, amplifier capabilities and values,
  converter stream and format, pin capabilities, default configuration
  decoded, pin control, EAPD, sense, an HDMI or DP pin's ELD, power
  states, connections with the selected one starred), the answers in
  `.bin`;
- input devices: each HID report descriptor (USB HID interfaces, I2C HID
  devices) saved in `hid/` (`.bin`, and `.txt` decoded item by item,
  `HardwareReport.HidText`) with what it is (keyboard, mouse or pointer,
  touchpad, touchscreen, pen, consumer or system control, sensor,
  vendor-defined; report ids; a contact count maximum), an I2C HID
  device's HID descriptor decoded, and the tree's input devices;
- storage (`HardwareReport.DriverRecords`): what the drivers kept when
  they started (`Io.DriverRecords`, `HardwareDataDriverRecord`): an NVMe
  controller's and namespaces' identify data, a SATA disk's or ATAPI
  drive's IDENTIFY, an SD card's CID, CSD and SCR, decoded (model,
  serial, firmware, size) and saved in `storage/`; the firmware files
  drivers asked for, found (with their size) or missing;
- Wi-Fi and Bluetooth chips (ids, driver, firmware), Thunderbolt and USB4,
  the TPM (ACPI TPM2 or TCPA table, TPM devices), batteries, AC adapters
  and the embedded controller (with SMBIOS's portable battery), the
  SMBus controllers (nothing probes the SMBus: no SMBus device is
  listed, and no write is made to it), and the class devices (hardware
  monitors, thermal zones, power supplies...) with their attributes;
- `devices.txt` and `devices.json`: the device tree as `devices report`
  writes it, identifiers kept;
- the boot logs of the 5 boots before (`boot-logs/`: after a boot that
  hung, the next one's report brings its log; of a log over 2 MiB its
  last 2 MiB) and this boot's kernel log (also `kernel.log`).

Each section is in a `try` of its own (`HardwareReport.Run.WritePart`): a
section that fails is noted under "What could not be found out" and the
report goes on.

**Room on the stick.** The stick's FAT partition is 256 MiB and holds the
boot files too (about 10 MiB). A report in QEMU is about 0.5 MiB; on a
laptop, with its ACPI tables, video BIOS images and boot logs, a few
MiB. A report keeps to a budget (`HardwareReport.Destination.ReportBudget`):
48 MiB, or the volume's free space less 4 MiB when that is smaller, of
which 2 MiB are kept for `report.txt`; no single file over 8 MiB. A file
that does not fit is not written and named in the index ("Not
written"); `report.txt` then starts with a note that room ran out, and
the screen says so. At the end the screen shows where the report went,
its size and the room left for more.

**Time limit.** With `--power-off` (or `--time-limit=SECONDS`) a thread
waits 300 seconds: if the report is not done by then (a device that
hangs a query), it writes what the report has so far into `report.txt`
with a note of where it stopped, and powers the machine off.

With `--power-off` it turns the machine off 20 seconds after writing; the
boot mode `report` (the `hwreport` service, `modes = report`) runs it so,
and nothing else starts. `--no-rom` leaves the expansion ROMs alone,
`--no-amdgpu` the AMD GPUs' registers. `make hwreport-qemu-test`
(`scripts/test-hwreport.py`) boots a stick image in QEMU in `mode=report`
twice, the second time with the stick nearly full, and checks the
folders, the files, the power off and the note.

It reads everything through one system call, `CallReadHardwareData`
(277; `Abi.HardwareData.inc`; `Sys.HardwareData` in libsystem): (Kind,
Index, Buffer, Capacity, Offset) copies part of one item and returns its
whole size, `ErrorNotFound` past the end of a list
(`Processes.HardwareDataCalls`). The kinds and where they come from: the
kernel log lines (`Debug.LogRing`), the PCI functions with their 256 or
4096 bytes of configuration space and their BAR and ROM sizes, the
expansion ROMs, Intel's OpRegion, the ACPI tables (the root table's,
then the DSDT and FACS the FADT points at: `Firmware.ReportTables`), the
SMBIOS entry point and table, the memory map regions and the firmware's
framebuffer (`Firmware.BootFacts` keeps them, and the SMBIOS address the
loader now passes - boot information version 7 - before the boot data
pages go back), and the displays
(`Drivers.DisplayDevice.DescribeDisplay`), and an AMD GPU's discovery
binary and register text (`AmdGpu.Report`: the register BAR mapped for
the reading, the binary read once per function and kept, so reading it in
pieces is consistent), the live codec dumps and USB descriptors (read
whole in one call: they are made at each read), and the drivers'
records. The kernel log, the memory map, the firmware's framebuffer and
the displays anyone may read; the rest root only.

Nothing is changed by reading. A BAR's size is found by writing ones to
it with the device's decoding off, which would make a framebuffer in use
vanish for a moment, so `Io.PciSizes` measures every function's BARs and
ROM once, right after the buses are scanned and before any driver starts
(as Linux does at boot). An expansion ROM (`Io.PciExpansionRom`) is read
only when the firmware gave it an address and the function decodes
memory: its enable bit is set for the copy (32-bit reads through an
uncached mapping) and the BAR written back. An address that is the BAR's
own size mask (what firmware that sized but did not assign it leaves:
FFFC0000h, the system firmware's flash) or that touches anything in the
memory map counts as none. On UEFI machines an AMD card's ROM usually
has no address; its video BIOS is the VFCT's. The OpRegion
(`Io.GraphicsOpRegion`, Intel display devices only) is read at the
address in ASLS (configuration offset FCh) only if the memory map calls
it reserved or ACPI memory and it starts with "IntelGraphicsMem"; a VBT
that RVDA and RVDS place outside it follows its 8 KiB.

**Graphics firmware.** The AMD and Intel drivers being written load
firmware into the cards: `scripts/gpu-firmware.list` names
linux-firmware's files for them, as the Linux drivers request them -
Navi 22's `amdgpu/navy_flounder_*` (CP, RLC, SDMA 5.2, PSP 11, SMU 11,
DMCUB, VCN 3.0), Navi 48's `gc_12_0_1_*`, `psp_14_0_3_*`, `sdma_7_0_1*`,
`smu_14_0_3*`, `dcn_4_0_1_dmcub*`, `vcn_5_0_0*`, and Alder Lake-P's (and
Tiger Lake's) `i915/adlp_dmc*`, `adlp_guc_*`, `tgl_huc*`, `tgl_dmc*`,
`tgl_guc_*`. They are never in this repository: `make gpu-firmware`
(`scripts/fetch-gpu-firmware.sh`) makes a shallow, sparse clone of
linux-firmware's official repository in
`~/Downloads/sources/linux-firmware` with only those files, their
licences and WHENCE, and `make system-disk` (amd64 only;
`LINUX_FIRMWARE=` names another download or, empty, none) copies them
unmodified into `/lib/firmware` with `LICENSE.amdgpu`, `LICENSE.i915`
and a `WHENCE.gpu` naming the commit they came from, skipping all of it
without a word when the download is not there. Drivers load them with
`Io.Firmware`'s `ReadFirmwareFile`.

**Touchpads on I2C** (docs/architecture/touchpad.md). A laptop's
touchpad on an AMD DesignWare or Intel LPSS I2C bus says how far it got in the boot
log, step by step:

    [gpio] AMD GPIO controller \_SB.GPIO at 0xfed81500: 184 pins, interrupt 7 connected ...
    [i2c] DesignWare controller \_SB.I2CA (AMDI0010) at 0xfedc2000: registered ...
    [i2c-hid] \_SB.I2CA.TPAD (PIXA3854): on \_SB.I2CA at address 0x2c, 400000 Hz
    [i2c] DesignWare controller \_SB.I2CA at 0xfedc2000: version 0x..., clock 150 MHz, FIFOs 32/32, ..., HCNT ... LCNT ... (firmware), ...
    [i2c-hid] ...: HID descriptor at 0x0020: device 093a:0274 ..., report descriptor N bytes ...
    [gpio] pin N: level, active low, debounce ... us, register 0x... -> 0x...
    [i2c-hid] ...: attention on GPIO pin N (level)
    [i2c-hid] report descriptor (N bytes): 05 0d 09 05 ...
    [touchpad] ...: precision touchpad 110 x 69 mm, X 0-..., Y 0-..., report 3 with 2 fingers (5 contacts at most, hybrid reports), clickpad, confidence
    [touchpad] ...: input mode set to multi-touch (feature report N)
    [i2c-hid] input (N bytes): ...

On an Intel laptop (the MSI Raider GE76 12UE: Alder Lake-P, an ELAN
04F3:30AA on LPSS I2C #0, its line GPIO 332) the same steps read:

    [gpio] Intel GPIO controller \_SB_.GPI0 (INTC1055, Tiger Lake-LP / Alder Lake-P): 4 communities, GPIO numbers 0-359, interrupt 14 connected
    [gpio]   community 2 at 0x...: pads 171-259 in 5 groups, revision 0x..., pad registers at 0x... every 16 bytes
    [i2c] Intel LPSS I2C 00:15.0 (8086:51e8, Alder Lake-P) at 0x4017200000: clock 133 MHz, ..., ACPI companion \_SB_.PC00.I2C0: registered ...
    [i2c-hid] \_SB_.PC00.I2C0.TPD0 (MSNB0001): on \_SB.PC00.I2C0 at address 0x.., ... Hz
    [i2c] Intel LPSS \_SB_.PC00.I2C0: D0 -> D0, resets 0x... -> 0x7, remap 0x4017200000, ...
    [i2c] Intel LPSS 00:15.0: interrupt by its PCI line (_PRT)
    [i2c] DesignWare controller \_SB_.PC00.I2C0 at 0x4017200000: version 0x..., clock 133 MHz, ..., interrupt N
    [i2c-hid] ...: HID descriptor at 0x....: device 04f3:30aa ...
    [gpio] GPIO 332 = GPP_E12 (pad 238, community 2 pad 67): level, active low; owner host, GPIO driver mode, unlocked
    [gpio]   PADCFG0 0x... (mode 0, ...) -> PADCFG0 0x... (mode 0, level, inverted, ...), PADCFG1 0x...: connected
    [i2c-hid] ...: attention on GPIO pin 332 (level)
    [i2c-hid] ...: ELAN: not powered on again after the reset (Linux's i2c-hid quirk)
    [i2c-hid] ...: the first attention interrupt came: the line works

A missing piece says why: no `Intel LPSS I2C` line (the id is not in
`Drivers.IntelLpssPlatforms`), `NO ACPI companion` (no `_ADR` match),
`NOT usable` (the function reads all ones or is no I2C one), `GPIO ... is
in no group`, `REFUSED: ... ACPI mode` or `... another agent owns the
pad` (the touchpad is then polled every 10 ms), or `attention 0/s`
in the ten-second line with reports coming (the line's
interrupt does not arrive).

The display server adds `touchpad 1: 110 x 69 mm, clickpad, ...` at the
first frame. A line with FAILED says which step stopped and the I2C
result (no answer: wrong address or the device unpowered; timed out:
the bus or its clock); the report descriptor's bytes are enough to
rebuild the device's layout in `tools/TouchpadTest`.
