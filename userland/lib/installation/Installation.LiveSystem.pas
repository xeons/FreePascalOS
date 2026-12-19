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
  The system the installer runs from: its system volume (the files
  copied), its boot volume (the EFI system partition with the loader
  and the kernel, whose files go onto the new one) and the disks they
  are on, which are never installed to.

  The boot volume is the volume with FreePascalOS/kernel.elf and the
  loader in EFI/BOOT, preferring one on the system volume's disk (as
  Util.BootOptions finds it, but read-only ones too: a live medium's
  may be).

  On the installer image (docs/architecture/installer-image.md) the
  live system keeps what it installs under /var/cache/installer: the
  EFI system partition's files (esp, taken as the boot files then), an
  offline package repository (packages), and the files the image
  replaced for its live session as the installed system has them
  (system). /etc/live-image names the image's version.
}
unit Installation.LiveSystem;

{$mode objfpc}
{$H+}

interface

const
  BootFolderName = 'FreePascalOS';
  KernelFileName = 'kernel.elf';
  LoaderFolder = 'EFI/BOOT';
{$ifdef CPUAARCH64}
  LoaderFileName = 'BOOTAA64.EFI';
{$else}
  LoaderFileName = 'BOOTX64.EFI';
{$endif}
  InstallerCacheFolder = '/var/cache/installer';
  InstallerEspFolder = InstallerCacheFolder + '/esp';
  InstallerPackagesFolder = InstallerCacheFolder + '/packages';
  InstallerSystemFilesFolder = InstallerCacheFolder + '/system';
  LiveImageMarker = '/etc/live-image';

type
  TLiveSystem = record
    { Volume names ("disk1p1") and their folders ("/volumes/disk1p1"). }
    SystemVolume: string;
    BootVolume: string;
    BootFolder: string;
    { The disks they are on ("disk1"; the volume's own name when it is
      a whole disk). }
    SystemDisk: string;
    BootDisk: string;
    { Running from the installer image (LiveImageMarker). }
    IsInstallerImage: Boolean;
  end;

procedure FindLiveSystem(out Live: TLiveSystem);
{ The disk a partition or volume is on: "disk2" for "disk2p1". }
function DiskOfDevice(const DeviceName: string): string;
{ True for a disk the running system needs, and for the live medium
  (Sys.Disks IsLiveMedium): never installed to. }
function IsLiveSystemDisk(constref Live: TLiveSystem; const DiskName: string): Boolean;

implementation

uses
  SysUtils,
  Sys.Disks,
  Sys.Volumes;

function DiskOfDevice(const DeviceName: string): string;
var
  Information: TDiskInformation;
  Position: Integer;
begin
  if (GetDiskInformation(DeviceName, Information) = 0) and Information.IsPartition and
     (Information.ParentName <> '') then
    Exit(Information.ParentName);
  { Not a disk of ours to open (not root): by its name. }
  Result := DeviceName;
  Position := Length(Result);
  while (Position > 0) and (Result[Position] in ['0'..'9']) do
    Dec(Position);
  if (Position > 1) and (Position < Length(Result)) and (Result[Position] = 'p') and
     (Result[Position - 1] in ['0'..'9']) then
    Result := Copy(Result, 1, Position - 1);
end;

function HoldsBootFiles(const Folder: string): Boolean;
begin
  Result := FileExists(Folder + '/' + BootFolderName + '/' + KernelFileName) and
    FileExists(Folder + '/' + LoaderFolder + '/' + LoaderFileName);
end;

procedure FindLiveSystem(out Live: TLiveSystem);
var
  Index: Integer;
  Description: TVolumeDescription;
  Name, Folder: string;
begin
  Live := Default(TLiveSystem);
  Index := 0;
  while GetVolumeDescription(Index, Description) do
  begin
    if Description.IsSystemVolume then
    begin
      Live.SystemVolume := PChar(@Description.Name[0]);
      Live.SystemDisk := DiskOfDevice(Live.SystemVolume);
    end;
    Inc(Index);
  end;
  Index := 0;
  while GetVolumeDescription(Index, Description) do
  begin
    Name := PChar(@Description.Name[0]);
    Folder := VolumesFolder + '/' + Name;
    if HoldsBootFiles(Folder) and ((Live.BootVolume = '') or (DiskOfDevice(Name) = Live.SystemDisk)) then
    begin
      Live.BootVolume := Name;
      Live.BootFolder := Folder;
      Live.BootDisk := DiskOfDevice(Name);
    end;
    Inc(Index);
  end;
  Live.IsInstallerImage := FileExists(LiveImageMarker);
  { The image keeps the boot files of the system it installs. }
  if Live.IsInstallerImage and HoldsBootFiles(InstallerEspFolder) then
    Live.BootFolder := InstallerEspFolder;
end;

function IsLiveSystemDisk(constref Live: TLiveSystem; const DiskName: string): Boolean;
var
  Information: TDiskInformation;
begin
  Result := (DiskName <> '') and ((DiskName = Live.SystemDisk) or (DiskName = Live.BootDisk));
  { The live medium (kernel option live), whatever is mounted from it. }
  if not Result and (DiskName <> '') and (GetDiskInformation(DiskName, Information) = 0) then
    Result := Information.IsLiveMedium;
end;

end.
