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
  How far a volume could shrink or grow, for partitioning: read from
  the volume's own records (ext4, FAT12/16/32, exFAT), without changing
  anything.

  Two lower bounds are given. MinimumBytes is what the used space needs:
  shrinking that far moves data (and on ext4 inodes) out of the part
  that goes. MinimumInPlaceBytes keeps every used block where it is:
  only free space at the end is cut off. Likewise MaximumInPlaceBytes
  is as far as the volume grows without moving anything: the FAT (or
  ext4's group descriptor blocks) already has room to describe that
  much; MaximumBytes is the format's own limit, reached by making that
  room first.

  Formatting.Ext4Bounds and Formatting.FatBounds say how each format
  is measured; what the target holds is told by libpartitions'
  Partitions.FileSystems. Changing a volume's size is not done here yet (TODO.md,
  installer).
}
unit Formatting.Resizing;

{$mode objfpc}{$H+}
{$pointermath on}

interface

uses
  Formatting.Targets,
  Formatting.Options,
  Formatting.Bounds;

{ The bounds of the volume on Target; raises EFormatError when it is
  none of the formats above (or its records do not add up). }
function GetResizeBounds(Target: TBlockTarget): TResizeBounds;

implementation

uses
  SysUtils,
  Partitions.FileSystems,
  Formatting.SectorTargets,
  Formatting.Ext4Bounds,
  Formatting.FatBounds;

const
  Ext4SuperblockOffset = 1024;

function GetResizeBounds(Target: TBlockTarget): TResizeBounds;
var
  Sector: array[0..511] of Byte;
  Superblock: array[0..1023] of Byte;
  Device: TTargetSectorDevice;
  Found: Partitions.FileSystems.TFileSystemKind;
begin
  if Target.SizeInBytes < 4096 then
    raise EFormatError.Create(Target.Name + ': too small to hold a volume');
  Device := TTargetSectorDevice.Create(Target);
  try
    Found := ProbeFileSystem(Device, 0, Device.SectorCount);
  finally
    Device.Free;
  end;
  case Found of
    Partitions.FileSystems.FileSystemExt2, Partitions.FileSystems.FileSystemExt3,
    Partitions.FileSystems.FileSystemExt4:
      begin
        Target.ReadAt(Ext4SuperblockOffset, @Superblock[0], SizeOf(Superblock));
        Result := GetExt4Bounds(Target, @Superblock[0]);
      end;
    Partitions.FileSystems.FileSystemFat12, Partitions.FileSystems.FileSystemFat16,
    Partitions.FileSystems.FileSystemFat32:
      begin
        Target.ReadAt(0, @Sector[0], SizeOf(Sector));
        Result := GetFatBounds(Target, @Sector[0]);
      end;
    Partitions.FileSystems.FileSystemExFat:
      begin
        Target.ReadAt(0, @Sector[0], SizeOf(Sector));
        Result := GetExFatBounds(Target, @Sector[0]);
      end;
    Partitions.FileSystems.FileSystemNone:
      raise EFormatError.Create(Target.Name + ': no file system found');
  else
    raise EFormatError.CreateFmt('%s: %s volumes are not measured (only ext4, FAT and exFAT)',
      [Target.Name, FileSystemName(Found)]);
  end;
end;

end.
