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
  The processor layout rules on the host: sets of processors
  (Kernel.ProcessorSets), CPUID decoding (Kernel.CpuidTopology) with the
  tables of an Intel Alder Lake-P laptop processor (6 performance cores
  with SMT, 8 efficient cores in two clusters sharing a level 2 each)
  and an AMD Zen 3 desktop processor (two core complexes of six cores,
  each sharing a level 3), placement (Kernel.PlacementPolicy) and fair
  share by capacity (Kernel.FairShare).
}
unit TopologyChecks;

{$mode objfpc}

interface

type
  TCheckRoutine = procedure(Condition: Boolean; const What: string);

procedure RunTopologyChecks(Check: TCheckRoutine);

implementation

uses
  SysUtils,
  Kernel.ProcessorSets,
  Kernel.TopologyDefinitions,
  Kernel.CpuidTopology,
  Kernel.PlacementPolicy,
  Kernel.FairShare;

var
  Check: TCheckRoutine;

procedure CheckSets;
var
  Processors: TProcessorSet;
begin
  Processors := EmptyProcessorSet;
  Check(ProcessorSetIsEmpty(Processors), 'an empty set is empty');
  IncludeProcessor(Processors, 0);
  IncludeProcessor(Processors, 63);
  IncludeProcessor(Processors, 64);
  IncludeProcessor(Processors, 255);
  Check(ProcessorSetCount(Processors) = 4, 'four processors in the set');
  Check(ProcessorSetHas(Processors, 64) and ProcessorSetHas(Processors, 255), 'processors past 64 are kept');
  Check(not ProcessorSetHas(Processors, 256), 'no processor past the limit');
  Check(NextProcessorInSet(Processors, 1) = 63, 'the next processor from 1 is 63');
  Check(NextProcessorInSet(Processors, 65) = 255, 'the next processor from 65 is 255');
  ExcludeProcessor(Processors, 255);
  Check(NextProcessorInSet(Processors, 65) = -1, 'none after 64 once 255 is gone');
  Check(ProcessorSetIsFull(ProcessorSetFromBits(High(QWord))), 'every bit of the old mask means every processor');
  Check(ProcessorSetLowBits(ProcessorSetFromBits(5)) = 5, 'an old mask converts both ways');
  Check(not ProcessorSetsIntersect(ProcessorSetOf(3), ProcessorSetOf(200)), 'disjoint sets');
  Check(ProcessorSetsEqual(ProcessorSetAnd(ProcessorSetOf(200), FullProcessorSet), ProcessorSetOf(200)),
    'and with every processor keeps the set');
  Check(ParseProcessorList('2-3,6', Processors) and (ProcessorSetCount(Processors) = 3) and
    ProcessorSetHas(Processors, 6) and not ProcessorSetHas(Processors, 4), 'a list "2-3,6"');
  Check(ParseProcessorList('255', Processors) and ProcessorSetHas(Processors, 255), 'the last processor');
  Check(not ParseProcessorList('3-1', Processors), 'a backwards range is refused');
  Check(not ParseProcessorList('256', Processors), 'past the limit is refused');
  Check(not ParseProcessorList('1,,2', Processors), 'an empty item is refused');
end;

{ --- CPUID tables ---------------------------------------------------- }

type
  TFakeProcessor = record
    Amd: Boolean;
    ApicId: LongWord;
    Efficient: Boolean;
  end;
  PFakeProcessor = ^TFakeProcessor;

function Registers(Eax, Ebx, Ecx, Edx: LongWord): TCpuidRegisters;
begin
  Result.Eax := Eax;
  Result.Ebx := Ebx;
  Result.Ecx := Ecx;
  Result.Edx := Edx;
end;

{ A cache leaf entry: Level, Type (1 data, 2 instruction, 3 unified),
  logical processors sharing it, and its size as ways x line x sets. }
function CacheEntry(Level, Kind, Sharing, Ways, LineSize, Sets: LongWord): TCpuidRegisters;
begin
  Result := Registers(Kind or (Level shl 5) or ((Sharing - 1) shl 14),
    (Ways - 1) shl 22 or (LineSize - 1), Sets - 1, 0);
end;

{ Alder Lake-P (i7-12700H style): x2APIC ids 0-11 for the six
  performance cores (two threads each, ids 2n and 2n+1 in steps of 8
  per core as the real part numbers them: 0,1, 8,9, ... 40,41), 48-62
  (even) for the efficient cores; level 2 1.25 MiB per performance
  core, 2 MiB per cluster of four efficient cores; level 3 24 MiB for
  all. }
function AlderLake(Leaf, Subleaf: LongWord; Context: Pointer): TCpuidRegisters;
var
  Fake: PFakeProcessor;
begin
  Fake := PFakeProcessor(Context);
  Result := Registers(0, 0, 0, 0);
  case Leaf of
    0: Result := Registers($20, $756E6547, $6C65746E, $49656E69);
    1: Result := Registers($906A3, (Fake^.ApicId shl 24) or (128 shl 16), 0, 1 shl 28);
    4:
      if Fake^.Efficient then
        case Subleaf of
          0: Result := CacheEntry(1, 1, 2, 8, 64, 64);
          1: Result := CacheEntry(1, 2, 2, 8, 64, 128);
          2: Result := CacheEntry(2, 3, 8, 16, 64, 2048);
          3: Result := CacheEntry(3, 3, 128, 12, 64, 32768);
        end
      else
        case Subleaf of
          0: Result := CacheEntry(1, 1, 2, 12, 64, 64);
          1: Result := CacheEntry(1, 2, 2, 8, 64, 64);
          2: Result := CacheEntry(2, 3, 2, 10, 64, 2048);
          3: Result := CacheEntry(3, 3, 128, 12, 64, 32768);
        end;
    7: Result := Registers(0, 0, 0, 1 shl 15);
    $1A:
      if Fake^.Efficient then
        Result := Registers($20000001, 0, 0, 0)
      else
        Result := Registers($40000001, 0, 0, 0);
    $1F, $0B:
      case Subleaf of
        0: Result := Registers(1, 2, (1 shl 8) or Subleaf, Fake^.ApicId);
        1: Result := Registers(7, 20, (2 shl 8) or Subleaf, Fake^.ApicId);
      else
        Result := Registers(0, 0, Subleaf, Fake^.ApicId);
      end;
    LongWord($80000000): Result := Registers($80000008, 0, 0, 0);
  end;
end;

{ Zen 3 (Ryzen 9 5900X style): two complexes of six cores with two
  threads, x2APIC ids 0-11 and 16-27; level 2 512 KiB per core, level 3
  32 MiB per complex. Caches from 8000_001Dh. }
function ZenThree(Leaf, Subleaf: LongWord; Context: Pointer): TCpuidRegisters;
var
  Fake: PFakeProcessor;
begin
  Fake := PFakeProcessor(Context);
  Result := Registers(0, 0, 0, 0);
  case Leaf of
    0: Result := Registers($10, $68747541, $444D4163, $69746E65);
    1: Result := Registers($A20F10, (Fake^.ApicId shl 24) or (32 shl 16), 0, 1 shl 28);
    $0B:
      case Subleaf of
        0: Result := Registers(1, 2, (1 shl 8) or Subleaf, Fake^.ApicId);
        1: Result := Registers(5, 24, (2 shl 8) or Subleaf, Fake^.ApicId);
      else
        Result := Registers(0, 0, Subleaf, Fake^.ApicId);
      end;
    LongWord($80000000): Result := Registers($80000021, 0, 0, 0);
    LongWord($80000001): Result := Registers(0, 0, 1 shl 22, 0);
    LongWord($8000001D):
      case Subleaf of
        0: Result := CacheEntry(1, 1, 2, 8, 64, 64);
        1: Result := CacheEntry(1, 2, 2, 8, 64, 64);
        2: Result := CacheEntry(2, 3, 2, 8, 64, 1024);
        3: Result := CacheEntry(3, 3, 12, 16, 64, 32768);
      end;
  end;
end;

function Decode(Query: TCpuidQuery; Amd: Boolean; ApicId: LongWord; Efficient: Boolean): TRawProcessorTopology;
var
  Fake: TFakeProcessor;
begin
  Fake.Amd := Amd;
  Fake.ApicId := ApicId;
  Fake.Efficient := Efficient;
  DecodeCpuidTopology(Query, @Fake, Result);
end;

procedure CheckAlderLake;
var
  First, Sibling, OtherCore, Efficient, SameCluster, OtherCluster: TRawProcessorTopology;
begin
  First := Decode(@AlderLake, False, 8, False);
  Sibling := Decode(@AlderLake, False, 9, False);
  OtherCore := Decode(@AlderLake, False, 16, False);
  Efficient := Decode(@AlderLake, False, 48, True);
  SameCluster := Decode(@AlderLake, False, 54, True);
  OtherCluster := Decode(@AlderLake, False, 56, True);
  Check(First.CoreKey = Sibling.CoreKey, 'Alder Lake: SMT siblings share a core');
  Check((First.ThreadInCore = 0) and (Sibling.ThreadInCore = 1), 'Alder Lake: siblings numbered 0 and 1');
  Check(First.CoreKey <> OtherCore.CoreKey, 'Alder Lake: performance cores are apart');
  Check(First.ThreadsPerCore = 2, 'Alder Lake: two threads per core');
  Check(First.PackageKey = Efficient.PackageKey, 'Alder Lake: one package');
  Check(First.CoreType = CoreTypePerformance, 'Alder Lake: a performance core says so');
  Check(Efficient.CoreType = CoreTypeEfficient, 'Alder Lake: an efficient core says so');
  Check(First.Level2Key = Sibling.Level2Key, 'Alder Lake: siblings share their level 2');
  Check(First.Level2Key <> OtherCore.Level2Key, 'Alder Lake: performance cores have their own level 2');
  Check(Efficient.Level2Key = SameCluster.Level2Key, 'Alder Lake: an efficient cluster shares a level 2');
  Check(Efficient.Level2Key <> OtherCluster.Level2Key, 'Alder Lake: the two efficient clusters are apart');
  Check(First.Level3Key = OtherCluster.Level3Key, 'Alder Lake: every core shares the level 3');
  Check(First.Level2KiB = 1280, Format('Alder Lake: performance level 2 of 1280 KiB (%d)', [First.Level2KiB]));
  Check(Efficient.Level2KiB = 2048, Format('Alder Lake: efficient level 2 of 2048 KiB (%d)', [Efficient.Level2KiB]));
  Check(First.Level3KiB = 24576, Format('Alder Lake: level 3 of 24 MiB (%d KiB)', [First.Level3KiB]));
end;

procedure CheckZenThree;
var
  First, Sibling, SameComplex, OtherComplex: TRawProcessorTopology;
begin
  First := Decode(@ZenThree, True, 0, False);
  Sibling := Decode(@ZenThree, True, 1, False);
  SameComplex := Decode(@ZenThree, True, 10, False);
  OtherComplex := Decode(@ZenThree, True, 16, False);
  Check(First.CoreKey = Sibling.CoreKey, 'Zen 3: SMT siblings share a core');
  Check(First.CoreType = CoreTypeUnknown, 'Zen 3: no core types');
  Check(First.Level2Key <> SameComplex.Level2Key, 'Zen 3: a level 2 per core');
  Check(First.Level3Key = SameComplex.Level3Key, 'Zen 3: a complex shares its level 3');
  Check(First.Level3Key <> OtherComplex.Level3Key, 'Zen 3: the two complexes have their own level 3');
  Check(First.PackageKey = OtherComplex.PackageKey, 'Zen 3: one package');
  Check(First.Level3KiB = 32768, Format('Zen 3: level 3 of 32 MiB (%d KiB)', [First.Level3KiB]));
end;

{ --- Placement ------------------------------------------------------- }

function Candidate(WholeCoreIdle, IsLast, Hot, Level2, Level3, Node: Boolean; CoreType: LongWord): TPlacementCandidate;
begin
  Result := Default(TPlacementCandidate);
  Result.WholeCoreIdle := WholeCoreIdle;
  Result.IsLastProcessor := IsLast;
  Result.LastIsHot := Hot;
  Result.SharesLevel2WithLast := Level2;
  Result.SharesLevel3WithLast := Level3;
  Result.SharesNodeWithLast := Node;
  Result.CoreType := CoreType;
end;

procedure CheckPlacement;
var
  Awake: TPlacementCandidate;
begin
  Awake := Candidate(True, False, False, False, True, True, 0);
  Awake.IsAwakeWaker := True;
  Check(PlacementScore(Awake, CorePreferenceAny) >
    PlacementScore(Candidate(True, True, True, True, True, True, 0), CorePreferenceAny),
    'the idle processor waking it (awake in an interrupt) beats the hot last one, halted');
  Awake.CoreType := PlacementCoreEfficient;
  Check(PlacementScore(Awake, CorePreferencePerformance) <
    PlacementScore(Candidate(True, False, False, False, True, True, PlacementCorePerformance), CorePreferencePerformance),
    'but not a fast core the thread wants');
  Check(PlacementScore(Candidate(True, False, False, False, True, True, 0), CorePreferenceAny) >
    PlacementScore(Candidate(False, True, True, True, True, True, 0), CorePreferenceAny),
    'a wholly idle core beats the hot last processor whose sibling is busy');
  Check(PlacementScore(Candidate(True, True, True, True, True, True, 0), CorePreferenceAny) >
    PlacementScore(Candidate(True, False, False, True, True, True, 0), CorePreferenceAny),
    'the last processor wins among wholly idle cores');
  Check(PlacementScore(Candidate(True, False, False, True, True, True, 0), CorePreferenceAny) >
    PlacementScore(Candidate(True, False, False, False, True, True, 0), CorePreferenceAny),
    'sharing the level 2 beats sharing only the level 3');
  Check(PlacementScore(Candidate(True, False, False, False, True, True, 0), CorePreferenceAny) >
    PlacementScore(Candidate(True, False, False, False, False, True, 0), CorePreferenceAny),
    'sharing the level 3 beats sharing only the node');
  Check(PlacementScore(Candidate(True, False, False, False, False, True, 0), CorePreferenceAny) >
    PlacementScore(Candidate(True, False, False, False, False, False, 0), CorePreferenceAny),
    'the same node beats another');
  Check(PlacementScore(Candidate(False, False, False, False, False, False, PlacementCorePerformance),
    CorePreferencePerformance) >
    PlacementScore(Candidate(True, True, True, True, True, True, PlacementCoreEfficient), CorePreferencePerformance),
    'a thread wanting a fast core takes one over a warm efficient core');
  Check(PlacementScore(Candidate(False, False, False, False, False, False, PlacementCoreEfficient),
    CorePreferenceEfficient) >
    PlacementScore(Candidate(True, True, True, True, True, True, PlacementCorePerformance), CorePreferenceEfficient),
    'a background thread takes an efficient core');
  Check(StealDistance(True, True, True, True) < StealDistance(False, True, True, True), 'a sibling is nearest');
  Check(StealDistance(False, False, True, True) < StealDistance(False, False, False, True),
    'a level 3 sharer is nearer than the node');
  Check(StealDistance(False, False, False, True) < StealDistance(False, False, False, False),
    'the node is nearer than another');
  Check(ThreadIsCacheHot(1000000, 1500000), 'half a millisecond after: cache hot');
  Check(not ThreadIsCacheHot(1000000, 3000000), 'two milliseconds after: cold');
  Check(not ThreadIsCacheHot(0, 100), 'never ran: cold');
end;

{ Hybrid placement on Alder Lake layouts: PerformanceCores cores with
  two threads, then EfficientCores single-thread cores; Busy[N] says
  processor N runs something. The processor placement picks. }
function PickOnHybrid(PerformanceCores, EfficientCores: Integer; const Busy: array of Boolean;
  Preference: LongWord): Integer;
var
  Index, Count: Integer;
  Score, Best: LongInt;
  C: TPlacementCandidate;
  IsPerformance: Boolean;
  SiblingBusy: Boolean;
begin
  Result := -1;
  Best := Low(LongInt);
  Count := PerformanceCores * 2 + EfficientCores;
  for Index := 0 to Count - 1 do
  begin
    if Busy[Index] then
      Continue;
    IsPerformance := Index < PerformanceCores * 2;
    SiblingBusy := IsPerformance and Busy[Index xor 1];
    C := Candidate(not SiblingBusy, False, False, False, True, True, 0);
    if IsPerformance then
      C.CoreType := PlacementCorePerformance
    else
      C.CoreType := PlacementCoreEfficient;
    Score := PlacementScore(C, Preference);
    if Score > Best then
    begin
      Best := Score;
      Result := Index;
    end;
  end;
end;

procedure CheckHybrid;
var
  Busy: array[0..19] of Boolean;
  Index: Integer;
  Picked: Integer;
begin
  Check(CorePreferenceFor(8, 8, CorePreferenceAny) = CorePreferenceAny, 'an ordinary thread wants any core');
  Check(CorePreferenceFor(8, 14, CorePreferenceAny) = CorePreferencePerformance, 'a boosted thread wants a fast core');
  Check(CorePreferenceFor(10, 10, CorePreferenceAny) = CorePreferencePerformance,
    'the Interactive class wants a fast core');
  Check(CorePreferenceFor(4, 4, CorePreferenceAny) = CorePreferenceEfficient, 'the Idle class wants an efficient core');
  Check(CorePreferenceFor(6, 6, CorePreferenceAny) = CorePreferenceEfficient,
    'the Background class wants an efficient core');
  Check(CorePreferenceFor(20, 20, CorePreferenceEfficient) = CorePreferencePerformance, 'real-time wants a fast core');
  Check(CorePreferenceFor(8, 8, CorePreferenceEfficient) = CorePreferenceEfficient, 'a low service level wins over the class');
  Check(CoreTypeToMoveTo(PlacementCoreEfficient, CorePreferenceAny) = PlacementCorePerformance,
    'a busy thread on an efficient core moves up');
  Check(CoreTypeToMoveTo(PlacementCoreEfficient, CorePreferenceEfficient) = PlacementCoreUnknown,
    'a background thread stays on an efficient core');
  Check(CoreTypeToMoveTo(PlacementCorePerformance, CorePreferenceEfficient) = PlacementCoreEfficient,
    'a background thread moves down from a fast core');
  Check(CoreTypeToMoveTo(PlacementCorePerformance, CorePreferenceAny) = PlacementCoreUnknown,
    'an ordinary thread stays on a fast core');
  Check(CoreTypeToMoveTo(PlacementCoreUnknown, CorePreferencePerformance) = PlacementCoreUnknown,
    'nothing moves on a machine without core types');

  { 6 + 8 (the user's laptop): all idle. }
  for Index := 0 to High(Busy) do
    Busy[Index] := False;
  Picked := PickOnHybrid(6, 8, Busy, CorePreferencePerformance);
  Check((Picked >= 0) and (Picked < 12), Format('6+8: an interactive thread gets a fast core (%d)', [Picked]));
  Picked := PickOnHybrid(6, 8, Busy, CorePreferenceEfficient);
  Check(Picked >= 12, Format('6+8: a background thread gets an efficient core (%d)', [Picked]));
  { Every fast core's first thread busy: an interactive thread still
    prefers a fast core's free sibling over an efficient core; with all
    fast threads busy it takes an efficient core rather than wait. }
  for Index := 0 to 5 do
    Busy[Index * 2] := True;
  Picked := PickOnHybrid(6, 8, Busy, CorePreferencePerformance);
  Check((Picked >= 0) and (Picked < 12) and Odd(Picked), Format('6+8: a fast core''s sibling first (%d)', [Picked]));
  Picked := PickOnHybrid(6, 8, Busy, CorePreferenceAny);
  Check(Picked >= 12, Format('6+8: an ordinary thread takes a wholly idle efficient core over a busy core''s sibling (%d)', [Picked]));
  for Index := 0 to 11 do
    Busy[Index] := True;
  Picked := PickOnHybrid(6, 8, Busy, CorePreferencePerformance);
  Check(Picked >= 12, Format('6+8: with the fast cores busy an efficient core takes the work (%d)', [Picked]));

  { 2 + 8. }
  for Index := 0 to High(Busy) do
    Busy[Index] := False;
  Picked := PickOnHybrid(2, 8, Busy, CorePreferencePerformance);
  Check((Picked >= 0) and (Picked < 4), Format('2+8: an interactive thread gets a fast core (%d)', [Picked]));
  Picked := PickOnHybrid(2, 8, Busy, CorePreferenceEfficient);
  Check(Picked >= 4, Format('2+8: a background thread gets an efficient core (%d)', [Picked]));
end;

procedure CheckCapacity;
begin
  { Four cores with two threads: capacity 4 x 1.5 = 6 processors. }
  Check(FairSharePenaltyForCapacity(3000, 6000) = 0, 'three of six processors'' worth: no penalty');
  Check(FairSharePenaltyForCapacity(3600, 6000) = 1, 'over half the capacity: one level');
  Check(FairSharePenaltyForCapacity(6000, 6000) = 2, 'all of it: two levels');
  Check(FairSharePenaltyForCapacity(1000, 1000) = 0, 'one processor kept busy on one: no penalty');
  Check(FairSharePenalty(3600, 8) = FairSharePenaltyForCapacity(3600, 8000), 'counted processors are whole ones');
end;

procedure RunTopologyChecks(Check: TCheckRoutine);
begin
  TopologyChecks.Check := Check;
  CheckSets;
  CheckAlderLake;
  CheckZenThree;
  CheckPlacement;
  CheckHybrid;
  CheckCapacity;
end;

end.
