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
  Device request queues (docs/architecture/driver-framework.md, "Request
  queues"; the decisions are Io.DeviceQueueRules'): what stands between
  the requests sent to a device and its driver, so that a stop, a
  restart or a removal is the queue's business and not each driver's.

  Two ways in:

  - requests (TIoRequest): the driver's dispatch routine hands each to
    SubmitDeviceRequest and returns what it returns (StatusPending, or
    a status when the queue failed it or the driver finished it at
    once). The queue gives requests to the driver's start routine
    (TDeviceQueueStart) as its mode allows, possibly at dispatch level
    from a completion; the driver ends each with
    CompleteDeviceRequest. In manual mode the driver takes them
    (TakeDeviceRequest) when it wants them;
  - a gate, for callers that wait in their own thread (the block
    class's transfers): EnterDeviceQueue waits while the queue holds
    and fails while it fails; LeaveDeviceQueue after.

  Fencing: HoldDeviceQueue (a restart, a rebind: new requests wait),
  FailDeviceQueue (an unbind, a removal: waiting and new requests fail
  with ErrorNoDevice), DrainDeviceQueue (wait, with a deadline, until
  the driver has none: then it may be stopped), ReleaseDeviceQueue
  (running again: what waited goes to the driver). A request waiting in
  the queue can be cancelled (CancelRequest) as in any request queue.

  The time of the driver's last progress while it has requests is kept
  (OldestInDriverMilliseconds: since a request went in to a driver that
  had none, or since the last completion), as Linux's netdev watchdog
  reads a queue's trans_start: the class's request watchdog
  (Io.RequestWatchdog, migration phase 9) asks DeviceQueueStalled once
  a second, which says so once per stall.

  Fault injection's request-lose=N (driver.inject=, Io.FaultInjection):
  the Nth request the queue would give the driver is kept instead, in
  the driver's count, as a request the driver lost; a drain (the
  driver's stop) or a failing queue ends what was lost with
  ErrorTimedOut, as a controller's reset aborts what it had.
}
unit Io.DeviceQueues;

{$mode objfpc}

interface

uses
  Kernel.SpinLock,
  Kernel.Events,
  Io.Manager,
  Io.DeviceQueueRules;

type
  PDeviceQueue = ^TDeviceQueue;
  { Gives Request to the driver: ErrorNone or an error when it finished
    at once (the queue completes it), StatusPending when the driver
    completes it later with CompleteDeviceRequest. At passive or
    dispatch level. }
  TDeviceQueueStart = function(Queue: PDeviceQueue; Request: PIoRequest): LongInt;

  TDeviceQueue = record
    Lock: TSpinLock;
    Counts: TDeviceQueueCounts;
    Waiting: TRequestQueue;
    Start: TDeviceQueueStart;
    Context: Pointer;
    { Signaled while the driver has no request of the queue's (and no
      caller is inside the gate). }
    Drained: TEvent;
    { Signaled while the queue is not holding (the gate's waiters). }
    NotHolding: TEvent;
    { When the oldest request still in the driver went in (0: none). }
    OldestStart: QWord;
    Name: PChar;
    { The node whose driver the queue serves (its ledger owner when it
      was set up), nil for the kernel's. }
    Node: Pointer;
    { The current stall was reported (cleared by progress). }
    StallReported: Boolean;
    { Its requests are counted for Node (Io.DeviceCounters). }
    CountsRequests: Boolean;
    { Holds so far (HoldDeviceQueue): a request that failed while one
      began is retried by its class (Io.BlockDevice.TransferBlocks). }
    HoldCount: QWord;
    { request-lose's requests. }
    Lost: array[0..3] of PIoRequest;
    LostCount: LongInt;
  end;

{ Mode, Limit (parallel), the driver's start routine (nil: manual mode
  only, or a gate) and its context. }
procedure InitializeDeviceQueue(out Queue: TDeviceQueue; Name: PChar; Mode: TDeviceQueueMode; Limit: LongInt;
  Start: TDeviceQueueStart; Context: Pointer);
function SubmitDeviceRequest(var Queue: TDeviceQueue; var Request: TIoRequest): LongInt;
{ The driver finished Request (one the queue gave it, or took): it is
  completed with Status, and the next waiting one is given. }
procedure CompleteDeviceRequest(var Queue: TDeviceQueue; var Request: TIoRequest; Status: LongInt);
{ Manual mode: the oldest waiting request, now the driver's; nil when
  none waits or the queue does not run. }
function TakeDeviceRequest(var Queue: TDeviceQueue): PIoRequest;

{ The gate: ErrorNone (then LeaveDeviceQueue) once the queue runs, or
  ErrorNoDevice while it fails. Passive level. }
function EnterDeviceQueue(var Queue: TDeviceQueue): LongInt;
procedure LeaveDeviceQueue(var Queue: TDeviceQueue);

procedure HoldDeviceQueue(var Queue: TDeviceQueue);
procedure FailDeviceQueue(var Queue: TDeviceQueue);
{ Passive level: True once the driver has nothing of the queue's,
  False if Milliseconds passed first. }
function DrainDeviceQueue(var Queue: TDeviceQueue; Milliseconds: QWord): Boolean;
procedure ReleaseDeviceQueue(var Queue: TDeviceQueue);

function DeviceQueueState(var Queue: TDeviceQueue): TDeviceQueueState;
{ How many times the queue was held so far. }
function DeviceQueueHoldCount(var Queue: TDeviceQueue): QWord;
function DeviceQueueInDriver(var Queue: TDeviceQueue): LongInt;
{ How long the driver has had requests without completing one (0:
  none in it). }
function OldestInDriverMilliseconds(var Queue: TDeviceQueue): QWord;
{ True, once per stall, when the driver has had requests for Limit
  milliseconds without completing one. Any level up to dispatch. }
function DeviceQueueStalled(var Queue: TDeviceQueue; Limit: QWord): Boolean;

implementation

uses
  Abi.SystemCalls,
  Kernel.Clock,
  Kernel.Threads,
  Kernel.PriorityLevel,
  Kernel.LedgerOwners,
  Io.DeviceNodes,
  Io.FaultInjectionRules,
  Io.FaultInjection,
  Io.DeviceCounters,
  Kernel.RecoveryPoints;

procedure InitializeDeviceQueue(out Queue: TDeviceQueue; Name: PChar; Mode: TDeviceQueueMode; Limit: LongInt;
  Start: TDeviceQueueStart; Context: Pointer);
begin
  InitializeSpinLock(Queue.Lock);
  Queue.Counts.Mode := Mode;
  Queue.Counts.State := DeviceQueueRunning;
  Queue.Counts.Limit := Limit;
  Queue.Counts.InDriver := 0;
  Queue.Counts.Waiting := 0;
  InitializeRequestQueue(Queue.Waiting);
  Queue.Start := Start;
  Queue.Context := Context;
  InitializeEvent(Queue.Drained, EventKindNotification, True);
  InitializeEvent(Queue.NotHolding, EventKindNotification, True);
  Queue.OldestStart := 0;
  Queue.Name := Name;
  Queue.Node := nil;
  if CurrentLedgerOwner <> LedgerOwnerKernel then
    Queue.Node := FindDeviceNode(CurrentLedgerOwner);
  { A queue that hands requests over counts them for the node
    (Io.DeviceCounters); a gate (no start routine, not manual) does not. }
  Queue.CountsRequests := (Start <> nil) or (Mode = DeviceQueueManual);
  if Queue.CountsRequests and (Queue.Node <> nil) then
    PDeviceNode(Queue.Node)^.Counters.CountsRequests := True;
  Queue.StallReported := False;
  Queue.LostCount := 0;
end;

{ The lock held: the counts as the list is (a cancelled request leaves
  the list without the queue hearing of it). }
procedure RefreshWaitingLocked(var Queue: TDeviceQueue);
begin
  if RequestQueueIsEmpty(Queue.Waiting) then
    Queue.Counts.Waiting := 0
  else
    Queue.Counts.Waiting := 1;
end;

{ The lock held: one more in the driver. }
procedure EnterDriverLocked(var Queue: TDeviceQueue);
begin
  if Queue.Counts.InDriver = 0 then
  begin
    ResetEvent(Queue.Drained);
    Queue.OldestStart := UptimeMilliseconds;
  end;
  Inc(Queue.Counts.InDriver);
end;

{ The lock held: one fewer in the driver. }
procedure LeaveDriverLocked(var Queue: TDeviceQueue);
begin
  if Queue.Counts.InDriver > 0 then
    Dec(Queue.Counts.InDriver);
  Queue.StallReported := False;
  if Queue.Counts.InDriver = 0 then
  begin
    Queue.OldestStart := 0;
    SignalEvent(Queue.Drained);
  end
  else
    { Progress: the watchdog's clock starts again. }
    Queue.OldestStart := UptimeMilliseconds;
end;

{ request-lose: this request is the one the driver loses. }
function LoseRequest(var Queue: TDeviceQueue; Request: PIoRequest): Boolean;
var
  PreviousLevel: TPriorityLevel;
  Node: PDeviceNode;
begin
  Result := False;
  Node := PDeviceNode(Queue.Node);
  if not FaultInjectionIsActive or (Node = nil) or (Node^.Driver = nil) or
     not CountInjectionEvent(Node^.Driver^.Name, InjectionRequestLose) then
    Exit;
  PreviousLevel := AcquireSpinLock(Queue.Lock);
  if Queue.LostCount <= High(Queue.Lost) then
  begin
    Queue.Lost[Queue.LostCount] := Request;
    Inc(Queue.LostCount);
    Result := True;
  end;
  ReleaseSpinLock(Queue.Lock, PreviousLevel);
end;

{ Ends what request-lose kept (not holding the lock). }
procedure EndLostRequests(var Queue: TDeviceQueue);
var
  PreviousLevel: TPriorityLevel;
  Request: PIoRequest;
begin
  repeat
    Request := nil;
    PreviousLevel := AcquireSpinLock(Queue.Lock);
    if Queue.LostCount > 0 then
    begin
      Dec(Queue.LostCount);
      Request := Queue.Lost[Queue.LostCount];
      LeaveDriverLocked(Queue);
    end;
    ReleaseSpinLock(Queue.Lock, PreviousLevel);
    if Request = nil then
      Exit;
    if Queue.CountsRequests then
      CountRequestFinished(PDeviceNode(Queue.Node), Request^, ErrorTimedOut);
    CompleteRequest(Request^, ErrorTimedOut);
  until False;
end;

{ Gives Request to the driver (not holding the lock); a status other
  than StatusPending means it finished: counted out here. }
type
  TQueueStartCall = record
    Queue: PDeviceQueue;
    Request: PIoRequest;
    Status: LongInt;
  end;
  PQueueStartCall = ^TQueueStartCall;

procedure CallQueueStart(Argument: Pointer);
begin
  PQueueStartCall(Argument)^.Status :=
    PQueueStartCall(Argument)^.Queue^.Start(PQueueStartCall(Argument)^.Queue, PQueueStartCall(Argument)^.Request);
end;

function StartInDriver(var Queue: TDeviceQueue; Request: PIoRequest): LongInt;
var
  PreviousLevel: TPriorityLevel;
  Call: TQueueStartCall;
  Owner: LongWord;
begin
  if Queue.CountsRequests then
    CountRequestStarted(PDeviceNode(Queue.Node), Request^);
  if LoseRequest(Queue, Request) then
  begin
    if Queue.Node <> nil then
      SayInjection(PDeviceNode(Queue.Node)^.Driver^.Name, InjectionRequestLose, Queue.Name);
    Exit(StatusPending);
  end;
  { A fault in the driver's start of the request is unwound here: the
    request fails and the node goes to the recovery ladder. }
  Call.Queue := @Queue;
  Call.Request := Request;
  Call.Status := ErrorIo;
  Owner := 0;
  if Queue.Node <> nil then
    Owner := LongWord(PDeviceNode(Queue.Node)^.Id);
  { fault-after=N: the Nth request faults in the driver's context. }
  if FaultAfterWanted(Queue.Node) then
  begin
    if Queue.Node <> nil then
      SayInjection(PDeviceNode(Queue.Node)^.Driver^.Name, InjectionFaultAfter, Queue.Name);
    CallFaultingOnPurpose(Owner, 'request start');
    Result := ErrorIo;
  end
  else if CallRecoverable(@CallQueueStart, @Call, Owner, 'request start') then
    Result := Call.Status
  else
    Result := ErrorIo;
  if Result <> StatusPending then
  begin
    PreviousLevel := AcquireSpinLock(Queue.Lock);
    LeaveDriverLocked(Queue);
    ReleaseSpinLock(Queue.Lock, PreviousLevel);
    if Queue.CountsRequests then
      CountRequestFinished(PDeviceNode(Queue.Node), Request^, Result);
  end;
end;

{ Gives the driver what waits, as long as the mode allows. }
procedure DispatchWaiting(var Queue: TDeviceQueue);
var
  PreviousLevel: TPriorityLevel;
  Next: PIoRequest;
  Status: LongInt;
begin
  if Queue.Start = nil then
    Exit;
  repeat
    PreviousLevel := AcquireSpinLock(Queue.Lock);
    RefreshWaitingLocked(Queue);
    Next := nil;
    if MayDispatchWaiting(Queue.Counts) then
    begin
      Next := TakeQueuedRequest(Queue.Waiting);
      if Next <> nil then
        EnterDriverLocked(Queue);
    end;
    ReleaseSpinLock(Queue.Lock, PreviousLevel);
    if Next = nil then
      Exit;
    Status := StartInDriver(Queue, Next);
    if Status <> StatusPending then
      CompleteRequest(Next^, Status);
  until False;
end;

{ Fails every waiting request (not holding the lock). }
procedure FailWaiting(var Queue: TDeviceQueue);
var
  Next: PIoRequest;
begin
  repeat
    Next := TakeQueuedRequest(Queue.Waiting);
    if Next = nil then
      Exit;
    CompleteRequest(Next^, ErrorNoDevice);
  until False;
end;

function SubmitDeviceRequest(var Queue: TDeviceQueue; var Request: TIoRequest): LongInt;
var
  PreviousLevel: TPriorityLevel;
  Arrival: TDeviceQueueArrival;
begin
  PreviousLevel := AcquireSpinLock(Queue.Lock);
  RefreshWaitingLocked(Queue);
  Arrival := DecideArrival(Queue.Counts);
  if (Arrival = QueueArrivalDispatch) and (Queue.Start = nil) then
    Arrival := QueueArrivalWait;
  case Arrival of
    QueueArrivalDispatch:
      EnterDriverLocked(Queue);
    QueueArrivalWait:
      if not QueueRequest(Queue.Waiting, Request) then
      begin
        ReleaseSpinLock(Queue.Lock, PreviousLevel);
        Exit(ErrorInterrupted);
      end;
  end;
  ReleaseSpinLock(Queue.Lock, PreviousLevel);
  case Arrival of
    QueueArrivalFail: Result := ErrorNoDevice;
    QueueArrivalWait: Result := StatusPending;
  else
    Result := StartInDriver(Queue, @Request);
  end;
end;

procedure CompleteDeviceRequest(var Queue: TDeviceQueue; var Request: TIoRequest; Status: LongInt);
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Queue.Lock);
  LeaveDriverLocked(Queue);
  ReleaseSpinLock(Queue.Lock, PreviousLevel);
  if Queue.CountsRequests then
    CountRequestFinished(PDeviceNode(Queue.Node), Request, Status);
  CompleteRequest(Request, Status);
  DispatchWaiting(Queue);
end;

function TakeDeviceRequest(var Queue: TDeviceQueue): PIoRequest;
var
  PreviousLevel: TPriorityLevel;
begin
  Result := nil;
  PreviousLevel := AcquireSpinLock(Queue.Lock);
  RefreshWaitingLocked(Queue);
  if MayTakeWaiting(Queue.Counts) then
  begin
    Result := TakeQueuedRequest(Queue.Waiting);
    if Result <> nil then
      EnterDriverLocked(Queue);
  end;
  ReleaseSpinLock(Queue.Lock, PreviousLevel);
  if (Result <> nil) and Queue.CountsRequests then
    CountRequestStarted(PDeviceNode(Queue.Node), Result^);
end;

function EnterDeviceQueue(var Queue: TDeviceQueue): LongInt;
var
  PreviousLevel: TPriorityLevel;
begin
  repeat
    PreviousLevel := AcquireSpinLock(Queue.Lock);
    case Queue.Counts.State of
      DeviceQueueRunning:
        begin
          EnterDriverLocked(Queue);
          ReleaseSpinLock(Queue.Lock, PreviousLevel);
          Exit(ErrorNone);
        end;
      DeviceQueueFailing:
        begin
          ReleaseSpinLock(Queue.Lock, PreviousLevel);
          Exit(ErrorNoDevice);
        end;
    end;
    ReleaseSpinLock(Queue.Lock, PreviousLevel);
    WaitForEvent(Queue.NotHolding);
  until False;
end;

procedure LeaveDeviceQueue(var Queue: TDeviceQueue);
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Queue.Lock);
  LeaveDriverLocked(Queue);
  ReleaseSpinLock(Queue.Lock, PreviousLevel);
end;

procedure HoldDeviceQueue(var Queue: TDeviceQueue);
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Queue.Lock);
  Queue.Counts.State := DeviceQueueHolding;
  Inc(Queue.HoldCount);
  CountQueueHold(PDeviceNode(Queue.Node));
  ResetEvent(Queue.NotHolding);
  ReleaseSpinLock(Queue.Lock, PreviousLevel);
end;

function DeviceQueueHoldCount(var Queue: TDeviceQueue): QWord;
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Queue.Lock);
  Result := Queue.HoldCount;
  ReleaseSpinLock(Queue.Lock, PreviousLevel);
end;

procedure FailDeviceQueue(var Queue: TDeviceQueue);
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Queue.Lock);
  Queue.Counts.State := DeviceQueueFailing;
  { The gate's waiters look again, and fail. }
  SignalEvent(Queue.NotHolding);
  ReleaseSpinLock(Queue.Lock, PreviousLevel);
  FailWaiting(Queue);
  EndLostRequests(Queue);
end;

function DrainDeviceQueue(var Queue: TDeviceQueue; Milliseconds: QWord): Boolean;
begin
  EndLostRequests(Queue);
  Result := WaitForEventWithOptions(Queue.Drained, Milliseconds, False) = WaitSignaled;
end;

procedure ReleaseDeviceQueue(var Queue: TDeviceQueue);
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Queue.Lock);
  Queue.Counts.State := DeviceQueueRunning;
  SignalEvent(Queue.NotHolding);
  ReleaseSpinLock(Queue.Lock, PreviousLevel);
  DispatchWaiting(Queue);
end;

function DeviceQueueState(var Queue: TDeviceQueue): TDeviceQueueState;
begin
  Result := Queue.Counts.State;
end;

function DeviceQueueInDriver(var Queue: TDeviceQueue): LongInt;
begin
  Result := Queue.Counts.InDriver;
end;

function OldestInDriverMilliseconds(var Queue: TDeviceQueue): QWord;
var
  Started: QWord;
  Now: QWord;
begin
  Started := Queue.OldestStart;
  if Started = 0 then
    Exit(0);
  Now := UptimeMilliseconds;
  if Now <= Started then
    Exit(0);
  Result := Now - Started;
end;

function DeviceQueueStalled(var Queue: TDeviceQueue; Limit: QWord): Boolean;
var
  PreviousLevel: TPriorityLevel;
  Started: QWord;
  Now: QWord;
begin
  Result := False;
  if Limit = 0 then
    Exit;
  PreviousLevel := AcquireSpinLock(Queue.Lock);
  Started := Queue.OldestStart;
  Now := UptimeMilliseconds;
  if (Started <> 0) and (Now > Started) and (Now - Started >= Limit) and not Queue.StallReported then
  begin
    Queue.StallReported := True;
    Result := True;
  end;
  ReleaseSpinLock(Queue.Lock, PreviousLevel);
end;

end.
