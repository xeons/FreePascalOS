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
  Run lists of non-resident NTFS attributes.

  An attribute's clusters are counted from 0 (virtual cluster numbers,
  VCN) and lie in runs of consecutive logical clusters (LCN) on the
  volume. On disk the runs are "mapping pairs": a header byte whose low
  nibble is the size of the run's length and whose high nibble the size
  of its start, given as the signed distance from the previous run's
  start; a start of size 0 is a hole (a sparse run, read as zeros). A
  zero byte ends the list.

  In memory a run list is an array of runs (TNtfsRun) kept in VCN order
  without gaps, holes having the start NoCluster.
}
unit FileSystem.Ntfs.RunLists;

{$mode objfpc}
{$pointermath on}

interface

const
  { The start of a hole. }
  NoCluster = Int64(-1);

type
  TNtfsRun = record
    Vcn: QWord;
    Lcn: Int64;
    Length: QWord;
  end;
  PNtfsRun = ^TNtfsRun;

  TNtfsRunList = record
    Runs: PNtfsRun;
    Count: LongWord;
    Capacity: LongWord;
  end;
  PNtfsRunList = ^TNtfsRunList;

procedure InitializeRunList(out List: TNtfsRunList);
procedure FreeRunList(var List: TNtfsRunList);
{ The first VCN after the list. }
function RunListEnd(const List: TNtfsRunList): QWord;

{ Adds a run at the end (merged with the last one where they touch).
  False if memory ran out. }
function AppendRun(var List: TNtfsRunList; Vcn: QWord; Lcn: Int64; Length: QWord): Boolean;

{ Decodes the mapping pairs at Pairs (Available bytes of them) of an
  extent starting at LowestVcn and appends its runs; the extent must
  continue the list. False for malformed pairs (or no memory, Status). }
function DecodeMappingPairs(var List: TNtfsRunList; Pairs: PByte; Available: LongWord;
  LowestVcn, HighestVcn: QWord; out OutOfMemory: Boolean): Boolean;

{ Where Vcn lies: the logical cluster (NoCluster in a hole) and how many
  clusters from there on belong to the same run. False past the end. }
function MapVcn(constref List: TNtfsRunList; Vcn: QWord; out Lcn: Int64; out ClustersLeft: QWord): Boolean;

{ Bytes the mapping pairs of the runs from FirstVcn to the end take,
  terminator included. }
function MappingPairsSize(constref List: TNtfsRunList; FirstVcn: QWord): LongWord;
{ Writes them (Capacity bytes at most); False if they do not fit. }
function EncodeMappingPairs(constref List: TNtfsRunList; FirstVcn: QWord; Pairs: PByte; Capacity: LongWord): Boolean;

{ Drops every cluster at or past Vcn. }
procedure TruncateRunList(var List: TNtfsRunList; Vcn: QWord);

{ Clusters actually allocated (not holes). }
function AllocatedClusters(constref List: TNtfsRunList): QWord;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap;

const
  InitialCapacity = 8;

procedure InitializeRunList(out List: TNtfsRunList);
begin
  List.Runs := nil;
  List.Count := 0;
  List.Capacity := 0;
end;

procedure FreeRunList(var List: TNtfsRunList);
begin
  FreeKernelMemory(List.Runs);
  List.Runs := nil;
  List.Count := 0;
  List.Capacity := 0;
end;

function RunListEnd(const List: TNtfsRunList): QWord;
begin
  if List.Count = 0 then
    Exit(0);
  Result := List.Runs[List.Count - 1].Vcn + List.Runs[List.Count - 1].Length;
end;

function GrowRunList(var List: TNtfsRunList): Boolean;
var
  NewCapacity: LongWord;
  NewRuns: PNtfsRun;
begin
  if List.Capacity = 0 then
    NewCapacity := InitialCapacity
  else
    NewCapacity := List.Capacity * 2;
  NewRuns := PNtfsRun(AllocateKernelMemory(QWord(NewCapacity) * SizeOf(TNtfsRun)));
  if NewRuns = nil then
    Exit(False);
  if List.Count > 0 then
    CopyMemory(NewRuns, List.Runs, List.Count * SizeOf(TNtfsRun));
  FreeKernelMemory(List.Runs);
  List.Runs := NewRuns;
  List.Capacity := NewCapacity;
  Result := True;
end;

function AppendRun(var List: TNtfsRunList; Vcn: QWord; Lcn: Int64; Length: QWord): Boolean;
var
  Last: PNtfsRun;
begin
  if Length = 0 then
    Exit(True);
  if List.Count > 0 then
  begin
    Last := @List.Runs[List.Count - 1];
    if Last^.Vcn + Last^.Length = Vcn then
    begin
      if ((Last^.Lcn = NoCluster) and (Lcn = NoCluster)) or
         ((Last^.Lcn <> NoCluster) and (Lcn <> NoCluster) and (Last^.Lcn + Int64(Last^.Length) = Lcn)) then
      begin
        Last^.Length := Last^.Length + Length;
        Exit(True);
      end;
    end;
  end;
  if (List.Count = List.Capacity) and not GrowRunList(List) then
    Exit(False);
  List.Runs[List.Count].Vcn := Vcn;
  List.Runs[List.Count].Lcn := Lcn;
  List.Runs[List.Count].Length := Length;
  Inc(List.Count);
  Result := True;
end;

{ A little endian signed number of ByteCount bytes (1 to 8). }
function ReadSigned(Bytes: PByte; ByteCount: Integer): Int64;
var
  Index: Integer;
  Value: QWord;
begin
  Value := 0;
  for Index := ByteCount - 1 downto 0 do
    Value := (Value shl 8) or Bytes[Index];
  if (ByteCount < 8) and ((Bytes[ByteCount - 1] and $80) <> 0) then
    Value := Value or (not QWord(0) shl (ByteCount * 8));
  Result := Int64(Value);
end;

function ReadUnsigned(Bytes: PByte; ByteCount: Integer): QWord;
var
  Index: Integer;
begin
  Result := 0;
  for Index := ByteCount - 1 downto 0 do
    Result := (Result shl 8) or Bytes[Index];
end;

function DecodeMappingPairs(var List: TNtfsRunList; Pairs: PByte; Available: LongWord;
  LowestVcn, HighestVcn: QWord; out OutOfMemory: Boolean): Boolean;
var
  Position: LongWord;
  Header: Byte;
  LengthBytes: Integer;
  OffsetBytes: Integer;
  RunLength: QWord;
  Lcn: Int64;
  Delta: Int64;
  Vcn: QWord;
begin
  OutOfMemory := False;
  if (List.Count > 0) and (RunListEnd(List) <> LowestVcn) then
    Exit(False);
  if (List.Count = 0) and (LowestVcn <> 0) then
    Exit(False);
  Position := 0;
  Vcn := LowestVcn;
  Lcn := 0;
  while Position < Available do
  begin
    Header := Pairs[Position];
    if Header = 0 then
      Break;
    LengthBytes := Header and $0F;
    OffsetBytes := Header shr 4;
    if (LengthBytes = 0) or (LengthBytes > 8) or (OffsetBytes > 8) or
       (QWord(Position) + 1 + QWord(LengthBytes) + QWord(OffsetBytes) > Available) then
      Exit(False);
    RunLength := ReadUnsigned(@Pairs[Position + 1], LengthBytes);
    if (RunLength = 0) or (RunLength > QWord(1) shl 48) then
      Exit(False);
    if OffsetBytes = 0 then
    begin
      if not AppendRun(List, Vcn, NoCluster, RunLength) then
      begin
        OutOfMemory := True;
        Exit(False);
      end;
    end
    else
    begin
      Delta := ReadSigned(@Pairs[Position + 1 + LengthBytes], OffsetBytes);
      Lcn := Lcn + Delta;
      if (Lcn < 0) or (Lcn > Int64(1) shl 48) then
        Exit(False);
      if not AppendRun(List, Vcn, Lcn, RunLength) then
      begin
        OutOfMemory := True;
        Exit(False);
      end;
    end;
    Vcn := Vcn + RunLength;
    if (HighestVcn = High(QWord)) or (Vcn - 1 > HighestVcn) then
      Exit(False);
    Position := Position + 1 + LongWord(LengthBytes) + LongWord(OffsetBytes);
  end;
  { An extent of a zero length attribute has no runs (and HighestVcn
    $FFFFFFFFFFFFFFFF, i.e. -1). }
  if Vcn = LowestVcn then
    Result := (HighestVcn = High(QWord)) or (HighestVcn + 1 = LowestVcn)
  else
    Result := Vcn - 1 = HighestVcn;
end;

{ The run holding Vcn (binary search), or -1. }
function FindRun(constref List: TNtfsRunList; Vcn: QWord): LongInt;
var
  Low: LongInt;
  High: LongInt;
  Middle: LongInt;
begin
  Low := 0;
  High := LongInt(List.Count) - 1;
  while Low <= High do
  begin
    Middle := (Low + High) div 2;
    if Vcn < List.Runs[Middle].Vcn then
      High := Middle - 1
    else if Vcn >= List.Runs[Middle].Vcn + List.Runs[Middle].Length then
      Low := Middle + 1
    else
      Exit(Middle);
  end;
  Result := -1;
end;

function MapVcn(constref List: TNtfsRunList; Vcn: QWord; out Lcn: Int64; out ClustersLeft: QWord): Boolean;
var
  Index: LongInt;
  Run: PNtfsRun;
begin
  Lcn := NoCluster;
  ClustersLeft := 0;
  Index := FindRun(List, Vcn);
  if Index < 0 then
    Exit(False);
  Run := @List.Runs[Index];
  ClustersLeft := Run^.Vcn + Run^.Length - Vcn;
  if Run^.Lcn <> NoCluster then
    Lcn := Run^.Lcn + Int64(Vcn - Run^.Vcn);
  Result := True;
end;

{ Bytes a signed number needs (lengths are written signed too). }
function SignedByteCount(Value: Int64): Integer;
begin
  Result := 1;
  while (Result < 8) and ((Value < -(Int64(1) shl (Result * 8 - 1))) or (Value >= Int64(1) shl (Result * 8 - 1))) do
    Inc(Result);
end;

{ Writes (or, without Pairs, only counts) mapping pairs. }
type
  TPairWriter = record
    Pairs: PByte;
    Capacity: LongWord;
    Size: LongWord;
    PreviousLcn: Int64;
    Overflow: Boolean;
  end;

procedure PutByte(var Writer: TPairWriter; Value: Byte);
begin
  if (Writer.Pairs <> nil) and (Writer.Size < Writer.Capacity) then
    Writer.Pairs[Writer.Size] := Value
  else if Writer.Pairs <> nil then
    Writer.Overflow := True;
  Inc(Writer.Size);
end;

procedure PutRun(var Writer: TPairWriter; Lcn: Int64; Length: QWord);
var
  LengthBytes: Integer;
  OffsetBytes: Integer;
  Delta: Int64;
  Index: Integer;
begin
  LengthBytes := SignedByteCount(Int64(Length));
  if Lcn = NoCluster then
  begin
    OffsetBytes := 0;
    Delta := 0;
  end
  else
  begin
    Delta := Lcn - Writer.PreviousLcn;
    OffsetBytes := SignedByteCount(Delta);
    Writer.PreviousLcn := Lcn;
  end;
  PutByte(Writer, Byte(LengthBytes or (OffsetBytes shl 4)));
  for Index := 0 to LengthBytes - 1 do
    PutByte(Writer, Byte(Length shr (Index * 8)));
  for Index := 0 to OffsetBytes - 1 do
    PutByte(Writer, Byte(QWord(Delta) shr (Index * 8)));
end;

procedure WritePairs(constref List: TNtfsRunList; FirstVcn: QWord; var Writer: TPairWriter);
var
  Index: LongWord;
  Run: PNtfsRun;
  Skip: QWord;
  Lcn: Int64;
begin
  Writer.Size := 0;
  Writer.PreviousLcn := 0;
  Writer.Overflow := False;
  Index := 0;
  while Index < List.Count do
  begin
    Run := @List.Runs[Index];
    Inc(Index);
    if Run^.Vcn + Run^.Length <= FirstVcn then
      Continue;
    Skip := 0;
    if Run^.Vcn < FirstVcn then
      Skip := FirstVcn - Run^.Vcn;
    Lcn := Run^.Lcn;
    if Lcn <> NoCluster then
      Lcn := Lcn + Int64(Skip);
    PutRun(Writer, Lcn, Run^.Length - Skip);
  end;
  PutByte(Writer, 0);
end;

function MappingPairsSize(constref List: TNtfsRunList; FirstVcn: QWord): LongWord;
var
  Writer: TPairWriter;
begin
  Writer.Pairs := nil;
  Writer.Capacity := 0;
  WritePairs(List, FirstVcn, Writer);
  Result := Writer.Size;
end;

function EncodeMappingPairs(constref List: TNtfsRunList; FirstVcn: QWord; Pairs: PByte; Capacity: LongWord): Boolean;
var
  Writer: TPairWriter;
begin
  Writer.Pairs := Pairs;
  Writer.Capacity := Capacity;
  WritePairs(List, FirstVcn, Writer);
  Result := not Writer.Overflow;
end;

procedure TruncateRunList(var List: TNtfsRunList; Vcn: QWord);
var
  Last: PNtfsRun;
begin
  while List.Count > 0 do
  begin
    Last := @List.Runs[List.Count - 1];
    if Last^.Vcn >= Vcn then
      Dec(List.Count)
    else
    begin
      if Last^.Vcn + Last^.Length > Vcn then
        Last^.Length := Vcn - Last^.Vcn;
      Break;
    end;
  end;
end;

function AllocatedClusters(constref List: TNtfsRunList): QWord;
var
  Index: LongWord;
begin
  Result := 0;
  Index := 0;
  while Index < List.Count do
  begin
    if List.Runs[Index].Lcn <> NoCluster then
      Result := Result + List.Runs[Index].Length;
    Inc(Index);
  end;
end;

end.
