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
  Carrying out a plan's disk part (in its manual form: a guided plan is
  expanded first, Installation.GuidedLayout):

    1. the disk is released: every volume on it is unmounted (the
       kernel mounts what it finds under /volumes by itself), so that
       its partitions may change;
    2. its partition table is read (or a new GPT made) and the changes
       are made in memory in their order, each refusal told in words;
       a partition holding a file system is only resized where that is
       safe: growing (the file system keeps its size until a resizer
       grows it) up to what Formatting.Resizing says the format can
       take, never shrinking one that is kept;
    3. the first MiB of every partition made or to be formatted is
       zeroed, so the kernel does not mount what was there before;
    4. the table is written (backup GPT first) and read again by the
       kernel (diskNpM appear as the table now says);
    5. the file systems are made (libformatting, through the partition
       devices).

  The result names the partitions the rest of the installation uses:
  the EFI system partition, the system partition and the extra mount
  points, each with its device and its GPT entry (number, sectors,
  unique GUID), which the boot entry and the mount table need.
}
unit Installation.DiskPreparation;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Partitions.Tables,
  Partitions.DiskSectors,
  Installation.Plan,
  Installation.Progress;

type
  TPreparedPartition = record
    Number: LongWord;
    { "disk2p1". }
    DeviceName: string;
    Entry: TPartitionEntry;
    { The unique partition GUID as text (capitals). }
    UniqueGuid: string;
  end;

  TPreparedMount = record
    Partition: TPreparedPartition;
    Folder: string;
    Options: string;
  end;

  TPreparedDisk = record
    DiskName: string;
    SectorSize: LongWord;
    Esp: TPreparedPartition;
    System: TPreparedPartition;
    Mounts: array of TPreparedMount;
  end;

{ The table the plan's changes make of the one on Device (or of a new
  GPT), in memory; Created: the numbers of the partitions made. False
  (the reporter told why) when a change is refused. }
function BuildPlannedTable(constref Disk: TDiskPlan; Device: TDiskSectorDevice; Reporter: TInstallationReporter;
  out Table: TPartitionTable; out Created: TStringArray): Boolean;
{ Unmounts every volume on DiskName; False (logged) if one stays. }
function ReleaseDisk(const DiskName: string; Reporter: TInstallationReporter): Boolean;
{ Steps 1 to 5 above. RequiredSystemBytes: the least the system
  partition may have (the files to copy and room to spare). }
function PrepareDisk(constref Disk: TDiskPlan; RequiredSystemBytes: QWord; Reporter: TInstallationReporter;
  out Prepared: TPreparedDisk): Boolean;

implementation

uses
  Abi.SystemCalls,
  Sys.Errors,
  Sys.Mounts,
  Partitions.Guids,
  Partitions.Types,
  Partitions.TableIo,
  Partitions.FileSystems,
  Formatting.Options,
  Formatting.Bounds,
  Formatting.Targets,
  Formatting.DiskTargets,
  Formatting.Creation,
  Installation.Sizes,
  Installation.LiveSystem,
  Installation.DiskSurvey;

const
  WipedBytes = 1024 * 1024;

function DeviceOfMountSource(const Source: string): string;
begin
  Result := Source;
  if Copy(Result, 1, 5) = '/dev/' then
    Delete(Result, 1, 5)
  else if Copy(Result, 1, 9) = '/volumes/' then
    Delete(Result, 1, 9);
end;

function ReleaseDisk(const DiskName: string; Reporter: TInstallationReporter): Boolean;
var
  Index, Round: Integer;
  Description: TMountDescription;
  Points: array of string;
  Point: string;
  Error: LongInt;
begin
  { Folders first (a volume mounted at /data as well as under /volumes),
    then the volumes themselves; a second round finds what the first
    could not take yet. }
  for Round := 1 to 3 do
  begin
    Points := nil;
    Index := 0;
    while GetMountDescription(Index, Description) do
    begin
      if not Description.IsBindMount and (DiskOfDevice(DeviceOfMountSource(Description.Source)) = DiskName) or
         (DiskOfDevice(Description.Name) = DiskName) then
      begin
        if Description.IsAtDirectory then
          Insert(Description.MountPoint, Points, 0)
        else
        begin
          SetLength(Points, Length(Points) + 1);
          Points[High(Points)] := Description.MountPoint;
        end;
      end;
      Inc(Index);
    end;
    if Points = nil then
      Exit(True);
    for Point in Points do
    begin
      Error := UnmountVolume(Point, False);
      if Error = ErrorNone then
        Reporter.Log('unmounted ' + Point)
      else if Round = 3 then
        Reporter.Fail('cannot unmount ' + Point + ': ' + string(ErrorMessage(Error)));
    end;
  end;
  Result := False;
end;

function SectorsOf(Bytes: QWord; SectorSize: LongWord): QWord;
begin
  Result := Bytes div SectorSize;
end;

function FindEntry(Table: TPartitionTable; Number: LongWord; out Entry: TPartitionEntry): Boolean;
var
  Index: Integer;
begin
  Index := Table.IndexOfNumber(Number);
  Result := Index >= 0;
  if Result then
    Entry := Table.PartitionAt(Index)
  else
    Entry := Default(TPartitionEntry);
end;

function IsFormatted(constref Disk: TDiskPlan; Number: LongWord): Boolean;
var
  Format: TPartitionFormat;
begin
  Result := FormatOfPartition(Disk, Number, Format);
end;

function ResizeIsSafe(constref Disk: TDiskPlan; Device: TDiskSectorDevice; Table: TPartitionTable;
  constref Change: TPartitionChange; NewSectors: QWord; Reporter: TInstallationReporter): Boolean;
var
  Entry: TPartitionEntry;
  OldSectors: QWord;
  Kind: Partitions.FileSystems.TFileSystemKind;
  Bounds: TResizeBounds;
  Problem, DeviceName: string;
begin
  Result := False;
  if not FindEntry(Table, Change.Number, Entry) then
  begin
    Reporter.Fail('there is no partition ' + IntToStr(Change.Number) + ' to resize');
    Exit;
  end;
  OldSectors := Entry.LastSector - Entry.FirstSector + 1;
  Kind := ProbeFileSystem(Device, Entry.FirstSector, OldSectors);
  if (Kind = Partitions.FileSystems.FileSystemNone) or IsFormatted(Disk, Change.Number) then
    Exit(True);
  if NewSectors < OldSectors then
  begin
    Reporter.Fail(Format('partition %d holds %s, which cannot be shrunk yet; format it or leave its size',
      [Change.Number, FileSystemName(Kind)]));
    Exit;
  end;
  DeviceName := Disk.DiskName + 'p' + IntToStr(Change.Number);
  if not PartitionResizeBounds(DeviceName, Bounds, Problem) then
  begin
    Reporter.Fail(Format('partition %d: %s', [Change.Number, Problem]));
    Exit;
  end;
  if NewSectors * Device.SectorSize > Bounds.MaximumBytes then
  begin
    Reporter.Fail(Format('partition %d: %s volumes grow to %s at most', [Change.Number, Bounds.FormatName,
      SizeToText(Bounds.MaximumBytes)]));
    Exit;
  end;
  Reporter.LogFormat('partition %d grows to %s; its %s file system keeps its %s until it is grown',
    [Change.Number, SizeToText(NewSectors * Device.SectorSize), Bounds.FormatName, SizeToText(Bounds.CurrentBytes)]);
  Result := True;
end;

function ApplyChange(constref Disk: TDiskPlan; Device: TDiskSectorDevice; Table: TPartitionTable;
  constref Change: TPartitionChange; var Created: TStringArray; Reporter: TInstallationReporter): Boolean;
var
  Wanted: TNewPartition;
  PartitionType: TPartitionType;
  Number: LongWord;
  NewSectors: QWord;
  Problem: string;
  Made: TPartitionEntry;
begin
  Result := False;
  case Change.Kind of
    ChangeCreate:
      begin
        if not FindPartitionType(Change.TypeName, PartitionType) then
        begin
          Reporter.Fail('unknown partition type ' + Change.TypeName);
          Exit;
        end;
        Wanted := Default(TNewPartition);
        Wanted.Number := Change.Number;
        Wanted.SectorCount := SectorsOf(Change.SizeInBytes, Table.SectorSize);
        Wanted.TypeGuid := PartitionType.GptGuid;
        Wanted.Name := Change.Name;
        if not Table.AddPartition(Wanted, Number, Problem) then
        begin
          Reporter.Fail('cannot create the ' + Change.TypeName + ' partition: ' + Problem);
          Exit;
        end;
        Made := Table.PartitionAt(Table.IndexOfNumber(Number));
        Reporter.LogFormat('partition %d made: %s, %s', [Number, PartitionType.Description,
          SizeToText((Made.LastSector - Made.FirstSector + 1) * Table.SectorSize)]);
        SetLength(Created, Length(Created) + 1);
        Created[High(Created)] := IntToStr(Number);
      end;
    ChangeDelete:
      begin
        if not Table.DeletePartition(Change.Number, Problem) then
        begin
          Reporter.Fail('cannot delete partition ' + IntToStr(Change.Number) + ': ' + Problem);
          Exit;
        end;
        Reporter.LogFormat('partition %d deleted', [Change.Number]);
      end;
    ChangeResize:
      begin
        NewSectors := SectorsOf(Change.SizeInBytes, Table.SectorSize);
        if Change.SizeInBytes = RestOfDisk then
          NewSectors := Table.LargestSectorCountOf(Change.Number);
        if not ResizeIsSafe(Disk, Device, Table, Change, NewSectors, Reporter) then
          Exit;
        if not Table.ResizePartition(Change.Number, NewSectors, Problem) then
        begin
          Reporter.Fail('cannot resize partition ' + IntToStr(Change.Number) + ': ' + Problem);
          Exit;
        end;
        Reporter.LogFormat('partition %d resized to %s', [Change.Number, SizeToText(NewSectors * Table.SectorSize)]);
      end;
  end;
  Result := True;
end;

function OpenTable(constref Disk: TDiskPlan; Device: TDiskSectorDevice; Reporter: TInstallationReporter;
  out Table: TPartitionTable): Boolean;
var
  Notes: TStringArray;
  Note: string;
begin
  Table := nil;
  Result := False;
  if Disk.NewTable then
  begin
    Table := NewPartitionTable(Device, TableKindGpt);
    Reporter.Log('a new GUID partition table for ' + Disk.DiskName);
    Exit(True);
  end;
  case ReadPartitionTable(Device, Table, Notes) of
    TableReadNone:
      Reporter.Fail(Disk.DiskName + ' has no partition table: make a new one');
    TableReadFailed:
      Reporter.Fail(Disk.DiskName + '''s partition table cannot be read: ' + String.Join('; ', Notes));
  else
    for Note in Notes do
      Reporter.Log(Disk.DiskName + ': ' + Note);
    if Table.Kind <> TableKindGpt then
    begin
      Reporter.Fail(Disk.DiskName + ' has an MBR partition table; the system installs on a GUID partition table');
      FreeAndNil(Table);
      Exit;
    end;
    Result := True;
  end;
end;

function WipePartitionStart(Device: TDiskSectorDevice; Table: TPartitionTable; Number: LongWord): Boolean;
var
  Entry: TPartitionEntry;
  Sectors: QWord;
  Zeros: array of Byte;
begin
  if not FindEntry(Table, Number, Entry) then
    Exit(True);
  Sectors := WipedBytes div Table.SectorSize;
  if Sectors > Entry.LastSector - Entry.FirstSector + 1 then
    Sectors := Entry.LastSector - Entry.FirstSector + 1;
  SetLength(Zeros, Sectors * Table.SectorSize);
  FillChar(Zeros[0], Length(Zeros), 0);
  Result := Device.WriteSectors(Entry.FirstSector, LongWord(Sectors), Zeros[0]);
end;

function FormattingKindOf(Choice: TFormatChoice): Formatting.Options.TFileSystemKind;
begin
  case Choice of
    FormatFat32: Result := Formatting.Options.FileSystemFat32;
    FormatExFat: Result := Formatting.Options.FileSystemExFat;
  else
    Result := Formatting.Options.FileSystemExt4;
  end;
end;

function DefaultLabelOf(constref Disk: TDiskPlan; Number: LongWord): string;
begin
  if Number = Disk.EspNumber then
    Result := EspVolumeLabel
  else if Number = Disk.SystemNumber then
    Result := SystemVolumeLabel
  else
    Result := '';
end;

function FormatPartitions(constref Disk: TDiskPlan; Reporter: TInstallationReporter): Boolean;
var
  Index: Integer;
  Request: TPartitionFormat;
  Options: TFormatOptions;
  Report: TFormatReport;
  Target: TDiskBlockTarget;
  DeviceName: string;
begin
  Result := False;
  for Index := 0 to High(Disk.Formats) do
  begin
    Request := Disk.Formats[Index];
    if Request.FileSystem = FormatKeep then
      Continue;
    Reporter.StepProgress(Index / Length(Disk.Formats));
    DeviceName := Disk.DiskName + 'p' + IntToStr(Request.Number);
    DefaultFormatOptions(Options);
    Options.VolumeLabel := Request.VolumeLabel;
    if Options.VolumeLabel = '' then
      Options.VolumeLabel := DefaultLabelOf(Disk, Request.Number);
    Target := nil;
    try
      try
        Target := TDiskBlockTarget.Create(DeviceName, True);
        CreateFileSystem(Target, FormattingKindOf(Request.FileSystem), Options, Report);
        Target.Flush;
      except
        on Error: Exception do
        begin
          Reporter.Fail('cannot make ' + FormatChoiceName(Request.FileSystem) + ' on ' + DeviceName + ': ' +
            Error.Message);
          Exit;
        end;
      end;
    finally
      Target.Free;
    end;
    Reporter.LogFormat('%s: %s made, label "%s", %s', [DeviceName, Report.FormatName, Report.VolumeLabel,
      Report.Identifier]);
  end;
  Result := True;
end;

function PreparedPartitionOf(Table: TPartitionTable; const DiskName: string; Number: LongWord;
  out Partition: TPreparedPartition): Boolean;
begin
  Partition := Default(TPreparedPartition);
  Partition.Number := Number;
  Partition.DeviceName := DiskName + 'p' + IntToStr(Number);
  Result := FindEntry(Table, Number, Partition.Entry);
  if Result then
    Partition.UniqueGuid := GuidToText(Partition.Entry.UniqueGuid);
end;

function CheckChosenPartitions(constref Disk: TDiskPlan; Device: TDiskSectorDevice; Table: TPartitionTable;
  RequiredSystemBytes: QWord; Reporter: TInstallationReporter; out Prepared: TPreparedDisk): Boolean;
var
  Index: Integer;
  Mount: TPreparedMount;
  Kind: Partitions.FileSystems.TFileSystemKind;
  SystemBytes: QWord;
begin
  Result := False;
  if not PreparedPartitionOf(Table, Disk.DiskName, Disk.EspNumber, Prepared.Esp) then
  begin
    Reporter.Fail('there is no partition ' + IntToStr(Disk.EspNumber) + ' for the EFI system partition');
    Exit;
  end;
  if not PreparedPartitionOf(Table, Disk.DiskName, Disk.SystemNumber, Prepared.System) then
  begin
    Reporter.Fail('there is no partition ' + IntToStr(Disk.SystemNumber) + ' for the system');
    Exit;
  end;
  if not IsFormatted(Disk, Disk.EspNumber) then
  begin
    Kind := ProbeFileSystem(Device, Prepared.Esp.Entry.FirstSector,
      Prepared.Esp.Entry.LastSector - Prepared.Esp.Entry.FirstSector + 1);
    if not (Kind in [Partitions.FileSystems.FileSystemFat12, Partitions.FileSystems.FileSystemFat16,
      Partitions.FileSystems.FileSystemFat32]) then
    begin
      Reporter.Fail('the EFI system partition must hold a FAT file system: format it FAT32');
      Exit;
    end;
  end;
  SystemBytes := (Prepared.System.Entry.LastSector - Prepared.System.Entry.FirstSector + 1) * Table.SectorSize;
  if SystemBytes < RequiredSystemBytes then
  begin
    Reporter.Fail(Format('the system partition has %s; the system needs %s', [SizeToText(SystemBytes),
      SizeToText(RequiredSystemBytes)]));
    Exit;
  end;
  for Index := 0 to High(Disk.MountPoints) do
  begin
    Mount := Default(TPreparedMount);
    if not PreparedPartitionOf(Table, Disk.DiskName, Disk.MountPoints[Index].Number, Mount.Partition) then
    begin
      Reporter.Fail('there is no partition ' + IntToStr(Disk.MountPoints[Index].Number) + ' to mount at ' +
        Disk.MountPoints[Index].Folder);
      Exit;
    end;
    Mount.Folder := Disk.MountPoints[Index].Folder;
    Mount.Options := Disk.MountPoints[Index].Options;
    SetLength(Prepared.Mounts, Length(Prepared.Mounts) + 1);
    Prepared.Mounts[High(Prepared.Mounts)] := Mount;
  end;
  Result := True;
end;

function WriteTable(Device: TDiskSectorDevice; Table: TPartitionTable; constref Disk: TDiskPlan;
  const Created: TStringArray; Reporter: TInstallationReporter): Boolean;
var
  Index: Integer;
  Number: LongWord;
  Problem: string;
  Found: Integer;
  Error: LongInt;
begin
  Result := False;
  for Index := 0 to High(Created) do
  begin
    Number := StrToInt(Created[Index]);
    if not WipePartitionStart(Device, Table, Number) then
    begin
      Reporter.Fail('cannot clear the start of partition ' + IntToStr(Number));
      Exit;
    end;
  end;
  for Index := 0 to High(Disk.Formats) do
    if (Disk.Formats[Index].FileSystem <> FormatKeep) and
       not WipePartitionStart(Device, Table, Disk.Formats[Index].Number) then
    begin
      Reporter.Fail('cannot clear the start of partition ' + IntToStr(Disk.Formats[Index].Number));
      Exit;
    end;
  if not WritePartitionTable(Device, Table, Problem) then
  begin
    Reporter.Fail('cannot write the partition table: ' + Problem);
    Exit;
  end;
  Reporter.Log('partition table written');
  Error := Device.Disk.RescanPartitions(Found);
  if Error <> ErrorNone then
  begin
    Reporter.Fail('the system cannot read the new partition table: ' + string(ErrorMessage(Error)));
    Exit;
  end;
  Reporter.LogFormat('the system reads %d partitions on %s', [Found, Disk.DiskName]);
  Result := True;
end;

function BuildPlannedTable(constref Disk: TDiskPlan; Device: TDiskSectorDevice; Reporter: TInstallationReporter;
  out Table: TPartitionTable; out Created: TStringArray): Boolean;
var
  Index: Integer;
begin
  Created := nil;
  Result := OpenTable(Disk, Device, Reporter, Table);
  if not Result then
    Exit;
  for Index := 0 to High(Disk.Changes) do
    if not ApplyChange(Disk, Device, Table, Disk.Changes[Index], Created, Reporter) then
      Exit(False);
end;

function PrepareDisk(constref Disk: TDiskPlan; RequiredSystemBytes: QWord; Reporter: TInstallationReporter;
  out Prepared: TPreparedDisk): Boolean;
var
  Live: TLiveSystem;
  Device: TDiskSectorDevice;
  Table: TPartitionTable;
  Created: TStringArray;
  Error: LongInt;
begin
  Prepared := Default(TPreparedDisk);
  Prepared.DiskName := Disk.DiskName;
  Result := False;
  FindLiveSystem(Live);
  if IsLiveSystemDisk(Live, Disk.DiskName) then
  begin
    Reporter.Fail(Disk.DiskName + ' holds the running system');
    Exit;
  end;
  if not ReleaseDisk(Disk.DiskName, Reporter) then
    Exit;
  Table := nil;
  Created := nil;
  Device := TDiskSectorDevice.Create;
  try
    Error := Device.Open(Disk.DiskName, True);
    if Error <> ErrorNone then
    begin
      Reporter.Fail('cannot open ' + Disk.DiskName + ': ' + string(ErrorMessage(Error)));
      Exit;
    end;
    Prepared.SectorSize := Device.SectorSize;
    Reporter.LogFormat('%s: %s, %d-byte sectors', [Disk.DiskName,
      SizeToText(Device.SectorCount * Device.SectorSize), Device.SectorSize]);
    if not BuildPlannedTable(Disk, Device, Reporter, Table, Created) then
      Exit;
    if not CheckChosenPartitions(Disk, Device, Table, RequiredSystemBytes, Reporter, Prepared) then
      Exit;
    Reporter.StepProgress(0.5);
    if not WriteTable(Device, Table, Disk, Created, Reporter) then
      Exit;
  finally
    Table.Free;
    Device.Free;
  end;
  Reporter.StartStep(StepFormatting);
  Result := FormatPartitions(Disk, Reporter);
end;

end.
