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
  Paper: the sizes a page can be printed on, their names, and the trays
  (sources) paper comes from. Sizes are in points (1/72 inch), portrait
  (the shorter side across).

  The list is the usual one of a printer driver: the US sizes (Letter,
  Legal, Tabloid, Executive, Statement, Folio), ISO A3 to A5, JIS B4 and
  B5, and the common envelopes. PaperFromName takes a size's name or
  its setting name ("a4", "letter"). No files or windows here, so the
  host checks it (tools/SettingsTest, SettingsTest.Printing).
}
unit Configuration.PaperSizes;

{$mode objfpc}
{$H+}

interface

type
  TPaperKind = (PaperLetter, PaperLegal, PaperTabloid, PaperExecutive, PaperStatement, PaperFolio, PaperA3, PaperA4,
    PaperA5, PaperB4, PaperB5, PaperEnvelope10, PaperEnvelopeDL, PaperEnvelopeC5, PaperEnvelopeMonarch);

  { Where the paper comes from (what the printer offers). }
  TPaperSource = (SourceAutomatic, SourceUpperTray, SourceLowerTray, SourceManualFeed, SourceEnvelopeFeed);
  TPaperSources = set of TPaperSource;

const
  { Points per inch and per millimetre. }
  PointsPerInch = 72;
  PointsPerMillimetre = 72 / 25.4;

  PaperSettingNames: array[TPaperKind] of string = ('letter', 'legal', 'tabloid', 'executive', 'statement', 'folio',
    'a3', 'a4', 'a5', 'b4', 'b5', 'envelope-10', 'envelope-dl', 'envelope-c5', 'envelope-monarch');
  PaperSourceNames: array[TPaperSource] of string = ('Automatically Select', 'Upper Tray', 'Lower Tray',
    'Manual Feed', 'Envelope Feed');
  PaperSourceSettingNames: array[TPaperSource] of string = ('automatic', 'upper', 'lower', 'manual', 'envelope');

{ Portrait width and height in points. }
procedure PaperSize(Paper: TPaperKind; out Width, Height: Double);
{ As a printer driver lists it: "A4", "Letter", "Envelope DL". }
function PaperName(Paper: TPaperKind): string;
{ The name with the size in the units given: "A4 (210 x 297 mm)". }
function PaperDescription(Paper: TPaperKind; Inches: Boolean): string;
function PaperFromName(const Name: string; Default: TPaperKind): TPaperKind;
function PaperSourceFromName(const Name: string; Default: TPaperSource): TPaperSource;
{ The paper whose size is Width by Height points (either way round,
  within a point); False if none is. }
function PaperOfSize(Width, Height: Double; out Paper: TPaperKind): Boolean;

implementation

uses
  SysUtils;

type
  TPaperEntry = record
    Name: string;
    { Millimetres for the metric sizes, else inches; in its own units. }
    Width, Height: Double;
    Metric: Boolean;
  end;

const
  Papers: array[TPaperKind] of TPaperEntry = (
    (Name: 'Letter'; Width: 8.5; Height: 11; Metric: False),
    (Name: 'Legal'; Width: 8.5; Height: 14; Metric: False),
    (Name: 'Tabloid'; Width: 11; Height: 17; Metric: False),
    (Name: 'Executive'; Width: 7.25; Height: 10.5; Metric: False),
    (Name: 'Statement'; Width: 5.5; Height: 8.5; Metric: False),
    (Name: 'Folio'; Width: 8.5; Height: 13; Metric: False),
    (Name: 'A3'; Width: 297; Height: 420; Metric: True),
    (Name: 'A4'; Width: 210; Height: 297; Metric: True),
    (Name: 'A5'; Width: 148; Height: 210; Metric: True),
    (Name: 'B4 (JIS)'; Width: 257; Height: 364; Metric: True),
    (Name: 'B5 (JIS)'; Width: 182; Height: 257; Metric: True),
    (Name: 'Envelope #10'; Width: 4.125; Height: 9.5; Metric: False),
    (Name: 'Envelope DL'; Width: 110; Height: 220; Metric: True),
    (Name: 'Envelope C5'; Width: 162; Height: 229; Metric: True),
    (Name: 'Envelope Monarch'; Width: 3.875; Height: 7.5; Metric: False));

procedure PaperSize(Paper: TPaperKind; out Width, Height: Double);
var
  Scale: Double;
begin
  if Papers[Paper].Metric then
    Scale := PointsPerMillimetre
  else
    Scale := PointsPerInch;
  Width := Papers[Paper].Width * Scale;
  Height := Papers[Paper].Height * Scale;
end;

function PaperName(Paper: TPaperKind): string;
begin
  Result := Papers[Paper].Name;
end;

function NumberText(Value: Double): string;
begin
  Result := FormatFloat('0.##', Value);
end;

function PaperDescription(Paper: TPaperKind; Inches: Boolean): string;
var
  Width, Height: Double;
begin
  PaperSize(Paper, Width, Height);
  if Inches then
    Result := Format('%s (%s x %s in)', [PaperName(Paper), NumberText(Width / PointsPerInch),
      NumberText(Height / PointsPerInch)])
  else
    Result := Format('%s (%d x %d mm)', [PaperName(Paper), Round(Width / PointsPerMillimetre),
      Round(Height / PointsPerMillimetre)]);
end;

function PaperFromName(const Name: string; Default: TPaperKind): TPaperKind;
var
  Paper: TPaperKind;
begin
  for Paper := Low(TPaperKind) to High(TPaperKind) do
    if SameText(Name, PaperSettingNames[Paper]) or SameText(Name, Papers[Paper].Name) then
      Exit(Paper);
  Result := Default;
end;

function PaperSourceFromName(const Name: string; Default: TPaperSource): TPaperSource;
var
  Source: TPaperSource;
begin
  for Source := Low(TPaperSource) to High(TPaperSource) do
    if SameText(Name, PaperSourceSettingNames[Source]) or SameText(Name, PaperSourceNames[Source]) then
      Exit(Source);
  Result := Default;
end;

function PaperOfSize(Width, Height: Double; out Paper: TPaperKind): Boolean;
var
  Kind: TPaperKind;
  PaperWidth, PaperHeight: Double;
begin
  for Kind := Low(TPaperKind) to High(TPaperKind) do
  begin
    PaperSize(Kind, PaperWidth, PaperHeight);
    if ((Abs(Width - PaperWidth) < 1) and (Abs(Height - PaperHeight) < 1)) or
       ((Abs(Width - PaperHeight) < 1) and (Abs(Height - PaperWidth) < 1)) then
    begin
      Paper := Kind;
      Exit(True);
    end;
  end;
  Paper := PaperA4;
  Result := False;
end;

end.
