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
  Shardfield's outlines, in field units round each thing's centre
  (Y down, the nose up at angle 0).

  The ship is a slender dart: a long nose, swept wings with a notch cut
  into the tail between them, and a small cockpit slit. The hunter is a
  ring of six with three spokes that turn. Rocks are rings of points at
  uneven radii: stone lumpy (many points, mild dents), crystal sharp
  (few points, deep cuts between spikes), iron round and heavy (many
  points, barely dented).
}
unit Shardfield.Shapes;

{$mode objfpc}
{$H+}

interface

uses
  Shardfield.Vectors,
  Shardfield.Entities;

const
  ShipPointCount = 7;
  ShipOutline: array[0..ShipPointCount - 1] of TVector = (
    (X: 0; Y: -19), (X: 6; Y: -2), (X: 13; Y: 12), (X: 4; Y: 7), (X: -4; Y: 7), (X: -13; Y: 12), (X: -6; Y: -2));
  CockpitOutline: array[0..2] of TVector = ((X: 0; Y: -11), (X: 2.4; Y: -3), (X: -2.4; Y: -3));
  { Where the flame comes out, between the tail's two points. }
  ExhaustPoint: TVector = (X: 0; Y: 9);

{ Gives Rock its jagged edge: PointCount and Radii for its kind and
  size. }
procedure ShapeRock(var Rock: TRock; var Random: TRandom);
{ The rock's outline point Index on the field. }
function RockPoint(const Rock: TRock; Index: LongInt): TVector;
{ A point of an outline turned by Angle and moved to Centre. }
function PlacePoint(const Point: TVector; const Centre: TVector; Angle: Double): TVector;

implementation

procedure ShapeRock(var Rock: TRock; var Random: TRandom);
var
  Index: LongInt;
  Low: Double;
  High: Double;
begin
  case Rock.Kind of
    RockStone:
      begin
        Rock.PointCount := 10 + RandomBelow(Random, 3);
        Low := 0.74;
        High := 1.08;
      end;
    RockCrystal:
      begin
        Rock.PointCount := 8;
        Low := 0.5;
        High := 1.15;
      end;
  else
    begin
      Rock.PointCount := 12 + RandomBelow(Random, 3);
      Low := 0.9;
      High := 1.03;
    end;
  end;
  if Rock.PointCount > MaximumRockPoints then
    Rock.PointCount := MaximumRockPoints;
  for Index := 0 to Rock.PointCount - 1 do
    if (Rock.Kind = RockCrystal) and Odd(Index) then
      { Crystal: spikes and the cuts between them. }
      Rock.Radii[Index] := Rock.Radius * RandomBetween(Random, Low, Low + 0.15)
    else if Rock.Kind = RockCrystal then
      Rock.Radii[Index] := Rock.Radius * RandomBetween(Random, 1.0, High)
    else
      Rock.Radii[Index] := Rock.Radius * RandomBetween(Random, Low, High);
end;

function RockPoint(const Rock: TRock; Index: LongInt): TVector;
var
  Angle: Double;
begin
  Angle := Rock.Angle + 2 * Pi * Index / Rock.PointCount;
  Result := AddVectors(Rock.Position, ScaleVector(Heading(Angle), Rock.Radii[Index]));
end;

function PlacePoint(const Point: TVector; const Centre: TVector; Angle: Double): TVector;
begin
  Result := AddVectors(Centre, RotateVector(Point, Angle));
end;

end.
