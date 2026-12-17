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
  The pieces the font dialog (Controls.FontDialog) is made of:

  - TFontPreview: the sample, drawn in the font chosen, its styles and
    its colour, on a field;
  - TFontFamilyList: a list of families, each with a picture of its
    kind (a scalable family's rounded letter, a bitmap family's blocky
    one), drawn here in the theme's colours;
  - the colours the Effects group offers (the sixteen basic ones, by
    their plain English names);
  - the scripts a family may cover (Western, Central European,
    Cyrillic, Greek, Turkish, Baltic, Vietnamese): a family covers one
    when its face has that script's telling letters, and each has its
    sample text;
  - point sizes as text ("9", "10.5") and back (a typed size).
}
unit Controls.FontDialogParts;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Colors,
  Drawing.Canvas,
  Drawing.Rectangles,
  Font.Faces,
  Windowing.Fonts,
  Controls.ControlLooks,
  Controls.Base,
  Controls.ListBox;

type
  TFontScript = (ScriptWestern, ScriptCentralEuropean, ScriptCyrillic, ScriptGreek, ScriptTurkish, ScriptBaltic,
    ScriptVietnamese);
  TFontScripts = set of TFontScript;

  { The sample text in a font, its styles and colour, on a field. }
  TFontPreview = class(TControl)
  private
    FFamily: TFontFamily;
    FPointTenths: LongWord;
    FBold: Boolean;
    FName: string;
    FStyles: TControlFontStyles;
    FColor: TColor;
    FSample: string;
    procedure SetColor(Value: TColor);
    procedure SetSample(const Value: string);
  protected
    procedure Paint(var Canvas: TCanvas); override;
  public
    constructor Create(AParent: TControl); override;
    procedure ShowFont(Family: TFontFamily; PointTenths: LongWord; Bold: Boolean);
    { The same for a family by name ('': Family) with styles. }
    procedure ShowStyledFont(const Name: string; Family: TFontFamily; PointTenths: LongWord; Bold: Boolean;
      Styles: TControlFontStyles);
    { The text's colour (ThemeColor: the field's text colour). }
    property Color: TColor read FColor write SetColor;
    property Sample: string read FSample write SetSample;
  end;

  { Families with a picture of their kind before each name. }
  TFontFamilyList = class(TListBox)
  private
    FScalable: array of Boolean;
  protected
    function ItemIndent: LongInt; override;
    procedure PaintItem(var Canvas: TCanvas; Index: LongInt; const Row: TRectangle); override;
  public
    { Adds a family's name and kind. }
    procedure AddFamily(const Name: string; Scalable: Boolean);
    procedure ClearFamilies;
    function IsScalable(Index: LongInt): Boolean;
  end;

const
  FontColorCount = 16;

{ The basic colour Index (0 to FontColorCount - 1) and its name. }
function FontColor(Index: LongInt): TColor;
function FontColorName(Index: LongInt): string;
{ The index of Color among them; -1 if it is none of them. }
function FontColorIndex(Color: TColor): LongInt;

function ScriptName(Script: TFontScript): string;
{ What the sample shows for a script. }
function ScriptSample(Script: TFontScript): string;
{ The scripts Face has the letters of (Western always). }
function FaceScripts(Face: PFontFace): TFontScripts;
{ Whether every letter of Face is as wide as every other. }
function FaceIsFixedPitch(Face: PFontFace): Boolean;

{ The text for a size in tenths of a point: "9", "10.5". }
function PointSizeText(PointTenths: LongWord): string;
{ A typed size ("11", "10.5", "10,5") in tenths of a point; False if it
  is not a positive number. }
function ParsePointSize(const Text: string; out PointTenths: LongWord): Boolean;

{ Draws the picture of a family's kind in Box. }
procedure DrawFamilyKind(const Canvas: TCanvas; const Box: TRectangle; Scalable: Boolean; Color: TColor);

implementation

uses
  SysUtils,
  Font.Text,
  Windowing.Theme,
  Windowing.Connection,
  Controls.OutlinedParts;

const
  FontColors: array[0..FontColorCount - 1] of TColor = (
    $FF000000, $FF800000, $FF008000, $FF808000, $FF000080, $FF800080, $FF008080, $FF808080,
    $FFC0C0C0, $FFFF0000, $FF00FF00, $FFFFFF00, $FF0000FF, $FFFF00FF, $FF00FFFF, $FFFFFFFF);
  FontColorNames: array[0..FontColorCount - 1] of string = (
    'Black', 'Maroon', 'Green', 'Olive', 'Navy', 'Purple', 'Teal', 'Grey',
    'Silver', 'Red', 'Lime', 'Yellow', 'Blue', 'Fuchsia', 'Aqua', 'White');
  ScriptNames: array[TFontScript] of string = ('Western', 'Central European', 'Cyrillic', 'Greek', 'Turkish',
    'Baltic', 'Vietnamese');
  { UTF-8 samples: the Latin letters, then two of the script's own. }
  ScriptSamples: array[TFontScript] of string = (
    'AaBbYyZz',
    'AaBb'#$C3#$81#$C3#$A1#$C3#$94#$C3#$B4,
    'AaBb'#$D0#$91#$D0#$B1#$D0#$A4#$D1#$84,
    'AaBb'#$CE#$91#$CE#$B1#$CE#$92#$CE#$B2,
    'AaBb'#$C4#$9E#$C4#$9F#$C5#$9E#$C5#$9F,
    'AaBbYyZz'#$C5#$A0#$C5#$A1,
    'AaBb'#$C3#$83#$C3#$A3#$C6#$A0#$C6#$A1);
  { Letters a face must have to cover the script. }
  ScriptLetters: array[TFontScript, 0..1] of LongWord = (
    ($41, $61), ($0151, $0159), ($0416, $0436), ($03A9, $03B1), ($011F, $015F), ($0173, $0117), ($1EA0, $01B0));
  { The blocky letter of a bitmap family, five by five. }
  BlockyLetter: array[0..4] of Byte = ($0E, $11, $1F, $11, $11);

function FontColor(Index: LongInt): TColor;
begin
  Result := FontColors[Index];
end;

function FontColorName(Index: LongInt): string;
begin
  Result := FontColorNames[Index];
end;

function FontColorIndex(Color: TColor): LongInt;
var
  Index: LongInt;
begin
  Color := WithAlpha(Color, 255);
  for Index := 0 to FontColorCount - 1 do
    if FontColors[Index] = Color then
      Exit(Index);
  Result := -1;
end;

function ScriptName(Script: TFontScript): string;
begin
  Result := ScriptNames[Script];
end;

function ScriptSample(Script: TFontScript): string;
begin
  Result := ScriptSamples[Script];
end;

function FaceScripts(Face: PFontFace): TFontScripts;
var
  Script: TFontScript;
begin
  Result := [ScriptWestern];
  if Face = nil then
    Exit;
  for Script := Succ(ScriptWestern) to High(TFontScript) do
    if HasGlyphFor(Face^, ScriptLetters[Script, 0]) and HasGlyphFor(Face^, ScriptLetters[Script, 1]) then
      Include(Result, Script);
end;

function FaceIsFixedPitch(Face: PFontFace): Boolean;
begin
  Result := (Face <> nil) and (CharacterAdvance(Face^, Ord('i')) = CharacterAdvance(Face^, Ord('W'))) and
    (CharacterAdvance(Face^, Ord('l')) = CharacterAdvance(Face^, Ord('M')));
end;

function PointSizeText(PointTenths: LongWord): string;
begin
  Result := IntToStr(PointTenths div 10);
  if PointTenths mod 10 <> 0 then
    Result := Result + '.' + IntToStr(PointTenths mod 10);
end;

function ParsePointSize(const Text: string; out PointTenths: LongWord): Boolean;
var
  Trimmed: string;
  Index: LongInt;
  Whole: LongWord;
  Tenths: LongWord;
  SeenPoint: Boolean;
  Digits: LongInt;
begin
  PointTenths := 0;
  Trimmed := Trim(Text);
  Whole := 0;
  Tenths := 0;
  SeenPoint := False;
  Digits := 0;
  for Index := 1 to Length(Trimmed) do
    case Trimmed[Index] of
      '0'..'9':
        begin
          Inc(Digits);
          if not SeenPoint then
          begin
            if Whole > 100000 then
              Exit(False);
            Whole := Whole * 10 + LongWord(Ord(Trimmed[Index]) - Ord('0'));
          end
          else if Digits = 1 then
            { Only the first decimal counts (tenths of a point). }
            Tenths := LongWord(Ord(Trimmed[Index]) - Ord('0'));
        end;
      '.', ',':
        begin
          if SeenPoint then
            Exit(False);
          SeenPoint := True;
          Digits := 0;
        end;
    else
      Exit(False);
    end;
  PointTenths := Whole * 10 + Tenths;
  Result := (Trimmed <> '') and (Trimmed <> '.') and (Trimmed <> ',') and (PointTenths > 0);
end;

procedure DrawFamilyKind(const Canvas: TCanvas; const Box: TRectangle; Scalable: Boolean; Color: TColor);
var
  Side: LongInt;
  Cell: LongInt;
  Left: LongInt;
  Top: LongInt;
  Row: LongInt;
  Column: LongInt;
  Square: TRectangle;
  Face: PFontFace;
begin
  Side := RectangleHeight(Box);
  if RectangleWidth(Box) < Side then
    Side := RectangleWidth(Box);
  Left := Box.Left + (RectangleWidth(Box) - Side) div 2;
  Top := Box.Top + (RectangleHeight(Box) - Side) div 2;
  Square := MakeRectangle(Left, Top, Side, Side);
  if Scalable then
  begin
    { A smooth letter on a rounded tile of the accent. }
    FillRoundedBox(Canvas, Square, Side div 4, Theme.Accent);
    Face := BoldTextFace;
    if Face <> nil then
      DrawText(Canvas, Face^, Left + (Side - MeasureText(Face^, 'A')) div 2, Top + (Side - Face^.Height) div 2, 'A',
        Theme.AccentText);
    Exit;
  end;
  { A letter of square pixels in an outlined tile. }
  DrawRectangleOutline(Canvas, Square, Color);
  Cell := (Side - 4) div 5;
  if Cell < 1 then
    Cell := 1;
  Left := Left + (Side - Cell * 5) div 2;
  Top := Top + (Side - Cell * 5) div 2;
  for Row := 0 to 4 do
    for Column := 0 to 4 do
      if BlockyLetter[Row] and (1 shl (4 - Column)) <> 0 then
        FillRectangle(Canvas, MakeRectangle(Left + Column * Cell, Top + Row * Cell, Cell, Cell), Color);
end;

{ --- TFontPreview ---------------------------------------------------------- }

constructor TFontPreview.Create(AParent: TControl);
begin
  inherited Create(AParent);
  FColor := ThemeColor;
  FSample := ScriptSample(ScriptWestern);
end;

procedure TFontPreview.SetColor(Value: TColor);
begin
  if FColor = Value then
    Exit;
  FColor := Value;
  Invalidate;
end;

procedure TFontPreview.SetSample(const Value: string);
begin
  if FSample = Value then
    Exit;
  FSample := Value;
  Invalidate;
end;

procedure TFontPreview.ShowStyledFont(const Name: string; Family: TFontFamily; PointTenths: LongWord; Bold: Boolean;
  Styles: TControlFontStyles);
begin
  FName := Name;
  FStyles := Styles;
  FFamily := Family;
  FPointTenths := PointTenths;
  FBold := Bold;
  Invalidate;
end;

procedure TFontPreview.ShowFont(Family: TFontFamily; PointTenths: LongWord; Bold: Boolean);
begin
  ShowStyledFont('', Family, PointTenths, Bold, []);
end;

procedure TFontPreview.Paint(var Canvas: TCanvas);
var
  Box: TRectangle;
  Inner: TCanvas;
  Face: PFontFace;
  Font: TControlFont;
  Left: LongInt;
  Top: LongInt;
begin
  Box := MakeRectangle(0, 0, RectangleWidth(PixelBounds), RectangleHeight(PixelBounds));
  DrawFieldBox(Canvas, Box, Theme.Field, False, Enabled);
  Font := MakeControlFont(FFamily, FPointTenths, FBold, FStyles);
  Font.Name := FName;
  if (FName <> '') or (FStyles <> []) then
    Face := ResolveFace(Font, FBold)
  else
    Face := FamilyFontFace(FFamily, FPointTenths, FBold);
  if Face = nil then
    Exit;
  Inner := Canvas;
  NarrowCanvasClip(Inner, InflateRectangle(Box, -Scaled(3)));
  { Centred; a sample wider than the box starts at its left edge, so
    its beginning shows. }
  Left := (RectangleWidth(Box) - MeasureText(Face^, FSample)) div 2;
  if Left < Scaled(4) then
    Left := Scaled(4);
  Top := (RectangleHeight(Box) - Face^.Height) div 2;
  DrawStyledText(Inner, Face, FStyles, Left, Top, FSample, ResolveColor(FColor, Theme.FieldText));
end;

{ --- TFontFamilyList ------------------------------------------------------- }

procedure TFontFamilyList.AddFamily(const Name: string; Scalable: Boolean);
begin
  SetLength(FScalable, Length(FScalable) + 1);
  FScalable[High(FScalable)] := Scalable;
  Items.Add(Name);
end;

procedure TFontFamilyList.ClearFamilies;
begin
  FScalable := nil;
  Items.Clear;
end;

function TFontFamilyList.IsScalable(Index: LongInt): Boolean;
begin
  Result := (Index >= 0) and (Index <= High(FScalable)) and FScalable[Index];
end;

function TFontFamilyList.ItemIndent: LongInt;
begin
  Result := Scaled(20);
end;

procedure TFontFamilyList.PaintItem(var Canvas: TCanvas; Index: LongInt; const Row: TRectangle);
var
  Picture: TRectangle;
  Side: LongInt;
begin
  inherited PaintItem(Canvas, Index, Row);
  Side := RectangleHeight(Row) - Scaled(4);
  if Side > Scaled(14) then
    Side := Scaled(14);
  Picture := MakeRectangle(Row.Left + Scaled(3), Row.Top + (RectangleHeight(Row) - Side) div 2, Side, Side);
  DrawFamilyKind(Canvas, Picture, IsScalable(Index), FieldTextColor);
end;

end.
