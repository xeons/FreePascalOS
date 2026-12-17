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
  The four suit signs as vector outlines, each in a unit square centred
  on the origin (-0.5 to 0.5 across and down), drawn at any size and
  either way up: the heart and the spade from curves, the diamond with
  sides drawn slightly in, the club from three round leaves and a
  flared stem. The suits' ink colours are here too.
}
unit Cards.Pips;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Colors,
  Drawing.Canvas,
  Drawing.Paths,
  Cards.Deck;

const
  RedInk: TColor = $FFC4232F;
  BlackInk: TColor = $FF1D2026;

function SuitPath(Suit: TSuit): TPath;
function SuitInk(Suit: TSuit): TColor;
{ A pip Size pixels across centred on (CentreX, CentreY), in Color. }
procedure DrawPip(const Canvas: TCanvas; Suit: TSuit; CentreX, CentreY, Size: Double; UpsideDown: Boolean;
  Color: TColor);

implementation

uses
  Cards.VectorPen;

procedure AddHeart(var Path: TPath);
begin
  PathMoveTo(Path, 0, 0.47);
  PathCubicTo(Path, -0.12, 0.32, -0.5, 0.1, -0.5, -0.16);
  PathCubicTo(Path, -0.5, -0.43, -0.13, -0.52, 0, -0.27);
  PathCubicTo(Path, 0.13, -0.52, 0.5, -0.43, 0.5, -0.16);
  PathCubicTo(Path, 0.5, 0.1, 0.12, 0.32, 0, 0.47);
  PathClose(Path);
end;

procedure AddDiamond(var Path: TPath);
begin
  PathMoveTo(Path, 0, -0.5);
  PathQuadraticTo(Path, 0.17, -0.22, 0.38, 0);
  PathQuadraticTo(Path, 0.17, 0.22, 0, 0.5);
  PathQuadraticTo(Path, -0.17, 0.22, -0.38, 0);
  PathQuadraticTo(Path, -0.17, -0.22, 0, -0.5);
  PathClose(Path);
end;

procedure AddSpade(var Path: TPath);
begin
  PathMoveTo(Path, 0, -0.5);
  PathCubicTo(Path, 0.12, -0.32, 0.5, -0.14, 0.5, 0.1);
  PathCubicTo(Path, 0.5, 0.33, 0.2, 0.4, 0.05, 0.22);
  PathQuadraticTo(Path, 0.08, 0.42, 0.22, 0.5);
  PathLineTo(Path, -0.22, 0.5);
  PathQuadraticTo(Path, -0.08, 0.42, -0.05, 0.22);
  PathCubicTo(Path, -0.2, 0.4, -0.5, 0.33, -0.5, 0.1);
  PathCubicTo(Path, -0.5, -0.14, -0.12, -0.32, 0, -0.5);
  PathClose(Path);
end;

procedure AddClub(var Path: TPath);
begin
  PathAddEllipse(Path, 0, -0.25, 0.22, 0.22);
  PathAddEllipse(Path, -0.26, 0.07, 0.22, 0.22);
  PathAddEllipse(Path, 0.26, 0.07, 0.22, 0.22);
  PathAddEllipse(Path, 0, 0.0, 0.14, 0.14);
  PathMoveTo(Path, -0.05, 0.05);
  PathLineTo(Path, 0.05, 0.05);
  PathQuadraticTo(Path, 0.08, 0.4, 0.22, 0.5);
  PathLineTo(Path, -0.22, 0.5);
  PathQuadraticTo(Path, -0.08, 0.4, -0.05, 0.05);
  PathClose(Path);
end;

function SuitPath(Suit: TSuit): TPath;
begin
  BeginPath(Result);
  case Suit of
    SuitHearts: AddHeart(Result);
    SuitDiamonds: AddDiamond(Result);
    SuitSpades: AddSpade(Result);
  else
    AddClub(Result);
  end;
end;

function SuitInk(Suit: TSuit): TColor;
begin
  if IsRedSuit(Suit) then
    Result := RedInk
  else
    Result := BlackInk;
end;

procedure DrawPip(const Canvas: TCanvas; Suit: TSuit; CentreX, CentreY, Size: Double; UpsideDown: Boolean;
  Color: TColor);
begin
  FillPath(Canvas, SuitPath(Suit), PlaceTransform(CentreX, CentreY, Size, UpsideDown), Color);
end;

end.
