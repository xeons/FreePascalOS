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
  Processor time: how long each thread has run, and how long each
  processor has been busy or idle.

  The time is taken at every thread switch: the processor remembers
  since when its running thread runs (RunningSince), and the switch
  charges the time since then to the thread it leaves (RunNanoseconds)
  and to the processor's busy time, or its idle time when it leaves its
  idle thread. So a thread's run time is exact to the clock rather than
  counted in 10 ms ticks: a thread that runs in short bursts between
  ticks is charged what it ran, and one the tick always catches is not
  charged whole ticks it did not use. Reading a time adds the run going
  on now, under the processor's scheduling lock (Kernel.ReadyQueues), so
  a busy thread's time grows smoothly.

  How the run time divides between user mode and the kernel is sampled
  by the clock tick instead (UserTicks, KernelTicks: where the tick
  found the thread), since timing every system call and interrupt would
  cost every one of them something; the exact run time is split in the
  ticks' proportion (SplitRunTime).

  A thread running alone has its tick deferred (dynamic tick,
  Kernel.Clock) and is not sampled for up to a second; the ticks skipped
  are charged afterwards. Then, and only then, its crossings between
  user mode and the kernel are timed (NoteKernelEntryFromUser,
  NoteReturnToUser: system calls, interrupts and exceptions), and the
  skipped ticks are split by those times (ChargeDeferredTicks). One
  sample for the whole span charged a busy loop as kernel time when the
  last clock interrupt before it had found the kernel (the idle loop, a
  program being loaded).
}
unit Kernel.ProcessorTime;

{$mode objfpc}

interface

uses
  Kernel.Threads,
  Kernel.Processors;

type
  TThreadTimes = record
    RunNanoseconds: QWord;
    UserTicks: QWord;
    KernelTicks: QWord;
  end;
  PThreadTimes = ^TThreadTimes;

{ Part of a switch (the processor's scheduling lock held): charges the time since the
  running thread began running on Processor to it and to the processor,
  and times the next run from Now. }
procedure ChargeRunningThreadLocked(Processor: PProcessor; Now: QWord);
{ The processor starts timing its runs (as it starts scheduling). }
procedure StartProcessorTime(Processor: PProcessor; Now: QWord);
{ From the clock interrupt: Ticks found Thread running, in user mode or
  in the kernel. }
procedure ChargeClockTicks(Thread: PThreadControlBlock; Ticks: QWord; InUserMode: Boolean);

{ The tick of Processor (the executing one) is deferred from Now: its
  running thread's crossings are timed from here, in the kernel. }
procedure StartDeferredSplit(Processor: PProcessor; Now: QWord);
{ The running thread crosses into the kernel from user mode, or back.
  Cheap unless the executing processor's tick is deferred. }
procedure NoteKernelEntryFromUser;
procedure NoteReturnToUser;
{ Charges Ticks a deferral of Processor's tick skipped to Thread, split
  between user mode and the kernel as its crossings were timed (the last
  clock interrupt's sample if none were), and times afresh from Now.
  The executing processor, in the kernel, interrupts disabled. }
procedure ChargeDeferredTicks(Processor: PProcessor; Thread: PThreadControlBlock; Ticks, Now: QWord);

{ Thread's times so far, the run going on now included. }
procedure GetThreadTimes(Thread: PThreadControlBlock; out Times: TThreadTimes);
procedure AddThreadTimes(var Total: TThreadTimes; const Times: TThreadTimes);
{ The run time divided between user mode and the kernel as the ticks
  say; all of it counts as the kernel's until a tick has been seen. }
procedure SplitRunTime(const Times: TThreadTimes; out UserNanoseconds, KernelNanoseconds: QWord);

{ How long processor Index has been busy and idle since it started (both
  zero for one that does not run), the run going on now included. }
procedure GetProcessorTimes(Index: LongWord; out BusyNanoseconds, IdleNanoseconds: QWord);

implementation

uses
  Kernel.Arch.Cpu,
  Kernel.PriorityLevel,
  Kernel.Clock,
  Kernel.ReadyQueues,
  Kernel.SchedulingGroups;

{ Time from Since to Now, never negative: the counters of the processors
  run together, but one may read a few cycles behind another. }
function ElapsedSince(Since, Now: QWord): QWord;
begin
  if Now > Since then
    Result := Now - Since
  else
    Result := 0;
end;

procedure ChargeRunningThreadLocked(Processor: PProcessor; Now: QWord);
var
  Elapsed: QWord;
  Thread: PThreadControlBlock;
begin
  Elapsed := ElapsedSince(Processor^.RunningSince, Now);
  Processor^.RunningSince := Now;
  Thread := Processor^.RunningThread;
  Thread^.RunNanoseconds := Thread^.RunNanoseconds + Elapsed;
  ChargeSchedulingGroup(Thread^.SchedulingGroup, Elapsed, Now);
  if Thread = Processor^.IdleThread then
    Processor^.IdleNanoseconds := Processor^.IdleNanoseconds + Elapsed
  else
    Processor^.BusyNanoseconds := Processor^.BusyNanoseconds + Elapsed;
end;

procedure StartProcessorTime(Processor: PProcessor; Now: QWord);
begin
  Processor^.RunningSince := Now;
  Processor^.IdleNanoseconds := 0;
  Processor^.BusyNanoseconds := 0;
end;

procedure ChargeClockTicks(Thread: PThreadControlBlock; Ticks: QWord; InUserMode: Boolean);
begin
  Thread^.RunTicks := Thread^.RunTicks + Ticks;
  if InUserMode then
    Thread^.UserTicks := Thread^.UserTicks + Ticks
  else
    Thread^.KernelTicks := Thread^.KernelTicks + Ticks;
end;

procedure StartDeferredSplit(Processor: PProcessor; Now: QWord);
begin
  Processor^.DeferredSplitMark := Now;
  Processor^.DeferredUserNanoseconds := 0;
  Processor^.DeferredKernelNanoseconds := 0;
  Processor^.DeferredInUserMode := False;
end;

{ Ends the stretch since the mark in the mode it was in. }
procedure CloseDeferredStretch(Processor: PProcessor; Now: QWord);
var
  Stretch: QWord;
begin
  Stretch := ElapsedSince(Processor^.DeferredSplitMark, Now);
  Processor^.DeferredSplitMark := Now;
  if Processor^.DeferredInUserMode then
    Processor^.DeferredUserNanoseconds := Processor^.DeferredUserNanoseconds + Stretch
  else
    Processor^.DeferredKernelNanoseconds := Processor^.DeferredKernelNanoseconds + Stretch;
end;

procedure NoteCrossing(ToUserMode: Boolean);
var
  WereEnabled: Boolean;
  Processor: PProcessor;
begin
  WereEnabled := SaveAndDisableInterrupts;
  Processor := CurrentProcessor;
  if Processor^.TickDeferredUntil <> 0 then
  begin
    { An entry from user mode ends a stretch in user mode, whatever the
      last note said (a thread starts its program without one). }
    Processor^.DeferredInUserMode := not ToUserMode;
    CloseDeferredStretch(Processor, ClockNanoseconds);
    Processor^.DeferredInUserMode := ToUserMode;
  end;
  RestoreInterrupts(WereEnabled);
end;

procedure NoteKernelEntryFromUser;
begin
  NoteCrossing(False);
end;

procedure NoteReturnToUser;
begin
  NoteCrossing(True);
end;

{ Ticks divided as User to Kernel; Fallback when nothing was timed. }
procedure SplitTicks(Ticks, User, Kernel: QWord; Fallback: Boolean; out UserTicks: QWord);
begin
  if User + Kernel = 0 then
  begin
    if Fallback then
      UserTicks := Ticks
    else
      UserTicks := 0;
  end
  else
    UserTicks := (Ticks * User + (User + Kernel) div 2) div (User + Kernel);
  if UserTicks > Ticks then
    UserTicks := Ticks;
end;

procedure ChargeDeferredTicks(Processor: PProcessor; Thread: PThreadControlBlock; Ticks, Now: QWord);
var
  UserTicks: QWord;
begin
  { The executing processor is in the kernel now. }
  CloseDeferredStretch(Processor, Now);
  SplitTicks(Ticks, Processor^.DeferredUserNanoseconds, Processor^.DeferredKernelNanoseconds,
    Processor^.LastTickInUserMode, UserTicks);
  if UserTicks > 0 then
    ChargeClockTicks(Thread, UserTicks, True);
  if Ticks > UserTicks then
    ChargeClockTicks(Thread, Ticks - UserTicks, False);
  StartDeferredSplit(Processor, Now);
end;

procedure GetThreadTimes(Thread: PThreadControlBlock; out Times: TThreadTimes);
var
  PreviousLevel: TPriorityLevel;
  Processor: PProcessor;
  Now: QWord;
  Pending: QWord;
  PendingUser: QWord;
  PendingKernel: QWord;
  PendingUserTicks: QWord;
begin
  { The processor it ran on last charges it when it switches away, and
    knows since when it runs if it still does. }
  Processor := ProcessorByIndex(Thread^.LastProcessorIndex);
  if Processor = nil then
  begin
    Times.RunNanoseconds := Thread^.RunNanoseconds;
    Times.UserTicks := Thread^.UserTicks;
    Times.KernelTicks := Thread^.KernelTicks;
    Exit;
  end;
  PreviousLevel := LockProcessorAtDispatchLevel(Processor);
  Now := ClockNanoseconds;
  Times.RunNanoseconds := Thread^.RunNanoseconds;
  Pending := 0;
  PendingUserTicks := 0;
  if (Thread^.State = ThreadStateRunning) and (Processor^.RunningThread = Thread) then
  begin
    Times.RunNanoseconds := Times.RunNanoseconds + ElapsedSince(Processor^.RunningSince, Now);
    { Running alone with its tick deferred (dynamic tick): the ticks
      not taken yet count as the last clock interrupt found it, as they
      will be charged. }
    if (Processor^.TickDeferredUntil <> 0) and (Processor^.NextTickTime <> NeverDue) and
       (Now >= Processor^.NextTickTime) then
    begin
      Pending := (Now - Processor^.NextTickTime) div NanosecondsPerTick + 1;
      { Split as they will be (ChargeDeferredTicks), the stretch going
        on counted in the mode it is in. }
      PendingUser := Processor^.DeferredUserNanoseconds;
      PendingKernel := Processor^.DeferredKernelNanoseconds;
      if Processor^.DeferredInUserMode then
        PendingUser := PendingUser + ElapsedSince(Processor^.DeferredSplitMark, Now)
      else
        PendingKernel := PendingKernel + ElapsedSince(Processor^.DeferredSplitMark, Now);
      SplitTicks(Pending, PendingUser, PendingKernel, Processor^.LastTickInUserMode, PendingUserTicks);
    end;
  end;
  UnlockProcessorAndLower(Processor, PreviousLevel);
  Times.UserTicks := Thread^.UserTicks;
  Times.KernelTicks := Thread^.KernelTicks;
  Times.UserTicks := Times.UserTicks + PendingUserTicks;
  Times.KernelTicks := Times.KernelTicks + (Pending - PendingUserTicks);
end;

procedure AddThreadTimes(var Total: TThreadTimes; const Times: TThreadTimes);
begin
  Total.RunNanoseconds := Total.RunNanoseconds + Times.RunNanoseconds;
  Total.UserTicks := Total.UserTicks + Times.UserTicks;
  Total.KernelTicks := Total.KernelTicks + Times.KernelTicks;
end;

procedure SplitRunTime(const Times: TThreadTimes; out UserNanoseconds, KernelNanoseconds: QWord);
var
  AllTicks: QWord;
begin
  AllTicks := Times.UserTicks + Times.KernelTicks;
  if AllTicks = 0 then
    UserNanoseconds := 0
  else
    { Whole multiples first, then the rest, so the product cannot
      overflow however long the thread ran. }
    UserNanoseconds := (Times.RunNanoseconds div AllTicks) * Times.UserTicks +
      ((Times.RunNanoseconds mod AllTicks) * Times.UserTicks) div AllTicks;
  if UserNanoseconds > Times.RunNanoseconds then
    UserNanoseconds := Times.RunNanoseconds;
  KernelNanoseconds := Times.RunNanoseconds - UserNanoseconds;
end;

procedure GetProcessorTimes(Index: LongWord; out BusyNanoseconds, IdleNanoseconds: QWord);
var
  PreviousLevel: TPriorityLevel;
  Processor: PProcessor;
  Current: QWord;
begin
  BusyNanoseconds := 0;
  IdleNanoseconds := 0;
  Processor := ProcessorByIndex(Index);
  if (Processor = nil) or not Processor^.IsOnline then
    Exit;
  PreviousLevel := LockProcessorAtDispatchLevel(Processor);
  BusyNanoseconds := Processor^.BusyNanoseconds;
  IdleNanoseconds := Processor^.IdleNanoseconds;
  Current := ElapsedSince(Processor^.RunningSince, ClockNanoseconds);
  if Processor^.RunningThread = Processor^.IdleThread then
    IdleNanoseconds := IdleNanoseconds + Current
  else
    BusyNanoseconds := BusyNanoseconds + Current;
  UnlockProcessorAndLower(Processor, PreviousLevel);
end;

end.
