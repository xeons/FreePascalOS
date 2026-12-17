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
  Shardfield's geometry: points and motions on the field, which wraps
  round at its edges (what leaves on the right comes back on the left),
  so the field is a torus: the distance between two things is the
  shortest way round. Also the game's random numbers (xorshift, seeded,
  so a seed plays the same field every time).
}
unit Shardfield.Vectors;

{$mode objfpc}
{$H+}

interface

const
  FieldWidth = 1024.0;
  FieldHeight = 768.0;

type
  TVector = record
    X: Double;
    Y: Double;
  end;

  TRandom = record
    State: LongWord;
  end;

function Vector(X, Y: Double): TVector;
function AddVectors(const A, B: TVector): TVector;
function SubtractVectors(const A, B: TVector): TVector;
function ScaleVector(const A: TVector; Factor: Double): TVector;
function VectorLength(const A: TVector): Double;
{ The unit vector at Angle (radians; 0 points up the screen, growing
  clockwise). }
function Heading(Angle: Double): TVector;
{ A turned by Angle (clockwise, as Heading). }
function RotateVector(const A: TVector; Angle: Double): TVector;
{ Brought back onto the field. }
function WrapPosition(const A: TVector): TVector;
{ From A to B the shortest way round the field. }
function WrappedDelta(const A, B: TVector): TVector;
function WrappedDistance(const A, B: TVector): Double;
{ Speed limited to Limit (its direction kept). }
function LimitSpeed(const Velocity: TVector; Limit: Double): TVector;

procedure SeedRandom(out Random: TRandom; Seed: LongWord);
function NextRandom(var Random: TRandom): LongWord;
{ 0 <= result < 1. }
function RandomFraction(var Random: TRandom): Double;
function RandomBetween(var Random: TRandom; Low, High: Double): Double;
{ 0 to Count - 1. }
function RandomBelow(var Random: TRandom; Count: LongInt): LongInt;

implementation

function Vector(X, Y: Double): TVector;
begin
  Result.X := X;
  Result.Y := Y;
end;

function AddVectors(const A, B: TVector): TVector;
begin
  Result.X := A.X + B.X;
  Result.Y := A.Y + B.Y;
end;

function SubtractVectors(const A, B: TVector): TVector;
begin
  Result.X := A.X - B.X;
  Result.Y := A.Y - B.Y;
end;

function ScaleVector(const A: TVector; Factor: Double): TVector;
begin
  Result.X := A.X * Factor;
  Result.Y := A.Y * Factor;
end;

function VectorLength(const A: TVector): Double;
begin
  Result := Sqrt(A.X * A.X + A.Y * A.Y);
end;

function Heading(Angle: Double): TVector;
begin
  Result.X := Sin(Angle);
  Result.Y := -Cos(Angle);
end;

function RotateVector(const A: TVector; Angle: Double): TVector;
var
  Sine: Double;
  Cosine: Double;
begin
  Sine := Sin(Angle);
  Cosine := Cos(Angle);
  Result.X := A.X * Cosine - A.Y * Sine;
  Result.Y := A.X * Sine + A.Y * Cosine;
end;

function WrapCoordinate(Value, Size: Double): Double;
begin
  Result := Value - Size * Int(Value / Size);
  if Result < 0 then
    Result := Result + Size;
  if Result >= Size then
    Result := Result - Size;
end;

function WrapPosition(const A: TVector): TVector;
begin
  Result.X := WrapCoordinate(A.X, FieldWidth);
  Result.Y := WrapCoordinate(A.Y, FieldHeight);
end;

function WrapDifference(Difference, Size: Double): Double;
begin
  Result := Difference;
  while Result > Size / 2 do
    Result := Result - Size;
  while Result < -Size / 2 do
    Result := Result + Size;
end;

function WrappedDelta(const A, B: TVector): TVector;
begin
  Result.X := WrapDifference(B.X - A.X, FieldWidth);
  Result.Y := WrapDifference(B.Y - A.Y, FieldHeight);
end;

function WrappedDistance(const A, B: TVector): Double;
begin
  Result := VectorLength(WrappedDelta(A, B));
end;

function LimitSpeed(const Velocity: TVector; Limit: Double): TVector;
var
  Speed: Double;
begin
  Speed := VectorLength(Velocity);
  if (Speed <= Limit) or (Speed = 0) then
    Exit(Velocity);
  Result := ScaleVector(Velocity, Limit / Speed);
end;

procedure SeedRandom(out Random: TRandom; Seed: LongWord);
begin
  if Seed = 0 then
    Seed := $6D2B79F5;
  Random.State := Seed;
end;

function NextRandom(var Random: TRandom): LongWord;
begin
  Random.State := Random.State xor (Random.State shl 13);
  Random.State := Random.State xor (Random.State shr 17);
  Random.State := Random.State xor (Random.State shl 5);
  Result := Random.State;
end;

function RandomFraction(var Random: TRandom): Double;
begin
  Result := NextRandom(Random) / 4294967296.0;
end;

function RandomBetween(var Random: TRandom; Low, High: Double): Double;
begin
  Result := Low + (High - Low) * RandomFraction(Random);
end;

function RandomBelow(var Random: TRandom; Count: LongInt): LongInt;
begin
  if Count <= 1 then
    Exit(0);
  Result := LongInt(NextRandom(Random) mod LongWord(Count));
end;

end.
