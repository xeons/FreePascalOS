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
  An ambient light sensor on a HID sensor hub over I2C (the Framework
  Laptop 16's FRMW0003 in its embedded controller): its fields found in
  the report descriptor (Drivers.HidSensors), turned on and off through
  its feature report, and its inputs turned into lux for Io.AmbientLight.

  Turning it on (as Linux's hid-sensor-hub does when the sensor is
  opened): GET_REPORT of the feature report (the hub's own values kept),
  power state D0, reporting state "all events" (each its index plus 1,
  as _hid_sensor_power_state writes them: 2 and 2 on the Framework's
  hub), the interval 250 ms,
  SET_REPORT; read back and logged:
    [light] \_SB_.I2CA.ECSH: ambient light sensor (report 3): on, every
    250 ms, state ready
  Each input report with its id is a reading; the first few and every
  change of a tenth or more are logged ("[light] 312 lux"), the rest
  only kept. Suspending turns it off (power D4 6, no events 1).

  Runs on the I2C-HID device's thread (every transfer waits).
}
unit Drivers.HidAmbientLight;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.HidFieldTable,
  Drivers.HidSensors,
  Io.HidFunctions;

type
  PHidLightSensor = ^THidLightSensor;
  THidLightSensor = record
    Sensor: TAmbientLightSensor;
    Path: PChar;
    Readings: QWord;
    LoggedMilliLux: LongWord;
    LoggedReadings: LongWord;
  end;

{ The sensor in Table, made and registered (Io.AmbientLight); nil if
  there is none. }
function CreateHidLightSensor(constref Table: THidFieldTable; Path: PChar; Node: Pointer): PHidLightSensor;
{ Power state and reporting on or off; logged. False if the feature
  report could not be read or written. }
function SetHidLightSensorPower(Fn: PHidFunction; Light: PHidLightSensor; TurnOn: Boolean): Boolean;
{ Whether an input (its id first) is the sensor's. }
function IsHidLightReport(Light: PHidLightSensor; Payload: PByte; Length: LongWord): Boolean;
procedure HandleHidLightReport(Light: PHidLightSensor; Payload: PByte; Length: LongWord);
{ Its driver stops: unregistered, freed. }
procedure FreeHidLightSensor(Light: PHidLightSensor);

implementation

uses
  Memory.KernelHeap,
  Io.AmbientLight,
  Debug.Output;

const
  ReportIntervalMilliseconds = 250;
  FeatureCapacity = 64;
  LoggedFirstReadings = 3;

function CreateHidLightSensor(constref Table: THidFieldTable; Path: PChar; Node: Pointer): PHidLightSensor;
var
  Sensor: TAmbientLightSensor;
begin
  Result := nil;
  if not FindAmbientLightSensor(Table, Sensor) then
    Exit;
  Result := PHidLightSensor(AllocateZeroedKernelMemory(SizeOf(THidLightSensor)));
  if Result = nil then
    Exit;
  Result^.Sensor := Sensor;
  Result^.Path := Path;
  if not RegisterAmbientLightSensor(Path, Node) then
  begin
    FreeKernelMemory(Result);
    Result := nil;
  end;
end;

{ The feature report into Report (its bytes after the id); its length,
  0 if it could not be read. }
function ReadFeature(Fn: PHidFunction; Light: PHidLightSensor; Report: PByte): LongWord;
var
  Raw: array[0..FeatureCapacity] of Byte;
  Length: LongWord;
  Start: LongWord;
  Index: Integer;
begin
  Result := 0;
  Length := Fn^.GetReport(Fn^.Context, HidFunctionReportFeature, Light^.Sensor.ReportId, @Raw[0], SizeOf(Raw));
  Start := 0;
  if Light^.Sensor.UsesReportIds then
    Start := 1;
  if Length <= Start then
    Exit;
  Length := Length - Start;
  if Length > FeatureCapacity then
    Length := FeatureCapacity;
  for Index := 0 to Length - 1 do
    Report[Index] := Raw[Start + Index];
  Result := Length;
end;

function WriteFeature(Fn: PHidFunction; Light: PHidLightSensor; Report: PByte; Length: LongWord): Boolean;
var
  Raw: array[0..FeatureCapacity] of Byte;
  Start: LongWord;
  Index: Integer;
begin
  Start := 0;
  if Light^.Sensor.UsesReportIds then
  begin
    Raw[0] := Light^.Sensor.ReportId;
    Start := 1;
  end;
  for Index := 0 to Length - 1 do
    Raw[Start + Index] := Report[Index];
  Result := Fn^.SetReport(Fn^.Context, HidFunctionReportFeature, Light^.Sensor.ReportId, @Raw[0], Start + Length);
end;

function SetHidLightSensorPower(Fn: PHidFunction; Light: PHidLightSensor; TurnOn: Boolean): Boolean;
var
  Report: array[0..FeatureCapacity - 1] of Byte;
  Length: LongWord;
  Index: Integer;
  Written: Boolean;
  Interval: LongInt;
  State: Word;
begin
  Length := ReadFeature(Fn, Light, @Report[0]);
  if Length = 0 then
  begin
    { The hub would not say: built from nothing. }
    Length := Light^.Sensor.FeatureBytes;
    if (Length = 0) or (Length > FeatureCapacity) then
      Length := FeatureCapacity;
    for Index := 0 to Length - 1 do
      Report[Index] := 0;
  end;
  Written := PrepareSensorFeature(Light^.Sensor, @Report[0], Length, TurnOn, ReportIntervalMilliseconds) and
    WriteFeature(Fn, Light, @Report[0], Length);
  { Read back: what the hub took. }
  Interval := -1;
  State := 0;
  if Written and (ReadFeature(Fn, Light, @Report[0]) > 0) then
  begin
    if Light^.Sensor.ReportInterval.Present then
      Interval := ReadFieldValue(Light^.Sensor.ReportInterval.Field, @Report[0], Length);
    if Light^.Sensor.FeatureSensorState.Present then
      State := SelectorOfValue(Light^.Sensor.FeatureSensorState,
        ReadFieldValue(Light^.Sensor.FeatureSensorState.Field, @Report[0], Length));
  end;
  DebugBeginMessage;
  DebugWriteTag('light');
  DebugWrite(Light^.Path);
  DebugWrite(': ambient light sensor (report ');
  DebugWriteDecimal(Light^.Sensor.ReportId);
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

function IsHidLightReport(Light: PHidLightSensor; Payload: PByte; Length: LongWord): Boolean;
begin
  Result := (Light <> nil) and (Length > 0) and
    (not Light^.Sensor.UsesReportIds or (Payload[0] = Light^.Sensor.ReportId));
end;

procedure HandleHidLightReport(Light: PHidLightSensor; Payload: PByte; Length: LongWord);
var
  Data: PByte;
  DataLength: LongWord;
  MilliLux: LongWord;
  State: Word;
  Difference: LongWord;
  Logged: Boolean;
begin
  Data := Payload;
  DataLength := Length;
  if Light^.Sensor.UsesReportIds then
  begin
    Data := Payload + 1;
    DataLength := Length - 1;
  end;
  { Every reading, whatever the sensor's state says: Linux's
    als_capture_sample takes the illuminance without looking at it (AMD's
    sensor fusion hub sends Ready as 2 with its states counted from 0,
    which reads as "not available"). }
  if not DecodeIlluminance(Light^.Sensor, Data, DataLength, MilliLux, State) then
    Exit;
  Inc(Light^.Readings);
  ReportAmbientLight(MilliLux);
  if MilliLux > Light^.LoggedMilliLux then
    Difference := MilliLux - Light^.LoggedMilliLux
  else
    Difference := Light^.LoggedMilliLux - MilliLux;
  Logged := (Light^.LoggedReadings < LoggedFirstReadings) or (Difference > Light^.LoggedMilliLux div 10 + 5000);
  if not Logged then
    Exit;
  Inc(Light^.LoggedReadings);
  Light^.LoggedMilliLux := MilliLux;
  DebugBeginMessage;
  DebugWriteTag('light');
  DebugWriteDecimal(MilliLux div 1000);
  DebugWriteLine(' lux');
  DebugEndMessage;
end;

procedure FreeHidLightSensor(Light: PHidLightSensor);
begin
  if Light = nil then
    Exit;
  UnregisterAmbientLightSensor(Light^.Path);
  FreeKernelMemory(Light);
end;

end.
