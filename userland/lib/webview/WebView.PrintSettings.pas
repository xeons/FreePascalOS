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
}
unit WebView.PrintSettings;

{$mode objfpc}
{$H+}

interface

type
  TPaperKind = (PaperA4, PaperLetter, PaperLegal, PaperA5, PaperA3);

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
  { Points per millimetre. }
  PointsPerMillimetre = 72 / 25.4;

function DefaultPrintSettings: TPrintSettings;
procedure PaperSize(Paper: TPaperKind; out Width, Height: Double);
function PaperName(Paper: TPaperKind): string;
{ The geometry the settings ask for (before any @page rule). }
function SettingsGeometry(constref Settings: TPrintSettings): TPrintPageGeometry;
function HeaderFooterFieldName(Field: THeaderFooterField): string;
{ Whether page Number (1-based) is in the settings' range. }
function PageInRange(constref Settings: TPrintSettings; Number: Integer): Boolean;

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
end;

procedure PaperSize(Paper: TPaperKind; out Width, Height: Double);
begin
  case Paper of
    PaperA4:
      begin
        Width := 210 * PointsPerMillimetre;
        Height := 297 * PointsPerMillimetre;
      end;
    PaperLetter:
      begin
        Width := 612;
        Height := 792;
      end;
    PaperLegal:
      begin
        Width := 612;
        Height := 1008;
      end;
    PaperA5:
      begin
        Width := 148 * PointsPerMillimetre;
        Height := 210 * PointsPerMillimetre;
      end;
    PaperA3:
      begin
        Width := 297 * PointsPerMillimetre;
        Height := 420 * PointsPerMillimetre;
      end;
  end;
end;

function PaperName(Paper: TPaperKind): string;
begin
  case Paper of
    PaperA4: Result := 'A4';
    PaperLetter: Result := 'Letter';
    PaperLegal: Result := 'Legal';
    PaperA5: Result := 'A5';
    PaperA3: Result := 'A3';
  end;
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
begin
  Result := ((Settings.FirstPage <= 0) or (Number >= Settings.FirstPage)) and
    ((Settings.LastPage <= 0) or (Number <= Settings.LastPage));
end;

end.
