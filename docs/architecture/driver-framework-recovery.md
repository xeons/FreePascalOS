# Driver framework: hot swap, recovery and checking mode (DRAFT design)

<!-- summary: DRAFT: hot swap (the resource ledger, rundown protection, the grace period, swapping a driver, what cannot be swapped), recovery (failures, what recovery does, health reporters, fencing, hardware error records, faults in kernel-mode code, tests), checking mode and fault injection -->

Status: **DRAFT**, like the rest of the [driver framework](driver-framework.md)
design, of which this is a part: how a driver is replaced while the
system runs, how a failed one is recovered, and the checking mode that
finds driver bugs before they reach hardware. What is built of it is in
[the status note](driver-framework-status.md).

## Hot swap

Unloading code that something still runs crashes the kernel. Three
mechanisms keep that from happening.

### 1. A resource ledger

Everything a driver takes from the kernel is recorded against the
device node it took it for, or against the module for global things:

- interrupt connections, GPIO interrupt lines and timers;
- threads, deferred work items and wait registrations;
- DMA buffers, device memory mappings and pool allocations;
- device files, block devices, network adapters, sound and input
  devices;
- power handlers;
- firmware requests;
- registered class drivers (USB class, I2C-HID consumers) and log
  sources.

These are the routines drivers already call (`ConnectPlatformInterrupt`,
`RegisterPowerHandler`, `RegisterUsbInterfaceDriver`, `RequestFirmware`,
...). They gain an owner. After `RemoveDevice`, the device manager
checks the ledger. Anything left is released by the kernel and logged as
a leak (`driver nvme left 2 DMA buffers on 02:00.0: freed`). A module
whose devices are all removed and whose ledger is empty can be unloaded.

This is Linux's `devm_` resources and Windows' driver framework object
tree. It is also worth having on its own: it finds driver leaks before
modules exist.

### 2. Rundown protection

Calls into a driver come through the device manager, the frameworks and
the interrupt dispatcher:
- I/O requests from device files;
- network transmits;
- sound buffers;
- power callbacks;
- interrupts.

Each call takes a **rundown reference** on the device node. `StopDevice`
first closes the node to new calls, waits until the references in
flight drop to zero, then calls the driver. Requests that arrive after
that fail with "device is stopping" (or are held, for a swap, see
below).

The module holds one reference per bound device. It can't be unloaded
while any device it drives exists.

### 3. A grace period before code is freed

After the last device is removed and the exit routine has run, no new
calls can enter the module. A thread could still be in the middle of
returning through its code, though: an interrupt handler's epilogue, a
timer callback's last instructions. The loader therefore marks the
module's pages not executable only after a **grace period**: every
processor has passed through the scheduler once. This is the same idea
as Linux's RCU, and it costs a few milliseconds. Only then are the pages
freed.

### Swapping a driver

`drivers reload wifi-intel` (or installing a new version):

1. Load the new module beside the old one. Two versions can be resident
   because each is linked separately; their symbols are private to each
   module.
2. For each device the old driver runs:
   1. close the node to new requests and **hold** them, rather than
      failing them;
   2. wait for rundown;
   3. call the old driver's `StopDevice`;
   4. call the new driver's `AddDevice` and `StartDevice`;
   5. release the held requests to the new driver.

   If the new driver fails to start, it is dropped and the old one is
   started again. The node, its resources and its device file name stay
   the same throughout.
3. Unload the old module after the grace period.

What doesn't survive a swap is driver-private state: an established
Wi-Fi association, a Bluetooth pairing session, a camera stream. Each
reconnects. The frameworks above the driver (the wireless service, the
sound framework) already handle an adapter going away and coming back,
from firmware restarts and USB unplugs. A swap looks the same to them.
Keeping such state across a swap (Windows does a little of this for
storage) is not planned.

Open device files are a choice. The first version **revokes** them:
reads and writes return "device gone", and programs reopen the device,
as they must after an unplug anyway. Handles that are held during the
swap, and continue with the new driver, are a later step, worth it for
disks and sound.

### What cannot be swapped

- The core (by definition).
- A driver under the mounted system volume, or under the swap device if
  one exists. `drivers unload nvme` answers "the system volume is on
  /dev/disk0: reboot to replace this driver".
- A driver whose `StopDevice` fails or doesn't return: after a timeout,
  the node is marked failed and the old module stays loaded, never
  unloaded. Correctness beats freeing memory.

## Recovery

Hot swap replaces a driver that works. Recovery replaces one that has
failed, without the user doing anything. Other systems do it in
pieces:

| System | What it recovers |
|---|---|
| Windows | GPU hangs, through Timeout Detection and Recovery: the display driver is reset and the desktop flickers |
| Linux | some faults with an "oops": the thread dies, the kernel goes on, tainted; also NVMe controller resets, PCIe error recovery (AER) and Wi-Fi firmware restarts |
| MINIX 3 | crashed drivers, restarted by its "reincarnation server", since its drivers run as processes |

Our Intel Wi-Fi driver already restarts its firmware after an error (at
most 3 times in a row). The framework makes that the rule for every
driver.

### What counts as a failure

| Failure | Detected by |
|---|---|
| **Hang:** a request not completed in time | a per-device request watchdog (each framework sets its limit: 30 s for a disk command, 2 s for a display flip, 5 s for a sound buffer) |
| **Hang:** a driver thread or callback that never returns | the device manager's watchdog on `StartDevice`, `StopDevice` and power routines; the scheduler's per-thread run-time check |
| **Interrupt storm:** a line that fires with nothing handled | the interrupt dispatcher (counts unhandled interrupts per line, as Linux's "nobody cared" does) |
| **Device error:** firmware error, controller fatal status, PCIe AER, a device that answers all-ones | the driver reports it (`ReportDeviceFailure`); the PCI core sees all-ones reads and AER |
| **Fault in driver code:** page fault, general protection fault, divide error, failed assertion | the exception handler, which knows each module's code range |
| **Device gone and back:** USB re-enumeration, a PCIe link that dropped | the bus driver |

### What recovery does

For one device (a driver that runs several devices keeps the others
running):

1. **Fence the device.** Close the node to new requests, holding them as
   in a swap. Turn off its interrupts. Clear bus mastering. With the
   IOMMU, move the device to a blocking domain, so hardware still
   running can't write into memory that gets freed; without one, DMA
   memory is not freed until the reset in step 4 has succeeded. Swap
   the driver's register mappings for the **fence page** (see
   "Fencing" below).
2. **Stop the driver.** Call `StopDevice` with a short timeout. If it
   can't run (the driver faulted) or doesn't return, skip it: the device
   is reset anyway.
3. **Reclaim.** The resource ledger frees everything the driver took for
   that device: threads, timers, DMA buffers, mappings and allocations.
   This is why the ledger is needed: without it, recovery would leak
   every time.
4. **Reset the hardware,** with the strongest reset the bus offers:
   - PCI function-level reset, else a secondary bus reset of its bridge,
     else the D3cold/D0 power cycle (ACPI `_PR3`, `_RST`);
   - a USB port reset;
   - for an I2C device, its power method or reset GPIO;
   - the driver's own firmware restart where the hardware has one.
5. **Restart.** Load a fresh copy of the module if the failure may have
   damaged its data (a fault in its code, or a hang), so its global
   variables start clean. Then `AddDevice` and `StartDevice`, and
   release the held requests.
6. **Tell the frameworks and the user.** The frameworks see an adapter
   go and come back, as on unplug (the wireless service reconnects;
   sound reopens its stream). The log says what failed and what was
   done. A recovered display, disk or network shows a short desktop
   notice.

**Limits:** 3 recoveries in 10 minutes for one device, with a doubling
delay before each (1 s, 2 s, 4 s). After that, the
driver is disabled for that device until reboot, the device shows as
failed in Device Manager, and the notice offers to report it. The same
driver failing on its first start at the next boot falls under "last
known good". Devices joined by a **partner** link are recovered
together.

### Health reporters (added by the survey)

A full restart is the heaviest answer, and for most real failures a
driver knows a lighter one: restart the firmware, reset one queue,
re-train a link. Linux gives network drivers a place to put that
knowledge, devlink health reporters (`net/devlink/health.c`,
`Documentation/networking/devlink/devlink-health.rst`); here every
driver has it.

A driver registers named **health reporters** for a node. Each has up
to three routines and a few settings:

```pascal
THealthReporter = record
  Name: PChar;                { 'firmware', 'tx-queue', 'link', 'engine' }
  Diagnose: TDiagnoseRoutine; { describe the current state as text and values; changes nothing }
  Dump: TDumpRoutine;         { collect what a bug report needs: registers, a firmware crash log, ring contents }
  Recover: TRecoverRoutine;   { try to fix it; says whether it worked }
  GraceMilliseconds: QWord;   { minimum time between automatic recoveries }
  AutoRecover, AutoDump: Boolean;
end;

procedure ReportHealth(Node: PDeviceNode; Reporter: PHealthReporter; Text: PChar; Context: Pointer);
```

When a driver detects trouble it calls `ReportHealth` (from any
level: the report is queued, and the routines run on a worker thread
at passive level). The framework then:

1. counts the error and logs it against the node;
2. with `AutoDump`, runs `Dump` and saves the result (a file under
   `/var/log/devices/NODE/`, a few kept per reporter), once per
   failure, before anything is reset;
3. with `AutoRecover`, and outside the grace period, runs `Recover`;
4. if `Recover` is missing, fails, or the reporter fires again within
   its grace period, goes on to the **recovery ladder** above (fence,
   stop, reclaim, reset, restart), which is the last rung for every
   driver.

So the ladder as a whole is: the reporter's own recovery; a restart
of the driver with a device reset; the same with a stronger reset;
disable. Failures the framework detects itself (a request watchdog, a
fault in driver code) enter at the second rung, but first run the
dumps of the node's reporters where the driver is still in a state to
be called.

What this gives beyond recovery:

- **Bug reports with content.** A dump is taken at the moment of
  failure, by code that knows the device, and is attached to the
  hardware report.
- **One place to look.** Device Manager's Health tab lists reporters
  with their counts and lets a person run diagnose, dump and recover
  by hand; `drivers health` does the same.
- **Testability.** Fault injection can fire a reporter on demand
  (`driver.inject=NAME:report=firmware`), so recovery paths that real
  hardware exercises once a month run in every test.

The Intel Wi-Fi driver's firmware restart (three tries) is exactly a
reporter's `Recover` with a limit; the graphics scheduler's job
timeout, an NVMe controller's fatal status and a Type-C port
controller's hang are the others that exist or are planned.

### Fencing (added by the survey)

Fencing must hold against the old driver's own code as well as the
device, because a thread of a driver being recovered may still be
running: a worker in the middle of a register sequence, a timer about
to fire. Rundown stops new calls *into* the driver; it can't stop
what is already inside. So, when a node is fenced:

- its interrupt sources are masked and its timers and work items
  cancelled or held through the ledger;
- every register mapping the driver obtained for the node is switched
  to the **fence page**: reads return all ones, which is what a
  removed PCI device returns and what every driver must already
  survive for surprise removal; writes are discarded. The driver's
  pointers stay valid, so nothing faults, but the old instance can no
  longer touch hardware that a new instance is about to own;
- port I/O and bus client calls (USB transfers, I2C messages) made
  with the old instance's node context fail with "device fenced";
- DMA is blocked as described above.

Rust for Linux reaches the same end with types (`Devres` and
`Revocable`, `rust/kernel/devres.rs`, `rust/kernel/revocable.rs`: a
resource is unusable after unbind because the wrapper says so at
compile time). We can't have the compile-time check in Pascal; the
fence page gives the run-time effect with no cost on the normal path.

A consequence for driver authors, checked in checking mode: every
KPI routine that touches hardware takes the node (or something
obtained from it), never a bare address, so that there is always
something to fence.

### Hardware error records (added by the survey)

Hardware reports its own faults through several unrelated channels,
and today the kernel hears almost none of them. The framework
collects them into one stream of **hardware error records**, as
Windows' WHEA and Linux's RAS code and APEI support do
(`arch/x86/kernel/cpu/mce/core.c`, `drivers/acpi/apei/ghes.c`,
`drivers/pci/pcie/aer.c`, `Documentation/admin-guide/RAS/`).

| Source | What it reports | Today |
|---|---|---|
| Machine checks (x86) and the ARM equivalents (synchronous external aborts, SError) | processor, cache, bus and memory errors, corrected and uncorrected | x86-64: records (phase 9a); arm64's synchronous external aborts and SErrors still panic |
| PCIe advanced error reporting and downstream port containment | link and transaction errors per function | records and recovery where `_OSC` grants them (phase 9a) |
| ACPI platform error interface (the HEST, BERT and generic error source tables; firmware-first errors delivered by interrupt, NMI or polling) | whatever the firmware saw first: memory, PCIe, processor; errors from the previous boot | records (phase 9a); SDEI, SEA and SEI notified sources polled |
| IOMMU faults | a device's DMA outside its domain | read every 100 ms, logged per function (rate limited), the driver's handler called, a storm fenced (`Io.DmaRemapping.ReportDmaFault`); not yet a hardware error record |
| Storage: NVMe critical warnings and its error log, SATA SMART thresholds | failing media | none |
| USB: repeated transaction errors, over-current on a port | bad cables, ports, hubs | logged by the hub driver |
| Thermal trips, a watchdog reset noticed at the next boot, the embedded controller's fault flags | | partly |

A record has: the time, the source, a severity (**corrected**,
**recoverable**, **fatal**, **informational**), the device node it is
attributed to where one can be found (a PCI address, a memory
module's slot from SMBIOS, a processor), the decoded fields, and the
raw bytes. Records go to the log's System channel under the source
`hardware`, are kept for the report, and feed three things:

- **recovery:** a recoverable error attributed to a node enters that
  node's recovery (for PCIe, through the driver's error routines if
  it has them: class survey, "PCI and PCI Express");
- **Device Manager:** counts per device, with a warning state when
  corrected errors pass a rate;
- **the user:** a fatal error that the machine survived (or that the
  firmware recorded before a reset) is shown at the next login, in
  words: "The system restarted because of a hardware error in memory
  module DIMM A2", not a hex code.

A fatal machine check still stops the machine, as it must; the gain
is that the panic names the component and the record survives in the
firmware's boot error record table where the platform has one.

Built in phase 9a: [hardware-errors.md](hardware-errors.md).

### Faults in kernel-mode code: when they can be survived

A fault in a driver running in the kernel can only be survived if the
kernel's own state is still consistent. The handler decides:

- **Recoverable:**
  - the faulting instruction is in a module's code, or in a KPI routine
    it called, at passive level;
  - the thread holds no spin lock and no core mutex (the kernel already
    tracks the lock depth for its "no log message around waits" rule;
    the check extends that);
  - and the call came in through a rundown boundary (every entry from
    the device manager or a framework).

  The thread is unwound to that boundary: each entry records a recovery
  point, like a `setjmp`, and the call returns "device failed". If the
  thread is the driver's own, it ends. Mutexes the driver itself owned
  are released by the ledger.
- **Not recoverable:**
  - a fault at raised level or with a core lock held;
  - in an interrupt handler of the core;
  - or a corrupted kernel data structure (a pool check fails).

  This is still a panic, but the panic names the module, its version
  and the device, and the next boot treats it as "last known good"
  does.

A driver that writes through a wild pointer into kernel memory can't be
caught this way in the kernel. Three hardenings narrow it, in order of
cost:

1. **Separated allocations.** A module's pool allocations and data
   section live in their own pages, with guard pages between modules,
   so a stray write is likelier to fault than to corrupt.
2. **Protection keys for supervisor pages** (Intel PKS, available on
   the MSI's Alder Lake; check AMD's support before relying on it). The
   core's data is tagged with a key the module's code doesn't hold.
   Entries into and out of a module switch the key, so a module's write
   to core data faults instead of corrupting it. It is cheap at run
   time, but only possible on hardware that has it.
3. **User mode.** The driver host isolates the driver completely; a
   crash restarts the host. This is the only full isolation, and the
   right home for drivers that don't need the kernel's speed.

### Tests

- QEMU, with modules that fail on purpose (a test module and a fault
  injection option on real drivers: `driver.inject=virtio-net:fault-after=1000`):
  - a NULL dereference in the transmit path: the network pauses,
    recovers, the ping resumes, nothing leaks;
  - a hung request: the watchdog fires, the device is reset and
    restarted;
  - an interrupt storm;
  - a fault with a spin lock held: a clean panic that names the module;
  - three failures in a row: disabled, with a notice;
  - recovery of USB storage while files are open, which return errors
    and can be reopened.

### As built (phase 9)

What exists, and where it parts from the plan above.

**Failure reports and the ladder** (`Io.DeviceRecovery`,
`Io.RecoveryPolicy`). `ReportDeviceFailure(Node, Kind, Text)` may be
called at passive or dispatch level: it puts the report in a
spin-locked ring of 32 (a second report for a node already queued is
folded into the first) and wakes the `DeviceRecovery` thread, which
does everything else. Kinds: a request that did not complete in time,
a driver call that did not return, a device error, a health
reporter's escalation, a fault in the driver, a bus error, an
interrupt storm, an injected failure. The budget is per node: 3
recoveries in 10 minutes, waiting 1, 2 and 4 s before each; the first
attempt asks the bus for the function's reset, later ones for the
bus's. Past the budget the node is **disabled until reboot**
(`Io.DeviceStopping.DisableFailedNode`: stopped as an unbind where it
can be, else failed where it stands, its requests failing, fenced and
held with DEVICE-DISABLED/RECOVERY-LIMIT, or DEVICE-DISABLED/DRIVER-HUNG
for a call that never returned, the reason in the log, the device
events and the node). A start a fault unwound fails with
DEVICE-FAILED/DRIVER-FAULT, and a node its recovery stopped says
DEVICE-STOPPED/RECOVERING until it starts again. The node's state is in properties, so
`devices show` and Device Manager read it with no ABI change:
`recovery.state` (recovering, recovered, disabled), `recovery.count`,
`recovery.recovered`, `recovery.in-window`, `recovery.last-failure`,
`recovery.last-detail`.

A restart (`RecoverNodeByRestart`) is the device action restart's
plan: what depends on the node stopped, its class devices held (disks,
network adapters, input, audio, serial keep their names and openers),
its driver stopped and removed, the ledger's check and reclaim, the
bus's reset, the driver started again, the held requests let through.
Children whose start failed are tried again once the node is back. A
node whose driver failed without being stopped (a fault in its start)
goes through `RecoverFailedNode` instead: its reporters forgotten, its
class devices held, fenced (bus mastering, the IOMMU, its register
mappings switched to the fence page), the ledger reclaimed, reset, and
started again.

Decisions where the design was silent:

- **Restarted as it is.** The plan loads a fresh copy of the module
  after a fault or a hang; that needs unloading (phase 7). Until then
  the module's globals survive the restart, the log says so ("a fresh
  copy of its module needs unloading"), and a driver call that never
  returned is not recovered at all (its thread is still in the
  driver): the node is disabled at once.
- **A fault is allowed a stop.** The driver's code faulted in one
  call; its stop is called (with its deadline) and usually works.
- **The bus's reset is the bus's.** Buses register a recovery target
  and a reset (`RegisterBusRecovery`): PCI's is `Io.PciReset`, USB's
  a reset on the port of the interface's device. A bus with none
  (the simulated radio's platform node) is restarted without one.
- **Dumps stay in memory.** Health reporters' dumps are held per
  reporter (`health.NAME` says "dump held"); no files under
  `/var/log/devices` yet.

**PCI function reset** (`Io.PciReset`) is `pci_reset_function`: the
configuration saved and the function disabled, then the first method
that works in Linux's order: the device-specific quirks of
`pci_dev_reset_methods` for the kinds of device recovery meets
(Samsung's NVMe a804 disabled before its FLR, Intel's 0953 and 0a54
and Solidigm's f1ac given 250 ms after it; the NIC and graphics
entries not taken over), ACPI `_RST`, FLR, the advanced features'
FLR, D3hot and back, the secondary bus reset of its bridge; Linux's
`quirk_no_flr`, `quirk_no_bus_reset` and `quirk_no_pm_reset` lists;
restored after. A PCI Express error recovery that asks for a restart
(phase 9a) reports to the ladder.

**Health reporters** (`Io.HealthReporters`, `Io.HealthPolicy`) are
devlink's: a driver registers named reporters per node with diagnose,
dump and recover routines, a grace period and a burst; `ReportHealth`
from passive or dispatch level; the `Health` thread dumps (once,
held until cleared), recovers and, as `devlink_health_report` decides
(an error inside the grace period, or after one not recovered),
hands the node to the ladder. Reporters are forgotten before their
driver's stop and found again, counts kept, by its next start. Wired:
iwlwifi's `firmware` (its recovery is the firmware restart, its
own budget kept), the simulated radio's `firmware`, Intel graphics'
`engine` (each engine reset reported; an engine that would not reset
goes to the ladder). Reported straight to the ladder: ath10k's wedged
device, rtw88's firmware that keeps crashing or will not restart,
MediaTek's when there is no chip reporter. MediaTek's MT7921/MT7922
have a `chip` reporter (`MediatekWireless.Reset`) whose recovery is
Linux's `mt7921_mac_reset_work` around `mt792x_reset`: an MCU command
that is not answered (and a failed driver or firmware own) asks for
it; commands are refused and waiters woken while it runs; the device
is woken, its interrupts masked, the DMA rings reset and the adapter
brought up again, up to 10 tries; the connection and keys are dropped
and the wireless layer told, as `ieee80211_restart_hw` would make it
reconnect; a grace period of 10 s. Not tested in QEMU (no such
device). amdgpu has no command submission yet, so no hang to find.

**The request watchdog** (`Io.RequestWatchdog`). Device queues keep
the time of their driver's last progress; once a second the
`RequestWatchdog` thread asks the frameworks' checks (disks: 30 s;
`request.watchdog=MS` for the tests; a quarter in checking mode) and
reports a stall to the ladder. USB devices whose transfers time out 3
times in a row are reported by the host controller driver and
recovered with a reset on their port (`usb_reset_device`).

**Fault injection** (`Io.FaultInjection`, `Io.FaultInjectionRules`):
`driver.inject=NAME:RULE,...;NAME:...` with `report=REPORTER`,
`request-lose=N` (the Nth request kept from the driver, ended by the
drain or a failing queue), `bus-timeout=N`, `fault-in=ROUTINE`,
`fault-after=N`, `hang-in=ROUTINE`, `alloc-fail=N`, `times=` and
`delay=`, every one wired: reporters, device queues (`request-lose`,
`fault-after`: the Nth request's start faults under its point), USB
transfers, `fault-in` at every recovery point (start, stop, remove,
request, thread, deferred, health, class), `hang-in` for stop and
remove (the deadline worker's call never returns: the node is disabled
as a hung driver), `alloc-fail` (the Nth allocation made for the
node's ledger owner answers nil).

**Recovery points** (`Kernel.RecoveryPoints`, `RecoveryPoints.s` per
architecture). `CallWithRecoveryPoint` is a `setjmp`: the callee-saved
registers and stack pointer kept in a record
on the caller's stack, the thread's innermost point linked from its
control block. The exception handler offers every kernel-mode
exception it would panic on (not NMIs or machine checks) to
`RecoverFaultAtPoint`, which takes no lock and resumes the thread at
its point when: the thread runs under one; the fault came at passive
level with interrupts enabled; the thread holds no more kernel
mutexes than when it entered the point (a per-thread count kept by
`Kernel.Mutex`; a mutex the driver took would stay held, so that
fault is a panic as before); the point's stack is above the fault's;
and the faulting instruction is in a module's code or a return address
on the frame-pointer chain up to the point is (a KPI routine the
module called). The call returns False, the ledger owner put back.
Points are entered around every driver start (`RunDriverStart`: the
start fails with "a fault in its driver's start" and the node goes to
the ladder as a driver fault), every stop and remove (`Io.DriverCalls`'
deadline worker: a fault answers "failed" and reports a driver fault),
and the frameworks' entries: request queues' starts and cancels
(`Io.DeviceQueues`), class operations (`Io.ClassDevices`), health
routines (`Io.HealthReporters`), deferred calls queued by a node's
owner (`Kernel.DeferredCalls`, at dispatch level: the point's level
and spin lock count must match), and drivers' own threads
(`Processes.Thread.CreateSystemThread` wraps the routine of a thread
made for a node: a fault ends the thread and reports it). The panic of
a fault not survived says why ("not survived at its recovery point:
..."). A thread's mutexes are not released for it, so a fault with one
held stays a panic.

**The fence page** (`Memory.DeviceMapping.FenceDeviceMemory`,
`Io.LedgerReclaim.FenceLedgerDeviceMemory`): one page of RAM filled
with all ones. When a driver may still be running for a node (its
start faulted, or it is disabled without its stop) its device memory
mappings in the ledger are switched to the fence page page by page
instead of being unmapped: its stale pointers read all ones and write
into the fence page, never the device, and nothing faults. Writes are
not discarded as planned (that needs instruction decoding on a
read-only page); a later read may see a write. Its port ranges are
fenced too (`Hal.PortIo`'s fence bitmap: reads of all ones, writes
dropped; not where a started node shares them), and bus client calls
made for it fail (`NodeCallerIsFenced`: USB transfers and control
requests, I2C transfers), until its driver starts again.

**Separated allocations** (`Memory.KernelHeap`, `Modules.Area`). The
design was silent on how; this follows Linux's per-cache separation
(`kmem_cache` per user, `CONFIG_RANDOM_KMALLOC_CACHES`): every module
gets a heap arena of its own, 128 arenas each with a window of 1 GiB
reserved in the dynamic region. An allocation's arena is its caller's
(`Modules.Loader.ModuleArenaOfCaller`: the return address in a
module's code; the kernel's own is arena 0). An arena's small blocks
come from slabs of 4 pages followed by an unmapped guard page; its
large blocks get pages of their own with a guard page before and
after. Module blocks in the module area have a guard page after each.
So a module's overrun faults on a guard or stays in its own objects,
never another module's or the kernel's.

**Protection keys** (`Kernel.Arch.ProtectionKeys`,
`ProtectionKeys.s`, `Modules.ProtectionKeys`), x86-64 only, built
from Intel's definition (Linux 7.3 has no kernel PKS user: only user
pkeys, `arch/x86/mm/pkeys.c`): CPUID.(EAX=7,ECX=0):ECX[31], CR4.PKS
(bit 24), IA32_PKRS (MSR 0x6E1, AD and WD bits per key as PKRU's),
the key in bits 62:59 of the page entry, the PK bit (5) of the page
fault's error code. **Off by default; `pks=on` turns it on** where the
processor has it. Then the kernel image's data and bss pages carry key
1, except the pages a module may write by right (those holding an
exported symbol, the boot processor's block and its static interrupt
stacks), and a module's code runs with key 1's writes disabled. The
switches: a recovery point entered for a node a module drives gives
the module's rights and takes them back however the call ends; every
interrupt and exception gives the kernel's and restores what it
interrupted (a quadword below the trap frame); the loader makes a
thunk for each kernel routine a module calls (MOVABS R11, JMP to the
common code), which gives the kernel's rights for the call and keeps
the return address and the caller's rights in the thread's
`KernelCalls` (32 deep), so arguments on the stack stay where they
are. A module's write into the kernel's data faults on the key and is
unwound at its recovery point; kernel code reached from a module
without a thunk (a routine pointer) gets the kernel's rights at its
first such fault. Not covered: the physical memory window's alias of
the same pages, and the kernel heap (modules write the objects they
are handed). Measured in QEMU's TCG (`-cpu max,+pks`; KVM gives guests
no PKS, Linux 7.3's VMX has none): a switch of IA32_PKRS about 6900
to 7400 cycles, a thunked call about 15000 against 70 direct (three
runs); the whole recovery test passes with it on, no kernel code
faulting for the module's rights; TCG's numbers say nothing of
hardware's, which is why it stays behind `pks=on` until measured on
the MSI (its i9-12900H reports PKS in CPUID).

**Status codes, the reset by hand and health by hand**
(`shared/Abi.Devices.inc`, DevicesAbiVersion 7):
DEVICE-FAILED/DRIVER-FAULT (`$0505`), DEVICE-DISABLED/RECOVERY-LIMIT
(`$0602`), DEVICE-DISABLED/DRIVER-HUNG (`$0603`),
DEVICE-STOPPED/RECOVERING (`$0B02`); `DeviceActionReset` (6), with
the kind in `TAbiDeviceAction.ResetKind` (function, bus, none): the
ladder's restart by hand, outside the node's budget, refused while its
recovery runs or after it gave up; `ControlDevicesListHealthReporters`
(812) and `ControlDevicesHealthAction` (813). Commands: `devices reset
DEVICE --kind=flr|port|bus|none` (power is refused: no power cycle in
the ladder) and `devices drivers health [DEVICE] [diagnose|dump|recover|clear
REPORTER]` (diagnose for anyone, the rest root's; recover only in the
error state, as devlink's).

**Left for phase 7** (it needs unloading): a fresh copy of the module
at restart, and recovering a call that never returned (until then the
node is disabled at once).

**Tests.** `make recovery-host-test` (54): the budget and delays, the
reset escalation, devlink's decisions, the injection rule parser.
`make recovery-qemu-test` (q35 with NVMe, xHCI with a USB stick,
QEMU's edu device, the simulated radio; `request.watchdog=3000`): an
NVMe request lost four times (the watchdog finds the stall, three
restarts around an FLR with nothing left after each removal, the
fourth disables it with its reason in `devices show`, its disk failing
reads); the simulated radio's reporter fired twice (its own recovery,
then the ladder inside the grace period, `health.firmware` counting
both); a USB stick's first three transfers timed out (a reset on its
port, its disk back); the recovery test module's start faulting in its
own code (a write past its heap block onto the guard page, its blocks
in its own arena; unwound at its point, the mapping it left on the fence
page reading all ones, started again by the ladder); its thread and
deferred call faulting; virtio-rng's start faulting and its stop
hanging (disabled, DEVICE-DISABLED/DRIVER-HUNG), virtio-blk's 4th
request faulting, virtio-net's first allocation failing, e1000's stop
faulting (its port range fenced, then started again), `devices reset
--kind=none` and `devices drivers health` (55 checks). `make
recovery-pks-qemu-test` runs the same with `pks=on` in TCG, the test
module's faulting start writing into the kernel's tagged data instead
(the value kept, the write unwound at its point).

### Review after phase 9

A second reading against Linux 7.3.7 (`drivers/pci/pci.c`,
`drivers/pci/quirks.c`, `net/devlink/health.c`, mt76's
`mt7921/mac.c`, `mt7921/pci_mac.c`, `mt792x_dma.c`, `mt792x_mac.c`)
and Intel's SDM.

**Matches.** `pci_reset_fn_methods`' order and probes; `pcie_flr`
(pending transactions waited for 100, 200, 400 ms; BCR_FLR; 100 ms;
`pci_dev_wait` doubling from 1 ms to `PCIE_RESET_READY_POLL_MS`,
60 s, on the command register); `pci_af_flr` (the status bit shifted
into the control word); `pci_pm_reset` (No_Soft_Reset, D0 only, 10 ms
after each write); `pci_reset_secondary_bus` (2 ms of reset) and
`pci_bridge_wait_for_secondary_bus`; `pci_parent_bus_reset`'s alone on
its bus; `pci_dev_save_and_disable`'s command register (INTx disable
alone); the quirk lists (`quirk_no_flr`, `quirk_no_bus_reset`,
`quirk_nvidia_no_bus_reset`, `nvme_disable_and_flr`'s CAP.TO in
500 ms steps and 100 ms polls, `delay_250ms_after_flr`). devlink's
`devlink_health_report` and `devlink_health_recover_abort` (the
previous state, the burst, grace plus burst), `recovery_done`'s stamp
kept inside a burst, a manual recover only in the error state.
mt76's `mt792x_reset` conditions, `mt7921_mac_reset_work`'s ten tries
and `mt7921e_mac_reset`'s order (driver own, interrupts off,
MT76_MCU_RESET and the waiters woken, `mt792x_wpdma_reset(force)`
with the WFSYS reset at 0x18000140, interrupts back, driver own,
firmware, EEPROM, MAC init, start). PKS: CPUID.(EAX=7,ECX=0):ECX[31],
CR4 bit 24 (the secondary processors copy the boot processor's CR4),
IA32_PKRS 0x6E1 with AD at bit 2k and WD at 2k+1, the key in PTE bits
62:59, the PK bit (5) of the page fault's error code; the interrupt
entry's save and restore of the rights.

**Fixed.**
- A kernel double fault was offered to the recovery points; the SDM
  (vol. 3A 6.15, interrupt 8) says its saved CS and RIP are undefined
  and the program cannot be restarted: never resumed now.
- Shared locks (`Kernel.SharedLocks`) were not counted with the
  thread's mutexes, so a fault in kernel code a module called while it
  held one (a volume list, a handle table) was unwound with the lock
  held for good: they count now, and such a fault stays a panic.
- The FLR's Immediate Readiness was read after setting BCR_FLR, when a
  resetting function may answer all ones (the bit set) and the 100 ms
  were skipped; it is read before, as Linux's `imm_ready` from
  enumeration, with `quirk_no_imm_ready` (Samsung a80c, a80d).
- A secondary bus reset (and PCI Express error recovery's link reset)
  under a hot plug port took the link down; a rescan meanwhile (the
  USB4 tunnel manager's, `devices rescan`) saw the link down with
  functions below and stopped and removed the function being
  recovered. Linux's `pciehp_reset_slot` masks the slot's link events
  for this; here the resets are counted begun and ended and a link
  seen down while one runs is left alone.
- A driver call that never returned, reported while another failure of
  the node was still queued, was folded into it, and the ladder then
  called the stop of a driver a thread was still inside; it replaces
  the queued kind now.
- A reset by hand and the ladder's recovery of the same node could both
  pass the state check before the action lock, and the second
  `RecoverFailedNode` fenced and reclaimed the driver the first had
  just started; the check is made again under the lock.
- devlink's burst test was true before the first recovery when the
  clock (milliseconds since boot) was below the burst period, leaving
  the first recovery unstamped; no burst before a first recovery now
  (recovery-host-test, 56).

**Differences kept.**
- Configuration restore after a reset is the first 256 bytes written
  back (as after suspend), not `pci_restore_state`'s capability by
  capability; the extended capabilities (AER, LTR, L1 substates, ACS,
  resizable BAR) are not restored. None of the drivers recovery meets
  resizes BARs or depends on them after a restart.
- `pci_pm_reset` uses 10 ms, not the device's quirked `d3hot_delay`;
  a function not in D0 tries the next method instead of ending the
  reset (Linux's -EINVAL).
- quirk_no_pm_reset's Mellanox Spectrum entries are not taken over (no
  such switch here).
- devlink skips the dump of an aborted report; here it is taken (the
  ladder wants it), as the design says.
- mt76's `mt7921_regd_change(phy, "00")` after the reset is left to the
  bring-up's own country setting.
- PKS: between the thunk's write of the processor block's copy and its
  WRMSR an interrupt finds the new value and keeps the module's rights
  in the MSR for its handler; the handler's first write into tagged
  data gets the kernel's rights through the protection key fault, so it
  costs a fault, not a panic.

**Tests after the review:** recovery-host-test 56 of 56,
recovery-qemu-test 55 of 55, recovery-pks-qemu-test 59 of 59. A first
recovery-qemu-test run on a host at load 45 failed 6 NVMe checks: the
system disk's AHCI request took over the test's 3 s
`request.watchdog`, the ladder restarted AHCI under the mounted root,
and the shell could no longer load `dd`. A spurious watchdog on the
system disk is the test's tight limit meeting a loaded host, but what
an AHCI restart does to the volume mounted on it is worth its own look.

## Checking mode and fault injection (added by the survey)

Drivers fail in ways ordinary testing doesn't reach: an allocation
that fails once a year, a completion that races a cancel, a device
that vanishes mid-request. Windows answers with Driver Verifier, Linux
with a family of debugging options (KASAN, lockdep, `dma-debug`, the
fault injection framework in
`Documentation/fault-injection/fault-injection.rst`). Ours is one
switch per driver.

`driver.check=NAME[,NAME...]` (kernel option, a setting, or the
switch on the driver's page in Device Manager) puts the named drivers
in **checking mode**. The kernel then, for those drivers only:

| Check | Catches |
|---|---|
| allocations from a checked pool: guard pages, fill patterns, freed memory quarantined (the existing heap checks, docs/architecture/diagnostics.md, extended to per-module pools) | overruns, use after free, double free |
| **level checks** at every KPI entry: the call is legal at the current interrupt level, with the locks held | waiting at dispatch level, logging or allocating in an interrupt routine (the static check's dynamic twin) |
| **request checks:** every request completed exactly once, not touched after completion, not completed while still queued, cancel routines cleared | double completion, lost requests |
| **the ledger, strictly:** anything left at `RemoveDevice` is an error with the back trace of its allocation; resources used after release | leaks, stale handles |
| **the DMA checker** ([main note](driver-framework.md), "The DMA service") | wrong unmap, missing sync, physical addresses given to hardware |
| **lock order** recorded per driver, cycles reported at the first inconsistent acquisition | deadlocks that need a rare interleaving |
| **bound-device checks:** a node context used outside a callback for that node, or after the node was fenced | stale device access |
| **register access bounds** in the generated accessors | reads and writes past a mapping |
| **timing stress:** requests forced to complete asynchronously, completions and deferred calls delayed by random small amounts, timers fired late and early within their slack | ordering assumptions |
| **power cycling:** the device is put through idle power-down and back at every opportunity, and through a suspend and resume of that node alone on request | resume bugs, lost state |
| **stop and start cycling:** `drivers check NAME cycle=N` unbinds and rebinds N times under load | removal races, leaks per cycle |
| **deadlines tightened** to a quarter | slow paths, before users find them |

A failed check stops the *driver* (the node enters recovery, with a
report naming the check, the device and the back trace), not the
machine, unless `driver.check.panic` asks for a panic so a debugger
or the panic trace can catch the exact state.

**Fault injection** is the other half: making the rare thing happen.
`driver.inject=NAME:RULES` (or `drivers inject`):

| Rule | Effect |
|---|---|
| `alloc-fail=N` or `alloc-fail=P%` | the Nth pool or DMA allocation by the driver fails, or each with probability P |
| `map-fail=N` | a register or DMA mapping fails |
| `firmware-missing`, `firmware-corrupt` | firmware requests fail, or deliver damaged bytes |
| `interrupt-lose=N`, `interrupt-spurious=N`, `interrupt-storm` | drop, add, or flood interrupts |
| `registers-ones` | every register read returns all ones from now on (the device died) |
| `bus-fail=N`, `bus-timeout=N` | the Nth bus client call (USB transfer, I2C message, EC command) fails or never completes |
| `fault-after=N` | a deliberate fault in the driver's context after N requests (the recovery test) |
| `hang-in=ROUTINE` | the named driver description routine never returns |
| `report=REPORTER` | fire a health reporter |
| `gone-after=N` | surprise removal after N requests |
| `suspend-fail`, `resume-fail` | the power routine reports failure |

The injection points are in the KPI and the frameworks, so drivers
carry no test code, and the same rules work on user-mode drivers
through the relay (user-mode part, "Fault injection").

Checking mode costs speed, so it is per driver and off by default.
The QEMU test runs put **every** driver that QEMU can exercise in
checking mode; on real machines it is switched on for the driver
being worked on.

