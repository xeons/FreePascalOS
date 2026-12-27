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

  The port PLL arithmetic follows Linux's drivers/gpu/drm/i915/display/
  intel_dpll_mgr.c (bxt_dp_clk_val, bxt_ddi_dp_pll_dividers,
  bxt_ddi_set_dpll_hw_state, bxt_ddi_pll_get_freq), intel_dpll.c
  (intel_limits_bxt, chv_calc_dpll_params, chv_find_best_dpll,
  intel_pll_is_valid, vlv_PLL_is_optimal) and bxt_dpio_phy_regs.h:

  Copyright 2006-2016, 2020, 2023 Intel Corporation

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
  The port PLLs of Broxton and Gemini Lake, their pure part
  (docs/architecture/intel-graphics-gen9.md, "Mode setting"): one PLL per
  DDI port, in the port's DPIO PHY, on a 100 MHz reference. The VCO is
  ref x m1 x m2 / n (m2 a 22-bit binary fraction), the port clock the VCO
  / (p1 x p2 x 5). DisplayPort rates come from a fixed table, HDMI's
  from a search; the register values (PORT_PLL_EBB_0/4, PORT_PLL_0..10,
  PORT_PCS_DW12) are computed here, written by Drivers.IntelBroxtonPhy.
  Tested on the host.
}
unit Drivers.IntelGen9Dpll;

{$mode objfpc}

interface

const
  BroxtonPllReferenceKilohertz = 100000;

type
  TBroxtonDividers = record
    N: LongWord;
    M1: LongWord;
    { .22 binary fixed point. }
    M2: LongWord;
    P1: LongWord;
    P2: LongWord;
    { Derived: m1 x m2, p1 x p2 x 5, the VCO and the port clock, kHz. }
    M: QWord;
    P: LongWord;
    Vco: LongWord;
    Dot: LongWord;
  end;

  { struct bxt_dpll_hw_state: the fields of each register the PLL owns. }
  TBroxtonPllState = record
    Ebb0: LongWord;
    Ebb4: LongWord;
    Pll0: LongWord;
    Pll1: LongWord;
    Pll2: LongWord;
    Pll3: LongWord;
    Pll6: LongWord;
    Pll8: LongWord;
    Pll9: LongWord;
    Pll10: LongWord;
    PcsDw12: LongWord;
  end;

const
  { PORT_PLL_EBB_0. }
  PortPllP1Shift = 13;
  PortPllP1Mask = LongWord($7) shl 13;
  PortPllP2Shift = 8;
  PortPllP2Mask = LongWord($1F) shl 8;
  { PORT_PLL_EBB_4. }
  PortPllRecalibrate = LongWord(1) shl 14;
  PortPll10BitClockEnable = LongWord(1) shl 13;
  { PORT_PLL_0 to 3. }
  PortPllM2IntegerMask = LongWord($FF);
  PortPllNShift = 8;
  PortPllNMask = LongWord($F) shl 8;
  PortPllM2FractionMask = LongWord($3FFFFF);
  PortPllM2FractionEnable = LongWord(1) shl 16;
  { PORT_PLL_6. }
  PortPllGainControlShift = 16;
  PortPllGainControlMask = LongWord($7) shl 16;
  PortPllIntegralCoefficientShift = 8;
  PortPllIntegralCoefficientMask = LongWord($1F) shl 8;
  PortPllProportionalCoefficientMask = LongWord($F);
  { PORT_PLL_8, 9, 10. }
  PortPllTargetCountMask = LongWord($3FF);
  PortPllLockThresholdShift = 1;
  PortPllLockThresholdMask = LongWord($7) shl 1;
  PortPllDcoAmplitudeOverride = LongWord(1) shl 27;
  PortPllDcoAmplitudeShift = 10;
  PortPllDcoAmplitudeMask = LongWord($F) shl 10;
  { PORT_PCS_DW12. }
  LaneStaggerStrapOverride = LongWord(1) shl 6;
  LaneStaggerMask = LongWord($1F);

{ chv_calc_dpll_params: M, P, the VCO and the port clock from the
  dividers; the port clock. }
function CalculateBroxtonDividers(Reference: LongWord; var Dividers: TBroxtonDividers): LongWord;
{ bxt_ddi_dp_pll_dividers: the table's dividers for a DP link rate (kHz
  port clock: 162000 RBR, 270000 HBR, 540000 HBR2 and the eDP rates);
  False (and RBR's) if the rate is not in the table. }
function BroxtonDisplayPortDividers(PortClock: LongWord; out Dividers: TBroxtonDividers): Boolean;
{ bxt_find_best_dpll: the HDMI dividers for a TMDS clock; False if none. }
function FindBroxtonHdmiDividers(PortClock: LongWord; out Dividers: TBroxtonDividers): Boolean;
{ bxt_ddi_set_dpll_hw_state; False for a VCO outside the PLL's ranges. }
function ComputeBroxtonPllState(constref Dividers: TBroxtonDividers; PortClock: LongWord;
  out State: TBroxtonPllState): Boolean;
{ bxt_ddi_pll_get_freq: the port clock a state gives. }
function BroxtonPllFrequency(constref State: TBroxtonPllState): LongWord;

implementation

uses
  Runtime.Memory;

type
  TDisplayPortEntry = record
    Dot: LongWord;
    P1: LongWord;
    P2: LongWord;
    N: LongWord;
    M1: LongWord;
    M2: LongWord;
  end;

const
  DisplayPortTable: array[0..6] of TDisplayPortEntry = (
    (Dot: 162000; P1: 4; P2: 2; N: 1; M1: 2; M2: $819999A),
    (Dot: 270000; P1: 4; P2: 1; N: 1; M1: 2; M2: $6C00000),
    (Dot: 540000; P1: 2; P2: 1; N: 1; M1: 2; M2: $6C00000),
    (Dot: 216000; P1: 3; P2: 2; N: 1; M1: 2; M2: $819999A),
    (Dot: 243000; P1: 4; P2: 1; N: 1; M1: 2; M2: $6133333),
    (Dot: 324000; P1: 4; P2: 1; N: 1; M1: 2; M2: $819999A),
    (Dot: 432000; P1: 3; P2: 1; N: 1; M1: 2; M2: $819999A));

  { intel_limits_bxt. }
  LimitDotMinimum = 25000;
  LimitDotMaximum = 594000;
  LimitVcoMinimum = 4800000;
  LimitVcoMaximum = 6700000;
  LimitM2Minimum = LongWord(2) shl 22;
  LimitM2Maximum = LongWord(255) shl 22;
  LimitP1Minimum = 2;
  LimitP1Maximum = 4;
  LimitP2Slow = 1;
  LimitP2Fast = 20;
  M2FractionBits = 22;
  NoError = 1000000;

function DivRoundClosest(Value, Divisor: QWord): QWord;
begin
  Result := (Value + Divisor div 2) div Divisor;
end;

function CalculateBroxtonDividers(Reference: LongWord; var Dividers: TBroxtonDividers): LongWord;
begin
  Dividers.M := QWord(Dividers.M1) * Dividers.M2;
  Dividers.P := Dividers.P1 * Dividers.P2 * 5;
  if Dividers.N = 0 then
    Dividers.Vco := 0
  else
    Dividers.Vco := LongWord(DivRoundClosest(QWord(Reference) * Dividers.M, QWord(Dividers.N) shl M2FractionBits));
  if Dividers.P = 0 then
    Dividers.Dot := 0
  else
    Dividers.Dot := LongWord(DivRoundClosest(Dividers.Vco, Dividers.P));
  Result := Dividers.Dot;
end;

function BroxtonDisplayPortDividers(PortClock: LongWord; out Dividers: TBroxtonDividers): Boolean;
var
  Index: LongInt;
  Entry: LongInt;
begin
  Entry := 0;
  Result := False;
  for Index := Low(DisplayPortTable) to High(DisplayPortTable) do
    if DisplayPortTable[Index].Dot = PortClock then
    begin
      Entry := Index;
      Result := True;
      Break;
    end;
  ZeroMemory(@Dividers, SizeOf(Dividers));
  Dividers.N := DisplayPortTable[Entry].N;
  Dividers.M1 := DisplayPortTable[Entry].M1;
  Dividers.M2 := DisplayPortTable[Entry].M2;
  Dividers.P1 := DisplayPortTable[Entry].P1;
  Dividers.P2 := DisplayPortTable[Entry].P2;
  CalculateBroxtonDividers(BroxtonPllReferenceKilohertz, Dividers);
end;

{ intel_pll_is_valid for Broxton: no m1 > m2, P or M range checks. }
function DividersValid(constref Dividers: TBroxtonDividers): Boolean;
begin
  Result := (Dividers.N = 1) and (Dividers.M1 = 2) and
    (Dividers.P1 >= LimitP1Minimum) and (Dividers.P1 <= LimitP1Maximum) and
    (Dividers.M2 >= LimitM2Minimum) and (Dividers.M2 <= LimitM2Maximum) and
    (Dividers.Vco >= LimitVcoMinimum) and (Dividers.Vco <= LimitVcoMaximum) and
    (Dividers.Dot >= LimitDotMinimum) and (Dividers.Dot <= LimitDotMaximum);
end;

function FindBroxtonHdmiDividers(PortClock: LongWord; out Dividers: TBroxtonDividers): Boolean;
var
  Clock: TBroxtonDividers;
  P1: LongWord;
  P2: LongWord;
  M2: QWord;
  BestError: QWord;
  Error: QWord;
  Difference: QWord;
begin
  ZeroMemory(@Dividers, SizeOf(Dividers));
  Result := False;
  if PortClock = 0 then
    Exit;
  BestError := NoError;
  ZeroMemory(@Clock, SizeOf(Clock));
  Clock.N := 1;
  Clock.M1 := 2;
  for P1 := LimitP1Maximum downto LimitP1Minimum do
  begin
    P2 := LimitP2Fast;
    while P2 >= LimitP2Slow do
    begin
      Clock.P1 := P1;
      Clock.P2 := P2;
      Clock.P := P1 * P2 * 5;
      M2 := DivRoundClosest((QWord(PortClock) * Clock.P * Clock.N) shl M2FractionBits,
        QWord(BroxtonPllReferenceKilohertz) * Clock.M1);
      if M2 <= QWord(High(LongInt)) div Clock.M1 then
      begin
        Clock.M2 := LongWord(M2);
        CalculateBroxtonDividers(BroxtonPllReferenceKilohertz, Clock);
        if DividersValid(Clock) then
        begin
          { vlv_PLL_is_optimal: a P preferred over an error under 100 ppm. }
          if PortClock > Clock.Dot then
            Difference := PortClock - Clock.Dot
          else
            Difference := Clock.Dot - PortClock;
          Error := (1000000 * Difference) div PortClock;
          if (Error < 100) and (Clock.P > Dividers.P) then
          begin
            Dividers := Clock;
            BestError := 0;
            Result := True;
          end
          else if Error + 10 < BestError then
          begin
            Dividers := Clock;
            BestError := Error;
            Result := True;
          end;
        end;
      end;
      if P2 > 10 then
        Dec(P2, 2)
      else
        Dec(P2);
    end;
  end;
end;

function ComputeBroxtonPllState(constref Dividers: TBroxtonDividers; PortClock: LongWord;
  out State: TBroxtonPllState): Boolean;
var
  Vco: LongWord;
  Proportional: LongWord;
  Integral: LongWord;
  Gain: LongWord;
  TargetCount: LongWord;
  LaneStagger: LongWord;
begin
  ZeroMemory(@State, SizeOf(State));
  Vco := Dividers.Vco;
  if (Vco >= 6200000) and (Vco <= 6700000) then
  begin
    Proportional := 4;
    Integral := 9;
    Gain := 3;
    TargetCount := 8;
  end
  else if ((Vco > 5400000) and (Vco < 6200000)) or ((Vco >= 4800000) and (Vco < 5400000)) then
  begin
    Proportional := 5;
    Integral := 11;
    Gain := 3;
    TargetCount := 9;
  end
  else if Vco = 5400000 then
  begin
    Proportional := 3;
    Integral := 8;
    Gain := 1;
    TargetCount := 9;
  end
  else
    Exit(False);
  if PortClock > 270000 then
    LaneStagger := $18
  else if PortClock > 135000 then
    LaneStagger := $0D
  else if PortClock > 67000 then
    LaneStagger := $07
  else if PortClock > 33000 then
    LaneStagger := $04
  else
    LaneStagger := $02;
  State.Ebb0 := ((Dividers.P1 shl PortPllP1Shift) and PortPllP1Mask) or
    ((Dividers.P2 shl PortPllP2Shift) and PortPllP2Mask);
  State.Pll0 := (Dividers.M2 shr M2FractionBits) and PortPllM2IntegerMask;
  State.Pll1 := (Dividers.N shl PortPllNShift) and PortPllNMask;
  State.Pll2 := Dividers.M2 and PortPllM2FractionMask;
  if (Dividers.M2 and PortPllM2FractionMask) <> 0 then
    State.Pll3 := PortPllM2FractionEnable;
  State.Pll6 := Proportional or (Integral shl PortPllIntegralCoefficientShift) or
    (Gain shl PortPllGainControlShift);
  State.Pll8 := TargetCount;
  State.Pll9 := 5 shl PortPllLockThresholdShift;
  State.Pll10 := (15 shl PortPllDcoAmplitudeShift) or PortPllDcoAmplitudeOverride;
  State.Ebb4 := PortPll10BitClockEnable;
  State.PcsDw12 := LaneStaggerStrapOverride or LaneStagger;
  Result := True;
end;

function BroxtonPllFrequency(constref State: TBroxtonPllState): LongWord;
var
  Clock: TBroxtonDividers;
begin
  ZeroMemory(@Clock, SizeOf(Clock));
  Clock.M1 := 2;
  Clock.M2 := (State.Pll0 and PortPllM2IntegerMask) shl M2FractionBits;
  if (State.Pll3 and PortPllM2FractionEnable) <> 0 then
    Clock.M2 := Clock.M2 or (State.Pll2 and PortPllM2FractionMask);
  Clock.N := (State.Pll1 and PortPllNMask) shr PortPllNShift;
  Clock.P1 := (State.Ebb0 and PortPllP1Mask) shr PortPllP1Shift;
  Clock.P2 := (State.Ebb0 and PortPllP2Mask) shr PortPllP2Shift;
  Result := CalculateBroxtonDividers(BroxtonPllReferenceKilohertz, Clock);
end;

end.
