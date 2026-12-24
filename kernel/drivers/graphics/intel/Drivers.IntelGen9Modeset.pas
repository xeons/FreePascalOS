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

  The order of a mode set follows Linux's drivers/gpu/drm/i915/display/
  intel_display.c (intel_atomic_commit_tail, skl_commit_modeset_enables,
  intel_modeset_calc_cdclk), skl_watermark.c (skl_compute_ddb,
  skl_write_plane_wm, skl_write_cursor_wm) and skl_universal_plane.c
  (skl_program_plane_noarm):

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
  Mode setting on Broxton and Gemini Lake (intel.modeset=on;
  docs/architecture/intel-graphics-gen9.md, "Mode setting"): the KMS
  commit's CRTC on a pipe with an output becomes a lit pipe. A pipe going
  dark or changing is darkened first; then CDCLK is raised if the new
  pipes need more (lowering is left for later), the DDB shared out again
  (pipes that shrink first, a vblank waited, then the new pipe), the
  port lit (Drivers.IntelGen9Ddi) and the new pipe's plane buffer,
  watermarks and size written for its first commit. Passive level, the
  device's Lock held; the Gen9 lock is taken around the hardware.
}
unit Drivers.IntelGen9Modeset;

{$mode objfpc}

interface

uses
  Abi.Graphics,
  Drivers.IntelGpuState;

{ The Gen9 LP mode setting path (intel.modeset=on), before the KMS
  objects: outputs, power wells, the firmware's lit outputs (logged). }
procedure StartGen9Modeset(Gpu: PIntelGpu);
{ Why Pipe cannot be Active with output Output (-1: none) at Mode; nil
  if it can. }
function CheckGen9Crtc(Gpu: PIntelGpu; Pipe: LongInt; Active: Boolean; Output: LongInt;
  const Mode: TDrmModeModeinfo): PChar;
{ Pipe made so (checked); False (logged) if lighting it failed. }
function ApplyGen9Crtc(Gpu: PIntelGpu; Pipe: LongInt; Active: Boolean; Output: LongInt;
  const Mode: TDrmModeModeinfo): Boolean;

implementation

uses
  Runtime.Memory,
  Kernel.Mutex,
  Debug.Output,
  Drivers.IntelMmio,
  Drivers.IntelDisplayRegisters,
  Drivers.IntelModeset,
  Drivers.IntelPowerWells,
  Drivers.IntelPipeUnscale,
  Drivers.IntelBroxtonPhy,
  Drivers.IntelBroxtonPhyTables,
  Drivers.IntelGen9Dpll,
  Drivers.IntelGen9State,
  Drivers.IntelGen9Clocks,
  Drivers.IntelGen9Cdclk,
  Drivers.IntelGen9Watermarks,
  Drivers.IntelGen9Ddb,
  Drivers.IntelGen9DdiValues,
  Drivers.IntelGen9Ddi,
  Drivers.IntelGen9Outputs;

const
  { SKL_PW_CTL_IDX_PW_2; GLK's AUX A-C and DDI IO A-C wells. }
  PowerWell2 = 15;
  GeminiLakeAuxWells: array[0..2] of LongInt = (8, 9, 10);
  GeminiLakeDdiWells: array[0..2] of LongInt = (1, 2, 3);
  DisplayArbitrationControl2 = $45004;
  DisplayIpcEnable = $8;
  PlaneGammaDisable = LongWord(1) shl 13;
  CursorWidth = 64;

procedure LogLine(What: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWriteLine(What);
  DebugEndMessage;
end;

function GeminiLake(Gpu: PIntelGpu): Boolean;
begin
  Result := Gpu^.Facts.DisplayVersion >= 10;
end;

function SameGen9Mode(const First, Second: TDrmModeModeinfo): Boolean;
begin
  Result := (First.Clock = Second.Clock) and (First.Hdisplay = Second.Hdisplay) and
    (First.Vdisplay = Second.Vdisplay) and (First.Htotal = Second.Htotal) and (First.Vtotal = Second.Vtotal) and
    (First.HsyncStart = Second.HsyncStart) and (First.HsyncEnd = Second.HsyncEnd) and
    (First.VsyncStart = Second.VsyncStart) and (First.VsyncEnd = Second.VsyncEnd) and
    ((First.Flags and $F) = (Second.Flags and $F));
end;

function CurrentGen9Cdclk(Gpu: PIntelGpu): LongWord;
var
  Configuration: TGen9CdclkConfiguration;
begin
  ReadGen9Cdclk(Gpu, Configuration);
  Result := Configuration.Cdclk;
end;

procedure MarkFirmwareOutputs(Gpu: PIntelGpu);
var
  Pipe: LongInt;
  Index: LongInt;
  Output: ^TIntelGen9Output;
  Readout: ^TIntelPipeReadout;
begin
  for Pipe := 0 to Gen9Pipes - 1 do
  begin
    Gpu^.Gen9.PipeOutput[Pipe] := -1;
    Readout := @Gpu^.Pipes[Pipe].Readout;
    Gpu^.Gen9.PipeDdb[Pipe].Start := Readout^.PlaneBufferStart;
    Gpu^.Gen9.PipeDdb[Pipe].Finish := Readout^.CursorBufferEnd;
    if not Readout^.Lit then
      Continue;
    for Index := 0 to Gpu^.Gen9.OutputCount - 1 do
    begin
      Output := @Gpu^.Gen9.Outputs[Index];
      if Output^.Port <> Readout^.Port then
        Continue;
      Output^.Pipe := Pipe;
      Output^.FirmwareLit := True;
      Output^.Mode := Readout^.Mode;
      Output^.Transcoder := Readout^.Transcoder;
      Output^.Lanes := Readout^.LaneCount;
      Output^.BitsPerPixel := Readout^.BitsPerColour * 3;
      if Output^.Kind <> Gen9OutputHdmi then
        Output^.LinkRate := CurrentLinkRate(Gpu, Pipe, Readout^.Transcoder);
      if ReadBroxtonPortPll(Gpu, Output^.Port, Output^.Pll) then
        Output^.PortClock := BroxtonPllFrequency(Output^.Pll);
      Output^.DdiBuffer := IntelRead32(Gpu^.Mmio, PortRegister(DdiBufferControl, Output^.Port)) and
        not DdiBufferEnable;
      Gpu^.Gen9.PipeOutput[Pipe] := Index;
    end;
  end;
end;

procedure StartGen9Modeset(Gpu: PIntelGpu);
var
  Index: LongInt;
  Phy: LongInt;
  Channel: LongInt;
begin
  Gpu^.Gen9.Enabled := False;
  if not Gpu^.ModesetAllowed or not Gpu^.Facts.IsGen9LowPower then
    Exit;
  { Pipes B and C, and Gemini Lake's AUX and DDI IO wells, stay on while
    the driver may light them. }
  RequestIntelPowerWell(Gpu, PowerWell2);
  if GeminiLake(Gpu) then
    for Index := 0 to 2 do
    begin
      RequestIntelPowerWell(Gpu, GeminiLakeAuxWells[Index]);
      RequestIntelPowerWell(Gpu, GeminiLakeDdiWells[Index]);
    end;
  InitGen9Outputs(Gpu);
  for Index := 0 to Gpu^.Gen9.OutputCount - 1 do
    if BroxtonPortPhy(GeminiLake(Gpu), Gpu^.Gen9.Outputs[Index].Port, Phy, Channel) and
       not BroxtonPhyEnabled(Gpu, Phy) then
      InitBroxtonPhy(Gpu, Phy);
  MarkFirmwareOutputs(Gpu);
  Gpu^.Gen9.LatenciesRead := ReadLatencies(Gpu, Gpu^.Gen9.Latencies);
  for Index := 0 to Gpu^.Gen9.OutputCount - 1 do
    DetectGen9Output(Gpu, Index);
  Gpu^.Gen9.Enabled := True;
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite('Gen9 LP mode setting on: ');
  DebugWriteDecimal(Gpu^.Gen9.OutputCount);
  DebugWrite(' outputs, CDCLK ');
  DebugWriteDecimal(CurrentGen9Cdclk(Gpu));
  DebugWrite(' kHz, DBUF ');
  DebugWriteDecimal(Gen9DbufBlocks(GeminiLake(Gpu)));
  if Gpu^.Gen9.LatenciesRead then
    DebugWriteLine(' blocks')
  else
    DebugWriteLine(' blocks (pcode gave no memory latencies: level 0 watermarks only)');
  DebugEndMessage;
end;

{ --- What a pipe needs -------------------------------------------------------- }

function NeededCdclk(Gpu: PIntelGpu; Index: LongInt; const Mode: TDrmModeModeinfo; LinkRate, Lanes: LongWord): LongWord;
var
  Output: ^TIntelGen9Output;
begin
  Output := @Gpu^.Gen9.Outputs[Index];
  Result := Gen9PipeMinimumCdclk(GeminiLake(Gpu), Mode.Clock, Output^.Kind <> Gen9OutputEdp,
    Output^.Kind <> Gen9OutputHdmi, LinkRate, Lanes);
end;

{ The CDCLK every other lit pipe, and output Index on Pipe at Mode over
  LinkRate x Lanes, need. }
function CdclkWanted(Gpu: PIntelGpu; Pipe, Index: LongInt; const Mode: TDrmModeModeinfo;
  LinkRate, Lanes: LongWord): LongWord;
var
  Other: LongInt;
  OtherOutput: LongInt;
  Need: LongWord;
begin
  Result := NeededCdclk(Gpu, Index, Mode, LinkRate, Lanes);
  for Other := 0 to Gen9Pipes - 1 do
  begin
    OtherOutput := Gpu^.Gen9.PipeOutput[Other];
    if (Other = Pipe) or (OtherOutput < 0) then
      Continue;
    Need := NeededCdclk(Gpu, OtherOutput, Gpu^.Pipes[Other].Readout.Mode, Gpu^.Gen9.Outputs[OtherOutput].LinkRate,
      Gpu^.Gen9.Outputs[OtherOutput].Lanes);
    if Need > Result then
      Result := Need;
  end;
  Result := Gen9CdclkAtLeast(GeminiLake(Gpu), Result);
end;

function OtherPipesLit(Gpu: PIntelGpu; Pipe: LongInt): Boolean;
var
  Other: LongInt;
begin
  for Other := 0 to Gen9Pipes - 1 do
    if (Other <> Pipe) and Gpu^.Pipes[Other].Readout.Lit then
      Exit(True);
  Result := False;
end;

{ The link and bits per pixel output Index would run Mode at (HDMI: 8
  bits per colour on its four lanes). }
function PlanLink(Gpu: PIntelGpu; Index: LongInt; const Mode: TDrmModeModeinfo;
  out BitsPerPixel, LinkRate, Lanes: LongWord): Boolean;
var
  Output: ^TIntelGen9Output;
begin
  Output := @Gpu^.Gen9.Outputs[Index];
  if Output^.Kind = Gen9OutputHdmi then
  begin
    BitsPerPixel := 24;
    Lanes := 4;
    LinkRate := 0;
    Exit(True);
  end;
  BitsPerPixel := Gen9DpBitsPerPixel(Gpu^.Vbt.EdpPanel.BitsPerPixel, @Output^.Edid[0]);
  Result := ChooseGen9DpLink(LongWord(Output^.Dpcd[1]) * 27000, Output^.Dpcd[2] and $1F, Output^.MaximumLinkRate,
    Mode.Clock, BitsPerPixel, LinkRate, Lanes);
end;

function CheckGen9Crtc(Gpu: PIntelGpu; Pipe: LongInt; Active: Boolean; Output: LongInt;
  const Mode: TDrmModeModeinfo): PChar;
var
  Current: LongInt;
  Wanted: LongWord;
  Configuration: TGen9CdclkConfiguration;
  BitsPerPixel: LongWord;
  Rate: LongWord;
  Lanes: LongWord;
begin
  Result := nil;
  if not Active then
    Exit;
  if Output < 0 then
    Exit('no connector is on the CRTC');
  Current := Gpu^.Gen9.PipeOutput[Pipe];
  if (Current = Output) and SameGen9Mode(Gpu^.Pipes[Pipe].Readout.Mode, Mode) then
    Exit;
  if (Gpu^.Gen9.Outputs[Output].Pipe >= 0) and (Gpu^.Gen9.Outputs[Output].Pipe <> Pipe) then
    Exit('the output is lit on another pipe');
  if not Gpu^.Gen9.Outputs[Output].Connected then
    Exit('nothing is plugged into the output');
  Result := Gen9ModeProblem(Gpu, Output, Mode);
  if Result <> nil then
    Exit;
  if not PlanLink(Gpu, Output, Mode, BitsPerPixel, Rate, Lanes) then
    Exit('no DP link carries the mode');
  Wanted := CdclkWanted(Gpu, Pipe, Output, Mode, Rate, Lanes);
  ReadGen9Cdclk(Gpu, Configuration);
  if (Wanted > Configuration.Cdclk) and (Gen9CdclkVco(GeminiLake(Gpu), Wanted) <> Configuration.Vco) and
     OtherPipesLit(Gpu, Pipe) then
    Exit('the mode needs a CDCLK on the other VCO, which needs every pipe off');
end;

{ --- The DDB and watermarks ----------------------------------------------------- }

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
end;

{ skl_write_plane_wm / skl_write_cursor_wm and the buffers; armed by
  the PLANE_SURF / CURBASE write (written again for a lit plane). }
procedure WritePipeDdb(Gpu: PIntelGpu; Pipe: LongInt; const Allocation: TGen9PipeAllocation; Arm: Boolean);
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
        WritePipeDdb(Gpu, Pipe, Allocations[Pipe], True);
        WaitForVblank(Gpu, Pipe);
      end;
    end;
  end;
end;

{ The planes' DDB shares for the pipes lit now (after one went dark or
  before one lights: Lighting, -1 for none, at Mode). }
function Redistribute(Gpu: PIntelGpu; Lighting: LongInt; const Mode: TDrmModeModeinfo;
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

{ --- The commit ---------------------------------------------------------------- }

procedure DarkenPipe(Gpu: PIntelGpu; Pipe: LongInt);
var
  Index: LongInt;
  Unused: TGen9PipeAllocation;
  NoMode: TDrmModeModeinfo;
begin
  Index := Gpu^.Gen9.PipeOutput[Pipe];
  if Index < 0 then
    Exit;
  DisableGen9Output(Gpu, Index);
  Gpu^.Pipes[Pipe].Readout.Lit := False;
  Gpu^.Pipes[Pipe].PlaneOn := False;
  Gpu^.Pipes[Pipe].CursorOn := False;
  Gpu^.Pipes[Pipe].ShownFramebuffer := nil;
  Gpu^.Gen9.PipeDdb[Pipe].Start := 0;
  Gpu^.Gen9.PipeDdb[Pipe].Finish := 0;
  { The others grow into its share. }
  ZeroMemory(@NoMode, SizeOf(NoMode));
  Redistribute(Gpu, -1, NoMode, Unused);
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite('pipe ');
  DebugWrite(PipeLetter(Pipe));
  DebugWriteLine(' darkened');
  DebugEndMessage;
end;

procedure MarkLit(Gpu: PIntelGpu; Pipe, Index: LongInt; const Mode: TDrmModeModeinfo);
var
  Readout: ^TIntelPipeReadout;
  Output: ^TIntelGen9Output;
begin
  Output := @Gpu^.Gen9.Outputs[Index];
  Readout := @Gpu^.Pipes[Pipe].Readout;
  Readout^.Lit := True;
  Readout^.Mode := Mode;
  Readout^.Transcoder := Output^.Transcoder;
  Readout^.Port := Output^.Port;
  if Output^.Kind = Gen9OutputHdmi then
    Readout^.DdiMode := DdiModeDvi
  else
    Readout^.DdiMode := DdiModeDisplayPortSst;
  Readout^.LaneCount := Output^.Lanes;
  Readout^.BitsPerColour := Output^.BitsPerPixel div 3;
  Readout^.SourceWidth := Mode.Hdisplay;
  Readout^.SourceHeight := Mode.Vdisplay;
  Readout^.Scaled := False;
  Readout^.Unscale := False;
  Readout^.PlaneColorControl := PlaneGammaDisable;
  if Gpu^.Facts.DisplayVersion < 10 then
    Readout^.PlaneControl := PlaneGammaDisable
  else
    Readout^.PlaneControl := 0;
  Readout^.PlaneWidth := Mode.Hdisplay;
  Readout^.PlaneHeight := Mode.Vdisplay;
  Gpu^.Pipes[Pipe].PlaneOn := False;
  Gpu^.Pipes[Pipe].CursorOn := False;
  Gpu^.Pipes[Pipe].ShownFramebuffer := nil;
  Output^.FirmwareLit := False;
end;

procedure LogLit(Gpu: PIntelGpu; Pipe, Index: LongInt; const Mode: TDrmModeModeinfo; Cdclk: LongWord);
var
  Output: ^TIntelGen9Output;
begin
  Output := @Gpu^.Gen9.Outputs[Index];
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite('pipe ');
  DebugWrite(PipeLetter(Pipe));
  DebugWrite(' lit: ');
  DebugWriteDecimal(Mode.Hdisplay);
  DebugWrite('x');
  DebugWriteDecimal(Mode.Vdisplay);
  DebugWrite(' at ');
  DebugWriteDecimal(Mode.Clock);
  DebugWrite(' kHz on port ');
  DebugWrite(PortName(Output^.Port));
  if Output^.Kind = Gen9OutputHdmi then
    DebugWrite(' (HDMI')
  else
  begin
    DebugWrite(' (DP link ');
    DebugWriteDecimal(Output^.LinkRate);
    DebugWrite(' kHz x');
    DebugWriteDecimal(Output^.Lanes);
    DebugWrite(', swing ');
    DebugWriteDecimal(Output^.Levels[0] and 3);
    DebugWrite(' pre-emphasis ');
    DebugWriteDecimal((Output^.Levels[0] shr 3) and 3);
  end;
  DebugWrite(', ');
  DebugWriteDecimal(Output^.BitsPerPixel);
  DebugWrite(' bpp), CDCLK ');
  DebugWriteDecimal(Cdclk);
  DebugWrite(' kHz, DDB ');
  DebugWriteDecimal(Gpu^.Gen9.PipeDdb[Pipe].Start);
  DebugWrite('-');
  DebugWriteDecimal(Gpu^.Gen9.PipeDdb[Pipe].Finish);
  DebugWriteLine('');
  DebugEndMessage;
end;

function LightPipe(Gpu: PIntelGpu; Pipe, Index: LongInt; const Mode: TDrmModeModeinfo): Boolean;
var
  Allocation: TGen9PipeAllocation;
  Configuration: TGen9CdclkConfiguration;
  Wanted: LongWord;
  Failure: PChar;
  Output: ^TIntelGen9Output;
begin
  Result := False;
  Output := @Gpu^.Gen9.Outputs[Index];
  if not PlanLink(Gpu, Index, Mode, Output^.BitsPerPixel, Output^.LinkRate, Output^.Lanes) then
    Exit;
  Wanted := CdclkWanted(Gpu, Pipe, Index, Mode, Output^.LinkRate, Output^.Lanes);
  ReadGen9Cdclk(Gpu, Configuration);
  Failure := nil;
  if Wanted > Configuration.Cdclk then
    Failure := SetGen9Cdclk(Gpu, Wanted, -1);
  if Failure = nil then
    if not Redistribute(Gpu, Pipe, Mode, Allocation) then
      Failure := 'the planes do not fit the DDB';
  if Failure = nil then
  begin
    Failure := EnableGen9Output(Gpu, Index, Pipe, Mode);
    if Failure = nil then
    begin
      MarkLit(Gpu, Pipe, Index, Mode);
      WritePipeDdb(Gpu, Pipe, Allocation, False);
      IntelWrite32(Gpu^.Mmio, PlaneRegister(PlaneSize, Pipe, 0),
        ((LongWord(Mode.Vdisplay) - 1) shl 16) or (LongWord(Mode.Hdisplay) - 1));
    end;
  end;
  ReadGen9Cdclk(Gpu, Configuration);
  if Failure <> nil then
  begin
    DebugBeginMessage;
    DebugWriteTag('intel');
    DebugWrite('pipe ');
    DebugWrite(PipeLetter(Pipe));
    DebugWrite(' not lit: ');
    DebugWriteLine(Failure);
    DebugEndMessage;
    Exit;
  end;
  LogLit(Gpu, Pipe, Index, Mode, Configuration.Cdclk);
  Result := True;
end;

function ApplyGen9Crtc(Gpu: PIntelGpu; Pipe: LongInt; Active: Boolean; Output: LongInt;
  const Mode: TDrmModeModeinfo): Boolean;
var
  Current: LongInt;
begin
  Result := True;
  AcquireMutex(Gpu^.Gen9.Lock);
  Current := Gpu^.Gen9.PipeOutput[Pipe];
  if (Current >= 0) and (not Active or (Current <> Output) or
     not SameGen9Mode(Gpu^.Pipes[Pipe].Readout.Mode, Mode)) then
    DarkenPipe(Gpu, Pipe);
  if Active and (Output >= 0) and (Gpu^.Gen9.PipeOutput[Pipe] < 0) then
    Result := LightPipe(Gpu, Pipe, Output, Mode);
  ReleaseMutex(Gpu^.Gen9.Lock);
end;

end.
