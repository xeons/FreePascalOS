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
  The plan in words, a line each, for the summary page and setup's
  last question: what happens to which disk, and what the new system
  will be like. Passwords are never shown.
}
unit Installation.Summary;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Installation.Plan;

function PlanSummary(constref Plan: TInstallationPlan): TStringArray;

implementation

uses
  Installation.Sizes;

procedure Add(var Lines: TStringArray; const Line: string);
begin
  SetLength(Lines, Length(Lines) + 1);
  Lines[High(Lines)] := Line;
end;

function SizeOrRest(Bytes: QWord): string;
begin
  if Bytes = RestOfDisk then
    Result := 'the rest of the disk'
  else
    Result := SizeToText(Bytes);
end;

procedure SummarizeDisk(constref Disk: TDiskPlan; var Lines: TStringArray);
var
  Change: TPartitionChange;
  Format: TPartitionFormat;
  Mount: TMountPointChoice;
begin
  if Disk.Mode = DiskSetupGuided then
  begin
    Add(Lines, 'Disk: ' + Disk.DiskName + ' is ERASED and gets a new GUID partition table:');
    Add(Lines, '  1  EFI system partition, FAT32, ' + SizeToText(Disk.EspBytes));
    Add(Lines, '  2  system, ext4, ' + SizeOrRest(Disk.SystemBytes));
    Exit;
  end;
  Add(Lines, 'Disk: ' + Disk.DiskName + ', manual partitioning');
  if Disk.NewTable then
    Add(Lines, '  a new, empty GUID partition table (everything on the disk is lost)');
  for Change in Disk.Changes do
    case Change.Kind of
      ChangeCreate: Add(Lines, '  create a ' + Change.TypeName + ' partition of ' + SizeOrRest(Change.SizeInBytes));
      ChangeDelete: Add(Lines, '  delete partition ' + IntToStr(Change.Number));
      ChangeResize: Add(Lines, '  resize partition ' + IntToStr(Change.Number) + ' to ' +
        SizeOrRest(Change.SizeInBytes));
    end;
  for Format in Disk.Formats do
    if Format.FileSystem <> FormatKeep then
      Add(Lines, '  format partition ' + IntToStr(Format.Number) + ' as ' + FormatChoiceName(Format.FileSystem) +
        ' (its contents are lost)');
  Add(Lines, '  EFI system partition: ' + IntToStr(Disk.EspNumber) + ', system: ' + IntToStr(Disk.SystemNumber));
  for Mount in Disk.MountPoints do
    Add(Lines, '  partition ' + IntToStr(Mount.Number) + ' mounted at ' + Mount.Folder);
end;

function YesNo(Value: Boolean): string;
begin
  if Value then
    Result := 'yes'
  else
    Result := 'no';
end;

function PlanSummary(constref Plan: TInstallationPlan): TStringArray;
var
  Name: string;
begin
  Result := nil;
  if not Plan.IsFirstBoot then
    SummarizeDisk(Plan.Disk, Result);
  Add(Result, 'Language: ' + Plan.Settings.Language + ', region: ' + Plan.Settings.Region);
  Add(Result, 'Time zone: ' + Plan.Settings.TimeZone);
  Add(Result, 'Keyboard layouts: ' + Plan.Settings.KeyboardLayout);
  Add(Result, 'Computer name: ' + Plan.Settings.HostName);
  if Plan.Settings.Network = NetworkNone then
    Add(Result, 'Network: none for now')
  else
    Add(Result, 'Network: every interface by DHCP');
  Name := Plan.User.Name;
  if Plan.User.FullName <> '' then
    Name := Plan.User.FullName + ' (' + Plan.User.Name + ')';
  Add(Result, 'User: ' + Name + ', administrator: ' + YesNo(Plan.User.IsAdministrator) + ', automatic login: ' +
    YesNo(Plan.User.LogsInAutomatically));
  if Plan.RootPassword <> '' then
    Add(Result, 'Root: a password of its own')
  else if Plan.IsFirstBoot then
    Add(Result, 'Root: its password unchanged')
  else
    Add(Result, 'Root: no password (the administrators administer)');
  if Plan.IsFirstBoot then
    Exit;
  if Length(Plan.Packages) > 0 then
    Add(Result, 'Packages: ' + String.Join(', ', Plan.Packages))
  else
    Add(Result, 'Packages: none besides the system');
  if Plan.MakeBootEntry then
    Add(Result, 'Boot entry: "' + Plan.BootDescription + '", first in the firmware''s order')
  else
    Add(Result, 'Boot entry: none (the disk''s removable media path)');
end;

end.
