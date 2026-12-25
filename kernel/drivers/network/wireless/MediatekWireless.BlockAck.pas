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
  Receive block-ack sessions with the access point on the MT7921 family,
  as mt7921_ampdu_action does for IEEE80211_AMPDU_RX_START/STOP (the
  ADDBA exchange that mac80211 does for mt76 is done here):

    - the deferred routine takes ADDBA requests and DELBAs from the
      access point out of the received frames and queues them for the
      worker;
    - the worker starts the TID's reorder buffer (mt76_rx_aggr_start),
      tells the firmware (mt7921_mcu_uni_rx_ba: the WTBL's block-ack
      entry, then STA_REC_BA) and answers: success with the window
      granted (at most 64) and A-MSDUs in A-MPDUs allowed, or a refusal
      (delayed block ack, not associated);
    - received QoS data frames of a TID with a session go through the
      reorder buffer (MediatekWireless.Reorder); its timeouts run in the
      worker every 20 ms while frames are held;
    - a block-ack request from the access point releases its TID's held
      frames up to its starting sequence number, then those in order
      after it (mt76_rx_aggr_check_ctl); a block-ack request, or QoS
      data under the block-ack policy, for a TID with no session has
      the worker send one DELBA (WLAN_REASON_QSTA_REQUIRE_SETUP) until
      a session starts (mac80211's ieee80211_rx_h_ctrl and
      ieee80211_rx_reorder_ampdu, unexpected_agg);
    - a DELBA, leaving or the radio going off ends the sessions.

  Transmit aggregation (the driver starting its own sessions,
  mt7921_mcu_uni_tx_ba) is not done yet: frames to the access point go
  unaggregated.
}
unit MediatekWireless.BlockAck;

{$mode objfpc}
{$pointermath on}

interface

uses
  Wireless.Adapters,
  MediatekWireless.Adapter;

procedure InitializeMediatekBlockAck(Adapter: PMediatekAdapter);
{ The deferred routine: a management frame from the access point
  (decrypted, its 24-byte header first); True when it was a block-ack
  action frame and is taken. }
function InterceptMediatekBlockAck(Adapter: PMediatekAdapter; Frame: PByte; Length: Integer): Boolean;
{ The deferred routine: a received frame (its 802.11 header first);
  True when it was a block-ack request, which is taken. }
function InterceptMediatekBlockAckRequest(Adapter: PMediatekAdapter; Frame: PByte; Length: Integer): Boolean;
{ The deferred routine: a frame ready for the 802.11 layer; True when
  the reorder buffer took it (handed on, held or dropped). }
function ReorderMediatekReceived(Adapter: PMediatekAdapter; Frame: PByte; Length: Integer;
  const Info: TWirelessReceiveInfo): Boolean;
{ The worker, under the wireless lock: the queued action frames. }
procedure HandleMediatekBlockAckEvents(Adapter: PMediatekAdapter);
{ The worker: the reorder timeouts; True while frames are held. }
function CheckMediatekReorderTimers(Adapter: PMediatekAdapter): Boolean;
{ Ends every session (leaving; the firmware drops its entries with the
  access point's station record). }
procedure EndMediatekBlockAckSessions(Adapter: PMediatekAdapter);

implementation

uses
  Memory.KernelHeap,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.Clock,
  IntelWireless.Bytes,
  Wireless.Definitions,
  Wireless.Devices,
  MediatekWireless.Messages,
  MediatekWireless.BlockAckCommands,
  MediatekWireless.Reorder,
  MediatekWireless.Device,
  MediatekWireless.Station,
  MediatekWireless.Worker,
  Debug.Output;

const
  GrantedWindow = MaximumMediatekReorderWindow;
  ReasonEndBlockAck = 37;

procedure InitializeMediatekBlockAck(Adapter: PMediatekAdapter);
var
  Index: Integer;
begin
  InitializeSpinLock(Adapter^.ReorderLock);
  for Index := 0 to 7 do
    Adapter^.Reorder[Index].Active := False;
  Adapter^.ReorderPool := AllocateZeroedKernelMemory(SizeOf(TMediatekReorderPool));
  Adapter^.BlockAckCount := 0;
  FillChar(Adapter^.UnexpectedBlockAck, SizeOf(Adapter^.UnexpectedBlockAck), 0);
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

function InterceptMediatekBlockAck(Adapter: PMediatekAdapter; Frame: PByte; Length: Integer): Boolean;
var
  Event: TBlockAckEvent;
  Tid: Byte;
  Initiator: Boolean;
  PreviousLevel: TPriorityLevel;
begin
  Result := False;
  if (Length < 26) or (Frame[0] <> $D0) or (Frame[24] <> ActionCategoryBlockAck) then
    Exit;
  Result := True;
  if not Adapter^.Associated or not SameAddress(@Frame[10], @Adapter^.Bssid[0]) then
    Exit;
  FillChar(Event, SizeOf(Event), 0);
  case Frame[25] of
    ActionAddBlockAckRequest:
      if not ParseAddBlockAckRequest(Frame + 24, Length - 24, Event.Request) then
        Exit;
    ActionDeleteBlockAck:
      begin
        if not ParseDeleteBlockAck(Frame + 24, Length - 24, Tid, Initiator) or not Initiator then
          Exit;
        Event.Delete := True;
        Event.Request.Tid := Tid;
      end;
  else
    Exit;
  end;
  PreviousLevel := AcquireSpinLock(Adapter^.ReorderLock);
  if Adapter^.BlockAckCount < BlockAckQueueSize then
  begin
    Adapter^.BlockAckQueue[Adapter^.BlockAckCount] := Event;
    Inc(Adapter^.BlockAckCount);
  end;
  ReleaseSpinLock(Adapter^.ReorderLock, PreviousLevel);
  QueueMediatekWork(Adapter, WorkBlockAck);
end;

procedure DeliverToLayer(Context: Pointer; Frame: PByte; Length: Integer; const Info: TWirelessReceiveInfo);
var
  Adapter: PMediatekAdapter;
begin
  Adapter := PMediatekAdapter(Context);
  if Adapter^.Wireless <> nil then
    WirelessFrameReceived(Adapter^.Wireless, Frame, Length, Info);
end;

{ ReorderLock held: one DELBA for a TID without a session. True when
  the worker has to send it. }
function NoteUnexpected(Adapter: PMediatekAdapter; Tid: Byte): Boolean;
begin
  Result := (Tid <= 7) and not Adapter^.Reorder[Tid].Active and
    NoteUnexpectedBlockAck(Adapter^.UnexpectedBlockAck, Tid);
end;

function InterceptMediatekBlockAckRequest(Adapter: PMediatekAdapter; Frame: PByte; Length: Integer): Boolean;
var
  Tid: Byte;
  StartSequence: Word;
  PreviousLevel: TPriorityLevel;
  Wake: Boolean;
begin
  Result := False;
  if not ParseBlockAckRequest(Frame, Length, Tid, StartSequence) then
    Exit;
  { Taken whatever happens: mac80211 queues it or drops it. }
  Result := True;
  { status->wcid / rx->sta: the access point's, to us. }
  if not Adapter^.Associated or (Adapter^.ReorderPool = nil) or (Tid > 7) or
    not SameAddress(@Frame[10], @Adapter^.Bssid[0]) or not SameAddress(@Frame[4], @Adapter^.Address[0]) then
    Exit;
  Wake := False;
  PreviousLevel := AcquireSpinLock(Adapter^.ReorderLock);
  if Adapter^.Reorder[Tid].Active then
    { mt76_rx_aggr_release_frames to the start, mt76_rx_aggr_release_head. }
    ReleaseMediatekReorderTo(Adapter^.Reorder[Tid], Adapter^.ReorderPool^, StartSequence, @DeliverToLayer, Adapter)
  else
    Wake := NoteUnexpected(Adapter, Tid);
  ReleaseSpinLock(Adapter^.ReorderLock, PreviousLevel);
  if Wake then
    QueueMediatekWork(Adapter, WorkBlockAck);
end;

function ReorderMediatekReceived(Adapter: PMediatekAdapter; Frame: PByte; Length: Integer;
  const Info: TWirelessReceiveInfo): Boolean;
var
  Tid: Byte;
  PreviousLevel: TPriorityLevel;
  Wake: Boolean;
begin
  Result := False;
  { A unicast QoS data frame (not QoS null) from the access point, no
    fourth address, normal ack policy. }
  if (Length < 26) or ((Frame[0] and $8C) <> $88) or (Frame[0] = $C8) or ((Frame[1] and 3) <> 2) or
    ((Frame[4] and 1) <> 0) or (Adapter^.ReorderPool = nil) then
    Exit;
  { IEEE80211_QOS_CTL_TID_MASK (0x0f): TIDs 8-15 (TSPEC streams) never
    have a session here; they pass as they are. }
  Tid := Frame[24] and $0F;
  if Tid >= BlockAckTids then
    Exit;
  { ieee80211_rx_reorder_ampdu: no session, but the block-ack policy
    (IEEE80211_QOS_CTL_ACK_POLICY_BLOCKACK): one DELBA. }
  if not Adapter^.Reorder[Tid].Active then
  begin
    if ((Frame[24] shr 5) and 3) = 3 then
    begin
      PreviousLevel := AcquireSpinLock(Adapter^.ReorderLock);
      Wake := NoteUnexpected(Adapter, Tid);
      ReleaseSpinLock(Adapter^.ReorderLock, PreviousLevel);
      if Wake then
        QueueMediatekWork(Adapter, WorkBlockAck);
    end;
    Exit;
  end;
  if ((Frame[24] shr 5) and 3) = 1 then
    Exit;
  PreviousLevel := AcquireSpinLock(Adapter^.ReorderLock);
  if Adapter^.Reorder[Tid].Active then
  begin
    ReorderMediatekFrame(Adapter^.Reorder[Tid], Adapter^.ReorderPool^, GetWord(Frame, 22) shr 4, Frame, Length,
      Info, UptimeMilliseconds, @DeliverToLayer, Adapter);
    Result := True;
  end;
  ReleaseSpinLock(Adapter^.ReorderLock, PreviousLevel);
end;

function Send(Adapter: PMediatekAdapter; Length: Integer): Boolean;
var
  Status: LongInt;
begin
  Result := SendMcu(@Adapter^.Device, McuUniCommand(McuUniStationRecord), @Adapter^.CommandBuffer[0], Length, True,
    Status) and (Status = 0);
end;

{ mt7921_mcu_uni_rx_ba. }
function TellFirmware(Adapter: PMediatekAdapter; Tid: Byte; Enable: Boolean; Ssn, Window: Word;
  Amsdu: Boolean): Boolean;
begin
  Result := Send(Adapter, BuildWtblBlockAck(@Adapter^.CommandBuffer[0], BssIndex, OwnMacIndex, AccessPointWlanIndex,
    Tid, False, Enable, Ssn, Window, Adapter^.Bssid)) and Send(Adapter, BuildStationBlockAck(@Adapter^.CommandBuffer[0],
    BssIndex, OwnMacIndex, AccessPointWlanIndex, Tid, False, Enable, Amsdu, Ssn, Window));
end;

procedure StopTid(Adapter: PMediatekAdapter; Tid: Byte);
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Adapter^.ReorderLock);
  if Adapter^.Reorder[Tid].Active and (Adapter^.ReorderPool <> nil) then
    StopMediatekReorder(Adapter^.Reorder[Tid], Adapter^.ReorderPool^);
  ReleaseSpinLock(Adapter^.ReorderLock, PreviousLevel);
end;

procedure Answer(Adapter: PMediatekAdapter; const Request: TAddBlockAckRequest; Status: Word; Window: Word);
var
  Length: Integer;
begin
  Length := BuildAddBlockAckResponse(@Adapter^.WorkerFrame[0], Adapter^.Bssid, Adapter^.Address, Adapter^.Bssid,
    Request, Status, Window, Request.Amsdu and (Status = StatusSuccess));
  SendMediatekManagement(Adapter, @Adapter^.WorkerFrame[0], Length);
end;

procedure StartSession(Adapter: PMediatekAdapter; const Request: TAddBlockAckRequest);
var
  Window: Word;
  Tid: Byte;
  PreviousLevel: TPriorityLevel;
begin
  Tid := Request.Tid;
  if not Adapter^.Associated or (Tid > 7) or (Adapter^.ReorderPool = nil) then
  begin
    Answer(Adapter, Request, StatusRequestDeclined, 0);
    Exit;
  end;
  if Request.Policy <> 1 then
  begin
    Answer(Adapter, Request, StatusInvalidQosParameters, 0);
    Exit;
  end;
  Window := Request.BufferSize;
  if (Window = 0) or (Window > GrantedWindow) then
    Window := GrantedWindow;
  { mt76_rx_aggr_start stops a session already there first. }
  StopTid(Adapter, Tid);
  PreviousLevel := AcquireSpinLock(Adapter^.ReorderLock);
  StartMediatekReorder(Adapter^.Reorder[Tid], Tid, Request.Ssn, Window);
  { ___ieee80211_start_rx_ba_session: unexpected_agg cleared. }
  ClearUnexpectedBlockAck(Adapter^.UnexpectedBlockAck, Tid);
  ReleaseSpinLock(Adapter^.ReorderLock, PreviousLevel);
  if not TellFirmware(Adapter, Tid, True, Request.Ssn, Window, Request.Amsdu) then
  begin
    StopTid(Adapter, Tid);
    SayDevice(@Adapter^.Device, 'the firmware refused a block-ack session');
    SayEnd;
    Answer(Adapter, Request, StatusRequestDeclined, 0);
    Exit;
  end;
  Answer(Adapter, Request, StatusSuccess, Window);
  SayDevice(@Adapter^.Device, 'block-ack session: TID ');
  DebugWriteDecimal(Tid);
  DebugWrite(', window ');
  DebugWriteDecimal(Window);
  DebugWrite(', starting at ');
  DebugWriteDecimal(Request.Ssn);
  SayEnd;
end;

procedure HandleMediatekBlockAckEvents(Adapter: PMediatekAdapter);
var
  Events: array[0..BlockAckQueueSize - 1] of TBlockAckEvent;
  Count, Index: Integer;
  PreviousLevel: TPriorityLevel;
  DeletePending: Byte;
begin
  PreviousLevel := AcquireSpinLock(Adapter^.ReorderLock);
  Count := Adapter^.BlockAckCount;
  for Index := 0 to Count - 1 do
    Events[Index] := Adapter^.BlockAckQueue[Index];
  Adapter^.BlockAckCount := 0;
  DeletePending := TakeUnexpectedBlockAcks(Adapter^.UnexpectedBlockAck);
  ReleaseSpinLock(Adapter^.ReorderLock, PreviousLevel);
  { ieee80211_send_delba(WLAN_BACK_RECIPIENT, QSTA_REQUIRE_SETUP). }
  if Adapter^.Associated then
    for Index := 0 to 7 do
      if (DeletePending and (1 shl Index)) <> 0 then
        SendMediatekManagement(Adapter, @Adapter^.WorkerFrame[0], BuildDeleteBlockAck(@Adapter^.WorkerFrame[0],
          Adapter^.Bssid, Adapter^.Address, Adapter^.Bssid, Index, False, ReasonRequireSetup));
  for Index := 0 to Count - 1 do
    if Events[Index].Delete then
    begin
      if Events[Index].Request.Tid <= 7 then
      begin
        StopTid(Adapter, Events[Index].Request.Tid);
        if Adapter^.Associated then
          TellFirmware(Adapter, Events[Index].Request.Tid, False, 0, 0, False);
      end;
    end
    else
      StartSession(Adapter, Events[Index].Request);
end;

function CheckMediatekReorderTimers(Adapter: PMediatekAdapter): Boolean;
var
  Tid: Integer;
  PreviousLevel: TPriorityLevel;
begin
  Result := False;
  if Adapter^.ReorderPool = nil then
    Exit;
  PreviousLevel := AcquireSpinLock(Adapter^.ReorderLock);
  for Tid := 0 to 7 do
    if Adapter^.Reorder[Tid].Active and (Adapter^.Reorder[Tid].FrameCount > 0) then
    begin
      CheckMediatekReorderTimeouts(Adapter^.Reorder[Tid], Adapter^.ReorderPool^, UptimeMilliseconds,
        @DeliverToLayer, Adapter);
      if Adapter^.Reorder[Tid].FrameCount > 0 then
        Result := True;
    end;
  ReleaseSpinLock(Adapter^.ReorderLock, PreviousLevel);
end;

procedure EndMediatekBlockAckSessions(Adapter: PMediatekAdapter);
var
  Tid: Byte;
  PreviousLevel: TPriorityLevel;
begin
  for Tid := 0 to 7 do
    StopTid(Adapter, Tid);
  { A new station: no unexpected_agg bits. }
  PreviousLevel := AcquireSpinLock(Adapter^.ReorderLock);
  FillChar(Adapter^.UnexpectedBlockAck, SizeOf(Adapter^.UnexpectedBlockAck), 0);
  ReleaseSpinLock(Adapter^.ReorderLock, PreviousLevel);
end;

end.
