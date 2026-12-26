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
  parameters, current country; not called by the driver yet).
- Kernel: `Drivers.QualcommWireless` (PCI, MSI, DMA, firmware files, the
  thread).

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
   RXDMA per MAC). The driver says `wmi ready` with the MAC address and
   stops: the data path's interrupt servicing and the adapter are not
   written (below).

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
ath11k 03:00.0 17cb:1103: the data path (dp.c, dp_rx.c, dp_tx.c) and the adapter (mac.c, reg.c) are not written yet; no adapter
```

`could not load ath11k/.../amss.bin (make wifi-firmware, then make
system-disk)` when the firmware is missing; `no board data for` with the
name it looked for; `firmware crashed: MHI_CB_EE_RDDM` when the firmware
dies (no recovery yet). On the way after firmware ready a step that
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
  scan timeout compared.

QEMU has none of these chips; the driver itself is only built and
loaded by the module tests.

### What is left

In Linux's order after the unified ready event:

- The data path at run time: the ext IRQ groups of `pcic.c` on the one
  MSI serviced by the thread (`ath11k_dp_service_srng`: TX completions,
  `rx_err`, WBM release, REO destination processing into 802.11 frames
  with the native Wi-Fi decap, the monitor status reap, RXDMA errors,
  the refill), `dp_tx.c`'s TCL enqueue, HTT's other T2H messages (peer
  map and unmap, PPDU stats) and the PPDU stats request, the rest of
  `hal_rx.c` and `hal_tx.c`, the shadow pointer timers; the scatter
  WBM idle list (`ath11k_dp_scatter_idle_link_desc_setup`, only for
  idle lists of 2 MiB and more: none of the PCI chips).
- `mac.c` into `Wireless.Adapters`: the pdev parameters of
  `ath11k_mac_op_start` (with the builders of `QualcommWireless.WmiCommands`),
  `ath11k_reg_update_chan_list` into the scan channel list, vdev
  create, the scan with its WMI scan events and management RX events
  as BSS reports, the adapter registration with the capabilities of the
  pdev and the regulatory rules, a request queue from the wireless
  layer's thread to the driver's; connect (vdev start, peer create,
  management TX, peer assoc, vdev up) with WPA2 and WPA3-SAE keys, power
  save, rate reports.
- `reg.c`: `WMI_REG_CHAN_LIST_CC(_EXT)_EVENTID` (handed to the
  platform's event handler today) into the bands' channel flags, and
  the SMBIOS country (`Qmi.SmbiosAlpha2`, read but not yet applied;
  `Ath11kWmiSetCurrentCountry` is ready) on `current_cc_support` chips.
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
