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
  Paths to pixels (ISO 32000-1, 8.5.3): anti-aliased coverage of a
  filled or stroked path, painting coverage in a colour, and clipping.

  Coverage comes from libdrawing's rasterizer: polylines in device
  space, the non-zero or even-odd rule, a byte a pixel over the box the
  shape reaches (cut to a limit, so nothing is ever larger than the
  page). Strokes are made in user space (where the line width and dash
  pattern are given) and then transformed, so a skewed matrix gives a
  skewed pen; a line thinner than a device pixel is drawn one pixel
  wide (8.5.3.2: the thinnest line the device can show).
}
unit Pdf.PathPainting;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  SysUtils,
  Drawing.Paths,
  Drawing.Rasterizer,
  Drawing.Transforms,
  Pdf.Geometry,
  Pdf.Raster;

type
  TCoverage = record
    Box: TPixelBox;
    Values: TCoverageBytes;
  end;

  TStrokeParameters = record
    Width: Double;
    Cap: LongInt;
    Join: LongInt;
    MiterLimit: Double;
    Dash: array of Double;
    DashPhase: Double;
  end;

function ToTransform(const Matrix: TPdfMatrix): TAffineTransform;
{ The coverage of device-space polylines, inside Limit. }
function PolylineCoverage(const Lines: TPolylines; EvenOdd: Boolean; const Limit: TPixelBox): TCoverage;
{ A user-space path filled under Matrix. }
function FillCoverage(const Path: TPath; const Matrix: TPdfMatrix; EvenOdd: Boolean; const Limit: TPixelBox): TCoverage;
{ A user-space path stroked under Matrix. }
function StrokeCoverage(const Path: TPath; const Matrix: TPdfMatrix; const Stroke: TStrokeParameters;
  const Limit: TPixelBox): TCoverage;
{ The device polylines of a stroked user-space path. }
function StrokeOutline(const Path: TPath; const Matrix: TPdfMatrix; const Stroke: TStrokeParameters): TPolylines;
procedure PaintCoverage(const Target: TPaintTarget; const Coverage: TCoverage; Color: LongWord);
{ The clip after intersecting Clip (nil: none) with Coverage: a new mask
  the size of the raster. }
function IntersectClip(Clip: TPdfMask; Width, Height: LongInt; const Coverage: TCoverage): TPdfMask;
function IsEmptyCoverage(const Coverage: TCoverage): Boolean;

implementation

uses
  Math,
  Drawing.Rectangles,
  Drawing.Stroking,
  Drawing.Dashing;

function ToTransform(const Matrix: TPdfMatrix): TAffineTransform;
begin
  Result := MakeTransform(Matrix.A, Matrix.B, Matrix.C, Matrix.D, Matrix.E, Matrix.F);
end;

function IsEmptyCoverage(const Coverage: TCoverage): Boolean;
begin
  Result := IsEmptyBox(Coverage.Box) or (Coverage.Values = nil);
end;

function PolylineCoverage(const Lines: TPolylines; EvenOdd: Boolean; const Limit: TPixelBox): TCoverage;
var
  Shape: TCoverageShape;
  Bounds: TRectangle;
  Area: TRectangle;
  Rule: TFillRule;
begin
  Result.Box := PixelBox(0, 0, 0, 0);
  Result.Values := nil;
  BeginShape(Shape);
  AddPolylinesToShape(Shape, Lines);
  if Shape.Count = 0 then
    Exit;
  Bounds := ShapeSurfaceBounds(Shape, 0, 0);
  Result.Box := IntersectBoxes(PixelBox(Bounds.Left, Bounds.Top, Bounds.Right, Bounds.Bottom), Limit);
  if IsEmptyBox(Result.Box) then
    Exit;
  Area.Left := Result.Box.Left;
  Area.Top := Result.Box.Top;
  Area.Right := Result.Box.Right;
  Area.Bottom := Result.Box.Bottom;
  if EvenOdd then
    Rule := FillRuleEvenOdd
  else
    Rule := FillRuleNonZero;
  Result.Values := ShapeCoverageBytes(Shape, Area, Rule);
end;

function Tolerance(const Matrix: TPdfMatrix): Double;
var
  Scale: Double;
begin
  Scale := MatrixScale(Matrix);
  if Scale <= 1E-9 then
    Result := 1
  else
    Result := 0.2 / Scale;
end;

function FillCoverage(const Path: TPath; const Matrix: TPdfMatrix; EvenOdd: Boolean; const Limit: TPixelBox): TCoverage;
var
  Lines: TPolylines;
begin
  Lines := FlattenPath(Path, ToTransform(Matrix), 0.2);
  Result := PolylineCoverage(Lines, EvenOdd, Limit);
end;

function StrokeOutline(const Path: TPath; const Matrix: TPdfMatrix; const Stroke: TStrokeParameters): TPolylines;
var
  Lines, Dashed: TPolylines;
  Style: TStrokeStyle;
  Thinnest, Scale, DashSum: Double;
  Index: LongInt;
  UsableDash: Boolean;
begin
  Lines := FlattenPath(Path, IdentityTransform, Tolerance(Matrix));
  { The thinnest line: one device pixel across the narrower direction. }
  Scale := Min(Hypot(Matrix.A, Matrix.B), Hypot(Matrix.C, Matrix.D));
  if Scale <= 1E-9 then
    Scale := MatrixScale(Matrix);
  if Scale > 1E-9 then
    Thinnest := 1 / Scale
  else
    Thinnest := 1;
  Style := DefaultStrokeStyle(Max(Stroke.Width, Thinnest));
  case Stroke.Cap of
    1: Style.Cap := LineCapRound;
    2: Style.Cap := LineCapSquare;
  else
    Style.Cap := LineCapButt;
  end;
  case Stroke.Join of
    1: Style.Join := LineJoinRound;
    2: Style.Join := LineJoinBevel;
  else
    Style.Join := LineJoinMiter;
  end;
  Style.MiterLimit := Max(1, Stroke.MiterLimit);
  UsableDash := Length(Stroke.Dash) > 0;
  DashSum := 0;
  for Index := 0 to High(Stroke.Dash) do
  begin
    if (Stroke.Dash[Index] < 0) or IsNan(Stroke.Dash[Index]) then
      UsableDash := False;
    DashSum := DashSum + Stroke.Dash[Index];
  end;
  { Dashes finer than a hundredth of a device pixel would be endless. }
  if UsableDash and (DashSum * Scale > 0.01 * Length(Stroke.Dash)) and (Length(Stroke.Dash) <= 64) then
  begin
    Dashed := DashPolylines(Lines, Stroke.Dash, Stroke.DashPhase);
    Lines := Dashed;
  end;
  Result := StrokePolylines(Lines, Style, Tolerance(Matrix));
  TransformPolylines(Result, ToTransform(Matrix));
end;

function StrokeCoverage(const Path: TPath; const Matrix: TPdfMatrix; const Stroke: TStrokeParameters;
  const Limit: TPixelBox): TCoverage;
begin
  Result := PolylineCoverage(StrokeOutline(Path, Matrix, Stroke), False, Limit);
end;

procedure PaintCoverage(const Target: TPaintTarget; const Coverage: TCoverage; Color: LongWord);
var
  Box: TPixelBox;
  Y, Width: LongInt;
begin
  if IsEmptyCoverage(Coverage) then
    Exit;
  Box := IntersectBoxes(Coverage.Box, Target.Box);
  if IsEmptyBox(Box) then
    Exit;
  Width := Coverage.Box.Right - Coverage.Box.Left;
  for Y := Box.Top to Box.Bottom - 1 do
    PaintSpan(Target, Y, Box.Left, Box.Right - Box.Left,
      @Coverage.Values[(Y - Coverage.Box.Top) * Width + (Box.Left - Coverage.Box.Left)], nil, Color);
end;

function MultiplyCoverage(A, B: LongWord): Byte; inline;
var
  Product: LongWord;
begin
  Product := A * B + 128;
  Result := (Product + (Product shr 8)) shr 8;
end;

function IntersectClip(Clip: TPdfMask; Width, Height: LongInt; const Coverage: TCoverage): TPdfMask;
var
  Box: TPixelBox;
  Y, X, CoverageWidth: LongInt;
  Source: PByte;
  Target, Old: PByte;
begin
  Result := TPdfMask.Create(Width, Height);
  if IsEmptyCoverage(Coverage) then
    Exit;
  Box := IntersectBoxes(Coverage.Box, PixelBox(0, 0, Width, Height));
  if Clip <> nil then
    Box := IntersectBoxes(Box, Clip.Box);
  if IsEmptyBox(Box) then
    Exit;
  CoverageWidth := Coverage.Box.Right - Coverage.Box.Left;
  for Y := Box.Top to Box.Bottom - 1 do
  begin
    Source := @Coverage.Values[(Y - Coverage.Box.Top) * CoverageWidth + (Box.Left - Coverage.Box.Left)];
    Target := Result.Line(Y) + Box.Left;
    if Clip = nil then
      Move(Source^, Target^, Box.Right - Box.Left)
    else
    begin
      Old := Clip.Line(Y) + Box.Left;
      for X := 0 to Box.Right - Box.Left - 1 do
        Target[X] := MultiplyCoverage(Source[X], Old[X]);
    end;
  end;
  Result.Box := Box;
end;

end.
