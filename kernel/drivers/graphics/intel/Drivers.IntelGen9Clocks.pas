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
  The display core clock (CDCLK) of Broxton and Gemini Lake, its pure
  part (docs/architecture/intel-graphics-gen9.md, "CDCLK"). Its PLL (the
  DE PLL) runs at a ratio of the 19.2 MHz reference (BXT_DE_PLL_CTL),
  and CDCLK_CTL divides it by 2 x 1, 1.5, 2 or 4 (the CD2X divider), with
  the frequency in its decimal field and the pipe whose vblank the
  divider change waits for. Broxton: 144, 288, 384, 576 MHz on a 1152
  MHz VCO and 624 MHz on 1248; Gemini Lake: 79.2, 158.4 and 316.8 MHz on
  633.6. Tested on the host; the programming is Drivers.IntelGen9Cdclk.
}
unit Drivers.IntelGen9Clocks;

{$mode objfpc}

interface

const
  Gen9CdclkReference = 19200;
  Gen9DePllControl = $6D000;
  Gen9DePllRatioMask = $FF;
  Gen9DePllEnable = $46070;
  Gen9DePllEnableBit = LongWord($80000000);
  Gen9DePllLock = $40000000;
  Gen9CdclkControl = $46000;
  Gen9Cd2xDividerShift = 22;
  Gen9Cd2xDividerMask = $3;
  Gen9Cd2xDivider1 = 0;
  Gen9Cd2xDivider15 = 1;
  Gen9Cd2xDivider2 = 2;
  Gen9Cd2xDivider4 = 3;
  Gen9Cd2xPipeShift = 20;
  Gen9Cd2xPipeNone = 3;
  Gen9SsaPrechargeEnable = $00010000;
  Gen9CdclkDecimalMask = $7FF;

type
  TGen9CdclkConfiguration = record
    { kHz; Vco 0 when the DE PLL is off (CDCLK is the bypass, the
      reference). }
    Cdclk: LongWord;
    Vco: LongWord;
    VoltageLevel: LongWord;
  end;

{ bxt_calc_cdclk: the lowest CDCLK of the platform's table at or above
  Minimum (the highest when none is). }
function Gen9CdclkAtLeast(GeminiLake: Boolean; Minimum: LongWord): LongWord;
{ bxt_calc_cdclk_pll_vco: the VCO a table CDCLK runs on (0 if none). }
function Gen9CdclkVco(GeminiLake: Boolean; Cdclk: LongWord): LongWord;
{ bxt_calc_voltage_level. }
function Gen9CdclkVoltageLevel(Cdclk: LongWord): LongWord;
{ bxt_get_cdclk's arithmetic from BXT_DE_PLL_ENABLE, BXT_DE_PLL_CTL and
  CDCLK_CTL. }
procedure DecodeGen9Cdclk(PllEnable, PllControl, CdclkControl: LongWord; out Configuration: TGen9CdclkConfiguration);
{ bxt_cdclk_ctl: CDCLK_CTL for Cdclk on Vco, the divider change synced
  to Pipe (-1: none). }
function Gen9CdclkControlValue(Cdclk, Vco: LongWord; Pipe: LongInt): LongWord;
{ intel_crtc_min_cdclk for one pipe of display 9/10 without scaling:
  the pixel rate over the pixels per clock (two on Gemini Lake,
  HAS_2PPC), the planes' (4-byte pixels: the same), and with audio
  (intel_audio_min_cdclk) twice the 96 MHz BCLK, and 432 MHz (WA #1144,
  Broxton) or 316.8 MHz (WA #1145, Gemini Lake) for DP at 5.4 GHz on four
  lanes. }
function Gen9PipeMinimumCdclk(GeminiLake: Boolean; PixelRate: LongWord; Audio, DisplayPort: Boolean;
  LinkRate, Lanes: LongWord): LongWord;
{ bxt_modeset_calc_cdclk and intel_modeset_calc_cdclk after a commit,
  for a lower CDCLK: Minimum the lit pipes' need (and audio's forced
  minimum); with no pipe lit the table's lowest at or above the forced
  minimum (ForcedMinimum), on any VCO; with one pipe lit only a CD2X
  change on the same VCO (Linux re-sets the pipes otherwise, which is
  not done here). True with Target when CDCLK should go down. }
function PlanGen9CdclkLowering(GeminiLake: Boolean; Current, CurrentVco, Minimum, ForcedMinimum: LongWord;
  LitPipes: LongInt; out Target: LongWord): Boolean;
implementation

type
  TCdclkRow = record
    Cdclk: LongWord;
    Ratio: LongWord;
  end;

const
  BroxtonTable: array[0..4] of TCdclkRow = ((Cdclk: 144000; Ratio: 60), (Cdclk: 288000; Ratio: 60),
    (Cdclk: 384000; Ratio: 60), (Cdclk: 576000; Ratio: 60), (Cdclk: 624000; Ratio: 65));
  GeminiLakeTable: array[0..2] of TCdclkRow = ((Cdclk: 79200; Ratio: 33), (Cdclk: 158400; Ratio: 33),
    (Cdclk: 316800; Ratio: 33));
  BroxtonMaximum = 624000;
  GeminiLakeMaximum = 316800;

function RowCount(GeminiLake: Boolean): LongInt;
begin
  if GeminiLake then
    Result := Length(GeminiLakeTable)
  else
    Result := Length(BroxtonTable);
end;

function RowAt(GeminiLake: Boolean; Index: LongInt): TCdclkRow;
begin
  if GeminiLake then
    Result := GeminiLakeTable[Index]
  else
    Result := BroxtonTable[Index];
end;

function Gen9CdclkAtLeast(GeminiLake: Boolean; Minimum: LongWord): LongWord;
var
  Index: LongInt;
begin
  for Index := 0 to RowCount(GeminiLake) - 1 do
    if RowAt(GeminiLake, Index).Cdclk >= Minimum then
      Exit(RowAt(GeminiLake, Index).Cdclk);
  if GeminiLake then
    Result := GeminiLakeMaximum
  else
    Result := BroxtonMaximum;
end;

function Gen9CdclkVco(GeminiLake: Boolean; Cdclk: LongWord): LongWord;
var
  Index: LongInt;
begin
  { The bypass (the reference) runs without the PLL. }
  if Cdclk = Gen9CdclkReference then
    Exit(0);
  for Index := 0 to RowCount(GeminiLake) - 1 do
    if RowAt(GeminiLake, Index).Cdclk = Cdclk then
      Exit(Gen9CdclkReference * RowAt(GeminiLake, Index).Ratio);
  Result := 0;
end;

function PlanGen9CdclkLowering(GeminiLake: Boolean; Current, CurrentVco, Minimum, ForcedMinimum: LongWord;
  LitPipes: LongInt; out Target: LongWord): Boolean;
begin
  if LitPipes = 0 then
    Target := Gen9CdclkAtLeast(GeminiLake, ForcedMinimum)
  else
  begin
    if Minimum < ForcedMinimum then
      Minimum := ForcedMinimum;
    Target := Gen9CdclkAtLeast(GeminiLake, Minimum);
  end;
  Result := Target < Current;
  if Result and (LitPipes > 0) then
    Result := (LitPipes = 1) and (CurrentVco <> 0) and (Gen9CdclkVco(GeminiLake, Target) = CurrentVco);
end;

function Gen9CdclkVoltageLevel(Cdclk: LongWord): LongWord;
begin
  Result := (Cdclk + 25000 - 1) div 25000;
end;

function DivRoundClosest(Value, Divisor: LongWord): LongWord;
begin
  Result := (Value + Divisor div 2) div Divisor;
end;

function Gen9PipeMinimumCdclk(GeminiLake: Boolean; PixelRate: LongWord; Audio, DisplayPort: Boolean;
  LinkRate, Lanes: LongWord): LongWord;
var
  PixelsPerClock: LongWord;
begin
  PixelsPerClock := 1;
  if GeminiLake then
    PixelsPerClock := 2;
  { The guardband is 100% from display 9. }
  Result := (PixelRate + PixelsPerClock - 1) div PixelsPerClock;
  if not Audio then
    Exit;
  if DisplayPort and (LinkRate >= 540000) and (Lanes = 4) then
  begin
    if GeminiLake and (Result < 316800) then
      Result := 316800
    else if not GeminiLake and (Result < 432000) then
      Result := 432000;
  end;
  if Result < 2 * 96000 then
    Result := 2 * 96000;
end;

procedure DecodeGen9Cdclk(PllEnable, PllControl, CdclkControl: LongWord; out Configuration: TGen9CdclkConfiguration);
var
  Divider: LongWord;
begin
  if ((PllEnable and Gen9DePllEnableBit) = 0) or ((PllEnable and Gen9DePllLock) = 0) then
    Configuration.Vco := 0
  else
    Configuration.Vco := (PllControl and Gen9DePllRatioMask) * Gen9CdclkReference;
  if Configuration.Vco = 0 then
    Configuration.Cdclk := Gen9CdclkReference
  else
  begin
    case (CdclkControl shr Gen9Cd2xDividerShift) and Gen9Cd2xDividerMask of
      Gen9Cd2xDivider1: Divider := 2;
      Gen9Cd2xDivider15: Divider := 3;
      Gen9Cd2xDivider2: Divider := 4;
    else
      Divider := 8;
    end;
    Configuration.Cdclk := DivRoundClosest(Configuration.Vco, Divider);
  end;
  Configuration.VoltageLevel := Gen9CdclkVoltageLevel(Configuration.Cdclk);
end;

function Gen9CdclkControlValue(Cdclk, Vco: LongWord; Pipe: LongInt): LongWord;
var
  Divider: LongWord;
begin
  { cdclk_divider: 2 x the CD2X divider, rounded to the closest. }
  if (Vco = 0) or (Cdclk = 0) then
    Divider := 2
  else
    Divider := DivRoundClosest(Vco, Cdclk);
  case Divider of
    3: Result := LongWord(Gen9Cd2xDivider15) shl Gen9Cd2xDividerShift;
    4: Result := LongWord(Gen9Cd2xDivider2) shl Gen9Cd2xDividerShift;
    8: Result := LongWord(Gen9Cd2xDivider4) shl Gen9Cd2xDividerShift;
  else
    Result := LongWord(Gen9Cd2xDivider1) shl Gen9Cd2xDividerShift;
  end;
  if Pipe < 0 then
    Result := Result or (LongWord(Gen9Cd2xPipeNone) shl Gen9Cd2xPipeShift)
  else
    Result := Result or (LongWord(Pipe) shl Gen9Cd2xPipeShift);
  { The SSA precharge on from 500 MHz (Broxton and Gemini Lake). }
  if Cdclk >= 500000 then
    Result := Result or Gen9SsaPrechargeEnable;
  { skl_cdclk_decimal. }
  Result := Result or (DivRoundClosest(Cdclk - 1000, 500) and Gen9CdclkDecimalMask);
end;

end.
