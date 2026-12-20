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
  Camera pictures made RGB (Image.Yuv): BT.601 studio range black,
  white and grey; red, green and blue; YUY2 sharing U and V between two
  pixels (an odd width too), NV12 sharing them between four; data too
  short refused.
}
unit ImageTest.Yuv;

{$mode objfpc}
{$H+}

interface

procedure TestYuv;

implementation

uses
  SysUtils,
  Image.Model,
  Image.Yuv,
  ImageTest.Checks;

{ Each channel within one of the expected (the fixed point rounds). }
procedure CheckColor(Actual, Expected: LongWord; const Name: string);
var
  Shift: Integer;
  Near: Boolean;
begin
  Near := True;
  for Shift := 0 to 3 do
    if Abs(LongInt((Actual shr (Shift * 8)) and $FF) - LongInt((Expected shr (Shift * 8)) and $FF)) > 1 then
      Near := False;
  Check(Near, Name + ': ' + IntToHex(Actual, 8) + ' (expected ' + IntToHex(Expected, 8) + ')');
end;

procedure TestColors;
begin
  CheckColor(YuvToColor(16, 128, 128), $FF000000, 'yuv black');
  CheckColor(YuvToColor(235, 128, 128), $FFFFFFFF, 'yuv white');
  CheckColor(YuvToColor(126, 128, 128), $FF808080, 'yuv grey');
  CheckColor(YuvToColor(0, 128, 128), $FF000000, 'yuv below black clamps');
  { BT.601 red, green and blue in studio range (Y, Cb, Cr). }
  CheckColor(YuvToColor(81, 90, 240), $FFFF0000, 'yuv red');
  CheckColor(YuvToColor(145, 54, 34), $FF00FF00, 'yuv green');
  CheckColor(YuvToColor(41, 240, 110), $FF0000FF, 'yuv blue');
end;

procedure TestYuy2;
const
  { 3 x 1: white and black sharing grey chroma, then a lone red pixel. }
  Data: array[0..7] of Byte = (235, 128, 16, 128, 81, 90, 0, 240);
var
  Image: TImage;
begin
  Image := ImageFromYuy2(@Data[0], SizeOf(Data), 3, 1);
  try
    Check(Image <> nil, 'yuy2 3 x 1 made');
    if Image = nil then
      Exit;
    CheckColor(Image.GetPixel(0, 0), $FFFFFFFF, 'yuy2 first pixel');
    CheckColor(Image.GetPixel(1, 0), $FF000000, 'yuy2 second pixel');
    CheckColor(Image.GetPixel(2, 0), $FFFF0000, 'yuy2 odd last pixel');
  finally
    Image.Free;
  end;
  Check(ImageFromYuy2(@Data[0], 7, 3, 1) = nil, 'yuy2 too short refused');
end;

procedure TestNv12;
const
  { 2 x 2: four lumas, one U V pair. }
  Data: array[0..5] of Byte = (16, 235, 126, 81, 90, 240);
var
  Image: TImage;
begin
  Image := ImageFromNv12(@Data[0], SizeOf(Data), 2, 2);
  try
    Check(Image <> nil, 'nv12 2 x 2 made');
    if Image = nil then
      Exit;
    CheckColor(Image.GetPixel(1, 1), $FFFF0000, 'nv12 red where the chroma is red''s');
    Check((Image.GetPixel(0, 0) and $FFFFFF) <> 0, 'nv12 shares chroma across four pixels');
  finally
    Image.Free;
  end;
  Check(ImageFromNv12(@Data[0], 5, 2, 2) = nil, 'nv12 too short refused');
end;

procedure TestYuv;
begin
  TestColors;
  TestYuy2;
  TestNv12;
end;

end.
