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
  `BmiMessages` (every BMI message, the fast download's LZ stream),
  `CopyEngine` (rings, descriptors, `pci_target_ce_config_wlan` and the
  service map with the QCA6174/QCA9377 overrides), `FirmwareFile`
  (firmware-N.bin elements, board-2.bin, board names, the SMBIOS 0xF8
  variant), `RegulatoryTables` and `Regulatory` (`ath/regd.c`), `WmiConstants`,
  `WmiCommands`, `WmiPeerCommands`, `WmiEvents` (TLV layouts), `HttMessages`,
  `ReceiveDescriptors`, `Capabilities` (own HT/VHT, phy modes, WMM
  defaults), `Association` (peer assoc arguments as
  `ath10k_peer_assoc_prepare`), `ChannelRules` (channel power, HT40+
  flags, the access point's power level; `WirelessTest.AtherosRules.pas`)
  and `WmiManagement` (management frames over WMI). The byte layout of
  every WMI-TLV command the station sends, the event TLV checks
  (`wmi_tlv_policies`) and HTT's TX_FRM, MGMT_TX and set-up messages are
  checked field by field against Linux's structures in
  `WirelessTest.AtherosLayouts.pas`.
- Kernel: `Types` (the device record), `Device` (registers, wake, resets,
  interrupts), `Pipes`, `TargetAccess` (diagnostic window), `Bmi`, `Boot`
  (chip reset, power up, OTP, board and firmware download), `Htc`, `Wmi`,
  `HttReceiveRing` (the ring and its buffer pool), `HttReceive` (RX_IND,
  in-order, chained and offloaded MSDUs), `HttEvents`, `HttTransmit`, `Service` (interrupt and
  deferred routine, crash report), `FirmwareFetch`, `CoreStart`
  (`ath10k_core_start`, `ath10k_start`, the station vdev), `Channels`,
  `Commands` (WMI commands that wait), `Scan`, `Station`, `StationEvents`,
  `Transmit` (frames and keys), `Restart` (crash recovery, system
  sleep), `Worker`.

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
   version (unknown: "Unsupported hardware version"). The answer is
   `bmi_resp.get_target_info`: a length word (12), then the version and
   the type; shorter than 12 bytes is -EIO. (Reading the version from
   the first word gave "Unsupported hardware version: 0x0000000C" on an
   Acer Spin 1 with a QCA9377 hw1.1; `DecodeBmiTargetInformation` in
   `Registers`, host-tested.)
3. firmware-6.bin down to firmware-2.bin, the first that parses; it must
   be WMI TLV.
4. Board id from OTP (BMI_PARAM_GET_EEPROM_BOARD_ID, 0x10, as Linux
   passes with no pre-calibration), -EOPNOTSUPP ignored. The OTP image
   goes by `ath10k_bmi_fast_download` to 0x1234 (`patch_load_addr`):
   LZ_STREAM_START, LZ_DATA of 248 data bytes, the last 1 to 3 bytes in
   a zero-padded word, LZ_STREAM_START at 0. `BmiMessages` builds every
   BMI message (pure); the host test checks each command id against
   bmi.h and sends QCA9377's real 24193-byte OTP through the fast
   download: 101 messages carrying the image and 3 zero bytes. Then
   BMI_EXECUTE (address, parameter; a 4-byte answer within
   BMI_COMMUNICATION_TIMEOUT_HZ, 3 s, polled as `ath10k_pci_bmi_wait`).
   The command ids are named `BmiCommand*`: named like the `Bmi*`
   routines, each routine wrote its own result (0) as the id, and the
   board id OTP's execute timed out on the Acer Spin 1 (QCA9377 hw1.1)
   as "bmi command 0 timed out".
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

Linux starts the firmware twice (once in probe_fw, to learn the
capabilities before registering with mac80211, then again when the
interface comes up). The port starts it once and keeps it running: the
second start only repeats the reset and download, and nothing the first
run leaves behind changes it. The stop and start path itself exists now
(crash recovery, system sleep) and is the same code Linux's second
start runs.

### Connecting

Join is mac80211's channel context assignment (vdev start with the
channel's phy mode and 5 s setup wait, power save, CTS protection), the
transmit power (the channel's max_power, sent doubled for both bands),
beacon interval and
management rate, and the access point's peer (3 s for the peer map).
Associated applies the association's WMM parameters (or mac80211's
defaults), DTIM, ERP protection, slot and preamble when they change, then
`ath10k_bss_assoc`: peer assoc, SMPS, beamforming, vdev up, the power
save workaround poke. Keys go to the firmware (CCMP, TKIP; 3 s for the
HTT security indication); BIP is the 802.11 layer's in software; the
peer is authorized after every pairwise key. A rekey installs the new
key over the old one (mac80211 disables the old key of the same index
first; the firmware ends up the same). On leaving, only the pairwise key
is disabled (cipher NONE) before the peer goes, as mac80211's
`ieee80211_free_sta_keys` does; the group keys are removed after the
peer in Linux, when `ath10k_set_key` finds no peer and sends nothing. Protected management frames
get the CCMP header mac80211 builds for `GENERATE_IV_MGMT` and 8 bytes
of MIC room. Management frames go by HTT (TID 17) as Linux does for HTT
3.x, unless the firmware has HAS_WMI_MGMT_TX or the MGMT_TX_WMI service
(`ath10k_mac_tx_h_get_txpath`): then by WMI MGMT_TX_SEND (0x7008) by
reference from a transmit slot, completed by the 0x7006/0x7007 events;
without MGMT_TX_BY_REF TLV firmware has no command and the frame fails
("failed to transmit management frame via WMI: -95"), as in Linux. The
bundle event's statuses are read from its status array (Linux reads the
descriptor ids twice there); WMI holds at most 50 frames
(TARGET_TLV_MGMT_NUM_MSDU_DESC, -28 past it). Firmware with HTT before
3.0 gets management frames as HTT MGMT_TX (`ath10k_htt_mgmt_tx`: the
frame's address and first 32 bytes through HTC). Data goes in native
wifi mode with the QoS control removed. Every frame without the
protected bit goes with TX_FRM's NO_ENCRYPT flag
(`ath10k_tx_h_use_hwcrypto` false sets ATH10K_SKB_F_NO_HWCRYPT).

Transmit power: the channel list and vdev start carry the channel's
max_power doubled (`ChannelRules`: 20 dBm in 2.4 GHz and 30 dBm in 5 GHz
for the world domains, the country's rule EIRP for a country SKU). At
Join the limit is that power; after the association the access point's
level (`ieee80211_handle_pwr_constr`: the country element's triplet for
the channel less the power constraint element, with spectrum management
or radio measurement in the capability, or Cisco's DTPC element, the
smaller) cuts it, logged as `Limiting TX power to N dBm as advertised by
the access point`. mac80211 looks at every beacon; the port uses the
scan's elements once. HT40+ (`reg_process_ht_flags_channel`): the
channel 20 MHz up must exist and both rules allow 40 MHz.

WPA3 and PMF are offered on all firmware, as `ath10k_mac_register` sets
MFP_CAPABLE unconditionally: robust unicast frames are CCMP in hardware
with mac80211's header, BIP is in software, SAE is the supplicant's.
ATH10K_FW_FEATURE_MFP (QCA6174 hw3.0's firmware-6.bin has it, QCA9377
hw1.0's and QCA6174 hw2.1's do not) only adds WMI_PEER_PMF to the peer.

### Crash recovery and system sleep

`AtherosWireless.Restart`. A firmware crash (FW_INDICATOR event) or a
receive ring that lost its way (`rx ring became corrupted`, `failed to
pop paddr list`, `failed to extract amsdu`: Linux's
`ath10k_core_start_recovery`) goes to the worker: the dump (crash only),
every waiter released, the 802.11 layer told
(`WirelessFirmwareFailed`), then `ath10k_halt` (scan finished, peers
gone), `ath10k_core_stop` without the pdev suspend, `hif_stop` (servicing
stopped and synchronised, warm reset, transmit slots freed), and
`ath10k_start` again: power up, core start, pdev parameters, the station
vdev. Success logs `firmware restarted, restart N` and tells the layer
(`WirelessFirmwareRecovered`), which reconnects. A crash or failure while
restarting wedges the device (`device is wedged, will not restart`,
ATH10K_STATE_RESTARTED to WEDGED); Linux has no other limit.

System sleep (WoW off, a power handler at `PowerStageDevices`): as
mac80211 does, the connection lost, the station left, the vdev deleted,
then `ath10k_core_stop` with WMI_PDEV_SUSPEND_AND_DISABLE_INTR and 1 s for
HTC's SEND_SUSPEND_COMPLETE (`suspend timed out - target pause event
never came` otherwise). Resume: force wake, PCI config 0x40's
RETRY_TIMEOUT byte cleared (`ath10k_pci_resume`), then the worker starts
the firmware again (`started again after resume`).

Receive: one raw-decap MSDU chained over 1 + ring2_more_count buffers is
put back together (`ath10k_htt_rx_h_unchain`); other chains are dropped
as in Linux. Offloaded in-order frames (`htt_rx_offload_msdu` before a
native wifi frame) are delivered with the Protected bit cleared.

Decrypted frames, as `ath10k_htt_rx_h_mpdu` hands them on
(`ReceiveFlagsOf`): firmware with WMI_SERVICE_RX_FULL_REORDER (the
QCA6174 and QCA9377 firmware; the `up` line says `rx in order`) sends
every frame by the in-order indication, where `fill_crypt_header` is
false: the IV is stripped, the PN was checked by the firmware, and the
Protected bit is cleared (RX_FLAG_DECRYPTED, IV_STRIPPED,
MMIC_STRIPPED: the layer's ReceiveDecrypted and ReceiveReplayChecked).
RX_IND keeps the CCMP header and the Protected bit (MIC and ICV
stripped; ReceiveSecurityHeaderPresent, the layer checks the PN). A
frame of a cipher the hardware did not decrypt goes on as a decrypt
failure, as Linux passes it to mac80211 to drop.

The December 2026 Acer (QCA9377 hw1.1) bug: the WPA2 handshake
completed but no data came in afterwards (four DHCPDISCOVERs, no offer,
`rx 0 to stack` with every shown drop counter at 0). The in-order
frames arrived decrypted with the Protected bit cleared, as in Linux,
and the 802.11 layer's `DeliverData` dropped every one as unprotected
data with a key in place: it applied `ieee80211_drop_unencrypted`
without its first rule, that a frame the hardware decrypted
(RX_FLAG_DECRYPTED) passes. The layer's `UnprotectedDataRefused`
(Wireless.Frames) now has it. EAPOL passed before (the port lets it
through ahead of that check), which is why the handshake worked.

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

### WMI-TLV framing

Every WMI command and event is a run of `struct wmi_tlv`: a 16-bit
length, then a 16-bit tag, then the value (the firmware's header word
has the tag in its high half). The port had them the other way round,
in its writer, its readers and its own host tests, so the QCA9377's
service ready event failed the length checks (-22) on the Acer Spin 1;
the tests now build their headers as Linux does. The service ready
parse takes the first array of 32-bit words as the service bitmap and
the last array of structures as the memory requests
(`ath10k_wmi_tlv_svc_rdy_parse`). The service ready structure's policy
minimum is `sizeof(struct wmi_tlv_svc_rdy_ev)`, 104 bytes (21 words and
five 4-byte board infos); the port asked for 108, which would have
refused a firmware that sends exactly the structure even with the
header order right.

### HTC credits

WMI is the only endpoint with credit flow. READY gives the credit
count and size (`use_fw_tx_credits`), the WMI endpoint gets them all at
its connect, and each command takes `DIV_ROUND_UP(len, credit_size)`,
its 8-byte HTC header counted. The target gives them back in the
trailer of a received message (flag 0x02, `trailer_len` in the header's
fifth byte) on any endpoint, as records behind a 4-byte header (`struct
ath10k_ath10k_htc_record_hdr`: id, len, two pad bytes); a credit record
holds 4-byte reports (endpoint, credits, two pads). The port once read
2-byte record headers, so every report fell on the pad bytes: the
QCA9377 on the Acer gives two credits, the init command and vdev_create
took them, and vdev_delete (`ath10k_core_reset_rx_filter`) stopped the
boot with `wmi command 05002 timed out waiting for credits`. The parse
is `AtherosWireless.HtcFrames` now, and `make wireless-test` runs READY,
the commands, the trailer and the next command through it. Endpoint ids
go to 8 (`ATH10K_HTC_EP_COUNT` is 9) and SETUP_COMPLETE_EX is 12 bytes
with its id; the port had 8 endpoints and sent 14 bytes.

### Checked against Linux, field by field

`tools/WirelessTest/make-ath10k-layouts.py` compiles Linux 7.3.7's
ath10k headers (htc.h, hw.h, targaddrs.h, rx_desc.h, wmi.h, wmi-tlv.h,
htt.h, bmi.h, ce.h, pci.h, with stand-in kernel headers in
`tools/WirelessTest/ath10k-stubs/`) into a host C program and writes
what it prints to `WirelessTest.AtherosLinux.inc`: every enum and macro
(`AthValue_`), every structure's size and field offset (`AthSize_`,
`AthAt_`, nested fields too), hw.c's register tables (`AthReg_`), pci.c's
copy engine tables and core.c's `ath10k_hw_params_list`
(`AthTable_`), and the macros private to pci.c, wmi.c and wmi-tlv.c (the
WMI-TLV ABI words, the barrier echo id). Run it again with the path of
the ath10k sources after a Linux update: `python3 -I
tools/WirelessTest/make-ath10k-layouts.py <linux>/drivers/net/wireless/ath/ath10k`.
No expected value is written by hand.

`WirelessTest.AtherosAudit` (part of `make wireless-test`, about 1500
checks) holds the port to it: the QCA6174/QCA9377 registers and values,
the chip table against hw_params (QCA6164 2.1, QCA6174 2.1/3.0/3.2,
QCA9377 1.0/1.1), the copy engine attributes, target pipes and service
map, the HTC constants and message layouts, BMI, the firmware and board
file elements and feature bits, the HTT messages and receive descriptor,
every WMI-TLV command, event, tag, service bit and parameter id the port
uses, every command builder (each field at Linux's offset holding a
distinct value, the TLV tag and length, the command's total length:
init and its resource config with gen_init's values, start scan, the
channel list and `wmi_channel`, vdev start, peer assoc, install key,
the WMM, U-APSD and keep-alive commands, management transmit) and the
event parsers (service ready and available, ready, scan, management
receive, vdev start response, kickout, roam, echo, management transmit
completions).

`tools/WirelessTest/make-ath10k-join.py` compiles Linux's own functions
on the host over the same headers (stand-ins only for locks, DMA, the HIF
and the completion): mac.c's `ath10k_set_key` (with
`ath10k_install_key`, `ath10k_send_key`, `ath10k_set_key_h_def_keyidx`),
wmi-tlv.c's `ath10k_wmi_tlv_op_gen_vdev_install_key` with
`wmi_tlv_key_cipher_suites` and `wmi_tlv_peer_param_map`, mac.c's
`ath10k_mac_tx_h_fill_cb` and `ath10k_tx_h_nwifi`, htt_tx.c's
`ath10k_htt_tx_32`, and htt.c's prefetch length, and writes the bytes to
`WirelessTest.AtherosJoinLinux.inc` (`python3 -I
tools/WirelessTest/make-ath10k-join.py [linux [linux-7.3.7.tar.xz]]`;
mac80211.h and nl80211.h are read from the tarball). `WirelessTest.AtherosJoin`
(97 checks in `make wireless-test`) runs a WPA2 station's data path on
it: the CCMP pairwise key (the access point's address, then the peer's
authorize), group keys (the BSSID), a TKIP key and the pairwise
DISABLE_KEY byte for byte; a protected QoS frame, EAPOL before the key
(NO_ENCRYPT, TID 7) and a protected non-QoS frame through
`PrepareNativeWifiData` and `BuildTransmitBuffer` against the frame and
the 40-byte `ath10k_htt_txbuf_32` Linux sends; then CCMP unicast and
broadcast frames in, with the receive descriptor the firmware writes
for native wifi decap, on the in-order and RX_IND paths, through the
driver's undecap and flags and the layer's rules to the Ethernet frame
the stack gets (and a decrypt error and an unprotected frame dropped).
With the layer's old rule the in-order unicast and broadcast checks fail.

What the audit changed: the HTC record header (2 bytes, Linux's is 4:
the credit fix above), the endpoint count, SETUP_COMPLETE_EX's length,
and the receive descriptor's chained-buffer count, which read
`ring0_more_count` where `htt_rx.c` reads `ring2_more_count` (the
buffers after the first of an MSDU longer than one 2 KiB buffer
would have been read as descriptors of their own). Known
differences it leaves: `ath10k_wmi_put_wmi_channel`'s VHT160 and 80+80
centre frequencies (no QCA6174/QCA9377 does 160 MHz) and
`wmi_tlv_svc_map_ext`'s reading of the services mapped with `len` from
the extended bitmap (the port reads only the four mapped with
`WMI_TLV_MAX_SERVICE` there, which are the ones it uses).

### Log lines (tag `ath10k`)

- `failed to parse service ready (N, L bytes): ...` (Linux prints only
  the number): missing parts by name, the ABI words when they differ, or
  the TLV refused (tag, length, its byte, the bytes left and the
  policy's minimum; `memory requests at byte B` when it is inside them).
- `the ready event was refused (N, L bytes): tag T length L` when the
  unified ready wait times out because the ready event failed its parse.
- `requested memory chunks number exceeds the limit: N`, `failed to
  allocate the host memory chunks the firmware asked for: N`.

- `01:00.0 168c:0042: chip_id 0x... (revision N), BAR 0 N KiB`: the
  probe worked (the chip answered after the resets).
- `qca9377 hw1.0 target 0x05020000 chip_id ... sub xxxx:yyyy`, then
  `firmware ver WLAN.TF.2.1-00021-QCARMSWP-1 api 6 features 0x... board api 2, 8124 bytes`
  and `board data for bus=pci,...`: BMI works and the files were found.
- `up, address xx:..., N channels, htt 3.x, MSI`: the firmware runs and
  the radio is configured; the adapter is registered right after.
- `could not fetch firmware files ...`, `failed to fetch board-2.bin or board.bin ...`:
  the files are missing on the system disk.
- `bmi command N timed out: sent yes/no, answer yes/no/none wanted; ce0
  read R write W (host S/W), ce1 read R write W (host S/W, N bytes),
  firmware indicator 0x..., rtc state N` (ours; Linux only returns
  -110): the id that went out (4 EXECUTE, 13 and 14 the LZ stream),
  which half of the exchange did not finish, the BMI engines' indices
  as the hardware and the host have them, the length in the answer's
  descriptor, the firmware indicator (bit 0 a crash, bit 1 initialized,
  which the boot loader sets) and the wake state (3 awake). A crash
  flagged after an OTP run also prints the register dump.
- `firmware crashed!` and the register dump, then `firmware restarted,
  restart N` (or `device is wedged, will not restart`): send the log.
- `Limiting TX power to N dBm as advertised by the access point`.
- `up, ..., rx in order` (or `rx indications`): which receive path the
  firmware uses (WMI_SERVICE_RX_FULL_REORDER).
- `rx dropped: REASON 0x... (N dropped, M not decrypted, K handed on so
  far)`, at most one every 10 s: `no channel yet`, `invalid A-MSDU`,
  `undecap refused` (the decap format and encrypt type), `not decrypted
  (the layer drops it)` with the attention flags (0x20000000 the
  firmware's decrypt error: the key in the firmware is wrong or missing).
- `tx completion: status S (1 discarded, 2 not acknowledged, 3
  postponed) for N frames, F failed so far, A acknowledged`, at most one
  every 10 s: frames the firmware could not deliver (status 2 for EAPOL
  during a handshake: the access point did not hear us).
- The 802.11 layer's `wlan0: data frame dropped: unprotected with a key
  in place` / `protected and not decrypted` / `the hardware could not
  decrypt it (N so far)`, at most one every 10 s.
- The wireless service's statistics now carry the driver's part
  (`driver rx U unicast G group ... tx D data A acked F failed (last
  0x..)`): received unicast and group data, CRC and MIC drops, frames
  sent, acknowledged and failed.
- `started again after resume`, `suspend timed out - target pause event
  never came`.

### What the port leaves out (and why)

- Sleep between accesses (pci_ps): the chip is kept awake (woken again
  after the cold reset); costs power, not function.
- Driver unbind (StopDevice/RemoveDevice): the 802.11 layer has no
  adapter unregister yet, and no other wireless driver unbinds.
- pci_ps's per-access wake refcount and 60 ms sleep timer: the INTx
  handler reads registers at interrupt level, where the refcount's lock
  is not allowed; costs power, not function.
- Bluetooth coexistence: Linux configures it only with the BTCOEX_PARAM
  firmware feature, which none of these firmware files have; the
  Bluetooth half (USB, e.g. 04ca:3015) is its own device.
- Access point, P2P, mesh, IBSS, TDLS, monitor, WoW, spectral scan, DFS,
  packet log, survey, remain on channel, U-APSD (the layer never asks
  for it; only the disabled state is sent), beacon WMM tracking (the
  association's parameters only), 160 MHz, WEP, code swap, calibration
  files (OTP only), SAR tables, thermal throttling beyond quiet mode off.
- The 5 GHz channels outside the service ready's low/high channel range
  are not removed (`ath10k_mac_update_channel_list`, not ported yet).
- World regulatory domains are applied directly; country SKUs make the
  radar channels passive and hint the country to the 802.11 layer.
- Kickouts are counted; beacon loss starts the 3 s connection loss timer.
- The scan dwell from the 802.11 layer is ignored (firmware defaults).
- 256 transmit slots (msdu ids) instead of TARGET_TLV_NUM_MSDU_DESC
  (1056): each slot is a 4 KiB DMA buffer the frame is copied into; the
  firmware is still told 1056 (`num_msdu_desc`), as Linux tells it.
  Checksum offload (CKSUM_L3/L4) is not asked for: the network stack
  computes checksums, as for a frame Linux sends without
  CHECKSUM_PARTIAL.
