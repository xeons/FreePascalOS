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
  The card backs: six designs of the system's own, each a pattern in a
  rounded panel inside a white border on the card's paper, drawn from
  vectors at any size and the same either way up.

    Lattice    blue, a diagonal trellis with a bead where the lines cross
    Scales     crimson, rows of overlapping rings
    Stars      night blue, staggered gold stars round a gold ring
    Harlequin  green, diamonds in two shades
    Sunburst   violet, rays from a medallion in the middle
    Dots       teal, staggered dots
}
unit Cards.Backs;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Canvas;

type
  TCardBack = (BackLattice, BackScales, BackStars, BackHarlequin, BackSunburst, BackDots);

const
  CardBackNames: array[TCardBack] of string = ('Lattice', 'Scales', 'Stars', 'Harlequin', 'Sunburst', 'Dots');
  { How the settings name them. }
  CardBackKeys: array[TCardBack] of string = ('lattice', 'scales', 'stars', 'harlequin', 'sunburst', 'dots');

{ The back named Key (any case); Default if none is. }
function CardBackFromKey(const Key: string; Default: TCardBack): TCardBack;
procedure DrawCardBack(const Canvas: TCanvas; Left, Top, Width, Height: LongInt; Back: TCardBack);

implementation

uses
  SysUtils,
  Drawing.Colors,
  Drawing.Rectangles,
  Drawing.Surfaces,
  Drawing.Rasterizer,
  Drawing.Paths,
  Drawing.PaintFilling,
  Drawing.SmoothShapes,
  Drawing.SmoothLines,
  Drawing.SmoothArcs,
  Drawing.SmoothRoundedRectangles,
  Cards.Geometry,
  Cards.Faces,
  Cards.VectorPen;

type
  TBackColors = record
    Ground: TColor;
    Pattern: TColor;
    Accent: TColor;
  end;

const
  BackColors: array[TCardBack] of TBackColors = (
    (Ground: $FF1E4C8A; Pattern: $FF6E9BDD; Accent: $FFD9E6FA),
    (Ground: $FF961C2A; Pattern: $FFE0707C; Accent: $FFF8D6DA),
    (Ground: $FF1A2246; Pattern: $FFF0C94E; Accent: $FFF7E3A1),
    (Ground: $FF1D6847; Pattern: $FF2E9265; Accent: $FFCFEBD9),
    (Ground: $FF482878; Pattern: $FF7752B4; Accent: $FFF0C94E),
    (Ground: $FF0E6B70; Pattern: $FF57B5B3; Accent: $FFD4F0EE));

function CardBackFromKey(const Key: string; Default: TCardBack): TCardBack;
var
  Back: TCardBack;
begin
  for Back := Low(TCardBack) to High(TCardBack) do
    if SameText(CardBackKeys[Back], Trim(Key)) then
      Exit(Back);
  Result := Default;
end;

{ The patterns fill a W x H canvas whose origin is the panel's top left;
  Step is the pattern's repeat. }

procedure DrawLattice(const Canvas: TCanvas; Width, Height: LongInt; Step: Double; const Colors: TBackColors);
var
  Offset: Double;
  Line: Double;
  X, Y: Double;
  Row, Column: LongInt;
  Limit: LongInt;
begin
  Line := Step * 0.12 + 0.5;
  Offset := -Height;
  while Offset < Width + Height do
  begin
    DrawSmoothLine(Canvas, Offset, 0, Offset + Height, Height, Line, Colors.Pattern);
    DrawSmoothLine(Canvas, Offset + Height, 0, Offset, Height, Line, Colors.Pattern);
    Offset := Offset + Step;
  end;
  { The lines cross where X + H/2 and Y - H/2 are multiples of half a
    step of the same parity. }
  Limit := Trunc((Width + Height) / (Step / 2)) + 2;
  for Row := -Limit to Limit do
    for Column := -Limit to Limit do
    begin
      if Odd(Row + Column) then
        Continue;
      X := Column * Step / 2 - Height / 2;
      Y := Row * Step / 2 + Height / 2;
      if (X < -Step) or (Y < -Step) or (X > Width + Step) or (Y > Height + Step) then
        Continue;
      FillSmoothEllipse(Canvas, MakeRectangle(Round(X - Step * 0.13), Round(Y - Step * 0.13), Round(Step * 0.26),
        Round(Step * 0.26)), Colors.Accent);
    end;
end;

procedure DrawScales(const Canvas: TCanvas; Width, Height: LongInt; Step: Double; const Colors: TBackColors);
var
  Row, Column: LongInt;
  X, Y, Radius: Double;
begin
  Radius := Step / 2;
  for Row := 0 to Trunc(Height / Radius) + 1 do
    for Column := -1 to Trunc(Width / Step) + 1 do
    begin
      X := Column * Step + (Row mod 2) * Radius;
      Y := Row * Radius;
      DrawSmoothEllipseOutline(Canvas, MakeRectangle(Round(X - Radius), Round(Y - Radius), Round(Step), Round(Step)),
        Step * 0.08 + 0.5, Colors.Pattern);
    end;
end;

procedure AddStar(var Path: TPath; CentreX, CentreY, Radius: Double);
var
  Point: LongInt;
  Angle: Double;
  Reach: Double;
begin
  for Point := 0 to 9 do
  begin
    Angle := -Pi / 2 + Point * Pi / 5;
    if Point mod 2 = 0 then
      Reach := Radius
    else
      Reach := Radius * 0.42;
    if Point = 0 then
      PathMoveTo(Path, CentreX + Cos(Angle) * Reach, CentreY + Sin(Angle) * Reach)
    else
      PathLineTo(Path, CentreX + Cos(Angle) * Reach, CentreY + Sin(Angle) * Reach);
  end;
  PathClose(Path);
end;

procedure DrawStars(const Canvas: TCanvas; Width, Height: LongInt; Step: Double; const Colors: TBackColors);
var
  Stars: TPath;
  Row, Column: LongInt;
  Ring: Double;
begin
  BeginPath(Stars);
  for Row := 0 to Trunc(Height / Step) + 1 do
    for Column := 0 to Trunc(Width / Step) + 1 do
      AddStar(Stars, Column * Step + (Row mod 2) * Step / 2, Row * Step + Step / 2, Step * 0.22);
  FillPath(Canvas, Stars, PlaceTransform(0, 0, 1, False), Colors.Pattern);
  Ring := Width * 0.3;
  FillSmoothEllipse(Canvas, MakeRectangle(Round(Width / 2 - Ring), Round(Height / 2 - Ring), Round(2 * Ring),
    Round(2 * Ring)), Colors.Ground);
  DrawSmoothEllipseOutline(Canvas, MakeRectangle(Round(Width / 2 - Ring), Round(Height / 2 - Ring), Round(2 * Ring),
    Round(2 * Ring)), Step * 0.1 + 0.6, Colors.Pattern);
  BeginPath(Stars);
  AddStar(Stars, Width / 2, Height / 2, Ring * 0.62);
  FillPath(Canvas, Stars, PlaceTransform(0, 0, 1, False), Colors.Accent);
end;

procedure DrawHarlequin(const Canvas: TCanvas; Width, Height: LongInt; Step: Double; const Colors: TBackColors);
var
  Row, Column: LongInt;
  X, Y, Half: Double;
  Diamond: array[0..3] of TPrecisePoint;
begin
  Half := Step / 2;
  for Row := 0 to Trunc(Height / Step) * 2 + 2 do
    for Column := 0 to Trunc(Width / Step) + 1 do
    begin
      if (Row + Column) mod 2 <> 0 then
        Continue;
      X := Column * Step + (Row mod 2) * Half;
      Y := Row * Step * 0.7;
      Diamond[0] := PrecisePoint(X, Y - Step * 0.7);
      Diamond[1] := PrecisePoint(X + Half, Y);
      Diamond[2] := PrecisePoint(X, Y + Step * 0.7);
      Diamond[3] := PrecisePoint(X - Half, Y);
      FillSmoothPolygon(Canvas, Diamond, Colors.Pattern);
    end;
end;

procedure DrawSunburst(const Canvas: TCanvas; Width, Height: LongInt; Step: Double; const Colors: TBackColors);
var
  Ray: LongInt;
  CentreX, CentreY, Reach, Medallion: Double;
begin
  CentreX := Width / 2;
  CentreY := Height / 2;
  Reach := Sqrt(Sqr(Width) + Sqr(Height));
  for Ray := 0 to 23 do
    if Ray mod 2 = 0 then
      FillSmoothSector(Canvas, CentreX, CentreY, Reach, 0, Ray * Pi / 12, Pi / 12, Colors.Pattern);
  Medallion := Width * 0.24;
  FillSmoothEllipse(Canvas, MakeRectangle(Round(CentreX - Medallion), Round(CentreY - Medallion),
    Round(2 * Medallion), Round(2 * Medallion)), Colors.Ground);
  DrawSmoothEllipseOutline(Canvas, MakeRectangle(Round(CentreX - Medallion), Round(CentreY - Medallion),
    Round(2 * Medallion), Round(2 * Medallion)), Step * 0.12 + 0.6, Colors.Accent);
  Medallion := Medallion * 0.45;
  FillSmoothEllipse(Canvas, MakeRectangle(Round(CentreX - Medallion), Round(CentreY - Medallion),
    Round(2 * Medallion), Round(2 * Medallion)), Colors.Accent);
end;

procedure DrawDots(const Canvas: TCanvas; Width, Height: LongInt; Step: Double; const Colors: TBackColors);
var
  Row, Column: LongInt;
  X, Y, Radius: Double;
begin
  Radius := Step * 0.2;
  for Row := 0 to Trunc(Height / (Step / 2)) + 1 do
    for Column := 0 to Trunc(Width / Step) + 1 do
    begin
      X := Column * Step + (Row mod 2) * Step / 2;
      Y := Row * Step / 2;
      FillSmoothEllipse(Canvas, MakeRectangle(Round(X - Radius), Round(Y - Radius), Round(2 * Radius),
        Round(2 * Radius)), Colors.Pattern);
    end;
end;

procedure DrawPattern(const Canvas: TCanvas; Width, Height: LongInt; Back: TCardBack);
var
  Step: Double;
  Colors: TBackColors;
begin
  Colors := BackColors[Back];
  FillRectangle(Canvas, MakeRectangle(0, 0, Width, Height), Colors.Ground);
  Step := Width / 6;
  if Step < 4 then
    Step := 4;
  case Back of
    BackLattice: DrawLattice(Canvas, Width, Height, Step, Colors);
    BackScales: DrawScales(Canvas, Width, Height, Step, Colors);
    BackStars: DrawStars(Canvas, Width, Height, Step, Colors);
    BackHarlequin: DrawHarlequin(Canvas, Width, Height, Step, Colors);
    BackSunburst: DrawSunburst(Canvas, Width, Height, Step, Colors);
    BackDots: DrawDots(Canvas, Width, Height, Step, Colors);
  end;
end;

procedure DrawCardBack(const Canvas: TCanvas; Left, Top, Width, Height: LongInt; Back: TCardBack);
var
  Inset: LongInt;
  PanelWidth, PanelHeight: LongInt;
  Layer: TSurface;
  LayerCanvas: TCanvas;
  Shape: TCoverageShape;
  Mask: TCoverageMask;
  Radius: Double;
  SurfaceLeft, SurfaceTop: LongInt;
begin
  DrawCardPaper(Canvas, Left, Top, Width, Height);
  Inset := Round(Width * 0.07);
  if Inset < 2 then
    Inset := 2;
  PanelWidth := Width - 2 * Inset;
  PanelHeight := Height - 2 * Inset;
  if (PanelWidth <= 0) or (PanelHeight <= 0) then
    Exit;
  if not CreateSurface(Layer, PanelWidth, PanelHeight, ColorTransparent) then
    Exit;
  try
    BeginCanvas(LayerCanvas, Layer);
    DrawPattern(LayerCanvas, PanelWidth, PanelHeight, Back);
    SurfaceLeft := Left + Inset + Canvas.OriginX;
    SurfaceTop := Top + Inset + Canvas.OriginY;
    Radius := CardCornerRadius(Width) * 0.6;
    BeginShape(Shape);
    AddShapeRoundedRectangle(Shape, SurfaceLeft, SurfaceTop, SurfaceLeft + PanelWidth, SurfaceTop + PanelHeight,
      Radius, True);
    Mask := MaskFromShape(Shape, FillRuleNonZero, MakeRectangle(SurfaceLeft, SurfaceTop, PanelWidth, PanelHeight));
    DrawSurfaceMasked(Canvas, Layer, SurfaceLeft, SurfaceTop, 255, @Mask);
    DrawSmoothRoundedRectangleOutline(Canvas, MakeRectangle(Left + Inset, Top + Inset, PanelWidth, PanelHeight),
      Radius, Width * 0.012 + 0.6, BackColors[Back].Accent);
  finally
    FreeSurface(Layer);
  end;
end;

end.
