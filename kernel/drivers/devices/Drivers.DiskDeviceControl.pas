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
  The control requests of disk and partition devices (Abi.Disks.inc):
  what a device is (ControlDiskGetInformation) and reading a disk's
  partition table again (ControlDiskRescanPartitions, Io.PartitionRescan).
}
unit Drivers.DiskDeviceControl;

{$mode objfpc}

interface

uses
  Io.Manager;

function ControlDiskDevice(Device: PDeviceObject; var Request: TIoRequest): LongInt;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Abi.SystemCalls,
  Io.BlockDevice,
  Io.DiskUse,
  Io.LiveMedium,
  Io.PartitionRescan,
  Drivers.DiskDevices;

function DescribeDisk(Disk: PBlockDevice; var Request: TIoRequest): LongInt;
var
  Information: PAbiDiskInformation;
begin
  if (Request.Buffer = nil) or (Request.Length <> SizeOf(TAbiDiskInformation)) then
    Exit(ErrorInvalidArgument);
  Information := PAbiDiskInformation(Request.Buffer);
  FillMemory(Information, SizeOf(TAbiDiskInformation), 0);
  CopyText(@Information^.Name[0], @Disk^.Name[0], SizeOf(Information^.Name));
  CopyText(@Information^.Model[0], @Disk^.Model[0], SizeOf(Information^.Model));
  Information^.SectorSize := Disk^.BlockSize;
  Information^.SectorCount := Disk^.BlockCount;
  if Disk^.Parent <> nil then
  begin
    CopyText(@Information^.ParentName[0], @Disk^.Parent^.Name[0], SizeOf(Information^.ParentName));
    Information^.FirstSectorOnDisk := Disk^.FirstBlockOnParent;
    Information^.PartitionNumber := Disk^.PartitionNumber;
    Information^.Flags := Information^.Flags or DiskFlagPartition;
    if Disk^.HasPartitionGuid then
    begin
      CopyMemory(@Information^.PartitionGuid[0], @Disk^.PartitionGuid[0], SizeOf(Information^.PartitionGuid));
      Information^.Flags := Information^.Flags or DiskFlagPartitionGuid;
    end;
  end;
  if BlockDeviceIsRemovable(Disk) then
    Information^.Flags := Information^.Flags or DiskFlagRemovable;
  if BlockDeviceIsReadOnly(Disk) then
    Information^.Flags := Information^.Flags or DiskFlagReadOnly;
  if BlockDeviceSupportsDiscard(Disk) then
    Information^.Flags := Information^.Flags or DiskFlagDiscard;
  if RangeTouchesMountedVolume(Disk, 0, Disk^.BlockCount) then
    Information^.Flags := Information^.Flags or DiskFlagInUse;
  if BlockDeviceIsLiveMedium(Disk) then
    Information^.Flags := Information^.Flags or DiskFlagLiveMedium;
  Request.Information := 0;
  Result := ErrorNone;
end;

function RescanDisk(Disk: PBlockDevice; var Request: TIoRequest): LongInt;
var
  Found: Int64;
begin
  if (Request.OpenFile = nil) or ((Request.OpenFile^.OpenFlags and OpenWrite) = 0) then
    Exit(ErrorAccessDenied);
  Found := RescanDiskPartitions(Disk);
  if Found < 0 then
    Exit(LongInt(-Found));
  Request.Information := Found;
  Result := ErrorNone;
end;

function ControlDiskDevice(Device: PDeviceObject; var Request: TIoRequest): LongInt;
begin
  case Request.ControlCode of
    ControlDiskGetInformation: Result := DescribeDisk(BlockDeviceOf(Device), Request);
    ControlDiskRescanPartitions: Result := RescanDisk(BlockDeviceOf(Device), Request);
  else
    Result := ErrorUnsupported;
  end;
end;

end.
