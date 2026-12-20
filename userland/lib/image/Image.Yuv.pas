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
  Camera pictures in YUV, made RGB: YUY2 (4:2:2 packed, Y0 U Y1 V for
  each two pixels) and NV12 (4:2:0: the Y plane, then U and V
  interleaved at half the width and height), as webcams send them.
  Webcams use BT.601 with studio range (Y 16-235, U and V 16-240), the
  colours JPEG/JFIF would call limited; the integer coefficients are
  the usual 8-bit fixed point ones (x 256, rounded).
}
unit Image.Yuv;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  Image.Model;

{ The picture in Data (Length bytes); nil if Length is too small for
  Width x Height. }
function ImageFromYuy2(Data: PByte; Length: PtrUInt; Width, Height: LongInt): TImage;
function ImageFromNv12(Data: PByte; Length: PtrUInt; Width, Height: LongInt): TImage;
{ One pixel as $FFRRGGBB. }
function YuvToColor(Y, U, V: LongInt): LongWord;

implementation

function Clamp(Value: LongInt): LongWord; inline;
begin
  if Value < 0 then
    Result := 0
  else if Value > 255 then
    Result := 255
  else
    Result := LongWord(Value);
end;

function YuvToColor(Y, U, V: LongInt): LongWord;
var
  Luma: LongInt;
  Blue, Red: LongInt;
begin
  Luma := 298 * (Y - 16);
  Blue := U - 128;
  Red := V - 128;
  Result := $FF000000 or (Clamp((Luma + 409 * Red + 128) div 256) shl 16) or
    (Clamp((Luma - 100 * Blue - 208 * Red + 128) div 256) shl 8) or Clamp((Luma + 516 * Blue + 128) div 256);
end;

function ImageFromYuy2(Data: PByte; Length: PtrUInt; Width, Height: LongInt): TImage;
var
  X, Y: LongInt;
  Source: PByte;
  Line: PLongWord;
  Stride: PtrUInt;
begin
  Result := nil;
  { An odd width still takes whole pairs. }
  Stride := ((PtrUInt(Width) + 1) div 2) * 4;
  if (Width <= 0) or (Height <= 0) or (Length < Stride * PtrUInt(Height)) then
    Exit;
  Result := TImage.Create(Width, Height);
  for Y := 0 to Height - 1 do
  begin
    Source := Data + PtrUInt(Y) * Stride;
    Line := Result.Line(Y);
    X := 0;
    while X < Width do
    begin
      Line[X] := YuvToColor(Source[0], Source[1], Source[3]);
      if X + 1 < Width then
        Line[X + 1] := YuvToColor(Source[2], Source[1], Source[3]);
      Inc(Source, 4);
      Inc(X, 2);
    end;
  end;
end;

function ImageFromNv12(Data: PByte; Length: PtrUInt; Width, Height: LongInt): TImage;
var
  X, Y: LongInt;
  Luma: PByte;
  Chroma: PByte;
  Line: PLongWord;
  ChromaWidth: PtrUInt;
begin
  Result := nil;
  if (Width <= 0) or (Height <= 0) then
    Exit;
  ChromaWidth := (PtrUInt(Width) + 1) and not PtrUInt(1);
  if Length < PtrUInt(Width) * PtrUInt(Height) + ChromaWidth * ((PtrUInt(Height) + 1) div 2) then
    Exit;
  Result := TImage.Create(Width, Height);
  for Y := 0 to Height - 1 do
  begin
    Luma := Data + PtrUInt(Y) * PtrUInt(Width);
    Chroma := Data + PtrUInt(Width) * PtrUInt(Height) + PtrUInt(Y div 2) * ChromaWidth;
    Line := Result.Line(Y);
    for X := 0 to Width - 1 do
      Line[X] := YuvToColor(Luma[X], Chroma[(X div 2) * 2], Chroma[(X div 2) * 2 + 1]);
  end;
end;

end.
