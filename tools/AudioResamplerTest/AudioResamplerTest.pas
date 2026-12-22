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
  Host test of the mixer's sample rate converter and volume curve
  (make audio-resampler-test), measured rather than looked at:

  - equal rates pass every frame through unchanged (bit-exact);
  - a full scale (0 dBFS) tone at 1, 8, 15 and 18 kHz from 8 to 192 kHz
    into 48 kHz comes out at its level: within 0.5 dB wherever the tone
    is below 85% of the lower Nyquist frequency (18 kHz from 44.1 kHz);
    each level is printed;
  - what must not come through does not: the image of 21 kHz at 44.1
    kHz (23.1 kHz) and 30 kHz at 96 kHz folding to 18 kHz, both below
    -55 dB;
  - a steady level comes out at the same level (unity gain), and a
    stream that runs dry lets its filter tail out, then stops;
  - the volume curve: 100% 0 dB, 80% -5.81 dB, 50% -18.06 dB, the
    amplitudes, and amplifier steps (an HD Audio codec's 0.75 dB steps
    with 0 dB at the top, and one with 0 dB in the middle).

  Prints every failed check and exits with 1 if there was one.
}
program AudioResamplerTest;

{$mode objfpc}

uses
  SysUtils,
  Math,
  Io.AudioResampler,
  Io.AudioVolume;

type
  TSamples = array of Double;

const
  OutputRate = 48000;
  FullScale = 32767 * 65536;

var
  Failures: Integer = 0;

procedure Check(Condition: Boolean; const What: string);
begin
  if not Condition then
  begin
    WriteLn('AUDIO RESAMPLER TEST: failed: ', What);
    Inc(Failures);
  end;
end;

{ Converts Count input frames of a sine at Hertz (both channels; the
  right at half amplitude) and returns the left output. }
function ConvertTone(InputRate: LongWord; Hertz, Amplitude: Double; Count: Integer): TSamples;
var
  Resampler: TAudioResampler;
  Index: Integer;
  Value: LongInt;
  Left: LongInt;
  Right: LongInt;
  Produced: Integer;
begin
  ResetResampler(Resampler, InputRate, OutputRate);
  Result := nil;
  SetLength(Result, Int64(Count) * OutputRate div InputRate + 1);
  Produced := 0;
  Index := 0;
  while Produced < Length(Result) do
  begin
    while ResamplerWantsFrame(Resampler) and (Index < Count) do
    begin
      Value := Round(Amplitude * Sin(2 * Pi * Hertz * Index / InputRate));
      ResamplerPutFrame(Resampler, Value, Value div 2, True);
      Inc(Index);
    end;
    if ResamplerWantsFrame(Resampler) then
      Break;
    ResamplerTakeFrame(Resampler, Left, Right);
    Result[Produced] := Left;
    Inc(Produced);
  end;
  SetLength(Result, Produced);
end;

{ The amplitude at Hertz over the middle half of Samples (at the output
  rate), by correlation with a sine and a cosine. }
function LevelAt(const Samples: TSamples; Hertz: Double): Double;
var
  First: Integer;
  Last: Integer;
  Index: Integer;
  SineSum: Double;
  CosineSum: Double;
begin
  First := Length(Samples) div 4;
  Last := Length(Samples) * 3 div 4;
  SineSum := 0;
  CosineSum := 0;
  for Index := First to Last - 1 do
  begin
    SineSum := SineSum + Samples[Index] * Sin(2 * Pi * Hertz * Index / OutputRate);
    CosineSum := CosineSum + Samples[Index] * Cos(2 * Pi * Hertz * Index / OutputRate);
  end;
  Result := 2 * Sqrt(Sqr(SineSum) + Sqr(CosineSum)) / (Last - First);
end;

function Decibels(Level, Reference: Double): Double;
begin
  Result := 20 * Log10(Max(Level, 1e-9) / Reference);
end;

procedure CheckPassthrough;
var
  Resampler: TAudioResampler;
  Index: Integer;
  Left: LongInt;
  Right: LongInt;
  Wanted: array[0..9999] of LongInt;
  Exact: Boolean;
begin
  ResetResampler(Resampler, OutputRate, OutputRate);
  RandSeed := 7;
  for Index := Low(Wanted) to High(Wanted) do
    Wanted[Index] := LongInt(Random($7FFFFFFF)) - $40000000;
  Exact := True;
  for Index := Low(Wanted) to High(Wanted) do
  begin
    if not ResamplerWantsFrame(Resampler) then
      Exact := False;
    ResamplerPutFrame(Resampler, Wanted[Index], -Wanted[Index], True);
    if ResamplerWantsFrame(Resampler) then
      Exact := False;
    ResamplerTakeFrame(Resampler, Left, Right);
    if (Left <> Wanted[Index]) or (Right <> -Wanted[Index]) then
      Exact := False;
  end;
  Check(Exact, 'equal rates pass every frame through unchanged, one in for one out');
end;

procedure CheckResponse;
const
  Rates: array[0..8] of LongWord = (8000, 11025, 16000, 22050, 32000, 44100, 88200, 96000, 192000);
  Tones: array[0..3] of Double = (1000, 8000, 15000, 18000);
var
  RateIndex: Integer;
  ToneIndex: Integer;
  Rate: LongWord;
  Limit: Double;
  Level: Double;
  Line: string;
begin
  WriteLn('Level out of a 0 dBFS tone, dB (input rate: 1, 8, 15, 18 kHz):');
  for RateIndex := Low(Rates) to High(Rates) do
  begin
    Rate := Rates[RateIndex];
    Limit := 0.85 * Min(Rate, OutputRate) / 2;
    Line := Format('  %6d Hz:', [Rate]);
    for ToneIndex := Low(Tones) to High(Tones) do
    begin
      if Tones[ToneIndex] >= Min(Rate, OutputRate) / 2 then
      begin
        Line := Line + '       -';
        Continue;
      end;
      Level := Decibels(LevelAt(ConvertTone(Rate, Tones[ToneIndex], FullScale, Rate div 10),
        Tones[ToneIndex]), FullScale);
      Line := Line + Format(' %7.2f', [Level]);
      if Tones[ToneIndex] <= Limit then
        Check(Abs(Level) <= 0.5, Format('%.0f Hz from %d Hz comes out at %.2f dB', [Tones[ToneIndex], Rate, Level]));
    end;
    WriteLn(Line);
  end;
end;

procedure CheckRejection;
var
  Level: Double;
begin
  Level := Decibels(LevelAt(ConvertTone(44100, 21000, FullScale, 4410), 44100 - 21000), FullScale);
  WriteLn(Format('Image of 21 kHz at 44.1 kHz (23.1 kHz): %.1f dB', [Level]));
  Check(Level < -55, Format('the image of 21 kHz at 44.1 kHz is %.1f dB', [Level]));
  Level := Decibels(LevelAt(ConvertTone(96000, 30000, FullScale, 9600), 18000), FullScale);
  WriteLn(Format('30 kHz at 96 kHz folded to 18 kHz: %.1f dB', [Level]));
  Check(Level < -55, Format('30 kHz at 96 kHz folds to 18 kHz at %.1f dB', [Level]));
end;

procedure CheckSteadyLevelAndTail;
var
  Resampler: TAudioResampler;
  Put: Integer;
  Produced: Integer;
  Left: LongInt;
  Right: LongInt;
  Worst: Int64;
begin
  ResetResampler(Resampler, 44100, OutputRate);
  Put := 0;
  Produced := 0;
  Worst := 0;
  while Put < 4410 do
  begin
    while ResamplerWantsFrame(Resampler) and (Put < 4410) do
    begin
      ResamplerPutFrame(Resampler, 1000000000, -1000000000, True);
      Inc(Put);
    end;
    if ResamplerWantsFrame(Resampler) then
      Break;
    ResamplerTakeFrame(Resampler, Left, Right);
    Inc(Produced);
    { After the filter's start (the silence before the first frame). }
    if Produced > 100 then
      Worst := Max(Worst, Max(Abs(Int64(Left) - 1000000000), Abs(Int64(Right) + 1000000000)));
  end;
  Check(Worst < 200000, Format('a steady level comes out within %d of itself (2e-4)', [Worst]));
  { Dry: silence lets the tail out, then nothing more is wanted. }
  while True do
  begin
    while ResamplerWantsFrame(Resampler) and ResamplerHasSoundLeft(Resampler) do
      ResamplerPutFrame(Resampler, 0, 0, False);
    if ResamplerWantsFrame(Resampler) then
      Break;
    ResamplerTakeFrame(Resampler, Left, Right);
    Inc(Produced);
  end;
  Check(Abs(Produced - (4410 * 48000 div 44100 + 24 * 48000 div 44100)) <= 2,
    Format('4410 frames at 44.1 kHz and their tail make %d frames at 48 kHz', [Produced]));
  Check(Abs(Left) < 100000, 'the tail ends in silence');
  Check(not ResamplerHasSoundLeft(Resampler), 'nothing is left after the tail');
end;

procedure CheckVolume;
begin
  Check(VolumeMillibels(100) = 0, '100% is 0 dB');
  Check(VolumeMillibels(80) = -581, '80% is -5.81 dB');
  Check(VolumeMillibels(50) = -1806, '50% is -18.06 dB');
  Check(VolumeMillibels(150) = 0, 'above 100% is 100%');
  Check(VolumeAmplitude(100) = 65536, 'the amplitude at 100% is unity');
  Check(VolumeAmplitude(50) = 8192, 'the amplitude at 50% is an eighth');
  { Realtek's DAC: 88 steps of 0.75 dB, 0 dB at the top (87). }
  Check(AmplifierStepFor(100, 87, 87, 75) = 87, '100% is the 0 dB step');
  Check(AmplifierStepFor(80, 87, 87, 75) = 79, '80% is 8 steps below it');
  Check(AmplifierStepFor(1, 87, 87, 75) = 0, 'the quietest is the lowest step');
  { 0 dB in the middle (gain above it): 100% stays at 0 dB. }
  Check(AmplifierStepFor(100, 127, 90, 25) = 90, 'gain above 0 dB is not used');
  Check(AmplifierStepFor(90, 127, 90, 25) = 79, '90% is -2.75 dB in quarter decibels');
end;

begin
  CheckPassthrough;
  CheckResponse;
  CheckRejection;
  CheckSteadyLevelAndTail;
  CheckVolume;
  if Failures > 0 then
  begin
    WriteLn('audio-resampler-test: ', Failures, ' checks failed');
    Halt(1);
  end;
  WriteLn('audio-resampler-test: all checks passed');
end.
