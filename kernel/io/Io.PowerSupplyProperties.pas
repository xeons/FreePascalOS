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
}

{
  The power supply class's properties (Io.PowerSupplies; docs/
  architecture/device-classes.md, "Power supplies"), as Linux's
  power_supply class has them (include/linux/power_supply.h,
  Documentation/ABI/testing/sysfs-class-power): what a supply is (its
  type), its values in Linux's units (microvolts, microamperes,
  microwatts, micro-amp- and micro-watt-hours, tenths of a degree,
  seconds, percent), the words of its enumerated ones, the attributes
  written out in Linux's order, which changes are worth an event (as
  power_supply_changed: status, presence, online, capacity), and the
  system's state from all the system's supplies: whether it is supplied
  (power_supply_is_system_supplied), the charge, and the time left.

  Plain Pascal; the host test (make device-classes-test) builds it.
}
unit Io.PowerSupplyProperties;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls,
  Io.ClassAttributes;

const
  PowerSupplyTextLength = 32;

  { POWER_SUPPLY_TYPE_*. }
  PowerSupplyTypeUnknown = 0;
  PowerSupplyTypeBattery = 1;
  PowerSupplyTypeUps = 2;
  PowerSupplyTypeMains = 3;
  PowerSupplyTypeUsb = 4;
  PowerSupplyTypeWireless = 13;

  { POWER_SUPPLY_STATUS_*. }
  PowerSupplyStatusUnknown = 0;
  PowerSupplyStatusCharging = 1;
  PowerSupplyStatusDischarging = 2;
  PowerSupplyStatusNotCharging = 3;
  PowerSupplyStatusFull = 4;

  { POWER_SUPPLY_HEALTH_* (the first ones). }
  PowerSupplyHealthUnknown = 0;
  PowerSupplyHealthGood = 1;
  PowerSupplyHealthOverheat = 2;
  PowerSupplyHealthDead = 3;

  { POWER_SUPPLY_TECHNOLOGY_*. }
  PowerSupplyTechnologyUnknown = 0;
  PowerSupplyTechnologyNiMH = 1;
  PowerSupplyTechnologyLion = 2;
  PowerSupplyTechnologyLipo = 3;
  PowerSupplyTechnologyLiFe = 4;
  PowerSupplyTechnologyNiCd = 5;

  { POWER_SUPPLY_CAPACITY_LEVEL_*. }
  PowerSupplyLevelUnknown = 0;
  PowerSupplyLevelCritical = 1;
  PowerSupplyLevelLow = 2;
  PowerSupplyLevelNormal = 3;
  PowerSupplyLevelHigh = 4;
  PowerSupplyLevelFull = 5;

  { POWER_SUPPLY_SCOPE_*. }
  PowerSupplyScopeUnknown = 0;
  PowerSupplyScopeSystem = 1;
  PowerSupplyScopeDevice = 2;

  { POWER_SUPPLY_USB_TYPE_*. }
  PowerSupplyUsbUnknown = 0;
  PowerSupplyUsbSdp = 1;
  PowerSupplyUsbDcp = 2;
  PowerSupplyUsbCdp = 3;
  PowerSupplyUsbAca = 4;
  PowerSupplyUsbC = 5;
  PowerSupplyUsbPd = 6;
  PowerSupplyUsbPdDrp = 7;
  PowerSupplyUsbPdPps = 8;
  PowerSupplyUsbBrickId = 11;

  { POWER_SUPPLY_CHARGE_BEHAVIOUR_*. }
  PowerSupplyBehaviourAuto = 0;
  PowerSupplyBehaviourInhibitCharge = 1;
  PowerSupplyBehaviourInhibitChargeAwake = 2;
  PowerSupplyBehaviourForceDischarge = 3;

type
  { Linux's properties in its order (POWER_SUPPLY_PROP_*), those a
    driver here reports. }
  TPowerSupplyProperty = (
    PowerStatus, PowerHealth, PowerPresent, PowerOnline, PowerTechnology, PowerCycleCount,
    PowerVoltageMax, PowerVoltageMaxDesign, PowerVoltageMinDesign, PowerVoltageNow, PowerCurrentMax,
    PowerCurrentNow, PowerPowerNow,
    PowerChargeFullDesign, PowerChargeFull, PowerChargeNow, PowerChargeControlStartThreshold,
    PowerChargeControlEndThreshold, PowerChargeBehaviour, PowerEnergyFullDesign, PowerEnergyFull, PowerEnergyNow,
    PowerCapacity, PowerCapacityLevel, PowerTemperature, PowerTimeToEmpty, PowerTimeToFull, PowerUsbType,
    PowerScope);
  TPowerSupplyPropertySet = set of TPowerSupplyProperty;

  TPowerSupplyText = array[0..PowerSupplyTextLength - 1] of Char;
  PPowerSupplyText = ^TPowerSupplyText;

  TPowerSupplyValues = record
    { The properties it has now. }
    Has: TPowerSupplyPropertySet;
    Values: array[TPowerSupplyProperty] of Int64;
    ModelName: TPowerSupplyText;
    Manufacturer: TPowerSupplyText;
    SerialNumber: TPowerSupplyText;
  end;
  PPowerSupplyValues = ^TPowerSupplyValues;

  TPowerSupplyReading = record
    SupplyType: LongWord;
    Values: TPowerSupplyValues;
  end;
  PPowerSupplyReading = ^TPowerSupplyReading;

  { The system's supplies together. }
  TSystemPowerSummary = record
    { A system supply other than a battery is online, or the machine
      has no system supply at all (a desktop: Linux's answer). }
    Supplied: Boolean;
    { A system battery is there. }
    HasBattery: Boolean;
    Charging: Boolean;
    { Of all present system batteries (energy if every one reports it,
      else the mean of their capacities); -1 unknown. }
    CapacityPercent: LongInt;
    { Seconds to empty while discharging, to full while charging; -1
      unknown. }
    SecondsToEmpty: Int64;
    SecondsToFull: Int64;
    { Microwatts drawn from (or into) the batteries; -1 unknown. }
    BatteryPowerMicrowatts: Int64;
  end;

procedure ClearPowerSupplyValues(out Values: TPowerSupplyValues);
procedure SetPowerValue(var Values: TPowerSupplyValues; Prop: TPowerSupplyProperty; Value: Int64);
function PowerValue(constref Values: TPowerSupplyValues; Prop: TPowerSupplyProperty; Default: Int64): Int64;
{ Linux's attribute name of Prop ("status", "energy_now"). }
function PowerPropertyName(Prop: TPowerSupplyProperty): PChar;
function PowerSupplyTypeText(SupplyType: LongWord): PChar;
function PowerSupplyStatusText(Status: Int64): PChar;
function PowerSupplyHealthText(Health: Int64): PChar;
function PowerSupplyTechnologyText(Technology: Int64): PChar;
function PowerSupplyLevelText(Level: Int64): PChar;
function PowerSupplyScopeText(Scope: Int64): PChar;
function PowerSupplyUsbTypeText(UsbType: Int64): PChar;
function PowerSupplyBehaviourText(Behaviour: Int64): PChar;
{ A behaviour's word back to its number; -1 if none. }
function PowerSupplyBehaviourOf(Text: PChar): LongInt;
{ The properties written as Linux's attributes; Writable those the
  driver (or an extension) lets clients set. }
procedure DescribePowerSupply(constref Reading: TPowerSupplyReading; Writable: TPowerSupplyPropertySet;
  var List: TClassAttributeList);
{ Whether the change from Old to New is one power_supply_changed would
  be called for (and an event posted); Text says what ("status=Charging"). }
function PowerSupplyChangeIsNotable(constref Old, New: TPowerSupplyValues; Text: PChar; Capacity: LongInt): Boolean;
{ Linux's acpi_battery_technology: the _BIF/_BIX type string's
  technology. }
function TechnologyOfBatteryType(BatteryType: PChar): LongInt;
procedure SummarizeSystemPower(Readings: PPowerSupplyReading; Count: LongInt; out Summary: TSystemPowerSummary);

implementation

uses
  Runtime.Memory,
  Runtime.Text;

const
  PropertyNames: array[TPowerSupplyProperty] of PChar = (
    'status', 'health', 'present', 'online', 'technology', 'cycle_count',
    'voltage_max', 'voltage_max_design', 'voltage_min_design', 'voltage_now', 'current_max',
    'current_now', 'power_now',
    'charge_full_design', 'charge_full', 'charge_now', 'charge_control_start_threshold',
    'charge_control_end_threshold', 'charge_behaviour', 'energy_full_design', 'energy_full', 'energy_now',
    'capacity', 'capacity_level', 'temp', 'time_to_empty_now', 'time_to_full_now', 'usb_type',
    'scope');

procedure ClearPowerSupplyValues(out Values: TPowerSupplyValues);
begin
  ZeroMemory(@Values, SizeOf(Values));
end;

procedure SetPowerValue(var Values: TPowerSupplyValues; Prop: TPowerSupplyProperty; Value: Int64);
begin
  Include(Values.Has, Prop);
  Values.Values[Prop] := Value;
end;

function PowerValue(constref Values: TPowerSupplyValues; Prop: TPowerSupplyProperty; Default: Int64): Int64;
begin
  if Prop in Values.Has then
    Result := Values.Values[Prop]
  else
    Result := Default;
end;

function PowerPropertyName(Prop: TPowerSupplyProperty): PChar;
begin
  Result := PropertyNames[Prop];
end;

function PowerSupplyTypeText(SupplyType: LongWord): PChar;
begin
  case SupplyType of
    PowerSupplyTypeBattery: Result := 'Battery';
    PowerSupplyTypeUps: Result := 'UPS';
    PowerSupplyTypeMains: Result := 'Mains';
    PowerSupplyTypeUsb: Result := 'USB';
    PowerSupplyTypeWireless: Result := 'Wireless';
  else
    Result := 'Unknown';
  end;
end;

function PowerSupplyStatusText(Status: Int64): PChar;
begin
  case Status of
    PowerSupplyStatusCharging: Result := 'Charging';
    PowerSupplyStatusDischarging: Result := 'Discharging';
    PowerSupplyStatusNotCharging: Result := 'Not charging';
    PowerSupplyStatusFull: Result := 'Full';
  else
    Result := 'Unknown';
  end;
end;

function PowerSupplyHealthText(Health: Int64): PChar;
begin
  case Health of
    PowerSupplyHealthGood: Result := 'Good';
    PowerSupplyHealthOverheat: Result := 'Overheat';
    PowerSupplyHealthDead: Result := 'Dead';
  else
    Result := 'Unknown';
  end;
end;

function PowerSupplyTechnologyText(Technology: Int64): PChar;
begin
  case Technology of
    PowerSupplyTechnologyNiMH: Result := 'NiMH';
    PowerSupplyTechnologyLion: Result := 'Li-ion';
    PowerSupplyTechnologyLipo: Result := 'Li-poly';
    PowerSupplyTechnologyLiFe: Result := 'LiFe';
    PowerSupplyTechnologyNiCd: Result := 'NiCd';
  else
    Result := 'Unknown';
  end;
end;

function PowerSupplyLevelText(Level: Int64): PChar;
begin
  case Level of
    PowerSupplyLevelCritical: Result := 'Critical';
    PowerSupplyLevelLow: Result := 'Low';
    PowerSupplyLevelNormal: Result := 'Normal';
    PowerSupplyLevelHigh: Result := 'High';
    PowerSupplyLevelFull: Result := 'Full';
  else
    Result := 'Unknown';
  end;
end;

function PowerSupplyScopeText(Scope: Int64): PChar;
begin
  case Scope of
    PowerSupplyScopeSystem: Result := 'System';
    PowerSupplyScopeDevice: Result := 'Device';
  else
    Result := 'Unknown';
  end;
end;

function PowerSupplyUsbTypeText(UsbType: Int64): PChar;
begin
  case UsbType of
    PowerSupplyUsbSdp: Result := 'SDP';
    PowerSupplyUsbDcp: Result := 'DCP';
    PowerSupplyUsbCdp: Result := 'CDP';
    PowerSupplyUsbAca: Result := 'ACA';
    PowerSupplyUsbC: Result := 'C';
    PowerSupplyUsbPd: Result := 'PD';
    PowerSupplyUsbPdDrp: Result := 'PD_DRP';
    PowerSupplyUsbPdPps: Result := 'PD_PPS';
    PowerSupplyUsbBrickId: Result := 'BrickID';
  else
    Result := 'Unknown';
  end;
end;

function PowerSupplyBehaviourText(Behaviour: Int64): PChar;
begin
  case Behaviour of
    PowerSupplyBehaviourInhibitCharge: Result := 'inhibit-charge';
    PowerSupplyBehaviourInhibitChargeAwake: Result := 'inhibit-charge-awake';
    PowerSupplyBehaviourForceDischarge: Result := 'force-discharge';
  else
    Result := 'auto';
  end;
end;

function PowerSupplyBehaviourOf(Text: PChar): LongInt;
var
  Behaviour: LongInt;
begin
  for Behaviour := PowerSupplyBehaviourAuto to PowerSupplyBehaviourForceDischarge do
    if TextIsEqual(Text, PowerSupplyBehaviourText(Behaviour)) then
      Exit(Behaviour);
  Result := -1;
end;

function EnumeratedText(Prop: TPowerSupplyProperty; Value: Int64): PChar;
begin
  case Prop of
    PowerStatus: Result := PowerSupplyStatusText(Value);
    PowerHealth: Result := PowerSupplyHealthText(Value);
    PowerTechnology: Result := PowerSupplyTechnologyText(Value);
    PowerCapacityLevel: Result := PowerSupplyLevelText(Value);
    PowerChargeBehaviour: Result := PowerSupplyBehaviourText(Value);
    PowerUsbType: Result := PowerSupplyUsbTypeText(Value);
    PowerScope: Result := PowerSupplyScopeText(Value);
  else
    Result := nil;
  end;
end;

procedure DescribePowerSupply(constref Reading: TPowerSupplyReading; Writable: TPowerSupplyPropertySet;
  var List: TClassAttributeList);
var
  Prop: TPowerSupplyProperty;
  Flags: LongWord;
  Words: PChar;
begin
  AddNamedAttribute(List, 'type', Reading.SupplyType, PowerSupplyTypeText(Reading.SupplyType));
  for Prop := Low(TPowerSupplyProperty) to High(TPowerSupplyProperty) do
  begin
    if not (Prop in Reading.Values.Has) then
      Continue;
    Flags := 0;
    if Prop in Writable then
      Flags := ClassAttributeWritable;
    Words := EnumeratedText(Prop, Reading.Values.Values[Prop]);
    if Words <> nil then
      AddNamedAttribute(List, PropertyNames[Prop], Reading.Values.Values[Prop], Words, Flags)
    else
      AddIntegerAttribute(List, PropertyNames[Prop], Reading.Values.Values[Prop], Flags);
  end;
  if Reading.Values.ModelName[0] <> #0 then
    AddTextAttribute(List, 'model_name', @Reading.Values.ModelName[0]);
  if Reading.Values.Manufacturer[0] <> #0 then
    AddTextAttribute(List, 'manufacturer', @Reading.Values.Manufacturer[0]);
  if Reading.Values.SerialNumber[0] <> #0 then
    AddTextAttribute(List, 'serial_number', @Reading.Values.SerialNumber[0]);
end;

procedure NoteChange(Prop: TPowerSupplyProperty; Value: Int64; Text: PChar; Capacity: LongInt);
var
  Digits: TNumberText;
  Words: PChar;
  Length: PtrUInt;
begin
  if (Text = nil) or (Capacity <= 0) or (Text[0] <> #0) then
    Exit;
  CopyText(Text, PropertyNames[Prop], Capacity);
  Length := TextLength(Text);
  if Length + 2 >= PtrUInt(Capacity) then
    Exit;
  Text[Length] := '=';
  Text[Length + 1] := #0;
  Words := EnumeratedText(Prop, Value);
  if Words = nil then
    Words := FormatSignedDecimal(Value, Digits);
  CopyText(Text + Length + 1, Words, PtrUInt(Capacity) - Length - 1);
end;

function PowerSupplyChangeIsNotable(constref Old, New: TPowerSupplyValues; Text: PChar; Capacity: LongInt): Boolean;
const
  Notable: array[0..3] of TPowerSupplyProperty = (PowerPresent, PowerOnline, PowerStatus, PowerCapacity);
var
  Index: LongInt;
  Prop: TPowerSupplyProperty;
begin
  Result := False;
  if (Text <> nil) and (Capacity > 0) then
    Text[0] := #0;
  for Index := Low(Notable) to High(Notable) do
  begin
    Prop := Notable[Index];
    if ((Prop in Old.Has) <> (Prop in New.Has)) or
       ((Prop in New.Has) and (Old.Values[Prop] <> New.Values[Prop])) then
    begin
      Result := True;
      NoteChange(Prop, New.Values[Prop], Text, Capacity);
    end;
  end;
end;

function LowerCase(Letter: Char): Char;
begin
  if Letter in ['A'..'Z'] then
    Result := Char(Ord(Letter) + 32)
  else
    Result := Letter;
end;

{ strncasecmp(Text, Prefix, Length(Prefix)) = 0, and the whole of Text
  when Whole. }
function TextMatches(Text, Prefix: PChar; Whole: Boolean): Boolean;
var
  Index: PtrUInt;
begin
  Index := 0;
  while Prefix[Index] <> #0 do
  begin
    if LowerCase(Text[Index]) <> LowerCase(Prefix[Index]) then
      Exit(False);
    Inc(Index);
  end;
  Result := not Whole or (Text[Index] = #0);
end;

function TechnologyOfBatteryType(BatteryType: PChar): LongInt;
begin
  if BatteryType = nil then
    Exit(PowerSupplyTechnologyUnknown);
  if TextMatches(BatteryType, 'NiCd', True) then
    Result := PowerSupplyTechnologyNiCd
  else if TextMatches(BatteryType, 'NiMH', True) then
    Result := PowerSupplyTechnologyNiMH
  else if TextMatches(BatteryType, 'LION', True) or TextMatches(BatteryType, 'LI-ION', False) then
    Result := PowerSupplyTechnologyLion
  else if TextMatches(BatteryType, 'LiP', True) then
    Result := PowerSupplyTechnologyLipo
  else
    Result := PowerSupplyTechnologyUnknown;
end;

function Magnitude(Value: Int64): Int64;
begin
  if Value < 0 then
    Result := -Value
  else
    Result := Value;
end;

function IsSystemScope(constref Values: TPowerSupplyValues): Boolean;
begin
  Result := PowerValue(Values, PowerScope, PowerSupplyScopeUnknown) <> PowerSupplyScopeDevice;
end;

procedure SummarizeSystemPower(Readings: PPowerSupplyReading; Count: LongInt; out Summary: TSystemPowerSummary);
var
  Index: LongInt;
  SystemCount: LongInt;
  BatteryCount: LongInt;
  PercentSum: Int64;
  PercentCount: LongInt;
  EnergyNow, EnergyFull, PowerNow: Int64;
  EnergyComplete, PowerComplete: Boolean;
  Status: Int64;
  Reading: PPowerSupplyReading;
begin
  ZeroMemory(@Summary, SizeOf(Summary));
  Summary.CapacityPercent := -1;
  Summary.SecondsToEmpty := -1;
  Summary.SecondsToFull := -1;
  Summary.BatteryPowerMicrowatts := -1;
  SystemCount := 0;
  BatteryCount := 0;
  PercentSum := 0;
  PercentCount := 0;
  EnergyNow := 0;
  EnergyFull := 0;
  PowerNow := 0;
  EnergyComplete := True;
  PowerComplete := True;
  for Index := 0 to Count - 1 do
  begin
    Reading := @Readings[Index];
    if not IsSystemScope(Reading^.Values) then
      Continue;
    Inc(SystemCount);
    if Reading^.SupplyType <> PowerSupplyTypeBattery then
    begin
      if PowerValue(Reading^.Values, PowerOnline, 0) <> 0 then
        Summary.Supplied := True;
      Continue;
    end;
    if PowerValue(Reading^.Values, PowerPresent, 1) = 0 then
      Continue;
    Inc(BatteryCount);
    Summary.HasBattery := True;
    Status := PowerValue(Reading^.Values, PowerStatus, PowerSupplyStatusUnknown);
    if Status = PowerSupplyStatusCharging then
      Summary.Charging := True;
    if PowerCapacity in Reading^.Values.Has then
    begin
      Inc(PercentSum, Reading^.Values.Values[PowerCapacity]);
      Inc(PercentCount);
    end;
    if (PowerEnergyNow in Reading^.Values.Has) and (PowerEnergyFull in Reading^.Values.Has) and
       (Reading^.Values.Values[PowerEnergyFull] > 0) then
    begin
      Inc(EnergyNow, Reading^.Values.Values[PowerEnergyNow]);
      Inc(EnergyFull, Reading^.Values.Values[PowerEnergyFull]);
    end
    else
      EnergyComplete := False;
    if PowerPowerNow in Reading^.Values.Has then
      Inc(PowerNow, Magnitude(Reading^.Values.Values[PowerPowerNow]))
    else if (PowerCurrentNow in Reading^.Values.Has) and (PowerVoltageNow in Reading^.Values.Has) then
      Inc(PowerNow, Magnitude(Reading^.Values.Values[PowerCurrentNow]) * Reading^.Values.Values[PowerVoltageNow] div 1000000)
    else
      PowerComplete := False;
  end;
  { No system supply at all: a desktop, on mains (Linux's answer). }
  if SystemCount = 0 then
    Summary.Supplied := True;
  if BatteryCount = 0 then
    Exit;
  if EnergyComplete and (EnergyFull > 0) then
    Summary.CapacityPercent := LongInt((EnergyNow * 100 + EnergyFull div 2) div EnergyFull)
  else if PercentCount > 0 then
    Summary.CapacityPercent := LongInt((PercentSum + PercentCount div 2) div PercentCount);
  if PowerComplete then
    Summary.BatteryPowerMicrowatts := PowerNow;
  if not EnergyComplete or not PowerComplete or (PowerNow <= 0) then
    Exit;
  { Energy in microwatt-hours over power in microwatts: hours. }
  if not Summary.Supplied then
    Summary.SecondsToEmpty := EnergyNow * 3600 div PowerNow
  else if Summary.Charging and (EnergyFull > EnergyNow) then
    Summary.SecondsToFull := (EnergyFull - EnergyNow) * 3600 div PowerNow;
end;

end.
