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
  Suspending, resuming, ending and prioritizing threads of a process.

  Like stopping or ending a whole process (Processes.Stopping,
  Processes.Termination), nothing happens to a thread at an arbitrary
  point in the kernel, where it may hold locks. A request marks the
  thread and alerts it; the thread acts on it at its next safe point - a
  system call or interrupt about to return to user mode
  (HoldCurrentThreadIfAsked):

    * suspended: it waits until it has been resumed as often as it was
      suspended; a system call cut short by the suspension runs again,
      so the program does not notice,
    * asked to end: it ends as if it had called CallExitThread (the last
      thread of a process ends the process).

  A thread's priority is its process's (from the nice value) plus an
  offset of -15 .. 15; only root may raise a thread above its process.

  Suspend to idle freezes every user thread at once (FreezeUserThreads):
  a flag every user thread's safe point looks at, so a thread in user
  mode waits there at its next interrupt (each processor is sent one),
  and a thread blocked in the kernel waits there once its call returns
  (a call cut short runs again afterwards, as for a suspension). The
  threads' own suspend counts are not touched; ThawUserThreads lets
  them all go.
}
unit Processes.ThreadControl;

{$mode objfpc}

interface

uses
  Abi.SystemCalls,
  Processes.Process,
  Processes.Thread;

{ The safe point for the current thread. Called at PassiveLevel with
  interrupts enabled. }
procedure HoldCurrentThreadIfAsked;
{ Cheap test for the interrupt return path: does the current thread have
  a suspension or an end to act on? }
function CurrentThreadIsAsked: Boolean;
{ True if the current thread is suspended (and not being ended), so an
  interrupted system call should run again afterwards. }
function CurrentThreadSuspendIsPending: Boolean;

{ Suspend to idle: every user thread waits at its safe point until
  thawed. Returns once the processors were each sent an interrupt and
  WaitMilliseconds passed; how many threads are frozen then. }
function FreezeUserThreads(WaitMilliseconds: LongWord): LongInt;
procedure ThawUserThreads;
function UserThreadsAreFrozen: Boolean;

{ Return the previous suspend count. }
function SuspendThread(Thread: PThread): LongInt;
function ResumeThread(Thread: PThread): LongInt;
procedure RequestThreadExit(Thread: PThread; ExitCode: LongInt);
{ Returns ErrorNone, ErrorInvalidArgument or ErrorNotPermitted. }
function SetThreadPriorityOffset(Thread: PThread; Offset: LongInt): LongInt;
{ Sets Thread's quality of service (Kernel.ThreadQos); ErrorNone or
  ErrorInvalidArgument. The raises of Interactive and Responsive count
  only in processes of the Interactive class and above, or root's. }
function SetThreadQos(Thread: PThread; Qos: LongWord): LongInt;
{ Gives Thread a scheduling policy, as Caller asks: root may set any,
  others up to the real-time allowance of Thread's process (the deadline
  policy needs 31). ErrorNone, ErrorNotPermitted, ErrorInvalidArgument
  or ErrorBusy (the deadline threads would not fit). }
function SetThreadSchedulingAs(Caller: PProcess; Thread: PThread; Policy, Priority: LongWord;
  const Parameters: TAbiDeadlineParameters): LongInt;

function PerformSuspendThread(Handle: Int64): Int64;
function PerformResumeThread(Handle: Int64): Int64;
function PerformTerminateThread(Handle: Int64; ExitCode: QWord): Int64;
function PerformSetThreadPriority(Handle: Int64; Offset: Int64): Int64;
function PerformGetThreadPriority(Handle: Int64): Int64;
function PerformSetThreadQos(Handle: Int64; Qos: QWord): Int64;
function PerformGetThreadQos(Handle: Int64): Int64;
function PerformSetThreadScheduling(Handle: Int64; Policy, Priority, ParametersAddress: QWord): Int64;
function PerformGetThreadScheduling(Handle: Int64; Address: QWord): Int64;
function PerformSetRealTimeAllowance(ProcessId, Highest: QWord): Int64;

implementation

uses
  Runtime.Atomic,
  Kernel.Processors,
  Kernel.Threads,
  Kernel.ThreadQos,
  Hal.Platform,
  Kernel.RealTimePolicy,
  Processes.UserAccess,
  Processes.SecurityCalls,
  Kernel.Events,
  Kernel.Mutex,
  Kernel.Scheduler,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Objects.Manager,
  Processes.Handles,
  Processes.Security,
  Processes.UserProcess,
  Processes.UserThread;

function Failure(Error: LongInt): Int64;
begin
  Result := -Int64(Error);
end;

{ --- The thread itself -------------------------------------------------- }

var
  { Suspend to idle's freeze: set while every user thread is to wait. }
  FreezeRequested: PtrUInt = 0;
  FrozenCount: Int64 = 0;
  ThawEvent: TEvent;
  ThawEventReady: Boolean = False;

function FreezeIsRequested: Boolean;
begin
  Result := AtomicLoad(FreezeRequested) <> 0;
end;

function CurrentThreadIsAsked: Boolean;
var
  Thread: PThread;
begin
  Thread := CurrentThreadObject;
  Result := (Thread <> nil) and Thread^.IsUserThread and
    ((Thread^.SuspendCount > 0) or Thread^.ExitRequested or FreezeIsRequested);
end;

function CurrentThreadSuspendIsPending: Boolean;
var
  Thread: PThread;
begin
  Thread := CurrentThreadObject;
  Result := (Thread <> nil) and Thread^.IsUserThread and ((Thread^.SuspendCount > 0) or FreezeIsRequested) and
    not Thread^.ExitRequested and not Thread^.Process^.TerminationRequested;
end;

{ Waits while the freeze lasts (a thread being ended goes on to end). }
procedure WaitWhileFrozen(Thread: PThread);
begin
  if not ThawEventReady then
    Exit;
  AtomicIncrement(FrozenCount);
  while FreezeIsRequested and not Thread^.ExitRequested and not Thread^.Process^.TerminationRequested do
  begin
    ClearCurrentThreadAlert;
    if FreezeIsRequested then
      WaitForEventWithOptions(ThawEvent, InfiniteTimeout, True);
  end;
  AtomicDecrement(FrozenCount);
end;

function FreezeUserThreads(WaitMilliseconds: LongWord): LongInt;
var
  Index: LongWord;
  Processor: PProcessor;
begin
  if not ThawEventReady then
  begin
    InitializeEvent(ThawEvent, EventKindNotification, False);
    ThawEventReady := True;
  end;
  ResetEvent(ThawEvent);
  AtomicExchange(FreezeRequested, 1);
  { A thread in user mode looks at its next interrupt: each processor
    gets one now (a lone thread's tick may be a second away). }
  for Index := 0 to ProcessorTotal - 1 do
  begin
    Processor := ProcessorByIndex(Index);
    if (Processor <> nil) and Processor^.IsOnline and (Processor <> CurrentProcessor) then
      HalRequestDispatchOn(Processor^.ApicId);
  end;
  if WaitMilliseconds > 0 then
    SleepMilliseconds(WaitMilliseconds);
  Result := LongInt(AtomicFetchAndAdd(FrozenCount, 0));
end;

procedure ThawUserThreads;
begin
  AtomicExchange(FreezeRequested, 0);
  if ThawEventReady then
    SignalEvent(ThawEvent);
end;

function UserThreadsAreFrozen: Boolean;
begin
  Result := FreezeIsRequested;
end;

procedure HoldCurrentThreadIfAsked;
var
  Thread: PThread;
  Process: PProcess;
begin
  if not CurrentThreadIsAsked then
    Exit;
  Thread := CurrentThreadObject;
  Process := Thread^.Process;
  WaitWhileFrozen(Thread);
  while (Thread^.SuspendCount > 0) and not Thread^.ExitRequested and
        not Process^.TerminationRequested do
  begin
    { The suspension alerted this thread; forget that, so the wait
      blocks. Requests to end set their flag before they alert, so they
      are either seen here or end the wait. }
    ClearCurrentThreadAlert;
    { A debugger may read and change its registers meanwhile. }
    Thread^.Debug.IsHeld := True;
    if (Thread^.SuspendCount > 0) and not Thread^.ExitRequested and
       not Process^.TerminationRequested then
      WaitForEventWithOptions(Thread^.ResumeEvent, InfiniteTimeout, True);
    Thread^.Debug.IsHeld := False;
  end;
  if Thread^.ExitRequested and not Process^.TerminationRequested then
    ExitCurrentThread(Thread^.RequestedExitCode);
end;

{ --- Requests -------------------------------------------------------------- }

function SuspendThread(Thread: PThread): LongInt;
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Thread^.Process^.StopLock);
  Result := Thread^.SuspendCount;
  Inc(Thread^.SuspendCount);
  if Result = 0 then
    ResetEvent(Thread^.ResumeEvent);
  ReleaseSpinLock(Thread^.Process^.StopLock, PreviousLevel);
  AlertThread(@Thread^.ControlBlock);
end;

function ResumeThread(Thread: PThread): LongInt;
var
  PreviousLevel: TPriorityLevel;
  Resumed: Boolean;
begin
  PreviousLevel := AcquireSpinLock(Thread^.Process^.StopLock);
  Result := Thread^.SuspendCount;
  if Result > 0 then
    Dec(Thread^.SuspendCount);
  Resumed := (Result = 1);
  ReleaseSpinLock(Thread^.Process^.StopLock, PreviousLevel);
  if Resumed then
    SignalEvent(Thread^.ResumeEvent);
end;

procedure RequestThreadExit(Thread: PThread; ExitCode: LongInt);
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Thread^.Process^.StopLock);
  if not Thread^.ExitRequested then
  begin
    Thread^.RequestedExitCode := ExitCode;
    Thread^.ExitRequested := True;
  end;
  ReleaseSpinLock(Thread^.Process^.StopLock, PreviousLevel);
  { A suspended thread must get to its end. }
  SignalEvent(Thread^.ResumeEvent);
  AlertThread(@Thread^.ControlBlock);
end;

function SetThreadPriorityOffset(Thread: PThread; Offset: LongInt): LongInt;
var
  Process: PProcess;
begin
  if (Offset < ThreadPriorityOffsetLowest) or (Offset > ThreadPriorityOffsetHighest) then
    Exit(ErrorInvalidArgument);
  Process := CurrentProcess;
  if (Offset > 0) and Process^.IsUserProcess and
     (Process^.Credentials.EffectiveUserId <> RootUserId) then
    Exit(ErrorNotPermitted);
  Thread^.PriorityOffset := Offset;
  SetThreadPriority(@Thread^.ControlBlock,
    OffsetPriority(ProcessThreadPriority(Thread^.Process), Offset + Thread^.QosOffset));
  Result := ErrorNone;
end;

function SetThreadQos(Thread: PThread; Qos: LongWord): LongInt;
var
  Process: PProcess;
  MayRaise: Boolean;
begin
  if Qos > HighestQos then
    Exit(ErrorInvalidArgument);
  Process := Thread^.Process;
  MayRaise := not Process^.IsUserProcess or (Process^.PriorityClass >= PriorityClassInteractive) or
    (Process^.Credentials.EffectiveUserId = RootUserId);
  Thread^.QosOffset := QosPriorityOffset(Qos, MayRaise);
  Thread^.ControlBlock.Qos := Qos;
  SetThreadPriority(@Thread^.ControlBlock,
    OffsetPriority(ProcessThreadPriority(Process), Thread^.PriorityOffset + Thread^.QosOffset));
  Result := ErrorNone;
end;

{ --- System calls ----------------------------------------------------------- }

{ A referenced thread of the calling process (CurrentThreadHandle: the
  caller itself), or nil. }
function ReferenceThread(Handle: Int64): PThread;
var
  Caller: PProcess;
  Kind: THandleKind;
  ObjectBody: Pointer;
begin
  if Handle = CurrentThreadHandle then
  begin
    Result := CurrentThreadObject;
    ReferenceObject(Result);
    Exit;
  end;
  Caller := CurrentProcess;
  AcquireMutex(Caller^.Lock);
  if LookupHandle(Caller^.Handles, Handle, Kind, ObjectBody) and (Kind = HandleKindThread) then
    ReferenceObject(ObjectBody)
  else
    ObjectBody := nil;
  ReleaseMutex(Caller^.Lock);
  Result := PThread(ObjectBody);
end;

function PerformSuspendThread(Handle: Int64): Int64;
var
  Thread: PThread;
begin
  Thread := ReferenceThread(Handle);
  if Thread = nil then
    Exit(Failure(ErrorBadHandle));
  Result := SuspendThread(Thread);
  DereferenceObject(Thread);
end;

function PerformResumeThread(Handle: Int64): Int64;
var
  Thread: PThread;
begin
  Thread := ReferenceThread(Handle);
  if Thread = nil then
    Exit(Failure(ErrorBadHandle));
  Result := ResumeThread(Thread);
  DereferenceObject(Thread);
end;

function PerformTerminateThread(Handle: Int64; ExitCode: QWord): Int64;
var
  Thread: PThread;
begin
  Thread := ReferenceThread(Handle);
  if Thread = nil then
    Exit(Failure(ErrorBadHandle));
  RequestThreadExit(Thread, LongInt(ExitCode));
  DereferenceObject(Thread);
  Result := 0;
end;

function PerformSetThreadPriority(Handle: Int64; Offset: Int64): Int64;
var
  Thread: PThread;
begin
  Thread := ReferenceThread(Handle);
  if Thread = nil then
    Exit(Failure(ErrorBadHandle));
  Result := Failure(SetThreadPriorityOffset(Thread, LongInt(Offset)));
  DereferenceObject(Thread);
end;

function PerformGetThreadPriority(Handle: Int64): Int64;
var
  Thread: PThread;
begin
  Thread := ReferenceThread(Handle);
  if Thread = nil then
    Exit(Failure(ErrorBadHandle));
  Result := Thread^.PriorityOffset + ThreadPriorityOffsetBias;
  DereferenceObject(Thread);
end;

type
  TQosBatch = record
    Qos: LongWord;
    Count: Integer;
    Threads: array[0..63] of PThread;
  end;
  PQosBatch = ^TQosBatch;

{ Under the thread list lock: a thread still without the level, held. }
procedure CollectForQos(Thread: PThread; Context: Pointer);
var
  Batch: PQosBatch;
begin
  Batch := PQosBatch(Context);
  if (Batch^.Count <= High(Batch^.Threads)) and Thread^.IsUserThread and
     (Thread^.ControlBlock.Qos <> Batch^.Qos) then
  begin
    ReferenceObject(Thread);
    Batch^.Threads[Batch^.Count] := Thread;
    Inc(Batch^.Count);
  end;
end;

{ Every thread of Process: priorities change outside the thread list
  lock, a batch at a time. }
function SetProcessQos(Process: PProcess; Qos: LongWord): LongInt;
const
  MaximumPasses = 1024;
var
  Batch: TQosBatch;
  Index, Pass: Integer;
begin
  if Qos > HighestQos then
    Exit(ErrorInvalidArgument);
  Batch.Qos := Qos;
  for Pass := 1 to MaximumPasses do
  begin
    Batch.Count := 0;
    VisitProcessThreads(Process, @CollectForQos, @Batch);
    if Batch.Count = 0 then
      Break;
    for Index := 0 to Batch.Count - 1 do
    begin
      SetThreadQos(Batch.Threads[Index], Qos);
      DereferenceObject(Batch.Threads[Index]);
    end;
  end;
  Result := ErrorNone;
end;

function PerformSetThreadQos(Handle: Int64; Qos: QWord): Int64;
var
  Thread: PThread;
begin
  if Handle = EveryThreadHandle then
    Exit(Failure(SetProcessQos(CurrentProcess, LongWord(Qos))));
  Thread := ReferenceThread(Handle);
  if Thread = nil then
    Exit(Failure(ErrorBadHandle));
  Result := Failure(SetThreadQos(Thread, LongWord(Qos)));
  DereferenceObject(Thread);
end;

function PerformGetThreadQos(Handle: Int64): Int64;
var
  Thread: PThread;
begin
  Thread := ReferenceThread(Handle);
  if Thread = nil then
    Exit(Failure(ErrorBadHandle));
  Result := Thread^.ControlBlock.Qos;
  DereferenceObject(Thread);
end;

function SetThreadSchedulingAs(Caller: PProcess; Thread: PThread; Policy, Priority: LongWord;
  const Parameters: TAbiDeadlineParameters): LongInt;
var
  Target: PProcess;
  Needed: LongWord;
begin
  Target := Thread^.Process;
  { What it takes: the priority asked for, 31 for a deadline. }
  Needed := 0;
  if (Policy = SchedulingPolicyFirstInFirstOut) or (Policy = SchedulingPolicyRoundRobin) then
    Needed := Priority
  else if Policy = SchedulingPolicyDeadline then
    Needed := DeadlinePriority;
  if (Needed > 0) and Caller^.IsUserProcess and (Caller^.Credentials.EffectiveUserId <> RootUserId) and
     (Needed > Target^.Credentials.RealTimeAllowance) then
    Exit(ErrorNotPermitted);
  if Policy = SchedulingPolicyNormal then
    Priority := OffsetPriority(ProcessThreadPriority(Target), Thread^.PriorityOffset + Thread^.QosOffset);
  Result := SetThreadSchedulingPolicy(@Thread^.ControlBlock, Policy, Priority, Parameters.RuntimeNanoseconds,
    Parameters.DeadlineNanoseconds, Parameters.PeriodNanoseconds);
end;

function PerformSetThreadScheduling(Handle: Int64; Policy, Priority, ParametersAddress: QWord): Int64;
var
  Thread: PThread;
  Parameters: TAbiDeadlineParameters;
begin
  Parameters.RuntimeNanoseconds := 0;
  Parameters.DeadlineNanoseconds := 0;
  Parameters.PeriodNanoseconds := 0;
  if (Policy = SchedulingPolicyDeadline) and
     (CopyFromUser(@Parameters, ParametersAddress, SizeOf(Parameters)) <> ErrorNone) then
    Exit(Failure(ErrorBadAddress));
  if (Policy > High(LongWord)) or (Priority > High(LongWord)) then
    Exit(Failure(ErrorInvalidArgument));
  Thread := ReferenceThread(Handle);
  if Thread = nil then
    Exit(Failure(ErrorBadHandle));
  Result := Failure(SetThreadSchedulingAs(CurrentProcess, Thread, LongWord(Policy), LongWord(Priority), Parameters));
  DereferenceObject(Thread);
end;

function PerformGetThreadScheduling(Handle: Int64; Address: QWord): Int64;
var
  Thread: PThread;
  Scheduling: TAbiThreadScheduling;
begin
  Thread := ReferenceThread(Handle);
  if Thread = nil then
    Exit(Failure(ErrorBadHandle));
  Scheduling.Policy := Thread^.ControlBlock.SchedulingPolicy;
  Scheduling.Priority := Thread^.ControlBlock.BasePriority;
  Scheduling.Deadline.RuntimeNanoseconds := Thread^.ControlBlock.DeadlineRuntime;
  Scheduling.Deadline.DeadlineNanoseconds := Thread^.ControlBlock.DeadlineRelative;
  Scheduling.Deadline.PeriodNanoseconds := Thread^.ControlBlock.DeadlinePeriod;
  DereferenceObject(Thread);
  if CopyToUser(Address, @Scheduling, SizeOf(Scheduling)) <> ErrorNone then
    Exit(Failure(ErrorBadAddress));
  Result := 0;
end;

function PerformSetRealTimeAllowance(ProcessId, Highest: QWord): Int64;
var
  Target: PProcess;
begin
  if Highest > DeadlinePriority then
    Exit(Failure(ErrorInvalidArgument));
  if CurrentProcess^.Credentials.EffectiveUserId <> RootUserId then
    Exit(Failure(ErrorNotPermitted));
  Target := ReferenceProcess(ProcessId);
  if Target = nil then
    Exit(Failure(ErrorNoSuchProcess));
  AcquireMutex(Target^.Lock);
  Target^.Credentials.RealTimeAllowance := LongWord(Highest);
  ReleaseMutex(Target^.Lock);
  DereferenceObject(Target);
  Result := 0;
end;

end.
