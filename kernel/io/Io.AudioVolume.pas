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
  The output volume's curve: what a volume in percent means, the same
  for every output whether its hardware or the mixer applies it.

  As PulseAudio and PipeWire map their sliders, the amplitude is the
  cube of the fraction: 100% is 0 dB (unity: the hardware's amplifier at
  its 0 dB step, or the samples untouched), 80% -5.8 dB, 50% -18 dB,
  10% -60 dB. A slider so mapped changes the loudness evenly along its
  length; one linear in the amplifier's steps (as the drivers had)
  leaves 80% at -13.5 dB on a codec with 64 dB of range. Drivers turn
  the millibels (hundredths of a decibel) into their amplifier's steps;
  the mixer scales by the amplitude for hardware without a volume.

  Pure arithmetic and a table: the host test (tools/AudioResamplerTest)
  checks it as it is.
}
unit Io.AudioVolume;

{$mode objfpc}

interface

{ The level of Percent (0-100; above is taken as 100) in millibels: 0
  at 100%, negative below. 0% is the quietest (-120 dB): callers mute. }
function VolumeMillibels(Percent: LongWord): LongInt;
{ The amplitude of Percent out of 65536 (65536 at 100%). }
function VolumeAmplitude(Percent: LongWord): LongWord;
{ The step of an amplifier with Steps + 1 steps of StepMillibels each,
  0 dB at ZeroStep, nearest to Percent's level (clamped to its range). }
function AmplifierStepFor(Percent: LongWord; Steps, ZeroStep, StepMillibels: LongWord): LongWord;

implementation

{$i Io.AudioVolumeCurve.inc}

function VolumeMillibels(Percent: LongWord): LongInt;
begin
  if Percent > 100 then
    Percent := 100;
  Result := VolumeCurveMillibels[Percent];
end;

function VolumeAmplitude(Percent: LongWord): LongWord;
begin
  if Percent > 100 then
    Percent := 100;
  Result := LongWord(QWord(Percent) * Percent * Percent * 65536 div 1000000);
end;

function AmplifierStepFor(Percent: LongWord; Steps, ZeroStep, StepMillibels: LongWord): LongWord;
var
  Millibels: LongInt;
  Offset: LongInt;
  Step: LongInt;
begin
  if StepMillibels = 0 then
    StepMillibels := 25;
  Millibels := VolumeMillibels(Percent);
  { Nearest step: the level is 0 or below, so round half away from 0. }
  Offset := -((-Millibels + LongInt(StepMillibels) div 2) div LongInt(StepMillibels));
  Step := LongInt(ZeroStep) + Offset;
  if Step < 0 then
    Step := 0;
  if Step > LongInt(Steps) then
    Step := LongInt(Steps);
  Result := LongWord(Step);
end;

end.
