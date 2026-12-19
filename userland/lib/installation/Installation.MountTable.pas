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
  The new system's /etc/fstab (Sys.MountTable): the running system's
  lines (tmpfs on /tmp and /dev/shm) and a line for each extra volume
  of the plan, named by its partition's unique GUID (PARTUUID=, which
  Sys.MountAll looks up among the disks' GPT partitions): labels and
  disk numbers change when another disk is plugged in, the GUID does
  not. Its folder is made on the new system volume.

  The system volume itself needs no line: the kernel takes it as "/"
  (rootpartition= on the boot volume), and the EFI system partition is
  mounted under /volumes like every volume, where the options' editor
  (Util.BootOptions) finds it. A comment names both.
}
unit Installation.MountTable;

{$mode objfpc}
{$H+}

interface

uses
  Installation.DiskPreparation,
  Installation.Progress;

{ The lines added for Prepared (comments and mounts). }
function MountTableLines(constref Prepared: TPreparedDisk): string;
function WriteMountTable(constref Prepared: TPreparedDisk; const TargetRoot: string;
  Reporter: TInstallationReporter): Boolean;

implementation

uses
  SysUtils,
  Sys.MountTable,
  Installation.Files;

function MountTableLines(constref Prepared: TPreparedDisk): string;
var
  Index: Integer;
  Options: string;
begin
  Result := #10'# Made by the installer. The system volume is PARTUUID=' + Prepared.System.UniqueGuid +
    ' (the kernel'#10'# option rootpartition= on the boot volume), the EFI system partition PARTUUID=' +
    Prepared.Esp.UniqueGuid + #10'# (mounted under /volumes).'#10;
  for Index := 0 to High(Prepared.Mounts) do
  begin
    Options := Prepared.Mounts[Index].Options;
    if Options = '' then
      Options := 'defaults';
    Result := Result + Format('PARTUUID=%s  %s  auto  %s  0 2'#10, [Prepared.Mounts[Index].Partition.UniqueGuid,
      Prepared.Mounts[Index].Folder, Options]);
  end;
end;

function WriteMountTable(constref Prepared: TPreparedDisk; const TargetRoot: string;
  Reporter: TInstallationReporter): Boolean;
var
  Problem: string;
  Index: Integer;
begin
  Result := False;
  if not AppendTextFile(TargetRoot + MountTablePath, MountTableLines(Prepared), Problem) then
  begin
    Reporter.Fail('cannot write ' + MountTablePath + ': ' + Problem);
    Exit;
  end;
  for Index := 0 to High(Prepared.Mounts) do
  begin
    if not MakeFolders(TargetRoot + Prepared.Mounts[Index].Folder) then
    begin
      Reporter.Fail('cannot make the folder ' + Prepared.Mounts[Index].Folder);
      Exit;
    end;
    Reporter.LogFormat('%s (%s) mounted at %s', [Prepared.Mounts[Index].Partition.DeviceName,
      Prepared.Mounts[Index].Partition.UniqueGuid, Prepared.Mounts[Index].Folder]);
  end;
  Reporter.Log(MountTablePath + ' written');
  Result := True;
end;

end.
