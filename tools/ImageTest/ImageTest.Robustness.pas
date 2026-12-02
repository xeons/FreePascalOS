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
  Damaged BMP, ICO, CUR, GIF, PNG, APNG, WebP, JPEG, TIFF and JPEG XL
  files: every good fixture cut at many lengths and with bytes changed
  at random (the same each run). Each must load or be refused with
  EImageError for a reason of the file's; anything else (an access
  violation, a range error with range checks on, which LoadImage turns
  into ImageErrorInternal) fails. One check per fixture, so a failure
  names the file and the damage.

  Then files made to break what the damage above once found: an icon
  whose DIB header gives a negative width, a GIF whose LZW minimum code
  size is above 8, a BigTIFF entry counting 2^62 values, and a picture
  thumbnailed hundreds of times smaller (the scaling weights must stay
  positive).
}
unit ImageTest.Robustness;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

procedure TestRobustness;

implementation

uses
  ImageTest.Random,
  SysUtils,
  Drawing.Colors,
  Image.Errors,
  Image.Model,
  Image.Files,
  Image.Scaling,
  ImageTest.Checks;

const
  Fixtures: array[0..49] of string = (
    'bmp1.bmp', 'bmp4.bmp', 'bmp8-core.bmp', 'bmp16-565.bmp', 'bmp24.bmp', 'bmp32-v5.bmp',
    'bmp32-alphabitfields.bmp', 'bmp-rle8.bmp', 'bmp-rle4.bmp', 'bmp32-profile.bmp', 'dib4.dib',
    'icon-multi.ico', 'pointer.cur', 'icon-png-mixed.ico', 'icon-png-only.ico', 'anim.gif', 'noise.gif',
    'png-c0-d1-i.png', 'png-c3-d4.png', 'png-c6-d16-i.png', 'png-c2-d8.png', 'png-trns-rgb16.png',
    'png-metadata.png', 'png-idat-bytes.png', 'apng-default-frame.png', 'apng-default-separate.png',
    'apng-palette.png', 'webp-lossless-best.webp', 'webp-lossless-palette4.webp', 'webp-lossless-alpha.webp',
    'webp-lossless-smooth.webp', 'webp-lossy-q75.webp', 'webp-lossy-large.webp', 'webp-lossy-alpha.webp',
    'webp-alpha-filter-3.webp', 'webp-anim-flags.webp', 'webp-anim-mixed.webp', 'webp-metadata.webp',
    'jpeg-420.jpg', 'jpeg-progressive-420.jpg', 'jpeg-restart.jpg', 'jpeg-orientation-6.jpg', 'tiff-g4.tif',
    'tiff-g3-2d.tif', 'tiff-lzw.tif', 'tiff-bigtiff-be.tif', 'tiff-jpeg-ycbcr.tif', 'jxl-lossless-palette.jxl',
    'jxl-vardct-d1.jxl', 'jxl-animation.jxl');
  CutsPerFile = 24;
  DamagesPerFile = 40;

var
  DamageRandom: TTestRandom = (State: 12345);

{ An empty string when Data loads or is refused properly; what went
  wrong otherwise. }
function TryDamaged(const Data: TBytes): string;
var
  Image: TImage;
begin
  Result := '';
  Image := nil;
  try
    Image := LoadImage(Data, [ImageLoadApplyOrientation, ImageLoadConvertToSrgb]);
  except
    on Error: EImageError do
      if Error.Reason = ImageErrorInternal then
        Result := Error.Message;
    on Error: Exception do
      Result := Error.ClassName + ': ' + Error.Message;
  end;
  Image.Free;
end;

procedure TestFixture(const Name: string);
var
  Good: TBytes;
  Damaged: TBytes;
  Index: LongInt;
  Changes: LongInt;
  Change: LongInt;
  Problem: string;
  Description: string;
begin
  Good := FixtureBytes(Name);
  Problem := '';
  Description := '';
  for Index := 1 to CutsPerFile do
  begin
    if Problem <> '' then
      Break;
    Damaged := Copy(Good, 0, (Int64(Length(Good)) * Index) div (CutsPerFile + 1));
    Problem := TryDamaged(Damaged);
    Description := 'cut at ' + IntToStr(Length(Damaged));
  end;
  for Index := 1 to DamagesPerFile do
  begin
    if Problem <> '' then
      Break;
    Damaged := Copy(Good);
    Changes := 1 + NextRandom(DamageRandom, 8);
    for Change := 1 to Changes do
      Damaged[NextRandom(DamageRandom, Length(Damaged))] := NextRandom(DamageRandom, 256);
    Problem := TryDamaged(Damaged);
    Description := 'damage ' + IntToStr(Index);
  end;
  Check(Problem = '', 'damaged ' + Name + ' loads or is refused');
  if Problem <> '' then
    Note(Description + ': ' + Problem);
end;

procedure PutWordLittle(var Data: TBytes; Offset: LongInt; Value: LongWord);
begin
  Data[Offset] := Byte(Value);
  Data[Offset + 1] := Byte(Value shr 8);
end;

procedure PutLongLittle(var Data: TBytes; Offset: LongInt; Value: LongWord);
begin
  PutWordLittle(Data, Offset, Value and $FFFF);
  PutWordLittle(Data, Offset + 2, Value shr 16);
end;

procedure PutQuadLittle(var Data: TBytes; Offset: LongInt; Value: QWord);
begin
  PutLongLittle(Data, Offset, LongWord(Value and $FFFFFFFF));
  PutLongLittle(Data, Offset + 4, LongWord(Value shr 32));
end;

{ One 16 x 16 entry whose DIB header says the width is -5: the
  directory's own size is kept, and the header is refused. }
procedure TestIconNegativeWidth;
var
  Data: TBytes;
begin
  Data := nil;
  SetLength(Data, 22 + 40 + 16 * 16 * 4);
  PutWordLittle(Data, 2, 1);
  PutWordLittle(Data, 4, 1);
  Data[6] := 16;
  Data[7] := 16;
  PutWordLittle(Data, 10, 1);
  PutWordLittle(Data, 12, 32);
  PutLongLittle(Data, 14, Length(Data) - 22);
  PutLongLittle(Data, 18, 22);
  PutLongLittle(Data, 22, 40);
  PutLongLittle(Data, 26, LongWord(-5));
  PutLongLittle(Data, 30, 32);
  PutWordLittle(Data, 34, 1);
  PutWordLittle(Data, 36, 32);
  Check(TryDamaged(Data) = '', 'icon with a negative width in its DIB header refused');
end;

{ A 1 x 1 GIF with LZW minimum code size 9: its one code, literal 300
  (then the end code, 513), is index 44. }
procedure TestGifWideLiterals;
const
  Bytes: array[0..34] of Byte = (
    Ord('G'), Ord('I'), Ord('F'), Ord('8'), Ord('9'), Ord('a'), 1, 0, 1, 0, $80, 0, 0,
    0, 0, 0, 255, 255, 255,
    $2C, 0, 0, 0, 0, 1, 0, 1, 0, 0,
    9, 3, $2C, $05, $08, 0);
var
  Data: TBytes;
begin
  Data := nil;
  SetLength(Data, Length(Bytes) + 1);
  Move(Bytes[0], Data[0], Length(Bytes));
  Data[High(Data)] := $3B;
  Check(TryDamaged(Data) = '', 'GIF with LZW minimum code size 9 loads or is refused');
end;

{ A BigTIFF whose one entry (ImageWidth, SHORT) counts 2^62 values. }
procedure TestBigTiffHugeCount;
var
  Data: TBytes;
begin
  Data := nil;
  SetLength(Data, 16 + 8 + 20 + 8);
  Data[0] := Ord('I');
  Data[1] := Ord('I');
  PutWordLittle(Data, 2, 43);
  PutWordLittle(Data, 4, 8);
  PutQuadLittle(Data, 8, 16);
  PutQuadLittle(Data, 16, 1);
  PutWordLittle(Data, 24, 256);
  PutWordLittle(Data, 26, 3);
  PutQuadLittle(Data, 28, QWord(1) shl 62);
  PutQuadLittle(Data, 36, 64);
  Check(TryDamaged(Data) = '', 'BigTIFF entry counting 2^62 values refused');
end;

{ 26688 x 48 red, thumbnailed to 64 x 1: 417 source pixels to each,
  whose rounded weights add up to more than the whole. }
procedure TestThumbnailManyToOne;
var
  Source, Thumbnail: TImage;
  Index: LongInt;
  AllRed: Boolean;
begin
  Source := TImage.Create(26688, 48);
  Thumbnail := nil;
  try
    Source.Fill(ArgbColor(255, 255, 0, 0));
    AllRed := False;
    try
      Thumbnail := ThumbnailImage(Source, 64, 48);
      AllRed := (Thumbnail.Width = 64) and (Thumbnail.Height = 1);
      for Index := 0 to Thumbnail.Width * Thumbnail.Height - 1 do
        if Thumbnail.Pixels[Index] <> ArgbColor(255, 255, 0, 0) then
          AllRed := False;
    except
      on Error: Exception do
        Note('thumbnail: ' + Error.ClassName + ': ' + Error.Message);
    end;
    Check(AllRed, 'thumbnail 417 times smaller keeps the colour');
  finally
    Thumbnail.Free;
    Source.Free;
  end;
end;

procedure TestRobustness;
var
  Index: LongInt;
begin
  for Index := Low(Fixtures) to High(Fixtures) do
    TestFixture(Fixtures[Index]);
  TestIconNegativeWidth;
  TestGifWideLiterals;
  TestBigTiffHugeCount;
  TestThumbnailManyToOne;
end;

end.
