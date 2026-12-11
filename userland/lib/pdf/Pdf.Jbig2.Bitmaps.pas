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
  The bitmaps a JBIG2 decoder works on (ITU-T T.88): one bit a pixel,
  rows of (Width + 7) div 8 bytes, the leftmost pixel in the highest
  bit, 1 = black. Pixels outside a bitmap read as 0, as the templates
  of the generic and refinement procedures want.

  Also the limits that keep a hostile stream from exhausting memory or
  time: no bitmap over 2^28 pixels or 2^20 pixels on a side, and a
  budget of pixels a whole decoding may create and draw (every bitmap
  and every symbol drawn is charged), after which decoding stops with
  EJbig2Error. Every failure of a JBIG2 stream is that exception.
}
unit Pdf.Jbig2.Bitmaps;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils;

type
  EJbig2Error = class(Exception);

  { The combination operators of regions, symbols and patterns. }
  TJbig2Combination = (CombineOr, CombineAnd, CombineXor, CombineXnor, CombineReplace);

  TJbig2Bitmap = record
    Width: LongInt;
    Height: LongInt;
    Stride: LongInt;
    Bits: TBytes;
  end;

  TJbig2BitmapList = array of TJbig2Bitmap;

const
  MostBitmapSide = 1 shl 20;
  MostBitmapPixels = Int64(1) shl 28;
  { What one decoding may create and draw in all, in pixels. }
  DecodingPixelBudget = Int64(1) shl 29;
  { What making any bitmap costs at least, so that millions of empty
    symbols cost something. }
  LeastBitmapCharge = 256;

procedure Jbig2Fail(const Reason: string);
{ Notes a failure caught while decoding: one that is not EJbig2Error (or
  running out of memory) is a fault of the decoder, which tests count. }
procedure NoteFailure(Failure: Exception);
{ How many faults NoteFailure has seen in this thread. }
function InternalFaults: LongInt;

{ Starts a decoding's budget afresh. }
procedure ResetPixelBudget;
{ Charges Count pixels of work; EJbig2Error once the budget is spent. }
procedure ChargePixels(Count: Int64);

{ A bitmap of Width x Height pixels, all Value (0 or 1); EJbig2Error
  past the limits. Width or Height may be 0 (an empty bitmap). }
function NewBitmap(Width, Height: Int64; Value: LongInt = 0): TJbig2Bitmap;
function GetPixel(constref Bitmap: TJbig2Bitmap; X, Y: LongInt): LongInt; inline;
procedure SetPixel(var Bitmap: TJbig2Bitmap; X, Y: LongInt; Value: LongInt); inline;
procedure FillBitmap(var Bitmap: TJbig2Bitmap; Value: LongInt);
{ Combines Source into Target with its top left pixel at (X, Y); what
  falls outside Target is left out. }
procedure ComposeBitmap(var Target: TJbig2Bitmap; constref Source: TJbig2Bitmap; X, Y: Int64;
  Combination: TJbig2Combination);
{ The Width x Height pixels of Source from (X, Y); outside is 0. }
function ExtractBitmap(constref Source: TJbig2Bitmap; X, Y, Width, Height: Int64): TJbig2Bitmap;
{ Makes Bitmap Height rows high, keeping its rows; new rows are Value. }
procedure ResizeBitmapHeight(var Bitmap: TJbig2Bitmap; Height: Int64; Value: LongInt);
{ The row at Y (0 <= Y < Height) as a pointer to its first byte. }
function RowAt(var Bitmap: TJbig2Bitmap; Y: LongInt): PByte; inline;

implementation

threadvar
  PixelsLeft: Int64;
  FaultCount: LongInt;

procedure NoteFailure(Failure: Exception);
begin
  if not (Failure is EJbig2Error) and not (Failure is EOutOfMemory) then
    Inc(FaultCount);
end;

function InternalFaults: LongInt;
begin
  Result := FaultCount;
end;

procedure Jbig2Fail(const Reason: string);
begin
  raise EJbig2Error.Create('JBIG2: ' + Reason);
end;

procedure ResetPixelBudget;
begin
  PixelsLeft := DecodingPixelBudget;
end;

procedure ChargePixels(Count: Int64);
begin
  if Count < 0 then
    Count := 0;
  PixelsLeft := PixelsLeft - Count;
  if PixelsLeft < 0 then
    Jbig2Fail('decoding needs too much work');
end;

function NewBitmap(Width, Height: Int64; Value: LongInt): TJbig2Bitmap;
begin
  if (Width < 0) or (Height < 0) or (Width > MostBitmapSide) or (Height > MostBitmapSide) or
    (Width * Height > MostBitmapPixels) then
    Jbig2Fail('bitmap too large');
  ChargePixels(Width * Height + LeastBitmapCharge);
  Result.Width := Width;
  Result.Height := Height;
  Result.Stride := (Width + 7) div 8;
  Result.Bits := nil;
  SetLength(Result.Bits, Int64(Result.Stride) * Height);
  if (Value <> 0) and (Length(Result.Bits) > 0) then
    FillChar(Result.Bits[0], Length(Result.Bits), $FF);
end;

function GetPixel(constref Bitmap: TJbig2Bitmap; X, Y: LongInt): LongInt;
begin
  if (X < 0) or (Y < 0) or (X >= Bitmap.Width) or (Y >= Bitmap.Height) then
    Exit(0);
  Result := (Bitmap.Bits[Y * Bitmap.Stride + (X shr 3)] shr (7 - (X and 7))) and 1;
end;

procedure SetPixel(var Bitmap: TJbig2Bitmap; X, Y: LongInt; Value: LongInt);
var
  Index: LongInt;
  Mask: Byte;
begin
  if (X < 0) or (Y < 0) or (X >= Bitmap.Width) or (Y >= Bitmap.Height) then
    Exit;
  Index := Y * Bitmap.Stride + (X shr 3);
  Mask := $80 shr (X and 7);
  if Value <> 0 then
    Bitmap.Bits[Index] := Bitmap.Bits[Index] or Mask
  else
    Bitmap.Bits[Index] := Bitmap.Bits[Index] and not Mask;
end;

function RowAt(var Bitmap: TJbig2Bitmap; Y: LongInt): PByte;
begin
  Result := @Bitmap.Bits[Y * Bitmap.Stride];
end;

procedure FillBitmap(var Bitmap: TJbig2Bitmap; Value: LongInt);
begin
  if Length(Bitmap.Bits) = 0 then
    Exit;
  if Value <> 0 then
    FillChar(Bitmap.Bits[0], Length(Bitmap.Bits), $FF)
  else
    FillChar(Bitmap.Bits[0], Length(Bitmap.Bits), 0);
end;

{ Sixteen source bits starting at pixel X of a row, the first in the
  highest bit (pixels past the row's end are 0). }
function SourceBitsAt(Row: PByte; RowBytes, X: LongInt): LongWord; inline;
var
  Index: LongInt;
  Value: LongWord;
begin
  Index := X shr 3;
  Value := LongWord(Row[Index]) shl 16;
  if Index + 1 < RowBytes then
    Value := Value or (LongWord(Row[Index + 1]) shl 8);
  if Index + 2 < RowBytes then
    Value := Value or Row[Index + 2];
  Result := ((Value shl (X and 7)) shr 8) and $FFFF;
end;

procedure ComposeBitmap(var Target: TJbig2Bitmap; constref Source: TJbig2Bitmap; X, Y: Int64;
  Combination: TJbig2Combination);
var
  FirstColumn, LastColumn, FirstRow, LastRow: Int64;
  Row, Column, SourceX, Count: LongInt;
  TargetRow, SourceRow: PByte;
  Bits, Mask, Old: LongWord;
  TargetIndex, Shift: LongInt;
begin
  FirstColumn := X;
  if FirstColumn < 0 then
    FirstColumn := 0;
  LastColumn := X + Source.Width;
  if LastColumn > Target.Width then
    LastColumn := Target.Width;
  FirstRow := Y;
  if FirstRow < 0 then
    FirstRow := 0;
  LastRow := Y + Source.Height;
  if LastRow > Target.Height then
    LastRow := Target.Height;
  if (FirstColumn >= LastColumn) or (FirstRow >= LastRow) then
    Exit;
  for Row := FirstRow to LastRow - 1 do
  begin
    TargetRow := @Target.Bits[Row * Target.Stride];
    SourceRow := @Source.Bits[(Row - Y) * Source.Stride];
    Column := FirstColumn;
    while Column < LastColumn do
    begin
      { Up to eight pixels at a time, within one target byte. }
      Count := 8 - (Column and 7);
      if Column + Count > LastColumn then
        Count := LastColumn - Column;
      SourceX := Column - X;
      Bits := SourceBitsAt(SourceRow, Source.Stride, SourceX) shr 8;
      Shift := Column and 7;
      Mask := (($FF shl (8 - Count)) and $FF) shr Shift;
      Bits := (Bits shr Shift) and Mask;
      TargetIndex := Column shr 3;
      Old := TargetRow[TargetIndex];
      case Combination of
        CombineOr: Old := Old or Bits;
        CombineAnd: Old := Old and (Bits or not Mask);
        CombineXor: Old := Old xor Bits;
        CombineXnor: Old := Old xor (not Bits and Mask);
      else
        Old := (Old and not Mask) or Bits;
      end;
      TargetRow[TargetIndex] := Byte(Old);
      Inc(Column, Count);
    end;
  end;
end;

function ExtractBitmap(constref Source: TJbig2Bitmap; X, Y, Width, Height: Int64): TJbig2Bitmap;
begin
  Result := NewBitmap(Width, Height);
  ComposeBitmap(Result, Source, -X, -Y, CombineReplace);
end;

procedure ResizeBitmapHeight(var Bitmap: TJbig2Bitmap; Height: Int64; Value: LongInt);
var
  OldLength: SizeInt;
begin
  if Height = Bitmap.Height then
    Exit;
  if (Height < 0) or (Height > MostBitmapSide) or (Int64(Bitmap.Width) * Height > MostBitmapPixels) then
    Jbig2Fail('bitmap too large');
  if Height > Bitmap.Height then
    ChargePixels(Int64(Bitmap.Width) * (Height - Bitmap.Height));
  OldLength := Length(Bitmap.Bits);
  SetLength(Bitmap.Bits, Int64(Bitmap.Stride) * Height);
  if (Length(Bitmap.Bits) > OldLength) then
    if Value <> 0 then
      FillChar(Bitmap.Bits[OldLength], Length(Bitmap.Bits) - OldLength, $FF)
    else
      FillChar(Bitmap.Bits[OldLength], Length(Bitmap.Bits) - OldLength, 0);
  Bitmap.Height := Height;
end;

end.
