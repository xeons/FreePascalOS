# Realtek Wi-Fi (rtw88)

<!-- summary: the rtw88 driver (RTL8821CE): units, Linux's probe and power-on order, stages, firmware, data path (scan, A-MPDU, TX reports, watchdog), LPS/IPS, recovery, regulatory, coexistence with BT info, what differs from Linux and why, the log on real hardware -->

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
with the hardware's CCMP, A-MPDU both ways, LPS and IPS). Untested on hardware.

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
| `.Coexistence`, `.CoexistenceHardware` | coex.c, rtw8821c.c | Wi-Fi/Bluetooth coexistence: the notices, `rtw_coex_run_coex`, the delayed works, the counters (see below) |
| `.CoexistenceActions`, `.CoexistenceProfiles`, `.CoexistenceTdma` | coex.c | the coex actions (idle, inquiry, HID games, 5 GHz, Wi-Fi only, not connected, link scan, freerun, HFP, HID, A2DP, A2DP sink, PAN, A2DP+HID), the TDMA and table setters |
| `.CoexistenceBluetooth`, `.BluetoothInfo` | coex.c, fw.c | the BT info and WL info C2H, the BT MP info request/response, the LNA constraint, ignore-WLAN-action; `.BluetoothInfo` is the pure decoder (`rtw_coex_bt_info_notify`, profiles, `rtw_coex_algorithm`) |
| `.C2hEvents` | fw.c `rtw_fw_c2h_cmd_rx_irqsafe`, `rtw_fw_c2h_cmd_handle` | C2H at the deferred level (BT MP info, WLAN RF on) or queued for the worker (CCX reports, BT/WL info, RA report) |
| `.PowerSave`, `.DeviceState` | ps.c, main.c | LPS (`rtw_enter_lps`/`rtw_leave_lps`, deep mode LCLK, RPWM/CPWM), IPS (`rtw_enter_ips`/`rtw_leave_ips` around `rtw_core_stop`/`rtw_core_start`), the state records |
| `.ReservedPages`, `.CommandLayouts` | fw.c | the station's reserved pages (dummy, PS-Poll, QoS null, null, LPS_PG_DPK, LPS_PG_INFO) and their H2C; the pure H2C encodings |
| `.TransmitReport` | tx.c | `rtw_tx_report_enable`/`_handle`/`_purge_timer` |
| `.BlockAckFrames`, `.Aggregation` | mac80211 agg-tx.c, agg-rx.c, rtw88 `ampdu_action` | TX and RX block-ack sessions, reordering (`MediatekWireless.Reorder`) |
| `.Flush` | pci.c, mac.c | `rtw_pci_flush_queues`, `rtw_mac_flush_queues` |
| `.Recovery` | main.c `rtw_fw_recovery_work` | the firmware's FW_TRIGGER, restart |
| `.RegulatoryMap` | regd.c | `rtw_reg_map` (`RegulatoryMap.inc`, generated) and its lookup |
| `.Link`, `.Worker`, `.ReceivePath` | main.c, rx.c | the worker's work bits, the 2 s watchdog, received frames (stats, beacon count, BA, reorder) |
| `.Channel` | main.c | `rtw_set_channel` (need_rfk, the band notice, TX power), `mgd_prepare_tx` |
| `.Scan` | main.c, mac80211 scan.c | the software scan |
| `.Station` | main.c, mac80211.c, sec.c | port, station, RA, WMM EDCA, CAM keys, RSSI |
| `.RateSelection` | main.c, mac80211 ht.c/vht.c | the peer's HT/VHT capabilities, `rtw_update_sta_info`, bit rates |
| `.Descriptors` | tx.c, rx.c, rtw8821c.c, phy.c | TX descriptor, RX descriptor and PHY status, RSSI |
| `.Transmit` | tx.c | management and data frames, the CCMP header |
| `.Capabilities` | main.c | bands, HT/VHT capabilities, ciphers |
| `.WlanAdapter` | mac80211.c | the adapter routines (`rtw_ops_*`: config/idle, scan, join, assoc, keys, power save) |

`tools/WirelessTest/make-rtw88-tables.py RTW88_DIRECTORY` regenerates
the generated include files from the Linux sources (the register values
and `rtw_reg_map` are Linux's own, never retyped). Two Linux names that
become the same Pascal name (`REG_RXPKT_NUM` 0x284, `REG_RXPKTNUM`
0x2B0) keep the first; the second is named in a comment and the
generator warns.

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
   when idle and associated; IPS when the interface is idle (see power
   saving below).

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
0x07): out of LPS, `rtw_core_scan_start`, every channel tuned with
`rtw_set_channel`, probe requests unless passive, 60 ms active / 111 ms
passive dwell, `rtw_core_scan_complete`, back to the operating channel
when associated. While associated it does what mac80211's offchannel
code does: a null frame with PM=1 and a flush before leaving, and
before each channel `ieee80211_scan_state_decision` (frames queued, or
the next channel would keep it away over 125 ms) → back home with PM=0
for 200 ms, then PM=1 and a flush again; PM=0 at the end.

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

TX A-MPDU: as mac80211 + `rtw_txq_check_agg`: a QoS data frame not on
VO and not EAPOL asks for a session on its TID; the worker sends the
ADDBA request (A-MSDU, immediate, 64, no timeout, SSN = the TID's next
sequence), 1 s for the response, at most 3 tries per 15 s and 15 in
all; `-EINVAL` (no HT, or MFP before the port is authorized) blocks the
TID as rtw88's BLOCK_BA. Operational sessions set AGG_EN,
MAX_AGG_NUM (`(BIT(2) << ampdu_factor) - 1`) and AMPDU_DEN. RX: ADDBA
requests are answered (TID ≥ 8 or no HT: 37; delayed policy or a window
over 64: 38; window 0 → 64; the same token again: success only with the
same timeout) and reordered with `MediatekWireless.Reorder`; a
block-ack request (BAR, `ieee80211_rx_h_ctrl`) releases the TID's held
frames up to its starting sequence number at once (before 2026-12-24
BARs were dropped with the other control frames, so every frame the AP
gave up on stalled the TID for the 100 ms timeout); a BAR, or QoS data
under the block-ack policy, for a TID without a session sends one DELBA
(recipient, `QSTA_REQUIRE_SETUP` 38) until a session starts
(`unexpected_agg`). The BAR parser and the `unexpected_agg` bits are
`MediatekWireless.BlockAckCommands`' (`ParseBlockAckRequest`,
`TUnexpectedBlockAck`), shared with the MT7921 driver. DELBA from the
peer ends either side. Under MFP the BA action frames go and
come protected (hardware CCMP). RTS: only over the RTS threshold
(mac80211's default, off).

TX reports: frames that want one (the scan's and power save's nulls)
carry SPE_RPT and the 6-bit sequence in SW_DEFINE; the C2H CCX report
(V0, or V1 through HALMAC) completes them; 500 ms without a report →
`failed to get tx report from firmware`.

The watchdog every 2 s (`rtw_watch_dog_work`): skip unless running;
busy traffic (> 100 frames each way), coex status change on a change;
`ps_active` traffic (> 50); the TP EWMA; then outside scans: leave LPS,
coex status check, the RSSI info H2C, false alarms and DIG, CCK PD
(2.4 GHz), the RA update every 8 s, the RRSR, power tracking; beacon
loss (fewer than half the beacons the interval promised); enter LPS when
power save is on, associated, not busy and no beacon loss.

The link report (ours, not rtw88's) follows each watchdog run while
associated: a line every 10 s when more than 50 frames per 2 s went
through on average, every 60 s otherwise:

```
[rtw88] 02:00.0 10ec:C821: link: TX 65.0 Mbit/s (rate 0x13), RX 72.2 Mbit/s, RSSI 62; 10 s: TX 5210 frames (0 ring full), RX 8120 (310 retransmitted), reorder: 2 lost by timeout, 5 by 4 BARs, 0 dropped; beacons 98 of 100; 9/1 Mbit/s RX/TX; LPS off; coex table 2 TDMA 0, Bluetooth off
```

TX is the firmware's RA report (`rate not reported yet` before the
first), RX the last data frame from the AP (mac80211's `last_rate`:
data-present frames only, since 2026-12-24 not beacons); RX
"retransmitted" counts unicast data with the retry bit (the AP's
retries as heard); "lost" are sequence numbers the reorder buffer gave
up on, by its timeout or by a BAR; "dropped" are old or duplicate
frames; the Mbit/s pair is the watchdog's throughput EWMA
(`RTW_TP_SHIFT`); the coexistence's table and TDMA cases are
`table_sant_8821c` / `tdma_sant_8821c` indexes. The firmware reports no
TX retries to rtw88, so the line has none.

Measuring: `wget -O /dev/null URL` (a large file on a fast server, or
one served from a machine on the LAN with `python3 -m http.server`)
prints the average speed when done (`(1.23MB/s) - '/dev/null' saved`)
and a running one meanwhile; /dev/null keeps the eMMC out of it. Read
the link report lines of the same minutes in the boot log
(`/var/log/boot-N.log`).

### rtw88 power saving

LPS (ps.c): `rtw_enter_lps` with the reserved pages downloaded at
association (dummy at page 0, PS-Poll 1, QoS null 2, null 3, LPS_PG_DPK
4-5, LPS_PG_INFO 6; RSVD_PAGE H2C probe 0, PS-Poll 1, null 3, QoS null
2): SET_PWR_MODE mode LPS, rlbm 1, smart_ps 2, awake 1, state RF_OFF,
then the deep mode (LCLK: RPWM 0x3D9 toggled, CPWM 0x3DA polled 100 us
steps, 15 ms). `rtw_leave_lps`: deep off, SET_PWR_MODE ALL_ON; the
firmware's WLAN_RFON C2H within 100 ms or TCR bit 0x80 polled 5 x 20 ms
(`firmware failed to leave lps state`). Deep mode is left before every
H2C and TX kick (no TX_WAKE feature). `rtw88.nolps=1` turns LPS off;
the wireless service's power-save option turns it off too.

IPS: when the adapter is idle (not scanning, not joined), `rtw_enter_ips`:
coex IPS enter, `rtw_core_stop` (C2H queue cleared, coex works
cancelled, interrupts off, coex power off setting, MAC power off). The
next scan or join runs `rtw_leave_ips`: `rtw_core_start` (host interface,
MAC power on, firmware download, `rtw_mac_init`, PHY, interrupts, the
info H2Cs, coex, security engine, deep mode, RCR), coex IPS leave, the
channel, the port configuration again. `rtw88.noips=1` keeps it on.
H2Cs are dropped while the MAC is off.

Firmware recovery: the C2HCMD interrupt with `REG_MCU_TST_CFG` =
`VAL_FW_TRIGGER` queues `rtw_fw_recovery_work`: MCU_TST_CFG cleared,
the connection ended in the 802.11 layer (keys, BA sessions, station,
LPS), IPS, `rtw_core_start`, then the layer is told it may connect
again (where mac80211 restarts the hardware with its saved state). More
than 3 restarts in 60 s leave the adapter off.

Regulatory (regd.c): the efuse's country code (0xCB/0xCC) looked up in
`rtw_reg_map` gives the TX power domain per band (`rtw_regd_get`) and a
hint to the 802.11 layer; a code not in the map is worldwide (both
`RTW_REGD_WW`).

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

The Bluetooth side's state comes from the firmware's BT info C2H
(`rtw_coex_bt_info_notify`, decoded by the pure `.BluetoothInfo`):
inquiry/page, ACL busy, A2DP (bitpool, sink), HID (slots, pairs), PAN,
HFP/SCO, BLE, multi-link, relink, re-enable, then
`rtw_coex_update_bt_link_info` and `rtw_coex_algorithm` pick the action:
HFP, HID, A2DP, A2DP sink, PAN, A2DP+HID, A2DP+PAN, PAN+HID,
A2DP+PAN+HID, freerun when the Wi-Fi RSSI is high, the game-HID and
inquiry actions. The BT MP info query (BT patch/version, scan type, LNA
constraint) waits 10 ms for its answer (`coex request time out`). The
counters are checked every watchdog (`bt_ctr_ok`), the BT on/off from
the score board, LPS/IPS notices go to coex. Bluetooth audio
(A2DP) on the Asus's IMC Networks module gets Linux's TDMA cases.

### rtw88 against Linux

After the port every function was compared with Linux 7.3's again
(addresses, values, order, timeouts). Fixed in the first pass:
`link_usage` starting at 1; VHT STBC/LDPC in the TX descriptor as
`le32_encode_bits` truncates them; the QoS TID read before an HT
control; power tracking, CCK PD and the RRSR update (missing) added; the
RA report C2H added; GENMASK enum values in the generator.

A second, separate comparison (function by function) found and fixed:
the RX/TX stats (`rtw_rx_stats`/`rtw_tx_stats` count unicast data bytes
and frames, RX before the CRC drop); the beacon count and beacon loss;
the reserved pages and RSVD_PAGE H2C at association;
`rtw_vif_port_config`'s default port leaving LPS first; leaving deep PS
at every mac80211 op; the watchdog's order (LPS leave and enter, IPS);
C2H handling split as Linux does it (BT MP info and RF on at the
interrupt's deferred level, the rest queued for the worker); FW_TRIGGER
→ recovery instead of a log line; null frames as management info
(VO, report); RX ADDBA requests were not answered; coex: `rtw_coex_set_tdma`
(the PS-TDMA type and the `tdma_adj` when the TDMA did not change),
the table toggle, the counters (`monitor_bt_ctr` skipped when the BT is
disabled), the whole `run_coex` tree (freeze check, under-IPS/LPS
cases, `bt_idle` case 114 with the slot extend), `rtw_coex_monitor_bt_enable`,
the RF parameter tables; regulatory (worldwide only) → efuse country;
the generator's REG_RXPKT_NUM/REG_RXPKTNUM collision (0x2B0 had
0x284's name).

Left out on purpose:

| Linux | Why |
|---|---|
| Beacon filter offload, hardware scan offload | the RTL8821C firmware has neither feature (0x07) |
| `rtw_fw_update_wl_phy_info`, CFO tracking, TX path diversity, DPK tracking, adaptivity | the PHY info H2C is informational; the 8821C has no CFO, path diversity or DPK ops in Linux; the firmware has no ADAPTIVITY feature (Linux uses it for debugfs only) |
| Management frame encryption in software (`SW_MGMT_TX`) | the layer has no software CCMP; the hardware encrypts robust unicast management frames (BA actions, SA query) instead: the same bytes on air |
| WoWLAN, SAR, beamformee sounding beyond init, SRRC CCK filter | not needed for a station on these machines |
| The TX descriptor checksum | USB/SDIO only |
| Holding frames while an ADDBA is out | mac80211 queues the TID's frames until the response; here they go out as single MPDUs meanwhile |
| The RX BA session's inactivity timeout | the AP's timeout is 0 in practice; a DELBA or a new join ends the session |
| Reorder release timeouts | `MediatekWireless.Reorder`'s (100 ms below TID 4, 40 ms from 4; A-MSDUs over 2400 bytes are not held) instead of mac80211's 100 ms |
| After a BAR | the in-order frames after its start go on at once (mt76's `mt76_rx_aggr_check_ctl`); mac80211 hands them on with the next frame or the reorder timer |
| A fragmented MPDU in a session | mac80211 ends the RX session; APs do not fragment inside A-MPDUs |
| BSS choice between bands | the layer's score (signal, +6 dB for 5 GHz above -70 dBm, +9 for 6 GHz) instead of wpa_supplicant's throughput estimate |
| `ieee80211_restart_hw` | recovery reconnects through the 802.11 layer instead of replaying mac80211's saved state |
| Data frames during a scan | mac80211 stops the queues off channel; here the layer's frames still go (counted, so the scan goes home sooner) |
| An unbind/stop (`rtw_pci_remove`) | the driver framework has no stop for this bus driver yet |

### rtw88 tests

`make wireless-test` checks the pure parts (52 checks in
`tools/WirelessTest/WirelessTest.RealtekAc.pas`, 86 in
`WirelessTest.RealtekAcLink.pas`): SET_PWR_MODE for LPS enter and leave,
RSVD_PAGE, QUERY_BT_MP_INFO and IGNORE_WLAN_ACTION byte for byte; the
reserved pages' layout (pages 0-6, offsets, size, over size); TX report
sequences and V0/V1 reports; BT info on canned C2H payloads (A2DP with
ACL busy and a re-enable, the same report skipped, a short one,
inquiry/page with a relink, a BT IQK failure) with the profiles and
`COEX_ALGO_A2DP`; AGG_EN/SPE_RPT/AMPDU_DEN/MAX_AGG_NUM and the RTS
fields; the ADDBA request's bytes, responses, the session start checks
and the frames that ask for one; the BAR's TID and start and the
reorder window it moves past a hole (the parser's own cases are in
`WirelessTest.MediatekBlockAck`); duplicate detection per TID and for
non-QoS frames, and the frames it leaves alone; regd's map (US, JP, GB, TV's split
domains, the last entry, an unprogrammed efuse). The first file: the efuse map's one-
and two-byte headers, the 8821C offsets and defaults, the firmware
file's header and sizes (when `make wifi-firmware` has fetched it), TX
descriptor words for a management frame and for every field, RX
descriptors and both PHY status pages (Linux's `db_invert_table`
included: -30 dBm reads as RSSI 60, as in Linux), the PHY table
branches, the RA mask and rate ID for HT and 11b peers, and bit rates.

### rtw88 throughput review (2026-12-24)

The Asus was "a little slow" on 2.4 GHz HT20 (-45 dBm, MCS 7 at
association; ~9 Mbit/s RX while browsing). Compared again with Linux
7.3.7, line by line:

- Beacon loss: counted as `rtw_rx_phy_stat` does (beacons of our BSSID
  with a PHY status, no CRC/ICV error, after the station is added) and
  checked as `rtw_sw_beacon_loss_check`; the 9 of 20 lines came from
  2 s windows spent in LPS (the firmware sleeps between beacons; with
  the Bluetooth side on, coex TDMA takes the shared antenna too), and
  Linux holds LPS off the same way. Not a counting artefact. The firmware
  has no BCN_FILTER feature, so no CQM offload; the 802.11 layer does
  the connection monitor.
- Rates: mask 0x000FF010 = OFDM 6M (`RA_MASK_OFDM_IN_HT_2G`) + MCS 0-7,
  CCK removed by `rtw_rate_mask_rssi` level 1; rate ID 3
  (`BGN_20M_1SS`); RA_INFO and RSSI_MONITOR bit for bit; data frames
  without USE_RATE (firmware RA), the data rate MCS 7, SGI from the
  peer's SGI_20, no LDPC/STBC (the 8821C has neither TX STBC nor RX
  LDPC); MAX_AGG_NUM and AMPDU_DEN as `get_tx_ampdu_factor/density`; the
  RA report C2H handled. All as Linux.
- LPS: entered only when ≤ 50 frames each way in 2 s and no beacon loss,
  left at every watchdog and before every TX kick (deep mode), rlbm 1,
  smart_ps 2, LCLK: as Linux.
- Data path: rings (BE 256, others 128, RX 512 × 11478), interrupt
  masks, the RX loop, the ring stop/wake thresholds (< 2, > 4) as
  `pci.c`; PCIe has no RX aggregation in rtw88 (`dynamic_rx_agg` NULL).
- Found and fixed: BARs were never acted on (above), the unexpected
  aggregation DELBA was missing, and the RX rate included beacons (and,
  until the after-pass below, group-addressed data).
- 5 GHz: the user's "Terminator" had one BSS heard (2.4 GHz); the layer
  would prefer a same-SSID 5 GHz BSS within 6 dB.

After-pass (2026-12-25, a second reviewer, Linux 7.3.7's mac80211
rx.c, agg-rx.c and ht.c): fixed the reorder buffer's sequence number
compare (`ieee80211_sn_less` is "more than 2048 behind"; it was "2048 or
more", so a BAR or frame exactly 2048 ahead counted as old), the
timeout taken strictly after (`time_after32`), the QoS TID mask (0x0f,
not 7: TID 8-15 frames went into TID 0-7's buffer, now they pass), the
RX rate from unicast data only (`ieee80211_rx_h_sta_process` skips a
multicast addr1), and added mac80211's duplicate detection
(`ieee80211_rx_h_check_dup`, which rtw88 relies on: a retry repeating
the AP's last sequence control of its TID, or of its non-QoS frames, is
dropped; `last_seq_ctrl` from USHRT_MAX at the station's add; control,
extension, null-function and group-addressed frames unchecked;
`IsDuplicateFrame`, since shared with mt7921 in
`MediatekWireless.BlockAckCommands`, host-tested).
Before, open networks handed retransmitted copies to IP. Matched: the
BAR parse and the release up to its start, the DELBA's bytes (recipient,
reason 38, protected under MFP), `unexpected_agg` once per TID and
cleared at a session start and with a new station, the reorder lock
against the worker's timeouts, no frame released twice. The link line
comes from the worker thread (never the receive deferred call), every
value read before the line opens, no wait or I/O inside it, at most
every 10 s (5 watchdog runs) with traffic and every 60 s (30) without.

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

   then `country domain XX is PGed on efuse (TX power regd a/b)` or
   `no country on efuse (0x.. 0x..): worldwide TX power limits`, `idle:
   powered off (IPS) until the next scan or connection`, scans in the
   wireless service and, after a join, `associated, AID n`, `entered LPS
   (rlbm 1, smart_ps 2, deep mode LCLK)` when the link is quiet, `TX
   block-ack session: TID n, window w` and `RX block-ack session: TID n,
   window w, starting at s` with traffic. Problems: `firmware failed to
   leave lps state` (boot with `rtw88.nolps=1`), `leave idle state
   failed` / `failed to leave ips state` (`rtw88.noips=1`), `beacon loss:
   r of e beacons in 2 s; LPS held off`, `firmware crash, start reset and
   recover` then `firmware restarted`, `unhandled firmware c2h
   interrupt`, `coex request time out`, `failed to get tx report from
   firmware`, `rsvd page over size`, `failed to download drv rsvd page`. Stage 1 is the first to check (the power sequences, the
   firmware download and the efuse all run there); `rtw88.stage=1`
   stops after it. Lines that mean a stop: `rfe isn't supported`,
   `failed to download firmware`, `firmware not ready`, `mac power on
   failed`, `power sequence: poll failed`, `the LLT did not initialize`,
   `H2C queue mismatch`, `no interrupt: the rings are polled`.
3. If the card hangs the link, boot with `rtw88.disableaspm=1`.
