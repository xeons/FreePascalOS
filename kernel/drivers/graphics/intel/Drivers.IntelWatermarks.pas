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

  The computation follows Linux's drivers/gpu/drm/i915/display/
  skl_watermark.c (skl_wm_method1, skl_wm_method2,
  skl_compute_plane_wm for linear surfaces on display 11-14, the
  plane's blocks per line) and its 16.16 fixed point helpers:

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
  Plane watermarks and the display buffer (DDB) for modesetting
  (docs/architecture/intel-graphics.md, "Full modesetting"): how many 512-byte blocks of
  the DDB a linear plane needs at each latency level (the memory
  latencies pcode reports, in microseconds) for a mode, as PLANE_WM
  values, and a pipe's share of the DDB split between its primary plane
  and its cursor. Pure: tested on the host.
}
unit Drivers.IntelWatermarks;

{$mode objfpc}

interface

const
  DbufBlockBytes = 512;
  MaximumWatermarkLevels = 8;
  { Display 13's PLANE_WM fields. }
  PlaneWatermarkEnable = LongWord(1) shl 31;
  PlaneWatermarkLinesShift = 14;
  PlaneWatermarkLinesMask = $1FFF;
  PlaneWatermarkBlocksMask = $FFF;
  MaximumWatermarkLines = 255;

type
  TWatermarkLevel = record
    Enabled: Boolean;
    Blocks: LongWord;
    Lines: LongWord;
    MinimumAllocation: LongWord;
  end;

  TPlaneWatermarks = record
    Levels: array[0..MaximumWatermarkLevels - 1] of TWatermarkLevel;
    LevelCount: LongInt;
  end;

  TPlaneGeometry = record
    { The pipe's pixel rate (kHz), its horizontal total; the plane's
      width in pixels and bytes per pixel. }
    PixelRate: LongWord;
    HorizontalTotal: LongWord;
    Width: LongWord;
    BytesPerPixel: LongWord;
  end;

{ The watermarks of a linear plane for Latencies (us; 0 ends the list),
  as display 11-14 compute them. }
procedure ComputeLinearPlaneWatermarks(const Geometry: TPlaneGeometry; const Latencies: array of LongWord;
  out Watermarks: TPlaneWatermarks);
{ PLANE_WM for a level (0 if not enabled). }
function EncodePlaneWatermark(const Level: TWatermarkLevel): LongWord;
{ The highest level whose minimum allocation fits Blocks. }
function HighestFittingLevel(const Watermarks: TPlaneWatermarks; Blocks: LongWord): LongInt;
{ A pipe's DDB range [Start, End) split: the cursor its fixed blocks at
  the end, the primary plane the rest (start, end of each). }
procedure SplitPipeDdb(Start, Finish, CursorBlocks: LongWord; out PrimaryStart, PrimaryEnd, CursorStart,
  CursorEnd: LongWord);

implementation

const
  FixedOne = 65536;

{ 16.16 fixed point, as i915's uint_fixed_16_16_t (saturating). }
function DivFixed(Value, Divisor: QWord): QWord;
begin
  Result := (Value shl 16 + Divisor - 1) div Divisor;
end;

function FixedRoundUp(Value: QWord): LongWord;
begin
  Result := LongWord((Value + FixedOne - 1) shr 16);
end;

function DivRoundUpFixed(Value, Divisor: QWord): LongWord;
begin
  Result := LongWord((Value + Divisor - 1) div Divisor);
end;

procedure ComputeLinearPlaneWatermarks(const Geometry: TPlaneGeometry; const Latencies: array of LongWord;
  out Watermarks: TPlaneWatermarks);
var
  BytesPerLine: LongWord;
  BlocksPerLine: QWord;
  LineTime: LongWord;
  Level: LongInt;
  Latency: QWord;
  Method1: QWord;
  Method2: QWord;
  Selected: QWord;
  Blocks: LongWord;
  Lines: LongWord;
  Minimum: LongWord;
  PreviousBlocks: LongWord;
  PreviousLines: LongWord;
begin
  for Level := 0 to MaximumWatermarkLevels - 1 do
  begin
    Watermarks.Levels[Level].Enabled := False;
    Watermarks.Levels[Level].Blocks := 0;
    Watermarks.Levels[Level].Lines := 0;
    Watermarks.Levels[Level].MinimumAllocation := 0;
  end;
  Watermarks.LevelCount := 0;
  BytesPerLine := Geometry.Width * Geometry.BytesPerPixel;
  { Linear: blocks per line rounded up, plus one (display 10+). }
  BlocksPerLine := QWord((BytesPerLine + DbufBlockBytes - 1) div DbufBlockBytes + 1) shl 16;
  LineTime := (Geometry.HorizontalTotal * 1000 + Geometry.PixelRate - 1) div Geometry.PixelRate;
  PreviousBlocks := 0;
  PreviousLines := 0;
  for Level := 0 to High(Latencies) do
  begin
    if (Level >= MaximumWatermarkLevels) or (Latencies[Level] = 0) then
      Break;
    Inc(Watermarks.LevelCount);
    Latency := Latencies[Level];
    Method1 := DivFixed(Latency * Geometry.PixelRate * Geometry.BytesPerPixel, 1000 * DbufBlockBytes) + FixedOne;
    Method2 := ((Latency * Geometry.PixelRate + QWord(Geometry.HorizontalTotal) * 1000 - 1) div
      (QWord(Geometry.HorizontalTotal) * 1000)) * BlocksPerLine;
    if ((Geometry.BytesPerPixel * Geometry.HorizontalTotal) div DbufBlockBytes < 1) and
       (BytesPerLine div DbufBlockBytes < 1) then
      Selected := Method2
    else if Latency >= LineTime then
      Selected := Method2
    else
      Selected := Method1;
    Blocks := FixedRoundUp(Selected) + 1;
    if Blocks < FixedRoundUp(BlocksPerLine) then
      Blocks := FixedRoundUp(BlocksPerLine);
    Lines := DivRoundUpFixed(Selected, BlocksPerLine);
    if Blocks < PreviousBlocks then
      Blocks := PreviousBlocks;
    if Lines < PreviousLines then
      Lines := PreviousLines;
    Minimum := Blocks + (Blocks + 9) div 10;
    if Lines > MaximumWatermarkLines then
    begin
      Watermarks.Levels[Level].MinimumAllocation := $FFFF;
      Continue;
    end;
    Watermarks.Levels[Level].Enabled := True;
    Watermarks.Levels[Level].Blocks := Blocks;
    Watermarks.Levels[Level].Lines := Lines;
    if Minimum < Blocks then
      Minimum := Blocks;
    Watermarks.Levels[Level].MinimumAllocation := Minimum + 1;
    PreviousBlocks := Blocks;
    PreviousLines := Lines;
  end;
end;

function EncodePlaneWatermark(const Level: TWatermarkLevel): LongWord;
begin
  if not Level.Enabled then
    Exit(0);
  Result := PlaneWatermarkEnable or ((Level.Lines and PlaneWatermarkLinesMask) shl PlaneWatermarkLinesShift) or
    (Level.Blocks and PlaneWatermarkBlocksMask);
end;

function HighestFittingLevel(const Watermarks: TPlaneWatermarks; Blocks: LongWord): LongInt;
var
  Level: LongInt;
begin
  Result := -1;
  for Level := 0 to Watermarks.LevelCount - 1 do
    if Watermarks.Levels[Level].Enabled and (Watermarks.Levels[Level].MinimumAllocation <= Blocks) then
      Result := Level
    else
      Break;
end;

procedure SplitPipeDdb(Start, Finish, CursorBlocks: LongWord; out PrimaryStart, PrimaryEnd, CursorStart,
  CursorEnd: LongWord);
begin
  CursorEnd := Finish;
  if Finish - Start > CursorBlocks then
    CursorStart := Finish - CursorBlocks
  else
    CursorStart := Start;
  PrimaryStart := Start;
  PrimaryEnd := CursorStart;
end;

end.
