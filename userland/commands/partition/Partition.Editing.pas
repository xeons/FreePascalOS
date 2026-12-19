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
  The partition command's changes: a new table, partitions added,
  deleted, resized, renamed or given another type. Each reads the table,
  changes it in memory, checks and writes it, then (for a disk of the
  system) has the kernel read it again, so that the partitions appear
  as diskNpM.

  A change to a partition the system has mounted (or open), and a new
  table on a disk that is in use, are refused unless forced. Resizing
  changes the table only: shrinking a partition that holds a file
  system it recognizes is refused unless forced, and a grown one's file
  system keeps its old size (Partitions.FileSystems).
}
unit Partition.Editing;

{$mode objfpc}{$H+}

interface

uses
  Partitions.Tables,
  Partition.Targets;

type
  TEditOptions = record
    Force: Boolean;
    Rescan: Boolean;
  end;

function CreateTable(Target: TPartitionTarget; Kind: TPartitionTableKind; const Options: TEditOptions): Integer;
function AddPartition(Target: TPartitionTarget; Table: TPartitionTable; constref Wanted: TNewPartition;
  const Options: TEditOptions): Integer;
function DeletePartition(Target: TPartitionTarget; Table: TPartitionTable; Number: LongWord;
  const Options: TEditOptions): Integer;
{ NewSectorCount 0: as large as it can grow. }
function ResizePartition(Target: TPartitionTarget; Table: TPartitionTable; Number: LongWord; NewSectorCount: QWord;
  const Options: TEditOptions): Integer;
function RenamePartition(Target: TPartitionTarget; Table: TPartitionTable; Number: LongWord; const NewName: string;
  const Options: TEditOptions): Integer;
function ChangePartitionType(Target: TPartitionTarget; Table: TPartitionTable; Number: LongWord;
  const TypeText: string; const Options: TEditOptions): Integer;
function SetPartitionBootable(Target: TPartitionTarget; Table: TPartitionTable; Number: LongWord; Bootable: Boolean;
  const Options: TEditOptions): Integer;
{ Has the kernel read the disk's table again (AfterWrite: one this
  program has just written). }
function RescanDisk(Target: TPartitionTarget; AfterWrite: Boolean): Integer;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Errors,
  Sys.Streams,
  Sys.Disks,
  Partitions.Types,
  Partitions.TableIo,
  Partitions.FileSystems;

procedure Fail(Target: TPartitionTarget; const Text: string);
begin
  PrintErrorStringLine('partition: ' + Target.Title + ': ' + Text);
end;

function RescanDisk(Target: TPartitionTarget; AfterWrite: Boolean): Integer;
var
  Found: Integer;
  Error: LongInt;
  Written: string;
begin
  Result := 0;
  if not Target.IsDisk then
    Exit;
  Error := Target.Disk.RescanPartitions(Found);
  if Error = ErrorNone then
  begin
    if Found = 1 then
      WriteLn(Target.Title, ': table read again: 1 partition')
    else
      WriteLn(Target.Title, ': table read again: ', Found, ' partitions');
    Exit;
  end;
  Written := '';
  if AfterWrite then
    Written := 'the table was written, but ';
  if Error = ErrorBusy then
    Fail(Target, Written + 'the disk is in use (a partition is mounted or open): the system keeps its old ' +
      'partitions until "partition rescan ' + Target.Title + '" runs on the idle disk')
  else
    Fail(Target, Written + 'reading the table again failed: ' + StrPas(ErrorMessage(Error)));
  Result := 1;
end;

function WriteTable(Target: TPartitionTarget; Table: TPartitionTable): Integer;
var
  Problem: string;
begin
  Result := 0;
  if not WritePartitionTable(Target.Device, Table, Problem) then
  begin
    Fail(Target, Problem);
    Result := 1;
  end;
end;

{ After changes that move partitions (names, types and the bootable
  flag mean nothing to the kernel, so those are only written). }
function RescanIfWanted(Target: TPartitionTarget; const Options: TEditOptions): Integer;
begin
  Result := 0;
  if Options.Rescan then
    Result := RescanDisk(Target, True);
end;

{ The system's device of partition Number is mounted or open. }
function PartitionIsInUse(Target: TPartitionTarget; Number: LongWord): Boolean;
var
  Information: TDiskInformation;
begin
  Result := Target.IsDisk and
    (GetDiskInformation(Target.DiskName + 'p' + IntToStr(Number), Information) = ErrorNone) and Information.IsInUse;
end;

function RefuseInUse(Target: TPartitionTarget; Number: LongWord; const Options: TEditOptions): Boolean;
begin
  Result := not Options.Force and PartitionIsInUse(Target, Number);
  if Result then
    Fail(Target, 'partition ' + IntToStr(Number) + ' holds a mounted volume (--force to change it anyway)');
end;

function CreateTable(Target: TPartitionTarget; Kind: TPartitionTableKind; const Options: TEditOptions): Integer;
var
  Table: TPartitionTable;
begin
  if Target.IsDisk and not Options.Force then
  begin
    Target.Disk.Refresh;
    if Target.Disk.Information.IsInUse then
    begin
      Fail(Target, 'a volume on the disk is mounted (--force to replace its table anyway)');
      Exit(1);
    end;
  end;
  Table := NewPartitionTable(Target.Device, Kind);
  try
    if Table.LastUsableSector < Table.FirstUsableSector then
    begin
      Fail(Target, 'the disk is too small for a ' + TableKindName(Kind) + ' table');
      Exit(1);
    end;
    Result := WriteTable(Target, Table);
    if Result <> 0 then
      Exit;
    WriteLn(Target.Title, ': new ', TableKindName(Kind), ' table, sectors ', Table.FirstUsableSector, '-',
      Table.LastUsableSector, ' usable');
    Result := RescanIfWanted(Target, Options);
  finally
    Table.Free;
  end;
end;

function AddPartition(Target: TPartitionTarget; Table: TPartitionTable; constref Wanted: TNewPartition;
  const Options: TEditOptions): Integer;
var
  Number: LongWord;
  Problem: string;
  Entry: TPartitionEntry;
begin
  if not Table.AddPartition(Wanted, Number, Problem) then
  begin
    Fail(Target, Problem);
    Exit(1);
  end;
  Entry := Table.PartitionAt(Table.IndexOfNumber(Number));
  Result := WriteTable(Target, Table);
  if Result <> 0 then
    Exit;
  WriteLn(Target.Title, ': partition ', Number, ' added, sectors ', Entry.FirstSector, '-', Entry.LastSector,
    ' (', SectorsText(Entry.LastSector - Entry.FirstSector + 1, Table.SectorSize), ')');
  Result := RescanIfWanted(Target, Options);
end;

function DeletePartition(Target: TPartitionTarget; Table: TPartitionTable; Number: LongWord;
  const Options: TEditOptions): Integer;
var
  Problem: string;
begin
  if RefuseInUse(Target, Number, Options) then
    Exit(1);
  if not Table.DeletePartition(Number, Problem) then
  begin
    Fail(Target, Problem);
    Exit(1);
  end;
  Result := WriteTable(Target, Table);
  if Result <> 0 then
    Exit;
  WriteLn(Target.Title, ': partition ', Number, ' deleted');
  Result := RescanIfWanted(Target, Options);
end;

function ResizePartition(Target: TPartitionTarget; Table: TPartitionTable; Number: LongWord; NewSectorCount: QWord;
  const Options: TEditOptions): Integer;
var
  Index: Integer;
  Entry: TPartitionEntry;
  OldCount: QWord;
  FileSystem: TFileSystemKind;
  Ability: TResizeAbility;
  Problem: string;
begin
  Index := Table.IndexOfNumber(Number);
  if Index < 0 then
  begin
    Fail(Target, 'there is no partition ' + IntToStr(Number));
    Exit(1);
  end;
  if RefuseInUse(Target, Number, Options) then
    Exit(1);
  Entry := Table.PartitionAt(Index);
  OldCount := Entry.LastSector - Entry.FirstSector + 1;
  if NewSectorCount = 0 then
    NewSectorCount := Table.LargestSectorCountOf(Number);
  FileSystem := ProbeFileSystem(Target.Device, Entry.FirstSector, OldCount);
  Ability := ResizeAbilityOf(FileSystem);
  if (FileSystem <> FileSystemNone) and not Ability.IsDisposable and (NewSectorCount < OldCount) and
     not Options.Force then
  begin
    Fail(Target, 'partition ' + IntToStr(Number) + ' holds ' + FileSystemName(FileSystem) +
      ', which shrinking the partition would cut off (' + Ability.Note + '; --force to shrink it anyway)');
    Exit(1);
  end;
  if not Table.ResizePartition(Number, NewSectorCount, Problem) then
  begin
    Fail(Target, Problem);
    Exit(1);
  end;
  Result := WriteTable(Target, Table);
  if Result <> 0 then
    Exit;
  WriteLn(Target.Title, ': partition ', Number, ' is now ', SectorsText(NewSectorCount, Table.SectorSize),
    ' (', NewSectorCount, ' sectors)');
  if (FileSystem <> FileSystemNone) and (NewSectorCount <> OldCount) then
    WriteLn(Target.Title, ': the ', FileSystemName(FileSystem), ' file system in it keeps its old size: ',
      Ability.Note);
  Result := RescanIfWanted(Target, Options);
end;

function RenamePartition(Target: TPartitionTarget; Table: TPartitionTable; Number: LongWord; const NewName: string;
  const Options: TEditOptions): Integer;
var
  Problem: string;
begin
  if not Table.RenamePartition(Number, NewName, Problem) then
  begin
    Fail(Target, Problem);
    Exit(1);
  end;
  Result := WriteTable(Target, Table);
end;

function ChangePartitionType(Target: TPartitionTarget; Table: TPartitionTable; Number: LongWord;
  const TypeText: string; const Options: TEditOptions): Integer;
var
  PartitionType: TPartitionType;
  Problem: string;
begin
  if not FindPartitionType(TypeText, PartitionType) then
  begin
    Fail(Target, 'unknown partition type ' + TypeText + ' (partition types lists them)');
    Exit(1);
  end;
  if RefuseInUse(Target, Number, Options) then
    Exit(1);
  if not Table.ChangeType(Number, PartitionType.GptGuid, PartitionType.MbrType, Problem) then
  begin
    Fail(Target, Problem);
    Exit(1);
  end;
  Result := WriteTable(Target, Table);
end;

function SetPartitionBootable(Target: TPartitionTarget; Table: TPartitionTable; Number: LongWord; Bootable: Boolean;
  const Options: TEditOptions): Integer;
var
  Problem: string;
begin
  if not Table.SetBootable(Number, Bootable, Problem) then
  begin
    Fail(Target, Problem);
    Exit(1);
  end;
  Result := WriteTable(Target, Table);
end;

end.
