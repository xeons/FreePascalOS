# Stop and start (kernel)

<!-- summary: migration phase 3 of the driver framework as far as it is built: the driver contract (StopDevice, RemoveDevice, StopRefusal, deadlines and the watchdog hook), device queues with sequential, parallel and manual modes and hold, drain and fail fencing, class holds for disks, network adapters and audio, device actions (unbind, bind, rebind, restart, cycle) with their impact, fencing with bus mastering and the IOMMU's blocking domain, the ledger check and reclaim after removal, system sleep in tree and link order with prepare, suspend, late and noirq phases, which drivers are converted (the USB group: xHCI with detached nodes, per-interface unbind, the interface drivers) and which refuse, the tests, what phase 3 found -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

The design is [driver-framework.md](driver-framework.md) ("Hot swap",
"Request queues", "System sleep phases", "Checking mode", and phase 3
of "Migration plan"); the nodes are [device-nodes.md](device-nodes.md)
and the ledger that checks a removal is
[resource-ledger.md](resource-ledger.md). This note describes what
phase 3 built so far: the contract a driver implements to be stopped
and started again while the system runs, the engine that does it
(`Io.DeviceStopping`), the queues and class holds that keep clients
waiting across it, the device actions of `/dev/devices` and the
`devices` command, system sleep in device order, and the drivers that
are converted. The phase is **partial**: the drivers listed under
"Converted" stop and start; every other driver refuses with a reason.

### The driver contract

A driver description (`TDriverDescription`, `Io.DeviceNodes`) gains:

- `StopDevice(Node, Reason): Boolean`: quiesce. No new requests reach
  the hardware, what is in flight finishes or is cancelled, interrupts
  are off and disconnected (`DisconnectPciInterrupt`,
  `DisconnectPciMessageInterrupt`, `DisconnectPciLineInterrupt`;
  message vectors are parked for the device's next driver, since there
  are only 16), DMA stopped, timers and deferred calls cancelled,
  threads ended. False if it could not.
- `RemoveDevice(Node)`: free everything the driver took for the node,
  so the resource ledger finds nothing of the node's afterwards: DMA
  buffers, device memory mappings, heap blocks, device objects it does
  not hand to a class (it drops its references).
- `StopRefusal`: why a driver without `StopDevice` cannot stop (nil:
  the generic "its driver cannot stop yet"). A node whose driver cannot
  stop refuses every action that would stop it.
- `DriverFlagRemovesChildren`: a bus driver that takes its children
  away itself on stop, as if unplugged (meant for xHCI; no converted
  driver uses it yet).
- `DriverFlagRestartsInPlace`: a driver whose start after a stop
  finds the state it left (none yet).

A node gains the states `Stopping`, `Stopped` and `Unbound` (ABI 4:
`DeviceStateStopping` 10, `DeviceStateStopped` 11,
`DeviceStateUnbound` 12), a `StartSequence` (the order drivers
started in, for sleep and stop order), `StopReason` and `StopCount`,
and `ChosenDriver` (the driver a rebind named). The device manager
assigns `StartSequence` and clears the ledger's removed mark when a
driver starts a node again (`RunDriverStart`).

**Deadlines.** `StopDevice` and `RemoveDevice` run through
`Io.DriverCalls.CallDriverWithDeadline`: on a worker thread as the
node's ledger owner, waited for at most 10 s (a quarter of that for a
driver in checking mode). A routine that misses it is abandoned (its
worker never runs another call), the node is failed with
`DeviceStatusStopTimedOut` and keeps what it holds: nothing is freed
under a driver that may still run. The watchdog hook
(`SetDriverCallWatchdog`) hears of every abandoned call; recovery
(phase 9) builds on it.

### Device queues

`Io.DeviceQueues` is the framework's request queue; its decisions are
in `Io.DeviceQueueRules` (host tested). A queue has a mode:

- **sequential:** the driver gets the next request when it completes
  the one before (virtio-blk, NVMe);
- **parallel:** up to a limit in the driver at once (a disk's command
  slots), the rest wait in order;
- **manual:** requests wait until the driver takes them.

and a state, which is how it fences a driver during a stop:

- **running:** requests reach the driver as the mode says;
- **holding:** none reach it; new ones wait (a restart or a rebind:
  they go on with the driver started again);
- **failing:** none reach it; new ones and those waiting fail with
  `ErrorNoDevice` (an unbind, a removal).

Draining (`DrainDeviceQueue`) waits for the requests already in the
driver to come back. The driver's start routine returns
`StatusPending` and later calls `CompleteDeviceRequest`, which
dispatches the next. Cancellation and power-managed queues
(driver-framework.md) are not built yet.

### Class holds

A stop must not break the clients of the node's class devices.
`Io.DeviceClassHolds` lets each class register a hold: hold or fail
the class devices of a node, settle them once the node is started
again (or not), and describe their users for the impact.

- **Disks** (`Io.BlockDeviceHolds`, `Io.BlockDevice`): each disk has a
  gate (a device queue) that every transfer, flush and discard passes
  through. A stop holds or fails the gate and drains it. The disk
  (its name, partitions, mounted volumes, open files) is parked under
  its owner node; when a driver of the same node registers a disk
  again (`CreateBlockDevice`, `GenerateDiskName`,
  `RegisterBlockDevice`), it gets the parked one back with the new
  driver's device object below it, and the partitions are not scanned
  again (`Io.DiskArrival`). Users: volumes (the system volume above
  all) and open `/dev` disks.
- **Network adapters** (`Io.NetworkAdapters`): an adapter is detached
  (frames to send are dropped and counted, the link reported down) and
  reattached when a driver of the same node registers an adapter
  again; the interface (`eth0`), its addresses and sockets stay.
  The interface and adapter records are the kernel's, not the node's.
- **Audio** (`Io.AudioOutput`, `Io.AudioInput`): an output is
  unregistered (its streams move to the default output) and the next
  output takes its place and number; an input is detached
  (`DetachAudioInput`: capture stops, its ring is freed, readers wait)
  and taken again by the next driver of the same node.
- **Input devices** (`Io.InputClassHolds`): a driver registers each
  input device of its node (`RegisterInputClassDevice`: a name, its
  `/dev` entry if it has one, and a release routine). The hold calls
  the release routine: keys held down are let go (the console sees
  their releases, `ReleaseHeldKeys` in `Drivers.KeyboardTranslation`),
  buttons are let go (`ReportButton` with nothing held). The device
  (`/dev/keyboard`) and its readers stay; they hear nothing until the
  driver starts again. An unbind fails no reader (the console keeps
  `/dev/keyboard` open for the whole boot). Users: the `/dev` entry
  open and the device's events.
- **Serial ports** (`Drivers.SerialPorts`): `/dev/serialN` and its
  opener are the kernel's and stay. Stopped, the port's interrupt is
  disconnected and its UART left alone (`IsStopped`: written bytes
  wait in the transmit ring, readers wait, line settings answer
  `ErrorBusy`); started again (the probe finds its stopped port), the
  UART is set up as its opener had it and what waited goes out.
- **Filters** (`Io.BlockDevice.RegisterBlockDeviceReturnRoutine`): a
  disk that comes back with a new storage device tells its filters
  before its gate opens; the disk statistics filter
  (`Drivers.DiskStatistics`) detaches from the old device
  (`Io.Manager.DetachDevice`) and attaches to the new one, so the
  counts go on.
- **Removable media** (`TBlockDevice.MediumIdentity`,
  `GenerateDiskNameForMedium`): a parked disk is given back only to
  the same medium. An SD card changed while its driver was stopped is
  a new disk, and the parked one fails when the start settles.

### Device actions

`/dev/devices` control code `ControlDevicesAction` (808, root only:
`ErrorNotPermitted` otherwise) takes a `TAbiDeviceAction`: the
action (unbind, bind, rebind with a driver's name, restart, cycle),
flags (`DeviceActionDryRun`, `DeviceActionForce`) and the node. It
answers the impact first (none, notice, warning, forced only,
refused), the affected nodes (target, children, consumers), the users
of their class devices, the reason when refused, and after doing it
the leaks the ledger found.

`Io.DeviceStopping.RunDeviceAction` builds the plan: the node, the
nodes below it and the consumers of each through non-weak links, as
far as they go. Each started node must be able to stop, or the action
is refused with that driver's reason. A plan that would hold or fail
the system volume is done only with force. The dependents stop first
(latest started first), then the node. A stop is:

1. the class devices held (restart, rebind) or failed (unbind), and
   drained;
2. `StopDevice` with its deadline;
3. **fenced:** bus mastering off at the PCI function, and when the
   IOMMU translates the device its group is put in the blocking
   domain (`FenceDmaDevice`) until a driver starts it again;
4. the node `Stopped` (event `DeviceEventDriverStopped`);
5. `RemoveDevice` with its deadline, the power handlers registered as
   the node dropped (`UnregisterPowerHandlersOf`), the node marked
   removed in the ledger and checked at once
   (`CheckRemovedOwner(Owner, 'its driver''s removal')`, logging
   "nothing left after its driver's removal" or what is left), and
   what is left reclaimed where the kernel can
   (`Io.LedgerReclaim`: heap blocks, firmware files, device memory
   mappings, interrupt vectors; logged as a leak).

Then a restart or rebind starts the nodes again (rebind with the named
driver at rank `DeviceRankUserChoice`) and settles the class holds; an
unbind leaves the node `Unbound` (`DeviceStatusUnboundByAdministrator`)
until `bind`. A cycle is a restart repeated, for checking mode.

The `devices` command:

```
devices unbind|bind|restart ID [--dry-run] [-y|--yes] [--force] [--json]
devices rebind ID DRIVER
devices cycle ID [N]
devices check DRIVER cycle=N
```

shows the impact first (exit 3 if refused), asks unless `--yes` when
there is a warning, then acts and prints "*action*: done, N leaks"
(`cycle: done, N cycles, N leaks`). `check DRIVER cycle=N` cycles
every started node of that driver. Device Manager's actions (M3's
graphical side) are not built yet.

### System sleep

`Io.DeviceSleep` replaces the power handler stages for suspend to RAM
and suspend to idle (`Processes.Suspend`, `Processes.SuspendToIdle`).
The started nodes are ordered each after its parent and suppliers,
earlier started first (`Io.DeviceSleepOrder`, host tested; a cycle is
broken at the earliest started). Suspend walks the order backwards,
resume forwards, in Linux's phases:

- **prepare:** each node's `PrepareSleep`; a refusal stops the sleep
  (`ErrorBusy`), those prepared get `CompleteSleep`;
- **suspend:** the frameworks above drivers first (power handlers of
  stage Services: the block I/O gate, audio), then each node: its
  `Suspend` and the power handlers registered while it started, last
  first; then handlers no node owns (stage Devices, then Buses). A
  failure resumes what was suspended;
- **late:** each node's `SuspendLate`, then the firmware's handlers
  (ACPI);
- **noirq:** each node's `SuspendNoInterrupts`, then the platform's
  handlers (PCI configuration space, MSI-X tables). It cannot fail.

The slowest routine is logged after waking (`[power] slowest: ...`).
Power handlers record their owner (`CurrentLedgerOwner`); class-wide
ones are registered as the kernel so a driver's stop does not drop
them.

### Converted

| Driver | Stop | Remove | Notes |
|---|---|---|---|
| virtio-net | device reset, MSI-X disconnected, rings quiet | rings, buffers, mappings, the card | adapter held across restart |
| virtio-blk | queue held and drained, device reset | queue, pages, mappings, device object | sequential device queue |
| e1000 / e1000e | receive and transmit off, interrupt disconnected | rings, buffers, registers mapping | |
| rtl8139 | receive and transmit off, line interrupt disconnected | ring, buffers | |
| NVMe | queue held and drained, controller shut down and disabled, recovery thread ended | queue pairs, pages, namespaces' device objects, registers mapping | sequential device queue |
| AHCI | ports quiet (no command, nothing waiting), recovery threads ended, ports stopped, MSI disconnected | port memory, device objects, registers mapping | the system volume's controller only with `--force` |
| HD Audio | output unregistered, input detached, streams halted, controller in reset | stream lists, registers mapping | |
| AC'97 | output unregistered, box reset, line interrupt disconnected | descriptor list | |
| i8042 (keyboard port, PNP0303) | port off and its interrupt bit cleared under polling, IRQ 1 disconnected (`DisconnectIsaLineInterrupt`), routine detached, held keys let go | nothing (the device and its translation state are the kernel's) | started again: the first port set up by polling, the second left as it is; `/dev/keyboard` kept |
| i8042 (mouse port, PNP0F13 and the other aux ids) | second port off (interrupt bit, clock), IRQ 12 disconnected, buttons let go | nothing | the keyboard port goes on |
| battery, ac, button (PNP0C0C, PNP0C0D, LNXPWRBN, LNXSLPBN), thermal, processor, acpi-lps0, amd-pmc | taken off the driver's list under the AML interpreter's lock; its consumer told (`TAcpiCoreHooks`) | nothing (the AML nodes are the namespace's) | see "The ACPI drivers" below |
| serial8250, pl011 (ACPI) | interrupt disconnected, UART interrupts off, polling ended | nothing (the port is the kernel's) | the console's UART refuses (per node, `NodeStopRefusal`); one whose interrupt comes through a GPIO controller too |
| sdhci (PCI), sdhci-platform (ACPI) | slot thread ended, the running request finished, card powered down, controller reset, interrupt disconnected | the disk's device object, DMA buffers, registers mapping, the slot | the parked disk comes back only to the same card (its CID) |
| xHCI (PCI), xhci-platform (ACPI PNP0D10), dwc3 (device tree, the Pi 5's RP1) | its port watcher ended (one per controller), every device taken away as an unplug does but its nodes kept (detached), controller halted and reset, interrupt disconnected (MSI-X, or the platform's: RP1's `DisconnectRp1Interrupt`), slots of devices that did not answer released after the reset | every DMA page (rings, contexts, scratchpads, the event ring's segment table, kept in `Unreleased`), the registers mapping; the controller record stays (its number) | see "USB" below |
| hub | under the port lock every port's device taken away (behind it first); a device whose drivers the plan stopped keeps its nodes | the hub's record | the devices behind it are its interface's consumers (a link), so their drivers stop first and their nodes are kept; the restart settles after the hub's first port pass (`AwaitChildren`), so their disks come back as themselves |
| usb-storage | the disk marked gone (transfers fail with no device), its interface's endpoints closed | the device object dereferenced, the record | the disk parked under its interface node: same name, volumes, open files, given back only to the same medium (vendor, product, capacity) |
| hid | held keys released (a release event each), the keyboard, pointer and control keys left in their pools, the interrupt IN pipe closed | the record | the keyboard is an input device of the node; the next start on the node takes the same `usbkeyboardN` (its readers, the console's attachment) |
| audio (USB) | output unregistered (streams move to the default), the isochronous endpoint closed | the record | as HD Audio: the next output takes its place |
| video (UVC) | the camera leaves `/dev` (streaming stops, a program streaming gets its error), as on an unplug | nothing (the record is the kernel's: a device file may point into it) | made again on start |
| bluetooth (btusb) | the transport sends nothing more, the controller's thread ends (connections dropped) and is waited for (its `Ended` event, at most 8 s: every wait of the thread ends on `Gone`; only an ACPI reset method running stays) | the record (kept as the kernel's if the thread did not end) | the controller record is taken again by the next start |
| gamepad, gamepad-vendor | the gamepad host stopped and unregistered | the record | in user mode: its relay's stop |
| qmk-backlight | the light taken off the backlight list (its requests are made under the list's lock: none in flight after) | the record | in user mode: its relay's stop |
| user-mode USB drivers (relay bound) | the relay ends (bus gone, removal asked, waited for up to 5 s) as on an unplug | nothing (bindings are a table) | `Relay.UsbDevices.UsbRelayStop`, set for every user-mode only driver |

#### USB

An interface driver stops alone (`Drivers.UsbInterfaces`,
`SetUsbInterfaceDriverStop`): under the device's port lock, its
interface's endpoints, and those of the interfaces it claimed, are
closed (`UsbDisableInterface`: transfers taken off, Stop Endpoint for
each, then one Configure Endpoint with their drop flags, as Linux's
`usb_disable_interface` and `usb_hcd_alloc_bandwidth`), its removal and
resume handlers go (`UsbRemoveHandlers`), the driver's stop runs with
the context its probe gave (`UsbSetInterfaceContext`), and an interface
with alternate settings is put back in setting 0. The device stays
configured; the next start offers the interface again. A claimed
interface (the audio and video streaming interfaces, Bluetooth's SCO)
has a link to the one that claimed it: its node's stop does nothing,
and it is rebound once the claimer's probe ran again.

The controller's stop is planned children first, so every interface
driver has stopped when xHCI's runs. It then takes the devices away
with `KeepsNodes`: their nodes are detached (`DetachUsbNodes`: no bus
device, `DEVICE-WAITING/BUS-DEVICE`) instead of removed, so their
class holds (the disk, the keyboard) wait on the same node ids. The
start sets the controller up again and enumerates its ports; a device
found at the same place with the same vendor and product (and, for an
interface, number) takes its detached node back (`CreateUsbNodes`), the
class device returns, and what is left detached after the first full
pass (the device was unplugged meanwhile) is removed
(`RemoveDetachedUsbNodes`). A hub does the same for its ports.

Endpoints the controller would not drop (Configure Endpoint failing)
keep their rings and their pipes' buffers with the device, which may
still write them: they are handed to the kernel in the ledger (the
interface's driver is not charged) and freed with the device's other
DMA memory. `usbdropfault=LOCATION` (a device node's, `1-8.1`) makes
the first drop of that device fail, for the test.

#### The ACPI drivers

Their nodes name AML objects that other threads use: the ACPI power
thread reads the batteries and thermal zones, the platform thread the
AC adapter and the lid, the event thread the fixed buttons, the
suspend thread the LPS0 device. Each driver's stop takes its node off
the driver's list (`Io.AcpiCoreDrivers`, under `LockAmlInterpreter`,
so no reader is halfway through it) and calls its hook's `Changed`;
the start puts it back and calls `Started` and `Changed`. The threads
are the kernel's and run for every node: they are driven per node,
not ended.

- **battery:** the ACPI power thread lists the batteries again
  ("[battery] N batteries now"); a stopped one is not read or listed.
- **thermal:** the zone is detached from the thermal policy
  (`DetachThermalZone`: not read, its limit lifted, its fans let go by
  the policy thread, left out of `ListThermalZones`) and registered
  again in its own slot when its driver starts.
- **processor:** the capabilities (`_PDC`/`_OSC`) are told again; the
  idle and performance states stay system wide (the idle loop and the
  frequency policy are the kernel's, like Linux's `cpuidle` and
  `cpufreq` across a processor driver rebind).
- **ac, button:** the platform thread takes the lid and adapters it has
  now: a stopped lid is no lid (its state unknown, no switch events),
  a lid started again is read as at start; the fixed buttons' PM1
  enables follow the button driver's list (`FollowFixedButtons`), as
  Linux removes its fixed event handler.
- **acpi-lps0:** forgotten; the next suspend to idle looks for it again.
- **amd-pmc:** its mappings given back (`StopAmdPmc`); `StartAmdPmc`
  runs again on its start.

### Not converted, and why

Every other driver refuses with "its driver cannot stop yet (migration
phase 3 converts drivers one by one)", or its own reason:

- **USB:** every USB driver in the tree stops (above). There is no USB
  network adapter driver (no CDC ECM/NCM, RNDIS, ASIX or Realtek USB)
  and no other CDC or class driver (serial, printer) to convert.
  usb4-nhi is not part of the USB group (below).
- **ec (PNP0C09):** the boot EC is the namespace's own supplier (AML
  reads and writes its region, its queries arrive as GPEs); as Linux
  keeps its boot EC, it never stops.
- **cros-ec-lpc:** the Framework EC is the platform thread's for the
  whole boot (memory map, fans, charge limit, USB ports).
- **rtc-cmos, hpet:** the kernel's clock and timers (Hal) use them
  directly; their nodes only name them.
- **pci-link:** the links are routed once for every PCI interrupt line
  and the lines connected through them stay.
- **The console's UART** (serial8250 or pl011 on that node): the
  kernel's log and `/dev/serial0`.
- **usb4-nhi:** the connection manager's tunnels (PCIe, USB 3,
  DisplayPort) and the devices behind them would go with it, and its
  rings are not given back.
- **i2c-hid** (and the touchpad and HID sensors on it): its device
  thread has no end, and its GPIO interrupt cannot be given back to
  the GPIO controller (`InterruptConnect` has no disconnect).
- **designware-i2c, intel-lpss-i2c:** their buses stay registered for
  the I2C HID devices, which cannot stop.
- **amd-gpio, intel-gpio:** other devices' interrupts (the touchpad's,
  the I2C HID devices') come through their pins.
- **sdhci-brcmstb** (the Pi 5's slot, device tree): its cfg block set
  up for SD is not undone. The device tree's UART drivers
  (uart-pl011, serial-8250) are not converted either.
- Everything else (graphics, wireless, the remaining platform drivers)
  has not been gone through. No Realtek card reader
  driver exists yet.

### Tests

- `make device-nodes-test` (host): queue modes, hold, drain, fail and
  release request by request; sleep order (parent and supplier before,
  never-started last, a cycle broken, a 512-node chain against its
  start order, too many refused).
- `make driver-rebind-qemu-test` (`scripts/test-driver-rebind.py`,
  parts by `DRIVERS=net,disk,audio,usb,refuse,cycle`, cards by
  `CARDS=`): each card on its own network restarted, rebound, unbound
  and bound with pings between; virtio-blk and NVMe restarted under a
  running `dd`, rebound, unbound (reads fail) and bound, and so is a
  second AHCI controller (`pci/0000:00:10.0`, the first holds the
  system volume); HD Audio and
  AC'97 restarted while playing; the USB part (below); the
  system volume's controller refused without `--force` and shown in
  the dry run; five cycles of virtio-net under a ping flood and of
  virtio-blk under `dd`, with 0 leaks. Every removal must log "nothing
  left after its driver's removal". The parts `input,acpi,serial,sdhci`:
  the PS/2 keyboard types (QEMU `sendkey`) before and after its port's
  restart and rebind, and after the mouse port's restart; power.aml
  (`make-table.py --ssdt --buttons`) gives batteries, an AC adapter, a
  thermal zone, a lid and a power button, each restarted, unbound and
  bound (the battery count, the thermal policy and the lid following),
  the fixed power button and a processor too; rtc-cmos, hpet,
  cros-ec-lpc and the console's COM port refused with their reasons; a
  second COM port written before and after its restart; an SD card
  (`sdhci-pci`, `sd-card`) restarted under `dd`, rebound, unbound
  (reads fail) and bound, its disk statistics filter moving each time.
  The `usb` part: a USB keyboard, a USB stick, QEMU's `usb-audio` and
  a hub with a mouse and a second stick behind it on `qemu-xhci`; the usb-storage
  interface restarted and rebound under `dd`, the HID keyboard's
  interface and the audio interface (playing) restarted and rebound,
  each without its device being set up again (no `device VID:PID`
  line); the mouse's interface restarted with its drop failing
  (`usbdropfault`), nothing charged to it; the hub restarted under
  `dd` on the stick behind it (both devices back, the stick under its
  name); xHCI
  restarted and rebound while the keyboard types, the stick reads and
  audio plays (every USB node back, the stick under the same name, the
  keyboard typing), unbound (the stick fails) and bound, then cycled 5
  times under `dd` with 0 leaks.
  Run plain and with `TEST_KERNEL_OPTIONS=driver.check=all` (the usb
  part with `driver.check=xhci,usb-storage,hid,audio,hub,usb`).
- `make device-manager-test`: the Device Manager's actions (`--act`).
- The suspend tests (`suspend-idle-test` and the S3 tests) run the new
  order.

### What phase 3 found

- **Class records must be the kernel's.** The first virtio-net restart
  left 3 KiB: the network interface was allocated while the driver
  started, as the node. Interfaces, adapters, audio input records and
  class-wide power handlers are now made as the kernel; only what the
  hardware needs (rings, the ring's pages) is the node's.
- **A disk must come back as itself.** Volumes, open files and the
  disk statistics point at the block device, so a restarted driver
  takes the parked disk (and its name) back instead of making a new
  one. The disk statistics filter, attached once at boot below the
  disk, is not attached to the new driver's device object: after a
  restart the disk's statistics stop counting (its old filter's lower
  object is never called again). Filters need re-attachment through
  the class hold.
- **DMA buffers and threads cannot be reclaimed by the kernel.** The
  device may still write a buffer, and a thread may be anywhere: the
  ledger reports them; only heap blocks, firmware files, device memory
  and interrupt vectors are reclaimed. Drivers had to start keeping
  the `TDmaBuffer` of every page they allocated (NVMe, AHCI), which
  many do not yet (xHCI).
- **Interrupt vectors are scarce.** With 16 device vectors, a driver
  that reconnects on every restart runs out in a few cycles; vectors
  are parked per device on disconnect and given back on its next
  connect.
- **Fencing is per IOMMU group, not per device.** Putting a function
  in the blocking domain fences every function of its group, so a
  function whose group has another started device keeps only bus
  mastering off as its fence. Stopping a whole group together (the
  plan taking in the group's other devices) is left for later.
- **Drivers' own recovery threads need an end.** NVMe and AHCI each
  ran a recovery thread with no way out; a stop now wakes it with a
  stopping flag and waits for it to say it ended. So did the SD slot's
  card watcher.
- **ISA interrupts had no disconnect.** `ConnectIsaInterrupt` gave the
  PS/2 ports a vector of their own with no way back;
  `ConnectIsaLineInterrupt`/`DisconnectIsaLineInterrupt` route the
  line through the shared-line slots like any GSI.
- **Kernel threads that serve many nodes are driven, not ended.** The
  ACPI power, platform and event threads read every battery, zone and
  button; a stop changes their lists under the AML lock and tells them,
  so the node's driver owns nothing a removal could find.
- **Some refusals are per node.** serial8250 stops a COM port but not
  the console's UART: `TDriverDescription.NodeStopRefusal` lets one
  node refuse while its driver's others stop.
- **A parked disk must check its medium.** Giving the parked disk back
  by name alone would put the old card's partitions and volumes on a
  different card put in while the driver was stopped.
- **The impact's reason is 96 characters.** Refusal texts lead with
  what matters; the location and driver name come first in it.
- **The thermal policy had no way to drop a zone**: zones were only
  registered. A detached zone keeps its slot (and its number) and is
  skipped by every reader.
- **A controller's stop must keep its children's nodes.** Removing the
  USB nodes as an unplug does lost the class holds (a disk parks under
  its interface node's id). Detached nodes, taken back by place and
  identity when the device is found again, keep the ids; a device
  plugged elsewhere meanwhile is new.
- **The USB host could not close one interface.** Endpoints were only
  dropped with the device's slot; `UsbDisableInterface` drops one
  interface's endpoints in a single Configure Endpoint, so an
  interface driver stops without its device going.
- **xHCI allocated bare pages and ran one watcher for every
  controller.** Every DMA page is now a kept `TDmaBuffer` (rings,
  contexts, scratchpads, the event ring's segment table), and each
  controller has a port watcher of its own that ends on stop.
- **RP1's interrupts had no disconnect**, so the Pi 5's dwc3 could not
  give its interrupt back (`DisconnectPlatformInterrupt`,
  `DisconnectRp1Interrupt`: the vector is reused on reconnect).
- **Pools keyed by arrival need an owner.** The USB keyboard pool gave
  a restarted interface whichever gone keyboard came first; it now
  prefers the one its node had, so `usbkeyboardN` keeps its name.
- **A class may call a driver back before its registration returns.**
  A stream waiting through a USB audio restart had the mixer start the
  new output inside `RegisterAudioOutput`, before the driver had the
  output its packets point into (a page fault in checking mode's
  timing); the start is now left for the probe under a lock.
- **Relay-bound interfaces stop as they are unplugged.** Rematching
  after the driver index used to set a whole device up again to move
  an interface to another driver or mode; it now rebinds or restarts
  the interface alone.
