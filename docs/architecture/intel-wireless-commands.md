# Intel Wi-Fi commands

<!-- summary: every host command, notification and answer of the Intel driver, checked against iwlwifi for the AX210's firmware 89 -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md). The driver is described in
[wireless.md](wireless.md), "Intel Wi-Fi (AX210, AX211)".

## Intel Wi-Fi command audit

This section lists every host command the Intel driver
(`kernel/drivers/network/wireless/IntelWireless.*`) sends and every
notification or answer it reads. Each one was checked against Linux 7.3's
iwlwifi (mvm op mode) for the AX210's firmware 89
(`iwlwifi-ty-a0-gf-a0-89.ucode`). That firmware has the MLD API
(`CAPA_MLD_API_SUPPORT`), so the MLD station commands are used. It does
not have `CAPA_DQA_SUPPORT`.

`make wireless-test` holds the audit
(`tools/WirelessTest/WirelessTest.IntelCommandAudit.pas`). Its table has
one row for each command, notification and answer below, and each row is
checked four ways:

- **Ids.** The group and command id must equal iwlwifi's (`IwlValue_*`,
  taken from its headers).
- **Version.** The version firmware 89 lists in its command-version table
  (TLV 48) must be one the driver encodes or decodes. When the firmware
  lists none, the test uses the default iwlwifi passes to
  `iwl_fw_lookup_cmd_ver`.
- **Layout.** A layout check (`WirelessTest.IntelCommandLayouts.pas`)
  compares the encoder's length and fields with iwlwifi's struct for that
  version. The sizes and offsets come from
  `tools/WirelessTest/make-iwlwifi-layouts.py`, which compiles iwlwifi's
  headers and writes `WirelessTest.IntelLayouts.inc`.
- **Sources.** The test reads the driver's sources. Every
  `Send` / `SendCommand` / `SendCommandBuffer` / `SendWithStatus` /
  `SendTable` / `ArmWait` call, and every command that
  `HandleFirmwarePacket` dispatches, must have a row in the table.
  - A command added without a row fails the test.
  - So does a row that no call uses any more.
  - So does a sixth wrapper that passes a group and command through.
    There are five today, and their callers are read instead.

`WirelessTest.IntelLayouts` and `WirelessTest.IntelAccessPoint` check the
same commands field by field.

The **Status** column below has three values:

- **verified**: the driver already matched iwlwifi.
- **fixed**: this audit changed the driver.
- **not used**: the driver has the command, but firmware 89 doesn't take
  that path.

**Sent commands** (group.id, the version firmware 89 lists, the struct and
its size):

| Command | Id | fw 89 | Struct (bytes) | Status |
|---|---|---|---|---|
| INIT_EXTENDED_CFG_CMD | 2.03 | - | iwl_init_extended_cfg_cmd (4) | verified |
| NVM_ACCESS_COMPLETE | 12.00 | 1 | iwl_nvm_access_complete_cmd (4) | verified |
| NVM_GET_INFO | 12.02 | 1 | iwl_nvm_get_info (4) | verified |
| TX_ANT_CONFIGURATION_CMD | 1.98 | 1 | iwl_tx_ant_cfg_cmd (4) | verified |
| BT_CONFIG | 1.9B | 6 | iwl_bt_coex_cmd (8) | verified |
| SOC_CONFIGURATION_CMD | 2.01 | 2 | iwl_soc_configuration_cmd (8) | fixed: low-latency check default |
| LARI_CONFIG_CHANGE | 12.01 | 8 | iwl_lari_config_change_cmd_v8 (28) | verified |
| DQA_ENABLE_CMD | 5.00 | - | iwl_dqa_enable_cmd (4) | not sent on fw 89 (no CAPA_DQA_SUPPORT) |
| POWER_TABLE_CMD | 1.77 | 7 | iwl_device_power_cmd (4) | verified |
| MCC_UPDATE_CMD | 1.C8 | 1 | iwl_mcc_update_cmd (28) | verified |
| SCAN_CFG_CMD | 1.0C | 5 | iwl_scan_config (12) | verified |
| REDUCE_TX_POWER_CMD | 1.9F | 8 | iwl_dev_tx_power_cmd_v3_v8 common + per_band + v8 (120) | verified |
| PER_CHAIN_LIMIT_OFFSET_CMD | 4.05 | 5 | iwl_geo_tx_power_profiles_cmd_v5 (104) | verified |
| PER_PLATFORM_ANT_GAIN_CMD | 4.07 | 5 | iwl_ppag_table_cmd.v5 (28) | verified |
| TAS_CONFIG | 12.03 | 4 | iwl_tas_config_cmd_v2_v4 common + v4 (72) | verified |
| SCAN_REQ_UMAC | 1.0D | 17 | iwl_scan_req_umac_v17 (1940) | verified |
| SCAN_ABORT_UMAC | 1.0E | 1 | iwl_umac_scan_abort (8) | fixed: was sent 4 bytes long |
| PHY_CONTEXT_CMD | 1.08 | 4 | iwl_phy_context_cmd (32) | verified; default for an unlisted firmware fixed (1, not 4) |
| RLC_CONFIG_CMD | 5.08 | 2 | iwl_rlc_config_cmd (32) | verified (fixed earlier: 1492e8ff) |
| MAC_CONFIG_CMD | 3.08 | 2 | iwl_mac_config_cmd_v3 (52) | verified |
| LINK_CONFIG_CMD | 3.09 | 2 | iwl_link_config_cmd (208) | verified |
| STA_CONFIG_CMD | 3.0A | - | iwl_sta_cfg_cmd_v1 (96) | verified |
| STA_REMOVE_CMD | 3.0C | - | iwl_remove_sta_cmd (4) | verified |
| SESSION_PROTECTION_CMD | 3.05 | 2 | iwl_session_prot_cmd (24) | verified |
| SCD_QUEUE_CONFIG_CMD | 5.17 | 3 | iwl_scd_queue_cfg_cmd (36; add, remove) | verified |
| TLC_MNG_CONFIG_CMD | 5.0F | 4 | iwl_tlc_config_cmd_v4 (28) | verified; v3 path fixed (see below) |
| SEC_KEY_CMD | 5.18 | 1 | iwl_sec_key_cmd (80) | verified |
| RX_BAID_ALLOCATION_CONFIG_CMD | 5.16 | 2 | iwl_rx_baid_cfg_cmd (16; add, remove) | verified |
| MAC_PM_POWER_TABLE | 1.A9 | 1 | iwl_mac_power_cmd (20) | verified |
| REPLY_BEACON_FILTERING_CMD | 1.D2 | 4 | iwl_beacon_filter_cmd (60) | verified |
| TX_CMD | 1.1C | 10 | iwl_tx_cmd (28) + MAC header + pad | verified (now one encoder) |
| AUX_STA_CMD | 3.0B | - | iwl_aux_sta_cmd (16) | verified |
| ROC_CMD | 3.0E | 3 | iwl_roc_req_v5 (36) | verified |
| BEACON_TEMPLATE_CMD | 1.91 | 13 | iwl_mac_beacon_cmd (32) + beacon | verified |
| WOWLAN_CONFIGURATION | 1.E1 | 6 | iwl_wowlan_config_cmd_v6 (28) | verified |
| WOWLAN_PATTERNS | 1.E0 | 3 | iwl_wowlan_patterns_cmd | fixed: no longer sent (no patterns) |
| D3_CONFIG_CMD | 1.D3 | 4 | iwl_d3_manager_config (12) | verified |
| MAC_CONTEXT_CMD | 1.28 | - | iwl_mac_ctx_cmd | not used (pre-MLD firmware) |
| BINDING_CONTEXT_CMD | 1.2B | - | iwl_binding_cmd | not used (pre-MLD firmware) |
| ADD_STA | 1.18 | - | iwl_mvm_add_sta_cmd | not used (pre-MLD firmware) |
| ADD_STA_KEY | 1.17 | - | iwl_mvm_add_sta_key_cmd (v2, v3) | not used; default fixed (2, not 3) |
| REMOVE_STA | 1.19 | - | iwl_mvm_rm_sta_cmd (4) | not used (pre-MLD firmware) |
| SCD_QUEUE_CFG | 1.1D | - | iwl_tx_queue_cfg_cmd | not used (pre-MLD firmware) |
| SHARED_MEM_CFG_CMD | 2.00 | - | none; answer iwl_shared_mem_cfg (260) | added |
| SHARED_MEM_CFG | 1.25 | - | none; same answer | not used (fw 89 has EXTEND_SHARED_MEM_CFG) |
| TEMP_REPORTING_THRESHOLDS_CMD | 4.04 | 1 | temp_report_ths_cmd (20) | added |
| REPLY_THERMAL_MNG_BACKOFF | 1.7E | - | u32 backoff (4) | not used (fw 89 does CT-kill and thresholds itself) |
| LEDS_CMD | 1.48 | 2 | iwl_led_cmd (4) | added |
| AP_TX_POWER_CONSTRAINTS_CMD | 4.0C | 1 | iwl_txpower_constraints_cmd (28) | added (6 GHz station) |
| SYSTEM_STATISTICS_CMD | 2.0F | 1 | iwl_system_statistics_cmd (12) | added |
| MCAST_FILTER_CMD | 1.D0 | 1 | iwl_mcast_filter_cmd (12 + 6 per address, to 4) | added |
| ECHO_CMD | 1.03 | - | none | added (after MCAST_FILTER) |

**Notifications and answers read** (the version is the notification
version firmware 89 lists):

| Notification | Id | fw 89 | Struct, fields read | Status |
|---|---|---|---|---|
| UCODE_ALIVE_NTFY | 0.01 | 6 | iwl_alive_ntf_v7: the error tables, SKU id | verified |
| INIT_COMPLETE_NOTIF | 0.04 | - | none (waited for) | verified |
| PNVM_INIT_COMPLETE_NTFY | 12.FE | 1 | none (waited for) | verified |
| REPLY_ERROR | 0.02 | - | iwl_error_resp: error_type, cmd_id, bad_cmd_seq_num | verified (now decoded by a tested unit) |
| REPLY_RX_MPDU_CMD | 0.C1 | 5 | iwl_rx_mpdu_desc (64, v3 tail) | verified (offsets compared) |
| TX_CMD response | 1.1C | 7 | iwl_tx_resp: frame_count, initial_rate, tx_queue, status, SSN | verified (now decoded by a tested unit) |
| SCAN_COMPLETE_UMAC | 1.0F | - | iwl_umac_scan_complete | verified |
| SCAN_ITERATION_COMPLETE_UMAC | 1.B5 | - | iwl_umac_scan_iter_complete_notif | verified |
| SCAN_START_NOTIFICATION_UMAC | 1.B2 | - | iwl_umac_scan_start: uid (logged) | verified |
| MISSED_BEACONS_NOTIFICATION | 0.A2 | 4 | iwl_missed_beacons_notif_v4: since_last_rx | verified |
| MISSED_BEACONS_NOTIF | 3.F6 | - | iwl_missed_beacons_notif (v5): same offset | verified |
| MCC_CHUB_UPDATE_CMD | 0.C9 | - | iwl_mcc_chub_notif: mcc, source_id | verified (offsets compared) |
| FRAME_RELEASE | 0.C3 | - | iwl_frame_release: baid, nssn | verified (offsets compared) |
| BAR_FRAME_RELEASE | 0.C2 | - | iwl_bar_frame_release: sta_tid, ba_info | verified (offsets compared) |
| ROC_NOTIF | 3.F8 | 1 | iwl_roc_notif: success, started, activity | verified (offsets compared) |
| WOWLAN_INFO_NOTIFICATION | 11.FD | 3 | iwl_wowlan_info_notif_v3: wakeup_reasons at 676 | verified |
| NVM_GET_INFO answer | 12.02 | 4 | iwl_nvm_get_info_rsp_v4 (468) | verified |
| MCC_UPDATE_CMD answer | 1.C8 | 6 | iwl_mcc_update_resp_v4 (11AX capability) | verified |
| SCD_QUEUE_CONFIG_CMD answer | 5.17 | 2 | iwl_tx_queue_cfg_rsp: queue_number, write_pointer | verified (now decoded by a tested unit) |
| RX_BAID_ALLOCATION answer | 5.16 | 1 | iwl_rx_baid_cfg_resp: baid | verified |
| SHARED_MEM_CFG_CMD answer | 2.00 | 4 | iwl_shared_mem_cfg: lmac_num, FIFO sizes | added |
| SYSTEM_STATISTICS_END_NOTIF | 2.FD | 1 | none (waited for, 500 ms) | added |
| BA_NOTIF | 0.C5 | 5 | iwl_compressed_ba_notif: sta_id, txed, done, tx_rate, tfd_cnt; tfd[]: q_num, tfd_index | added |
| SESSION_PROTECTION_NOTIF | 3.FB | 3 | iwl_session_prot_notif: status, start | added |
| TLC_MNG_UPDATE_NOTIF | 5.F7 | 3 | iwl_tlc_update_notif: flags, rate, amsdu_size | added |
| CT_KILL_NOTIFICATION | 4.FE | 2 | ct_kill_notif: temperature | added |
| DTS_MEASUREMENT_NOTIF_WIDE, DTS_MEASUREMENT_NOTIFICATION | 4.FF, 0.DD | - | iwl_dts_measurement_notif: temp | added (kept) |

**What the audit fixed:**

- **SCAN_ABORT_UMAC** went out 4 bytes long. `iwl_umac_scan_abort` is
  `uid, flags`, 8 bytes. The firmware checks a command's length, as the
  RLC_CONFIG crash showed (UMAC error 0x201002FD).
- **WOWLAN_PATTERNS** was sent empty before suspend. `iwl_mvm_send_patterns`
  sends nothing when there are no patterns. The encoder and the command id
  are gone.
- **SOC_CONFIGURATION_CMD**'s low-latency flag depends on SCAN_REQ_UMAC's
  version. When the firmware lists none, iwlwifi takes
  `IWL_FW_CMD_VER_UNKNOWN` (99), not 0.
- **PHY_CONTEXT_CMD**'s default for an unlisted firmware is now iwlwifi's,
  1 (it was 4).
- **ADD_STA_KEY**'s default for an unlisted firmware is now 2 (it was 3).
  iwlwifi takes 2 with the TKIP MIC API and 1 without it.
- **TLC_MNG_CONFIG_CMD** below version 4 now follows `rs_fw_rate_init`:
  - the default is 0;
  - the `amsdu` byte is set;
  - the struct is 24 bytes before version 3;
  - nothing is sent for a version above 4.
- The **access point's TLC** now sends the encoder's length, not a
  literal 28.
- The **TX command header** and the **TX response**, missed-beacon, error
  and queue answer decoders moved into `IntelWireless.Commands`
  (`EncodeTransmitCommand`) and `IntelWireless.Notifications`. This lets
  the host test check them against iwlwifi's offsets.

**Not verified, or not done:**

- **REPLY_RX_MPDU_CMD**, **FRAME_RELEASE**, **BAR_FRAME_RELEASE**,
  **MCC_CHUB_UPDATE_CMD** and **ROC_NOTIF** are parsed inline in
  kernel-only units. The test compares iwlwifi's offsets with the numbers
  those units use, but it doesn't run the parsers.
- **The 6 GHz scan path**, **block-ack** and **the access point** are
  checked on the host only. No real AP or P2P peer has exercised them on
  the AX210.
- **Notifications the driver ignores.** The STATISTICS group's
  notifications (0x10.00-05) and the debug ones are not read: nothing
  here uses their contents (iwlwifi uses them for link selection, RX
  OMI and debugfs). The others are handled now (see "Device commands
  and notifications").
- **WoWLAN rekey offload.** WOWLAN_KEK_KCK_MATERIAL and
  WOWLAN_TSC_RSC_PARAM aren't sent, so a wake-on-WLAN suspend can't follow
  a group rekey.

## The MLD join sequence (LINK_CONFIG)

The Framework Laptop 16's AX210 (firmware 89) stopped about 16 ms after
every join, on 2.4 and 5 GHz alike. UMAC error_id was 0x2010330F (with
data1 0, data2/data3 0xDEADBEEF). In iwlwifi's names (fw/img.c
`advanced_lookup`) that is ADVANCED_SYSASSERT: it is not in the table,
so the number itself is not explained. The LMAC said 0x71,
NMI_INTERRUPT_UMAC_FATAL, which only means that the LMAC stopped
because the UMAC did. cmd_header was 0x000F0309 (and 0x000E0309 on a
later try): command 0x09 of group 3, that is LINK_CONFIG_CMD, and
"command 3.09 dropped" followed. The error dump now prints iwlwifi's
name for each error_id.

What the driver sent and how it differs from iwlwifi (mvm/link.c,
mvm/mld-mac80211.c):

| Step | Before the fix | iwlwifi |
|---|---|---|
| order | PHY ADD, MAC ADD, LINK ADD, one LINK MODIFY | MAC ADD, LINK ADD (add_interface), then PHY ADD and two LINK MODIFYs (assign_vif_chanctx) |
| LINK ADD | rates, short_slot, QoS (the AC table) | `iwl_mvm_add_link`: link_id, mac_id, local_link_addr, phy_id FW_CTXT_INVALID; everything else 0 |
| PHY id and activation | one MODIFY, modify_mask 0x1F (ACTIVE, RATES, PROTECT, QOS, BEACON_TIMING), active 1, with the PHY | first MODIFY with changes 0 and active 0, carrying the PHY id ("send it first with phy context ID": the firmware ignores phy_id, address and listen_lmac once the link is active); then MODIFY ACTIVE \| RATES_INFO (0x03), active 1 |
| after association | MODIFY 0x3F | RATES_INFO, QOS_PARAMS with QoS, EHT_PARAMS. With HE: HE_PARAMS, and EHT is dropped (no EHT here). Without HE, `iwl_mvm_link_changed` sends before its HE part, so EHT stays: 0x8A without HE, 0x2A with HE |
| BSS colour | colour 0, no flags | bss_color from the HE Operation; LINK_FLG_BSS_COLOR_DIS in flags and flags_mask when the colour is disabled (or there is no HE) |
| leave | MODIFY ACTIVE 0, then REMOVE with every field filled | MODIFY ACTIVE, active 0 (unassign_vif_chanctx); REMOVE carries only link_id and phy_id FW_CTXT_INVALID |
| access point | ADD, then MODIFY 0x3F active before the beacon | ADD, attach PHY (changes 0), ACTIVE \| RATES_INFO, the beacon, then LINK_CONTEXT_MODIFY_ALL without ACTIVE (and without HE_PARAMS for a non-HE AP: 0xDE) |

The common fields are the same in both: link_id 0 (iwlwifi's
fw_link_id is the MAC id, 0), mac_id 0, spec_link_id 0 (link 0, no
MLO), listen_lmac 0 (version 2 does not use it). The rates are
iwl_mvm_ack_rates of the access point's basic rates, which mac80211 sets
before the channel (`ieee80211_prep_connection`); the CCK bits are set
on 5 GHz too. The whole 208-byte structure is sent every time. The
values of every field are in "Station command values" below.

The sequence the driver now sends for a station
(`IntelWireless.LinkSequence`, `PlanStationJoin`). Every step below is
also logged as one line, "join: ...", giving the action, modify_mask,
active, phy and flags of each LINK. There are at most 13 lines per join
and 260 per boot.

| # | Command | Action | Key fields |
|---|---|---|---|
| 1 | MAC_CONFIG | ADD | station, the address (skipped if added) |
| 2 | LINK_CONFIG | ADD | phy FW_CTXT_INVALID, mask 0, active 0, no rates (skipped if added; a link still active is deactivated instead: MODIFY mask 0x01, active 0) |
| 3 | PHY_CONTEXT | ADD or MODIFY | the access point's channel and width, as far as both sides' modes allow |
| 4 | LINK_CONFIG | MODIFY | phy 0, mask 0x00, active 0 |
| 5 | LINK_CONFIG | MODIFY | phy 0, mask 0x03 (ACTIVE \| RATES_INFO), active 1 |
| 5a | MAC_CONFIG | MODIFY | not associated: `ieee80211_prep_connection` reports BSSID, BASIC_RATES and BEACON_INT after the channel, and `iwl_mvm_mld_link_info_changed_station` sends the MAC. aid, he_support and protected TWT are the vif's (kept from the last association) |
| 6 | STA_CONFIG, TLC_MNG_CONFIG | | the AP station; rate scaling with the beacon's legacy rates at 20 MHz |
| 7 | SCD_QUEUE_CONFIG | ADD | the data and management queues |
| 8 | SESSION_PROTECTION | ADD | by link, 878 TU (900 ms), no repetition |
| association | MAC_CONFIG, LINK_CONFIG 0xDE, TLC_MNG_CONFIG, STA_CONFIG, MAC_CONFIG, MAC_PM_POWER_TABLE, LINK_CONFIG 0x8A/0x2A | MODIFY | see "Station command values" |
| first beacon | SESSION_PROTECTION remove, BEACON_FILTER, MAC_PM_POWER_TABLE | | |
| authorized | BEACON_FILTER, MAC_CONFIG, STA_CONFIG (without PMF), TLC_MNG_CONFIG at the full width, MAC_PM_POWER_TABLE, BEACON_FILTER | | |

`WirelessTest.IntelJoinSequence` (run by `make wireless-test`) writes
iwlwifi's sequence out independently of the planner. It plays the
planner's steps through the same builders, encodes each LINK_CONFIG and
checks every field iwlwifi sets at iwlwifi's offsets, with iwlwifi's
LINK_CONTEXT_MODIFY_* and FW_CTXT_* numbers (from the generated
layouts). It covers fresh joins on 2.4 and 5 GHz, a join over an active
link, a join with the PHY kept, association with and without HE (BSS
colour on and off), leaving, and an access point start. Putting back
the old activation mask (0x1F) fails four of its checks.

Not verified: no source maps 0x2010330F to a specific check, so this
table is the evidence that the old sequence broke iwlwifi's rule (PHY
id with the activation, and a mask that included PROTECT, QOS and
BEACON_TIMING before association). Only a run on the laptop shows
whether that rule was the firmware's complaint.

## The MLD leave sequence (teardown)

The Framework Laptop 16's AX210 (firmware 89) failed in the join that
followed a failed WPA2 join. It stopped right after SESSION_PROTECTION
with UMAC ADVANCED_SYSASSERT 0x20000110 (data1 2, cmd_header 0x00410305).
The LMAC's last command was 0x0200001C, TX_CMD. A third join, after the
restart, worked. So the leave had left firmware state behind. The old
leave sent: periodic statistics off, the BAID removals, BEACON_FILTER
off, SESSION_PROTECTION remove, SCD_QUEUE_CONFIG remove (no flush first,
so the deauthentication was still in the management queue), STA_REMOVE,
LINK deactivate, power, LINK remove, MAC remove, and PHY remove with
channel 1. iwlwifi (mvm op mode, MLD API) and mac80211 do it like this
instead.

| What | Before | iwlwifi / mac80211 |
|---|---|---|
| queues | removed straight away | `ieee80211_flush_queues` drop: TXPATH_FLUSH (sta 0, tid_mask 0xFFFF; the answer's read_after_flush is reclaimed as `iwl_mvm_flush_sta_tids` does); after our frame, a flush without drop (`iwl_mvm_wait_sta_queues_empty`, 2 s at most); `iwl_mvm_mld_rm_sta`: TXPATH_FLUSH again, the queues waited empty, SCD_QUEUE_CONFIG remove for TID 0, then TID 15 |
| MAC | removed | kept until the interface goes (`remove_interface`). MAC_CONFIG MODIFY not associated, with the old aid and he_support (mac80211 keeps them), from vif_cfg_changed and again from link_info_changed |
| link | deactivated and removed | `iwl_mvm_mld_unassign_vif_chanctx`: ACTIVE 0, the power command, then removed and added again ("to clean up FW state"), inactive and without a PHY |
| PHY | removed on channel 1 | removed on its own channel at 20 MHz (`iwl_mvm_phy_ctxt_unref`) |
| keys | never removed | pairwise keys freed with the station (SEC_KEY REMOVE, its add's key_flags), group keys in `iwl_mvm_sec_key_remove_ap`, right before STA_REMOVE |
| beacon filter | always off | off only from AUTHORIZED to ASSOC (with TLC at 20 MHz); while it is still on, each power update re-sends it with beacon abort off |
| power save | unchanged until the end | off first (BSS_CHANGED_PS: MAC_PM_POWER_TABLE, beacon abort) |
| others | none | the multicast filter (no command for a station that is not associated), then ECHO; SCAN_CFG with the UMAC scan; LINK_CONFIG RATES_INFO (ERP slot reset; QoS, HE and EHT not, since vif->cfg.assoc is false) |
| session protection | removed once | `iwl_mvm_stop_session_protection` only while it is running: after our frame (mgd_complete_tx), at ASSOC to AUTH, at NONE to NOTEXIST, and before the link is deactivated |

The order, in `PlanStationLeave` (`IntelWireless.LinkSequence`):

- **Associated** (`ieee80211_set_disassoc`; `IEEE80211_VIF_REMOVE_AP_AFTER_DISASSOC`):
  1. Power save off.
  2. TXPATH_FLUSH.
  3. The deauthentication (the layer sends it), then the wait and the
     session protection.
  4. AUTHORIZED to ASSOC: TLC, BEACON_FILTER off.
  5. ASSOC to AUTH: the session protection.
  6. MAC_CONFIG not associated, periodic statistics off, ECHO, SCAN_CFG.
  7. LINK RATES_INFO, MAC_CONFIG, power.
  8. The station: the BAID removals, the pairwise keys, the session
     protection, TXPATH_FLUSH, the wait, the queues, the group keys,
     STA_REMOVE.
  9. The channel: LINK deactivate, power, LINK remove, LINK add, PHY
     remove.
- **Before the association** (`ieee80211_destroy_auth_data` /
  `_assoc_data`): the session protection, the station (as in step 8),
  MAC_CONFIG (BSSID cleared), then the channel as in step 9.

The layer tells the driver when an association starts to end
(`TWirelessDriverExtensions.Disassociating`, before its deauthentication
in `DisconnectDevice`, and from `ResetConnection` when there is no frame
of ours). The driver then runs the steps before the frame. `Leave` runs
the rest. Each command is logged as "leave: <command>" before it is sent
(with the key index, TID, queue, aid or channel where there is one), and
"left: N steps" at the end. There are at most 48 lines per leave and 480
per boot. The next join then starts with PHY_CONTEXT ADD and the link's
attach (no MAC or LINK add). For another interface mode,
`RemoveStationInterface` also deactivates and removes the link and
removes the MAC, as `iwl_mvm_mld_mac_remove_interface` does.

`WirelessTest.IntelLeaveSequence` writes the sequence out for each
ending: authentication timed out, association refused, a join without
its station, a handshake failure (our deauthentication), a user
disconnect (authorized, power save, two block-ack sessions, three
keys), and the access point's deauthentication with and without
session protection. It also checks the LINK_CONFIG disassociated fields
and the join that follows each ending (join, fail, join, fail, join).
TXPATH_FLUSH, its answer and SEC_KEY REMOVE are checked against
iwlwifi's layouts in `WirelessTest.IntelCommandLayouts`.

Connection loss: when the driver reports it (`WirelessConnectionLost`:
Intel's missed beacons, or a session protection that ended with no
beacon heard; MediaTek's beacon loss), the layer ends the connection as
mac80211's `ieee80211_connection_loss` / `__ieee80211_disconnect` does.
It sends a deauthentication with reason 4 (DISASSOC_DUE_TO_INACTIVITY),
so the leave runs with the frame (power save off, TXPATH_FLUSH, the
frame, the wait, ...), also before a roam on beacon loss. A loss the
layer finds itself (no beacons, for a driver that does not report them)
ends without a frame, as mac80211's own probing does
(`ieee80211_sta_connection_lost` with tx false). So does the access
point's deauthentication or disassociation. `WirelessTest.IntelLeaveSequence`
has the lost connection as its own case.

The legacy (non-MLD) leave is unchanged.

### The refused command 0xAC

About 1 s into scan 2 (3.5 s after the first restart), the firmware sent
REPLY_ERROR (group 0, 0x02) with words that do not fit
`iwl_error_resp`. The first word was 0x0F0002AC. As an error_type that
is no FW_ERR_* value (they are 0 to 0x12 and 0xFE). Read as a command
header it would be command 0xAC, group 2, sequence 0x0F00. No group of
iwlwifi's (fw/api) defines a command 0xAC, the driver never sends one,
and nothing was being sent at that moment (the scan was running). So it
is not identified. The refusal line now also prints the decoded
sequence, the notification's own sequence, its length and its first six
raw words, so the next log can show the whole notification.

## Station command values

The AX210 (firmware 89) stopped right after every association. The UMAC
assert was 0x20101A0D on TLC_MNG_CONFIG v4 (cmd_header 0x0019050F). The
driver had sent rate scaling once, at association, with fixed values. A
value-level audit then compared every field of every station command
with what iwlwifi's mvm op mode (Linux 6.18 source) and mac80211 put
there for the same access point.

The values are now computed in two pure units:

- `IntelWireless.PeerCapabilities` holds the access point as mac80211
  keeps it after the association: the HT, VHT and HE capabilities
  intersected with ours, rx_nss, the bandwidth, WMM and MU EDCA, ERP, the
  HT operation mode, HE operation, UORA and protected TWT.
- `IntelWireless.StationValues` builds each command's values from that,
  for the station's stage: added, associated or authorized.

`WirelessTest.IntelStationValues` checks those values in the encoded
commands at iwlwifi's offsets, using iwlwifi's flag numbers. The
expected values are worked out by hand for four element sets:

- an HE access point on 5 GHz (2 streams, 80 MHz, WMM, MU EDCA, PPE
  thresholds, UORA, HE operation, RSNX);
- the same HE access point on 2.4 GHz (40 MHz, ERP);
- a VHT-only access point;
- an HT-only access point.

### When each command is sent

`IntelWireless.Operation`, following mac80211's station states and
iwlwifi's handlers:

| Moment | Commands (iwlwifi) |
|---|---|
| station added (NOTEXIST to NONE) | STA_CONFIG (no aid, MFP 1), TLC: non-HT, the beacon's rates, 20 MHz, flags 0, no A-MSDU |
| AUTH to ASSOC | MAC_CONFIG MODIFY (not associated; he_support as the AP has HE; data policy), LINK_CONFIG 0xDE (every change but ACTIVE, HE left out), TLC at 20 MHz, STA_CONFIG (aid, capabilities) |
| BSS_CHANGED_ASSOC | MAC_CONFIG associated (with COEX_HIGH_PRIORITY), MAC_PM_POWER_TABLE, LINK_CONFIG 0x8A or 0x2A (the HE part) |
| first beacon | SESSION_PROTECTION remove (only while active), BEACON_FILTER on, MAC_PM_POWER_TABLE |
| ASSOC to AUTHORIZED | BEACON_FILTER, MAC_CONFIG (no coexistence priority), STA_CONFIG with MFP 0 when the connection has no PMF, TLC at the full width, then MAC_PM_POWER_TABLE with power management and BEACON_FILTER with beacon abort |
| AUTHORIZED to ASSOC | TLC at 20 MHz, BEACON_FILTER off (all zero), MAC_PM_POWER_TABLE |
| leave | see "The MLD leave sequence" |

### TLC_MNG_CONFIG (v4; v3 the same values)

| Field | iwlwifi (rs-fw.c) |
|---|---|
| max_ch_width | 20 MHz until authorized; then the station's bandwidth (min of its capability and the channel) |
| mode | HE, VHT, HT or non-HT, after what the peer has (HE only with the MLD API: without it STA_HE_CTXT would be needed) |
| chains | our TX antennas |
| flags | STBC (0x1) with two TX antennas when the peer has HE STBC RX < 80 MHz, VHT RX STBC or HT RX STBC; LDPC (0x2) for HT LDPC, VHT RX LDPC or HE LDPC in payload; HE_DCM_NSS_1 (0x8) for HE DCM RX |
| sgi_ch_width_supp | 0 with HE; else HT SGI 20/40 (bits 0, 1), VHT SGI 80/160 (bits 2, 3) |
| non_ht_rates | the access point's supported rates as rate indices |
| ht_rates[nss][bw] | per stream up to rx_nss (at most 2). HE: min(peer RX, our TX) per stream, coded 0xFF / 0x3FF / 0xFFF; the 160 column from rx_mcs_160 (0, so MCS 0-7, without 160). VHT: BIT(highest+1)-1, MCS 9 removed at 20 MHz, the 160 column only at 160 MHz. HT: rx_mask[0], rx_mask[1] |
| max_mpdu_len | with CAPA_CSUM: VHT 3895 / 7991 / 11454; HT 3839 or 4095; 0 without HT |
| max_tx_op | 0 |

Before, the driver sent the full width at association, flags 0x0002,
non-HT rates 0x0FF0 (0x0FFF on 2.4 GHz), MCS 0-11 (HE), 0-9 (VHT) or
0-7 (HT) for both streams whenever we had two chains, max_mpdu 3895, and
no TLC before association or at authorization.

### STA_CONFIG

| Field | iwlwifi (mld-sta.c) |
|---|---|
| assoc_id | 0 when added, then the association id |
| mfp | with CAPA_STA_EXP_MFP: 1 until authorized, then the connection's PMF |
| mimo | rx_nss >= 2 (SMPS off) |
| tx_ampdu_spacing | the HT density |
| tx_ampdu_max_size | HT factor, VHT exponent if VHT, plus the HE MAC exponent extension, at most 9 |
| sp_length | 128 with WMM in the response |
| uapsd_acs | 0 (U-APSD disabled for BSS by default) |
| trig_rnd_alloc | HE: UORA present |
| pkt_ext | HE: the PPE thresholds [nss][RU][PPET8, PPET16], else from the nominal padding, else 7 ("none"); 0 without HE |
| htc_flags | HE: +HTC (0x01), link adaptation 2 (0x04) / 3 (0x06), BSR 0x10, OMI 0x20, BQR 0x40 |
| ack_enabled | HE MAC ACK-enabled aggregation |

Before: MFP from PMF only, mimo from our chains, A-MPDU 3/0 fixed, and
the other fields 0 (pkt_ext 0 means BPSK, not "none").

### MAC_CONFIG (v2)

| Field | iwlwifi (mld-mac.c) |
|---|---|
| nic_not_ack_enabled | 1 (before: 0) |
| he_support | the access point's HE, from the association on (before: our capability, from the ADD) |
| is_assoc, assoc_id | the association; assoc_id always |
| data_policy | COEX_HIGH_PRIORITY_ENABLE (0x20) between association and authorization (CAPA_COEX_HIGH_PRIO); PROTECTED_TWT_SUPPORTED (0x08) with HE and the response's RSNX bit (CAPA_PROTECTED_TWT); no TWT request or broadcast TWT (we advertise neither). Before: 0 |

### LINK_CONFIG

| Field | iwlwifi (link.c, mac-ctxt.c) |
|---|---|
| cck_rates, ofdm_rates | iwl_mvm_ack_rates: the basic rates plus the mandatory ones below the lowest (24, 12, 6 Mbps; 11, 5.5, 2, 1 Mbps), CCK on every band. Before: fixed 0x0F (2.4 GHz only) and 0x15 |
| cck_short_preamble | ERP Barker bit, else the capability bit; 0 before association |
| short_slot | the capability bit, always on 5 GHz; 0 before association (before: always 1) |
| protection_flags | TGG (0x1) for ERP protection; HT and FAT (0x6) for HT operation mode 1 or 3, or 2 above 20 MHz. Before: 0 |
| qos_flags | UPDATE_EDCA with QoS; TGN unless the channel is 20 MHz non-HT (also at the join) |
| ac[4] | the response's WMM parameters (AIFSN at least 2, CW 2^ECW-1, TXOP x 32); QoS defaults with WMM only in the beacon; non-QoS defaults (AIFSN 2, CW 15/1023, or 31 for 802.11b) before association and without WMM. Before: always the QoS defaults |
| dtim_interval | bi x DTIM period, 0 before association |
| htc_trig_based_pkt_ext, frame_time_rts_th | HE operation: default PE duration, TXOP RTS threshold |
| rand_alloc_ecwmin/max | UORA OCW range |
| ul_mu_data_disable | HE MAC OM control UL MU data disable RX |
| trig_based_txf, LINK_FLG_MU_EDCA_CW | the MU EDCA records (BE, BK, VI, VO in the element), when all four are there |

Before, none of the HE fields were sent.

### MAC_PM_POWER_TABLE (v1, the 40-byte iwl_mac_power_cmd_v2)

| Field | iwlwifi (power.c) |
|---|---|
| keep_alive_seconds | max(ceil(3 x DTIM x bi TU), 25) (before: 30) |
| flags | POWER_SAVE_ENA unless power save is off; POWER_MANAGEMENT_ENA once authorized with power save; SKIP_OVER_DTIM in D3 |
| rx/tx_data_timeout | with power management: 100 ms, 10 ms in D3 |
| skip_dtim_periods | in D3: max(1, 900 / (DTIM x bi)) for DTIM below 10 |

Before: the 20-byte v1 structure, flags 0 or 3 at association.

### Other commands

| Command | iwlwifi | Before |
|---|---|---|
| BEACON_FILTER | defaults with filtering on; ba_enable_beacon_abort = power management on; off = an all-zero command | beacon abort always 1 |
| BT_CONFIG | mode NW, modules SYNC2SCO \| HIGH_BAND_RET \| MPLUT (with CAPA_BT_MPLUT) = 0x15 | modules 0 |
| SESSION_PROTECTION | 878 TU (MSEC_TO_TU(900)), repetition 0; removed on the first beacon only while active | 1000 TU, repetition 1, always removed |
| SEC_KEY | flags by cipher (WEP 1, CCMP 2, TKIP 3, GCMP 5; KEY_SIZE for WEP-104 and GCMP-256); MFP for an IGTK or a pairwise key under PMF | CCMP for TKIP and WEP, KEY_SIZE for every 32-byte key (TKIP too), no MFP on a PMF pairwise key |
| PHY_CONTEXT at join | the access point's chandef (width as far as both modes allow) | 20 MHz until association |

Not done or not verified:

- The commands iwlwifi sends that the driver did not, the TX queue
  sizes, the init and scan values: see the next two sections.
- Without the MLD API, rate scaling stays at VHT at most, because
  STA_HE_CTXT is not sent.

## Device commands and notifications

A second audit compared the bring-up, the scan and the connection with
iwlwifi (Linux 7.3: `iwl_mvm_up`, `iwl_run_unified_mvm_ucode`,
`mld-mac80211.c`, `scan.c`, `tx.c`, `time-event.c`, `tt.c`) for firmware
89, value by value. The new values live in pure units the host test
checks: `IntelWireless.DeviceCommands` (encoders),
`IntelWireless.FirmwareEvents` (decoders and iwlwifi's decisions),
`IntelWireless.PowerEnvelope` (the 6 GHz TPE) and
`IntelWireless.QueueSizes`. `WirelessTest.IntelDeviceEvents` and the
layout checks hold the values below.

### Bring-up order (iwl_mvm_up, unified image)

INIT_EXTENDED_CFG (init_flags BIT(IWL_INIT_NVM) = 2), NVM_ACCESS_COMPLETE,
INIT_COMPLETE wait, NVM_GET_INFO, then:

| Step | iwlwifi | Driver |
|---|---|---|
| SHARED_MEM_CFG_CMD (2.00, no payload) | `iwl_get_shared_mem_conf` first, answer kept | added; answer kept in `Device^.SharedMemory` |
| SF_CONFIG | none: API SMART_FIFO_OFFLOAD | none |
| PHY_CONFIGURATION_CMD | none: unified image without SISO diversity | none |
| TX_ANT, BT_CONFIG, SOC_CONFIGURATION, LARI | as before | verified |
| RFH_QUEUE_CONFIG, RSS_CONFIG | none with one RX queue | none (one queue) |
| DQA_ENABLE | only with CAPA_DQA_SUPPORT | not on fw 89 |
| TEMP_REPORTING_THRESHOLDS (4.04) | CT_KILL_BY_FW and TEMP_THS: num_temps 0, all thresholds 0 | added |
| REPLY_THERMAL_MNG_BACKOFF | otherwise: backoff 0 | added (not on fw 89) |
| CTDP | only with CAPA_CTDP_SUPPORT | not on fw 89 |
| LTR_CONFIG | only without CAPA_SET_LTR_GEN2 | not on fw 89 (logged if missing) |
| POWER_TABLE, MCC, SCAN_CFG, PPAG, SAR, GEO, TAS | as before | verified |
| SGOM, UATS | from UEFI variables | not done: no UEFI Wi-Fi tables are read |
| LEDS_CMD (1.48, v2) | `iwl_mvm_leds_sync`: status 1 while the radio is up | added |
| RFI | off unless the BIOS enables it | none |

### Connection

| Moment | iwlwifi | Before |
|---|---|---|
| MAC added (add_interface) | REPLY_BEACON_FILTERING all zero, then after LINK add MAC_PM_POWER_TABLE | nothing |
| link activated (assign_vif_chanctx) | AP_TX_POWER_CONSTRAINTS on 6 GHz (when the AP has a power type), MAC_PM_POWER_TABLE | nothing |
| link deactivated | MAC_PM_POWER_TABLE | nothing |
| BSS_CHANGED_ASSOC (associated) | SYSTEM_STATISTICS on demand (cfg_mask ON_DEMAND = 2, type OPER \| OPER_PART1 = 3), SYSTEM_STATISTICS_END wait up to 500 ms; periodic statistics (cfg 0, 5 s, type 3); then MCAST_FILTER and ECHO, SCAN_CFG again | nothing |
| disassociated | periodic statistics off (cfg DISABLE_NTFY = 1, 0 s, type 0) | nothing |
| the stack's multicast list changes | MCAST_FILTER (port 0, the BSSID, the addresses; pass_all past 256) and ECHO | not passed to the driver |
| TX queues | management TID max(16, 128) = 128; station TID 256, 1024 with HE (allocated at association, as on the first data frame); AP clients the same, the multicast station 16, the AP's management 128; cb_size log2 - 3 | 256 for every queue |

MCAST_FILTER is sent with pass_all until the network layer gives its
list (`TWirelessDriverRoutines.SetMulticastFilter`, forwarded from the
network adapter's routine). The list is copied under a spin lock and the
command goes out from the driver's worker, as the network layer calls
at passive level and must not wait.

**AP_TX_POWER_CONSTRAINTS_CMD** (iwl_txpower_constraints_cmd, 28 bytes):

| Field | Value |
|---|---|
| link_id | the station's link (0) |
| ap_type | the HE operation's 6 GHz REG_INFO: LPI 0 and INDOOR_LPI 3 give LPI (0); SP 1, INDOOR_SP_OLD 4 and INDOOR_SP 8 give SP (1); VLP 2 gives VLP (2); anything else: no command |
| eirp_pwr[5] | per width 20/40/80/160/320: min(local EIRP, regulatory client EIRP) of the default category, 127 when not given |
| psd_pwr[16] | per 20 MHz of the channel: min(local PSD, regulatory client PSD), each first put in the channel's order (`ieee80211_rearrange_tpe_psd`: the N entries of the primary's part, then the K others); a count 0 envelope fills all 16 |

### Notifications acted on

| Notification | iwlwifi | Before |
|---|---|---|
| BA_NOTIF (compressed, new TX API) | each tfd[]: the queue q_num reclaimed up to tfd_index. With the new TX API, frames sent in an A-MPDU get no TX_CMD response, so this is the only reclaim for them | ignored: an aggregating data queue filled up and transmission stopped |
| SESSION_PROTECTION_NOTIF | status 0, or start 0 (ended): connection loss if associated without a DTIM period (no beacon heard); the protection is cleared, so no remove command follows | ignored; the remove command was sent for an ended protection |
| MISSED_BEACONS (v4/v5) | consecutive >= 19 and since the last frame >= 4: connection loss; since the last frame > 8: beacon loss only (no disconnection) | disconnected at 16 since the last frame |
| TLC_MNG_UPDATE_NOTIF | flags bit 0: the rate (rate_n_flags format 2 on fw 89); bit 1: the A-MSDU size (below 2000: none) | ignored; the link's transmit rate is now reported (100 kbit/s units) |
| CT_KILL_NOTIFICATION | the radio reported blocked as by its switch; with the thermal handling in the firmware it unblocks after ct_kill_duration (5 s) | ignored |
| CT_KILL interrupt | only counted by the PCIe layer | the firmware was declared failed |
| DTS_MEASUREMENT (both) | the temperature | ignored; now kept |
| STATISTICS group, SYSTEM_STATISTICS_END | statistics for link selection, debugfs | END waited for; contents not used |

## Scan values (SCAN_REQ_UMAC v17)

Compared with `iwl_mvm_scan_umac_v14_and_above` for a regular scan and
for the 6 GHz part:

| Value | iwlwifi | Before |
|---|---|---|
| channel_params.flags (regular) | ENABLE_CHAN_ORDER 0x20, plus EBS 0x01 \| EBS_ACCURATE 0x02 \| CACHE_ADD 0x04 when the ucode flags have EBS_SUPPORT (bit 25, set on fw 89), the last scan's ebs_status was SUCCESS or INACTIVE (reset at authentication and firmware start) and the interface is not an AP | 0x20 only |
| channel_params.flags (6 GHz part) | cleared, then PSC_NO_FILTER 0x40 when the only SSID is the broadcast one | verified |
| n_aps_override | 10, 2 on the regular part; 0 on the 6 GHz part | verified |
| max_out_of_time[0], suspend_time[0] | scan type WILD (120, 30) when an interface has a channel (joined, associated or AP; an AP always), otherwise UNASSOC (0, 0) | 120/30 only when associated |
| max_out_of_time[1], suspend_time[1] | 0 (the HB type is set only with CDB; fw 89 has none) | 120/30 when associated |
| a regular channel's flags | the SSID bitmap on every channel, no-IR ones included (the firmware keeps to no-IR) | 0 on passive channels |
| the passive 6 GHz scan's channels | only the band (bits 30-31), psd_20 -128 | FORCE_PASSIVE, psd 0 |
| direct_scan order | cfg80211's SSIDs from the last: the broadcast one first, then the named ones backwards | the named ones forwards |
| 6 GHz part general flags, adwell budget | from the request's SSIDs (the broadcast one included: never FORCE_PASSIVE) | from the short SSIDs: FORCE_PASSIVE for a broadcast-only 6 GHz scan |
| 6 GHz non-preferred channels without neighbours | left out whenever the request has an SSID | kept for a broadcast scan (then FORCE_PASSIVE) |
| 6 GHz fragmented limits | only with the FRAGMENTED scan type | used whenever associated |
| 6 GHz unsolicited probe responses | a neighbour's RNR BSS parameter 0x20: UNSOLICITED_PROBE_RES on its channel, smaller limits, its short SSID not probed | not kept |
| 6 GHz psd_20 | the highest PSD the neighbours' RNR gives for the channel, else -128 | always -128 |
| passive 6 GHz scan | a station with a broadcast SSID, at least 4 channels, no 6 GHz channel allowed, and either not associated with 3000 s since the last, or within 60 s of the firmware's start | not associated and 3000 s only |

Values already matching: ooc_priority and scan_priority 6, dwell 10 and
110, adaptive dwell defaults 2/8/10, the budget 100 or 300, periodic
{interval 0, iterations 1}, DONT_TOGGLE_ANT on the 6 GHz part.

Neighbours now carry the RNR's BSS parameters and PSD
(`TNeighborAccessPoint`, the BSS table, `TWirelessScanNeighbor`) and the
short SSID of a known name.

**Not done:**

- iwlwifi's scan type MILD or FRAGMENTED needs the traffic load and low
  latency, which are not measured here: every scan with a channel in use
  is WILD.
- PSC_CHAN_NO_LISTEN needs a request with one named SSID and no
  broadcast one; the stack always adds the broadcast SSID.
- cfg80211 builds the 6 GHz neighbours from co-located APs of the
  reduced neighbour reports only; the driver takes every 6 GHz entry of
  the BSS table.
- The per-channel n_aps flag is for a P2P device's scan, which isn't
  made here.
- The shared-memory answer and the statistics are kept but not used; the
  A-MSDU size from TLC_MNG_UPDATE is kept but frames are not aggregated
  into A-MSDUs.
- A 1024-entry HE queue costs 4 MB of DMA slots (4 KB per entry).
- SGOM and UATS (UEFI tables) are not sent.
