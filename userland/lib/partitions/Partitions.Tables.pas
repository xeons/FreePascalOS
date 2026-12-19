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
  A partition table as the tools edit it, before it is written: GPT or
  MBR, the sectors partitions may use, and the partitions.

  Sectors are numbered from 0; a partition holds FirstSector to
  LastSector, both included. New partitions start on 1 MiB boundaries
  (AlignmentSectors: 2048 sectors of 512 bytes, 256 of 4096) unless a
  start is given, and fill their free region unless a size is given.
  Partitions are numbered as their device names will be (diskNpM): on
  GPT the slot of the entry array plus one, on MBR the primary slot (1
  to 4) and 5 onwards for the logical partitions of an extended one.

  An MBR table holding an extended partition is read and shown but not
  changed (IsEditable is False): the tools write primary partitions
  only. Resizing changes the table alone; whether the file system inside
  can follow is Partitions.FileSystems's business.
}
unit Partitions.Tables;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Partitions.Guids,
  Partitions.Types;

const
  OneMebibyte = 1024 * 1024;
  GptEntrySize = 128;
  DefaultGptEntrySlots = 128;
  { UTF-16 code units in a GPT partition name. }
  GptNameLength = 36;
  MbrPrimarySlots = 4;
  FirstLogicalNumber = 5;
  { MBR fields are 32 bits. }
  MbrLargestSector = QWord($FFFFFFFF);

type
  TPartitionTableKind = (TableKindNone, TableKindMbr, TableKindGpt);

  TPartitionEntry = record
    Number: LongWord;
    FirstSector: QWord;
    LastSector: QWord;
    { GPT. }
    TypeGuid: TPartitionGuid;
    UniqueGuid: TPartitionGuid;
    Attributes: QWord;
    Name: string;
    { MBR. }
    MbrType: Byte;
    IsBootable: Boolean;
    IsLogical: Boolean;
    { The extended partition holding the logical ones: listed, but its
      sectors are no partition's data. }
    IsExtended: Boolean;
  end;
  TPartitionEntryArray = array of TPartitionEntry;

  TFreeRegion = record
    FirstSector: QWord;
    LastSector: QWord;
  end;
  TFreeRegionArray = array of TFreeRegion;

  TNewPartition = record
    { 0: the lowest free number. }
    Number: LongWord;
    { 0: the first aligned sector of the first free region big enough. }
    FirstSector: QWord;
    { 0: up to the end of that free region. }
    SectorCount: QWord;
    TypeGuid: TPartitionGuid;
    MbrType: Byte;
    Name: string;
    IsBootable: Boolean;
  end;

  TPartitionTable = class
  private
    FKind: TPartitionTableKind;
    FSectorSize: LongWord;
    FSectorCount: QWord;
    FFirstUsable: QWord;
    FLastUsable: QWord;
    FDiskGuid: TPartitionGuid;
    FDiskSignature: LongWord;
    FEntrySlots: LongWord;
    FPartitions: TPartitionEntryArray;
    procedure SortByNumber;
    function LowestFreeNumber: LongWord;
    function LargestNumber: LongWord;
    function FindFreeRegionAt(Sector: QWord; out Region: TFreeRegion): Boolean;
    function EditProblem: string;
  public
    { An empty table for a device of ASectorCount sectors of ASectorSize
      bytes: the usable sectors laid out as a new table has them, a new
      random disk GUID (GPT) or disk signature (MBR). }
    constructor Create(AKind: TPartitionTableKind; ASectorSize: LongWord; ASectorCount: QWord);
    { For the readers: as found on the disk, without checks. }
    procedure SetUsableSectors(First, Last: QWord);
    procedure SetDiskGuid(constref Guid: TPartitionGuid);
    procedure SetDiskSignature(Signature: LongWord);
    procedure SetEntrySlots(Slots: LongWord);
    procedure AppendEntry(constref Entry: TPartitionEntry);

    function AlignmentSectors: QWord;
    function AlignUp(Sector: QWord): QWord;
    function PartitionCount: Integer;
    { In number order. }
    function PartitionAt(Index: Integer): TPartitionEntry;
    { The index of partition Number, or -1. }
    function IndexOfNumber(Number: LongWord): Integer;
    function IsEditable: Boolean;
    function HasExtendedPartition: Boolean;
    { The usable sectors no partition holds, in order. }
    function FreeRegions: TFreeRegionArray;
    { The most sectors partition Number can have without moving its
      start: up to the next partition or the end of the usable sectors. }
    function LargestSectorCountOf(Number: LongWord): QWord;

    function AddPartition(constref Wanted: TNewPartition; out Number: LongWord; out Problem: string): Boolean;
    function DeletePartition(Number: LongWord; out Problem: string): Boolean;
    function ResizePartition(Number: LongWord; NewSectorCount: QWord; out Problem: string): Boolean;
    function RenamePartition(Number: LongWord; const NewName: string; out Problem: string): Boolean;
    function ChangeType(Number: LongWord; constref TypeGuid: TPartitionGuid; MbrType: Byte;
      out Problem: string): Boolean;
    function SetBootable(Number: LongWord; Bootable: Boolean; out Problem: string): Boolean;

    { What is wrong with the table: overlaps, partitions outside the
      usable sectors, numbers, names, MBR limits. Empty if nothing. }
    function FindProblems: TStringArray;

    property Kind: TPartitionTableKind read FKind;
    property SectorSize: LongWord read FSectorSize;
    property SectorCount: QWord read FSectorCount;
    property FirstUsableSector: QWord read FFirstUsable;
    property LastUsableSector: QWord read FLastUsable;
    property DiskGuid: TPartitionGuid read FDiskGuid;
    property DiskSignature: LongWord read FDiskSignature;
    { GPT: entries in the array (128 as tables are made). }
    property EntrySlots: LongWord read FEntrySlots;
  end;

{ Sectors of a GPT entry array of Slots entries. }
function GptEntryArraySectors(SectorSize, Slots: LongWord): QWord;
{ UTF-16 code units of a UTF-8 name. }
function NameLengthInUtf16(const Name: string): Integer;
function TableKindName(Kind: TPartitionTableKind): string;

implementation

function GptEntryArraySectors(SectorSize, Slots: LongWord): QWord;
begin
  Result := (QWord(Slots) * GptEntrySize + SectorSize - 1) div SectorSize;
end;

function NameLengthInUtf16(const Name: string): Integer;
begin
  Result := Length(UTF8Decode(Name));
end;

function TableKindName(Kind: TPartitionTableKind): string;
begin
  case Kind of
    TableKindMbr: Result := 'mbr';
    TableKindGpt: Result := 'gpt';
  else
    Result := 'none';
  end;
end;

function SizeText(Sectors: QWord; SectorSize: LongWord): string;
begin
  Result := IntToStr(Sectors) + ' sectors (' + IntToStr(Sectors * SectorSize div OneMebibyte) + ' MiB)';
end;

constructor TPartitionTable.Create(AKind: TPartitionTableKind; ASectorSize: LongWord; ASectorCount: QWord);
var
  Random32: LongWord;
  ArraySectors: QWord;
begin
  inherited Create;
  FKind := AKind;
  FSectorSize := ASectorSize;
  FSectorCount := ASectorCount;
  FEntrySlots := DefaultGptEntrySlots;
  case AKind of
    TableKindGpt:
      begin
        ArraySectors := GptEntryArraySectors(FSectorSize, FEntrySlots);
        FFirstUsable := 2 + ArraySectors;
        if FSectorCount > 2 * ArraySectors + 3 then
          FLastUsable := FSectorCount - 2 - ArraySectors
        else
          FLastUsable := 0;
        FDiskGuid := NewRandomGuid;
      end;
    TableKindMbr:
      begin
        FFirstUsable := 1;
        FLastUsable := FSectorCount - 1;
        if FLastUsable > MbrLargestSector then
          FLastUsable := MbrLargestSector;
        repeat
          RandomBytesSource(@Random32, SizeOf(Random32));
        until Random32 <> 0;
        FDiskSignature := Random32;
      end;
  else
    FFirstUsable := 0;
    FLastUsable := 0;
  end;
end;

procedure TPartitionTable.SetUsableSectors(First, Last: QWord);
begin
  FFirstUsable := First;
  FLastUsable := Last;
end;

procedure TPartitionTable.SetDiskGuid(constref Guid: TPartitionGuid);
begin
  FDiskGuid := Guid;
end;

procedure TPartitionTable.SetDiskSignature(Signature: LongWord);
begin
  FDiskSignature := Signature;
end;

procedure TPartitionTable.SetEntrySlots(Slots: LongWord);
begin
  FEntrySlots := Slots;
end;

procedure TPartitionTable.AppendEntry(constref Entry: TPartitionEntry);
begin
  SetLength(FPartitions, Length(FPartitions) + 1);
  FPartitions[High(FPartitions)] := Entry;
  SortByNumber;
end;

procedure TPartitionTable.SortByNumber;
var
  Index, Earlier: Integer;
  Moving: TPartitionEntry;
begin
  for Index := 1 to High(FPartitions) do
  begin
    Moving := FPartitions[Index];
    Earlier := Index - 1;
    while (Earlier >= 0) and (FPartitions[Earlier].Number > Moving.Number) do
    begin
      FPartitions[Earlier + 1] := FPartitions[Earlier];
      Dec(Earlier);
    end;
    FPartitions[Earlier + 1] := Moving;
  end;
end;

function TPartitionTable.AlignmentSectors: QWord;
begin
  Result := OneMebibyte div FSectorSize;
  if Result = 0 then
    Result := 1;
end;

function TPartitionTable.AlignUp(Sector: QWord): QWord;
var
  Alignment: QWord;
begin
  Alignment := AlignmentSectors;
  Result := (Sector + Alignment - 1) div Alignment * Alignment;
end;

function TPartitionTable.PartitionCount: Integer;
begin
  Result := Length(FPartitions);
end;

function TPartitionTable.PartitionAt(Index: Integer): TPartitionEntry;
begin
  Result := FPartitions[Index];
end;

function TPartitionTable.IndexOfNumber(Number: LongWord): Integer;
var
  Index: Integer;
begin
  for Index := 0 to High(FPartitions) do
    if FPartitions[Index].Number = Number then
      Exit(Index);
  Result := -1;
end;

function TPartitionTable.HasExtendedPartition: Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(FPartitions) do
    if FPartitions[Index].IsExtended or FPartitions[Index].IsLogical then
      Exit(True);
  Result := False;
end;

function TPartitionTable.IsEditable: Boolean;
begin
  Result := (FKind <> TableKindNone) and not HasExtendedPartition;
end;

function TPartitionTable.EditProblem: string;
begin
  if FKind = TableKindNone then
    Result := 'the disk has no partition table'
  else if HasExtendedPartition then
    Result := 'the MBR table has an extended partition, which these tools do not change'
  else
    Result := '';
end;

function TPartitionTable.LargestNumber: LongWord;
begin
  if FKind = TableKindGpt then
    Result := FEntrySlots
  else
    Result := MbrPrimarySlots;
end;

function TPartitionTable.LowestFreeNumber: LongWord;
var
  Number: LongWord;
begin
  for Number := 1 to LargestNumber do
    if IndexOfNumber(Number) < 0 then
      Exit(Number);
  Result := 0;
end;

function TPartitionTable.FreeRegions: TFreeRegionArray;
var
  Order: TPartitionEntryArray;
  Index, Earlier: Integer;
  Moving: TPartitionEntry;
  Cursor: QWord;
begin
  Result := nil;
  if (FKind = TableKindNone) or (FLastUsable < FFirstUsable) then
    Exit;
  Order := Copy(FPartitions);
  for Index := 1 to High(Order) do
  begin
    Moving := Order[Index];
    Earlier := Index - 1;
    while (Earlier >= 0) and (Order[Earlier].FirstSector > Moving.FirstSector) do
    begin
      Order[Earlier + 1] := Order[Earlier];
      Dec(Earlier);
    end;
    Order[Earlier + 1] := Moving;
  end;
  Cursor := FFirstUsable;
  for Index := 0 to High(Order) do
  begin
    if Order[Index].FirstSector > Cursor then
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)].FirstSector := Cursor;
      if Order[Index].FirstSector - 1 < FLastUsable then
        Result[High(Result)].LastSector := Order[Index].FirstSector - 1
      else
        Result[High(Result)].LastSector := FLastUsable;
    end;
    if Order[Index].LastSector + 1 > Cursor then
      Cursor := Order[Index].LastSector + 1;
    if Cursor > FLastUsable then
      Exit;
  end;
  SetLength(Result, Length(Result) + 1);
  Result[High(Result)].FirstSector := Cursor;
  Result[High(Result)].LastSector := FLastUsable;
end;

function TPartitionTable.FindFreeRegionAt(Sector: QWord; out Region: TFreeRegion): Boolean;
var
  Regions: TFreeRegionArray;
  Index: Integer;
begin
  Regions := FreeRegions;
  for Index := 0 to High(Regions) do
    if (Sector >= Regions[Index].FirstSector) and (Sector <= Regions[Index].LastSector) then
    begin
      Region := Regions[Index];
      Exit(True);
    end;
  Region := Default(TFreeRegion);
  Result := False;
end;

function TPartitionTable.LargestSectorCountOf(Number: LongWord): QWord;
var
  Index, Other: Integer;
  Limit: QWord;
begin
  Index := IndexOfNumber(Number);
  if Index < 0 then
    Exit(0);
  Limit := FLastUsable;
  for Other := 0 to High(FPartitions) do
    if (Other <> Index) and not FPartitions[Other].IsExtended and
       (FPartitions[Other].FirstSector > FPartitions[Index].FirstSector) and
       (FPartitions[Other].FirstSector - 1 < Limit) then
      Limit := FPartitions[Other].FirstSector - 1;
  if Limit < FPartitions[Index].FirstSector then
    Exit(0);
  Result := Limit - FPartitions[Index].FirstSector + 1;
end;

function TPartitionTable.AddPartition(constref Wanted: TNewPartition; out Number: LongWord;
  out Problem: string): Boolean;
var
  Regions: TFreeRegionArray;
  Region: TFreeRegion;
  Index: Integer;
  Start: QWord;
  Available: QWord;
  Count: QWord;
  Found: Boolean;
  Entry: TPartitionEntry;
begin
  Result := False;
  Number := 0;
  Problem := EditProblem;
  if Problem <> '' then
    Exit;
  if Wanted.Number = 0 then
  begin
    Number := LowestFreeNumber;
    if Number = 0 then
    begin
      Problem := 'the table has no free slot (' + IntToStr(LargestNumber) + ' partitions at most)';
      Exit;
    end;
  end
  else
  begin
    Number := Wanted.Number;
    if Number > LargestNumber then
    begin
      Problem := 'partition numbers go up to ' + IntToStr(LargestNumber);
      Exit;
    end;
    if IndexOfNumber(Number) >= 0 then
    begin
      Problem := 'partition ' + IntToStr(Number) + ' exists already';
      Exit;
    end;
  end;
  if (FKind = TableKindGpt) and GuidIsZero(Wanted.TypeGuid) then
  begin
    Problem := 'the type has no GPT type GUID';
    Exit;
  end;
  if (FKind = TableKindMbr) and ((Wanted.MbrType = MbrTypeEmpty) or (Wanted.MbrType = MbrTypeGptProtective) or
     MbrTypeIsExtended(Wanted.MbrType)) then
  begin
    Problem := 'the type has no MBR type byte these tools write';
    Exit;
  end;
  if (FKind = TableKindGpt) and (NameLengthInUtf16(Wanted.Name) > GptNameLength) then
  begin
    Problem := 'the name is longer than ' + IntToStr(GptNameLength) + ' UTF-16 characters';
    Exit;
  end;
  if (FKind = TableKindMbr) and (Wanted.Name <> '') then
  begin
    Problem := 'MBR partitions have no names';
    Exit;
  end;

  if Wanted.FirstSector = 0 then
  begin
    Regions := FreeRegions;
    Found := False;
    Start := 0;
    Available := 0;
    for Index := 0 to High(Regions) do
    begin
      Start := AlignUp(Regions[Index].FirstSector);
      if Start > Regions[Index].LastSector then
        Continue;
      Available := Regions[Index].LastSector - Start + 1;
      if (Wanted.SectorCount = 0) or (Wanted.SectorCount <= Available) then
      begin
        Found := True;
        Break;
      end;
    end;
    if not Found then
    begin
      if Wanted.SectorCount = 0 then
        Problem := 'there is no free space'
      else
        Problem := 'no free region holds ' + SizeText(Wanted.SectorCount, FSectorSize);
      Exit;
    end;
  end
  else
  begin
    Start := Wanted.FirstSector;
    if not FindFreeRegionAt(Start, Region) then
    begin
      Problem := 'sector ' + IntToStr(Start) + ' is not free (or outside the usable sectors ' +
        IntToStr(FFirstUsable) + '-' + IntToStr(FLastUsable) + ')';
      Exit;
    end;
    Available := Region.LastSector - Start + 1;
  end;
  Count := Wanted.SectorCount;
  if Count = 0 then
    Count := Available;
  if Count > Available then
  begin
    Problem := 'only ' + SizeText(Available, FSectorSize) + ' are free from sector ' + IntToStr(Start);
    Exit;
  end;

  Entry := Default(TPartitionEntry);
  Entry.Number := Number;
  Entry.FirstSector := Start;
  Entry.LastSector := Start + Count - 1;
  Entry.TypeGuid := Wanted.TypeGuid;
  Entry.MbrType := Wanted.MbrType;
  Entry.Name := Wanted.Name;
  Entry.IsBootable := Wanted.IsBootable;
  if FKind = TableKindGpt then
    Entry.UniqueGuid := NewRandomGuid;
  AppendEntry(Entry);
  Problem := '';
  Result := True;
end;

function TPartitionTable.DeletePartition(Number: LongWord; out Problem: string): Boolean;
var
  Index: Integer;
begin
  Result := False;
  Problem := EditProblem;
  if Problem <> '' then
    Exit;
  Index := IndexOfNumber(Number);
  if Index < 0 then
  begin
    Problem := 'there is no partition ' + IntToStr(Number);
    Exit;
  end;
  Delete(FPartitions, Index, 1);
  Result := True;
end;

function TPartitionTable.ResizePartition(Number: LongWord; NewSectorCount: QWord; out Problem: string): Boolean;
var
  Index: Integer;
  Largest: QWord;
begin
  Result := False;
  Problem := EditProblem;
  if Problem <> '' then
    Exit;
  Index := IndexOfNumber(Number);
  if Index < 0 then
  begin
    Problem := 'there is no partition ' + IntToStr(Number);
    Exit;
  end;
  if NewSectorCount = 0 then
  begin
    Problem := 'a partition needs at least one sector';
    Exit;
  end;
  Largest := LargestSectorCountOf(Number);
  if NewSectorCount > Largest then
  begin
    Problem := 'partition ' + IntToStr(Number) + ' can grow to ' + SizeText(Largest, FSectorSize) +
      ' at most (the next partition or the end of the usable sectors)';
    Exit;
  end;
  FPartitions[Index].LastSector := FPartitions[Index].FirstSector + NewSectorCount - 1;
  Result := True;
end;

function TPartitionTable.RenamePartition(Number: LongWord; const NewName: string; out Problem: string): Boolean;
var
  Index: Integer;
begin
  Result := False;
  Problem := EditProblem;
  if Problem = '' then
    if FKind <> TableKindGpt then
      Problem := 'only GPT partitions have names'
    else if NameLengthInUtf16(NewName) > GptNameLength then
      Problem := 'the name is longer than ' + IntToStr(GptNameLength) + ' UTF-16 characters';
  if Problem <> '' then
    Exit;
  Index := IndexOfNumber(Number);
  if Index < 0 then
  begin
    Problem := 'there is no partition ' + IntToStr(Number);
    Exit;
  end;
  FPartitions[Index].Name := NewName;
  Result := True;
end;

function TPartitionTable.ChangeType(Number: LongWord; constref TypeGuid: TPartitionGuid; MbrType: Byte;
  out Problem: string): Boolean;
var
  Index: Integer;
begin
  Result := False;
  Problem := EditProblem;
  if Problem = '' then
    if (FKind = TableKindGpt) and GuidIsZero(TypeGuid) then
      Problem := 'the type has no GPT type GUID'
    else if (FKind = TableKindMbr) and (MbrType = 0) then
      Problem := 'the type has no MBR type byte';
  if Problem <> '' then
    Exit;
  Index := IndexOfNumber(Number);
  if Index < 0 then
  begin
    Problem := 'there is no partition ' + IntToStr(Number);
    Exit;
  end;
  if FKind = TableKindGpt then
    FPartitions[Index].TypeGuid := TypeGuid
  else
    FPartitions[Index].MbrType := MbrType;
  Result := True;
end;

function TPartitionTable.SetBootable(Number: LongWord; Bootable: Boolean; out Problem: string): Boolean;
var
  Index: Integer;
begin
  Result := False;
  Problem := EditProblem;
  if (Problem = '') and (FKind <> TableKindMbr) then
    Problem := 'only MBR partitions have the bootable flag';
  if Problem <> '' then
    Exit;
  Index := IndexOfNumber(Number);
  if Index < 0 then
  begin
    Problem := 'there is no partition ' + IntToStr(Number);
    Exit;
  end;
  FPartitions[Index].IsBootable := Bootable;
  Result := True;
end;

function TPartitionTable.FindProblems: TStringArray;

  procedure Report(const Text: string);
  begin
    SetLength(Result, Length(Result) + 1);
    Result[High(Result)] := Text;
  end;

var
  Index, Other: Integer;
  Entry: TPartitionEntry;
  Title: string;
  Container: Integer;
begin
  Result := nil;
  if FKind = TableKindNone then
    Exit;
  if FLastUsable < FFirstUsable then
    Report('the disk is too small for a ' + TableKindName(FKind) + ' table');
  Container := -1;
  for Index := 0 to High(FPartitions) do
    if FPartitions[Index].IsExtended then
      Container := Index;
  for Index := 0 to High(FPartitions) do
  begin
    Entry := FPartitions[Index];
    Title := 'partition ' + IntToStr(Entry.Number);
    if Entry.LastSector < Entry.FirstSector then
      Report(Title + ' ends before it starts');
    if (Entry.FirstSector < FFirstUsable) or (Entry.LastSector > FLastUsable) then
      Report(Title + ' (sectors ' + IntToStr(Entry.FirstSector) + '-' + IntToStr(Entry.LastSector) +
        ') lies outside the usable sectors ' + IntToStr(FFirstUsable) + '-' + IntToStr(FLastUsable));
    if (Index > 0) and (FPartitions[Index - 1].Number = Entry.Number) then
      Report('partition number ' + IntToStr(Entry.Number) + ' is used twice');
    case FKind of
      TableKindGpt:
        begin
          if (Entry.Number = 0) or (Entry.Number > FEntrySlots) then
            Report(Title + ' has no slot in the entry array of ' + IntToStr(FEntrySlots));
          if NameLengthInUtf16(Entry.Name) > GptNameLength then
            Report(Title + ' has a name longer than ' + IntToStr(GptNameLength) + ' UTF-16 characters');
          if GuidIsZero(Entry.TypeGuid) then
            Report(Title + ' has no type');
        end;
      TableKindMbr:
        begin
          if (Entry.FirstSector > MbrLargestSector) or (Entry.LastSector - Entry.FirstSector >= MbrLargestSector) then
            Report(Title + ' does not fit the 32-bit fields of an MBR');
          if not Entry.IsLogical and ((Entry.Number = 0) or (Entry.Number > MbrPrimarySlots)) then
            Report(Title + ' is no primary slot (1-4)');
          if Entry.IsLogical and ((Container < 0) or (Entry.FirstSector < FPartitions[Container].FirstSector) or
             (Entry.LastSector > FPartitions[Container].LastSector)) then
            Report(Title + ' lies outside its extended partition');
        end;
    end;
    for Other := Index + 1 to High(FPartitions) do
      if not Entry.IsExtended and not FPartitions[Other].IsExtended and
         (Entry.FirstSector <= FPartitions[Other].LastSector) and (FPartitions[Other].FirstSector <= Entry.LastSector) then
        Report(Title + ' overlaps partition ' + IntToStr(FPartitions[Other].Number));
  end;
end;

end.
