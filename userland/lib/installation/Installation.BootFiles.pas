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
  The new EFI system partition's files: the loader and the kernel from
  the running system's boot volume, and an options.txt of the new
  system's own.

    \EFI\BOOT\BOOTX64.EFI          the loader where firmware looks on
                                   any disk (removable media path): the
                                   machine starts even without the boot
                                   entry, or with no firmware variables
    \EFI\FreePascalOS\BOOTX64.EFI  the loader the boot entry names
    \FreePascalOS\kernel.elf       the kernel (and the rest of the
                                   folder, but the live medium's
                                   options.txt, menu.txt and reports)
    \FreePascalOS\boot\            the boot set: the storage, USB and
                                   PS/2 modules the loader reads with
                                   the kernel (docs/architecture/
                                   boot-set.md), copied with the
                                   folder; boot-set is then written
                                   for this machine from the devices
                                   it has (Devices.BootSets), the
                                   copied one kept as boot-set.generic
    \FreePascalOS\menu.txt         this machine's set at once, the
                                   generic one as the boot menu's
                                   second choice (bootset=generic)
    \FreePascalOS\options.txt      rootpartition=GUID (the new system
                                   volume, so a second system's disk
                                   plugged in is never taken for it),
                                   autologin= and the plan's extra
                                   options (not the live medium's live
                                   and autologin=live; the keyboard is
                                   a setting, Installation.
                                   SystemSettings)

  (BOOTAA64.EFI on AArch64.)
}
unit Installation.BootFiles;

{$mode objfpc}
{$H+}

interface

uses
  Installation.Plan,
  Installation.Progress;

const
  VendorLoaderFolder = 'EFI/FreePascalOS';

{ The kernel options the new system boots with. }
function NewSystemKernelOptions(constref Plan: TInstallationPlan; const SystemPartitionGuid: string): string;
{ Copies the boot files from the folder of the running system's boot
  volume to the new one's (TargetFolder) and writes its options.txt. }
function InstallBootFiles(constref Plan: TInstallationPlan; const SourceFolder, TargetFolder,
  SystemPartitionGuid: string; Reporter: TInstallationReporter): Boolean;

implementation

uses
  SysUtils,
  Devices.ManagerKernel,
  Devices.BootSets,
  Installation.Files,
  Installation.LiveSystem;

const
  DeviceManagerFile = '/dev/devices';

{ This machine's boot set from the devices the live system drives (the
  disk being installed to among them); the generic one stays the boot
  set when that cannot be decided. }
procedure ChooseMachineBootSetFor(const TargetBootFolder: string; Reporter: TInstallationReporter);
var
  Reader: TKernelDeviceManagerReader;
  Update: TBootSetUpdate;
begin
  Reader := TKernelDeviceManagerReader.Create(DeviceManagerFile);
  try
    if UpdateMachineBootSet(TargetBootFolder, 'the installer', Reader, False, Update) then
      Reporter.Log('this machine''s boot set: ' + string.Join(' ', Update.Modules) + '; left out: ' +
        string.Join(' ', Update.LeftOut) + ' (the generic one is boot-set.generic, the boot menu''s second choice)')
    else
      Reporter.Log('the boot set stays the generic one: ' + Update.Problem);
  finally
    Reader.Free;
  end;
end;

const
  LiveOnlyFiles: array[0..2] of string = ('options.txt', 'menu.txt', 'reports');
  OptionsFileName = 'options.txt';

function NewSystemKernelOptions(constref Plan: TInstallationPlan; const SystemPartitionGuid: string): string;
begin
  Result := 'rootpartition=' + SystemPartitionGuid;
  if Plan.User.LogsInAutomatically and (Plan.User.Name <> '') then
    Result := Result + ' autologin=' + Plan.User.Name;
  if Trim(Plan.ExtraKernelOptions) <> '' then
    Result := Result + ' ' + Trim(Plan.ExtraKernelOptions);
end;

function InstallBootFiles(constref Plan: TInstallationPlan; const SourceFolder, TargetFolder,
  SystemPartitionGuid: string; Reporter: TInstallationReporter): Boolean;
var
  Loader, Options, Problem: string;
begin
  Result := False;
  Loader := SourceFolder + '/' + LoaderFolder + '/' + LoaderFileName;
  if not FileExists(Loader) then
  begin
    Reporter.Fail('the running system''s boot volume has no ' + LoaderFolder + '/' + LoaderFileName);
    Exit;
  end;
  if not CopyFileInto(Loader, TargetFolder + '/' + LoaderFolder + '/' + LoaderFileName, Reporter) or
     not CopyFileInto(Loader, TargetFolder + '/' + VendorLoaderFolder + '/' + LoaderFileName, Reporter) then
    Exit;
  Reporter.StepProgress(0.3);
  if not CopyFolderInto(SourceFolder + '/' + BootFolderName, TargetFolder + '/' + BootFolderName, LiveOnlyFiles,
       Reporter) then
    Exit;
  Reporter.StepProgress(0.8);
  ChooseMachineBootSetFor(TargetFolder + '/' + BootFolderName, Reporter);
  Reporter.StepProgress(0.9);
  Options := NewSystemKernelOptions(Plan, SystemPartitionGuid);
  if not WriteTextFile(TargetFolder + '/' + BootFolderName + '/' + OptionsFileName, Options + #10, Problem) then
  begin
    Reporter.Fail('cannot write ' + OptionsFileName + ': ' + Problem);
    Exit;
  end;
  Reporter.Log('boot files copied; options.txt: ' + Options);
  Result := True;
end;

end.
