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

  The DDB shares and their order follow Linux's drivers/gpu/drm/i915/
  display/skl_watermark.c (skl_compute_ddb), intel_display.c
  (skl_commit_modeset_enables) and skl_universal_plane.c
  (skl_write_plane_wm, skl_write_cursor_wm):

  Copyright 2012-2022 Intel Corporation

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
  The display buffer of Broxton and Gemini Lake shared among the lit
  pipes (docs/architecture/intel-graphics-gen9.md, "Watermarks and the
  DDB"): the allocation of Drivers.IntelGen9Ddb written to the planes'
  buffer and watermark registers, the pipes that shrink first.
}
unit Drivers.IntelGen9PipeBuffers;

{$mode objfpc}

interface

uses
  Abi.Graphics,
  Drivers.IntelGpuState,
  Drivers.IntelGen9Ddb;

{ skl_write_plane_wm / skl_write_cursor_wm for the primary plane and
  cursor, and their buffers; Arm writes PLANE_SURF / CURBASE again to
  latch them on a lit plane. }
procedure WriteGen9PipeDdb(Gpu: PIntelGpu; Pipe: LongInt; const Allocation: TGen9PipeAllocation; Arm: Boolean);
{ The DDB shared out again among the lit pipes and Lighting (-1: none)
  at Mode; the lit ones written (shrinking first, a vblank waited after
  each), Lighting's share returned for its first commit. False if a
  pipe's planes do not fit level 0. }
function RedistributeGen9Ddb(Gpu: PIntelGpu; Lighting: LongInt; const Mode: TDrmModeModeinfo;
  out Allocation: TGen9PipeAllocation): Boolean;

implementation

uses
  Runtime.Memory,
  Drivers.IntelMmio,
  Drivers.IntelDisplayRegisters,
  Drivers.IntelGen9State,
  Drivers.IntelGen9Watermarks,
  Drivers.IntelGen9Cdclk;

const
  DisplayArbitrationControl2 = $45004;
  DisplayIpcEnable = $8;
  CursorWidth = 64;
  { PLANE_NV12_BUF_CFG (display 9 and 10): no Y plane share for RGB. }
  PlaneNv12BufferConfiguration = $70278;

function GeminiLake(Gpu: PIntelGpu): Boolean;
begin
  Result := Gpu^.Facts.DisplayVersion >= 10;
end;

procedure PlanesOf(Gpu: PIntelGpu; const Mode: TDrmModeModeinfo; out Planes: TGen9PipePlanes);
begin
  ZeroMemory(@Planes, SizeOf(Planes));
  Planes.PrimaryOn := True;
  Planes.Primary.DisplayVersion := Gpu^.Facts.DisplayVersion;
  Planes.Primary.PixelRate := Mode.Clock;
  Planes.Primary.HorizontalTotal := Mode.Htotal;
  Planes.Primary.Width := Mode.Hdisplay;
  Planes.Primary.BytesPerPixel := 4;
  Planes.Primary.IpcEnabled := (IntelRead32(Gpu^.Mmio, DisplayArbitrationControl2) and DisplayIpcEnable) <> 0;
  Planes.PrimaryHeight := Mode.Vdisplay;
  Planes.CursorOn := True;
  Planes.Cursor := Planes.Primary;
  Planes.Cursor.Width := CursorWidth;
  Planes.Timing.DisplayVersion := Gpu^.Facts.DisplayVersion;
  Planes.Timing.Clock := Mode.Clock;
  Planes.Timing.HorizontalTotal := Mode.Htotal;
  Planes.Timing.VerticalTotal := Mode.Vtotal;
  Planes.Timing.VblankStart := Mode.Vdisplay;
end;

procedure WriteGen9PipeDdb(Gpu: PIntelGpu; Pipe: LongInt; const Allocation: TGen9PipeAllocation; Arm: Boolean);
var
  Level: LongInt;
  Readout: ^TIntelPipeReadout;
begin
  Readout := @Gpu^.Pipes[Pipe].Readout;
  for Level := 0 to Gen9WatermarkLevels - 1 do
  begin
    IntelWrite32(Gpu^.Mmio, PlaneRegister(PlaneWatermark0, Pipe, 0) + LongWord(Level) * 4,
      EncodeGen9Watermark(Allocation.PrimaryWatermarks.Levels[Level]));
    IntelWrite32(Gpu^.Mmio, CursorRegister(CursorWatermark0, Pipe) + LongWord(Level) * 4,
      EncodeGen9Watermark(Allocation.CursorWatermarks.Levels[Level]));
  end;
  IntelWrite32(Gpu^.Mmio, PlaneRegister(PlaneWatermarkTransition, Pipe, 0),
    EncodeGen9Watermark(Allocation.PrimaryWatermarks.Transition));
  IntelWrite32(Gpu^.Mmio, CursorRegister(CursorWatermarkTransition, Pipe),
    EncodeGen9Watermark(Allocation.CursorWatermarks.Transition));
  IntelWrite32(Gpu^.Mmio, PlaneRegister(PlaneBufferConfiguration, Pipe, 0), Gen9DdbEntryValue(Allocation.Primary));
  IntelWrite32(Gpu^.Mmio, PlaneRegister(PlaneNv12BufferConfiguration, Pipe, 0), 0);
  IntelWrite32(Gpu^.Mmio, CursorRegister(CursorBufferConfiguration, Pipe), Gen9DdbEntryValue(Allocation.Cursor));
  Readout^.PlaneBufferStart := Allocation.Primary.Start;
  Readout^.PlaneBufferEnd := Allocation.Primary.Finish;
  Readout^.CursorBufferStart := Allocation.Cursor.Start;
  Readout^.CursorBufferEnd := Allocation.Cursor.Finish;
  Readout^.CursorWatermark0 := EncodeGen9Watermark(Allocation.CursorWatermarks.Levels[0]);
  Gpu^.Gen9.PipeDdb[Pipe].Start := Allocation.Primary.Start;
  Gpu^.Gen9.PipeDdb[Pipe].Finish := Allocation.Cursor.Finish;
  if Arm then
  begin
    IntelWrite32(Gpu^.Mmio, CursorRegister(CursorBase, Pipe), IntelRead32(Gpu^.Mmio, CursorRegister(CursorBase, Pipe)));
    IntelWrite32(Gpu^.Mmio, PlaneRegister(PlaneSurface, Pipe, 0),
      IntelRead32(Gpu^.Mmio, PlaneRegister(PlaneSurface, Pipe, 0)));
  end;
end;

{ skl_compute_ddb for the pipes that will be lit (Lit[n]); the pipes
  already lit get their new shares: those that shrink first with a
  vblank waited (skl_commit_modeset_enables), the others after. False if
  a pipe's planes do not fit even level 0. }
function ShareDdb(Gpu: PIntelGpu; const Lit: array of Boolean; const Modes: array of TDrmModeModeinfo;
  out Allocations: array of TGen9PipeAllocation): Boolean;
var
  Widths: array[0..Gen9Pipes - 1] of LongWord;
  Entries: array[0..Gen9Pipes - 1] of TGen9DdbEntry;
  Planes: TGen9PipePlanes;
  Pipe: LongInt;
  Active: LongInt;
  Shrink: Boolean;
  Round: LongInt;
begin
  Active := 0;
  for Pipe := 0 to Gen9Pipes - 1 do
  begin
    Widths[Pipe] := 0;
    if Lit[Pipe] then
    begin
      Widths[Pipe] := Modes[Pipe].Hdisplay;
      Inc(Active);
    end;
  end;
  SplitGen9Ddb(Gen9DbufBlocks(GeminiLake(Gpu)), Widths, Entries);
  Result := True;
  for Pipe := 0 to Gen9Pipes - 1 do
    if Lit[Pipe] then
    begin
      PlanesOf(Gpu, Modes[Pipe], Planes);
      { A firmware pipe still scaling has its first scaler's prefill. }
      Planes.Timing.Scaled := Gpu^.Pipes[Pipe].Readout.Lit and Gpu^.Pipes[Pipe].Readout.Scaled;
      if not AllocateGen9PipeDdb(Entries[Pipe], Active, Planes, Gpu^.Gen9.Latencies, Allocations[Pipe]) then
        Result := False;
    end;
  if not Result then
    Exit;
  { The lit pipes: shrinking (or moving) ones first, then the others. }
  for Round := 0 to 1 do
  begin
    for Pipe := 0 to Gen9Pipes - 1 do
    begin
      if not Lit[Pipe] or not Gpu^.Pipes[Pipe].Readout.Lit or (Gpu^.Gen9.PipeOutput[Pipe] < 0) then
        Continue;
      Shrink := (Allocations[Pipe].Primary.Start <> Gpu^.Gen9.PipeDdb[Pipe].Start) or
        (Allocations[Pipe].Cursor.Finish < Gpu^.Gen9.PipeDdb[Pipe].Finish);
      if Shrink = (Round = 0) then
      begin
        WriteGen9PipeDdb(Gpu, Pipe, Allocations[Pipe], True);
        WaitForVblank(Gpu, Pipe);
      end;
    end;
  end;
end;

function RedistributeGen9Ddb(Gpu: PIntelGpu; Lighting: LongInt; const Mode: TDrmModeModeinfo;
  out Allocation: TGen9PipeAllocation): Boolean;
var
  Lit: array[0..Gen9Pipes - 1] of Boolean;
  Modes: array[0..Gen9Pipes - 1] of TDrmModeModeinfo;
  Allocations: array[0..Gen9Pipes - 1] of TGen9PipeAllocation;
  Pipe: LongInt;
begin
  for Pipe := 0 to Gen9Pipes - 1 do
  begin
    Lit[Pipe] := Gpu^.Pipes[Pipe].Readout.Lit;
    Modes[Pipe] := Gpu^.Pipes[Pipe].Readout.Mode;
  end;
  if Lighting >= 0 then
  begin
    Lit[Lighting] := True;
    Modes[Lighting] := Mode;
  end;
  Result := ShareDdb(Gpu, Lit, Modes, Allocations);
  if Lighting >= 0 then
    Allocation := Allocations[Lighting]
  else
    ZeroMemory(@Allocation, SizeOf(Allocation));
end;

end.
