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

  The allocation follows Linux's drivers/gpu/drm/i915/display/
  skl_watermark.c (skl_crtc_allocate_ddb, intel_crtc_ddb_weight,
  intel_crtc_dbuf_weights, skl_cursor_allocation,
  skl_crtc_allocate_plane_ddb, _skl_allocate_plane_ddb,
  skl_check_wm_level, skl_need_wm_copy_wa, skl_ddb_entry_write),
  intel_display.c (skl_linetime_wm) and intel_display_device.c (the DBUF
  sizes):

  Copyright 2006-2022 Intel Corporation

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
  The display buffer (DDB) of Broxton and Gemini Lake shared out
  (docs/architecture/intel-graphics-gen9.md, "Watermarks and the DDB"):
  one slice of 508 blocks (Broxton) or 1020 (Gemini Lake), split among
  the active pipes in proportion to their widths; in a pipe's share the
  cursor's fixed part at the end (32 blocks with one pipe, 8 with more,
  or what a 256-pixel cursor needs at the highest level that fits), then
  the highest watermark level whose planes' blocks fit, each plane given
  its blocks at that level plus the rest by data rate, the levels above
  turned off (their blocks and lines copied from the level below, Linux's
  skl_need_wm_copy_wa) and the transition watermark dropped if it does
  not fit. Tested on the host.
}
unit Drivers.IntelGen9Ddb;

{$mode objfpc}

interface

uses
  Drivers.IntelGen9Watermarks,
  Drivers.IntelGen9Prefill;

const
  BroxtonDbufBlocks = 512 - 4;
  GeminiLakeDbufBlocks = 1024 - 4;
  Gen9CursorAllocationWidth = 256;
  Gen9MaximumDdbPipes = 3;

type
  TGen9DdbEntry = record
    { Blocks [Start, Finish). }
    Start: LongWord;
    Finish: LongWord;
  end;

  TGen9PipePlanes = record
    PrimaryOn: Boolean;
    Primary: TGen9PlaneGeometry;
    PrimaryHeight: LongWord;
    CursorOn: Boolean;
    Cursor: TGen9PlaneGeometry;
    { The pipe's timing for skl_wm_check_vblank (VerticalTotal 0: not
      checked). }
    Timing: TGen9PrefillTiming;
  end;

  TGen9PipeAllocation = record
    { The highest level all planes reach (-1: the pipe does not fit),
      and the highest the vertical blank allows. }
    Level: LongInt;
    VblankLevel: LongInt;
    Primary: TGen9DdbEntry;
    Cursor: TGen9DdbEntry;
    PrimaryWatermarks: TGen9PlaneWatermarks;
    CursorWatermarks: TGen9PlaneWatermarks;
  end;

function Gen9DbufBlocks(GeminiLake: Boolean): LongWord;
function Gen9DdbSize(const Entry: TGen9DdbEntry): LongWord;
{ skl_crtc_allocate_ddb for every pipe: Widths[n] the pipe's width (0
  when it is off). }
procedure SplitGen9Ddb(DbufBlocks: LongWord; const Widths: array of LongWord; out Entries: array of TGen9DdbEntry);
{ skl_crtc_allocate_plane_ddb for one pipe with a primary plane and a
  cursor (ActivePipes for the cursor's share), after skl_wm_check_vblank;
  False if not even level 0 fits the DDB or the vertical blank. }
function AllocateGen9PipeDdb(const Share: TGen9DdbEntry; ActivePipes: LongInt; const Planes: TGen9PipePlanes;
  const Latencies: TGen9Latencies; out Allocation: TGen9PipeAllocation): Boolean;
{ PLANE_BUF_CFG / CUR_BUF_CFG. }
function Gen9DdbEntryValue(const Entry: TGen9DdbEntry): LongWord;
{ skl_linetime_wm (WM_LINETIME): line time in 1/8 us, halved with IPC
  on Broxton and Gemini Lake (WA #1135), at most 1FFh. }
function Gen9LineTimeWatermark(HorizontalTotal, PixelRate: LongWord; IpcEnabled: Boolean): LongWord;

implementation

uses
  Runtime.Memory;

function Gen9DbufBlocks(GeminiLake: Boolean): LongWord;
begin
  if GeminiLake then
    Result := GeminiLakeDbufBlocks
  else
    Result := BroxtonDbufBlocks;
end;

function Gen9DdbSize(const Entry: TGen9DdbEntry): LongWord;
begin
  if Entry.Finish > Entry.Start then
    Result := Entry.Finish - Entry.Start
  else
    Result := 0;
end;

procedure SplitGen9Ddb(DbufBlocks: LongWord; const Widths: array of LongWord; out Entries: array of TGen9DdbEntry);
var
  Pipe: LongInt;
  Other: LongInt;
  Total: LongWord;
  Before: LongWord;
begin
  Total := 0;
  for Pipe := 0 to High(Widths) do
    Inc(Total, Widths[Pipe]);
  for Pipe := 0 to High(Entries) do
  begin
    Entries[Pipe].Start := 0;
    Entries[Pipe].Finish := 0;
    if (Pipe > High(Widths)) or (Widths[Pipe] = 0) then
      Continue;
    Before := 0;
    for Other := 0 to Pipe - 1 do
      Inc(Before, Widths[Other]);
    Entries[Pipe].Start := LongWord(QWord(DbufBlocks) * Before div Total);
    Entries[Pipe].Finish := LongWord(QWord(DbufBlocks) * (Before + Widths[Pipe]) div Total);
  end;
end;

function CursorAllocation(const Planes: TGen9PipePlanes; ActivePipes: LongInt;
  const Latencies: TGen9Latencies): LongWord;
var
  Geometry: TGen9PlaneGeometry;
  Watermarks: TGen9PlaneWatermarks;
  Level: LongInt;
  Minimum: LongWord;
begin
  { A 256-pixel ARGB linear cursor at the pipe's rate. }
  Geometry := Planes.Primary;
  Geometry.Width := Gen9CursorAllocationWidth;
  Geometry.BytesPerPixel := 4;
  Geometry.XTiled := False;
  ComputeGen9PlaneWatermarks(Geometry, Latencies, Watermarks);
  Minimum := 0;
  for Level := 0 to Gen9WatermarkLevels - 1 do
  begin
    if Watermarks.Levels[Level].MinimumAllocation = $FFFF then
      Break;
    Minimum := Watermarks.Levels[Level].MinimumAllocation;
  end;
  if ActivePipes = 1 then
    Result := 32
  else
    Result := 8;
  if Minimum > Result then
    Result := Minimum;
end;

{ skl_check_wm_level for the levels above the reached one, then the
  copy of the level below into a level turned off. }
procedure TrimLevels(var Watermarks: TGen9PlaneWatermarks; Reached: LongInt; Blocks: LongWord);
var
  Level: LongInt;
begin
  for Level := Reached + 1 to Gen9WatermarkLevels - 1 do
  begin
    if Watermarks.Levels[Level].MinimumAllocation > Blocks then
      ZeroMemory(@Watermarks.Levels[Level], SizeOf(TGen9WatermarkLevel));
    if not Watermarks.Levels[Level].Enabled then
    begin
      Watermarks.Levels[Level].Blocks := Watermarks.Levels[Level - 1].Blocks;
      Watermarks.Levels[Level].Lines := Watermarks.Levels[Level - 1].Lines;
      Watermarks.Levels[Level].IgnoreLines := Watermarks.Levels[Level - 1].IgnoreLines;
    end;
  end;
  if Watermarks.Transition.MinimumAllocation > Blocks then
    ZeroMemory(@Watermarks.Transition, SizeOf(TGen9WatermarkLevel));
end;

procedure NoWatermarks(out Watermarks: TGen9PlaneWatermarks);
begin
  ZeroMemory(@Watermarks, SizeOf(Watermarks));
end;

function AllocateGen9PipeDdb(const Share: TGen9DdbEntry; ActivePipes: LongInt; const Planes: TGen9PipePlanes;
  const Latencies: TGen9Latencies; out Allocation: TGen9PipeAllocation): Boolean;
var
  Size: LongWord;
  CursorSize: LongWord;
  Level: LongInt;
  Blocks: LongWord;
  PrimarySize: LongWord;
  Wm0Lines: LongWord;
begin
  ZeroMemory(@Allocation, SizeOf(Allocation));
  Allocation.Level := -1;
  Allocation.VblankLevel := Gen9WatermarkLevels - 1;
  Size := Gen9DdbSize(Share);
  if Size = 0 then
    Exit(False);
  if Planes.PrimaryOn then
    ComputeGen9PlaneWatermarks(Planes.Primary, Latencies, Allocation.PrimaryWatermarks)
  else
    NoWatermarks(Allocation.PrimaryWatermarks);
  if Planes.CursorOn then
    ComputeGen9PlaneWatermarks(Planes.Cursor, Latencies, Allocation.CursorWatermarks)
  else
    NoWatermarks(Allocation.CursorWatermarks);
  { skl_build_pipe_wm's skl_wm_check_vblank: the levels whose prefill
    does not fit the vertical blank are off, and without level 0 the
    pipe is refused. }
  if Planes.Timing.VerticalTotal <> 0 then
  begin
    Wm0Lines := Allocation.PrimaryWatermarks.Levels[0].Lines;
    if Allocation.CursorWatermarks.Levels[0].Lines > Wm0Lines then
      Wm0Lines := Allocation.CursorWatermarks.Levels[0].Lines;
    Allocation.VblankLevel := Gen9MaximumLevelForVblank(Planes.Timing, Latencies, Wm0Lines);
    if Allocation.VblankLevel < 0 then
      Exit(False);
    LimitGen9WatermarksToVblank(Allocation.PrimaryWatermarks, Allocation.VblankLevel);
    LimitGen9WatermarksToVblank(Allocation.CursorWatermarks, Allocation.VblankLevel);
  end;
  CursorSize := CursorAllocation(Planes, ActivePipes, Latencies);
  if CursorSize > Size then
    Exit(False);
  Allocation.Cursor.Start := Share.Finish - CursorSize;
  Allocation.Cursor.Finish := Share.Finish;
  Dec(Size, CursorSize);
  { The highest level the primary's blocks fit at, the cursor's in its
    share. }
  Blocks := 0;
  for Level := Gen9WatermarkLevels - 1 downto 0 do
  begin
    if Allocation.CursorWatermarks.Levels[Level].MinimumAllocation > CursorSize then
      Continue;
    Blocks := Allocation.PrimaryWatermarks.Levels[Level].MinimumAllocation;
    if Blocks <= Size then
    begin
      Allocation.Level := Level;
      Break;
    end;
  end;
  if Allocation.Level < 0 then
    Exit(False);
  Dec(Size, Blocks);
  { The primary is the only plane with a data rate: it takes the rest. }
  PrimarySize := Blocks;
  if Planes.PrimaryOn and (Planes.Primary.Width <> 0) and (Planes.PrimaryHeight <> 0) then
    Inc(PrimarySize, Size);
  if PrimarySize <> 0 then
  begin
    Allocation.Primary.Start := Share.Start;
    Allocation.Primary.Finish := Share.Start + PrimarySize;
  end;
  TrimLevels(Allocation.PrimaryWatermarks, Allocation.Level, Gen9DdbSize(Allocation.Primary));
  TrimLevels(Allocation.CursorWatermarks, Allocation.Level, Gen9DdbSize(Allocation.Cursor));
  Result := True;
end;

function Gen9DdbEntryValue(const Entry: TGen9DdbEntry): LongWord;
begin
  if Entry.Finish = 0 then
    Exit(0);
  Result := (((Entry.Finish - 1) and $1FFF) shl 16) or (Entry.Start and $1FFF);
end;

function Gen9LineTimeWatermark(HorizontalTotal, PixelRate: LongWord; IpcEnabled: Boolean): LongWord;
begin
  if PixelRate = 0 then
    Exit(0);
  Result := (HorizontalTotal * 1000 * 8 + PixelRate - 1) div PixelRate;
  if IpcEnabled then
    Result := Result div 2;
  if Result > $1FF then
    Result := $1FF;
end;

end.
