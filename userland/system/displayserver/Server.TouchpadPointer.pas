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
  A finger's motion as the pointer's: the jitter filter and the
  acceleration curve.

  Jitter: a resting finger's position wanders by a few hundredths of a
  millimetre. Each finger has a centre that only moves when the finger
  pushes it, by what goes beyond a quarter of a millimetre (the
  hysteresis libinput uses), so a still finger is still and a moving
  one loses nothing but that quarter millimetre once.

  Acceleration works on the finger's speed in millimetres a second, as
  libinput's touchpad profile does, with a curve of its own: slow
  movements (under 7 mm/s) are slowed down, to 60%, for precision;
  ordinary ones (to 25 mm/s) go 5 pixels a millimetre at 100% scale
  (the display server multiplies by the screen's scale); faster ones
  gain more the higher the acceleration setting, up to 1 + 0.35 times
  the setting. The speed setting scales all of it, doubling every six
  steps above normal.
}
unit Server.TouchpadPointer;

{$mode objfpc}

interface

uses
  Server.TouchpadTypes;

const
  { Hundredths of a millimetre a finger must push its centre by. }
  JitterMargin = 25;
  PixelsPerMillimetre = 5;

{ Takes a finger's new raw position through its jitter filter. }
procedure FilterJitter(var Track: TFingerTrack; RawX, RawY: LongInt);
{ How much a finger going Speed mm/s gains (1: not at all). }
function AccelerationFactor(Speed: Double; Acceleration: LongInt): Double;
{ The speed setting's factor (1 at NormalTouchpadSpeed). }
function SpeedFactor(Speed: LongInt): Double;
{ A finger's movement (hundredths of a millimetre) over Elapsed
  milliseconds as pointer motion in 1/256 of a pixel. }
procedure PointerDelta(DeltaX, DeltaY: LongInt; Elapsed: QWord; Speed, Acceleration: LongInt;
  out MoveX, MoveY: LongInt);

implementation

uses
  Windowing.TouchpadOptions;

const
  SlowSpeed = 7.0;
  CruiseSpeed = 25.0;
  SlowFactor = 0.6;
  { Gain per mm/s above the cruise speed, per step of the setting. }
  GainSlope = 0.012;
  GainCeilingPerStep = 0.35;
  MinimumElapsed = 4;
  MaximumElapsed = 60;

procedure FilterAxis(var Centre: LongInt; Raw: LongInt);
begin
  if Raw > Centre + JitterMargin then
    Centre := Raw - JitterMargin
  else if Raw < Centre - JitterMargin then
    Centre := Raw + JitterMargin;
end;

procedure FilterJitter(var Track: TFingerTrack; RawX, RawY: LongInt);
begin
  FilterAxis(Track.CentreX, RawX);
  FilterAxis(Track.CentreY, RawY);
  Track.X := Track.CentreX;
  Track.Y := Track.CentreY;
end;

function AccelerationFactor(Speed: Double; Acceleration: LongInt): Double;
var
  Ceiling: Double;
begin
  if Acceleration <= 0 then
    Exit(1.0);
  if Speed < SlowSpeed then
    Exit(SlowFactor + (1.0 - SlowFactor) * Speed / SlowSpeed);
  if Speed <= CruiseSpeed then
    Exit(1.0);
  Result := 1.0 + (Speed - CruiseSpeed) * GainSlope * Acceleration;
  Ceiling := 1.0 + GainCeilingPerStep * Acceleration;
  if Result > Ceiling then
    Result := Ceiling;
end;

function SpeedFactor(Speed: LongInt): Double;
begin
  Result := Exp(Ln(2.0) * (Speed - NormalTouchpadSpeed) / 6.0);
end;

procedure PointerDelta(DeltaX, DeltaY: LongInt; Elapsed: QWord; Speed, Acceleration: LongInt;
  out MoveX, MoveY: LongInt);
var
  Millimetres: Double;
  FingerSpeed: Double;
  Gain: Double;
begin
  if Elapsed < MinimumElapsed then
    Elapsed := MinimumElapsed;
  if Elapsed > MaximumElapsed then
    Elapsed := MaximumElapsed;
  Millimetres := Distance(DeltaX, DeltaY) / 100.0;
  FingerSpeed := Millimetres * 1000.0 / Elapsed;
  { 1/256 pixel per hundredth of a millimetre. }
  Gain := PixelsPerMillimetre * 256.0 / 100.0 * SpeedFactor(Speed) * AccelerationFactor(FingerSpeed, Acceleration);
  MoveX := Round(DeltaX * Gain);
  MoveY := Round(DeltaY * Gain);
end;

end.
