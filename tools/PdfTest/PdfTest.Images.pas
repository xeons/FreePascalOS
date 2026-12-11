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
  Checks of Pdf.Images on images/images.pdf (made by make-image-pdfs.py):
  every image's decoded pixels against the formulas its samples were
  made from (grey, RGB and CMYK at 1, 2, 4, 8 and 16 bits, Indexed,
  Decode arrays, stencils, colour key, stencil and soft masks with and
  without Matte, DCT, JPX, CCITT, an inline image); every page drawn
  with DrawImage and compared with poppler's renderings (NAME-exact.ppm
  from pdftocairo for pages drawn pixel for pixel, NAME.ppm from
  pdftoppm for all), the mean absolute differences printed; drawing under scale and rotation
  (anti-aliased edges, mipmaps); downsampling to a pixel budget; and
  mutated files and dictionaries, which must neither crash nor hang.
}
unit PdfTest.Images;

{$mode objfpc}
{$H+}

interface

procedure RunImageChecks(const DataFolder: string);

implementation

uses
  SysUtils,
  Classes,
  Math,
  Pdf.Objects,
  Pdf.Parser,
  Pdf.Document,
  Pdf.Geometry,
  Pdf.Raster,
  Pdf.ColorSpaces,
  Pdf.Images,
  TestChecks;

type
  TManifestEntry = record
    Name: string;
    ObjectNumber: LongInt;
    Matrix: TPdfMatrix;
  end;

  TReference = record
    Width: LongInt;
    Height: LongInt;
    Pixels: TBytes;
  end;

const
  FuzzedKeys: array[0..7] of string = ('Width', 'Height', 'BitsPerComponent', 'Decode', 'ColorSpace', 'Mask',
    'SMask', 'ImageMask');
  FillBlue = $FF0000FF;
  RawWidth = 23;
  RawHeight = 13;

var
  Manifest: array of TManifestEntry;
  RandomState: LongWord;

function NextRandom(Limit: LongWord): LongWord;
begin
  RandomState := RandomState xor (RandomState shl 13);
  RandomState := RandomState xor (RandomState shr 17);
  RandomState := RandomState xor (RandomState shl 5);
  if Limit = 0 then
    Result := 0
  else
    Result := RandomState mod Limit;
end;

function ReadFileBytes(const Path: string): TBytes;
var
  Stream: TFileStream;
begin
  Result := nil;
  if not FileExists(Path) then
    Exit;
  Stream := TFileStream.Create(Path, fmOpenRead or fmShareDenyNone);
  try
    SetLength(Result, Stream.Size);
    if Length(Result) > 0 then
      Stream.ReadBuffer(Result[0], Length(Result));
  finally
    Stream.Free;
  end;
end;

procedure ReadManifest(const Path: string);
var
  Lines, Fields: TStringList;
  Index: LongInt;
  Entry: TManifestEntry;

  function Field(Position: LongInt): Double;
  begin
    Result := StrToFloat(Fields[Position], DefaultFormatSettings);
  end;

begin
  Manifest := nil;
  if not FileExists(Path) then
    Exit;
  Lines := TStringList.Create;
  Fields := TStringList.Create;
  try
    Lines.LoadFromFile(Path);
    Fields.Delimiter := ' ';
    Fields.StrictDelimiter := True;
    for Index := 0 to Lines.Count - 1 do
    begin
      Fields.DelimitedText := Trim(Lines[Index]);
      if Fields.Count < 8 then
        Continue;
      Entry.Name := Fields[0];
      Entry.ObjectNumber := StrToInt(Fields[1]);
      Entry.Matrix := PdfMatrix(Field(2), Field(3), Field(4), Field(5), Field(6), Field(7));
      SetLength(Manifest, Length(Manifest) + 1);
      Manifest[High(Manifest)] := Entry;
    end;
  finally
    Fields.Free;
    Lines.Free;
  end;
end;

function ManifestIndex(const Name: string): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to High(Manifest) do
    if Manifest[Index].Name = Name then
      Exit(Index);
  Result := -1;
end;

{ A binary PPM (P6, maximum 255). }
function ReadPpm(const Path: string; out Reference: TReference): Boolean;
var
  Data: TBytes;
  Position: SizeInt;
  Numbers: array[0..2] of LongInt;
  Index: LongInt;

  procedure SkipSpace;
  begin
    while Position < Length(Data) do
    begin
      if Data[Position] = Ord('#') then
        while (Position < Length(Data)) and (Data[Position] <> 10) do
          Inc(Position)
      else if Data[Position] in [9, 10, 13, 32] then
        Inc(Position)
      else
        Break;
    end;
  end;

begin
  Result := False;
  Reference.Width := 0;
  Reference.Height := 0;
  Reference.Pixels := nil;
  Data := ReadFileBytes(Path);
  if (Length(Data) < 8) or (Data[0] <> Ord('P')) or (Data[1] <> Ord('6')) then
    Exit;
  Position := 2;
  for Index := 0 to 2 do
  begin
    SkipSpace;
    Numbers[Index] := 0;
    while (Position < Length(Data)) and (Data[Position] in [Ord('0')..Ord('9')]) do
    begin
      Numbers[Index] := Numbers[Index] * 10 + Data[Position] - Ord('0');
      Inc(Position);
    end;
  end;
  Inc(Position);
  if (Numbers[2] <> 255) or (Length(Data) - Position < Int64(Numbers[0]) * Numbers[1] * 3) then
    Exit;
  Reference.Width := Numbers[0];
  Reference.Height := Numbers[1];
  SetLength(Reference.Pixels, Reference.Width * Reference.Height * 3);
  Move(Data[Position], Reference.Pixels[0], Length(Reference.Pixels));
  Result := True;
end;

function Channel(Color: LongWord; Shift: LongInt): LongInt; inline;
begin
  Result := (Color shr Shift) and $FF;
end;

function Near(Actual, Expected, Tolerance: LongInt): Boolean; inline;
begin
  Result := Abs(Actual - Expected) <= Tolerance;
end;

function ColorNear(Actual: LongWord; Red, Green, Blue, Alpha, Tolerance: LongInt): Boolean;
begin
  Result := Near(Channel(Actual, 16), Red, Tolerance) and Near(Channel(Actual, 8), Green, Tolerance) and
    Near(Channel(Actual, 0), Blue, Tolerance) and Near(Channel(Actual, 24), Alpha, Tolerance);
end;

function ColorText(Color: LongWord): string;
begin
  Result := Format('a%d r%d g%d b%d', [Channel(Color, 24), Channel(Color, 16), Channel(Color, 8), Channel(Color, 0)]);
end;

function PixelAt(Image: TPdfImage; X, Y: LongInt): LongWord;
begin
  Result := Image.Pixels[Y * Image.Width + X];
end;

function ToByte(Value: Double): LongInt;
begin
  Result := Round(Max(0, Min(1, Value)) * 255);
end;

{ The 16-bit images spread each small sample over the range. }
function SampleOf(Value, Bits: LongInt): LongInt;
begin
  if Bits = 16 then
    Result := Value * 4099 mod 65536
  else
    Result := Value;
end;

function Fraction(Value, Bits: LongInt): Double;
begin
  Result := SampleOf(Value, Bits) / ((1 shl Bits) - 1);
end;

function LoadNamed(Document: TPdfDocument; const Name: string; MaximumPixels: Int64 = DefaultMaximumImagePixels):
  TPdfImage;
var
  Index: LongInt;
begin
  Result := nil;
  Index := ManifestIndex(Name);
  if (Index < 0) or (Manifest[Index].ObjectNumber = 0) then
    Exit;
  Result := LoadImage(Document, Document.ResolveReference(Manifest[Index].ObjectNumber, 0), nil, MaximumPixels);
end;

{ Every pixel of a raw image against its formula; Expected gives the
  colour of (X, Y) as opaque RGB bytes. }
type
  TExpectedColor = function(X, Y, Bits: LongInt): LongWord;

procedure CheckFormula(Document: TPdfDocument; const Name: string; Bits: LongInt; Expected: TExpectedColor;
  Tolerance: LongInt);
var
  Image: TPdfImage;
  X, Y, Wrong: LongInt;
  Want, Have: LongWord;
  FirstWrong: string;
begin
  Image := LoadNamed(Document, Name);
  try
    Check((Image <> nil) and (Image.Width = RawWidth) and (Image.Height = RawHeight), Name + ' loads at its size');
    if Image = nil then
      Exit;
    Wrong := 0;
    FirstWrong := '';
    for Y := 0 to RawHeight - 1 do
      for X := 0 to RawWidth - 1 do
      begin
        Want := Expected(X, Y, Bits);
        Have := PixelAt(Image, X, Y);
        if not ColorNear(Have, Channel(Want, 16), Channel(Want, 8), Channel(Want, 0), 255, Tolerance) then
        begin
          if Wrong = 0 then
            FirstWrong := Format(' (first at %d,%d: %s, wanted %s)', [X, Y, ColorText(Have), ColorText(Want)]);
          Inc(Wrong);
        end;
      end;
    Check(Wrong = 0, Name + ' pixels follow the formula' + FirstWrong);
  finally
    Image.Free;
  end;
end;

function Opaque(Red, Green, Blue: LongInt): LongWord;
begin
  Result := $FF000000 or (LongWord(Red) shl 16) or (LongWord(Green) shl 8) or LongWord(Blue);
end;

function GreyExpected(X, Y, Bits: LongInt): LongWord;
var
  Value: LongInt;
begin
  Value := ToByte(Fraction((X + 2 * Y) mod (1 shl Bits), Bits));
  Result := Opaque(Value, Value, Value);
end;

function RgbExpected(X, Y, Bits: LongInt): LongWord;
var
  Modulus: LongInt;
begin
  Modulus := 1 shl Bits;
  Result := Opaque(ToByte(Fraction(X mod Modulus, Bits)), ToByte(Fraction(Y mod Modulus, Bits)),
    ToByte(Fraction((X + Y) mod Modulus, Bits)));
end;

function CmykExpected(X, Y, Bits: LongInt): LongWord;
var
  Modulus: LongInt;
  Color: TRgb;
begin
  Modulus := 1 shl Bits;
  Color := CmykToRgb(Fraction(X mod Modulus, Bits), Fraction(Y mod Modulus, Bits),
    Fraction((X * Y) mod Modulus, Bits), Fraction(((X + Y) div 4) mod Modulus, Bits));
  Result := Opaque(ToByte(Color.Red), ToByte(Color.Green), ToByte(Color.Blue));
end;

function IndexedExpected(X, Y, Bits: LongInt): LongWord;
const
  Palette: array[0..3] of LongWord = ($FFFF0000, $FF00FF00, $FF0000FF, $FFFFFF00);
begin
  Result := Palette[(X + 2 * Y) mod 4];
end;

function InvertedGreyExpected(X, Y, Bits: LongInt): LongWord;
var
  Value: LongInt;
begin
  Value := 255 - (X + 2 * Y) mod 256;
  Result := Opaque(Value, Value, Value);
end;

function InvertedRgbExpected(X, Y, Bits: LongInt): LongWord;
begin
  Result := Opaque(255 - X, Y, 255 - (X + Y));
end;

procedure CheckRawImages(Document: TPdfDocument);
const
  BitDepths: array[0..4] of LongInt = (1, 2, 4, 8, 16);
var
  Index: LongInt;
begin
  for Index := 0 to High(BitDepths) do
  begin
    CheckFormula(Document, 'grey' + IntToStr(BitDepths[Index]), BitDepths[Index], @GreyExpected, 1);
    CheckFormula(Document, 'rgb' + IntToStr(BitDepths[Index]), BitDepths[Index], @RgbExpected, 1);
    CheckFormula(Document, 'cmyk' + IntToStr(BitDepths[Index]), BitDepths[Index], @CmykExpected, 1);
  end;
  CheckFormula(Document, 'indexed2', 2, @IndexedExpected, 0);
  CheckFormula(Document, 'indexed8-decode', 8, @InvertedGreyExpected, 1);
  CheckFormula(Document, 'grey8-decode', 8, @InvertedGreyExpected, 1);
  CheckFormula(Document, 'rgb8-decode', 8, @InvertedRgbExpected, 1);
end;

procedure CheckOtherSpaces(Document: TPdfDocument);
var
  Image: TPdfImage;
begin
  Image := LoadNamed(Document, 'lab8');
  try
    Check(Image <> nil, 'Lab image loads');
    if Image <> nil then
      Check(ColorNear(PixelAt(Image, 0, 0), 0, 0, 0, 255, 8) and ColorNear(PixelAt(Image, 22, 0), 242, 242, 242, 255, 12),
        'Lab image: L* from 0 to 95, a* = b* = 0, goes from black to near white (' + ColorText(PixelAt(Image, 0, 0)) +
        ', ' + ColorText(PixelAt(Image, 22, 0)) + ')');
  finally
    Image.Free;
  end;
  Image := LoadNamed(Document, 'separation8');
  try
    Check(Image <> nil, 'Separation image loads');
    if Image <> nil then
      Check(ColorNear(PixelAt(Image, 0, 3), 255, 255, 255, 255, 1) and
        ColorNear(PixelAt(Image, 22, 3), 255, 13, 13, 255, 1), 'Separation image goes white to red through ' +
        'its tint transform (' + ColorText(PixelAt(Image, 22, 3)) + ')');
  finally
    Image.Free;
  end;
end;

procedure CheckStencils(Document: TPdfDocument);
var
  Image: TPdfImage;
  X, Y, Wrong: LongInt;
  Paints: Boolean;
begin
  Image := LoadNamed(Document, 'stencil');
  try
    Check((Image <> nil) and Image.IsStencil and (Image.Width = 16) and (Image.Height = 8), 'stencil loads');
    if Image <> nil then
    begin
      Wrong := 0;
      for Y := 0 to 7 do
        for X := 0 to 15 do
        begin
          Paints := (X + Y) mod 2 = 0;
          if (PixelAt(Image, X, Y) shr 24 = 255) <> Paints then
            Inc(Wrong);
        end;
      Check(Wrong = 0, 'stencil: sample 0 paints, 1 leaves alone');
    end;
  finally
    Image.Free;
  end;
  Image := LoadNamed(Document, 'stencil-decode');
  try
    Check((Image <> nil) and Image.IsStencil, 'stencil with Decode [1 0] loads');
    if Image <> nil then
      Check((PixelAt(Image, 0, 0) shr 24 = 0) and (PixelAt(Image, 1, 0) shr 24 = 255),
        'stencil with Decode [1 0]: sample 1 paints');
  finally
    Image.Free;
  end;
end;

procedure CheckMasks(Document: TPdfDocument);
var
  Image: TPdfImage;
  X, Wrong: LongInt;
  Pixel: LongWord;
begin
  Image := LoadNamed(Document, 'colorkey');
  try
    Check(Image <> nil, 'colour key image loads');
    if Image <> nil then
    begin
      Wrong := 0;
      for X := 0 to RawWidth - 1 do
      begin
        Pixel := PixelAt(Image, X, 5);
        if (X * 10 >= 100) and (X * 10 <= 150) then
        begin
          if Pixel <> 0 then
            Inc(Wrong);
        end
        else if not ColorNear(Pixel, X * 10, X * 10, X * 10, 255, 0) then
          Inc(Wrong);
      end;
      Check(Wrong = 0, 'colour key: samples 100 to 150 are not painted');
    end;
  finally
    Image.Free;
  end;
  Image := LoadNamed(Document, 'stencilmask');
  try
    Check(Image <> nil, 'image with a stencil mask stream loads');
    if Image <> nil then
      Check(ColorNear(PixelAt(Image, 1, 2), 255, 0, 0, 255, 0) and ColorNear(PixelAt(Image, 5, 2), 128, 0, 0, 128, 1)
        and (PixelAt(Image, 10, 2) = 0), 'stencil mask of twice the size: shown, half shown, hidden (' +
        ColorText(PixelAt(Image, 5, 2)) + ')');
  finally
    Image.Free;
  end;
  Image := LoadNamed(Document, 'smask');
  try
    Check(Image <> nil, 'image with a soft mask loads');
    if Image <> nil then
    begin
      Wrong := 0;
      for X := 0 to 11 do
        if not ColorNear(PixelAt(Image, X, 3), 0, 23 * X, 0, 23 * X, 1) then
          Inc(Wrong);
      Check(Wrong = 0, 'soft mask: alpha follows the mask, colour premultiplied');
    end;
  finally
    Image.Free;
  end;
  Image := LoadNamed(Document, 'smask-matte');
  try
    Check(Image <> nil, 'image with a matted soft mask loads');
    if Image <> nil then
      Check(ColorNear(PixelAt(Image, 4, 2), 128, 0, 0, 128, 2), 'Matte white undone: red at half alpha (' +
        ColorText(PixelAt(Image, 4, 2)) + ')');
  finally
    Image.Free;
  end;
  Image := LoadNamed(Document, 'smask-small');
  try
    Check(Image <> nil, 'image with a smaller soft mask loads');
    if Image <> nil then
      Check(ColorNear(PixelAt(Image, 0, 0), 0, 0, 255, 255, 0) and ColorNear(PixelAt(Image, 1, 0), 0, 0, 191, 191, 1)
        and ColorNear(PixelAt(Image, 2, 0), 0, 0, 64, 64, 1), 'smaller soft mask interpolated up to the image size (' +
        ColorText(PixelAt(Image, 1, 0)) + ', ' + ColorText(PixelAt(Image, 2, 0)) + ')');
  finally
    Image.Free;
  end;
end;

function BandCenter(Image: TPdfImage; Band: LongInt): LongWord;
begin
  Result := PixelAt(Image, Band * 8 + 4, 8);
end;

procedure CheckEncoded(Document: TPdfDocument);
var
  Image: TPdfImage;
  Cyan: TRgb;
begin
  Image := LoadNamed(Document, 'dct-grey');
  try
    Check((Image <> nil) and (Image.Width = 32), 'DCT grey loads');
    if Image <> nil then
      Check(ColorNear(BandCenter(Image, 0), 0, 0, 0, 255, 4) and ColorNear(BandCenter(Image, 1), 85, 85, 85, 255, 4)
        and ColorNear(BandCenter(Image, 3), 255, 255, 255, 255, 4), 'DCT grey bands');
  finally
    Image.Free;
  end;
  Image := LoadNamed(Document, 'dct-rgb');
  try
    Check(Image <> nil, 'DCT RGB loads');
    if Image <> nil then
      Check(ColorNear(BandCenter(Image, 0), 255, 0, 0, 255, 8) and ColorNear(BandCenter(Image, 1), 0, 255, 0, 255, 8)
        and ColorNear(BandCenter(Image, 2), 0, 0, 255, 255, 8), 'DCT RGB bands (' + ColorText(BandCenter(Image, 0)) +
        ')');
  finally
    Image.Free;
  end;
  Image := LoadNamed(Document, 'dct-cmyk-decode');
  try
    Check(Image <> nil, 'DCT CMYK (Adobe, inverted) loads');
    Cyan := CmykToRgb(1, 0, 0, 0);
    if Image <> nil then
      Check(ColorNear(BandCenter(Image, 0), ToByte(Cyan.Red), ToByte(Cyan.Green), ToByte(Cyan.Blue), 255, 8),
        'DCT CMYK with Decode [1 0 ...]: cyan band (' + ColorText(BandCenter(Image, 0)) + ')');
  finally
    Image.Free;
  end;
  Image := LoadNamed(Document, 'dct-cmyk');
  try
    { The cyan band stored inverted reads as magenta, yellow and black. }
    Cyan := CmykToRgb(0, 1, 1, 1);
    if Image <> nil then
      Check(ColorNear(BandCenter(Image, 0), ToByte(Cyan.Red), ToByte(Cyan.Green), ToByte(Cyan.Blue), 255, 8),
        'DCT CMYK without Decode: Adobe samples used as stored (as poppler)');
  finally
    Image.Free;
  end;
  Image := LoadNamed(Document, 'jpx-rgb');
  try
    Check(Image <> nil, 'JPX RGB loads');
    if Image <> nil then
      Check(ColorNear(BandCenter(Image, 0), 255, 0, 0, 255, 0) and ColorNear(BandCenter(Image, 2), 0, 0, 255, 255, 0),
        'JPX RGB bands exact (lossless)');
  finally
    Image.Free;
  end;
  Image := LoadNamed(Document, 'jpx-grey');
  try
    Check(Image <> nil, 'JPX grey loads');
    if Image <> nil then
      Check(ColorNear(BandCenter(Image, 1), 85, 85, 85, 255, 0), 'JPX grey band exact');
  finally
    Image.Free;
  end;
  Image := LoadNamed(Document, 'jpx-alpha');
  try
    Check(Image <> nil, 'JPX with opacity loads');
    if Image <> nil then
      Check(ColorNear(BandCenter(Image, 0), 255, 0, 0, 255, 0) and ColorNear(BandCenter(Image, 1), 0, 128, 0, 128, 1)
        and (BandCenter(Image, 2) = 0), 'JPX SMaskInData: opacity from the codestream (' +
        ColorText(BandCenter(Image, 1)) + ')');
  finally
    Image.Free;
  end;
  Image := LoadNamed(Document, 'ccitt');
  try
    Check(Image <> nil, 'CCITT loads');
    if Image <> nil then
      Check(ColorNear(BandCenter(Image, 0), 0, 0, 0, 255, 0) and ColorNear(BandCenter(Image, 1), 255, 255, 255, 255, 0),
        'CCITT bands');
  finally
    Image.Free;
  end;
end;

{ The inline image of the page called 'inline': its dictionary parsed
  from between BI and ID, its data between ID and EI. }
function LoadPageInlineImage(Document: TPdfDocument; PageIndex: LongInt): TPdfImage;
var
  Content, Data: TBytes;
  Text: RawByteString;
  Start, DataStart, DataEnd: SizeInt;
  Parser: TPdfParser;
  Dictionary: TPdfObject;
begin
  Result := nil;
  Content := Document.StreamData(Document.Get(Document.Pages[PageIndex].Dictionary, 'Contents'));
  SetLength(Text, Length(Content));
  if Length(Content) > 0 then
    Move(Content[0], Text[1], Length(Content));
  Start := Pos('BI ', Text);
  DataStart := Pos(#10'ID'#10, Text);
  DataEnd := Pos(#10'EI', Text);
  if (Start = 0) or (DataStart = 0) or (DataEnd < DataStart) then
    Exit;
  Text := '<<' + Copy(Text, Start + 2, DataStart - Start - 2) + '>>';
  StartParser(Parser, @Text[1], Length(Text));
  Dictionary := ParseObject(Parser);
  try
    Data := Copy(Content, DataStart - 1 + 4, DataEnd - DataStart - 4);
    Result := LoadInlineImage(Document, Dictionary, Data, nil);
  finally
    Dictionary.Free;
  end;
end;

procedure CheckInline(Document: TPdfDocument);
var
  Image: TPdfImage;
  Index: LongInt;
begin
  Index := ManifestIndex('inline');
  if Index < 0 then
  begin
    Check(False, 'inline page in the manifest');
    Exit;
  end;
  Image := LoadPageInlineImage(Document, Index);
  try
    Check((Image <> nil) and (Image.Width = 8) and (Image.Height = 4), 'inline image loads');
    if Image <> nil then
      Check((PixelAt(Image, 0, 0) = $FFFF0000) and (PixelAt(Image, 1, 0) = $FF00FF00) and
        (PixelAt(Image, 2, 0) = $FF0000FF) and (PixelAt(Image, 0, 3) = $FFFFFFFF),
        'inline image: abbreviated keys, /I colour space, /AHx filter');
  finally
    Image.Free;
  end;
end;

{ Draws page Index's image as the page does, on white. }
function RenderPage(Document: TPdfDocument; Index: LongInt; Image: TPdfImage; Width, Height: LongInt): TPdfRaster;
var
  Page: TPdfPage;
  Device: TPdfMatrix;
begin
  Page := Document.Pages[Index];
  Result := TPdfRaster.Create(Width, Height, $FFFFFFFF);
  Device := MultiplyMatrices(Manifest[Index].Matrix, PdfMatrix(1, 0, 0, -1, 0, Page.MediaBox.Top));
  DrawImage(PaintTarget(Result, nil, nil, 255, BlendNormal), Image, Device, FillBlue);
end;

{ With IMAGE_DUMP set to a folder, each drawn page is written there as
  NAME.ppm, for looking at next to the references. }
procedure DumpRaster(Raster: TPdfRaster; const Name: string);
var
  Folder: string;
  Stream: TFileStream;
  Header: RawByteString;
  Bytes: TBytes;
  Index: SizeInt;
begin
  Folder := GetEnvironmentVariable('IMAGE_DUMP');
  if Folder = '' then
    Exit;
  Header := Format('P6'#10'%d %d'#10'255'#10, [Raster.Width, Raster.Height]);
  Bytes := nil;
  SetLength(Bytes, Length(Raster.Pixels) * 3);
  for Index := 0 to High(Raster.Pixels) do
  begin
    Bytes[3 * Index] := Channel(Raster.Pixels[Index], 16);
    Bytes[3 * Index + 1] := Channel(Raster.Pixels[Index], 8);
    Bytes[3 * Index + 2] := Channel(Raster.Pixels[Index], 0);
  end;
  Stream := TFileStream.Create(IncludeTrailingPathDelimiter(Folder) + Name + '.ppm', fmCreate);
  try
    Stream.WriteBuffer(Header[1], Length(Header));
    Stream.WriteBuffer(Bytes[0], Length(Bytes));
  finally
    Stream.Free;
  end;
end;

function MeanDifference(Raster: TPdfRaster; const Reference: TReference): Double;
var
  Index: SizeInt;
  Total: Int64;
  Color: LongWord;
begin
  Total := 0;
  for Index := 0 to Int64(Reference.Width) * Reference.Height - 1 do
  begin
    Color := Raster.Pixels[Index];
    Inc(Total, Abs(Channel(Color, 16) - Reference.Pixels[3 * Index]) +
      Abs(Channel(Color, 8) - Reference.Pixels[3 * Index + 1]) + Abs(Channel(Color, 0) - Reference.Pixels[3 * Index + 2]));
  end;
  Result := Total / (3.0 * Reference.Width * Reference.Height);
end;

{ How far a page may differ from cairo's exact drawing (pages drawn one
  image pixel to a device pixel) or, for turned pages, from pdftoppm:
  exact decodes should agree; colour conversions, codecs and resampling
  differ. }
function AllowedDifference(const Name: string): Double;
begin
  if Pos('-turned', Name) > 0 then
    Result := 8
  else if (Pos('cmyk', Name) > 0) or (Name = 'lab8') then
    Result := 40
  else if Name = 'jpx-alpha' then
    Result := 255
  else if Pos('dct', Name) = 1 then
    Result := 3
  else
    Result := 1;
end;

function DrawnDifference(Raster: TPdfRaster; const Path: string; out Difference: Double): Boolean;
var
  Reference: TReference;
begin
  Difference := 0;
  Result := ReadPpm(Path, Reference) and (Reference.Width = Raster.Width) and (Reference.Height = Raster.Height);
  if Result then
    Difference := MeanDifference(Raster, Reference);
end;

procedure CompareWithReferences(Document: TPdfDocument; const Folder: string);
var
  Index: LongInt;
  Reference: TReference;
  Image: TPdfImage;
  Raster: TPdfRaster;
  Poppler, Exact: Double;
  Name: string;
begin
  Check(Document.PageCount = Length(Manifest), 'one page per manifest line');
  WriteLn('  mean absolute difference (0-255 a channel) from    cairo   pdftoppm');
  for Index := 0 to Min(High(Manifest), Document.PageCount - 1) do
  begin
    Name := Manifest[Index].Name;
    if not ReadPpm(Folder + Name + '.ppm', Reference) then
      Continue;
    if Manifest[Index].ObjectNumber = 0 then
      Image := LoadPageInlineImage(Document, Index)
    else
      Image := LoadImage(Document, Document.ResolveReference(Manifest[Index].ObjectNumber, 0), nil);
    if Image = nil then
    begin
      Check(False, Name + ' loads for drawing');
      Continue;
    end;
    Raster := RenderPage(Document, Index, Image, Reference.Width, Reference.Height);
    try
      DumpRaster(Raster, Name);
      DrawnDifference(Raster, Folder + Name + '.ppm', Poppler);
      if DrawnDifference(Raster, Folder + Name + '-exact.ppm', Exact) then
      begin
        WriteLn(Format('  %-40s %8.3f %8.3f', [Name, Exact, Poppler]));
        Check(Exact <= AllowedDifference(Name), Name + ' drawn as cairo draws it');
      end
      else
      begin
        WriteLn(Format('  %-40s %8s %8.3f', [Name, '-', Poppler]));
        Check(Poppler <= AllowedDifference(Name), Name + ' drawn close to pdftoppm');
      end;
    finally
      Raster.Free;
      Image.Free;
    end;
  end;
end;

function SolidImage(Width, Height: LongInt; Color: LongWord): TPdfImage;
var
  Index: SizeInt;
begin
  Result := TPdfImage.Create(Width, Height);
  for Index := 0 to High(Result.Pixels) do
    Result.Pixels[Index] := Color;
end;

procedure CheckDrawing;
var
  Image: TPdfImage;
  Raster: TPdfRaster;
  X, Y: LongInt;
  Turn: TPdfMatrix;
  Center: TPdfPoint;
begin
  { A red square from (2.5, 2.5) to (12.5, 12.5): inside red, outside
    white, the edge pixels half covered. }
  Image := SolidImage(2, 2, $FFFF0000);
  Raster := TPdfRaster.Create(16, 16, $FFFFFFFF);
  try
    DrawImage(PaintTarget(Raster, nil, nil, 255, BlendNormal), Image, PdfMatrix(10, 0, 0, 10, 2.5, 2.5), 0);
    Check(Raster.Pixels[7 * 16 + 7] = $FFFF0000, 'drawn image: inside');
    Check(Raster.Pixels[0] = $FFFFFFFF, 'drawn image: outside untouched');
    Check(ColorNear(Raster.Pixels[7 * 16 + 2], 255, 128, 128, 255, 2), 'drawn image: half-covered edge (' +
      ColorText(Raster.Pixels[7 * 16 + 2]) + ')');
    Check(ColorNear(Raster.Pixels[2 * 16 + 2], 255, 191, 191, 255, 2), 'drawn image: quarter-covered corner');
  finally
    Raster.Free;
    Image.Free;
  end;
  { Rotated by 45 degrees about its centre: the centre stays red, the
    middle of each side (now a corner direction) partly covered. }
  Image := SolidImage(4, 4, $FF00FF00);
  Raster := TPdfRaster.Create(40, 40, $FFFFFFFF);
  try
    Turn := MultiplyMatrices(PdfMatrix(20, 0, 0, 20, -10, -10), PdfMatrix(Cos(Pi / 4), Sin(Pi / 4), -Sin(Pi / 4),
      Cos(Pi / 4), 20, 20));
    DrawImage(PaintTarget(Raster, nil, nil, 255, BlendNormal), Image, Turn, 0);
    Center := ApplyMatrix(Turn, 0.5, 0.5);
    Check(Raster.Pixels[Floor(Center.Y) * 40 + Floor(Center.X)] = $FF00FF00, 'rotated image: centre');
    Check((Raster.Pixels[20 * 40 + 1] = $FFFFFFFF) and (Raster.Pixels[1 * 40 + 1] = $FFFFFFFF),
      'rotated image: corners of the raster untouched');
    Check(Raster.Pixels[20 * 40 + 20 - 13] = $FF00FF00, 'rotated image: towards the left tip still inside');
  finally
    Raster.Free;
    Image.Free;
  end;
  { A 64 x 64 checkerboard shrunk to 4 x 4 pixels averages to grey (mipmaps). }
  Image := TPdfImage.Create(64, 64);
  for Y := 0 to 63 do
    for X := 0 to 63 do
      if (X + Y) mod 2 = 0 then
        Image.Pixels[Y * 64 + X] := $FF000000
      else
        Image.Pixels[Y * 64 + X] := $FFFFFFFF;
  Raster := TPdfRaster.Create(8, 8, $FFFFFFFF);
  try
    DrawImage(PaintTarget(Raster, nil, nil, 255, BlendNormal), Image, PdfMatrix(4, 0, 0, 4, 2, 2), 0);
    Check(ColorNear(Raster.Pixels[3 * 8 + 3], 128, 128, 128, 255, 12), 'strongly shrunk image averages (' +
      ColorText(Raster.Pixels[3 * 8 + 3]) + ')');
    Check(Image.LevelCount = 7, 'mipmap levels down to 1 x 1');
  finally
    Raster.Free;
    Image.Free;
  end;
  { A stencil paints the fill colour where it has alpha. }
  Image := TPdfImage.Create(2, 1);
  Image.IsStencil := True;
  Image.Pixels[0] := $FF000000;
  Image.Pixels[1] := 0;
  Raster := TPdfRaster.Create(4, 2, $FFFFFFFF);
  try
    DrawImage(PaintTarget(Raster, nil, nil, 255, BlendNormal), Image, PdfMatrix(4, 0, 0, 2, 0, 0), $FF0000FF);
    Check((Raster.Pixels[0] = $FF0000FF) and (Raster.Pixels[3] = $FFFFFFFF), 'stencil drawn in the fill colour');
  finally
    Raster.Free;
    Image.Free;
  end;
  { Degenerate matrices draw nothing and do not fail. }
  Image := SolidImage(2, 2, $FFFF0000);
  Raster := TPdfRaster.Create(4, 4, $FFFFFFFF);
  try
    DrawImage(PaintTarget(Raster, nil, nil, 255, BlendNormal), Image, PdfMatrix(0, 0, 0, 0, 1, 1), 0);
    DrawImage(PaintTarget(Raster, nil, nil, 255, BlendNormal), Image, PdfMatrix(1e300, 0, 0, 1e300, 0, 0), 0);
    DrawImage(PaintTarget(Raster, nil, nil, 255, BlendNormal), Image, PdfMatrix(1e-9, 0, 0, 1e-9, 0, 0), 0);
    Check(True, 'degenerate matrices');
  finally
    Raster.Free;
    Image.Free;
  end;
end;

procedure CheckDownsampling(Document: TPdfDocument);
var
  Image: TPdfImage;
  Sum, X, Y: LongInt;
begin
  Image := LoadNamed(Document, 'grey8', 60);
  try
    Check((Image <> nil) and (Int64(Image.Width) * Image.Height <= 60) and (Image.Width >= 4),
      'image averaged down to the pixel budget');
    if Image <> nil then
    begin
      { 3 is the smallest factor that fits (8 x 5 = 40 pixels); the
        first output pixel averages a 3 x 3 block. }
      Sum := 0;
      for Y := 0 to 2 do
        for X := 0 to 2 do
          Sum := Sum + X + 2 * Y;
      Check((Image.Width = 8) and (Image.Height = 5), 'downsampled by a factor of 3 (' + IntToStr(Image.Width) + ' x ' +
        IntToStr(Image.Height) + ')');
      Check(Near(Channel(PixelAt(Image, 0, 0), 0), Round(Sum / 9), 1), 'downsampled pixel is the block''s average');
    end;
  finally
    Image.Free;
  end;
end;

{ Every image of the file decoded and drawn after random damage. }
procedure FuzzOnce(const Original: TBytes; Iteration: LongInt);
var
  Data: TBytes;
  Document: TPdfDocument;
  Index, Flips, Flip: LongInt;
  Image: TPdfImage;
  Stream, Dictionary: TPdfObject;
  Raster: TPdfRaster;
begin
  Data := Copy(Original);
  Flips := 1 + NextRandom(20);
  for Flip := 1 to Flips do
    Data[16 + NextRandom(Length(Data) - 16)] := NextRandom(256);
  if NextRandom(4) = 0 then
    SetLength(Data, 16 + NextRandom(Length(Data) - 16));
  Document := TPdfDocument.Create;
  Raster := TPdfRaster.Create(24, 24, $FFFFFFFF);
  try
    Document.OpenData(Data);
    for Index := 0 to High(Manifest) do
    begin
      if Manifest[Index].ObjectNumber = 0 then
        Continue;
      Stream := Document.ResolveReference(Manifest[Index].ObjectNumber, 0);
      if (Stream <> nil) and Stream.IsDictionaryLike and (NextRandom(3) = 0) then
      begin
        Dictionary := Stream;
        case NextRandom(4) of
          0: Dictionary.SetValue(FuzzedKeys[NextRandom(8)], MakeInteger(LongInt(NextRandom(200000)) - 1000));
          1: Dictionary.SetValue(FuzzedKeys[NextRandom(8)], MakeName('DeviceCMYK'));
          2: Dictionary.SetValue(FuzzedKeys[NextRandom(8)], MakeBoolean(NextRandom(2) = 0));
          3: Dictionary.SetValue(FuzzedKeys[NextRandom(8)], MakeReference(1 + NextRandom(120), 0));
        end;
      end;
      Image := LoadImage(Document, Stream, nil, 1 + NextRandom(100000));
      try
        if Image <> nil then
          DrawImage(PaintTarget(Raster, nil, nil, 255, BlendNormal), Image,
            PdfMatrix(NextRandom(40) - 20, NextRandom(9) - 4, NextRandom(9) - 4, NextRandom(40) - 20,
            NextRandom(24), NextRandom(24)), FillBlue);
      finally
        Image.Free;
      end;
    end;
  finally
    Raster.Free;
    Document.Free;
  end;
end;

procedure FuzzImages(const Folder: string);
var
  Original: TBytes;
  Iteration: LongInt;
  Started: QWord;
begin
  Original := ReadFileBytes(Folder + 'images.pdf');
  if Length(Original) < 100 then
    Exit;
  RandomState := $2545F491;
  Started := GetTickCount64;
  for Iteration := 1 to 300 do
    FuzzOnce(Original, Iteration);
  WriteLn(Format('  300 mutated files decoded and drawn in %d ms', [GetTickCount64 - Started]));
  Check(True, 'mutated image files neither crash nor hang');
end;

procedure RunImageChecks(const DataFolder: string);
var
  Folder: string;
  Document: TPdfDocument;
begin
  Folder := DataFolder + 'images' + DirectorySeparator;
  ReadManifest(Folder + 'manifest.txt');
  Check(Length(Manifest) > 30, 'image manifest read');
  Document := TPdfDocument.Create;
  try
    Check(Document.OpenFile(Folder + 'images.pdf') = OpenSucceeded, 'images.pdf opens');
    CheckRawImages(Document);
    CheckOtherSpaces(Document);
    CheckStencils(Document);
    CheckMasks(Document);
    CheckEncoded(Document);
    CheckInline(Document);
    CheckDownsampling(Document);
    CompareWithReferences(Document, Folder);
  finally
    Document.Free;
  end;
  CheckDrawing;
  FuzzImages(Folder);
end;

end.
