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
  Group processor limits: the rules, pure, checked on the host
  (tools/SchedulerPolicyTest).

  * Weight (shares): among the groups of one parent, a group's
    allowance of the processors is its weight's part of their weights
    (DefaultGroupWeight 100 each: equal parts). A group using more than
    its allowance has its threads placed lower when they use up their
    slice, as a busy process is (Kernel.FairShare): it still gets every
    processor nobody else wants.
  * A hard cap (quota per period, like cgroup cpu.max): the group (with
    everything in it) may run at most Quota nanoseconds of processor time
    in each Period; past it, none of its threads runs until the period
    ends (throttled), whatever else is idle.
}
unit Kernel.GroupLimits;

{$mode objfpc}

interface

const
  DefaultGroupWeight = 100;
  MaximumGroupWeight = 10000;
  DefaultGroupPeriod = QWord(100) * 1000 * 1000;
  ShortestGroupPeriod = QWord(1) * 1000 * 1000;
  LongestGroupPeriod = QWord(1000) * 1000 * 1000;

{ A group's allowance of CapacityThousandths of processors, by Weight
  among its siblings' SiblingWeights (its own included). }
function GroupAllowanceThousandths(CapacityThousandths: QWord; Weight, SiblingWeights: LongWord): QWord;

{ The cap's accounting at Now, Elapsed more nanoseconds run: a new period
  starts where the last one ended (aligned to Period), Used counts the
  period's run, ThrottledUntil is when the period ends once Used reached
  Quota (0: not throttled). Quota 0: no cap. }
procedure AccountGroupPeriod(var PeriodStart, Used, ThrottledUntil: QWord; Quota, Period, Elapsed, Now: QWord);

{ How long the group may still run in this period (High(QWord): no cap). }
function GroupQuotaLeft(Used, Quota: QWord): QWord;

{ Whether the limits asked for are acceptable. }
function GroupLimitsValid(Weight: LongWord; Quota, Period: QWord): Boolean;

implementation

function GroupAllowanceThousandths(CapacityThousandths: QWord; Weight, SiblingWeights: LongWord): QWord;
begin
  if (SiblingWeights = 0) or (Weight >= SiblingWeights) then
    Exit(CapacityThousandths);
  Result := CapacityThousandths * Weight div SiblingWeights;
end;

procedure AccountGroupPeriod(var PeriodStart, Used, ThrottledUntil: QWord; Quota, Period, Elapsed, Now: QWord);
var
  Periods: QWord;
begin
  if Period = 0 then
    Period := DefaultGroupPeriod;
  if (PeriodStart = 0) or (Now < PeriodStart) then
  begin
    PeriodStart := Now;
    Used := 0;
    ThrottledUntil := 0;
  end
  else if Now - PeriodStart >= Period then
  begin
    Periods := (Now - PeriodStart) div Period;
    PeriodStart := PeriodStart + Periods * Period;
    Used := 0;
    ThrottledUntil := 0;
  end;
  Used := Used + Elapsed;
  if (Quota <> 0) and (Used >= Quota) then
    ThrottledUntil := PeriodStart + Period;
end;

function GroupQuotaLeft(Used, Quota: QWord): QWord;
begin
  if Quota = 0 then
    Exit(High(QWord));
  if Used >= Quota then
    Result := 0
  else
    Result := Quota - Used;
end;

function GroupLimitsValid(Weight: LongWord; Quota, Period: QWord): Boolean;
begin
  Result := (Weight >= 1) and (Weight <= MaximumGroupWeight) and
    ((Quota = 0) or ((Period >= ShortestGroupPeriod) and (Period <= LongestGroupPeriod) and
     (Quota >= Period div 1000)));
end;

end.
