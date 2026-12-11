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
  The generic refinement region decoding procedure of JBIG2 (ITU-T
  T.88, 6.3): a bitmap decoded as a correction of a reference bitmap
  (a symbol, or what the page already shows), each pixel in the context
  of pixels already decoded and of the reference pixels around the
  corresponding place. Template 0 has 13 pixels, two of them adaptive;
  template 1 has 10.

  The order of the context bits makes the SLTP contexts of Figures 14
  and 15 (only the reference pixel under the current one set) 0x0010
  and 0x0008. With typical prediction, a pixel of a "typical" row whose
  3 x 3 reference neighbourhood is all one colour takes that colour.
}
unit Pdf.Jbig2.Refinement;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Pdf.ArithmeticDecoder,
  Pdf.Jbig2.Bitmaps;

type
  TJbig2RefinementParameters = record
    Template: LongInt;
    TypicalPrediction: Boolean;
    { Where the reference sits: reference pixel (X - OffsetX, Y - OffsetY)
      corresponds to pixel (X, Y). }
    ReferenceOffsetX: LongInt;
    ReferenceOffsetY: LongInt;
    { AT pixel 1 (in the bitmap) and 2 (in the reference); template 0. }
    AdaptiveX: array[0..1] of LongInt;
    AdaptiveY: array[0..1] of LongInt;
  end;

const
  RefinementContextCount = 1 shl 13;

function NewRefinementContexts: TBytes;
procedure SetNominalRefinementPixels(var Parameters: TJbig2RefinementParameters);
function DecodeRefinementBitmap(var Decoder: TArithmeticDecoder; var Contexts: TBytes; Width, Height: LongInt;
  constref Reference: TJbig2Bitmap; constref Parameters: TJbig2RefinementParameters): TJbig2Bitmap;

implementation

function NewRefinementContexts: TBytes;
begin
  Result := nil;
  SetLength(Result, RefinementContextCount);
end;

procedure SetNominalRefinementPixels(var Parameters: TJbig2RefinementParameters);
begin
  Parameters.AdaptiveX[0] := -1;
  Parameters.AdaptiveY[0] := -1;
  Parameters.AdaptiveX[1] := -1;
  Parameters.AdaptiveY[1] := -1;
end;

{ 1 or 0 if the 3 x 3 reference pixels around (X, Y) are all that,
  else -1. }
function UniformNeighbourhood(constref Reference: TJbig2Bitmap; X, Y: LongInt): LongInt;
var
  First, DeltaX, DeltaY: LongInt;
begin
  First := GetPixel(Reference, X - 1, Y - 1);
  for DeltaY := -1 to 1 do
    for DeltaX := -1 to 1 do
      if GetPixel(Reference, X + DeltaX, Y + DeltaY) <> First then
        Exit(-1);
  Result := First;
end;

function DecodeRefinementBitmap(var Decoder: TArithmeticDecoder; var Contexts: TBytes; Width, Height: LongInt;
  constref Reference: TJbig2Bitmap; constref Parameters: TJbig2RefinementParameters): TJbig2Bitmap;
var
  X, Y, RX, RY, Value, Context, Predicted: LongInt;
  Typical: Boolean;
  Template, DX, DY: LongInt;
  Bitmap: TJbig2Bitmap;

  function Above(Column: LongInt): LongInt; inline;
  begin
    Result := GetPixel(Bitmap, Column, Y - 1);
  end;

  function Ref(Column, Row: LongInt): LongInt; inline;
  begin
    Result := GetPixel(Reference, Column, Row);
  end;

begin
  Template := Parameters.Template;
  if (Template < 0) or (Template > 1) then
    Jbig2Fail('bad refinement template');
  if Length(Contexts) < RefinementContextCount then
    SetLength(Contexts, RefinementContextCount);
  Bitmap := NewBitmap(Width, Height);
  DX := Parameters.ReferenceOffsetX;
  DY := Parameters.ReferenceOffsetY;
  Typical := False;
  for Y := 0 to Height - 1 do
  begin
    if Parameters.TypicalPrediction then
    begin
      if Template = 0 then
        Context := $0010
      else
        Context := $0008;
      if DecodeArithmeticBit(Decoder, Contexts[Context]) <> 0 then
        Typical := not Typical;
    end;
    RY := Y - DY;
    for X := 0 to Width - 1 do
    begin
      RX := X - DX;
      if Typical then
      begin
        Predicted := UniformNeighbourhood(Reference, RX, RY);
        if Predicted >= 0 then
        begin
          if Predicted <> 0 then
            SetPixel(Bitmap, X, Y, 1);
          Continue;
        end;
      end;
      if Template = 0 then
        Context := Ref(RX + 1, RY + 1) or (Ref(RX, RY + 1) shl 1) or (Ref(RX - 1, RY + 1) shl 2) or
          (Ref(RX + 1, RY) shl 3) or (Ref(RX, RY) shl 4) or (Ref(RX - 1, RY) shl 5) or
          (Ref(RX + 1, RY - 1) shl 6) or (Ref(RX, RY - 1) shl 7) or
          (Ref(RX + Parameters.AdaptiveX[1], RY + Parameters.AdaptiveY[1]) shl 8) or
          (GetPixel(Bitmap, X - 1, Y) shl 9) or (Above(X + 1) shl 10) or (Above(X) shl 11) or
          (GetPixel(Bitmap, X + Parameters.AdaptiveX[0], Y + Parameters.AdaptiveY[0]) shl 12)
      else
        Context := Ref(RX + 1, RY + 1) or (Ref(RX, RY + 1) shl 1) or
          (Ref(RX + 1, RY) shl 2) or (Ref(RX, RY) shl 3) or (Ref(RX - 1, RY) shl 4) or
          (Ref(RX, RY - 1) shl 5) or (GetPixel(Bitmap, X - 1, Y) shl 6) or
          (Above(X + 1) shl 7) or (Above(X) shl 8) or (Above(X - 1) shl 9);
      Value := DecodeArithmeticBit(Decoder, Contexts[Context]);
      if Value <> 0 then
        SetPixel(Bitmap, X, Y, 1);
    end;
  end;
  Result := Bitmap;
end;

end.
