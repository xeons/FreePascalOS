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
  An output's equalizer: what the mixer runs on the sum of the streams
  before the output's volume (Io.AudioOutput), in integer arithmetic
  (the kernel uses no floating point).

  User space designs the bands (libaudio's Audio.EqualizerDesign: the
  Audio EQ Cookbook's peaking, shelving and pass filters) and hands
  down their coefficients in Q28 (TAbiAudioEqualizer). Here each band
  is a biquad in direct form I on samples with 12 fractional bits (full
  scale is 32767 * 4096), its products summed in 64 bits with the
  rounding error of the last sample fed back (so the low bands keep
  their precision); every value is held within 8 times full scale
  (+18 dBFS). With |A1| < 2 and |A2| < 1 (stable) and the B's under 8
  (Q28 in 32 bits) a band's sum stays under 27 * 2^58, inside 64 bits
  whatever the input. A preamp (at most +12 dB) comes first, a peak limiter
  last: when a frame's louder channel would pass the ceiling the gain
  drops at once to hold it there, then recovers with a time constant
  of 2048 frames (43 ms), the two channels sharing it.

  Off (no AudioEqualizerEnabled), or on with nothing to do (no bands,
  the preamp at 0 dB, no limiter), the samples are not touched: Flat
  is bit for bit. Plain Pascal (tools/AudioEqualizerTest).
}
unit Io.AudioEqualizer;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls;

const
  { The mixer's sum: a sample times this. }
  EqualizerMixScale = 65536;
  { The equalizer's own samples: 12 fractional bits. }
  EqualizerSampleShift = 12;
  EqualizerFullScale = 32767 * 4096;
  { 8 times full scale. }
  EqualizerSampleLimit = Int64(1) shl 30;
  { The limiter's gain is Q30. }
  LimiterGainShift = 30;
  LimiterReleaseShift = 11;

type
  TEqualizerChannelHistory = record
    X1, X2, Y1, Y2: Int64;
    { The part of the last sum below the output's precision. }
    Error: Int64;
  end;

  TEqualizerBandState = record
    B0, B1, B2, A1, A2: Int64;
    History: array[0..1] of TEqualizerChannelHistory;
  end;

  TAudioEqualizerState = record
    Settings: TAbiAudioEqualizer;
    Bands: array[0..AudioEqualizerMaximumBands - 1] of TEqualizerBandState;
    LimiterGain: Int64;
    { Full scale times the ceiling, in the equalizer's samples. }
    LimiterCeiling: Int64;
    { Something to do: enabled, and bands, a preamp or a limiter. }
    Active: Boolean;
    { Frames the limiter lowered (for the tests and the log). }
    LimitedFrames: QWord;
  end;

{ Whether Settings may be used: the route, the band count, every band
  stable (|A2| < 1 and |A1| < 1 + A2), the preamp at most +12 dB and a
  limiter's ceiling above 0 and at most full scale. }
function AudioEqualizerSettingsValid(constref Settings: TAbiAudioEqualizer): Boolean;
{ Takes Settings (valid ones) into State, keeping the bands' history
  where the band was there before (a change while playing does not
  click). }
procedure LoadAudioEqualizer(var State: TAudioEqualizerState; constref Settings: TAbiAudioEqualizer);
{ Forgets the history (the output starts playing again). }
procedure ResetAudioEqualizer(var State: TAudioEqualizerState);
{ Runs the equalizer over Frames stereo frames of the mixer's sum (each
  value a sample times EqualizerMixScale, interleaved), in place. }
procedure RunAudioEqualizer(var State: TAudioEqualizerState; Mix: PInt64; Frames: LongWord);

implementation

const
  CoefficientOne = Int64(1) shl AudioEqualizerCoefficientShift;
  GainOne = Int64(1) shl AudioEqualizerGainShift;
  { +12 dB. }
  PreampLimit = 4 * GainOne;

{ An arithmetic shift right (toward minus infinity), which shr on a
  signed value is not. }
function ShiftDown(Value: Int64; Count: LongInt): Int64; inline;
begin
  if Value >= 0 then
    Result := Value shr Count
  else
    Result := not ((not Value) shr Count);
end;

function Magnitude(Value: Int64): Int64; inline;
begin
  if Value < 0 then
    Result := -Value
  else
    Result := Value;
end;

function Bounded(Value: Int64): Int64; inline;
begin
  if Value > EqualizerSampleLimit then
    Result := EqualizerSampleLimit
  else if Value < -EqualizerSampleLimit then
    Result := -EqualizerSampleLimit
  else
    Result := Value;
end;

function BandStable(constref Band: TAbiAudioEqualizerBand): Boolean;
var
  A1, A2: Int64;
begin
  A1 := Band.A1;
  A2 := Band.A2;
  { The stability triangle: both poles inside the unit circle. }
  Result := (Magnitude(A2) < CoefficientOne) and (Magnitude(A1) < CoefficientOne + A2);
end;

function AudioEqualizerSettingsValid(constref Settings: TAbiAudioEqualizer): Boolean;
var
  Index: LongWord;
begin
  Result := False;
  if (Settings.Route >= AudioRouteCount) or (Settings.BandCount > AudioEqualizerMaximumBands) then
    Exit;
  if Int64(Settings.Preamp) > PreampLimit then
    Exit;
  if ((Settings.Flags and AudioEqualizerLimiter) <> 0) and
     ((Settings.LimiterCeiling = 0) or (Int64(Settings.LimiterCeiling) > GainOne)) then
    Exit;
  Index := 0;
  while Index < Settings.BandCount do
  begin
    if not BandStable(Settings.Bands[Index]) then
      Exit;
    Inc(Index);
  end;
  Result := True;
end;

procedure ClearHistory(var Band: TEqualizerBandState);
var
  Channel: Integer;
begin
  for Channel := 0 to 1 do
  begin
    Band.History[Channel].X1 := 0;
    Band.History[Channel].X2 := 0;
    Band.History[Channel].Y1 := 0;
    Band.History[Channel].Y2 := 0;
    Band.History[Channel].Error := 0;
  end;
end;

procedure ResetAudioEqualizer(var State: TAudioEqualizerState);
var
  Index: Integer;
begin
  for Index := 0 to AudioEqualizerMaximumBands - 1 do
    ClearHistory(State.Bands[Index]);
  State.LimiterGain := Int64(1) shl LimiterGainShift;
end;

procedure LoadAudioEqualizer(var State: TAudioEqualizerState; constref Settings: TAbiAudioEqualizer);
var
  Index: Integer;
  WasThere: LongWord;
begin
  WasThere := 0;
  if (State.Settings.Flags and AudioEqualizerEnabled) <> 0 then
    WasThere := State.Settings.BandCount;
  State.Settings := Settings;
  for Index := 0 to AudioEqualizerMaximumBands - 1 do
  begin
    State.Bands[Index].B0 := Settings.Bands[Index].B0;
    State.Bands[Index].B1 := Settings.Bands[Index].B1;
    State.Bands[Index].B2 := Settings.Bands[Index].B2;
    State.Bands[Index].A1 := Settings.Bands[Index].A1;
    State.Bands[Index].A2 := Settings.Bands[Index].A2;
    if LongWord(Index) >= WasThere then
      ClearHistory(State.Bands[Index]);
  end;
  if State.LimiterGain <= 0 then
    State.LimiterGain := Int64(1) shl LimiterGainShift;
  State.LimiterCeiling := Int64(Settings.LimiterCeiling) * EqualizerFullScale div GainOne;
  State.Active := ((Settings.Flags and AudioEqualizerEnabled) <> 0) and
    ((Settings.BandCount > 0) or (Int64(Settings.Preamp) <> GainOne) or
     ((Settings.Flags and AudioEqualizerLimiter) <> 0));
end;

{ One sample through one band (direct form I, the rounding error fed
  back). }
function RunBand(var Band: TEqualizerBandState; var History: TEqualizerChannelHistory; X: Int64): Int64; inline;
var
  Sum: Int64;
  Y: Int64;
begin
  Sum := Band.B0 * X + Band.B1 * History.X1 + Band.B2 * History.X2 - Band.A1 * History.Y1 -
    Band.A2 * History.Y2 + History.Error;
  Y := ShiftDown(Sum, AudioEqualizerCoefficientShift);
  History.Error := Sum - Y * CoefficientOne;
  if (Y > EqualizerSampleLimit) or (Y < -EqualizerSampleLimit) then
  begin
    Y := Bounded(Y);
    History.Error := 0;
  end;
  History.X2 := History.X1;
  History.X1 := X;
  History.Y2 := History.Y1;
  History.Y1 := Y;
  Result := Y;
end;

procedure RunAudioEqualizer(var State: TAudioEqualizerState; Mix: PInt64; Frames: LongWord);
var
  Frame: LongWord;
  Channel: Integer;
  Band: LongWord;
  Value: array[0..1] of Int64;
  Peak, Other: Int64;
  UsesPreamp: Boolean;
  UsesLimiter: Boolean;
  Preamp: Int64;
begin
  if not State.Active or (Frames = 0) then
    Exit;
  Preamp := State.Settings.Preamp;
  UsesPreamp := Preamp <> GainOne;
  UsesLimiter := (State.Settings.Flags and AudioEqualizerLimiter) <> 0;
  for Frame := 0 to Frames - 1 do { unsigned-loop: Frames = 0 left above }
  begin
    for Channel := 0 to 1 do
    begin
      Value[Channel] := Bounded(ShiftDown(Mix[Frame * 2 + LongWord(Channel)],
        16 - EqualizerSampleShift));
      if UsesPreamp then
        Value[Channel] := Bounded(ShiftDown(Value[Channel] * Preamp, AudioEqualizerGainShift));
      Band := 0;
      while Band < State.Settings.BandCount do
      begin
        Value[Channel] := RunBand(State.Bands[Band], State.Bands[Band].History[Channel], Value[Channel]);
        Inc(Band);
      end;
    end;
    if UsesLimiter then
    begin
      Peak := Magnitude(Value[0]);
      Other := Magnitude(Value[1]);
      if Other > Peak then
        Peak := Other;
      if ShiftDown(Peak * State.LimiterGain, LimiterGainShift) > State.LimiterCeiling then
      begin
        State.LimiterGain := (State.LimiterCeiling shl LimiterGainShift) div Peak;
        Inc(State.LimitedFrames);
      end;
      for Channel := 0 to 1 do
        Value[Channel] := ShiftDown(Value[Channel] * State.LimiterGain, LimiterGainShift);
      State.LimiterGain := State.LimiterGain +
        ShiftDown((Int64(1) shl LimiterGainShift) - State.LimiterGain, LimiterReleaseShift);
    end;
    for Channel := 0 to 1 do
      Mix[Frame * 2 + LongWord(Channel)] := Value[Channel] * (EqualizerMixScale shr EqualizerSampleShift);
  end;
end;

end.
