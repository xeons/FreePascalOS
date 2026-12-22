# Intel Wi-Fi data path audit

<!-- summary: the Intel driver's data path and the 802.11 layer's receive checks compared line by line with Linux 7.3's iwlwifi and mac80211, with what was fixed and what is left -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md). The driver is described in
[wireless.md](wireless.md), "Intel Wi-Fi (AX210, AX211)"; its commands
are checked in [intel-wireless-commands.md](intel-wireless-commands.md).

## Scope and method

The audit covers what a frame goes through on the AX210 (8086:2725,
firmware 89) as a WPA2 or WPA3 station with HT, VHT and HE: the PCIe
transport's receive and transmit rings, the mvm op mode's receive
checks, reorder buffer, transmit parameters, transmit status and block
ack, the keys, and the parts of mac80211 that a frame meets after the
driver (duplicates, decryption checks, replay counters,
defragmentation, port control). Each row compares one Linux function
or one branch of it with our code. The Linux source is Linux 7.3.7,
read from the tree (`drivers/net/wireless/intel/iwlwifi`, dual
GPL-2.0/BSD, translated where it is the same; `net/mac80211`,
GPL-2.0, read for behaviour only, our code is our own).

The AX210 runs the mvm op mode with these traits, which decide which
branches apply: the new transmit API (gen2), rate scaling in the
firmware (`HAS_RATE_CONTROL`, TLC offload), aggregation set up by the
firmware (`TX_AMPDU_SETUP_IN_HW`), the MLD API (`mld-key.c`,
`mld-sta.c`), 4 KiB receive buffers, the driver's reorder buffer, one
receive queue (no RSS), and a family before Bz (the host picks the
rate of management frames, `iwl_mvm_use_host_rate`).

Paths: Linux paths are under `drivers/net/wireless/intel/iwlwifi/`
unless they start with `mac80211/` (`net/mac80211/`). Ours: a bare
`Name.pas` is `kernel/drivers/network/wireless/IntelWireless.Name.pas`;
`Wireless.*` is under `kernel/wireless/`.

Status: **same** (does what Linux does for this device and mode),
**fixed** (was different or missing; fixed in this audit, test named),
**different** (left different on purpose; why), **missing** (not done;
why and what it costs), **N/A** (the branch is for another device,
mode or feature; why).

## Transport: receive (pcie/gen1_2/rx.c)

| Linux | What it does | Ours | Status | Consequence / reason |
|---|---|---|---|---|
| rx.c:998 iwl_pcie_rx_handle | walks the used ring from the read pointer to the hardware's closed index | Transport.pas:739 ServiceReceive | same | |
| rx.c:1448 iwl_pcie_get_rxb (1470) | AX210: the buffer id comes from the completion descriptor (`iwl_rx_completion_desc`, rbid at 4, flags at 6, 32 bytes) | RingIndices.pas:143 TakeCompletedBuffer | same | layout checked against `internal.h:96` by the host test |
| rx.c:1553 next_rb_is_fragment | a packet spread over several buffers (`IWL_RX_CD_FLAGS_FRAGMENTED`, internal.h:87): the buffers are passed over up to the last one | RingIndices.pas:143, Transport.pas:739 | **fixed** | before, the later buffers were parsed as packets; counted in `FragmentedBuffers`. Test: TestReceiveBuffers |
| rx.c:1299 iwl_pcie_rx_handle_rb (1330) | a length word of `FH_RSCSR_FRAME_INVALID` (0x55550000) ends the buffer | RingIndices.pas:124 ReceiveBufferPacket | same | |
| rx.c:1352-1358 | the length (`FH_RSCSR_FRAME_SIZE_MSK` 0x3FFF) plus the 8-byte header, rounded to `FH_RSCSR_FRAME_ALIGN` | RingIndices.pas:124 | same | |
| rx.c:1413 | AX210 family: one packet per buffer, then break | Transport.pas:727 HandleBuffer | **fixed** | we walked on through the 4 KiB buffer and could read bytes left from an earlier, longer packet as further notifications (phantom TX responses, BA notifications). Test: TestReceiveBuffers |
| rx.c:1267 iwl_pcie_rx_reuse_rbd, 245 iwl_pcie_rxmq_restock, 167 iwl_pcie_rxq_inc_wr_ptr | the buffer goes back to the free ring; the write pointer is written in multiples of 8 | Transport.pas:780 RestockReceive | same | our buffers are fixed (never freed to an allocator) |
| rx.c:514 iwl_pcie_rx_allocator | allocates new pages in a work item when the free list runs low | Transport.pas:579 AllocateTransport | different | each buffer is reused in place; nothing to allocate, nothing runs out |
| rx.c `iwl_pcie_irq_rx_msix_handler` | one MSI-X vector per queue | Transport.pas:792 HandleInterrupt | different | one vector (MSI or MSI-X 0) for all causes; one queue, so nothing is lost |

## Transport: transmit (pcie/gen1_2/tx-gen2.c, tx.c)

| Linux | What it does | Ours | Status | Consequence / reason |
|---|---|---|---|---|
| tx-gen2.c:717 iwl_txq_gen2_tx | builds the TFD, writes the byte count table, moves the write pointer | Transport.pas:1252 TransmitFrame | same | |
| tx-gen2.c:527 iwl_txq_space | room is `n_window` (when below the queue size) less the used entries; a frame needs 3 free (`IWL_TX_QUEUE_...` low mark) | RingIndices.pas:181 QueueSpace, Transport.pas:1132 QueueHasRoom | **fixed** | before, the whole ring counted and one entry was enough: the write pointer could catch up with the read pointer. Test: TestReclaim |
| tx-gen2.c:480 iwl_txq_gen2_build_tfd, 601 set_tb | first buffer: the TX command plus the 802.11 header; then the payload | Transport.pas:1252 | same | |
| tx-gen2.c:559 iwl_pcie_gen2_update_byte_tbl | byte count in 64-byte units for the AX210 family | Transport.pas:1252 | same | |
| tx-gen2.c:157 iwl_txq_gen2_build_amsdu, tx.c:895 iwl_mvm_tx_tso | A-MSDU and TSO from the stack | missing | N/A | the stack hands over one Ethernet frame at a time; no TSO/GSO |
| tx-gen2.c:1199 iwl_pcie_gen2_enqueue_hcmd (1319) | a command's sequence is `QUEUE_TO_SEQ(qid) \| INDEX_TO_SEQ(write_ptr)` (cmdhdr.h:18-22) | Transport.pas:1137 SendCommand | **fixed** | the index is the write pointer itself, and the error log's "sent there" lookup (Transport.pas:1299 CommandOfSequence) masks with the ring size |
| tx.c:2343 iwl_pcie_reclaim | the firmware's SSN is taken modulo `n_window`; nothing is freed if the entry before it is not in use (`iwl_txq_used`, tx.c:1060) | RingIndices.pas:166 ReclaimCount, Transport.pas:1305 ReclaimQueue | **fixed** | before, an SSN of a 4096-modulo counter was compared with the ring index as is, and an out-of-range SSN freed entries the firmware still had. Counted in `ReclaimOutOfRange`. Test: TestReclaim |
| tx.c:1079 iwl_pcie_cmdq_reclaim, 1628 iwl_pcie_hcmd_complete | frees the command entry and wakes the waiter with the response | Transport.pas:671 DispatchPacket | different | the response is matched to the waiter (WaitArmed) but not passed to a per-command handler; our commands read their answers through the wait |
| tx-gen2.c:1021 iwl_txq_dyn_alloc, sta.c:845 iwl_mvm_tvqm_enable_txq | queue made by SCD_QUEUE_CONFIG (the firmware names the queue) | Operation.pas:1185 AddQueue | same | |
| tx-gen2.c:818 iwl_txq_gen2_unmap | frees every frame on a queue being removed | Operation.pas:1241 RemoveQueue | same | |

## Receive: one MPDU (mvm/rxmq.c iwl_mvm_rx_mpdu_mq, 2095)

`IntelWireless.MpduChecks.CheckReceivedMpdu` (MpduChecks.pas:117) is
these checks as one pure function; `Receive.pas:140 ReceiveMpdu` counts
its verdicts and hands the frame on. The host test replays captures
through it (see wireless.md, "Capturing the data path").

| Linux | What it does | Ours | Status | Consequence / reason |
|---|---|---|---|---|
| rxmq.c:2111 | drops frames during a firmware restart | Receive.pas:140 (Running check) | same | |
| rxmq.c:2119, 2158 | descriptor and length checks against the packet length | MpduChecks.pas:134, 141 | same | `MpduMalformed` |
| rxmq.c:2177 | `IWL_RX_MPDU_MFLG2_PAD`: 2 bytes of padding after the IV are removed in create_skb | ReceiveChecks.pas:264 StripReceivedFrame | same | the December 2026 padding bug was here (fixed earlier) |
| rxmq.c:2193 | drops a frame without CRC_OK or OVERRUN_OK | MpduChecks.pas:138 | same | `MpduBadCrc`. Replay test sample record 4 |
| rxmq.c:2201-2230 | preamble, TSF, band, A-MPDU toggle into rx_status | Receive.pas:140 (signal, rate) | different | only what the layer uses (signal, band, rate); radiotap N/A |
| rxmq.c:2252 | the station from `IWL_RX_MPDU_STATUS_SRC_STA_FOUND`/STA_ID | MpduChecks.pas:117 (StationAdded) | same | one station (the AP) |
| rxmq.c:414 iwl_mvm_rx_crypto (431) | drops SEC_UNKNOWN inside an A-MPDU | ReceiveChecks.pas:223 ReceiveSecurityOf | same | `MpduUnknownSecurity` |
| rxmq.c:438 → 322 iwl_mvm_rx_mgmt_prot | unprotected management frames: beacon protection (BIGTK) checks | missing | N/A | no beacon protection: we install no BIGTK, so the firmware reports SEC_NONE and Linux returns 0 too |
| rxmq.c:446-466 | CCM/GCM: MIC_OK or drop; decrypted, MIC stripped, 8-byte header kept | ReceiveChecks.pas:223 | same | `MpduBadMic`. Replay test record 5 |
| rxmq.c:467-495 | TKIP and WEP: ICV, decrypt flags | ReceiveChecks.pas:223 | different | reported as unsupported and dropped by the layer: we never join TKIP or WEP networks |
| rxmq.c:496 SEC_EXT_ENC, CMAC_GMAC | management frame protection status | ReceiveChecks.pas:223 | same | protected management frames are checked by the layer (Wireless.ManagementProtection) |
| rxmq.c:514 iwl_mvm_rx_csum (2340) | checksum offload result into the skb | missing | N/A | checksum offload is not enabled in the TX command or the MAC config, so the firmware reports nothing to use |
| rxmq.c:550 iwl_mvm_is_dup (2343) | per-TID and non-QoS sequence/subframe check of retried frames from the station; management frames too | ReceiveChecks.pas:300 IsDuplicateMpdu, MpduChecks.pas:157 | **fixed** | before, only data frames were checked; a retried management frame (an action frame) was handed on twice. Test: TestManagementDuplicates; replay record 3 |
| rxmq.c:590-600 | `ALLOW_SAME_PN` for later subframes of one A-MSDU | ReceiveChecks.pas:300 | same | passed to the layer's replay check |
| rxmq.c:2356 | clears the A-MSDU-present bit in the copied QoS header | ReceiveChecks.pas:340 ClearAmsduPresent | same | |
| rxmq.c:2370 → 932 iwl_mvm_agg_rx_received | refreshes the BA session's last-received time for its idle timer | missing | missing | the BA session's inactivity timeout (sta.c:253 iwl_mvm_rx_agg_session_expired) never fires; a session the AP drops without DELBA stays open. APs normally send DELBA; the reorder buffer still releases by firmware notifications |
| rxmq.c:2378-2389 | beacon/probe response timestamps for mac80211 | Receive.pas:140 | N/A | the layer reads the TSF from the frame |
| rxmq.c:91 iwl_mvm_create_skb | header, IV kept, padding removed, MIC/CRC trimmed by `mac_flags1` length | ReceiveChecks.pas:264 | same | replay test checks the frame byte by byte |
| rxmq.c:236 iwl_mvm_pass_packet_to_mac80211 | hands on with rx_status | Receive.pas:140 → WirelessFrameReceived (Wireless.Devices.pas:1074) | same | |
| rxmq.c:14 iwl_mvm_check_pn | PN check in the driver for RSS queues other than 0 | missing | N/A | one queue: mac80211 (here the layer, Wireless.Devices.pas:687) checks the PN |
| rxmq.c:2409 iwl_mvm_rx_monitor_no_data | RX_NO_DATA in monitor mode | missing | N/A | no monitor mode |

## Reorder buffer and block ack (rxmq.c, sta.c)

| Linux | What it does | Ours | Status | Consequence / reason |
|---|---|---|---|---|
| rxmq.c:779 iwl_mvm_reorder: no BAID, not QoS data to us, no data | not reordered | BlockAck.pas:196 ReorderReceivedMpdu | same | |
| rxmq.c:836 | the BAID's TID and station must match the frame's | BlockAck.pas:196 | same | |
| rxmq.c:855-862 | the first frame with OLD_SN only marks the buffer invalid | Reorder.pas:257 ReorderFrame | same | |
| rxmq.c:865-870 | drops STATUS_DUPLICATE and OLD_SN | Reorder.pas:257 | same | counted `reorder dropped` |
| rxmq.c:873-893 | released at once with nothing stored and SN below NSSN or equal to the head | Reorder.pas:257 | same | |
| rxmq.c:896-920 | stored; A-MSDU subframes but the last do not release; the first stored one takes the head from NSSN | Reorder.pas:257 | same | |
| rxmq.c:610 iwl_mvm_release_frames | releases up to NSSN and moves the head to it | Reorder.pas:205 ReleaseReorderFrames | same | |
| rxmq.c:646 iwl_mvm_del_ba | flushes and frees the buffer | Reorder.pas:224 FlushReorderSession, BlockAck.pas:334 EndSession | same | |
| rxmq.c:683 iwl_mvm_release_frames_from_notif, 2535 iwl_mvm_rx_frame_release | FRAME_RELEASE: release by BAID up to NSSN | BlockAck.pas:239, 253 | same | |
| rxmq.c:2549 iwl_mvm_rx_bar_frame_release | BAR_FRAME_RELEASE: the BAID must belong to the named station and TID | BlockAck.pas:262 HandleBarFrameRelease | **fixed** | before, the BAID alone chose the session; a release naming another TID released this one. Test: TestReclaim/BlockAck tests |
| rxmq.c:728 iwl_mvm_rx_queue_notif | RSS queue sync | missing | N/A | one queue |
| our pool | Linux queues skbs per index without a bound | Reorder.pas:226 Store | different | a fixed pool per session; on overflow what is held is handed on in order (`reorder overflows`), never silently lost |
| sta.c:2872 iwl_mvm_sta_rx_agg | BAID allocation (RX_BAID_ALLOCATION_CONFIG_CMD), ADDBA response by mac80211 | BlockAck.pas:359 StartSession, 296 SendAddBlockAckResponse, Commands.pas:1124 | same | |
| mac80211.c:1007 iwl_mvm_mac_ampdu_action TX_START | TX aggregation set up by the firmware (TX_AMPDU_SETUP_IN_HW) | (firmware) | same | the host sends no ADDBA requests |

## Transmit: parameters (mvm/tx.c)

| Linux | What it does | Ours | Status | Consequence / reason |
|---|---|---|---|---|
| tx.c:514 iwl_mvm_use_host_rate | before Bz, the host picks the rate of all but data to an authorized station | TransmitRates.pas:113 UseHostRate | **fixed** | before, management frames and EAPOL went with HIGH_PRI and no rate (the firmware's choice). Test: TestHostRates |
| tx.c:553 iwl_mvm_set_tx_params | TX_CMD flags: CMD_RATE with a host rate, ENCRYPT_DIS without a key for the frame | Operation.pas:2483 Transmit, 2526 TransmitManagementFrame, 2553 IntelTransmitData | **fixed** | HIGH_PRI is no longer set (the new TX API does not take it from the host) |
| tx.c:346 iwl_mvm_get_tx_rate (rate_idx -1) → mac-ctxt.c:872 iwl_mvm_mac_ctxt_get_lowest_rate | the BSS's lowest basic rate; on 2.4 GHz the lowest CCK first | TransmitRates.pas:118 LowestBasicRate | **fixed** | Test: TestHostRates |
| tx.c:266 iwl_mvm_convert_rate_idx, utils.c:21 plcp table, 1328 v3_rate_to_fw | rate index to PLCP and `RATE_MCS_*` flags (CCK, legacy OFDM, antenna) for the firmware's rate API version | TransmitRates.pas:150 LegacyRateFlags | **fixed** | values from `rs.h`/`fw/api/rs.h` by make-iwlwifi-layouts.py |
| tx.c:249 iwl_mvm_get_tx_ant | data to a station: the station's antenna; else `mgmt_last_antenna_idx` | Operation.pas:2477 HostRate | **fixed** | |
| tx.c:249 (BT coex branch) | on 2.4 GHz with BT active, avoids the shared antenna | missing | different | we have no BT coexistence state; the firmware's BT_COEX config is sent but the host rate's antenna does not avoid the shared one. Effect: a management frame may go on the shared antenna while BT is busy (retried on the other after a failure, below) |
| utils.c:236 iwl_mvm_next_antenna; ops.c:894, sta.c:1835 | the first antenna from the valid TX chains at start and at station add | TransmitRates.pas:173 NextAntenna, Operation.pas (NVM, station add) | **fixed** | |
| tx.c:1626 | a failed management frame (status not SUCCESS) moves `mgmt_last_antenna_idx` on | Receive.pas:309 TransmitStatus | **fixed** | |
| tx.c:1730 | a failed frame to a station not yet authorized moves the station's antenna on | Receive.pas:309 | **fixed** | |
| tx.c:150 iwl_mvm_set_tx_cmd | TID, rts/cts, PM frame timeouts for the old API | Commands.pas:1168 EncodeTransmitCommand | same | the new TX API (iwl_tx_cmd_gen3) takes flags, rate, offload assist only |
| tx.c:460 iwl_mvm_set_tx_cmd_crypto | the IV room for a hardware key | Operation.pas:2553 | same | the layer leaves 8 bytes for the CCMP header; the firmware fills it |
| tx.c:1072 iwl_mvm_tx_mpdu | one queue per TID (allocated on the first frame, sta.c:895 iwl_mvm_sta_alloc_queue_tvqm) | Operation.pas:1232 AddDataQueue | different | one data queue for TID 0; frames are sent with TID 0 (EAPOL too, where mac80211 uses TID 7). Every data frame goes at best effort; no WMM prioritisation |
| tx.c:1072 (QoS sequence) | with the new API the firmware assigns QoS sequence numbers on aggregation queues | Wireless layer (one counter) | different | the layer numbers frames; harmless as the firmware rewrites them on its queue |
| tx.c:770 iwl_mvm_tx_skb_non_sta | frames without a station (probe requests, auth before the station exists) on the auxiliary/broadcast queue | Operation.pas:2526 | same | |
| sta.c:812 iwl_mvm_get_queue_size | queue size from the station's capabilities (HE 1024, else 256) | Operation.pas:1185, QueueSizes.pas | same | |

## Transmit: status (mvm/tx.c)

| Linux | What it does | Ours | Status | Consequence / reason |
|---|---|---|---|---|
| tx.c:1894 iwl_mvm_rx_tx_cmd | refuses a response whose frame_count is not 1 on a non-aggregation queue, and short packets (tx.c:1547 iwl_mvm_tx_resp_min_len) | Notifications.pas:115 DecodeTransmitResponse | **fixed** | before, any count was taken; counted as malformed. Test: TestTransmitResponse |
| tx.c:1536 iwl_mvm_get_scd_ssn | the 16-bit SSN after the frame statuses on the AX210 family | Notifications.pas:115 | same | |
| tx.c:1558 iwl_mvm_rx_tx_cmd_single | status into the frame's info; reclaim up to SSN | Receive.pas:309, 387 ReclaimQueueById | same | `acknowledged`/`failed (last status)` counters |
| tx.c:1850 iwl_mvm_rx_tx_cmd_agg | aggregation responses: only status bookkeeping (the BA notification reclaims) | Receive.pas:309 | same | |
| tx.c:2070 iwl_mvm_rx_ba_notif | compressed BA: reclaim each TFD queue up to its index, rates for status | Receive.pas:399 BlockAckNotification, FirmwareEvents.pas:166, 180 | same | |
| tx.c:1459 iwl_mvm_hwrate_to_tx_status, 1029 iwl_mvm_tx_airtime | rate and airtime for mac80211's statistics | Receive.pas:444 TlcUpdate | different | the link rate comes from TLC_MNG_UPDATE (rs-fw.c:414); no airtime fairness |
| tx.c:2233 iwl_mvm_flush_sta_tids | TXPATH_FLUSH before removing the station | Operation.pas:2103 IntelLeave, Commands.pas:1036 | same | |

## Keys (mvm/mld-key.c, mac80211.c)

| Linux | What it does | Ours | Status | Consequence / reason |
|---|---|---|---|---|
| mld-key.c:11 iwl_mvm_get_sec_sta_mask | the station mask: pairwise to the AP station; group to the AP station too in a station vif | Operation.pas:2598 IntelSetKey | same | |
| mld-key.c:59 iwl_mvm_get_sec_flags | cipher, key id, multicast, 256-bit; MFP for an IGTK (index 4 or 5) or a pairwise key with MFP | Commands.pas:994 SecurityKeyFlags | **fixed** | before, MFP went by the cipher (any BIP suite, so a BIGTK at index 6 or 7 got it too) and the PMF flag was not limited to the pairwise key. Test: IntelCommandLayouts, IntelStationValues |
| mld-key.c:198 iwl_mvm_sec_key_add | removes the IGTK of the other index before adding a new IGTK | Operation.pas:2598 | **fixed** | the firmware holds one IGTK per link; the new one was refused after a rekey to the other index |
| mld-key.c:138 iwl_mvm_mld_send_key, 124 __iwl_mvm_sec_key_del, 314 iwl_mvm_sec_key_del | SEC_KEY_CMD add/remove | Commands.pas:978, 1024; Operation.pas:2653 IntelRemoveKeys | same | |
| mac80211.c:100 __iwl_mvm_mac_set_key | CCMP-256, BIP-CMAC-256 and BIP-GMAC are done in software (not offloaded) | Operation.pas:2598 | different | the layer has no software crypto; these ciphers are given to the firmware. They are chosen only when an AP offers neither CCMP-128 nor GCMP-256, which no home AP does |
| mac80211.c:3859 iwl_mvm_sta_state_assoc_to_authorized | beacon filter on, MAC context authorized, MFP cleared by a station update when not used, rate scaling for all links | Operation.pas:2437 IntelPortAuthorized | same | |
| mac80211.c:3904 iwl_mvm_sta_state_authorized_to_assoc | rate scaling again (narrow), beacon filter off | Operation.pas:2437 | same | we also refresh the MAC power command, which Linux leaves for the next power update |

## Multicast filter (mvm/mac80211.c)

| Linux | What it does | Ours | Status | Consequence / reason |
|---|---|---|---|---|
| mac80211.c:1972 iwl_mvm_prepare_multicast | MCAST_FILTER_CMD from the netdev's list; pass_all past MAX_MCAST_FILTERING_ADDRESSES (256) | Operation.pas IntelSetMulticastFilter, DeviceCommands.pas EncodeMulticastFilter | same | we keep 64 (the stack's list holds 64); past that, pass all |
| mac80211.c:2010 iwl_mvm_configure_filter | FIF_ALLMULTI sets pass_all, count 0 then | IntelSetMulticastFilter | same | |
| mac80211.c:1905 iwl_mvm_mc_iface_iterator, 1939 iwl_mvm_recalc_multicast | sent for an associated station vif with its BSSID, port 0, then ECHO | Operation.pas SendMulticastFilter | same | counted in wifi stats (multicast filter: entries, times given) |
| mac80211.c:2629 iwl_mvm_bss_info_changed_station_assoc | the filter again at association | Operation.pas FinishAssociation | same | |
| net/ipv6 addrconf_join_solict / addrconf_leave_solict (the list's solicited-node groups) | each address's group in the netdev's list from addrconf_dad_begin, out at RTM_DELADDR | Network.Ipv6AddressList AddIpv6Address / RemoveIpv6AddressEntry, Network.MulticastGroups | **fixed** | before, only the link-local address's group was given (at IPv6 start); the router's solicitations for SLAAC, temporary and DHCPv6 addresses were dropped by the firmware and IPv6 got no answers. Test: test-wireless.py IPv6 checks (the simulated radio filters as the firmware) |

## Notifications (mvm/ops.c handler table, 318-470; iwl_mvm_rx_mq, 1796)

| Linux | What it does | Ours | Status | Consequence / reason |
|---|---|---|---|---|
| ops.c:1722 iwl_mvm_rx_common | every handler checks the minimum size first | each decoder (Notifications.pas, FirmwareEvents.pas) | same | |
| ops.c:1796 iwl_mvm_rx_mq | RX_MPDU, FRAME_RELEASE, BAR_FRAME_RELEASE, RX_NO_DATA, queue sync | Receive.pas:537 HandleFirmwarePacket | same | RX_NO_DATA and queue sync N/A (monitor, RSS) |
| ops.c:318 TX_CMD, 320 BA_NOTIF, 323 TLC_MNG_UPDATE_NOTIF | above | Receive.pas:309, 399, 444 | same | |
| ops.c:379, 384 MISSED_BEACONS (legacy and MAC_CONF) | beacon loss: probe the AP, then disconnect | Receive.pas:355 MissedBeacons, FirmwareEvents.pas:239 | same | |
| ops.c:354 SESSION_PROTECTION_NOTIF (time-event.c:945) | the association's protected time ended | Receive.pas:424 | same | |
| ops.c:388 REPLY_ERROR (utils.c:203) | logs the refused command | Receive.pas:537 | same | with the command found by its sequence |
| ops.c:357 MCC_CHUB_UPDATE, 393/395 DTS, 397 CT_KILL | regulatory and thermal | Receive.pas:537, 459 CtKill | same | |
| ops.c:330 BEACON_NOTIFICATION, 332-343 STATISTICS | beacon and statistics for mac80211/debugfs | ignored | N/A | AP mode and debug statistics |
| ops.c:348 BA_WINDOW_STATUS_NOTIFICATION | TX BA window for debugfs | ignored | N/A | debugging only |
| ops.c:352 TIME_EVENT_NOTIFICATION | old time events | ignored | N/A | the MLD firmware uses session protection |
| ops.c:360 EOSP, 390 PSM_UAPSD_AP_MISBEHAVING | U-APSD | ignored | N/A | U-APSD is not enabled |
| ops.c:424 STA_PM_NOTIF, 421 MU_GROUP_MGMT_NOTIF | AP mode power save; MU-MIMO groups | ignored | N/A | MU-MIMO group membership is kept by the firmware for a station |
| ops.c:466 BEACON_FILTER_IN_NOTIF (rxmq.c:2600) | a beacon passed the filter: average signal for CQM | ignored | different | the signal shown comes from received frames instead |
| ops.c:427-440 CHANNEL_SWITCH_*, PROBE_RESPONSE_DATA, ROC | channel switch announcements, NAN, remain-on-channel | ROC: Receive.pas:537; the others ignored | missing | an AP's channel switch is not followed; the connection drops on beacon loss and is joined again |
| ops.c:327 BT_PROFILE, 401 TDLS, 404 MFUART, 406-413 LOCATION, 415 MFU_ASSERT, 418 STORED_BEACON, 441- THERMAL_DUAL_CHAIN, RFI | BT, TDLS, FTM, debug, WoWLAN, thermal chain | ignored | N/A | features we do not use |

## The 802.11 layer (mac80211/rx.c, wpa.c)

| Linux | What it does | Ours | Status | Consequence / reason |
|---|---|---|---|---|
| mac80211/rx.c:984 ieee80211_parse_qos | `security_idx`: the TID for QoS data, 0 for other data, a counter of its own for management frames | Wireless.Devices.pas:687 PassesReplayCheck | **fixed** | before, non-QoS data had a counter of its own. Test: Protection |
| mac80211/wpa.c:518 ieee80211_crypto_ccmp_decrypt (PN check) | the PN must be above the key's rx_pn (0 for a new key, the RSC for a group key) per security_idx, the same only for a later A-MSDU subframe | Wireless.Replay.pas:120 AcceptPacketNumber, AcceptGroupPacketNumber | **fixed** | before, the first PN of a new key was taken even if 0, and a group key had one counter for all TIDs (a multicast frame of another access category could be taken for a replay). Test: Protection |
| mac80211/rx.c:1521 ieee80211_rx_h_check_dup | retry + same sequence: duplicate | ReceiveChecks.pas:300 (the driver) | same | done once, in the driver, as Linux's mvm does before mac80211 |
| mac80211/rx.c:2031 ieee80211_rx_h_decrypt | the key for a frame: PTK for unicast, the GTK by index for group | Wireless.Devices.pas:1008 ReceiveData | same | the firmware decrypts; the layer checks it was done |
| mac80211/rx.c:2374 ieee80211_rx_h_defragment (2293 reassemble_add, 2319 reassemble_find) | 4 entries, 2-second lifetime, each fragment the next one, same addresses and type | Wireless.Defragment.pas:177 Defragment, Wireless.Devices.pas:972 ReceiveFragment | **fixed** (was missing) | a fragment was handed on as a whole frame. Test: Defragment |
| mac80211/rx.c:2363 requires_sequential_pn | CCMP/GCMP fragments: PNs in steps of one under the same key | Wireless.Defragment.pas:177 | **fixed** | |
| mac80211/rx.c:2380 (group-addressed fragments) | refused | Wireless.Defragment.pas:177 | **fixed** | |
| mac80211/rx.c:2547 ieee80211_drop_unencrypted | unprotected data dropped once a key is in place (EAPOL excepted) | Wireless.Devices.pas:916 DeliverData | **fixed** | counted `unprotected dropped` |
| mac80211/rx.c:2728 ieee80211_frame_allowed | EAPOL only to our address or the PAE group address | Wireless.Devices.pas:916 | **fixed** | counted `EAPOL not for us`. Not checked yet on the path before the port opens (frames there are EAPOL only) |
| mac80211/rx.c:2539 ieee80211_802_1x_port_control | before the port opens only EAPOL passes | Wireless.Devices.pas:916, 601 SetDataPath | same | |
| mac80211/rx.c:3239 ieee80211_rx_h_amsdu | A-MSDU de-aggregation | (the firmware) | N/A | the AX210 de-aggregates; each subframe arrives as its own MPDU |
| mac80211/rx.c:2658 __ieee80211_data_to_8023 | 802.11 + LLC/SNAP to Ethernet | Wireless.Frames.pas:437 DataToEthernet | same | |
| mac80211 management fragments | management frames are reassembled too | missing | missing | APs do not fragment management frames in practice |
| mac80211/tx.c:868 ieee80211_tx_h_sequence | per-TID sequence counters | Wireless layer, one counter | different | see the TX row on TID 0 |

## Totals

117 rows (Linux functions and notable branches of them) were examined.

- same: 61
- fixed in this audit: 26 rows (17 bugs, listed below)
- different, left on purpose: 13 (each row says why: one receive
  vector, reused buffers, command answers read through the wait, the
  fixed reorder pool, one TID-0 data queue and the layer's sequence
  numbers, TKIP/WEP not joined, software-only ciphers given to the
  firmware, the BT-coex antenna, the link rate from TLC, the
  beacon-filter signal, the radio fields kept)
- missing, left: 3 (the BA session idle timeout, following a channel
  switch, management fragments; each row gives its cost)
- N/A: 14 (monitor mode, RSS queues, A-MSDU/TSO from the stack, beacon
  protection, checksum offload, AP mode, U-APSD, TDLS, FTM, debug
  notifications)

## Bugs fixed

1. One packet per receive buffer (pcie/gen1_2/rx.c:1413): extra
   phantom notifications from stale bytes.
2. Buffers of a fragmented packet passed over (rx.c:1553).
3. Reclaim takes the SSN modulo the window and refuses an entry not in
   use (tx.c:2343, 1060).
4. A queue takes a frame only with 3 entries free (tx-gen2.c:527).
5. Command sequence is the write pointer (tx-gen2.c:1319).
6. Host-rate frames go with CMD_RATE at the lowest basic rate (tx.c:514,
   553; mac-ctxt.c:872), no HIGH_PRI.
7. Antennas chosen and moved on after failures (utils.c:236; tx.c:249,
   1626, 1730).
8. Retried management frames are duplicates too (rxmq.c:550).
9. TX responses with a frame count other than 1 refused (tx.c:1894).
10. BAR release must name the BAID's station and TID (rxmq.c:2549).
11. SEC_KEY MFP flag by key index (mld-key.c:59).
12. The old IGTK removed before a new index's (mld-key.c:198).
13. Unprotected data dropped once a key is in place (mac80211
    rx.c:2547).
14. EAPOL to another address dropped (mac80211 rx.c:2728).
15. Fragmented frames reassembled with mac80211's checks (mac80211
    rx.c:2374, 2293, 2319, 2363).
16. Replay counters as mac80211 keeps them: PN 0 never taken, non-QoS
    data on TID 0, group keys per TID (mac80211 rx.c:984, wpa.c:518).
17. The solicited-node group of every IPv6 address in the multicast
    filter (addrconf_join_solict; the stack, not the driver): IPv6 had
    no answers on the AX210.

Each has a host test in `tools/WirelessTest` (`make wireless-test`),
and the constants and layouts the tests compare with are extracted from
the iwlwifi headers by `tools/WirelessTest/make-iwlwifi-layouts.py`.
