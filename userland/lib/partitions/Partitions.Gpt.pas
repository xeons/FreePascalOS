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
  The GUID partition table (UEFI specification, chapter 5).

  A GPT disk keeps its table twice. Sector 0 is a protective MBR (one
  entry of type EEh, Partitions.Mbr), sector 1 the primary header,
  followed by the entry array (128 entries of 128 bytes: 32 sectors of
  512 bytes, 4 of 4096); the backup entry array lies just before the
  last sector, which holds the backup header. Each header carries a
  CRC-32 of itself (taken with that field zero) and one of its entry
  array. The sectors between the arrays are the usable ones.

  ReadGpt takes the primary copy when it is whole and the backup when
  it is not, and says so in its notes, as it does for a backup header
  that is not on the last sector (the disk was enlarged). The table it
  returns always reaches to the end of the disk as it is now, so
  writing it moves the backup there. WriteGpt writes the backup array
  and header first, then the primary ones, then the protective MBR,
  and flushes.
}
unit Partitions.Gpt;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Partitions.Sectors,
  Partitions.Tables;

type
  TGptReadResult = (
    { No GPT header in either place. }
    GptNotFound,
    { Read; Notes may say a copy was damaged or misplaced. }
    GptRead,
    { Headers were found but neither copy is whole. }
    GptDamaged);

{ True if sector 1 of Device holds a GPT header's signature (whole or
  not). }
function DeviceHasGptSignature(Device: TSectorDevice): Boolean;
function ReadGpt(Device: TSectorDevice; out Table: TPartitionTable; out Notes: TStringArray): TGptReadResult;
function WriteGpt(Device: TSectorDevice; Table: TPartitionTable; out Problem: string): Boolean;

implementation

uses
  Compression.CyclicRedundancy,
  Partitions.Guids,
  Partitions.Mbr;

const
  GptSignature = QWord($5452415020494645); { 'EFI PART' }
  GptRevision = $00010000;
  GptHeaderBytes = 92;
  { The largest entry array read: 1 MiB (the usual one is 16 KiB). }
  LargestEntryArrayBytes = 1024 * 1024;

type
  TGptHeader = packed record
    Signature: QWord;
    Revision: LongWord;
    HeaderSize: LongWord;
    HeaderChecksum: LongWord;
    Reserved: LongWord;
    CurrentSector: QWord;
    BackupSector: QWord;
    FirstUsableSector: QWord;
    LastUsableSector: QWord;
    DiskGuid: TPartitionGuid;
    EntryArraySector: QWord;
    EntryCount: LongWord;
    EntrySize: LongWord;
    EntryArrayChecksum: LongWord;
  end;

  TGptEntry = packed record
    TypeGuid: TPartitionGuid;
    UniqueGuid: TPartitionGuid;
    FirstSector: QWord;
    LastSector: QWord;
    Attributes: QWord;
    Name: array[0..GptNameLength - 1] of Word;
  end;
  PGptEntry = ^TGptEntry;

  { One copy of the table as read. }
  TGptCopy = record
    IsWhole: Boolean;
    Problem: string;
    Header: TGptHeader;
    Entries: TBytes;
  end;

function Crc32Of(const Data; Count: SizeInt): LongWord;
begin
  Result := Crc32(0, @Data, Count);
end;

function HeaderChecksum(constref Sector: TBytes; HeaderSize: LongWord): LongWord;
var
  SectorCopy: TBytes;
begin
  SectorCopy := Copy(Sector, 0, HeaderSize);
  FillChar(SectorCopy[16], 4, 0);
  Result := Crc32Of(SectorCopy[0], HeaderSize);
end;

function DeviceHasGptSignature(Device: TSectorDevice): Boolean;
var
  Sector: TBytes;
begin
  Sector := Device.ReadSectorBytes(1, 1);
  Result := (Sector <> nil) and (PQWord(@Sector[0])^ = GptSignature);
end;

function ReadCopy(Device: TSectorDevice; HeaderSector: QWord): TGptCopy;
var
  Sector: TBytes;
  ArrayBytes: QWord;
  ArraySectors: QWord;
begin
  Result := Default(TGptCopy);
  Result.IsWhole := False;
  Sector := Device.ReadSectorBytes(HeaderSector, 1);
  if Sector = nil then
  begin
    Result.Problem := 'sector ' + IntToStr(HeaderSector) + ' cannot be read';
    Exit;
  end;
  Move(Sector[0], Result.Header, SizeOf(TGptHeader));
  if Result.Header.Signature <> GptSignature then
  begin
    Result.Problem := 'no header';
    Exit;
  end;
  if (Result.Header.HeaderSize < GptHeaderBytes) or (Result.Header.HeaderSize > Device.SectorSize) then
  begin
    Result.Problem := 'the header size is ' + IntToStr(Result.Header.HeaderSize);
    Exit;
  end;
  if HeaderChecksum(Sector, Result.Header.HeaderSize) <> Result.Header.HeaderChecksum then
  begin
    Result.Problem := 'the header checksum is wrong';
    Exit;
  end;
  if Result.Header.CurrentSector <> HeaderSector then
  begin
    Result.Problem := 'the header says it is at sector ' + IntToStr(Result.Header.CurrentSector);
    Exit;
  end;
  if (Result.Header.EntrySize < SizeOf(TGptEntry)) or (Result.Header.EntrySize mod 8 <> 0) then
  begin
    Result.Problem := 'the entry size is ' + IntToStr(Result.Header.EntrySize);
    Exit;
  end;
  ArrayBytes := QWord(Result.Header.EntryCount) * Result.Header.EntrySize;
  if (ArrayBytes = 0) or (ArrayBytes > LargestEntryArrayBytes) then
  begin
    Result.Problem := 'the entry array is ' + IntToStr(ArrayBytes) + ' bytes';
    Exit;
  end;
  ArraySectors := (ArrayBytes + Device.SectorSize - 1) div Device.SectorSize;
  if (Result.Header.EntryArraySector >= Device.SectorCount) or
     (ArraySectors > Device.SectorCount - Result.Header.EntryArraySector) then
  begin
    Result.Problem := 'the entry array lies past the end of the disk';
    Exit;
  end;
  Result.Entries := Device.ReadSectorBytes(Result.Header.EntryArraySector, LongWord(ArraySectors));
  if Result.Entries = nil then
  begin
    Result.Problem := 'the entry array cannot be read';
    Exit;
  end;
  if Crc32Of(Result.Entries[0], ArrayBytes) <> Result.Header.EntryArrayChecksum then
  begin
    Result.Problem := 'the entry array checksum is wrong';
    Exit;
  end;
  Result.IsWhole := True;
end;

function DecodeName(constref Entry: TGptEntry): string;
var
  Units: UnicodeString;
  Count: Integer;
begin
  Count := 0;
  while (Count < GptNameLength) and (Entry.Name[Count] <> 0) do
    Inc(Count);
  SetLength(Units, Count);
  if Count > 0 then
    Move(Entry.Name[0], Units[1], Count * SizeOf(WideChar));
  Result := UTF8Encode(Units);
end;

procedure EncodeName(const Name: string; var Entry: TGptEntry);
var
  Units: UnicodeString;
  Count: Integer;
begin
  FillChar(Entry.Name, SizeOf(Entry.Name), 0);
  Units := UTF8Decode(Name);
  Count := Length(Units);
  if Count > GptNameLength then
    Count := GptNameLength;
  if Count > 0 then
    Move(Units[1], Entry.Name[0], Count * SizeOf(WideChar));
end;

procedure AddNote(var Notes: TStringArray; const Text: string);
begin
  SetLength(Notes, Length(Notes) + 1);
  Notes[High(Notes)] := Text;
end;

function BuildTable(Device: TSectorDevice; constref Chosen: TGptCopy; var Notes: TStringArray): TPartitionTable;
var
  Slots: LongWord;
  FirstUsable: QWord;
  Index: LongWord;
  Raw: PGptEntry;
  Entry: TPartitionEntry;
  ArraySectors: QWord;
  LastUsable: QWord;
begin
  Result := TPartitionTable.Create(TableKindGpt, Device.SectorSize, Device.SectorCount);
  Slots := Chosen.Header.EntryCount;
  Result.SetEntrySlots(Slots);
  Result.SetDiskGuid(Chosen.Header.DiskGuid);
  ArraySectors := GptEntryArraySectors(Device.SectorSize, Slots);
  FirstUsable := Chosen.Header.FirstUsableSector;
  if FirstUsable < 2 + ArraySectors then
    FirstUsable := 2 + ArraySectors;
  LastUsable := 0;
  if Device.SectorCount > ArraySectors + 2 then
    LastUsable := Device.SectorCount - 2 - ArraySectors;
  if LastUsable <> Chosen.Header.LastUsableSector then
    AddNote(Notes, 'the table''s usable sectors end at ' + IntToStr(Chosen.Header.LastUsableSector) +
      ', the disk''s at ' + IntToStr(LastUsable) + ': writing the table moves the backup to the end');
  Result.SetUsableSectors(FirstUsable, LastUsable);
  for Index := 0 to Slots - 1 do
  begin
    Raw := PGptEntry(@Chosen.Entries[QWord(Index) * Chosen.Header.EntrySize]);
    if GuidIsZero(Raw^.TypeGuid) then
      Continue;
    Entry := Default(TPartitionEntry);
    Entry.Number := Index + 1;
    Entry.FirstSector := Raw^.FirstSector;
    Entry.LastSector := Raw^.LastSector;
    Entry.TypeGuid := Raw^.TypeGuid;
    Entry.UniqueGuid := Raw^.UniqueGuid;
    Entry.Attributes := Raw^.Attributes;
    Entry.Name := DecodeName(Raw^);
    Result.AppendEntry(Entry);
  end;
end;

function ReadGpt(Device: TSectorDevice; out Table: TPartitionTable; out Notes: TStringArray): TGptReadResult;
var
  Primary, Backup: TGptCopy;
  LastSector: QWord;
  BackupSector: QWord;
  Sector0: TBytes;
begin
  Table := nil;
  Notes := nil;
  LastSector := Device.SectorCount - 1;
  Primary := ReadCopy(Device, 1);
  BackupSector := LastSector;
  if Primary.IsWhole and (Primary.Header.BackupSector > 1) and (Primary.Header.BackupSector <= LastSector) then
    BackupSector := Primary.Header.BackupSector;
  Backup := ReadCopy(Device, BackupSector);
  if not Backup.IsWhole and (BackupSector <> LastSector) then
  begin
    BackupSector := LastSector;
    Backup := ReadCopy(Device, BackupSector);
  end;
  if not Primary.IsWhole and not Backup.IsWhole then
  begin
    if (Primary.Problem = 'no header') and (Backup.Problem = 'no header') then
      Exit(GptNotFound);
    AddNote(Notes, 'primary GPT: ' + Primary.Problem);
    AddNote(Notes, 'backup GPT: ' + Backup.Problem);
    Exit(GptDamaged);
  end;
  if not Primary.IsWhole then
    AddNote(Notes, 'the primary GPT is damaged (' + Primary.Problem + '); the backup is used, and writing the ' +
      'table repairs the primary')
  else if not Backup.IsWhole then
    AddNote(Notes, 'the backup GPT at sector ' + IntToStr(BackupSector) + ' is damaged (' + Backup.Problem +
      '); writing the table repairs it')
  else if Primary.Header.EntryArrayChecksum <> Backup.Header.EntryArrayChecksum then
    AddNote(Notes, 'the primary and backup entry arrays differ; the primary is used');
  if Backup.IsWhole and (BackupSector <> LastSector) then
    AddNote(Notes, 'the backup GPT header is at sector ' + IntToStr(BackupSector) + ', not on the last sector ' +
      IntToStr(LastSector));
  Sector0 := Device.ReadSectorBytes(0, 1);
  if (Sector0 = nil) or not SectorHasMbrMark(Sector0) or not SectorHasProtectiveEntry(Sector0) then
    AddNote(Notes, 'sector 0 holds no protective MBR; writing the table puts one there');
  if Primary.IsWhole then
    Table := BuildTable(Device, Primary, Notes)
  else
    Table := BuildTable(Device, Backup, Notes);
  Result := GptRead;
end;

function BuildHeaderSector(Table: TPartitionTable; SectorSize: LongWord; Current, Other, ArraySector: QWord;
  ArrayChecksum: LongWord): TBytes;
var
  Header: TGptHeader;
begin
  Header := Default(TGptHeader);
  Header.Signature := GptSignature;
  Header.Revision := GptRevision;
  Header.HeaderSize := GptHeaderBytes;
  Header.CurrentSector := Current;
  Header.BackupSector := Other;
  Header.FirstUsableSector := Table.FirstUsableSector;
  Header.LastUsableSector := Table.LastUsableSector;
  Header.DiskGuid := Table.DiskGuid;
  Header.EntryArraySector := ArraySector;
  Header.EntryCount := Table.EntrySlots;
  Header.EntrySize := SizeOf(TGptEntry);
  Header.EntryArrayChecksum := ArrayChecksum;
  Result := nil;
  SetLength(Result, SectorSize);
  FillChar(Result[0], SectorSize, 0);
  Move(Header, Result[0], SizeOf(Header));
  Header.HeaderChecksum := HeaderChecksum(Result, GptHeaderBytes);
  Move(Header, Result[0], SizeOf(Header));
end;

function BuildEntryArray(Table: TPartitionTable; ArraySectors: QWord): TBytes;
var
  Index: Integer;
  Partition: TPartitionEntry;
  Raw: TGptEntry;
begin
  Result := nil;
  SetLength(Result, ArraySectors * Table.SectorSize);
  FillChar(Result[0], Length(Result), 0);
  for Index := 0 to Table.PartitionCount - 1 do
  begin
    Partition := Table.PartitionAt(Index);
    Raw := Default(TGptEntry);
    Raw.TypeGuid := Partition.TypeGuid;
    Raw.UniqueGuid := Partition.UniqueGuid;
    if GuidIsZero(Raw.UniqueGuid) then
      Raw.UniqueGuid := NewRandomGuid;
    Raw.FirstSector := Partition.FirstSector;
    Raw.LastSector := Partition.LastSector;
    Raw.Attributes := Partition.Attributes;
    EncodeName(Partition.Name, Raw);
    Move(Raw, Result[QWord(Partition.Number - 1) * SizeOf(TGptEntry)], SizeOf(Raw));
  end;
end;

function WriteGpt(Device: TSectorDevice; Table: TPartitionTable; out Problem: string): Boolean;
var
  Problems: TStringArray;
  ArraySectors: QWord;
  Entries: TBytes;
  ArrayChecksum: LongWord;
  LastSector: QWord;
  BackupArraySector: QWord;
  Sector0: TBytes;
begin
  Result := False;
  Problem := '';
  if (Table.Kind <> TableKindGpt) or (Table.SectorSize <> Device.SectorSize) or
     (Table.SectorCount <> Device.SectorCount) then
  begin
    Problem := 'the table was made for another disk';
    Exit;
  end;
  Problems := Table.FindProblems;
  if Problems <> nil then
  begin
    Problem := Problems[0];
    Exit;
  end;
  ArraySectors := GptEntryArraySectors(Device.SectorSize, Table.EntrySlots);
  LastSector := Device.SectorCount - 1;
  BackupArraySector := LastSector - ArraySectors;
  if (Table.FirstUsableSector < 2 + ArraySectors) or (Table.LastUsableSector >= BackupArraySector) then
  begin
    Problem := 'the usable sectors overlap the entry arrays';
    Exit;
  end;
  Entries := BuildEntryArray(Table, ArraySectors);
  ArrayChecksum := Crc32Of(Entries[0], QWord(Table.EntrySlots) * SizeOf(TGptEntry));
  if not Device.WriteSectorBytes(BackupArraySector, Entries) or
     not Device.WriteSectorBytes(LastSector, BuildHeaderSector(Table, Device.SectorSize, LastSector, 1,
       BackupArraySector, ArrayChecksum)) then
  begin
    Problem := 'the backup GPT cannot be written';
    Exit;
  end;
  if not Device.WriteSectorBytes(2, Entries) or
     not Device.WriteSectorBytes(1, BuildHeaderSector(Table, Device.SectorSize, 1, LastSector, 2, ArrayChecksum)) then
  begin
    Problem := 'the primary GPT cannot be written';
    Exit;
  end;
  Sector0 := Device.ReadSectorBytes(0, 1);
  if not Device.WriteSectorBytes(0, BuildProtectiveMbr(Sector0, Device.SectorSize, Device.SectorCount)) then
  begin
    Problem := 'the protective MBR cannot be written';
    Exit;
  end;
  if not Device.Flush then
  begin
    Problem := 'the disk could not be flushed';
    Exit;
  end;
  Result := True;
end;

end.
