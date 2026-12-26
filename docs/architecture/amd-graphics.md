# The AMD driver

<!-- summary: amdgpu: structure, IP discovery, the video BIOS, memory, PSP firmware, display, bring-up stages, trying it on the cards -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md). The graphics framework the
driver plugs into is in [docs/Graphics.md](../Graphics.md).

## The AMD driver (amdgpu)

The driver for AMD's Radeon RX 6700 XT (Navi 22, "navy_flounder": GC
10.3.2 = gfx1031, DCN 3.0.2; PCI 1002:73DF and its siblings 73C0, 73C1,
73C3, 73DA-73DE), the RDNA3 family (Navi 31: GC 11.0.0 = gfx1100, PCI
1002:7440-745F; Navi 32: GC 11.0.3 = gfx1101, 7460-747F; Navi 33: GC
11.0.2 = gfx1102, 7480-749F, which the RX 7600 and the RX 7700S laptop
GPU, 1002:7480, are) and RX 9070 XT (Navi 48: GC 12.0.1 = gfx1201, DCN
4.0.1; PCI 1002:7550 and its siblings 7551, 7590). Linux takes Navi 3x
and 4x by class and IP discovery (`amdgpu_drv.c` has no ids for them);
the driver's ranges are those AMD gave the chips, and IP discovery
decides (`AmdGpu.ChipFamilies`). RDNA3's integrated GPUs (Phoenix: GC
11.0.1, 11.0.4) are not driven: their PCI ids are outside the ranges,
and the probe logs `AMD display device 1002:XXXX ... is not a discrete
Navi 2x, 3x or 4x ...; left alone` for them (and for any other AMD
display device); a GC 11.0.1/11.0.4 that came in anyway is refused by
name at identification. It is a translation
into Pascal, in this kernel's style, of the MIT-licensed parts of
Linux's `drivers/gpu/drm/amd` (amdgpu, the display code DC, swsmu),
with the calls into Linux's DRM helpers replaced by the framework's
units. Every translated unit names the Linux files it comes from and
carries AMD's MIT notice below our GPL header. The reference is Linux
7.3 (downloaded into `~/Downloads/sources/linux`, never committed).

### Structure: a common core and IP blocks per version

An AMD GPU is a set of **IP blocks**, each with its own version: GC
(graphics and compute), SDMA (copy engines), MMHUB and GFXHUB (the
memory hubs: GPU virtual memory), OSSSYS (the interrupt handler, IH),
MP0 (the security processor, PSP), MP1 (the system management unit,
SMU), NBIO/NBIF (the bus interface), HDP (the host data path), DCN
(display, run through the DMCUB microcontroller), VCN (video), UMC
(memory controllers). Linux has one file per IP version
(`gmc_v10_0.c`, `psp_v14_0.c`...) behind tables of functions; so does
this driver, with records of routines instead. Its units, in
`kernel/drivers/graphics/amd`:

| Unit | What | Linux source |
|---|---|---|
| `AmdGpu.Probe` | PCI ids, BARs, options, the worker thread, registration with the framework | `amdgpu_drv.c`, `amdgpu_device.c` |
| `AmdGpu.ChipFamilies` (pure) | the families (Navi 2x, 3x, 4x): PCI id ranges, the generation a GC version picks, the chips' names, RDNA3's integrated GPUs refused | `amdgpu_drv.c`, `amdgpu_discovery.c` |
| `AmdGpu.Device` | the device record: BARs, IP versions and register bases, chip facts | `amdgpu.h` |
| `AmdGpu.Identify` | stage 1: the video BIOS, discovery, the generation, VRAM's place, whether the firmware ran ASIC init, where the console is, the pipes the GOP lit | `amdgpu_discovery.c`, `amdgpu_device.c` (`amdgpu_device_need_post`) |
| `AmdGpu.Registers` | MMIO reads and writes by IP block, the indirect index/data pairs (`MM_INDEX`, SMN through NBIO's `PCIE_INDEX2`), timed register waits | `amdgpu_device.c` (`amdgpu_device_rreg`...), `soc15_common.h` |
| `AmdGpu.Reg.*` | register offsets and fields, generated from Linux's `asic_reg` headers by `scripts/amd-registers.py` (only those used) | `include/asic_reg/*` |
| `AmdGpu.Discovery` (pure), `AmdGpu.DiscoveryRead` | the IP discovery binary: tables, dies, IP entries, base addresses, harvest bits, the GC information table | `amdgpu_discovery.c`, `include/discovery.h` |
| `AmdGpu.VideoBios`, `AmdGpu.AtomTables` (pure) | the video BIOS from the ACPI VFCT table or the expansion ROM; its ATOM ROM header and data tables (firmware information, VRAM information, display objects) | `amdgpu_bios.c`, `amdgpu_atomfirmware.c`, `include/atomfirmware.h` |
| `AmdGpu.FirmwareFiles` (pure), `AmdGpu.FirmwareNames` (pure), `AmdGpu.FirmwareLoad` | firmware headers (the common header, PSP's, the GFX and SDMA ones, the TOC), the files each chip needs (Navi 22 by code name, the later chips by IP version: `psp_13_0_7_sos.bin`, `gc_11_0_2_mes_2.bin`...), reading them | `amdgpu_ucode.c`, `amdgpu_ucode.h`, `amdgpu_mes.c`, `psp_gfx_if.h` |
| `AmdGpu.Common` | stage 2, the bus interface: doorbell aperture, HDP flush remapped; NBIO 3.3 (Navi 22, Linux's `nbio_v2_3`), NBIO 4.3 (Navi 3x), NBIF 6.3.1 (Navi 48); later the interrupt control | `nbio_v2_3.c`, `nbio_v4_3.c`, `nbif_v6_3_1.c`, `nv.c`, `soc21.c`, `soc24.c` |
| `AmdGpu.VramLocation` (pure) | where VRAM is for the GPU: the MMHUB's registers per version (2.0, 3.0.0, 3.0.2, 4.1.0) and the arithmetic from their values | `gmc_v11_0.c`, `mmhub_v3_0.c`, `mmhub_v3_0_2.c`, `amdgpu_gmc.c` |
| `AmdGpu.Gmc*`, `AmdGpu.GfxHub*`, `AmdGpu.MmHub*` | the memory controller: the VRAM, AGP and GART apertures, VMID 0 (the kernel's GART) and VMIDs 1-15 (programs), TLB invalidation, faults | `gmc_v10_0.c`, `gfxhub_v2_1.c`, `mmhub_v2_0.c`; `gmc_v11_0.c`, `gfxhub_v3_0.c`, `mmhub_v3_0.c`, `mmhub_v3_0_2.c`; `gmc_v12_0.c`, `gfxhub_v12_0.c`, `mmhub_v4_1_0.c`; `amdgpu_gmc.c` |
| `AmdGpu.PageTables` (pure) | page directory and page table entries of GMC 10 (also GMC 11's layout) and 12, the levels, fragments | `amdgpu_vm_pt.c`, `gmc_v10_0.c`, `gmc_v11_0.c` and `gmc_v12_0.c` (`get_vm_pde`, `get_vm_pte`) |
| `AmdGpu.Vram`, `AmdGpu.Gart` | VRAM and the GART as the framework's memory domains; the reserved areas (the firmware's framebuffer, the discovery table, the PSP's TMR) | `amdgpu_vram_mgr.c`, `amdgpu_gart.c`, `amdgpu_gtt_mgr.c` |
| `AmdGpu.InterruptRing` (pure), `AmdGpu.Ih*` | the IH ring: read and write pointers, wrap and overflow, the 32-byte entries (client, source, ring, VMID, PASID); OSSSYS 5.2 (Navi 22), 6.0 (Navi 3x) and 7.0 (Navi 48); MSI-X | `navi10_ih.c`, `ih_v6_0.c`, `ih_v7_0.c`, `amdgpu_ih.c`, `amdgpu_irq.c` |
| `AmdGpu.Psp` | the PSP: the bootloader steps (KDB, SPL, system driver, SOS; on PSP 13 and 14 the SoC, interface, debug, RAS, SPDM or key manager drivers), its ring, the trusted memory region, loading every other firmware through it; PSP 11, 13 (13.0.0, 13.0.7, 13.0.10) and 14 | `amdgpu_psp.c`, `psp_v11_0.c`, `psp_v13_0.c`, `psp_v14_0.c`, `psp_gfx_if.h` |
| `AmdGpu.Smu*` | the SMU's message mailbox, its driver table, the features turned on, clock limits | `amdgpu_smu.c`, `smu_v11_0.c`, `sienna_cichlid_ppt.c`; `smu_v13_0.c`, `smu_v13_0_0_ppt.c`, `smu_v13_0_7_ppt.c`; `smu_v14_0.c`, `smu_v14_0_2_ppt.c` |
| `AmdGpu.DisplayRegisters` (pure) | the OTG and HUBP registers of each DCN (3.0.2, 3.2.0, 3.2.1, 4.0.1) in one record, so reading and flipping the pipes is the same code for every chip | `display/dc/hubp/dcn20/dcn20_hubp.c`, `display/dc/optc` |
| `AmdGpu.Kms`, `AmdGpu.Dmub*`, `AmdGpu.Dcn*` | display: the GOP's pipes as KMS (`AmdGpu.Kms`); later the DMCUB firmware, link encoders, AUX, DP link training, HDMI, OTG/HUBP/DPP/MPC, the CRTCs, planes, cursor, vblank; DCN 3.0.2, 3.2.0, 3.2.1 and 4.0.1 | `display/dmub`, `display/dc/{core,dcn30,dcn302,dcn32,dcn321,dcn401,link,...}`, `display/amdgpu_dm` |
| `AmdGpu.Gfx10`, `AmdGpu.Gfx11`, `AmdGpu.Gfx12`, `AmdGpu.Mes11`, `AmdGpu.Mes12`, `AmdGpu.Sdma52`, `AmdGpu.Sdma60`, `AmdGpu.Sdma70` | the engines: CP rings (KIQ on GC 10.3, MES on GC 11 and 12), doorbells, SDMA rings, fences by interrupt | `gfx_v10_0.c`, `gfx_v11_0.c`, `gfx_v12_0.c`, `mes_v11_0.c`, `mes_v12_0.c`, `sdma_v5_2.c`, `sdma_v6_0.c`, `sdma_v7_0.c`, `amdgpu_ring.c`, `amdgpu_fence.c` |
| `AmdGpu.Vm` | per-process GPU address spaces on `Graphics.AddressSpaces`: page tables in VRAM, VMIDs | `amdgpu_vm.c`, `amdgpu_ids.c` |
| `AmdGpu.Ioctls*` | the amdgpu uAPI | `amdgpu_kms.c`, `amdgpu_gem.c`, `amdgpu_ctx.c`, `amdgpu_cs.c`, `amdgpu_bo_list.c` |

`shared/Abi.GraphicsAmd.inc` holds Linux's `amdgpu_drm.h` in Pascal,
generated back into `<freepascalos/drm/amdgpu_drm.h>` and laid out
against Linux's header by `make c-abi-layout-test`.

### Chip facts come from IP discovery

Both chips carry the **IP discovery binary** in VRAM, 64 KiB below the
top (`RCC_CONFIG_MEMSIZE` gives VRAM's size in MiB), read through the
`MM_INDEX`/`MM_INDEX_HI`/`MM_DATA` window, which works before anything
else is set up and does not depend on the VRAM BAR's size. It lists,
per die, every IP block with its hardware id, instance, version
(major.minor.revision, variant, sub-revision), harvest bits and the
base addresses of its register segments; its GC table gives the shader
engines, arrays, render backends, wave size, LDS size and caches that
the INFO ioctl reports to Mesa. Only the PCI ids are known in advance
("a Navi 2x, 3x or 4x"); the IP versions pick the routines, a version
without routines is refused with a log line naming it, and every
register access is `base[IP][instance][segment] + offset`, as Linux's
`SOC15_REG_OFFSET`. `AmdGpu.Discovery` checks the signatures and the
byte-sum checksums of the binary and each table and bounds every
offset, so a damaged table is refused, never followed.

The IP versions the routines are written for (what the user's boards
log is what counts; the table is what Linux's code expects):

| IP | Navi 22 (RX 6700 XT) | Navi 31 (RX 7900) | Navi 32 (RX 7800) | Navi 33 (RX 7600, RX 7700S) | Navi 48 (RX 9070 XT) |
|---|---|---|---|---|---|
| GC | 10.3.2 (gfx1031) | 11.0.0 (gfx1100) | 11.0.3 (gfx1101) | 11.0.2 (gfx1102) | 12.0.1 (gfx1201) |
| SDMA | 5.2.2 | 6.0.0 | 6.0.3 | 6.0.2 | 7.0.1 |
| MMHUB / GFXHUB | 2.1.x / in GC 10.3 | 3.0.0 / 3.0 | 3.0.x / 3.0.3 | 3.0.2 / 3.0 | 4.1.0 / in GC 12.0 |
| OSSSYS (IH) | 5.2.x | 6.0.x | 6.0.x | 6.0.x | 7.0.0 |
| NBIO | 3.3.x (Linux's `nbio_v2_3`) | 4.3.x | 4.3.x | 4.3.x | NBIF 6.3.1 |
| MP0 (PSP) | 11.0.12 | 13.0.0 | 13.0.10 | 13.0.7 | 14.0.3 |
| MP1 (SMU) | 11.0.12 (sienna_cichlid) | 13.0.0 (smu_v13_0_0) | 13.0.10 (smu_v13_0_0) | 13.0.7 (smu_v13_0_7) | 14.0.3 (smu_v14_0_2) |
| DCN | 3.0.2 | 3.2.0 (dcn32) | 3.2.0 (dcn32) | 3.2.1 (dcn321) | 4.0.1 |
| HDP | 5.0.x | 6.0.0 | 6.0.0 | 6.0.0 | 7.0.0 |
| VCN | 3.0.x | 4.0.0 | 4.0.0 | 4.0.4 | 5.0.0 |

On Navi 3x what differs between the chips is chosen by IP version, as
Linux does: MMHUB 3.0.2 (Navi 33, `mmhub_v3_0_2.c`) has the VRAM
location registers at other offsets than MMHUB 3.0.0 (`mmhub_v3_0.c`);
DCN 3.2.1 is Navi 33's (`resource_parse_asic_id`), 3.2.0 the others'
(the pipe registers are at the same places, four pipes); the PSP's
order of the SMU firmware and the TMR depends on MP0 (13.0.0 and 13.0.7
load the SMU firmware before the TMR's setup, 13.0.10 after it); the
firmware files are named by IP version. NBIO 4.3 and HDP 6.0 are the
same for all three; HDP 6.0, like 7.0, has no read cache to invalidate.

### The video BIOS

`AmdGpu.VideoBios` takes the video BIOS from ACPI's **VFCT** table (the
image the firmware ran, matched by PCI bus, device, function, vendor
and device id) and else from the PCI expansion ROM
(`Io.PciExpansionRom`), checks the 55h AAh signature, the PCI data
structure and the "ATOM" string; `AmdGpu.AtomTables` reads its ROM
header and master data table: the firmware information (the firmware
revision, the default clocks, the capabilities), the VRAM information
(type, width), and the display object table for the display (the
board's connectors and encoders). These chips need no ATOM interpreter:
the GOP has posted the card. The driver reads the memory size register (zero:
not posted, nothing more is done) and logs, as Linux's
`amdgpu_device_need_post` decides it, whether the firmware ran the video
BIOS's ASIC init (bit 9 of `BIOS_SCRATCH_7`, the scratch registers
being where the firmware information table's
`bios_scratch_reg_startaddr` says): a laptop's firmware may leave a
discrete GPU that drives no display unposted, and stage 4 posts it as
Linux does: `AmdGpu.AtomInterpreter` (Linux's `atom.c`) runs the video
BIOS's ASIC_Init table through `AmdGpu.AsicInit`
(`amdgpu_device_asic_init`; on GC 11 and later after the PSP's
bootloader is ready).

### Memory: VRAM, the GART, GPU addresses

The GPU's **memory controller address space** (MC) holds VRAM at the
MMHUB's `FB_LOCATION_BASE` (as the VBIOS set it), the **AGP aperture**
and the **GART** (a range the driver picks, 512 MiB, backed by a
one-level page table in VRAM: VMID 0, the kernel's context). The PSP,
the IH, the rings and the display read memory by MC address.
`AmdGpu.Vram` is the framework's VRAM domain (`Graphics.MemoryManager`,
a range allocator over VRAM): the processor sees the VRAM BAR (all of
VRAM where the firmware sized a resizable BAR so, else 256 MiB; the
driver does not resize the BAR, which would mean moving the bridges'
windows), and areas are reserved before anything is allocated: the
firmware's framebuffer (until KMS replaces it), the discovery table
and the top of VRAM the firmware keeps (`fw_reserve`, the PSP's TMR).
`AmdGpu.Gart` is the GTT domain: system pages bound into the GART's page
table. Programs' buffers live in an address space per file
(`AmdGpu.Vm`, VMIDs 1-15, four-level page tables in VRAM: GMC 10 and 12
both use 48-bit virtual addresses with 4 KiB pages, fragments up to 2
MiB, and PDEs acting as PTEs for 2 MiB pages).

The framework gains what AMD needs, kept general (the Intel driver uses
the same): buffers placed in VRAM mapped into programs as a physical
range of the BAR, `Graphics.AddressSpaces` for GPU VMs, and
`Graphics.Reservations` for implicit synchronization.

### Interrupts

One MSI-X vector (MSI where there is no MSI-X): the IH writes 32-byte
entries into a ring in system memory and raises the vector; the handler
reads the write pointer (from the write-back word the IH updates,
checking its overflow bit) and queues a deferred call that walks the
entries and dispatches by client and source id: DCN vblank and page
flip (OTG), the CP's end-of-pipe fences, SDMA traps, VM faults (logged
with the address and the client), the SMU's and the PSP's. A source
stays disabled until its handler is set; an overflow of the ring is
logged and recovered by moving the read pointer past the overwritten
entries, as Linux does.

### Firmware: the PSP loads it

All engines' firmware goes through the **PSP** (Linux's
`AMDGPU_FW_LOAD_PSP`): the driver reads the files with `Io.Firmware`
(`/lib/firmware/amdgpu`, which `scripts/gpu-firmware.list` installs),
checks each file's header (`AmdGpu.FirmwareFiles`), then:

1. if the PSP's secure OS (SOS) is not running yet (`C2PMSG_81` zero),
   gives the bootloader its parts in turn (PSP 11: KDB, SPL, system
   driver, SOS; PSP 13: KDB, SPL, system, SoC, interface, debug, RAS and
   SPDM drivers, SOS - `psp_13_0_0_sos.bin` and `psp_13_0_7_sos.bin`
   have an SPL and no drivers, `psp_13_0_10_sos.bin` the drivers and no
   SPL; as Linux's `psp_v13_0` does, the SPL command is given the KDB's
   bytes; PSP 14: KDB, SPL, system, SoC, interface, debug and RAS
   drivers, key manager, SOS - all inside `psp_14_0_3_sos.bin`), each
   copied into a 1 MiB buffer in VRAM, with a timeout on every
   handshake;
2. creates the PSP's **ring** (commands in VRAM) and sets up the
   **trusted memory region** (TMR) the SOS asks for, at the top of VRAM;
3. loads each firmware with `GFX_CMD_ID_LOAD_IP_FW`: first the SMU's
   (`navy_flounder_smc.bin`, `smu_13_0_7.bin`, `smu_14_0_3.bin`), then
   the RLC's, the CP's (Navi 22: CE, PFP, ME, MEC, MEC2; Navi 3x: PFP,
   ME, MEC, MES (`gc_11_0_X_mes_2.bin`), MES1, IMU; Navi 48: PFP, ME,
   MEC, MES, MES1, IMU), SDMA's, the DMCUB's and VCN's; then RLC
   autoload where the chip wants it (GC 11 and 12 start the RLC through
   the IMU);
4. no trusted applications: HDCP and secure display are not done.

The SMU (`AmdGpu.Smu*`) then answers its mailbox: the driver checks the
firmware's interface version against the table layout it was written
for, gives it the driver table's MC address, turns on the features
Linux turns on (DPM for gfx, SoC, memory and the display's clocks;
GFXOFF stays off at first), and reads the clock ranges for the INFO
ioctl. If anything in steps 1-4 fails, the driver stops before it
touches the display or the engines: the GOP's framebuffer keeps working.

### Display: DC through DMCUB

Display is Linux's DC, translated in its minimal path: the DC core
(`dc.c`, `dc_resource.c`, `dc_stream.c`, the link layer for DP and
HDMI), the DCN 3.0/3.0.2 and 4.0.1 resources and hardware sequencers
(OTG/OPTC, HUBP, DPP, MPC, OPP, DIO link encoders, DCCG, the clock
manager), DMUB's service (the DMCUB does the PHY programming, the AUX
transactions and the panel sequencing on these generations), and the
`amdgpu_dm` glue rewritten for the framework's KMS (`AmdGpu.Kms*`:
`AtomicCheck` builds DC's streams and planes and validates the
bandwidth with DC's `dc_validate_global_state`; `AtomicCommit` is
`dc_commit_streams` and `dc_update_planes_and_stream`; a flip writes the
HUBP's surface address with flip on vsync; vblank and flip-done come
from the OTG's interrupts through the IH). The CRTCs are the OTGs (five on
Navi 22's DCN 3.0.2, four on DCN 3.2 and 4.0.1) with a primary plane each (linear and the display's tiled
layouts) and a cursor plane (the hardware has 256x256, 64x64 is
reported), the connectors and encoders come from the VBIOS's display
object table (DP and HDMI; DSC, MST, PSR, FreeSync and HDR later), the
EDIDs over DDC through DMCUB, DP link training by DC's link layer.

**A GPU that drives no display.** On many laptops the discrete GPU has
no outputs of its own (or none connected): the integrated GPU shows the
frames and the firmware's framebuffer (the console) is the integrated
GPU's. The first stage says where the console is (`the firmware's
framebuffer (the console) at 0x... is not in this GPU's VRAM: another
GPU shows the console`) and how many pipes the firmware lit; with none,
the display stage registers no KMS device, says so (`this GPU drives no
display ...; display left alone, going on`) and is not counted as
failed: the GPU's other stages go on, and the console stays where it is.
A display block that is harvested or powered down (registers reading
all ones) counts as having no lit pipe.

**Taking over the GOP's framebuffer**: at start the driver reads the
pipe the GOP lit (the OTG's timing, the HUBP's surface address, pitch
and format) and describes it as the initial KMS state, with the GOP's
framebuffer as a reserved VRAM buffer; a first commit that keeps the
mode only changes the surface address (no blanking), so the console and
the display server take over without a flash. The full modeset path is
taken only for a new mode or a new monitor.

### Graphics and copy engines, and the uAPI

GC 10.3 runs its gfx and compute rings straight from the CP, the KIQ
(kernel interface queue) mapping the compute queues; GC 12 maps every
queue through **MES** (Linux uses MES on all GC 11 and 12 chips): the
driver starts MES (the scheduler pipe and the KIQ pipe), adds the
kernel's gfx, compute and SDMA queues as MES queues, and rings
doorbells. Each ring has a scheduler (`Graphics.Scheduler`) whose
`RunJob` writes the IBs and an end-of-pipe fence (`RELEASE_MEM` with an
interrupt); fences signal from the IH's handler. Hang recovery: the
scheduler's timeout calls `TimedOutJob`, which tries a soft recovery
(killing the waves of the hung VMID), then a queue reset (MES's
`RESET_QUEUE` on GC 12, the CP's pipe reset on GC 10.3), then a full GPU
reset (mode 1 through the PSP), marking the context guilty.

The amdgpu uAPI (`AmdGpu.Ioctls*`) is what libdrm_amdgpu, radeonsi and
RADV use: `GEM_CREATE` (VRAM, GTT, with Linux's flags), `GEM_MMAP`,
`GEM_METADATA`, `GEM_WAIT_IDLE`, `GEM_OP`, `GEM_VA` (map, unmap,
replace, clear in the file's VM), `CTX` (allocate, free, query state,
priorities, stable power state), `BO_LIST`, `CS` (chunks: IBs, fences,
dependencies, sync objects in and out with timeline points, buffer
handles), `WAIT_CS`, `WAIT_FENCES`, `FENCE_TO_HANDLE`, `VM`
(reserve/unreserve a VMID), `SCHED`, and `INFO` with the queries Mesa
asks at start (`ACCEL_WORKING`, `DEV_INFO` filled from the IP
discovery's GC table and the SMU's clocks, `HW_IP_INFO`, `HW_IP_COUNT`,
`FW_VERSION`, `MEMORY`, `VRAM_GTT`, `VRAM_USAGE`, `GTT_USAGE`,
`READ_MMR_REG` for the registers Linux allows, `VIDEO_CAPS`, `SENSOR`,
`TIMESTAMP`, `NUM_HANDLES`). `GEM_USERPTR` and the user queues
(`USERQ`) are later steps.

### Order of bring-up and options

The driver runs on a thread of its own, so the boot never waits for
it; the firmware's framebuffer stays the console until KMS is
registered:

0. identify: the PCI ids, `GraphicsDriverMayStart('amdgpu', ...)`, the
   BARs as the firmware assigned them, the path from the root port, the
   platform's power control, where the console is: configuration space
   and ACPI only (docs/architecture/amd-laptop-graphics.md);
1. probe: the video BIOS, IP discovery, the IP versions checked, posted
   or not (registers at BAR 5, doorbells at BAR 2, VRAM at BAR 0);
2. common: bus mastering, NBIO (the doorbell aperture, the HDP's
   remapping);
3. the IH ring and MSI-X;
4. PSP: bootloader steps, ring, TMR, the SMU's firmware, then the rest;
5. SMU: version, driver table, features;
6. GMC: the GART's table in VRAM, VMID 0, the hubs, TLB flushes; the
   memory domains (VRAM, GTT);
7. display: DMCUB, DC, KMS; the device registered with the framework
   and the display emulation started (the console moves to KMS);
8. engines: gfx, compute, SDMA (MES on GC 12), fences; the render node
   and the uAPI.

Kernel options, besides `gpu.disable=amdgpu` and `gpu.only=amdgpu`:
`amdgpu.stage=N` (stop after step N, logging the state; default 0: no
register of an AMD GPU is read on a boot that did not ask, since stage
1 on the Framework Laptop 16's RX 7700S turned the machine off),
`amdgpu.rombar=on` (the ROM BAR read even on a GPU without the console),
`amdgpu.display=off` (no DCN takeover: the GOP's framebuffer stays),
`amdgpu.gfx=off` (no engines, no render node), `amdgpu.verbose` (the
bring-up's register writes logged), `amdgpu.dumpdiscovery` (the
discovery binary in hex in the log). Before every step the driver logs
what it is about to do and calls `FlushBootLogFile`, so the boot log
on the stick ends where a hang happened. Every wait on the hardware
has a timeout and a log line naming the register and the value seen.
A failed step leaves the GPU as the firmware left it where it can: the
display is touched only in step 7, and a failure there before the
first commit leaves the GOP's pipe alone.

### Tests

- **Host** (`make amdgpu-logic-test`, in `make test`): IP discovery
  parsing (binaries the test builds in the real layout: v1 and v2
  headers, 32- and 64-bit base addresses, damaged checksums, offsets out
  of range), ATOM parsing (a synthetic ROM with the 55h AAh header, the
  PCI data structure, the ROM header, the master data table, firmware
  information, the BIOS scratch registers' place), the VFCT's images,
  firmware headers (the common header, PSP's multi-binary header, the
  TOC), the chip families (the PCI id ranges, the generation each GC
  version picks, Phoenix's GC 11.0.1/11.0.4 refused), Navi 31, 32 and
  33 discovery binaries classified as stage 1 does (generation, chip,
  MMHUB and DCN registers, firmware names), the firmware names of every
  chip (Navi 48's checked against the names the driver used before),
  the MMHUB registers per version and VRAM's place from their values
  (MMHUB 3.0's 16 MiB units, the top from VRAM's size), the DCN
  registers per version, page table entries against values computed
  with Linux's macros (GMC 11 in GMC 10's layout), the IH ring's and
  the rings' pointer arithmetic (wrap, overflow), and the display's
  timing math. linux-firmware's own files are parsed when they are in
  `~/Downloads/sources/linux-firmware` (`make gpu-firmware` fetches
  them) or the folder given as the test program's argument: the Navi 22
  and Navi 48 secure OS files and, for Navi 31, 32 and 33, every file
  `AmdGpu.FirmwareNames` names (36: the common header of each, the
  secure OS files' parts); files that are not there are skipped with a
  line saying how many. When the user's hardware reports bring the real
  VBIOS and discovery binaries, they become test samples too
  (`tools/AmdGpuLogicTest/samples/*-discovery.bin`).
- **In QEMU**: nothing of the driver runs (QEMU emulates no AMD GPU);
  `scripts/test-virtio-gpu.py` checks the framework's changes.
- **On the hardware**: the checklist below.

### Trying the AMD driver on the real cards

On each machine (the Navi 22 and Navi 48 desktops, the RX 7700S
laptop):

1. `make gpu-firmware` (once; it fetches the Navi 3x files too), `make
   usb-image`, write `build/amd64/usb.img` to the stick (README), Secure
   Boot off.
2. Boot "Write a hardware report" once: the report folder
   (`FreePascalOS/reports/report-DATE-TIME-MACHINE`) gets, besides what it had,
   `amdgpu-discovery-BUS-DEV.FN.bin` (the IP discovery binary, read
   through `MM_INDEX`/`MM_DATA` only) and `amdgpu-registers-BUS-DEV.FN.txt`
   (the registers the driver reads first: memory size, the PSP's
   mailboxes, VRAM's place, the display pipes the GOP lit; also in
   report.txt's "AMD GPUs" section), next to the VFCT's video BIOS
   it already saved (`hwreport --no-amdgpu` leaves the GPU alone). Send
   the folder.
3. Boot "AMD graphics: probe only" (`gpu.only=amdgpu amdgpu.stage=1
   amdgpu.dumpdiscovery`): the screen stays the GOP's; the log
   (`/var/log/boot-latest.log` on the stick, or `netlog`) has lines
   tagged `amdgpu 0000:BB:DD.F`: the PCI ids and BARs, the video BIOS
   (where it came from, its part number, version, boot clocks, the VRAM
   the firmware keeps), every IP block with its version and register
   bases, the GC table, VRAM's size and place, the generation, each
   display pipe (on or off, size, totals, pitch, format, the address it
   scans out), and the discovery binary in hex. Send the log.

   On the RX 7700S laptop the lines to look for are: `AMD GPU
   1002:7480 revision .. (by its PCI id Navi 3x (RDNA3))` and `PCI power
   state D0`; `GC 11.0.2, DCN 3.2.1, PSP 13.0.7, SMU 13.0.7, NBIO 4.3.x,
   MMHUB 3.0.2, OSSSYS 6.0.x, HDP 6.0.0, SDMA 6.0.2, VCN 4.0.4: Navi 3x
   (RDNA3), Navi 33`; `VRAM at MC 0x... - 0x...`; `ASIC init done by the
   firmware` (or `NOT done`: then the card is unposted and the later
   stages are expected to fail); `the firmware's framebuffer (the
   console) at 0x... is not in this GPU's VRAM` (the integrated GPU
   shows the console) and `DCN 3.2.1: 4 pipes, 0 lit by the firmware`.
   The integrated Phoenix GPU next to it (1002:15bf) is probed too
   (`RDNA3 integrated (Phoenix)`, DCN 3.1.4). Stage 0's lines say first
   whether the discrete GPU and its bridges are in D0 with the link up
   and what ACPI offers (docs/architecture/amd-laptop-graphics.md).
4. Then the later stages one by one (`amdgpu.stage=4`, `5`, `6`, `7`,
   editing `menu.txt` or the menu's AMD lines), each with the lines it
   logs: PSP (`PSP 13.0.7: the driver sets the TMR up, the SMU firmware
   goes before the TMR's setup` on Navi 33, `amdgpu/psp_13_0_7_sos.bin:
   header v2.0 ...`, the bootloader's parts or `the secure OS already
   runs`, `kernel-mode ring created`, `TMR of ... KiB at MC ...`,
   `loaded the SMU firmware`), SMU (`interface version ...,
   features ...`), memory (`GART at ..., VRAM ... MiB, ... MiB
   visible`), display (`DMCUB running`, each connector with its EDID and
   modes, `taking over the firmware's pipe ...`). On a hang the log file
   still ends at the step that hung: power off, boot the normal choice,
   bring the log.
5. With the display stage (the menu's "AMD graphics: every stage
   written", `amdgpu.stage=8`): the log
   says `KMS: pipe N is CRTC M, WxH at R Hz` and `/dev/dri/cardN`; on a
   laptop whose discrete GPU drives no display it says instead `KMS: no
   pipe the firmware lit scans out of this GPU's VRAM ...` and `stage 7
   (display): this GPU drives no display ...; display left alone, going
   on`, the console staying on the integrated GPU;
   as root, `kmstest` lists the objects, `kmstest -s CONNECTOR:WxH`
   shows colour bars (flipped into VRAM) and the console comes back when
   it ends; `graphicstest` and `drmtest` pass their KMS checks. Later
   (stage 8): the desktop through KMS; with Mesa built, `gltest` and
   `vulkaninfo` naming the GPU, then `glgears` and `vkcube`.

### State of the work

Done (built, host-tested where pure; not yet run on the cards):

- the design above; `scripts/amd-registers.py` and the register lists
  (NBIO 3.3, NBIO 4.3, NBIF 6.3.1, MP 11.0, 13.0.2 and 14.0.2, MMHUB
  2.0, 3.0.0, 3.0.2 and 4.1.0, HDP 5.0, DCN 3.0.2, 3.2.0, 3.2.1 and
  4.1.0);
- Navi 3x (RDNA3: Navi 31, 32, 33) at the level of Navi 2x and 4x in
  every stage below: the PCI ranges, the generation from GC 11.0.0,
  11.0.2 and 11.0.3, MMHUB 3.0.0/3.0.2's VRAM location, DCN 3.2.0/3.2.1's
  pipes, NBIO 4.3, PSP 13 (13.0.0, 13.0.7, 13.0.10) with its bootloader
  parts and the files named by IP version; a GPU that drives no display
  (a laptop's) is said and not counted as a failed stage;
- the pure units with `make amdgpu-logic-test`: IP discovery and the
  chip families, ATOM tables and the VFCT, firmware names, headers and
  the PSP's secure OS packages (checked against linux-firmware's own
  Navi 22, Navi 3x and Navi 48 files), VRAM's place, the display
  registers, page table entries of GMC 10 (and 11) and 12, the IH
  ring's and command rings' arithmetic, register fields;
- stage 0 (identify) and the laptop safety around it
  (docs/architecture/amd-laptop-graphics.md); stage 1 (probe): the
  video BIOS, IP discovery, versions and generation, VRAM's size and
  place, whether the firmware ran ASIC init, where the console is, the
  GOP's pipes - read only; the hardware report's AMD items
  (`AmdGpu.Report`, `hwreport`'s "AMD GPUs");
- stage 2 (common): bus mastering, the HDP flush registers remapped,
  the doorbell aperture; HDP flush and invalidate (HDP 5.0 only: 6.0
  and 7.0 have no read cache);
- stage 4 (PSP): the VRAM window and its early allocator
  (`AmdGpu.VramWindow`), firmware files read and checked
  (`AmdGpu.FirmwareLoad`), the bootloader's parts, the kernel-mode
  ring, commands with fences, the table of contents, the TMR, the SMU's
  firmware (`AmdGpu.Psp`);
- stage 7, first form (`AmdGpu.Kms`): the GOP's lit pipes as a KMS
  device `/dev/dri/cardN` - a CRTC each in the GOP's mode (the OTG's
  totals, the refresh measured from its frame counter), a primary plane
  showing framebuffers in VRAM (dumb buffers there, through the
  framework's device memory buffers), flips by the HUBP's surface address
  latched at vblank, vblank from the framework's timer; no mode change,
  scaling or cursor plane yet; a plane turned off shows the GOP's
  framebuffer again. It runs even when the PSP stage failed (it needs
  neither the PSP nor the SMU). The firmware's display device stays the
  console's and the display server's: replacing `/dev/display` in place
  by the display emulation (so there is one screen, driven through KMS)
  is the next step of the display work; `kmstest`, `graphicstest` and
  `drmtest` use the card meanwhile.

Next, in this order:

1. what the user's first logs and reports say (the IP versions, the
   pipes, whether the secure OS already runs, the bootloader's answers);
2. stage 3: the IH ring (OSSSYS 5.2, 6.0 and 7.0) on MSI-X, with
   `AmdGpu.InterruptRing`;
3. stage 5: the SMU's mailbox (`smu_v11_0`/`sienna_cichlid_ppt`,
   `smu_v13_0`/`smu_v13_0_0_ppt` and `smu_v13_0_7_ppt`,
   `smu_v14_0`/`smu_v14_0_2_ppt`): interface version, driver table,
   features, clock limits;
4. stage 6: GMC (the GART's table, VMID 0, the hubs, TLB invalidation)
   and the memory manager's VRAM and GTT domains, replacing the early
   allocator; the framework's VRAM mapping for programs;
5. stage 7: the rest of the PSP's firmware list (`amdgpu_ucode_init_single_fw`'s
   parts: RLC lists, CP jump tables, MES, IMU, DMCUB; RLC autoload),
   DMCUB, the GOP pipe taken over as KMS state with flips on the HUBP's
   surface address and vblank from the OTG, then DC's modesetting;
6. stage 8: GFX 10.3 with KIQ, GFX 11 and 12 with MES, SDMA 5.2, 6.0
   and 7.0,
   fences, VMs, the uAPI (`shared/Abi.GraphicsAmd.inc`: the C header
   generator first needs variant records for amdgpu_drm.h's unions);
7. Mesa's radeonsi and RADV with libdrm_amdgpu (the ports' changes,
   built once the kernel side can run them);
8. two-stage memory training and PSP 14's firmware reservation update,
   if the logs show the cards need them; posting an unposted card is built
   (stage 4, `AmdGpu.AsicInit`); confirm it on a laptop whose log says
   `ASIC init NOT done by the firmware`.
