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

  What is read back, and how, follows Linux's
  drivers/gpu/drm/i915/display/intel_display.c (hsw_get_pipe_config,
  intel_get_transcoder_timings), intel_ddi.c (intel_ddi_read_func_ctl) and
  skl_universal_plane.c (skl_get_initial_plane_config):

  Copyright 2006-2007 Intel Corporation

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
  The firmware's display read back (docs/architecture/intel-graphics.md, "Display takeover"):
  for each transcoder the firmware enabled, the DDI port and mode feeding
  it, the timings, the pipe's source size and scaler, plane 1 (format,
  tiling, stride, size, the GGTT address it scans, its DDB share) and
  the cursor's DDB share. The pixel clock is the firmware's EDID's when
  one of its detailed timings has the same totals, else the VBT panel
  timings' for an eDP panel, else measured: the pipe's frame counter
  against the kernel's clock over eight frames.

  Nothing is written. A pipe whose plane the driver cannot take over (a
  format other than 32-bit RGB, tiling, rotation, compression) is
  reported as lit but not taken (TakeOverRefusal).
}
unit Drivers.IntelDisplayReadout;

{$mode objfpc}

interface

uses
  Drivers.IntelGpuState;

{ Reads every pipe into Gpu^.Pipes[].Readout; returns how many are lit. }
function ReadFirmwareDisplay(Gpu: PIntelGpu): LongInt;
{ Why the driver cannot take a lit pipe over (nil: it can). }
function TakeOverRefusal(const Readout: TIntelPipeReadout): PChar;
{ The log lines of a pipe's readout. }
procedure LogPipeReadout(Gpu: PIntelGpu; Pipe: LongInt);

implementation

uses
  Abi.Graphics,
  Runtime.Text,
  Runtime.Memory,
  Kernel.Clock,
  Debug.Output,
  Drivers.Edid,
  Drivers.IntelMmio,
  Drivers.IntelVbt,
  Drivers.IntelDisplayRegisters,
  Drivers.IntelModeTimings;

const
  MeasuredFrames = 8;
  FrameWaitNanoseconds = QWord(200) * 1000 * 1000;
  MeasureNanoseconds = QWord(600) * 1000 * 1000;
  LowestRefreshMillihertz = 20000;
  HighestRefreshMillihertz = 500000;
  { Bytes of a linear stride unit, an X tile's row. }
  LinearStrideUnit = 64;
  XTileStrideUnit = 512;

function ReadTimings(Gpu: PIntelGpu; Pipe, Transcoder: LongInt): TIntelTimingRegisters;
begin
  Result.Htotal := IntelRead32(Gpu^.Mmio, TranscoderRegister(TranscoderHtotal, Transcoder));
  Result.Hblank := IntelRead32(Gpu^.Mmio, TranscoderRegister(TranscoderHblank, Transcoder));
  Result.Hsync := IntelRead32(Gpu^.Mmio, TranscoderRegister(TranscoderHsync, Transcoder));
  Result.Vtotal := IntelRead32(Gpu^.Mmio, TranscoderRegister(TranscoderVtotal, Transcoder));
  Result.Vblank := IntelRead32(Gpu^.Mmio, TranscoderRegister(TranscoderVblank, Transcoder));
  Result.Vsync := IntelRead32(Gpu^.Mmio, TranscoderRegister(TranscoderVsync, Transcoder));
  { PIPESRC is the pipe's. }
  Result.PipeSource := IntelRead32(Gpu^.Mmio, TranscoderRegister(PipeSourceSize, Pipe));
end;

{ hsw_enabled_transcoders: the eDP transcoder when its DDI function is on
  and its input is Pipe, else the pipe's own; -1 when neither is on. }
function FindTranscoder(Gpu: PIntelGpu; Pipe: LongInt): LongInt;
var
  Function_: LongWord;
  InputPipe: LongInt;
begin
  if Gpu^.Facts.HasEdpTranscoder then
  begin
    Function_ := IntelRead32(Gpu^.Mmio, TranscoderRegister(TranscoderDdiFunctionControl, IntelTranscoderEdp));
    if (Function_ and DdiFunctionEnable) <> 0 then
    begin
      case (Function_ shr DdiFunctionEdpInputShift) and DdiFunctionEdpInputMask of
        DdiEdpInputBOnOff: InputPipe := 1;
        DdiEdpInputCOnOff: InputPipe := 2;
        DdiEdpInputDOnOff: InputPipe := 3;
      else
        InputPipe := 0;
      end;
      if InputPipe = Pipe then
        Exit(IntelTranscoderEdp);
    end;
  end;
  Function_ := IntelRead32(Gpu^.Mmio, TranscoderRegister(TranscoderDdiFunctionControl, Pipe));
  if (Function_ and DdiFunctionEnable) <> 0 then
    Exit(Pipe);
  Result := -1;
end;

{ The DDI port a transcoder's function names (port A = 0). }
function DdiFunctionPort(Gpu: PIntelGpu; Function_: LongWord): LongInt;
begin
  if Gpu^.Facts.DisplayVersion >= 12 then
    Result := LongInt((Function_ shr DdiFunctionPortShift) and DdiFunctionPortMask) - 1
  else
    Result := LongInt((Function_ shr DdiFunctionGen9PortShift) and DdiFunctionGen9PortMask);
end;

{ The refresh rate measured with the frame counter, 0 if it does not
  count. }
function MeasureRefreshMillihertz(Gpu: PIntelGpu; Pipe: LongInt): QWord;
var
  Counter: LongWord;
  StartFrame: LongWord;
  StartTime: QWord;
  Deadline: QWord;
  Now: QWord;
  Frames: LongWord;
begin
  Result := 0;
  Counter := PipeRegister(PipeFrameCount, Pipe);
  StartFrame := IntelRead32(Gpu^.Mmio, Counter);
  Deadline := ClockNanoseconds + FrameWaitNanoseconds;
  { From the edge of a frame. }
  repeat
    if ClockNanoseconds > Deadline then
      Exit;
  until IntelRead32(Gpu^.Mmio, Counter) <> StartFrame;
  StartFrame := IntelRead32(Gpu^.Mmio, Counter);
  StartTime := ClockNanoseconds;
  Deadline := StartTime + MeasureNanoseconds;
  repeat
    Now := ClockNanoseconds;
    if Now > Deadline then
      Exit;
    Frames := IntelRead32(Gpu^.Mmio, Counter) - StartFrame;
  until Frames >= MeasuredFrames;
  if Now = StartTime then
    Exit;
  Result := QWord(Frames) * 1000 * 1000 * 1000 * 1000 div (Now - StartTime);
end;

{ The firmware's EDID's clock for a mode with these active and total
  sizes, 0 if none of its timings is it. }
function EdidClock(Gpu: PIntelGpu; const Mode: TDrmModeModeinfo): LongWord;
var
  Index: LongInt;
  Timing: TEdidDetailedTiming;
begin
  Result := 0;
  if not Gpu^.HasFirmwareEdid then
    Exit;
  for Index := 0 to 3 do
    if ReadEdidDetailedTiming(@Gpu^.FirmwareEdid[0], Index, Timing) and
       (Timing.HorizontalActive = Mode.Hdisplay) and (Timing.VerticalActive = Mode.Vdisplay) and
       (Timing.HorizontalActive + Timing.HorizontalBlank = Mode.Htotal) and
       (Timing.VerticalActive + Timing.VerticalBlank = Mode.Vtotal) then
      Exit(Timing.ClockKilohertz);
end;

function VbtClock(Gpu: PIntelGpu; const Mode: TDrmModeModeinfo): LongWord;
var
  Timings: ^TIntelPanelTimings;
begin
  Result := 0;
  Timings := @Gpu^.Vbt.PanelTimings;
  if Timings^.Valid and (Timings^.HorizontalActive = Mode.Hdisplay) and (Timings^.VerticalActive = Mode.Vdisplay) and
     (Timings^.HorizontalActive + Timings^.HorizontalBlank = Mode.Htotal) and
     (Timings^.VerticalActive + Timings^.VerticalBlank = Mode.Vtotal) then
    Result := Timings^.ClockKilohertz;
end;

procedure FindClock(Gpu: PIntelGpu; Pipe: LongInt; var Readout: TIntelPipeReadout);
var
  Clock: LongWord;
  Refresh: QWord;
begin
  Clock := EdidClock(Gpu, Readout.Mode);
  Readout.ClockSource := 'the EDID';
  if Clock = 0 then
  begin
    Clock := VbtClock(Gpu, Readout.Mode);
    Readout.ClockSource := 'the VBT';
  end;
  if Clock = 0 then
  begin
    Refresh := MeasureRefreshMillihertz(Gpu, Pipe);
    if (Refresh < LowestRefreshMillihertz) or (Refresh > HighestRefreshMillihertz) then
      Refresh := 60000;
    Clock := ClockFromRefresh(Readout.Mode.Htotal, Readout.Mode.Vtotal, Refresh);
    Readout.ClockSource := 'measured';
  end;
  Readout.Mode.Clock := Clock;
  Readout.Mode.Vrefresh := ModeRefreshHertz(Readout.Mode);
end;

procedure ReadPlane(Gpu: PIntelGpu; Pipe: LongInt; var Readout: TIntelPipeReadout);
var
  Stride: LongWord;
  Size: LongWord;
  Buffer: LongWord;
  Tiling: LongWord;
begin
  Readout.PlaneControl := IntelRead32(Gpu^.Mmio, PlaneRegister(PlaneControl, Pipe, 0));
  if Gpu^.Facts.DisplayVersion >= 11 then
    Readout.PlaneFormat := (Readout.PlaneControl shr PlaneFormatShift) and PlaneFormatMask
  else
    Readout.PlaneFormat := ((Readout.PlaneControl shr PlaneFormatSkylakeShift) and PlaneFormatSkylakeMask) shl 1;
  { Display 9 has no PLANE_COLOR_CTL. }
  if Gpu^.Facts.DisplayVersion >= 10 then
    Readout.PlaneColorControl := IntelRead32(Gpu^.Mmio, PlaneRegister(PlaneColorControl, Pipe, 0));
  Readout.PlaneSurface := IntelRead32(Gpu^.Mmio, PlaneRegister(PlaneSurface, Pipe, 0)) and PlaneSurfaceAddressMask;
  Stride := IntelRead32(Gpu^.Mmio, PlaneRegister(PlaneStride, Pipe, 0)) and PlaneStrideMask;
  Tiling := (Readout.PlaneControl shr PlaneTilingShift) and PlaneTilingMask;
  if Tiling = PlaneTilingLinear then
    Readout.PlaneStrideBytes := Stride * LinearStrideUnit
  else
    Readout.PlaneStrideBytes := Stride * XTileStrideUnit;
  Size := IntelRead32(Gpu^.Mmio, PlaneRegister(PlaneSize, Pipe, 0));
  Readout.PlaneWidth := (Size and $FFFF) + 1;
  Readout.PlaneHeight := ((Size shr 16) and $FFFF) + 1;
  Buffer := IntelRead32(Gpu^.Mmio, PlaneRegister(PlaneBufferConfiguration, Pipe, 0));
  Readout.PlaneBufferStart := Buffer and BufferStartMask;
  Readout.PlaneBufferEnd := (Buffer shr BufferEndShift) and BufferEndMask;
  Buffer := IntelRead32(Gpu^.Mmio, CursorRegister(CursorBufferConfiguration, Pipe));
  Readout.CursorBufferStart := Buffer and BufferStartMask;
  Readout.CursorBufferEnd := (Buffer shr BufferEndShift) and BufferEndMask;
  Readout.CursorWatermark0 := IntelRead32(Gpu^.Mmio, CursorRegister(CursorWatermark0, Pipe));
end;

function ReadPipe(Gpu: PIntelGpu; Pipe: LongInt; out Readout: TIntelPipeReadout): Boolean;
var
  Configuration: LongWord;
  Timings: TIntelTimingRegisters;
  Scaler: LongInt;
begin
  ZeroMemory(@Readout, SizeOf(Readout));
  Readout.Port := -1;
  Readout.Transcoder := FindTranscoder(Gpu, Pipe);
  if Readout.Transcoder < 0 then
  begin
    Readout.Transcoder := Pipe;
    Exit(False);
  end;
  Configuration := IntelRead32(Gpu^.Mmio, PipeRegister(TranscoderConfiguration, Readout.Transcoder));
  if (Configuration and TranscoderEnable) = 0 then
    Exit(False);
  Readout.DdiFunction := IntelRead32(Gpu^.Mmio, TranscoderRegister(TranscoderDdiFunctionControl,
    Readout.Transcoder));
  Readout.Lit := True;
  Readout.Port := DdiFunctionPort(Gpu, Readout.DdiFunction);
  Readout.DdiMode := (Readout.DdiFunction shr DdiFunctionModeShift) and DdiFunctionModeMask;
  case (Readout.DdiFunction shr DdiFunctionBpcShift) and DdiFunctionBpcMask of
    DdiBpc6: Readout.BitsPerColour := 6;
    DdiBpc10: Readout.BitsPerColour := 10;
    DdiBpc12: Readout.BitsPerColour := 12;
  else
    Readout.BitsPerColour := 8;
  end;
  if Readout.DdiMode in [DdiModeDisplayPortSst, DdiModeDisplayPortMst] then
    Readout.LaneCount := ((Readout.DdiFunction shr DdiFunctionPortWidthShift) and DdiFunctionPortWidthMask) + 1;
  Timings := ReadTimings(Gpu, Pipe, Readout.Transcoder);
  TimingRegistersToMode(Timings, Readout.DdiFunction, 0, Readout.Mode);
  DecodePipeSource(Timings.PipeSource, Readout.SourceWidth, Readout.SourceHeight);
  for Scaler := 0 to 1 do
    if (IntelRead32(Gpu^.Mmio, PipeScalerControl(Pipe, Scaler)) and PipeScalerEnable) <> 0 then
      Readout.Scaled := True;
  ReadPlane(Gpu, Pipe, Readout);
  FindClock(Gpu, Pipe, Readout);
  Result := True;
end;

function TakeOverRefusal(const Readout: TIntelPipeReadout): PChar;
var
  Format: LongWord;
begin
  Result := nil;
  if not Readout.Lit then
    Exit('the pipe is off');
  if (Readout.PlaneControl and PlaneEnable) = 0 then
    Exit('its first plane is off');
  Format := Readout.PlaneFormat;
  if Format <> PlaneFormatXrgb8888 then
    Exit('its plane is not 32-bit RGB');
  if ((Readout.PlaneControl shr PlaneTilingShift) and PlaneTilingMask) <> PlaneTilingLinear then
    Exit('its plane is tiled');
  if (Readout.PlaneControl and (PlaneRotationMask or PlaneRenderDecompression)) <> 0 then
    Exit('its plane is rotated or compressed');
  if Readout.Scaled and not Readout.Unscale then
    Exit('a pipe scaler stretches it');
  if (Readout.PlaneWidth <> Readout.SourceWidth) or (Readout.PlaneHeight <> Readout.SourceHeight) or
     (not Readout.Unscale and ((Readout.SourceWidth <> Readout.Mode.Hdisplay) or
     (Readout.SourceHeight <> Readout.Mode.Vdisplay))) then
    Exit('its plane does not cover the pipe');
  if Readout.Mode.Clock = 0 then
    Exit('its pixel clock is unknown');
end;

function ReadFirmwareDisplay(Gpu: PIntelGpu): LongInt;
var
  Pipe: LongInt;
begin
  Result := 0;
  for Pipe := 0 to MaximumIntelPipes - 1 do
  begin
    Gpu^.Pipes[Pipe].Readout.Transcoder := Pipe;
    if (Pipe < Gpu^.Facts.PipeCount) and ReadPipe(Gpu, Pipe, Gpu^.Pipes[Pipe].Readout) then
      Inc(Result);
  end;
end;

function DdiModeName(Mode: LongWord): PChar;
begin
  case Mode of
    DdiModeHdmi: Result := 'HDMI';
    DdiModeDvi: Result := 'DVI';
    DdiModeDisplayPortSst: Result := 'DP SST';
    DdiModeDisplayPortMst: Result := 'DP MST';
  else
    Result := 'other';
  end;
end;

procedure LogPipeReadout(Gpu: PIntelGpu; Pipe: LongInt);
var
  Readout: ^TIntelPipeReadout;
  Number: TNumberText;
begin
  Readout := @Gpu^.Pipes[Pipe].Readout;
  if not Readout^.Lit then
    Exit;
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite('pipe ');
  DebugWrite(PipeLetter(Pipe));
  DebugWrite(': port ');
  DebugWrite(PortName(Readout^.Port));
  DebugWrite(', ');
  DebugWrite(DdiModeName(Readout^.DdiMode));
  if Readout^.LaneCount <> 0 then
  begin
    DebugWrite(' x');
    DebugWriteDecimal(Readout^.LaneCount);
  end;
  DebugWrite(', ');
  DebugWriteDecimal(Readout^.BitsPerColour);
  DebugWrite(' bpc, ');
  DebugWriteDecimal(Readout^.Mode.Hdisplay);
  DebugWrite('x');
  DebugWriteDecimal(Readout^.Mode.Vdisplay);
  DebugWrite(' (totals ');
  DebugWriteDecimal(Readout^.Mode.Htotal);
  DebugWrite('x');
  DebugWriteDecimal(Readout^.Mode.Vtotal);
  DebugWrite(') at ');
  DebugWriteDecimal(Readout^.Mode.Clock);
  DebugWrite(' kHz (');
  DebugWrite(Readout^.ClockSource);
  DebugWrite('), ');
  DebugWriteDecimal(Readout^.Mode.Vrefresh);
  DebugWriteLine(' Hz');
  DebugWrite('       plane 1: control 0x');
  DebugWrite(FormatUnsigned(Readout^.PlaneControl, 16, 8, Number));
  DebugWrite(', surface 0x');
  DebugWrite(FormatUnsigned(Readout^.PlaneSurface, 16, 8, Number));
  DebugWrite(', ');
  DebugWriteDecimal(Readout^.PlaneWidth);
  DebugWrite('x');
  DebugWriteDecimal(Readout^.PlaneHeight);
  DebugWrite(', stride ');
  DebugWriteDecimal(Readout^.PlaneStrideBytes);
  DebugWrite(', DDB ');
  DebugWriteDecimal(Readout^.PlaneBufferStart);
  DebugWrite('-');
  DebugWriteDecimal(Readout^.PlaneBufferEnd);
  DebugWrite(', cursor DDB ');
  DebugWriteDecimal(Readout^.CursorBufferStart);
  DebugWrite('-');
  DebugWriteDecimal(Readout^.CursorBufferEnd);
  if Readout^.Scaled then
    DebugWrite(', scaled');
  DebugWriteLine('');
  DebugEndMessage;
end;

end.
