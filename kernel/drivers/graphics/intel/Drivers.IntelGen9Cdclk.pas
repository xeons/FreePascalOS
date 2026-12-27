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

  The CDCLK tables and sequences follow Linux's
  drivers/gpu/drm/i915/display/intel_cdclk.c (bxt_cdclk_table,
  glk_cdclk_table, bxt_calc_cdclk, bxt_calc_cdclk_pll_vco,
  bxt_calc_voltage_level, bxt_de_pll_readout, bxt_get_cdclk,
  bxt_cdclk_cd2x_div_sel, bxt_cdclk_ctl, bxt_set_cdclk,
  intel_cdclk_can_cd2x_update) and intel_display_regs.h:

  Copyright 2006-2017 Intel Corporation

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
  Changing the display core clock of Broxton and Gemini Lake
  (docs/architecture/intel-graphics-gen9.md, "CDCLK"; the arithmetic is
  Drivers.IntelGen9Clocks'). SetGen9Cdclk is bxt_set_cdclk: pcode told
  before (HSW_PCODE_DE_WRITE_FREQ_REQ, 80000000h), the DE PLL turned off
  and on at the new ratio when the VCO changes (bxt_cdclk_pll_update),
  CDCLK_CTL written (synchronized to a running pipe's vblank when only
  the CD2X divider changes), pcode given the voltage level after.
  RaiseGen9Cdclk (display audio) changes only the divider, on a running
  pipe; a VCO change needs every pipe off, which the mode set arranges.
}
unit Drivers.IntelGen9Cdclk;

{$mode objfpc}

interface

uses
  Drivers.IntelGpuState,
  Drivers.IntelGen9Clocks;

{ The hardware's CDCLK now. }
procedure ReadGen9Cdclk(Gpu: PIntelGpu; out Configuration: TGen9CdclkConfiguration);
{ CDCLK raised to at least Minimum by the CD2X divider alone, synced to
  Pipe's vblank; nil when done (or already there), else why not.
  Passive level (pcode, a vblank wait). }
function RaiseGen9Cdclk(Gpu: PIntelGpu; Minimum: LongWord; Pipe: LongInt): PChar;
{ bxt_set_cdclk to Cdclk (a table frequency) on its VCO; Pipe the pipe
  whose vblank a divider-only change waits for (-1: none, as for a VCO
  change, when no pipe may run). nil when done, else why not. }
function SetGen9Cdclk(Gpu: PIntelGpu; Cdclk: LongWord; Pipe: LongInt): PChar;
{ Waits (asleep, at most 50 ms) for Pipe's frame counter to move. }
function WaitForVblank(Gpu: PIntelGpu; Pipe: LongInt): Boolean;
{ bxt_cdclk_init_hw: bxt_sanitize_cdclk, then, when the PLL is off or
  the clock not one of the platform's, the lowest CDCLK (bxt_calc_cdclk
  of 0) with the PLL turned off and on again. nil when done. }
function InitGen9CdclkHardware(Gpu: PIntelGpu): PChar;
{ bxt_cdclk_uninit_hw: the bypass (the reference) with the PLL off. }
function UninitGen9CdclkHardware(Gpu: PIntelGpu): PChar;

implementation

uses
  Kernel.Scheduler,
  Drivers.IntelPlatforms,
  Drivers.IntelMmio,
  Drivers.IntelDisplayRegisters,
  Drivers.IntelPcode;

const
  VblankWaitMilliseconds = 50;
  { snb_pcode_write_timeout(HSW_PCODE_DE_WRITE_FREQ_REQ, ..., 2). }
  PcodeDisplayFrequencyRequest = $17;
  PcodePrepareForChange = LongWord($80000000);
  PcodeTimeoutMilliseconds = 2;
  DePllWaitMilliseconds = 1;

procedure ReadGen9Cdclk(Gpu: PIntelGpu; out Configuration: TGen9CdclkConfiguration);
begin
  DecodeGen9Cdclk(IntelRead32(Gpu^.Mmio, Gen9DePllEnable), IntelRead32(Gpu^.Mmio, Gen9DePllControl),
    IntelRead32(Gpu^.Mmio, Gen9CdclkControl), Configuration);
end;

function WaitForVblank(Gpu: PIntelGpu; Pipe: LongInt): Boolean;
var
  Start: LongWord;
  Waited: LongInt;
begin
  Start := IntelRead32(Gpu^.Mmio, PipeRegister(PipeFrameCount, Pipe));
  for Waited := 1 to VblankWaitMilliseconds do
  begin
    SleepMilliseconds(1);
    if IntelRead32(Gpu^.Mmio, PipeRegister(PipeFrameCount, Pipe)) <> Start then
      Exit(True);
  end;
  Result := False;
end;

{ bxt_de_pll_disable / bxt_de_pll_enable (200 us, waited 1 ms); Unknown
  (the sanitize's vco ~0) turns the PLL off and on whatever it runs. }
function UpdateDePll(Gpu: PIntelGpu; OldVco, Vco: LongWord; Unknown: Boolean): Boolean;
begin
  Result := True;
  if Unknown then
    OldVco := High(LongWord);
  if (OldVco <> 0) and (OldVco <> Vco) then
  begin
    IntelWrite32(Gpu^.Mmio, Gen9DePllEnable, 0);
    if not IntelSleepFor(Gpu^.Mmio, Gen9DePllEnable, Gen9DePllLock, 0, DePllWaitMilliseconds) then
      Result := False;
  end;
  if (OldVco <> Vco) and (Vco <> 0) then
  begin
    IntelModify32(Gpu^.Mmio, Gen9DePllControl, Gen9DePllRatioMask,
      (Vco + Gen9CdclkReference div 2) div Gen9CdclkReference);
    IntelWrite32(Gpu^.Mmio, Gen9DePllEnable, Gen9DePllEnableBit);
    if not IntelSleepFor(Gpu^.Mmio, Gen9DePllEnable, Gen9DePllLock, Gen9DePllLock, DePllWaitMilliseconds) then
      Result := False;
  end;
end;

function SetCdclk(Gpu: PIntelGpu; Cdclk: LongWord; Pipe: LongInt; UnknownPll: Boolean): PChar;
var
  GeminiLake: Boolean;
  Current: TGen9CdclkConfiguration;
  Vco: LongWord;
  Data: LongWord;
  Unused: LongWord;
begin
  GeminiLake := Gpu^.Facts.Platform = IntelPlatformGeminiLake;
  ReadGen9Cdclk(Gpu, Current);
  Vco := Gen9CdclkVco(GeminiLake, Cdclk);
  if (Vco = 0) and (Cdclk <> Gen9CdclkReference) then
    Exit('not a CDCLK of the platform');
  if (Current.Vco <> Vco) or UnknownPll then
    Pipe := -1;
  Data := PcodePrepareForChange;
  Unused := 0;
  if not WriteIntelPcode(Gpu, PcodeDisplayFrequencyRequest, Data, Unused, PcodeTimeoutMilliseconds) then
    Exit('pcode did not accept the CDCLK change');
  if not UpdateDePll(Gpu, Current.Vco, Vco, UnknownPll) then
    Exit('the DE PLL did not lock (or unlock)');
  IntelWrite32(Gpu^.Mmio, Gen9CdclkControl, Gen9CdclkControlValue(Cdclk, Vco, Pipe));
  if Pipe >= 0 then
    WaitForVblank(Gpu, Pipe);
  Data := Gen9CdclkVoltageLevel(Cdclk);
  Unused := 0;
  if not WriteIntelPcode(Gpu, PcodeDisplayFrequencyRequest, Data, Unused, PcodeTimeoutMilliseconds) then
    Exit('pcode did not take the new CDCLK''s voltage level');
  ReadGen9Cdclk(Gpu, Current);
  if Current.Cdclk <> Cdclk then
    Exit('CDCLK did not read back as set');
  Result := nil;
end;

function SetGen9Cdclk(Gpu: PIntelGpu; Cdclk: LongWord; Pipe: LongInt): PChar;
begin
  Result := SetCdclk(Gpu, Cdclk, Pipe, False);
end;

{ bxt_sanitize_cdclk: True when CDCLK runs as the platform's table says
  (CDCLK_CTL's decimal divider fixed if only that is wrong). }
function CdclkSane(Gpu: PIntelGpu): Boolean;
var
  GeminiLake: Boolean;
  Current: TGen9CdclkConfiguration;
  Control: LongWord;
  Expected: LongWord;
  PipeField: LongWord;
begin
  GeminiLake := Gpu^.Facts.Platform = IntelPlatformGeminiLake;
  ReadGen9Cdclk(Gpu, Current);
  if (Current.Vco = 0) or (Current.Cdclk = Gen9CdclkReference) then
    Exit(False);
  if Gen9CdclkAtLeast(GeminiLake, Current.Cdclk) <> Current.Cdclk then
    Exit(False);
  if Gen9CdclkVco(GeminiLake, Current.Cdclk) <> Current.Vco then
    Exit(False);
  { The pipe field is ignored: the BIOS may have synced the dividers to a
    pipe or not. }
  PipeField := LongWord(Gen9Cd2xPipeNone) shl Gen9Cd2xPipeShift;
  Control := (IntelRead32(Gpu^.Mmio, Gen9CdclkControl) and not PipeField) or PipeField;
  Expected := Gen9CdclkControlValue(Current.Cdclk, Current.Vco, -1);
  if Control = Expected then
    Exit(True);
  Control := (Control and not LongWord(Gen9CdclkDecimalMask)) or (Expected and Gen9CdclkDecimalMask);
  if Control <> Expected then
    Exit(False);
  IntelWrite32(Gpu^.Mmio, Gen9CdclkControl, Expected);
  Result := True;
end;

function InitGen9CdclkHardware(Gpu: PIntelGpu): PChar;
var
  GeminiLake: Boolean;
begin
  if CdclkSane(Gpu) then
    Exit(nil);
  GeminiLake := Gpu^.Facts.Platform = IntelPlatformGeminiLake;
  Result := SetCdclk(Gpu, Gen9CdclkAtLeast(GeminiLake, 0), -1, True);
end;

function UninitGen9CdclkHardware(Gpu: PIntelGpu): PChar;
begin
  Result := SetCdclk(Gpu, Gen9CdclkReference, -1, False);
end;

function RaiseGen9Cdclk(Gpu: PIntelGpu; Minimum: LongWord; Pipe: LongInt): PChar;
var
  GeminiLake: Boolean;
  Current: TGen9CdclkConfiguration;
  Wanted: LongWord;
begin
  GeminiLake := Gpu^.Facts.Platform = IntelPlatformGeminiLake;
  ReadGen9Cdclk(Gpu, Current);
  if Current.Cdclk >= Minimum then
    Exit(nil);
  Wanted := Gen9CdclkAtLeast(GeminiLake, Minimum);
  if Wanted < Minimum then
    Exit('no CDCLK of the platform is that high');
  if (Current.Vco = 0) or (Gen9CdclkVco(GeminiLake, Wanted) <> Current.Vco) then
    Exit('the CDCLK it needs runs on another VCO (every pipe would have to be off)');
  Result := SetGen9Cdclk(Gpu, Wanted, Pipe);
end;

end.
