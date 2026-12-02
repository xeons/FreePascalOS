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
  Soft drop shadows under windows and pop-ups (Server.WindowShapes says
  which have one and how big): the window's frame, moved down by the
  shadow's offset and blurred by a Gaussian whose spread is half the
  shadow's size, in the theme's shadow colour (its alpha is the
  darkest). A rectangle blurred that way is the product of the blur
  across and the blur down, each a difference of two error functions,
  so a shadow costs a row and a column of numbers and a multiplication
  for each pixel. It is drawn before the window, over what is behind,
  and only where the window does not cover it.
}
unit Server.WindowShadows;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Canvas,
  Server.Windows;

procedure DrawWindowShadow(const Canvas: TCanvas; Window: TServerWindow);

implementation

uses
  Drawing.Rectangles,
  Drawing.Regions,
  Drawing.Colors,
  Drawing.CoverageBlending,
  Windowing.Theme,
  Server.WindowShapes;

type
  TProfile = array of Double;

{ The error function (Abramowitz and Stegun 7.1.26, within 1.5e-7). }
function ErrorFunction(X: Double): Double;
var
  T: Double;
  Sign: Double;
begin
  Sign := 1;
  if X < 0 then
  begin
    Sign := -1;
    X := -X;
  end;
  T := 1 / (1 + 0.3275911 * X);
  Result := 1 - (((((1.061405429 * T - 1.453152027) * T) + 1.421413741) * T - 0.284496736) * T + 0.254829592) * T *
    Exp(-X * X);
  Result := Sign * Result;
end;

{ How much of a blurred span from First to Last (pixel edges) reaches
  each pixel from Start, Count of them. }
function BlurredSpan(Start, Count: LongInt; First, Last, Spread: Double): TProfile;
var
  Index: LongInt;
  Middle: Double;
  Scale: Double;
begin
  Result := nil;
  SetLength(Result, Count);
  Scale := 1 / (Spread * Sqrt(2));
  for Index := 0 to Count - 1 do
  begin
    Middle := Start + Index + 0.5;
    Result[Index] := 0.5 * (ErrorFunction((Middle - First) * Scale) - ErrorFunction((Middle - Last) * Scale));
  end;
end;

procedure DrawWindowShadow(const Canvas: TCanvas; Window: TServerWindow);
var
  Size: LongInt;
  Offset: LongInt;
  Frame: TRectangle;
  Visual: TRectangle;
  Area: TRectangle;
  Across: TProfile;
  Down: TProfile;
  Mask: array of Byte;
  Spread: Double;
  Darkest: Double;
  Y: LongInt;
  Radius: LongInt;
  CoveredLeft: LongInt;
  CoveredRight: LongInt;
  Color: TColor;

  { The mask's values from Left to Right (buffer pixels) on row Y. }
  procedure BlendRun(Left, Right: LongInt);
  var
    Column: LongInt;
  begin
    if Left < Area.Left then
      Left := Area.Left;
    if Right > Area.Right then
      Right := Area.Right;
    if Right <= Left then
      Exit;
    for Column := Left to Right - 1 do
      Mask[Column - Left] := Byte(Round(Darkest * Across[Column - Visual.Left] * Down[Y - Visual.Top]));
    BlendMaskSpan(Canvas, Y, Left, @Mask[0], Right - Left, Color);
  end;

begin
  WindowShadowExtent(Window, Size, Offset);
  if Size <= 0 then
    Exit;
  Frame := OffsetRectangle(FrameRectangle(Window), Canvas.OriginX, Canvas.OriginY);
  Visual := OffsetRectangle(VisualRectangle(Window), Canvas.OriginX, Canvas.OriginY);
  if not IntersectRectangles(Visual, RegionBounds(Canvas.Clip), Area) then
    Exit;
  Spread := Size / 2;
  Across := BlurredSpan(Visual.Left, RectangleWidth(Visual), Frame.Left, Frame.Right, Spread);
  Down := BlurredSpan(Visual.Top, RectangleHeight(Visual), Frame.Top + Offset, Frame.Bottom + Offset, Spread);
  Mask := nil;
  SetLength(Mask, RectangleWidth(Area));
  { The colour at full strength; its alpha goes into the mask. }
  Darkest := AlphaOf(Theme.ShadowColor);
  Color := Theme.ShadowColor or $FF000000;
  Radius := WindowCornerRadius(Window);
  { Nothing is drawn where the window covers it. }
  CoveredLeft := Frame.Left + Radius;
  CoveredRight := Frame.Right - Radius;
  for Y := Area.Top to Area.Bottom - 1 do
    if (Y >= Frame.Top + Radius) and (Y < Frame.Bottom - Radius) then
    begin
      BlendRun(Visual.Left, Frame.Left);
      BlendRun(Frame.Right, Visual.Right);
    end
    else if (Y >= Frame.Top) and (Y < Frame.Bottom) then
    begin
      { Beside the corners' squares, which show it round them. }
      BlendRun(Visual.Left, CoveredLeft);
      BlendRun(CoveredRight, Visual.Right);
    end
    else
      BlendRun(Visual.Left, Visual.Right);
end;

end.
