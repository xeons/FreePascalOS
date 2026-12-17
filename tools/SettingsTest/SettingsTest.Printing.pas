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
  The printing model on the host: paper sizes by name and by size
  (Configuration.PaperSizes); margins in millimetres and inches as text
  and back, the default page setups, the geometry of a turned page,
  margins that leave no room, a page setup written to settings and read
  back, and one read from damaged values (Configuration.PageSetup);
  headers and footers with every code and the parts placed left,
  centre and right (Configuration.PageHeaders); page ranges read,
  written, refused, and the order of the pages printed with copies
  collated or not (Configuration.PageRanges).
}
unit SettingsTest.Printing;

{$mode objfpc}
{$H+}

interface

type
  TPrintingCheckProcedure = procedure(const Name: string; Passed: Boolean);

procedure TestPrinting(Check: TPrintingCheckProcedure);

implementation

uses
  SysUtils,
  Configuration.Scopes,
  Configuration.Settings,
  Configuration.PaperSizes,
  Configuration.PageSetup,
  Configuration.PageHeaders,
  Configuration.PageRanges,
  SettingsTest.MemoryStorage;

function NumbersText(const Numbers: TPageNumbers): string;
var
  Index: LongInt;
begin
  Result := '';
  for Index := 0 to High(Numbers) do
  begin
    if Index > 0 then
      Result := Result + ',';
    Result := Result + IntToStr(Numbers[Index]);
  end;
end;

function Near(First, Second: Double): Boolean;
begin
  Result := Abs(First - Second) < 0.01;
end;

procedure TestPaperSizes(Check: TPrintingCheckProcedure);
var
  Width, Height: Double;
  Paper: TPaperKind;
begin
  PaperSize(PaperLetter, Width, Height);
  Check('paper: Letter is 612 x 792 points', Near(Width, 612) and Near(Height, 792));
  PaperSize(PaperA4, Width, Height);
  Check('paper: A4 is 210 x 297 mm', (Round(Width / PointsPerMillimetre) = 210) and
    (Round(Height / PointsPerMillimetre) = 297));
  Check('paper: by setting name', PaperFromName('a5', PaperLetter) = PaperA5);
  Check('paper: an unknown name is the default', PaperFromName('napkin', PaperLegal) = PaperLegal);
  Check('paper: a source by setting name', PaperSourceFromName('manual', SourceAutomatic) = SourceManualFeed);
  Check('paper: found by its size, either way round', PaperOfSize(792, 612, Paper) and (Paper = PaperLetter));
  Check('paper: no paper of an odd size', not PaperOfSize(500, 500, Paper));
  Check('paper: described in inches', PaperDescription(PaperLetter, True) = 'Letter (8.5 x 11 in)');
  Check('paper: described in millimetres', PaperDescription(PaperA4, False) = 'A4 (210 x 297 mm)');
end;

procedure TestPageSetupValues(Check: TPrintingCheckProcedure);
var
  Points: Double;
  Setup: TPageSetup;
  Geometry: TPageGeometry;
begin
  Check('units: 72 points as inches', UnitsText(72, UnitsInches) = '1');
  Check('units: 54 points as inches', UnitsText(54, UnitsInches) = '0.75');
  Check('units: 25 mm as text', UnitsText(25 * PointsPerMillimetre, UnitsMillimetres) = '25');
  Check('units: "0.5" inches read', ParseUnitsText('0.5', UnitsInches, Points) and Near(Points, 36));
  Check('units: "19,05" millimetres read (a comma for the point)',
    ParseUnitsText('19,05', UnitsMillimetres, Points) and Near(Points, 54));
  Check('units: a word refused', not ParseUnitsText('wide', UnitsInches, Points));
  Check('units: a negative margin refused', not ParseUnitsText('-1', UnitsInches, Points));
  Setup := DefaultPageSetup(UnitsInches);
  Check('page setup: in inches Letter, 1 in and 0.75 in margins', (Setup.Paper = PaperLetter) and
    Near(Setup.Margins.Top, 72) and Near(Setup.Margins.Left, 54));
  Check('page setup: Notepad''s header and footer', (Setup.Header = '&f') and (Setup.Footer = 'Page &p'));
  Setup := DefaultPageSetup(UnitsMillimetres, '', '');
  Check('page setup: in millimetres A4, 25 mm and 20 mm margins', (Setup.Paper = PaperA4) and
    Near(Setup.Margins.Bottom, 25 * PointsPerMillimetre) and Near(Setup.Margins.Right, 20 * PointsPerMillimetre));
  Setup := DefaultPageSetup(UnitsInches);
  Setup.Landscape := True;
  Geometry := PageGeometry(Setup);
  Check('page setup: landscape turns the sheet', Near(Geometry.Width, 792) and Near(Geometry.Height, 612));
  Check('page setup: printable width inside the margins', Near(PrintableWidth(Geometry), 792 - 108));
  Check('page setup: printable height inside the margins', Near(PrintableHeight(Geometry), 612 - 144));
  Check('page setup: usual margins fit', MarginsFit(Setup));
  Setup.Margins := MakeMargins(300, 54, 300, 54);
  Check('page setup: margins leaving no room do not fit', not MarginsFit(Setup));
end;

procedure TestPageSetupSettings(Check: TPrintingCheckProcedure);
var
  Storage: TMemoryStorage;
  Store: TSettings;
  Setup, Back: TPageSetup;
begin
  Storage := TMemoryStorage.Create;
  Store := TSettings.Create(TSettingsScope.Create(Storage, False), nil);
  try
    Check('measurement: metric unless the user says', ReadMeasurementUnits(Store) = UnitsMillimetres);
    Store.WriteString(MeasurementSetting, 'us');
    Check('measurement: "us" is inches', ReadMeasurementUnits(Store) = UnitsInches);
    Setup := DefaultPageSetup(UnitsInches);
    Setup.Paper := PaperLegal;
    Setup.Source := SourceLowerTray;
    Setup.Landscape := True;
    Setup.Margins := MakeMargins(36, 18, 45, 27);
    Setup.Header := '&w&b&d';
    Setup.Footer := '';
    WritePageSetup(Store, 'Tool', Setup);
    Back := ReadPageSetup(Store, 'Tool', DefaultPageSetup(UnitsMillimetres));
    Check('page setup settings: paper, source, orientation back', (Back.Paper = PaperLegal) and
      (Back.Source = SourceLowerTray) and Back.Landscape);
    Check('page setup settings: margins back', Near(Back.Margins.Top, 36) and Near(Back.Margins.Right, 18) and
      Near(Back.Margins.Bottom, 45) and Near(Back.Margins.Left, 27));
    Check('page setup settings: header and an empty footer back', (Back.Header = '&w&b&d') and (Back.Footer = ''));
    Back := ReadPageSetup(Store, 'Other', DefaultPageSetup(UnitsMillimetres));
    Check('page setup settings: a program with none gets the default', (Back.Paper = PaperA4) and
      (Back.Header = '&f'));
    Store.WriteString('Broken/PageSetup/Paper', 'napkin');
    Store.WriteString('Broken/PageSetup/Landscape', 'sideways');
    Back := ReadPageSetup(Store, 'Broken', DefaultPageSetup(UnitsInches));
    Check('page setup settings: damaged values are the default''s', (Back.Paper = PaperLetter) and
      not Back.Landscape);
  finally
    Store.Free;
    Storage.Free;
  end;
end;

procedure TestPageHeaders(Check: TPrintingCheckProcedure);
var
  Values: TPageHeaderValues;
  Parts: TPageHeaderText;
begin
  Values := MakePageHeaderValues('notes.txt', 'Notes', 'https://example.org/', 3, 7, EncodeDate(2026, 12, 16));
  Parts := ExpandPageHeader('&f', Values, PlaceCentre);
  Check('header: the file''s name, centred by default', (Parts[PlaceCentre] = 'notes.txt') and
    (Parts[PlaceLeft] = '') and (Parts[PlaceRight] = ''));
  Parts := ExpandPageHeader('Page &p of &P', Values, PlaceCentre);
  Check('header: page of pages', Parts[PlaceCentre] = 'Page 3 of 7');
  Parts := ExpandPageHeader('&l&w&c&u&r&d', Values, PlaceCentre);
  Check('header: left, centre and right', (Parts[PlaceLeft] = 'Notes') and
    (Parts[PlaceCentre] = 'https://example.org/') and (Parts[PlaceRight] = '2026-12-16'));
  Parts := ExpandPageHeader('&l&f&b&p', Values, PlaceCentre);
  Check('header: one &b puts the rest at the right', (Parts[PlaceLeft] = 'notes.txt') and
    (Parts[PlaceRight] = '3') and (Parts[PlaceCentre] = ''));
  Parts := ExpandPageHeader('&l&f&b&w&b&p', Values, PlaceCentre);
  Check('header: two &b codes make three parts', (Parts[PlaceLeft] = 'notes.txt') and
    (Parts[PlaceCentre] = 'Notes') and (Parts[PlaceRight] = '3'));
  Parts := ExpandPageHeader('Tom && Jerry &q', Values, PlaceLeft);
  Check('header: && is an ampersand, an unknown code is kept', Parts[PlaceLeft] = 'Tom & Jerry &q');
  Check('header: empty', PageHeaderIsEmpty(ExpandPageHeader('  ', Values, PlaceCentre)));
end;

procedure TestPageRanges(Check: TPrintingCheckProcedure);
var
  Ranges: TPageRanges;
begin
  Check('ranges: "1-3, 5, 8-" read', ParsePageRanges('1-3, 5, 8-', Ranges) and (Length(Ranges) = 3));
  Check('ranges: written back', PageRangesText(Ranges) = '1-3,5,8-');
  Check('ranges: pages of ten', NumbersText(PagesInRanges(Ranges, 10)) = '1,2,3,5,8,9,10');
  Check('ranges: a page outside', not PageInRanges(Ranges, 6));
  Check('ranges: letters refused', not ParsePageRanges('1-x', Ranges));
  Check('ranges: page zero refused', not ParsePageRanges('0-2', Ranges));
  Check('ranges: a backward range refused', not ParsePageRanges('5-2', Ranges));
  Check('ranges: nothing refused', not ParsePageRanges('  ', Ranges));
  Check('ranges: none means every page', NumbersText(PagesInRanges(nil, 3)) = '1,2,3');
  Check('order: two copies collated', NumbersText(PrintedPageOrder(PagesInRanges(nil, 3), 2, True)) =
    '1,2,3,1,2,3');
  Check('order: two copies uncollated', NumbersText(PrintedPageOrder(PagesInRanges(nil, 3), 2, False)) =
    '1,1,2,2,3,3');
end;

procedure TestPrinting(Check: TPrintingCheckProcedure);
begin
  TestPaperSizes(Check);
  TestPageSetupValues(Check);
  TestPageSetupSettings(Check);
  TestPageHeaders(Check);
  TestPageRanges(Check);
end;

end.
