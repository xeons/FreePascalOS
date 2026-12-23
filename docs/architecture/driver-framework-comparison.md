# Driver framework: what other systems do (DRAFT design)

<!-- summary: DRAFT: driver models of Windows, macOS, FreeBSD, Fuchsia, seL4, Genode, MINIX 3, QNX, Haiku, Redox and Linux's newer pieces compared with the framework: ideas adopted and why, ideas rejected and why, sources -->

Status: **DRAFT. A design under discussion, not implemented; nothing
here is decided yet.** This is a part of the
[driver framework](driver-framework.md) design. It compares the design
with other systems' driver models, says which of their ideas the design
adopts and why, and which it leaves out. The other parts are the
[class survey](driver-framework-classes.md),
[user-mode drivers](driver-framework-user-mode.md) and the
[Device Manager](driver-framework-device-manager.md).

The yardstick is the project's own goals: **recoverable** drivers,
**isolation** where it is affordable, **testability**, and **parity
with Linux's hardware support** (the drivers are translated from or
checked against Linux, so the framework must be able to express what
Linux drivers do). An idea that doesn't serve one of the four is left
out however elegant.

Other systems' terms are used for other systems' things. Our own
objects keep our names (device node, function driver, filter, device
manager, relay, grant, ledger).

## Adopted ideas at a glance

| Idea | From | Serves | Where in the design |
|---|---|---|---|
| A resource ledger per device, released by the framework | Linux `devm`, Windows' framework object tree | recoverable | main note, "A resource ledger" (already in the draft) |
| Rundown protection and a grace period before code is freed | Windows, Linux RCU | recoverable | main note, "Hot swap" (already in the draft) |
| Fixed Plug and Play state machine with surprise removal as its own event | Windows | recoverable, parity | main note, "Drivers" (already in the draft) |
| Health reporters: diagnose, dump, recover, per driver and named | Linux devlink health | recoverable, testable | main note, "Health reporters" |
| Dependency links from firmware, and waiting for suppliers | Linux device links and `fw_devlink`, deferred probe | parity, recoverable | main note, "Dependencies between devices" |
| Runtime power with use counts, idle delays and parent/child rules | Linux runtime PM, Windows idle power, IOKit power trees | parity | main note, "Power management" |
| Function sub-nodes offered by one driver to others | Linux auxiliary bus and MFD cells | parity | main note, "Function sub-nodes" |
| Composite nodes: one driver, several parents | Fuchsia composite nodes | parity | main note, "Composite nodes" |
| Match rules over node properties, plus a probe score among equals | Fuchsia bind rules, IOKit personalities and probe scores, FreeBSD probe priorities, Haiku `supports_device` | parity | user-mode note, "Match rules" |
| Driver hosts as restricted processes, with grouping as policy | Fuchsia driver hosts, Windows host processes, MINIX 3 | isolation, recoverable | user-mode note, "Driver hosts" |
| Move a device out of a shared host after it fails there | Windows device pooling | recoverable | user-mode note, "Failure and restart" |
| A kernel proxy that owns the device's resources for a user-mode driver | Windows' reflector | isolation, recoverable | user-mode note, "The relay" |
| Capability-style device access: a handle to one device's resources, no ambient authority | Genode's platform driver, seL4, Fuchsia resources | isolation | user-mode note, "Device grants" |
| Regions, interrupts as waitable objects, reset and DMA mapping for user-mode PCI drivers; IOMMU groups | Linux VFIO and iommufd | isolation, parity | user-mode note, "Device grants" |
| Mask, deliver, acknowledge for level-triggered interrupts | QNX `InterruptAttachEvent`, seL4 IRQ handlers, VFIO INTx | isolation | user-mode note, "Interrupts" |
| Shared single-producer rings with wake suppression | io_uring, virtio queues, seL4 device driver framework | isolation at low cost | user-mode note, "Request rings" |
| A restart service with heartbeats and restart limits | MINIX 3 reincarnation server, QNX high availability manager | recoverable | user-mode note, "Failure and restart" |
| State handed to the restarted driver; block requests re-sent transparently | MINIX 3 data store and driver recovery | recoverable | user-mode note, "Failure and restart" |
| One dispatcher thread per device by default | Fuchsia synchronized dispatchers | testable | user-mode note, "libdriver" |
| Rights declared in the driver's manifest and checked against its signer | DriverKit entitlements | isolation | user-mode note, "Packaging, signing and matching" |
| A checking mode that stresses a chosen driver | Windows Driver Verifier | testable | main note, "Checking mode"; user-mode note |
| Fault injection built into the framework | Linux fault injection, Driver Verifier's low-resource simulation | testable | main note; user-mode note, "Fault injection" |
| One store of hardware error records | Windows WHEA, Linux RAS and APEI | recoverable (diagnosis) | main note, "Hardware error records" |
| A device event stream consumed by a user-mode service | FreeBSD devd, Linux udev | parity, testable | main note, "What user space sees" |
| Access to hardware that is cut off when the device is fenced | Rust for Linux `Devres` and `Revocable` | recoverable | main note, "Fencing" |
| Typed register access generated from tables, checked in checking mode | Rust for Linux register abstractions | testable | main note, "Checking mode" |
| Driver state kept out of driver-chosen locations | Windows driver package isolation | recoverable | user-mode note, "Firmware files" (settings store) |
| Raw device access for applications with a per-device permission | Linux usbfs and hidraw, WinUSB, Haiku USB Kit | parity (ports) | user-mode note, "Raw access for applications" |
| A stable, versioned interface only at the process boundary | DriverKit, Fuchsia FIDL | parity (ports) | user-mode note, "Versions" |

## Windows

Sources: the Windows Driver Frameworks documentation, Plug and Play and
power management in the kernel-mode driver architecture guide, Driver
Verifier, the Windows Hardware Error Architecture, timeout detection
and recovery, and driver package isolation (addresses at the end).

**How it works.** Every device is a stack of device objects: one from
the bus driver that found it, one from the function driver, and filter
drivers' objects between or above. The Plug and Play manager walks the
tree, and sends each stack the same sequence of requests (start, query
stop, stop, query remove, remove, surprise removal); the power manager
sends power requests in a defined order, and one driver in each stack
owns power policy for the device. The driver frameworks wrap this in
objects with parents (deleting a parent deletes its children), event
callbacks, and I/O queues with dispatch modes (sequential, parallel,
manual), so a driver states how it wants requests delivered instead of
writing the locking. User-mode drivers use the same object model in a
host process; a kernel component, the reflector, sits in the device
stack in their place and forwards requests.

**Adopted.**

- The **fixed life cycle with surprise removal as a separate event**
  was already the draft's device model. It is what makes hot plug and
  recovery the same code path as orderly removal.
- **Request queues with a stated dispatch mode.** Our `TRequestQueue`
  is a plain list today. The framework's queue gains a mode
  (sequential: one request at a time; parallel with a limit; manual),
  power management (the queue stops delivering while the device is
  powered down and the framework powers it up when a request
  arrives), and cancellation handled by the queue. Most driver races
  on Windows went away when queues did this, and the same holds for
  the races around `StopDevice` here.
- **The power policy owner.** One driver per stack (normally the
  function driver) decides when the device idles and whether wake is
  armed; the framework carries it out. In our terms: the function
  driver sets the node's idle policy, bus drivers implement the state
  changes. Without this rule two layers fight over a device's power
  state.
- **The reflector** as our relay, including the property that the
  kernel side owns the device's resources so a dead host leaks
  nothing.
- **Device pooling and its failure rule:** pooled hosts by default on
  Windows, and "if a pooled device fails ... the framework creates a
  separate Wudfhost process for the device" on the next attempt, with
  up to five restart attempts and the error count reset after thirty
  minutes without failure. We default the other way (a host per
  device) but take the rule for shared hosts, and the idea of a
  failure count that decays with time (ours: three in ten minutes).
- **Driver Verifier.** A switch per driver that turns on aggressive
  checking of that driver only: special pool, I/O verification (every
  request completed exactly once, at a legal level), deadlock
  detection, DMA verification, forced pending of requests, low
  resource simulation, power framework delay fuzzing. Our **checking
  mode** is the same idea with the checks our kernel can do (main
  note, "Checking mode").
- **WHEA.** One architecture through which every hardware error
  source reports a structured record, whatever found it. Our
  **hardware error records**.
- **Timeout detection and recovery** for displays was already cited by
  the draft; the framework generalizes it to every class through
  request watchdogs.
- **Driver package isolation:** a driver package is self-contained,
  immutable once installed, and drivers reach their own files and
  state only through framework calls rather than fixed paths. Adopted
  as: a driver package directory that the system never writes to
  after install, firmware through the firmware service, per-device
  state through the settings store, nothing else.
- **Device Manager** as the model for our own, and "last known good"
  and safe mode, already in the draft.

**Considered and rejected.**

- **A binary interface that stays compatible across kernel versions
  for kernel-mode drivers.** It is what lets vendors ship drivers, and
  it costs a permanent layer of versioned tables. The project builds
  its own drivers; the stable interface is at the user-mode boundary
  only (main note, "Interface stability").
- **Layered requests with per-layer stack locations** as the only way
  layers talk. Our requests already have layers
  (`TIoRequest.Layers`), and that stays for filters, but function
  drivers call their bus through typed client interfaces (USB
  transfers, I2C messages) rather than by building control requests,
  as today. Typed calls are checked by the compiler; control codes are
  not.
- **INF files** as an install script language. Our manifest only
  describes; install actions are the package manager's.
- **Query-stop and query-remove votes** (drivers can veto a stop).
  They exist for resource rebalancing, which we don't plan. A stop is
  refused by the framework's own rules (the system volume, open
  handles under policy), not by a driver's vote.

## macOS

Sources: the DriverKit and System Extensions documentation and the
I/O Kit Fundamentals guide (addresses at the end; the DriverKit page
itself could not be fetched while writing, so what is said of it here
is from the published documentation as remembered and should be
rechecked before it is relied on).

**How it works.** I/O Kit keeps a registry of objects in "planes"
(service, power, USB, ...). A driver bundle carries **personalities**:
dictionaries of properties to match against a provider (the nub a bus
driver published). Matching is in stages: class matching, passive
matching on properties, then active matching, where each candidate's
`probe` looks at the device and returns a **probe score**; the highest
wins and is started. Power management is a **tree in its own plane**:
each driver joins it with a table of power states, power parents
constrain their children, and idle timers lower states. Since macOS
10.15, new drivers are written with DriverKit: they run in user space
as system extensions, each in its own process, talk to the kernel
through generated interfaces, and may only reach the device families
and transports their **entitlements** name.

**Adopted.**

- **Matching on properties with a probe score** among equals
  (user-mode note, "Match rules").
- **A power tree distinct from the device tree.** Usually a device's
  power parent is its bus, but not always: a discrete GPU powered by
  an ACPI power resource and an EC line, an I2C camera sensor powered
  by a regulator on another bus. Our dependency links carry a
  "powers" flag, and runtime power and suspend ordering follow those
  links as well as the tree (main note, "Power management").
- **Entitlements** as manifest rights tied to who signed the driver.
- **One process per driver instance** as the default grouping.
- **A stable interface only for user-space drivers.** Apple froze the
  in-kernel interface's growth and put new work behind DriverKit; we
  never offer a stable in-kernel one.

**Rejected.**

- **Drivers shipped inside application bundles**, activated by the
  app. Our drivers are packages.
- **A general object-oriented registry of everything** (every
  service, not just devices, with arbitrary property dictionaries).
  Node properties are a flat typed list per node; that is enough to
  match on and far easier to keep fast and safe.
- **C++ class inheritance as the driver interface** (driver families
  as base classes). It caused I/O Kit's fragile base class problem;
  our interfaces are records of routines.

## FreeBSD

Sources: the FreeBSD Architecture Handbook's newbus chapter, and the
`devd(8)`, `driver(9)` and `kobj(9)` manual pages.

**How it works.** Newbus is a tree of `device_t` objects. Buses add
children and ask every driver of their class to **probe** each child;
a probe returns a priority (`DEVICE_PROBE(9)`, cited from memory:
zero for an exact claim, and negative values named for "vendor",
"default", "low priority" and "generic" matches), and the best
wins. Device methods (`probe`, `attach`, `detach`, `suspend`,
`resume`, and each bus's own interface) are **kobj** methods: declared
in interface description files, compiled into method tables, with
default implementations, so a bus can add a method without touching
every driver. Device arrivals, departures and other kernel
notifications go to **devd**, a user-space daemon with a rule file
that runs commands in response.

**Adopted.**

- **Probe priorities** as named ranks, which the draft's three ranks
  already resembled; a "generic fallback" rank is added below "class"
  for drivers such as a plain framebuffer or a generic HID driver
  that should lose to anything better.
- **Interface tables with defaults.** A bus client interface is a
  record of routines with a size field; a bus driver that doesn't
  implement an optional routine leaves the framework's default in
  place, so adding a routine to a bus interface doesn't break the
  drivers of that bus. This is kobj's benefit without its dispatch
  machinery, and it suits the KPI's version check.
- **devd.** The kernel publishes a **device event stream**; a
  user-mode service (the driver service) reads it and applies rules
  (start a driver host, tell the desktop, run a configured action).
  Policy in a rule file in user space, mechanism in the kernel.

**Rejected.**

- **Probing every driver of a class against every device** as the
  main matching mechanism. It needs every driver loaded. We match
  from an index first and probe only to break ties.
- **kobj's runtime method lookup with caches.** Static records are
  enough when all drivers are built against known interface versions.

## Fuchsia

Sources: the Fuchsia driver framework concepts (driver framework,
driver binding, drivers and nodes) and the driver runtime RFC.

**How it works.** In the current framework (DFv2) drivers are
components. The **driver manager** keeps the topology of **nodes**;
for each unbound node it asks the **driver index**, which evaluates
each driver's **bind rules** against the node's properties and returns
the best match. A bound driver is started in a **driver host**, which
is a process; a driver may be placed in a new host or **colocated** in
its parent's host, where the two talk through an in-process runtime
rather than kernel channels. Communication between drivers, and
between drivers and the framework, is FIDL: interface definitions
compiled to bindings, with capabilities routed explicitly by each
component's manifest. A **composite node** has several parents; a
driver that binds to it receives all of them. The driver runtime gives
each driver **dispatchers** that deliver its callbacks, synchronized
by default.

**Adopted.**

- **Driver hosts** and **colocation as a manifest choice** (ours:
  `host = ...`), with isolation as the default.
- **Bind rules over node properties**, kept declarative.
- **Composite nodes.** The single most useful idea for laptop
  hardware in this comparison: Linux solves the same problem several
  different ways (the component framework for display and sound,
  software nodes, ACPI glue, deferred probe retries), and a first-class
  composite replaces them.
- **Synchronized dispatchers:** one dispatcher thread per device in
  libdriver.
- **A driver index** queried by the manager (the draft's
  `modules.index`).
- **Drivers as the unit of restart**, with the node topology kept by
  the manager so that a restart is "remove the driver from the node,
  bind again".

**Rejected.**

- **Everything in user mode.** Fuchsia's kernel has no drivers at
  all; that fits a microkernel designed for it. Our kernel frameworks
  (network stack, block layer, graphics, sound) are in the kernel,
  the boot path must work without services, and Linux parity for the
  fast classes is easier in the kernel. User mode is for the classes
  where it is cheap.
- **An interface definition language with generated bindings** for
  every driver-to-driver interface. It pays when many languages and
  independently versioned components meet. Here both sides are
  Pascal from one tree; the protocol records in
  `shared/Abi.Drivers.inc`, with generated C headers and layout tests,
  give versioning without a new compiler. To be revisited if the
  protocol grows past what records express comfortably.
- **Capability routing declared per component for every service a
  driver uses.** Our manifest lists rights for the grant and the ports
  a host may connect to; a full routing graph is more than a handful
  of driver hosts need.
- **Bind rules compiled to bytecode.** Conditions in the manifest are
  evaluated directly.

## seL4, Genode, MINIX 3 and QNX

Sources: the seL4 device driver framework's repository and design
document; Genode Foundations, the device drivers chapter; the MINIX 3
papers on driver recovery (Herder, Bos, Gras, Homburg, Tanenbaum:
"MINIX 3: a highly reliable, self-repairing operating system", ACM
SIGOPS Operating Systems Review 40(3), 2006, and "Failure resilience
for device drivers", DSN 2007); QNX's library reference for
`InterruptAttachEvent` and its documentation of resource managers and
the high availability manager. (The MINIX 3 wiki could not be reached
while writing; the papers are cited from memory of their content and
should be rechecked for details before being relied on.)

**How they work.**

- **seL4** gives a process nothing by default. A driver holds
  capabilities to exactly its device's frames, to an IRQ handler
  object that delivers a notification and must be acknowledged before
  the interrupt fires again, and nothing else. The **seL4 device
  driver framework** builds I/O paths from small components (a driver,
  virtualisers that multiplex clients, copiers) connected by
  **shared-memory queues with notifications**, each queue having one
  producer and one consumer, so no locks cross a trust boundary. Its
  authors describe the network class as mature and the others as
  experimental.
- **Genode** routes all device access through a central **platform
  driver**: a device driver opens a session and receives only the
  devices its configured policy names; memory-mapped registers, ports
  and interrupts come through that session, and the platform driver
  "provides the means to allocate DMA buffers", with the IOMMU
  confining each device where the kernel supports it. Policy (which
  driver gets which device) is configuration given by the driver's
  parent, not code in the driver.
- **MINIX 3** runs drivers as processes watched by the
  **reincarnation server**, which notices exits and missing
  heartbeats and restarts the driver from a fresh copy, with policy
  scripts per driver. Clients above are told and recover: the file
  server re-sends pending block requests, so a disk driver crash is
  invisible to applications; network drivers recover because the
  protocols retransmit; character device clients see an error. A
  **data store** server keeps state that a restarted component reads
  back.
- **QNX** drivers are ordinary processes ("resource managers") that
  register a path and answer messages. `InterruptAttachEvent`
  delivers an interrupt as an event to a thread, with the kernel
  masking the interrupt until the thread unmasks it. The **high
  availability manager** watches processes with heartbeats and
  restarts them under configured conditions.

**Adopted.**

- **No ambient authority; a per-device grant** (seL4, Genode).
- **DMA buffers allocated through the grant**, never chosen by the
  driver (Genode).
- **Mask, deliver, acknowledge** for level interrupts (seL4, QNX).
- **Single-producer, single-consumer queues with notifications**
  (seL4 device driver framework) for request rings.
- **Restart from a fresh copy, with limits and backoff; heartbeats
  for idle drivers** (MINIX 3, QNX).
- **Per-class recovery semantics**, exactly MINIX 3's observation:
  block requests can be re-sent, network packets dropped, character
  streams can't be replayed. Our table in the user-mode note is that
  observation extended to the other classes.
- **A place for a restarted driver's state** that outlives it (MINIX
  3's data store): the restart record, kept by the relay.
- **Policy as configuration from outside the driver** (Genode): which
  driver, which mode, which host group, which devices need user
  approval are settings of the driver service.

**Rejected.**

- **A microkernel.** Our kernel is monolithic and stays so; the
  boundary is drawn per driver, not for the whole I/O system.
- **Formal verification** of drivers or the framework. Out of reach;
  the checking mode, fuzzing and replay tests are our substitutes.
- **One component per function** in every I/O path (driver,
  virtualiser, copier as separate processes). Each hop is a context
  switch. Our relay does the multiplexing and copying in the kernel,
  where the class frameworks already are.
- **Drivers registering paths in the file namespace themselves**
  (QNX resource managers). Class devices are published by the kernel's
  frameworks, so naming, permissions and events are uniform.

## Haiku and Redox

Sources: Haiku's device manager documentation and USB Kit; the Redox
book's chapters on drivers and schemes (the Redox page refused
automated fetching while writing and is cited from memory).

- **Haiku** has a kernel device manager with a node tree: drivers are
  kernel add-ons that register nodes with attributes, and the manager
  asks candidate drivers `supports_device`, which returns a score.
  Drivers run in the kernel. Applications can talk to USB devices
  directly through the USB Kit. *Adopted:* nothing new beyond the
  probe score and raw USB access, both shared with other systems.
  Haiku is a useful check that a node tree with attributes is enough
  for a desktop system written by a small team.
- **Redox** runs drivers as user-space daemons. A PCI daemon reads
  configuration files that match on class, vendor and device and
  starts the driver named there; drivers reach interrupts and physical
  memory through **schemes**, resource namespaces served by the
  kernel or by other daemons, and expose their own devices as schemes
  in turn. *Adopted:* confirmation of two choices made for other
  reasons: a declarative match file per driver read by a user-space
  launcher, and interrupts as something a driver waits on like a
  file. *Rejected:* a scheme per driver as the client interface
  (clients would depend on each driver's own protocol; our classes
  give one interface per kind of device), and a general
  physical-memory resource a driver opens by address (our grants name
  resources by index, never by address).

## Linux's newer pieces

Linux is the reference for hardware behaviour, so its own recent
framework work matters most. Sources are in the Linux 7.3.7 tree.

**devlink health reporters** (`net/devlink/health.c`,
`Documentation/networking/devlink/devlink-health.rst`). A driver
registers named reporters, each with optional `diagnose`, `dump` and
`recover` routines, a grace period between automatic recoveries, and
counters; user space can trigger each by hand. *Adopted in full* as
our health reporters (main note), generalized from network devices to
every driver. It is the piece that lets recovery be lighter than a
restart: a Wi-Fi driver's "firmware" reporter restarts firmware, and
only if that fails does the framework's ladder go on to reset the
device and restart the driver. It also gives bug reports their
content: the dump.

**Device links and `fw_devlink`** (`drivers/base/core.c`,
`Documentation/driver-api/device_link.rst`). Links record that a
consumer depends on a supplier, and order probing, suspend, resume,
shutdown and runtime power accordingly; `fw_devlink` creates them
automatically from firmware references before drivers probe.
*Adopted* as dependency links, created by the bus drivers from ACPI
and device-tree references (main note, "Dependencies between
devices").

**Deferred probe** (`drivers/base/dd.c`,
`Documentation/driver-api/driver-model/driver.rst`). A probe that
finds a resource missing returns a "defer" code and is retried each
time any other driver binds. *Adopted in a narrower form:* a driver's
`StartDevice` may answer "waiting for supplier X", which creates a
link and parks the node until X starts. *Rejected:* retrying
everything whenever anything binds. It hides ordering bugs, costs boot
time, and at the end leaves a list of devices that never probed with
no reason attached; with links, each waiting node names what it waits
for.

**Runtime PM** (`drivers/base/power/runtime.c`,
`Documentation/power/runtime_pm.rst`). Use counts, autosuspend
delays, parent and supplier rules, and callbacks for suspend, resume
and idle. *Adopted* (main note, "Power management"); the callbacks
and counting rules follow Linux closely because translated drivers
call them in the same places.

**The auxiliary bus** (`drivers/base/auxiliary.c`,
`Documentation/driver-api/auxiliary_bus.rst`) and MFD cells. One
driver creates named sub-devices for parts of its hardware, and other
drivers bind to them. *Adopted* as function sub-nodes.

**Managed resources** (`drivers/base/devres.c`,
`Documentation/driver-api/driver-model/devres.rst`): the draft's
ledger.

**VFIO and iommufd** (`drivers/vfio/pci/vfio_pci_core.c`,
`Documentation/driver-api/vfio.rst`, `drivers/iommu/iommufd/`,
`Documentation/userspace-api/iommufd.rst`). The kernel's way to hand
a whole PCI device to user space safely: regions to map, interrupts
as event descriptors, a reset call, and DMA only to memory the
process pinned and mapped into the device's IOMMU address space, with
isolation at the granularity of IOMMU groups. *Adopted* as the model
for PCI device grants, with one difference: VFIO virtualizes
configuration space for a guest, while our grant applies a write
policy per register, since the driver is ours, not a guest's.
*Rejected:* UIO (`drivers/uio/`, `Documentation/driver-api/uio-howto.rst`),
which maps registers and delivers interrupts but has no answer for
DMA.

**io_uring** (`io_uring/`), **ublk** (`drivers/block/ublk_drv.c`,
`Documentation/block/ublk.rst`) and io_uring command pass-through
(`io_uring/uring_cmd.c`, `drivers/nvme/host/ioctl.c`). Shared
submission and completion rings between kernel and process, and on
top of them a block device served from user space. *Adopted:* the
ring design for the relay; ublk as the existence proof that a
user-space block driver can be fast enough when requests are batched
through rings. *Not adopted now:* io_uring as a general asynchronous
system call interface for applications. That is a system call design
question, not a driver framework one.

**Rust for Linux** (`rust/kernel/device.rs`, `devres.rs`,
`revocable.rs`, `driver.rs`, `pci.rs`, `Documentation/rust/`). Its
driver abstractions encode rules in types: a device reference is
"bound" only inside callbacks where the driver is known to be bound;
resources such as register mappings are wrapped so that access after
unbind is impossible (`Devres` over `Revocable`); registrations are
objects whose drop unregisters. Pascal can't check these at compile
time, but the rules themselves are worth having:

- **Access to a device is revoked at unbind, not just discouraged.**
  When a node is fenced or its driver stopped, the framework swaps
  the driver's register mappings for a **fence page** (reads return
  all ones, as a removed PCI device's do; writes go nowhere), so a
  late thread of the old driver can't touch hardware that the new
  instance now owns. Drivers already have to cope with all-ones
  reads because of surprise removal.
- **A "bound device" context** passed to every driver callback and
  required by every KPI routine that touches hardware; outside a
  callback it isn't valid, and in checking mode using a stale one is
  reported with a back trace.
- **Registrations as owned objects:** this is the ledger.
- **Register access through generated, typed accessors** (the AMD
  graphics driver's `AmdGpu.Reg.*` units already are tables of this
  kind), bounds-checked in checking mode.

*Rejected:* writing drivers in a second language to get the checks at
compile time. The project is a Pascal system; the dynamic checks and
the process boundary are our tools.

**Also noted in Linux:** the `drm_panic` screen and the "wedged"
device event in graphics (adopted in the class survey's GPU entry);
`hid-bpf` (answered by user-mode HID drivers); live patching
(rejected: hot swap of whole driver modules covers the need);
`dynamic debug` (adopted as `driver.log=` with per-unit switches
through the existing logging channels).

## Ideas considered and rejected, in one place

| Idea | From | Why not |
|---|---|---|
| Stable binary interface for kernel-mode drivers | Windows | permanent cost; the project builds its own drivers. Stable only at the user-mode boundary |
| All drivers in user mode | Fuchsia, MINIX 3, QNX, Redox, seL4 systems | boot path without services; kernel frameworks; parity for fast classes |
| Interface definition language and generated bindings | Fuchsia FIDL, I/O Kit's generated DriverKit interfaces | one language, one tree; ABI records with layout tests suffice for now |
| Per-component capability routing graphs | Fuchsia | more than a few driver hosts need |
| Bind programs compiled to bytecode | Fuchsia | declarative conditions are enough and are inspectable |
| Probing every loaded driver against every device | FreeBSD, classic Linux probe | needs all drivers loaded; index first, probe to break ties |
| Retry-everything deferred probe | Linux | hides ordering, leaves unexplained failures; explicit waits on named suppliers instead |
| Driver veto of stop and remove | Windows | no resource rebalancing planned |
| Install scripts in the driver description | Windows INF | the package manager installs; the manifest describes |
| Drivers inside application bundles | macOS | drivers are packages |
| C++-style driver class hierarchies | I/O Kit | fragile base classes; records of routines |
| A generic object registry with arbitrary dictionaries | I/O Kit | flat typed node properties |
| One process per I/O path component | seL4 device driver framework | a context switch per hop; the relay multiplexes in the kernel |
| Drivers naming themselves in the file namespace | QNX, Redox | class devices give uniform naming, permissions and events |
| Opening physical memory by address | Redox, Linux `/dev/mem`, UIO | grants name resources by index |
| UIO-style user drivers without DMA control | Linux | no DMA safety |
| Formal verification | seL4 | out of reach |
| A second language for compile-time driver safety | Rust for Linux | a Pascal system; runtime checks and processes instead |
| Live patching of functions | Linux | module hot swap covers it |
| SR-IOV and device pass-through to guests | Linux, Windows | not a hypervisor |

## Sources

Linux 7.3.7 source tree: the paths named in each section.

Public documentation of other systems. "Fetched" means the page was
read while this note was written; the others are standard references
cited from memory and marked as such above.

| System | Document | Address | Fetched |
|---|---|---|---|
| Windows | UMDF driver host process | `https://learn.microsoft.com/en-us/windows-hardware/drivers/wdf/umdf-driver-host-process` | yes |
| Windows | Using device pooling in UMDF drivers | `https://learn.microsoft.com/en-us/windows-hardware/drivers/wdf/using-device-pooling-in-umdf-drivers` | yes |
| Windows | Windows Driver Frameworks; Plug and Play; power management; Driver Verifier; WHEA; timeout detection and recovery; driver package isolation | under `https://learn.microsoft.com/en-us/windows-hardware/drivers/` (`wdf/`, `kernel/`, `devtest/driver-verifier`, `whea/`, `display/timeout-detection-and-recovery`, `develop/driver-isolation`) | no |
| macOS | DriverKit; System Extensions | `https://developer.apple.com/documentation/driverkit`, `https://developer.apple.com/documentation/systemextensions` | no (the page did not render for the fetcher) |
| macOS | I/O Kit Fundamentals (matching, power management) | `https://developer.apple.com/library/archive/documentation/DeviceDrivers/Conceptual/IOKitFundamentals/` | no |
| FreeBSD | Architecture Handbook, "Newbus" | `https://docs.freebsd.org/en/books/arch-handbook/newbus/` | yes |
| FreeBSD | `devd(8)`, `driver(9)`, `kobj(9)`, `DEVICE_PROBE(9)` | `https://man.freebsd.org/` | no |
| Fuchsia | Driver framework | `https://fuchsia.dev/fuchsia-src/concepts/drivers/driver_framework` | yes |
| Fuchsia | Driver binding | `https://fuchsia.dev/fuchsia-src/concepts/drivers/driver_binding` | yes |
| Fuchsia | Drivers and nodes; composite nodes; RFC 0126 driver runtime | `https://fuchsia.dev/fuchsia-src/concepts/drivers/drivers_and_nodes`, `https://fuchsia.dev/docs/contribute/governance/rfcs/0126_driver_runtime` | no |
| seL4 | seL4 device driver framework (repository and design document) | `https://github.com/au-ts/sddf`, `https://trustworthy.systems/projects/drivers/sddf-design.pdf` | repository page yes; design document no |
| Genode | Genode Foundations, "Device drivers" | `https://genode.org/documentation/genode-foundations/23.05/components/Device_drivers.html` | yes |
| MINIX 3 | Herder et al., SIGOPS OSR 2006 and DSN 2007; the MINIX 3 developers' guide | `https://wiki.minix3.org/` | no (site did not answer) |
| QNX | `InterruptAttachEvent()` | `https://www.qnx.com/developers/docs/8.0/com.qnx.doc.neutrino.lib_ref/topic/i/interruptattachevent.html` | yes |
| QNX | Resource managers; high availability framework | `https://www.qnx.com/developers/docs/` | no |
| Haiku | Device manager and driver documentation; USB Kit | `https://www.haiku-os.org/docs/` | no |
| Redox | The Redox book: drivers, schemes | `https://doc.redox-os.org/book/` | no (refused automated fetching) |
