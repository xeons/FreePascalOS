# Realtek Wi-Fi (rtw88)

<!-- summary: the rtw88 driver (RTL8821CE): units, Linux's probe and power-on order, stages, firmware, data path, coexistence, what differs from Linux and why, the log on real hardware -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md). The 802.11 layer it plugs
into is in [wireless.md](wireless.md); the rtw89 driver, whose shape
this one follows, is in [wireless-rtw89.md](wireless-rtw89.md).

## Realtek Wi-Fi (rtw88: RTL8821CE)

`Drivers.RealtekWirelessAc` and the `RealtekWirelessAc.*` units
translate Linux 7.3's rtw88 (`drivers/net/wireless/realtek/rtw88`, dual
GPL-2.0/BSD-3-Clause; translated under BSD-3-Clause with Realtek's notice
in each unit) for the one rtw88 chip on our machines: the RTL8821CE, an
802.11ac 1x1 card with Bluetooth on the same module (the Asus VivoBook
E210MA, subsystem 1a3b:3040). Bluetooth is a USB device of its own
(IMC Networks) and has its own driver; this one only shares the antenna
with it through the coexistence code. The adapter registers as a
station (scans, WPA2 and WPA3 joins through the wireless service, data
with the hardware's CCMP). Untested on hardware.

| PCI ID | Part | Firmware | Goes to |
|---|---|---|---|
| 10ec:c821 | RTL8821CE (802.11ac, 1x1, 2.4 + 5 GHz, 80 MHz) | `/lib/firmware/rtw88/rtw8821c_fw.bin` (v24.11, 139472 bytes) | stage 7 (wlan) |

`make wifi-firmware` fetches the file with linux-firmware's
`LICENCE.rtlwifi-firmware.txt`; `make system-disk` puts both under
`/lib/firmware`. Nothing of the firmware is in the repository.

### rtw88 units

| Unit | Linux | What |
|---|---|---|
| `Drivers.RealtekWirelessAc` | pci.c `rtw_pci_probe`, main.c `rtw_core_start` | match, options, firmware request, the bring-up thread and its stages |
| `.Device` | main.h, hci.h | the device record, register access, RF read/write, log helpers |
| `.Registers` | reg.h, rtw8821c.h, ... | `RegisterValues.inc` (generated) and the chip's few hand values |
| `.Pci` | pci.c | rings, buffer descriptors, TX write and kick, RX with the tag check, interrupt masks, the deferred service call, the 20 ms poll |
| `.PciLink` | pci.c | DBI and MDIO, `rtw_pci_phy_cfg`, `rtw_pci_link_ps` (ASPM L1 off around RX for `rx_no_aspm`), the Intel bridge check |
| `.Power` | mac.c, rtw8821c.c | `rtw_mac_power_on/off` with the card enable/disable sequences (`Sequences8821c.inc`) |
| `.FirmwareFile` | fw.h | the firmware header, section sizes |
| `.Firmware` | mac.c, efuse.c, main.c | `rtw_download_firmware` (DMEM/IMEM/EMEM over the reserved page, checksums, the MCU ready poll), the efuse dump, the hardware feature report, chip parameters, LTE coexistence indirect access |
| `.EfuseMap` | efuse.c, rtw8821c.c | the physical-to-logical map, `rtw8821c_read_efuse`, `rtw_chip_efuse_info_setup`'s defaults |
| `.MacInit` | mac.c, rtw8821c.c | `rtw_mac_init`: TX DMA mapping, page boundaries and LLT, the H2C queue, `rtw8821c_mac_init`, driver info, the security engine |
| `.Commands` | fw.c | H2C register commands and packets, reserved pages, every command the driver sends |
| `.PhyTables` | phy.c | `rtw_parse_tbl_phy_cond` (if/elif/else/endif) |
| `.Tables` | rtw8821c_table.c | `Tables8821c.inc` (generated) |
| `.Phy` | rtw8821c.c, phy.c | `rtw8821c_phy_set_param`, channels (BB, swing, MAC, RF, RX DFIR), IQK |
| `.InitialGain` | phy.c | false alarms and DIG |
| `.PowerTracking` | rtw8821c.c, phy.c | thermal power tracking, IQK on a thermal change |
| `.PowerLimits`, `.TransmitPower` | phy.c | by-rate and limit tables, `rtw_phy_get_tx_power_index`, the TX AGC writes |
| `.Coexistence`, `.CoexistenceHardware` | coex.c, rtw8821c.c | Wi-Fi/Bluetooth coexistence (see below) |
| `.Channel` | main.c | `rtw_set_channel` (need_rfk, the band notice, TX power), `mgd_prepare_tx` |
| `.Scan` | main.c, mac80211 scan.c | the software scan |
| `.Station` | main.c, mac80211.c, sec.c | port, station, RA, WMM EDCA, CAM keys, RSSI |
| `.RateSelection` | main.c, mac80211 ht.c/vht.c | the peer's HT/VHT capabilities, `rtw_update_sta_info`, bit rates |
| `.Descriptors` | tx.c, rx.c, rtw8821c.c, phy.c | TX descriptor, RX descriptor and PHY status, RSSI |
| `.Transmit` | tx.c | management and data frames, the CCMP header |
| `.Capabilities` | main.c | bands, HT/VHT capabilities, ciphers |
| `.WlanAdapter` | mac80211.c, main.c | the adapter routines, the worker (scan steps, 2 s watchdog), the RA report C2H |

`tools/WirelessTest/make-rtw88-tables.py RTW88_DIRECTORY` regenerates
the three generated include files from the Linux sources (the register
values are Linux's own, never retyped).

### Linux's probe and power-on order

What rtw88 does for an RTL8821CE, read from the source before the port
(and checked again after it, see the comparison below):

1. `rtw_pci_probe`: `link_usage` = 1; `rtw_core_init` (`hal.rcr` =
   APP_FCS | APP_MIC | APP_ICV | PKTCTL_DLEN | HTC_LOC_CTRL | APP_PHYSTS |
   AB | AM | APM, channel 1, 32 CAM entries); `rtw_pci_setup_resource`
   (`rtw_pci_init`: IMR0 = HIGHDOK | MGNTDOK | BKDOK | BEDOK | VIDOK |
   VODOK | ROK | BCNDMAINT_E | C2HCMD, IMR1 = TXFOVW, IMR3 = H2CDOK; the
   TX rings 128 entries (BE 256, beacon 1), RX 512 buffers of 11454 + 24
   bytes); NAPI.
2. `rtw_chip_info_setup`: `rtw_chip_parameter_setup` (SYS_CFG1: cut
   version, 1T1R/2T2R; RCR |= VHT_DACK); `rtw_chip_efuse_info_setup`
   (hci setup, MAC power on, firmware download, the hardware feature
   report via C2HEVT 0xFD, the physical map up to 512 - 96 bytes,
   `rtw_dump_logical_efuse_map`, `rtw8821c_read_efuse`, the defaults,
   the RFE check, then MAC power off); `rtw_chip_board_info_setup` (the
   PHY condition, the by-rate and limit tables).
3. `rx_no_aspm` when the upstream bridge is Intel's; `rtw_pci_phy_cfg`
   (gen1 MDIO 0x09 = 0x6380; `rtw_pci_link_cfg`: CLKREQ_SW_EN if the
   link has CLKREQ; DEVCTL2 completion timeout off). `rtw_disable_aspm`
   (our `rtw88.disableaspm=1`) stops every DBI ASPM/CLKREQ write.
4. `rtw_register_hw`, then the interrupt (MSI). There is no DMI quirk for
   the Asus.
5. mac80211's start, `rtw_core_start` → `rtw_power_on`: hci setup (the
   ring addresses, `rtw_pci_reset_buf_desc`), MAC power on (the
   carddis→cardemu→act sequences), firmware download, `rtw_mac_init`
   (txdma mapping HIGH/EXTRA/LOW/LOW/NORMAL/NORMAL, CR = 0 then MAC_TRX
   enable, the H2C queue, the priority queue pages 16/16/16/14 and the
   public queue, LLT auto-init, RXFF boundary, `init_h2c`,
   `rtw8821c_mac_init`, `drv_info_cfg`), `rtw8821c_phy_set_param` (BB and
   RF reset and enable, MAC/BB/AGC/RF tables, crystal cap, `rtw_phy_init`,
   CCK PD default, power tracking init, beamforming init),
   `rtw_mac_postinit` (nothing for PCIe), `rtw_hci_start` (interrupts on),
   the general and PHYDM info H2Cs, `rtw_coex_power_on_setting` and
   `rtw_coex_init_hw_config(!btcoex)`; then the security engine, RCR,
   the 2 s watchdog, RUNNING.
6. `add_interface` (port 0 address, net type no-link, BCN_CTRL), the
   first channel (`rtw_set_channel` → `rtw8821c_set_channel`, the coex
   band notice, TX power), configure_filter.
7. Calibration: 8821C has IQK only (`rtw8821c_do_iqk`, the firmware's
   IQK polled on RF 0x08 for 0xABCDE, 300 x 20 ms), run by
   `rtw_chip_prepare_tx` when a channel changed outside a scan, and by
   power tracking when the thermal average moved 8. No DPK, no LCK.
8. TX descriptor 48 bytes (no checksum on PCIe), RX descriptor 24 bytes +
   32 bytes of PHY status (pages 0 and 1). LPS/IPS: rtw88 enters LPS only
   when idle and associated; IPS when the interface is idle.

### rtw88 stages

`rtw88.stage=N` stops after stage N (the chip is powered off again);
the log says `stage N (name) done` after each:

| Stage | Name | Done when |
|---|---|---|
| 1 | power-on | rings allocated, efuse read (MAC on, firmware once, MAC off), TX power tables |
| 2 | PCIe | PCIe PHY, ASPM/CLKREQ, the interrupt connected |
| 3 | firmware | MAC on, firmware downloaded and running |
| 4 | MAC | `rtw_mac_init` done |
| 5 | PHY | PHY tables, host interface started, general/PHYDM info, coexistence, security engine, RCR, the station port, channel 1 |
| 6 | calibration | IQK on channel 1 |
| 7 | registered | the wlan adapter is wlanN |

`rtw88.poweron=0` only checks the firmware file. `rtw88.disable=1`
leaves the card alone.

### rtw88 data path

Scans are software scans as mac80211 runs them for rtw88 (the
RTL8821C's firmware has no SCAN_OFFLOAD, nor NOTIFY_SCAN: features
0x07): `rtw_core_scan_start`, every channel tuned with `rtw_set_channel`,
probe requests unless passive, 60 ms active / 111 ms passive dwell,
`rtw_core_scan_complete`, back to the operating channel when associated.

Joining: the operating channel and width, the BSSID, default EDCA,
`mgd_prepare_tx` (coex ASSOCIATE_START, IQK if needed). Associated: the
peer's HT/VHT capabilities intersected as mac80211 does, `sta_add`
(media status, RA info), coex connect finish, the default port H2C,
net type and AID, coex media status, the AP's WMM parameters.

Keys: CCMP pairwise and group keys go into the CAM (`rtw_sec_write_cam`,
pairwise from entry 4, group at its key index); the IGTK and BIGTK stay
with the 802.11 layer's software BIP, as rtw88 leaves them to mac80211.
Received frames keep their CCMP header and MIC (`RX_FLAG_DECRYPTED`
only). Transmitted data frames get the CCMP header built by the driver
(sec_type 3); the hardware adds the MIC.

TX descriptors are filled as `rtw_tx_pkt_info_update`: management at
1M (2.4 GHz) or 6M (5 GHz) or the lowest basic rate, `use_rate`,
no fallback, hardware sequence; data at the station's highest HT/VHT
rate (or 11M/54M), its rate ID, bandwidth, STBC, LDPC (as
`le32_encode_bits` keeps them: VHT's LDPC flag does not fit the bit),
TID as qsel, AC queue by TID.

The watchdog every 2 s: busy traffic (100 frames), coex status change and
check, then outside scans the RSSI info H2C, false alarms and DIG, CCK
PD (2.4 GHz), the RA update every 8 s, the RRSR, power tracking.

### rtw88 coexistence

The RTL8821CE's Bluetooth shares its antenna (efuse BT setting bit 0)
when `rf_board_option & 0xE0 == 0x20` says the module has Bluetooth.
Translated: `rtw_coex_power_on_setting`, `rtw_coex_init_hw_config`
(score board, antenna path, PTA tables, TDMA off, priorities, the
8821C's `coex_cfg_init`, RFE and `wlg_at_btg`), the scan, band switch,
connect and media status notices, the AFH channel info H2C, `run_coex`
with the 5 GHz, Wi-Fi only, not connected, link-scan and Bluetooth-idle
actions, the delayed works (connecting 2 s, defreeze 5 s, wl_remain
12 s), and the Bluetooth counters.

Not translated: the Bluetooth info C2H, so Bluetooth stays "not
connected, idle" for the actions: when Bluetooth is busy (A2DP, HID,
inquiry, SCO), the tables Linux would pick for it are not used and
Bluetooth gets the idle share of the air time.

### rtw88 against Linux

After the port every function was compared with Linux 7.3's again
(addresses, values, order, timeouts). Fixed in that pass: `link_usage`
starting at 1; VHT STBC/LDPC in the TX descriptor as `le32_encode_bits`
truncates them; the QoS TID read before an HT control; power tracking
(missing) added; CCK PD (`rtw_phy_cck_pd`, `rtw8821c_phy_cck_pd_set`,
missing) added; the RRSR update (`rtw_phy_rrsr_update`, missing) added;
the RA report C2H (missing) added, which also gives
power tracking its `tx_rate`; GENMASK enum values in the generator.

Left out on purpose:

| Linux | Why |
|---|---|
| LPS (`rtw_enter_lps`, the reserved pages for null/PS-poll/QoS null) and IPS | power saving only; the radio stays awake (more power, no lost frames). The reserved-page download is not needed without LPS. |
| Beacon filter offload, hardware scan offload | the RTL8821C firmware has neither feature (0x07) |
| `rtw_fw_recovery` | logged when the firmware asks |
| BT info C2H and the BT-busy coex actions | see coexistence; Bluetooth gets the idle share |
| `rtw_fw_update_wl_phy_info`, CFO tracking, TX path diversity, DPK tracking, adaptivity | the PHY info H2C is informational; the 8821C has no CFO, path diversity or DPK ops in Linux; the firmware has no ADAPTIVITY feature |
| TX A-MPDU (`ampdu_action`), RTS | the 802.11 layer does not start TX aggregation for this driver; the RTS threshold is off by default in mac80211 too |
| Management frame encryption in software (`SW_MGMT_TX`) | the layer has no software CCMP; the hardware encrypts robust unicast management frames instead (same result on air) |
| The null-function PS frames around an associated scan | mac80211's offchannel PS; frames from the AP during a scan may be lost |
| TX status reports, WoWLAN, SAR, beamformee sounding beyond init, country regulatory (WW only), SRRC CCK filter | not needed for a station on these machines |
| The TX descriptor checksum | USB/SDIO only |

### rtw88 tests

`make wireless-test` checks the pure parts (52 checks in
`tools/WirelessTest/WirelessTest.RealtekAc.pas`): the efuse map's one-
and two-byte headers, the 8821C offsets and defaults, the firmware
file's header and sizes (when `make wifi-firmware` has fetched it), TX
descriptor words for a management frame and for every field, RX
descriptors and both PHY status pages (Linux's `db_invert_table`
included: -30 dBm reads as RSSI 60, as in Linux), the PHY table
branches, the RA mask and rate ID for HT and 11b peers, and bit rates.

### rtw88 on real hardware

1. `make wifi-firmware` (the list has `rtw88/rtw8821c_fw.bin`), then the
   usual image; boot the Asus.
2. Expected lines (bus 02:00.0 on the E210MA):

   ```
   [rtw88] 02:00.0 10ec:c821: Realtek RTL8821CE 802.11ac, revision 0, subsystem 1a3b:3040
   [firmware] loaded /lib/firmware/rtw88/rtw8821c_fw.bin, 139472 bytes
   [rtw88] ... efuse: RFE n, package n, board option 0x.., BT setting 0x.., crystal 0x.., thermal 0x.., address xx:...
   [rtw88] ... hardware: 1 stream(s), bandwidths 0x., protocol n, cut n, firmware 24.11.0, features 0x07
   [rtw88] ... stage 1 (power-on) done
   [rtw88] ... stage 2 (PCIe) done
   [rtw88] ... stage 3 (firmware) done
   [rtw88] ... stage 4 (MAC) done
   [rtw88] ... tuned to channel 1 (RF 0x18 0x.....), Bluetooth coexistence on, shared antenna
   [rtw88] ... stage 5 (PHY) done
   [rtw88] ... IQK: n polls, fail mask 0x00; n interrupts, n C2H packets, n frames received so far
   [rtw88] ... stage 6 (calibration) done
   [rtw88] ... stage 7 (registered) done
   ```

   then scans in the wireless service and, after a join, `associated,
   AID n`. Stage 1 is the first to check (the power sequences, the
   firmware download and the efuse all run there); `rtw88.stage=1`
   stops after it. Lines that mean a stop: `rfe isn't supported`,
   `failed to download firmware`, `firmware not ready`, `mac power on
   failed`, `power sequence: poll failed`, `the LLT did not initialize`,
   `H2C queue mismatch`, `no interrupt: the rings are polled`.
3. If the card hangs the link, boot with `rtw88.disableaspm=1`.
