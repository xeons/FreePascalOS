# USB4 and Thunderbolt

<!-- summary: the host interface driver, control packets, the software connection manager, tunnels, PCI hot plug, the usb4 command and Control Panel page -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

USB4 (and Thunderbolt 3 and 4, which it grew out of) carries USB 3,
PCIe and DisplayPort over one USB-C cable as *tunnels*: a router in the
computer (the *host router*) and one in each dock, display or drive
(*device routers*) pass packets of each protocol along *paths* set up in
their adapters. Someone has to find the routers, configure them and set
the paths up: the *connection manager*. On older Intel machines it is
firmware in the controller (Linux calls it ICM); since USB4 the
operating system may run it in software, which is what this one does.

The machines it was written for:

- the Framework Laptop 16 (AMD Ryzen 7040, Phoenix): two USB4 host
  routers, PCI 1022:1668 and 1022:1669 (C7:00.5 and .6), with their
  xHCI controllers at C7:00.3 and .4 and PCIe root ports 00:03.1 and
  00:04.1 for the PCIe tunnels. AMD's routers have no firmware
  connection manager: without software nothing but USB 2 and the
  firmware's DisplayPort alternate mode works on those ports.
- the MSI Raider GE76 (Alder Lake-P): an Intel Thunderbolt 4 host
  router 8086:463E at 00:0D.2, its xHCI at 00:0D.0 and its PCIe root
  port 00:07.0 (buses 04-2D, hot plug capable). Intel's firmware
  connection manager runs until the operating system takes the domain
  over through _OSC.

Sources: the USB4 specification (version 1.0 and 2.0: control packets,
configuration spaces, router operations, paths and tunnels) and Intel's
public register descriptions of the host interface. The Linux driver
(drivers/thunderbolt, GPL-2.0-only) was read for behaviour only (which
quirks real hardware needs, which order works); no code was taken from
it. Nothing here comes from closed drivers.

## Pieces

Everything is in kernel/drivers/usb4, in small units by layer:

| Unit | What it does |
| --- | --- |
| Usb4.Checksums | CRC-32C of control packets, the DROM's CRC-8 |
| Usb4.Routes | routes (a router's address: one byte per hop), depth, parent |
| Usb4.ControlPackets | encoding and decoding control packets |
| Usb4.Registers | every register offset and field used |
| Usb4.NhiRings | the host interface's descriptor rings, as plain logic |
| Usb4.Topology | routers, adapters, links and HopIDs in use |
| Usb4.Access | configuration reads and writes through any transport |
| Usb4.Capabilities | walking a router's and an adapter's capability lists |
| Usb4.Drom | parsing a router's DROM (vendor and device names, UID) |
| Usb4.RouterOperations | router operations (DROM read, buffers, DP resources) |
| Usb4.RouterSetup | identity, adapters, enumeration and configuration |
| Usb4.Links | lane state, bonding, link speed and width, port reset |
| Usb4.Paths | planning, activating and tearing down paths |
| Usb4.Tunnels | PCIe, USB3 and DisplayPort tunnels as state machines |
| Drivers.Usb4HostInterface | the PCI driver of the host interface (NHI) |
| Usb4.ControlChannel | requests and answers over ring 0, hot plug events |
| Usb4.FirmwareHandover | the _OSC calls that hand the domain over |
| Usb4.Report | what userland reads (hardware data items 12-14) |
| Usb4.Domains | a domain's state, the policy, approvals, the log |
| Usb4.TunnelManager | which tunnels each device gets, bandwidth |
| Usb4.ConnectionManager | the threads: start-up, host reset, hot plug |

Everything below Drivers.Usb4HostInterface talks to routers only through
a TUsb4Access record (read, write, delay, clock, upstream adapter), so
the host test (tools/Usb4Test, `make usb4-test`) runs the same code
against a simulated domain of three routers.

Elsewhere: Io.PciHotplug (kernel/io) finds what appears behind a PCIe
hot plug port once a PCIe tunnel is up, Io.Pci gained a rescan of one
bus and functions marked removed.

## The host interface

**Finding it.** Drivers.Usb4HostInterface takes every PCI function of
class 0C/03/40 (USB4 host interface; Thunderbolt 3 NHIs share it). BAR0
must be at least 256 KiB. Up to four are driven (the Framework has two).

**Power.** The function is put in D0 through its power management
capability. Intel's controllers since Ice Lake (device ids 8A17, 8A0D,
9A1B, 9A1D, 9A1F, 9A21, 463E, 466D, A73E, A76D, 7EB2, 7EC2) are kept
powered by the firmware only while told to: *force power* sets bit 1 of
VS_CAP_22 (config space FCh) with the DMA delay 22h in bits 31:24, then
waits up to a second (350 polls of 3 ms) for VS_CAP_9 (C8h) bit 31
saying the firmware is ready. Their LTR values (VS_CAP_16, E4h, low 16
bits) are copied into both halves of VS_CAP_15 (E0h). AMD's need
nothing.

**Registers.** CAPS (39640h): HopIDs in bits 9:0, the interface's
version in bits 23:16 (40h for USB4 version 2, which is reset through
39898h first). FW_STS (39944h) bit 0: the firmware connection manager
runs (looked at on Intel only). Every ring interrupt is masked
(38200h) and its notification cleared (37808h: AMD clears by writing
ones, Intel by reading) before the rings start.

**Rings.** Only ring 0 (HopID 0, the control path) is used: a transmit
ring at 0h and a receive ring at 8000h, 16 descriptors of 16 bytes,
each frame buffer 256 bytes. A descriptor holds the buffer's address,
the length (bits 11:0, CRC included on receive), the end and start of
frame PDF (15:12, 19:16) and flags (20 CRC error, 21 done, 22 request
status, 23 interrupt). The ring's producer and consumer indexes are in
its third dword (transmit: producer in 31:16; receive: the head in
15:0); TX options at 19800h and RX options at 29800h turn the ring on
(bit 31), raw mode off and, for receive, every PDF accepted (mask
FFFFFFFFh at +4). Usb4.NhiRings is the ring logic without the
hardware; the host test runs it.

**Interrupts.** MSI-X if the function has it (vector 0 for ring 0's
transmit and receive; the IVR at 38C40h maps ring interrupts, 4 bits
each, transmit index = HopID, receive index = HopID count + HopID),
else MSI, else polling every 5 ms. Interrupt throttling (38C00h) is set
to 128 us. The handler signals the domain's event; everything else
happens in the thread.

**Suspend.** Suspend to idle keeps the power: the host interface, the
routers and the tunnels are left as they are, and the devices behind a
PCIe tunnel take part in suspend to idle like any other (their records
are in the PCI table, their drivers registered power handlers and the
D3hot permission when they started). Suspend to RAM loses everything
below the host interface: the power handler (bus stage) stops the rings
before; on resume it powers the function up again (force power on
Intel), marks every PCI function behind a hot plug port whose link is
down as removed (Io.PciHotplug's ForgetPciHotplugFunctionsWithoutLink,
before the drivers' stage, so NVMe and xHCI leave the vanished devices
alone), restarts the rings and marks the domain Resumed. The
connection manager then starts over from the host router; the devices
come back as new PCI functions with fresh driver instances.

## Control packets

Every packet is a run of big-endian dwords followed by a CRC-32C over
them (big-endian too). The first two dwords are the route: high (bit 31
set in answers from a router), then low; each byte is the adapter to
leave by at that depth, so 0 is the host router and 301h is "adapter 1
of the host router, then adapter 3 of the router below".

| PDF | Packet | Body after the route |
| --- | --- | --- |
| 1 | read request / answer | address dword: offset 12:0, length 18:13, adapter 24:19, space 26:25 (0 path, 1 adapter, 2 router, 3 counters), sequence 28:27; the answer carries the data |
| 2 | write request / answer | the same, then the data |
| 3 | notification | event code 7:0, adapter 13:8; event 7 with bits 31:30 is the acknowledgement of a hot plug event |
| 4 | notification acknowledgement | |
| 5 | hot plug event | adapter 5:0, unplug bit 31 |

A request waits 100 ms for its answer and is sent up to four times, the
sequence number being the try. An error notification answering a
request ends it: "no router there" (events 0 and 0Fh) as NotConnected,
others as a router error. At most 60 dwords travel in one request; the
Access layer splits longer ones.

**Events.** Hot plug events are acknowledged at once (PDF 3 with the
plug bits, or the router sends them again) and queued for the domain's
thread (32 deep). Notifications that ask for an acknowledgement
(events 20h-27h) get one.

## Handing the domain over

Usb4.FirmwareHandover asks the firmware, with the AML interpreter
locked:

1. the platform-wide _OSC (UUID 0811B06E-4A27-44F9-8D60-3CBBC22E7B48,
   revision 1) with "native USB4 support" (bit 18): first as a query,
   then for real when the firmware agrees;
2. the USB4 _OSC (UUID 23A0D13A-26AB-486C-9C5F-0FFA525A575A, revision
   1) asking for USB3 (bit 0), DisplayPort (1), PCIe (2) and
   inter-domain (3) tunneling; what comes back is what may be tunneled.

The result: no ACPI (device tree machines), no _OSC (the method is not
there), refused, the USB4 call failed, or granted with the controls.

If the firmware refuses and its own connection manager runs (FW_STS bit
0, Intel), the domain is *left to the firmware*: nothing is touched,
the devices work as the firmware sets them up. If it refuses and no
firmware connection manager runs, the domain is still set up, and only
the tunnel kinds that need nobody's grant (none, when an _OSC exists)
are made: the routers are listed but get no tunnels. Without ACPI or
without the methods, everything may be tunneled.

## The connection manager

**Threads.** StartUsb4 (from Io.Startup, after NVMe and xHCI have
registered for hot plugged functions) starts a thread "Usb4Start" that
finds the host interfaces, and one "Usb4Domain" thread per interface.
Boot waits for none of it. `usb4=off` on the kernel command line keeps
the host interfaces untouched.

**The host router** (route 0) is read: its identity (vendor, device,
USB4 version), its adapters and their capabilities, its upstream
adapter (the one the host interface hangs from), then enumerated (its
route, depth and topology ID written) and its DROM tried for the names.
USB4 version 1 host routers are then reset as Linux does: each USB4
port's lane 0 gets a downstream port reset, every USB3, PCIe and DP
adapter is disabled, and every path entry from HopID 8 up is cleared.
Whatever the firmware had set up is gone (devices come back as new
connections); the events the reset itself caused are dropped, and any
PCI functions the firmware's PCIe tunnels had shown are marked removed
by a rescan. Then hot plug events are turned on on every lane adapter.

**A connection** (HandleConnect, for each USB4 port whose link is up,
and on each plug event):

1. wait up to a second for lane 0 to reach CL0 and, on USB4 routers,
   unlock the port (ADP_CS_4 bit 31 clear);
2. read the new router's upstream adapter (any read answers with the
   adapter it came in on), then its identity and adapters;
3. enumerate it: route, topology ID valid, then ROUTER_CS_5 (the
   connection manager's USB4 version, hot plug acknowledgements, the
   router's sleep wake bits) and wait for router ready;
4. read its buffer allocation (router operation 7) on USB4 routers;
5. bond the lanes when both ends' lane 1 adapters are up: lane bonding
   requested on lane 0 of both ends (LANE_ADP_CS_1 bit 18), wait for
   the link width to reach 2, then the upstream lane 1 adapter's hops
   follow lane 0;
6. read the link's generation, width and speed (Gen 2 10 Gb/s, Gen 3 20
   Gb/s per lane, Gen 4 40) and mark the link configured (USB4 port
   capability, "configured" bit on both ends);
7. set configuration valid (ROUTER_CS_5 bit 31) and wait for it to be
   taken;
8. turn hot plug events on on its own downstream lane adapters, read
   its DROM (in 16-byte pieces through router operation 0, three
   tries each) for the vendor and device names, its UID and its USB4
   product ids;
9. log it and set up its tunnels; then the same for every router below
   it whose link is up.

A failure at any step is logged with the reason ("usb4: router 301:
lane bonding: timed out") and the device is left as it is; the next
step or the next device goes on.

**An unplug** (a hot plug event with the unplug bit on a lane adapter
with a router below, whose link is really down) marks that router and
everything below it unplugged, tears down every tunnel through them,
forgets their approvals and removes them. A tunneled PCIe link going
down makes Io.PciHotplug mark the functions behind it removed.

**The loop.** Between events (every 250 ms at most) the thread polls
DisplayPort tunnels waiting for the display, rescans PCIe hot plug
ports while a new PCIe tunnel's link trains (up to 5 s), and applies a
changed policy or new approvals.

## Paths and tunnels

**HopIDs.** A path goes from an input adapter to an output adapter of
each router on the way, entering with one HopID and leaving with
another. HopIDs below 8 are reserved; Usb4.Topology hands out free ones
per adapter (input and output separately, up to the adapter's maximum)
and takes them back.

**Path entries.** Each hop is written in the input adapter's path
space at 2 dwords per HopID: the output HopID, the output adapter, the
initial credits, valid (bit 31 of the first dword), then the priority,
weight, and the ingress and egress flow control and shared buffering
bits. Credits: on lane adapters of routers with a buffer allocation
(USB4, router operation 7) PCIe takes what the adapter has left, at
most the router's PCIe maximum and at least 6, USB3 the router's USB3
figure and DP AUX its minimum; DP video gets no initial credits but
non-flow-controlled buffers (the router's DP main minimum). Without an
allocation (Thunderbolt 3) PCIe and USB3 get 16 credits on a lane
adapter (32 when bonded) and 7 on a protocol adapter, AUX 1, video up
to 12 spare buffers. A path is activated from the
far end inwards so no packet arrives before the hop that takes it.

**PCIe.** Between a PCIe downstream adapter of the router above
(the host router's or a dock's) and a device router's PCIe upstream
adapter: one path each way (HopID 8 at the PCIe adapters, priority 3,
weight 1). On USB4 routers the upstream adapter's LTSSM is waited for
in Detect first; the up adapter is enabled (ADP_PCIE_CS_0 path enable)
before the down one. Torn down the other way round.

**USB3.** The same shape with the USB3 adapters (priority 3, weight 2).
Bandwidth is allocated on the host router's USB3 downstream adapter:
the connection manager requests the right to change it (CMR), waits for
the host controller's acknowledgement (HCA), writes the allocation (at
the adapter's scale; 90% of the adapter's maximum rate, at least 900
Mb/s up and down, less if the links have less left) and releases it.
The USB3 down adapter is enabled before the up one.

**Which adapters.** A USB4 port of a router and the USB3 and PCIe
downstream adapters that go with it are matched by order: the n-th USB4
port has the n-th USB3 downstream and the n-th PCIe downstream adapter.
This is what Linux does and what both laptops' routers follow.

**DisplayPort.** From a DP IN adapter of the host router to a DP OUT
adapter of any router with a display attached (ADP_DP_CS_2 hot plug
detect, bit 6). The DP IN must be free: no tunnel uses it, and on USB4
routers the router operation "query DP resource" says it is not in use
by the firmware's alternate mode; it is then allocated. Three paths:
video one way, AUX each way. Before the paths: the connection manager
handshake on USB4 routers (DP_STATUS_CTRL CMHS), then the DP IN's and
DP OUT's capabilities (maximum link rate and lanes) are exchanged and
the lower of each is written; when the links between them have less
bandwidth left than the stream needs (rate x lanes x 8/10), the rate
and then the lanes are lowered until it fits. Then the paths, the video
and AUX enables on both adapters, and the tunnel waits (up to 12 s) for
the DP IN to say the display's capabilities were read (DPRX done); the
graphics driver drives the stream from there. A DP OUT's own hot plug
events (or a "DP connection change" notification) add and remove the
tunnel when a display is plugged into a dock later.

**Bandwidth.** Each link gives Gb/s per lane x lanes, less 10%, each
way. The tunnels through a link are subtracted (USB3 its allocation,
DisplayPort its stream; PCIe takes what is left and is not counted).

## Who decides what is tunneled

A PCIe tunnel lets a device read and write the computer's memory
(bus-mastering DMA), so the policy decides what is made automatically:

| Policy | USB3 | DisplayPort | PCIe |
| --- | --- | --- | --- |
| never | no | no | no |
| ask (the default) | yes | yes | after approval |
| always | yes | yes | yes |

Under every policy each router is logged with its names and UID.
Approval is per device (its UID, or every device connected now) and
lasts until it is unplugged; nothing is stored, and there are no keys
or challenge-response (Thunderbolt's "secure" level): an approved
device is trusted by what it says it is. The IOMMU is not set up for
the tunneled devices yet.

The policy is kept in the system's settings as Devices/Usb4Tunnels and
given to the kernel at every boot by the settings service; the kernel
option `usb4tunnels=never|ask|always` overrides it (and the setting
cannot change it then).

Kernel interface: SetPlatformControl code 6 (PlatformControlUsb4Policy,
value Usb4TunnelPolicy*) and 7 (PlatformControlUsb4Approve, value a
UID, 0 for every device), root only. Userland asks the settings service
(requests 30 SystemRequestSetUsb4Policy and 31
SystemRequestApproveUsb4Device, administrators only).

## PCI hot plug below a tunnel

Io.PciHotplug looks at every PCIe port with the hot plug capable bit
(Slot Capabilities) whose link is active (Link Status bit 13) and has
no functions below it:

1. bus numbers are given depth-first from the port's secondary bus
   within its subordinate range (the last bridge on a bus gets what is
   left, for what may be plugged into it later);
2. every BAR below is sized (the usual write-ones test);
3. each bridge's memory and prefetchable windows are measured bottom
   up (1 MiB granularity, aligned to the largest BAR; a hot plug
   capable bridge below gets at least 2 MiB of each for later);
4. memory is assigned inside the port's own windows as the firmware
   left them (the GE76's root port 00:07.0 has 76000000-821FFFFF and a
   64-bit prefetchable 6210000000-622BFFFFFF; the Framework's tunnel
   ports have windows of their own); prefetchable BARs go to the
   prefetchable window when there is one;
5. bridges get bus mastering and memory decoding, then every function
   gets a device node and the device manager binds drivers to them as
   at boot (NVMe, xHCI, any driver with a matching rule:
   [device-nodes.md](device-nodes.md), "PCI hot plug").

When a port's link goes down with functions below it, they are marked
removed: Io.Pci's lookups, its configuration save and restore and the
D3hot list skip them, and the NVMe and xHCI power routines do nothing
for a removed function. A function found again gets a new record (the
old one stays removed for whatever driver still holds it; only a full
table reuses one). Their drivers are
not stopped yet: a drive unplugged while mounted fails its requests.

## Diagnostics

**The log** ("usb4:" lines), in the order they appear:

```
usb4: host interface c7:00.5 1022:1668 (generic USB4), version 1, 64 hops, control rings 16+16 x 256 bytes, MSI-X, power on, firmware status ...
usb4: firmware handover (_OSC): granted, tunneling controls f, firmware connection manager not running
usb4: host router 1022:1668 USB4 version 1, 15 adapters, upstream 7, UID ...
usb4:   adapters: 1=lane(USB4 port) 2=lane 3=lane(USB4 port) 4=lane 5=DP IN 6=DP IN 7=host interface 8=PCIe down ...
usb4: device router 1 8087:0b26 USB4 version 1, ..., "Framework Dock", link Gen 3 x2 (40 Gb/s)
usb4: USB3 tunnel 0/16 -> 1/17: up, 9000/9000 Mb/s down/up
usb4: router 1: PCIe tunnel waits for approval (usb4 approve, or the Control Panel)
usb4: DisplayPort tunnel 0/5 -> 1/11: up, waiting for the graphics driver to read the display, 8100 Mb/s x4
pci: hot plug below 00:07.0: 3 functions, buses 04-06
pci: hot plugged 05:00.0 144d:a80a class 010802, driver started
```

A failure says what was being done and why ("router 1: lane bonding:
timed out", "the host router does not answer configuration reads:
transport failed"). The host interface line says "power firmware not ready"
when Intel's force power got no answer.

**The usb4 command** lists every domain (host interface, state,
handover, policy), its routers as a tree (names, link, PCIe waiting)
and its tunnels; `usb4 -v` adds the host interface's counters
(interrupts, frames, damaged frames, requests, retries, failures) and
each router's UID, ids and adapters. `usb4 policy [never|ask|always]`
and `usb4 approve [UID]` go through the settings service.

**The Control Panel** page "Thunderbolt and USB4" lists the connected
devices (name, link, PCIe state), has "Allow PCIe..." for a device
waiting for approval (with a warning, an administrator's password),
the policy ("When a device is plugged in"), and the host interfaces'
state. It refreshes every second while shown.

**Hardware data** items 12 (TAbiUsb4Domain), 13 (TAbiUsb4Router) and
14 (TAbiUsb4Tunnel) are readable by anyone (Sys.Usb4 reads them all).

## Testing

`make usb4-test` builds tools/Usb4Test on the host against the same
units: CRC-32C vectors, packets compared with ones computed separately,
DROM images (good, bad CRCs, truncated), the ring logic, and a
simulated domain (a host router, a dock, a drive behind it) driven
through enumeration, bonding, paths and PCIe, USB3 and DisplayPort
tunnels, failures and unplugs. The host interface driver, the control
channel, the firmware handover, the connection manager's threads and
PCI hot plug need the hardware: in QEMU (which has no USB4 controller)
they only show that nothing else changes.

On the real machines, these lines show each step worked: the host
interface line (power and interrupts), the handover line (granted, or
left to the firmware on the GE76 if its firmware refuses), the host
router and adapter lines, a device router line with its names and
link, the tunnel lines, and for a PCIe dock or drive the `pci: hot plug
below` line followed by the driver's own (nvme, xhci).

## Not done yet

- Time synchronisation (TMU) and the low power link states (CL0s, CL1,
  CL2): links stay in CL0.
- Inter-domain connections (two computers cabled together, XDomain).
- DisplayPort bandwidth allocation mode (USB4 v1 DPTX-driven), and
  DisplayPort tunnels from a device router's DP IN.
- USB4 version 2 specifics (Gen 4 asymmetric links, the version 2 host
  reset).
- Stopping drivers of hot plugged PCI functions on unplug; IOMMU
  protection for tunneled devices.
- Windows for hot plug ports the firmware left without memory: the
  rescan uses only what the firmware gave the port.
- Thunderbolt 3 device routers behind a Thunderbolt 3 host (no USB4
  host router): the code is meant for USB4 hosts; TB3 devices behind
  them work as far as the shared parts go.
