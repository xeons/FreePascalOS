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
  Whole disks and partitions, read and written directly (Abi.Disks.inc).

  Every disk is /dev/diskN and each of its partitions /dev/diskNpM; the
  devices belong to root, so only root opens them. ListDisks says what
  there is: the disks in number order, each followed by its partitions.
  A TDisk opens one by name and reads and writes it at byte offsets:

    Disk := TDisk.Create;
    if Disk.Open('disk1', True) <> ErrorNone then ...
    Disk.ReadAt(0, Sector, Disk.SectorSize);       // the first sector
    Disk.WriteAt(Offset, Buffer, Count);           // everything or an error
    Disk.Flush;                                    // on the medium
    Disk.RescanPartitions(Found);                  // the new table in use
    Disk.Free;                                     // closes it

  ReadAt and WriteAt move all Count bytes or return an error: they go on
  after a short transfer, and a transfer that moves nothing is ErrorIo.
  Offsets and counts need not be whole sectors, but whole sectors at
  sector offsets go to the disk directly and are much faster; file
  system writers (mkfs) use those. Writes that would touch a mounted
  volume fail with ErrorBusy; writes elsewhere on the disk (its table,
  a partition not mounted) work while other partitions stay mounted.
  RescanPartitions needs a disk opened writable and nothing on it in use.

  Methods return ErrorNone or an Abi error code.
}
unit Sys.Disks;

{$mode objfpc}
{$H+}

interface

uses
  Abi.SystemCalls;

type
  TDiskInformation = record
    { "disk1", "disk1p2", and "/dev/disk1". }
    Name: string;
    Path: string;
    { What the drive says it is (a partition: its disk's). }
    Model: string;
    { A partition's disk ("disk1"); empty for a disk. }
    ParentName: string;
    SectorSize: LongWord;
    SectorCount: QWord;
    SizeInBytes: QWord;
    { Partitions: the first sector on the disk, and M of diskNpM. }
    FirstSectorOnDisk: QWord;
    PartitionNumber: LongWord;
    IsPartition: Boolean;
    IsRemovable: Boolean;
    IsReadOnly: Boolean;
    CanDiscard: Boolean;
    { A mounted volume is on it (a disk: on one of its partitions). }
    IsInUse: Boolean;
    { A GPT partition: its unique partition GUID as text, in capitals
      (0FC63DAF-8483-4772-8E79-3D69D8477DE4); empty otherwise. What
      /etc/fstab's PARTUUID= and the kernel option rootpartition= name. }
    PartitionGuid: string;
    { The live system's medium (kernel option live): not a place to
      install to. }
    IsLiveMedium: Boolean;
  end;
  TDiskInformationArray = array of TDiskInformation;

  TDisk = class
  private
    FHandle: Int64;
    FInformation: TDiskInformation;
    FIsWritable: Boolean;
    function GetIsOpen: Boolean;
  public
    constructor Create;
    destructor Destroy; override;
    { DeviceName is "disk1", "disk1p2" or a path in /dev. }
    function Open(const DeviceName: string; Writable: Boolean): LongInt;
    procedure Close;
    function ReadAt(Offset: QWord; var Buffer; Count: QWord): LongInt;
    function WriteAt(Offset: QWord; const Buffer; Count: QWord): LongInt;
    { Waits until everything written is on the medium (the disk's write
      cache flushed). }
    function Flush: LongInt;
    { What the device is now (IsInUse changes as volumes come and go). }
    function Refresh: LongInt;
    { Reads the disk's partition table again (a disk opened writable):
      its partitions become diskNpM devices, Found of them. }
    function RescanPartitions(out Found: Integer): LongInt;
    property IsOpen: Boolean read GetIsOpen;
    property IsWritable: Boolean read FIsWritable;
    property Handle: Int64 read FHandle;
    property Information: TDiskInformation read FInformation;
    property Name: string read FInformation.Name;
    property SectorSize: LongWord read FInformation.SectorSize;
    property SectorCount: QWord read FInformation.SectorCount;
    property SizeInBytes: QWord read FInformation.SizeInBytes;
  end;

{ "/dev/disk1" for "disk1"; a path stays as it is. }
function DiskPath(const Name: string): string;
{ Every disk and partition (only the disks with WholeDisksOnly), disks
  in number order each followed by its partitions. Devices that cannot
  be opened (not root) are left out. }
function ListDisks(out Disks: TDiskInformationArray; WholeDisksOnly: Boolean = False): LongInt;
function GetDiskInformation(const Name: string; out Information: TDiskInformation): LongInt;
{ The partitions of the disk named DiskName, by number. }
function ListPartitionsOf(const DiskName: string; out Partitions: TDiskInformationArray): LongInt;
{ The GPT partition whose unique GUID is GuidText (either case); False
  when no disk the caller can open has it. }
function FindPartitionByGuid(const GuidText: string; out Information: TDiskInformation): Boolean;

implementation

uses
  SysUtils,
  Sys.Kernel,
  Sys.Errors,
  Sys.Files,
  Sys.FirmwareGuids;

const
  DevicePrefix = '/dev/';

function DiskPath(const Name: string): string;
begin
  if (Name <> '') and (Name[1] = '/') then
    Result := Name
  else
    Result := DevicePrefix + Name;
end;

function FieldText(Text: PChar; Capacity: Integer): string;
var
  Length: Integer;
begin
  Length := 0;
  while (Length < Capacity) and (Text[Length] <> #0) do
    Inc(Length);
  SetString(Result, Text, Length);
end;

procedure ConvertInformation(constref Raw: TAbiDiskInformation; out Information: TDiskInformation);
begin
  Information := Default(TDiskInformation);
  Information.Name := FieldText(@Raw.Name[0], Length(Raw.Name));
  Information.Path := DiskPath(Information.Name);
  Information.Model := Trim(FieldText(@Raw.Model[0], Length(Raw.Model)));
  Information.ParentName := FieldText(@Raw.ParentName[0], Length(Raw.ParentName));
  Information.SectorSize := Raw.SectorSize;
  Information.SectorCount := Raw.SectorCount;
  Information.SizeInBytes := Raw.SectorCount * Raw.SectorSize;
  Information.FirstSectorOnDisk := Raw.FirstSectorOnDisk;
  Information.PartitionNumber := Raw.PartitionNumber;
  Information.IsPartition := (Raw.Flags and DiskFlagPartition) <> 0;
  Information.IsRemovable := (Raw.Flags and DiskFlagRemovable) <> 0;
  Information.IsReadOnly := (Raw.Flags and DiskFlagReadOnly) <> 0;
  Information.CanDiscard := (Raw.Flags and DiskFlagDiscard) <> 0;
  Information.IsInUse := (Raw.Flags and DiskFlagInUse) <> 0;
  if (Raw.Flags and DiskFlagPartitionGuid) <> 0 then
    Information.PartitionGuid := FirmwareGuidToText(TFirmwareGuid(Raw.PartitionGuid));
  Information.IsLiveMedium := (Raw.Flags and DiskFlagLiveMedium) <> 0;
end;

function DescribeHandle(Handle: Int64; out Information: TDiskInformation): LongInt;
var
  Raw: TAbiDiskInformation;
begin
  Raw := Default(TAbiDiskInformation);
  Result := ErrorCodeOf(KernelControlHandleWithData(Handle, ControlDiskGetInformation, @Raw, SizeOf(Raw),
    ControlDataOut));
  if Result = ErrorNone then
    ConvertInformation(Raw, Information)
  else
    Information := Default(TDiskInformation);
end;

function GetDiskInformation(const Name: string; out Information: TDiskInformation): LongInt;
var
  Handle: Int64;
begin
  Information := Default(TDiskInformation);
  Handle := KernelOpen(PChar(DiskPath(Name)), 0);
  if Handle < 0 then
    Exit(ErrorCodeOf(Handle));
  Result := DescribeHandle(Handle, Information);
  KernelClose(Handle);
end;

{ The numbers of "diskN" and "diskNpM" (M 0 for a disk); False for any
  other name. }
function ParseDiskName(const Name: string; out DiskNumber, PartitionNumber: LongWord): Boolean;
var
  Separator: Integer;
  DiskText: string;
  PartitionText: string;
begin
  DiskNumber := 0;
  PartitionNumber := 0;
  if Copy(Name, 1, 4) <> 'disk' then
    Exit(False);
  Separator := Pos('p', Copy(Name, 5, MaxInt));
  if Separator = 0 then
  begin
    DiskText := Copy(Name, 5, MaxInt);
    PartitionText := '';
  end
  else
  begin
    DiskText := Copy(Name, 5, Separator - 1);
    PartitionText := Copy(Name, 5 + Separator, MaxInt);
  end;
  Result := (DiskText <> '') and TryStrToDWord(DiskText, DiskNumber) and
    ((Separator = 0) or ((PartitionText <> '') and TryStrToDWord(PartitionText, PartitionNumber)));
end;

function ComesBefore(const Left, Right: TDiskInformation): Boolean;
var
  LeftDisk, LeftPartition, RightDisk, RightPartition: LongWord;
begin
  ParseDiskName(Left.Name, LeftDisk, LeftPartition);
  ParseDiskName(Right.Name, RightDisk, RightPartition);
  if LeftDisk <> RightDisk then
    Exit(LeftDisk < RightDisk);
  Result := LeftPartition < RightPartition;
end;

procedure SortDisks(var Disks: TDiskInformationArray);
var
  Index, Earlier: Integer;
  Moving: TDiskInformation;
begin
  for Index := 1 to High(Disks) do
  begin
    Moving := Disks[Index];
    Earlier := Index - 1;
    while (Earlier >= 0) and ComesBefore(Moving, Disks[Earlier]) do
    begin
      Disks[Earlier + 1] := Disks[Earlier];
      Dec(Earlier);
    end;
    Disks[Earlier + 1] := Moving;
  end;
end;

function ListDisks(out Disks: TDiskInformationArray; WholeDisksOnly: Boolean): LongInt;
var
  Directory: Int64;
  Entry: TAbiDirectoryEntry;
  Information: TDiskInformation;
  DiskNumber, PartitionNumber: LongWord;
  EntryName: string;
begin
  Disks := nil;
  Directory := KernelOpen(PChar(DevicePrefix), OpenRead);
  if Directory < 0 then
    Exit(ErrorCodeOf(Directory));
  while KernelReadDirectory(Directory, Entry) > 0 do
  begin
    EntryName := StrPas(@Entry.Name[0]);
    if (Entry.Kind <> KindBlockDevice) or not ParseDiskName(EntryName, DiskNumber, PartitionNumber) then
      Continue;
    if WholeDisksOnly and (PartitionNumber <> 0) then
      Continue;
    if GetDiskInformation(EntryName, Information) <> ErrorNone then
      Continue;
    SetLength(Disks, Length(Disks) + 1);
    Disks[High(Disks)] := Information;
  end;
  KernelClose(Directory);
  SortDisks(Disks);
  Result := ErrorNone;
end;

function ListPartitionsOf(const DiskName: string; out Partitions: TDiskInformationArray): LongInt;
var
  Everything: TDiskInformationArray;
  Index: Integer;
begin
  Partitions := nil;
  Result := ListDisks(Everything, False);
  if Result <> ErrorNone then
    Exit;
  for Index := 0 to High(Everything) do
    if Everything[Index].IsPartition and (Everything[Index].ParentName = DiskName) then
    begin
      SetLength(Partitions, Length(Partitions) + 1);
      Partitions[High(Partitions)] := Everything[Index];
    end;
end;

constructor TDisk.Create;
begin
  inherited Create;
  FHandle := -1;
end;

destructor TDisk.Destroy;
begin
  Close;
  inherited Destroy;
end;

function FindPartitionByGuid(const GuidText: string; out Information: TDiskInformation): Boolean;
var
  Disks: TDiskInformationArray;
  Index: Integer;
begin
  Information := Default(TDiskInformation);
  if (GuidText = '') or (ListDisks(Disks) <> ErrorNone) then
    Exit(False);
  for Index := 0 to High(Disks) do
    if (Disks[Index].PartitionGuid <> '') and SameText(Disks[Index].PartitionGuid, GuidText) then
    begin
      Information := Disks[Index];
      Exit(True);
    end;
  Result := False;
end;

function TDisk.GetIsOpen: Boolean;
begin
  Result := FHandle >= 0;
end;

function TDisk.Open(const DeviceName: string; Writable: Boolean): LongInt;
var
  Flags: LongWord;
  NewHandle: Int64;
begin
  Close;
  Flags := OpenRead;
  if Writable then
    Flags := Flags or OpenWrite;
  NewHandle := KernelOpen(PChar(DiskPath(DeviceName)), Flags);
  if NewHandle < 0 then
    Exit(ErrorCodeOf(NewHandle));
  Result := DescribeHandle(NewHandle, FInformation);
  if Result <> ErrorNone then
  begin
    { Not a disk (another device opened by its path). }
    KernelClose(NewHandle);
    Exit;
  end;
  FHandle := NewHandle;
  FIsWritable := Writable;
end;

procedure TDisk.Close;
begin
  if FHandle >= 0 then
    KernelClose(FHandle);
  FHandle := -1;
  FIsWritable := False;
end;

function TDisk.ReadAt(Offset: QWord; var Buffer; Count: QWord): LongInt;
var
  Done: QWord;
  Moved: Int64;
begin
  if FHandle < 0 then
    Exit(ErrorBadHandle);
  Done := 0;
  while Done < Count do
  begin
    Moved := ReadFileAt(FHandle, PByte(@Buffer) + Done, Count - Done, Offset + Done);
    if Moved < 0 then
      Exit(ErrorCodeOf(Moved));
    if Moved = 0 then
      Exit(ErrorIo);
    Done := Done + QWord(Moved);
  end;
  Result := ErrorNone;
end;

function TDisk.WriteAt(Offset: QWord; const Buffer; Count: QWord): LongInt;
var
  Done: QWord;
  Moved: Int64;
begin
  if FHandle < 0 then
    Exit(ErrorBadHandle);
  Done := 0;
  while Done < Count do
  begin
    Moved := WriteFileAt(FHandle, PByte(@Buffer) + Done, Count - Done, Offset + Done);
    if Moved < 0 then
      Exit(ErrorCodeOf(Moved));
    if Moved = 0 then
      Exit(ErrorIo);
    Done := Done + QWord(Moved);
  end;
  Result := ErrorNone;
end;

function TDisk.Flush: LongInt;
begin
  if FHandle < 0 then
    Exit(ErrorBadHandle);
  Result := SyncFile(FHandle);
end;

function TDisk.Refresh: LongInt;
begin
  if FHandle < 0 then
    Exit(ErrorBadHandle);
  Result := DescribeHandle(FHandle, FInformation);
end;

function TDisk.RescanPartitions(out Found: Integer): LongInt;
var
  Value: Int64;
begin
  Found := 0;
  if FHandle < 0 then
    Exit(ErrorBadHandle);
  Value := KernelControlHandle(FHandle, ControlDiskRescanPartitions, 0);
  if Value < 0 then
    Exit(ErrorCodeOf(Value));
  Found := Integer(Value);
  Result := Refresh;
end;

end.
