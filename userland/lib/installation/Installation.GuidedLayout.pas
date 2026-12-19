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
  Guided partitioning ("erase the disk") as the changes manual
  partitioning would make: a new GPT, partition 1 the EFI system
  partition (FAT32, FPOSBOOT, DefaultEspBytes) from 1 MiB, partition 2
  the system (ext4, FPOSROOT) over the rest, as the shipped disks are
  laid out (scripts/make-usb-image.sh). libpartitions aligns both to
  1 MiB and keeps the last sectors for the backup GPT. The system
  partition's GPT type is the generic Linux file system one, as on the
  shipped disks (the kernel goes by its own option and the label, not
  by the type).
}
unit Installation.GuidedLayout;

{$mode objfpc}
{$H+}

interface

uses
  Installation.Plan;

const
  { The least disk guided partitioning takes: the EFI system partition
    and a system partition that holds a little more than the files. }
  GuidedSystemMarginBytes = QWord(256) * 1024 * 1024;

{ Turns a guided plan into its manual form (a manual plan is left as it
  is): NewTable, the two creations, their formats, EspNumber and
  SystemNumber. }
procedure ExpandGuidedPlan(var Disk: TDiskPlan);

implementation

procedure ExpandGuidedPlan(var Disk: TDiskPlan);
var
  Change: TPartitionChange;
begin
  if Disk.Mode <> DiskSetupGuided then
    Exit;
  Disk.NewTable := True;
  Disk.Changes := nil;
  Disk.Formats := nil;
  Disk.MountPoints := nil;

  Change := Default(TPartitionChange);
  Change.Kind := ChangeCreate;
  Change.Number := 1;
  Change.SizeInBytes := Disk.EspBytes;
  Change.TypeName := 'efi';
  Change.Name := EspPartitionName;
  AddPartitionChange(Disk, Change);

  Change.Number := 2;
  Change.SizeInBytes := Disk.SystemBytes;
  Change.TypeName := 'linux';
  Change.Name := SystemPartitionName;
  AddPartitionChange(Disk, Change);

  AddPartitionFormat(Disk, 1, FormatFat32, EspVolumeLabel);
  AddPartitionFormat(Disk, 2, FormatExt4, SystemVolumeLabel);
  Disk.EspNumber := 1;
  Disk.SystemNumber := 2;
end;

end.
