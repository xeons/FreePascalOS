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
  JPEG 2000 (ITU-T T.800 | ISO/IEC 15444-1) image decoding for PDF's
  JPXDecode filter: a JP2 file or a bare codestream in, 8-bit
  interleaved samples out. The work is spread over the Pdf.Jpx.* units:
  Boxes (the JP2 file format), Codestream and Parameters (markers),
  Geometry (tiles cut into precincts and code-blocks), Progression and
  Packets (tier 2), CodeBlocks (tier 1), Wavelet, Tiles (one tile from
  packets to samples) and Components (palette, channels, colour).
  Written from the standard.
}
unit Pdf.Jpx;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils;

type
  TJpxColorSpace = (JpxColorUnknown, JpxColorGray, JpxColorRgb, JpxColorYcc, JpxColorCmyk);
  TJpxImage = record
    Width: LongInt;
    Height: LongInt;
    { Components after any palette (pclr) is applied. }
    ComponentCount: LongInt;
    ColorSpace: TJpxColorSpace;
    { The last component is opacity (a cdef box says so). }
    HasAlpha: Boolean;
    { Width * Height * ComponentCount bytes, interleaved, 8 bits each
      (scaled from the component precision, signed components shifted to
      unsigned), every component brought up to the full image size. }
    Samples: TBytes;
  end;

{ Decodes a JP2 file or a raw codestream (J2K). False if it cannot be read
  at all; a truncated or partly broken stream keeps what was decoded. }
function DecodeJpx(const Data: TBytes; out Image: TJpxImage): Boolean;

implementation

uses
  Math, Pdf.Jpx.Types, Pdf.Jpx.Boxes, Pdf.Jpx.Codestream, Pdf.Jpx.Tiles, Pdf.Jpx.Components;

function DecodeImage(const Data: TBytes; out Image: TJpxImage): Boolean;
var
  Info: TJpxFileInfo;
  Codestream: TJpxCodestream;
  Planes: TJpxPlanes;
  Output: TJpxOutput;
  TileIndex: LongInt;
  TransformApplied: Boolean;
begin
  Result := False;
  if not ReadJpxFile(Data, Info) then
    Exit;
  if (Info.CodestreamLength < 2) or (Info.CodestreamOffset + Info.CodestreamLength > Length(Data)) then
    Exit;
  if not ReadCodestream(@Data[Info.CodestreamOffset], Info.CodestreamLength, Codestream) then
    Exit;
  if Codestream.TilePartCount = 0 then
    Exit;
  CreatePlanes(Codestream, Planes);
  TransformApplied := False;
  for TileIndex := 0 to High(Codestream.Tiles) do
    try
      if DecodeTile(Codestream, TileIndex, Planes) then
        TransformApplied := True;
    except
      { A broken tile stays blank; the others still decode. }
      on EJpxError do
        ;
    end;
  BuildOutput(Codestream, Planes, Info, TransformApplied, Output);
  Image.Width := Output.Width;
  Image.Height := Output.Height;
  Image.ComponentCount := Output.ComponentCount;
  case Output.ColourSpace of
    JpxOutputGray: Image.ColorSpace := JpxColorGray;
    JpxOutputRgb: Image.ColorSpace := JpxColorRgb;
    JpxOutputYcc: Image.ColorSpace := JpxColorYcc;
    JpxOutputCmyk: Image.ColorSpace := JpxColorCmyk;
  else
    Image.ColorSpace := JpxColorUnknown;
  end;
  Image.HasAlpha := Output.HasAlpha;
  Image.Samples := Output.Samples;
  Result := True;
end;

function DecodeJpx(const Data: TBytes; out Image: TJpxImage): Boolean;
var
  SavedMask: TFPUExceptionMask;
begin
  Image := Default(TJpxImage);
  { Hostile coefficients may overflow the 9/7 filter; such values are
    clamped later rather than trapped. }
  SavedMask := GetExceptionMask;
  SetExceptionMask([exInvalidOp, exDenormalized, exZeroDivide, exOverflow, exUnderflow, exPrecision]);
  try
    try
      Result := DecodeImage(Data, Image);
    except
      Result := False;
    end;
  finally
    SetExceptionMask(SavedMask);
  end;
  if not Result then
    Image := Default(TJpxImage);
end;

end.
