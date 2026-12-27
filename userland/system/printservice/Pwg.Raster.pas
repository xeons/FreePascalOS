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
  Raster documents for IPP Everywhere printers: PWG raster (PWG 5102.4:
  the sync word "RaS2", then each page's 1796-byte header and its
  compressed lines) and Apple raster ("URF": "UNIRAST", the page
  count, each page's 32-byte header and lines compressed the same
  way), 8-bit sGray or 24-bit sRGB.

  The compression: each line starts with how many times it repeats
  (0: once); then its pixels in runs: a control byte 0 to 127 says the
  next pixel comes 1 to 128 times, 129 to 255 that 257 - n (2 to 128)
  different pixels follow.
}
unit Pwg.Raster;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Classes;

const
  PwgHeaderBytes = 1796;
  PwgColorSpaceGray = 18;
  PwgColorSpaceRgb = 19;

type
  TRasterPage = record
    Width, Height: LongInt;
    { Dots per inch, both ways. }
    Resolution: LongInt;
    IsColor: Boolean;
    { Width x Height pixels, 1 byte (gray) or 3 (RGB) each, top line
      first; white is 255. }
    Pixels: TBytes;
  end;

  TRasterPages = array of TRasterPage;

  TRasterMedia = record
    { PWG 5101.1 self-describing name: "na_letter_8.5x11in". }
    SizeName: string;
    { Points (1/72 in). }
    WidthPoints, HeightPoints: LongInt;
  end;

function LetterMedia: TRasterMedia;
function A4Media: TRasterMedia;
{ A page's lines compressed (no header). }
function CompressRasterLines(const Page: TRasterPage): TBytes;
function DecompressRasterLines(const Data: TBytes; var Offset: LongInt; Width, Height, BytesPerPixel: LongInt;
  out Pixels: TBytes): Boolean;
function PwgPageHeader(const Page: TRasterPage; const Media: TRasterMedia; PageCount: LongInt): TBytes;
function EncodePwgRaster(const Pages: TRasterPages; const Media: TRasterMedia): TBytes;
function EncodeUrf(const Pages: TRasterPages): TBytes;
{ Reads a PWG raster stream back (the tests'). }
function DecodePwgRaster(const Data: TBytes; out Pages: TRasterPages): Boolean;
{ A blank page of the media's size at Resolution. }
function BlankPage(const Media: TRasterMedia; Resolution: LongInt; IsColor: Boolean): TRasterPage;

implementation

function LetterMedia: TRasterMedia;
begin
  Result.SizeName := 'na_letter_8.5x11in';
  Result.WidthPoints := 612;
  Result.HeightPoints := 792;
end;

function A4Media: TRasterMedia;
begin
  Result.SizeName := 'iso_a4_210x297mm';
  Result.WidthPoints := 595;
  Result.HeightPoints := 842;
end;

function BlankPage(const Media: TRasterMedia; Resolution: LongInt; IsColor: Boolean): TRasterPage;
var
  Bytes: Int64;
begin
  Result := Default(TRasterPage);
  Result.Resolution := Resolution;
  Result.IsColor := IsColor;
  Result.Width := Media.WidthPoints * Resolution div 72;
  Result.Height := Media.HeightPoints * Resolution div 72;
  Bytes := Int64(Result.Width) * Result.Height;
  if IsColor then
    Bytes := Bytes * 3;
  SetLength(Result.Pixels, Bytes);
  if Bytes > 0 then
    FillChar(Result.Pixels[0], Bytes, 255);
end;

function PixelBytes(const Page: TRasterPage): LongInt;
begin
  if Page.IsColor then
    Result := 3
  else
    Result := 1;
end;

function SamePixel(const Pixels: TBytes; First, Second, Bytes: LongInt): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to Bytes - 1 do
    if Pixels[First + Index] <> Pixels[Second + Index] then
      Exit(False);
  Result := True;
end;

function SameLine(const Pixels: TBytes; First, Second, LineBytes: LongInt): Boolean;
begin
  Result := CompareMem(@Pixels[First], @Pixels[Second], LineBytes);
end;

function CompressRasterLines(const Page: TRasterPage): TBytes;
var
  Stream: TBytesStream;
  Bytes, LineBytes, Line, Repeats, X, Run, Start: LongInt;
  LineStart: Int64;
begin
  Result := nil;
  Bytes := PixelBytes(Page);
  LineBytes := Page.Width * Bytes;
  Stream := TBytesStream.Create(nil);
  try
    Line := 0;
    while Line < Page.Height do
    begin
      LineStart := Int64(Line) * LineBytes;
      Repeats := 0;
      while (Line + Repeats + 1 < Page.Height) and (Repeats < 255) and
            SameLine(Page.Pixels, LineStart, LineStart + Int64(Repeats + 1) * LineBytes, LineBytes) do
        Inc(Repeats);
      Stream.WriteByte(Repeats);
      X := 0;
      while X < Page.Width do
      begin
        { A run of the same pixel... }
        Run := 1;
        while (X + Run < Page.Width) and (Run < 128) and
              SamePixel(Page.Pixels, LineStart + X * Bytes, LineStart + (X + Run) * Bytes, Bytes) do
          Inc(Run);
        if (Run > 1) or (X + 1 = Page.Width) then
        begin
          Stream.WriteByte(Run - 1);
          Stream.WriteBuffer(Page.Pixels[LineStart + X * Bytes], Bytes);
          Inc(X, Run);
          Continue;
        end;
        { ...or pixels that differ from the next, up to where two
          the same start. }
        Start := X;
        Run := 1;
        while (Start + Run < Page.Width) and (Run < 128) and
              ((Start + Run + 1 >= Page.Width) or
               not SamePixel(Page.Pixels, LineStart + (Start + Run) * Bytes, LineStart + (Start + Run + 1) * Bytes,
                 Bytes)) do
          Inc(Run);
        if Run = 1 then
          Stream.WriteByte(0)
        else
          Stream.WriteByte(257 - Run);
        Stream.WriteBuffer(Page.Pixels[LineStart + Start * Bytes], Run * Bytes);
        Inc(X, Run);
      end;
      Inc(Line, Repeats + 1);
    end;
    Result := Copy(Stream.Bytes, 0, Stream.Size);
  finally
    Stream.Free;
  end;
end;

function DecompressRasterLines(const Data: TBytes; var Offset: LongInt; Width, Height, BytesPerPixel: LongInt;
  out Pixels: TBytes): Boolean;
var
  LineBytes, Line, Repeats, X, Count, Control, Copies: LongInt;
  LineStart: Int64;
begin
  Pixels := nil;
  LineBytes := Width * BytesPerPixel;
  SetLength(Pixels, Int64(LineBytes) * Height);
  Line := 0;
  Result := False;
  while Line < Height do
  begin
    if Offset >= Length(Data) then
      Exit;
    Repeats := Data[Offset];
    Inc(Offset);
    LineStart := Int64(Line) * LineBytes;
    X := 0;
    while X < Width do
    begin
      if Offset >= Length(Data) then
        Exit;
      Control := Data[Offset];
      Inc(Offset);
      if Control <= 127 then
      begin
        Count := Control + 1;
        if (X + Count > Width) or (Offset + BytesPerPixel > Length(Data)) then
          Exit;
        for Copies := 0 to Count - 1 do
          Move(Data[Offset], Pixels[LineStart + (X + Copies) * BytesPerPixel], BytesPerPixel);
        Inc(Offset, BytesPerPixel);
      end
      else
      begin
        Count := 257 - Control;
        if (X + Count > Width) or (Offset + Count * BytesPerPixel > Length(Data)) then
          Exit;
        Move(Data[Offset], Pixels[LineStart + X * BytesPerPixel], Count * BytesPerPixel);
        Inc(Offset, Count * BytesPerPixel);
      end;
      Inc(X, Count);
    end;
    for Copies := 1 to Repeats do
      if Line + Copies < Height then
        Move(Pixels[LineStart], Pixels[LineStart + Int64(Copies) * LineBytes], LineBytes);
    Inc(Line, Repeats + 1);
  end;
  Result := True;
end;

procedure PutWord32(var Header: TBytes; Offset: LongInt; Value: LongWord);
begin
  Header[Offset] := Byte(Value shr 24);
  Header[Offset + 1] := Byte(Value shr 16);
  Header[Offset + 2] := Byte(Value shr 8);
  Header[Offset + 3] := Byte(Value);
end;

function GetWord32(const Data: TBytes; Offset: LongInt): LongWord;
begin
  Result := (LongWord(Data[Offset]) shl 24) or (LongWord(Data[Offset + 1]) shl 16) or
    (LongWord(Data[Offset + 2]) shl 8) or LongWord(Data[Offset + 3]);
end;

procedure PutText(var Header: TBytes; Offset: LongInt; const Text: string);
begin
  if Text <> '' then
    Move(Text[1], Header[Offset], Length(Text));
end;

function PwgPageHeader(const Page: TRasterPage; const Media: TRasterMedia; PageCount: LongInt): TBytes;
var
  Bytes: LongInt;
begin
  Result := nil;
  SetLength(Result, PwgHeaderBytes);
  FillChar(Result[0], PwgHeaderBytes, 0);
  Bytes := PixelBytes(Page);
  { MediaColor, MediaType, PrintContentOptimize: empty (the default). }
  PutWord32(Result, 276, Page.Resolution);
  PutWord32(Result, 280, Page.Resolution);
  PutWord32(Result, 340, 1);
  PutWord32(Result, 352, Media.WidthPoints);
  PutWord32(Result, 356, Media.HeightPoints);
  PutWord32(Result, 372, Page.Width);
  PutWord32(Result, 376, Page.Height);
  PutWord32(Result, 384, 8);
  PutWord32(Result, 388, 8 * Bytes);
  PutWord32(Result, 392, Page.Width * Bytes);
  if Page.IsColor then
  begin
    PutWord32(Result, 400, PwgColorSpaceRgb);
    PutWord32(Result, 420, 3);
  end
  else
  begin
    PutWord32(Result, 400, PwgColorSpaceGray);
    PutWord32(Result, 420, 1);
  end;
  { TotalPageCount, CrossFeedTransform, FeedTransform, AlternatePrimary. }
  PutWord32(Result, 452, PageCount);
  PutWord32(Result, 456, 1);
  PutWord32(Result, 460, 1);
  PutWord32(Result, 480, $FFFFFF);
  PutText(Result, 1732, Media.SizeName);
end;

function EncodePwgRaster(const Pages: TRasterPages; const Media: TRasterMedia): TBytes;
var
  Stream: TBytesStream;
  Index: LongInt;
  Piece: TBytes;
begin
  Result := nil;
  Stream := TBytesStream.Create(nil);
  try
    Stream.WriteBuffer(PChar('RaS2')^, 4);
    for Index := 0 to High(Pages) do
    begin
      Piece := PwgPageHeader(Pages[Index], Media, Length(Pages));
      Stream.WriteBuffer(Piece[0], Length(Piece));
      Piece := CompressRasterLines(Pages[Index]);
      if Length(Piece) > 0 then
        Stream.WriteBuffer(Piece[0], Length(Piece));
    end;
    Result := Copy(Stream.Bytes, 0, Stream.Size);
  finally
    Stream.Free;
  end;
end;

function EncodeUrf(const Pages: TRasterPages): TBytes;
var
  Stream: TBytesStream;
  Index: LongInt;
  Header, Piece: TBytes;
begin
  Result := nil;
  Stream := TBytesStream.Create(nil);
  try
    Stream.WriteBuffer(PChar('UNIRAST')^, 8);
    Header := nil;
    SetLength(Header, 4);
    PutWord32(Header, 0, Length(Pages));
    Stream.WriteBuffer(Header[0], 4);
    for Index := 0 to High(Pages) do
    begin
      SetLength(Header, 32);
      FillChar(Header[0], 32, 0);
      Header[0] := 8 * PixelBytes(Pages[Index]);
      { 0 sGray, 1 sRGB; 1: one-sided; 4: normal quality. }
      Header[1] := Ord(Pages[Index].IsColor);
      Header[2] := 1;
      Header[3] := 4;
      PutWord32(Header, 12, Pages[Index].Width);
      PutWord32(Header, 16, Pages[Index].Height);
      PutWord32(Header, 20, Pages[Index].Resolution);
      Stream.WriteBuffer(Header[0], 32);
      Piece := CompressRasterLines(Pages[Index]);
      if Length(Piece) > 0 then
        Stream.WriteBuffer(Piece[0], Length(Piece));
    end;
    Result := Copy(Stream.Bytes, 0, Stream.Size);
  finally
    Stream.Free;
  end;
end;

function DecodePwgRaster(const Data: TBytes; out Pages: TRasterPages): Boolean;
var
  Offset: LongInt;
  Page: TRasterPage;
  BitsPerPixel: LongWord;
begin
  Pages := nil;
  Result := (Length(Data) >= 4) and (Data[0] = Ord('R')) and (Data[1] = Ord('a')) and (Data[2] = Ord('S')) and
    (Data[3] = Ord('2'));
  if not Result then
    Exit;
  Offset := 4;
  while Offset < Length(Data) do
  begin
    if Offset + PwgHeaderBytes > Length(Data) then
      Exit(False);
    Page := Default(TRasterPage);
    Page.Resolution := GetWord32(Data, Offset + 276);
    Page.Width := GetWord32(Data, Offset + 372);
    Page.Height := GetWord32(Data, Offset + 376);
    BitsPerPixel := GetWord32(Data, Offset + 388);
    Page.IsColor := BitsPerPixel = 24;
    if (BitsPerPixel <> 8) and (BitsPerPixel <> 24) then
      Exit(False);
    Inc(Offset, PwgHeaderBytes);
    if not DecompressRasterLines(Data, Offset, Page.Width, Page.Height, PixelBytes(Page), Page.Pixels) then
      Exit(False);
    Insert(Page, Pages, Length(Pages));
  end;
end;

end.
