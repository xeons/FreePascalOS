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
  The sensors a user-mode driver publishes (U4: the HID sensor hub's
  ambient light sensor and accelerometers): each registered with
  Io.Sensors (an IIO device, "iio:deviceN") when the driver publishes it
  (DriverSensorEventPublished: its name, channels and sampling), and,
  for an ambient light sensor, with Io.AmbientLight too (the automatic
  brightness reads it there). A driver has up to MaximumRelaySensors;
  each reading (DriverSensorEventReading) names its sensor by the name
  it was published with (none: the first, as a driver with one sensor
  sends them). An accelerometer ("accel_3d", "gravity") of a HID sensor
  hub gets its mount matrix and place here (Io.SensorPlacement:
  the machine's hwdb entry, the hub's firmware, the identity).

  The sensor is the relay's, kept across the driver's restarts (the
  device's sensors do not blink out when its driver crashes: the new
  instance publishing it again changes nothing, its readings carry on
  into the same iio device); after a removal it is taken back. The
  class is the kernel's in the ledger, as the class device is.

  Io.Sensors' sampling frequency is read only, so nothing is asked of
  the driver (DriverControlSensorSampling stays unsent for now).
}
unit Relay.SensorClass;

{$mode objfpc}

interface

uses
  Abi.SystemCalls,
  Relay.Types;

function InitializeSensorClass(Relay: PRelay): Boolean;
procedure TakeSensorEvent(Relay: PRelay; const Event: TAbiDriverSensorEvent);
procedure WithdrawSensorClass(Relay: PRelay);

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Memory.KernelHeap,
  Kernel.LedgerOwners,
  Io.DeviceNodes,
  Io.HidFunctions,
  Io.Sensors,
  Io.AmbientLight,
  Io.SensorPlacement;

const
  MaximumRelaySensors = 4;
  HidAccelerometerUsage = $73;
  HidGravityUsage = $7B;

type
  PRelaySensor = ^TRelaySensor;
  TRelaySensor = record
    Sensor: PSensor;
    AmbientLight: Boolean;
    Name: array[0..DriverSensorNameLength - 1] of Char;
    Readings: QWord;
  end;

  PSensorState = ^TSensorState;
  TSensorState = record
    Relay: PRelay;
    Count: LongInt;
    Sensors: array[0..MaximumRelaySensors - 1] of TRelaySensor;
  end;

function SensorOf(Relay: PRelay): PSensorState;
begin
  Result := PSensorState(Relay^.ClassPart);
end;

function InitializeSensorClass(Relay: PRelay): Boolean;
var
  State: PSensorState;
begin
  if Relay^.ClassPart = nil then
    Relay^.ClassPart := AllocateZeroedKernelMemory(SizeOf(TSensorState))
  else
    FillMemory(Relay^.ClassPart, SizeOf(TSensorState), 0);
  State := SensorOf(Relay);
  if State = nil then
    Exit(False);
  State^.Relay := Relay;
  Result := True;
end;

{ The sensor Name names (published already), -1 if none; an empty name
  is the first. }
function SensorNamed(State: PSensorState; Name: PChar): LongInt;
var
  Index: LongInt;
begin
  if Name[0] = #0 then
  begin
    if State^.Count > 0 then
      Exit(0);
    Exit(-1);
  end;
  for Index := 0 to State^.Count - 1 do
    if TextIsEqual(@State^.Sensors[Index].Name[0], Name) then
      Exit(Index);
  Result := -1;
end;

{ The hub of a HID sensor hub's node (nil: the node is something else). }
function SensorHubOf(Node: PDeviceNode): PHidFunction;
begin
  Result := nil;
  if (Node <> nil) and (Node^.Bus = DeviceBusSubFunction) and
     TextIsEqual(@Node^.SubFunction.Name[0], HidSensorHubFunction) then
    Result := PHidFunction(Node^.BusDevice);
end;

{ The IIO name of a sensor published as Name: Name without the "-N" a
  driver adds to tell a second sensor of one type apart ("accel_3d-2":
  "accel_3d", as Linux names every hid-sensor-accel-3d device). }
procedure IioNameOf(Name: PChar; IioName: PChar; Capacity: LongWord);
var
  Length: LongWord;
  Cut: LongWord;
begin
  CopyText(IioName, Name, Capacity);
  Length := 0;
  while IioName[Length] <> #0 do
    Inc(Length);
  Cut := Length;
  while (Cut > 0) and (IioName[Cut - 1] in ['0'..'9']) do
    Dec(Cut);
  if (Cut > 1) and (Cut < Length) and (IioName[Cut - 1] = '-') then
    IioName[Cut - 1] := #0;
end;

procedure Place(Item: PRelaySensor; Node: PDeviceNode; IioName: PChar);
var
  Hub: PHidFunction;
begin
  Hub := SensorHubOf(Node);
  if Hub = nil then
    Exit;
  if TextIsEqual(IioName, 'accel_3d') then
    PlaceHidAccelerometer(Item^.Sensor, Hub, HidAccelerometerUsage)
  else if TextIsEqual(IioName, 'gravity') then
    PlaceHidAccelerometer(Item^.Sensor, Hub, HidGravityUsage);
end;

procedure Publish(State: PSensorState; const Event: TAbiDriverSensorEvent);
var
  PreviousOwner: TLedgerOwner;
  Index: LongWord;
  Count: LongWord;
  Found: LongInt;
  Existing: LongInt;
  Item: PRelaySensor;
  Node: PDeviceNode;
  Name: array[0..DriverSensorNameLength - 1] of Char;
  IioName: array[0..DriverSensorNameLength - 1] of Char;
  Scale: array[0..15] of Char;
begin
  CopyText(@Name[0], @Event.Name[0], DriverSensorNameLength);
  Name[DriverSensorNameLength - 1] := #0;
  Found := -1;
  for Existing := 0 to State^.Count - 1 do
    if TextIsEqual(@State^.Sensors[Existing].Name[0], @Name[0]) then
      Found := Existing;
  if Found >= 0 then
  begin
    { A new instance of the driver: the sensor carries on. }
    if Event.SamplingMilliHertz <> 0 then
      SetSensorSampling(State^.Sensors[Found].Sensor, Event.SamplingMilliHertz);
    Exit;
  end;
  if State^.Count >= MaximumRelaySensors then
    Exit;
  Item := @State^.Sensors[State^.Count];
  Inc(State^.Count);
  CopyText(@Item^.Name[0], @Name[0], DriverSensorNameLength);
  Node := FindDeviceNode(State^.Relay^.NodeId);
  PreviousOwner := EnterLedgerOwner(LedgerOwnerKernel);
  IioNameOf(@Item^.Name[0], @IioName[0], SizeOf(IioName));
  Item^.Sensor := RegisterSensor(Node, @IioName[0]);
  if Item^.Sensor <> nil then
  begin
    Count := Event.ChannelCount;
    if Count > DriverSensorMaximumChannels then
      Count := DriverSensorMaximumChannels;
    Index := 0;
    while Index < Count do
    begin
      CopyText(@Name[0], @Event.Channels[Index].Name[0], SizeOf(Name));
      Name[High(Name)] := #0;
      CopyText(@Scale[0], @Event.Channels[Index].Scale[0], SizeOf(Scale));
      Scale[High(Scale)] := #0;
      AddSensorChannel(Item^.Sensor, @Name[0], @Scale[0]);
      Inc(Index);
    end;
    if Event.SamplingMilliHertz <> 0 then
      SetSensorSampling(Item^.Sensor, Event.SamplingMilliHertz);
    Place(Item, Node, @IioName[0]);
  end;
  if (Event.AmbientLight <> 0) and not Item^.AmbientLight then
    Item^.AmbientLight := RegisterAmbientLightSensor(@Item^.Name[0], Node);
  LeaveLedgerOwner(PreviousOwner);
end;

procedure Report(State: PSensorState; const Event: TAbiDriverSensorEvent);
var
  Index: LongInt;
  Last: LongInt;
  Found: LongInt;
  Item: PRelaySensor;
  Name: array[0..DriverSensorNameLength - 1] of Char;
begin
  CopyText(@Name[0], @Event.Name[0], DriverSensorNameLength);
  Name[DriverSensorNameLength - 1] := #0;
  Found := SensorNamed(State, @Name[0]);
  if Found < 0 then
    Exit;
  Item := @State^.Sensors[Found];
  if Item^.Sensor = nil then
    Exit;
  Last := -1;
  for Index := 0 to DriverSensorMaximumChannels - 1 do
    if (Event.Mask and (LongWord(1) shl Index)) <> 0 then
      Last := Index;
  for Index := 0 to Last do
    if (Event.Mask and (LongWord(1) shl Index)) <> 0 then
      ReportSensorValue(Item^.Sensor, Index, Event.Values[Index], Index = Last);
  if Item^.AmbientLight and ((Event.Mask and 1) <> 0) and (Event.Values[0] >= 0) then
    ReportAmbientLight(LongWord(Event.Values[0]));
  Inc(Item^.Readings);
end;

procedure TakeSensorEvent(Relay: PRelay; const Event: TAbiDriverSensorEvent);
var
  State: PSensorState;
begin
  State := SensorOf(Relay);
  if State = nil then
    Exit;
  case Event.Kind of
    DriverSensorEventPublished: Publish(State, Event);
    DriverSensorEventReading: Report(State, Event);
  end;
end;

procedure WithdrawSensorClass(Relay: PRelay);
var
  State: PSensorState;
  Index: LongInt;
begin
  State := SensorOf(Relay);
  if State = nil then
    Exit;
  for Index := 0 to State^.Count - 1 do
  begin
    if State^.Sensors[Index].AmbientLight then
      UnregisterAmbientLightSensor(@State^.Sensors[Index].Name[0]);
    State^.Sensors[Index].AmbientLight := False;
    if State^.Sensors[Index].Sensor <> nil then
      UnregisterSensor(State^.Sensors[Index].Sensor);
    State^.Sensors[Index].Sensor := nil;
  end;
  State^.Count := 0;
end;

end.
