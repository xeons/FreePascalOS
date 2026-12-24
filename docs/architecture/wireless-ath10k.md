# Qualcomm Atheros Wi-Fi (ath10k)

<!-- summary: the ath10k port for QCA9377, QCA6174 and QCA6164: probe and bring-up order, firmware and board files, stages, log lines, what Linux does that the port leaves out -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md). The 802.11 layer the driver
plugs into is described in [wireless.md](wireless.md).

## Qualcomm Atheros Wi-Fi (ath10k: QCA9377, QCA6174, QCA6164)

`Drivers.AtherosWireless` and the units `AtherosWireless.*` in
`kernel/drivers/network/wireless` are a translation of Linux 7.3's
ath10k (`drivers/net/wireless/ath/ath10k`, ISC licence, quoted in each
unit) for the PCI chips whose firmware speaks WMI TLV:

| PCI id     | Chip    | Linux hw_params            | Firmware directory        |
|------------|---------|----------------------------|---------------------------|
| 168c:0042  | QCA9377 | qca9377 hw1.0, hw1.1       | `ath10k/QCA9377/hw1.0`    |
| 168c:003e  | QCA6174 | qca6174 hw2.1, hw3.0, hw3.2 | `ath10k/QCA6174/hw2.1`, `hw3.0` |
| 168c:0041  | QCA6164 | qca6164 hw2.1              | `ath10k/QCA6174/hw2.1`    |

Left out: QCA988x, QCA99x0, QCA9984, QCA9888 and QCA9887 (other WMI
dialects, 10.x firmware, a different copy engine map and no TLV), the
SDIO and USB variants, and WCN3990 (SNOC, QMI).

### Units

- Pure (host-tested by `make wireless-test`, `tools/WirelessTest/WirelessTest.Atheros.pas`):
  `Registers` (register map, host interest offsets, the hw_params table),
  `CopyEngine` (rings, descriptors, `pci_target_ce_config_wlan` and the
  service map with the QCA6174/QCA9377 overrides), `FirmwareFile`
  (firmware-N.bin elements, board-2.bin, board names, the SMBIOS 0xF8
  variant), `RegulatoryTables` and `Regulatory` (`ath/regd.c`), `WmiConstants`,
  `WmiCommands`, `WmiPeerCommands`, `WmiEvents` (TLV layouts), `HttMessages`,
  `ReceiveDescriptors`, `Capabilities` (own HT/VHT, phy modes, WMM
  defaults) and `Association` (peer assoc arguments as
  `ath10k_peer_assoc_prepare`).
- Kernel: `Types` (the device record), `Device` (registers, wake, resets,
  interrupts), `Pipes`, `TargetAccess` (diagnostic window), `Bmi`, `Boot`
  (chip reset, power up, OTP, board and firmware download), `Htc`, `Wmi`,
  `HttReceive`, `HttEvents`, `HttTransmit`, `Service` (interrupt and
  deferred routine, crash report), `FirmwareFetch`, `CoreStart`
  (`ath10k_core_start`, `ath10k_start`, the station vdev), `Channels`,
  `Commands` (WMI commands that wait), `Scan`, `Station`, `StationEvents`,
  `Transmit` (frames and keys), `Worker`.

### Probe and bring-up (Linux's order)

`ath10k_pci_probe`, done by `StartAdapter` at device start:

1. `ath10k_pci_setup_resource`: pipes allocated; CE 5 and the HTT
   downlink pipe overridden (`ath10k_pci_override_ce_config`).
2. `ath10k_pci_claim`: device enabled, BAR 0 mapped, DMA limited to 32
   bits, bus master.
3. `ath10k_pci_force_wake`, copy engine interrupts off, INTx disabled and
   cleared, firmware MSI masked.
4. `ath10k_pci_init_irq` and `ath10k_pci_request_irq`: MSI, else INTx
   (PCIE_INTR_ENABLE written first), else a 20 ms poll.
5. `ath10k_pci_qca6174_chip_reset`: cold reset, wait for target init,
   warm reset (si0, CPU, pipes, wait, LF timer, CE, CPU, pipes, wait).
6. SOC_CHIP_ID; 0xffffffff or a chip `ath10k_pci_supp_chips` lacks ends
   the probe.

`ath10k_core_probe_fw`, then `ath10k_start`, on the "ath10k" thread:

1. `ath10k_hif_power_up`: LNKCTL saved and ASPM cleared, chip reset,
   pipes, `ath10k_pci_init_config` (pipe configuration, service map,
   PCIe config flags, IRAM banks, early allocation, interconnect state),
   target CPU woken.
2. BMI get target info; `ath10k_init_hw_params` by PCI id and target
   version (unknown: "Unsupported hardware version").
3. firmware-6.bin down to firmware-2.bin, the first that parses; it must
   be WMI TLV.
4. Board id from OTP (BMI_PARAM_GET_EEPROM_BOARD_ID), -EOPNOTSUPP ignored.
5. SMBIOS type 0xF8 variant (`ath10k_core_check_smbios`).
6. board-2.bin: with variant, without; else board-pci-<bus id>.bin, then
   board.bin.
7. `ath10k_core_start`: BMI (PLL on hw3.2 and QCA9377 hw1.1), configure
   target, board data (8192 bytes), OTP run, firmware download
   (segmented by the diagnostic window where `fw_diag_ce_download`, else
   BMI fast download), serial off, HTC init, BMI done, WMI and HTT
   attach, HIF start (interrupts, receive buffers, ASPM restored), HTC
   wait target, HTT and WMI connect, HTC start, service ready, WMI init,
   unified ready, the receive filter reset (vdev 0 created and deleted),
   HTT ring refill and setup (version 3 s, ring config, aggregation).
8. Regulatory from the EEPROM domain (`ath_regd_init`; refused domains end
   the bring-up), channels.
9. `ath10k_start`'s pdev parameters: rfkill config when the firmware has
   the RFKILL capability (pin 16, level 1), PMF QoS, dynamic bandwidth,
   probe request OUI (spoofed MAC service), adaptive OCS, burst off,
   idle power save, chain masks, ARP AC override, ANI, peer stats period,
   the channel list and regulatory domain, quiet mode off when the
   firmware throttles.
10. `ath10k_add_interface` for the station: vdev create, keepalive off,
    native wifi encapsulation, NSS, station power save parameters, RTS
    threshold off, the four default WMM parameter sets.
11. The adapter is registered with the 802.11 layer; the thread then runs
    the work queue (scan timeout, next scan band, rfkill, crash report).

Linux starts the firmware twice (once in probe_fw, again when the
interface comes up); the port starts it once and keeps it running.

### Connecting

Join is mac80211's channel context assignment (vdev start with the
channel's phy mode and 5 s setup wait, power save, CTS protection), the
transmit power (20 dBm, sent doubled for both bands), beacon interval and
management rate, and the access point's peer (3 s for the peer map).
Associated applies the association's WMM parameters (or mac80211's
defaults), DTIM, ERP protection, slot and preamble when they change, then
`ath10k_bss_assoc`: peer assoc, SMPS, beamforming, vdev up, the power
save workaround poke. Keys go to the firmware (CCMP, TKIP; 3 s for the
HTT security indication); BIP is the 802.11 layer's in software; the
peer is authorized after the pairwise key. Protected management frames
get the CCMP header mac80211 builds for `GENERATE_IV_MGMT` and 8 bytes
of MIC room. Management frames go by HTT (TID 17) as Linux does for HTT
3.x without WMI management TX; data in native wifi mode with the QoS
control removed.

WPA3 (SAE) is offered only when the firmware has ATH10K_FW_FEATURE_MFP
(bit 12): QCA6174 hw3.0's firmware-6.bin has it, QCA9377 hw1.0's
firmware-6.bin and QCA6174 hw2.1's firmware-5.bin do not, so on those
WPA2 is the strongest.

### Firmware files

`scripts/wifi-firmware.list` names the three directories' `*.bin`
(licence `LICENSE.QualcommAtheros-ath10k`); `make wifi-firmware` fetches
them, `make system-disk` copies them to `/lib/firmware/ath10k/`.
No board-2.bin in linux-firmware has extended board (eboard) entries, so
the extended board id path stops at reading the id.

### Options

- `ath10k.disable`: the adapters are left alone.
- `ath10k.stage=N`: stop after stage N: 1 the probe, 2 the BMI download,
  3 the WMI service ready, 4 everything up but no adapter registered.

### Log lines (tag `ath10k`)

- `01:00.0 168c:0042: chip_id 0x... (revision N), BAR 0 N KiB`: the
  probe worked (the chip answered after the resets).
- `qca9377 hw1.0 target 0x05020000 chip_id ... sub xxxx:yyyy`, then
  `firmware ver WLAN.TF.2.1-00021-QCARMSWP-1 api 6 features 0x... board api 2, 8124 bytes`
  and `board data for bus=pci,...`: BMI works and the files were found.
- `up, address xx:..., N channels, htt 3.x, MSI`: the firmware runs and
  the radio is configured; the adapter is registered right after.
- `could not fetch firmware files ...`, `failed to fetch board-2.bin or board.bin ...`:
  the files are missing on the system disk.
- `firmware crashed!` and the register dump: send the log.

### What the port leaves out (and why)

- Sleep between accesses (pci_ps): the chip is kept awake (woken again
  after the cold reset); costs power, not function.
- Firmware restart after a crash: the crash is reported (register dump
  from hi_failure_state) and the adapter fails; the 802.11 layer is told.
- Bluetooth coexistence: Linux configures it only with the BTCOEX_PARAM
  firmware feature, which none of these firmware files have; the
  Bluetooth half (USB, e.g. 04ca:3015) is its own device.
- Access point, P2P, mesh, IBSS, TDLS, monitor, WoW, spectral scan, DFS,
  packet log, survey, remain on channel, U-APSD, beacon WMM tracking,
  160 MHz, WEP, code swap, calibration files (OTP only), SAR tables,
  thermal throttling beyond quiet mode off, suspend and resume.
- World regulatory domains are applied directly; country SKUs make the
  radar channels passive and hint the country to the 802.11 layer.
- Chained receive MSDUs and offloaded in-order frames are dropped.
- Kickouts are counted; beacon loss starts the 3 s connection loss timer.
- The scan dwell from the 802.11 layer is ignored (firmware defaults).
