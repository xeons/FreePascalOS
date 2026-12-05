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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  The processors' layout as a tree a program can show: packages, the
  cores in each, the hardware threads (processors) of each core, with
  each core's kind (performance or efficient) and capacity, built from
  the kernel's records (CallGetProcessorTopology: one per processor,
  with small ids for the package, core and caches). Also what the
  layout comes to in words ("2 packages, 4 cores, 8 threads"), the
  caches by level, and the processors of one kind of core (an affinity
  dialog's "performance cores only").

  Pure: no system calls, so the host test (SystemPanelsTest) builds
  layouts from made-up records - a hybrid laptop, two packages with SMT.
}
unit SystemPanels.ProcessorLayout;

{$mode objfpc}
{$H+}

interface

uses
  Abi.SystemCalls;

type
  TProcessorIndexArray = array of LongWord;

  TLayoutCore = record
    CoreId: LongWord;
    { ProcessorCoreType*, and the speed against the fastest (1024). }
    CoreType: LongWord;
    Capacity: LongWord;
    { Its hardware threads, in processor order. }
    Processors: TProcessorIndexArray;
  end;

  TLayoutPackage = record
    PackageId: LongWord;
    { The memory node of its first processor (TopologyUnknown: none). }
    NumaNode: LongWord;
    Cores: array of TLayoutCore;
  end;

  TCacheLevelSummary = record
    { How many groups of processors share one, and the size of each
      (the largest seen), in KiB; 0 groups: not known. }
    GroupCount: LongWord;
    SizeKiB: LongWord;
  end;

  TProcessorLayout = record
    Packages: array of TLayoutPackage;
    ProcessorCount: LongWord;
    CoreCount: LongWord;
    OnlineCount: LongWord;
    IsolatedCount: LongWord;
    { Cores and threads of each kind (hybrid processors). }
    PerformanceCores: LongWord;
    EfficientCores: LongWord;
    PerformanceThreads: LongWord;
    EfficientThreads: LongWord;
    NodeCount: LongWord;
    Level2: TCacheLevelSummary;
    Level3: TCacheLevelSummary;
  end;

{ The tree from the kernel's records (in any order). }
function BuildProcessorLayout(const Topology: array of TAbiProcessorTopology): TProcessorLayout;
{ Fast and efficient cores both present. }
function LayoutIsHybrid(const Layout: TProcessorLayout): Boolean;
{ The processors of cores of CoreType, in processor order. }
function ProcessorsOfCoreType(const Layout: TProcessorLayout; CoreType: LongWord): TProcessorIndexArray;
{ "1 package, 4 cores, 8 threads" (and ", 2 memory nodes"). }
function LayoutSummaryText(const Layout: TProcessorLayout): string;
{ The same without the memory nodes. }
function LayoutCountsText(const Layout: TProcessorLayout): string;
{ "6 performance cores (12 threads), 8 efficient cores", or '' when
  the processor is not hybrid. }
function HybridSummaryText(const Layout: TProcessorLayout): string;
{ "performance", "efficient", "" (not known). }
function CoreTypeName(CoreType: LongWord): string;
{ "P", "E", "". }
function CoreTypeLetter(CoreType: LongWord): string;
{ 512 KiB, 1 MiB, 1.25 MiB, 36 MiB. }
function CacheSizeText(KiB: LongWord): string;
{ "L2: 4 x 1.25 MiB" ('' if not known). }
function CacheLevelText(const Name: string; const Summary: TCacheLevelSummary): string;
{ The package and core a processor is in; False if it is in none. }
function FindProcessorInLayout(const Layout: TProcessorLayout; Processor: LongWord;
  out PackageIndex, CoreIndex: Integer): Boolean;

implementation

uses
  SysUtils;

function CoreTypeName(CoreType: LongWord): string;
begin
  case CoreType of
    ProcessorCoreTypePerformance: Result := 'performance';
    ProcessorCoreTypeEfficient: Result := 'efficient';
  else
    Result := '';
  end;
end;

function CoreTypeLetter(CoreType: LongWord): string;
begin
  case CoreType of
    ProcessorCoreTypePerformance: Result := 'P';
    ProcessorCoreTypeEfficient: Result := 'E';
  else
    Result := '';
  end;
end;

function CacheSizeText(KiB: LongWord): string;
begin
  if KiB = 0 then
    Exit('');
  if KiB < 1024 then
    Exit(IntToStr(KiB) + ' KiB');
  if KiB mod 1024 = 0 then
    Exit(IntToStr(KiB div 1024) + ' MiB');
  Result := FormatFloat('0.##', KiB / 1024) + ' MiB';
end;

function CacheLevelText(const Name: string; const Summary: TCacheLevelSummary): string;
begin
  if (Summary.GroupCount = 0) or (Summary.SizeKiB = 0) then
    Exit('');
  Result := Name + ': ' + IntToStr(Summary.GroupCount) + ' x ' + CacheSizeText(Summary.SizeKiB);
end;

function PackageIndexOf(const Layout: TProcessorLayout; PackageId: LongWord): Integer;
var
  Index: Integer;
begin
  for Index := 0 to High(Layout.Packages) do
    if Layout.Packages[Index].PackageId = PackageId then
      Exit(Index);
  Result := -1;
end;

function CoreIndexOf(const Package: TLayoutPackage; CoreId: LongWord): Integer;
var
  Index: Integer;
begin
  for Index := 0 to High(Package.Cores) do
    if Package.Cores[Index].CoreId = CoreId then
      Exit(Index);
  Result := -1;
end;

{ Keeps the ids seen in Seen; True if Id is new. }
function NoteId(var Seen: TProcessorIndexArray; Id: LongWord): Boolean;
var
  Index: Integer;
begin
  if Id = TopologyUnknown then
    Exit(False);
  for Index := 0 to High(Seen) do
    if Seen[Index] = Id then
      Exit(False);
  SetLength(Seen, Length(Seen) + 1);
  Seen[High(Seen)] := Id;
  Result := True;
end;

procedure InsertPackageInOrder(var Layout: TProcessorLayout; const Package: TLayoutPackage);
var
  Position, Index: Integer;
begin
  Position := Length(Layout.Packages);
  while (Position > 0) and (Layout.Packages[Position - 1].PackageId > Package.PackageId) do
    Dec(Position);
  SetLength(Layout.Packages, Length(Layout.Packages) + 1);
  for Index := High(Layout.Packages) downto Position + 1 do
    Layout.Packages[Index] := Layout.Packages[Index - 1];
  Layout.Packages[Position] := Package;
end;

procedure InsertCoreInOrder(var Package: TLayoutPackage; const Core: TLayoutCore);
var
  Position, Index: Integer;
begin
  Position := Length(Package.Cores);
  while (Position > 0) and (Package.Cores[Position - 1].CoreId > Core.CoreId) do
    Dec(Position);
  SetLength(Package.Cores, Length(Package.Cores) + 1);
  for Index := High(Package.Cores) downto Position + 1 do
    Package.Cores[Index] := Package.Cores[Index - 1];
  Package.Cores[Position] := Core;
end;

procedure AddProcessor(var Core: TLayoutCore; Processor: LongWord);
var
  Position, Index: Integer;
begin
  Position := Length(Core.Processors);
  while (Position > 0) and (Core.Processors[Position - 1] > Processor) do
    Dec(Position);
  SetLength(Core.Processors, Length(Core.Processors) + 1);
  for Index := High(Core.Processors) downto Position + 1 do
    Core.Processors[Index] := Core.Processors[Index - 1];
  Core.Processors[Position] := Processor;
end;

function BuildProcessorLayout(const Topology: array of TAbiProcessorTopology): TProcessorLayout;
var
  Index: Integer;
  PackageIndex, CoreIndex: Integer;
  PackageId, CoreId: LongWord;
  Package: TLayoutPackage;
  Core: TLayoutCore;
  Nodes, Level2Groups, Level3Groups: TProcessorIndexArray;
begin
  Result := Default(TProcessorLayout);
  Nodes := nil;
  Level2Groups := nil;
  Level3Groups := nil;
  for Index := 0 to High(Topology) do
  begin
    Inc(Result.ProcessorCount);
    if Topology[Index].Online <> 0 then
      Inc(Result.OnlineCount);
    if Topology[Index].Isolated <> 0 then
      Inc(Result.IsolatedCount);
    NoteId(Nodes, Topology[Index].NumaNode);
    if NoteId(Level2Groups, Topology[Index].Level2Group) and (Topology[Index].Level2KiB > Result.Level2.SizeKiB) then
      Result.Level2.SizeKiB := Topology[Index].Level2KiB;
    if NoteId(Level3Groups, Topology[Index].Level3Group) and (Topology[Index].Level3KiB > Result.Level3.SizeKiB) then
      Result.Level3.SizeKiB := Topology[Index].Level3KiB;
    { Without the machine saying, every processor is a core of the one
      package. }
    PackageId := Topology[Index].PackageId;
    if PackageId = TopologyUnknown then
      PackageId := 0;
    CoreId := Topology[Index].CoreId;
    if CoreId = TopologyUnknown then
      CoreId := Topology[Index].ProcessorIndex;
    PackageIndex := PackageIndexOf(Result, PackageId);
    if PackageIndex < 0 then
    begin
      Package := Default(TLayoutPackage);
      Package.PackageId := PackageId;
      Package.NumaNode := Topology[Index].NumaNode;
      InsertPackageInOrder(Result, Package);
      PackageIndex := PackageIndexOf(Result, PackageId);
    end;
    CoreIndex := CoreIndexOf(Result.Packages[PackageIndex], CoreId);
    if CoreIndex < 0 then
    begin
      Core := Default(TLayoutCore);
      Core.CoreId := CoreId;
      Core.CoreType := Topology[Index].CoreType;
      Core.Capacity := Topology[Index].Capacity;
      InsertCoreInOrder(Result.Packages[PackageIndex], Core);
      CoreIndex := CoreIndexOf(Result.Packages[PackageIndex], CoreId);
      Inc(Result.CoreCount);
      case Core.CoreType of
        ProcessorCoreTypePerformance: Inc(Result.PerformanceCores);
        ProcessorCoreTypeEfficient: Inc(Result.EfficientCores);
      end;
    end;
    AddProcessor(Result.Packages[PackageIndex].Cores[CoreIndex], Topology[Index].ProcessorIndex);
    case Topology[Index].CoreType of
      ProcessorCoreTypePerformance: Inc(Result.PerformanceThreads);
      ProcessorCoreTypeEfficient: Inc(Result.EfficientThreads);
    end;
  end;
  Result.NodeCount := Length(Nodes);
  if Result.NodeCount = 0 then
    Result.NodeCount := 1;
  Result.Level2.GroupCount := Length(Level2Groups);
  Result.Level3.GroupCount := Length(Level3Groups);
end;

function LayoutIsHybrid(const Layout: TProcessorLayout): Boolean;
begin
  Result := (Layout.PerformanceCores > 0) and (Layout.EfficientCores > 0);
end;

function ProcessorsOfCoreType(const Layout: TProcessorLayout; CoreType: LongWord): TProcessorIndexArray;
var
  PackageIndex, CoreIndex, Thread: Integer;
  Position, Index: Integer;
  Processor: LongWord;
begin
  Result := nil;
  for PackageIndex := 0 to High(Layout.Packages) do
    for CoreIndex := 0 to High(Layout.Packages[PackageIndex].Cores) do
      if Layout.Packages[PackageIndex].Cores[CoreIndex].CoreType = CoreType then
        for Thread := 0 to High(Layout.Packages[PackageIndex].Cores[CoreIndex].Processors) do
        begin
          Processor := Layout.Packages[PackageIndex].Cores[CoreIndex].Processors[Thread];
          Position := Length(Result);
          while (Position > 0) and (Result[Position - 1] > Processor) do
            Dec(Position);
          SetLength(Result, Length(Result) + 1);
          for Index := High(Result) downto Position + 1 do
            Result[Index] := Result[Index - 1];
          Result[Position] := Processor;
        end;
end;

function Counted(Count: LongWord; const One, Many: string): string;
begin
  if Count = 1 then
    Result := '1 ' + One
  else
    Result := IntToStr(Count) + ' ' + Many;
end;

function LayoutCountsText(const Layout: TProcessorLayout): string;
begin
  Result := Counted(Length(Layout.Packages), 'package', 'packages') + ', ' +
    Counted(Layout.CoreCount, 'core', 'cores') + ', ' + Counted(Layout.ProcessorCount, 'thread', 'threads');
end;

function LayoutSummaryText(const Layout: TProcessorLayout): string;
begin
  Result := LayoutCountsText(Layout);
  if Layout.NodeCount > 1 then
    Result := Result + ', ' + Counted(Layout.NodeCount, 'memory node', 'memory nodes');
end;

function HybridSummaryText(const Layout: TProcessorLayout): string;

  function KindText(Cores, Threads: LongWord; const Kind: string): string;
  begin
    Result := Counted(Cores, Kind + ' core', Kind + ' cores');
    if Threads <> Cores then
      Result := Result + ' (' + Counted(Threads, 'thread', 'threads') + ')';
  end;

begin
  if not LayoutIsHybrid(Layout) then
    Exit('');
  Result := KindText(Layout.PerformanceCores, Layout.PerformanceThreads, 'performance') + ', ' +
    KindText(Layout.EfficientCores, Layout.EfficientThreads, 'efficient');
end;

function FindProcessorInLayout(const Layout: TProcessorLayout; Processor: LongWord;
  out PackageIndex, CoreIndex: Integer): Boolean;
var
  PackageAt, CoreAt, Thread: Integer;
begin
  for PackageAt := 0 to High(Layout.Packages) do
    for CoreAt := 0 to High(Layout.Packages[PackageAt].Cores) do
      for Thread := 0 to High(Layout.Packages[PackageAt].Cores[CoreAt].Processors) do
        if Layout.Packages[PackageAt].Cores[CoreAt].Processors[Thread] = Processor then
        begin
          PackageIndex := PackageAt;
          CoreIndex := CoreAt;
          Exit(True);
        end;
  PackageIndex := -1;
  CoreIndex := -1;
  Result := False;
end;

end.
