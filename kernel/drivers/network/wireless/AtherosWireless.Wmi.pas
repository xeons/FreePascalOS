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
  WMI over its HTC endpoint (wmi.c): commands sent with their 4-byte
  header once credits allow (ath10k_wmi_cmd_send: up to 3 s), the events
  dispatched by id (ath10k_wmi_tlv_op_rx), and the boot's waits: service
  ready (with the host memory the target asks for), the init command,
  unified ready, the echo barrier. Commands are built in one buffer under
  the WMI mutex: WmiBegin takes it, WmiSend sends and gives it back.
}
unit AtherosWireless.Wmi;

{$mode objfpc}
{$pointermath on}

interface

uses
  AtherosWireless.Types;

const
  WmiServiceReadyMilliseconds = 5000;
  WmiUnifiedReadyMilliseconds = 5000;
  WmiSendMilliseconds = 3000;
  WmiBarrierMilliseconds = 3000;

{ ath10k_wmi_connect. }
function WmiConnect(Device: PAtherosDevice): Integer;
{ The command buffer (after the header room), the WMI mutex taken. }
function WmiBegin(Device: PAtherosDevice): PByte;
{ Sends what WmiBegin's buffer holds (Length bytes) as CommandId and
  releases the mutex. 0 or a negated error. }
function WmiSend(Device: PAtherosDevice; CommandId: LongWord; Length: Integer): Integer;
{ ath10k_wmi_wait_for_service_ready and the service ready work: the
  event parsed, the services and capabilities kept, host memory given. }
function WmiWaitServiceReady(Device: PAtherosDevice): Integer;
{ ath10k_wmi_cmd_init. }
function WmiSendInit(Device: PAtherosDevice): Integer;
function WmiWaitUnifiedReady(Device: PAtherosDevice): Integer;
{ ath10k_wmi_barrier. }
function WmiBarrier(Device: PAtherosDevice): Integer;
{ ath10k_wmi_free_host_mem. }
procedure FreeHostMemory(Device: PAtherosDevice);
{ The service bit (WMI_TLV_SERVICE_*). }
function HasService(Device: PAtherosDevice; Service: LongWord): Boolean;

implementation

uses
  AtherosWireless.Bytes,
  Kernel.Mutex,
  Kernel.Events,
  Kernel.Threads,
  Kernel.Clock,
  Io.Dma,
  Debug.Output,
  AtherosWireless.CopyEngine,
  AtherosWireless.Pipes,
  AtherosWireless.Htc,
  AtherosWireless.WmiConstants,
  AtherosWireless.WmiCommands,
  AtherosWireless.WmiEvents,
  AtherosWireless.StationEvents;

const
  ErrorAgain = -11;
  ErrorNoMemory = -12;
  ErrorInvalid = -22;
  ErrorTimedOut = -110;
  { WMI_MAX_SPATIAL_STREAM for TLV firmware. }
  MaximumSpatialStreams = 3;
  UnitsAreVdevs = $1;
  UnitsArePeers = $2;
  UnitsAreActivePeers = $4;

procedure WmiReceive(Device: PAtherosDevice; Data: PByte; Length: Integer);
var
  Id, Status, Value: LongWord;
  Body: PByte;
  BodyLength, Index: Integer;
  Address: TWmiAddressBytes;
  Zero: Boolean;
  Refusal: TWmiTlvRefusal;
  ReadyStatus: Integer;
begin
  if Length < WmiCommandHeaderBytes then
    Exit;
  Id := ReadLe32At(Data) and WmiCommandIdMask;
  Body := Data + WmiCommandHeaderBytes;
  BodyLength := Length - WmiCommandHeaderBytes;
  case Id of
    WmiServiceReadyEvent:
      begin
        { Kept for the boot thread (svc_rdy_skb and its work). }
        if BodyLength > ServiceReadyCapacity then
          BodyLength := ServiceReadyCapacity;
        Move(Body^, Device^.ServiceReadyData[0], BodyLength);
        Device^.ServiceReadyLength := BodyLength;
        SignalEvent(Device^.ServiceReadyDone);
      end;
    WmiReadyEvent:
      begin
      ReadyStatus := ParseReady(Body, BodyLength, Address, Status);
      if ReadyStatus <> WmiEventOk then
      begin
        { Linux warns and leaves unified_ready waiting: the boot thread
          says why when the wait ends. }
        ExplainTlvs(Body, BodyLength, Refusal);
        Device^.ReadyRefusedStatus := ReadyStatus;
        Device^.ReadyRefusedLength := BodyLength;
        Device^.ReadyRefusedTag := Refusal.Tag;
        Device^.ReadyRefusedTlvLength := Refusal.Length;
      end
      else
      begin
        { ath10k_wmi_event_ready: the MAC address unless one is set. }
        Zero := True;
        for Index := 0 to 5 do
          if Device^.MacAddress[Index] <> 0 then
            Zero := False;
        if Zero then
          Device^.MacAddress := Address;
        SignalEvent(Device^.UnifiedReadyDone);
      end;
      end;
    WmiServiceAvailableEvent:
      ParseServiceAvailable(Body, BodyLength, Device^.Services);
    WmiEchoEvent:
      if (ParseEcho(Body, BodyLength, Value) = WmiEventOk) and (Value = WmiBarrierEchoValue) then
        SignalEvent(Device^.BarrierDone);
  else
    HandleStationEvent(Device, Id, Body, BodyLength);
  end;
end;

function WmiConnect(Device: PAtherosDevice): Integer;
var
  Endpoint: Integer;
begin
  { svc_map cleared before the target tells it again. }
  FillChar(Device^.Services, SizeOf(Device^.Services), 0);
  Result := HtcConnectService(Device, ServiceWmiControl, @WmiReceive, Endpoint);
  if Result = 0 then
    Device^.WmiEndpoint := Endpoint;
end;

function WmiBegin(Device: PAtherosDevice): PByte;
begin
  AcquireMutex(Device^.WmiMutex);
  Result := @Device^.WmiCommand[WmiCommandHeaderBytes];
end;

function WmiSend(Device: PAtherosDevice; CommandId: LongWord; Length: Integer): Integer;
var
  Deadline, Now: QWord;
begin
  Result := ErrorInvalid;
  if (Length >= 0) and (Length + WmiCommandHeaderBytes <= WmiCommandCapacity) and (Device^.WmiEndpoint >= 0) then
  begin
    PutLe32(@Device^.WmiCommand[0], CommandId and WmiCommandIdMask);
    Deadline := UptimeMilliseconds + WmiSendMilliseconds;
    repeat
      Result := HtcSend(Device, Device^.WmiEndpoint, @Device^.WmiCommand[0], Length + WmiCommandHeaderBytes);
      if Result <> ErrorAgain then
        Break;
      Now := UptimeMilliseconds;
      if Now >= Deadline then
        Break;
      WaitForEventWithOptions(Device^.CreditsReturned, Deadline - Now, False);
    until False;
    if Result = ErrorAgain then
    begin
      SayDevice(Device, 'wmi command ');
      DebugWriteHex(CommandId, 5);
      DebugWrite(' timed out waiting for credits');
      SayEnd;
    end;
  end;
  ReleaseMutex(Device^.WmiMutex);
end;

procedure FreeHostMemory(Device: PAtherosDevice);
var
  Index: Integer;
begin
  for Index := 0 to Device^.HostMemoryCount - 1 do
    FreeDmaBuffer(Device^.HostMemory[Index].Memory);
  Device^.HostMemoryCount := 0;
end;

{ ath10k_wmi_is_host_mem_allocated: the same requests as before. }
function HostMemoryMatches(Device: PAtherosDevice; const Ready: TWmiServiceReady): Boolean;
var
  Index, Chunk: Integer;
  Found: Boolean;
begin
  if Ready.MemoryRequestCount <> Device^.HostMemoryCount then
    Exit(False);
  for Index := 0 to Ready.MemoryRequestCount - 1 do
  begin
    Found := False;
    for Chunk := 0 to Device^.HostMemoryCount - 1 do
      if (Device^.HostMemory[Chunk].RequestId = Ready.MemoryRequests[Index].RequestId) and
        (Device^.HostMemory[Chunk].Length = Ready.MemoryRequests[Index].UnitCount *
        ((Ready.MemoryRequests[Index].UnitSize + 3) and not LongWord(3))) then
        Found := True;
    if not Found then
      Exit(False);
  end;
  Result := True;
end;

function AllocateHostMemory(Device: PAtherosDevice; const Ready: TWmiServiceReady): Integer;
var
  Index: Integer;
  Units, UnitSize, Bytes: LongWord;
  Buffer: ^THostMemoryBuffer;
begin
  if HostMemoryMatches(Device, Ready) then
    Exit(0);
  FreeHostMemory(Device);
  for Index := 0 to Ready.MemoryRequestCount - 1 do
  begin
    Units := Ready.MemoryRequests[Index].UnitCount;
    UnitSize := Ready.MemoryRequests[Index].UnitSize;
    { No peer caching on TLV firmware: num_active_peers stays 0. }
    if (Ready.MemoryRequests[Index].UnitInfo and UnitsAreActivePeers) <> 0 then
      Units := TargetPeers + 1
    else if (Ready.MemoryRequests[Index].UnitInfo and UnitsArePeers) <> 0 then
      Units := TargetPeers + 1
    else if (Ready.MemoryRequests[Index].UnitInfo and UnitsAreVdevs) <> 0 then
      Units := TargetVdevs + 1;
    Bytes := Units * ((UnitSize + 3) and not LongWord(3));
    if Device^.HostMemoryCount >= MaximumHostMemoryBuffers then
      Exit(ErrorNoMemory);
    Buffer := @Device^.HostMemory[Device^.HostMemoryCount];
    if not AllocateDmaBuffer(Device^.Dma, Bytes, DmaShared, Buffer^.Memory) then
      Exit(ErrorNoMemory);
    FillChar(Buffer^.Memory.Address^, Bytes, 0);
    Buffer^.RequestId := Ready.MemoryRequests[Index].RequestId;
    Buffer^.Length := Bytes;
    Inc(Device^.HostMemoryCount);
  end;
  Result := 0;
end;

procedure AppendDecimal(var Text: array of Char; var Position: Integer; Value: LongWord);
var
  Digits: array[0..9] of Char;
  Count: Integer;
begin
  Count := 0;
  repeat
    Digits[Count] := Char(Ord('0') + Value mod 10);
    Value := Value div 10;
    Inc(Count);
  until Value = 0;
  while (Count > 0) and (Position < High(Text)) do
  begin
    Dec(Count);
    Text[Position] := Digits[Count];
    Inc(Position);
  end;
end;

procedure KeepServiceReady(Device: PAtherosDevice; const Ready: TWmiServiceReady);
var
  Position: Integer;
begin
  SetServiceBitmap(Device^.Services, Ready);
  Device^.ServiceReady := Ready;
  Device^.MinimumTransmitPower := Ready.MinimumTransmitPower;
  Device^.MaximumTransmitPower := Ready.MaximumTransmitPower;
  Device^.HtCapabilities := Ready.HtCapabilities;
  Device^.VhtCapabilities := Ready.VhtCapabilities;
  Device^.VhtSupportedMcs := Ready.VhtSupportedMcs;
  Device^.RfChains := Ready.RfChainCount;
  Device^.SystemCapabilities := Ready.SystemCapabilities;
  if Device^.RfChains > MaximumSpatialStreams then
    Device^.RfChains := MaximumSpatialStreams;
  Device^.ChainMask := (LongWord(1) shl Device^.RfChains) - 1;
  Device^.EepromRegulatoryDomain := Ready.EepromRegulatoryDomain;
  { "%u.%u.%u.%u": major, minor, release, build. }
  FillChar(Device^.FirmwareVersion, SizeOf(Device^.FirmwareVersion), 0);
  Position := 0;
  AppendDecimal(Device^.FirmwareVersion, Position, Ready.SoftwareVersion0 shr 24);
  Device^.FirmwareVersion[Position] := '.';
  Inc(Position);
  AppendDecimal(Device^.FirmwareVersion, Position, Ready.SoftwareVersion0 and $FFFFFF);
  Device^.FirmwareVersion[Position] := '.';
  Inc(Position);
  AppendDecimal(Device^.FirmwareVersion, Position, Ready.SoftwareVersion1 shr 16);
  Device^.FirmwareVersion[Position] := '.';
  Inc(Position);
  AppendDecimal(Device^.FirmwareVersion, Position, Ready.SoftwareVersion1 and $FFFF);
end;

{ Why the service ready event was refused (Linux: "failed to parse
  service ready: N", with the TLV's place in its debug output). }
procedure ReportServiceReadyRefusal(Device: PAtherosDevice; const Ready: TWmiServiceReady; Status: Integer);
begin
  SayDevice(Device, 'failed to parse service ready (');
  DebugWriteSignedDecimal(Status);
  DebugWrite(', ');
  DebugWriteDecimal(Device^.ServiceReadyLength);
  DebugWrite(' bytes): ');
  if Ready.MissingParts <> 0 then
  begin
    DebugWrite('missing');
    if (Ready.MissingParts and ServiceReadyPartEvent) <> 0 then
      DebugWrite(' the event');
    if (Ready.MissingParts and ServiceReadyPartRegulatory) <> 0 then
      DebugWrite(' the regulatory capabilities');
    if (Ready.MissingParts and ServiceReadyPartBitmap) <> 0 then
      DebugWrite(' the service bitmap');
    if (Ready.MissingParts and ServiceReadyPartMemoryRequests) <> 0 then
      DebugWrite(' the memory requests');
  end
  else if Status = WmiEventNotSupported then
  begin
    DebugWrite('abi 0x');
    DebugWriteHex(Ready.SoftwareVersion0, 8);
    DebugWrite(' ns 0x');
    DebugWriteHex(Ready.AbiNamespace[0], 8);
    DebugWrite(' 0x');
    DebugWriteHex(Ready.AbiNamespace[1], 8);
    DebugWrite(' 0x');
    DebugWriteHex(Ready.AbiNamespace[2], 8);
    DebugWrite(' 0x');
    DebugWriteHex(Ready.AbiNamespace[3], 8);
  end
  else
  begin
    if Ready.RefusedInMemoryRequests then
    begin
      DebugWrite('memory requests at byte ');
      DebugWriteDecimal(Ready.MemoryRequestsOffset);
      DebugWrite(', ');
    end;
    DebugWrite('tag ');
    DebugWriteSignedDecimal(Ready.Refusal.Tag);
    DebugWrite(' length ');
    DebugWriteDecimal(Ready.Refusal.Length);
    DebugWrite(' at byte ');
    DebugWriteDecimal(Ready.Refusal.Offset);
    DebugWrite(' (');
    DebugWriteDecimal(Ready.Refusal.Left);
    DebugWrite(' bytes left, minimum ');
    DebugWriteDecimal(Ready.Refusal.Minimum);
    DebugWrite(')');
  end;
  SayEnd;
end;

function WmiWaitServiceReady(Device: PAtherosDevice): Integer;
var
  Engine: Integer;
  Ready: TWmiServiceReady;
begin
  if WaitForEventWithOptions(Device^.ServiceReadyDone, WmiServiceReadyMilliseconds, False) <> WaitSignaled then
  begin
    Report(Device, 'no service ready yet, polling the copy engines');
    for Engine := 0 to HostCopyEngineCount - 1 do
      if Engine <> DiagCopyEngine then
        CheckSendCompletions(Device, Engine, True);
    if WaitForEventWithOptions(Device^.ServiceReadyDone, WmiServiceReadyMilliseconds, False) <> WaitSignaled then
      Exit(ErrorTimedOut);
  end;
  Result := ParseServiceReady(@Device^.ServiceReadyData[0], Device^.ServiceReadyLength, Ready);
  if Result <> WmiEventOk then
  begin
    ReportServiceReadyRefusal(Device, Ready, Result);
    Exit;
  end;
  if Ready.AnnouncedMemoryRequests > MaximumMemoryRequests then
  begin
    ReportNumber(Device, 'requested memory chunks number exceeds the limit: ', Ready.AnnouncedMemoryRequests);
    Exit(ErrorInvalid);
  end;
  KeepServiceReady(Device, Ready);
  Result := AllocateHostMemory(Device, Ready);
  if Result <> 0 then
    ReportNumber(Device, 'failed to allocate the host memory chunks the firmware asked for: ', Result);
end;

function WmiSendInit(Device: PAtherosDevice): Integer;
var
  Parameters: TWmiInitParameters;
  Index: Integer;
  Buffer: PByte;
begin
  FillChar(Parameters, SizeOf(Parameters), 0);
  Parameters.RxFullReorder := HasService(Device, ServiceRxFullReorder);
  Parameters.TransmitDataAckRssi := HasService(Device, ServiceTransmitDataAckRssi);
  Parameters.ExtendedAddress := HasService(Device, ServiceSupportExtendedAddress);
  Parameters.ChunkCount := Device^.HostMemoryCount;
  for Index := 0 to Device^.HostMemoryCount - 1 do
  begin
    Parameters.Chunks[Index].RequestId := Device^.HostMemory[Index].RequestId;
    Parameters.Chunks[Index].Address := Device^.HostMemory[Index].Memory.DeviceAddress;
    Parameters.Chunks[Index].Length := Device^.HostMemory[Index].Length;
  end;
  ResetEvent(Device^.UnifiedReadyDone);
  Device^.ReadyRefusedStatus := 0;
  Buffer := WmiBegin(Device);
  Result := WmiSend(Device, WmiInitCommand, BuildInit(Buffer, Parameters));
end;

function WmiWaitUnifiedReady(Device: PAtherosDevice): Integer;
begin
  if WaitForEventWithOptions(Device^.UnifiedReadyDone, WmiUnifiedReadyMilliseconds, False) <> WaitSignaled then
  begin
    if Device^.ReadyRefusedStatus <> 0 then
    begin
      SayDevice(Device, 'the ready event was refused (');
      DebugWriteSignedDecimal(Device^.ReadyRefusedStatus);
      DebugWrite(', ');
      DebugWriteDecimal(Device^.ReadyRefusedLength);
      DebugWrite(' bytes): tag ');
      DebugWriteSignedDecimal(Device^.ReadyRefusedTag);
      DebugWrite(' length ');
      DebugWriteDecimal(Device^.ReadyRefusedTlvLength);
      SayEnd;
    end;
    Exit(ErrorTimedOut);
  end;
  Result := 0;
end;

function WmiBarrier(Device: PAtherosDevice): Integer;
var
  Buffer: PByte;
begin
  ResetEvent(Device^.BarrierDone);
  Buffer := WmiBegin(Device);
  Result := WmiSend(Device, WmiEchoCommand, BuildEcho(Buffer, WmiBarrierEchoValue));
  if Result <> 0 then
    Exit;
  if WaitForEventWithOptions(Device^.BarrierDone, WmiBarrierMilliseconds, False) <> WaitSignaled then
    Exit(ErrorTimedOut);
  Result := 0;
end;

function HasService(Device: PAtherosDevice; Service: LongWord): Boolean;
begin
  Result := ServiceEnabled(Device^.Services, Service);
end;

end.
