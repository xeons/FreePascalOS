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
  A control's own looks over the theme's: a colour and a font of its
  own (TControl.OwnColor, OwnTextColor, OwnFont).

  Colours: ThemeColor is not a colour but "the theme's" - what every
  control has until given one, so nothing changes for a program that
  never sets them (ResolveColor). ColorTransparent is a colour: nothing
  of its own, what is behind shows.

  Fonts: a TControlFont names a family - any installed one by name
  (Name: "Liberation Serif", or a generic name such as "monospace",
  Windowing.FontFamilies), else one of the theme's (the interface's
  text, its monospaced one, DejaVu Sans Mono) - a size in tenths of a
  point (0: the theme's), bold, and styles: italic (the family's own
  italic face where it has one, else a synthetic oblique, Font.Text's
  DrawSlantedText), underlined and struck out (lines at the face's
  underline place and through the middle of its x-height).
  The default font is the theme's text face exactly (IsDefaultFont), so
  a control that has one draws as it always did. ResolveFace picks the
  face at the DPI of the window being served (Windowing.Fonts).

  DrawStyledText and DrawStyledTextInBox draw with the styles; the
  plain ones (Controls.Text) are what a default font needs.
}
unit Controls.ControlLooks;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Colors,
  Drawing.Rectangles,
  Drawing.Canvas,
  Font.Faces,
  Windowing.Fonts,
  Controls.Text;

const
  { Not a colour: the theme's (alpha 0, so it never draws as one). }
  ThemeColor: TColor = $00FF00FF;

type
  TControlFontStyle = (FontStyleItalic, FontStyleUnderline, FontStyleStrikeOut);
  TControlFontStyles = set of TControlFontStyle;

  TControlFont = record
    { An installed family by name ('': Family's). }
    Name: string;
    Family: TFontFamily;
    { Tenths of a point; 0: the theme's text size. }
    PointTenths: LongWord;
    Bold: Boolean;
    Styles: TControlFontStyles;
  end;

{ The theme's text font: what every control starts with. }
function DefaultControlFont: TControlFont;
function MakeControlFont(Family: TFontFamily; PointTenths: LongWord; Bold: Boolean;
  Styles: TControlFontStyles = []): TControlFont;
function IsDefaultFont(const Font: TControlFont): Boolean;
function FontsAreEqual(const First, Second: TControlFont): Boolean;
{ The face Font draws with, regular or bold (Bold: whatever the font
  says, or bold anyway: a caption that is always bold); nil if the
  system has no fonts. }
function ResolveFace(const Font: TControlFont; Bold: Boolean = False): PFontFace;
{ Value, or ThemeValue if Value is ThemeColor. }
function ResolveColor(Value, ThemeValue: TColor): TColor;
{ Text with the top left of its line at (X, Y), with Styles; its width. }
function DrawStyledText(const Canvas: TCanvas; Face: PFontFace; Styles: TControlFontStyles; X, Y: LongInt;
  const Text: string; Color: TColor): LongInt;
{ DrawTextInBox with Styles (centred vertically, aligned across, "..."
  if too long). }
procedure DrawStyledTextInBox(const Canvas: TCanvas; Face: PFontFace; Styles: TControlFontStyles;
  const Text: string; const Box: TRectangle; Alignment: THorizontalAlignment; Color: TColor);
{ A caption ("&Save"): with no styles DrawMnemonicTextInBox, its
  mnemonic underlined; with styles the text without its marks, styled. }
procedure DrawStyledCaptionInBox(const Canvas: TCanvas; Face: PFontFace; Styles: TControlFontStyles;
  const Text: string; const Box: TRectangle; Alignment: THorizontalAlignment; Color: TColor);

implementation

uses
  Font.Text,
  Windowing.FontFamilies,
  Windowing.Theme;

function DefaultControlFont: TControlFont;
begin
  Result.Name := '';
  Result.Family := FontFamilyText;
  Result.PointTenths := 0;
  Result.Bold := False;
  Result.Styles := [];
end;

function MakeControlFont(Family: TFontFamily; PointTenths: LongWord; Bold: Boolean;
  Styles: TControlFontStyles): TControlFont;
begin
  Result.Name := '';
  Result.Family := Family;
  Result.PointTenths := PointTenths;
  Result.Bold := Bold;
  Result.Styles := Styles;
end;

function IsDefaultFont(const Font: TControlFont): Boolean;
begin
  Result := (Font.Name = '') and (Font.Family = FontFamilyText) and ((Font.PointTenths = 0) or (Font.PointTenths = Theme.TextPoints)) and
    not Font.Bold and (Font.Styles = []);
end;

function FontsAreEqual(const First, Second: TControlFont): Boolean;
begin
  Result := (First.Name = Second.Name) and (First.Family = Second.Family) and (First.PointTenths = Second.PointTenths) and
    (First.Bold = Second.Bold) and (First.Styles = Second.Styles);
end;

{ The folder of one of the theme's families. }
function ThemeFamilyName(Family: TFontFamily): string;
begin
  case Family of
    FontFamilyFixed: Result := Theme.FixedFamily;
    FontFamilyMono: Result := 'dejavu-sans-mono';
  else
    Result := Theme.TextFamily;
  end;
end;

function ResolveFace(const Font: TControlFont; Bold: Boolean): PFontFace;
var
  Tenths: LongWord;
  Italic: Boolean;
  Name: string;
begin
  Tenths := Font.PointTenths;
  if Tenths = 0 then
    Tenths := Theme.TextPoints;
  { A family by name, or an italic face of the theme's. }
  Name := Font.Name;
  if (Name = '') and (FontStyleItalic in Font.Styles) then
    Name := ThemeFamilyName(Font.Family);
  if Name <> '' then
  begin
    Italic := FontStyleItalic in Font.Styles;
    Result := NamedFontFace(Name, Tenths, Bold or Font.Bold, Italic);
    if Result <> nil then
      Exit;
  end;
  if Font.Family = FontFamilyText then
    Result := FontFace(Tenths, Bold or Font.Bold)
  else
    Result := FamilyFontFace(Font.Family, Tenths, Bold or Font.Bold);
end;

function ResolveColor(Value, ThemeValue: TColor): TColor;
begin
  if Value = ThemeColor then
    Result := ThemeValue
  else
    Result := Value;
end;

{ The lines over a text Width wide drawn at (X, Y). }
procedure DrawDecorations(const Canvas: TCanvas; Face: PFontFace; Styles: TControlFontStyles; X, Y, Width: LongInt;
  Color: TColor);
var
  Thickness: LongInt;
begin
  if Width <= 0 then
    Exit;
  Thickness := Face^.UnderlineThickness;
  if Thickness < 1 then
    Thickness := 1;
  if FontStyleUnderline in Styles then
    FillRectangle(Canvas, MakeRectangle(X, Y + Face^.UnderlineTop, Width, Thickness), Color);
  if FontStyleStrikeOut in Styles then
    FillRectangle(Canvas, MakeRectangle(X, Y + Face^.Ascent - (Face^.Ascent * 3) div 10 - Thickness div 2, Width,
      Thickness), Color);
end;

function DrawStyledText(const Canvas: TCanvas; Face: PFontFace; Styles: TControlFontStyles; X, Y: LongInt;
  const Text: string; Color: TColor): LongInt;
begin
  if Face = nil then
    Exit(0);
  { A face that is italic of its own is not slanted again. }
  if (FontStyleItalic in Styles) and not Face^.Italic then
    Result := DrawSlantedText(Canvas, Face^, X, Y, Text, Color, ObliqueSlant)
  else
    Result := DrawText(Canvas, Face^, X, Y, Text, Color);
  DrawDecorations(Canvas, Face, Styles, X, Y, Result, Color);
end;

procedure DrawStyledTextInBox(const Canvas: TCanvas; Face: PFontFace; Styles: TControlFontStyles;
  const Text: string; const Box: TRectangle; Alignment: THorizontalAlignment; Color: TColor);
var
  Shown: string;
  Width: LongInt;
  Left: LongInt;
  Top: LongInt;
  Clipped: TCanvas;
begin
  if Face = nil then
    Exit;
  if Styles = [] then
  begin
    DrawTextInBox(Canvas, Face, Text, Box, Alignment, Color);
    Exit;
  end;
  Shown := Text;
  Width := TextWidth(Face, Shown);
  if Width > RectangleWidth(Box) then
  begin
    while (Shown <> '') and (TextWidth(Face, Shown + '...') > RectangleWidth(Box)) do
      Shown := CharactersOf(Shown, 0, CharacterCountOf(Shown) - 1);
    Shown := Shown + '...';
    Width := TextWidth(Face, Shown);
  end;
  case Alignment of
    AlignTextCenter:
      Left := Box.Left + (RectangleWidth(Box) - Width) div 2;
    AlignTextRight:
      Left := Box.Right - Width;
  else
    Left := Box.Left;
  end;
  Top := Box.Top + (RectangleHeight(Box) - TextHeight(Face)) div 2;
  Clipped := Canvas;
  NarrowCanvasClip(Clipped, Box);
  DrawStyledText(Clipped, Face, Styles, Left, Top, Shown, Color);
end;

procedure DrawStyledCaptionInBox(const Canvas: TCanvas; Face: PFontFace; Styles: TControlFontStyles;
  const Text: string; const Box: TRectangle; Alignment: THorizontalAlignment; Color: TColor);
begin
  if Styles = [] then
    DrawMnemonicTextInBox(Canvas, Face, Text, Box, Alignment, Color)
  else
    DrawStyledTextInBox(Canvas, Face, Styles, TextWithoutMnemonic(Text), Box, Alignment, Color);
end;

end.
