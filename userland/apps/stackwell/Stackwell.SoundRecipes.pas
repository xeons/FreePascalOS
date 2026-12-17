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
  Stackwell's sounds as recipes (Audio.SoundEffects): soft wooden ticks
  for moving and turning, a muted knock when a piece settles, a glassy
  chime rising with the rows cleared, a bright run of notes for a new
  level and a clean well, a falling sigh when the well is full. Plain
  arithmetic, rendered on the host by the tests too.
}
unit Stackwell.SoundRecipes;

{$mode objfpc}
{$H+}

interface

uses
  Audio.SoundEffects;

type
  TStackwellSound = (SoundMove, SoundTurn, SoundRefused, SoundLock, SoundDrop, SoundHold, SoundClear1, SoundClear2,
    SoundClear3, SoundClear4, SoundLevel, SoundCleanWell, SoundOver);

function StackwellSoundLayers(Sound: TStackwellSound): TSoundRecipeArray;

implementation

function Tone(Shape: TWaveShape; StartHz, EndHz, Release, Volume: Single): TSoundRecipe;
begin
  Result := SoundRecipe(Shape, StartHz, Release);
  Result.EndFrequency := EndHz;
  Result.Volume := Volume;
  Result.Attack := 0.002;
end;

function Chime(Hz, Delay, Release, Volume: Single): TSoundRecipe;
begin
  Result := Tone(WaveTriangle, Hz, Hz, Release, Volume);
  Result.Delay := Delay;
  Result.VibratoRate := 6;
  Result.VibratoDepth := 0.08;
end;

function StackwellSoundLayers(Sound: TStackwellSound): TSoundRecipeArray;
var
  Knock: TSoundRecipe;
  Hiss: TSoundRecipe;
  Index: LongInt;
const
  { A pentatonic run from C6. }
  Run: array[0..4] of Single = (1046.5, 1174.7, 1318.5, 1568.0, 1760.0);
begin
  Result := nil;
  case Sound of
    SoundMove:
      Result := [Tone(WaveSquare, 900, 700, 0.025, 0.12)];
    SoundTurn:
      Result := [Tone(WaveTriangle, 620, 980, 0.05, 0.25)];
    SoundRefused:
      Result := [Tone(WaveSquare, 180, 160, 0.06, 0.12)];
    SoundLock:
      begin
        Knock := Tone(WaveSine, 220, 90, 0.09, 0.5);
        Hiss := Tone(WaveNoise, 3000, 800, 0.04, 0.12);
        Hiss.StartCutoff := 2500;
        Hiss.EndCutoff := 600;
        Result := [Knock, Hiss];
      end;
    SoundDrop:
      begin
        Hiss := Tone(WaveNoise, 6000, 1500, 0.12, 0.25);
        Hiss.StartCutoff := 6000;
        Hiss.EndCutoff := 700;
        Knock := Tone(WaveSine, 160, 60, 0.14, 0.6);
        Knock.Delay := 0.02;
        Result := [Hiss, Knock];
      end;
    SoundHold:
      Result := [Tone(WaveTriangle, 520, 390, 0.08, 0.3), Chime(780, 0.04, 0.08, 0.15)];
    SoundClear1:
      Result := [Chime(880, 0, 0.35, 0.3), Chime(1318.5, 0.05, 0.3, 0.15)];
    SoundClear2:
      Result := [Chime(988, 0, 0.4, 0.3), Chime(1480, 0.06, 0.35, 0.18)];
    SoundClear3:
      Result := [Chime(1108.7, 0, 0.45, 0.3), Chime(1661.2, 0.06, 0.4, 0.2), Chime(2217.5, 0.12, 0.35, 0.1)];
    SoundClear4:
      begin
        SetLength(Result, Length(Run));
        for Index := 0 to High(Run) do
          Result[Index] := Chime(Run[Index], Index * 0.05, 0.4, 0.22);
      end;
    SoundLevel:
      begin
        SetLength(Result, 4);
        for Index := 0 to 3 do
        begin
          Result[Index] := Tone(WaveSquare, Run[Index] / 2, Run[Index] / 2, 0.12, 0.14);
          Result[Index].DutyCycle := 0.25;
          Result[Index].Delay := Index * 0.07;
        end;
      end;
    SoundCleanWell:
      begin
        SetLength(Result, Length(Run) * 2);
        for Index := 0 to High(Run) do
        begin
          Result[Index] := Chime(Run[Index], Index * 0.06, 0.5, 0.2);
          Result[Index + Length(Run)] := Chime(Run[High(Run) - Index] * 2, 0.32 + Index * 0.06, 0.5, 0.12);
        end;
      end;
    SoundOver:
      begin
        Knock := Tone(WaveTriangle, 440, 110, 1.1, 0.35);
        Knock.VibratoRate := 5;
        Knock.VibratoDepth := 0.3;
        Hiss := Tone(WaveSine, 220, 55, 1.2, 0.3);
        Result := [Knock, Hiss];
      end;
  end;
end;

end.
