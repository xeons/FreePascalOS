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
  Streams of a USB interface grant (docs/architecture/
  driver-framework-user-mode-u2.md): the stream pool, isochronous
  transfers, alternate settings and bulk transfers in the pool.

  The stream pool is a section the driver host asks for once
  (ControlGrantUsbOpenStream), up to DriverUsbStreamPoolMaximum bytes,
  made in the node's name. Each of its pages is mapped for the host
  controller once (MapDmaPhysical), so packets go between the device
  and the pool with no copy; the host has it mapped too.

  An isochronous transfer (DriverUsbIsochronousIn, ...Out) names up to
  DriverUsbIsochronousMaximumPackets packets, each a piece of the pool.
  The packet table is copied in when the transfer is taken (the host
  cannot change it under the controller); the transfer joins its
  endpoint's queue, and the controller takes packets from the queues in
  order (NextPacket, one service interval each: the host keeps enough
  queued for its stream), telling each as it finishes (PacketDone,
  dispatch level). When every packet of a transfer has finished, the
  results (bytes, status, the bus's frame number) are written into the
  table in the ring's pool and the transfer completes, Offset the time
  of its last packet.

  A cancelled transfer (or one past its deadline, or of a device gone)
  gives the controller none of its packets not yet given (they finish
  ErrorInterrupted, ErrorTimedOut, ErrorNoDevice) and completes when
  those given have finished.

  DriverUsbSetInterface selects an alternate setting of one of the
  grant's interfaces (Relay.UsbPolicy): the isochronous endpoints of the
  interface's setting are closed (their packets in flight finish
  stopped: ErrorInterrupted), those of the new one opened (bandwidth:
  the host controller refuses what it cannot fit, ErrorNoSpace, as
  Linux's usb_set_interface does -ENOSPC, and the device is not told),
  then the device is told (SET_INTERFACE).

  The instance's end (CloseUsbStreams, after the bus ring stopped):
  every stream is closed, the interfaces go back to setting 0, the pool
  is unmapped and let go, the queues freed. Nothing of an instance is
  kept for the next.
}
unit Relay.UsbStreams;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls,
  Relay.Types,
  Relay.UsbPolicy;

{ The state of Relay's streams (with its record, like the bus ring's).
  False if memory ran out. }
function InitializeUsbStreams(Relay: PRelay): Boolean;
{ A new bus ring (OpenBusRing): the interfaces the grant covers, from
  its description (Claimed) and the configuration descriptor, their
  settings at 0. }
procedure PrepareUsbStreams(Relay: PRelay; constref Description: TAbiGrantUsbDescription);
{ CheckUsbControlOfFunction for the grant. }
function CheckStreamControl(Relay: PRelay; Setup: QWord; BufferLength: LongWord): LongInt;
{ ControlGrantUsbOpenStream, in the host's thread. }
function OpenUsbStreamPool(Relay: PRelay; var Request: TAbiGrantUsbStream): LongInt;
{ The bus thread: an isochronous transfer, an alternate setting, a bulk
  transfer in the stream pool; each completes through the bus ring. }
procedure TakeIsochronousTransfer(Relay: PRelay; const Entry: TAbiDriverRingEntry);
procedure TakeSetInterface(Relay: PRelay; const Entry: TAbiDriverRingEntry);
procedure TakeStreamBulk(Relay: PRelay; const Entry: TAbiDriverRingEntry);
{ A cancel: True if RequestId was a stream transfer. }
function CancelStreamTransfer(Relay: PRelay; RequestId: QWord): Boolean;
{ The bus thread's tick: deadlines, a device gone. }
procedure SweepUsbStreams(Relay: PRelay; Now: QWord; Gone: Boolean);
{ The instance ended (the bus ring closed already). Worker. }
procedure CloseUsbStreams(Relay: PRelay);
procedure ReadStreamCounters(Relay: PRelay; out Packets, Lost: QWord);

implementation

uses
  Runtime.Memory,
  Memory.Layout,
  Memory.KernelHeap,
  Kernel.Clock,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.LedgerOwners,
  Kernel.Mutex,
  Objects.Manager,
  Objects.Sections,
  Processes.Handles,
  Processes.Process,
  Processes.Thread,
  Io.Dma,
  Drivers.UsbFunctionInterfaces,
  Relay.BusRing,
  Relay.Trace;

const
  QueueTransfers = 16;
  { A queue an open isochronous endpoint, of either direction: a UVC 1.5
    camera's video and metadata, an audio function's playback and
    capture, at once. As many as Drivers.UsbCore lets a device have. }
  MaximumQueues = 4;
  PageBytes = 4096;
  { An IN stream's packets kept on the controller, and how often one
    interrupts (a camera's every 125 us: every 8th is once a
    millisecond). }
  InPacketsQueued = 64;
  InInterruptEvery = 8;

type
  TStreamPacket = record
    Offset: LongWord;
    Length: LongWord;
    Actual: LongWord;
    Status: LongInt;
    Frame: LongWord;
  end;

  TStreamTransfer = record
    InUse: Boolean;
    { Why its packets not given yet are not given (0: they are). }
    Ending: LongInt;
    RequestId: QWord;
    Serial: LongWord;
    Operation: Word;
    Endpoint: Byte;
    TableOffset: LongWord;
    Count: Integer;
    Given: Integer;
    Finished: Integer;
    Bytes: QWord;
    Deadline: QWord;
    LastTime: QWord;
    Packets: array[0..DriverUsbIsochronousMaximumPackets - 1] of TStreamPacket;
  end;

  PUsbStreams = ^TUsbStreams;

  PStreamQueue = ^TStreamQueue;
  TStreamQueue = record
    Streams: PUsbStreams;
    Open: Boolean;
    Endpoint: Byte;
    InterfaceNumber: Byte;
    IsIn: Boolean;
    IntervalBytes: LongWord;
    NextSerial: LongWord;
    Transfers: array[0..QueueTransfers - 1] of TStreamTransfer;
  end;
  PStreamQueues = ^TStreamQueues;
  TStreamQueues = array[0..MaximumQueues - 1] of TStreamQueue;

  TUsbStreams = record
    Relay: PRelay;
    { Guards the queues (PacketDone and NextPacket take it at dispatch
      level, under the controller's event lock). }
    Lock: TSpinLock;
    { Serialises the bus thread's use with the instance's end. }
    Use: TMutex;
    Closing: Boolean;
    Granted: TUsbGrantedInterfaces;
    Settings: array[0..7] of Byte;
    Section: PSectionObject;
    PageCount: LongWord;
    PoolBytes: LongWord;
    Kernel: PPointer;
    DeviceAddresses: PQWord;
    Dma: PDmaAttributes;
    Queues: PStreamQueues;
    Bounce: PByte;
    Packets: QWord;
    PacketsLost: QWord;
  end;

function StreamsOf(Relay: PRelay): PUsbStreams;
begin
  Result := PUsbStreams(Relay^.Streams);
end;

function InitializeUsbStreams(Relay: PRelay): Boolean;
var
  Streams: PUsbStreams;
begin
  if Relay^.Streams = nil then
    Relay^.Streams := AllocateZeroedKernelMemory(SizeOf(TUsbStreams))
  else
    FillMemory(Relay^.Streams, SizeOf(TUsbStreams), 0);
  Streams := StreamsOf(Relay);
  Result := Streams <> nil;
  if not Result then
    Exit;
  Streams^.Relay := Relay;
  InitializeSpinLock(Streams^.Lock);
  InitializeMutex(Streams^.Use);
end;

procedure ReadStreamCounters(Relay: PRelay; out Packets, Lost: QWord);
var
  Streams: PUsbStreams;
begin
  Packets := 0;
  Lost := 0;
  Streams := StreamsOf(Relay);
  if Streams = nil then
    Exit;
  Packets := Streams^.Packets;
  Lost := Streams^.PacketsLost;
end;

{ --- What the grant covers ------------------------------------------------- }

procedure AddGranted(Streams: PUsbStreams; Data: PByte; Length: LongWord; Number: Byte);
var
  Settings: Integer;
  Setting: Integer;
  Endpoints: TUsbSettingEndpoints;
  Index: Integer;
begin
  if Streams^.Granted.Count > High(Streams^.Granted.Numbers) then
    Exit;
  for Index := 0 to Streams^.Granted.Count - 1 do
    if Streams^.Granted.Numbers[Index] = Number then
      Exit;
  Settings := CountUsbSettings(Data, Length, Number);
  if Settings > 255 then
    Settings := 255;
  Streams^.Granted.Numbers[Streams^.Granted.Count] := Number;
  Streams^.Granted.SettingCounts[Streams^.Granted.Count] := Byte(Settings);
  Inc(Streams^.Granted.Count);
  for Setting := 0 to Settings - 1 do
    if FindUsbSettingEndpoints(Data, Length, Number, Byte(Setting), Endpoints) then
      for Index := 0 to Endpoints.Count - 1 do
        Streams^.Granted.Endpoints := Streams^.Granted.Endpoints or
          GrantedEndpointBit(Endpoints.Endpoints[Index].Address);
end;

procedure PrepareUsbStreams(Relay: PRelay; constref Description: TAbiGrantUsbDescription);
var
  Streams: PUsbStreams;
  Data: PByte;
  Length: LongWord;
  Index: Integer;
begin
  Streams := StreamsOf(Relay);
  if Streams = nil then
    Exit;
  FillMemory(@Streams^.Granted, SizeOf(Streams^.Granted), 0);
  FillMemory(@Streams^.Settings[0], SizeOf(Streams^.Settings), 0);
  Streams^.Closing := False;
  Data := nil;
  Length := 0;
  if not Assigned(Relay^.Usb.Configuration) or not Relay^.Usb.Configuration(Relay^.Usb.Context, Data, Length) then
  begin
    { No configuration to read: the grant's own interface, setting 0. }
    Streams^.Granted.Count := 1;
    Streams^.Granted.Numbers[0] := Description.InterfaceNumber;
    Streams^.Granted.SettingCounts[0] := 1;
    Exit;
  end;
  AddGranted(Streams, Data, Length, Description.InterfaceNumber);
  for Index := 0 to Description.ClaimedCount - 1 do
    if Index <= High(Description.Claimed) then
      AddGranted(Streams, Data, Length, Description.Claimed[Index]);
end;

function CheckStreamControl(Relay: PRelay; Setup: QWord; BufferLength: LongWord): LongInt;
var
  Streams: PUsbStreams;
begin
  Streams := StreamsOf(Relay);
  if Streams = nil then
    Exit(CheckUsbControl(BusDescription(Relay)^, Setup, BufferLength));
  Result := CheckUsbControlOfFunction(BusDescription(Relay)^, Streams^.Granted, Setup, BufferLength);
end;

function GrantedSlot(Streams: PUsbStreams; InterfaceNumber: Byte): Integer;
var
  Index: Integer;
begin
  for Index := 0 to Streams^.Granted.Count - 1 do
    if Streams^.Granted.Numbers[Index] = InterfaceNumber then
      Exit(Index);
  Result := -1;
end;

{ --- The pool -------------------------------------------------------------- }

procedure UnmapPool(Streams: PUsbStreams);
var
  Index: LongWord;
begin
  if Streams^.DeviceAddresses <> nil then
  begin
    if Streams^.Dma <> nil then
      for Index := 1 to Streams^.PageCount do
        if Streams^.DeviceAddresses[Index - 1] <> 0 then
          UnmapDmaPhysical(Streams^.Dma^, Streams^.DeviceAddresses[Index - 1], PageBytes);
    FreeKernelMemory(Streams^.DeviceAddresses);
  end;
  if Streams^.Kernel <> nil then
    FreeKernelMemory(Streams^.Kernel);
  if Streams^.Section <> nil then
    DereferenceObject(Streams^.Section);
  if Streams^.Queues <> nil then
    FreeKernelMemory(Streams^.Queues);
  if Streams^.Bounce <> nil then
    FreeKernelMemory(Streams^.Bounce);
  Streams^.DeviceAddresses := nil;
  Streams^.Kernel := nil;
  Streams^.Section := nil;
  Streams^.Queues := nil;
  Streams^.Bounce := nil;
  Streams^.PageCount := 0;
  Streams^.PoolBytes := 0;
  Streams^.Dma := nil;
end;

function OpenUsbStreamPool(Relay: PRelay; var Request: TAbiGrantUsbStream): LongInt;
var
  Streams: PUsbStreams;
  PreviousOwner: TLedgerOwner;
  Index: LongWord;
  Process: PProcess;
  Handle: Int64;
  Physical: QWord;
  Queue: Integer;
begin
  Request.Section := -1;
  Streams := StreamsOf(Relay);
  if (Streams = nil) or (Relay^.BusKind <> DriverBusUsbInterface) or not Assigned(Relay^.Usb.OpenIsochronous) then
    Exit(ErrorUnsupported);
  if (Request.Bytes = 0) or (Request.Bytes > DriverUsbStreamPoolMaximum) or ((Request.Bytes mod PageBytes) <> 0) then
    Exit(ErrorInvalidArgument);
  AcquireMutex(Streams^.Use);
  if Streams^.Section <> nil then
  begin
    ReleaseMutex(Streams^.Use);
    Exit(ErrorBusy);
  end;
  Streams^.PageCount := Request.Bytes div PageBytes;
  Streams^.PoolBytes := Request.Bytes;
  Streams^.Dma := nil;
  if Assigned(Relay^.Usb.Dma) then
    Streams^.Dma := Relay^.Usb.Dma(Relay^.Usb.Context);
  PreviousOwner := EnterLedgerOwner(TLedgerOwner(Relay^.NodeId));
  Streams^.Section := CreateSectionObject(Request.Bytes);
  Streams^.Kernel := AllocateZeroedKernelMemory(Streams^.PageCount * SizeOf(Pointer));
  Streams^.DeviceAddresses := AllocateZeroedKernelMemory(Streams^.PageCount * SizeOf(QWord));
  Streams^.Queues := AllocateZeroedKernelMemory(SizeOf(TStreamQueues));
  Streams^.Bounce := AllocateKernelMemory(DriverUsbStreamTransferMaximum);
  LeaveLedgerOwner(PreviousOwner);
  Result := ErrorNone;
  if (Streams^.Section = nil) or (Streams^.Kernel = nil) or (Streams^.DeviceAddresses = nil) or
     (Streams^.Queues = nil) or (Streams^.Bounce = nil) then
    Result := ErrorOutOfMemory
  else
    for Index := 1 to Streams^.PageCount do
    begin
      Physical := Streams^.Section^.Pages[Index - 1];
      Streams^.Kernel[Index - 1] := PhysicalToVirtual(Physical);
      if Streams^.Dma = nil then
        Streams^.DeviceAddresses[Index - 1] := Physical
      else if not MapDmaPhysical(Streams^.Dma^, Physical, PageBytes, DmaMapBidirectional,
         Streams^.DeviceAddresses[Index - 1]) then
      begin
        Streams^.DeviceAddresses[Index - 1] := 0;
        Result := ErrorOutOfMemory;
        Break;
      end;
    end;
  if Result = ErrorNone then
  begin
    for Queue := 0 to MaximumQueues - 1 do
      Streams^.Queues^[Queue].Streams := Streams;
    Process := CurrentProcess;
    AcquireMutex(Process^.Lock);
    Handle := InsertHandle(Process^.Handles, HandleKindSection, Streams^.Section, 0);
    ReleaseMutex(Process^.Lock);
    if Handle < 0 then
      Result := ErrorTooManyHandles
    else
      Request.Section := Handle;
  end;
  if Result <> ErrorNone then
    UnmapPool(Streams);
  ReleaseMutex(Streams^.Use);
end;

{ The kernel's view of the pool at Offset (within one page). }
function PoolAddress(Streams: PUsbStreams; Offset: LongWord): PByte;
begin
  Result := PByte(Streams^.Kernel[Offset div PageBytes]) + Offset mod PageBytes;
end;

function PoolDeviceAddress(Streams: PUsbStreams; Offset: LongWord): QWord;
begin
  Result := Streams^.DeviceAddresses[Offset div PageBytes] + Offset mod PageBytes;
end;

procedure CopyWithPool(Streams: PUsbStreams; Offset: LongWord; Memory: PByte; Length: LongWord; ToPool: Boolean);
var
  Chunk: LongWord;
begin
  while Length > 0 do
  begin
    Chunk := PageBytes - Offset mod PageBytes;
    if Chunk > Length then
      Chunk := Length;
    if ToPool then
      CopyMemory(PoolAddress(Streams, Offset), Memory, Chunk)
    else
      CopyMemory(Memory, PoolAddress(Streams, Offset), Chunk);
    Inc(Offset, Chunk);
    Memory := Memory + Chunk;
    Dec(Length, Chunk);
  end;
end;

{ --- Queues (the lock held) --------------------------------------------------- }

function ResultEntry(const Transfer: TStreamTransfer; Status: LongInt): TAbiDriverRingEntry;
begin
  FillMemory(@Result, SizeOf(Result), 0);
  Result.RequestId := Transfer.RequestId;
  Result.Operation := Transfer.Operation;
  Result.Code := Transfer.Endpoint;
  Result.Status := Status;
  Result.Value := Int64(Transfer.Bytes);
  Result.Offset := Int64(Transfer.LastTime);
  Result.BufferOffset := Transfer.TableOffset;
  Result.BufferLength := LongWord(Transfer.Count) * SizeOf(TAbiUsbIsochronousPacket);
end;

{ If every packet of Transfer finished: its table written back, the
  slot freed, True with its completion in Entry. }
function TakeFinishedLocked(Streams: PUsbStreams; var Transfer: TStreamTransfer;
  out Entry: TAbiDriverRingEntry): Boolean;
var
  Index: Integer;
  Packet: TAbiUsbIsochronousPacket;
  Status: LongInt;
begin
  Result := Transfer.InUse and (Transfer.Finished >= Transfer.Count);
  if not Result then
    Exit;
  for Index := 0 to Transfer.Count - 1 do
  begin
    FillMemory(@Packet, SizeOf(Packet), 0);
    Packet.Offset := Transfer.Packets[Index].Offset;
    Packet.Length := Transfer.Packets[Index].Length;
    Packet.Actual := Transfer.Packets[Index].Actual;
    Packet.Status := Transfer.Packets[Index].Status;
    Packet.Frame := Transfer.Packets[Index].Frame;
    CopyToBusPool(Streams^.Relay, Transfer.TableOffset + LongWord(Index) * SizeOf(Packet), @Packet, SizeOf(Packet));
  end;
  Status := ErrorNone;
  if Transfer.Ending <> 0 then
    Status := Transfer.Ending;
  if Transfer.LastTime = 0 then
    Transfer.LastTime := ClockNanoseconds div 1000;
  Entry := ResultEntry(Transfer, Status);
  Transfer.InUse := False;
end;

{ Ends Transfer's packets not given yet with Why. }
procedure EndUngivenLocked(var Transfer: TStreamTransfer; Why: LongInt);
var
  Index: Integer;
begin
  if not Transfer.InUse then
    Exit;
  if Transfer.Ending = 0 then
    Transfer.Ending := Why;
  for Index := Transfer.Given to Transfer.Count - 1 do
  begin
    Transfer.Packets[Index].Status := Why;
    Transfer.Packets[Index].Actual := 0;
  end;
  Inc(Transfer.Finished, Transfer.Count - Transfer.Given);
  Transfer.Given := Transfer.Count;
end;

{ The oldest transfer of Queue with packets still to give, -1 if none. }
function NextToGiveLocked(Queue: PStreamQueue): Integer;
var
  Index: Integer;
begin
  Result := -1;
  for Index := 0 to QueueTransfers - 1 do
    if Queue^.Transfers[Index].InUse and (Queue^.Transfers[Index].Given < Queue^.Transfers[Index].Count) and
       ((Result < 0) or (Queue^.Transfers[Index].Serial < Queue^.Transfers[Result].Serial)) then
      Result := Index;
end;

{ --- The controller's routines (dispatch level) -------------------------------- }

function FindSerialLocked(Queue: PStreamQueue; Serial: LongWord): Integer;
var
  Index: Integer;
begin
  for Index := 0 to QueueTransfers - 1 do
    if Queue^.Transfers[Index].InUse and (Queue^.Transfers[Index].Serial = Serial) then
      Exit(Index);
  Result := -1;
end;

function NextStreamPacket(Context: Pointer; out Packet: TRelayIsochronousPacket): Boolean;
var
  Queue: PStreamQueue;
  Streams: PUsbStreams;
  PreviousLevel: TPriorityLevel;
  Slot: Integer;
  Transfer: ^TStreamTransfer;
  Offset: LongWord;
  Length: LongWord;
  First: LongWord;
begin
  FillMemory(@Packet, SizeOf(Packet), 0);
  Queue := PStreamQueue(Context);
  Streams := Queue^.Streams;
  Result := False;
  PreviousLevel := AcquireSpinLock(Streams^.Lock);
  Slot := -1;
  if Queue^.Open and not Streams^.Closing then
    Slot := NextToGiveLocked(Queue);
  if Slot >= 0 then
  begin
    Transfer := @Queue^.Transfers[Slot];
    Offset := Transfer^.Packets[Transfer^.Given].Offset;
    Length := Transfer^.Packets[Transfer^.Given].Length;
    First := PageBytes - Offset mod PageBytes;
    if First > Length then
      First := Length;
    Packet.PieceCount := 1;
    Packet.Address := PoolAddress(Streams, Offset);
    Packet.Physical[0] := Streams^.Section^.Pages[Offset div PageBytes] + Offset mod PageBytes;
    Packet.DeviceAddress[0] := PoolDeviceAddress(Streams, Offset);
    Packet.Length[0] := First;
    if First < Length then
    begin
      Packet.PieceCount := 2;
      Packet.Address2 := PoolAddress(Streams, Offset + First);
      Packet.Physical[1] := Streams^.Section^.Pages[(Offset + First) div PageBytes];
      Packet.DeviceAddress[1] := PoolDeviceAddress(Streams, Offset + First);
      Packet.Length[1] := Length - First;
    end;
    Packet.Tag := (QWord(Transfer^.Serial) shl 8) or LongWord(Transfer^.Given);
    Inc(Transfer^.Given);
    Result := True;
  end;
  ReleaseSpinLock(Streams^.Lock, PreviousLevel);
  if Result and Queue^.IsIn and (Streams^.Dma <> nil) then
    PrepareDmaFromDevice(Streams^.Dma^, Packet.Address, Packet.Length[0]);
end;

procedure StreamPacketDone(Context: Pointer; Tag: QWord; Status: TRelayPacketStatus; Length: LongWord);
var
  Queue: PStreamQueue;
  Streams: PUsbStreams;
  Relay: PRelay;
  PreviousLevel: TPriorityLevel;
  Serial: LongWord;
  Index: LongWord;
  Slot: Integer;
  Transfer: ^TStreamTransfer;
  Frame: LongWord;
  Entry: TAbiDriverRingEntry;
  Completed: Boolean;
begin
  Queue := PStreamQueue(Context);
  Streams := Queue^.Streams;
  Relay := Streams^.Relay;
  Frame := 0;
  if Assigned(Relay^.Usb.CurrentFrame) then
    Frame := Relay^.Usb.CurrentFrame(Relay^.Usb.Context);
  Serial := LongWord(Tag shr 8);
  Index := LongWord(Tag and $FF);
  Completed := False;
  PreviousLevel := AcquireSpinLock(Streams^.Lock);
  Slot := FindSerialLocked(Queue, Serial);
  if (Slot >= 0) and (Index < LongWord(Queue^.Transfers[Slot].Count)) then
  begin
    Transfer := @Queue^.Transfers[Slot];
    if Length > Transfer^.Packets[Index].Length then
      Length := Transfer^.Packets[Index].Length;
    if Queue^.IsIn and (Streams^.Dma <> nil) and (Length > 0) then
      FinishDmaFromDevice(Streams^.Dma^, PoolAddress(Streams, Transfer^.Packets[Index].Offset), Length);
    case Status of
      RelayPacketDone: Transfer^.Packets[Index].Status := ErrorNone;
      RelayPacketMissed: Transfer^.Packets[Index].Status := DriverUsbPacketMissed;
      RelayPacketFailed: Transfer^.Packets[Index].Status := ErrorIo;
    else
      Transfer^.Packets[Index].Status := ErrorInterrupted;
    end;
    if Status = RelayPacketMissed then
      Length := 0;
    Transfer^.Packets[Index].Actual := Length;
    Transfer^.Packets[Index].Frame := Frame;
    Inc(Transfer^.Bytes, Length);
    Inc(Transfer^.Finished);
    Transfer^.LastTime := ClockNanoseconds div 1000;
    Inc(Streams^.Packets);
    if Status in [RelayPacketMissed, RelayPacketFailed] then
      Inc(Streams^.PacketsLost);
    Completed := TakeFinishedLocked(Streams, Transfer^, Entry);
  end;
  ReleaseSpinLock(Streams^.Lock, PreviousLevel);
  if Completed then
    CompleteBusEntry(Relay, Entry);
end;

const
  StreamRoutines: TRelayIsochronousRoutines = (
    NextPacket: @NextStreamPacket;
    PacketDone: @StreamPacketDone);

{ --- Transfers (the bus thread) ------------------------------------------------ }

procedure CompleteNow(Relay: PRelay; const Entry: TAbiDriverRingEntry; Status: LongInt);
var
  Done: TAbiDriverRingEntry;
begin
  FillMemory(@Done, SizeOf(Done), 0);
  Done.RequestId := Entry.RequestId;
  Done.Operation := Entry.Operation;
  Done.Code := Entry.Code;
  Done.Status := Status;
  Done.BufferOffset := Entry.BufferOffset;
  Done.BufferLength := Entry.BufferLength;
  CompleteBusEntry(Relay, Done);
end;

function QueueOfEndpoint(Streams: PUsbStreams; Endpoint: Byte): PStreamQueue;
var
  Index: Integer;
begin
  if Streams^.Queues <> nil then
    for Index := 0 to MaximumQueues - 1 do
      if Streams^.Queues^[Index].Open and (Streams^.Queues^[Index].Endpoint = Endpoint) then
        Exit(@Streams^.Queues^[Index]);
  Result := nil;
end;

procedure TakeIsochronousTransfer(Relay: PRelay; const Entry: TAbiDriverRingEntry);
var
  Streams: PUsbStreams;
  Queue: PStreamQueue;
  Count: Int64;
  Table: array[0..DriverUsbIsochronousMaximumPackets - 1] of TAbiUsbIsochronousPacket;
  Index: Integer;
  Slot: Integer;
  Status: LongInt;
  Transfer: ^TStreamTransfer;
  PreviousLevel: TPriorityLevel;
  Endpoint: Byte;
begin
  Streams := StreamsOf(Relay);
  Endpoint := Byte(Entry.Code);
  Count := Entry.Value;
  if (Streams = nil) or (Streams^.Section = nil) then
    begin
    CompleteNow(Relay, Entry, ErrorInvalidArgument);
    Exit;
  end;
  if (Count < 1) or (Count > DriverUsbIsochronousMaximumPackets) or
     (Entry.BufferLength < LongWord(Count) * SizeOf(TAbiUsbIsochronousPacket)) then
    begin
    CompleteNow(Relay, Entry, ErrorInvalidArgument);
    Exit;
  end;
  AcquireMutex(Streams^.Use);
  Queue := QueueOfEndpoint(Streams, Endpoint);
  Status := ErrorNone;
  if (Queue = nil) or (Queue^.IsIn <> (Entry.Operation = DriverUsbIsochronousIn)) then
    Status := ErrorInvalidArgument
  else
  begin
    CopyFromBusPool(Relay, Entry.BufferOffset, @Table[0], LongWord(Count) * SizeOf(TAbiUsbIsochronousPacket));
    for Index := 0 to Integer(Count) - 1 do
      if Status = ErrorNone then
        Status := CheckUsbIsochronousPacket(Table[Index].Offset, Table[Index].Length, Streams^.PoolBytes,
          Queue^.IntervalBytes, Queue^.IsIn);
  end;
  if Status <> ErrorNone then
  begin
    ReleaseMutex(Streams^.Use);
    begin
    CompleteNow(Relay, Entry, Status);
    Exit;
  end;
  end;
  PreviousLevel := AcquireSpinLock(Streams^.Lock);
  Slot := -1;
  for Index := 0 to QueueTransfers - 1 do
    if not Queue^.Transfers[Index].InUse then
    begin
      Slot := Index;
      Break;
    end;
  if Slot >= 0 then
  begin
    Transfer := @Queue^.Transfers[Slot];
    FillMemory(Transfer, SizeOf(Transfer^), 0);
    Inc(Queue^.NextSerial);
    { Serials fit the tag's upper bits (wrapping is fine: only
      transfers in the queue are looked for). }
    Queue^.NextSerial := Queue^.NextSerial and $FFFFFF;
    Transfer^.InUse := True;
    Transfer^.Serial := Queue^.NextSerial;
    Transfer^.RequestId := Entry.RequestId;
    Transfer^.Operation := Entry.Operation;
    Transfer^.Endpoint := Endpoint;
    Transfer^.TableOffset := Entry.BufferOffset;
    Transfer^.Count := Integer(Count);
    Transfer^.Deadline := Entry.Deadline;
    for Index := 0 to Integer(Count) - 1 do
    begin
      Transfer^.Packets[Index].Offset := Table[Index].Offset;
      Transfer^.Packets[Index].Length := Table[Index].Length;
    end;
  end;
  ReleaseSpinLock(Streams^.Lock, PreviousLevel);
  ReleaseMutex(Streams^.Use);
  if Slot < 0 then
    begin
    CompleteNow(Relay, Entry, ErrorBusy);
    Exit;
  end;
  Relay^.Usb.StartIsochronous(Relay^.Usb.Context);
end;

{ Closes Queue's stream: what was in flight finished stopped, what was
  not given ends Why; completions go out. Use held. }
procedure CloseQueue(Streams: PUsbStreams; Queue: PStreamQueue; Why: LongInt);
var
  Relay: PRelay;
  PreviousLevel: TPriorityLevel;
  Index: Integer;
  Entries: array[0..QueueTransfers - 1] of TAbiDriverRingEntry;
  Count: Integer;
begin
  Relay := Streams^.Relay;
  PreviousLevel := AcquireSpinLock(Streams^.Lock);
  for Index := 0 to QueueTransfers - 1 do
    EndUngivenLocked(Queue^.Transfers[Index], Why);
  ReleaseSpinLock(Streams^.Lock, PreviousLevel);
  Relay^.Usb.CloseIsochronous(Relay^.Usb.Context, Queue^.Endpoint);
  Count := 0;
  PreviousLevel := AcquireSpinLock(Streams^.Lock);
  Queue^.Open := False;
  for Index := 0 to QueueTransfers - 1 do
    if Queue^.Transfers[Index].InUse then
    begin
      { Closing finished everything given; anything left is lost. }
      Queue^.Transfers[Index].Finished := Queue^.Transfers[Index].Count;
      if TakeFinishedLocked(Streams, Queue^.Transfers[Index], Entries[Count]) then
        Inc(Count);
    end;
  ReleaseSpinLock(Streams^.Lock, PreviousLevel);
  for Index := 0 to Count - 1 do
    CompleteBusEntry(Relay, Entries[Index]);
end;

{ A queue for Endpoint; nil if none is free or Endpoint has one. }
function FreeQueue(Streams: PUsbStreams; Endpoint: Byte): PStreamQueue;
var
  Index: Integer;
begin
  Result := nil;
  if Streams^.Queues = nil then
    Exit;
  for Index := 0 to MaximumQueues - 1 do
    if Streams^.Queues^[Index].Open and (Streams^.Queues^[Index].Endpoint = Endpoint) then
      Exit(nil);
  for Index := 0 to MaximumQueues - 1 do
    if not Streams^.Queues^[Index].Open then
      Exit(@Streams^.Queues^[Index]);
end;

{ Opens the isochronous endpoints of Setting of InterfaceNumber. }
function OpenSettingStreams(Streams: PUsbStreams; InterfaceNumber, Setting: Byte): LongInt;
var
  Relay: PRelay;
  Data: PByte;
  Length: LongWord;
  Endpoints: TUsbSettingEndpoints;
  Index: Integer;
  Endpoint: ^TUsbSettingEndpoint;
  Queue: PStreamQueue;
  IsIn: Boolean;
  Limit: Integer;
begin
  Relay := Streams^.Relay;
  Result := ErrorNone;
  if not Assigned(Relay^.Usb.Configuration) or not Relay^.Usb.Configuration(Relay^.Usb.Context, Data, Length) or
     not FindUsbSettingEndpoints(Data, Length, InterfaceNumber, Setting, Endpoints) then
    Exit(ErrorInvalidArgument);
  for Index := 0 to Endpoints.Count - 1 do
  begin
    Endpoint := @Endpoints.Endpoints[Index];
    if (Endpoint^.Attributes and 3) <> GrantUsbEndpointIsochronous then
      Continue;
    { Isochronous endpoints need the stream pool. }
    if Streams^.Section = nil then
      Exit(ErrorInvalidArgument);
    IsIn := (Endpoint^.Address and $80) <> 0;
    Queue := FreeQueue(Streams, Endpoint^.Address);
    if Queue = nil then
      Exit(ErrorBusy);
    FillMemory(@Queue^.Transfers[0], SizeOf(Queue^.Transfers), 0);
    Queue^.Endpoint := Endpoint^.Address;
    Queue^.InterfaceNumber := InterfaceNumber;
    Queue^.IsIn := IsIn;
    Queue^.IntervalBytes := UsbIntervalBytes(Endpoint^.RawMaximumPacket);
    Limit := InPacketsQueued;
    Result := Relay^.Usb.OpenIsochronous(Relay^.Usb.Context, Endpoint^.Address, Endpoint^.RawMaximumPacket,
      Endpoint^.Interval, Limit, StreamRoutines, Queue);
    if Result <> ErrorNone then
      Exit;
    Queue^.Open := True;
  end;
end;

procedure CloseInterfaceStreams(Streams: PUsbStreams; InterfaceNumber: Byte; Why: LongInt);
var
  Index: Integer;
begin
  if Streams^.Queues = nil then
    Exit;
  for Index := 0 to MaximumQueues - 1 do
    if Streams^.Queues^[Index].Open and (Streams^.Queues^[Index].InterfaceNumber = InterfaceNumber) then
      CloseQueue(Streams, @Streams^.Queues^[Index], Why);
end;

procedure TakeSetInterface(Relay: PRelay; const Entry: TAbiDriverRingEntry);
var
  Streams: PUsbStreams;
  InterfaceNumber: Byte;
  Setting: Byte;
  Status: LongInt;
  Slot: Integer;
begin
  Streams := StreamsOf(Relay);
  InterfaceNumber := Byte(Entry.Code and $FF);
  Setting := Byte((Entry.Code shr 8) and $FF);
  if (Streams = nil) or not Assigned(Relay^.Usb.SetInterface) then
    begin
    CompleteNow(Relay, Entry, ErrorUnsupported);
    Exit;
  end;
  Status := CheckUsbSetInterface(Streams^.Granted, InterfaceNumber, Setting);
  AddTraceEntry(Relay^.Trace, RelayTraceGrantCall, DriverUsbSetInterface, Entry.RequestId, Entry.Code, Status, 0);
  if Status <> ErrorNone then
    begin
    CompleteNow(Relay, Entry, Status);
    Exit;
  end;
  AcquireMutex(Streams^.Use);
  if Streams^.Closing then
    Status := ErrorNoDevice
  else
  begin
    Slot := GrantedSlot(Streams, InterfaceNumber);
    CloseInterfaceStreams(Streams, InterfaceNumber, ErrorInterrupted);
    if Slot <= High(Streams^.Settings) then
      Streams^.Settings[Slot] := 0;
    Status := OpenSettingStreams(Streams, InterfaceNumber, Setting);
    if Status = ErrorNone then
      Status := Relay^.Usb.SetInterface(Relay^.Usb.Context, InterfaceNumber, Setting);
    if Status = ErrorNone then
    begin
      if Slot <= High(Streams^.Settings) then
        Streams^.Settings[Slot] := Setting;
    end
    else
      { Nothing of the new setting stays open. }
      CloseInterfaceStreams(Streams, InterfaceNumber, ErrorInterrupted);
  end;
  ReleaseMutex(Streams^.Use);
  CompleteNow(Relay, Entry, Status);
end;

procedure TakeStreamBulk(Relay: PRelay; const Entry: TAbiDriverRingEntry);
var
  Streams: PUsbStreams;
  Status: LongInt;
  Moved: LongWord;
  IsIn: Boolean;
  Done: TAbiDriverRingEntry;
begin
  Streams := StreamsOf(Relay);
  if (Streams = nil) or (Streams^.Section = nil) then
    begin
    CompleteNow(Relay, Entry, ErrorInvalidArgument);
    Exit;
  end;
  IsIn := Entry.Operation = DriverUsbBulkIn;
  if (Entry.BufferLength = 0) or (Entry.BufferLength > DriverUsbStreamTransferMaximum) or
     (Entry.BufferOffset >= Streams^.PoolBytes) or (Entry.BufferLength > Streams^.PoolBytes - Entry.BufferOffset) then
    begin
    CompleteNow(Relay, Entry, ErrorInvalidArgument);
    Exit;
  end;
  { The endpoint's checks are those of any bulk transfer (its length
    aside). }
  Status := CheckUsbTransfer(BusDescription(Relay)^, Entry.Operation, Byte(Entry.Code), 1);
  if Status <> ErrorNone then
    begin
    CompleteNow(Relay, Entry, Status);
    Exit;
  end;
  Moved := 0;
  AcquireMutex(Streams^.Use);
  if Streams^.Closing then
    Status := ErrorNoDevice
  else
  begin
    if not IsIn then
      CopyWithPool(Streams, Entry.BufferOffset, Streams^.Bounce, Entry.BufferLength, False);
    Status := Relay^.Usb.Bulk(Relay^.Usb.Context, Byte(Entry.Code), Streams^.Bounce, Entry.BufferLength, Moved);
    if Moved > Entry.BufferLength then
      Moved := Entry.BufferLength;
    if IsIn and (Status = ErrorNone) and (Moved > 0) then
      CopyWithPool(Streams, Entry.BufferOffset, Streams^.Bounce, Moved, True);
  end;
  ReleaseMutex(Streams^.Use);
  FillMemory(@Done, SizeOf(Done), 0);
  Done.RequestId := Entry.RequestId;
  Done.Operation := Entry.Operation;
  Done.Flags := Entry.Flags;
  Done.Code := Entry.Code;
  Done.Status := Status;
  Done.Value := Moved;
  Done.Offset := Int64(ClockNanoseconds div 1000);
  Done.BufferOffset := Entry.BufferOffset;
  Done.BufferLength := Entry.BufferLength;
  CompleteBusEntry(Relay, Done);
end;

{ Ends, with Why, the transfers that Matches picks; completes those
  that finish by it. }
procedure EndTransfers(Streams: PUsbStreams; RequestId: QWord; ByRequest: Boolean; Now: QWord; Why: LongInt;
  out Found: Boolean);
var
  PreviousLevel: TPriorityLevel;
  Queue: Integer;
  Index: Integer;
  Transfer: ^TStreamTransfer;
  Entries: array[0..QueueTransfers - 1] of TAbiDriverRingEntry;
  Count: Integer;
  Picked: Boolean;
begin
  Found := False;
  if Streams^.Queues = nil then
    Exit;
  { A queue at a time, its completions sent before the next. }
  for Queue := 0 to MaximumQueues - 1 do
  begin
    Count := 0;
    PreviousLevel := AcquireSpinLock(Streams^.Lock);
    for Index := 0 to QueueTransfers - 1 do
    begin
      Transfer := @Streams^.Queues^[Queue].Transfers[Index];
      if not Transfer^.InUse then
        Continue;
      if ByRequest then
        Picked := Transfer^.RequestId = RequestId
      else if Why = ErrorTimedOut then
        Picked := (Transfer^.Deadline <> 0) and (Now > Transfer^.Deadline) and (Transfer^.Ending = 0)
      else
        Picked := Transfer^.Ending <> Why;
      if not Picked then
        Continue;
      Found := True;
      EndUngivenLocked(Transfer^, Why);
      if TakeFinishedLocked(Streams, Transfer^, Entries[Count]) then
        Inc(Count);
    end;
    ReleaseSpinLock(Streams^.Lock, PreviousLevel);
    for Index := 0 to Count - 1 do
      CompleteBusEntry(Streams^.Relay, Entries[Index]);
  end;
end;

function CancelStreamTransfer(Relay: PRelay; RequestId: QWord): Boolean;
var
  Streams: PUsbStreams;
begin
  Result := False;
  Streams := StreamsOf(Relay);
  if Streams <> nil then
    EndTransfers(Streams, RequestId, True, 0, ErrorInterrupted, Result);
end;

procedure SweepUsbStreams(Relay: PRelay; Now: QWord; Gone: Boolean);
var
  Streams: PUsbStreams;
  Found: Boolean;
begin
  Streams := StreamsOf(Relay);
  if (Streams = nil) or (Streams^.Queues = nil) then
    Exit;
  if Gone then
    EndTransfers(Streams, 0, False, Now, ErrorNoDevice, Found)
  else
    EndTransfers(Streams, 0, False, Now, ErrorTimedOut, Found);
end;

procedure CloseUsbStreams(Relay: PRelay);
var
  Streams: PUsbStreams;
  Index: Integer;
begin
  Streams := StreamsOf(Relay);
  if Streams = nil then
    Exit;
  AcquireMutex(Streams^.Use);
  Streams^.Closing := True;
  if Streams^.Queues <> nil then
    for Index := 0 to MaximumQueues - 1 do
      if Streams^.Queues^[Index].Open then
        CloseQueue(Streams, @Streams^.Queues^[Index], ErrorInterrupted);
  { The next instance starts where a new driver would. }
  for Index := 0 to Streams^.Granted.Count - 1 do
    if (Index <= High(Streams^.Settings)) and (Streams^.Settings[Index] <> 0) then
    begin
      if not Relay^.Usb.IsGone(Relay^.Usb.Context) then
        Relay^.Usb.SetInterface(Relay^.Usb.Context, Streams^.Granted.Numbers[Index], 0);
      Streams^.Settings[Index] := 0;
    end;
  UnmapPool(Streams);
  ReleaseMutex(Streams^.Use);
end;

end.
