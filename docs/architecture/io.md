# I/O, storage and the I/O manager

<!-- summary: Block I/O, drivers/devices/requests, USB hubs, SD cards, platform devices, serial ports, DMA -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

## I/O and storage

Started from phase 1 by `Io.Startup`, in dependency order:

1. **ACPI** (`Firmware.Acpi`) finds the system description tables through
   the RSDP the loader passed on. A table (the RSDT and XSDT too) is used
   only if its length covers its 36-byte header and is not absurd and its
   checksum adds up (`Firmware.AcpiTableChecks`, `make acpi-table-test`),
   so a root table of length 0 cannot count garbage entries; empty root
   entries are skipped.
2. **PCI** (`Io.Pci`) scans every bus in the MCFG table's ECAM windows.
   Buses with devices stay mapped (uncached, via `Memory.DeviceMapping`).
   Then the **ACPI namespace** is loaded (see below), which needs PCI
   configuration space and gives the routing of PCI interrupt lines and
   the **platform devices**: the devices only the namespace describes
   (see "Platform devices" below).
3. **Storage drivers** (`Drivers.Ahci`) register whole-disk block devices
   named `disk0`, `disk1`, ... Each disk has a device object of the `ahci`
   driver, without a name; the block device sends it read and write
   requests. The AHCI driver uses every command slot of a port: on disks
   with native command queuing, reads and writes are queued commands
   (READ/WRITE FPDMA QUEUED, up to the disk's queue depth at once);
   flushes, and everything on disks without NCQ, run alone. Data moves
   straight to and from the request's pages (one PRDT entry per page,
   translated with `TranslateVirtualAddress`); only buffers that cannot
   be translated use the port's 64 KiB bounce buffer. Requests complete
   from its MSI interrupt (polling while disks are identified, or without
   MSI). Commands have a 5 second deadline (`Kernel.Timers`); a command
   that fails or times out fails every request running on the port with
   `ErrorIo`, and the port is reset as the AHCI specification describes
   (stop, clear errors, COMRESET if the device is still busy, start).
   The reset runs in the port's `AhciRecovery` thread, not the deferred
   call: it waits for the controller (up to seconds), and the requests
   only fail once the port stopped, since the controller writes their
   pages until then. Nothing starts meanwhile; a port that does not come
   back fails later requests at once. The port's memory (command list,
   tables, bounce buffer) is DMA memory of the controller (`Io.Dma`), and
   request pages are given at their bus addresses (a page the controller
   cannot reach is bounced) with the cache maintenance a non-coherent
   controller needs; a controller without 64-bit addressing stays below
   4 GiB.
   ATAPI devices (optical drives, signature EB140101h) are read-only disks
   of their medium's block size: IDENTIFY PACKET DEVICE gives the model,
   SCSI READ CAPACITY(10) the size, and reads are READ(10) commands in
   ATAPI packets, never queued. A drive without a readable medium is left
   alone. The tests put a 64-block medium in a drive on the fifth port.
   The block cache writes dirty lines back in batches
   (`WriteBlocksTogether` sends all requests before waiting), which is
   what keeps several commands in flight; the disk statistics filter
   reports the most requests in flight at once. The tests attach a disk through QEMU's
   blkdebug that fails reads of one sector.

   Virtio block devices (`Drivers.VirtioBlock`, on the virtio 1.0 PCI
   transport in `Drivers.VirtioPci`) are disks too, of the `virtio-blk`
   driver. A request is a descriptor chain on a split virtqueue: header,
   data pages from the driver's bounce pages (128 KiB a command) and a
   status byte. Requests complete by MSI-X interrupt (or are polled).
   Flushes are sent when the device has a volatile write cache. The tests
   attach a virtio disk holding a copy of the ext4 test partition.

   NVMe controllers (`Drivers.Nvme`, queue pairs in `Drivers.NvmeQueues`)
   are disabled, given an admin queue pair, enabled and identified; one
   I/O queue pair is created, and every active namespace becomes a disk
   of the `nvme` driver with its logical block size. Admin commands are
   polled. I/O commands complete by MSI-X or MSI. Data goes through the
   controller's bounce pages, up to 128 KiB (or the controller's largest
   transfer) a command, described by PRP entries or a PRP list. Only the
   completion carrying the identifier of the command waited for counts:
   a late one of a command given up is dropped (`TakeCompletionFor`). A
   command that times out resets the controller (disabled, which ends
   what it had, queues emptied and created again) before its bounce
   pages are used again: in place when polled, from the `NvmeRecovery`
   thread when a timer notices it on an interrupt driven controller
   (requests wait meanwhile, the timed out one fails). Queues, bounce
   pages, PRP list and identify data are its DMA memory (`Io.Dma`, at
   bus addresses). `make nvme-queue-test` plays the controller in memory.
   The tests attach an NVMe disk holding a copy of the FAT32 test
   partition.

   USB: xHCI controllers (`Drivers.Xhci`, TRBs and ring bookkeeping in
   `Drivers.XhciTrbs`, ring memory in `Drivers.XhciRings`, the transfer
   waited for in `Drivers.XhciTransfers`)
   are taken over from the firmware, reset and given a device context
   array (with scratchpad pages), a command ring and an event ring. Events
   come by MSI-X or MSI (or are polled); a deferred call takes them off
   the ring and wakes whoever waits for the command or transfer. At start
   every connected port is reset and its device enumerated: a slot is
   enabled, the device addressed, its descriptors read and its first
   configuration set. Class drivers bind to interfaces, not devices
   (`Drivers.UsbInterfaces`): the configuration descriptor is walked
   into its interfaces (`Drivers.UsbDescriptors`: one entry per
   interface number with setting 0's class, subclass, protocol and
   endpoints, its HID report descriptor length, how many alternate
   settings it has and where its descriptors are), the device and each
   interface get a device node (`Drivers.UsbBus`,
   [device-nodes.md](device-nodes.md) "USB"), and the device manager
   matches them against the drivers' tables (Linux's `usb_device_id`
   rules, `Io.UsbMatching`): the generic driver `usb` binds the device,
   interface drivers (`RegisterUsbInterfaceDriver(Driver, Name, Matches,
   Probe)`: hub, usb-storage, gamepad, qmk-backlight, hid, audio,
   bluetooth, video) its interfaces, best rank first and registration
   order among equals, a driver's probe declining passing the interface
   on. A composite device thus gets a driver per interface: a wireless
   keyboard and mouse receiver's boot keyboard and mouse interfaces are
   two HID interfaces. A driver may claim more interfaces of the
   function it drives from its probe (`UsbClaimInterface`: the audio
   driver, offered the audio control interface, claims the streaming
   interface with it). Each driver of an interface adds its own resume
   and removal handlers (`UsbAddResumeHandler`, `UsbAddRemovalHandler`),
   and a device has up to eight interrupt IN endpoints read over and
   over (one per interface that wants one, each with its own buffer and
   handler). After the offers, each interface is logged on one line:

   ```
   [usb] Port 1-2: device 3554:FC03, full speed
   [usb] Port 1-2: interface 0: HID boot protocol keyboard
   [input] USB keyboard usbkeyboard0
   [usb] Port 1-2: interface 1: HID report protocol, report ids 1 2 3: keyboard none, pointer report 1
   [input] USB mouse, with a wheel
   [usb] Port 1-2: interface 0 class 03/01/01 (HID boot keyboard), endpoint 81 interrupt IN 8 bytes, report descriptor 63 bytes, driver hid
   [usb] Port 1-2: interface 1 class 03/01/02 (HID boot mouse), endpoint 82 interrupt IN 8 bytes, report descriptor 118 bytes, driver hid
   ```

   (`Port 1-2` is controller 1's root port 2; behind hubs each hub's
   port follows, `Port 1-2.4.1`. class/subclass/protocol in hex; "no driver" for an interface nobody
   took, with the HID driver's reason on a line before it when it was a
   HID interface: its report descriptor not read or not understood, or
   describing neither a keyboard nor a pointer.) Devices come and go
   while the system
   runs: a port whose connection changes raises a port status change
   event, which wakes its controller's `UsbPorts` thread (`RunPortWatcher`,
   one per controller; it also looks at every port once a second, for
   polled controllers). A port
   that lost its connection has its device taken away: marked gone (its
   transfers fail, the one being waited for at once), its slot disabled,
   its class drivers told and its nodes removed (its interfaces' first).
   A port that gained
   one is enumerated as at startup once the connection has settled
   (100 ms). The record of a device taken away is kept, since its class
   drivers may still hold it. Transfers
   move through each device's DMA pages (64 KiB), and only events for the
   TRBs being waited for count. A control request the device STALLs (a
   request it does not support, like SET_IDLE on many mice), or that
   ends in a babble or transaction error, halts endpoint 0: it is reset
   (Reset Endpoint, then Set TR Dequeue Pointer past the failed
   request's TRBs) so the next request goes through.

   A broken or hostile device (or a misbehaving controller) may only fail
   that device, never corrupt kernel memory, hold a processor at dispatch
   level or wedge the controller. Configuration descriptors leave out
   endpoints naming endpoint 0 (00h, 80h), with reserved address bits, of
   the control type, without a packet size or repeating an address; the
   xHCI driver itself refuses endpoint 0 (whose contexts are the slot's
   and the control endpoint's) and an endpoint already open. HID report
   offsets are worked out in 64 bits, a report described as longer than
   1 KiB is not used, key arrays are read up to 256 entries and every bit
   is checked against the report's length. A transfer that times out is
   taken off its endpoint before its DMA pages are reused (Stop Endpoint,
   or Reset Endpoint if it halted meanwhile, then Set TR Dequeue Pointer
   past it); if the controller refuses, the device is failed: marked
   gone, its slot disabled, and taken away by the port watcher (its
   drivers told) until it is unplugged. A halted bulk endpoint is reset
   at once and the transfer reports a stall (`UsbTransferStalled`); the
   class driver clears the device's side (`UsbClearEndpointHalt`, which
   also starts the controller's side of a bulk endpoint afresh: Stop
   Endpoint, then Configure Endpoint dropping and adding it, as Linux's
   `usb_reset_endpoint`, so both sides' sequence numbers or data toggles
   agree after a halt is cleared that was not a stall's). A class driver
   whose device stopped answering can have it reset on its port and set
   up again in place (`UsbResetDevice`: old slot disabled, then as after
   waking, without its resume handlers); one that cannot be is failed. A
   command that times out is aborted (Command Abort; a controller whose
   ring does not stop is given up). A device that fails to enumerate
   gives its slot back (Disable Slot) and its memory, once the controller
   let go of the slot; one that cannot be set up again after waking is
   taken away (and enumerated afresh). Event TRBs are read after their
   cycle bit, residues and interval exponents are clamped. `make
   usb-descriptor-test` runs crafted and randomly mutated descriptors
   from buffers that end at a protected page (a read past them crashes
   the test) and the ring and transfer bookkeeping in memory. USB mass storage (`Drivers.UsbStorage`,
   Bulk-Only Transport) sends SCSI commands in command block wrappers:
   INQUIRY, TEST UNIT READY with REQUEST SENSE, START STOP UNIT, READ
   CAPACITY(10) and (16), MODE SENSE(6), READ/WRITE(10) or (16) and
   SYNCHRONIZE CACHE(10). Each device becomes a disk of the `usb-storage`
   driver, whose requests run in the caller's thread, marked removable
   (read-only if MODE SENSE's header has write protect set). Unplugged,
   its requests fail and its removal is announced (below). The transport
   (`Drivers.UsbStorageTransport`, its decisions in
   `Drivers.UsbStorageStatus`, host tested) has every stage under the
   xHCI driver's 5 s deadline: a stalled data stage is cleared and the
   status still read, a stalled status read cleared and tried once more;
   a status is used only if all of it came, with its signature, this
   command's tag, a residue no larger than asked and status 0 or 1. A
   try whose transport failed (a stage that timed out or failed, a
   status that may not be used) is logged (command, length, tag, stage,
   what happened) and recovered from as Linux climbs, the command sent
   again whole each time: Bulk-Only reset recovery (class reset, both
   halts cleared), then (or if that fails) the device reset on its port
   in place, then the command fails (three tries); a device that fails
   two commands that way in a row is given up until replugged. So a
   write counts as done only when the status of that very try says so,
   and one cut short by a reset is sent again whole to the same blocks.
   A failed command has its sense read at once (REQUEST SENSE, as Linux's
   usb-storage); a unit attention or aborted command is sent again (three
   times at most). Commands over a second, and each bring-up step that
   fails or takes over a second (endpoints, TEST UNIT READY wait,
   capacity, INQUIRY, MODE SENSE, partitions and volumes), are logged
   with their time. Reads and writes must move all their data; INQUIRY,
   REQUEST SENSE, MODE SENSE and READ CAPACITY may answer short. Getting
   ready follows Linux's sd: a unit attention is asked again at once,
   "becoming ready" waited for (10 s at most, by the clock),
   "initializing command required" answered with START STOP UNIT, no
   medium ends the wait, and so does a device that does not answer even
   after resets. The capacity must give a power of two block size from
   512 to 4096 bytes; a last block of FFFFFFFFh has READ CAPACITY(16)
   asked, and blocks past 2^32 are read and written with the 16-byte commands. Only logical
   unit 0 is used. A UAS disk is driven by the uas driver (its UAS setting, streams on SuperSpeed: `make uas-qemu-test`) and usb-storage leaves it alone. The tests attach a USB stick holding a copy of the
   exFAT test partition, and the input test plugs a second one in and
   out while the system runs. `make usb-storage-recovery-test`
   (`scripts/test-usb-storage-recovery.py`) starts from a system stick
   behind a hub whose first two READ statuses are dropped (kernel option
   `usbstoragefaults=2`) and whose primary GPT entries are overwritten:
   the log must show the reset recovery, the device reset in place and
   the backup GPT, and the system must start from the stick and write
   to it.

   SD cards (`Drivers.Sdhci`, see "SD cards" below) come last, so the
   other disks keep their names.
4. **Partitions** (`Io.Partitions`) are read from GPT (with CRC checks) or
   MBR (including logical partitions) and registered as `disk1p2` etc. A
   GPT whose primary header or entries do not check out gives way to its
   backup (at the block the primary header names, else the last block),
   as UEFI and Linux do; an entry array with a bad checksum is read a
   second time first, and the log says whether the disk returned wrong
   data once, the same damaged entries, or other data again. A
   partition device forwards requests to its disk with an offset.
5. **Device objects** for every disk and partition (`Drivers.DiskDevices`,
   see below).
6. **File systems** are mounted on every partition (and on disks without a
   partition table) by the first driver whose probe accepts it.

From then on a disk that arrives (a USB disk plugged in) goes through
steps 4 to 6 on its own (`Io.DiskArrival.AnnounceDiskArrival`): its
partitions are read, it and they appear in `/dev`, and their volumes are
mounted, as `/volumes/<name>` for programs. A disk that goes
(`AnnounceDiskRemoval`) is marked removed, so every read, write and
flush of it and its partitions fails at once; its volumes are taken away
(see "Volumes going away"), the block cache forgets it (dirty lines of
a removed disk are dropped, not written), and it and its partitions
leave `/dev` (`UnlistDevice`) and the list of block devices. The
objects stay, since the cache and the file systems may still hold their
addresses. A disk's partitions are also dropped, the same way, when its
table is read again on request (`Io.PartitionRescan`, see "Disks from
user mode"), and the new ones go through steps 4 to 6.

Block devices are objects of type `BlockDevice`. All file system metadata
and data reads go through `Io.BlockCache`, which caches 4 KiB lines per
device, evicts least recently used first, and lets callers read any byte
range regardless of the device's block size. Its size follows the memory
there is (see "The block cache" under File systems).

**Discarding.** A disk that can be told its blocks hold nothing says so
(`TBlockDevice.SupportsDiscard`, `MaximumDiscardBlocks`), and
`DiscardBlocks` sends it `IoFunctionDiscard` requests (whole blocks, at
most 1 GiB each; a partition's are shifted onto its disk);
`Io.BlockCache.DiscardDeviceRange` first forgets the cache lines lying
wholly inside the range. NVMe controllers that report Dataset Management
(ONCS bit 2) get a Dataset Management command with the deallocate
attribute, one range each; AHCI disks reporting TRIM (IDENTIFY word 169)
a DATA SET MANAGEMENT command with the TRIM feature, its ranges (up to
64 of 65535 sectors) in a 512-byte block of the bounce buffer, run alone
like a flush; virtio disks offering VIRTIO_BLK_F_DISCARD a discard
request (header, one segment, status) of at most max_discard_sectors;
and the RAM disk gives every page of the image wholly inside the range
back to the page allocator (it keeps a table of its pages: a discarded
one reads as zeros until a write gives it a fresh page). The disk
statistics count discards and their bytes.

## The I/O manager: drivers, devices, requests

`Io.Manager` keeps driver objects and device objects:

- A **driver** has a name and a dispatch table, one routine per request
  kind: open, close, read, write, control. A missing open or close means
  nothing to do; any other missing routine makes that request
  unsupported. Driver objects are in a list; each device holds a
  reference on its driver. `DeleteDriver` is a driver object's
  unregistration: its routines are cleared (a device that outlives it,
  held open by a handle, fails requests as unsupported instead of calling
  into a module that is gone), it leaves the list, and it is freed with
  its last device. When the last of a module's drivers is unregistered
  (its module goes, `UnregisterModuleDrivers`), the device manager calls
  `DeleteModuleDriverObjects`: every driver object whose routines are
  all that module's is deleted. Before that a driver object was kept for
  good, and its dispatch table, in the kernel's heap, named the module's
  routines: every old copy of `nvme` and `virtio-blk` was kept at a
  recovery's swap ("kept by ... (a routine) ... +192 in a heap block of
  240 bytes": the object header is 144 bytes, the name 32, so read,
  write, flush and discard are at +192, +200, +216 and +232, all
  `TransferNvme` or `TransferVirtioBlock`). Every module whose drivers
  make a driver object (the storage drivers, usb-storage, mmc and
  memstick block, TPM, MEI, the serial ports, keyboards) is covered
  without a change of its own.
- A **device** belongs to a driver and has a name, a kind (character or
  block), an owner, a group and permission bits like a file, a size (block
  devices), and an extension: memory for the driver's state of that device.
  It also says what programs are told a handle to it is (`HandleKindConsole`
  for the console, `HandleKindNullDevice` for `null`, otherwise
  `HandleKindDevice`).
- Opening a device makes a **device file** object: the device, the position
  (block devices) and a context pointer for the driver's state of that
  open. Closing its last handle sends the driver a close request.
- A device created without a name is not listed under `/dev`; only the
  kernel reaches it (the AHCI disks below the block devices). A device
  can be **exclusive**: one open at a time (the input devices, which the
  console holds open).
- Every operation is a **request** (`TIoRequest`: the kind, the device and
  device file, a kernel buffer, length and offset, or a control code and
  argument), handed to the driver by `CallDriver`. The driver either
  finishes it and returns its status (an Abi error code, with the bytes
  moved or the control result in `Information`), or returns
  `StatusPending`, keeps it, and calls `CompleteRequest` later - usually
  from a deferred call after its device interrupted. Every request
  completes exactly once: completing runs the request's completion
  routine, if it has one, or signals its completion event.
  `CallDriverAndWait` sends a request and waits for it.
- Devices can be **layered**: `AttachDevice` puts a filter device on top
  of a device's stack, and requests sent to any device of the stack start
  at its top. A filter passes a request down with `ForwardRequest`,
  optionally with a completion routine of its own (at most four layers);
  a filter without a routine for some request kind passes it on
  unchanged. On completion the layers' routines run innermost first, then
  the sender's completion - also for requests completed later from an
  interrupt.
- A driver holding requests until something happens keeps them in a
  **request queue** (`QueueRequest`, `TakeQueuedRequest`). Programs wait
  for their requests alertably (`Io.DeviceFiles`); when the thread is
  alerted (ended, or stopped by job control), `CancelRequest` takes its
  request out of the queue and completes it with `ErrorInterrupted`,
  and the call is restarted after a stop. Device files and block
  devices send their requests as bounded requests
  (`CallDriverAndWaitBounded`, see "Ending other programs"), so a
  driver that never completes one cannot keep a process from ending. Drivers that wait themselves
  (the console) wait alertably too. Buffers are always kernel memory
  (system calls copy through their transfer buffer). A device whose
  hardware went away (an unplugged disk) leaves `/dev` with
  `UnlistDevice`; the object stays, as handles and stacks may name it.

`Kernel.IoSelfTest` checks the asynchronous paths on every boot with a
test driver that holds its reads: completion from a deferred call,
completion routines, cancelling the request of an alerted thread, and a
filter on top of the test device.

The drivers so far:

| Driver | Devices |
|---|---|
| `memory` (`Drivers.MemoryDevices`) | `null`, `zero`, `full`, `random`, `urandom` (RDRAND, or a TSC-seeded xorshift without it), all `rw-rw-rw-` |
| `console` (`Drivers.ConsoleDevice`) | `console` and `tty` (which opens the program's controlling terminal, see "Pseudo-terminals"): reads and control requests go through the console's line discipline, writes to `Io.Console`; control requests get and set the modes, the size and the foreground group and take a pending Ctrl-C |
| `pts` and `ptmaster` (`Drivers.PseudoTerminalDevices`) | `ptsN`, `rw-rw-rw-`, made as pseudo-terminals are first needed: a terminal like the console; and an unnamed master device for each, opened only by `CallCreatePseudoTerminal` |
| `disk` (`Drivers.DiskDevices`) | one block device per disk and partition, `rw-------` for root; any offset and length (through a one-block buffer, around the block cache: reads write the cache back first, writes drop what it holds of the disk and of its partitions); a write that reaches into a mounted volume (through its partition, or the whole disk at its sectors) is refused; flushes reach the disk; control requests describe the disk and have its partition table read again (see "Disks from user mode") |
| `ps2keyboard` (`Drivers.Ps2Keyboard`) | `keyboard`, exclusive, `rw-------`: the characters typed (`Io.InputDevice`) |
| `serial` (`Drivers.SerialDevice`) | `serial0`, exclusive, `rw-------`: the characters received on the console's UART (COM1, or the SPCR's or stdout-path's), which the console holds open |
| `serialport` (`Drivers.SerialPorts`) | `serial1`, `serial2`..., `rw-rw-rw-`: every other UART, for programs (see "Serial ports") |
| `events` (`Io.InputEvents`) | `events`, one opener at a time, `rw-------`: every keyboard's and pointing device's input events (`TAbiInputEvent`); while open, the keyboards stop typing into the console |
| `ahci` (`Drivers.AhciRequests`) | one unnamed device per SATA disk, asynchronous |
| `sdhci` (`Drivers.Sdhci`) | one unnamed device per SD card, requests in the caller's thread |
| `diskstats` (`Drivers.DiskStatistics`) | a filter on each disk's storage device counting completed reads and writes, their bytes, and failures; written to the kernel log after the self tests and at the end |

Programs reach every device as `/dev/<name>`, whatever their root
directory: `Processes.FileCalls` recognizes those paths (and `/dev`
itself, which lists the devices), checks the permission bits on open and
sends reads, writes, seeks (block devices) and control requests to the
device. The first program's standard handles are opened on `console`.
`/dev/dri/NAME` is the device `NAME` (the graphics nodes `card0`,
`renderD128`, as Linux programs open them; docs/Graphics.md). A name
under `/dev` that is no device is looked up in the file system (the
system volume's `/dev` folder), so folders made there are reached:
`/dev/shm`, the memory volume `/etc/fstab` mounts for `shm_open`.

A control request either carries a number (`CallControlHandle`) or a
record (`CallControlHandleWithData`, 277: the kernel copies the record
in, the driver works on its copy as the request's buffer, and the
kernel copies it back; what an ioctl with an argument structure is). A
driver whose records name further memory or handles (the graphics
devices' arrays, strings, shared buffers) reaches its caller's through
`Io.Requester` while its dispatch routine runs in the caller's thread:
the checked copies of `Processes.UserAccess` and the caller's handle
table, never user pointers directly. A device may give a mapping as a
list of ordinary pages (`TIoRequest.MapPages`, mapped and referenced
like a section's) instead of a contiguous physical range, `mmap` of a
device handle is the device's mapping (`MAP_SHARED`, no `MAP_FIXED`),
and a device file may keep a ready event of its own
(`TDeviceFile.ReadyEvent`, preferred to the device's by the waits and
polls) for devices whose opens each have their own input.

### SD cards

`Drivers.Sdhci` drives SD host controllers (the SD Host Controller
Simplified Specification, versions 2.00 and 3.00) and makes the SD
memory card, MMC or eMMC in a slot a disk of 512-byte blocks.

- **Finding them.** On PCI, class 08h subclass 05h (QEMU's
  `sdhci-pci`): the first slot, whose BAR the slot information register
  names, interrupts by MSI or the PCI line. As ACPI platform devices: the
  Raspberry Pi 4's EMMC2 (`BRCME88C`, its SD card slot) and its Arasan
  controller (`BCM2847`; usually wired to the Wi-Fi chip, but the
  firmware can route the SD card to it), interrupts from `_CRS`.
- **Intel's functions** (`Drivers.Sdhci.PciSlots`, sdhci-pci-core.c's
  `pci_ids[]` and the byt/glk `sdhci_pci_fixes`): Bay Trail, Braswell,
  Sunrise Point, Denverton, Cedar Fork, Broxton, Apollo Lake, Gemini
  Lake, Cannon Point, Ice Lake, Elkhart Lake, Comet Lake, Jasper Lake,
  Lakefield and Alder Lake. Each function is wired to one thing: an
  eMMC function (e.g. 31CC Gemini Lake, 5ACC Apollo Lake;
  `byt_emmc_probe_slot`) is non-removable, 8-bit, with a reset line
  (`sdhci_pci_int_hw_reset`: bit 4 of power control, 9 us, then 1 ms);
  an SDIO one (31D0, 5AD0) non-removable; an SD one (31CA, 5ACA) a card
  slot (`byt_sd_probe_slot`; the controller's own card detect: the
  ACPI GpioInt Linux prefers is not taken). All take Intel's
  `sdhci_ops`: the card clock stopped alone before the divider changes,
  bus power written again for up to 2 ms until it reads on, high speed
  as SDR25 in host control 2; Apollo Lake's and Bay Trail's SD slots
  wait 15 ms after power off. The slot names its kind in the log
  (`Slot on 8086:31CC (Gemini Lake eMMC)`). Intel's `_DSM`
  (`Drivers.Sdhci.IntelDsm`, intel_dsm: F6C13EA5-...-29F7E8D5BD61,
  revision 0, function 0's mask) is called after each signal voltage
  switch (function 3 for 1.8 V, 4 for 3.3 V), as
  `intel_start_signal_voltage_switch`; the result is ignored. The function's ACPI companion's `_PS0` is not run at start: as Linux's
  `acpi_device_init_power`, a companion without `_PSC` or power
  resources is taken to be in D0 as the firmware left it (Apollo Lake's
  `\_SB.PCI0.SDHA` keeps its power gating enables then, and its eMMC
  works). Not done: LTR, drive strength selection, presets,
  CQHCI, HS200/HS400.
- **The host** (`Drivers.Sdhci.Host`: registers, status, reset and buffers;
  `Drivers.Sdhci.CardPower`: power, clock, bus width, switches;
  `Drivers.Sdhci.Commands`: commands and data): reset, bus power at the
  supply voltage the mmc core chose (`ios.vdd`, the highest window of
  ocr_avail: `sdhci_get_vdd_value`, then `sdhci_set_power_noreg`'s
  clear and one write of voltage and power; a controller asked for a
  voltage its capabilities do not name may leave bus power off, and
  then not even CMD0 completes - Apollo Lake's and Gemini Lake's eMMC
  hosts name 1.8 V only, and were given 3.3 V until December 2026;
  the card
  is powered off a moment first, so a card left at 1.8 V by whoever ran
  before comes back to 3.3 V signalling; host control 2's UHS mode,
  driver type, tuning bits and 1.8 V enable are cleared), the card clock from the base clock (the 10-bit divider of
  version 3, powers of two before), commands that wait for "command
  complete" (and "transfer complete" for busy signalling and data) by
  interrupt - the handler takes and clears the status bits, a deferred
  call wakes the waiter - or by polling. An error resets the command
  line, and the data line for data errors (a failed multiple-block
  transfer is ended with CMD12).
- **UHS-I** (`Drivers.Sdhci.Uhs`, sdhci.c): on a version 3.00
  controller the capabilities' second word gives SDR50, SDR104 and
  DDR50 (any of them adds SDR12 and SDR25; SDR104 adds SDR50), driver
  types A/C/D, SDR50 tuning and the retuning timer (mode 1 only:
  `1 << (count - 1)` seconds); the maximum current register (48h,
  4 mA units) the 3.3 V and 1.8 V limits. The signal voltage switch
  (`sdhci_start_signal_voltage_switch`: 1.8 V enable in host control 2,
  checked; back to 3.3 V with 5 ms), card busy (DAT0 low in the present
  state), the UHS mode in host control 2 with the card clock stopped
  around it (`sdhci_set_uhs_signaling`; high speed enable for SDR25 and
  up) and tuning (`__sdhci_execute_tuning`: execute tuning set, CMD19 of
  64 bytes up to 40 times, buffer read ready within 50 ms, 1 ms apart;
  done when the bit clears with the tuned clock selected, else the
  tuning circuit is reset and the fixed clock used; SDR104, DDR50, and
  SDR50 where the controller asks). The Pi's slots
  (`QuirkNoOneEightVolt`: 1.8 V needs a regulator we do not drive) and
  version 2 controllers stay at 3.3 V; QEMU's `sdhci-pci` reports no
  UHS-I and takes the high speed path.
- **Data** moves by ADMA2 (32-bit descriptors, up to 32 KiB each)
  through the slot's bounce buffer: 128 KiB, physically contiguous, a
  streaming DMA buffer (`Io.Dma`) below the controller's limits, cleaned
  before the controller reads it and invalidated after it wrote it. A
  controller without ADMA2 (or with `QuirkNoDma`, or the kernel option
  `sdhcipio`) moves data through the buffer data port, a block at a time
  as "buffer read/write ready" says.
- **The mmc core** (`kernel/drivers/mmc`, Linux's drivers/mmc/core):
  each slot is an mmc host (`Drivers.Mmc.Host`: `mmc_host_ops` Request,
  SetIos, CardDetect, ReadOnly; the bus set through `mmc_ios`, power,
  clock clamped to the host's f_max, width, timing; the host claimed by
  one user at a time). `Drivers.Sdhci.MmcOperations` is SDHCI's
  `sdhci_ops` (4-bit data, SD and MMC high speed where the controller
  has it, non-removable without card detect, f_min the base clock over
  the largest divider, ocr_avail the windows of every voltage the
  capabilities name (3.3 V, 3.0 V, 1.8 V; 3.3 V when they name none or
  `QuirkVoltage33Only`), the bounce buffer as
  the largest request; 8-bit data and the reset line where the slot's
  kind says; the UHS-I operations `SwitchSignalVoltage`, `CardBusy`,
  `ExecuteTuning` where the host has them). The core's power cycle,
  signal voltage, retune (`mmc_retune`: before a request when a CRC
  error set the need, or the host's retuning period ran out) and the
  voltage choice (`mmc_select_voltage`; a full power cycle host takes
  the lowest window and is power cycled) are in `Drivers.Mmc.Host`. Finding the card (`Drivers.Mmc.Rescan`, core.c's
  `mmc_rescan_try_freq`): powered up at 400 kHz, the reset line pulsed,
  an SD card tried, then an MMC; if neither answers, powered off and
  tried again at 300, 200 and 100 kHz (never below f_min). The MMC or
  eMMC (`Drivers.Mmc.MmcCard`, mmc.c): CMD1 until ready (the highest
  shared voltage window, sector mode offered), CMD0, CMD1 again, CMD2,
  CMD3 (address 1), CMD9, CMD7, CMD8 (the extended CSD: revision, card
  type, sector count), CMD6 switches checked by CMD13 - ERASE_GROUP_DEF,
  the user area if a boot partition was left selected, HS_TIMING to
  high speed (52 or 26 MHz), then the bus width 8, 4 or 1, the first
  whose extended CSD read again matches (`mmc_compare_ext_csds`) -
  and CMD16 for a byte addressed card; DDR, HS200/HS400, the cache and
  power-off notification are not used. Its class device is of type
  `MMC` with MMC's CID fields (`prv`; the year from 1997). The SD card (`Drivers.Mmc.SdCard`, sd.c and sd_ops.c): CMD0,
  CMD8 (a version 2 card answers), ACMD41 at the host's voltage window,
  then `mmc_sd_get_cid`'s loop: CMD0, CMD8, ACMD41 until ready offering
  high capacity (CCS, HO2T), 1.8 V (S18R, where the host has a UHS-I
  mode) and XPC (more than 150 mA); a card accepting 1.8 V (S18A) gets
  CMD11 and the switch (`mmc_set_uhs_voltage`: card busy, clock off,
  1.8 V, 10 ms, clock back, DAT0 released; a failure power cycles and
  tries again, ten times, then without S18R). CMD2 (CID), CMD3, CMD9
  (CSD: capacity, command classes, TRAN_SPEED), CMD7, CMD16, ACMD51
  (SCR, `mmc_decode_scr`), CMD6 mode 0 (`mmc_read_switch`:
  `Drivers.Mmc.SdSwitch`, the bus modes, driver types and current
  limits of a 3.0 card). A UHS-I card (`mmc_sd_init_uhs_card`,
  `Drivers.Mmc.SdUhs`): ACMD6 to 4 bits, the fastest shared of SDR104,
  DDR50, SDR50, SDR25, SDR12, the current limit for SDR50 and faster
  (400/600/800 mA from the host's 1.8 V maximum), CMD6 group 1, the
  timing and clock (208/100/50/50/25 MHz), CMD19 tuning for SDR50 and
  SDR104 (DDR50's failure forgiven); a card already at 1.8 V from
  before (`mmc_sd_card_using_v18`) has the host switched to match, or
  is power cycled and brought up at 3.3 V. Otherwise CMD6 to high speed
  and 50 MHz where card and host can (else the CSD's speed), then ACMD6
  to 4 bits. The card line and the card host page say the timing
  (`UHS-I SDR50`) and `1.8 V`. The block
  driver (`Drivers.Mmc.Block`, block.c; driver object `mmcblk`): blocks
  move by CMD17/18 and CMD24/25 (multiple blocks with auto CMD12), at
  most the host's largest request a command; a failed piece is tried
  once more. Flushes have nothing to do. It also puts the card in the
  mmc classes (`Io.MemoryCards`).
- **When the card is looked for** (`mmc_rescan`). A non-removable slot
  (an eMMC or SDIO function, or no card detect) once, as the host
  starts: if nothing answers, one line - `Slot on 8086:31CC (Gemini
  Lake eMMC): no card came up (SD: ...; MMC: ...); a non-removable slot
  is not looked at again` - and nothing more (it has no `SdCards`
  thread). Laptops that store to NVMe have such an empty eMMC function;
  before this the slot was retried every two seconds for the whole
  boot (an Asus E210MA, a Pentium N4200 laptop). A removable slot then
  and on each change of its card detect: insertion and removal
  interrupts (or a quiet look every second) wake the slot's `SdCards`
  thread, which acts only when the detect changed: a removed card's
  disk fails its requests and goes away, an inserted one is brought up
  and arrives (`Io.DiskArrival`); one that does not come up is reported
  once and left until it is taken out and put in again. The Pi's slots
  have no usable card detect: a card is assumed present.
- **Quirks** (`TSdhciQuirks`): `QuirkRegisters32Bit` (narrow writes
  become read-modify-writes of the 32-bit word; block size with count,
  transfer mode with command and the status word are always written
  whole), `QuirkWriteDelay` (a pause after each write: the Arasan loses
  writes closer than two SD clocks), `QuirkBrokenCardDetect`,
  `QuirkNoHighSpeedBit`, `QuirkNoDma`, `QuirkVoltage33Only`,
  `QuirkDmaBelow1GiB` (EMMC2 without a `_DMA` saying more) and
  `QuirkClockFromFirmware` (the base clock from the VideoCore mailbox:
  clock 12 for EMMC2, 1 for the Arasan; EMMC2 falls back to 100 MHz).

Its start-up line (the tests look for it):

    [sdhci] disk6: SDHC card "QEMU!", 4096 MiB, on 1B36:0007 (SDHCI 3.00), ADMA2, 4-bit high speed at 26 MHz, interrupts

`make test` attaches a 4 GiB SDHC card (a sparse file) holding a copy of
the FAT16 test partition on an `sdhci-pci` controller (SDHCI 3.00); its
volume goes through the file system tests and is checked on the host.
`make arm64-test` does the same with a 64 MiB SDSC card holding the
ext4 partition (dirty journal and orphan included), once with
`noncoherentdma`. `make device-classes-qemu-test` adds QEMU's `emmc` on
a second `sdhci-pci`: it must come up as an MMC card of 64 MiB, of
class type `MMC`, and its disk must read.

### Realtek USB card readers

`Drivers.RtsxUsb` drives Realtek's USB card readers as Linux's
rtsx_usb, rtsx_usb_sdmmc and rtsx_usb_ms do: RTS5129 (0BDA:0129, the
Acer's internal reader on port 1-8), RTS5139 (0139) and RTS5140 (0140),
matched by vendor and product (`rtsx_usb_usb_ids`). The interface is
vendor specific (FF/06/50): bulk OUT 01, bulk IN 82, interrupt IN 83
(not used, as in Linux).

- **Transport** (`Drivers.RtsxUsb.Chip`, `.Commands`, `.Registers`): a
  batch of register commands ("RTCR", packet type, big-endian count,
  stage flag, then kind/address/mask/value per command, at most 254)
  goes on bulk OUT; the bytes of its read and check commands (and the
  data of a DI stage) come on bulk IN. Sequential reads and writes of
  the ping-pong buffer (FA00h) carry short data; single registers also
  go by vendor request 0 on endpoint 0 (the address with the operation
  in bits 14-15, byte swapped). Every bulk transfer gets at least
  600 ms (`UsbBulkTransfer` takes a timeout for it); a failed batch
  clears the state machine errors (SFSM_ED).
- **Start** (`rtsx_usb_init_chip`, `rtsx_usb_reset_chip`): SSC powered,
  IC version, package (LQFP48 or QFN24), RTS5179, then the LQFP48 LDO
  and pulls, NYET, card detect deglitch, drive strengths, DMA1, the
  over-current protection, the PHY's C2h for a crystal-free chip. The
  three chips differ only by what the chip reports (package, RTS5179):
  Linux has no per-product table.
- **SD host** (`Drivers.RtsxUsb.SdHost`, `.SdCommands`): an mmc host for
  the card layer (`Drivers.Mmc.*`): card host `rtsx_usb_sdmmc`, 250 kHz
  to 208 MHz, 4-bit, SD and MMC high speed, UHS-I SDR12/25/50, a full
  power cycle host (400 mA at 3.3 V, 800 mA at 1.8 V), requests up to 512 KiB
  (bulk transfers of 64 KiB). Commands through SD_CMD0-4 and SD_TRANSFER
  (R2 from the ping-pong buffer); blocks by the chip's DMA on the bulk
  pipe, CMD18/25 ended with CMD12; CMD6/ACMD51/extended CSD through the
  ping-pong buffer. The clock is the SSC's (`rtsx_usb_switch_clock`:
  n, divider, MCU count, SSC depth; 30 MHz / 128 at 1 MHz or less).
  Power up and off as `sd_power_on`/`sd_power_off` with the package's
  pull tables. Voltage switching, card busy and RX tuning
  (`sd_tuning_rx`, not in DDR mode) are the UHS-I host operations the
  core uses. R1b commands wait the command's busy timeout (3 s without
  one). Errors carry their kind to the core: a USB timeout is a time
  out, a CRC7 or start bit error an illegal sequence (which asks for a
  retune), others I/O. A request timing out with no card in use stops
  card detect from saying present until the chip loses the card
  (`suppress_cd`). Where Linux gives up the end status of a DMA read
  (`sd_rw_multi`'s result is ignored) we check it: a failed transfer is
  an error, not silent data.
- **Card detect**: polled, as Linux (MMC_CAP_NEEDS_POLL): the reader's
  `SdCards` thread reads CARD_EXIST and OCPSTAT once a second; a card
  put in comes up and arrives, one taken out has its disk go (its
  record kept until the driver's removal). The kernel option
  `rtsx_usb.polling_pipe=0` reads the status word by endpoint 0
  (vendor request 2, `rtsx_usb_get_card_status`'s other path) instead
  of a command batch.
- **Light**: `mmcN::` with trigger `mmcN`, lit while a request runs
  (the core sets the host's trigger around each request, as
  `mmc_request`'s `led_trigger_event`); CARD_GPIO by endpoint 0, not
  while the card is off.
- **Memory Stick** (`Drivers.RtsxUsb.MsHost`, `.MsSlot`): the host side
  of rtsx_usb_ms (power, serial/4-bit interface and clock, short TPCs
  through the ping-pong buffer, long ones by DMA, the INT register,
  CARD_INT_PEND polling; long data in 4-bit mode reports INT 0 where
  Linux ORs an unset value). The slot is checked in the same round as
  the SD card: a change powers it and runs the Memory Stick core.
- **Memory Stick core** (`kernel/drivers/mmc/Drivers.Memstick.*`,
  Linux's drivers/memstick): `.Host` (`memstick_host`: the host
  operations, capabilities, error codes), `.Protocol` (pure: TPCs,
  registers, the identity match, the parameter register, the attribute
  table, system and device information), `.Core` (memstick.c: requests
  with two tries, INT after SET_CMD, the register window, power, the
  identity read and `memstick_check`: same card, new card or none),
  `.ProBlock` (mspro_block.c: wait for CED, the 4-bit switch with a
  serial fallback, auto GET_INT, the write protect bit, the attribute
  table read page by page, capacity as user blocks x block size x
  unit size / 512, transfers of SET_CMD, INT, BREQ and long data per
  page) and `.Disk` (driver `mspblk`: a Memory Stick PRO or PRO Duo is
  a disk of 512-byte sectors, at most 256 pages a request, read only
  where the stick says). Deliberate differences: a CMDNAK or ERR stops
  the command and fails the request (Linux reports success); CED and
  BREQ waits are bounded (10 s).
- **Legacy Memory Stick** (ms_block.c, for type FFh category FFh class
  FFh/01h/02h/03h and the Duo 00h/00h/00h): `.LegacyFormat` (pure: the
  register layout, MS_CMD values, INT, status 1, overwrite and
  management flags, the boot page, zones of 512 blocks with 494 logical
  in the first and 496 after, the CHS table), `.LegacyState`
  (`msb_data`: used and erased bitmaps, free counts per zone, the map,
  the one-block cache), `.LegacyCommands` (the state machines as
  straight TPC sequences: the register window set only when it
  changes and dropped on any error, the INT poll with GET_INT or the
  host's INT in 4-bit mode and a 500 ms limit that reads as CMDNAK,
  page read with ECC (corrected = success, uncorrectable = EBADMSG and
  the page's PGST0 cleared), block write with BREQ per page and a
  verify when the block was not erased by us (or `VerifyWrites`),
  erase with two tries and a full reset between, else BKST cleared,
  reset and the 4-bit switch) and `.LegacyBlock` (`msb_init_card`: the
  first two of blocks 0-11 with the boot id and no system flag, the
  disabled-block table from the first boot block or the second, the
  scan of every block's extra data: BKST clear or management not normal
  = used, ATFLG clear or lba of another zone = erased, collisions won by
  the block whose UDST is clear, else the later; reads and writes
  through the cache: pages go to the cached block, another block or
  the due time (1000 ms after the cache began) writes it whole to a
  free block picked at random in the zone, the old block flagged UDST
  first and erased after; a whole-block request is written straight;
  no free block or three failed blocks = read-only). The ROM class and
  boot `device_type & 3` are read only; a stick of under 512 blocks
  (no whole zone) is not taken (Linux's table allocation of -2 entries
  fails). The disk's size is pages per block x logical blocks x page
  size. A check that keeps the stick runs `msb_start` (the register
  window dropped, the cache written back). Differences: the flush
  timer is a due time checked before each request and by the slot's
  watcher (Linux's timer queues the work); it fires once per cached
  block, as Linux's, so a flush that fails is not retried until the
  next block, start or flush request; a flush request writes the cache
  back (Linux declares no cache); the driver's stop writes the cache
  back while the stick is in (Linux's `msb_stop` only stops the timer,
  losing up to a second of writes on a rebind or shutdown); a write
  retried after an erase keeps its block marked used (Linux's erase
  leaves the new block free while it is mapped, so the next update can
  take it and overwrite live data, and its later erase hits the "already
  unused" check and makes the stick read-only); an update with no old
  block erases nothing (Linux erases MS_BLOCK_INVALID); the scan drops
  a logical address past the table like one of another zone (Linux
  indexes past it when the block count is not a multiple of 512); the
  debug-only bitmap validation is left out. `make memstick-legacy-test`
  (181 checks) runs the driver over a simulated stick: canned boot page and
  register bytes, every scan case, ECC reads, writes and the cache,
  write and erase failures, read-only sticks, the INT timeout, and a
  power cut at each of the 34 flash operations of an update and of a
  cache flush, after which every block reads old or new, whole, with
  the free counts matching the bitmap; the one-shot flush timer, the
  start's write-back and a stick of under one zone.
- **Power**: after waking the chip is reset (`rtsx_usb_reset_resume`)
  and the card brought up again; the same card (CID) keeps its disk;
  the Memory Stick slot is checked again (a stick's disk stays if
  `memstick_check` finds the same one). USB runtime autosuspend is not
  used: the USB stack has no runtime power management yet.
- **Stop and rebind**: the thread ends, the card is powered off, the
  disk fails from then on; the removal gives back the light, card host,
  disks and record. Unplugged, the removal handler does the same and
  hands the records to the kernel.

Its lines (the Acer):

    [rtsx_usb] Port 1-8: Realtek RTS5129 card reader (0BDA:0129), IC version N, QFN24, bulk 01/82, SD host mmc0, Memory Stick host
    [rtsx_usb] Port 1-8: disk7: SDHC card "SD16G", 15193 MiB, on mmc0, 4-bit high speed at 50 MHz

with a UHS-I card the second line says e.g. `4-bit UHS-I SDR50 at
100 MHz, 1.8 V`, a Memory Stick PRO gives
`disk8: Memory Stick PRO "...", N MiB, 4-bit parallel at 40 MHz`,
and a legacy stick `disk8: Memory Stick (legacy), 15 MiB, 4-bit
parallel at 40 MHz` (ms_block's notices come as `[ms_block] text
(number, number)`).

QEMU has no rtsx_usb device; `make rtsx-usb-test` checks the pure parts
(command encoding, endpoint 0 values, card status, SSC clock settings,
pull tables, SD responses, tuning phases) against rtsx_usb's values,
and the core's CMD6 argument and status, bus speed and current limit
choice, SCR decoding, and the Memory Stick register window, identity,
parameter register, attribute table and system information.

### Platform devices

Devices that are not found by enumerating a bus - on a Raspberry Pi 4
the SD controllers, the Ethernet controller, the VideoCore mailbox and
the xHCI controller its firmware set up behind the PCIe bridge - are
described only by the ACPI namespace.

- **The walk** (`Firmware.AcpiDeviceWalk`, plain Pascal over the
  interpreter) goes down from the root through scopes and devices,
  skipping a device (and everything below it) whose `_STA` says it is
  neither present nor working, and describes each device with a `_HID`:
  `_CID` (an id or a package), `_UID`, `_STA`, `_CRS`, `_CCA` and `_DMA`
  (each from the device or the nearest device above that has one, as
  ACPI has children inherit them), `_DSD` and `_SEG`. Objects are
  looked for among the device's own children only.
- **Resources** (`Firmware.AcpiResourceList`): memory from the 24-bit,
  32-bit and fixed 32-bit memory descriptors and the word, double word,
  quad word and extended address space descriptors (with their
  translation offset: the processor's address and the bus address);
  I/O ports; every interrupt of the IRQ and extended interrupt
  descriptors with trigger mode and polarity.
- **Properties** (`Firmware.AcpiProperties`): the device properties
  UUID's name/value pairs of `_DSD`, read as an integer, text, or bytes
  (a buffer, or a package of integers: `local-mac-address`).
- **The list** (`Io.PlatformDevices`, filled by `Io.AcpiDevices` while
  the namespace loads) keeps each device with its DMA attributes (below)
  and its `_DSD`. An ACPI device is a device node bound by the device
  manager ([device-nodes.md](device-nodes.md), "ACPI": a
  `TPlatformDriver` registers as a description, `Io.AcpiPlatformDrivers`);
  a device tree's are still bound by id: `BindPlatformDriver` offers a
  `TPlatformDriver` every free, present and working device whose
  compatible string is one of its ids, from the driver's own start
  routine, so start order and device names stay as `Io.Startup` has
  them. Helpers map a memory
  range, connect an interrupt (a GSI is a GIC INTID on AArch64) and give
  a PCI device the DMA attributes of its segment's root bridge. The
  kernel debug shell's `devices` lists them all.

After a native boot the device tree's nodes are the platform devices
instead (`Io.DeviceTreeDevices`, see "Native boot (device tree)"), with
the same driver-facing shape: ids (the compatible strings), memory
ranges, interrupts as GSIs, DMA attributes; `Io.PlatformProperties`
reads a property from either `_DSD` or the node. Those are device nodes
too, bound by the device manager ([device-nodes.md](device-nodes.md),
"The device tree"); `BindPlatformDriver` passes over a device with a
node, so it binds only the ACPI namespace's.

The drivers that bind: `xhci` (`PNP0D10`, `PNP0D15`), `sdhci`
(`BRCME88C`, `BCM2847`), `videocore-mailbox` (`BCM2849`) and `genet`
(`BCM6E4E`). `make acpi-device-test` (run by `make test`) walks, on the
host, a DSDT that `tools/AcpiDeviceTest/make-table.py` assembles in the
Raspberry Pi 4 firmware's layout and checks what it finds.

### Serial ports

Every UART but the console's is a device programs open:
`/dev/serial1`, `/dev/serial2`... (`Drivers.SerialPorts`, in
`kernel/drivers/serial`). Its control requests (`ControlSerial*`) and
their values are in `shared/Abi.SerialPorts.inc`; the line settings
travel packed in a QWord (`shared/SerialLineSettings`).

- **Finding them** (`Drivers.SerialPortDiscovery`). Platform devices:
  the ACPI namespace's 16550s (`PNP0500`, `PNP0501`: a PC's COM ports,
  I/O ports and IRQ from `_CRS`) and PL011s (`ARMH0011`; `ARMHB000`, the
  SBSA generic UART, a subset without speed, format or modem lines),
  and a device tree's `arm,pl011`, `arm,pl011-axi` (the Pi 5's RP1
  UARTs), `arm,sbsa-uart`, `ns16550a`, `ns16550`, `ns8250` and
  `snps,dw-apb-uart` nodes (`reg-shift`, `reg-io-width`, and the clock
  from `clock-frequency` or the fixed clock `clocks` names). Where I/O
  ports are real (x86-64), the standard COM ports (3F8h, 2F8h, 3E8h,
  2E8h on IRQ 4, 3, 4, 3) nothing described, if their scratch register
  holds a value. A COM port at its standard address is `serialN` with
  N its COM number less one (COM2 is `serial1`); the others take the
  lowest numbers left.
- **The console's UART stays the kernel's.** The port `Hal.SerialPort`
  writes the log to (COM1, or the SPCR's or stdout-path's UART:
  `SerialConsoleLocation`) is left out: its input is `/dev/serial0`
  (`Drivers.SerialDevice`), exclusive and held open by the console, so
  a program opening it is told `ErrorBusy`, and nothing else ever
  programs it. Sharing it would let a program change the speed under
  the log or take bytes typed at the console; a kernel option to hand
  it over is not there yet.
- **The UARTs** (`Drivers.SerialHardware` picks `Drivers.Uart16550` or
  `Drivers.UartPl011`). 16550s at I/O ports or memory mapped with any
  register spacing and width: 16-byte FIFOs on a 16550A (one byte on an
  8250/16450), receive interrupt at 8 bytes, OUT2 set only when the
  interrupt is connected (on a PC it gates the ISA line), the
  DesignWare UART's busy detect cleared through its status register.
  PL011s: FIFOs at half, speed and format changed with the UART off,
  the transmitter primed by the driver (its interrupt comes only on
  draining past the level), CTS flow control in the UART (CTSEn).
  Divisors and line control values (`Drivers.UartFormats`): a speed is
  made only within 3 %; a 16550's clock is 1.8432 MHz on a PC, else what
  the description says; with no clock known the speed stays as the
  firmware set it (`SerialCapabilitySetSpeed` clear).
- **Receiving and sending** (`Drivers.SerialPortState`). The interrupt
  handler moves every received byte into an 8 KiB ring (0.7 s at
  115200 baud before a reader that does not keep up loses anything,
  counted as `SerialErrorBufferFull`), records overrun, parity, framing
  and break, reads the modem inputs and refills the transmitter from a
  4 KiB ring, looping until the UART asks for nothing more (an edge
  triggered ISA line must go quiet to fire again; after 32 rounds the
  UART's interrupts are turned off and on, so it raises the line
  afresh). The transmitter gets one FIFO's worth at a time, after the
  receiver was emptied: a UART that sends at once (QEMU's, or any
  virtual one) receives in loopback every byte as it is written, and
  writing more while it still said it had room overran its receive
  FIFO. RTS/CTS: the
  transmitter runs only while CTS is on (the 16550 has no flow control
  of its own: the driver checks CTS before each refill and a modem
  status interrupt restarts it), and RTS goes off when the receive ring
  has 1 KiB left and on once a reader brought it down to a quarter.
  The events a waiting program sees (readable: the device's
  `ReadyEvent`; room to write: `WritableEvent`; everything sent) are
  set under the event lock from the rings' state read under the port's
  lock, from a deferred call the handler queues and after every read
  and write.
- **Interrupts.** Connected unless they would collide: the console
  UART's line, or an edge triggered (ISA) line another port took
  (two 16550s cannot share an ISA line, so COM3 and COM4 next to COM1
  and COM2 are polled), or no interrupt routing. A polled port is
  serviced every millisecond while open (a 16-byte FIFO lasts 1.4 ms at
  115200 baud, so fast lines may lose bytes there); so is a port in
  loopback, where a PC's 16550 cannot raise its line.
- **Requests** (`Drivers.SerialPortRequests`, `Drivers.SerialPortControl`)
  run in the caller's thread and wait alertably (a program blocked on
  a port can be ended or stopped). One open for data at a time (with
  `OpenRead` or `OpenWrite`, `ErrorBusy` otherwise); opening takes the
  UART: reset, the port's settings (kept from one open to the next;
  115200 8N1 at first), DTR and RTS on, interrupts on. An open with
  neither flag only asks (what the port is, where, its settings and
  lines); `serial list` uses it. A read takes what waits, at least one
  byte, waiting for the first at most the read timeout
  (`ErrorTimedOut`); a write queues everything, waiting for room at most
  the write timeout (then what was queued, or `ErrorTimedOut`); both
  timeouts belong to the open and start infinite;
  `ControlSetNonBlocking` makes both fail with `ErrorWouldBlock`
  instead. Settings, modem lines (DTR and RTS set, CTS, DSR, RI and DCD
  read), break, purge, drain, the buffered counts, the errors since
  last asked and the UART's own loopback (for tests without wiring) are
  control requests. Closing lets what was written go out (as long as
  the ring takes at the port's speed, at most 2 s), then quiets the UART
  (interrupts, DTR, RTS, break and loopback off, rings emptied). After
  suspend to RAM each port is set up again as it was.

Programs use `Sys.SerialPorts` (libsystem): `ListSerialPorts`, and a
`TSerialPort` object to open a port by name, configure it (a record, or
text like `9600 8N1 rtscts`: `Sys.SerialSettingsText`), read and write
with timeouts or without waiting, wait on its handle with others,
drive and read the modem lines, send a break, purge and drain. The
`serial` command (`userland/commands/serial`) lists the ports (`serial`
or `serial list`), shows one (`serial show serial1`), changes settings
(`serial set serial1 9600 7E1`), sends text (`serial send`), is a
terminal (`serial terminal serial1`, Ctrl-] ends) and echoes
(`serial echo [-c COUNT]`) or sends a break (`serial break`).

Its start-up lines (the tests look for the second):

    [serial] serial0: the console's UART at I/O 3F8h, kept by the kernel (its log and the console's input)
    [serial] serial1: 16550 at I/O 2F8h, IRQ 3 (GSI 3), 1843200 Hz clock, interrupts

`make serial-port-test` checks the rings, the settings' QWord, both
UARTs' divisors and line control values and the settings as text on the
host. `serialtest` (run by coretest) checks the console's port is busy,
the one-opener rule and asking opens, settings, timeouts and waiting,
then through the UART's loopback a few thousand bytes, DTR/RTS coming
back as DSR/CTS, flow control, purge, drain and break, and through an
external loopback the same bytes as a cable carries them: `make test`
gives QEMU a second serial port (COM2) on a pipe whose two ends are one
FIFO, so it loops back, and the kernel option `serialloop=serial1`
makes that part required. By hand: `SERIAL2=pipe:NAME scripts/run-qemu.sh
...` (NAME.in and NAME.out one FIFO), or
`SERIAL2=tcp:127.0.0.1:5555,server=on,wait=off` and a program on the
host at the other end (`serial echo serial1` in the guest answers it).
QEMU's virt machine has a second PL011 when `-serial` is given twice
(`SERIAL2` of `scripts/run-qemu-arm64.sh`). Not done yet: XON/XOFF flow
control, the Pi 5's RP1 UARTs' pins (their GPIO functions are not
selected, so they work only if the firmware did it) and the mini UART
(`brcm,bcm2835-aux-uart`).

### DMA and cache coherency

x86 devices snoop the processors' caches; the Raspberry Pi 4's do not
(`_CCA` = 0), and some of them reach only part of memory, at addresses
of their own. `Io.Dma` gives drivers what they need for that:

- **DMA attributes** (`TDmaAttributes`): coherent or not (from `_CCA`;
  without one the architecture's default, `Hal.DmaCoherency`: coherent
  on x86-64, not on AArch64 as ACPI wants), the windows of `_DMA` (a
  range of physical memory seen at a bus address of its own: the Pi's
  VideoCore side sees the low 1 GiB at C0000000h) and the device's own
  address limit (32-bit DMA engines).
- **Shared buffers** (descriptor rings, contexts, anything both sides
  read and write while the device runs) are zeroed, cleaned out of the
  caches and, for a device that does not snoop, mapped uncached (normal
  non-cacheable memory) in the dynamic region, so neither side ever sees
  stale data.
- **Streaming buffers** (data) stay cached; the driver brackets each
  transfer: `PrepareDmaToDevice` (clean) before the device reads,
  `PrepareDmaFromDevice` (clean and invalidate) before it writes,
  `FinishDmaFromDevice` (invalidate; partial lines at the edges are
  cleaned and invalidated, never thrown away) after it wrote. For a
  coherent device these do nothing.
- Allocations are physically contiguous runs from the page allocator's
  run search (`AllocatePhysicalRun`, see "Contiguous physical runs"),
  from the device's lowest DMA window (or below its address limit),
  page aligned or aligned further (`AllocateAlignedDmaBuffer`) and
  inside the device's boundary (`LimitDmaBoundary`: xHCI sets 64 KiB,
  which none of its structures may cross), and are given to it at their
  bus address (`TranslateDmaAddress`).

**Contiguous physical runs** (`Memory.PhysicalPages`,
`Memory.FrameRuns`). Next to the page frame database's free list -
linked both ways, so any free frame can be taken off it in constant
time - a bitmap with one bit per frame says which frames are free.
`AllocatePhysicalRun` takes a `TPhysicalRunConstraints` (pages, an
alignment and a boundary, both powers of two, and an address range) and
scans the bitmap a 64-frame word at a time: words with no free frame
are skipped whole, a used frame inside a candidate moves the candidate
past it to the next aligned frame, and a candidate that would cross a
boundary moves to the boundary; the lowest run that fits is taken frame
by frame off the free list. When none fits, the freed pages the heap
checks hold back are let go and the search is tried once more.
`FreePhysicalRun` gives a run back; `LongestFreePhysicalRun` measures
fragmentation. Single pages below an address (32-bit devices) and the
old `AllocateZeroedContiguousPhysicalPages` use the same search.
`tools/FrameRunTest` (`make frame-run-test`) compares the search with
a frame-by-frame one on thousands of random bitmaps and requests; the
kernel self tests ("contiguous physical runs", "DMA buffers with
alignment, boundary and windows") allocate runs with 64 KiB and 2 MiB
alignments, a boundary, a 4 GiB limit and a window at boot.
- The kernel option `noncoherentdma` treats every device as not
  coherent, which exercises the uncached mappings and the cache
  maintenance under QEMU, whose devices all snoop
  (`TEST_KERNEL_OPTIONS=noncoherentdma scripts/test-qemu.sh ...` runs
  the amd64 test that way).

Converted so far: xHCI (all its memory is shared, uncached for a
controller that does not snoop; isochronous packets from the audio
buffers are cleaned and translated before they are queued), SDHCI, the
VideoCore mailbox, GENET, the Cadence GEM and the BCM2712 DMA (its
control blocks shared, the HDMI audio slots streaming, cleaned after each
is written), and every PCI driver: each gets its attributes once at
probe with `GetPciDmaAttributes`, so a PCIe card behind a bridge with
inbound windows is given bus addresses. On the Raspberry Pi 5 that bridge
is the BCM2712's PCIe root complex (`Drivers.BrcmPcie`): a device tree
bus node's own `dma-ranges` (its inbound windows) and coherency are kept
as what the devices below it see (`ChildDma` of the platform device),
and `GetPciDmaAttributes` takes them for `brcm,bcm2712-pcie` (and
`bcm2711`) hosts as for ECAM and ACPI ones. Untested on the board.

- **AHCI**: command list, received FIS, command tables and bounce buffer
  are shared buffers; request pages are translated to bus addresses
  (else bounced) with the cache maintenance a non-coherent controller
  needs; 32-bit controllers (CAP.S64A clear) stay below 4 GiB.
- **NVMe**: queues, bounce pages, PRP list and identify data are shared
  buffers.

- **Network cards** (`Drivers.NetworkBuffers`, shared by e1000/e1000e,
  RTL8139, RTL8168 and RTL8125 and by virtio-net): descriptor rings
  and the Realtek tally counters are shared buffers, the 2 KiB frame
  buffers streaming (`PrepareReceiveBuffer` before a buffer is handed
  to the card, `FinishReceiveBuffer` before a frame is read,
  `PrepareTransmitBuffer` after one is copied in). 32-bit DMA
  (`LimitNetworkCardDma`) for the RTL8139, the conventional PCI e1000
  parts (as Linux) and the RTL8168B (XID 300h/380h under mask 7C8h);
  the PCI Express e1000e parts, later RTL8168s and the RTL8125/8126 take
  64-bit addresses (they must, on the Pi 5, whose PCIe sees RAM at
  10_0000_0000h).
- **Virtio** (`Drivers.VirtioPci`): the three parts of every queue are
  shared buffers; `VIRTIO_F_ACCESS_PLATFORM` is accepted when offered.
  virtio-blk's header page is shared and its bounce pages streaming;
  virtio-gpu's command slots and cursor page are shared, its
  framebuffers and cursor images streaming, cleaned (by the kernel's
  address, which reaches every mapping of the same memory) for the rows
  of each flush before the transfer to the host.
- **Sound**: HD Audio's buffer descriptor lists and AC'97's descriptor
  list are shared buffers, and `RegisterAudioOutput` /
  `RegisterAudioInput` take the device's attributes: the ring's periods
  are then shared buffers (uncached for a device that does not snoop,
  so the mixer and the capture thread need no maintenance) with their
  bus addresses in `PeriodsDeviceAddress`. Without attributes (USB
  audio, which cleans and translates each packet in
  `Drivers.XhciIsochronous`, and HDMI audio, which copies the ring) the
  periods are ordinary cached pages as before. HD Audio keeps to 4 GiB
  without GCAP's 64-bit bit, AC'97 always.

What a virtio device writes into a used ring is checked
(`Drivers.VirtioUsedRing`, host test `make virtio-used-ring-test`): an
id that is not a descriptor of the queue is skipped, never indexed;
virtio-net clamps the reported length to its buffer (and drops one
shorter than its header); virtio-gpu counts a batch done only when each
of its own heads came back once; queue sizes are rounded down to a
power of two. A polled virtio-blk request that times out resets the
device before the bounce pages are used again.

### xHCI on real controllers

What QEMU's xHCI does not need but real ones (AMD's in the Framework
Laptop 16: 1022:15B9, 15BA, 15C0, 15C1; Intel's) do, written from the
xHCI 1.2 specification, with Linux's xhci (read for behaviour only, not
translated) and the BSDs' as a check:

- **Taking it over from the firmware** (USB legacy support capability):
  the OS owned semaphore is set and the firmware has a second to clear
  its own; one that does not is overruled (its semaphore cleared, said
  in the log). Then USBLEGCTLSTS's SMI enables are cleared and pending
  SMI events acknowledged, so the firmware's SMM code no longer acts on
  USB events. Before halting, the controller must be ready (CNR clear,
  up to 2 s); after HCRST it is left alone for a millisecond, then
  given 2 s to finish.
- **Root hubs** (`Drivers.XhciProtocols`, pure): each supported
  protocol capability names the ports of one root hub (USB 2, USB 3.x,
  in ranges) and its protocol speed IDs, mapped to speeds by bit rate
  (default IDs when none are listed: 5 and up are SuperSpeedPlus). The
  controller's start-up line lists them (`USB 2.0 ports 9-16, USB 3.0
  ports 1-8`).
- **Root ports** (`Drivers.XhciRootPorts`; the PORTSC bits and the
  watcher's decisions in `Drivers.XhciPortStatus`, pure): a controller
  with port power control (HCCPARAMS1 PPC) has every port off after its
  reset - nothing connects until PORTSC's PP is set, so it is, then 20
  ms until power is good (`power switched on for N ports` in the log).
  At start the ports get at least 100 ms, then until no USB 3 link is
  polling, no port resetting and no connection changed for 100 ms (up
  to 2 s). A connection seen later is debounced as Linux does: stable
  for 100 ms, looked at every 25 ms, within 2 s. **Every device is
  reset before it is set up**, also on a USB 3 port that enabled itself
  after training (Linux does the same): the stick the firmware booted
  from may still hold the address and configuration the firmware gave
  it and refuse a new address until reset. A USB 2 port gets PR; a USB
  3 port a hot reset (PR), or a warm reset (WPR) when its link is in
  SS.Inactive or compliance mode or a hot reset did not bring it up;
  up to five tries (Linux's PORT_RESET_TRIES), each waited for up to
  800 ms (warm: 1 s), then 50 ms of reset recovery (TRSTRCY is 10 ms;
  Linux gives 50). The changes a reset causes (PRC, WRC, PLC, CSC, PEC)
  are cleared with it. Every PORTSC write starts from the status with
  the bits that act when written taken out (change bits, enable,
  resets, link strobe) and the power bit kept.
- **Setting a device up** (`Drivers.Xhci`, the rules pure in
  `Drivers.XhciContexts`), as Linux's hub_port_connect and
  hub_port_init: up to four attempts, each with a fresh slot (Enable
  Slot; a failed attempt gives it back with Disable Slot), the port
  reset again between them (a USB 3 root port's warm from the third).
  The first two attempts of a USB 2 device read the device descriptor
  first, as Windows does (Address Device with BSR set, so the device
  stays at address 0; GET_DESCRIPTOR of 64 bytes; the port reset again;
  Address Device again, which sends SET_ADDRESS); the last two, and
  every attempt of a USB 3 device (Linux: the extra state change
  confuses USB 3 devices), set the address first and read 8 bytes.
  After SET_ADDRESS the device gets 10 ms. The default control
  endpoint starts at 512 bytes a packet on USB 3, 64 on high and full
  speed, 8 on low speed, and is corrected by Evaluate Context to the
  descriptor's bMaxPacketSize0 (8/16/32/64 on full and high speed, 8 on
  low speed, 2^n on USB 3; anything else fails the attempt). Each
  failed attempt is logged with the step that failed and the last
  command and transfer completion codes (`Port 1-7: setting up the
  device failed (attempt 1 of 4): Address Device (SET_ADDRESS) refused
  (command completion 4, transfer completion 0)`), the device that came
  up with its control packet size.
- **Endpoint contexts** (`Drivers.XhciContexts`, as Linux's
  xhci_endpoint_init): the raw wMaxPacketSize and the SuperSpeed
  endpoint companion are found in the configuration descriptor (the
  endpoint of that address and packet size, so alternate settings are
  told apart). Max Burst is the companion's bMaxBurst on USB 3 and a
  high speed periodic endpoint's extra transactions (wMaxPacketSize
  bits 11-12); Mult is a SuperSpeed isochronous companion's (0 when
  the controller has LEC); Max ESIT Payload the companion's
  wBytesPerInterval on USB 3, packet size times transactions below; the
  interval an exponent of microframes: bInterval - 1 on high speed and
  USB 3, full speed isochronous bInterval - 1 + 3, full and low speed
  interrupt the milliseconds rounded down to a power of two (3-10).
  High speed bulk endpoints get 512-byte packets and full speed ones a
  power of two from 8 to 64, whatever the device says. CErr 3 (0 for
  isochronous). The slot context (route string, speed, root port, the
  TT's hub slot and port, MTT, a hub's ports and think time) is filled
  there too.
- **Isochronous streams** (`Drivers.XhciIsochronous`,
  `Drivers.XhciIsochronousTracking`): OUT for USB audio, IN for
  cameras, IN and OUT together for Bluetooth SCO (two streams a
  device, `MaximumIsochronousStreams`), with burst fields, interrupts blocked on all but every Nth
  packet, missed packets accounted, and endpoints dropped on close so
  another alternate setting can be opened; see "Isochronous IN on
  xHCI" in [cameras.md](cameras.md).
- **Transfers**: a TD spans the device's DMA pages, a TRB a page, each
  with its TD Size (packets left after it, at most 31; KiB before
  interface 1.0) - also a control transfer's data stage, so a
  configuration descriptor longer than a page is read. A short IN data
  stage is a success, and the bytes not sent read as zero. Stall,
  babble, transaction and split transaction errors halt an endpoint
  (Reset Endpoint, Set TR Dequeue Pointer past the TD). A bulk transfer
  ending with a transaction error is first tried again up to three
  times with Reset Endpoint keeping its state (TSP), as Linux's soft
  retry - not for a device behind a TT. An interrupt IN pipe goes on
  after a missed service interval; one whose read halted is recovered
  by the port watcher (Reset Endpoint, Set TR Dequeue Pointer, a stall
  also cleared on the device with CLEAR_FEATURE(ENDPOINT_HALT)), a
  little later each time, and given up after eight recoveries without a
  report between (it used to stop at the first error: a keyboard behind
  a TT that saw one split transaction error was dead).
- **Events**: the interrupt handler acknowledges the interrupt itself
  (USBSTS EINT, IMAN IP), so a level-triggered line cannot interrupt
  again before the deferred call runs; the deferred call takes at most a
  ring's worth of events per run and always writes ERDP with Event
  Handler Busy cleared (while it is set the interrupter raises no
  interrupt). Interrupt moderation is 40 us (IMOD 160), as Linux.
- **Plugging in and out** (`DecideRootPortAction`, host-tested): no
  connection takes the device away; a connection change while a device
  is there (unplugged and plugged in again while the watcher was busy
  with something else, or a bounce) takes the old device away and sets
  up the new one, as does a device whose port was disabled by an error
  or whose USB 3 link fell into SS.Inactive; a port whose device could
  not be set up is tried again once its connection changes. A
  controller that reads as all ones (gone from the bus), or reports a
  host system or controller error, is marked dead: every command fails
  at once, waits on its registers end at once, and its devices are
  taken away so their drivers stop waiting.
- **Low power**: nothing is enabled. USB 2 LPM (PORTPMSC HLE) and USB 3
  U1/U2 timeouts stay 0 as the reset leaves them, so the ports refuse
  U1 and U2 and no device is asked to enter them (Linux enables them
  only with the device's BOS and exit latencies checked).
- **Contexts and memory**: 64-byte contexts (HCCPARAMS1 CSZ) are used
  where the controller has them; scratchpad pages as many as it asks
  for (up to 1023, the array over more than one page if needed; a
  controller whose page size is not 4 KiB is refused); 64 slots; up to 8
  controllers; MSI-X, else MSI, else polling.
- **What a photograph shows**: when no system volume came within
  `rootwait=` (the first program then waits on, with no end),
  `WriteUsbPortSummary` lists every controller (ports without power),
  each port with something on it (connected, enabled, power,
  over-current, USB 2 or 3, speed ID, link state, the device and its
  drivers) and the devices behind hubs.

Not needed on AMD: Intel's port routing between EHCI and xHCI
(XUSB2PR/USB3_PSSEN; the chipsets that had both). None of Linux's AMD
quirks in xhci-pci.c names the Framework Laptop 16's controllers
(1022:15B9, 15BA, 15C0, 15C1): the interval limit, PLL fix, 0x96 host,
suspend delay and broken D3cold ones are for older chips. Not done:
more than one event ring segment, streams, Reset Device, clearing a
hub's TT buffer after a halted control or bulk endpoint of a device
behind it (CLEAR_TT_BUFFER), power-cycling a port halfway through the
setup attempts (Linux does when the port has a power switch).

**USB4 (TODO).** The Framework Laptop 16's USB-C ports on bus C7 belong
to the xHCIs 1022:15C0/15C1 and the USB4 host routers 1022:1668/1669. A
USB 3 device plugged into such a port runs in plain USB 3.2 mode: the
port's mux (set by the PD controller and the embedded controller) puts
its SuperSpeed lanes on the xHCI's USB 3 port, and USB 2 is wired to the
xHCI directly, so no USB4 driver is needed for a stick or a USB-A
expansion card. What would need one: anything behind a USB4 or
Thunderbolt dock or hub (USB 3, PCIe and DisplayPort tunnels), which
needs a connection manager - the host router's configuration space
reached over its host interface rings, router and adapter discovery,
lane bonding, path setup for each tunnel. AMD's routers expect the
operating system's (software) connection manager. Not implemented.

### USB hubs

Devices behind hubs are set up by the hub class driver
(`Drivers.UsbHubs`, registered before the other class drivers), with the
xHCI driver doing the controller's part. USB 2 hubs (full or high speed)
and USB 3 hubs are taken, five in a chain at most (USB's limit: a hub at
depth 5 gets "hub too deep" and its ports are not used).

- **Where a device is** (`Drivers.UsbTopology`, pure): its root port, the
  hub it is on and that hub's port, its depth and its route string (four
  bits per hub port, the first hub's lowest; a hub port above 15 cannot
  be named and is not used). A low or full speed device behind a high
  speed hub is reached through that hub's transaction translator: its
  slot context names the hub's slot and port and whether the hub has a
  TT per port; behind a full speed hub the TT is the one that hub is
  reached through; on root ports there is none. Log lines name devices
  `Port C-R.p.p` (controller, root port, hub ports).
- **Taking a hub**: its hub descriptor (`Drivers.UsbHubDescriptors`,
  pure: type 29h, or 2Ah from a SuperSpeed hub; port count, power
  switching, TT think time, power-on time, non-removable ports); a high
  speed hub with a TT per port (device protocol 2) is switched to them
  (alternate setting 1); the controller is told it is a hub
  (`UsbConfigureHub`: the slot context's Hub flag, number of ports, TT
  think time, MTT, by Configure Endpoint on xHCI 0.96 and later, whose
  Evaluate Context does not take them, Evaluate Context on 0.95, each
  tried after the other fails, as Linux); a USB 3 hub gets
  SET_HUB_DEPTH. Its status change endpoint is read over and over; every
  port's power is switched on and, after the hub's power-on time (at
  least 100 ms), every port is looked at.
- **Ports** are looked at in the `UsbPorts` thread, which a status
  change report wakes: from each root port down the tree, a hub's
  changed ports are read (GET_PORT_STATUS) and their change bits
  cleared. A device whose port lost its connection, saw a new one, or
  was disabled by the hub is taken away; a port with a connection and no
  device has it set up once the connection is steady (debounced as USB
  2.0 7.1.7.3 and Linux: unchanged for 100 ms, looked at every 25 ms, at
  most 1.5 s): the port is reset (a warm reset for a USB 3 link that is inactive or in compliance
  mode, or that a hot reset did not bring up), the device's speed read
  from the port status and checked against the hub's, and the device
  enumerated as on a root port (`UsbEnumerateHubDevice`). A device that
  fails is reset and tried again, three times in all, then left alone
  until it is unplugged. At startup the
  same pass runs right after the root ports, so a disk behind a hub is
  there before the file systems are mounted.
- **Taking a hub away** takes the devices behind it away first
  (`TakeUsbHubDevicesAway`, from `UsbTakeDeviceAway`); each device is
  taken away once.
- **Suspend to RAM**: devices are set up again by depth, hubs first; a
  hub's resume handler tells the controller again it is a hub, sets its
  depth and switches its ports' power on; a device behind it waits for
  its port to connect, the port is reset, and the device gets its new
  hub slot in its translator.

`make usb-descriptor-test` checks the pure units (route strings to depth
5, translators, speeds behind hubs, hub descriptors from guarded
buffers at every length, port status words, supported protocol
capabilities). `make usb-hub-qemu-test` (`scripts/test-usb-hubs.py`,
also in `make test`) runs QEMU's xHCI with its full speed hubs: a
keyboard and a tablet behind two hubs, a chain of five hubs with a mouse
at depth 5, the system stick plugged in behind a hub while the first
program waits for it (`rootwait=`), a disk and a hub with a disk
plugged in and the hub unplugged again, and suspend to RAM. QEMU has no
high speed or USB 3 hubs, so TTs and SET_HUB_DEPTH are tried only on
real hardware.

Not done: a hub's own over-current and local power changes are only
cleared and logged; ports are not suspended and USB 3 link power states
are not used; a SuperSpeedPlus hub's devices are taken as SuperSpeed (the
port's extended status is not read).
