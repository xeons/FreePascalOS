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
  Real-time scheduling policies: the rules, pure, checked on the host
  (tools/SchedulerPolicyTest).

  * First in, first out (PolicyFirstInFirstOut): a thread of the
    real-time class (16-31) runs until it waits, yields or a more
    important thread comes; no time slice.
  * Round robin (PolicyRoundRobin): the same with the time slice, so
    threads of one real-time priority take turns (what the real-time
    class always did).
  * Deadline (PolicyDeadline): Runtime nanoseconds of work in every
    Period, done by Deadline after each period starts. Admitted only
    while the deadline threads' total share stays within the real-time
    limit of the processors (AdmitDeadline). Such a thread runs above
    every other (priority 31), the nearest deadline first, while it has
    budget; out of budget it waits for its next period (constant
    bandwidth: it can never take more than Runtime/Period, whatever it
    does). Waking after a pause, it gets a new budget and deadline if
    the old ones would let it run above its share (CbsNeedsRefresh).
  * The safety net: real-time threads (of any policy) may take at most
    RealTimeLimitPercent (95 %) of each second on a processor; past it,
    the processor runs other threads that are ready for the rest of the
    second, so a runaway real-time thread cannot lock the machine out.
}
unit Kernel.RealTimePolicy;

{$mode objfpc}

interface

const
  PolicyNormal = 0;
  PolicyFirstInFirstOut = 1;
  PolicyRoundRobin = 2;
  PolicyDeadline = 3;

  RealTimeWindowNanoseconds = QWord(1000) * 1000 * 1000;
  DefaultRealTimeLimitPercent = 95;
  { Deadline threads run at the top priority. }
  DeadlinePriority = 31;
  { A share is counted in millionths of a processor. }
  ShareScale = 1000000;
  { The shortest period and runtime accepted (100 us, 10 us). }
  ShortestDeadlinePeriod = QWord(100000);
  ShortestDeadlineRuntime = QWord(10000);

{ The real-time time a processor may give in each window. }
function RealTimeBudget(LimitPercent: LongWord): QWord;
{ A deadline thread's share of a processor, in millionths. }
function DeadlineShare(Runtime, Period: QWord): QWord;
{ Whether a thread asking for Runtime / Deadline / Period may be
  admitted beside deadline threads already taking Admitted millionths,
  on ProcessorCount processors under the real-time limit. }
function DeadlineParametersValid(Runtime, Deadline, Period: QWord): Boolean;
function AdmitDeadline(Admitted, Runtime, Period: QWord; ProcessorCount, LimitPercent: LongWord): Boolean;
{ Whether a deadline thread waking at Now with Budget left and its
  deadline at AbsoluteDeadline must get a fresh budget and deadline:
  its deadline passed, or what is left would let it run above its share
  before that deadline. }
function CbsNeedsRefresh(Now, AbsoluteDeadline: QWord; Budget: Int64; Runtime, Period: QWord): Boolean;
{ When the running thread's slice ends: a round robin or normal thread
  after Slice, a first-in-first-out one never (NeverDue), a deadline
  thread when its budget runs out; and every real-time thread no later
  than when the processor's real-time budget for the window runs out
  (RealTimeLeft, or NeverDue for a thread of the variable class). }
function SliceEndFor(Policy: LongWord; IsRealTime: Boolean; Now, Slice: QWord; DeadlineBudget: Int64;
  RealTimeLeft: QWord): QWord;

implementation

const
  NeverDue = High(QWord);

function RealTimeBudget(LimitPercent: LongWord): QWord;
begin
  if (LimitPercent = 0) or (LimitPercent >= 100) then
    Exit(RealTimeWindowNanoseconds);
  Result := RealTimeWindowNanoseconds div 100 * LimitPercent;
end;

function DeadlineShare(Runtime, Period: QWord): QWord;
begin
  if Period = 0 then
    Exit(ShareScale);
  Result := Runtime * ShareScale div Period;
end;

function DeadlineParametersValid(Runtime, Deadline, Period: QWord): Boolean;
begin
  Result := (Runtime >= ShortestDeadlineRuntime) and (Period >= ShortestDeadlinePeriod) and
    (Runtime <= Deadline) and (Deadline <= Period) and (Period <= QWord(10) * RealTimeWindowNanoseconds);
end;

function AdmitDeadline(Admitted, Runtime, Period: QWord; ProcessorCount, LimitPercent: LongWord): Boolean;
var
  Limit: QWord;
begin
  if (LimitPercent = 0) or (LimitPercent > 100) then
    LimitPercent := 100;
  if ProcessorCount = 0 then
    ProcessorCount := 1;
  Limit := QWord(ProcessorCount) * ShareScale div 100 * LimitPercent;
  Result := Admitted + DeadlineShare(Runtime, Period) <= Limit;
end;

function CbsNeedsRefresh(Now, AbsoluteDeadline: QWord; Budget: Int64; Runtime, Period: QWord): Boolean;
begin
  if Now >= AbsoluteDeadline then
    Exit(True);
  if Budget <= 0 then
    Exit(False);
  { Budget / (Deadline - Now) > Runtime / Period, without dividing. }
  Result := QWord(Budget) * Period > (AbsoluteDeadline - Now) * Runtime;
end;

function SliceEndFor(Policy: LongWord; IsRealTime: Boolean; Now, Slice: QWord; DeadlineBudget: Int64;
  RealTimeLeft: QWord): QWord;
begin
  case Policy of
    PolicyFirstInFirstOut:
      Result := NeverDue;
    PolicyDeadline:
      if DeadlineBudget <= 0 then
        Result := Now
      else
        Result := Now + QWord(DeadlineBudget);
  else
    Result := Now + Slice;
  end;
  if IsRealTime and (RealTimeLeft <> NeverDue) and (Now + RealTimeLeft < Result) then
    Result := Now + RealTimeLeft;
end;

end.
