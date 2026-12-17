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
  Printing a document to PDF. The document's own layout is used: it is
  styled for print media and laid out at the page's width (the paper
  less its margins, from the settings or the page's @page rule, at the
  settings' scale), its display list built, cut into pages
  (WebView.PrintPagination) and each page drawn into the PDF
  (WebView.PrintPdf) with the headers and footers the settings ask for
  in a sans-serif face. Then the layout goes back to the screen and its
  viewport (the caller lays it out again, as after any change). The
  caller fires beforeprint and afterprint around it.

  No controls: host tests print through it as the web view does.
}
unit WebView.PrintJob;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Web.Layout.Document,
  WebView.PrintSettings;

type
  TPrintOutput = record
    Pdf: TBytes;
    { Pages of the whole document, and pages written (the range). }
    PageCount: Integer;
    WrittenCount: Integer;
    { What the job used, after @page. }
    Geometry: TPrintPageGeometry;
  end;

{ Prints Layout's document (Title and Url for the headers, footers and
  the PDF's title). }
function PrintLayoutToPdf(Layout: TDocumentLayout; constref Settings: TPrintSettings;
  const Title, Url: string): TPrintOutput;

implementation

uses
  Math,
  Configuration.PageRanges,
  Drawing.Colors,
  Font.Outlines,
  Web.Text.Fonts,
  Web.Paint.DisplayList,
  Web.Paint.Builder,
  Pdf.Writer,
  Pdf.WriterCanvas,
  Pdf.WriterFonts,
  WebView.PageRules,
  WebView.PrintPagination,
  WebView.PrintPdf;

const
  HeaderFontSize = 8;
  HeaderColor = TColor($FF444444);

type
  TPageDecorator = class
  public
    Writer: TPdfWriter;
    Face: TFontFaceEntry;
    Font: TPdfWriterFont;
    Settings: TPrintSettings;
    Title, Url, Date: string;
    PageCount: Integer;
    procedure Prepare(Owner: TDisplayListPdf);
    function FieldText(Field: THeaderFooterField; Number: Integer): string;
    procedure DrawText(Canvas: TPdfCanvas; const Text: string; Left, Right, Baseline: Double; Align: Integer);
    procedure Decorate(Canvas: TPdfCanvas; constref Geometry: TPrintPageGeometry; Number: Integer);
  end;

function NextCodePoint(const Text: string; var Index: Integer): LongWord;
var
  Lead: Byte;
  Extra: Integer;
begin
  Lead := Ord(Text[Index]);
  Inc(Index);
  if Lead < $80 then
    Exit(Lead);
  if Lead >= $F0 then
  begin
    Result := Lead and $07;
    Extra := 3;
  end
  else if Lead >= $E0 then
  begin
    Result := Lead and $0F;
    Extra := 2;
  end
  else
  begin
    Result := Lead and $1F;
    Extra := 1;
  end;
  while (Extra > 0) and (Index <= Length(Text)) and ((Ord(Text[Index]) and $C0) = $80) do
  begin
    Result := (Result shl 6) or (Ord(Text[Index]) and $3F);
    Inc(Index);
    Dec(Extra);
  end;
end;

procedure TPageDecorator.Prepare(Owner: TDisplayListPdf);
var
  Family: string;
begin
  Family := WebFontLibrary.ResolveFamily('sans-serif', True);
  Face := WebFontLibrary.FindFace(Family, 400, False);
  if (Face = nil) or (Face.Font = nil) then
    Exit;
  Font := Owner.FontFor(Face);
end;

function TPageDecorator.FieldText(Field: THeaderFooterField; Number: Integer): string;
begin
  case Field of
    FieldTitle: Result := Title;
    FieldUrl: Result := Url;
    FieldDate: Result := Date;
    FieldPageNumber: Result := IntToStr(Number);
    FieldPageOfPages: Result := IntToStr(Number) + ' of ' + IntToStr(PageCount);
  else
    Result := '';
  end;
end;

{ Align: 0 left, 1 centre, 2 right; cut with an ellipsis to fit. }
procedure TPageDecorator.DrawText(Canvas: TPdfCanvas; const Text: string; Left, Right, Baseline: Double;
  Align: Integer);
var
  Glyphs: array of TPdfGlyph;
  Count, Index: Integer;
  CodePoint: LongWord;
  Pen, Advance, Room, Start, EllipsisAdvance: Double;
  Ellipsis: LongWord;

  function AdvanceOf(Glyph: LongWord): Double;
  begin
    Result := Face.Font.AdvanceUnits(Glyph) / Face.Font.UnitsPerEm * HeaderFontSize;
  end;

begin
  if (Text = '') or (Font = nil) then
    Exit;
  Room := Right - Left;
  Ellipsis := Face.GlyphOf($2026);
  EllipsisAdvance := AdvanceOf(Ellipsis);
  Glyphs := nil;
  SetLength(Glyphs, Length(Text) + 1);
  Count := 0;
  Pen := 0;
  Index := 1;
  while Index <= Length(Text) do
  begin
    CodePoint := NextCodePoint(Text, Index);
    Glyphs[Count].Glyph := Face.GlyphOf(CodePoint);
    Advance := AdvanceOf(Glyphs[Count].Glyph);
    if Pen + Advance > Room - EllipsisAdvance then
    begin
      { What is left would not fit: an ellipsis ends it. }
      Glyphs[Count].Glyph := Ellipsis;
      Glyphs[Count].X := Pen;
      Glyphs[Count].Text := Utf8OfCodePoint($2026);
      Pen := Pen + EllipsisAdvance;
      Inc(Count);
      Break;
    end;
    Glyphs[Count].X := Pen;
    Glyphs[Count].Text := Utf8OfCodePoint(CodePoint);
    Pen := Pen + Advance;
    Inc(Count);
  end;
  SetLength(Glyphs, Count);
  case Align of
    1: Start := Left + (Room - Pen) / 2;
    2: Start := Right - Pen;
  else
    Start := Left;
  end;
  Canvas.ShowGlyphs(Font, HeaderFontSize, Start, Baseline, Glyphs, HeaderColor);
end;

procedure TPageDecorator.Decorate(Canvas: TPdfCanvas; constref Geometry: TPrintPageGeometry; Number: Integer);
var
  Place: Integer;
  Left, Third, HeaderBaseline, FooterBaseline: Double;
begin
  if Font = nil then
    Exit;
  Left := Geometry.MarginLeft;
  Third := (Geometry.Width - Geometry.MarginLeft - Geometry.MarginRight) / 3;
  HeaderBaseline := Max(HeaderFontSize, Geometry.MarginTop / 2 + HeaderFontSize / 3);
  FooterBaseline := Geometry.Height - Max(HeaderFontSize / 2, Geometry.MarginBottom / 2 - HeaderFontSize / 3);
  for Place := 0 to 2 do
  begin
    if Geometry.MarginTop >= HeaderFontSize * 1.5 then
      DrawText(Canvas, FieldText(Settings.Header[Place], Number), Left + Place * Third, Left + (Place + 1) * Third,
        HeaderBaseline, Place);
    if Geometry.MarginBottom >= HeaderFontSize * 1.5 then
      DrawText(Canvas, FieldText(Settings.Footer[Place], Number), Left + Place * Third, Left + (Place + 1) * Third,
        FooterBaseline, Place);
  end;
end;

function PrintLayoutToPdf(Layout: TDocumentLayout; constref Settings: TPrintSettings;
  const Title, Url: string): TPrintOutput;
var
  Geometry: TPrintPageGeometry;
  Scale, PointsPerCss, CssWidth, CssHeight, SliceHeight: Double;
  OldWidth, OldHeight, OldScale: Single;
  OldPrint: Boolean;
  List: TDisplayList;
  Tops: TPageTops;
  Writer: TPdfWriter;
  Drawer: TDisplayListPdf;
  Decorator: TPageDecorator;
  Canvas: TPdfCanvas;
  Page, Printed: Integer;
  Order: TPageNumbers;
begin
  Result := Default(TPrintOutput);
  Geometry := SettingsGeometry(Settings);
  if Settings.UsePageRules then
    ApplyPageRules(Layout.Document, Geometry);
  { Margins leave at least an inch of page. }
  Geometry.MarginLeft := Min(Geometry.MarginLeft, Max(0, (Geometry.Width - 72) / 2));
  Geometry.MarginRight := Min(Geometry.MarginRight, Max(0, (Geometry.Width - 72) / 2));
  Geometry.MarginTop := Min(Geometry.MarginTop, Max(0, (Geometry.Height - 72) / 2));
  Geometry.MarginBottom := Min(Geometry.MarginBottom, Max(0, (Geometry.Height - 72) / 2));
  Result.Geometry := Geometry;
  Scale := EnsureRange(Settings.Scale, 10, 400) / 100;
  PointsPerCss := PointsPerCssPixel * Scale;
  CssWidth := (Geometry.Width - Geometry.MarginLeft - Geometry.MarginRight) / PointsPerCss;
  CssHeight := (Geometry.Height - Geometry.MarginTop - Geometry.MarginBottom) / PointsPerCss;

  OldWidth := Layout.ViewportWidth;
  OldHeight := Layout.ViewportHeight;
  OldScale := Layout.Scale;
  OldPrint := Layout.PrintMedia;
  Writer := TPdfWriter.Create;
  Drawer := TDisplayListPdf.Create(Writer, Url);
  Decorator := TPageDecorator.Create;
  List := TDisplayList.Create;
  try
    Layout.SetPrintMedia(True);
    Layout.SetViewport(CssWidth, CssHeight, 1);
    Layout.Update;
    List.Clear;
    BuildDisplayList(Layout.Root, Layout.Resources, List, nil, Settings.PrintBackgrounds);
    Tops := PaginateLayout(Layout.Root, Max(Layout.DocumentHeight, 1), CssHeight);
    Result.PageCount := Length(Tops);

    Writer.Title := Title;
    Writer.Creator := 'Tuxcat';
    Writer.CreationTime := Now;
    Drawer.PrintBackgrounds := Settings.PrintBackgrounds;
    Decorator.Writer := Writer;
    Decorator.Settings := Settings;
    Decorator.Title := Title;
    Decorator.Url := Url;
    Decorator.Date := FormatDateTime('yyyy-mm-dd hh:nn', Now);
    Decorator.PageCount := Result.PageCount;
    Decorator.Prepare(Drawer);
    { The range, the order and the copies: a page may come more than
      once. }
    Order := PrintedPages(Settings, Length(Tops));
    for Printed := 0 to High(Order) do
    begin
      Page := Order[Printed] - 1;
      if Page < High(Tops) then
        SliceHeight := Tops[Page + 1] - Tops[Page]
      else
        SliceHeight := Min(CssHeight, Max(1, Layout.DocumentHeight - Tops[Page]));
      Canvas := Writer.BeginPage(Geometry.Width, Geometry.Height);
      Canvas.SaveState;
      Canvas.Transform(PointsPerCss, 0, 0, PointsPerCss, Geometry.MarginLeft, Geometry.MarginTop);
      Drawer.DrawSlice(List, Canvas, Tops[Page], CssWidth, SliceHeight, PointsPerCss, Geometry.MarginLeft,
        Geometry.MarginTop);
      Canvas.RestoreState;
      Decorator.Decorate(Canvas, Geometry, Page + 1);
      Writer.EndPage;
      Inc(Result.WrittenCount);
    end;
    { A range past the end still gives a page (a PDF has one at least). }
    if Result.WrittenCount = 0 then
    begin
      Writer.BeginPage(Geometry.Width, Geometry.Height);
      Writer.EndPage;
    end;
    Result.Pdf := Writer.SaveToBytes;
  finally
    { The list reads the print layout's boxes: it goes first. }
    List.Free;
    Decorator.Free;
    Drawer.Free;
    Writer.Free;
    Layout.SetPrintMedia(OldPrint);
    Layout.SetViewport(OldWidth, OldHeight, OldScale);
  end;
end;

end.
