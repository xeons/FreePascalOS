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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  The screen's orientation from an accelerometer, as iio-sensor-proxy
  derives it for desktops on Linux, and a convertible's hinge angle
  from two.

  Readings are an IIO accelerometer's: raw values times the scale are
  m/s^2, turned by the sensor's mount matrix (in_accel_mount_matrix,
  "1, 0, 0; 0, 1, 0; 0, 0, 1": rows of the matrix, the reading a column
  vector multiplied from the right) into the display's frame: x to the
  right of the screen, y towards its top, z out of it, gravity read as
  pointing down (upright in landscape: y is -1 g).

  The orientation: the angles of the gravity vector out of the screen's
  plane along x (portrait) and along y (landscape),
    portrait = atan2(x, sqrt(y^2 + z^2)), landscape = atan2(y, sqrt(x^2 + z^2))
  in degrees. Beyond 35 degrees one way (and not both at once, the
  common border of two orientations, which keeps the one there is) it
  is that edge up: portrait > 35 left-up, < -35 right-up; landscape >
  35 bottom-up, < -35 normal. Between two orientations of the same
  axis (normal and bottom-up, left-up and right-up) it only changes
  past 5 degrees, so a device held near level does not flip. Flat on a
  table nothing passes the thresholds and the orientation stays. This
  is the approach iio-sensor-proxy's orientation code documents
  (thresholds of 35 degrees, a same-axis limit of 5); its source is not
  at hand here.

  The hinge angle (systemd's 60-sensor.hwdb on 2-in-1s with a base and
  a display accelerometer): with both mount matrices applied the two
  read the same when the lid is closed, so the angle between the two
  halves is the turn about the hinge (the x axis) from the base's
  reading to the display's: 0 closed, about 90 to 130 as a laptop, 180
  flat, 360 folded into a tablet. Undefined while the hinge points at
  the ground (either reading's part across the hinge under a third of
  it).

  Plain Pascal (the display server uses it; host tested by
  tools/LaptopPlatformTest).
}
unit SensorOrientation;

{$mode objfpc}{$H+}

interface

type
  TDeviceOrientation = (OrientationUndefined, OrientationNormal, OrientationBottomUp, OrientationLeftUp,
    OrientationRightUp);

  TSensorVector = record
    X, Y, Z: Double;
  end;

  TMountMatrix = array[0..2, 0..2] of Double;

const
  OrientationThresholdPortrait = 35;
  OrientationThresholdLandscape = 35;
  OrientationSameAxisLimit = 5;
  { A reading's part across the hinge needed for an angle. }
  HingeMinimumShare = 1 / 3;
  OrientationNames: array[TDeviceOrientation] of string = ('undefined', 'normal', 'bottom-up', 'left-up',
    'right-up');

function IdentityMountMatrix: TMountMatrix;
{ Linux's form ("1, 0, 0; 0, 1, 0; 0, 0, 1": three rows of three
  numbers, commas between, semicolons after each row); False (Matrix the
  identity) if Text is not one. }
function ParseMountMatrix(const Text: string; out Matrix: TMountMatrix): Boolean;
function FormatMountMatrix(const Matrix: TMountMatrix): string;
function ApplyMountMatrix(const Matrix: TMountMatrix; const Reading: TSensorVector): TSensorVector;
{ Raw values times Scale (IIO's in_accel_scale as text: "0.009806650"),
  then the mount matrix. }
function AccelerationOf(RawX, RawY, RawZ: Int64; Scale: Double; const Matrix: TMountMatrix): TSensorVector;
{ The orientation for Reading (display frame) from Previous. }
function OrientationFor(Previous: TDeviceOrientation; const Reading: TSensorVector): TDeviceOrientation;
{ Degrees in [0, 360), or -1 when undefined. }
function HingeAngle(const Base, Display: TSensorVector): Double;
function ParseOrientation(const Name: string): TDeviceOrientation;

implementation

uses
  SysUtils,
  Math;

const
  RadiansToDegrees = 180 / Pi;

function IdentityMountMatrix: TMountMatrix;
var
  Row, Column: Integer;
begin
  for Row := 0 to 2 do
    for Column := 0 to 2 do
      if Row = Column then
        Result[Row, Column] := 1
      else
        Result[Row, Column] := 0;
end;

function ParseMountMatrix(const Text: string; out Matrix: TMountMatrix): Boolean;
var
  Rows: TStringArray;
  Numbers: TStringArray;
  Row, Column: Integer;
  Value: Double;
  Settings: TFormatSettings;
  Cleaned: string;
begin
  Matrix := IdentityMountMatrix;
  Result := False;
  Settings := DefaultFormatSettings;
  Settings.DecimalSeparator := '.';
  Cleaned := Trim(Text);
  if (Cleaned <> '') and (Cleaned[Length(Cleaned)] = ';') then
    Delete(Cleaned, Length(Cleaned), 1);
  Rows := Cleaned.Split([';']);
  if Length(Rows) <> 3 then
    Exit;
  for Row := 0 to 2 do
  begin
    Numbers := Trim(Rows[Row]).Split([',']);
    if Length(Numbers) <> 3 then
    begin
      Matrix := IdentityMountMatrix;
      Exit;
    end;
    for Column := 0 to 2 do
    begin
      if not TryStrToFloat(Trim(Numbers[Column]), Value, Settings) then
      begin
        Matrix := IdentityMountMatrix;
        Exit;
      end;
      Matrix[Row, Column] := Value;
    end;
  end;
  Result := True;
end;

function FormatMountMatrix(const Matrix: TMountMatrix): string;
var
  Row, Column: Integer;
  Settings: TFormatSettings;
begin
  Settings := DefaultFormatSettings;
  Settings.DecimalSeparator := '.';
  Result := '';
  for Row := 0 to 2 do
  begin
    if Row > 0 then
      Result := Result + '; ';
    for Column := 0 to 2 do
    begin
      if Column > 0 then
        Result := Result + ', ';
      Result := Result + FloatToStr(Matrix[Row, Column], Settings);
    end;
  end;
end;

function ApplyMountMatrix(const Matrix: TMountMatrix; const Reading: TSensorVector): TSensorVector;
begin
  Result.X := Reading.X * Matrix[0, 0] + Reading.Y * Matrix[0, 1] + Reading.Z * Matrix[0, 2];
  Result.Y := Reading.X * Matrix[1, 0] + Reading.Y * Matrix[1, 1] + Reading.Z * Matrix[1, 2];
  Result.Z := Reading.X * Matrix[2, 0] + Reading.Y * Matrix[2, 1] + Reading.Z * Matrix[2, 2];
end;

function AccelerationOf(RawX, RawY, RawZ: Int64; Scale: Double; const Matrix: TMountMatrix): TSensorVector;
var
  Reading: TSensorVector;
begin
  Reading.X := RawX * Scale;
  Reading.Y := RawY * Scale;
  Reading.Z := RawZ * Scale;
  Result := ApplyMountMatrix(Matrix, Reading);
end;

function OrientationFor(Previous: TDeviceOrientation; const Reading: TSensorVector): TDeviceOrientation;
var
  Portrait: LongInt;
  Landscape: LongInt;
begin
  Result := Previous;
  if (Reading.X = 0) and (Reading.Y = 0) and (Reading.Z = 0) then
    Exit;
  Portrait := Round(ArcTan2(Reading.X, Sqrt(Sqr(Reading.Y) + Sqr(Reading.Z))) * RadiansToDegrees);
  Landscape := Round(ArcTan2(Reading.Y, Sqrt(Sqr(Reading.X) + Sqr(Reading.Z))) * RadiansToDegrees);
  { On the common border of two thresholds: unchanged. }
  if (Abs(Portrait) > OrientationThresholdPortrait) and (Abs(Landscape) > OrientationThresholdLandscape) then
    Exit;
  if Abs(Portrait) > OrientationThresholdPortrait then
  begin
    if Portrait > 0 then
      Result := OrientationLeftUp
    else
      Result := OrientationRightUp;
    if ((Previous = OrientationLeftUp) or (Previous = OrientationRightUp)) and
       (Abs(Portrait) < OrientationSameAxisLimit) then
      Result := Previous;
  end
  else if Abs(Landscape) > OrientationThresholdLandscape then
  begin
    if Landscape > 0 then
      Result := OrientationBottomUp
    else
      Result := OrientationNormal;
    if ((Previous = OrientationBottomUp) or (Previous = OrientationNormal)) and
       (Abs(Landscape) < OrientationSameAxisLimit) then
      Result := Previous;
  end;
end;

function HingeAngle(const Base, Display: TSensorVector): Double;
var
  BaseAcross: Double;
  DisplayAcross: Double;
  BaseLength: Double;
  DisplayLength: Double;
begin
  Result := -1;
  BaseAcross := Sqrt(Sqr(Base.Y) + Sqr(Base.Z));
  DisplayAcross := Sqrt(Sqr(Display.Y) + Sqr(Display.Z));
  BaseLength := Sqrt(Sqr(Base.X) + Sqr(BaseAcross));
  DisplayLength := Sqrt(Sqr(Display.X) + Sqr(DisplayAcross));
  if (BaseLength = 0) or (DisplayLength = 0) then
    Exit;
  if (BaseAcross < BaseLength * HingeMinimumShare) or (DisplayAcross < DisplayLength * HingeMinimumShare) then
    Exit;
  Result := (ArcTan2(Base.Y, Base.Z) - ArcTan2(Display.Y, Display.Z)) * RadiansToDegrees;
  while Result < 0 do
    Result := Result + 360;
  while Result >= 360 do
    Result := Result - 360;
end;

function ParseOrientation(const Name: string): TDeviceOrientation;
var
  Orientation: TDeviceOrientation;
begin
  for Orientation := Low(TDeviceOrientation) to High(TDeviceOrientation) do
    if SameText(Name, OrientationNames[Orientation]) then
      Exit(Orientation);
  Result := OrientationUndefined;
end;

end.
