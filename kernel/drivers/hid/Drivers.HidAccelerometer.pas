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
  A 3D accelerometer (or gravity vector) on a HID sensor hub, the
  kernel build of hid-sensor-hub's (Linux's hid-sensor-accel-3d): its
  fields found in the report descriptor (Drivers.HidSensors), an IIO
  device in the sensors class ("accel_3d" or "gravity", channels
  accel_x, accel_y, accel_z, in_accel_scale from the axes' unit and
  exponent, the mount matrix and place of Io.SensorPlacement), and
  each input's axes as a reading.

  Turning it on (as Linux's _hid_sensor_power_state): GET_REPORT of the
  feature report (the hub's own values kept, its interval too: Linux
  writes one only once a client asks for a sampling frequency), power
  state D0 and reporting state "all events", SET_REPORT; read back and
  logged with its interval and sensitivity:
    [accel] \_SB_.PCI0.I2C5.SHUB: accel_3d (report 1): on, every 16 ms,
    sensitivity 0.050000, state ready
  The first few readings are logged ("[accel] x -12 y -998 z 40"), the
  rest only kept. Suspending turns it off (power D4, no events).

  Runs on the HID transport's thread (every transfer waits).
}
unit Drivers.HidAccelerometer;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.HidFieldTable,
  Drivers.HidSensors,
  Io.HidFunctions,
  Io.Sensors;

type
  PHidAccelerometer = ^THidAccelerometer;
  THidAccelerometer = record
    Sensor: TAccelerometerSensor;
    Path: PChar;
    Iio: PSensor;
    Readings: QWord;
    LoggedReadings: LongWord;
  end;

{ The accelerometer of collection Collection in Table, made and
  registered as an IIO device of Node; nil if there is none. }
function CreateHidAccelerometer(constref Table: THidFieldTable; Collection: Integer; Fn: PHidFunction;
  Node: Pointer): PHidAccelerometer;
{ Power and reporting on or off; logged. False if the feature report
  could not be written. }
function SetHidAccelerometerPower(Fn: PHidFunction; Accelerometer: PHidAccelerometer; TurnOn: Boolean): Boolean;
function IsHidAccelerometerReport(Accelerometer: PHidAccelerometer; Payload: PByte; Length: LongWord): Boolean;
procedure HandleHidAccelerometerReport(Accelerometer: PHidAccelerometer; Payload: PByte; Length: LongWord);
procedure FreeHidAccelerometer(Accelerometer: PHidAccelerometer);

implementation

uses
  Memory.KernelHeap,
  Io.DeviceNodes,
  Io.SensorPlacement,
  Debug.Output;

const
  FeatureCapacity = 64;
  LoggedFirstReadings = 3;
  AxisNames: array[0..AccelerometerAxes - 1] of PChar = ('accel_x', 'accel_y', 'accel_z');

function CreateHidAccelerometer(constref Table: THidFieldTable; Collection: Integer; Fn: PHidFunction;
  Node: Pointer): PHidAccelerometer;
var
  Sensor: TAccelerometerSensor;
  Scale: array[0..23] of Char;
  Axis: Integer;
begin
  Result := nil;
  if not FindAccelerometer(Table, Collection, Sensor) then
    Exit;
  Result := PHidAccelerometer(AllocateZeroedKernelMemory(SizeOf(THidAccelerometer)));
  if Result = nil then
    Exit;
  Result^.Sensor := Sensor;
  Result^.Path := @Fn^.Location[0];
  Result^.Iio := RegisterSensor(PDeviceNode(Node), SensorIioName(Sensor.Usage));
  if Result^.Iio = nil then
  begin
    FreeKernelMemory(Result);
    Exit(nil);
  end;
  FormatScaleNano(Sensor.ScaleWhole, Sensor.ScaleNano, @Scale[0], SizeOf(Scale));
  for Axis := 0 to AccelerometerAxes - 1 do
    AddSensorChannel(Result^.Iio, AxisNames[Axis], @Scale[0]);
  PlaceHidAccelerometer(Result^.Iio, Fn, Sensor.Usage);
end;

function ReadFeature(Fn: PHidFunction; Accelerometer: PHidAccelerometer; Report: PByte): LongWord;
var
  Raw: array[0..FeatureCapacity] of Byte;
  Length: LongWord;
  Start: LongWord;
  Index: Integer;
begin
  Result := 0;
  Length := Fn^.GetReport(Fn^.Context, HidFunctionReportFeature, Accelerometer^.Sensor.Common.FeatureId, @Raw[0],
    SizeOf(Raw));
  Start := Ord(Accelerometer^.Sensor.Common.UsesReportIds);
  if Length <= Start then
    Exit;
  Length := Length - Start;
  if Length > FeatureCapacity then
    Length := FeatureCapacity;
  for Index := 0 to Length - 1 do
    Report[Index] := Raw[Start + Index];
  Result := Length;
end;

function WriteFeature(Fn: PHidFunction; Accelerometer: PHidAccelerometer; Report: PByte; Length: LongWord): Boolean;
var
  Raw: array[0..FeatureCapacity] of Byte;
  Start: LongWord;
  Index: Integer;
begin
  Start := 0;
  if Accelerometer^.Sensor.Common.UsesReportIds then
  begin
    Raw[0] := Accelerometer^.Sensor.Common.FeatureId;
    Start := 1;
  end;
  for Index := 0 to Length - 1 do
    Raw[Start + Index] := Report[Index];
  Result := Fn^.SetReport(Fn^.Context, HidFunctionReportFeature, Accelerometer^.Sensor.Common.FeatureId, @Raw[0],
    Start + Length);
end;

procedure WriteMicro(Value: Int64);
var
  Fraction: Int64;
begin
  if Value < 0 then
  begin
    DebugWrite('-');
    Value := -Value;
  end;
  DebugWriteDecimal(QWord(Value div 1000000));
  DebugWrite('.');
  Fraction := Value mod 1000000;
  if Fraction < 100000 then
    DebugWrite('0');
  if Fraction < 10000 then
    DebugWrite('0');
  if Fraction < 1000 then
    DebugWrite('0');
  if Fraction < 100 then
    DebugWrite('0');
  if Fraction < 10 then
    DebugWrite('0');
  DebugWriteDecimal(QWord(Fraction));
end;

function SetHidAccelerometerPower(Fn: PHidFunction; Accelerometer: PHidAccelerometer; TurnOn: Boolean): Boolean;
var
  Report: array[0..FeatureCapacity - 1] of Byte;
  Length: LongWord;
  Index: Integer;
  Written: Boolean;
  Interval: LongInt;
  Sensitivity: LongInt;
  State: Word;
  Common: TSensorCommonFields;
begin
  Common := Accelerometer^.Sensor.Common;
  Length := ReadFeature(Fn, Accelerometer, @Report[0]);
  if Length = 0 then
  begin
    { The hub would not say: built from nothing. }
    Length := Common.FeatureBytes;
    if (Length = 0) or (Length > FeatureCapacity) then
      Length := FeatureCapacity;
    for Index := 0 to Length - 1 do
      Report[Index] := 0;
  end;
  Written := PrepareCommonFeature(Common, @Report[0], Length, TurnOn, 0) and
    WriteFeature(Fn, Accelerometer, @Report[0], Length);
  Interval := -1;
  Sensitivity := -1;
  State := 0;
  if Written and (ReadFeature(Fn, Accelerometer, @Report[0]) > 0) then
  begin
    if Common.ReportInterval.Present then
    begin
      Interval := ReadFieldValue(Common.ReportInterval.Field, @Report[0], Length);
      if Interval > 0 then
        SetSensorSampling(Accelerometer^.Iio, LongWord(1000000 div Interval))
      else
        SetSensorSampling(Accelerometer^.Iio, 0);
    end;
    if Common.SensitivityAbsolute.Present then
      Sensitivity := ReadFieldValue(Common.SensitivityAbsolute.Field, @Report[0], Length);
    if Common.FeatureSensorState.Present then
      State := SelectorOfValue(Common.FeatureSensorState,
        ReadFieldValue(Common.FeatureSensorState.Field, @Report[0], Length));
  end;
  DebugBeginMessage;
  DebugWriteTag('accel');
  DebugWrite(Accelerometer^.Path);
  DebugWrite(': ');
  DebugWrite(SensorIioName(Accelerometer^.Sensor.Usage));
  DebugWrite(' (report ');
  DebugWriteDecimal(Common.ReportId);
  DebugWrite('): ');
  if not Written then
    DebugWriteLine('FAILED to set its power state')
  else
  begin
    if TurnOn then
      DebugWrite('on')
    else
      DebugWrite('off');
    if TurnOn and (Interval >= 0) then
    begin
      DebugWrite(', every ');
      DebugWriteDecimal(LongWord(Interval));
      DebugWrite(' ms');
    end;
    if TurnOn and (Sensitivity >= 0) then
    begin
      DebugWrite(', sensitivity ');
      WriteMicro(SensitivityMicro(Common.SensitivityAbsolute, LongWord(Sensitivity)));
    end;
    if State <> 0 then
    begin
      DebugWrite(', state ');
      DebugWrite(SensorStateName(State));
    end;
    DebugWriteLine('');
  end;
  DebugEndMessage;
  Result := Written;
end;

function IsHidAccelerometerReport(Accelerometer: PHidAccelerometer; Payload: PByte; Length: LongWord): Boolean;
begin
  Result := (Accelerometer <> nil) and (Length > 0) and
    (not Accelerometer^.Sensor.Common.UsesReportIds or (Payload[0] = Accelerometer^.Sensor.Common.ReportId));
end;

procedure HandleHidAccelerometerReport(Accelerometer: PHidAccelerometer; Payload: PByte; Length: LongWord);
var
  Data: PByte;
  DataLength: LongWord;
  Values: TAccelerationValues;
  State: Word;
  Axis: Integer;
begin
  Data := Payload;
  DataLength := Length;
  if Accelerometer^.Sensor.Common.UsesReportIds then
  begin
    Data := Payload + 1;
    DataLength := Length - 1;
  end;
  { Every reading, whatever the sensor's state says: Linux's
    accel_3d_capture_sample takes the axes without looking at it (a hub
    counting its states from 1, as hubs made for Windows do, would
    otherwise read as "not available" and never be heard). }
  if not DecodeAcceleration(Accelerometer^.Sensor, Data, DataLength, Values, State) then
    Exit;
  Inc(Accelerometer^.Readings);
  for Axis := 0 to AccelerometerAxes - 1 do
    ReportSensorValue(Accelerometer^.Iio, Axis, Values[Axis], Axis = AccelerometerAxes - 1);
  if Accelerometer^.LoggedReadings >= LoggedFirstReadings then
    Exit;
  Inc(Accelerometer^.LoggedReadings);
  DebugBeginMessage;
  DebugWriteTag('accel');
  DebugWrite('x ');
  DebugWriteSignedDecimal(Values[0]);
  DebugWrite(' y ');
  DebugWriteSignedDecimal(Values[1]);
  DebugWrite(' z ');
  DebugWriteSignedDecimal(Values[2]);
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure FreeHidAccelerometer(Accelerometer: PHidAccelerometer);
begin
  if Accelerometer = nil then
    Exit;
  UnregisterSensor(Accelerometer^.Iio);
  FreeKernelMemory(Accelerometer);
end;

end.
