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
  The filter property (Filter Effects 1, section 13): the filter
  functions of a box's computed value, in order, applied to the box's
  painted group before it is clipped, masked and composited.

  blur() is a Gaussian blur (Drawing.Blurring, three box blurs);
  brightness(), contrast(), grayscale(), hue-rotate(), invert(),
  opacity(), saturate() and sepia() are the colour matrices and transfer
  functions of section 13.2, on unpremultiplied sRGB values.
  drop-shadow() is the group's alpha in the shadow's colour (currentcolor
  when none is given), blurred, moved by the offsets and drawn under the
  group. url() draws the SVG filter it names (Svg.FilterGraphs).
}
unit Web.Paint.Filters;

{$mode objfpc}
{$H+}

interface

uses
  Css.ComputedStyle, Drawing.Surfaces, Svg.FilterGraphs;

type
  TFilterOperationKind = (foBlur, foBrightness, foContrast, foGrayscale, foHueRotate, foInvert, foOpacity,
    foSaturate, foSepia, foDropShadow, foReference);

  TFilterOperation = record
    Kind: TFilterOperationKind;
    { blur: the standard deviation in CSS pixels; hue-rotate: degrees;
      drop-shadow: the blur's standard deviation; the others: the
      amount (1 = 100%). }
    Amount: Single;
    { drop-shadow: the offsets (CSS pixels) and the colour (ARGB). }
    OffsetX, OffsetY: Single;
    Color: LongWord;
    { drop-shadow's colour is currentcolor. }
    CurrentColor: Boolean;
    { url(): the reference, and the filter graph it names for the box
      (Web.Paint.FilterReferences sets it when the list is built; Amount
      is then how far its region reaches beyond the box, CSS px). }
    Reference: string;
    Graph: TFilterGraph;
  end;

  TFilterOperations = array of TFilterOperation;

{ The functions of the box's filter that are drawn (none: empty). }
function FilterOperationsOf(Style: TCssComputedStyle): TFilterOperations;
{ The same for its backdrop-filter (Filter Effects 2): what is drawn
  behind the box, filtered, under its background. }
function BackdropFilterOperationsOf(Style: TCssComputedStyle): TFilterOperations;
{ Surface (unpremultiplied colours, Stride = Width) filtered in place;
  Scale is device pixels per CSS pixel, the box's border box origin at
  BoxLeft, BoxTop in the surface (for url() filters). }
procedure ApplyFilterOperations(var Surface: TSurface; const Operations: TFilterOperations; Scale: Double;
  BoxLeft: Double = 0; BoxTop: Double = 0);

implementation

uses
  Math, SysUtils, Css.Keywords, Css.ComputedValues, Css.PropertyIds, Css.Values, Css.Units, Css.Colors,
  Css.ColorParser, Drawing.Colors,
  Drawing.Blurring;

type
  TColorMatrix = array[0..2, 0..2] of Double;

function ArgumentAmount(Item: TCssValue; Default: Single): Single;
var
  Argument: TCssValue;
begin
  Result := Default;
  if Item.Count = 0 then
    Exit;
  Argument := Item.Items[0];
  case Argument.Kind of
    vkNumber, vkInteger: Result := Argument.Number;
    vkPercentage: Result := Argument.Number / 100;
    vkDimension:
      if UnitCategory(Argument.UnitValue) = ucAngle then
        Result := Argument.Number * CanonicalFactor(Argument.UnitValue)
      else
        Result := Argument.Number;
  end;
end;

function CssColorToArgb(const Color: TCssColor): LongWord;
var
  Rgba: TCssRgba8;
begin
  Rgba := ColorToRgba8(Color);
  Result := ArgbColor(Rgba.Alpha, Rgba.Red, Rgba.Green, Rgba.Blue);
end;

(* drop-shadow(<color>? <length>{2,3}), the parts in either order (the
  blur radius is twice the standard deviation). *)
function DropShadowOperation(Style: TCssComputedStyle; Item: TCssValue): TFilterOperation;
var
  Lengths: Integer;

  procedure TakeParts(Parts: TCssValue);
  var
    Part: Integer;
    Argument: TCssValue;
    Color: TCssColor;
  begin
    for Part := 0 to Parts.Count - 1 do
    begin
      Argument := Parts.Items[Part];
      if Argument.Kind = vkList then
        TakeParts(Argument)
      else if Argument.Kind in [vkDimension, vkNumber, vkInteger] then
      begin
        case Lengths of
          0: Result.OffsetX := Argument.Number;
          1: Result.OffsetY := Argument.Number;
          2: Result.Amount := Max(0, Argument.Number / 2);
        end;
        Inc(Lengths);
      end
      else if ResolveColor(Argument, Style.Color, False, Color) then
      begin
        Result.Color := CssColorToArgb(Color);
        Result.CurrentColor := (Argument.Kind = vkKeyword) and (Argument.Keyword = kwCurrentcolor);
      end;
    end;
  end;

begin
  Result := Default(TFilterOperation);
  Result.Kind := foDropShadow;
  Result.Color := CssColorToArgb(Style.Color);
  Result.CurrentColor := True;
  Lengths := 0;
  TakeParts(Item);
end;

function IsIdentity(const Operation: TFilterOperation): Boolean;
begin
  case Operation.Kind of
    foBlur, foGrayscale, foHueRotate, foInvert, foSepia:
      Result := Operation.Amount = 0;
    foBrightness, foContrast, foOpacity, foSaturate:
      Result := Operation.Amount = 1;
    foDropShadow:
      Result := AlphaOf(Operation.Color) = 0;
  else
    Result := False;
  end;
end;

function OperationsOfProperty(Style: TCssComputedStyle; Id: TCssPropertyId): TFilterOperations;
var
  Value: PCssComputedValue;
  List, Item: TCssValue;
  Index, Count: Integer;
  Operation: TFilterOperation;
  Name: string;
begin
  Result := nil;
  Value := Style.Value(Id);
  if (Value^.Kind <> cvValue) or (Value^.Data = nil) then
    Exit;
  List := Value^.Data;
  if List.Kind = vkList then
    Count := List.Count
  else
    Count := 1;
  for Index := 0 to Count - 1 do
  begin
    if List.Kind = vkList then
      Item := List.Items[Index]
    else
      Item := List;
    if (Item.Kind = vkUrl) and (Id = cpFilter) then
    begin
      Operation := Default(TFilterOperation);
      Operation.Kind := foReference;
      Operation.Reference := Item.Text;
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := Operation;
      Continue;
    end;
    if Item.Kind <> vkFunction then
      Continue;
    Name := LowerCase(Item.Text);
    Operation := Default(TFilterOperation);
    if Name = 'blur' then
    begin
      Operation.Kind := foBlur;
      Operation.Amount := ArgumentAmount(Item, 0);
    end
    else if Name = 'drop-shadow' then
      Operation := DropShadowOperation(Style, Item)
    else if Name = 'hue-rotate' then
    begin
      Operation.Kind := foHueRotate;
      Operation.Amount := ArgumentAmount(Item, 0);
    end
    else
    begin
      if Name = 'brightness' then Operation.Kind := foBrightness
      else if Name = 'contrast' then Operation.Kind := foContrast
      else if Name = 'grayscale' then Operation.Kind := foGrayscale
      else if Name = 'invert' then Operation.Kind := foInvert
      else if Name = 'opacity' then Operation.Kind := foOpacity
      else if Name = 'saturate' then Operation.Kind := foSaturate
      else if Name = 'sepia' then Operation.Kind := foSepia
      else
        Continue;
      Operation.Amount := Max(0, ArgumentAmount(Item, 1));
      { grayscale, invert, opacity and sepia stop at 100%. }
      if Operation.Kind in [foGrayscale, foInvert, foOpacity, foSepia] then
        Operation.Amount := Min(Operation.Amount, 1);
    end;
    { Functions that change nothing (blur(0), opacity(1), ...) make no
      group: the content is drawn as without the filter. }
    if IsIdentity(Operation) then
      Continue;
    SetLength(Result, Length(Result) + 1);
    Result[High(Result)] := Operation;
  end;
end;

function FilterOperationsOf(Style: TCssComputedStyle): TFilterOperations;
begin
  Result := OperationsOfProperty(Style, cpFilter);
end;

function BackdropFilterOperationsOf(Style: TCssComputedStyle): TFilterOperations;
begin
  Result := OperationsOfProperty(Style, cpBackdropFilter);
end;

{ Filter Effects 1, 13.2: the matrices of saturate, hue-rotate,
  grayscale and sepia. }
function SaturateMatrix(S: Double): TColorMatrix;
begin
  Result[0, 0] := 0.213 + 0.787 * S; Result[0, 1] := 0.715 - 0.715 * S; Result[0, 2] := 0.072 - 0.072 * S;
  Result[1, 0] := 0.213 - 0.213 * S; Result[1, 1] := 0.715 + 0.285 * S; Result[1, 2] := 0.072 - 0.072 * S;
  Result[2, 0] := 0.213 - 0.213 * S; Result[2, 1] := 0.715 - 0.715 * S; Result[2, 2] := 0.072 + 0.928 * S;
end;

function HueRotateMatrix(Degrees: Double): TColorMatrix;
var
  C, S: Double;
begin
  C := Cos(DegToRad(Degrees));
  S := Sin(DegToRad(Degrees));
  Result[0, 0] := 0.213 + C * 0.787 - S * 0.213;
  Result[0, 1] := 0.715 - C * 0.715 - S * 0.715;
  Result[0, 2] := 0.072 - C * 0.072 + S * 0.928;
  Result[1, 0] := 0.213 - C * 0.213 + S * 0.143;
  Result[1, 1] := 0.715 + C * 0.285 + S * 0.140;
  Result[1, 2] := 0.072 - C * 0.072 - S * 0.283;
  Result[2, 0] := 0.213 - C * 0.213 - S * 0.787;
  Result[2, 1] := 0.715 - C * 0.715 + S * 0.715;
  Result[2, 2] := 0.072 + C * 0.928 + S * 0.072;
end;

function GrayscaleMatrix(A: Double): TColorMatrix;
var
  K: Double;
begin
  K := 1 - A;
  Result[0, 0] := 0.2126 + 0.7874 * K; Result[0, 1] := 0.7152 - 0.7152 * K; Result[0, 2] := 0.0722 - 0.0722 * K;
  Result[1, 0] := 0.2126 - 0.2126 * K; Result[1, 1] := 0.7152 + 0.2848 * K; Result[1, 2] := 0.0722 - 0.0722 * K;
  Result[2, 0] := 0.2126 - 0.2126 * K; Result[2, 1] := 0.7152 - 0.7152 * K; Result[2, 2] := 0.0722 + 0.9278 * K;
end;

function SepiaMatrix(A: Double): TColorMatrix;
var
  K: Double;
begin
  K := 1 - A;
  Result[0, 0] := 0.393 + 0.607 * K; Result[0, 1] := 0.769 - 0.769 * K; Result[0, 2] := 0.189 - 0.189 * K;
  Result[1, 0] := 0.349 - 0.349 * K; Result[1, 1] := 0.686 + 0.314 * K; Result[1, 2] := 0.168 - 0.168 * K;
  Result[2, 0] := 0.272 - 0.272 * K; Result[2, 1] := 0.534 - 0.534 * K; Result[2, 2] := 0.131 + 0.869 * K;
end;

function ClampChannel(Value: Double): Byte; inline;
begin
  if Value <= 0 then
    Result := 0
  else if Value >= 1 then
    Result := 255
  else
    Result := Round(Value * 255);
end;

procedure ApplyColorOperation(var Surface: TSurface; const Operation: TFilterOperation);
var
  Index, Count: LongInt;
  Pixel: PLongWord;
  Color: TColor;
  Red, Green, Blue, Alpha, A: Double;
  Matrix: TColorMatrix;
  UsesMatrix: Boolean;
begin
  UsesMatrix := Operation.Kind in [foGrayscale, foHueRotate, foSaturate, foSepia];
  case Operation.Kind of
    foGrayscale: Matrix := GrayscaleMatrix(Operation.Amount);
    foHueRotate: Matrix := HueRotateMatrix(Operation.Amount);
    foSaturate: Matrix := SaturateMatrix(Operation.Amount);
    foSepia: Matrix := SepiaMatrix(Operation.Amount);
  end;
  A := Operation.Amount;
  Count := Surface.Width * Surface.Height;
  Pixel := Surface.Pixels;
  for Index := 0 to Count - 1 do
  begin
    Color := Pixel[Index];
    if AlphaOf(Color) = 0 then
      Continue;
    Red := RedOf(Color) / 255;
    Green := GreenOf(Color) / 255;
    Blue := BlueOf(Color) / 255;
    Alpha := AlphaOf(Color) / 255;
    if UsesMatrix then
    begin
      Color := ArgbColor(AlphaOf(Color),
        ClampChannel(Matrix[0, 0] * Red + Matrix[0, 1] * Green + Matrix[0, 2] * Blue),
        ClampChannel(Matrix[1, 0] * Red + Matrix[1, 1] * Green + Matrix[1, 2] * Blue),
        ClampChannel(Matrix[2, 0] * Red + Matrix[2, 1] * Green + Matrix[2, 2] * Blue));
    end
    else
      case Operation.Kind of
        foBrightness:
          Color := ArgbColor(AlphaOf(Color), ClampChannel(Red * A), ClampChannel(Green * A), ClampChannel(Blue * A));
        foContrast:
          Color := ArgbColor(AlphaOf(Color), ClampChannel((Red - 0.5) * A + 0.5),
            ClampChannel((Green - 0.5) * A + 0.5), ClampChannel((Blue - 0.5) * A + 0.5));
        foInvert:
          Color := ArgbColor(AlphaOf(Color), ClampChannel(Red * (1 - A) + (1 - Red) * A),
            ClampChannel(Green * (1 - A) + (1 - Green) * A), ClampChannel(Blue * (1 - A) + (1 - Blue) * A));
        foOpacity:
          Color := ArgbColor(ClampChannel(Alpha * A), RedOf(Color), GreenOf(Color), BlueOf(Color));
      end;
    Pixel[Index] := Color;
  end;
end;

{ The surface's alpha in the shadow's colour, blurred and moved, drawn
  under it. }
procedure ApplyDropShadow(var Surface: TSurface; const Operation: TFilterOperation; Scale: Double);
var
  Shadow: array of LongWord;
  Width, Height, X, Y, SourceX, SourceY, ShiftX, ShiftY, Index: LongInt;
  ShadowAlpha, Red, Green, Blue: LongWord;
  Source, Under: TColor;
  SourceA, UnderA, OutA: Double;
  Pixel: PLongWord;

  function Mix(SourceChannel, UnderChannel: Byte): Byte;
  begin
    Result := ClampChannel((SourceChannel / 255 * SourceA + UnderChannel / 255 * UnderA * (1 - SourceA)) / OutA);
  end;

begin
  Width := Surface.Width;
  Height := Surface.Height;
  if (Width <= 0) or (Height <= 0) then
    Exit;
  Pixel := Surface.Pixels;
  ShadowAlpha := AlphaOf(Operation.Color);
  Red := RedOf(Operation.Color);
  Green := GreenOf(Operation.Color);
  Blue := BlueOf(Operation.Color);
  ShiftX := Round(Operation.OffsetX * Scale);
  ShiftY := Round(Operation.OffsetY * Scale);
  SetLength(Shadow, Width * Height);
  for Y := 0 to Height - 1 do
    for X := 0 to Width - 1 do
    begin
      SourceX := X - ShiftX;
      SourceY := Y - ShiftY;
      if (SourceX >= 0) and (SourceX < Width) and (SourceY >= 0) and (SourceY < Height) then
        Shadow[Y * Width + X] := ArgbColor(AlphaOf(Pixel[SourceY * Width + SourceX]) * ShadowAlpha div 255,
          Red, Green, Blue)
      else
        Shadow[Y * Width + X] := ArgbColor(0, Red, Green, Blue);
    end;
  if Operation.Amount > 0 then
    BlurColors(@Shadow[0], Width, Height, Operation.Amount * Scale);
  for Index := 0 to Width * Height - 1 do
  begin
    Source := Pixel[Index];
    Under := Shadow[Index];
    SourceA := AlphaOf(Source) / 255;
    UnderA := AlphaOf(Under) / 255;
    if SourceA >= 1 then
      Continue;
    OutA := SourceA + UnderA * (1 - SourceA);
    if OutA <= 0 then
    begin
      Pixel[Index] := 0;
      Continue;
    end;
    Pixel[Index] := ArgbColor(ClampChannel(OutA), Mix(RedOf(Source), RedOf(Under)),
      Mix(GreenOf(Source), GreenOf(Under)), Mix(BlueOf(Source), BlueOf(Under)));
  end;
end;

procedure ApplyFilterOperations(var Surface: TSurface; const Operations: TFilterOperations; Scale: Double;
  BoxLeft: Double; BoxTop: Double);
var
  Index: Integer;
begin
  if (Surface.Pixels = nil) or (Surface.Stride <> Surface.Width) then
    Exit;
  for Index := 0 to High(Operations) do
    if Operations[Index].Kind = foBlur then
    begin
      if Operations[Index].Amount > 0 then
        BlurColors(Surface.Pixels, Surface.Width, Surface.Height, Operations[Index].Amount * Scale);
    end
    else if Operations[Index].Kind = foDropShadow then
      ApplyDropShadow(Surface, Operations[Index], Scale)
    else if Operations[Index].Kind = foReference then
      ApplyFilterGraph(Surface, Operations[Index].Graph, BoxLeft, BoxTop, Scale)
    else
      ApplyColorOperation(Surface, Operations[Index]);
end;

end.
