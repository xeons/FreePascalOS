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

  The watermark rules follow Linux's
  drivers/gpu/drm/i915/display/skl_watermark.c (skl_compute_wm_params,
  skl_wm_method1, skl_wm_method2, skl_compute_plane_wm,
  skl_compute_transition_wm, adjust_wm_latency, skl_read_wm_latency) for
  display versions 9 and 10, and skl_universal_plane_regs.h:

  Copyright 2022 Intel Corporation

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
  The plane watermarks of display 9 (Broxton) and 10 (Gemini Lake)
  (docs/architecture/intel-graphics-gen9.md, "Watermarks"): the memory
  latencies pcode gives sanitized as adjust_wm_latency does, and a
  linear or X-tiled plane's level 0-7 watermarks and transition
  watermark with these versions' rules: no extra block per line or
  method 1 block on display 9 (plus one for X-tiled from 10 only), the
  smaller of the two methods past a line time on 9, lines ignored at
  level 0 on 9, an extra block at levels 1-7 on 9 (Display WA #1126), at
  most 31 lines, no transition watermark on 9 (WaDisableTWM) and 14
  blocks of offset on 10 (Display WA #1140). Pure: tested on the host.
}
unit Drivers.IntelGen9Watermarks;

{$mode objfpc}

interface

const
  Gen9WatermarkLevels = 8;
  { PLANE_WM fields (skl_universal_plane_regs.h). }
  Gen9PlaneWatermarkEnable = LongWord(1) shl 31;
  Gen9PlaneWatermarkIgnoreLines = LongWord(1) shl 30;
  Gen9PlaneWatermarkLinesShift = 14;
  Gen9PlaneWatermarkLinesMask = $1FFF;
  Gen9PlaneWatermarkBlocksMask = $1FFF;

type
  TGen9WatermarkLevel = record
    Enabled: Boolean;
    Blocks: LongWord;
    Lines: LongWord;
    { The DDB blocks the level needs (above its blocks: Bspec's "value >=
      allocation is invalid"); $FFFF: the level is rejected. }
    MinimumAllocation: LongWord;
    IgnoreLines: Boolean;
  end;

  TGen9PlaneWatermarks = record
    Levels: array[0..Gen9WatermarkLevels - 1] of TGen9WatermarkLevel;
    Transition: TGen9WatermarkLevel;
  end;

  TGen9PlaneGeometry = record
    DisplayVersion: LongInt;
    { The plane's pixel rate (kHz: the pipe's clock when not scaled),
      the pipe's horizontal total, the plane's width (pixels) and bytes
      per pixel. }
    PixelRate: LongWord;
    HorizontalTotal: LongWord;
    Width: LongWord;
    BytesPerPixel: LongWord;
    XTiled: Boolean;
    { DISP_ARB_CTL2's IPC enable (transition watermarks need it). }
    IpcEnabled: Boolean;
  end;

  TGen9Latencies = array[0..Gen9WatermarkLevels - 1] of LongWord;

{ skl_read_wm_latency's fields: Low is pcode's reply for levels 0-3,
  High for 4-7, a byte each. }
procedure DecodeGen9Latencies(Low, High: LongWord; out Latencies: TGen9Latencies);
{ adjust_wm_latency for display 9 and 10: levels after a 0 dropped,
  made monotonic, 2 us added to every valid level when level 0 reads 0
  (WaWmMemoryReadLatency). }
procedure AdjustGen9Latencies(var Latencies: TGen9Latencies);
{ skl_compute_wm_levels and skl_compute_transition_wm for one plane. }
procedure ComputeGen9PlaneWatermarks(const Geometry: TGen9PlaneGeometry; const Latencies: TGen9Latencies;
  out Watermarks: TGen9PlaneWatermarks);
{ skl_check_wm_level/skl_check_nv12_wm_level against a DDB share of
  Blocks: the first level that does not fit and every level above it
  turned off, and the transition watermark if it does not fit. Returns
  the highest level left (-1: not even level 0 fits). }
function FitGen9Watermarks(var Watermarks: TGen9PlaneWatermarks; Blocks: LongWord): LongInt;
{ skl_write_wm_level's register value. }
function EncodeGen9Watermark(const Level: TGen9WatermarkLevel): LongWord;

implementation

uses
  Runtime.Memory;

const
  FixedOne = 65536;
  DbufBlockBytes = 512;
  Gen9MaximumLines = 31;
  Rejected = $FFFF;
  { wm_read_latency before display 12. }
  ReadLatencyMicroseconds = 2;

procedure DecodeGen9Latencies(Low, High: LongWord; out Latencies: TGen9Latencies);
var
  Index: LongInt;
begin
  for Index := 0 to 3 do
  begin
    Latencies[Index] := (Low shr (8 * Index)) and $FF;
    Latencies[Index + 4] := (High shr (8 * Index)) and $FF;
  end;
end;

procedure AdjustGen9Latencies(var Latencies: TGen9Latencies);
var
  Level: LongInt;
  Zeroed: LongInt;
begin
  { sanitize_wm_latency: a 0 at level n > 0 turns off the levels above
    it. }
  Level := 1;
  while (Level < Gen9WatermarkLevels) and (Latencies[Level] <> 0) do
    Inc(Level);
  for Zeroed := Level + 1 to Gen9WatermarkLevels - 1 do
    Latencies[Zeroed] := 0;
  { make_wm_latency_monotonic. }
  for Level := 1 to Gen9WatermarkLevels - 1 do
  begin
    if Latencies[Level] = 0 then
      Break;
    if Latencies[Level] < Latencies[Level - 1] then
      Latencies[Level] := Latencies[Level - 1];
  end;
  { WaWmMemoryReadLatency (increase_wm_latency). }
  if Latencies[0] = 0 then
  begin
    Inc(Latencies[0], ReadLatencyMicroseconds);
    for Level := 1 to Gen9WatermarkLevels - 1 do
    begin
      if Latencies[Level] = 0 then
        Break;
      Inc(Latencies[Level], ReadLatencyMicroseconds);
    end;
  end;
end;

{ uint_fixed_16_16_t helpers (i915_fixed.h). }
function DivFixed(Value, Divisor: QWord): QWord;
begin
  Result := ((Value shl 16) + Divisor - 1) div Divisor;
end;

function FixedRoundUp(Value: QWord): LongWord;
begin
  Result := LongWord((Value + FixedOne - 1) shr 16);
end;

function DivRoundUpFixed(Value, Divisor: QWord): LongWord;
begin
  Result := LongWord((Value + Divisor - 1) div Divisor);
end;

function MinimumOf(First, Second: QWord): QWord;
begin
  if First < Second then
    Result := First
  else
    Result := Second;
end;

procedure ComputeLevel(const Geometry: TGen9PlaneGeometry; Level: LongInt; Latency: LongWord;
  BlocksPerLine: QWord; BytesPerLine, LineTime: LongWord; const Previous: TGen9WatermarkLevel;
  out Result_: TGen9WatermarkLevel);
var
  Method1: QWord;
  Method2: QWord;
  Selected: QWord;
  Blocks: LongWord;
  Lines: LongWord;
  HasLines: Boolean;
begin
  Result_.Enabled := False;
  Result_.Blocks := 0;
  Result_.Lines := 0;
  Result_.IgnoreLines := False;
  Result_.MinimumAllocation := Rejected;
  if Latency = 0 then
    Exit;
  { skl_wm_method1 / skl_wm_method2. }
  Method1 := DivFixed(QWord(Latency) * Geometry.PixelRate * Geometry.BytesPerPixel, 1000 * DbufBlockBytes);
  if Geometry.DisplayVersion >= 10 then
    Inc(Method1, FixedOne);
  Method2 := QWord((QWord(Latency) * Geometry.PixelRate + QWord(Geometry.HorizontalTotal) * 1000 - 1) div
    (QWord(Geometry.HorizontalTotal) * 1000)) * BlocksPerLine;
  if ((Geometry.BytesPerPixel * Geometry.HorizontalTotal) div DbufBlockBytes < 1) and
     (BytesPerLine div DbufBlockBytes < 1) then
    Selected := Method2
  else if Latency >= LineTime then
  begin
    if Geometry.DisplayVersion = 9 then
      Selected := MinimumOf(Method1, Method2)
    else
      Selected := Method2;
  end
  else
    Selected := Method1;
  Blocks := FixedRoundUp(Selected) + 1;
  HasLines := (Geometry.DisplayVersion >= 10) or (Level > 0);
  if HasLines and (Blocks < FixedRoundUp(BlocksPerLine)) then
    Blocks := FixedRoundUp(BlocksPerLine);
  Lines := DivRoundUpFixed(Selected, BlocksPerLine);
  { Display WA #1126: skl,bxt,kbl (not Y-tiled: one block). }
  if (Geometry.DisplayVersion = 9) and (Level >= 1) and (Level <= 7) then
    Inc(Blocks);
  if Blocks < Previous.Blocks then
    Blocks := Previous.Blocks;
  if Lines < Previous.Lines then
    Lines := Previous.Lines;
  if not HasLines then
    Lines := 0;
  if Lines > Gen9MaximumLines then
    Exit;
  Result_.Blocks := Blocks;
  Result_.Lines := Lines;
  Result_.MinimumAllocation := Blocks + 1;
  Result_.Enabled := True;
end;

procedure ComputeGen9PlaneWatermarks(const Geometry: TGen9PlaneGeometry; const Latencies: TGen9Latencies;
  out Watermarks: TGen9PlaneWatermarks);
var
  BytesPerLine: LongWord;
  BlocksPerLineWhole: LongWord;
  BlocksPerLine: QWord;
  LineTime: LongWord;
  Level: LongInt;
  Previous: TGen9WatermarkLevel;
  TransitionMinimum: LongWord;
  TransitionAmount: LongWord;
  Blocks: LongWord;
begin
  ZeroMemory(@Watermarks, SizeOf(Watermarks));
  for Level := 0 to Gen9WatermarkLevels - 1 do
    Watermarks.Levels[Level].MinimumAllocation := Rejected;
  Watermarks.Transition.MinimumAllocation := Rejected;
  if (Geometry.PixelRate = 0) or (Geometry.HorizontalTotal = 0) then
    Exit;
  BytesPerLine := Geometry.Width * Geometry.BytesPerPixel;
  BlocksPerLineWhole := (BytesPerLine + DbufBlockBytes - 1) div DbufBlockBytes;
  if not Geometry.XTiled or (Geometry.DisplayVersion >= 10) then
    Inc(BlocksPerLineWhole);
  BlocksPerLine := QWord(BlocksPerLineWhole) shl 16;
  LineTime := (Geometry.HorizontalTotal * 1000 + Geometry.PixelRate - 1) div Geometry.PixelRate;
  ZeroMemory(@Previous, SizeOf(Previous));
  for Level := 0 to Gen9WatermarkLevels - 1 do
  begin
    { skl_wm_latency: the memory bandwidth workaround adds 15 us for
      X-tiled planes on display 9. }
    if (Latencies[Level] <> 0) and Geometry.XTiled and (Geometry.DisplayVersion = 9) then
      ComputeLevel(Geometry, Level, Latencies[Level] + 15, BlocksPerLine, BytesPerLine, LineTime, Previous,
        Watermarks.Levels[Level])
    else
      ComputeLevel(Geometry, Level, Latencies[Level], BlocksPerLine, BytesPerLine, LineTime, Previous,
        Watermarks.Levels[Level]);
    { skl_compute_wm_levels: the next level builds on this one. }
    Previous := Watermarks.Levels[Level];
  end;
  { skl_compute_transition_wm: IPC on, not display 9. }
  if not Geometry.IpcEnabled or (Geometry.DisplayVersion = 9) or not Watermarks.Levels[0].Enabled then
    Exit;
  TransitionMinimum := 14;
  if Geometry.DisplayVersion = 10 then
    TransitionAmount := 0
  else
    TransitionAmount := 10;
  Blocks := Watermarks.Levels[0].Blocks - 1 + TransitionMinimum + TransitionAmount + 1;
  Watermarks.Transition.Blocks := Blocks;
  Watermarks.Transition.MinimumAllocation := Watermarks.Levels[0].MinimumAllocation;
  if Watermarks.Transition.MinimumAllocation < Blocks + 1 then
    Watermarks.Transition.MinimumAllocation := Blocks + 1;
  Watermarks.Transition.Enabled := True;
end;

function FitGen9Watermarks(var Watermarks: TGen9PlaneWatermarks; Blocks: LongWord): LongInt;
var
  Level: LongInt;
  Fits: Boolean;
begin
  Result := -1;
  Fits := True;
  for Level := 0 to Gen9WatermarkLevels - 1 do
  begin
    if Fits and Watermarks.Levels[Level].Enabled and (Watermarks.Levels[Level].MinimumAllocation <= Blocks) then
      Result := Level
    else
    begin
      Fits := False;
      ZeroMemory(@Watermarks.Levels[Level], SizeOf(TGen9WatermarkLevel));
    end;
  end;
  if not Watermarks.Transition.Enabled or (Watermarks.Transition.MinimumAllocation > Blocks) then
    ZeroMemory(@Watermarks.Transition, SizeOf(TGen9WatermarkLevel));
end;

function EncodeGen9Watermark(const Level: TGen9WatermarkLevel): LongWord;
begin
  Result := 0;
  if Level.Enabled then
    Result := Gen9PlaneWatermarkEnable;
  if Level.IgnoreLines then
    Result := Result or Gen9PlaneWatermarkIgnoreLines;
  Result := Result or (Level.Blocks and Gen9PlaneWatermarkBlocksMask) or
    ((Level.Lines and Gen9PlaneWatermarkLinesMask) shl Gen9PlaneWatermarkLinesShift);
end;

end.
