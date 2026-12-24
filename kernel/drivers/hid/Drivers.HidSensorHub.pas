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
  light sensor (hid-sensor-als). Dual mode, user mode by default: the
  hid-sensor-hub package, its collection bound to a relay
  (Relay.HidCollections), publishing into the sensors class through
  the relay (Relay.SensorClass). In kernel mode it is the light sensor
  the i2c-hid driver had (Drivers.HidAmbientLight): the sensor on at
  250 ms, its readings into Io.AmbientLight, off across a suspend.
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
  Drivers.HidAmbientLight,
  Relay.Index,
  Relay.HidCollections;

const
  HubDriverName = 'hid-sensor-hub';

type
  PKernelHub = ^TKernelHub;
  TKernelHub = record
    { First: a relay binding's context is no hub. }
    Marker: LongWord;
    Fn: PHidFunction;
    Light: PHidLightSensor;
  end;

const
  KernelHubMarker = $48554253;

var
  HubMatches: array[0..1] of TDeviceMatch;
  HubDescription: TDriverDescription;

procedure TakeReport(Context: Pointer; Report: PByte; Length: LongWord);
var
  Hub: PKernelHub;
begin
  Hub := PKernelHub(Context);
  if IsHidLightReport(Hub^.Light, Report, Length) then
    HandleHidLightReport(Hub^.Light, Report, Length);
end;

procedure PowerChanged(Context: Pointer; Waking: Boolean);
var
  Hub: PKernelHub;
begin
  Hub := PKernelHub(Context);
  if Hub^.Light <> nil then
    SetHidLightSensorPower(Hub^.Fn, Hub^.Light, Waking);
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
      if Hub^.Light = nil then
      begin
        FreeKernelMemory(Hub);
        Hub := nil;
      end;
    end;
  end;
  FreeKernelMemory(Table);
  if Hub = nil then
  begin
    SetNodeReason(Node, 'no ambient light sensor in its collections');
    Exit(DeviceStartDeclined);
  end;
  SetHidLightSensorPower(Fn, Hub^.Light, True);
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
  SetHidLightSensorPower(Fn, Hub^.Light, False);
  FreeHidLightSensor(Hub^.Light);
  FreeKernelMemory(Hub);
  Node^.DriverContext := nil;
end;

{ The stop gave everything back (the light sensor, or the relay's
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
