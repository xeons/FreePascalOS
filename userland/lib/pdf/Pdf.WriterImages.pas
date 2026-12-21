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
  Images in a written PDF: a libdrawing surface ($AARRGGBB, not
  premultiplied) becomes an image XObject of 8-bit DeviceRGB samples,
  deflated, with a DeviceGray soft mask (SMask) of its alpha when any
  pixel is not opaque. The same pixels added again give the image
  already written (the store compares sizes and two 64-bit hashes of
  the pixels), so an image drawn on every page is in the file once.
}
unit Pdf.WriterImages;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  SysUtils,
  Drawing.Surfaces,
  Pdf.WriterFile;

type
  TPdfImage = class
  public
    ObjectNumber: LongInt;
    Width: LongInt;
    Height: LongInt;
    HasAlpha: Boolean;
  end;

  TPdfImageStore = class
  private
    FImages: array of TPdfImage;
    FKeys: array of record
      Width, Height: LongInt;
      First, Second: QWord;
    end;
    FCount: LongInt;
  public
    destructor Destroy; override;
    { The image of Surface's pixels (written now, or found already
      written); nil for an empty surface. Interpolate asks viewers to
      smooth it when it is scaled up. }
    function Add(Builder: TPdfFileBuilder; constref Surface: TSurface; Interpolate: Boolean = True): TPdfImage;
    property Count: LongInt read FCount;
  end;

implementation

destructor TPdfImageStore.Destroy;
var
  Index: LongInt;
begin
  for Index := 0 to FCount - 1 do
    FImages[Index].Free;
  inherited Destroy;
end;

{$push}{$Q-}{$R-} { the hash multiplies modulo 2^64 }
procedure HashPixels(constref Surface: TSurface; out First, Second: QWord);
var
  X, Y: LongInt;
  Pixel: LongWord;
  Row: PLongWord;
begin
  {$push}{$q-}{$r-}
  First := QWord(14695981039346656037);
  Second := QWord(Surface.Width) * 31 + QWord(Surface.Height);
  for Y := 0 to Surface.Height - 1 do
  begin
    Row := Surface.Pixels + PtrInt(Y) * Surface.Stride;
    for X := 0 to Surface.Width - 1 do
    begin
      Pixel := Row[X];
      First := (First xor Pixel) * QWord(1099511628211);
      Second := (Second + Pixel) * QWord($9E3779B97F4A7C15);
      Second := Second xor (Second shr 29);
    end;
  end;
  {$pop}
end;
{$pop}

function TPdfImageStore.Add(Builder: TPdfFileBuilder; constref Surface: TSurface; Interpolate: Boolean): TPdfImage;
var
  First, Second: QWord;
  Index, X, Y: LongInt;
  Samples, Mask: RawByteString;
  Row: PLongWord;
  Pixel: LongWord;
  Opaque: Boolean;
  Entries, Smoothing: string;
  MaskObject: LongInt;
begin
  Result := nil;
  if (Surface.Width <= 0) or (Surface.Height <= 0) or (Surface.Pixels = nil) then
    Exit;
  HashPixels(Surface, First, Second);
  for Index := 0 to FCount - 1 do
    if (FKeys[Index].Width = Surface.Width) and (FKeys[Index].Height = Surface.Height) and
       (FKeys[Index].First = First) and (FKeys[Index].Second = Second) then
      Exit(FImages[Index]);

  Samples := '';
  Mask := '';
  SetLength(Samples, Surface.Width * Surface.Height * 3);
  SetLength(Mask, Surface.Width * Surface.Height);
  Opaque := True;
  for Y := 0 to Surface.Height - 1 do
  begin
    Row := Surface.Pixels + PtrInt(Y) * Surface.Stride;
    for X := 0 to Surface.Width - 1 do
    begin
      Pixel := Row[X];
      Index := Y * Surface.Width + X;
      Samples[Index * 3 + 1] := Chr((Pixel shr 16) and $FF);
      Samples[Index * 3 + 2] := Chr((Pixel shr 8) and $FF);
      Samples[Index * 3 + 3] := Chr(Pixel and $FF);
      Mask[Index + 1] := Chr(Pixel shr 24);
      if (Pixel shr 24) <> $FF then
        Opaque := False;
    end;
  end;
  if Interpolate then
    Smoothing := ' /Interpolate true'
  else
    Smoothing := '';
  Entries := '/Type /XObject /Subtype /Image /Width ' + IntToStr(Surface.Width) + ' /Height ' +
    IntToStr(Surface.Height) + ' /BitsPerComponent 8' + Smoothing;
  Result := TPdfImage.Create;
  Result.Width := Surface.Width;
  Result.Height := Surface.Height;
  Result.HasAlpha := not Opaque;
  if Opaque then
    Result.ObjectNumber := Builder.AddStream(Entries + ' /ColorSpace /DeviceRGB', Samples)
  else
  begin
    MaskObject := Builder.AddStream(Entries + ' /ColorSpace /DeviceGray', Mask);
    Result.ObjectNumber := Builder.AddStream(Entries + ' /ColorSpace /DeviceRGB /SMask ' + PdfReference(MaskObject),
      Samples);
  end;

  if FCount >= Length(FImages) then
  begin
    SetLength(FImages, FCount * 2 + 8);
    SetLength(FKeys, FCount * 2 + 8);
  end;
  FImages[FCount] := Result;
  FKeys[FCount].Width := Surface.Width;
  FKeys[FCount].Height := Surface.Height;
  FKeys[FCount].First := First;
  FKeys[FCount].Second := Second;
  Inc(FCount);
end;

end.
