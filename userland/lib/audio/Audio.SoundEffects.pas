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
  Sound effects made in code: short sounds described by a recipe and
  rendered to mono float samples, for games and notifications that
  should not need sound files.

  A recipe is one voice: a waveform (sine, square with a duty cycle,
  triangle, sawtooth, or noise whose value changes Frequency times a
  second, so it has a pitch of sorts), a pitch sliding from
  StartFrequency to EndFrequency (evenly in octaves), a vibrato, an
  arpeggio (the pitch stepping up by ArpeggioSemitones every
  ArpeggioSeconds), an envelope (Attack rising, Hold at full, Release
  falling away as the square of what is left) and a one-pole low-pass
  filter sliding from StartCutoff to EndCutoff (0: none). Delay puts it
  later in the sound. A sound is one or more recipes mixed
  (RenderSoundLayers): a laser's chirp, an explosion's noise with a low
  thump under it.

  Noise comes from a generator of its own seeded from the recipe, so
  the same recipe always makes the same samples. Plain arithmetic,
  tried on the host (tools/ArcadeTest).
}
unit Audio.SoundEffects;

{$mode objfpc}

interface

const
  SoundEffectRate = 48000;

type
  TWaveShape = (WaveSine, WaveSquare, WaveTriangle, WaveSawtooth, WaveNoise);

  TSoundRecipe = record
    Shape: TWaveShape;
    { Hz. }
    StartFrequency: Single;
    EndFrequency: Single;
    { Seconds. }
    Delay: Single;
    Attack: Single;
    Hold: Single;
    Release: Single;
    { 0 to 1. }
    Volume: Single;
    { The square's high part, 0.05 to 0.95. }
    DutyCycle: Single;
    { Hz, and semitones either way. }
    VibratoRate: Single;
    VibratoDepth: Single;
    { Every ArpeggioSeconds the pitch goes up ArpeggioSemitones (0: no
      arpeggio); ArpeggioSteps steps, then it starts again from the
      first (0: it keeps rising). }
    ArpeggioSeconds: Single;
    ArpeggioSemitones: Single;
    ArpeggioSteps: LongInt;
    { The low-pass filter's cutoff, Hz (0: no filter). }
    StartCutoff: Single;
    EndCutoff: Single;
    Seed: LongWord;
  end;

  TSoundRecipeArray = array of TSoundRecipe;
  TSoundSamples = array of Single;

{ A recipe of Shape with the pitch held at Frequency, no attack, no hold,
  Release seconds, volume 0.5, an even square, no filter. }
function SoundRecipe(Shape: TWaveShape; Frequency, Release: Single): TSoundRecipe;
{ The recipe's length in frames at Rate (its delay included). }
function RecipeFrames(const Recipe: TSoundRecipe; Rate: LongWord): LongInt;
{ Adds the recipe's sound into Samples (from its start), as far as it
  reaches. }
procedure MixRecipe(const Recipe: TSoundRecipe; Rate: LongWord; var Samples: TSoundSamples);
{ The layers mixed, as long as the longest, clipped to -1..1. }
function RenderSoundLayers(const Layers: array of TSoundRecipe; Rate: LongWord = SoundEffectRate): TSoundSamples;
function RenderSound(const Recipe: TSoundRecipe; Rate: LongWord = SoundEffectRate): TSoundSamples;
{ The largest sample, by size. }
function SoundPeak(const Samples: TSoundSamples): Single;

implementation

function SoundRecipe(Shape: TWaveShape; Frequency, Release: Single): TSoundRecipe;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.Shape := Shape;
  Result.StartFrequency := Frequency;
  Result.EndFrequency := Frequency;
  Result.Release := Release;
  Result.Volume := 0.5;
  Result.DutyCycle := 0.5;
  Result.Seed := 1;
end;

function RecipeFrames(const Recipe: TSoundRecipe; Rate: LongWord): LongInt;
var
  Seconds: Double;
begin
  Seconds := Recipe.Delay + Recipe.Attack + Recipe.Hold + Recipe.Release;
  if Seconds < 0 then
    Seconds := 0;
  Result := Round(Seconds * Rate);
end;

{ 0 to 1 at Time seconds into the voice. }
function EnvelopeAt(const Recipe: TSoundRecipe; Time: Double): Double;
var
  Left: Double;
begin
  if Time < Recipe.Attack then
    Exit(Time / Recipe.Attack);
  Time := Time - Recipe.Attack;
  if Time < Recipe.Hold then
    Exit(1);
  Time := Time - Recipe.Hold;
  if (Recipe.Release <= 0) or (Time >= Recipe.Release) then
    Exit(0);
  Left := 1 - Time / Recipe.Release;
  Result := Left * Left;
end;

{ Hz at Fraction (0 to 1) of the voice, Time seconds in. }
function FrequencyAt(const Recipe: TSoundRecipe; Fraction, Time: Double): Double;
var
  Semitones: Double;
  Step: LongInt;
begin
  if (Recipe.StartFrequency > 0) and (Recipe.EndFrequency > 0) then
    Result := Recipe.StartFrequency * Exp(Fraction * Ln(Recipe.EndFrequency / Recipe.StartFrequency))
  else
    Result := Recipe.StartFrequency + (Recipe.EndFrequency - Recipe.StartFrequency) * Fraction;
  Semitones := 0;
  if Recipe.ArpeggioSeconds > 0 then
  begin
    Step := Trunc(Time / Recipe.ArpeggioSeconds);
    if Recipe.ArpeggioSteps > 0 then
      Step := Step mod Recipe.ArpeggioSteps;
    Semitones := Step * Recipe.ArpeggioSemitones;
  end;
  if (Recipe.VibratoRate > 0) and (Recipe.VibratoDepth <> 0) then
    Semitones := Semitones + Recipe.VibratoDepth * Sin(2 * Pi * Recipe.VibratoRate * Time);
  if Semitones <> 0 then
    Result := Result * Exp(Semitones / 12 * Ln(2));
  if Result < 0 then
    Result := 0;
end;

function NextNoise(var State: LongWord): Double;
begin
  { xorshift32 }
  State := State xor (State shl 13);
  State := State xor (State shr 17);
  State := State xor (State shl 5);
  Result := (State / 4294967295.0) * 2 - 1;
end;

{ The waveform at Phase (0 to 1 of a period). }
function WaveAt(const Recipe: TSoundRecipe; Phase: Double): Double;
var
  Duty: Double;
begin
  case Recipe.Shape of
    WaveSine:
      Result := Sin(2 * Pi * Phase);
    WaveSquare:
      begin
        Duty := Recipe.DutyCycle;
        if Duty < 0.05 then
          Duty := 0.05;
        if Duty > 0.95 then
          Duty := 0.95;
        if Phase < Duty then
          Result := 1
        else
          Result := -1;
      end;
    WaveTriangle:
      if Phase < 0.5 then
        Result := 4 * Phase - 1
      else
        Result := 3 - 4 * Phase;
    WaveSawtooth:
      Result := 2 * Phase - 1;
  else
    Result := 0;
  end;
end;

procedure MixRecipe(const Recipe: TSoundRecipe; Rate: LongWord; var Samples: TSoundSamples);
var
  First: LongInt;
  Frames: LongInt;
  Frame: LongInt;
  Time: Double;
  Fraction: Double;
  Phase: Double;
  Value: Double;
  Filtered: Double;
  Cutoff: Double;
  Noise: Double;
  NoiseState: LongWord;
  Voiced: Double;
begin
  if Rate = 0 then
    Exit;
  First := Round(Recipe.Delay * Rate);
  Frames := RecipeFrames(Recipe, Rate) - First;
  if Frames <= 0 then
    Exit;
  NoiseState := Recipe.Seed;
  if NoiseState = 0 then
    NoiseState := $9E3779B9;
  Noise := NextNoise(NoiseState);
  Phase := 0;
  Filtered := 0;
  Voiced := Frames;
  for Frame := 0 to Frames - 1 do
  begin
    if First + Frame > High(Samples) then
      Break;
    Time := Frame / Rate;
    Fraction := Frame / Voiced;
    if Recipe.Shape = WaveNoise then
      Value := Noise
    else
      Value := WaveAt(Recipe, Phase);
    Phase := Phase + FrequencyAt(Recipe, Fraction, Time) / Rate;
    if Phase >= 1 then
    begin
      Phase := Phase - Trunc(Phase);
      if Recipe.Shape = WaveNoise then
        Noise := NextNoise(NoiseState);
    end;
    if Recipe.StartCutoff > 0 then
    begin
      Cutoff := Recipe.StartCutoff + (Recipe.EndCutoff - Recipe.StartCutoff) * Fraction;
      if Cutoff < 10 then
        Cutoff := 10;
      Filtered := Filtered + (1 - Exp(-2 * Pi * Cutoff / Rate)) * (Value - Filtered);
      Value := Filtered;
    end;
    Samples[First + Frame] := Samples[First + Frame] + Value * EnvelopeAt(Recipe, Time) * Recipe.Volume;
  end;
end;

function RenderSoundLayers(const Layers: array of TSoundRecipe; Rate: LongWord): TSoundSamples;
var
  Index: LongInt;
  Frames: LongInt;
  Longest: LongInt;
begin
  Result := nil;
  Longest := 0;
  for Index := 0 to High(Layers) do
  begin
    Frames := RecipeFrames(Layers[Index], Rate);
    if Frames > Longest then
      Longest := Frames;
  end;
  SetLength(Result, Longest);
  for Index := 0 to Longest - 1 do
    Result[Index] := 0;
  for Index := 0 to High(Layers) do
    MixRecipe(Layers[Index], Rate, Result);
  for Index := 0 to Longest - 1 do
    if Result[Index] > 1 then
      Result[Index] := 1
    else if Result[Index] < -1 then
      Result[Index] := -1;
end;

function RenderSound(const Recipe: TSoundRecipe; Rate: LongWord): TSoundSamples;
begin
  Result := RenderSoundLayers([Recipe], Rate);
end;

function SoundPeak(const Samples: TSoundSamples): Single;
var
  Index: LongInt;
begin
  Result := 0;
  for Index := 0 to High(Samples) do
    if Abs(Samples[Index]) > Result then
      Result := Abs(Samples[Index]);
end;

end.
