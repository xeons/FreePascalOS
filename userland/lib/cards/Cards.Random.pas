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
  A small random number generator of the games' own (xorshift64*), so a
  deal can be made again from its seed (a game number, a test) and is
  the same on every system. Seeded from the clock for ordinary play.
}
unit Cards.Random;

{$mode objfpc}
{$H+}

interface

type
  TCardRandom = record
    State: QWord;
  end;

{ Starts the generator from Seed (any value, 0 included). }
procedure SeedRandom(out Generator: TCardRandom; Seed: QWord);
{ A seed from the time of day and the time since the system started. }
function ClockSeed: QWord;
function NextRandom(var Generator: TCardRandom): QWord;
{ A number from 0 to Limit - 1 (0 when Limit is 0). }
function RandomBelow(var Generator: TCardRandom; Limit: LongWord): LongWord;
{ A number from 0 (included) to 1 (excluded). }
function RandomFraction(var Generator: TCardRandom): Double;

implementation

uses
  SysUtils;

const
  { Any odd constant mixes a zero seed into a usable state. }
  SeedMixer = QWord($9E3779B97F4A7C15);
  OutputMultiplier = QWord($2545F4914F6CDD1D);

procedure SeedRandom(out Generator: TCardRandom; Seed: QWord);
begin
  {$push}{$q-}{$r-}
  Generator.State := (Seed xor SeedMixer) * OutputMultiplier;
  {$pop}
  if Generator.State = 0 then
    Generator.State := SeedMixer;
end;

function ClockSeed: QWord;
begin
  {$push}{$q-}{$r-}
  Result := QWord(Trunc(Now * 86400000.0)) * 1000003 + GetTickCount64;
  {$pop}
end;

function NextRandom(var Generator: TCardRandom): QWord;
var
  Value: QWord;
begin
  Value := Generator.State;
  Value := Value xor (Value shr 12);
  Value := Value xor (Value shl 25);
  Value := Value xor (Value shr 27);
  Generator.State := Value;
  {$push}{$q-}{$r-}
  Result := Value * OutputMultiplier;
  {$pop}
end;

function RandomBelow(var Generator: TCardRandom; Limit: LongWord): LongWord;
begin
  if Limit = 0 then
    Exit(0);
  Result := LongWord((NextRandom(Generator) shr 32) mod Limit);
end;

function RandomFraction(var Generator: TCardRandom): Double;
begin
  Result := (NextRandom(Generator) shr 11) / 9007199254740992.0;
end;

end.
