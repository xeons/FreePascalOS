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
  A sensor published by a user-mode driver (U4: the HID sensor hub's
  ambient light sensor): registered with Io.Sensors (an IIO device,
  "iio:deviceN") when the driver publishes it (DriverSensorEventPublished:
  its name, channels and sampling), and, for an ambient light sensor,
  with Io.AmbientLight too (the automatic brightness reads it there).
  Each reading (DriverSensorEventReading) goes to both.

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
  Io.Sensors,
  Io.AmbientLight;

type
  PSensorState = ^TSensorState;
  TSensorState = record
    Relay: PRelay;
    Sensor: PSensor;
    AmbientLight: Boolean;
    Name: array[0..DriverSensorNameLength - 1] of Char;
    Readings: QWord;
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

procedure Publish(State: PSensorState; const Event: TAbiDriverSensorEvent);
var
  PreviousOwner: TLedgerOwner;
  Index: LongWord;
  Count: LongWord;
  Name: array[0..DriverSensorNameLength - 1] of Char;
  Scale: array[0..15] of Char;
begin
  if State^.Sensor <> nil then
  begin
    { A new instance of the driver: the sensor carries on. }
    if Event.SamplingMilliHertz <> 0 then
      SetSensorSampling(State^.Sensor, Event.SamplingMilliHertz);
    Exit;
  end;
  CopyText(@State^.Name[0], @Event.Name[0], DriverSensorNameLength);
  State^.Name[DriverSensorNameLength - 1] := #0;
  PreviousOwner := EnterLedgerOwner(LedgerOwnerKernel);
  State^.Sensor := RegisterSensor(FindDeviceNode(State^.Relay^.NodeId), @State^.Name[0]);
  if State^.Sensor <> nil then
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
      AddSensorChannel(State^.Sensor, @Name[0], @Scale[0]);
      Inc(Index);
    end;
    if Event.SamplingMilliHertz <> 0 then
      SetSensorSampling(State^.Sensor, Event.SamplingMilliHertz);
  end;
  if (Event.AmbientLight <> 0) and not State^.AmbientLight then
    State^.AmbientLight := RegisterAmbientLightSensor(@State^.Name[0], FindDeviceNode(State^.Relay^.NodeId));
  LeaveLedgerOwner(PreviousOwner);
end;

procedure Report(State: PSensorState; const Event: TAbiDriverSensorEvent);
var
  Index: LongInt;
  Last: LongInt;
begin
  if State^.Sensor = nil then
    Exit;
  Last := -1;
  for Index := 0 to DriverSensorMaximumChannels - 1 do
    if (Event.Mask and (LongWord(1) shl Index)) <> 0 then
      Last := Index;
  for Index := 0 to Last do
    if (Event.Mask and (LongWord(1) shl Index)) <> 0 then
      ReportSensorValue(State^.Sensor, Index, Event.Values[Index], Index = Last);
  if State^.AmbientLight and ((Event.Mask and 1) <> 0) and (Event.Values[0] >= 0) then
    ReportAmbientLight(LongWord(Event.Values[0]));
  Inc(State^.Readings);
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
begin
  State := SensorOf(Relay);
  if State = nil then
    Exit;
  if State^.AmbientLight then
    UnregisterAmbientLightSensor(@State^.Name[0]);
  State^.AmbientLight := False;
  if State^.Sensor <> nil then
    UnregisterSensor(State^.Sensor);
  State^.Sensor := nil;
end;

end.
