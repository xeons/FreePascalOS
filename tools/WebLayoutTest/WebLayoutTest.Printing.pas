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
  Printing (WebView.PrintJob): a page with @media print rules, a forced
  page break and a long run of lines prints to a PDF that libpdf reads
  back with the pages expected, the print-only text there and the
  screen-only text not, no line cut by a page break, the @page size
  and margins followed, a page range, and the layout back on the screen
  afterwards. Pagination on its own: breaks between lines, forced breaks,
  break-inside: avoid.
}
unit WebLayoutTest.Printing;

{$mode objfpc}
{$H+}

interface

procedure CheckPrinting;

implementation

uses
  SysUtils, Classes, Math, TestChecks, Web.Dom, Web.Layout.Document, Pdf.Document, Pdf.TextExtraction, Pdf.Renderer,
  Configuration.PaperSizes, WebView.PrintSettings, WebView.PrintPagination, WebView.PageRules, WebView.PrintJob, WebLayoutTest.Pages;

const
  PrintPage =
    '<!doctype html><html><head><title>Print test</title><style>' +
    '@media print { .screen { display: none } } @media screen { .print { display: none } }' +
    '@page { size: a5; margin: 10mm }' +
    'p { margin: 0; font: 16px/20px sans-serif }</style></head><body style="margin:0">' +
    '<h1 style="font:bold 28px serif;color:#1a5fb4;border-bottom:3px double #888">Heading <a href="https://example.com/x">link</a></h1>' +
    '<div style="background:linear-gradient(#fc0,#f60);border-radius:12px;height:30px;box-shadow:2px 2px 6px #000"></div>' +
    '<p style="border:2px dashed red;padding:4px;opacity:.6">Dashed half-faded</p>' +
    '<p class=screen>ScreenOnly</p><p class=print>PrintOnly</p><p>First page text</p>' +
    '<p style="break-before: page">Second page text</p>%s' +
    '<p style="page-break-before: always">Last page text</p></body></html>';

function PageText(Document: TPdfDocument; Index: Integer): string;
var
  Text: TPdfPageText;
begin
  Text := ExtractPageText(Document, Document.Pages[Index]);
  try
    Result := Text.Text;
  finally
    Text.Free;
  end;
end;

procedure SavePdf(const Path: string; const Data: TBytes);
var
  Stream: TFileStream;
begin
  Stream := TFileStream.Create(Path, fmCreate);
  try
    if Length(Data) > 0 then
      Stream.WriteBuffer(Data[0], Length(Data));
  finally
    Stream.Free;
  end;
end;

function ManyLines(Count: Integer): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 1 to Count do
    Result := Result + '<p>Line ' + IntToStr(Index) + ' end</p>';
end;

procedure CheckPrintedPdf;
var
  Document: TDocument;
  Layout: TDocumentLayout;
  Settings: TPrintSettings;
  Output: TPrintOutput;
  Pdf: TPdfDocument;
  Index, Line, Found, Expected, PerPage: Integer;
  All, Text: string;
  Width, Height: Double;
begin
  Layout := LayoutText(Format(PrintPage, [ManyLines(60)]), 800, Document);
  Layout.SetViewport(800, 600, 1);
  try
    Layout.Update;
    Settings := DefaultPrintSettings;
    Settings.Header[0] := FieldTitle;
    Settings.Footer[0] := FieldPageOfPages;
    Output := PrintLayoutToPdf(Layout, Settings, 'Print test', 'https://example.com/print');
    Check(not Layout.PrintMedia and (Layout.ViewportWidth = 800), 'printing: the layout goes back to the screen');
    Check(Abs(Output.Geometry.Width - 148 * PointsPerMillimetre) < 0.5, 'printing: @page size a5 (' +
      FloatToStr(Output.Geometry.Width) + ')');
    Check(Abs(Output.Geometry.MarginLeft - 10 * PointsPerMillimetre) < 0.5, 'printing: @page margin 10mm');
    { Lines of 20 CSS px a page; the second page's heading and the 60
      lines run on, then the last page. }
    PerPage := Floor((Output.Geometry.Height - Output.Geometry.MarginTop - Output.Geometry.MarginBottom) /
      PointsPerCssPixel / 20);
    Expected := 1 + Ceil(61 / PerPage) + 1;
    Check(Output.PageCount = Expected, 'printing: pages from the forced breaks and the lines (' +
      IntToStr(Output.PageCount) + ', expected ' + IntToStr(Expected) + ')');
    SavePdf('build/tools/web-print-test.pdf', Output.Pdf);
    Pdf := TPdfDocument.Create;
    try
      Check(Pdf.OpenData(Output.Pdf) = OpenSucceeded, 'printing: the PDF opens');
      Check(Pdf.PageCount = Output.PageCount, 'printing: the PDF has every page (' + IntToStr(Pdf.PageCount) + ')');
      if Pdf.PageCount < 3 then
        Exit;
      PageDisplaySize(Pdf.Pages[0], 0, Width, Height);
      Check(Abs(Width - 148 * PointsPerMillimetre) < 1, 'printing: the PDF page is A5');
      All := '';
      for Index := 0 to Pdf.PageCount - 1 do
        All := All + '|' + PageText(Pdf, Index);
      Text := PageText(Pdf, 0);
      Check((Pos('PrintOnly', Text) > 0) and (Pos('First page text', Text) > 0) and (Pos('ScreenOnly', All) = 0),
        'printing: print rules apply, screen rules do not (' + Text + ')');
      Check(Pos('Second page text', PageText(Pdf, 1)) > 0, 'printing: break-before: page starts a page');
      Check(Pos('Last page text', PageText(Pdf, Pdf.PageCount - 1)) > 0, 'printing: page-break-before: always');
      Check((Pos('Print test', Text) > 0) and (Pos('1 of ' + IntToStr(Output.PageCount), Text) > 0),
        'printing: the header and footer');
      { Every line on exactly one page, whole. }
      Found := 0;
      for Line := 1 to 60 do
        for Index := 0 to Pdf.PageCount - 1 do
          if Pos('Line ' + IntToStr(Line) + ' end', PageText(Pdf, Index)) > 0 then
            Inc(Found);
      Check(Found = 60, 'printing: each line on one page, uncut (' + IntToStr(Found) + ')');
    finally
      Pdf.Free;
    end;
    Settings.PrintBackgrounds := True;
    Settings.LastPage := 1;
    Output := PrintLayoutToPdf(Layout, Settings, 'Print test', 'https://example.com/print');
    SavePdf('build/tools/web-print-backgrounds.pdf', Output.Pdf);
    Check(Length(Output.Pdf) > 0, 'printing: with backgrounds');
    Settings.PrintBackgrounds := False;
    Settings.FirstPage := 2;
    Settings.LastPage := 3;
    Output := PrintLayoutToPdf(Layout, Settings, 'Print test', 'https://example.com/print');
    Check(Output.WrittenCount = 2, 'printing: a page range');
  finally
    FreeLayout(Layout, Document);
  end;
end;

procedure CheckPagination;
var
  Document: TDocument;
  Layout: TDocumentLayout;
  Tops: TPageTops;
  Geometry: TPrintPageGeometry;
begin
  Layout := LayoutText('<!doctype html><body style="margin:0;font:10px/10px sans-serif">' +
    '<div style="height:95px"></div><div style="height:30px;break-inside:avoid"></div>' +
    '<div style="height:10px"></div><p style="margin:0">a<br>b<br>c</p></body>', 400, Document);
  try
    Layout.Update;
    Tops := PaginateLayout(Layout.Root, Layout.DocumentHeight, 100);
    Check((Length(Tops) >= 2) and (Abs(Tops[1] - 95) < 0.5), 'pagination: a break-inside: avoid box goes whole ' +
      'to the next page');
  finally
    FreeLayout(Layout, Document);
  end;
  Geometry := Default(TPrintPageGeometry);
  Geometry.Width := 100;
  Geometry.Height := 200;
  ApplyPageSize('landscape', Geometry);
  Check((Geometry.Width = 200) and (Geometry.Height = 100), 'page rules: landscape turns the paper');
  ApplyPageSize('4in 6in', Geometry);
  Check((Geometry.Width = 288) and (Geometry.Height = 432), 'page rules: two lengths');
end;

procedure CheckPrinting;
begin
  CheckPagination;
  CheckPrintedPdf;
end;

end.
