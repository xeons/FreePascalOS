# Stop and start (kernel)

<!-- summary: migration phase 3 of the driver framework as far as it is built: the driver contract (StopDevice, RemoveDevice, StopRefusal, deadlines and the watchdog hook), device queues with sequential, parallel and manual modes and hold, drain and fail fencing, class holds for disks, network adapters and audio, device actions (unbind, bind, rebind, restart, cycle) with their impact, fencing with bus mastering and the IOMMU's blocking domain, the ledger check and reclaim after removal, system sleep in tree and link order with prepare, suspend, late and noirq phases, which drivers are converted (the USB group: xHCI with detached nodes, per-interface unbind, the interface drivers) and which refuse (boot-set suppliers), PCI hot plug removal, the tests, what phase 3 found -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

The design is [driver-framework-recovery.md](driver-framework-recovery.md) ("Hot swap",
"Checking mode"), [driver-framework.md](driver-framework.md) ("Request
queues", "System sleep phases") and phase 3 of
[driver-framework-status.md](driver-framework-status.md)'s "Migration plan"; the nodes are [device-nodes.md](device-nodes.md)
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
- **Audio** (`Io.AudioOutput`, `Io.AudioInput`): an output is held
  across a restart or a swap (phase 7): marked held by the class hold,
  a held output that goes keeps its streams, its `/dev` entry and the
  default, writes and drains wait, and the node's next registration
  takes it back; settled without one it goes as an unplugged output
  (its streams move to the default output). An input is detached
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
- **Displays** (`Drivers.DisplayHolds`): see "The display hold" below.

### The display hold

A display outlives its driver as Linux's DRM device outlives its
driver after `drm_dev_unplug`. Two layers take part: the display
devices (`/dev/display`, `/dev/displayN`: `Drivers.DisplayDevice`,
`Drivers.DisplayRecords`, `Drivers.DisplaySettings`) and the graphics
devices (`/dev/dri/cardN`, `renderD`: `Graphics.Devices`,
`Graphics.DeviceUnplug`).

- **The records are the kernel's.** A display and its device file,
  and a graphics minor and its two nodes, are handed to the kernel
  when made; the node's ledger has a `DeviceLedgerDisplay` entry while
  its driver drives it. A driver of the same node that registers a
  display (or a graphics device) again gets the held one back: same
  number, same `/dev` entries, open files kept.
- **A gate on every call** (`drm_dev_enter`/`drm_dev_exit`): calls into
  a display adapter pass `EnterDisplayDriver`/`LeaveDisplayDriver`,
  calls through a graphics node `EnterNode`/`LeaveNode`. The hold
  closes the gate and waits for the calls inside.
- **The hold** (class hold, before `StopDevice`): each display of the
  node is held (a restart or rebind: flushes and cursor moves answer
  success and do nothing) or failing (an unbind: they answer
  `ErrorNoDevice`). Its mode is remembered. Programs' mappings of its
  framebuffer and cursor page are pointed at a stand-in page
  (`Processes.DeviceMappings.RedirectDeviceMappings`, after
  `unmap_mapping_range` and TTM's dummy page), so a program writing to
  its mapped framebuffer goes on without a fault. The capability query
  then answers `ErrorNoDevice` until the program maps the display
  again, which is how a program sees that its display went.
- **The console** draws into its shadow only while display 0 has no
  driver (`SetConsoleDisplayLost`); the next driver redraws it. Bochs
  leaves the screen black meanwhile (Linux's fbcon has no fallback
  either); Intel's stop puts the planes back on the firmware's
  framebuffer, where the console draws again.
- **The graphics device's unplug** (`UnplugGraphicsDevice`, from the
  driver's stop while it can still commit): the nodes' gate closed and
  drained; every open file let go of as if closed (framebuffers,
  master, handles, buffers, sync objects) and left a husk answering
  `ErrorNoDevice`; the display emulation's outputs dropped
  (`drm_client_dev_unregister`); one commit turning everything off
  (`drm_atomic_helper_shutdown`; a driver may show the firmware's
  framebuffer instead); vblank timers and the commit thread ended; the
  power handler dropped; aperture mappings redirected; the KMS objects,
  properties and blobs freed; the operations replaced by empty ones.
  The device record stays while a buffer is shared elsewhere
  (`GraphicsDeviceIsIdle`).
- **Coming back** (`ReattachDisplay`): the new adapter's modes are
  listed and the remembered mode is set again; the display server
  (`Server.ScreenPresence`, a capability probe every 500 ms) maps the
  display again into a fresh copy, sets its mode back and redraws.
- **The audio and backlight around a display**: providers of HDMI/DP
  audio (`Graphics.DisplayAudio`) pass a gate that
  `UnregisterDisplayAudioProvider` closes and drains; a backlight
  backend is withdrawn with `UnregisterBacklight`
  (`backlight_device_unregister`), which waits for the backlight's
  thread and gives the system the best one left (ACPI's).
- **Not covered:** a program driving one card through two KMS displays
  is reconnected as two separate displays; a dma-buf exported from a
  device that goes keeps the device record as the kernel's until it is
  closed.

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
   "nothing left after its driver's removal" or what is left, once its
   threads have had up to 1000 ms to return from their routines), and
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
| HD Audio | output unregistered (held: its streams wait), input detached, streams halted, controller in reset | stream lists, registers mapping | the output held across the restart (phase 7) |
| AC'97 | output unregistered, box reset, line interrupt disconnected | descriptor list | |
| i8042 (keyboard port, PNP0303) | port off and its interrupt bit cleared under polling, IRQ 1 disconnected (`DisconnectIsaLineInterrupt`), routine detached, held keys let go | nothing (the device and its translation state are the kernel's) | started again: the first port set up by polling, the second left as it is; `/dev/keyboard` kept |
| i8042 (mouse port, PNP0F13 and the other aux ids) | second port off (interrupt bit, clock), IRQ 12 disconnected, buttons let go | nothing | the keyboard port goes on |
| battery, ac, button (PNP0C0C, PNP0C0D, LNXPWRBN, LNXSLPBN), thermal, processor, acpi-lps0, amd-pmc | taken off the driver's list under the AML interpreter's lock; its consumer told (`TAcpiCoreHooks`) | nothing (the AML nodes are the namespace's) | see "The ACPI drivers" below |
| cros-ec-lpc (Framework EC) | its cells (`cros-ec-hwmon`, `cros-charge-control`, `cros-keyboard-leds`, `cros-usbpd-charger`) stopped first, as its sub-nodes; the running command finished, then no port touched (`ReleaseFrameworkEc`) | the controller's state (the platform thread's); the cells' nodes, detached | its start takes the controller again and makes its cells again (device-nodes.md, "Composites and sub-nodes") |
| serial8250, pl011 (ACPI) | interrupt disconnected, UART interrupts off, polling ended | nothing (the port is the kernel's) | the console's UART refuses (per node, `NodeStopRefusal`); one whose interrupt comes through a GPIO controller too |
| sdhci (PCI), sdhci-platform (ACPI) | slot thread ended, the running request finished, card powered down, controller reset, interrupt disconnected | the disk's device object, DMA buffers, registers mapping, the slot | the parked disk comes back only to the same card (its CID) |
| sdhci-brcmstb (Pi 5, device tree) | as sdhci-platform | as sdhci-platform, and the cfg block's pin select and card detect registers put back as found, its mapping given back | |
| amd-gpio, intel-gpio | the controller's interrupt disconnected, once no line of it is connected (`UnregisterGpioController` refuses before) | the registers' mappings, the controller | a line's disconnect (`DisconnectGpioInterrupt`): AMD's pin disabled and masked, its status cleared (`DisconnectedPinValue`, Linux's `amd_gpio_irq_disable`), Intel's pad's enable bit and status cleared; a handler running finishes first; the pin is a `DeviceLedgerHandler` entry of the consumer's |
| designware-i2c, intel-lpss-i2c | the bus unregistered (`UnregisterI2cBus`: its devices' nodes removed, refused while one still runs, as `i2c_del_adapter` removes its clients first), interrupts masked, the controller disabled, its interrupt disconnected; LPSS held in reset | the controller, the registers' mappings | started again: the devices' nodes are made anew (new Ids) and bound |
| i2c-hid | the device thread told to end: inputs released, the touchpad parked, the pointer and light sensor given back, the device put to sleep (`SET_POWER`), its attention line disconnected; the thread is the kernel's before it says it ended | the device record, its input class device | the touchpad (kernel's, by name) is taken back by the next start with its input source, its frames and gestures started over; the input class hold lets go of fingers and buttons first |
| usb4-nhi | its domain's thread takes the domain down (`Usb4.Teardown`: tunnels to the deepest routers first, DisplayPort, USB3, PCIe; then the device routers, deepest first) and ends; rings stopped, interrupts masked, MSI/MSI-X disconnected, Intel's force power let go | the rings' and frames' DMA buffers, BAR 0's mapping, the record | the PCIe root and downstream ports the firmware names (`_DSD` `usb4-host-interface`, `Usb4.PortLinks`, Linux's `tb_acpi_add_links`) are its consumers, so they and the functions behind the tunnels stop first; refused only while a PCIe tunnel is up and no port is named; started after boot, its domain starts at once in the same slot (the host router is reset, so tunnels cannot outlive the driver as in Linux's `tb_stop`) |
| uart-pl011, serial-8250 (device tree) | as the ACPI ones: interrupt disconnected (RP1's through `DisconnectRp1Interrupt`), UART interrupts off | nothing (the port is the kernel's) | the console's refuses |
| gem (RP1), genet (Pi 4, ACPI) | transmits refused, receive and transmit off, interrupts masked, timers and deferred calls cancelled, interrupt disconnected; GENET's DMA engines stopped (a stop fails if one does not) | rings, ring pages, registers mapping, the card | the adapter stays the network layer's for the next start |
| simple-pm-bus, fixed-clock, brcmstb-reset, brcm-rescal-reset, bcm2712-mip (device tree) | nothing to let go: children and consumers (brcm-pcie by its `resets` and `msi-parent`) stop first | nothing | |
| pci-bridge, isa-bridge | nothing (the functions below are its children and stop first); the stop's fence turns its bus mastering off | nothing | started again: bus mastering back on (Linux's `pcie_portdrv_remove` leaves the windows to the PCI core) |
| bcm2712-dma | nothing: each client stopped its channel and gave it back first (`ReleaseDmaChannel`, Linux's `dma_release_channel`); a client's `dmas` link is in use while it holds a channel, so the plan stops it first | the registers' mapping, the controller | refused only if a channel is held by a client that named no node |
| hdmi-audio | output unregistered (streams to the default), its timer and deferred call cancelled, DMA stopped, the audio InfoFrame no longer sent and the MAI reset and flushed (Linux's `vc4_hdmi_audio_reset`) | the slots, the DMA channel (to bcm2712-dma), the register mappings, the port | a declined start gives back what its steps took; the display's part of the port is left alone |
| bcm2835-wdt (device tree) | the watchdog unregistered (`UnregisterWatchdog`, Linux's `watchdog_unregister_device` with stop on unregister): stopped, its pets cancelled, its timeout handed to the next one registered | the register mapping | started again, it is armed at once for the timeout handed over; nothing refuses, as no user space can arm it with nowayout here |
| rp1 | its peripherals stopped first (its children); every source off, every MSI-X vector given back to the MIP (`DisconnectPciMessageVector`, the MIP's `DisconnectMipVector`), MSI-X off | the peripherals' nodes (`RemoveDeviceTreeChildNodes`; links other nodes had to them move to the new nodes the next start makes), the PCIe block's and table's mappings, the record | as Linux's `rp1_remove` |
| brcm-pcie | nothing of the host: the functions behind it stop first (the root bus's node is its child); the link stays up | the segment's functions, their nodes and the root bus's (`RemovePciSegmentNodes`), the message controller (unregistered, the MIP closed) | the next start takes the kept link over as at boot and makes the functions' nodes (`CreatePciDeviceNodes`); the host's record and register mapping are the kernel's, as Io.Pci's removed entries still point into its configuration window |
| rp1-fan, rp1-pwm, rp1-clocks | the fan left at full speed (the pin a plain output, low; PWM1 at full duty), the cooling's calls doing nothing meanwhile (they wait on a lock); the clocks keep running | the register mappings | rp1-pwm stops before rp1-clocks (its `clocks` link), and every RP1 peripheral with a clock or a pin of theirs before them (the console's UART refuses); started again, the PWM is set up anew and the fan runs at the speed last asked for |
| xHCI (PCI), xhci-platform (ACPI PNP0D10), dwc3 (device tree, the Pi 5's RP1) | its port watcher ended (one per controller), every device taken away as an unplug does but its nodes kept (detached), controller halted and reset, interrupt disconnected (MSI-X, or the platform's: RP1's `DisconnectRp1Interrupt`), slots of devices that did not answer released after the reset | every DMA page (rings, contexts, scratchpads, the event ring's segment table, kept in `Unreleased`), the registers mapping; the controller record stays (its number) | see "USB" below |
| hub | under the port lock every port's device taken away (behind it first); a device whose drivers the plan stopped keeps its nodes | the hub's record | the devices behind it are its interface's consumers (a link), so their drivers stop first and their nodes are kept; the restart settles after the hub's first port pass (`AwaitChildren`), so their disks come back as themselves |
| usb-storage | the disk marked gone (transfers fail with no device), its interface's endpoints closed | the device object dereferenced, the record | the disk parked under its interface node: same name, volumes, open files, given back only to the same medium (vendor, product, capacity) |
| hid | held keys released (a release event each), the keyboard, pointer and control keys left in their pools, the interrupt IN pipe closed | the record | the keyboard is an input device of the node; the next start on the node takes the same `usbkeyboardN` (its readers, the console's attachment) |
| audio (USB) | output unregistered (held: its streams wait), the isochronous endpoint closed | the record | as HD Audio: the next registration of the node takes the held output back (its number, streams, `/dev` entry) |
| video (UVC) | the camera leaves `/dev` (streaming stops, a program streaming gets its error), as on an unplug | nothing (the record is the kernel's: a device file may point into it) | made again on start |
| bluetooth (btusb) | the transport sends nothing more, the controller's thread ends (connections dropped) and is waited for (its `Ended` event, at most 8 s: every wait of the thread ends on `Gone`; only an ACPI reset method running stays) | the record (kept as the kernel's if the thread did not end) | the controller record is taken again by the next start |
| gamepad, gamepad-vendor | the gamepad host stopped and unregistered | the record | in user mode: its relay's stop |
| qmk-backlight | the light taken off the backlight list (its requests are made under the list's lock: none in flight after) | the record | in user mode: its relay's stop |
| user-mode USB drivers (relay bound) | the relay ends (bus gone, removal asked, waited for up to 5 s) as on an unplug | nothing (bindings are a table) | `Relay.UsbDevices.UsbRelayStop`, set for every user-mode only driver |
| rtw88 (RTL8821CE) | the bring-up waited for (a held firmware request withdrawn), the adapter unregistered from the 802.11 layer, the worker ended, `rtw_core_stop` (host interface stopped, the coexistence power-off setting, MAC off), interrupt disconnected | rings, the link, scan and TX power tables, BAR 2's mapping, the firmware | as `rtw_pci_remove`; wlanN kept |
| rtw89 | the firmware's answers and the bring-up waited for, `rtw89_core_unregister` (802.11 layer, worker), `rtw89_core_stop` (interrupts masked, WLAN CPU off, MAC off), `rtw89_pci_free_irq` | rings, the link, scan and calibration state, BAR 2's mapping, the firmware | as `rtw89_pci_remove` |
| ath10k (QCA6174/9377) | the bring-up thread and worker ended, `ath10k_mac_unregister` before HTC and HIF stop, `ath10k_halt` (shared with system sleep: `HaltAtheros`: scan aborted, vdev deleted, peers forgotten, `ath10k_core_stop` with the pdev suspend), interrupt, timers and deferred calls disconnected | copy engine pipes, HTT rings and slots, firmware and board files, BAR 0's mapping | as `ath10k_pci_remove` |
| iwlwifi | `iwl_drv_stop`'s wait for the firmware's answers and the bring-up, `ieee80211_unregister_hw` (`iwl_mvm_stop_device`, as suspend), the worker ended, the radio switch poll stopped, the interrupt freed | the queues, rings, boot copies of the image and PNVM, the image, the firmware and PNVM files, BAR 0's mapping (`IntelWireless.Teardown`) | as `iwl_pci_remove`; start, data path and connection code untouched |
| mt76 (MT7921/MT7922) | `mt7921e_unregister_device`: the bring-up waited for, `mt76_unregister_device`, the worker ended, the chip taken back from the firmware, WFDMA stopped, WFSYS reset, the interrupt freed; the power handler dropped | rings, tokens, the reorder pool, the firmware files, BAR 0's mapping | the MT7925 (probe only) stops the same way |
| simulated-radio (FPOS0003) | the adapter unregistered, the radio marked gone (beacons, scans, timers and deferred calls cancelled) | nothing (the radio and the medium are the kernel's; the next start takes the same radio back) | the wireless layer's test node |
| r8168, r8125 | as `rtl_remove_one`: rings stopped, chip quiet, timers and deferred calls cancelled, interrupt disconnected (r8125: the PHY patch's answer waited for) | the adapter detached, rings, counters, mapping, the PHY patch | |
| i6300esb | the watchdog unregistered (`UnregisterWatchdog`, as `esb_remove`'s `watchdog_unregister_device`) | the registers' mapping | |
| iommu-self-test (edu) | the test's thread waited for (it frees its buffers, canary page and fault handler and unfences when it ends, also on a failure) | the registers' mapping; a start runs the test again | |
| gpio-sim (FPOS0002) | the controller unregistered (refused while a line is connected) | the pins | |
| tpm_crb, tpm_tis | `UnregisterTpmChip` (as `tpm_chip_unregister`: the character device and the RNG gone) | the chip's mappings and records | stopped before this pass |
| mei_me | `mei_me_remove`: power handler dropped, `mei_stop`, interrupts off and disconnected, workers ended, the character device removed | the card | stopped before this pass |
| rtsx_usb, memstick | per USB interface (`SetUsbInterfaceDriverStop`), the Memory Stick slot stopped (`StopMsSlot`) | the slot and the reader | stopped before this pass |
| wmi, asus-wmi, acer-wmi, intel-vbtn, soc-button-array, acpi-fan, int3400, int3403, proc_thermal | as their Linux removes: notify handlers removed, input devices and cooling devices unregistered | their records | stopped before this pass; acpi-fan and intel-vbtn in the rebind test |
| bochs | as `bochs_pci_remove`: the display held (class hold), the picture blanked through the VGA attribute controller (`bochs_hw_blank`) | the registers' mapping, the slot and its power handler | started again on the console's node it takes the console's display back in the mode the device has |
| virtio-gpu | as `virtio_gpu_remove`: the queues released (commands dropped, waiters woken), the graphics device unplugged, the cursor timers cancelled, the device reset | the resources, the queues and their pages, the mappings, the record (kept as the kernel's while a buffer is shared) | the display server sees its display go and come back |
| amdgpu | as `amdgpu_pci_remove` as far as the driver goes: refused while the bring-up thread runs; the backlight and the display audio's provider withdrawn, the KMS device unplugged (its shutdown commit shows the GOP's framebuffer on every pipe), the PSP's ring destroyed (`GFX_CTRL_CMD_ID_DESTROY_RINGS`) | the KMS record, the PSP state and secure OS file, DMCUB's ring mapping, the VRAM window, the registers, the BIOS copy, IP discovery | stage 3 (interrupts) is not written, so there is none to free; the secure OS keeps running; not run on hardware yet |
| intel-gpu (display 9 to 13) | as `i915_driver_remove`: refused while the GT start runs; the Gen9 LP backlight and the display audio's provider withdrawn; the unplug's shutdown commit puts every pipe's plane 1 back on the firmware's framebuffer (a divergence: the pipes stay lit, as `intel.modeset=off` could not light them again); engines waited for, schedulers finished (`FinishGraphicsScheduler`), RC6/RPS off; the hotplug, power-well and GT worker threads ended; the interrupt disconnected | the engines' kernel contexts, status pages, indirect batches and default images, the GGTT's mapping and scratch page, the registers' mapping, the record | `DriverFlagScansOutAfterStop`: the fence leaves bus mastering and the IOMMU on, as the display engine still reads the firmware's framebuffer; started again when the console's display waits for it; a pipe the firmware scaled shows its framebuffer unscaled at the top left; not run on hardware yet |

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
- **rtc-cmos, hpet:** the kernel's clock and timers (Hal) use them
  directly; their nodes only name them.
- **pci-link:** the links are routed once for every PCI interrupt line
  and the lines connected through them stay.
- **The console's UART** (serial8250 or pl011 on that node): the
  kernel's log and `/dev/serial0`.
- **usb4-nhi while a PCIe tunnel is up and the firmware names no port
  of it** (`NodeStopRefusal`): the functions behind the tunnel are not
  in the plan, so they would only stop as the tunnel's link goes down
  under them.
- **Boot-set suppliers**, which the kernel itself uses from boot to
  shutdown, from no node that could be stopped first: bcm2835-mbox
  (the firmware's mailbox: clocks, the board's power, the display ask
  it at any time), the kernel's own platform nodes (gic, arch-timer,
  psci, rtc-pl031: the HAL's), pci-host-generic (Io.Pci enumerated its
  functions at boot and nothing scans an ECAM host again), and the
  firmware's interface and clocks (raspberrypi-firmware,
  raspberrypi-clk).
- No Realtek card reader driver exists yet.

### PCI hot plug removal

A port's link going down, or its slot's attention button (QEMU's
`device_del`), removes what is below it as Linux's
`pci_stop_and_remove_bus_device` does: the drivers of the functions
below stop first, the topmost first, each with its children and
consumers (`StopNodesGoingAway`, as an unbind: class devices fail),
then the functions are marked gone and their nodes removed. After the
attention button (`pciehp_disable_slot`) the drivers stop while the
hardware is still there and the slot is powered off after; after a
link down (a surprise removal, a USB4 tunnel taken down) the functions
are marked gone first, so their drivers do not wait on the hardware. A
driver that cannot stop is left with registers that read as all ones.
A removal while an action runs waits for it at most three seconds (the
action may be waiting for the caller: a USB4 host interface's stop ends
its tunnels from its domain thread), else leaves the drivers. The disk
of a removed drive stays, failing every transfer, as after an unbind:
block devices are never taken away.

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
  the fixed power button, a processor and cros-ec-lpc too; rtc-cmos,
  hpet and the console's COM port refused with their reasons; a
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
- The rebind test's later parts (`scripts/driver_rebind_groups.py`,
  `DRIVERS=wireless,platform,pci`, the SSDT
  `tools/DriverRebindTest/rebind-devices.asl` compiled with iasl):
  `wireless` connects wlan0 (the simulated radio's node) to wifisim's
  WPA2 access point and pings its router after each of restart,
  rebind, unbind (the adapter failed, connect refused) and bind, then
  3 cycles with 0 leaks; `platform` (with `driver.test=gpio`) does the
  same for gpio-sim, acpi-fan and intel-vbtn; `pci` for QEMU's
  i6300esb. `display` (bochs as the console's display, a second
  `virtio-gpu-pci` at 1024x768): bochs restarted, rebound, unbound and
  bound with the console checked by screendump (text shown, black
  while unbound, "its driver is back"); then with the display server
  running (classic theme, a `wintest` window on each display) bochs
  and virtio-gpu each restarted, rebound, unbound and bound, the
  desktop and window pixels checked by screendump, the server alive
  and logging its display back; each cycled 3 times with 0 leaks. The real Wi-Fi chips, TPM (no swtpm on the host), MEI,
  rtsx_usb, the r8168/r8125 and the GPUs are not in QEMU.
- `make wireless-test` (host) and `make wireless-qemu-test` (QEMU,
  wifisim) were run after the wireless drivers' stops: their running
  paths are unchanged.
- `make device-manager-test`: the Device Manager's actions (`--act`).
- `make device-nodes-qemu-test`: an NVMe drive hot plugged into a root
  port and taken away again (`device_del`, the attention button): its
  driver stops before the slot is powered off, its disk fails from
  then, and the ledger finds nothing left.
- `make arm64-native-test`, case dt-stop: device actions through the
  TCP debug shell's `device` command (`Kernel.DebugShellDevices`) on
  QEMU's virt machine: the platform bus restarted and an AC'97 card
  behind the tree's ECAM host restarted and cycled, each with nothing
  left; the fixed clock's plan refused for a consumer; the console's
  PL011, the GIC, PSCI and the ECAM host refused with their reasons.
  The Pi 5's drivers (RP1, its peripherals, brcm-pcie, HDMI audio, the
  watchdog) are built but run only on the board.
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
- **A stop and the start after it must be followed one by one.** The
  ACPI power and platform threads first noted "the list changed" as a
  flag: a restart whose stop and start both came before the thread
  woke looked like no change (the zone never left the policy, the lid
  never went). Each hook now counts its change and waits (3 s at most)
  until the thread has followed it.
- **A freed device object's address comes back.** The disk statistics
  filter skipped a disk whose new storage device had the old one's
  address, which the heap gives the next driver often: it is moved on
  every return now.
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
  switch to the kernel before they say so. Most drivers' threads (about
  60: NVMe's recovery thread, xHCI's, the wireless workers, virtio's)
  signal and return, and NVMe's recovery thread was once reported
  "still running" after a recovery's removal (it had signalled
  `RecoveryEnded` and not yet returned). The check after removal now
  waits for them itself: `CheckRemovedOwner` first gives the owner's
  threads up to 1000 ms (`ThreadEndWaitMilliseconds`) to return from
  their routines (`AwaitOwnerThreadsEnd`, each thread's `ExitEvent`,
  as Linux's `kthread_stop` waits for the exit), and the scan counts a
  thread whose routine has returned as ended. One still in its routine
  after the wait is reported as before.
- **Child nodes are made again, with new Ids.** Device nodes are never
  freed; an I2C controller's restart removes its devices' nodes and
  makes new ones, so records keyed by node Id (input class devices,
  power handlers) are dropped with the old node and the touchpad is
  found again by name.
- **Our USB4 start resets the host router**, so the tunnels Linux keeps
  across `tb_stop` (PCIe, USB3, active DisplayPort) are taken down
  here, in order, rather than cut by the next start.
- **Some interrupt controllers could not give a vector back.** The Pi
  5's MIP handed vectors out in sequence; it keeps a map of the taken
  ones now, PCI message controllers have a disconnect, and RP1 gives
  its vectors back when it stops. RP1's sources had no disconnect
  either (`DisconnectRp1Interrupt`, for dwc3, GEM and the UARTs: a
  peripheral's restart keeps its source's vector).
- **A thread object outlives its thread.** A driver thread that ended
  just before its node's removal was checked left its 4 KiB object
  counted as the node's until the reaper dropped it: the intermittent
  "4 KiB left" after NVMe and AHCI rebinds. Thread objects are the
  kernel's; the thread still works for its creator's node.
- **QEMU's hot unplug needs the attention button.** `device_del` on a
  PCI Express slot presses the button and waits for the slot's power
  to go off; the kernel did nothing with it, so nothing was ever
  removed.
- **A new object can have the old one's address.** The disk
  statistics filter decided it was still attached when the disk's new
  storage device had its old pointer: a restarted SD host's device
  object was made where the old one was freed, so the filter was left
  out of the new stack and stopped counting. It moves on every return
  now.
- **Two units, one name.** `PlatformDeviceOfNode` is in
  Io.AcpiPlatformDrivers and Io.DeviceTreeBus; the serial driver had
  both, and the ACPI one won, so a device tree UART's refusal and stop
  never saw their device (the console's PL011 restarted). The device
  tree calls name their unit now.
- **Nodes made again must keep their consumers.** RP1's peripherals'
  nodes are removed and made again with RP1; a node outside RP1 that
  links to one (a GPIO line, a clock) would wait for the removed node
  for ever, so the new node takes the old one's links.
- **Failed bring-ups leaked.** GEM's and GENET's probes left their
  mappings and DMA pages behind on every failure path; the stop work
  gave them one routine that frees what was taken.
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
- **An 802.11 adapter is the layer's, not its driver's.** As with the
  network adapter, the record, its wlanN, BSS table, queues and event
  queue are made as the kernel; `UnregisterWirelessAdapter`
  (`Wireless.AdapterRemoval`, in `ieee80211_unregister_hw`'s order:
  the access point stopped, the station disconnected with reason 3,
  the scan aborted, queued frames purged, the radio switch
  unregistered) leaves it detached with refusing stubs, and the same
  node's next registration takes it back. Calls into the driver made
  without the wireless lock (statistics, capture) are counted and
  waited for, so a running adapter behaves as before.
- **A bring-up waiting for its firmware must be withdrawn.** Before the
  system volume is mounted a firmware request is held; a stop then
  withdraws it (`WithdrawFirmwareRequests`) instead of waiting for an
  answer that would come after the driver is gone. A request being
  answered is waited for (each Wi-Fi driver's `BringUpEnded`).
- **Threads end as the kernel's.** A bring-up or worker thread switches
  to the kernel's ledger owner before it signals that it ended, so the
  ledger does not count its last allocations against the node.
- **`UnregisterWatchdog` never matched.** It compared
  `@Device.Routines.Pet` with the old record's: in objfpc mode that is
  each field's own address, so a watchdog could never be unregistered
  and the next start was declined ("another watchdog is in use"). The
  routines' values are compared now (found by the i6300esb's restart).
- **Shared threads started by a driver are the kernel's.** The ACPI
  notify thread was created by the first driver installing a notify
  handler, as that node: intel-vbtn's removal left "1 thread". It is
  made as the kernel now (`Io.AcpiDeviceNotify`).
- **A graphics device's properties are records of their own.** The
  first virtio-gpu restart left 25 records: the unplug freed the KMS
  objects' ids but not the standard properties (`NewProperty`), one
  record each.
- **A console-only driver must be startable again.** Intel's start
  declined outside the console step ("only takes the firmware's
  console over"); it is now started again when the console's display
  waits for its driver (`ConsoleDisplayAwaitsDriver`), as bochs's.
