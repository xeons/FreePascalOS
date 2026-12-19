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
  The volume under test: found by its label (the test script labels
  every scratch disk) or made (a memory volume), what its format can do,
  and unmounting and mounting it again.
}
unit FsStress.Volumes;

{$mode objfpc}{$H+}

interface

type
  TStressTarget = record
    { The label, or "tmpfs". }
    Name: string;
    FileSystemType: string;
    { /volumes/diskN, or where the memory volume is mounted. }
    MountPath: string;
    { diskN (for mounting it again); empty for a memory volume. }
    DeviceName: string;
    { MountPath + '/fss': where the files go. }
    RootPath: string;
    IsMemory: Boolean;
    TotalBytes: QWord;
    HasHardLinks: Boolean;
    HasSymbolicLinks: Boolean;
    { Holes cost no space, far offsets work. }
    HasSparseFiles: Boolean;
    { The largest file; 0: no limit worth testing. }
    MaximumFileSize: QWord;
    { In bytes of UTF-8: the system's limit, below every format's. }
    MaximumNameLength: LongInt;
    { FAT12 and FAT16: a root folder of a fixed number of entries. }
    HasFixedRoot: Boolean;
    { ext: a fixed number of inodes. }
    HasInodeLimit: Boolean;
  end;

{ Finds the volume labelled Name (case ignored) and fills in what its
  format can do. }
function FindTarget(const Name: string; out Target: TStressTarget): Boolean;
{ Mounts a memory volume of SizeMib MiB at Folder. }
function MakeMemoryTarget(const Folder: string; SizeMib: LongInt; out Target: TStressTarget): Boolean;
{ The memory volume mounted at Folder already (for a worker process). }
procedure DescribeMemoryTarget(const Folder: string; SizeMib: LongInt; out Target: TStressTarget);
{ Unmounts the volume and mounts it again (the same device); 0 or an
  error code. The target's paths are updated. }
function RemountTarget(var Target: TStressTarget): LongInt;
{ The volume's free bytes now (0 if it does not tell). }
function FreeBytesOf(const Target: TStressTarget): QWord;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Files,
  Sys.Mounts,
  Sys.Processes,
  Sys.Volumes,
  FsStress.Report;

procedure DescribeFormat(var Target: TStressTarget);
var
  Kind: string;
begin
  Kind := LowerCase(Target.FileSystemType);
  Target.MaximumNameLength := 255;
  Target.MaximumFileSize := 0;
  Target.HasFixedRoot := False;
  Target.HasInodeLimit := False;
  if (Kind = 'ext2') or (Kind = 'ext3') or (Kind = 'ext4') then
  begin
    Target.HasHardLinks := True;
    Target.HasSymbolicLinks := True;
    Target.HasSparseFiles := True;
    Target.HasInodeLimit := True;
  end
  else if Kind = 'tmpfs' then
  begin
    Target.HasHardLinks := True;
    Target.HasSymbolicLinks := True;
    { Holes, but no file past size=. }
    Target.HasSparseFiles := False;
  end
  else
  begin
    { FAT, exFAT and NTFS (whose writing does no links yet). }
    Target.HasHardLinks := False;
    Target.HasSymbolicLinks := False;
    Target.HasSparseFiles := False;
    if Copy(Kind, 1, 3) = 'fat' then
      Target.MaximumFileSize := $FFFFFFFF;
    Target.HasFixedRoot := (Kind = 'fat12') or (Kind = 'fat16');
  end;
end;

function FillFromDescription(const Description: TVolumeDescription; out Target: TStressTarget): Boolean;
begin
  Target := Default(TStressTarget);
  Target.Name := string(PChar(@Description.VolumeLabel[0]));
  Target.FileSystemType := string(PChar(@Description.FileSystemType[0]));
  Target.MountPath := string(PChar(@Description.MountPoint[0]));
  Target.DeviceName := string(PChar(@Description.Name[0]));
  Target.RootPath := Target.MountPath + '/fss';
  Target.TotalBytes := Description.TotalBytes;
  DescribeFormat(Target);
  Result := True;
end;

function FindTarget(const Name: string; out Target: TStressTarget): Boolean;
var
  Index: LongInt;
  Description: TVolumeDescription;
begin
  Target := Default(TStressTarget);
  Index := 0;
  while GetVolumeDescription(Index, Description) do
  begin
    if SameText(Trim(string(PChar(@Description.VolumeLabel[0]))), Name) then
    begin
      Result := FillFromDescription(Description, Target);
      Target.Name := Name;
      Exit;
    end;
    Inc(Index);
  end;
  Result := False;
end;

procedure DescribeMemoryTarget(const Folder: string; SizeMib: LongInt; out Target: TStressTarget);
begin
  Target := Default(TStressTarget);
  Target.Name := 'tmpfs';
  Target.FileSystemType := 'tmpfs';
  Target.MountPath := Folder;
  Target.RootPath := Folder + '/fss';
  Target.IsMemory := True;
  Target.TotalBytes := QWord(SizeMib) shl 20;
  DescribeFormat(Target);
end;

function MakeMemoryTarget(const Folder: string; SizeMib: LongInt; out Target: TStressTarget): Boolean;
var
  Error: LongInt;
begin
  DescribeMemoryTarget(Folder, SizeMib, Target);
  CreateDirectory(PChar(Folder));
  Error := MountVolume('tmpfs', Folder, 'tmpfs', 'size=' + IntToStr(SizeMib) + 'm');
  if Error <> ErrorNone then
  begin
    ReportFailure('mounting a memory volume at ' + Folder + ': ' + ErrorText(Error));
    Exit(False);
  end;
  Result := True;
end;

function RemountTarget(var Target: TStressTarget): LongInt;
var
  Attempt: LongInt;
  Remounted: TStressTarget;
begin
  if Target.IsMemory then
    Exit(ErrorUnsupported);
  { Closed handles of ended threads and programs may take a moment. }
  Attempt := 0;
  repeat
    Result := UnmountVolume(Target.MountPath, False);
    if Result <> ErrorBusy then
      Break;
    Inc(Attempt);
    SleepMilliseconds(200);
  until Attempt >= 25;
  if Result <> ErrorNone then
    Exit;
  Result := MountVolume('/dev/' + Target.DeviceName, '', '', '');
  if Result <> ErrorNone then
    Exit;
  if not FindTarget(Target.Name, Remounted) then
    Exit(ErrorNotFound);
  Target.MountPath := Remounted.MountPath;
  Target.DeviceName := Remounted.DeviceName;
  Target.RootPath := Remounted.RootPath;
  Result := ErrorNone;
end;

function FreeBytesOf(const Target: TStressTarget): QWord;
var
  Index: LongInt;
  Description: TVolumeDescription;
begin
  Result := 0;
  if Target.IsMemory then
    Exit;
  Index := 0;
  while GetVolumeDescription(Index, Description) do
  begin
    if string(PChar(@Description.Name[0])) = Target.DeviceName then
    begin
      if Description.HasFreeSpace then
        Result := Description.FreeBytes;
      Exit;
    end;
    Inc(Index);
  end;
end;

end.
