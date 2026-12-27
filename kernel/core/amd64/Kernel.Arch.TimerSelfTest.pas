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
  Self tests of the x86-64 timers:
  - the HPET's counter advances at its stated period: over 50 ms it
    agrees with the kernel's clock within 2% (and 2 ms);
  - the calibration's sources agree: the time stamp counter's rate
    measured again against the reference (HPET, PM timer or PIT) is
    within 2% of the rate in use, whichever source gave it. Each
    measurement is already the median of bracketed samples
    (Hal.ClockCalibration), and the test takes the median of three of
    them, so a processor held up (a busy host under an emulator) does
    not fail it; a rate 5% off is checked to fail it;
  - the event timer's comparator fires on time: a one-shot 5 ms ahead
    arrives (never early, by construction) and less than 40 ms late;
    and periodically, where the comparator can, about once per period;
  - where the broadcast is the HPET's, the boot processor itself is
    woken on time while it waits as if its timer stopped. The HPET is
    the broadcast only where an idle state needs one (no ARAT, or
    idlebroadcast=force; Kernel.BroadcastTimer): on a machine with ARAT
    (Apollo Lake, Gemini Lake and nearly every processor since) the
    check does not run, as nothing there uses that path. Every wait of
    it is bounded: the processors' own timers stay set as a rescue,
    RescueNanoseconds after each due time (SetForcedBroadcastRescue),
    so a broadcast that never comes makes a sleep that much late
    rather than endless, and the first such sleep ends the check. On a
    real machine its lateness is a warning (CheckStrictOnly,
    CheckTiming); the automated runs fail on it.
  Tolerances are wide enough for an emulator on a busy host.
}
unit Kernel.Arch.TimerSelfTest;

{$mode objfpc}

interface

procedure RunTimerSelfTest;

implementation

uses
  Kernel.ProcessorSets,
  Kernel.Arch.Cpu,
  Kernel.Clock,
  Kernel.Threads,
  Kernel.Scheduler,
  Kernel.Processors,
  Kernel.IdleStates,
  Kernel.BroadcastTimer,
  Kernel.SelfTest,
  Hal.Hpet,
  Hal.HpetMath,
  Hal.HpetEventTimer,
  Hal.ClockCalibration,
  Hal.CalibrationSamples,
  Hal.TimerFrequencies;

const
  CounterCheckMilliseconds = 50;
  AgreementPartsPerMillion = 20000;
  AgreementSlackNanoseconds = 2 * NanosecondsPerMillisecond;
  OneShotDelayNanoseconds = 5 * NanosecondsPerMillisecond;
  OneShotWaitMilliseconds = 1000;
  LatenessLimitNanoseconds = 40 * NanosecondsPerMillisecond;
  { The processors' own timers in the forced broadcast: this late. A
    sleep later than half of it was not woken by the HPET. }
  RescueNanoseconds = 250 * NanosecondsPerMillisecond;
  MissedWakeNanoseconds = RescueNanoseconds div 2;
  PeriodNanoseconds = 2 * NanosecondsPerMillisecond;
  PeriodicMilliseconds = 100;
  MeasureMicroseconds = 20000;
  MeasurementCount = 3;
  { The figure a wrong rate must miss by: 5%. }
  WrongRateDivisor = 20;
  SleepCount = 10;
  SleepLength = 20;
  MaximumMoveYields = 1000;

procedure ReadTogether(out Ticks, Nanoseconds: QWord);
var
  WereEnabled: Boolean;
begin
  WereEnabled := SaveAndDisableInterrupts;
  Ticks := ReadHpetCounter;
  Nanoseconds := ClockNanoseconds;
  RestoreInterrupts(WereEnabled);
end;

procedure CheckCounterPeriod;
var
  StartTicks: QWord;
  StartNanoseconds: QWord;
  EndTicks: QWord;
  EndNanoseconds: QWord;
  ByHpet: QWord;
  ByClock: QWord;
  Difference: QWord;
begin
  ReadTogether(StartTicks, StartNanoseconds);
  SleepMilliseconds(CounterCheckMilliseconds);
  ReadTogether(EndTicks, EndNanoseconds);
  ByHpet := HpetTicksToNanoseconds(EndTicks - StartTicks, HpetPeriodFemtoseconds);
  ByClock := EndNanoseconds - StartNanoseconds;
  if ByHpet > ByClock then
    Difference := ByHpet - ByClock
  else
    Difference := ByClock - ByHpet;
  Check(EndTicks > StartTicks, 'HPET: the counter advances');
  CheckTiming(Difference <= ByClock div 1000000 * AgreementPartsPerMillion + AgreementSlackNanoseconds,
    'HPET: the counter advances at its stated period (it agrees with the clock)');
end;

{ The median of MeasurementCount measurements against the reference. }
function MeasureCounterMedian: QWord;
var
  Rates: TSampleRates;
  Index: LongInt;
begin
  for Index := 0 to MeasurementCount - 1 do
    Rates[Index] := MeasureCounterHertz(MeasureMicroseconds);
  Result := MedianRate(Rates, MeasurementCount);
end;

procedure CheckCalibrationSources;
var
  Calibration: TTimerCalibration;
  Measured: QWord;
begin
  GetTimerCalibration(Calibration);
  Check(Calibration.CounterSource <> FrequencyUnknown, 'timers: the counter''s rate has a source');
  Check(Calibration.LocalTimerHertz <> 0, 'timers: the local APIC timer''s rate is known');
  if Calibration.Reference = FrequencyUnknown then
    Exit;
  Measured := MeasureCounterMedian;
  CheckTiming(FrequenciesAgree(Calibration.CounterHertz, Measured, AgreementPartsPerMillion),
    'timers: the counter''s rate in use agrees with a new measurement against the reference');
  { The comparison would catch a rate that is wrong. }
  Check(not FrequenciesAgree(Calibration.CounterHertz + Calibration.CounterHertz div WrongRateDivisor,
    Measured, AgreementPartsPerMillion), 'timers: a counter rate 5% fast agrees with the measurement');
  Check(not FrequenciesAgree(Calibration.CounterHertz - Calibration.CounterHertz div WrongRateDivisor,
    Measured, AgreementPartsPerMillion), 'timers: a counter rate 5% slow agrees with the measurement');
end;

procedure CheckOneShot;
var
  Lateness: QWord;
  Waited: Integer;
  Before: QWord;
begin
  Before := HpetEventInterruptCount;
  StartHpetOneShotTest(OneShotDelayNanoseconds);
  Waited := 0;
  while not HpetOneShotTestResult(Lateness) and (Waited < OneShotWaitMilliseconds) do
  begin
    SleepMilliseconds(1);
    Inc(Waited);
  end;
  CancelHpetOneShotTest;
  Check(HpetOneShotTestResult(Lateness), 'HPET: the comparator''s one-shot interrupt comes');
  Check(HpetEventInterruptCount > Before, 'HPET: its interrupts are counted');
  CheckTiming(Lateness <= LatenessLimitNanoseconds, 'HPET: the one-shot interrupt comes on time');
end;

procedure CheckPeriodic;
var
  Start: QWord;
  Elapsed: QWord;
  Count: QWord;
  Expected: QWord;
begin
  Start := ClockNanoseconds;
  if not StartHpetPeriodicTest(PeriodNanoseconds) then
    Exit;
  SleepMilliseconds(PeriodicMilliseconds);
  Count := StopHpetPeriodicTest;
  Elapsed := ClockNanoseconds - Start;
  Expected := Elapsed div PeriodNanoseconds;
  CheckTiming(Count >= Expected div 4, 'HPET: the periodic comparator interrupts once per period (too few)');
  CheckTiming(Count <= Expected + Expected div 2 + 5, 'HPET: the periodic comparator interrupts once per period (too many)');
end;

{ The boot processor waits as if its timer stopped; the HPET wakes it. }
procedure CheckBootProcessorBroadcast;
var
  Thread: PThreadControlBlock;
  OldMask: TProcessorSet;
  Yields: Integer;
  Before: QWord;
  Start: QWord;
  Elapsed: QWord;
  Longest: QWord;
  Index: Integer;
  WasForced: Boolean;
begin
  Thread := CurrentThread;
  OldMask := ExchangeThreadAffinitySet(Thread, ProcessorSetOf(0));
  Yields := 0;
  while (CurrentProcessor^.Index <> 0) and (Yields < MaximumMoveYields) do
  begin
    YieldExecution;
    Inc(Yields);
  end;
  Check(CurrentProcessor^.Index = 0, 'HPET broadcast: the test thread did not move');
  WasForced := ForcedBroadcastIsOn;
  SetForcedBroadcastRescue(RescueNanoseconds);
  SetForcedBroadcast(True);
  Before := BroadcastWakeCount;
  Longest := 0;
  Index := 0;
  repeat
    Start := ClockNanoseconds;
    SleepMilliseconds(SleepLength);
    Elapsed := ClockNanoseconds - Start;
    if Elapsed > Longest then
      Longest := Elapsed;
    Inc(Index);
    { Woken by the rescue, not the HPET: once is enough to know. }
  until (Index >= SleepCount) or (Elapsed > SleepLength * NanosecondsPerMillisecond + MissedWakeNanoseconds);
  SetForcedBroadcast(WasForced);
  SetForcedBroadcastRescue(0);
  ExchangeThreadAffinitySet(Thread, OldMask);
  { Late by about the rescue time: not woken by the HPET at all; less is
    a timing matter. }
  CheckStrictOnly(Longest <= SleepLength * NanosecondsPerMillisecond + MissedWakeNanoseconds,
    'HPET broadcast: a sleep on the boot processor ended late by its own rescue timer (the HPET did not wake it)');
  CheckTiming(Longest <= SleepLength * NanosecondsPerMillisecond + LatenessLimitNanoseconds,
    'HPET broadcast: a sleep on the boot processor ended more than 40 ms late');
  CheckTiming(BroadcastWakeCount > Before, 'HPET broadcast: the boot processor was never woken by it');
end;

procedure RunTimerSelfTest;
begin
  CheckCalibrationSources;
  if not HpetIsPresent then
  begin
    ReportPassed('timers (no HPET; the calibration sources agree)');
    Exit;
  end;
  CheckCounterPeriod;
  if HpetEventTimerIsRunning then
  begin
    CheckOneShot;
    CheckPeriodic;
  end;
  if BroadcastUsesDevice then
  begin
    CheckBootProcessorBroadcast;
    ReportPassed('HPET (counter period, calibration sources, comparator one-shot and periodic, broadcast)');
  end
  else
    ReportPassed('HPET (counter period, calibration sources, comparator one-shot and periodic; not the broadcast timer)');
end;

end.
