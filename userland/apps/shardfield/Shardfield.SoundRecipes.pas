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
  Shardfield's sounds as recipes (Audio.SoundEffects): a bright chirp
  for the gun, crunches of filtered noise for breaking rocks (deeper and
  longer the bigger the rock, with a thump under the largest), a clank
  for iron that holds, a warble for a hunter arriving and a sour zap for
  its shots, a long roar for a ship lost, a hum for the shield and pings
  when it is struck, rising runs of notes for pickups, spare ships and
  waves, and the engine's rumble. Plain arithmetic, rendered on the host
  by the tests too.
}
unit Shardfield.SoundRecipes;

{$mode objfpc}
{$H+}

interface

uses
  Audio.SoundEffects;

type
  TShardSound = (SoundFire, SoundRockHit, SoundBreakSmall, SoundBreakMedium, SoundBreakLarge, SoundHunterArrives,
    SoundHunterFire, SoundHunterHit, SoundHunterDown, SoundShipLost, SoundShipBack, SoundPickup, SoundExtraShip,
    SoundWaveStart, SoundShieldUp, SoundShieldHit, SoundGameOver, SoundThrust);

function ShardSoundLayers(Sound: TShardSound): TSoundRecipeArray;

implementation

function Tone(Shape: TWaveShape; StartHz, EndHz, Release, Volume: Single): TSoundRecipe;
begin
  Result := SoundRecipe(Shape, StartHz, Release);
  Result.EndFrequency := EndHz;
  Result.Volume := Volume;
  Result.Attack := 0.002;
end;

function Crunch(StartHz, EndHz, Cutoff, Release, Volume: Single; Seed: LongWord): TSoundRecipe;
begin
  Result := Tone(WaveNoise, StartHz, EndHz, Release, Volume);
  Result.StartCutoff := Cutoff;
  Result.EndCutoff := Cutoff / 6;
  Result.Seed := Seed;
end;

function Run(Shape: TWaveShape; const Notes: array of Single; Step, Release, Volume: Single): TSoundRecipeArray;
var
  Index: LongInt;
begin
  Result := nil;
  SetLength(Result, Length(Notes));
  for Index := 0 to High(Notes) do
  begin
    Result[Index] := Tone(Shape, Notes[Index], Notes[Index], Release, Volume);
    Result[Index].Delay := Index * Step;
    Result[Index].DutyCycle := 0.3;
  end;
end;

function ShardSoundLayers(Sound: TShardSound): TSoundRecipeArray;
var
  Layer: TSoundRecipe;
begin
  Result := nil;
  case Sound of
    SoundFire:
      begin
        Layer := Tone(WaveSquare, 1700, 520, 0.09, 0.16);
        Layer.DutyCycle := 0.25;
        Result := [Layer];
      end;
    SoundRockHit:
      Result := [Tone(WaveSquare, 330, 290, 0.07, 0.15), Crunch(5000, 3000, 4000, 0.05, 0.25, 7)];
    SoundBreakSmall:
      Result := [Crunch(5200, 1800, 5000, 0.16, 0.5, 11)];
    SoundBreakMedium:
      Result := [Crunch(3200, 700, 3000, 0.3, 0.6, 13)];
    SoundBreakLarge:
      Result := [Crunch(2200, 300, 2200, 0.6, 0.7, 17), Tone(WaveSine, 95, 38, 0.5, 0.6)];
    SoundHunterArrives:
      begin
        Layer := Tone(WaveTriangle, 300, 600, 0.7, 0.3);
        Layer.Attack := 0.15;
        Layer.VibratoRate := 9;
        Layer.VibratoDepth := 1.5;
        Result := [Layer];
      end;
    SoundHunterFire:
      Result := [Tone(WaveSawtooth, 900, 260, 0.14, 0.14)];
    SoundHunterHit:
      Result := [Tone(WaveSquare, 520, 470, 0.06, 0.15), Crunch(4000, 2000, 3500, 0.06, 0.2, 19)];
    SoundHunterDown:
      Result := [Crunch(2600, 400, 2600, 0.55, 0.6, 23), Tone(WaveSawtooth, 700, 90, 0.5, 0.2)];
    SoundShipLost:
      Result := [Crunch(1800, 120, 1800, 1.3, 0.8, 29), Tone(WaveSine, 70, 30, 1.0, 0.7)];
    SoundShipBack:
      begin
        Layer := Tone(WaveSine, 220, 880, 0.35, 0.3);
        Layer.Attack := 0.1;
        Result := [Layer];
      end;
    SoundPickup:
      Result := Run(WaveSquare, [660, 880, 1320], 0.05, 0.09, 0.14);
    SoundExtraShip:
      Result := Run(WaveSquare, [523.3, 659.3, 784, 1046.5, 1318.5, 1568], 0.06, 0.12, 0.13);
    SoundWaveStart:
      begin
        Result := Run(WaveTriangle, [392, 587.3], 0.16, 0.5, 0.3);
        Result[1].VibratoRate := 5;
        Result[1].VibratoDepth := 0.15;
      end;
    SoundShieldUp:
      begin
        Layer := Tone(WaveSine, 180, 360, 0.25, 0.28);
        Layer.Attack := 0.05;
        Layer.VibratoRate := 14;
        Layer.VibratoDepth := 0.4;
        Result := [Layer];
      end;
    SoundShieldHit:
      Result := [Tone(WaveTriangle, 1500, 1100, 0.18, 0.3), Tone(WaveSine, 260, 200, 0.15, 0.3)];
    SoundGameOver:
      begin
        Result := Run(WaveTriangle, [392, 329.6, 261.6, 196], 0.28, 0.5, 0.3);
        Result[3].Release := 1.2;
      end;
    SoundThrust:
      begin
        Layer := Crunch(900, 700, 700, 0.14, 0.18, 31);
        Layer.Attack := 0.03;
        Result := [Layer];
      end;
  end;
end;

end.
