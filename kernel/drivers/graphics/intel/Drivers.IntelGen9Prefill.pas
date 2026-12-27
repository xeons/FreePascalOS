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

  The prefill check follows Linux's drivers/gpu/drm/i915/display/
  skl_prefill.c (prefill_usecs_to_lines, prefill_init, prefill_adjust,
  prefill_lines_full, skl_prefill_vblank_too_short), skl_watermark.c
  (skl_max_wm0_lines, skl_max_wm_level_for_vblank, skl_wm_check_vblank),
  skl_scaler.c (skl_scaler_1st_prefill_lines) and intel_cdclk.c
  (intel_cdclk_prefill_adjustment_worst, bxt_calc_cdclk and the BXT and
  GLK CDCLK tables):

  Copyright 2006-2025 Intel Corporation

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
  Whether a pipe's vertical blank leaves time to prefill the planes
  before the active area (docs/architecture/intel-graphics-gen9.md,
  "Watermarks and the DDB"): the frame start delay, 20 us of
  translation walks, the first scaler's 4 lines when the pipe scales
  and the deepest level 0 watermark's lines (the last two slowed by the
  pixel rate to CDCLK ratio), then each watermark level's latency; the
  levels whose prefill does not fit are turned off, and a pipe whose
  level 0 does not fit is refused. Lines are 16.16 fixed point as in
  Linux. Tested on the host.
}
unit Drivers.IntelGen9Prefill;

{$mode objfpc}

interface

uses
  Drivers.IntelGen9Watermarks;

type
  TGen9PrefillTiming = record
    DisplayVersion: LongInt;
    { The mode's clock (kHz), horizontal total, vertical total and the
      line its vertical blank starts on. }
    Clock: LongWord;
    HorizontalTotal: LongWord;
    VerticalTotal: LongWord;
    VblankStart: LongWord;
    { A pipe scaler is in use. }
    Scaled: Boolean;
  end;

{ prefill_usecs_to_lines (16.16). }
function Gen9PrefillLines(const Timing: TGen9PrefillTiming; Microseconds: LongWord): QWord;
{ skl_prefill_init's full prefill (16.16) with Wm0Lines the deepest
  level 0 watermark's lines. }
function Gen9FullPrefill(const Timing: TGen9PrefillTiming; Wm0Lines: LongWord): QWord;
{ skl_max_wm_level_for_vblank: the deepest level whose prefill fits the
  vertical blank (-1: none, the pipe is refused). A level of latency 0
  is skipped, but level 0 is tried with none (Linux's latency 0 for
  wm0), also when pcode gave no latencies. }
function Gen9MaximumLevelForVblank(const Timing: TGen9PrefillTiming; const Latencies: TGen9Latencies;
  Wm0Lines: LongWord): LongInt;
{ skl_wm_check_vblank for the planes' watermarks: the levels above
  MaximumLevel turned off (their blocks and allocation kept). }
procedure LimitGen9WatermarksToVblank(var Watermarks: TGen9PlaneWatermarks; MaximumLevel: LongInt);

implementation

const
  OneLine = QWord($10000);
  FrameStartDelay = 1;
  TranslationWalkMicroseconds = 20;
  FirstScalerLines = 4;
  BroxtonCdclks: array[0..4] of LongWord = (144000, 288000, 384000, 576000, 624000);
  GeminiLakeCdclks: array[0..2] of LongWord = (79200, 158400, 316800);

function DivideRoundingUp(Value, Divisor: QWord): QWord;
begin
  Result := (Value + Divisor - 1) div Divisor;
end;

function Gen9PrefillLines(const Timing: TGen9PrefillTiming; Microseconds: LongWord): QWord;
begin
  if Timing.HorizontalTotal = 0 then
    Exit(0);
  Result := DivideRoundingUp(QWord(Timing.Clock) * (QWord(Microseconds) shl 16), QWord(Timing.HorizontalTotal) * 1000);
end;

{ bxt_calc_cdclk: the table's first CDCLK at least Minimum, else its
  highest. }
function TableCdclk(GeminiLake: Boolean; Minimum: LongWord): LongWord;
var
  Index: LongInt;
begin
  if GeminiLake then
  begin
    for Index := 0 to High(GeminiLakeCdclks) do
      if GeminiLakeCdclks[Index] >= Minimum then
        Exit(GeminiLakeCdclks[Index]);
    Exit(GeminiLakeCdclks[High(GeminiLakeCdclks)]);
  end;
  for Index := 0 to High(BroxtonCdclks) do
    if BroxtonCdclks[Index] >= Minimum then
      Exit(BroxtonCdclks[Index]);
  Result := BroxtonCdclks[High(BroxtonCdclks)];
end;

{ intel_cdclk_prefill_adjustment_worst: the pipe at the least CDCLK its
  pixel rate allows (2 pixels a clock from display 10, HAS_2PPC). }
function CdclkAdjustment(const Timing: TGen9PrefillTiming): QWord;
var
  PixelsPerClock: LongWord;
  Cdclk: LongWord;
begin
  if Timing.DisplayVersion >= 10 then
    PixelsPerClock := 2
  else
    PixelsPerClock := 1;
  { _intel_pixel_rate_to_cdclk with the guardband of 100. }
  Cdclk := TableCdclk(Timing.DisplayVersion >= 10,
    LongWord(DivideRoundingUp(QWord(Timing.Clock) * 100, 100 * PixelsPerClock)));
  Result := DivideRoundingUp(QWord(Timing.Clock) shl 16, QWord(PixelsPerClock) * Cdclk);
  if Result > OneLine then
    Result := OneLine;
end;

function Gen9FullPrefill(const Timing: TGen9PrefillTiming; Wm0Lines: LongWord): QWord;
var
  Fixed: QWord;
  Lines: QWord;
begin
  Fixed := QWord(FrameStartDelay) shl 16 + Gen9PrefillLines(Timing, TranslationWalkMicroseconds);
  { prefill_lines_nocdclk: no DSC and no second scaler here; the
    scalers' adjustments are 1.0. }
  Lines := QWord(Wm0Lines) shl 16;
  if Timing.Scaled then
    Inc(Lines, QWord(FirstScalerLines) shl 16);
  Result := Fixed + DivideRoundingUp(Lines * CdclkAdjustment(Timing), OneLine);
end;

function Gen9MaximumLevelForVblank(const Timing: TGen9PrefillTiming; const Latencies: TGen9Latencies;
  Wm0Lines: LongWord): LongInt;
var
  Level: LongInt;
  Latency: LongWord;
  Guardband: QWord;
  Full: QWord;
begin
  if Timing.VerticalTotal <= Timing.VblankStart then
    Guardband := 0
  else
    Guardband := QWord(Timing.VerticalTotal - Timing.VblankStart) shl 16;
  Full := Gen9FullPrefill(Timing, Wm0Lines);
  for Level := Gen9WatermarkLevels - 1 downto 0 do
  begin
    Latency := Latencies[Level];
    if (Latency = 0) and (Level > 0) then
      Continue;
    if Level = 0 then
      Latency := 0;
    if Guardband >= Full + Gen9PrefillLines(Timing, Latency) then
      Exit(Level);
  end;
  Result := -1;
end;

procedure LimitGen9WatermarksToVblank(var Watermarks: TGen9PlaneWatermarks; MaximumLevel: LongInt);
var
  Level: LongInt;
begin
  for Level := MaximumLevel + 1 to Gen9WatermarkLevels - 1 do
    Watermarks.Levels[Level].Enabled := False;
end;

end.
