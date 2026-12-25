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
  Block-ack sessions with the access point, as rtw88 leaves them to
  mac80211:
    - transmit (rtw_txq_check_agg, rtw_tx_ba_work, rtw_ops_ampdu_action
      and mac80211's agg-tx.c): a QoS data frame of a TID with no
      session (not voice, not EAPOL) asks for one; the worker sends the
      ADDBA request (window 64, A-MSDU allowed, immediate block ack, the
      TID's next sequence number) with its 1 s response timer and the
      retry limits; an accepted response makes the TID operational and
      its frames go out with AMPDU_EN and the station's factor and
      density in the TX descriptor; a refusal ends the attempt, no
      response sends a DELBA; a request that cannot be made blocks the
      TID (RTW_TXQ_BLOCK_BA);
    - receive (agg-rx.c, as SUPPORTS_AMSDU_IN_AMPDU without a reorder
      buffer in the hardware): the access point's ADDBA requests are
      answered (window at most 64, A-MSDU in A-MPDU allowed), its QoS
      data of a session's TID goes through the reorder buffer of
      MediatekWireless.Reorder, a DELBA ends the session, a block-ack
      request (ieee80211_rx_h_ctrl) releases the held frames up to its
      starting sequence number at once instead of leaving them to the
      timeout; a block-ack request, or QoS data under the block-ack
      policy, for a TID with no session has the worker send one DELBA
      (WLAN_REASON_QSTA_REQUIRE_SETUP) until a session starts.
  Block-ack action frames from the access point are taken out of the
  receive path (the receive deferred call) and handled by the worker.
}
unit RealtekWirelessAc.Aggregation;

{$mode objfpc}
{$pointermath on}

interface

uses
  Wireless.Adapters,
  RealtekWirelessAc.Device,
  RealtekWirelessAc.Descriptors;

{ At the registration; False without memory. }
function SetupAggregation(Device: PAcDevice): Boolean;
{ The receive deferred call: True when Frame (a management frame from
  the access point) was a block-ack action frame and is taken. }
function InterceptBlockAckAction(Device: PAcDevice; Frame: PByte; Length: Integer; Decrypted: Boolean): Boolean;
{ The receive deferred call: True when Frame (FCS stripped) was a
  block-ack request, which is taken. }
function InterceptBlockAckRequest(Device: PAcDevice; Frame: PByte; Length: Integer): Boolean;
{ The receive deferred call: True when the reorder buffer took Frame. }
function ReorderReceived(Device: PAcDevice; Frame: PByte; Length: Integer; const Info: TWirelessReceiveInfo): Boolean;
{ The transmit path for a unicast QoS data frame of Tid to the access
  point: the descriptor's A-MPDU fields, or the session asked for. True
  when the worker has to start one. }
function NoteAggregation(Device: PAcDevice; Tid: Byte; Frame: PByte; Length, HeaderBytes: Integer;
  VoiceQueue: Boolean; var Info: TTransmitInfo): Boolean;
{ The worker (wireless lock held): the queued action frames, sessions to
  start, the response timers and the reorder timeouts. }
procedure RunAggregationWork(Device: PAcDevice);
{ Leaving, the station removed (rtw_txq_cleanup, the sessions torn
  down). }
procedure EndAggregationSessions(Device: PAcDevice);

implementation

uses
  IntelWireless.Bytes,
  Memory.KernelHeap,
  Kernel.PriorityLevel,
  Kernel.SpinLock,
  Kernel.Clock,
  Debug.Output,
  Wireless.Definitions,
  Wireless.Devices,
  MediatekWireless.BlockAckCommands,
  MediatekWireless.Reorder,
  RealtekWirelessAc.Registers,
  RealtekWirelessAc.DeviceState,
  RealtekWirelessAc.BlockAckFrames,
  RealtekWirelessAc.Link,
  RealtekWirelessAc.Transmit;

const
  ActionQueueEntries = 8;
  ActionFrameBytes = 64;
  CcmpHeaderBytes = 8;
  CcmpMicBytes = 8;

type
  TAcActionFrame = record
    Length: Integer;
    Bytes: array[0..ActionFrameBytes - 1] of Byte;
  end;

  PAcReceiveAggregation = ^TAcReceiveAggregation;
  TAcReceiveAggregation = record
    Lock: TSpinLock;
    Tids: array[0..AggregationTids - 1] of TMediatekReorderTid;
    { sta->ampdu_mlme.tid_rx_token and the session's timeout. }
    Tokens: array[0..AggregationTids - 1] of Byte;
    Timeouts: array[0..AggregationTids - 1] of Word;
    Actions: array[0..ActionQueueEntries - 1] of TAcActionFrame;
    ActionCount: Integer;
    { sta->ampdu_mlme.unexpected_agg: the TIDs a DELBA went out for
      (until a session starts), and those the worker has yet to send. }
    Unexpected: array[0..AggregationTids - 1] of Boolean;
    DeletePending: Byte;
    Frame: array[0..ActionFrameBytes - 1] of Byte;
    Pool: TMediatekReorderPool;
  end;

function ReceiveState(Device: PAcDevice): PAcReceiveAggregation; inline;
begin
  Result := PAcReceiveAggregation(Device^.Aggregation.Receive);
end;

function SetupAggregation(Device: PAcDevice): Boolean;
var
  State: PAcReceiveAggregation;
begin
  State := AllocateZeroedKernelMemory(SizeOf(TAcReceiveAggregation));
  Result := State <> nil;
  if not Result then
    Exit;
  InitializeSpinLock(State^.Lock);
  Device^.Aggregation.Receive := State;
end;

function SameAddress(First, Second: PByte): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to 5 do
    if First[Index] <> Second[Index] then
      Exit(False);
  Result := True;
end;

function InterceptBlockAckAction(Device: PAcDevice; Frame: PByte; Length: Integer; Decrypted: Boolean): Boolean;
var
  State: PAcReceiveAggregation;
  Previous: TPriorityLevel;
  Body, BodyLength, Index: Integer;
  Protected: Boolean;
begin
  Result := False;
  State := ReceiveState(Device);
  if (State = nil) or (Length < 26) or (Frame[0] <> $D0) then
    Exit;
  Protected := (Frame[1] and $40) <> 0;
  Body := 24;
  BodyLength := Length - 24;
  if Protected then
  begin
    { The hardware's CCMP: the header and MIC are still there. }
    if not Decrypted or (Length < 24 + CcmpHeaderBytes + CcmpMicBytes + 2) then
      Exit;
    Body := 24 + CcmpHeaderBytes;
    BodyLength := Length - Body - CcmpMicBytes;
  end;
  if Frame[Body] <> ActionCategoryBlockAck then
    Exit;
  Result := True;
  if not Device^.Associated or not SameAddress(Frame + 10, @Device^.Bssid[0]) then
    Exit;
  { ieee80211_drop_unencrypted_mgmt: a robust action frame needs the
    protection once it is in force. }
  if Device^.Aggregation.ManagementProtection and not Protected then
    Exit;
  if BodyLength > ActionFrameBytes then
    BodyLength := ActionFrameBytes;
  Previous := AcquireSpinLock(State^.Lock);
  if State^.ActionCount < ActionQueueEntries then
  begin
    State^.Actions[State^.ActionCount].Length := BodyLength;
    for Index := 0 to BodyLength - 1 do
      State^.Actions[State^.ActionCount].Bytes[Index] := Frame[Body + Index];
    Inc(State^.ActionCount);
  end;
  ReleaseSpinLock(State^.Lock, Previous);
  QueueWork(CurrentLink, WorkBlockAck);
end;

{ Context: nil, or a LongWord that counts the frames handed on. }
procedure DeliverToLayer(Context: Pointer; Frame: PByte; Length: Integer; const Info: TWirelessReceiveInfo);
begin
  if Context <> nil then
    Inc(PLongWord(Context)^);
  if (CurrentLink <> nil) and (CurrentLink^.Wireless <> nil) then
    WirelessFrameReceived(CurrentLink^.Wireless, Frame, Length, Info);
end;

{ The sequence numbers the head moved over that no frame was handed on
  for: the frames given up on. }
function Holes(Before, After: Word; Delivered: LongWord): LongWord;
var
  Moved: LongWord;
begin
  Moved := (After - Before) and $0FFF;
  if Moved > Delivered then
    Result := Moved - Delivered
  else
    Result := 0;
end;

{ ieee80211_send_delba as recipient for a TID with no session: once,
  from the worker. State^.Lock held. True when the worker has to run. }
function NoteUnexpectedAggregation(State: PAcReceiveAggregation; Tid: Byte): Boolean;
begin
  Result := False;
  if (Tid >= AggregationTids) or State^.Tids[Tid].Active or State^.Unexpected[Tid] then
    Exit;
  State^.Unexpected[Tid] := True;
  State^.DeletePending := State^.DeletePending or (1 shl Tid);
  Result := True;
end;

function InterceptBlockAckRequest(Device: PAcDevice; Frame: PByte; Length: Integer): Boolean;
var
  State: PAcReceiveAggregation;
  Previous: TPriorityLevel;
  Tid: Byte;
  StartSequence, Before: Word;
  Delivered: LongWord;
  Wake: Boolean;
begin
  Result := False;
  State := ReceiveState(Device);
  if (State = nil) or not ParseBlockAckRequest(Frame, Length, Tid, StartSequence) then
    Exit;
  { Taken whatever happens: mac80211 queues it or drops it. }
  Result := True;
  { rx->sta: the access point's, to us. }
  if not Device^.StationAdded or not SameAddress(Frame + 10, @Device^.Bssid[0]) or
    not SameAddress(Frame + 4, @Device^.Address[0]) or (Tid >= AggregationTids) then
    Exit;
  Wake := False;
  Previous := AcquireSpinLock(State^.Lock);
  if State^.Tids[Tid].Active then
  begin
    { ieee80211_release_reorder_frames up to the request's start. }
    Before := State^.Tids[Tid].Head;
    Delivered := 0;
    ReleaseMediatekReorderTo(State^.Tids[Tid], State^.Pool, StartSequence, @DeliverToLayer, @Delivered);
    Inc(Device^.Traffic.ReorderRequests);
    Inc(Device^.Traffic.ReorderRequestHoles, Holes(Before, State^.Tids[Tid].Head, Delivered));
  end
  else
    Wake := NoteUnexpectedAggregation(State, Tid);
  ReleaseSpinLock(State^.Lock, Previous);
  if Wake then
    QueueWork(CurrentLink, WorkBlockAck);
end;

function ReorderReceived(Device: PAcDevice; Frame: PByte; Length: Integer; const Info: TWirelessReceiveInfo): Boolean;
var
  State: PAcReceiveAggregation;
  Tid: Byte;
  Previous: TPriorityLevel;
  Wake: Boolean;
begin
  Result := False;
  State := ReceiveState(Device);
  { A unicast QoS data frame (not a QoS null) from the access point, no
    fourth address, normal ack policy. }
  if (State = nil) or (Length < 26) or ((Frame[0] and $8C) <> $88) or (Frame[0] = $C8) or
    ((Frame[1] and 3) <> 2) or ((Frame[4] and 1) <> 0) then
    Exit;
  Tid := Frame[24] and 7;
  { ieee80211_rx_reorder_ampdu: no session, but the block-ack policy
    (IEEE80211_QOS_CTL_ACK_POLICY_BLOCKACK): one DELBA. }
  if not State^.Tids[Tid].Active then
  begin
    if ((Frame[24] shr 5) and 3) = 3 then
    begin
      Previous := AcquireSpinLock(State^.Lock);
      Wake := NoteUnexpectedAggregation(State, Tid);
      ReleaseSpinLock(State^.Lock, Previous);
      if Wake then
        QueueWork(CurrentLink, WorkBlockAck);
    end;
    Exit;
  end;
  if ((Frame[24] shr 5) and 3) = 1 then
    Exit;
  Previous := AcquireSpinLock(State^.Lock);
  if State^.Tids[Tid].Active then
  begin
    if ReorderMediatekFrame(State^.Tids[Tid], State^.Pool, (Frame[22] or (Word(Frame[23]) shl 8)) shr 4, Frame,
      Length, Info, UptimeMilliseconds, @DeliverToLayer, nil) = MediatekReorderDropped then
      Inc(Device^.Traffic.ReorderDropped);
    Result := True;
  end;
  ReleaseSpinLock(State^.Lock, Previous);
end;

function NoteAggregation(Device: PAcDevice; Tid: Byte; Frame: PByte; Length, HeaderBytes: Integer;
  VoiceQueue: Boolean; var Info: TTransmitInfo): Boolean;
begin
  Result := False;
  Tid := Tid and 7;
  with Device^.Aggregation.Transmit[Tid] do
  begin
    NextSequence := (Info.Sequence + 1) and $FFF;
    if State = AggregationOperational then
    begin
      { IEEE80211_TX_CTL_AMPDU: get_tx_ampdu_factor and _density. }
      Info.AmpduEnable := True;
      Info.AmpduFactor := Device^.StationAmpduFactor;
      Info.AmpduDensity := Device^.StationAmpduDensity;
      Exit;
    end;
    if (State = AggregationBlocked) or Wanted or (State <> AggregationIdle) then
      Exit;
    if not FrameWantsAggregation(Frame, Length, HeaderBytes, VoiceQueue) then
      Exit;
    Wanted := True;
  end;
  Result := True;
end;

function Send(Device: PAcDevice; Length: Integer): Boolean;
var
  State: PAcReceiveAggregation;
begin
  State := ReceiveState(Device);
  { A robust action frame: protected once management frame protection
    is in force. }
  if Device^.Aggregation.ManagementProtection then
    State^.Frame[1] := State^.Frame[1] or $40;
  Result := TransmitManagementFrame(Device, @State^.Frame[0], Length);
end;

procedure SendDelete(Device: PAcDevice; Tid: Byte; Initiator: Boolean; Reason: Word);
begin
  Send(Device, BuildDeleteBlockAck(@ReceiveState(Device)^.Frame[0], Device^.Bssid, Device^.Address, Device^.Bssid,
    Tid, Initiator, Reason));
end;

{ ieee80211_start_tx_ba_session, then ieee80211_send_addba_with_timeout
  (rtw_ops_ampdu_action: IEEE80211_AMPDU_TX_START_IMMEDIATE). }
procedure StartTransmitSession(Device: PAcDevice; Tid: Byte; Now: QWord);
var
  Verdict: Integer;
begin
  with Device^.Aggregation.Transmit[Tid] do
  begin
    Wanted := False;
    Verdict := CheckAggregationStart(Device^.Aggregation.Transmit[Tid], Now, Device^.StationHt or
      Device^.StationVht, Device^.Aggregation.ManagementProtection, Device^.PowerSave.Authorized);
    { rtw_tx_ba_work: -EINVAL blocks the TID. }
    if Verdict = StartInvalid then
      State := AggregationBlocked;
    if Verdict <> StartAggregation then
      Exit;
    Inc(Device^.Aggregation.NextToken);
    DialogToken := Device^.Aggregation.NextToken;
    State := AggregationRequested;
    RequestedAt := Now;
    LastAttempt := Now;
    Inc(Attempts);
    Send(Device, BuildAddBlockAckRequest(@ReceiveState(Device)^.Frame[0], Device^.Bssid, Device^.Address,
      DialogToken, Tid, MaximumAggregationBuffer, 0, NextSequence));
  end;
end;

{ ieee80211_process_addba_resp. }
procedure HandleResponse(Device: PAcDevice; Body: PByte; Length: Integer);
var
  Response: TAddBlockAckResponse;
begin
  if not ParseAddBlockAckResponse(Body, Length, Response) or (Response.Tid >= AggregationTids) then
    Exit;
  with Device^.Aggregation.Transmit[Response.Tid] do
  begin
    if (State <> AggregationRequested) or (Response.Token <> DialogToken) then
      Exit;
    if (Response.Status = StatusSuccess) and (Response.BufferSize <> 0) then
    begin
      { ieee80211_agg_tx_operational: IEEE80211_AMPDU_TX_OPERATIONAL. }
      State := AggregationOperational;
      BufferSize := Response.BufferSize;
      Attempts := 0;
      Say(Device, 'TX block-ack session: TID ');
      DebugWriteDecimal(Response.Tid);
      DebugWrite(', window ');
      DebugWriteDecimal(BufferSize);
      SayEnd;
    end
    else
      { AGG_STOP_DECLINED: no DELBA. }
      State := AggregationIdle;
  end;
end;

procedure StopReceiveTid(Device: PAcDevice; Tid: Byte);
var
  State: PAcReceiveAggregation;
  Previous: TPriorityLevel;
begin
  State := ReceiveState(Device);
  Previous := AcquireSpinLock(State^.Lock);
  if State^.Tids[Tid].Active then
    StopMediatekReorder(State^.Tids[Tid], State^.Pool);
  ReleaseSpinLock(State^.Lock, Previous);
end;

{ __ieee80211_start_rx_ba_session, then ieee80211_send_addba_resp. }
procedure HandleRequest(Device: PAcDevice; Body: PByte; Length: Integer);
var
  Request: TAddBlockAckRequest;
  State: PAcReceiveAggregation;
  Previous: TPriorityLevel;
  Status, Window: Word;
begin
  if not ParseAddBlockAckRequest(Body, Length, Request) then
    Exit;
  State := ReceiveState(Device);
  Status := StatusRequestDeclined;
  Window := Request.BufferSize;
  if Request.Tid >= AggregationTids then
    { IEEE80211_FIRST_TSPEC_TSID and up. }
  else if not (Device^.StationHt or Device^.StationVht) then
  else if (Request.Policy <> 1) or (Request.BufferSize > MaximumAggregationBuffer) then
    Status := StatusInvalidQosParameters
  else if State^.Tids[Request.Tid].Active and (State^.Tokens[Request.Tid] = Request.Token) then
  begin
    { The same request again: answered, the session kept (a timeout
      change is refused). }
    if Window = 0 then
      Window := MaximumAggregationBuffer;
    if State^.Timeouts[Request.Tid] = Request.Timeout then
      Status := StatusSuccess;
  end
  else
  begin
    if Window = 0 then
      Window := MaximumAggregationBuffer;
    State^.Tokens[Request.Tid] := Request.Token;
    State^.Timeouts[Request.Tid] := Request.Timeout;
    { A session already there is replaced. }
    StopReceiveTid(Device, Request.Tid);
    Previous := AcquireSpinLock(State^.Lock);
    StartMediatekReorder(State^.Tids[Request.Tid], Request.Tid, Request.Ssn, Window);
    { ___ieee80211_start_rx_ba_session: agg_session_valid set,
      unexpected_agg cleared. }
    State^.Unexpected[Request.Tid] := False;
    State^.DeletePending := State^.DeletePending and not Byte(1 shl Request.Tid);
    ReleaseSpinLock(State^.Lock, Previous);
    Status := StatusSuccess;
    Say(Device, 'RX block-ack session: TID ');
    DebugWriteDecimal(Request.Tid);
    DebugWrite(', window ');
    DebugWriteDecimal(Window);
    DebugWrite(', starting at ');
    DebugWriteDecimal(Request.Ssn);
    SayEnd;
  end;
  { The response's policy is 1 and A-MSDU is allowed whatever the
    status (SUPPORTS_AMSDU_IN_AMPDU). }
  Request.Policy := 1;
  Send(Device, BuildAddBlockAckResponse(@State^.Frame[0], Device^.Bssid, Device^.Address, Device^.Bssid, Request,
    Status, Window, True));
end;

{ ieee80211_process_delba. }
procedure HandleDelete(Device: PAcDevice; Body: PByte; Length: Integer);
var
  Tid: Byte;
  Initiator: Boolean;
begin
  if not ParseDeleteBlockAck(Body, Length, Tid, Initiator) or (Tid >= AggregationTids) then
    Exit;
  if Initiator then
    StopReceiveTid(Device, Tid)
  else
    { AGG_STOP_PEER_REQUEST: our TX session ends, no DELBA back. }
    Device^.Aggregation.Transmit[Tid].State := AggregationIdle;
end;

procedure RunAggregationWork(Device: PAcDevice);
var
  State: PAcReceiveAggregation;
  Actions: array[0..ActionQueueEntries - 1] of TAcActionFrame;
  Count, Index: Integer;
  Previous: TPriorityLevel;
  Now: QWord;
  DeletePending: Byte;
  Before: Word;
  Delivered: LongWord;
begin
  State := ReceiveState(Device);
  if State = nil then
    Exit;
  Previous := AcquireSpinLock(State^.Lock);
  Count := State^.ActionCount;
  for Index := 0 to Count - 1 do
    Actions[Index] := State^.Actions[Index];
  State^.ActionCount := 0;
  DeletePending := State^.DeletePending;
  State^.DeletePending := 0;
  ReleaseSpinLock(State^.Lock, Previous);
  if not Device^.Associated or not Device^.Running then
    Exit;
  { ieee80211_send_delba(WLAN_BACK_RECIPIENT, QSTA_REQUIRE_SETUP). }
  for Index := 0 to AggregationTids - 1 do
    if (DeletePending and (1 shl Index)) <> 0 then
      SendDelete(Device, Index, False, ReasonRequireSetup);
  for Index := 0 to Count - 1 do
    case Actions[Index].Bytes[1] of
      ActionAddBlockAckRequest: HandleRequest(Device, @Actions[Index].Bytes[0], Actions[Index].Length);
      ActionAddBlockAckResponse: HandleResponse(Device, @Actions[Index].Bytes[0], Actions[Index].Length);
      ActionDeleteBlockAck: HandleDelete(Device, @Actions[Index].Bytes[0], Actions[Index].Length);
    end;
  Now := UptimeMilliseconds;
  for Index := 0 to AggregationTids - 1 do
    with Device^.Aggregation.Transmit[Index] do
    begin
      if Wanted then
        StartTransmitSession(Device, Index, Now);
      { sta_addba_resp_timer_expired: ieee80211_stop_tx_ba_session, a
        local stop, so a DELBA as initiator. }
      if (State = AggregationRequested) and (Now >= RequestedAt + AddBlockAckResponseMilliseconds) then
      begin
        State := AggregationIdle;
        SendDelete(Device, Index, True, ReasonStationNotUsing);
      end;
    end;
  Previous := AcquireSpinLock(State^.Lock);
  for Index := 0 to AggregationTids - 1 do
    if State^.Tids[Index].Active then
    begin
      Before := State^.Tids[Index].Head;
      Delivered := 0;
      CheckMediatekReorderTimeouts(State^.Tids[Index], State^.Pool, Now, @DeliverToLayer, @Delivered);
      Inc(Device^.Traffic.ReorderTimeoutHoles, Holes(Before, State^.Tids[Index].Head, Delivered));
    end;
  ReleaseSpinLock(State^.Lock, Previous);
end;

procedure EndAggregationSessions(Device: PAcDevice);
var
  Index: Integer;
  State: PAcReceiveAggregation;
  Previous: TPriorityLevel;
begin
  for Index := 0 to AggregationTids - 1 do
    FillChar(Device^.Aggregation.Transmit[Index], SizeOf(TAcAggregationTid), 0);
  State := ReceiveState(Device);
  if State = nil then
    Exit;
  for Index := 0 to AggregationTids - 1 do
    StopReceiveTid(Device, Index);
  { A new station: no unexpected_agg bits. }
  Previous := AcquireSpinLock(State^.Lock);
  for Index := 0 to AggregationTids - 1 do
    State^.Unexpected[Index] := False;
  State^.DeletePending := 0;
  ReleaseSpinLock(State^.Lock, Previous);
end;

end.
