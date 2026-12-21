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
  Kernel self tests, run once during startup.

  They exercise the memory manager, the scheduler and the synchronization
  primitives under real conditions (threads, preemption, interrupts), so a
  regression shows up on every boot. A failing test stops the system with
  a panic that names it.
}
unit Kernel.SelfTest;

{$mode objfpc}

interface

{ The heap test, run before the drivers and the system threads that
  allocate as they start (the disks, the network, the boot log file),
  so that the heap's growth it measures is its own. }
procedure RunEarlyKernelSelfTests;
procedure RunKernelSelfTests;

{ For other self tests: report a passed test, or stop the system with a
  panic naming the failed check. }
procedure ReportPassed(TestName: PChar);
procedure Check(Condition: Boolean; Description: PChar);
{ A check of a measured time (a sleep's lateness, a wake-up's latency,
  a timer's rate): a failure stops the system only with selftest.strict
  or test-exit (the automated test runs); on a real machine it is
  logged as a warning and the boot goes on, as Linux warns. }
procedure CheckTiming(Condition: Boolean; Description: PChar);
{ A check whose outcome a real machine's hardware can change in ways
  QEMU's does not (when a processor's own interrupt arrives, say), of a
  path only a hypervisor needs: a failure stops the system only with
  selftest.strict or test-exit; on a real machine it is a warning. }
procedure CheckStrictOnly(Condition: Boolean; Description: PChar);

implementation

uses
  Runtime.Atomic,
  Memory.Layout,
  Memory.PhysicalPages,
  Memory.KernelHeap,
  Memory.KernelStacks,
  Kernel.PriorityLevel,
  Kernel.Threads,
  Kernel.Scheduler,
  Kernel.Events,
  Kernel.Mutex,
  Kernel.Clock,
  Kernel.DeferredCalls,
  Kernel.Timers,
  Kernel.Processors,
  Objects.Manager,
  Kernel.Panic,
  Processes.Thread,
  Kernel.Arch.UserCopy,
  Debug.Output,
  Debug.FramebufferConsole,
  Kernel.Options;

var
  { Timing warnings since the last test reported. }
  TimingWarnings: Integer = 0;

procedure ReportPassed(TestName: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('selftest');
  DebugWrite(TestName);
  DebugWrite(': ');
  DebugSetColor(ColorGreen);
  DebugWrite('passed');
  DebugResetColor;
  if TimingWarnings > 0 then
  begin
    DebugWrite(', with ');
    DebugWriteDecimal(TimingWarnings);
    DebugWrite(' timing warning(s)');
  end;
  DebugWriteLine('');
  DebugEndMessage;
  TimingWarnings := 0;
end;

procedure Check(Condition: Boolean; Description: PChar);
begin
  if not Condition then
  begin
    BeginKernelPanic(PanicAssertionFailed, 'kernel self test failed');
    DebugWrite('  ');
    DebugWriteLine(Description);
    FinishKernelPanic;
  end;
end;

function TimingChecksAreStrict: Boolean;
begin
  Result := KernelOptionIsSet(OptionStrictSelfTests) or KernelOptionIsSet(OptionTestExit);
end;

procedure WarnOrFail(Description, Kind: PChar);
begin
  if TimingChecksAreStrict then
    Check(False, Description);
  Inc(TimingWarnings);
  DebugBeginMessage;
  DebugWriteTag('selftest');
  DebugSetColor(ColorYellow);
  DebugWrite(Kind);
  DebugResetColor;
  DebugWrite(Description);
  DebugWriteLine(' (selftest.strict makes it a failure)');
  DebugEndMessage;
end;

procedure CheckTiming(Condition: Boolean; Description: PChar);
begin
  if not Condition then
    WarnOrFail(Description, 'timing warning: ');
end;

procedure CheckStrictOnly(Condition: Boolean; Description: PChar);
begin
  if not Condition then
    WarnOrFail(Description, 'warning: ');
end;

{ --- Heap ------------------------------------------------------------ }

{ Allocates blocks of many sizes, fills each with its own pattern, checks
  that no block overwrote another, then frees them all. }
procedure ExerciseHeapOnce;
const
  BlockCount = 64;
var
  Blocks: array[0..BlockCount - 1] of PByte;
  Index: Integer;
  ByteIndex: QWord;
  BlockSize: QWord;
  LargeBlock: PQWord;
  LargeBlockWords: Integer;
begin
  for Index := 0 to BlockCount - 1 do
  begin
    BlockSize := QWord(Index) * 29 + 1;
    Blocks[Index] := PByte(AllocateKernelMemory(BlockSize));
    Check(Blocks[Index] <> nil, 'small heap allocation failed');
    Check((QWord(Blocks[Index]) and 15) = 0, 'heap block is not 16-byte aligned');
    for ByteIndex := 1 to BlockSize do
      Blocks[Index][ByteIndex - 1] := Byte(Index);
  end;

  for Index := 0 to BlockCount - 1 do
  begin
    BlockSize := QWord(Index) * 29 + 1;
    for ByteIndex := 1 to BlockSize do
      Check(Blocks[Index][ByteIndex - 1] = Byte(Index), 'heap block contents were overwritten');
    FreeKernelMemory(Blocks[Index]);
  end;

  { A large block spanning several mapped pages. }
  LargeBlockWords := Integer((5 * PageSize) div SizeOf(QWord));
  LargeBlock := PQWord(AllocateKernelMemory(5 * PageSize));
  Check(LargeBlock <> nil, 'large heap allocation failed');
  for Index := 0 to LargeBlockWords - 1 do
    LargeBlock[Index] := QWord(Index);
  for Index := 0 to LargeBlockWords - 1 do
    Check(LargeBlock[Index] = QWord(Index), 'large heap block contents were overwritten');
  FreeKernelMemory(LargeBlock);
end;

procedure TestKernelHeap;
var
  PagesAfterFirstRound: QWord;
begin
  { The first round may grow the size classes; those pages are kept for
    reuse. A second identical round must then not need any more memory.
    With heap checks, freed blocks wait in a quarantine instead of being
    reused at once: each round empties it before counting. Only the
    heap's own pages are counted, and the test runs before the drivers
    and system threads start allocating (RunEarlyKernelSelfTests). }
  ExerciseHeapOnce;
  FlushKernelHeapQuarantine;
  PagesAfterFirstRound := KernelHeapPagesOwned;

  ExerciseHeapOnce;
  FlushKernelHeapQuarantine;
  Check(KernelHeapPagesOwned <= PagesAfterFirstRound, 'kernel heap leaked physical pages');

  ReportPassed('kernel heap');
end;

{ --- Events ---------------------------------------------------------- }

const
  PingPongRounds = 50;

var
  PingEvent: TEvent;
  PongEvent: TEvent;
  PongThreadFinished: TEvent;
  PongCount: Int64;

procedure PongThreadMain(Context: Pointer);
var
  Round: Integer;
begin
  for Round := 1 to PingPongRounds do
  begin
    WaitForEvent(PingEvent);
    AtomicIncrement(PongCount);
    SignalEvent(PongEvent);
  end;
  SignalEvent(PongThreadFinished);
end;

procedure TestEventPingPong;
var
  Round: Integer;
  Thread: PThread;
begin
  InitializeEvent(PingEvent, EventKindSynchronization, False);
  InitializeEvent(PongEvent, EventKindSynchronization, False);
  InitializeEvent(PongThreadFinished, EventKindNotification, False);
  PongCount := 0;

  Thread := CreateSystemThread(@PongThreadMain, nil, DefaultThreadPriority, 'Pong', False);
  Check(Thread <> nil, 'could not create the pong thread');

  for Round := 1 to PingPongRounds do
  begin
    SignalEvent(PingEvent);
    WaitForEvent(PongEvent);
    Check(PongCount = Round, 'ping-pong rounds got out of step');
  end;

  WaitForEvent(PongThreadFinished);
  ReportPassed('event ping-pong between threads');
end;

{ --- Sleeping -------------------------------------------------------- }

type
  TClockLateness = array[0..MaximumProcessors - 1] of QWord;

procedure RecordClockLateness(out Totals: TClockLateness);
var
  Index: LongWord;
  Processor: PProcessor;
begin
  for Index := 0 to MaximumProcessors - 1 do
  begin
    Processor := ProcessorByIndex(Index);
    if Processor <> nil then
      Totals[Index] := Processor^.ClockInterruptLateNanoseconds
    else
      Totals[Index] := 0;
  end;
end;

{ The most one processor's clock interrupts came late since Totals: time
  a sleep could not end in, the kernel having set the clock on time. }
function ClockLatenessSince(constref Totals: TClockLateness): QWord;
var
  Index: LongWord;
  Processor: PProcessor;
  Late: QWord;
begin
  Result := 0;
  for Index := 0 to MaximumProcessors - 1 do
  begin
    Processor := ProcessorByIndex(Index);
    if Processor = nil then
      Continue;
    Late := Processor^.ClockInterruptLateNanoseconds - Totals[Index];
    if Late > Result then
      Result := Late;
  end;
end;

{ A sleep that overran by no more than the clock interrupts came late
  passes, said in the log: the kernel set the clock on time and the
  timer was late (QEMU's main loop polls on through a generic timer at
  times, scripts/test-qemu-arm64.sh). A lost wake-up is a clock set for
  later, which no lateness explains. }
procedure CheckSleep(Milliseconds: QWord; Slack: QWord);
var
  Start: QWord;
  Elapsed: QWord;
  Lateness: TClockLateness;
  Late: QWord;
  Limit: QWord;
begin
  RecordClockLateness(Lateness);
  Start := ClockNanoseconds;
  SleepMilliseconds(Milliseconds);
  Elapsed := ClockNanoseconds - Start;
  Late := ClockLatenessSince(Lateness);
  Check(Elapsed >= Milliseconds * NanosecondsPerMillisecond, 'sleep returned early');
  Limit := (Milliseconds + Slack) * NanosecondsPerMillisecond;
  if Elapsed > Limit then
  begin
    { How long, before the panic: a lost clock interrupt shows as a
      fallback's length (the 1 s residual tick, the 4 s longest wait),
      a busy host as a smaller overshoot. }
    DebugBeginMessage;
    DebugWriteTag('selftest');
    DebugWrite('a sleep of ');
    DebugWriteDecimal(Milliseconds);
    DebugWrite(' ms took ');
    DebugWriteDecimal(Elapsed div 1000);
    DebugWrite(' us; the clock interrupts came up to ');
    DebugWriteDecimal(Late div 1000);
    DebugWriteLine(' us after the time they were set for');
    DebugEndMessage;
  end;
  CheckTiming(Elapsed <= Limit + Late, 'sleep took far too long');
end;

{ Sleeps end when due, not at the next 10 ms tick: a sleep of 3 ms
  takes no 10 ms (with room for a slow emulator over many tries). }
procedure TestSleep;
const
  ShortSleeps = 20;
  ShortSleepMilliseconds = 3;
var
  Round: Integer;
  Start: QWord;
  Lateness: TClockLateness;
begin
  CheckSleep(200, 50);
  CheckSleep(1, 50);
  RecordClockLateness(Lateness);
  Start := ClockNanoseconds;
  for Round := 1 to ShortSleeps do
    SleepMilliseconds(ShortSleepMilliseconds);
  CheckTiming(ClockNanoseconds - Start < ShortSleeps * 8 * NanosecondsPerMillisecond + ClockLatenessSince(Lateness),
    'short sleeps last a clock tick');
  ReportPassed('timed sleep');
end;

{ --- Preemption ------------------------------------------------------ }

const
  SpinnerCount = 3;

var
  SpinnerProgress: array[0..SpinnerCount - 1] of Int64;
  StopSpinners: PtrUInt;
  SpinnersFinished: Int64;
  AllSpinnersFinished: TEvent;

{ Spins without ever blocking or yielding, so other threads of the same
  priority only get to run if the clock preempts it. }
procedure SpinnerThreadMain(Context: Pointer);
var
  SpinnerIndex: PtrUInt;
begin
  SpinnerIndex := PtrUInt(Context);
  while AtomicLoad(StopSpinners) = 0 do
    AtomicIncrement(SpinnerProgress[SpinnerIndex]);

  if AtomicIncrement(SpinnersFinished) = SpinnerCount then
    SignalEvent(AllSpinnersFinished);
end;

procedure TestPreemption;
var
  Index: Integer;
  Thread: PThread;
begin
  InitializeEvent(AllSpinnersFinished, EventKindNotification, False);
  StopSpinners := 0;
  SpinnersFinished := 0;
  for Index := 0 to SpinnerCount - 1 do
    SpinnerProgress[Index] := 0;

  for Index := 0 to SpinnerCount - 1 do
  begin
    Thread := CreateSystemThread(@SpinnerThreadMain, Pointer(PtrUInt(Index)),
      DefaultThreadPriority, 'Spinner', False);
    Check(Thread <> nil, 'could not create a spinner thread');
  end;

  { This thread runs at a higher priority, so it gets the processor back
    as soon as the sleep ends, even though the spinners never block. }
  SleepMilliseconds(300);
  AtomicStore(StopSpinners, 1);
  WaitForEvent(AllSpinnersFinished);

  for Index := 0 to SpinnerCount - 1 do
    Check(SpinnerProgress[Index] > 0, 'a spinner thread never ran (no preemption)');

  ReportPassed('preemptive time slicing');
end;

{ --- Mutexes ---------------------------------------------------------- }

const
  MutexWorkerCount = 3;
  MutexIterations = 200;

var
  TestMutex: TMutex;
  ProtectedCounter: Int64;
  MutexWorkersFinished: Int64;
  AllMutexWorkersFinished: TEvent;

{ Reads the counter, yields the processor, then writes it back. Without
  mutual exclusion other workers would run in between and updates would
  be lost. }
procedure MutexWorkerMain(Context: Pointer);
var
  Iteration: Integer;
  ValueRead: Int64;
begin
  for Iteration := 1 to MutexIterations do
  begin
    AcquireMutex(TestMutex);
    AcquireMutex(TestMutex); { recursive acquisition by the owner }
    ValueRead := ProtectedCounter;
    YieldExecution;
    ProtectedCounter := ValueRead + 1;
    ReleaseMutex(TestMutex);
    ReleaseMutex(TestMutex);
  end;

  if AtomicIncrement(MutexWorkersFinished) = MutexWorkerCount then
    SignalEvent(AllMutexWorkersFinished);
end;

procedure TestMutualExclusion;
var
  Index: Integer;
  Thread: PThread;
begin
  InitializeMutex(TestMutex);
  InitializeEvent(AllMutexWorkersFinished, EventKindNotification, False);
  ProtectedCounter := 0;
  MutexWorkersFinished := 0;

  for Index := 1 to MutexWorkerCount do
  begin
    Thread := CreateSystemThread(@MutexWorkerMain, nil, DefaultThreadPriority, 'MutexWorker', False);
    Check(Thread <> nil, 'could not create a mutex worker thread');
  end;

  WaitForEvent(AllMutexWorkersFinished);
  Check(ProtectedCounter = MutexWorkerCount * MutexIterations, 'mutex did not provide mutual exclusion');
  Check(TestMutex.Inheritance.Owner = nil, 'mutex still has an owner after all releases');
  ReportPassed('mutex mutual exclusion');
end;

{ --- Thread exit ----------------------------------------------------- }

procedure ShortLivedThreadMain(Context: Pointer);
begin
  { Returning from the start routine terminates the thread. }
end;

procedure TestThreadExitAndCleanup;
const
  ThreadCount = 20;
  { The idle thread cleans up exited threads; how long it may take. }
  CleanupWaitMilliseconds = 2000;
  CleanupPollMilliseconds = 20;
var
  FreedBefore: Int64;
  Index, Waited: Integer;
  Thread: PThread;
begin
  { The stacks freed are counted, not the stacks in use nor the free
    pages: on a real machine drivers' and services' threads start (and
    take stacks) while this runs. Other threads ending meanwhile can
    only make it pass sooner, never hide all 20 leaking. }
  FreedBefore := KernelStacksFreed;

  for Index := 1 to ThreadCount do
  begin
    Thread := CreateSystemThread(@ShortLivedThreadMain, nil, DefaultThreadPriority,
      'ShortLived', False);
    Check(Thread <> nil, 'could not create a short lived thread');
  end;

  Waited := 0;
  while (KernelStacksFreed - FreedBefore < ThreadCount) and (Waited < CleanupWaitMilliseconds) do
  begin
    SleepMilliseconds(CleanupPollMilliseconds);
    Inc(Waited, CleanupPollMilliseconds);
  end;
  Check(KernelStacksFreed - FreedBefore >= ThreadCount, 'exited threads did not release their stacks');
  ReportPassed('thread exit and cleanup');
end;

{ --- Copies to user memory that is not there --------------------------- }

{ A kernel thread has no user mappings at all, so copying to or from a
  user address faults; the copy must fail instead of stopping the
  system. }
procedure TestUserCopyFault;
const
  UnmappedUserAddress = QWord($10000);
var
  Buffer: array[0..63] of Char;
begin
  Buffer[0] := 'x';
  Check(ArchCopyUserMemory(Pointer(UnmappedUserAddress), @Buffer[0], SizeOf(Buffer)) = UserCopyFaulted,
    'a copy to unmapped user memory did not fail');
  Check(ArchCopyUserMemory(@Buffer[0], Pointer(UnmappedUserAddress), SizeOf(Buffer)) = UserCopyFaulted,
    'a copy from unmapped user memory did not fail');
  Check(ArchCopyUserString(@Buffer[0], PChar(UnmappedUserAddress), SizeOf(Buffer)) = UserCopyFaulted,
    'a string copy from unmapped user memory did not fail');
  Check(not CurrentThread^.UserCopyActive, 'the copy mark was left set');
  ReportPassed('copies to missing user memory fail safely');
end;

{ --- Timers ------------------------------------------------------------ }

const
  { The runs of the timer test's call that are remembered. }
  RecordedTimerRuns = 4;

var
  TimerFiredTime: QWord;
  TimerFiredCount: Int64;
  TimerRunTimes: array[0..RecordedTimerRuns - 1] of QWord;
  TimerRunProcessors: array[0..RecordedTimerRuns - 1] of LongWord;

procedure NoteTimerFired(Context: Pointer);
var
  Run: Int64;
begin
  TimerFiredTime := ClockNanoseconds;
  Run := AtomicIncrement(TimerFiredCount) - 1;
  if (Run >= 0) and (Run < RecordedTimerRuns) then
  begin
    TimerRunTimes[Run] := TimerFiredTime;
    TimerRunProcessors[Run] := CurrentProcessorIndex;
  end;
end;

{ Microseconds from Start to Time, a time before Start shown negative. }
procedure WriteMicrosecondsSince(Start: QWord; Time: QWord);
begin
  if Time >= Start then
    DebugWriteDecimal((Time - Start) div 1000)
  else
  begin
    DebugWrite('-');
    DebugWriteDecimal((Start - Time) div 1000);
  end;
  DebugWrite(' us');
end;

function ProcessorIndexOf(Processor: PProcessor): Int64;
begin
  if Processor = nil then
    Result := -1
  else
    Result := Processor^.Index;
end;

{ Before the panic: how many times the call ran, when and where, and
  where the two timers were set (times from SetTime). }
procedure WriteTimerRuns(SetTime: QWord; constref Timer: TTimer; constref CancelledTimer: TTimer);
var
  Count: Int64;
  Run: Int64;
begin
  Count := AtomicFetchAndAdd(TimerFiredCount, 0);
  DebugBeginMessage;
  DebugWriteTag('selftest');
  DebugWrite('timers: the call ran ');
  DebugWriteSignedDecimal(Count);
  DebugWrite(' times by ');
  WriteMicrosecondsSince(SetTime, ClockNanoseconds);
  DebugWrite('; the timer due at ');
  WriteMicrosecondsSince(SetTime, Timer.DueTime);
  DebugWrite(' on processor ');
  DebugWriteSignedDecimal(ProcessorIndexOf(Timer.Processor));
  if Timer.IsSet then
    DebugWrite(' (still set)');
  DebugWrite(', cancelled one due at ');
  WriteMicrosecondsSince(SetTime, CancelledTimer.DueTime);
  DebugWrite(' on processor ');
  DebugWriteSignedDecimal(ProcessorIndexOf(CancelledTimer.Processor));
  if CancelledTimer.IsSet then
    DebugWrite(' (still set)');
  DebugWriteLine('');
  Run := 0;
  while (Run < Count) and (Run < RecordedTimerRuns) do
  begin
    DebugWrite('  run ');
    DebugWriteSignedDecimal(Run + 1);
    DebugWrite(' at ');
    WriteMicrosecondsSince(SetTime, TimerRunTimes[Run]);
    DebugWrite(' on processor ');
    DebugWriteDecimal(TimerRunProcessors[Run]);
    DebugWriteLine('');
    Inc(Run);
  end;
  DebugEndMessage;
end;

{ A timer runs its call once, not before its time; a cancelled timer
  does not run it. }
procedure TestTimers;
const
  DelayMilliseconds = 50;
  LateTimerWaitMilliseconds = 5000;
var
  Timer: TTimer;
  CancelledTimer: TTimer;
  Call: TDeferredCall;
  SetTime: QWord;
  FiredCount: Int64;
begin
  TimerFiredCount := 0;
  InitializeTimer(Timer);
  InitializeTimer(CancelledTimer);
  InitializeDeferredCall(Call, @NoteTimerFired, nil);
  SetTime := ClockNanoseconds;
  SetTimer(CancelledTimer, DelayMilliseconds div 2, Call);
  SetTimer(Timer, DelayMilliseconds, Call);
  Check(CancelTimer(CancelledTimer), 'a set timer could not be cancelled');
  Check(not CancelTimer(CancelledTimer), 'a cancelled timer was still set');
  SleepMilliseconds(DelayMilliseconds * 4);
  FiredCount := AtomicFetchAndAdd(TimerFiredCount, 0);
  if FiredCount <> 1 then
  begin
    WriteTimerRuns(SetTime, Timer, CancelledTimer);
    { Late or lost: a while longer tells which (the test fails all the
      same). }
    if FiredCount = 0 then
    begin
      SleepMilliseconds(LateTimerWaitMilliseconds);
      WriteTimerRuns(SetTime, Timer, CancelledTimer);
    end;
  end;
  Check(FiredCount = 1, 'a timer did not run its call exactly once');
  Check(TimerFiredTime - SetTime >= DelayMilliseconds * NanosecondsPerMillisecond,
    'a timer ran its call early');
  Check(not CancelTimer(Timer), 'an expired timer was still set');
  { The call lives on this stack: no processor may still be in it. }
  CancelDeferredCall(Call);
  ReportPassed('timers');
end;

{ --- Processor affinity ------------------------------------------------ }

const
  { A sighting packs the pin generation above the processor index. }
  SightingGenerationShift = 16;
  SightingProcessorMask = (PtrUInt(1) shl SightingGenerationShift) - 1;
  PinnedMoveTimeoutMilliseconds = 5000;

var
  PinnedWanted: Int64;
  PinnedGeneration: Int64;
  PinnedSighting: PtrUInt;
  PinnedMisplaced: Int64;
  PinnedChecks: Int64;
  PinnedStop: Int64;
  PinnedFinished: TEvent;

{ Keeps checking that it runs where it is pinned (PinnedWanted, -1 while
  the pin changes), giving the scheduler chances to move it, and reports
  where it was last seen (PinnedSighting) with the pin generation it saw
  then.

  The pin and the processor are read with thread switches held off: a
  thread that read the old pin and was then moved by the new one must
  not compare the two, since the move was right. }
procedure PinnedThreadMain(Context: Pointer);
var
  PreviousLevel: TPriorityLevel;
  Generation: Int64;
  Wanted: Int64;
  Processor: LongWord;
begin
  while PinnedStop = 0 do
  begin
    PreviousLevel := RaisePriorityLevel(DispatchLevel);
    Generation := PinnedGeneration;
    Wanted := PinnedWanted;
    Processor := CurrentProcessorIndex;
    LowerPriorityLevel(PreviousLevel);

    AtomicStore(PinnedSighting, (PtrUInt(Generation) shl SightingGenerationShift) or PtrUInt(Processor));
    if Wanted >= 0 then
    begin
      if Int64(Processor) <> Wanted then
        AtomicIncrement(PinnedMisplaced);
      AtomicIncrement(PinnedChecks);
    end;
    if (PinnedChecks and 63) = 0 then
      YieldExecution;
  end;
  SignalEvent(PinnedFinished);
end;

{ Pins the thread to Processor and waits until it has been seen there
  under the new pin; from then on it may run nowhere else. The move is
  asynchronous (the thread's processor gives it away at its next
  dispatch), so the wait has no fixed length. }
function PinThreadAndWaitForMove(Thread: PThread; Processor: LongWord): Boolean;
var
  Generation: Int64;
  Expected: PtrUInt;
  Deadline: QWord;
begin
  PinnedWanted := -1;
  SetThreadAffinity(@Thread^.ControlBlock, QWord(1) shl Processor);
  Generation := AtomicIncrement(PinnedGeneration);
  Expected := (PtrUInt(Generation) shl SightingGenerationShift) or PtrUInt(Processor);
  Deadline := DeadlineAfterMilliseconds(PinnedMoveTimeoutMilliseconds);
  while AtomicLoad(PinnedSighting) <> Expected do
  begin
    if ClockNanoseconds >= Deadline then
      Exit(False);
    SleepMilliseconds(1);
  end;
  PinnedWanted := Processor;
  Result := True;
end;

{ Pins a busy thread to the last processor, then moves it to the first
  while it runs; it must never be seen anywhere else. }
procedure TestAffinity;
const
  CheckMilliseconds = 100;
var
  Thread: PThread;
begin
  if OnlineProcessorCount < 2 then
  begin
    ReportPassed('processor affinity (one processor: nothing to check)');
    Exit;
  end;
  PinnedWanted := -1;
  PinnedGeneration := 0;
  PinnedSighting := SightingProcessorMask;
  PinnedMisplaced := 0;
  PinnedChecks := 0;
  PinnedStop := 0;
  InitializeEvent(PinnedFinished, EventKindNotification, False);
  Thread := CreateSystemThread(@PinnedThreadMain, nil, DefaultThreadPriority, 'Pinned', True);
  Check(Thread <> nil, 'could not create the pinned thread');

  Check(PinThreadAndWaitForMove(Thread, ProcessorTotal - 1),
    'a pinned thread did not move to the last processor');
  SleepMilliseconds(CheckMilliseconds);
  Check(PinThreadAndWaitForMove(Thread, 0),
    'a pinned thread did not move to the first processor');
  SleepMilliseconds(CheckMilliseconds);

  PinnedStop := 1;
  WaitForEvent(PinnedFinished);
  DereferenceObject(Thread);
  Check(PinnedChecks > 0, 'the pinned thread never ran');
  Check(PinnedMisplaced = 0, 'a pinned thread ran on another processor');
  ReportPassed('processor affinity');
end;

procedure RunEarlyKernelSelfTests;
begin
  TestKernelHeap;
end;

procedure RunKernelSelfTests;
begin
  TestEventPingPong;
  TestSleep;
  TestPreemption;
  TestMutualExclusion;
  TestThreadExitAndCleanup;
  TestUserCopyFault;
  TestTimers;
  TestAffinity;
end;

end.
