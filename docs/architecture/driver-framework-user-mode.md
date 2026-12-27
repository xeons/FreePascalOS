# Driver framework: user-mode drivers (DRAFT design)

<!-- summary: DRAFT: which drivers run in user mode, driver hosts, device grants (registers, ports, configuration space, interrupts, DMA through the IOMMU, bus grants), the relay, request rings, restart, performance budget, checking mode, packaging, migration -->

Status: **DRAFT. A design under discussion; stage U0 (kernel
groundwork), stage U1 (USB interface grants, the driver index,
qmk-backlight and gamepad-vendor in user mode) and stage U2 (stream
pools, isochronous transfers and alternate settings through rings, the
camera class relay, usb-video in user mode) are built, see
[U0 as built](driver-framework-user-mode-u0.md),
[U1 as built](driver-framework-user-mode-u1.md) and
[U2 as built](driver-framework-user-mode-u2.md), with the corrections
they made to this design. The rest is not decided yet.** This is a part of the
[driver framework](driver-framework.md) design. The main note's "User-mode drivers" section is its summary. The
other parts are the [class survey](driver-framework-classes.md), the
[comparison with other systems](driver-framework-comparison.md) and the
[Device Manager](driver-framework-device-manager.md).

Words used here that the main note defines: device node, function and
filter driver, the device manager, the resource ledger, rundown,
fencing, the recovery ladder, health reporters, the kernel programming
interface (KPI), modules (`.fmod`).

## Why user mode at all

The main note's recovery design can survive many faults of a
kernel-mode driver, but not all: a driver that writes through a wild
pointer, faults with a spin lock held, or corrupts the pool still takes
the kernel down ("Faults in kernel-mode code: when they can be
survived"). A process is the only boundary the processor enforces for
everything a driver can do wrong with the CPU, and the IOMMU the only
one for what its device can do wrong with DMA. So:

- **Recoverable** becomes unconditional: whatever the driver did, the
  kernel's state is intact, the process is ended and the device reset.
- **Testable:** a user-mode driver is an ordinary program. The debugger
  (docs/architecture/process-control.md, "Process control"), crash
  reports with back traces, the page heap (`HEAP_CHECKS=pages`,
  docs/architecture/diagnostics.md) and the host-side fuzzers all work
  on it unchanged. The same driver units can be run on the build
  machine against recorded device traffic (see "Record and replay").
- **A stable interface:** the boundary is a message protocol, so it can
  be versioned. Kernel modules match one kernel build (main note,
  "Interface stability"); user-mode drivers need not. That is what lets
  ports and packages carry drivers (printer and scanner back ends, a
  fingerprint library) that the kernel tree does not build.
- **Full runtime:** user-mode drivers are userland code, so they use
  AnsiString, classes and SysUtils like the rest of userland; the PChar
  discipline applies only at kernel calls.

What it costs: a process switch per interrupt and per request batch
(see "Performance budget"), a second code path for every bus, and the
IOMMU work that DMA devices need. User mode is therefore the default
only where those costs don't matter.

## Which drivers run in user mode

### The rule

A driver stays in **kernel mode** if any of these holds:

1. **It is needed before services run.** The boot set (storage, xHCI,
   hubs, USB storage, the boot keyboard), the console, and anything the
   debug shell or the boot menu needs. A user-mode driver needs the
   system volume, the service manager and the driver service.
2. **Other kernel drivers sit on top of it.** Bus and controller
   drivers (PCI, xHCI, I2C and GPIO controllers, the embedded
   controller, USB4) and everything the suspend sequence needs after
   programs are frozen. Rule: **a kernel-mode driver's node never has a
   user-mode driver's node as an ancestor.** User-mode drivers are
   leaves of the device tree, or have only user-mode drivers below
   them.
3. **Its framework's hot path runs at raised level in the kernel** and
   crossing to a process per operation would break its budget: the
   network receive path, display page flips and vertical blank
   handling, GPU command submission and memory management.
4. **The device answers faster than a process switch.** As a working
   number: a device latency under about 50 µs per operation, or more
   than about 50,000 operations a second that can't be batched (NVMe,
   fast Ethernet, Wi-Fi data).

Everything else defaults to **user mode**, and the more of these hold,
the stronger the case:

- the device is external and untrusted (anything on a USB port) and the
  driver parses data the device controls (descriptors, HID reports,
  video payload headers, printer status);
- the driver is large or vendor-specific and little tested (lighting,
  fingerprint, vendor gamepad protocols);
- the framework above it is itself in user mode (printing, scanning,
  smart cards, fingerprint enrolment, firmware updates);
- Linux drives the device from user space too (libfprint, SANE, CUPS
  back ends, CCID, OpenRGB, fwupd plugins), so there is no kernel
  driver to keep parity with, only a user-space one.

### By class

"Kernel" means kernel mode stays the default; "user" that the design
puts the driver in a driver host. The rows the design first left
"later" (kernel mode, a candidate once the earlier phases had proved
the cost) were decided at U6 with measurements, and say so.

| Class | Default | Why |
|---|---|---|
| PCI core, ACPI, device tree, interrupt controllers, IOMMU, timers | kernel (core) | everything depends on them |
| xHCI and other USB host controllers, hubs | kernel | boot set; every USB driver sits on them |
| NVMe, AHCI, SD/eMMC hosts, virtio-blk, USB mass storage | kernel | boot set; NVMe by latency |
| Boot keyboard and mouse (USB HID boot devices, PS/2), I2C-HID touchpad | kernel | boot menu, debug shell, console; touchpad sits on kernel I2C and is needed at the login screen even if the driver service is down |
| GPU and display (Intel, AMD, virtio-gpu), backlight | kernel | page flip and submission budgets; the user-mode half already exists (Mesa) |
| Ethernet, Wi-Fi, virtio-net | kernel | receive path budget; network boot |
| Bluetooth transport and HCI, L2CAP | kernel | sound and input paths; see "Bluetooth profiles" below |
| HD Audio, ACP, HDMI audio | kernel (decided at U6) | sound period deadlines; the mixer and the display drivers are kernel ([U6](driver-framework-user-mode-u6.md)) |
| Embedded controller, platform (PMC), GPIO, I2C controllers, USB4, Type-C port control | kernel | under other kernel drivers; in the suspend path |
| TPM, hardware random numbers, RTC, watchdog | kernel | used by the kernel itself (measured boot later, entropy, the clock, panic reboot) |
| **USB HID gadgets and vendor HID protocols** (lighting such as the QMK/VIA keyboard backlight, macropads, vendor gamepads: Xbox GIP, DualSense, Switch Pro; sensor hubs) | **user** | untrusted parsing, vendor-specific code, 1 kHz at most |
| **USB cameras (UVC)** | **user** | parses device-controlled payloads; 30 to 60 frames a second |
| **Printers** (USB printer class, IPP over USB) and **scanners** | **user** | the frameworks are user-mode ports (CUPS, SANE) |
| **Fingerprint readers** (the Framework's Goodix) | **user** | no Linux kernel driver exists; libfprint drives it over USB |
| **Smart card readers (CCID)**, **NFC** | **user** | as on Linux (pcsc-lite's CCID driver; neard) |
| **USB serial adapters** (CDC ACM, FTDI, CP210x, CH34x) | **user** | low rate; many quirky chips |
| USB network dongles and phone tethering (CDC ECM/NCM, RNDIS) | kernel (decided at U6) | the user-mode bulk path measured below a gigabit dongle, and received frames would cross twice; network boot over a dongle ([U6](driver-framework-user-mode-u6.md)) |
| **WWAN modems** (MBIM/QMI control) | **user** | control protocols are user space on Linux too (ModemManager); the data path is a network adapter published through the relay |
| **Firmware update** (capsule staging aside), device flashing tools | **user** | rare, risky, vendor-specific |
| **Sensors** (ambient light, accelerometer, lid angle through HID sensor hubs) | **user** | a few samples a second |
| **Card readers** (Realtek RTS5261 and relatives) | **user** (U5: `rtsx-pci`) | not on the boot path; needs PCI grants with DMA |
| USB audio | kernel (decided at U6) | the budget measured and met (99.9th percentile under 0.5 ms against 5 ms periods), but the periods go from the kernel's mixer to the kernel's xHCI driver: a host between them buys little ([U6](driver-framework-user-mode-u6.md)) |
| HD Audio, ACP | kernel (decided at U6) | as USB audio; HDMI audio is tied to the display drivers ([U6](driver-framework-user-mode-u6.md)) |
| **Bluetooth profiles** (SDP, AVDTP and A2DP setup, AVRCP, the HFP and HSP AT layer, GATT, HOGP) | **user** (the Bluetooth service, 2026-12-26) | they parse bytes a remote device chose, as BlueZ's bluetoothd does on Linux; the parts with deadlines or needed without the service stay kernel: RFCOMM, SCO voice links, the A2DP media stream and its SBC encoder, classic HID (hidp); see below |

**Bluetooth profiles.** Today the whole stack is in the kernel
(`kernel/bluetooth`: HCI, L2CAP, pairing, SDP, RFCOMM, the hands-free
gateway, A2DP with its SBC encoder, GATT, HID) and the user-mode
Bluetooth service holds only policy and bonds
(docs/architecture/bluetooth.md, "The Bluetooth service and its
clients"). Linux draws the line lower: HCI, L2CAP, SCO, RFCOMM and
pairing in the kernel (`net/bluetooth/`), and SDP, A2DP, HFP, GATT
profiles and HID over GATT in the BlueZ daemon. Everything above L2CAP
parses bytes a remote device chose, so it is a good candidate for a
process. Proposal: keep the transport, HCI, L2CAP, pairing and voice
links in the kernel; move the profiles into the Bluetooth service as
an L2CAP client (a new L2CAP channel device), in the last migration
phase. Open question 7. Decided at U6
([U6 as built](driver-framework-user-mode-u6.md)) to keep the stack
whole, then reversed (2026-12-26, the user's decision) with the split
Linux and BlueZ have, which answers both of U6's reasons:

- **In the kernel** (as `net/bluetooth`): HCI and the transports,
  L2CAP (with LE credit based channels), SMP pairing and the keys,
  SCO voice links, RFCOMM, classic HID (`hidp`: a bonded keyboard
  reconnects and types at boot with the service down, its report
  descriptor given by the service once and kept), and the A2DP media
  stream with its SBC encoder fed by the mixer: AVDTP is negotiated in
  the service, which hands the media channel to the kernel with the
  configuration, so no audio period crosses into a process. The voice
  link likewise: the service's AT side binds it, the samples stay in
  the kernel.
- **In the Bluetooth service** (as bluetoothd): SDP client and server,
  AVDTP signalling and A2DP setup, AVRCP, the HFP and HSP AT layer,
  the GATT client, the battery service and HOGP (a user-mode HID device,
  `/dev/uhid` as Linux's uhid, parsed by the kernel's HID core).
- **Between them**: `/dev/l2cap` and `/dev/rfcomm` (as Linux's L2CAP
  and RFCOMM sockets), `/dev/uhid`, the A2DP hand-off, and the voice
  binding; channels the service keeps survive its restart, so classic
  HID stays connected and a playing stream goes on while it restarts
  ([bluetooth.md](bluetooth.md), "Profiles in the service").

An LE keyboard or mouse (HOGP) needs the service, as on Linux; the
service starts before the login (the service manager's `after`).

### Dual-mode drivers

A driver whose only contact with hardware is a **bus client interface**
(USB transfers, HID reports, I2C transfers, GPIO lines) can be built
either as a kernel module or as a user-mode driver from the same units,
because `libdriver` (below) offers those bus client units under the
same names and signatures as the KPI. The rules for a dual-mode driver:

- it uses only the bus client units and the class publishing units
  (camera, input, gamepad, lights, sensors, serial), not the wider KPI;
- it keeps to the kernel's coding subset (records and routines, PChar,
  no managed strings in interfaces), since that subset compiles in both
  worlds;
- it follows the interrupt-level rules even though in user mode every
  callback runs at passive level, so the same code is correct in the
  kernel.

Dual mode is how the existing USB class drivers move without being
rewritten, how a driver can be pulled back into the kernel if the
budget fails on some machine, and what `driver.mode=NAME:kernel`
selects for debugging. A driver written only for user mode (with
classes and AnsiString) is simply not dual-mode, and says so in its
manifest.

## Pieces

```
 clients (programs, services)                       driver host (process)
   │  /dev/camera0, /dev/gamepads, ports            ┌───────────────────────┐
   ▼                                                │ driver library (.so)  │
 ┌───────────────── kernel ──────────────────────┐  │ libdriver:            │
 │ class frameworks (camera, input, sound, ...)  │  │  dispatcher thread    │
 │        ▲ publishes class devices              │  │  grants, rings        │
 │ ┌──────┴───────┐   control channel            │  └──▲────────▲───────▲───┘
 │ │ device relay │◄─────────────────────────────┼─────┘        │       │
 │ │ (function    │   request rings (shared      │   interrupt  │       │
 │ │  driver of   │◄──sections + events)─────────┼──────────────┘       │
 │ │  the node)   │                              │   mapped registers,  │
 │ └──────┬───────┘                              │   DMA sections ──────┘
 │        ▼ bus client calls                     │
 │ bus driver (xHCI, I2C, PCI core) ── IOMMU     │   driver service (process)
 │ device manager ◄──────────── port "drivers" ──┼── starts hosts, policy,
 └───────────────────────────────────────────────┘   packages, Device Manager
```

- The **device relay** is the kernel's function driver for every node
  bound to a user-mode driver. It is the only kernel code that talks to
  driver hosts. It owns the node's resources in the ledger, publishes
  class devices to the frameworks on the driver's behalf, checks every
  message, and carries out fencing and reset when the host fails.
  (Windows calls its equivalent the reflector; ours is named for what
  it does.)
- A **driver host** is a process (`/bin/driverhost`) that loads one or
  more driver libraries and runs them.
- A **device grant** is the handle through which a host reaches one
  device and nothing else.
- The **driver service** (`driverservice`, a service like the others
  under `/etc/services`) starts and ends hosts when the kernel asks,
  keeps policy (which driver, which mode, which host group), installs
  and indexes driver packages, and answers the `drivers` command and
  the Device Manager for everything that is policy rather than kernel
  state. It holds no state the kernel doesn't also have: if it is
  restarted, the hosts and their devices keep running, and it reads the
  current state back from the device manager.
- **libdriver** is the userland library a driver links against.

What the kernel must gain for this (none of it exists today):

| Addition | Used for |
|---|---|
| Channel ends held by the kernel (today both ends of a channel belong to processes, `Processes.Channels`) | the control channel between relay and host |
| Grant objects in the handle table, bound to one process | device access |
| Interrupt objects: a waitable handle signalled from a deferred call | interrupts as events |
| DMA grants on DMA remapping (the remapping itself exists: docs/architecture/iommu.md; a host's device needs a domain of its own that the grant maps the host's pinned pages into) | DMA isolation |
| Pinning the pages of a section for a device, with the ledger as owner | zero-copy buffers |
| A process creation call that makes a restricted driver host | the sandbox |

## Driver hosts

### Grouping

Other systems chose differently. Windows pools user-mode drivers into
shared host processes unless a driver asks for its own; Fuchsia gives
each driver its own host unless its manifest asks to be colocated with
its parent; MINIX 3 and QNX run one process per driver. The trade is
memory and start-up time against how much one crash takes with it.

Ours:

- **Default: one host per device.** Two cameras are two hosts. A crash
  or a restart touches exactly one device, and the IOMMU domain, the
  sandbox and the memory limit are per device. A consumer machine has
  on the order of five to fifteen devices driven from user mode, so the
  cost is a few megabytes each.
- **`host = "per-driver"`** in the manifest: one host for all devices
  of this driver, for drivers whose devices cooperate (two halves of a
  split keyboard, a hub of lighting zones). A crash restarts all of
  them.
- **`host = "shared:NAME"`**: several small, trusted, project-built
  drivers in one host (for instance `shared:lighting`). Only allowed
  for drivers whose grants are all bus grants (no register memory, no
  DMA), and never across IOMMU groups.
- **Composite devices:** the drivers of one composite node's parts run
  in one host when the manifest of the composite says so (a camera
  sensor with its lens motor and privacy LED).

The driver service decides from the manifest and from settings
(`Drivers/NAME/Host`), so a suspect driver can be moved into a host of
its own without rebuilding it.

### What a host may do

A host is created by a dedicated call that only the driver service's
process may make. The process it makes:

- runs as the user `driver`, not root, with no supplementary groups;
- has no handles except its standard error (to the log service, System
  channel, with the driver's name as source), the control channel, and
  what arrives later over that channel;
- is restricted from port connections (the existing restriction,
  docs/architecture/processes.md, "The object namespace") except to
  the ports its manifest names (a printer back end may name the
  printing service's port);
- can't open files: its root is an empty directory. Firmware files and
  its own settings arrive as handles (see "Firmware files");
- can't create processes;
- sits in a job (`Processes.Jobs`) with a memory limit from the
  manifest (default 64 MiB), so a leak ends the host, not the machine;
- gets a scheduling class from the manifest: normal, or real-time for
  hosts with sound or input deadlines (docs/architecture/scheduling.md).

So a compromised USB camera driver can do what its grant allows (talk
to that camera and publish frames) and nothing else. It can't read
files, open sockets, or reach another device.

### Starting and ending

1. The device manager finds that the best match for a node is a
   user-mode driver (the index says so). It binds the **relay** to the
   node and sends "start a host for node N with driver D" to the driver
   service over the kernel's end of the port `drivers`.
2. The driver service picks or creates the host, per the grouping
   rules, and passes it the driver library (a file handle the kernel
   has checked the signature of, see "Packaging") and the control
   channel end for the node.
3. The host loads the library, answers the hello (protocol versions,
   the driver's name and version), and the relay sends `AddDevice` with
   the device grant.
4. Until the driver service exists (early boot, safe mode, or the
   service is down), nodes that want a user-mode driver wait, exactly
   as nodes wait for the system volume. They are listed as "waiting for
   the driver service". If a kernel-mode build of the same driver is
   installed (dual mode), the setting `Drivers/FallBackToKernel` lets
   the device manager use it after a timeout; off by default.
5. A host ends when its last device is removed, after a linger of 10 s
   (so a replug doesn't start a new process). The relay then closes the
   channel; a host that doesn't exit within 2 s is ended.

A host that fails to start (the library doesn't load, the hello doesn't
arrive within 5 s) counts as a failed start of the driver, under the
same limits as recovery.

## Device grants

A grant is a kernel object in the host's handle table. It names one
device node and carries the set of rights the manifest asked for and
the kernel agreed to. It can't be duplicated into another process or
inherited; passing it in a message fails. Operations on it are control
requests (`CallControlHandleWithData`), so no new system call family is
needed. Every resource obtained through a grant is recorded in the
node's ledger with the relay as owner, which is what makes cleanup
after a crash complete.

There is **no ambient authority**: a host has no other way to reach
hardware. No physical memory device, no port I/O privilege level, no
raw PCI configuration call. This is the model of Genode's platform
session and Fuchsia's resource handles, and of Linux's VFIO for the PCI
part.

### Describing the device

`GrantDescribe` returns the node's identifiers (the same strings the
matcher uses), its properties (from ACPI `_DSD`, the device tree, USB
descriptors and the bus), and its resource list: each register range,
port range, interrupt and DMA limit, with an index used by the calls
below. A driver never names a physical address.

### Register memory

`GrantMapMemory(Index, Offset, Length, Flags)` maps a memory resource
(a PCI BAR, an ACPI or device-tree memory range) into the host,
uncached or write-combining. The kernel:

- maps whole pages only. A resource smaller than a page that shares its
  page with another device's registers is not mappable; it is reached
  through `GrantReadMemory`/`GrantWriteMemory` calls instead (rare:
  some legacy ACPI devices);
- never maps the pages that hold a function's MSI-X table or pending
  bits, so a driver can't redirect its own interrupts (VFIO does the
  same);
- removes the mapping when the node is fenced, stopped or powered down
  to a state where the registers don't answer. A host that touches it
  afterwards faults and is treated as crashed. During a runtime power
  down the relay tells the driver first and waits for its answer.

### I/O ports

x86 port ranges are reached by calls: `GrantPortRead` and
`GrantPortWrite`, plus `GrantPortScript`, a short list of
read/write/wait steps run by the kernel in one call (for devices that
need a burst of port accesses, such as a Super I/O chip). The kernel
checks every access against the resource. A per-thread I/O permission
bitmap would be faster and is left out until something needs it:
consumer devices that still use ports are slow ones.

### PCI configuration space

Reads are allowed for the whole function. Writes go through the PCI
core, which applies a per-register policy:

| Register | Policy |
|---|---|
| Command: memory and I/O decode, bus master | set only by `GrantEnableDevice` / `GrantEnableDma`; cleared by the kernel when fencing |
| Command: interrupt disable | the kernel's (it uses it for the level-triggered protocol) |
| BARs, ROM address, bridge windows | read-only |
| Power management capability | the kernel's; drivers ask through the power calls |
| MSI and MSI-X capabilities | the kernel's |
| PCIe device control: maximum payload, read request size | the kernel's |
| PCIe: function-level reset bit | only through `GrantResetDevice` |
| Vendor-specific and device-specific capabilities, and ranges the manifest lists (`config-write = ["0x40-0x4F"]`) | allowed |
| Everything else | refused, logged once per register |

### Interrupts

`GrantConnectInterrupt(Index, Flags)` returns an **interrupt object**:
a handle a thread waits on with `CallWaitForHandles`, alone or with its
rings and channel. The kernel's part obeys the interrupt-level rules:
its handler does the minimum at device level and queues a deferred
call; the deferred call signals the object (events are never signalled
from the handler itself).

**Message interrupts (MSI, MSI-X)** are edge triggered. The handler
adds one to the object's count and queues the deferred call. A wait
returns the count since the last wait and clears it. Nothing needs
masking, and the driver can't lose an interrupt: one that arrives while
it is working sets the count again. One object per vector; a driver
with several queues asks for several.

**Level-triggered lines** (PCI INTx, most GPIO and ACPI interrupts)
keep firing until the device is quieted, which only the driver knows
how to do. The protocol:

1. The kernel's handler **masks the source** and queues the deferred
   call. For a PCI function this is the command register's interrupt
   disable bit, after checking the status register's interrupt bit to
   see the function really is asserting (so a shared line works); for a
   GPIO pin, the controller's per-pin mask; for an exclusive line, the
   interrupt controller's mask.
2. The driver's thread wakes, reads the device's status, clears the
   cause, and calls `GrantAcknowledgeInterrupt`.
3. The kernel unmasks. If the device still asserts, the cycle repeats.

A function on a **shared** INTx line that supports neither the
interrupt disable bit nor MSI can't be driven from user mode (masking
the line would starve its neighbours); it stays with a kernel driver.
This is VFIO's rule as well. QNX's `InterruptAttachEvent` and seL4's
notification-plus-acknowledge IRQ handlers are the same mask,
deliver, acknowledge design.

**Guards.** An interrupt not acknowledged within 2 s (while the host is
runnable) is a hang. A source that fires more than a class-set rate
(default 100,000 a second sustained for a second) with the driver
acknowledging each time is throttled by delaying the unmask, and
reported; with nothing acknowledged it is the existing interrupt storm
case (`Io.LineInterruptStorms`).

**Wake-up cost.** The object's signal carries the input or I/O
completion priority boost that `CompleteRequestWithBoost` gives today,
and a real-time host preempts at once. See "Performance budget".

### DMA

A device that does DMA can write anywhere its bus addresses reach. The
goal is that a user-mode driver's device can reach **only** the memory
its host was given for it.

**With an IOMMU** (AMD-Vi on the Framework, VT-d on the MSI; QEMU with
`-device intel-iommu` or `amd-iommu`):

- When a grant with the DMA right is made, the node's device is moved
  into a **DMA domain** of its own: a set of IOMMU page tables that
  starts empty. Until the driver maps something, the device's DMA
  faults (and the fault is reported as a device error).
- `GrantAllocateDma(Size, Flags)` returns a **DMA section**: a section
  handle the host maps like any section, whose pages the kernel has
  pinned and mapped in the domain, and the **device address** (IOVA) of
  it. Flags choose contiguous or not (the IOMMU makes any pages look
  contiguous to the device), and read-only for the device. Device
  addresses are allocated by the kernel, per domain, below the
  device's address limit (`TDmaAttributes.BusAddressLimit`) and
  respecting its boundary rule, and never overlap the interrupt message
  range.
- `GrantMapForDma(SectionHandle, Offset, Length, Flags)` pins and maps
  part of a section the host received from a client (a camera frame
  pool, a block transfer pool) and returns its device address:
  zero-copy, with the IOMMU limiting the device to those pages for as
  long as the mapping lives. `GrantUnmapDma` removes it and waits for
  the IOMMU's invalidation before the pages are unpinned.
- `GrantEnableDma` sets bus mastering. It fails until the domain
  exists.
- The driver never sees a physical address.

**IOMMU groups.** Isolation is only as fine as the hardware allows.
Functions that can reach each other without passing the IOMMU (behind
one bridge without access control services, functions of one
multifunction device without them, anything behind a conventional PCI
bridge) form one **group**, as in Linux (`drivers/iommu/iommu.c`,
`Documentation/ABI/testing/sysfs-kernel-iommu_groups`). All devices of
a group share one domain, so they must be driven by one host, or all
but one by kernel drivers that the project trusts. The device manager
computes groups at enumeration and refuses a binding that would split
one across hosts.

**Interrupt remapping** must be on for a device with the DMA right.
Otherwise a DMA write to the interrupt message address range forges
interrupts. The kernel already remaps where the IOMMU can
(`intremap=on`); a DMA grant turns it on for that device or is refused.

**Without an IOMMU** (the Raspberry Pi 5, QEMU's default machine, a PC
with it turned off in firmware, or `iommu=off`) the device can't be
confined. Choices, from the manifest and the setting
`Drivers/DmaWithoutIommu`:

- `refuse`: the user-mode driver is not used. A dual-mode driver runs
  in the kernel instead; otherwise the device has no driver, and Device
  Manager says why.
- `unconfined` (default for drivers signed by the project's key): the
  driver runs in user mode and gets the same calls. Device addresses
  are then bus addresses of pinned memory, translated with the node's
  DMA windows (`TranslateDmaAddress`), and memory the device can't
  reach is replaced by a **bounce buffer**: the kernel allocates
  reachable pages, and `GrantSyncDma(ToDevice|FromDevice)` copies
  around each transfer, as Linux's swiotlb does
  (`kernel/dma/swiotlb.c`). The process boundary still catches every
  CPU-side bug, which is most of them; a wrong address programmed into
  the device is not caught. Device Manager shows the device as "not
  DMA-isolated". Such a driver has kernel-equivalent power, so it must
  be signed with the project's key even when unsigned drivers are
  otherwise allowed.

**Order at teardown** (stop, crash, unplug), with or without IOMMU,
which the relay enforces because a dead host can't:

1. clear bus mastering, so the device stops starting new transfers;
2. with an IOMMU, switch the domain to a blocking one and flush;
3. reset the device (see "Failure and restart");
4. only then unpin and free DMA sections and clients' mapped pages.

Without step 3 completing, the pages are **not** freed: they stay
pinned and are counted as leaked until the device is reset or removed.
A device still writing into freed memory is the one failure isolation
can't repair afterwards.

Linux sources for this part: `drivers/vfio/pci/vfio_pci_core.c` and
`vfio_pci_intrs.c` (regions, interrupts as event descriptors, the
INTx mask protocol, resets), `drivers/iommu/iommufd/main.c` and
`Documentation/userspace-api/iommufd.rst` (address spaces and page
pinning from user space), `Documentation/driver-api/vfio.rst` (groups
and containers), `drivers/iommu/dma-iommu.c` (device address
allocation), `Documentation/core-api/swiotlb.rst`.

### Bus grants

Most user-mode drivers never touch registers. Their grant is for a
device on a bus the kernel drives, and its calls are the bus's client
interface with the checks moved into the kernel.

| Bus | The grant allows | The kernel refuses |
|---|---|---|
| **USB interface** | control transfers addressed to the interface or its endpoints, and standard requests to the device that don't change shared state; bulk, interrupt and isochronous transfers on the interface's endpoints; selecting an alternate setting; clearing a halt; reading every descriptor | `SET_CONFIGURATION` and `SET_ADDRESS`; transfers on other interfaces' endpoints; a port reset unless the grant covers every interface of the device (a whole-device grant) |
| **USB device** (whole) | the above for all interfaces, choosing the configuration, port reset, power requests (remote wake, link power management hints) | touching the hub or other devices |
| **HID device** (USB, I2C or Bluetooth below it; the kernel's transport driver stays) | the report descriptor, input reports as a stream, get and set of feature and output reports, idle and protocol requests | reports of top-level collections the grant doesn't cover (a keyboard's lighting interface is granted; its boot keyboard collection stays with the kernel driver) |
| **I2C device** | transfers (write, read, combined) and SMBus transactions to the device's address (one; U4); its interrupt as an interrupt object; its reset and power GPIO lines and power state through the power calls | other addresses; bus speed changes beyond the device's ACPI or device-tree setting |
| **SPI device** | transfers with its chip select, at up to its described speed and mode | other chip selects |
| **GPIO lines** | read, write and direction of the lines the node's resources list; edge or level interrupts as interrupt objects | other lines; pin function changes |
| **ACPI device** | evaluating the methods the manifest lists, under the device's own scope (`_DSM` with listed UUIDs, a named control method); notifications as events | any other path; `_PSx`, `_ON`, `_OFF` (power goes through the power calls); operation regions directly |
| **Serial port (UART)** | read, write, line settings, modem lines of one port (for Bluetooth or GNSS chips on a UART) | other ports |
| **SDIO function** | function registers and block transfers of one function | the card's other functions; host controller settings |
| **Embedded controller** | the host command numbers the manifest lists | every other command (flashing, battery cut-off) |

Transfers on bus grants go through the request rings described below,
in the other direction: the host submits, the kernel completes.
Buffers are in sections shared between host and kernel, which the
kernel's host controller driver uses directly for DMA, so a UVC frame
or a bulk transfer is not copied between them.

### Firmware files

A host can't open files. `GrantRequestFirmware(Name)` asks the relay,
which checks the name against the manifest's firmware list, reads the
file through the existing loader (`Io.Firmware`, with its wait for the
system volume) and returns a read-only section. Per-device persistent
settings (calibration, a paired dongle's key) are a small key-value
store kept by the driver service under
`/var/lib/drivers/NAME/DEVICE-ID`, reached through `GrantReadSetting`
and `GrantWriteSetting` (64 KiB a device).

### Raw access for applications

Not every program that talks to a device is a driver. Flashing tools,
SDR programs, scanner back ends ported from Linux and anything built on
libusb expect to open a USB device themselves (Linux's usbfs,
`drivers/usb/core/devio.c`; Windows' WinUSB; Haiku's USB Kit). The same
grant mechanism serves them, without a driver host:

- A USB interface with **no driver bound** can be opened by a program
  of the logged-in user through the driver service, which asks the
  user the first time ("Allow Scanner Utility to use Canon LiDE 300?")
  and remembers the answer per program and device identifier. Root
  needs no prompt.
- The program gets a USB interface grant with the same checks as a
  driver's. Closing the handle or ending the program releases the
  interface.
- Devices of classes the system drives itself (storage, HID keyboards
  and pointers, hubs, network, audio, video) are never offered this
  way, unless the user first unbinds the driver in Device Manager.
- The ports system carries a libusb back end over these calls, which
  is what SANE, libfprint, OpenOCD and similar ports need.

HID has the same thing for vendor collections (Linux's hidraw,
`drivers/hid/hidraw.c`), which is how the browser's device APIs would
be offered once they stop being on hold.

## The relay

The relay is one kernel driver with a part per class. For each class a
user-mode driver can serve, the relay registers an ordinary class
device with the kernel's framework and turns the framework's calls into
messages. Clients can't tell a relayed device from a kernel driver's:
same device files, same control requests, same ABI records.

| A driver publishes | Through | Clients see | Data path |
|---|---|---|---|
| a camera | `Io.Cameras` | `/dev/cameraN`, the camera ABI (docs/architecture/cameras.md) | frame buffers are sections shared by client, kernel and host; the host fills them, with no copy |
| input: keys, pointer, touch, pen, switches | `Io.InputEvents`, `Io.PointerDevices` | `/dev/events` | events in the request ring, batched per report |
| a gamepad | `Io.Gamepads` | `/dev/gamepads` (docs/architecture/game-controllers.md) | state and events through the ring; rumble and lights come down as requests |
| lights: keyboard backlight, RGB zones, indicator LEDs | `Io.KeyboardBacklight` and the lights class (class survey, "Keyboard backlight and RGB lighting") | the platform calls and the lights device | requests |
| sensors | the sensors class (class survey, "Sensors") | the sensors device | samples through the ring |
| a serial port | the serial port framework | `/dev/serialN` | bytes through a ring pair |
| a network adapter | `Io.NetworkAdapters` | an interface like any other | packet pools in shared sections, rings of descriptors, batched (see "Performance budget") |
| a block device | `Io.BlockDevice` | `/dev/diskN` | a transfer pool in a shared section |
| a sound device | `Io.AudioOutput`, `Io.AudioInput` | `/dev/audioN` | the mixer's ring is a shared section; period events |
| a HID device (a user-mode transport, or a rewritten report descriptor) | the HID core | whatever the HID drivers above make of it | reports through the ring. This is Linux's uhid (`drivers/hid/uhid.c`) |
| a printer, scanner, fingerprint reader, smart card reader, NFC adapter | **no kernel framework**: the class's user-mode service | the service's port | the host connects to the service's port (named in its manifest) and speaks the service's protocol; the relay still owns the node, its power and its restart |

In the last row the kernel doesn't carry the data at all, but the
device is still a node with a relay, so Plug and Play, power, health
and restart work the same, and Device Manager lists it.

The relay also implements the **driver description routines** of the
main note (`AddDevice`, `StartDevice`, `StopDevice`, `RemoveDevice`,
`SurpriseRemoved`, `Suspend`, `Resume`, the runtime power and health
routines) by sending the matching control message and waiting for the
answer under a deadline. To the device manager, a relayed device is a
device whose driver happens to be slow and might vanish, both of which
the device manager already has to handle.

## The protocol

Three kinds of traffic, three mechanisms.

### Control channel

A channel (messages up to 16 KiB with up to 8 handles, as today)
between the relay and each device's driver instance. It carries the
rare, ordered, must-not-be-lost messages:

| Message (relay to host) | Answer | Deadline |
|---|---|---|
| `Hello` (protocol major and minor, kernel build, checking mode flags) | the host's protocol range, driver name and version | 5 s |
| `AddDevice` (the grant, the node's description, the restart record if any) | status | 5 s |
| `StartDevice` | status, the class devices to publish | 30 s (firmware download included; a manifest may ask for up to 120 s) |
| `StopDevice` (reason: unload, swap, power, recovery) | status | 5 s |
| `RemoveDevice`, `SurpriseRemoved` | status | 5 s |
| `Suspend` (to RAM, to idle), `Resume` | status | 10 s |
| `PowerDown` (runtime), `PowerUp` | status | 2 s |
| `ArmWake` / `DisarmWake` | status | 2 s |
| `Diagnose`, `Dump` (a health reporter by name) | text or a section with the dump | 5 s |
| `Ping` | `Pong` | 5 s |
| `OpenClient` / `CloseClient` (a client opened or closed a class device; carries the client's identity as the kernel knows it) | status, per-open context | 2 s |
| `SetupStream` (sections for a ring, a buffer pool) | status | 2 s |

| Message (host to relay) | Meaning |
|---|---|
| `PublishClassDevice` / `WithdrawClassDevice` | add or remove a class device after start (a camera's second stream) |
| `ReportFailure` (reporter, severity, text) | the driver found its device broken: enters the recovery ladder |
| `SaveRestartRecord` (bytes) | state to hand to the next instance (see "Failure and restart") |
| `HoldPower` / `ReleasePower` | runtime power references |
| `ChildFound` / `ChildGone` | a user-mode bus driver reporting children (a user-mode HID transport, a sensor hub) |
| `Counters` | the driver's own counters for Device Manager's live view, at most once a second |

Logging is not a message: hosts write to the log service directly.

Every message has a sequence number; an answer names the one it
answers. A message of an unknown kind is answered `ErrorUnsupported`,
never ignored and never fatal, so either side can be newer.

### Request rings

I/O requests don't go over the channel: a channel message costs a
system call each way and a copy. Each published class device (or each
queue of it, for multi-queue devices) gets a pair of rings in a section
shared by the relay and the host:

- a **submission ring**, written by the relay, read by the host;
- a **completion ring**, written by the host, read by the relay.

For a bus grant, the same pair exists in the other direction: the host
submits transfers, the kernel's bus driver completes them.

Each ring is a power-of-two array of fixed 64-byte entries with a
producer index and a consumer index, each written by one side only
(single producer, single consumer, so no locks and no compare-and-swap
are needed across the boundary). An entry holds: a request identifier,
the operation, flags, the deadline, operation parameters (offset,
length, control code), up to two buffer references (pool, offset,
length), and for completions the status and the information value
(bytes moved), mirroring `TIoRequest`.

**Waking the other side.** Each direction has an event. A producer
signals it only if the consumer has set its "sleeping" flag in the
ring's header; a consumer sets the flag, checks the ring once more, and
only then waits. Under load neither side makes a system call per
request: the host keeps draining the submission ring, the relay's
deferred call keeps draining completions. This is the design of
io_uring's shared rings (`io_uring/`), virtio's split queues with
notification suppression (`drivers/virtio/virtio_ring.c`), and the seL4
device driver framework's queues.

**Nothing in a ring is trusted.** The relay:

- reads each index once, masks it, and bounds how far it advances in
  one pass;
- copies a completion entry out of the shared page before checking it,
  so the host can't change it between the check and the use;
- accepts a completion only for a request identifier that is
  outstanding on this ring, exactly once; anything else is a protocol
  violation;
- checks every length against the request it completes and every
  buffer reference against the pools of this device.

A protocol violation never harms the kernel. It is counted and logged,
and the offending completion dropped; in checking mode, or after 16 in
a minute, the host is ended as failed.

### Buffers

| Data | How it travels |
|---|---|
| up to 40 bytes (an input report, a control result) | inline in the ring entry |
| ordinary reads and writes (a serial port, a HID feature report, a block request) | a per-device **transfer pool**: a section shared by relay and host. The relay copies between the client's buffer and the pool (the kernel already copies user buffers into kernel memory today, "Buffers are always kernel memory"; this replaces that copy, it doesn't add one) |
| streams (camera frames, sound periods, network packets) | **stream pools** set up once by `SetupStream`: sections shared by the client, the kernel framework and the host, and where the device does DMA, mapped for the device with `GrantMapForDma`. No copy per frame or packet |
| a large one-off transfer from a client's own pages | not mapped into the host. Mapping and unmapping client pages per request costs a TLB shootdown on every processor the host ran on, which is more than a copy up to about a megabyte. Clients that need zero-copy use a stream pool |

A host gets write access to a pool only where it must write (read
requests, capture). Pools for data going to the device are mapped
read-only in the host.

### Cancellation and timeouts

- A client's cancel (`CancelRequest`, a thread being ended) reaches the
  relay, which puts a `Cancel(identifier)` entry in the submission
  ring. The driver completes the request, as cancelled or normally if
  it had just finished.
- The relay doesn't wait for that forever. After the existing grace
  (`RequestGraceMilliseconds`, 5 s) it completes the client's request
  itself with `ErrorInterrupted` and marks the identifier **abandoned**:
  a later completion for it is accepted and dropped, and its buffer
  space in the pool is only reused after that completion or after the
  host is restarted. This is what bounded requests do for kernel
  drivers today (`Io.BoundedRequests`).
- Every request carries the deadline of its class's request watchdog
  (main note, "What counts as a failure"). A request past its deadline
  is a hang: the device enters the recovery ladder. The deadline is in
  the entry so that a well-behaved driver can give up on its hardware
  first and fail the request itself, which is cheaper than being
  restarted.

### Ordering and flow control

- Submissions are delivered in order. Completions may come in any
  order.
- A class states its ordering rules and the relay enforces the ones
  that matter for correctness rather than trusting the driver: a block
  **flush** is submitted only after every earlier write on that device
  has completed; a network adapter's packets keep their order per
  queue; a serial port's bytes are a single stream.
- When the submission ring is full the relay holds requests in the
  kernel up to the class's limit (the block layer's queue depth, a
  network adapter's transmit queue length) and then pushes back the way
  the class already does (the sender waits, or gets `ErrorWouldBlock`).
- When the completion ring is full the host waits; the relay always
  drains it from a deferred call or a worker, so a full ring means the
  kernel is behind, not stuck.
- Per-open state: `OpenClient` gives each open its own context
  identifier, carried in each request, so a driver can keep per-client
  state without ever seeing a kernel pointer.

### Versions

The protocol is the **stable driver interface** that the kernel module
path does not have.

- It has a major and a minor version. The relay supports a range of
  majors (at least the current and the previous one); a host states its
  range in `Hello`, and the highest common major is used.
- Within a major, records only grow at the end, every record starts
  with its size, unknown fields are zero, unknown messages and
  operations are answered `ErrorUnsupported`, and unknown flags are
  refused rather than ignored.
- The records live in `shared/Abi.Drivers.inc`, like the other ABI
  records, and are covered by the same layout tests
  (`make c-abi-layout-test`), so C drivers from ports see the same
  layout.
- A driver built against libdriver for protocol 1 keeps working on
  later kernels for as long as major 1 is supported. Dropping a major
  is a release-note event.

## Plug and Play and power

A user-mode driver sees the same life cycle as a kernel one (main note,
"Drivers"), as `libdriver` callbacks on its dispatcher thread.

- **Removal.** `SurpriseRemoved` arrives after the bus driver has
  already failed outstanding transfers with "device gone", so the
  driver has nothing to wait for. The grant stops working at that
  moment: every call returns "device gone".
- **Runtime power** (main note, "Power management"): the relay holds a
  power reference while requests are outstanding or a client has the
  device open, according to the class. When the count reaches zero and
  the idle delay passes, the driver gets `PowerDown`, quiets the
  device, and answers; only then does the kernel remove power (D3, a
  USB selective suspend, an ACPI power resource) and unmap registers.
  `PowerUp` comes after power is back and registers are mapped again.
  A driver that needs the device awake without a request outstanding
  (a firmware download, a calibration) uses `HoldPower`.
- **Wake.** `ArmWake` asks the driver to program the device's wake
  conditions before a power down or a system suspend. The wake signal
  itself (PME, USB remote wake, a GPIO) is handled by the kernel.
- **System suspend.** Driver hosts get `Suspend` while programs still
  run, children before parents, like every node. After a host has
  answered for all its devices, it is frozen with the other programs.
  The kernel's bus drivers below it suspend afterwards; they never wait
  for a process. On resume the kernel's drivers resume first, programs
  are thawed, and hosts get `Resume`. A host that misses the suspend
  deadline does not block the suspend: it is ended, its devices are
  fenced, and the restart happens after resume. A laptop whose lid was
  just closed must sleep whatever one driver thinks.
- **Hibernation and shutdown** send `StopDevice` with the reason, so
  devices are left quiet.
- **Driver swap** (main note, "Swapping a driver") is simpler than in
  the kernel: start a new host with the new library, hold requests in
  the relay, `StopDevice` to the old instance, `AddDevice` and
  `StartDevice` to the new one with the restart record, release the
  requests, end the old host. Client handles stay valid because the
  class devices belong to the relay, not to the driver.

## Failure and restart

### Detection

| Failure | How it is seen |
|---|---|
| The host process ended (a fault, an unhandled exception, its memory limit, an assertion) | the process object is signalled; the relay is told at once. The existing crash report with a back trace is written (docs/architecture/diagnostics.md, "User crash reports") |
| A control message's deadline passed | the relay's timer |
| A request's deadline passed, or an abandoned request never completed | the class's request watchdog |
| An interrupt was not acknowledged | the interrupt object's guard |
| The dispatcher is stuck with nothing outstanding | `Ping` every 10 s to an idle host (MINIX 3's reincarnation server uses heartbeats the same way) |
| Protocol violations | counted by the relay |
| The driver said so | `ReportFailure` |
| The device said so | DMA faults from the IOMMU, PCIe errors, a USB device that re-enumerates, all-ones reads: seen by the kernel's bus drivers and routed to the node |

### What happens

The main note's recovery ladder applies (its health reporters first,
then fence, stop, reclaim, reset, restart). A user-mode driver adds
detail at each step, and removes the hard case: there is never a
question of whether the kernel's state survived.

1. **Fence.** The relay closes the node's class devices to new requests
   and holds them. It disconnects the interrupt objects (masking the
   sources), unmaps registers, clears bus mastering and blocks the DMA
   domain. Grant calls from the host now fail.
2. **End the instance.** If the host is alive and responsive it gets
   `StopDevice` (reason: recovery) with a 1 s deadline, so a driver
   that only lost its device can leave cleanly and save a restart
   record. Otherwise, or after the deadline, the host is ended. In a
   per-device host that is the whole process. In a shared host, every
   device of that host goes through this sequence: a host is never left
   running with a failed instance inside it. The device that failed
   is then restarted in a host **of its own**, and stays there until
   the next boot, so a second failure costs its neighbours nothing
   (Windows does the same with pooled devices).
3. **Outstanding requests** are dealt with per class:

   | Class | Outstanding requests | Why |
   |---|---|---|
   | block | reads, writes, discards and flushes are **held and sent again** to the new instance | they are idempotent, and the file system above must not see an error for a recoverable fault. MINIX 3 recovers block drivers the same way |
   | network | transmits are dropped; the adapter reports link down, then up | protocols above retransmit; a replayed packet would be stale |
   | sound | the stream is stopped and restarted at the current position, with silence for the gap | replaying old periods would only add delay |
   | camera | frames in flight are dropped; streaming restarts with the mode and controls the client had set, replayed by the relay; if that fails the client's wait fails with `ErrorIo` and it starts again | built in U2 |
   | input, gamepads, sensors | nothing to replay; state is re-read after restart | |
   | lights | the last values set are applied again by the relay | so a keyboard backlight comes back as it was |
   | serial | failed with `ErrorDeviceReset` | a byte stream can't be replayed safely: the device may have acted on half of it |
   | user-mode services (printing and the like) | the service sees its connection close and applies its own policy (a print job restarts at a page boundary or is failed) | |

4. **Reset the device** with the strongest reset its bus has (main
   note, "What recovery does", step 4): function-level reset or a
   secondary bus reset for PCI, a port reset for USB, the reset GPIO or
   power method for I2C. DMA memory is freed only after this (see
   "Order at teardown").
5. **Reclaim.** The ledger frees what the relay held for the node:
   interrupt objects, mappings, DMA sections, pools, ring sections.
   Nothing is owned by the dead process that the kernel needs.
6. **Restart.** The driver service starts a new host (a fresh process,
   so no state survives by accident), and the relay sends `AddDevice`
   with:
   - the **restart record**: whatever the last instance saved with
     `SaveRestartRecord` (up to 64 KiB a device, kept by the relay, so
     it survives the process). Drivers save configuration, not
     hardware state: a camera's negotiated format, a gamepad's player
     light, a paired dongle's channel. A record is tagged with the
     driver's version; a different version gets none. A driver that
     fails twice running with a record gets none on the third try, in
     case the record is what kills it;
   - the **class configuration**, replayed by the relay itself from
     what clients had set through it (the block device's parameters, a
     network adapter's address filters, a sound stream's format). This
     needs nothing from the driver and is the main mechanism; the
     restart record is for what only the driver knows.
7. **Release** the held requests and tell clients. Each class device
   has a **generation** number that goes up at every restart; clients
   that care (the sound server, the camera ABI) get an event and can
   read it. Client handles remain valid throughout, which is better
   than the first version of kernel-mode recovery, where open device
   files are revoked.
8. **Limits** as in the main note: 3 recoveries in 10 minutes for one
   device, with a doubling delay before each restart (1 s, 2 s, 4 s),
   then the device is marked failed until reboot or until the user
   re-enables it, with a desktop notice. A dual-mode driver is not
   silently moved to the kernel after failing in user mode: a driver
   that crashes is the last thing to give more privilege.

MINIX 3 keeps recovered state in a separate data store server and QNX
in its high availability manager; here the relay holds the record
because it already holds everything else about the node, and because it
is in the kernel it outlives both the host and the driver service.

## Performance budget

These are **budgets to design against and then measure**, not
measurements. The numbers come from the periods of the devices and
from typical costs on the target machines (a wake-up of a waiting
thread on another processor, with the mitigations on, is on the order
of a few microseconds to low tens of microseconds; a system call under
a microsecond). Phase U1 of the migration includes the measurement
harness that replaces these with real figures per machine.

| Class | Device period or latency | Budget for the user-mode hop | Verdict |
|---|---|---|---|
| Keyboard, mouse, gamepad (USB HID) | 1 ms to 8 ms reports (125 Hz to 1 kHz; some mice 8 kHz) | at most 200 µs added from interrupt to event queue at the 99.9th percentile | user mode fits at up to 1 kHz. 8 kHz mice report in bursts that batch into one wake-up; if that fails the budget, the generic HID pointer path stays in the kernel, which it does anyway for boot |
| Touchpad (I2C-HID) | 7 to 10 ms reports | same | fits, but stays in the kernel (see the table above) |
| Camera (UVC) | 16 to 33 ms a frame; isochronous transfers complete every 1 ms in batches | one wake-up per completed batch of isochronous packets, no copy | fits easily |
| USB audio | 1 ms service interval; periods of 5 to 10 ms | wake-up jitter under 500 µs at real-time priority, no copy | measured at U6: 10 to 88 µs median, under 0.5 ms at the 99.9th percentile, no period missed; fits, stays in the kernel |
| HD Audio | periods of 5 to 10 ms, one interrupt a period | same | fits on paper; stays in the kernel (U6) |
| Printers, scanners, fingerprint, smart cards, NFC, lighting, firmware update | seconds | none | fits |
| USB serial | up to a few megabaud | 1 ms batches | fits |
| USB mass storage (UAS) | 50 to 200 µs a command, 400 MB/s and more | 10 to 20 µs a command is 10 to 20 percent | stays in the kernel (also boot set) |
| NVMe | 10 to 20 µs a command, up to a million a second | a hop would double the latency | kernel |
| SD card readers | 300 MB/s at best, milliseconds a command | negligible | fits; user mode since U5 (`rtsx-pci`) |
| Ethernet at 1 to 2.5 Gb/s | 80,000 to 200,000 packets a second | only with batching: 64 packets a wake-up, pools mapped for DMA | possible, as the seL4 and Fuchsia network drivers show, but the receive path into the kernel's stack then crosses twice. Kernel |
| USB network dongles, tethering | under 100,000 packets a second, already batched by NCM | batched | measured at U6 through libusb: 27 to 29 MB/s in 1 KiB reads in QEMU, against 40 to 47 MB/s in the kernel; kernel |
| Wi-Fi | as Ethernet, plus firmware timing | | kernel |
| GPU | page flip deadlines under 1 ms, submission rates of thousands a second | | kernel |

Design consequences:

- **Batching everywhere:** rings are drained until empty before a
  thread waits, and interrupt counts collapse bursts into one wake-up.
- **No copies on streams:** pools are shared once.
- **Priority:** an interrupt object's signal boosts the waiter; hosts
  with deadlines run in the real-time class with a processor time cap,
  so a spinning real-time driver is throttled and then caught by the
  watchdog rather than freezing the desktop.
- **A driver can be measured in both modes** (dual mode), which is how
  "when to stay in the kernel" gets decided by numbers instead of by
  this table.

## Debugging, tracing and checking

### What comes for free

A driver host is a process, so: attach the debugger to it; get a crash
report with a symbolized back trace when it faults; run it with the
page heap to catch overruns at the faulting instruction; see its
processor time, memory and threads in Task Manager; end it by hand
(`drivers restart NODE`) to test recovery.

### Tracing

- The relay keeps a **trace ring** per device, off by default
  (`drivers trace NODE on`): every control message, every request and
  completion (identifier, operation, lengths, status, times), every
  interrupt delivery and acknowledge, every grant call, with
  timestamps. `drivers trace NODE show` prints it; it is also attached
  to a health dump. This is the counterpart of Linux's usbmon
  (`Documentation/usb/usbmon.rst`) and of tracepoints, at the one place
  all traffic passes.
- Bus grants can record **payloads** too (`drivers trace NODE capture
  FILE`): every transfer's data in a pcap-like file.

### Record and replay

A capture file can be played back to a driver with no hardware:

- `libdriver` has a **replay bus**: a grant implementation that feeds
  the driver the recorded completions and checks that the driver
  submits the recorded requests (exactly, or modulo fields the test
  marks as free).
- Because the driver is ordinary Pascal, this runs as a **host test on
  the build machine**, like the existing `make usb-descriptor-test` or
  `make camera-test`: a UVC negotiation, an Xbox controller's
  handshake, a fingerprint enrolment become regression tests that need
  no device and no QEMU.
- The same harness is the fuzzing entry point: mutate the recorded
  device answers and run the driver under the host-side fuzzers
  (docs/architecture/diagnostics.md, "Fuzzing the libraries on the
  host"). Descriptor and report parsers are where untrusted input
  enters, so this is where fuzzing pays most.
- For Linux parity work, a capture taken on Linux with usbmon of the
  reference driver talking to the same device can be converted and
  compared request by request with ours, which makes "the same command
  sequence as Linux" a checkable statement.

### Checking mode

`driver.check=NAME` (or the Device Manager switch) runs a driver
under the checker, the counterpart of the main note's checking mode for
kernel modules (and of Windows' Driver Verifier). For a user-mode
driver it turns on:

- the page heap and the heap checks in the host;
- **strict protocol:** any violation ends the host at once with a
  report naming the entry, instead of being counted;
- **grant auditing:** every refused call is logged with a back trace;
  calls at the wrong time (register access after `PowerDown` was
  answered, DMA before `GrantEnableDma`) are errors;
- **ledger checks:** everything obtained through the grant must be
  released before `RemoveDevice` is answered; leaks are listed by kind
  with the back trace of the allocation;
- **timing stress:** completions and interrupt deliveries are delayed
  by random small amounts and reordered where the protocol allows, to
  shake out assumptions about ordering;
- **deadlines tightened** to a quarter, to find slow paths before
  users do.

### Fault injection

`driver.inject=NAME:RULES` (kernel option or `drivers inject`), applied
by the relay and the bus grants so the driver needs no test code:

| Rule | Effect |
|---|---|
| `transfer-fail=N` / `transfer-short=N` / `transfer-stall=N` | the Nth bus transfer fails, comes back short, or stalls the endpoint |
| `transfer-timeout=N` | the Nth transfer never completes |
| `gone-after=N` | the device vanishes (surprise removal) after N requests |
| `alloc-fail=N` | the Nth DMA or pool allocation fails |
| `firmware-missing` | firmware requests fail |
| `interrupt-lose=N` / `interrupt-spurious=N` | drop or add interrupt deliveries |
| `registers-ones` | register reads return all ones (a dead PCI device) |
| `crash-every=SECONDS` | end the host on a timer while a workload runs |
| `hang-at=MESSAGE` | never deliver the answer to a control message |
| `suspend-cycle=N` | N suspend and resume round trips of this device only |

`crash-every` under load is the acceptance test for a class's restart
behaviour: a file copy to a relayed block device, a camera preview, or
a game reading a gamepad must go on (with the gap the class's table
entry allows) while the driver is being killed every few seconds.

## Packaging, signing and matching

### A driver package

A driver, kernel or user mode, is installed as a **driver package**:

```
/lib/drivers/gamepad-xbox/
  driver.toml            the manifest
  gamepad-xbox.so        the user-mode driver library
  gamepad-xbox.fmod      the kernel module, if dual-mode (per kernel version: see below)
  driver.sig             Ed25519 signature over the manifest and the binaries' hashes
```

Kernel modules still live under `/lib/modules/<kernel version>/` (they
match one build); a dual-mode package's module is placed there by the
installer, and the package directory holds the rest. User-mode
libraries are independent of the kernel version, by the protocol's
version rule.

The manifest is TOML, like the ports system's descriptions
(docs/architecture/ports-packages.md), and is the same information the
main note puts in a module's `.fpos.manifest` section (which stays, as
the binary copy the kernel checks):

```toml
name = "gamepad-xbox"
version = "1.4.0"
license = "GPL-2.0-or-later"
reference = "linux-7.3.7 drivers/input/joystick/xpad.c"
mode = ["user", "kernel"]        # dual-mode; first is the default
protocol = "1"                   # driver protocol major it speaks
host = "per-device"
memory-limit = "32M"
scheduling = "normal"

[[match]]                        # see "Match rules"
bus = "usb"
id = ["usb:v045Ep02EA", "usb:v045Ep0B12"]
[[match]]
bus = "usb"
class = "FF/47/D0"               # vendor class, subclass, protocol
rank = "class"

[grant]
kind = "usb-interface"
[publishes]
classes = ["gamepad"]
[firmware]
files = []
[restart]
record = true
```

Rights not listed in `[grant]` are not given. A manifest asking for
`dma`, `memory`, `ports` or `config-write` is flagged at install, and
with `Drivers/RequireProjectKeyForHardwareAccess` (default on) is
refused unless signed by the project's key.

### Match rules

The main note matches on identifier strings with three ranks (exact
device, vendor and device, class). The user-mode work needs more,
because one device often needs splitting between drivers (a keyboard's
lighting collection), so match rules become conditions over a node's
**properties**, as in Fuchsia's bind rules and IOKit's personalities,
but kept declarative (no bytecode):

- each `[[match]]` table is a set of conditions that must all hold:
  `bus`, `id` (any of a list), `class`, and `property.NAME = VALUE`
  for any node property (`property.hid-usage-page = "0xFF60"`,
  `property.acpi-hid = "FRMW0004"`, `property.compatible =
  "brcm,bcm2712-sdhci"`);
- a driver matches a node if any of its `[[match]]` tables does;
- `rank` orders matches as in the main note; a match with more
  conditions outranks one with fewer at the same rank;
- a driver may also supply a **probe** routine, called only among
  equally ranked candidates, that looks at the device and returns a
  score (FreeBSD's probe priorities, IOKit's probe score, Haiku's
  `supports_device`). A user-mode driver's probe runs in a host with a
  read-only grant; it is the exception, for devices whose identifiers
  lie.

The index (`modules.index` in the main note, renamed the **driver
index** since it now covers both kinds) is built from the manifests at
install time by the driver service and stored for the kernel:
identifier or property key to package, rank and mode.

### Signing

- Packages are signed (Ed25519, the scheme of the main note's module
  signatures). The project's key signs what the project builds; a
  repository key signs what a ports repository builds
  (`/etc/pkg/repositories` already has per-repository keys).
- The **kernel** checks the signature of a user-mode driver library
  before any grant is given to a process that has loaded it: the host
  hands the kernel the library's file handle, the kernel verifies it
  against the package signature and maps it itself. A compromised
  driver service therefore can't bind unsigned code to hardware while
  `driver.require-signature` is on. (How the host proves it has loaded
  nothing else is open question 4.)
- Which key signed a driver decides what it may ask for: any trusted
  key for bus grants; the project's key for register memory, ports,
  configuration writes and DMA.

### Installing and versions

- `pkg` installs driver packages like any other package. Its
  post-install step asks the driver service to re-index, and the
  device manager then looks at unbound nodes again, so a newly
  installed printer driver binds to the printer already plugged in.
- Upgrading a user-mode driver swaps it live (see "Plug and Play and
  power"). The previous version's directory is kept
  (`/lib/drivers/NAME.previous`), and Device Manager's "roll back"
  swaps again.
- Removing a package stops its devices first.

## libdriver

The library a user-mode driver links. Two layers:

- **The bus client units**, with the KPI's names and signatures, for
  dual-mode drivers: USB transfers and descriptors, HID reports and the
  report parser, I2C and SPI transfers, GPIO lines, class publishing,
  timers, deferred work (which in user mode runs on the dispatcher
  thread), firmware requests, logging. The existing kernel-side helper
  units that are pure logic (`Drivers.UsbDescriptors`,
  `Drivers.HidReports`, `Drivers.HidFieldTable`,
  `Drivers.UvcDescriptors`, `Drivers.UvcPayload`, the gamepad report
  units) compile into both unchanged; several are already host-tested.
- **An object layer** for drivers written for user mode only:
  `TDriver`, `TDevice`, `TUsbInterface`, `TRegisters` (typed access to
  a mapped range, with bounds checked in checking mode),
  `TInterruptSource`, `TDmaBuffer`, `TRequestQueue`, `TTimer`, with
  AnsiString and exceptions. An exception that escapes a callback
  fails the device cleanly (`ReportFailure`) instead of ending the
  host.

**Threads.** Each device has one **dispatcher thread** on which all its
callbacks run, one at a time: control messages, requests, interrupt
notifications, timers, transfer completions. A simple driver therefore
needs no locks at all, which removes a whole class of driver bugs
(Fuchsia's synchronized dispatchers make the same choice). A driver
that needs more asks for worker threads or a second dispatcher (an
isochronous stream apart from the control path) and takes on the
locking itself. Callbacks must not wait for long: a blocked dispatcher
misses deadlines and is caught by the watchdog.

A C header generated from `shared/Abi.Drivers.inc` gives ported C
drivers the raw protocol and grants; a thin C libdriver over it is
written when the first port needs it.

## Migration

Phase numbers continue the main note's plan, whose phases 1 to 3
(device nodes, the ledger, stop and start for every driver) are
prerequisites: without nodes there is nothing to grant, and without a
working `StopDevice` path in the bus drivers a host can't be restarted.
The main note's later phases (the module loader, the boot set) are
**not** prerequisites: user-mode drivers can arrive before kernel
modules do, and are the cheaper way to get the first drivers out of
the kernel image.

**U0. Kernel groundwork.** Kernel-held channel ends; grant objects;
interrupt objects; the relay with the control channel and rings; the
driver service and `driverhost`; `libdriver` with the replay bus;
`shared/Abi.Drivers.inc`; the trace ring. Test driver: a user-mode
twin of the I/O self test's driver, exercising completion, cancel,
deadlines, crash and restart in QEMU.

Built so far, with the corrections U0 made to this design: see
[user-mode drivers: U0 as built](driver-framework-user-mode-u0.md).

**U1. USB and HID grants; the first real drivers.**
- First: the **QMK/VIA keyboard backlight**
  (`Drivers.QmkKeyboardBacklight`, `Drivers.QmkVia`). It is small, it
  is vendor-specific HID, a failure costs nothing but lighting, and it
  runs on the Framework 16 every day.
- Then the **vendor gamepads** (`Drivers.UsbGamepads` with
  `Drivers.Xbox360Reports`, `Drivers.XboxOneReports`,
  `Drivers.PlayStationReports`, `Drivers.GamepadProtocols`): their
  report units are already separate from the transport and
  host-tested (`make gamepad-report-test`). This proves the input
  latency budget with a measurement.
- The measurement harness (interrupt to event latency, both modes).
- `crash-every` tests for both.

Built, with the corrections U1 made to this design: see
[user-mode drivers: U1 as built](driver-framework-user-mode-u1.md).

**U2. Streams.** Stream pools and isochronous transfers through rings.
The **USB camera driver** moves (`Drivers.UsbVideo*`, `Drivers.Uvc*`).
The camera framework's device ABI is unchanged; `make camera-test`
gains replay captures.

Built, with the corrections U2 made to this design (two pools, the
grant's and the class's; alternate settings as a ring operation; a
grant covering a function): see
[user-mode drivers: U2 as built](driver-framework-user-mode-u2.md).

**U3. Drivers that are new anyway**, written for user mode from the
start, none of which exist today: USB serial adapters (CDC ACM, FTDI,
CP210x, CH34x); the USB printer class and IPP over USB with the CUPS
port; scanners; the fingerprint reader of the Framework (Goodix, by
way of a libfprint port over the libusb back end, or a native driver:
open question 8); CCID smart card readers; raw access for
applications and the libusb port.

Built but for raw access and libusb, with the corrections U3 made
(class service drivers; a native fingerprint driver, settling open
question 8; the native print service instead of CUPS): see
[user-mode drivers: U3 as built](driver-framework-user-mode-u3.md).

**U4. I2C, GPIO, ACPI and HID-sensor grants.** The HID sensor drivers
(`Drivers.HidSensors`, `Drivers.HidAmbientLight`) move; NFC and other
I2C peripherals become possible. The touchpad stays where it is.
Built: [U4 as built](driver-framework-user-mode-u4.md) (the sensor hub
moved as a `hid.sensor-hub` sub-node of the transport with a dual-mode
driver; grants are one address; read-only memories are a class).

**U5. PCI grants: registers, interrupts, DMA.** Needs DMA remapping in
the IOMMU drivers, which is a project of its own (class survey,
"IOMMU"). Order: virtio devices in QEMU with `intel-iommu` and
`amd-iommu` (virtio-rng and virtio-input as the first user-mode PCI
drivers, since neither exists today and both are trivial); then a
user-mode build of an existing simple DMA driver (AC'97 or the RTL8139)
purely as a test of the DMA path under `crash-every`; then the first
real one: the Realtek card reader.
Built: [U5 as built](driver-framework-user-mode-u5.md) (a policy sent
after its function was bound is taken late; DMA needs interrupt
remapping and a group of one; INTx needs the disable bit; the function
is reset at bind, as VFIO's; the card reader with the kernel's MMC/SD
core built into libdriver, its accesses replayed against Linux's own
code; an input device's lock lights in protocol 1.6).

**U6. Evaluate the "later" rows** with measurements from the dual-mode
drivers: USB audio; USB network dongles; Bluetooth profiles into the
Bluetooth service; possibly HD Audio.

Built: [U6 as built](driver-framework-user-mode-u6.md) (all four stay
in the kernel: USB audio's budget is met but its periods go from the
kernel's mixer to the kernel's xHCI driver; the user-mode bulk path is
below a gigabit dongle; Bluetooth audio and input; HD Audio after USB
audio).

**Never planned to move:** the boot set, GPUs, Wi-Fi, Ethernet, host
controllers and bus drivers, the embedded controller and platform
drivers.

## Tests

- **Host tests:** ring producer and consumer logic with a hostile peer
  (random indices, changed entries, duplicate completions); protocol
  encoding and version negotiation; manifest parsing and match rule
  evaluation; the configuration write policy table; device address
  allocation; replay captures for each moved driver.
- **QEMU:**
  - the U0 test driver: every control message, cancel, abandon,
    deadlines;
  - a host that exits, faults, hangs in a callback, hangs with an
    interrupt unacknowledged, floods completions, violates the
    protocol; each ends in a restart with nothing leaked (ledger and
    memory checks) and the client's handle still valid;
  - three failures: the device is marked failed, with a notice;
  - `crash-every=2` during: a gamepad test reading a virtual pad, a
    camera capture from QEMU's UVC device, a file copy to a relayed
    block device;
  - suspend to idle with hosts running; a host that ignores `Suspend`;
  - the driver service ended and restarted while hosts run;
  - with `-device intel-iommu` and `-device amd-iommu`: a user-mode
    DMA driver whose device is made to DMA outside its domain (a
    deliberately wrong address): the IOMMU fault is reported, the
    kernel's memory is untouched; without the IOMMU the same driver
    runs "unconfined" or is refused per the setting;
  - an unsigned library refused; a manifest asking for rights its key
    doesn't allow refused.
- **Real machines:** the keyboard backlight, a gamepad and the camera
  on the Framework 16 and the MSI in user mode for a week of ordinary
  use, with the health counters (restarts, missed deadlines, latency
  percentiles) read at the end.

## Open questions

1. **Who launches hosts.** The design has a user-mode driver service
   start them on the kernel's request (as Windows' and Fuchsia's driver
   managers do), which keeps process policy out of the kernel but means
   user-mode drivers wait for that service. The alternative is the
   kernel starting hosts directly. Is the wait acceptable for the login
   screen (a USB fingerprint reader, a gamepad)?
2. **One host per device as the default.** Simple and safest; costs a
   process each. Would per-driver be a better default once there are
   twenty of them?
3. **DMA without an IOMMU.** Is "unconfined, project-signed only" the
   right default for the Pi 5 and for QEMU without an IOMMU device, or
   should such drivers always fall back to the kernel build?
4. **Proving what a host has loaded.** The kernel can verify the driver
   library, but a host could load other code afterwards. Options: the
   host may map executable pages only from kernel-verified files
   (needs a per-process "verified images only" flag in the loader); or
   accept that the grant, not the code identity, is the boundary.
5. **A kernel-held channel end versus a dedicated relay device.** The
   control channel could instead be control requests on the grant
   handle (the host calls in and waits). Channels reuse the handle
   passing that exists; a device avoids teaching `Processes.Channels`
   about kernel ends.
6. **I/O permission bitmap** for port I/O: leave out for good, or
   needed for some device on the target machines?
7. **Bluetooth profiles:** resolved (2026-12-26): moved to the
   Bluetooth service with Linux's split (above, "Bluetooth profiles"),
   reversing U6's decision.
8. **Fingerprint:** port libfprint (LGPL, C, wide device support) or
   write a native driver for the one reader the Framework has?
9. **Dual mode's coding subset.** Is keeping some user-mode drivers to
   the kernel's subset (no AnsiString) acceptable given the stated
   preference for the full runtime in userland? The proposal limits it
   to drivers that really need both modes.
10. **Protocol majors:** how many old majors does the kernel keep, and
    for how long?
11. **Raw access prompts:** per program and device, as proposed, or a
    group (`devices`) whose members are never asked?

## Sources

Linux 7.3.7 (paths in the source tree):

- VFIO and IOMMU from user space: `Documentation/driver-api/vfio.rst`,
  `drivers/vfio/pci/vfio_pci_core.c`, `drivers/vfio/pci/vfio_pci_intrs.c`,
  `Documentation/userspace-api/iommufd.rst`,
  `drivers/iommu/iommufd/main.c`, `drivers/iommu/dma-iommu.c`,
  `Documentation/ABI/testing/sysfs-kernel-iommu_groups`,
  `Documentation/core-api/swiotlb.rst`, `kernel/dma/swiotlb.c`.
- Older user-space I/O: `Documentation/driver-api/uio-howto.rst`,
  `drivers/uio/uio_pci_generic.c`.
- Shared rings: `io_uring/uring_cmd.c`, `drivers/virtio/virtio_ring.c`,
  `Documentation/block/ublk.rst`, `drivers/block/ublk_drv.c`.
- USB and HID from user space: `drivers/usb/core/devio.c`,
  `Documentation/hid/hidraw.rst`, `Documentation/hid/uhid.rst`,
  `drivers/hid/uhid.c`, `Documentation/input/uinput.rst`,
  `Documentation/usb/usbmon.rst`.
- Fault injection: `Documentation/fault-injection/fault-injection.rst`.

Other systems (public documentation; see the
[comparison](driver-framework-comparison.md) for the list with
addresses): Windows' user-mode driver framework architecture and
device pooling; Apple's DriverKit and system extensions; Fuchsia's
driver framework (driver hosts, colocation, dispatchers, bind rules);
MINIX 3's reincarnation server and driver recovery papers; QNX's
`InterruptAttachEvent` and high availability manager; Genode's
platform driver and session interfaces; the seL4 device driver
framework's queue design; Redox's `pcid` and schemes.
