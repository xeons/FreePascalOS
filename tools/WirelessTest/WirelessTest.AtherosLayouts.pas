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

unit WirelessTest.AtherosLayouts;

{ The ath10k port's byte layouts against Linux 7.3.7's structures: every
  WMI-TLV command the station sends (wmi-tlv.c's _op_gen_* with
  wmi-tlv.h's and wmi.h's structures, field by field), the TLV checks of
  the events (wmi_tlv_policies), and HTT's transmit messages (htt.h's
  ath10k_htt_txbuf_32, htt_mgmt_tx_desc, the ring and aggregation
  set-up). The expected bytes are written out per field. }

{$mode objfpc}{$H+}

interface

procedure TestAtherosLayouts;

implementation

uses
  SysUtils,
  TestChecks,
  AtherosWireless.WmiConstants,
  AtherosWireless.WmiCommands,
  AtherosWireless.WmiPeerCommands,
  AtherosWireless.WmiEvents,
  AtherosWireless.HttMessages;

{ A le32 as hex. }
function L32(Value: LongWord): string;
begin
  Result := IntToHex(Value and $FF, 2) + IntToHex((Value shr 8) and $FF, 2) + IntToHex((Value shr 16) and $FF, 2) +
    IntToHex(Value shr 24, 2);
end;

function L16(Value: Word): string;
begin
  Result := IntToHex(Value and $FF, 2) + IntToHex(Value shr 8, 2);
end;

{ A TLV header: struct wmi_tlv, the length first, then the tag. }
function T(Tag, Length: Word): string;
begin
  Result := L16(Length) + L16(Tag);
end;

function Zeros(Count: Integer): string;
begin
  Result := StringOfChar('0', Count * 2);
end;

const
  Address1 = '001122334455';
  Address2 = '0A0B0C0D0E0F';

var
  Buffer: array[0..2047] of Byte;

procedure SetAddress(out Address: TWmiAddress; const Hex: string);
var
  Bytes: TByteArray;
begin
  Bytes := HexToBytes(Hex);
  Move(Bytes[0], Address[0], 6);
end;

procedure TestInit;
var
  Parameters: TWmiInitParameters;
  Count: Integer;
  Config: string;
begin
  FillChar(Parameters, SizeOf(Parameters), 0);
  Parameters.RxFullReorder := True;
  Parameters.TransmitDataAckRssi := True;
  Parameters.ExtendedAddress := True;
  Parameters.ChunkCount := 1;
  Parameters.Chunks[0].RequestId := 2;
  Parameters.Chunks[0].Address := $123456000;
  Parameters.Chunks[0].Length := $8000;
  Count := BuildInit(@Buffer[0], Parameters);
  { wmi_tlv_resource_config, 44 words: num_vdevs, num_peers, offload
    peers and reorder buffers (RX_FULL_REORDER), num_peer_keys,
    num_tids, ast_skid_limit, tx/rx chain masks, rx_timeout_pri[4],
    rx_decap_mode, scan_max_pending_reqs, bmiss and roam offload vdevs,
    roam_offload_max_ap_profiles, three mcast fields, tx_dbg_log_size,
    num_wds_entries, dma_burst_size, mac_aggr_delim, rx_skip_defrag...,
    vow_config, gtk_offload_max_vdev, num_msdu_desc, max_frag_entries,
    num_tdls_vdevs, num_tdls_conn_table_entries,
    beacon_tx_offload_max_vdev, num_multicast_filter_entries,
    num_wow_filters, num_keep_alive_pattern, keep_alive_pattern_size,
    the two TDLS concurrent limits, wmi_send_separate, three OCB fields,
    host_capab. }
  Config := L32(4) + L32(33) + L32(4) + L32(4) + L32(2) + L32(66) + L32($10) + L32(7) + L32(7) + L32($64) +
    L32($64) + L32($64) + L32($28) + L32(1) + L32(4) + L32(4) + L32(4) + L32(8) + Zeros(12) + L32($400) +
    L32($20) + Zeros(16) + L32(2) + L32(1056) + L32(2) + L32(1) + L32($20) + L32(2) + L32(5) + L32(22) + L32(6) +
    L32(0) + L32(1) + L32(1) + Zeros(16) + L32($200 or $40000);
  Check(Length(Config) = 176 * 2, 'ath10k layout resource config is 176 bytes');
  CheckBytes(@Buffer[0], Count, T($4A, 28) + L32($01000000) + L32(53) + L32($5F414351) + L32($4C4D) + L32(0) + L32(0) +
    L32(1) + T($4B, 176) + Config + T($12, 20) + T($4C, 16) + L32(2) + L32($23456000) + L32($8000) + L32(1),
    'ath10k layout init (init_cmd, resource_config, host memory chunk with ptr_high)');
end;

procedure TestScans;
var
  Scan: TWmiScanParameters;
  Count: Integer;
  Channels: array[0..0] of TWmiChannel;
begin
  InitializeScanParameters(Scan);
  Scan.VdevId := 1;
  Scan.ChannelCount := 2;
  Scan.Channels[0] := 2412;
  Scan.Channels[1] := 5180;
  Scan.SsidCount := 1;
  Scan.SsidLengths[0] := 2;
  Scan.Ssids[0, 0] := Ord('a');
  Scan.Ssids[0, 1] := Ord('b');
  Scan.ElementsLength := 3;
  Scan.Elements[0] := 1;
  Scan.Elements[1] := 1;
  Scan.Elements[2] := 2;
  Count := BuildStartScan(@Buffer[0], Scan);
  { wmi_start_scan_common (15 words, scan_ctrl_flags with
    WMI_SCAN_FILTER_PROBE_REQ inverted), burst_duration_ms, num_channels,
    num_bssids, num_ssids, ie_len, num_probes 3, mac_addr, mac_mask; the
    channels, wmi_ssid (36 bytes), wmi_mac_addr, the IEs to 4 bytes. }
  CheckBytes(@Buffer[0], Count, T($4D, 100) + L32($A000) + L32($A001) + L32(1) + L32(1) + L32($11F) + L32(50) +
    L32(150) + L32(50) + L32(500) + L32(0) + L32(0) + L32(0) + L32(20000) + L32(5) + L32($30) + L32(0) + L32(2) +
    L32(1) + L32(1) + L32(3) + L32(3) + Zeros(8) + Zeros(8) + T($10, 8) + L32(2412) + L32(5180) + T($13, 36) +
    L32(2) + '6162' + Zeros(30) + T($13, 8) + 'FFFFFFFFFFFF0000' + T($11, 4) + '01010200',
    'ath10k layout start scan');
  Count := BuildStopScan(@Buffer[0], 1, 0, 2);
  { wmi_stop_scan_cmd: scan_req_id, scan_id, req_type, vdev_id. }
  CheckBytes(@Buffer[0], Count, T($4E, 16) + L32($A001) + L32($A000) + L32(0) + L32(2), 'ath10k layout stop scan');
  FillChar(Channels, SizeOf(Channels), 0);
  Channels[0].Frequency := 5180;
  Channels[0].CenterFrequency1 := 5190;
  Channels[0].Mode := Mode11NaHt40;
  Channels[0].Passive := True;
  Channels[0].AllowHt := True;
  Channels[0].Ht40Plus := True;
  Channels[0].Radar := True;
  Channels[0].MinimumPower := 0;
  Channels[0].MaximumPower := 46;
  Channels[0].MaximumRegulatoryPower := 46;
  Channels[0].MaximumAntennaGain := 0;
  Count := BuildScanChannelList(@Buffer[0], Channels, 1);
  { wmi_tlv_scan_chan_list_cmd, then an array of wmi_channel TLVs: mhz,
    band_center_freq1, band_center_freq2, mode in the flags' low byte,
    min/max/reg power and reg_classid, antenna_max, max_tx_power. }
  CheckBytes(@Buffer[0], Count, T($4F, 4) + L32(1) + T($12, 28) + T($50, 24) + L32(5180) + L32(5190) + L32(0) +
    L32(6 or $40 or $80 or $800 or $400) + '002E2E00' + '002E0000', 'ath10k layout scan channel list');
  Count := BuildScanProbeRequestOui(@Buffer[0], $001122);
  CheckBytes(@Buffer[0], Count, T($15D, 4) + L32($001122), 'ath10k layout probe request OUI');
end;

procedure TestPdevAndVdev;
var
  Count: Integer;
  Address: TWmiAddress;
  Channel: TWmiChannel;
begin
  SetAddress(Address, Address1);
  { wmi_tlv_pdev_set_rd_cmd: pdev_id, regd, regd_2ghz, regd_5ghz,
    conform_limit_2ghz, conform_limit_5ghz. }
  Count := BuildPdevSetRegulatoryDomain(@Buffer[0], $6A, $6A, $6A, $10, $10);
  CheckBytes(@Buffer[0], Count, T($51, 24) + L32(0) + L32($6A) + L32($6A) + L32($6A) + L32($10) + L32($10),
    'ath10k layout pdev set regdomain');
  Count := BuildPdevSetParameter(@Buffer[0], PdevBurstEnable, 1);
  CheckBytes(@Buffer[0], Count, T($52, 12) + L32(0) + L32($30) + L32(1), 'ath10k layout pdev set param');
  { wmi_tlv_pdev_suspend: pdev_id, opt; wmi_tlv_pdev_resume: pdev_id. }
  Count := BuildPdevSuspend(@Buffer[0], 1);
  CheckBytes(@Buffer[0], Count, T($73, 8) + L32(0) + L32(1), 'ath10k layout pdev suspend');
  Count := BuildPdevResume(@Buffer[0]);
  CheckBytes(@Buffer[0], Count, T($74, 4) + L32(0), 'ath10k layout pdev resume');
  Count := BuildPdevSetQuietMode(@Buffer[0], 100, 30, 10, 1);
  CheckBytes(@Buffer[0], Count, T($55, 20) + L32(0) + L32(100) + L32(30) + L32(10) + L32(1),
    'ath10k layout pdev quiet mode (vdev 0)');
  Count := BuildAdaptiveOcs(@Buffer[0], True);
  CheckBytes(@Buffer[0], Count, T($CF, 4) + L32(1), 'ath10k layout adaptive OCS');
  Count := BuildEcho(@Buffer[0], WmiBarrierEchoValue);
  CheckBytes(@Buffer[0], Count, T($95, 4) + L32($0BA991E9), 'ath10k layout echo');
  { wmi_vdev_create_cmd: vdev_id, vdev_type, vdev_subtype, mac. }
  Count := BuildVdevCreate(@Buffer[0], 0, VdevTypeStation, VdevSubtypeNone, Address);
  CheckBytes(@Buffer[0], Count, T($56, 20) + L32(0) + L32(2) + L32(0) + Address1 + '0000', 'ath10k layout vdev create');
  Count := BuildVdevId(@Buffer[0], TagVdevDelete, 3);
  CheckBytes(@Buffer[0], Count, T($57, 4) + L32(3), 'ath10k layout vdev delete');
  Count := BuildVdevId(@Buffer[0], TagVdevStop, 3);
  CheckBytes(@Buffer[0], Count, T($5D, 4) + L32(3), 'ath10k layout vdev stop');
  Count := BuildVdevId(@Buffer[0], TagVdevDown, 3);
  CheckBytes(@Buffer[0], Count, T($5E, 4) + L32(3), 'ath10k layout vdev down');
  FillChar(Channel, SizeOf(Channel), 0);
  Channel.Frequency := 2437;
  Channel.CenterFrequency1 := 2437;
  Channel.Mode := Mode11NgHt20;
  Channel.AllowHt := True;
  Channel.MaximumPower := 40;
  Channel.MaximumRegulatoryPower := 40;
  Channel.MaximumAntennaGain := 3;
  { wmi_tlv_vdev_start_cmd: vdev_id, requestor_id, bcn_intval,
    dtim_period, flags, wmi_ssid (36), bcn_tx_rate, bcn_tx_power,
    num_noa_descr, disable_hw_ack; the channel; an empty NoA array. }
  Count := BuildVdevStart(@Buffer[0], 0, 100, 1, True, Channel);
  CheckBytes(@Buffer[0], Count, T($58, 72) + L32(0) + L32(0) + L32(100) + L32(1) + L32(2) + Zeros(36) + Zeros(16) +
    T($50, 24) + L32(2437) + L32(2437) + L32(0) + L32(5 or $800) + '00282800' + '03280000' + T($12, 0),
    'ath10k layout vdev start (PMF)');
  { wmi_vdev_up_cmd: vdev_id, vdev_assoc_id, bssid. }
  Count := BuildVdevUp(@Buffer[0], 0, 5, Address);
  CheckBytes(@Buffer[0], Count, T($5C, 16) + L32(0) + L32(5) + Address1 + '0000', 'ath10k layout vdev up');
  Count := BuildVdevSetParameter(@Buffer[0], 0, VdevTransmitEncapsulation, 1);
  CheckBytes(@Buffer[0], Count, T($5F, 12) + L32(0) + L32($30) + L32(1), 'ath10k layout vdev set param');
end;

procedure TestPeersAndKeys;
var
  Count: Integer;
  Address: TWmiAddress;
  Key: TWmiKeyParameters;
  Association: TWmiPeerAssociation;
  Index: Integer;
begin
  SetAddress(Address, Address2);
  { wmi_tlv_peer_create_cmd: vdev_id, peer_addr, peer_type. }
  Count := BuildPeerCreate(@Buffer[0], 0, Address, PeerTypeDefault);
  CheckBytes(@Buffer[0], Count, T($61, 16) + L32(0) + Address2 + '0000' + L32(0), 'ath10k layout peer create');
  Count := BuildPeerDelete(@Buffer[0], 0, Address);
  CheckBytes(@Buffer[0], Count, T($62, 12) + L32(0) + Address2 + '0000', 'ath10k layout peer delete');
  { wmi_peer_flush_tids_cmd: vdev_id, peer_macaddr, peer_tid_bitmap. }
  Count := BuildPeerFlushTids(@Buffer[0], 0, Address, $FFFFFFFF);
  CheckBytes(@Buffer[0], Count, T($63, 16) + L32(0) + Address2 + '0000' + L32($FFFFFFFF), 'ath10k layout peer flush');
  { wmi_peer_set_param_cmd: vdev_id, peer_macaddr, param_id, value. }
  Count := BuildPeerSetParameter(@Buffer[0], 0, Address, PeerAuthorize, 1);
  CheckBytes(@Buffer[0], Count, T($64, 20) + L32(0) + Address2 + '0000' + L32(3) + L32(1), 'ath10k layout peer set param');
  { wmi_vdev_install_key_cmd: vdev_id, peer_macaddr, key_idx, key_flags,
    key_cipher, three wmi_key_seq_counter, wpi rsc and tsc (16 each),
    key_len, key_txmic_len, key_rxmic_len; the key to 4 bytes. }
  FillChar(Key, SizeOf(Key), 0);
  Key.VdevId := 0;
  Key.KeyIndex := 1;
  Key.KeyFlags := KeyGroup;
  Key.Cipher := CipherTkip;
  Key.KeyLength := 32;
  Key.TransmitMicLength := 8;
  Key.ReceiveMicLength := 8;
  Key.Address := Address;
  Key.HasKey := True;
  for Index := 0 to 31 do
    Key.Key[Index] := Index;
  Count := BuildVdevInstallKey(@Buffer[0], Key);
  CheckBytes(@Buffer[0], Count, T($60, 92) + L32(0) + Address2 + '0000' + L32(1) + L32(1) + L32(2) + Zeros(24) +
    Zeros(32) + L32(32) + L32(8) + L32(8) + T($11, 32) + '000102030405060708090A0B0C0D0E0F' +
    '101112131415161718191A1B1C1D1E1F', 'ath10k layout install key (TKIP group)');
  { DISABLE_KEY of a pairwise key: cipher NONE, no key data, key_len
    kept (the array zero). }
  Key.KeyFlags := KeyPairwise;
  Key.Cipher := CipherNone;
  Key.KeyLength := 13;
  Key.TransmitMicLength := 0;
  Key.ReceiveMicLength := 0;
  Key.HasKey := False;
  Count := BuildVdevInstallKey(@Buffer[0], Key);
  CheckBytes(@Buffer[0], Count, T($60, 92) + L32(0) + Address2 + '0000' + L32(1) + L32(0) + L32(0) + Zeros(56) +
    L32(13) + L32(0) + L32(0) + T($11, 16) + Zeros(16), 'ath10k layout install key (disable, key_len to 4)');
  { wmi_tlv_peer_assoc_cmd: mac_addr, vdev_id, new_assoc, assoc_id,
    flags, caps, listen_intval, ht_caps, max_mpdu, mpdu_density,
    rate_caps, nss, vht_caps, phy_mode, ht_info[2], num_legacy_rates,
    num_ht_rates; the legacy and HT rate arrays; wmi_vht_rate_set. }
  FillChar(Association, SizeOf(Association), 0);
  Association.Address := Address;
  Association.VdevId := 0;
  Association.AssociationId := 7;
  Association.Flags := PeerFlagAuthenticated or PeerFlagQos;
  Association.Capabilities := $431;
  Association.ListenInterval := 10;
  Association.HtCapabilities := $1EF;
  Association.MaximumMpdu := $FFFF;
  Association.MpduDensity := 8;
  Association.RateCapabilities := RateCapabilityHt;
  Association.SpatialStreams := 2;
  Association.VhtCapabilities := $338001B2;
  Association.PhyMode := Mode11AcVht80;
  Association.LegacyRateCount := 5;
  for Index := 0 to 4 do
    Association.LegacyRates[Index] := 10 + Index;
  Association.HtRateCount := 2;
  Association.HtRates[0] := 0;
  Association.HtRates[1] := 1;
  Association.VhtReceiveMaximumRate := 867;
  Association.VhtReceiveMcsSet := $FFFA;
  Association.VhtTransmitMaximumRate := 867;
  Association.VhtTransmitMcsSet := $FFFA;
  Count := BuildPeerAssociate(@Buffer[0], Association);
  CheckBytes(@Buffer[0], Count, T($65, 76) + Address2 + '0000' + L32(0) + L32(1) + L32(7) + L32(3) + L32($431) +
    L32(10) + L32($1EF) + L32($FFFF) + L32(8) + L32(8) + L32(2) + L32($338001B2) + L32(10) + Zeros(8) + L32(5) +
    L32(2) + T($11, 8) + '0A0B0C0D0E000000' + T($11, 4) + '00010000' + T($66, 16) + L32(867) + L32($FFFA) +
    L32(867) + L32($FFFA), 'ath10k layout peer assoc');
end;

procedure TestStation;
var
  Count: Integer;
  Address: TWmiAddress;
  Wmm: TWmiWmmParameters;
  Index: Integer;
  Expected: string;
begin
  SetAddress(Address, Address2);
  Count := BuildStaPowerSaveMode(@Buffer[0], 0, StaPowerSaveModeEnabled);
  CheckBytes(@Buffer[0], Count, T($6C, 8) + L32(0) + L32(1), 'ath10k layout sta powersave mode');
  Count := BuildStaPowerSaveParameter(@Buffer[0], 0, StaPowerSaveInactivityTime, 200);
  CheckBytes(@Buffer[0], Count, T($6D, 12) + L32(0) + L32(3) + L32(200), 'ath10k layout sta powersave param');
  { wmi_tlv_sta_keepalive_cmd: vdev_id, enabled, method, interval; the
    ARP response (src_ip4_addr, dest_ip4_addr, dest_mac_addr) zero. }
  Count := BuildStaKeepAlive(@Buffer[0], 0, 1, StaKeepAliveMethodNullFrame, 30);
  CheckBytes(@Buffer[0], Count, T($7F, 16) + L32(0) + L32(1) + L32(1) + L32(30) + T($80, 16) + Zeros(16),
    'ath10k layout sta keepalive');
  { wmi_tlv_vdev_set_wmm_cmd: vdev_id and four wmi_tlv_vdev_wmm_params
    (dummy, cwmin, cwmax, aifs, txop, acm, no_ack) in BE, BK, VI, VO. }
  for Index := 0 to 3 do
  begin
    Wmm[Index].ContentionWindowMinimum := 15 + Index;
    Wmm[Index].ContentionWindowMaximum := 1023;
    Wmm[Index].Aifs := 2 + Index;
    Wmm[Index].Txop := 94 * Index;
    Wmm[Index].Acm := 0;
    Wmm[Index].NoAck := Index and 1;
  end;
  Count := BuildVdevSetWmm(@Buffer[0], 0, Wmm);
  Expected := T($C7, 116) + L32(0);
  for Index := 0 to 3 do
    Expected := Expected + L32(0) + L32(15 + Index) + L32(1023) + L32(2 + Index) + L32(94 * Index) + L32(0) +
      L32(Index and 1);
  CheckBytes(@Buffer[0], Count, Expected, 'ath10k layout vdev set wmm');
  { wmi_sta_uapsd_auto_trig_cmd_fixed_param: vdev_id, peer_macaddr,
    num_ac; the array of wmi_sta_uapsd_auto_trig_param (wmm_ac,
    user_priority, service, suspend and delay intervals). }
  Count := BuildStaUapsdAutoTrigger(@Buffer[0], 0, Address, 3, 7);
  CheckBytes(@Buffer[0], Count, T($79, 16) + L32(0) + Address2 + '0000' + L32(1) + T($12, 24) + T($7A, 20) + L32(3) +
    L32(7) + L32(0) + L32($FFFFFFFF) + L32($FFFFFFFF), 'ath10k layout sta uapsd auto trigger');
end;

procedure TestEventChecks;
var
  Bytes: TByteArray;

  function Checked(const Hex: string): Integer;
  begin
    Bytes := HexToBytes(Hex);
    Result := CheckTlvs(@Bytes[0], Length(Bytes));
  end;

begin
  { ath10k_wmi_tlv_iter: the header must fit, the length fit, and the
    policy tags be at least their structure's size. }
  Check(Checked(T($24, 24) + Zeros(24)) = WmiEventOk, 'ath10k layout scan event 24 bytes passes');
  Check(Checked(T($24, 20) + Zeros(20)) = WmiEventInvalid, 'ath10k layout scan event 20 bytes fails');
  Check(Checked(T($24, 24) + Zeros(23)) = WmiEventInvalid, 'ath10k layout TLV longer than the event fails');
  Check(Checked(T($11, 0) + '0000') = WmiEventInvalid, 'ath10k layout short header fails');
  Check(Checked(T($11, 0)) = WmiEventOk, 'ath10k layout empty byte array passes');
  Check(Checked(T($20, 100) + Zeros(100)) = WmiEventInvalid, 'ath10k layout service ready under 104 bytes fails');
  Check(Checked(T($20, 104) + Zeros(104)) = WmiEventOk, 'ath10k layout service ready of 104 bytes (sizeof wmi_tlv_svc_rdy_ev) passes');
  Check(Checked(T($2C, 40) + Zeros(40)) = WmiEventOk, 'ath10k layout mgmt rx header 40 bytes passes');
  Check(Checked(T($23, 32) + Zeros(32)) = WmiEventInvalid, 'ath10k layout ready under 36 bytes fails');
  Check(Checked(T($E6, 16) + Zeros(16)) = WmiEventInvalid, 'ath10k layout tx pause under 20 bytes fails');
  { The policies of tags the station does not read. }
  Check(Checked(T($44, 28) + Zeros(28)) = WmiEventInvalid, 'ath10k layout TIM info under 32 bytes fails');
  Check(Checked(T($44, 32) + Zeros(32)) = WmiEventOk, 'ath10k layout TIM info 32 bytes passes');
  Check(Checked(T($45, 64) + Zeros(64)) = WmiEventInvalid, 'ath10k layout P2P NoA info under 68 bytes fails');
  Check(Checked(T($31, 12) + Zeros(12)) = WmiEventInvalid, 'ath10k layout WoW event info under 16 bytes fails');
  Check(Checked(T($DE, 4) + Zeros(4)) = WmiEventInvalid, 'ath10k layout beacon tx status under 8 bytes fails');
  Check(Checked(T($43, 0)) = WmiEventInvalid, 'ath10k layout SWBA under 4 bytes fails');
  Check(Checked(T($104, 0)) = WmiEventInvalid, 'ath10k layout diag data under 4 bytes fails');
  Check(Checked(T($DF, 0)) = WmiEventInvalid, 'ath10k layout P2P NoA event under 4 bytes fails');
end;

{ wmi_tlv_svc_rdy_ev, hal_reg_capabilities, the service bitmap and one
  wlan_host_mem_req, each behind struct wmi_tlv (length, then tag), as
  ath10k_wmi_tlv_op_pull_svc_rdy_ev reads them; the memory requests are
  the last array of structures, the service bitmap the first array of
  words. }
procedure TestServiceReadyEvent;
var
  Bytes: TByteArray;
  Ready: TWmiServiceReady;
  Refusal: TWmiTlvRefusal;
begin
  Bytes := HexToBytes(T($20, 104) + L32($1234) + L32($01000000) + L32(53) + L32($5F414351) + L32($4C4D) + L32(0) +
    L32(0) + L32(7) + L32(0) + L32(1) + L32($1EF) + L32($338001B2) + L32($FFFA) + L32(0) + L32(30) + L32($20) +
    L32(0) + L32(0) + L32(1) + Zeros(28) +
    T($21, 36) + L32($6A) + Zeros(16) + L32(1) + L32(14) + L32(36) + L32(165) +
    T($10, 16) + 'FF000000' + Zeros(12) + T($12, 0) +
    T($12, 20) + T($22, 16) + L32(1) + L32(64) + L32(2) + L32(3) +
    T($10, 4) + Zeros(4));
  Check((ParseServiceReady(@Bytes[0], Length(Bytes), Ready) = WmiEventOk) and (Ready.FirmwareBuild = $1234) and
    (Ready.RfChainCount = 1) and (Ready.HtCapabilities = $1EF) and (Ready.MaximumTransmitPower = 30) and
    (Ready.SystemCapabilities = $20) and (Ready.AnnouncedMemoryRequests = 1) and (Ready.EepromRegulatoryDomain = $6A) and
    (Ready.High5GhzChannel = 165) and (Ready.ServiceBitmapLength = 16) and (Ready.ServiceBitmap[0] = $FF) and
    (Ready.MemoryRequestCount = 1) and (Ready.MemoryRequests[0].RequestId = 1) and
    (Ready.MemoryRequests[0].UnitSize = 64) and (Ready.MemoryRequests[0].UnitInfo = 2) and
    (Ready.MemoryRequests[0].UnitCount = 3), 'ath10k service ready event (length, then tag): every field');
  Bytes := HexToBytes(T($20, 100) + Zeros(100));
  Check((ExplainTlvs(@Bytes[0], Length(Bytes), Refusal) = WmiEventInvalid) and (Refusal.Tag = $20) and
    (Refusal.Length = 100) and (Refusal.Minimum = 104) and (Refusal.Offset = 4),
    'ath10k service ready under 104 bytes: the refusal names tag 32, length 100, minimum 104');
  Bytes := HexToBytes(T($21, 36) + Zeros(36));
  Check((ParseServiceReady(@Bytes[0], Length(Bytes), Ready) = WmiEventProtocol) and
    (Ready.MissingParts = ServiceReadyPartEvent or ServiceReadyPartBitmap or ServiceReadyPartMemoryRequests),
    'ath10k service ready without the event, bitmap or requests: EPROTO, the parts named');
end;

procedure TestHtt;
var
  Count: Integer;
  Description: TTransmitDescription;
  Frame: array[0..39] of Byte;
  Index: Integer;
begin
  Count := BuildVersionRequest(@Buffer[0]);
  CheckBytes(@Buffer[0], Count, '00000000', 'ath10k layout HTT version request');
  Count := BuildAggregationConfiguration(@Buffer[0], HttMaximumAmpdu, HttMaximumAmsdu);
  CheckBytes(@Buffer[0], Count, '054003', 'ath10k layout HTT aggregation config');
  { htt_rx_ring_setup_hdr (num_rings, rsvd0), htt_rx_ring_setup_ring32:
    fw_idx_shadow_reg_paddr, rx_ring_base_paddr, rx_ring_len,
    rx_ring_bufsize, flags (all 16), fw_idx_init_val, the ten
    htt_rx_desc_v1 offsets in 4-byte words. }
  Count := BuildReceiveRingConfiguration(@Buffer[0], $1000, $2000, 2048, 5);
  CheckBytes(@Buffer[0], Count, '02010000' + L32($1000) + L32($2000) + L16(2048) + L16(2048) + L16($FFFF) + L16(5) +
    L16(59) + L16(75) + L16(21) + L16(31) + L16(3) + L16(20) + L16(6) + L16(10) + L16(1) + L16(2),
    'ath10k layout HTT rx ring config');
  { ath10k_htt_txbuf_32: frags[2] (paddr, len), the HTC header (eid,
    flags 0, len = cmd_hdr + cmd_tx + prefetch), cmd_hdr TX_FRM, cmd_tx:
    flags0 (MAC_HDR_PRESENT, NO_ENCRYPT, pkt type), flags1 (vdev, ext
    tid, POSTPONED), len, id, frags_paddr, peerid. }
  FillChar(Description, SizeOf(Description), 0);
  Description.Endpoint := 2;
  Description.Mode := TransmitModeNativeWifi;
  Description.NoEncrypt := True;
  Description.VdevId := 0;
  Description.Tid := 5;
  Description.FrameLength := 100;
  Description.MsduId := 7;
  Description.FrameAddress := $5040;
  Description.BufferAddress := $5000;
  Description.PrefetchLength := PrefetchLength(100);
  Check(Description.PrefetchLength = 52, 'ath10k layout prefetch min(50, len) to 4');
  Check(PrefetchLength(30) = 32, 'ath10k layout prefetch of a short frame');
  BuildTransmitBuffer(@Buffer[0], Description);
  CheckBytes(@Buffer[0], HttTransmitBufferBytes, L32($5040) + L32(100) + L32(0) + L32(0) + '0200' + L16(16 + 52) +
    '00000000' + '01' + '25' + L16(5 shl 6 or $800) + L16(100) + L16(7) + L32($5000) + L32($FFFF),
    'ath10k layout HTT TX_FRM native wifi');
  Description.Mode := TransmitModeManagement;
  Description.NoEncrypt := False;
  Description.Tid := TidManagement;
  Description.HasFrequency := True;
  Description.Frequency := 0;
  BuildTransmitBuffer(@Buffer[0], Description);
  CheckBytes(@Buffer[0], HttTransmitBufferBytes, Zeros(16) + '0200' + L16(16 + 52) + '00000000' + '01' + '61' +
    L16(17 shl 6 or $800) + L16(100) + L16(7) + L32($5040) + L16($FFFF) + L16(0),
    'ath10k layout HTT TX_FRM management (frags_paddr the frame, offchan peer and freq)');
  { htt_cmd_hdr MGMT_TX, htt_mgmt_tx_desc: pad, msdu_paddr, desc_id, len,
    vdev_id, hdr[32], the qca99x0 rate word. }
  for Index := 0 to High(Frame) do
    Frame[Index] := Index;
  BuildManagementTransmit(@Buffer[0], $6040, 9, 40, 1, @Frame[0]);
  CheckBytes(@Buffer[0], HttManagementTransmitBytes, '07000000' + L32($6040) + L32(9) + L32(40) + L32(1) +
    '000102030405060708090A0B0C0D0E0F101112131415161718191A1B1C1D1E1F' + L32(0), 'ath10k layout HTT MGMT_TX');
end;

procedure TestAtherosLayouts;
begin
  TestInit;
  TestScans;
  TestPdevAndVdev;
  TestPeersAndKeys;
  TestStation;
  TestEventChecks;
  TestServiceReadyEvent;
  TestHtt;
end;

end.
