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
  Scrolling by fingers (two together, or one along an edge): their
  movement as wheel steps, and the kinetic scrolling after a flick.

  7 mm of finger movement is a wheel step at the normal speed (the
  speed setting scales it as the pointer's). With natural scrolling the
  content follows the fingers (moving them down scrolls up, as on a
  phone); otherwise they move the view, as a wheel does. A movement
  mostly along one axis scrolls along that one only.

  A flick - fingers lifting while moving faster than 30 mm/s, measured
  over their last 80 ms - goes on scrolling, slowing down by half every
  250 ms, until it falls below 6 mm/s or a finger touches the pad.
}
unit Server.TouchpadScrolling;

{$mode objfpc}

interface

uses
  Server.TouchpadTypes;

const
  StepHundredths = 700;
  KineticIntervalMilliseconds = 16;

type
  TScrollOptions = record
    Natural: Boolean;
    Horizontal: Boolean;
    Kinetic: Boolean;
    Speed: LongInt;
  end;

  TScrollSample = record
    Time: QWord;
    DeltaX: LongInt;
    DeltaY: LongInt;
  end;

  TScroller = record
    RemainderX: Double;
    RemainderY: Double;
    SampleCount: Integer;
    Samples: array[0..7] of TScrollSample;
    Kinetic: Boolean;
    { Hundredths of a millimetre a millisecond. }
    VelocityX: Double;
    VelocityY: Double;
    LastTick: QWord;
  end;

{ The fingers moved by DeltaX, DeltaY (hundredths of a millimetre). }
procedure ScrollBy(var Scroller: TScroller; constref Options: TScrollOptions; DeltaX, DeltaY: LongInt; Time: QWord;
  var Actions: TTouchpadActions);
{ The fingers stopped scrolling (lifted): a flick goes on. }
procedure EndScroll(var Scroller: TScroller; constref Options: TScrollOptions; Time: QWord);
procedure StopKinetic(var Scroller: TScroller);
procedure KineticTick(var Scroller: TScroller; constref Options: TScrollOptions; Time: QWord;
  var Actions: TTouchpadActions);
{ When KineticTick is next needed (0: not). }
function KineticDeadline(constref Scroller: TScroller): QWord;

implementation

uses
  Server.TouchpadPointer;

const
  FlickWindowMilliseconds = 80;
  { Fingers still this long before lifting did not flick. }
  PauseMilliseconds = 50;
  { Hundredths of a millimetre a millisecond (30 and 6 mm/s). }
  FlickSpeed = 3.0;
  StopSpeed = 0.6;
  HalfLifeMilliseconds = 250.0;

procedure Emit(var Scroller: TScroller; constref Options: TScrollOptions; DeltaX, DeltaY: Double;
  var Actions: TTouchpadActions);
var
  Scale: Double;
  Whole: LongInt;
begin
  Scale := WheelUnit * SpeedFactor(Options.Speed) / StepHundredths;
  if Options.Natural then
  begin
    Scroller.RemainderY := Scroller.RemainderY + DeltaY * Scale;
    Scroller.RemainderX := Scroller.RemainderX - DeltaX * Scale;
  end
  else
  begin
    Scroller.RemainderY := Scroller.RemainderY - DeltaY * Scale;
    Scroller.RemainderX := Scroller.RemainderX + DeltaX * Scale;
  end;
  Whole := Trunc(Scroller.RemainderY);
  if Whole <> 0 then
  begin
    AddScroll(Actions, True, Whole);
    Scroller.RemainderY := Scroller.RemainderY - Whole;
  end;
  Whole := Trunc(Scroller.RemainderX);
  if Whole <> 0 then
  begin
    AddScroll(Actions, False, Whole);
    Scroller.RemainderX := Scroller.RemainderX - Whole;
  end;
end;

procedure ScrollBy(var Scroller: TScroller; constref Options: TScrollOptions; DeltaX, DeltaY: LongInt; Time: QWord;
  var Actions: TTouchpadActions);
var
  Index: Integer;
begin
  Scroller.Kinetic := False;
  if Abs(DeltaY) >= 2 * Abs(DeltaX) then
    DeltaX := 0
  else if Abs(DeltaX) >= 2 * Abs(DeltaY) then
    DeltaY := 0;
  if not Options.Horizontal then
    DeltaX := 0;
  if Scroller.SampleCount = Length(Scroller.Samples) then
  begin
    for Index := 1 to High(Scroller.Samples) do
      Scroller.Samples[Index - 1] := Scroller.Samples[Index];
    Dec(Scroller.SampleCount);
  end;
  Scroller.Samples[Scroller.SampleCount].Time := Time;
  Scroller.Samples[Scroller.SampleCount].DeltaX := DeltaX;
  Scroller.Samples[Scroller.SampleCount].DeltaY := DeltaY;
  Inc(Scroller.SampleCount);
  Emit(Scroller, Options, DeltaX, DeltaY, Actions);
end;

procedure EndScroll(var Scroller: TScroller; constref Options: TScrollOptions; Time: QWord);
var
  Index: Integer;
  SumX: Int64;
  SumY: Int64;
  First: QWord;
  Span: Double;
begin
  Scroller.Kinetic := False;
  SumX := 0;
  SumY := 0;
  First := Time;
  if Options.Kinetic and (Scroller.SampleCount > 1) and
     (Time <= Scroller.Samples[Scroller.SampleCount - 1].Time + PauseMilliseconds) then
  begin
    { Movements within the window, the first one's time as the start. }
    for Index := 0 to Scroller.SampleCount - 1 do
      if Scroller.Samples[Index].Time + FlickWindowMilliseconds >= Time then
      begin
        if Scroller.Samples[Index].Time < First then
          First := Scroller.Samples[Index].Time
        else
        begin
          Inc(SumX, Scroller.Samples[Index].DeltaX);
          Inc(SumY, Scroller.Samples[Index].DeltaY);
        end;
      end;
    Span := Time - First;
    if Span >= 10 then
    begin
      Scroller.VelocityX := SumX / Span;
      Scroller.VelocityY := SumY / Span;
      Scroller.Kinetic := Distance(Round(Scroller.VelocityX * 100), Round(Scroller.VelocityY * 100)) / 100.0 >=
        FlickSpeed;
      Scroller.LastTick := Time;
    end;
  end;
  Scroller.SampleCount := 0;
end;

procedure StopKinetic(var Scroller: TScroller);
begin
  Scroller.Kinetic := False;
  Scroller.SampleCount := 0;
end;

procedure KineticTick(var Scroller: TScroller; constref Options: TScrollOptions; Time: QWord;
  var Actions: TTouchpadActions);
var
  Elapsed: Double;
  Decay: Double;
begin
  if not Scroller.Kinetic or (Time <= Scroller.LastTick) then
    Exit;
  Elapsed := Time - Scroller.LastTick;
  Scroller.LastTick := Time;
  Emit(Scroller, Options, Scroller.VelocityX * Elapsed, Scroller.VelocityY * Elapsed, Actions);
  Decay := Exp(-Ln(2.0) * Elapsed / HalfLifeMilliseconds);
  Scroller.VelocityX := Scroller.VelocityX * Decay;
  Scroller.VelocityY := Scroller.VelocityY * Decay;
  if Sqrt(Sqr(Scroller.VelocityX) + Sqr(Scroller.VelocityY)) < StopSpeed then
    Scroller.Kinetic := False;
end;

function KineticDeadline(constref Scroller: TScroller): QWord;
begin
  if Scroller.Kinetic then
    Result := Scroller.LastTick + KineticIntervalMilliseconds
  else
    Result := 0;
end;

end.
