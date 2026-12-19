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
    \FreePascalOS\options.txt      rootpartition=GUID (the new system
                                   volume, so a second system's disk
                                   plugged in is never taken for it),
                                   keymap=, autologin= and the plan's
                                   extra options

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
  Classes,
  Abi.SystemCalls,
  Sys.Errors,
  Sys.Files,
  Sys.FileCopies,
  Util.Directories,
  Installation.Files,
  Installation.LiveSystem;

const
  LiveOnlyFiles: array[0..2] of string = ('options.txt', 'menu.txt', 'reports');
  OptionsFileName = 'options.txt';

function NewSystemKernelOptions(constref Plan: TInstallationPlan; const SystemPartitionGuid: string): string;
begin
  Result := 'rootpartition=' + SystemPartitionGuid;
  if Plan.Settings.KeyboardLayout <> '' then
    Result := Result + ' keymap=' + Plan.Settings.KeyboardLayout;
  if Plan.User.LogsInAutomatically and (Plan.User.Name <> '') then
    Result := Result + ' autologin=' + Plan.User.Name;
  if Trim(Plan.ExtraKernelOptions) <> '' then
    Result := Result + ' ' + Trim(Plan.ExtraKernelOptions);
end;

function CopyOneFile(const Source, Target: string; Reporter: TInstallationReporter): Boolean;
var
  Failure: TCopyFailure;
begin
  Result := MakeFolders(ExcludeTrailingPathDelimiter(ExtractFilePath(Target)));
  if Result then
  begin
    Failure := CopyFileData(PChar(Source), PChar(Target), CopyKeepAttributes or CopyReplace, nil, nil);
    Result := Failure.Error = ErrorNone;
    if not Result then
      Reporter.Fail('cannot copy ' + Source + ' to ' + Target + ': ' + string(ErrorMessage(Failure.Error)));
  end
  else
    Reporter.Fail('cannot make the folder for ' + Target);
end;

function IsLiveOnly(const Name: string): Boolean;
var
  Each: string;
begin
  for Each in LiveOnlyFiles do
    if SameText(Each, Name) then
      Exit(True);
  Result := False;
end;

{ Copies the folder Source to Target, files and folders, leaving out
  the live medium's own files at its top when TopLevel. }
function CopyFolder(const Source, Target: string; TopLevel: Boolean; Reporter: TInstallationReporter): Boolean;
var
  Names: TStringList;
  Name: string;
begin
  Result := MakeFolders(Target);
  if not Result then
  begin
    Reporter.Fail('cannot make ' + Target);
    Exit;
  end;
  Names := TStringList.Create;
  try
    if ListDirectory(Source, Names) <> ErrorNone then
    begin
      Reporter.Fail('cannot list ' + Source);
      Exit(False);
    end;
    for Name in Names do
    begin
      if (Name = '.') or (Name = '..') or (TopLevel and IsLiveOnly(Name)) then
        Continue;
      if IsDirectory(PChar(Source + '/' + Name)) then
        Result := CopyFolder(Source + '/' + Name, Target + '/' + Name, False, Reporter)
      else
        Result := CopyOneFile(Source + '/' + Name, Target + '/' + Name, Reporter);
      if not Result then
        Exit;
    end;
  finally
    Names.Free;
  end;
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
  if not CopyOneFile(Loader, TargetFolder + '/' + LoaderFolder + '/' + LoaderFileName, Reporter) or
     not CopyOneFile(Loader, TargetFolder + '/' + VendorLoaderFolder + '/' + LoaderFileName, Reporter) then
    Exit;
  Reporter.StepProgress(0.3);
  if not CopyFolder(SourceFolder + '/' + BootFolderName, TargetFolder + '/' + BootFolderName, True, Reporter) then
    Exit;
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
