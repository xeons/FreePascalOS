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
  Filling and stroking vector paths (Drawing.Paths) on a canvas,
  anti-aliased: what the card faces, backs and table pieces are drawn
  with. Paths are made in a space of their own (a pip in a unit square,
  say) and placed by a transform.
}
unit Cards.VectorPen;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Colors,
  Drawing.Canvas,
  Drawing.Transforms,
  Drawing.Paths;

{ Placement: (X, Y) is where the path's origin goes, Scale its unit,
  UpsideDown turns it half a turn about its origin. }
function PlaceTransform(X, Y, Scale: Double; UpsideDown: Boolean): TAffineTransform;
procedure FillPath(const Canvas: TCanvas; const Path: TPath; const Transform: TAffineTransform; Color: TColor);
{ Overlapping parts of the path cancel out (rings, holes). }
procedure FillPathEvenOdd(const Canvas: TCanvas; const Path: TPath; const Transform: TAffineTransform;
  Color: TColor);
{ A vertical gradient from TopColor at canvas line Top to BottomColor at
  Bottom. }
procedure FillPathGradient(const Canvas: TCanvas; const Path: TPath; const Transform: TAffineTransform;
  Top, Bottom: Double; TopColor, BottomColor: TColor);
{ Lines Width wide (in canvas pixels) along the path, round ends and
  corners. }
procedure StrokePath(const Canvas: TCanvas; const Path: TPath; const Transform: TAffineTransform; Width: Double;
  Color: TColor);

implementation

uses
  Drawing.Rasterizer,
  Drawing.Stroking,
  Drawing.Paints,
  Drawing.PaintFilling;

const
  Tolerance = 0.1;

{ FillShapeWithPaint works in the surface's coordinates, FillShape in
  the canvas's: the transform to the surface adds the canvas's origin. }
function ToSurface(const Canvas: TCanvas; const Transform: TAffineTransform): TAffineTransform;
begin
  Result := CombineTransforms(TranslationTransform(Canvas.OriginX, Canvas.OriginY), Transform);
end;

function PlaceTransform(X, Y, Scale: Double; UpsideDown: Boolean): TAffineTransform;
begin
  Result := ScalingTransform(Scale, Scale);
  if UpsideDown then
    Result := CombineTransforms(RotationTransform(180), Result);
  Result := CombineTransforms(TranslationTransform(X, Y), Result);
end;

procedure FillPath(const Canvas: TCanvas; const Path: TPath; const Transform: TAffineTransform; Color: TColor);
var
  Shape: TCoverageShape;
begin
  BeginShape(Shape);
  AddPolylinesToShape(Shape, FlattenPath(Path, Transform, Tolerance));
  FillShape(Canvas, Shape, Color);
end;

procedure FillPathEvenOdd(const Canvas: TCanvas; const Path: TPath; const Transform: TAffineTransform;
  Color: TColor);
var
  Shape: TCoverageShape;
begin
  BeginShape(Shape);
  AddPolylinesToShape(Shape, FlattenPath(Path, ToSurface(Canvas, Transform), Tolerance));
  FillShapeWithPaint(Canvas, Shape, FillRuleEvenOdd, SolidPaint(Color), 255, nil);
end;

procedure FillPathGradient(const Canvas: TCanvas; const Path: TPath; const Transform: TAffineTransform;
  Top, Bottom: Double; TopColor, BottomColor: TColor);
var
  Shape: TCoverageShape;
  Stops: TGradientStops;
  Paint: TPaint;
begin
  BeginShape(Shape);
  AddPolylinesToShape(Shape, FlattenPath(Path, ToSurface(Canvas, Transform), Tolerance));
  SetLength(Stops, 2);
  Stops[0].Offset := 0;
  Stops[0].Color := TopColor;
  Stops[1].Offset := 1;
  Stops[1].Color := BottomColor;
  Paint := LinearGradientPaint(0, Top + Canvas.OriginY, 0, Bottom + Canvas.OriginY, Stops, SpreadPad,
    IdentityTransform);
  PreparePaint(Paint);
  FillShapeWithPaint(Canvas, Shape, FillRuleNonZero, Paint, 255, nil);
end;

procedure StrokePath(const Canvas: TCanvas; const Path: TPath; const Transform: TAffineTransform; Width: Double;
  Color: TColor);
var
  Shape: TCoverageShape;
  Style: TStrokeStyle;
  Lines: TPolylines;
begin
  Style := DefaultStrokeStyle(Width);
  Style.Cap := LineCapRound;
  Style.Join := LineJoinRound;
  Lines := FlattenPath(Path, ToSurface(Canvas, Transform), Tolerance);
  BeginShape(Shape);
  AddPolylinesToShape(Shape, StrokePolylines(Lines, Style, Tolerance));
  FillShapeWithPaint(Canvas, Shape, FillRuleNonZero, SolidPaint(Color), 255, nil);
end;

end.
