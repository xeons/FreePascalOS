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
  The Intel driver's command encoders against iwlwifi's own structure
  layouts (WirelessTest.IntelLayouts.inc, written by
  make-iwlwifi-layouts.py from Linux's fw/api headers): each command's
  length is the structure's size, and each field the encoder fills is
  where the C compiler puts it. Also the MCC answer's parsing and the
  block-ack reorder buffer.
}
unit WirelessTest.IntelLayouts;

{$mode objfpc}{$H+}

interface

procedure TestIntelLayouts;

implementation

uses
  SysUtils,
  TestChecks,
  Wireless.Definitions,
  Wireless.Adapters,
  IntelWireless.Commands,
  IntelWireless.Nvm,
  IntelWireless.Reorder,
  IntelWireless.ScanPlanning,
  IntelWireless.LegacyCommands,
  IntelWireless.FirmwareFile,
  WirelessTest.Firmware,
  Classes;

{$i WirelessTest.IntelLayouts.inc}

var
  Buffer: TCommandBuffer;

procedure CheckLong(Offset: Integer; Expected: LongWord; const Name: string);
begin
  Check(GetLong(@Buffer[0], Offset) = Expected, Name + ' (at ' + IntToStr(Offset) + ')');
end;

procedure CheckWord(Offset: Integer; Expected: Word; const Name: string);
begin
  Check(GetWord(@Buffer[0], Offset) = Expected, Name + ' (at ' + IntToStr(Offset) + ')');
end;

procedure CheckByte(Offset: Integer; Expected: Byte; const Name: string);
begin
  Check(Buffer[Offset] = Expected, Name + ' (at ' + IntToStr(Offset) + ')');
end;

procedure CheckLength(Actual, Expected: Integer; const Name: string);
begin
  Check(Actual = Expected, Name + ' is ' + IntToStr(Expected) + ' bytes (got ' + IntToStr(Actual) + ')');
end;

procedure TestStationCommands;
const
  Address: array[0..5] of Byte = ($02, $11, $22, $33, $44, $55);
var
  Link: TLinkParameters;
  Key: array[0..31] of Byte;
begin
  CheckLength(EncodeMacConfig(@Buffer[0], ActionAdd, Address, True, 3, True, False, 0), IwlSize_iwl_mac_config_cmd_v3,
    'MAC_CONFIG v2 (iwl_mac_config_cmd_v3)');
  CheckLong(IwlAt_iwl_mac_config_cmd_v3_action, ActionAdd, 'MAC_CONFIG action');
  CheckLong(IwlAt_iwl_mac_config_cmd_v3_mac_type, MacTypeBssStation, 'MAC_CONFIG mac_type');
  CheckByte(IwlAt_iwl_mac_config_cmd_v3_local_mld_addr + 5, $55, 'MAC_CONFIG local_mld_addr');
  CheckLong(IwlAt_iwl_mac_config_cmd_v3_filter_flags, $04, 'MAC_CONFIG filter_flags');
  CheckWord(IwlAt_iwl_mac_config_cmd_v3_wifi_gen_v2_he_support, 1, 'MAC_CONFIG he_support');
  CheckByte(IwlAt_iwl_mac_config_cmd_v3_client_is_assoc, 1, 'MAC_CONFIG client.is_assoc');
  CheckWord(IwlAt_iwl_mac_config_cmd_v3_client_assoc_id, 3, 'MAC_CONFIG client.assoc_id');

  FillChar(Link, SizeOf(Link), 0);
  Link.Action := ActionModify;
  Link.Active := True;
  Link.PhyAttached := True;
  Link.ModifyMask := $3F;
  Link.OfdmRates := $15;
  Link.Qos := True;
  Link.BeaconInterval := 100;
  Link.DtimInterval := 300;
  Link.BssColor := 9;
  CheckLength(EncodeLinkConfig(@Buffer[0], Link), IwlSize_iwl_link_config_cmd, 'LINK_CONFIG');
  CheckLong(IwlAt_iwl_link_config_cmd_action, ActionModify, 'LINK_CONFIG action');
  CheckLong(IwlAt_iwl_link_config_cmd_phy_id, OurPhyId, 'LINK_CONFIG phy_id');
  CheckLong(IwlAt_iwl_link_config_cmd_modify_mask, $3F, 'LINK_CONFIG modify_mask');
  CheckLong(IwlAt_iwl_link_config_cmd_active, 1, 'LINK_CONFIG active');
  CheckLong(IwlAt_iwl_link_config_cmd_ofdm_rates, $15, 'LINK_CONFIG ofdm_rates');
  CheckLong(IwlAt_iwl_link_config_cmd_qos_flags, 1, 'LINK_CONFIG qos_flags');
  CheckByte(IwlAt_iwl_link_config_cmd_ac + IwlSize_iwl_ac_qos + IwlAt_iwl_ac_qos_aifsn, 3, 'LINK_CONFIG ac[BE].aifsn');
  CheckLong(IwlAt_iwl_link_config_cmd_bi, 100, 'LINK_CONFIG bi');
  CheckLong(IwlAt_iwl_link_config_cmd_dtim_interval, 300, 'LINK_CONFIG dtim_interval');
  CheckByte(IwlAt_iwl_link_config_cmd_bss_color, 9, 'LINK_CONFIG bss_color');

  CheckLength(EncodeStaConfig(@Buffer[0], Address, SampleStation(9)), IwlSize_iwl_sta_cfg_cmd_v1, 'STA_CONFIG v1');
  CheckByte(IwlAt_iwl_sta_cfg_cmd_v1_peer_mld_address, $02, 'STA_CONFIG peer_mld_address');
  CheckByte(IwlAt_iwl_sta_cfg_cmd_v1_peer_link_address + 5, $55, 'STA_CONFIG peer_link_address');
  CheckLong(IwlAt_iwl_sta_cfg_cmd_v1_assoc_id, 9, 'STA_CONFIG assoc_id');
  CheckLong(IwlAt_iwl_sta_cfg_cmd_v1_mfp, 1, 'STA_CONFIG mfp');
  CheckLong(IwlAt_iwl_sta_cfg_cmd_v1_mimo, 1, 'STA_CONFIG mimo');
  CheckLong(IwlAt_iwl_sta_cfg_cmd_v1_tx_ampdu_max_size, 3, 'STA_CONFIG tx_ampdu_max_size');

  CheckLength(EncodeStaRemove(@Buffer[0], 0), IwlSize_iwl_remove_sta_cmd, 'STA_REMOVE');
  CheckLength(EncodeSessionProtection(@Buffer[0], ActionAdd, 900), IwlSize_iwl_session_prot_cmd,
    'SESSION_PROTECTION');
  CheckLong(IwlAt_iwl_session_prot_cmd_duration_tu, 900, 'SESSION_PROTECTION duration_tu');
  CheckLength(EncodeQueueAdd(@Buffer[0], 1, 15, 5, $1000, $2000), IwlSize_iwl_scd_queue_cfg_cmd, 'SCD_QUEUE_CONFIG');
  CheckLong(IwlAt_iwl_scd_queue_cfg_cmd_u_add_sta_mask, 1, 'SCD_QUEUE_CONFIG add.sta_mask');
  CheckByte(IwlAt_iwl_scd_queue_cfg_cmd_u_add_tid, 15, 'SCD_QUEUE_CONFIG add.tid');
  CheckLong(IwlAt_iwl_scd_queue_cfg_cmd_u_add_cb_size, 5, 'SCD_QUEUE_CONFIG add.cb_size');
  CheckLong(IwlAt_iwl_scd_queue_cfg_cmd_u_add_bc_dram_addr, $1000, 'SCD_QUEUE_CONFIG add.bc_dram_addr');
  CheckLong(IwlAt_iwl_scd_queue_cfg_cmd_u_add_tfdq_dram_addr, $2000, 'SCD_QUEUE_CONFIG add.tfdq_dram_addr');
  EncodeQueueRemove(@Buffer[0], 1, 15);
  CheckLong(IwlAt_iwl_scd_queue_cfg_cmd_u_remove_tid, 15, 'SCD_QUEUE_CONFIG remove.tid');

  FillChar(Key, SizeOf(Key), $AB);
  CheckLength(EncodeSecurityKey(@Buffer[0], 1, 1, 4, True, @Key[0], 16, 5), IwlSize_iwl_sec_key_cmd, 'SEC_KEY');
  CheckLong(IwlAt_iwl_sec_key_cmd_u_add_sta_mask, 1, 'SEC_KEY add.sta_mask');
  CheckLong(IwlAt_iwl_sec_key_cmd_u_add_key_id, 1, 'SEC_KEY add.key_id');
  CheckLong(IwlAt_iwl_sec_key_cmd_u_add_key_flags, $42, 'SEC_KEY add.key_flags (CCM, multicast)');
  CheckByte(IwlAt_iwl_sec_key_cmd_u_add_key, $AB, 'SEC_KEY add.key');
  CheckLong(IwlAt_iwl_sec_key_cmd_u_add_rx_seq, 0, 'SEC_KEY add.rx_seq (0, as iwl_mvm_mld_send_key)');
  CheckLong(IwlAt_iwl_sec_key_cmd_u_add_tx_seq, 5, 'SEC_KEY add.tx_seq');

  CheckLength(EncodeTlcConfig(@Buffer[0], 0, SampleTlc),
    IwlSize_iwl_tlc_config_cmd_v4, 'TLC_MNG_CONFIG v4');
  CheckByte(IwlAt_iwl_tlc_config_cmd_v4_max_ch_width, TlcWidth80, 'TLC max_ch_width');
  CheckByte(IwlAt_iwl_tlc_config_cmd_v4_mode, TlcModeHe, 'TLC mode');
  CheckByte(IwlAt_iwl_tlc_config_cmd_v4_chains, 3, 'TLC chains');
  CheckWord(IwlAt_iwl_tlc_config_cmd_v4_non_ht_rates, $FF0, 'TLC non_ht_rates');
  CheckWord(IwlAt_iwl_tlc_config_cmd_v4_ht_rates, $FFF, 'TLC ht_rates[0][0]');
  CheckWord(IwlAt_iwl_tlc_config_cmd_v4_max_mpdu_len, 3895, 'TLC max_mpdu_len');

  CheckLength(EncodePhyContext(@Buffer[0], ActionAdd, 36, PhyBand5, 0, 0), IwlSize_iwl_phy_context_cmd,
    'PHY_CONTEXT v4');
  CheckLong(IwlAt_iwl_phy_context_cmd_ci + IwlAt_iwl_fw_channel_info_channel, 36, 'PHY_CONTEXT ci.channel');
  CheckByte(IwlAt_iwl_phy_context_cmd_ci + IwlAt_iwl_fw_channel_info_band, PhyBand5, 'PHY_CONTEXT ci.band');

  CheckLength(EncodeMacPower(@Buffer[0], SamplePower), IwlSize_iwl_mac_power_cmd_v2, 'MAC_PM_POWER_TABLE');
  CheckWord(IwlAt_iwl_mac_power_cmd_v2_flags, 3, 'MAC_PM flags');
  CheckWord(IwlAt_iwl_mac_power_cmd_v2_keep_alive_seconds, 30, 'MAC_PM keep_alive_seconds');
  CheckLong(IwlAt_iwl_mac_power_cmd_v2_rx_data_timeout, 100000, 'MAC_PM rx_data_timeout');
  CheckLength(EncodeDevicePower(@Buffer[0], True), IwlSize_iwl_device_power_cmd, 'POWER_TABLE (device)');
  CheckLength(EncodeBeaconFiltering(@Buffer[0], True, True), IwlSize_iwl_beacon_filter_cmd, 'BEACON_FILTERING');
  CheckLong(IwlAt_iwl_beacon_filter_cmd_bf_enable_beacon_filter, 1, 'BEACON_FILTERING bf_enable_beacon_filter');
  CheckLong(IwlAt_iwl_beacon_filter_cmd_ba_enable_beacon_abort, 1, 'BEACON_FILTERING ba_enable_beacon_abort');
  CheckLength(EncodeScanConfig(@Buffer[0], 3, 3), IwlSize_iwl_scan_config, 'SCAN_CFG');
  CheckLong(IwlAt_iwl_scan_config_tx_chains, 3, 'SCAN_CFG tx_chains');
  CheckLength(EncodeSocConfiguration(@Buffer[0], True, False, 0, 1000), IwlSize_iwl_soc_configuration_cmd,
    'SOC_CONFIGURATION');
  CheckLong(IwlAt_iwl_soc_configuration_cmd_latency, 1000, 'SOC_CONFIGURATION latency');
  CheckLength(EncodeBtConfig(@Buffer[0], True), IwlSize_iwl_bt_coex_cmd, 'BT_CONFIG');
  CheckLength(EncodeTxAntennaConfiguration(@Buffer[0], 3), IwlSize_iwl_tx_ant_cfg_cmd, 'TX_ANT_CONFIGURATION');
  CheckLength(EncodeInitExtendedConfig(@Buffer[0]), IwlSize_iwl_init_extended_cfg_cmd, 'INIT_EXTENDED_CFG');
end;

procedure TestWakeCommands;
begin
  CheckLength(EncodeWowlanConfiguration(@Buffer[0], WowlanWakeOnMagicPacket or WowlanWakeOnBeaconMiss, 0, True),
    IwlSize_iwl_wowlan_config_cmd_v6, 'WOWLAN_CONFIGURATION v6');
  CheckLong(IwlAt_iwl_wowlan_config_cmd_v6_wakeup_filter, 5, 'WOWLAN wakeup_filter: magic packet, beacons missed');
  CheckByte(IwlAt_iwl_wowlan_config_cmd_v6_is_11n_connection, 1, 'WOWLAN is_11n_connection');
  CheckLength(EncodeD3Configuration(@Buffer[0], 10000000), IwlSize_iwl_d3_manager_config, 'D3_CONFIG_CMD');
  CheckLong(IwlAt_iwl_d3_manager_config_min_sleep_time, 10000000, 'D3_CONFIG min_sleep_time');
  Check(IwlAt_iwl_wowlan_info_notif_v3_wakeup_reasons = 676, 'WOWLAN_INFO v3: wakeup_reasons at 676');
end;

procedure TestScanLayout;
var
  Scan: TScanParameters;
  Base: Integer;
begin
  FillChar(Scan, SizeOf(Scan), 0);
  Scan.Uid := 7;
  Scan.ChannelCount := 1;
  Scan.Channels[0].Channel := 6;
  Scan.Channels[0].Band := PhyBand24;
  Scan.SsidCount := 2;
  Scan.SsidLengths[1] := 4;
  Move('Home', Scan.Ssids[1, 0], 4);
  Scan.ShortSsidCount := 1;
  Scan.ShortSsids[0] := $12345678;
  Scan.BssidCount := 1;
  Scan.Bssids[0, 0] := $0A;
  CheckLength(EncodeScanRequest(@Buffer[0], Scan), IwlSize_iwl_scan_req_umac_v17, 'SCAN_REQ_UMAC v17');
  CheckLong(IwlAt_iwl_scan_req_umac_v17_uid, 7, 'scan uid');
  Base := IwlAt_iwl_scan_req_umac_v17_scan_params;
  CheckLong(Base + IwlAt_iwl_scan_req_params_v17_channel_params + IwlAt_iwl_scan_channel_params_v7_channel_config +
    IwlAt_iwl_scan_channel_cfg_umac_flags, 3 or (LongWord(IwlValue_PHY_BAND_24) shl IwlValue_IWL_CHAN_CFG_FLAGS_BAND_POS),
    'channel 0 flags: SSIDs 0 and 1, 2.4 GHz (PHY_BAND_24 in bits 30-31)');
  CheckByte(Base + IwlAt_iwl_scan_req_params_v17_channel_params + IwlAt_iwl_scan_channel_params_v7_count, 1,
    'channel count');
  CheckByte(Base + IwlAt_iwl_scan_req_params_v17_channel_params + IwlAt_iwl_scan_channel_params_v7_channel_config +
    IwlAt_iwl_scan_channel_cfg_umac_channel_num, 6, 'channel 0 number');
  CheckByte(Base + IwlAt_iwl_scan_req_params_v17_channel_params + IwlAt_iwl_scan_channel_params_v7_channel_config +
    IwlAt_iwl_scan_channel_cfg_umac_v5_iter_count, 1, 'channel 0 iter_count');
  CheckByte(Base + IwlAt_iwl_scan_req_params_v17_probe_params + IwlAt_iwl_scan_probe_params_v4_short_ssid_num, 1,
    'short_ssid_num');
  CheckByte(Base + IwlAt_iwl_scan_req_params_v17_probe_params + IwlAt_iwl_scan_probe_params_v4_bssid_num, 1,
    'bssid_num');
  CheckByte(Base + IwlAt_iwl_scan_req_params_v17_probe_params + IwlAt_iwl_scan_probe_params_v4_direct_scan + 34 + 1,
    4, 'direct_scan[1].len');
  CheckLong(Base + IwlAt_iwl_scan_req_params_v17_probe_params + IwlAt_iwl_scan_probe_params_v4_short_ssid,
    $12345678, 'short_ssid[0]');
  CheckByte(Base + IwlAt_iwl_scan_req_params_v17_probe_params + IwlAt_iwl_scan_probe_params_v4_bssid_array, $0A,
    'bssid_array[0]');
  CheckWord(Base + IwlAt_iwl_scan_req_params_v17_general_params + IwlAt_iwl_scan_general_params_v11_flags,
    $0002, 'general flags: pass all (iwl_mvm_scan_umac_flags_v2 for a regular scan)');
  CheckByte(Base + IwlAt_iwl_scan_req_params_v17_periodic_params + IwlAt_iwl_scan_periodic_parms_v1_schedule + 2,
    1, 'one schedule iteration');
  CheckWord(Base + IwlAt_iwl_scan_req_params_v17_probe_params + IwlAt_iwl_scan_probe_params_v4_preq +
    IwlAt_iwl_scan_probe_req_mac_header + 2, 24, 'probe template: the header''s length');
end;

procedure TestRegulatory;
var
  Answer: array[0..20 + 3 * 4 - 1] of Byte;
  Response: TMccResponse;
  Capabilities: TWirelessCapabilities;
  Options: TNvmOptions;
begin
  CheckLength(EncodeMccUpdate(@Buffer[0], 'D', 'E', MccSourceBios), IwlSize_iwl_mcc_update_cmd, 'MCC_UPDATE');
  CheckWord(IwlAt_iwl_mcc_update_cmd_mcc, $4445, 'MCC_UPDATE mcc ("DE", first letter high)');
  CheckByte(IwlAt_iwl_mcc_update_cmd_source_id, MccSourceBios, 'MCC_UPDATE source_id');
  { A v4 answer (firmware 89 lists notification version 6): "US",
    3 channels (1 valid and active, 2 not valid, 3 valid). }
  FillChar(Answer, SizeOf(Answer), 0);
  Answer[4] := Ord('S');
  Answer[5] := Ord('U');
  Answer[12] := 2;
  Answer[16] := 3;
  Answer[20] := $09;
  Answer[28] := $01;
  Check(ParseMccResponse(@Answer[0], SizeOf(Answer), 6, True, Response), 'an MCC v4 answer parses');
  Check((Response.Country[0] = 'U') and (Response.Country[1] = 'S') and (Response.ChannelCount = 3) and
    (Response.Source = 2), 'MCC answer: "US", from the BIOS, 3 channels');
  Check(not ParseMccResponse(@Answer[0], SizeOf(Answer) - 4, 6, True, Response),
    'an MCC answer shorter than its channels is refused');
  ParseMccResponse(@Answer[0], SizeOf(Answer), 6, True, Response);
  FillChar(Capabilities, SizeOf(Capabilities), 0);
  FillChar(Options, SizeOf(Options), 0);
  Check(ParseMccChannels(Response.Channels, Response.ChannelCount, SkuBand24 or SkuBand5, Options, Capabilities) = 2,
    'the MCC channels: two valid');
  Check((Capabilities.Bands[0].ChannelCount = 2) and (Capabilities.Bands[0].Frequencies[1] = 2422) and
    ((Capabilities.Bands[0].ChannelFlags[1] and BandChannelPassive) <> 0),
    'the MCC channels: 1 active, 3 passive');
  FillChar(Capabilities, SizeOf(Capabilities), 0);
  FillProvisionalChannels(Options, Capabilities);
  Check((Capabilities.Bands[0].ChannelCount = 13) and (Capabilities.Bands[1].ChannelCount = 37) and
    (Capabilities.Bands[2].ChannelCount = 59), 'the channels before the NVM: 13 + 37 + 59');
end;

{ --- Reorder buffer ------------------------------------------------------- }

var
  Delivered: array[0..63] of Word;
  DeliveredCount: Integer;

procedure Deliver(Context: Pointer; Frame: PByte; Length: Integer; const Info: TWirelessReceiveInfo);
begin
  if DeliveredCount <= High(Delivered) then
    Delivered[DeliveredCount] := Frame[0] or (Word(Frame[1]) shl 8);
  Inc(DeliveredCount);
end;

function Offer(var Session: TReorderSession; Sn, Nssn: Word): TReorderVerdict;
var
  Frame: array[0..31] of Byte;
  Info: TWirelessReceiveInfo;
begin
  FillChar(Frame, SizeOf(Frame), 0);
  FillChar(Info, SizeOf(Info), 0);
  Frame[0] := Sn and $FF;
  Frame[1] := Sn shr 8;
  Result := ReorderFrame(Session, Sn, Nssn, False, False, False, False, @Frame[0], SizeOf(Frame), Info, @Deliver, nil);
  if Result = ReorderPassOn then
    Deliver(nil, @Frame[0], SizeOf(Frame), Info);
end;

procedure TestReorder;
var
  Session: TReorderSession;
  Pool: PReorderPool;
  Frame: array[0..31] of Byte;
  Info: TWirelessReceiveInfo;
begin
  Check(SequenceLess(4095, 0) and not SequenceLess(0, 4095) and SequenceLess(10, 11), 'sequence numbers wrap');
  New(Pool);
  StartReorderSession(Session, Pool, 0, 64, 100);
  DeliveredCount := 0;
  Check(Offer(Session, 100, 101) = ReorderPassOn, 'the expected frame goes on at once');
  { 102 arrives before 101: the firmware's NSSN stays at 101. }
  Check(Offer(Session, 102, 101) = ReorderStored, 'a frame after a hole is held');
  Check(DeliveredCount = 1, 'nothing more handed on while the hole is there');
  Check(Offer(Session, 101, 103) = ReorderStored, 'the missing frame fills the hole');
  Check((DeliveredCount = 3) and (Delivered[1] = 101) and (Delivered[2] = 102), 'then 101 and 102 go on, in order');
  { A hole the firmware gives up on (FRAME_RELEASE). }
  Check(Offer(Session, 105, 103) = ReorderStored, 'another frame after a hole');
  ReleaseReorderFrames(Session, 106, @Deliver, nil);
  Check((DeliveredCount = 4) and (Delivered[3] = 105) and (Session.StoredCount = 0),
    'a frame release hands it on past the hole');
  { Old and duplicate frames. }
  FillChar(Frame, SizeOf(Frame), 0);
  FillChar(Info, SizeOf(Info), 0);
  Check(ReorderFrame(Session, 90, 106, True, False, False, False, @Frame[0], 32, Info, @Deliver, nil) = ReorderDropped,
    'a frame the firmware calls old is dropped');
  Check(ReorderFrame(Session, 106, 107, False, True, False, False, @Frame[0], 32, Info, @Deliver, nil) =
    ReorderDropped, 'a duplicate is dropped');
  { Across the wrap of the sequence numbers. }
  StartReorderSession(Session, Pool, 0, 64, 4094);
  DeliveredCount := 0;
  Offer(Session, 4094, 4095);
  Offer(Session, 0, 4095);
  Offer(Session, 4095, 1);
  Check((DeliveredCount = 3) and (Delivered[0] = 4094) and (Delivered[1] = 4095) and (Delivered[2] = 0),
    'the window crosses 4095 to 0 in order');
  Offer(Session, 3, 1);
  FlushReorderSession(Session, @Deliver, nil);
  Check((DeliveredCount = 4) and not Session.Active, 'ending the session hands on what it held');
  Dispose(Pool);
end;

procedure TestBlockAckCommands;
begin
  CheckLength(EncodeBaidAllocate(@Buffer[0], 1, 5, 300, 64), IwlSize_iwl_rx_baid_cfg_cmd, 'RX_BAID_ALLOCATION');
  CheckLong(IwlAt_iwl_rx_baid_cfg_cmd_action, 0, 'RX_BAID add');
  CheckLong(IwlAt_iwl_rx_baid_cfg_cmd_alloc_sta_id_mask, 1, 'RX_BAID alloc.sta_id_mask');
  CheckByte(IwlAt_iwl_rx_baid_cfg_cmd_alloc_tid, 5, 'RX_BAID alloc.tid');
  CheckWord(IwlAt_iwl_rx_baid_cfg_cmd_alloc_ssn, 300, 'RX_BAID alloc.ssn');
  CheckWord(IwlAt_iwl_rx_baid_cfg_cmd_alloc_win_size, 64, 'RX_BAID alloc.win_size');
  EncodeBaidRemove(@Buffer[0], 2, 1, 5, 9);
  CheckLong(IwlAt_iwl_rx_baid_cfg_cmd_action, 2, 'RX_BAID remove');
  CheckLong(IwlAt_iwl_rx_baid_cfg_cmd_remove_sta_id_mask, 1, 'RX_BAID remove.sta_id_mask (v2)');
  CheckLong(IwlAt_iwl_rx_baid_cfg_cmd_remove_tid, 5, 'RX_BAID remove.tid (v2)');
  EncodeBaidRemove(@Buffer[0], 1, 1, 5, 9);
  CheckLong(IwlAt_iwl_rx_baid_cfg_cmd_remove_v1_baid, 9, 'RX_BAID remove_v1.baid');
  Check((IwlAt_iwl_rx_mpdu_desc_reorder_data = 16) and (IwlAt_iwl_rx_mpdu_desc_status = 12) and
    (IwlAt_iwl_rx_mpdu_desc_mac_flags2 = 3) and (IwlAt_iwl_rx_mpdu_desc_amsdu_info = 4),
    'the receive descriptor''s fields the driver reads');
  Check((IwlAt_iwl_rx_mpdu_desc_v3_energy_a = 40) and (IwlAt_iwl_rx_mpdu_desc_v3_energy_b = 41) and
    (IwlAt_iwl_rx_mpdu_desc_v3_channel = 42) and (IwlSize_iwl_rx_mpdu_desc = 64),
    'the receive descriptor: energy at 40 and 41, the channel at 42, 64 bytes');
end;

procedure TestSixGhzPlanning;
var
  Scan: TScanParameters;
  Request: TWirelessScanRequest;
  Channels: array[0..2] of Byte;
  Base, Length: Integer;
begin
  Check((ShortSsidOf('123456789', 9) = $CBF43926) and (ShortSsidOf('Home', 4) = $D1E4A3EE),
    'short SSIDs are CRC-32 of the name');
  FillChar(Scan, SizeOf(Scan), 0);
  FillChar(Request, SizeOf(Request), 0);
  Scan.SsidCount := 2;
  Scan.SsidLengths[1] := 4;
  Move('Home', Scan.Ssids[1, 0], 4);
  { Channel 37 is a preferred scanning channel, 33 and 41 are not; a
    reduced neighbour report named an access point on 33. }
  Channels[0] := 33;
  Channels[1] := 37;
  Channels[2] := 41;
  Request.NeighborCount := 1;
  Request.Neighbors[0].Frequency := 5950 + 33 * 5;
  Request.Neighbors[0].HasBssid := True;
  Request.Neighbors[0].Bssid[0] := $02;
  Request.Neighbors[0].Bssid[5] := $33;
  Request.Neighbors[0].HasShortSsid := True;
  Request.Neighbors[0].ShortSsid := $11223344;
  Request.Neighbors[0].Psd := PsdReserved;
  Check(PlanSixGhzScan(Scan, Channels, 3, Request, True, False), 'a 6 GHz scan is planned');
  Check((Scan.ShortSsidCount = 2) and (Scan.ShortSsids[0] = $D1E4A3EE) and (Scan.ShortSsids[1] = $11223344) and
    (Scan.BssidCount = 1), '6 GHz: the asked-for SSID''s short SSID, then the neighbour''s; its BSSID');
  Check((Scan.SsidLengths[0] = 4) and (Scan.SsidLengths[1] = 0), '6 GHz: the direct SSIDs line up with the short ones');
  Check(Scan.ChannelCount = 3, '6 GHz: channels with a neighbour and the preferred one');
  { 3 * 0 > 0 is false: the short SSID is taken first (bit 1 << 16). }
  Check(Scan.Channels[0].SixGhzFlags = (LongWord(1) shl 17), '6 GHz: channel 33 probes the neighbour''s short SSID');
  Check(Scan.Channels[1].SixGhzFlags = 0, '6 GHz: the preferred channel 37 probes by broadcast');
  Check(Scan.Channels[2].SixGhzFlags = UhbFlagForcePassive, '6 GHz: channel 41, nothing known there, listened to');
  Check(Scan.ChannelParameterFlags = 0, '6 GHz: SSIDs were asked for, so no PSC_NO_FILTER');
  Length := EncodeScanRequest(@Buffer[0], Scan);
  Base := IwlAt_iwl_scan_req_umac_v17_scan_params + IwlAt_iwl_scan_req_params_v17_channel_params +
    IwlAt_iwl_scan_channel_params_v7_channel_config;
  Check((Length = IwlSize_iwl_scan_req_umac_v17) and (GetLong(@Buffer[0], Base) = (LongWord(1) shl 17) or
    (LongWord(PhyBand6) shl 30)) and (Buffer[Base + IwlAt_iwl_scan_channel_cfg_umac_v5_psd_20] = $80),
    '6 GHz encoded: the bitmap, band 2 in bits 30-31, PSD reserved (-128)');
  Check((Scan.RequestSsidCount = 2) and Scan.RequestNamed and
    ((GetWord(@Buffer[0], IwlAt_iwl_scan_req_umac_v17_scan_params + IwlAt_iwl_scan_req_params_v17_general_params +
    IwlAt_iwl_scan_general_params_v11_flags) and IwlValue_IWL_UMAC_SCAN_GEN_FLAGS_V2_FORCE_PASSIVE) = 0),
    '6 GHz general flags from the request''s SSIDs (two), not the short SSIDs');
  { The broadcast SSID only, no neighbours: the non-preferred channels
    are left out (the request has an SSID), the preferred one probed by
    broadcast, not FORCE_PASSIVE in the general flags. }
  FillChar(Scan, SizeOf(Scan), 0);
  FillChar(Request, SizeOf(Request), 0);
  Scan.SsidCount := 1;
  Check(PlanSixGhzScan(Scan, Channels, 3, Request, True, False) and (Scan.ChannelCount = 1) and
    (Scan.Channels[0].Channel = 37) and (Scan.ChannelParameterFlags = ScanChannelFlagPscNoFilter),
    'a broadcast 6 GHz scan: only the preferred channel, PSC_NO_FILTER');
  EncodeScanRequest(@Buffer[0], Scan);
  Check((GetWord(@Buffer[0], IwlAt_iwl_scan_req_umac_v17_scan_params + IwlAt_iwl_scan_req_params_v17_general_params +
    IwlAt_iwl_scan_general_params_v11_flags) and IwlValue_IWL_UMAC_SCAN_GEN_FLAGS_V2_FORCE_PASSIVE) = 0,
    'a broadcast 6 GHz scan is not FORCE_PASSIVE (the broadcast SSID was asked for)');
  { A neighbour with unsolicited probe responses and a PSD: its channel
    carries UNSOLICITED_PROBE_RES and the PSD, its short SSID is not
    probed (only its BSSID). }
  FillChar(Scan, SizeOf(Scan), 0);
  FillChar(Request, SizeOf(Request), 0);
  Scan.SsidCount := 1;
  Request.NeighborCount := 2;
  Request.Neighbors[0].Frequency := 5950 + 33 * 5;
  Request.Neighbors[0].HasBssid := True;
  Request.Neighbors[0].Bssid[0] := $02;
  Request.Neighbors[0].Bssid[5] := $33;
  Request.Neighbors[0].HasShortSsid := True;
  Request.Neighbors[0].ShortSsid := $11223344;
  Request.Neighbors[0].UnsolicitedProbe := True;
  Request.Neighbors[0].Psd := 10;
  Request.Neighbors[1] := Request.Neighbors[0];
  Request.Neighbors[1].Bssid[5] := $34;
  Request.Neighbors[1].UnsolicitedProbe := False;
  Request.Neighbors[1].Psd := 14;
  Check(PlanSixGhzScan(Scan, Channels, 3, Request, True, False) and (Scan.Channels[0].Channel = 33) and
    (Scan.Channels[0].SixGhzFlags = (LongWord(1) or (LongWord(1) shl 16) or UhbFlagUnsolicitedProbeResponse)) and
    (Scan.Channels[0].Psd = 14), '6 GHz: unsolicited probe responses flagged, BSSID for that AP, the highest PSD');
  Check(UhbFlagUnsolicitedProbeResponse = IwlValue_IWL_UHB_CHAN_CFG_FLAG_UNSOLICITED_PROBE_RES,
    'IWL_UHB_CHAN_CFG_FLAG_UNSOLICITED_PROBE_RES');
  Check((ScanChannelFlagEbs = IwlValue_IWL_SCAN_CHANNEL_FLAG_EBS) and
    (ScanChannelFlagEbsAccurate = IwlValue_IWL_SCAN_CHANNEL_FLAG_EBS_ACCURATE) and
    (ScanChannelFlagCacheAdd = IwlValue_IWL_SCAN_CHANNEL_FLAG_CACHE_ADD) and
    (ScanChannelFlagEnableChannelOrder = IwlValue_IWL_SCAN_CHANNEL_FLAG_ENABLE_CHAN_ORDER) and
    (ScanChannelFlagPscNoFilter = IwlValue_IWL_SCAN_CHANNEL_FLAG_6G_PSC_NO_FILTER), 'IWL_SCAN_CHANNEL_FLAG_*');
end;

procedure TestLegacyCommands;
const
  Address: array[0..5] of Byte = ($02, $11, $22, $33, $44, $55);
  Pn: array[0..5] of Byte = (1, 2, 3, 4, 5, 6);
var
  Mac: TLegacyMacParameters;
  Station: TLegacyStationParameters;
  Key: array[0..15] of Byte;
  Sta: Integer;
begin
  FillChar(Mac, SizeOf(Mac), 0);
  Mac.Action := ActionModify;
  Move(Address, Mac.Address, 6);
  Move(Address, Mac.Bssid, 6);
  Mac.HasBssid := True;
  Mac.OfdmRates := $15;
  Mac.Qos := True;
  Mac.Associated := True;
  Mac.AssociationId := 7;
  Mac.BeaconInterval := 100;
  Mac.DtimPeriod := 3;
  CheckLength(EncodeMacContext(@Buffer[0], Mac), IwlSize_iwl_mac_ctx_cmd, 'MAC_CONTEXT_CMD');
  CheckLong(IwlAt_iwl_mac_ctx_cmd_mac_type, 5, 'MAC_CONTEXT mac_type (BSS station)');
  CheckByte(IwlAt_iwl_mac_ctx_cmd_bssid_addr + 5, $55, 'MAC_CONTEXT bssid_addr');
  CheckLong(IwlAt_iwl_mac_ctx_cmd_ofdm_rates, $15, 'MAC_CONTEXT ofdm_rates');
  CheckLong(IwlAt_iwl_mac_ctx_cmd_filter_flags, $04, 'MAC_CONTEXT filter_flags (associated: groups only)');
  CheckLong(IwlAt_iwl_mac_ctx_cmd_qos_flags, 1, 'MAC_CONTEXT qos_flags');
  CheckWord(IwlAt_iwl_mac_ctx_cmd_ac + 2 * IwlSize_iwl_ac_qos + IwlAt_iwl_ac_qos_edca_txop, 3008,
    'MAC_CONTEXT ac[VI].edca_txop in microseconds');
  Sta := IwlAt_iwl_mac_ctx_cmd_sta;
  CheckLong(Sta + IwlAt_iwl_mac_data_sta_is_assoc, 1, 'MAC_CONTEXT sta.is_assoc');
  CheckLong(Sta + IwlAt_iwl_mac_data_sta_bi, 100, 'MAC_CONTEXT sta.bi');
  CheckLong(Sta + IwlAt_iwl_mac_data_sta_dtim_interval, 300, 'MAC_CONTEXT sta.dtim_interval');
  CheckLong(Sta + IwlAt_iwl_mac_data_sta_assoc_id, 7, 'MAC_CONTEXT sta.assoc_id');
  CheckLength(EncodeBinding(@Buffer[0], ActionAdd, 0, 0), IwlSize_iwl_binding_cmd, 'BINDING_CONTEXT_CMD');
  CheckLong(IwlAt_iwl_binding_cmd_macs + 4, InvalidContext, 'BINDING macs[1] invalid');
  CheckLong(IwlAt_iwl_binding_cmd_phy, 0, 'BINDING phy');
  FillChar(Station, SizeOf(Station), 0);
  Station.Modify := True;
  Move(Address, Station.Address, 6);
  Station.AssociationId := 7;
  Station.ChannelWidth := 80;
  Station.Streams := 2;
  Station.AggregationSizeExponent := 3;
  Station.MpduDensity := 5;
  Station.Qos := True;
  CheckLength(EncodeAddStation(@Buffer[0], Station), IwlSize_iwl_mvm_add_sta_cmd, 'ADD_STA');
  CheckByte(IwlAt_iwl_mvm_add_sta_cmd_add_modify, 1, 'ADD_STA add_modify (modify)');
  CheckByte(IwlAt_iwl_mvm_add_sta_cmd_addr + 5, $55, 'ADD_STA addr');
  CheckLong(IwlAt_iwl_mvm_add_sta_cmd_station_flags, (2 shl 26) or (1 shl 28) or (3 shl 19) or (5 shl 23),
    'ADD_STA station_flags: 80 MHz, MIMO2, 64K A-MPDU, 4 us density');
  CheckWord(IwlAt_iwl_mvm_add_sta_cmd_assoc_id, 7, 'ADD_STA assoc_id');
  CheckByte(IwlAt_iwl_mvm_add_sta_cmd_sp_length, 128, 'ADD_STA sp_length');
  FillChar(Key, SizeOf(Key), $CD);
  CheckLength(EncodeAddStationKey(@Buffer[0], 3, 0, 1, 2, 4, True, @Key[0], 16, Pn), IwlSize_iwl_mvm_add_sta_key_cmd,
    'ADD_STA_KEY v3');
  CheckByte(IwlAt_iwl_mvm_add_sta_key_common_key_offset, 1, 'ADD_STA_KEY key_offset');
  CheckWord(IwlAt_iwl_mvm_add_sta_key_common_key_flags, 2 or (2 shl 8) or $4000,
    'ADD_STA_KEY key_flags: CCM, key id 2, multicast');
  CheckByte(IwlAt_iwl_mvm_add_sta_key_common_key, $CD, 'ADD_STA_KEY key');
  CheckByte(IwlAt_iwl_mvm_add_sta_key_common_rx_secur_seq_cnt + 2, 3, 'ADD_STA_KEY v3: PN byte 2 in place');
  EncodeAddStationKey(@Buffer[0], 2, 0, 1, 2, 4, True, @Key[0], 16, Pn);
  CheckByte(IwlAt_iwl_mvm_add_sta_key_common_rx_secur_seq_cnt + 4, 3, 'ADD_STA_KEY v2: the hole at 2-3');
  CheckLength(EncodeTxQueueConfig(@Buffer[0], 0, 15, 5, $1000, $2000), IwlSize_iwl_tx_queue_cfg_cmd, 'SCD_QUEUE_CFG');
  CheckByte(IwlAt_iwl_tx_queue_cfg_cmd_tid, 15, 'SCD_QUEUE_CFG tid');
  CheckLong(IwlAt_iwl_tx_queue_cfg_cmd_tfdq_addr, $2000, 'SCD_QUEUE_CFG tfdq_addr');
  CheckLength(EncodePhyContextV1(@Buffer[0], ActionAdd, 36, PhyBand5, PhyChannelMode80, ControlPosition(5180, 5210),
    3, 3), IwlSize_iwl_phy_context_cmd_v1, 'PHY_CONTEXT v3');
  CheckLong(IwlAt_iwl_phy_context_cmd_v1_ci + IwlAt_iwl_fw_channel_info_channel, 36, 'PHY_CONTEXT v3 ci.channel');
  CheckByte(IwlAt_iwl_phy_context_cmd_v1_ci + IwlAt_iwl_fw_channel_info_ctrl_pos, 1,
    'PHY_CONTEXT: 36 is the second below the centre of 36-48');
  CheckLong(IwlAt_iwl_phy_context_cmd_v1_tail + 4, (3 shl 1) or (2 shl 10) or (2 shl 12), 'PHY_CONTEXT v3 rxchain_info');
  Check((ControlPosition(5200, 5210) = 0) and (ControlPosition(5220, 5210) = 4) and
    (ControlPosition(5240, 5210) = 5), 'the control channel positions');
  Check(EncodeTlcConfigV3(@Buffer[0], 3, 0, SampleTlc) = 28,
    'TLC_MNG_CONFIG v3 is 28 bytes');
  CheckWord(20, 3895, 'TLC v3 max_mpdu_len');
end;

{ The firmware files without the MLD interface list the versions the
  legacy path encodes. }
procedure TestLegacyFirmwareVersions(const Folder: string);
var
  Data: TBytes;
  Image: ^TFirmwareImage;
  Stream: TFileStream;
  Name: string;
  Api: Integer;
begin
  New(Image);
  for Api in [59, 66, 72, 74] do
  begin
    Name := IncludeTrailingPathDelimiter(Folder) + 'intel/iwlwifi/iwlwifi-ty-a0-gf-a0-' + IntToStr(Api) + '.ucode';
    if not FileExists(Name) then
    begin
      WriteLn('skip ', Name, ' (make wifi-firmware)');
      Continue;
    end;
    Stream := TFileStream.Create(Name, fmOpenRead);
    SetLength(Data, Stream.Size);
    Stream.ReadBuffer(Data[0], Stream.Size);
    Stream.Free;
    ParseFirmwareFile(@Data[0], Length(Data), Image^);
    Check(Image^.Valid and not HasCapability(Image^, CapabilityMldApi), 'ucode ' + IntToStr(Api) +
      ': no MLD interface');
    Check((CommandVersion(Image^, GroupLong, CommandMacContext, 0) = 5) and
      (CommandVersion(Image^, GroupLong, CommandBindingContext, 0) = 2) and
      (CommandVersion(Image^, GroupLong, CommandAddStation, 0) = 12) and
      (CommandVersion(Image^, GroupLong, CommandAddStationKey, 0) in [2, 3]) and
      (CommandVersion(Image^, GroupLong, CommandRemoveStation, 0) = 2),
      'ucode ' + IntToStr(Api) + ': MAC_CONTEXT 5, BINDING 2, ADD_STA 12, ADD_STA_KEY 2/3, REMOVE_STA 2');
    Check(CommandVersion(Image^, GroupLong, CommandScanRequest, 0) in [14, 15],
      'ucode ' + IntToStr(Api) + ': SCAN_REQ_UMAC 14 or 15 (the v17 layout)');
    Check(CommandVersion(Image^, GroupLong, CommandPhyContext, 0) in [3, 4],
      'ucode ' + IntToStr(Api) + ': PHY_CONTEXT 3 or 4');
    Check(CommandVersion(Image^, GroupDataPath, CommandTlcConfig, 0) in [3, 4],
      'ucode ' + IntToStr(Api) + ': TLC_MNG_CONFIG 3 or 4');
  end;
  Dispose(Image);
end;

procedure TestIntelLayouts;
begin
  TestLegacyCommands;
  TestWakeCommands;
  TestLegacyFirmwareVersions(GetEnvironmentVariable('HOME') + '/Downloads/sources/linux-firmware');
  TestSixGhzPlanning;
  TestStationCommands;
  TestScanLayout;
  TestRegulatory;
  TestReorder;
  TestBlockAckCommands;
end;

end.
