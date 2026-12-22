{
  FreePascalOS
  Copyright (C) 2026 Brandon Scott

  This program is free software: you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation, either version 3 of the License, or
  (at your option) any later version.

  This program is distributed in the hope that it will be useful,
  but WITHOUT ANY WARRANTY; without even the implied warranty of
  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
  GNU General Public License for more details.

  You should have received a copy of the GNU General Public License
  along with this program.  If not, see <https://www.gnu.org/licenses/>.
}

{
  One layout check for each command the Intel driver sends and each
  notification or answer it reads, at the version firmware 89 (the
  AX210's iwlwifi-ty-a0-gf-a0-89.ucode, MLD API) lists: the encoder's
  length against the size iwlwifi's headers give that version, and the
  fields the driver fills or reads against the offsets in them
  (WirelessTest.IntelLayouts.inc, from make-iwlwifi-layouts.py). The audit
  table (WirelessTest.IntelCommandAudit) names one of these for every
  command id; WirelessTest.IntelLayouts and WirelessTest.IntelAccessPoint
  look at the same commands field by field.
}
unit WirelessTest.IntelCommandLayouts;

{$mode objfpc}{$H+}

interface

procedure CheckInitExtendedConfig;
procedure CheckZeroLongCommands;
procedure CheckTxAntenna;
procedure CheckBtConfig;
procedure CheckSocConfiguration;
procedure CheckDevicePower;
procedure CheckMccUpdate;
procedure CheckScanConfig;
procedure CheckScanRequest;
procedure CheckScanAbort;
procedure CheckPhyContext;
procedure CheckRlcConfig;
procedure CheckMacConfig;
procedure CheckLinkConfig;
procedure CheckStaConfig;
procedure CheckStaRemove;
procedure CheckSessionProtection;
procedure CheckAuxStation;
procedure CheckRemainOnChannel;
procedure CheckQueueConfig;
procedure CheckTlcConfig;
procedure CheckSecurityKey;
procedure CheckTransmitPathFlush;
procedure CheckBaid;
procedure CheckMacPower;
procedure CheckBeaconFiltering;
procedure CheckBeaconTemplate;
procedure CheckTransmit;
procedure CheckPlatformPower;
procedure CheckWakeOnWireless;
procedure CheckLegacyStation;
procedure CheckDeviceCommands;
procedure CheckEcho;
{ Notifications and answers. }
procedure CheckAlive;
procedure CheckNoPayload;
procedure CheckCommandError;
procedure CheckReceiveDescriptor;
procedure CheckTransmitResponse;
procedure CheckScanNotifications;
procedure CheckMissedBeacons;
procedure CheckRegulatoryNotification;
procedure CheckFrameRelease;
procedure CheckRemainOnChannelNotification;
procedure CheckWakeInformation;
procedure CheckNvmAnswer;
procedure CheckMccAnswer;
procedure CheckQueueAnswer;
procedure CheckTransmitPathFlushAnswer;
procedure CheckSharedMemoryAnswer;
procedure CheckFirmwareEvents;
procedure CheckStatisticsEnd;

implementation

uses
  SysUtils,
  TestChecks,
  Wireless.Definitions,
  Wireless.Adapters,
  IntelWireless.Commands,
  IntelWireless.LegacyCommands,
  IntelWireless.AccessPointCommands,
  IntelWireless.PowerTables,
  IntelWireless.Notifications,
  IntelWireless.FirmwareEvents,
  IntelWireless.DeviceCommands,
  IntelWireless.ScanStatistics,
  IntelWireless.Alive,
  IntelWireless.Nvm,
  WirelessTest.Firmware;

{$i WirelessTest.IntelLayouts.inc}

var
  Buffer: TCommandBuffer;

const
  Address: array[0..5] of Byte = ($02, $11, $22, $33, $44, $55);

procedure Size(Actual, Expected: Integer; const Name: string);
begin
  Check(Actual = Expected, Format('%s: %d bytes as iwlwifi''s struct (got %d)', [Name, Expected, Actual]));
end;

procedure Long(Offset: Integer; Expected: LongWord; const Name: string);
begin
  Check(GetLong(@Buffer[0], Offset) = Expected, Format('%s at %d', [Name, Offset]));
end;

procedure Fill(Value: Byte);
begin
  FillChar(Buffer, SizeOf(Buffer), Value);
end;

{ --- Commands ------------------------------------------------------------- }

procedure CheckInitExtendedConfig;
begin
  Size(EncodeInitExtendedConfig(@Buffer[0]), IwlSize_iwl_init_extended_cfg_cmd, 'INIT_EXTENDED_CFG_CMD');
end;

procedure CheckZeroLongCommands;
begin
  { NVM_ACCESS_COMPLETE, NVM_GET_INFO and DQA_ENABLE_CMD (cmd_queue 0). }
  Fill($EE);
  Size(EncodeZeroLong(@Buffer[0]), IwlSize_iwl_nvm_access_complete_cmd, 'NVM_ACCESS_COMPLETE');
  Size(EncodeZeroLong(@Buffer[0]), IwlSize_iwl_nvm_get_info, 'NVM_GET_INFO');
  Size(EncodeZeroLong(@Buffer[0]), IwlSize_iwl_dqa_enable_cmd, 'DQA_ENABLE_CMD');
  Long(IwlAt_iwl_dqa_enable_cmd_cmd_queue, 0, 'DQA_ENABLE cmd_queue');
end;

procedure CheckTxAntenna;
begin
  Size(EncodeTxAntennaConfiguration(@Buffer[0], 3), IwlSize_iwl_tx_ant_cfg_cmd, 'TX_ANT_CONFIGURATION_CMD');
  Long(IwlAt_iwl_tx_ant_cfg_cmd_valid, 3, 'TX_ANT valid');
end;

procedure CheckBtConfig;
begin
  Size(EncodeBtConfig(@Buffer[0], True), IwlSize_iwl_bt_coex_cmd, 'BT_CONFIG (v6)');
  Long(IwlAt_iwl_bt_coex_cmd_mode, 1, 'BT_CONFIG mode BT_COEX_NW');
  { iwl_mvm_send_bt_init_conf: SYNC2SCO | HIGH_BAND_RET, MPLUT with its capability. }
  Long(IwlAt_iwl_bt_coex_cmd_enabled_modules, $15, 'BT_CONFIG enabled_modules with MPLUT');
  EncodeBtConfig(@Buffer[0], False);
  Long(IwlAt_iwl_bt_coex_cmd_enabled_modules, $14, 'BT_CONFIG enabled_modules without MPLUT');
end;

procedure CheckSocConfiguration;
begin
  Size(EncodeSocConfiguration(@Buffer[0], True, True, 0, 2500), IwlSize_iwl_soc_configuration_cmd,
    'SOC_CONFIGURATION_CMD');
  Long(IwlAt_iwl_soc_configuration_cmd_flags, 3, 'SOC flags: discrete, low latency');
  Long(IwlAt_iwl_soc_configuration_cmd_latency, 2500, 'SOC latency');
end;

procedure CheckDevicePower;
begin
  Size(EncodeDevicePower(@Buffer[0], True), IwlSize_iwl_device_power_cmd, 'POWER_TABLE_CMD (v7)');
end;

procedure CheckMccUpdate;
begin
  Size(EncodeMccUpdate(@Buffer[0], 'U', 'S', MccSourceBios), IwlSize_iwl_mcc_update_cmd, 'MCC_UPDATE_CMD');
  Check(GetWord(@Buffer[0], IwlAt_iwl_mcc_update_cmd_mcc) = $5553, 'MCC_UPDATE mcc');
  Check(Buffer[IwlAt_iwl_mcc_update_cmd_source_id] = MccSourceBios, 'MCC_UPDATE source_id');
end;

procedure CheckScanConfig;
begin
  Size(EncodeScanConfig(@Buffer[0], 3, 3), IwlSize_iwl_scan_config, 'SCAN_CFG_CMD (v5)');
  Long(IwlAt_iwl_scan_config_rx_chains, 3, 'SCAN_CFG rx_chains');
end;

procedure CheckScanRequest;
var
  Scan: ^TScanParameters;
begin
  New(Scan);
  FillChar(Scan^, SizeOf(Scan^), 0);
  Scan^.Uid := 5;
  Scan^.ChannelCount := 1;
  Scan^.Channels[0].Channel := 1;
  Scan^.Channels[0].Band := PhyBand24;
  Size(EncodeScanRequest(@Buffer[0], Scan^), IwlSize_iwl_scan_req_umac_v17, 'SCAN_REQ_UMAC v17');
  Long(IwlAt_iwl_scan_req_umac_v17_uid, 5, 'SCAN_REQ uid');
  Dispose(Scan);
end;

procedure CheckScanAbort;
begin
  Fill($EE);
  Size(EncodeScanAbort(@Buffer[0], 9), IwlSize_iwl_umac_scan_abort, 'SCAN_ABORT_UMAC');
  Long(IwlAt_iwl_umac_scan_abort_uid, 9, 'SCAN_ABORT uid');
  Long(IwlAt_iwl_umac_scan_abort_flags, 0, 'SCAN_ABORT flags');
end;

procedure CheckPhyContext;
begin
  Size(EncodePhyContext(@Buffer[0], ActionAdd, 36, PhyBand5, 0, 0), IwlSize_iwl_phy_context_cmd, 'PHY_CONTEXT_CMD v4');
  Long(IwlAt_iwl_phy_context_cmd_action, ActionAdd, 'PHY_CONTEXT action');
  Long(IwlAt_iwl_phy_context_cmd_ci + IwlAt_iwl_fw_channel_info_channel, 36, 'PHY_CONTEXT ci.channel');
end;

procedure CheckRlcConfig;
begin
  Fill($EE);
  Size(EncodeRlcConfig(@Buffer[0], 0, 3), IwlSize_iwl_rlc_config_cmd, 'RLC_CONFIG_CMD v2');
  Check(Buffer[IwlAt_iwl_rlc_config_cmd_rlc_rx_chain_info] <> 0, 'RLC_CONFIG rlc.rx_chain_info');
  Check((Buffer[IwlAt_iwl_rlc_config_cmd_sad] = 0) and (Buffer[IwlAt_iwl_rlc_config_cmd_flags] = 0) and
    (Buffer[IwlSize_iwl_rlc_config_cmd - 1] = 0), 'RLC_CONFIG: no antenna diversity, the rest cleared');
  Check(not RlcConfigWanted(0) and not RlcConfigWanted(1) and RlcConfigWanted(2) and not RlcConfigWanted(3),
    'RLC_CONFIG is sent at version 2 only (from 3 the firmware chooses the chains)');
end;

procedure CheckMacConfig;
begin
  Size(EncodeMacConfig(@Buffer[0], ActionAdd, Address, False, 0, True, True, 0), IwlSize_iwl_mac_config_cmd_v3,
    'MAC_CONFIG_CMD v2 (iwl_mac_config_cmd_v3)');
  Size(EncodeMacConfigTyped(@Buffer[0], 0, ActionAdd, MacTypeGroupOwner, Address, AccessPointFilterFlags, False,
    True, False, 0, False), IwlSize_iwl_mac_config_cmd_v3, 'MAC_CONFIG_CMD for an access point');
  Long(IwlAt_iwl_mac_config_cmd_v3_mac_type, MacTypeGroupOwner, 'MAC_CONFIG mac_type');
end;

procedure CheckLinkConfig;
var
  Link: TLinkParameters;
begin
  FillChar(Link, SizeOf(Link), 0);
  Link.Action := ActionAdd;
  Size(EncodeLinkConfig(@Buffer[0], Link), IwlSize_iwl_link_config_cmd, 'LINK_CONFIG_CMD v2');
  Long(IwlAt_iwl_link_config_cmd_action, ActionAdd, 'LINK_CONFIG action');
end;

procedure CheckStaConfig;
begin
  Size(EncodeStaConfig(@Buffer[0], Address, SampleStation(1)), IwlSize_iwl_sta_cfg_cmd_v1, 'STA_CONFIG_CMD v1');
  Size(EncodeStaConfigTyped(@Buffer[0], 2, 0, Address, StationTypePeer, 3, False, False), IwlSize_iwl_sta_cfg_cmd_v1,
    'STA_CONFIG_CMD for a client of the access point');
  Long(IwlAt_iwl_sta_cfg_cmd_v1_sta_id, 2, 'STA_CONFIG sta_id');
end;

procedure CheckStaRemove;
begin
  Size(EncodeStaRemove(@Buffer[0], 4), IwlSize_iwl_remove_sta_cmd, 'STA_REMOVE_CMD');
  Long(IwlAt_iwl_remove_sta_cmd_sta_id, 4, 'STA_REMOVE sta_id');
end;

procedure CheckSessionProtection;
begin
  Size(EncodeSessionProtection(@Buffer[0], ActionAdd, 900), IwlSize_iwl_session_prot_cmd, 'SESSION_PROTECTION_CMD');
  Long(IwlAt_iwl_session_prot_cmd_duration_tu, 900, 'SESSION_PROTECTION duration_tu');
  { iwl_mvm_cancel_session_protection: the link, REMOVE, the ASSOC
    configuration, no duration. }
  Fill($EE);
  Size(EncodeSessionProtection(@Buffer[0], ActionRemove, 0), IwlSize_iwl_session_prot_cmd,
    'SESSION_PROTECTION_CMD remove');
  Long(IwlAt_iwl_session_prot_cmd_id_and_color, OurLinkId, 'SESSION_PROTECTION remove id_and_color (the link)');
  Long(IwlAt_iwl_session_prot_cmd_action, IwlValue_FW_CTXT_ACTION_REMOVE, 'SESSION_PROTECTION remove action');
  Long(IwlAt_iwl_session_prot_cmd_conf_id, IwlValue_SESSION_PROTECT_CONF_ASSOC, 'SESSION_PROTECTION remove conf_id');
  Long(IwlAt_iwl_session_prot_cmd_duration_tu, 0, 'SESSION_PROTECTION remove duration_tu');
  Long(IwlAt_iwl_session_prot_cmd_repetition_count, 0, 'SESSION_PROTECTION remove repetition_count');
  Long(IwlAt_iwl_session_prot_cmd_interval, 0, 'SESSION_PROTECTION remove interval');
end;

procedure CheckAuxStation;
begin
  Size(EncodeAuxStation(@Buffer[0], 3, 0), IwlSize_iwl_aux_sta_cmd, 'AUX_STA_CMD');
  Long(IwlAt_iwl_aux_sta_cmd_sta_id, 3, 'AUX_STA sta_id');
end;

procedure CheckRemainOnChannel;
begin
  { Firmware 89 lists ROC_CMD version 3: iwlwifi sends the v5 struct
    below version 6. }
  Size(EncodeRemainOnChannel(@Buffer[0], 3, ActionAdd, RocActivityP2pDiscovery, 3, 6, PhyBand24, Address, 50,
    RocMinimumDelayTu), IwlSize_iwl_roc_req_v5, 'ROC_CMD v3 (iwl_roc_req_v5)');
  Size(EncodeRemainOnChannel(@Buffer[0], 6, ActionAdd, RocActivityP2pDiscovery, 3, 6, PhyBand24, Address, 50,
    RocMinimumDelayTu), IwlSize_iwl_roc_req, 'ROC_CMD v6');
  Long(IwlAt_iwl_roc_req_v5_duration, 50, 'ROC duration');
end;

procedure CheckQueueConfig;
begin
  Size(EncodeQueueAdd(@Buffer[0], 1, 0, 5, $1000, $2000), IwlSize_iwl_scd_queue_cfg_cmd, 'SCD_QUEUE_CONFIG_CMD add');
  Size(EncodeQueueRemove(@Buffer[0], 1, 7), IwlSize_iwl_scd_queue_cfg_cmd, 'SCD_QUEUE_CONFIG_CMD remove');
  Long(IwlAt_iwl_scd_queue_cfg_cmd_u_remove_sta_mask, 1, 'SCD_QUEUE_CONFIG remove.sta_mask');
  Long(IwlAt_iwl_scd_queue_cfg_cmd_u_remove_tid, 7, 'SCD_QUEUE_CONFIG remove.tid');
  Long(IwlAt_iwl_scd_queue_cfg_cmd_operation, IwlValue_IWL_SCD_QUEUE_REMOVE, 'SCD_QUEUE_CONFIG remove operation');
end;

procedure CheckTlcConfig;
var
  Tlc: TTlcValues;
begin
  Tlc := SampleTlc;
  Tlc.Mode := TlcModeHt;
  Tlc.MaximumWidth := TlcWidth20;
  Tlc.HtRates[0, 0] := $FF;
  Tlc.HtRates[1, 0] := $FF;
  Size(EncodeTlcConfig(@Buffer[0], 0, Tlc), IwlSize_iwl_tlc_config_cmd_v4,
    'TLC_MNG_CONFIG_CMD v4');
  Check(GetWord(@Buffer[0], IwlAt_iwl_tlc_config_cmd_v4_max_mpdu_len) = 3895, 'TLC max_mpdu_len');
  Size(EncodeTlcConfigV3(@Buffer[0], 3, 1, Tlc),
    IwlSize_iwl_tlc_config_cmd_v3, 'TLC_MNG_CONFIG_CMD v3');
  Check((Buffer[IwlAt_iwl_tlc_config_cmd_v3_sta_id] = 1) and (Buffer[IwlAt_iwl_tlc_config_cmd_v3_mode] = TlcModeHt) and
    (GetWord(@Buffer[0], IwlAt_iwl_tlc_config_cmd_v3_ht_rates) = $FF) and
    (GetWord(@Buffer[0], IwlAt_iwl_tlc_config_cmd_v3_max_mpdu_len) = 3895), 'TLC v3 sta_id, mode, ht_rates, max_mpdu_len');
  Size(EncodeTlcConfigV3(@Buffer[0], 2, 1, Tlc),
    IwlAt_iwl_tlc_config_cmd_v3_max_tx_op, 'TLC_MNG_CONFIG_CMD before v3 (without max_tx_op)');
end;

procedure CheckSecurityKey;
var
  Key: array[0..15] of Byte;
begin
  FillChar(Key, SizeOf(Key), 1);
  Size(EncodeSecurityKey(@Buffer[0], 1, 0, 4, False, @Key[0], 16, 0), IwlSize_iwl_sec_key_cmd, 'SEC_KEY_CMD');
  Long(IwlAt_iwl_sec_key_cmd_u_add_sta_mask, 1, 'SEC_KEY add.sta_mask');
  { __iwl_mvm_sec_key_del: REMOVE, sta_mask, key_id, key_flags; the
    whole command. The flags are the add's (iwl_mvm_get_sec_flags). }
  Fill($EE);
  Size(EncodeSecurityKeyRemove(@Buffer[0], 1, 2, SecurityKeyFlags(4, 2, True, 16, False)), IwlSize_iwl_sec_key_cmd,
    'SEC_KEY_CMD remove');
  Long(0, IwlValue_FW_CTXT_ACTION_REMOVE, 'SEC_KEY remove action');
  Long(IwlAt_iwl_sec_key_cmd_u_remove_sta_mask, 1, 'SEC_KEY remove.sta_mask');
  Long(IwlAt_iwl_sec_key_cmd_u_remove_key_id, 2, 'SEC_KEY remove.key_id');
  Long(IwlAt_iwl_sec_key_cmd_u_remove_key_flags, IwlValue_IWL_SEC_KEY_FLAG_CIPHER_CCMP or
    IwlValue_IWL_SEC_KEY_FLAG_MCAST_KEY, 'SEC_KEY remove.key_flags (a CCMP group key)');
  Long(16, 0, 'SEC_KEY remove: nothing past key_flags');
  Check(SecurityKeyFlags(4, 0, False, 16, True) = IwlValue_IWL_SEC_KEY_FLAG_CIPHER_CCMP or IwlValue_IWL_SEC_KEY_FLAG_MFP,
    'SEC_KEY flags: a pairwise CCMP key under PMF');
  Check(SecurityKeyFlags(6, 4, True, 16, False) = IwlValue_IWL_SEC_KEY_FLAG_CIPHER_CCMP or
    IwlValue_IWL_SEC_KEY_FLAG_MCAST_KEY or IwlValue_IWL_SEC_KEY_FLAG_MFP, 'SEC_KEY flags: the IGTK (BIP-CMAC, index 4)');
  Check(SecurityKeyFlags(11, 5, True, 16, False) = IwlValue_IWL_SEC_KEY_FLAG_CIPHER_GCMP or
    IwlValue_IWL_SEC_KEY_FLAG_MCAST_KEY or IwlValue_IWL_SEC_KEY_FLAG_MFP, 'SEC_KEY flags: the IGTK (BIP-GMAC, index 5)');
  { mld-key.c:66: MFP goes by the key index; a BIGTK (6, 7) has none. }
  Check(SecurityKeyFlags(6, 6, True, 16, False) = IwlValue_IWL_SEC_KEY_FLAG_CIPHER_CCMP or
    IwlValue_IWL_SEC_KEY_FLAG_MCAST_KEY, 'SEC_KEY flags: the BIGTK (BIP-CMAC, index 6) without MFP');
  { A group key of a PMF connection: no MFP (only "sta->mfp && pairwise"). }
  Check(SecurityKeyFlags(4, 1, True, 16, True) = IwlValue_IWL_SEC_KEY_FLAG_CIPHER_CCMP or
    IwlValue_IWL_SEC_KEY_FLAG_MCAST_KEY, 'SEC_KEY flags: a GTK under PMF without MFP');
end;

{ iwl_mvm_flush_sta_tids: the station, every TID (0xffff). }
procedure CheckTransmitPathFlush;
begin
  Fill($EE);
  Size(EncodeTransmitPathFlush(@Buffer[0], 0, $FFFF), IwlSize_iwl_tx_path_flush_cmd, 'TXPATH_FLUSH');
  Long(IwlAt_iwl_tx_path_flush_cmd_sta_id, 0, 'TXPATH_FLUSH sta_id');
  Check(GetWord(@Buffer[0], IwlAt_iwl_tx_path_flush_cmd_tid_mask) = $FFFF, 'TXPATH_FLUSH tid_mask');
  Check(GetWord(@Buffer[0], IwlAt_iwl_tx_path_flush_cmd_reserved) = 0, 'TXPATH_FLUSH reserved');
end;

procedure CheckBaid;
begin
  Size(EncodeBaidAllocate(@Buffer[0], 1, 5, 100, 64), IwlSize_iwl_rx_baid_cfg_cmd, 'RX_BAID_ALLOCATION_CONFIG_CMD');
  Size(EncodeBaidRemove(@Buffer[0], 2, 1, 5, 9), IwlSize_iwl_rx_baid_cfg_cmd, 'RX_BAID_ALLOCATION remove (v2)');
  Long(IwlAt_iwl_rx_baid_cfg_cmd_remove_sta_id_mask, 1, 'BAID remove.sta_id_mask');
  Long(IwlAt_iwl_rx_baid_cfg_cmd_remove_tid, 5, 'BAID remove.tid');
  EncodeBaidRemove(@Buffer[0], 1, 1, 5, 9);
  Long(IwlAt_iwl_rx_baid_cfg_cmd_remove_v1_baid, 9, 'BAID remove_v1.baid');
end;

procedure CheckMacPower;
begin
  { MAC_PM_POWER_TABLE v1 is iwl_mac_power_cmd_v2 (mvm/power.c). }
  Size(EncodeMacPower(@Buffer[0], SamplePower), IwlSize_iwl_mac_power_cmd_v2, 'MAC_PM_POWER_TABLE');
  Check(GetWord(@Buffer[0], IwlAt_iwl_mac_power_cmd_v2_keep_alive_seconds) = 30, 'MAC_PM keep_alive_seconds');
  Check(GetLong(@Buffer[0], IwlAt_iwl_mac_power_cmd_v2_tx_data_timeout) = 100000, 'MAC_PM tx_data_timeout');
end;

procedure CheckBeaconFiltering;
begin
  Size(EncodeBeaconFiltering(@Buffer[0], True, False), IwlSize_iwl_beacon_filter_cmd, 'REPLY_BEACON_FILTERING_CMD');
  Long(IwlAt_iwl_beacon_filter_cmd_ba_enable_beacon_abort, 0, 'BEACON_FILTERING abort off without power management');
  Size(EncodeBeaconFiltering(@Buffer[0], False, False), IwlSize_iwl_beacon_filter_cmd, 'BEACON_FILTERING disabled');
  Long(IwlAt_iwl_beacon_filter_cmd_bf_energy_delta, 0, 'BEACON_FILTERING disabled is all zero (iwl_mvm_disable_beacon_filter)');
end;

procedure CheckBeaconTemplate;
var
  Beacon: array[0..63] of Byte;
begin
  FillChar(Beacon, SizeOf(Beacon), 0);
  Beacon[0] := $80;
  { Firmware 89 lists BEACON_TEMPLATE_CMD version 13. }
  Size(EncodeBeaconTemplate(@Buffer[0], SizeOf(Buffer), @Beacon[0], 36, 13, 0, True), IwlSize_iwl_mac_beacon_cmd + 36,
    'BEACON_TEMPLATE_CMD v13 with a 36-byte beacon');
  Check(GetWord(@Buffer[0], IwlAt_iwl_mac_beacon_cmd_byte_cnt) = 36, 'BEACON_TEMPLATE byte_cnt');
end;

procedure CheckTransmit;
var
  Frame: array[0..63] of Byte;
  Index: Integer;
begin
  for Index := 0 to High(Frame) do
    Frame[Index] := Index;
  Fill($EE);
  { A QoS data header (26 bytes) is padded to 28. }
  Size(EncodeTransmitCommand(@Buffer[0], @Frame[0], 64, 26, $0004, $4000), IwlSize_iwl_tx_cmd + 28,
    'TX_CMD v10 with a 26-byte header and its pad');
  Check(GetWord(@Buffer[0], IwlAt_iwl_tx_cmd_len) = 64, 'TX_CMD len');
  Check(GetWord(@Buffer[0], IwlAt_iwl_tx_cmd_flags) = $0004, 'TX_CMD flags');
  Long(IwlAt_iwl_tx_cmd_offload_assist, (13 shl 8) or (1 shl 13), 'TX_CMD offload_assist: 13 words, the pad bit');
  Long(IwlAt_iwl_tx_cmd_rate_n_flags, $4000, 'TX_CMD rate_n_flags');
  Check((Buffer[IwlAt_iwl_tx_cmd_hdr] = 0) and (Buffer[IwlAt_iwl_tx_cmd_hdr + 25] = 25) and
    (Buffer[IwlAt_iwl_tx_cmd_hdr + 26] = 0), 'TX_CMD: the header after the command, then the pad');
end;

procedure CheckPlatformPower;
var
  Tables: TPowerTables;
  Versions: TPowerCommandVersions;
begin
  { What firmware 89 lists (IntelWireless.PlatformPower reads the same
    from the image): REDUCE_TX_POWER 8, GEO 5, PPAG 5, TAS 4, LARI 8. }
  FillChar(Versions, SizeOf(Versions), 0);
  Versions.ReduceTxPower := 8;
  Versions.Geo := 5;
  Versions.Ppag := 5;
  Versions.Tas := 4;
  Versions.Lari := 8;
  Versions.ApiReduceTxPower := True;
  Versions.ApiSarTableVersion := True;
  Versions.CapabilitySetPpag := True;
  Versions.CapabilityTasConfig := True;
  ClearPowerTables(Tables);
  Tables.SarProfiles[0].Enabled := True;
  Tables.HasWrds := True;
  Size(EncodeReduceTxPower(@Buffer[0], Versions, Tables, 1, 1), IwlSize_iwl_dev_tx_power_cmd_v3_v8_common +
    IwlSize_iwl_dev_tx_power_cmd_v3_v8_per_band + IwlSize_iwl_dev_tx_power_cmd_v3_v8_v8, 'REDUCE_TX_POWER_CMD v8');
  Tables.GeoEnabled := True;
  Tables.GeoProfileTotal := 3;
  Size(EncodeGeoProfiles(@Buffer[0], Versions, Tables), IwlSize_iwl_geo_tx_power_profiles_cmd_v5,
    'PER_CHAIN_LIMIT_OFFSET_CMD v5');
  Tables.PpagPresent := True;
  Tables.PpagFlags := 1;
  Size(EncodePpag(@Buffer[0], Versions, Tables, True), IwlSize_iwl_ppag_table_cmd_v5, 'PER_PLATFORM_ANT_GAIN_CMD v5');
  Tables.TasPresent := True;
  Tables.TasEnabled := True;
  Tables.TasRevision := 1;
  Size(EncodeTas(@Buffer[0], Versions, Tables, True), IwlSize_iwl_tas_config_cmd_v2_v4_common +
    IwlSize_iwl_tas_config_cmd_v2_v4_v4, 'TAS_CONFIG v4 (the common part and v4)');
  StoreDsmValue(Tables, DsmDisableSrd, 1);
  Size(EncodeLari(@Buffer[0], Versions, Tables), IwlSize_iwl_lari_config_change_cmd_v8, 'LARI_CONFIG_CHANGE v8');
  Versions.Lari := 12;
  Size(EncodeLari(@Buffer[0], Versions, Tables), IwlAt_iwl_lari_config_change_cmd_oem_11bn_allow_bitmap,
    'LARI_CONFIG_CHANGE v12 (up to oem_11bn_allow_bitmap)');
end;

procedure CheckWakeOnWireless;
begin
  Size(EncodeWowlanConfiguration(@Buffer[0], 1, 0, True), IwlSize_iwl_wowlan_config_cmd_v6, 'WOWLAN_CONFIGURATION v6');
  Size(EncodeD3Configuration(@Buffer[0], 1000), IwlSize_iwl_d3_manager_config, 'D3_CONFIG_CMD');
  Long(IwlAt_iwl_d3_manager_config_min_sleep_time, 1000, 'D3 min_sleep_time');
end;

procedure CheckLegacyStation;
var
  Mac: TLegacyMacParameters;
  Station: TLegacyStationParameters;
  Key: array[0..15] of Byte;
  Pn: array[0..5] of Byte;
begin
  { The path for firmware without the MLD API (not taken on firmware 89). }
  FillChar(Mac, SizeOf(Mac), 0);
  FillChar(Station, SizeOf(Station), 0);
  FillChar(Key, SizeOf(Key), 1);
  FillChar(Pn, SizeOf(Pn), 0);
  Size(EncodeMacContext(@Buffer[0], Mac), IwlSize_iwl_mac_ctx_cmd, 'MAC_CONTEXT_CMD');
  Size(EncodeBinding(@Buffer[0], ActionAdd, 0, 0), IwlSize_iwl_binding_cmd, 'BINDING_CONTEXT_CMD');
  Size(EncodeAddStation(@Buffer[0], Station), IwlSize_iwl_mvm_add_sta_cmd, 'ADD_STA');
  Size(EncodeAddStationKey(@Buffer[0], 2, 0, 0, 1, 4, False, @Key[0], 16, Pn), IwlSize_iwl_mvm_add_sta_key_cmd,
    'ADD_STA_KEY v2');
  Size(EncodeRemoveStation(@Buffer[0], 1), IwlSize_iwl_mvm_rm_sta_cmd, 'REMOVE_STA');
  Size(EncodeTxQueueConfig(@Buffer[0], 0, 0, 5, $1000, $2000), IwlSize_iwl_tx_queue_cfg_cmd, 'SCD_QUEUE_CFG');
  Size(EncodePhyContextV1(@Buffer[0], ActionAdd, 36, PhyBand5, 0, 0, 3, 3), IwlSize_iwl_phy_context_cmd_v1,
    'PHY_CONTEXT_CMD v1-3');
end;

{ --- Notifications and answers -------------------------------------------- }

procedure CheckAlive;
var
  Notification: array[0..IwlSize_iwl_alive_ntf_v7 - 1] of Byte;
  Info: TAliveInfo;
begin
  { Firmware 89's ALIVE is notification version 6: iwl_alive_ntf_v7. }
  FillChar(Notification, SizeOf(Notification), 0);
  PutLong(@Notification[0], IwlAt_iwl_alive_ntf_lmac_data_0_dbg_ptrs_error_event_table_ptr, $00406A00);
  PutLong(@Notification[0], IwlAt_iwl_alive_ntf_umac_data_dbg_ptrs_error_info_addr, $0012C000);
  Check(DecodeAlive(@Notification[0], SizeOf(Notification), Info) and (Info.LmacErrorTable = $00406A00) and
    (Info.UmacErrorTable = $0012C000), 'UCODE_ALIVE_NTFY v6: the LMAC and UMAC error tables');
end;

procedure CheckNoPayload;
begin
  { INIT_COMPLETE_NOTIF and PNVM_INIT_COMPLETE_NTFY are only waited for. }
  Check(True, 'INIT_COMPLETE_NOTIF, PNVM_INIT_COMPLETE_NTFY: nothing read');
end;

procedure CheckCommandError;
var
  Error: TCommandError;
begin
  Fill(0);
  PutLong(@Buffer[0], IwlAt_iwl_error_resp_error_type, $1234);
  Buffer[IwlAt_iwl_error_resp_cmd_id] := $0D;
  PutWord(@Buffer[0], IwlAt_iwl_error_resp_bad_cmd_seq_num, $0102);
  Check(DecodeCommandError(@Buffer[0], IwlSize_iwl_error_resp, Error) and (Error.ErrorType = $1234) and
    (Error.Command = $0D) and (Error.Sequence = $0102), 'REPLY_ERROR: error_type, cmd_id, bad_cmd_seq_num');
end;

procedure CheckReceiveDescriptor;
begin
  { IntelWireless.Receive reads the descriptor at these offsets (64
    bytes on the AX210, iwl_rx_mpdu_desc with its v3 tail). }
  Check((IwlSize_iwl_rx_mpdu_desc = 64) and (IwlAt_iwl_rx_mpdu_desc_mpdu_len = 0) and
    (IwlAt_iwl_rx_mpdu_desc_mac_flags2 = 3) and (IwlAt_iwl_rx_mpdu_desc_mac_phy_band = 7) and
    (IwlAt_iwl_rx_mpdu_desc_status = 12) and (IwlAt_iwl_rx_mpdu_desc_reorder_data = 16) and
    (IwlAt_iwl_rx_mpdu_desc_v3_channel = 42), 'REPLY_RX_MPDU_CMD: the descriptor the receive path reads');
end;

procedure CheckTransmitResponse;
var
  Response: TTransmitResponse;
begin
  Fill(0);
  Buffer[IwlAt_iwl_tx_resp_frame_count] := 1;
  PutLong(@Buffer[0], IwlAt_iwl_tx_resp_initial_rate, $4000);
  PutWord(@Buffer[0], IwlAt_iwl_tx_resp_tx_queue, 9);
  PutWord(@Buffer[0], IwlAt_iwl_tx_resp_status, $0001);
  PutLong(@Buffer[0], IwlAt_iwl_tx_resp_status + 4, $00011234);
  Check(DecodeTransmitResponse(@Buffer[0], IwlSize_iwl_tx_resp + 4, Response) and (Response.Queue = 9) and
    (Response.Status = 1) and (Response.InitialRate = $4000) and (Response.Ssn = $1234),
    'TX_CMD response (v7): frame_count, initial_rate, tx_queue, status, the SSN after the statuses');
  Check(not DecodeTransmitResponse(@Buffer[0], IwlSize_iwl_tx_resp, Response), 'TX response without its SSN');
end;

procedure CheckScanNotifications;
var
  Complete: TScanComplete;
  Iteration: TScanIteration;
begin
  Fill(0);
  Buffer[IwlAt_iwl_umac_scan_complete_status] := 1;
  PutLong(@Buffer[0], IwlAt_iwl_umac_scan_complete_uid, 4);
  Check(DecodeScanComplete(@Buffer[0], IwlSize_iwl_umac_scan_complete, Complete) and (Complete.Uid = 4) and
    (Complete.Status = 1), 'SCAN_COMPLETE_UMAC: uid, status');
  Fill(0);
  Buffer[IwlAt_iwl_umac_scan_iter_complete_notif_scanned_channels] := 3;
  Check(DecodeScanIteration(@Buffer[0], IwlSize_iwl_umac_scan_iter_complete_notif, Iteration) and
    (Iteration.ScannedChannels = 3), 'SCAN_ITERATION_COMPLETE_UMAC: scanned_channels');
  Check(IwlAt_iwl_umac_scan_start_uid = 0, 'SCAN_START_NOTIFICATION_UMAC: uid at 0 (logged)');
end;

procedure CheckMissedBeacons;
var
  Missed: TMissedBeacons;
begin
  Fill(0);
  PutLong(@Buffer[0], IwlAt_iwl_missed_beacons_notif_v4_consec_missed_beacons_since_last_rx, 17);
  PutLong(@Buffer[0], IwlAt_iwl_missed_beacons_notif_v4_consec_missed_beacons, 23);
  Check(DecodeMissedBeacons(@Buffer[0], IwlSize_iwl_missed_beacons_notif_v4, Missed) and
    (Missed.SinceLastReceived = 17) and (Missed.Consecutive = 23),
    'MISSED_BEACONS_NOTIFICATION v4: consec_missed_beacons_since_last_rx, consec_missed_beacons');
  Check(IwlAt_iwl_missed_beacons_notif_consec_missed_beacons_since_last_rx =
    IwlAt_iwl_missed_beacons_notif_v4_consec_missed_beacons_since_last_rx,
    'MISSED_BEACONS_NOTIF (MAC configuration group, v5): the same offset');
end;

procedure CheckRegulatoryNotification;
begin
  { IntelWireless.Regulatory reads mcc (the first letter in the high
    byte) and source_id. }
  Check((IwlAt_iwl_mcc_chub_notif_mcc = 0) and (IwlAt_iwl_mcc_chub_notif_source_id = 2),
    'MCC_CHUB_UPDATE_CMD: mcc at 0, source_id at 2');
end;

procedure CheckFrameRelease;
begin
  { IntelWireless.BlockAck reads baid at 0, nssn at 2; sta_tid at 0,
    ba_info at 4. }
  Check((IwlAt_iwl_frame_release_baid = 0) and (IwlAt_iwl_frame_release_nssn = 2) and
    (IwlAt_iwl_bar_frame_release_sta_tid = 0) and (IwlAt_iwl_bar_frame_release_ba_info = 4),
    'FRAME_RELEASE, BAR_FRAME_RELEASE');
end;

procedure CheckRemainOnChannelNotification;
begin
  { IntelWireless.AccessPoint reads success, started and activity. }
  Check((IwlSize_iwl_roc_notif = 12) and (IwlAt_iwl_roc_notif_success = 0) and (IwlAt_iwl_roc_notif_started = 4) and
    (IwlAt_iwl_roc_notif_activity = 8), 'ROC_NOTIF');
end;

procedure CheckWakeInformation;
begin
  Check(IwlAt_iwl_wowlan_info_notif_v3_wakeup_reasons = 676, 'WOWLAN_INFO_NOTIFICATION v3: wakeup_reasons at 676');
end;

procedure CheckNvmAnswer;
var
  Options: TNvmOptions;
  Summary: TNvmSummary;
  Capabilities: TWirelessCapabilities;
begin
  { Firmware 89 answers NVM_GET_INFO with notification version 4
    (iwl_nvm_get_info_rsp_v4, 110 channels). }
  Fill(0);
  PutWord(@Buffer[0], IwlAt_iwl_nvm_get_info_rsp_v4_general_nvm_version, $0A1B);
  PutLong(@Buffer[0], IwlAt_iwl_nvm_get_info_rsp_v4_mac_sku_mac_sku_flags, $03);
  PutLong(@Buffer[0], IwlAt_iwl_nvm_get_info_rsp_v4_phy_sku_tx_chains, 3);
  PutLong(@Buffer[0], IwlAt_iwl_nvm_get_info_rsp_v4_phy_sku_rx_chains, 2);
  PutLong(@Buffer[0], IwlAt_iwl_nvm_get_info_rsp_v4_regulatory_lar_enabled, 1);
  PutLong(@Buffer[0], IwlAt_iwl_nvm_get_info_rsp_v4_regulatory_n_channels, 110);
  PutLong(@Buffer[0], IwlAt_iwl_nvm_get_info_rsp_v4_regulatory_channel_profile, $0F);
  FillChar(Options, SizeOf(Options), 0);
  FillChar(Capabilities, SizeOf(Capabilities), 0);
  Check(ParseNvmInfo(@Buffer[0], IwlSize_iwl_nvm_get_info_rsp_v4, Options, Summary, Capabilities) and
    (Summary.NvmVersion = $0A1B) and (Summary.SkuFlags = 3) and (Summary.TxChains = 3) and (Summary.RxChains = 2) and
    Summary.LarEnabled and (Summary.ChannelCount = 110) and (Capabilities.Bands[0].ChannelCount >= 1),
    'NVM_GET_INFO answer v4: the fields at iwlwifi''s offsets');
end;

procedure CheckMccAnswer;
var
  Answer: array[0..IwlSize_iwl_mcc_update_resp_v4 + 4 - 1] of Byte;
  Response: TMccResponse;
begin
  { Firmware 89 lists MCC_UPDATE's answer as notification version 6:
    iwl_mcc_update_resp_v4 (the 11AX capability set). }
  FillChar(Answer, SizeOf(Answer), 0);
  PutWord(@Answer[0], IwlAt_iwl_mcc_update_resp_v4_mcc, $5553);
  PutWord(@Answer[0], IwlAt_iwl_mcc_update_resp_v4_cap, $0102);
  PutWord(@Answer[0], IwlAt_iwl_mcc_update_resp_v4_geo_info, 7);
  Answer[IwlAt_iwl_mcc_update_resp_v4_source_id] := 2;
  PutLong(@Answer[0], IwlAt_iwl_mcc_update_resp_v4_n_channels, 1);
  PutLong(@Answer[0], IwlAt_iwl_mcc_update_resp_v4_channels, $0F);
  Check(ParseMccResponse(@Answer[0], SizeOf(Answer), 6, True, Response) and (Response.Capabilities = $0102) and
    (Response.GeoInformation = 7) and (Response.Source = 2) and (Response.ChannelCount = 1) and
    (GetLong(Response.Channels, 0) = $0F), 'MCC_UPDATE answer v4: cap, geo_info, source_id, n_channels, channels');
end;

procedure CheckTransmitPathFlushAnswer;
var
  StationId, Tid, Queue, ReadAfter: Word;
  Count: Integer;
  Entry: Integer;
begin
  Fill(0);
  PutWord(@Buffer[0], IwlAt_iwl_tx_path_flush_cmd_rsp_sta_id, 0);
  PutWord(@Buffer[0], IwlAt_iwl_tx_path_flush_cmd_rsp_num_flushed_queues, 2);
  Entry := IwlAt_iwl_tx_path_flush_cmd_rsp_queues + IwlSize_iwl_flush_queue_info;
  PutWord(@Buffer[0], Entry + IwlAt_iwl_flush_queue_info_tid, 15);
  PutWord(@Buffer[0], Entry + IwlAt_iwl_flush_queue_info_queue_num, 3);
  PutWord(@Buffer[0], Entry + IwlAt_iwl_flush_queue_info_read_before_flush, 7);
  PutWord(@Buffer[0], Entry + IwlAt_iwl_flush_queue_info_read_after_flush, 9);
  Check(DecodeTransmitPathFlush(@Buffer[0], IwlSize_iwl_tx_path_flush_cmd_rsp, StationId, Count) and (StationId = 0)
    and (Count = 2), 'TXPATH_FLUSH answer: sta_id, num_flushed_queues');
  Check(TransmitPathFlushQueue(@Buffer[0], 1, Tid, Queue, ReadAfter) and (Tid = 15) and (Queue = 3) and
    (ReadAfter = 9), 'TXPATH_FLUSH answer: a queue''s tid, queue_num, read_after_flush');
  Check(not DecodeTransmitPathFlush(@Buffer[0], IwlSize_iwl_tx_path_flush_cmd_rsp - 4, StationId, Count),
    'TXPATH_FLUSH answer: another size is refused');
  Check(not TransmitPathFlushQueue(@Buffer[0], IwlValue_IWL_TX_FLUSH_QUEUE_RSP, Tid, Queue, ReadAfter),
    'TXPATH_FLUSH answer: IWL_TX_FLUSH_QUEUE_RSP queues at most');
end;

procedure CheckQueueAnswer;
var
  QueueId, WritePointer: Word;
begin
  Fill(0);
  PutWord(@Buffer[0], IwlAt_iwl_tx_queue_cfg_rsp_queue_number, 6);
  PutWord(@Buffer[0], IwlAt_iwl_tx_queue_cfg_rsp_write_pointer, 40);
  Check(DecodeQueueResponse(@Buffer[0], IwlSize_iwl_tx_queue_cfg_rsp, QueueId, WritePointer) and (QueueId = 6) and
    (WritePointer = 40), 'SCD_QUEUE_CONFIG answer: queue_number, write_pointer');
  Check((IwlSize_iwl_rx_baid_cfg_resp = 4) and (IwlAt_iwl_rx_baid_cfg_resp_baid = 0),
    'RX_BAID_ALLOCATION answer: the BAID at 0');
end;

{ --- Device commands (IntelWireless.DeviceCommands) ----------------------- }

procedure CheckDeviceCommands;
var
  Constraints: TTxPowerConstraints;
  Index: Integer;
begin
  Fill($EE);
  Size(EncodeTemperatureThresholds(@Buffer[0]), IwlSize_temp_report_ths_cmd, 'TEMP_REPORTING_THRESHOLDS_CMD');
  Long(IwlAt_temp_report_ths_cmd_num_temps, 0, 'TEMP_REPORTING_THRESHOLDS num_temps (the thresholds left to the firmware)');
  Size(EncodeLeds(@Buffer[0], True), IwlSize_iwl_led_cmd, 'LEDS_CMD (v2)');
  Long(IwlAt_iwl_led_cmd_status, 1, 'LEDS_CMD status on');
  Size(EncodeStatisticsRequest(@Buffer[0], True), IwlSize_iwl_system_statistics_cmd, 'SYSTEM_STATISTICS_CMD');
  Long(IwlAt_iwl_system_statistics_cmd_cfg_mask, IwlValue_IWL_STATS_CFG_FLG_ON_DEMAND_NTFY_MSK,
    'statistics cleared: cfg_mask ON_DEMAND only (iwl_mvm_request_system_statistics)');
  Long(IwlAt_iwl_system_statistics_cmd_type_id_mask, IwlValue_IWL_STATS_NTFY_TYPE_ID_OPER or
    IwlValue_IWL_STATS_NTFY_TYPE_ID_OPER_PART1, 'statistics type_id_mask OPER | OPER_PART1');
  EncodeStatisticsRequest(@Buffer[0], False);
  Long(IwlAt_iwl_system_statistics_cmd_cfg_mask, IwlValue_IWL_STATS_CFG_FLG_RESET_MSK or
    IwlValue_IWL_STATS_CFG_FLG_ON_DEMAND_NTFY_MSK, 'statistics not cleared: RESET | ON_DEMAND');
  EncodePeriodicStatistics(@Buffer[0], True);
  Long(IwlAt_iwl_system_statistics_cmd_cfg_mask, 0, 'periodic statistics on: cfg_mask 0');
  Long(IwlAt_iwl_system_statistics_cmd_config_time_sec, 5, 'periodic statistics every PERIODIC_STAT_RATE (5 s)');
  Long(IwlAt_iwl_system_statistics_cmd_type_id_mask, 3, 'periodic statistics OPER | OPER_PART1');
  EncodePeriodicStatistics(@Buffer[0], False);
  Long(IwlAt_iwl_system_statistics_cmd_cfg_mask, IwlValue_IWL_STATS_CFG_FLG_DISABLE_NTFY_MSK,
    'periodic statistics off: DISABLE_NTFY');
  Long(IwlAt_iwl_system_statistics_cmd_config_time_sec, 0, 'periodic statistics off: no period');
  Long(IwlAt_iwl_system_statistics_cmd_type_id_mask, 0, 'periodic statistics off: no type');
  Check(MaximumMulticastFilterAddresses = IwlValue_MAX_MCAST_FILTERING_ADDRESSES, 'MAX_MCAST_FILTERING_ADDRESSES');
  Fill($EE);
  Size(EncodeMulticastFilter(@Buffer[0], Address, False, @Address[0], 1), IwlSize_iwl_mcast_filter_cmd + 8,
    'MCAST_FILTER_CMD with one address (rounded up to 4)');
  Check((Buffer[IwlAt_iwl_mcast_filter_cmd_filter_own] = 0) and (Buffer[IwlAt_iwl_mcast_filter_cmd_port_id] = 0) and
    (Buffer[IwlAt_iwl_mcast_filter_cmd_count] = 1) and (Buffer[IwlAt_iwl_mcast_filter_cmd_pass_all] = 0),
    'MCAST_FILTER filter_own 0, port_id 0, count 1, pass_all 0');
  Check(CompareMem(@Buffer[IwlAt_iwl_mcast_filter_cmd_bssid], @Address[0], 6) and
    CompareMem(@Buffer[IwlAt_iwl_mcast_filter_cmd_addr_list], @Address[0], 6), 'MCAST_FILTER bssid and addr_list');
  Check((Buffer[IwlAt_iwl_mcast_filter_cmd_addr_list + 6] = 0) and (Buffer[IwlAt_iwl_mcast_filter_cmd_addr_list + 7] = 0),
    'MCAST_FILTER padding zeroed');
  Size(EncodeMulticastFilter(@Buffer[0], Address, False, @Address[0], 257), IwlSize_iwl_mcast_filter_cmd,
    'MCAST_FILTER over MAX_MCAST_FILTERING_ADDRESSES: no list');
  Check((Buffer[IwlAt_iwl_mcast_filter_cmd_count] = 0) and (Buffer[IwlAt_iwl_mcast_filter_cmd_pass_all] = 1),
    'MCAST_FILTER over the limit: pass_all');
  FillChar(Constraints, SizeOf(Constraints), 0);
  Constraints.ApType := IwlValue_IWL_6GHZ_AP_TYPE_SP;
  for Index := 0 to 4 do
    Constraints.Eirp[Index] := 10 + Index;
  for Index := 0 to 15 do
    Constraints.Psd[Index] := -Index;
  Fill($EE);
  Size(EncodeApTxPowerConstraints(@Buffer[0], 0, Constraints), IwlSize_iwl_txpower_constraints_cmd,
    'AP_TX_POWER_CONSTRAINTS_CMD (v1)');
  Check((GetWord(@Buffer[0], IwlAt_iwl_txpower_constraints_cmd_link_id) = 0) and
    (GetWord(@Buffer[0], IwlAt_iwl_txpower_constraints_cmd_ap_type) = 1), 'AP_TX_POWER link_id, ap_type SP');
  Check((Buffer[IwlAt_iwl_txpower_constraints_cmd_eirp_pwr + 4] = 14) and
    (ShortInt(Buffer[IwlAt_iwl_txpower_constraints_cmd_psd_pwr + 15]) = -15) and
    (Buffer[IwlAt_iwl_txpower_constraints_cmd_reserved] = 0), 'AP_TX_POWER eirp_pwr[4], psd_pwr[15], reserved');
  Check(NoTransmitPowerLimit = IwlValue_DEFAULT_TPE_TX_POWER, 'DEFAULT_TPE_TX_POWER');
end;

procedure CheckEcho;
begin
  Check(CommandEcho = IwlValue_ECHO_CMD, 'ECHO_CMD (no payload)');
end;

procedure CheckSharedMemoryAnswer;
var
  Memory: TSharedMemory;
begin
  Check(SharedMemoryMinimumBytes = IwlSize_iwl_shared_mem_cfg, 'SHARED_MEM_CFG answer: iwl_shared_mem_cfg (v4)');
  Check((SharedMemoryLmacOffset = IwlAt_iwl_shared_mem_cfg_lmac_smem) and
    (SharedMemoryLmacBytes = IwlSize_iwl_shared_mem_lmac_cfg), 'SHARED_MEM_CFG lmac_smem');
  Fill(0);
  PutLong(@Buffer[0], IwlAt_iwl_shared_mem_cfg_lmac_num, 1);
  PutLong(@Buffer[0], IwlAt_iwl_shared_mem_cfg_rxfifo2_size, $3000);
  PutLong(@Buffer[0], IwlAt_iwl_shared_mem_cfg_lmac_smem + IwlAt_iwl_shared_mem_lmac_cfg_txfifo_size + 4, $5000);
  PutLong(@Buffer[0], IwlAt_iwl_shared_mem_cfg_lmac_smem + IwlAt_iwl_shared_mem_lmac_cfg_rxfifo1_size, $8000);
  Check(DecodeSharedMemory(@Buffer[0], IwlSize_iwl_shared_mem_cfg, Memory) and (Memory.LmacCount = 1) and
    (Memory.RxFifo2Size = $3000) and (Memory.TxFifoSizes[0, 1] = $5000) and (Memory.RxFifo1Sizes[0] = $8000),
    'SHARED_MEM_CFG: lmac_num, rxfifo2_size, txfifo_size[1], rxfifo1_size');
  Check(not DecodeSharedMemory(@Buffer[0], IwlSize_iwl_shared_mem_cfg - 1, Memory), 'SHARED_MEM_CFG: short refused');
end;

procedure CheckStatisticsEnd;
begin
  Check(NotificationSystemStatisticsEnd = IwlValue_SYSTEM_STATISTICS_END_NOTIF,
    'SYSTEM_STATISTICS_END_NOTIF only waited for');
end;

procedure CheckFirmwareEvents;
var
  Ba: TCompressedBa;
  Queue, TfdIndex: Word;
  Tid: Byte;
  Session: TSessionProtectionNotification;
  Update: TTlcUpdate;
  Temperature: LongInt;
begin
  Check(CompressedBaHeaderBytes = IwlAt_iwl_compressed_ba_notif_tfd, 'BA_NOTIF: the TFDs follow the header');
  Check(CompressedBaTfdBytes = IwlSize_iwl_compressed_ba_tfd, 'BA_NOTIF: iwl_compressed_ba_tfd');
  Fill(0);
  Buffer[IwlAt_iwl_compressed_ba_notif_sta_id] := 2;
  PutWord(@Buffer[0], IwlAt_iwl_compressed_ba_notif_txed, 12);
  PutWord(@Buffer[0], IwlAt_iwl_compressed_ba_notif_done, 11);
  PutLong(@Buffer[0], IwlAt_iwl_compressed_ba_notif_tx_rate, $4213);
  PutWord(@Buffer[0], IwlAt_iwl_compressed_ba_notif_tfd_cnt, 2);
  PutWord(@Buffer[0], IwlAt_iwl_compressed_ba_notif_tfd + IwlSize_iwl_compressed_ba_tfd +
    IwlAt_iwl_compressed_ba_tfd_q_num, 5);
  PutWord(@Buffer[0], IwlAt_iwl_compressed_ba_notif_tfd + IwlSize_iwl_compressed_ba_tfd +
    IwlAt_iwl_compressed_ba_tfd_tfd_index, 300);
  Buffer[IwlAt_iwl_compressed_ba_notif_tfd + IwlSize_iwl_compressed_ba_tfd + IwlAt_iwl_compressed_ba_tfd_tid] := 6;
  Check(DecodeCompressedBa(@Buffer[0], IwlAt_iwl_compressed_ba_notif_tfd + 2 * IwlSize_iwl_compressed_ba_tfd, Ba) and
    (Ba.StationId = 2) and (Ba.Transmitted = 12) and (Ba.Acknowledged = 11) and (Ba.TxRate = $4213) and
    (Ba.TfdCount = 2), 'BA_NOTIF: sta_id, txed, done, tx_rate, tfd_cnt');
  CompressedBaTfd(@Buffer[0], 1, Queue, TfdIndex, Tid);
  Check((Queue = 5) and (TfdIndex = 300) and (Tid = 6), 'BA_NOTIF tfd[1]: q_num, tfd_index, tid');
  Check(not DecodeCompressedBa(@Buffer[0], IwlAt_iwl_compressed_ba_notif_tfd + IwlSize_iwl_compressed_ba_tfd, Ba),
    'BA_NOTIF: TFDs past the end refused');
  Fill(0);
  PutLong(@Buffer[0], IwlAt_iwl_session_prot_notif_mac_link_id, 0);
  PutLong(@Buffer[0], IwlAt_iwl_session_prot_notif_status, 1);
  PutLong(@Buffer[0], IwlAt_iwl_session_prot_notif_start, 0);
  PutLong(@Buffer[0], IwlAt_iwl_session_prot_notif_conf_id, 7);
  Check(DecodeSessionProtection(@Buffer[0], IwlSize_iwl_session_prot_notif, Session) and (Session.Status = 1) and
    (Session.Start = 0) and (Session.ConfigurationId = 7), 'SESSION_PROTECTION_NOTIF: status, start, conf_id');
  Fill(0);
  Buffer[IwlAt_iwl_tlc_update_notif_sta_id] := 1;
  PutLong(@Buffer[0], IwlAt_iwl_tlc_update_notif_flags, IwlValue_IWL_TLC_NOTIF_FLAG_RATE or
    IwlValue_IWL_TLC_NOTIF_FLAG_AMSDU);
  PutLong(@Buffer[0], IwlAt_iwl_tlc_update_notif_rate, $1234);
  PutLong(@Buffer[0], IwlAt_iwl_tlc_update_notif_amsdu_size, 7935);
  Check(DecodeTlcUpdate(@Buffer[0], IwlSize_iwl_tlc_update_notif, Update) and (Update.StationId = 1) and
    (Update.Flags = 3) and (Update.Rate = $1234) and (TlcAmsduSize(Update) = 7935),
    'TLC_MNG_UPDATE_NOTIF: sta_id, flags, rate, amsdu_size');
  Check((TlcNotifyRate = IwlValue_IWL_TLC_NOTIF_FLAG_RATE) and (TlcNotifyAmsdu = IwlValue_IWL_TLC_NOTIF_FLAG_AMSDU),
    'IWL_TLC_NOTIF_FLAG_RATE, _AMSDU');
  Fill(0);
  PutWord(@Buffer[0], IwlAt_ct_kill_notif_temperature, Word(118));
  Check(DecodeCtKillTemperature(@Buffer[0], IwlSize_ct_kill_notif, Temperature) and (Temperature = 118),
    'CT_KILL_NOTIFICATION temperature');
  PutLong(@Buffer[0], IwlAt_iwl_dts_measurement_notif_temp, LongWord(-5));
  Check(DecodeMeasuredTemperature(@Buffer[0], IwlSize_iwl_dts_measurement_notif, Temperature) and (Temperature = -5),
    'DTS_MEASUREMENT_NOTIF temp (signed)');
end;

end.
