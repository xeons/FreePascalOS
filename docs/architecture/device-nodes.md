# Device nodes and the device manager (kernel)

<!-- summary: what migration phase 1's PCI, USB, ACPI, I2C and device tree steps built: device nodes, driver descriptions and their match tables, ranking, kernel services and suppliers as the start order, the console step, PCI hot plug through the device manager, USB devices and interfaces as nodes with Linux's usb_device_id rules, unplug, ACPI devices as nodes with Linux's acpi_device_id and PRP0001 rules and _DEP links, I2C devices below their controllers, device tree nodes with of_match_device matching and fw_devlink's links, driver.disable=, the [devices] list, /dev/devices and devices, the tests -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

The design is [driver-framework.md](driver-framework.md) ("The device
model"; [driver-framework-status.md](driver-framework-status.md) says how
far the migration is). This note
describes what exists: the core every bus uses, and the PCI, USB,
ACPI, I2C and device tree buses on it.
Stopping, removing and starting a node's driver again (unbind, bind,
rebind, restart; system sleep in node order) is phase 3's:
[stop-and-start.md](stop-and-start.md).

### The units

| Unit | What it holds |
|---|---|
| `Io.DeviceMatching` | match table entries (`TDeviceMatch`: vendor, device or a range, subsystem, class under a mask; USB's fields; a rank, the driver's data), their ranks, the rule and identifier texts, candidate ordering. Plain Pascal (host test) |
| `Io.UsbMatching` | USB entries (Linux's `usb_device_id`), whether one applies, a table's rule, the `usb:` texts. Plain Pascal (host test) |
| `Io.DeviceStartPlanning` | which node starts next, what one waits for, the cycle check of links. Plain Pascal (host test) |
| `Io.DeviceNodes` | `TDeviceNode` and `TDriverDescription`, the node list and tree under the tree lock, states with their history, properties, resources |
| `Io.DeviceEvents` | the timeline (the last 256 events of the boot) and each open's event queue |
| `Io.DeviceManager` | registration, `driver.disable=`, offering nodes, binding, links, services, the `[devices]` list |
| `Io.BuiltinDrivers` | the registration list of the drivers in the image, in start order |
| `Io.PciBus`, `Io.PciClassNames` | the PCI bus's nodes: location, name, identifiers, properties, resources, ACPI companions (the root buses' root bridges too) |
| `Io.DeviceQueries`, `Io.DevicesDevice` | `/dev/devices` |
| `Drivers.PciBridge` | the drivers of PCI bridges and PCI Express ports, and of ISA (LPC) bridges, the parents of the namespace's legacy devices (they do nothing yet) |
| `Drivers.FirmwareConsole` | the firmware's framebuffer and the console step's state, for the display drivers |
| `Drivers.UsbBus` | the USB bus's nodes (devices and interfaces) and the generic device driver `usb` |
| `Drivers.UsbInterfaces` | USB interface drivers' registration and start (their probes), starting a configured device's nodes, claimed interfaces |
| `Io.AcpiMatching` | ACPI and I2C identities and table entries (ids, classes, compatible strings, I2C names), Linux's match order, the `acpi:`, `dt:` and `i2c:` texts, Linux's `_DEP` treatment. Plain Pascal (host test) |
| `Io.AcpiBus`, `Io.AcpiNodeDescription`, `Io.AcpiLinks`, `Io.AcpiDeviceNames` | the ACPI bus's nodes: parents, identity, properties, resources, `_DEP` and GPIO links, names |
| `Io.AcpiPlatformDrivers` | platform drivers (`TPlatformDriver`) as drivers of ACPI and I2C nodes |
| `Io.AcpiCoreDrivers` | the drivers of the devices the ACPI code drives itself (`ec`, `battery`, `ac`, `button`, `thermal`, `processor`...) and the devices each has |
| `Io.I2cBusNodes` | the I2C devices' nodes below their controller's |
| `Io.DeviceTreeMatching` | compatible rules and lists, Linux's `of_match_device` score, the `dt:` texts. Plain Pascal (host test) |
| `Io.DeviceTreePopulation` | which tree nodes are devices (`of_platform_populate`'s rules). Plain Pascal (host test) |
| `Firmware.DeviceTreeSuppliers` | the suppliers a node's properties name (fw_devlink's `of_supplier_bindings`). Plain Pascal (host test) |
| `Io.DeviceTreeLinks` | a node's links from its suppliers (the device at or above each, deduplicated). Plain Pascal (host test) |
| `Io.DeviceTreeBus` | the device tree's nodes: location, name, identifiers, properties, resources, links; the children a driver populates |
| `Io.DeviceTreeDrivers` | registering a device tree driver, starting a node with a platform probe |
| `Io.SubFunctionMatching` | function sub-nodes' identity (`TSubFunctionIdentity`: a function's name, an HD Audio codec's ids), `sub:` and `hdaudio:` rules, their ranks and texts. Plain Pascal (host test) |
| `Io.SubFunctions` | making a driver's function sub-nodes, detaching them across its restart and giving them back, removing them with it |
| `Io.CompositeAssembly` | a composite's readiness, the search for its parts, what it waits for. Plain Pascal (host test) |
| `Io.DeviceComposites` | composite descriptions and nodes, their parts and part links, the worker that assembles them |
| `Drivers.DeviceTreePlatform` | the drivers of the parts the kernel runs itself (GIC, timer, PSCI, PL031, simple buses, fixed clocks, the ECAM host, the Pi 5's reset and MSI controllers, the firmware and its clocks) |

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
identifier. The list has room for 4096 (a USB device plugged in makes
a node and one per interface each time).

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
the best that is not disabled is chosen: rank, then the number of
conditions the rule sets (more win at the same rank:
`MatchConditionCount`, each identifier field named, a class under its
mask one a byte, a driver index entry's property condition one more),
then the probe score, then registration order. `StartDevice` answers:

- **Ok**: the node is started; its driver's bound count goes up.
- **Declined**: not a device this driver drives after all (a model it
  doesn't know, an option leaving it alone, `usb4=off`, `iwl.disable`,
  the graphics options): the next candidate is tried in the next
  round; with none left the node has no driver, `ALL-DECLINED` with
  the reason.
- **Failed**: the node is failed with the driver's reason
  (`SetNodeReason`).

A node no driver matches is `NO-MATCH`, unless the kernel drives the
hardware itself and, as on Linux, no driver binds it
(`Io.KernelHandledDevices`): the 8259 pair (`PNP0000`, `PNP0001`) and
the 8254 timer (`PNP0100`) are `DEVICE-NO-DRIVER/KERNEL-HANDLED`, the
reason saying which part of the kernel has them.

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
  close a cycle are recorded and not waited on. A weak link
  (`DeviceLinkWeak`: an ACPI `_DEP` Linux only orders enumeration by, a
  GPIO line) holds its consumer only while the supplier is pending and
  may start now itself, so the supplier starts first when both are
  ready, and a supplier without a driver holds nobody.

Among the nodes that may start, the earliest **registered** driver's
start first, then the lowest node identifier. `Io.BuiltinDrivers`'s
list is therefore the old call order, and names stay what they were:
AHCI's disks before virtio-blk's on x86-64 (the other way on AArch64),
NVMe after them, HD Audio before AC'97 before the ACP's microphones,
eth0 for virtio-net then e1000, RTL8139, RTL8168, RTL8125, wlan0 for
the first Wi-Fi card, SD hosts last among the disks.

At boot:

1. `InitializeBuses`: the device manager, the drivers, `/dev/devices`;
   ECAM PCI is enumerated; the device tree's nodes are made
   (`CreateDeviceTreeNodes`) and the platform service runs: the
   watchdog, the kernel's own parts, the mailbox, the UARTs, the Pi
   5's PCIe hosts (which add their functions to PCI), DMA. Then
   `CreatePciDeviceNodes` makes the PCI nodes (bridges first, so a
   function finds its parent; a root bus below its host bridge's
   device tree node).
2. `StartBusDrivers` (after the IOMMU on x86-64): the bus service runs.
3. After the namespace is loaded, `CreateAcpiDeviceNodes`: the PCI
   companions, the ACPI nodes and their links; the buses' service's
   ACPI drivers bind (EC, batteries, buttons, thermal zones, serial
   ports, the Pi 4's mailbox...).
4. `InitializeIoSystem`: what the I/O system's drivers need first (the
   802.11 thread, the USB hub and class drivers), then the I/O service
   runs: the ACPI GPIO and I2C controllers (their I2C devices' nodes
   made as each bus registers), the PCI drivers in their order, HID
   over I2C, GENET, the ACPI xHCI and SD hosts, then the device tree's
   that need it (HDMI audio, the GEM, dwc3, sdhci-brcmstb). The
   simulated radio follows (and the old way's platform devices with no
   node, if any), then USB4.
5. `InitializeDisplays`: the console step, the firmware display if no
   driver took the console, then the display service.
6. `WriteDeviceList`: one `[devices]` line per device tree node with
   its state and driver, and the reason for every node without a
   working driver, then the counts; then the same for the PCI, USB,
   ACPI and I2C nodes.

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

### USB

A configured USB device gets a node, and each of its interfaces a node
below it (`Drivers.UsbBus`), as Linux has a `usb_device` with its
`usb_interface`s:

| | Device node | Interface node |
|---|---|---|
| Parent | its hub's device node; on a root port the xHCI function's node (the root for a platform controller, which has no node yet) | its device's node |
| Location | Linux's name: controller number, port path (`1-3.2`) | `1-3.2:1.0` (configuration 1, interface 0) |
| Name | `USB device`, `USB hub`, `USB composite device`, `USB device (<class>)` | `USB ` and the interface's kind (`USB HID boot keyboard`, `USB mass storage`) |
| Identifiers | `usb:v0627p0001d0000`, `usb:v0627p0001`, `usb:dc09dsc00dp03`, `usb:dc09` | the device's two, then `usb:ic03isc01ip01`, `usb:ic03isc01`, `usb:ic03`, the device class's two |
| Properties | `usb.vendor`, `.product`, `.release`, `.class`, `.subclass`, `.protocol`, `.controller`, `.root-port`, `.port-path`, `.depth`, `.route-string`, `.speed`, `.configuration`, `.interface-count` | `usb.interface`, `.interface-class`, `.interface-subclass`, `.interface-protocol`, `.settings`, `.endpoints`, `.hid-report-length` |

`/dev/devices`'s identifiers part gives a USB node's vendor and product
in the PCI vendor and device fields and its class triple (the
interface's on an interface node) in the class field.

**Matching** is Linux's `usb_device_id` (`Io.UsbMatching`): an entry
names any of vendor, product, a release range (bcdDevice, inclusive),
the device's class, subclass and protocol, the interface's class,
subclass, protocol and number, and each one named must be equal. An
entry naming an interface field never matches a device whose own class
is vendor specific (FFh) unless it also names the vendor
(`usb_match_one_id_intf`): an Xbox 360 pad's FFh/5Dh/01h interface is
taken by the game pad driver's vendor entries (xpad's list), not by an
interface rule alone. A device driver (`DriverFlagUsbDevice`, Linux's
`usb_device_driver`: only the generic `usb`) binds devices' nodes; an
interface driver (`usb_driver`: every other) binds interfaces' nodes
only, its device fields tested against the interface's device (the
hub driver's `usb:dc09` takes a hub's interface). A driver's rule is
the **first** entry of its table that applies (`usb_match_id`), not the
best ranked one as for PCI: tables put their special cases first, as
Linux's do. Ranks are the framework's: vendor and product name a device
(4), anything else a class (2), the generic device driver the
generic fallback (1). Among equal ranks the earlier registered driver
is tried first; a probe that declines passes the interface on.

| Driver | Rules (in order) |
|---|---|
| `usb` (device driver) | every device (generic fallback) |
| `hub` | `usb:dc09`, `usb:ic09` (hub_id_table without its quirk entries) |
| `usb-storage` | `usb:ic08isc06ip50` (SCSI over bulk-only; other transports and unusual_devs.h not driven) |
| `gamepad-vendor` | xpad's vendors' `usb:vVVVVicFFisc5Dip01` and `ip81` (Xbox 360), `usb:vVVVVicFFisc47ipD0` (Xbox One), Sony's pads by product (`usb:v054CpPPPPic03`); dual mode: in user mode (the default) the probe binds the interface to a relay running the package ([U1 as built](driver-framework-user-mode-u1.md)) |
| `gamepad` | `usb:ic03` (HID game controllers; the probe reads the report descriptor and declines what is no game controller) |
| `qmk-backlight` | `usb:v32ACic03` (the Framework modules' raw HID interface); dual mode, in user mode by default |
| `hid` | `usb:ic03` (hid_usb_ids) |
| `audio` | `usb:ic01isc01` (audio control; streaming claimed with it) |
| `bluetooth` | `usb:v8087p0A5A` (left alone), `usb:dcE0dsc01dp01`, `usb:icE0isc01ip01` (btusb's; the Intel quirks stay the probe's) |
| `video` | `usb:ic0Eisc01` (video control; streaming claimed with it; Linux names protocols 0 and 1 only) |

They register in `Io.Startup` with their frameworks, before the I/O
service runs (so before any controller starts): `usb`, then hub,
usb-storage, gamepad, qmk-backlight, hid, audio, bluetooth, video, the
old probe order (gamepad before hid: a game pad's X and Y are no
pointer).

**Binding.** A USB device is set up by the thread that found it: the
xHCI driver's start at boot (the controller's node is starting then),
the port watcher after (holding the controller's port lock), which is
also where hubs' ports are handled and devices taken away. Its nodes
are started there too, never by another thread's `BindDevices`: the
USB code holds binding (`AcquireDeviceBinding`) from making the nodes
until each was tried, and starts them with `StartBusChildNow`, which
tries a node's candidates in order at once, counting a parent that is
starting as started (Linux probes a device as it is added, inside its
parent's probe). The device's node is started first (the generic
driver: the configuration is chosen already), then each interface's in
order. An interface driver's start is its probe
(`TUsbClassProbe`, kept in the description's `BusRoutine`), handed the
node's device and interface. A driver may claim another interface of
its function from its probe (`UsbClaimInterface`: audio and video their
streaming interface, Bluetooth its SCO interface); that interface is
not started on its own, and its node is bound to the claiming driver
afterwards (`BindClaimedDeviceNode`, Linux's
`usb_driver_claim_interface`). The per-interface log line follows as
before.

**Unplug.** When a device is taken away (unplugged, its hub or its
controller gone, a failure, not set up again after waking), the order
stays what it was, with the nodes last: the devices behind a hub first,
then its transfers fail, its slot is disabled, its class drivers'
removal handlers run (they are what phase 3's `SurpriseRemoved` will
be), then its interfaces' nodes and its own are removed
(`RemoveDeviceNode`: state `Removed`, the driver's bound count down, a
`removed` event each). The device's record keeps its nodes until then,
under the port lock, so `Drivers.UsbReport` (hardware data kinds 16
and 17) reads an interface's driver from its node while the device is
there. A device reset in place (`UsbResetDevice`) or set up again
after waking keeps its nodes. A device that comes back is new nodes.

**Stop** (phase 3, [stop-and-start.md](stop-and-start.md), "USB"):
an interface driver stops alone, its interface's endpoints closed
(`UsbDisableInterface`) with the device still configured. A
controller's or hub's stop takes its devices away keeping their nodes,
detached (`DetachUsbNodes`: no bus device, waiting with
`DEVICE-WAITING/BUS-DEVICE`); the start's enumeration gives a detached
node back to the device found at its place with its vendor and product
(`CreateUsbNodes`), and removes those left after the first full pass
(`RemoveDetachedUsbNodes`).

The `[devices]` list in the log has the USB nodes after the PCI ones.

### ACPI

Once the namespace is loaded (`Kernel.Startup`, after the buses'
service runs and before the threads that read batteries and thermal
zones start), `Io.AcpiBus.CreateAcpiDeviceNodes` makes the ACPI bus's
nodes, on a thread with a large stack (`_BBN` and `_DEP` may be
methods; the buses' service's drivers bind as the nodes are offered):

1. the PCI functions get their companions (the device whose `_ADR`
   names them), and each PCI root bus node the root bridge's (`PNP0A08`,
   `PNP0A03`, by `_SEG` and `_BBN`): Linux's PCI root scan handler, so a
   root bridge is no node of its own;
2. every device the namespace walk described (`Io.PlatformDevices`:
   each device whose `_STA` says present or functioning with a `_HID`,
   thermal zones as `LNXTHERM`, processor objects as `LNXCPU`) gets a
   node, but for root bridges, PCI functions' companions, and devices
   with an `I2cSerialBusV2`, SPI or UART resource: Linux's
   `acpi_device_enumeration_by_parent` leaves those to their bus's
   controller (I2C, below), except the ids it lists in
   `ignore_serial_bus_ids`;
3. the FADT's fixed power and sleep buttons are `LNXPWRBN` and
   `LNXSLPBN` nodes below the namespace's;
4. the links, then every node is offered and the ready ones bound.

| | ACPI node |
|---|---|
| Parent | the node of its nearest namespace ancestor that has one (an ACPI node; a PCI function whose companion the ancestor is: the EC, keyboard controller and COM ports are below the ISA bridge's node; a root bus), else `LNXSYSTM:00`, the namespace's own node (started as it is made) |
| Location | Linux's device name: the `_HID` and the instance in hex (`PNP0C0A:00`, `PNP0C0A:01`) |
| Name | what the id is (`Io.AcpiDeviceNames`: `Battery`, `Embedded controller`, `HID over I2C device`...), else `ACPI device` |
| Identifiers | in matching order: `acpi:` and the `_HID`, each `_CID`, the `_CLS` (`acpi:c010601`), then a PRP0001 device's `_DSD` compatible strings (`dt:bosch,bma250`) |
| Properties | `acpi.path`, `.hid`, `.uid`, `.status`, `.adr` (with an `_ADR`), `.class` (`_CLS`), `.power-resources` (`_PR0`'s paths, for phase 4a's runtime power), `.wake-gpe` (`_PRW`), then the `_DSD` device properties under their own names (integers, strings, a list's first) while there is room (32 properties a node) |
| Resources | memory ranges and I/O ports (consumers only), interrupts (`DeviceResourceInterrupt`, with level, active low, shared and ISA IRQ flags), GPIO lines (`DeviceResourceGpio`: first pin, count, interrupt and wake flags), I2C places (`DeviceResourceSerialBus`: address, speed, ten-bit) |

**Matching** is Linux's `__acpi_match_device` (`Io.AcpiMatching`): the
outer loop is the device's ids (the `_HID`, each `_CID`, then the
`_CLS` id), the inner the driver's table, so a driver listing a
device's `_HID` gets it by the `_HID` though its table names a `_CID`
first. Ids compare case and all. Reaching `PRP0001` ends the search: its
compatible strings are tried, each against the table's compatible
entries, case ignored (Linux's `of_match_table`), and nothing after it
is. A device `_STA` says is absent matches nothing. Ranks: a `_HID`
names the device (`vendor+device`), a `_CID` or a compatible string is
`compatible`, a class is `class`. Platform drivers
(`Io.AcpiPlatformDrivers`) keep their id lists: an id of four to eight
capitals and digits is an ACPI id, anything else a compatible string.

**Links** (`Io.AcpiLinks`), made with the nodes:

- `_DEP` as Linux's `acpi_scan_add_dep` treats it: a supplier among
  `acpi_ignore_dep_ids` (the PEP device `PNP0D80`, `INT33BD`,
  `LATT2021`) is left out; one among `acpi_honor_dep_ids` (camera PMICs
  `INT3472`, the IVSC, PCI interrupt links `PNP0C0F`, `ACPI0016`...) is
  an ordering link the consumer waits for; any other only orders
  enumeration (Linux's second pass), a **weak** ordering link
  (`DeviceLinkWeak`): it holds the consumer only while the supplier may
  start now (its node is pending and waits for nothing itself), never
  for a supplier with no driver. A PCI function's companion has no
  `_HID`, and Linux reads `_DEP` only of devices with one: its links are
  all weak.
- each `GpioInt` and `GpioIo` resource: an interrupt or GPIO link to the
  controller's node, weak (HID over I2C polls a device without its
  line).
- a firmware object that is no node: an unresolved link, recorded and
  not waited for.

**Drivers.** Every driver of ACPI devices registers a description with
Linux's ids:

| Driver | Ids | Service | What binding does |
|---|---|---|---|
| `ec` | `PNP0C09` | buses | the boot controller (connected from the ECDT or the namespace while it loaded, as Linux's boot EC; `Io.AcpiEmbeddedController`); another is declined |
| `battery` | `PNP0C0A`, `MSHW0146` | buses | `Io.AcpiPower` reads the batteries this driver has |
| `ac` | `ACPI0003` | buses | `Power.Platform`'s adapters |
| `button` | `PNP0C0C`, `LNXPWRBN`, `PNP0C0E`, `LNXSLPBN`, `PNP0C0D` | buses | the lid for `Power.Platform`; a control method button's Notify and the fixed buttons' events are taken only for buttons it has (`Io.AcpiEvents`) |
| `thermal` | `LNXTHERM` | buses | `Io.AcpiPower` registers the zones it has |
| `processor` | `ACPI0007`, `LNXCPU` | buses | `Io.AcpiPower` tells these processors the capabilities (`_OSC`, `_PDC`) |
| `acpi-lps0` | `PNP0D80` | buses | `Io.LowPowerStandby` |
| `amd-pmc` | `AMDI0005`-`AMDI000C`, `AMD0004`, `AMD0005` | buses | `Drivers.AmdPmc` |
| `cros-ec-lpc` | `GOOG0004`, `FRMWC004` | buses | `Power.Platform` starts the Framework EC when it has one |
| `i8042` | the keyboard and auxiliary ids of `i8042-acpipnpio.h` | buses | says the namespace has the controller probed before it |
| `rtc-cmos` | `PNP0B00`-`PNP0B02` | buses | |
| `hpet` | `PNP0103` | buses | (the timer is the HPET table's) |
| `pci-link`, `container`, `processor-container`, `system` | `PNP0C0F`; `ACPI0004`, `PNP0A05`, `PNP0A06`; `ACPI0010`; `PNP0C01`, `PNP0C02` | buses | what Linux's scan handlers and PNP system driver take: the devices below them start (a parent is a supplier), an honoured `_DEP` on an interrupt link is met |
| `serial8250`, `pl011` | `PNP0500`, `PNP0501`; `ARMH0011`, `ARMHB000` | buses | a port for `Drivers.SerialPortDiscovery` to number; the console's UART is bound, not a candidate (the kernel keeps it) |
| `videocore-mailbox` | `BCM2849` | buses | the Raspberry Pi 4's firmware mailbox, before the I/O system starts |
| `amd-gpio`, `intel-gpio` | `AMDI0030`, `AMD0030`; `INT34C5`, `INTC1055`, `INTC105E`, `INTC1083` | I/O system | the GPIO controllers, registered first among the I/O system's drivers |
| `designware-i2c` | `AMDI0010`, `AMD0010`, `AMDI0019` | I/O system | registers the bus (its devices' nodes, below); `AMDI0019` declined (the security processor's bus arbitration is not done) |
| `genet` | `BCM6E4E` | I/O system | after the PCI network cards |
| `xhci-platform`, `sdhci-platform` | `PNP0D10`, `PNP0D15`; `BRCME88C`, `BCM2847` | I/O system | registered with the PCI `xhci` and `sdhci` |

The device tree's halves of the same drivers (`bcm2835-mbox`,
`uart-pl011`, `serial-8250`, `dwc3`, `sdhci-brcmstb`) are its own
descriptions (below). The `[devices]` list has the ACPI nodes after the USB ones, their first
identifier in place of PCI's vendor and device:

    [devices] PNP0C0A:00 acpi:PNP0C0A Battery: started, battery
    [devices] PNP0C0A:00 acpi:PNP0C0A Battery: disabled (DEVICE-DISABLED/DRIVER-DISABLED: its driver is disabled (driver.disable=battery))

Hardware data kinds 18 (platform devices) and 19 (I2C devices) read the
driver from the device's node, as kinds 15 and 16 do.

Still the old way (`Io.AcpiPower`, `Firmware.*`): the processors'
`_CST` and `_PSS` are read from the first processor object found by the
walk; the backlight outputs are found by walking for `_BCL` (Linux's
ACPI video bus, `LNXVIDEO`, has no node here); the embedded controller
is connected while the namespace loads, before any node exists; the
PCI interrupt links are evaluated through `_PRT` by
`Io.InterruptRouting`. There is no WMI bus (`PNP0C14` is a node without
a driver), no TPM driver, and no SMBus controller driver.

### I2C

When a controller's driver registers its bus (`Io.I2cBuses.RegisterI2cBus`,
from its start: `designware-i2c` for an ACPI controller,
`intel-lpss-i2c` for a PCI function), every ACPI device whose first
`I2cSerialBusV2` names that controller gets a node of bus I2C below the
controller's node (`Io.I2cBusNodes`), as Linux's
`i2c_acpi_register_devices` makes an `i2c_client` for each (one per
device; further connections are `serial-multi-instantiate`'s, which
there is not). The nodes are offered from inside the controller's
start and start after it in the same round of binding.

| | I2C node |
|---|---|
| Parent | the controller's node (the ACPI node; the PCI function's for LPSS) |
| Location | `i2c-` and the client's name (`i2c-PNP0C50:00`) |
| Identity | the ACPI device's ids (as an ACPI node's) and the client name: a PRP0001 device's first compatible string after the vendor's comma (`bosch,bma250`: `bma250`), any other the ACPI device name (Linux's `acpi_set_modalias`), so `i2c_device_id` tables match only PRP0001 devices, as in Linux; identifier `i2c:bma250` |
| Properties | the ACPI ones, and `i2c.address`, `.speed`, `.ten-bit`, `.controller` |
| Links | its GPIO interrupt line, weak, to the GPIO controller |

Matching is Linux's `i2c_device_match`: the ACPI ids (and PRP0001's
compatible strings) first, then the client name against `i2c_device_id`
names (`I2cNameMatch`). `i2c-hid` binds `ACPI0C50` and `PNP0C50`
(`i2c_hid_acpi_match`), declining Linux's blacklist (`CHPN0001`,
`IDEA5002`); its start finds the bus and starts the device's thread.

### The device tree

After a native boot (the Raspberry Pi 5, QEMU's virt machine) the
device tree is a bus like PCI (`Io.DeviceTreeBus`), as Linux's OF
platform code makes it one.

**Which nodes.** What Linux's `of_platform_populate` makes platform
devices (`Io.DeviceTreePopulation`): the root's children with a
`compatible` (and `/firmware`'s), and the children of `simple-bus`,
`simple-mfd`, `isa` and `arm,amba-bus` nodes, on down; never a node
that is not enabled or is below one that is not. The nodes below a
device that is no such bus are its driver's to make
(`CreateDeviceTreeChildNodes`, Linux's drivers calling
`of_platform_populate` on their node): the Raspberry Pi firmware's
clocks below the firmware's node, and RP1's peripherals below RP1's
*PCI* node (the `rp1` tree node is that function's companion: its
path is the PCI node's firmware path, and RP1's interrupt controller,
which every peripheral names, is their parent, so no link). A UART's
Bluetooth chip or an I2C controller's devices are not nodes (their
platform devices are still in the hardware report).

**A node.** Location: its path (`/soc@107c000000/serial@7d001000`,
up to 63 characters: the Pi 5's RP1 paths need 50), so `devices show`
and Device Manager find it (`dt` + path, as the hardware data's
platform devices are named). Name: the node's name and its first
compatible string (`serial (arm,pl011-axi)`). Identifiers: its
compatible strings in order (`dt:arm,pl011-axi`, `dt:arm,pl011`,
`dt:arm,primecell`). Properties: `dt.phandle`, `dma-coherent`,
`pci.segment` (a PCI host). Resources: its memory ranges and
interrupts (with their trigger and polarity; one numbered by another
controller, as RP1's peripherals' are, marked local). Parent: the node
of the nearest tree node above it, else the root. A PCI root bus is
below its host bridge's node (`PlatformHostBridgeNode`), so RP1 sits
under `/axi/pcie@1000120000` and QEMU's functions under
`/pcie@10000000`.

**Matching** is Linux's `of_match_device`: a driver's table holds
compatible strings (`DeviceTreeCompatibleMatch`, rank 3); an entry's
score is the position of the string in the node's list (the first
best: `INT_MAX/2 - 4 * index`, `__of_device_is_compatible`), strings
compare without case; within a table the best score wins, the first
entry among equals; between drivers rank decides, then the conditions
(a compatible rule has one), then the score (a
driver matching a node's first string beats one matching its third),
then the probe score and registration order.

**Links** are fw_devlink's (`Firmware.DeviceTreeSuppliers`,
`Io.DeviceTreeLinks`, from `drivers/of/property.c`): every property is
offered to the bindings in Linux's order, and the first that takes it
is the only one: phandle lists with arguments (`clocks`,
`interconnects`, `iommus`, `iommu-map`, `mboxes`, `io-channels`,
`io-backends`, `dmas`, `power-domains`, `hwlocks`, `nvmem-cells`,
`phys`, `pwms`, `resets`, `msi-parent`, `pses`,
`access-controllers`), plain phandles (`extcon`, `wakeup-parent`,
`pinctrl-N`, `leds`, `backlight`, `panel`, `power-supplies`,
`mmc-pwrseq`, `*-supply`), GPIOs (`gpio`, `gpios` but not on a
`gpio-hog`, `*-gpio`, `*-gpios` but never `,nr-gpios`), `interrupts`
and `interrupts-extended` (each interrupt's controller after every
nexus's `interrupt-map`), `interrupt-map`'s parents, and the remote
endpoints of the node's ports. A list is read until an entry cannot be
(a hole, a dangling phandle, a target without its `#...-cells`). A
target counts only if it and every node above it is enabled, and the
supplier is the device of that node or of the nearest above it (a pin
configuration's pin controller, a clock output's controller). The
node itself and its ancestors are never its suppliers (a parent
already is); a device named several times is one link, of its first
kind. `iommus`, `iommu-map` and `dmas` are Linux's optional bindings:
optional links, not waited for (Linux waits only with
`fw_devlink=strict`). `post-init-providers` is ignored. A target with
no device (the `/clocks` fixed clocks on a board whose `/clocks` is no
bus) is an unresolved link with its path, not waited for (Linux drops
the link when the supplier's node was initialized without a device).
A supplier no driver matches never starts: its links are relaxed (kept,
not waited for), as `fw_devlink_drivers_done` relaxes them once the
drivers are registered (ours all are when the nodes are made).

**Drivers.** Every driver of a device tree node is a description with
compatible rules (`RegisterDeviceTreeDriver`), registered in
`Io.BuiltinDrivers` in the old start order:

| Driver | Compatible | Service | Start |
|---|---|---|---|
| `bcm2835-wdt` | `brcm,bcm2712-pm`, `brcm,bcm2835-pm`, `brcm,bcm2835-pm-wdt` | platform | maps the PM block, registers the watchdog, arms it (`StartWatchdogPolicy`): registered first, so it guards every bring-up after it |
| `gic` | GICv2, GICv3 | platform | the HAL runs it: the node at the distributor's address is started, another declined (its ITS and v2m frames are its own nodes, no devices) |
| `arch-timer`, `psci`, `rtc-pl031` | `arm,armv8-timer`, `arm,psci-1.0`..., `arm,pl031` | platform | the node the HAL took |
| `simple-pm-bus` | `simple-bus`, `simple-mfd`, `simple-pm-bus`, `isa`, `arm,amba-bus` | platform | nothing to do (Linux's simple-pm-bus binds simple buses too) |
| `fixed-clock`, `pci-host-generic` | `fixed-clock`, `pci-host-ecam-generic` | platform | nothing to do (Io.Pci enumerated the ECAM host) |
| `brcmstb-reset`, `brcm-rescal-reset`, `bcm2712-mip` | the Pi 5's reset and MSI controllers | platform | operated for the PCIe host that names them |
| `bcm2835-mbox` | `brcm,bcm2835-mbox` | platform | the VideoCore mailbox; failed if the firmware does not answer |
| `raspberrypi-firmware`, `raspberrypi-clk` | the firmware's node and its clocks | platform | the firmware waits for the mailbox (`mboxes`) and populates its node |
| `uart-pl011`, `serial-8250` | `arm,pl011`, `arm,pl011-axi`, `arm,sbsa-uart`; `ns16550a`, `ns16550`, `ns8250`, `snps,dw-apb-uart` | platform | detects the UART and keeps it for `DiscoverSerialPorts`; the console's is started, kept by the kernel |
| `brcm-pcie` | `brcm,bcm2712-pcie` | platform | brings the root complex up (watchdog pets suspended, asynchronous aborts on) and adds its functions; a link that does not come up fails the node |
| `bcm2712-dma` | `brcm,bcm2712-dma` | platform | maps the controller; one without `brcm,dma-channel-mask` is declined |
| `rp1-fan`, `rp1-pwm`, `rp1-clocks` | RP1's GPIO, PWM, clock generator | platform | map the blocks; `Power.BoardClocks` then drives the fan |
| `hdmi-audio` | `brcm,bcm2712-hdmi0`, `-hdmi1` | I/O system | audio on the port; declined without a display or with `hdmiaudio=off` |
| `gem` | `raspberrypi,rp1-gem`, `cdns,macb` | I/O system | the Ethernet adapter (after the PCI cards: eth0 stays theirs) |
| `dwc3` | `snps,dwc3` | I/O system | host mode, then an xHCI controller whose USB devices are below the node |
| `sdhci-brcmstb` | `brcm,bcm2712-sdhci` | I/O system | the slot and its card (after the other disks); a slot holding an SDIO device declined |

The same drivers' ACPI halves (the Pi 3/4's mailbox `BCM2849`, SD
hosts `BRCME88C`/`BCM2847`, ACPI xHCI `PNP0D10`/`PNP0D15`, the ACPI
UARTs, GENET) are ACPI drivers (above). `BindPlatformDriver` is left
for a platform device with no node (it skips every device with one and
every ACPI device), from `Io.Startup`; the COM ports no ACPI device
describes are still probed by `DiscoverSerialPorts`.

### Composites and sub-nodes

Phase 3a of [driver-framework.md](driver-framework.md) ("Composite
nodes", "Function sub-nodes").

**Function sub-nodes** are Linux's auxiliary bus (and its older MFD
cells): a driver makes nodes below its own for functions other drivers
drive, `CreateSubFunctionNode(Parent, Instance, Identity, Name,
Interface)`. The node is on `DeviceBusSubFunction`, at
`<parent's location>/<instance>` (`0000:00:1f.3/codec0`, id
`sub/0000:00:1f.3/codec0`), flagged `DeviceNodeFlagSubFunction` (its
parent `DeviceNodeFlagHasSubFunctions`), with a parent link; the
pointer handed down (a routine table, a codec's access) is
`SubFunctionInterface(Node)`. Its identity is a function name
(`hd-audio.codec`, `cros-ec.hwmon`, `acp.pdm-dma`) and, for a codec,
Linux's `hdaudio` modalias fields; rules are `sub:<name>`
(`SubFunctionNameMatch`) and `hdaudio:vVVVVDDDD[-LAST][rREV][sSSSSssss]`
(`HdAudioCodecMatch`, `HdAudioVendorMatch`), ranked as PCI's: subsystem,
vendor and device, name (compatible), vendor (class), a generic
fallback.

Being the parent's children, sub-nodes stop before it (the stop plan's
tree order). When the parent's driver stops, its sub-nodes are
detached (`DeviceNodeFlagDetached`: kept, their interface taken
away, waiting with "made again when its parent's driver starts"), and the driver's next start, calling `CreateSubFunctionNode`
with the same identity, gets the same nodes back: ids, Device Manager's
selection and the events' node numbers survive a restart. Detached
nodes its new start did not claim are removed after it, and removing
the parent removes them.

**Composite nodes** are Linux's component framework: a node that comes
up only when all its parts are bound. A driver (or a bus) describes one
(`InitializeCompositeDescription`, `AddCompositePart`: a role, a text,
required or not, and either a node or a test run on every node) and
registers it (`RegisterCompositeNode`; the same location registers the
same node again). The composite node is on `DeviceBusComposite`,
flagged `DeviceNodeFlagComposite`, below the parent the description
names. The `Composites` worker finds each part's node (`FindPartNode`:
the first live node a part's test takes and no other part has; the
tests see only what is fixed about a node, its identity and place,
since they run again only when nodes come or go) and links the
composite to it (`DeviceLinkCompositePart`, a strong link). So the
start order waits for every part, the composite's status is
`DeviceStatusWaitingParts` with "waits for its parts: display (no node
yet)", and a part's stop plans the composite's first. A part going
(removed, failed) stops a running composite (`StopNodesForLostPart`)
when the part is required; it waits again until the part returns. The
composite's driver gets a part by role (`GetCompositePart(Node,
'codec')`).

`/dev/devices` (ABI 5) reports both in `DevicePartAssembly`: the kind,
a sub-node's function and parent, a parent's sub-node count, the
composites a node is a part of, and a composite's parts (role, node,
state, required, present, started, location, text); events
`DeviceEventPartArrived`, `DeviceEventPartLost` and
`DeviceEventPropertyChanged` ("name=value", jacks). `devices show`,
`devices why` and Device Manager's overview print them: "function
hd-audio.codec, made by the driver of ...", "3 sub-nodes made by its
driver (stopped before it, made again when it starts)", "a part of 1
composite", a composite's parts and what it waits for.

Users:

| Parent driver | Sub-nodes or composite | Their drivers |
|---|---|---|
| `hd-audio` | `codecN` (`hd-audio.codec`, the codec's vendor, device, revision, subsystem; codec address N) | `hda-codec-realtek` (vendor 10EC, Linux's fix-ups for the Framework and MSI boards), `hda-codec-hdmi` (Intel 2800-28FF, 0054, 29FB; AMD AA01, 791A; NVIDIA), `hda-codec-generic` (fallback) |
| `hda-codec-hdmi` | the composite `display-audio` (parts: `codec`, this codec; `display`, the GPU's display node: an Intel GPU on bus 0, or the function at the codec's slot) | `display-audio`: needs the display driver's side (`Graphics.DisplayAudio`: ports, ELDs, power up, port audio on and off, a poll; Intel's and AMD's DCN 3.1.4 drivers provide it); the pins' jacks follow its ports |
| `snd-pci-ps` (AMD ACP 6.3) | `pdm-dma` (`acp.pdm-dma`) when there are PDM microphones | `acp-pdm-dma` (the ring and the audio input) |
| `hd-audio` (Intel's DSPs), `snd-pci-ps` (ACP revisions other than 6.3) | the composite `sound-machine` (parts: `controller`; `codec`, the ACPI device the table matched; `amplifier`, each quirk codec), from Linux's `snd_soc_acpi_*_machines` (`Drivers.SoundMachines`) | none: the I2S machine and codec drivers are not built; `machine.driver` names Linux's |
| `isa-bridge` (an Intel LPC bridge) | `isa-bridge.lpc-ich` (`lpc`), as `lpc_ich` binds the bridge | `lpc-ich`: the ICH9 family's TCO cell below it |
| `lpc-ich`, `i801-smbus` (Cannon Lake and later) | `lpc-ich.itco-wdt`, `i801-smbus.itco-wdt` (`itco`), the TCO ports, version and NO_REBOOT register as `itco.*` properties | `itco-wdt`: the Intel TCO watchdog |
| `amd-fch-smbus` (the FCH SMBus function) | `amd-fch-smbus.sp5100-tco` (`watchdog`) | `sp5100-tco`: the SP5100/SB800 TCO watchdog |
| `cros-ec-lpc` (Framework EC) | `hwmon`, `charge-control`, `keyboard-leds`, `usbpd-charger` by the EC's feature flags, as `cros_ec_dev`'s cells | `cros-ec-hwmon`, `cros-charge-control`, `cros-keyboard-leds`, `cros-usbpd-charger`: each lets its function answer (fans and sensors, the charge limit, the keyboard light, the USB-C ports) |

A codec's jacks are its node's properties (`jack.headphone` = "plugged
in", "unplugged", "always on (no presence detect)", "built in",
"monitor with audio"; `jacks`, the count), polled once a second when
one can detect presence, a change posted as a property event.

### /dev/devices

The kernel side of Device Manager M2
([driver-framework-device-manager.md](driver-framework-device-manager.md),
"Kernel: the devices device"), records in `shared/Abi.Devices.inc`.
Anyone may open it; control requests (with a record in and out):

| Code | Request | Answer |
|---|---|---|
| 800 | `ControlDevicesGetSnapshotInfo` | ABI version, generation, node and driver counts, last event |
| 801 | `ControlDevicesListNodes` | 64 node summaries after `AfterNode`, of one parent or all, `More` |
| 802 | `ControlDevicesDescribeNode` | one part: identity, identifiers, properties, binding (rule, rank, every candidate's outcome and text), resources, dependencies (both directions), history, the resource ledger (by kind; root: each entry with where it was taken; [resource-ledger.md](resource-ledger.md)) |
| 803 | `ControlDevicesListDrivers` | 32 drivers after `AfterIndex` with their bus, flags, bound count and rule count |
| 804 | `ControlDevicesDescribeDriver` | a driver's rules (the first 32) with their ranks |
| 805 | `ControlDevicesReadEvents` | the timeline after a sequence number (`Lost`: what fell out of the ring) |
| 806 | `ControlDevicesSetEventFilter` | this open's filter: a mask of event kinds, a subtree |
| 807 | `ControlDevicesRescan` | root only: the hot plug ports scanned again; the functions that arrived |

Since ABI version 3 the drivers list marks drivers in the ledger's
checking mode (`DeviceDriverChecked`), and the events include the
ledger's leak reports and failed checks (`DeviceEventLedgerLeak`,
`DeviceEventLedgerCheckFailed`).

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
(root). The `devquery` command it replaced is gone. `devices show`
prints what the node's driver holds ("Resources held").

What a node's driver holds and what is left after its removal is the
resource ledger's ([resource-ledger.md](resource-ledger.md)).

### Tests

- `make device-nodes-test` also covers composites and sub-nodes
  (tools/DeviceNodesTest/AssemblyChecks.pas): the sub-node rules and
  ranks on the Framework 16's and the GE76's codecs (QEMU's to the
  generic driver, the Framework board's rule over Realtek's, Intel's
  HDMI range, NVIDIA by vendor), the rules' texts; a composite's
  readiness as its display part has no node, starts, runs, fails, goes
  and comes back on another node, the wait text, optional parts; the
  stop plans of a GPU (display audio first, the codecs stay), the
  audio controller (the composite, the later codec, the other, the
  controller), a codec and the embedded controller (its cells, the
  latest first).
- `make hda-codec-test` (host): modelled ALC295 (Framework) and
  ALC1220 (MSI) codecs: identity and name, the fix-ups (pin 19h,
  coefficient 7, GPIO3), the path search (an unconnected jack skipped),
  jacks and presence, the HDMI models' pin to port maps, ELD from EDID.
- `make hdaudio-codecs-qemu-test`: QEMU's intel-hda with hda-duplex,
  hda-output and hda-micro: three codec sub-nodes with
  `hda-codec-generic`, the controller's sub-node count, a codec's
  identifiers and jacks; the controller restarted while playing (the
  same nodes back, the ledger clean), one codec restarted (only it),
  the controller unbound and bound.
- `make device-nodes-test` (host): rules and their ranks, ranking
  (user choice, subsystem, vendor and device, compatible, class,
  fallback; a disabled driver never wins), declined and failed
  candidates passed over, the start order (registration, then node),
  services, every kind of supplier wait, optional suppliers, a chain of
  bridges, and the cycle check (a cycle, a self link, two devices
  naming each other, a chain deeper than the limit).
- `make device-nodes-test` also checks USB rules: every field, the
  release range, the vendor specific device rule, a device class rule
  taking interfaces, table order deciding the rule, the rule and
  identifier texts, two class candidates tried in registration order.
- `make device-nodes-test` also checks ACPI and I2C matching: a
  `_HID` winning over a `_CID` the table lists first, a `_CID` at
  compatible rank, case, an absent device, a table of the other bus,
  `_CLS` after the ids, PRP0001's compatible strings (case ignored,
  nothing after PRP0001 tried, none without it), a touchpad by its
  `PNP0C50` `_CID`, an `i2c_device_id` name from a compatible string,
  the identifier and rule texts, Linux's `_DEP` treatment (the PEP
  device left out, an EC or GPIO controller ordering only, a camera
  PMIC and an interrupt link waited for), and weak links (a supplier
  that may start holds its consumer; one that cannot, has no driver,
  failed or waits itself holds nobody).
- `make acpi-device-test` (host) walks a table with a Framework 16
  like laptop's devices besides the Raspberry Pi 4's: an EC below an
  LPC bridge, a battery whose `_DEP` names it and the PEP device (with
  their ids), a PRP0001 accelerometer's properties by index, an AHCI
  device's `_ADR`, `_CLS`, `_PR0` and `_PRW`, a thermal zone as
  `LNXTHERM`, a processor object as `LNXCPU`.
- The core QEMU test's log has the `[devices]` list.
- `make acpi-nodes-qemu-test` (QEMU, `scripts/test-acpi-nodes.py`;
  `ACCEL=kvm` for KVM): with tools/AcpiPowerTest's batteries, thermal
  zones, AC adapter and Framework EC id as an SSDT, the `[devices]`
  list's ACPI part (the namespace's node, three batteries on
  `battery`, `ac`, `thermal`, the fixed power button on `button`, the
  keyboard and mouse ports on `i8042`, the console's COM port on
  `serial8250`, `rtc-cmos`, `hpet`, `cros-ec-lpc`, `processor`), the
  ISA bridge on `isa-bridge`, a battery's binding (`acpi:PNP0C0A`, its
  `acpi.path`), the drivers list, powerstat's batteries; booted again
  with `driver.disable=battery`, the batteries disabled naming the
  option and powerstat without any. QEMU has no I2C controller: the
  I2C nodes are checked on the host only.
- `make device-nodes-test` also checks the device tree: compatible
  matching (the first string's entry wins over the table's first,
  scores, case, a longer string being another), and the links
  fw_devlink derives on QEMU virt's tree (dumped by QEMU) and the
  Raspberry Pi 5's (`bcm2712-rpi-5-b.dtb` from `PI5_FIRMWARE`, default
  `~/Downloads/pi5/boot`; skipped, said so, when it is not there):
  one link for a clock named twice, interrupt-map parents, an MSI
  controller naming itself, the SD slot's pin controllers, GPIO and
  supplies, optional DMA and IOMMU links, which nodes are devices
  (RP1's peripherals and the firmware's clocks yes, RP1's own node and
  a UART's Bluetooth chip no). `VERBOSE_LINKS=--verbose` lists every
  node's links.
- `make arm64-native-test`'s dt-drivers case (QEMU virt, device tree
  boot, GICv3): the GIC, the console's PL011, the ECAM
  host, the timer, PSCI and the fixed clock bound by compatible, the
  virtio network card's function, and under `driver.disable=rtc-pl031`
  the PL031 disabled with its driver named.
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
  a PC), the drive gets a node and nvme, its disk appears in /dev, an
  open waiting for events reads `added`, `starting`, `bound`, and the
  generation goes up. There is no hot plug interrupt yet: the slot is
  looked at on a rescan (devices, the USB4 connection manager).
- `make usb-nodes-qemu-test` (QEMU, `scripts/test-usb-nodes.py`): with
  a keyboard, a tablet, a USB disk, a USB audio device under
  `driver.disable=audio` and a hub with a mouse on QEMU's xHCI, the
  `[devices]` list's USB part (interfaces bound to hid, usb-storage
  and hub, devices to usb, the audio control interface disabled with
  its driver named, the streaming interface without one), the tree
  (devices below the xHCI function, interfaces below their device,
  the mouse below the hub), the keyboard interface's binding (gamepad
  declined, hid by `usb:ic03`), the drivers list, the game pad
  driver's xpad rules; a USB disk and a keyboard plugged in and
  unplugged through QEMU's monitor, their nodes bound and then
  removed, the disk appearing and going, an open waiting for events
  told added, bound and removed.

### Not done yet

- A platform xHCI controller's USB devices are below the root, ACPI's
  and the device tree's alike, unless the start handed its node to the
  USB code (`dwc3` does).
- The device tree: nodes are made at boot only (overlays applied at
  run time are not looked at); a supplier whose driver declines or
  fails keeps its consumers waiting (as Linux's do until its deferred
  probe timeout, which we do not have); the device-less targets of
  unresolved links are not told apart from targets Linux would wait
  for.
- Composites and sub-nodes: the firmware's graphs (ACPI's `_DSD` data
  nodes, the device tree's ports) are read (`Io.FirmwareGraph`, the
  `graph.endpointN` properties) but make no composite of their own: a
  driver that needs its remote asks `FirmwareGraphRemoteDevice`, as
  Linux's do. The sound machine tables make `sound-machine` composites
  with no driver (the I2S machine and codec drivers are not built).
  The display side of HDMI audio is Intel's (Tiger Lake, Alder Lake)
  and AMD's on every DCN the driver knows, DisplayPort SST and HDMI;
  NVIDIA has no display driver at all (deferred), so its composite
  waits.
  Intel LPSS is not split (its PCI functions are one I2C controller
  each here, with no IDMA driver to give a sub-node).
- ACPI: a parent is a supplier, so an ACPI device below a PCI function
  no driver takes waits for good (QEMU's and the laptops' legacy
  devices are below the ISA bridge, which has a driver now). The ACPI
  drivers bind their devices but have no stop; the code that drives
  them still runs where it did (the power thread, the event thread,
  `Power.Platform`). No WMI bus, TPM or SMBus driver; the ACPI video
  bus has no node.
- I2C: one node per device (its first I2C connection); no SMBus
  controller makes nodes; QEMU has no I2C controller to test with.
- USB: interface association nodes (a function of several interfaces
  is one driver claiming the others); `driver.disable=usb` leaves every
  interface waiting for its device. Removed nodes are not reclaimed:
  doing so needs every walker of the node list under the tree lock
  (several PCI routines read it without), phase 3.
- Stop and remove: no driver has `StopDevice` or `RemoveDevice`
  (phase 3); removed nodes keep their driver's state. The ledger
  reports what a removed node left; nothing reclaims it yet.
- The user's choice of driver (`DeviceRankUserChoice`) has no way to
  be set; the actions besides rescan (bind, unbind, restart, enable)
  are phase 3's.
- Adding records to the system call ABI changes the C library's
  headers, and with them every C port's fingerprint: the next ports
  build after such a change builds all of them again.
