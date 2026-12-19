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
  partition - list, create and change partition tables

  partition [list]                  the disks and their partitions
  partition show DISK               the table: partitions, file systems
  partition free DISK               the free regions
  partition check DISK              what is wrong with the table
  partition types                   the partition types known by name
  partition create-table DISK gpt|mbr
  partition add DISK [-t TYPE] [-s SIZE] [-b START] [-n NAME] [-N NUMBER]
  partition delete DISK NUMBER
  partition resize DISK NUMBER SIZE|max
  partition rename DISK NUMBER NAME
  partition set-type DISK NUMBER TYPE
  partition bootable DISK NUMBER on|off
  partition rescan DISK

  DISK is a disk of the system (disk1, /dev/disk1) or a disk image file.
  Everything is given on the command line, nothing is asked: the
  installer and the tests drive it. After a change to a disk of the
  system the kernel reads its table again (rescan), so the partitions
  appear as /dev/diskNpM, unless --no-rescan. Root only (the disks are
  root's). Built on libpartitions (docs/Architecture.md, "Partition
  tables").
}
program partition;

{$mode objfpc}{$H+}

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Streams,
  Util.CommandLine,
  Partitions.Types,
  Partitions.Tables,
  Partitions.TableIo,
  Partition.Targets,
  Partition.Listing,
  Partition.Editing;

const
  Usage = 'Usage: partition [OPTION]... [COMMAND [DISK [ARGUMENT]...]]'#10 +
    'List, create and change partition tables (GPT and MBR) of disks and disk images.'#10 +
    #10 +
    'Commands:'#10 +
    '  list                          the disks and their partitions (the default)'#10 +
    '  show DISK                     the table, its partitions and their file systems'#10 +
    '  free DISK                     the free regions of the table'#10 +
    '  check DISK                    the table''s problems (exit status 1 if any)'#10 +
    '  types                         the partition types known by name'#10 +
    '  create-table DISK gpt|mbr     a new, empty table (the old one is lost)'#10 +
    '  add DISK                      a new partition (see -t, -s, -b, -n, -N)'#10 +
    '  delete DISK NUMBER            delete a partition'#10 +
    '  resize DISK NUMBER SIZE|max   change where a partition ends (the table only)'#10 +
    '  rename DISK NUMBER NAME       a GPT partition''s name'#10 +
    '  set-type DISK NUMBER TYPE     a partition''s type'#10 +
    '  bootable DISK NUMBER on|off   an MBR partition''s bootable flag'#10 +
    '  rescan DISK                   have the system read the disk''s table again'#10 +
    #10 +
    'DISK is disk1 or /dev/disk1, or the path of a disk image file. SIZE and START'#10 +
    'are bytes with K, M, G, T (powers of 1024; MiB and the like too) or sectors'#10 +
    'with s (2048s). TYPE is a name from "partition types" (efi, linux, swap,'#10 +
    'basic-data, ...), a gdisk code (ef00), an MBR byte (0x83) or a GPT GUID.'#10 +
    #10 +
    '  -t, --type=TYPE       the new partition''s type (linux)'#10 +
    '  -s, --size=SIZE       its size (the rest of the free region)'#10 +
    '  -b, --start=START     its first sector (the first free 1 MiB boundary)'#10 +
    '  -n, --name=NAME       its name (GPT)'#10 +
    '  -N, --number=NUMBER   its number (the lowest free one)'#10 +
    '      --bootable        mark it bootable (MBR)'#10 +
    '  -p, --parsable        lines of tab-separated fields:'#10 +
    '                          list: NAME disk SIZE SECTOR-SIZE TABLE MODEL STATE, or'#10 +
    '                                NAME partition SIZE SECTOR-SIZE DISK FIRST-SECTOR STATE'#10 +
    '                          show: table KIND SECTOR-SIZE SECTORS FIRST-USABLE LAST-USABLE ID,'#10 +
    '                                then NUMBER FIRST LAST SECTORS TYPE FILE-SYSTEM NAME'#10 +
    '                          free: FIRST LAST SECTORS ALIGNED-FIRST'#10 +
    '                          types: NAME CODE MBR GUID DESCRIPTION'#10 +
    '      --force           change a partition that is mounted, replace the table of'#10 +
    '                        a disk in use, shrink a partition over a file system'#10 +
    '      --no-rescan       do not have the system read the table again'#10 +
    '      --sector-size=N   the sector size of a disk image (512)'#10;

  OptionType = 1;
  OptionSize = 2;
  OptionStart = 3;
  OptionName = 4;
  OptionNumber = 5;
  OptionBootable = 6;
  OptionParsable = 7;
  OptionForce = 8;
  OptionNoRescan = 9;
  OptionSectorSize = 10;

var
  CommandLine: TCommandLine;
  Operands: TStringArray;
  Parsable: Boolean = False;
  EditOptions: TEditOptions;
  ImageSectorSize: LongWord = 512;
  TypeText: string = 'linux';
  SizeText: string = '';
  StartText: string = '';
  NameText: string = '';
  NumberText: string = '';
  Bootable: Boolean = False;

procedure Fail(const Text: string);
begin
  PrintErrorStringLine('partition: ' + Text);
  Halt(1);
end;

procedure ReadOptions;
var
  Code: Integer;
  Value: string;
begin
  EditOptions.Force := False;
  EditOptions.Rescan := True;
  CommandLine := TCommandLine.Create([
    CommandOption('t', 'type', True, OptionType),
    CommandOption('s', 'size', True, OptionSize),
    CommandOption('b', 'start', True, OptionStart),
    CommandOption('n', 'name', True, OptionName),
    CommandOption('N', 'number', True, OptionNumber),
    CommandOption(#0, 'bootable', False, OptionBootable),
    CommandOption('p', 'parsable', False, OptionParsable),
    CommandOption(#0, 'force', False, OptionForce),
    CommandOption(#0, 'no-rescan', False, OptionNoRescan),
    CommandOption(#0, 'sector-size', True, OptionSectorSize)], Usage);
  while CommandLine.NextOption(Code, Value) do
    case Code of
      OptionType: TypeText := Value;
      OptionSize: SizeText := Value;
      OptionStart: StartText := Value;
      OptionName: NameText := Value;
      OptionNumber: NumberText := Value;
      OptionBootable: Bootable := True;
      OptionParsable: Parsable := True;
      OptionForce: EditOptions.Force := True;
      OptionNoRescan: EditOptions.Rescan := False;
      OptionSectorSize:
        if not TryStrToDWord(Value, ImageSectorSize) or (ImageSectorSize < 512) or
           (ImageSectorSize and (ImageSectorSize - 1) <> 0) then
          Fail('not a sector size: ' + Value);
    end;
  Operands := CommandLine.Operands;
end;

procedure NeedOperands(Count: Integer);
begin
  if Length(Operands) <> Count then
  begin
    PrintErrorString(Usage);
    Halt(1);
  end;
end;

function ParseNumber(const Text: string): LongWord;
begin
  if not TryStrToDWord(Text, Result) or (Result = 0) then
    Fail('not a partition number: ' + Text);
end;

function OpenTarget(Writable: Boolean): TPartitionTarget;
var
  Message: string;
begin
  Result := TPartitionTarget.Create;
  if not Result.Open(Operands[1], Writable, ImageSectorSize, Message) then
    Fail(Message);
end;

{ The table of the target; a damaged or unreadable one ends the
  program unless Tolerant (show and check report it). }
function ReadTable(Target: TPartitionTarget; Tolerant: Boolean; out Notes: TStringArray): TPartitionTable;
begin
  case ReadPartitionTable(Target.Device, Result, Notes) of
    TableReadFailed: Fail(Target.Title + ': the disk cannot be read');
    TableReadDamaged:
      if not Tolerant then
        Fail(Target.Title + ': the partition table is damaged (' + Notes[0] + '); ' +
          'partition create-table makes a new one');
  end;
end;

function BuildNewPartition(Table: TPartitionTable): TNewPartition;
var
  PartitionType: TPartitionType;
  Message: string;
begin
  Result := Default(TNewPartition);
  if not FindPartitionType(TypeText, PartitionType) then
    Fail('unknown partition type ' + TypeText + ' (partition types lists them)');
  Result.TypeGuid := PartitionType.GptGuid;
  Result.MbrType := PartitionType.MbrType;
  Result.Name := NameText;
  Result.IsBootable := Bootable;
  if NumberText <> '' then
    Result.Number := ParseNumber(NumberText);
  if (SizeText <> '') and not ParseSectorCount(SizeText, Table.SectorSize, Result.SectorCount, Message) then
    Fail(Message);
  if (SizeText <> '') and (Result.SectorCount = 0) then
    Fail('a partition needs at least one sector');
  if (StartText <> '') and not ParseSectorCount(StartText, Table.SectorSize, Result.FirstSector, Message) then
    Fail(Message);
  if (StartText <> '') and (Result.FirstSector = 0) then
    Fail('sector 0 holds the partition table');
end;

function RunEdit(const Command: string): Integer;
var
  Target: TPartitionTarget;
  Table: TPartitionTable;
  Notes: TStringArray;
  Kind: TPartitionTableKind;
  NewCount: QWord;
  Message: string;
begin
  Result := 1;
  Target := OpenTarget(True);
  try
    if Command = 'create-table' then
    begin
      NeedOperands(3);
      if Operands[2] = 'gpt' then
        Kind := TableKindGpt
      else if (Operands[2] = 'mbr') or (Operands[2] = 'dos') then
        Kind := TableKindMbr
      else
      begin
        Fail('the table is gpt or mbr, not ' + Operands[2]);
        Exit;
      end;
      Exit(CreateTable(Target, Kind, EditOptions));
    end;
    if Command = 'rescan' then
    begin
      NeedOperands(2);
      if not Target.IsDisk then
        Fail(Target.Title + ' is an image: the system has no partitions of it');
      Exit(RescanDisk(Target, False));
    end;
    Table := ReadTable(Target, False, Notes);
    try
      if Command = 'add' then
      begin
        NeedOperands(2);
        Result := AddPartition(Target, Table, BuildNewPartition(Table), EditOptions);
      end
      else if Command = 'delete' then
      begin
        NeedOperands(3);
        Result := DeletePartition(Target, Table, ParseNumber(Operands[2]), EditOptions);
      end
      else if Command = 'resize' then
      begin
        NeedOperands(4);
        NewCount := 0;
        if (Operands[3] <> 'max') and not ParseSectorCount(Operands[3], Table.SectorSize, NewCount, Message) then
          Fail(Message);
        if (Operands[3] <> 'max') and (NewCount = 0) then
          Fail('a partition needs at least one sector');
        Result := ResizePartition(Target, Table, ParseNumber(Operands[2]), NewCount, EditOptions);
      end
      else if Command = 'rename' then
      begin
        NeedOperands(4);
        Result := RenamePartition(Target, Table, ParseNumber(Operands[2]), Operands[3], EditOptions);
      end
      else if Command = 'set-type' then
      begin
        NeedOperands(4);
        Result := ChangePartitionType(Target, Table, ParseNumber(Operands[2]), Operands[3], EditOptions);
      end
      else if Command = 'bootable' then
      begin
        NeedOperands(4);
        if (Operands[3] <> 'on') and (Operands[3] <> 'off') then
          Fail('bootable takes on or off');
        Result := SetPartitionBootable(Target, Table, ParseNumber(Operands[2]), Operands[3] = 'on', EditOptions);
      end
    finally
      Table.Free;
    end;
  finally
    Target.Free;
  end;
end;

function RunReport(const Command: string): Integer;
var
  Target: TPartitionTarget;
  Table: TPartitionTable;
  Notes: TStringArray;
begin
  NeedOperands(2);
  Target := OpenTarget(False);
  try
    Table := ReadTable(Target, True, Notes);
    try
      if Command = 'show' then
        Result := ShowTable(Target, Table, Notes, Parsable)
      else if Command = 'free' then
        Result := ShowFreeSpace(Table, Parsable)
      else
        Result := CheckTable(Target, Table, Notes);
    finally
      Table.Free;
    end;
  finally
    Target.Free;
  end;
end;

var
  Command: string;
begin
  ReadOptions;
  if Length(Operands) = 0 then
    Command := 'list'
  else
    Command := Operands[0];
  if Command = 'list' then
  begin
    NeedOperands(Ord(Length(Operands) > 0));
    Halt(Partition.Listing.ListDisks(Parsable));
  end;
  if Command = 'types' then
  begin
    NeedOperands(1);
    Halt(ShowTypes(Parsable));
  end;
  if Length(Operands) < 2 then
  begin
    PrintErrorString(Usage);
    Halt(1);
  end;
  if (Command = 'show') or (Command = 'free') or (Command = 'check') then
    Halt(RunReport(Command));
  if (Command <> 'create-table') and (Command <> 'add') and (Command <> 'delete') and (Command <> 'resize') and
     (Command <> 'rename') and (Command <> 'set-type') and (Command <> 'bootable') and (Command <> 'rescan') then
    Fail('unknown command ' + Command + ' (partition --help lists them)');
  Halt(RunEdit(Command));
end.
