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

  Detection follows Linux's drivers/gpu/drm/i915/display/intel_dp.c
  (intel_dp_detect, intel_edp_init_connector), intel_hdmi.c
  (intel_hdmi_detect, intel_hdmi_mode_valid), intel_hotplug.c and
  intel_bios.c's per-port VBT data:

  Copyright 2008-2022 Intel Corporation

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
  The outputs of a Broxton or Gemini Lake display with intel.modeset=on
  (docs/architecture/intel-graphics-gen9.md, "Outputs and hotplug"): one
  per VBT child on ports A-C, what is plugged in (the eDP panel always;
  DP when its DPCD answers, HDMI when its EDID reads over GMBUS), the
  modes a monitor offers that the port can make, and a thread polling
  the hotplug lines (GEN8_DE_PORT_ISR's live bits) every 250 ms that
  tells the KMS state and the display emulation when a monitor comes or
  goes. Passive level.
}
unit Drivers.IntelGen9Outputs;

{$mode objfpc}

interface

uses
  Abi.Graphics,
  Drivers.IntelGpuState;

{ The outputs from the VBT (logged). }
procedure InitGen9Outputs(Gpu: PIntelGpu);
{ Reads what is plugged into output Index (DPCD, EDID); its Connected. }
function DetectGen9Output(Gpu: PIntelGpu; Index: LongInt): Boolean;
{ Why output Index cannot show Mode (nil: it can). }
{ The bits per pixel and DP link output Index would run PixelClock at. }
function PlanGen9DpLink(Gpu: PIntelGpu; Index: LongInt; PixelClock: LongWord;
  out BitsPerPixel, LinkRate, Lanes: LongWord): Boolean;
function Gen9ModeProblem(Gpu: PIntelGpu; Index: LongInt; const Mode: TDrmModeModeinfo): PChar;
{ The modes output Index offers now, preferred first; their count. }
function Gen9OutputModes(Gpu: PIntelGpu; Index: LongInt; out Modes: array of TDrmModeModeinfo): LongInt;
{ The connector's state from output Index (the device's Lock held). }
procedure PublishGen9Output(Gpu: PIntelGpu; Index: LongInt);
{ The hotplug thread, after the device is registered. }
procedure StartGen9Hotplug(Gpu: PIntelGpu);

implementation

uses
  Runtime.Memory,
  Kernel.Mutex,
  Kernel.Scheduler,
  Kernel.Threads,
  Processes.Thread,
  Debug.Output,
  Graphics.Types,
  Graphics.KmsObjects,
  Graphics.DisplayEmulation,
  Drivers.Edid,
  Drivers.EdidCta,
  Drivers.DisplayModes,
  Drivers.IntelHdmiPlan,
  Drivers.IntelMmio,
  Drivers.IntelVbt,
  Drivers.IntelAux,
  Drivers.IntelGmbus,
  Drivers.IntelModeset,
  Drivers.IntelPanelPower,
  Drivers.IntelGen9State,
  Drivers.IntelGen9Clocks,
  Drivers.IntelGen9DdiValues,
  Drivers.IntelGen9Dpll;

const
  Gen8DisplayPortIsr = $44440;
  Gen9HotplugDdiAShift = 3;
  HotplugPollMilliseconds = 250;
  { DP_EDP_DPCD_REV and DP_EDP_14. }
  EdpDpcdRevision = $700;
  EdpRevision14 = 3;
  MaximumGen9Width = 4096;
  MaximumGen9Height = 4096;
  PortNames: array[0..2] of PChar = ('A', 'B', 'C');
  KindNames: array[TGen9OutputKind] of PChar = ('none', 'eDP', 'DP', 'HDMI');

procedure InitGen9Outputs(Gpu: PIntelGpu);
var
  Index: LongInt;
  Child: ^TIntelVbtChild;
  Output: ^TIntelGen9Output;
begin
  Gpu^.Gen9.OutputCount := 0;
  for Index := 0 to Gpu^.Vbt.ChildCount - 1 do
  begin
    Child := @Gpu^.Vbt.Children[Index];
    if (Child^.Port < 0) or (Child^.Port >= Gen9Ports) or (Gpu^.Gen9.OutputCount >= Gen9Ports) then
      Continue;
    Output := @Gpu^.Gen9.Outputs[Gpu^.Gen9.OutputCount];
    ZeroMemory(Output, SizeOf(TIntelGen9Output));
    if Child^.IsEdp then
      Output^.Kind := Gen9OutputEdp
    else if Child^.IsDisplayPort then
      Output^.Kind := Gen9OutputDisplayPort
    else if Child^.IsHdmi then
      Output^.Kind := Gen9OutputHdmi
    else
      Continue;
    Output^.Port := Child^.Port;
    Output^.AuxIndex := AuxIndexOf(Gpu, Child^.AuxChannel);
    if Output^.AuxIndex < 0 then
      Output^.AuxIndex := Child^.Port;
    Output^.DdcPin := Child^.DdcPin;
    Output^.LaneReversal := Child^.LaneReversal;
    Output^.HdmiLevelShift := Child^.HdmiLevelShift;
    Output^.MaximumLinkRate := Child^.MaximumLinkRate;
    Output^.HdmiMaximumClock := Child^.HdmiMaximumClock;
    Output^.DpMaximumLanes := Child^.DpMaximumLanes;
    Output^.Pipe := -1;
    Output^.Encoder := -1;
    Output^.Connector := -1;
    Inc(Gpu^.Gen9.OutputCount);
    DebugBeginMessage;
    DebugWriteTag('intel');
    DebugWrite('Gen9 output ');
    DebugWriteDecimal(Gpu^.Gen9.OutputCount - 1);
    DebugWrite(': ');
    DebugWrite(KindNames[Output^.Kind]);
    DebugWrite(' on port ');
    DebugWrite(PortNames[Output^.Port]);
    if Output^.Kind = Gen9OutputHdmi then
    begin
      DebugWrite(', GMBUS pin ');
      DebugWriteDecimal(Output^.DdcPin);
      DebugWrite(', level shift ');
      DebugWriteSignedDecimal(Output^.HdmiLevelShift);
    end
    else
    begin
      DebugWrite(', AUX ');
      DebugWriteDecimal(Output^.AuxIndex);
    end;
    if Output^.LaneReversal then
      DebugWrite(', lanes reversed');
    DebugWriteLine('');
    DebugEndMessage;
  end;
end;

function ValidEdid(const Edid: array of Byte): Boolean;
var
  Index: LongInt;
  Sum: Byte;
begin
  Result := (Edid[0] = 0) and (Edid[1] = $FF) and (Edid[7] = 0);
  if not Result then
    Exit;
  Sum := 0;
  for Index := 0 to 127 do
    Sum := Byte(Sum + Edid[Index]);
  Result := Sum = 0;
end;

type
  TEdidReadContext = record
    Gpu: PIntelGpu;
    Output: ^TIntelGen9Output;
  end;
  PEdidReadContext = ^TEdidReadContext;

function ReadBlockOfOutput(Context: Pointer; Block: LongWord; Data: PByte): Boolean;
var
  Read: PEdidReadContext;
begin
  Read := PEdidReadContext(Context);
  if Read^.Output^.Kind = Gen9OutputHdmi then
    Result := ReadIntelEdidOverGmbus(Read^.Gpu, Read^.Output^.DdcPin, Block, Data)
  else
    Result := ReadIntelEdidOverAux(Read^.Gpu, Read^.Output^.AuxIndex, Block, Data);
end;

{ _drm_do_get_edid's extension part, then drm_parse_cea_ext; an
  extension that does not read loses the whole EDID, as in Linux. }
procedure ReadExtensions(Gpu: PIntelGpu; Output: Pointer);
var
  Context: TEdidReadContext;
  Target: ^TIntelGen9Output;
begin
  Target := Output;
  Context.Gpu := Gpu;
  Context.Output := Target;
  Target^.EdidBlocks := 1;
  if Target^.HasEdid and not ReadEdidExtensions(@ReadBlockOfOutput, @Context, @Target^.Edid[0], Target^.EdidBlocks) then
  begin
    Target^.HasEdid := False;
    Target^.EdidBlocks := 0;
  end;
  if Target^.HasEdid then
    ParseCtaExtensions(@Target^.Edid[0], Target^.EdidBlocks, Target^.Sink)
  else
    ParseCtaExtensions(@Target^.Edid[0], 0, Target^.Sink);
end;

function DetectGen9Output(Gpu: PIntelGpu; Index: LongInt): Boolean;
var
  Output: ^TIntelGen9Output;
  VddTurnedOn: Boolean;
begin
  Output := @Gpu^.Gen9.Outputs[Index];
  Output^.HasDpcd := False;
  Output^.HasEdid := False;
  if Output^.Kind = Gen9OutputHdmi then
  begin
    { intel_hdmi_detect: a monitor is there when its EDID reads. }
    Output^.HasEdid := (Output^.DdcPin <> 0) and ReadIntelEdidOverGmbus(Gpu, Output^.DdcPin, 0, @Output^.Edid[0]) and
      ValidEdid(Output^.Edid);
    ReadExtensions(Gpu, Output);
    Output^.Connected := Output^.HasEdid;
    Exit(Output^.Connected);
  end;
  { The panel's AUX needs VDD (intel_pps_vdd_on_unlocked). }
  VddTurnedOn := (Output^.Kind = Gen9OutputEdp) and (Gpu^.Gen9.Panel.Sequencer >= 0) and IntelPanelVddOn(Gpu);
  Output^.HasDpcd := ReadIntelDpcd(Gpu, Output^.AuxIndex, 0, @Output^.Dpcd[0], Gen9DpcdBytes) and
    (Output^.Dpcd[0] <> 0);
  { intel_edp_init_dpcd: before eDP 1.4 the panel runs the maximum
    link (use_max_params). }
  Output^.EdpRevision := 0;
  if Output^.HasDpcd and (Output^.Kind = Gen9OutputEdp) and
     not ReadIntelDpcd(Gpu, Output^.AuxIndex, EdpDpcdRevision, @Output^.EdpRevision, 1) then
    Output^.EdpRevision := 0;
  if Output^.HasDpcd then
    Output^.HasEdid := ReadIntelEdidOverAux(Gpu, Output^.AuxIndex, 0, @Output^.Edid[0]) and ValidEdid(Output^.Edid);
  ReadExtensions(Gpu, Output);
  if VddTurnedOn then
    IntelPanelVddOff(Gpu);
  { eDP: the panel is always there (the firmware's EDID stands in). }
  if (Output^.Kind = Gen9OutputEdp) and not Output^.HasEdid and Gpu^.HasFirmwareEdid then
  begin
    CopyMemory(@Output^.Edid[0], @Gpu^.FirmwareEdid[0], 128);
    Output^.HasEdid := ValidEdid(Output^.Edid);
    Output^.EdidBlocks := 1;
  end;
  Output^.Connected := Output^.HasDpcd or (Output^.Kind = Gen9OutputEdp);
  Result := Output^.Connected;
end;

{ The source's TMDS limit (594 MHz on Gemini Lake, which scrambles
  above 340 MHz; 300 MHz on Broxton) under the VBT's. }
function Gen9HdmiSourceMaximum(Gpu: PIntelGpu; Index: LongInt): LongWord;
begin
  Result := IntelHdmiSourceMaximumTmds(Gpu^.Facts.DisplayVersion, Gpu^.Gen9.Outputs[Index].HdmiMaximumClock);
end;

{ hdmi_port_clock_limit: the source's, then the sink's TMDS limit from
  its HDMI blocks, or single-link DVI's 165 MHz for a monitor that is
  not HDMI. }
function Gen9HdmiClockLimit(Gpu: PIntelGpu; Index: LongInt): LongWord;
var
  Output: ^TIntelGen9Output;
begin
  Output := @Gpu^.Gen9.Outputs[Index];
  Result := IntelHdmiPortClockLimit(Gen9HdmiSourceMaximum(Gpu, Index), Output^.Sink, Output^.Sink.IsHdmi);
end;

function PlanGen9DpLink(Gpu: PIntelGpu; Index: LongInt; PixelClock: LongWord;
  out BitsPerPixel, LinkRate, Lanes: LongWord): Boolean;
var
  Output: ^TIntelGen9Output;
  VbtBitsPerPixel: LongWord;
begin
  Output := @Gpu^.Gen9.Outputs[Index];
  VbtBitsPerPixel := 0;
  if Output^.Kind = Gen9OutputEdp then
    VbtBitsPerPixel := Gpu^.Vbt.EdpPanel.BitsPerPixel;
  BitsPerPixel := Gen9DpBitsPerPixel(VbtBitsPerPixel, @Output^.Edid[0]);
  { intel_dp_max_common_lane_count: the sink's and the VBT's. }
  Lanes := Output^.Dpcd[2] and $1F;
  if (Output^.DpMaximumLanes <> 0) and (Output^.DpMaximumLanes < Lanes) then
    Lanes := Output^.DpMaximumLanes;
  Result := ChooseGen9DpLink(LongWord(Output^.Dpcd[1]) * 27000, Lanes, Output^.MaximumLinkRate,
    PixelClock, BitsPerPixel, (Output^.Kind = Gen9OutputEdp) and (Output^.EdpRevision < EdpRevision14), LinkRate,
    Lanes);
end;

function Gen9ModeProblem(Gpu: PIntelGpu; Index: LongInt; const Mode: TDrmModeModeinfo): PChar;
var
  Output: ^TIntelGen9Output;
  GeminiLake: Boolean;
  Rate: LongWord;
  Lanes: LongWord;
  Cdclk: LongWord;
  BitsPerPixel: LongWord;
  Dividers: TBroxtonDividers;
  Plan: TIntelHdmiPlan;
begin
  Result := nil;
  Output := @Gpu^.Gen9.Outputs[Index];
  GeminiLake := Gpu^.Facts.DisplayVersion >= 10;
  if (Mode.Clock = 0) or (Mode.Hdisplay = 0) or (Mode.Vdisplay = 0) or (Mode.Htotal <= Mode.Hdisplay) or
     (Mode.Vtotal <= Mode.Vdisplay) then
    Exit('the mode has no clock, size or blanking');
  if (Mode.Flags and DrmModeFlagInterlace) <> 0 then
    Exit('interlaced modes are not made');
  if (Mode.Hdisplay > MaximumGen9Width) or (Mode.Vdisplay > MaximumGen9Height) then
    Exit('wider or taller than the planes go');
  if Output^.Kind = Gen9OutputHdmi then
  begin
    { hdmi_port_clock_valid. }
    Result := IntelHdmiPortClockProblem(Mode.Clock, Gen9HdmiClockLimit(Gpu, Index), GeminiLake);
    if Result <> nil then
      Exit;
    if not PlanIntelHdmi(Mode, Output^.Sink, 24, Mode.Clock, Gen9HdmiSourceMaximum(Gpu, Index), Plan) then
      Exit('its picture aspect does not fit the AVI infoframe');
    if not FindBroxtonHdmiDividers(Mode.Clock, Dividers) then
      Exit('no port PLL dividers make its clock');
    Cdclk := Gen9PipeMinimumCdclk(GeminiLake, Mode.Clock, True, False, 0, 0);
  end
  else
  begin
    if not Output^.HasDpcd then
      Exit('the sink''s DPCD was not read');
    if not PlanGen9DpLink(Gpu, Index, Mode.Clock, BitsPerPixel, Rate, Lanes) then
      Exit('no DP link the sink and port share carries it');
    Cdclk := Gen9PipeMinimumCdclk(GeminiLake, Mode.Clock, Output^.Kind <> Gen9OutputEdp, True, Rate, Lanes);
  end;
  if Gen9CdclkAtLeast(GeminiLake, Cdclk) < Cdclk then
    Exit('it needs a CDCLK above the platform''s');
end;

{ An EDID detailed timing as a mode. }
function ModeOfTiming(const Timing: TEdidDetailedTiming; Preferred: Boolean): TDrmModeModeinfo;
var
  Total: QWord;
begin
  Total := QWord(Timing.HorizontalActive + Timing.HorizontalBlank) * (Timing.VerticalActive + Timing.VerticalBlank);
  Result := MakeKmsMode(Timing.HorizontalActive, Timing.VerticalActive, 60, Preferred);
  Result.Clock := Timing.ClockKilohertz;
  Result.Hdisplay := Timing.HorizontalActive;
  Result.HsyncStart := Timing.HorizontalActive + Timing.HorizontalSyncOffset;
  Result.HsyncEnd := Result.HsyncStart + Timing.HorizontalSyncWidth;
  Result.Htotal := Timing.HorizontalActive + Timing.HorizontalBlank;
  Result.Vdisplay := Timing.VerticalActive;
  Result.VsyncStart := Timing.VerticalActive + Timing.VerticalSyncOffset;
  Result.VsyncEnd := Result.VsyncStart + Timing.VerticalSyncWidth;
  Result.Vtotal := Timing.VerticalActive + Timing.VerticalBlank;
  Result.Flags := 0;
  if Timing.PositiveHorizontalSync then
    Result.Flags := Result.Flags or DrmModeFlagPhsync
  else
    Result.Flags := Result.Flags or DrmModeFlagNhsync;
  if Timing.PositiveVerticalSync then
    Result.Flags := Result.Flags or DrmModeFlagPvsync
  else
    Result.Flags := Result.Flags or DrmModeFlagNvsync;
  if Total <> 0 then
    Result.Vrefresh := LongWord((QWord(Timing.ClockKilohertz) * 1000 + Total div 2) div Total);
end;

function Listed(const Modes: array of TDrmModeModeinfo; Count: LongInt; Width, Height: LongWord): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to Count - 1 do
    if (Modes[Index].Hdisplay = Width) and (Modes[Index].Vdisplay = Height) then
      Exit(True);
  Result := False;
end;

procedure AddMode(Gpu: PIntelGpu; Index: LongInt; const Mode: TDrmModeModeinfo; var Modes: array of TDrmModeModeinfo;
  var Count: LongInt);
begin
  if (Count > High(Modes)) or Listed(Modes, Count, Mode.Hdisplay, Mode.Vdisplay) or
     (Gen9ModeProblem(Gpu, Index, Mode) <> nil) then
    Exit;
  Modes[Count] := Mode;
  Inc(Count);
end;

function Gen9OutputModes(Gpu: PIntelGpu; Index: LongInt; out Modes: array of TDrmModeModeinfo): LongInt;
var
  Output: ^TIntelGen9Output;
  Pipe: LongInt;
  Descriptor: LongInt;
  Timing: TEdidDetailedTiming;
  List: TDisplayModeList;
  Limits: TDisplayModeLimits;
  Mode: TDrmModeModeinfo;
  Entry: LongInt;
begin
  Result := 0;
  Output := @Gpu^.Gen9.Outputs[Index];
  if not Output^.Connected then
    Exit;
  { A pipe the firmware lit keeps its mode first (no mode set at boot). }
  Pipe := Output^.Pipe;
  if Output^.FirmwareLit and (Pipe >= 0) then
  begin
    Modes[0] := Gpu^.Pipes[Pipe].Readout.Mode;
    Modes[0].ModeType := Modes[0].ModeType or DrmModeTypePreferred;
    Result := 1;
  end;
  if Output^.HasEdid then
  begin
    for Descriptor := 0 to 3 do
      if ReadEdidDetailedTiming(@Output^.Edid[0], Descriptor, Timing) and not Timing.Interlaced then
        AddMode(Gpu, Index, ModeOfTiming(Timing, Result = 0), Modes, Result);
    ZeroMemory(@Limits, SizeOf(Limits));
    Limits.MaximumWidth := MaximumGen9Width;
    Limits.MaximumHeight := MaximumGen9Height;
    Limits.FramebufferBytes := QWord(MaximumGen9Width) * MaximumGen9Height * 4;
    BeginModeList(List, Limits);
    AddEdidModes(@Output^.Edid[0], List);
    for Entry := 0 to List.Count - 1 do
    begin
      Mode := MakeKmsMode(List.Modes[Entry].Width, List.Modes[Entry].Height, 60, False);
      AddMode(Gpu, Index, Mode, Modes, Result);
    end;
  end
  else if (Output^.Kind = Gen9OutputEdp) and Gpu^.Vbt.PanelTimings.Valid and (Result = 0) then
  begin
    Timing.ClockKilohertz := Gpu^.Vbt.PanelTimings.ClockKilohertz;
    Timing.HorizontalActive := Gpu^.Vbt.PanelTimings.HorizontalActive;
    Timing.HorizontalBlank := Gpu^.Vbt.PanelTimings.HorizontalBlank;
    Timing.HorizontalSyncOffset := Gpu^.Vbt.PanelTimings.HorizontalFrontPorch;
    Timing.HorizontalSyncWidth := Gpu^.Vbt.PanelTimings.HorizontalSync;
    Timing.VerticalActive := Gpu^.Vbt.PanelTimings.VerticalActive;
    Timing.VerticalBlank := Gpu^.Vbt.PanelTimings.VerticalBlank;
    Timing.VerticalSyncOffset := Gpu^.Vbt.PanelTimings.VerticalFrontPorch;
    Timing.VerticalSyncWidth := Gpu^.Vbt.PanelTimings.VerticalSync;
    Timing.PositiveHorizontalSync := Gpu^.Vbt.PanelTimings.PositiveHorizontalSync;
    Timing.PositiveVerticalSync := Gpu^.Vbt.PanelTimings.PositiveVerticalSync;
    Timing.Interlaced := False;
    AddMode(Gpu, Index, ModeOfTiming(Timing, True), Modes, Result);
  end;
  { Something to show on a monitor whose EDID lists nothing usable. }
  if Result = 0 then
    AddMode(Gpu, Index, MakeKmsMode(1024, 768, 60, True), Modes, Result);
end;

procedure PublishGen9Output(Gpu: PIntelGpu; Index: LongInt);
var
  Output: ^TIntelGen9Output;
  Modes: array[0..MaximumConnectorModes - 1] of TDrmModeModeinfo;
  Count: LongInt;
  Size: TEdidSize;
  Width: LongWord;
  Height: LongWord;
  Edid: PByte;
  Status: LongWord;
begin
  Output := @Gpu^.Gen9.Outputs[Index];
  if Output^.Connector < 0 then
    Exit;
  Count := Gen9OutputModes(Gpu, Index, Modes);
  Width := 0;
  Height := 0;
  if Output^.HasEdid and ParseEdid(@Output^.Edid[0], Size) then
  begin
    Width := Size.WidthMillimetres;
    Height := Size.HeightMillimetres;
  end
  else if Output^.Kind = Gen9OutputEdp then
  begin
    Width := Gpu^.Vbt.PanelTimings.WidthMillimetres;
    Height := Gpu^.Vbt.PanelTimings.HeightMillimetres;
  end;
  Edid := nil;
  if Output^.HasEdid then
    Edid := @Output^.Edid[0];
  Status := DrmConnectionConnected;
  if not Output^.Connected then
    Status := DrmConnectionDisconnected;
  if (Count = 0) or not Output^.Connected then
  begin
    SetKmsConnectorModes(@Gpu^.Graphics, Output^.Connector, Status, Modes[0..0], Width, Height, Edid, LongWord(Output^.EdidBlocks) * EdidBlockBytes);
    Gpu^.Graphics.Kms.Connectors[Output^.Connector].ModeCount := 0;
  end
  else
    SetKmsConnectorModes(@Gpu^.Graphics, Output^.Connector, Status, Modes[0..Count - 1], Width, Height, Edid, LongWord(Output^.EdidBlocks) * EdidBlockBytes);
end;

function LiveBit(Gpu: PIntelGpu; Port: LongInt): Boolean;
begin
  Result := (IntelRead32(Gpu^.Mmio, Gen8DisplayPortIsr) and (LongWord(1) shl (Gen9HotplugDdiAShift + Port))) <> 0;
end;

procedure LogChange(Gpu: PIntelGpu; Index: LongInt);
var
  Output: ^TIntelGen9Output;
begin
  Output := @Gpu^.Gen9.Outputs[Index];
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite('hotplug: ');
  DebugWrite(KindNames[Output^.Kind]);
  DebugWrite(' on port ');
  DebugWrite(PortNames[Output^.Port]);
  if Output^.Connected then
  begin
    DebugWrite(' connected');
    if Output^.HasDpcd then
    begin
      DebugWrite(', DPCD ');
      DebugWriteDecimal(Output^.Dpcd[0] shr 4);
      DebugWrite('.');
      DebugWriteDecimal(Output^.Dpcd[0] and $F);
      DebugWrite(' max ');
      DebugWriteDecimal(LongWord(Output^.Dpcd[1]) * 27000);
      DebugWrite(' kHz x');
      DebugWriteDecimal(Output^.Dpcd[2] and $1F);
    end;
    if Output^.HasEdid then
      DebugWriteLine(', EDID read')
    else
      DebugWriteLine(', no EDID');
  end
  else
    DebugWriteLine(' disconnected');
  DebugEndMessage;
end;

procedure HandleChange(Gpu: PIntelGpu; Index: LongInt);
var
  Was: Boolean;
  Connector: LongInt;
begin
  Was := Gpu^.Gen9.Outputs[Index].Connected;
  AcquireMutex(Gpu^.Gen9.Lock);
  DetectGen9Output(Gpu, Index);
  ReleaseMutex(Gpu^.Gen9.Lock);
  if Was = Gpu^.Gen9.Outputs[Index].Connected then
    Exit;
  LogChange(Gpu, Index);
  Connector := Gpu^.Gen9.Outputs[Index].Connector;
  AcquireMutex(Gpu^.Graphics.Lock);
  PublishGen9Output(Gpu, Index);
  ReleaseMutex(Gpu^.Graphics.Lock);
  { The emulation lights a new monitor and darkens a gone one (its own
    commits, which take the device's Lock). }
  ChangeEmulatedConnector(@Gpu^.Graphics, Connector);
end;

procedure RunHotplug(Context: Pointer);
var
  Gpu: PIntelGpu;
  Index: LongInt;
  Live: LongWord;
  Changed: LongWord;
begin
  Gpu := PIntelGpu(Context);
  repeat
    SleepMilliseconds(HotplugPollMilliseconds);
    Live := 0;
    for Index := 0 to Gpu^.Gen9.OutputCount - 1 do
      if (Gpu^.Gen9.Outputs[Index].Kind <> Gen9OutputEdp) and LiveBit(Gpu, Gpu^.Gen9.Outputs[Index].Port) then
        Live := Live or (LongWord(1) shl Index);
    Changed := Live xor Gpu^.Gen9.HotplugLive;
    Gpu^.Gen9.HotplugLive := Live;
    for Index := 0 to Gpu^.Gen9.OutputCount - 1 do
      if (Changed and (LongWord(1) shl Index)) <> 0 then
        HandleChange(Gpu, Index);
  until False;
end;

procedure StartGen9Hotplug(Gpu: PIntelGpu);
var
  Index: LongInt;
begin
  if Gpu^.Gen9.HotplugThreadStarted then
    Exit;
  Gpu^.Gen9.HotplugLive := 0;
  for Index := 0 to Gpu^.Gen9.OutputCount - 1 do
    if (Gpu^.Gen9.Outputs[Index].Kind <> Gen9OutputEdp) and Gpu^.Gen9.Outputs[Index].Connected then
      Gpu^.Gen9.HotplugLive := Gpu^.Gen9.HotplugLive or (LongWord(1) shl Index);
  Gpu^.Gen9.HotplugThreadStarted := CreateSystemThread(@RunHotplug, Gpu, DefaultThreadPriority, 'IntelHotplug',
    False) <> nil;
end;

end.
