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
- **Notifications the driver ignores.** iwlwifi handles these on
  firmware 89 and the driver doesn't:
  - SESSION_PROTECTION_NOTIF (3.FB, version 3);
  - BA_NOTIF (0.C5, version 5; no TX aggregation);
  - TLC_MNG_UPDATE_NOTIF;
  - STATISTICS;
  - the debug, temperature and CT-kill notifications.
- **WoWLAN rekey offload.** WOWLAN_KEK_KCK_MATERIAL and
  WOWLAN_TSC_RSC_PARAM aren't sent, so a wake-on-WLAN suspend can't follow
  a group rekey.
