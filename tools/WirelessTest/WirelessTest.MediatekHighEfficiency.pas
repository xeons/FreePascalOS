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
  The MediaTek driver's HE (802.11ax) parts against mt76's layouts: the
  station record's HE, HE v2 and HE 6 GHz records (their place among
  the others and their fields), the BSS's HE basic and colour request,
  the HE capabilities element offered (bits, MCS maps, PPE thresholds)
  and the 6 GHz band capabilities, the access point's element read and
  intersected.
}
unit WirelessTest.MediatekHighEfficiency;

{$mode objfpc}{$H+}
{$pointermath on}

interface

procedure TestMediatekHighEfficiency;

implementation

uses
  SysUtils,
  TestChecks,
  MediatekWireless.Messages,
  MediatekWireless.Commands,
  MediatekWireless.HighEfficiency;

{$i WirelessTest.MediatekLayouts.inc}

var
  Buffer: array[0..4095] of Byte;

procedure CheckEquals(Expected, Got: Integer; const Name: string);
begin
  Check(Expected = Got, Name + ' is ' + IntToStr(Expected) + ' bytes (got ' + IntToStr(Got) + ')');
end;

function TopTags(Length: Integer): string;
var
  Offset, Count, Index: Integer;
begin
  Result := '';
  Count := GetWord(@Buffer[0], MtkAt_sta_req_hdr_tlv_num);
  Offset := MtkSize_sta_req_hdr;
  for Index := 1 to Count do
  begin
    Result := Result + IntToHex(GetWord(@Buffer[0], Offset), 2) + ' ';
    Inc(Offset, GetWord(@Buffer[0], Offset + 2));
  end;
  if Offset <> Length then
    Result := Result + '(length mismatch)';
end;

function FindTag(Tag: Word): Integer;
var
  Offset, Count, Index: Integer;
begin
  Result := -1;
  Count := GetWord(@Buffer[0], MtkAt_sta_req_hdr_tlv_num);
  Offset := MtkSize_sta_req_hdr;
  for Index := 1 to Count do
  begin
    if GetWord(@Buffer[0], Offset) = Tag then
      Exit(Offset);
    Inc(Offset, GetWord(@Buffer[0], Offset + 2));
  end;
end;

function SamplePeer: THeCapabilities;
const
  { An access point's element body: +HTC, padding 16 us, OM control,
    exponent 3, A-MSDU in A-MPDU, BSR, BQR; 40/80/160 MHz, LDPC, 0.8 us
    GI, STBC, DCM, ER SU, CQI and 1024-QAM; two streams, 160 MHz too. }
  Body: array[0..24] of Byte = ($01, $08, $08, $1A, $44, $00, $0C, $70, $0E, $36, $00, $00, $20, $C4, $11, $0A,
    $00, $FA, $FF, $FA, $FF, $FA, $FF, $FA, $FF);
begin
  Check(ParseHeCapabilities(@Body[0], SizeOf(Body), Result), 'an access point''s HE capabilities are read');
end;

procedure TestStationHe;
var
  Station: TStationRecordParameters;
  Length, At: Integer;
  Peer: THeCapabilities;
begin
  Peer := SamplePeer;
  Check((Peer.ReceiveMcs160 = $FFFA) and (Peer.ReceiveMcs8080 = HeMcsNone), 'the 160 MHz maps follow the 80 MHz ones');
  FillChar(Station, SizeOf(Station), 0);
  Station.WlanIndex := 1;
  Station.Enable := True;
  Station.HasPeer := True;
  Station.ConnectionType := ConnectionInfraAccessPoint;
  Station.State := StationStateAssociated;
  Station.UseHt := True;
  Station.UseVht := True;
  Station.UseHe := True;
  IntersectHeCapabilities(Peer, OwnHeCapabilities(2, 2), Station.He);
  Station.PhyType := PhyTypeOfdm or PhyTypeHt or PhyTypeVht or PhyTypeHe;
  Station.ChannelWidth := CommandWidth160;
  Station.ReceiveStreams := 2;
  Station.WeAreStation := True;
  FillChar(Buffer, SizeOf(Buffer), 0);
  Length := BuildStationRecord(@Buffer[0], SizeOf(Buffer), Station);
  Check(TopTags(Length) = '00 09 0A 0E 19 15 01 07 0D ',
    'HE and HE v2 come after VHT and before PHY, as mt76_connac_mcu_sta_tlv adds them (' + TopTags(Length) + ')');
  CheckEquals(MtkSize_sta_rec_he, StationHeBytes, 'sta_rec_he');
  CheckEquals(MtkSize_sta_rec_he_v2, StationHeV2Bytes, 'sta_rec_he_v2');
  CheckEquals(MtkSize_sta_rec_he_6g_capa, StationHe6GhzBytes, 'sta_rec_he_6g_capa');
  At := FindTag(StationRecordHe);
  Check(At > 0, 'STA_REC_HE is there');
  Check(GetWord(@Buffer[0], At + 2) = MtkSize_sta_rec_he, 'STA_REC_HE''s length');
  Check(GetLong(@Buffer[0], At + MtkAt_sta_rec_he_he_cap) = (HeCapHtc or HeCapBsr or HeCapOm or HeCapAmsduInAmpdu or
    HeCapBqr or HeCapLdpc or HeCapSuPpdu1Ltf8usGi or HeCapNdp4Ltf3dot2usGi or HeCapLe80TxStbc or HeCapLe80RxStbc or
    HeCapPartialBandwidthExtRange or HeCapSuMuPpdu4Ltf8usGi or HeCapGt80TxStbc or HeCapGt80RxStbc or
    HeCapErSuPpdu4Ltf8usGi or HeCapErSuPpdu1Ltf8usGi or HeCapTriggerCqi or HeCapRx1024QamUnderRu242), 'he_cap from the element''s bits (0x' +
    IntToHex(GetLong(@Buffer[0], At + MtkAt_sta_rec_he_he_cap), 8) + ')');
  Check(Buffer[At + MtkAt_sta_rec_he_t_frame_dur] = 2, 't_frame_dur (16 us)');
  Check(Buffer[At + MtkAt_sta_rec_he_max_ampdu_exp] = 3, 'max_ampdu_exp');
  Check(Buffer[At + MtkAt_sta_rec_he_bw_set] = 6, 'bw_set (40/80 and 160 MHz)');
  Check(Buffer[At + MtkAt_sta_rec_he_dcm_tx_mode] = 2, 'dcm_tx_mode');
  Check(Buffer[At + MtkAt_sta_rec_he_dcm_rx_mode] = 2, 'dcm_rx_mode');
  Check(Buffer[At + MtkAt_sta_rec_he_pkt_ext] = 2, 'pkt_ext');
  Check(GetWord(@Buffer[0], At + MtkAt_sta_rec_he_max_nss_mcs) = $FFFA, 'max_nss_mcs[BW80]');
  Check(GetWord(@Buffer[0], At + MtkAt_sta_rec_he_max_nss_mcs_1) = $FFFA, 'max_nss_mcs[BW160] at 160 MHz');
  Check(GetWord(@Buffer[0], At + MtkAt_sta_rec_he_max_nss_mcs_2) = 0, 'no 80+80');
  At := FindTag(StationRecordHeV2);
  Check(Buffer[At + MtkAt_sta_rec_he_v2_he_mac_cap] = $01, 'he_v2 he_mac_cap');
  Check(Buffer[At + MtkAt_sta_rec_he_v2_he_phy_cap] = $0C, 'he_v2 he_phy_cap');
  Check(Buffer[At + MtkAt_sta_rec_he_v2_pkt_ext] = 2, 'he_v2 pkt_ext');
  Check(GetWord(@Buffer[0], At + MtkAt_sta_rec_he_v2_max_nss_mcs_1) = $FFFA, 'he_v2 max_nss_mcs[BW160]');
  At := FindTag(StationRecordPhy);
  Check(Buffer[At + MtkAt_sta_rec_phy_phy_type] = PhyTypeOfdm or PhyTypeHt or PhyTypeVht or PhyTypeHe,
    'phy_type with the HE bit');
  { 6 GHz: STA_REC_HE_6G once associated. }
  Station.UseHt := False;
  Station.UseVht := False;
  Station.SixGigahertz := True;
  Station.He6GhzCapability := $36B8;
  Station.ChannelWidth := CommandWidth80;
  FillChar(Buffer, SizeOf(Buffer), 0);
  Length := BuildStationRecord(@Buffer[0], SizeOf(Buffer), Station);
  Check(TopTags(Length) = '00 0E 19 17 15 01 07 0D ', 'on 6 GHz STA_REC_HE_6G follows (' + TopTags(Length) + ')');
  At := FindTag(StationRecordHe);
  Check(GetWord(@Buffer[0], At + MtkAt_sta_rec_he_max_nss_mcs_1) = 0, 'below 160 MHz only the BW80 map');
  At := FindTag(StationRecordHe6Ghz);
  Check(GetWord(@Buffer[0], At + MtkAt_sta_rec_he_6g_capa_capa) = $36B8, 'he_6g capa');
  Station.State := StationStateNone;
  FillChar(Buffer, SizeOf(Buffer), 0);
  Length := BuildStationRecord(@Buffer[0], SizeOf(Buffer), Station);
  Check(FindTag(StationRecordHe6Ghz) < 0, 'no STA_REC_HE_6G before the association');
end;

procedure TestBssHe;
var
  Length: Integer;
begin
  FillChar(Buffer, SizeOf(Buffer), 0);
  Length := BuildBssHe(@Buffer[0], 0, True, True, 42, OwnHeCapabilities(1, 2));
  CheckEquals(MtkSize_mt76_connac_mcu_uni_add_bss_he_req, Length, 'uni_add_bss he_req');
  Check(GetWord(@Buffer[0], MtkAt_mt76_connac_mcu_uni_add_bss_he_req_he) = 5, 'UNI_BSS_INFO_HE_BASIC');
  Check(GetWord(@Buffer[0], MtkAt_mt76_connac_mcu_uni_add_bss_he_req_he + 2) = MtkSize_bss_info_uni_he,
    'HE basic''s length');
  Check(GetWord(@Buffer[0], MtkAt_mt76_connac_mcu_uni_add_bss_he_req_he + MtkAt_bss_info_uni_he_he_rts_thres) = 1023,
    'he_rts_thres');
  Check(Buffer[MtkAt_mt76_connac_mcu_uni_add_bss_he_req_he_he_pe_duration] = 4, 'he_pe_duration');
  Check(GetWord(@Buffer[0], MtkAt_mt76_connac_mcu_uni_add_bss_he_req_he + MtkAt_bss_info_uni_he_max_nss_mcs) = $FFFA,
    'our transmit map');
  Check(GetWord(@Buffer[0], MtkAt_mt76_connac_mcu_uni_add_bss_he_req_bss_color) = 4, 'UNI_BSS_INFO_BSS_COLOR');
  Check(GetWord(@Buffer[0], MtkAt_mt76_connac_mcu_uni_add_bss_he_req_bss_color + 2) = MtkSize_bss_info_uni_bss_color,
    'BSS colour''s length');
  Check((Buffer[MtkAt_mt76_connac_mcu_uni_add_bss_he_req_bss_color_enable] = 1) and
    (Buffer[MtkAt_mt76_connac_mcu_uni_add_bss_he_req_bss_color_bss_color] = 42), 'the colour');
end;

procedure TestOwnElement;
const
  Ppe2: array[0..6] of Byte = ($79, $1C, $C7, $71, $1C, $C7, $71);
  Ppe1: array[0..3] of Byte = ($78, $1C, $C7, $71);
  Operation: array[0..5] of Byte = ($04, $00, $00, $2A, $00, $00);
var
  Element: array[0..63] of Byte;
  Length: Integer;
  Read: THeCapabilities;
  Color: Byte;
begin
  FillChar(Element, SizeOf(Element), 0);
  Length := BuildOwnHeCapabilities(@Element[0], 1, 2);
  Check((Length = 31) and (Element[0] = 255) and (Element[1] = 29) and (Element[2] = 35),
    'the MT7921''s element: 6 + 11 bytes, the 80 MHz maps, 7 bytes of PPE thresholds (' + IntToStr(Length) + ')');
  Check((Element[3] = $01) and (Element[4] = $08) and (Element[6] = $1A) and (Element[7] = $40), 'its MAC bits');
  Check((Element[9] = $66) and (Element[10] = $70) and (Element[11] = $CE) and (Element[12] = $12) and
    (Element[13] = $0D) and (Element[14] = $C0) and (Element[15] = $B3) and (Element[16] = $06) and
    (Element[17] = $42) and (Element[18] = $3F), 'its PHY bits as mt7921_init_he_caps sets them for a station');
  Check(CompareMem(@Element[24], @Ppe2[0], SizeOf(Ppe2)), 'mt76_connac_gen_ppe_thresh for two streams');
  Check(ParseHeCapabilities(@Element[3], Element[1] - 1, Read) and (Read.ReceiveMcs80 = $FFFA) and
    (Read.TransmitMcs80 = $FFFA), 'the element reads back');
  Length := BuildOwnHeCapabilities(@Element[0], 2, 2);
  Check((Length = 35) and (Element[9] = $6E) and (Element[13] = $6D) and (Element[17] = $4E),
    'the MT7922 adds 160 MHz, its beamformee STS and the 160 MHz PPDUs');
  Check((GetWord(@Element[0], 24) = $FFFA) and (GetWord(@Element[0], 26) = $FFFA), 'and the 160 MHz maps');
  Length := BuildOwnHeCapabilities(@Element[0], 1, 1);
  Check((Length = 28) and (GetWord(@Element[0], 20) = $FFFE) and CompareMem(@Element[24], @Ppe1[0], SizeOf(Ppe1)),
    'one stream: its map and 4 bytes of thresholds');
  Length := BuildOwnHe6GhzCapabilities(@Element[0], 0, $00000002 or (7 shl 23) or $30000000);
  Check((Length = 5) and (Element[2] = 59) and (GetWord(@Element[0], 3) = $36B8),
    'the 6 GHz capabilities: exponent 7, 11454-byte MPDUs, SM power save off, antenna patterns');
  Check(IntersectHeMcs($FFFA, $FFFE) = $FFFE, 'MCS maps intersect stream by stream');
  Check(IntersectHeMcs($FFF0, $FFFA) = $FFF0, 'the lower MCS range wins');
  Check(ParseHeOperationColor(@Operation[0], SizeOf(Operation), Color) and (Color = 42), 'the BSS colour');
end;

procedure TestMediatekHighEfficiency;
begin
  TestStationHe;
  TestBssHe;
  TestOwnElement;
end;

end.
