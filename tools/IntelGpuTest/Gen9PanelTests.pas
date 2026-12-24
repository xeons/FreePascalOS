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
  The Gen9 LP eDP panel and clock arithmetic
  (docs/architecture/intel-graphics-gen9.md, "Panel power and
  backlight", "CDCLK"): the panel power sequencer's delays from the
  registers, the VBT and the eDP limits (intel_pps.c), the BXT PWM
  backlight's period, minimum and levels (intel_backlight.c), and the
  CDCLK a mode needs (intel_cdclk.c). The expected values are worked
  out by hand from the Linux sources and the Asus E210MA's VBT
  (2000/120/2000/500/5000, 1 kHz, minimum 0).
}
unit Gen9PanelTests;

{$mode objfpc}

interface

procedure RunGen9PanelTests;

implementation

uses
  IntelTestSupport,
  Drivers.IntelVbt,
  Drivers.IntelPanelPowerTimings,
  Drivers.IntelGen9BacklightLevels,
  Drivers.IntelGen9Clocks;

procedure RunPanelPowerChecks;
var
  Sequence: TIntelPanelPowerSequence;
  Hardware: TPanelPowerDelays;
  Plan: TPanelPowerPlan;
  Vbt: TIntelVbt;
begin
  FillChar(Hardware, SizeOf(Hardware), 0);
  FillChar(Sequence, SizeOf(Sequence), 0);
  Sequence.Valid := True;
  Sequence.PowerUpToAux := 2000;
  Sequence.BacklightOnDelay := 120;
  Sequence.BacklightOffDelay := 2000;
  Sequence.PowerDownDelay := 500;
  Sequence.PowerCycleDelay := 5000;
  PlanPanelPower(Hardware, Sequence, Plan);
  Check((Plan.PowerUpMilliseconds = 200) and (Plan.BacklightOnMilliseconds = 12) and
    (Plan.BacklightOffMilliseconds = 200) and (Plan.PowerDownMilliseconds = 50) and
    (Plan.PowerCycleMilliseconds = 500), 'the Asus panel''s waits: 200, 12, 200, 50, 500 ms');
  CheckNumber(PanelPowerOnDelaysValue(Plan), $07D00001, 'PP_ON_DELAYS: power up 2000, backlight on 1');
  CheckNumber(PanelPowerOffDelaysValue(Plan), $01F40001, 'PP_OFF_DELAYS: power down 500, backlight off 1');
  CheckNumber(PanelPowerCycleField(Plan), 6 shl 4, 'BXT_POWER_CYCLE_DELAY: 500 ms in 100 ms + 1');
  DecodePanelPowerRegisters($07D00001, $01F40001, $67, Hardware);
  Check((Hardware.PowerUp = 2000) and (Hardware.BacklightOn = 1) and (Hardware.BacklightOff = 1) and
    (Hardware.PowerDown = 500) and (Hardware.PowerCycle = 5000), 'the registers read back as programmed');
  { A longer delay in the registers wins over the VBT's. }
  Hardware.PowerDown := 900;
  PlanPanelPower(Hardware, Sequence, Plan);
  CheckNumber(Plan.PowerDownMilliseconds, 90, 'the larger of the registers'' and the VBT''s');
  CheckNumber(Plan.BacklightOnMilliseconds, 12, 'the VBT''s backlight delay over the register''s 1');
  { Neither: the eDP 1.3 limits. }
  FillChar(Hardware, SizeOf(Hardware), 0);
  Sequence.Valid := False;
  PlanPanelPower(Hardware, Sequence, Plan);
  Check((Plan.PowerUpMilliseconds = 210) and (Plan.BacklightOnMilliseconds = 50) and
    (Plan.BacklightOffMilliseconds = 50) and (Plan.PowerDownMilliseconds = 500) and
    (Plan.PowerCycleMilliseconds = 510), 'the spec''s limits: 210, 50, 50, 500, 510 ms');
  CheckNumber(PanelPowerCycleField(Plan), 7 shl 4, '510 ms rounds up to 600 ms: field 7');
  DecodePanelPowerRegisters(0, 0, 0, Hardware);
  CheckNumber(Hardware.PowerCycle, 0, 'a power cycle field of 0 reads as no delay');
  FillChar(Vbt, SizeOf(Vbt), 0);
  Vbt.Backlight.Present := True;
  Vbt.Backlight.Controller := 1;
  CheckNumber(PanelPowerSequencerFromVbt(Vbt), 1, 'the VBT''s backlight controller 1 names sequencer 1');
  Vbt.Backlight.Controller := 0;
  CheckNumber(PanelPowerSequencerFromVbt(Vbt), 0, 'controller 0: sequencer 0');
  Vbt.Backlight.Present := False;
  CheckNumber(LongWord(PanelPowerSequencerFromVbt(Vbt) + 1), 0, 'no PWM backlight: the sequencer is looked for');
  CheckNumber(PanelPowerRegister(PanelPowerControlBase, 1), $C7304, 'PP_CONTROL(1)');
  CheckNumber(PanelPowerRegister(PanelPowerStatusBase, 0), $C7200, 'PP_STATUS(0)');
end;

procedure RunBacklightChecks;
begin
  CheckNumber(BroxtonPwmPeriod(1000), 19200, 'the Asus 1 kHz PWM: 19200 clocks of 19.2 MHz');
  CheckNumber(BroxtonPwmPeriod(0), 96000, 'no VBT frequency: 200 Hz');
  CheckNumber(BroxtonPwmPeriod(300), 64000, '300 Hz');
  CheckNumber(BroxtonPwmPeriod(7), 2742857, '7 Hz rounds to the closest');
  CheckNumber(BacklightMinimumFromVbt(0, 19200), 0, 'the Asus minimum 0');
  CheckNumber(BacklightMinimumFromVbt(10, 19200), 753, 'a VBT minimum of 10/255');
  CheckNumber(BacklightMinimumFromVbt(255, 19200), 4819, 'a VBT minimum over 64 is taken as 64');
  CheckNumber(BacklightDutyOfLevel(1000, 0, 19200), 19200, 'level 1000: the whole period');
  CheckNumber(BacklightDutyOfLevel(500, 0, 19200), 9600, 'level 500: half');
  CheckNumber(BacklightDutyOfLevel(1, 753, 19200), 753, 'a level under the minimum is the minimum');
  CheckNumber(BacklightDutyOfLevel(333, 0, 19200), 6394, 'level 333 rounds to the closest');
  CheckNumber(BacklightLevelOfDuty(9600, 0, 19200), 500, 'half the period is level 500');
  CheckNumber(BacklightLevelOfDuty(753, 753, 19200), 0, 'the minimum is level 0');
  CheckNumber(BacklightLevelOfDuty(19200, 753, 19200), 1000, 'the maximum is level 1000');
  CheckNumber(BacklightLevelOfDuty(30000, 0, 19200), 1000, 'a duty past the period is the top');
  CheckNumber(BroxtonBacklightRegister(BroxtonBacklightDuty, 1), $C8358, 'BXT_BLC_PWM_DUTY2');
  CheckNumber(BroxtonBacklightRegister(BroxtonBacklightControl, 0), $C8250, 'BXT_BLC_PWM_CTL1');
end;

procedure RunModeCdclkChecks;
var
  Target: LongWord;
begin
  { 1366x768 at 76.42 MHz: Gemini Lake runs two pixels a clock. }
  CheckNumber(Gen9PipeMinimumCdclk(True, 76420, False, True, 162000, 1), 38210, 'Gemini Lake 1366x768: 38.21 MHz');
  CheckNumber(Gen9CdclkAtLeast(True, 38210), 79200, 'so its lowest CDCLK, 79.2 MHz');
  CheckNumber(Gen9PipeMinimumCdclk(True, 148500, True, False, 0, 0), 192000, 'HDMI 1080p with audio: 2 x 96 MHz');
  CheckNumber(Gen9CdclkAtLeast(True, 192000), 316800, 'Gemini Lake: 316.8 MHz for it');
  CheckNumber(Gen9PipeMinimumCdclk(True, 148500, True, True, 540000, 4), 316800,
    'Gemini Lake DP HBR2 x4 with audio: WA #1145''s 316.8 MHz');
  CheckNumber(Gen9PipeMinimumCdclk(True, 148500, True, True, 540000, 2), 192000, 'HBR2 on two lanes: no workaround');
  CheckNumber(Gen9PipeMinimumCdclk(False, 148500, False, True, 270000, 4), 148500, 'Broxton 1080p: one pixel a clock');
  CheckNumber(Gen9CdclkAtLeast(False, 148500), 288000, 'Broxton: 288 MHz for it');
  CheckNumber(Gen9PipeMinimumCdclk(False, 148500, True, True, 540000, 4), 432000,
    'Broxton DP HBR2 x4 with audio: WA #1144''s 432 MHz');
  CheckNumber(Gen9CdclkAtLeast(False, 432000), 576000, 'Broxton: 576 MHz for it');
  CheckNumber(Gen9CdclkVco(False, 288000), 1152000, 'Broxton 288 MHz: the 1152 MHz VCO');
  { Lowering after a commit (bxt_modeset_calc_cdclk, post_plane_update). }
  Check(PlanGen9CdclkLowering(True, 316800, Gen9CdclkVco(True, 316800), 38210, 0, 1, Target) and (Target = 79200),
    'Gemini Lake, one pipe at 720p: down to 79.2 MHz by the CD2X divider');
  Check(not PlanGen9CdclkLowering(True, 316800, Gen9CdclkVco(True, 316800), 38210, 192000, 1, Target),
    'not while audio forces 2 x BCLK');
  Check(not PlanGen9CdclkLowering(True, 316800, Gen9CdclkVco(True, 316800), 38210, 0, 2, Target),
    'not with two pipes lit (Linux would re-set both)');
  Check(not PlanGen9CdclkLowering(False, 624000, Gen9CdclkVco(False, 624000), 148500, 0, 1, Target),
    'Broxton 624 to 288 MHz: another VCO, a pipe would go off');
  Check(PlanGen9CdclkLowering(False, 576000, Gen9CdclkVco(False, 576000), 148500, 0, 1, Target) and
    (Target = 288000), 'Broxton 576 to 288 MHz: the same VCO');
  Check(PlanGen9CdclkLowering(False, 624000, Gen9CdclkVco(False, 624000), 0, 0, 0, Target) and (Target = 144000),
    'no pipe lit: the lowest, on any VCO');
  Check(not PlanGen9CdclkLowering(True, 79200, Gen9CdclkVco(True, 79200), 0, 0, 0, Target), 'already lowest');
  CheckNumber(Gen9CdclkVco(False, 624000), 1248000, '624 MHz needs the other VCO');
  CheckNumber(Gen9PipeMinimumCdclk(False, 594000, False, False, 0, 0), 594000, '4K HDMI on Broxton');
  CheckNumber(Gen9CdclkAtLeast(False, 594000), 624000, 'Broxton: 624 MHz (the VCO change)');
end;

procedure RunGen9PanelTests;
begin
  RunPanelPowerChecks;
  RunBacklightChecks;
  RunModeCdclkChecks;
end;

end.
