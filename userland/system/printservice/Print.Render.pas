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
  A document made into what a printer takes: its format told from its
  first bytes (PDF, JPEG, PNG, PWG raster, URF, else text); text set as
  a PDF of monospaced lines (Courier, 10 point, 66 lines a page);
  PDF pages rendered by libpdf and images by libimage onto raster
  pages of the printer's media at its resolution (fitted, centred,
  composed over white), gray or RGB.
}
unit Print.Render;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Classes,
  Pwg.Raster;

const
  FormatPdf = 'application/pdf';
  FormatJpeg = 'image/jpeg';
  FormatPng = 'image/png';
  FormatPwgRaster = 'image/pwg-raster';
  FormatUrf = 'image/urf';
  FormatText = 'text/plain';
  FormatOctetStream = 'application/octet-stream';
  FormatPostScript = 'application/postscript';

{ The MIME type of Data from its first bytes. }
function SniffDocumentFormat(const Data: TBytes): string;
{ Text as a PDF document: lines of Courier, pages of the media's size. }
function TextToPdf(const Text: string; const Media: TRasterMedia): TBytes;
{ The document's pages as raster pages (Format: SniffDocumentFormat's);
  False with Problem if it cannot be. }
function RenderDocument(const Data: TBytes; const Format: string; const Media: TRasterMedia; Resolution: LongInt;
  IsColor: Boolean; out Pages: TRasterPages; out Problem: string): Boolean;

implementation

uses
  Pdf.Document,
  Pdf.Raster,
  Pdf.Renderer,
  Image.Model,
  Image.Files;

function StartsWith(const Data: TBytes; const Prefix: string): Boolean;
begin
  Result := (Length(Data) >= Length(Prefix)) and CompareMem(@Data[0], @Prefix[1], Length(Prefix));
end;

function SniffDocumentFormat(const Data: TBytes): string;
begin
  if StartsWith(Data, '%PDF') then
    Result := FormatPdf
  else if StartsWith(Data, #$FF#$D8#$FF) then
    Result := FormatJpeg
  else if StartsWith(Data, #$89'PNG') then
    Result := FormatPng
  else if StartsWith(Data, 'RaS2') then
    Result := FormatPwgRaster
  else if StartsWith(Data, 'UNIRAST') then
    Result := FormatUrf
  else if StartsWith(Data, '%!') then
    Result := FormatPostScript
  else
    Result := FormatText;
end;

function EscapePdfText(const Line: string): string;
var
  Index: LongInt;
begin
  Result := '';
  for Index := 1 to Length(Line) do
    case Line[Index] of
      '(', ')', '\': Result := Result + '\' + Line[Index];
      #9: Result := Result + '    ';
      #0..#8, #10..#31: ;
    else
      Result := Result + Line[Index];
    end;
end;

function TextToPdf(const Text: string; const Media: TRasterMedia): TBytes;
const
  LinesPerPage = 66;
  FontSize = 10;
var
  Lines: TStringList;
  Pdf, Content: string;
  Offsets: array of LongInt;
  PageCount, Page, Line, First, ObjectNumber, Index: LongInt;
  Kids: string;
  Top: LongInt;

  procedure AddObject(const Body: string);
  begin
    Insert(Length(Pdf), Offsets, Length(Offsets));
    Pdf := Pdf + IntToStr(Length(Offsets)) + ' 0 obj' + #10 + Body + #10 + 'endobj' + #10;
  end;

begin
  Lines := TStringList.Create;
  try
    Lines.Text := StringReplace(Text, #12, #10, [rfReplaceAll]);
    PageCount := (Lines.Count + LinesPerPage - 1) div LinesPerPage;
    if PageCount = 0 then
      PageCount := 1;
    Pdf := '%PDF-1.4' + #10;
    Offsets := nil;
    { 1 catalog, 2 pages, 3 font, then each page and its content. }
    AddObject('<< /Type /Catalog /Pages 2 0 R >>');
    Kids := '';
    for Page := 0 to PageCount - 1 do
      Kids := Kids + IntToStr(4 + Page * 2) + ' 0 R ';
    AddObject(Format('<< /Type /Pages /Count %d /Kids [ %s] >>', [PageCount, Kids]));
    AddObject('<< /Type /Font /Subtype /Type1 /BaseFont /Courier >>');
    Top := Media.HeightPoints - 36 - FontSize;
    for Page := 0 to PageCount - 1 do
    begin
      ObjectNumber := 4 + Page * 2;
      AddObject(Format('<< /Type /Page /Parent 2 0 R /MediaBox [0 0 %d %d] /Resources << /Font << /F1 3 0 R >> >> ' +
        '/Contents %d 0 R >>', [Media.WidthPoints, Media.HeightPoints, ObjectNumber + 1]));
      Content := Format('BT /F1 %d Tf %d TL 36 %d Td', [FontSize, FontSize + 1, Top]) + #10;
      First := Page * LinesPerPage;
      for Line := First to First + LinesPerPage - 1 do
        if Line < Lines.Count then
          Content := Content + '(' + EscapePdfText(Lines[Line]) + ') Tj T*' + #10;
      Content := Content + 'ET';
      AddObject(Format('<< /Length %d >>', [Length(Content)]) + #10 + 'stream' + #10 + Content + #10 + 'endstream');
    end;
    Index := Length(Pdf);
    Pdf := Pdf + 'xref' + #10 + Format('0 %d', [Length(Offsets) + 1]) + #10 + '0000000000 65535 f ' + #10;
    for First := 0 to High(Offsets) do
      Pdf := Pdf + Format('%.10d 00000 n ', [Offsets[First]]) + #10;
    Pdf := Pdf + Format('trailer << /Size %d /Root 1 0 R >>', [Length(Offsets) + 1]) + #10 + 'startxref' + #10 +
      IntToStr(Index) + #10 + '%EOF' + #10;
  finally
    Lines.Free;
  end;
  Result := nil;
  SetLength(Result, Length(Pdf));
  Move(Pdf[1], Result[0], Length(Pdf));
end;

{ Draws Width x Height ARGB pixels (Stride longwords a line) fitted and
  centred on Page, over white. }
procedure PlacePixels(var Page: TRasterPage; Source: PLongWord; Width, Height, Stride: LongInt);
var
  Scale: Double;
  DrawnWidth, DrawnHeight, Left, Top, X, Y, SourceX, SourceY: LongInt;
  Pixel: LongWord;
  Alpha, Red, Green, Blue: LongWord;
  Target: Int64;
begin
  if (Width <= 0) or (Height <= 0) then
    Exit;
  Scale := Page.Width / Width;
  if Page.Height / Height < Scale then
    Scale := Page.Height / Height;
  DrawnWidth := Trunc(Width * Scale);
  DrawnHeight := Trunc(Height * Scale);
  Left := (Page.Width - DrawnWidth) div 2;
  Top := (Page.Height - DrawnHeight) div 2;
  for Y := 0 to DrawnHeight - 1 do
  begin
    SourceY := Trunc(Y / Scale);
    if SourceY >= Height then
      SourceY := Height - 1;
    for X := 0 to DrawnWidth - 1 do
    begin
      SourceX := Trunc(X / Scale);
      if SourceX >= Width then
        SourceX := Width - 1;
      Pixel := Source[Int64(SourceY) * Stride + SourceX];
      Alpha := Pixel shr 24;
      Red := (((Pixel shr 16) and $FF) * Alpha + 255 * (255 - Alpha)) div 255;
      Green := (((Pixel shr 8) and $FF) * Alpha + 255 * (255 - Alpha)) div 255;
      Blue := ((Pixel and $FF) * Alpha + 255 * (255 - Alpha)) div 255;
      Target := Int64(Top + Y) * Page.Width + Left + X;
      if Page.IsColor then
      begin
        Page.Pixels[Target * 3] := Red;
        Page.Pixels[Target * 3 + 1] := Green;
        Page.Pixels[Target * 3 + 2] := Blue;
      end
      else
        Page.Pixels[Target] := (Red * 299 + Green * 587 + Blue * 114) div 1000;
    end;
  end;
end;

function RenderPdf(const Data: TBytes; const Media: TRasterMedia; Resolution: LongInt; IsColor: Boolean;
  out Pages: TRasterPages; out Problem: string): Boolean;
var
  Document: TPdfDocument;
  Index: LongInt;
  Raster: TPdfRaster;
  Page: TRasterPage;
begin
  Pages := nil;
  Problem := '';
  Document := TPdfDocument.Create;
  try
    if Document.OpenData(Data) <> OpenSucceeded then
    begin
      Problem := 'the PDF document cannot be read';
      Exit(False);
    end;
    for Index := 0 to Document.PageCount - 1 do
    begin
      Raster := RenderPageToRaster(Document, Document.Pages[Index], Resolution / 72, 0);
      try
        Page := BlankPage(Media, Resolution, IsColor);
        PlacePixels(Page, @Raster.Pixels[0], Raster.Width, Raster.Height, Raster.Width);
        Insert(Page, Pages, Length(Pages));
      finally
        Raster.Free;
      end;
    end;
    Result := Length(Pages) > 0;
    if not Result then
      Problem := 'the PDF document has no pages';
  finally
    Document.Free;
  end;
end;

function RenderImage(const Data: TBytes; const Media: TRasterMedia; Resolution: LongInt; IsColor: Boolean;
  out Pages: TRasterPages; out Problem: string): Boolean;
var
  Image: TImage;
  Page: TRasterPage;
  Stream: TBytesStream;
begin
  Pages := nil;
  Problem := '';
  Stream := TBytesStream.Create(Data);
  try
    try
      Image := LoadImage(Stream);
    finally
      Stream.Free;
    end;
  except
    on Error: Exception do
    begin
      Problem := 'the image cannot be read: ' + Error.Message;
      Exit(False);
    end;
  end;
  if Image = nil then
  begin
    Problem := 'the image cannot be read';
    Exit(False);
  end;
  try
    Page := BlankPage(Media, Resolution, IsColor);
    PlacePixels(Page, Image.Pixels, Image.Width, Image.Height, Image.Width);
    Insert(Page, Pages, 0);
    Result := True;
  finally
    Image.Free;
  end;
end;

function RenderDocument(const Data: TBytes; const Format: string; const Media: TRasterMedia; Resolution: LongInt;
  IsColor: Boolean; out Pages: TRasterPages; out Problem: string): Boolean;
var
  Text: string;
begin
  Pages := nil;
  if Format = FormatPdf then
    Result := RenderPdf(Data, Media, Resolution, IsColor, Pages, Problem)
  else if (Format = FormatJpeg) or (Format = FormatPng) then
    Result := RenderImage(Data, Media, Resolution, IsColor, Pages, Problem)
  else if Format = FormatText then
  begin
    SetLength(Text, Length(Data));
    if Length(Data) > 0 then
      Move(Data[0], Text[1], Length(Data));
    Result := RenderPdf(TextToPdf(Text, Media), Media, Resolution, IsColor, Pages, Problem);
  end
  else
  begin
    Problem := 'a ' + Format + ' document cannot be rendered here';
    Result := False;
  end;
end;

end.
