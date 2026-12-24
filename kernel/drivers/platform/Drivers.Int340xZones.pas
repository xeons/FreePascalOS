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
  The thermal zone of an INT340x device (INT3403 sensors, the processor's
  thermal device), as Linux 7.3.7's int340x_thermal_zone.c makes it:
  named by the node's own name (acpi_device_bid: SEN1, TCPU), read from
  _TMP in tenths of a kelvin (deci_kelvin_to_millicelsius: t * 100 -
  273150), or through the device's LPAT table (Firmware.AcpiLpat: the
  table's value times 10, a negative one an error), or by the caller's
  reader. Its trip points, in Linux's order: PATC auxiliary ones first
  (passive, THERMAL_TEMP_INVALID until written; a write runs PATx with
  millicelsius_to_deci_kelvin), then _CRT, _HOT, _PSV and _AC0.._AC9 (up
  to the first missing one): each one there when its object gives an
  integer, its temperature invalid outside 2180..4480 dK
  (thermal_lib.c's acpi_trip_temp); GTSH times 100 the hysteresis of
  every one. Notify 81h reads them again as int340x_update_one_trip
  does (an auxiliary trip point, being passive, takes _PSV's value).
  Linux binds no cooling device to these zones, polls none (they are
  read on the device's Notify) and only logs a critical temperature
  (int340x_thermal_critical): the thermal daemon in user space acts on
  them. Here they are ShowOnly zones of Power.ThermalZones: read every
  5 s and on Notify 90h, shown with their trip points, acted on by
  nothing.
}
unit Drivers.Int340xZones;

{$mode objfpc}

interface

uses
  Firmware.AcpiLpat,
  Power.ThermalZones;

type
  PInt340xZone = ^TInt340xZone;
  { A reader of the caller's (the processor's zone without _TMP). }
  TInt340xReader = function(Zone: PInt340xZone; out MilliCelsius: LongInt): Boolean;

  TInt340xZone = record
    AmlNode: Pointer;
    DeviceNode: Pointer;
    Reader: TInt340xReader;
    Context: Pointer;
    Name: array[0..7] of Char;
    Registered: Boolean;
    HasLpat: Boolean;
    Lpat: TAcpiLpatTable;
  end;

{ The zone of AmlNode (a PAmlNode) for DeviceNode (a PDeviceNode); nil
  if it could not be added. Reader nil: _TMP. }
function AddInt340xZone(AmlNode, DeviceNode: Pointer; Reader: TInt340xReader; Context: Pointer): PInt340xZone;
procedure RemoveInt340xZone(Zone: PInt340xZone);
{ Notify 90h (THERMAL_TRIP_VIOLATED): read it now. }
procedure UpdateInt340xZone(Zone: PInt340xZone);
{ Notify 81h or 91h: the trip points read again, then the zone. }
procedure UpdateInt340xTrips(Zone: PInt340xZone);
{ Linux's deci_kelvin_to_millicelsius and millicelsius_to_deci_kelvin. }
function Int340xMilliCelsius(DeciKelvin: QWord): LongInt;
function Int340xDeciKelvin(MilliCelsius: LongInt): LongInt;
{ Linux's THERMAL_TEMP_INVALID. }
const
  Int340xInvalidTemperature = -274000;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Memory.KernelHeap,
  Firmware.AmlValues,
  Firmware.AmlNamespace,
  Firmware.AmlInterpreter,
  Firmware.DptfTables,
  Io.DeviceNodes,
  Io.AcpiNamespace,
  Debug.Output;

const
  PollMilliseconds = 5000;
  { What Power.ThermalZones takes for Notify 80h and 81h. }
  ReadNow = $80;
  TripsChanged = $81;

function Int340xMilliCelsius(DeciKelvin: QWord): LongInt;
begin
  Result := LongInt(Int64(DeciKelvin) * 100 - 273150);
end;

function Int340xDeciKelvin(MilliCelsius: LongInt): LongInt;
var
  MilliKelvin: Int64;
begin
  { DIV_ROUND_CLOSEST by 100. }
  MilliKelvin := Int64(MilliCelsius) + 273150;
  if MilliKelvin >= 0 then
    Result := LongInt((MilliKelvin + 50) div 100)
  else
    Result := LongInt((MilliKelvin - 50) div 100);
end;

{ thermal_acpi_*_trip_temp: Present when the object gives an integer;
  then the temperature, or THERMAL_TEMP_INVALID outside the range. }
function TripMilliCelsius(Node: PAmlNode; Name: PChar; out Present: Boolean): LongInt;
var
  Value: TAmlValue;
  Number: QWord;
begin
  Result := NoTripPoint;
  Present := EvaluatePath(Node, Name, nil, 0, Value);
  if not Present then
    Exit;
  { A predefined name: ACPICA's repair makes an integer of a buffer. }
  Present := ValueToInteger(Value, True, Number);
  ReleaseValue(Value);
  if not Present then
    Exit;
  if TripDeciKelvinIsValid(Number) then
    Result := Int340xMilliCelsius(Number)
  else
    Result := Int340xInvalidTemperature;
end;

{ Interpreter's lock held. }
procedure ReadTrips(Zone: PThermalZone);
var
  Node: PAmlNode;
  Present: Boolean;
  Level: Integer;
  Name: array[0..4] of Char;
  Temperature: LongInt;
  Passive: LongInt;
  PassivePresent: Boolean;
begin
  Node := PAmlNode(PInt340xZone(Zone^.Context)^.AmlNode);
  Zone^.CriticalMilliCelsius := TripMilliCelsius(Node, '_CRT', Present);
  Zone^.HotMilliCelsius := TripMilliCelsius(Node, '_HOT', Zone^.HasHot);
  Passive := TripMilliCelsius(Node, '_PSV', PassivePresent);
  Zone^.PassiveMilliCelsius := Passive;
  Zone^.ActiveCount := 0;
  Name := '_AC0';
  for Level := 0 to MaximumActiveTrips - 1 do
  begin
    Name[3] := Char(Ord('0') + Level);
    Temperature := TripMilliCelsius(Node, @Name[0], Present);
    if not Present then
      Break;
    Zone^.ActiveMilliCelsius[Level] := Temperature;
    Inc(Zone^.ActiveCount);
  end;
end;

{ Notify 81h (int340x_update_one_trip): every trip point by its type,
  an auxiliary one as a passive one; one that is gone becomes invalid. }
procedure UpdateTrips(Zone: PThermalZone);
var
  Node: PAmlNode;
  Present: Boolean;
  Level: Integer;
  Name: array[0..4] of Char;
  Temperature: LongInt;
  Count: Integer;
begin
  Node := PAmlNode(PInt340xZone(Zone^.Context)^.AmlNode);
  Temperature := TripMilliCelsius(Node, '_PSV', Present);
  if not Present then
    Temperature := Int340xInvalidTemperature;
  for Level := 0 to Zone^.AuxiliaryCount - 1 do
    Zone^.AuxiliaryMilliCelsius[Level] := Temperature;
  if Zone^.PassiveMilliCelsius <> NoTripPoint then
    Zone^.PassiveMilliCelsius := Temperature;
  if Zone^.CriticalMilliCelsius <> NoTripPoint then
  begin
    Zone^.CriticalMilliCelsius := TripMilliCelsius(Node, '_CRT', Present);
    if not Present then
      Zone^.CriticalMilliCelsius := Int340xInvalidTemperature;
  end;
  if Zone^.HasHot then
  begin
    Zone^.HotMilliCelsius := TripMilliCelsius(Node, '_HOT', Present);
    if not Present then
      Zone^.HotMilliCelsius := Int340xInvalidTemperature;
  end;
  Count := Zone^.ActiveCount;
  Name := '_AC0';
  for Level := 0 to Count - 1 do
  begin
    Name[3] := Char(Ord('0') + Level);
    Zone^.ActiveMilliCelsius[Level] := TripMilliCelsius(Node, @Name[0], Present);
    if not Present then
      Zone^.ActiveMilliCelsius[Level] := Int340xInvalidTemperature;
  end;
end;

procedure RereadTrips(Zone: PThermalZone);
begin
  LockAmlInterpreter;
  UpdateTrips(Zone);
  UnlockAmlInterpreter;
end;

{ int340x_thermal_set_trip_temp: PATx with the temperature in tenths of
  a kelvin. }
function WriteAuxiliaryTrip(Zone: PThermalZone; Index: Integer; MilliCelsius: LongInt): LongInt;
var
  Name: array[0..4] of Char;
  Argument, Ignored: TAmlValue;
  Done: Boolean;
begin
  if (Index < 0) or (Index > 9) then
    Exit(ErrorInvalidArgument);
  Name := 'PAT0';
  Name[3] := Char(Ord('0') + Index);
  Argument := MakeInteger(QWord(Int64(Int340xDeciKelvin(MilliCelsius))));
  LockAmlInterpreter;
  Done := EvaluatePath(PAmlNode(PInt340xZone(Zone^.Context)^.AmlNode), @Name[0], @Argument, 1, Ignored);
  if Done then
    ReleaseValue(Ignored);
  UnlockAmlInterpreter;
  if Done then
    Result := 0
  else
    Result := ErrorIo;
end;

function ReadZone(Zone: PThermalZone; out MilliCelsius: LongInt): Boolean;
var
  Own: PInt340xZone;
  Value: TAmlValue;
  Number: QWord;
  Converted: LongInt;
begin
  Own := PInt340xZone(Zone^.Context);
  if Assigned(Own^.Reader) then
    Exit(Own^.Reader(Own, MilliCelsius));
  MilliCelsius := NoTripPoint;
  LockAmlInterpreter;
  Result := EvaluatePath(PAmlNode(Own^.AmlNode), '_TMP', nil, 0, Value);
  if Result then
  begin
    Result := ValueToInteger(Value, True, Number);
    ReleaseValue(Value);
  end;
  UnlockAmlInterpreter;
  if not Result then
    Exit;
  if Own^.HasLpat then
  begin
    { acpi_lpat_raw_to_temp of (int)tmp; a negative value is an error. }
    Result := AcpiLpatRawToTemperature(Own^.Lpat, LongInt(Number), Converted) and (Converted >= 0);
    if Result then
      MilliCelsius := Converted * 10;
    Exit;
  end;
  MilliCelsius := Int340xMilliCelsius(Number);
end;

procedure KeepExtraTrips(Own: PInt340xZone; constref Zone: TThermalZone);
begin
  if Own^.DeviceNode = nil then
    Exit;
  if Zone.HasHot then
    SetNodeIntegerProperty(PDeviceNode(Own^.DeviceNode), 'thermal.hot-millicelsius', Zone.HotMilliCelsius);
  SetNodeIntegerProperty(PDeviceNode(Own^.DeviceNode), 'thermal.hysteresis-millicelsius',
    Zone.HysteresisMilliCelsius);
  SetNodeIntegerProperty(PDeviceNode(Own^.DeviceNode), 'thermal.auxiliary-trips', Zone.AuxiliaryCount);
  SetNodeIntegerProperty(PDeviceNode(Own^.DeviceNode), 'thermal.lpat', Ord(Own^.HasLpat));
end;

{ Interpreter's lock held. }
procedure ReadZoneSetup(Own: PInt340xZone; var Zone: TThermalZone);
var
  Node: PAmlNode;
  Value: TAmlValue;
  Count: QWord;
  Index: Integer;
begin
  Node := PAmlNode(Own^.AmlNode);
  Count := 0;
  if EvaluatePath(Node, 'PATC', nil, 0, Value) then
  begin
    if not ValueToInteger(Value, False, Count) then
      Count := 0;
    ReleaseValue(Value);
  end;
  if Count > MaximumAuxiliaryTrips then
    Count := MaximumAuxiliaryTrips;
  Zone.AuxiliaryCount := Integer(Count);
  for Index := 0 to Zone.AuxiliaryCount - 1 do
    Zone.AuxiliaryMilliCelsius[Index] := Int340xInvalidTemperature;
  Zone.WriteAuxiliary := @WriteAuxiliaryTrip;
  ReadTrips(@Zone);
  Zone.HasHysteresis := True;
  Zone.HysteresisMilliCelsius := 0;
  if EvaluatePath(Node, 'GTSH', nil, 0, Value) then
  begin
    if ValueToInteger(Value, False, Count) then
      Zone.HysteresisMilliCelsius := LongInt(Count * 100);
    ReleaseValue(Value);
  end;
  if EvaluatePath(Node, 'LPAT', nil, 0, Value) then
  begin
    Own^.HasLpat := ParseAcpiLpat(Value, Own^.Lpat);
    ReleaseValue(Value);
  end;
end;

function AddInt340xZone(AmlNode, DeviceNode: Pointer; Reader: TInt340xReader; Context: Pointer): PInt340xZone;
var
  Zone: TThermalZone;
  Own: PInt340xZone;
begin
  Result := nil;
  Own := AllocateZeroedKernelMemory(SizeOf(TInt340xZone));
  if Own = nil then
    Exit;
  Own^.AmlNode := AmlNode;
  Own^.DeviceNode := DeviceNode;
  Own^.Reader := Reader;
  Own^.Context := Context;
  Move(PAmlNode(AmlNode)^.Name, Own^.Name[0], 4);
  Own^.Name[4] := #0;
  ZeroMemory(@Zone, SizeOf(Zone));
  Move(Own^.Name[0], Zone.Name[0], 5);
  Zone.Kind := ThermalZoneAcpi;
  Zone.Read := @ReadZone;
  Zone.Context := Own;
  Zone.PollMilliseconds := PollMilliseconds;
  Zone.ReadTrips := @RereadTrips;
  Zone.SetActive := nil;
  Zone.Node := DeviceNode;
  Zone.ShowOnly := True;
  Zone.Context := Own;
  { The record handed over: its trip points filled in with Own as context. }
  LockAmlInterpreter;
  ReadZoneSetup(Own, Zone);
  UnlockAmlInterpreter;
  if not RegisterThermalZone(Zone) then
  begin
    DebugWrite('[int340x] ');
    DebugWrite(@Own^.Name[0]);
    DebugWriteLine(': too many thermal zones');
    FreeKernelMemory(Own);
    Exit;
  end;
  Own^.Registered := True;
  KeepExtraTrips(Own, Zone);
  Result := Own;
end;

procedure RemoveInt340xZone(Zone: PInt340xZone);
begin
  if Zone = nil then
    Exit;
  if Zone^.Registered then
    DetachThermalZone(Zone);
  { Power.ThermalZones keeps the detached entry with this context; a
    zone added again for the node takes a new record, so the old one
    stays allocated (a few bytes) rather than be read after a free. }
  Zone^.Registered := False;
end;

procedure UpdateInt340xZone(Zone: PInt340xZone);
begin
  if (Zone <> nil) and Zone^.Registered then
    NotifyThermalZone(Zone, ReadNow);
end;

procedure UpdateInt340xTrips(Zone: PInt340xZone);
begin
  if (Zone <> nil) and Zone^.Registered then
    NotifyThermalZone(Zone, TripsChanged);
end;

end.
