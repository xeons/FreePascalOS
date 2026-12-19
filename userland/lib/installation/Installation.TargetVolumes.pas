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
  The new system's volumes while it is installed: mkfs leaves new file
  systems unmounted, so the system volume and the EFI system partition
  are mounted by their devices (nowhere but /volumes/NAME, where the
  kernel puts every volume) for the files to go in, and unmounted (all
  written) at the end.
}
unit Installation.TargetVolumes;

{$mode objfpc}
{$H+}

interface

uses
  Installation.Progress;

{ Mounts /dev/DeviceName; Folder is where it is ("/volumes/disk2p2"). }
function MountTargetVolume(const DeviceName: string; Reporter: TInstallationReporter; out Folder: string): Boolean;
{ Writes everything out and unmounts Folder. }
function UnmountTargetVolume(const Folder: string; Reporter: TInstallationReporter): Boolean;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Errors,
  Sys.Files,
  Sys.Mounts,
  Sys.Volumes;

function FolderOfVolume(const Name: string; out Folder: string): Boolean;
var
  Description: TVolumeDescription;
begin
  Result := FindVolumeDescription(PChar(Name), Description);
  if Result then
    Folder := PChar(@Description.MountPoint[0])
  else
    Folder := '';
end;

function MountTargetVolume(const DeviceName: string; Reporter: TInstallationReporter; out Folder: string): Boolean;
var
  Error: LongInt;
begin
  Result := False;
  if not FolderOfVolume(DeviceName, Folder) then
  begin
    Error := MountVolume('/dev/' + DeviceName, '', '', '');
    if Error <> ErrorNone then
    begin
      Reporter.Fail('cannot mount ' + DeviceName + ': ' + string(ErrorMessage(Error)));
      Exit;
    end;
    if not FolderOfVolume(DeviceName, Folder) then
      Folder := VolumesFolder + '/' + DeviceName;
  end;
  Reporter.Log(DeviceName + ' mounted at ' + Folder);
  Result := True;
end;

function UnmountTargetVolume(const Folder: string; Reporter: TInstallationReporter): Boolean;
var
  Error: LongInt;
begin
  SyncFileSystems;
  Error := UnmountVolume(Folder, False);
  Result := Error = ErrorNone;
  if Result then
    Reporter.Log('unmounted ' + Folder)
  else
    Reporter.Log('cannot unmount ' + Folder + ': ' + string(ErrorMessage(Error)));
end;

end.
