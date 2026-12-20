# Driver framework: loadable, replaceable drivers (DRAFT design)

Status: **DRAFT. A design under discussion, not implemented; nothing
here is decided yet.** This note describes how
drivers move out of the kernel image into modules the kernel loads,
unloads and replaces while it runs. It is written to be argued with
before any code exists; the open questions are listed at the end.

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
7. Later, drivers that don't need the kernel's speed can run **in user
   mode** (cameras, fingerprint readers, RGB lighting, printers).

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
| User-mode drivers | FUSE, uio, vfio | user-mode driver framework | DriverKit (system extensions) | A later phase: a user-mode driver host |
| Signing | module signatures, lockdown | driver signing | notarized system extensions | Module signatures checked by the kernel; required with a kernel option |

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
  the HPET and the architectural timers, the IOMMU;
- firmware tables: ACPI and its AML interpreter, the device tree;
- the PCI core: configuration space, enumeration, resources, MSI and
  hot plug;
- the I/O core: the device tree and its manager (below), block devices,
  partitions, device files, the VFS, the network stack and the sound and
  graphics frameworks (not their hardware drivers);
- the firmware framebuffer console and the serial debug port, so a
  failure before any driver is loaded can still be seen;
- the module loader, the driver index and signature checking.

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
  - USB: `usb:v8087p0026`, `usb:c E0 s01 p01`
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
  Suspend, Resume: TPowerRoutine;
  ...
end;
```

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
- the device manager: nodes, resources, interrupts, power;
- buses: PCI, USB, I2C, SPI, GPIO, ACPI methods, the device tree;
- frameworks: block devices, network adapters, wireless, sound, input
  and HID, graphics, cameras, Bluetooth, platform;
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
`RegisterPowerHandler`, `RegisterUsbClassDriver`, `RequestFirmware`,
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
   in a swap. Turn off its interrupts. With the IOMMU, revoke the
   device's DMA mappings, so hardware still running can't write into
   memory that gets freed.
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

**Limits:** 3 recoveries in 10 minutes for one device. After that, the
driver is disabled for that device until reboot, the device shows as
failed in Device Manager, and the notice offers to report it. The same
driver failing on its first start at the next boot falls under "last
known good".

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

The boot menu gets "Safe mode" and "Disable a driver..." entries. On
real hardware the second is what would have saved a reflash during the
Framework bring-up: a driver that crashes or powers the machine off can
be left out for one boot, from the boot menu.

**Last known good:** a demand module that was being started when the
machine last crashed or lost power is named in the next boot log. With a
setting on, it is disabled automatically for one boot, and the desktop
says so.

### Commands and the Control Panel

- `drivers` lists:
  - the modules loaded;
  - the device tree with each node's driver, state and resources;
  - nodes with no driver;
  - and the ledger (`drivers resources nvme`).
- `drivers load|unload|reload NAME`, `drivers bind NODE NAME`, and
  `drivers disable|enable NAME` (persistent). Changes need an
  administrator, through the settings service, like the other system
  settings.
- **Device Manager** in the Control Panel shows:
  - the tree, devices with problems flagged, and properties (identifiers,
    resources, driver, version, power state);
  - disable and enable, choose a driver, reload, and roll back to the
    previous version kept in `/lib/modules/<version>/previous/`.

  Windows XP's Device Manager is the model.

### Security

- Loading, unloading and binding need root; userland asks through the
  settings service with the administrator check.
- Modules are signed at build time with the project's key. The kernel
  checks signatures, and with `driver.require-signature` refuses
  unsigned modules, so a writable `/lib/modules` is not a way into the
  kernel.
- Under a future Secure Boot chain, the loader's own signature covers
  the kernel, and the kernel's key covers the modules.

## User-mode drivers (later phase)

Some drivers don't need to be in the kernel at all. They talk to their
device through a bus the kernel already drives, and their mistakes
shouldn't crash the machine:
- USB cameras (UVC);
- fingerprint readers (the Goodix, which Linux also drives from user
  space);
- the SteelSeries keyboard and light-bar lighting;
- printers and scanners;
- many HID gadgets.

A **driver host** process runs them. The kernel gives it a device node's
USB interfaces (or an I2C or HID device) through a narrow device-file
interface. Endpoints, transfers and interrupts are relayed; DMA and
memory mapping are not. The framework a user-mode driver serves (camera
frames, input reports) is exposed back through the same frameworks
kernel drivers use. A crash restarts the host and the device, nothing
more.

This is macOS's DriverKit and Windows' user-mode driver framework. It
comes after kernel modules work, and is optional per driver.

## Power management

Suspend to idle and suspend to RAM already walk registered power
handlers in stages. With device nodes:
- the order comes from the tree: children before parents on the way
  down, parents first on the way up;
- the handlers come from each node's driver stack.

The existing `RegisterPowerHandler` calls become the drivers' `Suspend`
and `Resume` routines. A module can't be unloaded during a suspend, and
a swap waits for resume.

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

## Migration plan

Each phase leaves a working system. The order puts the parts that pay
off on their own first.

1. **Device nodes and the device manager, still in one image.** Buses
   create nodes; drivers register descriptions instead of being called
   from `Io.Startup`; matching replaces each driver's own scanning. Adds
   `driver.disable=` and the unbound-devices log. No loader yet.
2. **The resource ledger.** Owners on the existing allocation and
   registration routines, checks after `RemoveDevice`, and leak reports.
   Finds driver bugs today.
3. **Stop and start for every driver.** Each driver implements
   `StopDevice` and `RemoveDevice` properly. Test them by unbinding and
   rebinding built-in drivers (`drivers rebind`) in QEMU, still with no
   modules. This is most of hot swap's difficulty, and it also makes
   unplugging and USB4 removal correct.
4. **The KPI line.** Group the units, add the build check, move driver
   uses of internals across the line, and split shared helpers into
   library units.
5. **The module loader.** ELF relocatable modules, the export table, the
   module area, signatures, `.fmod` builds, `/lib/modules` and the
   index. First a leaf driver (HDMI audio or the camera) as a demand
   module, then all demand drivers.
6. **The boot set.** Loader support, the boot-set file, and storage and
   USB as boot modules; `BUILTIN=` for development images.
7. **Swap and unload,** with rundown, the grace period, held requests,
   reload and roll back.
8. **Control:** the Device Manager page, the boot menu entries, safe
   mode, and last known good.
9. **Recovery:**
   - request watchdogs, device failure reports, fencing, resets and
     restarts;
   - after that, recovery points for faults in module code;
   - then separated allocations, and protection keys where the hardware
     has them.

   Request watchdogs and device resets need only phases 1–3, so they can
   come early for the drivers that fail most (Wi-Fi, GPU).
10. **User-mode driver host** (optional, per driver).

Phases 1–3 are worth doing even if modules were never built. They fix
the startup order by hand, silent missing devices, leaks, and incomplete
removal on unplug.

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
