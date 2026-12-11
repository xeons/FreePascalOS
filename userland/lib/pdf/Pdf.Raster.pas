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
  The renderer's pixels and how paint goes onto them (ISO 32000-1,
  11.3): rasters of premultiplied $AARRGGBB, masks of a byte a pixel,
  and compositing with every blend mode.

  Paint reaches a pixel with a strength: the shape's coverage times the
  constant alpha times the soft mask, all 0-255. Normal blending is
  source over in integers; the other separable modes (Multiply, Screen,
  Overlay, Darken, Lighten, ColorDodge, ColorBurn, HardLight, SoftLight,
  Difference, Exclusion) and the non-separable ones (Hue, Saturation,
  Color, Luminosity) use the general formula of 11.3.6 with the backdrop
  alpha, in floating point.

  A mask (TPdfMask) is the size of the page's raster with the box that
  holds everything not zero; clips and soft masks are masks.
}
unit Pdf.Raster;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  SysUtils;

type
  TBlendMode = (BlendNormal, BlendMultiply, BlendScreen, BlendOverlay, BlendDarken, BlendLighten, BlendColorDodge,
    BlendColorBurn, BlendHardLight, BlendSoftLight, BlendDifference, BlendExclusion, BlendHue, BlendSaturation,
    BlendColor, BlendLuminosity);

  TPixelBox = record
    Left: LongInt;
    Top: LongInt;
    Right: LongInt;
    Bottom: LongInt;
  end;

  TPdfRaster = class
  public
    Width: LongInt;
    Height: LongInt;
    Pixels: array of LongWord;
    constructor Create(RasterWidth, RasterHeight: LongInt; Fill: LongWord);
    function Line(Y: LongInt): PLongWord; inline;
    function Bounds: TPixelBox;
  end;

  TPdfMask = class
  public
    Width: LongInt;
    Height: LongInt;
    Values: array of Byte;
    Box: TPixelBox;
    { Graphics states share masks: the number of holders besides the
      creator. }
    References: LongInt;
    constructor Create(MaskWidth, MaskHeight: LongInt);
    function Clone: TPdfMask;
    function Share: TPdfMask;
    function Line(Y: LongInt): PByte; inline;
  end;

  { Where and how paint goes: the raster, the clip (nil: none), the soft
    mask of the graphics state (nil: none), the constant alpha and the
    blend mode. Box is the pixels paint may reach at all (the raster's
    bounds cut by the clip's box). }
  TPaintTarget = record
    Raster: TPdfRaster;
    Clip: TPdfMask;
    SoftMask: TPdfMask;
    Alpha: Byte;
    Mode: TBlendMode;
    Box: TPixelBox;
  end;

{ Lets go of a shared mask (frees it with its last holder). }
procedure ReleaseMask(var Mask: TPdfMask);
function PixelBox(Left, Top, Right, Bottom: LongInt): TPixelBox;
function PaintTarget(Raster: TPdfRaster; Clip, SoftMask: TPdfMask; Alpha: Byte; Mode: TBlendMode): TPaintTarget;
{ Paints Count pixels of row Y from X through the target's clip and soft
  mask; Coverage, Colors and Solid as CompositeSpan has them. The span
  must lie inside the raster. }
procedure PaintSpan(const Target: TPaintTarget; Y, X, Count: LongInt; Coverage: PByte; Colors: PLongWord;
  Solid: LongWord);
function IntersectBoxes(const First, Second: TPixelBox): TPixelBox;
function IsEmptyBox(const Box: TPixelBox): Boolean; inline;
function BlendModeOfName(const Name: string): TBlendMode;
function Premultiply(Color: LongWord): LongWord; inline;
function Unpremultiply(Color: LongWord): LongWord;

{ Paints Count pixels of row Y from X: each pixel's source is Colors[i]
  (premultiplied) or Solid when Colors is nil; its strength
  Coverage[i] (nil: 255) times Alpha times Mask[i] (nil: 255). }
procedure CompositeSpan(Raster: TPdfRaster; Y, X, Count: LongInt; Coverage: PByte; Colors: PLongWord;
  Solid: LongWord; Alpha: Byte; Mode: TBlendMode; Mask: PByte);

implementation

uses
  Math;

function MultiplyBytes(A, B: LongWord): LongWord; forward;

constructor TPdfRaster.Create(RasterWidth, RasterHeight: LongInt; Fill: LongWord);
var
  Index: SizeInt;
begin
  inherited Create;
  if RasterWidth < 1 then
    RasterWidth := 1;
  if RasterHeight < 1 then
    RasterHeight := 1;
  Width := RasterWidth;
  Height := RasterHeight;
  SetLength(Pixels, SizeInt(Width) * Height);
  if Fill = 0 then
    FillChar(Pixels[0], Length(Pixels) * 4, 0)
  else
    for Index := 0 to High(Pixels) do
      Pixels[Index] := Fill;
end;

function TPdfRaster.Line(Y: LongInt): PLongWord;
begin
  Result := @Pixels[SizeInt(Y) * Width];
end;

function TPdfRaster.Bounds: TPixelBox;
begin
  Result := PixelBox(0, 0, Width, Height);
end;

constructor TPdfMask.Create(MaskWidth, MaskHeight: LongInt);
begin
  inherited Create;
  Width := MaskWidth;
  Height := MaskHeight;
  SetLength(Values, SizeInt(Width) * Height);
  if Length(Values) > 0 then
    FillChar(Values[0], Length(Values), 0);
  Box := PixelBox(0, 0, 0, 0);
end;

function TPdfMask.Clone: TPdfMask;
begin
  Result := TPdfMask.Create(0, 0);
  Result.Width := Width;
  Result.Height := Height;
  Result.Values := Copy(Values);
  Result.Box := Box;
end;

function TPdfMask.Share: TPdfMask;
begin
  if Self <> nil then
    InterlockedIncrement(References);
  Result := Self;
end;

procedure ReleaseMask(var Mask: TPdfMask);
begin
  if Mask <> nil then
    if InterlockedDecrement(Mask.References) < 0 then
      Mask.Free;
  Mask := nil;
end;

function TPdfMask.Line(Y: LongInt): PByte;
begin
  Result := @Values[SizeInt(Y) * Width];
end;

function PixelBox(Left, Top, Right, Bottom: LongInt): TPixelBox;
begin
  Result.Left := Left;
  Result.Top := Top;
  Result.Right := Right;
  Result.Bottom := Bottom;
end;

function PaintTarget(Raster: TPdfRaster; Clip, SoftMask: TPdfMask; Alpha: Byte; Mode: TBlendMode): TPaintTarget;
begin
  Result.Raster := Raster;
  Result.Clip := Clip;
  Result.SoftMask := SoftMask;
  Result.Alpha := Alpha;
  Result.Mode := Mode;
  Result.Box := Raster.Bounds;
  if Clip <> nil then
    Result.Box := IntersectBoxes(Result.Box, Clip.Box);
  if SoftMask <> nil then
    Result.Box := IntersectBoxes(Result.Box, SoftMask.Box);
end;

procedure PaintSpan(const Target: TPaintTarget; Y, X, Count: LongInt; Coverage: PByte; Colors: PLongWord;
  Solid: LongWord);
var
  Combined: array[0..1023] of Byte;
  Done, Piece, Index: LongInt;
  ClipLine, SoftLine: PByte;
begin
  if (Y < Target.Box.Top) or (Y >= Target.Box.Bottom) then
    Exit;
  if X < Target.Box.Left then
  begin
    if Coverage <> nil then
      Inc(Coverage, Target.Box.Left - X);
    if Colors <> nil then
      Inc(Colors, Target.Box.Left - X);
    Dec(Count, Target.Box.Left - X);
    X := Target.Box.Left;
  end;
  if X + Count > Target.Box.Right then
    Count := Target.Box.Right - X;
  if Count <= 0 then
    Exit;
  if (Target.Clip = nil) and (Target.SoftMask = nil) then
  begin
    CompositeSpan(Target.Raster, Y, X, Count, Coverage, Colors, Solid, Target.Alpha, Target.Mode, nil);
    Exit;
  end;
  ClipLine := nil;
  SoftLine := nil;
  if Target.Clip <> nil then
    ClipLine := Target.Clip.Line(Y) + X;
  if Target.SoftMask <> nil then
    SoftLine := Target.SoftMask.Line(Y) + X;
  if SoftLine = nil then
  begin
    CompositeSpan(Target.Raster, Y, X, Count, Coverage, Colors, Solid, Target.Alpha, Target.Mode, ClipLine);
    Exit;
  end;
  if ClipLine = nil then
  begin
    CompositeSpan(Target.Raster, Y, X, Count, Coverage, Colors, Solid, Target.Alpha, Target.Mode, SoftLine);
    Exit;
  end;
  Done := 0;
  while Done < Count do
  begin
    Piece := Count - Done;
    if Piece > Length(Combined) then
      Piece := Length(Combined);
    for Index := 0 to Piece - 1 do
      Combined[Index] := MultiplyBytes(ClipLine[Done + Index], SoftLine[Done + Index]);
    if Colors <> nil then
    begin
      if Coverage <> nil then
        CompositeSpan(Target.Raster, Y, X + Done, Piece, Coverage + Done, Colors + Done, Solid, Target.Alpha,
          Target.Mode, @Combined[0])
      else
        CompositeSpan(Target.Raster, Y, X + Done, Piece, nil, Colors + Done, Solid, Target.Alpha, Target.Mode,
          @Combined[0]);
    end
    else if Coverage <> nil then
      CompositeSpan(Target.Raster, Y, X + Done, Piece, Coverage + Done, nil, Solid, Target.Alpha, Target.Mode,
        @Combined[0])
    else
      CompositeSpan(Target.Raster, Y, X + Done, Piece, nil, nil, Solid, Target.Alpha, Target.Mode, @Combined[0]);
    Inc(Done, Piece);
  end;
end;

function IntersectBoxes(const First, Second: TPixelBox): TPixelBox;
begin
  Result.Left := Max(First.Left, Second.Left);
  Result.Top := Max(First.Top, Second.Top);
  Result.Right := Min(First.Right, Second.Right);
  Result.Bottom := Min(First.Bottom, Second.Bottom);
  if Result.Right < Result.Left then
    Result.Right := Result.Left;
  if Result.Bottom < Result.Top then
    Result.Bottom := Result.Top;
end;

function IsEmptyBox(const Box: TPixelBox): Boolean;
begin
  Result := (Box.Right <= Box.Left) or (Box.Bottom <= Box.Top);
end;

function BlendModeOfName(const Name: string): TBlendMode;
const
  Names: array[TBlendMode] of string = ('Normal', 'Multiply', 'Screen', 'Overlay', 'Darken', 'Lighten',
    'ColorDodge', 'ColorBurn', 'HardLight', 'SoftLight', 'Difference', 'Exclusion', 'Hue', 'Saturation', 'Color',
    'Luminosity');
var
  Mode: TBlendMode;
begin
  for Mode := Low(TBlendMode) to High(TBlendMode) do
    if Names[Mode] = Name then
      Exit(Mode);
  Result := BlendNormal;
end;

function Premultiply(Color: LongWord): LongWord;
var
  Alpha: LongWord;
begin
  Alpha := Color shr 24;
  if Alpha = 255 then
    Exit(Color);
  if Alpha = 0 then
    Exit(0);
  Result := (Alpha shl 24) or ((((Color shr 16) and $FF) * Alpha + 127) div 255 shl 16) or
    ((((Color shr 8) and $FF) * Alpha + 127) div 255 shl 8) or (((Color and $FF) * Alpha + 127) div 255);
end;

function Unpremultiply(Color: LongWord): LongWord;
var
  Alpha: LongWord;

  function Channel(Value: LongWord): LongWord;
  begin
    Result := (Value * 255 + Alpha div 2) div Alpha;
    if Result > 255 then
      Result := 255;
  end;

begin
  Alpha := Color shr 24;
  if (Alpha = 255) or (Alpha = 0) then
    Exit(Color);
  Result := (Alpha shl 24) or (Channel((Color shr 16) and $FF) shl 16) or (Channel((Color shr 8) and $FF) shl 8) or
    Channel(Color and $FF);
end;

function MultiplyBytes(A, B: LongWord): LongWord;
var
  Product: LongWord;
begin
  Product := A * B + 128;
  Result := (Product + (Product shr 8)) shr 8;
end;

{ Source over destination, both premultiplied, the source scaled by
  Strength (0-255). }
function BlendNormalPixel(Destination, Source, Strength: LongWord): LongWord; inline;
var
  Inverse: LongWord;
begin
  if Strength < 255 then
    Source := (MultiplyBytes(Source shr 24, Strength) shl 24) or
      (MultiplyBytes((Source shr 16) and $FF, Strength) shl 16) or
      (MultiplyBytes((Source shr 8) and $FF, Strength) shl 8) or MultiplyBytes(Source and $FF, Strength);
  Inverse := 255 - (Source shr 24);
  if Inverse = 0 then
    Exit(Source);
  Result := ((((Source shr 24)) + MultiplyBytes(Destination shr 24, Inverse)) shl 24) or
    ((((Source shr 16) and $FF) + MultiplyBytes((Destination shr 16) and $FF, Inverse)) shl 16) or
    ((((Source shr 8) and $FF) + MultiplyBytes((Destination shr 8) and $FF, Inverse)) shl 8) or
    ((Source and $FF) + MultiplyBytes(Destination and $FF, Inverse));
end;

function SeparableBlend(Mode: TBlendMode; Backdrop, Source: Double): Double;
var
  D: Double;
begin
  case Mode of
    BlendMultiply: Result := Backdrop * Source;
    BlendScreen: Result := Backdrop + Source - Backdrop * Source;
    BlendOverlay: Result := SeparableBlend(BlendHardLight, Source, Backdrop);
    BlendDarken: Result := Min(Backdrop, Source);
    BlendLighten: Result := Max(Backdrop, Source);
    BlendColorDodge:
      if Backdrop = 0 then
        Result := 0
      else if Source >= 1 then
        Result := 1
      else
        Result := Min(1, Backdrop / (1 - Source));
    BlendColorBurn:
      if Backdrop >= 1 then
        Result := 1
      else if Source <= 0 then
        Result := 0
      else
        Result := 1 - Min(1, (1 - Backdrop) / Source);
    BlendHardLight:
      if Source <= 0.5 then
        Result := Backdrop * 2 * Source
      else
        Result := SeparableBlend(BlendScreen, Backdrop, 2 * Source - 1);
    BlendSoftLight:
      begin
        if Backdrop <= 0.25 then
          D := ((16 * Backdrop - 12) * Backdrop + 4) * Backdrop
        else
          D := Sqrt(Backdrop);
        if Source <= 0.5 then
          Result := Backdrop - (1 - 2 * Source) * Backdrop * (1 - Backdrop)
        else
          Result := Backdrop + (2 * Source - 1) * (D - Backdrop);
      end;
    BlendDifference: Result := Abs(Backdrop - Source);
    BlendExclusion: Result := Backdrop + Source - 2 * Backdrop * Source;
  else
    Result := Source;
  end;
end;

type
  TTriple = array[0..2] of Double;

function Luminosity(const Color: TTriple): Double;
begin
  Result := 0.3 * Color[0] + 0.59 * Color[1] + 0.11 * Color[2];
end;

function ClipColor(const Color: TTriple): TTriple;
var
  L, N, X: Double;
  Index: LongInt;
begin
  L := Luminosity(Color);
  N := Min(Color[0], Min(Color[1], Color[2]));
  X := Max(Color[0], Max(Color[1], Color[2]));
  Result := Color;
  for Index := 0 to 2 do
  begin
    if (N < 0) and (L - N <> 0) then
      Result[Index] := L + (Result[Index] - L) * L / (L - N);
    if (X > 1) and (X - L <> 0) then
      Result[Index] := L + (Result[Index] - L) * (1 - L) / (X - L);
  end;
end;

function SetLuminosity(const Color: TTriple; L: Double): TTriple;
var
  Difference: Double;
  Index: LongInt;
begin
  Difference := L - Luminosity(Color);
  for Index := 0 to 2 do
    Result[Index] := Color[Index] + Difference;
  Result := ClipColor(Result);
end;

function Saturation(const Color: TTriple): Double;
begin
  Result := Max(Color[0], Max(Color[1], Color[2])) - Min(Color[0], Min(Color[1], Color[2]));
end;

function SetSaturation(const Color: TTriple; S: Double): TTriple;
var
  MaxIndex, MinIndex, MidIndex, Index: LongInt;
begin
  MaxIndex := 0;
  MinIndex := 0;
  for Index := 1 to 2 do
  begin
    if Color[Index] > Color[MaxIndex] then
      MaxIndex := Index;
    if Color[Index] < Color[MinIndex] then
      MinIndex := Index;
  end;
  if MaxIndex = MinIndex then
  begin
    Result[0] := 0;
    Result[1] := 0;
    Result[2] := 0;
    Exit;
  end;
  MidIndex := 3 - MaxIndex - MinIndex;
  Result[MidIndex] := (Color[MidIndex] - Color[MinIndex]) * S / (Color[MaxIndex] - Color[MinIndex]);
  Result[MaxIndex] := S;
  Result[MinIndex] := 0;
end;

function NonSeparableBlend(Mode: TBlendMode; const Backdrop, Source: TTriple): TTriple;
begin
  case Mode of
    BlendHue: Result := SetLuminosity(SetSaturation(Source, Saturation(Backdrop)), Luminosity(Backdrop));
    BlendSaturation: Result := SetLuminosity(SetSaturation(Backdrop, Saturation(Source)), Luminosity(Backdrop));
    BlendColor: Result := SetLuminosity(Source, Luminosity(Backdrop));
  else
    Result := SetLuminosity(Backdrop, Luminosity(Source));
  end;
end;

function BlendGeneralPixel(Destination, Source, Strength: LongWord; Mode: TBlendMode): LongWord;
var
  SourceAlpha, BackdropAlpha, ResultAlpha: Double;
  SourceColor, BackdropColor, Blended, Output: TTriple;
  Index: LongInt;
  Value: LongInt;
begin
  SourceAlpha := (Source shr 24) / 255 * Strength / 255;
  if SourceAlpha <= 0 then
    Exit(Destination);
  BackdropAlpha := (Destination shr 24) / 255;
  for Index := 0 to 2 do
  begin
    if Source shr 24 > 0 then
      SourceColor[Index] := ((Source shr (16 - 8 * Index)) and $FF) / (Source shr 24)
    else
      SourceColor[Index] := 0;
    if Destination shr 24 > 0 then
      BackdropColor[Index] := ((Destination shr (16 - 8 * Index)) and $FF) / (Destination shr 24)
    else
      BackdropColor[Index] := 0;
  end;
  if Mode >= BlendHue then
    Blended := NonSeparableBlend(Mode, BackdropColor, SourceColor)
  else
    for Index := 0 to 2 do
      Blended[Index] := SeparableBlend(Mode, BackdropColor[Index], SourceColor[Index]);
  ResultAlpha := BackdropAlpha + SourceAlpha - BackdropAlpha * SourceAlpha;
  Result := LongWord(Round(ResultAlpha * 255)) shl 24;
  for Index := 0 to 2 do
  begin
    { Premultiplied: (1 - as) cb ab + as ((1 - ab) cs + ab B). }
    Output[Index] := (1 - SourceAlpha) * BackdropColor[Index] * BackdropAlpha + SourceAlpha * ((1 - BackdropAlpha) *
      SourceColor[Index] + BackdropAlpha * Blended[Index]);
    Value := Round(Output[Index] * 255);
    if Value < 0 then
      Value := 0;
    if Value > Round(ResultAlpha * 255) then
      Value := Round(ResultAlpha * 255);
    Result := Result or (LongWord(Value) shl (16 - 8 * Index));
  end;
end;

procedure CompositeSpan(Raster: TPdfRaster; Y, X, Count: LongInt; Coverage: PByte; Colors: PLongWord;
  Solid: LongWord; Alpha: Byte; Mode: TBlendMode; Mask: PByte);
var
  Target: PLongWord;
  Index: LongInt;
  Strength, Source: LongWord;
begin
  if (Y < 0) or (Y >= Raster.Height) then
    Exit;
  if X < 0 then
  begin
    if Coverage <> nil then
      Inc(Coverage, -X);
    if Colors <> nil then
      Inc(Colors, -X);
    if Mask <> nil then
      Inc(Mask, -X);
    Inc(Count, X);
    X := 0;
  end;
  if X + Count > Raster.Width then
    Count := Raster.Width - X;
  if Count <= 0 then
    Exit;
  Target := Raster.Line(Y) + X;
  Source := Solid;
  for Index := 0 to Count - 1 do
  begin
    Strength := Alpha;
    if Coverage <> nil then
      Strength := MultiplyBytes(Strength, Coverage[Index]);
    if Mask <> nil then
      Strength := MultiplyBytes(Strength, Mask[Index]);
    if Strength = 0 then
      Continue;
    if Colors <> nil then
      Source := Colors[Index];
    if Source shr 24 = 0 then
      Continue;
    if Mode = BlendNormal then
    begin
      if (Strength = 255) and (Source shr 24 = 255) then
        Target[Index] := Source
      else
        Target[Index] := BlendNormalPixel(Target[Index], Source, Strength);
    end
    else
      Target[Index] := BlendGeneralPixel(Target[Index], Source, Strength, Mode);
  end;
end;

end.
