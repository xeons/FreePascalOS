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

  Translated in part from Linux's iwlwifi driver
  (drivers/net/wireless/intel/iwlwifi), dual licensed GPL-2.0 OR
  BSD-3-Clause, used here under its BSD licence:

  Copyright (C) 2005-2014, 2018-2025 Intel Corporation
  Copyright (C) 2013-2015 Intel Mobile Communications GmbH
  Copyright (C) 2016-2017 Intel Deutschland GmbH
  All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted provided that the following conditions
  are met:

   * Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer.
   * Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in
     the documentation and/or other materials provided with the
     distribution.
   * Neither the name Intel Corporation nor the names of its
     contributors may be used to endorse or promote products derived
     from this software without specific prior written permission.

  THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
  "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
  LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
  A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
  OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
  SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
  LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
  DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
  THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
  OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
}

{
  Block-ack sessions with the access point (iwlwifi: mvm/sta.c
  iwl_mvm_sta_rx_agg and iwl_mvm_fw_baid_op_cmd, mvm/rxmq.c's reorder
  buffer and frame release notifications, mac80211's agg-rx.c for the
  ADDBA exchange, which mac80211 does for iwlwifi and this driver does
  itself).

  Receiving: the access point asks for a session with an ADDBA request
  (an action frame of the block-ack category). The deferred routine
  takes it out of the received frames, the worker allocates a BAID in
  the firmware (RX_BAID_ALLOCATION_CONFIG_CMD: the station, the TID, the
  starting sequence number and the window) and answers with an ADDBA
  response (success, the window granted, A-MSDUs in A-MPDUs allowed) or
  a refusal (status 37). From then on the received MPDUs of that TID
  carry the BAID and go through the reorder buffer
  (IntelWireless.Reorder); FRAME_RELEASE and BAR_FRAME_RELEASE move its
  window. A DELBA from the access point ends the session (the frames
  held are handed on, the BAID removed).

  Transmitting: the AX210 family's firmware does rate scaling itself
  (TLC offload) and with it the transmit side of block-ack - its own
  ADDBA requests and their responses, aggregation per TID - as iwlwifi
  leaves it to the firmware; nothing is needed from the host.
}
unit IntelWireless.BlockAck;

{$mode objfpc}
{$pointermath on}

interface

uses
  Wireless.Adapters,
  IntelWireless.Operation;

{ From the deferred routine: a block-ack action frame from the access
  point (Body: its category byte onwards); True when taken. }
function InterceptBlockAckAction(Device: PIntelDevice; Body: PByte; Length: Integer): Boolean;
{ From the deferred routine: a received data MPDU (Descriptor: its
  iwl_rx_mpdu_desc); True when the reorder buffer took or dropped it. }
function ReorderReceivedMpdu(Device: PIntelDevice; Descriptor: PByte; Frame: PByte; Length: Integer;
  const Info: TWirelessReceiveInfo): Boolean;
{ FRAME_RELEASE and BAR_FRAME_RELEASE, from the deferred routine. }
procedure HandleFrameRelease(Device: PIntelDevice; Payload: PByte; Length: Integer);
procedure HandleBarFrameRelease(Device: PIntelDevice; Payload: PByte; Length: Integer);
{ The worker: answers the queued requests. }
procedure HandleBlockAckRequests(Device: PIntelDevice);
{ Ends every session (leaving, the firmware stopping); RemoveInFirmware
  sends the BAID removals too. Passive level. }
procedure EndBlockAckSessions(Device: PIntelDevice; RemoveInFirmware: Boolean);
{ Ends the session of one TID, its BAID removed in the firmware (mac80211
  tearing the station's sessions down, iwl_mvm_sta_rx_agg stop). Passive
  level. }
procedure EndBlockAckSession(Device: PIntelDevice; Tid: Integer);

implementation

uses
  Memory.KernelHeap,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Wireless.Definitions,
  Wireless.Devices,
  IntelWireless.Bytes,
  IntelWireless.FirmwareFile,
  IntelWireless.Commands,
  IntelWireless.Reorder,
  IntelWireless.ReceiveChecks,
  IntelWireless.Transport,
  IntelWireless.Worker,
  Debug.Output;

const
  ActionCategoryBlockAck = 3;
  ActionAddBlockAckRequest = 0;
  ActionAddBlockAckResponse = 1;
  ActionDeleteBlockAck = 2;
  StatusSuccess = 0;
  StatusRequestDeclined = 37;
  InvalidBaid = $7F;
  MaximumBaid = 32;
  ReorderBaidMask = $7F000000;
  ReorderBaidShift = 24;
  ReorderNssnMask = $00000FFF;
  ReorderSnMask = $00FFF000;
  ReorderSnShift = 12;
  ReorderOldSn = $80000000;
  StatusDuplicate = $00400000;
  MacFlags2Amsdu = $40;
  AmsduLastSubframe = $80;

procedure Say(Device: PIntelDevice; Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('iwlwifi');
  DebugWriteHex(Device^.Transport.Pci^.Bus, 2);
  DebugWrite(':');
  DebugWriteHex(Device^.Transport.Pci^.Device, 2);
  DebugWrite('.');
  DebugWriteDecimal(Device^.Transport.Pci^.FunctionNumber);
  DebugWrite(': ');
  DebugWrite(Text);
end;

procedure SayEnd;
begin
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure DeliverFrame(Context: Pointer; Frame: PByte; Length: Integer; const Info: TWirelessReceiveInfo);
var
  Device: PIntelDevice;
begin
  Device := PIntelDevice(Context);
  if Device^.Wireless <> nil then
    WirelessFrameReceived(Device^.Wireless, Frame, Length, Info);
end;

function InterceptBlockAckAction(Device: PIntelDevice; Body: PByte; Length: Integer): Boolean;
var
  PreviousLevel: TPriorityLevel;
  Slot: Integer;
begin
  Result := False;
  if (Length < 2) or (Body[0] <> ActionCategoryBlockAck) then
    Exit;
  Result := True;
  if Length > BlockAckRequestBytes then
    Length := BlockAckRequestBytes;
  PreviousLevel := AcquireSpinLock(Device^.BlockAckLock);
  if Device^.BlockAckRequestCount < MaximumBlockAckRequests then
  begin
    Slot := (Device^.BlockAckRequestFirst + Device^.BlockAckRequestCount) mod MaximumBlockAckRequests;
    Device^.BlockAckRequests[Slot].Length := Length;
    Move(Body^, Device^.BlockAckRequests[Slot].Bytes[0], Length);
    Inc(Device^.BlockAckRequestCount);
  end;
  ReleaseSpinLock(Device^.BlockAckLock, PreviousLevel);
  QueueIntelWork(Device, WorkBlockAck);
end;

function ReorderReceivedMpdu(Device: PIntelDevice; Descriptor: PByte; Frame: PByte; Length: Integer;
  const Info: TWirelessReceiveInfo): Boolean;
var
  Reorder, Status: LongWord;
  Baid, Tid: Integer;
  PreviousLevel: TPriorityLevel;
  Verdict: TReorderVerdict;
  HeaderLength: Integer;
begin
  Result := False;
  Reorder := GetLong(Descriptor, 16);
  Baid := (Reorder and ReorderBaidMask) shr ReorderBaidShift;
  if (Baid = InvalidBaid) or (Baid >= MaximumBaid) then
    Exit;
  { QoS data to us only (iwl_mvm_reorder). }
  if ((Frame[0] and $8C) <> $88) or ((Frame[4] and 1) <> 0) then
    Exit;
  { No data in it (a QoS null): not reordered. }
  if (Frame[0] and $40) <> 0 then
    Exit;
  Tid := Device^.BaidTid[Baid];
  HeaderLength := ReceivedHeaderLength(Frame, Length);
  if (Tid < 0) or (HeaderLength = 0) then
    Exit;
  if (Frame[1] and $80) <> 0 then
    Dec(HeaderLength, 4);
  if (Frame[HeaderLength - 2] and $0F) <> Tid then
    Exit;
  Status := GetLong(Descriptor, 12);
  PreviousLevel := AcquireSpinLock(Device^.BlockAckLock);
  Verdict := ReorderFrame(Device^.ReorderSessions[Tid], (Reorder and ReorderSnMask) shr ReorderSnShift,
    Reorder and ReorderNssnMask, (Reorder and ReorderOldSn) <> 0, (Status and StatusDuplicate) <> 0,
    (Descriptor[3] and MacFlags2Amsdu) <> 0, (Descriptor[4] and AmsduLastSubframe) <> 0, Frame, Length, Info,
    @DeliverFrame, Device);
  ReleaseSpinLock(Device^.BlockAckLock, PreviousLevel);
  Inc(Device^.Counters.ReorderFrames);
  case Verdict of
    ReorderDropped: Inc(Device^.Counters.ReorderDropped);
    ReorderOverflowed: Inc(Device^.Counters.ReorderOverflows);
  end;
  Result := Verdict in [ReorderStored, ReorderDropped];
end;

procedure ReleaseByBaid(Device: PIntelDevice; Baid: Integer; Nssn: Word);
var
  Tid: Integer;
  PreviousLevel: TPriorityLevel;
begin
  if (Baid < 0) or (Baid >= MaximumBaid) then
    Exit;
  PreviousLevel := AcquireSpinLock(Device^.BlockAckLock);
  Tid := Device^.BaidTid[Baid];
  if Tid >= 0 then
    ReleaseReorderFrames(Device^.ReorderSessions[Tid], Nssn, @DeliverFrame, Device);
  ReleaseSpinLock(Device^.BlockAckLock, PreviousLevel);
end;

procedure HandleFrameRelease(Device: PIntelDevice; Payload: PByte; Length: Integer);
begin
  { iwl_frame_release: baid, reserved, nssn. }
  if Length < 4 then
    Exit;
  Inc(Device^.Counters.ReorderReleases);
  ReleaseByBaid(Device, Payload[0], GetWord(Payload, 2) and $FFF);
end;

procedure HandleBarFrameRelease(Device: PIntelDevice; Payload: PByte; Length: Integer);
var
  StationTid, BlockAckInfo, Baid: LongWord;
begin
  { iwl_bar_frame_release: sta_tid (TID bits 0-3, station 4-8),
    ba_info (NSSN bits 0-11, SN 12-23, BAID 24-29). }
  if Length < 8 then
    Exit;
  StationTid := GetLong(Payload, 0);
  BlockAckInfo := GetLong(Payload, 4);
  Baid := (BlockAckInfo shr 24) and $3F;
  { iwl_mvm_rx_bar_frame_release (rxmq.c:2549): the BAID's station and
    TID must be the ones named. }
  if (((StationTid shr 4) and $1F) <> AccessPointStationId) or (Baid >= MaximumBaid) or
    (Device^.BaidTid[Baid] <> Integer(StationTid and $F)) then
    Exit;
  Inc(Device^.Counters.ReorderBarReleases);
  ReleaseByBaid(Device, Baid, BlockAckInfo and $FFF);
end;

{ --- The worker's side ------------------------------------------------------ }

function BuildActionHeader(Device: PIntelDevice; Frame: PByte): Integer;
begin
  FillChar(Frame^, 24, 0);
  Frame[0] := $D0;
  Move(Device^.Bssid[0], Frame[4], 6);
  Move(Device^.Address[0], Frame[10], 6);
  Move(Device^.Bssid[0], Frame[16], 6);
  Device^.ManagementSequence := (Device^.ManagementSequence + 1) and $FFF;
  PutWord(Frame, 22, Device^.ManagementSequence shl 4);
  Result := 24;
end;

procedure SendAddBlockAckResponse(Device: PIntelDevice; Token: Byte; Status: Word; Parameters: Word;
  Timeout: Word);
var
  Frame: array[0..63] of Byte;
  Length: Integer;
begin
  Length := BuildActionHeader(Device, @Frame[0]);
  Frame[Length] := ActionCategoryBlockAck;
  Frame[Length + 1] := ActionAddBlockAckResponse;
  Frame[Length + 2] := Token;
  PutWord(@Frame[0], Length + 3, Status);
  PutWord(@Frame[0], Length + 5, Parameters);
  PutWord(@Frame[0], Length + 7, Timeout);
  TransmitManagementFrame(Device, @Frame[0], Length + 9);
end;


function SendBaidCommand(Device: PIntelDevice; Start: Boolean; Tid: Integer; Ssn, WindowSize: Word;
  Baid: Integer): Integer;
var
  Buffer: TCommandBuffer;
  Length: Integer;
begin
  Result := -1;
  if Start then
    Length := EncodeBaidAllocate(@Buffer[0], 1 shl AccessPointStationId, Tid, Ssn, WindowSize)
  else
    Length := EncodeBaidRemove(@Buffer[0], CommandVersion(Device^.Image^, GroupDataPath,
      CommandRxBaidAllocation, 1), 1 shl AccessPointStationId, Tid, Baid);
  if not SendCommand(@Device^.Transport, GroupDataPath, CommandRxBaidAllocation, @Buffer[0], Length) then
    Exit;
  if Device^.Transport.ResponseLength < 4 then
    Exit;
  Result := LongInt(GetLong(@Device^.Transport.Response[0], 0));
  if not Start then
    Result := 0;
end;

procedure EndSession(Device: PIntelDevice; Tid: Integer; RemoveInFirmware: Boolean);
var
  PreviousLevel: TPriorityLevel;
  Baid: Integer;
  Pool: PReorderPool;
begin
  Baid := Device^.TidBaid[Tid];
  if Baid < 0 then
    Exit;
  if RemoveInFirmware and Device^.Running then
    SendBaidCommand(Device, False, Tid, 0, 0, Baid);
  PreviousLevel := AcquireSpinLock(Device^.BlockAckLock);
  FlushReorderSession(Device^.ReorderSessions[Tid], @DeliverFrame, Device);
  Device^.BaidTid[Baid] := -1;
  Device^.TidBaid[Tid] := -1;
  Pool := Device^.ReorderPools[Tid];
  Device^.ReorderPools[Tid] := nil;
  ReleaseSpinLock(Device^.BlockAckLock, PreviousLevel);
  if Pool <> nil then
    FreeKernelMemory(Pool);
  Say(Device, 'block-ack session ended, TID ');
  DebugWriteDecimal(Tid);
  SayEnd;
end;

procedure StartSession(Device: PIntelDevice; Body: PByte; Length: Integer);
var
  Token: Byte;
  Parameters, Timeout, Ssn, WindowSize, Granted: Word;
  Tid, Baid: Integer;
  Pool: PReorderPool;
  PreviousLevel: TPriorityLevel;
begin
  if Length < 9 then
    Exit;
  Token := Body[2];
  Parameters := GetWord(Body, 3);
  Timeout := GetWord(Body, 5);
  Ssn := GetWord(Body, 7) shr 4;
  Tid := (Parameters shr 2) and $0F;
  WindowSize := (Parameters shr 6) and $3FF;
  if (WindowSize = 0) or (WindowSize > MaximumReorderWindow) then
    WindowSize := MaximumReorderWindow;
  { Immediate block-ack, TID 0-7, A-MSDU in A-MPDU allowed. }
  Granted := $0001 or $0002 or (Word(Tid) shl 2) or (WindowSize shl 6);
  if (Tid > 7) or ((Parameters and $0002) = 0) or not Device^.StationAdded or Device^.Options.NoAggregation then
  begin
    SendAddBlockAckResponse(Device, Token, StatusRequestDeclined, Parameters, Timeout);
    Exit;
  end;
  if Device^.TidBaid[Tid] >= 0 then
    EndSession(Device, Tid, True);
  Pool := PReorderPool(AllocateKernelMemory(SizeOf(TReorderPool)));
  if Pool = nil then
  begin
    SendAddBlockAckResponse(Device, Token, StatusRequestDeclined, Parameters, Timeout);
    Exit;
  end;
  Baid := SendBaidCommand(Device, True, Tid, Ssn, WindowSize, -1);
  if (Baid < 0) or (Baid >= MaximumBaid) then
  begin
    FreeKernelMemory(Pool);
    Say(Device, 'the firmware gave no BAID for TID ');
    DebugWriteDecimal(Tid);
    DebugWrite(' (answer ');
    DebugWriteDecimal(Baid);
    DebugWrite('); block-ack refused');
    SayEnd;
    SendAddBlockAckResponse(Device, Token, StatusRequestDeclined, Parameters, Timeout);
    Exit;
  end;
  PreviousLevel := AcquireSpinLock(Device^.BlockAckLock);
  StartReorderSession(Device^.ReorderSessions[Tid], Pool, Tid, WindowSize, Ssn);
  Device^.ReorderPools[Tid] := Pool;
  Device^.TidBaid[Tid] := Baid;
  Device^.BaidTid[Baid] := Tid;
  ReleaseSpinLock(Device^.BlockAckLock, PreviousLevel);
  SendAddBlockAckResponse(Device, Token, StatusSuccess, Granted, Timeout);
  Say(Device, 'block-ack session: TID ');
  DebugWriteDecimal(Tid);
  DebugWrite(', BAID ');
  DebugWriteDecimal(Baid);
  DebugWrite(', window ');
  DebugWriteDecimal(WindowSize);
  DebugWrite(', starting at ');
  DebugWriteDecimal(Ssn);
  SayEnd;
end;

procedure HandleRequest(Device: PIntelDevice; Body: PByte; Length: Integer);
var
  Parameters: Word;
  Tid: Integer;
begin
  case Body[1] of
    ActionAddBlockAckRequest:
      StartSession(Device, Body, Length);
    ActionDeleteBlockAck:
      if Length >= 4 then
      begin
        Parameters := GetWord(Body, 2);
        Tid := Parameters shr 12;
        { The originator (the access point, initiator bit set) ending the
          session we receive on; the other way round is the firmware's. }
        if ((Parameters and $0800) <> 0) and (Tid <= 7) then
          EndSession(Device, Tid, True);
      end;
  end;
end;

procedure HandleBlockAckRequests(Device: PIntelDevice);
var
  Request: TBlockAckRequest;
  PreviousLevel: TPriorityLevel;
  Taken: Boolean;
begin
  repeat
    PreviousLevel := AcquireSpinLock(Device^.BlockAckLock);
    Taken := Device^.BlockAckRequestCount > 0;
    if Taken then
    begin
      Request := Device^.BlockAckRequests[Device^.BlockAckRequestFirst];
      Device^.BlockAckRequestFirst := (Device^.BlockAckRequestFirst + 1) mod MaximumBlockAckRequests;
      Dec(Device^.BlockAckRequestCount);
    end;
    ReleaseSpinLock(Device^.BlockAckLock, PreviousLevel);
    if Taken then
      HandleRequest(Device, @Request.Bytes[0], Request.Length);
  until not Taken;
end;

procedure EndBlockAckSession(Device: PIntelDevice; Tid: Integer);
begin
  if (Tid >= 0) and (Tid <= 7) then
    EndSession(Device, Tid, True);
end;

procedure EndBlockAckSessions(Device: PIntelDevice; RemoveInFirmware: Boolean);
var
  Tid: Integer;
begin
  for Tid := 0 to 7 do
    if Device^.TidBaid[Tid] >= 0 then
      EndSession(Device, Tid, RemoveInFirmware);
end;

end.
