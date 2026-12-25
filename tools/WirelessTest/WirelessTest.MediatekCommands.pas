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
  The MediaTek driver's MCU messages and descriptors against mt76's own
  layouts (WirelessTest.MediatekLayouts.inc, written by
  make-mt76-layouts.py from Linux's mt76 sources): the TXD and MCU
  headers, the RXD, each command's length and the fields it fills, the
  station record's TLV nesting, the scan request and its done event,
  remain-on-channel, the data path's TXD/TXP, received frames and the
  transmit-free report; and the download plan of linux-firmware's real
  files (each region's start command and its 4 KiB chunks).
}
unit WirelessTest.MediatekCommands;

{$mode objfpc}{$H+}
{$pointermath on}

interface

procedure TestMediatekCommands(const Folder: string);

implementation

uses
  SysUtils,
  Classes,
  TestChecks,
  MediatekWireless.FirmwareFile,
  MediatekWireless.Messages,
  MediatekWireless.Commands,
  MediatekWireless.MacDescriptors;

{$i WirelessTest.MediatekLayouts.inc}

var
  Buffer: array[0..4095] of Byte;

procedure Clear;
begin
  FillChar(Buffer, SizeOf(Buffer), 0);
end;

procedure CheckByte(Offset: Integer; Expected: Byte; const Name: string);
begin
  Check(Buffer[Offset] = Expected, Name + ' (at ' + IntToStr(Offset) + ': ' + IntToStr(Buffer[Offset]) + ')');
end;

procedure CheckWord(Offset: Integer; Expected: Word; const Name: string);
begin
  Check(GetWord(@Buffer[0], Offset) = Expected, Name + ' (at ' + IntToStr(Offset) + ': ' +
    IntToStr(GetWord(@Buffer[0], Offset)) + ')');
end;

procedure CheckLong(Offset: Integer; Expected: LongWord; const Name: string);
begin
  Check(GetLong(@Buffer[0], Offset) = Expected, Name + ' (at ' + IntToStr(Offset) + ': 0x' +
    IntToHex(GetLong(@Buffer[0], Offset), 8) + ')');
end;

procedure CheckSize(Got, Expected: Integer; const Name: string);
begin
  Check(Got = Expected, Name + ' is ' + IntToStr(Expected) + ' bytes (got ' + IntToStr(Got) + ')');
end;

procedure TestHeaders;
var
  Data: array[0..63] of Byte;
  Event: TMcuEvent;
  Status: LongInt;
  Counter: Byte;
  Index: Integer;
begin
  CheckSize(McuTxdBytes, MtkSize_mt76_connac2_mcu_txd, 'mt76_connac2_mcu_txd');
  CheckSize(McuUniTxdBytes, MtkSize_mt76_connac2_mcu_uni_txd, 'mt76_connac2_mcu_uni_txd');
  CheckSize(McuRxdBytes, MtkSize_mt76_connac2_mcu_rxd, 'mt76_connac2_mcu_rxd');
  Clear;
  WriteMcuHeader(McuExtCommand(McuExtEfuseBufferMode), @Buffer[0], 4, 5);
  CheckLong(0, (64 + 4) or (2 shl 23) or ($20 shl 25), 'TXD0: bytes, CMD format, MCU port RX Q0');
  CheckLong(4, $80000000 or (1 shl 16), 'TXD1: long format, CMD header');
  CheckWord(MtkAt_mt76_connac2_mcu_txd_len, 64 + 4 - 32, 'mcu_txd.len');
  CheckWord(MtkAt_mt76_connac2_mcu_txd_pq_id, $8000, 'mcu_txd.pq_id');
  CheckByte(MtkAt_mt76_connac2_mcu_txd_cid, $ED, 'mcu_txd.cid (EXT_CID)');
  CheckByte(MtkAt_mt76_connac2_mcu_txd_pkt_type, $A0, 'mcu_txd.pkt_type');
  CheckByte(MtkAt_mt76_connac2_mcu_txd_set_query, McuSetQuerySet, 'mcu_txd.set_query');
  CheckByte(MtkAt_mt76_connac2_mcu_txd_seq, 5, 'mcu_txd.seq');
  CheckByte(MtkAt_mt76_connac2_mcu_txd_ext_cid, McuExtEfuseBufferMode, 'mcu_txd.ext_cid');
  CheckByte(MtkAt_mt76_connac2_mcu_txd_ext_cid_ack, 1, 'mcu_txd.ext_cid_ack');
  Clear;
  WriteMcuHeader(McuPatchSemaphore, @Buffer[0], 4, 1);
  CheckByte(MtkAt_mt76_connac2_mcu_txd_set_query, McuSetQueryNone, 'a classic command: set_query NA');
  CheckByte(MtkAt_mt76_connac2_mcu_txd_cid, McuPatchSemaphore, 'PATCH_SEM_CONTROL cid');
  Clear;
  WriteMcuHeader(McuCeQuery(McuCeRegisterRead), @Buffer[0], 8, 2);
  CheckByte(MtkAt_mt76_connac2_mcu_txd_set_query, McuSetQueryQuery, 'a CE query: set_query QUERY');
  CheckByte(MtkAt_mt76_connac2_mcu_txd_ext_cid_ack, 0, 'a CE command: no ext-ack');
  Clear;
  WriteMcuHeader(McuUniCommand(McuUniStationRecord), @Buffer[0], 20, 7);
  CheckSize(McuHeaderBytes(McuUniCommand(McuUniStationRecord)), 48, 'a unified header');
  CheckWord(MtkAt_mt76_connac2_mcu_uni_txd_len, 48 + 20 - 32, 'uni_txd.len');
  CheckWord(MtkAt_mt76_connac2_mcu_uni_txd_cid, McuUniStationRecord, 'uni_txd.cid');
  CheckByte(MtkAt_mt76_connac2_mcu_uni_txd_pkt_type, $A0, 'uni_txd.pkt_type');
  CheckByte(MtkAt_mt76_connac2_mcu_uni_txd_seq, 7, 'uni_txd.seq');
  CheckByte(MtkAt_mt76_connac2_mcu_uni_txd_option, 7, 'uni_txd.option: ack, unified, set');
  CheckSize(McuHeaderBytes(McuFirmwareScatter), 0, 'FW_SCATTER''s header');
  Counter := 14;
  Check((NextMcuSequence(Counter) = 15) and (NextMcuSequence(Counter) = 1), 'sequence numbers skip 0');
  { An answer to PATCH_SEM_CONTROL: the status byte after the RXD's
    header less 4 bytes. }
  FillChar(Data, SizeOf(Data), 0);
  PutLong(@Data[0], 0, 40 or (LongWord(PacketTypeEvent) shl 27));
  Data[MtkAt_mt76_connac2_mcu_rxd_hdr_eid] := McuEventPatchSemaphore;
  Data[MtkAt_mt76_connac2_mcu_rxd_hdr_seq] := 3;
  Data[MtkAt_mt76_connac2_mcu_rxd_hdr_ext_eid] := PatchNotDownloadedSemaphoreSuccess;
  Check(ReadMcuEvent(@Data[0], 40, Event) and (Event.PacketType = PacketTypeEvent) and (Event.Sequence = 3),
    'an answer''s RXD is read');
  Check(IsMcuAnswer(Event), 'an event with a sequence is an answer');
  Check(McuAnswerStatus(McuPatchSemaphore, Event, Status) and (Status = PatchNotDownloadedSemaphoreSuccess),
    'the semaphore''s answer');
  Check(Event.Payload = @Data[MtkAt_mt76_connac2_mcu_rxd_tlv], 'the payload follows the RXD');
  { A unified answer: cid and status. }
  Data[MtkAt_mt76_connac2_mcu_rxd_tlv] := McuUniBssInfo;
  PutLong(@Data[0], MtkAt_mt76_connac2_mcu_rxd_tlv + 4, 0);
  ReadMcuEvent(@Data[0], 44, Event);
  Check(McuAnswerStatus(McuUniCommand(McuUniBssInfo), Event, Status) and (Status = 0), 'a unified answer''s status');
  Check(not McuAnswerStatus(McuUniCommand(McuUniStationRecord), Event, Status), 'a unified answer for another command');
  Data[MtkAt_mt76_connac2_mcu_rxd_hdr_eid] := McuEventScanDone;
  ReadMcuEvent(@Data[0], 44, Event);
  Check(not IsMcuAnswer(Event), 'scan done is an event, not an answer');
  Data[MtkAt_mt76_connac2_mcu_rxd_hdr_eid] := McuEventGeneric;
  Data[MtkAt_mt76_connac2_mcu_rxd_hdr_seq] := 0;
  ReadMcuEvent(@Data[0], 44, Event);
  Check(not IsMcuAnswer(Event), 'sequence 0 is unsolicited');
  Check((DownloadStartCommand($900000) = McuPatchStart) and (DownloadStartCommand($200000) = McuPatchStart) and
    (DownloadStartCommand($E0002800) = McuTargetAddressLength), 'which regions start with PATCH_START_REQ');
  for Index := 0 to 0 do ;
end;

procedure TestSmallCommands;
var
  Channel: TMediatekChannel;
  Domain: array[0..2] of TDomainChannel;
  Address: array[0..5] of Byte = ($00, $0A, $F5, $12, $34, $56);
  Bss: TBssParameters;
begin
  Clear;
  CheckSize(BuildEfuseBufferMode(@Buffer[0]), MtkSize_mt7921_mcu_set_eeprom_req, 'EFUSE_BUFFER_MODE');
  CheckByte(MtkAt_mt7921_mcu_set_eeprom_req_format, 1, 'eeprom: EE_FORMAT_WHOLE');
  Clear;
  CheckSize(BuildMacEnable(@Buffer[0], 0, True), MtkSize_mt76_connac_mcu_set_mac_enable_req_mac, 'MAC_INIT_CTRL');
  CheckByte(MtkAt_mt76_connac_mcu_set_mac_enable_req_mac_enable, 1, 'mac enable');
  Clear;
  CheckSize(BuildRtsThreshold(@Buffer[0], $92B, 0), MtkSize_mt76_connac_mcu_set_rts_thresh_req, 'PROTECT_CTRL');
  CheckLong(MtkAt_mt76_connac_mcu_set_rts_thresh_req_len_thresh, $92B, 'rts len_thresh');
  CheckLong(MtkAt_mt76_connac_mcu_set_rts_thresh_req_pkt_thresh, 2, 'rts pkt_thresh');
  CheckSize(BuildRadioLed(@Buffer[0], 2), MtkSize_mt7921_mcu_radio_led_ctrl_req, 'the radio LED');
  CheckSize(BuildFirmwareLog(@Buffer[0], 1), MtkSize_mt7921_mcu_fw_log_2_host_data, 'FWLOG_2_HOST');
  Clear;
  Domain[0].Channel := 36;
  Domain[0].Band := 2;
  Domain[0].Flags := 0;
  Domain[1].Channel := 6;
  Domain[1].Band := 1;
  Domain[1].Flags := 0;
  Domain[2].Channel := 52;
  Domain[2].Band := 2;
  Domain[2].Flags := $0A;
  CheckSize(BuildChannelDomain(@Buffer[0], SizeOf(Buffer), 'D', 'E', Domain, 3),
    MtkSize_mt76_connac_mcu_set_channel_domain_hdr + 3 * MtkSize_mt76_connac_mcu_set_channel_domain_channel,
    'the channel domain');
  CheckByte(MtkAt_mt76_connac_mcu_set_channel_domain_hdr_alpha2, Ord('D'), 'domain alpha2');
  CheckByte(MtkAt_mt76_connac_mcu_set_channel_domain_hdr_bw_5g, 3, 'domain bw_5g');
  CheckByte(MtkAt_mt76_connac_mcu_set_channel_domain_hdr_n_2ch, 1, 'domain n_2ch');
  CheckByte(MtkAt_mt76_connac_mcu_set_channel_domain_hdr_n_5ch, 2, 'domain n_5ch');
  CheckWord(MtkSize_mt76_connac_mcu_set_channel_domain_hdr + MtkAt_mt76_connac_mcu_set_channel_domain_channel_hw_value,
    6, 'the 2.4 GHz channel comes first');
  CheckLong(MtkSize_mt76_connac_mcu_set_channel_domain_hdr + 2 * MtkSize_mt76_connac_mcu_set_channel_domain_channel +
    MtkAt_mt76_connac_mcu_set_channel_domain_channel_flags, $0A, 'a DFS channel''s flags');
  Clear;
  Channel.Channel := 40;
  Channel.Band := 2;
  Channel.CenterChannel := 42;
  Channel.Width := CommandWidth80;
  CheckSize(BuildChannelInfo(@Buffer[0], Channel, 3, SwitchNormal, True), MtkSize_mt7921_mcu_set_chan_info_req,
    'the channel information');
  CheckByte(MtkAt_mt7921_mcu_set_chan_info_req_control_ch, 40, 'chan_info.control_ch');
  CheckByte(MtkAt_mt7921_mcu_set_chan_info_req_center_ch, 42, 'chan_info.center_ch');
  CheckByte(MtkAt_mt7921_mcu_set_chan_info_req_bw, CommandWidth80, 'chan_info.bw');
  CheckByte(MtkAt_mt7921_mcu_set_chan_info_req_tx_streams_num, 2, 'chan_info.tx_streams_num');
  CheckByte(MtkAt_mt7921_mcu_set_chan_info_req_rx_streams, 2, 'chan_info.rx_streams (a count for CHANNEL_SWITCH)');
  CheckByte(MtkAt_mt7921_mcu_set_chan_info_req_channel_band, 1, 'chan_info.channel_band (5 GHz)');
  Clear;
  CheckSize(BuildDeviceInfo(@Buffer[0], 0, 0, Address, True), MtkSize_mt76_connac_mcu_uni_add_dev_dev_req,
    'DEV_INFO_UPDATE');
  CheckWord(MtkAt_mt76_connac_mcu_uni_add_dev_dev_req_tlv_len, MtkSize_mt76_connac_mcu_uni_add_dev_dev_req - 4,
    'the device TLV''s length');
  CheckByte(MtkAt_mt76_connac_mcu_uni_add_dev_dev_req_tlv_active, 1, 'dev active');
  CheckByte(MtkAt_mt76_connac_mcu_uni_add_dev_dev_req_tlv_omac_addr + 5, $56, 'dev omac_addr');
  Clear;
  FillChar(Bss, SizeOf(Bss), 0);
  Bss.BssIndex := 0;
  Bss.Active := True;
  Bss.ConnectionType := ConnectionInfraStation;
  Bss.Bssid[0] := $AA;
  Bss.Bssid[5] := $55;
  Bss.BroadcastWlanIndex := 19;
  Bss.StationWlanIndex := 19;
  Bss.BeaconInterval := 100;
  Bss.DtimPeriod := 3;
  Bss.PhyMode := PhyModeA or PhyModeAn or PhyModeAc;
  Bss.NonHtBasicPhy := PhyTypeOfdm;
  Bss.Qos := True;
  CheckSize(BuildBssBasic(@Buffer[0], Bss, False), MtkSize_mt76_connac_mcu_uni_add_dev_basic_req,
    'the BSS''s basic record (add_dev)');
  CheckSize(BuildBssBasic(@Buffer[0], Bss, True), MtkSize_mt76_connac_mcu_uni_add_bss_basic_req,
    'the BSS''s basic and QoS records (add_bss)');
  CheckWord(4 + 2, MtkSize_mt76_connac_bss_basic_tlv, 'basic tlv len');
  CheckLong(4 + MtkAt_mt76_connac_bss_basic_tlv_conn_type, ConnectionInfraStation, 'basic conn_type');
  CheckByte(4 + MtkAt_mt76_connac_bss_basic_tlv_bssid + 5, $55, 'basic bssid');
  CheckWord(4 + MtkAt_mt76_connac_bss_basic_tlv_bmc_tx_wlan_idx, 19, 'basic bmc_tx_wlan_idx');
  CheckWord(4 + MtkAt_mt76_connac_bss_basic_tlv_bcn_interval, 100, 'basic bcn_interval');
  CheckByte(4 + MtkAt_mt76_connac_bss_basic_tlv_dtim_period, 3, 'basic dtim_period');
  CheckByte(4 + MtkAt_mt76_connac_bss_basic_tlv_phymode, PhyModeA or PhyModeAn or PhyModeAc, 'basic phymode');
  CheckWord(4 + MtkAt_mt76_connac_bss_basic_tlv_sta_idx, 19, 'basic sta_idx');
  CheckWord(4 + MtkAt_mt76_connac_bss_basic_tlv_nonht_basic_phy, PhyTypeOfdm, 'basic nonht_basic_phy');
  CheckByte(MtkAt_mt76_connac_mcu_uni_add_bss_basic_req_qos + MtkAt_mt76_connac_bss_qos_tlv_qos, 1, 'qos tlv');
  Clear;
  CheckSize(BuildBssRlm(@Buffer[0], 0, Channel, 3, 3), MtkSize_mt76_connac_mcu_uni_set_chctx_rlm_req, 'the RLM record');
  CheckByte(MtkAt_mt76_connac_mcu_uni_set_chctx_rlm_req_rlm_control_channel, 40, 'rlm control_channel');
  CheckByte(MtkAt_mt76_connac_mcu_uni_set_chctx_rlm_req_rlm_center_chan, 42, 'rlm center_chan');
  CheckByte(MtkAt_mt76_connac_mcu_uni_set_chctx_rlm_req_rlm_bw, CommandWidth80, 'rlm bw');
  CheckByte(MtkAt_mt76_connac_mcu_uni_set_chctx_rlm_req_rlm_tx_streams, 2, 'rlm tx_streams');
  CheckByte(MtkAt_mt76_connac_mcu_uni_set_chctx_rlm_req_rlm_ht_op_info, 4, 'rlm ht_op_info');
  CheckByte(MtkAt_mt76_connac_mcu_uni_set_chctx_rlm_req_rlm_sco, 1, 'rlm sco: above');
  CheckByte(MtkAt_mt76_connac_mcu_uni_set_chctx_rlm_req_rlm_band, 1, 'rlm band (NL80211_BAND_5GHZ)');
  Clear;
  CheckSize(BuildBssPowerSave(@Buffer[0], 0, 2), MtkSize_mt7921_mcu_uni_bss_ps_ps_req, 'UNI_BSS_INFO_PS');
  CheckByte(MtkAt_mt7921_mcu_uni_bss_ps_ps_req_ps_ps_state, 2, 'ps_state');
  CheckWord(MtkAt_mt7921_mcu_uni_bss_ps_ps_req_ps + 2, MtkSize_mt7921_mcu_uni_bss_ps_ps_req - 4, 'ps tlv len');
  Clear;
  CheckSize(BuildBssBeaconFilter(@Buffer[0], 0, 100, 2), MtkSize_mt7921_mcu_uni_bss_bcnft_bcnft_req, 'BCNFT');
  CheckWord(MtkAt_mt7921_mcu_uni_bss_bcnft_bcnft_req_bcnft_bcn_interval, 100, 'bcnft bcn_interval');
  CheckByte(MtkAt_mt7921_mcu_uni_bss_bcnft_bcnft_req_bcnft_dtim_period, 2, 'bcnft dtim_period');
  Clear;
  CheckSize(BuildBssConnected(@Buffer[0], 0, 2, 5, 100), MtkSize_mt7921_mcu_set_bss_pm_req, 'SET_BSS_CONNECTED');
  CheckWord(MtkAt_mt7921_mcu_set_bss_pm_req_aid, 5, 'bss_pm aid');
  CheckWord(MtkAt_mt7921_mcu_set_bss_pm_req_bcn_interval, 100, 'bss_pm bcn_interval');
  Clear;
  CheckSize(BuildRxFilter(@Buffer[0], 0, RxFilterBitSet, RxFilterDropOtherBeacon), MtkSize_mt7921_mcu_set_rxfilter_data,
    'SET_RX_FILTER');
  CheckByte(MtkAt_mt7921_mcu_set_rxfilter_data_mode, 2, 'rxfilter mode (bitmap)');
  CheckLong(MtkAt_mt7921_mcu_set_rxfilter_data_bit_map, $800, 'rxfilter bit_map');
  CheckByte(MtkAt_mt7921_mcu_set_rxfilter_data_bit_op, RxFilterBitSet, 'rxfilter bit_op');
  { mt7921_configure_filter for a station interface: mode 1 (fif set),
    fif MT7921_FILTER_ENABLE (BIT(31)), no bit_map or bit_op. }
  Clear;
  CheckSize(BuildRxFilter(@Buffer[0], RxFilterEnable, 0, 0), MtkSize_mt7921_mcu_set_rxfilter_data,
    'SET_RX_FILTER (configure_filter)');
  CheckByte(MtkAt_mt7921_mcu_set_rxfilter_data_mode, 1, 'configure_filter mode (fif)');
  CheckLong(MtkAt_mt7921_mcu_set_rxfilter_data_fif, $80000000, 'configure_filter fif: MT7921_FILTER_ENABLE');
  CheckLong(MtkAt_mt7921_mcu_set_rxfilter_data_bit_map, 0, 'configure_filter bit_map');
  CheckByte(MtkAt_mt7921_mcu_set_rxfilter_data_bit_op, 0, 'configure_filter bit_op');
  Check((RxFilterFcsFail = 1 shl 2) and (RxFilterControl = 1 shl 5) and (RxFilterOtherBss = 1 shl 6),
    'MT7921_FILTER_FCSFAIL, _CONTROL, _OTHER_BSS');
  Clear;
  CheckSize(BuildEdca(@Buffer[0], 0, 0, True), MtkSize_mt7921_mcu_set_tx_req, 'SET_EDCA_PARMS');
  CheckWord(MtkAt_mt7921_mcu_set_tx_req_edca_1, 3, 'edca[1] (VO) cw_min');
  CheckByte(MtkAt_mt7921_mcu_set_tx_req_qos, 1, 'edca qos');
  Clear;
  CheckSize(BuildDeepSleep(@Buffer[0], True), MtkSize_mt76_connac_config, 'CHIP_CONFIG');
  Check(CompareMem(@Buffer[MtkAt_mt76_connac_config_data], PChar('KeepFullPwr 0'), 13), 'deep sleep: KeepFullPwr 0');
  Clear;
  CheckSize(BuildCancelScan(@Buffer[0], 9), MtkSize_mt76_connac_mcu_cancel_hw_scan_req, 'CANCEL_HW_SCAN');
end;

procedure WalkRecords(Length: Integer; out Tags: string; out Fine: Boolean);
var
  Offset, Count, Index, Size, Inner, WtblEnd: Integer;
begin
  Tags := '';
  Fine := True;
  Count := GetWord(@Buffer[0], MtkAt_sta_req_hdr_tlv_num);
  Offset := MtkSize_sta_req_hdr;
  for Index := 1 to Count do
  begin
    Size := GetWord(@Buffer[0], Offset + 2);
    Tags := Tags + IntToHex(GetWord(@Buffer[0], Offset), 2) + ' ';
    if GetWord(@Buffer[0], Offset) = StationRecordWtbl then
    begin
      { The WTBL request inside: its header, then its own TLVs. }
      WtblEnd := Offset + Size;
      Inner := Offset + 4 + MtkSize_wtbl_req_hdr;
      Tags := Tags + '[';
      while Inner < WtblEnd do
      begin
        Tags := Tags + IntToHex(GetWord(@Buffer[0], Inner), 2) + ' ';
        Inc(Inner, GetWord(@Buffer[0], Inner + 2));
      end;
      Tags := Tags + IntToStr(GetWord(@Buffer[0], Offset + 4 + MtkAt_wtbl_req_hdr_tlv_num)) + '] ';
      if Inner <> WtblEnd then
        Fine := False;
    end;
    Inc(Offset, Size);
  end;
  if Offset <> Length then
    Fine := False;
end;

procedure TestStationRecord;
var
  Station: TStationRecordParameters;
  Length, Basic: Integer;
  Tags: string;
  Fine: Boolean;
begin
  FillChar(Station, SizeOf(Station), 0);
  Station.WlanIndex := 1;
  Station.Enable := True;
  Station.Newly := False;
  Station.HasPeer := True;
  Station.ConnectionType := ConnectionInfraAccessPoint;
  Station.State := StationStateAssociated;
  Station.Address[0] := $02;
  Station.Address[5] := $77;
  Station.AssociationId := 3;
  Station.Qos := True;
  Station.UseHt := True;
  Station.HtCapability := $01EF;
  Station.HtAmpduParameters := $17;
  Station.HtMcs[0] := $FF;
  Station.UseVht := True;
  Station.VhtCapability := $0391B9B2;
  Station.VhtRxMcsMap := $FFFA;
  Station.VhtTxMcsMap := $FFFA;
  Station.PhyType := PhyTypeOfdm or PhyTypeHt or PhyTypeVht;
  Station.BasicRates := $15;
  Station.LegacyRates := $FF shl 6;
  Station.ChannelWidth := CommandWidth80;
  Station.ReceiveStreams := 2;
  Station.WeAreStation := True;
  Clear;
  Length := BuildStationRecord(@Buffer[0], SizeOf(Buffer), Station);
  CheckSize(Length, MtkSize_sta_req_hdr + MtkSize_sta_rec_basic + MtkSize_sta_rec_ht + MtkSize_sta_rec_vht +
    MtkSize_sta_rec_phy + MtkSize_sta_rec_ra_info + MtkSize_sta_rec_state + 4 + MtkSize_wtbl_req_hdr +
    MtkSize_wtbl_generic + MtkSize_wtbl_rx + MtkSize_wtbl_hdr_trans + MtkSize_wtbl_ht + MtkSize_wtbl_vht +
    MtkSize_wtbl_smps, 'an associated access point''s station record');
  WalkRecords(Length, Tags, Fine);
  Check(Fine and (Tags = '00 09 0A 15 01 07 0D [00 01 06 02 03 0D 6] '),
    'the records nest as mt76_connac_mcu_sta_cmd builds them (' + Tags + ')');
  CheckByte(MtkAt_sta_req_hdr_wlan_idx_lo, 1, 'sta_req_hdr wlan_idx_lo');
  CheckByte(MtkAt_sta_req_hdr_is_tlv_append, 1, 'sta_req_hdr is_tlv_append');
  CheckByte(MtkAt_sta_req_hdr_muar_idx, 0, 'a station''s muar_idx is its omac');
  Basic := MtkSize_sta_req_hdr;
  CheckLong(Basic + MtkAt_sta_rec_basic_conn_type, ConnectionInfraAccessPoint, 'basic conn_type');
  CheckByte(Basic + MtkAt_sta_rec_basic_conn_state, ConnectionStatePortSecure, 'basic conn_state');
  CheckByte(Basic + MtkAt_sta_rec_basic_qos, 1, 'basic qos');
  CheckWord(Basic + MtkAt_sta_rec_basic_aid, 3, 'basic aid');
  CheckByte(Basic + MtkAt_sta_rec_basic_peer_addr + 5, $77, 'basic peer_addr');
  CheckWord(Basic + MtkAt_sta_rec_basic_extra_info, ExtraInfoVersion, 'basic extra_info (not new)');
  Inc(Basic, MtkSize_sta_rec_basic);
  CheckWord(Basic + MtkAt_sta_rec_ht_ht_cap, $01EF, 'ht ht_cap');
  Inc(Basic, MtkSize_sta_rec_ht);
  CheckLong(Basic + MtkAt_sta_rec_vht_vht_cap, $0391B9B2, 'vht vht_cap');
  CheckWord(Basic + MtkAt_sta_rec_vht_vht_rx_mcs_map, $FFFA, 'vht rx mcs map');
  Inc(Basic, MtkSize_sta_rec_vht);
  CheckWord(Basic + MtkAt_sta_rec_phy_basic_rate, $15, 'phy basic_rate');
  CheckByte(Basic + MtkAt_sta_rec_phy_phy_type, PhyTypeOfdm or PhyTypeHt or PhyTypeVht, 'phy phy_type');
  CheckByte(Basic + MtkAt_sta_rec_phy_ampdu, $17, 'phy ampdu (factor, density)');
  Inc(Basic, MtkSize_sta_rec_phy);
  CheckWord(Basic + MtkAt_sta_rec_ra_info_legacy, $FF shl 6, 'ra legacy');
  CheckByte(Basic + MtkAt_sta_rec_ra_info_rx_mcs_bitmask, $FF, 'ra rx_mcs_bitmask');
  Inc(Basic, MtkSize_sta_rec_ra_info);
  CheckByte(Basic + MtkAt_sta_rec_state_state, StationStateAssociated, 'state state');
  CheckByte(Basic + MtkAt_sta_rec_state_vht_opmode, CommandWidth80 or (1 shl 4), 'state vht_opmode');
  Inc(Basic, MtkSize_sta_rec_state + 4);
  CheckByte(Basic + MtkAt_wtbl_req_hdr_operation, WtblResetAndSet, 'wtbl operation');
  Inc(Basic, MtkSize_wtbl_req_hdr);
  CheckByte(Basic + MtkAt_wtbl_generic_peer_addr + 5, $77, 'wtbl generic peer_addr');
  CheckWord(Basic + MtkAt_wtbl_generic_partial_aid, 3, 'wtbl generic partial_aid');
  CheckByte(Basic + MtkAt_wtbl_generic_qos, 1, 'wtbl generic qos');
  Inc(Basic, MtkSize_wtbl_generic);
  CheckByte(Basic + MtkAt_wtbl_rx_rca1, 1, 'wtbl rx rca1 (a station)');
  CheckByte(Basic + MtkAt_wtbl_rx_rv, 1, 'wtbl rx rv');
  Inc(Basic, MtkSize_wtbl_rx);
  CheckByte(Basic + MtkAt_wtbl_hdr_trans_to_ds, 1, 'hdr_trans to_ds');
  CheckByte(Basic + MtkAt_wtbl_hdr_trans_no_rx_trans, 1, 'hdr_trans no_rx_trans');
  Inc(Basic, MtkSize_wtbl_hdr_trans);
  CheckByte(Basic + MtkAt_wtbl_ht_ht, 1, 'wtbl ht');
  CheckByte(Basic + MtkAt_wtbl_ht_ldpc, 1, 'wtbl ht ldpc');
  CheckByte(Basic + MtkAt_wtbl_ht_af, 7, 'wtbl ht af (the VHT exponent when larger)');
  CheckByte(Basic + MtkAt_wtbl_ht_mm, 5, 'wtbl ht mm');
  Inc(Basic, MtkSize_wtbl_ht);
  CheckByte(Basic + MtkAt_wtbl_vht_vht, 1, 'wtbl vht');
  CheckByte(Basic + MtkAt_wtbl_vht_ldpc, 1, 'wtbl vht ldpc');
  { The BSS's own entry: no basic record (firmware offload), WTBL only. }
  FillChar(Station, SizeOf(Station), 0);
  Station.WlanIndex := 19;
  Station.Enable := True;
  Station.WeAreStation := True;
  Station.State := StationStateAssociated;
  Clear;
  Length := BuildStationRecord(@Buffer[0], SizeOf(Buffer), Station);
  WalkRecords(Length, Tags, Fine);
  Check(Fine and (Tags = '0D [00 01 06 3] '), 'the BSS''s own entry: the WTBL''s generic, RX and translation (' +
    Tags + ')');
  CheckByte(MtkAt_sta_req_hdr_muar_idx, $0E, 'the BSS entry''s muar_idx 0xE');
  { Removing the access point: basic (disconnect) and an empty WTBL. }
  FillChar(Station, SizeOf(Station), 0);
  Station.WlanIndex := 1;
  Station.HasPeer := True;
  Clear;
  Length := BuildStationRecord(@Buffer[0], SizeOf(Buffer), Station);
  WalkRecords(Length, Tags, Fine);
  Check(Fine and (Tags = '00 0D [0] '), 'a removal: basic and an empty WTBL (' + Tags + ')');
  CheckByte(MtkSize_sta_req_hdr + MtkAt_sta_rec_basic_conn_state, ConnectionStateDisconnect, 'removal conn_state');
end;

procedure TestKeys;
var
  Key, Bip: array[0..31] of Byte;
  Index, Length: Integer;
begin
  for Index := 0 to 31 do
  begin
    Key[Index] := Index;
    Bip[Index] := $80 + Index;
  end;
  Clear;
  Length := BuildKey(@Buffer[0], 0, 0, 1, False, 4, 0, @Key[0], 16, nil, 0);
  CheckSize(Length, MtkSize_sta_req_hdr + MtkSize_sta_rec_sec - MtkSize_sec_key, 'a CCMP key');
  CheckWord(MtkAt_sta_req_hdr_tlv_num, 1, 'one record');
  CheckWord(8 + 2, MtkSize_sta_rec_sec - MtkSize_sec_key, 'sta_rec_sec len for one key');
  CheckByte(8 + MtkAt_sta_rec_sec_add, 1, 'sec add');
  CheckByte(8 + MtkAt_sta_rec_sec_n_cipher, 1, 'sec n_cipher');
  CheckByte(8 + MtkAt_sta_rec_sec_key + MtkAt_sec_key_cipher_id, McuCipherCcmp, 'key cipher_id');
  CheckByte(8 + MtkAt_sta_rec_sec_key + MtkAt_sec_key_cipher_len, MtkSize_sec_key, 'key cipher_len');
  CheckByte(8 + MtkAt_sta_rec_sec_key + MtkAt_sec_key_key_len, 16, 'key key_len');
  CheckByte(8 + MtkAt_sta_rec_sec_key + MtkAt_sec_key_key + 15, 15, 'key bytes');
  Clear;
  Length := BuildKey(@Buffer[0], 0, 0, 1, False, 6, 4, @Bip[0], 16, @Key[0], 1);
  CheckSize(Length, MtkSize_sta_req_hdr + MtkSize_sta_rec_sec, 'BIP-CMAC-128 (two keys)');
  CheckByte(8 + MtkAt_sta_rec_sec_n_cipher, 2, 'BIP n_cipher');
  CheckByte(8 + MtkAt_sta_rec_sec_key + MtkAt_sec_key_cipher_id, McuCipherCcmp, 'BIP: the CCMP key first');
  CheckByte(8 + MtkAt_sta_rec_sec_key + MtkAt_sec_key_key_id, 1, 'BIP: the CCMP key''s index');
  CheckByte(8 + MtkAt_sta_rec_sec_key_1 + MtkAt_sec_key_cipher_id, McuCipherBipCmac128, 'BIP: the IGTK second');
  CheckByte(8 + MtkAt_sta_rec_sec_key_1 + MtkAt_sec_key_key, $80, 'BIP: the IGTK''s bytes');
  Clear;
  Length := BuildKey(@Buffer[0], 0, 0, 1, True, 0, 0, nil, 0, nil, 0);
  CheckSize(Length, MtkSize_sta_req_hdr + MtkSize_sta_rec_sec - 2 * MtkSize_sec_key, 'a removal');
  Check(BuildKey(@Buffer[0], 0, 0, 1, False, 12, 4, @Key[0], 32, nil, 0) = 0, 'BIP-GMAC-256 is left to software');
end;

procedure TestScan;
var
  Channels: array[0..39] of TMediatekChannel;
  Ssids: array[0..3] of ShortString;
  Elements: array[0..9] of Byte;
  Index: Integer;
  Data: array[0..MtkSize_mt76_connac_hw_scan_done - 1] of Byte;
  Sequence: Byte;
  Code0, Code1: Char;
begin
  for Index := 0 to 39 do
  begin
    Channels[Index].Channel := Index + 1;
    Channels[Index].Band := 1 + Ord(Index >= 13);
  end;
  Ssids[0] := 'HomeNet';
  for Index := 0 to 9 do
    Elements[Index] := Index;
  Clear;
  CheckSize(BuildScanRequest(@Buffer[0], 5, 0, True, Ssids, 1, Channels, 40, @Elements[0], 10),
    MtkSize_mt76_connac_hw_scan_req, 'the hardware scan request');
  CheckByte(MtkAt_mt76_connac_hw_scan_req_seq_num, 5, 'scan seq_num');
  CheckByte(MtkAt_mt76_connac_hw_scan_req_scan_type, 1, 'scan type active');
  CheckByte(MtkAt_mt76_connac_hw_scan_req_ssid_type, 4, 'scan ssid_type: specified');
  CheckByte(MtkAt_mt76_connac_hw_scan_req_ssid_type_ext, 1, 'scan ssid_type_ext');
  CheckByte(MtkAt_mt76_connac_hw_scan_req_ssids_num, 1, 'scan ssids_num');
  CheckByte(MtkAt_mt76_connac_hw_scan_req_probe_req_num, 2, 'scan probe_req_num');
  CheckByte(MtkAt_mt76_connac_hw_scan_req_scan_func, $20, 'scan_func: split scan');
  CheckByte(MtkAt_mt76_connac_hw_scan_req_version, 1, 'scan version');
  CheckLong(MtkAt_mt76_connac_hw_scan_req_ssids, 7, 'ssid_len');
  CheckByte(MtkAt_mt76_connac_hw_scan_req_ssids + 4, Ord('H'), 'ssid');
  CheckByte(MtkAt_mt76_connac_hw_scan_req_channel_type, 4, 'channel_type: given channels');
  CheckByte(MtkAt_mt76_connac_hw_scan_req_channels_num, 32, 'channels_num');
  CheckByte(MtkAt_mt76_connac_hw_scan_req_ext_channels_num, 8, 'ext_channels_num');
  CheckByte(MtkAt_mt76_connac_hw_scan_req_channels + 2 * 12, 1, 'channel 13: 2.4 GHz');
  CheckByte(MtkAt_mt76_connac_hw_scan_req_channels + 2 * 13, 2, 'channel 14 in this list: band 2');
  CheckByte(MtkAt_mt76_connac_hw_scan_req_ext_channels + 1, 33, 'the first extended channel');
  CheckWord(MtkAt_mt76_connac_hw_scan_req_ies_len, 10, 'ies_len');
  CheckByte(MtkAt_mt76_connac_hw_scan_req_ies + 9, 9, 'ies');
  Clear;
  BuildScanRequest(@Buffer[0], 6, 0, False, Ssids, 0, Channels, 3, nil, 0);
  CheckByte(MtkAt_mt76_connac_hw_scan_req_scan_type, 0, 'a passive scan');
  CheckByte(MtkAt_mt76_connac_hw_scan_req_ssid_type, 1, 'wildcard SSID');
  FillChar(Data, SizeOf(Data), 0);
  Data[MtkAt_mt76_connac_hw_scan_done_seq_num] := 5;
  Data[MtkAt_mt76_connac_hw_scan_done_alpha2] := Ord('F');
  Data[MtkAt_mt76_connac_hw_scan_done_alpha2 + 1] := Ord('R');
  Check(ParseScanDone(@Data[0], SizeOf(Data), Sequence, Code0, Code1) and (Sequence = 5) and (Code0 = 'F') and
    (Code1 = 'R'), 'the scan done event: sequence and country');
end;

procedure TestRoc;
var
  Channel: TMediatekChannel;
  Data: array[0..MtkSize_mt7921_roc_grant_tlv - 1] of Byte;
  Token: Byte;
  Milliseconds: LongWord;
begin
  Channel.Channel := 6;
  Channel.Band := 1;
  Channel.CenterChannel := 6;
  Channel.Width := CommandWidth20;
  Clear;
  CheckSize(BuildRoc(@Buffer[0], 0, 9, Channel, 3000, RocRequestJoin), MtkSize_mt7921_mcu_set_roc_req, 'ROC acquire');
  CheckWord(MtkAt_mt7921_mcu_set_roc_req_roc + 2, MtkSize_mt7921_mcu_set_roc_req - 4, 'roc tlv len');
  CheckByte(MtkAt_mt7921_mcu_set_roc_req_roc_tokenid, 9, 'roc tokenid');
  CheckByte(MtkAt_mt7921_mcu_set_roc_req_roc_control_channel, 6, 'roc control_channel');
  CheckByte(MtkAt_mt7921_mcu_set_roc_req_roc_band, 1, 'roc band');
  CheckByte(MtkAt_mt7921_mcu_set_roc_req_roc_center_chan, 6, 'roc center_chan');
  CheckByte(MtkAt_mt7921_mcu_set_roc_req_roc_center_chan_from_ap, 6, 'roc center_chan_from_ap');
  CheckByte(MtkAt_mt7921_mcu_set_roc_req_roc_reqtype, RocRequestJoin, 'roc reqtype');
  CheckLong(MtkAt_mt7921_mcu_set_roc_req_roc_maxinterval, 3000, 'roc maxinterval');
  CheckByte(MtkAt_mt7921_mcu_set_roc_req_roc_dbdcband, $FF, 'roc dbdcband auto');
  Clear;
  CheckSize(BuildAbortRoc(@Buffer[0], 0, 9), MtkSize_mt7921_mcu_abort_roc_req, 'ROC abort');
  CheckWord(MtkAt_mt7921_mcu_abort_roc_req_abort, RocAbort, 'abort tag');
  CheckByte(MtkAt_mt7921_mcu_abort_roc_req_abort_tokenid, 9, 'abort tokenid');
  CheckByte(MtkAt_mt7921_mcu_abort_roc_req_abort_dbdcband, $FF, 'abort dbdcband');
  FillChar(Data, SizeOf(Data), 0);
  Data[MtkAt_mt7921_roc_grant_tlv_tokenid] := 9;
  PutLong(@Data[0], MtkAt_mt7921_roc_grant_tlv_max_interval, 2500);
  Check(ParseRocGrant(@Data[0], SizeOf(Data), Token, Milliseconds) and (Token = 9) and (Milliseconds = 2500),
    'the ROC grant');
end;

procedure TestNicCapabilities;
var
  Data: array[0..63] of Byte;
  Capabilities: TNicCapabilities;
begin
  FillChar(Data, SizeOf(Data), 0);
  PutWord(@Data[0], 0, 3);
  PutLong(@Data[0], 4, NicCapabilityMacAddress);
  PutLong(@Data[0], 8, 6);
  Data[12] := $00;
  Data[13] := $0C;
  Data[17] := $99;
  PutLong(@Data[0], 18, NicCapabilityPhy);
  PutLong(@Data[0], 22, 12);
  Data[26 + 4] := 2;
  Data[26 + 10] := 3;
  PutLong(@Data[0], 38, NicCapability6Ghz);
  PutLong(@Data[0], 42, 4);
  Data[46] := 1;
  Check(ParseNicCapabilities(@Data[0], 50, Capabilities) and Capabilities.HasAddress and (Capabilities.Address[5] = $99)
    and (Capabilities.Streams = 2) and Capabilities.Has2Ghz and Capabilities.Has5Ghz and Capabilities.Has6Ghz,
    'the NIC capability TLVs');
end;

var
  Released: array[0..7] of Word;
  ReleasedCount: Integer;

procedure Release(Context: Pointer; Token: Word);
begin
  if ReleasedCount < 8 then
    Released[ReleasedCount] := Token;
  Inc(ReleasedCount);
end;

procedure TestDataPath;
var
  Frame: array[0..63] of Byte;
  Description: TTransmitDescription;
  Data: array[0..255] of Byte;
  Received: TReceivedFrame;
begin
  CheckSize(TxdBytes + TxpBytes, 32 + MtkSize_mt76_connac_hw_txp, 'TXD and TXP (txwi_size)');
  { A QoS data frame to the access point, TID 6. }
  FillChar(Frame, SizeOf(Frame), 0);
  Frame[0] := $88;
  Frame[1] := $01;
  Frame[24] := 6;
  FillChar(Description, SizeOf(Description), 0);
  Description.WlanIndex := 1;
  Description.Protect := True;
  Description.AntennaMask := 3;
  Clear;
  WriteTransmitDescriptor(@Buffer[0], @Frame[0], 60, Description, 17, $12345000);
  CheckLong(0, (60 + 32) or (3 shl 25), 'TXD0: bytes, cut-through, VO queue');
  CheckLong(4, $80000000 or 1 or (2 shl 16) or (13 shl 11) or (6 shl 20), 'TXD1: WLAN 1, 802.11, 26-byte header, TID 6');
  CheckLong(8, (2 shl 4) or 8, 'TXD2: data, QoS subtype, no fixed rate');
  CheckLong(12, (15 shl 11) or 2, 'TXD3: 15 tries, protected');
  CheckLong(28, (2 shl 20) or (8 shl 16), 'TXD7: type and subtype');
  CheckWord(32 + MtkAt_mt76_connac_hw_txp_msdu_id, 17 or $8000, 'TXP msdu_id: the token, valid');
  CheckLong(32 + MtkAt_mt76_connac_hw_txp_ptr_0_buf0, $12345000, 'TXP buf0');
  CheckWord(32 + MtkAt_mt76_connac_hw_txp_ptr_0_len0, 60 or $8000, 'TXP len0, last');
  { An authentication frame before association: fixed basic rate. }
  FillChar(Frame, SizeOf(Frame), 0);
  Frame[0] := $B0;
  Description.Protect := False;
  Description.WlanIndex := 0;
  Description.BasicRateIndex := 0;
  Description.FiveGigahertz := True;
  Clear;
  WriteTransmitDescriptor(@Buffer[0], @Frame[0], 30, Description, 2, $1000);
  CheckLong(0, (30 + 32) or ($10 shl 25), 'TXD0: management on ALTX0');
  Check((GetLong(@Buffer[0], 8) and $80002000) = $80002000, 'TXD2: fixed rate, HTC valid');
  CheckLong(24, $04 or (LongWord((1 shl 6) or 11) shl 16), 'TXD6: fixed bandwidth, OFDM 6 Mbit/s');
  Check((GetLong(@Buffer[0], 12) and $10000000) <> 0, 'TXD3: BA disabled for a fixed rate');
  Check(((GetLong(@Buffer[0], 28) shr 11) and $1F) = 24, 'TXD7: the spatial extension index of two chains');
  { A received, decrypted QoS data frame with groups 1 and 3. }
  FillChar(Data, SizeOf(Data), 0);
  PutLong(@Data[0], 0, 24 + 16 + 8 + 2 + 40 or (LongWord(PacketTypeNormal) shl 27));
  PutLong(@Data[0], 4, 1 or $0800 or $2000 or (4 shl 16) or (1 shl 21));
  PutLong(@Data[0], 8, 1 shl 14);
  PutLong(@Data[0], 12, 36 shl 8);
  Data[24] := $06;
  Data[25] := $05;
  Data[26] := $04;
  Data[27] := $03;
  Data[28] := $02;
  Data[29] := $01;
  PutLong(@Data[0], 24 + 16 + 4, LongWord(220 - 2 * 50) or (LongWord(220 - 2 * 60) shl 8));
  Data[24 + 16 + 8 + 2] := $88;
  Check(ParseReceivedFrame(@Data[0], 24 + 16 + 8 + 2 + 40, Received), 'a received frame parses');
  Check(Received.Offset = 24 + 16 + 8 + 2, 'the frame after the groups and the padding');
  Check((Received.Frequency = 5180) and (Received.Channel = 36), 'channel 36');
  Check(Received.Decrypted and Received.HasIv and (Received.PacketNumber[0] = 1) and (Received.PacketNumber[5] = 6) and
    (Received.KeyId = 1), 'decrypted, the PN and key id from group 1');
  Check(Received.HasSignal and (Received.SignalDbm = -50), 'the best chain''s signal (' +
    IntToStr(Received.SignalDbm) + ')');
  PutLong(@Data[0], 4, GetLong(@Data[0], 4) or $08000000);
  Check(not ParseReceivedFrame(@Data[0], 24 + 16 + 8 + 2 + 40, Received), 'a bad FCS is dropped');
  { A transmit-free report: a WCID pair, then two MSDUs. }
  FillChar(Data, SizeOf(Data), 0);
  PutWord(@Data[0], 2, 2 or (LongWord(PacketTypeTransmitFree) shl 11));
  PutLong(@Data[0], 8, $80000000 or (1 shl 14));
  PutLong(@Data[0], 12, LongWord(17) shl 16);
  PutLong(@Data[0], 16, LongWord(40) shl 16);
  ReleasedCount := 0;
  ParseTransmitFree(@Data[0], 20, @Release, nil);
  Check((ReleasedCount = 2) and (Released[0] = 17) and (Released[1] = 40), 'the transmit-free report''s tokens');
  Check((Ieee80211HeaderLength(@Frame[0], 30) = 24) and (LegacyRateValue(0) = 0) and (LegacyRateValue(11) = $4C),
    'header lengths and rate values');
end;

procedure TestDownloadPlan(const Folder: string; Model: PMediatekModel);
var
  Stream: TFileStream;
  Data: TBytes;
  Firmware: TMediatekFirmware;
  Index, Chunks: Integer;
  Name: string;
  Starts: Boolean;
begin
  Name := IncludeTrailingPathDelimiter(Folder) + StrPas(Model^.PatchFile);
  if not FileExists(Name) then
  begin
    WriteLn('skip ', Name);
    Exit;
  end;
  Stream := TFileStream.Create(Name, fmOpenRead);
  try
    SetLength(Data, Stream.Size);
    Stream.ReadBuffer(Data[0], Stream.Size);
  finally
    Stream.Free;
  end;
  ParseMediatekPatch(@Data[0], Length(Data), Firmware);
  Starts := True;
  Chunks := 0;
  for Index := 0 to Firmware.RegionCount - 1 do
  begin
    if DownloadStartCommand(Firmware.Regions[Index].Address) <> McuPatchStart then
      Starts := False;
    Inc(Chunks, (Firmware.Regions[Index].Length + FirmwareChunkBytes - 1) div FirmwareChunkBytes);
  end;
  Check(Starts and (Chunks > 0), StrPas(Model^.Name) + ': the patch''s regions start with PATCH_START_REQ (' +
    IntToStr(Chunks) + ' chunks of 4 KiB)');
  Name := IncludeTrailingPathDelimiter(Folder) + StrPas(Model^.RamFile);
  if not FileExists(Name) then
    Exit;
  Stream := TFileStream.Create(Name, fmOpenRead);
  try
    SetLength(Data, Stream.Size);
    Stream.ReadBuffer(Data[0], Stream.Size);
  finally
    Stream.Free;
  end;
  ParseMediatekRam(@Data[0], Length(Data), Firmware);
  Starts := True;
  Chunks := 0;
  for Index := 0 to Firmware.RegionCount - 1 do
    if not Firmware.Regions[Index].Skip then
    begin
      if DownloadStartCommand(Firmware.Regions[Index].Address) <> McuTargetAddressLength then
        Starts := False;
      Inc(Chunks, (Firmware.Regions[Index].Length + FirmwareChunkBytes - 1) div FirmwareChunkBytes);
    end;
  Check(Starts and (Chunks > 0), StrPas(Model^.Name) + ': the RAM code''s regions start with TARGET_ADDRESS_LEN_REQ ('
    + IntToStr(Chunks) + ' chunks)');
end;

procedure TestMediatekCommands(const Folder: string);
begin
  TestHeaders;
  TestSmallCommands;
  TestStationRecord;
  TestKeys;
  TestScan;
  TestRoc;
  TestNicCapabilities;
  TestDataPath;
  TestDownloadPlan(Folder, FindMediatekModel($7961));
  TestDownloadPlan(Folder, FindMediatekModel($7922));
end;

end.
