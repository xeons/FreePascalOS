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

  Translated in part from Linux's mt76 driver
  (drivers/net/wireless/mediatek/mt76), licensed BSD-3-Clause-Clear:

  The Clear BSD License

  Copyright (c) 2020-2025 MediaTek Inc.
  All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted (subject to the limitations in the
  disclaimer below) provided that the following conditions are met:

   * Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer.

   * Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in the
     documentation and/or other materials provided with the distribution.

   * Neither the name of MediaTek Inc. nor the names of its contributors
     may be used to endorse or promote products derived from this
     software without specific prior written permission.

  NO EXPRESS OR IMPLIED LICENSES TO ANY PARTY'S PATENT RIGHTS ARE GRANTED
  BY THIS LICENSE. THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND
  CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING,
  BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND
  FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE
  COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT,
  INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT
  NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF
  USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON
  ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF
  THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
}

{
  Block-ack sessions with the MT7921 family's firmware (mt7921/mcu.c
  mt7921_mcu_uni_rx_ba and _tx_ba over mt76_connac_mcu_sta_ba: first the
  WTBL's block-ack entry nested in STA_REC_WTBL, then STA_REC_BA, both
  as STA_REC_UPDATE), and the ADDBA/DELBA action frames the driver reads
  and answers itself (mac80211 does that exchange for mt76); the
  block-ack request's TID and starting sequence number
  (mt76_rx_aggr_check_ctl, ieee80211_rx_h_ctrl) and the one DELBA
  mac80211 sends for a TID that has no session (unexpected_agg). Shared
  with rtw88 (RealtekWirelessAc.Aggregation).

  Pure: the host test checks the commands against mt76's layouts.
}
unit MediatekWireless.BlockAckCommands;

{$mode objfpc}
{$pointermath on}

interface

const
  ActionCategoryBlockAck = 3;
  ActionAddBlockAckRequest = 0;
  ActionAddBlockAckResponse = 1;
  ActionDeleteBlockAck = 2;
  { Status codes of the ADDBA response. }
  StatusSuccess = 0;
  StatusRequestDeclined = 37;
  StatusInvalidQosParameters = 38;
  { MT_BA_TYPE_*. }
  BlockAckOriginator = 1;
  BlockAckRecipient = 2;
  { The sizes (checked against mt76 by the host test). }
  WtblBlockAckBytes = 28;
  StationBlockAckBytes = 12;
  WtblBlockAckCommandBytes = 8 + 4 + 8 + WtblBlockAckBytes;
  StationBlockAckCommandBytes = 8 + StationBlockAckBytes;
  AddBlockAckResponseBytes = 24 + 9;
  { WLAN_REASON_QSTA_REQUIRE_SETUP: the DELBA for a TID without a
    session. }
  ReasonRequireSetup = 38;
  { struct ieee80211_bar without its FCS: frame control, duration, RA,
    TA, BAR control, starting sequence number. }
  BlockAckRequestBytes = 20;
  { The TIDs a session can have (0-7). }
  BlockAckTids = 8;

type
  TAddBlockAckRequest = record
    Token: Byte;
    Tid: Byte;
    Amsdu: Boolean;
    { 1: immediate block ack. }
    Policy: Byte;
    BufferSize: Word;
    Timeout: Word;
    Ssn: Word;
  end;

  { sta->ampdu_mlme.unexpected_agg for TIDs 0-7: the TIDs a DELBA was
    asked for (until a session starts), and those whose DELBA has yet
    to go out. }
  TUnexpectedBlockAck = record
    Sent: Byte;
    Pending: Byte;
  end;

{ mt76_connac_mcu_wtbl_ba_tlv in its STA_REC_WTBL (WTBL_SET). }
function BuildWtblBlockAck(Buffer: PByte; BssIndex, OwnMacIndex: Byte; WlanIndex: Word; Tid: Byte;
  Transmit, Enable: Boolean; Ssn, WindowSize: Word; const Peer: array of Byte): Integer;
{ mt76_connac_mcu_sta_ba_tlv. }
function BuildStationBlockAck(Buffer: PByte; BssIndex, OwnMacIndex: Byte; WlanIndex: Word; Tid: Byte;
  Transmit, Enable, Amsdu: Boolean; Ssn, WindowSize: Word): Integer;

{ An ADDBA request's body (from the category byte). }
function ParseAddBlockAckRequest(Body: PByte; Length: Integer; out Request: TAddBlockAckRequest): Boolean;
{ A DELBA's body: its TID and whether its sender started the session. }
function ParseDeleteBlockAck(Body: PByte; Length: Integer; out Tid: Byte; out Initiator: Boolean): Boolean;
{ The ADDBA response (a management frame of 33 bytes). }
function BuildAddBlockAckResponse(Frame: PByte; const Destination, Source, Bssid: array of Byte;
  const Request: TAddBlockAckRequest; Status: Word; BufferSize: Word; Amsdu: Boolean): Integer;
{ A DELBA (we as recipient end the session): 24 + 6 bytes. }
function BuildDeleteBlockAck(Frame: PByte; const Destination, Source, Bssid: array of Byte; Tid: Byte;
  Initiator: Boolean; Reason: Word): Integer;
{ The reading of a block-ack request (Frame without its FCS) that
  mt76_rx_aggr_check_ctl and ieee80211_rx_h_ctrl make: the TID (the BAR
  control's top four bits) and the starting sequence number. False for
  any other frame (ieee80211_is_back_req) or one too short for its
  fields (RX_DROP_U_RUNT_BAR). }
function ParseBlockAckRequest(Frame: PByte; Length: Integer; out Tid: Byte; out StartSequence: Word): Boolean;
{ A block-ack request, or QoS data under the block-ack policy, for a TID
  with no session (ieee80211_rx_h_ctrl, ieee80211_rx_reorder_ampdu):
  True the first time (test_and_set_bit of unexpected_agg), the TID's
  DELBA then pending. TIDs from 8 are ignored. }
function NoteUnexpectedBlockAck(var State: TUnexpectedBlockAck; Tid: Byte): Boolean;
{ ___ieee80211_start_rx_ba_session: the TID's bit cleared. }
procedure ClearUnexpectedBlockAck(var State: TUnexpectedBlockAck; Tid: Byte);
{ The TIDs whose DELBA is to go out now (the pending bits taken). }
function TakeUnexpectedBlockAcks(var State: TUnexpectedBlockAck): Byte;
{ ieee80211_rx_h_check_dup (IEEE 802.11-2012 9.3.2.10) for a frame
  (its 802.11 header first) from the station whose sta->last_seq_ctrl
  is Last (IEEE80211_NUM_TIDS + 1 entries, from USHRT_MAX): True for a
  retransmission (the retry bit) whose sequence control equals the last
  one of its TID (QoS data) or of the non-QoS frames; otherwise the
  sequence control is remembered. Control and extension frames, (QoS)
  null functions and group-addressed frames are not checked (False).
  Shared by rtw88 and mt7921, which both leave it to mac80211; whole
  frames only (no RX_FLAG_AMSDU_MORE subframes). }
function IsDuplicateFrame(var Last: array of Word; Frame: PByte; Length: Integer): Boolean;
{ mt76_rx_aggr_reorder's RX_FLAG_DUP_VALIDATED, which makes mac80211
  skip that check: unicast QoS data that is not a QoS null
  (status->aggr), not under the no-ack policy, of a TID with a session
  (wcid->aggr[tid]; ActiveTids has bit n for TID n). }
function ReorderValidatesDuplicates(Frame: PByte; Length: Integer; ActiveTids: Byte): Boolean;

implementation

uses
  IntelWireless.Bytes,
  MediatekWireless.Messages;

const
  StationRecordBlockAck = $06;
  StationRecordWtbl = $0D;
  WtblBlockAck = 8;
  WtblSet = 2;

procedure WriteStationHeader(Buffer: PByte; BssIndex, OwnMacIndex: Byte; WlanIndex: Word);
begin
  Buffer[0] := BssIndex;
  Buffer[1] := WlanIndex and $FF;
  PutWord(Buffer, 2, 1);
  Buffer[4] := 1;
  Buffer[5] := OwnMacIndex;
  Buffer[6] := (WlanIndex shr 8) and $07;
end;

function BuildWtblBlockAck(Buffer: PByte; BssIndex, OwnMacIndex: Byte; WlanIndex: Word; Tid: Byte;
  Transmit, Enable: Boolean; Ssn, WindowSize: Word; const Peer: array of Byte): Integer;
var
  Wtbl, Ba: PByte;
  Index: Integer;
begin
  FillChar(Buffer^, WtblBlockAckCommandBytes, 0);
  WriteStationHeader(Buffer, BssIndex, OwnMacIndex, WlanIndex);
  Wtbl := Buffer + 8;
  PutWord(Wtbl, 0, StationRecordWtbl);
  PutWord(Wtbl, 2, 4 + 8 + WtblBlockAckBytes);
  { wtbl_req_hdr: wlan_idx_lo, operation, tlv_num, wlan_idx_hi. }
  Wtbl[4] := WlanIndex and $FF;
  Wtbl[5] := WtblSet;
  PutWord(Wtbl, 6, 1);
  Wtbl[8] := (WlanIndex shr 8) and $07;
  Ba := Wtbl + 12;
  PutWord(Ba, 0, WtblBlockAck);
  PutWord(Ba, 2, WtblBlockAckBytes);
  Ba[4] := Tid;
  if Transmit then
  begin
    Ba[5] := BlockAckOriginator;
    if Enable then
    begin
      PutWord(Ba, 8, Ssn);
      Ba[10] := 1;
    end;
  end
  else
  begin
    Ba[5] := BlockAckRecipient;
    for Index := 0 to 5 do
      Ba[14 + Index] := Peer[Index];
    { rst_ba_tid, rst_ba_sel RST_BA_MAC_TID_MATCH, rst_ba_sb. }
    Ba[20] := Tid;
    Ba[21] := 0;
    Ba[22] := 1;
  end;
  { connac2: the window for both sides. }
  if Enable then
    PutWord(Ba, 12, WindowSize);
  Result := WtblBlockAckCommandBytes;
end;

function BuildStationBlockAck(Buffer: PByte; BssIndex, OwnMacIndex: Byte; WlanIndex: Word; Tid: Byte;
  Transmit, Enable, Amsdu: Boolean; Ssn, WindowSize: Word): Integer;
var
  Ba: PByte;
begin
  FillChar(Buffer^, StationBlockAckCommandBytes, 0);
  WriteStationHeader(Buffer, BssIndex, OwnMacIndex, WlanIndex);
  Ba := Buffer + 8;
  PutWord(Ba, 0, StationRecordBlockAck);
  PutWord(Ba, 2, StationBlockAckBytes);
  Ba[4] := Tid;
  if Transmit then
    Ba[5] := BlockAckOriginator
  else
    Ba[5] := BlockAckRecipient;
  Ba[6] := Ord(Amsdu);
  if Enable then
    Ba[7] := Byte(1 shl (Tid and 7));
  PutWord(Ba, 8, Ssn);
  PutWord(Ba, 10, WindowSize);
  Result := StationBlockAckCommandBytes;
end;

function ParseAddBlockAckRequest(Body: PByte; Length: Integer; out Request: TAddBlockAckRequest): Boolean;
var
  Parameters: Word;
begin
  FillChar(Request, SizeOf(Request), 0);
  Result := (Length >= 9) and (Body[0] = ActionCategoryBlockAck) and (Body[1] = ActionAddBlockAckRequest);
  if not Result then
    Exit;
  Request.Token := Body[2];
  Parameters := GetWord(Body, 3);
  Request.Amsdu := (Parameters and 1) <> 0;
  Request.Policy := (Parameters shr 1) and 1;
  Request.Tid := (Parameters shr 2) and $0F;
  Request.BufferSize := Parameters shr 6;
  Request.Timeout := GetWord(Body, 5);
  Request.Ssn := GetWord(Body, 7) shr 4;
end;

function ParseDeleteBlockAck(Body: PByte; Length: Integer; out Tid: Byte; out Initiator: Boolean): Boolean;
var
  Parameters: Word;
begin
  Tid := 0;
  Initiator := False;
  Result := (Length >= 6) and (Body[0] = ActionCategoryBlockAck) and (Body[1] = ActionDeleteBlockAck);
  if not Result then
    Exit;
  Parameters := GetWord(Body, 2);
  Initiator := (Parameters and $0800) <> 0;
  Tid := Parameters shr 12;
end;

procedure WriteActionHeader(Frame: PByte; const Destination, Source, Bssid: array of Byte);
var
  Index: Integer;
begin
  FillChar(Frame^, 24, 0);
  Frame[0] := $D0;
  for Index := 0 to 5 do
  begin
    Frame[4 + Index] := Destination[Index];
    Frame[10 + Index] := Source[Index];
    Frame[16 + Index] := Bssid[Index];
  end;
end;

function BuildAddBlockAckResponse(Frame: PByte; const Destination, Source, Bssid: array of Byte;
  const Request: TAddBlockAckRequest; Status: Word; BufferSize: Word; Amsdu: Boolean): Integer;
var
  Parameters: Word;
begin
  WriteActionHeader(Frame, Destination, Source, Bssid);
  Frame[24] := ActionCategoryBlockAck;
  Frame[25] := ActionAddBlockAckResponse;
  Frame[26] := Request.Token;
  PutWord(Frame, 27, Status);
  Parameters := Ord(Amsdu) or (Request.Policy shl 1) or (Word(Request.Tid and $0F) shl 2) or
    Word((BufferSize and $3FF) shl 6);
  PutWord(Frame, 29, Parameters);
  PutWord(Frame, 31, Request.Timeout);
  Result := AddBlockAckResponseBytes;
end;

function BuildDeleteBlockAck(Frame: PByte; const Destination, Source, Bssid: array of Byte; Tid: Byte;
  Initiator: Boolean; Reason: Word): Integer;
begin
  WriteActionHeader(Frame, Destination, Source, Bssid);
  Frame[24] := ActionCategoryBlockAck;
  Frame[25] := ActionDeleteBlockAck;
  PutWord(Frame, 26, (Word(Ord(Initiator)) shl 11) or (Word(Tid and $0F) shl 12));
  PutWord(Frame, 28, Reason);
  Result := 24 + 6;
end;

function ParseBlockAckRequest(Frame: PByte; Length: Integer; out Tid: Byte; out StartSequence: Word): Boolean;
begin
  Tid := 0;
  StartSequence := 0;
  { IEEE80211_FCTL_FTYPE | IEEE80211_FCTL_STYPE: IEEE80211_FTYPE_CTL
    (0x0004) | IEEE80211_STYPE_BACK_REQ (0x0080). }
  Result := (Length >= BlockAckRequestBytes) and ((Frame[0] and $FC) = $84);
  if not Result then
    Exit;
  { le16_to_cpu(bar->control) >> 12, IEEE80211_SEQ_TO_SN(start_seq_num). }
  Tid := (Frame[16] or (Word(Frame[17]) shl 8)) shr 12;
  StartSequence := (Frame[18] or (Word(Frame[19]) shl 8)) shr 4;
end;

function NoteUnexpectedBlockAck(var State: TUnexpectedBlockAck; Tid: Byte): Boolean;
begin
  Result := False;
  if (Tid >= BlockAckTids) or ((State.Sent and (1 shl Tid)) <> 0) then
    Exit;
  State.Sent := State.Sent or (1 shl Tid);
  State.Pending := State.Pending or (1 shl Tid);
  Result := True;
end;

procedure ClearUnexpectedBlockAck(var State: TUnexpectedBlockAck; Tid: Byte);
begin
  if Tid >= BlockAckTids then
    Exit;
  State.Sent := State.Sent and not Byte(1 shl Tid);
  State.Pending := State.Pending and not Byte(1 shl Tid);
end;

function TakeUnexpectedBlockAcks(var State: TUnexpectedBlockAck): Byte;
begin
  Result := State.Pending;
  State.Pending := 0;
end;

function IsDuplicateFrame(var Last: array of Word; Frame: PByte; Length: Integer): Boolean;
var
  Index, QosOffset: Integer;
  SequenceControl: Word;
begin
  Result := False;
  if (Length < 24) or (High(Last) < 16) then
    Exit;
  { IEEE80211_FTYPE_CTL and IEEE80211_FTYPE_EXT. }
  if (Frame[0] and $04) <> 0 then
    Exit;
  { ieee80211_is_any_nullfunc: IEEE80211_STYPE_NULLFUNC and
    IEEE80211_STYPE_QOS_NULLFUNC data frames. }
  if ((Frame[0] and $FC) = $48) or ((Frame[0] and $FC) = $C8) then
    Exit;
  { is_multicast_ether_addr(hdr->addr1): only an MLD keeps those. }
  if (Frame[4] and 1) <> 0 then
    Exit;
  { ieee80211_parse_qos: seqno_idx is the TID for QoS data
    (IEEE80211_QOS_CTL_TID_MASK), IEEE80211_NUM_TIDS otherwise. }
  Index := 16;
  if (Frame[0] and $8C) = $88 then
  begin
    { ieee80211_get_qos_ctl: after the fourth address when there is one. }
    if (Frame[1] and 3) = 3 then
      QosOffset := 30
    else
      QosOffset := 24;
    if Length < QosOffset + 2 then
      Exit;
    Index := Frame[QosOffset] and $0F;
  end;
  SequenceControl := Frame[22] or (Word(Frame[23]) shl 8);
  if ((Frame[1] and $08) <> 0) and (Last[Index] = SequenceControl) then
    Exit(True);
  Last[Index] := SequenceControl;
end;

function ReorderValidatesDuplicates(Frame: PByte; Length: Integer; ActiveTids: Byte): Boolean;
var
  QosOffset: Integer;
  Tid: Byte;
begin
  Result := False;
  { ieee80211_is_data_qos, not ieee80211_is_qos_nullfunc, unicast. }
  if (Length < 24) or ((Frame[0] and $8C) <> $88) or ((Frame[0] and $FC) = $C8) or ((Frame[4] and 1) <> 0) then
    Exit;
  if (Frame[1] and 3) = 3 then
    QosOffset := 30
  else
    QosOffset := 24;
  if Length < QosOffset + 2 then
    Exit;
  { IEEE80211_QOS_CTL_ACK_POLICY_NOACK (1 in bits 5-6). }
  if ((Frame[QosOffset] shr 5) and 3) = 1 then
    Exit;
  Tid := Frame[QosOffset] and $0F;
  Result := (Tid < BlockAckTids) and ((ActiveTids and (1 shl Tid)) <> 0);
end;

end.
