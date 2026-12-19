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
  The disks an installation could go to, as the front ends show them:
  each disk with its size, model, partition table, partitions (with
  what file system each holds and whether it is mounted) and free
  regions, and whether the running system needs it (the installer's
  own medium is never offered). Root's: disks are opened to be read.

  How far a partition's file system could shrink or grow
  (Formatting.Resizing) is asked for one partition at a time, since it
  reads the file system's records.
}
unit Installation.DiskSurvey;

{$mode objfpc}
{$H+}

interface

uses
  Sys.Disks,
  Partitions.Tables,
  Partitions.FileSystems,
  Formatting.Bounds;

type
  TPartitionSurvey = record
    Number: LongWord;
    { "disk2p1". }
    DeviceName: string;
    FirstSector: QWord;
    LastSector: QWord;
    SizeInBytes: QWord;
    { libpartitions' short name ("efi", "linux") and description. }
    TypeName: string;
    TypeDescription: string;
    Name: string;
    UniqueGuid: string;
    FileSystem: TFileSystemKind;
    FileSystemName: string;
    IsMounted: Boolean;
  end;
  TPartitionSurveys = array of TPartitionSurvey;

  TDiskSurvey = record
    Information: TDiskInformation;
    TableKind: TPartitionTableKind;
    { Notes from reading the table (a damaged primary GPT, ...). }
    TableNotes: string;
    Partitions: TPartitionSurveys;
    FreeRegions: TFreeRegionArray;
    { The running system's disk (its system or boot volume). }
    IsLiveSystemDisk: Boolean;
  end;
  TDiskSurveys = array of TDiskSurvey;

{ Every whole disk (ErrorNone, or why the disks cannot be listed). }
function SurveyDisks(out Disks: TDiskSurveys): LongInt;
function SurveyDisk(const DiskName: string; out Survey: TDiskSurvey): LongInt;
{ The resize bounds of the file system on partition DeviceName; False
  (Problem: why) for none or a format that is not measured. }
function PartitionResizeBounds(const DeviceName: string; out Bounds: TResizeBounds; out Problem: string): Boolean;
{ The partition numbered Number in Survey; False if there is none. }
function FindSurveyedPartition(constref Survey: TDiskSurvey; Number: LongWord;
  out Partition: TPartitionSurvey): Boolean;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Partitions.Guids,
  Partitions.Types,
  Partitions.TableIo,
  Partitions.DiskSectors,
  Formatting.Targets,
  Formatting.DiskTargets,
  Formatting.Resizing,
  Installation.LiveSystem;

function SurveyPartitions(Device: TDiskSectorDevice; Table: TPartitionTable; const DiskName: string;
  const DiskPartitions: TDiskInformationArray): TPartitionSurveys;
var
  Index, Known: Integer;
  Entry: TPartitionEntry;
  Survey: TPartitionSurvey;
begin
  Result := nil;
  for Index := 0 to Table.PartitionCount - 1 do
  begin
    Entry := Table.PartitionAt(Index);
    if Entry.IsExtended then
      Continue;
    Survey := Default(TPartitionSurvey);
    Survey.Number := Entry.Number;
    Survey.DeviceName := DiskName + 'p' + IntToStr(Entry.Number);
    Survey.FirstSector := Entry.FirstSector;
    Survey.LastSector := Entry.LastSector;
    Survey.SizeInBytes := (Entry.LastSector - Entry.FirstSector + 1) * Table.SectorSize;
    if Table.Kind = TableKindGpt then
    begin
      Survey.TypeName := ShortNameOfGptType(Entry.TypeGuid);
      Survey.TypeDescription := DescribeGptType(Entry.TypeGuid);
      Survey.UniqueGuid := GuidToText(Entry.UniqueGuid);
    end
    else
      Survey.TypeDescription := DescribeMbrType(Entry.MbrType);
    Survey.Name := Entry.Name;
    Survey.FileSystem := ProbeFileSystem(Device, Entry.FirstSector, Entry.LastSector - Entry.FirstSector + 1);
    Survey.FileSystemName := FileSystemName(Survey.FileSystem);
    for Known := 0 to High(DiskPartitions) do
      if DiskPartitions[Known].PartitionNumber = Entry.Number then
        Survey.IsMounted := DiskPartitions[Known].IsInUse;
    SetLength(Result, Length(Result) + 1);
    Result[High(Result)] := Survey;
  end;
end;

function SurveyDisk(const DiskName: string; out Survey: TDiskSurvey): LongInt;
var
  Device: TDiskSectorDevice;
  Table: TPartitionTable;
  Notes: TStringArray;
  Live: TLiveSystem;
  DiskPartitions: TDiskInformationArray;
begin
  Survey := Default(TDiskSurvey);
  Result := GetDiskInformation(DiskName, Survey.Information);
  if Result <> ErrorNone then
    Exit;
  FindLiveSystem(Live);
  Survey.IsLiveSystemDisk := IsLiveSystemDisk(Live, Survey.Information.Name);
  if ListPartitionsOf(Survey.Information.Name, DiskPartitions) <> ErrorNone then
    DiskPartitions := nil;
  Device := TDiskSectorDevice.Create;
  try
    Result := Device.Open(Survey.Information.Name, False);
    if Result <> ErrorNone then
      Exit;
    case ReadPartitionTable(Device, Table, Notes) of
      TableReadDone, TableReadDamaged:
        try
          Survey.TableKind := Table.Kind;
          Survey.TableNotes := String.Join('; ', Notes);
          Survey.Partitions := SurveyPartitions(Device, Table, Survey.Information.Name, DiskPartitions);
          Survey.FreeRegions := Table.FreeRegions;
        finally
          Table.Free;
        end;
      TableReadFailed:
        Survey.TableNotes := String.Join('; ', Notes);
    else
      Survey.TableKind := TableKindNone;
    end;
  finally
    Device.Free;
  end;
end;

function SurveyDisks(out Disks: TDiskSurveys): LongInt;
var
  Found: TDiskInformationArray;
  Index: Integer;
  Survey: TDiskSurvey;
begin
  Disks := nil;
  Result := ListDisks(Found, True);
  if Result <> ErrorNone then
    Exit;
  for Index := 0 to High(Found) do
    { The installer image's own disk is no place to install to. }
    if not Found[Index].IsLiveMedium and (SurveyDisk(Found[Index].Name, Survey) = ErrorNone) then
    begin
      SetLength(Disks, Length(Disks) + 1);
      Disks[High(Disks)] := Survey;
    end;
end;

function PartitionResizeBounds(const DeviceName: string; out Bounds: TResizeBounds; out Problem: string): Boolean;
var
  Target: TDiskBlockTarget;
begin
  Bounds := Default(TResizeBounds);
  Problem := '';
  Target := nil;
  try
    try
      Target := TDiskBlockTarget.Create(DeviceName, False);
      Bounds := GetResizeBounds(Target);
      Result := True;
    except
      on Error: Exception do
      begin
        Problem := Error.Message;
        Result := False;
      end;
    end;
  finally
    Target.Free;
  end;
end;

function FindSurveyedPartition(constref Survey: TDiskSurvey; Number: LongWord;
  out Partition: TPartitionSurvey): Boolean;
var
  Index: Integer;
begin
  Partition := Default(TPartitionSurvey);
  for Index := 0 to High(Survey.Partitions) do
    if Survey.Partitions[Index].Number = Number then
    begin
      Partition := Survey.Partitions[Index];
      Exit(True);
    end;
  Result := False;
end;

end.
