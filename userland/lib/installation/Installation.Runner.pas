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
  An installation from beginning to end, the same for every front end:

    1. the plan is checked (a guided one expanded into its changes) and
       the running system found: its files are counted, so the system
       partition is known to be big enough before anything is written;
    2. the disk is partitioned and formatted (Installation.
       DiskPreparation);
    3. the new system volume is mounted and the system copied onto it
       (Installation.SystemCopy), the folders it needs made (and, from
       the installer image, its live session undone: Installation.
       LiveLeftovers);
    4. the new EFI system partition is mounted and given the boot files
       and options (Installation.BootFiles);
    5. /etc/fstab, the settings, the user, the packages, then the boot
       entry;
    6. the log is kept as /var/log/installation.log on the new system,
       and both volumes are unmounted, everything on the disk.

  The reporter hears of every step; the first failure stops the
  installation (the volumes are still unmounted).
}
unit Installation.Runner;

{$mode objfpc}
{$H+}

interface

uses
  Installation.Plan,
  Installation.DiskPreparation,
  Installation.Progress;

const
  InstalledLogPath = '/var/log/installation.log';

type
  TInstallationOutcome = record
    Succeeded: Boolean;
    Prepared: TPreparedDisk;
    { The firmware entry made (-1: none). }
    BootEntryNumber: LongInt;
    KernelOptions: string;
  end;

{ Bytes the system partition needs for Bytes of files: an eighth more
  for the file system's own records and 256 MiB to spare. }
function SystemPartitionBytesFor(Bytes: QWord): QWord;
function RunInstallation(constref GivenPlan: TInstallationPlan; Reporter: TInstallationReporter;
  out Outcome: TInstallationOutcome): Boolean;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Files,
  Installation.Sizes,
  Installation.Files,
  Installation.LiveSystem,
  Installation.GuidedLayout,
  Installation.SystemCopy,
  Installation.LiveLeftovers,
  Installation.TargetVolumes,
  Installation.BootFiles,
  Installation.MountTable,
  Installation.SystemSettings,
  Installation.UserAccount,
  Installation.Packages,
  Installation.BootEntry;

type
  TSkeletonFolder = record
    Path: string;
    Mode: LongWord;
  end;

const
  { Folders the new system needs whatever was mounted on them in the
    running one (make-system-disk.sh makes the same). }
  SkeletonFolders: array[0..7] of TSkeletonFolder = (
    (Path: '/dev'; Mode: $1ED),
    (Path: '/dev/shm'; Mode: $1ED),
    (Path: '/tmp'; Mode: $3FF),
    (Path: '/home'; Mode: $1ED),
    (Path: '/var/log'; Mode: $1ED),
    (Path: '/var/cache/pkg'; Mode: $1ED),
    (Path: '/volumes'; Mode: $1ED),
    (Path: '/etc/settings'; Mode: $1ED));

function SystemPartitionBytesFor(Bytes: QWord): QWord;
begin
  Result := Bytes + Bytes div 8 + QWord(256) * 1024 * 1024;
end;

function MakeSkeleton(const TargetRoot: string; Reporter: TInstallationReporter): Boolean;
var
  Index: Integer;
  Folder: TSkeletonFolder;
begin
  for Index := 0 to High(SkeletonFolders) do
  begin
    Folder := SkeletonFolders[Index];
    if IsDirectory(PChar(TargetRoot + Folder.Path)) then
      Continue;
    if not MakeFolders(TargetRoot + Folder.Path) then
    begin
      Reporter.Fail('cannot make ' + Folder.Path);
      Exit(False);
    end;
    ChangeOwner(PChar(TargetRoot + Folder.Path), 0, 0, False);
    ChangeMode(PChar(TargetRoot + Folder.Path), Folder.Mode);
  end;
  Result := True;
end;

function CheckStart(var Plan: TInstallationPlan; Reporter: TInstallationReporter; out Live: TLiveSystem;
  out RequiredBytes: QWord): Boolean;
var
  Problem: string;
  Copier: TSystemCopier;
  FileBytes: QWord;
begin
  Result := False;
  RequiredBytes := 0;
  ExpandGuidedPlan(Plan.Disk);
  for Problem in PlanProblems(Plan) do
    Reporter.Fail(Problem);
  if Reporter.Failed then
    Exit;
  FindLiveSystem(Live);
  if Live.SystemVolume = '' then
  begin
    Reporter.Fail('the running system has no system volume');
    Exit;
  end;
  if Live.BootFolder = '' then
  begin
    Reporter.Fail('the running system''s boot volume (with the loader and the kernel) is not mounted');
    Exit;
  end;
  Reporter.LogFormat('installing from %s (boot files from %s) to %s, %s partitioning', [Live.SystemVolume,
    Live.BootVolume, Plan.Disk.DiskName, DiskSetupModeName(Plan.Disk.Mode)]);
  Copier := TSystemCopier.Create('', '/', Reporter);
  try
    FileBytes := Copier.CountBytes;
  finally
    Copier.Free;
  end;
  RequiredBytes := SystemPartitionBytesFor(FileBytes);
  Reporter.LogFormat('the system''s files take %s; its partition needs %s', [SizeToText(FileBytes),
    SizeToText(RequiredBytes)]);
  Result := True;
end;

{ Steps 3 to 5, with both new volumes mounted. }
function InstallOntoVolumes(constref Plan: TInstallationPlan; constref Live: TLiveSystem;
  const TargetRoot, BootRoot: string; Reporter: TInstallationReporter; var Outcome: TInstallationOutcome): Boolean;
var
  Copier: TSystemCopier;
begin
  Result := False;
  Reporter.StartStep(StepCopying);
  Copier := TSystemCopier.Create('', TargetRoot, Reporter);
  try
    if not Copier.Run then
      Exit;
  finally
    Copier.Free;
  end;
  if not MakeSkeleton(TargetRoot, Reporter) or not UndoLiveSessionChanges(TargetRoot, Reporter) then
    Exit;

  Reporter.StartStep(StepBootFiles);
  if not InstallBootFiles(Plan, Live.BootFolder, BootRoot, Outcome.Prepared.System.UniqueGuid, Reporter) then
    Exit;
  Outcome.KernelOptions := NewSystemKernelOptions(Plan, Outcome.Prepared.System.UniqueGuid);

  Reporter.StartStep(StepMountTable);
  if not WriteMountTable(Outcome.Prepared, TargetRoot, Reporter) then
    Exit;
  Reporter.StartStep(StepSettings);
  if not WriteSystemSettings(Plan, TargetRoot, Reporter) then
    Exit;
  Reporter.StartStep(StepUser);
  if not CreateUserAccount(Plan, TargetRoot, Reporter) then
    Exit;
  Reporter.StartStep(StepPackages);
  if not InstallPackages(Plan, TargetRoot, Reporter) then
    Exit;
  Reporter.StartStep(StepBootEntry);
  Result := CreateNewSystemBootEntry(Plan, Outcome.Prepared.Esp, Reporter, Outcome.BootEntryNumber);
end;

procedure KeepLog(const TargetRoot: string; Reporter: TInstallationReporter);
begin
  try
    Reporter.Lines.SaveToFile(TargetRoot + InstalledLogPath);
    ChangeMode(PChar(TargetRoot + InstalledLogPath), $180);
  except
    on Error: Exception do
      Reporter.Log('cannot keep the log on the new system: ' + Error.Message);
  end;
end;

function RunInstallation(constref GivenPlan: TInstallationPlan; Reporter: TInstallationReporter;
  out Outcome: TInstallationOutcome): Boolean;
var
  Plan: TInstallationPlan;
  Live: TLiveSystem;
  RequiredBytes: QWord;
  TargetRoot, BootRoot: string;
begin
  Outcome := Default(TInstallationOutcome);
  Outcome.BootEntryNumber := -1;
  Plan := GivenPlan;
  Result := False;
  Reporter.StartStep(StepDisks);
  if not CheckStart(Plan, Reporter, Live, RequiredBytes) then
    Exit;
  if not PrepareDisk(Plan.Disk, RequiredBytes, Reporter, Outcome.Prepared) then
    Exit;
  TargetRoot := '';
  BootRoot := '';
  try
    if not MountTargetVolume(Outcome.Prepared.System.DeviceName, Reporter, TargetRoot) or
       not MountTargetVolume(Outcome.Prepared.Esp.DeviceName, Reporter, BootRoot) then
      Exit;
    Result := InstallOntoVolumes(Plan, Live, TargetRoot, BootRoot, Reporter, Outcome);
    Reporter.StartStep(StepFinishing);
    if Result then
      Reporter.Log('the installation is complete')
    else
      Reporter.Log('the installation did not complete');
    KeepLog(TargetRoot, Reporter);
  finally
    if BootRoot <> '' then
      UnmountTargetVolume(BootRoot, Reporter);
    if TargetRoot <> '' then
      UnmountTargetVolume(TargetRoot, Reporter);
    Reporter.StepProgress(1);
  end;
  Outcome.Succeeded := Result;
end;

end.
