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
  The processors' layout: which share a package, a core (SMT siblings),
  a level 2 or level 3 cache, a memory node (NUMA); each one's kind of
  core and capacity on hybrid processors.

  Each processor describes itself as it starts (DescribeThisProcessor:
  Kernel.Arch.ProcessorTopology, CPUID or the device tree), with the
  hardware's own numbers as keys; the keys of every processor known so
  far are then turned into small ids (0, 1, ... in processor order) and
  sets of the processors sharing each thing, which the scheduler reads
  without locks (Kernel.ReadyQueues: placement and stealing; fair share
  capacities; idle states). Memory nodes come from ACPI's SRAT and SLIT
  (Firmware.AcpiNuma) or the device tree's numa-node-id.

  Written only as processors arrive (under LayoutLock), read by anyone:
  a reader may see a processor's place a moment before its sets are
  complete, which only makes a placement less good, never wrong.
}
unit Kernel.ProcessorTopology;

{$mode objfpc}

interface

uses
  Abi.SystemCalls,
  Kernel.ProcessorSets,
  Kernel.TopologyDefinitions;

const
  { The fastest processor's capacity. }
  FullCapacity = 1024;

type
  TProcessorPlace = record
    Known: Boolean;
    Raw: TRawProcessorTopology;
    PackageId: LongWord;
    CoreId: LongWord;
    Level2Group: LongWord;
    Level3Group: LongWord;
    NumaNode: LongWord;
    CoreType: LongWord;
    Capacity: LongWord;
    ThreadsInCore: LongWord;
    { From the hardware feedback table (0-255; 0 and 0 without one). }
    FeedbackPerformance: LongWord;
    FeedbackEfficiency: LongWord;
    CoreSiblings: TProcessorSet;
    Level2Sharers: TProcessorSet;
    Level3Sharers: TProcessorSet;
    NodeMembers: TProcessorSet;
  end;
  PProcessorPlace = ^TProcessorPlace;

{ Reads the memory nodes; before the other processors start. }
procedure InitializeProcessorTopology;
{ Called by each processor as it starts, on itself. }
procedure DescribeThisProcessor(Index: LongWord);
{ The place of processor Index (never nil: an unknown one has a place of
  its own, alone in everything). }
function PlaceOf(Index: LongWord): PProcessorPlace; inline;
{ The processors' capacity for fair share, in thousandths of a
  processor: each core's first hardware thread counts whole, each
  further SMT sibling half (they share one core). }
function EffectiveCapacityThousandths: QWord;
{ Whether every other hardware thread of processor Index's core runs
  its idle thread. }
function CoreSiblingsIdle(Index: LongWord): Boolean;
{ True if the machine has fast and efficient cores. }
function HasHybridCores: Boolean;
{ Whether capacities come from the hardware feedback table, and reads it
  again (it changed: Power.HardwareFeedback looks). }
function UsesHardwareFeedback: Boolean;
procedure RefreshHardwareFeedback;
{ Writes the layout to the boot log. }
procedure WriteProcessorTopology;
{ CallGetProcessorTopology and CallGetNumaNodes: as many records as
  fit; the number there are. }
function DescribeTopology(Records: PAbiProcessorTopology; Capacity: LongWord): LongWord;
function DescribeNumaNodes(Records: PAbiNumaNode; Capacity: LongWord): LongWord;

implementation

uses
  Runtime.Text,
  Runtime.Memory,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.Processors,
  Kernel.Arch.ProcessorTopology,
  Kernel.ProcessorIsolation,
  Hal.HardwareFeedback,
  Firmware.AcpiNuma,
  Debug.Output;

var
  Places: array[0..MaximumProcessors - 1] of TProcessorPlace;
  { Scratch for RebuildLayout (LayoutLock). }
  PackageIds, CoreIds, Level2Ids, Level3Ids: array[0..MaximumProcessors - 1] of LongWord;
  LayoutLock: TSpinLock;
  CapacityThousandths: QWord = 1000;
  Hybrid: Boolean = False;
  Feedback: Boolean = False;

function PlaceOf(Index: LongWord): PProcessorPlace; inline;
begin
  if Index >= MaximumProcessors then
    Index := 0;
  Result := @Places[Index];
end;

procedure InitializeProcessorTopology;
begin
  InitializeSpinLock(LayoutLock);
  ReadAcpiNumaLayout;
end;

function KeyOf(const Raw: TRawProcessorTopology; Field: Integer): LongWord;
begin
  case Field of
    0: Result := Raw.PackageKey;
    1: Result := Raw.CoreKey;
    2: Result := Raw.Level2Key;
  else
    Result := Raw.Level3Key;
  end;
end;

{ Gives every known processor a small id for its key of Field: the id
  of the first earlier processor with the same key, else the next one
  (ids follow the order of first appearance). }
procedure AssignIds(Field: Integer; var Ids: array of LongWord);
var
  Index, Earlier: LongWord;
  Key: LongWord;
  NextId: LongWord;
  Found: Boolean;
begin
  NextId := 0;
  for Index := 0 to MaximumProcessors - 1 do
  begin
    Ids[Index] := TopologyNotKnown;
    if not Places[Index].Known then
      Continue;
    Key := KeyOf(Places[Index].Raw, Field);
    if Key = TopologyNotKnown then
      Continue;
    Found := False;
    Earlier := 0;
    while Earlier < Index do
    begin
      if Places[Earlier].Known and (KeyOf(Places[Earlier].Raw, Field) = Key) then
      begin
        Ids[Index] := Ids[Earlier];
        Found := True;
        Break;
      end;
      Inc(Earlier);
    end;
    if not Found then
    begin
      Ids[Index] := NextId;
      Inc(NextId);
    end;
  end;
end;

function LowestCapacityHint: LongWord;
var
  Index: LongWord;
begin
  Result := High(LongWord);
  for Index := 0 to MaximumProcessors - 1 do
    if Places[Index].Known and (Places[Index].Raw.CapacityHint > 0) and
       (Places[Index].Raw.CapacityHint < Result) then
      Result := Places[Index].Raw.CapacityHint;
end;

{ The memory node of a processor: the SRAT's, else the device tree's. }
function NodeOfProcessor(const Raw: TRawProcessorTopology): LongWord;
begin
  Result := NumaNodeOfApicId(Raw.HardwareId);
  if Result = NoNumaNode then
    Result := Raw.NodeHint;
  if (Result = TopologyNotKnown) or (Result >= MaximumNumaNodes) then
    Result := 0;
end;

{ Recomputes every known processor's ids, sets and capacity (LayoutLock
  held). }
procedure RebuildLayout;
var
  Index, Other: LongWord;
  Place: PProcessorPlace;
  HighestHint: LongWord;
  HasCoreTypes: Boolean;
  Total: QWord;
  FirstOfCore: Boolean;
  HighestFeedback: LongWord;
begin
  AssignIds(0, PackageIds);
  AssignIds(1, CoreIds);
  AssignIds(2, Level2Ids);
  AssignIds(3, Level3Ids);
  HighestHint := 0;
  HasCoreTypes := False;
  for Index := 0 to MaximumProcessors - 1 do
    if Places[Index].Known then
    begin
      if Places[Index].Raw.CapacityHint > HighestHint then
        HighestHint := Places[Index].Raw.CapacityHint;
      if Places[Index].Raw.CoreType <> CoreTypeUnknown then
        HasCoreTypes := True;
    end;
  for Index := 0 to MaximumProcessors - 1 do
  begin
    Place := @Places[Index];
    if not Place^.Known then
      Continue;
    Place^.PackageId := PackageIds[Index];
    if Place^.PackageId = TopologyNotKnown then
      Place^.PackageId := 0;
    { A processor that did not say its core has one of its own. }
    Place^.CoreId := CoreIds[Index];
    if Place^.CoreId = TopologyNotKnown then
      Place^.CoreId := 1000000 + Index;
    { A level 2 nobody described is the core's own; a level 3, the
      package's (the sets below). }
    Place^.Level2Group := Level2Ids[Index];
    Place^.Level3Group := Level3Ids[Index];
    Place^.NumaNode := NodeOfProcessor(Place^.Raw);
    Place^.CoreType := Place^.Raw.CoreType;
    if HighestHint > 0 then
    begin
      if Place^.Raw.CapacityHint > 0 then
        Place^.Capacity := QWord(Place^.Raw.CapacityHint) * FullCapacity div HighestHint
      else
        Place^.Capacity := FullCapacity;
    end
    else if HasCoreTypes and (Place^.CoreType = CoreTypeEfficient) then
      { Without the firmware's numbers: an efficient core does about
        three fifths of a performance core's work at the same load
        (Intel's hybrid parts, ARM's little cores somewhat less). }
      Place^.Capacity := FullCapacity * 3 div 5
    else
      Place^.Capacity := FullCapacity;
  end;
  { The hardware feedback table, where there is one, says better: each
    processor's performance capability now (lowered when it runs hot),
    against the highest. }
  HighestFeedback := 0;
  for Index := 0 to MaximumProcessors - 1 do
  begin
    Place := @Places[Index];
    Place^.FeedbackPerformance := 0;
    Place^.FeedbackEfficiency := 0;
    if Place^.Known and (Place^.Raw.FeedbackRow <> TopologyNotKnown) and
       ReadHardwareFeedback(Place^.Raw.PackageKey, Place^.Raw.FeedbackRow, Place^.FeedbackPerformance,
         Place^.FeedbackEfficiency) and (Place^.FeedbackPerformance > HighestFeedback) then
      HighestFeedback := Place^.FeedbackPerformance;
  end;
  Feedback := HighestFeedback > 0;
  if Feedback then
    for Index := 0 to MaximumProcessors - 1 do
    begin
      Place := @Places[Index];
      if not Place^.Known or (Place^.Raw.FeedbackRow = TopologyNotKnown) then
        Continue;
      { 0: the processor asks not to be used now; it keeps a sliver. }
      Place^.Capacity := Place^.FeedbackPerformance * FullCapacity div HighestFeedback;
      if Place^.Capacity = 0 then
        Place^.Capacity := 1;
    end;
  { The sets. }
  for Index := 0 to MaximumProcessors - 1 do
  begin
    Place := @Places[Index];
    if not Place^.Known then
      Continue;
    Place^.CoreSiblings := EmptyProcessorSet;
    Place^.Level2Sharers := EmptyProcessorSet;
    Place^.Level3Sharers := EmptyProcessorSet;
    Place^.NodeMembers := EmptyProcessorSet;
    for Other := 0 to MaximumProcessors - 1 do
    begin
      if not Places[Other].Known then
        Continue;
      if Places[Other].CoreId = Place^.CoreId then
        IncludeProcessor(Place^.CoreSiblings, Other);
      if ((Place^.Level2Group <> TopologyNotKnown) and (Places[Other].Level2Group = Place^.Level2Group)) or
         (Places[Other].CoreId = Place^.CoreId) then
        IncludeProcessor(Place^.Level2Sharers, Other);
      if ((Place^.Level3Group <> TopologyNotKnown) and (Places[Other].Level3Group = Place^.Level3Group)) or
         ((Place^.Level3Group = TopologyNotKnown) and (Places[Other].PackageId = Place^.PackageId)) then
        IncludeProcessor(Place^.Level3Sharers, Other);
      if Places[Other].NumaNode = Place^.NumaNode then
        IncludeProcessor(Place^.NodeMembers, Other);
    end;
    Place^.ThreadsInCore := ProcessorSetCount(Place^.CoreSiblings);
  end;
  { Fair share capacity: a core's first thread whole, siblings half. }
  Total := 0;
  for Index := 0 to MaximumProcessors - 1 do
    if Places[Index].Known then
    begin
      FirstOfCore := NextProcessorInSet(Places[Index].CoreSiblings, 0) = LongInt(Index);
      if FirstOfCore then
        Inc(Total, 1000)
      else
        Inc(Total, 500);
    end;
  if Total = 0 then
    Total := 1000;
  CapacityThousandths := Total;
  Hybrid := HasCoreTypes or ((HighestHint > 0) and (HighestHint <> LowestCapacityHint));
end;


procedure DescribeThisProcessor(Index: LongWord);
var
  Raw: TRawProcessorTopology;
  PreviousLevel: TPriorityLevel;
begin
  if Index >= MaximumProcessors then
    Exit;
  ArchReadProcessorTopology(Raw);
  { The package's feedback table, by its first processor. }
  if Raw.FeedbackRow <> TopologyNotKnown then
    if not StartHardwareFeedbackOnThisProcessor(Raw.PackageKey) then
      Raw.FeedbackRow := TopologyNotKnown;
  PreviousLevel := AcquireSpinLock(LayoutLock);
  Places[Index].Raw := Raw;
  Places[Index].Known := True;
  RebuildLayout;
  ReleaseSpinLock(LayoutLock, PreviousLevel);
end;

function EffectiveCapacityThousandths: QWord;
begin
  Result := CapacityThousandths;
end;

function HasHybridCores: Boolean;
begin
  Result := Hybrid;
end;

function UsesHardwareFeedback: Boolean;
begin
  Result := Feedback;
end;

procedure RefreshHardwareFeedback;
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(LayoutLock);
  RebuildLayout;
  ReleaseSpinLock(LayoutLock, PreviousLevel);
end;

function CoreSiblingsIdle(Index: LongWord): Boolean;
var
  Sibling: LongInt;
  Processor: PProcessor;
begin
  Result := True;
  Sibling := NextProcessorInSet(PlaceOf(Index)^.CoreSiblings, 0);
  while Sibling >= 0 do
  begin
    if LongWord(Sibling) <> Index then
    begin
      Processor := ProcessorByIndex(LongWord(Sibling));
      if (Processor <> nil) and Processor^.IsOnline and (Processor^.RunningThread <> Processor^.IdleThread) then
        Exit(False);
    end;
    Sibling := NextProcessorInSet(PlaceOf(Index)^.CoreSiblings, LongWord(Sibling) + 1);
  end;
end;

{ --- Describing it ---------------------------------------------------- }

function CountDistinct(Field: Integer): LongWord;
var
  Index: LongWord;
  Highest: LongWord;
  Value: LongWord;
begin
  Highest := 0;
  Result := 0;
  for Index := 0 to MaximumProcessors - 1 do
    if Places[Index].Known then
    begin
      case Field of
        0: Value := Places[Index].PackageId;
        1: Value := Places[Index].CoreId;
      else
        Value := Places[Index].NumaNode;
      end;
      if (Result = 0) or (Value + 1 > Highest) then
        Highest := Value + 1;
      Result := Highest;
    end;
end;

procedure WriteProcessorTopology;
var
  Index: LongWord;
  Threads: LongWord;
  Performance, Efficient: LongWord;
  Place: PProcessorPlace;
begin
  Threads := 0;
  Performance := 0;
  Efficient := 0;
  for Index := 0 to MaximumProcessors - 1 do
    if Places[Index].Known then
    begin
      Inc(Threads);
      if Places[Index].CoreType = CoreTypePerformance then
        Inc(Performance)
      else if Places[Index].CoreType = CoreTypeEfficient then
        Inc(Efficient);
    end;
  DebugBeginMessage;
  DebugWriteTag('topology');
  DebugWriteDecimal(CountDistinct(0));
  DebugWrite(' packages, ');
  DebugWriteDecimal(CountDistinct(1));
  DebugWrite(' cores, ');
  DebugWriteDecimal(Threads);
  DebugWrite(' threads, ');
  DebugWriteDecimal(NumaNodeCount);
  DebugWrite(' memory nodes (from ');
  DebugWrite(Places[0].Raw.Source);
  DebugWriteLine(')');
  if Hybrid then
  begin
    DebugWrite('  hybrid: ');
    DebugWriteDecimal(Performance);
    DebugWrite(' performance threads, ');
    DebugWriteDecimal(Efficient);
    DebugWrite(' efficient threads; capacities from ');
    if Feedback then
      DebugWriteLine('the hardware feedback table (HFI)')
    else if Places[0].Raw.CapacityHint > 0 then
      DebugWriteLine('the device tree (capacity-dmips-mhz)')
    else
      DebugWriteLine('the core types (efficient at 3/5)');
  end;
  if not ProcessorSetIsEmpty(IsolatedProcessorSet) then
  begin
    DebugWrite('  isolated (isolcpus): ');
    for Index := 0 to MaximumProcessors - 1 do
      if ProcessorIsIsolated(Index) then
      begin
        DebugWriteDecimal(Index);
        DebugWrite(' ');
      end;
    DebugWriteLine('');
  end;
  for Index := 0 to MaximumProcessors - 1 do
  begin
    Place := @Places[Index];
    if not Place^.Known then
      Continue;
    DebugWrite('  processor ');
    DebugWriteDecimal(Index);
    DebugWrite(': id ');
    DebugWriteHex(Place^.Raw.HardwareId, 2);
    DebugWrite(' package ');
    DebugWriteDecimal(Place^.PackageId);
    DebugWrite(' core ');
    DebugWriteDecimal(Place^.CoreId);
    DebugWrite(' thread ');
    DebugWriteDecimal(Place^.Raw.ThreadInCore);
    DebugWrite(' node ');
    DebugWriteDecimal(Place^.NumaNode);
    if Place^.Level2Group <> TopologyNotKnown then
    begin
      DebugWrite(' L2 ');
      DebugWriteDecimal(Place^.Level2Group);
      DebugWrite(' (');
      DebugWriteDecimal(Place^.Raw.Level2KiB);
      DebugWrite(' KiB)');
    end;
    if Place^.Level3Group <> TopologyNotKnown then
    begin
      DebugWrite(' L3 ');
      DebugWriteDecimal(Place^.Level3Group);
      DebugWrite(' (');
      DebugWriteDecimal(Place^.Raw.Level3KiB);
      DebugWrite(' KiB)');
    end;
    if Place^.CoreType = CoreTypePerformance then
      DebugWrite(' performance')
    else if Place^.CoreType = CoreTypeEfficient then
      DebugWrite(' efficient');
    DebugWrite(' capacity ');
    DebugWriteDecimal(Place^.Capacity);
    if Place^.Raw.FeedbackRow <> TopologyNotKnown then
    begin
      DebugWrite(' feedback ');
      DebugWriteDecimal(Place^.FeedbackPerformance);
      DebugWrite('/');
      DebugWriteDecimal(Place^.FeedbackEfficiency);
    end;
    DebugWriteLine('');
  end;
  DebugEndMessage;
end;

function DescribeTopology(Records: PAbiProcessorTopology; Capacity: LongWord): LongWord;
var
  Index: LongWord;
  Place: PProcessorPlace;
  Processor: PProcessor;
  Item: TAbiProcessorTopology;
begin
  Result := ProcessorTotal;
  Index := 0;
  while (Index < ProcessorTotal) and (Index < Capacity) do
  begin
    Place := PlaceOf(Index);
    Processor := ProcessorByIndex(Index);
    ZeroMemory(@Item, SizeOf(Item));
    Item.ProcessorIndex := Index;
    if Place^.Known then
    begin
      Item.HardwareId := Place^.Raw.HardwareId;
      Item.PackageId := Place^.PackageId;
      Item.CoreId := Place^.CoreId;
      Item.ThreadInCore := Place^.Raw.ThreadInCore;
      Item.NumaNode := Place^.NumaNode;
      Item.Level2Group := Place^.Level2Group;
      Item.Level3Group := Place^.Level3Group;
      Item.Level2KiB := Place^.Raw.Level2KiB;
      Item.Level3KiB := Place^.Raw.Level3KiB;
      Item.CoreType := Place^.CoreType;
      Item.Capacity := Place^.Capacity;
      Item.ThreadsInCore := Place^.ThreadsInCore;
    end
    else
    begin
      Item.HardwareId := TopologyUnknown;
      Item.PackageId := TopologyUnknown;
      Item.CoreId := TopologyUnknown;
      Item.NumaNode := TopologyUnknown;
      Item.Level2Group := TopologyUnknown;
      Item.Level3Group := TopologyUnknown;
      Item.Capacity := FullCapacity;
      Item.ThreadsInCore := 1;
    end;
    if (Processor <> nil) and Processor^.IsOnline and not Processor^.SchedulingOffline then
      Item.Online := 1;
    Item.Isolated := Ord(ProcessorIsIsolated(Index));
    Records[Index] := Item;
    Inc(Index);
  end;
end;

function DescribeNumaNodes(Records: PAbiNumaNode; Capacity: LongWord): LongWord;
var
  Node, Other, Index: LongWord;
  Item: TAbiNumaNode;
begin
  Result := NumaNodeCount;
  Node := 0;
  while (Node < NumaNodeCount) and (Node < Capacity) do
  begin
    ZeroMemory(@Item, SizeOf(Item));
    Item.NodeId := Node;
    Item.MemoryBytes := NumaNodeMemoryBytes(Node);
    for Index := 0 to MaximumProcessors - 1 do
      if Places[Index].Known and (Places[Index].NumaNode = Node) then
        Inc(Item.ProcessorCount);
    Other := 0;
    while (Other < NumaNodeCount) and (Other < AbiMaximumNumaNodes) do
    begin
      Item.Distances[Other] := NumaDistance(Node, Other);
      Inc(Other);
    end;
    Records[Node] := Item;
    Inc(Node);
  end;
end;

end.
