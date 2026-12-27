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
  hid-sensor-hub: the driver of a HID device's sensor collections (the
  function sub-node "hid.sensor-hub" its transport makes: i2c-hid, the
  virtual hub of the tests), Linux's hid-sensor-hub with its ambient
  light sensor (hid-sensor-als) and its 3D accelerometers and gravity
  vectors (hid-sensor-accel-3d). Dual mode, user mode by default: the
  hid-sensor-hub package, its collection bound to a relay
  (Relay.HidCollections), publishing into the sensors class through
  the relay (Relay.SensorClass). In kernel mode: the light sensor the
  i2c-hid driver had (Drivers.HidAmbientLight: on at 250 ms, its
  readings into Io.AmbientLight) and each accelerometer
  (Drivers.HidAccelerometer: an IIO device), all off across a suspend.
}
unit Drivers.HidSensorHub;

{$mode objfpc}

interface

procedure RegisterHidSensorHubDriver;

implementation

uses
  Abi.SystemCalls,
  Memory.KernelHeap,
  Io.DeviceNodes,
  Io.DeviceMatching,
  Io.DeviceManager,
  Io.SubFunctions,
  Io.SubFunctionMatching,
  Io.HidFunctions,
  Drivers.HidFieldTable,
  Drivers.HidSensors,
  Drivers.HidAmbientLight,
  Drivers.HidAccelerometer,
  Relay.Index,
  Relay.HidCollections;

const
  HubDriverName = 'hid-sensor-hub';
  MaximumHubAccelerometers = 4;

type
  PKernelHub = ^TKernelHub;
  TKernelHub = record
    { First: a relay binding's context is no hub. }
    Marker: LongWord;
    Fn: PHidFunction;
    Light: PHidLightSensor;
    AccelerometerCount: LongInt;
    Accelerometers: array[0..MaximumHubAccelerometers - 1] of PHidAccelerometer;
  end;

const
  KernelHubMarker = $48554253;

var
  HubMatches: array[0..1] of TDeviceMatch;
  HubDescription: TDriverDescription;

procedure TakeReport(Context: Pointer; Report: PByte; Length: LongWord);
var
  Hub: PKernelHub;
  Index: LongInt;
begin
  Hub := PKernelHub(Context);
  if IsHidLightReport(Hub^.Light, Report, Length) then
  begin
    HandleHidLightReport(Hub^.Light, Report, Length);
    Exit;
  end;
  for Index := 0 to Hub^.AccelerometerCount - 1 do
    if IsHidAccelerometerReport(Hub^.Accelerometers[Index], Report, Length) then
    begin
      HandleHidAccelerometerReport(Hub^.Accelerometers[Index], Report, Length);
      Exit;
    end;
end;

procedure SetHubPower(Hub: PKernelHub; TurnOn: Boolean);
var
  Index: LongInt;
begin
  if Hub^.Light <> nil then
    SetHidLightSensorPower(Hub^.Fn, Hub^.Light, TurnOn);
  for Index := 0 to Hub^.AccelerometerCount - 1 do
    SetHidAccelerometerPower(Hub^.Fn, Hub^.Accelerometers[Index], TurnOn);
end;

procedure PowerChanged(Context: Pointer; Waking: Boolean);
begin
  SetHubPower(PKernelHub(Context), Waking);
end;

{ Each accelerometer of the hub's collections (Linux: one
  hid-sensor-accel-3d per HID-SENSOR-200073 or 20007b cell). }
procedure CreateAccelerometers(Hub: PKernelHub; constref Table: THidFieldTable; Node: PDeviceNode);
var
  List: THidSensorCollections;
  Index: Integer;
  Made: PHidAccelerometer;
begin
  ListHidSensorCollections(Table, List);
  for Index := 0 to List.Count - 1 do
  begin
    if Hub^.AccelerometerCount >= MaximumHubAccelerometers then
      Break;
    Made := CreateHidAccelerometer(Table, List.Items[Index].Collection, Hub^.Fn, Node);
    if Made = nil then
      Continue;
    Hub^.Accelerometers[Hub^.AccelerometerCount] := Made;
    Inc(Hub^.AccelerometerCount);
  end;
end;

procedure FreeHubSensors(Hub: PKernelHub);
var
  Index: LongInt;
begin
  FreeHidLightSensor(Hub^.Light);
  Hub^.Light := nil;
  for Index := 0 to Hub^.AccelerometerCount - 1 do
    FreeHidAccelerometer(Hub^.Accelerometers[Index]);
  Hub^.AccelerometerCount := 0;
end;

function StartKernelHub(Node: PDeviceNode; Fn: PHidFunction): TDeviceStartStatus;
var
  Table: PHidFieldTable;
  Hub: PKernelHub;
begin
  Result := DeviceStartFailed;
  Table := PHidFieldTable(AllocateKernelMemory(SizeOf(THidFieldTable)));
  if Table = nil then
    Exit;
  Hub := nil;
  if BuildHidFieldTable(Fn^.Descriptor, Fn^.DescriptorLength, Table^) then
  begin
    Hub := PKernelHub(AllocateZeroedKernelMemory(SizeOf(TKernelHub)));
    if Hub <> nil then
    begin
      Hub^.Marker := KernelHubMarker;
      Hub^.Fn := Fn;
      Hub^.Light := CreateHidLightSensor(Table^, @Fn^.Location[0], Node);
      CreateAccelerometers(Hub, Table^, Node);
      if (Hub^.Light = nil) and (Hub^.AccelerometerCount = 0) then
      begin
        FreeKernelMemory(Hub);
        Hub := nil;
      end;
    end;
  end;
  FreeKernelMemory(Table);
  if Hub = nil then
  begin
    SetNodeReason(Node, 'no ambient light sensor or accelerometer in its collections');
    Exit(DeviceStartDeclined);
  end;
  SetHubPower(Hub, True);
  Fn^.PowerContext := Hub;
  Fn^.PowerEvent := @PowerChanged;
  SetHidInputSink(Fn, @TakeReport, Hub);
  Node^.DriverContext := Hub;
  Result := DeviceStartOk;
end;

function StartHub(Node: PDeviceNode): TDeviceStartStatus;
var
  Fn: PHidFunction;
begin
  Fn := PHidFunction(SubFunctionInterface(Node));
  if Fn = nil then
    Exit(DeviceStartFailed);
  if DualModeDriverRunsInUserMode(HubDriverName) then
  begin
    if BindHidFunctionToRelay(Node, Fn, HubDriverName, DriverClassSensor, True) then
      Exit(DeviceStartOk);
    Exit(DeviceStartFailed);
  end;
  Result := StartKernelHub(Node, Fn);
end;

function StopHub(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Hub: PKernelHub;
  Fn: PHidFunction;
begin
  Result := True;
  Hub := PKernelHub(Node^.DriverContext);
  if Hub = nil then
    Exit;
  if Hub^.Marker <> KernelHubMarker then
    Exit(StopHidRelayBinding(Node));
  Fn := Hub^.Fn;
  SetHidInputSink(Fn, nil, nil);
  Fn^.PowerEvent := nil;
  Fn^.PowerContext := nil;
  SetHubPower(Hub, False);
  FreeHubSensors(Hub);
  FreeKernelMemory(Hub);
  Node^.DriverContext := nil;
end;

{ The stop gave everything back (the sensors, or the relay's
  binding). }
procedure RemoveHub(Node: PDeviceNode);
begin
  Node^.DriverContext := nil;
end;

procedure RegisterHidSensorHubDriver;
begin
  HubMatches[0] := SubFunctionNameMatch(DeviceBusSubFunction, HidSensorHubFunction, 0, nil);
  HubMatches[1] := EndOfMatches;
  RegisterBusDriver(HubDescription, DeviceBusSubFunction, HubDriverName, @HubMatches[0], DeviceServiceIoSystem,
    @StartHub);
  HubDescription.StopDevice := @StopHub;
  HubDescription.RemoveDevice := @RemoveHub;
  { Dual mode: its user-mode build is the hid-sensor-hub package, run by
    default. }
  RegisterDualModeDriver(HubDriverName, DriverClassSensor, True);
end;

end.
