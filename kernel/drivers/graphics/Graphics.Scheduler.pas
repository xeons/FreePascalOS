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
  A job scheduler per hardware ring (docs/Graphics.md, "The scheduler";
  Linux's drm_sched, MIT, as the model - written for this kernel).

  A job is one submission: its dependencies (fences) and a finished fence
  of its own, handed out at once (to sync objects, to buffers) and
  signalled when the hardware is done with it. Jobs wait in their
  context's entity, in order; the scheduler's thread picks the next one
  whose dependencies have signalled (Graphics.SchedulerQueues: priority,
  round robin, the ring's depth), has the driver run it (RunJob, which
  writes the ring and returns the hardware fence), and when that fence
  signals, signals the job's finished fence with its error and lets the
  driver free the job. A job still on the hardware after the timeout is
  reported to the driver (TimedOutJob: reset the engine, mark the
  context guilty; docs/Graphics.md, "Resets").

  A dependency that has not signalled wakes the thread when it does; the
  hardware fence's callback runs at dispatch level and only queues the
  job as done and wakes the thread, which does the rest at passive level.
}
unit Graphics.Scheduler;

{$mode objfpc}
{$pointermath on}

interface

uses
  Kernel.SpinLock,
  Kernel.Events,
  Graphics.SchedulerQueues,
  Graphics.Fences;

type
  PGraphicsScheduler = ^TGraphicsScheduler;
  PGraphicsJob = ^TGraphicsJob;
  PGraphicsSchedulerEntity = ^TGraphicsSchedulerEntity;

  TSchedulerOperations = record
    { Gives the job to the hardware; returns the fence the hardware
      signals when it is done (a reference for the scheduler), nil if it
      could not (the job fails with ErrorCanceled). }
    RunJob: function(Scheduler: PGraphicsScheduler; Job: PGraphicsJob): PGraphicsFence;
    { The job has been on the hardware longer than the timeout. }
    TimedOutJob: procedure(Scheduler: PGraphicsScheduler; Job: PGraphicsJob);
    { The job is done (its finished fence signalled): free the driver's
      part. nil: nothing to free. }
    FreeJob: procedure(Scheduler: PGraphicsScheduler; Job: PGraphicsJob);
  end;
  PSchedulerOperations = ^TSchedulerOperations;

  TGraphicsSchedulerEntity = record
    Queue: TSchedulerEntity;
    Scheduler: PGraphicsScheduler;
    { The timeline of its jobs' finished fences. }
    FenceContext: QWord;
    Sequence: QWord;
    { The context it belongs to (the driver's). }
    Owner: Pointer;
  end;

  TGraphicsJob = record
    Link: TSchedulerJobLink;
    Entity: PGraphicsSchedulerEntity;
    Dependencies: PPointer;
    DependencyCount: LongWord;
    DependencyCapacity: LongWord;
    DependencyCallbacks: PFenceCallback;
    { The dependencies' memory once they outgrew the job's own (freed with
      the job). }
    DependencyBlock: Pointer;
    { Signalled when the hardware is done with it. }
    Finished: PGraphicsFence;
    HardwareFence: PGraphicsFence;
    HardwareCallback: TFenceCallback;
    { ClockNanoseconds by which it should be done, once running. }
    Deadline: QWord;
    TimedOut: Boolean;
    InFlightNext: PGraphicsJob;
    DoneNext: PGraphicsJob;
    { The driver's (its command buffer, its context). }
    DriverData: Pointer;
  end;

  TGraphicsScheduler = record
    Name: PChar;
    Lock: TSpinLock;
    Queues: TSchedulerQueues;
    Operations: PSchedulerOperations;
    TimeoutNanoseconds: QWord;
    Wakeup: TEvent;
    InFlight: PGraphicsJob;
    Done: PGraphicsJob;
    { No new jobs run (a reset is under way). }
    Stopped: Boolean;
    { The driver's (its ring). }
    Context: Pointer;
    JobsRun: QWord;
    Timeouts: QWord;
    { drm_sched_fini: the thread ends (signalling Ended) once nothing is
      in flight. }
    Finishing: Boolean;
    Ended: TEvent;
  end;

{ Sets a scheduler up and starts its thread. QueueDepth: jobs on the
  hardware at once; TimeoutMilliseconds: when a job counts as hung. }
function StartGraphicsScheduler(Scheduler: PGraphicsScheduler; Name: PChar; Operations: PSchedulerOperations;
  QueueDepth, TimeoutMilliseconds: LongWord; Context: Pointer): Boolean;
procedure InitializeGraphicsSchedulerEntity(Entity: PGraphicsSchedulerEntity; Scheduler: PGraphicsScheduler;
  Priority: TSchedulerPriority; Owner: Pointer);
{ Takes an entity away: its waiting jobs fail with ErrorCanceled. }
procedure DestroyGraphicsSchedulerEntity(Entity: PGraphicsSchedulerEntity);
{ A new job of Entity with room for Dependencies (nil if memory is short);
  the driver fills DriverData. }
function CreateGraphicsJob(Entity: PGraphicsSchedulerEntity; MaximumDependencies: LongWord): PGraphicsJob;
{ A fence the job waits for (referenced again; nil, signalled and
  repeated ones are left out; the room grows as needed). }
procedure AddJobDependency(Job: PGraphicsJob; Fence: PGraphicsFence);
{ Queues the job; returns its finished fence (referenced for the
  caller). }
function PushGraphicsJob(Job: PGraphicsJob): PGraphicsFence;
{ Frees a job that was made but never pushed (a submission that failed
  after CreateGraphicsJob): the driver's FreeJob, its dependencies. }
procedure DiscardGraphicsJob(Job: PGraphicsJob);
{ Stops picking jobs (a reset), and starts again. }
procedure StopGraphicsScheduler(Scheduler: PGraphicsScheduler);
procedure ResumeGraphicsScheduler(Scheduler: PGraphicsScheduler);
{ The driver stops (drm_sched_fini): no job runs any more, the one in
  flight is waited for (its hardware must be finishing it), and the
  thread ends. False if it did not within Milliseconds. Its entities
  were destroyed first (their files closed). }
function FinishGraphicsScheduler(Scheduler: PGraphicsScheduler; Milliseconds: QWord): Boolean;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Kernel.PriorityLevel,
  Kernel.Threads,
  Kernel.Clock,
  Kernel.LedgerOwners,
  Memory.KernelHeap,
  Processes.Thread;

const
  { How often the thread looks for jobs that ran out of time. }
  TimeoutCheckMilliseconds = 100;

procedure WakeScheduler(Fence: PGraphicsFence; Callback: PFenceCallback);
begin
  SignalEvent(PGraphicsScheduler(Callback^.Context)^.Wakeup);
end;

{ The hardware fence signalled (up to dispatch level): the job is done. }
procedure HardwareDone(Fence: PGraphicsFence; Callback: PFenceCallback);
var
  Job: PGraphicsJob;
  Scheduler: PGraphicsScheduler;
  PreviousLevel: TPriorityLevel;
begin
  Job := PGraphicsJob(Callback^.Context);
  Scheduler := Job^.Entity^.Scheduler;
  PreviousLevel := AcquireSpinLock(Scheduler^.Lock);
  Job^.DoneNext := Scheduler^.Done;
  Scheduler^.Done := Job;
  ReleaseSpinLock(Scheduler^.Lock, PreviousLevel);
  SignalEvent(Scheduler^.Wakeup);
end;

function JobIsReady(Job: Pointer; Context: Pointer): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to LongInt(PGraphicsJob(Job)^.DependencyCount) - 1 do
    if not FenceIsSignaled(PGraphicsFence(PGraphicsJob(Job)^.Dependencies[Index])) then
      Exit(False);
  Result := True;
end;

procedure FreeJob(Scheduler: PGraphicsScheduler; Job: PGraphicsJob);
var
  Index: LongInt;
begin
  if Assigned(Scheduler^.Operations^.FreeJob) then
    Scheduler^.Operations^.FreeJob(Scheduler, Job);
  for Index := 0 to LongInt(Job^.DependencyCount) - 1 do
  begin
    RemoveFenceCallback(PGraphicsFence(Job^.Dependencies[Index]), @Job^.DependencyCallbacks[Index]);
    DereferenceFence(PGraphicsFence(Job^.Dependencies[Index]));
  end;
  DereferenceFence(Job^.HardwareFence);
  DereferenceFence(Job^.Finished);
  if Job^.DependencyBlock <> nil then
    FreeKernelMemory(Job^.DependencyBlock);
  FreeKernelMemory(Job);
end;

{ Takes Job off the in-flight list; lock held. }
procedure UnlinkInFlight(Scheduler: PGraphicsScheduler; Job: PGraphicsJob);
var
  Link: ^PGraphicsJob;
begin
  Link := @Scheduler^.InFlight;
  while (Link^ <> nil) and (Link^ <> Job) do
    Link := @Link^^.InFlightNext;
  if Link^ = Job then
    Link^ := Job^.InFlightNext;
end;

procedure FinishDoneJobs(Scheduler: PGraphicsScheduler);
var
  PreviousLevel: TPriorityLevel;
  Done: PGraphicsJob;
  Job: PGraphicsJob;
begin
  PreviousLevel := AcquireSpinLock(Scheduler^.Lock);
  Done := Scheduler^.Done;
  Scheduler^.Done := nil;
  Job := Done;
  while Job <> nil do
  begin
    UnlinkInFlight(Scheduler, Job);
    NoteSchedulerJobDone(Scheduler^.Queues);
    Job := Job^.DoneNext;
  end;
  ReleaseSpinLock(Scheduler^.Lock, PreviousLevel);
  while Done <> nil do
  begin
    Job := Done;
    Done := Done^.DoneNext;
    SignalFence(Job^.Finished, Job^.HardwareFence^.Error);
    FreeJob(Scheduler, Job);
  end;
end;

procedure CheckTimeouts(Scheduler: PGraphicsScheduler);
var
  PreviousLevel: TPriorityLevel;
  Job: PGraphicsJob;
  Late: PGraphicsJob;
  Now: QWord;
begin
  Now := ClockNanoseconds;
  Late := nil;
  PreviousLevel := AcquireSpinLock(Scheduler^.Lock);
  Job := Scheduler^.InFlight;
  while Job <> nil do
  begin
    if not Job^.TimedOut and (Job^.Deadline <= Now) then
    begin
      Job^.TimedOut := True;
      Late := Job;
      Break;
    end;
    Job := Job^.InFlightNext;
  end;
  ReleaseSpinLock(Scheduler^.Lock, PreviousLevel);
  if Late <> nil then
  begin
    Inc(Scheduler^.Timeouts);
    if Assigned(Scheduler^.Operations^.TimedOutJob) then
      Scheduler^.Operations^.TimedOutJob(Scheduler, Late);
  end;
end;

{ Picks a job and runs it; False if none could be. }
function RunNextJob(Scheduler: PGraphicsScheduler): Boolean;
var
  PreviousLevel: TPriorityLevel;
  Link: PSchedulerJobLink;
  Entity: PSchedulerEntity;
  Job: PGraphicsJob;
  Hardware: PGraphicsFence;
begin
  PreviousLevel := AcquireSpinLock(Scheduler^.Lock);
  Link := nil;
  if not Scheduler^.Stopped then
    Link := SelectSchedulerJob(Scheduler^.Queues, @JobIsReady, nil, Entity);
  ReleaseSpinLock(Scheduler^.Lock, PreviousLevel);
  if Link = nil then
    Exit(False);
  Job := PGraphicsJob(Link^.Job);
  Hardware := Scheduler^.Operations^.RunJob(Scheduler, Job);
  Inc(Scheduler^.JobsRun);
  if Hardware = nil then
  begin
    PreviousLevel := AcquireSpinLock(Scheduler^.Lock);
    NoteSchedulerJobDone(Scheduler^.Queues);
    ReleaseSpinLock(Scheduler^.Lock, PreviousLevel);
    SignalFence(Job^.Finished, ErrorCanceled);
    FreeJob(Scheduler, Job);
    Exit(True);
  end;
  Job^.HardwareFence := Hardware;
  Job^.Deadline := ClockNanoseconds + Scheduler^.TimeoutNanoseconds;
  PreviousLevel := AcquireSpinLock(Scheduler^.Lock);
  Job^.InFlightNext := Scheduler^.InFlight;
  Scheduler^.InFlight := Job;
  ReleaseSpinLock(Scheduler^.Lock, PreviousLevel);
  if not AddFenceCallback(Hardware, @Job^.HardwareCallback, @HardwareDone, Job) then
    HardwareDone(Hardware, @Job^.HardwareCallback);
  Result := True;
end;

procedure RunSchedulerThread(Context: Pointer);
var
  Scheduler: PGraphicsScheduler;
begin
  Scheduler := PGraphicsScheduler(Context);
  while True do
  begin
    WaitForEventWithOptions(Scheduler^.Wakeup, TimeoutCheckMilliseconds, False);
    FinishDoneJobs(Scheduler);
    while RunNextJob(Scheduler) do
      FinishDoneJobs(Scheduler);
    CheckTimeouts(Scheduler);
    if Scheduler^.Finishing and (Scheduler^.InFlight = nil) and (Scheduler^.Done = nil) then
      Break;
  end;
  EnterLedgerOwner(LedgerOwnerKernel);
  SignalEvent(Scheduler^.Ended);
end;

function StartGraphicsScheduler(Scheduler: PGraphicsScheduler; Name: PChar; Operations: PSchedulerOperations;
  QueueDepth, TimeoutMilliseconds: LongWord; Context: Pointer): Boolean;
begin
  ZeroMemory(Scheduler, SizeOf(TGraphicsScheduler));
  Scheduler^.Name := Name;
  Scheduler^.Operations := Operations;
  Scheduler^.Context := Context;
  Scheduler^.TimeoutNanoseconds := QWord(TimeoutMilliseconds) * 1000000;
  InitializeSpinLock(Scheduler^.Lock);
  InitializeSchedulerQueues(Scheduler^.Queues, QueueDepth);
  InitializeEvent(Scheduler^.Wakeup, EventKindSynchronization, False);
  InitializeEvent(Scheduler^.Ended, EventKindNotification, False);
  Result := CreateSystemThread(@RunSchedulerThread, Scheduler, DefaultThreadPriority + 4, Name, False) <> nil;
end;

procedure InitializeGraphicsSchedulerEntity(Entity: PGraphicsSchedulerEntity; Scheduler: PGraphicsScheduler;
  Priority: TSchedulerPriority; Owner: Pointer);
var
  PreviousLevel: TPriorityLevel;
begin
  ZeroMemory(Entity, SizeOf(TGraphicsSchedulerEntity));
  InitializeSchedulerEntity(Entity^.Queue, Entity, Priority);
  Entity^.Scheduler := Scheduler;
  Entity^.Owner := Owner;
  Entity^.FenceContext := AllocateFenceContexts(1);
  PreviousLevel := AcquireSpinLock(Scheduler^.Lock);
  AddSchedulerEntity(Scheduler^.Queues, @Entity^.Queue);
  ReleaseSpinLock(Scheduler^.Lock, PreviousLevel);
end;

procedure DestroyGraphicsSchedulerEntity(Entity: PGraphicsSchedulerEntity);
var
  PreviousLevel: TPriorityLevel;
  Jobs: PSchedulerJobLink;
  Job: PGraphicsJob;
begin
  PreviousLevel := AcquireSpinLock(Entity^.Scheduler^.Lock);
  RemoveSchedulerEntity(Entity^.Scheduler^.Queues, @Entity^.Queue);
  Jobs := TakeEntityJobs(@Entity^.Queue);
  ReleaseSpinLock(Entity^.Scheduler^.Lock, PreviousLevel);
  while Jobs <> nil do
  begin
    Job := PGraphicsJob(Jobs^.Job);
    Jobs := Jobs^.Next;
    SignalFence(Job^.Finished, ErrorCanceled);
    FreeJob(Entity^.Scheduler, Job);
  end;
end;

function CreateGraphicsJob(Entity: PGraphicsSchedulerEntity; MaximumDependencies: LongWord): PGraphicsJob;
var
  Bytes: QWord;
begin
  Bytes := SizeOf(TGraphicsJob) + QWord(MaximumDependencies) * (SizeOf(Pointer) + SizeOf(TFenceCallback));
  Result := AllocateZeroedKernelMemory(Bytes);
  if Result = nil then
    Exit;
  Result^.Entity := Entity;
  Result^.Link.Job := Result;
  Result^.Dependencies := PPointer(PByte(Result) + SizeOf(TGraphicsJob));
  Result^.DependencyCallbacks := PFenceCallback(PByte(Result^.Dependencies) + QWord(MaximumDependencies) *
    SizeOf(Pointer));
  Result^.DependencyCapacity := MaximumDependencies;
end;

{ Room for twice as many dependencies (before the job is pushed: no
  callbacks are registered yet). }
function GrowDependencies(Job: PGraphicsJob): Boolean;
var
  Capacity: LongWord;
  Block: Pointer;
  Dependencies: PPointer;
  Callbacks: PFenceCallback;
begin
  Capacity := Job^.DependencyCapacity * 2;
  if Capacity < 8 then
    Capacity := 8;
  Block := AllocateZeroedKernelMemory(QWord(Capacity) * (SizeOf(Pointer) + SizeOf(TFenceCallback)));
  if Block = nil then
    Exit(False);
  Dependencies := PPointer(Block);
  Callbacks := PFenceCallback(PByte(Block) + QWord(Capacity) * SizeOf(Pointer));
  if Job^.DependencyCount > 0 then
    CopyMemory(Dependencies, Job^.Dependencies, QWord(Job^.DependencyCount) * SizeOf(Pointer));
  if Job^.DependencyBlock <> nil then
    FreeKernelMemory(Job^.DependencyBlock);
  Job^.DependencyBlock := Block;
  Job^.Dependencies := Dependencies;
  Job^.DependencyCallbacks := Callbacks;
  Job^.DependencyCapacity := Capacity;
  Result := True;
end;

procedure AddJobDependency(Job: PGraphicsJob; Fence: PGraphicsFence);
var
  Index: LongWord;
begin
  if (Fence = nil) or FenceIsSignaled(Fence) then
    Exit;
  for Index := 1 to Job^.DependencyCount do
    if Job^.Dependencies[Index - 1] = Fence then
      Exit;
  if (Job^.DependencyCount >= Job^.DependencyCapacity) and not GrowDependencies(Job) then
  begin
    { Memory is short: wait for it here rather than lose the ordering. }
    WaitForFence(Fence, FenceDeadlineNever, False);
    Exit;
  end;
  ReferenceFence(Fence);
  Job^.Dependencies[Job^.DependencyCount] := Fence;
  Inc(Job^.DependencyCount);
end;

procedure DiscardGraphicsJob(Job: PGraphicsJob);
begin
  FreeJob(Job^.Entity^.Scheduler, Job);
end;

function PushGraphicsJob(Job: PGraphicsJob): PGraphicsFence;
var
  Scheduler: PGraphicsScheduler;
  PreviousLevel: TPriorityLevel;
  Index: LongInt;
begin
  Scheduler := Job^.Entity^.Scheduler;
  Inc(Job^.Entity^.Sequence);
  Job^.Finished := CreateFence(Job^.Entity^.FenceContext, Job^.Entity^.Sequence, nil);
  Result := Job^.Finished;
  ReferenceFence(Result);
  { A dependency that signals later wakes the thread. }
  for Index := 0 to LongInt(Job^.DependencyCount) - 1 do
    AddFenceCallback(PGraphicsFence(Job^.Dependencies[Index]), @Job^.DependencyCallbacks[Index], @WakeScheduler,
      Scheduler);
  PreviousLevel := AcquireSpinLock(Scheduler^.Lock);
  PushSchedulerJob(@Job^.Entity^.Queue, @Job^.Link);
  ReleaseSpinLock(Scheduler^.Lock, PreviousLevel);
  SignalEvent(Scheduler^.Wakeup);
end;

procedure StopGraphicsScheduler(Scheduler: PGraphicsScheduler);
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Scheduler^.Lock);
  Scheduler^.Stopped := True;
  ReleaseSpinLock(Scheduler^.Lock, PreviousLevel);
end;

procedure ResumeGraphicsScheduler(Scheduler: PGraphicsScheduler);
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Scheduler^.Lock);
  Scheduler^.Stopped := False;
  ReleaseSpinLock(Scheduler^.Lock, PreviousLevel);
  SignalEvent(Scheduler^.Wakeup);
end;

function FinishGraphicsScheduler(Scheduler: PGraphicsScheduler; Milliseconds: QWord): Boolean;
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Scheduler^.Lock);
  Scheduler^.Stopped := True;
  Scheduler^.Finishing := True;
  ReleaseSpinLock(Scheduler^.Lock, PreviousLevel);
  SignalEvent(Scheduler^.Wakeup);
  Result := WaitForEventWithOptions(Scheduler^.Ended, Milliseconds, False) = WaitSignaled;
end;

end.
