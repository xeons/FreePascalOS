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
  The ambient light: the latest reading of the machine's light sensor
  (a HID sensor hub's, Drivers.HidAmbientLight), for the platform state
  (CallGetPlatformState) and automatic brightness (Power.Platform).

  A sensor registers once (its name, for the Display page) and reports
  each reading in thousandths of a lux, from its device's thread; the
  readers take the last one and how old it is. One sensor: a second is
  logged and not used.
}
unit Io.AmbientLight;

{$mode objfpc}

interface

const
  AmbientLightNameLength = 32;

{ False (logged) if a sensor is already there. Node: its device node
  (a PDeviceNode, or nil): the sensor class's "als" device is on it. }
function RegisterAmbientLightSensor(Name: PChar; Node: Pointer = nil): Boolean;
{ The sensor registered as Name goes (its driver stops): no reading
  until one registers again. }
procedure UnregisterAmbientLightSensor(Name: PChar);
procedure ReportAmbientLight(MilliLux: LongWord);
function AmbientLightIsPresent: Boolean;
{ The last reading and its age in milliseconds; False if there is no
  sensor or no reading yet. }
function GetAmbientLight(out MilliLux: LongWord; out AgeMilliseconds: QWord): Boolean;
procedure GetAmbientLightName(Name: PChar; Capacity: Integer);

implementation

uses
  Runtime.Text,
  Io.Sensors,
  Kernel.Clock,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Debug.Output;

var
  Lock: TSpinLock;
  Present: Boolean = False;
  SensorName: array[0..AmbientLightNameLength - 1] of Char;
  LastMilliLux: LongWord;
  LastTime: QWord;
  HasReading: Boolean = False;
  { In the sensor class: hid-sensor-als's in_illuminance in thousandths
    of a lux (scale 0.001). }
  ClassSensor: PSensor;
  IlluminanceChannel: LongInt;

function RegisterAmbientLightSensor(Name: PChar; Node: Pointer): Boolean;
begin
  if Present then
  begin
    DebugBeginMessage;
    DebugWriteTag('light');
    DebugWrite('a second light sensor (');
    DebugWrite(Name);
    DebugWriteLine(') is not used');
    DebugEndMessage;
    Exit(False);
  end;
  InitializeSpinLock(Lock);
  CopyText(@SensorName[0], Name, AmbientLightNameLength);
  ClassSensor := RegisterSensor(Node, 'als');
  IlluminanceChannel := AddSensorChannel(ClassSensor, 'illuminance', '0.001000');
  Present := True;
  Result := True;
end;

procedure UnregisterAmbientLightSensor(Name: PChar);
var
  PreviousLevel: TPriorityLevel;
begin
  if not Present or not TextIsEqual(@SensorName[0], Name) then
    Exit;
  PreviousLevel := AcquireSpinLock(Lock);
  Present := False;
  HasReading := False;
  ReleaseSpinLock(Lock, PreviousLevel);
  UnregisterSensor(ClassSensor);
  ClassSensor := nil;
end;

procedure ReportAmbientLight(MilliLux: LongWord);
var
  PreviousLevel: TPriorityLevel;
begin
  if not Present then
    Exit;
  PreviousLevel := AcquireSpinLock(Lock);
  LastMilliLux := MilliLux;
  LastTime := UptimeMilliseconds;
  HasReading := True;
  ReleaseSpinLock(Lock, PreviousLevel);
  ReportSensorValue(ClassSensor, IlluminanceChannel, MilliLux, True);
end;

function AmbientLightIsPresent: Boolean;
begin
  Result := Present;
end;

function GetAmbientLight(out MilliLux: LongWord; out AgeMilliseconds: QWord): Boolean;
var
  PreviousLevel: TPriorityLevel;
begin
  MilliLux := 0;
  AgeMilliseconds := 0;
  if not Present then
    Exit(False);
  PreviousLevel := AcquireSpinLock(Lock);
  Result := HasReading;
  MilliLux := LastMilliLux;
  if HasReading then
    AgeMilliseconds := UptimeMilliseconds - LastTime;
  ReleaseSpinLock(Lock, PreviousLevel);
end;

procedure GetAmbientLightName(Name: PChar; Capacity: Integer);
begin
  if Present then
    CopyText(Name, @SensorName[0], Capacity)
  else if Capacity > 0 then
    Name[0] := #0;
end;

end.
