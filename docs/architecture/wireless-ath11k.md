# Qualcomm Wi-Fi (ath11k)

<!-- summary: the ath11k port for QCA6390, WCN6855 (QCA2066, QCA6698AQ) and QCN9074: the MHI host, the IPC router and QMI, the firmware conversation to firmware ready, the generated tables and their host tests, what is left before an adapter -->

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
- Pure, host-tested: `QualcommWireless.Hardware` (the device table, the
  revision read, the MSI users of `pcic.c`, the windowed register
  access, `ath11k_pci_sw_reset`, the MHI configurations),
  `QualcommWireless.Qmi` (`qmi.c`'s events, `core.c`'s board names and
  board-2.bin search, `fw.c`'s firmware-2.bin).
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
5. The driver says `firmware ready` with the chip and board ids and
   stops: the rest is not written (below).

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
ath11k 03:00.0 17cb:1103: the WLAN start (copy engines, HAL, HTC, WMI, data path) is not written yet; no adapter
```

`could not load ath11k/.../amss.bin (make wifi-firmware, then make
system-disk)` when the firmware is missing; `no board data for` with the
name it looked for; `firmware crashed: MHI_CB_EE_RDDM` when the firmware
dies (no recovery yet).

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
  and the whole QMI exchange with a modelled WCN6855 firmware.

QEMU has none of these chips; the driver itself is only built and
loaded by the module tests.

### What is left

In Linux's order after firmware ready (`ath11k_core_qmi_firmware_ready`):

- `ath11k_qmi_firmware_start`: WLAN configuration (the target copy
  engine and service tables of `hw.c`, the shadow registers v2 from the
  HAL), WLAN mode; `ath11k_qmi_wlanfw_wlan_ini_send` where used.
- HAL (`hal.c`, the SRNG table and ring setup, `hal_rx.c`, `hal_tx.c`,
  descriptor layouts to generate from `hal_desc.h`, `rx_desc.h`),
  copy engines (`ce.c`), the CE and DP MSI assignment (`pcic.c`'s CE
  and ext IRQ groups; one MSI shared, or multiple vectors).
- HTC (`htc.c`), HTT (`dp.c`, `dp_rx.c`, `dp_tx.c`), WMI (`wmi.c` with
  its TLV policy table, service ready, ready, regulatory events), the
  MAC operations into `Wireless.Adapters` (scan, connect with WPA2 and
  WPA3-SAE, keys, power save, rate reports), `reg.c`.
- Recovery: `reset_work` on MHI_CB_EE_RDDM, the RDDM dump, the restart
  through the recovery ladder; suspend and resume (`ath11k_mhi_suspend`,
  `mhi_pm_resume_force`).
- The SMBIOS board variant (`ath11k_core_check_smbios`, type 0xF8), the
  calibration file name `cal-pci-<address>.bin` (QCN9074 looks for
  caldata.bin only), the QRTR HELLO retry when the channel is full.
- ath12k (WCN7850, QCN9274): its own MHI configuration, QMI messages
  (`make-qualcomm-qmi.py ath12k` is prepared for it) and everything
  above for its HAL.
