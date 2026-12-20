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
  Automatic brightness: the backlight's level (0 to 1000) from an
  ambient light sensor's lux.

  The curve: the eye sees light on a logarithmic scale, so the level
  rises fast in the dark and slowly in daylight. It is a table of
  points (lux, level) joined by straight lines: 0 lux 5%, 10 lux 15%,
  50 lux 30%, 200 lux 50% (an office), 500 lux 65%, 1000 lux 80%,
  3000 lux and more full.

  Readings are smoothed (each new reading moves the filtered lux a
  quarter of the way), and the level only follows when it is 5% or
  more away from the one set, then by at most 5% a step (a step a
  second: about a second per 5%), so a hand passing over the sensor or
  a flickering lamp does not move the panel.

  The user's own choice counts: setting the brightness while it is
  automatic keeps the difference from the curve as an offset (at most
  half the scale either way) until automatic brightness is turned off.

  Plain Pascal (the kernel's platform thread uses it; host tested by
  tools/LaptopPlatformTest).
}
unit AmbientBrightness;

{$mode objfpc}

interface

const
  AmbientLevelScale = 1000;
  AmbientLowestLevel = 50;
  AmbientDeadBand = 50;
  AmbientStepLimit = 50;
  AmbientOffsetLimit = 500;

type
  TAmbientBrightness = record
    HasReading: Boolean;
    { Thousandths of a lux. }
    FilteredMilliLux: QWord;
    Offset: LongInt;
    { The level last asked for (-1: none yet). }
    Applied: LongInt;
  end;

procedure ResetAmbientBrightness(out State: TAmbientBrightness);
{ The curve's level for MilliLux, without smoothing or offset. }
function CurveLevel(MilliLux: QWord): LongWord;
{ Takes a reading; True with the level to set when the backlight should
  move. }
function TakeAmbientReading(var State: TAmbientBrightness; MilliLux: QWord; out Level: LongWord): Boolean;
{ The user set Level: the offset from the curve is kept. }
procedure NoteUserLevel(var State: TAmbientBrightness; Level: LongWord);

implementation

type
  TCurvePoint = record
    Lux: LongWord;
    Level: LongWord;
  end;

const
  Curve: array[0..6] of TCurvePoint = (
    (Lux: 0; Level: 50),
    (Lux: 10; Level: 150),
    (Lux: 50; Level: 300),
    (Lux: 200; Level: 500),
    (Lux: 500; Level: 650),
    (Lux: 1000; Level: 800),
    (Lux: 3000; Level: 1000));

procedure ResetAmbientBrightness(out State: TAmbientBrightness);
begin
  State.HasReading := False;
  State.FilteredMilliLux := 0;
  State.Offset := 0;
  State.Applied := -1;
end;

function CurveLevel(MilliLux: QWord): LongWord;
var
  Index: Integer;
  Low: TCurvePoint;
  High_: TCurvePoint;
  Span: QWord;
  Into: QWord;
begin
  if MilliLux >= QWord(Curve[High(Curve)].Lux) * 1000 then
    Exit(Curve[High(Curve)].Level);
  for Index := 1 to High(Curve) do
    if MilliLux < QWord(Curve[Index].Lux) * 1000 then
    begin
      Low := Curve[Index - 1];
      High_ := Curve[Index];
      Span := QWord(High_.Lux - Low.Lux) * 1000;
      Into := MilliLux - QWord(Low.Lux) * 1000;
      Exit(Low.Level + LongWord((QWord(High_.Level - Low.Level) * Into) div Span));
    end;
  Result := Curve[High(Curve)].Level;
end;

function Clamp(Value: LongInt; Lowest, Highest: LongInt): LongInt;
begin
  Result := Value;
  if Result < Lowest then
    Result := Lowest;
  if Result > Highest then
    Result := Highest;
end;

function TakeAmbientReading(var State: TAmbientBrightness; MilliLux: QWord; out Level: LongWord): Boolean;
var
  Target: LongInt;
  Difference: LongInt;
begin
  Level := 0;
  if not State.HasReading then
  begin
    State.FilteredMilliLux := MilliLux;
    State.HasReading := True;
  end
  else if MilliLux >= State.FilteredMilliLux then
    State.FilteredMilliLux := State.FilteredMilliLux + (MilliLux - State.FilteredMilliLux) div 4
  else
    State.FilteredMilliLux := State.FilteredMilliLux - (State.FilteredMilliLux - MilliLux) div 4;
  Target := Clamp(LongInt(CurveLevel(State.FilteredMilliLux)) + State.Offset, AmbientLowestLevel,
    AmbientLevelScale);
  if State.Applied < 0 then
  begin
    State.Applied := Target;
    Level := LongWord(Target);
    Exit(True);
  end;
  Difference := Target - State.Applied;
  if (Difference < AmbientDeadBand) and (Difference > -AmbientDeadBand) then
    Exit(False);
  Difference := Clamp(Difference, -AmbientStepLimit, AmbientStepLimit);
  State.Applied := State.Applied + Difference;
  Level := LongWord(State.Applied);
  Result := True;
end;

procedure NoteUserLevel(var State: TAmbientBrightness; Level: LongWord);
begin
  if not State.HasReading then
    Exit;
  State.Offset := Clamp(LongInt(Level) - LongInt(CurveLevel(State.FilteredMilliLux)), -AmbientOffsetLimit,
    AmbientOffsetLimit);
  State.Applied := LongInt(Level);
end;

end.
