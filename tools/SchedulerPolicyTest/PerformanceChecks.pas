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
  The clock requests' rules on the host (Kernel.PerformancePolicy):
  utilisation following runs and pauses with its 32 ms half-life, the
  level asked for under each power profile, urgent threads, the thermal
  ceiling, the energy preferences, the steps; and a small simulation of
  a processor through a busy stretch, an idle one and an interactive
  thread's short runs. Time slices and the virtual run time order
  (Kernel.VirtualTime).
}
unit PerformanceChecks;

{$mode objfpc}

interface

uses
  TopologyChecks;

procedure RunPerformanceChecks(Check: TCheckRoutine);

implementation

uses
  SysUtils,
  Kernel.PerformancePolicy,
  Kernel.PlacementPolicy,
  Kernel.ThreadQos,
  Kernel.RealTimePolicy,
  Kernel.TimerSlack,
  Kernel.GroupLimits,
  Kernel.VirtualTime;

const
  Millisecond = QWord(1000000);

procedure RunGroupChecks(Check: TCheckRoutine);
var
  PeriodStart, Used, ThrottledUntil: QWord;
begin
  Check(GroupAllowanceThousandths(4000, 100, 200) = 2000, 'equal weights: half each');
  Check(GroupAllowanceThousandths(4000, 300, 400) = 3000, 'weight 300 of 400: three quarters');
  Check(GroupAllowanceThousandths(4000, 100, 0) = 4000, 'alone: everything');
  PeriodStart := 0;
  Used := 0;
  ThrottledUntil := 0;
  AccountGroupPeriod(PeriodStart, Used, ThrottledUntil, 20 * Millisecond, 100 * Millisecond, 0, 1000 * Millisecond);
  AccountGroupPeriod(PeriodStart, Used, ThrottledUntil, 20 * Millisecond, 100 * Millisecond, 15 * Millisecond,
    1015 * Millisecond);
  Check(ThrottledUntil = 0, '15 ms of a 20 ms cap: still running');
  Check(GroupQuotaLeft(Used, 20 * Millisecond) = 5 * Millisecond, '5 ms left');
  AccountGroupPeriod(PeriodStart, Used, ThrottledUntil, 20 * Millisecond, 100 * Millisecond, 6 * Millisecond,
    1021 * Millisecond);
  Check(ThrottledUntil = 1100 * Millisecond, 'past the cap: held until the period ends');
  AccountGroupPeriod(PeriodStart, Used, ThrottledUntil, 20 * Millisecond, 100 * Millisecond, 1 * Millisecond,
    1250 * Millisecond);
  Check((PeriodStart = 1200 * Millisecond) and (Used = Millisecond) and (ThrottledUntil = 0),
    'a later period starts afresh, aligned');
  Check(GroupQuotaLeft(5, 0) = High(QWord), 'no cap: no end');
  Check(GroupLimitsValid(100, 0, 0), 'weight alone is fine');
  Check(not GroupLimitsValid(0, 0, 0), 'weight 0 is refused');
  Check(GroupLimitsValid(100, 200 * Millisecond, 100 * Millisecond), 'two processors'' worth is fine');
  Check(not GroupLimitsValid(100, 20 * Millisecond, 5000 * Millisecond), 'too long a period');
end;

procedure RunPerformanceChecks(Check: TCheckRoutine);
var
  Utilisation: LongWord;
  Step: Integer;
begin
  RunGroupChecks(Check);
  Check(UtilisationAfterRun(0, 32 * Millisecond) = 512, 'a 32 ms run from idle gives half');
  Check(UtilisationAfterPause(1024, 32 * Millisecond) = 512, 'a 32 ms pause from full gives half');
  Check(UtilisationAfterRun(0, 400 * Millisecond) >= 1020, 'a long run gives (nearly) full');
  Check(UtilisationAfterPause(1024, 2000 * Millisecond) = 0, 'a long pause gives none');
  Check(UtilisationAfterRun(700, 0) = 700, 'no time changes nothing');

  Check(DesiredPerformance(400, 0, False, ProfileBalanced, 1024) = 500, 'balanced: a quarter of headroom');
  Check(DesiredPerformance(400, 0, False, ProfilePerformance, 1024) = 600, 'performance: half again');
  Check(DesiredPerformance(100, 0, False, ProfilePerformance, 1024) = 512, 'performance: never under half');
  Check(DesiredPerformance(1000, 0, False, ProfilePowerSaver, 1024) = 768, 'power saver: at most three quarters');
  Check(DesiredPerformance(100, 900, False, ProfileBalanced, 1024) = 1024, 'a busy thread lifts an idle processor at once');
  Check(DesiredPerformance(0, 0, True, ProfilePowerSaver, 1024) = 1024, 'an urgent thread gets the whole range');
  Check(DesiredPerformance(0, 0, True, ProfileBalanced, 700) = 700, 'never past the thermal ceiling');
  Check(DesiredPerformance(1024, 1024, False, ProfilePerformance, 300) = 300, 'the ceiling caps headroom too');
  Check(EnergyPreferenceFor(ProfilePerformance) < EnergyPreferenceFor(ProfileBalanced), 'performance favours speed');
  Check(EnergyPreferenceFor(ProfileBalanced) < EnergyPreferenceFor(ProfilePowerSaver), 'power saver favours energy');
  Check(PerformanceStep(0) = 0, 'step 0');
  Check(PerformanceStep(1024) = PerformanceSteps - 1, 'the top step');
  Check(PerformanceStep(511) <> PerformanceStep(513), 'half splits the steps');
  Check(ThreadIsUrgent(8, 14), 'an input boost is urgent');
  Check(ThreadIsUrgent(20, 20), 'real-time is urgent');
  Check(not ThreadIsUrgent(8, 9), 'an event boost is not urgent');
  Check(not ThreadIsUrgent(8, 8), 'an ordinary thread is not urgent');

  { A busy stretch: 20 slices of 10 ms bring it near the top. }
  Utilisation := 0;
  for Step := 1 to 20 do
    Utilisation := UtilisationAfterRun(Utilisation, 10 * Millisecond);
  Check(Utilisation > 950, Format('200 ms busy: %d', [Utilisation]));
  { Idle for 100 ms: well down. }
  Utilisation := UtilisationAfterPause(Utilisation, 100 * Millisecond);
  Check(Utilisation < 150, Format('then 100 ms idle: %d', [Utilisation]));
  { An interactive thread: 1 ms runs every 16 ms (a frame) settles low,
    and the balanced profile asks little for it. }
  Utilisation := 0;
  for Step := 1 to 100 do
  begin
    Utilisation := UtilisationAfterRun(Utilisation, Millisecond);
    Utilisation := UtilisationAfterPause(Utilisation, 15 * Millisecond);
  end;
  Check(Utilisation < 120, Format('1 ms of every 16: %d', [Utilisation]));
  Check(DesiredPerformance(Utilisation, Utilisation, False, ProfileBalanced, 1024) < 160,
    'a light thread asks for a low clock');

  { Time slices and the order among one priority (Kernel.VirtualTime). }
  Check(ClampVirtualRuntime(0, 100 * Millisecond, 20 * Millisecond) = 80 * Millisecond,
    'a long sleeper gets at most a slice''s head start');
  Check(ClampVirtualRuntime(500 * Millisecond, 100 * Millisecond, 20 * Millisecond) = 120 * Millisecond,
    'a thread from a processor that counted further lands within a slice');
  Check(ClampVirtualRuntime(105 * Millisecond, 100 * Millisecond, 20 * Millisecond) = 105 * Millisecond,
    'a thread near the floor keeps its time');
  Check(ClampVirtualRuntime(0, 5 * Millisecond, 20 * Millisecond) = 0, 'no wrap below zero');
  Check(RunsBefore(10, 20) and not RunsBefore(20, 20), 'less run time first; ties keep arrival order');
  { Quality of service (Kernel.ThreadQos). }
  Check(QosPriorityOffset(QosInteractive, True) = 2, 'interactive: two levels up');
  Check(QosPriorityOffset(QosInteractive, False) = 0, 'no raise for an ordinary program');
  Check(QosPriorityOffset(QosMaintenance, False) = -3, 'maintenance: three levels down for anyone');
  Check(QosPriorityOffset(99, True) = 0, 'an unknown level counts as the default');
  Check(QosCorePreference(QosInteractive) = CorePreferencePerformance, 'interactive wants fast cores');
  Check(QosCorePreference(QosBackground) = CorePreferenceEfficient, 'background wants efficient cores');
  Check(QosCorePreference(QosDefault) = CorePreferenceAny, 'the default leaves it to the class');
  Check(QosIsUrgent(QosInteractive) and not QosIsUrgent(QosResponsive), 'only interactive asks for the whole clock');
  Check(QosTimerSlackNanoseconds(QosInteractive) = 0, 'no slack for interactive threads');
  Check(QosTimerSlackNanoseconds(QosDefault) = 50000, '50 us for the default');
  Check(QosTimerSlackNanoseconds(QosBackground) > QosTimerSlackNanoseconds(QosUtility), 'more slack lower down');
  Check(CorePreferenceFor(8, 8, QosCorePreference(QosBackground)) = CorePreferenceEfficient,
    'a background thread of an ordinary program goes to efficient cores');

  { Real-time policies (Kernel.RealTimePolicy). }
  Check(RealTimeBudget(95) = 950 * Millisecond, 'the safety net: 950 ms of each second');
  Check(RealTimeBudget(100) = 1000 * Millisecond, 'a limit of 100 % is none');
  Check(DeadlineShare(2 * Millisecond, 10 * Millisecond) = 200000, '2 ms of 10: a fifth');
  Check(DeadlineParametersValid(2 * Millisecond, 5 * Millisecond, 10 * Millisecond), 'runtime <= deadline <= period');
  Check(not DeadlineParametersValid(6 * Millisecond, 5 * Millisecond, 10 * Millisecond), 'runtime past the deadline');
  Check(not DeadlineParametersValid(1000, 5 * Millisecond, 10 * Millisecond), 'too short a runtime');
  Check(AdmitDeadline(0, 9 * Millisecond, 10 * Millisecond, 1, 95), '0.9 of one processor fits');
  Check(not AdmitDeadline(900000, 1 * Millisecond, 10 * Millisecond, 1, 95), '0.9 + 0.1 does not fit under 95 %');
  Check(AdmitDeadline(3600000, 1 * Millisecond, 10 * Millisecond, 4, 95), '3.7 of four processors fits under 3.8');
  Check(CbsNeedsRefresh(100, 50, 1000, 2000, 10000), 'a passed deadline needs a new period');
  Check(not CbsNeedsRefresh(1000, 9000, 1000, 2000, 10000), 'a budget within its share keeps its deadline');
  Check(CbsNeedsRefresh(8000, 9000, 1500, 2000, 10000), 'too much budget for the time left: refreshed');
  Check(SliceEndFor(PolicyFirstInFirstOut, True, 100, 20, 0, High(QWord)) = High(QWord), 'first in first out has no slice');
  Check(SliceEndFor(PolicyFirstInFirstOut, True, 100, 20, 0, 7) = 107, 'but the safety net cuts it');
  Check(SliceEndFor(PolicyRoundRobin, True, 100, 20, 0, High(QWord)) = 120, 'round robin has the slice');
  Check(SliceEndFor(PolicyDeadline, True, 100, 20, 5, High(QWord)) = 105, 'a deadline thread runs to its budget');
  Check(SliceEndFor(PolicyNormal, False, 100, 20, 0, 3) = 120, 'the safety net leaves ordinary threads alone');

  { Timer slack (Kernel.TimerSlack). }
  Check(TimerSlackFor(True, False, QosBackground) = 0, 'kernel threads keep exact timers');
  Check(TimerSlackFor(False, True, QosBackground) = 0, 'real-time threads keep exact timers');
  Check(TimerSlackFor(False, False, QosDefault) = 50000, 'an ordinary thread: 50 us');
  Check(TimerSlackFor(False, False, QosBackground) = 10 * Millisecond, 'a background thread: 10 ms');
  Check(LatestWakeUp(100, 50) = 150, 'the hard due time is soft + slack');
  Check(LatestWakeUp(High(QWord) - 10, 50) = High(QWord), 'never stays never');

  Check(SliceHasEnded(30 * Millisecond, 30 * Millisecond) and not SliceHasEnded(29 * Millisecond, 30 * Millisecond),
    'a slice ends at its end time');
end;

end.
