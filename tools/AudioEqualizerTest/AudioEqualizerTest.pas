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
  Host test of the output equalizer (make audio-equalizer-test): the
  kernel's fixed-point biquads (Io.AudioEqualizer) measured against the
  floating point design they came from (libaudio's
  Audio.EqualizerDesign), with overflow and range checks on:

  - every built-in preset, and bands at the ends of the range (20 Hz,
    18 kHz, Q 10, +-15 dB), quantized as the kernel gets them: a tone at
    40 frequencies from 20 Hz to 20 kHz comes out within 0.1 dB of the
    designed response (the limiter off), at -12 dBFS and at -60 dBFS;
  - off, and on with nothing to do, is bit for bit;
  - every preset is accepted, an unstable band and a preamp over +12 dB
    are not; presets and the text form read back as written;
  - eight streams at full scale (a square wave and noise) through ten
    +15 dB bands and +12 dB of preamp do not overflow, and with the
    limiter on no sample passes the ceiling; the limiter lets a quiet
    tone through unchanged once it has recovered;
  - silence stays silence (the error feedback adds nothing).

  Prints every failed check and exits with 1 if there was one.
}
program AudioEqualizerTest;

{$mode objfpc}{$H+}

uses
  SysUtils,
  Math,
  Abi.SystemCalls,
  Io.AudioEqualizer,
  Audio.EqualizerDesign,
  Audio.EqualizerPresets;

const
  Rate = 48000;
  BlockFrames = 1024;
  SampleFullScale = 32767.0;

var
  Failures: Integer = 0;

procedure Check(Condition: Boolean; const What: string);
begin
  if not Condition then
  begin
    WriteLn('FAIL: ', What);
    Inc(Failures);
  end;
end;

function KernelOf(const Settings: TEqualizerSettings; Limiter: Boolean): TAbiAudioEqualizer;
var
  Fine: Boolean;
begin
  Fine := KernelEqualizer(Settings, AudioRouteSpeaker, Result);
  Check(Fine, 'the bands quantize');
  if not Limiter then
    Result.Flags := Result.Flags and not AudioEqualizerLimiter;
end;

{ The level of a tone at Frequency through the kernel's equalizer, in dB
  (relative to the input), each channel measured. }
function MeasuredResponse(constref Kernel: TAbiAudioEqualizer; Frequency, Level: Double; out Right: Double): Double;
var
  State: TAudioEqualizerState;
  Mix: array[0..2 * BlockFrames - 1] of Int64;
  Amplitude: Double;
  SettleFrames, MeasureFrames, Frame, Done, Count, Index: Integer;
  Phase, Sample: Double;
  SumSine, SumCosine, SumSineRight, SumCosineRight: Double;
  InSine, InCosine, InSineRight, InCosineRight: Double;
  Input, InputRight: Double;
  Value: Double;
begin
  FillChar(State, SizeOf(State), 0);
  LoadAudioEqualizer(State, Kernel);
  ResetAudioEqualizer(State);
  Amplitude := SampleFullScale * Power(10, Level / 20);
  SettleFrames := 48000;
  { A whole number of cycles, about a second of them. }
  MeasureFrames := Round(Max(1, Round(Frequency)) * Rate / Frequency);
  SumSine := 0;
  SumCosine := 0;
  SumSineRight := 0;
  SumCosineRight := 0;
  InSine := 0;
  InCosine := 0;
  InSineRight := 0;
  InCosineRight := 0;
  Done := 0;
  while Done < SettleFrames + MeasureFrames do
  begin
    Count := BlockFrames;
    if Done + Count > SettleFrames + MeasureFrames then
      Count := SettleFrames + MeasureFrames - Done;
    for Index := 0 to Count - 1 do
    begin
      Frame := Done + Index;
      Phase := 2 * Pi * Frequency * Frame / Rate;
      Sample := Round(Amplitude * Sin(Phase));
      Mix[Index * 2] := Round(Sample) * 65536;
      if Frame >= SettleFrames then
      begin
        InSine := InSine + Sample * Sin(Phase);
        InCosine := InCosine + Sample * Cos(Phase);
      end;
      Sample := Round(Amplitude * Cos(Phase));
      Mix[Index * 2 + 1] := Round(Sample) * 65536;
      if Frame >= SettleFrames then
      begin
        InSineRight := InSineRight + Sample * Sin(Phase);
        InCosineRight := InCosineRight + Sample * Cos(Phase);
      end;
    end;
    RunAudioEqualizer(State, @Mix[0], Count);
    for Index := 0 to Count - 1 do
    begin
      Frame := Done + Index;
      if Frame < SettleFrames then
        Continue;
      Phase := 2 * Pi * Frequency * Frame / Rate;
      Value := Mix[Index * 2] / 65536;
      SumSine := SumSine + Value * Sin(Phase);
      SumCosine := SumCosine + Value * Cos(Phase);
      Value := Mix[Index * 2 + 1] / 65536;
      SumSineRight := SumSineRight + Value * Sin(Phase);
      SumCosineRight := SumCosineRight + Value * Cos(Phase);
    end;
    Inc(Done, Count);
  end;
  { Against the tone that went in (its samples rounded). }
  Input := Sqrt(Sqr(InSine) + Sqr(InCosine));
  InputRight := Sqrt(Sqr(InSineRight) + Sqr(InCosineRight));
  Result := 20 * Log10(Sqrt(Sqr(SumSine) + Sqr(SumCosine)) / Input);
  Right := 20 * Log10(Sqrt(Sqr(SumSineRight) + Sqr(SumCosineRight)) / InputRight);
end;

procedure CheckResponse(const Name: string; const Settings: TEqualizerSettings; Level: Double);
var
  Kernel: TAbiAudioEqualizer;
  Step: Integer;
  Frequency, Expected, Measured, Right, Worst: Double;
begin
  Kernel := KernelOf(Settings, False);
  Worst := 0;
  for Step := 0 to 39 do
  begin
    Frequency := 20 * Power(1000, Step / 39);
    if Frequency > 20000 then
      Frequency := 20000;
    Expected := EqualizerResponse(Settings, Frequency);
    if Expected < -40 then
      Continue;
    Measured := MeasuredResponse(Kernel, Frequency, Level, Right);
    if Abs(Measured - Expected) > Worst then
      Worst := Abs(Measured - Expected);
    if Abs(Right - Expected) > Worst then
      Worst := Abs(Right - Expected);
    Check(Abs(Measured - Expected) <= 0.1, Format('%s at %.0f dBFS, %.0f Hz: %.3f dB, designed %.3f',
      [Name, Level, Frequency, Measured, Expected]));
    Check(Abs(Right - Expected) <= 0.1, Format('%s right at %.0f dBFS, %.0f Hz: %.3f dB, designed %.3f',
      [Name, Level, Frequency, Right, Expected]));
  end;
  WriteLn(Format('  %-24s %4.0f dBFS: within %.4f dB of the design', [Name, Level, Worst]));
end;

procedure CheckPresets;
var
  Index: Integer;
  Settings: TEqualizerSettings;
  Kernel: TAbiAudioEqualizer;
  Again: TEqualizerSettings;
begin
  WriteLn('presets measured against their design:');
  for Index := 0 to BuiltInPresetCount - 1 do
  begin
    Check(FindBuiltInPreset(BuiltInPresetName(Index), Settings), 'preset ' + BuiltInPresetName(Index) + ' reads');
    Kernel := KernelOf(Settings, True);
    Check(AudioEqualizerSettingsValid(Kernel), 'preset ' + BuiltInPresetName(Index) + ' is accepted');
    Check(ParseEqualizerText(EqualizerText(Settings), Again) and (EqualizerText(Again) = EqualizerText(Settings)),
      'preset ' + BuiltInPresetName(Index) + ' reads back: ' + EqualizerText(Settings));
    if EqualizerPeak(Settings) > 0.5 then
      WriteLn(Format('  %s peaks at %.2f dB', [BuiltInPresetName(Index), EqualizerPeak(Settings)]));
    if Settings.Enabled then
    begin
      CheckResponse(BuiltInPresetName(Index), Settings, -12);
      CheckResponse(BuiltInPresetName(Index), Settings, -60);
    end;
  end;
end;

procedure CheckEdges;
var
  Settings: TEqualizerSettings;
begin
  WriteLn('bands at the ends of the range:');
  Settings := FlatEqualizer;
  Settings.Enabled := True;
  Settings.Preamp := -15;
  AddBand(Settings, MakeBand(BandPeaking, 20, 15, 2));
  AddBand(Settings, MakeBand(BandPeaking, 18000, -15, 10));
  AddBand(Settings, MakeBand(BandLowShelf, 40, -10, 0.71));
  AddBand(Settings, MakeBand(BandPeaking, 1000, 6, 10));
  CheckResponse('20 Hz to 18 kHz, Q 10', Settings, -12);
  CheckResponse('20 Hz to 18 kHz, Q 10', Settings, -60);
  Settings := FlatEqualizer;
  Settings.Enabled := True;
  AddBand(Settings, MakeBand(BandLowPass, 4000, 0, 0.71));
  AddBand(Settings, MakeBand(BandHighPass, 30, 0, 1.5));
  CheckResponse('low and high pass', Settings, -12);
end;

procedure FillNoise(var Mix: array of Int64; Streams: Integer; Frame: Integer);
var
  Index: Integer;
  Sample: Int64;
begin
  for Index := 0 to High(Mix) do
  begin
    if ((Frame + Index div 2) div 37) mod 2 = 0 then
      Sample := 32767
    else
      Sample := -32768;
    if Random(4) = 0 then
      Sample := Random(65536) - 32768;
    Mix[Index] := Sample * 65536 * Streams;
  end;
end;

procedure CheckTransparent;
var
  State: TAudioEqualizerState;
  Mix, Copy: array[0..2 * BlockFrames - 1] of Int64;
  Settings: TEqualizerSettings;
  Kernel: TAbiAudioEqualizer;
  Index: Integer;
  Same: Boolean;
begin
  WriteLn('off and flat are bit for bit');
  for Index := 0 to High(Mix) do
    Mix[Index] := Int64(Random(2147483647)) * 3 - 3000000000;
  Copy := Mix;
  FillChar(State, SizeOf(State), 0);
  Settings := FlatEqualizer;
  Kernel := KernelOf(Settings, True);
  LoadAudioEqualizer(State, Kernel);
  RunAudioEqualizer(State, @Mix[0], BlockFrames);
  Same := CompareMem(@Mix[0], @Copy[0], SizeOf(Mix));
  Check(Same, 'off changes nothing');
  Settings.Enabled := True;
  Kernel := KernelOf(Settings, False);
  LoadAudioEqualizer(State, Kernel);
  Check(not State.Active, 'on with nothing to do is not run');
  RunAudioEqualizer(State, @Mix[0], BlockFrames);
  Check(CompareMem(@Mix[0], @Copy[0], SizeOf(Mix)), 'on with nothing to do changes nothing');
end;

procedure CheckValidation;
var
  Kernel: TAbiAudioEqualizer;
  Settings: TEqualizerSettings;
begin
  WriteLn('what is not accepted');
  FindBuiltInPreset(FrameworkPresetName, Settings);
  Kernel := KernelOf(Settings, True);
  Check(AudioEqualizerSettingsValid(Kernel), 'the Framework preset is accepted');
  Kernel.Bands[1].A2 := 1 shl 28;
  Check(not AudioEqualizerSettingsValid(Kernel), 'a pole on the unit circle is refused');
  Kernel := KernelOf(Settings, True);
  Kernel.Bands[0].A1 := Kernel.Bands[0].A2 + (1 shl 28) + 1;
  Check(not AudioEqualizerSettingsValid(Kernel), 'A1 outside the triangle is refused');
  Kernel := KernelOf(Settings, True);
  Kernel.Preamp := 5 shl 24;
  Check(not AudioEqualizerSettingsValid(Kernel), 'a preamp over +12 dB is refused');
  Kernel := KernelOf(Settings, True);
  Kernel.BandCount := AudioEqualizerMaximumBands + 1;
  Check(not AudioEqualizerSettingsValid(Kernel), 'too many bands are refused');
  Kernel := KernelOf(Settings, True);
  Kernel.LimiterCeiling := 0;
  Check(not AudioEqualizerSettingsValid(Kernel), 'a ceiling of nothing is refused');
  Kernel := KernelOf(Settings, True);
  Kernel.Route := AudioRouteCount;
  Check(not AudioEqualizerSettingsValid(Kernel), 'an unknown route is refused');
  Check(not ParseEqualizerText('loud 3', Settings), 'nonsense text is refused');
  Check(not ParseEqualizerText('on 0 xx:1:2:3', Settings), 'an unknown band is refused');
  Check(DefaultPresetName(FrameworkLaptop16HardwareId, AudioRouteSpeaker) = FrameworkPresetName,
    'the Framework 16 speakers start with its preset');
  Check(DefaultPresetName(FrameworkLaptop16HardwareId, AudioRouteHeadphones) = FlatPresetName,
    'its headphones start flat');
  Check(DefaultPresetName(0, AudioRouteMain) = FlatPresetName, 'others start flat');
end;

procedure CheckOverload;
var
  State: TAudioEqualizerState;
  Mix: array[0..2 * BlockFrames - 1] of Int64;
  Settings: TEqualizerSettings;
  Kernel: TAbiAudioEqualizer;
  Block, Index: Integer;
  Peak: Int64;
  Ceiling: Int64;
  Frequency: Double;
begin
  WriteLn('overload: ten +15 dB bands, +12 dB preamp, eight full scale streams');
  Settings := FlatEqualizer;
  Settings.Enabled := True;
  Settings.Preamp := 12;
  Settings.Limiter := True;
  for Index := 0 to AudioEqualizerMaximumBands - 1 do
  begin
    Frequency := 25 * Power(2, Index);
    AddBand(Settings, MakeBand(BandPeaking, Frequency, 15, 0.5));
  end;
  Kernel := KernelOf(Settings, True);
  Check(AudioEqualizerSettingsValid(Kernel), 'the loudest equalizer is accepted');
  FillChar(State, SizeOf(State), 0);
  LoadAudioEqualizer(State, Kernel);
  ResetAudioEqualizer(State);
  Ceiling := Round(Kernel.LimiterCeiling / (1 shl 24) * 32767 * 65536) + 65536;
  Peak := 0;
  for Block := 0 to 200 do
  begin
    FillNoise(Mix, 8, Block * BlockFrames);
    RunAudioEqualizer(State, @Mix[0], BlockFrames);
    for Index := 0 to High(Mix) do
      if Abs(Mix[Index]) > Peak then
        Peak := Abs(Mix[Index]);
  end;
  Check(Peak <= Ceiling, Format('the limiter holds the peaks under the ceiling (%.4f of full scale)',
    [Peak / (32767.0 * 65536)]));
  Check(State.LimitedFrames > 0, 'the limiter worked');
  Kernel.Flags := Kernel.Flags and not AudioEqualizerLimiter;
  LoadAudioEqualizer(State, Kernel);
  for Block := 0 to 200 do
  begin
    FillNoise(Mix, 8, Block * BlockFrames);
    RunAudioEqualizer(State, @Mix[0], BlockFrames);
  end;
  WriteLn('  no overflow without the limiter either');
end;

procedure CheckLimiterRecovers;
var
  Settings: TEqualizerSettings;
  Kernel: TAbiAudioEqualizer;
  State: TAudioEqualizerState;
  Mix: array[0..2 * BlockFrames - 1] of Int64;
  Block, Index: Integer;
  Right, Level: Double;
begin
  WriteLn('the limiter lets a quiet tone through');
  FindBuiltInPreset('Bass boost', Settings);
  Kernel := KernelOf(Settings, True);
  FillChar(State, SizeOf(State), 0);
  LoadAudioEqualizer(State, Kernel);
  ResetAudioEqualizer(State);
  for Block := 0 to 20 do
  begin
    FillNoise(Mix, 4, Block * BlockFrames);
    RunAudioEqualizer(State, @Mix[0], BlockFrames);
  end;
  Check(State.LimiterGain < (Int64(1) shl LimiterGainShift), 'loud noise is limited');
  { MeasuredResponse starts from a fresh state: a quiet tone measured
    with the limiter on comes out as designed. }
  Level := MeasuredResponse(Kernel, 1000, -20, Right);
  Check(Abs(Level - EqualizerResponse(Settings, 1000)) <= 0.1,
    Format('a -20 dBFS tone with the limiter on: %.3f dB, designed %.3f', [Level, EqualizerResponse(Settings, 1000)]));
  for Index := 0 to 2 * BlockFrames - 1 do
    Mix[Index] := 0;
  for Block := 0 to 20 do
    RunAudioEqualizer(State, @Mix[0], BlockFrames);
  Check(State.LimiterGain >= (Int64(1) shl LimiterGainShift) - (Int64(1) shl 17), 'the gain recovers in silence');
end;

procedure CheckSilence;
var
  Settings: TEqualizerSettings;
  State: TAudioEqualizerState;
  Mix: array[0..2 * BlockFrames - 1] of Int64;
  Block, Index: Integer;
  Quiet: Boolean;
begin
  WriteLn('silence stays silence');
  FindBuiltInPreset(FrameworkPresetName, Settings);
  FillChar(State, SizeOf(State), 0);
  LoadAudioEqualizer(State, KernelOf(Settings, True));
  ResetAudioEqualizer(State);
  Quiet := True;
  for Block := 0 to 50 do
  begin
    FillChar(Mix, SizeOf(Mix), 0);
    RunAudioEqualizer(State, @Mix[0], BlockFrames);
    for Index := 0 to High(Mix) do
      if Mix[Index] <> 0 then
        Quiet := False;
  end;
  Check(Quiet, 'nothing in, nothing out');
end;

begin
  RandSeed := 1234;
  CheckTransparent;
  CheckValidation;
  CheckPresets;
  CheckEdges;
  CheckOverload;
  CheckLimiterRecovers;
  CheckSilence;
  if Failures > 0 then
  begin
    WriteLn(Failures, ' checks failed');
    Halt(1);
  end;
  WriteLn('audio equalizer: all checks passed');
end.
