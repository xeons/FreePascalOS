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

  The arithmetic follows Linux's drivers/gpu/drm/i915/display/
  intel_backlight.c (scale, clamp_user_to_hw, scale_hw_to_user,
  intel_backlight_level_to_pwm, get_vbt_pwm_freq, get_backlight_max_vbt,
  get_backlight_min_vbt, bxt_hz_to_pwm) and intel_backlight_regs.h:

  Copyright 2006-2021 Intel Corporation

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
  The BXT PWM backlight's arithmetic (docs/architecture/intel-graphics-gen9.md,
  "Panel power and backlight"): the PWM period in 19.2 MHz clocks from
  the VBT's frequency (200 Hz when it gives none), the minimum duty from
  the VBT's 0-255 minimum (at most 64, a quarter, as Linux guards
  against VBTs whose minimum is the maximum), and the system's levels
  (0 to 1000) to duty cycles and back. Tested on the host; the
  registers are Drivers.IntelGen9Backlight's.
}
unit Drivers.IntelGen9BacklightLevels;

{$mode objfpc}

interface

const
  { BXT_BLC_PWM_CTL/FREQ/DUTY of controller 0 (controller 1: +100h). }
  BroxtonBacklightControl = $C8250;
  BroxtonBacklightFrequency = $C8254;
  BroxtonBacklightDuty = $C8258;
  BroxtonBacklightControllerApart = $100;
  BroxtonBacklightEnable = LongWord(1) shl 31;
  BroxtonBacklightPolarity = LongWord(1) shl 29;
  { UTIL_PIN_CTL: controller 1's output. }
  UtilityPinControl = $48400;
  UtilityPinEnable = LongWord(1) shl 31;
  UtilityPinPipeShift = 29;
  UtilityPinModePwm = LongWord(1) shl 24;
  UtilityPinPolarity = LongWord(1) shl 22;
  BroxtonPwmClockHertz = 19200000;
  DefaultPwmHertz = 200;
  SystemBacklightScale = 1000;

{ get_vbt_pwm_freq and bxt_hz_to_pwm: the period in PWM clocks. }
function BroxtonPwmPeriod(VbtHertz: LongWord): LongWord;
{ get_backlight_min_vbt. }
function BacklightMinimumFromVbt(VbtMinimum, Maximum: LongWord): LongWord;
{ Linux's scale(): Value in [SourceMinimum, SourceMaximum] onto
  [TargetMinimum, TargetMaximum], rounded to the closest. }
function ScaleBacklight(Value, SourceMinimum, SourceMaximum, TargetMinimum, TargetMaximum: LongWord): LongWord;
{ clamp_user_to_hw (with the system's 0-1000) then
  intel_backlight_level_to_pwm (the PWM backlight's range is its own). }
function BacklightDutyOfLevel(Level, Minimum, Maximum: LongWord): LongWord;
{ scale_hw_to_user. }
function BacklightLevelOfDuty(Duty, Minimum, Maximum: LongWord): LongWord;
{ A controller's register. }
function BroxtonBacklightRegister(Base: LongWord; Controller: LongInt): LongWord;

implementation

function BroxtonPwmPeriod(VbtHertz: LongWord): LongWord;
begin
  if VbtHertz = 0 then
    VbtHertz := DefaultPwmHertz;
  Result := (BroxtonPwmClockHertz + VbtHertz div 2) div VbtHertz;
end;

function ScaleBacklight(Value, SourceMinimum, SourceMaximum, TargetMinimum, TargetMaximum: LongWord): LongWord;
var
  Target: QWord;
begin
  if (SourceMinimum >= SourceMaximum) or (TargetMinimum > TargetMaximum) then
    Exit(TargetMinimum);
  if Value < SourceMinimum then
    Value := SourceMinimum;
  if Value > SourceMaximum then
    Value := SourceMaximum;
  Target := QWord(Value - SourceMinimum) * (TargetMaximum - TargetMinimum);
  Target := (Target + (SourceMaximum - SourceMinimum) div 2) div (SourceMaximum - SourceMinimum);
  Result := LongWord(Target) + TargetMinimum;
end;

function BacklightMinimumFromVbt(VbtMinimum, Maximum: LongWord): LongWord;
begin
  if VbtMinimum > 64 then
    VbtMinimum := 64;
  Result := ScaleBacklight(VbtMinimum, 0, 255, 0, Maximum);
end;

function BacklightDutyOfLevel(Level, Minimum, Maximum: LongWord): LongWord;
begin
  Result := ScaleBacklight(Level, 0, SystemBacklightScale, 0, Maximum);
  if Result < Minimum then
    Result := Minimum;
  if Result > Maximum then
    Result := Maximum;
end;

function BacklightLevelOfDuty(Duty, Minimum, Maximum: LongWord): LongWord;
begin
  Result := ScaleBacklight(Duty, Minimum, Maximum, 0, SystemBacklightScale);
end;

function BroxtonBacklightRegister(Base: LongWord; Controller: LongInt): LongWord;
begin
  Result := Base + LongWord(Controller) * BroxtonBacklightControllerApart;
end;

end.
