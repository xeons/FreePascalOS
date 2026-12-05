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
  schedtest - checks the scheduler's fairness and its synchronization

  schedtest [--stress-only]

  Run by coretest. With the process held to one processor:

    * interactive latency: a thread computing without pause and this
      thread, of the same priority, waiting again and again for a timer
      a few milliseconds off: the wake boost lets it in at once, not
      after the busy thread's 20 ms time slice;
    * starvation: a thread one priority below the busy one does not run
      at first, but within some seconds (the starvation boost, after
      about 4 s ready) it does;
    * priority inheritance: a thread two priorities down holds a user
      lock (Sys.Locks, whose word names its holder) while one a
      priority down computes without pause; when this thread asks for
      the lock, the holder runs at this thread's priority, past the
      busy one, and hands the lock over at once - not after the
      starvation boost seconds later.

  Then another process's threads described and changed from here (their
  service level, a round robin policy), context switches counted, and
  the processors' clock control described and its range held and let go.

  Then, on every processor (the stress run, alone with --stress-only):
  threads in a ring each wait for their semaphore and release the
  next's, many rounds over, together with pairs ping-ponging an event,
  so wake-ups cross processors all the time; every hand-over must
  arrive and the counts must add up. And a user lock contended by
  threads that wait for ever and threads whose waits time out after a
  millisecond, so hand-overs race waits ending: the lock must stay
  exclusive and the counts add up.

  Prints a line per check and "schedtest: N of M checks passed"; the exit
  status is 1 if any failed.
}
program SchedTest;

{$mode objfpc}

uses
  Abi.SystemCalls,
  SysUtils,
  Sys.Kernel,
  Sys.Locks,
  Sys.Objects,
  Sys.SchedulingGroups,
  Sys.Processors,
  Sys.Processes,
  Sys.Streams,
  Sys.Threads,
  Sys.Time;

const
  LatencyRounds = 30;
  LatencyTimerMilliseconds = 3;
  { Well under the busy thread's time slice (20 ms). }
  LatencyLimitNanoseconds = 5 * 1000 * 1000;
  { Starvation boost after about 4 s ready; it must not come long
    before, and must have come well after. }
  StarvationQuietMilliseconds = 2000;
  StarvationWaitMilliseconds = 9000;

  RingThreadCount = 12;
  RingRounds = 1000;
  PingPongPairs = 3;
  PingPongRounds = 5000;
  StressWaitMilliseconds = 120000;

var
  Failures: Integer = 0;
  Checks: Integer = 0;

procedure Check(const Name: string; Passed: Boolean);
begin
  Inc(Checks);
  if Passed then
    WriteString(StandardOutput, Format('schedtest: pass: %s'#10, [Name]))
  else
  begin
    WriteString(StandardOutput, Format('schedtest: FAIL: %s'#10, [Name]));
    Inc(Failures);
  end;
  FlushStream(StandardOutput);
end;

procedure Note(const Text: string);
begin
  WriteString(StandardOutput, 'schedtest: ' + Text + #10);
  FlushStream(StandardOutput);
end;

function UptimeNanoseconds: QWord;
begin
  Result := QWord(KernelGetTime(TimeUptimeNanoseconds));
end;

function LowerCurrentThreadPriority(Offset: LongInt): Boolean;
begin
  Result := ThreadSetPriority(TThreadID(CurrentThreadHandle), Offset);
end;

{ --- One processor: latency and starvation --- }

var
  StopBusy: LongInt = 0;
  BusySpins: QWord = 0;
  LowLowered: LongInt = 0;
  LowSpins: QWord = 0;

function BusyMain(Argument: Pointer): LongInt;
begin
  while InterlockedCompareExchange(StopBusy, 0, 0) = 0 do
    Inc(BusySpins);
  Result := 0;
end;

function LowMain(Argument: Pointer): LongInt;
begin
  LowerCurrentThreadPriority(-1);
  InterlockedExchange(LowLowered, 1);
  while InterlockedCompareExchange(StopBusy, 0, 0) = 0 do
    Inc(LowSpins);
  Result := 0;
end;

function ReadLowSpins: QWord;
begin
  ReadBarrier;
  Result := LowSpins;
end;

procedure TestInteractiveLatency;
var
  Timer: Int64;
  Round: Integer;
  Started: QWord;
  Latency: Int64;
  Slow: Integer;
  Worst: Int64;
begin
  Timer := CreateTimer(False);
  Slow := 0;
  Worst := 0;
  for Round := 1 to LatencyRounds do
  begin
    Started := UptimeNanoseconds;
    SetTimer(Timer, LatencyTimerMilliseconds, 0);
    if WaitForHandle(Timer, 5000) <> ErrorNone then
    begin
      Inc(Slow);
      Continue;
    end;
    Latency := Int64(UptimeNanoseconds - Started) - Int64(LatencyTimerMilliseconds) * 1000 * 1000;
    if Latency > Worst then
      Worst := Latency;
    if Latency > LatencyLimitNanoseconds then
      Inc(Slow);
  end;
  CloseHandle(Timer);
  Note(Format('interactive wakes: %d of %d late, the worst %d us after due', [Slow, LatencyRounds,
    Worst div 1000]));
  Check('an interactive thread runs at once beside a busy one', Slow <= LatencyRounds div 4);
end;

procedure TestStarvation;
var
  Low: Int64;
  Waited: Integer;
  QuietSpins: QWord;
  ExitCode: LongInt;
begin
  Low := CreateThread(@LowMain, nil);
  Check('the low priority thread started', Low >= 0);
  Waited := 0;
  while (InterlockedCompareExchange(LowLowered, 0, 0) = 0) and (Waited < 10000) do
  begin
    SleepMilliseconds(10);
    Inc(Waited, 10);
  end;
  Check('the low priority thread lowered its priority', LowLowered = 1);
  SleepMilliseconds(100);
  QuietSpins := ReadLowSpins;
  SleepMilliseconds(StarvationQuietMilliseconds);
  Check('a lower priority thread waits while a busy one runs', ReadLowSpins = QuietSpins);
  Waited := StarvationQuietMilliseconds;
  while (ReadLowSpins = QuietSpins) and (Waited < StarvationWaitMilliseconds) do
  begin
    SleepMilliseconds(100);
    Inc(Waited, 100);
  end;
  Note(Format('the starved thread ran after about %d ms', [Waited + 100]));
  Check('a starved thread runs at last (starvation boost)', ReadLowSpins <> QuietSpins);
  InterlockedExchange(StopBusy, 1);
  if Low >= 0 then
  begin
    WaitForThread(Low, 10000, ExitCode);
    CloseThreadHandle(Low);
  end;
end;

procedure TestOnOneProcessor;
var
  Busy: Int64;
  ExitCode: LongInt;
begin
  Check('held to one processor', KernelSetAffinity(0, 1) >= 0);
  StopBusy := 0;
  Busy := CreateThread(@BusyMain, nil);
  Check('the busy thread started', Busy >= 0);
  SleepMilliseconds(50);
  TestInteractiveLatency;
  TestStarvation;
  InterlockedExchange(StopBusy, 1);
  if Busy >= 0 then
  begin
    WaitForThread(Busy, 10000, ExitCode);
    CloseThreadHandle(Busy);
  end;
  KernelSetAffinity(0, High(QWord));
end;

{ --- One processor: priority inheritance through a user lock --- }

var
  InheritLock: TLock;
  HolderReady: LongInt = 0;
  ReleaseRequested: LongInt = 0;
  HolderWord: LongInt = 0;
  HolderId: QWord = 0;
  StopMiddle: LongInt = 0;
  MiddleLowered: LongInt = 0;

{ Two priorities down: takes the lock, then keeps it until asked to give
  it up - which it can only see if it runs. }
function HolderMain(Argument: Pointer): LongInt;
begin
  LowerCurrentThreadPriority(-2);
  AcquireLock(InheritLock);
  HolderId := GetCurrentThreadId;
  HolderWord := InheritLock.State;
  InterlockedExchange(HolderReady, 1);
  while InterlockedCompareExchange(ReleaseRequested, 0, 0) = 0 do
    ;
  ReleaseLock(InheritLock);
  Result := 0;
end;

{ One priority down: computes without pause, above the holder. }
function MiddleMain(Argument: Pointer): LongInt;
begin
  LowerCurrentThreadPriority(-1);
  InterlockedExchange(MiddleLowered, 1);
  while InterlockedCompareExchange(StopMiddle, 0, 0) = 0 do
    ;
  Result := 0;
end;

procedure TestPriorityInheritance;
var
  Holder, Middle: Int64;
  Waited: Integer;
  Started: QWord;
  WaitedMilliseconds: QWord;
  ExitCode: LongInt;
begin
  Check('held to one processor for priority inheritance', KernelSetAffinity(0, 1) >= 0);
  InitializeLock(InheritLock);
  Holder := CreateThread(@HolderMain, nil);
  Check('the lock holder started', Holder >= 0);
  Waited := 0;
  while (InterlockedCompareExchange(HolderReady, 0, 0) = 0) and (Waited < 10000) do
  begin
    SleepMilliseconds(10);
    Inc(Waited, 10);
  end;
  Check('the holder took the lock', HolderReady = 1);
  Check('the lock word names its holder', (HolderWord and AddressLockOwnerMask) = LongInt(HolderId and AddressLockOwnerMask));
  Middle := CreateThread(@MiddleMain, nil);
  Check('the busy middle thread started', Middle >= 0);
  Waited := 0;
  while (InterlockedCompareExchange(MiddleLowered, 0, 0) = 0) and (Waited < 10000) do
  begin
    SleepMilliseconds(10);
    Inc(Waited, 10);
  end;
  SleepMilliseconds(100);
  { The holder cannot run now; only inheritance lets it. }
  InterlockedExchange(ReleaseRequested, 1);
  Started := UptimeNanoseconds;
  AcquireLock(InheritLock);
  WaitedMilliseconds := (UptimeNanoseconds - Started) div 1000000;
  Note(Format('a lock held below a busy thread was handed over after %d ms', [WaitedMilliseconds]));
  Check('a low-priority holder of a user lock runs past a busy thread (priority inheritance)',
    WaitedMilliseconds < 1000);
  Check('the lock word names its new holder',
    (InheritLock.State and AddressLockOwnerMask) = LongInt(GetCurrentThreadId and AddressLockOwnerMask));
  ReleaseLock(InheritLock);
  Check('a released lock is free', InheritLock.State = 0);
  InterlockedExchange(StopMiddle, 1);
  if Middle >= 0 then
  begin
    WaitForThread(Middle, 10000, ExitCode);
    CloseThreadHandle(Middle);
  end;
  if Holder >= 0 then
  begin
    WaitForThread(Holder, 10000, ExitCode);
    CloseThreadHandle(Holder);
  end;
  KernelSetAffinity(0, High(QWord));
end;

{ --- Quality of service (CallSetThreadQos) --- }

var
  ChildQos: Int64 = -1;
  ChildQosAfter: Int64 = -1;
  ChildMayGo: LongInt = 0;

function QosChildMain(Argument: Pointer): LongInt;
begin
  ChildQos := GetThreadQos;
  while InterlockedCompareExchange(ChildMayGo, 0, 0) = 0 do
    SleepMilliseconds(1);
  ChildQosAfter := GetThreadQos;
  Result := 0;
end;

procedure TestQualityOfService;
var
  Child: Int64;
  ExitCode: LongInt;
begin
  Check('a thread starts at the default service level', GetThreadQos = ThreadQosDefault);
  Check('a thread sets its service level', SetThreadQos(ThreadQosBackground) = 0);
  Check('the level reads back', GetThreadQos = ThreadQosBackground);
  Child := CreateThread(@QosChildMain, nil);
  SleepMilliseconds(20);
  Check('a new thread takes its creator''s level', ChildQos = ThreadQosBackground);
  Check('every thread of the process at once', SetThreadQos(ThreadQosUtility, EveryThreadHandle) = 0);
  InterlockedExchange(ChildMayGo, 1);
  if Child >= 0 then
  begin
    WaitForThread(Child, 10000, ExitCode);
    CloseThreadHandle(Child);
  end;
  Check('the other thread got it too', ChildQosAfter = ThreadQosUtility);
  Check('an unknown level is refused', SetThreadQos(17) = -ErrorInvalidArgument);
  Check('back to the default', SetThreadQos(ThreadQosDefault) = 0);
end;

{ --- Real-time policies --- }

var
  RealTimeStop: LongInt = 0;
  RealTimeSpins: QWord = 0;
  RealTimeSetResult: Int64 = -1;
  DeadlineSetResult: Int64 = -1;
  DeadlineThreadId: QWord = 0;

{ First in first out at 20, spinning: only the real-time safety net
  lets anything else of its processor run. }
function FifoSpinnerMain(Argument: Pointer): LongInt;
begin
  RealTimeSetResult := SetThreadScheduling(SchedulingPolicyFirstInFirstOut, 20);
  while InterlockedCompareExchange(RealTimeStop, 0, 0) = 0 do
    Inc(RealTimeSpins);
  Result := 0;
end;

{ 2 ms of every 10 ms, spinning. }
function DeadlineSpinnerMain(Argument: Pointer): LongInt;
begin
  DeadlineThreadId := GetCurrentThreadId;
  DeadlineSetResult := SetThreadScheduling(SchedulingPolicyDeadline, 0, 2000000, 10000000, 10000000);
  while InterlockedCompareExchange(RealTimeStop, 0, 0) = 0 do
    ;
  SetThreadScheduling(SchedulingPolicyNormal, 0);
  Result := 0;
end;

function ThreadNanoseconds(Id: QWord): QWord;
var
  Threads: TThreadDetailsList;
  Index: Integer;
begin
  Result := 0;
  if ListThreads(0, Threads) < 0 then
    Exit;
  for Index := 0 to High(Threads) do
    if Threads[Index].ThreadId = Id then
      Result := Threads[Index].ProcessorNanoseconds;
end;

procedure TestRealTimePolicies;
var
  Spinner: Int64;
  ExitCode: LongInt;
  Started: QWord;
  Round: Integer;
  Scheduling: TAbiThreadScheduling;
  Before, After: QWord;
begin
  Check('the deadline policy refuses a runtime longer than its period',
    SetThreadScheduling(SchedulingPolicyDeadline, 0, 20000000, 10000000, 10000000) = -ErrorInvalidArgument);
  Check('a real-time priority outside 16-30 is refused',
    SetThreadScheduling(SchedulingPolicyFirstInFirstOut, 31) = -ErrorInvalidArgument);
  Check('round robin at 18', SetThreadScheduling(SchedulingPolicyRoundRobin, 18) = 0);
  Check('the policy reads back', (GetThreadScheduling(Scheduling) = 0) and
    (Scheduling.Policy = SchedulingPolicyRoundRobin) and (Scheduling.Priority = 18));
  Check('back to the normal policy', SetThreadScheduling(SchedulingPolicyNormal, 0) = 0);

  { The safety net, on one processor: a spinning first-in-first-out
    thread cannot keep this (ordinary) thread off it for ever. }
  Check('held to one processor for the real-time tests', KernelSetAffinity(0, 1) >= 0);
  RealTimeStop := 0;
  Started := UptimeNanoseconds;
  Spinner := CreateThread(@FifoSpinnerMain, nil);
  for Round := 1 to 3 do
    SleepMilliseconds(10);
  { The spinner takes the processor from the first sleep on; this
    thread comes back when the real-time share of the second is used. }
  Note(Format('three 10 ms sleeps beside a spinning real-time thread took %d ms',
    [(UptimeNanoseconds - Started) div 1000000]));
  Check('the spinner took first in first out', RealTimeSetResult = 0);
  Check('an ordinary thread runs beside a spinning real-time one (the safety net)',
    UptimeNanoseconds - Started < QWord(5000) * 1000000);
  Check('the real-time thread did keep it off for most of a second',
    UptimeNanoseconds - Started > QWord(500) * 1000000);
  InterlockedExchange(RealTimeStop, 1);
  if Spinner >= 0 then
  begin
    WaitForThread(Spinner, 10000, ExitCode);
    CloseThreadHandle(Spinner);
  end;

  { The deadline policy: 2 ms of every 10 ms, so about 200 ms of each
    second however hard it spins. }
  RealTimeStop := 0;
  DeadlineThreadId := 0;
  Spinner := CreateThread(@DeadlineSpinnerMain, nil);
  SleepMilliseconds(100);
  Before := ThreadNanoseconds(DeadlineThreadId);
  SleepMilliseconds(1000);
  After := ThreadNanoseconds(DeadlineThreadId);
  InterlockedExchange(RealTimeStop, 1);
  if Spinner >= 0 then
  begin
    WaitForThread(Spinner, 10000, ExitCode);
    CloseThreadHandle(Spinner);
  end;
  Note(Format('a 2 ms / 10 ms deadline thread ran %d ms of a second', [(After - Before) div 1000000]));
  Check('the deadline thread was admitted', DeadlineSetResult = 0);
  Check('a deadline thread takes about its share (2 ms of 10)',
    (After - Before >= QWord(120) * 1000000) and (After - Before <= QWord(320) * 1000000));
  KernelSetAffinity(0, High(QWord));
end;

{ --- Timer slack --- }

{ The average lateness of 1 ms sleeps, in microseconds, at Qos. }
function SleepLateness(Qos: LongWord): Int64;
const
  Rounds = 20;
var
  Round: Integer;
  Started: QWord;
  Total: Int64;
begin
  SetThreadQos(Qos);
  Total := 0;
  for Round := 1 to Rounds do
  begin
    Started := UptimeNanoseconds;
    SleepMilliseconds(1);
    Total := Total + Int64(UptimeNanoseconds - Started) - 1000000;
  end;
  SetThreadQos(ThreadQosDefault);
  Result := Total div Rounds div 1000;
end;

procedure TestTimerSlack;
var
  Exact, Batched: Int64;
begin
  Exact := SleepLateness(ThreadQosInteractive);
  Batched := SleepLateness(ThreadQosBackground);
  Note(Format('1 ms sleeps end on average %d us late interactive, %d us late in the background', [Exact, Batched]));
  Check('an interactive thread''s sleeps end on time (no slack)', Exact < 2000);
  Check('a background thread''s sleeps may wait to end with others (10 ms of slack)',
    (Batched > Exact) and (Batched <= 12000));
end;

{ --- Group processor caps --- }

{ schedtest --spin: waits a moment (to be put in a group), spins for a
  second and exits with the share of one processor it got, in percent. }
function SpinAndReport: LongInt;
var
  Started, Before, After: QWord;
  Me: QWord;
begin
  SleepMilliseconds(100);
  Me := GetCurrentThreadId;
  Before := ThreadNanoseconds(Me);
  Started := UptimeNanoseconds;
  while UptimeNanoseconds - Started < QWord(1000) * 1000000 do
    ;
  After := ThreadNanoseconds(Me);
  Result := LongInt((After - Before) * 100 div (UptimeNanoseconds - Started));
end;

procedure TestGroupCap;
var
  Id: Int64;
  Arguments: array[0..2] of PChar;
  Options: TProcessOptions;
  Child: Int64;
  Percent: LongInt;
  Groups: TSchedulingGroupArray;
  Index: Integer;
  Throttles: QWord;
begin
  Id := FindSchedulingGroup('schedtest.capped');
  if Id = 0 then
    Id := CreateSchedulingGroup('schedtest.capped');
  Check('a named scheduling group is made', Id > 0);
  Check('an invalid cap is refused', SetSchedulingGroupLimits(LongWord(Id), 100, 1, 1000) = -ErrorInvalidArgument);
  Check('its cap is set (20 ms of every 100 ms)',
    SetSchedulingGroupLimits(LongWord(Id), 100, 20 * 1000000, 100 * 1000000) = 0);
  Arguments[0] := '/bin/schedtest';
  Arguments[1] := '--spin';
  Arguments[2] := nil;
  DefaultProcessOptions(Options);
  Child := StartProgram(Arguments[0], @Arguments[0], Options);
  Check('the spinning child started', Child >= 0);
  if Child < 0 then
    Exit;
  Check('the child is put in the group', MoveToSchedulingGroup(QWord(ProcessIdOf(Child)), LongWord(Id)) = 0);
  Percent := WaitForProgram(Child);
  Note(Format('a spinning process capped at 20 ms of every 100 ms got %d %% of a processor', [Percent]));
  Check('a capped group gets about its cap', (Percent >= 10) and (Percent <= 30));
  Throttles := 0;
  Groups := ListSchedulingGroups;
  for Index := 0 to High(Groups) do
    if Groups[Index].Id = LongWord(Id) then
      Throttles := Groups[Index].ThrottleCount;
  Check('the group was throttled, as the list says', Throttles > 0);
  Check('an empty group is removed', DeleteSchedulingGroup(LongWord(Id)) = 0);
end;

{ --- Another process's threads, switches, the clocks' control --- }

function FindThread(const Threads: TThreadSchedulingList; Id: QWord; out Thread: TAbiThreadSchedulingDetails):
  Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(Threads) do
    if Threads[Index].ThreadId = Id then
    begin
      Thread := Threads[Index];
      Exit(True);
    end;
  Thread := Default(TAbiThreadSchedulingDetails);
  Result := False;
end;

procedure TestSchedulingDetails;
var
  Arguments: array[0..2] of PChar;
  Options: TProcessOptions;
  Child: Int64;
  ChildId: QWord;
  Threads: TThreadSchedulingList;
  Thread: TAbiThreadSchedulingDetails;
  Mine: TThreadSchedulingList;
  Control: TAbiPerformanceControl;
  Performances: TProcessorPerformanceArray;
  Round: Integer;
begin
  { This thread waits a few times: voluntary switches. }
  for Round := 1 to 5 do
    SleepMilliseconds(2);
  Check('this process''s threads are listed', ListThreadScheduling(0, Mine) = 0);
  Check('this thread waited: voluntary switches counted',
    FindThread(Mine, GetCurrentThreadId, Thread) and (Thread.VoluntarySwitches >= 5));
  Check('its user and kernel time add up', Thread.UserNanoseconds + Thread.KernelNanoseconds =
    Thread.ProcessorNanoseconds);
  Arguments[0] := '/bin/schedtest';
  Arguments[1] := '--spin';
  Arguments[2] := nil;
  DefaultProcessOptions(Options);
  Child := StartProgram(Arguments[0], @Arguments[0], Options);
  Check('a spinning child started', Child >= 0);
  if Child < 0 then
    Exit;
  ChildId := QWord(ProcessIdOf(Child));
  SleepMilliseconds(50);
  Check('another process''s threads are listed', (ListThreadScheduling(ChildId, Threads) = 0) and
    (Length(Threads) >= 1));
  if Length(Threads) > 0 then
  begin
    Thread := Threads[0];
    Check('it runs the normal policy at the default level',
      (Thread.Policy = SchedulingPolicyNormal) and (Thread.Qos = ThreadQosDefault));
    Check('its quality of service is set from here',
      SetProcessThreadQos(ChildId, AllThreadsOfProcess, ThreadQosUtility) = 0);
    ListThreadScheduling(ChildId, Threads);
    Check('the level reads back', FindThread(Threads, Thread.ThreadId, Thread) and (Thread.Qos = ThreadQosUtility));
    Check('a thread it does not have is not found',
      SetProcessThreadQos(ChildId, QWord($7FFFFFFF), ThreadQosDefault) = -ErrorNotFound);
    Check('a thread of it gets round robin at 20',
      SetProcessThreadScheduling(ChildId, Thread.ThreadId, SchedulingPolicyRoundRobin, 20) = 0);
    ListThreadScheduling(ChildId, Threads);
    Check('the policy and priority read back', FindThread(Threads, Thread.ThreadId, Thread) and
      (Thread.Policy = SchedulingPolicyRoundRobin) and (Thread.BasePriority = 20));
    Check('and back to normal',
      SetProcessThreadScheduling(ChildId, Thread.ThreadId, SchedulingPolicyNormal, 0) = 0);
    SleepMilliseconds(100);
    ListThreadScheduling(ChildId, Threads);
    Check('a busy thread is switched away from too', FindThread(Threads, Thread.ThreadId, Thread) and
      (Thread.VoluntarySwitches + Thread.InvoluntarySwitches > 0));
  end;
  WaitForProgram(Child);
  Check('a process gone is not found', ListThreadScheduling(ChildId, Threads) = -ErrorNotFound);
  Check('the clocks'' control is described', GetPerformanceControl(Control) and (Control.Driver[0] <> #0));
  Performances := GetProcessorPerformances;
  Check('every processor has a clock request', Length(Performances) = Length(GetProcessorTopology));
  Check('a range upside down is refused', SetPerformanceLimits(768, 256) = -ErrorInvalidArgument);
  Check('the speed is held in a range', SetPerformanceLimits(0, 768) = 0);
  Check('the range reads back', GetPerformanceControl(Control) and (Control.MaximumLevel = 768) and
    ((Control.Flags and PerformanceControlLimited) <> 0));
  Check('the whole range again', SetPerformanceLimits(0, PerformanceLevelScale) = 0);
end;

{ --- Isolated processors (schedtest --isolation, booted with isolcpus=) --- }

var
  IsolationStop: LongInt = 0;

function IsolationSpinner(Argument: Pointer): LongInt;
begin
  while InterlockedCompareExchange(IsolationStop, 0, 0) = 0 do
    ;
  Result := 0;
end;

{ The processor every thread of this process but the caller last ran
  on, as a mask. }
procedure NoteWhereThreadsRan(var Ran: TProcessorMask);
var
  Threads: TThreadDetailsList;
  Index: Integer;
begin
  if ListThreads(0, Threads) < 0 then
    Exit;
  for Index := 0 to High(Threads) do
    if Threads[Index].ThreadId <> GetCurrentThreadId then
      IncludeInMask(Ran, Threads[Index].LastProcessor);
end;

procedure TestIsolation;
var
  Topology: TProcessorTopologyArray;
  Isolated: Integer;
  Index, Round: Integer;
  Spinners: array[0..7] of Int64;
  Ran, Pinned: TProcessorMask;
  ExitCode: LongInt;
begin
  Topology := GetProcessorTopology;
  Isolated := -1;
  for Index := 0 to High(Topology) do
    if Topology[Index].Isolated <> 0 then
      Isolated := Index;
  if Isolated < 0 then
  begin
    Note('no isolated processor (boot with isolcpus=): nothing to check');
    Exit;
  end;
  { Twice as many busy threads as processors, the default affinity: none
    may run on the isolated processor. }
  ClearProcessorMask(Ran);
  IsolationStop := 0;
  for Index := 0 to High(Spinners) do
    Spinners[Index] := CreateThread(@IsolationSpinner, nil);
  for Round := 1 to 10 do
  begin
    SleepMilliseconds(50);
    NoteWhereThreadsRan(Ran);
  end;
  InterlockedExchange(IsolationStop, 1);
  for Index := 0 to High(Spinners) do
    if Spinners[Index] >= 0 then
    begin
      WaitForThread(Spinners[Index], 10000, ExitCode);
      CloseThreadHandle(Spinners[Index]);
    end;
  Check(Format('no ordinary thread ran on isolated processor %d', [Isolated]), not MaskHas(Ran, Isolated));
  { Named by the affinity, it runs there. }
  ClearProcessorMask(Pinned);
  IncludeInMask(Pinned, Isolated);
  Check('a process may name the isolated processor', SetProcessAffinity(0, Pinned) = 0);
  ClearProcessorMask(Ran);
  IsolationStop := 0;
  Spinners[0] := CreateThread(@IsolationSpinner, nil);
  SleepMilliseconds(100);
  NoteWhereThreadsRan(Ran);
  InterlockedExchange(IsolationStop, 1);
  if Spinners[0] >= 0 then
  begin
    WaitForThread(Spinners[0], 10000, ExitCode);
    CloseThreadHandle(Spinners[0]);
  end;
  Check('a thread whose affinity names it runs on the isolated processor', MaskHas(Ran, Isolated));
  KernelSetAffinity(0, High(QWord));
end;

{ --- Taking a processor offline --- }

var
  SleeperDone: LongInt = 0;
  SleeperLate: Int64 = 0;
  OfflineStop: LongInt = 0;

{ Sleeps 500 ms on the processor it was started on (to be taken offline
  meanwhile), noting how late it woke. }
function OfflineSleeper(Argument: Pointer): LongInt;
var
  Started: QWord;
begin
  Started := UptimeNanoseconds;
  SleepMilliseconds(500);
  SleeperLate := Int64(UptimeNanoseconds - Started) div 1000000 - 500;
  InterlockedExchange(SleeperDone, 1);
  Result := 0;
end;

function OfflineSpinner(Argument: Pointer): LongInt;
begin
  while InterlockedCompareExchange(OfflineStop, 0, 0) = 0 do
    ;
  Result := 0;
end;

procedure TestOffline;
var
  Topology: TProcessorTopologyArray;
  Target: Integer;
  Pinned, Ran: TProcessorMask;
  Sleeper: Int64;
  Spinners: array[0..5] of Int64;
  Index, Round, Waited: Integer;
  ExitCode: LongInt;
begin
  Topology := GetProcessorTopology;
  Target := High(Topology);
  if (Target < 2) or (Topology[Target].Isolated <> 0) then
  begin
    Note('too few processors to take one offline: nothing to check');
    Exit;
  end;
  Check('the boot processor stays', SetProcessorOnline(0, False) = -ErrorInvalidArgument);
  { A thread asleep on the processor, its wait begun there. }
  ClearProcessorMask(Pinned);
  IncludeInMask(Pinned, Target);
  SetProcessAffinity(0, Pinned);
  SleeperDone := 0;
  Sleeper := CreateThread(@OfflineSleeper, nil);
  SleepMilliseconds(100);
  KernelSetAffinity(0, High(QWord));
  Check(Format('processor %d is taken offline', [Target]), SetProcessorOnline(Target, False) = 0);
  Topology := GetProcessorTopology;
  Check('the layout says it takes no threads', Topology[Target].Online = 0);
  Waited := 0;
  while (InterlockedCompareExchange(SleeperDone, 0, 0) = 0) and (Waited < 3000) do
  begin
    SleepMilliseconds(10);
    Inc(Waited, 10);
  end;
  Note(Format('a sleep begun on the processor taken offline ended %d ms late', [SleeperLate]));
  Check('a timed wait begun there still ends on time', (SleeperDone = 1) and (SleeperLate < 200));
  if Sleeper >= 0 then
  begin
    WaitForThread(Sleeper, 10000, ExitCode);
    CloseThreadHandle(Sleeper);
  end;
  { Busy threads keep off it. }
  ClearProcessorMask(Ran);
  OfflineStop := 0;
  for Index := 0 to High(Spinners) do
    Spinners[Index] := CreateThread(@OfflineSpinner, nil);
  for Round := 1 to 6 do
  begin
    SleepMilliseconds(50);
    NoteWhereThreadsRan(Ran);
  end;
  InterlockedExchange(OfflineStop, 1);
  for Index := 0 to High(Spinners) do
    if Spinners[Index] >= 0 then
    begin
      WaitForThread(Spinners[Index], 10000, ExitCode);
      CloseThreadHandle(Spinners[Index]);
    end;
  Check('no thread ran on the offline processor', not MaskHas(Ran, Target));
  Check('it comes back', SetProcessorOnline(Target, True) = 0);
  SetProcessAffinity(0, Pinned);
  ClearProcessorMask(Ran);
  OfflineStop := 0;
  Spinners[0] := CreateThread(@OfflineSpinner, nil);
  SleepMilliseconds(100);
  NoteWhereThreadsRan(Ran);
  InterlockedExchange(OfflineStop, 1);
  if Spinners[0] >= 0 then
  begin
    WaitForThread(Spinners[0], 10000, ExitCode);
    CloseThreadHandle(Spinners[0]);
  end;
  Check('back online, it runs threads again', MaskHas(Ran, Target));
  KernelSetAffinity(0, High(QWord));
end;

{ --- Every processor: wake-ups crossing processors --- }

var
  RingSemaphores: array[0..RingThreadCount - 1] of Int64;
  RingPasses: array[0..RingThreadCount - 1] of LongInt;
  RingFailures: LongInt = 0;
  PingEvents: array[0..PingPongPairs * 2 - 1] of Int64;
  PingCounts: array[0..PingPongPairs * 2 - 1] of LongInt;
  PingFailures: LongInt = 0;

{ Waits for its semaphore, then releases the next one's, RingRounds
  times. Thread 0's semaphore starts with one count: the token. }
function RingMain(Argument: Pointer): LongInt;
var
  Index: PtrInt;
  Next: PtrInt;
  Round: Integer;
  Previous: LongInt;
begin
  Index := PtrInt(Argument);
  Next := (Index + 1) mod RingThreadCount;
  for Round := 1 to RingRounds do
  begin
    if WaitForHandle(RingSemaphores[Index], StressWaitMilliseconds) <> ErrorNone then
    begin
      InterlockedIncrement(RingFailures);
      Exit(1);
    end;
    Inc(RingPasses[Index]);
    if ReleaseSemaphore(RingSemaphores[Next], 1, Previous) <> ErrorNone then
      InterlockedIncrement(RingFailures);
  end;
  Result := 0;
end;

{ One side of a pair: waits for its event, signals the other's. The
  even side starts by signaling. }
function PingMain(Argument: Pointer): LongInt;
var
  Index: PtrInt;
  Partner: PtrInt;
  Round: Integer;
begin
  Index := PtrInt(Argument);
  Partner := Index xor 1;
  if (Index and 1) = 0 then
    SetEvent(PingEvents[Partner]);
  for Round := 1 to PingPongRounds do
  begin
    if WaitForHandle(PingEvents[Index], StressWaitMilliseconds) <> ErrorNone then
    begin
      InterlockedIncrement(PingFailures);
      Exit(1);
    end;
    Inc(PingCounts[Index]);
    if not (((Index and 1) = 0) and (Round = PingPongRounds)) then
      SetEvent(PingEvents[Partner]);
  end;
  Result := 0;
end;

{ --- Every processor: a user lock with waits timing out --- }

const
  LockHolderCount = 3;
  TimedWaiterCount = 3;
  LockRounds = 3000;

var
  ContendedLock: TLock;
  InsideLock: LongInt = 0;
  LockOverlaps: LongInt = 0;
  GuardedCount: Int64 = 0;
  TimedSuccesses: LongInt = 0;
  TimedStopped: LongInt = 0;

procedure InsideContendedLock;
var
  Value: Int64;
  Spin: Integer;
begin
  if InterlockedIncrement(InsideLock) <> 1 then
    InterlockedIncrement(LockOverlaps);
  Value := GuardedCount;
  for Spin := 1 to 50 do
    ReadBarrier;
  GuardedCount := Value + 1;
  InterlockedDecrement(InsideLock);
end;

function LockHolderMain(Argument: Pointer): LongInt;
var
  Round: Integer;
begin
  for Round := 1 to LockRounds do
  begin
    AcquireLock(ContendedLock);
    InsideContendedLock;
    ReleaseLock(ContendedLock);
  end;
  Result := 0;
end;

{ Asks the kernel for the lock with a 1 ms (or no) wait, over and over. }
function TimedWaiterMain(Argument: Pointer): LongInt;
var
  Round: Integer;
begin
  Round := 0;
  while InterlockedCompareExchange(TimedStopped, 0, 0) = 0 do
  begin
    Inc(Round);
    if SystemCall(CallLockAddress, QWord(@ContendedLock.State), QWord(Round and 1), 0, 0, 0, 0) = 0 then
    begin
      InsideContendedLock;
      InterlockedIncrement(TimedSuccesses);
      ReleaseLock(ContendedLock);
    end;
  end;
  Result := 0;
end;

procedure TestContendedUserLock;
var
  Holders: array[0..LockHolderCount - 1] of Int64;
  Waiters: array[0..TimedWaiterCount - 1] of Int64;
  Index: Integer;
  ExitCode: LongInt;
  AllEnded: Boolean;
begin
  InitializeLock(ContendedLock);
  for Index := 0 to TimedWaiterCount - 1 do
    Waiters[Index] := CreateThread(@TimedWaiterMain, nil);
  for Index := 0 to LockHolderCount - 1 do
    Holders[Index] := CreateThread(@LockHolderMain, nil);
  AllEnded := True;
  for Index := 0 to LockHolderCount - 1 do
  begin
    if (Holders[Index] < 0) or (WaitForThread(Holders[Index], StressWaitMilliseconds, ExitCode) <> 0) then
      AllEnded := False;
    if Holders[Index] >= 0 then
      CloseThreadHandle(Holders[Index]);
  end;
  InterlockedExchange(TimedStopped, 1);
  for Index := 0 to TimedWaiterCount - 1 do
  begin
    if (Waiters[Index] < 0) or (WaitForThread(Waiters[Index], StressWaitMilliseconds, ExitCode) <> 0) then
      AllEnded := False;
    if Waiters[Index] >= 0 then
      CloseThreadHandle(Waiters[Index]);
  end;
  Note(Format('user lock: %d holds, %d of them after waits that may time out',
    [GuardedCount, TimedSuccesses]));
  Check('user lock stress: every thread ended', AllEnded);
  Check('user lock stress: never held by two threads at once', LockOverlaps = 0);
  Check('user lock stress: the holds add up', GuardedCount = Int64(LockHolderCount) * LockRounds + TimedSuccesses);
  Check('user lock stress: the lock is free at the end', ContendedLock.State = 0);
end;

procedure TestCrossProcessorStress;
var
  Threads: array[0..RingThreadCount + PingPongPairs * 2 - 1] of Int64;
  Index: Integer;
  ExitCode: LongInt;
  AllEnded: Boolean;
  Total: Int64;
  Started: QWord;
begin
  Started := UptimeNanoseconds;
  for Index := 0 to RingThreadCount - 1 do
  begin
    if Index = 0 then
      RingSemaphores[Index] := CreateSemaphore(1, 1)
    else
      RingSemaphores[Index] := CreateSemaphore(0, 1);
    RingPasses[Index] := 0;
  end;
  for Index := 0 to PingPongPairs * 2 - 1 do
  begin
    PingEvents[Index] := CreateEvent(False, False);
    PingCounts[Index] := 0;
  end;
  for Index := 0 to RingThreadCount - 1 do
    Threads[Index] := CreateThread(@RingMain, Pointer(PtrInt(Index)));
  for Index := 0 to PingPongPairs * 2 - 1 do
    Threads[RingThreadCount + Index] := CreateThread(@PingMain, Pointer(PtrInt(Index)));

  AllEnded := True;
  for Index := 0 to High(Threads) do
  begin
    if (Threads[Index] < 0) or (WaitForThread(Threads[Index], StressWaitMilliseconds, ExitCode) <> 0) or
       (ExitCode <> 0) then
      AllEnded := False;
    if Threads[Index] >= 0 then
      CloseThreadHandle(Threads[Index]);
  end;
  Check('stress: every thread ended', AllEnded);
  Check('stress: every ring hand-over arrived', RingFailures = 0);
  Total := 0;
  for Index := 0 to RingThreadCount - 1 do
    Inc(Total, RingPasses[Index]);
  Check('stress: the token went round every time', Total = RingThreadCount * RingRounds);
  Check('stress: the token is back where it started', GetSemaphoreCount(RingSemaphores[0]) = 1);
  Check('stress: every ping was answered', PingFailures = 0);
  Total := 0;
  for Index := 0 to PingPongPairs * 2 - 1 do
    Inc(Total, PingCounts[Index]);
  Check('stress: the pings add up', Total = PingPongPairs * 2 * PingPongRounds);
  for Index := 0 to RingThreadCount - 1 do
    CloseHandle(RingSemaphores[Index]);
  for Index := 0 to PingPongPairs * 2 - 1 do
    CloseHandle(PingEvents[Index]);
  Note(Format('stress: %d hand-overs in %d ms', [RingThreadCount * RingRounds + PingPongPairs * 2 * PingPongRounds,
    (UptimeNanoseconds - Started) div 1000000]));
end;

begin
  if (ParamCount = 1) and (ParamStr(1) = '--spin') then
    Halt(SpinAndReport);
  if (ParamCount = 1) and (ParamStr(1) = '--isolation') then
  begin
    TestIsolation;
    WriteString(StandardOutput, Format('schedtest: %d of %d checks passed'#10, [Checks - Failures, Checks]));
    FlushStream(StandardOutput);
    Halt(Ord(Failures > 0));
  end;
  if not ((ParamCount = 1) and (ParamStr(1) = '--stress-only')) then
  begin
    TestOnOneProcessor;
    TestPriorityInheritance;
    TestQualityOfService;
    TestRealTimePolicies;
    TestTimerSlack;
    TestGroupCap;
    TestSchedulingDetails;
    TestIsolation;
    TestOffline;
  end;
  TestCrossProcessorStress;
  TestContendedUserLock;
  WriteString(StandardOutput, Format('schedtest: %d of %d checks passed'#10, [Checks - Failures, Checks]));
  FlushStream(StandardOutput);
  if Failures > 0 then
    Halt(1);
end.
