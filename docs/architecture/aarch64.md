# The AArch64 port

<!-- summary: ARM64 boot, discovery, memory, exceptions, device tree, Raspberry Pi 4 and 5 -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

## The AArch64 port

The target is the **Raspberry Pi 4** (and the Pi 400 and the Compute
Module 4) booting the community UEFI firmware (the EDK2 "RPi4 UEFI"
port, run in ACPI mode): it offers UEFI boot services, a GOP framebuffer,
ACPI tables, PSCI (ARM Trusted Firmware), a GIC-400 (GICv2), the ARM
generic timer, the PL011 UART0 and the mini UART. That firmware does not
run in QEMU, so development uses `qemu-system-aarch64 -machine
virt,gic-version=2 -cpu cortex-a72` with the edk2 AArch64 firmware
(`scripts/run-qemu-arm64.sh`, `make run ARCH=arm64`): the same processor,
GIC version, UART and UEFI/ACPI boot path. Nothing about either machine
is built in: every address comes from the firmware, so one image runs on
both.

```
make toolchain ARCH=arm64    # build/toolchain/ppcrossa64 from the FPC sources
make ARCH=arm64              # build/arm64/esp: BOOTAA64.EFI and kernel.elf
make ARCH=arm64 userland system-disk   # build/arm64/system-disk.img
make run ARCH=arm64          # QEMU virt with the system disk, serial on the terminal
make arm64-test              # boot (with an SD card, GICv2 and GICv3), coretest (GICv2 and GICv3), panic trace and session tests
```

`make test` runs the boot tests, the GICv2 coretest and the panic trace
test too when `scripts/arm64-test-requirements.sh` finds
qemu-system-aarch64, the edk2 AArch64 firmware, the cross compiler and
the AArch64 binutils, and says what is missing otherwise.

What runs today: the loader, the kernel on every processor, the drivers
that are bus generic (virtio block and network, NVMe, AHCI with disks and
optical drives, xHCI with USB keyboards, pointers, storage and audio, SD
cards on SDHCI, e1000/e1000e, HD Audio, on PCIe with message interrupts;
AC'97 on a PCI interrupt line with its I/O ports through the root
bridge's window), the ACPI platform devices, the
file systems, the network stack, every kernel self test, and all of
user mode: the runtime library, every library and program, the service
manager, shells on the serial console, coretest
(`scripts/test-qemu-arm64-user.sh`), and the graphical session on the
GOP framebuffer (QEMU's ramfb) with a USB keyboard and tablet
(`scripts/test-arm64-session.py`: the desktop comes up, a double click
opens a terminal, typed commands run). The Raspberry Pi 4's own devices
have drivers (xHCI as a platform device, EMMC2, the VideoCore mailbox,
GENET) that cannot run in QEMU; see "Trying it on a Raspberry Pi 4".
On QEMU's virt machine the kernel numbers its virtio disks before the
AHCI ones, so the boot volume (a virtio disk: edk2's ArmVirt firmware
cannot boot from AHCI) is disk0 as on x86-64.

### Boot path

1. The firmware runs `\EFI\BOOT\BOOTAA64.EFI`, at EL1 (QEMU) or EL2 (the
   Pi's firmware). `LoaderEntry.s` relocates the image for the address
   it was loaded at and calls `EfiMain`.
2. The loader does what it does on x86-64 (framebuffer, RSDP, kernel
   image, boot stack, memory map) and builds two translation table
   roots (`Loader.Arch.PageTables`):
   - the kernel's (TTBR1_EL1, kept by the kernel): the physical memory
     window over every range of real memory in the UEFI memory map
     (normal write-back), the framebuffer (normal non-cacheable) and the
     UART the ACPI SPCR names (device-nGnRE), and the kernel image at its
     linked address with per-segment permissions (text read-only and
     executable, the rest execute-never);
   - an identity mapping of real memory (TTBR0_EL1) for the hand-off.
   Ranges get 2 MiB blocks where they cover a whole block and 4 KiB pages
   at their edges, so nothing beyond memory is mapped as memory.
3. After ExitBootServices the loader cleans everything the kernel reads
   first (its own memory types: kernel image, boot data, tables) and the
   hand-off code to the point of coherency, then `LoaderHandoff.s`:
   masks interrupts; at EL2 turns the firmware's EL2 translation off,
   sets EL1 up to run AArch64 untrapped (HCR_EL2.RW, counter and timer
   access, no FP traps) and drops to EL1; turns the firmware's EL1
   translation off; loads MAIR_EL1, TCR_EL1 (48-bit halves, 4 KiB
   granules, the processor's own physical address size), both roots and
   CPACR_EL1 (FP/SIMD untrapped); turns translation and caches on; and
   jumps to the kernel with X0 = the boot information, SP = the boot
   stack.
4. `ArchKernelEntry` (`KernelEntry.s`) keeps the boot information for the
   HAL, points VBAR_EL1 at the vector table and continues in
   `KernelEntryPoint`, the same as on x86-64.

### Discovery

| What                         | Where from                                         |
|------------------------------|----------------------------------------------------|
| RAM                          | the UEFI memory map                                |
| framebuffer                  | UEFI GOP                                           |
| serial console               | ACPI SPCR (PL011, SBSA UART, BCM2835 mini UART, 16550 with 32-bit registers) |
| GIC distributor, CPU interface, GICv2m frame | ACPI MADT (GICD, GICC, MSI frame entries) |
| GICv3 redistributors, ITS    | ACPI MADT (GICR entries, else each GICC's redistributor address; ITS entries) |
| PCI I/O port window          | the root bridge's `_CRS` (its I/O range's translation offset) |
| real-time clock              | QEMU virt's PL031 at its fixed address (checked by its PrimeCell ids; the tables do not list it), else the firmware's GetTime |
| processors                   | ACPI MADT GICC entries (MPIDR affinity)            |
| timer interrupt              | ACPI GTDT (the virtual timer's PPI)                |
| PSCI and its conduit         | ACPI FADT ARM boot flags (HVC under QEMU, SMC on the Pi) |
| PCIe configuration space     | ACPI MCFG (ECAM), as on x86-64                     |
| PCI interrupt lines          | DSDT `_PRT`, as on x86-64                          |
| platform devices             | DSDT devices: `_HID`, `_CRS`, `_CCA`, `_DMA`, `_DSD` |
| watchdog (Pi)                | the VideoCore mailbox's address (the tables have no device for it) |

The HAL reads the tables from its first moments (the serial port before
anything else) through `Hal.FirmwareTables`; they are in memory the
loader mapped into the window. After a native boot there are no tables:
every row comes from the device tree instead (see "Native boot (device
tree)").

### Memory

The same layout as x86-64 (`shared/arm64/Boot.AddressLayout.pas`): user
space below `0000_8000_0000_0000` through TTBR0_EL1, the window at
`FFFF_8000_0000_0000`, the dynamic region at `FFFF_C000_0000_0000` and the
kernel image at `FFFF_FFFF_8000_0000` through TTBR1_EL1. The table format
is shared by the loader and the kernel
(`shared/arm64/Boot.TranslationTableFormat.pas`). MAIR_EL1 holds normal
write-back (index 0), device-nGnRE (1, `MapDeviceMemory`), normal
non-cacheable (2, write-combining: framebuffers) and device-nGnRnE (3).
Unlike x86-64 the window holds no devices: device registers mapped as
normal memory could be read speculatively, so every device is mapped on
demand with device attributes. The window is execute-never, user pages are
always PXN, and with PAN (ARMv8.1) the kernel reaches user pages only
inside the copy routines (see "Kernel memory protection").

A user address space is only a TTBR0 table; the "kernel address space"
loads an empty one. Kernel mappings are global and user mappings are not:
they are tagged with the address space's ASID, so switching TTBR0
invalidates nothing (`Memory.Arch.AddressSpaceIds`). Where
ID_AA64MMFR0_EL1.ASIDBits says 16 (the Cortex-A72 and A76 do) the boot
processor turns 16-bit ASIDs on (TCR_EL1.AS) before any address space
has one, and the others take its translation control over; otherwise 8.
The kernel option `asidbits=N` (N from 2) uses only 2^N of them, so the
tests can make generations roll over (the GICv3 boot test uses 16, the
GICv3 coretest 32; the first rollover is logged). The ASIDs are
handed out by generations, as Linux does: a context (ASID and generation,
kept in the never valid last entry of the user root table) of the current
generation is loaded without a lock; otherwise the space gets a new ASID
under the lock, and when none is left a new generation begins, keeping
the ASIDs the processors run with and making each processor invalidate
its TLB before it next loads one. ASID 0 is the empty table's. A user
page mapped executable has its code synchronized first (data cache
cleaned to the point of unification, instruction cache invalidated by
address), since the kernel wrote it through the data side. Removing a mapping invalidates it on every processor at once
(TLBI ...IS); the architecture independent shootdown IPIs still go out
and only repeat that. Page faults reach the resolver with the x86 fault
code bits (present, write, user, fetch), made from the abort syndrome.

### User mode

Programs and libraries are AArch64 ELF files built by the same rules as
on x86-64 (`userland/userland.mk` with `ARCH=arm64`: the cross compiler,
`-Cg`, GNU ld for AArch64, `--hash-style=sysv`); the generic Free Pascal
RTL comes from `rtl/aarch64` of the compiler's sources, and the
processor's part of the System unit is `rtl/fpc/syscpu_aarch64.inc`
(`syscpu_x86_64.inc` on x86-64): the system call stub, the thread
control block, the exception record's frame pointer. `si_prc` starts a
program with SP at the argument count, as on x86-64.

- **System calls:** `svc #0`, number in X8, arguments X0-X5, result X0
  (`Kernel.Arch.SystemCallEntry`); the trap frame is the exception's, so
  `CallContinue` restores every register by ERET.
- **Thread pointer:** TPIDR_EL0, set at each switch. TLS is variant I:
  TPIDR_EL0 points at a 16-byte control block (the runtime word at 0,
  the thread id at 8: `ThreadBlock*` in `Abi.SystemCalls`), followed by
  the program's TLS block at `align(16, alignment)` and the libraries'
  after it; the word below it is the runtime's (its dynamic TLS vector).
  The loader handles R_AARCH64_RELATIVE, ABS64, GLOB_DAT,
  JUMP_SLOT, COPY, TLS_DTPMOD64, TLS_DTPREL64, TLS_TPREL64 and TLSDESC
  (descriptors get libsystem's `__tlsdesc_static`, which returns the
  descriptor's offset from the thread pointer, or for a library loaded
  later `__tlsdesc_dynamic`); `libtlstest.so` exercises
  the descriptors, `__tls_get_addr` and the initial exec model.
- **Exceptions:** the record's context is AArch64's (`TAbiContext`: X0-X30,
  SP, PC, PSTATE, of which a context may change only the condition
  flags). Data and instruction aborts are access violations (or stack
  overflows), alignment faults `ExceptionAlignment`, undefined
  instructions `ExceptionIllegalInstruction`, trapped system register
  accesses `ExceptionPrivilegedOperation`, `BRK` a breakpoint reported
  at the next instruction (as INT3 on x86-64). The dispatcher starts
  with X0 = the record, LR = 0. AAPCS64 has no red zone.
- **Floating point:** V0-V31, FPCR and FPSR are saved and restored at
  every thread switch (eagerly). AArch64 processors set FPSR's flags
  rather than trap, so user code is compiled with `-CE`
  (CHECKFPUEXCEPTIONS, undocumented in Free Pascal 3.2.2 but there): the
  compiler checks FPSR after each floating point operation and calls
  `FPC_THROWFPUEXCEPTION`, which raises the exceptions
  `SetExceptionMask` leaves unmasked (invalid operation,
  division by zero, overflow by default, as on x86-64): `1.0 / 0`
  raises `EZeroDivide`, and libjavascript, which masks them all, gets
  its infinities. SysUtils clears the runtime's soft exception flags
  before the exception is raised (`ClearFloatExceptionThenRaise`), as
  the x86-64 runtime clears MXCSR after a trap. The compiler keeps the
  operation's result in its register across that call and expects every
  floating point register and the flags kept, which the RTL's Pascal
  routine (rtl/aarch64) does not promise: it is renamed
  `FPC_THROWFPUEXCEPTION_RAISE` in system.o at the RTL's build, and
  `rtl/fpc/FloatCheck.aarch64.s` saves the registers around it under the
  name the compiler calls. The RTL itself is built without `-CE`. rtltest
  checks division by zero, overflow, an invalid operation, and masking
  and unmasking.
- **The processor:** `CallGetProcessorDescription` reads MIDR_EL1 for
  `sysinfo` ("Cortex-A72 r0p3"); `uname -m` says `aarch64`. Without AES
  or RDRAND equivalents used yet, AES runs from tables and random
  numbers are seeded from the clock (`RandomIsStrong` is False).
- **Time of day:** where there is a PL031 (`Hal.Pl031`: a device tree's
  `arm,pl031`, or QEMU virt's fixed address when the ACPI tables are
  QEMU's, checked by its PrimeCell ids) it is read at start and after
  waking, and written whenever the wall clock is stepped
  (`StepWallClockTo`, a stepping `AdjustWallClock`). Otherwise the
  loader reads the firmware's GetTime and passes it in
  `TBootInformation.FirmwareTime`; `Hal.RealTimeClock` adds the
  counter's time to it.

### Exceptions, interrupts and priority levels

One vector table (`ExceptionVectors.s`) builds a trap frame (X0-X30, the
interrupted SP, ELR, SPSR, ESR, FAR) on SP_EL1 for exceptions from the
kernel and from user mode and calls `ArchHandleException`: an IRQ is
acknowledged at the GIC and dispatched like any interrupt; an SVC from
EL0 is a system call; other synchronous exceptions get one of the
kernel's exception vectors from their syndrome (`Kernel.Arch.Exceptions`);
SError and FIQ are fatal. TPIDR_EL1 holds the processor block (user mode
cannot read it, so nothing is swapped on entry); TPIDR_EL0 is the user
thread pointer.

The kernel's vectors and levels are those of x86-64 (level = vector div
16). The GIC's INTIDs are given vectors by the HAL (SGI 0 dispatch, SGI 1
inter-processor requests, SGI 2 stop on panic, the timer PPI the clock,
SPIs the device vectors) and each INTID the GIC priority of its level,
(15 - level) x 16; the priority level is the CPU interface's priority mask
register, so the GIC holds off exactly what CR8 does on x86-64.
`Hal.Gic` drives the version the MADT's distributor entry (or the device
tree's compatible) names. GICv2 (`Hal.GicV2`) addresses processors by
CPU interface number: each records its own from the distributor's banked
target register. GICv3 (`Hal.GicV3`) addresses them by affinity: the
distributor runs in affinity routing mode (GICD_CTLR.ARE, every
interrupt in group 1) and sends each SPI to an MPIDR (GICD_IROUTERn);
each processor finds its redistributor by its affinity in the regions
(`Hal.GicV3Redistributors`: GICR_TYPER, 128 or 256 KiB apart), wakes it
and sets its SGIs and PPIs there; the CPU interface is the ICC system
registers (`GicSystemRegisters.s`: IAR1, EOIR1, PMR as the priority
level, SGIs through ICC_SGI1R_EL1 by affinity and target list, or to all
others). The loader and the secondary entry open ICC_SRE_EL2 to EL1 when
they leave EL2. Device interrupts are SPIs; message interrupts go
through the GICv2m frame when there is one (QEMU with GICv2), or as LPIs
through a GICv3's ITS (`Hal.GicV3Its`: a device table, a collection per
processor, an interrupt translation table of 32 events per device,
MAPD/MAPC/MAPTI/INV/SYNC through its command queue, the LPI
configuration and pending tables of each redistributor, a pending
table kept per redistributor across suspend to RAM rather than a new
page per wake; devices are
told apart by their PCI requester id, which `ConnectMessageInterrupt`
now carries; QEMU maps it one to one, an IORT's mappings are not read).
Otherwise PCIe devices use their INTx lines (`_PRT` or the tree's
`interrupt-map`).

PCI I/O space is a window of memory on AArch64: `Io.PciPortWindow`
hands `Hal.PortIo` the processor address of port 0 from the root
bridge's `_CRS` (QEMU virt: 64 KiB at 3EFF0000h) or the ECAM host's
"ranges", so devices with I/O BARs work (AC'97).

The clock is the generic timer: the counter (the same on all processors)
gives the time, each processor's virtual timer the one-shot clock
interrupt.

### Processors

PSCI CPU_ON starts a processor at the physical address of
`ArchSecondaryEntry` with the MMU off, at EL2 on the Pi and EL1 under
QEMU, with the physical address of a start-up record (memory attributes,
translation control, system control, the kernel root, an identity
mapping of the entry's page, and the processor's stack, block and entry
point), cleaned to the point of coherency. The entry drops to EL1 if
needed, turns translation on, continues at its linked address and calls
`SecondaryProcessorEntry`, the same as on x86-64. Power off and reset go
to PSCI SYSTEM_OFF and SYSTEM_RESET (the ACPI tables of these machines
have no fixed hardware); a reset that PSCI does not carry out falls back
to the hardware watchdog (on the Pi, the PM watchdog with a count of 10
ticks). The UEFI ResetSystem runtime service is not used: after
ExitBootServices without SetVirtualAddressMap it would need the runtime
regions mapped at their physical addresses for the call (which
`Firmware.UefiRuntime` now does for the variable services: [Firmware
variables](firmware-variables.md)), and the Pi's firmware implements it
with PSCI anyway. Under test (`test-exit`) the kernel ends QEMU
through semihosting with the x86-64 exit codes.

Suspend to RAM is PSCI SYSTEM_SUSPEND where PSCI_FEATURES offers it
(`HalOffersSuspendToRam`; `Io.AcpiSleep` takes that way when ACPI has no
fixed hardware): the same steps as x86-64's S3 (`Processes.Suspend`),
but a frozen processor turns itself off with CPU_OFF
(`ArchParkFrozenProcessor`), since SYSTEM_SUSPEND wants every other
processor off, and the boot processor wakes at `ArchSecondaryEntry`
with the start-up record (`PrepareWakeEntry`), as CPU_ON starts the
others again afterwards. The saved context (`SuspendContext.s`) holds
X19-X30, SP, DAIF, TPIDR_EL0, the priority level and V0-V31, FPCR and
FPSR (the registers of the thread the processor froze in); the woken
processors set up their vectors, translation, PAN, their GIC interface
and clock again, and the boot processor the GIC distributor (and ITS)
with every connected interrupt if waking reset it (one a driver masked
stays masked). The distributor's shared configuration words (GICD_ICFGR,
sixteen interrupts each) are changed under a lock with interrupts off. QEMU's PSCI has no
SYSTEM_SUSPEND: the kernel options `suspendtest psci-suspend=force` try
it anyway during start-up (a self test, in the EL1 and GICv3 boot
tests), so the firmware refuses and every processor comes back through
CPU_OFF and CPU_ON and the drivers' power handlers run both ways; the
sleep itself is untested.

### Native boot (device tree)

Firmware that loads a Linux kernel directly and describes the machine
with a flattened device tree - a Raspberry Pi 5's EEPROM bootloader
(UEFI on the Pi 5 is unmaintained), QEMU's `-kernel` - boots
`build/arm64/native/fpos.img` (`make ARCH=arm64 native`; `make
pi5-sd-image` and `make pi5-netboot-serve` build it). No UEFI, no ACPI.

**The image** is a flat binary with the Linux arm64 Image header
(`b` to the entry, text_offset 0, image_size = the whole file, flags
0xA: little endian, 4 KiB pages, anywhere in memory, magic `ARM\x64`).
It is a small stub (`boot/native/arm64`) linked like the UEFI loader as a
self-relocating position independent ELF (`native.ld`, `objcopy -O
binary`), with `kernel.elf` (stripped) carried at its end
(`KernelPayload.s`, `.incbin`, page aligned). The kernel stays the same
ELF the UEFI loader loads: the stub is a loader, not a second kernel.
Nothing is written beyond the file (the stub's stack and data are in
it), so `initramfs system.img followkernel` right after it is safe.

**The stub**, entered with x0 = the tree, MMU and data cache off, at EL2
(Pi) or EL1 (QEMU; EL2 with `virtualization=on`):

1. `NativeEntry.s`: turns the instruction cache on (data stays uncached:
   every value is read a byte at a time where it could be unaligned, as
   an unaligned access to memory with the MMU off faults), lets FP/SIMD
   run, takes its stack, applies its R_AARCH64_RELATIVE relocations and
   calls `NativeMain` (`NativeBoot.pas`).
2. The console UART from `/chosen` `stdout-path` (an alias or a path,
   options after `:`), for its messages (`Native.Console`).
3. RAM from the `/memory` nodes, less `/memreserve/` entries, the
   `/reserved-memory` nodes with a `reg`, the framebuffer and the first
   512 KiB (the Pi's TF-A); its own image and the firmware's copy of the
   tree claimed for the boot only, the initrd as the RAM disk
   (`Native.MemoryMap`). Allocations are first fit, page aligned, zeroed.
4. The boot information (version 6): the command line from `/chosen`
   `bootargs` (on the Pi: the firmware's words, then `cmdline.txt`; the
   kernel ignores options it does not know; room for 1023 characters),
   the RAM disk from `linux,initrd-start`/`-end` (the system volume, as
   after a network boot), the framebuffer from the first enabled
   `simple-framebuffer` anywhere in the tree (`reg`, `width`, `height`,
   `stride`, `format`: `a8r8g8b8`, `x8r8g8b8`, `a8b8g8r8`, `x8b8g8r8` or
   `r5g6b5`; a node in `/chosen` without `ranges` has a physical `reg`),
   else QEMU's ramfb (`-device ramfb`, set up through fw_cfg as edk2
   would, 1024 x 768 XRGB8888, `Native.QemuFramebuffer`); no RSDP; a
   copy of the tree in boot data pages (`DeviceTreePhysicalBase`,
   `DeviceTreeSizeInBytes`).
5. The kernel ELF copied to its block (`Boot.KernelElf`, shared with the
   UEFI loader), a boot stack, the translation tables
   (`Native.PageTables` over `Boot.TranslationTableBuilder`, shared with
   the UEFI loader: the window over all RAM but the reserved parts, the
   framebuffer non-cacheable, the UART as device memory - on the Pi 5 at
   `10_7D00_1000`, above RAM - and the kernel image; an identity mapping
   of RAM), the memory map, then the UEFI loader's hand-off
   (`LoaderHandoff.s`: EL2 to EL1, translation on, into the kernel).

**The tree in the kernel.** The shared units (`shared/DeviceTree.Blob`:
the token stream, nodes by structure offset, paths and aliases,
properties, phandles, compatible matching, status; `DeviceTree.Addresses`:
`#address-cells`/`#size-cells`, `reg`, `ranges` translation up to the
root - PCI's three-cell addresses matched by space code - `dma-ranges`,
`dma-coherent`; `DeviceTree.Chosen`: bootargs, initrd, console UART,
simple-framebuffer) are plain Pascal used by the stub, the kernel and
`make device-tree-test` (a tree in the Pi 5's layout encoded by
`tools/DeviceTreeTest/make-tree.py`). `Firmware.DeviceTree` holds the
kernel's tree (`Hal.FirmwareTables` takes it from the boot information
first thing). `Firmware.DeviceTreeInterrupts`: `interrupts`,
`interrupts-extended`, `interrupt-parent` (inherited), nexus
`interrupt-map`/`interrupt-map-mask` (as many levels as there are), the
GIC's three-cell specifiers as INTIDs (SPI n = n + 32, PPI n = n + 16;
trigger and polarity from the flags).

**Discovery without ACPI**, each where the ACPI table would be read:

| What | From the tree |
|---|---|
| console (`Hal.SerialPort`) | `stdout-path`: `arm,pl011`/`arm,sbsa-uart` (QEMU; the Pi 5's debug UART at `10_7D00_1000`), `brcm,bcm2835-aux-uart`, `ns16550a`/`snps,dw-apb-uart` (`reg-shift`, `reg-io-width`); its interrupt |
| GIC and processors (`Firmware.Madt`, `Firmware.DeviceTreeMachine`) | `arm,gic-400`/`arm,cortex-a15-gic` (distributor, CPU interface), `arm,gic-v2m-frame` (its SPIs from `arm,msi-base-spi`/`-num-spis` or the frame's type register); `arm,gic-v3` (distributor, the first redistributor region) with an ITS below it (`arm,gic-v3-its`); `arm,pl031`; `/cpus/cpu@N` `reg` as the MPIDR affinity, `enable-method` `psci` |
| timer (`Hal.GenericTimer`) | `arm,armv8-timer`: the third interrupt (virtual timer), `clock-frequency` if CNTFRQ_EL0 is 0 |
| PSCI (`Hal.Psci`) | `arm,psci-1.0`/`-0.2` (`method` `hvc` or `smc`), `arm,psci` 0.1 with its `cpu_on` id |
| PCI (`Io.Pci`, `Firmware.DeviceTreePci`) | `pci-host-ecam-generic`: ECAM `reg`, `bus-range`, `linux,pci-domain`; `ranges` windows (bus to processor addresses: `PciReadBar` gives the processor's); `interrupt-map` for INTx (`Io.PciLineInterrupts`); BARs nobody assigned get addresses from the windows (`Io.PciResources`, root bus only) |
| PCIe that is not ECAM (`Drivers.BrcmPcie`) | `brcm,bcm2712-pcie`: its registers, `ranges` (outbound windows), `dma-ranges` (inbound windows), `resets`/`reset-names` ("bridge", "rescal"), `max-link-speed`, `aspm-no-l0s`, `brcm,clkreq-mode`, `brcm,vdm-qos-map`, `msi-parent` (a `brcm,bcm2712-mip`: its `msi-ranges`, `brcm,msi-offset` and doorbell `reg`) |
| RP1's peripherals (`Drivers.Rp1`, `Firmware.DeviceTreeRp1`) | the `rp1` node below pcie2: its `ranges` (C0_4000_0000 = PCI 0), each child's `reg` as an offset into BAR1/BAR2, its `interrupts` as RP1 numbers with their trigger |
| platform devices (`Io.DeviceTreeDevices`) | every enabled node with `compatible` (not below a disabled node, not `/chosen`, `/aliases`, `/cpus`, `/memory`, `/reserved-memory`): ids = the compatible strings, memory = translated `reg` entries, interrupts = those resolving to the GIC, DMA = `dma-coherent` (above too) and the nearest `dma-ranges`, `DeviceTreeNode` for the rest |
| device nodes (`Io.DeviceTreeBus`, [device-nodes.md](device-nodes.md), "The device tree") | the platform devices Linux's `of_platform_populate` would make (the root's children and simple buses' children, on down; what a driver populates, RP1's peripherals and the firmware's clocks, when it starts), matched by compatible as `of_match_device` does, with fw_devlink's links from their phandle properties |

A 16-bit framebuffer (`PixelFormatRedGreenBlue565`, what a Pi's firmware
gives unless `framebuffer_depth=32` takes) is drawn by the framebuffer
console through `WriteScanLine`, and shown to programs as a 32-bit
display whose flushes are narrowed into it (`Drivers.NarrowFramebuffer`,
`DisplayCapabilityNeedsFlush`).

**Testing.** `make arm64-native-test` (`scripts/test-arm64-native.py`,
not in `make test`; a GICv3 case checks the redistributors, the ITS, the
PL031 and the I/O window from the tree with an AC'97 card) boots `qemu-system-aarch64 -machine virt,gic-version=2
-cpu cortex-a76 -smp 4 -m 2G -kernel fpos.img -initrd system-disk.img
-append "test-exit init=/bin/true"` with virtio-net and ramfb, at EL1 and
at EL2, and checks the stub, the tree's devices, GIC/timer/PSCI, four
processors, the assigned BARs, the framebuffer, the system volume on
`/ramdisk0p1` and user mode; a dt-drivers boot (GICv3,
`driver.disable=rtc-pl031`) checks the tree's nodes bound by
compatible and the PL031's disabled with its driver named; another sends the kernel log with
`netlog=` over virtio-net (the kernel's own DHCP) and has the TCP debug
shell (`netshell=`) answer. The r5g6b5 path was checked by hand with a
QEMU tree given an r5g6b5 `simple-framebuffer` in `/chosen` (`-dtb`).
virtio-mmio devices are listed but have no transport driver.

**For Pi 5 drivers.** Register a description with compatible rules
(`FillCompatibleMatches`, `RegisterDeviceTreeDriver`; its start gets
the node, `PlatformDeviceOfNode` its platform device, and
`StartWithPlatformProbe` runs a probe written for platform devices),
in `Io.BuiltinDrivers` where it belongs in the start order; map
`PlatformMemoryRange` entries (already physical: `/soc` and `/axi`
ranges applied), connect interrupts with `ConnectPlatformInterrupt`, use
`Device^.Dma` (the Pi 5's devices are not `dma-coherent` unless their
node says so). Anything else is in the node: `Device^.DeviceTreeNode`
with `SystemDeviceTree^` and the `DeviceTree.*` units (`ReadRangeEntry`
gives a PCIe host's outbound windows; `ReadDmaRange` its inbound ones;
`ResolveInterrupt` goes through an `interrupt-map`). RP1's own devices
sit below the PCIe node with addresses relative to RP1's own bus and
interrupts of RP1's controller: `Drivers.Rp1` rewrites their memory from
RP1's BARs and gives them RP1 interrupts (`TPlatformDevice.InterruptConnect`),
then makes their device nodes below RP1's PCI node
(`CreateDeviceTreeChildNodes`), so their drivers bind and connect like
any other platform device's.

### Raspberry Pi 4 notes, and the Pi 5

- The firmware must be in ACPI mode (its "System Table Selection"); the
  loader reads no device tree. In ACPI mode it limits RAM to 3 GiB by
  default.
- Its SPCR names the mini UART by default (the PL011 goes to Bluetooth);
  both are driven.
- The Pi 4's own devices are ACPI platform devices in that mode: the
  VL805 xHCI (the firmware initialises the BCM2711 PCIe bridge and the
  VL805 and describes the controller by its registers), EMMC2, the
  Arasan SD controller, GENET and the VideoCore mailbox. None of them
  snoops the processors' caches (`_CCA` 0) and some reach only the low
  1 GiB (`_DMA`): see "DMA and cache coherency". The BCM2711 PCIe bridge
  itself is not driven (its configuration space is not ECAM).
- The VideoCore mailbox (`Drivers.VideoCoreMailbox`, `BCM2849`) asks the
  GPU firmware through the property channel (an uncached message page
  below 1 GiB, given at the GPU's bus address) for board model,
  revision, serial number, Ethernet address, clock rates (EMMC2's base
  clock), temperature and power domains; `Drivers.RaspberryPiBoard`
  writes the board's line at start-up and for the kernel debug shell's
  `board`. A question the firmware does not answer in time sets its
  message page aside until the late answer comes, and the next question
  uses a second page, so a late answer never lands in another question.
- A Raspberry Pi 5 (BCM2712, Cortex-A76) would differ in: most I/O behind
  the RP1 south bridge on PCIe (its own UARTs, Ethernet, USB), so the
  console and devices need RP1 drivers; a different (younger) UEFI port
  whose ACPI tables need checking; ARMv8.2 features worth using (PAN
  around user copies, LSE atomics); a battery-backed real-time clock. The
  core code (GIC, generic timer, PSCI, translation tables) carries over.

### QEMU's raspi4b (a machine for the BCM2711's own blocks)

QEMU 11's `raspi4b` (GIC-400, the BCM2711's peripherals at FE000000h,
`dwc2-usb` at 7E980000h on its USB bus) boots the native image
(`make ARCH=arm64 native`) with a Pi 4 device tree; `raspi3b` has no
GIC (the BCM2836 local controller only), which the kernel does not
drive. Checked 2026-12-26:

```
qemu-system-aarch64 -M raspi4b -kernel build/arm64/native/fpos.img \
    -dtb dwc2-test.dtb -append "mode=text watchdog=0" -display none \
    -serial file:uart0.log -serial null -monitor none -device usb-kbd
```

- `watchdog=0` is needed: QEMU's `bcm2835-powermgt` resets the machine
  at once when the PM watchdog is armed (RSTC written), so with the
  default 15 s arming the kernel restarts in a loop right after
  `[watchdog] BCM2835 PM watchdog ... (from the mailbox)`.
- The device tree is the Pi 4 UEFI firmware's `bcm2711-rpi-4-b.dtb`
  (RPi4_UEFI_Firmware_v1.53.zip). Its USB node is the downstream one
  (`brcm,bcm2708-usb`, status disabled); for DWC2 it is made mainline's
  with `fdtput -t s dwc2-test.dtb /soc/usb@7e980000 compatible
  brcm,bcm2835-usb`, then `... status okay` and `... dr_mode host`.
  The node then shows as `/soc/usb@7e980000 usb (brcm,bcm2835-usb): no
  driver` (interrupt SPI 73, `reg` 7E980000h + 10000h).
- The console is the PL011 at FE201000h (the first `-serial`).
- With the DWC2 driver (driver-framework-status.md, "DWC2") the USB
  devices attach to the DWC2's bus: `make dwc2-qemu-test` puts a hub on
  it (`-device usb-hub,bus=usb-bus.0,port=1`) with `usb-kbd` on port
  1.1 and a `usb-storage` stick holding the system disk on port 1.2,
  and the system boots from the stick (2 GiB, the machine's own size).

### Trying it on a Raspberry Pi 4

What can be tried, and what to look for. Untested on hardware so far:
everything Pi specific (the mailbox, EMMC2 and the Arasan quirks, xHCI
as a platform device, GENET, non-coherent DMA on real non-coherent
devices, the GIC-400 and the mini UART on the real chip, the firmware's
network boot clients). User mode runs on AArch64 as on x86-64 (coretest
and the graphical session pass in QEMU), so a board whose devices work
goes on to the service manager and the desktop.

The SD card is written once; after that the Pi fetches the kernel, its
options and the whole system from your PC at every reset (see "Network
boot"), so a rebuild is all an iteration takes.

1. **The SD card, once.** Download the community UEFI firmware for the
   Pi 4, `RPi4_UEFI_Firmware_v1.xx.zip` (v1.35 or later) from
   github.com/pftf/RPi4/releases, into `~/Downloads` (or name it with
   `PI_FIRMWARE=path`). Then
   ```
   make pi-sd-image                      # SERVER=<PC address> if the guess is wrong
   lsblk                                 # find the card: /dev/sdX or /dev/mmcblkN
   xzcat build/arm64/pi-sd.img.xz | sudo dd of=/dev/sdX bs=4M conv=fsync status=progress
   ```
   Check the device name with `lsblk` before and after inserting the
   card: dd overwrites whatever it is given. Raspberry Pi Imager works
   too ("Choose OS" → "Use custom" → `pi-sd.img.xz`). The image
   (`scripts/make-pi-sd-image.py`, Python and mtools, no root, no
   download) is 257 MiB: an MBR partition table with one bootable FAT32
   partition (type 0Ch, 256 MiB) holding the firmware zip's files as
   they are (`RPI_EFI.fd`, `start4.elf`, `fixup4.dat`, the device trees,
   `overlays/`, `firmware/`, its `config.txt` with `enable_uart=1`),
   `EFI/BOOT/BOOTAA64.EFI`, `FreePascalOS/kernel.elf` (used only if the
   network boot fails) and `FreePascalOS/options.txt` with
   `netboot=http://SERVER:8000/` and `netlog=SERVER`, SERVER being the
   PC's address on its default route when the image was made. The rest
   of a larger card (a 128 GB one, say) stays unused. SDXC cards come
   formatted exFAT, which the Pi's boot ROM cannot read; the image
   brings its own FAT32 partition, so no formatting is needed. Since the
   partition is FAT32, `options.txt` can be edited later on any PC (one
   line or several; the loader joins them). `PI_IMAGE=standalone` makes
   a card that needs no server instead: no `netboot=`, and a second
   (ext4) partition with the system volume.

   By hand instead: unzip the firmware onto a FAT32 partition (MBR,
   type 0Ch), copy `build/arm64/esp/EFI` and `build/arm64/esp/FreePascalOS`
   to it, and write the `netboot=` line into `FreePascalOS/options.txt`.
2. **The server, on your PC.** `make pi-netboot-serve` builds the arm64
   loader, kernel and system image and serves them over HTTP on port
   8000 (no root needed); it prints the PC's addresses and the
   `netboot=` line the card should have. Let TCP port 8000 in through the
   PC's firewall (`sudo ufw allow 8000/tcp`, or `sudo firewall-cmd
   --add-port=8000/tcp`), and UDP 5140 for the log (step 6). Leave it
   running; in another terminal, `make ARCH=arm64 esp served-system-image` after
   each change, then reset the Pi. Options for the Pi's kernel go in a
   file on the PC, `make pi-netboot-serve NETBOOT_OPTIONS=pi-options.txt`
   (read at each boot; if the server has an options file it replaces
   the card's, so repeat `netlog=` there). The Pi gets its address from
   the network's DHCP server; nothing needs changing there. The loader
   prints its steps on the HDMI screen and the serial console: `Network:
   address ...`, `Loading http://.../FreePascalOS/kernel.elf`, `Loading
   .../system.img` with a dot per 8 MiB, `RAM disk: 4773 KiB at ...` (the
   compressed image; the kernel unpacks it).
   TFTP works too (`TFTP=1`, root for port 69, `netboot=tftp://PC/`, the
   PC on the Pi's own network), and so does a PXE or HTTP boot by the
   firmware itself, the card then holding only the firmware (the DHCP
   server must name the PC and `EFI/BOOT/BOOTAA64.EFI`; untested).
3. **Firmware settings.** The firmware's defaults are what the system
   needs (v1.53: ACPI, 3 GB), so normally nothing is set; they live in
   `RPI_EFI.fd` itself and there is no `config.txt` switch for them. To
   check (Esc at the Raspberry Pi logo, Device Manager → Raspberry Pi
   Configuration):
   - Advanced Configuration → System Table Selection: **ACPI** (not
     "Device Tree", not "ACPI + Devicetree");
   - Advanced Configuration → Limit RAM to 3 GB: **enabled** (the
     default; the 1 GiB DMA limits are handled, but leave it);
   - SD/MMC Configuration → uSD/eMMC Routing: **eMMC2** (the default on
     the Pi 4: the SD card on EMMC2, `BRCME88C`);
   - Save (F10), reset, and boot from the SD card (Boot Manager, or let
     it find `\EFI\BOOT\BOOTAA64.EFI`).
4. **The serial console.** A 3.3 V USB serial adapter on the GPIO
   header: ground to pin 6, the adapter's RX to pin 8 (GPIO 14, TXD),
   its TX to pin 10 (GPIO 15, RXD); 115200 baud, 8N1. Leave
   `enable_uart=1` in `config.txt`. The firmware's SPCR names whichever
   UART is on those pins - the PL011 with the `dtoverlay=miniuart-bt`
   the firmware's `config.txt` comes with, otherwise the mini UART - and
   the kernel drives either.
5. **What to look for** in the log:
   - the loader's network lines (step 2), then `[ramdisk] xz image:
     compressed 4.7 MiB -> 64.0 MiB in ... ms`, `[ramdisk] ramdisk0: 65536
     KiB image at physical ...`, `[fs] ramdisk0p1: ext4 "FPOSROOT"`
     and `[init] System volume: /ramdisk0p1`;
   - `[acpi] N platform devices`, and `devices` in the debug shell: the
     `BRCME88C`, `BCM2849`, `PNP0D10` and `BCM6E4E` devices with their
     memory, GSIs, "not coherent" and `dma ... at bus C0000000` (if the
     tables have `_DMA`);
   - `[mailbox] VideoCore mailbox, ...firmware revision ...` and the
     `[board] Raspberry Pi 4 Model B rev 1.x, ... MiB` lines (`board` in
     the shell gives clocks and temperature again);
   - `[sdhci] diskN: SDHC card "...", ... on \_SB_....SDC3 (ACPI
     BRCME88C) ..., ADMA2, 4-bit high speed at 50 MHz, interrupts,
     non-coherent DMA`, then the card's partitions and `[fs] ... fat32
     ... mounted` (the ESP itself; `ls` and `cat` in the shell);
   - `[xhci] Controller \_SB_....XHC0 (ACPI PNP0D10), N ports,
     interrupts, non-coherent DMA` and `[usb] Port N: device ...` for a
     USB keyboard (typing in the shell then works on the HDMI screen);
   - `[genet] ...` and `[net] eth0: Broadcom GENET v5, address
     DC:A6:32:..., ... interrupts by line`, then a link line when a
     cable is in.
   - Problems to report: a missing line above, `the card did not come
     up` (with the step), a panic, or nothing after `kernel starting`.
6. **Without a serial adapter: the log over the network.** The log
   also appears on the HDMI screen (the framebuffer console), but it
   scrolls away, and a panic later on is lost. The kernel can send every
   line to your PC instead (see "Diagnostics over the network"):
   - connect the Pi's Ethernet port to the network your PC is on;
   - find your PC's IPv4 address (`ip -4 addr` on Linux, `ipconfig` on
     Windows), say 192.168.1.20, let UDP port 5140 in through its
     firewall (`sudo ufw allow 5140/udp`, or `sudo firewall-cmd
     --add-port=5140/udp`), and run the listener from this repository:
     `scripts/netlog.py --output pi.log` (Python 3, nothing else);
   - add `netlog=192.168.1.20` to `FreePascalOS/options.txt` on the SD
     card, on the one line with the other options, for example
     `kshell netlog=192.168.1.20 netshell=2323`.

   The Pi needs an address of its own first: from the network service
   by DHCP once user mode is up, otherwise from the kernel's own DHCP
   client 30 seconds after networking started (`netdhcp=SECONDS`), or a
   fixed one, `netaddr=192.168.1.50/24,192.168.1.1`. Then netlog.py shows
   the whole log from the first line (it was kept in memory until then)
   and every line after it, each with the Pi's address, its number and
   the uptime; `REBOOT` when the numbers start again, `GAP` where lines
   were lost. A panic is sent too. If nothing arrives: look on the
   screen for the `[netlog]` and `[netaddr]` lines and `[net] eth0: ...
   link up`; try `netlog=broadcast` (no address of your PC needed, but
   the Pi still needs one of its own); check the firewall.

   With `netshell=2323` the kernel debug shell answers on TCP port 2323:
   `nc 192.168.1.50 2323` (the Pi's address is in the `configured` or
   `kernel DHCP lease` line of the log). It has **no authentication**:
   anyone on the network can read files and reset the board, so only on
   a network you trust. It serves one connection at a time; one quiet
   for ten minutes is closed, a peer that vanished is found by
   keep-alives (after a minute, then every 10 s, six times), and one
   that stops reading is dropped after a minute.
7. **Getting back without touching the board.** The PM watchdog is armed
   at start-up (15 seconds, the most it can count; `[watchdog] BCM2835
   PM watchdog ... armed`) and petted by a kernel timer, so a kernel that
   hangs resets the board. After a panic the message is shown and sent,
   and the watchdog, no longer petted, resets the board about 15 seconds
   later; `panicreset=SECONDS` resets after that many seconds instead
   (through PSCI), `panicreset=0` keeps the panic on the screen, and
   `watchdog=0` does not arm the watchdog at all. `reboot` (the debug
   shell, or user mode) resets through PSCI SYSTEM_RESET; `poweroff`
   halts the board until its power is cycled, so prefer `reboot` from
   afar. A board that panics at every boot restarts again and again
   (netlog.py says `REBOOT` each time); changing the options then needs
   the SD card, or a network boot.
8. **Iterating, and getting out of trouble.** A rebuild on the PC is
   picked up at the next reset: `reboot` in the debug shell (`netshell=`)
   or user mode, the watchdog after a hang or a panic, or the power. The
   system runs from the RAM disk, so whatever it writes (logs, settings,
   passwords) is gone at the next boot, and a broken system image cannot
   damage the card. Without the server (or the network) the loader says
   `no network for the network boot, using the boot volume` and boots
   the card's own kernel, which then has no system volume and stops
   after its self tests (`kshell` for the debug shell); with the server
   but no system image (`netboot-serve.py --no-system-image`) the kernel
   looks for one on its disks. Kernel options are changed in the
   server's options file without touching the card; the card's
   `options.txt` (any PC, FAT32) is needed only to change the server's
   address. To update the loader itself, copy a new `BOOTAA64.EFI` to
   the card, or flash a new image. Things to watch on the first boots:
   the firmware's network stack needs its random number generator (on
   the Pi it has one); the loader switches the firmware's IPv4 setting
   for the Ethernet port to DHCP and the firmware keeps that; with no
   address after 30 seconds (cable, DHCP server) the loader falls back
   to the card.

### Trying it on a Raspberry Pi 5

The Pi 5 boots differently from the Pi 4, so the Pi 4 section above
(UEFI firmware, the loader, ACPI) stays for Pi 4 owners only. There is
no UEFI port to use here. The Pi 5's own EEPROM bootloader loads the
native kernel `fpos.img` (Linux arm64 Image format) and the system image
as its RAM disk, and starts it with the firmware's device tree
(`bcm2712-rpi-5-b.dtb`, edited by the firmware: memory, the command
line, the RAM disk's place, the framebuffer). There is no ACPI. The
bootloader in the EEPROM includes the GPU firmware, so the card needs no
`start*.elf`, `fixup*.dat`, `bootcode.bin` or armstub.

The plan has three steps: (1) an SD card that boots on its own, to see
the HDMI log; (2) once, an EEPROM configuration that tries the network
(TFTP from your PC) before the card; (3) after that, a rebuild and a
reset is all an iteration takes, and the card is only the fallback.

**Downloads** (into `~/Downloads/pi5/`; the scripts name what is
missing; nothing of this goes into the repository):

- `~/Downloads/pi5/boot/`: `bcm2712-rpi-5-b.dtb` and
  `bcm2712d0-rpi-5-b.dtb` from
  https://github.com/raspberrypi/firmware/tree/master/boot (raw:
  `https://github.com/raspberrypi/firmware/raw/master/boot/<name>`).
  Both go on the card, for the C1 and D0 steppings (8 GB boards come
  with either); the firmware chooses.
- `~/Downloads/pi5/boot/overlays/vc4-kms-v3d-pi5.dtbo` from
  https://github.com/raspberrypi/firmware/raw/master/boot/overlays/vc4-kms-v3d-pi5.dtbo,
  for the HDMI framebuffer (see below). Whatever is in `overlays/` goes on
  the card.
- `~/Downloads/pi5/eeprom/`: the newest `pieeprom-YYYY-MM-DD.bin` and
  `recovery.bin` from
  https://github.com/raspberrypi/rpi-eeprom/tree/master/firmware-2712/default
  (the stable channel; `latest/` is newer and less tested). Needed for
  step 2 only.

`PI5_FIRMWARE=dir` and `PI5_EEPROM=dir` name other directories.

**The HDMI framebuffer.** HDMI is the only screen, so the kernel needs
the framebuffer the firmware sets up. The firmware describes it with a
`simple-framebuffer` node (`reg`, `width`, `height`, `stride`, `format`)
that it adds to the device tree it passes on. Linux on a Pi 5 reports
one at `3f800000` (`simple-framebuffer 3f800000.framebuffer`). It adds
that node when the KMS overlay `vc4-kms-v3d-pi5` is loaded: the overlay
disables the old `bcm2708-fb` node (`/soc@107c000000/fb`) and enables
the `vc4` display nodes. The firmware then leaves a simple framebuffer
for the kernel to show its console on until a KMS driver takes over.
The `vc4` driver ([vc4.md](vc4.md)) takes the display over from it
(the console moves to the driver's modes); with `gpu.disable=vc4`, or
when the driver fails, that framebuffer stays. Without the
overlay the `bcm2708-fb` node stays enabled and the firmware may add no
`simple-framebuffer` node at all (Linux would then ask the firmware for a
framebuffer through the mailbox). `config.txt` therefore loads the
overlay when it was downloaded, and the script warns when it is missing.
The other settings:

- `hdmi_force_hotplug=1`: use HDMI even if the hotplug signal is not
  seen;
- `disable_overscan=1`: no black border;
- `disable_fw_kms_setup=1`: no `video=` options appended to the command
  line (the Pi 5's default anyway);
- `framebuffer_depth=32` and `framebuffer_ignore_alpha=1`: 32-bit pixels.
  The firmware's default is 16 (`r5g6b5`, as in the Linux log above).
  These are legacy options that the KMS firmware may ignore, so the
  kernel takes whatever `format` the node names (`r5g6b5`, `x8r8g8b8`,
  `a8r8g8b8`);
- `max_framebuffers` is left alone: one display, on the HDMI port next to
  the USB-C power socket (HDMI0).

The rest of `config.txt`: `arm_64bit=1`, `kernel=fpos.img`, `initramfs
system.img followkernel` (the RAM disk right after the kernel, its place
in `/chosen` as `linux,initrd-start`/`-end`; `system.img` is the
xz-compressed system image, which the firmware passes on as it is and
the kernel unpacks, see "A compressed RAM disk"), `os_check=0` (otherwise
the Pi 5 firmware checks for a device tree compatible with the kernel
before booting, meant for Raspberry Pi OS kernels), and
`enable_rp1_uart=1`. That last one sets up RP1's UART0 at 115200 on GPIO
14/15 (header pins 8 and 10) and leaves RP1, the south bridge with the
Ethernet, USB and UARTs, as the bootloader set it up instead of
resetting its PCIe link. This helps a serial adapter later, and early
RP1 drivers.

`cmdline.txt` holds the kernel options in the format of `options.txt`:
`netlog=SERVER` and whatever `PI5_OPTIONS="..."` adds (for example
`PI5_OPTIONS="kshell netshell=2323"`). The firmware merges in options of
its own (`reboot=w coherent_pool=1M ...` from the device tree's
`bootargs`), which the kernel ignores.

1. **The SD card (plain SD boot, no EEPROM change).**
   ```
   make pi5-sd-image                     # SERVER=<PC address> if the guess is wrong
   lsblk                                 # find the card: /dev/sdX or /dev/mmcblkN
   xzcat build/arm64/pi5-sd.img.xz | sudo dd of=/dev/sdX bs=4M conv=fsync status=progress
   ```
   It builds `build/arm64/native/fpos.img`, the native kernel (`make
   ARCH=arm64 native`, see "Native boot (device tree)"), and the system
   image, compressed (`system-disk.img.xz`, copied as `system.img`). The
   image
   (`scripts/make-pi5-sd-image.py`, Python and mtools, no root) is
   257 MiB: an MBR with one bootable FAT32 partition (type 0Ch, 256 MiB)
   holding `config.txt`, `cmdline.txt`, the two device trees,
   `overlays/`, `fpos.img` and `system.img`. A Pi 5 with its factory
   EEPROM settings (`BOOT_ORDER=0xf461`: SD, NVMe, USB) boots it as it
   is. The bootloader's own screen (its version, the board, `boot: mode
   SD ...`) shows on HDMI first, then the kernel's log. Raspberry Pi
   Imager works too ("Use custom"). Since the partition is FAT32,
   `cmdline.txt` can be edited on any PC.
2. **The EEPROM, once: network first.**
   ```
   make pi5-eeprom-image                 # SERVER=<PC address>
   xzcat build/arm64/pi5-eeprom.img.xz | sudo dd of=/dev/sdX bs=4M conv=fsync status=progress
   ```
   This is a bootloader recovery card (`scripts/make-pi5-eeprom-image.py`):
   `recovery.bin`, `pieeprom.bin` (the downloaded release with its
   configuration replaced) and `pieeprom.sig` (its SHA-256, `ts:` and
   `target-soc: 2712`). The configuration lives inside the EEPROM image
   as a file, `bootconf.txt` (see `scripts/pi5_eeprom_image.py` for the
   format), which the script replaces without the `rpi-eeprom-config`
   tool or Raspberry Pi OS:
   ```
   [all]
   BOOT_UART=1
   BOOT_ORDER=0xf12            network, then SD, then start again
   TFTP_IP=<SERVER>            the TFTP server, whatever DHCP says
   DHCP_TIMEOUT=15000          15 s without an address: on to the card
   TFTP_FILE_TIMEOUT=60000     the longest one file may take (the
                               compressed system image, 4.9 MB, takes
                               about 21 s at the bootloader's 230 KB/s)
   NET_INSTALL_AT_POWER_ON=0   no network install screen at power on
   ```
   (`make-pi5-eeprom-image.py --client-ip A.B.C.D --subnet MASK` sets a
   fixed address instead of DHCP, `--gateway` too if the PC is on
   another network; `--sd-first` makes it `0xf21`.) Put the card in the
   Pi 5 and power it on. The boot ROM runs `recovery.bin`, which writes
   the EEPROM. When the green LED blinks rapidly without end and an
   HDMI screen turns green, it is done (red, or another blink pattern,
   is a failure). Power off, then flash the card again with
   `pi5-sd-image` as the fallback for when the PC does not answer. To
   undo, the factory settings come back with Raspberry Pi Imager's "Misc
   utility images > Bootloader > SD Card Boot". The Pi 5's address comes
   from the network's DHCP server as usual: a home router needs no
   change, because `TFTP_IP` names the server.
3. **The server, on your PC.**
   ```
   sudo sysctl net.ipv4.ip_unprivileged_port_start=69   # once per PC boot
   make pi5-netboot-serve
   ```
   This writes `build/arm64/pi5-boot/` (the card's files; `fpos.img`
   and `system.img` as links into the build, `system.img` to the
   compressed `system-disk.img.xz`; `SYSTEM_IMAGE_COMPRESSION=none` links
   the plain image, which takes too long over TFTP) and serves it with
   `scripts/netboot-serve.py --pi5`: TFTP on UDP port 69 (the Pi's
   bootloader has no other port) and HTTP on 8000, for checking with
   curl. It prints the files, their sizes, `cmdline.txt` and the PC's
   address. Port 69 is below 1024, so it needs one of: the `sysctl` above
   (lets anyone bind ports from 69 up, until the next reboot); running
   the server with `sudo`; or `sudo setcap cap_net_bind_service=+ep` on
   the Python binary (`readlink -f $(which python3)`, which then lets
   every Python program do it). Let UDP 69 and 5140 in through the
   firewall (`sudo ufw allow 69/udp`, or `sudo firewall-cmd
   --add-service=tftp`). The bootloader first asks for
   `<serial>/config.txt` (`TFTP_PREFIX=0`, the default) and keeps the
   prefix for every file if that is found. The server answers files with
   or without such a directory, so no per-board directory is needed. Each
   request is logged (`TFTP 192.168.1.50 2c3a1b0f/fpos.img: 3.1 MiB in
   0.4 s`).
4. **The log.** On the HDMI screen: the bootloader's diagnostics (`boot:
   mode NETWORK 2 order f12 ...`), then the kernel's console. Over the
   network: `scripts/netlog.py --output pi5.log` on the PC (UDP 5140),
   with `netlog=SERVER` in `cmdline.txt`, as on the Pi 4 (step 6 of the
   Pi 4 section). The kernel drives the Pi 5's Ethernet (behind pcie2
   and RP1; see "What the Pi 5 drivers log" below for the lines to look
   for on the screen until netlog works); the debug shell answers on
   `netshell=2323` once there is an address.
5. **Iterating.** Leave `make pi5-netboot-serve` running. After a change,
   rebuild the native kernel and/or `make ARCH=arm64 system-disk`, then
   reset the Pi (power, or `reboot`, or the watchdog). The files are read
   at each request, so the next boot takes the new build. Kernel options
   change in `build/arm64/pi5-boot/cmdline.txt` (rewritten by the next
   `make pi5-netboot-serve`; make it stick with `PI5_OPTIONS=`). Without
   the server, the bootloader gives up on the network after the DHCP or
   TFTP timeout and boots the card. With no card either, it shows its
   diagnostics screen and tries again.

### What the Pi 5 drivers log

Without a serial adapter the HDMI console is the only witness until
Ethernet works, so every driver on the way says what it found and, when
something fails, `FAILED at` the step with the registers that tell why.
The lines appear in this order; a photo of the screen after the
`[pci]` lines and another after `[net]` cover them. All of these drivers
are written from Linux's and **untested on the board**.

1. **The PCIe root complex** (`Drivers.BrcmPcie`, pcie2 where RP1 is;
   pcie1, the external connector, only if `dtparam=pciex1` enabled it):
   ```
   [pcie] pcie@1000120000: rev 0x304, status 0xb0: the firmware left the link up
   [pcie] pcie@1000120000: link kept from firmware, gen 2 x4, segment 2
   [pcie] pcie@1000120000: 01:00.0 1de4:0001 rev 02 class 0200
   [pcie] pcie@1000120000: 01:00.0 BAR1 4 MiB bus 0x0 = 0x1f00000000
   [pcie] pcie@1000120000: 01:00.0 BAR2 64 KiB bus 0x400000 = 0x1f00400000
   [pcie] pcie@1000120000: 01:00.0 BAR0 16 KiB bus 0x410000 = 0x1f00410000
   [mip] msi-controller@1000130000: 64 vectors on SPIs 128-191, doorbell 0xfffffff000 (bus), registers 0x1000130000
   [pci] 01:00.0 1de4:0001 network controller
   ```
   The watchdog comes first now (`[watchdog] BCM2712 PM watchdog at
   ...` and `... armed for 15 s ...`, item 6): it is armed before any
   bus is brought up, and while the root complexes are probed the
   kernel timer stops petting it (only the probe pets it, between
   steps), so a bring-up that stalls the bus resets the board within
   15 s instead of freezing it. SErrors are unmasked during the probe:
   an asynchronous abort shows the panic screen (`SError (asynchronous
   abort)` with ESR) instead of staying pending.

   The status word: bit 4 PHY link up, bit 5 data link up, bit 7 root
   complex mode (B0h = all three). With `pciex4_reset=0` in config.txt
   (the config.txt that make-pi5-sd-image.py writes has it) the firmware
   leaves the link to RP1 up and it is kept, as above. With the kernel
   option `pcireset`, or a link found down, it starts from cold and says
   `link down, starting it` (or `the firmware left the bridge in reset:
   starting it from cold` if the bridge's reset line is asserted, in
   which case not a register of the root complex is read before the
   reset sequence), then `link up, gen 2 x4`. A `(was 0x...)` after a
   BAR means the firmware had put it elsewhere.

   The cold sequence (`Drivers.BrcmPcie.Setup`, after Linux's
   pcie-brcmstb.c for the 7712 generation) drives the resets through
   the tree's reset controllers (`Drivers.BrcmResets`): the "bridge"
   line of `brcm,brcmstb-reset` (pcie2: line 44 of
   reset-controller@1504318), "swinit" if named, and the
   `brcm,bcm7216-pcie-sata-rescal` calibration. While the bridge line is
   asserted nothing of the root complex is touched: on this generation
   its registers do not answer then and an access stalls the processor
   (that is what froze the first cold boot, which wrote PERST# in
   PCIE_CTRL during the bridge reset). PERST# is PCIE_CTRL's PERSTB bit
   (bit 2, 0 = held). The pcie nodes name no clock, PERST# GPIO or
   supply; if a tree did, a line says it is left as the firmware set it.

   A failure is two lines and then the boot goes on without the host
   (no RP1: no USB, Ethernet or RP1 peripherals):
   ```
   [pcie] pcie@1000120000: FAILED at step 6 (link): no link 200 ms after PERST# was released
   [pcie] pcie@1000120000:   status 0x1e080 (PHY link 0, data link 0, RC mode 1), ctrl 0x4, debug 0x00200000, misc 0x00303480, rev 0x500; bridge reset line 44 deasserted
   [pcie] pcie@1000120000: left down: no devices behind it (for pcie2: no RP1, so no USB, Ethernet or RP1 peripherals)
   ```
   `ctrl` is PCIE_CTRL (bit 2 PERST# released), `debug` HARD_DEBUG (bit
   27 SerDes still in IDDQ), `misc` MISC_CTRL. When the bridge is in
   reset the second line says `registers not read (the bridge is in
   reset)` instead. The steps:
   - `step 1 (resources)`: a reset line the node names cannot be driven
     (a preceding `reset line "bridge": ...` line says why);
   - `step 2 (bridge out of reset, SerDes calibration)`: the rescal
     calibration did not finish within 1 ms (`rescal status 0x...`);
   - `step 3 (bridge reset)`: the bridge line does not deassert, or the
     root complex reads 0 or all ones after its reset;
   - `step 4 (windows)`: the tree's `dma-ranges` are missing, or the
     controller is strapped as an endpoint (status bit 7 clear);
   - `step 5 (SerDes and bus tuning)`: the SerDes MDIO bus did not take
     its 54 MHz clock settings within 200 us;
   - `step 6 (link)`: RP1 did not train within 200 ms;
   - `the link is up but nothing answers at 01:00.0, read 0xffffffff`.
2. **RP1** (`Drivers.Rp1`, `Drivers.Rp1Interrupts`):
   ```
   [rp1] RP1 at 2:01:00.0 rev 02
   [rp1] BAR1 4 MiB at 0x1f00000000 (bus 0x0), BAR2 64 KiB at 0x1f00400000
   [rp1] chip id 0x20001927, platform 0x2 (RP1 C0)
   [rp1] MSI-X on: 61 vectors, table in BAR0 at 0x1f00410000
   [rp1] 30 peripherals; window 0xc040000000 = bus 0x0
   ```
   `not found on the PCI buses` means pcie2 failed above; `BAR1 too
   small` that RP1's own firmware is not running; `SYSINFO reads all
   ones` that BAR1 does not reach RP1 (window or BAR wrong); `NOT where
   BAR1 is: offsets used` that the tree's `rp1` ranges and the BARs
   disagree (the BARs win). Each peripheral interrupt connected later
   adds `[rp1] interrupt 6 (/axi/pcie@1000120000/rp1/ethernet@100000):
   MSI-X data 0x0 to 0xfffffff000, level, cfg 0x9` and the routing's
   `[interrupts] GSI 160 on vector 0x3., processor N` (MIP vector N is
   SPI 128 + N, INTID 160 + N); `cfg` is RP1's MSIX_CFG (bit 0 enabled,
   bit 3 level).
3. **Ethernet** (`Drivers.CadenceGem`):
   ```
   [gem] ethernet@100000: id 0x0007...., dcfg1 0x........, dcfg6 0x........, 4 queues, non-coherent DMA
   [gem] ethernet@100000: PHY 0x600d84a2 at 1 (BCM54213PE), rgmii-id, address 2C:CF:67:..:..:..
   [net] eth0: Cadence GEM (RP1), address 2C:CF:67:..:..:.., link down, interrupts by RP1 MSI-X
   [net] eth0 (Cadence GEM (RP1)): link up, 1000 Mbit/s full duplex
   [netaddr] eth0: kernel DHCP lease 192.168.1.50/24 via 192.168.1.1 from 192.168.1.1
   ```
   (the DHCP line 30 seconds after networking started, `netdhcp=`).
   Failures: `identification: not a GEM (all ones: RP1 unreachable)`,
   `design: no 64-bit DMA`, `address: no usable Ethernet address`, `PHY
   search: no PHY answers on MDIO (held in reset by RP1 GPIO 32?)`, the
   PHY steps `reset write`, `reset wait`, `autonegotiation start` with
   the PHY's control and status words (high and low 16 bits). If the
   link is up and nothing arrives for 10 s, one line `link up 10 s,
   nothing received: rx 0 tx N fcs F nobuf B ovr O rsr .. tsr .. ncr ..
   cfg .. imr .. bus errors E`: `rx` 0 with `fcs` counting means the
   RGMII delays are wrong; `nobuf` counting means the receive ring is
   not being given back; `bus errors` means the GEM's DMA cannot reach
   RAM (inbound windows); `tx` 0 means transmission never started.
   `gemdebug` logs that line every 10 s. With no card at all the kernel
   DHCP says once: `[netaddr] no network card: no kernel DHCP (netlog,
   netshell) until one appears`.
4. **USB** (`Drivers.Dwc3`, then `Drivers.Xhci`), twice:
   ```
   [dwc3] usb@200000: GSNPSID 0x5533....., design mode 2 (0 device, 1 host, 2 dual), GCTL 0x........
   [xhci] Controller /axi/pcie@1000120000/rp1/usb@200000 (DT snps,dwc3), 2 ports, interrupts, non-coherent DMA
   ```
   Failures: `FAILED at identification (GSNPSID; all ones: RP1
   unreachable)`, `core soft reset (DCTL still resetting after
   100 ms)`; then the xHCI driver's own lines.
5. **The SD card** (`Drivers.Sdhci.Bcm2712`, then `Drivers.Sdhci`):
   ```
   [sdhci] /soc@107c000000/mmc@fff000: BCM2712 cfg: pin select 0x. -> SD, ctrl 0x........ -> card forced present; tree clock 200 MHz
   [sdhci] /axi/mmc@1100000: an SDIO device (Wi-Fi) below it: an SDIO slot
   [sdhci] diskN: SDHC card "...", ... (DT brcm,bcm2712-sdhci) ..., ADMA2, 4-bit high speed at 50 MHz, ...
   ```
   The card runs at 3.3 V high speed; UHS modes are not used. The
   second slot holds the CYW43455 Wi-Fi on SDIO, powered by its WL_ON
   fixed regulator on brcmstb-gpio; its lines (the SDIO card, its
   functions, then `[brcmfmac]`) and what each failure line means are
   in [wireless-brcmfmac.md](wireless-brcmfmac.md), "What a Pi 5 logs".
   Bluetooth (the same chip, on the `brcm,bcm7271-uart` UART) logs
   `[hci_bcm] the Bluetooth UART, operating speed (Bd) 3000000`, `chip
   BCM4345C0`, `loaded brcm/BCM4345C0.hcd` and its local name; the
   failure lines are in [bluetooth.md](bluetooth.md), "Broadcom over
   the UART".
6. **The watchdog**: `[watchdog] BCM2712 PM watchdog at 107D200000
   (brcm,bcm2712-pm), up to 15 s; reset status ...`, armed by default
   as on the Pi 4 (`watchdog=0` leaves it off); `reboot` resets through
   PSCI.
7. **The VideoCore mailbox** (`brcm,bcm2835-mbox`), before the storage
   drivers:
   ```
   [mailbox] VideoCore mailbox, message at bus address 0000.000, firmware revision ........
   [board] Raspberry Pi 5 rev 1.0, ...
   ```
   The message's bus address is its physical address (below 1 GiB). `the
   firmware does not answer: mailbox not used` means the firmware wants
   another address; HDMI audio then stops at its step 2.
8. **HDMI audio** (`Drivers.Bcm2712Dma`, `Drivers.HdmiAudio`; see "HDMI
   audio (Raspberry Pi 5)"), after the mailbox, for a display on HDMI0:
   ```
   [dma] dma@10000: BCM2712 DMA at 0x1000010000, channels 0,1,2,3,4,5 free (40-bit: none), enable 0x........, not coherent
   [dma] dma@10600: BCM2712 DMA at 0x1000010000, channels 6,7,8,9,10 free (40-bit: 6,7,8,9,10), enable 0x........, not coherent
   [hdmi-audio] hdmi0: clocks: HDMI state machine ... Hz, pixel BVB ... Hz, firmware pixel clock ... Hz (from the firmware); audio 108000000 Hz (from the tree)
   [hdmi-audio] hdmi0: display connected, 1920x1080 (2200x1125 total) at 60.000 Hz (measured), 24-bit colour, pixel clock 148.5 MHz (148500... Hz from the timing and frame rate), audio on
   [hdmi-audio] hdmi0: N 6144 CTS 148500 for 48000 Hz (the HDMI table's, TMDS clock 148500000 Hz)
   [hdmi-audio] hdmi0: MAI sample clock 2250/1 of 108000000 Hz, C1 thresholds, audio InfoFrame sent; MAI_CTL 0x... MAI_THR 0x101C1C?? ...
   [dma] dma@10600 channel 6: cyclic, 48 periods of 8192 bytes from 0x... to 0x107C72001C, DREQ 10, CS 0x00FA0301
   [hdmi-audio] hdmi0: DMA moving: 4800 frames in 100 ms = 48000 Hz (48000 expected), MAI_CTL 0x........
   [audio] /dev/audio0: HDMI (hdmi0), 2 channels, 48000 Hz, volume by the mixer
   [hdmi-audio] hdmi1: clocks: ...
   [hdmi-audio] hdmi1: no display connected (HOTPLUG 0x...): no audio on this port
   ```
   (hdmi1 may instead say `held in reset (DVP SW_INIT 0x...)`.) Then
   each sound adds `[hdmi-audio] hdmi0: playing from slot N, DMA in slot
   M, MAI_CTL 0x...` and, half a second after it ends, `stopped after N
   periods in all, MAI_CTL 0x...`. A failure is one line, `[hdmi-audio]
   hdmi0: FAILED at step N (name): ...` with the registers that tell
   why, and the port registers no output:
   - `step 1 (resources)`: a register block missing from `reg-names`;
     `no "dmas" in the tree` is the overlay's `noaudio` (not a failure);
   - `step 2 (clocks)`: no mailbox, or the state machine clock reads 0
     (`hdmiaudio=force` goes on regardless), or no rate for "audio";
   - `step 5 (link)`: the firmware drives the display as DVI;
   - `step 6 (mode)`: the timing registers hold no mode; `(ASSUMED: the
     frame counter did not move)` in the mode line is not a failure but
     means 60 Hz was taken;
   - `step 7 (N and CTS)`, `step 9 (MAI)`: no values for the clocks;
   - `step 8 (DMA)`: no channel, memory or bus address (`[dma] hdmi0:
     FAILED at channel request: ...`);
   - `step 10 (DMA moving)`: the DMA did not move at the sample rate;
     the line has the channel's CS, CB, DEBUG, TI, SRC, DEST, LEN and the
     controller's enable register, then the MAI's and the core's
     registers. CS bit 0 clear: the channel stopped (bit 10 error, then
     DEBUG bits 0-3 say which); CS bit 3 (DREQ) never set with SRC at the
     first block: the MAI asks for nothing (MAI_CTL bit 3 enable, bits
     1-2 FIFO errors).
   `InfoFrame NOT sending` in the MAI line means packet 4 never started
   (the packet RAM's status); audio may still play.

   **Testing it.** Boot with a TV or monitor with speakers on HDMI0
   (the port next to the USB-C socket), then over SSH:
   ```
   mixer -l                  # /dev/audio0 is listed as HDMI
   tone 440 2                # two seconds of 440 Hz
   tone -r 44100 1000 1      # a 44.1 kHz stream (the mixer converts it)
   tone -o /tmp/a.wav 660 2 && play /tmp/a.wav && soundinfo /tmp/a.wav
   mixer 30; tone 440 1      # quieter (the mixer scales the samples)
   ```
   and send the `[dma]`, `[mailbox]` and `[hdmi-audio]` lines and the
   `[audio] /dev/audio0` line from netlog (`grep -E
   'dma|mailbox|hdmi-audio|audio\]' pi5.log`), with what was heard
   (nothing, clicks, the tone, the tone at the wrong pitch).

The kernel debug shell's `devices` lists RP1's peripherals with their
memory (`mem 1f00100000+4000`) and RP1 interrupts (`line 6 level`), and
the driver that took each.

Why TFTP and not HTTP: the Pi 5 bootloader's HTTP boot (`BOOT_ORDER`
mode 7, `HTTP_HOST`, `HTTP_PATH`) fetches `boot.img`, a FAT image of the
boot files, and `boot.sig`. Every HTTP download must be signed: with a
custom `HTTP_HOST` that means an RSA-2048 key of our own written into
the EEPROM (`rpi-eeprom-config -p`), and the key is lost again with the
next official EEPROM update. TFTP needs no signature.
