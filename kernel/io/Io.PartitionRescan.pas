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
  Reading a disk's partition table again (ControlDiskRescanPartitions).

  After a program wrote a new partition table to a whole disk, the
  kernel still has the partitions it found before. A rescan drops them
  and reads the table again (Io.Partitions), so the partitions it holds
  now become block devices diskNpM, appear in /dev, and have their
  volumes mounted under /volumes as a disk plugged in has
  (MountVolumesOfDisk).

  Only a disk nothing uses may be rescanned: ErrorBusy while a volume on
  it or one of its partitions is mounted, or a partition device is open.
  The partitions are marked removed before the second look at the
  volumes, so a mount racing the rescan fails reading its device rather
  than mounting a partition that is about to go. A dropped partition
  leaves the block cache, /dev, \Storage and the list of block devices;
  its object stays allocated (marked removed), as an unplugged disk's
  does, since something may still hold its address.

  Rescans run one at a time.
}
unit Io.PartitionRescan;

{$mode objfpc}

interface

uses
  Io.BlockDevice;

procedure InitializePartitionRescan;
{ The number of partitions found, or minus an Abi error code. }
function RescanDiskPartitions(Disk: PBlockDevice): Int64;

implementation

uses
  Abi.SystemCalls,
  Kernel.Mutex,
  Objects.Namespace,
  Io.Partitions,
  Io.BlockCache,
  Io.DiskUse,
  Drivers.DiskDevices,
  FileSystem.Volumes,
  Debug.Output;

var
  RescanLock: TMutex;

procedure InitializePartitionRescan;
begin
  InitializeMutex(RescanLock);
end;

type
  TPartitionList = record
    Devices: array[0..MaximumBlockDevices - 1] of PBlockDevice;
    Count: Integer;
  end;

procedure CollectPartitions(Disk: PBlockDevice; out Partitions: TPartitionList);
var
  Index: Integer;
  Device: PBlockDevice;
begin
  Partitions.Count := 0;
  for Index := 0 to BlockDeviceCount - 1 do
  begin
    Device := BlockDeviceAt(Index);
    if (Device <> nil) and (Device^.Parent = Disk) and (Partitions.Count < MaximumBlockDevices) then
    begin
      Partitions.Devices[Partitions.Count] := Device;
      Inc(Partitions.Count);
    end;
  end;
end;

function AnyPartitionIsOpen(const Partitions: TPartitionList): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to Partitions.Count - 1 do
    if DiskDeviceIsOpen(Partitions.Devices[Index]) then
      Exit(True);
  Result := False;
end;

procedure MarkPartitionsRemoved(const Partitions: TPartitionList; Removed: Boolean);
var
  Index: Integer;
begin
  for Index := 0 to Partitions.Count - 1 do
    Partitions.Devices[Index]^.IsRemoved := Removed;
end;

procedure DropPartitions(const Partitions: TPartitionList);
var
  Index: Integer;
  Partition: PBlockDevice;
begin
  for Index := 0 to Partitions.Count - 1 do
  begin
    Partition := Partitions.Devices[Index];
    InvalidateCachedDevice(Partition);
    UnlistDiskDevice(Partition);
    DetachObjectName(Partition);
    UnlistBlockDevice(Partition);
  end;
end;

procedure ReportRescan(Disk: PBlockDevice; Dropped, Found: Integer);
begin
  DebugBeginMessage;
  DebugWriteTag('block');
  DebugWrite(@Disk^.Name[0]);
  DebugWrite(': partition table read again: ');
  DebugWriteDecimal(Dropped);
  DebugWrite(' partitions dropped, ');
  DebugWriteDecimal(Found);
  DebugWriteLine(' found');
  DebugEndMessage;
end;

function RescanLocked(Disk: PBlockDevice): Int64;
var
  Partitions: TPartitionList;
  Found: Integer;
begin
  CollectPartitions(Disk, Partitions);
  if DiskHoldsMountedVolume(Disk) or AnyPartitionIsOpen(Partitions) then
    Exit(-Int64(ErrorBusy));
  MarkPartitionsRemoved(Partitions, True);
  if DiskHoldsMountedVolume(Disk) then
  begin
    MarkPartitionsRemoved(Partitions, False);
    Exit(-Int64(ErrorBusy));
  end;
  DropPartitions(Partitions);
  { The disk's own lines may hold the old table. }
  InvalidateCachedDevice(Disk);
  Found := ScanPartitions(Disk);
  CreatePartitionDevicesOf(Disk);
  ReportRescan(Disk, Partitions.Count, Found);
  MountVolumesOfDisk(Disk);
  Result := Found;
end;

function RescanDiskPartitions(Disk: PBlockDevice): Int64;
begin
  if BlockDeviceIsPartition(Disk) then
    Exit(-Int64(ErrorInvalidArgument));
  if BlockDeviceIsRemoved(Disk) then
    Exit(-Int64(ErrorNoDevice));
  AcquireMutex(RescanLock);
  Result := RescanLocked(Disk);
  ReleaseMutex(RescanLock);
end;

end.
