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
  The generic region decoding procedure of JBIG2 (ITU-T T.88, 6.2) with
  arithmetic coding: each pixel decoded in the context of pixels already
  decoded around it, chosen by one of four templates (16, 13, 10 and 10
  pixels), some of them adaptive (AT) pixels the encoder may move.

  The order of the context bits is the one of the SLTP contexts the
  standard fixes for typical prediction (Figures 8 to 11: 0x9B25,
  0x0795, 0x00E5 and 0x0195), so the "row is typical" decisions share
  their statistics with the right pixel context. The pixels of the two
  rows above and of the current row move through shift registers; the
  AT pixels are read where they are.
}
unit Pdf.Jbig2.GenericRegions;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Pdf.ArithmeticDecoder,
  Pdf.Jbig2.Bitmaps;

type
  TJbig2GenericParameters = record
    Template: LongInt;
    TypicalPrediction: Boolean;
    { The AT pixels (only the first is used by templates 1 to 3). }
    AdaptiveX: array[0..3] of LongInt;
    AdaptiveY: array[0..3] of LongInt;
    { Pixels set in Skip (as large as the bitmap) are 0, not decoded. }
    UseSkip: Boolean;
    Skip: TJbig2Bitmap;
  end;

const
  GenericContextCount = 1 shl 16;

{ The nominal AT pixels of Template. }
procedure SetNominalAdaptivePixels(var Parameters: TJbig2GenericParameters);
{ Contexts for the generic procedure, all zero. }
function NewGenericContexts: TBytes;
{ Decodes a Width x Height bitmap; Contexts is GenericContextCount long. }
function DecodeGenericBitmap(var Decoder: TArithmeticDecoder; var Contexts: TBytes; Width, Height: LongInt;
  constref Parameters: TJbig2GenericParameters): TJbig2Bitmap;

implementation

const
  TypicalContexts: array[0..3] of LongInt = ($9B25, $0795, $00E5, $0195);

procedure SetNominalAdaptivePixels(var Parameters: TJbig2GenericParameters);
const
  NominalX: array[0..3] of LongInt = (3, -3, 2, -2);
  NominalY: array[0..3] of LongInt = (-1, -1, -2, -2);
var
  Index: LongInt;
begin
  for Index := 0 to 3 do
  begin
    Parameters.AdaptiveX[Index] := NominalX[Index];
    Parameters.AdaptiveY[Index] := NominalY[Index];
  end;
  case Parameters.Template of
    1: Parameters.AdaptiveX[0] := 3;
    2, 3: Parameters.AdaptiveX[0] := 2;
  end;
end;

function NewGenericContexts: TBytes;
begin
  Result := nil;
  SetLength(Result, GenericContextCount);
end;

procedure CopyRowAbove(var Bitmap: TJbig2Bitmap; Y: LongInt);
begin
  if (Y > 0) and (Bitmap.Stride > 0) then
    Move(Bitmap.Bits[(Y - 1) * Bitmap.Stride], Bitmap.Bits[Y * Bitmap.Stride], Bitmap.Stride);
end;

function DecodeGenericBitmap(var Decoder: TArithmeticDecoder; var Contexts: TBytes; Width, Height: LongInt;
  constref Parameters: TJbig2GenericParameters): TJbig2Bitmap;
var
  X, Y, Value, Context, Template: LongInt;
  TwoAbove, OneAbove, Current: LongWord;
  Typical: Boolean;
  AX, AY: array[0..3] of LongInt;
  Index: LongInt;
begin
  Template := Parameters.Template;
  if (Template < 0) or (Template > 3) then
    Jbig2Fail('bad template');
  if Length(Contexts) < GenericContextCount then
    SetLength(Contexts, GenericContextCount);
  if Parameters.UseSkip and ((Parameters.Skip.Width < Width) or (Parameters.Skip.Height < Height)) then
    Jbig2Fail('skip bitmap too small');
  Result := NewBitmap(Width, Height);
  for Index := 0 to 3 do
  begin
    AX[Index] := Parameters.AdaptiveX[Index];
    AY[Index] := Parameters.AdaptiveY[Index];
  end;
  Typical := False;
  for Y := 0 to Height - 1 do
  begin
    if Parameters.TypicalPrediction then
    begin
      if DecodeArithmeticBit(Decoder, Contexts[TypicalContexts[Template]]) <> 0 then
        Typical := not Typical;
      if Typical then
      begin
        CopyRowAbove(Result, Y);
        Continue;
      end;
    end;
    { Each register holds the pixels of its row up to and including the
      rightmost one the template reads, that pixel in bit 0. }
    case Template of
      0:
        begin
          TwoAbove := (GetPixel(Result, 0, Y - 2) shl 1) or GetPixel(Result, 1, Y - 2);
          OneAbove := (GetPixel(Result, 0, Y - 1) shl 2) or (GetPixel(Result, 1, Y - 1) shl 1) or
            GetPixel(Result, 2, Y - 1);
        end;
      1:
        begin
          TwoAbove := (GetPixel(Result, 0, Y - 2) shl 2) or (GetPixel(Result, 1, Y - 2) shl 1) or
            GetPixel(Result, 2, Y - 2);
          OneAbove := (GetPixel(Result, 0, Y - 1) shl 2) or (GetPixel(Result, 1, Y - 1) shl 1) or
            GetPixel(Result, 2, Y - 1);
        end;
      2:
        begin
          TwoAbove := (GetPixel(Result, 0, Y - 2) shl 1) or GetPixel(Result, 1, Y - 2);
          OneAbove := (GetPixel(Result, 0, Y - 1) shl 1) or GetPixel(Result, 1, Y - 1);
        end;
    else
      begin
        TwoAbove := 0;
        OneAbove := (GetPixel(Result, 0, Y - 1) shl 1) or GetPixel(Result, 1, Y - 1);
      end;
    end;
    Current := 0;
    for X := 0 to Width - 1 do
    begin
      if Parameters.UseSkip and (GetPixel(Parameters.Skip, X, Y) <> 0) then
        Value := 0
      else
      begin
        case Template of
          0:
            Context := LongInt(Current) or (GetPixel(Result, X + AX[0], Y + AY[0]) shl 4) or
              LongInt(OneAbove shl 5) or (GetPixel(Result, X + AX[1], Y + AY[1]) shl 10) or
              (GetPixel(Result, X + AX[2], Y + AY[2]) shl 11) or LongInt(TwoAbove shl 12) or
              (GetPixel(Result, X + AX[3], Y + AY[3]) shl 15);
          1:
            Context := LongInt(Current) or (GetPixel(Result, X + AX[0], Y + AY[0]) shl 3) or
              LongInt(OneAbove shl 4) or LongInt(TwoAbove shl 9);
          2:
            Context := LongInt(Current) or (GetPixel(Result, X + AX[0], Y + AY[0]) shl 2) or
              LongInt(OneAbove shl 3) or LongInt(TwoAbove shl 7);
        else
          Context := LongInt(Current) or (GetPixel(Result, X + AX[0], Y + AY[0]) shl 4) or
            LongInt(OneAbove shl 5);
        end;
        Value := DecodeArithmeticBit(Decoder, Contexts[Context]);
        if Value <> 0 then
          SetPixel(Result, X, Y, 1);
      end;
      case Template of
        0:
          begin
            TwoAbove := ((TwoAbove shl 1) or LongWord(GetPixel(Result, X + 2, Y - 2))) and $07;
            OneAbove := ((OneAbove shl 1) or LongWord(GetPixel(Result, X + 3, Y - 1))) and $1F;
            Current := ((Current shl 1) or LongWord(Value)) and $0F;
          end;
        1:
          begin
            TwoAbove := ((TwoAbove shl 1) or LongWord(GetPixel(Result, X + 3, Y - 2))) and $0F;
            OneAbove := ((OneAbove shl 1) or LongWord(GetPixel(Result, X + 3, Y - 1))) and $1F;
            Current := ((Current shl 1) or LongWord(Value)) and $07;
          end;
        2:
          begin
            TwoAbove := ((TwoAbove shl 1) or LongWord(GetPixel(Result, X + 2, Y - 2))) and $07;
            OneAbove := ((OneAbove shl 1) or LongWord(GetPixel(Result, X + 2, Y - 1))) and $0F;
            Current := ((Current shl 1) or LongWord(Value)) and $03;
          end;
      else
        begin
          OneAbove := ((OneAbove shl 1) or LongWord(GetPixel(Result, X + 2, Y - 1))) and $1F;
          Current := ((Current shl 1) or LongWord(Value)) and $0F;
        end;
      end;
    end;
  end;
end;

end.
