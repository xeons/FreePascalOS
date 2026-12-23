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
  The radio switches (rfkill) as programs use them (Sys.ClassDevices;
  docs/architecture/device-classes.md, "Radio switches"): each radio's
  soft and hard block, and blocking a type or all of them (airplane
  mode) through the class's control device "rfkill".
}
unit Sys.RadioSwitches;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.ClassDevices;

type
  TRadioSwitchInfo = record
    Id: LongWord;
    { rfkillN, the radio ("phy0", "hci0") and its type ("wlan"). }
    DeviceName: string;
    Name: string;
    TypeName: string;
    Index: Integer;
    SoftBlocked: Boolean;
    HardBlocked: Boolean;
  end;
  TRadioSwitchArray = array of TRadioSwitchInfo;

function ListRadioSwitches: TRadioSwitchArray;
{ TypeName: "all", "wlan" ("wifi"), "bluetooth", ...; root. }
function BlockRadioType(const TypeName: string; Blocked: Boolean): LongInt;
function BlockRadioSwitch(Id: LongWord; Blocked: Boolean): LongInt;
{ Airplane mode: every radio soft blocked (and some there). }
function AirplaneModeIsOn: Boolean;
function RadioSwitchesPresent: Boolean;

implementation

function ListRadioSwitches: TRadioSwitchArray;
var
  Devices: TClassDeviceArray;
  Index: Integer;
  Count: Integer;
begin
  Result := nil;
  Count := 0;
  Devices := ListClassDevices(DeviceClassRadioSwitch, 0, True);
  for Index := 0 to High(Devices) do
  begin
    if Devices[Index].KindText = 'control' then
      Continue;
    SetLength(Result, Count + 1);
    Result[Count].Id := Devices[Index].Id;
    Result[Count].DeviceName := Devices[Index].Name;
    Result[Count].Name := ClassAttributeText(Devices[Index], 'name');
    Result[Count].TypeName := ClassAttributeText(Devices[Index], 'type');
    Result[Count].Index := Integer(ClassAttributeInteger(Devices[Index], 'index', Count));
    Result[Count].SoftBlocked := ClassAttributeInteger(Devices[Index], 'soft', 0) <> 0;
    Result[Count].HardBlocked := ClassAttributeInteger(Devices[Index], 'hard', 0) <> 0;
    Inc(Count);
  end;
end;

function ControlId: LongWord;
var
  Devices: TClassDeviceArray;
  Index: Integer;
begin
  Devices := ListClassDevices(DeviceClassRadioSwitch, 0, False);
  for Index := 0 to High(Devices) do
    if Devices[Index].KindText = 'control' then
      Exit(Devices[Index].Id);
  Result := 0;
end;

function BlockRadioType(const TypeName: string; Blocked: Boolean): LongInt;
var
  Id: LongWord;
  Name: string;
begin
  Name := LowerCase(TypeName);
  if Name = 'wifi' then
    Name := 'wlan';
  Id := ControlId;
  if Id = 0 then
    Exit(ErrorNotFound);
  Result := SetClassAttributeInteger(Id, Name + '_soft', Ord(Blocked));
end;

function BlockRadioSwitch(Id: LongWord; Blocked: Boolean): LongInt;
begin
  Result := SetClassAttributeInteger(Id, 'soft', Ord(Blocked));
end;

function AirplaneModeIsOn: Boolean;
var
  Switches: TRadioSwitchArray;
  Index: Integer;
begin
  Switches := ListRadioSwitches;
  Result := Length(Switches) > 0;
  for Index := 0 to High(Switches) do
    if not Switches[Index].SoftBlocked then
      Exit(False);
end;

function RadioSwitchesPresent: Boolean;
begin
  Result := Length(ListRadioSwitches) > 0;
end;

end.
