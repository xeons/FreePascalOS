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
  What a print job is asked for (the print dialog's and Page Setup's
  choices): the paper and its orientation, the margins, the scale, the
  headers and footers (as Firefox: each of the six places shows nothing,
  the title, the URL, the date or "page n of m"), whether backgrounds
  are printed, and a page range. Sizes are in points (1/72 inch).

  A page's own @page rule (its size and margins) wins over the paper
  and margins when UsePageRules is on (Web view printing reads it).

  The paper sizes are the system's (Configuration.PaperSizes, shared
  with every program's Page Setup and print dialogs).
}
unit WebView.PrintSettings;

{$mode objfpc}
{$H+}

interface

uses
  Configuration.PaperSizes,
  Configuration.PageRanges;

type
  { What a header or footer place shows. }
  THeaderFooterField = (FieldBlank, FieldTitle, FieldUrl, FieldDate, FieldPageNumber, FieldPageOfPages);

  TPrintSettings = record
    Paper: TPaperKind;
    Landscape: Boolean;
    { Margins in points. }
    MarginTop, MarginRight, MarginBottom, MarginLeft: Double;
    { Percent (30 to 200); 100: CSS pixels at 96 per inch. }
    Scale: Integer;
    PrintBackgrounds: Boolean;
    { Left, centre and right of the header and of the footer. }
    Header: array[0..2] of THeaderFooterField;
    Footer: array[0..2] of THeaderFooterField;
    { First and last page printed (1-based); 0, 0: every page. }
    FirstPage, LastPage: Integer;
    { The pages as the print dialog's ranges ("1-3,5", Configuration.
      PageRanges); '' leaves it to FirstPage and LastPage. }
    PageRanges: string;
    { Copies (1 or more), each whole (Collate) or each page that many
      times; BackToFront: the last page first. }
    Copies: Integer;
    Collate: Boolean;
    BackToFront: Boolean;
    { The page's @page size and margins win. }
    UsePageRules: Boolean;
  end;

  { The page as laid out: paper size and margins in points. }
  TPrintPageGeometry = record
    Width, Height: Double;
    MarginTop, MarginRight, MarginBottom, MarginLeft: Double;
  end;

const
  { CSS pixels to points. }
  PointsPerCssPixel = 0.75;

function DefaultPrintSettings: TPrintSettings;
{ The geometry the settings ask for (before any @page rule). }
function SettingsGeometry(constref Settings: TPrintSettings): TPrintPageGeometry;
function HeaderFooterFieldName(Field: THeaderFooterField): string;
{ Whether page Number (1-based) is in the settings' range. }
function PageInRange(constref Settings: TPrintSettings; Number: Integer): Boolean;
{ The pages (1-based) of a document of PageCount pages printed, in the
  order they are written: the range, the order and the copies. }
function PrintedPages(constref Settings: TPrintSettings; PageCount: Integer): TPageNumbers;

implementation

function DefaultPrintSettings: TPrintSettings;
begin
  Result := Default(TPrintSettings);
  Result.Paper := PaperA4;
  { Half an inch, as Firefox. }
  Result.MarginTop := 36;
  Result.MarginRight := 36;
  Result.MarginBottom := 36;
  Result.MarginLeft := 36;
  Result.Scale := 100;
  Result.Header[0] := FieldTitle;
  Result.Header[2] := FieldUrl;
  Result.Footer[0] := FieldPageOfPages;
  Result.Footer[2] := FieldDate;
  Result.UsePageRules := True;
  Result.Copies := 1;
  Result.Collate := True;
end;

function SettingsGeometry(constref Settings: TPrintSettings): TPrintPageGeometry;
var
  Width, Height: Double;
begin
  PaperSize(Settings.Paper, Width, Height);
  if Settings.Landscape then
  begin
    Result.Width := Height;
    Result.Height := Width;
  end
  else
  begin
    Result.Width := Width;
    Result.Height := Height;
  end;
  Result.MarginTop := Settings.MarginTop;
  Result.MarginRight := Settings.MarginRight;
  Result.MarginBottom := Settings.MarginBottom;
  Result.MarginLeft := Settings.MarginLeft;
end;

function HeaderFooterFieldName(Field: THeaderFooterField): string;
begin
  case Field of
    FieldBlank: Result := '--blank--';
    FieldTitle: Result := 'Title';
    FieldUrl: Result := 'URL';
    FieldDate: Result := 'Date/Time';
    FieldPageNumber: Result := 'Page #';
    FieldPageOfPages: Result := 'Page # of #';
  end;
end;

function PageInRange(constref Settings: TPrintSettings; Number: Integer): Boolean;
var
  Ranges: TPageRanges;
begin
  if (Settings.PageRanges <> '') and ParsePageRanges(Settings.PageRanges, Ranges) then
    Exit(PageInRanges(Ranges, Number));
  Result := ((Settings.FirstPage <= 0) or (Number >= Settings.FirstPage)) and
    ((Settings.LastPage <= 0) or (Number <= Settings.LastPage));
end;

function PrintedPages(constref Settings: TPrintSettings; PageCount: Integer): TPageNumbers;
var
  Pages: TPageNumbers;
  Number, Count, Index: Integer;
begin
  Pages := nil;
  SetLength(Pages, PageCount);
  Count := 0;
  for Number := 1 to PageCount do
    if PageInRange(Settings, Number) then
    begin
      Pages[Count] := Number;
      Inc(Count);
    end;
  SetLength(Pages, Count);
  if Settings.BackToFront then
    for Index := 0 to Count div 2 - 1 do
    begin
      Number := Pages[Index];
      Pages[Index] := Pages[Count - 1 - Index];
      Pages[Count - 1 - Index] := Number;
    end;
  Result := PrintedPageOrder(Pages, Settings.Copies, Settings.Collate);
end;

end.
