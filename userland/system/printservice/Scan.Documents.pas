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
  Scanned pages made into the file asked for: JPEG pages kept as they
  are in a PDF (each an image XObject with DCTDecode, on a page of its
  size at the scan's resolution), the size read from the JPEG's frame
  header (SOF0-SOF15, but DHT, JPG and DAC).
}
unit Scan.Documents;

{$mode objfpc}{$H+}

interface

uses
  SysUtils;

type
  TScannedPages = array of TBytes;

{ The JPEG's width, height and components; False if no frame header. }
function JpegSize(const Data: TBytes; out Width, Height, Components: LongInt): Boolean;
{ A PDF of the JPEG pages at Resolution dots per inch. }
function JpegPagesToPdf(const Pages: TScannedPages; Resolution: LongInt): TBytes;

implementation

function JpegSize(const Data: TBytes; out Width, Height, Components: LongInt): Boolean;
var
  Offset, SegmentLength: LongInt;
  Marker: Byte;
begin
  Width := 0;
  Height := 0;
  Components := 0;
  Result := False;
  if (Length(Data) < 4) or (Data[0] <> $FF) or (Data[1] <> $D8) then
    Exit;
  Offset := 2;
  while Offset + 4 <= Length(Data) do
  begin
    if Data[Offset] <> $FF then
      Exit;
    Marker := Data[Offset + 1];
    if Marker = $FF then
    begin
      Inc(Offset);
      Continue;
    end;
    SegmentLength := (Data[Offset + 2] shl 8) or Data[Offset + 3];
    if (Marker in [$C0..$CF]) and not (Marker in [$C4, $C8, $CC]) then
    begin
      if Offset + 10 > Length(Data) then
        Exit;
      Height := (Data[Offset + 5] shl 8) or Data[Offset + 6];
      Width := (Data[Offset + 7] shl 8) or Data[Offset + 8];
      Components := Data[Offset + 9];
      Exit((Width > 0) and (Height > 0));
    end;
    Inc(Offset, 2 + SegmentLength);
  end;
end;

function JpegPagesToPdf(const Pages: TScannedPages; Resolution: LongInt): TBytes;
var
  Pdf: TBytes;
  Offsets: array of LongInt;
  Index, Width, Height, Components, XrefAt: LongInt;
  Kids, ColorSpace, Content: string;
  PageWidth, PageHeight: Double;

  procedure Add(const Text: string);
  var
    Start: LongInt;
  begin
    Start := Length(Pdf);
    SetLength(Pdf, Start + Length(Text));
    if Text <> '' then
      Move(Text[1], Pdf[Start], Length(Text));
  end;

  procedure AddBytes(const Bytes: TBytes);
  var
    Start: LongInt;
  begin
    Start := Length(Pdf);
    SetLength(Pdf, Start + Length(Bytes));
    if Length(Bytes) > 0 then
      Move(Bytes[0], Pdf[Start], Length(Bytes));
  end;

  procedure StartObject;
  begin
    Insert(Length(Pdf), Offsets, Length(Offsets));
    Add(IntToStr(Length(Offsets)) + ' 0 obj'#10);
  end;

begin
  Pdf := nil;
  Offsets := nil;
  if Resolution <= 0 then
    Resolution := 300;
  Add('%PDF-1.4'#10'%'#$E2#$E3#$CF#$D3#10);
  { 1 catalog, 2 pages; each page: page, content, image. }
  StartObject;
  Add('<< /Type /Catalog /Pages 2 0 R >>'#10'endobj'#10);
  Kids := '';
  for Index := 0 to High(Pages) do
    Kids := Kids + IntToStr(3 + Index * 3) + ' 0 R ';
  StartObject;
  Add(Format('<< /Type /Pages /Count %d /Kids [ %s] >>'#10'endobj'#10, [Length(Pages), Kids]));
  for Index := 0 to High(Pages) do
  begin
    if not JpegSize(Pages[Index], Width, Height, Components) then
    begin
      Width := 1;
      Height := 1;
      Components := 3;
    end;
    PageWidth := Width * 72 / Resolution;
    PageHeight := Height * 72 / Resolution;
    if Components = 1 then
      ColorSpace := '/DeviceGray'
    else if Components = 4 then
      ColorSpace := '/DeviceCMYK'
    else
      ColorSpace := '/DeviceRGB';
    StartObject;
    Add(Format('<< /Type /Page /Parent 2 0 R /MediaBox [0 0 %.2f %.2f] /Resources << /XObject << /Scan %d 0 R >> >> ' +
      '/Contents %d 0 R >>'#10'endobj'#10, [PageWidth, PageHeight, 5 + Index * 3, 4 + Index * 3],
      DefaultFormatSettings));
    Content := Format('q %.2f 0 0 %.2f 0 0 cm /Scan Do Q', [PageWidth, PageHeight], DefaultFormatSettings);
    StartObject;
    Add(Format('<< /Length %d >>'#10'stream'#10'%s'#10'endstream'#10'endobj'#10, [Length(Content), Content]));
    StartObject;
    Add(Format('<< /Type /XObject /Subtype /Image /Width %d /Height %d /ColorSpace %s /BitsPerComponent 8 ' +
      '/Filter /DCTDecode /Length %d >>'#10'stream'#10, [Width, Height, ColorSpace, Length(Pages[Index])]));
    AddBytes(Pages[Index]);
    Add(#10'endstream'#10'endobj'#10);
  end;
  XrefAt := Length(Pdf);
  Add(Format('xref'#10'0 %d'#10'0000000000 65535 f '#10, [Length(Offsets) + 1]));
  for Index := 0 to High(Offsets) do
    Add(Format('%.10d 00000 n '#10, [Offsets[Index]]));
  Add(Format('trailer << /Size %d /Root 1 0 R >>'#10'startxref'#10'%d'#10'%%EOF'#10, [Length(Offsets) + 1, XrefAt]));
  Result := Pdf;
end;

end.
