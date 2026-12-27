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

  The policy follows Linux's drivers/gpu/drm/i915/gt/intel_rps.c
  (rps_work's steps, gen6_rps_set_thresholds and rps_set_power's
  evaluation intervals, rps_limits, rps_pm_mask, __gen6_rps_get_freq_caps,
  intel_rps_park's step back) and intel_gt_clock_utils.c
  (intel_gt_ns_to_pm_interval):

  Copyright 2019 Intel Corporation

  Permission is hereby granted, free of charge, to any person obtaining a
  copy of this software and associated documentation files (the "Software"),
  to deal in the Software without restriction, including without limitation
  the rights to use, copy, modify, merge, publish, distribute, sublicense,
  and/or sell copies of the Software, and to permit persons to whom the
  Software is furnished to do so, subject to the following conditions:

  The above copyright notice and this permission notice (including the next
  paragraph) shall be included in all copies or substantial portions of the
  Software.

  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL
  THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
  FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS
  IN THE SOFTWARE.
}

{
  The GT frequency policy (docs/architecture/intel-graphics.md, "Power"), host-driven as
  i915 does without the GuC: frequencies in the hardware's units of
  50/3 MHz; the hardware averages busyness over an evaluation interval
  and raises an "up" or "down" threshold interrupt; each one steps the
  frequency (doubling the step while the direction holds), within soft
  limits the system's power profile sets: Performance keeps the floor at
  the efficient frequency (RP1) and the ceiling at RP0, Balanced runs
  RPn to RP0, Power saver caps the GT at RP1. Pure: tested on the host.
}
unit Drivers.IntelRpsPolicy;

{$mode objfpc}

interface

const
  { PM interrupt bits (GEN6_PM_RP_*: the low half of the identity, the
    high half of the GPM registers). }
  PmRpDownTimeout = 1 shl 6;
  PmRpUpThreshold = 1 shl 5;
  PmRpDownThreshold = 1 shl 4;
  PmRpUpEiExpired = 1 shl 2;
  PmRpsEvents = PmRpUpThreshold or PmRpDownThreshold;
  { The power modes (their evaluation intervals). }
  RpsLowPower = 0;
  RpsBetween = 1;
  RpsHighPower = 2;
  RpsUpThresholdPercent = 95;
  RpsDownThresholdPercent = 85;
  { The system's power profiles (Kernel.PerformancePolicy's values). }
  RpsProfilePerformance = 0;
  RpsProfileBalanced = 1;
  RpsProfilePowerSaver = 2;

type
  TIntelRps = record
    { From the fuses: RP0 (the highest), RP1 (efficient), RPn (the
      lowest), in 50/3 MHz units. }
    Rp0: LongInt;
    Rp1: LongInt;
    Rpn: LongInt;
    { The soft limits (the profile's) and the frequency wanted when busy
      (Current), the last written (Last, -1 none), the last step. }
    MinimumSoft: LongInt;
    MaximumSoft: LongInt;
    Current: LongInt;
    Last: LongInt;
    LastStep: LongInt;
    PowerMode: LongInt;
  end;

{ RP0, RP1 and RPn from GEN6_RP_STATE_CAP and GEN10_FREQ_INFO_REC (in
  50 MHz units there, scaled by 3). }
procedure DecodeRpsCaps(StateCap, FrequencyInfo: LongWord; out Rps: TIntelRps);
{ Gen9 LP's from BXT_RP_STATE_CAP: RP0 bits 23:16, RP1 15:8, RPn 7:0, in
  16.67 MHz units already (gen6_rps_get_freq_caps; RP1 is the efficient
  frequency, there is no pcode to ask). }
procedure DecodeGen9LowPowerRpsCaps(StateCap: LongWord; out Rps: TIntelRps);
{ MHz of a frequency in hardware units. }
function RpsMegahertz(Value: LongInt): LongWord;
{ The soft limits a power profile gives. }
procedure ApplyRpsProfile(var Rps: TIntelRps; Profile: LongWord);
{ The next frequency for the PM events (rps_work); updates the step. }
function NextRpsFrequency(var Rps: TIntelRps; Events: LongWord): LongInt;
{ The power mode for a new frequency Value (gen6_rps_set_thresholds). }
function NextRpsPowerMode(const Rps: TIntelRps; Value: LongInt): LongInt;
{ The evaluation intervals of a power mode, in microseconds. }
procedure RpsEvaluationIntervals(Mode: LongInt; out UpMicroseconds, DownMicroseconds: LongWord);
{ intel_gt_ns_to_pm_interval: nanoseconds as PM intervals (16 ticks of
  the command streamer's clock). }
function RpsPmInterval(Nanoseconds: QWord; ClockFrequency: LongWord): LongWord;
{ GEN6_RP_INTERRUPT_LIMITS for frequency Value. }
function RpsInterruptLimits(const Rps: TIntelRps; Value: LongInt): LongWord;
{ GEN6_PMINTRMSK for frequency Value (set bits masked). }
function RpsInterruptMask(const Rps: TIntelRps; Value: LongInt): LongWord;
{ GEN6_RPNSWREQ for Value (GEN9_FREQUENCY). }
function RpsRequest(Value: LongInt): LongWord;
{ intel_rps_park's step back of Current (the GT went idle). }
procedure NoteRpsPark(var Rps: TIntelRps);
{ Value clamped to the soft limits. }
function ClampRpsFrequency(const Rps: TIntelRps; Value: LongInt): LongInt;

implementation

const
  FrequencyScaler = 3;
  FrequencyMultiplier = 50;

procedure DecodeRpsCaps(StateCap, FrequencyInfo: LongWord; out Rps: TIntelRps);
begin
  Rps.Rp0 := LongInt(StateCap and $FF) * FrequencyScaler;
  Rps.Rp1 := LongInt((FrequencyInfo shr 8) and $FF) * FrequencyScaler;
  Rps.Rpn := LongInt((StateCap shr 16) and $FF) * FrequencyScaler;
  { A fuse that makes no sense: keep the order RP0 >= RP1 >= RPn. }
  if Rps.Rp1 > Rps.Rp0 then
    Rps.Rp1 := Rps.Rp0;
  if Rps.Rp1 < Rps.Rpn then
    Rps.Rp1 := Rps.Rpn;
  Rps.MinimumSoft := Rps.Rpn;
  Rps.MaximumSoft := Rps.Rp0;
  Rps.Current := Rps.Rp1;
  Rps.Last := -1;
  Rps.LastStep := 0;
  Rps.PowerMode := -1;
end;

procedure DecodeGen9LowPowerRpsCaps(StateCap: LongWord; out Rps: TIntelRps);
begin
  DecodeRpsCaps(0, 0, Rps);
  Rps.Rp0 := LongInt((StateCap shr 16) and $FF);
  Rps.Rp1 := LongInt((StateCap shr 8) and $FF);
  Rps.Rpn := LongInt(StateCap and $FF);
  Rps.MinimumSoft := Rps.Rpn;
  Rps.MaximumSoft := Rps.Rp0;
  Rps.Current := Rps.Rp1;
end;

function RpsMegahertz(Value: LongInt): LongWord;
begin
  if Value <= 0 then
    Exit(0);
  Result := (LongWord(Value) * FrequencyMultiplier + FrequencyScaler div 2) div FrequencyScaler;
end;

function ClampRpsFrequency(const Rps: TIntelRps; Value: LongInt): LongInt;
begin
  Result := Value;
  if Result > Rps.MaximumSoft then
    Result := Rps.MaximumSoft;
  if Result < Rps.MinimumSoft then
    Result := Rps.MinimumSoft;
end;

procedure ApplyRpsProfile(var Rps: TIntelRps; Profile: LongWord);
begin
  case Profile of
    RpsProfilePerformance:
      begin
        Rps.MinimumSoft := Rps.Rp1;
        Rps.MaximumSoft := Rps.Rp0;
      end;
    RpsProfilePowerSaver:
      begin
        Rps.MinimumSoft := Rps.Rpn;
        Rps.MaximumSoft := Rps.Rp1;
      end;
  else
    Rps.MinimumSoft := Rps.Rpn;
    Rps.MaximumSoft := Rps.Rp0;
  end;
  Rps.Current := ClampRpsFrequency(Rps, Rps.Current);
end;

function NextRpsFrequency(var Rps: TIntelRps; Events: LongWord): LongInt;
var
  Step: LongInt;
begin
  Step := Rps.LastStep;
  if (Events and PmRpUpThreshold) <> 0 then
  begin
    if Step > 0 then
      Step := Step * 2
    else
      Step := 1;
    if Rps.Current >= Rps.MaximumSoft then
      Step := 0;
  end
  else if (Events and PmRpDownTimeout) <> 0 then
  begin
    if Rps.Current > Rps.Rp1 then
      Rps.Current := Rps.Rp1
    else if Rps.Current > Rps.MinimumSoft then
      Rps.Current := Rps.MinimumSoft;
    Step := 0;
  end
  else if (Events and PmRpDownThreshold) <> 0 then
  begin
    if Step < 0 then
      Step := Step * 2
    else
      Step := -1;
    if Rps.Current <= Rps.MinimumSoft then
      Step := 0;
  end
  else
    Step := 0;
  Result := ClampRpsFrequency(Rps, Rps.Current + Step);
  Rps.LastStep := Step;
end;

function NextRpsPowerMode(const Rps: TIntelRps; Value: LongInt): LongInt;
begin
  Result := Rps.PowerMode;
  case Rps.PowerMode of
    RpsLowPower:
      if (Value > Rps.Rp1 + 1) and (Value > Rps.Current) then
        Result := RpsBetween;
    RpsBetween:
      if (Value <= Rps.Rp1) and (Value < Rps.Current) then
        Result := RpsLowPower
      else if (Value >= Rps.Rp0) and (Value > Rps.Current) then
        Result := RpsHighPower;
    RpsHighPower:
      if (Value < (Rps.Rp1 + Rps.Rp0) shr 1) and (Value < Rps.Current) then
        Result := RpsBetween;
  end;
  if Value <= Rps.MinimumSoft then
    Result := RpsLowPower;
  if Value >= Rps.MaximumSoft then
    Result := RpsHighPower;
end;

procedure RpsEvaluationIntervals(Mode: LongInt; out UpMicroseconds, DownMicroseconds: LongWord);
begin
  DownMicroseconds := 32000;
  case Mode of
    RpsLowPower: UpMicroseconds := 16000;
    RpsBetween: UpMicroseconds := 13000;
  else
    UpMicroseconds := 10000;
  end;
end;

function RpsPmInterval(Nanoseconds: QWord; ClockFrequency: LongWord): LongWord;
var
  Ticks: QWord;
begin
  Ticks := (Nanoseconds * ClockFrequency) div 1000000000;
  Result := LongWord((Ticks + 15) div 16);
end;

function RpsInterruptLimits(const Rps: TIntelRps; Value: LongInt): LongWord;
begin
  Result := LongWord(Rps.MaximumSoft) shl 23;
  if Value <= Rps.MinimumSoft then
    Result := Result or (LongWord(Rps.MinimumSoft) shl 14);
end;

function RpsInterruptMask(const Rps: TIntelRps; Value: LongInt): LongWord;
var
  Wanted: LongWord;
begin
  Wanted := 0;
  if Value > Rps.MinimumSoft then
    Wanted := Wanted or PmRpUpEiExpired or PmRpDownThreshold or PmRpDownTimeout;
  if Value < Rps.MaximumSoft then
    Wanted := Wanted or PmRpUpEiExpired or PmRpUpThreshold;
  Wanted := Wanted and PmRpsEvents;
  Result := not Wanted;
end;

function RpsRequest(Value: LongInt): LongWord;
begin
  Result := LongWord(Value) shl 23;
end;

procedure NoteRpsPark(var Rps: TIntelRps);
var
  Step: LongInt;
begin
  Step := Rps.LastStep;
  if Step < 0 then
    Step := Step * 2
  else
    Step := -2;
  Rps.LastStep := Step;
  Rps.Current := Rps.Current + Step;
  if Rps.Current < Rps.Rpn then
    Rps.Current := Rps.Rpn;
  if Rps.Current < Rps.Rp1 then
  begin
    Rps.Current := Rps.Rp1;
    Rps.LastStep := 0;
  end;
end;

end.
