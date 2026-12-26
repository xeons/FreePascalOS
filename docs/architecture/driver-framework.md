# Driver framework: loadable, replaceable drivers (DRAFT design)

<!-- summary: DRAFT: device nodes, matching, dependencies, composite and sub-nodes, modules, the KPI, hot swap, recovery, health reporters, power management, the DMA and firmware services, checking mode, migration; index of the parts (classes, user mode, comparison, Device Manager) -->

Status: **DRAFT. A design under discussion; the first parts of its
migration are built** ([the status note](driver-framework-status.md)
says which; what exists is described in [device-nodes.md](device-nodes.md)).
This note describes how drivers move out of the kernel image into
modules the kernel loads, unloads and replaces while it runs, and the
framework they are written against. The open questions are listed at
the end.

## Parts of this design

The design is split over several files. This one is the overview and
the kernel-mode framework; start here.

| Part | Holds |
|---|---|
| **This note** | goals; which drivers stay in the kernel; the device model (nodes, matching, dependencies, composite nodes, sub-nodes, class devices); framework services (interrupts, DMA, firmware, request queues); modules and the kernel programming interface; translating Linux drivers; boot flow; control; user-mode drivers in short; power management; tests; how today's code differs; what is decided; open questions |
| [Hot swap, recovery and checking mode](driver-framework-recovery.md) | hot swap (the resource ledger, rundown protection, the grace period, swapping a driver, what cannot be swapped); recovery (what counts as a failure, the recovery ladder, health reporters, fencing, hardware error records, faults in kernel-mode code, tests); checking mode and fault injection |
| [Status and migration plan](driver-framework-status.md) | which phases are built, what each found, and the migration plan |
| [Device classes: buses to networking](driver-framework-classes.md) | a survey of every driver class Linux has for consumer hardware, checked against this framework (what each class needs, what the kernel has today, the gaps and their design): how to read it, the summary of gaps, buses, input, storage, networking |
| [Device classes: graphics to guests](driver-framework-classes-devices.md) | the survey's second half: graphics and display, sound, cameras, platform and system devices, virtio, the missing drivers per target machine, what is out of scope |
| [User-mode drivers](driver-framework-user-mode.md) | which drivers run in user mode and why; driver hosts; device grants (registers, ports, configuration space, interrupts, DMA through the IOMMU, bus grants); the relay; the protocol (control channel, request rings, buffers, cancellation, versions); restart; the performance budget; tracing, record and replay, checking, fault injection; packaging, signing and match rules; `libdriver`; the migration phases U0 to U6 |
| [User-mode drivers: U1 as built](driver-framework-user-mode-u1.md) | what stage U1 built (USB interface grants with bus rings and their transfer policy, keyboard light and game controller classes through the relay, the driver index from package manifests, dual mode and its switching, qmk-backlight and gamepad-vendor in user mode, the usbtest driver), its tests, interrupt to event latency in both modes, what to try on real hardware, and the corrections to the design |
| [User-mode drivers: U2 as built](driver-framework-user-mode-u2.md) | what stage U2 built (USB stream pools, isochronous transfers and alternate settings through bus rings, a grant covering a function, the camera class relay and its restart, usb-video dual mode, the virtual UVC camera, usbisotest on QEMU's usb-audio), its tests, frame rate, drops, latency and processor time in both modes, what to try on the laptops' webcams, and the corrections to the design |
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
   repeated failures, and the user is told. See [driver-framework-recovery.md](driver-framework-recovery.md), "Recovery".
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
([class survey](driver-framework-classes-devices.md), "Driver gaps by target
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
  HealthReporters: PHealthReporter; { optional: diagnose, dump, recover; see driver-framework-recovery.md, "Health reporters" }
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

**As built (phase 5)**, in [module-loader.md](module-loader.md), with
these decisions where this design was silent, each Linux's way where
Linux has one:

- the signature is a section (`.fpos.signature`) over the whole file
  with its own bytes zeroed, not bytes appended after the object, so a
  module stays an ELF object every tool reads;
- an unsigned module, or one signed by a key the kernel does not have,
  loads with a log line unless `driver.require-signature`; a signature
  that does not verify is refused always (Linux's `EKEYREJECTED`);
- the build makes its own signing key on the first build unless
  `MODULE_SIGNING_KEY=` names one, and the kernel trusts the key its
  own build used (it is in the export table), as Linux's
  `signing_key.pem`;
- the export table holds hashes of the names, not the names (half the
  size; the build refuses collisions and checks every module's
  undefined symbols by name);
- library units stay in the kernel for now instead of library modules;
- the index rules are the drivers' tables as `FormatMatchRule` writes
  them, collected from the running drivers (`make module-rules`), and a
  module whose driver registers a rule its index entry lacks is logged;
- the boot pass (Linux's coldplug) runs when the system volume is
  chosen and before the first program; later nodes are looked up as the
  buses offer them;
- modules are never unloaded until phase 7.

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

### The line as drawn (phase 4)

The grouping is a list file, `kernel/programming-interface.list`, not
unit naming: renaming two hundred units would have changed every user
of them for no gain, and a list can say what Linux's `EXPORT_SYMBOL`
says, that only part of a unit is exported. Its sections:

- `[subject NAME]`: KPI units, grouped as above (runtime, definitions
  shared with programs, memory, synchronization, threads and timers,
  processors, interrupts, the device manager, the DMA and firmware
  services, the buses, ACPI, the device tree, system identity, the
  classes, options and the log, user-mode drivers). A unit listed
  bare is in the KPI whole; `Unit.Name: A B` exports only the routines
  and variables named, its types and constants being free as a C
  header's are (`Unit.Name:` with nothing after it: types and
  constants only). The core's units are listed that way (the
  scheduler's sleeps, the heap's four routines, the spin lock and
  event calls, `Kernel.Arch.Cpu`'s pause, interrupt flag, CPUID and MSR
  routines, one routine of the thread manager), the frameworks and
  buses whole.
- `[library NAME]`: driver units that other driver groups may use, the
  library modules of "FPC specifics": `usb-core` (the USB bus, its
  descriptors and interfaces, the xHCI transfers Bluetooth and the
  card reader use), `hid-core` (the report parser and the pointer,
  keyboard and consumer control decoding the USB and Bluetooth HID
  drivers share), `gamepad-core`, `mmc-core` (MMC/SD and Memory Stick),
  `ethernet-core` (rings, frame buffers, the card's registration and
  link), `virtio-pci`, `i8042`, `videocore-firmware`, `bcm2712-dma`.
  Linux's symbol namespaces play this part there.

Every kernel unit the list does not name is internal. A **driver
unit** is a unit under `kernel/drivers/`; its **group** is its
directory there (`network/wireless`, `graphics/intel`), standing for
the module it becomes until phase 5's manifests say exactly. A driver
unit may use its own group's units, library units, KPI units (and
only the listed symbols of a partial one) and the runtime.

**The other direction.** The core uses no driver unit at all, library
units included, as Linux's core calls no module: it reaches drivers
only through what they register. The one exception is the built-in
table, `Io.BuiltinDrivers`, which stands for the `BUILTIN=` list of
modules linked into the kernel and calls their registration routines
(at phase 5 the module loader calls the same routines of the modules
it links). What the core used to call by name is registered there:

- **Start stages** (`Io.DriverStartup`, as Linux's initcall levels):
  the input devices (after the serial console's input), the buses'
  reports (RP1 missing, the processor's own sensor, the IOMMU self
  test), the board's firmware (the Raspberry Pi's mailbox, its board
  and clocks), a watchdog found no other way, serial ports, the USB
  class drivers before xHCI enumerates, devices with no node (GENET,
  the simulated radio, platform xHCI and SD hosts, USB4), the drivers'
  threads, the tests' virtual devices. `Io.Startup` and
  `Kernel.Startup` run each stage where the old direct calls were;
  within a stage, routines run in the order the table registers them,
  which is the old order.
- **Providers and operations tables**, one per thing the core asks
  for: the platform's embedded controller, low-power idle device and
  USB4 controls (`Power.PlatformProviders`; Linux's
  `acpi_s2idle_dev_ops`), the hardware report's readers
  (`Io.HardwareReports`), the Bluetooth stack's HID profile
  (`Bluetooth.ProfileDrivers`, as hidp registers with L2CAP), the
  relay's USB bus and each bus's relays by node (`Relay.Buses`), the
  machine's model (`Drivers.MachineModel`), a board's line in the
  power summary (`Power.Summary`), the keyboards' counts
  (`Io.InputEvents`), drivers' debug shell commands
  (`Kernel.DebugShell`), the GPIO simulator's test pulls
  (`Relay.Admin`).
- **Code that was a driver moved to `kernel/drivers/`**: the
  Raspberry Pi's clock governor and fan control (`Power.BoardClocks`,
  a cpufreq driver), Bluetooth's HID host and HID over GATT, the
  relay's USB side (interfaces bound to relays, raw access,
  rematching, the tests' virtual USB devices). **Code that was the
  core's moved out**: the serial class's rings and opens, which the
  kernel's serial ports and the user-mode serial class share
  (`Drivers.SerialRing`, `Drivers.SerialPortOpens` in
  `kernel/devices`), a USB function's interface parsing the relay's
  streams use (`Drivers.UsbFunctionInterfaces` in `kernel/io`), the
  Device Manager's description of a relay binding (`Relay.Buses`).

So that the directory means what it says, the frameworks moved out of
`kernel/drivers/`: the graphics and display framework to
`kernel/graphics`, the kernel's own devices (console, memory,
pseudo-terminals, the user log, the disk class, the serial console's
input, the boot RAM disk) to `kernel/devices`, keyboard layouts and
translation to `kernel/input`, the IOMMU's domains and page tables to
`kernel/iommu`. Their unit names stay (`Drivers.Displays`): the
directory, not the prefix, decides.

**The check**, `make kpi-check` (`scripts/check-kpi.py`, part of
`make test`), has two passes, as modpost reads what a module leaves
undefined:

1. the sources: every unit a driver unit's uses clauses name (both
   branches of a conditional), and in a partial unit every routine or
   variable of its interface the driver's text names, unless the
   driver declares that name itself;
2. the objects of the last kernel build (`build/ARCH/kernel`): every
   undefined symbol of a driver's object (`UNIT_$$_ROUTINE`,
   `U_$UNIT_$$_VARIABLE`, type information) names a unit and routine,
   held to the same rules. This catches what the source pass's name
   matching cannot, such as an inline KPI routine that calls an
   internal one. Objects older than their source are skipped and
   counted.

Both passes also read the core's side: a core unit whose uses clauses
name a driver unit, or whose object links against one, fails, except
the built-in table. It also fails a list entry that names no unit, a
library unit outside `kernel/drivers/`, a KPI unit inside it, or a
listed symbol the unit does not declare. There is no exemption list.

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
| `driver.check=MODULE[,...]` | checking mode for these drivers ([recovery part](driver-framework-recovery.md), "Checking mode and fault injection") |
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

### As built (phase 8)

**The boot menu** (`boot/uefi/Loader.BootMenu.pas`) always has two
entries of its own after `\FreePascalOS\menu.txt`'s choices: **Safe
mode** (adds `safemode`) and **Disable a driver...**. With a menu.txt
the menu shows as before (its timeout counts down; any key stops it);
without one it shows only when a key is waiting as the loader starts
(Esc, F8, the space bar, any key), with "Start FreePascalOS" first, so
an ordinary boot costs nothing. Keys only: Up, Down and Enter, 1 to 9
for menu.txt's choices, S and D. The driver list comes from
`\FreePascalOS\boot\drivers`, written by `scripts/build-modules.py`
beside the boot set from `kernel/modules.list` (every boot, demand and
system module but the test modules, `NAME DESCRIPTION`), and carried
wherever the boot set is (images, the installed ESP, USB sticks).
Space marks, T types names (comma separated; for a driver the list
does not have, or a volume without the file), Enter starts with them
joined to options.txt's own `driver.disable=` (`Loader.Options`'s
`MergeListOption`: one word, `driver.disable=rtl8139,ahci,virtio-net`),
Esc goes back. The menu is drawn as text through the firmware's console,
which firmware draws on its graphical screen and copies to a serial
console: one menu for both, as systemd-boot has (Windows' F8 menu is
text too). It changes nothing on disk.

**Safe mode** (`safemode`, `Modules.Requests`): the boot set as always,
then only the modules `kernel/modules.list` marks `safe` (the keyword,
like `library`: i2c-hid and what an I2C touchpad or keyboard needs,
designware-i2c, intel-lpss-i2c, amd-gpio, intel-gpio; USB and PS/2
input are in the boot set already), none of class `system`, and no
other demand module, at boot or later. The display stays on the
firmware's framebuffer (no GPU module loads). Every device whose driver
is left out is DEVICE-DISABLED/SAFE-MODE with "safe mode: NAME is not
loaded in safe mode" (`Io.DeviceManager`'s reasons for a driver
disabled for one boot: `driver.disable=`, safe mode, last known good,
each its own status code and words). Windows' SafeBoot\Minimal list is
the same idea (a fixed set of drivers by group); Linux has no safe mode
of its own (`modprobe.blacklist=` and `init=` are the tools). The
desktop's four corners say "Safe mode" and a balloon says what was left
out; login says it before its first prompt and `devices info` after its
counts (`Sys.DriverBootState`); `/dev/modules` says `safe-mode on`.

**Last known good** (`Modules.LastKnownGood`): the boot pass and the
module thread now load one module at a time, each with its devices
bound before the next (the module's starts are the risky part; a
device several of the pass's modules match waits for the last of them,
so the best ranked driver takes it: module-loader.md, "Demand
loading"), and
before each load a 64-byte record "starting NAME" is written in place
and synced to the disk (the file system's journal commit); "settled"
once the pass is done. Kept in `/var/lib/drivers/last-start` on the
system volume, or `\FreePascalOS\logs\last-start` on a live medium's
ESP (where its boot logs go); a RAM disk keeps none. A file, not a UEFI
variable: a write per module load would wear the firmware's flash, and
Windows keeps its boot status in a file too (bootstat.dat); a variable
is also unreachable from a network boot. The next boot reads it first:
a record that still says "starting" names the module in the boot log
("[modules] last known good: the last boot stopped while NAME was
starting: ..."), and with `driver.last-known-good=on` (default off, as
the design asks) the module is left out for that boot only,
DEVICE-DISABLED/LAST-KNOWN-GOOD, `/dev/modules` saying
`last-known-good NAME disabled` (or `named` without the setting); the
desktop's balloon, login and `devices info` say so. The setting is
Control Panel's Devices and drivers page (the boot volume's options
file, through the system settings service, which now accepts
`driver.last-known-good`). Boot modules are not covered: a crash while
one starts is before the system volume; the boot menu's Disable a
driver... is for them. Windows' last known good restores a whole
control set; this leaves out one module, closer to its automatic
driver rollback after a failed boot.

**Device Manager's M4 kernel side** (`Io.DevicePowerQueries`,
`Io.DeviceCounters`): DevicePartPower (the runtime power record, who
holds the device up in words, the bus's state, wake from PCI PME and
the companion's `_PRW` and whether armed, the firmware's standby
constraint and what the last suspend to idle found: the list is now
read at boot), DevicePartCounters (each node's requests through its
queues or, for a disk whose driver has none, the block gate: started,
completed, failed, timed out, bytes, in flight, latency in power-of-two
microsecond buckets; queue holds, its vectors' interrupts, suspends,
resumes, recoveries, and up to eight counters a driver registers,
`RegisterDeviceCounter`), and DeviceActionPowerPolicy (allow or forbid
idle power-down, Linux's `power/control`, root only). Counted with
atomic adds and no lock. The user side is in the Device Manager part,
"M2 to M6 as built (phase 8)".

Tests: `make control-qemu-test` (safe mode, the boot menu driven over
the serial console, last known good with the recovery test's module
hanging in its start: `driver.inject=recovery-test:hang-in=start`, now
also honoured by StartDevice); `make devices-test` (the power part and
the new views).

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

What is built of this is in
[driver-framework-runtime-power.md](driver-framework-runtime-power.md).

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
| Runtime power | the core, PCI D-states and PME, ACPI power resources, PCI ports, direct complete, the standby constraint check and NVMe APST ([driver-framework-runtime-power.md](driver-framework-runtime-power.md)); USB selective suspend, xHCI, I2C, amdgpu BOCO, class holds and latency requests not yet | use counts, idle delays, power domains, wake | 4a (done but those) |
| Recovery | per driver: the Intel Wi-Fi firmware restart; USB re-enumeration; bounded requests; interrupt storm masking; hardware watchdogs | health reporters and one ladder | 9 |
| Hardware errors | hardware error records ([hardware-errors.md](hardware-errors.md)): x86 machine checks (banks, CMCI, AMD's threshold and deferred interrupts, the poll, the #MC handler), APEI (HEST's generic sources, BERT, ERST, EINJ), PCIe AER and DPC with driver error routines; one ring, `/dev/hardwareerrors`, `hwreport --errors`, Device Manager. Recovery that needs a driver stopped and started waits for a restart routine (`SetPciRecoveryRestart`); IOMMU faults, storage and USB errors are not records yet; arm64's RAS registers and SDEI are not read | the rest of the sources as records; recovery through the node's ladder | 9a (done but for those), 3 and 9 |
| Classes | block, network, wireless, sound, input, gamepads, cameras, graphics, backlight, keyboard backlight, ambient light, thermal zones, batteries exist, each with its own registration style | one registration shape taking the node; new classes from the survey | 1 onward, class by class |
| What programs see | `/dev` class devices; `CallReadHardwareData` and `hwreport` for the raw hardware; `/dev/devices` with every bus's nodes, their drivers, states, resources, links, power, counters, health reporters, modules and trace rings, the timeline and per-open events (libdevices reads it: Device Manager and the `devices` and `drivers` commands, M0 to M6: views, every page, actions with their impact, undo and kept actions, earlier boots, the developer tools, parity files) | the same | done (M0 and M1 first, M2 with phase 1's PCI step, M3 to M6 in phase 8) |
| The KPI line | `kernel/programming-interface.list` and `make kpi-check`: drivers use only the KPI and library units; the frameworks out of `kernel/drivers/`. The core still calls drivers by name (startup, reports, the relay, Bluetooth's HID host) | the core reaches drivers only through registration and the class interfaces | 4 (done but the core's calls into drivers), 5 |
| Where drivers run | all in the kernel image; the Bluetooth and wireless *services* in user mode hold policy only | kernel modules and user-mode driver hosts | 5 and U0 onward |
| Checking | heap checks (kernel option `heapchecks`), the static interrupt-handler check, self tests at boot | checking mode per driver and fault injection | alongside 2, 3 and 9 |

Two things in the kernel today are already what the design wants and
only need the framework put under them: the Intel Wi-Fi driver's
bounded firmware restart (a health reporter in all but name), and the
USB4 code's hot plug of PCI functions below a tunnel (the general PCI
hot-plug path).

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
- **What phase 5 leaves built in (2026-12-25):** the core list above as
  written: the ACPI core drivers with the EC's region handler, the
  serial ports with the debug port, the watchdogs and their feeder,
  the boot set until phase 6. Every demand driver of the list is a
  module on amd64; driver ranking no longer depends on registration
  order (Linux's id over class, `hid-generic` yielding, sound's inputs
  named by a rule). Module loading on arm64 hardware is untested; arm64
  builds the modules in until a board has loaded one.
- **The boot set as built (phase 6, 2026-12-25;
  [boot-set.md](boot-set.md)):** one generic boot set on every image
  and the installed system (question 1, below); the loader reads the
  files and the kernel links and verifies them (one verifier, as Linux
  with an initramfs); a boot module's entries run at the stages their
  built-in calls had; a missing or refused boot module is not fatal
  (named, loaded from `/lib/modules` when the system volume is
  reachable); library modules for xHCI with the USB core and for the
  i8042 ports; the always-loaded class renamed `system`, `boot` meaning
  the boot set (NT's system-start and boot-start).

## Open questions

1. **Boot set granularity.** One generic boot set on every image
   (simple, about 2–3 MB), or one per machine written by the installer
   (smaller, but a moved disk may not boot)? Proposal: generic on the
   live image, per machine after install, plus the generic one as a
   boot menu fallback. Phase 6 ships the generic one everywhere, the
   installed system too (816 KiB; a moved disk boots); the per-machine
   set is left for later ([boot-set.md](boot-set.md), "Decisions").
2. **Network stack and file systems.** Core, as proposed, or modules too
   (Linux makes file systems modules)? Making the less-used file systems
   (NTFS, APFS, HFS+) demand modules is cheap; the network stack's core
   is not worth it.
3. **Signing key handling** for local builds: a per-developer key, or
   the build signs with a key kept outside the repository, with
   `driver.require-signature` off in development images.
4. **Kept handles across a swap** for disks and sound: in the first
   swap phase, or later? Decided, in the first (phase 7): a disk's
   handles stay open across a swap or a restart, its requests wait at
   its gate and a transfer, a batch of writes or a flush the stop cut
   short is sent again (at most 5 times, NVMe's `nvme_max_retries`, as
   blk-mq requeues what a reset ended); an audio output is held, its
   streams, `/dev` entry and the default kept, writes and drains
   waiting, and the next registration of its node takes it back
   ([driver-framework-recovery.md](driver-framework-recovery.md), "As
   built (phase 7)"; [stop-and-start.md](stop-and-start.md), "Class
   holds").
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
