# Device nodes and the device manager (kernel)

<!-- summary: what migration phase 1's PCI step built: device nodes, driver descriptions and their match tables, ranking, kernel services and suppliers as the start order, the console step, PCI hot plug through the device manager, driver.disable=, the [devices] list, /dev/devices and the devices command, the host test -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

The design is [driver-framework.md](driver-framework.md) ("The device
model"; its "Status" says how far the migration is). This note
describes what exists: the core every bus uses, and the PCI bus on it.
USB, ACPI, I2C and the device tree still find their devices the old
way (each driver scanning, called from `Io.Startup`).

### The units

| Unit | What it holds |
|---|---|
| `Io.DeviceMatching` | match table entries (`TDeviceMatch`: vendor, device or a range, subsystem, class under a mask, a rank, the driver's data), their ranks, the rule and identifier texts, candidate ordering. Plain Pascal (host test) |
| `Io.DeviceStartPlanning` | which node starts next, what one waits for, the cycle check of links. Plain Pascal (host test) |
| `Io.DeviceNodes` | `TDeviceNode` and `TDriverDescription`, the node list and tree under the tree lock, states with their history, properties, resources |
| `Io.DeviceEvents` | the timeline (the last 256 events of the boot) and each open's event queue |
| `Io.DeviceManager` | registration, `driver.disable=`, offering nodes, binding, links, services, the `[devices]` list |
| `Io.BuiltinDrivers` | the registration list of the drivers in the image, in start order |
| `Io.PciBus`, `Io.PciClassNames` | the PCI bus's nodes: location, name, identifiers, properties, resources, ACPI companions and `_DEP` |
| `Io.DeviceQueries`, `Io.DevicesDevice` | `/dev/devices` |
| `Drivers.PciBridge` | the driver of PCI bridges and PCI Express ports (it does nothing yet) |
| `Drivers.FirmwareConsole` | the firmware's framebuffer and the console step's state, for the display drivers |

### Nodes

A node has an identifier that is never reused in a boot (the root,
"This computer", is 1), a parent, a bus, a location
(`0000:00:1f.2`; a root bus `pci0000:00`) and a name from its class.
Its identifiers are the modalias-like texts rules print as
(`pci:v8086d2922sv1AF4sd1100`, `pci:v8086d2922`, `pci:c010601`,
`pci:c0106`). Properties: `pci.segment`, `.bus`, `.device`,
`.function`, `.revision`, `.multifunction`, `.capabilities`,
`.express-type`, `.hot-plug-port`, `.secondary-bus`, `hot-plugged`,
`external-facing`, `acpi.path`. Resources: the BARs with the sizes
measured at start (`Io.PciSizes`; a hot plugged function's are read
when it arrives), the expansion ROM, the interrupt pin and line, how
many MSI and MSI-X vectors it can have, and its DMA group and domain
kind (read when asked: the IOMMU starts after the nodes are made).
Physical addresses are shown to root only; others see sizes.

Nodes are never freed: a removed one keeps its record in state
`Removed`, and a device that comes back is a new node with a new
identifier.

**States.** `Found` (made, not started), `Waiting` (with what for),
`Starting`, `Started`, `Failed` (the driver's reason), `Disabled`
(its only drivers are disabled), `NoDriver` (none matches, or all
declined), `Removed`. Every state change is in the node's history
(the last 8) and posted as an event; the log has the `[devices]` list
after boot (below).

### Drivers and matching

A driver is a `TDriverDescription` (name, bus, match table, the
kernel service it needs, `StartDevice`, optional `ProbeDevice`, flags)
registered by `Io.BuiltinDrivers.RegisterBuiltinDrivers` before any
bus makes nodes. `RegisterPciDriver` fills one in for a PCI driver.

Matching follows the design's "Matching and ranking": every driver
whose table has an entry that applies is a candidate with that
entry's rank (subsystem 5, vendor and device 4, compatible 3, class
2, generic fallback 1; the user's choice 6, not settable yet), and
the best that is not disabled is chosen: rank, then the probe score,
then registration order. `StartDevice` answers:

- **Ok**: the node is started; its driver's bound count goes up.
- **Declined**: not a device this driver drives after all (a model it
  doesn't know, an option leaving it alone, `usb4=off`, `iwl.disable`,
  the graphics options): the next candidate is tried in the next
  round; with none left the node has no driver, `ALL-DECLINED` with
  the reason.
- **Failed**: the node is failed with the driver's reason
  (`SetNodeReason`).

A driver that finishes later on a thread of its own (the USB4 host
interface) marks its node failed with `MarkDeviceNodeFailed` when the
bring-up does not work after all.

**`driver.disable=NAME[,NAME...]`** disables drivers by their names
(`devices drivers` lists them): their candidates never win; a node
whose only candidates are disabled is `Disabled`, with the driver
named in its reason.

### The start order

Two things replace the hand-written sequence `Io.Startup` had:

- **Kernel services.** A driver needs one part of the kernel running
  before it may start a device: `DeviceServiceBuses` (bridges, the
  6300ESB watchdog, RP1, the IOMMU self test), `DeviceServiceIoSystem`
  (block devices, the 802.11 layer, the USB class drivers: almost
  every driver) or `DeviceServiceDisplays` (graphics). `Io.Startup` and
  `Drivers.Displays` mark each running (`MarkDeviceServiceReady`), and
  that binds what waited for it. A node whose service does not run
  waits with `KERNEL-SERVICE`.
- **Suppliers.** A node's parent is always its supplier (a function
  waits for the bridge it is behind); its links add more. Unresolved
  links (a firmware object that is no node yet) and links that would
  close a cycle are recorded and not waited on.

Among the nodes that may start, the earliest **registered** driver's
start first, then the lowest node identifier. `Io.BuiltinDrivers`'s
list is therefore the old call order, and names stay what they were:
AHCI's disks before virtio-blk's on x86-64 (the other way on AArch64),
NVMe after them, HD Audio before AC'97 before the ACP's microphones,
eth0 for virtio-net then e1000, RTL8139, RTL8168, RTL8125, wlan0 for
the first Wi-Fi card, SD hosts last among the disks.

At boot:

1. `InitializeBuses`: the device manager, the drivers, `/dev/devices`;
   PCI is enumerated, then `CreatePciDeviceNodes` makes the nodes
   (bridges first, so a function finds its parent).
2. `StartBusDrivers` (after the IOMMU on x86-64): the bus service runs.
3. `InitializeIoSystem`: what PCI drivers need first (the 802.11
   thread, the USB hub and class drivers, the GPIO and ACPI I2C
   controllers), `AttachPciFirmwareCompanions` (the namespace is loaded
   now), then the I/O service runs: the PCI drivers start in their
   order. The platform parts follow (HDMI audio, GENET, Cadence GEM,
   the simulated radio, I2C HID, platform xHCI and SDHCI), then USB4.
4. `InitializeDisplays`: the console step, the firmware display if no
   driver took the console, then the display service.
5. `WriteDeviceList(DeviceBusPci)`: one `[devices]` line per PCI node
   with its state and driver, and the reason for every node without a
   working driver, then the counts.

**The console step.** The display that shows the boot is chosen before
the display service runs: `Drivers.Displays` starts (with
`StartDeviceNodeNow`, whatever the service) the node whose memory
holds the firmware's framebuffer if its driver has
`DriverFlagFirmwareConsole` (Bochs), else the first node whose driver
has `DriverFlagConsoleOnly` (Intel's, which takes the firmware's pipes
over and declines every other node). A driver started then says it
took the console (`MarkConsoleTaken`); without one the firmware's
framebuffer is registered as it is.

### PCI hot plug

What a USB4 tunnel brings below a hot plug port
(`Io.PciHotplug.RescanPciHotplugPorts`, serialized by a mutex: the
connection manager's threads and `/dev/devices` may ask at once) gets
nodes (`CreatePciDeviceNodes(True)`, marked `hot-plugged`), and the
device manager binds them as at boot: NVMe, xHCI, a dock's network
card, any driver with a matching rule, instead of the two arrival
handlers it had before. A function left without memory is held
(`Failed`, `NO-RESOURCES`). Functions that went away with their link
are marked removed (`MarkRemovedPciNodes`); their drivers still have
no stop path (phase 3).

### /dev/devices

The kernel side of Device Manager M2
([driver-framework-device-manager.md](driver-framework-device-manager.md),
"Kernel: the devices device"), records in `shared/Abi.Devices.inc`.
Anyone may open it; control requests (with a record in and out):

| Code | Request | Answer |
|---|---|---|
| 800 | `ControlDevicesGetSnapshotInfo` | ABI version, generation, node and driver counts, last event |
| 801 | `ControlDevicesListNodes` | 64 node summaries after `AfterNode`, of one parent or all, `More` |
| 802 | `ControlDevicesDescribeNode` | one part: identity, identifiers, properties, binding (rule, rank, every candidate's outcome and text), resources, dependencies (both directions), history |
| 803 | `ControlDevicesListDrivers` | 32 drivers after `AfterIndex` with their bus, flags, bound count and rule count |
| 804 | `ControlDevicesDescribeDriver` | a driver's rules (the first 32) with their ranks |
| 805 | `ControlDevicesReadEvents` | the timeline after a sequence number (`Lost`: what fell out of the ring) |
| 806 | `ControlDevicesSetEventFilter` | this open's filter: a mask of event kinds, a subtree |
| 807 | `ControlDevicesRescan` | root only: the hot plug ports scanned again; the functions that arrived |

Every answer carries the generation it was read at. Each open has an
event queue of 128 records, ready (for `CallWaitForHandles`) while it
holds events and read with `read()`; one that overflows gets one
`EventsLost` record. Nodes posted: added, removed, bound, unbound,
start failed, waiting began and ended.

libdevices reads it (`Devices.Manager*`: the nodes laid over the
hardware data's tree, [driver-framework-device-manager.md](driver-framework-device-manager.md),
"M2, library and programs"), and the `devices` command prints it:
`devices tree` (each node's mark, identifier, number, driver, and the
status code and reason of what is not working), `info`, `show DEVICE`
(by identifier, number or `8086:2922`), `why DEVICE`, `problems`,
`drivers`, `driver NAME`, `timeline [DEVICE]`, `events [-t SECONDS]`
(the open's queue followed; `watch` without an end) and `rescan`
(root). The `devquery` command it replaced is gone.

### Tests

- `make device-nodes-test` (host): rules and their ranks, ranking
  (user choice, subsystem, vendor and device, compatible, class,
  fallback; a disabled driver never wins), declined and failed
  candidates passed over, the start order (registration, then node),
  services, every kind of supplier wait, optional suppliers, a chain of
  bridges, and the cycle check (a cycle, a self link, two devices
  naming each other, a chain deeper than the limit).
- The core QEMU test's log has the `[devices]` list.
- `make device-nodes-qemu-test` (QEMU, `scripts/test-device-nodes.py`):
  the `[devices]` list, an RTL8139 under `driver.disable=rtl8139`
  shown disabled with its driver named, `devices tree`, `drivers`,
  `show` (a node's binding and resources; the RTL8139's status code and
  reason), `why`, `problems`, `info` and `timeline`, and an NVMe drive
  added to an empty
  `pcie-root-port` through QEMU's monitor (`device_add`; QEMU's ACPI
  hot plug of bridges turned off with
  `-global ICH9-LPC.acpi-pci-hotplug-with-bridge-support=off`, so the
  port's own slot is what the kernel scans): `devices rescan` powers
  the slot (its power controller holds the card off until then, as on
  a PC), the drive gets a node and nvme, its disk appears in /dev,
  `devices events` (following the event stream) prints `added` and
  `bound nvme`, and the generation goes up. There is no hot plug
  interrupt yet: the slot is looked at on a rescan (`devices rescan`,
  the USB4 connection manager).

### Not done yet

- The other buses (USB interfaces, ACPI devices, I2C children, the
  device tree): their drivers still scan.
- Stop and remove: no driver has `StopDevice` or `RemoveDevice`
  (phase 3); removed nodes keep their driver's state.
- The user's choice of driver (`DeviceRankUserChoice`) has no way to
  be set; the actions besides rescan (bind, unbind, restart, enable)
  are phase 3's.
- Adding records to the system call ABI changes the C library's
  headers, and with them every C port's fingerprint: the next ports
  build after such a change builds all of them again.
