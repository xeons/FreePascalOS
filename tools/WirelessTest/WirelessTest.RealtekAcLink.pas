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
  The rtw88 port's link-time parts (the RTL8821CE): the power-save and
  coexistence H2C commands (fw.h's SET_PWR_MODE_*, RSVD_PAGE,
  BT_MP_INFO, IGNORE_WLAN_ACTION), rtw_build_rsvd_page's layout of the
  station's reserved pages, rtw_tx_report_handle's V0 and V1 reports,
  rtw_coex_bt_info_notify on canned C2H_BT_INFO payloads, the TX
  descriptor's A-MPDU, RTS and report fields, the ADDBA request and
  response, ieee80211_start_tx_ba_session's checks, the block-ack
  request (ieee80211_rx_h_ctrl) and regd.c's map.
}
unit WirelessTest.RealtekAcLink;

{$mode objfpc}{$H+}

interface

procedure TestRealtekAcLink;

implementation

uses
  SysUtils,
  TestChecks,
  RealtekWirelessAc.Registers,
  RealtekWirelessAc.CommandLayouts,
  RealtekWirelessAc.BluetoothInfo,
  RealtekWirelessAc.Descriptors,
  RealtekWirelessAc.BlockAckFrames,
  RealtekWirelessAc.RegulatoryMap,
  Wireless.Adapters,
  MediatekWireless.BlockAckCommands,
  MediatekWireless.Reorder;

function SameBytes(constref Command: TH2cCommand; const Expected: array of Byte): Boolean;
var
  Index: Integer;
begin
  Result := Length(Expected) = Length(Command);
  if Result then
    for Index := 0 to High(Expected) do
      if Command[Index] <> Expected[Index] then
        Exit(False);
end;

procedure TestCommands;
var
  Command: TH2cCommand;
begin
  { rtw_enter_lps: mode 1 (POWER_MODE_LPS), rlbm 1, smart_ps 2, awake
    interval 1, port 0, state RF_OFF (0x04). }
  BuildSetPowerMode(Command, 1, 1, 2, 1, 0, $04);
  Check(SameBytes(Command, [$20, $01, $21, $01, $00, $04, $00, $00]), 'rtw88: SET_PWR_MODE entering LPS');
  { rtw_leave_lps: ACTIVE, rlbm 0, smart_ps 0, ALL_ON (0x0C). }
  BuildSetPowerMode(Command, 0, 0, 0, 1, 0, $0C);
  Check(SameBytes(Command, [$20, $00, $00, $01, $00, $0C, $00, $00]), 'rtw88: SET_PWR_MODE leaving LPS');
  { The port's bits 7:5 of word 1. }
  BuildSetPowerMode(Command, 0, 0, 0, 0, 3, 0);
  Check(Command[4] = $60, 'rtw88: SET_PWR_MODE''s port ID');
  BuildReservedPageCommand(Command, 0, 1, 3, 2);
  Check(SameBytes(Command, [$00, $00, $01, $03, $02, $00, $00, $00]),
    'rtw88: RSVD_PAGE with PS-Poll 1, null 3, QoS null 2');
  BuildBluetoothMpInfoQuery(Command, BtMpInfoOpScanType, 0, 0, 0);
  Check(SameBytes(Command, [$67, $00, $2D, $00, $00, $00, $00, $00]), 'rtw88: QUERY_BT_MP_INFO for the scan type');
  BuildBluetoothMpInfoQuery(Command, $32, 2, 3, 4);
  Check(SameBytes(Command, [$67, $00, $32, $02, $03, $04, $00, $00]), 'rtw88: QUERY_BT_MP_INFO''s parameters');
  BuildIgnoreWlanAction(Command, True);
  Check(SameBytes(Command, [$63, $01, $00, $00, $00, $00, $00, $00]), 'rtw88: IGNORE_WLAN_ACTION on');
  BuildIgnoreWlanAction(Command, False);
  Check(SameBytes(Command, [$63, $00, $00, $00, $00, $00, $00, $00]), 'rtw88: IGNORE_WLAN_ACTION off');
end;

procedure TestReservedPages;
var
  Layout: TReservedPageLayout;
begin
  { The dummy (1 byte), then PS-Poll, QoS null, null, LPS_PG_DPK and
    LPS_PG_INFO each with its 48-byte descriptor. }
  Check(LayoutReservedPages([1, 16 + 48, 26 + 48, 24 + 48, LpsPgDpkBytes + 48, LpsPgInfoBytes + 48], 8, Layout),
    'rtw88: the station''s reserved pages fit');
  Check((Layout.Pages[0] = 0) and (Layout.Pages[1] = 1) and (Layout.Pages[2] = 2) and (Layout.Pages[3] = 3) and
    (Layout.Pages[4] = 4) and (Layout.Pages[5] = 6), 'rtw88: pages 0, 1, 2, 3, 4 and 6 (the DPK takes two)');
  Check((Layout.Offsets[1] = 80) and (Layout.Offsets[2] = 208) and (Layout.Offsets[5] = 720),
    'rtw88: page_margin + page_size * (page - 1)');
  Check((Layout.TotalPages = 7) and (Layout.Size = 6 * 128 + 80), 'rtw88: 7 pages, (7 - 1) * 128 + 80 bytes');
  Check(not LayoutReservedPages([1, 16 + 48, 26 + 48, 24 + 48, LpsPgDpkBytes + 48, LpsPgInfoBytes + 48], 6, Layout),
    'rtw88: rsvd page over size');
  Check(TransmitReportSequence(1) = $04, 'rtw88: TX report sequence 1');
  Check(TransmitReportSequence(63) = $FC, 'rtw88: TX report sequence 63');
  Check(TransmitReportSequence(64) = $00, 'rtw88: TX report sequence wraps at 64');
end;

procedure TestTransmitReports;
const
  ReportV0: array[0..6] of Byte = ($00, $11, $22, $33, $44, $55, $0B);
  FailedV0: array[0..6] of Byte = ($40, $00, $00, $00, $00, $00, $08);
  ReportV1: array[0..9] of Byte = ($FF, $FF, $FF, $FF, $FF, $FF, $FF, $FF, $13, $3F);
  FailedV1: array[0..9] of Byte = ($00, $00, $00, $00, $00, $00, $00, $00, $10, $80);
var
  Sequence: Byte;
  Acked: Boolean;
begin
  Check(ParseTransmitReport(@ReportV0[0], Length(ReportV0), False, Sequence, Acked) and (Sequence = $08) and Acked,
    'rtw88: a C2H_CCX_TX_RPT acked (sequence byte 6 & 0xfc)');
  Check(ParseTransmitReport(@FailedV0[0], Length(FailedV0), False, Sequence, Acked) and (Sequence = $08) and
    not Acked, 'rtw88: a C2H_CCX_TX_RPT not acked (byte 0 & 0xc0)');
  Check(ParseTransmitReport(@ReportV1[0], Length(ReportV1), True, Sequence, Acked) and (Sequence = $10) and Acked,
    'rtw88: a C2H_CCX_RPT acked (bytes 8 and 9)');
  Check(ParseTransmitReport(@FailedV1[0], Length(FailedV1), True, Sequence, Acked) and not Acked,
    'rtw88: a C2H_CCX_RPT not acked');
  Check(not ParseTransmitReport(@ReportV1[0], 9, True, Sequence, Acked), 'rtw88: a short C2H_CCX_RPT');
end;

procedure TestBluetoothInfo;
const
  { From BT (BT_RSP): connected, ACL busy, A2DP; 2 retries; RSSI 0x2A;
    A2DP active; bitpool 0x35. }
  A2dp: array[0..6] of Byte = ($01, $49, $02, $2A, $00, $04, $35);
  { BT: inquiry/page and a link set up. }
  Inquiry: array[0..6] of Byte = ($01, $05, $A0, $30, $04, $00, $00);
  Calibration: array[0..1] of Byte = ($03, $02);
var
  Info: TAcBluetoothInfo;
  Disabled: Boolean;
  Outcome: TBluetoothInfoResult;
begin
  FillChar(Info, SizeOf(Info), 0);
  Disabled := True;
  ParseBluetoothInfo(Info, @A2dp[0], Length(A2dp), Disabled, 0, 0, Outcome);
  Check((Outcome.Outcome = BluetoothInfoUpdated) and not Disabled and Info.Reenable and
    ((Outcome.Actions and BluetoothQueueReenable) <> 0), 'rtw88 coex: a BT_RSP report re-enables BT');
  Check(Info.AclBusy and (Info.Counters[CoexCntBtRetry] = 2) and (Info.Counters[CoexCntBtPopevent] = 1),
    'rtw88 coex: ACL busy, retries and the pop event');
  Check(Info.Rssi = $2A * 2 + 10, 'rtw88 coex: COEX_BTRSSI_RATIO''s RSSI');
  Check(Info.A2dpActive and (Info.A2dpBitpool = $35) and not Info.A2dpSink, 'rtw88 coex: A2DP active, bitpool');
  Check(UpdateBluetoothProfiles(Info) = CoexBtstatusAclBusy, 'rtw88 coex: BT_STATUS ACL busy');
  Check(Info.A2dpExist and not Info.HidExist and not Info.PanExist and (Info.ProfileCount = 1),
    'rtw88 coex: the A2DP profile alone');
  Check(CoexAlgorithm(Info) = CoexAlgoA2dp, 'rtw88 coex: COEX_ALGO_A2DP');
  ParseBluetoothInfo(Info, @A2dp[0], Length(A2dp), Disabled, 0, 0, Outcome);
  Check((Outcome.Outcome = BluetoothInfoUnchanged) and (Outcome.Actions = 0),
    'rtw88 coex: the same report again is skipped');
  ParseBluetoothInfo(Info, @A2dp[0], 6, Disabled, 0, 0, Outcome);
  Check(Outcome.Outcome = BluetoothInfoUnchanged, 'rtw88 coex: a report not COEX_BTINFO_LENGTH long');
  ParseBluetoothInfo(Info, @Inquiry[0], Length(Inquiry), Disabled, 0, 0, Outcome);
  Check((Outcome.Outcome = BluetoothInfoUpdated) and Info.InquiryPage and Info.InquiryRemain and Info.Inquiry and
    Info.Page and ((Outcome.Actions and BluetoothCancelRemain) <> 0), 'rtw88 coex: inquiry and page');
  Check(((Outcome.Actions and BluetoothQueueRelink) <> 0) and (Outcome.RelinkSeconds = 6) and Info.SetupLink,
    'rtw88 coex: a link set up after a re-enable: relink in 6 s');
  Check(UpdateBluetoothProfiles(Info) = CoexBtstatusInqPage, 'rtw88 coex: BT_STATUS inquiry/page');
  ParseBluetoothInfo(Info, @Calibration[0], Length(Calibration), Disabled, 0, 0, Outcome);
  Check((Outcome.Outcome = BluetoothInfoCalibration) and (Info.Counters[CoexCntBtIqkfail] = 1),
    'rtw88 coex: a BT IQK failure');
end;

procedure TestDescriptorFields;
var
  Info: TTransmitInfo;
  Descriptor: array[0..47] of Byte;

  function DescriptorWord(Index: Integer): LongWord;
  begin
    Result := Descriptor[Index * 4] or (LongWord(Descriptor[Index * 4 + 1]) shl 8) or
      (LongWord(Descriptor[Index * 4 + 2]) shl 16) or (LongWord(Descriptor[Index * 4 + 3]) shl 24);
  end;

begin
  FillChar(Info, SizeOf(Info), 0);
  Info.AmpduEnable := True;
  { get_tx_ampdu_factor for ht_cap.ampdu_factor 3: (BIT(2) << 3) - 1;
    density 5 (4 us). }
  Info.AmpduFactor := (4 shl 3) - 1;
  Info.AmpduDensity := 5;
  Info.Report := True;
  Info.SoftwareDefine := $FC;
  FillTransmitDescriptor(@Descriptor[0], Info);
  Check(DescriptorWord(2) = $00581000, 'rtw88 TX: AGG_EN, SPE_RPT and AMPDU_DEN in word 2');
  Check(DescriptorWord(3) = $003E0000, 'rtw88 TX: MAX_AGG_NUM 31 in word 3');
  Check(DescriptorWord(6) = $FC, 'rtw88 TX: the report''s sequence in SW_DEFINE');
  FillChar(Info, SizeOf(Info), 0);
  Info.Rts := True;
  Info.Rate := DescRate54m;
  FillTransmitDescriptor(@Descriptor[0], Info);
  Check(DescriptorWord(3) = $1000, 'rtw88 TX: USE_RTS');
  Check(DescriptorWord(4) = (LongWord(DescRate24m) shl 24) or DescRate54m, 'rtw88 TX: RTSRATE 24M');
  Check(DescriptorWord(5) = $1000, 'rtw88 TX: DATA_RTS_SHORT');
end;

procedure TestBlockAck;
const
  Peer: array[0..5] of Byte = ($02, $11, $22, $33, $44, $55);
  Own: array[0..5] of Byte = ($02, $AA, $BB, $CC, $DD, $EE);
  { WLAN_ACTION_ADDBA_RESP: token 7, success, A-MSDU, TID 5, window
    32, timeout 0. }
  Response: array[0..8] of Byte = ($03, $01, $07, $00, $00, $15, $08, $00, $00);
  Large: array[0..8] of Byte = ($03, $01, $07, $25, $00, $14, $40, $00, $00);
var
  Frame: array[0..AddBlockAckRequestBytes - 1] of Byte;
  Parsed: TAddBlockAckResponse;
  Tid: TAcAggregationTid;
  Body: array[0..23] of Byte;
begin
  Check(BuildAddBlockAckRequest(@Frame[0], Peer, Own, 9, 6, MaximumAggregationBuffer, 0, $123) = 33,
    'rtw88 BA: the ADDBA request is 33 bytes');
  Check((Frame[0] = $D0) and (Frame[4] = $02) and (Frame[9] = $55) and (Frame[10] = $02) and (Frame[15] = $EE) and
    (Frame[16] = $02) and (Frame[21] = $55), 'rtw88 BA: an action frame to the access point');
  Check((Frame[24] = 3) and (Frame[25] = 0) and (Frame[26] = 9), 'rtw88 BA: category BACK, ADDBA_REQ, token');
  { AMSDU | POLICY | TID 6 << 2 | 64 << 6 = 0x101B. }
  Check((Frame[27] = $1B) and (Frame[28] = $10), 'rtw88 BA: the capability (A-MSDU, immediate, TID 6, 64)');
  Check((Frame[29] = 0) and (Frame[30] = 0) and (Frame[31] = $30) and (Frame[32] = $12),
    'rtw88 BA: no timeout, the starting sequence 0x123 << 4');
  Check(ParseAddBlockAckResponse(@Response[0], Length(Response), Parsed) and (Parsed.Token = 7) and
    (Parsed.Status = 0) and Parsed.Amsdu and (Parsed.Tid = 5) and (Parsed.BufferSize = 32),
    'rtw88 BA: the ADDBA response''s fields');
  Check(ParseAddBlockAckResponse(@Large[0], Length(Large), Parsed) and (Parsed.Status = 37) and
    (Parsed.BufferSize = MaximumAggregationBuffer), 'rtw88 BA: a declined response; the window capped at 64');
  Check(not ParseAddBlockAckResponse(@Response[0], 8, Parsed), 'rtw88 BA: a short response');
  FillChar(Tid, SizeOf(Tid), 0);
  Check(CheckAggregationStart(Tid, 100000, True, False, False) = StartAggregation, 'rtw88 BA: a session may start');
  Check(CheckAggregationStart(Tid, 100000, False, False, True) = StartInvalid, 'rtw88 BA: no HT, -EINVAL');
  Check(CheckAggregationStart(Tid, 100000, True, True, False) = StartInvalid,
    'rtw88 BA: MFP before the port is authorized, -EINVAL');
  Tid.Attempts := 4;
  Tid.LastAttempt := 100000;
  Check(CheckAggregationStart(Tid, 110000, True, False, False) = StartBusy, 'rtw88 BA: 4 tries within 15 s, -EBUSY');
  Check(CheckAggregationStart(Tid, 115000, True, False, False) = StartAggregation, 'rtw88 BA: after 15 s again');
  Tid.Attempts := 16;
  Check(CheckAggregationStart(Tid, 200000, True, False, False) = StartBusy, 'rtw88 BA: over 15 tries, -EBUSY');
  Tid.Attempts := 0;
  Tid.State := AggregationRequested;
  Check(CheckAggregationStart(Tid, 200000, True, False, False) = StartAlready, 'rtw88 BA: a request in flight');
  FillChar(Body, SizeOf(Body), 0);
  Body[6] := $08;
  Body[7] := $00;
  Check(FrameWantsAggregation(@Body[0], SizeOf(Body), 0, False), 'rtw88 BA: an IPv4 frame asks for a session');
  Check(not FrameWantsAggregation(@Body[0], SizeOf(Body), 0, True), 'rtw88 BA: not on the voice queue');
  Body[6] := $88;
  Body[7] := $8E;
  Check(not FrameWantsAggregation(@Body[0], SizeOf(Body), 0, False), 'rtw88 BA: not for EAPOL');
end;

{ ieee80211_rx_h_ctrl's view of a block-ack request, and the reorder
  buffer it moves (the frames after a hole handed on at once). }
var
  BarDelivered: array[0..15] of Word;
  BarDeliveredCount: Integer;

procedure RecordBarFrame(Context: Pointer; Frame: PByte; Length: Integer; const Info: TWirelessReceiveInfo);
begin
  if BarDeliveredCount <= High(BarDelivered) then
    BarDelivered[BarDeliveredCount] := Frame[0] or (Word(Frame[1]) shl 8);
  Inc(BarDeliveredCount);
end;

procedure TestBlockAckRequest;
const
  { A BAR from 02:11:22:33:44:55 to 02:AA:BB:CC:DD:EE: TID 0
    (control 0x0004: compressed bitmap), start 0x065 << 4. }
  Request: array[0..19] of Byte = ($84, $00, $00, $00, $02, $AA, $BB, $CC, $DD, $EE, $02, $11, $22, $33, $44, $55,
    $04, $00, $50, $06);
var
  Tid: Byte;
  Start: Word;
  ReorderTid: TMediatekReorderTid;
  Pool: PMediatekReorderPool;
  Info: TWirelessReceiveInfo;
  Payload: array[0..1] of Byte;
  Sequence: Word;
begin
  { The parser and unexpected_agg are MediatekWireless.BlockAckCommands'
    (WirelessTest.MediatekBlockAck); here rtw88's use of them. }
  Check(ParseBlockAckRequest(@Request[0], SizeOf(Request), Tid, Start) and (Tid = 0) and (Start = $65),
    'rtw88 BAR: the TID and starting sequence number');
  { Frames 0x64 lost, 0x65 to 0x67 held behind it: the request for 0x65
    gives up on 0x64 and hands the three on at once. }
  New(Pool);
  FillChar(Pool^, SizeOf(Pool^), 0);
  FillChar(Info, SizeOf(Info), 0);
  StartMediatekReorder(ReorderTid, 0, $63, 64);
  BarDeliveredCount := 0;
  for Sequence := $63 to $67 do
    if Sequence <> $64 then
    begin
      Payload[0] := Sequence and $FF;
      Payload[1] := Sequence shr 8;
      ReorderMediatekFrame(ReorderTid, Pool^, Sequence, @Payload[0], SizeOf(Payload), Info, 1000, @RecordBarFrame,
        nil);
    end;
  Check((BarDeliveredCount = 1) and (BarDelivered[0] = $63) and (ReorderTid.FrameCount = 3),
    'rtw88 BAR: three frames held behind the hole');
  ReleaseMediatekReorderTo(ReorderTid, Pool^, $65, @RecordBarFrame, nil);
  Check((BarDeliveredCount = 4) and (BarDelivered[1] = $65) and (BarDelivered[3] = $67) and
    (ReorderTid.FrameCount = 0) and (ReorderTid.Head = $68), 'rtw88 BAR: the window moved past the hole at once');
  Dispose(Pool);
end;

{ ieee80211_rx_h_check_dup on canned headers. }
procedure TestDuplicates;
var
  Last: array[0..16] of Word;
  Frame: array[0..31] of Byte;
  Index: Integer;
begin
  for Index := 0 to 16 do
    Last[Index] := $FFFF;
  { QoS data from the AP (FromDS), TID 5, sequence control 0x1230. }
  FillChar(Frame, SizeOf(Frame), 0);
  Frame[0] := $88;
  Frame[1] := $02;
  Frame[4] := $02;
  Frame[22] := $30;
  Frame[23] := $12;
  Frame[24] := 5;
  Check(not IsDuplicateFrame(Last, @Frame[0], 26) and (Last[5] = $1230), 'rtw88 dup: the first copy, remembered');
  Check(not IsDuplicateFrame(Last, @Frame[0], 26), 'rtw88 dup: the same number without the retry bit passes');
  Frame[1] := $0A;
  Check(IsDuplicateFrame(Last, @Frame[0], 26), 'rtw88 dup: a retry of the last one is dropped');
  Frame[24] := 6;
  Check(not IsDuplicateFrame(Last, @Frame[0], 26) and (Last[6] = $1230), 'rtw88 dup: per TID');
  Frame[24] := $0D;
  Check(not IsDuplicateFrame(Last, @Frame[0], 26) and (Last[13] = $1230), 'rtw88 dup: TID mask 0x0f');
  { Non-QoS data and management frames share the last entry. }
  Frame[0] := $08;
  Check(not IsDuplicateFrame(Last, @Frame[0], 24) and (Last[16] = $1230), 'rtw88 dup: non-QoS in the last entry');
  Frame[0] := $D0;
  Check(IsDuplicateFrame(Last, @Frame[0], 24), 'rtw88 dup: a retried action frame with the same number');
  { Not checked: QoS null, null, control, group-addressed. }
  Frame[0] := $C8;
  Check(not IsDuplicateFrame(Last, @Frame[0], 26), 'rtw88 dup: QoS null not checked');
  Frame[0] := $48;
  Check(not IsDuplicateFrame(Last, @Frame[0], 24), 'rtw88 dup: null function not checked');
  Frame[0] := $84;
  Check(not IsDuplicateFrame(Last, @Frame[0], 24), 'rtw88 dup: control frames not checked');
  Frame[0] := $08;
  Frame[4] := $01;
  Check(not IsDuplicateFrame(Last, @Frame[0], 24), 'rtw88 dup: group-addressed frames not checked');
  Frame[4] := $02;
  Check(not IsDuplicateFrame(Last, @Frame[0], 23), 'rtw88 dup: a runt is not checked');
end;

procedure TestRegulatory;
var
  Band2g, Band5g: Byte;
begin
  Check(RegulatoryCountryCount = 239, 'rtw88 regd: rtw_reg_map''s 239 countries');
  Check(LookupRealtekCountry('U', 'S', Band2g, Band5g) and (Band2g = RtwRegdFcc) and (Band5g = RtwRegdFcc),
    'rtw88 regd: US is FCC');
  Check(LookupRealtekCountry('J', 'P', Band2g, Band5g) and (Band2g = RtwRegdMkk) and (Band5g = RtwRegdMkk),
    'rtw88 regd: JP is MKK');
  Check(LookupRealtekCountry('G', 'B', Band2g, Band5g) and (Band2g = RtwRegdUk) and (Band5g = RtwRegdUk),
    'rtw88 regd: GB is UK');
  Check(LookupRealtekCountry('T', 'V', Band2g, Band5g) and (Band2g = RtwRegdEtsi) and (Band5g = RtwRegdWw),
    'rtw88 regd: TV is ETSI on 2.4 GHz, worldwide on 5 GHz');
  Check(LookupRealtekCountry('Z', 'W', Band2g, Band5g) and (Band2g = RtwRegdEtsi), 'rtw88 regd: the last entry');
  Check(not LookupRealtekCountry(#$FF, #$FF, Band2g, Band5g) and (Band2g = RtwRegdWw) and (Band5g = RtwRegdWw),
    'rtw88 regd: an unprogrammed efuse is worldwide');
  Check(not LookupRealtekCountry('0', '0', Band2g, Band5g), 'rtw88 regd: 00 is not in the map');
end;

procedure TestRealtekAcLink;
begin
  TestCommands;
  TestReservedPages;
  TestTransmitReports;
  TestBluetoothInfo;
  TestDescriptorFields;
  TestBlockAck;
  TestBlockAckRequest;
  TestDuplicates;
  TestRegulatory;
end;

end.
