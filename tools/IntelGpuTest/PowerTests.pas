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

{ The GT's power on the host: which forcewake domain registers need, and
  the frequency policy (fuses, steps, power modes, intervals, limits,
  masks, the power profiles, parking). }
unit PowerTests;

{$mode objfpc}

interface

procedure RunPowerTests;

implementation

uses
  Drivers.IntelForcewakeRanges,
  Drivers.IntelRpsPolicy,
  IntelTestSupport;

procedure RunForcewakeRangeTests;
begin
  CheckNumber(ForcewakeMaskOf($0D84), 0, 'the render ack register is always on');
  CheckNumber(ForcewakeMaskOf($2030), ForcewakeMaskRender, 'RCS RING_TAIL: render');
  CheckNumber(ForcewakeMaskOf($2358), ForcewakeMaskRender, 'the render timestamp: render');
  CheckNumber(ForcewakeMaskOf($22030), ForcewakeMaskGt, 'BCS RING_TAIL: GT');
  CheckNumber(ForcewakeMaskOf($4800), ForcewakeMaskGt, 'GEN12_PAT_INDEX: GT');
  CheckNumber(ForcewakeMaskOf($A008), ForcewakeMaskGt, 'GEN6_RPNSWREQ: GT');
  CheckNumber(ForcewakeMaskOf($A090), ForcewakeMaskGt, 'GEN6_RC_CONTROL: GT');
  CheckNumber(ForcewakeMaskOf($E18C), ForcewakeMaskRender, 'GEN10_SAMPLER_MODE: render');
  CheckNumber(ForcewakeMaskOf($1C0030), ForcewakeMaskVideo0, 'VCS0 RING_TAIL: vdbox0');
  CheckNumber(ForcewakeMaskOf($1D0030), ForcewakeMaskVideo2, 'VCS2 RING_TAIL: vdbox2');
  CheckNumber(ForcewakeMaskOf($1C8030), ForcewakeMaskVideoEnhancement0, 'VECS0 RING_TAIL: vebox0');
  CheckNumber(ForcewakeMaskOf($190010), 0, 'the master interrupt: none');
  CheckNumber(ForcewakeMaskOf($1381B4), 0, 'GEN12_RPSTAT1: none');
  CheckNumber(ForcewakeMaskOf($145998), 0, 'GEN6_RP_STATE_CAP (MCHBAR mirror): none');
  CheckNumber(ForcewakeMaskOf($70180), 0, 'a display plane: none');
  CheckNumber(ForcewakeMaskOf($1E0000), 0, 'past the table: none');
end;

procedure RunRpsTests;
var
  Rps: TIntelRps;
  Next: LongInt;
begin
  { ADL-P's fuses: RP0 29 (1450 MHz), RPn 2 (100 MHz); RP1 6 (300 MHz). }
  DecodeRpsCaps($0002001D, $00000600, Rps);
  CheckNumber(Rps.Rp0, 87, 'RP0 scaled by 3');
  CheckNumber(Rps.Rp1, 18, 'RP1 from FREQ_INFO_REC');
  CheckNumber(Rps.Rpn, 6, 'RPn');
  CheckNumber(RpsMegahertz(Rps.Rp0), 1450, 'RP0 in MHz');
  CheckNumber(RpsMegahertz(Rps.Rp1), 300, 'RP1 in MHz');
  CheckNumber(RpsMegahertz(Rps.Rpn), 100, 'RPn in MHz');
  CheckNumber(RpsMegahertz(1), 17, 'one unit is 50/3 MHz, rounded');
  CheckNumber(RpsRequest(87), $2B800000, 'GEN9_FREQUENCY(RP0)');
  { intel_gt_ns_to_pm_interval at 19.2 MHz. }
  CheckNumber(RpsPmInterval(16000 * 1000, 19200000), 19200, 'the low power up interval');
  CheckNumber(RpsPmInterval(QWord(16000) * 95 * 10, 19200000), 18240, 'its 95% threshold');
  CheckNumber(RpsPmInterval(32000 * 1000, 19200000), 38400, 'the down interval');
  { Steps: up doubles, down doubles, a turn starts at one. }
  Rps.Current := 18;
  Rps.LastStep := 0;
  Next := NextRpsFrequency(Rps, PmRpUpThreshold);
  CheckNumber(Next, 19, 'the first step up is one');
  Rps.Current := Next;
  Next := NextRpsFrequency(Rps, PmRpUpThreshold);
  CheckNumber(Next, 21, 'the next doubles');
  Rps.Current := Next;
  Next := NextRpsFrequency(Rps, PmRpDownThreshold);
  CheckNumber(Next, 20, 'a turn down steps one');
  Rps.Current := Next;
  Next := NextRpsFrequency(Rps, PmRpDownThreshold);
  CheckNumber(Next, 18, 'then two');
  Rps.Current := 87;
  Rps.LastStep := 4;
  CheckNumber(NextRpsFrequency(Rps, PmRpUpThreshold), 87, 'no step past the soft maximum');
  CheckNumber(Rps.LastStep, 0, 'the step is reset at the maximum');
  Rps.Current := 30;
  CheckNumber(NextRpsFrequency(Rps, 0), 30, 'no event, no change');
  { Power modes. }
  Rps.PowerMode := RpsLowPower;
  Rps.Current := 18;
  CheckNumber(NextRpsPowerMode(Rps, 25), RpsBetween, 'above RP1 + 1 and rising: between');
  Rps.PowerMode := RpsBetween;
  CheckNumber(NextRpsPowerMode(Rps, 87), RpsHighPower, 'at the maximum: high power');
  CheckNumber(NextRpsPowerMode(Rps, 6), RpsLowPower, 'at the minimum: low power');
  { Limits and masks. }
  CheckNumber(RpsInterruptLimits(Rps, 30), $2B800000, 'limits above the minimum: the maximum only');
  CheckNumber(RpsInterruptLimits(Rps, 6), $2B800000 or (6 shl 14), 'at the minimum: the minimum too');
  Check(RpsInterruptMask(Rps, 30) = LongWord(not LongWord($30)), 'between the limits: up and down unmasked');
  Check(RpsInterruptMask(Rps, 87) = LongWord(not LongWord($10)), 'at the maximum: only down');
  Check(RpsInterruptMask(Rps, 6) = LongWord(not LongWord($20)), 'at the minimum: only up');
  { Profiles. }
  ApplyRpsProfile(Rps, RpsProfilePowerSaver);
  CheckNumber(Rps.MaximumSoft, 18, 'power saver caps the GT at RP1');
  CheckNumber(Rps.MinimumSoft, 6, 'power saver keeps RPn as the floor');
  ApplyRpsProfile(Rps, RpsProfilePerformance);
  CheckNumber(Rps.MinimumSoft, 18, 'performance keeps the floor at RP1');
  CheckNumber(Rps.MaximumSoft, 87, 'performance allows RP0');
  ApplyRpsProfile(Rps, RpsProfileBalanced);
  Check((Rps.MinimumSoft = 6) and (Rps.MaximumSoft = 87), 'balanced: RPn to RP0');
  { Parking steps back, not below RP1. }
  Rps.Current := 40;
  Rps.LastStep := 1;
  NoteRpsPark(Rps);
  CheckNumber(Rps.Current, 38, 'a park steps back two');
  Check(Rps.LastStep = -2, 'and remembers it');
  NoteRpsPark(Rps);
  CheckNumber(Rps.Current, 34, 'the next park doubles the step');
  Rps.Current := 19;
  Rps.LastStep := -8;
  NoteRpsPark(Rps);
  CheckNumber(Rps.Current, 18, 'never below RP1 after a park');
end;

procedure RunPowerTests;
begin
  RunForcewakeRangeTests;
  RunRpsTests;
end;

end.
