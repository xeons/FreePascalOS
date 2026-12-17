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
  Hue, saturation and luminance on the colour dialog's scales: hue 0 to
  239 (red at 0, green at 80, blue at 160), saturation and luminance 0
  to 240 (luminance 120 is the pure colour), the whole-number arithmetic
  so that a colour turned into these and back is the same colour.

  A grey has no hue: RgbToHsl keeps the hue it is given for one, so a
  dialog moving through greys does not lose its place in the spectrum.

  Plain logic, no controls.
}
unit Controls.ColorModels;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Colors;

const
  { Hues run 0 .. HueSteps - 1 and wrap. }
  HueSteps = 240;
  HighestSaturation = 240;
  HighestLuminance = 240;
  HighestChannel = 255;

type
  THslColor = record
    Hue: LongInt;
    Saturation: LongInt;
    Luminance: LongInt;
  end;

function MakeHslColor(Hue, Saturation, Luminance: LongInt): THslColor;
{ Color (its alpha ignored) as hue, saturation and luminance; a grey
  gets GreyHue. }
function RgbToHsl(Color: TColor; GreyHue: LongInt = 160): THslColor;
{ The opaque colour with that hue, saturation and luminance (each kept
  within its range). }
function HslToRgb(Hue, Saturation, Luminance: LongInt): TColor;
function HslColorToRgb(const Hsl: THslColor): TColor;

implementation

function Within(Value, Lowest, Highest: LongInt): LongInt;
begin
  if Value < Lowest then
    Result := Lowest
  else if Value > Highest then
    Result := Highest
  else
    Result := Value;
end;

function MakeHslColor(Hue, Saturation, Luminance: LongInt): THslColor;
begin
  Result.Hue := Hue;
  Result.Saturation := Saturation;
  Result.Luminance := Luminance;
end;

function Largest(A, B, C: LongInt): LongInt;
begin
  Result := A;
  if B > Result then
    Result := B;
  if C > Result then
    Result := C;
end;

function Smallest(A, B, C: LongInt): LongInt;
begin
  Result := A;
  if B < Result then
    Result := B;
  if C < Result then
    Result := C;
end;

function RgbToHsl(Color: TColor; GreyHue: LongInt): THslColor;
var
  Red, Green, Blue: LongInt;
  Highest, Lowest, Spread, Sum: LongInt;
  RedDelta, GreenDelta, BlueDelta: LongInt;
begin
  Red := RedOf(Color);
  Green := GreenOf(Color);
  Blue := BlueOf(Color);
  Highest := Largest(Red, Green, Blue);
  Lowest := Smallest(Red, Green, Blue);
  Sum := Highest + Lowest;
  Spread := Highest - Lowest;
  Result.Luminance := (Sum * HighestLuminance + HighestChannel) div (2 * HighestChannel);
  if Spread = 0 then
  begin
    Result.Saturation := 0;
    Result.Hue := GreyHue;
    Exit;
  end;
  if Result.Luminance <= HighestLuminance div 2 then
    Result.Saturation := (Spread * HighestSaturation + Sum div 2) div Sum
  else
    Result.Saturation := (Spread * HighestSaturation + (2 * HighestChannel - Sum) div 2) div
      (2 * HighestChannel - Sum);
  RedDelta := ((Highest - Red) * (HueSteps div 6) + Spread div 2) div Spread;
  GreenDelta := ((Highest - Green) * (HueSteps div 6) + Spread div 2) div Spread;
  BlueDelta := ((Highest - Blue) * (HueSteps div 6) + Spread div 2) div Spread;
  if Red = Highest then
    Result.Hue := BlueDelta - GreenDelta
  else if Green = Highest then
    Result.Hue := HueSteps div 3 + RedDelta - BlueDelta
  else
    Result.Hue := 2 * HueSteps div 3 + GreenDelta - RedDelta;
  while Result.Hue < 0 do
    Inc(Result.Hue, HueSteps);
  while Result.Hue >= HueSteps do
    Dec(Result.Hue, HueSteps);
  Result.Saturation := Within(Result.Saturation, 0, HighestSaturation);
end;

{ One channel's level (0 .. HighestLuminance) at Hue between the two
  magic levels. }
function HueLevel(Low, High, Hue: LongInt): LongInt;
begin
  if Hue < 0 then
    Inc(Hue, HueSteps);
  if Hue > HueSteps then
    Dec(Hue, HueSteps);
  if Hue < HueSteps div 6 then
    Result := Low + ((High - Low) * Hue + HueSteps div 12) div (HueSteps div 6)
  else if Hue < HueSteps div 2 then
    Result := High
  else if Hue < HueSteps * 2 div 3 then
    Result := Low + ((High - Low) * (HueSteps * 2 div 3 - Hue) + HueSteps div 12) div (HueSteps div 6)
  else
    Result := Low;
end;

function ChannelOf(Level: LongInt): Byte;
begin
  Result := Within((Level * HighestChannel + HighestLuminance div 2) div HighestLuminance, 0, HighestChannel);
end;

function HslToRgb(Hue, Saturation, Luminance: LongInt): TColor;
var
  High, Low: LongInt;
  Grey: Byte;
begin
  Hue := Within(Hue, 0, HueSteps - 1);
  Saturation := Within(Saturation, 0, HighestSaturation);
  Luminance := Within(Luminance, 0, HighestLuminance);
  if Saturation = 0 then
  begin
    Grey := ChannelOf(Luminance);
    Exit(RgbColor(Grey, Grey, Grey));
  end;
  if Luminance <= HighestLuminance div 2 then
    High := (Luminance * (HighestSaturation + Saturation) + HighestSaturation div 2) div HighestSaturation
  else
    High := Luminance + Saturation - (Luminance * Saturation + HighestSaturation div 2) div HighestSaturation;
  Low := 2 * Luminance - High;
  Result := RgbColor(ChannelOf(HueLevel(Low, High, Hue + HueSteps div 3)), ChannelOf(HueLevel(Low, High, Hue)),
    ChannelOf(HueLevel(Low, High, Hue - HueSteps div 3)));
end;

function HslColorToRgb(const Hsl: THslColor): TColor;
begin
  Result := HslToRgb(Hsl.Hue, Hsl.Saturation, Hsl.Luminance);
end;

end.
