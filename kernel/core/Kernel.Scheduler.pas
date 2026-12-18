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
  Thread scheduler.

  Scheduling is preemptive and priority based. Every processor has a run
  queue per priority level (Kernel.ReadyQueues); the highest priority
  ready threads run, and threads of equal priority take turns, each
  running for a time slice (quantum) of a few clock ticks. When nothing
  is ready for a processor, its idle thread runs; idle threads are never
  placed on a run queue. A thread that becomes ready goes to the queue of
  a processor chosen for it (preferably the one it last ran on), which is
  asked to reschedule if it is idle or runs something less important;
  a processor looking for work also takes threads from the queues of the
  others. Threads may be limited to some processors (SetThreadAffinity).
  Threads woken from waits get priority boosts (Kernel.PriorityBoosts).

  Locks, both taken at DispatchLevel, in this order:

    1. The dispatcher lock: every wait queue (events, mutexes, shared
       locks, semaphores), the sleep queues of timed waits, alerts, the
       list of terminated threads, and a thread's change into or out of
       ThreadStateWaiting.

    2. Each processor's scheduling lock (Kernel.ReadyQueues): its run
       queues, the thread it runs, its time slice and processor time. A
       processor holding its own takes another's only if it is free
       (TryLockProcessor), so two processors never wait for each other.

  So a processor that preempts its thread (time slice over, a more
  important thread ready, a yield) takes only its own lock; only waits
  and wake-ups take the dispatcher lock.

  Thread switches happen at DispatchLevel in one of two ways:

    * Preemption. The clock interrupt and ReadyThreadLocked do not switch
      threads themselves; they request the dispatch software interrupt,
      which arrives as soon as the processor drops below DispatchLevel and
      then picks the next thread, under the processor's lock only.

    * Blocking. A thread that waits or sleeps calls WaitCurrentThreadLocked
      with the dispatcher lock held, which switches away immediately.

  The processor's scheduling lock is held across a switch, and so is the
  dispatcher lock when a thread blocks or ends; both are released by
  whichever thread runs next (FinishThreadSwitch), where it switched away
  earlier or in ThreadStartTrampoline when it runs for the first time. So
  a thread is never run elsewhere before its registers are saved: until
  then it is in no queue another processor may take it from (its own
  processor's queue is locked), and a blocked thread cannot be woken (the
  dispatcher lock is held). A preempted thread that should go to another
  processor (it may no longer run here, or one is idle) is placed there
  by the next thread, once the switch is over.
}
unit Kernel.Scheduler;

{$mode objfpc}

interface

uses
  Kernel.PriorityLevel,
  Kernel.ProcessorSets,
  Kernel.Processors,
  Kernel.Threads;

const
  { The time slice, in 10 ms ticks' worth of measured time
    (Kernel.VirtualTime.DefaultSliceNanoseconds). }
  QuantumTicks = 2;

{ For the self tests only: the time slice in ticks' worth (QuantumTicks;
  0 puts it back), so that a test can make a slice that never ends in
  time and see whether something else reschedules. }
procedure SetTimeSliceTicksForTest(Ticks: LongInt);
{ The same in nanoseconds (0 puts it back). }
procedure SetTimeSliceNanosecondsForTest(Nanoseconds: QWord);
{ When Processor's clock interrupt must come to end its running thread's
  time slice: NeverDue while nothing waits behind it (or it idles); a
  deadline thread's budget end always. }
function SchedulerSliceDeadline(Processor: PProcessor): QWord;

{ Real-time policies (Kernel.RealTimePolicy). Sets Thread's policy:
  PolicyNormal with Priority its ordinary base priority; first in first
  out or round robin with Priority in the real-time class (16-30);
  PolicyDeadline with Runtime, Deadline and Period in nanoseconds
  (Priority ignored: it runs at 31). ErrorNone, ErrorInvalidArgument,
  or ErrorBusy when a deadline thread would not fit beside the others.
  Permission is the caller's to check. }
function SetThreadSchedulingPolicy(Thread: PThreadControlBlock; Policy, Priority: LongWord;
  Runtime, Deadline, Period: QWord): LongInt;
{ The real-time safety net's limit in percent of each second (100 or 0:
  none). }
procedure SetRealTimeLimitPercent(Percent: LongWord);
function RealTimeLimit: LongWord;
{ The deadline threads' total share, in millionths of a processor. }
function DeadlineSharesAdmitted: QWord;

{ Processor offlining at run time. Taking processor Index out of
  scheduling (Schedulable False): no thread runs there any more - its
  running thread leaves, its queued threads go to the others, the
  timed waits and timers set there move to the calling processor - and
  no device interrupt is routed there from now on; it stays online for
  interrupts already routed there and for the other processors'
  requests, idling in its deepest idle state. Back (True): it takes
  threads again. ErrorNone, ErrorInvalidArgument (no such processor,
  the boot processor, the last one taking threads), ErrorBusy (another
  change is under way). At PassiveLevel; the caller checks permission. }
function SetProcessorSchedulable(Index: LongWord; Schedulable: Boolean): LongInt;

{ Limits Thread to the processors in Mask (an empty set: any). A thread
  running or queued where it may no longer run moves at once. }
procedure SetThreadAffinitySet(Thread: PThreadControlBlock; const Mask: TProcessorSet);
{ The same with a mask of the first 64 processors (bit N: the processor
  with index N; AllProcessors for every processor). }
procedure SetThreadAffinity(Thread: PThreadControlBlock; Mask: QWord);
{ SetThreadAffinitySet only if Thread's mask is still Expected (nobody
  else changed it meanwhile); False, and nothing changed, if it is not. }
function ReplaceThreadAffinitySet(Thread: PThreadControlBlock; const Expected, Mask: TProcessorSet): Boolean;
{ SetThreadAffinitySet, returning the mask it replaced (in one step). }
function ExchangeThreadAffinitySet(Thread: PThreadControlBlock; const Mask: TProcessorSet): TProcessorSet;

{ Turns the currently executing boot code into the idle thread, described
  by IdleThread, and enables scheduling. }
procedure InitializeScheduler(IdleThread: PThreadControlBlock);
{ The same for a secondary processor, whose start-up code becomes its
  idle thread. }
procedure StartSchedulingOnThisProcessor(IdleThread: PThreadControlBlock);

{ Prepares a thread control block to start running StartRoutine(Context)
  on the given stack. The thread does not run until StartThread. }
procedure InitializeThreadControlBlock(Thread: PThreadControlBlock;
  StackBase, StackTop: QWord; StartRoutine: TThreadStartRoutine;
  StartContext: Pointer; Priority: LongWord; Name: PChar);

procedure StartThread(Thread: PThreadControlBlock);

function CurrentThread: PThreadControlBlock;

{ Gives up the rest of the time slice to other threads of equal priority. }
procedure YieldExecution;

const
  InfiniteTimeout = High(QWord);

procedure SleepMilliseconds(Milliseconds: QWord);
{ Like SleepMilliseconds, but ends early (returning False) if the thread
  is alerted. }
function SleepAlertable(Milliseconds: QWord): Boolean;
{ The same until Deadline (a ClockNanoseconds time). }
function SleepAlertableUntil(Deadline: QWord): Boolean;

{ Makes every alertable wait of Thread end, now and in the future. }
procedure AlertThread(Thread: PThreadControlBlock);
{ Forgets an alert of the current thread, so its alertable waits block
  again (a stopped thread does this before it waits to be continued). }
procedure ClearCurrentThreadAlert;

{ Changes the priority of a thread, moving it between run queues if it
  is ready. }
procedure SetThreadPriority(Thread: PThreadControlBlock; Priority: LongWord);
{ Keeps the clock tick of the processor Thread runs on even while it
  runs alone (Needs), or lets it be deferred again: a processor-time
  timer must see the thread's time grow tick by tick. A processor
  whose tick is deferred is asked to look again. Any level up to
  DispatchLevel. }
procedure SetThreadNeedsClockTick(Thread: PThreadControlBlock; Needs: Boolean);

{ Average number of runnable threads over the last 1, 5 and 15 minutes,
  in hundredths, and the number right now. }
procedure GetLoadAverages(out OneMinute, FiveMinutes, FifteenMinutes: LongWord);
function RunnableThreadCount: LongWord;
function TicksToMilliseconds(Ticks: QWord): QWord;

procedure TerminateCurrentThread; noreturn;

{ Removes one terminated thread from the scheduler's terminated list,
  or returns nil. Its stack is no longer in use and may be freed. }
function TakeTerminatedThread: PThreadControlBlock;
{ Whether the terminated list holds a thread (a moment's look, without
  the lock: for the idle thread to wake the reaper). }
function TerminatedThreadsArePending: Boolean;

{ Called by the executing processor's clock interrupt at ClockLevel, at
  clock time Now, with the number of 10 ms ticks that passed since the
  last tick (usually 0 or 1), found in user mode or not: charges them to
  the running thread and its time slice, and asks the dispatch interrupt
  to wake the threads whose timeout is due. }
procedure SchedulerClockInterrupt(Now: QWord; ElapsedTicks: QWord; InUserMode: Boolean);
{ When Processor's clock interrupt must come for the scheduler's own
  work even with its tick stopped (the boot processor samples the load
  averages every 5 seconds); NeverDue for none. }
function SchedulerHousekeepingTime(Processor: PProcessor): QWord;

{ Building blocks for synchronization objects. All "Locked" routines
  require the dispatcher lock to be held (and no processor's scheduling
  lock). }
function AcquireDispatcherLock: TPriorityLevel;
procedure ReleaseDispatcherLock(PreviousLevel: TPriorityLevel);
procedure ReadyThreadLocked(Thread: PThreadControlBlock);

{ Marks the current thread as waiting and switches to another thread.
  The caller must already have put the thread on some wait queue. Returns
  (with the dispatcher lock held again) once the thread has been readied
  and scheduled. }
procedure WaitCurrentThreadLocked;

{ Waits with a timeout (in milliseconds, or InfiniteTimeout) and,
  if Alertable, until alerted. If the caller put the thread on a wait
  list it must have set IsOnWaitList; whoever ends the wait takes it off
  every queue. }
function WaitCurrentThreadWithOptionsLocked(TimeoutMilliseconds: QWord;
  Alertable: Boolean): TWaitResult;
{ The same until Deadline, a ClockNanoseconds time (NeverDue: no limit;
  one already past: the wait ends before it starts, timed out). }
function WaitCurrentThreadUntilLocked(Deadline: QWord; Alertable: Boolean): TWaitResult;
{ The deadline TimeoutMilliseconds (or InfiniteTimeout) from now: 0 for
  no wait at all, NeverDue for none. }
function DeadlineForTimeout(TimeoutMilliseconds: QWord): QWord;

{ Ends the wait of Thread with Result: takes it off its wait list and
  the sleep queue and makes it ready. }
procedure WakeWaitingThreadLocked(Thread: PThreadControlBlock; Result: TWaitResult);
{ The same, raising the thread's priority by Boost for a while
  (Kernel.PriorityBoosts: the Boost* constants say how much for what). }
procedure WakeWaitingThreadWithBoostLocked(Thread: PThreadControlBlock; Result: TWaitResult;
  Boost: LongWord);

function ContextSwitchCount: QWord;

{ Moves Thread (dispatcher lock held) to current priority NewPriority
  wherever it is: requeued if ready, the processor's running priority
  if running (a dispatch asked for there if it was lowered). For
  priority inheritance (Kernel.PriorityInheritance). }
procedure ChangeCurrentPriorityLocked(Thread: PThreadControlBlock; NewPriority: LongWord);
{ How many starvation boosts were given since start. }
function StarvationBoostTotal: QWord;

{ For the idle loop: True if work was found for this processor (a
  thread it may run, left in another's queue when a steal found that
  queue's lock taken), in which case it is dispatched before this
  returns; False if the processor may halt. }
function IdleProcessorFoundWork: Boolean;

implementation

uses
  Kernel.ProcessorPower,
  Kernel.BroadcastTimer,
  Runtime.LinkedList,
  Runtime.Memory,
  Runtime.Text,
  Runtime.Atomic,
  Hal.Platform,
  Kernel.Arch.Cpu,
  Kernel.Arch.TrapFrame,
  Kernel.Arch.ContextSwitch,
  Memory.Arch.PageTables,
  Kernel.SpinLock,
  Kernel.Interrupts,
  Kernel.Clock,
  Kernel.DeferredCalls,
  Kernel.InterProcessor,
  Kernel.ReadyQueues,
  Kernel.ProcessorTime,
  Kernel.PriorityBoosts,
  Kernel.PriorityInheritance,
  Kernel.ProcessorTopology,
  Kernel.ProcessorPerformance,
  Kernel.PlacementPolicy,
  Kernel.VirtualTime,
  Kernel.ThreadQos,
  Kernel.RealTimePolicy,
  Kernel.TimerSlack,
  Kernel.GroupRegistry,
  Kernel.Timers,
  Kernel.Options,
  Abi.SystemCalls,
  Kernel.FairShare,
  Kernel.SchedulingGroups,
  Kernel.Arch.ProcessorBlock,
  Kernel.Panic;

type
  { What a processor's switch leaves for the thread that runs next to
    finish (FinishThreadSwitch); under the processor's lock. }
  TSwitchHandover = record
    { The dispatcher lock is held across the switch (the old thread
      blocked or ended). }
    HandsOverDispatcherLock: Boolean;
    { The old thread, ready, to be placed on some processor once its
      registers are saved; there if PlaceHint is idle then (it moves to
      a kind of core that suits it better: hybrid processors). }
    ThreadToPlace: PThreadControlBlock;
    PlaceHint: PProcessor;
  end;

var
  DispatcherLock: TSpinLock;
  TerminatedThreads: TListEntry;
  Handovers: array[0..MaximumProcessors - 1] of TSwitchHandover;

  SwitchCount: Int64;
  StarvationBoostCount: Int64;
  { Moves to a kind of core that suits the thread better (hybrid). }
  CoreMoveCount: Int64;

  { Real-time policies: the safety net's limit, the deadline threads'
    admitted share (DeadlineLock, a leaf lock). }
  RealTimeLimitPercent: LongWord = DefaultRealTimeLimitPercent;
  AdmittedShares: QWord = 0;
  DeadlineLock: TSpinLock;

  { Exponentially decayed run queue lengths, fixed point with
    LoadFractionBits bits after the point. }
  LoadAverage: array[0..2] of QWord;
  { Clock nanoseconds of the next sample (taken by the boot processor's
    clock interrupt, which comes for it even while that one idles). }
  NextLoadSampleTime: QWord;

  { When the ready queues are next looked at for starved threads (clock
    nanoseconds); changed under the dispatcher lock, read without it by
    the clock and dispatch interrupts. }
  NextStarvationScanTime: QWord;

const
  LoadFractionBits = 11;
  LoadOne = QWord(1) shl LoadFractionBits;
  LoadSampleMilliseconds = 5000;
  { exp(-5/60), exp(-5/300), exp(-5/900) in the same fixed point. }
  LoadDecay: array[0..2] of QWord = (1884, 2014, 2037);

procedure RequestDispatchOn(Target: PProcessor);
begin
  if Target = CurrentProcessor then
    HalRequestSoftwareInterrupt(DispatchLevel)
  else
    RequestDispatchOnProcessor(Target);
end;

{ --- Real-time accounting ----------------------------------------------- }

function ThreadIsRealTimeNow(Thread: PThreadControlBlock): Boolean;
begin
  Result := (Thread^.Priority >= LowestRealTimePriority) or (Thread^.SchedulingPolicy = PolicyDeadline);
end;

{ Processor's lock held (or on itself with interrupts off). }
procedure RollRealTimeWindow(Processor: PProcessor; Now: QWord);
begin
  if (Processor^.RealTimeWindowStart = 0) or (Now < Processor^.RealTimeWindowStart) or
     (Now - Processor^.RealTimeWindowStart >= RealTimeWindowNanoseconds) then
  begin
    Processor^.RealTimeWindowStart := Now;
    Processor^.RealTimeUsed := 0;
    Processor^.RealTimeThrottled := False;
  end;
end;

{ The real-time time the processor may still give in this second
  (NeverDue: no limit). }
function RealTimeLeft(Processor: PProcessor): QWord;
var
  Budget: QWord;
begin
  if (RealTimeLimitPercent = 0) or (RealTimeLimitPercent >= 100) then
    Exit(NeverDue);
  Budget := RealTimeBudget(RealTimeLimitPercent);
  if Processor^.RealTimeUsed >= Budget then
    Result := 0
  else
    Result := Budget - Processor^.RealTimeUsed;
end;

{ Counts Thread's run up to Now (not counted before) for the safety net
  and its deadline budget. Processor's lock held. }
procedure AccountRunLocked(Processor: PProcessor; Thread: PThreadControlBlock; Now: QWord);
var
  From: QWord;
  Elapsed: QWord;
begin
  RollRealTimeWindow(Processor, Now);
  From := Processor^.RunningSince;
  if Processor^.RealTimeAccountedUntil > From then
    From := Processor^.RealTimeAccountedUntil;
  Processor^.RealTimeAccountedUntil := Now;
  if (Thread = Processor^.IdleThread) or (Now <= From) then
    Exit;
  Elapsed := Now - From;
  if ThreadIsRealTimeNow(Thread) then
  begin
    Processor^.RealTimeUsed := Processor^.RealTimeUsed + Elapsed;
    if RealTimeLeft(Processor) = 0 then
      Processor^.RealTimeThrottled := True;
  end;
  if Thread^.SchedulingPolicy = PolicyDeadline then
    Thread^.DeadlineBudget := Thread^.DeadlineBudget - Int64(Elapsed);
end;

{ When Thread's slice ends if it starts running at Now. }
function SliceEndOf(Processor: PProcessor; Thread: PThreadControlBlock; Now: QWord): QWord;
var
  Left: QWord;
begin
  Left := NeverDue;
  if ThreadIsRealTimeNow(Thread) then
    Left := RealTimeLeft(Processor);
  Result := SliceEndFor(Thread^.SchedulingPolicy, ThreadIsRealTimeNow(Thread), Now, CurrentSliceNanoseconds,
    Thread^.DeadlineBudget, Left);
  { A group's hard cap ends it where the cap's period runs out. }
  Left := SchedulingGroupQuotaLeft(Thread^.SchedulingGroup);
  if (Left <> High(QWord)) and (Now + Left < Result) then
    Result := Now + Left;
end;

{ Whether Thread's group (or one above it) has a hard cap, so its slice
  end must come even while it runs alone. }
function ThreadIsCapped(Thread: PThreadControlBlock): Boolean;
begin
  Result := (Thread^.SchedulingGroup <> nil) and (SchedulingGroupQuotaLeft(Thread^.SchedulingGroup) <> High(QWord));
end;

procedure SetRealTimeLimitPercent(Percent: LongWord);
begin
  if Percent > 100 then
    Percent := 100;
  RealTimeLimitPercent := Percent;
end;

function RealTimeLimit: LongWord;
begin
  Result := RealTimeLimitPercent;
end;

function DeadlineSharesAdmitted: QWord;
begin
  Result := AdmittedShares;
end;

{ Gives back a deadline thread's share (it leaves the policy or ends). }
procedure ReleaseDeadlineShare(Thread: PThreadControlBlock);
var
  PreviousLevel: TPriorityLevel;
  Share: QWord;
begin
  if Thread^.SchedulingPolicy <> PolicyDeadline then
    Exit;
  Share := DeadlineShare(Thread^.DeadlineRuntime, Thread^.DeadlinePeriod);
  PreviousLevel := AcquireSpinLock(DeadlineLock);
  if AdmittedShares >= Share then
    AdmittedShares := AdmittedShares - Share
  else
    AdmittedShares := 0;
  ReleaseSpinLock(DeadlineLock, PreviousLevel);
end;

{ --- Placing ready threads ---------------------------------------------- }

{ Puts Thread, which just became ready (and is in no queue), on the run
  queue of a processor chosen for it, and asks that processor to
  reschedule if Thread should run there now. No scheduling lock may be
  held; the dispatcher lock may be. }
procedure PlaceReadyThreadWithHint(Thread: PThreadControlBlock; Hint: PProcessor);
var
  Target: PProcessor;
  ShouldRunNow: Boolean;
begin
  if Hint <> nil then
    Target := ChooseProcessorWithHint(Thread, Hint)
  else
    Target := ChooseProcessorFor(Thread);
  LockProcessor(Target);
  EnqueueReadyThread(Thread, Target);
  { A processor whose tick is deferred (its thread ran alone) needs its
    dispatch interrupt to start it again, or Thread would wait for the
    residual tick. }
  ShouldRunNow := (Target^.RunningThread = Target^.IdleThread) or
    (RunningPriorityOf(Target) < Thread^.Priority) or ClockTickIsDeferred(Target);
  UnlockProcessor(Target);
  if ShouldRunNow then
    RequestDispatchOn(Target);
end;

procedure PlaceReadyThread(Thread: PThreadControlBlock);
begin
  PlaceReadyThreadWithHint(Thread, nil);
end;

{ --- Switching ---------------------------------------------------------- }

{ Run by the thread a switch went to, first thing: releases what the
  switching thread held across the switch and places the thread it left
  if that one is to go elsewhere. }
procedure FinishThreadSwitch;
var
  Processor: PProcessor;
  Handover: ^TSwitchHandover;
  ReleaseDispatcher: Boolean;
  ThreadToPlace: PThreadControlBlock;
  PlaceHint: PProcessor;
begin
  Processor := CurrentProcessor;
  Handover := @Handovers[Processor^.Index];
  ReleaseDispatcher := Handover^.HandsOverDispatcherLock;
  ThreadToPlace := Handover^.ThreadToPlace;
  PlaceHint := Handover^.PlaceHint;
  Handover^.HandsOverDispatcherLock := False;
  Handover^.ThreadToPlace := nil;
  Handover^.PlaceHint := nil;
  UnlockProcessor(Processor);
  if ReleaseDispatcher then
    ReleaseSpinLockAtCurrentLevel(DispatcherLock);
  { The clock level the newcomer needs, if it moved a step. }
  ApplyPendingPerformance(Processor);
  if ThreadToPlace <> nil then
    PlaceReadyThreadWithHint(ThreadToPlace, PlaceHint);
end;

{ Dynamic tick: a thread alone on Processor (its queues empty) needs no
  tick, unless a processor-time timer counts its time; with threads
  waiting behind it, it does. Processor's lock held. }
procedure DeferOrResumeClockTickLocked(Processor: PProcessor; Running: PThreadControlBlock);
begin
  if Running = Processor^.IdleThread then
    Exit;
  if (ReadyThreadCountOf(Processor) = 0) and not Running^.NeedsClockTick then
    DeferClockTick
  else
    ResumeClockTick(Running);
end;

{ Switches this processor to NextThread. The processor's lock is held
  (and the dispatcher lock if HandsOverDispatcherLock); the thread that
  runs next releases them. Returns, holding neither, once the current
  thread runs again - maybe on another processor. }
procedure SwitchToThread(NextThread: PThreadControlBlock; HandsOverDispatcherLock: Boolean);
var
  Processor: PProcessor;
  PreviousThread: PThreadControlBlock;
  Now: QWord;
begin
  Processor := CurrentProcessor;
  PreviousThread := Processor^.RunningThread;
  Handovers[Processor^.Index].HandsOverDispatcherLock := HandsOverDispatcherLock;
  Now := ClockNanoseconds;
  { Its virtual run time: the order among its priority (Kernel.VirtualTime);
    a deadline thread's place is its deadline instead. }
  if (PreviousThread <> Processor^.IdleThread) and (Now > Processor^.RunningSince) and
     (PreviousThread^.SchedulingPolicy <> PolicyDeadline) then
    PreviousThread^.VirtualRuntime := PreviousThread^.VirtualRuntime + (Now - Processor^.RunningSince);
  { The real-time safety net and a deadline budget. }
  AccountRunLocked(Processor, PreviousThread, Now);
  ChargeRunningThreadLocked(Processor, Now);
  { Why it leaves: still ready (requeued or to be placed) is the others'
    doing; waiting or ending is its own. }
  if PreviousThread <> Processor^.IdleThread then
  begin
    if PreviousThread^.State = ThreadStateReady then
      Inc(PreviousThread^.InvoluntarySwitches)
    else
      Inc(PreviousThread^.VoluntarySwitches);
  end;
  NextThread^.State := ThreadStateRunning;
  { A slice of measured time (none for first in first out, a deadline
    thread's budget, never past the real-time share), ended by the clock
    interrupt set for it (SchedulerSliceDeadline). }
  Processor^.SliceEndTime := SliceEndOf(Processor, NextThread, Now);
  Processor^.RunningThread := NextThread;
  NextThread^.LastProcessorIndex := Processor^.Index;
  { Cache warmth (Kernel.PlacementPolicy): until when it last ran. }
  PreviousThread^.LastRanUntil := Processor^.RunningSince;
  { Utilisations and the clock level asked for (applied as the switch
    finishes). }
  NoteSwitchLocked(Processor, PreviousThread, NextThread, Processor^.RunningSince);
  { A full barrier (a locked instruction): the stores above are seen
    before NeedsClockTick is read below, as SetThreadNeedsClockTick
    stores the flag before it reads them. }
  AtomicIncrement(SwitchCount);
  SetRunningPriority(Processor, NextThread^.Priority);
  { Another thread runs: a deferred tick starts again (the next dispatch
    defers it anew if that one runs alone). }
  ResumeClockTick(PreviousThread);
  { The last clock interrupt's sample (user mode or not) was of the
    thread switched away from, or of the idle loop: the ticks a deferral
    skips are charged to the mode it says, and a newcomer that runs
    alone has its tick deferred at once (below), before any clock
    interrupt samples it. Until one does, the sample is what the
    newcomer runs: its program for a user thread, the kernel for a
    kernel thread. (A busy loop after a wait was charged as kernel time
    by the idle loop's sample.) }
  Processor^.LastTickInUserMode := NextThread^.SchedulingGroup <> nil;
  { The tick stopped while the processor idled (Kernel.Clock). }
  if (PreviousThread = Processor^.IdleThread) and (NextThread <> PreviousThread) then
    RestartClockTick
  else if (NextThread = Processor^.IdleThread) and (NextThread <> PreviousThread) then
    StopClockTick;
  { The thread switched to may be alone already (the one it ran beside
    blocked): its tick is deferred at once rather than at the next one. }
  if NextThread <> Processor^.IdleThread then
  begin
    DeferOrResumeClockTickLocked(Processor, NextThread);
    if (ReadyThreadCountOf(Processor) > 0) or (NextThread^.SchedulingPolicy = PolicyDeadline) or
       ThreadIsCapped(NextThread) then
      RequestClockInterruptBy(Processor^.SliceEndTime);
  end
  else if (ReadyThreadCountOf(Processor) > 0) and (ThrottleEndHint > Now) then
    { Idle with only threads whose group is throttled: back when the cap's
      period ends. }
    RequestClockInterruptBy(ThrottleEndHint);

  ArchSaveFpuState(FpuStateArea(PreviousThread));
  ArchRestoreFpuState(FpuStateArea(NextThread));
  if ArchDebugRegistersActive(PreviousThread^.DebugRegisters) or
     ArchDebugRegistersActive(NextThread^.DebugRegisters) then
    ArchSwitchDebugRegisters(NextThread^.DebugRegisters);

  ArchSetThreadInterruptStack(NextThread^.StackTop);
  if NextThread^.AddressSpaceRoot <> PreviousThread^.AddressSpaceRoot then
    ActivateAddressSpace(NextThread^.AddressSpaceRoot);
  { Each user thread has its own thread pointer (FS base). }
  if NextThread^.UserThreadPointer <> PreviousThread^.UserThreadPointer then
    ArchSetUserThreadPointer(NextThread^.UserThreadPointer);
  ArchSwitchContext(@PreviousThread^.SavedStackPointer, NextThread^.SavedStackPointer);

  { Execution continues here when PreviousThread is scheduled again. }
  FinishThreadSwitch;
end;

{ The running thread gives way but stays ready: back into this
  processor's queue (still locked, so no one takes it before the switch
  is over) - or, if it may no longer run here or another processor it
  may run on is idle, to be placed once the switch is over. }
procedure RequeueRunningThreadLocked(Processor: PProcessor; Thread: PThreadControlBlock);
begin
  if ThreadMayRunOn(Thread, Processor) and (FindIdleProcessorFor(Thread, Processor) = nil) then
    EnqueueReadyThread(Thread, Processor)
  else
  begin
    Thread^.State := ThreadStateReady;
    Thread^.QueuedProcessorIndex := NotQueued;
    Handovers[Processor^.Index].ThreadToPlace := Thread;
  end;
end;

{ The running thread used up its time slice: a boost loses a level, a
  starvation boost all of it (Kernel.PriorityBoosts); at its base, a
  thread of a process using more than its share of the processors goes
  below it (Kernel.FairShare). Never below a priority inherited from the
  waiters of the locks it owns (Kernel.PriorityInheritance). }
procedure DecayRunningThreadPriority(Processor: PProcessor; Thread: PThreadControlBlock);
var
  Now: QWord;
  Penalty: LongWord;
  Floor: LongWord;
begin
  Floor := PriorityFloor(Thread^.BasePriority, Thread^.InheritedPriority);
  if Thread^.StarvationBoosted then
  begin
    Thread^.StarvationBoosted := False;
    Thread^.Priority := Floor;
  end
  else
  begin
    Thread^.Priority := DecayedPriority(Floor, Thread^.Priority);
    if (Thread^.SchedulingGroup <> nil) and (Floor = Thread^.BasePriority) then
    begin
      Now := ClockNanoseconds;
      ChargeRunningThreadLocked(Processor, Now);
      Penalty := SchedulingGroupPenalty(Thread^.SchedulingGroup, Now, EffectiveCapacityThousandths);
      Thread^.Priority := FairSharePriority(Thread^.BasePriority, Thread^.Priority, Penalty);
    end;
  end;
  SetRunningPriority(Processor, Thread^.Priority);
end;

{ Whether Thread, running on Processor, should move to an idle core of
  another kind (Kernel.PlacementPolicy.CoreTypeToMoveTo); if so it is
  left to be placed there once the switch away from it is over. }
function MoveToBetterCoreLocked(Processor: PProcessor; Thread: PThreadControlBlock): Boolean;
var
  Wanted: LongWord;
  Target: PProcessor;
begin
  Result := False;
  Wanted := CoreTypeToMoveTo(PlaceOf(Processor^.Index)^.CoreType, ThreadCorePreference(Thread));
  if Wanted = PlacementCoreUnknown then
    Exit;
  Target := FindIdleProcessorOfType(Thread, Wanted);
  if Target = nil then
    Exit;
  Thread^.State := ThreadStateReady;
  Thread^.QueuedProcessorIndex := NotQueued;
  Handovers[Processor^.Index].ThreadToPlace := Thread;
  Handovers[Processor^.Index].PlaceHint := Target;
  AtomicIncrement(CoreMoveCount);
  Result := True;
end;

{ Gives the processor to a more important ready thread, to one of equal
  priority when the time slice is over, or to any if the running thread
  may no longer run here. The processor's lock is held; it is released
  (by the next thread if there was a switch) before this returns. }
procedure PreemptIfNeededLocked(Processor: PProcessor);
var
  Running: PThreadControlBlock;
  NextThread: PThreadControlBlock;
  MustLeave: Boolean;
  MinimumPriority: Integer;
  SliceOver: Boolean;
  Now: QWord;
begin
  Running := Processor^.RunningThread;
  { The clock interrupt sets it at a higher level on this processor, so
    read and clear in one step. }
  SliceOver := AtomicExchange(Processor^.QuantumHasExpired, 0) <> 0;
  Now := ClockNanoseconds;
  AccountRunLocked(Processor, Running, Now);
  if Running = Processor^.IdleThread then
  begin
    MustLeave := False;
    MinimumPriority := LowestThreadPriority;
  end
  else
  begin
    if SliceOver then
      DecayRunningThreadPriority(Processor, Running);
    { It may no longer run here, or its group used its cap. }
    MustLeave := not ThreadMayRunOn(Running, Processor) or
      not SchedulingGroupMayRun(Running^.SchedulingGroup, Now);
    if MustLeave then
      MinimumPriority := LowestThreadPriority
    else if SliceOver then
      MinimumPriority := Integer(Running^.Priority)
    else
      MinimumPriority := Integer(Running^.Priority) + 1;
  end;

  { The real-time safety net: past the real-time share of this second,
    the threads that are not real-time come first, from this
    processor's queues (real-time ones run only if there are none). }
  NextThread := nil;
  if Processor^.RealTimeThrottled then
  begin
    if (Running <> Processor^.IdleThread) and ThreadIsRealTimeNow(Running) then
      NextThread := TakeReadyThreadBelow(Processor, LowestRealTimePriority, LowestThreadPriority)
    else
    begin
      NextThread := TakeReadyThreadBelow(Processor, LowestRealTimePriority, MinimumPriority);
      if (NextThread = nil) and (Running = Processor^.IdleThread) then
        NextThread := TakeReadyThreadFor(Processor, MinimumPriority);
    end;
  end
  else
    NextThread := TakeReadyThreadFor(Processor, MinimumPriority);
  if (NextThread = nil) and MustLeave then
    NextThread := Processor^.IdleThread;
  { Hybrid processors: a thread that used up its slice on a kind of core
    that does not suit it goes to an idle one that does (a busy thread
    up to a fast core that freed, a background one down to an efficient
    core). }
  if (NextThread = nil) and SliceOver and (Running <> Processor^.IdleThread) and HasHybridCores then
    if MoveToBetterCoreLocked(Processor, Running) then
      NextThread := Processor^.IdleThread;
  if NextThread = nil then
  begin
    if SliceOver then
    begin
      Processor^.SliceEndTime := SliceEndOf(Processor, Running, Now);
      { A thread running on: its utilisation grows, and the clock
        follows. }
      NoteTick(Processor, Running, ClockNanoseconds);
    end;
    DeferOrResumeClockTickLocked(Processor, Running);
    { Others wait behind it (one just came): its slice end is set on
      the clock. }
    if (Running <> Processor^.IdleThread) and
       ((ReadyThreadCountOf(Processor) > 0) or (Running^.SchedulingPolicy = PolicyDeadline) or
        ThreadIsCapped(Running)) then
      RequestClockInterruptBy(Processor^.SliceEndTime);
    { Idle beside threads a group's cap holds back: back when the cap's
      period ends. }
    if (Running = Processor^.IdleThread) and (ReadyThreadCountOf(Processor) > 0) and (ThrottleEndHint > Now) then
      RequestClockInterruptBy(ThrottleEndHint);
    UnlockProcessor(Processor);
    ApplyPendingPerformance(Processor);
    Exit;
  end;
  if (Running <> Processor^.IdleThread) and (Handovers[Processor^.Index].ThreadToPlace <> Running) then
    RequeueRunningThreadLocked(Processor, Running);
  SwitchToThread(NextThread, False);
end;

{ The current thread stopped being runnable (it waits or ended); the
  dispatcher lock is held. Switches to the next thread, handing over
  both locks. }
procedure SwitchAwayFromBlockedThreadLocked;
var
  Processor: PProcessor;
  NextThread: PThreadControlBlock;
begin
  Processor := CurrentProcessor;
  LockProcessor(Processor);
  NextThread := TakeReadyThreadFor(Processor, LowestThreadPriority);
  if NextThread = nil then
    NextThread := Processor^.IdleThread;
  SwitchToThread(NextThread, True);
end;

{ --- Sleeping -------------------------------------------------------- }

{ A thread waiting with a timeout is on the sleep queue of the processor
  it began the wait on, whose clock interrupt comes when the first one is
  due (Kernel.Clock); whoever ends the wait first takes it off. All of
  this is under the dispatcher lock. }

procedure InitializeSleepQueue(Processor: PProcessor);
begin
  InitializeListHead(Processor^.SleepQueue);
  Processor^.NextWakeUpTime := NeverDue;
end;

{ The earliest hard due time (soft + slack) of the processor's sleepers:
  when its clock interrupt must come. The queue is in soft order, so the
  look stops at the first sleeper whose soft time is past the earliest
  hard time found. }
procedure UpdateNextWakeUpTime(Processor: PProcessor);
var
  Entry: PListEntry;
  Sleeper: PThreadControlBlock;
  Earliest: QWord;
  Hard: QWord;
begin
  Earliest := NeverDue;
  Entry := Processor^.SleepQueue.Next;
  while Entry <> @Processor^.SleepQueue do
  begin
    Sleeper := ThreadFromTimerLink(Entry);
    if Sleeper^.WakeUpTime >= Earliest then
      Break;
    Hard := LatestWakeUp(Sleeper^.WakeUpTime, Sleeper^.WakeUpSlack);
    if Hard < Earliest then
      Earliest := Hard;
    Entry := Entry^.Next;
  end;
  Processor^.NextWakeUpTime := Earliest;
end;

procedure InsertIntoSleepQueue(Thread: PThreadControlBlock);
var
  Processor: PProcessor;
  Entry: PListEntry;
begin
  Processor := CurrentProcessor;
  Thread^.WakeUpSlack := TimerSlackFor(Thread^.SchedulingGroup = nil, ThreadIsRealTimeNow(Thread), Thread^.Qos);
  { Keep the queue ordered by wake-up time; equal times stay in order. }
  Entry := Processor^.SleepQueue.Next;
  while (Entry <> @Processor^.SleepQueue) and
        (ThreadFromTimerLink(Entry)^.WakeUpTime <= Thread^.WakeUpTime) do
    Entry := Entry^.Next;
  InsertBefore(Entry, @Thread^.TimerLink);
  Thread^.IsOnSleepQueue := True;
  Thread^.SleepProcessorIndex := Processor^.Index;
  UpdateNextWakeUpTime(Processor);
  RequestClockInterruptBy(Processor^.NextWakeUpTime);
end;

procedure RemoveFromSleepQueue(Thread: PThreadControlBlock);
begin
  RemoveListEntry(@Thread^.TimerLink);
  Thread^.IsOnSleepQueue := False;
  UpdateNextWakeUpTime(ProcessorByIndex(Thread^.SleepProcessorIndex));
end;

{ Wakes the threads on this processor's sleep queue whose time has come,
  and asks for the clock interrupt of the next one. }
procedure WakeExpiredSleepersLocked;
var
  Processor: PProcessor;
  Now: QWord;
  Thread: PThreadControlBlock;
begin
  Processor := CurrentProcessor;
  if ListIsEmpty(Processor^.SleepQueue) then
    Exit;
  Now := ClockNanoseconds;
  while not ListIsEmpty(Processor^.SleepQueue) do
  begin
    Thread := ThreadFromTimerLink(Processor^.SleepQueue.Next);
    if Thread^.WakeUpTime > Now then
      Break;
    WakeWaitingThreadLocked(Thread, WaitTimedOut);
  end;
  RequestClockInterruptBy(Processor^.NextWakeUpTime);
end;

{ --- Starvation ------------------------------------------------------- }

{ Gives the threads that have been ready for StarvationNanoseconds
  without running the top priority of their class for one time slice
  (Kernel.PriorityBoosts); at most StarvationScanLimit at a time. The
  dispatcher lock is held, no scheduling lock. }
procedure BoostStarvedThreadsLocked;
var
  Now: QWord;
  Thread: PThreadControlBlock;
  Boosted: Integer;
begin
  Now := ClockNanoseconds;
  if Now < NextStarvationScanTime then
    Exit;
  NextStarvationScanTime := Now + StarvationScanNanoseconds;
  Boosted := 0;
  while Boosted < StarvationScanLimit do
  begin
    Thread := TakeStarvedReadyThread(Now);
    if Thread = nil then
      Break;
    Thread^.Priority := HighestVariablePriority;
    Thread^.StarvationBoosted := True;
    AtomicIncrement(StarvationBoostCount);
    PlaceReadyThread(Thread);
    Inc(Boosted);
  end;
end;

function StarvationBoostTotal: QWord;
begin
  Result := QWord(StarvationBoostCount);
end;

{ --- Interrupt handlers ---------------------------------------------- }

{ On the processor itself, at DispatchLevel: whether its running thread
  is a deadline thread whose budget is spent, counting its run so far. }
function DeadlineBudgetIsSpent(Processor: PProcessor; Now: QWord): Boolean;
var
  Running: PThreadControlBlock;
  From: QWord;
  Spent: Int64;
begin
  Running := Processor^.RunningThread;
  if (Running = Processor^.IdleThread) or (Running^.SchedulingPolicy <> PolicyDeadline) then
    Exit(False);
  From := Processor^.RunningSince;
  if Processor^.RealTimeAccountedUntil > From then
    From := Processor^.RealTimeAccountedUntil;
  Spent := 0;
  if Now > From then
    Spent := Int64(Now - From);
  Result := Running^.DeadlineBudget - Spent <= 0;
end;

{ The current (deadline) thread, out of budget, waits in the sleep queue
  until its next period begins, with the budget and deadline of that
  period; a period already begun gives them at once (a missed one). }
procedure ThrottleDeadlineThread(Now: QWord);
var
  Thread: PThreadControlBlock;
  NextPeriod: QWord;
begin
  AcquireSpinLockAtCurrentLevel(DispatcherLock);
  Thread := CurrentThread;
  { Its run so far belongs to the period that ends, not to the next
    one's budget (the switch away would charge it there). }
  LockProcessor(CurrentProcessor);
  AccountRunLocked(CurrentProcessor, Thread, Now);
  UnlockProcessor(CurrentProcessor);
  NextPeriod := Thread^.AbsoluteDeadline - Thread^.DeadlineRelative + Thread^.DeadlinePeriod;
  if NextPeriod <= Now then
    NextPeriod := Now;
  Thread^.DeadlineBudget := Int64(Thread^.DeadlineRuntime);
  Thread^.AbsoluteDeadline := NextPeriod + Thread^.DeadlineRelative;
  if NextPeriod > Now then
  begin
    Thread^.DeadlineThrottled := True;
    Thread^.WaitIsAlertable := False;
    Thread^.WaitResult := WaitSignaled;
    Thread^.WakeUpTime := NextPeriod;
    InsertIntoSleepQueue(Thread);
    WaitCurrentThreadLocked;
    Thread^.DeadlineThrottled := False;
  end;
  ReleaseSpinLockAtCurrentLevel(DispatcherLock);
end;

procedure HandleDispatchInterrupt(Frame: PTrapFrame; Context: Pointer);
var
  Processor: PProcessor;
  Now: QWord;
begin
  { Suspend to RAM freezes processors here, where they hold no spin lock
    (the dispatch interrupt only runs below dispatch level). }
  FreezeThisProcessorIfRequested;
  { A processor whose timer stops while idle may have asked the boot
    processor's clock interrupt to come earlier. }
  ServeBroadcastRequest;
  { Work handed over by interrupt handlers may ready threads, so it runs
    before the next thread is chosen. }
  RunDeferredCalls;
  Processor := CurrentProcessor;
  Now := ClockNanoseconds;
  { Timeouts and starvation need the dispatcher lock; most dispatches
    (time slices, wake-ups from elsewhere) do not take it at all. }
  if (Now >= Processor^.NextWakeUpTime) or (Now >= NextStarvationScanTime) then
  begin
    AcquireSpinLockAtCurrentLevel(DispatcherLock);
    WakeExpiredSleepersLocked;
    BoostStarvedThreadsLocked;
    ReleaseSpinLockAtCurrentLevel(DispatcherLock);
  end;
  { A deadline thread out of budget waits for its next period. }
  if DeadlineBudgetIsSpent(Processor, Now) then
  begin
    ThrottleDeadlineThread(Now);
    Processor := CurrentProcessor;
  end;
  LockProcessor(Processor);
  PreemptIfNeededLocked(Processor);
end;

function RunnableThreadCount: LongWord;
var
  Index: LongWord;
  Processor: PProcessor;
begin
  Result := ReadyThreadTotal;
  for Index := 0 to ProcessorTotal - 1 do
  begin
    Processor := ProcessorByIndex(Index);
    if (Processor <> nil) and Processor^.IsOnline and (Processor^.RunningThread <> Processor^.IdleThread) then
      Inc(Result);
  end;
end;

{ Runs at clock level every few seconds; only integer arithmetic. }
procedure SampleLoad;
var
  Runnable: QWord;
  Index: Integer;
begin
  Runnable := QWord(RunnableThreadCount) * LoadOne;
  for Index := 0 to 2 do
    LoadAverage[Index] := (LoadAverage[Index] * LoadDecay[Index] +
      Runnable * (LoadOne - LoadDecay[Index])) shr LoadFractionBits;
end;

function TerminatedThreadsArePending: Boolean;
begin
  Result := PListEntry(AtomicLoad(PtrUInt(TerminatedThreads.Next))) <> @TerminatedThreads;
end;

procedure GetLoadAverages(out OneMinute, FiveMinutes, FifteenMinutes: LongWord);
begin
  OneMinute := LongWord((LoadAverage[0] * 100 + LoadOne div 2) shr LoadFractionBits);
  FiveMinutes := LongWord((LoadAverage[1] * 100 + LoadOne div 2) shr LoadFractionBits);
  FifteenMinutes := LongWord((LoadAverage[2] * 100 + LoadOne div 2) shr LoadFractionBits);
end;

procedure SchedulerClockInterrupt(Now: QWord; ElapsedTicks: QWord; InUserMode: Boolean);
var
  Processor: PProcessor;
  Thread: PThreadControlBlock;
  DispatchNeeded: Boolean;
begin
  Processor := CurrentProcessor;
  DispatchNeeded := (Now >= Processor^.NextWakeUpTime) or (Now >= NextStarvationScanTime);

  if (Processor^.Index = 0) and (Now >= NextLoadSampleTime) then
  begin
    SampleLoad;
    NextLoadSampleTime := Now + LoadSampleMilliseconds * NanosecondsPerMillisecond;
  end;

  if ElapsedTicks > 0 then
  begin
    Thread := Processor^.RunningThread;
    ChargeClockTicks(Thread, ElapsedTicks, InUserMode);
    if Thread <> Processor^.IdleThread then
    begin
      { Alone on the processor: the dispatch interrupt defers the tick
        (under the processor's lock, where the count is exact). }
      if ClockHasDynamicTick and not ClockTickIsDeferred(Processor) and
         (ReadyThreadCountOf(Processor) = 0) then
        DispatchNeeded := True;
    end;
  end;
  { Idle with threads queued that a group's cap held back: the cap's
    period may have ended. }
  if (Processor^.RunningThread = Processor^.IdleThread) and (ReadyThreadCountOf(Processor) > 0) then
    DispatchNeeded := True;
  { The slice is measured time: over when its end has come, whatever
    brought this interrupt (the tick, a timer, the slice end itself). }
  Thread := Processor^.RunningThread;
  if (Thread <> Processor^.IdleThread) and SliceHasEnded(Now, Processor^.SliceEndTime) and
     (AtomicLoad(Processor^.QuantumHasExpired) = 0) then
  begin
    AtomicStore(Processor^.QuantumHasExpired, 1);
    DispatchNeeded := True;
  end;

  if DispatchNeeded then
    HalRequestSoftwareInterrupt(DispatchLevel);
end;

function SchedulerSliceDeadline(Processor: PProcessor): QWord;
begin
  if Processor^.RunningThread = Processor^.IdleThread then
    Result := NeverDue
  else if (Processor^.RunningThread^.SchedulingPolicy = PolicyDeadline) or (ReadyThreadCountOf(Processor) > 0) or
          ThreadIsCapped(Processor^.RunningThread) then
    Result := Processor^.SliceEndTime
  else
    Result := NeverDue;
end;

function SchedulerHousekeepingTime(Processor: PProcessor): QWord;
begin
  if Processor^.Index = 0 then
    Result := NextLoadSampleTime
  else
    Result := NeverDue;
end;

{ --- Thread start and exit ------------------------------------------- }

{ First code run by every new thread. It arrives here from a context
  switch, at DispatchLevel with interrupts disabled, holding what the
  switch handed over. }
procedure ThreadStartTrampoline;
var
  Thread: PThreadControlBlock;
begin
  FinishThreadSwitch;
  LowerPriorityLevel(PassiveLevel);
  EnableInterrupts;

  Thread := CurrentThread;
  Thread^.StartRoutine(Thread^.StartContext);
  TerminateCurrentThread;
end;

procedure TerminateCurrentThread; noreturn;
var
  Thread: PThreadControlBlock;
begin
  ReleaseDeadlineShare(CurrentThread);
  AcquireDispatcherLock;
  Thread := CurrentProcessor^.RunningThread;
  if Thread = CurrentProcessor^.IdleThread then
    KernelPanic('the idle thread tried to terminate');
  { Its waiters would wait for ever, and keep pointing at it once it is
    freed (Kernel.PriorityInheritance). }
  if not ListIsEmpty(Thread^.OwnedInheritanceLocks) or (Thread^.BlockingInheritanceLock <> nil) then
    KernelPanicWithCode(PanicSchedulerFailure, 'a thread ended owning a lock others wait for',
      QWord(Thread), QWord(Thread^.OwnedInheritanceLocks.Next), QWord(Thread^.BlockingInheritanceLock), 0);

  Thread^.State := ThreadStateTerminated;
  { Taken off the list (and its stack freed) only once the dispatcher
    lock is released, after the switch away from it. }
  InsertAtTail(TerminatedThreads, @Thread^.SchedulerLink);
  SwitchAwayFromBlockedThreadLocked;

  KernelPanicWithCode(PanicSchedulerFailure, 'a terminated thread was resumed',
    QWord(Thread), 0, 0, 0);
end;

function TakeTerminatedThread: PThreadControlBlock;
var
  PreviousLevel: TPriorityLevel;
  Entry: PListEntry;
begin
  PreviousLevel := AcquireDispatcherLock;
  Entry := RemoveHeadEntry(TerminatedThreads);
  ReleaseDispatcherLock(PreviousLevel);

  if Entry = nil then
    Result := nil
  else
    Result := ThreadFromSchedulerLink(Entry);
end;

{ --- Finding a thread's processor ------------------------------------ }

{ Locks the processor whose queue Thread is in (if ready) or which runs
  it (if running) and returns it; nil (nothing locked) if it is neither.
  The dispatcher lock is held, so a waiting thread stays waiting; a
  thread moving between queues and processors is waited for. }
function LockProcessorOfThreadLocked(Thread: PThreadControlBlock): PProcessor;
var
  Index: LongWord;
begin
  repeat
    case Thread^.State of
      ThreadStateReady:
        begin
          Index := Thread^.QueuedProcessorIndex;
          if Index <> NotQueued then
          begin
            Result := ProcessorByIndex(Index);
            LockProcessor(Result);
            if (Thread^.State = ThreadStateReady) and (Thread^.QueuedProcessorIndex = Index) then
              Exit;
            UnlockProcessor(Result);
          end;
        end;
      ThreadStateRunning:
        begin
          Result := ProcessorByIndex(Thread^.LastProcessorIndex);
          LockProcessor(Result);
          if Result^.RunningThread = Thread then
            Exit;
          UnlockProcessor(Result);
        end;
    else
      Exit(nil);
    end;
    CpuRelax;
  until False;
end;

{ --- Public interface ------------------------------------------------ }

function AcquireDispatcherLock: TPriorityLevel;
begin
  Result := AcquireSpinLock(DispatcherLock);
end;

procedure ReleaseDispatcherLock(PreviousLevel: TPriorityLevel);
begin
  ReleaseSpinLock(DispatcherLock, PreviousLevel);
end;

procedure ReadyThreadLocked(Thread: PThreadControlBlock);
begin
  PlaceReadyThread(Thread);
end;

procedure WakeWaitingThreadLocked(Thread: PThreadControlBlock; Result: TWaitResult);
begin
  WakeWaitingThreadWithBoostLocked(Thread, Result, BoostNone);
end;

procedure WakeWaitingThreadWithBoostLocked(Thread: PThreadControlBlock; Result: TWaitResult;
  Boost: LongWord);
begin
  if Thread^.IsOnWaitList then
  begin
    RemoveListEntry(@Thread^.SchedulerLink);
    Thread^.IsOnWaitList := False;
  end;
  UnlinkWaitBlocksLocked(Thread);
  if Thread^.IsOnSleepQueue then
    RemoveFromSleepQueue(Thread);
  Thread^.WaitResult := Result;
  Thread^.WaitIsAlertable := False;
  if Result = WaitSignaled then
    Thread^.Priority := BoostedPriority(Thread^.BasePriority, Thread^.Priority, Boost);
  { A deadline thread back from a pause: a fresh budget and deadline if
    the old ones would let it run above its share (constant bandwidth). }
  if (Thread^.SchedulingPolicy = PolicyDeadline) and not Thread^.DeadlineThrottled and
     CbsNeedsRefresh(ClockNanoseconds, Thread^.AbsoluteDeadline, Thread^.DeadlineBudget, Thread^.DeadlineRuntime,
       Thread^.DeadlinePeriod) then
  begin
    Thread^.DeadlineBudget := Int64(Thread^.DeadlineRuntime);
    Thread^.AbsoluteDeadline := ClockNanoseconds + Thread^.DeadlineRelative;
  end;
  ReadyThreadLocked(Thread);
end;

function DeadlineForTimeout(TimeoutMilliseconds: QWord): QWord;
begin
  if TimeoutMilliseconds = InfiniteTimeout then
    Result := NeverDue
  else if TimeoutMilliseconds = 0 then
    Result := 0
  else
    Result := DeadlineAfterMilliseconds(TimeoutMilliseconds);
end;

function WaitCurrentThreadWithOptionsLocked(TimeoutMilliseconds: QWord;
  Alertable: Boolean): TWaitResult;
begin
  Result := WaitCurrentThreadUntilLocked(DeadlineForTimeout(TimeoutMilliseconds), Alertable);
end;

function WaitCurrentThreadUntilLocked(Deadline: QWord; Alertable: Boolean): TWaitResult;
var
  Thread: PThreadControlBlock;
  TimedOut: Boolean;
begin
  Thread := CurrentProcessor^.RunningThread;
  TimedOut := (Deadline <> NeverDue) and (Deadline <= ClockNanoseconds);
  if (Alertable and Thread^.AlertPending) or TimedOut then
  begin
    { The wait ends before it starts. }
    if Thread^.IsOnWaitList then
    begin
      RemoveListEntry(@Thread^.SchedulerLink);
      Thread^.IsOnWaitList := False;
    end;
    UnlinkWaitBlocksLocked(Thread);
    if TimedOut then
      Exit(WaitTimedOut);
    Exit(WaitAlerted);
  end;

  Thread^.WaitIsAlertable := Alertable;
  Thread^.WaitResult := WaitSignaled;
  if Deadline <> NeverDue then
  begin
    Thread^.WakeUpTime := Deadline;
    InsertIntoSleepQueue(Thread);
  end;
  WaitCurrentThreadLocked;
  Result := Thread^.WaitResult;
end;

procedure SetThreadPriority(Thread: PThreadControlBlock; Priority: LongWord);
var
  PreviousLevel: TPriorityLevel;
  Processor: PProcessor;
  Lowered: Boolean;
begin
  if Priority > HighestThreadPriority then
    Priority := HighestThreadPriority;
  if Priority < LowestThreadPriority then
    Priority := LowestThreadPriority;
  PreviousLevel := AcquireDispatcherLock;
  Processor := LockProcessorOfThreadLocked(Thread);
  { A new base priority ends any boost, but not what the waiters of
    the locks it owns are owed (Kernel.PriorityInheritance). }
  Thread^.BasePriority := Priority;
  Thread^.StarvationBoosted := False;
  Priority := PriorityFloor(Priority, Thread^.InheritedPriority);
  if Processor = nil then
    Thread^.Priority := Priority
  else if Thread^.State = ThreadStateReady then
  begin
    { Move it to the queue of its new priority. }
    RemoveReadyThread(Thread);
    Thread^.Priority := Priority;
    UnlockProcessor(Processor);
    PlaceReadyThread(Thread);
  end
  else
  begin
    Lowered := Priority < Thread^.Priority;
    Thread^.Priority := Priority;
    SetRunningPriority(Processor, Priority);
    UnlockProcessor(Processor);
    { Running, and now less important: a ready thread may now come
      first there (PreemptIfNeeded decides). }
    if Lowered then
      RequestDispatchOn(Processor);
  end;
  { A waiter for a lock: its owner inherits the new priority. }
  PropagateWaiterPriorityLocked(Thread);
  ReleaseDispatcherLock(PreviousLevel);
end;

procedure ChangeCurrentPriorityLocked(Thread: PThreadControlBlock; NewPriority: LongWord);
var
  Processor: PProcessor;
  Lowered: Boolean;
begin
  Processor := LockProcessorOfThreadLocked(Thread);
  if Processor = nil then
    Thread^.Priority := NewPriority
  else if Thread^.State = ThreadStateReady then
  begin
    RemoveReadyThread(Thread);
    Thread^.Priority := NewPriority;
    UnlockProcessor(Processor);
    PlaceReadyThread(Thread);
  end
  else
  begin
    Lowered := NewPriority < Thread^.Priority;
    Thread^.Priority := NewPriority;
    SetRunningPriority(Processor, NewPriority);
    UnlockProcessor(Processor);
    if Lowered then
      RequestDispatchOn(Processor);
  end;
end;

{ Sets the mask with the dispatcher lock held. }
procedure ApplyThreadAffinityLocked(Thread: PThreadControlBlock; const Mask: TProcessorSet);
var
  Processor: PProcessor;
begin
  Processor := LockProcessorOfThreadLocked(Thread);
  Thread^.AffinityMask := Mask;
  if Processor <> nil then
  begin
    if ThreadMayRunOn(Thread, Processor) then
      UnlockProcessor(Processor)
    else if Thread^.State = ThreadStateReady then
    begin
      RemoveReadyThread(Thread);
      UnlockProcessor(Processor);
      PlaceReadyThread(Thread);
    end
    else
    begin
      { Its processor reschedules, and it gives way (PreemptIfNeeded). }
      UnlockProcessor(Processor);
      RequestDispatchOn(Processor);
    end;
  end;
end;

{ An empty mask means every processor. }
function UsableMask(const Mask: TProcessorSet): TProcessorSet;
begin
  if ProcessorSetIsEmpty(Mask) then
    Result := FullProcessorSet
  else
    Result := Mask;
end;

procedure SetThreadAffinitySet(Thread: PThreadControlBlock; const Mask: TProcessorSet);
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireDispatcherLock;
  ApplyThreadAffinityLocked(Thread, UsableMask(Mask));
  ReleaseDispatcherLock(PreviousLevel);
end;

procedure SetThreadAffinity(Thread: PThreadControlBlock; Mask: QWord);
begin
  SetThreadAffinitySet(Thread, ProcessorSetFromBits(Mask));
end;

function ExchangeThreadAffinitySet(Thread: PThreadControlBlock; const Mask: TProcessorSet): TProcessorSet;
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireDispatcherLock;
  Result := Thread^.AffinityMask;
  ApplyThreadAffinityLocked(Thread, UsableMask(Mask));
  ReleaseDispatcherLock(PreviousLevel);
end;

function ReplaceThreadAffinitySet(Thread: PThreadControlBlock; const Expected, Mask: TProcessorSet): Boolean;
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireDispatcherLock;
  Result := ProcessorSetsEqual(Thread^.AffinityMask, UsableMask(Expected));
  if Result then
    ApplyThreadAffinityLocked(Thread, UsableMask(Mask));
  ReleaseDispatcherLock(PreviousLevel);
end;

procedure SetTimeSliceNanosecondsForTest(Nanoseconds: QWord);
begin
  if Nanoseconds = 0 then
    Nanoseconds := DefaultSliceNanoseconds;
  SetSliceNanoseconds(Nanoseconds);
end;

procedure SetTimeSliceTicksForTest(Ticks: LongInt);
begin
  if Ticks <= 0 then
    SetSliceNanoseconds(DefaultSliceNanoseconds)
  else
    SetSliceNanoseconds(QWord(Ticks) * DefaultSliceNanoseconds div QuantumTicks);
end;

function TicksToMilliseconds(Ticks: QWord): QWord;
begin
  Result := Ticks * 1000 div ClockTicksPerSecond;
end;

procedure AlertThread(Thread: PThreadControlBlock);
var
  PreviousLevel: TPriorityLevel;
  Processor: PProcessor;
begin
  PreviousLevel := AcquireDispatcherLock;
  Thread^.AlertPending := True;
  if (Thread^.State = ThreadStateWaiting) and Thread^.WaitIsAlertable then
    WakeWaitingThreadLocked(Thread, WaitAlerted)
  else if Thread^.State = ThreadStateRunning then
  begin
    { Running elsewhere: an interrupt there takes it to its next safe
      point now, rather than at a clock tick that may be deferred (or a
      second away). }
    Processor := ProcessorByIndex(Thread^.LastProcessorIndex);
    if (Processor <> nil) and (Processor <> CurrentProcessor) then
      RequestDispatchOnProcessor(Processor);
  end;
  ReleaseDispatcherLock(PreviousLevel);
end;

procedure SetThreadNeedsClockTick(Thread: PThreadControlBlock; Needs: Boolean);
var
  Processor: PProcessor;
  Index: LongWord;
  Deferred: Boolean;
  PreviousLevel: TPriorityLevel;
begin
  Thread^.NeedsClockTick := Needs;
  if not Needs then
    Exit;
  { Seen before the thread's state and processor are read below: a
    switch to it that this misses reads the flag after it. }
  FullMemoryBarrier;
  { Running with its tick deferred: the dispatch interrupt there looks
    again (PreemptIfNeededLocked) and starts the tick. Under the lock
    of the processor it last ran on, which a switch to it holds; looked
    at again if it moved meanwhile. }
  repeat
    Index := Thread^.LastProcessorIndex;
    Processor := ProcessorByIndex(Index);
    if Processor = nil then
      Exit;
    PreviousLevel := LockProcessorAtDispatchLevel(Processor);
    Deferred := (Processor^.RunningThread = Thread) and ClockTickIsDeferred(Processor);
    UnlockProcessorAndLower(Processor, PreviousLevel);
    if Deferred then
    begin
      RequestDispatchOn(Processor);
      Exit;
    end;
  until Thread^.LastProcessorIndex = Index;
end;

procedure ClearCurrentThreadAlert;
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireDispatcherLock;
  CurrentProcessor^.RunningThread^.AlertPending := False;
  ReleaseDispatcherLock(PreviousLevel);
end;

procedure WaitCurrentThreadLocked;
var
  Thread: PThreadControlBlock;
  Floor: LongWord;
  Before: LongWord;
begin
  Thread := CurrentProcessor^.RunningThread;
  if Thread = CurrentProcessor^.IdleThread then
    KernelPanic('the idle thread tried to wait');
  { A starvation boost is for one time slice of running only, and a
    fair share penalty for running only (one that waits is not what
    crowds the others out). }
  Before := Thread^.Priority;
  Floor := PriorityFloor(Thread^.BasePriority, Thread^.InheritedPriority);
  if Thread^.StarvationBoosted then
  begin
    Thread^.StarvationBoosted := False;
    Thread^.Priority := Floor;
  end;
  if Thread^.Priority < Floor then
    Thread^.Priority := Floor;
  { Waiting for a lock: its owner inherits what it waits at. }
  if Thread^.Priority <> Before then
    PropagateWaiterPriorityLocked(Thread);
  Thread^.State := ThreadStateWaiting;
  SwitchAwayFromBlockedThreadLocked;
  { Readied and run again: the switch released the dispatcher lock,
    which the caller still expects to hold. }
  AcquireSpinLockAtCurrentLevel(DispatcherLock);
end;

function IdleProcessorFoundWork: Boolean;
var
  PreviousLevel: TPriorityLevel;
  Processor: PProcessor;
begin
  PreviousLevel := RaisePriorityLevel(DispatchLevel);
  Processor := CurrentProcessor;
  Result := StealWasRefused(Processor) and PullThreadForIdleProcessor(Processor);
  if Result then
    HalRequestSoftwareInterrupt(DispatchLevel);
  { The dispatch interrupt, if requested, comes as the level drops. }
  LowerPriorityLevel(PreviousLevel);
end;

procedure StartProcessorScheduling(Processor: PProcessor; IdleThread: PThreadControlBlock);
begin
  InitializeSleepQueue(Processor);
  Handovers[Processor^.Index].HandsOverDispatcherLock := False;
  Handovers[Processor^.Index].ThreadToPlace := nil;
  Handovers[Processor^.Index].PlaceHint := nil;
  IdleThread^.State := ThreadStateRunning;
  IdleThread^.Priority := IdlePriority;
  IdleThread^.BasePriority := IdlePriority;
  InitializeThreadInheritance(IdleThread);
  IdleThread^.AddressSpaceRoot := KernelPageTableRoot;
  Processor^.QuantumHasExpired := 0;
  Processor^.SliceEndTime := NeverDue;
  Processor^.IdleThread := IdleThread;
  Processor^.RunningThread := IdleThread;
  SetRunningPriority(Processor, IdlePriority);
  StartProcessorTime(Processor, ClockNanoseconds);
  ArchSetThreadInterruptStack(IdleThread^.StackTop);
  MarkProcessorOnline(Processor);
end;

procedure InitializeScheduler(IdleThread: PThreadControlBlock);
var
  LimitOption: QWord;
begin
  InitializeSpinLock(DispatcherLock);
  InitializeSpinLock(DeadlineLock);
  InitializeGroupRegistry;
  if GetKernelOptionNumber('realtimelimit', LimitOption) then
    SetRealTimeLimitPercent(LongWord(LimitOption));
  InitializeReadyQueues;
  InitializeListHead(TerminatedThreads);
  SwitchCount := 0;
  StarvationBoostCount := 0;
  NextStarvationScanTime := ClockNanoseconds + StarvationScanNanoseconds;
  StartProcessorScheduling(CurrentProcessor, IdleThread);

  if not RegisterInterruptHandler(HalDispatchInterruptVector, @HandleDispatchInterrupt, nil) then
    KernelPanic('dispatch interrupt vector is already in use');
end;

procedure StartSchedulingOnThisProcessor(IdleThread: PThreadControlBlock);
begin
  StartProcessorScheduling(CurrentProcessor, IdleThread);
end;

procedure InitializeThreadControlBlock(Thread: PThreadControlBlock;
  StackBase, StackTop: QWord; StartRoutine: TThreadStartRoutine;
  StartContext: Pointer; Priority: LongWord; Name: PChar);
begin
  if (Priority < LowestThreadPriority) or (Priority > HighestThreadPriority) then
    KernelPanicWithCode(PanicSchedulerFailure, 'invalid thread priority', Priority, 0, 0, 0);

  Thread^.StackBase := StackBase;
  Thread^.StackTop := StackTop;
  Thread^.State := ThreadStateInitialized;
  Thread^.Priority := Priority;
  Thread^.BasePriority := Priority;
  Thread^.StarvationBoosted := False;
  InitializeThreadInheritance(Thread);
  Thread^.SchedulingGroup := nil;
  Thread^.ReadySince := 0;
  Thread^.VirtualRuntime := 0;
  Thread^.Qos := QosDefault;
  Thread^.SchedulingPolicy := PolicyNormal;
  Thread^.DeadlineBudget := 0;
  Thread^.AbsoluteDeadline := 0;
  Thread^.DeadlineThrottled := False;
  Thread^.AffinityMask := FullProcessorSet;
  Thread^.LastProcessorIndex := CurrentProcessorIndexOrZero;
  Thread^.LastRanUntil := 0;
  Thread^.Utilisation := 0;
  Thread^.UtilisationStamp := 0;
  Thread^.QueuedProcessorIndex := NotQueued;
  InitializeListHead(Thread^.SchedulerLink);
  InitializeListHead(Thread^.TimerLink);
  Thread^.WakeUpTime := 0;
  Thread^.StartRoutine := StartRoutine;
  Thread^.StartContext := StartContext;
  CopyText(@Thread^.Name[0], Name, ThreadNameLength);
  { Kernel threads use the kernel address space; the process manager
    changes this for threads of user processes. }
  Thread^.AddressSpaceRoot := KernelPageTableRoot;
  Thread^.UserThreadPointer := 0;
  ArchInitializeFpuState(FpuStateArea(Thread));
  Thread^.SavedStackPointer := ArchPrepareInitialStack(StackTop, @ThreadStartTrampoline);
end;

procedure StartThread(Thread: PThreadControlBlock);
var
  PreviousLevel: TPriorityLevel;
begin
  if Thread^.State <> ThreadStateInitialized then
    KernelPanicWithCode(PanicSchedulerFailure, 'starting a thread twice', QWord(Thread), 0, 0, 0);

  PreviousLevel := AcquireDispatcherLock;
  ReadyThreadLocked(Thread);
  ReleaseDispatcherLock(PreviousLevel);
end;

function CurrentThread: PThreadControlBlock;
begin
  { One load: the thread cannot move to another processor halfway. }
  Result := PThreadControlBlock(ArchCurrentThreadBlock);
end;

procedure YieldExecution;
var
  PreviousLevel: TPriorityLevel;
  Processor: PProcessor;
  Running: PThreadControlBlock;
  NextThread: PThreadControlBlock;
begin
  PreviousLevel := RaisePriorityLevel(DispatchLevel);
  Processor := CurrentProcessor;
  LockProcessor(Processor);
  Running := Processor^.RunningThread;
  NextThread := nil;
  if Running <> Processor^.IdleThread then
    NextThread := TakeReadyThreadFor(Processor, Integer(Running^.Priority));
  if NextThread = nil then
    UnlockProcessor(Processor)
  else
  begin
    RequeueRunningThreadLocked(Processor, Running);
    SwitchToThread(NextThread, False);
  end;
  LowerPriorityLevel(PreviousLevel);
end;

procedure SleepMilliseconds(Milliseconds: QWord);
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireDispatcherLock;
  WaitCurrentThreadWithOptionsLocked(Milliseconds, False);
  ReleaseDispatcherLock(PreviousLevel);
end;

function SleepAlertable(Milliseconds: QWord): Boolean;
begin
  Result := SleepAlertableUntil(DeadlineForTimeout(Milliseconds));
end;

function SleepAlertableUntil(Deadline: QWord): Boolean;
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireDispatcherLock;
  Result := WaitCurrentThreadUntilLocked(Deadline, True) <> WaitAlerted;
  ReleaseDispatcherLock(PreviousLevel);
end;

function ContextSwitchCount: QWord;
begin
  Result := QWord(SwitchCount);
end;

function SetThreadSchedulingPolicy(Thread: PThreadControlBlock; Policy, Priority: LongWord;
  Runtime, Deadline, Period: QWord): LongInt;
var
  PreviousLevel: TPriorityLevel;
  OldShare: QWord;
  Admitted: Boolean;
  NewBase: LongWord;
begin
  case Policy of
    PolicyNormal:
      begin
        if (Priority < LowestThreadPriority) or (Priority >= LowestRealTimePriority) then
          Exit(ErrorInvalidArgument);
        NewBase := Priority;
      end;
    PolicyFirstInFirstOut, PolicyRoundRobin:
      begin
        if (Priority < LowestRealTimePriority) or (Priority >= DeadlinePriority) then
          Exit(ErrorInvalidArgument);
        NewBase := Priority;
      end;
    PolicyDeadline:
      begin
        if not DeadlineParametersValid(Runtime, Deadline, Period) then
          Exit(ErrorInvalidArgument);
        NewBase := DeadlinePriority;
      end;
  else
    Exit(ErrorInvalidArgument);
  end;
  { The share: given back by an old deadline policy, taken by a new one. }
  OldShare := 0;
  if Thread^.SchedulingPolicy = PolicyDeadline then
    OldShare := DeadlineShare(Thread^.DeadlineRuntime, Thread^.DeadlinePeriod);
  PreviousLevel := AcquireSpinLock(DeadlineLock);
  Admitted := True;
  if Policy = PolicyDeadline then
    Admitted := AdmitDeadline(AdmittedShares - OldShare, Runtime, Period, OnlineProcessorCount, RealTimeLimitPercent);
  if Admitted then
  begin
    AdmittedShares := AdmittedShares - OldShare;
    if Policy = PolicyDeadline then
      AdmittedShares := AdmittedShares + DeadlineShare(Runtime, Period);
  end;
  ReleaseSpinLock(DeadlineLock, PreviousLevel);
  if not Admitted then
    Exit(ErrorBusy);

  PreviousLevel := AcquireDispatcherLock;
  Thread^.DeadlineRuntime := Runtime;
  Thread^.DeadlineRelative := Deadline;
  Thread^.DeadlinePeriod := Period;
  Thread^.DeadlineBudget := Int64(Runtime);
  Thread^.AbsoluteDeadline := ClockNanoseconds + Deadline;
  Thread^.SchedulingPolicy := Policy;
  ReleaseDispatcherLock(PreviousLevel);
  { Its base priority (requeued at it if ready: the deadline as its
    place). }
  SetThreadPriority(Thread, NewBase);
  Result := ErrorNone;
end;

var
  OfflineChangeBusy: PtrUInt = 0;

function SetProcessorSchedulable(Index: LongWord; Schedulable: Boolean): LongInt;
var
  Processor: PProcessor;
  PreviousLevel: TPriorityLevel;
  Thread: PThreadControlBlock;
  Deadline: QWord;
begin
  Processor := ProcessorByIndex(Index);
  if (Processor = nil) or not Processor^.IsOnline or (Index = 0) then
    Exit(ErrorInvalidArgument);
  if Processor^.SchedulingOffline = not Schedulable then
    Exit(ErrorNone);
  if not Schedulable and (ProcessorSetCount(OnlineProcessorSet) <= 1) then
    Exit(ErrorInvalidArgument);
  if AtomicCompareExchange(OfflineChangeBusy, 1, 0) <> 0 then
    Exit(ErrorBusy);
  if Schedulable then
  begin
    SetProcessorSchedulingOffline(Processor, False);
    RequestDispatchOnProcessor(Processor);
    AtomicStore(OfflineChangeBusy, 0);
    Exit(ErrorNone);
  end;

  SetProcessorSchedulingOffline(Processor, True);
  { Off it ourselves (its dispatch interrupt moves us). }
  while CurrentProcessorIndexOrZero = Index do
  begin
    PreviousLevel := RaisePriorityLevel(DispatchLevel);
    HalRequestSoftwareInterrupt(DispatchLevel);
    LowerPriorityLevel(PreviousLevel);
  end;
  { Its running thread gives way (PreemptIfNeeded: it may not run there). }
  RequestDispatchOnProcessor(Processor);
  { Its queued threads go elsewhere. }
  repeat
    PreviousLevel := LockProcessorAtDispatchLevel(Processor);
    Thread := TakeAnyQueuedThread(Processor);
    UnlockProcessor(Processor);
    if Thread <> nil then
      PlaceReadyThread(Thread);
    LowerPriorityLevel(PreviousLevel);
  until Thread = nil;
  { The timed waits begun there end here instead. }
  PreviousLevel := AcquireDispatcherLock;
  while not ListIsEmpty(Processor^.SleepQueue) do
  begin
    Thread := ThreadFromTimerLink(Processor^.SleepQueue.Next);
    RemoveFromSleepQueue(Thread);
    InsertIntoSleepQueue(Thread);
  end;
  ReleaseDispatcherLock(PreviousLevel);
  { And the timers. }
  MoveTimersHere(Processor);
  { Until it runs its idle thread (a thread left in a system call with
    interrupts off a moment longer). }
  Deadline := DeadlineAfterMilliseconds(1000);
  while (Processor^.RunningThread <> Processor^.IdleThread) and (ClockNanoseconds < Deadline) do
    SleepMilliseconds(1);
  AtomicStore(OfflineChangeBusy, 0);
  Result := ErrorNone;
end;

end.
