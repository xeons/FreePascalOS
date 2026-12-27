# Device interrupts and ACPI

<!-- summary: Interrupt dispatch, the ACPI namespace and AML, sleep states, suspend to RAM -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

## Device interrupts

The legacy 8259 PICs are masked; device interrupts go through the I/O
APICs listed in the ACPI MADT (Firmware.Madt, Hal.IoApic). A driver asks
`ConnectIsaInterrupt` (Io.InterruptRouting) for its IRQ: the MADT's
interrupt source overrides give the real input, polarity and trigger
mode, and the driver gets one of the device vectors 0x30-0x3F.
Io.InterruptRouting picks vectors and processors and shares lines; the
hardware is the HAL's (Hal.InterruptController: I/O APIC entries and MSI
addresses on x86-64, GIC SPIs and GICv2m on AArch64). Connections from
several drivers at once are serialized (a spin lock in
Io.InterruptRouting); the I/O APIC's select/window register pairs are
used under a lock of their own, and a processor whose x2APIC id is
above 255, which an I/O APIC entry or an MSI address cannot name
without interrupt remapping, gets its interrupts routed to the boot
processor instead - unless interrupt remapping is on.

**Platform devices' interrupts** (`ConnectPlatformInterrupt` in
Io.PlatformDevices). An extended `Interrupt` descriptor's global system
interrupt is programmed as the descriptor says. A legacy `IRQ`
descriptor goes through the MADT: the override's input, and its
trigger and polarity (else the ISA bus's edge, active high) whatever the
descriptor says, as Linux has always done; IRQ 1 (PS/2 keyboard) keeps
its descriptor's, also as on Linux, for AMD Zen laptops' level, active
low keyboards (`Firmware.LegacyIrqOverrides`, host-tested in `make
touchpad-test`; `PlatformInterruptProgramming` says what was chosen).
For the log, `GetGlobalInterruptState` and `WriteGlobalInterruptState`
give a connected line's vector, processor, trigger, polarity, how often
it fired and its I/O APIC entry as it reads now (mask, Remote IRR,
send pending, destination: `Hal.IoApic.ReadGlobalInterruptEntry`); read
it before a log message is begun.

**Exclusive lines** (`ConnectExclusiveGlobalInterrupt`,
`ConnectPlatformExclusiveInterrupt`): a level line one handler has to
itself and masks while a thread serves the device, Linux's
`IRQF_ONESHOT` without `IRQF_SHARED` (an I2C HID device's line, which
only an I2C read quiets). The connect is refused if another handler is
on the line, and no sharer is let on while it is connected.
`SetExclusiveGlobalInterruptMasked` sets only the entry's mask bit
(`Hal.IoApic.SetGlobalInterruptMasked`, under the register lock with
interrupts off, so from the handler too; the remapped entry format has
the bit in the same place). The handler gone, the line stays masked
until the next handler connects. Only x86-64 masks lines this way
(`GlobalInterruptLinesCanBeMasked`); on arm64 the connect is refused.

**Interrupt remapping** (`Hal.InterruptRemapping`; `Hal.IntelRemapping`
for VT-d's DMAR, `Hal.AmdRemapping` for AMD-Vi's IVRS). Each route takes
an entry of the IOMMU's table holding the vector and the full
destination (32 bits with x2APIC local APICs: VT-d's extended interrupt
mode, AMD-Vi's XTEn with 128-bit entries), and the I/O APIC entry or the
message names the entry instead of a processor:
- VT-d: one table of 4096 entries for every unit; an entry is given out
  once and invalidated by index through the unit's invalidation queue
  (a wait descriptor's status write says it is done); the source id is
  checked (the requester id; the I/O APIC's from the DMAR's device
  scope). The I/O APIC entry carries the format bit and the handle, its
  vector field still the real vector (the I/O APIC matches end-of-
  interrupt messages against it); a message's address carries them, its
  data 0.
- AMD-Vi: a device table covering buses 0 to the MCFG's last, each
  source's own table of 256 entries made when it first connects (DMA
  left untranslated: only the interrupt bits are valid); a message's
  data and an I/O APIC entry's vector field are the index, which for
  the vector's own slot is the vector itself where it is free (the I/O
  APIC's end-of-interrupt matching again); a remapped message reaches
  the local APIC as edge triggered (QEMU's does), which then broadcasts
  no end of interrupt, so a level triggered line's is written to its
  I/O APIC's EOI register (`EndRemappedLevelInterrupt`, the vector in
  service read from the local APIC); the I/O APICs' requester ids
  from the IVHD's special entries; commands (invalidate the device entry
  and its table, completion wait storing a word) through the command
  buffer.
It is turned on where a listed processor's APIC id is above 255 and an
IOMMU can do it; `intremap=on` turns it on wherever it can (the tests:
QEMU's `intel-iommu,intremap=on` and `amd-iommu,intremap=on` with
`kernel-irqchip=split`: serial and keyboard through the I/O APIC, xHCI
and AHCI by message, e1000 by a level triggered line), `intremap=off`
never. After suspend to RAM the IOMMUs are set up again before the I/O
APIC entries are written back. The IOMMUs themselves (registers,
the locked command buffer or invalidation queue, turning them on) are
`Hal.AmdIommuUnits` and `Hal.IntelIommuUnits`, which DMA remapping uses
too (docs/architecture/iommu.md); the IVRS is read by
`Firmware.IvrsTable`, which takes only the IVHD type the first IOMMU is
listed with last, so an IOMMU listed as 10h, 11h and 40h (the
Framework 16's) is one IOMMU, not two.
`make interrupt-remapping-test` (also in `make test`) boots behind each
IOMMU: the console, the e1000's level line (DHCP, ping), AHCI by
message, and ping again after an alarm-woken suspend to RAM. Its handler
runs at device level, where the dispatcher lock cannot be taken, so a
handler that needs to wake a thread queues a deferred call
(Kernel.DeferredCalls); queued calls run at dispatch level from the
dispatch interrupt, before the scheduler picks the next thread.
Signaling an event, taking a spin lock the usual way (the
`*AtCurrentLevel` variants are fine), waiting, logging and heap calls
are all forbidden in a handler: the level change panics in
RaisePriorityLevel. `make interrupt-handler-check` (also in `make test`;
scripts/check-interrupt-handlers.py) follows every handler into the
routines of its unit and fails on any of them, since a handler for a
device QEMU lacks (USB4's) never runs in the QEMU tests.

A **timer** (Kernel.Timers) queues a deferred call once a delay has
passed; the clock interrupt of the processor that set it expires it, as
soon as it is due (see The clock and timers). Drivers use
them to notice what does not happen in time (a disk command that never
completes). Cancelling cannot take back a call that is already queued,
so the routine checks whether its reason still holds.

PCI devices with the MSI capability skip the I/O APIC:
`ConnectPciMessageInterrupt` (Io.PciMessageInterrupts) takes a vector
(`ConnectMessageInterrupt`), programs the device's message address (the
chosen processor's local APIC) and data (the vector), and turns its legacy
interrupt line off. `ConnectPciExtendedMessageInterrupt` does the same
through entry 0 of an MSI-X table (in device memory, found through the
capability's BAR and offset), with every other entry masked;
`ConnectPciInterrupt` prefers MSI-X and falls back to MSI.

Devices without either use their PCI interrupt line (INTA to INTD):
`ConnectPciLineInterrupt` (Io.PciLineInterrupts) reads the device's pin
and looks it up in the routing tables built from the ACPI namespace.
Behind a bridge without a table of its own, the line is swizzled to the
bridge's slot ((pin + device) mod 4), and so on up. It connects the
global system interrupt the line arrives on, level triggered with the
table's polarity (`ConnectGlobalInterrupt`; an ISA IRQ goes through the
MADT's overrides first), and clears the device's interrupt disable bit.
Lines can be shared: a line's vector calls every handler on it, and each
handler checks and quiets its own device. A level triggered line that
nobody quiets fires again as soon as its handler returns, and as equal
priority interrupts are taken highest vector first, it starves every
lower device vector on its processor; `Io.LineInterruptStorms` counts
each line's interrupts and logs once when one fires 20000 times within a
second (`[interrupts] GSI 22 (vector 0x3A) fired 20000 times in one
second: an interrupt storm ...`). The kernel debug shell's `interrupts`
lists each line with its vector, handlers and count.

## The ACPI namespace and its AML

The DSDT and SSDTs hold the ACPI namespace as AML bytecode: devices,
their methods and the operation regions those methods use. The kernel
interprets it (`Firmware.Aml*`) to learn what only the namespace says,
for now the routing of PCI interrupt lines.
- **The interpreter is plain Pascal.** It reaches the machine only
  through `AmlHost` (allocation, system memory, port I/O, PCI
  configuration space, sleeping, the time and a log), so it builds for
  the host too. `make aml-test` (run first by `make test`) loads DSDTs
  captured from QEMU's q35 and i440fx machines (`tools/AmlTest`), with a
  fake configuration space, and compares the namespace size, the routing
  and the PIC-mode link interrupts with the expected output.
- **Values** (`Firmware.AmlValues`) are integers (32-bit for revision 1
  tables), strings, buffers and packages in counted shared storage,
  references (to a node, or to a package element or buffer byte) and
  name paths kept for later lookup.
- **The namespace** (`Firmware.AmlNamespace`) is a tree of four character
  names, looked up with AML's rules (the root, parent prefixes, multi
  name paths, the upward search for single names).
- **Running** (`Firmware.AmlInterpreter`): a table body runs like a
  method at the root, its named object opcodes building the namespace.
  Methods run from the table bytes in a frame of their own (locals,
  arguments, return value), covering:
  - control flow (`If`, `Else`, `While`, `Break`, `Continue`, `Return`);
  - arithmetic, logic and comparisons;
  - strings, buffers, packages, `Index`, `RefOf`, `DerefOf`, `CondRefOf`;
  - conversions, `Concatenate`, `Mid`, `Match`;
  - buffer fields;
  - `Notify`, `Sleep`, `Stall`, mutexes and events (always acquired);
  - `\_OSI` answers for the Windows versions firmware asks about.

  Stores follow ACPI's implicit conversions; a store into a named buffer
  keeps its length and storage, so buffer fields over it stay valid.
  Errors end the evaluation cleanly. So do loops that run too long,
  calls nested too deep or too many (calls take from the loop budget),
  evaluations using more than 128 KiB of stack (operators nested
  hundreds deep), stores through more than 8 references, and copies of
  packages nested more than 32 deep. A nested evaluation (a field's
  `_ADR`) shares the outer one's budget. Tables over 16 MiB are refused;
  the DSDT must have its signature (a wrong checksum is only reported).
  `AmlTest --malformed` (part of `make aml-test`) runs tables
  `tools/AmlTest/make-malformed.py` makes, one per such problem.
- **Fields** (`Firmware.AmlFields`) read and write bits a unit at a time
  (the access width), following the update rule for the bits around
  them. Plain fields go to their region; bank fields set the bank
  first; index fields go through their index and data fields; buffer
  fields go into a buffer. A PCI configuration region finds its device
  from the `_ADR` above it and its bus from `_BBN`. Fields are at most
  64 KiB (ACPICA has no limit; Acer's WMI mailbox field is 4132 bytes), accesses stay inside their region, buffer fields inside their
  buffer, fields through fields nest at most 8 deep, and index and bank
  fields over names that are not fields are left out. Unaligned memory
  accesses go a byte at a time (AArch64 device memory faults on them).
- **Loading** (`Io.AcpiNamespace`) gives the interpreter the kernel as
  its host and loads the DSDT (through the FADT) and every SSDT. It then
  runs the devices' `_STA` and `_INI`, builds the routing and records
  the platform devices (`Io.AcpiDevices`, see "Platform devices"),
  which then become device nodes bound by their drivers (`Io.AcpiBus`,
  [device-nodes.md](device-nodes.md), "ACPI"). The
  interpreter recurses as the AML nests, so it runs on a thread with a
  256 KiB stack (`CreateSystemThread` takes a stack size; a kernel
  thread's exit event is signalled when its routine returns, so it can
  be waited for).
- **Routing** (`Firmware.AcpiPciRouting`): `\_PIC(1)` (I/O APIC mode),
  then the `_PRT` of every PCI root bridge (`PNP0A03`/`PNP0A08`) and of
  the bridges below it that have one (their bus read from their
  configuration space). Each entry names a global system interrupt or a
  link device, whose `_CRS` (`Firmware.AcpiResources`: IRQ and extended
  interrupt descriptors) gives the interrupt, trigger and polarity. A
  link not yet connected gets the first interrupt its `_PRS` offers,
  through `_SRS`.

## ACPI events, sleep states and shutting down

- **Fixed hardware** (`Io.AcpiHardware`). The FADT names the PM1 event
  and control blocks, the GPE blocks, the SCI, the SMI command port and
  the reset register. Registers come from their generic address where
  given, else from the older I/O port fields. Entering ACPI mode writes
  ACPI_ENABLE to the SMI command port and waits for SCI_EN.
- **Events** (`Io.AcpiEvents`). The SCI (its ISA IRQ through the MADT's
  overrides, else level triggered and active low; shareable) is handled
  in two halves.
  - The interrupt handler clears and notes the power and sleep button
    statuses, and disables each GPE that fired (it may be level
    triggered).
  - A deferred call then wakes the event thread, which runs AML on a
    256 KiB stack. A GPE runs `\_GPE._Lnn` (then its status is cleared)
    or `_Enn` (cleared first), and is enabled again.

  Only GPEs with a method are ever enabled. The AML's `Notify` reaches
  the kernel through `AmlHost.Notify`. 0x80 to a power or sleep button
  device the `button` driver has (`PNP0C0C`, `PNP0C0E`: buttons with
  control methods) is a press; other notifications are logged. The
  fixed buttons are enabled when the `button` driver has their nodes
  (`LNXPWRBN`, `LNXSLPBN`, made from the FADT's flags), so
  `driver.disable=button` leaves the power button alone. Button presses go to the power
  policy `Kernel.Startup` gives: the power button powers off. The
  interpreter is not reentrant, so all AML after loading runs under one
  lock (`LockAmlInterpreter`).
- **Sleep states** (`Io.AcpiSleep`). A state's SLP_TYP values come from
  `\_Sx`. Entering one evaluates `\_PTS`, clears the status and writes
  the types, then SLP_EN, into the PM1 control registers. S5 (soft off)
  and S3 (suspend to RAM, below) are entered; S1, S2 and S4 are not.
  Resetting uses the FADT's reset register, then `HalResetMachine` (the
  keyboard controller, then port 0CF9h).
- **Shutting down** (`Processes.Shutdown`). The power button,
  `CallShutdown` (root only: `poweroff`, `reboot`, `halt`) and the
  kernel debug shell (`poweroff`, `reboot`) can start it; the first
  request wins. A thread of its own:
  0. if a process watches for shutdowns (`CallWatchShutdown`: the
     service manager), signals its event and waits up to 30 seconds for
     it to end, so the services stop in the reverse of their start
     order (see "Startup, services and sessions");
  1. asks every user process to end (reason shutdown, see
     "Notifications and requests to end": those that do not take it end
     at once with status 143), waits up to five seconds, then ends what
     is left and waits five more;
  2. syncs the volumes;
  3. writes the closing summaries;
  4. enters S5, resets or halts.

  The phase 1 thread, seeing init end during a shutdown, leaves the rest
  to it.

## Suspend to RAM

**Wake sources** (`Io.AcpiWake`, `Firmware.AcpiWakeDevices`). Devices
with a `_PRW` (its GPE, or a GPE block device's, the deepest state it
wakes from, its power resources), classified by id (power and sleep
buttons, lid) or as PCI functions under a root bridge by class (USB
controllers, network cards; by the names firmware gives them where the
class is not known), and the battery backed clock's alarm. Buttons, the
lid and USB wake by default; network cards and the rest do not
(`CallSetWakeSource`, `powerstat --wake`). The alarm is a time
(`CallSetWakeAlarm`, `suspend -t SECONDS`; the CMOS alarm registers,
matched daily, so within a day on a PC; the PL031's match register on
AArch64), used once. Going to sleep: before `\_PTS`, each enabled device
that can wake from S3 gets its power resources on, `_DSW(1, 3, 0)` (or
`_PSW(1)`) and its PCI function's PME enabled; the alarm is written;
then, with interrupts off right before the sleep types, every GPE is off
and cleared but the wake devices', and the fixed power button and (with
an alarm) the clock's event (`RTC_EN`) are enabled. Waking, before the
status is cleared, what woke it is noted (the power button, `RTC_STS` or
the alarm flag, a wake device's GPE status: `[acpi] woken by ...`, and
`WokeLast` in `CallListWakeSources`), and the devices are disarmed. The
runtime GPEs come back with ACPI's other enables.

**Memory type ranges** (`Kernel.Arch.MemoryTypeRanges`). The boot
processor's MTRRs (default type, fixed and variable ranges) are read at
start; every processor that starts or wakes compares its own with them
and writes them where they differ, by the manual's procedure (caches
off and flushed, translations flushed, MTRRs off, written, on again).
QEMU's firmware leaves them differing on the secondary processors at
start and cleared on every processor after waking (each a log line,
`memory type ranges set to the boot processor's`).

S3 turns every processor and device off; only memory keeps its
contents. Waking, the firmware starts the boot processor at the FACS's
waking vector, and every device starts from its reset state: the kernel
brings everything back from what memory still holds. `Processes.Suspend`
runs it on a thread pinned to the boot processor:
1. `\_PTS(3)` and the S3 types; the volumes are synced.
2. Every power handler suspends (`Io.PowerManagement`, by stage, last
   first).
   - **Services:** the block I/O gate in `Io.BlockDevice` stops new
     requests and waits for those in flight; the audio framework stops
     its outputs and inputs and pauses its threads.
   - **Devices:** drivers quiet their hardware (AHCI stops its ports,
     NVMe is told to shut down).
   - **Platform:** PCI configuration space is saved.
3. Processors (`Kernel.ProcessorPower`).
   - Every other processor freezes in its dispatch interrupt, where it
     holds no spin lock: it stops answering TLB shootdowns (see above),
     saves its state (`Kernel.Arch.Suspend`:
     callee-saved registers, stack, flags, FS and swapped GS bases, the
     priority level, FPU state, like `setjmp`) and halts. On AArch64 the
     saved state holds V0-V31, FPCR and FPSR too: the kernel saves them
     only at a thread switch, and the thread the processor froze in the
     middle of would lose them when CPU_OFF turns it off.
   - Freezing is a handshake on each processor's `FreezeState`: the boot
     processor asks (Requested); the processor commits by
     compare-and-exchange (Freezing), then says Frozen. One that does
     not get to its dispatch interrupt within a second (held at a raised
     level, say) is called off by the opposite exchange (Requested back
     to Running), which settles it either way: it never freezes late,
     or it already committed and is waited for. The suspend is then
     given up and the processors that did freeze are started again.
   - A frozen AArch64 processor whose CPU_OFF the firmware refuses says
     so (HeldOn) and waits in place to be let go; a CPU_ON the firmware
     refuses (ALREADY_ON while it is still on its way off, which is not
     a start) is tried again.
   - The boot processor saves the I/O APIC entries and its own state,
     points the waking vector at the start-up page (the trampoline that
     starts secondary processors), pauses the clock as the very last
     step, with interrupts off and the others frozen (nothing reads the
     clock after the pause, so the uptime it continues from after waking
     is not behind any time already given out), and writes the sleep
     registers.
4. Waking, the trampoline takes the boot processor to 64-bit mode and
   `WakeEntry`.
   - It reloads its page tables, descriptor tables (kept in memory; the
     TSS made available again), processor block, interrupt table, PAT
     and system call registers.
   - Its interrupt hardware comes back: the legacy PICs masked, the
     local APIC, the I/O APIC entries; the clock continues from where it
     paused and its clock interrupt starts again (each other processor
     starts its own as it wakes).
   - It resumes its saved state, then starts each frozen processor
     again (INIT, STARTUP), which resumes inside its dispatch interrupt.
     They share one wake stack until they resume, so each is waited for
     (it says Running once off it) before the next is started; one that
     does not come back within ten seconds is a panic.
     The priority level (CR8, which a woken processor has at 0) comes
     back with the rest: a processor resumed in its dispatch interrupt
     goes on at dispatch level, holding the dispatcher lock and perhaps
     switching threads. At level 0 a clock interrupt there would start
     the dispatch interrupt again on top of itself, waiting forever for
     the lock its own processor holds, and every other processor after
     it. The interrupt flag, off in the saved state, is turned on again
     as it was in the dispatch interrupt.
5. The wall clock is read again (the uptime leaves the sleep out), and
   every power handler resumes, first stage first:
   - **Platform:** PCI configuration (BARs, bridges, capabilities, then
     the command register) and the MSI-X tables, which live in device
     memory.
   - **Firmware:** ACPI mode, `\_WAK(3)`, the button and GPE enables.
   - **Buses:** xHCI's rings are emptied in their pages and the
     controller runs again. Each device is set up again on its port: a
     slot, its address, its configuration, every endpoint it had open
     (recorded when opened), then the class driver's part (boot
     protocol, the streaming setting, clearing a disk's "unit
     attention"), then the interrupt reads.
   - **Devices:** AHCI ports pointed at their command lists again; NVMe
     queues emptied and recreated; virtio reset, its features and queue
     given again; HD Audio's controller reset and codec paths set up;
     AC'97's codec and list; the network cards reset and set up again
     (same adapters; the link coming back is announced); the serial
     port; the PS/2 controller; each
     Bochs display's mode registers (the mode it had, the firmware's or
     one a program set) and the console redrawn from its copy.
   - **Services:** block I/O open again; audio volumes set again and
     capturing restarted.

`suspend` (root only, `CallSuspend`), the kernel debug shell's
`suspend` and the desktop's Suspend (through the session manager, which
is root) start it. The input test suspends a machine with AHCI,
virtio, NVMe and USB disks and HD Audio, AC'97 and USB audio, wakes it
(`system_wakeup`), then reads every disk raw, writes and reads back
files on three volumes, plays a tone on each sound output (recorded and
checked), checks the display, and waits for the e1000e, e1000 and
RTL8139 to announce their links up again. `make suspend-stress`
(scripts/stress-suspend.py, not part of `make test`) suspends and wakes
the same machine over and over (ROUNDS, 30 by default), waking it at
once, after a moment or after two seconds, and with POINTERS=1 checks
the PS/2 mouse and USB tablet after each wake; a wake that does not
come back is reported with each processor's registers, local APIC and
stack. A background `timetest --watch` reads the uptime all the time
across every round and must report that no read went back.

On AArch64 the kernel option `suspendtest` (Kernel.Arch.SuspendSelfTest,
in the arm64 boot tests) also holds the last processor at dispatch level
past the freeze timeout during a first suspend, which must be called off
and leave that processor running threads, and keeps distinctive values
in every FP/SIMD register (and FPCR, FPSR) of a busy thread on processor
1 across a second one (SuspendSelfTestFpu.s), which must find them all
unchanged.

`make aml-test` also checks the sleep states (S3, S4, S5 on both QEMU
machines) and the GPE methods the tables have. The input test plugs a
processor in, which raises GPE 2: the `_E02` method notifies the new
processor's device, which the kernel logs. It then presses the power
button (`system_powerdown`) and expects the programs to end, S5, and
QEMU exiting by itself with status 0. coretest checks that `poweroff`,
`reboot` and `halt` refuse anyone but root.

## Suspend to idle

Machines without S3, or whose FADT sets `LOW_POWER_S0_IDLE_CAPABLE`
(bit 21: the firmware expects modern standby; the Framework Laptop 16
has no S3 at all), sleep in S0 instead: every program frozen, the
devices in their low power states, every processor in its deepest idle
state, until a wake source fires. `Processes.Suspend.SuspendSystem`
chooses as Linux does (`PreferredSuspendWay`: idle when the flag is set
or there is no S3, RAM otherwise); `CallSuspend`'s argument asks for one
(`SuspendWayAbiAutomatic`, `Ram`, `Idle`; the second argument, for
tests, wakes a suspend to idle by a timer). `suspend --idle`
(`--wake-after-ms MS`), the debug shell's `suspend idle [MS]`, the lid
and the desktop's Suspend (automatic) start it. Linux's
`kernel/power/suspend.c`, `s2idle.c` and `drivers/platform/x86/amd/pmc`
(GPL-2.0-only) were read for behaviour only.

`Processes.SuspendToIdle.RunSuspendToIdle`, on the suspend thread:

1. **Programs frozen** (`Processes.ThreadControl.FreezeUserThreads`): a
   flag every user thread's return-to-user safe point looks at (the same
   one a suspension waits at); each other processor gets a dispatch
   interrupt so a thread running in user mode stops at once; a thread
   blocked in the kernel stops when its call returns (a call cut short
   runs again afterwards). Thread suspend counts are not touched;
   `ThawUserThreads` lets them all go. The volumes are synced and the
   backlight turned off (the panel keeps its power in S0).
2. **Wake requests armed** (`Io.IdleWake`): from here on a request
   counts, so a key pressed while the devices go down wakes the machine
   as soon as it sleeps.
3. **Devices** (`Io.PowerManagement`, `SetSuspendKind(SuspendKindIdle)`;
   handlers ask `SuspendingToIdle`): block I/O and audio stop; NVMe shuts
   down; iwlwifi stops its firmware (or WoWLAN); I2C-HID devices sleep
   (their thread sends SET_POWER sleep and turns a sensor off; resuming it
   sets the I2C controller up again, powers on, gives a touchpad its
   mode); the xHCI controller tells each device with the remote wakeup
   attribute it may wake (`SET_FEATURE(DEVICE_REMOTE_WAKEUP)`), halts,
   and sets every port's wake bits (`WCE`, `WDE`, `WOE`; sticky, cleared
   again on resume); last the PCI configuration is saved and the
   functions whose drivers allow it (`AllowPciLowPowerInIdle`: NVMe,
   xHCI, iwlwifi) go to D3hot (`[pci] N functions put in D3hot`).
   Resuming, they come back to D0 (10 ms) before their configuration is
   restored, and every driver resumes as after S3 (xHCI resets and sets
   its devices up again). ACPI's resume (`\_WAK`) is skipped.
4. **Wake sources** (`Io.AcpiWake.ArmIdleWakeSources`): the enabled
   devices that wake from S0 get `_DSW(1, 0, 0)` and PME, and the alarm
   is written. `Io.AcpiEvents.EnterIdleWakeEnables` leaves on only their
   GPEs, the GPEs drivers took (the embedded controller's: its queries
   carry the lid and the power button on laptops) and the fixed power
   and sleep buttons (and `RTC_EN` with an alarm). In this mode the SCI
   handler turns the fixed events and an armed GPE into wake requests,
   and a power or sleep button's Notify (`PNP0C0C`, `PNP0C0E`) wakes
   instead of shutting down.
5. **The firmware told** (`Io.LowPowerStandby`): the LPS0 device
   (`PNP0D80`, found at start: `[standby] LPS0 device ...: Microsoft
   functions 0x.., AMD functions 0x..`, or `no LPS0 device`) gets its
   `_DSM` calls in Linux's order (`Power.StandbyCalls`, host tested):
   AMD (UUID `e3f32452-febc-43ce-9039-932122d37721`, revision 0)
   display off 4, Microsoft (`11e00d56-ce64-47ce-837b-1f898f9aa461`)
   display off 3, AMD entry 2, Microsoft modern standby entry 7, sleep
   entry 5; coming out Microsoft 8, AMD exit 3, Microsoft 6, display on
   4, AMD display on 5. Intel machines use `c4eb40a0-6cd2-11e2-bcfd-
   0800200c9a66` (revision 1) instead. Only functions the device lists
   (function 0's mask, bit 0 required) are called; each call is logged.
6. **The AMD PMC** (`Drivers.AmdPmc`, mailbox protocol in
   `Drivers.AmdPmcMailbox`, host tested): found at start only with an
   `AMDI0005`-`AMDI000A` device and a known root complex (00:00.0
   1022:1630, 14B5, 14D8, 14E8); its base is read through the SMN index
   pair at 60h/64h (`13B102E8`, `13B102EC`) and mapped; the response
   register must not read all ones and `GET_VERSION` must answer before
   anything else is sent (`[pmc] AMD PMC (Phoenix, \_SB_.PEP_
   AMDI0007): mailbox at ..., SMU firmware 76.x.y`). Going in: the
   statistics table's address (asked once), its logging reset and
   started, the FCH's S0i3 counters (FED81100h + 30h-3Ch, 48 MHz) read,
   and `OS_HINT` 1. Coming out: `OS_HINT` 0, the statistics dumped and
   read, and logged: `[pmc] S0i3 reached: 1834 of 1902 ms in S0i3 (SMU),
   hints 3, S0i2 0 ms, 1833 ms (FCH), idle mask 0x...` or `S0i3 NOT
   reached`, where the idle mask's clear bits name the blocks that kept
   the package awake.
7. **Asleep**: `Kernel.IdleStates.SetDeepestIdleRequested` makes every
   idle processor take its deepest state (its timer's rule still holds);
   the thread waits for a wake request (`[power] asleep (suspend to
   idle)`). The requests: the SCI (power and sleep buttons, the alarm, an
   armed GPE), a key press (PS/2 or USB keyboard driver), the lid's
   Notify (`Power.Platform`), the test timer. A request its check says
   no to (the lid's Notify with `_LID` still closed: the controller's
   chatter) sends the machine back to sleep.
8. Coming out, the same in reverse, and `[power] woke from suspend to
   idle after N ms: the power button` (with the GPE for a device). The
   platform thread, which keeps running, leaves the devices alone
   meanwhile (`DevicesAreSuspended`). `CallGetPlatformState` gives the
   last sleep (length, reasons, S0i3 reached and for how long).

**Tests.** `make suspend-idle-test` (`scripts/test-suspend-idle.py`,
not part of `make test`; `ACCEL=kvm`): a q35 machine with four
processors, NVMe, xHCI with a tablet and HD Audio suspends to idle three
times, woken by the test timer, by a PS/2 key (`sendkey`) and by the
power button (`system_powerdown`, which must not turn it off); after
each the shell must answer, a file be written, synced and read back, and
the log say what woke it; nothing may panic and the boot's self tests
must have passed. `make laptop-platform-test` checks the LPS0 call order
for AMD and Intel and with partial masks, and the PMC mailbox's register
writes against a played mailbox (busy, timeout, a refused message).
