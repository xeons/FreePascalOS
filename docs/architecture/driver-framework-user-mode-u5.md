# Driver framework: user-mode drivers, U5 as built

<!-- summary: user-mode drivers stage U5 as built: protocol 1.5 and 1.6, PCI function grants (configuration space through a write policy table, BARs mapped whole pages, ports by call, MSI-X/MSI and INTx interrupts, DMA buffers in a translated IOMMU domain of the function's own, bus mastering, the function's reset, fencing on a crash, IOMMU faults ending the instance), driver.dma-without-iommu, libdriver's PCI bus, virtio PCI transport and MMC/SD core, virtio-rng dual mode and virtio-input in user mode (its lock lights through the status queue), the Realtek PCI card reader (rtsx-pci: the PCR, every chip, the SD host, cards as disks) replayed against Linux's own code, the random, input and block classes through the relay, rtl8139test and rtsxtest as test drivers, tests, decisions, corrections to the design -->

Status: **built** (stage U5 of the
[user-mode drivers](driver-framework-user-mode.md) design, its
"Migration" section), on top of [U4](driver-framework-user-mode-u4.md)
and [DMA remapping](iommu.md) (phase 7a). This note says what exists,
how it was tested, what was left and where building it changed the
design.

| Stage | State | Where |
|---|---|---|
| U0 to U4 | built | [U0](driver-framework-user-mode-u0.md), [U1](driver-framework-user-mode-u1.md), [U2](driver-framework-user-mode-u2.md), [U3](driver-framework-user-mode-u3.md), [U4](driver-framework-user-mode-u4.md) |
| **U5** | built: PCI function grants, virtio-rng (dual mode) and virtio-input in user mode (with its lock lights, protocol 1.6), rtl8139test's DMA path, the Realtek PCI card reader (`rtsx-pci`) with the MMC/SD core in libdriver; host tests (the reader's against Linux 7.3.7's own code) and the QEMU tests (intel-iommu and amd-iommu; the reader's block class through rtsxtest) | `kernel/relay` (`Relay.PciDevices`, `Relay.PciPolicy`, `Relay.RandomClass`, `Relay.InputClass`, `Relay.BlockClass`), `kernel/io/Io.DmaRemapping.pas` (grant domains), `kernel/drivers/virtio/Drivers.VirtioRng.pas` (dual mode), `kernel/drivers/mmc` (built into libdriver too), `userland/lib/driver` (`Driver.PciBus`, `Driver.GrantPciBus`, `Driver.PciModel`, `Driver.VirtioPci`, `Driver.MmcPlatform`, `Driver.MmcCard`), `userland/lib/drivers/{virtio-rng,virtio-input,rtl8139test,rtsx-pci,rtsxtest}`, `tools/RtsxPciReplayTest` |
| U6 | built: [U6 as built](driver-framework-user-mode-u6.md) | |

## What exists

- **Protocol 1.6** (`shared/Abi.Drivers.inc`, `DriverProtocolMinor`
  6; built behind an interim `shared/PendingDriversAbi.inc` and moved
  in by its last commit): an input device's lock lights, the
  capability `DriverInputLights` and the control
  `DriverControlInputLights` (1244, `Value` the Num, Caps and Scroll
  Lock bits as Linux's LED codes 0 to 2).
- **Protocol 1.5** (`shared/Abi.Drivers.inc`, `DriverProtocolMinor`
  5; built behind an interim `shared/PendingDriversAbi.inc` and moved
  in by the last commit): the bus kind
  `DriverBusPciFunction` and the grant kinds `DriverGrantPci`,
  `DriverGrantDma`, `DriverGrantPorts`; grant calls 1160 to 1171 (the
  description, configuration reads and writes, mapping a BAR, port
  reads, writes and scripts, decoding, bus mastering, DMA buffers
  allocated and freed, the function's reset); the classes random,
  input and block (`DriverClassRandom`, `DriverClassInput`,
  `DriverClassBlock`) with their controls 1240 to 1243 and reports; the
  driver service's PCI policy message (`DriverServiceRegisterPciPolicy`:
  the rights DMA, ports, ASPM and LTR and up to eight configuration
  ranges), sent before the driver's index entry and kept by name.
- **PCI function grants** (`Relay.PciDevices`): a user-mode driver's
  index entry with PCI matches (`pci:vXXXXdYYYY`, or a class code and
  mask) registers a late device driver whose start binds the function
  to a relay; a dual-mode built-in's start does the same in user mode
  (`BindPciNodeToRelay`). At binding, as VFIO at open, the function is
  reset (every method but the secondary bus's) and nothing decodes
  until the host asks.
  - **Configuration space** is read whole and written through the
    policy table (`Relay.PciPolicy`, host-tested): the command register
    is the kernel's (decoding and bus mastering go through calls), the
    header below 40h is read only, capability headers are read only,
    power management, MSI and MSI-X are the kernel's, the PCI Express
    capability is the kernel's but for ASPM control and clock request
    (link control `0103h`) with the ASPM right and LTR enable (device
    control 2 `0400h`) with the LTR right, masked into the current
    value; vendor capabilities' bodies and the manifest's
    `config-write` ranges are the driver's; anything else is refused
    and logged once per register.
  - **BARs**: a memory BAR is mapped into the host whole pages only,
    when the BAR is page aligned, at least 4 KiB and shares no page
    with another BAR; the MSI-X table's and pending bits' pages never.
    Other BARs, and ports, are reached by call (one access, or a script
    of up to 32 reads, writes and waits for a bit within 10 ms).
  - **Interrupts**: MSI-X entry 0, else MSI, as an edge interrupt
    object; INTx only when the function has MSI or the interrupt
    disable bit (as VFIO: its line is masked with the bit after the
    status says it asserts, unmasked at the acknowledge). A line left
    masked for 2 s is U1's hang.
  - **DMA**: buffers (up to 4 MiB each, 16 MiB and 64 buffers in all)
    in a translated IOMMU domain of the function's own
    (`EnterGrantDmaDomain`): only in translated mode, only with
    interrupt remapping, only for a function alone in its group; the
    host maps a buffer as a section, the device sees its own addresses.
    Without that the grant has no DMA unless the kernel option
    `driver.dma-without-iommu=unconfined` gives bus addresses (and the
    function no isolation; no IOMMU must translate it then). An IOMMU
    fault on the function turns bus mastering off and ends the instance
    (`FailureDmaFault`, no clean stop).
  - **Fencing and reset**: a failing instance's function has bus
    mastering off, INTx masked, its DMA blocked (`FenceDmaDevice`) and
    its BAR mappings redirected to a page of nothing; after the host
    ends the function is reset (MSI-X reconnected), then its DMA
    unmapped and its buffers freed. A buffer of a function whose reset
    failed is unmapped but its pages never reused.
  - A policy that comes after its function was bound (a built-in at
    boot, before the driver service runs) is taken when it comes
    (`PciPolicyArrived`), with the DMA it grants.
- **The random class** (`Relay.RandomClass`): two 256-byte fill reads
  kept posted, a 2 KiB ring, an entropy source of the default quality
  named as Linux's (`virtio_rng.N`), registered with the hwrng sources
  (`Io.EntropySources`) on the function's node.
- **The input class** (`Relay.InputClass`): the first report publishes
  what the device has (keys, relative or absolute axes, buttons, a
  wheel, its name and ABS ranges); then a keyboard of the relay's own
  (`relaykeyboardN`: set 1 codes from Linux's key codes as atkbd's
  table, key repeat with the system's delay and rate, the console's
  input, waking from idle) and a pointing device (motion, positions
  scaled to 0..65535, buttons, both wheels). Keys and buttons held are
  let go at a restart and at the end. A device published with lock
  lights (`DriverInputLights`, 1.6) is sent its keyboard's Num, Caps
  and Scroll Lock (`DriverControlInputLights`) when a lock key changes
  them, once it is published (as Linux's `kbd_start`) and after a
  restart, one request at a time from the worker, the newest state
  replacing one not yet sent.
- **The block class** (`Relay.BlockClass`): a whole disk of the block
  layer from the driver's published medium (block size and count,
  read only, removable, the model, the medium's identity, so a parked
  disk is given back only to the same card); transfers in pieces of a
  pool slot, eight at a time; the medium gone marks the disk removed.
  The card reader publishes one per card. Once the system runs, a disk
  published or gone goes through `Io.DiskArrival` as a USB disk does
  (partitions, `/dev`, volumes mounted or taken away) on a thread of the
  class's own (`RelayBlock`): those steps wait for the driver's
  completions, which the relay's worker drains, so the worker cannot
  run them (before this, a published disk was on the list of block
  devices but never in `/dev`).
- **libdriver**: `TPciFunctionBus` (the calls above, BAR access mapped
  or by call, capabilities) over `TGrantPciBus` and the modelled
  `TPciModelBus` (the kernel's configuration policy, DMA faults outside
  the grant's buffers or with bus mastering off, fencing);
  `Driver.VirtioPci`, the modern virtio PCI transport
  (`virtio_pci_modern_dev.c`'s capability search, reset waiting for
  status 0, `VERSION_1` required, `ACCESS_PLATFORM` taken when offered,
  no packed ring; split virtqueues as `virtio_ring.c`, MSI-X vector 0
  or INTx with the ISR byte). Manifests: `bus = "pci"`, `id` with
  `pci:` ids, `pci-class = "CCSSPP/MMMMMM"`, `[grant]` with `dma`,
  `ports`, `aspm`, `ltr` and `config-write = ["0x40-0x4F"]`.
- **virtio-rng** (`userland/lib/drivers/virtio-rng`, Linux's
  `virtio-rng.c`): one buffer in flight, as `virtio_read`; dual mode,
  the kernel's build the default (the design keeps hardware random
  numbers in the kernel), `driver.mode=virtio-rng:user` for the
  package.
- **virtio-input** (`userland/lib/drivers/virtio-input`, Linux's
  `virtio_input.c`): the configuration read as `virtinput_probe`
  (name, the EV_KEY, EV_REL, EV_ABS bitmaps, ABS_X and ABS_Y), 64
  event buffers kept in the event queue, EV_SYN frames as reports; user
  mode only (there is no kernel build). The status queue takes the lock
  lights to the device as `virtinput_status`: a device whose EV_LED
  bitmap has Num, Caps or Scroll Lock is published with lights, and a
  lights request becomes one status event (EV_LED, the code, 0 or 1)
  per light the device has that changed since the last sent (the input
  core passes only changes; no EV_SYN, which is not passed to a
  device), in one of 16 eight-byte buffers given back as the device
  reads them; with none free the change is lost, as
  `virtinput_send_status`'s failure loses it.
- **The Realtek PCI card reader** (`userland/lib/drivers/rtsx-pci`,
  user mode only; Linux 7.3.7's `drivers/misc/cardreader` and
  `drivers/mmc/host/rtsx_pci_sdmmc.c`, values from the source):
  - `RtsxPci.Registers` (`rtsx_pci.h`, `rtsx_pcr.h`), `RtsxPci.Pcr`
    (`rtsx_pcr.c`: the host command buffer, ping-pong buffer, ADMA
    tables and transfers, the PHY, the clock switch with SSC, card
    power and over-current protection, ASPM and LTR, L1 substates,
    runtime idle and suspend, the interrupt with card detect after
    200 ms, `init_hw` and `init_chip`), and one unit per chip file:
    RTS5209, RTS5229, RTL8411 (8411, 8411B, 8402), RTS5227 (5227,
    522A), RTS5249 (5249, 524A, 525A), RTS5260, RTS5261, RTS5228,
    RTS5264; `RtsxPci.Chips` is `rtsx_pci_ids` and `init_chip`'s
    switch.
  - `RtsxPci.Sdmmc` (`rtsx_pci_sdmmc.c`): a host of the MMC/SD core:
    commands and responses (R2 reversed into the core's words, CRC7
    and start bit checked), ping-pong data, ADMA data through a 512 KiB
    32-bit bounce buffer with CMD12 after multi-block commands, the ios
    (power, bus width, timing, the SSC clock with its depth, VPCLK and
    double clock, initial mode at 1 MHz and below), the 1.8 V switch,
    card busy, tuning (the RX phase map and `sd_search_final_phase`),
    write protect and card detect, SD Express entry on the RTS5261 and
    RTS5264; `realtek_init_host`'s and `init_extra_caps`'s
    capabilities, the Lenovo 522A quirk (`MMC_CAP2_NO_WRITE_PROTECT`).
  - **The MMC/SD core in user mode**: the kernel's `Drivers.Mmc.*`
    (Linux's `drivers/mmc/core`) built into libdriver with
    `DRIVER_LIBRARY` over `Driver.MmcPlatform` (the claim, the clock,
    sleeps), with two capabilities added for the reader
    (`MmcCapNoMmc`, `MmcCapNoWriteProtect`), and `Driver.MmcCard`
    around it as `block.c` and `bus.c` are: the card brought up and
    published as a disk of the block class (read only when the switch
    or the card's command classes say so), its going told
    (`DriverBlockMediumGone`) and looked for again, whole-block reads
    and writes, flushes.
  - `RtsxPci.Driver`: the PCR probed (MSI on, as `msi_en`), the chip set
    up, the SD slot's host started, the first rescan; card changes
    from the interrupt's card detect and the host's timer; runtime idle
    200 ms after the last use; stop as `rtsx_pci_remove`, or
    `rtsx_pci_suspend` for a power stop. The manifest has the 14 ids
    and the class match, DMA, the ASPM right and the configuration
    writes of the source (0x70F, 0x718-0x71B, 0x80E, 0x818-0x81F); no
    LTR right (Linux writes no DEVCTL2).
- **rtsxtest** (`userland/lib/drivers/rtsxtest`, test driver,
  `driver.test=pci`): the rtsx-pci driver whole on a modelled RTS525A
  (`RtsxReaderModel`, the host tests' model, now in libdriver's reach
  with `Driver.PciModel`) with a modelled 16 MiB SD card, bound to
  QEMU's `pci-testdev` (which it does not touch), as there is no QEMU
  card reader: the block class end to end.
- **rtl8139test** (`userland/lib/drivers/rtl8139test`, test driver,
  `driver.test=pci`) and **pcidrivertest**: the RTL8139 with the
  kernel driver's values (8139too's), its ports by call, a 32 KiB ring
  and four transmit buffers in DMA buffers, INTx; frames looped back
  with the transmitter's loopback and compared; on demand the host
  exits, the receive ring moves 64 MiB past the grant (an IOMMU fault)
  or interrupts stop being acknowledged.
- **The device manager**: a node disabled only because each of its
  drivers was (`driver.disable=`) is offered to drivers registered
  later, as a node without a driver is.

## Tests

- `make pci-driver-replay-test` (host, 81 checks): the configuration
  write policy (every refusal kind, ASPM and LTR masked writes with and
  without the rights, vendor capabilities, ranges, bad accesses), the
  manifests' PCI keys, virtio-rng on a modelled virtio device (status
  order, features, MSI-X vectors, one buffer at a time, a read
  cancelled in flight), virtio-input on a modelled tablet (its
  published capabilities and ranges, frames at SYN_REPORT, buffers
  given back), virtio-input's lock lights on a modelled keyboard (the
  status queue enabled, published with lights, only changed lights
  sent in code order, buffers given back, changes past 16 unread
  buffers lost), rtl8139test on a modelled RTL8139 (loopback through DMA,
  INTx taken during a long loop and acknowledged, hang-irq, bad DMA
  counted as a fault).
- `make rtsx-pci-replay-test` (host, 152 checks): Linux 7.3.7's own
  `rtsx_pcr.c` and chip files built on the build machine over kernel
  stubs (`tools/RtsxPciReplayTest/linux`, golden logs made by `make
  rtsx-pci-replay-golden LINUX_SOURCE=`) and `RtsxPci.Pcr` run the same
  scenario on the same reader model (init_chip, power, five clocks,
  the voltage switch, the ping-pong buffer, the PHY, the pull tables,
  the LEDs, a card out and in, over-current, runtime idle and run,
  suspend and resume, runtime suspend) for every id with the registers
  zero and patterned: 28 logs alike line by line (16,800 accesses);
  `rtsx_pci_sdmmc.c` and `RtsxPci.Sdmmc` the same for every id
  (identification, R2, ping-pong and ADMA data with CMD12, the voltage
  switch, tuning at SDR104, SDR50 and DDR50, write protect, card detect
  and busy, power off, the card gone): 14 logs alike (104,000
  accesses); the driver whole on a modelled card (brought up to SDR104
  with the 1.8 V switch and tuning and published, blocks read and
  written, a flush, refusals; tuning that finds no phase; the
  write-protect switch; a card put in and taken out after start; a card
  taken out mid-transfer).
- `make rtsx-pci-qemu-test` (QEMU): rtsxtest's card published through
  the block class as a disk of the block layer, its blocks read by dd
  (the model's pattern by SHA-256), written elsewhere and read back,
  the relay counting the requests.
- `make user-mode-pci-qemu-test` (QEMU; `PCI_TESTS=` picks machines):
  see the script's header. 87 checks: 40 behind `intel-iommu`
  (`intremap=on,caching-mode=on`) and 40 behind `amd-iommu`
  (`intremap=on,dma-remap=on`): the three drivers bound (MSI-X for
  virtio, INTx for the RTL8139, DMA in a domain of its own each),
  virtio_rng read through the relay and again after crash-every=2,
  keys sent with QEMU's `sendkey` reaching the console through
  `relaykeyboardN`, the tablet published, 50 frames looped, 100 rounds
  alike while rtl8139test crashes every 2 s, the host exiting, a DMA
  64 MiB outside the domain (the IOMMU's fault, `FailureDmaFault`) and
  an interrupt left unacknowledged each ending in a restart that loops
  again, unbind with nothing left in the ledger, bind, suspend to idle
  and back; without an IOMMU DMA refused (3), with
  `driver.dma-without-iommu=unconfined` unconfined and looping (4).
- Also run: driver-ring-test (55), usb-driver-replay-test (390),
  i2c-driver-replay-test (110), iommu-test (323), user-mode-driver-test,
  usb-user-mode-driver-test, i2c-user-mode-driver-test,
  recovery-qemu-test (55), driver-rebind-qemu-test, suspend-idle-test,
  iommu-qemu-test (its IOMMU checks pass; its core test's five `pkg`
  checks fail in a build without the ports' packages), kpi-check,
  result-name-check, unsigned-loop-check, interrupt-handler-check,
  incremental-inline-check; the kernel with no warnings.

## Decisions and what is not driven

- **Nothing of U5 is left unbuilt.** The card reader drives the SD slot;
  what follows is what it, like Linux's build here, does not.
- **The memory stick cell** (`rtsx_pci_ms.c`, the PCR's second slot) is
  not driven: the PCR sets up its pull tables and card power as Linux's
  does, but no memory stick host is published.
- **No SD Express in the core.** The RTS5261's and RTS5264's
  `init_sd_express` is translated and reached through the host, but the
  core has no SD Express (PCIe) path, so such a card comes up as SD.
  The RTS5264's factory SD Express test writes link control 2 (target
  link speed), which the policy always refuses: that write fails and is
  logged.
- **No MMC DDR52, HS200 or SDIO** in the core: the reader sets
  `MMC_CAP2_NO_MMC` on chips without MMC, and SDIO cards are not
  attached (Linux's host refuses SDIO too: `MMC_CAP2_NO_SDIO`).
- **Delays under a millisecond are slept for one.** User mode has no
  microsecond sleep; Linux's `udelay` busy-waits. Functionally the same;
  a card's bring-up takes longer.
- **Linux quirks kept and found.** The replay found three of the
  Pascal vendor-setting decodes wrong (`rts5209_vendor_setting1_valid`,
  `rts5209_reg_check_ms_pmos`, `rtsx_check_mmc_support`), fixed to the
  macros' values. Linux's own `rtsx_pci_init_ms_card_pull` calls through
  the chip's memory stick tables without checking them: the RTS5261,
  RTS5228 and RTS5264 have none, so Linux would dereference NULL; the
  harness skips that step for them and the Pascal PCR checks.

## Design corrections from U5

- **The policy can come late.** A dual-mode built-in binds at boot,
  before the driver service has sent its manifest's rights; the
  function's grant takes them when they come. The design assumed the
  policy was there at bind.
- **Interrupt remapping is a precondition of DMA.** Without it a
  device that can write memory can write the MSI address range; a
  domain of its own is not enough, so the grant refuses DMA.
- **INTx needs the disable bit.** A line that cannot be silenced at the
  function could not be masked without masking every device on it;
  such a function gets no INTx in user mode.
- **A reset at bind.** As VFIO, the function starts from its reset, so
  what a firmware or the kernel's build left running does not run into
  the host.
- **driver.disable= disabled the node.** A node whose every driver was
  disabled stayed disabled when another driver came; it is offered now.
- **The hang check raced the delivery.** The relay's worker compared
  its time with an interrupt's MaskedSince, which a delivery on another
  processor could set after the worker read the time: `Now -
  MaskedSince` wrapped and a healthy host was ended for an interrupt
  "not acknowledged". MaskedSince is read once and only a time before
  Now counts. A driver that answers a long request as it starts it
  (rtl8139test's loop) takes its interrupts inside the request.
