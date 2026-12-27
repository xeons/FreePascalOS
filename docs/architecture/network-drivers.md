# Network drivers

<!-- summary: e1000/e1000e, RTL8139, RTL8168/8125, Intel I225/I226 (igc), GENET, Cadence GEM -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

## Network drivers

Network card drivers (`kernel/drivers/network`) register each card as a
network adapter (`Io.NetworkAdapters`: `RegisterNetworkAdapter` with
the routines that send a frame and say whether the link is up; the
driver calls `NetworkFrameReceived`, `NetworkLinkChanged` and
`NetworkTransmitReady`). Frames are Ethernet II without the check
sequence; adapters are named `eth0`, `eth1`, ... in the order they
register. What the drivers share is in `Drivers.NetworkCards`: it
registers the adapter, follows the link (a change is logged and the
network layer told), keeps the statistics, and writes the lines the
tests look for:

    [net] eth1: Intel 82574L, address 52:54:00:12:34:56, link down, interrupts by MSI
    [net] eth1 (Intel 82574L): link up, 1000 Mbit/s full duplex
    [net] eth1 (Intel 82574L): link up after waking

The kernel debug shell's `netcards` writes every card's link and
statistics (frames and bytes each way, damaged and missed frames,
failed sends, collisions, link changes).

**Probing.** Each driver registers a description with the device
manager (`RegisterE1000Driver`, `RegisterRtl8139Driver`,
`RegisterRtl8168Driver`, `RegisterRtl8125Driver`; their match tables
are the IDs each knows, [device-nodes.md](device-nodes.md)), after the
sound drivers in `Io.BuiltinDrivers`, so the cards keep their names.
Started on a PCI function, the driver maps the registers, resets the card,
reads its station address, takes its DMA memory, connects its
interrupt, registers the adapter and its power handler, and only then
enables receiving and the interrupt mask, so nothing arrives for an
adapter that does not exist yet.

**DMA memory** (`Drivers.NetworkBuffers`) is kept below 4 GiB for every
card: descriptor rings are one page; frame buffers are 2 KiB, two to a
page, so none crosses a page. The RTL8139's receive ring is one 32 KiB
buffer, from `AllocateZeroedContiguousPhysicalPages` (`Memory.PhysicalPages`:
a run of free frames below a limit, found in the free-frame bitmap; see
"Contiguous physical runs").

**Rings.** Receive and transmit rings of 128 descriptors with a buffer
each. Received frames are handed to the network layer from the buffer
(it copies them) and the descriptor given straight back; frames bigger
than one buffer are dropped whole. A frame to send is copied into the
next descriptor's buffer and padded to 60 bytes; when the ring is full
`Transmit` returns False and the driver calls `NetworkTransmitReady` once
it reclaimed descriptors. A receive lock and a transmit lock keep the
two sides apart (the deferred routine can run on two processors at
once).

**Interrupts.** MSI where the card has it (the PCI Express parts), else
the PCI interrupt line (shared: the handler checks and clears the
card's cause register), else a 10 ms polling timer. The handler only
records the causes and queues the deferred routine, which takes the
received frames, reclaims sent ones, and reads the link after a link
change interrupt. A second timer reads the statistics and the link
every two seconds, so a lost link interrupt is caught too.

**Suspend to RAM.** Each driver's power handler (devices stage) stops
its rings (frames offered meanwhile are refused, and the network layer
told when there is room again), masks the interrupts, turns receive and
transmit off and cancels its timers and deferred calls. Waking, the card
is reset and set up again from what memory holds, with the same adapter
record, and `NetworkCardWoke` makes the next link-up be announced as
"link up after waking".

The tests run QEMU with an e1000e, an e1000 and an RTL8139, each on its
own user-mode network (`-netdev user`); `make test` checks each card's
boot line (its interrupts: MSI on the e1000e, the line on the others)
and that its link came up, and the input test that each link is up
again after waking from suspend to RAM.

### Intel e1000 and e1000e

`Drivers.E1000` (with `.Registers`, `.Models`, `.Hardware`, `.Rings`)
drives Intel's gigabit family with one queue of legacy descriptors:
reset (CTRL.RST), the station address from receive address register 0
(loaded from the EEPROM/NVM by the reset) or else the EEPROM read
register (two layouts: 82540/82545/82546, and the later parts), "set
link up" with automatic speed detection (the PHY negotiates), receive
with broadcasts and every multicast (adapters keep no filter list; the
network layer filters), the check sequence stripped, 2 KiB buffers;
transmit with short packets padded, the copper inter-packet gap, at most
8000 interrupts a second. Statistics come from the clear-on-read
counters (CRC, alignment, receive and length errors, missed packets,
collisions, excessive and late collisions).

| Family | Parts (PCI device IDs, vendor 8086) |
|---|---|
| 8254x | 82540EM/EP (100E, 1015, 1016, 1017, 101E: QEMU `e1000`), 82545EM/GM (100F, 1026), 82546EB/GB (1010, 101D, 1079, 1099, 10B5), 82541EI/ER/GI/PI (1013, 1018, 1014, 1078, 1076, 1077, 107C), 82547EI/GI (1019, 101A, 1075) |
| 8257x | 82571EB (105E, 10A4, 10BC), 82572EI (107D, 10B9), 82573E/V/L (108B, 108C, 109A), 82574L (10D3, 10F6: QEMU `e1000e`), 82583V (150C) |
| I217/I218/I219 | I217 (153A, 153B), I218 (155A, 1559, 15A0-15A3), I219 (156F, 1570, 15B7-15BE, 15D6-15E3, 0D4C-0D4F, 0D53, 0D55, 15F4, 15F5, 15F9-15FC, 1A1C-1A1F, 550A-5511, 57A0, 57A1) |

The 8257x parts get bit 22 of the transmit descriptor control their
manuals require. The I217/I218/I219 sit in the platform controller hub:
the reset is taken under the software flag (which keeps the management
engine off the MAC), the driver waits for "LAN init done", reads the
address only from the receive address registers (their NVM is the
platform's flash) and leaves the PHY as the firmware set it up; their
transmit arbitration and NFS filter bits are set as their
initialisation sets them. Not done for those parts: leaving the PHY's
ultra low power mode and the LANPHYPC toggle, the I219's descriptor
ring flush before a reset, K1/EEE workarounds, the management engine
handshake, and reading the flash. Fibre and SerDes parts, the
82543/82544, 80003ES2LAN, ICH8-ICH10 and 82577-82579 are not taken. The
82574L is driven by MSI, not MSI-X. Only the 82540EM and 82574L run in
the tests (QEMU); the rest is untested.

### Realtek RTL8139

`Drivers.Rtl8139` (with `.Registers`) drives the 10/100 RTL8139 (QEMU
`rtl8139`; also the Accton, D-Link, Planex, AboCom, Allied Telesyn,
Delta and Addtron cards built on it) through its I/O ports. The card
writes received frames one after another into the 32 KiB ring, each
behind a status/length header; "wrap" mode lets a frame run on past the
end, so frames are never split. The driver reads while the card says
the ring is not empty and writes back how far it read (minus 16, as the
card wants); a broken header restarts the receiver. Four transmit slots
are used strictly in turn, each with its own buffer; writing a slot's
length starts it. Interrupts come on the PCI line; the link is the
PHY's basic mode status (read twice: it latches a loss), and a link
change raises the "packet underrun / link change" interrupt. The
missed-packet counter feeds the statistics.

### Realtek RTL8168/8111 and RTL8125/8126

The Realtek gigabit (RTL8168/8111) and multi-gigabit (RTL8125, RTL8126)
chips share the descriptor format (an "owned by the card" bit and an
"end of ring" bit, no head or tail registers), the station address,
command, configuration and descriptor address registers, and the tally
counters. `Drivers.RealtekGigabit` (with `.Registers` and `.Rings`)
holds that: the card record, the rings, interrupts by MSI or line, the
deferred routine, the statistics (the chip dumps its tally counters to
a page when asked; the driver asks every two seconds and reads the
answer on the next round, so nothing waits), and suspend to RAM. A chip
unit gives it a `TRealtekChip`: where its interrupt registers are and
how wide, how to ring its transmit poll register, how to bring the chip
from any state to running, and how to read its link. QEMU emulates
none of these chips: they are untested.

`Drivers.Rtl8168` (10EC:8168, 10EC:8161): 16-bit interrupt registers at
3Ch/3Eh, transmit poll at 38h; reset, the station address (or its
power-on copy at 19E0h), the largest frame, the rings, receive and
transmit configuration; the link from the PHY status register. Not
done: the per-version PHY tuning and PHY firmware patches Linux applies
to some RTL8168 versions, and the RTL8169 (PCI) parts.

`Drivers.Rtl8125` (10EC:8125 RTL8125, 10EC:3000 Killer E3000, 10EC:8126
RTL8126, 10EC:5000 Killer E5000): 32-bit interrupt registers at
38h/3Ch, transmit poll at 90h (only the first of the chip's queues is
used), and the MAC's and PHY's internal registers reached through the
OCP windows (`Drivers.RealtekOcp`: B0h for the MAC, B8h for the PHY,
each access under a spin lock and with a bounded wait). The version is
read from the XID bits of the transmit configuration
(`Drivers.Rtl8125.Versions`), as the reference drivers do:

| XID | Version | PHY firmware patch |
|---|---|---|
| 609 | RTL8125A | rtl_nic/rtl8125a-3.fw |
| 641 | RTL8125B | rtl_nic/rtl8125b-2.fw |
| 688, 689 | RTL8125D | rtl_nic/rtl8125d-1.fw, rtl8125d-2.fw |
| 681 | RTL8125BP | rtl_nic/rtl8125bp-2.fw |
| 649, 64A | RTL8126A | rtl_nic/rtl8126a-2.fw, rtl8126a-3.fw |

A chip with another XID is logged and set up as the RTL8125B (or, on an
RTL8126 ID, the RTL8126A). `Drivers.Rtl8125.Setup` brings the chip up
in the order and with the values of Linux's r8169 (`rtl_hw_init_8125`,
`rtl_hw_start_8125`, `rtl_hw_start_8125_common`): receive gated off,
out-of-band mode left, the link list FIFO, a reset; the PLL and PHY
powered up and waited for ("LAN on"); with the configuration unlocked,
ASPM and clock requests off in the chip and on its PCI Express link
(those link states cause drops and stalls on these chips), interrupt
coalescing, receive side scaling and the extra queues off, the legacy
transmit descriptor format, the MAC's FIFO and timing values, EEE off
in the MAC, receive ungated; the largest frame, the station address
(from the power-on copy at 19E0h, else the address registers), the
rings, receive and transmit on. Then the PHY: the firmware patch if one
was loaded, advanced link-down power saving and EEE off, 10/100/1000
and 2.5G (5G on the RTL8126) advertised, autonegotiation restarted. The
link (up to 5000 Mbit/s, duplex) comes from the MAC's PHY status
register; while it stays down, the PHY status, BMCR, BMSR, the
PHY-specific status and the PHY state are logged after 10 and 60
seconds. The boot log names the version, its XID and the PCI revision.
Not done: the per-version PHY tuning tables and the PCI Express PHY
(EPHY) values Linux writes.

**Firmware patches.** Linux loads a PHY patch for every RTL8125/8126
version but treats it as optional (it carries on without the file);
this driver does the same: every version is set up without one, and
the patch, when it arrives, is applied on top. The driver asks for the
file through `Io.Firmware` (`RequestFirmware`); drivers start before any
volume is mounted, so `Io.Startup` calls `DeliverRequestedFirmware`
once the volumes are, which reads `/lib/firmware/<name>` from the
system volume (`make system-disk` installs it there from the
linux-firmware download of `scripts/ethernet-firmware.list`) and calls
each driver back at passive level with the contents (or nil: the
missing file is logged and the driver goes on without it); later
requests are answered at once. `Drivers.RealtekFirmware` reads the file
in Linux's rtl_fw format (r8169_firmware.c): an optional header (zero
magic, version string, the operations' offset and count, a checksum
making the bytes add to zero), then 32-bit operations that read and
write PHY registers - or, after "change to MAC", MAC registers through
the MCU window - in MDIO-style pages, keep the last value read,
compare, skip, jump back, and wait. Every operation and jump is checked
before anything runs, and a run stops after a million steps. The patch
is applied with the card's configuration lock held (the PHY is set up
again, and autonegotiation restarted, right after), and again on every
set-up after that (waking from suspend to RAM).

### Intel I225 and I226 (igc; untested on hardware)

`kernel/drivers/network/Drivers.Igc*.pas`, module `igc`, from Linux
7.3.7's `drivers/net/ethernet/intel/igc` for all 16 devices of
`igc_pci_tbl` (I225-LM, -V, -I, -IT, -K, -K2, -LMvP, I220-V, I221-V,
I226-LM, -V, -IT, -K, -LMvP and the two blank-NVM IDs). The work is in
pure units that reach the card only through access routines (read,
write, and Linux's four kinds of wait), so they run unchanged on the
build machine:

- `Drivers.Igc.Registers`: `igc_regs.h`, `igc_defines.h`, `igc_base.h`
  and igc.h's constants, converted by script, values as Linux has them.
- `Drivers.Igc.Hardware`: `struct igc_hw`, the register access with
  `igc_rd32`'s link-lost check (an all-ones read with register 0 all
  ones too: every later read answers all ones, no write goes out, and
  the worker logs `PCIe link lost, device now detached`), the SWSM and
  SW_FW_SYNC semaphores, EERD and shadow RAM reads, the checksum, the
  I225 flash update and the station address (`igc_i225.c`, `igc_nvm.c`).
- `Drivers.Igc.Mac`: `igc_mac.c`, `igc_phy.c` (MDIC, the GPY's MMD
  access, autonegotiation with the 2.5G advertisement in MMD 7.32,
  forced speeds), `igc_set_eee_i225`, `igc_set_ltr_i225` and `igc_base.c`.
- `Drivers.Igc.Adapter`: igc_main.c's hardware sequences: `igc_reset`
  (PBA 34K, the flow control watermarks), `igc_sw_init` and the queue
  layout (min(4, processors) RSS queues, paired above 2; q-vectors
  rx-only then tx-only when unpaired), `igc_configure` (receive mode
  with the multicast hash and RLPML 1648, TCTL, RSS key and indirection
  table, RXCSUM PCSD and CRCOFL, RCTL, the station address filter, the
  rings, the FIFO flush), MSI-X (GPIE, IVAR_MISC, the IVARs, EIAC, EIAM,
  EIMS), the masks, ITR (`igc_update_itr`, `igc_set_itr`,
  `igc_update_ring_itr`, `igc_write_itr`), `igc_has_link`,
  `igc_update_stats`, igc_down's hardware part, `__igc_shutdown`'s wake
  filters and `__igc_resume`'s, and `igc_leds.c`'s LEDCTL fields.
- `Drivers.Igc.Rings`: the advanced descriptors: one 2 KiB buffer per
  receive descriptor (refilled 16 at a time, the next descriptor's
  length cleared), one transmit descriptor per frame (DTYP_DATA, DEXT,
  IFCS, EOP, RS, PAYLEN; frames under 17 bytes padded, TCTL.PSP pads
  the rest), the queue stopped below DESC_NEEDED free and woken at twice
  that, and `igc_clean_tx_irq`'s hang check.
- `Drivers.Igc`: the kernel's side. Probe as `igc_probe`: memory and bus
  mastering, ASPM L1.2 off on the I226 (`Io.PciLinkStates`, Linux's
  `pci_disable_link_state`), BAR 0, the invariants, `igc_sw_init` with a
  random RSS key, the reset, the NVM checksum when there is a flash, the
  address, RXPBS and TXPBS, autonegotiation with 0xaf advertised, flow
  control by default, wake on magic packet, `igc_reset`, the hardware
  control taken, EEE off (as 7.3.7 leaves it at probe). Then the open
  (the class has no open of its own): 256 descriptors a ring, the PHY
  up, `igc_configure`, the interrupts, the watchdog. The log has the
  NVM image version and the GPY firmware word as ethtool's firmware
  version prints them (`MAC: 00:a0:c9:12:34:56, firmware 2017:8325,
  4 rx and 4 tx queues by MSI-X`), and Linux's link lines (`NIC Link is
  Up 2500 Mbps Full Duplex, Flow Control: RX/TX`, `NIC Link is Down`).

Interrupts are Linux's: MSI-X with vector 0 for the other causes and
one per q-vector (`ConnectPciExtendedMessageVectors`, new in
`Io.PciMessageInterrupts`: several entries, each with its handler,
programmed again on resume), else MSI with one queue pair, else the
shared line (INT_ASSERTED checked). A ring vector's handler writes its
pending ITR and queues the vector's deferred call, NAPI's poll:
transmit cleaned up to 128 frames, receive up to 64, the vector's EIMS
bit set again only when both finished. The other vector's handler reads
ICR and leaves the rest to a deferred call (DRSTA queues a reset, a
link change the watchdog). The work Linux puts in work items runs in a
worker thread per card under the card's mutex (rtnl's place): the
watchdog every 2 s (1 s while a link change settles), with the 1000
Mbit/s wait for the remote receiver, the statistics, the reset when the
link went with frames queued, the hang check armed, and the transmit
timeout the network layer does not have (`dev_watchdog`'s 5 s on a
stopped queue). A transmit unit hang goes to the health reporter
`reset`, whose recovery is `igc_reset_task` (the ladder takes over if it
keeps failing).

Power: suspend to RAM is `__igc_shutdown` (the card closed, wake on
magic packet with PME armed through `WakePciFunctionFromD3`), resume is
`__igc_resume` (the wake packet from WUPM handed up if it woke the
machine); runtime suspend is the shutdown with wake on link change and
the idle routine lets the device go only while it has no link,
`pm_schedule_suspend`'s 5 s as the delay. Runtime power is forbidden
until allowed, as Linux's PCI default, and the class hold of an
interface that is up keeps it up anyway. `DriverFlagNoDirectComplete`
as Linux's `DPM_FLAG_NO_DIRECT_COMPLETE`. PCI Express errors:
`igc_io_error_detected`, `igc_io_slot_reset` (configuration restored,
L1.2 off again, `igc_reset`, WUS cleared) and `igc_io_resume`; the card
is closed rather than only taken down, since its MSI-X table goes with
the reset.

Decided against Linux, with the reasons:

- PTP, TSN (Qbv, launch time, frame preemption) and XDP are not built:
  the Ethernet class survey (driver-framework-classes.md, "Ethernet")
  does not ask for them, and the network class has no time stamping.
- No checksum or segmentation offload: the class has no offload flags,
  so frames come finished and no context descriptor is needed (as
  `igc_tx_csum` does without CHECKSUM_PARTIAL). RXCSUM is set as
  `igc_setup_mrqc` sets it; receive checksum verdicts are counted, not
  passed up.
- EEE stays off at probe, as Linux 7.3.7 leaves it (`igc_reset` turns
  it on with all three speeds afterwards only when ethtool enabled it).
- The GPY firmware word is read and logged; 7.3.7 has no version check.
- No LED class in the kernel: the LEDCTL routines are there
  (`IgcLedSet`, `IgcLedGet`), LEDCTL is left as the NVM set it, as
  Linux leaves it until a trigger is chosen.
- No VLAN filters, unicast list, ntuple rules or jumbo frames (the class
  has none); frames above 1648 bytes are dropped by RLPML.
- The transmit queue is the sending processor's (netdev_pick_tx's XPS
  default without a hash).

Tests: `make igc-test`. Linux's own `igc_mac.c`, `igc_phy.c`,
`igc_nvm.c`, `igc_i225.c` and `igc_base.c` are compiled unchanged
(`tools/IgcLinuxTrace`, `make igc-traces LINUX_SOURCE=...`) over a
modelled I225 and I226 (registers, an NVM with the address, the
starter version and the checksum, a GPY PHY with its identifier and
firmware word, MDIC and the MMD space, PHPM, the link at 1000 and 2500
Mbit/s) and write every access and wait; the Pascal units replay all
2602 lines of each trace access by access (invariants, reset, NVM,
versions, init_hw, EEE on and off, PHY down and up with setup_link, the
FIFO flush, the multicast table, link up at 1000, down, up at 2500).
The adapter's part (igc_main.c, too entangled with netdev to compile)
is checked on a register file with values worked out from igc_main.c
and the headers: the queue and vector layout, the watermarks, every
register igc_configure writes, MSI-X, one frame sent and one received,
the interrupt causes, close, the LEDs and the wake filters. QEMU has no
I225, so the kernel side is untested.

### Broadcom GENET v5 (untested)

The Raspberry Pi 4's Gigabit Ethernet (`Drivers.Genet`, registers in
`Drivers.Genet.Registers`, its MDIO bus in `Drivers.Genet.Phy`, the PHY
handling shared with the Pi 5's GEM in `Drivers.EthernetPhy`), an ACPI
platform device (`BCM6E4E`). **It has never run**: QEMU has no GENET,
and it was written from the register layout of Linux's bcmgenet driver
(used as documentation) without a Pi at hand.

- Start-up: the version register must say v5 (major field 6); the UMAC
  is reset and set up (2-byte receive alignment, no status blocks,
  promiscuous: the network layer filters), the port set for an external
  RGMII PHY, the PHY found on MDIO (address 1 first, then a scan) and
  reset, autonegotiation advertising 10/100/1000.
- The station address: `_DSD` `local-mac-address` (or `mac-address`),
  else the VideoCore mailbox's board address, else what the MAC
  registers hold.
- DMA: the default queue (ring 16) each way, 256 descriptors (in the
  controller's own register space, so they are MMIO writes), each with a
  2 KiB streaming buffer below 4 GiB with cache maintenance around every
  frame (`Io.Dma`).
- Interrupts from `_CRS` interrupt 0 (receive and transmit done); a
  deferred call takes received frames and reclaims sent ones; without
  the interrupt a 10 ms timer polls. The link is read from the PHY every
  second; UMAC speed and duplex follow it.
- Uncertain (check first on hardware): the per-ring and DMA engine
  register offsets, the reset sequence, the RGMII delay setup for
  `rgmii-rxid` (receive delay in the PHY through its shadow registers,
  transmit delay by the MAC), and whether the receive length counts the
  2-byte pad. No suspend to RAM handling.

### Cadence GEM, the Raspberry Pi 5's Ethernet (untested)

The Ethernet controller inside RP1 (`Drivers.CadenceGem`, registers in
`.Registers`, descriptors in `.Descriptors`, the MDIO bus in `.Mdio`), a
device tree platform device (`raspberrypi,rp1-gem`, `cdns,macb`) that
`Drivers.Rp1` gave its memory and interrupt. Written from Linux's
macb_main.c; **it has not run**: QEMU has no Pi 5.

- Start-up: the module id must say GEM and design config 6 must offer
  64-bit DMA (RP1 sees RAM at bus address 10_0000_0000). Reset (receive
  and transmit off, statistics cleared, all interrupts off), then the
  network configuration (MDC = 200 MHz / 96, bus width from design
  config 1, 2-byte receive offset, check sequence dropped, promiscuous,
  1536-byte frames), RGMII in the user I/O register, the management port
  on, the AXI pipeline from `cdns,aw2w-max-pipe`/`cdns,ar2r-max-pipe`/
  `cdns,use-aw2b-fill`, 50 us interrupt moderation, DMA configuration (2
  KiB receive buffers, bursts of 16, full packet buffers, 64-bit
  addresses, no timestamp words, no checksum offload).
- The address: `local-mac-address` (the firmware fills in the zeros of
  the .dtb), else the specific address 1 registers the firmware's
  network boot left.
- The PHY (`Drivers.EthernetPhy`, shared with GENET): the address of the
  node `phy-handle` names (1 on the Pi 5: the BCM54213PE), else a scan;
  reset, the RGMII delays of `phy-mode` (`rgmii-id`: both in the PHY,
  through the Broadcom shadow registers), autonegotiation for
  10/100/1000.
- Rings: 128 descriptors each way, 16 bytes (address low with the
  used/wrap bits, control or status, address high), in one shared DMA
  buffer (uncached for this non-coherent device) with an idle pair for
  the GEM's other queues; 2 KiB streaming buffers. Turning the MAC off
  rewinds its queue pointers, so each link up fills both rings afresh
  (frames queued while the link was down are dropped). Receiving takes
  descriptors the GEM marked used; transmitting writes the control word
  last and sets "start transmission".
- The interrupt is RP1's 6 (level), a MIP vector; the handler reads and
  clears the interrupt status, a deferred call does the work, RP1's
  IACK follows. Without it a 10 ms timer polls. The link is read every
  second.
- Diagnostics: if the link has been up 10 s and nothing was received,
  one `[gem] ... nothing received` line gives the controller's frame,
  FCS, no-buffer and overrun counters, receive and transmit status,
  control, configuration and interrupt mask and the bus errors seen;
  `gemdebug` logs that line every 10 s.
- `make gem-descriptor-test` checks the descriptor words on the host.
- Uncertain: whether RP1's clocks for the GEM are running as the
  firmware left them (no RP1 clock driver), the PHY reset line (RP1 GPIO
  32) being released, and the interrupt moderation units.
