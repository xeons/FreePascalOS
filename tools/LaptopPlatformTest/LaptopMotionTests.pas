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
  Motion sensors: a HID sensor hub's 3D accelerometer and its scale
  (Drivers.HidSensors, after Linux's hid-sensor-hub, hid-sensor-accel-3d
  and hid-sensors' attributes), the mount matrix's text, the screen's
  orientation with its thresholds and hysteresis and the hinge angle
  (SensorOrientation), and the display server's turned screen
  (Server.Rotation: the picture's pixels on the panel, a touchscreen's
  position across the turned picture).

  The descriptors are built here, item by item, laid out as a
  convertible's sensor hub lays its sensors out (an accelerometer in a
  physical collection with no application around it, a custom sensor
  after it; an accelerometer in an application collection with a unit
  of m/s^2; a gravity vector), not copied from a machine.
}
unit LaptopMotionTests;

{$mode objfpc}{$H+}

interface

procedure TestMotionSensors;

implementation

uses
  SysUtils,
  Math,
  Drivers.HidFieldTable,
  Drivers.HidSensors,
  Io.SensorMountMatrix,
  Io.SwitchStates,
  SensorOrientation,
  Drawing.Rectangles,
  Server.Rotation,
  LaptopTestChecks;

type
  TDescriptorBuilder = record
    Bytes: array of Byte;
  end;

procedure Emit(var Builder: TDescriptorBuilder; const Items: array of Byte);
var
  Index: Integer;
  Start: Integer;
begin
  Start := Length(Builder.Bytes);
  SetLength(Builder.Bytes, Start + Length(Items));
  for Index := 0 to High(Items) do
    Builder.Bytes[Start + Index] := Items[Index];
end;

{ A usage on the sensor page (16 bits). }
procedure Usage(var Builder: TDescriptorBuilder; Value: Word);
begin
  Emit(Builder, [$0A, Byte(Value), Byte(Value shr 8)]);
end;

{ A named array property: the property's usage, a logical collection of
  Count selectors from First, one 8-bit field (Main: $B1 feature, $81
  input). }
procedure NamedArray(var Builder: TDescriptorBuilder; Property_, First: Word; Count: Integer; Main: Byte);
var
  Index: Integer;
begin
  Usage(Builder, Property_);
  Emit(Builder, [$15, $00, $25, Byte(Count - 1), $75, $08, $95, $01, $A1, $02]);
  for Index := 0 to Count - 1 do
    Usage(Builder, First + Index);
  Emit(Builder, [Main, $00, $C0]);
end;

{ A 16-bit signed variable field with unit exponent Exponent (a nibble). }
procedure SignedValue(var Builder: TDescriptorBuilder; Value: Word; Exponent: Byte; Main: Byte);
begin
  Usage(Builder, Value);
  Emit(Builder, [$16, $01, $80, $26, $FF, $7F, $75, $10, $95, $01, $55, Exponent, Main, $02]);
end;

procedure CommonFeatures(var Builder: TDescriptorBuilder; DataUsage: Word; Exponent: Byte);
begin
  NamedArray(Builder, $0309, $0830, 3, $B1);
  NamedArray(Builder, $0316, $0840, 6, $B1);
  NamedArray(Builder, $0319, $0850, 6, $B1);
  NamedArray(Builder, $0201, $0800, 7, $B1);
  { The report interval: 32 bits, milliseconds. }
  Usage(Builder, $030E);
  Emit(Builder, [$15, $00, $27, $FF, $FF, $FF, $FF, $75, $20, $95, $01, $55, $00, $B1, $02]);
  { Sensitivity (absolute, by the data field's modifier), maximum,
    minimum. }
  Usage(Builder, $1000 or DataUsage);
  Emit(Builder, [$15, $00, $26, $FF, $FF, $75, $10, $95, $01, $55, Exponent, $B1, $02]);
  SignedValue(Builder, $2000 or DataUsage, Exponent, $B1);
  SignedValue(Builder, $3000 or DataUsage, Exponent, $B1);
end;

procedure CommonInputs(var Builder: TDescriptorBuilder);
begin
  NamedArray(Builder, $0201, $0800, 7, $81);
  NamedArray(Builder, $0202, $0810, 6, $81);
end;

{ The convertible's layout: report 1 an accelerometer in a physical
  collection (axes in thousandths of g), report 2 a custom sensor. }
function ConvertibleHub: TDescriptorBuilder;
var
  Builder: TDescriptorBuilder;
begin
  Builder.Bytes := nil;
  Emit(Builder, [$05, $20, $09, $73, $A1, $00, $85, $01, $05, $20]);
  CommonFeatures(Builder, $0452, $0D);
  CommonInputs(Builder);
  SignedValue(Builder, $0453, $0D, $81);
  SignedValue(Builder, $0454, $0D, $81);
  SignedValue(Builder, $0455, $0D, $81);
  Emit(Builder, [$C0]);
  Emit(Builder, [$05, $20, $09, $E1, $A1, $01, $85, $02, $05, $20]);
  CommonFeatures(Builder, $0544, $0D);
  CommonInputs(Builder);
  SignedValue(Builder, $0544, $0D, $81);
  SignedValue(Builder, $0545, $0D, $81);
  Emit(Builder, [$C0]);
  Result := Builder;
end;

{ An application collection with the unit 11E0h (the value Linux's
  HID_USAGE_SENSOR_UNITS_METERS_PER_SEC_SQRD compares the Unit item
  with) and exponent -2, and a gravity vector. }
function MetricHub: TDescriptorBuilder;
var
  Builder: TDescriptorBuilder;
begin
  Builder.Bytes := nil;
  Emit(Builder, [$05, $20, $09, $73, $A1, $01, $85, $05, $05, $20]);
  CommonFeatures(Builder, $0452, $0E);
  CommonInputs(Builder);
  Emit(Builder, [$66, $E0, $11]);
  SignedValue(Builder, $0453, $0E, $81);
  SignedValue(Builder, $0454, $0E, $81);
  SignedValue(Builder, $0455, $0E, $81);
  Emit(Builder, [$66, $00, $00]);
  Emit(Builder, [$C0]);
  Emit(Builder, [$05, $20, $09, $7B, $A1, $01, $85, $06, $05, $20]);
  CommonFeatures(Builder, $0452, $0D);
  CommonInputs(Builder);
  SignedValue(Builder, $0453, $0D, $81);
  SignedValue(Builder, $0454, $0D, $81);
  SignedValue(Builder, $0455, $0D, $81);
  Emit(Builder, [$C0]);
  Result := Builder;
end;

function BuildTable(const Builder: TDescriptorBuilder; Table: PHidFieldTable): Boolean;
begin
  Result := BuildHidFieldTable(@Builder.Bytes[0], Length(Builder.Bytes), Table^);
end;

procedure TestConvertibleHub;
var
  Table: PHidFieldTable;
  List: THidSensorCollections;
  Sensor: TAccelerometerSensor;
  Other: TAccelerometerSensor;
  Light: TAmbientLightSensor;
  Report: array[0..31] of Byte;
  Values: TAccelerationValues;
  State: Word;
  Text: array[0..31] of Char;
begin
  New(Table);
  Check(BuildTable(ConvertibleHub, Table), 'the convertible''s hub descriptor parses');
  CheckNumber(ListHidSensorCollections(Table^, List), 2, 'two sensor collections (accelerometer, custom)');
  CheckNumber(List.Items[0].Usage, SensorTypeAccelerometer3D, 'the first is a 3D accelerometer');
  CheckNumber(List.Items[0].Kind, HidCollectionPhysical, 'in a physical collection');
  CheckNumber(List.Items[1].Usage, SensorTypeOtherCustom, 'the second a custom sensor');
  Check(StrComp(SensorIioName(List.Items[0].Usage), 'accel_3d') = 0, 'IIO''s name for it: accel_3d');
  Check(not FindAmbientLightSensor(Table^, Light), 'no light sensor');
  Check(HasDrivenHidSensor(Table^), 'a sensor the driver takes');
  Check(not FindAccelerometer(Table^, List.Items[1].Collection, Other), 'the custom sensor is no accelerometer');
  Check(FindAccelerometer(Table^, List.Items[0].Collection, Sensor), 'the accelerometer''s fields');
  CheckNumber(Sensor.Common.ReportId, 1, 'its report id');
  CheckNumber(Sensor.Common.FeatureId, 1, 'its feature report''s id');
  CheckNumber(Sensor.Common.FeatureBytes, 14, 'feature report bytes');
  CheckNumber(Sensor.Common.InputBytes, 8, 'input report bytes');
  CheckNumber(Sensor.Common.ReportingState.Field.BitOffset, 8, 'reporting state at bit 8');
  CheckNumber(Sensor.Common.PowerState.Field.BitOffset, 16, 'power state at bit 16');
  CheckNumber(Sensor.Common.ReportInterval.Field.BitOffset, 32, 'report interval at bit 32');
  Check(Sensor.Common.SensitivityAbsolute.Present, 'its sensitivity: the acceleration''s absolute one');
  CheckNumber(Sensor.Common.SensitivityAbsolute.Field.BitOffset, 64, 'sensitivity at bit 64');
  Check(not Sensor.Common.SensitivityRelative.Present, 'no relative sensitivity');
  CheckNumber(Sensor.Axes[0].Field.BitOffset, 16, 'x at bit 16 of the input');
  CheckNumber(Sensor.Axes[2].Field.BitOffset, 48, 'z at bit 48');
  CheckNumber(Sensor.Axes[0].Field.UnitExponent, -3, 'axes in thousandths');
  { g with exponent -3: 9.80665 / 1000. }
  CheckNumber(Sensor.ScaleWhole, 0, 'scale: no whole part');
  CheckNumber(Sensor.ScaleNano, 9806650, 'scale: 0.009806650 m/s^2');
  FormatScaleNano(Sensor.ScaleWhole, Sensor.ScaleNano, @Text[0], SizeOf(Text));
  Check(StrComp(@Text[0], '0.009806650') = 0, 'in_accel_scale reads 0.009806650 (' + StrPas(@Text[0]) + ')');
  CheckNumber(SensitivityMicro(Sensor.Common.SensitivityAbsolute, 50), 50000, 'sensitivity 50: 0.05 g');
  { Turning it on: D0 and all events as Linux writes them (the index
    plus 1: the hub's logical minimum is 0, Linux takes 1), the hub's
    interval kept. }
  FillChar(Report, SizeOf(Report), 0);
  Report[2] := 5;
  Report[4] := 16;
  Check(PrepareCommonFeature(Sensor.Common, @Report[0], 14, True, 0), 'turning it on changes the report');
  CheckNumber(Report[1], 2, 'reporting state: all events (index 1, plus 1)');
  CheckNumber(Report[2], 2, 'power state: D0 (index 1, plus 1)');
  CheckNumber(Report[4], 16, 'the hub''s interval kept');
  Check(PrepareCommonFeature(Sensor.Common, @Report[0], 14, False, 0), 'turning it off');
  CheckNumber(Report[1], 1, 'reporting state: no events (index 0, plus 1)');
  CheckNumber(Report[2], 6, 'power state: D4 (index 5, plus 1: past the maximum, as Linux writes it)');
  { An input: ready, data updated, x -12, y -998, z 40 (thousandths
    of g): upright. }
  FillChar(Report, SizeOf(Report), 0);
  Report[0] := 1;
  Report[1] := 1;
  Report[2] := Byte(Word(-12) and $FF);
  Report[3] := Byte(Word(-12) shr 8);
  Report[4] := Byte(Word(-998) and $FF);
  Report[5] := Byte(Word(-998) shr 8);
  Report[6] := 40;
  Check(DecodeAcceleration(Sensor, @Report[0], 8, Values, State), 'an input decodes');
  CheckNumber(Values[0], -12, 'x, sign extended');
  CheckNumber(Values[1], -998, 'y');
  CheckNumber(Values[2], 40, 'z');
  CheckNumber(State, SensorStateReady, 'the sensor is ready');
  Check(not DecodeAcceleration(Sensor, @Report[0], 7, Values, State), 'a short input is refused');
  Dispose(Table);
end;

procedure TestMetricHub;
var
  Table: PHidFieldTable;
  List: THidSensorCollections;
  Sensor: TAccelerometerSensor;
  Gravity: TAccelerometerSensor;
  Text: array[0..31] of Char;
begin
  New(Table);
  Check(BuildTable(MetricHub, Table), 'the metric hub descriptor parses');
  CheckNumber(ListHidSensorCollections(Table^, List), 2, 'an accelerometer and a gravity vector');
  Check(FindAccelerometer(Table^, List.Items[0].Collection, Sensor), 'the accelerometer');
  CheckNumber(Sensor.Common.ReportId, 5, 'report 5');
  CheckNumber(Sensor.Axes[0].Field.UnitCode, SensorUnitsMetersPerSecondSquared, 'unit m/s^2');
  CheckNumber(Sensor.ScaleWhole, 0, 'm/s^2 with exponent -2: whole 0');
  CheckNumber(Sensor.ScaleNano, 10000000, 'and 0.01');
  Check(FindAccelerometer(Table^, List.Items[1].Collection, Gravity), 'the gravity vector, driven alike');
  CheckNumber(Gravity.Usage, SensorTypeGravityVector, 'its usage');
  Check(StrComp(SensorIioName(Gravity.Usage), 'gravity') = 0, 'IIO''s name: gravity');
  Check((StrComp(SensorAxisName(Gravity.Usage, 0), 'gravity_x') = 0) and
    (StrComp(SensorAxisName(Gravity.Usage, 2), 'gravity_z') = 0), 'its axes IIO_GRAVITY''s: gravity_x to gravity_z');
  Check(StrComp(SensorAxisName(Sensor.Usage, 1), 'accel_y') = 0, 'an accelerometer''s IIO_ACCEL''s: accel_y');
  CheckNumber(Gravity.Common.ReportId, 6, 'report 6');
  { adjust_exponent_nano's own examples. }
  HidSensorScale(SensorTypeAccelerometer3D, SensorUnitsG, 2, Sensor.ScaleWhole, Sensor.ScaleNano);
  CheckNumber(Sensor.ScaleWhole, 980, '9.80665 exp 2: 980');
  CheckNumber(Sensor.ScaleNano, 665000000, 'and .665000000');
  HidSensorScale(SensorTypeAccelerometer3D, SensorUnitsG, -2, Sensor.ScaleWhole, Sensor.ScaleNano);
  CheckNumber(Sensor.ScaleWhole, 0, '9.80665 exp -2: 0');
  CheckNumber(Sensor.ScaleNano, 98066500, 'and .098066500');
  HidSensorScale(SensorTypeAccelerometer3D, $1234, 0, Sensor.ScaleWhole, Sensor.ScaleNano);
  CheckNumber(Sensor.ScaleWhole, 1, 'an unknown unit: 1');
  FormatScaleNano(-1, 500000000, @Text[0], SizeOf(Text));
  Check(StrComp(@Text[0], '-1.500000000') = 0, 'a negative scale');
  Dispose(Table);
end;

procedure TestMountMatrixText;
var
  Matrix: TMountMatrix;
  Text: array[0..63] of Char;
  Reading: TSensorVector;
  Result_: TSensorVector;
begin
  Check(ParseMountMatrix('0, 1, 0; 1, 0, 0; 0, 0, 1', Matrix), 'hwdb''s form parses');
  Reading.X := 1;
  Reading.Y := 2;
  Reading.Z := 3;
  Result_ := ApplyMountMatrix(Matrix, Reading);
  Check((Result_.X = 2) and (Result_.Y = 1) and (Result_.Z = 3), 'x and y swapped');
  Check(not ParseMountMatrix('1, 0, 0; 0, 1', Matrix), 'a short matrix is refused');
  Check(FormatMountMatrix(Matrix) = '1, 0, 0; 0, 1, 0; 0, 0, 1', 'refused: the identity');
  { The kernel's: ROTM rows ("0 1 0", "1, 0,0") and _DSD's nine
    strings into IIO's text. }
  Check(MountMatrixFromRows('0 -1 0', '-1, 0,0', '0, 0 , 1', @Text[0], SizeOf(Text)), 'ROTM rows');
  Check(StrComp(@Text[0], '0, -1, 0; -1, 0, 0; 0, 0, 1') = 0, 'as IIO shows them (' + StrPas(@Text[0]) + ')');
  Check(not MountMatrixFromRows('0 2 0', '1 0 0', '0 0 1', @Text[0], SizeOf(Text)), 'a 2 is refused, as Linux');
  Check(not MountMatrixFromRows('0 1', '1 0 0', '0 0 1', @Text[0], SizeOf(Text)), 'two numbers are refused');
  Check(MountMatrixTextIsValid('1, 0, 0; 0, 1, 0; 0, 0, -1'), 'a hwdb matrix is valid text');
  Check(not MountMatrixTextIsValid('1, 0, 0; 0, 1, 0'), 'six numbers are not');
end;

procedure TestHwdbEntries;
var
  Entry: PSensorHwdbEntry;
begin
  Entry := FindSensorHwdbEntry(SensorTypeAccelerometer3D, 'Dell Inc.', 'Latitude 7420', '', '0A36');
  Check((Entry <> nil) and Entry^.Base, 'a Dell Latitude 7420''s HID accelerometer is in the base');
  Entry := FindSensorHwdbEntry(SensorTypeAccelerometer3D, 'HP', 'OmniBook', '8CDE', '');
  Check((Entry <> nil) and (StrComp(Entry^.Matrix, '1, 0, 0; 0, 1, 0; 0, 0, -1') = 0),
    'the HP OmniBook Ultra Flip''s matrix');
  Entry := FindSensorHwdbEntry(SensorTypeAccelerometer3D, 'LENOVO', '83E1', '', '');
  Check((Entry <> nil) and (StrComp(Entry^.Matrix, '0, 1, 0; -1, 0, 0; 0, 0, 1') = 0), 'the Legion Go''s');
  Check(FindSensorHwdbEntry(SensorTypeAccelerometer3D, 'Acer', 'Spin SP111-31', 'Ironhide_AP', '0000000000000000') =
    nil, 'no entry for the Acer Spin SP111-31 (board Ironhide_AP): identity');
  Check(FindSensorHwdbEntry(SensorTypeGravityVector, 'Dell Inc.', 'x', '', '0A36') = nil,
    'the entries are for HID-SENSOR-200073 only');
end;

function Vector(X, Y, Z: Double): TSensorVector;
begin
  Result.X := X;
  Result.Y := Y;
  Result.Z := Z;
end;

{ Gravity read at Degrees from upright about the screen's normal (z):
  0 upright, 90 turned so its left edge is up. }
function Turned(Degrees: Double): TSensorVector;
begin
  Result := Vector(9.81 * Sin(DegToRad(Degrees)), -9.81 * Cos(DegToRad(Degrees)), 0);
end;

procedure TestOrientation;
var
  Orientation: TDeviceOrientation;
begin
  CheckNumber(Ord(OrientationFor(OrientationUndefined, Turned(0))), Ord(OrientationNormal), 'upright: normal');
  CheckNumber(Ord(OrientationFor(OrientationNormal, Turned(90))), Ord(OrientationLeftUp), 'left edge up');
  CheckNumber(Ord(OrientationFor(OrientationNormal, Turned(-90))), Ord(OrientationRightUp), 'right edge up');
  CheckNumber(Ord(OrientationFor(OrientationNormal, Turned(180))), Ord(OrientationBottomUp), 'upside down');
  { 30 degrees: neither axis past 35, kept. }
  CheckNumber(Ord(OrientationFor(OrientationNormal, Turned(30))), Ord(OrientationNormal), 'tilted 30: kept');
  CheckNumber(Ord(OrientationFor(OrientationNormal, Turned(60))), Ord(OrientationLeftUp), 'tilted 60: left up');
  { 45 degrees: both axes past 35 (the border): kept either way. }
  CheckNumber(Ord(OrientationFor(OrientationNormal, Turned(45))), Ord(OrientationNormal), 'on the border: kept');
  CheckNumber(Ord(OrientationFor(OrientationLeftUp, Turned(45))), Ord(OrientationLeftUp), 'and the other way');
  { Flat on a table, face up: nothing changes. }
  CheckNumber(Ord(OrientationFor(OrientationRightUp, Vector(0.2, 0.1, -9.8))), Ord(OrientationRightUp),
    'flat: kept');
  CheckNumber(Ord(OrientationFor(OrientationUndefined, Vector(0, 0, 0))), Ord(OrientationUndefined),
    'no reading: unchanged');
  { Held almost flat: x at 36 degrees out of the plane with gravity
    mostly through the screen picks portrait. }
  Orientation := OrientationFor(OrientationNormal, Vector(9.81 * Sin(DegToRad(36)), 0, -9.81 * Cos(DegToRad(36))));
  CheckNumber(Ord(Orientation), Ord(OrientationLeftUp), 'x 36 degrees out of the plane: left up');
  CheckNumber(Ord(ParseOrientation('bottom-up')), Ord(OrientationBottomUp), 'names parse');
end;

procedure TestHinge;
var
  Base: TSensorVector;
  Angle: Double;
begin
  { The base flat (its matrix makes it read as the closed display:
    face down), the display at 0, 90, 180 and 270 degrees. }
  Base := Vector(0, 0, 9.81);
  Check(Abs(HingeAngle(Base, Vector(0, 0, 9.81))) < 0.01, 'closed: 0');
  Angle := HingeAngle(Base, Vector(0, -9.81, 0));
  Check(Abs(Angle - 90) < 0.01, 'upright: 90 (' + FloatToStr(Angle) + ')');
  Angle := HingeAngle(Base, Vector(0, -9.81 * Sin(DegToRad(110)), 9.81 * Cos(DegToRad(110))));
  Check(Abs(Angle - 110) < 0.01, 'opened to 110 (' + FloatToStr(Angle) + ')');
  Check(Abs(HingeAngle(Base, Vector(0, 0, -9.81)) - 180) < 0.01, 'flat: 180');
  Check(Abs(HingeAngle(Base, Vector(0, 9.81, 0)) - 270) < 0.01, 'a tent: 270');
  Check(HingeAngle(Vector(9.81, 0, 0.5), Vector(9.81, 0.5, 0)) < 0, 'the hinge upright: undefined');
end;

procedure TestRotation;
const
  PanelWidth = 7;
  PanelHeight = 4;
  Maximum = 1000;
var
  Rotation: TScreenRotation;
  Seen: array[0..PanelWidth * PanelHeight - 1] of Boolean;
  PanelX, PanelY, X, Y: LongInt;
  PictureWidth, PictureHeight: LongInt;
  Each: TRectangle;
  Alike, Within: Boolean;
  Parsed: TScreenRotation;
  Name: string;
  PositionX, PositionY: LongInt;
begin
  for Rotation := Low(TScreenRotation) to High(TScreenRotation) do
  begin
    Name := RotationName(Rotation);
    Check(ParseRotation(Name, Parsed) and (Parsed = Rotation), 'rotation ' + Name + ': its name');
    PictureWidth := PanelWidth;
    PictureHeight := PanelHeight;
    if RotationIsQuarter(Rotation) then
    begin
      PictureWidth := PanelHeight;
      PictureHeight := PanelWidth;
    end;
    FillChar(Seen, SizeOf(Seen), 0);
    Alike := True;
    Within := True;
    for PanelY := 0 to PanelHeight - 1 do
      for PanelX := 0 to PanelWidth - 1 do
      begin
        PicturePointOfPanel(Rotation, PanelWidth, PanelHeight, PanelX, PanelY, X, Y);
        if (X < 0) or (X >= PictureWidth) or (Y < 0) or (Y >= PictureHeight) then
        begin
          Within := False;
          Continue;
        end;
        Seen[Y * PictureWidth + X] := True;
        { The picture's pixel's rectangle is that panel pixel. }
        Each := TurnedRectangle(Rotation, PanelWidth, PanelHeight, MakeRectangle(X, Y, 1, 1));
        if (Each.Left <> PanelX) or (Each.Top <> PanelY) or (RectangleWidth(Each) <> 1) or
           (RectangleHeight(Each) <> 1) then
          Alike := False;
      end;
    Check(Within, 'rotation ' + Name + ': every panel pixel shows one of the picture''s');
    for X := 0 to High(Seen) do
      if not Seen[X] then
        Within := False;
    Check(Within, 'rotation ' + Name + ': and every picture pixel is shown');
    Check(Alike, 'rotation ' + Name + ': a pixel''s rectangle is where it is shown');
    Each := TurnedRectangle(Rotation, PanelWidth, PanelHeight, MakeRectangle(0, 0, PictureWidth, PictureHeight));
    Check((Each.Left = 0) and (Each.Top = 0) and (Each.Right = PanelWidth) and (Each.Bottom = PanelHeight),
      'rotation ' + Name + ': the whole picture is the whole panel');
  end;
  { Left side up: the picture's top along the panel's left edge, its
    left along the panel's bottom (the panel's top left shows the
    picture's top right). }
  PicturePointOfPanel(RotationLeftUp, PanelWidth, PanelHeight, 0, 0, X, Y);
  Check((X = PanelHeight - 1) and (Y = 0), 'left-up: the panel''s top left shows the picture''s top right');
  PicturePointOfPanel(RotationRightUp, PanelWidth, PanelHeight, 0, 0, X, Y);
  Check((X = 0) and (Y = PanelWidth - 1), 'right-up: the panel''s top left shows the picture''s bottom left');
  PicturePointOfPanel(RotationBottomUp, PanelWidth, PanelHeight, 0, 0, X, Y);
  Check((X = PanelWidth - 1) and (Y = PanelHeight - 1), 'bottom-up: the panel''s top left shows its bottom right');
  { A touch where the panel shows a picture pixel lands on that pixel. }
  for Rotation := Low(TScreenRotation) to High(TScreenRotation) do
  begin
    PositionX := 0;
    PositionY := 0;
    TurnPanelPosition(Rotation, Maximum, PositionX, PositionY);
    PicturePointOfPanel(Rotation, Maximum + 1, Maximum + 1, 0, 0, X, Y);
    Check((PositionX = X) and (PositionY = Y), 'rotation ' + RotationName(Rotation) +
      ': a touch at the panel''s top left is on the picture pixel shown there');
    PositionX := 250;
    PositionY := 900;
    TurnPanelPosition(Rotation, Maximum, PositionX, PositionY);
    PicturePointOfPanel(Rotation, Maximum + 1, Maximum + 1, 250, 900, X, Y);
    Check((PositionX = X) and (PositionY = Y), 'rotation ' + RotationName(Rotation) + ': and anywhere else');
  end;
end;

{ The tablet-mode switch's state for /dev/events: kept, replayed, and
  turned off with a device that goes (Io.SwitchStates). }
procedure TestSwitchStates;
const
  Lid = 0;
  TabletMode = 2;
  Dock = 3;
  VirtualSwitches = 7;
  Lid0 = 1;
var
  States: TSwitchStates;
  WereOn: LongWord;
begin
  InitializeSwitchStates(States);
  CheckNumber(SwitchValue(States, TabletMode), -1, 'switches: none known at first');
  NoteSwitch(States, TabletMode, VirtualSwitches, 1);
  NoteSwitch(States, Dock, VirtualSwitches, 0);
  NoteSwitch(States, Lid, Lid0, 0);
  NoteSwitch(States, 99, VirtualSwitches, 1);
  CheckNumber(SwitchValue(States, TabletMode), 1, 'switches: tablet mode kept for a new reader');
  CheckNumber(SwitchSource(States, TabletMode), VirtualSwitches, 'switches: with the device that set it');
  CheckNumber(SwitchValue(States, 99), -1, 'switches: a code past the table is not kept');
  WereOn := ForgetSwitchSource(States, VirtualSwitches);
  CheckNumber(WereOn, LongWord(1) shl TabletMode,
    'switches: the device gone, only its tablet mode (on) is to be told off; its dock was off');
  CheckNumber(SwitchValue(States, TabletMode), -1, 'switches: the gone device''s tablet mode is not replayed');
  CheckNumber(SwitchValue(States, Dock), -1, 'switches: nor its dock');
  CheckNumber(SwitchValue(States, Lid), 0, 'switches: another device''s lid is kept');
  CheckNumber(ForgetSwitchSource(States, VirtualSwitches), 0, 'switches: forgotten twice, nothing more to tell');
end;

procedure TestMotionSensors;
begin
  TestSwitchStates;
  TestConvertibleHub;
  TestMetricHub;
  TestMountMatrixText;
  TestHwdbEntries;
  TestOrientation;
  TestHinge;
  TestRotation;
end;

end.
