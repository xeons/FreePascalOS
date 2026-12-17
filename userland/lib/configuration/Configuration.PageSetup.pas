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
  A page's setup, as a program's Page Setup dialog chooses it: the paper
  and where it comes from, portrait or landscape, the four margins, and
  the header's and footer's text (with the codes of
  Configuration.PageHeaders: "&f", "Page &p").

  Margins are kept in points; the user sees them in their own units,
  millimetres or inches: the user's setting

    Regional/Measurement = "metric" | "us"

  (metric unless set). A new page setup is on the paper of those units
  (A4, or Letter for US units) with XP Notepad's margins (20 mm or
  0.75 in at the sides, 25 mm or 1 in at the top and bottom).

  A program keeps its page setup in the user's settings under a group
  of its own (ReadPageSetup, WritePageSetup), e.g. for Notepad:

    Notepad/PageSetup/Paper = "a4"           Configuration.PaperSizes'
                                             setting names
    Notepad/PageSetup/Source = "automatic"
    Notepad/PageSetup/Landscape = false
    Notepad/PageSetup/Margins = [72, 54, 72, 54]   top, right, bottom,
                                             left, in points
    Notepad/PageSetup/Header = "&f"
    Notepad/PageSetup/Footer = "Page &p"

  No files or windows here, so the host checks it (tools/SettingsTest, SettingsTest.Printing).
}
unit Configuration.PageSetup;

{$mode objfpc}
{$H+}

interface

uses
  Configuration.Settings,
  Configuration.PaperSizes;

type
  TMeasurementUnits = (UnitsMillimetres, UnitsInches);

  TPageMargins = record
    Top, Right, Bottom, Left: Double;
  end;

  TPageSetup = record
    Paper: TPaperKind;
    Source: TPaperSource;
    Landscape: Boolean;
    { Points. }
    Margins: TPageMargins;
    Header: string;
    Footer: string;
  end;

  { The page as printed: its size as it lies (landscape turned) and the
    margins, in points. }
  TPageGeometry = record
    Width, Height: Double;
    Margins: TPageMargins;
  end;

const
  MeasurementSetting = 'Regional/Measurement';
  MeasurementUnitNames: array[TMeasurementUnits] of string = ('millimeters', 'inches');
  MeasurementUnitShortNames: array[TMeasurementUnits] of string = ('mm', 'in');

function ReadMeasurementUnits(Store: TSettings): TMeasurementUnits;
{ Points to the units and back. }
function PointsToUnits(Points: Double; Units: TMeasurementUnits): Double;
function UnitsToPoints(Value: Double; Units: TMeasurementUnits): Double;
{ A length as typed in a margin box: "20" or "0.75" (no unit name). }
function UnitsText(Points: Double; Units: TMeasurementUnits): string;
{ The number typed (a comma taken as the decimal point too) in points;
  False if it is not a number of 0 or more. }
function ParseUnitsText(const Text: string; Units: TMeasurementUnits; out Points: Double): Boolean;

function MakeMargins(Top, Right, Bottom, Left: Double): TPageMargins;
{ XP Notepad's page setup in Units, with Header and Footer. }
function DefaultPageSetup(Units: TMeasurementUnits; const Header: string = '&f';
  const Footer: string = 'Page &p'): TPageSetup;
function PageGeometry(constref Setup: TPageSetup): TPageGeometry;
{ The printable box's width and height (what the margins leave). }
function PrintableWidth(constref Geometry: TPageGeometry): Double;
function PrintableHeight(constref Geometry: TPageGeometry): Double;
{ Whether the margins leave room on the paper (at least an inch each
  way). }
function MarginsFit(constref Setup: TPageSetup): Boolean;

{ Group/PageSetup/...; Default for whatever is not set. }
function ReadPageSetup(Store: TSettings; const Group: string; constref Default: TPageSetup): TPageSetup;
procedure WritePageSetup(Store: TSettings; const Group: string; constref Setup: TPageSetup);

implementation

uses
  SysUtils;

function ReadMeasurementUnits(Store: TSettings): TMeasurementUnits;
var
  Name: string;
begin
  Name := Store.ReadString(MeasurementSetting, 'metric');
  if SameText(Name, 'us') or SameText(Name, 'imperial') or SameText(Name, 'inches') then
    Result := UnitsInches
  else
    Result := UnitsMillimetres;
end;

function PointsToUnits(Points: Double; Units: TMeasurementUnits): Double;
begin
  if Units = UnitsInches then
    Result := Points / PointsPerInch
  else
    Result := Points / PointsPerMillimetre;
end;

function UnitsToPoints(Value: Double; Units: TMeasurementUnits): Double;
begin
  if Units = UnitsInches then
    Result := Value * PointsPerInch
  else
    Result := Value * PointsPerMillimetre;
end;

function UnitsText(Points: Double; Units: TMeasurementUnits): string;
var
  Settings: TFormatSettings;
begin
  Settings := DefaultFormatSettings;
  Settings.DecimalSeparator := '.';
  if Units = UnitsInches then
    Result := FormatFloat('0.##', PointsToUnits(Points, Units), Settings)
  else
    Result := FormatFloat('0.#', PointsToUnits(Points, Units), Settings);
end;

function ParseUnitsText(const Text: string; Units: TMeasurementUnits; out Points: Double): Boolean;
var
  Settings: TFormatSettings;
  Value: Double;
begin
  Points := 0;
  Settings := DefaultFormatSettings;
  Settings.DecimalSeparator := '.';
  Result := TryStrToFloat(StringReplace(Trim(Text), ',', '.', []), Value, Settings) and (Value >= 0);
  if Result then
    Points := UnitsToPoints(Value, Units);
end;

function MakeMargins(Top, Right, Bottom, Left: Double): TPageMargins;
begin
  Result.Top := Top;
  Result.Right := Right;
  Result.Bottom := Bottom;
  Result.Left := Left;
end;

function DefaultPageSetup(Units: TMeasurementUnits; const Header: string; const Footer: string): TPageSetup;
begin
  Result.Source := SourceAutomatic;
  Result.Landscape := False;
  if Units = UnitsInches then
  begin
    Result.Paper := PaperLetter;
    Result.Margins := MakeMargins(72, 54, 72, 54);
  end
  else
  begin
    Result.Paper := PaperA4;
    Result.Margins := MakeMargins(25 * PointsPerMillimetre, 20 * PointsPerMillimetre, 25 * PointsPerMillimetre,
      20 * PointsPerMillimetre);
  end;
  Result.Header := Header;
  Result.Footer := Footer;
end;

function PageGeometry(constref Setup: TPageSetup): TPageGeometry;
var
  Width, Height: Double;
begin
  PaperSize(Setup.Paper, Width, Height);
  if Setup.Landscape then
  begin
    Result.Width := Height;
    Result.Height := Width;
  end
  else
  begin
    Result.Width := Width;
    Result.Height := Height;
  end;
  Result.Margins := Setup.Margins;
end;

function PrintableWidth(constref Geometry: TPageGeometry): Double;
begin
  Result := Geometry.Width - Geometry.Margins.Left - Geometry.Margins.Right;
end;

function PrintableHeight(constref Geometry: TPageGeometry): Double;
begin
  Result := Geometry.Height - Geometry.Margins.Top - Geometry.Margins.Bottom;
end;

function MarginsFit(constref Setup: TPageSetup): Boolean;
var
  Geometry: TPageGeometry;
begin
  Geometry := PageGeometry(Setup);
  Result := (PrintableWidth(Geometry) >= PointsPerInch) and (PrintableHeight(Geometry) >= PointsPerInch);
end;

function ReadPageSetup(Store: TSettings; const Group: string; constref Default: TPageSetup): TPageSetup;
var
  Prefix: string;
  Margins: TStringArray;
  Values: array[0..3] of Double;
  Index: LongInt;
  AllRead: Boolean;
  Settings: TFormatSettings;
begin
  Prefix := Group + '/PageSetup/';
  Result := Default;
  Result.Paper := PaperFromName(Store.ReadString(Prefix + 'Paper', PaperSettingNames[Default.Paper]), Default.Paper);
  Result.Source := PaperSourceFromName(Store.ReadString(Prefix + 'Source',
    PaperSourceSettingNames[Default.Source]), Default.Source);
  Result.Landscape := Store.ReadBoolean(Prefix + 'Landscape', Default.Landscape);
  Result.Header := Store.ReadString(Prefix + 'Header', Default.Header);
  Result.Footer := Store.ReadString(Prefix + 'Footer', Default.Footer);
  Margins := Store.ReadList(Prefix + 'Margins', nil);
  if Length(Margins) = 4 then
  begin
    Settings := DefaultFormatSettings;
    Settings.DecimalSeparator := '.';
    AllRead := True;
    for Index := 0 to 3 do
      AllRead := AllRead and TryStrToFloat(Margins[Index], Values[Index], Settings) and (Values[Index] >= 0) and
        (Values[Index] < 2000);
    if AllRead then
      Result.Margins := MakeMargins(Values[0], Values[1], Values[2], Values[3]);
  end;
end;

procedure WritePageSetup(Store: TSettings; const Group: string; constref Setup: TPageSetup);
var
  Prefix: string;
  Margins: TStringArray;
  Settings: TFormatSettings;
begin
  Prefix := Group + '/PageSetup/';
  Settings := DefaultFormatSettings;
  Settings.DecimalSeparator := '.';
  Store.WriteString(Prefix + 'Paper', PaperSettingNames[Setup.Paper]);
  Store.WriteString(Prefix + 'Source', PaperSourceSettingNames[Setup.Source]);
  Store.WriteBoolean(Prefix + 'Landscape', Setup.Landscape);
  Margins := nil;
  SetLength(Margins, 4);
  Margins[0] := FormatFloat('0.##', Setup.Margins.Top, Settings);
  Margins[1] := FormatFloat('0.##', Setup.Margins.Right, Settings);
  Margins[2] := FormatFloat('0.##', Setup.Margins.Bottom, Settings);
  Margins[3] := FormatFloat('0.##', Setup.Margins.Left, Settings);
  Store.WriteList(Prefix + 'Margins', Margins);
  Store.WriteString(Prefix + 'Header', Setup.Header);
  Store.WriteString(Prefix + 'Footer', Setup.Footer);
end;

end.
