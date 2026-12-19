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
  A backlight's levels: the system's scale (0 to BacklightLevelScale,
  1000) and the firmware's own.

  ACPI's video outputs list their levels in _BCL: the level for AC
  power, the level for battery, then every level _BCM takes, in any
  order and possibly repeated. FirmwareLevelsFromList sorts and dedupes
  them; the system's scale is spread evenly over them (the Nth of K
  levels is N * 1000 / (K - 1)), as Linux's acpi_video does with its
  brightness indices, so each key press moves at least one level.

  StepBacklightLevel is what the brightness keys do: up or down by a
  tenth, to the next multiple of it; going down stops at the lowest
  step above off (BacklightLowestKeyLevel), so the keys never leave the
  panel black.

  Plain Pascal (the kernel's backlight, the desktop's keys and the host
  test tools/LaptopPlatformTest use it).
}
unit BacklightLevels;

{$mode objfpc}

interface

const
  BacklightScale = 1000;
  BacklightKeyStep = 100;
  BacklightLowestKeyLevel = 10;
  MaximumFirmwareLevels = 101;

type
  TFirmwareLevels = record
    Count: Integer;
    Levels: array[0..MaximumFirmwareLevels - 1] of LongWord;
  end;

{ The levels _BCM takes, from _BCL's elements (Elements[0] and [1] are
  the AC and battery defaults, left out); sorted, each once. }
procedure FirmwareLevelsFromList(const Elements: array of LongWord; Count: Integer; out Levels: TFirmwareLevels);
{ The firmware's level nearest Level (0 to BacklightScale). }
function FirmwareLevelOf(const Levels: TFirmwareLevels; Level: LongWord): LongWord;
{ The system's level of a firmware level (its nearest one's). }
function ScaleLevelOf(const Levels: TFirmwareLevels; FirmwareLevel: LongWord): LongWord;
{ Level after a brightness key: up or down by BacklightKeyStep. }
function StepBacklightLevel(Level: LongWord; Up: Boolean): LongWord;
{ Level as a 16-bit PWM duty (0-65535), for panel backlights. }
function SixteenBitLevelOf(Level: LongWord): Word;

implementation

procedure FirmwareLevelsFromList(const Elements: array of LongWord; Count: Integer; out Levels: TFirmwareLevels);
var
  Index: Integer;
  Place: Integer;
  Value: LongWord;
  Known: Boolean;
  Shift: Integer;
begin
  Levels.Count := 0;
  if Count > Length(Elements) then
    Count := Length(Elements);
  for Index := 2 to Count - 1 do
  begin
    Value := Elements[Index];
    Known := False;
    Place := 0;
    while Place < Levels.Count do
    begin
      if Levels.Levels[Place] = Value then
      begin
        Known := True;
        Break;
      end;
      if Levels.Levels[Place] > Value then
        Break;
      Inc(Place);
    end;
    if Known or (Levels.Count = MaximumFirmwareLevels) then
      Continue;
    for Shift := Levels.Count downto Place + 1 do
      Levels.Levels[Shift] := Levels.Levels[Shift - 1];
    Levels.Levels[Place] := Value;
    Inc(Levels.Count);
  end;
end;

function FirmwareLevelOf(const Levels: TFirmwareLevels; Level: LongWord): LongWord;
var
  Index: QWord;
begin
  if Levels.Count = 0 then
    Exit(0);
  if Level > BacklightScale then
    Level := BacklightScale;
  Index := (QWord(Level) * QWord(Levels.Count - 1) + BacklightScale div 2) div BacklightScale;
  Result := Levels.Levels[Index];
end;

function ScaleLevelOf(const Levels: TFirmwareLevels; FirmwareLevel: LongWord): LongWord;
var
  Index: Integer;
  Best: Integer;
  BestDistance: QWord;
  Distance: QWord;
begin
  if Levels.Count <= 1 then
    Exit(BacklightScale);
  Best := 0;
  BestDistance := High(QWord);
  for Index := 0 to Levels.Count - 1 do
  begin
    if Levels.Levels[Index] > FirmwareLevel then
      Distance := Levels.Levels[Index] - FirmwareLevel
    else
      Distance := FirmwareLevel - Levels.Levels[Index];
    if Distance < BestDistance then
    begin
      BestDistance := Distance;
      Best := Index;
    end;
  end;
  Result := LongWord(QWord(Best) * BacklightScale div QWord(Levels.Count - 1));
end;

function StepBacklightLevel(Level: LongWord; Up: Boolean): LongWord;
begin
  if Level > BacklightScale then
    Level := BacklightScale;
  if Up then
  begin
    Result := (Level div BacklightKeyStep + 1) * BacklightKeyStep;
    if Result > BacklightScale then
      Result := BacklightScale;
  end
  else
  begin
    if Level <= BacklightKeyStep then
      Exit(BacklightLowestKeyLevel);
    Result := ((Level + BacklightKeyStep - 1) div BacklightKeyStep - 1) * BacklightKeyStep;
  end;
end;

function SixteenBitLevelOf(Level: LongWord): Word;
begin
  if Level >= BacklightScale then
    Exit($FFFF);
  Result := Word(QWord(Level) * $FFFF div BacklightScale);
end;

end.
