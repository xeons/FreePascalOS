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
  Which parts of a disk mounted volumes use.

  A program writing a disk or partition device around the file systems
  (Drivers.DiskDevices), and a rescan of a disk's partition table
  (Io.PartitionRescan), must keep off what a mounted volume holds: the
  file system would not know of the change. A volume lives on a whole
  disk (one without partitions) or on a partition; these say whether a
  range of blocks of a device overlaps one.
}
unit Io.DiskUse;

{$mode objfpc}

interface

uses
  Io.BlockDevice;

{ True if BlockCount blocks from FirstBlock of Device overlap a mounted
  volume: one on Device itself, on its disk (for a partition), or on a
  partition whose blocks the range covers (on a disk, or on a partition
  overlapping it). }
function RangeTouchesMountedVolume(Device: PBlockDevice; FirstBlock, BlockCount: QWord): Boolean;
{ True if any mounted volume lives on Device, its disk or one of the
  disk's partitions. }
function DiskHoldsMountedVolume(Device: PBlockDevice): Boolean;

implementation

uses
  FileSystem.Types,
  FileSystem.Volumes;

{ The whole disk of Device and where Device starts on it. }
procedure LocateOnDisk(Device: PBlockDevice; out Disk: PBlockDevice; out Start: QWord);
begin
  Disk := Device;
  Start := 0;
  while Disk^.Parent <> nil do
  begin
    Start := Start + Disk^.FirstBlockOnParent;
    Disk := Disk^.Parent;
  end;
end;

function RangesOverlap(FirstStart, FirstCount, SecondStart, SecondCount: QWord): Boolean;
begin
  Result := (FirstCount > 0) and (SecondCount > 0) and (FirstStart < SecondStart + SecondCount) and
    (SecondStart < FirstStart + FirstCount);
end;

function RangeTouchesMountedVolume(Device: PBlockDevice; FirstBlock, BlockCount: QWord): Boolean;
var
  Disk: PBlockDevice;
  Start: QWord;
  VolumeDisk: PBlockDevice;
  VolumeStart: QWord;
  Index: Integer;
  Volume: PVolume;
begin
  LocateOnDisk(Device, Disk, Start);
  for Index := 0 to VolumeCount - 1 do
  begin
    Volume := VolumeAt(Index);
    if (Volume = nil) or (Volume^.Device = nil) then
      Continue;
    LocateOnDisk(Volume^.Device, VolumeDisk, VolumeStart);
    if VolumeDisk <> Disk then
      Continue;
    { The volume on the whole disk, or on the device written. }
    if (Volume^.Device = Disk) or (Volume^.Device = Device) then
      Exit(True);
    if RangesOverlap(Start + FirstBlock, BlockCount, VolumeStart, Volume^.Device^.BlockCount) then
      Exit(True);
  end;
  Result := False;
end;

function DiskHoldsMountedVolume(Device: PBlockDevice): Boolean;
var
  Disk: PBlockDevice;
  Start: QWord;
begin
  LocateOnDisk(Device, Disk, Start);
  Result := RangeTouchesMountedVolume(Disk, 0, Disk^.BlockCount);
end;

end.
