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
  The partition command's reports: the disks (list), one disk's table
  (show), its free space (free), the partition types (types) and the
  table's problems (check). With Parsable each line is fields separated
  by tabs, for scripts; the usage text names the fields.
}
unit Partition.Listing;

{$mode objfpc}{$H+}

interface

uses
  Partitions.Tables,
  Partition.Targets;

{ Exit statuses: 0, or 1 when something failed (said on standard error). }
function ListDisks(Parsable: Boolean): Integer;
function ShowTable(Target: TPartitionTarget; Table: TPartitionTable; const Notes: array of string;
  Parsable: Boolean): Integer;
function ShowFreeSpace(Table: TPartitionTable; Parsable: Boolean): Integer;
function ShowTypes(Parsable: Boolean): Integer;
function CheckTable(Target: TPartitionTarget; Table: TPartitionTable; const Notes: array of string): Integer;

{ Short name of a partition's type: "efi", a GUID, an MBR byte "83". }
function TypeNameOf(Table: TPartitionTable; constref Entry: TPartitionEntry): string;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Errors,
  Sys.Streams,
  Sys.Disks,
  Partitions.Guids,
  Partitions.Types,
  Partitions.TableIo,
  Partitions.FileSystems,
  Partitions.DiskSectors;

const
  Tab = #9;

function TypeNameOf(Table: TPartitionTable; constref Entry: TPartitionEntry): string;
var
  PartitionType: TPartitionType;
  Index: Integer;
begin
  if Table.Kind = TableKindGpt then
    Exit(ShortNameOfGptType(Entry.TypeGuid));
  for Index := 0 to PartitionTypeCount - 1 do
  begin
    PartitionType := PartitionTypeAt(Index);
    if PartitionType.MbrType = Entry.MbrType then
      Exit(LowerCase(IntToHex(Entry.MbrType, 2)) + ' (' + PartitionType.ShortName + ')');
  end;
  Result := LowerCase(IntToHex(Entry.MbrType, 2));
end;

function DescriptionOf(Table: TPartitionTable; constref Entry: TPartitionEntry): string;
begin
  if Table.Kind = TableKindGpt then
    Result := DescribeGptType(Entry.TypeGuid)
  else
    Result := DescribeMbrType(Entry.MbrType);
end;

function DashIfEmpty(const Text: string): string;
begin
  if Text = '' then
    Result := '-'
  else
    Result := Text;
end;

{ The table kind of a disk of the system, read through it. }
function TableKindOfDisk(const Name: string): string;
var
  Device: TDiskSectorDevice;
  Table: TPartitionTable;
  Notes: TStringArray;
begin
  Result := '?';
  Device := TDiskSectorDevice.Create;
  try
    if Device.Open(Name, False) <> ErrorNone then
      Exit;
    case ReadPartitionTable(Device, Table, Notes) of
      TableReadDamaged: Result := 'damaged';
      TableReadFailed: Result := 'unreadable';
    else
      Result := TableKindName(Table.Kind);
    end;
    Table.Free;
  finally
    Device.Free;
  end;
end;

function StateOf(constref Information: TDiskInformation): string;
begin
  Result := '';
  if Information.IsInUse then
    Result := 'in-use';
  if Information.IsReadOnly then
    Result := Result + ',read-only';
  if Information.IsRemovable then
    Result := Result + ',removable';
  if (Result <> '') and (Result[1] = ',') then
    Delete(Result, 1, 1);
  Result := DashIfEmpty(Result);
end;

function ListDisks(Parsable: Boolean): Integer;
var
  Disks: TDiskInformationArray;
  Index: Integer;
  Information: TDiskInformation;
  Probe: TDiskInformation;
  Kind: string;
  Error: LongInt;
begin
  Result := 0;
  Error := Sys.Disks.ListDisks(Disks, False);
  if Error <> ErrorNone then
  begin
    PrintErrorStringLine('partition: /dev: ' + StrPas(ErrorMessage(Error)));
    Exit(1);
  end;
  if Disks = nil then
  begin
    Error := GetDiskInformation('disk0', Probe);
    if Error = ErrorAccessDenied then
    begin
      PrintErrorStringLine('partition: the disks cannot be opened: ' + StrPas(ErrorMessage(Error)) +
        ' (only root opens disks)');
      Exit(1);
    end;
  end;
  if not Parsable then
    WriteLn(Format('%-12s %8s %6s %-10s %-18s %s', ['DEVICE', 'SIZE', 'SECTOR', 'TABLE', 'STATE', 'MODEL']));
  for Index := 0 to High(Disks) do
  begin
    Information := Disks[Index];
    if Information.IsPartition then
    begin
      if Parsable then
        WriteLn(Information.Name, Tab, 'partition', Tab, Information.SizeInBytes, Tab, Information.SectorSize, Tab,
          Information.ParentName, Tab, Information.FirstSectorOnDisk, Tab, StateOf(Information))
      else
        WriteLn(Format('  %-10s %8s %6s %-10s %-18s', [Information.Name,
          SectorsText(Information.SectorCount, Information.SectorSize), '', '', StateOf(Information)]));
      Continue;
    end;
    Kind := TableKindOfDisk(Information.Name);
    if Parsable then
      WriteLn(Information.Name, Tab, 'disk', Tab, Information.SizeInBytes, Tab, Information.SectorSize, Tab,
        Kind, Tab, Information.Model, Tab, StateOf(Information))
    else
      WriteLn(Format('%-12s %8s %6d %-10s %-18s %s', [Information.Name,
        SectorsText(Information.SectorCount, Information.SectorSize), Information.SectorSize, Kind,
        StateOf(Information), Information.Model]));
  end;
end;

function ShowTable(Target: TPartitionTarget; Table: TPartitionTable; const Notes: array of string;
  Parsable: Boolean): Integer;
var
  Index: Integer;
  Entry: TPartitionEntry;
  FileSystem: string;
  Note: string;
begin
  Result := 0;
  if Parsable then
  begin
    if Table.Kind = TableKindGpt then
      WriteLn('table', Tab, 'gpt', Tab, Table.SectorSize, Tab, Table.SectorCount, Tab, Table.FirstUsableSector, Tab,
        Table.LastUsableSector, Tab, GuidToText(Table.DiskGuid))
    else
      WriteLn('table', Tab, TableKindName(Table.Kind), Tab, Table.SectorSize, Tab, Table.SectorCount, Tab,
        Table.FirstUsableSector, Tab, Table.LastUsableSector, Tab, LowerCase(IntToHex(Table.DiskSignature, 8)));
  end
  else
  begin
    WriteLn(Target.Title, ': ', SectorsText(Table.SectorCount, Table.SectorSize), ', ', Table.SectorCount,
      ' sectors of ', Table.SectorSize, ' bytes');
    case Table.Kind of
      TableKindGpt: WriteLn('GPT, disk GUID ', GuidToText(Table.DiskGuid));
      TableKindMbr: WriteLn('MBR, disk signature ', LowerCase(IntToHex(Table.DiskSignature, 8)));
    else
      WriteLn('no partition table');
    end;
    if Table.Kind <> TableKindNone then
      WriteLn('usable sectors ', Table.FirstUsableSector, '-', Table.LastUsableSector, ', aligned to ',
        Table.AlignmentSectors, ' sectors (', SectorsText(Table.AlignmentSectors, Table.SectorSize), ')');
    for Note in Notes do
      WriteLn('note: ', Note);
    if Table.PartitionCount > 0 then
      WriteLn(Format('%4s %12s %12s %8s  %-22s %-8s %s', ['#', 'START', 'END', 'SIZE', 'TYPE', 'FS', 'NAME']));
  end;
  for Index := 0 to Table.PartitionCount - 1 do
  begin
    Entry := Table.PartitionAt(Index);
    if Entry.IsExtended then
      FileSystem := ''
    else
      FileSystem := FileSystemName(ProbeFileSystem(Target.Device, Entry.FirstSector,
        Entry.LastSector - Entry.FirstSector + 1));
    if Parsable then
      WriteLn(Entry.Number, Tab, Entry.FirstSector, Tab, Entry.LastSector, Tab,
        Entry.LastSector - Entry.FirstSector + 1, Tab, TypeNameOf(Table, Entry), Tab, DashIfEmpty(FileSystem), Tab,
        DashIfEmpty(Entry.Name))
    else
      WriteLn(Format('%4d %12d %12d %8s  %-22s %-8s %s', [Entry.Number, Entry.FirstSector, Entry.LastSector,
        SectorsText(Entry.LastSector - Entry.FirstSector + 1, Table.SectorSize),
        Copy(DescriptionOf(Table, Entry), 1, 22), DashIfEmpty(FileSystem), Entry.Name]));
  end;
end;

function ShowFreeSpace(Table: TPartitionTable; Parsable: Boolean): Integer;
var
  Regions: TFreeRegionArray;
  Index: Integer;
  AlignedStart: QWord;
  AlignedText: string;
begin
  Result := 0;
  Regions := Table.FreeRegions;
  if not Parsable then
    WriteLn(Format('%12s %12s %8s %14s', ['START', 'END', 'SIZE', 'ALIGNED START']));
  for Index := 0 to High(Regions) do
  begin
    AlignedStart := Table.AlignUp(Regions[Index].FirstSector);
    if AlignedStart > Regions[Index].LastSector then
      AlignedText := '-'
    else
      AlignedText := IntToStr(AlignedStart);
    if Parsable then
      WriteLn(Regions[Index].FirstSector, Tab, Regions[Index].LastSector, Tab,
        Regions[Index].LastSector - Regions[Index].FirstSector + 1, Tab, AlignedText)
    else
      WriteLn(Format('%12d %12d %8s %14s', [Regions[Index].FirstSector, Regions[Index].LastSector,
        SectorsText(Regions[Index].LastSector - Regions[Index].FirstSector + 1, Table.SectorSize), AlignedText]));
  end;
end;

function ShowTypes(Parsable: Boolean): Integer;
var
  Index: Integer;
  PartitionType: TPartitionType;
  Code, MbrText: string;
begin
  Result := 0;
  if not Parsable then
    WriteLn(Format('%-20s %-5s %-4s %-36s %s', ['NAME', 'CODE', 'MBR', 'GPT TYPE GUID', 'DESCRIPTION']));
  for Index := 0 to PartitionTypeCount - 1 do
  begin
    PartitionType := PartitionTypeAt(Index);
    Code := '-';
    if PartitionType.GdiskCode <> 0 then
      Code := LowerCase(IntToHex(PartitionType.GdiskCode, 4));
    MbrText := '-';
    if PartitionType.MbrType <> 0 then
      MbrText := LowerCase(IntToHex(PartitionType.MbrType, 2));
    if Parsable then
      WriteLn(PartitionType.ShortName, Tab, Code, Tab, MbrText, Tab, GuidToText(PartitionType.GptGuid), Tab,
        PartitionType.Description)
    else
      WriteLn(Format('%-20s %-5s %-4s %-36s %s', [PartitionType.ShortName, Code, MbrText,
        GuidToText(PartitionType.GptGuid), PartitionType.Description]));
  end;
end;

function CheckTable(Target: TPartitionTarget; Table: TPartitionTable; const Notes: array of string): Integer;
var
  Problems: TStringArray;
  Text: string;
begin
  Result := 0;
  for Text in Notes do
    WriteLn(Target.Title, ': note: ', Text);
  Problems := Table.FindProblems;
  for Text in Problems do
    WriteLn(Target.Title, ': problem: ', Text);
  if Problems <> nil then
    Exit(1);
  if Table.Kind = TableKindNone then
    WriteLn(Target.Title, ': no partition table')
  else
    WriteLn(Target.Title, ': ', TableKindName(Table.Kind), ' table with ', Table.PartitionCount,
      ' partitions: no problems found');
end;

end.
