# Realtek Wi-Fi (rtw89)

<!-- summary: the rtw89 driver (RTL8852AE, RTL8852BE, RTL8852CE): units, stages, firmware, power tables, data path, what is left -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md). The 802.11 layer it plugs
into is in [wireless.md](wireless.md); the rtw88 driver (RTL8821CE) is in
[wireless-rtw88.md](wireless-rtw88.md).

## Realtek Wi-Fi (rtw89: RTL8852AE, RTL8852BE, RTL8852CE)

`Drivers.RealtekWireless` and the `RealtekWireless.*` units translate
Linux's rtw89 (dual GPL-2.0/BSD-3-Clause; translated under BSD-3-Clause
with Realtek's notice in each unit). **The RTL8852BE registers a wlan
adapter** (stage 8: scans by the firmware, joins WPA2/WPA3 networks
through the wireless service, passes data with the hardware's
CCMP/GCMP); the RTL8852AE goes to the PHY tables (stage 6: its channel
set-up is not translated). Untested on hardware.

| PCI ID (10ec:) | Part | Firmware (`/lib/firmware/rtw89/`) | Goes to |
|---|---|---|---|
| 8852, a85a | RTL8852AE (802.11ax, 2x2) | `rtw8852a_fw-1.bin`, `rtw8852a_fw.bin` | stage 6 (tables) |
| b852, b85b | RTL8852BE (802.11ax, 2x2) | `rtw8852b_fw-2.bin`, `-1`, `rtw8852b_fw.bin` | stage 8 (wlan) |
| c852 | RTL8852CE (802.11ax, 6 GHz, 160 MHz) | `rtw8852c_fw-2.bin`, `-1`, `rtw8852c_fw.bin` | file checked only |
| 8922, 892b | RTL8922AE (802.11be) | recognized only | - |

The bring-up runs in a thread (`rtw89`) once the firmware file is
read, in the stages rtw89's probe and `rtw89_core_start` go through;
each logs `stage N (...) done`, and `rtw89.stage=N` stops after stage N
and powers the chip off again (for bisecting on hardware):

1. **power-on** (`RealtekWireless.Power`): BAR 2, the chip version
   (R_AX_SYS_CFG1); the RTL8852B's `rtw8852b_pwr_on_func` (switching
   regulators, power state machine, the crystal's serial interface,
   isolation, DMAC/CMAC functions), the RTL8852A's power sequence table
   (`rtw8852a_pwron` run as `rtw89_mac_pwr_seq` runs it); a MAC left on
   is switched off first. The efuse is read once at probe
   (`rtw89_dump_physical_efuse_map_ddv`, the logical map's MAC address
   at 0x400 and RFE type at 0x2CA) and the secure-boot bytes at
   physical 0x5EC (`rtw89_efuse_read_fw_secure_ax`).
2. **DLE/HFC** (`RealtekWireless.Mac`, `RealtekWireless.Quotas`): the
   host interface and DMAC functions, the DLE's download layout and
   quotas (`rtw89_mac_dle_init` with rtw885x_dle_mem_pcie's DLFW mode),
   the H2C channel's flow control (`rtw89_mac_hfc_init` pre-init).
   `RealtekWireless.Quotas` holds the RTL8852A/B/C's layouts
   (rtw89_mac_size's wde/ple sizes and quotas) and HFC tables, and
   computes the register values; the host test checks that every layout
   fills its FIFO and the values.
3. **PCIe** (`RealtekWireless.Pci`): the rings - commands (channel 12,
   64 entries of 2176 bytes), best effort (ACH0) and management (B0MG),
   64 entries of 2560 bytes (a WD page and the frame in one buffer),
   small idle rings for the other channels; the RX queue (128 buffers of
   11.5 KB) and the release-report queue (64) - and
   `rtw89_pci_ops_mac_pre_init_ax` (the PHY's tunings over MDIO, the
   885xB's reference clock calibration bit, the DMA stopped and idle,
   indexes cleared, `rtw89_pci_mode_op`, the rings and BD RAM written as
   `rtw89_pci_reset_trx_rings` does, the BD RAM reset, only channel 12
   open). MSI or MSI-X: the handler masks the interrupts, a deferred
   call serves the release reports and the RX queue and unmasks them; a
   20 ms timer also polls. The RTL8852C's AXI DMA set-up is not
   translated (it stops here).
4. **firmware** (`RealtekWireless.FirmwareDownload`,
   `RealtekWireless.FirmwareFile`): the image (the RTL8852B prefers the
   "CE" normal image), the WLAN CPU stopped and started in download
   mode, the header (without its dynamic part, part size 2020) as an
   H2C once the H2C path is ready, the sections not ignored in pieces of
   2020 bytes once the download path is ready, the CPU's status polled
   until "ready" (checksum, security and CV failures named); five
   attempts; on failure the status registers and the CPU's program
   counter are logged. Secure-boot chips (MSS) are recognized but the
   key choice is not translated: their download may be refused.
5. **MAC** (`RealtekWireless.MacInit`, `RealtekWireless.MacRegisters`):
   `sys_init_ax`, the BB/RF enables (the 885xB's through the crystal
   interface), `trx_init_ax` (the running DLE layout, HFC on all
   channels, STA scheduler, MPDU processing with the FCS appended,
   security engine; CMAC 0: scheduler, address CAM, RX filters, CCA,
   NAV, spatial reuse, TMAC, TRX protocol, RMAC, protocol, CMAC DMA;
   release reports to the host), the PCIe post-initialisation (all
   channels open), interrupts on. The error interrupt masks
   (enable_imr_ax) are left out: there is no system error recovery.
6. **PHY** (`RealtekWireless.Phy`, `RealtekWireless.PhyTables`): BB
   registers at 0x10000, RF registers directly (address bit 16) or
   through the serial interface; the BB reset around the BB table, the
   RF tables per path with the list of registers told to the firmware
   (`rtw89_fw_h2c_rf_reg`, H2C category 2 classes 8/9), the NCTL block
   and its table. The tables come from the firmware file's elements
   (formats 1 and 2), walked for the chip's RFE type and CV. The BB
   gain table (element 3) is kept, not written: LNA/TIA gains and RPL
   offsets per gain band and path (`rtw89_phy_config_bb_gain_ax`,
   `RealtekWireless.EfuseData`). Then, the RTL8852B only, what
   `rtw89_core_start` does after the tables: Bluetooth coexistence
   (`RealtekWireless.Coexistence`: the arbiter in Realtek mode, the WLAN's
   responses and beacons at high priority, the TRX masks, the antenna's
   control path and the grant forced to the WLAN - there is no time
   sharing with Bluetooth), `bb_sethw` (the RPL bases), the PHY status
   IEs and both RX paths (`RealtekWireless.ReceivePaths`), the TX power
   unit and references, the power trim from phycap (thermal and PA
   bias), the first channel (2.4 GHz channel 1) and PPDU status reports
   to the host.
7. **calibration** (`RealtekWireless.Calibration*`, rtw8852b_rfk.c):
   DPK init, RCK, DACK and RX DCK once; RX DCK, IQK, TSSI and DPK on
   every channel the station joins, TSSI's scan mode while the firmware
   scans; DPK tracking with the temperature.
8. **registered** (`RealtekWireless.Station`, `RealtekWireless.Scan`,
   `RealtekWireless.WlanAdapter`): the station role created
   (`rtw89_mac_vif_init`), the adapter registered with the 802.11 layer.

**Channels** (`RealtekWireless.Channel`, `RealtekWireless.ChannelPlan`):
`rtw8852bx_set_channel_mac/bb` and `rtw8852b_set_channel_rf` between
`set_channel_help`'s enter and leave (the scheduler paused through the
firmware's register messages, H2CREG `SCH_TX_EN`; PPDU status off; the
BB held in reset): the MAC's RF mode and subcarrier, the BB's band, SCO
compensation, CCK thresholds and filter, the LNA/TIA gain errors of the
band, the efuse's RX gain offsets and the RPL compensation, the
bandwidth and primary channel, the 5 MHz masks, the channel index; the
synthesizer (RF 0x18 with the LCK check and its three recoveries) and
the RX baseband filter of both paths. `RealtekWireless.ChannelPlan`
(pure) describes the channel as `rtw89_chan_create` does (primary
index, subband) and computes `rtw89_phy_get_txsc`,
`rtw89_encode_chan_idx` and the SCO compensation.

**Transmit power** (`RealtekWireless.TransmitPower`,
`RealtekWireless.PowerTables`): the firmware file's TX power elements
(9 by rate, 10/11 limits, 13/14 RU limits, 16 transmit shapes) are
chosen as `rtw89_fw_recognize_txpwr_from_elm` chooses them (the RFE
type's, else the default) and looked up where rtw89 copies them into
tables (the last matching entry wins); the by-rate words, rate offsets,
limits and RU limits of the channel are written as
`rtw89_phy_set_txpwr_byrate/offset/limit/limit_ru_ax` write them, for
the regulatory domains the REGD element (20) gives the efuse's
country, else worldwide (no SAR, no antenna gain, no 6 GHz
constraint), with the CCK transmit shape and the BB's references.

**Receiving the signal** (`RealtekWireless.PhyStatus`, pure): the PPDU
status reports after each PPDU (MAC info, users, RX counters, PLCP, the
PHY status header and its IEs) give the RSSI - IE00/IE01's RPL as the
885xB converts it - and IE01 the channel a frame came on.

**The station** (`RealtekWireless.Station`,
`RealtekWireless.CommandLayouts`): port 0's registers by network type
(`rtw89_mac_port_update`: TSF reset, beacon timing, BSSID fit and TSF
sync once linked), the MAC ID's DMAC/CMAC tables, role maintain, join
information, the address and BSSID CAM entry (version 0: our address,
the BSSID, the AID, hashes, the security CAM slots), the default CMAC
table; the association sends the association CMAC table (lowest RTS
rate of the band, HE padding), join information and the CAM with the
AID, and rate adaptation (`RealtekWireless.RateSelection`, pure: modes
and rate mask from the access point's HT/VHT/HE capabilities and the
agreed legacy rates, as `rtw89_phy_ra_sta_update`).

**Scans** (`RealtekWireless.Scan`) are the firmware's
(`rtw89_hw_scan_*` for AX): a probe request per band and SSID given as
an offloaded packet, the channel list in batches of 69 (45 ms a
channel, 105 ms passive/DFS with a 20 ms dwell; the operating channel
visited every 100 ms while associated), `H2C_FUNC_SCANOFLD`; the RX
filter takes every beacon and probe response meanwhile. The scan
reports (C2H class 1 function 9) give the channel entered, which is
the frequency frames are reported at, and the end of a batch: a worker
thread sends the next or ends the scan, tuning the operating channel
again.

**Frames** (`RealtekWireless.WlanAdapter`): management frames go on
B0MG (qsel 0x12) at the band's lowest rate with the hardware's
sequence numbers; data on ACH0 (qsel 0) with the 802.11 layer's
sequence number, the retry floor at the lowest rate. With a pairwise
key the driver writes the CCMP/GCMP header (packet number, key ID, as
rtw89's `IEEE80211_KEY_FLAG_GENERATE_IV`: this chip has no hardware
security header) and the hardware encrypts with the security CAM entry
and appends the MIC. Keys: pairwise in the address CAM's slot 0, group
keys 1-3 in slots 2-4, each with its security CAM entry (two for
256-bit keys); the IGTK/BIGTK stay with the layer. Received WLAN frames
lose their FCS (APPEND_FCS); decrypted ones are flagged Decrypted,
SecurityHeaderPresent and MicPresent (8 or 16 bytes) - no replay or BIP
flags: the 802.11 layer checks packet numbers. Frames wait (up to four,
20 ms) for their PPDU's status report to carry its signal.

The command channel (`RealtekWireless.Commands`): H2C packets with the
sequence number and a receive acknowledgement every fourth (as rtw89 on
the AX chips), optionally waiting a second for the done
acknowledgement (its status checked); C2H packets from the RX queue
dispatched, the acknowledgements counted, others logged.

`RealtekWireless.Descriptors` (pure) builds and reads the TX WD body
and info (v0, and the RTL8852C's v1 layout), the TX/RX buffer
descriptors, WP and address info, H2C/C2H headers, the RX descriptor
(short and long) and the release reports; `make-rtw89-layouts.py`
reads rtw89's headers and writes `WirelessTest.RealtekLayouts.inc`
(structure sizes, and for sample values the words rtw89's masks make),
which the host test checks the encoders and parsers against (it found
the RX descriptor's security-type field at the wrong bits).
`RealtekWireless.Device` holds the adapter's state and the register
accessors and log lines.

Options: `rtw89.disable=1` (leave the chips alone), `rtw89.poweron=0`
(only the firmware file is checked), `rtw89.stage=N`.

**Not done yet**, in the order they are needed (rtw89's files named):

- dynamic mechanisms: DIG, CFO tracking, EDCCA; the TX power domain
  from the user's or the access point's country (the efuse's is used:
  the 802.11 layer does not tell drivers the country);
- protected management frames sent by the station (deauthentication,
  SA query, action frames under MFP): the RTL8852B cannot encrypt
  management frames (rtw89's `hw_mgmt_tx_encrypt = false`, mac80211
  does it in software); the 802.11 layer has no software CCMP, so they
  go out unprotected;
- TX aggregation (A-MPDU sessions, `rtw89_core_tx_update_ampdu_info`),
  the RX BA CAM (the hardware makes dynamic entries), beacon filter and
  beacon-loss C2Hs (the layer times beacons), the general packets
  (null data, PS-Poll templates);
- the RTL8852A's channel set-up, TX power and calibrations
  (rtw8852a.c, rtw8852a_rfk.c: its own registers), then it registers
  like the RTL8852B;
- power save (ps.c, LPS H2C); system error recovery; the secure-boot
  (MSS) key choice (`__get_mssc_key_idx`);
- the RTL8852C (its power-on functions, AXI DMA, v1 ring registers,
  `fill_txdesc_v1`), the RTL8922AE (BE generation, header v1 firmware),
  AP mode through `TWirelessDriverExtensions`.

The host test parses linux-firmware's rtw89 files (every format of the
RTL8852A/B/C), checks the image selection and section walk, walks the
register tables, decodes a sample efuse, checks the descriptors against
rtw89's layouts, the DLE/HFC values and the download pieces; and the
station's parts: the channel description and indexes, the efuse's RX
gain/TSSI/thermal values and phycap trims, BB gain pairs and the file's
gain table, the PPDU status parse, the TX power words of
rtw8852b_fw-2.bin for RFE types 1 and 11 on channels 6, 36/40, 44/80
and 149 (against `make-rtw89-power.py`, which computes them as rtw89
does: elements copied into arrays, then read), the H2C encoders (role,
join, address CAM, CMAC fields, scan channel and offload, rate
adaptation, BA CAM) against the words rtw89's masks make
(`make-rtw89-layouts.py`), the security CAM entry and the rate masks.
