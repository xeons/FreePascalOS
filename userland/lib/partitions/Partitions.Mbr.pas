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
  The MBR partition table: sector 0 with its boot code (bytes 0-439),
  the disk signature (440), four primary entries of 16 bytes (446) and
  the 55h AAh mark (510). An extended partition holds a chain of
  extended boot records, one per logical partition: each describes its
  partition relative to itself and links to the next relative to the
  start of the extended partition.

  ReadMbr reads primary and logical partitions. WriteMbr writes the
  primary ones (a table with an extended partition is not written),
  keeping the boot code there is; it also clears the GPT headers a
  former GPT left, so that nothing takes the disk for GPT again.
  BuildProtectiveMbr is the sector 0 of a GPT disk.

  The CHS fields are filled in for a geometry of 255 heads and 63
  sectors a track, past cylinder 1023 with the "use LBA" value
  (1023/254/63), as current tools write them; nothing reads them.
}
unit Partitions.Mbr;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Partitions.Sectors,
  Partitions.Tables;

const
  MbrBootCodeBytes = 440;
  MbrSignatureOffset = 440;
  MbrEntriesOffset = 446;
  MbrEntryBytes = 16;
  MbrMarkOffset = 510;

{ True if Sector (at least 512 bytes) ends with 55h AAh. }
function SectorHasMbrMark(const Sector: TBytes): Boolean;
{ True if one of its four entries is of type EEh. }
function SectorHasProtectiveEntry(const Sector: TBytes): Boolean;

{ The MBR table of Device, Sector 0 already read (Notes: what was odd,
  such as a broken chain of logical partitions). }
function ReadMbr(Device: TSectorDevice; const Sector: TBytes; out Table: TPartitionTable;
  out Notes: TStringArray): Boolean;
function WriteMbr(Device: TSectorDevice; Table: TPartitionTable; out Problem: string): Boolean;

{ Sector 0 of a GPT disk: one entry of type EEh over the whole disk (at
  most 2^32 - 1 sectors), the boot code of OldSector kept when it had
  the mark. }
function BuildProtectiveMbr(const OldSector: TBytes; SectorSize: LongWord; SectorCount: QWord): TBytes;

implementation

uses
  Partitions.Types;

const
  MaximumLogicalPartitions = 128;
  GptHeaderSignatureText: string[8] = 'EFI PART';
  ActiveFlag = $80;

function ReadLongWord(const Data: TBytes; Offset: Integer): LongWord;
begin
  Result := LongWord(Data[Offset]) or (LongWord(Data[Offset + 1]) shl 8) or (LongWord(Data[Offset + 2]) shl 16) or
    (LongWord(Data[Offset + 3]) shl 24);
end;

procedure WriteLongWord(var Data: TBytes; Offset: Integer; Value: LongWord);
begin
  Data[Offset] := Byte(Value);
  Data[Offset + 1] := Byte(Value shr 8);
  Data[Offset + 2] := Byte(Value shr 16);
  Data[Offset + 3] := Byte(Value shr 24);
end;

function SectorHasMbrMark(const Sector: TBytes): Boolean;
begin
  Result := (Length(Sector) >= 512) and (Sector[MbrMarkOffset] = $55) and (Sector[MbrMarkOffset + 1] = $AA);
end;

function EntryOffset(Slot: Integer): Integer;
begin
  Result := MbrEntriesOffset + Slot * MbrEntryBytes;
end;

function SectorHasProtectiveEntry(const Sector: TBytes): Boolean;
var
  Slot: Integer;
begin
  if Length(Sector) < 512 then
    Exit(False);
  for Slot := 0 to MbrPrimarySlots - 1 do
    if Sector[EntryOffset(Slot) + 4] = MbrTypeGptProtective then
      Exit(True);
  Result := False;
end;

{ The CHS bytes of Sector: head, sector and cylinder high bits, cylinder
  low bits. }
procedure EncodeChs(Sector: QWord; var Data: TBytes; Offset: Integer);
const
  Heads = 255;
  SectorsPerTrack = 63;
var
  Cylinder, Head, SectorInTrack: QWord;
begin
  Cylinder := Sector div (Heads * SectorsPerTrack);
  if Cylinder > 1023 then
  begin
    Data[Offset] := $FE;
    Data[Offset + 1] := $FF;
    Data[Offset + 2] := $FF;
    Exit;
  end;
  Head := (Sector div SectorsPerTrack) mod Heads;
  SectorInTrack := Sector mod SectorsPerTrack + 1;
  Data[Offset] := Byte(Head);
  Data[Offset + 1] := Byte(SectorInTrack or ((Cylinder shr 2) and $C0));
  Data[Offset + 2] := Byte(Cylinder);
end;

procedure EncodeEntry(var Data: TBytes; Offset: Integer; Status, MbrType: Byte; First, Count: QWord);
begin
  Data[Offset] := Status;
  EncodeChs(First, Data, Offset + 1);
  Data[Offset + 4] := MbrType;
  EncodeChs(First + Count - 1, Data, Offset + 5);
  WriteLongWord(Data, Offset + 8, LongWord(First));
  WriteLongWord(Data, Offset + 12, LongWord(Count));
end;

procedure AddNote(var Notes: TStringArray; const Text: string);
begin
  SetLength(Notes, Length(Notes) + 1);
  Notes[High(Notes)] := Text;
end;

procedure ReadLogicalPartitions(Device: TSectorDevice; Table: TPartitionTable; ExtendedStart, ExtendedCount: QWord;
  var Notes: TStringArray);
var
  RecordSector: QWord;
  Linked: QWord;
  Sector: TBytes;
  Number: LongWord;
  Visited: Integer;
  Entry: TPartitionEntry;
  First, Count: QWord;
begin
  RecordSector := ExtendedStart;
  Number := FirstLogicalNumber;
  for Visited := 1 to MaximumLogicalPartitions do
  begin
    Sector := Device.ReadSectorBytes(RecordSector, 1);
    if (Sector = nil) or not SectorHasMbrMark(Sector) then
    begin
      AddNote(Notes, 'the extended boot record at sector ' + IntToStr(RecordSector) + ' is unreadable or unmarked');
      Exit;
    end;
    First := ReadLongWord(Sector, EntryOffset(0) + 8);
    Count := ReadLongWord(Sector, EntryOffset(0) + 12);
    if (Sector[EntryOffset(0) + 4] <> MbrTypeEmpty) and (Count > 0) then
    begin
      Entry := Default(TPartitionEntry);
      Entry.Number := Number;
      Entry.FirstSector := RecordSector + First;
      Entry.LastSector := RecordSector + First + Count - 1;
      Entry.MbrType := Sector[EntryOffset(0) + 4];
      Entry.IsBootable := (Sector[EntryOffset(0)] and ActiveFlag) <> 0;
      Entry.IsLogical := True;
      Table.AppendEntry(Entry);
      Inc(Number);
    end;
    Linked := ReadLongWord(Sector, EntryOffset(1) + 8);
    if (Sector[EntryOffset(1) + 4] = MbrTypeEmpty) or (Linked = 0) then
      Exit;
    if Linked >= ExtendedCount then
    begin
      AddNote(Notes, 'the chain of logical partitions leaves its extended partition');
      Exit;
    end;
    RecordSector := ExtendedStart + Linked;
  end;
  AddNote(Notes, 'the chain of logical partitions is longer than ' + IntToStr(MaximumLogicalPartitions));
end;

function ReadMbr(Device: TSectorDevice; const Sector: TBytes; out Table: TPartitionTable;
  out Notes: TStringArray): Boolean;
var
  Slot: Integer;
  Offset: Integer;
  Entry: TPartitionEntry;
  First, Count: QWord;
begin
  Notes := nil;
  Table := TPartitionTable.Create(TableKindMbr, Device.SectorSize, Device.SectorCount);
  Table.SetDiskSignature(ReadLongWord(Sector, MbrSignatureOffset));
  for Slot := 0 to MbrPrimarySlots - 1 do
  begin
    Offset := EntryOffset(Slot);
    First := ReadLongWord(Sector, Offset + 8);
    Count := ReadLongWord(Sector, Offset + 12);
    if (Sector[Offset + 4] = MbrTypeEmpty) or (Count = 0) then
      Continue;
    Entry := Default(TPartitionEntry);
    Entry.Number := Slot + 1;
    Entry.FirstSector := First;
    Entry.LastSector := First + Count - 1;
    Entry.MbrType := Sector[Offset + 4];
    Entry.IsBootable := (Sector[Offset] and ActiveFlag) <> 0;
    Entry.IsExtended := MbrTypeIsExtended(Entry.MbrType);
    Table.AppendEntry(Entry);
    if Entry.IsExtended then
      ReadLogicalPartitions(Device, Table, First, Count, Notes);
  end;
  Result := True;
end;

{ Clears a GPT header (signature "EFI PART") at Sector. }
procedure ClearGptHeaderAt(Device: TSectorDevice; Sector: QWord);
var
  Data: TBytes;
begin
  Data := Device.ReadSectorBytes(Sector, 1);
  if (Data <> nil) and (CompareByte(Data[0], GptHeaderSignatureText[1], 8) = 0) then
  begin
    FillChar(Data[0], Length(Data), 0);
    Device.WriteSectorBytes(Sector, Data);
  end;
end;

function WriteMbr(Device: TSectorDevice; Table: TPartitionTable; out Problem: string): Boolean;
var
  Sector: TBytes;
  Index: Integer;
  Entry: TPartitionEntry;
  Status: Byte;
begin
  Result := False;
  Problem := '';
  if Table.HasExtendedPartition then
  begin
    Problem := 'tables with an extended partition are not written';
    Exit;
  end;
  Sector := Device.ReadSectorBytes(0, 1);
  if Sector = nil then
  begin
    Problem := 'sector 0 cannot be read';
    Exit;
  end;
  { Boot code stays only where there was an MBR (or protective MBR). }
  if not SectorHasMbrMark(Sector) then
    FillChar(Sector[0], Length(Sector), 0);
  FillChar(Sector[MbrSignatureOffset], Length(Sector) - MbrSignatureOffset, 0);
  WriteLongWord(Sector, MbrSignatureOffset, Table.DiskSignature);
  for Index := 0 to Table.PartitionCount - 1 do
  begin
    Entry := Table.PartitionAt(Index);
    Status := 0;
    if Entry.IsBootable then
      Status := ActiveFlag;
    EncodeEntry(Sector, EntryOffset(Integer(Entry.Number) - 1), Status, Entry.MbrType, Entry.FirstSector,
      Entry.LastSector - Entry.FirstSector + 1);
  end;
  Sector[MbrMarkOffset] := $55;
  Sector[MbrMarkOffset + 1] := $AA;
  if not Device.WriteSectorBytes(0, Sector) then
  begin
    Problem := 'sector 0 cannot be written';
    Exit;
  end;
  ClearGptHeaderAt(Device, 1);
  ClearGptHeaderAt(Device, Device.SectorCount - 1);
  if not Device.Flush then
  begin
    Problem := 'the disk could not be flushed';
    Exit;
  end;
  Result := True;
end;

function BuildProtectiveMbr(const OldSector: TBytes; SectorSize: LongWord; SectorCount: QWord): TBytes;
var
  Count: QWord;
begin
  Result := nil;
  SetLength(Result, SectorSize);
  FillChar(Result[0], SectorSize, 0);
  if SectorHasMbrMark(OldSector) then
    Move(OldSector[0], Result[0], MbrBootCodeBytes);
  Count := SectorCount - 1;
  if Count > MbrLargestSector then
    Count := MbrLargestSector;
  EncodeEntry(Result, EntryOffset(0), 0, MbrTypeGptProtective, 1, Count);
  { The protective entry's last CHS is always the "use LBA" value. }
  Result[EntryOffset(0) + 5] := $FF;
  Result[EntryOffset(0) + 6] := $FF;
  Result[EntryOffset(0) + 7] := $FF;
  Result[MbrMarkOffset] := $55;
  Result[MbrMarkOffset + 1] := $AA;
end;

end.
