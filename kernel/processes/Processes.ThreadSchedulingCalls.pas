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
  How the threads of any process are scheduled, for a task manager:
  CallListThreadScheduling describes each thread (its policy, quality
  of service, base and current priority, processor, affinity, times and
  context switches); CallSetProcessThreadQos and
  CallSetProcessThreadScheduling change a thread of another process (or
  all of them) as CallSetThreadQos and CallSetThreadScheduling change
  the caller's own.

  Who may: anyone lists; root changes any process, others the processes
  of their own user (as for nice values and priority classes), the
  real-time policies only up to the target's real-time allowance
  (Processes.ThreadControl.SetThreadSchedulingAs).
}
unit Processes.ThreadSchedulingCalls;

{$mode objfpc}

interface

function PerformListThreadScheduling(ProcessId: QWord; BufferAddress: QWord; Capacity: QWord): Int64;
function PerformSetProcessThreadQos(ProcessId, ThreadId, Qos: QWord): Int64;
function PerformSetProcessThreadScheduling(ProcessId, ThreadId, Policy, Priority, ParametersAddress: QWord): Int64;

implementation

uses
  Runtime.Memory,
  Abi.SystemCalls,
  Memory.KernelHeap,
  Kernel.Threads,
  Kernel.Processors,
  Kernel.ProcessorSets,
  Kernel.ProcessorTime,
  Objects.Manager,
  Processes.Process,
  Processes.Thread,
  Processes.ThreadControl,
  Processes.SecurityCalls,
  Processes.UserAccess;

const
  { The most threads one call describes, as CallListThreads. }
  MaximumListedThreads = 4096;
  { Threads changed per pass when all of a process's are. }
  BatchSize = 64;

type
  TSchedulingListing = record
    Records: PAbiThreadSchedulingDetails;
    Capacity: QWord;
    Count: QWord;
  end;
  PSchedulingListing = ^TSchedulingListing;

  { Threads of a process collected under its thread list lock, each
    referenced, to be changed outside it: the thread asked for, or (every
    thread, AllThreadsOfProcess) the next BatchSize by id after the
    ones done, whose ids a first look picks. }
  TThreadBatch = record
    ThreadId: QWord;
    AfterThreadId: QWord;
    IdCount: Integer;
    Ids: array[0..BatchSize - 1] of QWord;
    Count: Integer;
    Threads: array[0..BatchSize - 1] of PThread;
  end;
  PThreadBatch = ^TThreadBatch;

function Failure(Error: LongInt): Int64;
begin
  Result := -Int64(Error);
end;

function StateOf(Thread: PThread): LongWord;
begin
  if Thread^.SuspendCount > 0 then
    Exit(ThreadDetailsSuspended);
  case Thread^.ControlBlock.State of
    ThreadStateRunning: Result := ThreadDetailsRunning;
    ThreadStateReady, ThreadStateInitialized: Result := ThreadDetailsReady;
    ThreadStateWaiting: Result := ThreadDetailsWaiting;
  else
    Result := ThreadDetailsExiting;
  end;
end;

{ How many of the processors that exist the affinity allows. }
function AllowedProcessorCount(const Affinity: TProcessorSet): LongWord;
var
  Index: LongWord;
begin
  Result := 0;
  Index := 0;
  while Index < ProcessorTotal do
  begin
    if ProcessorSetHas(Affinity, Index) then
      Inc(Result);
    Inc(Index);
  end;
end;

{ Under the thread list lock: fills the kernel buffer only (the thread's
  times take its last processor's lock, as GetProcessTimes does). }
procedure DescribeThreadScheduling(Thread: PThread; Context: Pointer);
var
  Listing: PSchedulingListing;
  Details: PAbiThreadSchedulingDetails;
  Block: PThreadControlBlock;
  Times: TThreadTimes;
begin
  Listing := PSchedulingListing(Context);
  if Listing^.Count < Listing^.Capacity then
  begin
    Details := Listing^.Records + Listing^.Count;
    Block := @Thread^.ControlBlock;
    Details^.ThreadId := Block^.ThreadId;
    GetThreadTimes(Block, Times);
    Details^.ProcessorNanoseconds := Times.RunNanoseconds;
    SplitRunTime(Times, Details^.UserNanoseconds, Details^.KernelNanoseconds);
    Details^.VoluntarySwitches := Block^.VoluntarySwitches;
    Details^.InvoluntarySwitches := Block^.InvoluntarySwitches;
    Details^.State := StateOf(Thread);
    Details^.Policy := Block^.SchedulingPolicy;
    Details^.Qos := Block^.Qos;
    Details^.CurrentPriority := Block^.Priority;
    Details^.BasePriority := Block^.BasePriority;
    Details^.LastProcessor := Block^.LastProcessorIndex;
    Details^.Utilisation := Block^.Utilisation;
    if Block^.SchedulingPolicy = SchedulingPolicyDeadline then
    begin
      Details^.Deadline.RuntimeNanoseconds := Block^.DeadlineRuntime;
      Details^.Deadline.DeadlineNanoseconds := Block^.DeadlineRelative;
      Details^.Deadline.PeriodNanoseconds := Block^.DeadlinePeriod;
    end;
    if ProcessorSetIsFull(Block^.AffinityMask) or ProcessorSetIsEmpty(Block^.AffinityMask) then
    begin
      Details^.AllowedProcessors := ProcessorTotal;
      Details^.Flags := Details^.Flags or ThreadSchedulingDefaultAffinity;
    end
    else
      Details^.AllowedProcessors := AllowedProcessorCount(Block^.AffinityMask);
    if Block^.Priority > Block^.BasePriority then
      Details^.Flags := Details^.Flags or ThreadSchedulingBoosted;
    if Block^.InheritedPriority > 0 then
      Details^.Flags := Details^.Flags or ThreadSchedulingPriorityInherited;
    if Block^.DeadlineThrottled then
      Details^.Flags := Details^.Flags or ThreadSchedulingDeadlineThrottled;
  end;
  Inc(Listing^.Count);
end;

function PerformListThreadScheduling(ProcessId: QWord; BufferAddress: QWord; Capacity: QWord): Int64;
var
  Process: PProcess;
  Listing: TSchedulingListing;
  Copied: QWord;
  Error: LongInt;
begin
  if Capacity > MaximumListedThreads then
    Capacity := MaximumListedThreads;
  if (Capacity > 0) and
     not UserRangeIsValid(BufferAddress, Capacity * SizeOf(TAbiThreadSchedulingDetails), True) then
    Exit(Failure(ErrorBadAddress));
  FillMemory(@Listing, SizeOf(Listing), 0);
  Listing.Capacity := Capacity;
  if Capacity > 0 then
  begin
    Listing.Records := PAbiThreadSchedulingDetails(
      AllocateZeroedKernelMemory(Capacity * SizeOf(TAbiThreadSchedulingDetails)));
    if Listing.Records = nil then
      Exit(Failure(ErrorOutOfMemory));
  end;
  LockProcessRegistryShared;
  if ProcessId = 0 then
    Process := CurrentProcess
  else
    Process := FindRunningProcessLocked(ProcessId);
  if Process <> nil then
    VisitProcessThreads(Process, @DescribeThreadScheduling, @Listing);
  UnlockProcessRegistry;
  Error := ErrorNone;
  if Process = nil then
    Error := ErrorNotFound
  else if Capacity > 0 then
  begin
    Copied := Listing.Count;
    if Copied > Capacity then
      Copied := Capacity;
    if Copied > 0 then
      Error := CopyToUser(BufferAddress, Listing.Records, Copied * SizeOf(TAbiThreadSchedulingDetails));
  end;
  FreeKernelMemory(Listing.Records);
  if Error <> ErrorNone then
    Exit(Failure(Error));
  Result := Int64(Listing.Count);
end;

{ Root, the process itself, or one of its user. }
function MayAdjust(Caller, Target: PProcess): Boolean;
var
  CallerUserId: LongWord;
begin
  CallerUserId := Caller^.Credentials.EffectiveUserId;
  Result := (CallerUserId = RootUserId) or (Caller = Target) or
    (CallerUserId = Target^.Credentials.RealUserId) or (CallerUserId = Target^.Credentials.EffectiveUserId);
end;

{ Under the thread list lock: keeps the BatchSize smallest ids above
  AfterThreadId, in order. }
procedure PickThreadIds(Thread: PThread; Context: Pointer);
var
  Batch: PThreadBatch;
  Id: QWord;
  Position, Index: Integer;
begin
  Batch := PThreadBatch(Context);
  Id := Thread^.ControlBlock.ThreadId;
  if not Thread^.IsUserThread or (Id <= Batch^.AfterThreadId) then
    Exit;
  if (Batch^.IdCount = BatchSize) and (Id >= Batch^.Ids[BatchSize - 1]) then
    Exit;
  Position := 0;
  while (Position < Batch^.IdCount) and (Batch^.Ids[Position] < Id) do
    Inc(Position);
  if Batch^.IdCount < BatchSize then
    Inc(Batch^.IdCount);
  for Index := Batch^.IdCount - 1 downto Position + 1 do
    Batch^.Ids[Index] := Batch^.Ids[Index - 1];
  Batch^.Ids[Position] := Id;
end;

{ Under the thread list lock: references the threads picked. }
procedure CollectThreads(Thread: PThread; Context: Pointer);
var
  Batch: PThreadBatch;
  Index: Integer;
begin
  Batch := PThreadBatch(Context);
  if (Batch^.Count >= BatchSize) or not Thread^.IsUserThread then
    Exit;
  for Index := 0 to Batch^.IdCount - 1 do
    if Batch^.Ids[Index] = Thread^.ControlBlock.ThreadId then
    begin
      ReferenceObject(Thread);
      Batch^.Threads[Batch^.Count] := Thread;
      Inc(Batch^.Count);
      Exit;
    end;
end;

type
  TThreadChange = function(Caller: PProcess; Thread: PThread; Context: Pointer): LongInt;

{ Applies Change to thread ThreadId of process ProcessId, or to all its
  threads (a batch at a time, outside the thread list lock; the first
  failure is the result). }
function ChangeThreads(ProcessId, ThreadId: QWord; Change: TThreadChange; Context: Pointer): LongInt;
const
  MaximumPasses = 1024;
var
  Caller: PProcess;
  Target: PProcess;
  Batch: TThreadBatch;
  Index, Pass: Integer;
  Error: LongInt;
  FoundAny: Boolean;
begin
  Caller := CurrentProcess;
  if ProcessId = 0 then
  begin
    Target := Caller;
    ReferenceObject(Target);
  end
  else
    Target := ReferenceProcess(ProcessId);
  if Target = nil then
    Exit(ErrorNoSuchProcess);
  if not MayAdjust(Caller, Target) then
  begin
    DereferenceObject(Target);
    Exit(ErrorNotPermitted);
  end;
  Result := ErrorNone;
  FoundAny := False;
  FillMemory(@Batch, SizeOf(Batch), 0);
  Batch.ThreadId := ThreadId;
  for Pass := 1 to MaximumPasses do
  begin
    Batch.Count := 0;
    if ThreadId = AllThreadsOfProcess then
    begin
      Batch.IdCount := 0;
      VisitProcessThreads(Target, @PickThreadIds, @Batch);
      if Batch.IdCount = 0 then
        Break;
    end
    else
    begin
      Batch.IdCount := 1;
      Batch.Ids[0] := ThreadId;
    end;
    VisitProcessThreads(Target, @CollectThreads, @Batch);
    if Batch.IdCount > 0 then
      Batch.AfterThreadId := Batch.Ids[Batch.IdCount - 1];
    for Index := 0 to Batch.Count - 1 do
    begin
      FoundAny := True;
      Error := Change(Caller, Batch.Threads[Index], Context);
      if (Error <> ErrorNone) and (Result = ErrorNone) then
        Result := Error;
      DereferenceObject(Batch.Threads[Index]);
    end;
    if (ThreadId <> AllThreadsOfProcess) or (Result <> ErrorNone) then
      Break;
  end;
  DereferenceObject(Target);
  if not FoundAny then
    Result := ErrorNotFound;
end;

function ChangeQos(Caller: PProcess; Thread: PThread; Context: Pointer): LongInt;
begin
  Result := SetThreadQos(Thread, PLongWord(Context)^);
end;

function PerformSetProcessThreadQos(ProcessId, ThreadId, Qos: QWord): Int64;
var
  Level: LongWord;
begin
  if Qos > ThreadQosMaintenance then
    Exit(Failure(ErrorInvalidArgument));
  Level := LongWord(Qos);
  Result := Failure(ChangeThreads(ProcessId, ThreadId, @ChangeQos, @Level));
end;

type
  TSchedulingChange = record
    Policy: LongWord;
    Priority: LongWord;
    Parameters: TAbiDeadlineParameters;
  end;
  PSchedulingChange = ^TSchedulingChange;

function ChangeScheduling(Caller: PProcess; Thread: PThread; Context: Pointer): LongInt;
var
  Change: PSchedulingChange;
begin
  Change := PSchedulingChange(Context);
  Result := SetThreadSchedulingAs(Caller, Thread, Change^.Policy, Change^.Priority, Change^.Parameters);
end;

function PerformSetProcessThreadScheduling(ProcessId, ThreadId, Policy, Priority, ParametersAddress: QWord): Int64;
var
  Change: TSchedulingChange;
begin
  if (Policy > SchedulingPolicyDeadline) or (Priority > High(LongWord)) then
    Exit(Failure(ErrorInvalidArgument));
  FillMemory(@Change, SizeOf(Change), 0);
  Change.Policy := LongWord(Policy);
  Change.Priority := LongWord(Priority);
  if (Policy = SchedulingPolicyDeadline) and
     (CopyFromUser(@Change.Parameters, ParametersAddress, SizeOf(Change.Parameters)) <> ErrorNone) then
    Exit(Failure(ErrorBadAddress));
  Result := Failure(ChangeThreads(ProcessId, ThreadId, @ChangeScheduling, @Change));
end;

end.
