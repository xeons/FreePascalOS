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
  Scheduling groups: the threads of one process, and the named groups
  processes may be put in (sessions, users, services, any others:
  Kernel.GroupRegistry), as the scheduler sees them. A process embeds
  one; each of its threads points at it (TThreadControlBlock.
  SchedulingGroup; kernel threads have none); a group's Parent is the
  named group it is in (nil: the top).

  Every switch charges the time the thread ran to its group and every
  group above it (Kernel.ProcessorTime): their decayed usage for fair
  share (Kernel.FairShare), and, for a group with a hard cap, the run in
  the cap's period (Kernel.GroupLimits). A thread that used up its slice
  is placed lower while its process uses more than its share of the
  processors, or a group above it more than its weight's part of its
  parent's (SchedulingGroupPenalty: the largest of these). A thread
  whose group, or one above it, used its cap for this period is not run
  until the period ends (SchedulingGroupMayRun).

  Each group's lock is taken at dispatch level, inside a processor's
  scheduling lock, one at a time, and nothing is taken inside it. The
  parent pointer, weights and caps are read without it (a named group is
  freed only when nothing is in it).
}
unit Kernel.SchedulingGroups;

{$mode objfpc}

interface

uses
  Kernel.SpinLock,
  Kernel.FairShare;

type
  PSchedulingGroup = ^TSchedulingGroup;
  TSchedulingGroup = record
    Lock: TSpinLock;
    Usage: TFairShareUsage;
    { The named group it is in; nil at the top. }
    Parent: PSchedulingGroup;
    { Its weight among its parent's groups, and the weights of its own
      named groups together (for their parts). }
    Weight: LongWord;
    ChildWeights: LongWord;
    { The hard cap: Quota nanoseconds of every Period (0: none), the
      current period's start and run, and until when it is throttled
      (0: not). }
    QuotaNanoseconds: QWord;
    PeriodNanoseconds: QWord;
    PeriodStart: QWord;
    UsedInPeriod: QWord;
    ThrottledUntil: QWord;
    { How often it was throttled (for listings). }
    ThrottleCount: QWord;
  end;

var
  { The weights of the named groups at the top, together (kept by
    Kernel.GroupRegistry). }
  TopGroupWeights: LongWord = 0;
  { When a throttled group's period ends, about: a processor left with
    only throttled threads sets its clock for then (a hint, any group's). }
  ThrottleEndHint: QWord = 0;

procedure InitializeSchedulingGroup(out Group: TSchedulingGroup);
{ Charges Elapsed nanoseconds the group's thread ran until Now, to the
  group and every group above it. }
procedure ChargeSchedulingGroup(Group: PSchedulingGroup; Elapsed, Now: QWord);
{ How many levels the group's threads lose now, with CapacityThousandths
  of processors: the process's fair share, and each named group above
  it against its weight's part. }
function SchedulingGroupPenalty(Group: PSchedulingGroup; Now: QWord; CapacityThousandths: QWord): LongWord;
{ The processors the group used lately, in thousandths. }
function SchedulingGroupProcessorsUsed(Group: PSchedulingGroup; Now: QWord): QWord;
{ False while the group or one above it has used its cap's period. }
function SchedulingGroupMayRun(Group: PSchedulingGroup; Now: QWord): Boolean;
{ How long a thread of the group may run before a cap stops it
  (High(QWord): no cap above it). }
function SchedulingGroupQuotaLeft(Group: PSchedulingGroup): QWord;

implementation

uses
  Kernel.PriorityLevel,
  Kernel.GroupLimits;

const
  { Deeper than any hierarchy the registry lets be made. }
  MaximumGroupDepth = 16;

procedure InitializeSchedulingGroup(out Group: TSchedulingGroup);
begin
  InitializeSpinLock(Group.Lock);
  Group.Usage.DecayedNanoseconds := 0;
  Group.Usage.LastUpdate := 0;
  Group.Parent := nil;
  Group.Weight := DefaultGroupWeight;
  Group.ChildWeights := 0;
  Group.QuotaNanoseconds := 0;
  Group.PeriodNanoseconds := DefaultGroupPeriod;
  Group.PeriodStart := 0;
  Group.UsedInPeriod := 0;
  Group.ThrottledUntil := 0;
  Group.ThrottleCount := 0;
end;

procedure ChargeSchedulingGroup(Group: PSchedulingGroup; Elapsed, Now: QWord);
var
  PreviousLevel: TPriorityLevel;
  Depth: Integer;
  WasThrottled: Boolean;
begin
  if Elapsed = 0 then
    Exit;
  Depth := 0;
  while (Group <> nil) and (Depth < MaximumGroupDepth) do
  begin
    PreviousLevel := AcquireSpinLock(Group^.Lock);
    AddFairShareRunTime(Group^.Usage, Elapsed, Now);
    if Group^.QuotaNanoseconds <> 0 then
    begin
      WasThrottled := Group^.ThrottledUntil > Now;
      AccountGroupPeriod(Group^.PeriodStart, Group^.UsedInPeriod, Group^.ThrottledUntil,
        Group^.QuotaNanoseconds, Group^.PeriodNanoseconds, Elapsed, Now);
      if not WasThrottled and (Group^.ThrottledUntil > Now) then
      begin
        Inc(Group^.ThrottleCount);
        if (ThrottleEndHint <= Now) or (Group^.ThrottledUntil < ThrottleEndHint) then
          ThrottleEndHint := Group^.ThrottledUntil;
      end;
    end;
    ReleaseSpinLock(Group^.Lock, PreviousLevel);
    Group := Group^.Parent;
    Inc(Depth);
  end;
end;

function SchedulingGroupProcessorsUsed(Group: PSchedulingGroup; Now: QWord): QWord;
var
  PreviousLevel: TPriorityLevel;
begin
  if Group = nil then
    Exit(0);
  PreviousLevel := AcquireSpinLock(Group^.Lock);
  Result := ProcessorsUsedThousandths(Group^.Usage, Now);
  ReleaseSpinLock(Group^.Lock, PreviousLevel);
end;

function SchedulingGroupPenalty(Group: PSchedulingGroup; Now: QWord; CapacityThousandths: QWord): LongWord;
var
  Penalty: LongWord;
  Allowance: QWord;
  Depth: Integer;
  Parent: PSchedulingGroup;
begin
  if Group = nil then
    Exit(0);
  { The process: half the processors (at least one), as ever. }
  Result := FairSharePenaltyForCapacity(SchedulingGroupProcessorsUsed(Group, Now), CapacityThousandths);
  Depth := 0;
  Group := Group^.Parent;
  while (Group <> nil) and (Depth < MaximumGroupDepth) do
  begin
    { A named group: its weight's part of what its parent may have. }
    Parent := Group^.Parent;
    if Parent = nil then
      Allowance := GroupAllowanceThousandths(CapacityThousandths, Group^.Weight, TopGroupWeights)
    else
      Allowance := GroupAllowanceThousandths(CapacityThousandths, Group^.Weight, Parent^.ChildWeights);
    { FairSharePenaltyForCapacity allows half of what it is given. }
    Penalty := FairSharePenaltyForCapacity(SchedulingGroupProcessorsUsed(Group, Now), Allowance * 2);
    if Penalty > Result then
      Result := Penalty;
    Group := Parent;
    Inc(Depth);
  end;
end;

function SchedulingGroupMayRun(Group: PSchedulingGroup; Now: QWord): Boolean;
var
  Depth: Integer;
begin
  Depth := 0;
  while (Group <> nil) and (Depth < MaximumGroupDepth) do
  begin
    if Group^.ThrottledUntil > Now then
      Exit(False);
    Group := Group^.Parent;
    Inc(Depth);
  end;
  Result := True;
end;

function SchedulingGroupQuotaLeft(Group: PSchedulingGroup): QWord;
var
  Depth: Integer;
  Left: QWord;
begin
  Result := High(QWord);
  Depth := 0;
  while (Group <> nil) and (Depth < MaximumGroupDepth) do
  begin
    Left := GroupQuotaLeft(Group^.UsedInPeriod, Group^.QuotaNanoseconds);
    if Left < Result then
      Result := Left;
    Group := Group^.Parent;
    Inc(Depth);
  end;
end;

end.
