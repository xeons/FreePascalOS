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

  The sequences follow Linux's drivers/gpu/drm/i915/display/
  intel_backlight.c (bxt_setup_backlight, bxt_enable_backlight,
  bxt_disable_backlight, bxt_set_backlight, bxt_get_backlight,
  intel_pwm_setup_backlight, __intel_backlight_enable):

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
  The eDP panel's PWM backlight on Broxton and Gemini Lake as the
  system's (Io.Backlight, "intel-bxt-pwm", ahead of ACPI's video output;
  docs/architecture/intel-graphics-gen9.md, "Panel power and
  backlight"). The VBT's controller drives it (controller 1 through the
  utility pin); the period is what BXT_BLC_PWM_FREQ holds, else the
  VBT's frequency's. The firmware's duty is the level it starts at. A
  level from the system is a duty cycle written at once while the PWM
  runs; level 0 (blanked) turns the PWM off as bxt_disable_backlight
  does, and a level after it turns it on again as bxt_enable_backlight.
  The brightness keys reach it through Io.Backlight's thread (passive
  level, the Gen9 lock taken).
}
unit Drivers.IntelGen9Backlight;

{$mode objfpc}

interface

uses
  Drivers.IntelGpuState;

{ bxt_setup_backlight: False if the VBT has no PWM backlight or no
  period is known. }
function SetupIntelGen9Backlight(Gpu: PIntelGpu): Boolean;
{ Offers it to Io.Backlight (after SetupIntelGen9Backlight). }
procedure RegisterIntelGen9Backlight(Gpu: PIntelGpu);
{ Withdraws it from the system's (intel_backlight_device_unregister):
  ACPI's takes over. The PWM is left as it is. }
procedure UnregisterIntelGen9Backlight(Gpu: PIntelGpu);
{ bxt_enable_backlight on Pipe at the level kept, and
  bxt_disable_backlight; the Gen9 lock is held. }
procedure EnableIntelGen9Backlight(Gpu: PIntelGpu; Pipe: LongInt);
procedure DisableIntelGen9Backlight(Gpu: PIntelGpu);

implementation

uses
  Kernel.Mutex,
  Debug.Output,
  Io.Backlight,
  Drivers.IntelMmio,
  Drivers.IntelGen9State,
  Drivers.IntelDisplayRegisters,
  Drivers.IntelGen9BacklightLevels;

function Register_(Gpu: PIntelGpu; Base: LongWord): LongWord;
begin
  Result := BroxtonBacklightRegister(Base, Gpu^.Gen9.Backlight.Controller);
end;

function SetupIntelGen9Backlight(Gpu: PIntelGpu): Boolean;
var
  Backlight: ^TIntelGen9Backlight;
  Control: LongWord;
  FromVbt: Boolean;
begin
  Backlight := @Gpu^.Gen9.Backlight;
  Backlight^.Present := False;
  if not Gpu^.Vbt.Backlight.Present or (Gpu^.Vbt.Backlight.Controller > 1) then
    Exit(False);
  Backlight^.Controller := Gpu^.Vbt.Backlight.Controller;
  Control := IntelRead32(Gpu^.Mmio, Register_(Gpu, BroxtonBacklightControl));
  if Backlight^.Controller = 1 then
    Backlight^.UtilityPinActiveLow := (IntelRead32(Gpu^.Mmio, UtilityPinControl) and UtilityPinPolarity) <> 0;
  Backlight^.ActiveLowPwm := (Control and BroxtonBacklightPolarity) <> 0;
  Backlight^.Maximum := IntelRead32(Gpu^.Mmio, Register_(Gpu, BroxtonBacklightFrequency));
  FromVbt := Backlight^.Maximum = 0;
  if FromVbt then
    Backlight^.Maximum := BroxtonPwmPeriod(Gpu^.Vbt.Backlight.PwmFrequencyHertz);
  if Backlight^.Maximum = 0 then
    Exit(False);
  Backlight^.Minimum := BacklightMinimumFromVbt(Gpu^.Vbt.Backlight.MinimumBrightness, Backlight^.Maximum);
  Backlight^.Enabled := (Control and BroxtonBacklightEnable) <> 0;
  Backlight^.Level := IntelRead32(Gpu^.Mmio, Register_(Gpu, BroxtonBacklightDuty));
  if Backlight^.Level > Backlight^.Maximum then
    Backlight^.Level := Backlight^.Maximum;
  Backlight^.Pipe := -1;
  Backlight^.Present := True;
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite('backlight: BXT PWM controller ');
  DebugWriteDecimal(Backlight^.Controller);
  DebugWrite(', period ');
  DebugWriteDecimal(Backlight^.Maximum);
  if FromVbt then
    DebugWrite(' (from the VBT''s ')
  else
    DebugWrite(' (the firmware''s; the VBT says ');
  DebugWriteDecimal(Gpu^.Vbt.Backlight.PwmFrequencyHertz);
  DebugWrite(' Hz), minimum ');
  DebugWriteDecimal(Backlight^.Minimum);
  DebugWrite(', duty ');
  DebugWriteDecimal(Backlight^.Level);
  if Backlight^.ActiveLowPwm then
    DebugWrite(', active low');
  if Backlight^.Enabled then
    DebugWriteLine(', on')
  else
    DebugWriteLine(', off');
  DebugEndMessage;
  Result := True;
end;

procedure WriteDuty(Gpu: PIntelGpu; Duty: LongWord);
begin
  IntelWrite32(Gpu^.Mmio, Register_(Gpu, BroxtonBacklightDuty), Duty);
end;

procedure EnableIntelGen9Backlight(Gpu: PIntelGpu; Pipe: LongInt);
var
  Backlight: ^TIntelGen9Backlight;
  Value: LongWord;
begin
  Backlight := @Gpu^.Gen9.Backlight;
  if not Backlight^.Present then
    Exit;
  Backlight^.Pipe := Pipe;
  { __intel_backlight_enable: never below the minimum. }
  if Backlight^.Level < Backlight^.Minimum then
    Backlight^.Level := Backlight^.Minimum;
  if Backlight^.Controller = 1 then
  begin
    Value := IntelRead32(Gpu^.Mmio, UtilityPinControl);
    if (Value and UtilityPinEnable) <> 0 then
      IntelWrite32(Gpu^.Mmio, UtilityPinControl, Value and not UtilityPinEnable);
    Value := 0;
    if Backlight^.UtilityPinActiveLow then
      Value := UtilityPinPolarity;
    IntelWrite32(Gpu^.Mmio, UtilityPinControl, Value or (LongWord(Pipe) shl UtilityPinPipeShift) or
      UtilityPinModePwm or UtilityPinEnable);
  end;
  Value := IntelRead32(Gpu^.Mmio, Register_(Gpu, BroxtonBacklightControl));
  if (Value and BroxtonBacklightEnable) <> 0 then
    IntelWrite32(Gpu^.Mmio, Register_(Gpu, BroxtonBacklightControl), Value and not BroxtonBacklightEnable);
  IntelWrite32(Gpu^.Mmio, Register_(Gpu, BroxtonBacklightFrequency), Backlight^.Maximum);
  WriteDuty(Gpu, Backlight^.Level);
  Value := 0;
  if Backlight^.ActiveLowPwm then
    Value := BroxtonBacklightPolarity;
  IntelWrite32(Gpu^.Mmio, Register_(Gpu, BroxtonBacklightControl), Value);
  IntelRead32(Gpu^.Mmio, Register_(Gpu, BroxtonBacklightControl));
  IntelWrite32(Gpu^.Mmio, Register_(Gpu, BroxtonBacklightControl), Value or BroxtonBacklightEnable);
  Backlight^.Enabled := True;
end;

procedure DisableIntelGen9Backlight(Gpu: PIntelGpu);
begin
  if not Gpu^.Gen9.Backlight.Present then
    Exit;
  { intel_backlight_disable: the duty to 0, then the PWM off. }
  WriteDuty(Gpu, 0);
  IntelModify32(Gpu^.Mmio, Register_(Gpu, BroxtonBacklightControl), BroxtonBacklightEnable, 0);
  if Gpu^.Gen9.Backlight.Controller = 1 then
    IntelModify32(Gpu^.Mmio, UtilityPinControl, UtilityPinEnable, 0);
  Gpu^.Gen9.Backlight.Enabled := False;
end;

{ Io.Backlight's thread. }
function SetSystemLevel(Context: Pointer; Level: LongWord): Boolean;
var
  Gpu: PIntelGpu;
  Backlight: ^TIntelGen9Backlight;
begin
  Gpu := PIntelGpu(Context);
  Backlight := @Gpu^.Gen9.Backlight;
  AcquireMutex(Gpu^.Gen9.Lock);
  if Level = 0 then
  begin
    if Backlight^.Enabled then
      DisableIntelGen9Backlight(Gpu);
  end
  else
  begin
    Backlight^.Level := BacklightDutyOfLevel(Level, Backlight^.Minimum, Backlight^.Maximum);
    { A panel whose pipe is dark keeps the level for when it lights. }
    if Backlight^.Enabled then
      WriteDuty(Gpu, Backlight^.Level)
    else if (Backlight^.Pipe >= 0) and Gpu^.Pipes[Backlight^.Pipe].Readout.Lit then
      EnableIntelGen9Backlight(Gpu, Backlight^.Pipe);
  end;
  ReleaseMutex(Gpu^.Gen9.Lock);
  Result := True;
end;

procedure RegisterIntelGen9Backlight(Gpu: PIntelGpu);
var
  Backlight: ^TIntelGen9Backlight;
  Level: LongWord;
  Pipe: LongInt;
begin
  Backlight := @Gpu^.Gen9.Backlight;
  if not Backlight^.Present or Backlight^.Registered then
    Exit;
  Backlight^.Registered := True;
  { The pipe the firmware lit the panel (port A) on. }
  for Pipe := 0 to MaximumIntelPipes - 1 do
    if Gpu^.Pipes[Pipe].Readout.Lit and (Gpu^.Pipes[Pipe].Readout.Port = 0) then
      Backlight^.Pipe := Pipe;
  Level := SystemBacklightScale;
  if Backlight^.Enabled then
    Level := BacklightLevelOfDuty(Backlight^.Level, Backlight^.Minimum, Backlight^.Maximum);
  RegisterBacklight('intel-bxt-pwm', BacklightPriorityNative, Backlight^.Maximum - Backlight^.Minimum + 1, Level,
    @SetSystemLevel, Gpu);
end;

procedure UnregisterIntelGen9Backlight(Gpu: PIntelGpu);
begin
  UnregisterBacklight(@SetSystemLevel, Gpu);
end;

end.
