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
  The ACPI battery and AC drivers' supplies (Linux's drivers/acpi/
  battery.c and ac.c over the power supply class, Io.PowerSupplies):
  each device the battery driver (PNP0C0A) or the ac driver (ACPI0003)
  has is a supply on its node, named as Linux names it (the device's
  name in the namespace without its padding: "BAT0", "ADP1", "AC").

  The threads that read them (Io.AcpiPower's for batteries, the
  platform's for adapters; both run AML with the interpreter's lock)
  hand their readings here; a device that left its driver's list
  (its driver stopped) loses its supply, parked by the class across a
  restart and claimed back by the same name when it is listed again.

  Batteries' values follow acpi_battery_get_property: energy figures in
  milliwatt units (_BIX power unit 0) or charge figures in milliampere
  units (1), times a thousand; the status from _BST's state, the rate,
  and whether the system is supplied; capacity of the last full charge
  (or the design capacity), rounded; the capacity level critical or
  full or normal; technology from the battery type's words.
}
unit Power.AcpiSupplies;

{$mode objfpc}
{$pointermath on}

interface

uses
  Firmware.AmlNamespace,
  Firmware.AcpiBatteries,
  Io.PowerSupplyProperties;

type
  PPAmlNode = ^PAmlNode;
  PAcpiBattery = ^TAcpiBattery;

{ Io.AcpiPower's thread, after reading the batteries the battery driver
  lists (Count of them, in its order). }
procedure SyncAcpiBatterySupplies(Nodes: PPAmlNode; Readings: PAcpiBattery; Count: LongInt);
{ The platform's thread, after reading the adapters (Online: _PSR, or
  Answered False). }
procedure SyncAcpiAdapterSupplies(Nodes: PPAmlNode; Online: PBoolean; Answered: PBoolean; Count: LongInt);
{ Linux's acpi_battery_get_property for one reading. }
procedure AcpiBatteryValues(constref Battery: TAcpiBattery; SystemSupplied: Boolean; out Values: TPowerSupplyValues);

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Io.PlatformDevices,
  Io.DeviceNodes,
  Io.AcpiCoreDrivers,
  Io.PowerSupplies;

const
  MaximumSupplies = 6;
  { _BST state bit 3 (ACPI 6.4): charging is held back by a limit. }
  StateChargeLimiting = $08;

type
  TSupplySlot = record
    Node: PAmlNode;
    Supply: PPowerSupply;
  end;

var
  BatterySlots: array[0..MaximumSupplies - 1] of TSupplySlot;
  AdapterSlots: array[0..MaximumSupplies - 1] of TSupplySlot;

function CapacityIsValid(Value: LongWord): Boolean;
begin
  Result := (Value <> 0) and (Value <> AcpiBatteryUnknown);
end;

function BatteryIsFull(constref Battery: TAcpiBattery): Boolean;
begin
  if (Battery.RemainingCapacity = AcpiBatteryUnknown) or (Battery.RemainingCapacity = 0) then
    Exit(False);
  if Battery.LastFullCapacity = Battery.RemainingCapacity then
    Exit(True);
  Result := Battery.DesignCapacity <= Battery.RemainingCapacity;
end;

function BatteryIsCharged(constref Battery: TAcpiBattery): Boolean;
begin
  Result := (Battery.State = 0) and BatteryIsFull(Battery);
end;

function StatusOf(constref Battery: TAcpiBattery; SystemSupplied: Boolean): LongInt;
begin
  if Battery.State and BatteryDischarging <> 0 then
  begin
    if Battery.PresentRate <> 0 then
      Result := PowerSupplyStatusDischarging
    else if SystemSupplied then
      Result := PowerSupplyStatusNotCharging
    else
      Result := PowerSupplyStatusDischarging;
  end
  else if Battery.State and BatteryCharging <> 0 then
  begin
    if not BatteryIsFull(Battery) or ((Battery.PresentRate <> AcpiBatteryUnknown) and (Battery.PresentRate > 0)) then
      Result := PowerSupplyStatusCharging
    else
      Result := PowerSupplyStatusNotCharging;
  end
  else if Battery.State and StateChargeLimiting <> 0 then
    Result := PowerSupplyStatusNotCharging
  else if BatteryIsCharged(Battery) then
    Result := PowerSupplyStatusFull
  else
    Result := PowerSupplyStatusNotCharging;
end;

procedure SetKnown(var Values: TPowerSupplyValues; Prop: TPowerSupplyProperty; Value: LongWord);
begin
  if Value <> AcpiBatteryUnknown then
    SetPowerValue(Values, Prop, Int64(Value) * 1000);
end;

procedure SetValid(var Values: TPowerSupplyValues; Prop: TPowerSupplyProperty; Value: LongWord);
begin
  if CapacityIsValid(Value) then
    SetPowerValue(Values, Prop, Int64(Value) * 1000);
end;

procedure AcpiBatteryValues(constref Battery: TAcpiBattery; SystemSupplied: Boolean; out Values: TPowerSupplyValues);
var
  Full: LongWord;
  Level: LongInt;
begin
  ClearPowerSupplyValues(Values);
  SetPowerValue(Values, PowerPresent, Ord(Battery.Present));
  if not Battery.Present then
    Exit;
  if Battery.HasStatus then
    SetPowerValue(Values, PowerStatus, StatusOf(Battery, SystemSupplied));
  if Battery.HasInformation then
  begin
    SetPowerValue(Values, PowerTechnology, TechnologyOfBatteryType(@Battery.BatteryType[0]));
    if Battery.CycleCount <> AcpiBatteryUnknown then
      SetPowerValue(Values, PowerCycleCount, Battery.CycleCount);
    SetKnown(Values, PowerVoltageMinDesign, Battery.DesignVoltage);
    CopyText(@Values.ModelName[0], @Battery.Model[0], PowerSupplyTextLength);
    CopyText(@Values.Manufacturer[0], @Battery.Maker[0], PowerSupplyTextLength);
    CopyText(@Values.SerialNumber[0], @Battery.Serial[0], PowerSupplyTextLength);
  end;
  if Battery.HasStatus then
    SetKnown(Values, PowerVoltageNow, Battery.PresentVoltage);
  if Battery.PowerUnit = BatteryUnitCurrent then
  begin
    if Battery.HasStatus then
      SetKnown(Values, PowerCurrentNow, Battery.PresentRate);
    if Battery.HasInformation then
    begin
      SetValid(Values, PowerChargeFullDesign, Battery.DesignCapacity);
      SetValid(Values, PowerChargeFull, Battery.LastFullCapacity);
    end;
    if Battery.HasStatus then
      SetKnown(Values, PowerChargeNow, Battery.RemainingCapacity);
  end
  else
  begin
    if Battery.HasStatus then
      SetKnown(Values, PowerPowerNow, Battery.PresentRate);
    if Battery.HasInformation then
    begin
      SetValid(Values, PowerEnergyFullDesign, Battery.DesignCapacity);
      SetValid(Values, PowerEnergyFull, Battery.LastFullCapacity);
    end;
    if Battery.HasStatus then
      SetKnown(Values, PowerEnergyNow, Battery.RemainingCapacity);
  end;
  if not Battery.HasStatus then
    Exit;
  Full := AcpiBatteryUnknown;
  if CapacityIsValid(Battery.LastFullCapacity) then
    Full := Battery.LastFullCapacity
  else if CapacityIsValid(Battery.DesignCapacity) then
    Full := Battery.DesignCapacity;
  if (Battery.RemainingCapacity <> AcpiBatteryUnknown) and (Full <> AcpiBatteryUnknown) then
    SetPowerValue(Values, PowerCapacity, (QWord(Battery.RemainingCapacity) * 100 + Full div 2) div Full);
  if Battery.State and BatteryCritical <> 0 then
    Level := PowerSupplyLevelCritical
  else if BatteryIsCharged(Battery) then
    Level := PowerSupplyLevelFull
  else
    Level := PowerSupplyLevelNormal;
  SetPowerValue(Values, PowerCapacityLevel, Level);
end;

{ Linux's acpi_device_bid: the name segment without its padding. }
procedure NameOf(Node: PAmlNode; out Name: TPowerSupplyText);
var
  Index: LongInt;
begin
  ZeroMemory(@Name, SizeOf(Name));
  for Index := 0 to 3 do
    Name[Index] := Node^.Name[Index];
  Index := 3;
  while (Index > 0) and (Name[Index] = '_') do
  begin
    Name[Index] := #0;
    Dec(Index);
  end;
end;

function DeviceNodeOf(Driver: TAcpiCoreDriver; Node: PAmlNode): PDeviceNode;
var
  Index: Integer;
  Device: PPlatformDevice;
begin
  for Index := 0 to AcpiDriverDeviceCount(Driver) - 1 do
  begin
    Device := AcpiDriverDevice(Driver, Index);
    if (Device <> nil) and (Device^.Node = Pointer(Node)) then
      Exit(FindDeviceNodeOfBusDevice(DeviceBusAcpi, Device));
  end;
  Result := nil;
end;

function IsListed(Node: PAmlNode; Nodes: PPAmlNode; Count: LongInt): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to Count - 1 do
    if Nodes[Index] = Node then
      Exit(True);
  Result := False;
end;

{ Takes away the supplies of devices no longer listed, and gives each
  listed one its supply (made if it has none); its slot is returned. }
procedure FollowList(var Slots: array of TSupplySlot; Driver: TAcpiCoreDriver; SupplyType: LongWord;
  Nodes: PPAmlNode; Count: LongInt; var Supplies: array of PPowerSupply);
var
  Index: LongInt;
  Slot: LongInt;
  Free: LongInt;
  Description: TPowerSupplyDescription;
  Name: TPowerSupplyText;
begin
  for Slot := 0 to High(Slots) do
    if (Slots[Slot].Node <> nil) and not IsListed(Slots[Slot].Node, Nodes, Count) then
    begin
      UnregisterPowerSupply(Slots[Slot].Supply);
      Slots[Slot].Node := nil;
      Slots[Slot].Supply := nil;
    end;
  for Index := 0 to Count - 1 do
  begin
    Supplies[Index] := nil;
    Free := -1;
    for Slot := High(Slots) downto 0 do
      if Slots[Slot].Node = Nodes[Index] then
        Supplies[Index] := Slots[Slot].Supply
      else if Slots[Slot].Node = nil then
        Free := Slot;
    if (Supplies[Index] <> nil) or (Free < 0) then
      Continue;
    NameOf(Nodes[Index], Name);
    ZeroMemory(@Description, SizeOf(Description));
    Description.Name := @Name[0];
    Description.SupplyType := SupplyType;
    Slots[Free].Supply := RegisterPowerSupply(DeviceNodeOf(Driver, Nodes[Index]), Description);
    if Slots[Free].Supply <> nil then
      Slots[Free].Node := Nodes[Index];
    Supplies[Index] := Slots[Free].Supply;
  end;
end;

procedure SyncAcpiBatterySupplies(Nodes: PPAmlNode; Readings: PAcpiBattery; Count: LongInt);
var
  Supplies: array[0..MaximumSupplies - 1] of PPowerSupply;
  Summary: TSystemPowerSummary;
  Values: TPowerSupplyValues;
  Index: LongInt;
begin
  if Count > MaximumSupplies then
    Count := MaximumSupplies;
  FollowList(BatterySlots, AcpiDriverBattery, PowerSupplyTypeBattery, Nodes, Count, Supplies);
  GetSystemPowerSummary(Summary);
  for Index := 0 to Count - 1 do
    if Supplies[Index] <> nil then
    begin
      AcpiBatteryValues(Readings[Index], Summary.Supplied, Values);
      UpdatePowerSupply(Supplies[Index], Values);
    end;
end;

procedure SyncAcpiAdapterSupplies(Nodes: PPAmlNode; Online: PBoolean; Answered: PBoolean; Count: LongInt);
var
  Supplies: array[0..MaximumSupplies - 1] of PPowerSupply;
  Values: TPowerSupplyValues;
  Index: LongInt;
begin
  if Count > MaximumSupplies then
    Count := MaximumSupplies;
  FollowList(AdapterSlots, AcpiDriverAc, PowerSupplyTypeMains, Nodes, Count, Supplies);
  for Index := 0 to Count - 1 do
    if (Supplies[Index] <> nil) and Answered[Index] then
    begin
      ClearPowerSupplyValues(Values);
      SetPowerValue(Values, PowerOnline, Ord(Online[Index]));
      UpdatePowerSupply(Supplies[Index], Values);
    end;
end;

end.
