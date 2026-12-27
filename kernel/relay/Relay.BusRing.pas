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
  The bus ring of a USB interface grant (docs/architecture/
  driver-framework-user-mode.md, "Bus grants"): the driver host submits
  transfers, the kernel carries them out on the interface and completes
  them, in a ring section of the host's that the host asked for with
  ControlGrantUsbOpenRing.

  A thread of the ring's ("RelayBus", the node's) takes submissions,
  checks each (Relay.UsbPolicy, the pool range) and

    - control, interrupt OUT, bulk transfers and clearing a halt: does
      them one after the other through the interface's backend, with
      the data copied between the pool and a bounce page, and completes
      each;
    - bulk IN reads in the ring's pool (1.3), where the backend can
      (StartBulkReads): as interrupt IN reads, the endpoint read over
      and over from the first read on, but nothing dropped: once
      BulkHoldAt transfers wait for reads (or while no instance has the
      ring) the endpoint is held, the device keeping its data, and
      released when reads have taken them;
    - interrupt IN reads: starts the endpoint's reports the first time
      (they then run for the device's life) and keeps the read waiting.
      Each report completes the oldest waiting read of its endpoint at
      once, in the report handler (dispatch level: the report is copied
      into the pool, the completion put in the ring, the host's event
      signalled), stamped with when it came (the completion's Offset,
      microseconds). A report that finds no read waiting is kept (up to
      QueuedReportLimit, the oldest dropped and counted) for the next
      read, which completes with it at once, stamped 0 (it waited:
      no latency is measured from it); a new instance of the driver
      starts with none kept;
    - cancels: a read still waiting completes ErrorInterrupted; any
      other transfer is being carried out or done, and completes as it
      ends;
    - deadlines: a read still waiting at its deadline completes
      ErrorTimedOut.

  Once the device is gone (MarkBusGone), every waiting read and every
  later submission completes ErrorNoDevice. Completions that find the
  ring full (a host that stopped taking them) wait here, in order;
  submissions are taken only while fewer than a ring's worth are
  outstanding, so they always fit.

  The worker closes the ring when the instance ends (CloseBusRing): the
  thread is stopped and waited for (after the transfer it is carrying
  out, if any), nothing is completed any more, the ring's references
  and the bounce page go. The host's handles go with its process.

  The ring of an I2C device's or a HID collection's grant (U4:
  DriverBusI2cDevice, DriverBusHidCollection, opened with
  ControlGrantOpenBusRing) works the same way over the relay's
  TRelayBusBackend: each operation is checked and carried out by the
  backend (Relay.I2cDevices: transfers to the grant's own address;
  Relay.HidCollections: reports of the granted ids) one after the other,
  what the policy refuses completing ErrorAccessDenied and counted; its
  report operation (DriverHidInputReport) waits for reports as an
  interrupt IN read does, under endpoint 0.
}
unit Relay.BusRing;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls,
  Relay.Types;

{ The ring's state for Relay (a USB relay), kept with the relay. False
  if memory ran out. }
function InitializeBusState(Relay: PRelay): Boolean;
{ ControlGrantUsbOpenRing, in the host's thread: the ring section and
  its events as handles of the calling process. }
function OpenBusRing(Relay: PRelay; out Ring: TAbiGrantUsbRing): LongInt;
{ The instance ended (or the device went): everything stops. Worker. }
procedure CloseBusRing(Relay: PRelay);
{ The device went away: what waits fails, what comes fails. }
procedure MarkBusGone(Relay: PRelay);
procedure ReadBusCounters(Relay: PRelay; out Transfers, Failed, Dropped: QWord);
{ For Relay.UsbStreams: the grant's description (as the ring opened);
  the ring's pool; a completion put in the ring (any level up to
  dispatch; nothing once the ring is closed). }
function BusDescription(Relay: PRelay): PAbiGrantUsbDescription;
procedure CopyToBusPool(Relay: PRelay; Offset: LongWord; Source: Pointer; Length: LongWord);
procedure CopyFromBusPool(Relay: PRelay; Offset: LongWord; Destination: Pointer; Length: LongWord);
procedure CompleteBusEntry(Relay: PRelay; const Entry: TAbiDriverRingEntry);

implementation

uses
  Runtime.Memory,
  DriverRings,
  Memory.Layout,
  Memory.KernelHeap,
  Kernel.Clock,
  Kernel.Events,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.Scheduler,
  Kernel.LedgerOwners,
  Kernel.Mutex,
  Objects.Manager,
  Objects.Sections,
  Objects.Events,
  Processes.Handles,
  Processes.Process,
  Processes.Thread,
  Relay.UsbPolicy,
  Relay.UsbStreams,
  Relay.Trace;

const
  MaximumPending = DriverRingEntries;
  QueuedReportLimit = 16;
  QueuedReportBytes = 1024;
  { A bulk stream is held once this many transfers wait, and released
    when no more than BulkReleaseAt do. }
  BulkHoldAt = QueuedReportLimit - 2;
  BulkReleaseAt = QueuedReportLimit div 2;
  PoolPages = DriverRingPoolBytes div 4096;
  BusThreadPriority = 14;
  TickMilliseconds = 50;
  WaitStepMilliseconds = 2;

type
  TPendingRead = record
    InUse: Boolean;
    Endpoint: Byte;
    { The read's operation (DriverUsbInterruptIn, DriverUsbBulkIn, or a
      bus backend's report operation) and code, as its completion
      carries them. }
    Operation: Word;
    Code: QWord;
    RequestId: QWord;
    Serial: QWord;
    BufferOffset: LongWord;
    BufferLength: LongWord;
    Deadline: QWord;
  end;

  TQueuedReport = record
    Endpoint: Byte;
    Length: LongWord;
    Time: QWord;
    Data: array[0..QueuedReportBytes - 1] of Byte;
  end;

  PRelayBusRing = ^TRelayBusRing;
  TRelayBusRing = record
    Relay: PRelay;
    { Guards everything below; the report handler takes it at dispatch
      level. }
    Lock: TSpinLock;
    IsOpen: Boolean;
    IsGone: Boolean;
    Stopping: Boolean;
    Section: PSectionObject;
    SubmitEvent: PEventObject;
    CompleteEvent: PEventObject;
    Submission: TDriverRingView;
    Completion: TDriverRingView;
    Pool: array[0..PoolPages - 1] of PByte;
    Pending: array[0..MaximumPending - 1] of TPendingRead;
    PendingCount: LongWord;
    NextSerial: QWord;
    { Completions the full ring had no room for, oldest first. }
    Overflow: array[0..MaximumPending - 1] of TAbiDriverRingEntry;
    OverflowCount: LongWord;
    { Transfers taken and not yet completed (the one carried out). }
    InFlight: LongWord;
    Queued: array[0..QueuedReportLimit - 1] of TQueuedReport;
    QueuedHead: LongWord;
    QueuedCount: LongWord;
    Bounce: PByte;
    Description: TAbiGrantUsbDescription;
    { The thread's wake-up, and its end. }
    Wake: TEvent;
    ThreadEnded: TEvent;
    ThreadRunning: Boolean;
    Transfers: QWord;
    TransfersFailed: QWord;
    ReportsDropped: QWord;
    { IN endpoints read over and over as bulk streams, and those held
      (bit: endpoint number). }
    BulkEndpoints: LongWord;
    HeldEndpoints: LongWord;
  end;

function RingOf(Relay: PRelay): PRelayBusRing;
begin
  Result := PRelayBusRing(Relay^.Bus);
end;

function InitializeBusState(Relay: PRelay): Boolean;
var
  Ring: PRelayBusRing;
begin
  if Relay^.Bus = nil then
    Relay^.Bus := AllocateZeroedKernelMemory(SizeOf(TRelayBusRing))
  else
    FillMemory(Relay^.Bus, SizeOf(TRelayBusRing), 0);
  Ring := RingOf(Relay);
  Result := Ring <> nil;
  if not Result then
    Exit;
  Ring^.Relay := Relay;
  InitializeSpinLock(Ring^.Lock);
  InitializeEvent(Ring^.Wake, EventKindSynchronization, False);
  InitializeEvent(Ring^.ThreadEnded, EventKindNotification, True);
  Result := InitializeUsbStreams(Relay);
end;

procedure ReadBusCounters(Relay: PRelay; out Transfers, Failed, Dropped: QWord);
var
  Ring: PRelayBusRing;
begin
  Ring := RingOf(Relay);
  Transfers := 0;
  Failed := 0;
  Dropped := 0;
  if Ring = nil then
    Exit;
  Transfers := Ring^.Transfers;
  Failed := Ring^.TransfersFailed;
  Dropped := Ring^.ReportsDropped;
end;

{ --- The pool ----------------------------------------------------------- }

procedure CopyToPool(Ring: PRelayBusRing; Offset: LongWord; Source: Pointer; Length: LongWord);
var
  Chunk: LongWord;
begin
  while Length > 0 do
  begin
    Chunk := 4096 - (Offset mod 4096);
    if Chunk > Length then
      Chunk := Length;
    CopyMemory(Ring^.Pool[Offset div 4096] + Offset mod 4096, Source, Chunk);
    Inc(Offset, Chunk);
    Source := PByte(Source) + Chunk;
    Dec(Length, Chunk);
  end;
end;

procedure CopyFromPool(Ring: PRelayBusRing; Offset: LongWord; Destination: Pointer; Length: LongWord);
var
  Chunk: LongWord;
begin
  while Length > 0 do
  begin
    Chunk := 4096 - (Offset mod 4096);
    if Chunk > Length then
      Chunk := Length;
    CopyMemory(Destination, Ring^.Pool[Offset div 4096] + Offset mod 4096, Chunk);
    Inc(Offset, Chunk);
    Destination := PByte(Destination) + Chunk;
    Dec(Length, Chunk);
  end;
end;

{ --- Completing (the lock held) ----------------------------------------- }

{ True if the host's event is owed a signal. }
function PutCompletionLocked(Ring: PRelayBusRing; const Entry: TAbiDriverRingEntry): Boolean;
begin
  Result := False;
  if not Ring^.IsOpen then
    Exit;
  if Ring^.InFlight > 0 then
    Dec(Ring^.InFlight);
  Inc(Ring^.Transfers);
  if Entry.Status <> ErrorNone then
    Inc(Ring^.TransfersFailed);
  if (Ring^.OverflowCount = 0) and (PutEntry(Ring^.Completion, Entry) = RingPut) then
    Exit(ConsumerWantsSignal(Ring^.Completion));
  if Ring^.OverflowCount < MaximumPending then
  begin
    Ring^.Overflow[Ring^.OverflowCount] := Entry;
    Inc(Ring^.OverflowCount);
  end;
end;

function FlushOverflowLocked(Ring: PRelayBusRing): Boolean;
var
  Sent: LongWord;
begin
  Result := False;
  Sent := 0;
  while (Sent < Ring^.OverflowCount) and (PutEntry(Ring^.Completion, Ring^.Overflow[Sent]) = RingPut) do
    Inc(Sent);
  if Sent = 0 then
    Exit;
  if Sent < Ring^.OverflowCount then
    Move(Ring^.Overflow[Sent], Ring^.Overflow[0], (Ring^.OverflowCount - Sent) * SizeOf(TAbiDriverRingEntry));
  Dec(Ring^.OverflowCount, Sent);
  Result := ConsumerWantsSignal(Ring^.Completion);
end;

function Completion(const Submitted: TAbiDriverRingEntry; Status: LongInt; Moved: Int64): TAbiDriverRingEntry;
begin
  FillMemory(@Result, SizeOf(Result), 0);
  Result.RequestId := Submitted.RequestId;
  Result.Operation := Submitted.Operation;
  Result.Code := Submitted.Code;
  Result.Status := Status;
  Result.Value := Moved;
  Result.BufferOffset := Submitted.BufferOffset;
  Result.BufferLength := Submitted.BufferLength;
end;

procedure SignalHost(Ring: PRelayBusRing);
begin
  if Ring^.CompleteEvent <> nil then
    SignalEvent(Ring^.CompleteEvent^.Event);
end;

{ Completes the waiting read Index with Data. }
function CompleteReadLocked(Ring: PRelayBusRing; Index: LongWord; Data: PByte; Length: LongWord;
  Time: QWord): Boolean;
var
  Entry: TAbiDriverRingEntry;
  Read: ^TPendingRead;
begin
  Read := @Ring^.Pending[Index];
  if Length > Read^.BufferLength then
    Length := Read^.BufferLength;
  CopyToPool(Ring, Read^.BufferOffset, Data, Length);
  FillMemory(@Entry, SizeOf(Entry), 0);
  Entry.RequestId := Read^.RequestId;
  Entry.Operation := Read^.Operation;
  Entry.Code := Read^.Code;
  Entry.Offset := Time;
  Entry.Status := ErrorNone;
  Entry.Value := Length;
  Entry.BufferOffset := Read^.BufferOffset;
  Entry.BufferLength := Read^.BufferLength;
  Read^.InUse := False;
  Dec(Ring^.PendingCount);
  Result := PutCompletionLocked(Ring, Entry);
end;

function FailReadLocked(Ring: PRelayBusRing; Index: LongWord; Status: LongInt): Boolean;
var
  Entry: TAbiDriverRingEntry;
  Read: ^TPendingRead;
begin
  Read := @Ring^.Pending[Index];
  FillMemory(@Entry, SizeOf(Entry), 0);
  Entry.RequestId := Read^.RequestId;
  Entry.Operation := Read^.Operation;
  Entry.Code := Read^.Code;
  Entry.Status := Status;
  Entry.BufferOffset := Read^.BufferOffset;
  Entry.BufferLength := Read^.BufferLength;
  Read^.InUse := False;
  Dec(Ring^.PendingCount);
  Result := PutCompletionLocked(Ring, Entry);
end;

{ The oldest read waiting on Endpoint, -1 if none. }
function OldestReadLocked(Ring: PRelayBusRing; Endpoint: Byte): LongInt;
var
  Index: LongInt;
begin
  Result := -1;
  for Index := 0 to MaximumPending - 1 do
    if Ring^.Pending[Index].InUse and (Ring^.Pending[Index].Endpoint = Endpoint) and
       ((Result < 0) or (Ring^.Pending[Index].Serial < Ring^.Pending[Result].Serial)) then
      Result := Index;
end;

{ --- Reports (dispatch level) -------------------------------------------- }

function EndpointBit(Endpoint: Byte): LongWord;
begin
  Result := LongWord(1) shl (Endpoint and $F);
end;

{ Inside the endpoint's report handler: no next read until released. }
procedure HoldBulkLocked(Ring: PRelayBusRing; Endpoint: Byte);
begin
  if (Ring^.HeldEndpoints and EndpointBit(Endpoint)) <> 0 then
    Exit;
  Ring^.HeldEndpoints := Ring^.HeldEndpoints or EndpointBit(Endpoint);
  if Assigned(Ring^.Relay^.Usb.HoldReports) then
    Ring^.Relay^.Usb.HoldReports(Ring^.Relay^.Usb.Context, Endpoint);
end;

{ The held bulk endpoints that may run again (their bits cleared);
  released by the caller once the lock is let go. }
function ReleasableLocked(Ring: PRelayBusRing; All: Boolean): LongWord;
begin
  Result := 0;
  if (Ring^.HeldEndpoints <> 0) and (All or (Ring^.QueuedCount <= BulkReleaseAt)) then
  begin
    Result := Ring^.HeldEndpoints;
    Ring^.HeldEndpoints := 0;
  end;
end;

procedure ReleaseEndpoints(Ring: PRelayBusRing; Endpoints: LongWord);
var
  Number: LongInt;
begin
  if (Endpoints = 0) or not Assigned(Ring^.Relay^.Usb.ReleaseReports) then
    Exit;
  for Number := 1 to 15 do
    if (Endpoints and (LongWord(1) shl Number)) <> 0 then
      Ring^.Relay^.Usb.ReleaseReports(Ring^.Relay^.Usb.Context, Byte($80 or Number));
end;

procedure KeepReportLocked(Ring: PRelayBusRing; Endpoint: Byte; Data: PByte; Length: LongWord; Time: QWord);
var
  Slot: LongWord;
begin
  if Length > QueuedReportBytes then
  begin
    Inc(Ring^.ReportsDropped);
    Exit;
  end;
  if Ring^.QueuedCount = QueuedReportLimit then
  begin
    Ring^.QueuedHead := (Ring^.QueuedHead + 1) mod QueuedReportLimit;
    Dec(Ring^.QueuedCount);
    Inc(Ring^.ReportsDropped);
  end;
  Slot := (Ring^.QueuedHead + Ring^.QueuedCount) mod QueuedReportLimit;
  Ring^.Queued[Slot].Endpoint := Endpoint;
  Ring^.Queued[Slot].Length := Length;
  Ring^.Queued[Slot].Time := Time;
  CopyMemory(@Ring^.Queued[Slot].Data[0], Data, Length);
  Inc(Ring^.QueuedCount);
  { A bulk stream loses nothing: the device keeps the rest. }
  if ((Ring^.BulkEndpoints and EndpointBit(Endpoint)) <> 0) and (Ring^.QueuedCount >= BulkHoldAt) then
    HoldBulkLocked(Ring, Endpoint);
end;

procedure TakeReport(Context: Pointer; Endpoint: Byte; Data: PByte; Length: LongWord);
var
  Ring: PRelayBusRing;
  PreviousLevel: TPriorityLevel;
  Index: LongInt;
  Signal: Boolean;
  Time: QWord;
begin
  Ring := PRelayBusRing(Context);
  Time := ClockNanoseconds div 1000;
  Signal := False;
  PreviousLevel := AcquireSpinLock(Ring^.Lock);
  if not Ring^.IsOpen and not Ring^.IsGone and ((Ring^.BulkEndpoints and EndpointBit(Endpoint)) <> 0) then
    { Between instances: the device keeps what comes next. }
    HoldBulkLocked(Ring, Endpoint)
  else if Ring^.IsOpen and not Ring^.IsGone then
  begin
    Index := OldestReadLocked(Ring, Endpoint);
    if Index >= 0 then
    begin
      { A waiting read is no transfer in flight: the completion counts
        one out. }
      Inc(Ring^.InFlight);
      Signal := CompleteReadLocked(Ring, LongWord(Index), Data, Length, Time);
    end
    else
      KeepReportLocked(Ring, Endpoint, Data, Length, Time);
  end;
  ReleaseSpinLock(Ring^.Lock, PreviousLevel);
  if Signal then
    SignalHost(Ring);
end;

{ --- The thread ---------------------------------------------------------- }

function PoolRangeOk(const Entry: TAbiDriverRingEntry): Boolean;
begin
  Result := (Entry.BufferLength = 0) or PoolRangeIsValid(Entry.BufferOffset, Entry.BufferLength, DriverRingPoolBytes);
end;

procedure Complete(Ring: PRelayBusRing; const Entry: TAbiDriverRingEntry);
var
  PreviousLevel: TPriorityLevel;
  Signal: Boolean;
begin
  PreviousLevel := AcquireSpinLock(Ring^.Lock);
  Signal := PutCompletionLocked(Ring, Entry);
  ReleaseSpinLock(Ring^.Lock, PreviousLevel);
  AddTraceEntry(Ring^.Relay^.Trace, RelayTraceRequestCompleted, Entry.Operation, Entry.RequestId, Entry.Value,
    Entry.Status, Entry.BufferLength);
  if Signal then
    SignalHost(Ring);
end;

procedure StartEndpointReports(Ring: PRelayBusRing; Endpoint: Byte; IsBulk: Boolean);
var
  Relay: PRelay;
  Bit: LongWord;
  Status: LongInt;
  PreviousLevel: TPriorityLevel;
begin
  Relay := Ring^.Relay;
  Bit := LongWord(1) shl (Endpoint and $F);
  if (Relay^.ReportsStarted and Bit) <> 0 then
    Exit;
  if Relay^.BusKind <> DriverBusUsbInterface then
    Status := Relay^.BusBackend.StartReports(Relay^.BusBackend.Context, @TakeReport, Ring)
  else if IsBulk then
  begin
    PreviousLevel := AcquireSpinLock(Ring^.Lock);
    Ring^.BulkEndpoints := Ring^.BulkEndpoints or Bit;
    ReleaseSpinLock(Ring^.Lock, PreviousLevel);
    Status := Relay^.Usb.StartBulkReads(Relay^.Usb.Context, Endpoint, @TakeReport, Ring);
  end
  else
    Status := Relay^.Usb.StartReports(Relay^.Usb.Context, Endpoint, @TakeReport, Ring);
  if Status = ErrorNone then
    Relay^.ReportsStarted := Relay^.ReportsStarted or Bit;
end;

{ The position (from the oldest) of the oldest kept report of Endpoint,
  -1 if none. }
function FindKeptLocked(Ring: PRelayBusRing; Endpoint: Byte): LongInt;
var
  Position: LongWord;
begin
  Position := 0;
  while Position < Ring^.QueuedCount do
  begin
    if Ring^.Queued[(Ring^.QueuedHead + Position) mod QueuedReportLimit].Endpoint = Endpoint then
      Exit(LongInt(Position));
    Inc(Position);
  end;
  Result := -1;
end;

{ Takes the kept report at Position out; the ones after it move up. }
procedure DropKeptLocked(Ring: PRelayBusRing; Position: LongWord);
begin
  while Position + 1 < Ring^.QueuedCount do
  begin
    Ring^.Queued[(Ring^.QueuedHead + Position) mod QueuedReportLimit] :=
      Ring^.Queued[(Ring^.QueuedHead + Position + 1) mod QueuedReportLimit];
    Inc(Position);
  end;
  Dec(Ring^.QueuedCount);
end;

{ An interrupt IN read: a kept report answers it at once, or it waits. }
procedure TakeRead(Ring: PRelayBusRing; const Entry: TAbiDriverRingEntry);
var
  PreviousLevel: TPriorityLevel;
  Index: LongInt;
  Slot: LongWord;
  Kept: LongInt;
  Signal: Boolean;
  Endpoint: Byte;
  Releasable: LongWord;
begin
  if Ring^.Relay^.BusKind = DriverBusUsbInterface then
    Endpoint := Byte(Entry.Code)
  else
    Endpoint := 0;
  Releasable := 0;
  StartEndpointReports(Ring, Endpoint, Entry.Operation = DriverUsbBulkIn);
  Signal := False;
  PreviousLevel := AcquireSpinLock(Ring^.Lock);
  Index := -1;
  for Kept := 0 to MaximumPending - 1 do
    if not Ring^.Pending[Kept].InUse then
    begin
      Index := Kept;
      Break;
    end;
  if Index >= 0 then
  begin
    Inc(Ring^.NextSerial);
    Ring^.Pending[Index].InUse := True;
    Ring^.Pending[Index].Endpoint := Endpoint;
    Ring^.Pending[Index].Operation := Entry.Operation;
    Ring^.Pending[Index].Code := Entry.Code;
    Ring^.Pending[Index].RequestId := Entry.RequestId;
    Ring^.Pending[Index].Serial := Ring^.NextSerial;
    Ring^.Pending[Index].BufferOffset := Entry.BufferOffset;
    Ring^.Pending[Index].BufferLength := Entry.BufferLength;
    Ring^.Pending[Index].Deadline := Entry.Deadline;
    Inc(Ring^.PendingCount);
    { It is waiting now, not carried out. }
    if Ring^.InFlight > 0 then
      Dec(Ring^.InFlight);
    { The oldest kept report of the endpoint, if any. }
    Kept := FindKeptLocked(Ring, Endpoint);
    if Kept >= 0 then
    begin
      Slot := (Ring^.QueuedHead + LongWord(Kept)) mod QueuedReportLimit;
      Inc(Ring^.InFlight);
      { Stamped 0: a report that waited for its read is no measure
        of interrupt to event latency. }
      Signal := CompleteReadLocked(Ring, LongWord(Index), @Ring^.Queued[Slot].Data[0], Ring^.Queued[Slot].Length, 0);
      DropKeptLocked(Ring, LongWord(Kept));
    end;
    Releasable := ReleasableLocked(Ring, False);
  end;
  ReleaseSpinLock(Ring^.Lock, PreviousLevel);
  ReleaseEndpoints(Ring, Releasable);
  if Index < 0 then
    Complete(Ring, Completion(Entry, ErrorBusy, 0))
  else if Signal then
    SignalHost(Ring);
end;

procedure TakeCancel(Ring: PRelayBusRing; RequestId: QWord);
var
  PreviousLevel: TPriorityLevel;
  Index: LongInt;
  Signal: Boolean;
begin
  Signal := False;
  PreviousLevel := AcquireSpinLock(Ring^.Lock);
  for Index := 0 to MaximumPending - 1 do
    if Ring^.Pending[Index].InUse and (Ring^.Pending[Index].RequestId = RequestId) then
    begin
      Inc(Ring^.InFlight);
      Signal := FailReadLocked(Ring, LongWord(Index), ErrorInterrupted);
      Break;
    end;
  { A cancel takes no place of its own. }
  if Ring^.InFlight > 0 then
    Dec(Ring^.InFlight);
  ReleaseSpinLock(Ring^.Lock, PreviousLevel);
  if Signal then
    SignalHost(Ring)
  else if Ring^.Relay^.BusKind = DriverBusUsbInterface then
    { An isochronous transfer, perhaps. }
    CancelStreamTransfer(Ring^.Relay, RequestId);
end;

{ An I2C or HID operation (Relay^.BusBackend), carried out now. }
procedure CarryOutOnBackend(Ring: PRelayBusRing; const Entry: TAbiDriverRingEntry);
var
  Relay: PRelay;
  Status: LongInt;
  Moved: LongWord;
begin
  Relay := Ring^.Relay;
  Moved := 0;
  if Entry.BufferLength > Relay^.BusBackend.MaximumTransfer then
    Status := ErrorInvalidArgument
  else
  begin
    if Entry.BufferLength > 0 then
      CopyFromPool(Ring, Entry.BufferOffset, Ring^.Bounce, Entry.BufferLength);
    Status := Relay^.BusBackend.CarryOut(Relay^.BusBackend.Context, Entry, Ring^.Bounce, Moved);
  end;
  if Status = ErrorAccessDenied then
  begin
    Inc(Relay^.Refused);
    AddTraceEntry(Relay^.Trace, RelayTraceGrantCall, Entry.Operation, Entry.RequestId, Int64(Entry.Code), Status, 0);
  end;
  if (Status <> ErrorNone) or (Moved > Entry.BufferLength) then
    Moved := 0;
  if Moved > 0 then
    CopyToPool(Ring, Entry.BufferOffset, Ring^.Bounce, Moved);
  Complete(Ring, Completion(Entry, Status, Moved));
end;

{ A submission of an I2C or HID grant's ring. }
procedure TakeBackendSubmission(Ring: PRelayBusRing; const Entry: TAbiDriverRingEntry; Gone: Boolean);
var
  Relay: PRelay;
  Status: LongInt;
begin
  Relay := Ring^.Relay;
  if (Entry.Flags and not DriverEntryKnownFlags) <> 0 then
    Complete(Ring, Completion(Entry, ErrorInvalidArgument, 0))
  else if ((Entry.Flags and DriverEntryStreamPool) <> 0) or not PoolRangeOk(Entry) then
    Complete(Ring, Completion(Entry, ErrorInvalidArgument, 0))
  else if Gone or Relay^.BusBackend.IsGone(Relay^.BusBackend.Context) then
    Complete(Ring, Completion(Entry, ErrorNoDevice, 0))
  else if (Relay^.BusBackend.ReportOperation <> 0) and (Entry.Operation = Relay^.BusBackend.ReportOperation) then
  begin
    Status := Relay^.BusBackend.CheckRead(Relay^.BusBackend.Context, Entry);
    if Status = ErrorAccessDenied then
      Inc(Relay^.Refused);
    if Status <> ErrorNone then
      Complete(Ring, Completion(Entry, Status, 0))
    else
      TakeRead(Ring, Entry);
  end
  else
    CarryOutOnBackend(Ring, Entry);
end;

{ A control, interrupt OUT, bulk transfer or clearing a halt, carried
  out now. }
procedure CarryOut(Ring: PRelayBusRing; const Entry: TAbiDriverRingEntry);
var
  Relay: PRelay;
  Status: LongInt;
  Moved: LongWord;
  Setup: TUsbSetupFields;
  IsIn: Boolean;
begin
  Relay := Ring^.Relay;
  Moved := 0;
  IsIn := False;
  if Entry.Operation = DriverUsbControl then
  begin
    Status := CheckStreamControl(Relay, Entry.Code, Entry.BufferLength);
    Setup := DecodeUsbSetup(Entry.Code);
    IsIn := (Setup.RequestType and $80) <> 0;
  end
  else
  begin
    Status := CheckUsbTransfer(Ring^.Description, Entry.Operation, Byte(Entry.Code), Entry.BufferLength);
    IsIn := Entry.Operation = DriverUsbBulkIn;
  end;
  if Status <> ErrorNone then
  begin
    AddTraceEntry(Relay^.Trace, RelayTraceGrantCall, Entry.Operation, Entry.RequestId, Int64(Entry.Code), Status, 0);
    Complete(Ring, Completion(Entry, Status, 0));
    Exit;
  end;
  if not IsIn and (Entry.BufferLength > 0) then
    CopyFromPool(Ring, Entry.BufferOffset, Ring^.Bounce, Entry.BufferLength);
  case Entry.Operation of
    DriverUsbControl:
      Status := Relay^.Usb.Control(Relay^.Usb.Context, Entry.Code, Ring^.Bounce, Moved);
    DriverUsbInterruptOut:
      begin
        Status := Relay^.Usb.InterruptOut(Relay^.Usb.Context, Byte(Entry.Code), Ring^.Bounce, Entry.BufferLength);
        if Status = ErrorNone then
          Moved := Entry.BufferLength;
      end;
    DriverUsbBulkIn, DriverUsbBulkOut:
      Status := Relay^.Usb.Bulk(Relay^.Usb.Context, Byte(Entry.Code), Ring^.Bounce, Entry.BufferLength, Moved);
    DriverUsbClearHalt:
      Status := Relay^.Usb.ClearHalt(Relay^.Usb.Context, Byte(Entry.Code));
  end;
  if Moved > Entry.BufferLength then
    Moved := Entry.BufferLength;
  if IsIn and (Status = ErrorNone) and (Moved > 0) then
    CopyToPool(Ring, Entry.BufferOffset, Ring^.Bounce, Moved);
  Complete(Ring, Completion(Entry, Status, Moved));
end;

{ Takes one submission (False: none, or no room for more). }
function TakeSubmission(Ring: PRelayBusRing): Boolean;
var
  PreviousLevel: TPriorityLevel;
  Entry: TAbiDriverRingEntry;
  Outcome: TRingTake;
  Gone: Boolean;
begin
  PreviousLevel := AcquireSpinLock(Ring^.Lock);
  if not Ring^.IsOpen or Ring^.Stopping or (Ring^.PendingCount + Ring^.OverflowCount + Ring^.InFlight >= MaximumPending) then
    Outcome := RingEmpty
  else
    Outcome := TakeEntry(Ring^.Submission, Entry);
  if Outcome = RingTaken then
    Inc(Ring^.InFlight);
  Gone := Ring^.IsGone;
  ReleaseSpinLock(Ring^.Lock, PreviousLevel);
  if Outcome = RingViolation then
  begin
    { The worker ends the host (it reads the failure on its next turn). }
    if Ring^.Relay^.PendingFailure = FailureNone then
      Ring^.Relay^.PendingFailure := FailureViolations;
    SignalEvent(Ring^.Relay^.Work);
  end;
  if Outcome <> RingTaken then
    Exit(False);
  Result := True;
  AddTraceEntry(Ring^.Relay^.Trace, RelayTraceRequestSubmitted, Entry.Operation, Entry.RequestId, Int64(Entry.Code),
    0, Entry.BufferLength);
  if Entry.Operation = DriverRequestCancel then
  begin
    TakeCancel(Ring, Entry.RequestId);
    Exit;
  end;
  if Ring^.Relay^.BusKind <> DriverBusUsbInterface then
  begin
    TakeBackendSubmission(Ring, Entry, Gone);
    Exit;
  end;
  if (Entry.Flags and not DriverEntryKnownFlags) <> 0 then
    Complete(Ring, Completion(Entry, ErrorInvalidArgument, 0))
  else if (Entry.Flags and DriverEntryStreamPool) <> 0 then
  begin
    { Its buffer is in the stream pool (Relay.UsbStreams checks it). }
    if Gone or Ring^.Relay^.Usb.IsGone(Ring^.Relay^.Usb.Context) then
      Complete(Ring, Completion(Entry, ErrorNoDevice, 0))
    else if Entry.Operation in [DriverUsbBulkIn, DriverUsbBulkOut] then
      TakeStreamBulk(Ring^.Relay, Entry)
    else
      Complete(Ring, Completion(Entry, ErrorInvalidArgument, 0));
  end
  else if not PoolRangeOk(Entry) then
    Complete(Ring, Completion(Entry, ErrorInvalidArgument, 0))
  else if Gone or Ring^.Relay^.Usb.IsGone(Ring^.Relay^.Usb.Context) then
    Complete(Ring, Completion(Entry, ErrorNoDevice, 0))
  else if Entry.Operation in [DriverUsbIsochronousIn, DriverUsbIsochronousOut] then
    TakeIsochronousTransfer(Ring^.Relay, Entry)
  else if Entry.Operation = DriverUsbSetInterface then
    TakeSetInterface(Ring^.Relay, Entry)
  else if (Entry.Operation = DriverUsbInterruptIn) or
          ((Entry.Operation = DriverUsbBulkIn) and Assigned(Ring^.Relay^.Usb.StartBulkReads)) then
  begin
    if CheckUsbTransfer(Ring^.Description, Entry.Operation, Byte(Entry.Code), Entry.BufferLength) <> ErrorNone then
      Complete(Ring, Completion(Entry, ErrorInvalidArgument, 0))
    else
      TakeRead(Ring, Entry);
  end
  else if Entry.Operation in [DriverUsbControl, DriverUsbInterruptOut, DriverUsbBulkIn, DriverUsbBulkOut,
    DriverUsbClearHalt] then
    CarryOut(Ring, Entry)
  else
    Complete(Ring, Completion(Entry, ErrorUnsupported, 0));
end;

{ Reads past their deadline, reads of a device gone; completions that
  waited for room. }
procedure SweepLocked(Ring: PRelayBusRing; Now: QWord; out Signal: Boolean);
var
  Index: LongWord;
begin
  Signal := FlushOverflowLocked(Ring);
  for Index := 0 to MaximumPending - 1 do
  begin
    if not Ring^.Pending[Index].InUse then
      Continue;
    if Ring^.IsGone then
    begin
      Inc(Ring^.InFlight);
      Signal := FailReadLocked(Ring, Index, ErrorNoDevice) or Signal;
    end
    else if (Ring^.Pending[Index].Deadline <> 0) and (Now > Ring^.Pending[Index].Deadline) then
    begin
      Inc(Ring^.InFlight);
      Signal := FailReadLocked(Ring, Index, ErrorTimedOut) or Signal;
    end;
  end;
end;

procedure BusThreadMain(Context: Pointer);
var
  Ring: PRelayBusRing;
  Events: array[0..1] of PEvent;
  Which: LongInt;
  Taken: LongWord;
  PreviousLevel: TPriorityLevel;
  Signal: Boolean;
  Timeout: QWord;
begin
  Ring := PRelayBusRing(Context);
  repeat
    Taken := 0;
    while (Taken < DriverRingBatch) and TakeSubmission(Ring) do
      Inc(Taken);
    PreviousLevel := AcquireSpinLock(Ring^.Lock);
    SweepLocked(Ring, UptimeMilliseconds, Signal);
    ReleaseSpinLock(Ring^.Lock, PreviousLevel);
    if Signal then
      SignalHost(Ring);
    if Ring^.Relay^.BusKind = DriverBusUsbInterface then
      SweepUsbStreams(Ring^.Relay, UptimeMilliseconds, Ring^.IsGone);
    if Ring^.Stopping then
      Break;
    Timeout := TickMilliseconds;
    if Taken = DriverRingBatch then
      Timeout := 0
    else if not PrepareToSleep(Ring^.Submission) then
      Timeout := 0;
    if Timeout > 0 then
    begin
      Events[0] := @Ring^.Wake;
      Events[1] := @Ring^.SubmitEvent^.Event;
      WaitForAnyEvent(@Events[0], 2, Timeout, False, Which);
    end;
    CancelSleep(Ring^.Submission);
  until Ring^.Stopping;
  SignalEvent(Ring^.ThreadEnded);
end;

{ --- For the streams ------------------------------------------------------ }

function BusDescription(Relay: PRelay): PAbiGrantUsbDescription;
begin
  Result := @RingOf(Relay)^.Description;
end;

procedure CopyToBusPool(Relay: PRelay; Offset: LongWord; Source: Pointer; Length: LongWord);
begin
  if PoolRangeIsValid(Offset, Length, DriverRingPoolBytes) then
    CopyToPool(RingOf(Relay), Offset, Source, Length);
end;

procedure CopyFromBusPool(Relay: PRelay; Offset: LongWord; Destination: Pointer; Length: LongWord);
begin
  if PoolRangeIsValid(Offset, Length, DriverRingPoolBytes) then
    CopyFromPool(RingOf(Relay), Offset, Destination, Length)
  else
    FillMemory(Destination, Length, 0);
end;

procedure CompleteBusEntry(Relay: PRelay; const Entry: TAbiDriverRingEntry);
begin
  Complete(RingOf(Relay), Entry);
end;

{ --- Opening and closing ------------------------------------------------- }

procedure MakeView(out View: TDriverRingView; Producer, Consumer, Sleeping: PLongWord; Entries: Pointer);
begin
  View.Producer := Producer;
  View.Consumer := Consumer;
  View.ConsumerSleeping := Sleeping;
  View.Entries := PAbiDriverRingEntry(Entries);
  View.EntryCount := DriverRingEntries;
  View.Mask := DriverRingEntries - 1;
  View.Local := 0;
end;

function PageOf(Section: PSectionObject; Index: QWord): PByte;
begin
  Result := PByte(PhysicalToVirtual(Section^.Pages[Index]));
end;

procedure DropObjects(Ring: PRelayBusRing);
begin
  if Ring^.SubmitEvent <> nil then
    DereferenceObject(Ring^.SubmitEvent);
  if Ring^.CompleteEvent <> nil then
    DereferenceObject(Ring^.CompleteEvent);
  if Ring^.Section <> nil then
    DereferenceObject(Ring^.Section);
  if Ring^.Bounce <> nil then
    FreeKernelMemory(Ring^.Bounce);
  Ring^.SubmitEvent := nil;
  Ring^.CompleteEvent := nil;
  Ring^.Section := nil;
  Ring^.Bounce := nil;
end;

function OpenBusRing(Relay: PRelay; out Ring: TAbiGrantUsbRing): LongInt;
var
  State: PRelayBusRing;
  Header: PAbiDriverRingHeader;
  Index: LongWord;
  Process: PProcess;
  Handles: array[0..2] of Int64;
  PreviousOwner: TLedgerOwner;
  PreviousLevel: TPriorityLevel;
  BounceBytes: LongWord;
  Releasable: LongWord;
begin
  FillMemory(@Ring, SizeOf(Ring), 0);
  State := RingOf(Relay);
  if (State = nil) or not (Relay^.BusKind in [DriverBusUsbInterface, DriverBusI2cDevice, DriverBusHidCollection]) then
    Exit(ErrorUnsupported);
  BounceBytes := PolicyMaximumTransfer;
  if (Relay^.BusKind <> DriverBusUsbInterface) and (Relay^.BusBackend.MaximumTransfer > BounceBytes) then
    BounceBytes := Relay^.BusBackend.MaximumTransfer;
  if State^.Section <> nil then
    Exit(ErrorBusy);
  { What the ring needs is the device's: its node is the owner. }
  PreviousOwner := EnterLedgerOwner(TLedgerOwner(Relay^.NodeId));
  State^.Section := CreateSectionObject(DriverRingSectionBytes);
  State^.SubmitEvent := CreateEventObject(False, False);
  State^.CompleteEvent := CreateEventObject(False, False);
  State^.Bounce := AllocateKernelMemory(BounceBytes);
  LeaveLedgerOwner(PreviousOwner);
  if (State^.Section = nil) or (State^.SubmitEvent = nil) or (State^.CompleteEvent = nil) or (State^.Bounce = nil) then
  begin
    DropObjects(State);
    Exit(ErrorOutOfMemory);
  end;
  Header := PAbiDriverRingHeader(PageOf(State^.Section, 0));
  InitializeRingHeader(Header);
  MakeView(State^.Submission, @Header^.SubmissionProducer.Index, @Header^.SubmissionConsumer.Index,
    @Header^.SubmissionConsumer.Sleeping, PageOf(State^.Section, DriverRingSubmissionOffset div 4096));
  MakeView(State^.Completion, @Header^.CompletionProducer.Index, @Header^.CompletionConsumer.Index,
    @Header^.CompletionConsumer.Sleeping, PageOf(State^.Section, DriverRingCompletionOffset div 4096));
  for Index := 0 to PoolPages - 1 do
    State^.Pool[Index] := PageOf(State^.Section, DriverRingPoolOffset div 4096 + Index);
  FillMemory(@State^.Description, SizeOf(State^.Description), 0);
  if Relay^.BusKind = DriverBusUsbInterface then
  begin
    Relay^.Usb.Describe(Relay^.Usb.Context, State^.Description);
    PrepareUsbStreams(Relay, State^.Description);
  end;
  Process := CurrentProcess;
  AcquireMutex(Process^.Lock);
  Handles[0] := InsertHandle(Process^.Handles, HandleKindSection, State^.Section, 0);
  Handles[1] := InsertHandle(Process^.Handles, HandleKindEvent, State^.SubmitEvent, 0);
  Handles[2] := InsertHandle(Process^.Handles, HandleKindEvent, State^.CompleteEvent, 0);
  ReleaseMutex(Process^.Lock);
  if (Handles[0] < 0) or (Handles[1] < 0) or (Handles[2] < 0) then
  begin
    { The handles made stay with the process (it is ended for this). }
    DropObjects(State);
    Exit(ErrorTooManyHandles);
  end;
  PreviousLevel := AcquireSpinLock(State^.Lock);
  State^.PendingCount := 0;
  State^.OverflowCount := 0;
  State^.InFlight := 0;
  State^.QueuedCount := 0;
  State^.QueuedHead := 0;
  State^.Stopping := False;
  State^.IsOpen := True;
  Releasable := ReleasableLocked(State, True);
  ReleaseSpinLock(State^.Lock, PreviousLevel);
  ReleaseEndpoints(State, Releasable);
  ResetEvent(State^.ThreadEnded);
  State^.ThreadRunning := True;
  PreviousOwner := EnterLedgerOwner(TLedgerOwner(Relay^.NodeId));
  if CreateSystemThread(@BusThreadMain, State, BusThreadPriority, 'RelayBus', False) = nil then
  begin
    State^.ThreadRunning := False;
    SignalEvent(State^.ThreadEnded);
  end;
  LeaveLedgerOwner(PreviousOwner);
  Ring.Size := SizeOf(Ring);
  Ring.SectionBytes := DriverRingSectionBytes;
  Ring.EntryCount := DriverRingEntries;
  Ring.Section := Handles[0];
  Ring.SubmitEvent := Handles[1];
  Ring.CompleteEvent := Handles[2];
  Result := ErrorNone;
end;

procedure CloseBusRing(Relay: PRelay);
var
  State: PRelayBusRing;
  PreviousLevel: TPriorityLevel;
begin
  State := RingOf(Relay);
  if State = nil then
    Exit;
  PreviousLevel := AcquireSpinLock(State^.Lock);
  State^.Stopping := True;
  State^.IsOpen := False;
  State^.PendingCount := 0;
  State^.OverflowCount := 0;
  State^.QueuedCount := 0;
  FillMemory(@State^.Pending[0], SizeOf(State^.Pending), 0);
  ReleaseSpinLock(State^.Lock, PreviousLevel);
  if State^.ThreadRunning then
  begin
    SignalEvent(State^.Wake);
    WaitForEvent(State^.ThreadEnded);
    State^.ThreadRunning := False;
  end;
  DropObjects(State);
end;

procedure MarkBusGone(Relay: PRelay);
var
  State: PRelayBusRing;
  PreviousLevel: TPriorityLevel;
begin
  State := RingOf(Relay);
  if State = nil then
    Exit;
  PreviousLevel := AcquireSpinLock(State^.Lock);
  State^.IsGone := True;
  ReleaseSpinLock(State^.Lock, PreviousLevel);
  SignalEvent(State^.Wake);
end;

end.
