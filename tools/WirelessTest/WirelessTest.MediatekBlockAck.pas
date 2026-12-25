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
  The MediaTek driver's block-ack sessions: the WTBL and STA_REC_BA
  commands against mt76's layouts, the ADDBA request read and its
  response, the DELBA, and the reorder buffer (mt76's agg-rx.c) driven
  through its cases - in order, a hole filled, old frames, a session not
  started yet, a frame beyond the window, a duplicate slot, a block-ack
  request and the timeouts.
}
unit WirelessTest.MediatekBlockAck;

{$mode objfpc}{$H+}
{$pointermath on}

interface

procedure TestMediatekBlockAck;

implementation

uses
  SysUtils,
  TestChecks,
  Wireless.Adapters,
  MediatekWireless.Messages,
  MediatekWireless.BlockAckCommands,
  MediatekWireless.Reorder;

{$i WirelessTest.MediatekLayouts.inc}

var
  Buffer: array[0..255] of Byte;
  Delivered: string;
  Pool: TMediatekReorderPool;

procedure TestCommands;
const
  Peer: array[0..5] of Byte = ($02, $11, $22, $33, $44, $55);
var
  Length, At: Integer;
begin
  FillChar(Buffer, SizeOf(Buffer), 0);
  Length := BuildWtblBlockAck(@Buffer[0], 0, 0, 1, 5, False, True, 300, 64, Peer);
  Check(Length = MtkSize_sta_req_hdr + 4 + MtkSize_wtbl_req_hdr + MtkSize_wtbl_ba,
    'the WTBL block-ack command''s length (' + IntToStr(Length) + ')');
  Check((GetWord(@Buffer[0], MtkAt_sta_req_hdr_tlv_num) = 1) and (Buffer[MtkAt_sta_req_hdr_wlan_idx_lo] = 1),
    'its station header');
  Check((GetWord(@Buffer[0], 8) = $0D) and (GetWord(@Buffer[0], 10) = 4 + MtkSize_wtbl_req_hdr + MtkSize_wtbl_ba),
    'STA_REC_WTBL holding the WTBL request');
  Check((Buffer[12 + MtkAt_wtbl_req_hdr_operation] = 2) and (GetWord(@Buffer[0], 12 + MtkAt_wtbl_req_hdr_tlv_num) = 1),
    'WTBL_SET with one record');
  At := 12 + MtkSize_wtbl_req_hdr;
  Check((GetWord(@Buffer[0], At) = 8) and (GetWord(@Buffer[0], At + 2) = MtkSize_wtbl_ba), 'WTBL_BA');
  Check((Buffer[At + MtkAt_wtbl_ba_tid] = 5) and (Buffer[At + MtkAt_wtbl_ba_ba_type] = BlockAckRecipient) and
    (GetWord(@Buffer[0], At + MtkAt_wtbl_ba_ba_winsize) = 64) and (Buffer[At + MtkAt_wtbl_ba_peer_addr + 5] = $55) and
    (Buffer[At + MtkAt_wtbl_ba_rst_ba_tid] = 5) and (Buffer[At + MtkAt_wtbl_ba_rst_ba_sel] = 0) and
    (Buffer[At + MtkAt_wtbl_ba_rst_ba_sb] = 1), 'a recipient''s WTBL entry (mt76_connac_mcu_wtbl_ba_tlv)');
  FillChar(Buffer, SizeOf(Buffer), 0);
  BuildWtblBlockAck(@Buffer[0], 0, 0, 1, 2, True, True, 77, 32, Peer);
  At := 12 + MtkSize_wtbl_req_hdr;
  Check((Buffer[At + MtkAt_wtbl_ba_ba_type] = BlockAckOriginator) and (GetWord(@Buffer[0], At + MtkAt_wtbl_ba_sn) = 77)
    and (Buffer[At + MtkAt_wtbl_ba_ba_en] = 1) and (GetWord(@Buffer[0], At + MtkAt_wtbl_ba_ba_winsize) = 32),
    'an originator''s WTBL entry');
  FillChar(Buffer, SizeOf(Buffer), 0);
  Length := BuildStationBlockAck(@Buffer[0], 0, 0, 1, 5, False, True, True, 300, 64);
  Check(Length = MtkSize_sta_req_hdr + MtkSize_sta_rec_ba, 'STA_REC_BA''s command length');
  At := MtkSize_sta_req_hdr;
  Check((GetWord(@Buffer[0], At) = $06) and (GetWord(@Buffer[0], At + 2) = MtkSize_sta_rec_ba) and
    (Buffer[At + MtkAt_sta_rec_ba_tid] = 5) and (Buffer[At + MtkAt_sta_rec_ba_ba_type] = BlockAckRecipient) and
    (Buffer[At + MtkAt_sta_rec_ba_amsdu] = 1) and (Buffer[At + MtkAt_sta_rec_ba_ba_en] = 1 shl 5) and
    (GetWord(@Buffer[0], At + MtkAt_sta_rec_ba_ssn) = 300) and (GetWord(@Buffer[0], At + MtkAt_sta_rec_ba_winsize) = 64),
    'STA_REC_BA (mt76_connac_mcu_sta_ba_tlv: ba_en is the TID''s bit)');
  FillChar(Buffer, SizeOf(Buffer), 0);
  BuildStationBlockAck(@Buffer[0], 0, 0, 1, 5, False, False, False, 0, 0);
  Check(Buffer[MtkSize_sta_req_hdr + MtkAt_sta_rec_ba_ba_en] = 0, 'ending a session clears ba_en');
end;

procedure TestActionFrames;
const
  { ADDBA request: token 9, A-MSDU, immediate, TID 6, 64 buffers;
    timeout 0; SSN 1234. }
  Body: array[0..8] of Byte = (3, 0, 9, $1B, $10, 0, 0, $20, $4D);
  Delba: array[0..5] of Byte = (3, 2, $00, $68, 37, 0);
  Address: array[0..5] of Byte = (1, 2, 3, 4, 5, 6);
var
  Request: TAddBlockAckRequest;
  Tid: Byte;
  Initiator: Boolean;
  Length: Integer;
begin
  Check(ParseAddBlockAckRequest(@Body[0], SizeOf(Body), Request) and (Request.Token = 9) and Request.Amsdu and
    (Request.Policy = 1) and (Request.Tid = 6) and (Request.BufferSize = 64) and (Request.Ssn = 1234),
    'an ADDBA request is read');
  FillChar(Buffer, SizeOf(Buffer), 0);
  Length := BuildAddBlockAckResponse(@Buffer[0], Address, Address, Address, Request, StatusSuccess, 32, True);
  Check((Length = 33) and (Buffer[0] = $D0) and (Buffer[24] = 3) and (Buffer[25] = 1) and (Buffer[26] = 9) and
    (GetWord(@Buffer[0], 27) = 0) and (GetWord(@Buffer[0], 29) = (1 or 2 or (6 shl 2) or (32 shl 6))),
    'the ADDBA response: token, success, A-MSDU, immediate, TID, the window granted');
  Check(ParseDeleteBlockAck(@Delba[0], SizeOf(Delba), Tid, Initiator) and (Tid = 6) and Initiator,
    'a DELBA from the session''s originator');
  Length := BuildDeleteBlockAck(@Buffer[0], Address, Address, Address, 3, False, 37);
  Check((Length = 30) and (Buffer[25] = 2) and (GetWord(@Buffer[0], 26) = 3 shl 12) and (GetWord(@Buffer[0], 28) = 37),
    'our DELBA');
end;

procedure Record_(Context: Pointer; Frame: PByte; Length: Integer; const Info: TWirelessReceiveInfo);
begin
  Delivered := Delivered + IntToStr(GetWord(Frame, 0)) + ' ';
end;

function Offer(var Tid: TMediatekReorderTid; Sn: Word; Now: QWord): TMediatekReorderVerdict;
var
  Frame: array[0..15] of Byte;
  Info: TWirelessReceiveInfo;
begin
  FillChar(Frame, SizeOf(Frame), 0);
  FillChar(Info, SizeOf(Info), 0);
  PutWord(@Frame[0], 0, Sn);
  Result := ReorderMediatekFrame(Tid, Pool, Sn, @Frame[0], SizeOf(Frame), Info, Now, @Record_, nil);
end;

procedure TestReorder;
var
  Tid: TMediatekReorderTid;
begin
  FillChar(Pool, SizeOf(Pool), 0);
  StartMediatekReorder(Tid, 0, 100, 8);
  Delivered := '';
  Check(Offer(Tid, 100, 0) = MediatekReorderPassed, 'the frame at the head passes');
  Check((Offer(Tid, 102, 0) = MediatekReorderHeld) and (Offer(Tid, 103, 0) = MediatekReorderHeld),
    'frames behind a hole are held');
  Check(Offer(Tid, 101, 0) = MediatekReorderPassed, 'the hole filled');
  Check(Delivered = '100 101 102 103 ', 'handed on in order (' + Delivered + ')');
  Check((Tid.Head = 104) and (Tid.FrameCount = 0), 'the window moved past them');
  Check(Offer(Tid, 99, 0) = MediatekReorderDropped, 'an old frame is dropped');
  Check((Offer(Tid, 106, 0) = MediatekReorderHeld) and (Offer(Tid, 106, 0) = MediatekReorderDropped),
    'a second frame for a held slot is dropped');
  { Beyond the window: the head moves to 115 - 8 + 1 = 108. }
  Delivered := '';
  Check(Offer(Tid, 115, 0) = MediatekReorderHeld, 'a frame beyond the window is held');
  Check((Delivered = '106 ') and (Tid.Head = 108), 'what is before the new window is handed on (' + Delivered + ')');
  { A block-ack request to 116. }
  Delivered := '';
  ReleaseMediatekReorderTo(Tid, Pool, 116, @Record_, nil);
  Check((Delivered = '115 ') and (Tid.Head = 116) and (Tid.FrameCount = 0), 'a block-ack request moves the window');
  { Timeouts: TID 0 waits 100 ms. }
  Delivered := '';
  Offer(Tid, 118, 1000);
  CheckMediatekReorderTimeouts(Tid, Pool, 1050, @Record_, nil);
  Check(Delivered = '', 'a held frame waits for its timeout');
  CheckMediatekReorderTimeouts(Tid, Pool, 1100, @Record_, nil);
  Check(Delivered = '', 'at 100 ms it still waits (time_after32)');
  CheckMediatekReorderTimeouts(Tid, Pool, 1101, @Record_, nil);
  Check((Delivered = '118 ') and (Tid.Head = 119), 'after 100 ms it is handed on and the window moves past it');
  Check(MediatekReorderTimeout(5) = 40, 'TIDs 4-7 wait 40 ms');
  { Sequence numbers wrap. }
  StartMediatekReorder(Tid, 1, 4094, 8);
  Delivered := '';
  Offer(Tid, 4094, 0);
  Offer(Tid, 0, 0);
  Offer(Tid, 4095, 0);
  Check(Delivered = '4094 4095 0 ', 'across the wrap (' + Delivered + ')');
  { A session not started: an older frame passes and starts nothing. }
  StartMediatekReorder(Tid, 2, 10, 8);
  Delivered := '';
  Check((Offer(Tid, 5, 0) = MediatekReorderPassed) and not Tid.Started, 'before the first frame old ones pass');
  StopMediatekReorder(Tid, Pool);
  Check(Offer(Tid, 3, 0) = MediatekReorderPassed, 'without a session frames pass');
end;

procedure TestBlockAckRequest;
const
  { A BAR from 02:11:22:33:44:55 to 02:AA:BB:CC:DD:EE: TID 0
    (control 0x0004: compressed bitmap), start 0x065 << 4. }
  Request: array[0..19] of Byte = ($84, $00, $00, $00, $02, $AA, $BB, $CC, $DD, $EE, $02, $11, $22, $33, $44, $55,
    $04, $00, $50, $06);
  Address: array[0..5] of Byte = (1, 2, 3, 4, 5, 6);
var
  Frame: array[0..19] of Byte;
  Tid: Byte;
  Start: Word;
  Unexpected: TUnexpectedBlockAck;
  Length: Integer;
  ReorderTid: TMediatekReorderTid;
begin
  Check(ParseBlockAckRequest(@Request[0], SizeOf(Request), Tid, Start) and (Tid = 0) and (Start = $65),
    'BAR: the TID and starting sequence number');
  Frame := Request;
  { TID 6 in the control's top four bits, a protocol version bit set
    (only the type and subtype count). }
  Frame[17] := $60;
  Frame[0] := $85;
  Check(ParseBlockAckRequest(@Frame[0], SizeOf(Frame), Tid, Start) and (Tid = 6), 'BAR: TID 6');
  Check(not ParseBlockAckRequest(@Request[0], 19, Tid, Start), 'BAR: a runt BAR (RX_DROP_U_RUNT_BAR)');
  Frame := Request;
  Frame[0] := $94;
  Check(not ParseBlockAckRequest(@Frame[0], SizeOf(Frame), Tid, Start), 'BAR: a block ack is no request');
  Frame[0] := $80;
  Check(not ParseBlockAckRequest(@Frame[0], SizeOf(Frame), Tid, Start), 'BAR: a beacon is no request');
  { unexpected_agg: one DELBA per TID until a session starts. }
  FillChar(Unexpected, SizeOf(Unexpected), 0);
  Check(NoteUnexpectedBlockAck(Unexpected, 5) and not NoteUnexpectedBlockAck(Unexpected, 5),
    'unexpected aggregation: test_and_set_bit, once per TID');
  Check(NoteUnexpectedBlockAck(Unexpected, 0) and not NoteUnexpectedBlockAck(Unexpected, 8),
    'unexpected aggregation: TIDs 0-7 only');
  Check((TakeUnexpectedBlockAcks(Unexpected) = $21) and (TakeUnexpectedBlockAcks(Unexpected) = 0) and
    not NoteUnexpectedBlockAck(Unexpected, 5), 'unexpected aggregation: the DELBAs taken once, the TIDs still marked');
  ClearUnexpectedBlockAck(Unexpected, 5);
  Check(NoteUnexpectedBlockAck(Unexpected, 5) and (TakeUnexpectedBlockAcks(Unexpected) = $20),
    'unexpected aggregation: a session start clears the TID');
  NoteUnexpectedBlockAck(Unexpected, 3);
  ClearUnexpectedBlockAck(Unexpected, 3);
  Check(TakeUnexpectedBlockAcks(Unexpected) = 0, 'unexpected aggregation: a session start drops a pending DELBA');
  { ieee80211_send_delba(WLAN_BACK_RECIPIENT, WLAN_REASON_QSTA_REQUIRE_SETUP). }
  FillChar(Buffer, SizeOf(Buffer), 0);
  Length := BuildDeleteBlockAck(@Buffer[0], Address, Address, Address, 5, False, ReasonRequireSetup);
  Check((Length = 30) and (Buffer[0] = $D0) and (Buffer[24] = 3) and (Buffer[25] = 2) and
    (GetWord(@Buffer[0], 26) = 5 shl 12) and (GetWord(@Buffer[0], 28) = 38),
    'unexpected aggregation: the DELBA as recipient, reason 38');
  { mt76_rx_aggr_check_ctl on TID 4 (40 ms): 0x64 lost, 0x65-0x67 and
    0x69 held; the request for 0x65 hands on 0x65-0x67 and keeps 0x69
    behind the new hole at 0x68. }
  FillChar(Pool, SizeOf(Pool), 0);
  StartMediatekReorder(ReorderTid, 4, $63, 64);
  Delivered := '';
  Offer(ReorderTid, $63, 0);
  Offer(ReorderTid, $65, 0);
  Offer(ReorderTid, $66, 0);
  Offer(ReorderTid, $67, 0);
  Offer(ReorderTid, $69, 0);
  Check((Delivered = '99 ') and (ReorderTid.FrameCount = 4), 'BAR: four frames held behind the hole');
  Delivered := '';
  ReleaseMediatekReorderTo(ReorderTid, Pool, $65, @Record_, nil);
  Check((Delivered = '101 102 103 ') and (ReorderTid.Head = $68) and (ReorderTid.FrameCount = 1),
    'BAR: released to the start, then the head (' + Delivered + ')');
  { A request behind the window changes nothing. }
  Delivered := '';
  ReleaseMediatekReorderTo(ReorderTid, Pool, $60, @Record_, nil);
  Check((Delivered = '') and (ReorderTid.Head = $68) and (ReorderTid.FrameCount = 1), 'BAR: an old request');
  { Beyond the held frame: it goes too. }
  ReleaseMediatekReorderTo(ReorderTid, Pool, $70, @Record_, nil);
  Check((Delivered = '105 ') and (ReorderTid.Head = $70) and (ReorderTid.FrameCount = 0),
    'BAR: a request past the held frames empties the buffer');
  { ieee80211_sn_less at half the sequence space: 2048 apart is not less
    either way, so such a request moves nothing; 2047 ahead it does. }
  Check(not SequenceNumberLess(0, 2048) and not SequenceNumberLess(2048, 0) and SequenceNumberLess(0, 2047) and
    SequenceNumberLess(4095, 0) and not SequenceNumberLess(0, 4095), 'ieee80211_sn_less at the edges');
  ReleaseMediatekReorderTo(ReorderTid, Pool, $70 + 2048, @Record_, nil);
  Check(ReorderTid.Head = $70, 'BAR: a request 2048 ahead moves nothing');
  ReleaseMediatekReorderTo(ReorderTid, Pool, $70 + 2047, @Record_, nil);
  Check(ReorderTid.Head = $70 + 2047, 'BAR: a request 2047 ahead moves the window');
  { A frame 2048 ahead of the head is beyond the window, not old. }
  StartMediatekReorder(ReorderTid, 0, 10, 8);
  Offer(ReorderTid, 10, 0);
  Delivered := '';
  Check((Offer(ReorderTid, 11 + 2048, 0) = MediatekReorderHeld) and (ReorderTid.Head = 11 + 2048 - 8 + 1),
    'a frame 2048 ahead moves the window');
  StopMediatekReorder(ReorderTid, Pool);
end;

{ mt7921's duplicate check: mac80211's ieee80211_rx_h_check_dup on the
  frames mt76 does not mark RX_FLAG_DUP_VALIDATED. }
procedure TestDuplicates;
var
  Last: array[0..16] of Word;
  Frame: array[0..31] of Byte;
  Index: Integer;
begin
  for Index := 0 to 16 do
    Last[Index] := $FFFF;
  { QoS data from the AP, TID 2, normal ack, sequence control 0x0450. }
  FillChar(Frame, SizeOf(Frame), 0);
  Frame[0] := $88;
  Frame[1] := $02;
  Frame[4] := $02;
  Frame[22] := $50;
  Frame[23] := $04;
  Frame[24] := 2;
  Check(not ReorderValidatesDuplicates(@Frame[0], 26, 0), 'dup: no session, mac80211 checks');
  Check(ReorderValidatesDuplicates(@Frame[0], 26, 1 shl 2), 'dup: a session on its TID, DUP_VALIDATED');
  Check(not ReorderValidatesDuplicates(@Frame[0], 26, 1 shl 3), 'dup: a session on another TID only');
  Frame[24] := 2 or $20;
  Check(not ReorderValidatesDuplicates(@Frame[0], 26, 1 shl 2), 'dup: the no-ack policy is outside the session');
  Frame[24] := 2 or $60;
  Check(ReorderValidatesDuplicates(@Frame[0], 26, 1 shl 2), 'dup: block-ack policy in the session');
  Frame[24] := $0A;
  Check(not ReorderValidatesDuplicates(@Frame[0], 26, $FF), 'dup: TID 10 has no session (mask 0x0f)');
  Frame[0] := $C8;
  Frame[24] := 2;
  Check(not ReorderValidatesDuplicates(@Frame[0], 26, $FF), 'dup: a QoS null is not status->aggr');
  Frame[0] := $88;
  Frame[4] := $01;
  Check(not ReorderValidatesDuplicates(@Frame[0], 26, $FF), 'dup: group-addressed is not status->aggr');
  Frame[4] := $02;
  Frame[0] := $08;
  Check(not ReorderValidatesDuplicates(@Frame[0], 24, $FF), 'dup: non-QoS data is not status->aggr');
  { The check itself (shared with rtw88). }
  Frame[0] := $88;
  Check(not IsDuplicateFrame(Last, @Frame[0], 26) and (Last[2] = $0450), 'dup: the first copy, remembered');
  Frame[1] := $0A;
  Check(IsDuplicateFrame(Last, @Frame[0], 26), 'dup: a retry of the last one is dropped');
  Frame[23] := $05;
  Check(not IsDuplicateFrame(Last, @Frame[0], 26) and (Last[2] = $0550), 'dup: a retry of a new number passes');
  Frame[0] := $08;
  Check(not IsDuplicateFrame(Last, @Frame[0], 24) and (Last[16] = $0550), 'dup: non-QoS frames in entry 16');
end;

procedure TestMediatekBlockAck;
begin
  TestCommands;
  TestActionFrames;
  TestReorder;
  TestBlockAckRequest;
  TestDuplicates;
end;

end.
