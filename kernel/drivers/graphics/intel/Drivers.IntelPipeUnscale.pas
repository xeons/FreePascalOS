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

  The fastset of the pipe's source size follows Linux's
  drivers/gpu/drm/i915/display/intel_display.c (intel_pipe_fastset,
  intel_set_pipe_src_size), skl_scaler.c (skl_detach_scaler),
  skl_universal_plane.c (skl_program_plane_arm) and skl_watermark.c
  (skl_write_plane_wm):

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
  Taking over a pipe the firmware scales (docs/architecture/intel-graphics-gen9.md,
  "Display takeover"): a firmware that shows a smaller framebuffer
  (800x600 on the Asus E210MA's 1366x768 panel) leaves the transcoder at
  the panel's timings, the pipe's source at the framebuffer's size and a
  pipe scaler (the panel fitter) stretching it. The link and clocks stay;
  the first commit makes the pipe's source and plane 1 the mode's size,
  detaches the scalers and writes plane 1's watermarks for the wider
  plane within the DDB share the firmware gave it (Linux's fastset does
  the same, with its own DDB split), all inside the vblank evasion so
  they latch together with the new surface.

  The watermarks are computed at the readout (passive level: pcode is
  asked for the memory latencies); the writes need none of that.
  Display 9 and 10 only: display 12 and 13 keep refusing scaled pipes.
}
unit Drivers.IntelPipeUnscale;

{$mode objfpc}

interface

uses
  Drivers.IntelGpuState,
  Drivers.IntelGen9Watermarks;

{ Whether a lit, scaled pipe can be taken over at its transcoder's mode;
  if so its readout is marked and the watermarks computed (logged).
  Passive level. }
function PrepareIntelPipeUnscale(Gpu: PIntelGpu; Pipe: LongInt): Boolean;
{ The pipe source, scalers and plane 1's size and watermarks written for
  the mode (inside the vblank evasion, before PLANE_SURF). No waits. }
{ pcode's memory latencies for the watermarks (skl_read_wm_latency and
  adjust_wm_latency); all 0 if pcode did not answer. }
function ReadLatencies(Gpu: PIntelGpu; out Latencies: TGen9Latencies): Boolean;
procedure ApplyIntelPipeUnscale(Gpu: PIntelGpu; Pipe: LongInt);

implementation

uses
  Debug.Output,
  Drivers.IntelMmio,
  Drivers.IntelDisplayRegisters,
  Drivers.IntelPcode;

const
  DisplayArbitrationControl2 = $45004;
  DisplayIpcEnable = $8;
  BytesPerPixel = 4;
  PipeScalerWindowPositionA = $68170;
  PipeScalerWindowPositionC = $69170;

function PipeScalerWindowPosition(Pipe, Scaler: LongInt): LongWord;
begin
  if Pipe < 2 then
    Result := PipeScalerWindowPositionA + LongWord(Pipe) * $800
  else
    Result := PipeScalerWindowPositionC + LongWord(Pipe - 2) * $800;
  Result := Result + LongWord(Scaler) * $100;
end;

{ intel_crtc.c: display 9's pipe C has one scaler, the others two. }
{ intel_display_device_info_runtime_init: display 9 and 10 have two
  scalers on pipes A and B, one on C. }
function ScalerCount(Gpu: PIntelGpu; Pipe: LongInt): LongInt;
begin
  if (Gpu^.Facts.DisplayVersion < 11) and (Pipe = 2) then
    Result := 1
  else
    Result := 2;
end;

procedure LogUnscale(Pipe: LongInt; const Readout: TIntelPipeReadout; HighestLevel: LongInt; Reason: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite('pipe ');
  DebugWrite(PipeLetter(Pipe));
  DebugWrite(': the firmware scales ');
  DebugWriteDecimal(Readout.SourceWidth);
  DebugWrite('x');
  DebugWriteDecimal(Readout.SourceHeight);
  DebugWrite(' to ');
  DebugWriteDecimal(Readout.Mode.Hdisplay);
  DebugWrite('x');
  DebugWriteDecimal(Readout.Mode.Vdisplay);
  if Reason <> nil then
  begin
    DebugWrite(': not taken over, ');
    DebugWriteLine(Reason);
  end
  else
  begin
    DebugWrite('; the first commit shows the mode unscaled (watermark levels 0-');
    DebugWriteDecimal(HighestLevel);
    DebugWriteLine(')');
  end;
  DebugEndMessage;
end;

function ReadLatencies(Gpu: PIntelGpu; out Latencies: TGen9Latencies): Boolean;
var
  Low: LongWord;
  High: LongWord;
  Unused: LongWord;
begin
  Low := 0;
  Unused := 0;
  Result := ReadIntelPcode(Gpu, PcodeReadMemoryLatency, Low, Unused);
  High := 1;
  Unused := 0;
  Result := Result and ReadIntelPcode(Gpu, PcodeReadMemoryLatency, High, Unused);
  if not Result then
  begin
    Low := 0;
    High := 0;
  end;
  DecodeGen9Latencies(Low, High, Latencies);
  AdjustGen9Latencies(Latencies);
end;

function PrepareIntelPipeUnscale(Gpu: PIntelGpu; Pipe: LongInt): Boolean;
var
  Readout: ^TIntelPipeReadout;
  Latencies: TGen9Latencies;
  Geometry: TGen9PlaneGeometry;
  Watermarks: TGen9PlaneWatermarks;
  DdbBlocks: LongWord;
  Highest: LongInt;
  Level: LongInt;
begin
  Result := False;
  Readout := @Gpu^.Pipes[Pipe].Readout;
  if (Gpu^.Facts.DisplayVersion >= 11) or not Readout^.Lit or not Readout^.Scaled then
    Exit;
  if (Readout^.PlaneWidth <> Readout^.SourceWidth) or (Readout^.PlaneHeight <> Readout^.SourceHeight) then
  begin
    LogUnscale(Pipe, Readout^, -1, 'its plane does not cover the pipe''s source');
    Exit;
  end;
  if (Readout^.Mode.Clock = 0) or (Readout^.Mode.Hdisplay = 0) or (Readout^.PlaneBufferEnd = 0) then
  begin
    LogUnscale(Pipe, Readout^, -1, 'its clock or its DDB share is unknown');
    Exit;
  end;
  if not ReadLatencies(Gpu, Latencies) then
  begin
    LogUnscale(Pipe, Readout^, -1, 'pcode gave no memory latencies');
    Exit;
  end;
  Geometry.DisplayVersion := Gpu^.Facts.DisplayVersion;
  Geometry.PixelRate := Readout^.Mode.Clock;
  Geometry.HorizontalTotal := Readout^.Mode.Htotal;
  Geometry.Width := Readout^.Mode.Hdisplay;
  Geometry.BytesPerPixel := BytesPerPixel;
  Geometry.XTiled := False;
  Geometry.IpcEnabled := (IntelRead32(Gpu^.Mmio, DisplayArbitrationControl2) and DisplayIpcEnable) <> 0;
  ComputeGen9PlaneWatermarks(Geometry, Latencies, Watermarks);
  { skl_ddb_entry_init_from_hw: the end is inclusive. }
  DdbBlocks := Readout^.PlaneBufferEnd + 1 - Readout^.PlaneBufferStart;
  Highest := FitGen9Watermarks(Watermarks, DdbBlocks);
  if Highest < 0 then
  begin
    LogUnscale(Pipe, Readout^, -1, 'its DDB share is too small for the mode''s width');
    Exit;
  end;
  for Level := 0 to Gen9WatermarkLevels - 1 do
    Readout^.UnscaledWatermarks[Level] := EncodeGen9Watermark(Watermarks.Levels[Level]);
  Readout^.UnscaledTransition := EncodeGen9Watermark(Watermarks.Transition);
  Readout^.Unscale := True;
  LogUnscale(Pipe, Readout^, Highest, nil);
  Result := True;
end;

procedure ApplyIntelPipeUnscale(Gpu: PIntelGpu; Pipe: LongInt);
var
  Readout: ^TIntelPipeReadout;
  Width: LongWord;
  Height: LongWord;
  Scaler: LongInt;
  Level: LongInt;
begin
  Readout := @Gpu^.Pipes[Pipe].Readout;
  if not Readout^.Unscale then
    Exit;
  Width := Readout^.Mode.Hdisplay;
  Height := Readout^.Mode.Vdisplay;
  { intel_set_pipe_src_size: width - 1 in 31:16, height - 1 in 15:0. }
  IntelWrite32(Gpu^.Mmio, TranscoderRegister(PipeSourceSize, Pipe), ((Width - 1) shl 16) or (Height - 1));
  for Scaler := 0 to ScalerCount(Gpu, Pipe) - 1 do
  begin
    IntelWrite32(Gpu^.Mmio, PipeScalerControl(Pipe, Scaler), 0);
    IntelWrite32(Gpu^.Mmio, PipeScalerWindowPosition(Pipe, Scaler), 0);
    IntelWrite32(Gpu^.Mmio, PipeScalerWindowSize(Pipe, Scaler), 0);
  end;
  for Level := 0 to Gen9WatermarkLevels - 1 do
    IntelWrite32(Gpu^.Mmio, PlaneRegister(PlaneWatermark0, Pipe, 0) + LongWord(Level) * 4,
      Readout^.UnscaledWatermarks[Level]);
  IntelWrite32(Gpu^.Mmio, PlaneRegister(PlaneWatermarkTransition, Pipe, 0), Readout^.UnscaledTransition);
  IntelWrite32(Gpu^.Mmio, PlaneRegister(PlaneSize, Pipe, 0), ((Height - 1) shl 16) or (Width - 1));
  Readout^.SourceWidth := Width;
  Readout^.SourceHeight := Height;
  Readout^.PlaneWidth := Width;
  Readout^.PlaneHeight := Height;
  Readout^.Scaled := False;
  Readout^.Unscale := False;
end;

end.
