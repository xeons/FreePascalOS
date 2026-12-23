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
  The power supply class as programs read it (Sys.ClassDevices;
  docs/architecture/device-classes.md, "Power supplies"): the system's
  batteries as TAbiBattery records (the battery tray, the Settings power
  page and powerstat show them so), its mains and USB supplies, and the
  system's state from all of them as Linux's power_supply_is_system_
  supplied decides it (on mains if any system supply other than a
  battery is online, or if there is no system supply at all).
}
unit Sys.PowerSupplies;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.ClassDevices,
  Sys.Power;

type
  TSystemSupplyState = record
    { The machine runs from mains (or a USB-C charger). }
    Supplied: Boolean;
    HasBattery: Boolean;
    { Of the system's batteries together; -1 unknown. }
    Percent: Integer;
    Charging: Boolean;
    { Seconds; -1 unknown. }
    SecondsToEmpty: Int64;
    SecondsToFull: Int64;
    { The online supplies other than batteries ("ACAD", "CROS_USBPD_CHARGER1"). }
    OnlineSupplies: string;
  end;

{ The power supplies (class devices with their attributes). }
function ListPowerSupplies: TClassDeviceArray;
{ The batteries among them, as the older battery records. }
function BatteriesOf(const Supplies: TClassDeviceArray): TBatteryArray;
{ The batteries, read through the class. }
function ListClassBatteries: TBatteryArray;
procedure SummarizeSupplies(const Supplies: TClassDeviceArray; out State: TSystemSupplyState);
{ A battery supply's end of charge threshold (charge_control_end_
  threshold), -1 where it has none; and setting it (root). }
function ChargeEndThreshold(const Supplies: TClassDeviceArray): Integer;
function SetChargeEndThreshold(const Supplies: TClassDeviceArray; Percent: Integer): LongInt;

implementation

function ListPowerSupplies: TClassDeviceArray;
begin
  Result := ListClassDevices(DeviceClassPowerSupply, 0, True);
end;

function IsBattery(constref Supply: TClassDeviceInfo): Boolean;
begin
  Result := Supply.KindText = 'Battery';
end;

function IsSystemScope(constref Supply: TClassDeviceInfo): Boolean;
begin
  Result := ClassAttributeText(Supply, 'scope') <> 'Device';
end;

procedure PutText(var Field: array of Char; const Text: string);
var
  Count: Integer;
begin
  FillChar(Field[0], Length(Field), 0);
  Count := Length(Text);
  if Count > High(Field) then
    Count := High(Field);
  if Count > 0 then
    Move(PChar(Text)^, Field[0], Count);
end;

{ Micro-units to the battery record's milli-units. }
function Milli(constref Supply: TClassDeviceInfo; const Name: string): LongWord;
var
  Value: Int64;
begin
  Value := ClassAttributeInteger(Supply, Name, -1);
  if Value < 0 then
    Result := BatteryValueUnknown
  else
    Result := LongWord(Value div 1000);
end;

function BatteryOf(constref Supply: TClassDeviceInfo): TAbiBattery;
var
  Status: string;
  Unit_: string;
begin
  FillChar(Result, SizeOf(Result), 0);
  PutText(Result.Name, Supply.Name);
  PutText(Result.Model, ClassAttributeText(Supply, 'model_name'));
  PutText(Result.Serial, ClassAttributeText(Supply, 'serial_number'));
  if HasClassAttribute(Supply, 'technology') then
    PutText(Result.Technology, ClassAttributeText(Supply, 'technology'));
  Result.Present := LongWord(ClassAttributeInteger(Supply, 'present', 1));
  if HasClassAttribute(Supply, 'energy_now') or HasClassAttribute(Supply, 'energy_full') then
  begin
    Result.PowerUnit := BatteryUnitPower;
    Unit_ := 'energy';
    Result.PresentRate := Milli(Supply, 'power_now');
  end
  else
  begin
    Result.PowerUnit := BatteryUnitCurrent;
    Unit_ := 'charge';
    Result.PresentRate := Milli(Supply, 'current_now');
  end;
  Result.DesignCapacity := Milli(Supply, Unit_ + '_full_design');
  Result.FullChargeCapacity := Milli(Supply, Unit_ + '_full');
  Result.RemainingCapacity := Milli(Supply, Unit_ + '_now');
  Result.PresentVoltage := Milli(Supply, 'voltage_now');
  Result.DesignVoltage := Milli(Supply, 'voltage_min_design');
  Result.Percent := LongWord(ClassAttributeInteger(Supply, 'capacity', BatteryValueUnknown));
  Result.CycleCount := LongWord(ClassAttributeInteger(Supply, 'cycle_count', BatteryValueUnknown));
  Status := ClassAttributeText(Supply, 'status');
  if Status = 'Discharging' then
    Result.State := Result.State or BatteryDischarging
  else if Status = 'Charging' then
    Result.State := Result.State or BatteryCharging;
  if ClassAttributeText(Supply, 'capacity_level') = 'Critical' then
    Result.State := Result.State or BatteryCritical;
end;

function BatteriesOf(const Supplies: TClassDeviceArray): TBatteryArray;
var
  Index: Integer;
  Count: Integer;
begin
  Result := nil;
  Count := 0;
  for Index := 0 to High(Supplies) do
    if IsBattery(Supplies[Index]) and IsSystemScope(Supplies[Index]) then
    begin
      SetLength(Result, Count + 1);
      Result[Count] := BatteryOf(Supplies[Index]);
      Inc(Count);
    end;
end;

function ListClassBatteries: TBatteryArray;
begin
  Result := BatteriesOf(ListPowerSupplies);
end;

procedure SummarizeSupplies(const Supplies: TClassDeviceArray; out State: TSystemSupplyState);
var
  Index: Integer;
  SystemCount: Integer;
  EnergyNow, EnergyFull, Power: Int64;
  PercentSum, PercentCount: Integer;
  Complete: Boolean;
  Supply: TClassDeviceInfo;
begin
  State.Supplied := False;
  State.HasBattery := False;
  State.Percent := -1;
  State.Charging := False;
  State.SecondsToEmpty := -1;
  State.SecondsToFull := -1;
  State.OnlineSupplies := '';
  SystemCount := 0;
  EnergyNow := 0;
  EnergyFull := 0;
  Power := 0;
  PercentSum := 0;
  PercentCount := 0;
  Complete := True;
  for Index := 0 to High(Supplies) do
  begin
    Supply := Supplies[Index];
    if not IsSystemScope(Supply) then
      Continue;
    Inc(SystemCount);
    if not IsBattery(Supply) then
    begin
      if ClassAttributeInteger(Supply, 'online', 0) <> 0 then
      begin
        State.Supplied := True;
        if State.OnlineSupplies <> '' then
          State.OnlineSupplies := State.OnlineSupplies + ', ';
        State.OnlineSupplies := State.OnlineSupplies + Supply.Name;
      end;
      Continue;
    end;
    if ClassAttributeInteger(Supply, 'present', 1) = 0 then
      Continue;
    State.HasBattery := True;
    if ClassAttributeText(Supply, 'status') = 'Charging' then
      State.Charging := True;
    if HasClassAttribute(Supply, 'capacity') then
    begin
      Inc(PercentSum, ClassAttributeInteger(Supply, 'capacity', 0));
      Inc(PercentCount);
    end;
    if HasClassAttribute(Supply, 'energy_now') and HasClassAttribute(Supply, 'energy_full') and
       HasClassAttribute(Supply, 'power_now') then
    begin
      Inc(EnergyNow, ClassAttributeInteger(Supply, 'energy_now', 0));
      Inc(EnergyFull, ClassAttributeInteger(Supply, 'energy_full', 0));
      Inc(Power, Abs(ClassAttributeInteger(Supply, 'power_now', 0)));
    end
    else
      Complete := False;
  end;
  if SystemCount = 0 then
    State.Supplied := True;
  if not State.HasBattery then
    Exit;
  if Complete and (EnergyFull > 0) then
    State.Percent := Integer((EnergyNow * 100 + EnergyFull div 2) div EnergyFull)
  else if PercentCount > 0 then
    State.Percent := (PercentSum + PercentCount div 2) div PercentCount;
  if not Complete or (Power <= 0) then
    Exit;
  if not State.Supplied then
    State.SecondsToEmpty := EnergyNow * 3600 div Power
  else if State.Charging and (EnergyFull > EnergyNow) then
    State.SecondsToFull := (EnergyFull - EnergyNow) * 3600 div Power;
end;

function ChargeEndThreshold(const Supplies: TClassDeviceArray): Integer;
var
  Index: Integer;
begin
  for Index := 0 to High(Supplies) do
    if IsBattery(Supplies[Index]) and HasClassAttribute(Supplies[Index], 'charge_control_end_threshold') then
      Exit(Integer(ClassAttributeInteger(Supplies[Index], 'charge_control_end_threshold', -1)));
  Result := -1;
end;

function SetChargeEndThreshold(const Supplies: TClassDeviceArray; Percent: Integer): LongInt;
var
  Index: Integer;
begin
  for Index := 0 to High(Supplies) do
    if IsBattery(Supplies[Index]) and HasClassAttribute(Supplies[Index], 'charge_control_end_threshold') then
      Exit(SetClassAttributeInteger(Supplies[Index].Id, 'charge_control_end_threshold', Percent));
  Result := ErrorNotFound;
end;

end.
