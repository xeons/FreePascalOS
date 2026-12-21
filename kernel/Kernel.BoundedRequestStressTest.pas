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
  Stress test of bounded requests (Io.BoundedRequests): every way a
  request ends, at once and racing each other.

  A test device ("racing", without a name) queues the reads and writes
  it gets in a request queue, where a cancel reaches them. Two
  completers serve the queue: a system thread at passive level and a
  deferred call at dispatch level, which a timer runs every millisecond
  on whichever processor. Each completes most requests at once and
  holds some back for up to HoldLimitMilliseconds, out of the reach of
  cancels, so that a sender gives them up while they are held, or just
  as they complete.

  Sender threads send, for StressMilliseconds:
    * batches of writes in flight together (StartBoundedRequest, then
      FinishBoundedRequest for each with one shared give-up time), as
      the block cache writes back; a write must arrive with the
      sender's bytes, and work;
    * alertable reads, which an alerter thread interrupts: the read is
      cancelled in the queue, given up after the grace, or done first;
    * batches of reads of a sender that must end: each one is given up
      after the grace (shortened for the test), or done first.
  The transfers are of a small and of a large heap block, so that a
  completion that frees the copy at dispatch level unmaps pages there.
  A read that worked brings the device's bytes; one given up or
  cancelled leaves the sender's buffer as it was. Once every request
  completed, every record is freed (the live count is back down); one
  released once too often stops the system in Io.BoundedRequests.
}
unit Kernel.BoundedRequestStressTest;

{$mode objfpc}
{$pointermath on}

interface

procedure RunBoundedRequestStressTest;

implementation

uses
  Runtime.Atomic,
  Runtime.Memory,
  Abi.SystemCalls,
  Memory.KernelHeap,
  Kernel.Threads,
  Kernel.Scheduler,
  Kernel.Events,
  Kernel.Clock,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.DeferredCalls,
  Kernel.Timers,
  Objects.Manager,
  Processes.Thread,
  Io.Manager,
  Io.BoundedRequests,
  Kernel.Options,
  Kernel.SelfTest;

const
  SenderCount = 4;
  BatchSize = 6;
  StressMilliseconds = 600;
  { With the boundedstress option: long enough to find a rare race. }
  LongStressMilliseconds = 30000;
  TestGraceMilliseconds = 3;
  HoldLimitMilliseconds = 8;
  HeldCapacity = 64;
  SmallTransferBytes = 512;
  { More than the heap's largest small block: its own pages. }
  LargeTransferBytes = 4096;
  SenderPattern = $3C;
  DevicePattern = $C3;
  WaitLimitMilliseconds = 30000;

type
  TSenderMode = (ModeWriteBatch, ModeAlertableRead, ModeReadsWhileEnding);

  TSender = record
    Thread: PThread;
    ControlBlock: PThreadControlBlock;
    MustEnd: PtrUInt;
    Finished: TEvent;
    Failure: PChar;
    Buffers: array[0..BatchSize - 1] of PByte;
    Requests: array[0..BatchSize - 1] of TIoRequest;
    Bounded: array[0..BatchSize - 1] of PBoundedRequest;
  end;
  PSender = ^TSender;

  THeldRequest = record
    Request: PIoRequest;
    DueTime: QWord;
  end;

var
  RacingDevice: PDeviceObject;
  Waiting: TRequestQueue;
  HeldLock: TSpinLock;
  Held: array[0..HeldCapacity - 1] of THeldRequest;
  HeldCount: Integer;
  { Senders stop; completers stop holding requests back; they stop. }
  SendersStop: PtrUInt;
  Draining: PtrUInt;
  CompletersStop: PtrUInt;
  CompleterFinished: TEvent;
  AlerterFinished: TEvent;
  CompletionTimer: TTimer;
  CompletionCall: TDeferredCall;
  Senders: array[0..SenderCount - 1] of TSender;
  ChoiceCounter: Int64;
  WriteMismatches: Int64;
  CompletedCount: Int64;
  InterruptedCount: Int64;
  GivenUpCount: Int64;
  PreviousMustEndQuery: TThreadMustEndQuery;

{ A pseudo-random number below Limit, different on each call. }
{$push}{$Q-} { the mix multiplies modulo 2^64 }
function NextChoice(Limit: QWord): QWord;
var
  Mixed: QWord;
begin
  Mixed := QWord(AtomicIncrement(ChoiceCounter)) * QWord($9E3779B97F4A7C15);
  Mixed := Mixed xor (Mixed shr 29) xor ClockNanoseconds;
  Result := Mixed mod Limit;
end;
{$pop}

function BufferHolds(Buffer: PByte; Count: QWord; Pattern: Byte): Boolean;
var
  Index: QWord;
begin
  Result := True;
  Index := 0;
  while Index < Count do
  begin
    if Buffer[Index] <> Pattern then
      Exit(False);
    Inc(Index);
  end;
end;

{ --- The racing device --------------------------------------------------- }

function QueueRacingRequest(Device: PDeviceObject; var Request: TIoRequest): LongInt;
begin
  if not QueueRequest(Waiting, Request) then
    Exit(ErrorInterrupted);
  Result := StatusPending;
end;

procedure FinishRacingRequest(Request: PIoRequest);
begin
  if Request^.Operation = IoFunctionRead then
    FillMemory(Request^.Buffer, Request^.Length, DevicePattern)
  else if not BufferHolds(PByte(Request^.Buffer), Request^.Length, SenderPattern) then
    AtomicIncrement(WriteMismatches);
  Request^.Information := Int64(Request^.Length);
  CompleteRequest(Request^, ErrorNone);
end;

{ Keeps Request back for a while; False if there is no room. }
function HoldRequest(Request: PIoRequest): Boolean;
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(HeldLock);
  Result := HeldCount < HeldCapacity;
  if Result then
  begin
    Held[HeldCount].Request := Request;
    Held[HeldCount].DueTime := DeadlineAfterMilliseconds(1 + NextChoice(HoldLimitMilliseconds));
    Inc(HeldCount);
  end;
  ReleaseSpinLock(HeldLock, PreviousLevel);
end;

{ Takes one held request that is due (every one while draining). }
function TakeDueRequest: PIoRequest;
var
  PreviousLevel: TPriorityLevel;
  Index: Integer;
  Now: QWord;
begin
  Result := nil;
  Now := ClockNanoseconds;
  PreviousLevel := AcquireSpinLock(HeldLock);
  for Index := 0 to HeldCount - 1 do
    if (Held[Index].DueTime <= Now) or (AtomicLoad(Draining) <> 0) then
    begin
      Result := Held[Index].Request;
      Held[Index] := Held[HeldCount - 1];
      Dec(HeldCount);
      Break;
    end;
  ReleaseSpinLock(HeldLock, PreviousLevel);
end;

{ Serves at most Limit waiting requests, and the held ones that are due. }
procedure ServeRequests(Limit: Integer);
var
  Request: PIoRequest;
  Served: Integer;
begin
  Served := 0;
  while Served < Limit do
  begin
    Request := TakeQueuedRequest(Waiting);
    if Request = nil then
      Break;
    Inc(Served);
    if (AtomicLoad(Draining) <> 0) or (NextChoice(3) <> 0) or not HoldRequest(Request) then
      FinishRacingRequest(Request);
  end;
  repeat
    Request := TakeDueRequest;
    if Request <> nil then
      FinishRacingRequest(Request);
  until Request = nil;
end;

procedure RunCompletionCall(Context: Pointer);
begin
  ServeRequests(4);
  if AtomicLoad(CompletersStop) = 0 then
    SetTimer(CompletionTimer, 1, CompletionCall);
end;

procedure CompleterMain(Context: Pointer);
begin
  while AtomicLoad(CompletersStop) = 0 do
  begin
    ServeRequests(8);
    if NextChoice(4) = 0 then
      SleepMilliseconds(1)
    else
      YieldExecution;
  end;
  SignalEvent(CompleterFinished);
end;

procedure AlerterMain(Context: Pointer);
var
  Index: Integer;
begin
  Index := 0;
  while AtomicLoad(SendersStop) = 0 do
  begin
    if Senders[Index].ControlBlock <> nil then
      AlertThread(Senders[Index].ControlBlock);
    Index := (Index + 1) mod SenderCount;
    SleepMilliseconds(1 + NextChoice(2));
  end;
  SignalEvent(AlerterFinished);
end;

{ The test's "must end" query: its senders when told, everyone else as
  before. }
function StressMustEndQuery: Boolean;
var
  Index: Integer;
begin
  for Index := 0 to SenderCount - 1 do
    if Senders[Index].ControlBlock = CurrentThread then
      Exit(AtomicLoad(Senders[Index].MustEnd) <> 0);
  Result := Assigned(PreviousMustEndQuery) and PreviousMustEndQuery();
end;

{ --- Senders --------------------------------------------------------------- }

procedure PrepareRequest(Sender: PSender; Index: Integer; Operation: TIoFunction);
begin
  FillMemory(@Sender^.Requests[Index], SizeOf(TIoRequest), 0);
  Sender^.Requests[Index].Operation := Operation;
  Sender^.Requests[Index].Buffer := Sender^.Buffers[Index];
  if NextChoice(2) = 0 then
    Sender^.Requests[Index].Length := SmallTransferBytes
  else
    Sender^.Requests[Index].Length := LargeTransferBytes;
  FillMemory(Sender^.Buffers[Index], LargeTransferBytes, SenderPattern);
end;

{ A read's result: done with the device's bytes, or (with Failed) not
  done, the sender's buffer untouched. }
procedure CheckRead(Sender: PSender; Index: Integer; Status, Failed: LongInt);
var
  Request: ^TIoRequest;
begin
  Request := @Sender^.Requests[Index];
  if Status = ErrorNone then
  begin
    AtomicIncrement(CompletedCount);
    if (QWord(Request^.Information) <> Request^.Length) or
       not BufferHolds(Sender^.Buffers[Index], Request^.Length, DevicePattern) then
      Sender^.Failure := 'a bounded read that worked did not bring the device''s bytes';
  end
  else if Status = Failed then
  begin
    if Failed = ErrorInterrupted then
      AtomicIncrement(InterruptedCount)
    else
      AtomicIncrement(GivenUpCount);
    if not BufferHolds(Sender^.Buffers[Index], LargeTransferBytes, SenderPattern) then
      Sender^.Failure := 'a bounded read given up or cancelled wrote into the sender''s buffer';
  end
  else
    Sender^.Failure := 'a bounded read ended with an unexpected status';
end;

{ Starts Count requests prepared in Sender, then finishes them with one
  shared give-up time. Status[Index] gets each one's status. }
procedure SendBatch(Sender: PSender; out Statuses: array of LongInt);
var
  Index: Integer;
  GiveUpAt: QWord;
begin
  for Index := 0 to BatchSize - 1 do
    Sender^.Bounded[Index] := StartBoundedRequest(RacingDevice, Sender^.Requests[Index]);
  GiveUpAt := NeverDue;
  for Index := 0 to BatchSize - 1 do
    if Sender^.Bounded[Index] <> nil then
      Statuses[Index] := FinishBoundedRequest(Sender^.Bounded[Index], Sender^.Requests[Index], False, GiveUpAt)
    else
      Statuses[Index] := ErrorOutOfMemory;
end;

procedure SendWrites(Sender: PSender);
var
  Statuses: array[0..BatchSize - 1] of LongInt;
  Index: Integer;
begin
  for Index := 0 to BatchSize - 1 do
    PrepareRequest(Sender, Index, IoFunctionWrite);
  SendBatch(Sender, Statuses);
  for Index := 0 to BatchSize - 1 do
    if Statuses[Index] = ErrorNone then
    begin
      AtomicIncrement(CompletedCount);
      if QWord(Sender^.Requests[Index].Information) <> Sender^.Requests[Index].Length then
        Sender^.Failure := 'a bounded write did not report its bytes';
    end
    else if Statuses[Index] <> ErrorOutOfMemory then
      Sender^.Failure := 'a bounded write of a thread that need not end failed';
end;

procedure SendAlertableRead(Sender: PSender);
var
  Status: LongInt;
begin
  PrepareRequest(Sender, 0, IoFunctionRead);
  ClearCurrentThreadAlert;
  Status := CallDriverAndWaitBounded(RacingDevice, Sender^.Requests[0], True);
  CheckRead(Sender, 0, Status, ErrorInterrupted);
end;

procedure SendReadsWhileEnding(Sender: PSender);
var
  Statuses: array[0..BatchSize - 1] of LongInt;
  Index: Integer;
begin
  for Index := 0 to BatchSize - 1 do
    PrepareRequest(Sender, Index, IoFunctionRead);
  AtomicStore(Sender^.MustEnd, 1);
  SendBatch(Sender, Statuses);
  AtomicStore(Sender^.MustEnd, 0);
  for Index := 0 to BatchSize - 1 do
    if Statuses[Index] <> ErrorOutOfMemory then
      CheckRead(Sender, Index, Statuses[Index], ErrorTimedOut);
end;

procedure SenderMain(Context: Pointer);
var
  Sender: PSender;
  Round: QWord;
begin
  Sender := PSender(Context);
  Sender^.ControlBlock := CurrentThread;
  Round := 0;
  while (AtomicLoad(SendersStop) = 0) and (Sender^.Failure = nil) do
  begin
    case TSenderMode(Round mod 3) of
      ModeWriteBatch: SendWrites(Sender);
      ModeAlertableRead: SendAlertableRead(Sender);
      ModeReadsWhileEnding: SendReadsWhileEnding(Sender);
    end;
    Inc(Round);
  end;
  SignalEvent(Sender^.Finished);
end;

{ --- The test ------------------------------------------------------------- }

procedure CreateRacingDevice;
var
  Dispatch: TDispatchTable;
begin
  FillMemory(@Dispatch, SizeOf(Dispatch), 0);
  Dispatch[IoFunctionRead] := @QueueRacingRequest;
  Dispatch[IoFunctionWrite] := @QueueRacingRequest;
  RacingDevice := CreateDevice(CreateDriver('racing', Dispatch), nil, DeviceKindCharacter, 0, 0);
  Check(RacingDevice <> nil, 'could not create the racing test device');
end;

procedure StartStressThread(Routine: TThreadStartRoutine; Context: Pointer; Name: PChar);
begin
  Check(CreateSystemThread(Routine, Context, DefaultThreadPriority, Name, False) <> nil,
    'could not create a bounded request stress thread');
end;

procedure WaitFor(var Event: TEvent; What: PChar);
begin
  Check(WaitForEventWithOptions(Event, WaitLimitMilliseconds, False) = WaitSignaled, What);
end;

{ Waits until no bounded request of the test is left: the live count is
  back to where it was before (other threads' requests come and go). }
function RecordsAreFreed(Before: QWord): Boolean;
var
  Deadline: QWord;
begin
  Deadline := DeadlineAfterMilliseconds(WaitLimitMilliseconds);
  repeat
    if LiveBoundedRequestCount <= Before then
      Exit(True);
    SleepMilliseconds(5);
  until ClockNanoseconds >= Deadline;
  Result := False;
end;

procedure RunBoundedRequestStressTest;
var
  Index: Integer;
  Slot: Integer;
  RecordsBefore: QWord;
  AbandonedBefore: QWord;
begin
  CreateRacingDevice;
  InitializeRequestQueue(Waiting);
  InitializeSpinLock(HeldLock);
  InitializeEvent(CompleterFinished, EventKindNotification, False);
  InitializeEvent(AlerterFinished, EventKindNotification, False);
  InitializeTimer(CompletionTimer);
  InitializeDeferredCall(CompletionCall, @RunCompletionCall, nil);
  RecordsBefore := LiveBoundedRequestCount;
  AbandonedBefore := AbandonedRequestCount;
  PreviousMustEndQuery := ThreadMustEndQueryInUse;
  SetThreadMustEndQuery(@StressMustEndQuery);
  SetRequestGraceForTest(TestGraceMilliseconds);
  SetGiveUpReportsForTest(False);

  StartStressThread(@CompleterMain, nil, 'RacingCompleter');
  SetTimer(CompletionTimer, 1, CompletionCall);
  for Index := 0 to SenderCount - 1 do
  begin
    FillMemory(@Senders[Index], SizeOf(TSender), 0);
    InitializeEvent(Senders[Index].Finished, EventKindNotification, False);
  end;
  for Index := 0 to SenderCount - 1 do
  begin
    Senders[Index].Buffers[0] := AllocateKernelMemory(BatchSize * LargeTransferBytes);
    Check(Senders[Index].Buffers[0] <> nil, 'no memory for the bounded request stress test');
  end;
  for Index := 0 to SenderCount - 1 do
    for Slot := 1 to BatchSize - 1 do
      Senders[Index].Buffers[Slot] := Senders[Index].Buffers[0] + Slot * LargeTransferBytes;
  for Index := 0 to SenderCount - 1 do
    StartStressThread(@SenderMain, @Senders[Index], 'RacingSender');
  StartStressThread(@AlerterMain, nil, 'RacingAlerter');

  if KernelOptionIsSet('boundedstress') then
    SleepMilliseconds(LongStressMilliseconds)
  else
    SleepMilliseconds(StressMilliseconds);
  AtomicStore(SendersStop, 1);
  for Index := 0 to SenderCount - 1 do
    WaitFor(Senders[Index].Finished, 'a bounded request stress sender did not finish');
  WaitFor(AlerterFinished, 'the bounded request stress alerter did not finish');
  { Whatever is still queued or held completes now. }
  AtomicStore(Draining, 1);
  Check(RecordsAreFreed(RecordsBefore), 'bounded requests of the stress test were never freed');
  AtomicStore(CompletersStop, 1);
  WaitFor(CompleterFinished, 'the bounded request stress completer did not finish');
  { A run of the call that began before the stop may have set the
    timer again. }
  CancelDeferredCall(CompletionCall);
  CancelTimer(CompletionTimer);
  CancelDeferredCall(CompletionCall);
  SetRequestGraceForTest(0);
  SetGiveUpReportsForTest(True);
  SetThreadMustEndQuery(PreviousMustEndQuery);

  for Index := 0 to SenderCount - 1 do
  begin
    Check(Senders[Index].Failure = nil, Senders[Index].Failure);
    FreeKernelMemory(Senders[Index].Buffers[0]);
  end;
  Check(WriteMismatches = 0, 'a bounded write reached the driver without the sender''s bytes');
  Check(CompletedCount > 0, 'no bounded request of the stress test was completed');
  Check((GivenUpCount > 0) and (AbandonedRequestCount > AbandonedBefore),
    'no bounded request of the stress test was given up');
  Check(InterruptedCount > 0, 'no bounded read of the stress test was cancelled');
  ReportPassed('bounded requests completed, cancelled and given up at once, from threads and deferred calls');
end;

end.
