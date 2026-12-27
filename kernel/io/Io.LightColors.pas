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
  Multicolor lights (Linux's led-class-multicolor.c and the colour ids
  of include/dt-bindings/leds/common.h): a light made of up to six
  coloured parts, each with an intensity (multi_intensity) the light's
  brightness scales (led_mc_calc_color_components: brightness *
  intensity / max_brightness, rounded to the closest), the colours'
  names in multi_index. Plain Pascal (tools/DeviceClassesTest).
}
unit Io.LightColors;

{$mode objfpc}
{$pointermath on}

interface

const
  MaximumLightColors = 6;

  LightColorWhite = 0;
  LightColorRed = 1;
  LightColorGreen = 2;
  LightColorBlue = 3;
  LightColorAmber = 4;
  LightColorViolet = 5;
  LightColorYellow = 6;
  LightColorInfrared = 7;
  LightColorMulti = 8;
  LightColorRgb = 9;
  LightColorPurple = 10;
  LightColorOrange = 11;
  LightColorPink = 12;
  LightColorCyan = 13;
  LightColorLime = 14;

type
  TLightComponents = array[0..MaximumLightColors - 1] of LongWord;

{ led_get_color_name ('' past the table). }
function LightColorName(Color: LongWord): PChar;
{ A part's brightness for the light's. }
function LightColorComponent(Brightness, Intensity, MaxBrightness: LongWord): LongWord;
{ multi_intensity_store's reading: exactly Count integers (sscanf's
  %i: decimal, 0x hexadecimal, 0 octal), one character (the newline)
  at most after them. Negative values are refused (Linux stores them
  as huge unsigned intensities). }
function ParseLightIntensities(Text: PChar; Count: LongInt; out Values: TLightComponents): Boolean;
{ Count numbers or colour names, a space between (multi_intensity and
  multi_index). }
procedure FormatLightIntensities(constref Values: TLightComponents; Count: LongInt; Text: PChar; Capacity: LongInt);
procedure FormatLightColorNames(Colors: PByte; Count: LongInt; Text: PChar; Capacity: LongInt);

implementation

uses
  Runtime.Text,
  Io.TextBuffers;

const
  ColorNames: array[0..14] of PChar = ('white', 'red', 'green', 'blue', 'amber', 'violet', 'yellow', 'ir',
    'multicolor', 'rgb', 'purple', 'orange', 'pink', 'cyan', 'lime');

function LightColorName(Color: LongWord): PChar;
begin
  if Color <= High(ColorNames) then
    Result := ColorNames[Color]
  else
    Result := '';
end;

function LightColorComponent(Brightness, Intensity, MaxBrightness: LongWord): LongWord;
begin
  if MaxBrightness = 0 then
    Exit(0);
  Result := LongWord((QWord(Brightness) * Intensity + MaxBrightness div 2) div MaxBrightness);
end;

function IsSpace(C: Char): Boolean;
begin
  Result := (C = ' ') or (C = #9) or (C = #10) or (C = #13) or (C = #11) or (C = #12);
end;

function DigitValue(C: Char): LongInt;
begin
  case C of
    '0'..'9': Result := Ord(C) - Ord('0');
    'a'..'f': Result := Ord(C) - Ord('a') + 10;
    'A'..'F': Result := Ord(C) - Ord('A') + 10;
  else
    Result := 99;
  end;
end;

function ParseLightIntensities(Text: PChar; Count: LongInt; out Values: TLightComponents): Boolean;
var
  Position: LongInt;
  Index: LongInt;
  Base: LongInt;
  Value: QWord;
  Digits: LongInt;
begin
  Result := False;
  for Index := 0 to MaximumLightColors - 1 do
    Values[Index] := 0;
  if (Text = nil) or (Count < 1) or (Count > MaximumLightColors) then
    Exit;
  Position := 0;
  for Index := 0 to Count - 1 do
  begin
    while IsSpace(Text[Position]) do
      Inc(Position);
    if Text[Position] = '+' then
      Inc(Position);
    Base := 10;
    if Text[Position] = '0' then
    begin
      Base := 8;
      if (Text[Position + 1] = 'x') or (Text[Position + 1] = 'X') then
        if DigitValue(Text[Position + 2]) < 16 then
        begin
          Base := 16;
          Inc(Position, 2);
        end;
    end;
    Value := 0;
    Digits := 0;
    while DigitValue(Text[Position]) < Base do
    begin
      Value := Value * QWord(Base) + QWord(DigitValue(Text[Position]));
      if Value > High(LongWord) then
        Exit;
      Inc(Position);
      Inc(Digits);
    end;
    if Digits = 0 then
      Exit;
    Values[Index] := LongWord(Value);
  end;
  { offset++; offset < size is refused: one character may follow. }
  Result := TextLength(Text + Position) <= 1;
end;

procedure FormatLightIntensities(constref Values: TLightComponents; Count: LongInt; Text: PChar; Capacity: LongInt);
var
  Index: LongInt;
begin
  Text[0] := #0;
  for Index := 0 to Count - 1 do
  begin
    if Index > 0 then
      AppendText(Text, Capacity, ' ');
    AppendDecimalText(Text, Capacity, Values[Index]);
  end;
end;

procedure FormatLightColorNames(Colors: PByte; Count: LongInt; Text: PChar; Capacity: LongInt);
var
  Index: LongInt;
begin
  Text[0] := #0;
  for Index := 0 to Count - 1 do
  begin
    if Index > 0 then
      AppendText(Text, Capacity, ' ');
    AppendText(Text, Capacity, LightColorName(Colors[Index]));
  end;
end;

end.
