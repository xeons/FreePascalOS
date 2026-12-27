# Qualcomm Wi-Fi (ath11k)

<!-- summary: the ath11k port for QCA6390, WCN6855 (QCA2066, QCA6698AQ) and QCN9074: the MHI host, the IPC router and QMI, the firmware conversation, the HAL, copy engines, HTC, HTT's version and WMI to the unified ready event, the definitions generated from Linux's headers and the host tests that run Linux's own hal.c and wmi.c, what is left before an adapter -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md). The 802.11 layer the driver
will plug into is described in [wireless.md](wireless.md); its older
sibling is [wireless-ath10k.md](wireless-ath10k.md).

## Qualcomm 802.11ax Wi-Fi (ath11k: QCA6390, WCN6855, QCN9074)

`Drivers.QualcommWireless` (module `ath11k`) and the units
`QualcommWireless.*` in `kernel/drivers/network/wireless` translate
Linux 7.3.7's ath11k (`drivers/net/wireless/ath/ath11k`,
BSD-3-Clause-Clear) for the PCI chips of `ath11k_pci_id_table`. They run
over three buses Linux keeps outside the driver, in
`kernel/drivers/bus` and shared as the `qualcomm-mhi` library
(`kernel/programming-interface.list`) for ath12k later:

| Unit | Linux | What |
|------|-------|------|
| `Mhi.Definitions` | `drivers/bus/mhi/common.h`, `host/internal.h`, `include/linux/mhi.h` | registers, contexts, ring elements, states, the PM transition table |
| `Mhi.Host` | `drivers/bus/mhi/host/{init,main,boot,pm}.c` | one controller on one thread: contexts, BHI and BHIe (FBC) download, the state machine to mission mode, event and command rings, channels, M1/M2/M3, SYS_ERR and RDDM |
| `Qualcomm.QmiEncoding` | `drivers/soc/qcom/qmi_encdec.c`, `include/linux/soc/qcom/qmi.h` | the TLV encoder and decoder over element tables |
| `Qualcomm.Qrtr` | `net/qrtr/af_qrtr.c`, `ns.c`, `mhi.c`, `drivers/soc/qcom/qmi_interface.c` | the IPC router for one remote node, its name service, flow control, QMI transactions and indications |

| PCI id | Chip (revision) | Linux hw_params | Firmware directory |
|--------|-----------------|-----------------|--------------------|
| 17cb:1101 | QCA6390 (SoC 2.x) | qca6390 hw2.0 | `ath11k/QCA6390/hw2.0` |
| 17cb:1103 | WCN6855 (SoC 2.0/2.1) | wcn6855 hw2.0, hw2.1 | `ath11k/WCN6855/hw2.0`, `hw2.1` |
| 17cb:1103 | QCA2066 (2.1, sub version 0x1019x0e1) | qca2066 hw2.1 | `ath11k/QCA2066/hw2.1` |
| 17cb:1103 | QCA6698AQ (2.1, sub version 0x001e60e1) | qca6698aq hw2.1 | `ath11k/QCA6698AQ/hw2.1` |
| 17cb:1104 | QCN9074 | qcn9074 hw1.0 | `ath11k/QCN9074/hw1.0` |

The AHB chips (IPQ8074, IPQ6018, IPQ5018) and WCN6750 (hybrid bus, no
MHI) are in the generated parameter table but have no bus driver.

### Units

- Generated, do not edit:
  - `QualcommWireless.QmiMessages` by
    `tools/WirelessTest/make-qualcomm-qmi.py ath11k`: every message
    structure of `ath11k/qmi.h` as a `{$packrecords C}` record, its
    constants and every element table of `qmi.c` with the numbers gcc
    has; with it the host test's include
    `WirelessTest.QualcommWirelessQmiMessages.inc` (every field's offset,
    and per message table a filled structure and the bytes Linux's
    `qmi_encdec.c`, compiled on the host, made of it).
  - `QualcommWireless.HardwareTables` by
    `tools/WirelessTest/make-qualcomm-hardware.py`: `core.c`'s
    `ath11k_hw_params` (the fields the driver uses) and `hw.c`'s
    register tables, evaluated by gcc.
  - `tools/WirelessTest/WirelessTest.QualcommLayouts.inc` by
    `make-qualcomm-layouts.py`: MHI and QRTR sizes, offsets and
    constants, and `ath11k/mhi.c`'s controller configurations.
  - `QualcommWireless.HalDefinitions` and `QualcommWireless.WmiDefinitions`
    by `tools/WirelessTest/make-qualcomm-wlan.py`: the top-level
    definitions of `hal*.h`, `rx_desc.h`, `ce.h`, `htc.h`, `dp*.h`,
    `hw.h` and `wmi.h` copied into one C file, compiled, and what does
    not compile alone (host structures with locks, macros of the
    driver's state; `build/qualcomm-wlan-left-out.txt`) left out one gcc
    error at a time. Every device structure is a packed record at gcc's
    offsets (bit fields and unions as reserved bytes), every `#define`
    and enum member as gcc evaluates it (the numbers of `core.h`,
    `reg.h`, `mac.h`, `debug.h`, `dp_tx.c`, nl80211's bands too, and
    `core.h`'s `struct ath11k_smbios_bdf`), and the tables as Linux's own
    code makes them: `hw.c`'s copy engine, service, ring mask, TCL-to-WBM
    and HAL tables, `ce.c`'s host attributes, the SRNG configuration of
    `hal.c`'s `ath11k_hal_srng_create_config` run for every register
    table, the HAL register macros per table, `wmi.c`'s TLV policy as
    minimum lengths, what each `ath11k_hw_params` entry names, and the
    `wmi_init_config` of each `ath11k_hw_ops`. The same run writes the
    host test's includes `WirelessTest.QualcommWlanLayouts.inc` (every
    record's size and offsets), `WirelessTest.QualcommHalTrace.inc` and
    `WirelessTest.QualcommWmiTrace.inc` (below).
  - `QualcommWireless.RxDescriptors` by the same run
    (`qualcomm_rx_descriptors.py`): `hw.c`'s RX descriptor accessors
    (every `rx_desc_*` member of `struct ath11k_hw_ops`,
    `mpdu_info_get_peerid`, `tx_mesh_enable`) for the IPQ8074 (QCA6390),
    QCN9074 and WCN6855 layouts, each body matched to one of the shapes
    `hw.c` uses and stopped on any other, the offsets and masks as gcc
    has them, and each operations table's functions
    (`Ath11kRxDescriptorOperations(Ath11kOperations*)`).
  - `QualcommWireless.MacTables.inc` (`qualcomm_mac_tables.py`):
    `mac.c`'s three channel tables with `CHAN2G`/`5G`/`6G`'s power and
    antenna gain, and `ath11k_legacy_rates`.
- Pure, host-tested: `QualcommWireless.Hardware` (the device table, the
  revision read, the MSI users of `pcic.c`, the windowed register
  access, `ath11k_pci_sw_reset`, the MHI configurations),
  `QualcommWireless.Qmi` (`qmi.c`'s events, `core.c`'s board names,
  board-2.bin search and SMBIOS board variant, `fw.c`'s firmware-2.bin,
  `ath11k_qmi_firmware_start` and `_stop`),
  `QualcommWireless.Hal` (`hal.c`: SRNG rings, set-up writes, rdp and
  wrp, producer and consumer access, LMAC rings through shared memory,
  shadow registers, copy engine and link descriptors),
  `QualcommWireless.CopyEngine` (`ce.c`: pipes, the three rings of each,
  the MSI data of each ring, receive buffers, send and reap, the copy
  engines' shadow registers), `QualcommWireless.Htc` (`htc.c`),
  `QualcommWireless.Htt` (the HTT service and version exchange of
  `dp.c`, `dp_tx.c`, `dp_rx.c`), `QualcommWireless.Wmi` (`wmi.c` to the
  unified ready event, with `hw.c`'s resource configurations),
  `QualcommWireless.DataPath` (the data path's set-up: `dp.c`'s
  `ath11k_dp_alloc`, `ath11k_dp_pdev_reo_setup` and
  `ath11k_dp_pdev_alloc`, `dp_rx.c`'s ring and buffer set-up and the
  monitor attach, `dp_tx.c`'s HTT SRNG set-up and RX filter messages,
  `hal_tx.c`'s DSCP-TID maps and data ring init, `hal_rx.c`'s REO
  command ring init, `hw.c`'s three `reo_setup`s; DMA, RX buffers and
  HTT sends come through a platform record), `QualcommWireless.WmiCommands`
  (the commands of a station up to scanning: pdev and vdev parameters,
  vdev create and delete, probe request OUI, DFS phy error offload, LRO
  seeds, scan channel list, scan start with `ath11k_wmi_start_scan_init`
  and what `ath11k_mac_op_hw_scan` fills, scan stop, station power save
  parameters, current country), `QualcommWireless.WmiPeerCommands` (the
  commands of a connection: vdev start and restart, up, down, stop; peer
  create, delete, parameters, TID flush, RX reorder queue, association;
  key installation; management frames by reference; power save mode,
  keep-alive, WMM; not called by the driver yet),
  `QualcommWireless.WmiEvents` (`wmi.c`'s `ath11k_pull_*` functions of a
  station's events: scan, management RX with the frame's place,
  management TX completion, vdev start response, stopped and deleted,
  peer deleted, key installed, peer association confirmed, roam,
  kick-out, both regulatory channel lists with their 2.4, 5 and 6 GHz AP
  and client rules), `QualcommWireless.Mac` (a radio as `mac.c` and
  `reg.c` drive it up to scanning: `ath11k_mac_setup_channels_rates`'
  channels in the phy's range, the regulatory rules applied as cfg80211
  does to a 20 MHz channel, `ath11k_mac_op_start`, `ath11k_reg_update_chan_list`,
  `ath11k_mac_op_add_interface` for a station, `ath11k_mac_op_hw_scan`
  with `ath11k_start_scan`, the stop, abort and timeout, `ath11k_scan_event`'s
  state machine, `ath11k_mgmt_rx_event` into frames for the wireless
  layer; waits, frames and the scan's end through a platform record),
  `QualcommWireless.DataPathTransmit` (`dp_tx.c` at run time:
  `ath11k_dp_tx` for native Wi-Fi data frames, each copied into a DMA
  slot whose index is the descriptor's MSDU id, the QoS control dropped
  as `ath11k_dp_tx_encap_nwifi` does, `hal_tx.c`'s
  `ath11k_hal_tx_cmd_desc_setup` after the entry's TLV header, the ring
  retry, `ath11k_dp_shadow_start_timer`; the completion handler with
  `ath11k_dp_tx_status_parse` and the HTT completion's statuses; the
  shadow timers' handler; `ath11k_dp_tx_htt_h2t_ppdu_stats_req`;
  `ath11k_dp_vdev_tx_attach`'s TCL metadata and address search; the
  peer list of `peer.c` from HTT's peer map and unmap messages; may be
  called at dispatch level for a frame: the platform's lock, no logging),
  `QualcommWireless.DataPathReceive` (`dp_rx.c` at run time:
  `ath11k_dp_process_rx` over a REO destination ring, the MSDU's buffers
  by cookie, `ath11k_dp_rx_msdu_coalesce`, `ath11k_dp_rx_h_ppdu`'s band
  and frequency, `ath11k_dp_rx_h_mpdu`'s encryption type and flags,
  `ath11k_dp_rx_h_undecap_nwifi`, the replenish; the WBM error ring's
  buffers taken back and counted), `QualcommWireless.ReceiveQueues`
  (`hal_rx.c`'s REO queue descriptor size and set-up,
  `ath11k_peer_rx_tid_setup`'s first set-up, `ath11k_dp_peer_setup`).
- Kernel: `Drivers.QualcommWireless` (PCI, MSI, DMA, firmware files, the
  thread; the data path serviced on the thread after the copy engines:
  TCL completions, WBM errors, the REO destination rings, the shadow
  timers; CE5's HTT messages to `QualcommWireless.Htt`, its peer
  messages to the peer list; the received frames to the wireless layer
  with ieee80211_rx_status's flags as the layer's).

### Bring-up

1. Probe (`ath11k_pci_probe`): BAR 0 mapped, coherent DMA below 4 GiB,
   `TCSR_SOC_HW_VERSION` (and `TCSR_SOC_HW_SUB_VER` through window 0x32
   for WCN6855 2.1) picks the revision, its parameters and MSI
   configuration; one MSI vector (`msi_config_one_msi`).
   `ath11k.stage=1` stops here.
2. The thread: firmware-2.bin looked for (its AMSS and M3 images), else
   amss.bin for MHI; `ath11k_pci_power_up`: the software reset (LTSSM,
   interrupt clear, QFPROM power, the L1SS fix where `fix_l1ss`, the
   BHIe vectors, the debug registers, the SoC global reset, MHICTRL
   reset), ASPM off, MHI prepared and powered up synchronously (BHI
   loads the first 512 KiB, BHIe the image, to mission mode).
   `ath11k.stage=2` stops here.
3. The IPCR channels (20 out, 21 in) started, the router's HELLO; the
   firmware's HELLO and NEW_SERVER for WLFW (service 0x45, instance
   version | instance << 8) connect the QMI client.
4. `ath11k_qmi_driver_event_work`'s order: indication register, host
   capability (nm_modem: HOST_CSTATE, internal sleep clock, global
   reset, PME D3cold), the memory request (a block that cannot be had
   is answered empty and the firmware asks again in small ones), memory
   ready: target capability (chip, board, SoC, firmware version and
   build id), regdb.bin from board-2.bin for chips with a regulatory
   database, the board data (board-2.bin by the full name, without the
   variant, by chip id, then board.bin) in 6144-byte BDF segments,
   M3 by address and size, then firmware ready.
5. The driver says `firmware ready` with the chip and board ids.
   At probe the HAL (`ath11k_hal_srng_init`: rdp, wrp, the generated
   SRNG configuration) and the copy engine pipes of the chip's host
   table were set up, the MSI address and data read from the MSI
   capability.
6. `ath11k_core_start_firmware`: the copy engines' shadow registers,
   then wlan_ini (where `fw_wmi_diag_event`), the WLAN configuration
   (`hw.c`'s target copy engines and service map, the shadow registers
   v2 of chips with `supports_shadow_regs`, at most 36) and mission mode.
7. `ath11k_ce_init_pipes`, HTC initialized with the endpoint count of
   the preferred hardware mode, the receive buffers posted, HTC's ready
   message (`htc ready: N credits of M bytes`).
8. `ath11k_core_start`'s order: the HTT data service, a WMI control
   service per endpoint, HTC's setup complete, the service ready events
   (service ready, service available, service ready ext and ext2), the
   init command, the unified ready event, the DBS hardware mode on
   single-pdev chips with two RXDMAs, HTT's version (major 3). The
   data path is set up where Linux does it: `ath11k_dp_alloc` after the
   copy engine pipes (`failed to init DP`; the WBM idle link ring with
   its 32768 link descriptors in three banks of about 1.3 MiB, the
   SW2WBM, TCL, REO and WBM rings, the DSCP-TID maps),
   `ath11k_dp_pdev_reo_setup` after the service ready events (`failed
   to initialize reo destination rings`), and after the ready event
   `ath11k_dp_pdev_alloc` per radio (`failed to attach DP pdev`: the
   RXDMA refill, MAC buffer, error destination and monitor rings, about
   6100 RX buffers of 2 KiB carved from 64 KiB DMA chunks, the HTT SRNG
   set-up messages, the monitor descriptor banks on chips with one
   RXDMA per MAC). The driver says `wmi ready` with the MAC address.
9. The radio (`ath11k_mac_register`, then what mac80211 asks first):
   the regulatory channel list the firmware sent during WMI's start
   (kept until the radio exists, `ab->reg_info_store`) applied to the
   channels; on `current_cc_support` chips (WCN6855) the SMBIOS country
   sent with `WMI_SET_CURRENT_COUNTRY_CMDID` (`failed set cc code for
   mac register`), whose answer is a new channel list; `ath11k_mac_op_start`
   (PMF QoS, dynamic bandwidth, the probe OUI with the spoofing service,
   ARP AC override, DFS offload, mesh multicast, the chain masks, the
   scan channel list, LRO seeds from the kernel's random numbers, idle
   power save; `the radio did not start`); the station's vdev 0 with
   native Wi-Fi encap and decap, NSS, the three station power save
   parameters, power save off and the RTS threshold (`the station
   interface was not created`). The adapter is registered (`adapter
   registered: N + N + N channels; scanning only`) and the thread loops:
   the interrupt's work every 100 ms or on the MSI, the wireless layer's
   requests (its routines wait on the thread: scan, cancel), the scan's
   timeout. Before the radio starts the data path at run time begins
   (`failed to start the data path` if the slots' DMA is not there):
   `ath11k_mac_op_start`'s PPDU stats request goes out with
   HTT_PPDU_STATS_TAG_DEFAULT. Joining, keys and frames to send are
   refused with the reason (`join refused: connecting ... is not written
   yet`) until the connection is written (below).

One thread does all of it. The MSI handler only queues a deferred call;
the deferred call signals the thread's event; every wait of MHI, the
router and QMI runs `MhiService` (the state worker, the interrupt
vector's threaded handler and the event rings) before it sleeps.

### Log lines

```
ath11k 03:00.0 17cb:1103: wcn6855 hw2.1, soc version 2.16, sub 17aa:9309, BAR 0 2048 KiB, MSI vectors: 1
ath11k 03:00.0 17cb:1103: mhi in mission mode
ath11k 03:00.0 17cb:1103: ath11k: chip_id 0x2
ath11k 03:00.0 17cb:1103: ath11k: board_id 0xff
ath11k 03:00.0 17cb:1103: firmware ready: wcn6855 hw2.1, chip_id 0x2, board_id 0xff, fw_version 0x110cffff
ath11k 03:00.0 17cb:1103: htc ready: 1 credits of 1792 bytes
ath11k 03:00.0 17cb:1103: wmi ready: xx:xx:xx:xx:xx:xx, radios 1, rf chains 2, htt 3.N
ath11k 03:00.0 17cb:1103: the monitor status ring's default filter waits for the data path at run time: 0
ath11k 03:00.0 17cb:1103: adapter registered: N + N + N channels; scanning only (connecting is not written yet)
```

`could not load ath11k/.../amss.bin (make wifi-firmware, then make
system-disk)` when the firmware is missing; `no board data for` with the
name it looked for; `firmware crashed: MHI_CB_EE_RDDM` when the firmware
dies (no recovery yet). The data path's warnings are Linux's
(`tx completion for unknown msdu_id`, `htt tx completion for unknown
msdu_id`, `Unknown htt tx status`, `peer-unmap-event: unknown peer id`,
`frame rx with invalid buf_id`, `msdu len not valid`, `msdu_done bit in
attention is not set`, `invalid msdu len`) with the number; an HTT
message the driver does not read says `htt event not handled:` with its
type. On the way after firmware ready a step that
fails says what Linux's would (`failed to start firmware`, `failed to
connect to HTC`, `failed to receive wmi service ready event`, `failed to
send wmi init cmd`, `failed to receive wmi unified ready event`, `failed
to send htt version request message`) with the error number. A machine
whose SMBIOS has a QCA board variant (type 0xF8) says `smbios bdf
variant: NAME`.

### Firmware

`scripts/wifi-firmware.list` names linux-firmware's amss.bin, m3.bin,
board-2.bin and regdb.bin for every chip directory above (WCN6855 hw2.1
through WHENCE's links to hw2.0). `make wifi-firmware` fetches them,
`make system-disk` copies them to `/lib/firmware`. They are never in
the repository.

### Tests

`make wireless-test`:

- `WirelessTest.Mhi`: every MHI constant, size and offset against
  Linux's headers; the PM transition table; power-up against a modelled
  QCA6390 (BHI, BHIe with and without the second ELF, mission mode,
  channels 20 and 21 both ways), the RDDM path.
- `WirelessTest.QualcommQmi`: every ath11k QMI record's layout against
  gcc, and every message table encoded and decoded against Linux's
  `qmi_encdec.c` compiled on the host; the error paths.
- `WirelessTest.QualcommQrtr`: QRTR layouts and constants, and a
  conversation with a modelled node (HELLO first, the lookup's
  instance, request and response, indication, confirm_rx and RESUME_TX,
  the 5/10 flow control, version 2 headers, BYE).
- `WirelessTest.QualcommHardware`: the MHI configurations against
  `ath11k/mhi.c`'s compiled tables, revisions, parameters, windows, the
  reset's writes.
- `WirelessTest.QualcommQmiFlow`: board names, linux-firmware's WCN6855
  board-2.bin (from the firmware folder, else
  `~/Downloads/sources/ath11k-firmware`; skipped when neither has it),
  the SMBIOS variant search, and the whole QMI exchange with a modelled
  WCN6855 firmware, past firmware ready through wlan_ini, the WLAN
  configuration (decoded and compared with `hw.c`'s tables) and the mode.
- `WirelessTest.QualcommWlan`: every record of the generated units
  against gcc's sizes and offsets; Linux's own `hal.c`, compiled on the
  host with stubs (`qualcomm_hal_trace.py`), and `QualcommWireless.Hal`
  through the same ring set-ups and accesses on four register tables
  (with and without shadow registers), every register read and write,
  ring id, entry and descriptor compared; the copy engines and HTC
  against a modelled chip on WCN6855's tables (ring sizes, shadow
  registers, receive buffers, the ready message, service connection, a
  trailer's credit report, a send); the TLV walk and its policy; and
  Linux's own `wmi.c` and `hw.c` functions (`qualcomm_wmi_trace.py`) on
  events built with `wmi.h`'s structures for three chips (single pdev
  with two RXDMAs, QCN9074, a DBS chip): the state Linux keeps
  (capabilities, the service map, the preferred mode, the pdevs and
  their bands, regulatory capabilities, direct buffer rings, addresses)
  and every byte of the init and set hardware mode commands compared
  with `QualcommWireless.Wmi`'s.
- `WirelessTest.QualcommDataPath`: Linux's `dp.c`, `dp_rx.c`,
  `dp_tx.c`, `hal_rx.c`, `hal_tx.c` and `hw.c`'s `reo_setup` compiled
  on the host over `hal.c` (`qualcomm_dp_trace.py`, an aligned DMA
  allocator model and an RX buffer model the Pascal side copies) for
  WCN6855 and QCA6390 (shadow registers, one MSI) and QCN9074 (three
  TX rings, RXDMA per MAC, no MSI): every register access, every HTT
  message (SRNG set-up, RX filter) and a hash of every ring's memory
  compared with `QualcommWireless.DataPath`'s through `ath11k_dp_alloc`,
  the REO set-up, `ath11k_dp_pdev_alloc` and the RX filter.
- `WirelessTest.QualcommWmiCommands`: Linux's `wmi.c` command builders
  compiled on the host (`qualcomm_wmi_command_trace.py`), each with the
  Pascal call of `QualcommWireless.WmiCommands` generated next to the C
  call with the same arguments: 18 commands (two pdev parameters, a
  vdev parameter, vdev create and delete, OUI, DFS offload, LRO, three
  channel lists including one split over two messages with negative
  powers, three scans: active with elements, passive with an RNR-only
  6 GHz channel and 11d priority, SSIDs with a random address and a
  duration, two stops, power save, country) with and without the
  per-channel scan and passive start time services, every byte and the
  scan timeout compared; 29 more for a connection (vdev start and
  restart with HE160 and 80+80 centres, up with a transmitting BSSID,
  down, stop, the peer commands, association with and without hardware
  crypto and the legacy, HT, VHT and HE rate sets, keys, management
  frames by reference with and without off-channel TX, power save, WMM,
  keep-alive).
- `WirelessTest.QualcommWmiEvents`: Linux's `ath11k_pull_*` functions
  compiled on the host over `ath11k_wmi_tlv_iter` and its policy
  (`qualcomm_wmi_event_trace.py`) on 21 events built with `wmi.h`'s
  structures (a scan event, two in one message where the last is the one
  kept, one too short, one missing; a beacon with a second byte array,
  no frame, a frame longer than the event; every connection event; both
  regulatory lists with 2.4, 5 and 6 GHz rules including a 6 GHz rule in
  the 5 GHz list, none, too many), the result and its bytes compared.
- `WirelessTest.QualcommRxDescriptors`: the 91 accessors of `hw.c`
  compiled on the host on four pseudo-random descriptors, each through
  the operations table that names it, compared with
  `QualcommWireless.RxDescriptors` (values, pointers as offsets, the
  end-TLV copy, length store and mesh enable as hashes).
- `WirelessTest.QualcommMac`: a modelled WCN6855 (one pdev, two chains,
  2.4 to 7.1 GHz): every channel of the three tables, the regulatory
  rules (a channel outside every rule disabled, powers, DFS, bandwidth
  limits, the 6 GHz indoor client's rules), the capabilities handed to
  the wireless layer, `ath11k_mac_op_start`'s and
  `ath11k_mac_op_add_interface`'s commands in Linux's order, a scan the
  firmware starts with a foreign channel and a beacon (2437 MHz, -55
  dBm, 1 Mbit/s) and completes, a second refused while it runs, a
  cancelled one, one past its time that the firmware never answers, one
  never started.

- `WirelessTest.QualcommDataPathRuntime` (`WirelessTest.QualcommDpRuntimeTrace.inc`,
  made by `qualcomm_dp_trace.py` from Linux's own functions compiled on
  the host): three TCL data commands of `ath11k_hal_tx_cmd_desc_setup`,
  four WBM release entries through `ath11k_dp_tx_status_parse`, two
  peer map addresses of `ath11k_dp_get_mac_addr`, two PPDU stats
  requests (one and two RXDMAs) and six REO queue descriptors of
  `ath11k_hal_reo_qdesc_setup` (non-QoS and QoS TIDs, windows 0 to 256,
  sequence numbers past 4095, WPA PN checks), byte for byte. Then a
  modelled WCN6855: a QoS data frame enqueued (the TCL entry's fields,
  the copy without the QoS control), the shadow timer's two passes, a
  TQM completion acked with its RSSI, every slot taken and one refused,
  a firmware completion that gives room again, the peer map (twice),
  unmap and a message that is not the peer list's; the native Wi-Fi
  undecap of a first MSDU, a group frame with its CCMP header and a
  middle A-MSDU subframe.

QEMU has none of these chips; the driver itself is only built and
loaded by the module tests.

### What is left

In Linux's order after the unified ready event:

- The data path at run time, the rest: the REO exception ring
  (`ath11k_dp_process_rx_err`: link descriptors back to the WBM idle
  list, fragments), the WBM error ring's frames (`ath11k_dp_rx_h_null_q_desc`
  delivers frames that came before their queue, TKIP MIC failures; now
  they are counted and dropped), the RXDMA error rings, the REO status
  ring and the REO command ring (`ath11k_hal_reo_cmd_send` with its
  builders: queue update, cache flush; so `ath11k_peer_rx_tid_reo_update`,
  `ath11k_peer_rx_tid_delete` and `ath11k_dp_peer_rx_pn_replay_config`,
  which a WPA2 connection needs before its unicast frames are trusted:
  the receive side reports their PN as checked, as Linux does once the
  queue has it), the monitor status ring's default filter and its reap
  (`ath11k_mac_config_mon_status_default`, `mon_reap_timer`: the RSSI
  and the PPDU's rate), `ath11k_htt_pull_ppdu_stats` (counted now), the
  per-frame rates of `ath11k_dp_rx_h_rate`, A-MPDU RX sessions (the
  wireless layer has no ADDBA hook for SoftMAC drivers), and a modelled
  REO destination ring with chip descriptors in the host test; the
  scatter WBM idle list (`ath11k_dp_scatter_idle_link_desc_setup`, only
  for idle lists of 2 MiB and more: none of the PCI chips).
- `mac.c`, the connection: the builders and the events' readers are
  written and compared with Linux (`WmiPeerCommands`, `WmiEvents`); left
  is `ath11k_mac_op_sta_state` and `bss_info_changed` driving them
  (vdev start on the BSS channel, peer create and the peer map from HTT,
  management TX by reference with its DMA mapping held until the TX
  completion event, peer assoc from the association response's
  elements, vdev up, `ath11k_mac_op_set_key` for WPA2 and WPA3-SAE with
  PMF, the REO queue set-up per TID, power save, rate reports from the
  PPDU stats, disconnect through vdev down, peer delete, vdev stop), and
  the routines of `Wireless.Adapters` that now refuse with the reason
  (`Join`, `Associated`, `TransmitManagement`, `TransmitData`, `SetKey`,
  `SetRadio` off: `ath11k_mac_op_stop`).
- `mac.c` and `reg.c`, smaller pieces: the HT, VHT and HE capability
  elements of `ath11k_mac_setup_ht_vht_cap` and `ath11k_mac_setup_he_cap`
  (the adapter is registered without them, so probe requests carry
  none), the 11d scan of `WMI_TLV_SERVICE_11D_OFFLOAD` chips, cfg80211's
  automatic bandwidth across neighbouring rules (a rule's own maximum
  bandwidth is taken), the ETSI weather radar split and channels that
  fit only 10 or 5 MHz (disabled here), radios after the first (QCN9074
  DBS).
- Multiple MSI vectors for the copy engines and DP groups: the kernel
  connects one plain MSI (multi-vector is MSI-X only), so every chip
  runs on `msi_config_one_msi`; the copy engines' MSI data follow it.
- Recovery: `reset_work` on MHI_CB_EE_RDDM, the RDDM dump, the restart
  through the recovery ladder; suspend and resume (`ath11k_mhi_suspend`,
  `mhi_pm_resume_force`). The cold boot calibration
  (`ath11k_core_coldboot_cal_support`, `ath11k_qmi_process_coldboot_calibration`)
  is not needed: `coldboot_cal_mm` is false in the hw_params of every
  chip ported (QCA6390, WCN6855 2.0 and 2.1, QCA2066, QCA6698AQ,
  QCN9074), and `coldboot_cal_ftm` matters only in factory test mode.
- ath12k (WCN7850, QCN9274): its own MHI configuration, QMI messages
  (`make-qualcomm-qmi.py ath12k` is prepared for it) and everything
  above for its HAL.
