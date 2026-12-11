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
  Image XObjects and inline images (ISO 32000-1, 8.9): from a stream (or
  an inline image's dictionary and bytes) to a TPdfImage, and drawing
  one.

  The data goes through its filters; DCT data is then decoded by
  libimage into raw samples (grey, RGB, or CMYK, after the colour
  transform the Adobe segment or /ColorTransform asks for). CMYK samples
  are taken as stored even when an Adobe segment marks them inverted:
  writers put /Decode [1 0 1 0 1 0 1 0] on such images, as Acrobat and
  poppler expect. JPX
  data by Pdf.Jpx (its opacity channel used when /SMaskInData says so).
  CCITT and JBIG2 data come out of the filters as 1-bit samples. The
  samples are then coloured (Pdf.ImageSamples) through the Decode array
  and the colour space, with a colour key /Mask as alpha, averaged down
  by an integer factor when the image has more pixels than asked for.
  A /SMask (a soft mask image, with /Matte undone) or a stencil /Mask
  stream is decoded on its own, resampled to the image's size and
  applied as alpha. Missing data is taken as zero samples.
}
unit Pdf.Images;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  SysUtils,
  Pdf.Objects,
  Pdf.Document,
  Pdf.ColorSpaces,
  Pdf.Geometry,
  Pdf.Raster,
  Pdf.ImageModel;

const
  DefaultMaximumImagePixels = 16777216;
  MaximumImageSide = 1 shl 16;

type
  TPdfImage = Pdf.ImageModel.TPdfImage;

{ Decodes an image XObject stream; nil if it cannot be read. Lookup finds
  named colour spaces. An image of more than MaximumPixels pixels is
  averaged down by an integer factor while it is decoded. }
function LoadImage(Document: TPdfDocument; Stream: TPdfObject; Lookup: TColorSpaceLookup;
  MaximumPixels: Int64 = DefaultMaximumImagePixels): TPdfImage;
{ An inline image: Dictionary holds the BI ... ID entries (abbreviated or
  not), Data the bytes between ID and EI. }
function LoadInlineImage(Document: TPdfDocument; Dictionary: TPdfObject; const Data: TBytes;
  Lookup: TColorSpaceLookup): TPdfImage;
{ Draws Image so that the unit square maps through ImageToDevice (device
  pixels, y down). StencilColor: the premultiplied fill colour a stencil
  image paints (ignored for others). }
procedure DrawImage(const Target: TPaintTarget; Image: TPdfImage; const ImageToDevice: TPdfMatrix;
  StencilColor: LongWord);

implementation

uses
  Math,
  Pdf.Filters,
  Pdf.Jpx,
  Pdf.ImageSamples,
  Pdf.ImageDrawing,
  Image.Jpeg.Decoder;

type
  TImageSource = record
    Document: TPdfDocument;
    Dictionary: TPdfObject;
    IsInline: Boolean;
    InlineData: TBytes;
    Lookup: TColorSpaceLookup;
    MaximumPixels: Int64;
    { Whether /SMask and /Mask streams are read (not for the masks themselves). }
    AllowMaskStreams: Boolean;
  end;

  { Samples as they come out of the filters and image decoders. }
  TDecodedSamples = record
    Format: TSampleFormat;
    Data: TBytes;
    { An opacity a pixel from JPX data (nil: none). }
    Alpha: TBytes;
    AlphaPremultiplied: Boolean;
    ImageFilter: TImageFilter;
  end;

function Entry(const Source: TImageSource; const Key, Abbreviation: string): TPdfObject;
begin
  Result := Source.Document.Resolve(Source.Dictionary.Find(Key));
  if (Result = nil) and Source.IsInline then
    Result := Source.Document.Resolve(Source.Dictionary.Find(Abbreviation));
end;

function IntegerEntry(const Source: TImageSource; const Key, Abbreviation: string; Default: Int64): Int64;
var
  Value: TPdfObject;
begin
  Value := Entry(Source, Key, Abbreviation);
  if (Value <> nil) and (Value.Kind = PdfNumber) and (Abs(Value.NumberValue) < 1e9) then
    Result := Value.IntegerValue
  else
    Result := Default;
end;

function BooleanEntry(const Source: TImageSource; const Key, Abbreviation: string): Boolean;
var
  Value: TPdfObject;
begin
  Value := Entry(Source, Key, Abbreviation);
  Result := (Value <> nil) and (Value.Kind = PdfBoolean) and Value.BooleanValue;
end;

function FilteredData(const Source: TImageSource; Height: LongInt): TFilterResult;
begin
  if Source.IsInline then
    Result := DecodeFilters(Source.InlineData, Source.Dictionary, Source.Document.FilterContext(Height))
  else
    Result := Source.Document.DecodeStream(Source.Dictionary, Height);
end;

{ DCT data through libimage: 8-bit grey, RGB or CMYK inks. }
function DecodeDctSamples(const Source: TImageSource; const Filtered: TFilterResult;
  var Samples: TDecodedSamples): Boolean;
var
  Transform: TJpegColorTransform;
  Jpeg: TJpegSamples;
begin
  Result := False;
  case Source.Document.GetInteger(Filtered.ImageParameters, 'ColorTransform', -1) of
    0: Transform := JpegTransformNone;
    1: Transform := JpegTransformYCbCr;
  else
    Transform := JpegTransformAutomatic;
  end;
  try
    Jpeg := DecodeJpegSamples(Filtered.Data, Transform);
  except
    on Exception do
      Exit;
  end;
  Samples.Format.Width := Jpeg.Width;
  Samples.Format.Height := Jpeg.Height;
  Samples.Format.ComponentCount := Jpeg.ComponentCount;
  Samples.Format.BitsPerComponent := 8;
  Samples.Data := Jpeg.Samples;
  Result := True;
end;

{ Takes the last of Count interleaved components out into its own plane. }
procedure SplitOpacity(var Samples: TDecodedSamples; Count: LongInt);
var
  Colors: TBytes;
  Pixel, PixelCount: SizeInt;
  Component: LongInt;
begin
  PixelCount := SizeInt(Samples.Format.Width) * Samples.Format.Height;
  Colors := nil;
  SetLength(Colors, PixelCount * (Count - 1));
  SetLength(Samples.Alpha, PixelCount);
  for Pixel := 0 to PixelCount - 1 do
  begin
    for Component := 0 to Count - 2 do
      Colors[Pixel * (Count - 1) + Component] := Samples.Data[Pixel * Count + Component];
    Samples.Alpha[Pixel] := Samples.Data[Pixel * Count + Count - 1];
  end;
  Samples.Data := Colors;
end;

{ JPX data through Pdf.Jpx: 8-bit samples, the opacity channel kept
  when /SMaskInData asks for it. }
function DecodeJpxSamples(const Source: TImageSource; const Filtered: TFilterResult; UseOpacity: Boolean;
  var Samples: TDecodedSamples): Boolean;
var
  Jpx: TJpxImage;
  Count: LongInt;
  InData: Int64;
begin
  Result := False;
  try
    if not DecodeJpx(Filtered.Data, Jpx) then
      Exit;
  except
    on Exception do
      Exit;
  end;
  Count := Jpx.ComponentCount;
  if (Count < 1) or (Jpx.Width < 1) or (Jpx.Height < 1) or
    (Length(Jpx.Samples) < Int64(Jpx.Width) * Jpx.Height * Count) then
    Exit;
  Samples.Format.Width := Jpx.Width;
  Samples.Format.Height := Jpx.Height;
  Samples.Format.BitsPerComponent := 8;
  Samples.Data := Jpx.Samples;
  if Jpx.HasAlpha and (Count > 1) then
  begin
    InData := IntegerEntry(Source, 'SMaskInData', 'SMaskInData', 0);
    SplitOpacity(Samples, Count);
    Dec(Count);
    if UseOpacity and (InData <> 0) then
      Samples.AlphaPremultiplied := InData = 2
    else
      Samples.Alpha := nil;
  end;
  Samples.Format.ComponentCount := Count;
  case Jpx.ColorSpace of
    JpxColorGray: Samples.Format.Space := DeviceGraySpace;
    JpxColorRgb, JpxColorYcc: Samples.Format.Space := DeviceRgbSpace;
    JpxColorCmyk: Samples.Format.Space := DeviceCmykSpace;
  else
    Samples.Format.Space := nil;
  end;
  if (Samples.Format.Space <> nil) and (Samples.Format.Space.ComponentCount <> Count) then
    Samples.Format.Space := nil;
  Result := True;
end;

{ The data's samples and their layout, before colour. }
function ReadSamples(const Source: TImageSource; Width, Height: LongInt; IsStencil, UseOpacity: Boolean;
  out Samples: TDecodedSamples): Boolean;
var
  Filtered: TFilterResult;
  Bits: Int64;
begin
  Result := False;
  Samples := Default(TDecodedSamples);
  Filtered := FilteredData(Source, Height);
  { An unknown filter, or one that failed, leaves bytes that are not samples. }
  if not Filtered.Complete then
    Exit;
  Samples.ImageFilter := Filtered.ImageFilter;
  case Filtered.ImageFilter of
    ImageFilterDct:
      Result := DecodeDctSamples(Source, Filtered, Samples);
    ImageFilterJpx:
      Result := DecodeJpxSamples(Source, Filtered, UseOpacity, Samples);
  else
    begin
      if IsStencil then
        Bits := IntegerEntry(Source, 'BitsPerComponent', 'BPC', 1)
      else
        Bits := IntegerEntry(Source, 'BitsPerComponent', 'BPC', 8);
      if (Bits <> 1) and (Bits <> 2) and (Bits <> 4) and (Bits <> 8) and (Bits <> 16) then
        Exit;
      Samples.Format.Width := Width;
      Samples.Format.Height := Height;
      Samples.Format.BitsPerComponent := Bits;
      Samples.Format.ComponentCount := 1;
      Samples.Data := Filtered.Data;
      Result := True;
    end;
  end;
  if Result and ((Samples.Format.Width < 1) or (Samples.Format.Height < 1) or
    (Samples.Format.Width > MaximumImageSide) or (Samples.Format.Height > MaximumImageSide)) then
    Result := False;
end;

function DeviceSpaceForCount(Count: LongInt): TPdfColorSpace;
begin
  case Count of
    1: Result := DeviceGraySpace;
    3: Result := DeviceRgbSpace;
    4: Result := DeviceCmykSpace;
  else
    Result := nil;
  end;
end;

{ The colour space: the dictionary's, or what the decoder said. For
  DCT and JPX data the decoded components decide how many there are;
  otherwise the space does. }
function ChooseColorSpace(const Source: TImageSource; var Samples: TDecodedSamples): Boolean;
var
  Description: TPdfObject;
  Space: TPdfColorSpace;
  Encoded: Boolean;
begin
  Result := False;
  Encoded := Samples.ImageFilter <> ImageFilterNone;
  Description := Entry(Source, 'ColorSpace', 'CS');
  Space := nil;
  if Description <> nil then
    Space := LoadColorSpace(Source.Document, Description, Source.Lookup);
  if (Space <> nil) and (Space.Family = FamilyPattern) then
    FreeColorSpace(Space);
  if Encoded then
  begin
    if (Space <> nil) and (Space.ComponentCount <> Samples.Format.ComponentCount) then
      FreeColorSpace(Space);
    if Space = nil then
      Space := Samples.Format.Space;
    if Space = nil then
      Space := DeviceSpaceForCount(Samples.Format.ComponentCount);
  end
  else
  begin
    if (Space = nil) and (Description = nil) then
      Space := DeviceGraySpace;
    if Space <> nil then
      Samples.Format.ComponentCount := Space.ComponentCount;
  end;
  if (Space = nil) or (Samples.Format.ComponentCount < 1) or
    (Samples.Format.ComponentCount > MaximumComponents) then
  begin
    FreeColorSpace(Space);
    Exit;
  end;
  Samples.Format.Space := Space;
  Result := True;
end;

procedure ReadDecodeArray(const Source: TImageSource; var Format: TSampleFormat);
var
  Decode: TPdfObject;
  Component: LongInt;
begin
  for Component := 0 to Format.ComponentCount - 1 do
    if Format.IsStencil then
    begin
      Format.DecodeLow[Component] := 0;
      Format.DecodeHigh[Component] := 1;
    end
    else
      Format.Space.DefaultDecode(Component, Format.BitsPerComponent, Format.DecodeLow[Component],
        Format.DecodeHigh[Component]);
  Decode := Entry(Source, 'Decode', 'D');
  if (Decode = nil) or (Decode.Kind <> PdfArray) then
    Exit;
  if Format.IsStencil then
  begin
    if Decode.Count >= 2 then
    begin
      Format.DecodeLow[0] := Source.Document.ArrayNumber(Decode, 0, 0);
      Format.DecodeHigh[0] := Source.Document.ArrayNumber(Decode, 1, 1);
    end;
    Exit;
  end;
  if Decode.Count < 2 * Format.ComponentCount then
    Exit;
  for Component := 0 to Format.ComponentCount - 1 do
  begin
    Format.DecodeLow[Component] := Source.Document.ArrayNumber(Decode, 2 * Component, Format.DecodeLow[Component]);
    Format.DecodeHigh[Component] := Source.Document.ArrayNumber(Decode, 2 * Component + 1,
      Format.DecodeHigh[Component]);
  end;
end;

{ A /Mask array: ranges of raw sample values not painted. }
procedure ReadColorKey(const Source: TImageSource; var Format: TSampleFormat);
var
  Mask: TPdfObject;
  Component: LongInt;
  Highest, Low, High: Double;
begin
  Mask := Entry(Source, 'Mask', 'Mask');
  if (Mask = nil) or (Mask.Kind <> PdfArray) or (Mask.Count < 2 * Format.ComponentCount) then
    Exit;
  Highest := (1 shl Format.BitsPerComponent) - 1;
  for Component := 0 to Format.ComponentCount - 1 do
  begin
    Low := Max(0, Source.Document.ArrayNumber(Mask, 2 * Component, 0));
    High := Min(Highest, Source.Document.ArrayNumber(Mask, 2 * Component + 1, -1));
    if not (Low <= High) then
      Exit;
    Format.KeyLow[Component] := Ceil(Low);
    Format.KeyHigh[Component] := Floor(High);
  end;
  Format.HasColorKey := True;
end;

{ Colours every row, averaging down to fit MaximumPixels. }
function ColorSamples(const Samples: TDecodedSamples; MaximumPixels: Int64): TPdfImage;
var
  Colorizer: TSampleColorizer;
  Downsampler: TPixelDownsampler;
  Values: array of LongWord;
  Row: array of LongWord;
  Y: LongInt;
  Alpha: PByte;
begin
  Values := nil;
  Row := nil;
  SetLength(Values, SizeInt(Samples.Format.Width) * Samples.Format.ComponentCount);
  SetLength(Row, Samples.Format.Width);
  Colorizer := TSampleColorizer.Create(Samples.Format);
  Downsampler := TPixelDownsampler.Create(Samples.Format.Width, Samples.Format.Height,
    DownsampleFactor(Samples.Format.Width, Samples.Format.Height, MaximumPixels));
  try
    for Y := 0 to Samples.Format.Height - 1 do
    begin
      UnpackSampleRow(Samples.Data, Samples.Format, Y, @Values[0]);
      Alpha := nil;
      if Samples.Alpha <> nil then
        Alpha := @Samples.Alpha[SizeInt(Y) * Samples.Format.Width];
      Colorizer.ColorRow(@Values[0], Alpha, Samples.AlphaPremultiplied, @Row[0]);
      Downsampler.AddRow(@Row[0]);
    end;
    Downsampler.Finish;
    Result := TPdfImage.Create(0, 0);
    Result.Width := Downsampler.OutputWidth;
    Result.Height := Downsampler.OutputHeight;
    Result.Pixels := Downsampler.Pixels;
  finally
    Downsampler.Free;
    Colorizer.Free;
  end;
end;

function LoadImageFrom(const Source: TImageSource): TPdfImage; forward;

{ The alpha a mask image gives, at the size of Target: a soft mask's
  grey, or where a stencil paints. }
function MaskAlpha(const Source: TImageSource; MaskStream: TPdfObject; WantStencil: Boolean;
  Target: TPdfImage): TBytes;
var
  MaskSource: TImageSource;
  Mask: TPdfImage;
  Alpha: TBytes;
  Index: SizeInt;
begin
  Result := nil;
  MaskSource := Source;
  MaskSource.Dictionary := MaskStream;
  MaskSource.IsInline := False;
  MaskSource.InlineData := nil;
  MaskSource.AllowMaskStreams := False;
  Mask := LoadImageFrom(MaskSource);
  if Mask = nil then
    Exit;
  try
    if WantStencil and not Mask.IsStencil then
      Exit;
    Alpha := nil;
    SetLength(Alpha, Length(Mask.Pixels));
    for Index := 0 to High(Alpha) do
      if Mask.IsStencil then
        Alpha[Index] := Mask.Pixels[Index] shr 24
      else
        Alpha[Index] := Mask.Pixels[Index] and $FF;
    Result := ResampleAlpha(Alpha, Mask.Width, Mask.Height, Target.Width, Target.Height);
  finally
    Mask.Free;
  end;
end;

function ClampedByte(Value: Double): LongWord; inline;
begin
  if not (Value > 0) then
    Result := 0
  else if Value >= 255 then
    Result := 255
  else
    Result := Round(Value);
end;

{ Undoes /Matte for one channel: the stored value was premultiplied
  against the matte colour, c' = m + a (c - m). }
function Unmatted(Stored, Matte, Opacity: LongWord): LongWord; inline;
begin
  Result := ClampedByte(Matte + (Double(Stored) - Matte) * 255 / Opacity);
end;

{ Multiplies every pixel by its alpha, undoing a matte first if HasMatte. }
procedure ApplyAlpha(Image: TPdfImage; const Alpha: TBytes; HasMatte: Boolean; Matte: LongWord);
var
  Index: SizeInt;
  Color, Opacity, Red, Green, Blue: LongWord;
begin
  for Index := 0 to High(Image.Pixels) do
  begin
    Opacity := Alpha[Index];
    Color := Image.Pixels[Index];
    if Opacity = 255 then
      Continue;
    if Opacity = 0 then
    begin
      Image.Pixels[Index] := 0;
      Continue;
    end;
    if HasMatte and (Color shr 24 = 255) then
      Color := $FF000000 or (Unmatted((Color shr 16) and $FF, (Matte shr 16) and $FF, Opacity) shl 16) or
        (Unmatted((Color shr 8) and $FF, (Matte shr 8) and $FF, Opacity) shl 8) or
        Unmatted(Color and $FF, Matte and $FF, Opacity);
    Red := (((Color shr 16) and $FF) * Opacity + 127) div 255;
    Green := (((Color shr 8) and $FF) * Opacity + 127) div 255;
    Blue := ((Color and $FF) * Opacity + 127) div 255;
    Image.Pixels[Index] := ((((Color shr 24) * Opacity + 127) div 255) shl 24) or (Red shl 16) or (Green shl 8) or
      Blue;
  end;
end;

{ The /Matte colour of a soft mask, in the image's colour space, as RGB. }
function ReadMatte(const Source: TImageSource; SoftMask: TPdfObject; Space: TPdfColorSpace;
  out Matte: LongWord): Boolean;
var
  MatteArray: TPdfObject;
  Components: TColorComponents;
  Component: LongInt;
  Color: TRgb;
begin
  Result := False;
  Matte := 0;
  MatteArray := Source.Document.GetArray(SoftMask, 'Matte');
  if (MatteArray = nil) or (Space = nil) or (MatteArray.Count < Space.ComponentCount) then
    Exit;
  FillChar(Components, SizeOf(Components), 0);
  for Component := 0 to Space.ComponentCount - 1 do
    Components[Component] := Source.Document.ArrayNumber(MatteArray, Component, 0);
  Color := Space.ToRgb(Components);
  Matte := (ClampedByte(Color.Red * 255) shl 16) or (ClampedByte(Color.Green * 255) shl 8) or
    ClampedByte(Color.Blue * 255);
  Result := True;
end;

{ /SMask, or else a stencil /Mask stream, applied to Image. }
procedure ApplyMaskStreams(const Source: TImageSource; Image: TPdfImage; Space: TPdfColorSpace);
var
  SoftMask, Mask: TPdfObject;
  Alpha: TBytes;
  Matte: LongWord;
  HasMatte: Boolean;
begin
  SoftMask := Source.Document.Get(Source.Dictionary, 'SMask');
  if (SoftMask <> nil) and (SoftMask.Kind = PdfStream) then
  begin
    Alpha := MaskAlpha(Source, SoftMask, False, Image);
    if Alpha <> nil then
    begin
      HasMatte := ReadMatte(Source, SoftMask, Space, Matte);
      ApplyAlpha(Image, Alpha, HasMatte, Matte);
    end;
    Exit;
  end;
  Mask := Source.Document.Get(Source.Dictionary, 'Mask');
  if (Mask <> nil) and (Mask.Kind = PdfStream) then
  begin
    Alpha := MaskAlpha(Source, Mask, True, Image);
    if Alpha <> nil then
      ApplyAlpha(Image, Alpha, False, 0);
  end;
end;

function HasSoftMaskStream(const Source: TImageSource): Boolean;
var
  SoftMask: TPdfObject;
begin
  SoftMask := nil;
  if Source.AllowMaskStreams and not Source.IsInline then
    SoftMask := Source.Document.Get(Source.Dictionary, 'SMask');
  Result := (SoftMask <> nil) and (SoftMask.Kind = PdfStream);
end;

function LoadImageFrom(const Source: TImageSource): TPdfImage;
var
  Width, Height: Int64;
  Samples: TDecodedSamples;
  IsStencil, SoftMasked: Boolean;
begin
  Result := nil;
  Width := IntegerEntry(Source, 'Width', 'W', 0);
  Height := IntegerEntry(Source, 'Height', 'H', 0);
  if (Width < 1) or (Height < 1) or (Width > MaximumImageSide) or (Height > MaximumImageSide) then
    Exit;
  IsStencil := BooleanEntry(Source, 'ImageMask', 'IM');
  SoftMasked := not IsStencil and HasSoftMaskStream(Source);
  if not ReadSamples(Source, Width, Height, IsStencil, not SoftMasked, Samples) then
    Exit;
  Samples.Format.IsStencil := IsStencil;
  if IsStencil then
  begin
    Samples.Format.Space := nil;
    Samples.Alpha := nil;
  end
  else if not ChooseColorSpace(Source, Samples) then
    Exit;
  try
    ReadDecodeArray(Source, Samples.Format);
    if not IsStencil and not SoftMasked and not Source.IsInline then
      ReadColorKey(Source, Samples.Format);
    Result := ColorSamples(Samples, Source.MaximumPixels);
    try
      Result.IsStencil := IsStencil;
      Result.Interpolate := BooleanEntry(Source, 'Interpolate', 'I');
      if Source.AllowMaskStreams and not Source.IsInline and not IsStencil then
        ApplyMaskStreams(Source, Result, Samples.Format.Space);
    except
      FreeAndNil(Result);
      raise;
    end;
  finally
    FreeColorSpace(Samples.Format.Space);
  end;
end;

function LoadImage(Document: TPdfDocument; Stream: TPdfObject; Lookup: TColorSpaceLookup;
  MaximumPixels: Int64): TPdfImage;
var
  Source: TImageSource;
begin
  Result := nil;
  if Document = nil then
    Exit;
  Stream := Document.Resolve(Stream);
  if (Stream = nil) or (Stream.Kind <> PdfStream) then
    Exit;
  Source := Default(TImageSource);
  Source.Document := Document;
  Source.Dictionary := Stream;
  Source.Lookup := Lookup;
  Source.MaximumPixels := MaximumPixels;
  Source.AllowMaskStreams := True;
  try
    Result := LoadImageFrom(Source);
  except
    on Exception do
    begin
      FreeAndNil(Result);
    end;
  end;
end;

function LoadInlineImage(Document: TPdfDocument; Dictionary: TPdfObject; const Data: TBytes;
  Lookup: TColorSpaceLookup): TPdfImage;
var
  Source: TImageSource;
begin
  Result := nil;
  if (Document = nil) or (Dictionary = nil) or not Dictionary.IsDictionaryLike then
    Exit;
  Source := Default(TImageSource);
  Source.Document := Document;
  Source.Dictionary := Dictionary;
  Source.IsInline := True;
  Source.InlineData := Data;
  Source.Lookup := Lookup;
  Source.MaximumPixels := DefaultMaximumImagePixels;
  try
    Result := LoadImageFrom(Source);
  except
    on Exception do
      FreeAndNil(Result);
  end;
end;

procedure DrawImage(const Target: TPaintTarget; Image: TPdfImage; const ImageToDevice: TPdfMatrix;
  StencilColor: LongWord);
begin
  DrawImageThrough(Target, Image, ImageToDevice, StencilColor);
end;

end.
