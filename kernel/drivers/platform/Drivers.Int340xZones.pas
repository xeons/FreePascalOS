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
  _TMP in tenths of a kelvin (or the caller's reader), with _CRT, _HOT,
  _PSV and _AC0.._AC9 (up to the first missing one) as trip points, each
  in 2180..4480 dK or invalid (thermal_lib.c), and GTSH as their
  hysteresis. Linux binds no cooling device to these zones, polls none
  (they are read on the device's Notify) and only logs a critical
  temperature (int340x_thermal_critical): the thermal daemon in user
  space acts on them. Here they are ShowOnly zones of Power.ThermalZones:
  read every 5 s and on Notify 90h, shown with their trip points, acted
  on by nothing. Left out: the PATC auxiliary trip points (written with
  PATx by the daemon; Power.ThermalZones has one passive trip) and LPAT
  conversion (no LPAT on these machines' INT340x devices); _HOT and GTSH
  are kept as the node's properties.
}
unit Drivers.Int340xZones;

{$mode objfpc}

interface

uses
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
  end;

{ The zone of AmlNode (a PAmlNode) for DeviceNode (a PDeviceNode); nil
  if it could not be added. Reader nil: _TMP. }
function AddInt340xZone(AmlNode, DeviceNode: Pointer; Reader: TInt340xReader; Context: Pointer): PInt340xZone;
procedure RemoveInt340xZone(Zone: PInt340xZone);
{ Notify 90h (THERMAL_TRIP_VIOLATED): read it now. }
procedure UpdateInt340xZone(Zone: PInt340xZone);
{ Notify 81h or 91h: the trip points read again, then the zone. }
procedure UpdateInt340xTrips(Zone: PInt340xZone);
{ Linux's deci_kelvin_to_millicelsius. }
function Int340xMilliCelsius(DeciKelvin: QWord): LongInt;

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
  Result := (LongInt(DeciKelvin) - 2732) * 100;
end;

{ acpi_trip_temp: NoTripPoint when missing or out of range. }
function TripMilliCelsius(Node: PAmlNode; Name: PChar; out Present: Boolean): LongInt;
var
  Value: TAmlValue;
  Number: QWord;
begin
  Result := NoTripPoint;
  Present := EvaluatePath(Node, Name, nil, 0, Value);
  if not Present then
    Exit;
  if ValueToInteger(Value, True, Number) and TripDeciKelvinIsValid(Number) then
    Result := Int340xMilliCelsius(Number);
  ReleaseValue(Value);
end;

{ Interpreter's lock held. }
procedure ReadTrips(Zone: PThermalZone);
var
  Node: PAmlNode;
  Present: Boolean;
  Level: Integer;
  Name: array[0..4] of Char;
  Temperature: LongInt;
begin
  Node := PAmlNode(PInt340xZone(Zone^.Context)^.AmlNode);
  Zone^.CriticalMilliCelsius := TripMilliCelsius(Node, '_CRT', Present);
  Zone^.PassiveMilliCelsius := TripMilliCelsius(Node, '_PSV', Present);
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

procedure RereadTrips(Zone: PThermalZone);
begin
  LockAmlInterpreter;
  ReadTrips(Zone);
  UnlockAmlInterpreter;
end;

function ReadZone(Zone: PThermalZone; out MilliCelsius: LongInt): Boolean;
var
  Own: PInt340xZone;
  Value: TAmlValue;
  Number: QWord;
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
  if Result then
    MilliCelsius := Int340xMilliCelsius(Number);
end;

procedure KeepExtraTrips(Own: PInt340xZone);
var
  Present: Boolean;
  Hot: LongInt;
  Hysteresis: QWord;
begin
  if Own^.DeviceNode = nil then
    Exit;
  LockAmlInterpreter;
  Hot := TripMilliCelsius(PAmlNode(Own^.AmlNode), '_HOT', Present);
  Hysteresis := EvaluateInteger(PAmlNode(Own^.AmlNode), 'GTSH', 0) * 100;
  UnlockAmlInterpreter;
  if Present and (Hot <> NoTripPoint) then
    SetNodeIntegerProperty(PDeviceNode(Own^.DeviceNode), 'thermal.hot-millicelsius', Hot);
  SetNodeIntegerProperty(PDeviceNode(Own^.DeviceNode), 'thermal.hysteresis-millicelsius', Int64(Hysteresis));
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
  ReadTrips(@Zone);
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
  KeepExtraTrips(Own);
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
  begin
    KeepExtraTrips(Zone);
    NotifyThermalZone(Zone, TripsChanged);
  end;
end;

end.
