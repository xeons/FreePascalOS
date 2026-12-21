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
  From an image's samples to pixels (ISO 32000-1, 8.9.3 to 8.9.6):
  rows of 1, 2, 4, 8 or 16 bit samples unpacked to integers, each
  component mapped through the Decode array into its colour space and
  coloured (through tables when a component has few values, through a
  small cache of recent colours otherwise), a colour key mask or an
  image mask's stencil turned into alpha, and the rows averaged down by
  an integer factor when the image is larger than asked for. Also the
  resampling of an alpha plane (a soft mask or a stencil mask of its
  own size) to the image's size: averaged where it shrinks, linearly
  interpolated where it grows.
}
unit Pdf.ImageSamples;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  SysUtils,
  Pdf.ColorSpaces;

type
  { What an image's samples are. Space is nil for a stencil. }
  TSampleFormat = record
    Width: LongInt;
    Height: LongInt;
    ComponentCount: LongInt;
    BitsPerComponent: LongInt;
    Space: TPdfColorSpace;
    DecodeLow: array[0..MaximumComponents - 1] of Double;
    DecodeHigh: array[0..MaximumComponents - 1] of Double;
    IsStencil: Boolean;
    { Colour key masking: a pixel whose every raw sample lies in its
      component's range is not painted. }
    HasColorKey: Boolean;
    KeyLow: array[0..MaximumComponents - 1] of LongWord;
    KeyHigh: array[0..MaximumComponents - 1] of LongWord;
  end;

  TColorCacheEntry = record
    Key: QWord;
    Color: LongWord;
    Used: Boolean;
  end;

  { Turns rows of raw samples into premultiplied pixels. }
  TSampleColorizer = class
  private
    FFormat: TSampleFormat;
    FMaximumValue: LongWord;
    FDecoded: array of array of Double;
    FSingleColors: array of LongWord;
    FChannelBytes: array of array of Byte;
    FDirectRgb: Boolean;
    FInvisible: Boolean;
    FCache: array of TColorCacheEntry;
    FPackable: Boolean;
    function DecodedValue(Component: LongInt; Raw: LongWord): Double; inline;
    function ColorOf(Values: PLongWord): LongWord;
    function CachedColorOf(Values: PLongWord): LongWord;
    function IsKeyedOut(Values: PLongWord): Boolean;
  public
    constructor Create(const Format: TSampleFormat);
    { Values: Width * ComponentCount raw samples. Alpha (nil: opaque):
      Width opacities to apply; Premultiplied: the colours already carry
      that opacity. Output: Width premultiplied pixels (a stencil's hold
      only alpha). }
    procedure ColorRow(Values: PLongWord; Alpha: PByte; Premultiplied: Boolean; Output: PLongWord);
  end;

  { Averages rows of pixels down by Factor in both directions. }
  TPixelDownsampler = class
  private
    FSourceWidth: LongInt;
    FFactor: LongInt;
    FSums: array of QWord;
    FRowsAdded: LongInt;
    FOutputRow: LongInt;
    procedure Emit;
  public
    OutputWidth: LongInt;
    OutputHeight: LongInt;
    Pixels: array of LongWord;
    constructor Create(SourceWidth, SourceHeight, Factor: LongInt);
    procedure AddRow(Row: PLongWord);
    { Emits a part-filled last band. }
    procedure Finish;
  end;

{ The bytes a row of samples takes. }
function SampleRowBytes(const Format: TSampleFormat): Int64;
{ Unpacks row Y of Data into Values (Width * ComponentCount); samples
  past the end of the data are 0. }
procedure UnpackSampleRow(const Data: TBytes; const Format: TSampleFormat; Y: LongInt; Values: PLongWord);
{ The smallest integer factor (or near it) that brings Width x Height
  within MaximumPixels. }
function DownsampleFactor(Width, Height: LongInt; MaximumPixels: Int64): LongInt;
{ Source (SourceWidth x SourceHeight alphas) resampled to TargetWidth x
  TargetHeight: area averaging where it shrinks, linear where it grows. }
function ResampleAlpha(const Source: TBytes; SourceWidth, SourceHeight, TargetWidth, TargetHeight: LongInt): TBytes;

implementation

uses
  Math;

const
  CacheSize = 4096;

function ClampByte(Value: Double): LongWord; inline;
begin
  if not (Value > 0) then
    Result := 0
  else if Value >= 1 then
    Result := 255
  else
    Result := Round(Value * 255);
end;

function RgbToPixel(const Color: TRgb): LongWord;
begin
  Result := $FF000000 or (ClampByte(Color.Red) shl 16) or (ClampByte(Color.Green) shl 8) or ClampByte(Color.Blue);
end;

function SampleRowBytes(const Format: TSampleFormat): Int64;
begin
  Result := (Int64(Format.Width) * Format.ComponentCount * Format.BitsPerComponent + 7) div 8;
end;

procedure UnpackSampleRow(const Data: TBytes; const Format: TSampleFormat; Y: LongInt; Values: PLongWord);
var
  RowBytes, Start, Available: Int64;
  Count, Index, Position: SizeInt;
  Bits, Mask: LongWord;
  BitPosition: Int64;
  Row: PByte;
begin
  Count := SizeInt(Format.Width) * Format.ComponentCount;
  RowBytes := SampleRowBytes(Format);
  Start := RowBytes * Y;
  Available := Length(Data) - Start;
  if Available > RowBytes then
    Available := RowBytes;
  if Available <= 0 then
  begin
    FillChar(Values^, Count * SizeOf(LongWord), 0);
    Exit;
  end;
  Row := @Data[Start];
  Bits := Format.BitsPerComponent;
  case Bits of
    8:
      for Index := 0 to Count - 1 do
        if Index < Available then
          Values[Index] := Row[Index]
        else
          Values[Index] := 0;
    16:
      for Index := 0 to Count - 1 do
        if 2 * Index + 1 < Available then
          Values[Index] := (LongWord(Row[2 * Index]) shl 8) or Row[2 * Index + 1]
        else
          Values[Index] := 0;
  else
    begin
      Mask := (1 shl Bits) - 1;
      BitPosition := 0;
      for Index := 0 to Count - 1 do
      begin
        Position := BitPosition shr 3;
        if Position < Available then
          Values[Index] := (Row[Position] shr (8 - Bits - (BitPosition and 7))) and Mask
        else
          Values[Index] := 0;
        Inc(BitPosition, Bits);
      end;
    end;
  end;
end;

function DownsampleFactor(Width, Height: LongInt; MaximumPixels: Int64): LongInt;
begin
  if MaximumPixels < 1 then
    MaximumPixels := 1;
  Result := 1;
  while (Int64((Width + Result - 1) div Result) * ((Height + Result - 1) div Result) > MaximumPixels) and
    (Result < 65536) do
    Inc(Result, Max(1, Result div 16));
end;

{ TSampleColorizer }

constructor TSampleColorizer.Create(const Format: TSampleFormat);
var
  Component, Count: LongInt;
  Raw: LongWord;
  Components: TColorComponents;
begin
  inherited Create;
  FFormat := Format;
  FMaximumValue := (LongWord(1) shl Format.BitsPerComponent) - 1;
  Count := Format.ComponentCount;
  if Format.BitsPerComponent <= 8 then
  begin
    SetLength(FDecoded, Count);
    for Component := 0 to Count - 1 do
    begin
      SetLength(FDecoded[Component], FMaximumValue + 1);
      for Raw := 0 to FMaximumValue do
        FDecoded[Component][Raw] := Format.DecodeLow[Component] + Raw *
          (Format.DecodeHigh[Component] - Format.DecodeLow[Component]) / FMaximumValue;
    end;
  end;
  if Format.IsStencil then
    Exit;
  FInvisible := Format.Space.IsInvisible;
  if (Count = 1) and (Format.BitsPerComponent <= 8) then
  begin
    SetLength(FSingleColors, FMaximumValue + 1);
    FillChar(Components, SizeOf(Components), 0);
    for Raw := 0 to FMaximumValue do
    begin
      Components[0] := FDecoded[0][Raw];
      FSingleColors[Raw] := RgbToPixel(Format.Space.ToRgb(Components));
    end;
    Exit;
  end;
  FDirectRgb := (Format.Space.Family = FamilyRgb) and (Count = 3);
  if FDirectRgb and (Format.BitsPerComponent <= 8) then
  begin
    SetLength(FChannelBytes, Count);
    for Component := 0 to Count - 1 do
    begin
      SetLength(FChannelBytes[Component], FMaximumValue + 1);
      for Raw := 0 to FMaximumValue do
        FChannelBytes[Component][Raw] := ClampByte(FDecoded[Component][Raw]);
    end;
  end;
  FPackable := Count * Format.BitsPerComponent <= 64;
  SetLength(FCache, CacheSize);
end;

function TSampleColorizer.DecodedValue(Component: LongInt; Raw: LongWord): Double;
begin
  if FDecoded <> nil then
    Result := FDecoded[Component][Raw]
  else
    Result := FFormat.DecodeLow[Component] + Raw * (FFormat.DecodeHigh[Component] - FFormat.DecodeLow[Component]) /
      FMaximumValue;
end;

function TSampleColorizer.ColorOf(Values: PLongWord): LongWord;
var
  Components: TColorComponents;
  Component: LongInt;
begin
  if FDirectRgb then
  begin
    if FChannelBytes <> nil then
      Exit($FF000000 or (LongWord(FChannelBytes[0][Values[0]]) shl 16) or
        (LongWord(FChannelBytes[1][Values[1]]) shl 8) or FChannelBytes[2][Values[2]]);
    Exit($FF000000 or (ClampByte(DecodedValue(0, Values[0])) shl 16) or
      (ClampByte(DecodedValue(1, Values[1])) shl 8) or ClampByte(DecodedValue(2, Values[2])));
  end;
  FillChar(Components, SizeOf(Components), 0);
  for Component := 0 to FFormat.ComponentCount - 1 do
    Components[Component] := DecodedValue(Component, Values[Component]);
  Result := RgbToPixel(FFormat.Space.ToRgb(Components));
end;

{$push}{$Q-}{$R-} { the hash multiplies modulo 2^64 }
function TSampleColorizer.CachedColorOf(Values: PLongWord): LongWord;
var
  Key: QWord;
  Component: LongInt;
  Slot: LongWord;
begin
  if FDirectRgb or not FPackable then
    Exit(ColorOf(Values));
  Key := 0;
  for Component := 0 to FFormat.ComponentCount - 1 do
    Key := (Key shl FFormat.BitsPerComponent) or Values[Component];
  Slot := LongWord((Key * QWord($9E3779B97F4A7C15)) shr 52) and (CacheSize - 1);
  if FCache[Slot].Used and (FCache[Slot].Key = Key) then
    Exit(FCache[Slot].Color);
  Result := ColorOf(Values);
  FCache[Slot].Key := Key;
  FCache[Slot].Color := Result;
  FCache[Slot].Used := True;
end;
{$pop}

function TSampleColorizer.IsKeyedOut(Values: PLongWord): Boolean;
var
  Component: LongInt;
begin
  for Component := 0 to FFormat.ComponentCount - 1 do
    if (Values[Component] < FFormat.KeyLow[Component]) or (Values[Component] > FFormat.KeyHigh[Component]) then
      Exit(False);
  Result := True;
end;

function ApplyOpacity(Color: LongWord; Opacity: LongWord; Premultiplied: Boolean): LongWord; inline;
var
  Red, Green, Blue: LongWord;
begin
  if Opacity = 255 then
    Exit(Color);
  if Opacity = 0 then
    Exit(0);
  Red := (Color shr 16) and $FF;
  Green := (Color shr 8) and $FF;
  Blue := Color and $FF;
  if Premultiplied then
  begin
    Red := Min(Red, Opacity);
    Green := Min(Green, Opacity);
    Blue := Min(Blue, Opacity);
  end
  else
  begin
    Red := (Red * Opacity + 127) div 255;
    Green := (Green * Opacity + 127) div 255;
    Blue := (Blue * Opacity + 127) div 255;
  end;
  Result := (Opacity shl 24) or (Red shl 16) or (Green shl 8) or Blue;
end;

procedure TSampleColorizer.ColorRow(Values: PLongWord; Alpha: PByte; Premultiplied: Boolean; Output: PLongWord);
var
  Column, Count: LongInt;
  Pixel: PLongWord;
  Color: LongWord;
begin
  Count := FFormat.ComponentCount;
  for Column := 0 to FFormat.Width - 1 do
  begin
    Pixel := Values + SizeInt(Column) * Count;
    if FFormat.IsStencil then
    begin
      if DecodedValue(0, Pixel[0]) < 0.5 then
        Color := $FF000000
      else
        Color := 0;
    end
    else if FInvisible or (FFormat.HasColorKey and IsKeyedOut(Pixel)) then
      Color := 0
    else if FSingleColors <> nil then
      Color := FSingleColors[Pixel[0]]
    else
      Color := CachedColorOf(Pixel);
    if Alpha <> nil then
      Color := ApplyOpacity(Color, Alpha[Column], Premultiplied);
    Output[Column] := Color;
  end;
end;

{ TPixelDownsampler }

constructor TPixelDownsampler.Create(SourceWidth, SourceHeight, Factor: LongInt);
begin
  inherited Create;
  FSourceWidth := SourceWidth;
  FFactor := Max(1, Factor);
  OutputWidth := (SourceWidth + FFactor - 1) div FFactor;
  OutputHeight := (SourceHeight + FFactor - 1) div FFactor;
  SetLength(Pixels, SizeInt(OutputWidth) * OutputHeight);
  if FFactor > 1 then
  begin
    SetLength(FSums, SizeInt(OutputWidth) * 4);
    FillChar(FSums[0], Length(FSums) * SizeOf(QWord), 0);
  end;
end;

procedure TPixelDownsampler.AddRow(Row: PLongWord);
var
  Column, Target: LongInt;
  Color: LongWord;
begin
  if FOutputRow >= OutputHeight then
    Exit;
  if FFactor = 1 then
  begin
    Move(Row^, Pixels[SizeInt(FOutputRow) * OutputWidth], OutputWidth * SizeOf(LongWord));
    Inc(FOutputRow);
    Exit;
  end;
  for Column := 0 to FSourceWidth - 1 do
  begin
    Color := Row[Column];
    if Color = 0 then
      Continue;
    Target := (Column div FFactor) * 4;
    Inc(FSums[Target], Color shr 24);
    Inc(FSums[Target + 1], (Color shr 16) and $FF);
    Inc(FSums[Target + 2], (Color shr 8) and $FF);
    Inc(FSums[Target + 3], Color and $FF);
  end;
  Inc(FRowsAdded);
  if FRowsAdded = FFactor then
    Emit;
end;

procedure TPixelDownsampler.Emit;
var
  Column, Columns: LongInt;
  Area, Half: QWord;
  Output: PLongWord;
begin
  if (FRowsAdded = 0) or (FOutputRow >= OutputHeight) then
    Exit;
  Output := @Pixels[SizeInt(FOutputRow) * OutputWidth];
  for Column := 0 to OutputWidth - 1 do
  begin
    Columns := Min(FFactor, FSourceWidth - Column * FFactor);
    Area := QWord(Columns) * QWord(FRowsAdded);
    Half := Area div 2;
    Output[Column] := LongWord(((FSums[4 * Column] + Half) div Area) shl 24) or
      LongWord(((FSums[4 * Column + 1] + Half) div Area) shl 16) or
      LongWord(((FSums[4 * Column + 2] + Half) div Area) shl 8) or LongWord((FSums[4 * Column + 3] + Half) div Area);
  end;
  FillChar(FSums[0], Length(FSums) * SizeOf(QWord), 0);
  FRowsAdded := 0;
  Inc(FOutputRow);
end;

procedure TPixelDownsampler.Finish;
begin
  if FFactor > 1 then
    Emit;
end;

{ One dimension of resampling: SourceCount values SourceStep apart into
  TargetCount values TargetStep apart. Shrinking, each target value is
  the average of the source span it covers; growing, it is interpolated
  linearly between the nearest source values (pixel centres aligned). }
procedure ResampleLine(Source: PSingle; SourceCount, SourceStep: SizeInt; Target: PSingle; TargetCount,
  TargetStep: SizeInt);
var
  Index, SourceIndex, Next: SizeInt;
  Ratio, Start, Finish, Sum, Left, Right, Position, Weight: Double;
begin
  Ratio := SourceCount / TargetCount;
  if TargetCount > SourceCount then
  begin
    for Index := 0 to TargetCount - 1 do
    begin
      Position := Max(0, Min(SourceCount - 1, (Index + 0.5) * Ratio - 0.5));
      SourceIndex := Trunc(Position);
      Next := Min(SourceIndex + 1, SourceCount - 1);
      Weight := Position - SourceIndex;
      Target[Index * TargetStep] := Source[SourceIndex * SourceStep] * (1 - Weight) + Source[Next * SourceStep] * Weight;
    end;
    Exit;
  end;
  for Index := 0 to TargetCount - 1 do
  begin
    Start := Index * Ratio;
    Finish := Start + Ratio;
    Sum := 0;
    SourceIndex := Trunc(Start);
    while (SourceIndex < SourceCount) and (SourceIndex < Finish) do
    begin
      Left := Max(Start, Double(SourceIndex));
      Right := Min(Finish, Double(SourceIndex + 1));
      if Right > Left then
        Sum := Sum + (Right - Left) * Source[SourceIndex * SourceStep];
      Inc(SourceIndex);
    end;
    Target[Index * TargetStep] := Sum / Ratio;
  end;
end;

function ResampleAlpha(const Source: TBytes; SourceWidth, SourceHeight, TargetWidth, TargetHeight: LongInt): TBytes;
var
  Wide, Narrow, Tall: array of Single;
  Row, Column: LongInt;
  Index: SizeInt;
begin
  Result := nil;
  SetLength(Result, SizeInt(TargetWidth) * TargetHeight);
  if (SourceWidth = TargetWidth) and (SourceHeight = TargetHeight) then
  begin
    if Length(Result) > 0 then
      Move(Source[0], Result[0], Length(Result));
    Exit;
  end;
  SetLength(Wide, SourceWidth);
  SetLength(Narrow, SizeInt(TargetWidth) * SourceHeight);
  for Row := 0 to SourceHeight - 1 do
  begin
    for Column := 0 to SourceWidth - 1 do
      Wide[Column] := Source[SizeInt(Row) * SourceWidth + Column];
    ResampleLine(@Wide[0], SourceWidth, 1, @Narrow[SizeInt(Row) * TargetWidth], TargetWidth, 1);
  end;
  SetLength(Tall, SizeInt(TargetWidth) * TargetHeight);
  for Column := 0 to TargetWidth - 1 do
    ResampleLine(@Narrow[Column], SourceHeight, TargetWidth, @Tall[Column], TargetHeight, TargetWidth);
  for Index := 0 to High(Result) do
    Result[Index] := Min(255, Max(0, Round(Tall[Index])));
end;

end.
