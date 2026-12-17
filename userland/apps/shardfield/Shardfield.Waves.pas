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
  Shardfield's waves: what each one sends.

  Wave N brings 2 + N large rocks (at most 9), all stone at first;
  from wave 2 crystals take some of the places (one more every other
  wave), from wave 4 iron too. Every fifth wave is a storm instead: a
  swarm of 6 + N / 2 middle-sized rocks of every kind, with a hunter
  from the start. From wave 3 a hunter also comes now and then, sooner
  in later waves. Everything moves faster each wave, up to a little
  over twice the first wave's speed.
}
unit Shardfield.Waves;

{$mode objfpc}
{$H+}

interface

uses
  Shardfield.Entities;

const
  MaximumWaveRocks = 16;

type
  TWavePlan = record
    Number: LongInt;
    Storm: Boolean;
    RockCount: LongInt;
    Kinds: array[0..MaximumWaveRocks - 1] of TRockKind;
    Size: TRockSize;
    SpeedFactor: Double;
    { Seconds until the first hunter (0: none this wave). }
    HunterDelay: Double;
    { Seconds between hunters after the first. }
    HunterInterval: Double;
  end;

function PlanWave(Number: LongInt): TWavePlan;

implementation

function PlanWave(Number: LongInt): TWavePlan;
var
  Index: LongInt;
  Crystals: LongInt;
  Irons: LongInt;
begin
  if Number < 1 then
    Number := 1;
  Result.Number := Number;
  Result.Storm := (Number mod 5) = 0;
  Result.SpeedFactor := 1 + 0.07 * (Number - 1);
  if Result.SpeedFactor > 2.2 then
    Result.SpeedFactor := 2.2;
  Result.HunterDelay := 0;
  Result.HunterInterval := 0;
  if Number >= 3 then
  begin
    Result.HunterInterval := 26 - 1.5 * Number;
    if Result.HunterInterval < 11 then
      Result.HunterInterval := 11;
    Result.HunterDelay := Result.HunterInterval;
  end;
  if Result.Storm then
  begin
    Result.Size := 2;
    Result.RockCount := 6 + Number div 2;
    if Result.RockCount > MaximumWaveRocks then
      Result.RockCount := MaximumWaveRocks;
    for Index := 0 to Result.RockCount - 1 do
      Result.Kinds[Index] := TRockKind(Index mod 3);
    Result.HunterDelay := 3;
    if Result.HunterInterval = 0 then
      Result.HunterInterval := 20;
    Exit;
  end;
  Result.Size := 3;
  Result.RockCount := 2 + Number;
  if Result.RockCount > 9 then
    Result.RockCount := 9;
  Crystals := 0;
  if Number >= 2 then
    Crystals := 1 + (Number - 2) div 2;
  Irons := 0;
  if Number >= 4 then
    Irons := 1 + (Number - 4) div 2;
  for Index := 0 to Result.RockCount - 1 do
    Result.Kinds[Index] := RockStone;
  { Iron from the end, crystals before it; a stone always stays. }
  Index := Result.RockCount - 1;
  while (Irons > 0) and (Index > 0) do
  begin
    Result.Kinds[Index] := RockIron;
    Dec(Irons);
    Dec(Index);
  end;
  while (Crystals > 0) and (Index > 0) do
  begin
    Result.Kinds[Index] := RockCrystal;
    Dec(Crystals);
    Dec(Index);
  end;
end;

end.
