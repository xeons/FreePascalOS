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
    3. the processor it ran on last, more so while it is cache hot
       (it ran there within CacheHotNanoseconds);
    4. one sharing the level 2 cache with that processor, then the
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

implementation

const
  WeightPreferredCore = 256;
  WeightWholeCoreIdle = 64;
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

function ThreadIsCacheHot(LastRanUntil, Now: QWord): Boolean;
begin
  Result := (LastRanUntil <> 0) and (Now >= LastRanUntil) and (Now - LastRanUntil < CacheHotNanoseconds);
end;

end.
