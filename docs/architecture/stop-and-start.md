# Stop and start (kernel)

<!-- summary: migration phase 3 of the driver framework as far as it is built: the driver contract (StopDevice, RemoveDevice, StopRefusal, deadlines and the watchdog hook), device queues with sequential, parallel and manual modes and hold, drain and fail fencing, class holds for disks, network adapters and audio, device actions (unbind, bind, rebind, restart, cycle) with their impact, fencing with bus mastering and the IOMMU's blocking domain, the ledger check and reclaim after removal, system sleep in tree and link order with prepare, suspend, late and noirq phases, which drivers are converted and which refuse, the tests, what phase 3 found -->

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

`Io.DeviceStopping.RunDeviceAction` builds the plan
(`Io.DeviceStopPlanning`, host tested): the node, the nodes below it
and the consumers of each through non-weak links, as far as they go.
A weak link is followed while the consumer's driver uses the supplier
(`DeviceLinkInUse`): ACPI's GpioInt links are weak (a device may poll
instead), and the GPIO controllers mark the consumer's link in use
while one of its interrupt lines is connected
(`MarkDeviceLinkInUse`), so a GPIO controller's stop stops the
touchpad first but not a device whose line is only described, as
Linux unbinds the consumers of a managed link. Removed nodes (an I2C
controller's devices, removed by its stop) are neither stopped nor
started again by the plan. Each started node must be able to stop, or the action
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
| sdhci-brcmstb (Pi 5, device tree) | as sdhci-platform | as sdhci-platform, and the cfg block's pin select and card detect registers put back as found, its mapping given back | |
| amd-gpio, intel-gpio | the controller's interrupt disconnected, once no line of it is connected (`UnregisterGpioController` refuses before) | the registers' mappings, the controller | a line's disconnect (`DisconnectGpioInterrupt`): AMD's pin disabled and masked, its status cleared (`DisconnectedPinValue`, Linux's `amd_gpio_irq_disable`), Intel's pad's enable bit and status cleared; a handler running finishes first; the pin is a `DeviceLedgerHandler` entry of the consumer's |
| designware-i2c, intel-lpss-i2c | the bus unregistered (`UnregisterI2cBus`: its devices' nodes removed, refused while one still runs, as `i2c_del_adapter` removes its clients first), interrupts masked, the controller disabled, its interrupt disconnected; LPSS held in reset | the controller, the registers' mappings | started again: the devices' nodes are made anew (new Ids) and bound |
| i2c-hid | the device thread told to end: inputs released, the touchpad parked, the pointer and light sensor given back, the device put to sleep (`SET_POWER`), its attention line disconnected; the thread is the kernel's before it says it ended | the device record, its input class device | the touchpad (kernel's, by name) is taken back by the next start with its input source, its frames and gestures started over; the input class hold lets go of fingers and buttons first |
| usb4-nhi | its domain's thread takes the domain down (`Usb4.Teardown`: tunnels to the deepest routers first, DisplayPort, USB3, PCIe; then the device routers, deepest first) and ends; rings stopped, interrupts masked, MSI/MSI-X disconnected, Intel's force power let go | the rings' and frames' DMA buffers, BAR 0's mapping, the record | refused while a PCIe tunnel is up (below); started after boot, its domain starts at once in the same slot (the host router is reset, so tunnels cannot outlive the driver as in Linux's `tb_stop`) |
| uart-pl011, serial-8250 (device tree) | as the ACPI ones: interrupt disconnected (RP1's through `DisconnectRp1Interrupt`), UART interrupts off | nothing (the port is the kernel's) | the console's refuses |
| gem (RP1), genet (Pi 4, ACPI) | transmits refused, receive and transmit off, interrupts masked, timers and deferred calls cancelled, interrupt disconnected; GENET's DMA engines stopped (a stop fails if one does not) | rings, ring pages, registers mapping, the card | the adapter stays the network layer's for the next start |
| simple-pm-bus, fixed-clock (device tree) | nothing to let go: children and consumers stop first | nothing | |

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

- **xHCI:** its rings, contexts and device pages are not kept for
  freeing (they are allocated as bare pages), and its port watcher
  cannot end. Stopping it should take every USB device away as an
  unplug does (`DriverFlagRemovesChildren`), then halt the controller.
- **usb-storage, HID** (and the other USB interface drivers): the USB
  host has no way to close one interface's endpoints short of the
  device going; they stop with their device when xHCI does.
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
- **usb4-nhi while a PCIe tunnel is up** (`NodeStopRefusal`): the PCI
  functions behind it would lose their link under running drivers,
  since a PCI hot plug removal only marks them gone (`Io.PciHotplug`)
  and the PCIe ports' driver (pci-bridge) cannot stop. Linux links the
  ports the firmware names (`_DSD` `usb4-host-interface`,
  `tb_acpi_add_links`) to the NHI so they stop first; that needs
  pci-bridge and hot plug removal converted.
- **The Pi 5's and the device tree's other drivers**, each with its
  reason: bcm2835-wdt (`Io.Watchdog` keeps the one watchdog for the
  whole run), bcm2835-mbox (the firmware's mailbox, asked at any time
  by the kernel), bcm2712-dma (`RequestDmaChannel` has no release),
  hdmi-audio (its DMA channel, and the driver's table of ports), rp1
  (its peripherals' nodes are not removed and re-made, its MSI-X
  vectors cannot be given back to the PCIe host's MSI controller),
  brcm-pcie (its functions are not removed with it), rp1-fan, rp1-pwm
  and rp1-clocks (the kernel's cooling and board clocks use them from
  no node), dwc3 (it runs an xHCI controller), and the kernel's own
  platform nodes (gic, arch-timer, psci, rtc-pl031; pci-host-generic;
  the PCIe host's resets and MSI controller; the firmware's interface
  and clocks).
- Everything else (graphics, wireless, Bluetooth, the remaining
  platform drivers) has not been gone through. No Realtek card reader
  driver exists yet.

### Tests

- `make device-nodes-test` (host): queue modes, hold, drain, fail and
  release request by request; sleep order (parent and supplier before,
  never-started last, a cycle broken, a 512-node chain against its
  start order, too many refused); the stop plan on a modelled laptop
  (a GPIO controller's stop takes the touchpad whose line is connected
  and a strong consumer, not a device whose line is unconnected or only
  GpioIo; an I2C controller's devices stop first, the latest started
  first; removed and stopped nodes left out; xHCI's devices go with
  it).
- `make touchpad-test` (host): an AMD pin disconnected (disabled,
  masked, status cleared, trigger and debounce kept) and connected
  again.
- `make usb4-test` (host): the teardown order on a domain of a dock, a
  display behind it and a second device (tunnels deepest first,
  DisplayPort, USB3, PCIe; routers deepest first, never the host's).
- `make driver-rebind-qemu-test` (`scripts/test-driver-rebind.py`,
  parts by `DRIVERS=net,disk,audio,usb,refuse,cycle`, cards by
  `CARDS=`): each card on its own network restarted, rebound, unbound
  and bound with pings between; virtio-blk and NVMe restarted under a
  running `dd`, rebound, unbound (reads fail) and bound, and so is a
  second AHCI controller (`pci/0000:00:10.0`, the first holds the
  system volume); HD Audio and
  AC'97 restarted while playing; xHCI refused with its reason; the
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
  Run plain and with `TEST_KERNEL_OPTIONS=driver.check=all`.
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
- **A described link is not a used one.** ACPI's GpioInt links are
  weak, so the plan ignored them and a GPIO controller's stop would
  have pulled the touchpad's line from under it; following every weak
  link instead stops devices that only describe a line. The link is
  marked in use while the line is connected, and the line is the
  consumer's in the ledger (`DeviceLedgerHandler`, unused until now),
  so a removal that forgets to disconnect shows.
- **An interrupt belongs to whoever connected it.** The DesignWare
  controller's interrupt was connected by the first I2C HID device's
  thread, so the ledger counted it as the touchpad's, and every resume
  connected it again. It is the controller's node's now, connected
  once.
- **A thread that ends must leave its node first.** The ledger's thread
  scan skips ended threads, but a thread between signaling "ended" and
  ending is still the node's: the i2c-hid and USB4 domain threads
  switch to the kernel before they say so.
- **Child nodes are made again, with new Ids.** Device nodes are never
  freed; an I2C controller's restart removes its devices' nodes and
  makes new ones, so records keyed by node Id (input class devices,
  power handlers) are dropped with the old node and the touchpad is
  found again by name.
- **Our USB4 start resets the host router**, so the tunnels Linux keeps
  across `tb_stop` (PCIe, USB3, active DisplayPort) are taken down
  here, in order, rather than cut by the next start.
- **Some interrupt controllers cannot give a vector back.** The PCIe
  host's MSI controller on the Pi 5 has no disconnect, so RP1 keeps
  each source's vector for its next connection and only masks and
  disables the source.
- **Failed bring-ups leaked.** GEM's and GENET's probes left their
  mappings and DMA pages behind on every failure path; the stop work
  gave them one routine that frees what was taken.
