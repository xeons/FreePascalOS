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
  The firmware's boot entry for the new system: Boot#### for
  \EFI\FreePascalOS\BOOTX64.EFI (BOOTAA64.EFI) on the new EFI system
  partition (its GPT number, sectors and unique GUID), first in
  BootOrder (Sys.BootEntries, as bootentries create makes one). Without
  firmware variables (a device tree boot, firmware that refuses) the
  machine still starts from the removable media path \EFI\BOOT\, which
  Installation.BootFiles always fills.
}
unit Installation.BootEntry;

{$mode objfpc}
{$H+}

interface

uses
  Installation.Plan,
  Installation.DiskPreparation,
  Installation.Progress;

{ Makes the entry; True also when there are no variables (the fallback
  path is logged). Number is the entry's (-1 for none). }
function CreateNewSystemBootEntry(constref Plan: TInstallationPlan; constref Esp: TPreparedPartition;
  Reporter: TInstallationReporter; out Number: LongInt): Boolean;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Errors,
  Sys.FirmwareGuids,
  Sys.FirmwareVariables,
  Sys.LoadOptions,
  Sys.BootEntries,
  Installation.LiveSystem,
  Installation.BootFiles;

function CreateNewSystemBootEntry(constref Plan: TInstallationPlan; constref Esp: TPreparedPartition;
  Reporter: TInstallationReporter; out Number: LongInt): Boolean;
var
  Drive: THardDrivePath;
  Option: TLoadOption;
  Made: Word;
  Error: LongInt;
  FilePath: string;
begin
  Number := -1;
  Result := True;
  if not Plan.MakeBootEntry then
  begin
    Reporter.Log('no boot entry asked for; the firmware starts \' + StringReplace(LoaderFolder, '/', '\',
      [rfReplaceAll]) + '\' + LoaderFileName + ' from the disk');
    Exit;
  end;
  if not FirmwareVariablesAvailable then
  begin
    Reporter.Log('the firmware''s variables cannot be reached: the machine starts the loader from the ' +
      'removable media path \EFI\BOOT\' + LoaderFileName);
    Exit;
  end;
  Drive := Default(THardDrivePath);
  Drive.PartitionNumber := Esp.Number;
  Drive.PartitionStart := Esp.Entry.FirstSector;
  Drive.PartitionSize := Esp.Entry.LastSector - Esp.Entry.FirstSector + 1;
  Move(Esp.Entry.UniqueGuid[0], Drive.PartitionGuid[0], SizeOf(Drive.PartitionGuid));
  FilePath := '\' + StringReplace(VendorLoaderFolder, '/', '\', [rfReplaceAll]) + '\' + LoaderFileName;
  Error := CreateBootEntry(Plan.BootDescription, Drive, FilePath, FirstFreeBootEntry, False, Made, Option);
  if Error <> ErrorNone then
  begin
    { Not fatal: the removable media path still starts it. }
    Reporter.Log('cannot write the boot entry (' + string(ErrorMessage(Error)) +
      '): the machine starts the loader from \EFI\BOOT\' + LoaderFileName);
    Exit;
  end;
  Number := Made;
  Reporter.LogFormat('boot entry Boot%s "%s": %s, first in BootOrder', [IntToHex(Made, 4), Plan.BootDescription,
    DevicePathToText(Option.FilePath)]);
end;

end.
