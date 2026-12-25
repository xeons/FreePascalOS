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

  Translated in part from Linux's rtw88 driver
  (drivers/net/wireless/realtek/rtw88), dual licensed GPL-2.0 OR
  BSD-3-Clause, used here under its BSD licence:

  Copyright (c) 2018-2019 Realtek Corporation
  All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted provided that the following conditions
  are met:

  1. Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer.
  2. Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in the
     documentation and/or other materials provided with the distribution.
  3. Neither the name of the copyright holder nor the names of its
     contributors may be used to endorse or promote products derived
     from this software without specific prior written permission.

  THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
  "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
  LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
  A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
  HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
  SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
  LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
  DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
  THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
  OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
}

{
  What mac80211 does for rtw88's transmit block-ack sessions (agg-tx.c),
  without the hardware: the ADDBA request (ieee80211_send_addba_request
  with the size ieee80211_send_addba_with_timeout picks), the ADDBA
  response's fields (ieee80211_process_addba_resp), the checks
  ieee80211_start_tx_ba_session makes before a request goes out, and
  rtw_txq_check_agg's choice of the frames that ask for a session; for
  the receive side, the block-ack request's TID and starting sequence
  number (ieee80211_rx_h_ctrl). Pure, for the host test; the receive
  side's action frames are MediatekWireless.BlockAckCommands'.
}
unit RealtekWirelessAc.BlockAckFrames;

{$mode objfpc}
{$pointermath on}

interface

const
  AggregationIdle = 0;
  { The ADDBA request is out, its response timer running. }
  AggregationRequested = 1;
  AggregationOperational = 2;
  { RTW_TXQ_BLOCK_BA: ieee80211_start_tx_ba_session said -EINVAL. }
  AggregationBlocked = 3;

  { IEEE80211_MAX_AMPDU_BUF_HT. }
  MaximumAggregationBuffer = 64;
  { HT_AGG_MAX_RETRIES, HT_AGG_BURST_RETRIES, HT_AGG_RETRIES_PERIOD and
    ADDBA_RESP_INTERVAL (in milliseconds). }
  AggregationMaximumRetries = 15;
  AggregationBurstRetries = 3;
  AggregationRetriesPeriodMilliseconds = 15000;
  AddBlockAckResponseMilliseconds = 1000;
  AddBlockAckRequestBytes = 24 + 9;
  { WLAN_REASON_QSTA_NOT_USE and WLAN_REASON_QSTA_REQUIRE_SETUP. }
  ReasonStationNotUsing = 37;
  ReasonRequireSetup = 38;
  { struct ieee80211_bar without its FCS: frame control, duration, RA,
    TA, BAR control, starting sequence number. }
  BlockAckRequestBytes = 20;

  { ieee80211_start_tx_ba_session's answers. }
  StartAggregation = 0;
  StartInvalid = 1;
  StartBusy = 2;
  StartAlready = 3;

type
  TAcAggregationTid = record
    State: Byte;
    DialogToken: Byte;
    { rtw_txq_check_agg set the TID's si->tid_ba bit. }
    Wanted: Boolean;
    { When the request went out (ms), for the response timer. }
    RequestedAt: QWord;
    { sta->ampdu_mlme.addba_req_num and last_addba_req_time. }
    Attempts: LongWord;
    LastAttempt: QWord;
    BufferSize: Word;
    { sta->tid_seq[tid] >> 4: the next sequence number of the TID. }
    NextSequence: Word;
  end;

  TAddBlockAckResponse = record
    Token: Byte;
    Status: Word;
    Tid: Byte;
    Amsdu: Boolean;
    BufferSize: Word;
    Timeout: Word;
  end;

{ The ADDBA request (an action frame, 33 bytes) for Tid from Source to
  Destination (also the BSSID). }
function BuildAddBlockAckRequest(Frame: PByte; const Destination, Source: array of Byte; Token, Tid: Byte;
  BufferSize, Timeout, Ssn: Word): Integer;
{ An ADDBA response's body (from the category byte). }
function ParseAddBlockAckResponse(Body: PByte; Length: Integer; out Response: TAddBlockAckResponse): Boolean;
{ ieee80211_start_tx_ba_session's checks for a TID (times in ms). }
function CheckAggregationStart(constref Tid: TAcAggregationTid; Now: QWord; PeerHt, ManagementProtection,
  Authorized: Boolean): Integer;
{ rtw_txq_check_agg: may this frame ask for a session on its TID? Frame
  is a QoS data frame of HeaderBytes (its LLC after the header). }
function FrameWantsAggregation(Frame: PByte; Length, HeaderBytes: Integer; VoiceQueue: Boolean): Boolean;
{ ieee80211_rx_h_ctrl's reading of a block-ack request (Frame without
  its FCS): the TID (IEEE80211_BAR_CTRL_TID_INFO_MASK) and the starting
  sequence number. False for any other frame (ieee80211_is_back_req) or
  one too short for its fields (RX_DROP_U_RUNT_BAR). }
function ParseBlockAckRequest(Frame: PByte; Length: Integer; out Tid: Byte; out StartSequence: Word): Boolean;

implementation

procedure PutWord(Frame: PByte; Offset: Integer; Value: Word);
begin
  Frame[Offset] := Value and $FF;
  Frame[Offset + 1] := Value shr 8;
end;

function GetWord(Frame: PByte; Offset: Integer): Word;
begin
  Result := Frame[Offset] or (Word(Frame[Offset + 1]) shl 8);
end;

function BuildAddBlockAckRequest(Frame: PByte; const Destination, Source: array of Byte; Token, Tid: Byte;
  BufferSize, Timeout, Ssn: Word): Integer;
var
  Index: Integer;
  Capability: Word;
begin
  for Index := 0 to AddBlockAckRequestBytes - 1 do
    Frame[Index] := 0;
  { ieee80211_mgmt_ba: an action frame to the access point. }
  Frame[0] := $D0;
  for Index := 0 to 5 do
  begin
    Frame[4 + Index] := Destination[Index];
    Frame[10 + Index] := Source[Index];
    Frame[16 + Index] := Destination[Index];
  end;
  { WLAN_CATEGORY_BACK, WLAN_ACTION_ADDBA_REQ. }
  Frame[24] := 3;
  Frame[25] := 0;
  Frame[26] := Token;
  { IEEE80211_ADDBA_PARAM_AMSDU_MASK | POLICY_MASK | TID | BUF_SIZE. }
  Capability := $0001 or $0002 or ((Word(Tid) and $F) shl 2) or ((BufferSize and $3FF) shl 6);
  PutWord(Frame, 27, Capability);
  PutWord(Frame, 29, Timeout);
  PutWord(Frame, 31, (Ssn and $FFF) shl 4);
  Result := AddBlockAckRequestBytes;
end;

function ParseAddBlockAckResponse(Body: PByte; Length: Integer; out Response: TAddBlockAckResponse): Boolean;
var
  Capability: Word;
begin
  Response.Token := 0;
  Response.Status := 0;
  Response.Tid := 0;
  Response.Amsdu := False;
  Response.BufferSize := 0;
  Response.Timeout := 0;
  Result := (Length >= 9) and (Body[0] = 3) and (Body[1] = 1);
  if not Result then
    Exit;
  Response.Token := Body[2];
  Response.Status := GetWord(Body, 3);
  Capability := GetWord(Body, 5);
  Response.Amsdu := (Capability and $0001) <> 0;
  Response.Tid := (Capability shr 2) and $F;
  Response.BufferSize := (Capability shr 6) and $3FF;
  { min(buf_size, max_tx_aggregation_subframes). }
  if Response.BufferSize > MaximumAggregationBuffer then
    Response.BufferSize := MaximumAggregationBuffer;
  Response.Timeout := GetWord(Body, 7);
end;

function CheckAggregationStart(constref Tid: TAcAggregationTid; Now: QWord; PeerHt, ManagementProtection,
  Authorized: Boolean): Integer;
begin
  if not PeerHt then
    Exit(StartInvalid);
  if ManagementProtection and not Authorized then
    Exit(StartInvalid);
  if Tid.Attempts > AggregationMaximumRetries then
    Exit(StartBusy);
  if (Tid.Attempts > AggregationBurstRetries) and (Now < Tid.LastAttempt + AggregationRetriesPeriodMilliseconds) then
    Exit(StartBusy);
  if Tid.State <> AggregationIdle then
    Exit(StartAlready);
  Result := StartAggregation;
end;

function FrameWantsAggregation(Frame: PByte; Length, HeaderBytes: Integer; VoiceQueue: Boolean): Boolean;
begin
  Result := False;
  if VoiceQueue then
    Exit;
  { skb->protocol ETH_P_PAE: the LLC/SNAP header's EtherType 0x888E. }
  if (Length >= HeaderBytes + 8) and (Frame[HeaderBytes + 6] = $88) and (Frame[HeaderBytes + 7] = $8E) then
    Exit;
  Result := True;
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
  Tid := GetWord(Frame, 16) shr 12;
  StartSequence := GetWord(Frame, 18) shr 4;
end;

end.
