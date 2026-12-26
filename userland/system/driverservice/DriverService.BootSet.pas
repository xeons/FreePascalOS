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
  This machine's boot set kept up to date (docs/architecture/boot-set.md,
  "This machine's boot set"): when the boot modules driving devices
  change (a module loaded from /lib/modules for a disk controller or a
  keyboard the set left out, drivers load, a swap), the boot volume's
  boot-set is written again by Devices.BootSets with what drives
  devices now added. Only a set written for this machine is touched: an
  image that was never installed keeps the generic set. Said once each
  time it changes, and once if the boot volume cannot be written.
}
unit DriverService.BootSet;

{$mode objfpc}{$H+}

interface

uses
  Devices.ManagerReader;

{ The driver service's boot record thread, at each look. }
procedure KeepMachineBootSet(Reader: TDeviceManagerReader);

implementation

uses
  SysUtils,
  Util.BootOptions,
  Devices.BootSets;

var
  LastUses: string = #0;
  ProblemSaid: string = '';

procedure Say(const Text: string);
begin
  WriteLn('driverservice: ', Text);
  Flush(Output);
end;

{ The modules driving devices, as one text to compare. }
function UsesText(constref ModuleUses: TBootSetModuleUses): string;
var
  Position: Integer;
begin
  Result := '';
  for Position := 0 to High(ModuleUses) do
    if ModuleUses[Position].Nodes > 0 then
      Result := Result + ModuleUses[Position].Name + ' ';
end;

procedure KeepMachineBootSet(Reader: TDeviceManagerReader);
var
  ModuleUses: TBootSetModuleUses;
  Text, Volume: string;
  Update: TBootSetUpdate;
begin
  if not ReadModuleUses(Reader, ModuleUses) then
    Exit;
  Text := UsesText(ModuleUses);
  if Text = LastUses then
    Exit;
  Volume := FindBootVolume;
  if Volume = '' then
    Exit;
  LastUses := Text;
  if not UpdateMachineBootSet(Volume + '/FreePascalOS', 'the driver service', Reader, True, Update) then
  begin
    if (Update.Problem <> 'the boot set is the generic one') and (Update.Problem <> ProblemSaid) then
    begin
      Say('this machine''s boot set is not kept up to date: ' + Update.Problem);
      ProblemSaid := Update.Problem;
    end;
    Exit;
  end;
  if Update.Changed then
    Say('this machine''s boot set now has ' + string.Join(' ', Update.Added) + ' (' +
      string.Join(' ', Update.Modules) + ' in ' + Volume + '/FreePascalOS/boot/boot-set)');
end;

end.
