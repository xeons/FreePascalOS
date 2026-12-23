# Driver framework: device classes and buses (DRAFT design)

<!-- summary: DRAFT: a survey of every driver class Linux has for consumer hardware (buses, input, storage, network, graphics, sound, cameras, platform, power, security, virtio) against the framework: what each needs, what exists today, the gaps and their design, what is out of scope -->

Status: **DRAFT. A design under discussion, not implemented; nothing
here is decided yet.** This is a part of the
[driver framework](driver-framework.md) design. It goes through the
driver classes and subsystems Linux has for consumer PCs, laptops,
handhelds and single-board computers, and for each one says what the
framework must provide, what the kernel has today, and what is missing.
The other parts are [user-mode drivers](driver-framework-user-mode.md),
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
| No jack detection or codec/amplifier model in the sound framework | every laptop's headphone jack; smart amplifiers | this note, "Sound" |
| No firmware update path | SSD, dock, controller and system firmware | this note, "Firmware update" |
| No TPM driver | measured boot, disk encryption keys | this note, "TPM" |
| virtio: PCI transport only; no rng, input, console, balloon, sound, file system | QEMU tests of the classes above | this note, "virtio" |

Missing drivers (as opposed to framework gaps) are listed per class
below and collected at the end under "Driver gaps by target machine".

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
- **Today:** `Drivers.Xhci*` (rings, contexts, transfers including
  isochronous, root ports), `Drivers.Dwc3`, `Drivers.UsbHubs`,
  `Drivers.UsbTopology`, `Drivers.UsbInterfaces`, and since phase 1's
  USB step `Drivers.UsbBus`: a node per device (`usb:vVVVVpPPPPdRRRR`,
  `usb:vVVVVpPPPP`, `usb:dcCCdscSSdpPP`) bound to the generic driver
  `usb`, a node per interface (with `usb:icCCiscSSipPP` and its
  shorter forms) bound by the ordinary matcher, Linux's
  `usb_device_id` rules and order ([device-nodes.md](device-nodes.md),
  "USB"). No EHCI, OHCI or UHCI (USB 2 ports on machines without xHCI
  routing, and QEMU's `usb-ehci`, are not driven); no DWC2 (the Pi's
  USB-C port in host mode).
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
  interfaces is still one driver claiming the others); EHCI (and the companion
  question: OHCI and UHCI are **out of scope** unless a target machine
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
| Mass storage: UAS | `drivers/usb/storage/uas.c` (behaviour only) | none (UAS devices are used through their bulk-only setting) | streams on bulk endpoints (xHCI stream contexts), command queueing, task management for aborts; `unusual_uas.h`'s deny list |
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
  goes under "Firmware update"; networking between hosts (XDomain)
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
  device (`ACPI000E`) under "RTC".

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
    performance preference ("Processor frequency and idle").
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
- **Gap:** the WMI bus, the profile class, the MSI EC driver.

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

## Graphics and display

### Display and GPU

- **Linux:** `drivers/gpu/drm/` core (`drm_drv.c`, `drm_atomic.c`,
  `drm_gem.c`, `drm_prime.c`, `scheduler/sched_main.c`: MIT by their
  licence text; `display/drm_dp_mst_topology.c`: an older permissive
  notice of the same kind; `drm_panic.c` dual GPL-2.0/MIT), `amd/` (MIT), `i915/` and `xe/` (MIT),
  `nouveau/` (MIT), `drivers/gpu/nova-core/` (Rust, behaviour only),
  `vc4/` (behaviour only), `v3d/` (translate), `virtio/` (MIT);
  `Documentation/gpu/drm-kms.rst`, `drm-mm.rst`, `drm-uapi.rst`,
  `drm-kms-helpers.rst`, `amdgpu/`, `i915.rst`,
  `drm-usage-stats.rst`.
- **Today:** the graphics framework with KMS (atomic), buffer
  objects, sync objects, a scheduler, sharing
  (`kernel/drivers/graphics/Graphics.*`), the Intel Gen12 driver, the
  AMD driver in bring-up, virtio-gpu, the Bochs display
  (docs/architecture/display.md, docs/Graphics.md,
  docs/architecture/intel-graphics.md,
  docs/architecture/amd-graphics.md). No NVIDIA driver; none for the
  Pi's display and 3D (it runs on the firmware's framebuffer).
- **Framework:** a GPU is the best example of a driver that needs
  every framework mechanism:
  - **Function sub-nodes:** display audio (the HDMI and DisplayPort
    audio function, bound by the sound driver), the backlight, the
    I2C and AUX channels of its connectors (so a monitor's DDC/CI or a
    USB-C dock's controller can be reached), and on AMD the ACP and
    sensor fusion are separate PCI functions already.
  - **Composite nodes:** hybrid graphics. The panel is wired to the
    integrated GPU; the discrete one renders and hands buffers over.
    The pair, with the ACPI methods that power the discrete GPU
    (`_PR3`, or the vendors' `ATPX` and `_DSM` methods) and any mux,
    is described once so that each driver finds its partner, and so
    runtime power of the discrete GPU (off whenever nothing renders on
    it) is the framework's doing.
  - **Firmware:** dozens of files chosen by chip revision (AMD's
    PSP-loaded set, Intel's DMC, GuC and HuC), with candidate lists.
  - **The firmware framebuffer hand-over:** the boot console's
    framebuffer is a resource of the platform node; a GPU driver that
    starts takes it over explicitly, and if the driver fails or is
    stopped the console gets it back, so a failed GPU driver leaves a
    working (unaccelerated) screen rather than a black one.
  - **Display hot plug** (HPD interrupts, DisplayPort short pulses,
    MST topology changes) are device events of the connector; MST
    branch devices and their ports are sub-nodes.
- **Panel features:** variable refresh (the property exists in
  `Graphics.KmsProperties`; drivers must implement it per panel
  capability from EDID and DisplayID), HDR (static metadata, the
  output colour pipeline properties, 10-bit formats: not present
  today), panel self-refresh and its DisplayPort variants, adaptive
  backlight. Each is a KMS property the framework defines once and
  drivers implement; parity with Linux means the same property names
  and semantics, which is what lets Mesa and ported compositors work
  unchanged.
- **Power and recovery:** runtime power for a discrete GPU (D3cold);
  display power states; suspend and resume with display state
  restored from the atomic state the framework keeps. Recovery is the
  class with the most at stake. Detection: the scheduler's job
  timeout (a hung engine), the flip watchdog, the driver's own fault
  interrupts. Ladder, as Linux's amdgpu and i915 do it: reset the
  hung engine or queue and mark the guilty context lost (programs
  get `context lost` through the existing sync and context error
  paths, and well-behaved ones recreate their state); then a full
  GPU reset keeping display state where the hardware allows (mode-1
  or mode-2 reset on AMD, per-engine then global on Intel); then a
  bus-level reset and driver restart, after which the display server
  reopens the device and re-sets the mode; and if that fails the
  console takes the firmware framebuffer back. Linux's "wedged" event
  (the device needs a rebind or a bus reset) is the device event that
  tells the display server which of these happened. A GPU swap or
  restart keeps the display server alive: it must already handle its
  device going away (unplugging an external GPU).
- **User space sees:** `/dev/dri/cardN` and `renderDN` with Linux's
  ioctl surface, as now; per-process usage statistics.
- **Gap:** the display side of HDMI/DP audio (3a made the
  `display-audio` composite and the `Graphics.DisplayAudio` provider
  the Intel and AMD drivers register, but neither enables port audio
  or hands over ELD yet); AUX sub-nodes; the hybrid composite and
  discrete GPU runtime power; the framebuffer hand-back; HDR; the
  reset ladder wired into the framework; MST. NVIDIA (the MSI's RTX
  3060): the open kernel modules NVIDIA publishes are MIT/GPL dual
  and need NVIDIA's closed GSP firmware and user-space; Linux's own
  `nouveau`/`nova` path uses the same GSP firmware. Which to follow is
  an open question in the main note; until then the MSI runs on its
  Intel GPU, which drives the panel anyway. The Pi's display (`vc4`,
  GPL-2.0-only: behaviour only) and 3D (`v3d`) are later work.

### Backlight

- **Linux:** `drivers/video/backlight/backlight.c`,
  `drivers/gpu/drm/drm_panel_backlight_quirks.c` (behaviour only),
  `drivers/acpi/acpi_video.c` (translate), `video_detect.c` (GPL
  with no version stated: treated as behaviour only),
  `drivers/gpu/drm/amd/display/amdgpu_dm/amdgpu_dm_backlight.c`
  (MIT);
  `Documentation/gpu/backlight.rst`,
  `Documentation/ABI/testing/sysfs-class-backlight`.
- **Today:** `Io.Backlight` with back ends: ACPI video, AMD's panel
  (`AmdGpu.Backlight`), Intel's
  (docs/architecture/laptop-platform.md, "The backlight").
- **Framework:** the backlight class with one rule taken from Linux's
  `video_detect.c`: several drivers can offer a backlight for the
  same panel (ACPI video, the GPU's native control, a vendor EC
  method), and exactly one is right per machine. The choice is a
  ranked decision with a DMI quirk table (native when the GPU driver
  is bound and the firmware says Windows 8 or later behaviour, ACPI
  video otherwise, vendor where a quirk says so), made by the class,
  so that only one device is published. Panel quirks (minimum
  brightness values per panel) follow Linux's table.
- **Gap:** the arbitration as a framework rule rather than start
  order; brightness restored by the class after a GPU driver restart.

## Sound

- **Linux:** `sound/hda/controllers/intel.c`,
  `sound/hda/codecs/realtek/alc269.c`, `sound/hda/codecs/hdmi/hdmi.c`,
  `sound/soc/soc-core.c`, `sound/core/jack.c`, `sound/usb/`
  (translate), `sound/soc/sof/` and `sound/soc/amd/acp/` (dual
  GPL-2.0/BSD: translate), `sound/soc/amd/ps/pci-ps.c` (behaviour
  only), `drivers/soundwire/bus.c` (dual), `sound/soc/codecs/`
  (per file: `tas2781-i2c.c` behaviour only);
  `Documentation/sound/hd-audio/notes.rst`,
  `Documentation/sound/soc/dapm.rst`,
  `Documentation/sound/designs/jack-controls.rst`,
  `Documentation/driver-api/soundwire/summary.rst`.
- **Today:** `Io.AudioOutput`, `Io.AudioInput`, `Io.AudioStreams`,
  HD Audio with codecs (`Drivers.HdAudio*`), AC'97, AMD's ACP digital
  microphones (`Drivers.AcpPdm*`), the Pi's HDMI audio
  (`Drivers.HdmiAudio*`), USB audio class 1.0
  (docs/architecture/sound.md). No jack detection, no HDMI or
  DisplayPort audio on the PC GPUs, no DSP firmware (SOF), no
  SoundWire, no smart amplifiers.
- **Framework:** laptop sound is several chips that only work
  together, so the class is built on composite nodes:
  - A **sound card** is a composite of: a controller (the HD Audio
    controller, AMD's ACP, Intel's DSP), one or more **codecs** (on
    the HD Audio link, on SoundWire, or on I2C), **amplifiers** (smart
    amplifiers on I2C or SPI with their own firmware and calibration:
    Cirrus CS35L41, TI TAS2781, common in thin laptops), digital
    microphones, and the **machine description** that says how they
    are wired (from ACPI: the codec's subsystem identifier, `_DSD`
    properties, the NHLT table on Intel, AMD's ACP configuration
    flags, SoundWire's `_ADR` and MIPI DisCo properties). A machine
    driver, or a table-driven generic one, binds the composite. Until
    every part has a driver the card doesn't appear, and Device
    Manager says which part is missing: that answers the usual "no
    sound on this laptop" question directly.
  - The **HD Audio codec** layer keeps Linux's shape: a generic
    parser that builds paths from the codec's widget graph, plus a
    fix-up table keyed by codec and subsystem identifier (pin
    configurations, amplifier GPIOs, the hundreds of laptop quirks in
    `alc269.c`). Parity here is table parity.
  - **Jack detection:** unsolicited responses from the codec (or a
    GPIO, or the USB-C port's audio accessory mode) become jack
    events: headphones, headset microphone, line out, HDMI and
    DisplayPort presence with the monitor's audio capabilities (ELD).
    The sound framework switches outputs on them by policy.
  - **HDMI and DisplayPort audio** is a sub-node of the GPU
    (the audio function and its link to the display side for ELD and
    hot plug), bound by the HDMI codec driver.
  - **DSP firmware** (SOF on Intel and newer AMD): the controller
    driver loads the firmware and a **topology** file that describes
    the pipelines, both through the firmware service; streams are then
    set up by messages to the DSP. The alternative on AMD's Ryzen
    7040 (the Framework) is the non-DSP path Linux's `ps` driver
    takes: PDM microphones (exists) and SoundWire links driven
    directly. The Framework 16's speakers and headphone jack are
    driven today through the HD Audio driver, and its microphones
    through the ACP driver (docs/architecture/sound.md).
  - **SoundWire** is a bus: a controller (inside ACP or Intel's DSP)
    enumerates peripherals with identifiers (`sdw:` manufacturer,
    part, class), which codec drivers bind to.
  - **USB audio:** class 2.0 and the quirk table (`sound/usb/quirks.c`
    is mostly per-device fixes for clocks, sample rates and
    interface layout).
- **Power and recovery:** codecs and controllers runtime-suspend
  when no stream runs (with the click-free sequences Linux uses:
  power down widgets in order, keep the jack sense alive through the
  controller's wake). Recovery restarts streams at the current
  position; the mixer's settings are replayed by the class; a DSP
  firmware crash gets a dump through the health reporter and a
  firmware reload.
- **User space sees:** `/dev/audioN` as now, plus jack events and the
  card's parts in the device tree.
- **Gap:** (3a built codec sub-nodes with generic, Realtek and HDMI
  codec drivers, jacks as properties and events, the display-audio
  composite and ACP's microphones as a sub-node) the card composite
  of controller, codec, amplifiers and microphones; automute and
  headset mode; the display side of GPU audio; HD Audio fix-up parity
  beyond the Framework and MSI boards, USB audio 2.0, SoundWire and SOF (needed for the
  MSI only if its codec is not on the HD Audio link, which has to be
  checked on the machine; needed for many other current laptops).

## Cameras

- **Linux:** `drivers/media/usb/uvc/` (translate),
  `drivers/media/v4l2-core/v4l2-dev.c` (translate),
  `drivers/media/mc/mc-device.c`,
  `drivers/media/pci/intel/ipu6/`, `ipu-bridge.c`,
  `drivers/media/pci/intel/ivsc/`, `drivers/media/i2c/ov2740.c`
  (behaviour only), `drivers/platform/x86/intel/int3472/`;
  `Documentation/driver-api/media/camera-sensor.rst`,
  `Documentation/admin-guide/media/ipu6-isys.rst`,
  `Documentation/userspace-api/media/v4l/v4l2.rst`,
  `Documentation/userspace-api/media/mediactl/`.
- **Today:** the camera framework and its ABI, the USB video class
  driver (docs/architecture/cameras.md). The Framework's camera is a USB
  one; the MSI's is expected to be (to be confirmed on the machine).
- **Framework:** USB cameras move to user mode. **MIPI cameras**
  (Intel IPU6 and later, AMD's ISP in the newest laptops, the Pi's
  camera connector) are the hardest composite in consumer hardware:
  a sensor on I2C; its power, clock and reset described by a separate
  ACPI device (INT3472) or by device-tree regulators and clocks; a
  receiver (CSI-2) and an image signal processor in the SoC, needing
  firmware; sometimes a privacy or visual-sensing controller in
  between that must be asked before the sensor is reachable; a lens
  motor and a privacy LED. On Linux the kernel exposes the raw
  pipeline and a user-space library (libcamera) with per-sensor
  tuning files runs it; without that, images are raw Bayer data.
  The framework side is: composite nodes for the pipeline, the
  provider registry for the sensor's supplies, dependency links from
  the firmware's graph (`_DSD` port and endpoint properties, or the
  bridge Linux builds from the SSDB buffer). The processing side
  (demosaicing, exposure and white balance loops) would be a
  user-mode service feeding the existing camera ABI.
- **Power and recovery:** a camera with no opener is powered off
  entirely (sensor rails off, receiver suspended); the privacy LED is
  wired or driven with the stream, never separately controllable
  from the stream by a program. Recovery drops frames and restarts
  the stream with the client's mode.
- **Gap:** MIPI pipelines are **out of scope for now** (neither
  laptop target needs one; the Pi's camera is optional hardware),
  but the three mechanisms they need (composites, providers, links)
  are designed in for the other classes, so they are not precluded.

## Platform and system devices

### RTC

- **Linux:** `drivers/rtc/rtc-cmos.c` (translate), `drivers/rtc/class.c`,
  `drivers/acpi/acpi_tad.c`; `Documentation/admin-guide/rtc.rst`.
- **Today:** the wall clock reads and writes the CMOS clock
  (`Kernel.WallClock`, `CallHardwareClockOffset`); the Pi 5's RTC is
  reached how its board support does it.
- **Framework:** a tiny class: read time, set time, set and cancel an
  **alarm** that can wake the machine. Drivers: the PC CMOS clock
  (with the ACPI FADT's century and alarm fields), the ACPI time and
  alarm device, UEFI's time services as a fallback, I2C clock chips
  on boards. The wake alarm is what scheduled wake-ups (updates at
  night, an alarm clock) need.
- **Gap:** alarms; the class shape.

### Watchdog

- **Linux:** `drivers/watchdog/watchdog_core.c`, `sp5100_tco.c`,
  `iTCO_wdt.c` (translate);
  `Documentation/watchdog/watchdog-kernel-api.rst`.
- **Today:** `Io.Watchdog` with a policy thread, the Pi's and QEMU's
  i6300ESB drivers (docs/architecture/diagnostics.md, "Hardware
  watchdogs"). Nothing for the laptops' chipset watchdogs (AMD's
  SP5100-family TCO on the Framework, Intel's TCO on the MSI).
- **Framework:** as now; the drivers become function drivers. The
  watchdog must keep being fed through driver restarts and module
  swaps (the feeder is core code, not a driver thread), and is
  stopped or stretched across suspend.
- **Gap:** the two chipset drivers.

### TPM

- **Linux:** `drivers/char/tpm/tpm_crb.c`, `tpm_tis_core.c`,
  `tpm-interface.c` (behaviour only), `eventlog/`;
  `Documentation/security/tpm/`.
- **Today:** none.
- **Framework:** a function driver on the ACPI node (`MSFT0101`, with
  the TPM2 table choosing the interface): the command response buffer
  interface for firmware TPMs (AMD's in the PSP, Intel's PTT: what
  both laptop targets are expected to have), the FIFO (TIS) interface on discrete chips over LPC,
  SPI or I2C. It offers the kernel: send a command and get the
  response, serialized, with localities; and on top a small set of
  operations (extend a PCR, get random bytes, seal and unseal) for
  the kernel's own users. The firmware's event log (from the UEFI
  table) is kept for attestation.
- **Power and recovery:** `TPM2_Shutdown(STATE)` before suspend to
  RAM and `TPM2_Startup(STATE)` after, or keys sealed to PCRs stop
  unsealing; a TPM that times out is retried with the specification's
  timeouts and otherwise marked failed (there is no reset short of a
  platform reset).
- **User space sees:** a TPM device for root and a trusted service
  (the TSS's resource manager model: one service owns it and
  multiplexes sessions), not raw access for every program.
- **Gap:** all of it. Needed for disk encryption keys and for
  measured boot later; not a boot blocker.

### Hardware random numbers and crypto engines

- **Linux:** `drivers/char/hw_random/virtio-rng.c` (translate),
  `core.c` (GPL with no version stated: treated as behaviour only),
  `drivers/crypto/ccp/` (AMD's PSP and crypto
  coprocessor; behaviour only);
  `Documentation/admin-guide/hw_random.rst`.
- **Today:** `Kernel.Random` (a ChaCha20 generator) seeded from the
  processor's instructions; `/dev/random`.
- **Framework:** an **entropy source** registration: a driver offers
  a read routine and a quality estimate; the kernel's generator mixes
  from all of them (the TPM, virtio-rng, a platform's generator on
  ARM), never trusts one alone, and never blocks on them after its
  first seeding.
- **Crypto engines:** **out of scope.** On consumer hardware the
  processor's own instructions (AES-NI, SHA extensions, ARMv8
  cryptography) outrun the coprocessors, and the system's crypto is
  in libraries that use them. AMD's PSP matters as a firmware loader
  for the GPU and as the fTPM's home, not as a crypto engine.
- **Gap:** entropy source registration; virtio-rng.

### Power supplies and charging

- **Linux:** `drivers/power/supply/power_supply_core.c` (behaviour
  only), `cros_charge-control.c` (translate),
  `cros_usbpd-charger.c`, `drivers/acpi/battery.c`, `ac.c`;
  `Documentation/power/power_supply_class.rst`,
  `Documentation/ABI/testing/sysfs-class-power`.
- **Today:** ACPI batteries and AC, the Framework EC's charge limit
  (`Power.Platform`, `Drivers.FrameworkEc`), battery state in the
  platform ABI; gamepads report their own batteries.
- **Framework:** a **power supply** class: each supply has a kind
  (battery, mains, USB-C port, wireless, a peripheral's battery) and
  properties (status, capacity, energy or charge now and full and
  design, voltage, current or power, cycle count, health,
  temperature, technology, model, serial) and optional controls
  (charge thresholds, charge behaviour: auto, inhibit, force
  discharge). Sources: ACPI, EC drivers, the Type-C connector class
  (a port as a supply with its contract), HID devices and Bluetooth
  devices with battery reports. The system's "on battery" state and
  remaining time are computed by the class from all system supplies,
  which is what power policy (profiles, ASPM policy, display dimming)
  listens to.
- **Gap:** the class (today's battery state is one record for one
  battery); peripheral batteries.

### Thermal, fans and hardware monitoring

- **Linux:** `drivers/thermal/thermal_core.c`, `drivers/hwmon/hwmon.c`
  (behaviour only), `k10temp.c`, `cros_ec_hwmon.c`, `pwm-fan.c`
  (translate), `coretemp.c`, `drivers/acpi/thermal.c`,
  `fan_core.c`, `drivers/acpi/dptf/`;
  `Documentation/driver-api/thermal/sysfs-api.rst`,
  `Documentation/hwmon/sysfs-interface.rst`.
- **Today:** `Power.ThermalZones` (ACPI zones with passive and
  critical trip points), `Power.Cooling`, ACPI fans, the Framework
  EC's fans and temperatures, the Pi's fan
  (docs/architecture/clock-power-processors.md, "Thermal zones").
- **Framework:** two small classes, as now but open to drivers.
  **Sensors of the machine** (temperature, fan speed, voltage, power:
  Linux's hwmon): any driver publishes readings with labels (the
  processor's own sensors, NVMe, GPUs, the EC, Wi-Fi cards).
  **Thermal zones and cooling devices:** a zone is a temperature with
  trip points; a cooling device is anything with a range of states
  (a fan, the processor's frequency limit, a GPU's power limit, the
  backlight, a charger's current); the binding between them comes
  from ACPI (`_PSL`, `_ALx`) or device-tree maps, and the governor
  (step-wise by default) is the framework's. On both laptops the EC
  runs the fans itself and the system only sets policy (the platform
  profile), which is the right default: the framework must be able
  to *not* control fans. The critical trip point shuts the machine
  down in an orderly way; that path must not depend on any driver
  that can be restarting.
- **Gap:** driver-published sensors (processor, NVMe, GPU);
  cooling-device registration by drivers.

### Processor frequency and idle

- **Linux:** `drivers/cpufreq/cpufreq.c`, `intel_pstate.c` (behaviour
  only), `amd-pstate.c` (translate), `acpi-cpufreq.c`,
  `drivers/acpi/cppc_acpi.c`, `drivers/cpuidle/cpuidle.c`,
  `drivers/idle/intel_idle.c`, `drivers/acpi/processor_idle.c`;
  `Documentation/admin-guide/pm/cpufreq.rst`, `amd-pstate.rst`,
  `intel_pstate.rst`, `cpuidle.rst`.
- **Today:** `Power.PerformanceStates` (CPPC, hardware-managed
  performance states with an energy preference),
  `Power.HardwareFeedback` and `Kernel.ProcessorPerformance` (hybrid
  processors), `Kernel.IdleStates` with ACPI and architecture idle
  states (docs/architecture/clock-power-processors.md,
  docs/architecture/scheduling.md).
- **Framework:** these are not device drivers in the sense of this
  design: they have no device node to stop or restart, they run on
  every processor at raised level, and the scheduler calls them
  directly. They stay **core** code with tables, outside the module
  and recovery machinery. What the framework contributes is inputs:
  the platform profile and the power supply state set the energy
  preference; device **latency constraints** (a sound stream or a
  USB isochronous endpoint asking that wake-up latency stay under a
  bound, Linux's PM QoS) limit how deep idle states may go.
- **Gap:** latency constraints from drivers (main note, "Power
  management"); parity audits of the AMD and Intel paths against
  `amd-pstate.c` and `intel_pstate.c` on the two laptops.

### Suspend, resume and modern standby

- **Linux:** `kernel/power/suspend.c`, `drivers/base/power/main.c`,
  `drivers/acpi/sleep.c`, `drivers/acpi/x86/s2idle.c` (behaviour
  only), `drivers/platform/x86/amd/pmc/pmc.c` (translate),
  `pmc-quirks.c`, `drivers/platform/x86/intel/pmc/core.c` (behaviour
  only); `Documentation/driver-api/pm/devices.rst`,
  `Documentation/admin-guide/pm/sleep-states.rst`,
  `suspend-flows.rst`, `Documentation/power/suspend-and-interrupts.rst`,
  `Documentation/firmware-guide/acpi/lpit.rst`,
  `Documentation/ABI/testing/sysfs-amd-pmc`.
- **Today:** suspend to RAM and suspend to idle with staged power
  handlers (`Io.PowerManagement`), the low-power standby calls
  (`Io.LowPowerStandby`, `Power.StandbyCalls`), AMD's PMC
  (`Drivers.AmdPmc`) (docs/architecture/interrupts-acpi.md, "Suspend
  to RAM", "Suspend to idle").
- **Framework:** the stage numbers become tree order plus dependency
  links (main note, "Power management"), with Linux's phases kept
  because drivers need them: prepare, suspend, late suspend (after
  which the device raises no interrupts except wake ones), "no
  interrupts" suspend, and the mirror on resume. For **modern
  standby** (s0ix: the platform's deepest idle state reached from
  suspend to idle) the framework's part is making sure every device
  is in the state the firmware demands: the low-power idle `_DSM`
  gives a **constraint list** (device, minimum D-state), and after
  suspending devices the framework checks each constraint against the
  node's actual state and reports violators by name. Then, after
  resume, the platform driver's residency counters (AMD's PMC, Intel's
  PMC and the LPIT table's counters) say whether the deep state was
  reached. Both are in Linux (`s2idle.c`'s constraint check and
  `pm_debug_messages`; `amd_pmc`'s `s0i3` statistics) and together
  they turn "the laptop drains overnight" into a named device.
- **Gap:** the constraint check tied to nodes; residency reporting in
  the suspend log; hibernation is **out of scope** in this note (it
  is a memory management feature first).

### IOMMU

- **Linux:** `drivers/iommu/amd/iommu.c`, `drivers/iommu/intel/iommu.c`,
  `drivers/iommu/dma-iommu.c`, `drivers/iommu/iommufd/` (behaviour
  only); `Documentation/arch/x86/iommu.rst`,
  `Documentation/userspace-api/iommufd.rst`,
  `Documentation/core-api/dma-api.rst`, `dma-api-howto.rst`,
  `Documentation/core-api/swiotlb.rst`.
- **Today:** interrupt remapping and DMA remapping on both vendors'
  IOMMUs (docs/architecture/iommu.md): domains (identity, translated,
  blocking), groups from aliases, quirks and ACS, reserved regions
  (RMRR, IVMD, the interrupt window, PCI windows), strict and lazy
  invalidation, faults read on a thread and reported per function,
  fencing into the blocking domain, hot plugged functions always
  translated, `iommu=off|pt|on`. `Io.Dma` gives translated functions
  device addresses of their domain; AHCI, xHCI isochronous streams and
  virtio-gpu map their requests' pages. Graphics (Intel, AMD) gets the
  identity domain: those drivers hand out physical addresses.
- **Framework:** DMA remapping is the base of three things in this
  design: fencing a failed device in recovery, confining user-mode
  drivers' devices, and protecting against hostile devices on
  external ports. What must be written, in the core:
  - page tables for both IOMMUs (and SMMUv3 if an ARM target with
    one appears; the Pi 5 has none usable for this), domains,
    device-to-domain attachment by requester identifier including
    aliases (PCIe-to-PCI bridges, devices that use another function's
    identifier: Linux's alias quirks), command queues and
    invalidation, fault reporting routed to the node;
  - **groups** computed from topology and access control services;
  - reserved regions from firmware (RMRR on Intel, IVMD on AMD: memory
    a device must keep reaching, such as a USB controller's legacy
    emulation area or a GPU's stolen memory) mapped one-to-one, plus
    the interrupt message window;
  - the **DMA service** modes (main note, "The DMA service"): a
    kernel driver's device is in *pass-through* by default (one-to-one
    mapping of all memory, no cost, no protection), in a *translated*
    domain when it is external-facing or the user asks for strict
    mode (`iommu=strict`), and always moved to a *blocking* domain
    when fenced. `AllocateDmaBuffer` and the streaming-map routines
    keep their signatures: in a translated domain `DeviceAddress`
    becomes an address in the domain instead of a translated physical
    address, which is why drivers must already use `DeviceAddress`
    and never `Physical` (to be checked with a build rule);
  - firmware hand-over: Intel's DMAR "opt-in" flag and AMD's
    equivalent say the firmware protected the pre-boot environment;
    the kernel must enable translation before bus mastering is
    turned on for external ports.
- **Power and recovery:** IOMMU state is rebuilt after suspend to RAM
  (both parts, `ResumeInterruptRemapping`).
- **Gap:** the real-hardware default (off until tried on the
  laptops), the GPU drivers' mapping, user-mode DMA grants, ATS and
  PASID, the fault interrupts (polled), AMD's `ivrs_*` overrides; the
  node-owned DMA service of the main note ("The DMA service") is not
  there yet: drivers still pass `TDmaAttributes`.

### NFC, fingerprint readers, smart cards

- **Linux:** NFC: `net/nfc/core.c` (translate),
  `drivers/nfc/nxp-nci/i2c.c` (behaviour only),
  `Documentation/networking/nfc.rst`,
  `Documentation/driver-api/nfc/`. Fingerprint readers and smart card
  readers have no kernel drivers: libfprint and pcsc-lite with the
  CCID driver talk USB (and SPI, for some readers) from user space.
- **Today:** none.
- **Framework:** all three are user-mode drivers with user-mode
  services (user-mode note). NFC controllers are I2C devices speaking
  NCI; the driver host holds an I2C grant and the service speaks NCI
  to it. Fingerprint: a `fingerprint` service (enrol, verify,
  identify, list and delete templates, with templates stored
  per user and never leaving the service) used by the login screen
  and the lock screen; readers that match on the chip keep templates
  themselves. Smart cards: a service with the PC/SC interface, which
  is what ported software expects.
- **Power and recovery:** readers are powered only while a client
  waits for a finger or a card (USB selective suspend with remote
  wake where the reader supports presence detection). A driver
  restart cancels the operation in progress; the service reports
  "try again".
- **Gap:** all of it; the Framework 16's fingerprint reader is the
  one present on a target. NFC: none of the targets; lowest priority.

### Keyboard backlight and RGB lighting

- **Linux:** `drivers/leds/led-class.c`, `led-class-multicolor.c`
  (behaviour only), `drivers/leds/leds-cros_ec.c`,
  `drivers/platform/chrome/cros_kbd_led_backlight.c` (translate),
  HID lighting drivers (`drivers/hid/hid-lg-g15.c`, `hid-asus.c`,
  `hid-steelseries.c`; translate), and user space (OpenRGB) for most
  RGB hardware; `Documentation/leds/leds-class.rst`,
  `leds-class-multicolor.rst`,
  `Documentation/ABI/testing/sysfs-class-led`.
- **Today:** `Io.KeyboardBacklight` with the Framework's QMK/VIA
  keyboards (`Drivers.QmkKeyboardBacklight`, `Drivers.QmkVia`) and the
  EC's backlight; keyboard indicator lights
  (`Drivers.UsbKeyboardLights`).
- **Framework:** a **lights** class: a light has a function name
  (keyboard backlight, a keyboard's per-key or per-zone lighting,
  caps lock, a power or charging indicator, a light bar, a privacy
  LED), a brightness range, optionally colour (RGB per light, or a
  zone map with a count and layout for per-key devices), and
  optionally hardware effects by name. The class remembers what was
  set and replays it after resume and after a driver restart. HID's
  standard lighting usage page (LampArray) gives a generic driver for
  devices that implement it; the rest are vendor drivers, in user
  mode. The MSI's SteelSeries per-key keyboard is a USB HID device
  driven this way.
- **Power and recovery:** lights go off with the display by policy
  and at suspend; restored on resume by the class.
- **User space sees:** `/dev/lights` (list, get, set), behind the
  settings pages and for programs that want effects.
- **Gap:** the class generalising today's keyboard backlight path;
  the MSI's keyboard.

### Firmware update

- **Linux:** `drivers/firmware/efi/capsule-loader.c`,
  `drivers/base/firmware_loader/sysfs_upload.c` (behaviour only),
  `drivers/firmware/efi/esrt.c` (translate),
  `drivers/thunderbolt/nvm.c`, `drivers/nvme/host/ioctl.c` (firmware
  download and commit through pass-through), and in user space fwupd
  with the Linux Vendor Firmware Service;
  `Documentation/ABI/testing/sysfs-firmware-efi-esrt`,
  `Documentation/driver-api/firmware/fw_upload.rst`.
- **Today:** none. (Loading firmware *into* devices at start is the
  firmware service and exists: `Io.Firmware`.)
- **Framework:** three paths, all driven by one user-mode updater:
  1. **UEFI capsules** for system firmware and anything the firmware
     can flash itself (the usual path for laptop firmware; the Framework's
     updates are published this way). The
     kernel exposes the ESRT (which firmware components exist, their
     versions, the last attempt's status; read from the UEFI
     configuration table at boot) and the updater stages a capsule
     either through the `UpdateCapsule` runtime service
     (`Firmware.UefiRuntime` already wraps runtime services) or, more
     robustly, as a file on the ESP with the `OsIndications` variable
     set, which the firmware processes at the next boot.
  2. **Device update protocols** from user mode over grants or
     pass-through: NVMe firmware download and commit, USB DFU, HID
     vendor protocols (docks, keyboards, receivers), Thunderbolt and
     USB4 router and retimer NVM, the ChromeOS EC's flash commands.
     Each is a plugin of the updater, as in fwupd.
  3. **Driver-assisted upload** for devices only their kernel driver
     can flash: the driver registers an upload target (prepare,
     write, poll, cancel), and the updater writes the image to it.
  Safety rules in the updater: mains power or battery above a
  threshold, no suspend during a flash (a power hold), the device's
  driver told to stand aside (the node is put in an "updating" state:
  no runtime suspend, no recovery ladder), versions and signatures
  checked against the metadata before anything is written.
- **User space sees:** `firmware list/update`, a Control Panel page,
  and the device event stream for progress.
- **Gap:** all of it. Whether to consume LVFS metadata and cabinet
  files directly (they are public; Framework publishes
  there, and whether MSI does for this machine is to be checked) is an open question in the main note.

### Hardware errors

Covered in the main note ("Hardware error records"). Sources: machine
checks (the exception stub exists; decoding the banks and surviving
corrected errors does not), PCIe AER and DPC (above), ACPI's
firmware-first errors (the HEST, BERT and generic error source tables;
Linux's `drivers/acpi/apei/ghes.c`), IOMMU faults, NVMe and SATA health
warnings, memory errors reported by the firmware. Linux references:
`arch/x86/kernel/cpu/mce/core.c`, `Documentation/admin-guide/RAS/`,
`Documentation/firmware-guide/acpi/apei/`.

## virtio and other guest devices

- **Linux:** `drivers/virtio/virtio.c`, `virtio_input.c` (behaviour
  only), `virtio_pci_modern.c`, `virtio_ring.c`, `virtio_balloon.c`
  (translate), `drivers/block/virtio_blk.c` (behaviour only),
  `drivers/net/virtio_net.c`, `drivers/char/virtio_console.c`,
  `drivers/char/hw_random/virtio-rng.c`, `sound/virtio/` (translate),
  `drivers/gpu/drm/virtio/` (MIT), `fs/fuse/virtio_fs.c`;
  `Documentation/driver-api/virtio/virtio.rst`. The virtio
  specification itself (OASIS) is the primary reference and is freely
  usable.
- **Today:** `Drivers.VirtioPci` (the modern PCI transport),
  `Drivers.VirtioBlock`, `Drivers.VirtioNet`, `Drivers.VirtioGpu*`,
  `Drivers.VirtioUsedRing`. No MMIO transport (so QEMU's ARM `virt`
  machine lists its virtio-mmio devices without driving them,
  docs/architecture/aarch64.md), no rng, input, console, balloon,
  sound or file system.
- **Framework:** virtio is a bus with two transport drivers (PCI,
  MMIO); each creates a virtio device node with identifier
  `virtio:dDDDDvVVVV`, and device drivers bind to those and never see
  the transport. Queues, feature negotiation and the reset and status
  dance are the bus's. Since QEMU is where every framework feature
  is tested first, the missing device types matter more than their
  consumer relevance suggests:

  | Device | Tests it enables |
  |---|---|
  | virtio-rng | the entropy source registration; the first user-mode PCI driver (phase U5) |
  | virtio-input (keyboard, mouse, tablet, multi-touch) | the input class's capabilities, touchscreen and pen events with no hardware; a user-mode input driver |
  | virtio-console | a second serial path; a host channel for test control |
  | virtio-sound | jack events, several streams, capture, with no real codec |
  | virtio-balloon | memory pressure tests driven from the host |
  | virtio-fs or 9p | sharing a host directory, which would speed up the test loop (no disk image rebuild) |
  | virtio-mmio transport | the device-tree path on ARM `virt` |
  | virtio-iommu | DMA remapping tests on ARM `virt` |

- **Power and recovery:** virtio's reset is cheap and complete, so
  these are the reference devices for the recovery tests in the main
  note. QEMU can also inject what real hardware does rarely: PCIe
  AER errors (`pcie_aer_inject_error`), device hot unplug, an NVMe
  device with fault injection, `intel-iommu` and `amd-iommu`.
- **Other hypervisors:** Hyper-V's VMBus devices and VMware's are
  **out of scope**: QEMU/KVM is the test platform, and virtio works
  under others too.
- **Gap:** the virtio bus as a node layer; the MMIO transport; the
  devices in the table, in that order of usefulness.

## Driver gaps by target machine

Drivers (not framework features) that the survey shows are missing,
per target, from the entries above. "Blocks" says what the user loses.

| Machine | Missing | Blocks |
|---|---|---|
| Framework 16 (Ryzen 7040) | fingerprint reader (Goodix, USB) | fingerprint login |
| | SP5100 TCO watchdog | hang recovery by reboot |
| | AMD fTPM (CRB) | disk encryption keys, measured boot |
| | AMD PMF (platform profiles and power sliders), if the EC's own modes are not enough | profile switching parity with Linux |
| | DisplayPort and HDMI audio on the Radeon GPUs | sound over the monitor cable |
| | AMD sensor fusion hub (if the machine's sensors are behind it) | ambient light and accelerometer by that path; to be checked on the machine |
| | SMBus controller (PIIX4-compatible) | memory module data, some sensors |
| MSI Raider GE76 (Alder Lake) | NVIDIA RTX 3060 | discrete rendering; external displays wired to it (the HDMI and mini-DisplayPort outputs on this class of machine usually are: to be checked) |
| | UCSI | USB-C port state and Power Delivery information |
| | MSI EC and WMI | fan modes, battery thresholds, function-key switches |
| | SteelSeries per-key keyboard lighting | keyboard RGB |
| | Intel TCO watchdog, Intel PTT (CRB) | as above |
| | Intel PMC (residency counters) | diagnosing standby drain |
| | Realtek card reader, if fitted | SD cards |
| | HDMI and DisplayPort audio on the Intel GPU | sound over the monitor cable |
| | I801 SMBus | memory module data |
| Raspberry Pi 5 | Broadcom Wi-Fi (brcmfmac over SDIO) and Bluetooth (UART) | all wireless |
| | VC4 display and V3D | accelerated graphics, mode setting beyond the firmware's |
| | DWC2 (the USB-C port as host or device) | minor |
| | camera and display connectors (CSI/DSI through RP1) | optional hardware |
| QEMU | EHCI; virtio-mmio; the virtio devices listed above | test coverage |
| Common hardware beyond the targets | Intel I225/I226 Ethernet; Qualcomm Wi-Fi; USB Ethernet docks; USB audio class 2; UAS; printers; USB serial | everyday peripherals |

Items marked "to be checked on the machine" are assumptions from the
class of hardware, not from reading that machine; the automated driver
audit of the main note ("every node with its driver, and every node
without one") replaces them with facts once device nodes exist.

## Out of scope, in one place

| Not planned | Reason |
|---|---|
| SR-IOV | the system is not a hypervisor |
| OHCI and UHCI host controllers | USB 1.1 devices work through hubs' transaction translators on xHCI and EHCI |
| Firmware-managed Thunderbolt (ICM) | both targets use the software connection manager |
| Thunderbolt networking between hosts | niche |
| Smart battery subsystem, port multipliers, legacy IDE, floppy, parallel ports | obsolete hardware |
| PS/2 touchpad protocols (Synaptics, ALPS, Elan) | modern laptops use I2C-HID; revisit if a target has one |
| UFS | no target has it |
| Zoned block devices, self-encrypting drives, inline encryption | server or niche features |
| WWAN modems | no target has one; the class shape is recorded |
| MIPI camera pipelines | no laptop target needs one; mechanisms are designed in |
| Crypto engine drivers | processor instructions are faster on this hardware |
| Wake on wireless and wake on Bluetooth | later, after ordinary wake sources |
| Firmware attributes (BIOS settings from the system) | later |
| Hyper-V and VMware guest devices | QEMU/KVM is the test platform |
| Full common-clock, regulator and pin-mux frameworks | the Pi 5 needs little; a provider registry covers it |
| Hibernation | a memory management project first |
| InfiniBand, Fibre Channel, SAS, server management controllers (IPMI), EDAC memory controllers, NVDIMM | not consumer hardware |
