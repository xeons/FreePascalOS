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
  The ranks printed in a card's corners (A, 2 to 10, J, Q, K) as stroked
  lines of the cards' own lettering, so they can be drawn upside down in
  the opposite corner like the pips. Each is drawn in a box 0.6 wide and
  1 high (the origin its top left), the stroke about an eighth of the
  height.
}
unit Cards.RankGlyphs;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Colors,
  Drawing.Canvas,
  Drawing.Paths,
  Cards.Deck;

const
  GlyphWidth = 0.6;
  GlyphStroke = 0.13;

function RankPath(Rank: TRank): TPath;
{ The rank Height pixels high with its box's top left at (Left, Top);
  upside down it is turned within the same box. }
procedure DrawRank(const Canvas: TCanvas; Rank: TRank; Left, Top, Height: Double; UpsideDown: Boolean;
  Color: TColor);

implementation

uses
  Drawing.Transforms,
  Cards.VectorPen;

procedure Line(var Path: TPath; FromX, FromY, ToX, ToY: Double);
begin
  PathMoveTo(Path, FromX, FromY);
  PathLineTo(Path, ToX, ToY);
end;

procedure AddDigit(var Path: TPath; Rank: TRank);
begin
  case Rank of
    2:
      begin
        PathMoveTo(Path, 0.05, 0.24);
        PathCubicTo(Path, 0.08, 0.0, 0.53, -0.02, 0.55, 0.26);
        PathCubicTo(Path, 0.57, 0.47, 0.25, 0.62, 0.04, 0.98);
        PathLineTo(Path, 0.58, 0.98);
      end;
    3:
      begin
        PathMoveTo(Path, 0.05, 0.12);
        PathCubicTo(Path, 0.2, -0.04, 0.55, 0.02, 0.53, 0.25);
        PathCubicTo(Path, 0.51, 0.43, 0.33, 0.46, 0.22, 0.46);
        PathCubicTo(Path, 0.6, 0.46, 0.62, 0.76, 0.54, 0.87);
        PathCubicTo(Path, 0.44, 1.03, 0.1, 1.0, 0.03, 0.87);
      end;
    4:
      begin
        PathMoveTo(Path, 0.45, 0.98);
        PathLineTo(Path, 0.45, 0.02);
        PathLineTo(Path, 0.02, 0.7);
        PathLineTo(Path, 0.6, 0.7);
      end;
    5:
      begin
        PathMoveTo(Path, 0.55, 0.02);
        PathLineTo(Path, 0.11, 0.02);
        PathLineTo(Path, 0.07, 0.45);
        PathCubicTo(Path, 0.3, 0.31, 0.6, 0.4, 0.58, 0.69);
        PathCubicTo(Path, 0.56, 1.02, 0.15, 1.03, 0.03, 0.86);
      end;
    6:
      begin
        PathMoveTo(Path, 0.5, 0.06);
        PathCubicTo(Path, 0.22, -0.06, 0.03, 0.23, 0.04, 0.62);
        PathCubicTo(Path, 0.05, 1.02, 0.56, 1.02, 0.56, 0.68);
        PathCubicTo(Path, 0.56, 0.38, 0.12, 0.36, 0.05, 0.62);
      end;
    7:
      begin
        PathMoveTo(Path, 0.02, 0.02);
        PathLineTo(Path, 0.58, 0.02);
        PathCubicTo(Path, 0.4, 0.3, 0.26, 0.6, 0.22, 0.98);
      end;
    8:
      begin
        PathMoveTo(Path, 0.3, 0.47);
        PathCubicTo(Path, 0.06, 0.45, 0.06, 0.02, 0.3, 0.02);
        PathCubicTo(Path, 0.54, 0.02, 0.54, 0.45, 0.3, 0.47);
        PathCubicTo(Path, 0.0, 0.49, 0.02, 0.98, 0.3, 0.98);
        PathCubicTo(Path, 0.58, 0.98, 0.6, 0.49, 0.3, 0.47);
      end;
    9:
      begin
        PathMoveTo(Path, 0.1, 0.94);
        PathCubicTo(Path, 0.38, 1.06, 0.57, 0.77, 0.56, 0.38);
        PathCubicTo(Path, 0.55, -0.02, 0.04, -0.02, 0.04, 0.32);
        PathCubicTo(Path, 0.04, 0.62, 0.48, 0.64, 0.55, 0.38);
      end;
    10:
      begin
        Line(Path, 0.0, 0.16, 0.12, 0.02);
        PathLineTo(Path, 0.12, 0.98);
        PathAddEllipse(Path, 0.44, 0.5, 0.15, 0.47);
      end;
  end;
end;

function RankPath(Rank: TRank): TPath;
begin
  BeginPath(Result);
  case Rank of
    RankAce:
      begin
        PathMoveTo(Result, 0.02, 0.98);
        PathLineTo(Result, 0.3, 0.02);
        PathLineTo(Result, 0.58, 0.98);
        Line(Result, 0.12, 0.66, 0.48, 0.66);
      end;
    RankJack:
      begin
        Line(Result, 0.22, 0.02, 0.58, 0.02);
        PathMoveTo(Result, 0.47, 0.02);
        PathLineTo(Result, 0.47, 0.7);
        PathCubicTo(Result, 0.47, 1.02, 0.06, 1.04, 0.03, 0.74);
      end;
    RankQueen:
      begin
        PathAddEllipse(Result, 0.3, 0.47, 0.27, 0.45);
        Line(Result, 0.34, 0.72, 0.58, 0.99);
      end;
    RankKing:
      begin
        Line(Result, 0.05, 0.02, 0.05, 0.98);
        Line(Result, 0.57, 0.02, 0.06, 0.6);
        Line(Result, 0.24, 0.4, 0.58, 0.98);
      end;
  else
    AddDigit(Result, Rank);
  end;
end;

procedure DrawRank(const Canvas: TCanvas; Rank: TRank; Left, Top, Height: Double; UpsideDown: Boolean;
  Color: TColor);
var
  Transform: TAffineTransform;
begin
  if UpsideDown then
    Transform := PlaceTransform(Left + GlyphWidth * Height, Top + Height, Height, True)
  else
    Transform := PlaceTransform(Left, Top, Height, False);
  StrokePath(Canvas, RankPath(Rank), Transform, GlyphStroke * Height, Color);
end;

end.
