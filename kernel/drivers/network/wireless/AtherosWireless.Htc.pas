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

  Translated in part from Linux's ath10k driver
  (drivers/net/wireless/ath/ath10k), licensed ISC:

  Copyright (c) 2005-2011 Atheros Communications Inc.
  Copyright (c) 2011-2017 Qualcomm Atheros, Inc.
  Copyright (c) 2018-2019, The Linux Foundation. All rights reserved.
  Copyright (c) Qualcomm Technologies, Inc. and/or its subsidiaries.

  Permission to use, copy, modify, and/or distribute this software for any
  purpose with or without fee is hereby granted, provided that the above
  copyright notice and this permission notice appear in all copies.

  THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES
  WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF
  MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR
  ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES
  WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN
  ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF
  OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.
}

{
  HTC, the host-target message layer over the copy engines (htc.c): the
  endpoints, the 8-byte header, WMI's credits (counted against the
  target's credit size, returned in the trailer's credit reports), the
  control endpoint's READY and CONNECT_SERVICE_RESP, connecting a
  service and SETUP_COMPLETE_EX. Messages to send are copied into the
  uplink pipe's bounce slot with their header.
}
unit AtherosWireless.Htc;

{$mode objfpc}
{$pointermath on}

interface

uses
  AtherosWireless.Types;

const
  HtcControlEndpoint = 0;
  HtcFlagNeedCreditUpdate = $01;
  HtcFlagTrailerPresent = $02;
  HtcMessageReady = 1;
  HtcMessageConnectService = 2;
  HtcMessageConnectServiceResponse = 3;
  HtcMessageSetupCompleteExtended = 5;
  HtcMessageSendSuspendComplete = 6;
  HtcRecordCredits = 1;
  HtcRecordLookahead = 2;
  HtcRecordLookaheadBundle = 3;
  HtcConnectDisableCreditFlow = $0008;
  HtcConnectReceiveAllocationShift = 8;
  HtcConnectStatusSuccess = 0;
  HtcReadyExtendedAlternateDataMask = $FFF;
  HtcWaitMilliseconds = 1000;
  HtcConnectMilliseconds = 1000;

{ ath10k_htc_init: endpoint states reset, the control endpoint set up
  (RSVD_CTRL on endpoint 0, without credit flow). }
procedure InitializeHtc(Device: PAtherosDevice);
{ ath10k_htc_send: Payload (Length bytes) with its HTC header on
  Endpoint's uplink pipe. 0, -EAGAIN (no credits), -ENOBUFS (ring full),
  -ENOENT, -EINVAL. Dispatch level or below. }
function HtcSend(Device: PAtherosDevice; Endpoint: Integer; Payload: PByte; Length: Integer): Integer;
{ ath10k_htc_send for a message in a buffer of the caller's that stays
  until the pipe's completion: Buffer has the 8 header bytes, then
  PayloadLength bytes; BusAddress is Buffer's. Context comes back with
  the completion. }
function HtcSendInPlace(Device: PAtherosDevice; Endpoint: Integer; Buffer: PByte; BusAddress: LongWord;
  PayloadLength: Integer; Context: Pointer): Integer;
{ What a receive pipe brought (ath10k_htc_rx_completion_handler). }
procedure HtcReceive(Device: PAtherosDevice; Data: PByte; Length: Integer);
{ ath10k_htc_wait_target: READY, credits and their size. }
function HtcWaitTarget(Device: PAtherosDevice): Integer;
{ ath10k_htc_connect_service: Endpoint is the target's. }
function HtcConnectService(Device: PAtherosDevice; Service: Word; Handler: TAtherosMessageHandler;
  out Endpoint: Integer): Integer;
{ ath10k_htc_start: SETUP_COMPLETE_EX. }
function HtcStart(Device: PAtherosDevice): Integer;
{ An endpoint's credits (WMI's wait for them). }
function HtcEndpointCredits(Device: PAtherosDevice; Endpoint: Integer): LongInt;

implementation

uses
  AtherosWireless.Bytes,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.Events,
  Kernel.Threads,
  AtherosWireless.CopyEngine,
  AtherosWireless.Pipes;

const
  ErrorNotFound = -2;
  ErrorNoMemory = -12;
  ErrorInvalid = -22;
  ErrorAgain = -11;
  ErrorNoBuffers = -105;
  ErrorCommunication = -70;
  ErrorProtocol = -71;
  ErrorTimedOut = -110;
  ServiceUnused = 0;

function GetLe16(Data: PByte): Word; inline;
begin
  Result := Word(Data[0]) or (Word(Data[1]) shl 8);
end;

procedure PutLe16(Data: PByte; Value: Word); inline;
begin
  Data[0] := Value and $FF;
  Data[1] := Value shr 8;
end;

procedure ControlReceived(Device: PAtherosDevice; Data: PByte; Length: Integer);
var
  Count: Integer;
begin
  if Length < 2 then
    Exit;
  case GetLe16(Data) of
    HtcMessageReady, HtcMessageConnectServiceResponse:
      begin
        Count := Length;
        if Count > HtcControlResponseCapacity then
          Count := HtcControlResponseCapacity;
        Move(Data^, Device^.ControlResponse[0], Count);
        Device^.ControlResponseLength := Count;
        SignalEvent(Device^.ControlResponseDone);
      end;
    { ath10k_send_suspend_complete: the pdev suspend core_stop waits for. }
    HtcMessageSendSuspendComplete:
      SignalEvent(Device^.TargetSuspended);
  end;
end;

procedure InitializeHtc(Device: PAtherosDevice);
var
  Index: Integer;
  Control: ^TAtherosEndpoint;
begin
  for Index := 0 to HtcEndpointCount - 1 do
  begin
    FillChar(Device^.Endpoints[Index], SizeOf(TAtherosEndpoint), 0);
    Device^.Endpoints[Index].Service := ServiceUnused;
    Device^.Endpoints[Index].CreditFlow := True;
    Device^.EndpointHandlers[Index] := nil;
  end;
  Device^.TotalCredits := 0;
  Device^.CreditSize := 0;
  Device^.WmiEndpoint := -1;
  Device^.HttEndpoint := -1;
  { The pseudo control service. }
  Control := @Device^.Endpoints[HtcControlEndpoint];
  Control^.Service := ServiceReservedControl;
  Control^.MaximumMessage := HtcControlResponseCapacity;
  Control^.CreditFlow := False;
  MapServiceToPipe(ServiceReservedControl, Control^.UplinkPipe, Control^.DownlinkPipe);
  Control^.Connected := True;
  Device^.EndpointHandlers[HtcControlEndpoint] := @ControlReceived;
  ResetEvent(Device^.ControlResponseDone);
end;

function HtcSend(Device: PAtherosDevice; Endpoint: Integer; Payload: PByte; Length: Integer): Integer;
var
  State: ^TAtherosEndpoint;
  Credits: LongInt;
  Slot: PByte;
  Address: LongWord;
  Item: array[0..0] of TPipeItem;
  PreviousLevel: TPriorityLevel;
  Pipe: Integer;
begin
  if Device^.Crashed then
    Exit(ErrorCommunication);
  if (Endpoint < 0) or (Endpoint >= HtcEndpointCount) then
    Exit(ErrorNotFound);
  State := @Device^.Endpoints[Endpoint];
  Pipe := State^.UplinkPipe;
  if (Length < 0) or (LongWord(Length + HtcHeaderBytes) > Device^.Pipes[Pipe].BounceBytes) then
    Exit(ErrorInvalid);
  Credits := 0;
  PreviousLevel := AcquireSpinLock(Device^.HtcLock);
  if State^.CreditFlow then
  begin
    { DIV_ROUND_UP(skb->len, tx_credit_size), the header counted. }
    Credits := (Length + HtcHeaderBytes + State^.CreditSize - 1) div State^.CreditSize;
    if State^.Credits < Credits then
    begin
      ReleaseSpinLock(Device^.HtcLock, PreviousLevel);
      Exit(ErrorAgain);
    end;
    Dec(State^.Credits, Credits);
  end;
  Slot := BounceSlot(Device, Pipe, Address);
  FillChar(Slot^, HtcHeaderBytes, 0);
  Slot[0] := Endpoint;
  if State^.CreditFlow then
    Slot[1] := HtcFlagNeedCreditUpdate;
  PutLe16(Slot + 2, Length);
  Slot[5] := State^.Sequence;
  Inc(State^.Sequence);
  if Length > 0 then
    Move(Payload^, Slot[HtcHeaderBytes], Length);
  Item[0].Context := nil;
  Item[0].Address := Address;
  Item[0].Length := Length + HtcHeaderBytes;
  Item[0].TransferId := Endpoint;
  Result := 0;
  if not SendItems(Device, Pipe, Item, 1) then
  begin
    Inc(State^.Credits, Credits);
    Result := ErrorNoBuffers;
  end;
  ReleaseSpinLock(Device^.HtcLock, PreviousLevel);
end;

function HtcSendInPlace(Device: PAtherosDevice; Endpoint: Integer; Buffer: PByte; BusAddress: LongWord;
  PayloadLength: Integer; Context: Pointer): Integer;
var
  State: ^TAtherosEndpoint;
  Item: array[0..0] of TPipeItem;
  PreviousLevel: TPriorityLevel;
begin
  if Device^.Crashed then
    Exit(ErrorCommunication);
  if (Endpoint < 0) or (Endpoint >= HtcEndpointCount) then
    Exit(ErrorNotFound);
  State := @Device^.Endpoints[Endpoint];
  { Only endpoints without credit flow (HTT) send this way. }
  if State^.CreditFlow then
    Exit(ErrorInvalid);
  PreviousLevel := AcquireSpinLock(Device^.HtcLock);
  FillChar(Buffer^, HtcHeaderBytes, 0);
  Buffer[0] := Endpoint;
  PutLe16(Buffer + 2, PayloadLength);
  Buffer[5] := State^.Sequence;
  Inc(State^.Sequence);
  Item[0].Context := Context;
  Item[0].Address := BusAddress;
  Item[0].Length := PayloadLength + HtcHeaderBytes;
  Item[0].TransferId := Endpoint;
  Result := 0;
  if not SendItems(Device, State^.UplinkPipe, Item, 1) then
    Result := ErrorNoBuffers;
  ReleaseSpinLock(Device^.HtcLock, PreviousLevel);
end;

function HtcEndpointCredits(Device: PAtherosDevice; Endpoint: Integer): LongInt;
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Device^.HtcLock);
  Result := Device^.Endpoints[Endpoint].Credits;
  ReleaseSpinLock(Device^.HtcLock, PreviousLevel);
end;

procedure ProcessCreditReport(Device: PAtherosDevice; Report: PByte; Length: Integer);
var
  Count, Index: Integer;
  Eid: Byte;
  PreviousLevel: TPriorityLevel;
begin
  { struct ath10k_htc_credit_report: eid, credits, two pad bytes. }
  Count := Length div 4;
  PreviousLevel := AcquireSpinLock(Device^.HtcLock);
  for Index := 0 to Count - 1 do
  begin
    Eid := Report[Index * 4];
    if Eid >= HtcEndpointCount then
      Break;
    Inc(Device^.Endpoints[Eid].Credits, Report[Index * 4 + 1]);
  end;
  ReleaseSpinLock(Device^.HtcLock, PreviousLevel);
  { ep_tx_credits: WMI's waiter for credits. }
  if Count > 0 then
    SignalEvent(Device^.CreditsReturned);
end;

function ProcessTrailer(Device: PAtherosDevice; Buffer: PByte; Length: Integer): Boolean;
var
  RecordId, RecordLength: Integer;
begin
  while Length > 0 do
  begin
    if Length < 2 then
      Exit(False);
    RecordId := Buffer[0];
    RecordLength := Buffer[1];
    if RecordLength > Length then
      Exit(False);
    case RecordId of
      HtcRecordCredits:
        begin
          if RecordLength < 4 then
            Exit(False);
          ProcessCreditReport(Device, Buffer + 2, RecordLength);
        end;
      { Look-ahead reports are for SDIO's bundles: their contents are
        checked only there. }
      HtcRecordLookahead, HtcRecordLookaheadBundle:
        ;
    end;
    Inc(Buffer, 2 + RecordLength);
    Dec(Length, 2 + RecordLength);
  end;
  Result := True;
end;

procedure HtcReceive(Device: PAtherosDevice; Data: PByte; Length: Integer);
var
  Eid: Byte;
  PayloadLength, TrailerLength: Integer;
  Handler: TAtherosMessageHandler;
begin
  if Length < HtcHeaderBytes then
    Exit;
  Eid := Data[0];
  if Eid >= HtcEndpointCount then
    Exit;
  if Device^.Endpoints[Eid].Service = ServiceUnused then
    Exit;
  PayloadLength := GetLe16(Data + 2);
  if PayloadLength + HtcHeaderBytes > HtcMaximumLength then
    Exit;
  if Length - HtcHeaderBytes < PayloadLength then
    Exit;
  TrailerLength := 0;
  if (Data[1] and HtcFlagTrailerPresent) <> 0 then
  begin
    TrailerLength := Data[4];
    if (TrailerLength < 2) or (TrailerLength > PayloadLength) then
      Exit;
    if not ProcessTrailer(Device, Data + HtcHeaderBytes + PayloadLength - TrailerLength, TrailerLength) then
      Exit;
  end;
  if PayloadLength - TrailerLength <= 0 then
    Exit;
  Handler := Device^.EndpointHandlers[Eid];
  if Assigned(Handler) then
    Handler(Device, Data + HtcHeaderBytes, PayloadLength - TrailerLength);
end;

function WaitControlResponse(Device: PAtherosDevice; Milliseconds: LongWord): Boolean;
begin
  Result := WaitForEventWithOptions(Device^.ControlResponseDone, Milliseconds, False) = WaitSignaled;
end;

function HtcWaitTarget(Device: PAtherosDevice): Integer;
var
  Engine: Integer;
  Message: PByte;
begin
  if not WaitControlResponse(Device, HtcWaitMilliseconds) then
  begin
    { The workaround for a lost interrupt: every pipe's completions
      polled, then one more second. }
    for Engine := 0 to HostCopyEngineCount - 1 do
      if Engine <> DiagCopyEngine then
        CheckSendCompletions(Device, Engine, True);
    if not WaitControlResponse(Device, HtcWaitMilliseconds) then
      Exit(ErrorTimedOut);
  end;
  ResetEvent(Device^.ControlResponseDone);
  { hdr (2) + struct ath10k_htc_ready (6). }
  if Device^.ControlResponseLength < 8 then
    Exit(ErrorCommunication);
  Message := @Device^.ControlResponse[0];
  if GetLe16(Message) <> HtcMessageReady then
    Exit(ErrorCommunication);
  { use_fw_tx_credits is set for both chips. }
  Device^.TotalCredits := GetLe16(Message + 2);
  Device^.CreditSize := GetLe16(Message + 4);
  if (Device^.TotalCredits = 0) or (Device^.CreditSize = 0) then
    Exit(ErrorCommunication);
  Device^.AlternateCreditSize := 0;
  { The extended message (ready_ext: version, bundle size, reserved). }
  if Device^.ControlResponseLength >= 2 + 10 then
    Device^.AlternateCreditSize := GetLe16(Message + 10) and HtcReadyExtendedAlternateDataMask;
  Result := 0;
end;

function HtcConnectService(Device: PAtherosDevice; Service: Word; Handler: TAtherosMessageHandler;
  out Endpoint: Integer): Integer;
var
  Message: array[0..7] of Byte;
  Response: PByte;
  Allocation: Word;
  Flags: Word;
  DisableCreditFlow: Boolean;
  Eid: Integer;
  MaximumSize: Word;
  State: ^TAtherosEndpoint;
begin
  Endpoint := -1;
  Allocation := 0;
  { Only the WMI control service has flow control: all the credits. }
  if Service = ServiceWmiControl then
    Allocation := Device^.TotalCredits;
  Flags := (Allocation shl HtcConnectReceiveAllocationShift) and $FF00;
  DisableCreditFlow := Service <> ServiceWmiControl;
  if DisableCreditFlow then
    Flags := Flags or HtcConnectDisableCreditFlow;
  FillChar(Message, SizeOf(Message), 0);
  PutLe16(@Message[0], HtcMessageConnectService);
  PutLe16(@Message[2], Service);
  PutLe16(@Message[4], Flags);
  ResetEvent(Device^.ControlResponseDone);
  Result := HtcSend(Device, HtcControlEndpoint, @Message[0], SizeOf(Message));
  if Result <> 0 then
    Exit;
  if not WaitControlResponse(Device, HtcConnectMilliseconds) then
    Exit(ErrorTimedOut);
  ResetEvent(Device^.ControlResponseDone);
  Response := @Device^.ControlResponse[0];
  if (GetLe16(Response) <> HtcMessageConnectServiceResponse) or (Device^.ControlResponseLength < 2 + 6) then
    Exit(ErrorProtocol);
  if Response[4] <> HtcConnectStatusSuccess then
    Exit(ErrorProtocol);
  Eid := Response[5];
  MaximumSize := GetLe16(Response + 6);
  if Eid >= HtcEndpointCount then
    Exit(ErrorProtocol);
  if MaximumSize = 0 then
    Exit(ErrorProtocol);
  State := @Device^.Endpoints[Eid];
  if State^.Service <> ServiceUnused then
    Exit(ErrorProtocol);
  State^.Service := Service;
  State^.MaximumMessage := MaximumSize;
  State^.Credits := Allocation;
  State^.CreditSize := Device^.CreditSize;
  if (Service = ServiceHttData) and (Device^.AlternateCreditSize <> 0) then
    State^.CreditSize := Device^.AlternateCreditSize;
  if not MapServiceToPipe(Service, State^.UplinkPipe, State^.DownlinkPipe) then
  begin
    State^.Service := ServiceUnused;
    Exit(ErrorNotFound);
  end;
  if DisableCreditFlow then
    State^.CreditFlow := False;
  Device^.EndpointHandlers[Eid] := Handler;
  State^.Connected := True;
  Endpoint := Eid;
  Result := 0;
end;

function HtcStart(Device: PAtherosDevice): Integer;
var
  Message: array[0..13] of Byte;
begin
  { hdr + struct ath10k_htc_setup_complete_extended, flags 0 (the RX
    bundle flag is SDIO's). }
  FillChar(Message, SizeOf(Message), 0);
  PutLe16(@Message[0], HtcMessageSetupCompleteExtended);
  Result := HtcSend(Device, HtcControlEndpoint, @Message[0], SizeOf(Message));
end;

end.
