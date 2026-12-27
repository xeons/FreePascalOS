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
  Thermal zones and cooling devices as class devices (docs/architecture/
  device-classes.md, "Thermal zones, cooling devices and hardware
  monitors"; Linux's thermal class, Documentation/driver-api/thermal/
  sysfs-api.rst): the thermal policy's zones (Power.ThermalZones) and
  the cooling devices it and the board drive (Power.Cooling) are
  thermal_zoneN and cooling_deviceN, numbered as Linux numbers them
  (the lowest free), on the node of the driver that described them (the
  ACPI thermal zone's node; none for the board's firmware zone and the
  fans).

  The policy itself stays where it is: the class describes what the
  policy has (the zone's temperature, its trip points in Linux's order:
  an INT340x zone's auxiliary ones first (passive, written through
  trip_point_N_temp: PATx), critical, hot, passive, then active 0 to 9,
  each with its type and hysteresis; the governor "step_wise"), so the critical shutdown never
  depends on a driver that can be restarting. A zone whose driver stops
  is detached by the policy and its class device held, then claimed
  back when the driver registers the zone again.
}
unit Io.ThermalClass;

{$mode objfpc}

interface

uses
  Io.DeviceNodes;

{ Power.ThermalZones: zone Context registered (Node: its driver's node,
  nil for none; Kind: ThermalZone*) or detached. Passive level. }
procedure PublishThermalZone(Context: Pointer; Node: PDeviceNode; Kind: LongWord);
procedure WithdrawThermalZone(Context: Pointer);
{ Power.Cooling: device Number registered (Kind: Cooling*). }
procedure PublishCoolingDevice(Number: Integer; Kind: LongWord; Node: PDeviceNode);
{ Power.Cooling: device Number unregistered (its class device goes). }
procedure WithdrawCoolingDevice(Number: Integer);
{ Linux's trip point types. }
function TripTypeName(Index, ActiveCount: LongInt; HasCritical, HasPassive: Boolean): PChar;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Io.TextBuffers,
  Io.ClassAttributes,
  Io.ClassDevices,
  Power.ThermalZones,
  Power.Cooling;

const
  MaximumZoneDevices = 12;
  HysteresisMilliCelsius = 3000;
  { Linux's THERMAL_TEMP_INVALID. }
  ThermalTempInvalid = -274000;
  TripPrefix: PChar = 'trip_point_';

type
  TZoneDevice = record
    Context: Pointer;
    Device: PClassDevice;
  end;

var
  ZoneDevices: array[0..MaximumZoneDevices - 1] of TZoneDevice;
  CoolingDevices: array[0..MaximumCoolingDevices - 1] of PClassDevice;
  ZoneRoutines: TClassDeviceRoutines;
  CoolingRoutines: TClassDeviceRoutines;

function TripTypeName(Index, ActiveCount: LongInt; HasCritical, HasPassive: Boolean): PChar;
begin
  if HasCritical then
  begin
    if Index = 0 then
      Exit('critical');
    Dec(Index);
  end;
  if HasPassive then
  begin
    if Index = 0 then
      Exit('passive');
    Dec(Index);
  end;
  if Index < ActiveCount then
    Result := 'active'
  else
    Result := nil;
end;

procedure AddTrip(var List: TClassAttributeList; Number: LongInt; Kind: PChar; MilliCelsius: LongInt;
  Hysteresis: LongInt; Writable: Boolean);
var
  Name: array[0..ClassAttributeNameLength - 1] of Char;
  Prefix: array[0..ClassAttributeNameLength - 1] of Char;
begin
  Prefix[0] := #0;
  AppendText(@Prefix[0], SizeOf(Prefix), 'trip_point_');
  AppendDecimalText(@Prefix[0], SizeOf(Prefix), LongWord(Number));
  CopyText(@Name[0], @Prefix[0], SizeOf(Name));
  AppendText(@Name[0], SizeOf(Name), '_temp');
  { THERMAL_TEMP_INVALID for a trip point not set yet. }
  if MilliCelsius = NoTripPoint then
    MilliCelsius := ThermalTempInvalid;
  if Writable then
    AddIntegerAttribute(List, @Name[0], MilliCelsius, ClassAttributeWritable)
  else
    AddIntegerAttribute(List, @Name[0], MilliCelsius);
  CopyText(@Name[0], @Prefix[0], SizeOf(Name));
  AppendText(@Name[0], SizeOf(Name), '_type');
  AddTextAttribute(List, @Name[0], Kind);
  CopyText(@Name[0], @Prefix[0], SizeOf(Name));
  AppendText(@Name[0], SizeOf(Name), '_hyst');
  if Hysteresis >= 0 then
    AddIntegerAttribute(List, @Name[0], Hysteresis)
  else if TextIsEqual(Kind, 'critical') then
    AddIntegerAttribute(List, @Name[0], 0)
  else
    AddIntegerAttribute(List, @Name[0], HysteresisMilliCelsius);
end;

procedure DescribeZone(Device: PClassDevice; var List: TClassAttributeList);
var
  Zone: TThermalZone;
  Index: Integer;
  Number: LongInt;
  Hysteresis: LongInt;
begin
  Index := FindThermalZone(Device^.ClassData);
  if (Index < 0) or not GetThermalZone(Index, Zone) then
  begin
    AddTextAttribute(List, 'mode', 'disabled');
    Exit;
  end;
  AddTextAttribute(List, 'type', @Device^.KindText[0]);
  if Zone.TemperatureMilliCelsius <> NoTripPoint then
    AddIntegerAttribute(List, 'temp', Zone.TemperatureMilliCelsius);
  AddTextAttribute(List, 'mode', 'enabled');
  AddTextAttribute(List, 'policy', 'step_wise');
  AddTextAttribute(List, 'available_policies', 'step_wise');
  AddTextAttribute(List, 'path', @Zone.Name[0]);
  Number := 0;
  Hysteresis := -1;
  if Zone.HasHysteresis then
    Hysteresis := Zone.HysteresisMilliCelsius;
  for Index := 0 to Zone.AuxiliaryCount - 1 do
  begin
    AddTrip(List, Number, 'passive', Zone.AuxiliaryMilliCelsius[Index], Hysteresis,
      Assigned(Zone.WriteAuxiliary));
    Inc(Number);
  end;
  if Zone.CriticalMilliCelsius <> NoTripPoint then
  begin
    AddTrip(List, Number, 'critical', Zone.CriticalMilliCelsius, Hysteresis, False);
    Inc(Number);
  end;
  if Zone.HasHot then
  begin
    AddTrip(List, Number, 'hot', Zone.HotMilliCelsius, Hysteresis, False);
    Inc(Number);
  end;
  if Zone.PassiveMilliCelsius <> NoTripPoint then
  begin
    AddTrip(List, Number, 'passive', Zone.PassiveMilliCelsius, Hysteresis, False);
    Inc(Number);
  end;
  for Index := 0 to Zone.ActiveCount - 1 do
  begin
    AddTrip(List, Number, 'active', Zone.ActiveMilliCelsius[Index], Hysteresis, False);
    Inc(Number);
  end;
  { What the policy does about it now (ours, not Linux's). }
  AddIntegerAttribute(List, 'limit_percent', Zone.LimitPercent);
  AddIntegerAttribute(List, 'polling_delay', Zone.PollMilliseconds);
end;

{ trip_point_N_temp of an auxiliary trip point (the first ones). }
function StoreZone(Device: PClassDevice; constref Attribute: TAbiClassAttribute): LongInt;
var
  Index: Integer;
  Trip: Integer;
  Position: Integer;
  Name: array[0..ClassAttributeNameLength] of Char;
begin
  CopyMemory(@Name[0], @Attribute.Name[0], ClassAttributeNameLength);
  Name[ClassAttributeNameLength] := #0;
  Position := 0;
  while (Position < 11) and (Name[Position] = TripPrefix[Position]) do
    Inc(Position);
  if Position < 11 then
    Exit(ErrorNotFound);
  Trip := 0;
  if not (Name[Position] in ['0'..'9']) then
    Exit(ErrorNotFound);
  while Name[Position] in ['0'..'9'] do
  begin
    Trip := Trip * 10 + Ord(Name[Position]) - Ord('0');
    if Trip > 1000 then
      Exit(ErrorNotFound);
    Inc(Position);
  end;
  if not TextIsEqual(@Name[Position], '_temp') then
    Exit(ErrorNotPermitted);
  Index := FindThermalZone(Device^.ClassData);
  if Index < 0 then
    Exit(ErrorNotFound);
  if (Attribute.Value < Low(LongInt) + 1) or (Attribute.Value > High(LongInt)) then
    Exit(ErrorInvalidArgument);
  Result := SetThermalZoneAuxiliaryTrip(Index, Trip, LongInt(Attribute.Value));
end;

function ZoneTypeOf(Kind: LongWord): PChar;
begin
  if Kind = ThermalZoneAcpi then
    Result := 'acpitz'
  else
    Result := 'cpu-thermal';
end;

procedure PublishThermalZone(Context: Pointer; Node: PDeviceNode; Kind: LongWord);
var
  Index: LongInt;
  Free: LongInt;
  Name: array[0..ClassDeviceNameLength - 1] of Char;
  Claimed: Boolean;
begin
  ZoneRoutines.Describe := @DescribeZone;
  ZoneRoutines.Store := @StoreZone;
  Free := -1;
  for Index := MaximumZoneDevices - 1 downto 0 do
    if ZoneDevices[Index].Context = Context then
    begin
      if ZoneDevices[Index].Device <> nil then
        Exit;
      Free := Index;
    end
    else if (Free < 0) and (ZoneDevices[Index].Context = nil) then
      Free := Index;
  if Free < 0 then
    Exit;
  { A zone held across its driver's restart keeps its name: the class
    finds it by node and name, so look for that first. }
  Name[0] := #0;
  AppendText(@Name[0], SizeOf(Name), 'thermal_zone');
  AppendDecimalText(@Name[0], SizeOf(Name), LongWord(Free));
  ZoneDevices[Free].Context := Context;
  ZoneDevices[Free].Device := RegisterClassDevice(Node, DeviceClassThermalZone, @Name[0], ZoneTypeOf(Kind),
    @ZoneRoutines, Context, Claimed);
end;

procedure WithdrawThermalZone(Context: Pointer);
var
  Index: LongInt;
begin
  for Index := 0 to MaximumZoneDevices - 1 do
    if (ZoneDevices[Index].Context = Context) and (ZoneDevices[Index].Device <> nil) then
    begin
      UnregisterClassDevice(ZoneDevices[Index].Device);
      ZoneDevices[Index].Device := nil;
    end;
end;

procedure DescribeCooling(Device: PClassDevice; var List: TClassAttributeList);
var
  Record_: TAbiCoolingDevice;
  Maximum: LongWord;
begin
  if not GetCoolingDevice(Integer(PtrUInt(Device^.ClassData)), Record_) then
    Exit;
  AddTextAttribute(List, 'type', @Device^.KindText[0]);
  { ACPI's fans are on or off (Linux's acpi fan without _FPS); the
    board's in percent. }
  if Record_.Kind = CoolingAcpiFan then
  begin
    Maximum := 1;
    AddIntegerAttribute(List, 'max_state', Maximum);
    AddIntegerAttribute(List, 'cur_state', Record_.Running);
  end
  else
  begin
    AddIntegerAttribute(List, 'max_state', 100);
    AddIntegerAttribute(List, 'cur_state', Record_.SpeedPercent);
  end;
  AddTextAttribute(List, 'path', @Record_.Name[0]);
  if Record_.ThermalZone <> High(LongWord) then
    AddIntegerAttribute(List, 'thermal_zone', Record_.ThermalZone);
end;

procedure PublishCoolingDevice(Number: Integer; Kind: LongWord; Node: PDeviceNode);
var
  Name: array[0..ClassDeviceNameLength - 1] of Char;
  KindText: PChar;
  Claimed: Boolean;
  Record_: TAbiCoolingDevice;
begin
  if (Number < 0) or (Number >= MaximumCoolingDevices) or (CoolingDevices[Number] <> nil) then
    Exit;
  CoolingRoutines.Describe := @DescribeCooling;
  Name[0] := #0;
  AppendText(@Name[0], SizeOf(Name), 'cooling_device');
  AppendDecimalText(@Name[0], SizeOf(Name), LongWord(Number));
  if Kind = CoolingAcpiFan then
    KindText := 'Fan'
  else if (Kind = CoolingAcpiDevice) and GetCoolingDevice(Number, Record_) then
    KindText := @Record_.Name[0]
  else
    KindText := 'pwm-fan';
  CoolingDevices[Number] := RegisterClassDevice(Node, DeviceClassCoolingDevice, @Name[0], KindText,
    @CoolingRoutines, Pointer(PtrUInt(Number)), Claimed);
end;

procedure WithdrawCoolingDevice(Number: Integer);
begin
  if (Number < 0) or (Number >= MaximumCoolingDevices) or (CoolingDevices[Number] = nil) then
    Exit;
  UnregisterClassDevice(CoolingDevices[Number]);
  CoolingDevices[Number] := nil;
end;

end.
