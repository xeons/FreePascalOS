# Driver framework: loadable, replaceable drivers (DRAFT design)

<!-- summary: DRAFT: device nodes, matching, dependencies, composite and sub-nodes, modules, the KPI, hot swap, recovery, health reporters, power management, the DMA and firmware services, checking mode, migration; index of the parts (classes, user mode, comparison, Device Manager) -->

Status: **DRAFT. A design under discussion; the first parts of its
migration are built** ("Status", before the migration plan, says
which; what exists is described in [device-nodes.md](device-nodes.md)).
This note describes how drivers move out of the kernel image into
modules the kernel loads, unloads and replaces while it runs, and the
framework they are written against. The open questions are listed at
the end.

## Parts of this design

The design is split over five files. This one is the overview and the
kernel-mode framework; start here.

| Part | Holds |
|---|---|
| **This note** | goals; which drivers stay in the kernel; the device model (nodes, matching, dependencies, composite nodes, sub-nodes, class devices); framework services (interrupts, DMA, firmware, request queues); modules and the kernel programming interface; hot swap; recovery, health reporters and hardware error records; power management; checking mode; translating Linux drivers; boot flow; control; how today's code differs; the migration plan; open questions |
| [Device classes and buses](driver-framework-classes.md) | a survey of every driver class Linux has for consumer hardware, checked against this framework: what each class needs, what the kernel has today, the gaps and their design, what is out of scope, and the missing drivers per target machine |
| [User-mode drivers](driver-framework-user-mode.md) | which drivers run in user mode and why; driver hosts; device grants (registers, ports, configuration space, interrupts, DMA through the IOMMU, bus grants); the relay; the protocol (control channel, request rings, buffers, cancellation, versions); restart; the performance budget; tracing, record and replay, checking, fault injection; packaging, signing and match rules; `libdriver`; the migration phases U0 to U6 |
| [User-mode drivers: U1 as built](driver-framework-user-mode-u1.md) | what stage U1 built (USB interface grants with bus rings and their transfer policy, keyboard light and game controller classes through the relay, the driver index from package manifests, dual mode and its switching, qmk-backlight and gamepad-vendor in user mode, the usbtest driver), its tests, interrupt to event latency in both modes, what to try on real hardware, and the corrections to the design |
| [User-mode drivers: U0 as built](driver-framework-user-mode-u0.md) | what stage U0 built (the driver ABI, rings, grants and interrupt objects, the relay, driver service and `driverhost`, `libdriver`, checking and fault injection, the test device), its tests and measured latency, what confinement still lacks, and the corrections to the design |
| [What other systems do](driver-framework-comparison.md) | Windows, macOS, FreeBSD, Fuchsia, seL4, Genode, MINIX 3, QNX, Haiku, Redox and Linux's newer pieces: what is adopted and why, what is rejected and why, with sources |
| [Device Manager](driver-framework-device-manager.md) | the graphical Device Manager and the `devices` and `drivers` commands: views, per-device and per-driver detail, status codes, actions with impact preview, permissions, undo, the timeline, the report, the kernel and service interfaces behind them, and what can be built before the overhaul |

Sections of this note marked **(added by the survey)** were written
when the classes were gone through; they are as much draft as the
rest.

## Why

Today every driver is compiled into `kernel.elf`: 454 of the kernel's
1159 units are drivers, and the image is about 15 MB. `Io.Startup`
starts them with hand-written calls (`InitializeNvmeControllers`,
`InitializeHdAudioControllers`, ...), one after another, whether the
machine has the hardware or not. That costs:

- **Boot time and memory** for drivers a machine never uses (the
  Raspberry Pi's drivers on a laptop, MediaTek Wi-Fi on an Intel one).
- **No way to switch one off.** A driver that powers off the Framework
  Laptop 16 can only be avoided by rebuilding the kernel. There is no
  "boot without the Wi-Fi driver" and no safe mode.
- **No way to update one.** Fixing one driver means a new kernel, a
  reboot and, on a live stick, a reflash.
- **Unclear boundaries.** A driver can call any kernel routine and touch
  any kernel variable, so nothing says what a driver may depend on, and
  nothing checks that it gave everything back.

## Goals

1. Drivers are built as separate **modules** (`.fmod` files) and loaded
   only for hardware that is present.
2. A module can be **unloaded and replaced while the system runs**
   (hot swap), as long as nothing that cannot wait depends on it.
3. The machine still boots from NVMe, SATA, USB sticks and the network
   with no driver compiled in.
4. A driver can be **disabled** from the boot menu or a kernel option,
   and there is a **safe mode** that loads only what booting needs.
5. Everything a driver takes from the kernel is **tracked**, so
   unloading it gives every resource back, and a leak is reported
   instead of silently kept.
6. Drivers are **recoverable**: a driver that hangs, faults or loses its
   device is reset and restarted (with a fresh copy of its module) while
   the rest of the system keeps running. It is disabled only after
   repeated failures, and the user is told. See "Recovery".
7. Drivers that don't need the kernel's speed run **in user mode**
   (cameras, fingerprint readers, RGB lighting, printers, vendor
   gamepads), each in a process that can be ended and restarted
   whatever it did. This is a first-class part of the design, not an
   afterthought: see [User-mode drivers](driver-framework-user-mode.md).
8. Drivers reach **full parity with Linux** for the hardware they
   drive: the same field values, command sequences and quirks. They
   are translated from Linux where the licence allows (MIT, BSD, ISC,
   GPL-2.0-or-later, GPLv3, or dual-licensed with one of those) and
   written from the behaviour of GPL-2.0-only code otherwise. The
   framework must therefore be able to express what Linux drivers do:
   see "Translating Linux drivers".
9. The **interrupt-level rules** are the framework's, not each
   driver's: an interrupt handler never signals an event, takes an
   ordinary lock, logs, waits or allocates; it queues a deferred call.
   Long work runs in worker threads. The framework's interfaces are
   shaped so the right way is the short way (see "Interrupts and
   deferred work"), and `make interrupt-handler-check` keeps checking
   it.
10. A person can **see and control** all of it: every device, its
    driver, its state and the reason for it, and every action the
    framework can take. See [Device Manager](driver-framework-device-manager.md).

The design is judged against real machines: the Framework Laptop 16
(Ryzen 7040, Radeon 780M and RX 7700S, Intel AX210, USB4, an I2C-HID
touchpad, the Framework embedded controller), the MSI Raider GE76
(Alder Lake, an RTX 3060, Killer Wi-Fi), the Raspberry Pi 5, QEMU, and
common consumer hardware beyond them
([class survey](driver-framework-classes.md), "Driver gaps by target
machine").

Non-goals for the first version: a binary interface that stays stable
across kernel versions (see "Interface stability"); third-party drivers
the project doesn't build; and keeping open device handles alive across
a driver swap.

## What other systems do

| | Linux | Windows | macOS | What we take |
|---|---|---|---|---|
| Module format | ELF relocatable `.ko`, linked at load | PE `.sys` image | Mach-O kext, now prelinked "kernel collections" | ELF relocatable, linked at load (like Linux) |
| Matching | `modalias` strings, `depmod` index, udev runs `modprobe` | INF files, hardware and compatible IDs, ranked | `IOKitPersonalities` dictionaries, probe scores | A manifest in the module, an index built at install (like depmod), ranked IDs (like Windows) |
| Boot drivers | initramfs, or built in (`=y`) | boot-start drivers loaded by the boot loader | the boot kernel collection | **The boot loader loads a "boot set" from the ESP** (like Windows' boot-start drivers and Linux's initramfs) |
| Device model | bus, device, driver; `probe`/`remove` | device stack: bus driver, function driver, filters; Plug and Play and power requests | IOService matching, start and stop, a registry tree | A device tree with bus, function and filter drivers, start/stop/remove (NT-like, our names) |
| Resource tracking | `devm_*` managed resources | framework objects owned by parents | IOKit retain and release | **A resource ledger per driver and per device** (like `devm`) |
| Unload safety | module reference counts, `try_module_get` | rundown protection, reference counts | retain counts | Rundown protection per device and per module, plus a grace period before code is freed |
| User-mode drivers | FUSE, uio, vfio | user-mode driver framework | DriverKit (system extensions) | Driver hosts with device grants and a kernel relay ([user-mode part](driver-framework-user-mode.md)) |
| Dependencies | device links, `fw_devlink`, deferred probe | dependency declarations, bus-reported relations | matching on providers; the power plane | Dependency links from firmware; a node waits for named suppliers |
| Health and recovery | devlink health reporters, per-subsystem resets, AER recovery | display timeout recovery; restart of user-mode hosts | restart of driver extensions | Health reporters and one recovery ladder for every class |
| Runtime power | runtime PM | idle power policy per stack, a power framework for components | power plane with idle timers | Use counts, idle delays, power domains, the function driver as policy owner |
| Checking | KASAN, lockdep, fault injection, dma-debug | Driver Verifier | | A checking mode per driver, with fault injection |
| Signing | module signatures, lockdown | driver signing | notarized system extensions | Module signatures checked by the kernel; required with a kernel option |

This table is the short form. FreeBSD, Fuchsia, seL4, Genode, MINIX 3,
QNX, Haiku and Redox, the reasons for each choice, and the ideas
considered and rejected are in
[What other systems do](driver-framework-comparison.md).

## Which drivers stay in the kernel

A driver does not have to be compiled in to be there at boot. Linux
reads its storage drivers from the initramfs, which the boot loader put
in memory next to the kernel. Windows' boot loader loads the
"boot-start" drivers itself. Our UEFI loader already reads files from
the ESP and hands the kernel a RAM disk (`MemoryRegionRamDisk` in
`Boot.Information`). The same path can hand it the boot drivers.

So the question isn't "is it needed at boot" but "can the kernel run
without it, even for a moment". Three classes:

### Core: always in the kernel image

What has to be there before any module can be linked, or that every
module relies on:

- memory, the scheduler, threads, synchronization, clocks and timers;
- the hardware layer: interrupt controllers (APIC, I/O APIC, the GIC),
  the HPET and the architectural timers, the IOMMU (interrupt and DMA
  remapping, docs/architecture/iommu.md);
- processor frequency and idle state code, which the scheduler calls
  at raised level and which has no device to stop or restart;
- firmware tables: ACPI and its AML interpreter, the device tree; the
  ACPI embedded controller's operation region handler, which AML
  needs before most of the namespace can be evaluated;
- the PCI core: configuration space, enumeration, resources, MSI and
  hot plug;
- the I/O core: the device tree and its manager (below), block devices,
  partitions, device files, the VFS, the network stack and the sound and
  graphics frameworks (not their hardware drivers);
- the firmware framebuffer console and the serial debug port, so a
  failure before any driver is loaded can still be seen;
- the module loader, the driver index and signature checking;
- the device relay, the kernel's side of every user-mode driver;
- the hardware watchdog's feeder and the critical-temperature
  shutdown path, which must not depend on anything that can be
  restarting.

### Boot set: modules the boot loader loads

Drivers the system volume needs. They are modules like any other but
come from the ESP, loaded by the boot loader with the kernel:

- storage controllers: NVMe, AHCI, virtio-blk, the SD/eMMC host
  controllers on the Pi;
- USB: xHCI (and EHCI/DWC2 where present), the hub driver, USB mass
  storage, USB HID (a keyboard for the boot menu, the debug shell and a
  disk password later);
- the system volume's file system;
- the network card drivers when booting from the network;
- PS/2 keyboard and the boot console's input.

The list is a plain file on the ESP (`\FreePascalOS\boot\boot-set`),
written by the build and by the installer for each machine, so a
Framework's stick carries NVMe and xHCI, not every storage driver ever
written. A generic live image carries them all; it is still far smaller
than the whole kernel.

A boot-set module **can** be replaced while running, with one limit: a
driver under the mounted system volume can't be stopped, because the
code that would load its replacement lives on that volume. Replacing
the NVMe driver of the system disk needs a reboot, as it does on every
other system. A USB stick that isn't the system volume can have its
driver swapped like anything else.

### Demand set: everything else

Loaded when a device that needs it appears, from
`/lib/modules/<kernel version>/` on the system volume:

- Wi-Fi, Bluetooth, Ethernet when not booting from the network;
- sound (HD Audio, USB audio, HDMI audio, the AMD microphones);
- GPUs (Intel, AMD, NVIDIA), cameras;
- I2C, GPIO, I2C-HID touchpads, the embedded controllers, the
  laptop platform drivers, USB4;
- gamepads, serial adapters, everything else.

Devices that appear before the system volume is mounted wait for it,
the way firmware requests already do (`Io.Firmware` holds them until
`WaitForSystemVolume`). When the volume arrives, the device manager
looks up drivers for every waiting device. A touchpad's driver therefore
loads a second or two later than today, which nobody will see.

### Built in for development

Every module can still be compiled into the kernel image with a build
switch (`make BUILTIN=nvme,xhci`, or `BUILTIN=all` for one image like
today's). This is Linux's `=y` against `=m`. The source is the same: a
module's entry routine is called from the built-in table instead of by
the loader. QEMU tests can keep running from a single image while the
module path is being built.

## The device model

Today each driver walks the PCI list, the ACPI namespace or the USB
ports itself and claims what it recognizes. Modules need the opposite:
the kernel finds devices, and asks drivers about them.

### Device nodes

Every device the kernel knows about is a **device node** in one tree:

```
root
├─ ACPI \_SB_                      (the platform)
│  ├─ PCI root 0000:00
│  │  ├─ 00:14.0 xHCI              function driver: xhci
│  │  │  └─ USB port 1-5           bus: usb, function driver: bluetooth-usb
│  │  ├─ 00:15.0 LPSS I2C          function driver: intel-lpss-i2c
│  │  │  └─ I2C 0x2C TPD0          function driver: i2c-hid, filter: touchpad
│  │  └─ 02:00.0 NVMe              function driver: nvme
│  │     └─ namespace 1            → /dev/disk0
│  └─ \_SB_.GPI0 (INTC1055)        function driver: intel-gpio
└─ device tree /soc (Pi 5)
```

A node records:

- the **bus** that found it and its location (PCI address, USB port
  path, ACPI path, device-tree path);
- its **identifiers**, most specific first, in one text form for every
  bus:
  - PCI: `pci:v8086d51E8sv1462sd1324`, `pci:v8086d51E8`, `pci:c0C8000`
  - ACPI: `acpi:MSNB0001`, `acpi:PNP0C50`
  - USB: `usb:v8087p0026`, `usb:icE0isc01ip01`, `usb:dcE0dsc01dp01`
  - device tree: `dt:brcm,bcm2712-pcie`
- its **resources**: memory ranges, I/O ports, interrupts, GPIO lines,
  DMA ranges (PCI BARs, ACPI `_CRS`, device-tree `reg`);
- its **state**: found, driver bound, started, stopping, removed,
  failed;
- the **driver stack**: one function driver and any filters above or
  below it (the touchpad gesture filter, the disk statistics filter that
  exists today);
- its **power state** and power dependencies, used by suspend to idle
  and suspend to RAM.

Bus drivers create child nodes. The PCI core makes one per function,
xHCI one per USB interface, an I2C controller one per ACPI child device.
The device manager then binds drivers to the nodes. A driver never goes
looking for its own hardware.

### Drivers

A driver describes itself once:

```pascal
TDriverDescription = record
  Name: PChar;                     { 'nvme' }
  Matches: PDeviceMatch;           { the identifiers it takes, ranked }
  AddDevice: TAddDeviceRoutine;    { allocate the driver's state for a node }
  StartDevice: TStartDeviceRoutine;
  StopDevice: TStopDeviceRoutine;  { quiesce: no I/O in flight, interrupts off }
  RemoveDevice: TRemoveDeviceRoutine;
  SurpriseRemoved: TSurpriseRoutine; { the hardware is gone already }
  Suspend, Resume: TPowerRoutine;  { system sleep; see "Power management" for the phases }
  PowerDown, PowerUp: TPowerRoutine; { runtime power: quiet the device, bring it back }
  ArmWake: TWakeRoutine;           { program the device's wake conditions }
  ProbeDevice: TProbeRoutine;      { optional: score a device among equal matches }
  ErrorDetected, SlotReset: TErrorRoutine; { optional: bus error recovery without a restart }
  HealthReporters: PHealthReporter; { optional: diagnose, dump, recover; see "Health reporters" }
  SaveState, RestoreState: TStateRoutine; { optional: configuration handed across a restart }
  ...
end;
```

Only the first block is required. A driver that leaves the optional
routines out still gets hot swap, recovery by restart, and system
sleep by stop and start.

A device's life follows a fixed sequence, the same for every bus:

```
found → AddDevice → StartDevice → started
started → StopDevice → stopped → StartDevice (a new driver, or the same one again)
started → StopDevice → RemoveDevice → removed      (unload, eject)
started → SurpriseRemoved → RemoveDevice → removed (unplugged)
```

`StopDevice` must leave the hardware quiet and the node's resources
untouched, so that another driver (or a newer copy of the same one) can
`StartDevice` it. That one rule is what makes hot swap possible.

### Matching and ranking

A module's manifest lists the identifiers it takes. The device manager
binds the best match:

1. an exact device identifier (vendor, device, subsystem) beats a vendor
   and device pair, which beats a class;
2. an explicit user choice (Device Manager, `drivers bind`) beats all
   of them;
3. a disabled driver never matches.

The Intel touchpad thus binds `i2c-hid` for `acpi:PNP0C50`, but a
module listing `acpi:MSNB0001` exactly would win.

The index is built when modules are installed. It maps each identifier
to the module that takes it, like Linux's `modules.alias`:
`/lib/modules/<version>/modules.index`, plus a small copy for the boot
set on the ESP. The kernel never has to open every module to find a
driver.

The ranks, in full **(added by the survey)**: a user override; an
exact device identifier with subsystem; vendor and device; a
compatible identifier (an ACPI `_CID`, a later device-tree
`compatible` string); a class; and a **generic fallback** rank for
drivers that should lose to anything better (the firmware
framebuffer, a generic HID driver). A manifest's match can also test
node properties, and a driver can supply a probe routine that scores
a device among equally ranked candidates; both are described with the
manifest format in the user-mode part ("Match rules") and apply to
kernel modules as well. The device manager records, for every node,
which rule won and which candidates lost and why, because that is the
first thing a person asks of a device that has the wrong driver
([Device Manager](driver-framework-device-manager.md), the Driver
tab).

### Properties (added by the survey)

Besides identifiers and resources, a node carries **properties**:
named, typed values (integers, strings, byte arrays, references to
other nodes) from the firmware and the bus: ACPI `_DSD` device
properties and `_PLD`, device-tree properties, USB descriptor fields,
a PCI function's capabilities, whether a port is external-facing or
removable. Drivers read them through one call whatever the firmware
(`ReadNodeProperty(Node, 'reset-gpios', ...)`), as Linux's unified
device property interface does (`drivers/base/property.c`), so a
driver translated from Linux that asks for `"wakeup-source"` or
`"post-power-on-delay-ms"` asks the same question here. Quirk tables
keyed by machine (DMI strings, a device-tree root `compatible`) add or
override properties before drivers see them, which keeps
machine-specific fixes out of driver code.

A node bound to an ACPI or device-tree object that another bus
enumerated (a PCI function with an ACPI companion, a USB port with a
`_PLD`) has that object as its **firmware companion**: the source of
its properties, its `_DSM` methods and its power resources.

### Dependencies between devices (added by the survey)

The tree says who found a device. It doesn't say what a device needs
to work. A touchpad on I2C needs its I2C controller (its parent) and
also the GPIO controller its interrupt comes through; a camera sensor
needs a regulator, a clock and a reset line owned by three other
drivers; nearly every device on a laptop's ACPI namespace lists the
embedded controller in `_DEP`. Today this is the hand-written order
of `Io.Startup`.

A **dependency link** joins a **consumer** node to a **supplier**
node, with a kind:

| Kind | Created from |
|---|---|
| parent | the tree itself |
| interrupt | ACPI `GpioInt` and extended interrupt resources naming a controller; device-tree `interrupt-parent` and `interrupts-extended` |
| GPIO, clock, reset, regulator, PHY, PWM, pin control | ACPI `GpioIo`; device-tree `*-gpios`, `clocks`, `resets`, `*-supply`, `phys`, `pwms`, `pinctrl-N` |
| power | ACPI `_PRx` power resources and `_PR3`; device-tree `power-domains` |
| ordering | ACPI `_DEP`; a link a driver or a quirk adds by hand |
| composite part | the parts of a composite node (below) |
| partner | two functions that must be reset or restarted together (the Wi-Fi and Bluetooth halves of a combo card) |

Bus drivers create the links from firmware **when nodes are created,
before any driver starts**, which is what Linux's `fw_devlink` does
(`drivers/base/core.c`, `Documentation/driver-api/device_link.rst`).
What links do:

- **Start order.** A node is started only when its suppliers are
  started. A node whose supplier has no driver, or failed, is in the
  **waiting** state, and says what it waits for. There is no
  retry-everything loop (Linux's deferred probe); a wait names its
  supplier. A driver that discovers a dependency the firmware didn't
  describe answers `StartDevice` with "wait for node X", which adds
  the link and parks the node.
- **Stop order.** A supplier is not stopped while a consumer runs:
  removing or restarting a supplier stops its consumers first and
  starts them again after, in link order.
- **Suspend and resume order,** and **runtime power:** a consumer
  holding power keeps its suppliers powered.
- **Cycles.** Firmware descriptions do contain cycles (two devices
  each listing the other in `_DEP`). Ordering links that would close
  a cycle are dropped, the later one first, and logged once.
- **Optional suppliers.** A link can be marked optional (a device
  that works without its wake GPIO): the consumer starts without it
  after a timeout and is told when it arrives.

Each link kind other than parent and ordering also names a
**provider**: the supplier's driver registers itself as providing
GPIO lines, clocks, resets and so on, and the consumer obtains them
through the link (class survey, "Device tree platform devices, GPIO,
pin control, clocks, regulators, resets").

### Composite nodes (added by the survey)

Some devices only exist as several pieces on different buses that one
driver must hold together:

- a laptop's sound: the controller, a codec, smart amplifiers on I2C,
  digital microphones, and ACPI data saying how they are wired;
- a MIPI camera: the sensor on I2C, its power sequencer, the receiver
  and image processor in the SoC, a lens motor, a privacy LED;
- hybrid graphics: the integrated GPU, the discrete GPU, and the ACPI
  methods that power and switch them;
- HDMI and DisplayPort audio: a GPU's display side and an audio
  function;
- an I2C-HID touchpad is the simplest case and needs no composite:
  one device with two suppliers. A composite is for when **several
  devices each need a driver before a further driver can start**.

A **composite node** is a node with several parents, its **parts**.
It is described by a **composite description**: a list of parts, each
with a role name and a match (identifiers and properties of the node
that plays it), plus identifiers for the composite itself. A
description comes from a bus driver that reads it from firmware (the
ACPI graph in `_DSD`, the device tree's `ports` and `endpoint`
nodes, AMD's and Intel's sound machine tables), from a parent driver,
or from a quirk table for machines whose firmware doesn't say.

The device manager creates the composite node when every required
part exists and is started, and binds a driver to it by the ordinary
matcher. That driver gets each part by role
(`GetCompositePart(Node, 'codec')`) and talks to it through the
part's driver's exported interface. Until then the composite is
visible as **waiting**, listing which parts are missing, which is
exactly the information "no sound on this laptop" needs. When a part
is removed or fails, the composite's driver is stopped first.

This is Fuchsia's composite node, and it replaces what Linux does in
several unrelated ways (the component framework in graphics and
sound, software nodes, ACPI glue code, deferred probe retries).

### Function sub-nodes (added by the survey)

The opposite case: one physical device, claimed by one driver, that
contains several functions other drivers should drive.

- A GPU's function driver offers: display audio, the backlight, the
  I2C and AUX channels of its connectors.
- AMD's audio coprocessor offers: digital microphones, SoundWire
  links, a DSP.
- The embedded controller offers: keyboard backlight, fans and
  temperatures, battery charge control, the Type-C ports, a sensor
  hub.
- The Pi's RP1, Intel's LPSS, a USB4 router, a card reader chip.

The parent driver creates **function sub-nodes**: child nodes on a
private bus, each with an identifier in the parent's name space
(`sub:amdgpu.display-audio`, `sub:cros-ec.keyboard-backlight`) and
whatever resources or interface the parent hands down (a slice of its
registers, an interrupt it demultiplexes, a routine table). Other
drivers bind to them by the matcher, and can be separate modules,
loaded only when the sub-function is present, restarted on their own,
or run in user mode. The parent is their supplier: it can't be
stopped while they run, and its restart restarts them. This is
Linux's auxiliary bus (`drivers/base/auxiliary.c`,
`Documentation/driver-api/auxiliary_bus.rst`) and its older
multi-function device cells.

### Class devices (added by the survey)

What a driver produces is a **class device**: a disk, a network
adapter, a sound output, a camera, an input device, a display, a
light, a sensor, a power supply. The frameworks that exist
(`Io.BlockDevice`, `Io.NetworkAdapters`, `Io.AudioOutput`,
`Io.Cameras`, `Io.InputEvents`, `Io.Gamepads`, the graphics
framework) are the classes; the class survey lists the ones to add
(sensors, lights, power supplies, radio switches, Type-C connectors,
entropy sources, thermal sensors, card hosts).

In the framework, registering with a class takes the device node:

```pascal
function RegisterBlockDevice(Node: PDeviceNode; constref Description: TBlockDeviceDescription): PBlockDevice;
```

and from the node the class gets, for free and uniformly:

- **ownership:** the registration is in the node's ledger, so it is
  withdrawn when the node's driver stops, whatever the driver forgot;
- **rundown:** calls from the class into the driver take the node's
  rundown reference;
- **the request watchdog** with the class's deadline, feeding
  recovery;
- **hold and replay** across a driver swap or restart, per the
  class's rule (the user-mode part's table of what each class does
  with outstanding requests applies to kernel drivers too);
- **configuration replay:** what clients set through the class
  (address filters, volume, brightness, a stream's format) is kept by
  the class and applied again to a restarted driver;
- **a generation number** per class device, raised at each restart,
  for clients that care;
- **counters** (requests, latency, bytes, errors) kept by the class,
  not the driver;
- **power references:** an open handle or a request in flight holds
  the node's power, by the class's rule;
- **naming and events:** the device file name, its place under the
  node in the device tree, and arrival and removal in the device
  event stream.

### What user space sees (added by the survey)

- **Class device files** under `/dev`, as now, with the ABI each
  class already has.
- **The device tree and everything about each node** through the
  `devices` device, read by `libdevices`; the graphical Device
  Manager and the `devices` and `drivers` commands are front ends on
  it ([Device Manager](driver-framework-device-manager.md)).
- **A device event stream:** node added and removed, driver bound,
  start failed, waiting, power changes, failures, recoveries, class
  device arrivals. Any program can open it with a filter and wait on
  the handle. It replaces polling: the file manager's device list,
  the sound and camera choosers, automatic mounting, the desktop's
  notices and the driver service all read it. FreeBSD's devd and
  Linux's udev are user-space daemons fed the same way.
- **No general attribute file system** like Linux's sysfs. Linux's
  per-device attribute files are an interface thousands of scripts
  depend on, and that we don't need to inherit: structured records
  through `libdevices`, with `--json` on the commands, serve scripts
  better. Ported software that reads sysfs paths (Mesa reads a few
  PCI attributes; libinput and SDL read input device nodes) is
  handled in the ports' system-dependent layer, as today. Open
  question 9.

## Framework services (added by the survey)

What every class needed when the survey went through them, gathered
here so drivers get one way of doing each.

### Interrupts and deferred work

A driver doesn't connect a bare handler. It registers an **interrupt
source** on its node with two routines:

```pascal
TInterruptRoutine = function(Context: Pointer): Boolean;  { device level: is it ours? quiet it, capture status }
TDeferredRoutine  = procedure(Context: Pointer);          { dispatch level: complete requests, signal events }

function ConnectDeviceInterrupt(Node: PDeviceNode; ResourceIndex: Integer;
  Interrupt: TInterruptRoutine; Deferred: TDeferredRoutine; Context: Pointer): PInterruptSource;
```

- The **interrupt routine** runs at device level and may only touch
  the device and the driver's own interrupt state: read and
  acknowledge status, mask, store what it read. It returns whether
  the interrupt was this device's (shared lines). The framework then
  queues the deferred routine. The rules of goal 9 apply to it and
  are checked statically (`scripts/check-interrupt-handlers.py`) and,
  in checking mode, at run time.
- The **deferred routine** runs at dispatch level as a deferred call:
  it may complete requests, signal events and take spin locks, and
  may not wait.
- A third stage is optional: `QueueDeviceWork(Node, Routine)` runs a
  routine on a worker thread at passive level, where it may wait,
  take mutexes, allocate, log and talk to slow buses (I2C, the
  embedded controller). Drivers whose interrupt handling needs a bus
  transaction (I2C-HID, a codec's jack event) use this stage: Linux's
  threaded interrupt handlers.
- The framework, not the driver, does the rest: message interrupt
  allocation (`AllocateDeviceInterrupts(Node, Wanted, Minimum)`
  chooses MSI-X, MSI or the line), processor affinity (one vector per
  processor for multi-queue devices), masking while the node is
  stopped or powered down, storm detection, counting for Device
  Manager, and disconnecting through the ledger. A source connected
  as a **wake** source stays armed through suspend.
- GPIO interrupts and interrupts demultiplexed by a parent driver
  (a sub-node's) are sources like any other: the provider hands the
  framework a mask and acknowledge routine, and the consumer can't
  tell the difference.

Timers and periodic work are ledgered the same way
(`StartDeviceTimer`), and stop being delivered when the node stops.

### The DMA service

`Io.Dma` today takes a `TDmaAttributes` record that each driver fills
in. In the framework the attributes belong to the **node** (from the
bus: a PCI function's 32-bit or 64-bit capability, ACPI `_DMA` and
device-tree `dma-ranges` windows, the architecture's coherency) and a
driver narrows them once (`LimitNodeDmaAddresses(Node, 40 bits)`).
Then:

| Call | Does |
|---|---|
| `AllocateDeviceDma(Node, Size, Kind, out Buffer)` | a shared buffer the device and the driver both use for as long as it lives (rings, descriptor tables) |
| `MapForDevice(Node, Address or pages, Size, Direction, out Mapping)` | a **streaming** mapping of memory that exists already (a packet, a block request's pages) for one transfer; the driver programs `Mapping.DeviceAddress` |
| `UnmapForDevice`, `SyncForDevice`, `SyncForProcessor` | end a streaming mapping, or hand a long-lived one back and forth |
| `MapListForDevice` | a scatter list in one call, merged where the IOMMU can make pieces contiguous |

Behind those calls the service chooses, per node, without the driver
knowing:

- **direct:** the device address is the physical address translated
  by the node's windows (today's behaviour);
- **bounce:** the memory is outside what the device can address (a
  32-bit device, memory above 4 GiB), so a reachable buffer is used
  and copied on sync, as Linux's swiotlb does;
- **translated:** the node is in an IOMMU domain; the device address
  is an address in that domain, and only mapped memory is reachable;
- **blocked:** the node is fenced; mappings fail and the device's DMA
  faults.

All of it is ledgered per node, so recovery can revoke and free it. A
**DMA checker** in checking mode (Linux's `dma-debug`) catches the
classic bugs: using a buffer after unmapping it, unmapping with the
wrong size or direction, touching a streaming buffer without a sync,
leaking mappings, and programming a physical address where a device
address belongs. Rule for all drivers: **only `DeviceAddress` is ever
written to hardware**, never a physical address; a build check looks
for `.Physical` reaching register writes.

### The firmware service

`Io.Firmware` loads one named file and calls back. The classes need
more, all of it found in Linux's firmware loader
(`drivers/base/firmware_loader/main.c`,
`Documentation/driver-api/firmware/request_firmware.rst`) or in the
drivers that work around its limits:

- **candidate lists:** `RequestDeviceFirmware(Node, ['iwlwifi-ty-a0-gf-a0-89.ucode',
  'iwlwifi-ty-a0-gf-a0-86.ucode', ...], Flags)`: the first file that
  exists wins, and the node records which were tried;
- **optional files** that don't fail the driver and aren't logged as
  errors when absent (a calibration override, a regulatory file);
- **the manifest's list** of every file a driver may ask for, so the
  installer and the boot set can tell which firmware a machine needs
  before the driver ever runs, and a request for a file not on the
  list is a driver bug caught at once;
- **waiting for the system volume**, as now, shown as the node's
  waiting reason;
- **sources in order:** `/lib/firmware/updates`, `/lib/firmware`,
  then firmware carried by the machine itself where the vendor did
  that (a UEFI variable, an ACPI table, an option ROM), each tried
  through one interface;
- **compressed files** (zstd, as linux-firmware ships them),
  decompressed by the service;
- **a cache across suspend:** a driver that must reload firmware on
  resume gets the bytes it loaded before, without the file system
  (which may sit on a device that resumes later);
- **version and identity:** the service records the file's name, size
  and hash and the version the driver reports from it, for Device
  Manager's Firmware tab and for the report;
- **ownership:** the buffer is ledgered and released when the driver
  says it is done or stops.

Firmware *update* (writing new firmware into a device's flash) is a
different thing, in the class survey under "Firmware update".

### Request queues

`TRequestQueue` today is a list. The framework's queue takes the
decisions that cause most driver races, following the Windows driver
frameworks' I/O queues:

- a **dispatch mode:** sequential (the driver gets the next request
  when it completes the previous), parallel with a limit, or manual
  (the driver takes requests when it wants them);
- **power:** a power-managed queue stops delivering while the node is
  powered down, and a request arriving for an idle device powers it
  up first, so drivers don't write that dance;
- **stop and fence:** the queue is what holds requests during a swap
  or a recovery, and what fails them with the right status at
  removal;
- **cancellation:** a queued request is cancelled by the queue; a
  request the driver has taken is cancelled through a routine the
  driver registers for it, with the race against completion settled
  by the queue;
- **deadlines:** the class's watchdog is the queue's.

## Translating Linux drivers (added by the survey)

Goal 8 makes Linux the reference. Translation is faster and safer
when each thing a Linux driver calls has one obvious counterpart here.
This table is the map; where a row says "the framework does it", the
translated driver simply has less code.

| A Linux driver uses | Here |
|---|---|
| `probe` / `remove` / `shutdown` | `AddDevice` + `StartDevice` / `StopDevice` + `RemoveDevice` / `StopDevice` with the shutdown reason |
| `module_pci_driver`, ID tables, `MODULE_DEVICE_TABLE` | the manifest's match rules |
| `MODULE_FIRMWARE` | the manifest's firmware list |
| `devm_*` allocations and registrations | the ledger: every KPI allocation takes the node |
| `-EPROBE_DEFER` | dependency links; "wait for node X" |
| `request_irq`, `request_threaded_irq`, tasklets, NAPI | `ConnectDeviceInterrupt` with its interrupt and deferred routines; `QueueDeviceWork` for the threaded part; the adapter class's polling for NAPI |
| workqueues, delayed work, timers | device work, delayed device work, device timers (all ledgered) |
| spin locks, mutexes, completions, wait queues, RCU | spin locks, mutexes, events, events with predicates; rundown and the grace period for the RCU uses drivers have |
| `ioremap`, `readl`/`writel`, `pci_iomap` | `MapDeviceMemory` and the register accessors (generated tables where the driver has them) |
| `dma_alloc_coherent`, `dma_map_single`/`_page`/`_sg`, `dma_sync_*` | the DMA service's calls, one to one |
| `pci_enable_device`, `pci_set_master`, `pci_alloc_irq_vectors`, `pci_save_state` | the PCI core's calls of the same shape; save and restore are the core's |
| `pm_runtime_get`/`put`, autosuspend, `dev_pm_ops` | `HoldDevicePower`/`ReleaseDevicePower`, the idle delay, the driver description's power routines (same phases: see "Power management") |
| `device_property_read_*`, `of_property_read_*`, `acpi_evaluate_dsm` | `ReadNodeProperty`; the ACPI bus's `_DSM` call |
| `gpiod_get`, `clk_get`, `regulator_get`, `reset_control_get` | `GetSupplier(Node, Kind, Name)` |
| `request_firmware`, `firmware_request_nowarn` | the firmware service |
| `dev_err`/`dev_warn`/`dev_dbg`, dynamic debug | the log with the node as source; `driver.log=` levels |
| `devlink_health_reporter_create` | health reporters |
| `pci_error_handlers` | the driver description's error routines |
| auxiliary devices, MFD cells | function sub-nodes |
| the component framework | composite nodes |
| `register_netdev`, `blk_mq`, `snd_card`, `drm_dev`, `input_dev`, `hid_driver`, `v4l2`, `power_supply`, `led_classdev`, `thermal_zone`, `hwmon`, `rfkill`, `iio_dev` | the class devices, one per row of the class survey |
| quirk tables (`pci_fixup`, `usb_quirks`, `hid_quirks`, DMI tables) | the framework's quirk tables, keyed the same way, so rows translate one to one |
| sysfs attributes, debugfs files | node properties and counters for Device Manager; health reporter dumps for what debugfs is used for |
| `module_param` | driver options: `driver.NAME.OPTION=` on the kernel command line and `Drivers/NAME/OPTION` in settings, declared in the manifest with type and default |

Two things Linux drivers assume that need care in translation:

- **Context.** Linux drivers sleep in places (`probe`, ioctl handlers,
  work items) and not in others (interrupt handlers, with a spin lock
  held, NAPI polls). Our levels map as: process context is passive
  level; softirq, tasklet and NAPI context is dispatch level (a
  deferred call); hard interrupt context is device level. A
  translated routine keeps its context, and the checking mode's
  level checks play the part of Linux's `might_sleep`.
- **Reference lifetimes.** Linux drivers take and drop references by
  hand (`get_device`, `kref`). Here rundown protection and the ledger
  replace most of it; a translation that keeps the manual counts as
  well is usually wrong in a new way. The rule: a pointer to driver
  state is valid inside a framework callback for that node and
  nowhere else, unless the driver took a rundown reference.

Every translated driver keeps an **audit document** as the wireless
and Bluetooth drivers do (docs/architecture/wireless-intel-audit.md,
docs/architecture/intel-wireless-commands.md,
docs/architecture/bluetooth.md, "Linux parity audit") and a parity
file in its package that Device Manager shows. The licence class of
each Linux file used is recorded in the audit, read from the file's
own SPDX line, since it varies within one driver.

## Modules

### Format

A module is an **ELF relocatable object** (`ET_REL`, like a Linux
`.ko`), made by linking a driver's units with `ld -r`. It has these
sections:

- the code, data and read-only data;
- `.fpos.manifest`: the name, version, the kernel interface version it
  was built against, its dependencies, the identifiers it matches, its
  load class (boot, demand, disabled by default) and its firmware files;
- `.fpos.init`: the entry and exit routines, and the units' FPC
  initialization and finalization lists;
- `.fpos.exports`: the symbols it offers other modules, if it is a
  library module;
- `.fpos.signature`: an Ed25519 signature over the rest.

Why relocatable rather than a position-independent shared object: the
kernel is built without PIC. Linux's approach keeps modules in the same
code model as the kernel: they are loaded into a **module area within
2 GB of the kernel image**, so the PC-relative calls FPC emits
(`R_X86_64_PC32`, `R_X86_64_PLT32`) reach the kernel directly. arm64
does the same with its own relocations (`CALL26` with veneers when out
of range).

### Linking at load

The loader:

1. checks the signature and the interface version;
2. loads its dependencies first;
3. allocates the sections in the module area: code read-only and
   executable, data read-write and not executable;
4. resolves each undefined symbol against the kernel's **export table**
   and the exports of the modules it depends on;
5. applies the relocations;
6. runs the units' initialization in dependency order;
7. calls the module's entry routine, which registers its drivers.

A missing symbol, a relocation that doesn't fit or a failed signature
check stops the load with a log line naming what failed. Nothing
half-loaded stays.

### FPC specifics

Pascal units make this harder than C, and the design has to handle it:

- **Unit identity.** A module is compiled against the kernel's `.ppu`
  files for the units it uses, but must not link their object code: it
  calls into the kernel's copy. The build therefore links only the
  module's own units, and every reference to a kernel unit stays
  undefined until load time.
- **Mangled names.** FPC names symbols `UNIT_$$_ROUTINE$PARAMS`. The
  export table is generated from the kernel's symbol table, filtered to
  the units of the **kernel programming interface** (below). A module
  that uses a unit outside it fails to load, with a log line naming the
  unit, instead of linking against kernel internals.
- **Shared helper units.** Several drivers share units (the ChromeOS EC
  protocol, the DesignWare I2C core, the HID parser). Two modules
  linking the same unit would carry two copies with two sets of global
  variables. Such units become **library modules** (`hid-core.fmod`,
  `designware-i2c.fmod`) that export their units. The drivers depend on
  them, like Linux's module dependencies.
- **Unit initialization.** A program's initialization table is built by
  FPC for the whole program. A module carries its own list for its own
  units, run at load and reversed at unload.
- **Runtime.** Modules use the kernel's runtime (`kernel/runtime`) and
  the `system` unit's helpers through the export table. They never
  carry a runtime of their own.

### The kernel programming interface

Modules may use only a defined set of kernel units: the **kernel
programming interface** (KPI). They are grouped by subject, for
example:

- memory: pool allocation, DMA buffers, device memory mapping;
- synchronization: spin locks, mutexes, events, rundown protection;
- threads, timers and deferred work;
- the device manager: nodes, properties, resources, dependency links
  and suppliers, composite parts and sub-nodes, interrupts, power,
  health reporters;
- the DMA service and the firmware service;
- buses: PCI, USB, HID, I2C, SPI, GPIO, SDIO, virtio, ACPI methods,
  WMI, the device tree;
- frameworks (the classes): block devices and the SCSI command
  layer, network adapters, wireless, sound, input and HID, graphics,
  cameras, Bluetooth, platform, and the classes the survey adds
  (sensors, lights, power supplies, thermal sensors and cooling
  devices, radio switches, Type-C connectors, card hosts, entropy
  sources, RTC, watchdog);
- firmware files, the log, and device files.

Most of these units exist today. The work is drawing the line, moving
what drivers reach for across it, and keeping it there. A build check
rejects a module that uses a unit outside the KPI.

### Interface stability

**First version: modules match one kernel build.** The kernel's
interface version is a hash of the KPI units' interface sections, which
FPC's `.ppu` checksums already give us. A module built against another
kernel refuses to load, with a clear message. This is what Linux does
(`vermagic`), and it is right while the project builds every module
itself and the interface still moves every week. Kernel and modules
ship together in one image.

**Later: a stable driver interface**, if third-party drivers or
installing drivers separately ever matter. This would be versioned
records and routine tables instead of direct Pascal calls, like
Windows' or macOS's DriverKit. It is a large, permanent cost, and
nothing needs it yet.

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
| **the DMA checker** ("The DMA service") | wrong unmap, missing sync, physical addresses given to hardware |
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

## Boot flow

1. **The loader** reads `\FreePascalOS\boot\boot-set` and loads each
   module named there from the ESP (or over HTTP/TFTP on a network
   boot), with the boot index. It passes them in `Boot.Information` as
   a new memory region, kept like the RAM disk. A module that fails its
   check is skipped and named on the loader's screen.
2. **The kernel's core** starts as today: memory, interrupts, ACPI, PCI
   enumeration. It makes device nodes instead of calling drivers.
3. **The module loader** links the boot set. The device manager binds
   the boot-set drivers to the nodes that match: storage, USB, the
   keyboard.
4. **The system volume** is found (`WaitForSystemVolume`, as now).
5. **Demand loading** begins: every node without a driver is looked up
   in `/lib/modules/<version>/modules.index` and its module loaded.
   Firmware requests are delivered, as now.
6. From then on, new devices are bound as they appear: USB hot plug, PCI
   hot plug, USB4 tunnels, ACPI device checks.

The order of the hand-written `Io.Startup` sequence that matters today
becomes dependencies:
- an I2C-HID device's node depends on its I2C controller and on its
  GPIO controller (its `GpioInt`);
- a platform driver depends on the embedded controller.

The device manager starts a node only when the nodes it depends on are
started. A dependency that never arrives is logged (`I2C 0x2C TPD0
waits for \_SB_.GPI0: no driver`), instead of the device being silently
missing.

## Control

### Kernel options and the boot menu

| Option | Effect |
|---|---|
| `driver.disable=wifi-intel,amdgpu` | never bind these modules (persistent ones come from settings) |
| `driver.builtin-only` | load no modules at all: the core and built-in drivers only |
| `safemode` | the boot set only; no demand loading except input and the display's firmware framebuffer |
| `driver.require-signature` | refuse unsigned modules (default on for release images) |
| `driver.log=MODULE` | verbose binding and resource logs for one module |
| `driver.check=MODULE[,...]` | checking mode for these drivers ("Checking mode and fault injection") |
| `driver.inject=MODULE:RULES` | fault injection rules |
| `driver.mode=MODULE:kernel` or `:user` | force a dual-mode driver's mode |
| `driver.MODULE.OPTION=VALUE` | a driver option declared in its manifest (Linux's module parameters) |
| `driver.nopower` | no runtime power management: every device stays in its working state (for telling a power bug from a driver bug) |
| `iommu=off`, `iommu=strict` | no DMA remapping; or every device in a translated domain, not only external and user-mode ones |

The boot menu gets "Safe mode" and "Disable a driver..." entries. On
real hardware the second is what would have saved a reflash during the
Framework bring-up: a driver that crashes or powers the machine off can
be left out for one boot, from the boot menu.

**Last known good:** a demand module that was being started when the
machine last crashed or lost power is named in the next boot log. With a
setting on, it is disabled automatically for one boot, and the desktop
says so.

### Commands and the Device Manager

Seeing and changing all of this is a part of its own:
[Device Manager](driver-framework-device-manager.md). In short:

- a graphical **Device Manager** with views by type, by connection,
  by resource, by driver, by dependency and by power; per-device
  detail (identifiers, why its driver won and which lost, status with
  the reason, resources, power, firmware, log lines, health and
  restart history, live counters, parity notes); per-driver detail;
  an event timeline; and a one-button hardware report;
- the commands `devices` and `drivers`, offering the same data and
  the same actions with `--json`, so the graphical program and the
  command line are two front ends on one library (`libdevices`) over
  one kernel interface (the `devices` device) and one service (the
  driver service);
- actions (load, unload, restart, swap, roll back, disable, choose a
  driver, reset a device, rescan a bus, eject) that each show what
  they will affect before they run, with permissions checked by the
  driver service and undo where it is possible;
- stages M0 and M1 of it can be built on today's kernel, before the
  overhaul.

The previous version of a module is kept in
`/lib/modules/<version>/previous/` for roll back.

### Security

- Loading, unloading and binding need root; userland asks through the
  settings service with the administrator check.
- Modules are signed at build time with the project's key. The kernel
  checks signatures, and with `driver.require-signature` refuses
  unsigned modules, so a writable `/lib/modules` is not a way into the
  kernel.
- Under a future Secure Boot chain, the loader's own signature covers
  the kernel, and the kernel's key covers the modules.

## User-mode drivers

Some drivers don't need to be in the kernel at all. They talk to their
device through a bus the kernel already drives, or through registers
the kernel can map into a process, and their mistakes shouldn't be
able to crash the machine: USB cameras, fingerprint readers (which
Linux also drives from user space), keyboard and light-bar lighting,
printers and scanners, vendor gamepad protocols, serial adapters,
smart card readers, sensors, firmware updaters.

The design has its own part, [User-mode drivers](driver-framework-user-mode.md).
Its shape:

- A **driver host** process runs one driver for one device by
  default, as an unprivileged user with no file or network access.
- It reaches the device through a **device grant**: a handle to that
  one node's resources. For a bus device, the bus's client calls
  (USB transfers, HID reports, I2C messages); for a PCI device,
  mapped registers, interrupts delivered as waitable objects (with a
  mask, deliver, acknowledge protocol for level-triggered lines) and
  DMA only to memory mapped for it in the device's own IOMMU domain.
  There is no other way for a host to touch hardware.
- In the kernel a **device relay** is the node's function driver. It
  owns the node's resources in the ledger, publishes the class
  devices on the driver's behalf (so clients see an ordinary camera
  or gamepad), and exchanges requests with the host over shared
  rings.
- A host that crashes or hangs is ended, the device is fenced and
  reset, and a fresh host is started with the configuration replayed;
  clients' handles stay valid. This is the main note's recovery with
  the hard case removed: the kernel's own state is never in doubt.
- The boundary is a versioned message protocol, so user-mode drivers,
  unlike kernel modules, have a **stable interface** and can come
  from ports and packages.
- Drivers that only use bus client interfaces can be **dual-mode**:
  one source, built as a kernel module or as a user-mode driver.

Which classes default to user mode, the budget that decides it, and
the migration phases (the QMK keyboard backlight first, then vendor
gamepads, then the USB camera driver) are in that part.

## Power management

Suspend to idle and suspend to RAM already walk registered power
handlers in stages. With device nodes:
- the order comes from the tree and the dependency links: consumers
  and children before suppliers and parents on the way down, the
  reverse on the way up;
- the handlers come from each node's driver stack.

The existing `RegisterPowerHandler` calls become the drivers' `Suspend`
and `Resume` routines. A module can't be unloaded during a suspend, and
a swap waits for resume.

The survey found that this is the thinnest part of the draft: system
sleep is covered, but nothing powers a device down while the system
runs, and that is where a laptop's battery goes. The rest of this
section **(added by the survey)** fills it in, following Linux's
runtime power management (`drivers/base/power/runtime.c`,
`Documentation/power/runtime_pm.rst`), its system sleep phases
(`Documentation/driver-api/pm/devices.rst`) and the bus rules in
`Documentation/power/pci.rst` and
`Documentation/driver-api/usb/power-management.rst`, with the Windows
rule that one driver owns a device's power policy.

### Runtime power

Every node has a **power use count** and an **idle delay**.

- `HoldDevicePower(Node)` raises the count and, if the device is
  powered down, powers it up first (waiting, at passive level; a
  no-wait form for dispatch level returns "not ready" and schedules
  the power-up). `ReleaseDevicePower(Node)` lowers it.
- The class frameworks hold power for drivers in the common cases: a
  request in flight, an open handle, a stream running, a link up,
  according to the class. Most drivers never call the two routines.
- When the count has been zero for the idle delay, the framework
  calls the driver's `PowerDown` (quiet the device, save what the
  hardware will lose), then has the **bus** lower the power state:
  D3hot or D3cold for PCI, selective suspend for USB, the `_PS3`
  method and power resources for ACPI devices, a clock and regulator
  release on device-tree machines. `PowerUp` is the reverse.
- **Children and consumers hold their parents and suppliers:** a
  parent powers down only when all its children have (unless it
  declares that it can stay reachable for them), a supplier only when
  its consumers through power links have.
- **Policy** is the function driver's (it knows whether its device
  can sleep and wake in time), set at start: allowed or not, the
  delay, the deepest state allowed. A user or a quirk table can
  forbid runtime power for a device that misbehaves, and Device
  Manager shows who holds a device awake.
- A device that fails to power up enters recovery.

### Power domains and wake

- A **power domain** is a supplier whose service is power: an ACPI
  power resource, a device-tree power domain, a PCI port for the
  devices below it, a USB port. It is on while any consumer holds it,
  which is what makes D3cold possible (the device's own power is cut,
  so its configuration space is gone, and the port driver and ACPI
  must bring it back before the function driver's `PowerUp`).
- **Wake.** A device that can wake itself or the system declares it
  (PCI PME, USB remote wake, an ACPI `_PRW` GPE, a wake-capable GPIO
  interrupt, wake on LAN). `ArmWake` is called before a power-down
  (runtime wake: an idle mouse moving) and before system sleep
  (system wake: the lid, a key, the network). The framework enables
  the bus's side (PME enable, the GPE, the wake GPIO), keeps the
  needed power on (`_PRW`'s resources, `_DSW`), and on a wake event
  resumes the node and reports the source. Whether a device *may*
  wake the system is a per-device switch in Device Manager.

### Latency constraints

A driver or a client can state that it needs the device, or the
processors, to respond within a bound: a sound stream that can't
tolerate a 10 ms resume, an isochronous USB endpoint, a network
adapter in a low-latency mode. Constraints are requests on a node
(`RequestResumeLatency(Node, Microseconds)`) or system-wide
(processor wake-up latency), ledgered and removed with their owner.
The framework won't choose a power state for the node whose resume
time exceeds the tightest request, and the idle state code consults
the system-wide value. This is Linux's PM QoS
(`Documentation/power/pm_qos_interface.rst`).

### System sleep phases

Tree order is not enough for drivers translated from Linux, whose
power code is written against phases. The framework keeps them:

| Phase (going down) | The driver may | Mirror (coming up) |
|---|---|---|
| **prepare** | refuse the sleep; stop creating children | complete |
| **suspend** | quiesce I/O, save state; interrupts still work | resume |
| **late suspend** | arm wake; after this the device raises no interrupts except wake | early resume |
| **no-interrupt suspend** | final hardware state; runs with device interrupts off | no-interrupt resume |

Each phase runs over all nodes in link order before the next begins.
A driver that implements only `Suspend` and `Resume` gets them in the
second phase. Devices already powered down at runtime may be left as
they are if their state suits the sleep (Linux's "direct complete"),
which matters for resume time: a laptop with twenty idle devices
doesn't wake them only to put them back.

A routine that fails or exceeds its deadline (10 s) aborts the sleep
during *prepare* and *suspend*; after that it can't be aborted, so
the node is fenced and recovered after resume instead. Either way the
log and the timeline name the device, and the suspend log lists the
slowest routines.

### Standby

For suspend to idle on machines whose deepest idle state depends on
every device being in the right state (modern standby), the framework
checks the firmware's constraint list against the nodes after
suspending them and reports violators by name, and reads the
platform's residency counters after resume (class survey, "Suspend,
resume and modern standby").

### Shutdown and restart

`StopDevice` with the shutdown reason, in link order, with a short
deadline each: disks flush and park, controllers are left quiet for
the next system (which may be a firmware that expects it), wake
sources that should power the machine on are armed.

## Tests

- **Host tests:** relocation and symbol resolution on real module files;
  manifest parsing; index lookup and ranking; dependency ordering; the
  ledger's bookkeeping.
- **QEMU** (KVM, targeted):
  - boot with the boot set only (NVMe, AHCI, virtio, xHCI with a USB
    stick as system volume, a network boot);
  - demand loading of every QEMU-visible driver;
  - `drivers reload` of virtio-net while a transfer runs (it pauses and
    continues, nothing leaks);
  - reload of USB audio while playing;
  - unload refused for the system volume's driver;
  - a module that leaks on purpose, reported and cleaned;
  - a module that hangs in `StopDevice` (marked failed, kept loaded, the
    system goes on);
  - load and unload of every module 100 times with a memory check;
  - safe mode;
  - `driver.disable=`;
  - an unsigned module refused under `driver.require-signature`;
  - suspend to idle with modules loaded.
- **Both laptops:** a boot log listing every node with its driver, and
  every node without one. This becomes the driver audit we did by hand
  this week, automated.

## Where today's code differs (added by the survey)

The design is a destination. This table says, for each part, what the
kernel does now and what changes, so that nothing here is mistaken
for a description of the present.

| Part | Today | In the design | Moves in phase |
|---|---|---|---|
| Finding devices | PCI, USB, ACPI, I2C and the device tree: the bus makes nodes and the device manager matches and binds every driver of them ([device-nodes.md](device-nodes.md)). A platform device with no node is still offered to a `TPlatformDriver` the old way, from `Io.Startup` (GENET, platform xHCI, SD hosts) | buses create nodes; the device manager matches and binds | 1 (done) |
| Order | PCI and ACPI: kernel services, the parent and firmware links (`_DEP` by Linux's rules, GPIO lines; weak links for what only orders enumeration) as suppliers, then registration order (`Io.BuiltinDrivers`, so device names stay); waits name what they wait for. USB: started by the thread that set the device up, device then interfaces, as Linux probes them (`StartBusChildNow`). I2C: made and offered by the controller's start. The device tree: the platform service, the parent and fw_devlink's links from phandle properties, then registration order (the watchdog first). What is left in `Io.Startup` runs around the device manager's passes | dependency links from firmware; waits name their supplier | 1 (done) |
| The I/O manager's objects (`TDriverObject`, `TDeviceObject`, `TDeviceFile`, `TIoRequest`, filters by `AttachDevice`) | exist and work; a device object is created by its driver with no link to the hardware it stands for | stay as the request path. A device object gains its node; the node's driver stack *is* the device stack; class devices are registered against the node | 1 |
| USB class binding | device and interface nodes; interface drivers match by Linux's `usb_device_id` rules (`RegisterUsbInterfaceDriver`), their probe is their start; a function of several interfaces is one driver claiming the others (`UsbClaimInterface`, the claimed nodes bound to it) | interface association nodes | 1 (done but for association nodes) |
| HID | separate USB, I2C and Bluetooth paths sharing parser units | a HID bus with transports below and HID drivers above | 1, with the input classes |
| Resources | the resource ledger ([resource-ledger.md](resource-ledger.md)): threads, deferred calls, timers, interrupts and heap blocks carry their node as owner; DMA buffers and mappings, device memory, firmware files, /dev entries, block devices, network adapters, audio outputs and input pool slots are ledger entries with back traces; the check after removal reports what is left; checking mode (`driver.check=`). Reported, not reclaimed. Power handlers, GPIO interrupts and I/O port ranges have no owner yet | the same routines take the node; the ledger records and reclaims | 2 (done but reclaiming, which needs phase 3's stop paths) |
| Removal | correct for USB unplug, checked by the ledger: every USB driver QEMU can plug leaves nothing (xHCI frees a gone device's DMA memory, HID and game controllers free their records, USB audio unregisters its output); USB video is not covered by a test; most PCI and platform drivers have no stop path at all; removed nodes are kept, never reclaimed | `StopDevice` and `RemoveDevice` for every driver | 3 |
| Request queues | `TRequestQueue` is a list; cancellation by `CancelRequest`; bounded requests (`Io.BoundedRequests`) give up on a driver that never completes | queues with dispatch modes, power and fencing; the bounded-request deadline becomes the class's request watchdog and feeds recovery instead of only abandoning the request | 3 and 9 |
| Interrupts | drivers connect handlers and queue deferred calls themselves; the rules are checked by `scripts/check-interrupt-handlers.py`; storms by `Io.LineInterruptStorms` | interrupt sources with an interrupt routine and a deferred routine, connected and counted by the framework | 2 |
| DMA | `Io.Dma` with attributes each driver passes; physical addresses translated by windows, or device addresses of the function's IOMMU domain (`MapDmaPhysical`, `MapDmaVirtual`, `MapDmaPageRun`). The attributes are the node's (`Io.NodeDma`: worked out from its bus once, narrowed by its driver, allocations and mappings by node); PCI drivers take them from their function's node but still pass a copy to `Io.Dma` | attributes on the node; direct, bounce, translated and blocked modes behind one interface | 2 for ownership (done) |
| IOMMU | interrupt and DMA remapping (docs/architecture/iommu.md): domains, groups, reserved regions, faults, fencing; off on real hardware by default; graphics in identity domains | the node's DMA service on it, user-mode grants, GPU drivers mapping | 7a for the rest |
| Firmware files | `Io.Firmware`: candidate lists, `updates/` first, optional files, a resume cache, the node's properties (file, size, CRC-32) and events, the buffer a ledger entry (`RequestDeviceFirmware`); drivers still use the one-name `RequestFirmware` | candidate lists, optional files, the manifest's list, a resume cache, recorded versions | 2 (done but the manifest's list, which comes with modules) |
| System sleep | `RegisterPowerHandler` with five stages (`Io.PowerManagement`) | tree and link order with four phases; drivers' `Suspend` and `Resume` | 3 |
| Runtime power | none in the framework; a few drivers manage their own device (the AMD GPU's platform power, the USB4 host interface) | use counts, idle delays, power domains, wake | 4a |
| Recovery | per driver: the Intel Wi-Fi firmware restart; USB re-enumeration; bounded requests; interrupt storm masking; hardware watchdogs | health reporters and one ladder | 9 |
| Hardware errors | hardware error records ([hardware-errors.md](hardware-errors.md)): x86 machine checks (banks, CMCI, AMD's threshold and deferred interrupts, the poll, the #MC handler), APEI (HEST's generic sources, BERT, ERST, EINJ), PCIe AER and DPC with driver error routines; one ring, `/dev/hardwareerrors`, `hwreport --errors`, Device Manager. Recovery that needs a driver stopped and started waits for a restart routine (`SetPciRecoveryRestart`); IOMMU faults, storage and USB errors are not records yet; arm64's RAS registers and SDEI are not read | the rest of the sources as records; recovery through the node's ladder | 9a (done but for those), 3 and 9 |
| Classes | block, network, wireless, sound, input, gamepads, cameras, graphics, backlight, keyboard backlight, ambient light, thermal zones, batteries exist, each with its own registration style | one registration shape taking the node; new classes from the survey | 1 onward, class by class |
| What programs see | `/dev` class devices; `CallReadHardwareData` and `hwreport` for the raw hardware; `/dev/devices` with the PCI nodes, their drivers, states, resources and links, the timeline and per-open events (libdevices reads it: the `devices` command and Device Manager) | the same for every bus, and Device Manager | M0 now; M2's kernel side with phase 1's PCI step |
| Where drivers run | all in the kernel image; the Bluetooth and wireless *services* in user mode hold policy only | kernel modules and user-mode driver hosts | 5 and U0 onward |
| Checking | heap checks (kernel option `heapchecks`), the static interrupt-handler check, self tests at boot | checking mode per driver and fault injection | alongside 2, 3 and 9 |

Two things in the kernel today are already what the design wants and
only need the framework put under them: the Intel Wi-Fi driver's
bounded firmware restart (a health reporter in all but name), and the
USB4 code's hot plug of PCI functions below a tunnel (the general PCI
hot-plug path).

## Status

| Phase | State | Where |
|---|---|---|
| 1, the core | done: nodes, driver descriptions, matching and ranking, `driver.disable=`, kernel services and supplier links as the start order, the waiting state with its reason, the `[devices]` list, `/dev/devices` with events (M2's kernel side) | branch `driver-framework`; [device-nodes.md](device-nodes.md) |
| 1, PCI | done: every PCI driver registers a description (storage, network, wireless, sound, xHCI, USB4, LPSS I2C, SDHCI, graphics, RP1, the 6300ESB watchdog, the IOMMU self test, bridges); PCI hot plug binds through the device manager | branch `driver-framework` |
| 1, USB | done: device and interface nodes (the hub tree below the xHCI function), every USB driver a description with Linux's `usb_device_id` rules (the generic `usb`, hub, usb-storage, gamepad, qmk-backlight, hid, audio, bluetooth, video), removal on unplug, `driver.disable=`, hardware data kind 16 from the nodes. Platform xHCI controllers are nodes of their own bus (ACPI's `xhci-platform`, the device tree's `dwc3`) | branch `driver-framework`; [device-nodes.md](device-nodes.md), "USB" |
| 1, ACPI and I2C | done: ACPI devices as nodes (identity in Linux's order, `_DSD` properties, resources, `_DEP` and GPIO links, the fixed buttons, root bridges as the PCI root buses' companions), every ACPI driver a description with Linux's ids (`ec`, `battery`, `ac`, `button`, `thermal`, `processor`, `acpi-lps0`, `amd-pmc`, `cros-ec-lpc`, `i8042`, `rtc-cmos`, `hpet`, `serial8250`, `pl011`, `videocore-mailbox`, `amd-gpio`, `intel-gpio`, `designware-i2c`, `genet`, `xhci-platform`, `sdhci-platform`, and `pci-link`, `container`, `processor-container`, `system` for Linux's scan handlers), I2C devices as nodes below their controllers with `i2c-hid` bound through its table, hardware data kinds 18 and 19 from the nodes; the ACPI halves of the platform drivers (mailbox, UARTs, xHCI, SD hosts, GENET) registered next to their device tree halves. No WMI bus, TPM or SMBus driver exists to convert | branch `driver-framework`; [device-nodes.md](device-nodes.md), "ACPI" and "I2C" |
| 1, device tree | done: the nodes `of_platform_populate` would make (and those RP1's and the firmware's drivers populate), matched as `of_match_device` does, with fw_devlink's links; every device tree driver a description with compatible rules (the watchdog, brcm-pcie, the mailbox and firmware, the UARTs, DMA, RP1's fan, PWM and clocks, HDMI audio, the GEM, dwc3, sdhci-brcmstb, and the parts the kernel runs itself: GIC, timer, PSCI, PL031, simple buses, fixed clocks, the ECAM host, reset and MSI controllers); PCI root buses below their host bridge's node; hardware data kind 18 names a node's driver. | [device-nodes.md](device-nodes.md), "The device tree" |
| 2, the resource ledger | done but reclaiming: owners on threads, deferred calls, timers, interrupts and heap blocks; entries for DMA, device memory, firmware and class registrations with back traces; the check after removal and its leak reports; checking mode (`driver.check=`, foreign and unknown releases, use after removal); the firmware service's additions; node-owned DMA attributes; the ledger in `/dev/devices`, `devices` and Device Manager; every leak USB unplug showed fixed | [resource-ledger.md](resource-ledger.md) |
| 3, stop and start | partial: the contract (`StopDevice`, `RemoveDevice`, `StopRefusal`, deadlines and the watchdog hook), device queues (sequential, parallel, manual; hold, drain, fail), class holds for disks, network adapters, audio, input devices and serial ports (filters moved to a disk's new device, a parked disk given back only to its medium), device actions (unbind, bind, rebind, restart, cycle) with their impact and the system volume only when forced, fencing (bus mastering, the IOMMU's blocking domain), the ledger check and reclaim after each removal, system sleep in tree and link order with prepare, suspend, late and noirq phases, `devices unbind/bind/rebind/restart/cycle/check`. Converted: virtio-net, virtio-blk, e1000/e1000e, rtl8139, NVMe, AHCI, HD Audio, AC'97, the i8042 keyboard and mouse ports, battery, ac, button, thermal, processor, acpi-lps0, amd-pmc, serial8250/pl011 (ACPI and device tree), SDHCI (PCI, ACPI, sdhci-brcmstb), AMD and Intel GPIO (lines disconnected, per pin in the ledger, the consumer's link marked in use), DesignWare and LPSS I2C (their devices' nodes removed and made again), i2c-hid with the touchpad (parked, gestures reset), usb4-nhi (tunnels and routers taken down in order; the PCIe ports `_DSD usb4-host-interface` names stop first), RP1 GEM, GENET, simple-pm-bus, fixed-clock, pci-bridge and isa-bridge, PCI hot plug removal (drivers stopped first, the attention button), the Pi 5's watchdog (handed over), DMA (channels released), HDMI audio, RP1 (vectors given back, peripherals' nodes made again), PCIe host (functions removed), fan, PWM, clocks, resets and MIP nodes, and the USB group: xHCI (PCI, ACPI, dwc3) with detached nodes taken back on start, per-interface unbind, hub, usb-storage, hid, USB audio, video, bluetooth, gamepad, gamepad-vendor, qmk-backlight and relay-bound user-mode drivers (no USB network or CDC driver exists). Refused with their reasons: ec, rtc-cmos, hpet, pci-link, the console's UART, usb4-nhi with a tunnel up and no port named, and the boot-set suppliers (the mailbox, the HAL's platform nodes, pci-host-generic, the firmware's interface and clocks). cros-ec-lpc stops since 3a. Device Manager: disable, enable, restart and rebind with their impact (M3). Not yet: graphics, wireless and the remaining platform drivers (they refuse with a reason) | [stop-and-start.md](stop-and-start.md) |
| 3a, composites and sub-nodes | done: function sub-nodes (`Io.SubFunctions`: made by a parent's driver, `sub:` and `hdaudio:` rules, detached across its restart and given back, removed with it) and composite nodes (`Io.DeviceComposites`: parts by role found by tests, part links in the start and stop order, waiting for parts with the reason, stopped when a required part goes), `/dev/devices` ABI 5 with `DevicePartAssembly` and the part and property events, `devices` and Device Manager showing parts, sub-nodes and what a composite waits for. Converted: HD Audio (codecs as `codecN` sub-nodes with `hda-codec-generic`, `hda-codec-realtek` with Linux's Framework and MSI fix-ups, `hda-codec-hdmi`; jacks as node properties and events), HDMI/DP audio as the `display-audio` composite of the HDMI codec and the GPU's display node, AMD ACP 6.3 (`snd-pci-ps` and `acp-pdm-dma`), the Framework EC (`cros-ec-lpc` stops now; its cells `cros-ec-hwmon`, `cros-charge-control`, `cros-keyboard-leds`, `cros-usbpd-charger` by its feature flags). Not yet: the display side of HDMI audio (Intel's and AMD's audio enable; no NVIDIA display driver), descriptions from firmware (`_DSD` graphs, device tree ports, sound machine tables), the MSI EC (no driver) | [device-nodes.md](device-nodes.md), "Composites and sub-nodes" |
| 7a, DMA remapping | done | [iommu.md](iommu.md) |
| 9a, hardware error records | done: machine checks on x86-64 with Linux's defaults and quirks (Intel CMCI and LMCE; AMD SMCA, threshold and deferred error interrupts), the adaptive poll and storms, the #MC handler (a panic with the record kept, ending a program, failing a user copy, retiring the page); APEI's GHES sources (polled, SCI/GPIO, NMI), BERT, ERST keeping a fatal record across the reset, EINJ behind `einj=on`; CPER decoding; PCIe AER and DPC where `_OSC` grants them, with recovery through optional driver error routines; the record ring, `/dev/hardwareerrors`, `hwreport --errors`, Device Manager's errors section. Not done: other sources as records (IOMMU faults, storage, USB), arm64's RAS registers and SDEI, restarting drivers in recovery (phases 3 and 9) | [hardware-errors.md](hardware-errors.md) |
| U0 and U1, user-mode drivers | done: the relay, rings, grants, driver service and `libdriver` (U0); USB interface grants, the driver index, `qmk-backlight` and `gamepad-vendor` dual mode, in user mode by default (U1) | [U0 as built](driver-framework-user-mode-u0.md), [U1 as built](driver-framework-user-mode-u1.md) |
| the others | not started | |

What phase 3a found:

- **A composite's part tests see only what is fixed.** The worker
  matches parts again only when nodes come or go, so a test may look at
  a node's identity and place, not at its driver's state; the state is
  the part link's business (the start order waits, the stop plan
  follows it).
- **A sub-node must survive its parent's restart.** Removing and making
  the codec nodes again would give them new numbers, so a restart
  would lose Device Manager's selection and the jack events' node; the
  nodes are detached and the next start claims them by identity, as
  the USB code keeps a controller's device nodes.
- **The display side of HDMI audio is a part, not a supplier.** The
  survey had display audio as a GPU's sub-node; on the laptops it is a
  separate PCI function (Intel's in the PCH's HD Audio controller,
  AMD's and NVIDIA's at function 1 of the GPU), whose codec is the HD
  Audio controller's child. Both trees are real, so the audio is a
  composite of the codec and the display node, with the display
  driver's side (ELD, port audio) behind a provider registry rather
  than a sub-node interface.
- **Cells gate functions, they do not own them.** The Framework EC's
  readings come from one memory map and one command channel; the
  cells' drivers let their function answer (a stopped `cros-ec-hwmon`
  stops fan control and the sensors), while the controller's own
  driver keeps the transport, as Linux's `cros_ec_dev` keeps the
  `cros_ec_device`.

What phase 2 found (the details are in
[resource-ledger.md](resource-ledger.md), "Design corrections"):

- **Leaks are reported, not reclaimed, until drivers can stop.**
  Freeing what a removed driver left while its threads and interrupts
  may still run is worse than the leak.
- **Objects outlive nodes.** Device objects, block devices and records
  a device file points into stay after removal by design; the ledger
  records the node's registration (its /dev entry, its place in a
  list) apart from the object, which is the kernel's.
- **Counting beats recording for the heap.** Per-owner counters in the
  heap are exact and cheap; a table entry per block (with its back
  trace) is checking mode's.
- **Shared service threads and pools are the kernel's,** not the first
  device's that started them.

What phase 3 found so far (the details are in
[stop-and-start.md](stop-and-start.md), "What phase 3 found"):

- **Class records must be the kernel's.** Interfaces, adapters, audio
  input records, received packets and class-wide power handlers were
  allocated as the starting node and showed up as its leaks after a
  restart.
- **A class device must come back as itself.** A restarted disk driver
  takes its parked disk (name, volumes, open files) back; filters
  attached below the old device object (disk statistics) are lost and
  need re-attaching through the class hold.
- **DMA buffers and threads are reported, never reclaimed,** and
  drivers must keep the record of every page they allocate (xHCI
  allocated bare pages until its conversion).
- **Interrupt vectors are parked per device** across a driver's stop,
  or a few restarts run out of the 16 device vectors.
- **Fencing is per IOMMU group:** a function sharing its group with a
  running device is fenced by bus mastering only.
- **Driver-private threads need an end** (NVMe's and AHCI's recovery
  threads had none, nor i2c-hid's device thread, the USB4 domain's or
  xHCI's port watcher, now one per controller),
  and must leave their node before they say they ended.
- **A described link is not a used one:** ACPI's GpioInt links are
  weak; the GPIO controllers mark them in use while a line is
  connected, and only then does a stop follow them (DMA channels
  likewise).
- **Thread objects outlive their threads:** made as a driver's node,
  one that ended just before the removal check was counted as a leak
  (the intermittent NVMe and AHCI rebind "4 KiB"); they are the
  kernel's.
- **Nodes made again keep their consumers:** RP1's peripherals' nodes
  are made anew with RP1, and take over the links other nodes had to
  the old ones.
- **A bus controller's stop keeps its children's nodes** (detached,
  taken back by place and identity), or their class holds are lost;
  and the USB host needed a way to close one interface's endpoints.

What phase 1's PCI step found about this design:

- **Dependency links do not replace the start order on their own.**
  Most devices have no supplier but their bridge, so the links leave
  them all free to start at once, and the order they start in is what
  names them (disk0, eth0, wlan0). The device manager keeps the
  drivers' registration order for nodes that may start together,
  after services and suppliers. Names that do not depend on start
  order (by location or by a rule a person sets) would let it go.
- **Kernel services are implicit suppliers.** A driver needs part of
  the kernel running before it may start a device (the block layer,
  the 802.11 thread, the display framework); those are not devices
  and have no node, so the device manager has a short list of them
  (`TDeviceService`) that startup marks running.
- **The console's display is chosen first.** The display that shows
  the boot has to be taken over (or left to the firmware) before the
  display framework starts the rest, so display drivers have a console
  step of their own.

What phase 1's USB step found:

- **A bus driver's children start inside its start.** Linux probes a
  device as it is added, so a hub's devices and a device's interfaces
  are bound while the controller's or hub's own probe runs, and USB's
  enumeration, hub port handling and unplug all run under the
  controller's port lock in one thread. The parent-is-a-supplier rule
  had to admit a parent that is starting, for children its own bus
  driver makes (`StartBusChildNow`), and the bus holds binding while it
  makes and starts them (`AcquireDeviceBinding`), so no other thread's
  `BindDevices` starts them without the bus's locks.
- **Device drivers and interface drivers are kinds of driver, not of
  rule.** A device class rule applies to a device and to each of its
  interfaces (a hub's `usb:dc09`), so which nodes a USB driver binds is
  a property of the driver (`DriverFlagUsbDevice`), as in Linux.
- **Within a table, the order is the driver's.** USB tables put their
  special cases first and Linux takes the first entry that applies;
  ranking entries by specificity (as PCI tables are) would change which
  entry's data a driver gets. Ranks order drivers, not entries.
- **The design's identifier form `usb:c E0 s01 p01` is Linux's
  modalias instead** (`usb:dcE0dsc01dp01`, `usb:icE0isc01ip01`), and a
  device's release (bcdDevice) is an identifier and a rule field.
- **Removed nodes accumulate.** Nodes are never freed, so every USB
  arrival adds nodes for good (the list now has room for 4096).
  Reclaiming removed nodes needs every walker of the node list under
  the tree lock first; phase 3, with stop and remove.

What phase 1's ACPI and I2C step found:

- **A parent that is a supplier needs a driver.** Linux binds no
  driver to most ACPI parents (containers, PCI interrupt links, system
  boards, the LPC bridge) and its children probe anyway; here a parent
  is a supplier, so those got drivers that only bind (`container`,
  `pci-link`, `system`, `isa-bridge`...), and an ACPI device below a
  PCI function no driver takes waits for good. Either every parent
  kind gets a driver, or a bus may say its parent is no supplier.
- **Most `_DEP` entries are not dependencies.** Linux waits only for
  the suppliers it lists (`acpi_honor_dep_ids`: camera PMICs, the IVSC,
  interrupt links); for the rest a `_DEP` only puts the device in the
  second enumeration pass, and the PEP device it leaves out. Waiting
  for all of them would hold batteries for an EC with no driver of its
  own and touchpads for the PEP device. So links gained a weak kind
  (`DeviceLinkWeak`): the consumer waits only while the supplier may
  start now. GPIO lines are weak links too. A weak link differs from
  the device tree's relaxed one (`DeviceLinkRelaxed`, never waited
  for, set once when no driver matches the supplier): a weak supplier
  that has a driver but cannot start now, or waits itself, still does
  not hold the consumer.
- **The core ACPI devices are driven by threads, not by starts.** The
  batteries, thermal zones, buttons and processors are read by the
  power and event threads with the AML interpreter's large stack; their
  drivers bind the nodes and the threads ask a driver for the devices
  it has (`Io.AcpiCoreDrivers`), so `driver.disable=battery` works.
  Starting and stopping them in the driver (phase 3) needs those
  threads to take devices as they come and go.
- **The boot embedded controller comes before the nodes.** `_INI`
  methods read the EC while the namespace loads, so it is connected
  then (from the ECDT or the namespace, as Linux's boot EC); the `ec`
  driver binds only that controller's node.
- **The ACPI nodes are made on a thread with a large stack.** `_BBN`
  and `_DEP` may be methods, and the buses' service's drivers bind as
  the nodes are offered, so the node pass runs as the namespace load
  does.
- **Registration order still names and orders.** Among ACPI drivers
  too: the GPIO and I2C controllers' drivers register first among the
  I/O system's (the touch devices' lines and buses before anything),
  GENET after the PCI network cards (eth0 stays the first card's), the
  Pi 4's mailbox with the buses' service (the I/O system's start asks
  it for clocks before the I/O system's drivers run), the platform xHCI
  and SD hosts with the PCI ones of their kind.
- **An I2C controller's start makes its children.** As with USB, the
  devices on a bus are made by the controller's driver when the bus is
  there; they are offered (not started at once): their GPIO
  controller's weak link may still hold them.

What phase 1's device tree step found:

- **Not every node with a compatible is a device.** Linux makes
  platform devices only of the root's children and of simple buses'
  children; the nodes below any other device are its driver's to make
  (a UART's Bluetooth chip, an I2C controller's devices, the
  firmware's clocks, RP1's peripherals). The kernel's platform device
  list keeps them all (drivers read the tree through it), but only
  those Linux would make are device nodes; a driver populating its node
  is the same call for a device tree parent (the firmware) and a PCI
  function the tree describes (RP1).
- **Links need every supplier's node first.** A link is to the device
  at or above the node a phandle names, so a step's links are made
  once all its nodes exist and were offered (a supplier that no driver
  matches then relaxes them: fw_devlink's "drivers done" moment is the
  end of registration, which precedes every bus here).
- **The device manager needed a service for the platform itself**
  (`DeviceServicePlatform`): the watchdog, the interrupt and PCIe
  controllers and the mailbox start before the PCI buses are brought
  up, which the others wait for.
- **The GIC's ITS and v2m frames are no devices**, nor are the clock
  outputs or pin configurations below their controllers: links to them
  are links to the controller.

## Migration plan

Each phase leaves a working system. The order puts the parts that pay
off on their own first. Phases with a letter were added by the
survey; the user-mode phases U0 to U6 and Device Manager's stages M0
to M6 are in their own parts and are placed here by their
prerequisites.

1. **Device nodes and the device manager, still in one image.** Buses
   create nodes (PCI functions, ACPI devices with companions, USB
   devices and interfaces, I2C children from firmware, device-tree
   nodes, virtio devices) with identifiers, properties and resources;
   drivers register descriptions instead of being called from
   `Io.Startup`; matching replaces each driver's own scanning;
   **dependency links** are created from firmware and replace the
   start order. Adds `driver.disable=`, the waiting state with its
   reason, and the unbound-devices log. No loader yet. The `devices`
   device and its event stream arrive here (Device Manager M2).
   Convert bus by bus, each as its own step with the others still on
   the old path: PCI first (most drivers), then USB, then ACPI and
   I2C, then the device tree.
2. **The resource ledger.** Owners on the existing allocation and
   registration routines (interrupt sources, DMA, firmware, timers,
   threads, class registrations), checks after `RemoveDevice`, and
   leak reports. Finds driver bugs today. The firmware service's
   additions and node-owned DMA attributes come with it.
3. **Stop and start for every driver.** Each driver implements
   `StopDevice` and `RemoveDevice` properly; request queues gain
   their modes and fencing; system sleep moves to tree and link order
   with phases. Test them by unbinding and rebinding built-in drivers
   (`drivers rebind`) in QEMU, still with no modules. This is most of
   hot swap's difficulty, and it also makes unplugging and USB4
   removal correct. Device Manager's actions on built-in drivers (M3)
   and the user-mode groundwork (U0) need nothing beyond this phase.

   3a. **Composite nodes and function sub-nodes.** Needed first by
   sound (HDMI and DisplayPort audio on the GPUs, jack detection) and
   by the embedded controller's sub-functions. They can't come before
   phase 1 and are useful as soon as it is done.

   3b. **The new classes**, each when its first driver needs it:
   power supplies and thermal sensors (driver-shaped ACPI battery and
   the EC), lights, sensors, radio switches, Type-C connectors, the
   SCSI command layer, card hosts, entropy sources.
4. **The KPI line.** Group the units, add the build check, move driver
   uses of internals across the line, and split shared helpers into
   library units.

   4a. **Runtime power.** Use counts and idle delays, PCI D-states
   and PME, USB selective suspend, ACPI power resources, wake arming,
   latency constraints, the standby constraint check. Class
   frameworks hold power for their drivers. Start with the devices
   that matter most for battery life on the two laptops (the discrete
   GPU, USB controllers, I2C controllers, NVMe, Wi-Fi), each checked
   against Linux's behaviour for that device.
5. **The module loader.** ELF relocatable modules, the export table, the
   module area, signatures, `.fmod` builds, `/lib/modules` and the
   index. First a leaf driver (HDMI audio or the camera) as a demand
   module, then all demand drivers.
6. **The boot set.** Loader support, the boot-set file, and storage and
   USB as boot modules; `BUILTIN=` for development images.
7. **Swap and unload,** with rundown, the grace period, held requests,
   reload and roll back.

   7a. **DMA remapping.** IOMMU page tables and domains for VT-d and
   AMD-Vi, groups, reserved regions, the DMA service's translated and
   blocked modes. Tested in QEMU with `intel-iommu` and `amd-iommu`.
   Needed by recovery's fencing step, by user-mode DMA drivers (U5)
   and by USB4's external devices. It has no dependency on modules
   and can run in parallel with phases 4 to 7.
8. **Control:** the boot menu entries, safe mode, last known good, and
   Device Manager's remaining stages (M4 to M6) as their kernel sides
   land.
9. **Recovery:**
   - request watchdogs, health reporters, device failure reports,
     fencing with the fence page, resets (the PCI reset helpers and
     USB port reset), restarts, class hold and replay;
   - after that, recovery points for faults in module code;
   - then separated allocations, and protection keys where the hardware
     has them.

   Request watchdogs, health reporters and device resets need only
   phases 1–3, so they can come early for the drivers that fail most
   (Wi-Fi, GPU).

   9a. **Hardware error records:** machine check decoding, PCIe AER
   and port containment with the drivers' error routines, the ACPI
   error tables.
10. **User-mode drivers**, phases U0 to U6
    ([user-mode part](driver-framework-user-mode.md), "Migration").
    U0 to U4 need only phases 1 to 3 here and can start before the
    module loader exists; they are the cheaper way to get the first
    drivers out of the kernel image. U5 needs 7a.

**Checking mode and fault injection** grow with the phases rather
than being one: ledger checks with phase 2, stop and start cycling
with phase 3, request and level checks with the queues, the DMA
checker with the DMA service, power cycling with 4a.

Phases 1–3 are worth doing even if modules were never built. They fix
the startup order by hand, silent missing devices, leaks, and incomplete
removal on unplug.

**Missing drivers** found by the survey (the class survey's "Driver
gaps by target machine") are not phases of this plan: each is written
against whatever the framework is when its turn comes, and written
after phase 1 it is written once.

## Decided (2026-12-22)

- **NVIDIA (question 10):** Linux's nouveau/nova path with Mesa's NVK
  for the MSI's RTX 3060 (open user space, so 3D works here; the same
  GSP firmware). NVIDIA's open kernel modules are read for behaviour
  only.
- **DMA remapping (question 8):** started now, as its own project,
  ahead of the rest: recovery's fencing, user-mode DMA drivers and
  USB4 security all wait on it.
- **Order (questions 6 and 7):** the user left it open; the order
  chosen is phases 1 to 3 (nodes, ledger, stop and start) first, as
  everything else builds on them; DMA remapping alongside; then the
  user-mode phases U0 to U4, since isolation and restart are the
  framework's main goals and need no loader; then the module loader
  and the survey's additions. Revisit if image size or "disable a
  driver at boot" start to hurt.
- **Fingerprint, printing and scanning (question 14):** native stacks,
  not ported libfprint, CUPS or SANE. libfprint, CUPS and SANE are
  read for behaviour only (device protocols, quirks). Printing and
  scanning start with the driverless protocols most current devices
  speak (IPP Everywhere / IPP over USB, eSCL); fingerprint readers
  with the targets' own sensors.
- **No `/sys` tree (question 9):** ports that read sysfs paths keep
  being patched in their system-dependent layer (as libdrm is). A
  small read-only compatibility tree, generated from the device model,
  is the fallback if those patches become a burden.
- **Firmware updates (question 13):** on hold; neither LVFS nor user
  supplied capsules for now.

## Open questions

1. **Boot set granularity.** One generic boot set on every image
   (simple, about 2–3 MB), or one per machine written by the installer
   (smaller, but a moved disk may not boot)? Proposal: generic on the
   live image, per machine after install, plus the generic one as a
   boot menu fallback.
2. **Network stack and file systems.** Core, as proposed, or modules too
   (Linux makes file systems modules)? Making the less-used file systems
   (NTFS, APFS, HFS+) demand modules is cheap; the network stack's core
   is not worth it.
3. **Signing key handling** for local builds: a per-developer key, or
   the build signs with a key kept outside the repository, with
   `driver.require-signature` off in development images.
4. **Kept handles across a swap** for disks and sound: in the first
   swap phase, or later?
5. **arm64 module area range** and the veneer cost, if the kernel grows
   past 128 MB of code (no concern at 15 MB).
6. **Scope of the first framework release.** The survey adds runtime
   power, dependency links, composite nodes, sub-nodes, health
   reporters, hardware error records and several classes to a draft
   that was about loadable modules. Is the order in the migration
   plan (nodes, ledger, stop and start, then these, then the loader)
   right, or should the loader come first because image size and
   "disable a driver at boot" hurt most today?
7. **User mode before modules?** The user-mode phases U0 to U4 need
   only phases 1 to 3 and give isolation and restart for the drivers
   that move. Do them before the module loader?
8. **DMA remapping priority.** It is the largest single prerequisite
   (recovery's fencing, user-mode DMA drivers, USB4 security) and is
   independent of the rest. Start it early as its own project?
9. **No attribute file system.** The design gives user space
   structured records through `libdevices` instead of a sysfs-like
   tree. Ported software that expects `/sys` paths is patched in the
   ports' system layer. Is a small read-only compatibility tree
   (enough for Mesa, libinput, SDL and similar) wanted instead?
10. **NVIDIA (the MSI's RTX 3060).** Follow NVIDIA's open kernel
    modules (MIT/GPL dual, but needing NVIDIA's closed GSP firmware
    and, for 3D, NVIDIA's closed user-space, which can't run here) or
    Linux's nouveau/nova path with Mesa's NVK (open user space, the
    same GSP firmware)? Only the second gives 3D on this system; both
    are large. Until decided the machine runs on its Intel GPU.
11. **Sound on laptops without an HD Audio codec path** (SoundWire
    codecs, DSP firmware, smart amplifiers) is a large body of work
    that neither target may need (to be checked on the MSI). Design
    the composite card now and write those drivers only when a
    machine needs them?
12. **GPIO for programs on the Pi** (a device for the header pins):
    wanted?
13. **Firmware updates:** consume the Linux Vendor Firmware Service's
    public metadata and cabinet files (Framework publishes there; MSI's
    presence is to be checked), or only updates the user supplies as files?
14. **The fingerprint, printing and scanning stacks** are user-mode
    services with ported libraries (libfprint, CUPS, SANE) behind
    user-mode drivers. Port those libraries, or write native ones for
    the devices on the targets?
15. **Probe routines and quirk tables keyed by machine** make matching
    depend on code and data outside the manifest. Is "manifest first,
    probe only to break ties, quirks only add properties" the right
    limit?
16. **Recovery and data:** block requests are re-sent after a driver
    restart. For a disk whose controller was reset mid-write this is
    what Linux does too (NVMe, AHCI), but should the file systems be
    told a reset happened so they can check what they care about?

The parts have their own open questions: eleven on user-mode drivers
([there](driver-framework-user-mode.md), "Open questions") and seven
on Device Manager ([there](driver-framework-device-manager.md), "Open
questions").
