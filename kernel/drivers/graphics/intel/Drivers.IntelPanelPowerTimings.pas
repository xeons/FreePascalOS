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

  The delays and register fields follow Linux's
  drivers/gpu/drm/i915/display/intel_pps.c (intel_pps_readout_hw_state,
  pps_init_delays_vbt, pps_init_delays_spec, pps_init_delays,
  pps_init_registers, intel_num_pps, pps_initial_setup) and
  intel_pps_regs.h:

  Copyright 2020 Intel Corporation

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
  The eDP panel power sequencer of Broxton and Gemini Lake, its pure
  part (docs/architecture/intel-graphics-gen9.md, "Panel power and
  backlight"). There are two sequencers (PP_STATUS at C7200h + 100h n,
  the PCH's PPS base); the VBT's backlight controller names the one the
  panel uses. Its delays are the larger of what the registers hold and
  the VBT's, the eDP 1.3 limits when both are 0, in 100 us units; the
  backlight delays are programmed as 1 because the driver waits for them
  itself, and the power cycle delay (PP_CONTROL 8:4 on Broxton, in 100
  ms units plus one) rounds up to 100 ms. Tested on the host; the
  sequencing is Drivers.IntelPanelPower.
}
unit Drivers.IntelPanelPowerTimings;

{$mode objfpc}

interface

uses
  Drivers.IntelVbt;

const
  BroxtonPanelPowerSequencers = 2;
  PanelPowerStatusBase = $C7200;
  PanelPowerControlBase = $C7204;
  PanelPowerOnDelaysBase = $C7208;
  PanelPowerOffDelaysBase = $C720C;
  PanelPowerSequencerApart = $100;
  { PP_STATUS. }
  PanelPowerStatusOn = LongWord(1) shl 31;
  PanelPowerSequenceMask = LongWord(3) shl 28;
  PanelPowerCycleDelayActive = LongWord(1) shl 27;
  PanelPowerSequenceStateMask = $F;
  PanelPowerSequenceStateOnIdle = $8;
  PanelPowerSequenceStateOffIdle = $0;
  { PP_CONTROL. }
  PanelPowerCycleDelayShift = 4;
  PanelPowerCycleDelayMask = LongWord($1F) shl 4;
  PanelForceVdd = LongWord(1) shl 3;
  PanelBacklightEnable = LongWord(1) shl 2;
  PanelPowerReset = LongWord(1) shl 1;
  PanelPowerOn = LongWord(1) shl 0;
  { PP_ON_DELAYS / PP_OFF_DELAYS: 28:16 and 12:0. }
  PanelDelayHighShift = 16;
  PanelDelayFieldMask = $1FFF;
  { wait_panel_on / _off / _power_cycle: PP_STATUS masked and expected. }
  PanelIdleOnMask = PanelPowerStatusOn or PanelPowerSequenceMask or PanelPowerSequenceStateMask;
  PanelIdleOnValue = PanelPowerStatusOn or PanelPowerSequenceStateOnIdle;
  PanelIdleOffMask = PanelPowerStatusOn or PanelPowerSequenceMask;
  PanelIdleOffValue = 0;
  PanelIdleCycleMask = PanelPowerStatusOn or PanelPowerSequenceMask or PanelPowerCycleDelayActive or
    PanelPowerSequenceStateMask;
  PanelIdleCycleValue = PanelPowerSequenceStateOffIdle;

type
  { struct intel_pps_delays, in 100 us units. }
  TPanelPowerDelays = record
    PowerUp: LongWord;
    BacklightOn: LongWord;
    BacklightOff: LongWord;
    PowerDown: LongWord;
    PowerCycle: LongWord;
  end;

  { What the sequencer is programmed with and the waits the driver does
    itself (milliseconds). }
  TPanelPowerPlan = record
    Registers: TPanelPowerDelays;
    PowerUpMilliseconds: LongWord;
    BacklightOnMilliseconds: LongWord;
    BacklightOffMilliseconds: LongWord;
    PowerDownMilliseconds: LongWord;
    PowerCycleMilliseconds: LongWord;
  end;

{ intel_pps_readout_hw_state on Broxton: the delays the registers hold. }
procedure DecodePanelPowerRegisters(OnDelays, OffDelays, Control: LongWord; out Delays: TPanelPowerDelays);
{ pps_init_delays: the registers' and the VBT's delays combined. }
procedure PlanPanelPower(const Hardware: TPanelPowerDelays; const Vbt: TIntelPanelPowerSequence;
  out Plan: TPanelPowerPlan);
{ pps_init_registers: PP_ON_DELAYS, PP_OFF_DELAYS and PP_CONTROL's power
  cycle field (Broxton has no port select and no PP_DIVISOR). }
function PanelPowerOnDelaysValue(const Plan: TPanelPowerPlan): LongWord;
function PanelPowerOffDelaysValue(const Plan: TPanelPowerPlan): LongWord;
function PanelPowerCycleField(const Plan: TPanelPowerPlan): LongWord;
{ pps_initial_setup on Broxton: the VBT's backlight controller when it
  names one of the two sequencers, else -1 (the caller then looks for
  the one with the panel on, then VDD on, then takes 0). }
function PanelPowerSequencerFromVbt(const Vbt: TIntelVbt): LongInt;
{ A sequencer's register (one of the *Base offsets). }
function PanelPowerRegister(Base: LongWord; Sequencer: LongInt): LongWord;

implementation

uses
  Runtime.Memory;

function DivRoundUp(Value, Divisor: LongWord): LongWord;
begin
  Result := (Value + Divisor - 1) div Divisor;
end;

procedure DecodePanelPowerRegisters(OnDelays, OffDelays, Control: LongWord; out Delays: TPanelPowerDelays);
var
  Cycle: LongWord;
begin
  Delays.PowerUp := (OnDelays shr PanelDelayHighShift) and PanelDelayFieldMask;
  Delays.BacklightOn := OnDelays and PanelDelayFieldMask;
  Delays.BacklightOff := OffDelays and PanelDelayFieldMask;
  Delays.PowerDown := (OffDelays shr PanelDelayHighShift) and PanelDelayFieldMask;
  { The hardware wants the delay + 1 in 100 ms units. }
  Cycle := (Control and PanelPowerCycleDelayMask) shr PanelPowerCycleDelayShift;
  if Cycle <> 0 then
    Delays.PowerCycle := (Cycle - 1) * 1000
  else
    Delays.PowerCycle := 0;
end;

function Larger(First, Second: LongWord): LongWord;
begin
  if First > Second then
    Result := First
  else
    Result := Second;
end;

{ assign_final: the larger of the two, the spec's limit when both are 0. }
function Final(Hardware, Vbt, Spec: LongWord): LongWord;
begin
  Result := Larger(Hardware, Vbt);
  if Result = 0 then
    Result := Spec;
end;

procedure PlanPanelPower(const Hardware: TPanelPowerDelays; const Vbt: TIntelPanelPowerSequence;
  out Plan: TPanelPowerPlan);
var
  FromVbt: TPanelPowerDelays;
begin
  ZeroMemory(@FromVbt, SizeOf(FromVbt));
  { pps_init_delays_vbt: used when any of its delays is set. }
  if Vbt.Valid and ((Vbt.PowerUpToAux <> 0) or (Vbt.BacklightOnDelay <> 0) or (Vbt.BacklightOffDelay <> 0) or
     (Vbt.PowerDownDelay <> 0) or (Vbt.PowerCycleDelay <> 0)) then
  begin
    FromVbt.PowerUp := Vbt.PowerUpToAux;
    FromVbt.BacklightOn := Vbt.BacklightOnDelay;
    FromVbt.BacklightOff := Vbt.BacklightOffDelay;
    FromVbt.PowerDown := Vbt.PowerDownDelay;
    FromVbt.PowerCycle := Vbt.PowerCycleDelay;
  end;
  { pps_init_delays_spec: the eDP 1.3 upper limits (T1+T3 210 ms, T8 and
    T9 50 ms, T10 500 ms, T11+T12 510 ms). }
  Plan.Registers.PowerUp := Final(Hardware.PowerUp, FromVbt.PowerUp, (10 + 200) * 10);
  Plan.Registers.BacklightOn := Final(Hardware.BacklightOn, FromVbt.BacklightOn, 50 * 10);
  Plan.Registers.BacklightOff := Final(Hardware.BacklightOff, FromVbt.BacklightOff, 50 * 10);
  Plan.Registers.PowerDown := Final(Hardware.PowerDown, FromVbt.PowerDown, 500 * 10);
  Plan.Registers.PowerCycle := Final(Hardware.PowerCycle, FromVbt.PowerCycle, (10 + 500) * 10);
  Plan.PowerUpMilliseconds := DivRoundUp(Plan.Registers.PowerUp, 10);
  Plan.BacklightOnMilliseconds := DivRoundUp(Plan.Registers.BacklightOn, 10);
  Plan.BacklightOffMilliseconds := DivRoundUp(Plan.Registers.BacklightOff, 10);
  Plan.PowerDownMilliseconds := DivRoundUp(Plan.Registers.PowerDown, 10);
  Plan.PowerCycleMilliseconds := DivRoundUp(Plan.Registers.PowerCycle, 10);
  { The driver waits for the backlight delays itself; the power cycle
    delay has a 100 ms granularity. }
  Plan.Registers.BacklightOn := 1;
  Plan.Registers.BacklightOff := 1;
  Plan.Registers.PowerCycle := DivRoundUp(Plan.Registers.PowerCycle, 1000) * 1000;
end;

function PanelPowerOnDelaysValue(const Plan: TPanelPowerPlan): LongWord;
begin
  Result := ((Plan.Registers.PowerUp and PanelDelayFieldMask) shl PanelDelayHighShift) or
    (Plan.Registers.BacklightOn and PanelDelayFieldMask);
end;

function PanelPowerOffDelaysValue(const Plan: TPanelPowerPlan): LongWord;
begin
  Result := ((Plan.Registers.PowerDown and PanelDelayFieldMask) shl PanelDelayHighShift) or
    (Plan.Registers.BacklightOff and PanelDelayFieldMask);
end;

function PanelPowerCycleField(const Plan: TPanelPowerPlan): LongWord;
begin
  Result := ((DivRoundUp(Plan.Registers.PowerCycle, 1000) + 1) shl PanelPowerCycleDelayShift) and
    PanelPowerCycleDelayMask;
end;

function PanelPowerSequencerFromVbt(const Vbt: TIntelVbt): LongInt;
begin
  if not Vbt.Backlight.Present or (Vbt.Backlight.Controller >= BroxtonPanelPowerSequencers) then
    Exit(-1);
  Result := Vbt.Backlight.Controller;
end;

function PanelPowerRegister(Base: LongWord; Sequencer: LongInt): LongWord;
begin
  Result := Base + LongWord(Sequencer) * PanelPowerSequencerApart;
end;

end.
