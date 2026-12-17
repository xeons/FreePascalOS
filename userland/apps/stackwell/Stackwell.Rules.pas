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
  Stackwell's rules: turning with nudges, scoring and speed.

  Turning: a piece that does not fit turned where it is tries a few
  places nearby, in order, and takes the first that fits: beside it
  (the side it turns towards first), one row up (off the floor or the
  stack), up and beside, then two columns aside (the rod is long). If
  none fits it does not turn.

  Scoring, times the level: rows cleared together score 100, 250, 450
  or 800 (a "well-spring" of four). Clearing again with the very next
  piece keeps a chain going, each link worth 50 more times its length.
  A clear that empties the well scores 1500 more. Dropping a piece by
  hand scores a point for each row (soft drop) or two (hard drop).

  Speed: at level 1 a piece falls a row a second; each level takes a
  sixth off (a row in 1000 * (5/6)^(level - 1) ms), down to 1/60 s,
  so from about level 24 it falls a row every frame. Ten rows cleared
  move a level up.
}
unit Stackwell.Rules;

{$mode objfpc}
{$H+}

interface

uses
  Stackwell.Pieces,
  Stackwell.Well;

const
  RowsPerLevel = 10;
  MaximumLevel = 30;
  LockDelaySeconds = 0.5;
  { Moves and turns that put off locking a resting piece. }
  MaximumLockResets = 15;
  ClearSeconds = 0.3;
  SoftDropRowsPerSecond = 30;
  CleanWellBonus = 1500;
  ChainLinkBonus = 50;

type
  TNudge = record
    X: LongInt;
    Y: LongInt;
  end;

  TTurnDirection = (TurnRight, TurnLeft);

{ Where a turned piece goes: the place it was moved to fit (Column and
  Row changed, True), or False if it does not turn. }
function TryTurn(const Well: TWell; Kind: TPieceKind; FromTurn: TTurn; Direction: TTurnDirection;
  var Column, Row: LongInt; out ToTurn: TTurn): Boolean;
{ Points for Rows cleared by one piece at Level (no chain, no bonus). }
function RowsScore(Rows, Level: LongInt): Int64;
{ The chain's extra (Chain: the clears in a row so far, this one
  included). }
function ChainScore(Chain, Level: LongInt): Int64;
{ Seconds a piece takes to fall a row at Level. }
function FallSeconds(Level: LongInt): Double;
{ The level after Rows cleared in all, started at StartLevel. }
function LevelForRows(StartLevel, Rows: LongInt): LongInt;

implementation

const
  NudgeCount = 8;
  { For a turn to the right; a turn to the left mirrors them. }
  Nudges: array[0..NudgeCount - 1] of TNudge = (
    (X: 0; Y: 0), (X: 1; Y: 0), (X: -1; Y: 0), (X: 0; Y: -1),
    (X: 1; Y: -1), (X: -1; Y: -1), (X: 2; Y: 0), (X: -2; Y: 0));
  LineScores: array[1..4] of LongInt = (100, 250, 450, 800);

function TryTurn(const Well: TWell; Kind: TPieceKind; FromTurn: TTurn; Direction: TTurnDirection;
  var Column, Row: LongInt; out ToTurn: TTurn): Boolean;
var
  Index: LongInt;
  NudgeX: LongInt;
begin
  if Direction = TurnRight then
    ToTurn := TurnClockwise(FromTurn)
  else
    ToTurn := TurnCounterClockwise(FromTurn);
  if Kind = PieceBlock then
    Exit(True);
  for Index := 0 to NudgeCount - 1 do
  begin
    NudgeX := Nudges[Index].X;
    if Direction = TurnLeft then
      NudgeX := -NudgeX;
    if PieceFits(Well, Kind, ToTurn, Column + NudgeX, Row + Nudges[Index].Y) then
    begin
      Column := Column + NudgeX;
      Row := Row + Nudges[Index].Y;
      Exit(True);
    end;
  end;
  ToTurn := FromTurn;
  Result := False;
end;

function RowsScore(Rows, Level: LongInt): Int64;
begin
  if (Rows < 1) or (Rows > 4) then
    Exit(0);
  Result := Int64(LineScores[Rows]) * Level;
end;

function ChainScore(Chain, Level: LongInt): Int64;
begin
  if Chain < 2 then
    Exit(0);
  Result := Int64(ChainLinkBonus) * (Chain - 1) * Level;
end;

function FallSeconds(Level: LongInt): Double;
begin
  if Level < 1 then
    Level := 1;
  Result := Exp((Level - 1) * Ln(5 / 6));
  if Result < 1 / 60 then
    Result := 1 / 60;
end;

function LevelForRows(StartLevel, Rows: LongInt): LongInt;
begin
  Result := StartLevel + Rows div RowsPerLevel;
  if Result > MaximumLevel then
    Result := MaximumLevel;
end;

end.
