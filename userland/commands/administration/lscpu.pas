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
  lscpu - show the processors' layout

  lscpu        the summary: processors, threads per core, cores,
               packages, memory nodes, caches, fast and efficient cores,
               which processors this process may use
  lscpu -e     a line per processor: its package, core, SMT thread,
               memory node, caches, kind of core, capacity, online
  lscpu -n     the memory nodes, their memory and their distances

  From CallGetProcessorTopology and CallGetNumaNodes (Sys.Processors).
}
program lscpu;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Information,
  Sys.Processor,
  Sys.Processors,
  Sys.Streams,
  Util.CommandLine,
  Util.Sizes;

const
  Usage = 'Usage: lscpu [OPTION]...'#10 +
    'Show the processors'' layout.'#10#10 +
    '  -e, --extended   a line per processor'#10 +
    '  -n, --nodes      the memory nodes and their distances'#10;

  OptionExtended = 1;
  OptionNodes = 2;

var
  Topology: TProcessorTopologyArray;

function Distinct(Field: Integer): Integer;
var
  Seen: array of LongWord;
  Index, Other: Integer;
  Value: LongWord;
  Found: Boolean;
begin
  SetLength(Seen, 0);
  for Index := 0 to High(Topology) do
  begin
    case Field of
      0: Value := Topology[Index].PackageId;
      1: Value := Topology[Index].CoreId;
      2: Value := Topology[Index].NumaNode;
      3: Value := Topology[Index].Level2Group;
    else
      Value := Topology[Index].Level3Group;
    end;
    if Value = TopologyUnknown then
      Continue;
    Found := False;
    for Other := 0 to High(Seen) do
      if Seen[Other] = Value then
        Found := True;
    if not Found then
    begin
      SetLength(Seen, Length(Seen) + 1);
      Seen[High(Seen)] := Value;
    end;
  end;
  Result := Length(Seen);
end;

{ Processors as a list: "0-3,8". }
function ListOf(const Mask: TProcessorMask): string;
var
  Number, RunEnd: Integer;
begin
  Result := '';
  Number := 0;
  while Number < AbiMaximumProcessors do
  begin
    if not MaskHas(Mask, Number) then
    begin
      Inc(Number);
      Continue;
    end;
    RunEnd := Number;
    while (RunEnd + 1 < AbiMaximumProcessors) and MaskHas(Mask, RunEnd + 1) do
      Inc(RunEnd);
    if Result <> '' then
      Result := Result + ',';
    Result := Result + IntToStr(Number);
    if RunEnd > Number then
      Result := Result + '-' + IntToStr(RunEnd);
    Number := RunEnd + 1;
  end;
  if Result = '' then
    Result := '-';
end;

procedure Field(const Name, Value: string);
begin
  PrintStringLine(Format('%-24s%s', [Name + ':', Value]));
end;

function CoreTypeName(CoreType: LongWord): string;
begin
  case CoreType of
    ProcessorCoreTypePerformance: Result := 'performance';
    ProcessorCoreTypeEfficient: Result := 'efficient';
  else
    Result := '-';
  end;
end;

function GroupText(Group: LongWord): string;
begin
  if Group = TopologyUnknown then
    Result := '-'
  else
    Result := IntToStr(Group);
end;

procedure ShowSummary;
var
  Information: TSystemInformation;
  Online, Usable, NodeMask, Kind: TProcessorMask;
  Index: Integer;
  Node: LongWord;
  Cores, Packages, Nodes: Integer;
  Level2, Level3: LongWord;
  Performance, Efficient: Integer;
begin
  GetSystemInformation(Information);
  ClearProcessorMask(Online);
  Performance := 0;
  Efficient := 0;
  Level2 := 0;
  Level3 := 0;
  for Index := 0 to High(Topology) do
  begin
    if Topology[Index].Online <> 0 then
      IncludeInMask(Online, Index);
    if Topology[Index].CoreType = ProcessorCoreTypePerformance then
      Inc(Performance)
    else if Topology[Index].CoreType = ProcessorCoreTypeEfficient then
      Inc(Efficient);
    if Topology[Index].Level2KiB > Level2 then
      Level2 := Topology[Index].Level2KiB;
    if Topology[Index].Level3KiB > Level3 then
      Level3 := Topology[Index].Level3KiB;
  end;
  Cores := Distinct(1);
  Packages := Distinct(0);
  Nodes := Distinct(2);
  if Nodes = 0 then
    Nodes := 1;
  Field('Architecture', Information.Machine);
  Field('Vendor', ProcessorVendor);
  Field('Model name', ProcessorModel);
  Field('Processors', IntToStr(Length(Topology)));
  Field('On-line processors', ListOf(Online));
  if GetProcessAffinity(0, Usable) = 0 then
    Field('Usable here (affinity)', ListOf(Usable));
  ClearProcessorMask(Kind);
  for Index := 0 to High(Topology) do
    if Topology[Index].Isolated <> 0 then
      IncludeInMask(Kind, Index);
  if not MaskIsEmpty(Kind) then
    Field('Isolated', ListOf(Kind));
  if Cores > 0 then
    Field('Threads per core', IntToStr((Length(Topology) + Cores - 1) div Cores));
  if Packages > 0 then
    Field('Cores per package', IntToStr((Cores + Packages - 1) div Packages));
  Field('Packages', IntToStr(Packages));
  Field('Memory nodes', IntToStr(Nodes));
  if Level2 > 0 then
    Field('L2 cache', Format('%d KiB each, %d groups', [Level2, Distinct(3)]));
  if Level3 > 0 then
    Field('L3 cache', Format('%d KiB each, %d groups', [Level3, Distinct(4)]));
  if (Performance > 0) or (Efficient > 0) then
  begin
    ClearProcessorMask(Kind);
    for Index := 0 to High(Topology) do
      if Topology[Index].CoreType = ProcessorCoreTypePerformance then
        IncludeInMask(Kind, Index);
    Field('Performance threads', Format('%d (%s)', [Performance, ListOf(Kind)]));
    ClearProcessorMask(Kind);
    for Index := 0 to High(Topology) do
      if Topology[Index].CoreType = ProcessorCoreTypeEfficient then
        IncludeInMask(Kind, Index);
    Field('Efficient threads', Format('%d (%s)', [Efficient, ListOf(Kind)]));
  end;
  for Node := 0 to LongWord(Nodes) - 1 do
  begin
    ClearProcessorMask(NodeMask);
    for Index := 0 to High(Topology) do
      if Topology[Index].NumaNode = Node then
        IncludeInMask(NodeMask, Index);
    Field(Format('Node %d processors', [Node]), ListOf(NodeMask));
  end;
end;

procedure ShowExtended;
var
  Index: Integer;
  Item: TAbiProcessorTopology;
  Online: string;
begin
  PrintStringLine('CPU  NODE PACKAGE CORE THREAD L2   L3   TYPE        CAPACITY ONLINE');
  for Index := 0 to High(Topology) do
  begin
    Item := Topology[Index];
    if Item.Online <> 0 then
      Online := 'yes'
    else
      Online := 'no';
    PrintStringLine(Format('%-4d %-4s %-7s %-4s %-6d %-4s %-4s %-11s %-8d %s',
      [Item.ProcessorIndex, GroupText(Item.NumaNode), GroupText(Item.PackageId), GroupText(Item.CoreId),
       Item.ThreadInCore, GroupText(Item.Level2Group), GroupText(Item.Level3Group), CoreTypeName(Item.CoreType),
       Item.Capacity, Online]));
  end;
end;

procedure ShowNodes;
var
  Nodes: TNumaNodeArray;
  Index, Other: Integer;
  Line: string;
begin
  Nodes := GetNumaNodes;
  PrintStringLine('NODE PROCESSORS MEMORY      DISTANCES');
  for Index := 0 to High(Nodes) do
  begin
    Line := Format('%-4d %-10d %-11s', [Nodes[Index].NodeId, Nodes[Index].ProcessorCount,
      FormatHumanSize(Nodes[Index].MemoryBytes)]);
    for Other := 0 to High(Nodes) do
      Line := Line + ' ' + IntToStr(Nodes[Index].Distances[Other]);
    PrintStringLine(Line);
  end;
end;

var
  CommandLine: TCommandLine;
  Code: Integer;
  Value: string;
  Extended, ShowNodeTable: Boolean;
begin
  Extended := False;
  ShowNodeTable := False;
  CommandLine := TCommandLine.Create([
    CommandOption('e', 'extended', False, OptionExtended),
    CommandOption('n', 'nodes', False, OptionNodes)], Usage);
  while CommandLine.NextOption(Code, Value) do
    if Code = OptionExtended then
      Extended := True
    else if Code = OptionNodes then
      ShowNodeTable := True;
  Topology := GetProcessorTopology;
  if Length(Topology) = 0 then
  begin
    PrintStringLine('lscpu: the kernel did not describe the processors');
    Halt(1);
  end;
  if Extended then
    ShowExtended
  else if ShowNodeTable then
    ShowNodes
  else
    ShowSummary;
end.
