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
  The arithmetic of fades (Controls.Fades): a level from 0 to 255 that
  goes from where it was to a target over a duration, quickly at first
  and gently at the end (an ease out), so a part under the pointer
  brightens at once and settles softly.

  Built on nothing but the runtime, so it is checked on the host.
}
unit Controls.FadeLevels;

{$mode objfpc}

interface

const
  { Milliseconds a part takes to fade all the way to its hover look,
    and all the way back when the pointer leaves it; milliseconds
    between the frames of a fade. }
  HoverFadeInTime = 120;
  HoverFadeOutTime = 220;
  FadeFrameInterval = 16;

{ Whether a fade that began at Started and lasts Duration milliseconds
  is over at Now (a clock that went back ends it rather than freezing
  it). }
function FadeIsOver(Started, Now: QWord; Duration: LongWord): Boolean;
{ The level at Now of such a fade from StartLevel to Target (Target
  once it is over). }
function FadeLevelAt(StartLevel, Target: Byte; Started, Now: QWord; Duration: LongWord): Byte;
{ How long a fade from Level to Target lasts when going all the way
  lasts FullDuration: the share of the way it has to go. }
function FadeDurationFor(Level, Target: Byte; FullDuration: LongWord): LongWord;

implementation

function FadeIsOver(Started, Now: QWord; Duration: LongWord): Boolean;
begin
  Result := (Duration = 0) or (Now < Started) or (Now - Started >= Duration);
end;

function FadeLevelAt(StartLevel, Target: Byte; Started, Now: QWord; Duration: LongWord): Byte;
var
  Progress: Double;
  Remaining: Double;
  Eased: Double;
begin
  if FadeIsOver(Started, Now, Duration) then
    Exit(Target);
  Progress := (Now - Started) / Duration;
  { A cubic ease out: 1 - (1 - t)^3. }
  Remaining := 1 - Progress;
  Eased := 1 - Remaining * Remaining * Remaining;
  Result := Byte(Round(StartLevel + (LongInt(Target) - LongInt(StartLevel)) * Eased));
end;

function FadeDurationFor(Level, Target: Byte; FullDuration: LongWord): LongWord;
begin
  Result := LongWord((QWord(FullDuration) * LongWord(Abs(LongInt(Target) - LongInt(Level))) + 254) div 255);
end;

end.
