# The resource ledger (kernel)

<!-- summary: migration phase 2 of the driver framework: owners (a device node's identifier) on threads, deferred calls, timers, interrupts, heap blocks; ledger entries for DMA, device memory, firmware files and class registrations with back traces; the check after a node's removal; checking mode (driver.check=); the firmware service's additions; node-owned DMA attributes (Io.NodeDma); the ledger in /dev/devices, devices and Device Manager; the leaks USB unplug found and their fixes; the tests -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

The design is [driver-framework-recovery.md](driver-framework-recovery.md) ("Hot swap",
"1. A resource ledger", and "Checking mode"); the device nodes it
records against are [device-nodes.md](device-nodes.md). This note
describes what phase 2 built: everything a driver takes from the
kernel is recorded against the device node it took it for, the
device manager checks what is left once a node is removed, and a
checking mode makes the stricter checks. Phase 3's stop path
([stop-and-start.md](stop-and-start.md)) checks a node at once after
its driver's `RemoveDevice` (`CheckRemovedOwner` returns the count and
names the occasion: "nothing left after its driver's removal") and
reclaims what the kernel safely can (`Io.LedgerReclaim`: heap blocks,
firmware files, device memory mappings, interrupt vectors; DMA buffers
and threads are only reported). A driver starting on the node again
clears its removed mark (`ClearLedgerOwnerRemoved`).

### Owners

An owner is a device node's identifier (`TDeviceNode.Id`, 1 to 4096);
0 is the kernel. Each thread has a current owner
(`TThreadControlBlock.LedgerOwner`, `Kernel.LedgerOwners`):

- the device manager runs a driver's `ProbeDevice` and `StartDevice`
  as the node (`EnterLedgerOwner(Node^.Id)` ... `LeaveLedgerOwner`);
- a kernel thread is born with its creator's owner, so a driver's
  worker thread is its node's;
- a deferred call records its owner when it is initialized
  (`InitializeDeferredCall`) and runs as that owner; a timer is its
  deferred call's;
- an interrupt vector and a shared line's handler record the owner
  that connected them (`RegisterInterruptHandler`,
  `Io.InterruptRouting`);
- a heap block's header carries its owner (`TBlockHeader.LedgerOwner`
  and `LedgerKind`); the heap counts blocks and bytes per owner.

What is shared by every device of a kind is the kernel's, made with
`EnterLedgerOwner(LedgerOwnerKernel)`: driver objects (`CreateDriver`),
device and block device objects (the object manager frees them when
their last reference goes, which may be after the node), the service
threads a first device starts (game controllers, keyboard lights, the
backlight), pools kept for the next device (USB keyboards, pointers,
control keys, audio outputs' records and monitors), a disk's arrival
(partitions, /dev devices, volumes: `AnnounceDiskArrival`), the
records of a USB device (its xHCI controller's) and the nodes
themselves. A driver hands a block on with `SetKernelMemoryOwner`
(a record a device file still points into, kept after removal).

### What it records

Two ways, by what is cheapest to keep exact:

| Kind (`DeviceLedger*`) | Recorded by |
|---|---|
| memory | the heap's per-owner counters; in checking mode an entry per block with its back trace |
| threads, timers, deferred calls, interrupt vectors, shared line handlers | a scan of the owner fields (`Io.LedgerScans`): the system process's threads, every processor's timer queue, the deferred call queues, the vector table and the shared lines |
| dma-buffer, dma-mapping | `Io.Dma`: `AllocateAlignedDmaBuffer`/`FreeDmaBuffer` (key: the physical address); translated mappings `MapDmaPhysical`, `MapDmaVirtual`, `MapDmaPageRun`/`UnmapDmaPhysical` (key: the device address) |
| device-memory | `MapDeviceMemory`, `MapDeviceMemoryWriteCombined`/`UnmapDeviceMemory` |
| firmware | `Io.Firmware`: the delivered buffer; freeing it (`ReleaseFirmware`, `FreeKernelMemory`) gives the entry back, the heap block's kind says so |
| device-file | `CreateDevice` with a name (in /dev) until `UnlistDevice` |
| block-device | `RegisterBlockDevice` until `UnlistBlockDevice(s)` |
| network-adapter | `RegisterNetworkAdapter` (interfaces are never taken away yet) |
| audio | `RegisterAudioOutput` until `UnregisterAudioOutput` |
| input | a USB keyboard, pointer or control key set taken from its pool until the interface is unplugged |

A table entry (`Io.LedgerTable`, plain Pascal with a host test) has
the owner, kind, key, size, time, a 32-character text (a firmware
file's name, a device's) and four return addresses walked from the frame
pointers (the kernel keeps them, `-OoNOSTACKFRAME`). Entries are found by kind and key through a hash
and listed per owner; the table has 8192 entries (65536 in checking
mode) in memory the kernel takes at start; what does not fit is
counted as dropped. `Io.ResourceLedger` holds the table behind a spin
lock (a give may come at dispatch level).

The handler kind holds the GPIO interrupt lines: `ConnectGpioInterrupt`
takes one per connected pin as its consumer (the touchpad's i2c-hid
node, say), named "*controller* pin", and `DisconnectGpioInterrupt`
gives it back, so a consumer's removal that leaves its line connected
is reported. The kinds not yet fed by any routine (io-ports, display,
class, event) are in the ABI for the drivers phase 3 converts: I/O
port ranges have no claim routine.

### The check after removal

`RemoveDeviceNode` marks the owner removed and schedules its check:
the "Ledger" thread looks 1000 ms later (`RemovalSettleMilliseconds`,
so a driver's own removal work finishes first) and logs either

    [ledger] 1-4:1.0 (usb-storage): nothing left after its removal

or what is left, by kind, then each entry with where it was taken,
named through the kernel's symbols:

    [ledger] 1-9:1.0 (hid): left after its removal: 8 memory, 2 dma-buffer, 1 thread (memory: 9 KiB)
    [ledger]   dma-buffer (4 KiB) taken at Io.Dma.AllocateAlignedDmaBuffer+0x1C3 <- ... <- Drivers.UsbHid.ProbeUsbHid+0x1D8
    [ledger]   thread UsbLights (142) still running

and posts `DeviceEventLedgerLeak` on the device event stream. A
leak is reported, not freed.

A thread counts as running until its routine has returned (its
`ExitEvent` signalled by `RunSystemThread`); what is left of it after
that is the kernel's end of a thread. Before it scans, the check gives
the owner's threads up to 1000 ms in all to return
(`AwaitOwnerThreadsEnd`, `ThreadEndWaitMilliseconds` in
`Io.LedgerReports`): a stopped driver's thread signals its driver
("ended") and then returns, and the device manager checks a stopped
driver's removal at once, so without the wait a thread between the two
was reported (NVMe's recovery thread after a recovery's removal). This
is the kernel's `kthread_stop`: it waits for the thread's exit, so no
driver needs a join of its own. A thread still in its routine after the
wait is reported as before.

### Checking mode

`driver.check=NAME[,NAME...]` (or `all`) puts drivers in checking
mode (`TDriverDescription.Checked`, `DeviceDriverChecked` in the
drivers list); `driver.check.panic` stops the system at the first
failed check. For a checked node:

- every heap block it takes is an entry with its back trace;
- **a foreign release**: giving back what an unrelated owner took
  (`ClassifyLedgerRelease`: fine when it is the owner, the kernel, or
  one node is the other's ancestor: a bus driver for its child);
- **an unknown release**: giving back what is not in the table (a
  double free; only while the table never dropped an entry);
- **use after removal**: taking something, queueing a deferred call or
  setting a timer of a removed node. Queueing and timers may run at
  any level, so they only count the use (`NoteLateLedgerUse`); the
  ledger thread reports it.

A failed check is logged as `[ledger] ... CHECK FAILED: ...` with both
owners, the kind and key and the releaser's back trace, and posts
`DeviceEventLedgerCheckFailed`. Violations wait in a small ring; the
thread is woken through a deferred call (a give may be at dispatch
level, where events cannot be signalled from every context).

### The firmware service's additions

`Io.Firmware` (`RequestDeviceFirmware`): a list of candidate names
tried in order (up to 8: the newest API version first, as Linux's
drivers do), `/lib/firmware/updates/` before `/lib/firmware/`, optional
files (`FirmwareOptional`: not found is not an error and not logged
as one), a resume cache (`FirmwareKeepForResume`: up to 16 files kept
as the kernel's, so a resume does not wait for the disk), the node's
properties (`firmware.tried`, `firmware.file`, `firmware.size`,
`firmware.crc32`) and the device events `FirmwareRequested` and
`FirmwareAnswered`. The delivered buffer is the requesting node's, a
firmware entry with the file's name. `RequestFirmware` (one name, the
current owner) stays for the drivers not converted.

### Node-owned DMA attributes

`Io.NodeDma`: a node's DMA attributes (coherency, windows, addressing
limit, boundary, IOMMU domain) are worked out once, from its bus, and
kept with it: a PCI function's host bridge's with the function's own
IOMMU domain (`GetPciDmaAttributes`), an ACPI or device tree device's
platform record (`_CCA`, `_DMA`; `dma-coherent`, `dma-ranges`), else
its parent's (a USB device's is its xHCI controller's). A bus driver
sets them (`SetNodeDmaAttributes`); a driver narrows them
(`LimitNodeDmaAddresses` for a 32-bit engine, `LimitNodeDmaBoundary`).
`AllocateNodeDma`, `AllocateAlignedNodeDma`, `FreeNodeDma`,
`MapNodeDmaPhysical` and `UnmapNodeDmaPhysical` take the node, its
attributes and its ownership, whichever thread calls. Every PCI driver
takes its function's node's attributes (`GetPciFunctionDmaAttributes`);
they still keep a copy and call `Io.Dma` with it (the calls by node
come with phase 3's conversions).

### What user space sees

`/dev/devices` has a ledger part per node (`DevicePartLedger`,
`TAbiDeviceLedger`): counts and bytes by kind, the checking flags
(`DeviceLedgerChecked`, `DeviceLedgerRemovalChecked`), the leaks the
check found and the failed checks; for root the entries, paged by
`AfterEntry` (the scanned threads, timers, deferred calls and vectors
first, as entries with a name or routine, then the table's), each with
its key, size, time, text and where it was taken: the first routine of
its back trace outside the heap and the DMA service, by name
(`Io.LedgerQueries`). `devices show` prints it as "Resources held";
`devices drivers` marks drivers in checking mode; Device Manager's
Resources page shows it under "Held by its driver".

### What USB unplug found

The check runs on the real removal path, USB unplug
(`make usb-ledger-qemu-test`). Every driver QEMU can plug left
something; the fixes:

- **xHCI kept a gone device's DMA memory.** The record stays (a class
  driver may still hold the device) but its rings, interrupt pipe
  buffers, contexts and transfer pages are freed once the slot is
  surely disabled (`ReleaseGoneDeviceMemory`, under the transfer lock;
  a transfer started meanwhile finds the device gone, and the page
  copies check for freed pages). Opening endpoints
  (`ConfigureEndpoint`, `UsbStartInterruptIn`, `UsbStartBulkIn`,
  dropping one, configuring a hub) takes the transfer lock too, and
  their memory is the controller's whichever class driver opens it.
  The record, its configuration descriptor and a hub's state are the
  controller's.
- **HID never freed its interface record.** It is freed by the removal
  handler; the keyboard lights thread holds a lock while it sends, so
  taking the routine back waits for one being sent.
- **USB keyboards, pointers and control keys come from pools** (kept
  for the next device so names stay): the pool's memory is the
  kernel's; a device holds an input entry while it uses one.
- **USB audio had no removal.** `UnregisterAudioOutput` stops the
  output, takes its routines back, frees its ring, takes /dev/audioN
  away and moves the default to another output; writes on it fail with
  `ErrorNoDevice`. The next output registered takes its place (audioN
  again) with its streams and monitor. Before, every plug used up one
  of four places.
- **Game controllers stayed registered** with their record (and used up
  the 32 places): unplugging unregisters the host, waiting for the
  thread's pass, then frees the record.
- **usb-storage's record** stays as its device object's extension (a
  volume may still send a request, which fails): the kernel's. One that
  never came up is freed.
- **Device and block device objects, driver objects** are the
  kernel's (a module's driver objects are deleted when its last driver
  is unregistered, `DeleteModuleDriverObjects`); what the node holds is its /dev entry and its place in the
  block device list, given back by `UnlistDevice` and
  `UnlistBlockDevices`.

### Design corrections

- **Reporting, not reclaiming.** The design frees what is left after
  `RemoveDevice`. Without stop paths a driver's thread or interrupt may
  still run, so freeing under it would be worse than the leak. Phase 2
  reports; phase 3 reclaims what is left once drivers stop properly.
- **Scans for what has an owner field, a table for the rest.**
  Recording every heap block in a table costs a hash insert per
  allocation; counting per owner in the heap is exact and free, and
  the table holds blocks only in checking mode. Threads, timers and
  deferred calls are found by scanning their owner fields.
- **"Removed" is not "gone".** Objects outlive their node by design
  (device objects, block devices, records a device file points into).
  The ledger separates what the node holds (its /dev entry, its
  registration) from the object (the kernel's), so a removal is clean
  when the node's registrations are given back.
- **The check waits a moment.** Removal handlers and the device
  manager's own work run on after the node is marked removed; the
  check waits 1000 ms on its thread, which also keeps it out of the
  removal path's locks.
- **Shared threads are the kernel's.** A service thread started by the
  first device of its kind would otherwise be that device's forever.

### Tests

- `make device-nodes-test` (host): the table (finding by kind and key,
  owners' lists and totals, own, foreign and unknown releases,
  handing over, a full table, the release verdict).
- `make usb-ledger-qemu-test`: q35 with QEMU's xHCI and a hub, every
  driver checked (`driver.check=all`); a keyboard, a mouse, a tablet, a
  USB disk, a USB audio device, a mouse behind the hub and a hub with a
  keyboard on it plugged in and out `CYCLES` times (2): each removal's
  check finds nothing left and no check fails; `devices show` prints
  the xHCI controller's ledger by kind with entries; `devices drivers`
  marks checked drivers. QEMU has no USB camera, so UVC is not covered.
