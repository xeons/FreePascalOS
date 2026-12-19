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
  What a disk will look like after the plan's changes, before anything
  is written: the changes are made to the table in memory as the
  installation would make them (Installation.DiskPreparation.
  BuildPlannedTable, the same refusals), and the result is described as
  the survey describes a disk, each partition with the file system it
  will hold (the planned format, or what is there now). The front ends
  draw their partition maps from it while manual partitioning is edited.
}
unit Installation.DiskPreview;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Installation.Plan,
  Installation.DiskSurvey;

{ False (Problems: why) when a change is refused or the disk cannot be
  read; Survey is then the layout up to the refusal. }
function PreviewDiskPlan(constref GivenDisk: TDiskPlan; out Survey: TDiskSurvey; out Problems: TStringArray): Boolean;

implementation

uses
  Abi.SystemCalls,
  Sys.Errors,
  Partitions.Guids,
  Partitions.Types,
  Partitions.Tables,
  Partitions.FileSystems,
  Partitions.DiskSectors,
  Installation.Progress,
  Installation.GuidedLayout,
  Installation.DiskPreparation;

function PlannedFileSystemName(constref Disk: TDiskPlan; Number: LongWord; const Present: string): string;
var
  Format: TPartitionFormat;
begin
  if FormatOfPartition(Disk, Number, Format) then
    Result := FormatChoiceName(Format.FileSystem) + ' (new)'
  else
    Result := Present;
end;

function PreviewDiskPlan(constref GivenDisk: TDiskPlan; out Survey: TDiskSurvey; out Problems: TStringArray): Boolean;
var
  Disk: TDiskPlan;
  Device: TDiskSectorDevice;
  Table: TPartitionTable;
  Created: TStringArray;
  Reporter: TInstallationReporter;
  Index: Integer;
  Entry: TPartitionEntry;
  Partition: TPartitionSurvey;
  Line: string;
  Error: LongInt;
begin
  Problems := nil;
  Disk := GivenDisk;
  ExpandGuidedPlan(Disk);
  Result := False;
  Error := SurveyDisk(Disk.DiskName, Survey);
  if Error <> ErrorNone then
  begin
    SetLength(Problems, 1);
    Problems[0] := 'cannot read ' + Disk.DiskName + ': ' + string(ErrorMessage(Error));
    Exit;
  end;
  Reporter := TInstallationReporter.Create;
  Device := TDiskSectorDevice.Create;
  Table := nil;
  try
    if Device.Open(Disk.DiskName, False) <> ErrorNone then
      Exit;
    Result := BuildPlannedTable(Disk, Device, Reporter, Table, Created);
    if Table <> nil then
    begin
      Survey.TableKind := Table.Kind;
      Survey.FreeRegions := Table.FreeRegions;
      Survey.Partitions := nil;
      for Index := 0 to Table.PartitionCount - 1 do
      begin
        Entry := Table.PartitionAt(Index);
        Partition := Default(TPartitionSurvey);
        Partition.Number := Entry.Number;
        Partition.DeviceName := Disk.DiskName + 'p' + IntToStr(Entry.Number);
        Partition.FirstSector := Entry.FirstSector;
        Partition.LastSector := Entry.LastSector;
        Partition.SizeInBytes := (Entry.LastSector - Entry.FirstSector + 1) * Table.SectorSize;
        Partition.TypeName := ShortNameOfGptType(Entry.TypeGuid);
        Partition.TypeDescription := DescribeGptType(Entry.TypeGuid);
        Partition.Name := Entry.Name;
        Partition.UniqueGuid := GuidToText(Entry.UniqueGuid);
        Partition.FileSystem := ProbeFileSystem(Device, Entry.FirstSector, Entry.LastSector - Entry.FirstSector + 1);
        Partition.FileSystemName := PlannedFileSystemName(Disk, Entry.Number, FileSystemName(Partition.FileSystem));
        SetLength(Survey.Partitions, Length(Survey.Partitions) + 1);
        Survey.Partitions[High(Survey.Partitions)] := Partition;
      end;
    end;
    for Line in Reporter.Lines do
      if Copy(Line, 1, 7) = 'error: ' then
      begin
        SetLength(Problems, Length(Problems) + 1);
        Problems[High(Problems)] := Copy(Line, 8, MaxInt);
      end;
  finally
    Table.Free;
    Device.Free;
    Reporter.Free;
  end;
end;

end.
