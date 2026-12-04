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
  The accent: one colour the user picks (the setting Appearance/Accent:
  a preset's name, "blue", or a colour, "#1f6feb"), from which a theme
  that follows it (TTheme.AccentFollowsSetting) works out every colour
  that shows a choice: the hot and pressed shades, the pale tint, the
  primary button's gradient, the selection, the focus ring, links,
  progress, the calendar's bar, the section bands, the active title
  bar's tint and the window's outline, the Start button and the
  wallpaper.

  Text on the accent is white or near-black, whichever has the higher
  contrast with it (WCAG's relative luminance); links are the accent
  darkened (or, on dark surfaces, lightened) until they read on the
  field at 4.5:1.
}
unit Windowing.Accents;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Colors,
  Windowing.Theme;

type
  TAccentPreset = record
    { The setting's value ("blue") and the name to show ("Blue"). }
    Key: string;
    DisplayName: string;
    Color: TColor;
  end;

const
  AccentSetting = 'Appearance/Accent';
  { The key of AccentSetting within its group (what a change names). }
  AccentSettingKey = 'Accent';
  DefaultAccentKey = 'blue';
  AccentPresetCount = 10;
  AccentPresets: array[0..AccentPresetCount - 1] of TAccentPreset = (
    (Key: 'blue'; DisplayName: 'Blue'; Color: $FF1F6FEB),
    (Key: 'indigo'; DisplayName: 'Indigo'; Color: $FF4F46E5),
    (Key: 'violet'; DisplayName: 'Violet'; Color: $FF7C3AED),
    (Key: 'pink'; DisplayName: 'Pink'; Color: $FFD6336C),
    (Key: 'red'; DisplayName: 'Red'; Color: $FFD93025),
    (Key: 'orange'; DisplayName: 'Orange'; Color: $FFE8590C),
    (Key: 'amber'; DisplayName: 'Amber'; Color: $FFF2A900),
    (Key: 'green'; DisplayName: 'Green'; Color: $FF1E8E3E),
    (Key: 'teal'; DisplayName: 'Teal'; Color: $FF0B8A8A),
    (Key: 'graphite'; DisplayName: 'Graphite'; Color: $FF5B6472));

{ The accent a setting's value names: a preset's key or "#rrggbb"; False
  (and the default accent) for anything else. }
function ParseAccent(const Value: string; out Color: TColor): Boolean;
{ "#rrggbb" for a colour (what the setting keeps for a custom accent). }
function AccentToText(Color: TColor): string;
{ The preset with this colour, or -1. }
function AccentPresetIndex(Color: TColor): LongInt;
function DefaultAccent: TColor;

{ WCAG relative luminance of a colour, 0 (black) to 1 (white). }
function RelativeLuminance(Color: TColor): Double;
{ WCAG contrast ratio of two opaque colours, 1 to 21. }
function ContrastRatio(First, Second: TColor): Double;
{ White or near-black, whichever reads better on Background. }
function TextColorOn(Background: TColor): TColor;
{ Mixes Color toward white (Amount > 0) or black (Amount < 0) by
  Amount / 255. }
function ShadeColor(Color: TColor; Amount: LongInt): TColor;

{ Sets the theme's accent and works out the colours that follow it. }
procedure ApplyAccent(var Values: TTheme; Accent: TColor);
{ For a theme that draws bevels and does not follow the accent: its
  accent fields from its own selection and the outlined look's fields
  from its bevel colours, so whatever reads them gets colours that
  belong to it. }
procedure FillAccentFromTheme(var Values: TTheme);

implementation

uses
  SysUtils;

const
  NearBlack = $FF16181D;
  White = $FFFFFFFF;

function DefaultAccent: TColor;
begin
  Result := AccentPresets[0].Color;
end;

function HexValue(Character: Char; out Value: LongWord): Boolean;
begin
  Result := True;
  case Character of
    '0'..'9': Value := Ord(Character) - Ord('0');
    'a'..'f': Value := Ord(Character) - Ord('a') + 10;
    'A'..'F': Value := Ord(Character) - Ord('A') + 10;
  else
    Result := False;
  end;
end;

function ParseAccent(const Value: string; out Color: TColor): Boolean;
var
  Index: LongInt;
  Digit: LongWord;
  Rgb: LongWord;
begin
  Color := DefaultAccent;
  for Index := 0 to AccentPresetCount - 1 do
    if AccentPresets[Index].Key = Value then
    begin
      Color := AccentPresets[Index].Color;
      Exit(True);
    end;
  Result := False;
  if (Length(Value) <> 7) or (Value[1] <> '#') then
    Exit;
  Rgb := 0;
  for Index := 2 to 7 do
  begin
    if not HexValue(Value[Index], Digit) then
      Exit;
    Rgb := (Rgb shl 4) or Digit;
  end;
  Color := $FF000000 or Rgb;
  Result := True;
end;

function AccentToText(Color: TColor): string;
begin
  Result := '#' + LowerCase(IntToHex(Color and $FFFFFF, 6));
end;

function AccentPresetIndex(Color: TColor): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to AccentPresetCount - 1 do
    if (AccentPresets[Index].Color or $FF000000) = (Color or $FF000000) then
      Exit(Index);
  Result := -1;
end;

{ One sRGB channel, 0 to 255, in linear light. }
function LinearChannel(Value: Byte): Double;
var
  Fraction: Double;
begin
  Fraction := Value / 255;
  if Fraction <= 0.04045 then
    Result := Fraction / 12.92
  else
    Result := Exp(2.4 * Ln((Fraction + 0.055) / 1.055));
end;

function RelativeLuminance(Color: TColor): Double;
begin
  Result := 0.2126 * LinearChannel(RedOf(Color)) + 0.7152 * LinearChannel(GreenOf(Color)) +
    0.0722 * LinearChannel(BlueOf(Color));
end;

function ContrastRatio(First, Second: TColor): Double;
var
  Lighter: Double;
  Darker: Double;
begin
  Lighter := RelativeLuminance(First);
  Darker := RelativeLuminance(Second);
  if Darker > Lighter then
  begin
    Result := Lighter;
    Lighter := Darker;
    Darker := Result;
  end;
  Result := (Lighter + 0.05) / (Darker + 0.05);
end;

function TextColorOn(Background: TColor): TColor;
begin
  if ContrastRatio(Background, White) >= ContrastRatio(Background, NearBlack) then
    Result := White
  else
    Result := NearBlack;
end;

function ShadeColor(Color: TColor; Amount: LongInt): TColor;
begin
  if Amount >= 0 then
    Result := MixColors(Color, White, Byte(Amount))
  else
    Result := MixColors(Color, $FF000000, Byte(-Amount));
end;

{ The accent, darker (or lighter) step by step until it reads on Ground
  at 4.5:1: a link's colour. }
function ReadableOn(Accent, Ground: TColor; Darken: Boolean): TColor;
var
  Step: LongInt;
begin
  Result := Accent;
  Step := 0;
  while (ContrastRatio(Result, Ground) < 4.5) and (Step < 12) do
  begin
    Inc(Step);
    if Darken then
      Result := ShadeColor(Accent, -Step * 18)
    else
      Result := ShadeColor(Accent, Step * 18);
  end;
end;

procedure ApplyAccent(var Values: TTheme; Accent: TColor);
var
  Dark: Boolean;
begin
  Accent := Accent or $FF000000;
  { Dark surfaces: the field is darker than middle grey. }
  Dark := RelativeLuminance(Values.Field) < 0.2;
  Values.Accent := Accent;
  Values.AccentHot := ShadeColor(Accent, 30);
  Values.AccentPressed := ShadeColor(Accent, -40);
  Values.AccentText := TextColorOn(Accent);
  if Dark then
    Values.AccentSoft := MixColors(Values.Field, Accent, 70)
  else
    Values.AccentSoft := MixColors(Values.Field, Accent, 36);
  Values.AccentTop := ShadeColor(Accent, 34);
  Values.AccentBottom := ShadeColor(Accent, -14);
  Values.FocusRing := WithAlpha(Accent, $B0);
  { A plain control under the pointer: its edge and its gradient's foot
    tinted with the accent. }
  Values.OutlineHot := MixColors(Values.Outline, Accent, 140);
  Values.ButtonHotTop := MixColors(Values.ButtonTop, Accent, 10);
  Values.ButtonHotBottom := MixColors(Values.ButtonBottom, Accent, 34);
  Values.HotButtonFace := Values.ButtonHotBottom;
  Values.TitleButtonHotFace := Values.ButtonHotBottom;

  Values.Selection := Accent;
  Values.SelectionText := Values.AccentText;
  Values.MenuSelection := Accent;
  Values.MenuSelectionText := Values.AccentText;
  Values.Link := ReadableOn(Accent, Values.Field, not Dark);
  Values.Focus := Accent;

  Values.ProgressBlock := Accent;
  Values.ProgressBlockLight := ShadeColor(Accent, 70);
  Values.MarqueeStripe := Accent;
  Values.MarqueeBackground := Values.AccentSoft;
  Values.CalendarHeader := Accent;
  Values.CalendarHeaderText := Values.AccentText;
  Values.SectionBandTop := Values.AccentTop;
  Values.SectionBandBottom := Values.AccentBottom;
  Values.SectionBandEdge := Values.AccentPressed;
  Values.SectionBandText := Values.AccentText;

  { The active window: its bar a deep tint of the accent (a shade of it
    on dark surfaces), its outline toward it; the title white or
    near-black, whichever reads better on the bar's middle. }
  if Dark then
  begin
    Values.ActiveTitleStart := MixColors(Values.Face, Accent, 120);
    Values.ActiveTitleEnd := MixColors(Values.Face, Accent, 100);
    Values.WindowOutline := MixColors(Values.Face, Accent, 170);
  end
  else
  begin
    Values.ActiveTitleStart := MixColors(Values.Face, Accent, 125);
    Values.ActiveTitleEnd := MixColors(Values.Face, Accent, 150);
    Values.WindowOutline := MixColors(Values.Outline, Accent, 150);
  end;
  Values.ActiveTitleText := TextColorOn(MixColors(Values.ActiveTitleStart, Values.ActiveTitleEnd, 128));
  Values.ActiveTitleEdge := ColorTransparent;
  Values.TitleButtonPressedFace := MixColors(Values.ActiveTitleEnd, Accent, 70);
  Values.DragOutlineLight := Values.AccentHot;

  Values.StartButtonStart := Values.AccentTop;
  Values.StartButtonEnd := Values.AccentBottom;
  Values.StartButtonText := Values.AccentText;
  Values.StartMenuBandStart := Values.AccentTop;
  Values.StartMenuBandEnd := Values.AccentPressed;
  Values.StartMenuBandText := Values.AccentText;
  Values.TaskButtonActiveFace := Values.AccentSoft;

  { The wallpaper: the accent's dusk, deep at the top, light below. }
  Values.WallpaperTop := MixColors(Accent, $FF0A0E1A, 150);
  Values.WallpaperBottom := MixColors(Accent, $FFE8ECF4, 150);
  Values.Desktop := MixColors(Values.WallpaperTop, Values.WallpaperBottom, 128);
  Values.WallpaperWaveFar := WithAlpha(MixColors(Accent, White, 200), $40);
  Values.WallpaperWaveMiddle := WithAlpha(MixColors(Accent, White, 90), $60);
  Values.WallpaperWaveNear := WithAlpha(MixColors(Accent, $FF000000, 120), $A8);
  Values.LockTop := MixColors(Accent, $FF05070C, 190);
  Values.LockBottom := MixColors(Accent, $FF05070C, 90);
  Values.LockedBackground := MixColors(Accent, $FF05070C, 215);
end;

procedure FillAccentFromTheme(var Values: TTheme);
begin
  Values.Accent := Values.Selection;
  Values.AccentHot := ShadeColor(Values.Selection, 30);
  Values.AccentPressed := ShadeColor(Values.Selection, -40);
  Values.AccentText := Values.SelectionText;
  Values.AccentSoft := MixColors(Values.Field, Values.Selection, 36);
  Values.AccentTop := Values.AccentHot;
  Values.AccentBottom := Values.Selection;
  Values.Outline := Values.Shadow;
  Values.OutlineHot := Values.DarkShadow;
  Values.OutlineDisabled := Values.Shadow;
  Values.Separator := Values.Shadow;
  Values.ButtonTop := Values.Face;
  Values.ButtonBottom := Values.Face;
  Values.ButtonHotTop := Values.HotButtonFace;
  Values.ButtonHotBottom := Values.HotButtonFace;
  Values.ButtonPressedTop := Values.PressedButtonFace;
  Values.ButtonPressedBottom := Values.PressedButtonFace;
  Values.DisabledFace := Values.Face;
  Values.FocusRing := Values.Focus;
  Values.WindowOutline := Values.DarkShadow;
  Values.InactiveWindowOutline := Values.DarkShadow;
  Values.CloseButtonHot := Values.TitleButtonHotFace;
  Values.CloseButtonHotGlyph := Values.TitleButtonGlyph;
  Values.ShadowColor := $00000000;
  Values.TabSelectedFace := Values.Face;
  Values.TabFace := Values.Face;
  Values.TabHotFace := Values.HotButtonFace;
  Values.TabOutline := Values.Shadow;
  Values.TabAccentBarHeight := 3;
  Values.GlassTitleButtons := False;
  Values.MinimizeGlass := Values.TitleButtonFace;
  Values.MaximizeGlass := Values.TitleButtonFace;
  Values.CloseGlass := Values.TitleButtonFace;
  Values.CloseTitleButtonWidth := Values.TitleButtonWidth;
end;

end.
