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
  Host test of the partitioning library, userland/lib/partitions
  (make partition-test):

  - GUIDs as GPT stores them, and the partition types by every
    spelling (short name, gdisk code, MBR byte, GUID);
  - GPT on 512- and 4096-byte sectors: an empty table's usable sectors,
    partitions added at 1 MiB boundaries and filling free space, the
    table read back the same, both copies' checksums, a damaged primary
    or backup copy read from the other and repaired by writing, both
    damaged, a disk enlarged (the backup moved to its new end);
  - editing: numbers, overlaps, sizes past the free space, deletion,
    resizing up to the next partition, names, free regions;
  - MBR: primary partitions written and read back, the slot limit, the
    old GPT headers cleared;
  - the file systems recognized at the start of a partition;
  - against the host's tools, when they are installed: a GPT and an MBR
    written here as sfdisk --dump (and sgdisk -v) sees them, and tables
    sfdisk wrote (GPT names and GUIDs, an extended partition with
    logical ones) as read here.

  Prints every failed check and exits with 1 if there was one.
}
program PartitionTest;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Classes,
  Process,
  Partitions.Sectors,
  Partitions.Guids,
  Partitions.Types,
  Partitions.Tables,
  Partitions.Mbr,
  Partitions.Gpt,
  Partitions.TableIo,
  Partitions.FileSystems;

var
  Failures: Integer = 0;
  Checks: Integer = 0;
  WorkDirectory: string;

procedure Check(Condition: Boolean; const What: string);
begin
  Inc(Checks);
  if not Condition then
  begin
    WriteLn('PARTITION TEST: failed: ', What);
    Inc(Failures);
  end;
end;

procedure CheckNumber(Actual, Expected: QWord; const What: string);
begin
  Check(Actual = Expected, What + ' is ' + IntToStr(Actual) + ', expected ' + IntToStr(Expected));
end;

procedure CheckText(const Actual, Expected, What: string);
begin
  Check(Actual = Expected, What + ' is "' + Actual + '", expected "' + Expected + '"');
end;

{ Repeatable GUIDs for the tests (a 64-bit linear congruential
  generator, wrapping). }
{$push}{$R-}{$Q-}
var
  TestRandomState: QWord = 12345;

procedure TestRandomBytes(Destination: PByte; Count: QWord);
var
  Index: QWord;
begin
  if Count = 0 then
    Exit;
  for Index := 0 to Count - 1 do
  begin
    TestRandomState := TestRandomState * 6364136223846793005 + 1442695040888963407;
    Destination[Index] := Byte(TestRandomState shr 56);
  end;
end;
{$pop}

function TypeGuid(const ShortName: string): TPartitionGuid;
var
  PartitionType: TPartitionType;
begin
  if not FindPartitionType(ShortName, PartitionType) then
    raise Exception.Create('no type ' + ShortName);
  Result := PartitionType.GptGuid;
end;

function MbrTypeOf(const ShortName: string): Byte;
var
  PartitionType: TPartitionType;
begin
  if not FindPartitionType(ShortName, PartitionType) then
    raise Exception.Create('no type ' + ShortName);
  Result := PartitionType.MbrType;
end;

function NewPartition(const ShortName: string; SectorCount: QWord; const Name: string = ''): TNewPartition;
begin
  Result := Default(TNewPartition);
  Result.TypeGuid := TypeGuid(ShortName);
  Result.MbrType := MbrTypeOf(ShortName);
  Result.SectorCount := SectorCount;
  Result.Name := Name;
end;

function Add(Table: TPartitionTable; constref Wanted: TNewPartition; const What: string): LongWord;
var
  Problem: string;
begin
  Check(Table.AddPartition(Wanted, Result, Problem), What + ': ' + Problem);
end;

function Refused(Table: TPartitionTable; constref Wanted: TNewPartition): Boolean;
var
  Number: LongWord;
  Problem: string;
begin
  Result := not Table.AddPartition(Wanted, Number, Problem) and (Problem <> '');
end;

procedure WriteTable(Device: TSectorDevice; Table: TPartitionTable; const What: string);
var
  Problem: string;
begin
  Check(WritePartitionTable(Device, Table, Problem), What + ': ' + Problem);
end;

function ReadTable(Device: TSectorDevice; out Notes: TStringArray): TPartitionTable;
begin
  ReadPartitionTable(Device, Result, Notes);
end;

{ --- GUIDs and types --------------------------------------------------- }

procedure TestGuids;
var
  Guid: TPartitionGuid;
  Other: TPartitionGuid;
  Index: Integer;
begin
  Check(TextToGuid('C12A7328-F81F-11D2-BA4B-00A0C93EC93B', Guid), 'the EFI GUID parses');
  CheckNumber(Guid[0], $28, 'byte 0 of the EFI GUID');
  CheckNumber(Guid[3], $C1, 'byte 3 of the EFI GUID');
  CheckNumber(Guid[4], $1F, 'byte 4 of the EFI GUID');
  CheckNumber(Guid[7], $11, 'byte 7 of the EFI GUID');
  CheckNumber(Guid[8], $BA, 'byte 8 of the EFI GUID');
  CheckNumber(Guid[15], $3B, 'byte 15 of the EFI GUID');
  CheckText(GuidToText(Guid), 'C12A7328-F81F-11D2-BA4B-00A0C93EC93B', 'the EFI GUID as text');
  Check(TextToGuid('c12a7328-f81f-11d2-ba4b-00a0c93ec93b', Other) and GuidsAreEqual(Guid, Other),
    'lower case parses the same');
  Check(not TextToGuid('C12A7328F81F-11D2-BA4B-00A0C93EC93B', Other), 'a missing dash is refused');
  Check(not TextToGuid('C12A7328-F81F-11D2-BA4B-00A0C93EC93G', Other), 'a bad digit is refused');
  for Index := 1 to 20 do
  begin
    Guid := NewRandomGuid;
    Check((Guid[7] shr 4 = 4) and (Guid[8] and $C0 = $80), 'a new GUID is version 4, RFC variant');
  end;
end;

procedure TestTypes;
var
  PartitionType: TPartitionType;
begin
  Check(FindPartitionType('efi', PartitionType) and (PartitionType.MbrType = $EF) and
    (PartitionType.GdiskCode = $EF00), 'efi by name');
  Check(FindPartitionType('EF00', PartitionType) and (PartitionType.ShortName = 'efi'), 'efi by gdisk code');
  Check(FindPartitionType('8300', PartitionType) and (PartitionType.ShortName = 'linux'), 'linux by gdisk code');
  Check(FindPartitionType('0x83', PartitionType) and (PartitionType.ShortName = 'linux'), 'linux by MBR byte');
  Check(FindPartitionType('c', PartitionType) and (PartitionType.ShortName = 'fat32') and
    (GuidToText(PartitionType.GptGuid) = 'EBD0A0A2-B9E5-4433-87C0-68B6B72699C7'), 'FAT32 by MBR byte');
  Check(FindPartitionType('0657fd6d-a4ab-43c4-84e5-0933c84b4f4f', PartitionType) and
    (PartitionType.ShortName = 'swap'), 'swap by GUID');
  Check(FindPartitionType('11111111-2222-3333-4444-555555555555', PartitionType) and
    (PartitionType.ShortName = '') and (PartitionType.MbrType = 0), 'an unknown GUID');
  Check(not FindPartitionType('nonsense', PartitionType), 'an unknown name');
  Check(not FindPartitionType('0', PartitionType), 'MBR type 0 is no type');
  CheckText(DescribeGptType(TypeGuid('basic-data')), 'Microsoft basic data', 'basic data described');
  CheckText(ShortNameOfGptType(TypeGuid('fat32')), 'basic-data', 'FAT32''s GUID is basic data');
  CheckText(DescribeMbrType($83), 'Linux filesystem', 'MBR 83h described');
  CheckText(DescribeMbrType($42), 'Type 42', 'an unknown MBR byte');
end;

{ --- GPT --------------------------------------------------------------- }

procedure CheckSameTables(Expected, Actual: TPartitionTable; const What: string);
var
  Index: Integer;
  Left, Right: TPartitionEntry;
begin
  Check(Actual.Kind = Expected.Kind, What + ': the kind');
  CheckNumber(Actual.PartitionCount, Expected.PartitionCount, What + ': partitions');
  CheckNumber(Actual.FirstUsableSector, Expected.FirstUsableSector, What + ': first usable sector');
  CheckNumber(Actual.LastUsableSector, Expected.LastUsableSector, What + ': last usable sector');
  if Actual.Kind = TableKindGpt then
    Check(GuidsAreEqual(Actual.DiskGuid, Expected.DiskGuid), What + ': the disk GUID')
  else
    CheckNumber(Actual.DiskSignature, Expected.DiskSignature, What + ': the disk signature');
  if Actual.PartitionCount <> Expected.PartitionCount then
    Exit;
  for Index := 0 to Expected.PartitionCount - 1 do
  begin
    Left := Expected.PartitionAt(Index);
    Right := Actual.PartitionAt(Index);
    CheckNumber(Right.Number, Left.Number, What + ': a number');
    CheckNumber(Right.FirstSector, Left.FirstSector, What + ': partition ' + IntToStr(Left.Number) + ' start');
    CheckNumber(Right.LastSector, Left.LastSector, What + ': partition ' + IntToStr(Left.Number) + ' end');
    if Actual.Kind = TableKindGpt then
    begin
      Check(GuidsAreEqual(Right.TypeGuid, Left.TypeGuid), What + ': partition ' + IntToStr(Left.Number) + ' type');
      Check(GuidsAreEqual(Right.UniqueGuid, Left.UniqueGuid), What + ': partition ' + IntToStr(Left.Number) + ' GUID');
      CheckText(Right.Name, Left.Name, What + ': partition ' + IntToStr(Left.Number) + ' name');
    end
    else
    begin
      CheckNumber(Right.MbrType, Left.MbrType, What + ': partition ' + IntToStr(Left.Number) + ' type');
      Check(Right.IsBootable = Left.IsBootable, What + ': partition ' + IntToStr(Left.Number) + ' bootable');
    end;
  end;
end;

{ The usual installer layout on a 64 MiB disk of 512-byte sectors. }
function BuildGptLayout(Device: TSectorDevice): TPartitionTable;
var
  Swap: TNewPartition;
begin
  Result := NewPartitionTable(Device, TableKindGpt);
  CheckNumber(Add(Result, NewPartition('efi', 16 * 2048, 'EFI system'), 'the ESP'), 1, 'the ESP''s number');
  Swap := NewPartition('swap', 8 * 2048, 'swap');
  Swap.Number := 3;
  CheckNumber(Add(Result, Swap, 'swap as 3'), 3, 'swap''s number');
  CheckNumber(Add(Result, NewPartition('linux', 0, 'FreePascalOS root'), 'the root'), 2, 'the root''s number');
end;

procedure TestGptLayout;
var
  Device: TMemorySectorDevice;
  Table, Again: TPartitionTable;
  Notes: TStringArray;
  Regions: TFreeRegionArray;
  Entry: TPartitionEntry;
begin
  Device := TMemorySectorDevice.Create(512, 131072);
  Table := BuildGptLayout(Device);
  CheckNumber(Table.FirstUsableSector, 34, 'GPT first usable sector (512)');
  CheckNumber(Table.LastUsableSector, 131072 - 34, 'GPT last usable sector (512)');
  CheckNumber(Table.AlignmentSectors, 2048, 'alignment (512)');
  Entry := Table.PartitionAt(0);
  CheckNumber(Entry.FirstSector, 2048, 'the ESP starts at 1 MiB');
  CheckNumber(Entry.LastSector, 2048 + 32768 - 1, 'the ESP is 16 MiB');
  Entry := Table.PartitionAt(2);
  CheckNumber(Entry.FirstSector, 34816, 'swap follows the ESP');
  Entry := Table.PartitionAt(1);
  CheckNumber(Entry.FirstSector, 34816 + 16384, 'the root follows swap');
  CheckNumber(Entry.LastSector, Table.LastUsableSector, 'the root fills the rest');
  Regions := Table.FreeRegions;
  CheckNumber(Length(Regions), 1, 'free regions left');
  if Length(Regions) = 1 then
  begin
    CheckNumber(Regions[0].FirstSector, 34, 'the free region before the ESP starts');
    CheckNumber(Regions[0].LastSector, 2047, 'and ends at 1 MiB');
  end;
  Check(Refused(Table, NewPartition('linux', 0)), 'nothing more fits (alignment)');
  WriteTable(Device, Table, 'the GPT layout');

  Again := ReadTable(Device, Notes);
  CheckNumber(Length(Notes), 0, 'notes on a freshly written GPT');
  CheckSameTables(Table, Again, 'GPT read back');
  Check(SectorHasProtectiveEntry(Device.ReadSectorBytes(0, 1)), 'the protective MBR');
  Again.Free;

  { The primary header damaged: the backup is read, a write repairs. }
  Device.Data[512 + 40] := Device.Data[512 + 40] xor 1;
  Again := ReadTable(Device, Notes);
  Check((Length(Notes) = 1) and (Pos('primary GPT is damaged', Notes[0]) > 0), 'a damaged primary is noted');
  CheckSameTables(Table, Again, 'GPT from its backup');
  WriteTable(Device, Again, 'the repair');
  Again.Free;
  Again := ReadTable(Device, Notes);
  CheckNumber(Length(Notes), 0, 'notes after the repair');
  Again.Free;

  { The backup's entry array damaged. }
  Device.Data[(131072 - 33) * 512 + 100] := Device.Data[(131072 - 33) * 512 + 100] xor $FF;
  Again := ReadTable(Device, Notes);
  Check((Length(Notes) = 1) and (Pos('backup GPT', Notes[0]) > 0) and (Pos('checksum', Notes[0]) > 0),
    'a damaged backup array is noted');
  CheckSameTables(Table, Again, 'GPT from its primary');
  WriteTable(Device, Again, 'the second repair');
  Again.Free;

  { Both damaged. }
  Device.Data[512 + 40] := Device.Data[512 + 40] xor 1;
  Device.Data[(131072 - 1) * 512 + 40] := Device.Data[(131072 - 1) * 512 + 40] xor 1;
  Check(ReadPartitionTable(Device, Again, Notes) = TableReadDamaged, 'both copies damaged');
  CheckNumber(Length(Notes), 2, 'notes on both copies');
  Again.Free;

  { Enlarged: the backup is found where it was and moved by a write. }
  WriteTable(Device, Table, 'the table again');
  Device.Resize(2 * 131072);
  Again := ReadTable(Device, Notes);
  Check(Length(Notes) = 2, 'an enlarged disk is noted (backup and usable end)');
  CheckNumber(Again.LastUsableSector, 2 * 131072 - 34, 'the usable sectors reach the new end');
  CheckNumber(Again.PartitionCount, 3, 'the partitions of the enlarged disk');
  CheckNumber(Length(Again.FreeRegions), 2, 'free space at the new end');
  WriteTable(Device, Again, 'the enlarged table');
  Again.Free;
  Again := ReadTable(Device, Notes);
  CheckNumber(Length(Notes), 0, 'notes after the move');
  CheckNumber(Again.LastUsableSector, 2 * 131072 - 34, 'the moved table''s last usable sector');
  Again.Free;
  Table.Free;
  Device.Free;
end;

procedure TestGpt4096;
var
  Device: TMemorySectorDevice;
  Table, Again: TPartitionTable;
  Notes: TStringArray;
begin
  Device := TMemorySectorDevice.Create(4096, 16384);
  Table := NewPartitionTable(Device, TableKindGpt);
  CheckNumber(Table.FirstUsableSector, 6, 'GPT first usable sector (4096)');
  CheckNumber(Table.LastUsableSector, 16384 - 6, 'GPT last usable sector (4096)');
  CheckNumber(Table.AlignmentSectors, 256, 'alignment (4096)');
  Add(Table, NewPartition('efi', 0, 'ESP'), 'a partition on 4096-byte sectors');
  CheckNumber(Table.PartitionAt(0).FirstSector, 256, 'it starts at 1 MiB');
  WriteTable(Device, Table, 'the 4096 table');
  Again := ReadTable(Device, Notes);
  CheckSameTables(Table, Again, 'GPT on 4096-byte sectors');
  Again.Free;
  Table.Free;
  Device.Free;
end;

procedure TestEditing;
var
  Device: TMemorySectorDevice;
  Table: TPartitionTable;
  Wanted: TNewPartition;
  Problem: string;
  Regions: TFreeRegionArray;
begin
  Device := TMemorySectorDevice.Create(512, 204800);
  Table := NewPartitionTable(Device, TableKindGpt);
  Add(Table, NewPartition('linux', 20480, 'one'), 'partition 1');
  Add(Table, NewPartition('linux', 20480, 'two'), 'partition 2');
  Add(Table, NewPartition('linux', 20480, 'three'), 'partition 3');
  Check(Table.DeletePartition(2, Problem), 'partition 2 deleted');
  Check(not Table.DeletePartition(2, Problem), 'partition 2 is gone');
  Regions := Table.FreeRegions;
  CheckNumber(Length(Regions), 3, 'free regions with a hole');
  { The hole is reused for the lowest number. }
  CheckNumber(Add(Table, NewPartition('swap', 10240), 'into the hole'), 2, 'the hole''s number');
  CheckNumber(Table.PartitionAt(1).FirstSector, 2048 + 20480, 'the hole reused');
  { An explicit start in use, and one past the free space. }
  Wanted := NewPartition('linux', 2048);
  Wanted.FirstSector := 2048 + 100;
  Check(Refused(Table, Wanted), 'a start inside partition 1');
  Wanted.FirstSector := 2048 + 20480 + 10240;
  Wanted.SectorCount := 20480;
  Check(Refused(Table, Wanted), 'a size past the free space');
  Wanted.SectorCount := 10240;
  CheckNumber(Add(Table, Wanted, 'an explicit start'), 4, 'the explicit one''s number');
  CheckNumber(Table.PartitionAt(3).FirstSector, 2048 + 20480 + 10240, 'the explicit start kept');
  Wanted := NewPartition('linux', 2048);
  Wanted.Number := 3;
  Check(Refused(Table, Wanted), 'a number in use');
  Wanted.Number := 129;
  Check(Refused(Table, Wanted), 'a number past the entry array');
  Check(Refused(Table, NewPartition('linux', 2048, StringOfChar('n', 37))), 'a name of 37 characters');
  Check(not Refused(Table, NewPartition('linux', 2048, StringOfChar('n', 36))), 'a name of 36 characters');
  Check(Table.DeletePartition(5, Problem), 'the named one deleted');
  { Resizing up to the next partition. }
  CheckNumber(Table.LargestSectorCountOf(4), Table.PartitionAt(2).FirstSector - Table.PartitionAt(3).FirstSector,
    'partition 4 can grow to partition 3');
  Check(not Table.ResizePartition(4, Table.LargestSectorCountOf(4) + 1, Problem), 'growing into partition 3');
  Check(Table.ResizePartition(4, Table.LargestSectorCountOf(4), Problem), 'growing up to partition 3: ' + Problem);
  Check(Table.ResizePartition(3, Table.LargestSectorCountOf(3), Problem), 'the last one grows to the end');
  CheckNumber(Table.PartitionAt(2).LastSector, Table.LastUsableSector, 'the last one''s end');
  Check(Table.ResizePartition(1, 2048, Problem), 'shrinking partition 1');
  Check(not Table.ResizePartition(1, 0, Problem), 'a size of nothing');
  Check(Table.RenamePartition(1, 'renamed', Problem) and (Table.PartitionAt(0).Name = 'renamed'), 'a rename');
  Check(Table.ChangeType(1, TypeGuid('efi'), 0, Problem) and
    GuidsAreEqual(Table.PartitionAt(0).TypeGuid, TypeGuid('efi')), 'a type change');
  CheckNumber(Length(Table.FindProblems), 0, 'problems of the edited table');
  WriteTable(Device, Table, 'the edited table');
  Table.Free;
  Device.Free;
end;

{ --- MBR --------------------------------------------------------------- }

procedure TestMbr;
var
  Device: TMemorySectorDevice;
  Table, Again: TPartitionTable;
  Notes: TStringArray;
  Problem: string;
  Gpt: TPartitionTable;
  Wanted: TNewPartition;
begin
  Device := TMemorySectorDevice.Create(512, 131072);
  { A GPT first, so the MBR write must clear its headers. }
  Gpt := BuildGptLayout(Device);
  WriteTable(Device, Gpt, 'the GPT the MBR replaces');
  Gpt.Free;
  Table := NewPartitionTable(Device, TableKindMbr);
  CheckNumber(Table.FirstUsableSector, 1, 'MBR first usable sector');
  Wanted := NewPartition('fat32', 32768);
  Wanted.IsBootable := True;
  Add(Table, Wanted, 'the boot partition');
  Add(Table, NewPartition('linux', 32768), 'MBR partition 2');
  Add(Table, NewPartition('swap', 2048), 'MBR partition 3');
  Add(Table, NewPartition('linux', 0), 'MBR partition 4');
  Check(Refused(Table, NewPartition('linux', 0)), 'a fifth primary partition');
  Check(Refused(Table, NewPartition('linux', 0, 'name')), 'an MBR partition with a name');
  Check(not Table.RenamePartition(1, 'x', Problem), 'renaming on MBR');
  CheckNumber(Table.PartitionAt(0).FirstSector, 2048, 'the first MBR partition at 1 MiB');
  WriteTable(Device, Table, 'the MBR');
  Check(not DeviceHasGptSignature(Device), 'the old primary GPT header cleared');
  Check(Device.Data[(131072 - 1) * 512] = 0, 'the old backup GPT header cleared');
  Again := ReadTable(Device, Notes);
  Check(Again.Kind = TableKindMbr, 'the MBR read back as MBR');
  CheckSameTables(Table, Again, 'MBR read back');
  Again.Free;
  { Sector 0 of a GPT disk is not taken for an MBR. }
  Table.Free;
  Device.Free;
end;

{ --- File systems ------------------------------------------------------ }

procedure TestProbing;
var
  Device: TMemorySectorDevice;
  Base: QWord;
begin
  Device := TMemorySectorDevice.Create(512, 4096);
  CheckText(FileSystemName(ProbeFileSystem(Device, 0, 4096)), '', 'nothing on a blank disk');
  { ext4: the magic and the extents feature. }
  Device.Data[1080] := $53;
  Device.Data[1081] := $EF;
  Check(ProbeFileSystem(Device, 0, 4096) = FileSystemExt2, 'ext2 by its magic alone');
  Device.Data[1024 + $5C] := $04;
  Check(ProbeFileSystem(Device, 0, 4096) = FileSystemExt3, 'ext3 by its journal');
  Device.Data[1024 + $60] := $40;
  Check(ProbeFileSystem(Device, 0, 4096) = FileSystemExt4, 'ext4 by its extents');
  { FAT32 at sector 1024. }
  Base := 1024 * 512;
  Move(PChar('FAT32   ')^, Device.Data[Base + 82], 8);
  Device.Data[Base + 510] := $55;
  Device.Data[Base + 511] := $AA;
  Check(ProbeFileSystem(Device, 1024, 2048) = FileSystemFat32, 'FAT32');
  Move(PChar('EXFAT   ')^, Device.Data[Base + 3], 8);
  Check(ProbeFileSystem(Device, 1024, 2048) = FileSystemExFat, 'exFAT');
  Base := 2048 * 512;
  Move(PChar('SWAPSPACE2')^, Device.Data[Base + 4086], 10);
  Check(ProbeFileSystem(Device, 2048, 2048) = FileSystemLinuxSwap, 'swap');
  Check(not ResizeAbilityOf(FileSystemExFat).CanGrow, 'exFAT cannot grow');
  Check(ResizeAbilityOf(FileSystemExt4).CanShrink, 'ext4 can shrink (with a tool)');
  Check(ResizeAbilityOf(FileSystemLinuxSwap).IsDisposable, 'swap is made again');
  Device.Free;
end;

{ --- The host's tools -------------------------------------------------- }

function FindTool(const Name: string): string;
begin
  Result := ExeSearch(Name, GetEnvironmentVariable('PATH'));
  if Result = '' then
    Result := ExeSearch(Name, '/usr/sbin:/sbin');
end;

function RunShell(const Command: string; out Output: string): Boolean;
var
  Status: Integer;
begin
  Output := '';
  Status := -1;
  Result := RunCommandInDir(WorkDirectory, '/bin/sh', ['-c', Command + ' 2>&1'], Output, Status) = 0;
  Result := Result and (Status = 0);
  if not Result then
    WriteLn('PARTITION TEST: ', Command, ' gave: ', Output);
end;

procedure MakeImage(const Path: string; SizeBytes: Int64);
var
  Handle: THandle;
begin
  Handle := FileCreate(Path);
  if Handle = THandle(-1) then
    raise Exception.Create('cannot create ' + Path);
  FileTruncate(Handle, SizeBytes);
  FileClose(Handle);
end;

{ The value of Key= in a line of sfdisk --dump ("start=", "type=", ...),
  without quotes and spaces. }
function DumpField(const Line, Key: string): string;
var
  Start, Finish: Integer;
begin
  Result := '';
  Start := Pos(Key + '=', Line);
  if Start = 0 then
    Exit;
  Start := Start + Length(Key) + 1;
  while (Start <= Length(Line)) and (Line[Start] = ' ') do
    Inc(Start);
  if (Start <= Length(Line)) and (Line[Start] = '"') then
  begin
    Finish := Start + 1;
    while (Finish <= Length(Line)) and (Line[Finish] <> '"') do
      Inc(Finish);
    Exit(Copy(Line, Start + 1, Finish - Start - 1));
  end;
  Finish := Start;
  while (Finish <= Length(Line)) and (Line[Finish] <> ',') do
    Inc(Finish);
  Result := Trim(Copy(Line, Start, Finish - Start));
end;

{ sfdisk --dump writes the bytes of a name past ASCII as \xHH. }
function UnescapeDumpText(const Text: string): string;
var
  Index: Integer;
  Value: Integer;
begin
  Result := '';
  Index := 1;
  while Index <= Length(Text) do
  begin
    if (Text[Index] = '\') and (Index + 3 <= Length(Text)) and (Text[Index + 1] = 'x') and
       TryStrToInt('$' + Copy(Text, Index + 2, 2), Value) then
    begin
      Result := Result + Char(Value);
      Inc(Index, 4);
      Continue;
    end;
    Result := Result + Text[Index];
    Inc(Index);
  end;
end;

{ The line of sfdisk --dump for partition Number of Image. }
function DumpLine(Lines: TStrings; const Image: string; Number: LongWord): string;
var
  Index: Integer;
  Prefix: string;
begin
  Prefix := Image + IntToStr(Number) + ' ';
  for Index := 0 to Lines.Count - 1 do
    if Copy(Lines[Index], 1, Length(Prefix)) = Prefix then
      Exit(Lines[Index]);
  Result := '';
end;

function DumpHeader(Lines: TStrings; const Key: string): string;
var
  Index: Integer;
begin
  for Index := 0 to Lines.Count - 1 do
    if Copy(Lines[Index], 1, Length(Key) + 2) = Key + ': ' then
      Exit(Copy(Lines[Index], Length(Key) + 3, MaxInt));
  Result := '';
end;

procedure CompareWithDump(Table: TPartitionTable; const Image: string);
var
  Output: string;
  Lines: TStringList;
  Index: Integer;
  Entry: TPartitionEntry;
  Line: string;
begin
  if not RunShell('sfdisk --dump ' + Image, Output) then
  begin
    Check(False, 'sfdisk --dump ' + Image);
    Exit;
  end;
  Lines := TStringList.Create;
  Lines.Text := Output;
  if Table.Kind = TableKindGpt then
  begin
    CheckText(DumpHeader(Lines, 'label'), 'gpt', 'sfdisk: the label of ' + Image);
    CheckText(DumpHeader(Lines, 'label-id'), GuidToText(Table.DiskGuid), 'sfdisk: the disk GUID');
    CheckText(DumpHeader(Lines, 'first-lba'), IntToStr(Table.FirstUsableSector), 'sfdisk: first-lba');
    CheckText(DumpHeader(Lines, 'last-lba'), IntToStr(Table.LastUsableSector), 'sfdisk: last-lba');
  end
  else
  begin
    CheckText(DumpHeader(Lines, 'label'), 'dos', 'sfdisk: the label of ' + Image);
    CheckText(DumpHeader(Lines, 'label-id'), '0x' + LowerCase(IntToHex(Table.DiskSignature, 8)),
      'sfdisk: the disk signature');
  end;
  for Index := 0 to Table.PartitionCount - 1 do
  begin
    Entry := Table.PartitionAt(Index);
    Line := DumpLine(Lines, Image, Entry.Number);
    Check(Line <> '', 'sfdisk lists partition ' + IntToStr(Entry.Number));
    if Line = '' then
      Continue;
    CheckText(DumpField(Line, 'start'), IntToStr(Entry.FirstSector), 'sfdisk: start of ' + IntToStr(Entry.Number));
    CheckText(DumpField(Line, 'size'), IntToStr(Entry.LastSector - Entry.FirstSector + 1),
      'sfdisk: size of ' + IntToStr(Entry.Number));
    if Table.Kind = TableKindGpt then
    begin
      CheckText(DumpField(Line, 'type'), GuidToText(Entry.TypeGuid), 'sfdisk: type of ' + IntToStr(Entry.Number));
      CheckText(DumpField(Line, 'uuid'), GuidToText(Entry.UniqueGuid), 'sfdisk: GUID of ' + IntToStr(Entry.Number));
      CheckText(UnescapeDumpText(DumpField(Line, 'name')), Entry.Name, 'sfdisk: name of ' + IntToStr(Entry.Number));
    end
    else
    begin
      CheckText(DumpField(Line, 'type'), LowerCase(IntToHex(Entry.MbrType, 1)),
        'sfdisk: type of ' + IntToStr(Entry.Number));
      Check((Pos('bootable', Line) > 0) = Entry.IsBootable, 'sfdisk: bootable flag of ' + IntToStr(Entry.Number));
    end;
  end;
  CheckNumber(Lines.Count - Lines.IndexOf('') - 1, Table.PartitionCount, 'sfdisk: the partition lines of ' + Image);
  Lines.Free;
end;

procedure TestAgainstHostTools;
var
  Image: string;
  Device: TFileSectorDevice;
  Table, Again: TPartitionTable;
  Notes: TStringArray;
  Output: string;
  Wanted: TNewPartition;
  Logical: TPartitionEntry;
begin
  if FindTool('sfdisk') = '' then
  begin
    WriteLn('PARTITION TEST: sfdisk is not installed; the comparisons with it are skipped');
    Exit;
  end;
  ForceDirectories(WorkDirectory);

  { A GPT written here, as sfdisk and sgdisk see it. }
  Image := 'gpt.img';
  MakeImage(WorkDirectory + '/' + Image, 64 * OneMebibyte);
  Device := TFileSectorDevice.Create(WorkDirectory + '/' + Image, 512, True);
  Table := BuildGptLayout(Device);
  WriteTable(Device, Table, 'the GPT image');
  Device.Free;
  CompareWithDump(Table, Image);
  Check(RunShell('sfdisk --verify ' + Image + ' > /dev/null', Output), 'sfdisk --verify of the GPT image');
  if FindTool('sgdisk') <> '' then
    Check(RunShell('sgdisk -v ' + Image, Output) and (Pos('No problems found', Output) > 0),
      'sgdisk -v of the GPT image')
  else
    WriteLn('PARTITION TEST: sgdisk is not installed; sgdisk -v is skipped');
  Table.Free;
  DeleteFile(WorkDirectory + '/' + Image);

  { An MBR written here. }
  Image := 'mbr.img';
  MakeImage(WorkDirectory + '/' + Image, 64 * OneMebibyte);
  Device := TFileSectorDevice.Create(WorkDirectory + '/' + Image, 512, True);
  Table := NewPartitionTable(Device, TableKindMbr);
  Wanted := NewPartition('fat32', 32768);
  Wanted.IsBootable := True;
  Add(Table, Wanted, 'the MBR image''s boot partition');
  Add(Table, NewPartition('linux', 0), 'the MBR image''s root');
  WriteTable(Device, Table, 'the MBR image');
  Device.Free;
  CompareWithDump(Table, Image);
  Table.Free;
  DeleteFile(WorkDirectory + '/' + Image);

  { A GPT sfdisk wrote, read here. }
  Image := 'sfdisk-gpt.img';
  MakeImage(WorkDirectory + '/' + Image, 64 * OneMebibyte);
  Check(RunShell('printf ''label: gpt\nsize=8MiB, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B, name="boot"\n' +
    'size=20MiB, type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, name="Wurzel \303\274"\n' +
    'type=0657FD6D-A4AB-43C4-84E5-0933C84B4F4F\n'' | sfdisk -q ' + Image, Output), 'sfdisk writes a GPT');
  Device := TFileSectorDevice.Create(WorkDirectory + '/' + Image, 512, False);
  Again := ReadTable(Device, Notes);
  Check(Again.Kind = TableKindGpt, 'sfdisk''s GPT is GPT');
  CheckNumber(Length(Notes), 0, 'notes on sfdisk''s GPT');
  CheckNumber(Again.PartitionCount, 3, 'partitions on sfdisk''s GPT');
  if Again.PartitionCount = 3 then
  begin
    CheckText(Again.PartitionAt(1).Name, 'Wurzel '#$C3#$BC, 'a UTF-8 name from sfdisk');
    Check(ProbeFileSystem(Device, Again.PartitionAt(0).FirstSector, 16384) = FileSystemNone, 'empty partitions');
  end;
  CompareWithDump(Again, Image);
  Again.Free;
  Device.Free;
  DeleteFile(WorkDirectory + '/' + Image);

  { An MBR with an extended partition and logical ones, from sfdisk. }
  Image := 'sfdisk-mbr.img';
  MakeImage(WorkDirectory + '/' + Image, 64 * OneMebibyte);
  Check(RunShell('printf ''label: dos\nsize=8MiB, type=c, bootable\ntype=5\nsize=10MiB, type=83\n' +
    'size=12MiB, type=82\ntype=83\n'' | sfdisk -q ' + Image, Output), 'sfdisk writes an MBR with logical partitions');
  Device := TFileSectorDevice.Create(WorkDirectory + '/' + Image, 512, False);
  Again := ReadTable(Device, Notes);
  Check(Again.Kind = TableKindMbr, 'sfdisk''s MBR is MBR');
  CheckNumber(Again.PartitionCount, 5, 'primary, extended and three logical partitions');
  Check(not Again.IsEditable, 'a table with logical partitions is not edited');
  CheckNumber(Length(Again.FindProblems), 0, 'problems of sfdisk''s MBR');
  if Again.PartitionCount = 5 then
  begin
    Check(Again.PartitionAt(1).IsExtended, 'partition 2 is the extended one');
    Logical := Again.PartitionAt(3);
    Check(Logical.IsLogical and (Logical.Number = 6) and (Logical.MbrType = $82), 'partition 6 is logical swap');
  end;
  CompareWithDump(Again, Image);
  Again.Free;
  Device.Free;
  DeleteFile(WorkDirectory + '/' + Image);

  { A FAT file system over a whole disk (a "superfloppy"): its boot
    sector has the 55h AAh mark but is no partition table. }
  if FindTool('mkfs.fat') <> '' then
  begin
    Image := 'superfloppy.img';
    MakeImage(WorkDirectory + '/' + Image, 64 * OneMebibyte);
    Check(RunShell(FindTool('mkfs.fat') + ' -F 32 ' + Image, Output), 'mkfs.fat of a whole disk');
    Device := TFileSectorDevice.Create(WorkDirectory + '/' + Image, 512, False);
    Check(ReadPartitionTable(Device, Again, Notes) = TableReadNone, 'a whole-disk FAT has no table');
    Again.Free;
    Check(ProbeFileSystem(Device, 0, Device.SectorCount) = FileSystemFat32, 'mkfs.fat''s FAT32 recognized');
    Device.Free;
    DeleteFile(WorkDirectory + '/' + Image);
  end
  else
    WriteLn('PARTITION TEST: mkfs.fat is not installed; the whole-disk FAT check is skipped');
  RemoveDir(WorkDirectory);
end;

begin
  RandomBytesSource := @TestRandomBytes;
  WorkDirectory := ExpandFileName(GetEnvironmentVariable('PARTITION_TEST_DIRECTORY'));
  if GetEnvironmentVariable('PARTITION_TEST_DIRECTORY') = '' then
    WorkDirectory := ExpandFileName('build/tools/partition-test');
  TestGuids;
  TestTypes;
  TestGptLayout;
  TestGpt4096;
  TestEditing;
  TestMbr;
  TestProbing;
  TestAgainstHostTools;
  if Failures > 0 then
  begin
    WriteLn('PARTITION TEST FAILED: ', Failures, ' of ', Checks, ' checks');
    Halt(1);
  end;
  WriteLn('PARTITION TEST PASSED: ', Checks, ' checks');
end.
