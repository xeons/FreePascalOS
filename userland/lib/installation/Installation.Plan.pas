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
  What an installation is to do, decided before anything is written:
  the plan the graphical installer's pages and the setup command's
  questions (or its answers file, Installation.Answers) fill in, and
  Installation.Runner carries out.

  Disks. Guided: the whole target disk is erased and given a GPT with
  an EFI system partition and an ext4 system partition after it
  (Installation.GuidedLayout). Manual: the disk's table is kept (or a
  new GPT made), partitions are deleted, created and resized in the
  order given, some formatted, and the plan names which is the EFI
  system partition, which the system's and where others are mounted.
  Partitions are named by their number on the target disk, as the
  table numbers them after the changes before them.

  Everything else: the settings the new system starts with, the user
  it is made for, the packages added and the boot entry.
}
unit Installation.Plan;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils;

const
  { What guided partitioning makes, as make-usb-image.sh lays the
    shipped disks out: the EFI system partition at 1 MiB, the system
    after it to the end (less the backup GPT's 1 MiB). }
  DefaultEspBytes = QWord(256) * 1024 * 1024;
  MinimumEspBytes = QWord(64) * 1024 * 1024;
  EspVolumeLabel = 'FPOSBOOT';
  SystemVolumeLabel = 'FPOSROOT';
  EspPartitionName = 'EFI System';
  SystemPartitionName = 'FPOSROOT';
  DefaultBootDescription = 'FreePascalOS';
  DefaultTimeZone = 'UTC';
  NetworkDhcp = 'dhcp';
  NetworkNone = 'none';
  { 0 for a size: the rest of the free space. }
  RestOfDisk = 0;

type
  TDiskSetupMode = (DiskSetupGuided, DiskSetupManual);

  TPartitionChangeKind = (ChangeCreate, ChangeDelete, ChangeResize);

  TPartitionChange = record
    Kind: TPartitionChangeKind;
    { Delete, resize: the partition. Create: the number wanted (0: the
      lowest free one). }
    Number: LongWord;
    { Create, resize: bytes (RestOfDisk: as much as there is). }
    SizeInBytes: QWord;
    { Create: a type libpartitions knows by name (efi, linux, ...). }
    TypeName: string;
    { Create: the GPT name. }
    Name: string;
  end;
  TPartitionChanges = array of TPartitionChange;

  TFormatChoice = (FormatKeep, FormatExt4, FormatFat32, FormatExFat);

  TPartitionFormat = record
    Number: LongWord;
    FileSystem: TFormatChoice;
    VolumeLabel: string;
  end;
  TPartitionFormats = array of TPartitionFormat;

  { An extra volume of the new system: mounted at Folder at every start
    (/etc/fstab). }
  TMountPointChoice = record
    Number: LongWord;
    Folder: string;
    Options: string;
  end;
  TMountPointChoices = array of TMountPointChoice;

  PDiskPlan = ^TDiskPlan;
  TDiskPlan = record
    Mode: TDiskSetupMode;
    { The disk installed to: "disk2". }
    DiskName: string;
    { Guided: the EFI system partition's size. }
    EspBytes: QWord;
    { Guided: the system partition's size (RestOfDisk: the rest). }
    SystemBytes: QWord;
    { Manual: a new, empty GPT first (else the table there is kept). }
    NewTable: Boolean;
    Changes: TPartitionChanges;
    Formats: TPartitionFormats;
    { Manual: the partitions' numbers. }
    EspNumber: LongWord;
    SystemNumber: LongWord;
    MountPoints: TMountPointChoices;
  end;

  TUserPlan = record
    { The login name (Util.AccountChanges.IsValidUserName). }
    Name: string;
    FullName: string;
    Password: string;
    IsAdministrator: Boolean;
    { Logged in without a password at start (the kernel option
      autologin= on the new system's boot volume). }
    LogsInAutomatically: Boolean;
  end;

  TSettingsPlan = record
    { A language tag (en, de, fr-CA). }
    Language: string;
    { A country code (US, DE). }
    Region: string;
    { An IANA zone name (Europe/Berlin). }
    TimeZone: string;
    { The keyboard layouts, the first typed with, the rest switched to
      ("de", "de,us"; Sys.Keyboard.SplitLayoutNames). }
    KeyboardLayout: string;
    HostName: string;
    { NetworkDhcp (every interface, as the system comes) or NetworkNone
      (the first interface left down). }
    Network: string;
  end;

  PInstallationPlan = ^TInstallationPlan;
  TInstallationPlan = record
    Disk: TDiskPlan;
    Settings: TSettingsPlan;
    User: TUserPlan;
    { Root's password; empty: root's password is disabled (the
      administrators administer). }
    RootPassword: string;
    { Package names (or package files) installed into the new system:
      from the live system's package cache when it has them, else from
      the repositories. }
    Packages: array of string;
    MakeBootEntry: Boolean;
    BootDescription: string;
    { More kernel options for the new system's options.txt. }
    ExtraKernelOptions: string;
    { Where the log goes besides the front end ('' for none). }
    LogPath: string;
    { The first-boot setup of the running system (Installation.
      FirstBootSetup): no disk, no copy, no packages, no boot files; the
      settings and the user only. }
    IsFirstBoot: Boolean;
  end;

procedure DefaultInstallationPlan(out Plan: TInstallationPlan);

procedure AddPartitionChange(var Plan: TDiskPlan; constref Change: TPartitionChange);
procedure AddPartitionFormat(var Plan: TDiskPlan; Number: LongWord; FileSystem: TFormatChoice;
  const VolumeLabel: string);
procedure AddMountPoint(var Plan: TDiskPlan; Number: LongWord; const Folder, Options: string);
procedure AddPackage(var Plan: TInstallationPlan; const Name: string);

{ The format asked for partition Number (FormatKeep if none). }
function FormatOfPartition(constref Plan: TDiskPlan; Number: LongWord; out Format: TPartitionFormat): Boolean;

function FormatChoiceName(Choice: TFormatChoice): string;
{ ext4, fat32 (or fat, vfat), exfat, keep. }
function ParseFormatChoice(const Name: string; out Choice: TFormatChoice): Boolean;
function DiskSetupModeName(Mode: TDiskSetupMode): string;

{ The plan's problems in words (nothing missing or contradictory that
  can be told without the disks); empty when there are none. }
function PlanProblems(constref Plan: TInstallationPlan): TStringArray;

{ Letters, digits, - and . (63 at most, not starting with - or .). }
function IsValidHostName(const Name: string): Boolean;

implementation

uses
  Util.AccountChanges,
  Installation.Choices;

procedure DefaultInstallationPlan(out Plan: TInstallationPlan);
begin
  Plan := Default(TInstallationPlan);
  Plan.Disk.Mode := DiskSetupGuided;
  Plan.Disk.EspBytes := DefaultEspBytes;
  Plan.Disk.SystemBytes := RestOfDisk;
  Plan.Settings.Language := 'en';
  Plan.Settings.Region := 'US';
  Plan.Settings.TimeZone := DefaultTimeZone;
  Plan.Settings.KeyboardLayout := 'us';
  Plan.Settings.HostName := 'fpos';
  Plan.Settings.Network := NetworkDhcp;
  Plan.User.IsAdministrator := True;
  Plan.MakeBootEntry := True;
  Plan.BootDescription := DefaultBootDescription;
end;

procedure AddPartitionChange(var Plan: TDiskPlan; constref Change: TPartitionChange);
begin
  SetLength(Plan.Changes, Length(Plan.Changes) + 1);
  Plan.Changes[High(Plan.Changes)] := Change;
end;

procedure AddPartitionFormat(var Plan: TDiskPlan; Number: LongWord; FileSystem: TFormatChoice;
  const VolumeLabel: string);
var
  Index: Integer;
begin
  for Index := 0 to High(Plan.Formats) do
    if Plan.Formats[Index].Number = Number then
    begin
      Plan.Formats[Index].FileSystem := FileSystem;
      Plan.Formats[Index].VolumeLabel := VolumeLabel;
      Exit;
    end;
  SetLength(Plan.Formats, Length(Plan.Formats) + 1);
  Plan.Formats[High(Plan.Formats)].Number := Number;
  Plan.Formats[High(Plan.Formats)].FileSystem := FileSystem;
  Plan.Formats[High(Plan.Formats)].VolumeLabel := VolumeLabel;
end;

procedure AddMountPoint(var Plan: TDiskPlan; Number: LongWord; const Folder, Options: string);
begin
  SetLength(Plan.MountPoints, Length(Plan.MountPoints) + 1);
  Plan.MountPoints[High(Plan.MountPoints)].Number := Number;
  Plan.MountPoints[High(Plan.MountPoints)].Folder := Folder;
  Plan.MountPoints[High(Plan.MountPoints)].Options := Options;
end;

procedure AddPackage(var Plan: TInstallationPlan; const Name: string);
begin
  SetLength(Plan.Packages, Length(Plan.Packages) + 1);
  Plan.Packages[High(Plan.Packages)] := Name;
end;

function FormatOfPartition(constref Plan: TDiskPlan; Number: LongWord; out Format: TPartitionFormat): Boolean;
var
  Index: Integer;
begin
  Format := Default(TPartitionFormat);
  Format.Number := Number;
  for Index := 0 to High(Plan.Formats) do
    if (Plan.Formats[Index].Number = Number) and (Plan.Formats[Index].FileSystem <> FormatKeep) then
    begin
      Format := Plan.Formats[Index];
      Exit(True);
    end;
  Result := False;
end;

function FormatChoiceName(Choice: TFormatChoice): string;
begin
  case Choice of
    FormatExt4: Result := 'ext4';
    FormatFat32: Result := 'fat32';
    FormatExFat: Result := 'exfat';
  else
    Result := 'keep';
  end;
end;

function ParseFormatChoice(const Name: string; out Choice: TFormatChoice): Boolean;
var
  Lowered: string;
begin
  Lowered := LowerCase(Trim(Name));
  Result := True;
  if Lowered = 'ext4' then
    Choice := FormatExt4
  else if (Lowered = 'fat32') or (Lowered = 'fat') or (Lowered = 'vfat') then
    Choice := FormatFat32
  else if Lowered = 'exfat' then
    Choice := FormatExFat
  else if (Lowered = 'keep') or (Lowered = 'none') then
    Choice := FormatKeep
  else
    Result := False;
end;

function DiskSetupModeName(Mode: TDiskSetupMode): string;
begin
  if Mode = DiskSetupGuided then
    Result := 'guided'
  else
    Result := 'manual';
end;

procedure AddProblem(var Problems: TStringArray; const Problem: string);
begin
  SetLength(Problems, Length(Problems) + 1);
  Problems[High(Problems)] := Problem;
end;

function IsValidHostName(const Name: string): Boolean;
var
  Index: Integer;
begin
  if (Length(Name) = 0) or (Length(Name) > 63) or (Name[1] in ['-', '.']) then
    Exit(False);
  for Index := 1 to Length(Name) do
    if not (Name[Index] in ['a'..'z', 'A'..'Z', '0'..'9', '-', '.']) then
      Exit(False);
  Result := True;
end;

function IsValidMountFolder(const Folder: string): Boolean;
begin
  Result := (Length(Folder) > 1) and (Folder[1] = '/') and (Pos('..', Folder) = 0) and
    (Pos(' ', Folder) = 0) and (Folder <> '/volumes') and (Copy(Folder, 1, 9) <> '/volumes/');
end;

procedure CheckDiskPlan(constref Disk: TDiskPlan; var Problems: TStringArray);
var
  Index: Integer;
  Format: TPartitionFormat;
begin
  if Disk.DiskName = '' then
    AddProblem(Problems, 'no disk to install to was chosen');
  if Disk.Mode = DiskSetupGuided then
  begin
    if Disk.EspBytes < MinimumEspBytes then
      AddProblem(Problems, 'the EFI system partition needs at least 64 MiB');
    Exit;
  end;
  if Disk.EspNumber = 0 then
    AddProblem(Problems, 'no EFI system partition was chosen');
  if Disk.SystemNumber = 0 then
    AddProblem(Problems, 'no system partition was chosen');
  if (Disk.EspNumber <> 0) and (Disk.EspNumber = Disk.SystemNumber) then
    AddProblem(Problems, 'the EFI system partition and the system partition must differ');
  if (Disk.SystemNumber <> 0) and
     (not FormatOfPartition(Disk, Disk.SystemNumber, Format) or (Format.FileSystem <> FormatExt4)) then
    AddProblem(Problems, 'the system partition must be formatted ext4');
  if FormatOfPartition(Disk, Disk.EspNumber, Format) and (Format.FileSystem <> FormatFat32) then
    AddProblem(Problems, 'the EFI system partition can only be formatted FAT32');
  for Index := 0 to High(Disk.MountPoints) do
  begin
    if not IsValidMountFolder(Disk.MountPoints[Index].Folder) then
      AddProblem(Problems, 'not a folder to mount at: ' + Disk.MountPoints[Index].Folder);
    if (Disk.MountPoints[Index].Number = Disk.SystemNumber) or (Disk.MountPoints[Index].Number = Disk.EspNumber) then
      AddProblem(Problems, 'partition ' + IntToStr(Disk.MountPoints[Index].Number) +
        ' is already the system''s or the EFI system partition');
  end;
end;

function PlanProblems(constref Plan: TInstallationPlan): TStringArray;
begin
  Result := nil;
  if not Plan.IsFirstBoot then
    CheckDiskPlan(Plan.Disk, Result);
  if not IsValidUserName(Plan.User.Name) then
    AddProblem(Result, 'the user name must start with a small letter, then small letters, digits, _ or -');
  if (Plan.User.Name = 'root') or (Plan.User.Name = 'nobody') then
    AddProblem(Result, 'the user name ' + Plan.User.Name + ' is taken by the system');
  if not IsValidFullName(Plan.User.FullName) then
    AddProblem(Result, 'the full name may not hold a colon');
  if (Plan.User.Password = '') and not Plan.User.LogsInAutomatically then
    AddProblem(Result, 'the user needs a password (or automatic login)');
  if not IsValidHostName(Plan.Settings.HostName) then
    AddProblem(Result, 'the computer name may hold letters, digits, - and . (63 at most)');
  if Plan.Settings.TimeZone = '' then
    AddProblem(Result, 'no time zone was chosen');
  if Plan.Settings.KeyboardLayout = '' then
    AddProblem(Result, 'no keyboard layout was chosen')
  else if KeyboardLayoutsProblem(Plan.Settings.KeyboardLayout) <> '' then
    AddProblem(Result, KeyboardLayoutsProblem(Plan.Settings.KeyboardLayout));
  if (Plan.Settings.Network <> NetworkDhcp) and (Plan.Settings.Network <> NetworkNone) then
    AddProblem(Result, 'the network is dhcp or none');
  if Plan.IsFirstBoot and Plan.User.LogsInAutomatically then
    AddProblem(Result, 'automatic login is chosen when installing, not at the first boot');
end;

end.
