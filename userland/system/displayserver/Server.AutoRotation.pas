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
  Turning the first screen with the device: a convertible folded into a
  tablet turns its picture (and its touchscreen) to the way it is held,
  as iio-sensor-proxy and the desktop do on Linux.

  The orientation comes from the display's accelerometer in the sensors
  class (an IIO device with accel_x/y/z channels, the HID hub's
  "accel_3d" or an I2C chip's, or a "gravity" vector, whose label is not
  "accel-base": Linux's readers take an unlabelled one for the
  display's): its raw axes times in_accel_scale, turned by its
  in_accel_mount_matrix (a gravity vector's in_gravity_*, as Linux
  names IIO_GRAVITY's), then iio-sensor-proxy's thresholds and
  hysteresis (shared/SensorOrientation). It is read every
  PollMilliseconds, only while the device is a tablet (the tablet-mode
  switch, Linux's SW_TABLET_MODE: intel-vbtn's VGBS) and the rotation
  is not locked; a laptop opened again goes back to normal. With an
  accelerometer of the base too ("accel-base") the hinge angle is
  worked out and logged when it moves by HingeLogStep degrees.

  The rotation lock (Display/RotationLock in the system's settings; the
  Settings app's Display page, RequestSetRotationLock, the rotate-lock
  key) keeps the picture as it is.
}
unit Server.AutoRotation;

{$mode objfpc}{$H+}

interface

{ Finds the accelerometers, reads the lock; logged. }
procedure StartAutoRotation;
{ The tablet-mode switch moved (an input event). }
procedure TabletModeSwitched(InTablet: Boolean);
{ How long the loop may wait (milliseconds, or InfiniteWait). }
function AutoRotationWaitTime: Int64;
{ Reads the accelerometer when due and turns the screen. }
procedure StepAutoRotation;
procedure SetRotationLock(Lock: Boolean);
function RotationLocked: Boolean;
{ The rotate-lock key. }
procedure ToggleRotationLock;
{ Whether the first screen can turn by itself (it has an accelerometer). }
function CanAutoRotate: Boolean;
{ A line for the log: what turns the screen, and how it stands. }
function DescribeAutoRotation: string;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Streams,
  Sys.Time,
  Sys.ClassDevices,
  SensorOrientation,
  Server.Rotation,
  Server.Screen,
  Server.Modes;

const
  PollMilliseconds = 250;
  { No accelerometer yet (its driver may start after the server): looked
    for again this often while in tablet mode. }
  SearchMilliseconds = 5000;
  HingeLogStep = 10;

type
  TAccelerometer = record
    Found: Boolean;
    Device: TClassDeviceInfo;
    { Its axes' attributes: "in_accel_" (accel_3d) or "in_gravity_"
      (gravity, IIO_GRAVITY's in_gravity_x_raw). }
    Prefix: string;
    Scale: Double;
    Matrix: TMountMatrix;
  end;

var
  DisplaySensor: TAccelerometer;
  BaseSensor: TAccelerometer;
  InTabletMode: Boolean;
  Locked: Boolean;
  Orientation: TDeviceOrientation = OrientationUndefined;
  NextPoll: QWord;
  NextSearch: QWord;
  LoggedHinge: Double = -1000;

procedure Say(const Text: string);
begin
  WriteString(StandardOutput, 'displayserver: ' + Text + #10);
  FlushStream(StandardOutput);
end;

function ParseScale(const Text: string): Double;
var
  Code: Integer;
begin
  Val(Text, Result, Code);
  if (Code <> 0) or (Result <= 0) then
    Result := 1;
end;

function AxesPrefix(constref Device: TClassDeviceInfo): string;
begin
  if ClassAttributeText(Device, 'name') = 'gravity' then
    Result := 'in_gravity_'
  else
    Result := 'in_accel_';
end;

procedure TakeSensor(var Sensor: TAccelerometer; constref Device: TClassDeviceInfo);
begin
  Sensor.Found := True;
  Sensor.Device := Device;
  Sensor.Prefix := AxesPrefix(Device);
  Sensor.Scale := ParseScale(ClassAttributeText(Device, Sensor.Prefix + 'scale'));
  if not ParseMountMatrix(ClassAttributeText(Device, Sensor.Prefix + 'mount_matrix'), Sensor.Matrix) then
    Sensor.Matrix := IdentityMountMatrix;
end;

function SensorText(constref Sensor: TAccelerometer): string;
begin
  Result := Format('%s (%s, scale %s, mount matrix %s from %s)', [Sensor.Device.Name,
    ClassAttributeText(Sensor.Device, 'name'), ClassAttributeText(Sensor.Device, Sensor.Prefix + 'scale'),
    FormatMountMatrix(Sensor.Matrix), ClassAttributeText(Sensor.Device, 'mount_matrix_source')]);
end;

procedure FindSensors(Quiet: Boolean);
var
  Devices: TClassDeviceArray;
  Index: Integer;
  Name: string;
  Place: string;
begin
  DisplaySensor.Found := False;
  BaseSensor.Found := False;
  Devices := ListClassDevices(DeviceClassSensor, 0, True);
  for Index := 0 to High(Devices) do
  begin
    Name := ClassAttributeText(Devices[Index], 'name');
    { Any device with accelerometer axes, as iio-sensor-proxy takes
      them (the HID sensor hub's "accel_3d", bmc150's "BMA250E",
      kxcjk-1013's "i2c-KIOX000A:00", ...); a gravity vector by its
      own channels. }
    if not HasClassAttribute(Devices[Index], AxesPrefix(Devices[Index]) + 'x_raw') then
      Continue;
    Place := ClassAttributeText(Devices[Index], 'label');
    if Place = 'accel-base' then
    begin
      if not BaseSensor.Found then
        TakeSensor(BaseSensor, Devices[Index]);
    end
    { A gravity vector only when there is no accelerometer. }
    else if not DisplaySensor.Found or ((Name <> 'gravity') and
            (ClassAttributeText(DisplaySensor.Device, 'name') = 'gravity')) then
      TakeSensor(DisplaySensor, Devices[Index]);
  end;
  if Quiet then
    Exit;
  if DisplaySensor.Found then
    Say('the display''s accelerometer: ' + SensorText(DisplaySensor))
  else
    Say('no display accelerometer: the screen does not turn by itself');
  if BaseSensor.Found then
    Say('the base''s accelerometer: ' + SensorText(BaseSensor));
end;

function ReadingOf(var Sensor: TAccelerometer; out Reading: TSensorVector): Boolean;
begin
  Result := ReadClassAttributes(Sensor.Device) = ErrorNone;
  if not Result then
  begin
    Sensor.Found := False;
    Exit;
  end;
  Reading := AccelerationOf(ClassAttributeInteger(Sensor.Device, Sensor.Prefix + 'x_raw', 0),
    ClassAttributeInteger(Sensor.Device, Sensor.Prefix + 'y_raw', 0),
    ClassAttributeInteger(Sensor.Device, Sensor.Prefix + 'z_raw', 0),
    Sensor.Scale, Sensor.Matrix);
end;

function RotationFor(Value: TDeviceOrientation): TScreenRotation;
begin
  case Value of
    OrientationLeftUp: Result := RotationLeftUp;
    OrientationRightUp: Result := RotationRightUp;
    OrientationBottomUp: Result := RotationBottomUp;
  else
    Result := RotationNormal;
  end;
end;

procedure Turn(Rotation: TScreenRotation; const Why: string);
var
  Error: LongInt;
begin
  if (ScreenCount = 0) or (Screens[0].Rotation = Rotation) then
    Exit;
  Error := ChangeRotation(@Screens[0], Rotation);
  if Error = ErrorNone then
    Say(Format('display 0 turned %s (%s): %dx%d', [RotationName(Rotation), Why, ScreenWidth(@Screens[0]),
      ScreenHeight(@Screens[0])]))
  else
    Say(Format('display 0 cannot turn %s: error %d', [RotationName(Rotation), Error]));
end;

function Following: Boolean;
begin
  Result := InTabletMode and not Locked and (ScreenCount > 0);
end;

procedure StartAutoRotation;
begin
  FindSensors(False);
  NextSearch := UptimeMilliseconds + SearchMilliseconds;
end;

procedure TabletModeSwitched(InTablet: Boolean);
begin
  if InTablet = InTabletMode then
    Exit;
  InTabletMode := InTablet;
  if InTablet then
  begin
    if Locked then
      Say('tablet mode, rotation locked')
    else
      Say('tablet mode: the screen follows the device');
    if not DisplaySensor.Found then
      FindSensors(False);
    Orientation := OrientationUndefined;
    NextPoll := 0;
  end
  else
  begin
    Say('laptop mode');
    { A laptop's screen stands as built, whatever the lock. }
    Turn(RotationNormal, 'laptop mode');
    Orientation := OrientationUndefined;
  end;
end;

function AutoRotationWaitTime: Int64;
var
  Now: QWord;
  Due: QWord;
begin
  if not Following then
    Exit(InfiniteWait);
  if DisplaySensor.Found then
    Due := NextPoll
  else
    Due := NextSearch;
  Now := UptimeMilliseconds;
  if Due <= Now then
    Exit(0);
  Result := Int64(Due - Now);
end;

procedure LogHinge(const Display: TSensorVector);
var
  Base: TSensorVector;
  Angle: Double;
begin
  if not BaseSensor.Found or not ReadingOf(BaseSensor, Base) then
    Exit;
  Angle := HingeAngle(Base, Display);
  if (Angle < 0) or (Abs(Angle - LoggedHinge) < HingeLogStep) then
    Exit;
  LoggedHinge := Angle;
  Say(Format('hinge at %d degrees', [Round(Angle)]));
end;

procedure StepAutoRotation;
var
  Now: QWord;
  Reading: TSensorVector;
  Next: TDeviceOrientation;
begin
  if not Following then
    Exit;
  Now := UptimeMilliseconds;
  if not DisplaySensor.Found then
  begin
    if Now < NextSearch then
      Exit;
    NextSearch := Now + SearchMilliseconds;
    FindSensors(True);
    if not DisplaySensor.Found then
      Exit;
    Say('the display''s accelerometer: ' + SensorText(DisplaySensor));
  end;
  if Now < NextPoll then
    Exit;
  NextPoll := Now + PollMilliseconds;
  if not ReadingOf(DisplaySensor, Reading) then
  begin
    Say('the display''s accelerometer went');
    Exit;
  end;
  LogHinge(Reading);
  Next := OrientationFor(Orientation, Reading);
  if Next = Orientation then
    Exit;
  Orientation := Next;
  if Next <> OrientationUndefined then
    Turn(RotationFor(Next), Format('held %s: %.1f, %.1f, %.1f m/s^2', [OrientationNames[Next], Reading.X, Reading.Y,
      Reading.Z]));
end;

procedure SetRotationLock(Lock: Boolean);
begin
  if Lock = Locked then
    Exit;
  Locked := Lock;
  if Locked then
    Say('rotation locked')
  else
  begin
    Say('rotation unlocked');
    Orientation := OrientationUndefined;
    NextPoll := 0;
  end;
end;

function RotationLocked: Boolean;
begin
  Result := Locked;
end;

procedure ToggleRotationLock;
begin
  SetRotationLock(not Locked);
end;

function CanAutoRotate: Boolean;
begin
  Result := DisplaySensor.Found;
end;

function DescribeAutoRotation: string;
begin
  if DisplaySensor.Found then
    Result := 'turns with ' + DisplaySensor.Device.Name + ' in tablet mode'
  else
    Result := 'no accelerometer';
  if Locked then
    Result := Result + ', rotation locked';
end;

end.
