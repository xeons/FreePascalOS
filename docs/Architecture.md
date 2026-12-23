# FreePascalOS architecture

The architecture notes are split by topic into the files under
[docs/architecture/](architecture/), plus [Graphics.md](Graphics.md) and
[Lazarus.md](Lazarus.md). This file holds the overview and an index of
every section in them.

## Finding and updating a section

- **Finding:** sources and other documents cite sections by title, as in
  `docs/Architecture.md, "Heap checking"`. Search for the title in this
  file: the index below has one line per section, linked to the file
  that holds it. To search the text itself, use
  `grep -rn "phrase" docs/architecture/ docs/Graphics.md docs/Lazarus.md`.
- **Updating:** edit the topic file that holds the section, or add a
  section to the topic it belongs to. A new topic gets its own file in
  docs/architecture/, starting with `# Title` and a
  `<!-- summary: ... -->` line (and an entry in `ORDER` in
  scripts/docs-index.py, to place it in reading order).
- **The index:** after adding, renaming or removing a heading, run
  `scripts/docs-index.py` to regenerate the index; `make docs-check`
  (part of `make test`) fails while it is stale. Keep each topic file
  under about 1500 lines: split one that grows past that by subtopic.
- Section titles are cross-references, so a renamed heading means
  updating the places that quote it (`grep -rn '"Old title"'`).

## Layers

The kernel follows the layering of Windows NT, using plain descriptive names
instead of NT's terminology.

```
+-----------------------------------------------------------+
|  User mode: sh, coreutils -> libcoreutils, libsystem       |
|  graphical programs -> libcontrols -> libwindowing ->      |
|    libfont -> libdrawing -> libsystem                      |
|  image files: libimage -> libdrawing (see "Images")        |
|  compression: libcompression -> libsystem                  |
+=================== system calls (syscall) ================+
|  Processes (processes, threads, address spaces, handles,   |
|             image loader, system calls)                    |
|  I/O       (block devices, file systems, pipes, console)   |
|  Objects   (object manager, reference counting, names)     |
|  Memory    (page frames, page tables, heap, stacks)        |   "executive"
+-----------------------------------------------------------+
|  Kernel core                                               |
|  priority levels, spin locks, interrupt dispatch,          |
|  scheduler, clock, events, panic                           |
|  core/<arch>: descriptor tables, stubs, context switch     |
+-----------------------------------------------------------+
|  HAL (hal/<arch>): interrupt controller, timers, serial    |
+-----------------------------------------------------------+
|  Hardware                                                  |
+-----------------------------------------------------------+
```

Unit names carry their layer as a prefix: `Hal.*`, `Kernel.*`, `Memory.*`,
`Objects.*`, `Processes.*`, `Io.*`, `Network.*`, `Drivers.*`, `Runtime.*`
and `Debug.*`. Architecture specific
units have `Arch` in their name (`Kernel.Arch.*`, `Memory.Arch.*`) or live in
`hal/<arch>`.

## Architecture independence

Every architecture provides units with the **same names and interfaces** in
its own directory (`kernel/core/amd64`, `kernel/memory/amd64`, `hal/amd64`,
`shared/amd64`, `boot/uefi/amd64`, and so on). The Makefile puts only the
selected architecture's directories on the unit search path, so the rest of
the kernel never contains `{$ifdef CPU...}` blocks.

The AArch64 port (`ARCH=arm64`, see "The AArch64 port" below) supplies,
among others:

| Unit                          | x86-64 implementation           | AArch64 implementation             |
|-------------------------------|---------------------------------|------------------------------------|
| `Kernel.Arch.Cpu`             | cli/sti, CR registers, MSRs     | DAIF, system registers (`.s`)      |
| `Kernel.Arch.PriorityLevel`   | CR8 task priority register      | GIC priority mask register         |
| `Kernel.Arch.ContextSwitch`   | saves RBX, RBP, R12-R15, RFLAGS | saves X19-X30, DAIF                |
| `Kernel.Arch.TrapFrame` etc.  | IDT, interrupt stubs, TSS       | exception vector table (VBAR_EL1)  |
| `Memory.Arch.PageTables`      | 4-level x86-64 paging           | 4-level AArch64 translation        |
| `Hal.Platform`                | local APIC, PIT                 | GICv2, generic timer, PSCI         |
| `Hal.InterruptController`     | I/O APICs, MSI to a local APIC  | GIC SPIs, MSI through GICv2m       |
| `Hal.SerialPort`              | 16550 UART                      | PL011 / mini UART from ACPI SPCR   |
| `Hal.DmaCoherency`            | nothing (DMA snoops the caches) | DC CVAC / CIVAC / IVAC by address  |
| `Processes.Arch.UserContext`  | x86 exception context           | AArch64 exception context          |

Code that cannot be Pascal is in GNU assembler files next to the units
(`kernel/core/<arch>/*.s`, `boot/uefi/<arch>/*.s`); the Makefile
assembles every one of them.

## Coding conventions

- Descriptive names for everything; no abbreviations or clever one-liners.
- One responsibility per unit; small files.
- Interfaces are documented at the top of each unit.
- Loops over unsigned counts use `while` (or `for I := 1 to Count`), never
  `for I := 0 to Count - 1`, which wraps around when `Count` is zero.
- A routine that takes the address of a record parameter declares it
  `constref` or `var`, never `const`, which may pass a copy.
- Assembly is Intel syntax (`{$asmmode intel}`) and limited to small,
  commented routines in architecture specific units.

## Index

<!-- index:start (generated by scripts/docs-index.py; do not edit by hand) -->

### [Toolchain and native Free Pascal](architecture/toolchain.md)

Cross toolchain, the FreePascalOS FPC target, linking, line info, packages, Lazarus groundwork

- [Toolchain approach](architecture/toolchain.md#toolchain-approach)
- [Unsigned loop counters](architecture/toolchain.md#unsigned-loop-counters)
- [Checked builds](architecture/toolchain.md#checked-builds)
- [Warnings](architecture/toolchain.md#warnings)
- [Native Free Pascal](architecture/toolchain.md#native-free-pascal)
  - [A target of its own](architecture/toolchain.md#a-target-of-its-own)
  - [Linking](architecture/toolchain.md#linking)
  - [Line information](architecture/toolchain.md#line-information)
  - [Units in libraries](architecture/toolchain.md#units-in-libraries)
  - [On the system disk](architecture/toolchain.md#on-the-system-disk)
  - [Free Pascal's packages](architecture/toolchain.md#free-pascals-packages)
  - [Ports](architecture/toolchain.md#ports)
  - [Tests](architecture/toolchain.md#tests)
  - [Towards Lazarus](architecture/toolchain.md#towards-lazarus)

### [Boot sequence](architecture/boot.md)

UEFI boot, the boot menu, network boot

- [Boot sequence](architecture/boot.md#boot-sequence-1)
  - [The boot menu](architecture/boot.md#the-boot-menu)
  - [Network boot](architecture/boot.md#network-boot)
    - Waiting for the system volume ([in Network boot](architecture/boot.md#network-boot))
    - A compressed RAM disk ([in Network boot](architecture/boot.md#network-boot))

### [Kernel memory and priority levels](architecture/kernel-memory.md)

x86-64 address space, kernel memory protection, interrupt priority levels

- [Virtual address space (x86-64)](architecture/kernel-memory.md#virtual-address-space-x86-64)
- [Kernel memory protection](architecture/kernel-memory.md#kernel-memory-protection)
  - W^X ([in Kernel memory protection](architecture/kernel-memory.md#kernel-memory-protection))
  - The processor's protections ([in Kernel memory protection](architecture/kernel-memory.md#kernel-memory-protection))
  - Tests ([in Kernel memory protection](architecture/kernel-memory.md#kernel-memory-protection))
- [Interrupt priority levels](architecture/kernel-memory.md#interrupt-priority-levels)

### [Scheduling and synchronization](architecture/scheduling.md)

Scheduler, processor layout, hybrid CPUs, QoS, real-time, groups, isolation, boosts, priority inheritance, locks

- [Scheduling](architecture/scheduling.md#scheduling)
  - [Processor layout](architecture/scheduling.md#processor-layout)
  - [Hybrid processors](architecture/scheduling.md#hybrid-processors)
  - [Processor performance (clock requests)](architecture/scheduling.md#processor-performance-clock-requests)
  - [Thread quality of service](architecture/scheduling.md#thread-quality-of-service)
  - [Real-time policies](architecture/scheduling.md#real-time-policies)
  - [Timer slack](architecture/scheduling.md#timer-slack)
  - [Group processor limits](architecture/scheduling.md#group-processor-limits)
  - [Processor isolation](architecture/scheduling.md#processor-isolation)
  - [Taking processors offline](architecture/scheduling.md#taking-processors-offline)
  - [Every thread's scheduling, seen from user mode](architecture/scheduling.md#every-threads-scheduling-seen-from-user-mode)
  - [Priority boosts](architecture/scheduling.md#priority-boosts)
  - [Priority classes](architecture/scheduling.md#priority-classes)
  - [Fair share between processes](architecture/scheduling.md#fair-share-between-processes)
  - [Priority inheritance](architecture/scheduling.md#priority-inheritance)
  - [Locks and synchronization objects](architecture/scheduling.md#locks-and-synchronization-objects)
    - Timing windows ([in Locks and synchronization objects](architecture/scheduling.md#locks-and-synchronization-objects))

### [Clock, power and processors](architecture/clock-power-processors.md)

Clock and timers, idle states, power and temperature, multiprocessor bring-up

- [The clock and timers](architecture/clock-power-processors.md#the-clock-and-timers)
- [Power, idle states and temperature](architecture/clock-power-processors.md#power-idle-states-and-temperature)
  - Idle states ([in Power, idle states and temperature](architecture/clock-power-processors.md#power-idle-states-and-temperature))
  - The broadcast timer ([in Power, idle states and temperature](architecture/clock-power-processors.md#power-idle-states-and-temperature))
  - The HPET as the broadcast timer ([in Power, idle states and temperature](architecture/clock-power-processors.md#power-idle-states-and-temperature))
  - Performance states on PCs ([in Power, idle states and temperature](architecture/clock-power-processors.md#power-idle-states-and-temperature))
  - Thermal zones ([in Power, idle states and temperature](architecture/clock-power-processors.md#power-idle-states-and-temperature))
  - ACPI ([in Power, idle states and temperature](architecture/clock-power-processors.md#power-idle-states-and-temperature))
  - The Raspberry Pi ([in Power, idle states and temperature](architecture/clock-power-processors.md#power-idle-states-and-temperature))
  - Calls and tools ([in Power, idle states and temperature](architecture/clock-power-processors.md#power-idle-states-and-temperature))
  - Tests ([in Power, idle states and temperature](architecture/clock-power-processors.md#power-idle-states-and-temperature))
  - Tests ([in Power, idle states and temperature](architecture/clock-power-processors.md#power-idle-states-and-temperature))
- [Several processors](architecture/clock-power-processors.md#several-processors)

### [Laptop platform](architecture/laptop-platform.md)

system keys, backlight, lid and AC adapter, the Framework embedded controller, keyboard backlight, ambient light, USB-C ports, the Laptop page

- [System keys](architecture/laptop-platform.md#system-keys)
  - Where they come from ([in System keys](architecture/laptop-platform.md#system-keys))
  - Parsing ([in System keys](architecture/laptop-platform.md#system-keys))
  - Key codes ([in System keys](architecture/laptop-platform.md#system-keys))
  - The driver ([in System keys](architecture/laptop-platform.md#system-keys))
  - On the desktop ([in System keys](architecture/laptop-platform.md#system-keys))
- [The backlight](architecture/laptop-platform.md#the-backlight)
  - Backends ([in The backlight](architecture/laptop-platform.md#the-backlight))
  - ACPI video ([in The backlight](architecture/laptop-platform.md#the-backlight))
  - AMD's panel ([in The backlight](architecture/laptop-platform.md#the-backlight))
  - Keys and the scale ([in The backlight](architecture/laptop-platform.md#the-backlight))
  - Kept ([in The backlight](architecture/laptop-platform.md#the-backlight))
- [The lid and the AC adapter](architecture/laptop-platform.md#the-lid-and-the-ac-adapter)
  - Found ([in The lid and the AC adapter](architecture/laptop-platform.md#the-lid-and-the-ac-adapter))
  - Events ([in The lid and the AC adapter](architecture/laptop-platform.md#the-lid-and-the-ac-adapter))
  - The lid's action ([in The lid and the AC adapter](architecture/laptop-platform.md#the-lid-and-the-ac-adapter))
  - The power button ([in The lid and the AC adapter](architecture/laptop-platform.md#the-lid-and-the-ac-adapter))
- [The Framework embedded controller](architecture/laptop-platform.md#the-framework-embedded-controller)
  - Which controller ([in The Framework embedded controller](architecture/laptop-platform.md#the-framework-embedded-controller))
  - Found safely ([in The Framework embedded controller](architecture/laptop-platform.md#the-framework-embedded-controller))
  - The protocol ([in The Framework embedded controller](architecture/laptop-platform.md#the-framework-embedded-controller))
  - What it gives ([in The Framework embedded controller](architecture/laptop-platform.md#the-framework-embedded-controller))
  - Controls ([in The Framework embedded controller](architecture/laptop-platform.md#the-framework-embedded-controller))
- [The keyboard backlight](architecture/laptop-platform.md#the-keyboard-backlight)
  - The Framework Laptop 16's modules ([in The keyboard backlight](architecture/laptop-platform.md#the-keyboard-backlight))
  - The embedded controller's ([in The keyboard backlight](architecture/laptop-platform.md#the-keyboard-backlight))
- [The ambient light sensor](architecture/laptop-platform.md#the-ambient-light-sensor)
  - Automatic brightness ([in The ambient light sensor](architecture/laptop-platform.md#the-ambient-light-sensor))
- [USB-C ports](architecture/laptop-platform.md#usb-c-ports)
- [Calls, settings and pages](architecture/laptop-platform.md#calls-settings-and-pages)
  - Calls ([in Calls, settings and pages](architecture/laptop-platform.md#calls-settings-and-pages))
  - System settings service ([in Calls, settings and pages](architecture/laptop-platform.md#calls-settings-and-pages))
  - Control Panel ([in Calls, settings and pages](architecture/laptop-platform.md#calls-settings-and-pages))
- [Logs on a real machine](architecture/laptop-platform.md#logs-on-a-real-machine)
- [Tests](architecture/laptop-platform.md#tests)

### [Device interrupts and ACPI](architecture/interrupts-acpi.md)

Interrupt dispatch, the ACPI namespace and AML, sleep states, suspend to RAM

- [Device interrupts](architecture/interrupts-acpi.md#device-interrupts)
  - Platform devices' interrupts ([in Device interrupts](architecture/interrupts-acpi.md#device-interrupts))
  - Interrupt remapping ([in Device interrupts](architecture/interrupts-acpi.md#device-interrupts))
- [The ACPI namespace and its AML](architecture/interrupts-acpi.md#the-acpi-namespace-and-its-aml)
- [ACPI events, sleep states and shutting down](architecture/interrupts-acpi.md#acpi-events-sleep-states-and-shutting-down)
- [Suspend to RAM](architecture/interrupts-acpi.md#suspend-to-ram)
  - Wake sources ([in Suspend to RAM](architecture/interrupts-acpi.md#suspend-to-ram))
  - Memory type ranges ([in Suspend to RAM](architecture/interrupts-acpi.md#suspend-to-ram))
- [Suspend to idle](architecture/interrupts-acpi.md#suspend-to-idle)
  - Tests ([in Suspend to idle](architecture/interrupts-acpi.md#suspend-to-idle))

### [I/O, storage and the I/O manager](architecture/io.md)

Block I/O, drivers/devices/requests, USB hubs, SD cards, platform devices, serial ports, DMA

- [I/O and storage](architecture/io.md#io-and-storage)
  - Discarding ([in I/O and storage](architecture/io.md#io-and-storage))
- [The I/O manager: drivers, devices, requests](architecture/io.md#the-io-manager-drivers-devices-requests)
  - [SD cards](architecture/io.md#sd-cards)
  - [Platform devices](architecture/io.md#platform-devices)
  - [Serial ports](architecture/io.md#serial-ports)
  - [DMA and cache coherency](architecture/io.md#dma-and-cache-coherency)
    - Contiguous physical runs ([in DMA and cache coherency](architecture/io.md#dma-and-cache-coherency))
  - [xHCI on real controllers](architecture/io.md#xhci-on-real-controllers)
    - USB4 (TODO) ([in xHCI on real controllers](architecture/io.md#xhci-on-real-controllers))
  - [USB hubs](architecture/io.md#usb-hubs)

### [USB4 and Thunderbolt](architecture/usb4-thunderbolt.md)

the host interface driver, control packets, the software connection manager, tunnels, PCI hot plug, the usb4 command and Control Panel page

- [Pieces](architecture/usb4-thunderbolt.md#pieces)
- [The host interface](architecture/usb4-thunderbolt.md#the-host-interface)
  - Finding it ([in The host interface](architecture/usb4-thunderbolt.md#the-host-interface))
  - Power ([in The host interface](architecture/usb4-thunderbolt.md#the-host-interface))
  - Registers ([in The host interface](architecture/usb4-thunderbolt.md#the-host-interface))
  - Rings ([in The host interface](architecture/usb4-thunderbolt.md#the-host-interface))
  - Interrupts ([in The host interface](architecture/usb4-thunderbolt.md#the-host-interface))
  - Suspend ([in The host interface](architecture/usb4-thunderbolt.md#the-host-interface))
- [Control packets](architecture/usb4-thunderbolt.md#control-packets)
  - Events ([in Control packets](architecture/usb4-thunderbolt.md#control-packets))
- [Handing the domain over](architecture/usb4-thunderbolt.md#handing-the-domain-over)
- [The connection manager](architecture/usb4-thunderbolt.md#the-connection-manager)
  - Threads ([in The connection manager](architecture/usb4-thunderbolt.md#the-connection-manager))
  - The host router ([in The connection manager](architecture/usb4-thunderbolt.md#the-connection-manager))
  - A connection ([in The connection manager](architecture/usb4-thunderbolt.md#the-connection-manager))
  - An unplug ([in The connection manager](architecture/usb4-thunderbolt.md#the-connection-manager))
  - The loop ([in The connection manager](architecture/usb4-thunderbolt.md#the-connection-manager))
- [Paths and tunnels](architecture/usb4-thunderbolt.md#paths-and-tunnels)
  - HopIDs ([in Paths and tunnels](architecture/usb4-thunderbolt.md#paths-and-tunnels))
  - Path entries ([in Paths and tunnels](architecture/usb4-thunderbolt.md#paths-and-tunnels))
  - PCIe ([in Paths and tunnels](architecture/usb4-thunderbolt.md#paths-and-tunnels))
  - USB3 ([in Paths and tunnels](architecture/usb4-thunderbolt.md#paths-and-tunnels))
  - Which adapters ([in Paths and tunnels](architecture/usb4-thunderbolt.md#paths-and-tunnels))
  - DisplayPort ([in Paths and tunnels](architecture/usb4-thunderbolt.md#paths-and-tunnels))
  - Bandwidth ([in Paths and tunnels](architecture/usb4-thunderbolt.md#paths-and-tunnels))
- [Who decides what is tunneled](architecture/usb4-thunderbolt.md#who-decides-what-is-tunneled)
- [PCI hot plug below a tunnel](architecture/usb4-thunderbolt.md#pci-hot-plug-below-a-tunnel)
- [Diagnostics](architecture/usb4-thunderbolt.md#diagnostics)
  - The log ([in Diagnostics](architecture/usb4-thunderbolt.md#diagnostics))
  - The usb4 command ([in Diagnostics](architecture/usb4-thunderbolt.md#diagnostics))
  - The Control Panel ([in Diagnostics](architecture/usb4-thunderbolt.md#diagnostics))
  - Hardware data ([in Diagnostics](architecture/usb4-thunderbolt.md#diagnostics))
- [Testing](architecture/usb4-thunderbolt.md#testing)
- [Not done yet](architecture/usb4-thunderbolt.md#not-done-yet)

### [File systems](architecture/file-systems.md)

Block cache, discard, ext4 journal, NTFS and the write policy, change notification, mounts, tmpfs, FAT/exFAT owners, file times

- [File systems](architecture/file-systems.md#file-systems-1)
  - Advisory locks ([in File systems](architecture/file-systems.md#file-systems-1))
  - [The block cache](architecture/file-systems.md#the-block-cache)
    - Syncing one file ([in The block cache](architecture/file-systems.md#the-block-cache))
    - Size ([in The block cache](architecture/file-systems.md#the-block-cache))
    - Pages for mappings ([in The block cache](architecture/file-systems.md#the-block-cache))
    - Reports ([in The block cache](architecture/file-systems.md#the-block-cache))
  - [Discarding freed space](architecture/file-systems.md#discarding-freed-space)
    - Bigalloc ([in Discarding freed space](architecture/file-systems.md#discarding-freed-space))
    - Quotas ([in Discarding freed space](architecture/file-systems.md#discarding-freed-space))
    - Encryption ([in Discarding freed space](architecture/file-systems.md#discarding-freed-space))
    - Indexed directories ([in Discarding freed space](architecture/file-systems.md#discarding-freed-space))
    - Metadata checksums ([in Discarding freed space](architecture/file-systems.md#discarding-freed-space))
    - Inline data ([in Discarding freed space](architecture/file-systems.md#discarding-freed-space))
    - The orphan file ([in Discarding freed space](architecture/file-systems.md#discarding-freed-space))
    - Case-insensitive folders ([in Discarding freed space](architecture/file-systems.md#discarding-freed-space))
    - Allocation ([in Discarding freed space](architecture/file-systems.md#discarding-freed-space))
    - Attribute blocks ([in Discarding freed space](architecture/file-systems.md#discarding-freed-space))
    - Extent trees ([in Discarding freed space](architecture/file-systems.md#discarding-freed-space))
    - Damaged disks ([in Discarding freed space](architecture/file-systems.md#discarding-freed-space))
  - [The ext3/ext4 journal](architecture/file-systems.md#the-ext3ext4-journal)
  - [NTFS](architecture/file-systems.md#ntfs)
    - Writing ([in NTFS](architecture/file-systems.md#ntfs))
  - [HFS+ and HFSX](architecture/file-systems.md#hfs-and-hfsx)
    - Writing ([in HFS+ and HFSX](architecture/file-systems.md#hfs-and-hfsx))
  - [APFS](architecture/file-systems.md#apfs)
    - Writing is not supported ([in APFS](architecture/file-systems.md#apfs))
  - [Formats read-only by default](architecture/file-systems.md#formats-read-only-by-default)
  - [Watching for changes](architecture/file-systems.md#watching-for-changes)
  - [Mount points](architecture/file-systems.md#mount-points)
    - /etc/fstab ([in Mount points](architecture/file-systems.md#mount-points))
  - [Memory volumes (tmpfs)](architecture/file-systems.md#memory-volumes-tmpfs)
  - [Owners on FAT and exFAT](architecture/file-systems.md#owners-on-fat-and-exfat)
  - [File times](architecture/file-systems.md#file-times)
  - [Volumes going away](architecture/file-systems.md#volumes-going-away)
  - [The stress test (fsstress)](architecture/file-systems.md#the-stress-test-fsstress)

### [Disks and partitioning](architecture/disks-partitioning.md)

Whole disks from user mode (Sys.Disks, disk control requests, re-reading a table), libpartitions (GPT, MBR), the partition command

- [Disks from user mode](architecture/disks-partitioning.md#disks-from-user-mode)
  - Mounted volumes ([in Disks from user mode](architecture/disks-partitioning.md#disks-from-user-mode))
  - Control requests ([in Disks from user mode](architecture/disks-partitioning.md#disks-from-user-mode))
  - Sys.Disks ([in Disks from user mode](architecture/disks-partitioning.md#disks-from-user-mode))
- [Partition tables](architecture/disks-partitioning.md#partition-tables)
- [The partition command](architecture/disks-partitioning.md#the-partition-command)

### [Installer](architecture/installer.md)

libinstallation (plan, answers files, disk preparation, system copy, boot files and entry, fstab, settings, user, first-boot setup), setup, the installer app, installing from the installer image, rootpartition=, make install-test, make first-boot-test

- [Overview](architecture/installer.md#overview)
- [The plan](architecture/installer.md#the-plan)
- [Answers files](architecture/installer.md#answers-files)
- [Disks](architecture/installer.md#disks)
- [The installation](architecture/installer.md#the-installation)
  - [The copy](architecture/installer.md#the-copy)
  - [Boot files and how the new system finds itself](architecture/installer.md#boot-files-and-how-the-new-system-finds-itself)
  - [fstab](architecture/installer.md#fstab)
  - [Settings](architecture/installer.md#settings)
  - [The user](architecture/installer.md#the-user)
  - [Packages](architecture/installer.md#packages)
  - [From the installer image](architecture/installer.md#from-the-installer-image)
- [First boot](architecture/installer.md#first-boot)
  - [The boot entry](architecture/installer.md#the-boot-entry)
  - [Finishing](architecture/installer.md#finishing)
- [setup](architecture/installer.md#setup)
- [The installer app](architecture/installer.md#the-installer-app)
- [Tests](architecture/installer.md#tests)

### [Objects, processes and memory](architecture/processes.md)

Object namespace, user mode source layout, processes, ASLR, virtual memory, threads, TLS, system calls, memory pressure, exceptions

- [Objects](architecture/processes.md#objects)
  - [The object namespace](architecture/processes.md#the-object-namespace)
- [User mode](architecture/processes.md#user-mode)
  - [Source layout](architecture/processes.md#source-layout)
  - [Processes and address spaces](architecture/processes.md#processes-and-address-spaces)
  - [Virtual memory: reserving, committing, protecting, mapping files](architecture/processes.md#virtual-memory-reserving-committing-protecting-mapping-files)
    - User W^X ([in Virtual memory: reserving, committing, protecting, mapping files](architecture/processes.md#virtual-memory-reserving-committing-protecting-mapping-files))
    - Guard pages ([in Virtual memory: reserving, committing, protecting, mapping files](architecture/processes.md#virtual-memory-reserving-committing-protecting-mapping-files))
    - Commit charge ([in Virtual memory: reserving, committing, protecting, mapping files](architecture/processes.md#virtual-memory-reserving-committing-protecting-mapping-files))
    - File mappings ([in Virtual memory: reserving, committing, protecting, mapping files](architecture/processes.md#virtual-memory-reserving-committing-protecting-mapping-files))
    - mapped file ([in Virtual memory: reserving, committing, protecting, mapping files](architecture/processes.md#virtual-memory-reserving-committing-protecting-mapping-files))
    - Eviction ([in Virtual memory: reserving, committing, protecting, mapping files](architecture/processes.md#virtual-memory-reserving-committing-protecting-mapping-files))
    - System calls 214-217 ([in Virtual memory: reserving, committing, protecting, mapping files](architecture/processes.md#virtual-memory-reserving-committing-protecting-mapping-files))
  - [Threads](architecture/processes.md#threads)
  - [Thread-local storage and initialization](architecture/processes.md#thread-local-storage-and-initialization)
  - [System calls](architecture/processes.md#system-calls)
    - Scripts as programs ([in System calls](architecture/processes.md#system-calls))
  - [Controlling threads](architecture/processes.md#controlling-threads)
  - [Processor time and memory](architecture/processes.md#processor-time-and-memory)
  - [Memory pressure and running out](architecture/processes.md#memory-pressure-and-running-out)
    - Watermarks ([in Memory pressure and running out](architecture/processes.md#memory-pressure-and-running-out))
    - Shrinkers ([in Memory pressure and running out](architecture/processes.md#memory-pressure-and-running-out))
    - The reserve ([in Memory pressure and running out](architecture/processes.md#memory-pressure-and-running-out))
    - The thrash guard ([in Memory pressure and running out](architecture/processes.md#memory-pressure-and-running-out))
    - The commit limit ([in Memory pressure and running out](architecture/processes.md#memory-pressure-and-running-out))
    - Jobs ([in Memory pressure and running out](architecture/processes.md#memory-pressure-and-running-out))
    - Running out ([in Memory pressure and running out](architecture/processes.md#memory-pressure-and-running-out))
    - Reports ([in Memory pressure and running out](architecture/processes.md#memory-pressure-and-running-out))
  - [Processor exceptions](architecture/processes.md#processor-exceptions)
    - Continuing ([in Processor exceptions](architecture/processes.md#processor-exceptions))

### [Process control, users and IPC](architecture/process-control.md)

Debuggers, ending programs, notifications, file attributes, users and permissions, pipes, shared objects

- [Process control (debuggers)](architecture/process-control.md#process-control-debuggers)
  - Attaching and access ([in Process control (debuggers)](architecture/process-control.md#process-control-debuggers))
  - Events ([in Process control (debuggers)](architecture/process-control.md#process-control-debuggers))
  - Memory ([in Process control (debuggers)](architecture/process-control.md#process-control-debuggers))
  - Registers ([in Process control (debuggers)](architecture/process-control.md#process-control-debuggers))
  - AArch64 ([in Process control (debuggers)](architecture/process-control.md#process-control-debuggers))
  - Tests ([in Process control (debuggers)](architecture/process-control.md#process-control-debuggers))
- [Ending other programs](architecture/process-control.md#ending-other-programs)
- [Notifications and requests to end](architecture/process-control.md#notifications-and-requests-to-end)
  - Asking to end ([in Notifications and requests to end](architecture/process-control.md#notifications-and-requests-to-end))
  - Answering, and the grace period ([in Notifications and requests to end](architecture/process-control.md#notifications-and-requests-to-end))
  - In libsystem ([in Notifications and requests to end](architecture/process-control.md#notifications-and-requests-to-end))
  - Termination handlers ([in Notifications and requests to end](architecture/process-control.md#notifications-and-requests-to-end))
  - Coming from Unix or Windows ([in Notifications and requests to end](architecture/process-control.md#notifications-and-requests-to-end))
  - Who takes what ([in Notifications and requests to end](architecture/process-control.md#notifications-and-requests-to-end))
- [File attributes](architecture/process-control.md#file-attributes)
- [Users and permissions](architecture/process-control.md#users-and-permissions)
  - Account management ([in Users and permissions](architecture/process-control.md#users-and-permissions))
- [Named pipes](architecture/process-control.md#named-pipes)
- [Objects for programs that work together](architecture/process-control.md#objects-for-programs-that-work-together)

### [Services, settings and executables](architecture/services-settings.md)

Startup, services and sessions, time sync, time zones, settings, handles, paths, program folders, executables and shared libraries

- [Startup, services and sessions](architecture/services-settings.md#startup-services-and-sessions)
  - Boot modes ([in Startup, services and sessions](architecture/services-settings.md#startup-services-and-sessions))
  - Service definitions ([in Startup, services and sessions](architecture/services-settings.md#startup-services-and-sessions))
  - Starting ([in Startup, services and sessions](architecture/services-settings.md#startup-services-and-sessions))
  - Restarts ([in Startup, services and sessions](architecture/services-settings.md#startup-services-and-sessions))
  - The `service` command ([in Startup, services and sessions](architecture/services-settings.md#startup-services-and-sessions))
  - Shutting down ([in Startup, services and sessions](architecture/services-settings.md#startup-services-and-sessions))
  - Sessions ([in Startup, services and sessions](architecture/services-settings.md#startup-services-and-sessions))
  - Logging in ([in Startup, services and sessions](architecture/services-settings.md#startup-services-and-sessions))
  - The graphical session ([in Startup, services and sessions](architecture/services-settings.md#startup-services-and-sessions))
  - Locking ([in Startup, services and sessions](architecture/services-settings.md#startup-services-and-sessions))
  - The system settings service ([in Startup, services and sessions](architecture/services-settings.md#startup-services-and-sessions))
  - Tests ([in Startup, services and sessions](architecture/services-settings.md#startup-services-and-sessions))
- [Time synchronization](architecture/services-settings.md#time-synchronization)
- [Time zones](architecture/services-settings.md#time-zones)
  - The system's zone ([in Time zones](architecture/services-settings.md#time-zones))
  - Setting the clock ([in Time zones](architecture/services-settings.md#time-zones))
  - The hardware clock in local time ([in Time zones](architecture/services-settings.md#time-zones))
- [Settings](architecture/services-settings.md#settings)
  - settings ([in Settings](architecture/services-settings.md#settings))
  - Names ([in Settings](architecture/services-settings.md#settings))
  - Files ([in Settings](architecture/services-settings.md#settings))
  - Layering ([in Settings](architecture/services-settings.md#settings))
  - Reading what is current ([in Settings](architecture/services-settings.md#settings))
  - Writing safely ([in Settings](architecture/services-settings.md#settings))
  - Several writers ([in Settings](architecture/services-settings.md#settings))
  - Change notification ([in Settings](architecture/services-settings.md#settings))
  - Who keeps what ([in Settings](architecture/services-settings.md#settings))
  - The `settings` tool ([in Settings](architecture/services-settings.md#settings))
  - Tests ([in Settings](architecture/services-settings.md#settings))
- [Handles](architecture/services-settings.md#handles)
- [Paths](architecture/services-settings.md#paths)
- [Program folders](architecture/services-settings.md#program-folders)
- [Executables and shared libraries](architecture/services-settings.md#executables-and-shared-libraries)
  - Image sections ([in Executables and shared libraries](architecture/services-settings.md#executables-and-shared-libraries))

### [The userland, runtime library and images](architecture/userland.md)

Userland programs and libraries, the runtime library, libimage

- [The userland](architecture/userland.md#the-userland)
- [The runtime library](architecture/userland.md#the-runtime-library)
- [Images](architecture/userland.md#images)
  - The model ([in Images](architecture/userland.md#images))
  - Animation ([in Images](architecture/userland.md#images))
  - Codecs ([in Images](architecture/userland.md#images))
  - Formats ([in Images](architecture/userland.md#images))
  - Colour management ([in Images](architecture/userland.md#images))
  - Resampling ([in Images](architecture/userland.md#images))
  - Tests ([in Images](architecture/userland.md#images))

### [C library and toolchain](architecture/c-library.md)

mlibc, clang, C startup, sysdeps, C headers from Pascal, POSIX system calls, Mesa

- [C library and toolchain](architecture/c-library.md#c-library-and-toolchain-1)
  - [Building it](architecture/c-library.md#building-it)
  - [Clang](architecture/c-library.md#clang)
  - [How a C program starts](architecture/c-library.md#how-a-c-program-starts)
  - [C libraries in Pascal programs](architecture/c-library.md#c-libraries-in-pascal-programs)
  - [Ports](architecture/c-library.md#ports)
  - [The sysdeps](architecture/c-library.md#the-sysdeps)
  - [C headers from Pascal declarations](architecture/c-library.md#c-headers-from-pascal-declarations)
    - What is translated ([in C headers from Pascal declarations](architecture/c-library.md#c-headers-from-pascal-declarations))
    - Names ([in C headers from Pascal declarations](architecture/c-library.md#c-headers-from-pascal-declarations))
    - Headers that build on others ([in C headers from Pascal declarations](architecture/c-library.md#c-headers-from-pascal-declarations))
    - The build ([in C headers from Pascal declarations](architecture/c-library.md#c-headers-from-pascal-declarations))
    - The checks ([in C headers from Pascal declarations](architecture/c-library.md#c-headers-from-pascal-declarations))
  - [The POSIX block of system calls (180-199)](architecture/c-library.md#the-posix-block-of-system-calls-180-199)
    - fork ([in The POSIX block of system calls (180-199)](architecture/c-library.md#the-posix-block-of-system-calls-180-199))
    - Signals ([in The POSIX block of system calls (180-199)](architecture/c-library.md#the-posix-block-of-system-calls-180-199))
    - Signals and timers (calls 240-249) ([in The POSIX block of system calls (180-199)](architecture/c-library.md#the-posix-block-of-system-calls-180-199))
  - [Files and local sockets (250-259)](architecture/c-library.md#files-and-local-sockets-250-259)
    - Local sockets ([in Files and local sockets (250-259)](architecture/c-library.md#files-and-local-sockets-250-259))
  - [Event descriptors (260-269)](architecture/c-library.md#event-descriptors-260-269)
    - Readiness without looking at everything ([in Event descriptors (260-269)](architecture/c-library.md#event-descriptors-260-269))
    - Event polls ([in Event descriptors (260-269)](architecture/c-library.md#event-descriptors-260-269))
    - Timer descriptors ([in Event descriptors (260-269)](architecture/c-library.md#event-descriptors-260-269))
    - Signal descriptors ([in Event descriptors (260-269)](architecture/c-library.md#event-descriptors-260-269))
    - Watch groups ([in Event descriptors (260-269)](architecture/c-library.md#event-descriptors-260-269))
    - In the C library ([in Event descriptors (260-269)](architecture/c-library.md#event-descriptors-260-269))
  - [OpenGL, OpenGL ES, EGL and Vulkan (Mesa)](architecture/c-library.md#opengl-opengl-es-egl-and-vulkan-mesa)
    - Desktop OpenGL without GLX ([in OpenGL, OpenGL ES, EGL and Vulkan (Mesa)](architecture/c-library.md#opengl-opengl-es-egl-and-vulkan-mesa))
    - Windows for EGL ([in OpenGL, OpenGL ES, EGL and Vulkan (Mesa)](architecture/c-library.md#opengl-opengl-es-egl-and-vulkan-mesa))
    - Windows for Vulkan ([in OpenGL, OpenGL ES, EGL and Vulkan (Mesa)](architecture/c-library.md#opengl-opengl-es-egl-and-vulkan-mesa))
    - `<freepascalos/windowing.h>` ([in OpenGL, OpenGL ES, EGL and Vulkan (Mesa)](architecture/c-library.md#opengl-opengl-es-egl-and-vulkan-mesa))
  - [Tests](architecture/c-library.md#tests)

### [Terminals and job control](architecture/terminals.md)

Ctrl-C, job control, pseudo-terminals

- [Ctrl-C](architecture/terminals.md#ctrl-c)
- [Job control](architecture/terminals.md#job-control)
- [Pseudo-terminals](architecture/terminals.md#pseudo-terminals)
  - Reading keys ([in Pseudo-terminals](architecture/terminals.md#pseudo-terminals))
  - Controlling terminals ([in Pseudo-terminals](architecture/terminals.md#pseudo-terminals))
  - `/dev/ptmx` ([in Pseudo-terminals](architecture/terminals.md#pseudo-terminals))
  - Full-screen programs ([in Pseudo-terminals](architecture/terminals.md#pseudo-terminals))
  - Keyboard layouts and the key repeat ([in Pseudo-terminals](architecture/terminals.md#pseudo-terminals))

### [Keyboard layouts](architecture/keyboard-layouts.md)

- [Layout files](architecture/keyboard-layouts.md#layout-files)
  - Keys ([in Layout files](architecture/keyboard-layouts.md#layout-files))
  - Levels ([in Layout files](architecture/keyboard-layouts.md#layout-files))
  - Dead keys ([in Layout files](architecture/keyboard-layouts.md#layout-files))
  - Caps Lock ([in Layout files](architecture/keyboard-layouts.md#layout-files))
  - Non-Latin layouts ([in Layout files](architecture/keyboard-layouts.md#layout-files))
  - based-on ([in Layout files](architecture/keyboard-layouts.md#layout-files))
  - [The layouts there are, and where they come from](architecture/keyboard-layouts.md#the-layouts-there-are-and-where-they-come-from)
- [In the kernel](architecture/keyboard-layouts.md#in-the-kernel)
  - Switching ([in In the kernel](architecture/keyboard-layouts.md#in-the-kernel))
- [In userland](architecture/keyboard-layouts.md#in-userland)
  - Who applies them ([in In userland](architecture/keyboard-layouts.md#in-userland))
  - For the installer ([in In userland](architecture/keyboard-layouts.md#in-userland))
- [The keyboard command, the Control Panel and the taskbar](architecture/keyboard-layouts.md#the-keyboard-command-the-control-panel-and-the-taskbar)
- [Tests](architecture/keyboard-layouts.md#tests)

### [Display and the display server](architecture/display.md)

Display devices, DRM/KMS entry points (see Graphics.md), the display server

- [The display device](architecture/display.md#the-display-device)
- [Graphics devices (DRM and KMS)](architecture/display.md#graphics-devices-drm-and-kms)
- [The display server](architecture/display.md#the-display-server)
  - Scaled surfaces ([in The display server](architecture/display.md#the-display-server))
  - How the server keeps up ([in The display server](architecture/display.md#the-display-server))

### [The graphics framework](Graphics.md)

GPU framework: GEM, VM binding, command submission, KMS, the Intel and AMD drivers, Mesa

- [Where things are](Graphics.md#where-things-are)
- [The pieces](Graphics.md#the-pieces)
- [Devices and nodes](Graphics.md#devices-and-nodes)
- [Files: what an open node holds](Graphics.md#files-what-an-open-node-holds)
  - handle tables ([in Files: what an open node holds](Graphics.md#files-what-an-open-node-holds))
  - Master ([in Files: what an open node holds](Graphics.md#files-what-an-open-node-holds))
  - Events ([in Files: what an open node holds](Graphics.md#files-what-an-open-node-holds))
- [Buffer objects](Graphics.md#buffer-objects)
  - [Backing and placements: the memory manager](Graphics.md#backing-and-placements-the-memory-manager)
  - [Mapping into programs](Graphics.md#mapping-into-programs)
    - Device memory ([in Mapping into programs](Graphics.md#mapping-into-programs))
    - fake offset ([in Mapping into programs](Graphics.md#mapping-into-programs))
  - [GPU virtual memory](Graphics.md#gpu-virtual-memory)
    - mappings ([in GPU virtual memory](Graphics.md#gpu-virtual-memory))
- [Fences, timelines and sync objects](Graphics.md#fences-timelines-and-sync-objects)
  - sync file ([in Fences, timelines and sync objects](Graphics.md#fences-timelines-and-sync-objects))
- [The scheduler](Graphics.md#the-scheduler)
- [Sharing: buffers and fences between processes](Graphics.md#sharing-buffers-and-fences-between-processes)
- [KMS: modesetting](Graphics.md#kms-modesetting)
  - [Objects](Graphics.md#objects)
  - [Properties](Graphics.md#properties)
  - [Atomic state and commits](Graphics.md#atomic-state-and-commits)
  - [Vblank and page flips](Graphics.md#vblank-and-page-flips)
  - [Cursor, gamma, colour](Graphics.md#cursor-gamma-colour)
  - [Multiple monitors](Graphics.md#multiple-monitors)
- [Display emulation: /dev/displayN on KMS](Graphics.md#display-emulation-devdisplayn-on-kms)
- [The display server as a KMS client](Graphics.md#the-display-server-as-a-kms-client)
- [The user-mode interface](Graphics.md#the-user-mode-interface)
  - [Ioctls as device control requests](Graphics.md#ioctls-as-device-control-requests)
  - [This system's ioctls](Graphics.md#this-systems-ioctls)
  - [Mapping and memory](Graphics.md#mapping-and-memory)
  - [The ABI in C](Graphics.md#the-abi-in-c)
- [Firmware](Graphics.md#firmware)
- [Power](Graphics.md#power)
- [Resets and hang recovery](Graphics.md#resets-and-hang-recovery)
- [How drivers plug in](Graphics.md#how-drivers-plug-in)
  - [Order of work for the Intel and AMD drivers](Graphics.md#order-of-work-for-the-intel-and-amd-drivers)
- [The AMD and Intel drivers](Graphics.md#the-amd-and-intel-drivers)
- [virtio-gpu, the first driver](Graphics.md#virtio-gpu-the-first-driver)
  - virgl (3D) ([in virtio-gpu, the first driver](Graphics.md#virtio-gpu-the-first-driver))
- [User mode](Graphics.md#user-mode)
- [Tests](Graphics.md#tests)
- [What is done](Graphics.md#what-is-done)

### [The AMD driver](architecture/amd-graphics.md)

amdgpu: structure, IP discovery, the video BIOS, memory, PSP firmware, display, bring-up stages, trying it on the cards

- [The AMD driver (amdgpu)](architecture/amd-graphics.md#the-amd-driver-amdgpu)
  - [Structure: a common core and IP blocks per version](architecture/amd-graphics.md#structure-a-common-core-and-ip-blocks-per-version)
  - [Chip facts come from IP discovery](architecture/amd-graphics.md#chip-facts-come-from-ip-discovery)
  - [The video BIOS](architecture/amd-graphics.md#the-video-bios)
  - [Memory: VRAM, the GART, GPU addresses](architecture/amd-graphics.md#memory-vram-the-gart-gpu-addresses)
  - [Interrupts](architecture/amd-graphics.md#interrupts)
  - [Firmware: the PSP loads it](architecture/amd-graphics.md#firmware-the-psp-loads-it)
  - [Display: DC through DMCUB](architecture/amd-graphics.md#display-dc-through-dmcub)
    - A GPU that drives no display ([in Display: DC through DMCUB](architecture/amd-graphics.md#display-dc-through-dmcub))
    - Taking over the GOP's framebuffer ([in Display: DC through DMCUB](architecture/amd-graphics.md#display-dc-through-dmcub))
  - [Graphics and copy engines, and the uAPI](architecture/amd-graphics.md#graphics-and-copy-engines-and-the-uapi)
  - [Order of bring-up and options](architecture/amd-graphics.md#order-of-bring-up-and-options)
  - [Tests](architecture/amd-graphics.md#tests)
  - [Trying the AMD driver on the real cards](architecture/amd-graphics.md#trying-the-amd-driver-on-the-real-cards)
  - [State of the work](architecture/amd-graphics.md#state-of-the-work)

### [AMD graphics on laptops](architecture/amd-laptop-graphics.md)

The AMD driver on hybrid laptops: stage 0, the PCI path and ACPI power, Phoenix's display

- [Two GPUs: what can stop the machine](architecture/amd-laptop-graphics.md#two-gpus-what-can-stop-the-machine)
- [Stage 0 and what stage 1 checks first](architecture/amd-laptop-graphics.md#stage-0-and-what-stage-1-checks-first)
- [Phoenix (RDNA3 integrated)](architecture/amd-laptop-graphics.md#phoenix-rdna3-integrated)
  - VRAM is the carve-out ([in Phoenix (RDNA3 integrated)](architecture/amd-laptop-graphics.md#phoenix-rdna3-integrated))
  - The sinks ([in Phoenix (RDNA3 integrated)](architecture/amd-laptop-graphics.md#phoenix-rdna3-integrated))
  - DMCUB ([in Phoenix (RDNA3 integrated)](architecture/amd-laptop-graphics.md#phoenix-rdna3-integrated))
  - KMS ([in Phoenix (RDNA3 integrated)](architecture/amd-laptop-graphics.md#phoenix-rdna3-integrated))
- [Tests](architecture/amd-laptop-graphics.md#tests)

### [The Intel driver](architecture/intel-graphics.md)

Iris Xe (Gen12): display, DMC, engines, execlists, the i915 render node

- [The Intel driver (Iris Xe, Gen12)](architecture/intel-graphics.md#the-intel-driver-iris-xe-gen12)
  - [Where it comes from](architecture/intel-graphics.md#where-it-comes-from)
  - [Bring-up order](architecture/intel-graphics.md#bring-up-order)
  - [Display](architecture/intel-graphics.md#display)
  - [GT: memory, engines, submission](architecture/intel-graphics.md#gt-memory-engines-submission)
  - [The i915 interface served](architecture/intel-graphics.md#the-i915-interface-served)
  - [Tests](architecture/intel-graphics.md#tests)
  - [Status of the Intel driver](architecture/intel-graphics.md#status-of-the-intel-driver)
    - Mesa on the Intel driver ([in Status of the Intel driver](architecture/intel-graphics.md#status-of-the-intel-driver))
    - Presenting GPU frames ([in Status of the Intel driver](architecture/intel-graphics.md#status-of-the-intel-driver))

### [Windows and controls for programs](architecture/controls.md)

libwindowing and libcontrols: windows, controls, themes, dialogs

- [Windows and controls for programs](architecture/controls.md#windows-and-controls-for-programs-1)
  - libwindowing ([in Windows and controls for programs](architecture/controls.md#windows-and-controls-for-programs-1))
  - libcontrols ([in Windows and controls for programs](architecture/controls.md#windows-and-controls-for-programs-1))
  - Navigation controls ([in Windows and controls for programs](architecture/controls.md#windows-and-controls-for-programs-1))
  - Layout without positions ([in Windows and controls for programs](architecture/controls.md#windows-and-controls-for-programs-1))
  - Picking values ([in Windows and controls for programs](architecture/controls.md#windows-and-controls-for-programs-1))
  - Charts ([in Windows and controls for programs](architecture/controls.md#windows-and-controls-for-programs-1))
  - Context menus and dragging ([in Windows and controls for programs](architecture/controls.md#windows-and-controls-for-programs-1))
  - Hints ([in Windows and controls for programs](architecture/controls.md#windows-and-controls-for-programs-1))
  - Timers ([in Windows and controls for programs](architecture/controls.md#windows-and-controls-for-programs-1))
  - Pictures ([in Windows and controls for programs](architecture/controls.md#windows-and-controls-for-programs-1))
  - Page setup and printing ([in Windows and controls for programs](architecture/controls.md#windows-and-controls-for-programs-1))

### [Desktop applications](architecture/applications.md)

Paint, file manager, terminal, task manager, log viewer, small apps, media player, control panel

- [Paint](architecture/applications.md#paint)
- [The file manager](architecture/applications.md#the-file-manager)
- [The terminal window](architecture/applications.md#the-terminal-window)
- [The task manager](architecture/applications.md#the-task-manager)
- [The Log Viewer](architecture/applications.md#the-log-viewer)
- [The image viewer, the calculator and the volume control](architecture/applications.md#the-image-viewer-the-calculator-and-the-volume-control)
- [The PDF Viewer](architecture/applications.md#the-pdf-viewer)
  - The page view ([in The PDF Viewer](architecture/applications.md#the-pdf-viewer))
  - Rendering in the background ([in The PDF Viewer](architecture/applications.md#the-pdf-viewer))
  - Text ([in The PDF Viewer](architecture/applications.md#the-pdf-viewer))
  - Properties and settings ([in The PDF Viewer](architecture/applications.md#the-pdf-viewer))
  - The browser's hand-off ([in The PDF Viewer](architecture/applications.md#the-pdf-viewer))
- [The Media Player](architecture/applications.md#the-media-player)
- [The Control Panel](architecture/applications.md#the-control-panel)
  - Root's changes from a user's Control Panel ([in The Control Panel](architecture/applications.md#the-control-panel))
  - The Network page ([in The Control Panel](architecture/applications.md#the-control-panel))
  - The Power and Processors pages ([in The Control Panel](architecture/applications.md#the-control-panel))
  - libsystempanels ([in The Control Panel](architecture/applications.md#the-control-panel))

### [Sound](architecture/sound.md)

Audio drivers, HDMI audio, voice engine, effects, sound programs

- [Sound](architecture/sound.md#sound-1)
  - Rate conversion ([in Sound](architecture/sound.md#sound-1))
  - The volume curve ([in Sound](architecture/sound.md#sound-1))
  - [ACP 6.3 digital microphones](architecture/sound.md#acp-63-digital-microphones)
  - [HDMI audio (Raspberry Pi 5)](architecture/sound.md#hdmi-audio-raspberry-pi-5)
    - The link stays the firmware's ([in HDMI audio (Raspberry Pi 5)](architecture/sound.md#hdmi-audio-raspberry-pi-5))
    - IEC 60958 subframes ([in HDMI audio (Raspberry Pi 5)](architecture/sound.md#hdmi-audio-raspberry-pi-5))
    - The ring ([in HDMI audio (Raspberry Pi 5)](architecture/sound.md#hdmi-audio-raspberry-pi-5))
    - The BCM2712 DMA ([in HDMI audio (Raspberry Pi 5)](architecture/sound.md#hdmi-audio-raspberry-pi-5))
    - Volumes, mute and the default output ([in HDMI audio (Raspberry Pi 5)](architecture/sound.md#hdmi-audio-raspberry-pi-5))
    - `/dev/audio`, the default output ([in HDMI audio (Raspberry Pi 5)](architecture/sound.md#hdmi-audio-raspberry-pi-5))
  - [The voice engine](architecture/sound.md#the-voice-engine)
  - [Effects and 3D audio](architecture/sound.md#effects-and-3d-audio)
  - [Programs and tests](architecture/sound.md#programs-and-tests)

### [Media and video decoders](architecture/media.md)

libmedia (containers, audio decoders, players), libvideo (VP8/VP9), libav1

- [Media (libmedia)](architecture/media.md#media-libmedia)
  - [Frames, packets and the decoder contract](architecture/media.md#frames-packets-and-the-decoder-contract)
  - [Containers](architecture/media.md#containers)
  - [Audio decoders](architecture/media.md#audio-decoders)
  - [Resampling, mixing and output](architecture/media.md#resampling-mixing-and-output)
  - [Players: the pipeline libmedia shares](architecture/media.md#players-the-pipeline-libmedia-shares)
  - [mediaplay](architecture/media.md#mediaplay)
  - [Tests](architecture/media.md#tests)
- [Web media (libwebmedia)](architecture/media.md#web-media-libwebmedia)
  - What plays ([in Web media (libwebmedia)](architecture/media.md#web-media-libwebmedia))
  - A player ([in Web media (libwebmedia)](architecture/media.md#web-media-libwebmedia))
  - Sources and the network ([in Web media (libwebmedia)](architecture/media.md#web-media-libwebmedia))
  - Sound ([in Web media (libwebmedia)](architecture/media.md#web-media-libwebmedia))
  - Pictures ([in Web media (libwebmedia)](architecture/media.md#web-media-libwebmedia))
  - Native controls ([in Web media (libwebmedia)](architecture/media.md#web-media-libwebmedia))
  - Media Source Extensions ([in Web media (libwebmedia)](architecture/media.md#web-media-libwebmedia))
  - Memory ([in Web media (libwebmedia)](architecture/media.md#web-media-libwebmedia))
  - Tests ([in Web media (libwebmedia)](architecture/media.md#web-media-libwebmedia))
- [Video decoders (libvideo: VP8 and VP9)](architecture/media.md#video-decoders-libvideo-vp8-and-vp9)
  - [VP8](architecture/media.md#vp8)
  - [VP9](architecture/media.md#vp9)
  - [Threads (Video.WorkerPool)](architecture/media.md#threads-videoworkerpool)
  - [Tests](architecture/media.md#tests-1)
- [Video: the AV1 decoder (libav1)](architecture/media.md#video-the-av1-decoder-libav1)
  - libav1 ([in Video: the AV1 decoder (libav1)](architecture/media.md#video-the-av1-decoder-libav1))
  - Following the specification ([in Video: the AV1 decoder (libav1)](architecture/media.md#video-the-av1-decoder-libav1))
  - State ([in Video: the AV1 decoder (libav1)](architecture/media.md#video-the-av1-decoder-libav1))
  - Post filters ([in Video: the AV1 decoder (libav1)](architecture/media.md#video-the-av1-decoder-libav1))
  - Threads ([in Video: the AV1 decoder (libav1)](architecture/media.md#video-the-av1-decoder-libav1))
  - Tests ([in Video: the AV1 decoder (libav1)](architecture/media.md#video-the-av1-decoder-libav1))
  - Not done ([in Video: the AV1 decoder (libav1)](architecture/media.md#video-the-av1-decoder-libav1))

### [Networking](architecture/networking.md)

The TCP/IP stack, the network service, interface state files, the resolver

- [Networking](architecture/networking.md#networking-1)
  - The adapter interface ([in Networking](architecture/networking.md#networking-1))
  - Threads and levels ([in Networking](architecture/networking.md#networking-1))
  - Locking ([in Networking](architecture/networking.md#networking-1))
  - Buffers ([in Networking](architecture/networking.md#networking-1))
  - Ethernet and ARP ([in Networking](architecture/networking.md#networking-1))
  - Martian addresses ([in Networking](architecture/networking.md#networking-1))
  - IPv4 ([in Networking](architecture/networking.md#networking-1))
  - ICMP ([in Networking](architecture/networking.md#networking-1))
  - UDP ([in Networking](architecture/networking.md#networking-1))
  - Multicast sockets ([in Networking](architecture/networking.md#networking-1))
  - Both IP versions ([in Networking](architecture/networking.md#networking-1))
  - IPv6 ([in Networking](architecture/networking.md#networking-1))
  - Path MTU and the destination cache ([in Networking](architecture/networking.md#networking-1))
  - Addresses and Neighbor Discovery ([in Networking](architecture/networking.md#networking-1))
  - Interface identifiers and temporary addresses ([in Networking](architecture/networking.md#networking-1))
  - ICMPv6 ([in Networking](architecture/networking.md#networking-1))
  - TCP ([in Networking](architecture/networking.md#networking-1))
  - Sockets ([in Networking](architecture/networking.md#networking-1))
  - Statistics ([in Networking](architecture/networking.md#networking-1))
  - Configuration ([in Networking](architecture/networking.md#networking-1))
  - Forwarding and connection sharing ([in Networking](architecture/networking.md#networking-1))
  - IPv6 sharing ([in Networking](architecture/networking.md#networking-1))
  - Startup ([in Networking](architecture/networking.md#networking-1))
  - Watching for changes ([in Networking](architecture/networking.md#networking-1))
  - Ports and interfaces ([in Networking](architecture/networking.md#networking-1))
  - The node name ([in Networking](architecture/networking.md#networking-1))
  - The desktop's side ([in Networking](architecture/networking.md#networking-1))
  - virtio-net ([in Networking](architecture/networking.md#networking-1))
- [The network service](architecture/networking.md#the-network-service)
  - Settings ([in The network service](architecture/networking.md#the-network-service))
  - Connection sharing ([in The network service](architecture/networking.md#the-network-service))
  - The DHCP client ([in The network service](architecture/networking.md#the-network-service))
  - The DHCPv6 client ([in The network service](architecture/networking.md#the-network-service))
  - The address probe ([in The network service](architecture/networking.md#the-network-service))
- [Interface state files (the contract with the desktop)](architecture/networking.md#interface-state-files-the-contract-with-the-desktop)
- [The resolver](architecture/networking.md#the-resolver)
  - netstat ([in The resolver](architecture/networking.md#the-resolver))
  - ss ([in The resolver](architecture/networking.md#the-resolver))
  - nc ([in The resolver](architecture/networking.md#the-resolver))
  - Tools ([in The resolver](architecture/networking.md#the-resolver))
  - Tests ([in The resolver](architecture/networking.md#the-resolver))

### [Network drivers](architecture/network-drivers.md)

e1000/e1000e, RTL8139, RTL8168/8125, GENET, Cadence GEM

- [Network drivers](architecture/network-drivers.md#network-drivers-1)
  - Probing ([in Network drivers](architecture/network-drivers.md#network-drivers-1))
  - DMA memory ([in Network drivers](architecture/network-drivers.md#network-drivers-1))
  - Rings ([in Network drivers](architecture/network-drivers.md#network-drivers-1))
  - Interrupts ([in Network drivers](architecture/network-drivers.md#network-drivers-1))
  - Suspend to RAM ([in Network drivers](architecture/network-drivers.md#network-drivers-1))
  - [Intel e1000 and e1000e](architecture/network-drivers.md#intel-e1000-and-e1000e)
  - [Realtek RTL8139](architecture/network-drivers.md#realtek-rtl8139)
  - [Realtek RTL8168/8111 and RTL8125/8126](architecture/network-drivers.md#realtek-rtl81688111-and-rtl81258126)
    - Firmware patches ([in Realtek RTL8168/8111 and RTL8125/8126](architecture/network-drivers.md#realtek-rtl81688111-and-rtl81258126))
  - [Broadcom GENET v5 (untested)](architecture/network-drivers.md#broadcom-genet-v5-untested)
  - [Cadence GEM, the Raspberry Pi 5's Ethernet (untested)](architecture/network-drivers.md#cadence-gem-the-raspberry-pi-5s-ethernet-untested)

### [Wireless](architecture/wireless.md)

802.11 layer, Intel/Realtek/MediaTek Wi-Fi, the wireless service, wifisim, tests, limits

- [Wireless](architecture/wireless.md#wireless-1)
  - [The 802.11 layer](architecture/wireless.md#the-80211-layer)
    - Adapters ([in The 802.11 layer](architecture/wireless.md#the-80211-layer))
    - Optional routines and the firmware's country ([in The 802.11 layer](architecture/wireless.md#the-80211-layer))
    - Protection the hardware leaves to software ([in The 802.11 layer](architecture/wireless.md#the-80211-layer))
    - Access point mode (hotspot) ([in The 802.11 layer](architecture/wireless.md#the-80211-layer))
    - Mesh (802.11s) ([in The 802.11 layer](architecture/wireless.md#the-80211-layer))
    - Wi-Fi Direct (P2P): not done ([in The 802.11 layer](architecture/wireless.md#the-80211-layer))
    - Several adapters ([in The 802.11 layer](architecture/wireless.md#the-80211-layer))
    - Locking and threads ([in The 802.11 layer](architecture/wireless.md#the-80211-layer))
    - The BSS table ([in The 802.11 layer](architecture/wireless.md#the-80211-layer))
    - Joining ([in The 802.11 layer](architecture/wireless.md#the-80211-layer))
    - Roaming ([in The 802.11 layer](architecture/wireless.md#the-80211-layer))
    - Scans ([in The 802.11 layer](architecture/wireless.md#the-80211-layer))
    - Regulatory ([in The 802.11 layer](architecture/wireless.md#the-80211-layer))
    - System calls ([in The 802.11 layer](architecture/wireless.md#the-80211-layer))
  - [Intel Wi-Fi (AX210, AX211)](architecture/wireless.md#intel-wi-fi-ax210-ax211)
    - Access point and P2P ([in Intel Wi-Fi (AX210, AX211)](architecture/wireless.md#intel-wi-fi-ax210-ax211))
  - [Wi-Fi on real hardware](architecture/wireless.md#wi-fi-on-real-hardware)
  - [Realtek Wi-Fi (rtw89: RTL8852AE, RTL8852BE, RTL8852CE)](architecture/wireless.md#realtek-wi-fi-rtw89-rtl8852ae-rtl8852be-rtl8852ce)
    - Channels ([in Realtek Wi-Fi (rtw89: RTL8852AE, RTL8852BE, RTL8852CE)](architecture/wireless.md#realtek-wi-fi-rtw89-rtl8852ae-rtl8852be-rtl8852ce))
    - Transmit power ([in Realtek Wi-Fi (rtw89: RTL8852AE, RTL8852BE, RTL8852CE)](architecture/wireless.md#realtek-wi-fi-rtw89-rtl8852ae-rtl8852be-rtl8852ce))
    - Receiving the signal ([in Realtek Wi-Fi (rtw89: RTL8852AE, RTL8852BE, RTL8852CE)](architecture/wireless.md#realtek-wi-fi-rtw89-rtl8852ae-rtl8852be-rtl8852ce))
    - The station ([in Realtek Wi-Fi (rtw89: RTL8852AE, RTL8852BE, RTL8852CE)](architecture/wireless.md#realtek-wi-fi-rtw89-rtl8852ae-rtl8852be-rtl8852ce))
    - Scans ([in Realtek Wi-Fi (rtw89: RTL8852AE, RTL8852BE, RTL8852CE)](architecture/wireless.md#realtek-wi-fi-rtw89-rtl8852ae-rtl8852be-rtl8852ce))
    - Frames ([in Realtek Wi-Fi (rtw89: RTL8852AE, RTL8852BE, RTL8852CE)](architecture/wireless.md#realtek-wi-fi-rtw89-rtl8852ae-rtl8852be-rtl8852ce))
    - Not done yet ([in Realtek Wi-Fi (rtw89: RTL8852AE, RTL8852BE, RTL8852CE)](architecture/wireless.md#realtek-wi-fi-rtw89-rtl8852ae-rtl8852be-rtl8852ce))
  - [MediaTek Wi-Fi (mt76 connac2: MT7921, MT7922, MT7925)](architecture/wireless.md#mediatek-wi-fi-mt76-connac2-mt7921-mt7922-mt7925)
  - [Realtek and MediaTek on real hardware](architecture/wireless.md#realtek-and-mediatek-on-real-hardware)
  - [The wireless service and libwireless](architecture/wireless.md#the-wireless-service-and-libwireless)
  - [The simulated radio and wifisim](architecture/wireless.md#the-simulated-radio-and-wifisim)
  - [Statistics](architecture/wireless.md#statistics)
  - [Capturing the data path](architecture/wireless.md#capturing-the-data-path)
  - [The programs](architecture/wireless.md#the-programs)
  - [Tests](architecture/wireless.md#tests)
  - [Limits](architecture/wireless.md#limits)

### [TLS, QUIC and HTTP](architecture/tls-quic-http.md)

libtls and wget, libquic and HTTP/3, libhttp

- [TLS and wget](architecture/tls-quic-http.md#tls-and-wget)
  - libtls ([in TLS and wget](architecture/tls-quic-http.md#tls-and-wget))
  - Cryptography ([in TLS and wget](architecture/tls-quic-http.md#tls-and-wget))
  - The handshake ([in TLS and wget](architecture/tls-quic-http.md#tls-and-wget))
  - Resumption ([in TLS and wget](architecture/tls-quic-http.md#tls-and-wget))
  - TLS 1.2 ([in TLS and wget](architecture/tls-quic-http.md#tls-and-wget))
  - Records ([in TLS and wget](architecture/tls-quic-http.md#tls-and-wget))
  - Certificates ([in TLS and wget](architecture/tls-quic-http.md#tls-and-wget))
  - The chain check ([in TLS and wget](architecture/tls-quic-http.md#tls-and-wget))
  - Revocation ([in TLS and wget](architecture/tls-quic-http.md#tls-and-wget))
  - Roots ([in TLS and wget](architecture/tls-quic-http.md#tls-and-wget))
  - The interface ([in TLS and wget](architecture/tls-quic-http.md#tls-and-wget))
  - QUIC mode ([in TLS and wget](architecture/tls-quic-http.md#tls-and-wget))
  - wget ([in TLS and wget](architecture/tls-quic-http.md#tls-and-wget))
  - Tests ([in TLS and wget](architecture/tls-quic-http.md#tls-and-wget))
- [libquic: QUIC and HTTP/3](architecture/tls-quic-http.md#libquic-quic-and-http3)
  - libquic ([in libquic: QUIC and HTTP/3](architecture/tls-quic-http.md#libquic-quic-and-http3))
  - On libhttp, not the other way ([in libquic: QUIC and HTTP/3](architecture/tls-quic-http.md#libquic-quic-and-http3))
  - Driving it ([in libquic: QUIC and HTTP/3](architecture/tls-quic-http.md#libquic-quic-and-http3))
  - Packets ([in libquic: QUIC and HTTP/3](architecture/tls-quic-http.md#libquic-quic-and-http3))
  - The handshake ([in libquic: QUIC and HTTP/3](architecture/tls-quic-http.md#libquic-quic-and-http3))
  - Streams and flow control ([in libquic: QUIC and HTTP/3](architecture/tls-quic-http.md#libquic-quic-and-http3))
  - Recovery and congestion ([in libquic: QUIC and HTTP/3](architecture/tls-quic-http.md#libquic-quic-and-http3))
  - The rest of the transport ([in libquic: QUIC and HTTP/3](architecture/tls-quic-http.md#libquic-quic-and-http3))
  - QPACK ([in libquic: QUIC and HTTP/3](architecture/tls-quic-http.md#libquic-quic-and-http3))
  - HTTP/3 ([in libquic: QUIC and HTTP/3](architecture/tls-quic-http.md#libquic-quic-and-http3))
  - HTTP/3 in libhttp ([in libquic: QUIC and HTTP/3](architecture/tls-quic-http.md#libquic-quic-and-http3))
  - h3get ([in libquic: QUIC and HTTP/3](architecture/tls-quic-http.md#libquic-quic-and-http3))
  - Tests ([in libquic: QUIC and HTTP/3](architecture/tls-quic-http.md#libquic-quic-and-http3))
- [libhttp](architecture/tls-quic-http.md#libhttp)
  - libhttp ([in libhttp](architecture/tls-quic-http.md#libhttp))
  - URLs ([in libhttp](architecture/tls-quic-http.md#libhttp))
  - Messages ([in libhttp](architecture/tls-quic-http.md#libhttp))
  - Connections ([in libhttp](architecture/tls-quic-http.md#libhttp))
  - Connecting ([in libhttp](architecture/tls-quic-http.md#libhttp))
  - The client ([in libhttp](architecture/tls-quic-http.md#libhttp))
  - Proxies ([in libhttp](architecture/tls-quic-http.md#libhttp))
  - WebSockets ([in libhttp](architecture/tls-quic-http.md#libhttp))
  - Tests ([in libhttp](architecture/tls-quic-http.md#libhttp))

### [The SSH server](architecture/ssh.md)

sshd

- [The SSH server](architecture/ssh.md#the-ssh-server-1)
  - libssh ([in The SSH server](architecture/ssh.md#the-ssh-server-1))
  - libssh ([in The SSH server](architecture/ssh.md#the-ssh-server-1))
  - sshd ([in The SSH server](architecture/ssh.md#the-ssh-server-1))
  - sftp-server ([in The SSH server](architecture/ssh.md#the-ssh-server-1))
  - More of the server ([in The SSH server](architecture/ssh.md#the-ssh-server-1))
  - The client ([in The SSH server](architecture/ssh.md#the-ssh-server-1))
  - libcryptography ([in The SSH server](architecture/ssh.md#the-ssh-server-1))
  - Tests ([in The SSH server](architecture/ssh.md#the-ssh-server-1))

### [Compression and archives](architecture/compression-archives.md)

libcompression, libarchive

- [Compression](architecture/compression-archives.md#compression)
  - libcompression ([in Compression](architecture/compression-archives.md#compression))
  - Decompressing ([in Compression](architecture/compression-archives.md#compression))
  - Compressing ([in Compression](architecture/compression-archives.md#compression))
  - Dictionaries and flushes ([in Compression](architecture/compression-archives.md#compression))
  - The convenience layer ([in Compression](architecture/compression-archives.md#compression))
  - Brotli and Zstandard ([in Compression](architecture/compression-archives.md#compression))
- [Archives (libarchive)](architecture/compression-archives.md#archives-libarchive)
  - libarchive ([in Archives (libarchive)](architecture/compression-archives.md#archives-libarchive))
  - Entries ([in Archives (libarchive)](architecture/compression-archives.md#archives-libarchive))
  - Reading ([in Archives (libarchive)](architecture/compression-archives.md#archives-libarchive))
  - Writing ([in Archives (libarchive)](architecture/compression-archives.md#archives-libarchive))
  - Extracting ([in Archives (libarchive)](architecture/compression-archives.md#archives-libarchive))
  - Tests ([in Archives (libarchive)](architecture/compression-archives.md#archives-libarchive))

### [Ports and packages](architecture/ports-packages.md)

The ports system and pkg

- [Ports and packages](architecture/ports-packages.md#ports-and-packages-1)
  - packages ([in Ports and packages](architecture/ports-packages.md#ports-and-packages-1))
  - The prefix ([in Ports and packages](architecture/ports-packages.md#ports-and-packages-1))
  - The tool ([in Ports and packages](architecture/ports-packages.md#ports-and-packages-1))
  - C ports ([in Ports and packages](architecture/ports-packages.md#ports-and-packages-1))
  - Pascal ports ([in Ports and packages](architecture/ports-packages.md#ports-and-packages-1))
  - git, curl and OpenSSL ([in Ports and packages](architecture/ports-packages.md#ports-and-packages-1))
  - One list of trusted roots ([in Ports and packages](architecture/ports-packages.md#ports-and-packages-1))
  - nano and ncurses ([in Ports and packages](architecture/ports-packages.md#ports-and-packages-1))
  - Vim ([in Ports and packages](architecture/ports-packages.md#ports-and-packages-1))
  - Packages ([in Ports and packages](architecture/ports-packages.md#ports-and-packages-1))
  - On the system disk ([in Ports and packages](architecture/ports-packages.md#ports-and-packages-1))
  - Non-commercial licences ([in Ports and packages](architecture/ports-packages.md#ports-and-packages-1))
  - [pkg](architecture/ports-packages.md#pkg)
    - The database ([in pkg](architecture/ports-packages.md#pkg))
    - Installing ([in pkg](architecture/ports-packages.md#pkg))
    - Removing ([in pkg](architecture/ports-packages.md#pkg))
    - Repositories ([in pkg](architecture/ports-packages.md#pkg))
    - Tests ([in pkg](architecture/ports-packages.md#pkg))

### [Lazarus: the FreePascalOS widget set](Lazarus.md)

The LCL widget set over libcontrols, the Lazarus IDE port and its debugger

- [Principles](Lazarus.md#principles)
  - One native object per handle ([in Principles](Lazarus.md#principles))
  - The LCL lays out; the native library places ([in Principles](Lazarus.md#principles))
  - Units ([in Principles](Lazarus.md#principles))
  - Messages ([in Principles](Lazarus.md#principles))
  - Looks ([in Principles](Lazarus.md#principles))
- [The application: `TWidgetSet` and the message loop](Lazarus.md#the-application-twidgetset-and-the-message-loop)
  - [Timers](Lazarus.md#timers)
  - [Handles to watch](Lazarus.md#handles-to-watch)
- [LCLIntf and the WinAPI-style calls](Lazarus.md#lclintf-and-the-winapi-style-calls)
  - [Device contexts, canvases and painting](Lazarus.md#device-contexts-canvases-and-painting)
  - [Text and fonts](Lazarus.md#text-and-fonts)
  - [Windows, positions and states](Lazarus.md#windows-positions-and-states)
  - [Scrolling](Lazarus.md#scrolling)
  - [The caret](Lazarus.md#the-caret)
  - [Input: keys, pointer, wheel](Lazarus.md#input-keys-pointer-wheel)
  - [Messages, clipboard, monitors, system metrics](Lazarus.md#messages-clipboard-monitors-system-metrics)
- [The control classes](Lazarus.md#the-control-classes)
  - [TControl and TWinControl (`wscontrols.pp`)](Lazarus.md#tcontrol-and-twincontrol-wscontrolspp)
    - `TCustomControl` ([in TControl and TWinControl (`wscontrols.pp`)](Lazarus.md#tcontrol-and-twincontrol-wscontrolspp))
    - `TCanvasControl` ([in TControl and TWinControl (`wscontrols.pp`)](Lazarus.md#tcontrol-and-twincontrol-wscontrolspp))
    - `TGraphicControl`s ([in TControl and TWinControl (`wscontrols.pp`)](Lazarus.md#tcontrol-and-twincontrol-wscontrolspp))
  - [Forms (`wsforms.pp`)](Lazarus.md#forms-wsformspp)
  - [Standard controls (`wsstdctrls.pp`)](Lazarus.md#standard-controls-wsstdctrlspp)
  - [Common controls (`wscomctrls.pp`)](Lazarus.md#common-controls-wscomctrlspp)
  - [Extra controls (`wsextctrls.pp`)](Lazarus.md#extra-controls-wsextctrlspp)
  - [Menus (`wsmenus.pp`)](Lazarus.md#menus-wsmenuspp)
  - [Dialogs (`wsdialogs.pp`)](Lazarus.md#dialogs-wsdialogspp)
  - [Spin edits and buttons (`wsspin.pp`, `wsbuttons.pp`)](Lazarus.md#spin-edits-and-buttons-wsspinpp-wsbuttonspp)
  - [The clipboard, drag and drop, hints, the screen](Lazarus.md#the-clipboard-drag-and-drop-hints-the-screen)
- [What this stage added](Lazarus.md#what-this-stage-added)
  - libwindowing ([in What this stage added](Lazarus.md#what-this-stage-added))
  - The display server ([in What this stage added](Lazarus.md#what-this-stage-added))
  - libfont ([in What this stage added](Lazarus.md#what-this-stage-added))
  - libcontrols ([in What this stage added](Lazarus.md#what-this-stage-added))
- [Left for the widgetset to emulate, and why](Lazarus.md#left-for-the-widgetset-to-emulate-and-why)
- [Added for the gaps of the first round](Lazarus.md#added-for-the-gaps-of-the-first-round)
  - [Limits of these, for the widgetset to know](Lazarus.md#limits-of-these-for-the-widgetset-to-know)
- [Later work](Lazarus.md#later-work)
- [Tests](Lazarus.md#tests)
- [The widget set as built](Lazarus.md#the-widget-set-as-built)
  - [Every LCL class needs a widget set class](Lazarus.md#every-lcl-class-needs-a-widget-set-class)
  - [The application and the loop](Lazarus.md#the-application-and-the-loop)
  - [Handles and messages](Lazarus.md#handles-and-messages)
  - [LCLIntf and the WinAPI calls](Lazarus.md#lclintf-and-the-winapi-calls)
  - [The control classes](Lazarus.md#the-control-classes-1)
  - [Not done yet](Lazarus.md#not-done-yet)
  - [Native library changes made in this stage](Lazarus.md#native-library-changes-made-in-this-stage)
- [LCL programs for the system](Lazarus.md#lcl-programs-for-the-system)
  - On the build machine ([in LCL programs for the system](Lazarus.md#lcl-programs-for-the-system))
  - On the system ([in LCL programs for the system](Lazarus.md#lcl-programs-for-the-system))
- [The IDE on the system](Lazarus.md#the-ide-on-the-system)
- [Debugging](Lazarus.md#debugging)
- [What the IDE needs from the widget set still](Lazarus.md#what-the-ide-needs-from-the-widget-set-still)
- [Building](Lazarus.md#building)
  - [What it needs](Lazarus.md#what-it-needs)
  - [How it is built](Lazarus.md#how-it-is-built)
  - [Building on the system](Lazarus.md#building-on-the-system)
  - [Building the IDE](Lazarus.md#building-the-ide)
  - [Tests](Lazarus.md#tests-1)

### [JavaScript and WebAssembly engines](architecture/javascript-wasm.md)

libjavascript, the WebAssembly engine, test262

- [JavaScript engine](architecture/javascript-wasm.md#javascript-engine)
  - Values ([in JavaScript engine](architecture/javascript-wasm.md#javascript-engine))
  - Pascal exceptions under a script ([in JavaScript engine](architecture/javascript-wasm.md#javascript-engine))
  - Strings ([in JavaScript engine](architecture/javascript-wasm.md#javascript-engine))
  - Objects ([in JavaScript engine](architecture/javascript-wasm.md#javascript-engine))
  - Compiler ([in JavaScript engine](architecture/javascript-wasm.md#javascript-engine))
  - Language semantics, as test262 checks them ([in JavaScript engine](architecture/javascript-wasm.md#javascript-engine))
  - Lexer and syntax tree ([in JavaScript engine](architecture/javascript-wasm.md#javascript-engine))
  - Lazy compilation ([in JavaScript engine](architecture/javascript-wasm.md#javascript-engine))
  - Scripts parsed off the page thread ([in JavaScript engine](architecture/javascript-wasm.md#javascript-engine))
  - Code cache ([in JavaScript engine](architecture/javascript-wasm.md#javascript-engine))
  - Script sources ([in JavaScript engine](architecture/javascript-wasm.md#javascript-engine))
  - Direct eval, with, arguments ([in JavaScript engine](architecture/javascript-wasm.md#javascript-engine))
  - Interpreter ([in JavaScript engine](architecture/javascript-wasm.md#javascript-engine))
  - Collector ([in JavaScript engine](architecture/javascript-wasm.md#javascript-engine))
  - Realms of one runtime ([in JavaScript engine](architecture/javascript-wasm.md#javascript-engine))
  - Lazy members ([in JavaScript engine](architecture/javascript-wasm.md#javascript-engine))
  - Binary data ([in JavaScript engine](architecture/javascript-wasm.md#javascript-engine))
  - Modules ([in JavaScript engine](architecture/javascript-wasm.md#javascript-engine))
  - Embedding ([in JavaScript engine](architecture/javascript-wasm.md#javascript-engine))
  - Built-ins ([in JavaScript engine](architecture/javascript-wasm.md#javascript-engine))
  - Several realms ([in JavaScript engine](architecture/javascript-wasm.md#javascript-engine))
  - [Temporal](architecture/javascript-wasm.md#temporal)
    - Time zones ([in Temporal](architecture/javascript-wasm.md#temporal))
    - Calendars ([in Temporal](architecture/javascript-wasm.md#temporal))
    - Locale formatting ([in Temporal](architecture/javascript-wasm.md#temporal))
  - [Regular expressions](architecture/javascript-wasm.md#regular-expressions)
- [WebAssembly engine](architecture/javascript-wasm.md#webassembly-engine)
  - Features ([in WebAssembly engine](architecture/javascript-wasm.md#webassembly-engine))
  - Decoding ([in WebAssembly engine](architecture/javascript-wasm.md#webassembly-engine))
  - Validation ([in WebAssembly engine](architecture/javascript-wasm.md#webassembly-engine))
  - Compiled code ([in WebAssembly engine](architecture/javascript-wasm.md#webassembly-engine))
  - The interpreter ([in WebAssembly engine](architecture/javascript-wasm.md#webassembly-engine))
  - The store ([in WebAssembly engine](architecture/javascript-wasm.md#webassembly-engine))
  - Instantiation ([in WebAssembly engine](architecture/javascript-wasm.md#webassembly-engine))
  - Garbage collection ([in WebAssembly engine](architecture/javascript-wasm.md#webassembly-engine))
  - The embedder's interface ([in WebAssembly engine](architecture/javascript-wasm.md#webassembly-engine))
  - Tests ([in WebAssembly engine](architecture/javascript-wasm.md#webassembly-engine))
  - Not done yet ([in WebAssembly engine](architecture/javascript-wasm.md#webassembly-engine))
  - [test262](architecture/javascript-wasm.md#test262)
  - [The JavaScript WebAssembly object](architecture/javascript-wasm.md#the-javascript-webassembly-object)
    - Two halves ([in The JavaScript WebAssembly object](architecture/javascript-wasm.md#the-javascript-webassembly-object))
    - The store is the agent's ([in The JavaScript WebAssembly object](architecture/javascript-wasm.md#the-javascript-webassembly-object))
    - Objects ([in The JavaScript WebAssembly object](architecture/javascript-wasm.md#the-javascript-webassembly-object))
    - Exported Functions ([in The JavaScript WebAssembly object](architecture/javascript-wasm.md#the-javascript-webassembly-object))
    - Values ([in The JavaScript WebAssembly object](architecture/javascript-wasm.md#the-javascript-webassembly-object))
    - Host words ([in The JavaScript WebAssembly object](architecture/javascript-wasm.md#the-javascript-webassembly-object))
    - Exported GC Objects ([in The JavaScript WebAssembly object](architecture/javascript-wasm.md#the-javascript-webassembly-object))
    - Two collectors, one trace ([in The JavaScript WebAssembly object](architecture/javascript-wasm.md#the-javascript-webassembly-object))
    - Exceptions ([in The JavaScript WebAssembly object](architecture/javascript-wasm.md#the-javascript-webassembly-object))
    - Address types ([in The JavaScript WebAssembly object](architecture/javascript-wasm.md#the-javascript-webassembly-object))
    - String builtins ([in The JavaScript WebAssembly object](architecture/javascript-wasm.md#the-javascript-webassembly-object))
    - Memory buffers ([in The JavaScript WebAssembly object](architecture/javascript-wasm.md#the-javascript-webassembly-object))
    - Errors ([in The JavaScript WebAssembly object](architecture/javascript-wasm.md#the-javascript-webassembly-object))
    - CSP ([in The JavaScript WebAssembly object](architecture/javascript-wasm.md#the-javascript-webassembly-object))
    - Long work ([in The JavaScript WebAssembly object](architecture/javascript-wasm.md#the-javascript-webassembly-object))
    - Tests ([in The JavaScript WebAssembly object](architecture/javascript-wasm.md#the-javascript-webassembly-object))

### [JSON, CSS, SVG and XML](architecture/document-formats.md)

libjson, libcss, libsvg, libxml

- [JSON (libjson)](architecture/document-formats.md#json-libjson)
  - libjson ([in JSON (libjson)](architecture/document-formats.md#json-libjson))
  - Reading ([in JSON (libjson)](architecture/document-formats.md#json-libjson))
  - Pieces ([in JSON (libjson)](architecture/document-formats.md#json-libjson))
  - Values ([in JSON (libjson)](architecture/document-formats.md#json-libjson))
  - Numbers ([in JSON (libjson)](architecture/document-formats.md#json-libjson))
  - Writing ([in JSON (libjson)](architecture/document-formats.md#json-libjson))
  - Pointer, patches, mapping ([in JSON (libjson)](architecture/document-formats.md#json-libjson))
  - On the system ([in JSON (libjson)](architecture/document-formats.md#json-libjson))
  - Tests ([in JSON (libjson)](architecture/document-formats.md#json-libjson))
- [Style engine (libcss)](architecture/document-formats.md#style-engine-libcss)
  - Atoms and the element adapter ([in Style engine (libcss)](architecture/document-formats.md#style-engine-libcss))
  - Syntax ([in Style engine (libcss)](architecture/document-formats.md#style-engine-libcss))
  - Selectors ([in Style engine (libcss)](architecture/document-formats.md#style-engine-libcss))
  - The bloom filter and the rule index ([in Style engine (libcss)](architecture/document-formats.md#style-engine-libcss))
  - Values and the property table ([in Style engine (libcss)](architecture/document-formats.md#style-engine-libcss))
  - Declarations ([in Style engine (libcss)](architecture/document-formats.md#style-engine-libcss))
  - The cascade ([in Style engine (libcss)](architecture/document-formats.md#style-engine-libcss))
  - Computed styles ([in Style engine (libcss)](architecture/document-formats.md#style-engine-libcss))
  - The style engine ([in Style engine (libcss)](architecture/document-formats.md#style-engine-libcss))
  - Container queries ([in Style engine (libcss)](architecture/document-formats.md#style-engine-libcss))
  - Memory ([in Style engine (libcss)](architecture/document-formats.md#style-engine-libcss))
  - Tests ([in Style engine (libcss)](architecture/document-formats.md#style-engine-libcss))
  - At-rules and newer features ([in Style engine (libcss)](architecture/document-formats.md#style-engine-libcss))
  - Not done yet ([in Style engine (libcss)](architecture/document-formats.md#style-engine-libcss))
  - [libcss compared with Firefox](architecture/document-formats.md#libcss-compared-with-firefox)
- [SVG (libsvg)](architecture/document-formats.md#svg-libsvg)
  - Documents ([in SVG (libsvg)](architecture/document-formats.md#svg-libsvg))
  - Rendering ([in SVG (libsvg)](architecture/document-formats.md#svg-libsvg))
  - Filters ([in SVG (libsvg)](architecture/document-formats.md#svg-libsvg))
  - As an image ([in SVG (libsvg)](architecture/document-formats.md#svg-libsvg))
  - Not done yet ([in SVG (libsvg)](architecture/document-formats.md#svg-libsvg))
  - Tests ([in SVG (libsvg)](architecture/document-formats.md#svg-libsvg))
- [XML (libxml)](architecture/document-formats.md#xml-libxml)
  - One core ([in XML (libxml)](architecture/document-formats.md#xml-libxml))
  - The tokenizer ([in XML (libxml)](architecture/document-formats.md#xml-libxml))
  - Well-formedness ([in XML (libxml)](architecture/document-formats.md#xml-libxml))
  - Encodings ([in XML (libxml)](architecture/document-formats.md#xml-libxml))
  - DTDs ([in XML (libxml)](architecture/document-formats.md#xml-libxml))
  - External parts ([in XML (libxml)](architecture/document-formats.md#xml-libxml))
  - Validation ([in XML (libxml)](architecture/document-formats.md#xml-libxml))
  - Limits ([in XML (libxml)](architecture/document-formats.md#xml-libxml))
  - The DOM ([in XML (libxml)](architecture/document-formats.md#xml-libxml))
  - Writing ([in XML (libxml)](architecture/document-formats.md#xml-libxml))
  - Canonical XML ([in XML (libxml)](architecture/document-formats.md#xml-libxml))
  - XPath 1.0 ([in XML (libxml)](architecture/document-formats.md#xml-libxml))
  - xmltool ([in XML (libxml)](architecture/document-formats.md#xml-libxml))
  - Not done yet ([in XML (libxml)](architecture/document-formats.md#xml-libxml))
  - Tests ([in XML (libxml)](architecture/document-formats.md#xml-libxml))

### [PDF](architecture/pdf.md)

libpdf (parsing, filters, encryption, fonts, images, rendering, text), the PDF Viewer

- [libpdf](architecture/pdf.md#libpdf)
  - libpdf ([in libpdf](architecture/pdf.md#libpdf))
  - Objects and parsing ([in libpdf](architecture/pdf.md#libpdf))
  - The cross-reference ([in libpdf](architecture/pdf.md#libpdf))
  - Filters ([in libpdf](architecture/pdf.md#libpdf))
  - Security ([in libpdf](architecture/pdf.md#libpdf))
  - Fonts ([in libpdf](architecture/pdf.md#libpdf))
  - Predefined CMaps ([in libpdf](architecture/pdf.md#libpdf))
  - Drawing ([in libpdf](architecture/pdf.md#libpdf))
  - Images ([in libpdf](architecture/pdf.md#libpdf))
  - JPEG 2000 ([in libpdf](architecture/pdf.md#libpdf))
  - JBIG2 ([in libpdf](architecture/pdf.md#libpdf))
  - Running a page ([in libpdf](architecture/pdf.md#libpdf))
  - Text ([in libpdf](architecture/pdf.md#libpdf))
  - Navigation ([in libpdf](architecture/pdf.md#libpdf))
  - PDF writer ([in libpdf](architecture/pdf.md#libpdf))
  - Caches and threads ([in libpdf](architecture/pdf.md#libpdf))
  - Tests ([in libpdf](architecture/pdf.md#libpdf))

### [Web engine (libweb): DOM, loading and scripts](architecture/web-engine.md)

Atoms, encodings, the DOM, the HTML parser, event loop, fetching, navigation, tests

- [Web engine (libweb)](architecture/web-engine.md#web-engine-libweb)
  - [Atoms and namespaces](architecture/web-engine.md#atoms-and-namespaces)
  - [Encodings](architecture/web-engine.md#encodings)
    - Multi-byte encodings ([in Encodings](architecture/web-engine.md#encodings))
    - Encoders ([in Encodings](architecture/web-engine.md#encodings))
  - [Text: UTF-8 inside, UTF-16 at the API](architecture/web-engine.md#text-utf-8-inside-utf-16-at-the-api)
  - [The DOM](architecture/web-engine.md#the-dom)
    - Shadow trees ([in The DOM](architecture/web-engine.md#the-dom))
  - [Node size and lifetime](architecture/web-engine.md#node-size-and-lifetime)
  - [The HTML parser](architecture/web-engine.md#the-html-parser)
    - Form owners ([in The HTML parser](architecture/web-engine.md#the-html-parser))
  - [The event loop](architecture/web-engine.md#the-event-loop)
  - [Fetching](architecture/web-engine.md#fetching)
    - Content Security Policy ([in Fetching](architecture/web-engine.md#fetching))
    - Synchronous XMLHttpRequest ([in Fetching](architecture/web-engine.md#fetching))
    - WebSocket ([in Fetching](architecture/web-engine.md#fetching))
    - WebSocketStream ([in Fetching](architecture/web-engine.md#fetching))
  - [Loading documents and subresources](architecture/web-engine.md#loading-documents-and-subresources)
  - [Navigation](architecture/web-engine.md#navigation)
    - Subresource Integrity ([in Navigation](architecture/web-engine.md#navigation))
    - Blob URLs ([in Navigation](architecture/web-engine.md#navigation))
    - Opaque response blocking ([in Navigation](architecture/web-engine.md#navigation))
    - Animated images ([in Navigation](architecture/web-engine.md#navigation))
    - Form submission ([in Navigation](architecture/web-engine.md#navigation))
  - [Script bindings](architecture/web-engine.md#script-bindings)
  - [Tests](architecture/web-engine.md#tests)

### [Web engine: script bindings](architecture/web-script-bindings.md)

the DOM and window in front of libjavascript: WebIDL tables, wrappers, script contexts, memory pressure, frames, isolated worlds, platform scripts, forms, ranges, the CSSOM, shadow DOM, custom elements

- [Script bindings](architecture/web-script-bindings.md#script-bindings)
  - Tables from WebIDL ([in Script bindings](architecture/web-script-bindings.md#script-bindings))
  - The dispatcher ([in Script bindings](architecture/web-script-bindings.md#script-bindings))
  - Wrappers and lifetime ([in Script bindings](architecture/web-script-bindings.md#script-bindings))
  - Interfaces ([in Script bindings](architecture/web-script-bindings.md#script-bindings))
  - Named access ([in Script bindings](architecture/web-script-bindings.md#script-bindings))
  - MutationObserver ([in Script bindings](architecture/web-script-bindings.md#script-bindings))
  - Scripts ([in Script bindings](architecture/web-script-bindings.md#script-bindings))
  - Memory pressure ([in Script bindings](architecture/web-script-bindings.md#script-bindings))
  - What the rest of the engine provides ([in Script bindings](architecture/web-script-bindings.md#script-bindings))
  - Scripts in loaded pages ([in Script bindings](architecture/web-script-bindings.md#script-bindings))
  - What a page's documents keep ([in Script bindings](architecture/web-script-bindings.md#script-bindings))
  - Nested windows (iframes) ([in Script bindings](architecture/web-script-bindings.md#script-bindings))
  - Isolated worlds ([in Script bindings](architecture/web-script-bindings.md#script-bindings))
  - Frames of a page ([in Script bindings](architecture/web-script-bindings.md#script-bindings))
  - Workers ([in Script bindings](architecture/web-script-bindings.md#script-bindings))
  - Platform scripts ([in Script bindings](architecture/web-script-bindings.md#script-bindings))
  - Forms and focus in the DOM ([in Script bindings](architecture/web-script-bindings.md#script-bindings))
  - Form pickers and files ([in Script bindings](architecture/web-script-bindings.md#script-bindings))
  - The details element ([in Script bindings](architecture/web-script-bindings.md#script-bindings))
  - Google search ([in Script bindings](architecture/web-script-bindings.md#script-bindings))
  - Ranges and the selection ([in Script bindings](architecture/web-script-bindings.md#script-bindings))
  - The CSSOM ([in Script bindings](architecture/web-script-bindings.md#script-bindings))
  - Not done yet ([in Script bindings](architecture/web-script-bindings.md#script-bindings))
  - Shadow DOM ([in Script bindings](architecture/web-script-bindings.md#script-bindings))
  - Custom elements ([in Script bindings](architecture/web-script-bindings.md#script-bindings))
  - Web Animations ([in Script bindings](architecture/web-script-bindings.md#script-bindings))
  - Fullscreen and Pointer Lock ([in Script bindings](architecture/web-script-bindings.md#script-bindings))
  - User activation ([in Script bindings](architecture/web-script-bindings.md#script-bindings))
  - Rejected promises ([in Script bindings](architecture/web-script-bindings.md#script-bindings))
  - Environment tasks ([in Script bindings](architecture/web-script-bindings.md#script-bindings))
  - Task scheduling ([in Script bindings](architecture/web-script-bindings.md#script-bindings))
  - Trusted Types ([in Script bindings](architecture/web-script-bindings.md#script-bindings))
  - Web Cryptography ([in Script bindings](architecture/web-script-bindings.md#script-bindings))
  - Media Session ([in Script bindings](architecture/web-script-bindings.md#script-bindings))
  - Not done yet ([in Script bindings](architecture/web-script-bindings.md#script-bindings))
  - Added for html5test.co ([in Script bindings](architecture/web-script-bindings.md#script-bindings))

### [Web engine memory](architecture/web-memory.md)

what a page's documents and frames cost in memory: frames that do not show, decoded pixels dropped far from view, web fonts and blocker sheets once per process

- [Per-document costs](architecture/web-memory.md#per-document-costs)
  - What a page's documents keep ([in Per-document costs](architecture/web-memory.md#per-document-costs))

### [Web engine: workers, storage and WPT](architecture/web-workers-storage.md)

Workers, caches, service workers, web-platform-tests, IndexedDB, Cache API

- [Workers, caches and service workers](architecture/web-workers-storage.md#workers-caches-and-service-workers)
  - worker agent ([in Workers, caches and service workers](architecture/web-workers-storage.md#workers-caches-and-service-workers))
  - Shared workers ([in Workers, caches and service workers](architecture/web-workers-storage.md#workers-caches-and-service-workers))
  - Module workers ([in Workers, caches and service workers](architecture/web-workers-storage.md#workers-caches-and-service-workers))
  - Caches in workers ([in Workers, caches and service workers](architecture/web-workers-storage.md#workers-caches-and-service-workers))
  - Service workers ([in Workers, caches and service workers](architecture/web-workers-storage.md#workers-caches-and-service-workers))
  - Handle Fetch ([in Workers, caches and service workers](architecture/web-workers-storage.md#workers-caches-and-service-workers))
  - Kept registrations ([in Workers, caches and service workers](architecture/web-workers-storage.md#workers-caches-and-service-workers))
  - Tests ([in Workers, caches and service workers](architecture/web-workers-storage.md#workers-caches-and-service-workers))
- [web-platform-tests on the host (make wpt)](architecture/web-workers-storage.md#web-platform-tests-on-the-host-make-wpt)
  - The server ([in web-platform-tests on the host (make wpt)](architecture/web-workers-storage.md#web-platform-tests-on-the-host-make-wpt))
  - Host-only client options ([in web-platform-tests on the host (make wpt)](architecture/web-workers-storage.md#web-platform-tests-on-the-host-make-wpt))
  - Tests ([in web-platform-tests on the host (make wpt)](architecture/web-workers-storage.md#web-platform-tests-on-the-host-make-wpt))
  - A child ([in web-platform-tests on the host (make wpt)](architecture/web-workers-storage.md#web-platform-tests-on-the-host-make-wpt))
  - Results ([in web-platform-tests on the host (make wpt)](architecture/web-workers-storage.md#web-platform-tests-on-the-host-make-wpt))
  - Reftests ([in web-platform-tests on the host (make wpt)](architecture/web-workers-storage.md#web-platform-tests-on-the-host-make-wpt))
  - [Validating layout against the test suite and Gecko](architecture/web-workers-storage.md#validating-layout-against-the-test-suite-and-gecko)
- [IndexedDB, the Cache API and navigator.storage](architecture/web-workers-storage.md#indexeddb-the-cache-api-and-navigatorstorage)
  - Where it runs ([in IndexedDB, the Cache API and navigator.storage](architecture/web-workers-storage.md#indexeddb-the-cache-api-and-navigatorstorage))
  - The service ([in IndexedDB, the Cache API and navigator.storage](architecture/web-workers-storage.md#indexeddb-the-cache-api-and-navigatorstorage))
  - The page's side ([in IndexedDB, the Cache API and navigator.storage](architecture/web-workers-storage.md#indexeddb-the-cache-api-and-navigatorstorage))
  - Natives and hooks ([in IndexedDB, the Cache API and navigator.storage](architecture/web-workers-storage.md#indexeddb-the-cache-api-and-navigatorstorage))
  - Web Locks ([in IndexedDB, the Cache API and navigator.storage](architecture/web-workers-storage.md#indexeddb-the-cache-api-and-navigatorstorage))
  - Tests ([in IndexedDB, the Cache API and navigator.storage](architecture/web-workers-storage.md#indexeddb-the-cache-api-and-navigatorstorage))
  - Not yet ([in IndexedDB, the Cache API and navigator.storage](architecture/web-workers-storage.md#indexeddb-the-cache-api-and-navigatorstorage))

### [Web engine: style, layout and painting](architecture/web-layout.md)

Web.Style, Web.Text, layout, the web view's API

- [Styling (Web.Style)](architecture/web-layout.md#styling-webstyle)
  - Animations and transitions ([in Styling (Web.Style)](architecture/web-layout.md#styling-webstyle))
  - Shadow trees in styling ([in Styling (Web.Style)](architecture/web-layout.md#styling-webstyle))
- [Text (Web.Text)](architecture/web-layout.md#text-webtext)
- [Boxes and layout (Web.Layout)](architecture/web-layout.md#boxes-and-layout-weblayout)
  - Inline SVG ([in Boxes and layout (Web.Layout)](architecture/web-layout.md#boxes-and-layout-weblayout))
- [The web view's API](architecture/web-layout.md#the-web-views-api)
- [Not done yet (layout and painting)](architecture/web-layout.md#not-done-yet-layout-and-painting)
- [Printing (WebView.PrintJob)](architecture/web-layout.md#printing-webviewprintjob)
- [Not done yet (layout and painting)](architecture/web-layout.md#not-done-yet-layout-and-painting-1)

### [Web engine: painting, resources and canvas](architecture/web-painting.md)

Web.Paint display lists, rasterising, damage, the loader's resources, Web.Canvas

- [Painting and hit testing (Web.Paint)](architecture/web-painting.md#painting-and-hit-testing-webpaint)
  - Paint damage ([in Painting and hit testing (Web.Paint)](architecture/web-painting.md#painting-and-hit-testing-webpaint))
  - Display list comparison ([in Painting and hit testing (Web.Paint)](architecture/web-painting.md#painting-and-hit-testing-webpaint))
  - Viewport backing ([in Painting and hit testing (Web.Paint)](architecture/web-painting.md#painting-and-hit-testing-webpaint))
  - Scroll events ([in Painting and hit testing (Web.Paint)](architecture/web-painting.md#painting-and-hit-testing-webpaint))
  - Display port ([in Painting and hit testing (Web.Paint)](architecture/web-painting.md#painting-and-hit-testing-webpaint))
  - Dirty areas ([in Painting and hit testing (Web.Paint)](architecture/web-painting.md#painting-and-hit-testing-webpaint))
  - Incremental display lists ([in Painting and hit testing (Web.Paint)](architecture/web-painting.md#painting-and-hit-testing-webpaint))
  - First paint and parser batches ([in Painting and hit testing (Web.Paint)](architecture/web-painting.md#painting-and-hit-testing-webpaint))
  - Image identity ([in Painting and hit testing (Web.Paint)](architecture/web-painting.md#painting-and-hit-testing-webpaint))
  - Scroll damage ([in Painting and hit testing (Web.Paint)](architecture/web-painting.md#painting-and-hit-testing-webpaint))
- [Resources: what the loader supplies](architecture/web-painting.md#resources-what-the-loader-supplies)
- [Canvas (Web.Canvas)](architecture/web-painting.md#canvas-webcanvas)

### [Web engine: rendering tests and site comparisons](architecture/web-layout-testing.md)

webrender, the layout tests, webbrowse, comparisons and the audit against Firefox

- [Tests and webrender](architecture/web-layout-testing.md#tests-and-webrender)
- [webbrowse: real sites on the host](architecture/web-layout-testing.md#webbrowse-real-sites-on-the-host)
  - [Comparing common sites with a reference browser](architecture/web-layout-testing.md#comparing-common-sites-with-a-reference-browser)
  - [Rendering audit against Firefox](architecture/web-layout-testing.md#rendering-audit-against-firefox)

### [Web view and browser](architecture/browser.md)

libwebview, the browser, the browser process model

- [Web view (libwebview)](architecture/browser.md#web-view-libwebview)
  - What a browser's menus and dialogs ask ([in Web view (libwebview)](architecture/browser.md#web-view-libwebview))
- [Browser](architecture/browser.md#browser)
  - The window ([in Browser](architecture/browser.md#browser))
  - The location bar ([in Browser](architecture/browser.md#browser))
  - Searching ([in Browser](architecture/browser.md#browser))
  - What the windows share ([in Browser](architecture/browser.md#browser))
  - Kept in the profile ([in Browser](architecture/browser.md#browser))
  - Private browsing ([in Browser](architecture/browser.md#browser))
  - Windows and dialogs ([in Browser](architecture/browser.md#browser))
  - Context menus ([in Browser](architecture/browser.md#browser))
  - libcontrols gained ([in Browser](architecture/browser.md#browser))
  - What it prints ([in Browser](architecture/browser.md#browser))
  - Downloads in the real browser ([in Browser](architecture/browser.md#browser))
  - Tests ([in Browser](architecture/browser.md#browser))
- [Browser process model](architecture/browser.md#browser-process-model)
  - Processes ([in Browser process model](architecture/browser.md#browser-process-model))
  - Navigation across sites ([in Browser process model](architecture/browser.md#browser-process-model))
  - Cross-site iframes stay in their embedder's process ([in Browser process model](architecture/browser.md#browser-process-model))
  - The protocol ([in Browser process model](architecture/browser.md#browser-process-model))
  - Frames ([in Browser process model](architecture/browser.md#browser-process-model))
  - Threads and never waiting ([in Browser process model](architecture/browser.md#browser-process-model))
  - Async scrolling ([in Browser process model](architecture/browser.md#browser-process-model))
  - Input and the rest of the UI ([in Browser process model](architecture/browser.md#browser-process-model))
  - Crashes and hangs ([in Browser process model](architecture/browser.md#browser-process-model))
  - The sandbox ([in Browser process model](architecture/browser.md#browser-process-model))
  - Pages cannot take the machine ([in Browser process model](architecture/browser.md#browser-process-model))
  - WebSockets in the browser ([in Browser process model](architecture/browser.md#browser-process-model))
  - What the browser refuses a renderer ([in Browser process model](architecture/browser.md#browser-process-model))
  - libwebview's API ([in Browser process model](architecture/browser.md#browser-process-model))
  - Tests ([in Browser process model](architecture/browser.md#browser-process-model))
  - Not yet ([in Browser process model](architecture/browser.md#browser-process-model))

### [libretro cores](architecture/libretro-cores.md)

Emulators as libretro cores (ports/emulators): where they install, how they are built from upstream's Makefiles, the licence policy (open licences on the system disk, non-commercial ones never), the recompilers' memory policy, and the headless test frontend libretro-run with its freely licensed test content

- [Layout](architecture/libretro-cores.md#layout)
- [Building](architecture/libretro-cores.md#building)
- [Recompilers and the memory policy](architecture/libretro-cores.md#recompilers-and-the-memory-policy)
- [Licences](architecture/libretro-cores.md#licences)
- [The test frontend: libretro-run](architecture/libretro-cores.md#the-test-frontend-libretro-run)
- [The cores](architecture/libretro-cores.md#the-cores)

### [The AArch64 port](architecture/aarch64.md)

ARM64 boot, discovery, memory, exceptions, device tree, Raspberry Pi 4 and 5

- [The AArch64 port](architecture/aarch64.md#the-aarch64-port-1)
  - [Boot path](architecture/aarch64.md#boot-path)
  - [Discovery](architecture/aarch64.md#discovery)
  - [Memory](architecture/aarch64.md#memory)
  - [User mode](architecture/aarch64.md#user-mode)
  - [Exceptions, interrupts and priority levels](architecture/aarch64.md#exceptions-interrupts-and-priority-levels)
  - [Processors](architecture/aarch64.md#processors)
  - [Native boot (device tree)](architecture/aarch64.md#native-boot-device-tree)
    - The image ([in Native boot (device tree)](architecture/aarch64.md#native-boot-device-tree))
    - The stub ([in Native boot (device tree)](architecture/aarch64.md#native-boot-device-tree))
    - The tree in the kernel ([in Native boot (device tree)](architecture/aarch64.md#native-boot-device-tree))
    - Discovery without ACPI ([in Native boot (device tree)](architecture/aarch64.md#native-boot-device-tree))
    - Testing ([in Native boot (device tree)](architecture/aarch64.md#native-boot-device-tree))
    - For Pi 5 drivers ([in Native boot (device tree)](architecture/aarch64.md#native-boot-device-tree))
  - [Raspberry Pi 4 notes, and the Pi 5](architecture/aarch64.md#raspberry-pi-4-notes-and-the-pi-5)
  - [Trying it on a Raspberry Pi 4](architecture/aarch64.md#trying-it-on-a-raspberry-pi-4)
  - [Trying it on a Raspberry Pi 5](architecture/aarch64.md#trying-it-on-a-raspberry-pi-5)
    - Downloads ([in Trying it on a Raspberry Pi 5](architecture/aarch64.md#trying-it-on-a-raspberry-pi-5))
    - The HDMI framebuffer ([in Trying it on a Raspberry Pi 5](architecture/aarch64.md#trying-it-on-a-raspberry-pi-5))
  - [What the Pi 5 drivers log](architecture/aarch64.md#what-the-pi-5-drivers-log)

### [Diagnostics](architecture/diagnostics.md)

Heap checking, library fuzzing, logging, back traces and crash reports, hangs, network diagnostics, kernel debug shell

- [Heap checking](architecture/diagnostics.md#heap-checking)
  - Switching it on ([in Heap checking](architecture/diagnostics.md#heap-checking))
  - The page heap ([in Heap checking](architecture/diagnostics.md#heap-checking))
  - Patterns ([in Heap checking](architecture/diagnostics.md#heap-checking))
  - Quarantine ([in Heap checking](architecture/diagnostics.md#heap-checking))
  - heaptrc ([in Heap checking](architecture/diagnostics.md#heap-checking))
  - User mode ([in Heap checking](architecture/diagnostics.md#heap-checking))
  - Kernel ([in Heap checking](architecture/diagnostics.md#heap-checking))
  - Tests ([in Heap checking](architecture/diagnostics.md#heap-checking))
  - Not done ([in Heap checking](architecture/diagnostics.md#heap-checking))
- [Fuzzing the libraries on the host](architecture/diagnostics.md#fuzzing-the-libraries-on-the-host)
- [Logging](architecture/diagnostics.md#logging)
  - What there was, and where it goes now ([in Logging](architecture/diagnostics.md#logging))
  - Records ([in Logging](architecture/diagnostics.md#logging))
  - Channels ([in Logging](architecture/diagnostics.md#logging))
  - Writing ([in Logging](architecture/diagnostics.md#logging))
  - Transport ([in Logging](architecture/diagnostics.md#logging))
  - Identity from the kernel ([in Logging](architecture/diagnostics.md#logging))
  - Storage ([in Logging](architecture/diagnostics.md#logging))
  - Access ([in Logging](architecture/diagnostics.md#logging))
  - Reading ([in Logging](architecture/diagnostics.md#logging))
  - The service ([in Logging](architecture/diagnostics.md#logging))
  - Configuration ([in Logging](architecture/diagnostics.md#logging))
  - The log command ([in Logging](architecture/diagnostics.md#logging))
  - Not done yet ([in Logging](architecture/diagnostics.md#logging))
  - Tests ([in Logging](architecture/diagnostics.md#logging))
- [The user log](architecture/diagnostics.md#the-user-log)
- [Back traces and crash reports](architecture/diagnostics.md#back-traces-and-crash-reports)
  - Kernel back traces ([in Back traces and crash reports](architecture/diagnostics.md#back-traces-and-crash-reports))
  - The symbol table ([in Back traces and crash reports](architecture/diagnostics.md#back-traces-and-crash-reports))
  - Testing it ([in Back traces and crash reports](architecture/diagnostics.md#back-traces-and-crash-reports))
  - User crash reports ([in Back traces and crash reports](architecture/diagnostics.md#back-traces-and-crash-reports))
  - User back traces ([in Back traces and crash reports](architecture/diagnostics.md#back-traces-and-crash-reports))
- [Diagnosing hangs](architecture/diagnostics.md#diagnosing-hangs)
- [Diagnostics over the network](architecture/diagnostics.md#diagnostics-over-the-network)
  - The log in memory ([in Diagnostics over the network](architecture/diagnostics.md#diagnostics-over-the-network))
  - Sending it ([in Diagnostics over the network](architecture/diagnostics.md#diagnostics-over-the-network))
  - After a panic ([in Diagnostics over the network](architecture/diagnostics.md#diagnostics-over-the-network))
  - An address without user mode ([in Diagnostics over the network](architecture/diagnostics.md#diagnostics-over-the-network))
  - The listener ([in Diagnostics over the network](architecture/diagnostics.md#diagnostics-over-the-network))
  - The debug shell over TCP ([in Diagnostics over the network](architecture/diagnostics.md#diagnostics-over-the-network))
  - Hardware watchdogs ([in Diagnostics over the network](architecture/diagnostics.md#diagnostics-over-the-network))
  - Tests ([in Diagnostics over the network](architecture/diagnostics.md#diagnostics-over-the-network))
- [The kernel debug shell](architecture/diagnostics.md#the-kernel-debug-shell)

### [Trying drivers on a real PC](architecture/real-hardware.md)

The USB image, boot options and logs for real machines

- [Trying drivers on a real PC](architecture/real-hardware.md#trying-drivers-on-a-real-pc-1)
  - The USB stick ([in Trying drivers on a real PC](architecture/real-hardware.md#trying-drivers-on-a-real-pc-1))
  - When the stick is not found ([in Trying drivers on a real PC](architecture/real-hardware.md#trying-drivers-on-a-real-pc-1))
  - The boot log ([in Trying drivers on a real PC](architecture/real-hardware.md#trying-drivers-on-a-real-pc-1))
  - The user log ([in Trying drivers on a real PC](architecture/real-hardware.md#trying-drivers-on-a-real-pc-1))
  - The network log ([in Trying drivers on a real PC](architecture/real-hardware.md#trying-drivers-on-a-real-pc-1))
  - Which graphics drivers start ([in Trying drivers on a real PC](architecture/real-hardware.md#trying-drivers-on-a-real-pc-1))
  - Intel graphics on real hardware ([in Trying drivers on a real PC](architecture/real-hardware.md#trying-drivers-on-a-real-pc-1))
  - The hardware report ([in Trying drivers on a real PC](architecture/real-hardware.md#trying-drivers-on-a-real-pc-1))
  - Graphics firmware ([in Trying drivers on a real PC](architecture/real-hardware.md#trying-drivers-on-a-real-pc-1))
  - Touchpads on I2C ([in Trying drivers on a real PC](architecture/real-hardware.md#trying-drivers-on-a-real-pc-1))

### [Installer image](architecture/installer-image.md)

- [The image](architecture/installer-image.md#the-image)
  - [ISO](architecture/installer-image.md#iso)
  - [Raspberry Pi](architecture/installer-image.md#raspberry-pi)
- [Live mode in the kernel](architecture/installer-image.md#live-mode-in-the-kernel)
  - Writes go to memory ([in Live mode in the kernel](architecture/installer-image.md#live-mode-in-the-kernel))
  - The boot logs are the exception ([in Live mode in the kernel](architecture/installer-image.md#live-mode-in-the-kernel))
  - The machine's disks are not mounted ([in Live mode in the kernel](architecture/installer-image.md#live-mode-in-the-kernel))
  - The system volume is the live one ([in Live mode in the kernel](architecture/installer-image.md#live-mode-in-the-kernel))
- [The live session](architecture/installer-image.md#the-live-session)
- [What the installer does with it](architecture/installer-image.md#what-the-installer-does-with-it)
- [First boot of a preinstalled system](architecture/installer-image.md#first-boot-of-a-preinstalled-system)
- [The tests](architecture/installer-image.md#the-tests)

### [Bluetooth](architecture/bluetooth.md)

USB transport, Intel firmware setup, HCI, L2CAP, pairing (SSP, LE SC), SDP, HID, HOGP, A2DP, the Bluetooth service, tests, limits

- [Bluetooth](architecture/bluetooth.md#bluetooth-1)
- [Bluetooth transport over USB](architecture/bluetooth.md#bluetooth-transport-over-usb)
- [Intel firmware setup](architecture/bluetooth.md#intel-firmware-setup)
- [HCI core](architecture/bluetooth.md#hci-core)
- [Voice links and the hands-free audio gateway](architecture/bluetooth.md#voice-links-and-the-hands-free-audio-gateway)
- [Linux parity audit (Intel over USB, HCI init)](architecture/bluetooth.md#linux-parity-audit-intel-over-usb-hci-init)
- [L2CAP](architecture/bluetooth.md#l2cap)
- [Pairing and bonds](architecture/bluetooth.md#pairing-and-bonds)
- [SDP](architecture/bluetooth.md#sdp)
- [HID over BR/EDR and HOGP](architecture/bluetooth.md#hid-over-bredr-and-hogp)
- [A2DP source](architecture/bluetooth.md#a2dp-source)
- [The Bluetooth service and its clients](architecture/bluetooth.md#the-bluetooth-service-and-its-clients)
- [Bluetooth tests and what is not done](architecture/bluetooth.md#bluetooth-tests-and-what-is-not-done)

### [Cameras](architecture/cameras.md)

Camera framework, its device ABI, the USB video class driver, xHCI isochronous IN, the camera command

- [Cameras](architecture/cameras.md#cameras-1)
  - One streams, any may ask ([in Cameras](architecture/cameras.md#cameras-1))
  - Frame buffers ([in Cameras](architecture/cameras.md#cameras-1))
  - Unplugged ([in Cameras](architecture/cameras.md#cameras-1))
  - [The device ABI](architecture/cameras.md#the-device-abi)
  - [USB video class driver](architecture/cameras.md#usb-video-class-driver)
  - [Isochronous IN on xHCI](architecture/cameras.md#isochronous-in-on-xhci)
  - [The camera command](architecture/cameras.md#the-camera-command)

### [Content blocking](architecture/content-blocking.md)

the browser's content blocker (uBlock Origin's filters): libcontentblocking, filter images, fetch and style hooks, bundled lists

- [Content blocker (libcontentblocking)](architecture/content-blocking.md#content-blocker-libcontentblocking)
  - Compiling ([in Content blocker (libcontentblocking)](architecture/content-blocking.md#content-blocker-libcontentblocking))
  - Network filters ([in Content blocker (libcontentblocking)](architecture/content-blocking.md#content-blocker-libcontentblocking))
  - The image ([in Content blocker (libcontentblocking)](architecture/content-blocking.md#content-blocker-libcontentblocking))
  - Matching ([in Content blocker (libcontentblocking)](architecture/content-blocking.md#content-blocker-libcontentblocking))
  - Modifier filters ([in Content blocker (libcontentblocking)](architecture/content-blocking.md#content-blocker-libcontentblocking))
  - Scriptlets ([in Content blocker (libcontentblocking)](architecture/content-blocking.md#content-blocker-libcontentblocking))
  - Extended filters ([in Content blocker (libcontentblocking)](architecture/content-blocking.md#content-blocker-libcontentblocking))
- [Content blocking in the engine](architecture/content-blocking.md#content-blocking-in-the-engine)
  - Requests ([in Content blocking in the engine](architecture/content-blocking.md#content-blocking-in-the-engine))
  - Responses ([in Content blocking in the engine](architecture/content-blocking.md#content-blocking-in-the-engine))
  - Procedural filters ([in Content blocking in the engine](architecture/content-blocking.md#content-blocking-in-the-engine))
  - Scriptlets in pages ([in Content blocking in the engine](architecture/content-blocking.md#content-blocking-in-the-engine))
  - Isolated-world scriptlets ([in Content blocking in the engine](architecture/content-blocking.md#content-blocking-in-the-engine))
  - Blocked elements ([in Content blocking in the engine](architecture/content-blocking.md#content-blocking-in-the-engine))
  - XPath ([in Content blocking in the engine](architecture/content-blocking.md#content-blocking-in-the-engine))
  - Pop-ups ([in Content blocking in the engine](architecture/content-blocking.md#content-blocking-in-the-engine))
  - Element hiding ([in Content blocking in the engine](architecture/content-blocking.md#content-blocking-in-the-engine))
  - Processes ([in Content blocking in the engine](architecture/content-blocking.md#content-blocking-in-the-engine))
- [Filter lists](architecture/content-blocking.md#filter-lists)
  - Measurements ([in Filter lists](architecture/content-blocking.md#filter-lists))
- [Dynamic filtering](architecture/content-blocking.md#dynamic-filtering)
  - Dynamic rules ([in Dynamic filtering](architecture/content-blocking.md#dynamic-filtering))
  - Site switches ([in Dynamic filtering](architecture/content-blocking.md#dynamic-filtering))
  - Trusted sites ([in Dynamic filtering](architecture/content-blocking.md#dynamic-filtering))
  - The policy ([in Dynamic filtering](architecture/content-blocking.md#dynamic-filtering))
  - Events ([in Dynamic filtering](architecture/content-blocking.md#dynamic-filtering))
- [Lists and the user's image](architecture/content-blocking.md#lists-and-the-users-image)
  - Catalogue and schedule ([in Lists and the user's image](architecture/content-blocking.md#lists-and-the-users-image))
  - Downloads ([in Lists and the user's image](architecture/content-blocking.md#lists-and-the-users-image))
  - The user's image ([in Lists and the user's image](architecture/content-blocking.md#lists-and-the-users-image))
  - What the profile keeps ([in Lists and the user's image](architecture/content-blocking.md#lists-and-the-users-image))
- [The browser's interface](architecture/content-blocking.md#the-browsers-interface)
  - Toolbar button and pop-up ([in The browser's interface](architecture/content-blocking.md#the-browsers-interface))
  - Element zapper and picker ([in The browser's interface](architecture/content-blocking.md#the-browsers-interface))
  - Logger and dashboard ([in The browser's interface](architecture/content-blocking.md#the-browsers-interface))
- [Still to do](architecture/content-blocking.md#still-to-do)

### [The desktop shell](architecture/desktop-shell.md)

the desktop, taskbar, Start menu, desktop switcher, notification area and window management of the shell

- [The desktop shell](architecture/desktop-shell.md#the-desktop-shell-1)
  - The Start menu ([in The desktop shell](architecture/desktop-shell.md#the-desktop-shell-1))

### [Driver framework: loadable, replaceable drivers (DRAFT design)](architecture/driver-framework.md)

- [Why](architecture/driver-framework.md#why)
- [Goals](architecture/driver-framework.md#goals)
- [What other systems do](architecture/driver-framework.md#what-other-systems-do)
- [Which drivers stay in the kernel](architecture/driver-framework.md#which-drivers-stay-in-the-kernel)
  - [Core: always in the kernel image](architecture/driver-framework.md#core-always-in-the-kernel-image)
  - [Boot set: modules the boot loader loads](architecture/driver-framework.md#boot-set-modules-the-boot-loader-loads)
  - [Demand set: everything else](architecture/driver-framework.md#demand-set-everything-else)
  - [Built in for development](architecture/driver-framework.md#built-in-for-development)
- [The device model](architecture/driver-framework.md#the-device-model)
  - [Device nodes](architecture/driver-framework.md#device-nodes)
  - [Drivers](architecture/driver-framework.md#drivers)
  - [Matching and ranking](architecture/driver-framework.md#matching-and-ranking)
- [Modules](architecture/driver-framework.md#modules)
  - [Format](architecture/driver-framework.md#format)
  - [Linking at load](architecture/driver-framework.md#linking-at-load)
  - [FPC specifics](architecture/driver-framework.md#fpc-specifics)
  - [The kernel programming interface](architecture/driver-framework.md#the-kernel-programming-interface)
  - [Interface stability](architecture/driver-framework.md#interface-stability)
    - First version: modules match one kernel build ([in Interface stability](architecture/driver-framework.md#interface-stability))
    - Later: a stable driver interface ([in Interface stability](architecture/driver-framework.md#interface-stability))
- [Hot swap](architecture/driver-framework.md#hot-swap)
  - [1. A resource ledger](architecture/driver-framework.md#1-a-resource-ledger)
  - [2. Rundown protection](architecture/driver-framework.md#2-rundown-protection)
  - [3. A grace period before code is freed](architecture/driver-framework.md#3-a-grace-period-before-code-is-freed)
  - [Swapping a driver](architecture/driver-framework.md#swapping-a-driver)
  - [What cannot be swapped](architecture/driver-framework.md#what-cannot-be-swapped)
- [Recovery](architecture/driver-framework.md#recovery)
  - [What counts as a failure](architecture/driver-framework.md#what-counts-as-a-failure)
  - [What recovery does](architecture/driver-framework.md#what-recovery-does)
    - Limits ([in What recovery does](architecture/driver-framework.md#what-recovery-does))
  - [Faults in kernel-mode code: when they can be survived](architecture/driver-framework.md#faults-in-kernel-mode-code-when-they-can-be-survived)
  - [Tests](architecture/driver-framework.md#tests)
- [Boot flow](architecture/driver-framework.md#boot-flow)
- [Control](architecture/driver-framework.md#control)
  - [Kernel options and the boot menu](architecture/driver-framework.md#kernel-options-and-the-boot-menu)
    - Last known good ([in Kernel options and the boot menu](architecture/driver-framework.md#kernel-options-and-the-boot-menu))
  - [Commands and the Control Panel](architecture/driver-framework.md#commands-and-the-control-panel)
  - [Security](architecture/driver-framework.md#security)
- [User-mode drivers (later phase)](architecture/driver-framework.md#user-mode-drivers-later-phase)
- [Power management](architecture/driver-framework.md#power-management)
- [Tests](architecture/driver-framework.md#tests-1)
- [Migration plan](architecture/driver-framework.md#migration-plan)
- [Open questions](architecture/driver-framework.md#open-questions)

### [File system creation](architecture/file-system-creation.md)

libformatting and mkfs: ext4, FAT12/16/32 and exFAT made in the system, block targets, identifiers, resize bounds, tests

- [libformatting](architecture/file-system-creation.md#libformatting)
  - [ext4](architecture/file-system-creation.md#ext4)
  - [FAT](architecture/file-system-creation.md#fat)
  - [exFAT](architecture/file-system-creation.md#exfat)
  - [Resize bounds](architecture/file-system-creation.md#resize-bounds)
- [mkfs](architecture/file-system-creation.md#mkfs)
- [Tests](architecture/file-system-creation.md#tests)

### [Firmware variables](architecture/firmware-variables.md)

UEFI runtime services after boot (1:1 address space, serialized calls), CallFirmwareVariable, Sys.FirmwareVariables, Sys.LoadOptions, bootentries

- [Runtime services after boot](architecture/firmware-variables.md#runtime-services-after-boot)
- [CallFirmwareVariable](architecture/firmware-variables.md#callfirmwarevariable)
- [Userland](architecture/firmware-variables.md#userland)
- [bootentries](architecture/firmware-variables.md#bootentries)
- [Tests](architecture/firmware-variables.md#tests)

### [Game controllers](architecture/game-controllers.md)

/dev/gamepads (per-open event queues, descriptions, state, rumble, lights), the USB drivers for HID pads, Xbox 360, Xbox One/Series (GIP), DualShock 3/4 and DualSense, virtual controllers for tests, Sys.Gamepads and the gamepads command, gamepads.h, SDL 3's, GLFW's and RetroArch's drivers

- [/dev/gamepads](architecture/game-controllers.md#devgamepads)
  - Slots ([in /dev/gamepads](architecture/game-controllers.md#devgamepads))
  - Description ([in /dev/gamepads](architecture/game-controllers.md#devgamepads))
  - The standard layout ([in /dev/gamepads](architecture/game-controllers.md#devgamepads))
  - Events ([in /dev/gamepads](architecture/game-controllers.md#devgamepads))
  - State ([in /dev/gamepads](architecture/game-controllers.md#devgamepads))
  - Rumble and lights ([in /dev/gamepads](architecture/game-controllers.md#devgamepads))
- [The drivers](architecture/game-controllers.md#the-drivers)
  - Virtual controllers ([in The drivers](architecture/game-controllers.md#the-drivers))
- [Userland and C](architecture/game-controllers.md#userland-and-c)
- [The libraries' drivers](architecture/game-controllers.md#the-libraries-drivers)
  - SDL 3 ([in The libraries' drivers](architecture/game-controllers.md#the-libraries-drivers))
  - GLFW ([in The libraries' drivers](architecture/game-controllers.md#the-libraries-drivers))
  - RetroArch ([in The libraries' drivers](architecture/game-controllers.md#the-libraries-drivers))
  - Java ([in The libraries' drivers](architecture/game-controllers.md#the-libraries-drivers))
- [Not yet](architecture/game-controllers.md#not-yet)

### [Games](architecture/games.md)

The games in Programs > Games: libcards (vector cards, card backs, the felt table), Solitaire, Blackjack, Checkers, and the arcade games Shardfield and Stackwell with the library support they added

- [Arcade games](architecture/games.md#arcade-games)
  - Shardfield ([in Arcade games](architecture/games.md#arcade-games))
  - Frame and input ([in Arcade games](architecture/games.md#arcade-games))
  - Sounds ([in Arcade games](architecture/games.md#arcade-games))
  - Scores ([in Arcade games](architecture/games.md#arcade-games))
  - Menus ([in Arcade games](architecture/games.md#arcade-games))
  - [Shardfield](architecture/games.md#shardfield)
  - [Stackwell](architecture/games.md#stackwell)
- [libcards](architecture/games.md#libcards)
- [Solitaire](architecture/games.md#solitaire)
- [Blackjack](architecture/games.md#blackjack)
- [Checkers](architecture/games.md#checkers)
- [Testing](architecture/games.md#testing)

### [Intel Wi-Fi commands](architecture/intel-wireless-commands.md)

every host command, notification and answer of the Intel driver, checked against iwlwifi for the AX210's firmware 89

- [Intel Wi-Fi command audit](architecture/intel-wireless-commands.md#intel-wi-fi-command-audit)
  - Sent commands ([in Intel Wi-Fi command audit](architecture/intel-wireless-commands.md#intel-wi-fi-command-audit))
  - Notifications and answers read ([in Intel Wi-Fi command audit](architecture/intel-wireless-commands.md#intel-wi-fi-command-audit))
  - What the audit fixed ([in Intel Wi-Fi command audit](architecture/intel-wireless-commands.md#intel-wi-fi-command-audit))
  - Not verified, or not done ([in Intel Wi-Fi command audit](architecture/intel-wireless-commands.md#intel-wi-fi-command-audit))
- [The MLD join sequence (LINK_CONFIG)](architecture/intel-wireless-commands.md#the-mld-join-sequence-link_config)
- [The MLD leave sequence (teardown)](architecture/intel-wireless-commands.md#the-mld-leave-sequence-teardown)
  - [The refused command 0xAC](architecture/intel-wireless-commands.md#the-refused-command-0xac)
- [Station command values](architecture/intel-wireless-commands.md#station-command-values)
  - [When each command is sent](architecture/intel-wireless-commands.md#when-each-command-is-sent)
  - [TLC_MNG_CONFIG (v4; v3 the same values)](architecture/intel-wireless-commands.md#tlc_mng_config-v4-v3-the-same-values)
  - [STA_CONFIG](architecture/intel-wireless-commands.md#sta_config)
  - [MAC_CONFIG (v2)](architecture/intel-wireless-commands.md#mac_config-v2)
  - [LINK_CONFIG](architecture/intel-wireless-commands.md#link_config)
  - [MAC_PM_POWER_TABLE (v1, the 40-byte iwl_mac_power_cmd_v2)](architecture/intel-wireless-commands.md#mac_pm_power_table-v1-the-40-byte-iwl_mac_power_cmd_v2)
  - [Other commands](architecture/intel-wireless-commands.md#other-commands)
- [Device commands and notifications](architecture/intel-wireless-commands.md#device-commands-and-notifications)
  - [Bring-up order (iwl_mvm_up, unified image)](architecture/intel-wireless-commands.md#bring-up-order-iwl_mvm_up-unified-image)
  - [Connection](architecture/intel-wireless-commands.md#connection)
    - AP_TX_POWER_CONSTRAINTS_CMD ([in Connection](architecture/intel-wireless-commands.md#connection))
  - [Notifications acted on](architecture/intel-wireless-commands.md#notifications-acted-on)
- [Scan values (SCAN_REQ_UMAC v17)](architecture/intel-wireless-commands.md#scan-values-scan_req_umac-v17)
  - Not done ([in Scan values (SCAN_REQ_UMAC v17)](architecture/intel-wireless-commands.md#scan-values-scan_req_umac-v17))

### [Java games: GLFW, OpenAL, LWJGL and the Minecraft launcher](architecture/java-games.md)

The native side of Java games (Minecraft: Java Edition): GLFW's FreePascalOS platform, SDL 3's video and audio drivers, the Vulkan loader's window surfaces, OpenAL Soft's system sound backend, libffi's static trampolines, FreeType, shaderc and SPIRV-Cross, LWJGL 3.4.1's and 3.4.3's native libraries, the Minecraft launcher, and their tests

- [What a Java game needs from the system](architecture/java-games.md#what-a-java-game-needs-from-the-system)
- [GLFW's platform](architecture/java-games.md#glfws-platform)
  - The port ([in GLFW's platform](architecture/java-games.md#glfws-platform))
  - Swap intervals ([in GLFW's platform](architecture/java-games.md#glfws-platform))
  - glfwtest ([in GLFW's platform](architecture/java-games.md#glfws-platform))
- [OpenAL Soft's backend](architecture/java-games.md#openal-softs-backend)
  - The port ([in OpenAL Soft's backend](architecture/java-games.md#openal-softs-backend))
  - altest ([in OpenAL Soft's backend](architecture/java-games.md#openal-softs-backend))
- [SDL 3's drivers](architecture/java-games.md#sdl-3s-drivers)
  - The port ([in SDL 3's drivers](architecture/java-games.md#sdl-3s-drivers))
  - Video ([in SDL 3's drivers](architecture/java-games.md#sdl-3s-drivers))
  - Audio ([in SDL 3's drivers](architecture/java-games.md#sdl-3s-drivers))
  - sdltest ([in SDL 3's drivers](architecture/java-games.md#sdl-3s-drivers))
- [The Vulkan loader](architecture/java-games.md#the-vulkan-loader)
  - The port ([in The Vulkan loader](architecture/java-games.md#the-vulkan-loader))
- [shaderc and SPIRV-Cross](architecture/java-games.md#shaderc-and-spirv-cross)
- [libffi and FreeType](architecture/java-games.md#libffi-and-freetype)
  - libffi ([in libffi and FreeType](architecture/java-games.md#libffi-and-freetype))
  - FreeType ([in libffi and FreeType](architecture/java-games.md#libffi-and-freetype))
- [LWJGL's native libraries](architecture/java-games.md#lwjgls-native-libraries)
  - The port ([in LWJGL's native libraries](architecture/java-games.md#lwjgls-native-libraries))
  - LWJGL 3.4.3 ([in LWJGL's native libraries](architecture/java-games.md#lwjgls-native-libraries))
  - lwjgltest ([in LWJGL's native libraries](architecture/java-games.md#lwjgls-native-libraries))
- [The Minecraft launcher](architecture/java-games.md#the-minecraft-launcher)
  - mclauncher ([in The Minecraft launcher](architecture/java-games.md#the-minecraft-launcher))
  - Signing in ([in The Minecraft launcher](architecture/java-games.md#the-minecraft-launcher))
  - Getting a version ready ([in The Minecraft launcher](architecture/java-games.md#the-minecraft-launcher))
  - Starting the game ([in The Minecraft launcher](architecture/java-games.md#the-minecraft-launcher))
  - The window ([in The Minecraft launcher](architecture/java-games.md#the-minecraft-launcher))
  - Tests ([in The Minecraft launcher](architecture/java-games.md#the-minecraft-launcher))
- [The guest test](architecture/java-games.md#the-guest-test)

### [OpenJDK](architecture/openjdk.md)

what a Java VM asks of the system, the audit against the kernel and C library, the OpenJDK port

- [OpenJDK on FreePascalOS](architecture/openjdk.md#openjdk-on-freepascalos)
  - [What a Java VM asks of the system](architecture/openjdk.md#what-a-java-vm-asks-of-the-system)
  - [The audit, and what was done](architecture/openjdk.md#the-audit-and-what-was-done)
  - [Porting OpenJDK](architecture/openjdk.md#porting-openjdk)
    - HotSpot ([in Porting OpenJDK](architecture/openjdk.md#porting-openjdk))
    - The class library takes Linux's sources ([in Porting OpenJDK](architecture/openjdk.md#porting-openjdk))
    - What the JDK found missing, added to the system ([in Porting OpenJDK](architecture/openjdk.md#porting-openjdk))
    - Verification ([in Porting OpenJDK](architecture/openjdk.md#porting-openjdk))

### [RetroArch](architecture/retroarch.md)

The RetroArch port (1.22.2): its FreePascalOS drivers (EGL and Vulkan context drivers on display server windows, keyboard and mouse input, the /dev/gamepads joypad driver, /dev/audio, the frontend's folders), the assets shipped, libOpenGL from Mesa, the test core and make retroarch-test

- [The port](architecture/retroarch.md#the-port)
  - Desktop OpenGL's library ([in The port](architecture/retroarch.md#the-port))
- [The drivers](architecture/retroarch.md#the-drivers)
  - Folders ([in The drivers](architecture/retroarch.md#the-drivers))
- [The test core](architecture/retroarch.md#the-test-core)
- [Not there yet](architecture/retroarch.md#not-there-yet)

### [Touchpads](architecture/touchpad.md)

laptop touchpads on I2C: ACPI GpioInt/I2cSerialBus resources, the AMD and Intel GPIO controllers, DesignWare I2C masters (AMD ACPI ones, Intel LPSS PCI ones and their ACPI companions), HID over I2C, precision touchpad reports into touch frames (Abi.Touchpads.inc), the display server's gesture engine (taps, clicks, scrolling, pinch, swipes, palms), the touchpad settings and their Control Panel page

- [Connections in ACPI](architecture/touchpad.md#connections-in-acpi)
  - Connection resources ([in Connections in ACPI](architecture/touchpad.md#connections-in-acpi))
  - Controllers by path ([in Connections in ACPI](architecture/touchpad.md#connections-in-acpi))
  - Device functions ([in Connections in ACPI](architecture/touchpad.md#connections-in-acpi))
- [AMD GPIO](architecture/touchpad.md#amd-gpio)
  - Connecting a pin ([in AMD GPIO](architecture/touchpad.md#amd-gpio))
  - The interrupt ([in AMD GPIO](architecture/touchpad.md#amd-gpio))
- [Intel GPIO](architecture/touchpad.md#intel-gpio)
  - Communities and groups ([in Intel GPIO](architecture/touchpad.md#intel-gpio))
  - ACPI numbers ([in Intel GPIO](architecture/touchpad.md#intel-gpio))
  - Binding ([in Intel GPIO](architecture/touchpad.md#intel-gpio))
  - Connecting a pad ([in Intel GPIO](architecture/touchpad.md#intel-gpio))
  - The interrupt ([in Intel GPIO](architecture/touchpad.md#intel-gpio))
- [DesignWare I2C](architecture/touchpad.md#designware-i2c)
  - Set up when first used ([in DesignWare I2C](architecture/touchpad.md#designware-i2c))
  - Timing ([in DesignWare I2C](architecture/touchpad.md#designware-i2c))
  - Intel LPSS ([in DesignWare I2C](architecture/touchpad.md#designware-i2c))
  - A transfer ([in DesignWare I2C](architecture/touchpad.md#designware-i2c))
  - Waiting ([in DesignWare I2C](architecture/touchpad.md#designware-i2c))
  - The controller's interrupt ([in DesignWare I2C](architecture/touchpad.md#designware-i2c))
  - Statistics ([in DesignWare I2C](architecture/touchpad.md#designware-i2c))
- [HID over I2C](architecture/touchpad.md#hid-over-i2c)
  - The device's thread ([in HID over I2C](architecture/touchpad.md#hid-over-i2c))
  - Attention ([in HID over I2C](architecture/touchpad.md#hid-over-i2c))
  - How it keeps up ([in HID over I2C](architecture/touchpad.md#hid-over-i2c))
  - Commands ([in HID over I2C](architecture/touchpad.md#hid-over-i2c))
  - What the device is ([in HID over I2C](architecture/touchpad.md#hid-over-i2c))
  - Switching it on ([in HID over I2C](architecture/touchpad.md#hid-over-i2c))
  - Frames ([in HID over I2C](architecture/touchpad.md#hid-over-i2c))
  - Logging ([in HID over I2C](architecture/touchpad.md#hid-over-i2c))
- [Touch events](architecture/touchpad.md#touch-events)
- [The gesture engine](architecture/touchpad.md#the-gesture-engine)
- [Settings](architecture/touchpad.md#settings)
- [Testing](architecture/touchpad.md#testing)

### [Versions](architecture/versions.md)

- [How the number moves](architecture/versions.md#how-the-number-moves)
- [Milestones](architecture/versions.md#milestones)

### [Intel Wi-Fi data path audit](architecture/wireless-intel-audit.md)

the Intel driver's data path and the 802.11 layer's receive checks compared line by line with Linux 7.3's iwlwifi and mac80211, with what was fixed and what is left

- [Scope and method](architecture/wireless-intel-audit.md#scope-and-method)
  - fixed ([in Scope and method](architecture/wireless-intel-audit.md#scope-and-method))
  - different ([in Scope and method](architecture/wireless-intel-audit.md#scope-and-method))
- [Transport: receive (pcie/gen1_2/rx.c)](architecture/wireless-intel-audit.md#transport-receive-pciegen1_2rxc)
- [Transport: transmit (pcie/gen1_2/tx-gen2.c, tx.c)](architecture/wireless-intel-audit.md#transport-transmit-pciegen1_2tx-gen2c-txc)
- [Receive: one MPDU (mvm/rxmq.c iwl_mvm_rx_mpdu_mq, 2095)](architecture/wireless-intel-audit.md#receive-one-mpdu-mvmrxmqc-iwl_mvm_rx_mpdu_mq-2095)
- [Reorder buffer and block ack (rxmq.c, sta.c)](architecture/wireless-intel-audit.md#reorder-buffer-and-block-ack-rxmqc-stac)
- [Transmit: parameters (mvm/tx.c)](architecture/wireless-intel-audit.md#transmit-parameters-mvmtxc)
- [Transmit: status (mvm/tx.c)](architecture/wireless-intel-audit.md#transmit-status-mvmtxc)
- [Keys (mvm/mld-key.c, mac80211.c)](architecture/wireless-intel-audit.md#keys-mvmmld-keyc-mac80211c)
- [Multicast filter (mvm/mac80211.c)](architecture/wireless-intel-audit.md#multicast-filter-mvmmac80211c)
- [Notifications (mvm/ops.c handler table, 318-470; iwl_mvm_rx_mq, 1796)](architecture/wireless-intel-audit.md#notifications-mvmopsc-handler-table-318-470-iwl_mvm_rx_mq-1796)
- [The 802.11 layer (mac80211/rx.c, wpa.c)](architecture/wireless-intel-audit.md#the-80211-layer-mac80211rxc-wpac)
- [Totals](architecture/wireless-intel-audit.md#totals)
- [Bugs fixed](architecture/wireless-intel-audit.md#bugs-fixed)

<!-- index:end -->
