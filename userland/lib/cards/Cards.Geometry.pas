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
  The shape of a card and of moving cards about: its height for a width
  (the usual 5 by 7), its corner radius, the width that fits a number of
  columns, how much of one rectangle another covers (to pick the pile a
  dropped card is over), and gliding a card from one place to another
  over time (dealing, sending cards home), eased so it slows as it
  lands.
}
unit Cards.Geometry;

{$mode objfpc}
{$H+}

interface

const
  { Height over width, as a poker-size card (2.5 by 3.5 inches). }
  CardAspect = 1.4;
  SmallestCardWidth = 24;

type
  TCardRectangle = record
    Left: LongInt;
    Top: LongInt;
    Width: LongInt;
    Height: LongInt;
  end;

  { A card on its way: where it starts and ends, when it set off and for
    how long (milliseconds of TimerClock or any other clock). }
  TCardFlight = record
    FromX: Double;
    FromY: Double;
    ToX: Double;
    ToY: Double;
    Start: QWord;
    Duration: LongWord;
  end;

function CardHeightFor(Width: LongInt): LongInt;
function CardCornerRadius(Width: LongInt): Double;
{ The widest card (at least SmallestCardWidth) for Columns columns in
  AreaWidth with a gap of GapFraction of a card between them and at
  each side, no wider than MaximumWidth. }
function FitCardWidth(AreaWidth, Columns: LongInt; GapFraction: Double; MaximumWidth: LongInt): LongInt;
function CardRectangle(Left, Top, Width, Height: LongInt): TCardRectangle;
function RectangleHolds(const Box: TCardRectangle; X, Y: LongInt): Boolean;
{ The area First and Second have in common (0 if they do not meet). }
function OverlapArea(const First, Second: TCardRectangle): Int64;

procedure StartFlight(out Flight: TCardFlight; FromX, FromY, ToX, ToY: Double; Start: QWord; Duration: LongWord);
{ Where the card is at Now; True once it has landed (then at its end). }
function FlightPosition(const Flight: TCardFlight; Now: QWord; out X, Y: Double): Boolean;
{ Eased progress: fast at first, settling at 1 (a cubic). }
function EaseOut(Progress: Double): Double;

implementation

function CardHeightFor(Width: LongInt): LongInt;
begin
  Result := Round(Width * CardAspect);
end;

function CardCornerRadius(Width: LongInt): Double;
begin
  Result := Width / 14;
  if Result < 2 then
    Result := 2;
end;

function FitCardWidth(AreaWidth, Columns: LongInt; GapFraction: Double; MaximumWidth: LongInt): LongInt;
begin
  if Columns < 1 then
    Columns := 1;
  Result := Trunc(AreaWidth / (Columns + (Columns + 1) * GapFraction));
  if Result > MaximumWidth then
    Result := MaximumWidth;
  if Result < SmallestCardWidth then
    Result := SmallestCardWidth;
end;

function CardRectangle(Left, Top, Width, Height: LongInt): TCardRectangle;
begin
  Result.Left := Left;
  Result.Top := Top;
  Result.Width := Width;
  Result.Height := Height;
end;

function RectangleHolds(const Box: TCardRectangle; X, Y: LongInt): Boolean;
begin
  Result := (X >= Box.Left) and (Y >= Box.Top) and (X < Box.Left + Box.Width) and (Y < Box.Top + Box.Height);
end;

function OverlapArea(const First, Second: TCardRectangle): Int64;
var
  Left, Top, Right, Bottom: LongInt;
begin
  Left := First.Left;
  if Second.Left > Left then
    Left := Second.Left;
  Top := First.Top;
  if Second.Top > Top then
    Top := Second.Top;
  Right := First.Left + First.Width;
  if Second.Left + Second.Width < Right then
    Right := Second.Left + Second.Width;
  Bottom := First.Top + First.Height;
  if Second.Top + Second.Height < Bottom then
    Bottom := Second.Top + Second.Height;
  if (Right <= Left) or (Bottom <= Top) then
    Exit(0);
  Result := Int64(Right - Left) * (Bottom - Top);
end;

procedure StartFlight(out Flight: TCardFlight; FromX, FromY, ToX, ToY: Double; Start: QWord; Duration: LongWord);
begin
  Flight.FromX := FromX;
  Flight.FromY := FromY;
  Flight.ToX := ToX;
  Flight.ToY := ToY;
  Flight.Start := Start;
  Flight.Duration := Duration;
end;

function EaseOut(Progress: Double): Double;
var
  Remaining: Double;
begin
  if Progress <= 0 then
    Exit(0);
  if Progress >= 1 then
    Exit(1);
  Remaining := 1 - Progress;
  Result := 1 - Remaining * Remaining * Remaining;
end;

function FlightPosition(const Flight: TCardFlight; Now: QWord; out X, Y: Double): Boolean;
var
  Progress: Double;
begin
  if (Flight.Duration = 0) or (Now >= Flight.Start + Flight.Duration) then
    Progress := 1
  else if Now <= Flight.Start then
    Progress := 0
  else
    Progress := (Now - Flight.Start) / Flight.Duration;
  Result := Progress >= 1;
  Progress := EaseOut(Progress);
  X := Flight.FromX + (Flight.ToX - Flight.FromX) * Progress;
  Y := Flight.FromY + (Flight.ToY - Flight.FromY) * Progress;
end;

end.
