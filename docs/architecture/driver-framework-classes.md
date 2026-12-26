# Driver framework: device classes, buses to networking (DRAFT design)

<!-- summary: DRAFT: a survey of every driver class Linux has for consumer hardware against the framework (what each needs, what exists today, the gaps and their design); this half: how to read it, the summary of gaps, buses, input, storage, networking -->

Status: **DRAFT. A design under discussion, not implemented; nothing
here is decided yet.** This is a part of the
[driver framework](driver-framework.md) design. It goes through the
driver classes and subsystems Linux has for consumer PCs, laptops,
handhelds and single-board computers, and for each one says what the
framework must provide, what the kernel has today, and what is missing.
Graphics, sound, cameras, the platform devices, virtio, the gaps per
target machine and what is out of scope are in the survey's
[second half](driver-framework-classes-devices.md). The other parts are
[user-mode drivers](driver-framework-user-mode.md),
the [comparison with other systems](driver-framework-comparison.md) and
the [Device Manager](driver-framework-device-manager.md).

## How to read this

Each class has the same entries:

- **Linux:** where the reference code is in the Linux 7.3.7 tree, and
  its licence class. The project translates code whose licence allows
  it (MIT, BSD, ISC, GPL-2.0-or-later, GPLv3, or dual-licensed with one
  of those) and reads GPL-2.0-only code for behaviour only (field
  values, command sequences and quirks are facts; the code is not
  copied). The licence named is the SPDX line or licence text of the
  file cited, read from the 7.3.7 tarball; other files of the same
  driver can differ, so each file is checked again when it is used.
  "Translate" and "behaviour only" below are shorthand for those two
  classes.
- **Today:** what the kernel has (unit names), found by reading
  `kernel/` at the time of writing. "None" means no unit was found.
- **Framework:** what the driver framework must provide for the class:
  the node and bus model, binding, interrupts, DMA, firmware.
- **Power and recovery:** runtime power, suspend, wake, and what the
  recovery ladder does for the class.
- **User space sees:** the interface to programs.
- **Gap:** what has to be designed or written, or why it is out of
  scope.

The framework-wide mechanisms the entries refer to are defined in the
main note: device nodes and the driver stack, **dependency links** and
waiting for suppliers, **composite nodes**, **function sub-nodes**,
**runtime power** and power domains, the **DMA service**, the
**firmware service**, **health reporters** and the recovery ladder,
**hardware error records**, the **device event stream**, and **class
devices**.

## Summary of gaps

Gaps in the framework itself (not single drivers), found by this
survey, with where each is designed:

| Gap | Needed by | Designed in |
|---|---|---|
| No dependency model between devices beyond the tree (suppliers named by firmware: GPIO, I2C, clocks, regulators, power resources, `_DEP`) | I2C-HID, cameras, sound amplifiers, Pi peripherals, every ACPI device with `_DEP` | main note, "Dependencies between devices" |
| No composite devices (one driver needing several parents) | MIPI cameras, laptop sound (controller + codec + amplifier), HDMI audio, hybrid graphics | main note, "Composite nodes" |
| No way for one driver to offer several functions to others | AMD and Intel GPUs (display audio), ACP (microphones, SoundWire, DSP), the embedded controller, Intel LPSS, RP1, USB4 | main note, "Function sub-nodes" |
| No runtime power management (devices idle at full power) | everything on a laptop; required for the deepest standby states | main note, "Power management" |
| No power domains or wake arming in the framework | PCI D3cold, USB selective suspend, ACPI power resources, wake on LAN, wake on USB | main note, "Power management" |
| DMA remapping exists (docs/architecture/iommu.md) but is off on real hardware by default, the GPU drivers still use identity domains, and user-mode DMA has no grants | fencing in recovery, user-mode DMA, Thunderbolt and USB4 security | this note, "IOMMU"; user-mode note, "DMA" |
| No PCIe error handling (AER, DPC), no function-level or bus reset helpers | recovery's reset step, error reporting | this note, "PCI and PCI Express" |
| No hardware error records (machine checks, AER, firmware-first errors) | diagnosing real hardware faults | main note, "Hardware error records" |
| No health reporting per driver | recovery that is lighter than a restart; bug reports | main note, "Health reporters" |
| No device event stream to user space (programs poll class devices) | Device Manager, auto-mounting, the sound and camera choosers, firmware update | main note, "What user space sees" |
| No radio kill switch class | Wi-Fi, Bluetooth, WWAN, NFC, airplane mode | this note, "Radio switches" |
| No sensors class (only the ambient light path) | accelerometer, gyroscope, lid angle, screen rotation | this note, "Sensors" |
| No lights class (only the keyboard backlight path) | RGB keyboards, indicator LEDs, light bars | this note, "Keyboard backlight and RGB lighting" |
| No clock, regulator, reset or pin control frameworks (the Pi drivers do these by hand) | device-tree machines beyond the Pi 5; MIPI cameras on PCs | this note, "Device tree platform devices" |
| No SCSI command layer (USB storage builds commands itself) | UAS, UFS, optical drives, card readers, SCSI pass-through | this note, "The block layer and SCSI translation" |
| No force feedback effects beyond rumble; no touchscreen or pen class entries | steering wheels; 2-in-1 laptops and tablets | this note, "Input" |
| No jack detection or codec/amplifier model in the sound framework | every laptop's headphone jack; smart amplifiers | [second half](driver-framework-classes-devices.md), "Sound" |
| No firmware update path | SSD, dock, controller and system firmware | [second half](driver-framework-classes-devices.md), "Firmware update" |
| No TPM driver | measured boot, disk encryption keys | [second half](driver-framework-classes-devices.md), "TPM" |
| virtio: PCI transport only; no rng, input, console, balloon, sound, file system | QEMU tests of the classes above | this note, "virtio" |

Missing drivers (as opposed to framework gaps) are listed per class
below and collected at the end of the [second half](driver-framework-classes-devices.md) under
"Driver gaps by target machine".

## Buses

### PCI and PCI Express

- **Linux:** `drivers/pci/` (`probe.c`, `pci.c`, `pci-driver.c`,
  `quirks.c`, `msi/msi.c`, `pcie/aer.c`, `pcie/err.c`, `pcie/dpc.c`,
  `pcie/aspm.c`, `pcie/pme.c`, `pcie/portdrv.c`,
  `hotplug/pciehp_core.c`, `pci-acpi.c`, `vgaarb.c`, `iov.c`);
  `Documentation/PCI/pci.rst`, `pci-error-recovery.rst`,
  `pcieaer-howto.rst`, `msi-howto.rst`, `Documentation/power/pci.rst`.
  Behaviour only (GPL-2.0-only), except `pciehp_core.c`
  (GPL-2.0-or-later) and `vgaarb.c` (MIT).
- **Today:** `Io.Pci` (enumeration, configuration space),
  `Io.PciResources`, `Io.PciSizes`, `Io.PciPortWindow` (bridge
  windows), `Io.PciMessageInterrupts` (MSI, MSI-X),
  `Io.PciLineInterrupts`, `Io.PciHotplug` (below USB4 tunnels),
  `Io.PciExpansionRom`, `Io.AcpiPciDevices`, the Pi's
  `Drivers.BrcmPcie`. Drivers scan the PCI list themselves. ASPM is
  touched by single drivers (`Drivers.Rtl8125.Setup`, `AmdGpu.Common`,
  `Drivers.BrcmPcie.Setup`). No AER, no DPC, no reset helpers, no
  generic power state code.
- **Framework:** the PCI core is the bus driver. It makes one node per
  function with identifiers `pci:vVVVVdDDDDsvSSSSsdSSSS`,
  `pci:vVVVVdDDDD`, `pci:cCCSSPP` and properties (revision, class,
  capabilities present, the ACPI companion path, the slot's
  removability and whether it is external-facing). Bridges and root
  ports are nodes with the core's own port driver, which owns hot
  plug, error reporting and power events for the port, as Linux's
  port service driver does. The core offers each function driver:
  - resources (BARs as memory or port resources, already sized);
  - `EnablePciDevice`, `EnablePciBusMastering` (ledgered, undone on
    removal);
  - message interrupts: allocate N vectors, connect each with an
    interrupt routine and a deferred routine; line interrupts as a
    fallback;
  - capability walks (standard and extended), vendor-specific
    capabilities, DOE where present;
  - **resets:** `ResetPciFunction` picks the strongest available, in
    Linux's order: device-specific quirk, ACPI `_RST`, function-level
    reset (PCIe or advanced features capability), power state cycle
    (D3hot to D0 when the function declares that this resets it),
    secondary bus reset of the parent bridge (only when the function
    is alone on its bus, or all its siblings are being reset too),
    and for a hot-plug slot a slot power cycle. State (BARs, command,
    MSI) is saved and restored around it by the core;
  - **quirks** as a table keyed by identifier, run at fixed phases
    (early, header, final, enable, suspend, resume), as Linux does.
    Parity with `drivers/pci/quirks.c` for the target machines'
    devices is tracked row by row like the wireless audits.
- **Errors (AER and DPC).** The root port's driver takes the AER
  interrupt, reads the error source, and walks to the function. A
  correctable error is counted and logged at a limited rate. An
  uncorrectable non-fatal error calls the bound driver's error routine
  (`DeviceErrorDetected`), which answers "can go on", "needs reset" or
  "disconnect"; a fatal one (or downstream port containment having
  taken the link down) resets the link, then calls the driver's
  `SlotReset` and `Resume` routines. This is Linux's recovery sequence
  (`Documentation/PCI/pci-error-recovery.rst`); in our framework a
  driver with no error routines simply goes through the recovery
  ladder (fence, reset, restart), so a driver only writes them if it
  can do better than a restart. Firmware that keeps AER to itself
  (`_OSC` not granting it) reports through ACPI's error tables
  instead; see the main note, "Hardware error records".
- **Link power (ASPM).** A policy in the core, not in drivers: L0s,
  L1 and the L1 substates are enabled per link from both ends'
  capabilities, the firmware's `_OSC` and FADT flags, latency
  tolerance (LTR), and a quirk list of devices that must not use them.
  Drivers may veto (`DisablePciLinkState`) as `r8169` does for some
  chips. Policies: `default` (leave what the firmware set), `power
  save`, `performance`; the laptop default is `power save` on battery.
  Deep standby (s0ix) on both laptops depends on L1 substates being
  on for every device, which is why this must be the core's job.
- **Hot plug:** native PCIe hot plug (the slot's presence and data
  link interrupts) in the port driver; what exists for USB4 becomes
  the general path. Removal calls `SurpriseRemoved` on every node
  below. Bridge windows for hot-plug ports are sized ahead, as now.
- **Power and recovery:** D-states by the core: D3hot on runtime
  power-down when the driver allows it, D3cold where ACPI gives power
  resources (`_PR3`) for the port; PME (the port's interrupt or ACPI
  GPE) wakes the function and the framework resumes it. Bridges power
  down when everything below is down. Recovery uses the reset order
  above.
- **User space sees:** the device tree with configuration space
  (root only for the raw bytes), link speed and width, power state,
  error counters; `devices` and Device Manager.
- **SR-IOV:** out of scope. Virtual functions matter for handing
  devices to virtual machines, and the system is not a hypervisor. The
  core must only not be confused by the capability (ignore it, never
  enable virtual functions).
- **Gap:** the node model, the port driver, reset helpers, AER/DPC,
  the ASPM policy, D-state management and PME, the quirk table.

### USB host controllers and hubs

- **Linux:** `drivers/usb/host/xhci.c`, `xhci-ring.c`, `xhci-pci.c`
  (behaviour only), `drivers/usb/host/ehci-hcd.c` (translate),
  `drivers/usb/core/hub.c`, `port.c`, `driver.c`, `message.c`,
  `quirks.c` (behaviour only), `drivers/usb/dwc3/core.c` (behaviour
  only), `drivers/usb/dwc2/core.c` (translate: dual);
  `Documentation/driver-api/usb/` (`usb.rst`, `hotplug.rst`,
  `power-management.rst`, `persist.rst`, `URB.rst`).
- **Today:** `Drivers.UsbCore` (the host controller independent core:
  `TUsbHostController` with its operations, Linux's `usb_hcd` and
  `hc_driver`, the device record every host controller driver's
  inherits, and the class drivers' interface), `Drivers.Xhci*` (one
  host controller driver behind it: rings, contexts, transfers
  including isochronous, root ports), `Drivers.Dwc3`, `Drivers.UsbHubs`,
  `Drivers.UsbTopology`, `Drivers.UsbInterfaces`, and since phase 1's
  USB step `Drivers.UsbBus`: a node per device (`usb:vVVVVpPPPPdRRRR`,
  `usb:vVVVVpPPPP`, `usb:dcCCdscSSdpPP`) bound to the generic driver
  `usb`, a node per interface (with `usb:icCCiscSSipPP` and its
  shorter forms) bound by the ordinary matcher, Linux's
  `usb_device_id` rules and order ([device-nodes.md](device-nodes.md),
  "USB"). `Drivers.Ehci` and `Drivers.EhciRules` (EHCI, the second
  host controller driver behind the core: control, bulk and interrupt
  transfers with split transactions through a hub's TT; low and full
  speed devices on a root port handed to the companion controller,
  which is not driven). No OHCI or UHCI (out of scope, below); no DWC2
  (the Pi's USB-C port in host mode).
- **Framework:** the host controller driver is a bus driver. It
  creates a node per USB **device** (identifiers `usb:vVVVVpPPPP` and
  the device class) with the core's generic device driver, which
  chooses the configuration and creates a node per **interface** (or
  per interface association, for multi-interface functions such as
  video and audio), with identifiers
  `usb:vVVVVpPPPPiNN`, `usb:vVVVVpPPPP`, `usb:cCCsSSpPP`. Class
  drivers bind to interface nodes by the ordinary matcher, which
  replaces the probe order. A vendor driver that wants the whole
  device binds at the device node and outranks the generic one. The
  bus client interface: control, bulk, interrupt and isochronous
  transfers with completion routines at dispatch level via deferred
  calls, alternate settings, halt clearing, port reset, with every
  transfer ledgered and cancelled on removal. USB quirks are a table
  keyed by identifier (parity with `drivers/usb/core/quirks.c`).
- **Power and recovery:** runtime power is USB selective suspend (the
  port's suspend, with remote wake armed if the class driver asks) and
  link power management (U1/U2 for USB 3, L1 for USB 2), by policy
  per device as Linux's autosuspend: on for hubs, HID with remote
  wake, Bluetooth, cameras when closed; off for devices on a deny
  list. The host controller itself powers down (D3) when all its
  ports are suspended. Recovery is a port reset, re-enumeration and a
  rebind; a device that comes back with the same descriptors after a
  reset or a resume keeps its node, so its class devices persist
  (Linux's "persist" behaviour).
- **User space sees:** the topology, descriptors, speeds, per-port
  power; raw access for unbound interfaces (user-mode note, "Raw
  access for applications").
- **Gap:** interface association nodes (a function of several
  interfaces is still one driver claiming the others); EHCI's
  isochronous transfers (iTDs and siTDs), runtime power and system
  sleep (OHCI and UHCI are **out of scope** unless a target machine
  needs them, since USB 1.1 devices work through a USB 2 hub's
  transaction translator on xHCI and EHCI); DWC2 for the Pi; selective
  suspend; the quirk table.

### USB class drivers

Each binds to an interface node. Mode is from the user-mode note's
table.

| Class | Linux (licence class) | Today | Design notes |
|---|---|---|---|
| HID | `drivers/hid/usbhid/hid-core.c`, `drivers/hid/hid-core.c` (translate) | `Drivers.UsbHid`, `Drivers.UsbKeyboard`, `Drivers.UsbPointer`, `Drivers.HidReports`, `Drivers.UsbControlKeys` | becomes a HID **transport** under the HID core; see "Input" |
| Mass storage: bulk-only | `drivers/usb/storage/usb.c`, `transport.c`, `unusual_devs.h` (translate) | `Drivers.UsbStorage*` | boot set; uses the SCSI command layer |
| Mass storage: UAS | `drivers/usb/storage/uas.c` (behaviour only) | `Drivers.UasProtocol`, `Drivers.UasTransport` (driver `uas`), streams in `Drivers.Xhci`/`Drivers.XhciStreams` | built (driver-framework-status.md, "As built: the remaining items"); one command in flight, as the block class sends them; Linux sends no task management either |
| Audio 1.0, 2.0, 3.0 | `sound/usb/` (`card.c`, `quirks.c`; translate) | `Drivers.UsbAudio` (class 1.0) | class 2.0 (clock entities, feedback endpoints, implicit feedback), the quirk table; see "Sound" |
| Video (UVC) | `drivers/media/usb/uvc/` (translate) | `Drivers.UsbVideo*`, `Drivers.Uvc*` | moves to user mode (phase U2) |
| CDC ACM, serial adapters | `drivers/usb/class/cdc-acm.c`, `drivers/usb/serial/ftdi_sio.c` (translate; the other adapters' files to be checked one by one) | none | user mode; publishes serial ports |
| CDC ECM, NCM, RNDIS, vendor Ethernet | `drivers/net/usb/usbnet.c`, `cdc_ether.c`, `rndis_host.c`, `ax88179_178a.c` (translate), `cdc_ncm.c` (dual GPL-2.0/BSD), `r8152.c` (behaviour only) | none | publishes network adapters; USB docks' Ethernet (RTL8153/8156, AX88179) are the common consumer case |
| Printers | `drivers/usb/class/usblp.c` (translate) | none | user mode; IPP over USB preferred, the printer class as fallback |
| Bluetooth | `drivers/bluetooth/btusb_main.c`, `btintel.c`, `btrtl.c` (translate), `btmtk.c` (ISC) | `Drivers.BluetoothUsb*`, `IntelBluetooth.*` | see "Bluetooth" |
| Hubs | `drivers/usb/core/hub.c` | `Drivers.UsbHubs` | part of the bus driver |
| Billboard, Type-C alternate mode devices | `drivers/usb/typec/` | none | see "USB Type-C" |
| Test and measurement, DFU, MIDI | `drivers/usb/class/usbtmc.c`, `sound/usb/midi.c` | none | DFU by the firmware update tool over raw access; MIDI with sound, later; TMC out of scope |
| Smart cards (CCID), fingerprint, scanners | user space on Linux | none | user mode |

### USB Type-C, Power Delivery and alternate modes

- **Linux:** `drivers/usb/typec/class.c`, `bus.c`, `mux.c`,
  `retimer.c`, `ucsi/ucsi.c`, `ucsi/ucsi_acpi.c`,
  `ucsi/cros_ec_ucsi.c`, `altmodes/displayport.c`,
  `altmodes/thunderbolt.c` (behaviour only), `tcpm/tcpm.c`
  (translate), `drivers/platform/chrome/cros_ec_typec.c` (behaviour
  only), `drivers/usb/roles/class.c`;
  `Documentation/driver-api/usb/typec.rst`, `typec_bus.rst`,
  `Documentation/ABI/testing/sysfs-class-typec`.
- **Today:** the Framework's ports through the embedded controller
  (`Drivers.FrameworkUsbPorts`, `Drivers.ChromeEcPowerDelivery`):
  state, roles, power contract. No UCSI, no alternate mode entry by
  the system (the EC and retimers do it), no generic class.
- **Framework:** a **connector** class. A port driver (UCSI over ACPI
  for most PCs including the MSI; the ChromeOS EC protocol on the
  Framework; a port controller chip with the TCPM state machine on
  boards that leave it to the system) registers each connector with:
  its capabilities; the partner and cable when attached (identity,
  alternate modes offered); the power role and data role with calls to
  swap them; the power contract (voltage, current, the source and sink
  capabilities). **Alternate modes** are function sub-nodes on a
  small bus: the DisplayPort alternate mode driver binds to a partner
  mode node, drives the mode's configuration, and tells the **mux** and
  **retimer** objects of that connector which pins carry what;
  graphics drivers learn from it that a connector's DisplayPort
  signal is present (hot plug detect over the configuration channel).
  Dependency links tie a connector to its USB port node, its USB4
  port, its DisplayPort output and its mux, from the ACPI `_PLD` and
  `_DSD` graph, so "which USB device is in which physical port" is a
  lookup.
- **Power and recovery:** the port driver must run through suspend
  (charging continues); a connector change is a wake event. Recovery
  of a hung port controller is its hard reset command (UCSI
  `PPM_RESET`), which drops the contract briefly; the ladder never
  resets a port that is the machine's only power source without first
  checking the battery can carry the gap.
- **User space sees:** the connector class device: per port, what is
  attached, roles, the contract's power, charging direction; the USB-C
  page that exists gets its data from the class rather than from the
  Framework's EC directly.
- **Gap:** the connector class; UCSI (the MSI and most PCs); the
  DisplayPort alternate mode driver for machines whose firmware
  doesn't do it; mux and retimer objects. TCPM is needed only for
  boards with a bare port controller: none of the three targets, so
  later.

### USB4 and Thunderbolt

- **Linux:** `drivers/thunderbolt/` (`nhi.c`, `tb.c`, `tunnel.c`,
  `domain.c`, `icm.c`, `retimer.c`, `nvm.c`, `xdomain.c`; behaviour
  only), `drivers/net/thunderbolt/main.c`;
  `Documentation/admin-guide/thunderbolt.rst`,
  `Documentation/ABI/testing/sysfs-bus-thunderbolt`.
- **Today:** a software connection manager with PCIe, USB 3 and
  DisplayPort tunnels and PCI hot plug below them
  (docs/architecture/usb4-thunderbolt.md). Not done there: stopping
  the drivers of hot-plugged PCI functions on unplug, and IOMMU
  protection.
- **Framework:** the host interface driver is a bus driver whose
  children are **routers** (nodes with identity from the DROM), each
  with its adapters. Tunnels are not nodes; they are resources in the
  router's ledger, so a crashed connection manager leaves no path
  programmed. The PCIe devices that appear through a tunnel are
  ordinary PCI nodes under a hot-plug port node marked
  **external-facing**. The framework fills the two gaps the USB4 note
  lists: unplug is `SurpriseRemoved` down the subtree, and every
  external-facing port's devices are put in their own DMA domains
  before their drivers start, with the user's approval policy
  (`Drivers/Usb4/Authorize`: always, ask, never; "ask" is the
  default, as Linux's `user` security level) deciding whether a PCIe
  tunnel is built at all.
- **Power and recovery:** runtime power for the host interface when
  nothing is connected (D3cold with the ACPI power resource; wake on
  connect through the GPE); tunnels are rebuilt on resume as now.
  Recovery restarts the connection manager, re-reads the topology and
  rebuilds tunnels; devices below see a hot unplug and replug.
- **Gap:** the items above; firmware-managed controllers (Intel's
  older ICM, `icm.c`) are **out of scope** while both targets use the
  software connection manager; retimer and router firmware update
  goes under "Firmware update" (second half); networking between hosts (XDomain)
  is out of scope.

### ACPI devices

- **Linux:** `drivers/acpi/scan.c`, `acpi_platform.c`,
  `device_pm.c`, `property.c`, `resource.c`, `glue.c`,
  `x86/utils.c` (behaviour only), `bus.c`, `power.c` (translate);
  `Documentation/firmware-guide/acpi/enumeration.rst`,
  `namespace.rst`, `gpio-properties.rst`, `osi.rst`,
  `Documentation/driver-api/acpi/scan_handlers.rst`.
- **Today:** the namespace and AML interpreter (`Firmware.Aml*`),
  device walks (`Firmware.AcpiDeviceWalk`, `Io.AcpiDevices`),
  resources (`Firmware.AcpiResources`, `AcpiConnections`),
  `_DSD` properties (`Firmware.AcpiProperties`), power resources and
  sleep (`Io.AcpiPower`, `Io.AcpiSleep`, `Io.AcpiWake`), events
  (`Io.AcpiEvents`). Drivers find their devices by `_HID` themselves.
- **Framework:** the ACPI bus driver walks the namespace once and
  makes a node for each device object that is present (`_STA`) and
  isn't just the companion of a device another bus enumerates (PCI
  functions, USB ports: there the ACPI object becomes the node's
  **firmware companion**, which is where its `_DSM`, `_PRx`, `_PLD`
  and properties come from). Identifiers: `acpi:HID` for `_HID` and
  each `_CID`, plus `_DSD` `compatible` strings in device-tree form.
  Properties: `_UID`, `_DSD` values, `_PLD`. Resources from `_CRS`:
  memory, ports, interrupts (GSI or `GpioInt`), `I2cSerialBus`,
  `SpiSerialBus`, `UartSerialBus`, `GpioIo`. A device whose `_CRS`
  names a serial bus is created as a **child of that bus's
  controller node** (an I2C device node under the I2C controller),
  with the ACPI object as companion: this is what Linux does, and it
  is what lets one matcher serve both. Dependency links come from
  `_DEP`, `GpioInt`/`GpioIo` controllers, serial bus controllers and
  power resources (main note, "Dependencies between devices").
  Notifications (`Notify`) are delivered to the bound driver's
  routine at passive level. The bus offers drivers: evaluate a method
  under the device, `_DSM` by UUID with the function mask read first,
  and device checks (bus rescans on notification 0 and 1).
  Compatibility switches (`_OSI` strings, the per-machine quirk list
  of Linux's `drivers/acpi/x86/utils.c`) stay in the ACPI core with a
  DMI-keyed table.
- **Power and recovery:** D-states through `_PSx` and power resources
  (`_PRx`), wake through `_PRW` and `_DSW`, both driven by the
  framework's runtime power code, not by each driver. Recovery of an
  ACPI device is `_RST` where present, else power off and on.
- **Gap:** nodes with companions; child placement under serial
  buses; notification routing; the quirk table.

### ACPI: embedded controller, battery, AC, thermal, fans, buttons, lid

- **Linux:** `drivers/acpi/ec.c`, `battery.c`, `ac.c`, `thermal.c`,
  `button.c`, `fan_core.c`, `sbs.c` (translate),
  `drivers/acpi/tiny-power-button.c`, `acpi_tad.c`,
  `drivers/input/misc/soc_button_array.c`,
  `drivers/platform/x86/intel/hid.c`, `intel/vbtn.c`.
- **Today:** `Io.AcpiEmbeddedController`,
  `Firmware.AcpiEmbeddedController`, `Firmware.AcpiBatteries`,
  `Firmware.AcpiFans`, `Firmware.AcpiThermal`,
  `Firmware.AcpiLaptopDevices` (lid, AC, video), `Power.ThermalZones`,
  `Power.Cooling`, `Power.Platform`
  (docs/architecture/laptop-platform.md,
  docs/architecture/clock-power-processors.md). Complete enough for
  the targets; not driver-shaped.
- **Framework:** each becomes a small function driver on its ACPI
  node (`PNP0C09`, `PNP0C0A`, `ACPI0003`, `PNP0C0D`, `PNP0C0C`,
  `PNP0C0E`, `PNP0C0B`, thermal zone objects), publishing to the class
  it belongs to: power supplies, thermal zones and cooling devices,
  input switches and keys. The **embedded controller** is special
  twice: AML reaches it through an operation region handler that must
  exist before most of the namespace can be evaluated, so its driver
  is in the core, started from the ECDT before the namespace is
  walked; and it is a supplier to almost everything on a laptop, so
  `_DEP` on it is honoured. Tablet-mode and convertible buttons
  (Intel HID events, virtual buttons, the "5 button array") are input
  switch drivers.
- **Power and recovery:** the EC's event interrupt (a GPE) stays
  armed through suspend to idle as the wake source for lid, power
  button, AC and keyboard. An EC that stops answering is retried with
  Linux's sequence (clear the query queue, a guard time between
  transactions, polling mode as fallback); it can't be reset by the
  system.
- **Gap:** driver shape and class publishing only; smart battery
  (`sbs.c`) is out of scope (obsolete hardware); time and alarm
  device (`ACPI000E`) under "RTC" (second half).

### ACPI: WMI, platform profiles and vendor laptop drivers

- **Linux:** `drivers/platform/wmi/core.c`,
  `drivers/acpi/platform_profile.c` (translate),
  `drivers/platform/x86/` (hundreds of vendor drivers: `msi-ec.c`,
  `msi-wmi-platform.c`, `asus-wmi.c` (translate), `dell/`, `hp/`,
  `lenovo/`), `drivers/platform/x86/amd/pmf/core.c`
  (translate), `drivers/platform/chrome/` (the Framework's EC);
  `Documentation/wmi/acpi-interface.rst`,
  `Documentation/wmi/driver-development-guide.rst`,
  `Documentation/userspace-api/sysfs-platform_profile.rst`,
  `Documentation/admin-guide/laptops/`.
- **Today:** the Framework's EC (`Drivers.FrameworkEc`,
  `Drivers.ChromeEc*`): fans, charge limit, keyboard backlight, ports.
  No WMI, nothing for the MSI's EC, no platform profile.
- **Framework:**
  - **WMI** is a bus. Its driver binds to `PNP0C14`, reads the
    `_WDG` buffer, and makes a child node per GUID
    (`wmi:XXXXXXXX-XXXX-...`), offering children: evaluate a method
    (instance, method id, in and out buffers), query and set a data
    block, and events delivered at passive level. Vendor drivers bind
    to GUID nodes. The binary MOF is exposed to user space for
    tooling.
  - A **platform profile** class: a driver registers the profiles it
    supports (low power, balanced, performance, and the vendor's extra
    ones mapped onto those names) and a routine to set one. One
    profile is active for the machine; if several drivers register
    (an EC driver and AMD's PMF), a choice applies to all, as Linux's
    class does since it allowed several handlers. The power settings
    page and the battery menu drive it; it also feeds the processor
    performance preference (second half, "Processor frequency and idle").
  - **Firmware attributes** (BIOS settings through WMI, as Dell, HP
    and Lenovo offer): out of scope for now.
  - Vendor laptop drivers are ordinary function drivers on ACPI or
    WMI nodes publishing to existing classes (keys, lights, fans,
    power supplies, profiles, radio switches). Only the target
    machines' are planned: the Framework's (exists), and the MSI's
    (`msi-ec`: fan mode, battery thresholds, webcam and function-key
    switches, keyboard backlight; its register addresses depend on
    the EC firmware version, a table in Linux).
- **Power and recovery:** profiles are replayed after resume and after
  a driver restart, by the class.
- **Gap:** the WMI bus, the profile class. The MSI EC driver (charge
  thresholds, as Linux 7.3.7 drives it) and msi-wmi are built
  ([status](driver-framework-status.md), "As built").

### Device tree platform devices, GPIO, pin control, clocks, regulators, resets

- **Linux:** `drivers/gpio/gpiolib.c`,
  `drivers/pinctrl/core.c`, `drivers/clk/clk.c` (behaviour only),
  `drivers/of/platform.c`, `drivers/regulator/core.c`,
  `drivers/reset/core.c`, `drivers/pwm/core.c` (translate),
  `drivers/pinctrl/pinctrl-amd.c`,
  `drivers/pinctrl/intel/pinctrl-alderlake.c` (behaviour only),
  `drivers/misc/rp1/rp1_pci.c`;
  `Documentation/devicetree/usage-model.rst`,
  `Documentation/devicetree/bindings/`,
  `Documentation/driver-api/gpio/`, `pin-control.rst`, `clk.rst`,
  `reset.rst`, `Documentation/power/regulator/`.
- **Today:** `Firmware.DeviceTree*`, `Io.DeviceTreeDevices`,
  `Io.PlatformDevices` (platform devices with resources and DMA
  attributes from either firmware), `Io.GpioControllers` with
  `Drivers.AmdGpio`, `Drivers.IntelGpio`, the Pi's `Drivers.Rp1`,
  `Drivers.BrcmResets`, `Power.BoardClocks` (the Pi's clocks through
  its firmware), `Drivers.Rp1Pwm`, `Drivers.Rp1Fan`. Clocks, resets
  and pins on the Pi are handled by the drivers that need them.
- **Framework:** the device-tree bus driver makes a node for each
  node with a `compatible` property under buses it understands
  (`simple-bus`, the root, and recursively what bound bus drivers
  ask for), identifiers `dt:COMPATIBLE` for each string in order
  (most specific first, which gives ranking for free), resources from
  `reg`, `interrupts`, `dma-ranges`, and properties from everything
  else. Children of I2C, SPI and MDIO controllers are created under
  those controllers, as for ACPI.

  Device-tree machines name their suppliers explicitly (`clocks`,
  `resets`, `*-supply`, `*-gpios`, `pinctrl-N`, `phys`, `pwms`,
  `power-domains`, `interrupt-parent`). The framework has one small
  **provider** registry for all of them rather than six subsystems:
  a driver registers itself as a provider of a kind (clock, reset
  line, regulator, GPIO, pin state, PHY, PWM, power domain) for its
  node, with a routine table for that kind, and a consumer asks
  `GetSupplier(Node, Kind, Name)`. What the registry gives beyond a
  lookup:
  - every phandle reference becomes a **dependency link**, so the
    consumer starts after its providers (Linux's `fw_devlink`);
  - **reference counting and ledgering:** a clock or regulator is on
    while any consumer holds it, and a consumer's holds are dropped
    when it is removed or restarted;
  - **default states applied by the framework:** `pinctrl-0` before
    `StartDevice`, `assigned-clocks` rates, a `sleep` pin state at
    suspend, so simple drivers never touch pins;
  - GPIO lines requested by name with direction and polarity from the
    firmware, and GPIO interrupts as ordinary interrupt connections.

  ACPI machines use the same registry for GPIO (`GpioIo`, `GpioInt`)
  and little else: there AML and power resources do what clocks and
  regulators do on device-tree machines. The exception is MIPI
  cameras on Intel laptops, where a "discrete power" ACPI device
  (INT3472) describes GPIOs that are really a sensor's regulator,
  clock and reset; Linux turns them into regulator and clock
  providers (`drivers/platform/x86/intel/int3472/`), and the registry
  is what lets us do the same.
- **Power and recovery:** providers suspend after their consumers.
  A provider can't be restarted under running consumers: recovery of a
  provider restarts its consumers too, in link order.
- **User space sees:** GPIO lines are not offered to programs on PCs;
  on the Pi a GPIO device for the header pins (line requests with
  ownership, as Linux's character device), since that is what a Pi is
  for. Open question in the main note.
- **Gap:** the provider registry; moving the Pi's hand-made clock and
  reset handling onto it; the header GPIO device. Full common-clock
  rate propagation, regulator constraint solving and pin-mux
  conflict checking as in Linux are **out of scope** until a board
  needs them: the Pi 5's firmware and RP1 leave little to do.

### I2C, SMBus and SPI

- **Linux:** `drivers/i2c/i2c-core-base.c`, `i2c-core-acpi.c`,
  `drivers/i2c/busses/i2c-designware-platdrv.c`, `i2c-piix4.c`,
  `i2c-i801.c`, `drivers/spi/spi.c` (translate),
  `drivers/mfd/intel-lpss-pci.c` (behaviour only);
  `Documentation/driver-api/i2c.rst`,
  `Documentation/i2c/instantiating-devices.rst`,
  `Documentation/i2c/smbus-protocol.rst`,
  `Documentation/spi/spi-summary.rst`.
- **Today:** `Io.I2cBuses`, `Drivers.DesignWareI2c*` (AMD's ACPI
  controllers, Intel LPSS PCI), used by I2C-HID. No SMBus host
  controllers (AMD's PIIX4-compatible one, Intel's I801), no SPI.
- **Framework:** a controller driver registers an **I2C bus** with a
  transfer routine (a list of messages, as Linux's `i2c_msg`), its
  speeds and its quirks (maximum lengths, no zero-length messages).
  The framework creates child nodes from firmware (ACPI
  `I2cSerialBus`, device-tree children) with identifiers from the
  firmware (`acpi:PNP0C50`, `dt:...`) and property `i2c-address`;
  there is no probing of addresses (it can upset devices), except by
  a driver that explicitly asks to scan a list of addresses on a bus
  it is told is safe (memory module SPD and sensors on the SMBus). The
  bus serializes transfers, times them out and recovers a stuck bus
  (nine clock pulses, then the controller's reset). SMBus protocol
  calls are a layer over transfers, or native on SMBus-only
  controllers. **SPI** is the same shape: a controller registers a
  bus, children come from firmware (`SpiSerialBus`), transfers are
  lists of segments with speed, mode and chip-select handling.
- **Power and recovery:** runtime power for controllers between
  transfers (LPSS controllers must be in D3 for the platform to reach
  its deepest idle state); a transfer holds a power reference on the
  controller. Children resume after the controller. A child's
  recovery is its reset GPIO or power cycle; a controller's restart
  restarts its children.
- **User space sees:** nothing by default. A debugging tool
  (`i2c scan/read/write`, root only) through the bus's control
  requests; user-mode drivers get I2C grants.
- **Gap:** child nodes from firmware; SMBus controllers (needed for
  memory module data and, on some machines, touchpads); SPI with one
  controller (Intel's LPSS SPI, for touchscreens and fingerprint
  readers on some laptops) when a target needs it; bus recovery.

## Input

### The HID core and transports

- **Linux:** `drivers/hid/hid-core.c`, `hid-input.c`,
  `hid-multitouch.c` (translate), `hid-quirks.c` (translate),
  `drivers/hid/i2c-hid/i2c-hid-core.c` (its header says "GNU General
  Public License" without a version and points at the kernel's
  `COPYING`, which is version 2: treated as behaviour only), `drivers/hid/usbhid/`,
  `drivers/hid/hid-sensor-hub.c` (behaviour only),
  `drivers/hid/amd-sfh-hid/` (translate),
  `drivers/hid/intel-ish-hid/`; `Documentation/hid/hid-transport.rst`,
  `hidraw.rst`, `uhid.rst`, `hid-bpf.rst`.
- **Today:** two separate paths: USB (`Drivers.UsbHid`,
  `Drivers.HidReports`, `Drivers.HidControlReports`) and I2C
  (`Drivers.I2cHid*`, `Drivers.HidFieldTable`, `Drivers.HidDigitizer`,
  `Drivers.Touchpad*`), plus Bluetooth's own (`Bluetooth.HidHost`,
  `Bluetooth.HidInput`). They share some parsing units, not a model.
- **Framework:** HID becomes a bus, as in Linux. A **transport
  driver** (USB, I2C, Bluetooth classic and low energy, the sensor
  hubs of AMD and Intel, and user-mode transports through the relay)
  creates a HID device node with identifiers
  `hid:bBBBBvVVVVpPPPP` (bus, vendor, product) and, after the report
  descriptor is parsed by the core, properties for each top-level
  collection (`hid-usage-page`, `hid-usage`) and sub-nodes per
  collection where drivers differ (a keyboard's keys, its consumer
  keys, its vendor lighting collection). **HID drivers** bind to
  those: the generic keyboard, pointer, consumer-control, digitizer
  (touchpad, touchscreen, pen), gamepad and sensor drivers by usage;
  vendor drivers by identifier, outranking them. The core owns the
  one parser (hardened and fuzzed: descriptors are untrusted input),
  report queues, idle and protocol handling, and the quirk table
  (descriptor fix-ups keyed by identifier, parity with
  `hid-quirks.c` and the per-driver `report_fixup` routines). Linux's
  HID-BPF (fixing descriptors with loaded programs) is answered by
  user-mode HID drivers instead.
- **Power and recovery:** a HID device with no opener is put to sleep
  through its transport (USB suspend with remote wake, I2C-HID
  `SET_POWER` sleep). Recovery is the transport's reset followed by
  re-reading the descriptor; class devices persist if the descriptor
  is unchanged.
- **Gap:** the HID bus and one parser path for all transports; the
  sensor hub transports (AMD's on the Framework carries nothing the
  system needs yet; later).

### Keyboards, mice, touchpads

- **Linux:** `drivers/input/input.c`, `evdev.c`,
  `drivers/input/serio/i8042.c`, `drivers/input/mouse/psmouse-base.c`
  (behaviour only), `hid-multitouch.c`;
  `Documentation/input/event-codes.rst`,
  `multi-touch-protocol.rst`.
- **Today:** `Io.InputEvents` (`/dev/events`, `TAbiInputEvent`),
  `Io.InputDevice`, `Io.PointerDevices`, PS/2 (`Drivers.Ps2*`), USB
  and I2C HID, the touchpad gesture layer
  (docs/architecture/touchpad.md), keyboard layouts and repeat.
- **Framework:** the input class is where every source publishes:
  devices with capabilities (keys, relative and absolute axes with
  ranges and resolution, contacts, switches, lights, effects) and
  per-device identity, so programs can tell two keyboards apart and
  the settings pages can have per-device options. Today's single
  merged stream stays as the default view. The touchpad gesture code
  is a **filter** on a digitizer's node, as the main note's diagram
  already shows.
- **Power and recovery:** keyboards and the lid are wake sources;
  after a driver restart, keys held are released (a synthetic key-up
  for each key that was down, so no key sticks) and indicator lights
  are set again.
- **Gap:** per-device identity and capabilities in the event ABI;
  PS/2 touchpads beyond the basic mouse protocol (Synaptics, ALPS,
  Elan in `drivers/input/mouse/`) are **out of scope** unless a
  target has one: modern laptops, both targets included, use I2C-HID.

### Touchscreens and pens

- **Linux:** `hid-multitouch.c`, `drivers/hid/wacom_wac.c`
  (translate), `drivers/input/touchscreen/goodix.c` (behaviour only).
- **Today:** `Drivers.HidDigitizer` parses digitizer collections; the
  touchpad uses it. No touchscreen or pen events reach programs.
- **Framework:** the digitizer driver publishes touchscreens
  (contacts in display coordinates, mapped to a display by the
  firmware's or the settings' association) and pens (tip, barrel
  buttons, eraser, pressure, tilt, in-range) as input devices with
  their own event kinds. The display server routes them. Native
  (non-HID) touch controllers, common on ARM boards and some tablets,
  are I2C drivers publishing the same class.
- **Gap:** the event kinds and the display server's handling; neither
  laptop target has a touchscreen, so this is driven by the class
  design, not a device.

### Gamepads and force feedback

- **Linux:** `drivers/input/joystick/xpad.c`,
  `drivers/hid/hid-playstation.c`, `hid-nintendo.c`, `hid-steam.c`
  (translate), `drivers/input/ff-core.c`, `ff-memless.c`;
  `Documentation/input/gamepad.rst`, `ff.rst`.
- **Today:** `Io.Gamepads` (`/dev/gamepads`), `Drivers.UsbGamepads`,
  the Xbox 360, Xbox One and PlayStation report units,
  `Drivers.VirtualGamepads`, rumble, lights, motion data
  (docs/architecture/game-controllers.md).
- **Framework:** vendor gamepad drivers are HID or USB interface
  drivers in user mode (phase U1). Force feedback beyond rumble
  (constant, spring, damper, periodic effects with envelopes, for
  wheels and flight sticks) is an effect table per device as in
  Linux: upload, play, stop, gain, with rumble as the one effect
  every pad has.
- **Power and recovery:** wireless pads' batteries publish to power
  supplies; after a restart, rumble is stopped and lights are set
  again.
- **Gap:** the effect interface (wheels are the consumer case);
  wireless adapters (the Xbox dongle is a network-like protocol in
  `xpad` relatives); Steam Deck and other handhelds' built-in
  controllers (`hid-steam.c`) when a handheld becomes a target.

### Sensors

- **Linux:** `drivers/iio/industrialio-core.c`,
  `drivers/hid/hid-sensor-hub.c`, `drivers/iio/accel/`,
  `drivers/iio/light/`, `drivers/platform/chrome/cros_ec_sensorhub.c`
  (behaviour only); `Documentation/driver-api/iio/`,
  `Documentation/ABI/testing/sysfs-bus-iio`.
- **Today:** the ambient light sensor only (`Drivers.HidSensors`,
  `Drivers.HidAmbientLight`, `Io.AmbientLight`), and the gamepads'
  motion data inside the gamepad ABI.
- **Framework:** a **sensors** class much smaller than Linux's IIO
  (which also serves laboratory converters): a sensor has a kind
  (ambient light, accelerometer, gyroscope, magnetometer, lid or
  hinge angle, proximity, human presence, temperature, pressure),
  channels with units and scale, a sampling rate that clients ask
  for (the driver runs at the fastest asked), and delivers timestamped
  samples through a per-open queue. Sources: HID sensor collections,
  the ChromeOS EC's sensor hub, I2C chips.
- **Power and recovery:** a sensor with no opener is off. Nothing to
  replay.
- **User space sees:** `/dev/sensors` (list, open one, read
  samples); the system settings service uses it for automatic
  brightness and screen rotation.
- **Gap:** the class; moving the ambient light path onto it.

## Storage

### The block layer and SCSI translation

- **Linux:** `block/blk-mq.c`, `block/blk-lib.c`, `drivers/scsi/sd.c`,
  `scsi_lib.c`, `scsi_error.c` (behaviour only),
  `drivers/ata/libata-scsi.c` (translate);
  `Documentation/block/blk-mq.rst`, `Documentation/scsi/scsi_eh.rst`.
- **Today:** `Io.BlockDevice`, `Io.BlockCache`, `Io.Partitions`,
  `Io.DiskArrival`, discard (`IoFunctionDiscard`), flush, the disk
  statistics filter, `Drivers.DiskDevices`
  (docs/architecture/io.md, docs/architecture/file-systems.md).
  Requests go one at a time to most drivers. USB storage builds its
  own SCSI commands.
- **Framework:** the block class takes a driver's description of a
  disk: block sizes (logical and physical), queue depth and number of
  queues, maximum transfer and segment sizes, DMA limits, write
  cache and whether flush and forced unit access are honoured,
  discard and write-zeroes limits and alignment, rotational or not,
  removable, and zoned or not (zoned devices are **out of scope**).
  The class then splits and merges requests to fit, queues up to the
  depth, times requests out (the request watchdog) and, on a driver
  restart, holds and re-sends what was outstanding. A small **SCSI
  command layer** serves the drivers whose devices speak SCSI (USB
  storage, UAS, UFS, card readers, optical drives): building reads,
  writes, `SYNCHRONIZE CACHE`, `UNMAP`, `INQUIRY` and the vital
  product pages, `READ CAPACITY`, mode pages for the write cache,
  sense data decoding, and Linux's error handling order (retry, abort
  the command, reset the device, reset the bus or port). SATA disks
  don't go through it: AHCI issues ATA commands directly, as now.
- **Power and recovery:** disks spin down or enter their low-power
  states by policy (below); the cache is flushed before any power
  state that loses it. Recovery re-sends requests.
- **User space sees:** `/dev/diskN` and partitions as now; health
  data (below); pass-through commands for root (NVMe admin commands,
  ATA and SCSI pass-through), which tools like a firmware updater or
  a secure-erase utility need.
- **Gap:** queue limits in the driver's description; the SCSI layer;
  pass-through; self-encrypting drives (Opal, `block/sed-opal.c`) and
  inline encryption are **out of scope** (disk encryption would be
  done in software above the block layer).

### NVMe

- **Linux:** `drivers/nvme/host/pci.c`, `core.c`, `ioctl.c`
  (behaviour only); `Documentation/nvme/feature-and-quirk-policy.rst`.
- **Today:** `Drivers.Nvme`, `Drivers.NvmeQueues`,
  `Drivers.NvmeQueueMemory` (a queue test exists:
  `make nvme-queue-test`).
- **Framework:** one node for the controller, a child per namespace
  publishing a disk. Per-processor I/O queues with one message
  interrupt each. The quirk table by vendor and model (parity with
  the table in `pci.c` and `core.c`: devices that break in deep power
  states, wrong identify data).
- **Power and recovery:** autonomous power state transitions (APST)
  set from the device's table and a latency limit, host memory buffer
  where the device asks for one, shutdown notification before power
  off, and for suspend to idle either the controller's lowest power
  state with the link in L1.2 or a full shutdown and D3, chosen by
  the platform's hints and quirks exactly as Linux decides (this
  choice is the commonest cause of a laptop not reaching deep standby
  or losing its disk on resume). Recovery is Linux's controller
  reset: disable, re-enable, re-create queues, re-send outstanding
  commands; a controller that doesn't come back is failed and its
  disk removed.
- **User space sees:** the disk; the SMART and health log, firmware
  slots, temperature (also a thermal sensor).
- **Gap:** namespaces as nodes, APST and the suspend choice, the
  quirk table, the health log.

### AHCI and SATA

- **Linux:** `drivers/ata/ahci.c`, `libahci.c`, `libata-core.c`,
  `libata-eh.c`, `libata-sata.c` (translate);
  `Documentation/driver-api/libata.rst`.
- **Today:** `Drivers.Ahci`, `Drivers.AhciPort`,
  `Drivers.AhciRequests`.
- **Framework:** controller node, a child per port with a device,
  disks and ATAPI devices (optical drives, through the SCSI layer's
  packet commands) published from there; native command queueing as
  the queue depth; hot plug per port.
- **Power and recovery:** link power management (partial, slumber,
  device sleep) by policy, with Linux's per-board and per-drive deny
  lists; `STANDBY IMMEDIATE` before power off. Recovery is libata's
  error handler order: soft reset, hard reset (COMRESET), slow the
  link, then give up the port.
- **Gap:** the port nodes, link power policy, the error ladder,
  ATAPI. Port multipliers and legacy IDE are **out of scope**.

### SD, eMMC and card readers

- **Linux:** `drivers/mmc/host/sdhci.c`, `sdhci-pci-core.c`,
  `drivers/mmc/core/sdio_bus.c` (translate), `drivers/mmc/core/core.c`,
  `drivers/mmc/host/sdhci-acpi.c`, `sdhci-brcmstb.c` (behaviour
  only),
  `drivers/misc/cardreader/rtsx_pcr.c`, `rts5261.c`,
  `drivers/mmc/host/rtsx_pci_sdmmc.c` (translate);
  `Documentation/driver-api/mmc/`.
- **Today:** `Drivers.Sdhci*` with the Pi 5's variant and SD cards
  (docs/architecture/io.md, "SD cards"). No eMMC, no SDIO, no PCI
  SDHCI, no Realtek readers.
- **Framework:** a **card host** class under which the card protocol
  lives once: a host driver offers commands, data transfers, bus
  width, clock, voltage switching, tuning; the card layer does
  identification, speed mode selection (through UHS-I and HS400),
  and publishes a disk for SD and eMMC (with eMMC's boot and RPMB
  partitions hidden unless asked for) or **SDIO function nodes**
  (identifiers `sdio:cCCvVVVVdDDDD`) for Wi-Fi and Bluetooth chips on
  SDIO, which is how the Pi's and many ARM boards' wireless is
  attached. Card insertion is a hot-plug event of the host. The
  Realtek PCIe readers (RTS5261 and family, in many laptops) are a
  parent driver with a card-host sub-node, as in Linux.
- **Power and recovery:** hosts power the slot off when empty and
  runtime-suspend when idle; the RTS readers need their ASPM and
  low-power settings right for the platform's deep idle. Recovery
  re-initializes the card.
- **Gap:** the card host class separated from the Pi's driver; eMMC;
  SDIO; PCI and ACPI SDHCI; the Realtek reader (user mode, later).

### UFS

- **Linux:** `drivers/ufs/core/ufshcd.c` (translate);
  `Documentation/scsi/ufs.rst`.
- **Today:** none.
- **Scope:** UFS is the storage of phones, tablets and a few ARM
  laptops and handhelds; none of the targets has it. **Out of scope**
  until such a machine is a target. The SCSI command layer above is
  what it would sit on.

## Networking

### Ethernet

- **Linux:** `drivers/net/ethernet/realtek/r8169_main.c`,
  `intel/igc/igc_main.c`, `intel/e1000e/netdev.c`,
  `aquantia/atlantic/`, `broadcom/genet/bcmgenet.c`,
  `cadence/macb_main.c` (behaviour only),
  `drivers/net/phy/phy_device.c` (translate);
  `Documentation/networking/netdevices.rst`, `napi.rst`, `phy.rst`,
  `ethtool-netlink.rst`.
- **Today:** `Io.NetworkAdapters`, e1000/e1000e, RTL8139, RTL8168,
  RTL8125, GENET, Cadence GEM, virtio-net, `Drivers.EthernetPhy`,
  `Drivers.RealtekFirmware` (docs/architecture/network-drivers.md).
- **Framework:** the adapter class takes the driver's description:
  queues, offloads (checksum, segmentation, receive coalescing, VLAN),
  address filters (unicast list, multicast hash or list, promiscuous),
  maximum frame size, link modes. Receive is by polling from a
  deferred call with a budget after the first interrupt (Linux's
  NAPI), which is also what bounds interrupt rates. PHYs are nodes on
  an MDIO bus under the adapter with their own small drivers, bound
  by PHY identifier, so one Realtek or Broadcom PHY driver serves
  several adapters. Not yet in the targets: Intel's I225/I226 (`igc`,
  common on desktop boards) and Aquantia.
- **Power and recovery:** wake on LAN (magic packet, link change)
  armed through the framework's wake call, which also keeps the
  adapter's power on in suspend; energy-efficient Ethernet; runtime
  power-down when the cable is out. Recovery: transmit timeout
  (the class's watchdog on the transmit queue, as Linux's) resets the
  adapter; link down and up to the stack; filters and offloads are
  replayed by the class.
- **User space sees:** interfaces as now, plus statistics, link
  modes, and the adapter's self-reported health.
- **Gap:** the class's replay of configuration; PHY nodes; wake on
  LAN through the framework; `igc`.

### Wi-Fi

- **Linux:** `net/mac80211/`, `net/wireless/` (behaviour only),
  and the drivers, which follow two firmware models:

  | Vendor | Driver | Licence class | Model |
  |---|---|---|---|
  | Intel | `drivers/net/wireless/intel/iwlwifi/` (`mvm/`, `mld/`, `pcie/`, `iwl-drv.c`, `fw/dbg.c`) | translate (dual GPL-2.0/BSD) | the host runs the 802.11 state machine (soft MAC); firmware does scanning, rate control, power save, aggregation timing, through host commands |
  | MediaTek | `drivers/net/wireless/mediatek/mt76/` (`mt7921/`, `mt7925/`) | translate (BSD-3-Clause-Clear) | soft MAC with much offloaded to firmware (scan, power save, roaming helpers) through MCU messages |
  | Realtek | `drivers/net/wireless/realtek/rtw88/`, `rtw89/` | translate (dual GPL-2.0/BSD) | soft MAC; firmware for power save, coexistence, calibration |
  | Qualcomm | `drivers/net/wireless/ath/ath11k/`, `ath12k/`, `ath10k/` | translate (BSD-3-Clause-Clear) | soft MAC over a firmware interface (WMI, HTC/HTT, QMI for bring-up); board data files per machine |
  | Broadcom | `drivers/net/wireless/broadcom/brcm80211/brcmfmac/` | translate (ISC) | **full MAC**: the firmware does authentication and association itself and presents an Ethernet-like data path; the host sends firmware commands and gets events. SDIO on the Pi, PCIe on some laptops |

- **Today:** our 802.11 layer (`kernel/wireless`), the Intel, Realtek
  and MediaTek drivers, the wireless service in user mode with WPA
  (docs/architecture/wireless.md and the Intel audits). The MSI's
  Killer card is expected to be an Intel design with its own
  identifiers (Killer's AX-series cards are, and iwlwifi drives them
  on Linux); the exact card is to be read from the machine.
- **Framework:** two driver interfaces under the wireless class:
  the existing soft-MAC one, and a **full-MAC** one for Broadcom (and
  for the Pi's built-in wireless): connect, disconnect, scan, key
  installation and events at the level of whole operations, with the
  wireless service's WPA code used only for the handshake the
  firmware leaves to the host. Firmware is the heart of every one of
  these, so the firmware service's features all come from here:
  several files per device (the firmware itself, a calibration or
  board file chosen by subsystem identifier or an ACPI or UEFI
  variable, a regulatory database, a per-platform power table),
  **candidate lists** (try API version N, then N-1, as iwlwifi does),
  optional files, and a **firmware crash dump** collected by the
  driver's health reporter when the firmware asserts. Regulatory data
  from ACPI (Intel's `WRDS`/`EWRD`/`WGDS` and `_DSM` methods, MediaTek's
  and Realtek's equivalents) and from UEFI variables is read through
  the node's firmware companion.
- **Power and recovery:** runtime power while associated is the
  chip's own power save; with the radio off the device goes to D3.
  Suspend keeps the association only for wake on wireless (out of
  scope at first: disconnect on suspend, reconnect on resume, as
  now). Recovery already exists per driver (firmware restart, three
  tries); it becomes the driver's health reporter `Recover` routine:
  the first rung is a firmware restart with the 802.11 state
  reconfigured from the layer above (Linux's `ieee80211_restart_hw`),
  the second a function-level reset and driver restart, and Intel's
  "product reset" (through ACPI `_PRR`/`_RST` or a rescan of the
  parent bridge) is the third.
- **User space sees:** as now, through the wireless service.
- **Gap:** the full-MAC interface and brcmfmac (the Pi); Qualcomm
  (none of the targets; common in other laptops, so next after the
  targets); firmware candidate lists and dumps in the firmware
  service; SDIO as a transport.

### Radio switches

- **Linux:** `net/rfkill/core.c` (translate);
  `Documentation/driver-api/rfkill.rst`,
  `Documentation/ABI/stable/sysfs-class-rfkill`.
- **Today:** per driver: the Intel Wi-Fi driver polls its hardware
  switch, the Intel Bluetooth setup sends its own soft-kill command.
  No common state, no airplane mode.
- **Framework:** a **radio switch** class. Each radio (Wi-Fi,
  Bluetooth, WWAN, NFC, GNSS) registers a switch with two states:
  **hard** blocked (a physical switch or firmware, read-only,
  reported by the driver) and **soft** blocked (set by the system,
  applied by the driver's routine). Platform drivers that own a
  wireless hot key or a kill line (EC drivers, ACPI) register switches
  too and can be tied to the radios they cut. Airplane mode is "soft
  block every kind", kept by the settings service across reboots.
- **Gap:** the class.

### WWAN modems

- **Linux:** `drivers/net/wwan/wwan_core.c`, `iosm/`, `t7xx/`,
  `drivers/bus/mhi/host/`, `drivers/net/usb/qmi_wwan.c`,
  `cdc_mbim.c` (behaviour only);
  `Documentation/networking/device_drivers/wwan/`.
- **Today:** none. None of the targets has a modem.
- **Framework (sketch):** a modem is a network adapter (the data
  path) plus one or more **control ports** (MBIM, QMI or AT, byte or
  message streams) that a user-mode modem service speaks to, as
  ModemManager does on Linux. USB modems (MBIM class) fit user-mode
  drivers; PCIe ones (Intel, MediaTek, Qualcomm's MHI) are kernel
  drivers with firmware flashing and their own reset handshakes.
- **Scope:** **out of scope** until a target has one; the class shape
  above is recorded so the network adapter and radio switch designs
  leave room for it.

### Bluetooth

- **Linux:** `net/bluetooth/` (`hci_core.c`, `hci_sync.c`; behaviour
  only), `drivers/bluetooth/btusb_main.c`, `btintel.c`, `btrtl.c`,
  `hci_ldisc.c` (translate), `btmtk.c` (ISC), `btmtksdio.c`
  (behaviour only), `hci_serdev.c`, `hci_bcm.c`, `hci_qca.c`,
  `btintel_pcie.c`, `drivers/tty/serdev/core.c`.
- **Today:** USB transport with Intel firmware setup, the whole host
  stack in the kernel (docs/architecture/bluetooth.md).
- **Framework:** a controller class with **transport drivers**: USB
  (exists), **UART** (H4, three-wire and vendor protocols; the chip
  is a child node of a serial port, from ACPI `UartSerialBus` or a
  device-tree child, with enable and wake GPIOs from the provider
  registry: the Pi's and most ARM boards' Bluetooth), **SDIO**
  (function nodes), and Intel's PCIe transport on the newest cards.
  Vendor set-up (firmware download, address, quirks) is a part per
  vendor used by every transport: Intel exists; Realtek, MediaTek,
  Broadcom and Qualcomm are the others. The Wi-Fi and Bluetooth
  halves of a combo card are separate nodes; where they must
  coordinate a reset (MediaTek, Intel product reset), a dependency
  link between them makes the framework restart both.
- **Power and recovery:** USB selective suspend with remote wake when
  idle; wake on Bluetooth is out of scope. Recovery: HCI reset, then
  the transport's reset (USB port reset, the chip's reset GPIO,
  Intel's and MediaTek's vendor resets through ACPI or a register),
  then firmware again; bonds are re-supplied by the Bluetooth service
  as they are today when a controller comes up.
- **Gap:** UART and SDIO transports (the Pi), the other vendors'
  set-up, the profile split (user-mode note).
