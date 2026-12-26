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
  The relayed class device's requests: what a client of /dev/relaytest
  sends goes to the driver host through the submission ring, and comes
  back through the completion ring.

  A read, write or control request takes a free slot of the outstanding
  table (its index is the low bits of the request's identifier, so a
  completion names its slot) and, with data, a transfer pool slot
  (writes are copied in first, reads copied out once completed). While
  the driver is not running (starting, restarting) or the ring is full,
  requests wait in the relay's queues, from which a client's cancel
  takes them at once.

  Completions are checked before anything is done with them: the
  identifier must be outstanding on this ring, the operation the one
  sent, the status an Abi code, the byte count within the request.
  Anything else is a protocol violation: counted, traced, the
  completion dropped.

  Cancelling a request the driver has (its CancelRoutine) puts a cancel
  entry in the ring. After RequestGraceMilliseconds without an answer
  the relay completes the request itself (ErrorInterrupted) and the
  identifier is abandoned: a later completion for it is dropped, its
  pool slot reused only then or after a restart. A request past its
  deadline is completed with ErrorTimedOut and abandoned the same way;
  the caller then starts recovery (a hang).

  Opens and closes are told to the driver (OpenClient, CloseClient)
  with the open's context number, which each request carries; after a
  restart the relay tells the new instance of every open again.
}
unit Relay.Requests;

{$mode objfpc}
{$pointermath on}

interface

uses
  Io.Manager,
  Relay.Types;

{ The class device's driver; its extension holds the PRelay and its
  incarnation. Name nil: a class device programs do not open (a light,
  a game controller: their frameworks send the requests). }
function CreateRelayClassDevice(Relay: PRelay; Name: PChar): PDeviceObject;
{ Sends a request of the kernel's own (a class part's: Request's
  Device is the class device, its Status StatusPending, its completion
  routine or event set) to the driver; StatusPending, or the error it
  failed with at once (it is not completed then). }
function SendRelayRequest(Relay: PRelay; var Request: TIoRequest): LongInt;

{ The worker's part: moves waiting requests into the ring while there is
  room, sends cancels owed, takes completions. }
procedure SubmitWaitingRequests(Relay: PRelay);
procedure TakeCompletions(Relay: PRelay);
{ The host's completions are taken in its own call when it sets the
  completion event (Objects.Events' set routine), not on the worker
  after it wakes: a device's event reaches its class framework one
  thread wake sooner. Made after CreateRingSection; ReleaseRingSection
  takes it away. }
procedure TakeCompletionsInHostCalls(Relay: PRelay);
{ Requests past their deadline or their cancel's grace: completed by
  the relay. True if one missed its deadline (a hang). }
function ExpireRequests(Relay: PRelay; Now: QWord): Boolean;
{ After the instance ended: every outstanding request is given back to
  the waiting queue to be sent again (in the order sent), or completed
  with ErrorInterrupted if it was being cancelled; the slots are free. }
procedure ReclaimOutstandingRequests(Relay: PRelay);
{ The device failed for good: every waiting request fails. }
procedure FailWaitingRequests(Relay: PRelay; Status: LongInt);
{ Signals the host's submission event if it said it sleeps. }
procedure WakeHostIfOwed(Relay: PRelay);
{ After a system suspend: the outstanding requests' deadlines move on by
  Milliseconds, the time the host was frozen. }
procedure PostponeRequestDeadlines(Relay: PRelay; Milliseconds: QWord);
function ProtocolViolation(Relay: PRelay; Detail: LongWord; RequestId: QWord): Boolean;

implementation

uses
  Runtime.Memory,
  Abi.SystemCalls,
  DriverRings,
  Kernel.Events,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.Clock,
  Io.BoundedRequests,
  Processes.Process,
  Processes.Thread,
  Relay.Rings,
  Relay.Latency,
  Relay.Trace,
  Kernel.LedgerOwners,
  Objects.Events;

const
  SlotBits = 6;
  SlotMask = (1 shl SlotBits) - 1;

var
  ClassDriver: PDriverObject = nil;

type
  TClassDeviceExtension = record
    Relay: PRelay;
    Incarnation: LongWord;
  end;
  PClassDeviceExtension = ^TClassDeviceExtension;

function RelayOfDevice(Device: PDeviceObject): PRelay;
begin
  Result := PClassDeviceExtension(Device^.Extension)^.Relay;
end;

{ The class device still belongs to its relay's device (a removed
  relay's record may drive another device since). }
function DeviceIsCurrent(Device: PDeviceObject): Boolean;
var
  Extension: PClassDeviceExtension;
begin
  Extension := PClassDeviceExtension(Device^.Extension);
  Result := (Extension^.Incarnation = Extension^.Relay^.Incarnation) and
    (Extension^.Relay^.Phase <> PhaseRemoved);
end;

{ When the request's class watchdog calls it a hang (0: never: a
  posted class event read may wait as long as nothing happens). }
function RequestDeadline(Relay: PRelay; Request: PIoRequest): QWord;
var
  Milliseconds: QWord;
begin
  { Reads kept posted for what the driver has to say (a class event, a
    camera's next frame): no deadline. }
  if (Request^.ControlCode = DriverControlClassEvent) or (Request^.ControlCode = DriverControlCameraEvent) or
     (Request^.ControlCode = DriverControlCameraFill) or (Request^.ControlCode = DriverControlSerialEvent) or
     (Request^.ControlCode = DriverControlSerialReceive) or (Request^.ControlCode = DriverControlInputEvent) or
     (Request^.ControlCode = DriverControlBlockEvent) then
    Exit(0);
  { A piece of a serial port's bytes may wait for the other end (RTS/CTS). }
  if Request^.ControlCode = DriverControlSerialTransmit then
    Milliseconds := SerialTransmitDeadline
  else if Relay^.ClassKind = DriverClassTest then
    Milliseconds := TestClassRequestDeadline
  else
    Milliseconds := DeviceClassRequestDeadline;
  Result := UptimeMilliseconds + ScaledDeadline(Relay, Milliseconds);
end;

function ProtocolViolation(Relay: PRelay; Detail: LongWord; RequestId: QWord): Boolean;
var
  Now: QWord;
  Oldest: QWord;
begin
  Inc(Relay^.Counters.Violations);
  AddTraceEntry(Relay^.Trace, RelayTraceViolation, Detail, RequestId, 0, 0, 0);
  Now := UptimeMilliseconds;
  Oldest := Relay^.ViolationTimes[Relay^.ViolationIndex];
  Relay^.ViolationTimes[Relay^.ViolationIndex] := Now;
  Relay^.ViolationIndex := (Relay^.ViolationIndex + 1) mod ViolationLimit;
  { Strict: the first ends the host; otherwise 16 in a minute. }
  Result := ((Relay^.CheckFlags and DriverCheckStrictProtocol) <> 0) or
    ((Oldest <> 0) and (Now - Oldest < ViolationWindowMilliseconds));
  if Result and (Relay^.PendingFailure = FailureNone) then
    Relay^.PendingFailure := FailureViolations;
end;

procedure WakeHostIfOwed(Relay: PRelay);
var
  PreviousLevel: TPriorityLevel;
  Owed: Boolean;
begin
  PreviousLevel := AcquireSpinLock(Relay^.Lock);
  Owed := Relay^.SubmitSignalOwed and (Relay^.SubmitEvent <> nil);
  Relay^.SubmitSignalOwed := False;
  ReleaseSpinLock(Relay^.Lock, PreviousLevel);
  if Owed then
    SignalEvent(Relay^.SubmitEvent^.Event);
end;

{ Puts Entry in the submission ring. Lock held. }
function PutLocked(Relay: PRelay; const Entry: TAbiDriverRingEntry): Boolean;
begin
  case PutEntry(Relay^.Submission, Entry) of
    RingPut:
      begin
        if ConsumerWantsSignal(Relay^.Submission) then
          Relay^.SubmitSignalOwed := True;
        Result := True;
      end;
    RingConsumerViolation:
      begin
        ProtocolViolation(Relay, 1, 0);
        Result := False;
      end;
  else
    Result := False;
  end;
end;

function FreeSlotLocked(Relay: PRelay): LongInt;
var
  Slot: LongInt;
begin
  for Slot := 0 to RelayMaximumOutstanding - 1 do
    if not Relay^.Outstanding[Slot].InUse then
      Exit(Slot);
  Result := -1;
end;

function OperationOf(Request: PIoRequest): Word;
begin
  case Request^.Operation of
    IoFunctionRead: Result := DriverRequestRead;
    IoFunctionWrite: Result := DriverRequestWrite;
  else
    Result := DriverRequestControl;
  end;
end;

{ Sends Request to the driver if a slot, a pool slot and ring room are
  free; False to keep it waiting. Lock held. }
function TrySubmitLocked(Relay: PRelay; Request: PIoRequest; Replayed: Boolean): Boolean;
var
  Slot: LongInt;
  PoolSlot: LongInt;
  Entry: TAbiDriverRingEntry;
  Outstanding: ^TOutstandingRequest;
begin
  Result := False;
  if not Relay^.StreamReady or (FreeEntries(Relay^.Submission) = 0) then
    Exit;
  Slot := FreeSlotLocked(Relay);
  if Slot < 0 then
    Exit;
  PoolSlot := -1;
  if Request^.Length > 0 then
  begin
    PoolSlot := TakePoolSlot(Relay);
    if PoolSlot < 0 then
      Exit;
  end;
  FillMemory(@Entry, SizeOf(Entry), 0);
  Inc(Relay^.NextSerial);
  Entry.RequestId := (Relay^.NextSerial shl SlotBits) or QWord(Slot);
  Entry.Operation := OperationOf(Request);
  if Replayed then
    Entry.Flags := DriverEntryReplayed;
  if Request^.OpenFile <> nil then
    Entry.Context := LongWord(PtrUInt(Request^.OpenFile^.Context));
  Entry.Deadline := RequestDeadline(Relay, Request);
  Entry.Offset := Request^.Offset;
  Entry.Code := Request^.ControlCode;
  Entry.Value := Int64(Request^.ControlArgument);
  if PoolSlot >= 0 then
  begin
    Entry.BufferOffset := PoolSlotOffset(PoolSlot);
    Entry.BufferLength := LongWord(Request^.Length);
    if Request^.Operation = IoFunctionWrite then
      CopyToPool(Relay, Entry.BufferOffset, Request^.Buffer, Entry.BufferLength);
  end;
  if not PutLocked(Relay, Entry) then
  begin
    GivePoolSlot(Relay, PoolSlot);
    Exit;
  end;
  Outstanding := @Relay^.Outstanding[Slot];
  Outstanding^.InUse := True;
  Outstanding^.Request := Request;
  Outstanding^.RequestId := Entry.RequestId;
  Outstanding^.Operation := Entry.Operation;
  Outstanding^.Length := Entry.BufferLength;
  Outstanding^.Deadline := Entry.Deadline;
  Outstanding^.CancelSentAt := 0;
  Outstanding^.CancelWaiting := False;
  Outstanding^.PoolSlot := PoolSlot;
  Inc(Relay^.Counters.Submitted);
  if Replayed then
    Inc(Relay^.Counters.Replayed);
  AddTraceEntry(Relay^.Trace, RelayTraceRequestSubmitted, Entry.Operation, Entry.RequestId, Entry.Value, 0,
    Entry.BufferLength);
  Result := True;
end;

{ Request's cancel: the driver is asked to give it up. Runs in the
  canceller's thread. }
procedure CancelOutstanding(Request: PIoRequest);
var
  Relay: PRelay;
  PreviousLevel: TPriorityLevel;
  Slot: LongInt;
  Entry: TAbiDriverRingEntry;
begin
  Relay := RelayOfDevice(Request^.Device);
  PreviousLevel := AcquireSpinLock(Relay^.Lock);
  for Slot := 0 to RelayMaximumOutstanding - 1 do
    if Relay^.Outstanding[Slot].InUse and (Relay^.Outstanding[Slot].Request = Request) and
       (Relay^.Outstanding[Slot].CancelSentAt = 0) then
    begin
      FillMemory(@Entry, SizeOf(Entry), 0);
      Entry.RequestId := Relay^.Outstanding[Slot].RequestId;
      Entry.Operation := DriverRequestCancel;
      Relay^.Outstanding[Slot].CancelSentAt := UptimeMilliseconds;
      if not PutLocked(Relay, Entry) then
        Relay^.Outstanding[Slot].CancelWaiting := True;
      AddTraceEntry(Relay^.Trace, RelayTraceRequestSubmitted, DriverRequestCancel, Entry.RequestId, 0, 0, 0);
      Break;
    end;
  ReleaseSpinLock(Relay^.Lock, PreviousLevel);
  WakeHostIfOwed(Relay);
  SignalEvent(Relay^.Work);
end;

function SendToDriver(Relay: PRelay; var Request: TIoRequest): LongInt;
var
  PreviousLevel: TPriorityLevel;
  Submitted: Boolean;
  Queued: Boolean;
  Failed: Boolean;
begin
  if Request.Length > RelayPoolSlotBytes then
    Exit(ErrorInvalidArgument);
  Queued := False;
  Submitted := False;
  PreviousLevel := AcquireSpinLock(Relay^.Lock);
  Failed := Relay^.Phase in [PhaseFailed, PhaseRemoved];
  if not Failed then
  begin
    Inc(Relay^.RequestCount);
    if (Relay^.Injection.RequestFailAt <> 0) and (Relay^.RequestCount = Relay^.Injection.RequestFailAt) then
    begin
      ReleaseSpinLock(Relay^.Lock, PreviousLevel);
      Exit(ErrorIo);
    end;
    Request.CancelRoutine := @CancelOutstanding;
    { Waiting ones go first, so requests keep their order. }
    if RequestQueueIsEmpty(Relay^.Held) and RequestQueueIsEmpty(Relay^.Replay) then
      Submitted := TrySubmitLocked(Relay, @Request, False);
    if not Submitted then
    begin
      Request.CancelRoutine := nil;
      Queued := QueueRequest(Relay^.Held, Request);
    end;
  end;
  ReleaseSpinLock(Relay^.Lock, PreviousLevel);
  if Failed then
    Exit(ErrorNoDevice);
  if Submitted then
  begin
    WakeHostIfOwed(Relay);
    Exit(StatusPending);
  end;
  if not Queued then
    Exit(ErrorInterrupted);
  SignalEvent(Relay^.Work);
  Result := StatusPending;
end;

function SendRelayRequest(Relay: PRelay; var Request: TIoRequest): LongInt;
begin
  Result := SendToDriver(Relay, Request);
end;

function DispatchTransfer(Device: PDeviceObject; var Request: TIoRequest): LongInt;
begin
  if not DeviceIsCurrent(Device) then
    Exit(ErrorNoDevice);
  { A read-only memory (an EEPROM's contents) takes no writes. }
  if (RelayOfDevice(Device)^.ClassKind = DriverClassNvmem) and (Request.Operation = IoFunctionWrite) then
    Exit(ErrorReadOnly);
  Result := SendToDriver(RelayOfDevice(Device), Request);
end;

procedure FillStatistics(Relay: PRelay; out Statistics: TAbiRelayClassStatistics);
begin
  FillMemory(@Statistics, SizeOf(Statistics), 0);
  Statistics.Generation := Relay^.Generation;
  case Relay^.Phase of
    PhaseRunning: Statistics.State := RelayStateRunning;
    PhaseFailed: Statistics.State := RelayStateFailed;
    PhaseWaitingForService: Statistics.State := RelayStateWaitingForService;
    PhaseRestartDelay: Statistics.State := RelayStateRecovering;
  else
    Statistics.State := RelayStateStarting;
  end;
  Statistics.Submitted := Relay^.Counters.Submitted;
  Statistics.Completed := Relay^.Counters.Completed;
  Statistics.Cancelled := Relay^.Counters.Cancelled;
  Statistics.Abandoned := Relay^.Counters.Abandoned;
  Statistics.Replayed := Relay^.Counters.Replayed;
  Statistics.Restarts := Relay^.Restarts;
end;

function DispatchControl(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Relay: PRelay;
  Information: Int64;
  Statistics: TAbiRelayClassStatistics;
begin
  if not DeviceIsCurrent(Device) then
    Exit(ErrorNoDevice);
  Relay := RelayOfDevice(Device);
  case Request.ControlCode of
    ControlRelayClassGeneration:
      begin
        Request.Information := Relay^.Generation;
        Exit(ErrorNone);
      end;
    ControlRelayClassStatistics:
      begin
        if (Request.Buffer = nil) or (Request.Length < SizeOf(Statistics)) then
          Exit(ErrorInvalidArgument);
        FillStatistics(Relay, Statistics);
        CopyMemory(Request.Buffer, @Statistics, SizeOf(Statistics));
        Exit(ErrorNone);
      end;
  end;
  Result := Relay^.Device.ClassControl(Relay^.Device.Context, Request.ControlCode, Request.ControlArgument,
    Information);
  if Result <> ErrorUnsupported then
  begin
    Request.Information := Information;
    Exit;
  end;
  { Control requests with a record are not relayed at protocol 1.0. }
  if Request.Buffer <> nil then
    Exit(ErrorUnsupported);
  if (Relay^.ClassKind = DriverClassNvmem) and (Request.ControlCode <> DriverControlNvmemSize) then
    Exit(ErrorUnsupported);
  Result := SendToDriver(Relay, Request);
end;

function FreeClientLocked(Relay: PRelay): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to RelayMaximumClients - 1 do
    if not Relay^.Clients[Index].InUse and not Relay^.Clients[Index].ClosePending then
      Exit(Index);
  Result := -1;
end;

function DispatchOpen(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Relay: PRelay;
  PreviousLevel: TPriorityLevel;
  Index: LongInt;
  Peer: TRelayClient;
begin
  if not DeviceIsCurrent(Device) then
    Exit(ErrorNoDevice);
  Relay := RelayOfDevice(Device);
  FillMemory(@Peer, SizeOf(Peer), 0);
  Peer.ProcessId := CurrentProcess^.ProcessId;
  Peer.UserId := CurrentProcess^.Credentials.EffectiveUserId;
  PreviousLevel := AcquireSpinLock(Relay^.Lock);
  Index := FreeClientLocked(Relay);
  if Index >= 0 then
  begin
    Inc(Relay^.NextClientContext);
    Relay^.Clients[Index].InUse := True;
    Relay^.Clients[Index].Told := False;
    Relay^.Clients[Index].Context := Relay^.NextClientContext;
    Relay^.Clients[Index].ProcessId := Peer.ProcessId;
    Relay^.Clients[Index].UserId := Peer.UserId;
    Request.OpenFile^.Context := Pointer(PtrUInt(Relay^.NextClientContext));
  end;
  ReleaseSpinLock(Relay^.Lock, PreviousLevel);
  if Index < 0 then
    Exit(ErrorBusy);
  SignalEvent(Relay^.Work);
  Result := ErrorNone;
end;

function DispatchClose(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Relay: PRelay;
  PreviousLevel: TPriorityLevel;
  Index: LongInt;
  Context: LongWord;
begin
  { A removed relay's opens are gone with it. }
  if not DeviceIsCurrent(Device) then
    Exit(ErrorNone);
  Relay := RelayOfDevice(Device);
  Context := LongWord(PtrUInt(Request.OpenFile^.Context));
  PreviousLevel := AcquireSpinLock(Relay^.Lock);
  for Index := 0 to RelayMaximumClients - 1 do
    if Relay^.Clients[Index].InUse and (Relay^.Clients[Index].Context = Context) then
    begin
      Relay^.Clients[Index].InUse := False;
      Relay^.Clients[Index].ClosePending := Relay^.Clients[Index].Told;
    end;
  ReleaseSpinLock(Relay^.Lock, PreviousLevel);
  SignalEvent(Relay^.Work);
  Result := ErrorNone;
end;

function CreateRelayClassDevice(Relay: PRelay; Name: PChar): PDeviceObject;
var
  Dispatch: TDispatchTable;
begin
  FillMemory(@Dispatch, SizeOf(Dispatch), 0);
  Dispatch[IoFunctionOpen] := @DispatchOpen;
  Dispatch[IoFunctionClose] := @DispatchClose;
  Dispatch[IoFunctionRead] := @DispatchTransfer;
  Dispatch[IoFunctionWrite] := @DispatchTransfer;
  Dispatch[IoFunctionControl] := @DispatchControl;
  if ClassDriver = nil then
    ClassDriver := CreateDriver('relay', Dispatch);
  Result := CreateDevice(ClassDriver, Name, DeviceKindCharacter, $1B6,
    SizeOf(TClassDeviceExtension));
  if Result <> nil then
  begin
    PClassDeviceExtension(Result^.Extension)^.Relay := Relay;
    PClassDeviceExtension(Result^.Extension)^.Incarnation := Relay^.Incarnation;
    { A read-only memory is read at offsets (Linux's nvmem file). }
    Result^.Seekable := Relay^.ClassKind = DriverClassNvmem;
  end;
end;

procedure SubmitWaitingRequests(Relay: PRelay);
var
  PreviousLevel: TPriorityLevel;
  Request: PIoRequest;
  Slot: LongInt;
  Entry: TAbiDriverRingEntry;
  Replayed: Boolean;
  Requeued: Boolean;
  Refused: PIoRequest;
begin
  Refused := nil;
  PreviousLevel := AcquireSpinLock(Relay^.Lock);
  if Relay^.StreamReady then
  begin
    { Cancels the ring had no room for, and those that came while the
      request was on its way into the ring (its routine not yet set). }
    for Slot := 0 to RelayMaximumOutstanding - 1 do
    begin
      if Relay^.Outstanding[Slot].InUse and (Relay^.Outstanding[Slot].Request <> nil) and
         Relay^.Outstanding[Slot].Request^.CancelRequested and (Relay^.Outstanding[Slot].CancelSentAt = 0) then
      begin
        Relay^.Outstanding[Slot].CancelSentAt := UptimeMilliseconds;
        Relay^.Outstanding[Slot].CancelWaiting := True;
      end;
      if Relay^.Outstanding[Slot].InUse and Relay^.Outstanding[Slot].CancelWaiting then
      begin
        FillMemory(@Entry, SizeOf(Entry), 0);
        Entry.RequestId := Relay^.Outstanding[Slot].RequestId;
        Entry.Operation := DriverRequestCancel;
        if PutLocked(Relay, Entry) then
          Relay^.Outstanding[Slot].CancelWaiting := False;
      end;
    end;
    repeat
      Replayed := True;
      Request := TakeQueuedRequest(Relay^.Replay);
      if Request = nil then
      begin
        Replayed := False;
        Request := TakeQueuedRequest(Relay^.Held);
      end;
      if Request = nil then
        Break;
      { Cancelled while it was being taken: CancelRequest marked it. }
      if Request^.CancelRequested then
      begin
        Refused := Request;
        Break;
      end;
      Request^.CancelRoutine := @CancelOutstanding;
      if not TrySubmitLocked(Relay, Request, Replayed) then
      begin
        Request^.CancelRoutine := nil;
        { Back at the front: requeued at its own queue's head. }
        if Replayed then
          Requeued := QueueRequestAtFront(Relay^.Replay, Request^)
        else
          Requeued := QueueRequestAtFront(Relay^.Held, Request^);
        if not Requeued then
          Refused := Request;
        Break;
      end;
    until False;
  end;
  ReleaseSpinLock(Relay^.Lock, PreviousLevel);
  if Refused <> nil then
  begin
    CompleteRequest(Refused^, ErrorInterrupted);
    SignalEvent(Relay^.Work);
  end;
  WakeHostIfOwed(Relay);
end;

{ Checks Entry against the request it completes; the request to
  complete (nil if none: abandoned or refused). Lock held. }
function AcceptCompletionLocked(Relay: PRelay; const Entry: TAbiDriverRingEntry): PIoRequest;
var
  Slot: LongInt;
  Outstanding: ^TOutstandingRequest;
  Request: PIoRequest;
begin
  Result := nil;
  Slot := LongInt(Entry.RequestId and SlotMask);
  Outstanding := @Relay^.Outstanding[Slot];
  if not Outstanding^.InUse or (Outstanding^.RequestId <> Entry.RequestId) then
  begin
    ProtocolViolation(Relay, 2, Entry.RequestId);
    Exit;
  end;
  if (Entry.Operation <> Outstanding^.Operation) or (Entry.Status < 0) or
     ((Entry.Flags and not DriverEntryKnownFlags) <> 0) or
     ((Outstanding^.Operation <> DriverRequestControl) and
      ((Entry.Value < 0) or (Entry.Value > Outstanding^.Length))) then
  begin
    ProtocolViolation(Relay, 3, Entry.RequestId);
    Exit;
  end;
  Request := Outstanding^.Request;
  if (Request <> nil) and (Outstanding^.Operation = DriverRequestRead) and (Entry.Status = ErrorNone) then
    CopyFromPool(Relay, PoolSlotOffset(Outstanding^.PoolSlot), Request^.Buffer, LongWord(Entry.Value));
  { A read the driver answered with a device report carries when the
    report came (the bus completion's stamp): the hop through user mode
    is measured. }
  if (Request <> nil) and (Entry.Offset <> 0) and (Entry.Status = ErrorNone) and
     (Outstanding^.Operation = DriverRequestRead) and (Relay^.BusKind = DriverBusUsbInterface) then
  begin
    RecordRelayStages(Relay, Entry.Offset, Entry.Code);
    if Relay^.ClassKind = DriverClassTest then
      RecordRelayLatency(Relay, Entry.Offset);
  end;
  GivePoolSlot(Relay, Outstanding^.PoolSlot);
  Outstanding^.InUse := False;
  Outstanding^.Request := nil;
  if Request = nil then
    Exit;
  Request^.CancelRoutine := nil;
  Request^.Information := Entry.Value;
  if Entry.Status = ErrorInterrupted then
    Inc(Relay^.Counters.Cancelled);
  Inc(Relay^.Counters.Completed);
  Result := Request;
end;

procedure TakeCompletions(Relay: PRelay);
var
  PreviousLevel: TPriorityLevel;
  Entry: TAbiDriverRingEntry;
  Request: PIoRequest;
  Taken: LongWord;
  Outcome: TRingTake;
begin
  Taken := 0;
  while Taken < DriverRingBatch do
  begin
    PreviousLevel := AcquireSpinLock(Relay^.Lock);
    Request := nil;
    if Relay^.StreamReady then
      Outcome := TakeEntry(Relay^.Completion, Entry)
    else
      Outcome := RingEmpty;
    if Outcome = RingViolation then
      ProtocolViolation(Relay, 4, 0)
    else if Outcome = RingTaken then
      Request := AcceptCompletionLocked(Relay, Entry);
    ReleaseSpinLock(Relay^.Lock, PreviousLevel);
    if Outcome <> RingTaken then
      Break;
    AddTraceEntry(Relay^.Trace, RelayTraceRequestCompleted, Entry.Operation, Entry.RequestId, Entry.Value,
      Entry.Status, 0);
    if Request <> nil then
      CompleteRequest(Request^, Entry.Status);
    Inc(Taken);
  end;
  { Room again: waiting requests may go. }
  if Taken > 0 then
    SubmitWaitingRequests(Relay);
end;

{ The completion event's set routine: on the host's thread, at passive
  level. Every ring access is under the relay's lock with the stream
  ready, so this may run beside the worker, and after the stream ended
  (a setter that read the routine just before ReleaseRingSection took
  it away) it takes nothing. }
procedure TakeCompletionsAtOnce(Context: Pointer);
var
  Relay: PRelay;
  PreviousOwner: TLedgerOwner;
begin
  Relay := PRelay(Context);
  if (Relay = nil) or not Relay^.StreamReady then
    Exit;
  PreviousOwner := EnterLedgerOwner(TLedgerOwner(Relay^.NodeId));
  TakeCompletions(Relay);
  LeaveLedgerOwner(PreviousOwner);
end;

procedure TakeCompletionsInHostCalls(Relay: PRelay);
begin
  if Relay^.CompleteEvent = nil then
    Exit;
  Relay^.CompleteEvent^.SetContext := Relay;
  Relay^.CompleteEvent^.SetRoutine := @TakeCompletionsAtOnce;
end;

function ExpireRequests(Relay: PRelay; Now: QWord): Boolean;
var
  PreviousLevel: TPriorityLevel;
  Slot: LongInt;
  Request: PIoRequest;
  Status: LongInt;
  Outstanding: ^TOutstandingRequest;
begin
  Result := False;
  repeat
    Request := nil;
    Status := ErrorNone;
    PreviousLevel := AcquireSpinLock(Relay^.Lock);
    for Slot := 0 to RelayMaximumOutstanding - 1 do
    begin
      Outstanding := @Relay^.Outstanding[Slot];
      if not Outstanding^.InUse or (Outstanding^.Request = nil) then
        Continue;
      if (Outstanding^.CancelSentAt <> 0) and (Now - Outstanding^.CancelSentAt >= RequestGraceMilliseconds) then
      begin
        Status := ErrorInterrupted;
        Inc(Relay^.Counters.Abandoned);
      end
      else if (Outstanding^.Deadline <> 0) and (Now > Outstanding^.Deadline) then
      begin
        Status := ErrorTimedOut;
        Inc(Relay^.Counters.DeadlinesMissed);
        Inc(Relay^.Counters.Abandoned);
        Result := True;
      end
      else
        Continue;
      Request := Outstanding^.Request;
      Request^.CancelRoutine := nil;
      Outstanding^.Request := nil;
      AddTraceEntry(Relay^.Trace, RelayTraceRequestCompleted, Outstanding^.Operation, Outstanding^.RequestId, 0,
        Status, 0);
      Break;
    end;
    ReleaseSpinLock(Relay^.Lock, PreviousLevel);
    if Request <> nil then
      CompleteRequest(Request^, Status);
  until Request = nil;
end;

procedure PostponeRequestDeadlines(Relay: PRelay; Milliseconds: QWord);
var
  PreviousLevel: TPriorityLevel;
  Slot: LongInt;
begin
  PreviousLevel := AcquireSpinLock(Relay^.Lock);
  for Slot := 0 to RelayMaximumOutstanding - 1 do
    if Relay^.Outstanding[Slot].InUse and (Relay^.Outstanding[Slot].Deadline <> 0) then
      Inc(Relay^.Outstanding[Slot].Deadline, Milliseconds);
  ReleaseSpinLock(Relay^.Lock, PreviousLevel);
end;

procedure ReclaimOutstandingRequests(Relay: PRelay);
var
  PreviousLevel: TPriorityLevel;
  Slot: LongInt;
  Oldest: LongInt;
  Request: PIoRequest;
  Status: LongInt;
begin
  repeat
    Request := nil;
    Status := ErrorNone;
    PreviousLevel := AcquireSpinLock(Relay^.Lock);
    { The oldest first, so that they are sent again in their order. }
    Oldest := -1;
    for Slot := 0 to RelayMaximumOutstanding - 1 do
      if Relay^.Outstanding[Slot].InUse and
         ((Oldest < 0) or (Relay^.Outstanding[Slot].RequestId < Relay^.Outstanding[Oldest].RequestId)) then
        Oldest := Slot;
    if Oldest >= 0 then
    begin
      Request := Relay^.Outstanding[Oldest].Request;
      Relay^.Outstanding[Oldest].InUse := False;
      Relay^.Outstanding[Oldest].Request := nil;
      if Request <> nil then
      begin
        Request^.CancelRoutine := nil;
        if (Relay^.Outstanding[Oldest].CancelSentAt <> 0) or Request^.CancelRequested then
          Status := ErrorInterrupted
        else if not QueueRequest(Relay^.Replay, Request^) then
          Status := ErrorInterrupted
        else
          Request := nil;
      end;
    end;
    ReleaseSpinLock(Relay^.Lock, PreviousLevel);
    if Request <> nil then
      CompleteRequest(Request^, Status);
  until Oldest < 0;
  Relay^.PoolSlotsUsed := 0;
end;

procedure FailWaitingRequests(Relay: PRelay; Status: LongInt);
var
  PreviousLevel: TPriorityLevel;
  Request: PIoRequest;
begin
  repeat
    PreviousLevel := AcquireSpinLock(Relay^.Lock);
    Request := TakeQueuedRequest(Relay^.Replay);
    if Request = nil then
      Request := TakeQueuedRequest(Relay^.Held);
    ReleaseSpinLock(Relay^.Lock, PreviousLevel);
    if Request <> nil then
      CompleteRequest(Request^, Status);
  until Request = nil;
end;

end.
