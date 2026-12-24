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
  Drivers.IntelGen9Clocks'). RaiseGen9Cdclk changes only the CD2X
  divider (the same VCO: intel_cdclk_can_cd2x_update), synchronized to a
  running pipe, with pcode told before and after
  (HSW_PCODE_DE_WRITE_FREQ_REQ), as bxt_set_cdclk does. Changing the VCO
  needs every pipe off: not done.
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

function RaiseGen9Cdclk(Gpu: PIntelGpu; Minimum: LongWord; Pipe: LongInt): PChar;
var
  GeminiLake: Boolean;
  Current: TGen9CdclkConfiguration;
  Wanted: LongWord;
  Data: LongWord;
  Unused: LongWord;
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
  Data := PcodePrepareForChange;
  Unused := 0;
  if not WriteIntelPcode(Gpu, PcodeDisplayFrequencyRequest, Data, Unused, PcodeTimeoutMilliseconds) then
    Exit('pcode did not accept the CDCLK change');
  IntelWrite32(Gpu^.Mmio, Gen9CdclkControl, Gen9CdclkControlValue(Wanted, Current.Vco, Pipe));
  if Pipe >= 0 then
    WaitForVblank(Gpu, Pipe);
  Data := Gen9CdclkVoltageLevel(Wanted);
  Unused := 0;
  if not WriteIntelPcode(Gpu, PcodeDisplayFrequencyRequest, Data, Unused, PcodeTimeoutMilliseconds) then
    Exit('pcode did not take the new CDCLK''s voltage level');
  ReadGen9Cdclk(Gpu, Current);
  if Current.Cdclk <> Wanted then
    Exit('CDCLK did not read back as set');
  Result := nil;
end;

end.
