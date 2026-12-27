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

### As built (phase 7)

What exists of unloading and swapping, and where it parts from the
plan above. Linux 7.3.7 was read first (`kernel/module/main.c`:
`delete_module`, `try_stop_module`, `free_module`, `try_module_get`,
`module_put`; `drivers/base/dd.c`: `__device_release_driver`;
`block/blk-mq.c`: freeze, quiesce, requeue; `drivers/nvme/host/core.c`:
`nvme_max_retries`, `nvme_decide_disposition`).

**Module copies** (`Modules.Loader`, `Modules.Lifetime`). Every load is a
copy with a slot of its own, kept until the copy is freed: a state
(live; replacing, while a swap runs; going; kept; hung), a copy number
(one sequence for the boot) and the first 8 bytes of the SHA-512 of its
file (the manifest's `version` is the system's, the same for every
build of a module, so it cannot tell copies apart), its references, its
library users, the time it was loaded and a note (why it is kept).
`ReferenceModule` and `DereferenceModule` are `try_module_get` (fails
unless the copy is live or replacing) and `module_put` (never below
zero). `Modules.Lifetime` holds the rules without kernel uses (states'
moves, references, the decision, what a value points at), tested on the
host (`make module-unload-host-test`, 46 checks). Drivers name the copy
that registered them (`TDriverDescription.Module`, from the address of
the description, or for a framework's own description of a module's
driver the address it gives with `SetDriverOwnerAddress`: the ACPI
platform drivers); the slot of an unregistered driver is reused; a
retiring driver (its copy being replaced or unloaded) is found by name
by nobody and takes only the nodes chosen for it.

**The decision** (`DecideModuleChange`, in `delete_module`'s order): not
loaded (ENOENT); a library others link against, its users named
(`-EWOULDBLOCK`, "Other modules depend on us"); not live, or a swap of
it running (EBUSY); registered no driver and has no unit finalization
has entries but registered no driver of the device manager's (Linux's
init without exit: what its entries set up, a provider, a hook, an
interrupt handler, a thread, nothing undoes: `i8042`, `amd-pmc`); a rollback without a previous copy; an unload of the
system volume's driver ("the system volume is on disk1: reboot to
replace this driver, or reload it (its requests are held)"); a device of
it whose driver cannot stop (its refusal); references held
(`try_stop_module`); and during system sleep the change waits for the
resume (`Io.DeviceSleep`'s transition lock, Linux's
`lock_system_sleep`, taken by `SuspendDevices` until `ResumeDevices`
ends).

**Unloading** (`Modules.Unload`, one change at a time under its lock):
its drivers retire; each device is let go as an unbind
(`ReleaseNodeForUnload`: the plan's dependents first, class devices
failed, the ledger's check) and waits with DEVICE-NO-DRIVER/
MODULE-UNLOADED, bound again when a module with a driver for it loads;
a device that cannot be let go gives every one let go its driver back
and nothing is unloaded. Then its drivers are unregistered (the
frameworks are told, `AddDriverGoingRoutine`: USB interface drivers'
stop entries, ACPI platform drivers' slots), the copy goes (going), its
unit finalizations run (the build writes them in reverse init order),
the grace period passes, and the copy is checked:

- *the grace period* (`Modules.GracePeriod`): the thread runs once on
  every processor; the kernel never preempts code at a raised level, so
  whatever ran there (an interrupt handler, a deferred call, a timer
  routine, a reader of the module table) has returned: `synchronize_rcu`
  on a kernel without preemption;
- *the stacks*: every thread of every process, the live part of its
  kernel stack and the returns of its calls through the protection key
  thunks. A return address into the copy counts where a call is still
  under way: on the thread's frame chain (every routine keeps one,
  `-OoNOSTACKFRAME`) or as an interrupt frame's interrupted address (the
  kernel code selector above it); elsewhere in a live frame it is left
  from an earlier call. A pointer to one of its routines or into its data
  or heap counts anywhere. A thread running on another processor is
  read again after 10 ms, 50 times (a kernel thread still running leaves
  the check open: the copy is kept); a user thread running is clean
  after 5 (its calls into a driver passed the queue or the rundown the
  unload drained). Ended threads are not read;
- *the references* (`Modules.References`): every aligned word of the
  kernel's data and bss, of every block of the kernel heap and of the
  other modules' arenas, and of the other copies' data. A routine's start,
  or an address in its data, thunks, the used part of its heap arena or
  one of its large blocks, keeps the copy. Skipped: the loader's and the
  heap's own tables, the copy's symbol and export tables, every thread's
  kernel stack (the stacks were read above), the boot interrupt stacks,
  the processors' idle stacks and the profiler's last sample of each
  processor. The kernel heap's pages are read through the physical
  memory window, so each skipped range mapped elsewhere (a large block,
  a stack) is skipped at its pages' window addresses too; the skips are
  sorted and merged, found by a binary search. Up to 8 values found are
  logged, with the module whose heap or data holds them
  (`[modules] usb-hid: kept by 0x... (a routine) at 0x..., +16 in a heap
  block of 152 bytes (usb-core's heap)`).

Nothing found: its heap arena is given back (`ReleaseKernelHeapArena`;
blocks it never freed are counted, reported with their bytes and the
nodes that took them, and freed with it), then after a second grace
period its code and data block, thunks, symbol and export tables
(`FreeModuleCopy`). Something found: the copy is **kept** (mapped,
never reused, its note saying why: `thread 140 (printservice) is inside
it (its code at 0x...)`), and the module reaper (a thread, every 5 s)
looks at it again 12 times, freeing it once clean. The unload's answer
says which (`done`, `unloaded, its memory kept`).

**Swapping** (`drivers reload NAME`, `ReplaceCopy`). The module's file is
read again (or with `--image` the bytes the copy was loaded from, which
each copy keeps); the old copy's drivers retire and it is replacing; the
new copy is loaded beside it (its drivers take the names); each device
moves on its own (`SwapNodeDriver`: stopped as a restart, its class
devices held with requests waiting, DEVICE-STOPPED/SWAPPING, started on
the new copy's driver of the same name, the held requests replayed). A
device the new copy does not start goes back to the old copy at once
(its failed start cleaned up as a failed start), then every device moved
goes back and the new copy is dropped: **rolled back**. A device moved
already with its supplier (a USB interface its function's driver claims,
bound again by the new copy's probe) is not moved again. All moved: the
old copy's image is kept as the previous one (`drivers rollback NAME`
loads it as a new copy, the same way), the old copy is unregistered and
goes as an unload does (kept if referenced).

Disks and sound keep their handles across a swap (the design's open
question 4, decided for phase 7): the disk's gate holds its requests,
and a transfer, a batch of writes or a flush the stop cut short is sent
again once the gate opens (at most 5 times, `nvme_max_retries`, as
blk-mq requeues what a reset ended); an audio output is held
(`Io.AudioOutput`): its streams, its `/dev` entry and the default stay,
writes and drains wait, and the next registration of its node takes it
back (stop-and-start.md, "Class holds"). Network interfaces were kept
already (the adapter detached and reattached).

**What cannot be swapped, as built**: the core; a library others use; a
module without an exit; an unload of the system volume's driver (its
reload is allowed: its requests are held, the read under way finishes,
programs keep loading); a driver whose stop is refused, or whose stop
does not return within the deadline: the device is disabled
(DEVICE-DISABLED/DRIVER-HUNG), the unload not done, the module stays
loaded and live. A restart or a swap of the system disk's controller
under the mounted root keeps working (the phase 9 review's case: the
held gate and the retries), tested by `devices restart` of q35's AHCI
with `--force` while `dd` reads the system disk.

**Recovery's fresh copy** (phase 9's leftovers). The recovery ladder's
restart of a device whose driver faulted, hung or lost a request starts
it on a **fresh copy** of its module (`SetFreshModuleRecovery`,
`RecoverOnFreshCopy`): the module's file read again (or the bytes the
copy was loaded from, when the file cannot be read: a storage driver
whose disk is the one failing), the device swapped to it around the
ladder's reset, the module's other devices moved too. A call that never
returned: the device is failed where it stands (no call into the old
copy), started on the fresh copy, and the old copy is **hung**: never
freed while the call may still return, freed by the reaper once no
thread is inside it and no device is bound to it. A built-in driver,
or a stop that hung while the device was being let go (an unbind, an
unload), is disabled as before. The system volume's node is never given
up: past its budget each failure is recovered with the longest delay
and the bus's reset (`DecideBeyondBudget`).

**Commands and the interface.** `drivers unload NAME [--dry-run]`,
`drivers reload NAME [--image]`, `drivers rollback NAME`,
`drivers cycle NAME COUNT` (unload and load COUNT times, the kernel's
pages before and after: its heap, tables and the module area's pages)
and `drivers copies` (every copy, its state, number, hash, drivers,
devices, references and note); `/dev/modules` takes `unload`, `reload`,
`reload-image`, `rollback` and `cycle NAME COUNT` from root and lists
each copy's number, hash, state and references, and the last change's
result. Phase 8 adds `disable NAME` and `enable NAME` (an
administrator's, kept by the driver service), `check NAME on|off`
(checking mode at run time), `inject NAME RULES|clear` (fault injection
at run time) and `reindex` (the index read again after a driver
package is installed; the old one is never freed, what was loaded from
it may point into it), and lists `checking LIST` and `inject NAME:
RULES` lines (driver-framework-device-manager.md, "M2 to M6 as
built"). The ABI (shared/Abi.Devices.inc, DevicesAbiVersion 8):
ControlDevicesModuleAction (814, `TAbiModuleAction`: the action, flags,
count, name in; outcome, devices moved, leaked blocks and bytes, old and
new copy numbers, pages before and after, the reason out) and
ControlDevicesListModules (815, `TAbiModuleList` of `TAbiModuleSummary`);
status codes DEVICE-NO-DRIVER/MODULE-UNLOADED ($0704) and
DEVICE-STOPPED/SWAPPING ($0B03); device events DeviceEventDriverLoaded
and DeviceEventDriverUnloaded carry the module's name and the copy
(node nil). Device Manager reads the same controls.

**Compared with Linux 7.3.7 after** (`delete_module`, `free_module`):
the order of the refusals is `delete_module`'s (root only, as
`CAP_SYS_MODULE`; ENOENT; a module others depend on, EWOULDBLOCK; not
live, EBUSY; an init without an exit, EBUSY; `try_stop_module`'s
references); `free_module`'s removal from the lists the lock-free
readers walk (`list_del_rcu`, `mod_tree_remove`), `synchronize_rcu`, then
the memory is `FreeModuleCopy`'s order. Linux calls `mod->exit()`,
whose `pci_unregister_driver` and the like unbind the devices, then
the GOING notifier; here the devices are let go first and the drivers
unregistered (the frameworks told) before the unit finalizations run:
the same state when the memory goes. An init without an exit is a
Free Pascal module whose entries registered no driver (a unit's
finalization is no exit: most undo nothing they registered). Linux
takes no system sleep lock in `delete_module` (module loading is held
off during suspend through the frozen user-mode helper); here a change
waits for the resume, so that no device is moved while devices sleep.

**Differences from Linux, kept.** Linux trusts `module_put`'s count and
frees after `synchronize_rcu`; a pointer left after `rmmod` is a use
after free. Here the count is the first gate and the scans the second:
a copy something still points into is kept, never freed, and reported.
Linux has no swap; `rmmod` then `modprobe` fails every open file of the
device. Linux's `delete_module` can force (`O_TRUNC`, tainting); there
is no force here.

**What the scans found in the modules** (each fixed where it was a
lifetime bug, not the module's fault): power handlers' and ACPI port
watches' entries left behind by a removal (cleared); USB interface
drivers' stop entries and ACPI platform drivers' slots never let go
(the driver going routines); AHCI leaking an empty ATAPI port's memory,
device object and SCSI registration at every start (now kept as a port
of the controller in the SCSI class, as Linux keeps an empty sr
device: `KeepEmptyPacketPort`; a port given up on is `AbandonPort`'s);
thread objects keeping their start routine after the thread ended
(cleared); the device manager's action plan, one block reused by every
action, keeping the driver descriptions of the last one (cleared when
the action ends); a detached network adapter keeping its driver's
routines and context until the next start (they go once its calls have
drained, its kind stays); a stop that failed or did not return keeping
its driver's binding count, so that its module's drivers could never be
unregistered (given back, `ReleaseFailedStopBinding`); the unloader's
own list of devices naming the new copy's drivers while a rolled back
copy was scanned (cleared before); a node's match candidates closed up
over or found again leaving the old entries' match pointers past the
list's end (cleared); xHCI's isochronous streams and interrupt pipes
keeping a closed endpoint's driver routines and context (cleared at
close, `ReleaseIsochronousStream`).

Kept at their unload in the first QEMU runs, by what they register:
`bochs` (the console kept the display with its routines until the next
driver's) and `framework-platform` (its platform controller table, which
the platform layer had no unregistration for; the platform thread was
in its poll routine), both freed by the reaper a few seconds later;
`i801` (a pointer into its data in a device node's page, not yet named).
Since then the frameworks hand that state back themselves (Modules.Unload
is unchanged): the display framework notes a display driver's module
(`NoteDisplayDriverModule`) and forgets its display records when it goes
(`ForgetDisplayDriver`, a going routine); the platform controller table
is taken under a rundown (`AcquirePlatformController`,
`ReleasePlatformController`, which also clears the caller's copy of the
table: a stale copy left in a live stack frame held the module as "a
routine of it"; `UnregisterPlatformController` waits for the callers to
leave, and framework-platform calls it from its finalization); WMI block
drivers (`Drivers.WmiBlocks`) are forgotten by a going routine, their
slots reused, each slot's driver owned by the module that registered it
(`SetDriverOwnerAddress`; without it `wmi-bmof` was refused as "it
registered no driver"). bochs, framework-platform and wmi-bmof are now
unloaded and freed at once (module-unload-qemu-test).
Later, in recovery-pks-qemu-test, every old copy of `nvme` and
`virtio-blk` was kept at a recovery's swap, by its transfer routine in
the dispatch table of the driver object it made (`CreateDriver`, a
record of the kernel's heap that was never deleted). The I/O manager now
deletes a going module's driver objects (`DeleteModuleDriverObjects`,
called by `UnregisterModuleDrivers` once none of its drivers is bound;
docs/architecture/io.md), and test-recovery.py fails on an nvme,
virtio-blk or usb-storage copy kept at its swaps. The same
module-unload-qemu-test run kept `wmi-bmof` by its base address in the
module area's table of free ranges (`Modules.Area`, a range's start
left past the count or ending at a live copy): the reference scan skips
that table now (`ModuleAreaTableBounds`), as it skips the loader's.
After that, two more: `i801`, kept by its companion platform device's
`DriverName` (a pointer to its literal 'i801-smbus', in the
3360-byte record `AddPlatformDevice` makes); a name given to
`AddPlatformDevice` is copied into the record now (`DriverNameText`),
and i801 is freed at its unload. And a later nvme copy kept by "its
data" at an odd address: a stale return address of the boot set's
freed nvme copy, which the module area's first fit had placed the new
copy over; the area takes addresses next fit now
(docs/architecture/module-loader.md, "Loading").
Refused: `usb-core` (a library its users link against), `i8042`,
`amd-pmc` and `usb-iso-test` (entries without a driver), `ahci` (the
system volume's).

**Tests.** `make module-unload-host-test` (the lifetime rules, 48),
`make recovery-host-test` (the system volume's node past its budget),
`make module-unload-qemu-test` (scripts/test-module-unload.py, two
boots): 86 checks. With `MODULE_CYCLES=100 MODULE_CYCLES_ALL=1` each of
recovery-test, virtio-net and usb-audio unloads and loads 100 times with
the kernel's pages at most a dozen higher after (14612 to 14623, 14614
to 14626, 14626 to 14637: the log and the heap's growth, not copies),
and every other loaded module is cycled once (unloaded, kept with its
reason, or refused). The recovery, driver rebind, device classes,
suspend to idle, audio registration, USB nodes, module loader and boot
set QEMU tests pass with it.

### Review after phase 7

A second reading of the unload, the swap and the scans against Linux
7.3.7 (`kernel/module/main.c`: `delete_module` at 804,
`try_release_module_ref` and `try_stop_module` at 758 and 772,
`try_module_get` and `module_put` at 935 and 951, `free_module` at
1417; `kernel/power/main.c`: `lock_system_sleep` at 67;
`drivers/nvme/host/core.c`: `nvme_max_retries` = 5 at 72,
`nvme_decide_disposition` at 408), looking for what can run in or return
into a copy once it is freed.

**Matches.** `delete_module`'s order of refusals (ENOENT, a module others
depend on, not live, an init without an exit, then `try_stop_module`'s
references); `free_module`'s order: the copy taken from the lock-free
readers' view (its code range and symbol count cleared, `list_del_rcu`
and `mod_tree_remove`), `synchronize_rcu`, then the memory. The block
retry is `nvme_decide_disposition`'s: a request is retried while it has
had fewer than `nvme_max_retries` (5) retries, six sends in all. A
system sleep and a module change take one lock as `lock_system_sleep`'s
`system_transition_mutex`. The heap arena's release, the leak count and
the node attribution read the arena's own slabs and large block list;
the root check of the `drivers` command, `/dev/modules` (mode 0644,
only root writes) and the system settings service (an administrator's
password, as the device actions) hold.

**Fixed.**
- *The grace period skipped a processor it did not reach.*
  `RunOnEveryProcessor` gives up on a processor after 1000 yields and
  goes on with the others; `WaitForModuleGracePeriod` then ended without
  that processor's quiescent state. It now notes the processors it ran
  on and tries the missed ones again until each is reached
  (`synchronize_rcu` waits however long it takes; a processor taken off
  scheduling counts as quiescent, as an offline one for RCU), saying so
  once after a second.
- *A return address at an interrupted stack's top was not counted.* A
  thread preempted at a routine's first instruction, after its
  `push rbp`, or after its `leave` before its `ret`, has its caller's
  return address at `[RSP]` or `[RSP + 8]` of the interrupted context,
  and RBP still names the caller's frame: the frame chain does not show
  it. A thread looping in a kernel helper called from module code (the
  hung copy's case, sampled by the reaper every 5 s) could be read
  clean there and the copy freed under it. The interrupt frames on the
  stack give the interrupted RSPs; a code address at either word counts.
  Only live trap frames count (the second pass below): their
  DispatchInterrupt frame is on the thread's frame chain.
- *A hung copy was freed under a program's call.* The stack scan takes a
  user thread still running after 5 tries as clean (its calls into a
  driver were drained by the unload). For a hung copy the call that
  never returned may be exactly such a thread's, running in the driver
  on its own processor; the reaper's scan of a hung copy now waits for
  every running thread.
- *A copy with a call that never returned was finalized.* A device whose
  stop did not return in time (DEVICE-FAILED/STOP-TIMED-OUT) or that the
  recovery disabled for it (DEVICE-DISABLED/DRIVER-HUNG) did not stop a
  later unload, nor a reload's old copy: the copy's unit finalizations
  ran under that call. Such a copy is now left hung (its drivers
  unregistered, its devices without a driver; the unload answers
  "kept"), finalized and freed by the reaper once no thread is inside it.
- *A recovery's swap finalized an old copy still in use.* When another
  device of the module did not move to the fresh copy (its swap refused
  or rolled back by itself, or no driver of that name), the moves broke
  off and the old copy was unloaded anyway, its finalizations running
  under that device's driver (`UnregisterModuleDrivers` keeps a bound
  driver registered, and its count was not looked at). The other
  devices now go on moving, and an old copy (or a dropped new one) that
  still has a bound device is left hung until none is.
- *The heap walks read unmapped slab pages.* `RefillArenaClass` moves an
  arena's `NextSlab` past a slab before it maps it outside the heap
  lock, and leaves the hole when the mapping fails: the reference scan
  (`VisitKernelHeapBlocks`) and `ReleaseKernelHeapArena` read block
  headers there and faulted. Pages not mapped are skipped.
- *The fresh copy's bytes were read outside the change lock.*
  `RecoverOnFreshCopy` copied the image before taking the lock; an
  unload meanwhile frees it. Copied under the lock now, after the copy is
  found live again.
- *An unload that a device's binding interrupted left the devices
  already let go without a driver.* They get their drivers back now, as
  when a device cannot be let go (the drivers unregistered by then stay
  unregistered: the unload is to be run again).

**Second pass (after phases 8 and U5).** `module-unload-qemu-test`
failed now and then on driver-framework's tip; four causes, all fixed:
- *A recovery could find its node still stopping.* A stop whose
  deadline passes reports its hung call (`CallDriverWithDeadline`'s
  watchdog) before the action fails the node, and the recovery thread
  can take the report first: `SwapNodeDriver` refused the node ("it is
  not started (stopping)"), the fresh copy was left without the device
  and the old copy hung, and the unload that followed found nothing to
  refuse. `SwapNodeDriver` now waits for the action under way on a
  stopping or starting node (the action lock) and decides on the state
  it leaves (failed: the fresh copy starts it). The test was right.
- *Stale interrupt frames kept copies.* The stack scan took any
  interrupt frame pattern (a kernel CS above a value, RFLAGS above that)
  in the live part of a stack as an interrupted context, and with the
  first pass also read the words at its RSP. A pattern left by an
  earlier interrupt in a slot of a live frame not written since (a
  service's kernel stack after a call into virtio-net) named the copy
  and kept it. A trap frame now counts only where it is live: the frame
  of `DispatchInterrupt` is on the thread's frame chain, the trap frame
  at its fixed place above it (RIP at +168, CS +176, RFLAGS +184, RSP
  +192), and the RBP the entry pushed (+96) equals the one
  `DispatchInterrupt` saved. Every interrupt that preempts a thread
  passes there (the switch is made inside `DispatchInterrupt`'s calls),
  so no live frame is missed.
- *Stale routine addresses kept copies.* A routine's start (a deferred
  call's or a timer's routine, a driver's operation) that an interrupt
  handler left on the interrupted thread's stack lay in a slot the next
  frame built there never wrote (seen: `FinishPortCommands` of ahci in
  `WaitForAnyEvent`'s frame of the DriverService thread, 1520 bytes
  below its top). `DispatchHardwareInterrupt` now clears the dead stack
  below it after the handler (8 KB at most, interrupts off;
  `EraseDeadStack`, x86-64), as Linux's stack erasing clears what a
  system call left; nothing live is cleared, so no reference is lost.
  A copy kept by a stack now logs where the value is: how far below the
  stack's top and in which routine's frame.
- *The loader's freed tables kept copies.* A cycle of usb-audio was
  kept by "routines" at +56 to +112 of a live 280-byte heap block: the
  symbol values (`SymbolValues`, indices 7 to 14) of an earlier load,
  freed and handed to an allocation that never wrote those bytes. The
  copies of a module are linked at the same place each time, so a
  stale table names the next copy. The loader now clears its tables of
  addresses (the symbol values, the copy's symbols and exports) before
  it frees them (`FreeAddressTable`). In this and the two above the test
  was right too: those copies had nothing left in them.

**Differences kept.**
- Linux's `try_stop_module` takes the references away and sets GOING in
  one step before `mod->exit`; here the references are looked at in the
  decision and the copy goes after its devices are let go. Nothing
  takes a copy's reference yet (`ReferenceModule` has no caller), so the
  window has no user; a caller added later wants the check again where
  the copy goes.
- A back trace read at passive level (`FindModuleSymbol`'s names) is
  not covered by the grace period: a thread preempted while printing a
  copy's routine name can read the symbol table after it is freed.
  Linux's readers hold `rcu_read_lock` (no preemption in it); here only
  readers at a raised level are safe. The symbol table is a block of the
  kernel heap: a stale read prints garbage, a large block's unmapped
  page would fault.
- Audio outputs held across a swap are taken back by the node's next
  registrations in place order: a node with several outputs (an HD Audio
  codec's speakers, headphones, HDMI) relies on its new driver
  registering them in the same order.

**Tests after.** `make module-unload-host-test` 48 passed;
`make module-unload-qemu-test` 86 of 86; `recovery-qemu-test` 55 of 55,
`module-loader-qemu-test` 36, `driver-rebind-qemu-test` (466 checks
passed), `boot-set-qemu-test` 48; the interrupt handler, KPI, result
name, unsigned loop and incremental inline checks.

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
  driver): the node is disabled at once. (Phase 7 did both: "As built
  (phase 7)", "Recovery's fresh copy".)
- **A fault is allowed a stop.** The driver's code faulted in one
  call; its stop is called (with its deadline) and usually works.
- **The bus's reset is the bus's.** Buses register a recovery target
  and a reset (`RegisterBusRecovery`): PCI's is `Io.PciReset`, USB's
  a reset on the port of the interface's device. A bus with none
  (the simulated radio's platform node) is restarted without one.
- **Dumps are saved as files.** Health reporters' dumps are held per
  reporter (`health.NAME` says "dump held") and the driver service
  saves each held dump to `/var/log/devices/DEVICE/` (the device's
  kernel name, else its id, as a folder name), one file a dump with a
  header (device, driver, reporter, boot, when, the error count), the
  dump cut at its cap and the folder's oldest let go
  (`DriverService.HealthDumps`, `Devices.HealthDumps`). `devices drivers
  health` has a DUMPS column; `devices drivers health DEVICE dumps
  REPORTER` lists and prints them; Device Manager's Health tab names the
  dumps saved.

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
as a hung driver) and, with phase 8, for start (the start thread never
returns, nothing recovers it: the last known good test's stand-in for a
start that stops the machine), `alloc-fail` (the Nth allocation made for the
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
node is disabled at once). Both done there ("As built (phase 7)").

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
deferred call faulting; its thread returning 400 ms after it tells the
driver it is done, with nothing left after the removal (the check waits
for a removed owner's threads, Io.LedgerScans); virtio-rng's start faulting and its stop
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
Looked at in phase 7: the requests the restart cut short are sent again
once the disk's gate opens, and `make module-unload-qemu-test` restarts
and reloads AHCI under the mounted root while `dd` reads the system disk
and then loads programs ("As built (phase 7)").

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

