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
  The colour dialog's mixing controls (Controls.ColorModels' scales):

  - TColorSpectrum: every hue across (0 at the left to 239 at the right)
    and saturation up (240 at the top, grey at the bottom), at the
    middle luminance; a cross hair marks the hue and saturation chosen.
    A click or a drag moves it there, the arrow keys a step (OnChange).
  - TLuminanceBar: the chosen hue and saturation from white at the top
    through the pure colour to black at the bottom, with an arrow beside
    it at the luminance chosen; a click or a drag on the bar or the
    arrow's column, or Up and Down, moves it (OnChange).
  - TColorSolidBox: the colour chosen, in two halves (Color and Solid:
    the screen shows every colour solid, so both are the colour).
}
unit Controls.ColorSpectrum;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Colors,
  Drawing.Rectangles,
  Drawing.Canvas,
  Controls.Base;

type
  TColorSpectrum = class(TControl)
  private
    FHue: LongInt;
    FSaturation: LongInt;
    FTracking: Boolean;
    function InnerBox: TRectangle;
    procedure TakePoint(X, Y: LongInt);
  protected
    procedure Paint(var Canvas: TCanvas); override;
    procedure PointerDown(X, Y: LongInt; Button: LongWord); override;
    procedure PointerMove(X, Y: LongInt; Buttons: LongWord); override;
    procedure PointerUp(X, Y: LongInt; Button: LongWord); override;
    procedure PointerCaptureLost; override;
    function KeyDown(Code, Character, Modifiers: LongWord): Boolean; override;
    procedure FocusChanged; override;
  public
    constructor Create(AParent: TControl); override;
    { Sets both (kept within their ranges) without OnChange. }
    procedure SetHueAndSaturation(AHue, ASaturation: LongInt);
    property Hue: LongInt read FHue;
    property Saturation: LongInt read FSaturation;
  end;

  TLuminanceBar = class(TControl)
  private
    FHue: LongInt;
    FSaturation: LongInt;
    FLuminance: LongInt;
    FTracking: Boolean;
    function BarBox: TRectangle;
    procedure TakePoint(Y: LongInt);
  protected
    procedure Paint(var Canvas: TCanvas); override;
    procedure PointerDown(X, Y: LongInt; Button: LongWord); override;
    procedure PointerMove(X, Y: LongInt; Buttons: LongWord); override;
    procedure PointerUp(X, Y: LongInt; Button: LongWord); override;
    procedure PointerCaptureLost; override;
    function KeyDown(Code, Character, Modifiers: LongWord): Boolean; override;
    procedure FocusChanged; override;
  public
    constructor Create(AParent: TControl); override;
    { Sets them (within their ranges) without OnChange. }
    procedure SetColorAt(AHue, ASaturation, ALuminance: LongInt);
    property Luminance: LongInt read FLuminance;
  end;

  TColorSolidBox = class(TControl)
  private
    FColor: TColor;
    procedure SetColor(Value: TColor);
  protected
    procedure Paint(var Canvas: TCanvas); override;
  public
    property Color: TColor read FColor write SetColor;
  end;

implementation

uses
  Abi.SystemCalls,
  Windowing.Theme,
  Windowing.Connection,
  Controls.Keys,
  Controls.Painting,
  Controls.OutlinedParts,
  Controls.ColorModels;

const
  { Logical units: the luminance bar's width (the rest of the control
    is the arrow's column). }
  BarWidth = 12;

function Within(Value, Lowest, Highest: LongInt): LongInt;
begin
  if Value < Lowest then
    Result := Lowest
  else if Value > Highest then
    Result := Highest
  else
    Result := Value;
end;

{ A sunken frame, or an outlined one in an outlined theme, around Box;
  the area inside it. }
function DrawFrame(const Canvas: TCanvas; const Box: TRectangle): TRectangle;
begin
  if Theme.OutlinedLook then
  begin
    DrawRectangleOutline(Canvas, Box, Theme.Outline);
    Result := InflateRectangle(Box, -1);
  end
  else
  begin
    DrawSunkenBevel(Canvas, Box);
    Result := InflateRectangle(Box, -2);
  end;
end;

function FrameInset: LongInt;
begin
  if Theme.OutlinedLook then
    Result := 1
  else
    Result := 2;
end;

{ --- TColorSpectrum -------------------------------------------------------- }

constructor TColorSpectrum.Create(AParent: TControl);
begin
  inherited Create(AParent);
  CanFocus := True;
  FHue := 0;
  FSaturation := HighestSaturation;
end;

function TColorSpectrum.InnerBox: TRectangle;
begin
  Result := InflateRectangle(MakeRectangle(0, 0, RectangleWidth(PixelBounds), RectangleHeight(PixelBounds)),
    -FrameInset);
end;

procedure TColorSpectrum.SetHueAndSaturation(AHue, ASaturation: LongInt);
begin
  AHue := Within(AHue, 0, HueSteps - 1);
  ASaturation := Within(ASaturation, 0, HighestSaturation);
  if (AHue = FHue) and (ASaturation = FSaturation) then
    Exit;
  FHue := AHue;
  FSaturation := ASaturation;
  Invalidate;
end;

procedure TColorSpectrum.Paint(var Canvas: TCanvas);
var
  Inner: TRectangle;
  Width, Height: LongInt;
  Column: LongInt;
  ColumnHue: LongInt;
  X, Y: LongInt;
  Arm, Gap, Thick: LongInt;
  Mark: TColor;
begin
  Inner := DrawFrame(Canvas, MakeRectangle(0, 0, RectangleWidth(PixelBounds), RectangleHeight(PixelBounds)));
  Width := RectangleWidth(Inner);
  Height := RectangleHeight(Inner);
  if (Width < 2) or (Height < 2) then
    Exit;
  { At the middle luminance each column runs straight from the pure hue
    at the top to grey at the bottom. }
  for Column := 0 to Width - 1 do
  begin
    ColumnHue := Column * (HueSteps - 1) div (Width - 1);
    FillVerticalGradient(Canvas, MakeRectangle(Inner.Left + Column, Inner.Top, 1, Height),
      HslToRgb(ColumnHue, HighestSaturation, HighestLuminance div 2), HslToRgb(ColumnHue, 0, HighestLuminance div 2));
  end;
  { The cross hair: four arms with a gap where the colour is. }
  X := Inner.Left + FHue * (Width - 1) div (HueSteps - 1);
  Y := Inner.Top + (HighestSaturation - FSaturation) * (Height - 1) div HighestSaturation;
  Arm := Scaled(6);
  Gap := Scaled(3);
  Thick := Scaled(2);
  Mark := ColorBlack;
  FillRectangle(Canvas, MakeRectangle(X - Gap - Arm, Y - Thick div 2, Arm, Thick), Mark);
  FillRectangle(Canvas, MakeRectangle(X + Gap + 1, Y - Thick div 2, Arm, Thick), Mark);
  FillRectangle(Canvas, MakeRectangle(X - Thick div 2, Y - Gap - Arm, Thick, Arm), Mark);
  FillRectangle(Canvas, MakeRectangle(X - Thick div 2, Y + Gap + 1, Thick, Arm), Mark);
  if Focused then
    DrawRectangleOutline(Canvas, InflateRectangle(Inner, -1), Theme.FocusRing);
end;

procedure TColorSpectrum.TakePoint(X, Y: LongInt);
var
  Inner: TRectangle;
  Width, Height: LongInt;
begin
  Inner := InnerBox;
  Width := RectangleWidth(Inner);
  Height := RectangleHeight(Inner);
  if (Width < 2) or (Height < 2) then
    Exit;
  X := Within(X - Inner.Left, 0, Width - 1);
  Y := Within(Y - Inner.Top, 0, Height - 1);
  SetHueAndSaturation((X * (HueSteps - 1) + (Width - 1) div 2) div (Width - 1),
    HighestSaturation - (Y * HighestSaturation + (Height - 1) div 2) div (Height - 1));
  Changed;
end;

procedure TColorSpectrum.PointerDown(X, Y: LongInt; Button: LongWord);
begin
  if Button <> ButtonLeft then
    Exit;
  FTracking := True;
  SetCapture(True);
  TakePoint(X, Y);
end;

procedure TColorSpectrum.PointerMove(X, Y: LongInt; Buttons: LongWord);
begin
  if FTracking then
    TakePoint(X, Y);
end;

procedure TColorSpectrum.PointerUp(X, Y: LongInt; Button: LongWord);
begin
  if not FTracking then
    Exit;
  FTracking := False;
  SetCapture(False);
end;

procedure TColorSpectrum.PointerCaptureLost;
begin
  FTracking := False;
end;

function TColorSpectrum.KeyDown(Code, Character, Modifiers: LongWord): Boolean;
begin
  Result := True;
  case Code of
    KeyArrowLeft: SetHueAndSaturation(FHue - 1, FSaturation);
    KeyArrowRight: SetHueAndSaturation(FHue + 1, FSaturation);
    KeyArrowUp: SetHueAndSaturation(FHue, FSaturation + 1);
    KeyArrowDown: SetHueAndSaturation(FHue, FSaturation - 1);
  else
    Exit(inherited KeyDown(Code, Character, Modifiers));
  end;
  Changed;
end;

procedure TColorSpectrum.FocusChanged;
begin
  inherited FocusChanged;
  Invalidate;
end;

{ --- TLuminanceBar --------------------------------------------------------- }

constructor TLuminanceBar.Create(AParent: TControl);
begin
  inherited Create(AParent);
  CanFocus := True;
  FLuminance := HighestLuminance div 2;
end;

function TLuminanceBar.BarBox: TRectangle;
begin
  Result := MakeRectangle(0, 0, Scaled(BarWidth), RectangleHeight(PixelBounds));
end;

procedure TLuminanceBar.SetColorAt(AHue, ASaturation, ALuminance: LongInt);
begin
  ALuminance := Within(ALuminance, 0, HighestLuminance);
  if (AHue = FHue) and (ASaturation = FSaturation) and (ALuminance = FLuminance) then
    Exit;
  FHue := AHue;
  FSaturation := ASaturation;
  FLuminance := ALuminance;
  Invalidate;
end;

procedure TLuminanceBar.Paint(var Canvas: TCanvas);
var
  Inner: TRectangle;
  Half: LongInt;
  Middle: TColor;
  Y: LongInt;
  Arrow: TRectangle;
begin
  Inner := DrawFrame(Canvas, BarBox);
  if RectangleHeight(Inner) < 2 then
    Exit;
  Middle := HslToRgb(FHue, FSaturation, HighestLuminance div 2);
  Half := RectangleHeight(Inner) div 2;
  FillVerticalGradient(Canvas, MakeRectangle(Inner.Left, Inner.Top, RectangleWidth(Inner), Half), ColorWhite,
    Middle);
  FillVerticalGradient(Canvas, MakeRectangle(Inner.Left, Inner.Top + Half, RectangleWidth(Inner),
    RectangleHeight(Inner) - Half), Middle, ColorBlack);
  { The arrow points at the bar from its right. }
  Y := Inner.Top + (HighestLuminance - FLuminance) * (RectangleHeight(Inner) - 1) div HighestLuminance;
  Arrow := MakeRectangle(BarBox.Right + Scaled(1), Y - Scaled(5), RectangleWidth(PixelBounds) - BarBox.Right -
    Scaled(1), Scaled(10));
  DrawArrowGlyph(Canvas, Arrow, ArrowLeft, Scaled(5), Theme.FaceText);
  if Focused then
    DrawRectangleOutline(Canvas, InflateRectangle(Inner, -1), Theme.FocusRing);
end;

procedure TLuminanceBar.TakePoint(Y: LongInt);
var
  Height: LongInt;
begin
  Height := RectangleHeight(PixelBounds) - 2 * FrameInset;
  if Height < 2 then
    Exit;
  Y := Within(Y - FrameInset, 0, Height - 1);
  SetColorAt(FHue, FSaturation, HighestLuminance - (Y * HighestLuminance + (Height - 1) div 2) div (Height - 1));
  Changed;
end;

procedure TLuminanceBar.PointerDown(X, Y: LongInt; Button: LongWord);
begin
  if Button <> ButtonLeft then
    Exit;
  FTracking := True;
  SetCapture(True);
  TakePoint(Y);
end;

procedure TLuminanceBar.PointerMove(X, Y: LongInt; Buttons: LongWord);
begin
  if FTracking then
    TakePoint(Y);
end;

procedure TLuminanceBar.PointerUp(X, Y: LongInt; Button: LongWord);
begin
  if not FTracking then
    Exit;
  FTracking := False;
  SetCapture(False);
end;

procedure TLuminanceBar.PointerCaptureLost;
begin
  FTracking := False;
end;

function TLuminanceBar.KeyDown(Code, Character, Modifiers: LongWord): Boolean;
begin
  Result := True;
  case Code of
    KeyArrowUp: SetColorAt(FHue, FSaturation, FLuminance + 1);
    KeyArrowDown: SetColorAt(FHue, FSaturation, FLuminance - 1);
    KeyHome: SetColorAt(FHue, FSaturation, HighestLuminance);
    KeyEnd: SetColorAt(FHue, FSaturation, 0);
  else
    Exit(inherited KeyDown(Code, Character, Modifiers));
  end;
  Changed;
end;

procedure TLuminanceBar.FocusChanged;
begin
  inherited FocusChanged;
  Invalidate;
end;

{ --- TColorSolidBox -------------------------------------------------------- }

procedure TColorSolidBox.SetColor(Value: TColor);
begin
  if FColor = Value then
    Exit;
  FColor := Value;
  Invalidate;
end;

procedure TColorSolidBox.Paint(var Canvas: TCanvas);
var
  Inner: TRectangle;
  Half: LongInt;
begin
  Inner := DrawFrame(Canvas, MakeRectangle(0, 0, RectangleWidth(PixelBounds), RectangleHeight(PixelBounds)));
  Half := RectangleWidth(Inner) div 2;
  FillRectangle(Canvas, MakeRectangle(Inner.Left, Inner.Top, Half, RectangleHeight(Inner)), WithAlpha(FColor, 255));
  FillRectangle(Canvas, MakeRectangle(Inner.Left + Half, Inner.Top, RectangleWidth(Inner) - Half,
    RectangleHeight(Inner)), WithAlpha(FColor, 255));
end;

end.
