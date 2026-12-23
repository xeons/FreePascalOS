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

