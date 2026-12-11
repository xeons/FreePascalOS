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
  TPdfWriter writes a PDF 1.7 document:

    Writer := TPdfWriter.Create;
    Writer.Title := 'Page title';
    Font := Writer.AddFont(FontFileBytes);           // or AddOutlineFont
    Canvas := Writer.BeginPage(PdfA4Width, PdfA4Height);
    Canvas.FillRectangle(72, 72, 100, 50, RgbColor(255, 0, 0));
    Canvas.ShowGlyphs(Font, 12, 72, 160, Glyphs, ColorBlack);
    Canvas.DrawImage(Writer.AddImage(Surface), 72, 200, 120, 90);
    Writer.EndPage;
    Writer.SaveToFile('/home/user/page.pdf');
    Writer.Free;

  Pages are drawn one at a time on a TPdfCanvas (Pdf.WriterCanvas; a
  top-down page by default) and written when they end. Fonts
  (Pdf.WriterFonts, Pdf.WriterOutlineFonts) and images
  (Pdf.WriterImages) belong to the writer and may be used on any page;
  a font writes its objects when the document is saved, subset to the
  glyphs every page showed. Saving finishes the document: pages cannot
  be added after it.
}
unit Pdf.Writer;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  SysUtils,
  Drawing.Surfaces,
  Font.Outlines,
  Pdf.WriterFile,
  Pdf.WriterFonts,
  Pdf.WriterOutlineFonts,
  Pdf.WriterImages,
  Pdf.WriterCanvas;

const
  { Page sizes in points. }
  PdfA4Width = 595.2756;
  PdfA4Height = 841.8898;
  PdfLetterWidth = 612;
  PdfLetterHeight = 792;

type
  TPdfWriter = class
  private
    FBuilder: TPdfFileBuilder;
    FStates: TPdfGraphicsStates;
    FImages: TPdfImageStore;
    FFonts: array of TPdfWriterFont;
    FPagesObject: LongInt;
    FPageObjects: array of LongInt;
    FCanvas: TPdfCanvas;
    FCatalogObject: LongInt;
    FInfoObject: LongInt;
    FFinished: Boolean;
    procedure AddFontToList(Font: TPdfWriterFont);
    procedure Finish;
    function GetPageCount: LongInt;
  public
    Title: string;
    Author: string;
    Subject: string;
    Keywords: string;
    { The program that made the content (Producer is FreePascalOS). }
    Creator: string;
    { UTC; Now in UTC unless set. }
    CreationTime: TDateTime;
    constructor Create;
    destructor Destroy; override;
    { A new page of Width by Height points (ending one still open). }
    function BeginPage(Width, Height: Double; TopDown: Boolean = True): TPdfCanvas;
    procedure EndPage;
    { The TrueType or OpenType font file in Data (face FaceIndex of a
      collection), embedded; nil when it cannot be. }
    function AddFont(const Data: TBytes; FaceIndex: LongInt = 0): TPdfWriterFont;
    { A font drawn from its outlines (Type 3), for one with no file. }
    function AddOutlineFont(Font: TOutlineFont): TPdfWriterFont;
    function AddImage(constref Surface: TSurface; Interpolate: Boolean = True): TPdfImage;
    procedure SaveToStream(Output: TStream);
    procedure SaveToFile(const Path: string);
    function SaveToBytes: TBytes;
    property PageCount: LongInt read GetPageCount;
    { The page being drawn, nil between pages. }
    property Canvas: TPdfCanvas read FCanvas;
  end;

implementation

uses
  DateUtils,
  Pdf.WriterSyntax;

constructor TPdfWriter.Create;
begin
  inherited Create;
  FBuilder := TPdfFileBuilder.Create;
  FStates := TPdfGraphicsStates.Create;
  FImages := TPdfImageStore.Create;
  FCatalogObject := FBuilder.ReserveObject;
  FPagesObject := FBuilder.ReserveObject;
  CreationTime := LocalTimeToUniversal(Now);
end;

destructor TPdfWriter.Destroy;
var
  Index: LongInt;
begin
  FCanvas.Free;
  for Index := 0 to High(FFonts) do
    FFonts[Index].Free;
  FImages.Free;
  FStates.Free;
  FBuilder.Free;
  inherited Destroy;
end;

function TPdfWriter.GetPageCount: LongInt;
begin
  Result := Length(FPageObjects);
end;

function TPdfWriter.BeginPage(Width, Height: Double; TopDown: Boolean): TPdfCanvas;
begin
  if FFinished then
    raise Exception.Create('PDF writer: the document was already saved');
  EndPage;
  FCanvas := TPdfCanvas.Create(FBuilder, FStates, Width, Height, TopDown);
  Result := FCanvas;
end;

procedure TPdfWriter.EndPage;
var
  ContentObject, PageObject, Index: LongInt;
  Annotations: string;
  Link: TPdfLink;
begin
  if FCanvas = nil then
    Exit;
  ContentObject := FBuilder.AddStream('', FCanvas.Content);
  Annotations := '';
  for Index := 0 to High(FCanvas.Links) do
  begin
    Link := FCanvas.Links[Index];
    Annotations := Annotations + PdfReference(FBuilder.AddObject('<< /Type /Annot /Subtype /Link /Rect [' +
      PdfNumber(Link.Left) + ' ' + PdfNumber(Link.Bottom) + ' ' + PdfNumber(Link.Right) + ' ' + PdfNumber(Link.Top) +
      '] /Border [0 0 0] /A << /S /URI /URI ' + PdfLiteralString(Link.Uri) + ' >> >>')) + ' ';
  end;
  if Annotations <> '' then
    Annotations := ' /Annots [' + Trim(Annotations) + ']';
  PageObject := FBuilder.AddObject('<< /Type /Page /Parent ' + PdfReference(FPagesObject) + ' /MediaBox [0 0 ' +
    PdfNumber(FCanvas.Width) + ' ' + PdfNumber(FCanvas.Height) + '] /Resources ' + FCanvas.ResourcesDictionary +
    ' /Contents ' + PdfReference(ContentObject) + Annotations + ' >>');
  SetLength(FPageObjects, Length(FPageObjects) + 1);
  FPageObjects[High(FPageObjects)] := PageObject;
  FreeAndNil(FCanvas);
end;

procedure TPdfWriter.AddFontToList(Font: TPdfWriterFont);
begin
  SetLength(FFonts, Length(FFonts) + 1);
  FFonts[High(FFonts)] := Font;
end;

function TPdfWriter.AddFont(const Data: TBytes; FaceIndex: LongInt): TPdfWriterFont;
begin
  Result := TPdfEmbeddedFont.Load(FBuilder, Data, FaceIndex);
  if Result <> nil then
    AddFontToList(Result);
end;

function TPdfWriter.AddOutlineFont(Font: TOutlineFont): TPdfWriterFont;
begin
  Result := nil;
  if (Font = nil) or (Font.UnitsPerEm <= 0) then
    Exit;
  Result := TPdfOutlineFont.Create(FBuilder, Font);
  AddFontToList(Result);
end;

function TPdfWriter.AddImage(constref Surface: TSurface; Interpolate: Boolean): TPdfImage;
begin
  Result := FImages.Add(FBuilder, Surface, Interpolate);
end;

procedure TPdfWriter.Finish;
var
  Index: LongInt;
  Kids, Info: string;

  procedure AddEntry(const Key, Value: string);
  begin
    if Value <> '' then
      Info := Info + ' /' + Key + ' ' + PdfTextString(Value);
  end;

begin
  if FFinished then
    Exit;
  EndPage;
  for Index := 0 to High(FFonts) do
    FFonts[Index].Finish(FBuilder);
  Kids := '';
  for Index := 0 to High(FPageObjects) do
    Kids := Kids + PdfReference(FPageObjects[Index]) + ' ';
  FBuilder.SetObject(FPagesObject, '<< /Type /Pages /Kids [' + Trim(Kids) + '] /Count ' +
    IntToStr(Length(FPageObjects)) + ' >>');
  FBuilder.SetObject(FCatalogObject, '<< /Type /Catalog /Pages ' + PdfReference(FPagesObject) + ' >>');
  Info := '';
  AddEntry('Title', Title);
  AddEntry('Author', Author);
  AddEntry('Subject', Subject);
  AddEntry('Keywords', Keywords);
  AddEntry('Creator', Creator);
  FInfoObject := FBuilder.AddObject('<<' + Info + ' /Producer (FreePascalOS) /CreationDate ' +
    PdfDate(CreationTime) + ' >>');
  FFinished := True;
end;

procedure TPdfWriter.SaveToStream(Output: TStream);
var
  Identifier: RawByteString;
  Hash: QWord;
  Index: LongInt;
  Seed: string;
begin
  Finish;
  { An identifier from what the document is and when it was made. }
  Seed := Title + '|' + FloatToStr(CreationTime) + '|' + IntToStr(FBuilder.Count) + '|' + IntToStr(PageCount);
  Identifier := '';
  {$push}{$q-}{$r-}
  Hash := QWord(14695981039346656037);
  for Index := 1 to 16 do
  begin
    Hash := (Hash xor Ord(Seed[(Index - 1) mod Length(Seed) + 1])) * QWord(1099511628211);
    Hash := Hash xor (Hash shr 31) xor QWord(Index);
    Identifier := Identifier + Chr(Hash and $FF);
  end;
  {$pop}
  FBuilder.WriteTo(Output, FCatalogObject, FInfoObject, Identifier);
end;

procedure TPdfWriter.SaveToFile(const Path: string);
var
  Output: TFileStream;
begin
  Output := TFileStream.Create(Path, fmCreate);
  try
    SaveToStream(Output);
  finally
    Output.Free;
  end;
end;

function TPdfWriter.SaveToBytes: TBytes;
var
  Output: TMemoryStream;
begin
  Output := TMemoryStream.Create;
  try
    SaveToStream(Output);
    Result := nil;
    SetLength(Result, Output.Size);
    if Output.Size > 0 then
      Move(Output.Memory^, Result[0], Output.Size);
  finally
    Output.Free;
  end;
end;

end.
