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
  A document's @page rules as printing uses them (CSS Paged Media 3):
  the size descriptor (two lengths, one length for a square, a page size
  name, portrait or landscape) and the margin properties, of the @page
  rules without a page selector (":first" and named pages are not
  followed), at the top of the document's sheets and inside @media
  rules that match print. Later rules win, as in the cascade. Lengths
  are absolute only (px, pt, pc, in, cm, mm, Q).
}
unit WebView.PageRules;

{$mode objfpc}
{$H+}

interface

uses
  Web.Dom,
  Configuration.PaperSizes,
  WebView.PrintSettings;

{ Geometry with what the document's @page rules say put in. }
procedure ApplyPageRules(Document: TDocument; var Geometry: TPrintPageGeometry);
{ The size descriptor's text applied to Geometry (exposed for tests). }
procedure ApplyPageSize(const Size: string; var Geometry: TPrintPageGeometry);

implementation

uses
  SysUtils,
  Css.Units,
  Css.Values,
  Css.PropertyIds,
  Css.Declarations,
  Css.Stylesheets,
  Css.MediaQueries,
  Css.Keywords,
  Web.Style.DocumentSheets;

function LengthInPoints(Number: Double; UnitValue: TCssUnit; out Points: Double): Boolean;
begin
  Result := True;
  case UnitValue of
    cuPx: Points := Number * PointsPerCssPixel;
    cuPt: Points := Number;
    cuPc: Points := Number * 12;
    cuIn: Points := Number * 72;
    cuCm: Points := Number * 10 * PointsPerMillimetre;
    cuMm: Points := Number * PointsPerMillimetre;
    cuQ: Points := Number * PointsPerMillimetre / 4;
  else
    Result := (UnitValue = cuNone) and (Number = 0);
    Points := 0;
  end;
end;

function ValueInPoints(Value: TCssValue; out Points: Double): Boolean;
begin
  Result := (Value <> nil) and (Value.Kind in [vkDimension, vkNumber, vkInteger]) and
    LengthInPoints(Value.Number, Value.UnitValue, Points);
end;

{ "12mm" and the like. }
function TextLengthInPoints(const Text: string; out Points: Double): Boolean;
const
  Units: array[0..6] of string = ('px', 'pt', 'pc', 'in', 'cm', 'mm', 'q');
  UnitValues: array[0..6] of TCssUnit = (cuPx, cuPt, cuPc, cuIn, cuCm, cuMm, cuQ);
var
  Index: Integer;
  Number: Double;
  Settings: TFormatSettings;
begin
  Settings := DefaultFormatSettings;
  Settings.DecimalSeparator := '.';
  for Index := 0 to High(Units) do
    if (Length(Text) > Length(Units[Index])) and
      (Copy(Text, Length(Text) - Length(Units[Index]) + 1, MaxInt) = Units[Index]) and
      TryStrToFloat(Copy(Text, 1, Length(Text) - Length(Units[Index])), Number, Settings) then
      Exit(LengthInPoints(Number, UnitValues[Index], Points));
  Result := False;
end;

procedure NamedSize(const Name: string; out Width, Height: Double; out Known: Boolean);
begin
  Known := True;
  if Name = 'a5' then
    PaperSize(PaperA5, Width, Height)
  else if Name = 'a4' then
    PaperSize(PaperA4, Width, Height)
  else if Name = 'a3' then
    PaperSize(PaperA3, Width, Height)
  else if Name = 'letter' then
    PaperSize(PaperLetter, Width, Height)
  else if Name = 'legal' then
    PaperSize(PaperLegal, Width, Height)
  else if Name = 'ledger' then
  begin
    Width := 792;
    Height := 1224;
  end
  else if Name = 'b5' then
  begin
    Width := 176 * PointsPerMillimetre;
    Height := 250 * PointsPerMillimetre;
  end
  else if Name = 'b4' then
  begin
    Width := 250 * PointsPerMillimetre;
    Height := 353 * PointsPerMillimetre;
  end
  else
    Known := False;
end;

procedure ApplyPageSize(const Size: string; var Geometry: TPrintPageGeometry);
var
  Words: TStringArray;
  Index, LengthCount: Integer;
  Lengths: array[0..1] of Double;
  Width, Height, Swap, Points: Double;
  Known, Landscape, Portrait, HasName: Boolean;
begin
  Words := Trim(Size).Split([' ']);
  LengthCount := 0;
  Landscape := False;
  Portrait := False;
  HasName := False;
  Width := Geometry.Width;
  Height := Geometry.Height;
  for Index := 0 to High(Words) do
  begin
    if Words[Index] = '' then
      Continue;
    if (LengthCount < 2) and TextLengthInPoints(Words[Index], Points) then
    begin
      Lengths[LengthCount] := Points;
      Inc(LengthCount);
    end
    else if Words[Index] = 'landscape' then
      Landscape := True
    else if Words[Index] = 'portrait' then
      Portrait := True
    else if Words[Index] = 'auto' then
      Exit
    else
    begin
      NamedSize(Words[Index], Width, Height, Known);
      HasName := Known;
    end;
  end;
  if LengthCount = 1 then
  begin
    Width := Lengths[0];
    Height := Lengths[0];
  end
  else if LengthCount = 2 then
  begin
    Width := Lengths[0];
    Height := Lengths[1];
  end
  else if not HasName and (Landscape or Portrait) then
  begin
    { The paper as it is, turned. }
    Width := Geometry.Width;
    Height := Geometry.Height;
    if Width > Height then
    begin
      Swap := Width;
      Width := Height;
      Height := Swap;
    end;
  end;
  if (LengthCount = 0) and Landscape and (Width < Height) then
  begin
    Swap := Width;
    Width := Height;
    Height := Swap;
  end;
  if (Width > 36) and (Height > 36) then
  begin
    Geometry.Width := Width;
    Geometry.Height := Height;
  end;
end;

procedure ApplyMargin(Declarations: TCssDeclarationBlock; Id: TCssPropertyId; var Margin: Double);
var
  Declaration: PCssDeclaration;
  Points: Double;
begin
  if Declarations = nil then
    Exit;
  Declaration := Declarations.Find(Id);
  if (Declaration <> nil) and ValueInPoints(Declaration^.Value, Points) and (Points >= 0) then
    Margin := Points;
end;

procedure ApplyRules(const Rules: TCssRuleArray; constref Environment: TCssMediaEnvironment;
  var Geometry: TPrintPageGeometry; Depth: Integer);
var
  Index: Integer;
  Rule: TCssRule;
  Page: TCssPageRule;
begin
  if Depth > 8 then
    Exit;
  for Index := 0 to High(Rules) do
  begin
    Rule := Rules[Index];
    if Rule is TCssPageRule then
    begin
      Page := TCssPageRule(Rule);
      if Trim(Page.SelectorText) <> '' then
        Continue;
      if Page.Size <> '' then
        ApplyPageSize(Page.Size, Geometry);
      ApplyMargin(Page.Declarations, cpMarginTop, Geometry.MarginTop);
      ApplyMargin(Page.Declarations, cpMarginRight, Geometry.MarginRight);
      ApplyMargin(Page.Declarations, cpMarginBottom, Geometry.MarginBottom);
      ApplyMargin(Page.Declarations, cpMarginLeft, Geometry.MarginLeft);
    end
    else if (Rule is TCssMediaRule) and ((TCssMediaRule(Rule).Media = nil) or
      TCssMediaRule(Rule).Media.Matches(Environment)) then
      ApplyRules(TCssMediaRule(Rule).Rules, Environment, Geometry, Depth + 1);
  end;
end;

procedure ApplyPageRules(Document: TDocument; var Geometry: TPrintPageGeometry);
var
  Sheets: TDocumentSheets;
  List: TCssStyleSheetList;
  Environment: TCssMediaEnvironment;
  Index: Integer;
begin
  Sheets := ExistingDocumentSheets(Document);
  if Sheets = nil then
    Exit;
  Environment := DefaultMediaEnvironment;
  Environment.MediaType := kwPrint;
  Environment.Width := Geometry.Width / PointsPerCssPixel;
  Environment.Height := Geometry.Height / PointsPerCssPixel;
  List := Sheets.TreeOrderSheets;
  for Index := 0 to High(List) do
    if (List[Index] <> nil) and not List[Index].Disabled and
      ((List[Index].Media = nil) or List[Index].Media.Matches(Environment)) then
      ApplyRules(List[Index].Rules, Environment, Geometry, 0);
end;

end.
