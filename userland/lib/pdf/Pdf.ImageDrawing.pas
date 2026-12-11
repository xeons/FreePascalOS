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
  Drawing a decoded image (ISO 32000-1, 8.9.4 and 8.9.6.2): the unit
  square of image space goes through a matrix to device pixels, and
  every device pixel the square touches is painted, row by row through
  PaintSpan.

  Each device pixel's centre is taken back into the image. Its coverage
  comes from its distance to the square's four edges, measured across
  each pair of opposite edges (so thin images and edges at any angle
  are smooth). Its colour is sampled four ways:
    nearest, when the image is drawn about one image pixel to a device
      pixel along the axes (no blurring of what is already sharp);
    bilinear from the image, when it is magnified or only a little
      shrunk, or the image asks for /Interpolate;
    bilinear from a mipmap level (each level half the one above), when
      it is shrunk to less than half, so every image pixel still counts.
  A stencil image's samples are only alpha: they scale the coverage of
  the fill colour.
}
unit Pdf.ImageDrawing;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  SysUtils,
  Pdf.Geometry,
  Pdf.Raster,
  Pdf.ImageModel;

procedure DrawImageThrough(const Target: TPaintTarget; Image: TPdfImage; const ImageToDevice: TPdfMatrix;
  StencilColor: LongWord);

implementation

uses
  Math;

type
  TSamplingKind = (SampleNearest, SampleBilinear);

  { How device pixels map back into the image and how to sample there. }
  TDrawingPlan = record
    Inverse: TPdfMatrix;
    { Lengths of the gradients of s and t (image unit space) per device pixel. }
    SGradient: Double;
    TGradient: Double;
    Kind: TSamplingKind;
    Level: TImageLevel;
    { Image unit space to level pixels. }
    ScaleX: Double;
    ScaleY: Double;
  end;

{ How much of a pixel lies between two parallel edges, given the
  distances (in pixels) of its centre inside each. }
function BandOverlap(First, Second: Double): Double; inline;
begin
  Result := Min(First, 0.5) + Min(Second, 0.5);
  if Result < 0 then
    Result := 0
  else if Result > 1 then
    Result := 1;
end;

function NearlyEqual(First, Second: Double): Boolean; inline;
begin
  Result := Abs(First - Second) < 0.01;
end;

procedure ChooseSampling(Image: TPdfImage; var Plan: TDrawingPlan);
var
  UAcrossX, UAcrossY, VAcrossX, VAcrossY, StepX, StepY, Ratio: Double;
  LevelIndex: LongInt;
  AxisAligned: Boolean;
begin
  { Image pixels moved by one device pixel to the right and down. }
  UAcrossX := Image.Width * Plan.Inverse.A;
  UAcrossY := Image.Width * Plan.Inverse.C;
  VAcrossX := -Image.Height * Plan.Inverse.B;
  VAcrossY := -Image.Height * Plan.Inverse.D;
  StepX := Hypot(UAcrossX, VAcrossX);
  StepY := Hypot(UAcrossY, VAcrossY);
  Ratio := Max(StepX, StepY);
  AxisAligned := ((Abs(UAcrossY) < 1e-6) and (Abs(VAcrossX) < 1e-6)) or
    ((Abs(UAcrossX) < 1e-6) and (Abs(VAcrossY) < 1e-6));
  Image.GetLevel(0, Plan.Level);
  if AxisAligned and NearlyEqual(StepX, 1) and NearlyEqual(StepY, 1) and not Image.Interpolate then
    Plan.Kind := SampleNearest
  else
  begin
    Plan.Kind := SampleBilinear;
    if Ratio >= 2 then
    begin
      LevelIndex := Min(Floor(Log2(Ratio)), Image.LevelCount - 1);
      Image.GetLevel(LevelIndex, Plan.Level);
    end;
  end;
  Plan.ScaleX := Plan.Level.Width;
  Plan.ScaleY := Plan.Level.Height;
end;

function SampleNearestAt(const Level: TImageLevel; U, V: Double): LongWord; inline;
var
  Column, Row: LongInt;
begin
  Column := Floor(U);
  Row := Floor(V);
  if Column < 0 then
    Column := 0
  else if Column >= Level.Width then
    Column := Level.Width - 1;
  if Row < 0 then
    Row := 0
  else if Row >= Level.Height then
    Row := Level.Height - 1;
  Result := Level.Pixels[SizeInt(Row) * Level.Width + Column];
end;

function BlendChannel(TopLeft, TopRight, BottomLeft, BottomRight: LongWord; Shift: LongInt;
  WeightX, WeightY: LongWord): LongWord; inline;
var
  Top, Bottom: LongWord;
begin
  Top := ((TopLeft shr Shift) and $FF) * (256 - WeightX) + ((TopRight shr Shift) and $FF) * WeightX;
  Bottom := ((BottomLeft shr Shift) and $FF) * (256 - WeightX) + ((BottomRight shr Shift) and $FF) * WeightX;
  Result := ((Top * (256 - WeightY) + Bottom * WeightY + 32768) shr 16) shl Shift;
end;

function SampleBilinearAt(const Level: TImageLevel; U, V: Double): LongWord;
var
  Left, Top, Right, Bottom: LongInt;
  WeightX, WeightY: LongWord;
  TopLeft, TopRight, BottomLeft, BottomRight: LongWord;
  Line, NextLine: SizeInt;
begin
  U := U - 0.5;
  V := V - 0.5;
  if U < 0 then
    U := 0;
  if V < 0 then
    V := 0;
  if U > Level.Width - 1 then
    U := Level.Width - 1;
  if V > Level.Height - 1 then
    V := Level.Height - 1;
  Left := Trunc(U);
  Top := Trunc(V);
  WeightX := Round((U - Left) * 256);
  WeightY := Round((V - Top) * 256);
  Right := Min(Left + 1, Level.Width - 1);
  Bottom := Min(Top + 1, Level.Height - 1);
  Line := SizeInt(Top) * Level.Width;
  NextLine := SizeInt(Bottom) * Level.Width;
  TopLeft := Level.Pixels[Line + Left];
  TopRight := Level.Pixels[Line + Right];
  BottomLeft := Level.Pixels[NextLine + Left];
  BottomRight := Level.Pixels[NextLine + Right];
  if (TopLeft = TopRight) and (TopLeft = BottomLeft) and (TopLeft = BottomRight) then
    Exit(TopLeft);
  Result := BlendChannel(TopLeft, TopRight, BottomLeft, BottomRight, 24, WeightX, WeightY) or
    BlendChannel(TopLeft, TopRight, BottomLeft, BottomRight, 16, WeightX, WeightY) or
    BlendChannel(TopLeft, TopRight, BottomLeft, BottomRight, 8, WeightX, WeightY) or
    BlendChannel(TopLeft, TopRight, BottomLeft, BottomRight, 0, WeightX, WeightY);
end;

{ Narrows Low..High (pixel centres along a row) to where Start + Step * x
  lies strictly between Minimum and Maximum. }
procedure NarrowRange(Start, Step, Minimum, Maximum: Double; var Low, High: Double);
var
  First, Second: Double;
begin
  if Abs(Step) < 1e-12 then
  begin
    if (Start <= Minimum) or (Start >= Maximum) then
    begin
      Low := 1;
      High := 0;
    end;
    Exit;
  end;
  First := (Minimum - Start) / Step;
  Second := (Maximum - Start) / Step;
  if First > Second then
  begin
    Low := Max(Low, Second);
    High := Min(High, First);
  end
  else
  begin
    Low := Max(Low, First);
    High := Min(High, Second);
  end;
end;

procedure DeviceBounds(const ImageToDevice: TPdfMatrix; const Limit: TPixelBox; out Box: TPixelBox);
var
  Corners: array[0..3] of TPdfPoint;
  Left, Top, Right, Bottom: Double;
  Index: LongInt;
begin
  Corners[0] := ApplyMatrix(ImageToDevice, 0, 0);
  Corners[1] := ApplyMatrix(ImageToDevice, 1, 0);
  Corners[2] := ApplyMatrix(ImageToDevice, 1, 1);
  Corners[3] := ApplyMatrix(ImageToDevice, 0, 1);
  Left := Corners[0].X;
  Right := Left;
  Top := Corners[0].Y;
  Bottom := Top;
  for Index := 1 to 3 do
  begin
    Left := Min(Left, Corners[Index].X);
    Right := Max(Right, Corners[Index].X);
    Top := Min(Top, Corners[Index].Y);
    Bottom := Max(Bottom, Corners[Index].Y);
  end;
  Left := Max(Left - 1, Limit.Left);
  Top := Max(Top - 1, Limit.Top);
  Right := Min(Right + 1, Limit.Right);
  Bottom := Min(Bottom + 1, Limit.Bottom);
  if (Left >= Right) or (Top >= Bottom) then
  begin
    Box := PixelBox(0, 0, 0, 0);
    Exit;
  end;
  Box := PixelBox(Floor(Left), Floor(Top), Ceil(Right), Ceil(Bottom));
  Box := IntersectBoxes(Box, Limit);
end;

procedure DrawRow(const Target: TPaintTarget; Image: TPdfImage; const Plan: TDrawingPlan; const Box: TPixelBox;
  Y: LongInt; StencilColor: LongWord; Coverage: PByte; Colors: PLongWord);
var
  CenterY, SRow, TRow, Low, High, S, T, Strength, U, V: Double;
  First, Last, X, Index: LongInt;
  Sample, Opacity: LongWord;
begin
  CenterY := Y + 0.5;
  SRow := Plan.Inverse.C * CenterY + Plan.Inverse.E;
  TRow := Plan.Inverse.D * CenterY + Plan.Inverse.F;
  Low := Box.Left;
  High := Box.Right;
  NarrowRange(SRow, Plan.Inverse.A, -0.5 * Plan.SGradient, 1 + 0.5 * Plan.SGradient, Low, High);
  NarrowRange(TRow, Plan.Inverse.B, -0.5 * Plan.TGradient, 1 + 0.5 * Plan.TGradient, Low, High);
  if Low >= High then
    Exit;
  First := Max(Box.Left, Floor(Low - 0.5));
  Last := Min(Box.Right - 1, Ceil(High - 0.5));
  if First > Last then
    Exit;
  for X := First to Last do
  begin
    Index := X - First;
    S := SRow + Plan.Inverse.A * (X + 0.5);
    T := TRow + Plan.Inverse.B * (X + 0.5);
    Strength := BandOverlap(S / Plan.SGradient, (1 - S) / Plan.SGradient) *
      BandOverlap(T / Plan.TGradient, (1 - T) / Plan.TGradient);
    if Strength <= 0 then
    begin
      Coverage[Index] := 0;
      Colors[Index] := 0;
      Continue;
    end;
    U := S * Plan.ScaleX;
    V := (1 - T) * Plan.ScaleY;
    if Plan.Kind = SampleNearest then
      Sample := SampleNearestAt(Plan.Level, U, V)
    else
      Sample := SampleBilinearAt(Plan.Level, U, V);
    if Image.IsStencil then
    begin
      Opacity := Sample shr 24;
      Coverage[Index] := Round(Strength * Opacity);
    end
    else
    begin
      Coverage[Index] := Round(Strength * 255);
      Colors[Index] := Sample;
    end;
  end;
  if Image.IsStencil then
    PaintSpan(Target, Y, First, Last - First + 1, Coverage, nil, StencilColor)
  else
    PaintSpan(Target, Y, First, Last - First + 1, Coverage, Colors, 0);
end;

procedure DrawImageThrough(const Target: TPaintTarget; Image: TPdfImage; const ImageToDevice: TPdfMatrix;
  StencilColor: LongWord);
var
  Plan: TDrawingPlan;
  Box: TPixelBox;
  Coverage: array of Byte;
  Colors: array of LongWord;
  Y: LongInt;
begin
  if (Image = nil) or (Target.Raster = nil) or (Image.Width < 1) or (Image.Height < 1) or
    (Length(Image.Pixels) < SizeInt(Image.Width) * Image.Height) then
    Exit;
  if not IsFiniteMatrix(ImageToDevice) or not InvertMatrix(ImageToDevice, Plan.Inverse) or
    not IsFiniteMatrix(Plan.Inverse) then
    Exit;
  DeviceBounds(ImageToDevice, Target.Box, Box);
  if IsEmptyBox(Box) then
    Exit;
  Plan.SGradient := Hypot(Plan.Inverse.A, Plan.Inverse.C);
  Plan.TGradient := Hypot(Plan.Inverse.B, Plan.Inverse.D);
  if (Plan.SGradient < 1e-12) or (Plan.TGradient < 1e-12) then
    Exit;
  ChooseSampling(Image, Plan);
  SetLength(Coverage, Box.Right - Box.Left + 1);
  SetLength(Colors, Box.Right - Box.Left + 1);
  for Y := Box.Top to Box.Bottom - 1 do
    DrawRow(Target, Image, Plan, Box, Y, StencilColor, @Coverage[0], @Colors[0]);
end;

end.
