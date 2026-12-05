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
  Memory nodes (NUMA) from ACPI: the System Resource Affinity Table
  (SRAT) puts processors (by local APIC or x2APIC id, or by ACPI
  processor UID for GIC interfaces) and memory ranges into proximity
  domains; the System Locality Information Table (SLIT) gives the
  relative distance between domains (10: within one). Domains become
  nodes 0, 1, ... in the order the table names them first.

  Read once at boot (ReadAcpiNumaLayout); a machine without an SRAT has
  one node.
}
unit Firmware.AcpiNuma;

{$mode objfpc}

interface

const
  MaximumNumaNodes = 64;
  NoNumaNode = $FFFFFFFF;
  LocalDistance = 10;
  { What two nodes are apart when the firmware says nothing. }
  RemoteDistance = 20;

procedure ReadAcpiNumaLayout;
function NumaNodeCount: LongWord;
{ The node of the processor with this APIC id (x2APIC id), or
  NoNumaNode if the SRAT does not name it. }
function NumaNodeOfApicId(ApicId: LongWord): LongWord;
function NumaNodeMemoryBytes(Node: LongWord): QWord;
function NumaDistance(FromNode, ToNode: LongWord): Byte;
{ The node holding physical address Address, or NoNumaNode. }
function NumaNodeOfAddress(Address: QWord): LongWord;

implementation

uses
  Firmware.Acpi;

const
  MaximumProcessorAffinities = 512;
  MaximumMemoryRanges = 64;
  SratEntriesOffset = 48;
  SlitMatrixOffset = 44;
  SratProcessorApic = 0;
  SratMemory = 1;
  SratProcessorX2Apic = 2;
  EntryEnabled = 1;

type
  TProcessorAffinity = record
    ApicId: LongWord;
    Node: LongWord;
  end;

  TMemoryRange = record
    Base: QWord;
    Length: QWord;
    Node: LongWord;
  end;

var
  NodeDomains: array[0..MaximumNumaNodes - 1] of LongWord;
  NodeCount: LongWord = 1;
  NodeMemory: array[0..MaximumNumaNodes - 1] of QWord;
  Distances: array[0..MaximumNumaNodes - 1, 0..MaximumNumaNodes - 1] of Byte;
  Affinities: array[0..MaximumProcessorAffinities - 1] of TProcessorAffinity;
  AffinityCount: LongWord = 0;
  Ranges: array[0..MaximumMemoryRanges - 1] of TMemoryRange;
  RangeCount: LongWord = 0;
  HaveLayout: Boolean = False;

function ReadByte(Table: PByte; Offset: LongWord): Byte;
begin
  Result := Table[Offset];
end;

function ReadLongWord(Table: PByte; Offset: LongWord): LongWord;
begin
  Result := PLongWord(Table + Offset)^;
end;

{ The node of Domain, given a number on first sight. }
function NodeOfDomain(Domain: LongWord): LongWord;
var
  Index: LongWord;
begin
  if not HaveLayout then
  begin
    HaveLayout := True;
    NodeCount := 0;
  end;
  Index := 0;
  while Index < NodeCount do
  begin
    if NodeDomains[Index] = Domain then
      Exit(Index);
    Inc(Index);
  end;
  if NodeCount >= MaximumNumaNodes then
    Exit(MaximumNumaNodes - 1);
  NodeDomains[NodeCount] := Domain;
  Result := NodeCount;
  Inc(NodeCount);
end;

procedure AddProcessor(ApicId, Domain: LongWord);
begin
  if AffinityCount >= MaximumProcessorAffinities then
    Exit;
  Affinities[AffinityCount].ApicId := ApicId;
  Affinities[AffinityCount].Node := NodeOfDomain(Domain);
  Inc(AffinityCount);
end;

procedure AddMemory(Base, Length: QWord; Domain: LongWord);
var
  Node: LongWord;
begin
  Node := NodeOfDomain(Domain);
  NodeMemory[Node] := NodeMemory[Node] + Length;
  if RangeCount >= MaximumMemoryRanges then
    Exit;
  Ranges[RangeCount].Base := Base;
  Ranges[RangeCount].Length := Length;
  Ranges[RangeCount].Node := Node;
  Inc(RangeCount);
end;

procedure ReadSrat(Table: PByte; Length: LongWord);
var
  Offset: LongWord;
  EntryType: Byte;
  EntryLength: Byte;
  Domain: LongWord;
begin
  Offset := SratEntriesOffset;
  while Offset + 2 <= Length do
  begin
    EntryType := ReadByte(Table, Offset);
    EntryLength := ReadByte(Table, Offset + 1);
    if (EntryLength < 2) or (Offset + EntryLength > Length) then
      Break;
    case EntryType of
      SratProcessorApic:
        if (EntryLength >= 16) and ((ReadLongWord(Table, Offset + 4) and EntryEnabled) <> 0) then
        begin
          Domain := ReadByte(Table, Offset + 2) or (LongWord(ReadByte(Table, Offset + 9)) shl 8) or
            (LongWord(ReadByte(Table, Offset + 10)) shl 16) or (LongWord(ReadByte(Table, Offset + 11)) shl 24);
          AddProcessor(ReadByte(Table, Offset + 3), Domain);
        end;
      SratMemory:
        if (EntryLength >= 40) and ((ReadLongWord(Table, Offset + 28) and EntryEnabled) <> 0) then
          AddMemory(QWord(ReadLongWord(Table, Offset + 8)) or (QWord(ReadLongWord(Table, Offset + 12)) shl 32),
            QWord(ReadLongWord(Table, Offset + 16)) or (QWord(ReadLongWord(Table, Offset + 20)) shl 32),
            ReadLongWord(Table, Offset + 2));
      SratProcessorX2Apic:
        if (EntryLength >= 24) and ((ReadLongWord(Table, Offset + 12) and EntryEnabled) <> 0) then
          AddProcessor(ReadLongWord(Table, Offset + 8), ReadLongWord(Table, Offset + 4));
    end;
    Offset := Offset + EntryLength;
  end;
end;

function NodeIndexOfDomain(Domain: LongWord): LongWord;
var
  Index: LongWord;
begin
  Index := 0;
  while Index < NodeCount do
  begin
    if NodeDomains[Index] = Domain then
      Exit(Index);
    Inc(Index);
  end;
  Result := NoNumaNode;
end;

procedure ReadSlit(Table: PByte; Length: LongWord);
var
  Localities: QWord;
  From, Target: LongWord;
  FromNode, TargetNode: LongWord;
begin
  if Length < SlitMatrixOffset then
    Exit;
  Localities := PQWord(Table + 36)^;
  if (Localities = 0) or (Localities > 256) or (SlitMatrixOffset + Localities * Localities > Length) then
    Exit;
  for From := 0 to LongWord(Localities) - 1 do
    for Target := 0 to LongWord(Localities) - 1 do
    begin
      { Only domains the SRAT named have nodes. }
      FromNode := NodeIndexOfDomain(From);
      TargetNode := NodeIndexOfDomain(Target);
      if (FromNode <> NoNumaNode) and (TargetNode <> NoNumaNode) then
        Distances[FromNode, TargetNode] := Table[SlitMatrixOffset + From * Localities + Target];
    end;
end;

procedure ReadAcpiNumaLayout;
var
  Table: PAcpiTableHeader;
  From, Target: LongWord;
begin
  NodeCount := 1;
  NodeDomains[0] := 0;
  for From := 0 to MaximumNumaNodes - 1 do
    for Target := 0 to MaximumNumaNodes - 1 do
      if From = Target then
        Distances[From, Target] := LocalDistance
      else
        Distances[From, Target] := RemoteDistance;
  if not AcpiIsAvailable then
    Exit;
  Table := FindAcpiTable('SRAT', 0);
  if Table = nil then
    Exit;
  ReadSrat(PByte(Table), Table^.Length);
  if not HaveLayout then
  begin
    NodeCount := 1;
    Exit;
  end;
  Table := FindAcpiTable('SLIT', 0);
  if Table <> nil then
    ReadSlit(PByte(Table), Table^.Length);
end;

function NumaNodeCount: LongWord;
begin
  Result := NodeCount;
end;

function NumaNodeOfApicId(ApicId: LongWord): LongWord;
var
  Index: LongWord;
begin
  Index := 0;
  while Index < AffinityCount do
  begin
    if Affinities[Index].ApicId = ApicId then
      Exit(Affinities[Index].Node);
    Inc(Index);
  end;
  Result := NoNumaNode;
end;

function NumaNodeMemoryBytes(Node: LongWord): QWord;
begin
  if Node >= MaximumNumaNodes then
    Exit(0);
  Result := NodeMemory[Node];
end;

function NumaDistance(FromNode, ToNode: LongWord): Byte;
begin
  if (FromNode >= MaximumNumaNodes) or (ToNode >= MaximumNumaNodes) then
    Exit(RemoteDistance);
  Result := Distances[FromNode, ToNode];
end;

function NumaNodeOfAddress(Address: QWord): LongWord;
var
  Index: LongWord;
begin
  Index := 0;
  while Index < RangeCount do
  begin
    if (Address >= Ranges[Index].Base) and (Address - Ranges[Index].Base < Ranges[Index].Length) then
      Exit(Ranges[Index].Node);
    Inc(Index);
  end;
  Result := NoNumaNode;
end;

end.
