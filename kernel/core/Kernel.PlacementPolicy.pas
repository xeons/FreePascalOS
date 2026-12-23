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
  Where a thread that becomes ready should run, by the processors'
  layout (Kernel.ProcessorTopology): the rules, pure, so the host checks
  them with real machines' layouts (tools/SchedulerPolicyTest).

  Among the idle processors a thread may use, in this order of weight:

    1. the kind of core it wants (Kernel.CorePreference: interactive
       and important work the fast cores of a hybrid processor, the
       Idle and Background classes and low-importance threads the
       efficient ones);
    2. a core with every hardware thread idle, over an idle SMT sibling
       of a busy core (the sibling shares the core's execution units);
    3. the processor making it ready, when that one is idle and awake (a
       device's interrupt or deferred call that came on its idle
       thread): it runs the thread as soon as the call ends, where any
       other idle processor must first leave its idle state - an
       inter-processor interrupt and the state's exit latency, tens of
       microseconds from a deep C-state, more in a virtual machine
       (the wake of a user-mode driver's host by its device's report);
    4. the processor it ran on last, more so while it is cache hot
       (it ran there within CacheHotNanoseconds);
    5. one sharing the level 2 cache with that processor, then the
       level 3, then its memory node.

  Taking work from another processor (stealing) goes to the nearest
  first, by the same sharing (StealDistance).
}
unit Kernel.PlacementPolicy;

{$mode objfpc}

interface

const
  { A thread that ran on a processor this recently still has its data
    in that processor's caches. }
  CacheHotNanoseconds = QWord(1000) * 1000;

  { What kind of core a thread wants. }
  CorePreferenceAny = 0;
  CorePreferencePerformance = 1;
  CorePreferenceEfficient = 2;

  { Kinds of core (as Kernel.TopologyDefinitions). }
  PlacementCoreUnknown = 0;
  PlacementCorePerformance = 1;
  PlacementCoreEfficient = 2;

  { StealDistance results. }
  DistanceSameCore = 0;
  DistanceSameLevel2 = 1;
  DistanceSameLevel3 = 2;
  DistanceSameNode = 3;
  DistanceRemote = 4;

type
  { What placement knows of one candidate processor. }
  TPlacementCandidate = record
    { Every hardware thread of its core idle (itself included). }
    WholeCoreIdle: Boolean;
    { The processor placing the thread, idle (on its idle thread, in an
      interrupt or deferred call): awake already. }
    IsAwakeWaker: Boolean;
    IsLastProcessor: Boolean;
    { The thread ran on its last processor within CacheHotNanoseconds. }
    LastIsHot: Boolean;
    SharesLevel2WithLast: Boolean;
    SharesLevel3WithLast: Boolean;
    SharesNodeWithLast: Boolean;
    CoreType: LongWord;
  end;

{ How good a place Candidate is for a thread wanting Preference: the
  highest wins (ties go to the processor looked at first). }
function PlacementScore(const Candidate: TPlacementCandidate; Preference: LongWord): LongInt;

{ How far a steal goes, by what the two processors share. }
function StealDistance(SameCore, SameLevel2, SameLevel3, SameNode: Boolean): LongWord;

{ Whether a hot thread is better left where it is: True while it ran
  there less than CacheHotNanoseconds before Now. }
function ThreadIsCacheHot(LastRanUntil, Now: QWord): Boolean;

{ Hybrid processors: the kind of core a thread of base priority Base,
  running at Current, wants. Real-time and boosted (interactive)
  threads, and those of the Interactive class and above (base 10 or
  more), the fast cores; the Idle and Background classes (base 6 or
  less) the efficient ones; the rest either. Quality of service (a
  thread's own level, Kernel.ThreadQos) refines it: QosPreference is
  what its level asks for, CorePreferenceAny for nothing. }
function CorePreferenceFor(Base, Current: LongWord; QosPreference: LongWord): LongWord;

{ A thread that used up its time slice on a core of kind Here, wanting
  Preference: the kind of core it should move to if one of those is
  idle (PlacementCoreUnknown: stay). A busy thread on an efficient core
  moves up to a fast one that freed, unless it wants an efficient core;
  one wanting an efficient core moves down from a fast one. }
function CoreTypeToMoveTo(Here, Preference: LongWord): LongWord;

implementation

const
  WeightPreferredCore = 256;
  WeightWholeCoreIdle = 64;
  { More than the last processor hot with all it shares (16 + 32 + 8 +
    4 + 2). }
  WeightAwakeWaker = 64;
  WeightHotLast = 32;
  WeightLast = 16;
  WeightLevel2 = 8;
  WeightLevel3 = 4;
  WeightNode = 2;

function PlacementScore(const Candidate: TPlacementCandidate; Preference: LongWord): LongInt;
begin
  Result := 0;
  if ((Preference = CorePreferencePerformance) and (Candidate.CoreType = PlacementCorePerformance)) or
     ((Preference = CorePreferenceEfficient) and (Candidate.CoreType = PlacementCoreEfficient)) then
    Inc(Result, WeightPreferredCore);
  if Candidate.WholeCoreIdle then
    Inc(Result, WeightWholeCoreIdle);
  if Candidate.IsAwakeWaker then
    Inc(Result, WeightAwakeWaker);
  if Candidate.IsLastProcessor then
  begin
    Inc(Result, WeightLast);
    if Candidate.LastIsHot then
      Inc(Result, WeightHotLast);
  end;
  if Candidate.SharesLevel2WithLast then
    Inc(Result, WeightLevel2);
  if Candidate.SharesLevel3WithLast then
    Inc(Result, WeightLevel3);
  if Candidate.SharesNodeWithLast then
    Inc(Result, WeightNode);
end;

function StealDistance(SameCore, SameLevel2, SameLevel3, SameNode: Boolean): LongWord;
begin
  if SameCore then
    Result := DistanceSameCore
  else if SameLevel2 then
    Result := DistanceSameLevel2
  else if SameLevel3 then
    Result := DistanceSameLevel3
  else if SameNode then
    Result := DistanceSameNode
  else
    Result := DistanceRemote;
end;

function CorePreferenceFor(Base, Current: LongWord; QosPreference: LongWord): LongWord;
const
  LowestRealTime = 16;
  InteractiveBase = 10;
  BackgroundBase = 6;
begin
  if Current >= LowestRealTime then
    Exit(CorePreferencePerformance);
  if QosPreference <> CorePreferenceAny then
    Exit(QosPreference);
  if (Current > Base) or (Base >= InteractiveBase) then
    Exit(CorePreferencePerformance);
  if Base <= BackgroundBase then
    Exit(CorePreferenceEfficient);
  Result := CorePreferenceAny;
end;

function CoreTypeToMoveTo(Here, Preference: LongWord): LongWord;
begin
  Result := PlacementCoreUnknown;
  if (Here = PlacementCoreEfficient) and (Preference <> CorePreferenceEfficient) then
    Result := PlacementCorePerformance
  else if (Here = PlacementCorePerformance) and (Preference = CorePreferenceEfficient) then
    Result := PlacementCoreEfficient;
end;

function ThreadIsCacheHot(LastRanUntil, Now: QWord): Boolean;
begin
  Result := (LastRanUntil <> 0) and (Now >= LastRanUntil) and (Now - LastRanUntil < CacheHotNanoseconds);
end;

end.
