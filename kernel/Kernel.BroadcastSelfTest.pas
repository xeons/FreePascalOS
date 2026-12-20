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
  Self test of the broadcast timer (Kernel.BroadcastTimer), which wakes
  processors whose own timer stops in deep idle states. Test machines
  have no such states, so for the test every idle wait of the other
  processors is made one (as with idlebroadcast=force: their timer left
  at its longest, 4 s): this thread, pinned to the last processor,
  sleeps 20 ms at a time, and each sleep must end on time - only the
  broadcast can wake that processor then.

  The processor is not the test's alone: a device interrupt, a thread
  the scheduler places there because it is idle, a TLB shootdown may
  end a wait first (a USB stick being set up during the test does all
  three), and a thread running there past the sleep's end leaves the
  sleep to the processor's own timer, set again when it left the idle
  loop. Such a sleep still ends on time, but says nothing about the
  broadcast. So a sleep counts only if the broadcast woke this
  processor during it (BroadcastWakeCountOf: its own wakes, not the
  other processors'), and the test sleeps until ten did, at most 60
  times; at least one must have.
}
unit Kernel.BroadcastSelfTest;

{$mode objfpc}

interface

procedure RunBroadcastSelfTest;

implementation

uses
  Kernel.ProcessorSets,
  Kernel.Clock,
  Kernel.Threads,
  Kernel.Scheduler,
  Kernel.Processors,
  Kernel.IdleStates,
  Kernel.BroadcastTimer,
  Kernel.SelfTest,
  Debug.Output;

const
  ServedSleepsWanted = 10;
  MaximumSleeps = 60;
  SleepLength = 20;
  { Late by more than this: the broadcast did not wake it (the
    processor's own stopped timer would take seconds). }
  LatenessLimitNanoseconds = 1000 * NanosecondsPerMillisecond;
  { Late by more than this but less than the limit: woken, then kept
    from running a while (on a real machine a driver's thread busy on
    that processor at start, a firmware's system management interrupt):
    a timing check (a warning on a real machine). }
  LatenessNoticeNanoseconds = 40 * NanosecondsPerMillisecond;
  MaximumMoveYields = 1000;
  { The short sleeps measured with the processor's usual idle states (a
    driver's 1 ms waits): how late they end is logged, not checked. }
  ShortSleeps = 50;
  ShortSleepLength = 1;

{ How late sleeps of Length ms end on the current processor: Count of
  them, the average and the worst lateness in microseconds. }
procedure MeasureLateness(Count: Integer; Length: QWord; out AverageMicroseconds, WorstMicroseconds: QWord);
var
  Index: Integer;
  Start: QWord;
  Late: QWord;
  Total: QWord;
begin
  Total := 0;
  WorstMicroseconds := 0;
  for Index := 1 to Count do
  begin
    Start := ClockNanoseconds;
    SleepMilliseconds(Length);
    Late := ClockNanoseconds - Start;
    if Late > Length * NanosecondsPerMillisecond then
      Late := Late - Length * NanosecondsPerMillisecond
    else
      Late := 0;
    Total := Total + Late;
    if Late div 1000 > WorstMicroseconds then
      WorstMicroseconds := Late div 1000;
  end;
  AverageMicroseconds := Total div QWord(Count) div 1000;
end;

procedure SayLateness(What: PChar; Processor: LongWord; Count: Integer; AverageMicroseconds,
  WorstMicroseconds: QWord);
begin
  DebugBeginMessage;
  DebugWriteTag('selftest');
  DebugWrite(What);
  DebugWrite(' on processor ');
  DebugWriteDecimal(Processor);
  DebugWrite(': ');
  DebugWriteDecimal(Count);
  DebugWrite(' sleeps ended on average ');
  DebugWriteDecimal(AverageMicroseconds);
  DebugWrite(' us late, at worst ');
  DebugWriteDecimal(WorstMicroseconds);
  DebugWriteLine(' us');
  DebugEndMessage;
end;

procedure RunBroadcastSelfTest;
var
  Thread: PThreadControlBlock;
  OldMask: TProcessorSet;
  Target: LongWord;
  Yields: Integer;
  Start: QWord;
  Elapsed: QWord;
  Longest: QWord;
  Sleeps: Integer;
  ServedSleeps: Integer;
  WasForced: Boolean;
  WakesBefore: QWord;
  TotalLate: QWord;
  AverageMicroseconds: QWord;
  WorstMicroseconds: QWord;
begin
  if OnlineProcessorCount < 2 then
  begin
    ReportPassed('broadcast timer (one processor: nothing to check)');
    Exit;
  end;
  Target := ProcessorTotal - 1;
  Thread := CurrentThread;
  OldMask := ExchangeThreadAffinitySet(Thread, ProcessorSetOf(Target));
  Yields := 0;
  while (CurrentProcessor^.Index <> Target) and (Yields < MaximumMoveYields) do
  begin
    YieldExecution;
    Inc(Yields);
  end;
  Check(CurrentProcessor^.Index = Target, 'broadcast timer: the test thread did not move');
  { First the processor's usual idle states, short sleeps: on the
    Framework Laptop 16 a driver's 1 ms sleep seemed to take 10 ms on
    every processor but the first. }
  MeasureLateness(ShortSleeps, ShortSleepLength, AverageMicroseconds, WorstMicroseconds);
  SayLateness('1 ms sleeps, usual idle states', Target, ShortSleeps, AverageMicroseconds, WorstMicroseconds);
  WasForced := ForcedBroadcastIsOn;
  SetForcedBroadcast(True);
  Longest := 0;
  TotalLate := 0;
  Sleeps := 0;
  ServedSleeps := 0;
  while (ServedSleeps < ServedSleepsWanted) and (Sleeps < MaximumSleeps) do
  begin
    WakesBefore := BroadcastWakeCountOf(CurrentProcessor);
    Start := ClockNanoseconds;
    SleepMilliseconds(SleepLength);
    Elapsed := ClockNanoseconds - Start;
    Inc(Sleeps);
    Check(Elapsed >= SleepLength * NanosecondsPerMillisecond, 'broadcast timer: a sleep ended early');
    if Elapsed > Longest then
      Longest := Elapsed;
    TotalLate := TotalLate + (Elapsed - SleepLength * NanosecondsPerMillisecond);
    if BroadcastWakeCountOf(CurrentProcessor) > WakesBefore then
      Inc(ServedSleeps);
  end;
  SetForcedBroadcast(WasForced);
  ExchangeThreadAffinitySet(Thread, OldMask);
  SayLateness('20 ms sleeps woken by the broadcast', Target, Sleeps, TotalLate div QWord(Sleeps) div 1000,
    (Longest - SleepLength * NanosecondsPerMillisecond) div 1000);
  CheckTiming(Longest <= SleepLength * NanosecondsPerMillisecond + LatenessNoticeNanoseconds,
    'broadcast timer: a sleep ended more than 40 ms late (woken, then kept from running)');
  Check(Longest <= SleepLength * NanosecondsPerMillisecond + LatenessLimitNanoseconds,
    'broadcast timer: a sleep ended late (the boot processor did not wake its processor)');
  CheckTiming(ServedSleeps > 0, 'broadcast timer: something else woke the processor before the broadcast every time');
  ReportPassed('broadcast timer (idle processors whose timer stops are woken on time)');
end;

end.
