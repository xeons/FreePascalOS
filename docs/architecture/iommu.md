# DMA remapping (the IOMMU)

<!-- summary: DMA remapping through AMD-Vi and VT-d: domains, groups and aliases, device addresses, strict and lazy invalidation, reserved regions, faults and fencing, the iommu= option, the tests -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

An IOMMU stands between PCI devices and memory: each device's DMA
goes through page tables the kernel writes, so a device reaches only
the memory its driver handed it. The kernel drives AMD-Vi (the ACPI
IVRS table: the Framework 16's Ryzen 7040) and Intel VT-d (the DMAR
table: the MSI laptop's Alder Lake), both also used for interrupt
remapping (docs/architecture/interrupts-acpi.md, "Interrupt
remapping"). The behaviour follows Linux 7.3's `drivers/iommu` (amd,
intel, `dma-iommu.c`, `iova.c`) and `drivers/pci` (`search.c`,
`quirks.c`, the ACS checks in `pci.c`); those files are GPL-2.0-only,
so they were read for behaviour and the code written from them and the
vendors' specifications.

## The pieces

| Unit | What it does |
|---|---|
| `Firmware.IvrsTable`, `Firmware.DmarTable` | read the tables (pure, host tested) |
| `Hal.AmdIommuUnits`, `Hal.IntelIommuUnits` | the IOMMUs themselves, shared by interrupt and DMA remapping: registers, the command buffer or invalidation queue (locked, waits by an increasing number so several processors can wait), turning them on, resume |
| `Hal.AmdRemapping`, `Hal.IntelRemapping` | interrupt remapping, on the units above |
| `Iommu.PageTables` | both table formats (AMD v1, Intel second level), 2 MiB pages, cutting them, undoing a half-made mapping (pure, host tested) |
| `Io.IovaAllocator` | a domain's device addresses: top down, size aligned, limits, boundaries, reservations (pure, host tested) |
| `Io.DmaAliases` | the requester ids a function's DMA may come with, and its ACS isolation |
| `Io.DmaRemapping` | domains, groups, mapping, lazy invalidation, faults, fencing |
| `Iommu.AmdDomains`, `Iommu.IntelDomains` | the hardware side of domains |
| `Firmware.ViotTable` | where virtio IOMMUs are and which endpoints they translate: the ACPI VIOT, the device tree's `iommu-map` and `iommus` (pure, host tested) |
| `Iommu.VirtioDomains` | the virtio IOMMU (`kernel/drivers/iommu`, built in): domains as the device's, MAP and UNMAP requests, the event queue's faults |
| `Iommu.Startup` | the mode and which IOMMU; started after the PCI buses are known and before any driver |
| `Iommu.EduSelfTest` | the self test on QEMU's `edu` device |

`Io.Dma` is where drivers meet it: `GetPciDmaAttributes` puts the
function's remapping record in the attributes (`Remapping`), and in a
translated domain `AllocateDmaBuffer` gives physically contiguous
memory anywhere and maps it at a device address of the domain (aligned
as asked and to its size, below the device's limit, inside its
boundary), so `DeviceAddress` is no longer a physical address. Memory
a driver did not allocate is mapped for the transfer:
`MapDmaPhysical`/`UnmapDmaPhysical`, `MapDmaVirtual` (kernel memory
whose pages are anywhere, as one run of device addresses: AHCI's
requests), `MapDmaPageRun` (a page list: virtio-gpu's backing).
`TranslateDmaAddress` refuses in a translated domain: a driver still
handing out physical addresses fails instead of corrupting memory.

## Domains and groups

A domain is what its devices see: **identity** (physical memory as it
is: AMD's device table entry with mode 0, Intel's pass-through context
entry, or on a VT-d unit without pass-through a shared table mapping
all memory one to one), **translated** (its own table and device
address space), or **blocking** (nothing: AMD's entry with V and TV
and no IR/IW, Intel's absent context entry).

A **group** is the functions that cannot be kept apart, which share a
domain (Linux's `pci_device_group`):

- functions whose DMA can carry each other's requester ids. The ids
  of a function (`pci_for_each_dma_alias`): its own; the ones broken
  devices use (function 0: Ricoh 1180:e832/e476, Glenfly
  6766:3d40/3d41; function 1: Marvell 88SE9xxx, TTI 0642/0645, JMicron
  JMB388, Lite-On 0122; fixed 01.0: Adaptec 3405); then up the buses,
  a PCIe-to-PCI bridge's secondary bus with function 0 (except
  ASPEED's 1a03:1150), a PCI-to-PCIe or conventional bridge's own id
  (the secondary bus form for bridges that hide that they are PCIe:
  ASMedia 1080, Tundra 8113, ITE 8892/8893, Intel 244e); root,
  upstream and downstream ports pass ids through; and on AMD the
  IVRS's alias entries (the Framework's FF00-FFFF use 00A5);
- functions below a bridge whose path to the root is not isolated by
  ACS (source validation, request and completion redirect, upstream
  forwarding), joined with that bridge;
- the functions of a multifunction device without ACS.

Isolation counts Intel's root complex integrated endpoints as
isolated (`pci_quirk_rciep_acs`). Linux's other ACS quirks (older
Intel PCH root ports, AMD SB700-era bridges, some server parts) are
not taken: such ports make larger groups, which is safe.

**Policy.** In translated mode (`iommu=on`) every group gets a
translated domain except:

- graphics (class 03, virtio-gpu excepted): the Intel and AMD GPU
  drivers give the GPU physical addresses (GTT entries, buffer
  objects); they get the identity domain with a log line until they
  map through `Io.Dma`;
- the ICH10 HD Audio (8086:3a3e, Linux's `IDENTMAP_AZALIA`);
- a virtio device that does not offer `VIRTIO_F_ACCESS_PLATFORM`
  (it goes around the IOMMU: QEMU's without `iommu_platform=on`),
  which asks for the identity domain itself
  (`RequestDirectDma`);
- out of memory for a domain.

In pass-through mode (`iommu=pt`) every group sees physical memory
except functions behind hot plugged links. **Functions found by PCI
hot plug** (USB4 and Thunderbolt tunnels, `Io.PciHotplug`) are always
translated, in domains that invalidate strictly even in lazy mode, as
Linux treats untrusted devices; they are added before their drivers
start. Device ids no PCI function answers to (on AMD: the I/O APICs',
the HPET's, ACPI-named devices such as the Framework's UARTs at 00A5)
are left blocking, as Linux does for every id it does not know; none
of our drivers does DMA for them.

**Reserved regions** are never given out as device addresses: the
interrupt window 0xFEE00000-0xFEEFFFFF and every PCI memory BAR (peer
to peer, as Linux reserves host bridge windows). The firmware's
regions are mapped one to one in the translated domains of the
functions they name: Intel RMRRs (a USB controller's legacy
emulation, graphics stolen memory), the ISA bridge's first 16 MiB on
VT-d (Linux's floppy workaround), AMD IVMD unity ranges (types 20h,
21h, 22h, with their read and write bits; exclusion ranges mapped the
same way).

## Device addresses and invalidation

Device addresses come below 4 GiB first, then anywhere the device
reaches (Linux's `iommu_dma_alloc_iova`), aligned to the size rounded
to a power of two (up to 2 MiB), never page 0. AMD domains use
three-level tables (39-bit addresses; Linux's starting depth; above
the HyperTransport range, which then needs no reservation); Intel
domains four levels (48-bit) where every unit's SAGAW has it, else
three or five, no wider than the smallest MGAW. 2 MiB pages are used
where a mapping allows (Intel: SLLPS); unmapping part of one cuts it.

**Strict** (the default): an unmap invalidates the range and waits
before the device address can be given out again. AMD:
`INVALIDATE_IOMMU_PAGES` with Linux's address and size encoding and
PDE set (cut 2 MiB pages change directory entries), then
`COMPLETION_WAIT`. Intel: a page-selective IOTLB invalidation with
Linux's aligned address and mask, domain-selective where the unit has
no PSI or the mask is above MAMV, with read and write draining where
the unit offers it, then a wait descriptor.

**Lazy** (`iommuflush=lazy`, Linux's `iommu.strict=0`): unmapped
ranges are cleared from the table and queued; one domain-wide
invalidation frees up to 64 of them, at the latest 10 ms after the
first. A device may still reach a freed page during those 10 ms.
Measured by the self test on QEMU, one map and unmap of a page:
see the table under "Tests".

Mapping needs an invalidation too where the IOMMU caches absent
entries: VT-d caching mode (emulated units) and AMD's NpCache bit; a
VT-d unit without caching mode gets its write buffer flushed where it
needs it (CAP.RWBF, or the 4 Series chipset quirk). A VT-d unit that
does not snoop (ECAP.C 0) has its table, context and root writes
written back with `clflush`.

## Faults and fencing

The IOMMUs' fault interrupts are not used (there are 16 device
vectors): the "IommuFaults" thread reads the logs every 100 ms (AMD's
event log: `IO_PAGE_FAULT` with the device id, address and RW flag,
other events logged by name, an overflowed log restarted; VT-d's fault
recording registers from FRI, F cleared, then PFO, PPF and PRO). Each
fault goes to `ReportDmaFault`: the function found by its id or one of
its aliases, a log line (five a second at most per function, then a
count), the driver's handler called if it set one
(`SetDmaFaultHandler`: its recovery), and a function with no handler
whose DMA faults 32 times in a second fenced. **Fencing**
(`FenceDmaDevice`) puts the function's group in the blocking domain;
its mappings stay in its own domain, so `UnfenceDmaDevice` (after a
reset) gives it back what it had.

## The virtio IOMMU

QEMU's `virtio-iommu-pci` (and any other virtio IOMMU) is driven as
Linux 7.3.7's `drivers/iommu/virtio-iommu.c` and `drivers/acpi/viot.c`
do it (GPL-2.0-only, read for behaviour and written here from them and
the virtio specification). With no IVRS and no DMAR, `StartIommu` asks
the driver `Iommu.VirtioDomains` registered (`RegisterVirtualIommuStarter`),
which reads where the IOMMU is:

- the **VIOT**: its PCI range nodes map segments and requester ids to
  endpoint ids (`((segment - start) << 16) + id - bdf_start +
  endpoint_start`), MMIO nodes a register base to one; a node past the
  table, an empty one or a PCI or MMIO node too short ends the reading,
  an unknown type or a range naming no IOMMU is skipped (all as
  `acpi_viot_init`, with its messages);
- else the **device tree**: a PCI host's `iommu-map` (with
  `iommu-map-mask`, `of_map_id`'s arithmetic) pointing at a
  `pci1af4,1057` node under it (its `reg` gives the function), and a
  platform node's `iommus`.

The IOMMU does not translate itself. The device must offer VERSION_1
and MAP_UNMAP; INPUT_RANGE, DOMAIN_RANGE, PROBE, MMIO and
BYPASS_CONFIG are taken; a page_size_mask of 0 or a granule above 4 KiB
stops it. Requests go one at a time on the request queue, polled under
a spin lock, each status mapped as `viommu_get_req_errno` (a used
length of 0 is S_IOERR). Each endpoint is probed once: its RESV_MEM
regions (reserved and MSI) are never given out as device addresses,
and an endpoint the device answers NOENT is left out of DMA
remapping.

Domains get ids from the domain range (its first is the bypass domain
when BYPASS_CONFIG is offered). A translated domain keeps its mappings
in a page table of its own, which only the driver reads (Linux keeps
an interval tree), so the rest of `Io.DmaRemapping` is unchanged: a
mapping sends MAP with the table's access, an unmap sends UNMAP at
once (the new `UnmapRange` operation; invalidation has nothing left to
do, so lazy and strict differ only in when device addresses come
back). The identity domain is ATTACH with
`VIRTIO_IOMMU_ATTACH_F_BYPASS`, or without BYPASS_CONFIG a domain
mapping the input range one to one around the endpoint's reserved
regions; the blocking domain is a domain with no mappings (fencing
works as on the others). The device forgets a domain's mappings when
its last endpoint leaves, so the first endpoint attached again gets
them sent again, one MAP a page (a run sent as one could be split by a
later UNMAP, which the device refuses).

Faults come on the event queue, filled at the start and read by the
fault thread every 100 ms like the other IOMMUs' logs: a fault's
endpoint goes back to its requester id for `ReportDmaFault`, the
reason named as Linux names it (domain, page, unknown) with the
address when the device gives one. The virtio IOMMU does not remap
interrupts, so user-mode drivers' DMA grants (which need interrupt
remapping) are refused behind it.

## Starting, options and the default

`StartIommu` runs after `InitializeBuses`: an IVRS means AMD-Vi, a
DMAR VT-d. VT-d: a unit without queued invalidation stops it;
translation firmware left on is turned off first (not on the graphics
unit of the parts Linux's `igfx_skip_te_disable` names); every known
function gets its context entry before translation goes on. AMD-Vi:
the event log is added to what interrupt remapping turned on (control
bits from the IVHD flags, coherent, 1 s invalidation time-out,
enhanced PPR where the EFR has it), known functions are attached, then
every other device id is made blocking and all caches invalidated.
The AMD IVRS reader takes only the IVHD type the first block's IOMMU
is listed with last (40h on the Framework, which lists its one IOMMU
as 10h, 11h and 40h): the old reader counted that IOMMU twice.

`iommu=off|pt|on` (`strict` is a synonym of `on`),
`iommuflush=strict|lazy`. The default is decided in one place
(`Iommu.Startup.DefaultMode`): translated in checked builds and under
a hypervisor (QEMU), off on real hardware in normal builds until the
two laptops have been tried. The firmware's own wish is logged: the
DMAR's `DMA_CTRL_PLATFORM_OPT_IN` flag and IVRS IVinfo bit 1 (the
Framework sets it) say the firmware protected DMA before boot and
expects the OS to keep doing so.

After suspend to RAM the IOMMUs are set up again with interrupt
remapping (`Hal.InterruptRemapping.ResumeInterruptRemapping`): the
AMD units with their device table and event log, then every valid
device entry invalidated one by one (QEMU's AMD-Vi, reset by the wake,
chooses a device's address space only from an entry invalidation; the
global INVALIDATE_ALL Linux sends is not enough there), the VT-d units'
queue, root table, global invalidation and translation.
`make interrupt-remapping-test` runs QEMU's AMD-Vi with `dma-remap=on`
so DMA remapping is exercised there too, through suspend to RAM.

## Not done yet

- The GPU drivers map nothing (identity domains); converting them is
  what gives graphics a translated domain.
- ATS, PRI and PASID stay off (Linux enables ATS where offered; we
  never enable the device IOTLB), scalable mode and first-level tables
  are not used, nested and user-mode (VFIO-like) domains are not
  offered.
- AMD's `ivrs_ioapic=`, `ivrs_hpet=` and `ivrs_acpihid=` overrides and
  Linux's DMI-based IVRS quirk table are not read.
- Linux's vendor ACS quirks, its graphics quirks that turn VT-d off
  for old integrated graphics (`quirk_iommu_igfx`,
  `quirk_calpella_no_shadow_gtt`: ours give graphics the identity
  domain anyway) and the RMRR "relaxable" distinction are not needed
  yet.
- Hot plugged functions' BARs are not reserved in the domains that
  already exist.
- Fault interrupts (polling instead); the IOMMUs' performance
  counters.
- The virtio IOMMU: one only (the first PCI one the firmware names), no
  virtio-mmio IOMMU and no platform endpoints (DMA remapping covers PCI
  functions), and the device tree's bindings are read but only the
  x86-64 kernel starts DMA remapping.

## Tests

- `make iommu-test` (host): the IVRS reader on the Framework 16's own
  table (`tools/IommuTest/framework16-ivrs.dat`) and on a made one
  (IVMD types, extended and alias entries, an unknown block type), the
  DMAR reader on a made Alder Lake shaped table (the MSI's DMAR is
  readable by root only), the device address allocator, both page
  table formats.
- `make iommu-test` also reads a VIOT made as QEMU's (with an MMIO
  endpoint, a node of an unknown type, a range naming no IOMMU and
  broken ones) and a device tree written in the test (two host
  bridges' `iommu-map`, a mask, a broken map, a platform node's
  `iommus`), and walks a table's mappings in runs.
- `make virtio-iommu-qemu-test`: the core boot test and the `edu` self
  test behind `virtio-iommu-pci` (q35, its VIOT), virtio devices with
  `iommu_platform=on`.
- `make iommu-qemu-test`: the core boot test (`scripts/test-qemu.sh`,
  every disk and network driver, xHCI, HD Audio, AC'97, USB audio)
  behind `intel-iommu,intremap=on,caching-mode=on` and behind
  `amd-iommu,dma-remap=on` (q35, `kernel-irqchip=split`), virtio
  devices with `iommu_platform=on`, with `iommu=on iommutest` and
  QEMU's `edu` device: the self test checks a DMA round trip through
  device addresses, that a write to a page never given stays out and
  is reported as a fault at that address, that the fenced device
  reaches nothing, that it works again unfenced, and measures strict
  and lazy invalidation.

One map and unmap of a page, 2000 rounds (QEMU 11.1 under KVM on an
i9-12900H; the emulated IOMMUs make each invalidation an exit to QEMU,
so on hardware both are far cheaper and the gap is what to compare):

| IOMMU | strict | lazy |
|---|---|---|
| VT-d (caching mode) | 7.1 us | 4.1 us |
| AMD-Vi | 6.7 us | 4.0 us |

Under TCG on a busy host the core test's scheduler timing checks fail
with or without an IOMMU, so `make iommu-qemu-test` runs under KVM
(`ACCEL=` to override). QEMU's AMD-Vi writes its page fault events
without the address and with the interrupt flag set: the self test
accepts an address of 0 as "not recorded", and the fault's text then
says "interrupt request".
