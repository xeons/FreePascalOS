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
  Halftones in JBIG2 (ITU-T T.88): the pattern dictionary decoding
  procedure (6.7), a row of equally sized patterns coded as one bitmap,
  and the halftone region decoding procedure (6.6), which draws one
  pattern at each point of a grid, the pattern chosen by a gray-scale
  image (Annex C) coded as Gray-coded bit planes, each plane with the
  generic procedure (arithmetic, one statistics table for all planes,
  or MMR, one plane after another).
}
unit Pdf.Jbig2.Halftones;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  SysUtils,
  Pdf.ArithmeticDecoder,
  Pdf.Jbig2.Bitmaps,
  Pdf.Jbig2.IntegerDecoder,
  Pdf.Jbig2.GenericRegions,
  Pdf.Jbig2.Mmr;

const
  MostPatterns = 1 shl 20;
  MostGridCells = 1 shl 24;

type
  TJbig2HalftoneParameters = record
    Width: LongInt;
    Height: LongInt;
    Mmr: Boolean;
    Template: LongInt;
    Patterns: TJbig2BitmapList;
    DefaultPixel: LongInt;
    Combination: TJbig2Combination;
    EnableSkip: Boolean;
    GridWidth: Int64;
    GridHeight: Int64;
    GridX: Int64;
    GridY: Int64;
    VectorX: Int64;
    VectorY: Int64;
  end;

{ The patterns of a pattern dictionary coded in Data[Start..Finish). }
function DecodePatternDictionary(Data: PByte; Start, Finish: SizeInt; Mmr: Boolean; Template: LongInt;
  PatternWidth, PatternHeight: LongInt; GrayMax: Int64): TJbig2BitmapList;
function DecodeHalftoneRegion(constref Parameters: TJbig2HalftoneParameters; Data: PByte;
  Start, Finish: SizeInt): TJbig2Bitmap;

implementation

function DecodePatternDictionary(Data: PByte; Start, Finish: SizeInt; Mmr: Boolean; Template: LongInt;
  PatternWidth, PatternHeight: LongInt; GrayMax: Int64): TJbig2BitmapList;
var
  Collective: TJbig2Bitmap;
  Generic: TJbig2GenericParameters;
  Decoder: TArithmeticDecoder;
  Contexts: TBytes;
  Used: SizeInt;
  Gray: Int64;
begin
  Result := nil;
  if (PatternWidth <= 0) or (PatternHeight <= 0) or (GrayMax < 0) or (GrayMax >= MostPatterns) then
    Jbig2Fail('bad pattern dictionary');
  if Mmr then
    Collective := DecodeMmrBitmap(@Data[Start], Finish - Start, (GrayMax + 1) * PatternWidth, PatternHeight, Used)
  else
  begin
    Generic := Default(TJbig2GenericParameters);
    Generic.Template := Template;
    SetNominalAdaptivePixels(Generic);
    Generic.AdaptiveX[0] := -PatternWidth;
    Generic.AdaptiveY[0] := 0;
    Contexts := NewGenericContexts;
    StartArithmeticDecoder(Decoder, Data, Start, Finish);
    Collective := DecodeGenericBitmap(Decoder, Contexts, (GrayMax + 1) * PatternWidth, PatternHeight, Generic);
  end;
  SetLength(Result, GrayMax + 1);
  for Gray := 0 to GrayMax do
    Result[Gray] := ExtractBitmap(Collective, Gray * PatternWidth, 0, PatternWidth, PatternHeight);
end;

{ The grid point (Column, Row) in region coordinates (6.6.5.1). }
procedure GridPoint(constref Parameters: TJbig2HalftoneParameters; Column, Row: Int64; out X, Y: Int64); inline;
begin
  X := SarInt64(Parameters.GridX + Row * Parameters.VectorY + Column * Parameters.VectorX, 8);
  Y := SarInt64(Parameters.GridY + Row * Parameters.VectorX - Column * Parameters.VectorY, 8);
end;

function DecodeHalftoneRegion(constref Parameters: TJbig2HalftoneParameters; Data: PByte;
  Start, Finish: SizeInt): TJbig2Bitmap;
var
  Region, Skip, Plane, Previous: TJbig2Bitmap;
  Generic: TJbig2GenericParameters;
  Decoder: TArithmeticDecoder;
  Contexts: TBytes;
  Values: array of LongWord;
  PatternCount, BitsPerValue, Bit, Column, Row: LongInt;
  X, Y, Position: Int64;
  PatternWidth, PatternHeight: LongInt;
  Used, ByteIndex: SizeInt;
  Value: LongWord;
begin
  PatternCount := Length(Parameters.Patterns);
  if PatternCount = 0 then
    Jbig2Fail('halftone without patterns');
  PatternWidth := Parameters.Patterns[0].Width;
  PatternHeight := Parameters.Patterns[0].Height;
  Region := NewBitmap(Parameters.Width, Parameters.Height, Parameters.DefaultPixel);
  if (Parameters.GridWidth < 0) or (Parameters.GridHeight < 0) or (Parameters.GridWidth > MostBitmapSide) or
    (Parameters.GridHeight > MostBitmapSide) or (Parameters.GridWidth * Parameters.GridHeight > MostGridCells) then
    Jbig2Fail('bad halftone grid');
  ChargePixels(Parameters.GridWidth * Parameters.GridHeight * 4);

  Generic := Default(TJbig2GenericParameters);
  Generic.Template := Parameters.Template;
  SetNominalAdaptivePixels(Generic);
  if Parameters.EnableSkip and not Parameters.Mmr then
  begin
    Skip := NewBitmap(Parameters.GridWidth, Parameters.GridHeight);
    for Row := 0 to Parameters.GridHeight - 1 do
      for Column := 0 to Parameters.GridWidth - 1 do
      begin
        GridPoint(Parameters, Column, Row, X, Y);
        if (X + PatternWidth <= 0) or (X >= Parameters.Width) or (Y + PatternHeight <= 0) or
          (Y >= Parameters.Height) then
          SetPixel(Skip, Column, Row, 1);
      end;
    Generic.UseSkip := True;
    Generic.Skip := Skip;
  end;

  { The gray-scale image (Annex C), from the most significant plane. }
  BitsPerValue := CeilingLog2(PatternCount);
  Values := nil;
  SetLength(Values, Parameters.GridWidth * Parameters.GridHeight);
  Contexts := NewGenericContexts;
  if not Parameters.Mmr then
    StartArithmeticDecoder(Decoder, Data, Start, Finish);
  Position := Start;
  Previous := NewBitmap(Parameters.GridWidth, Parameters.GridHeight);
  for Bit := BitsPerValue - 1 downto 0 do
  begin
    if Parameters.Mmr then
    begin
      Plane := DecodeMmrBitmap(@Data[Position], Finish - Position, Parameters.GridWidth, Parameters.GridHeight, Used);
      Position := Position + Used;
    end
    else
      Plane := DecodeGenericBitmap(Decoder, Contexts, Parameters.GridWidth, Parameters.GridHeight, Generic);
    for ByteIndex := 0 to Length(Plane.Bits) - 1 do
      Plane.Bits[ByteIndex] := Plane.Bits[ByteIndex] xor Previous.Bits[ByteIndex];
    for Row := 0 to Parameters.GridHeight - 1 do
      for Column := 0 to Parameters.GridWidth - 1 do
        if GetPixel(Plane, Column, Row) <> 0 then
          Values[Row * Parameters.GridWidth + Column] := Values[Row * Parameters.GridWidth + Column] or
            (LongWord(1) shl Bit);
    Previous := Plane;
  end;

  { Drawing the patterns (6.6.5.2). }
  for Row := 0 to Parameters.GridHeight - 1 do
    for Column := 0 to Parameters.GridWidth - 1 do
    begin
      GridPoint(Parameters, Column, Row, X, Y);
      if (X + PatternWidth <= 0) or (X >= Parameters.Width) or (Y + PatternHeight <= 0) or (Y >= Parameters.Height) then
        Continue;
      Value := Values[Row * Parameters.GridWidth + Column];
      if Value >= LongWord(PatternCount) then
        Value := PatternCount - 1;
      ChargePixels(PatternWidth * PatternHeight);
      ComposeBitmap(Region, Parameters.Patterns[Value], X, Y, Parameters.Combination);
    end;
  Result := Region;
end;

end.
