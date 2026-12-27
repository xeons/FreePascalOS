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

  The sequences follow Linux's drivers/gpu/drm/i915/display/
  intel_ddi.c (hsw_ddi_pre_enable_dp, intel_ddi_pre_enable_hdmi,
  intel_ddi_prepare_link_retrain, intel_ddi_set_link_train,
  intel_ddi_set_idle_link_train, intel_ddi_enable, intel_ddi_enable_hdmi,
  intel_ddi_disable_dp, intel_ddi_post_disable_dp,
  intel_ddi_post_disable_hdmi, intel_ddi_buf_disable,
  intel_wait_ddi_buf_idle, intel_wait_ddi_buf_active), intel_display.c
  (hsw_crtc_enable, hsw_crtc_disable, hsw_configure_cpu_transcoder,
  intel_enable_transcoder, intel_disable_transcoder), intel_dp.c
  (intel_dp_set_power) and intel_dp_link_training.c:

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
  A Broxton or Gemini Lake DDI port lit on a pipe and darkened again
  (docs/architecture/intel-graphics-gen9.md, "Mode setting"), step by
  step in the order Drivers.IntelGen9DdiValues gives: the port PLL, the
  eDP panel's power, DP link training through Drivers.IntelDpTraining
  (the source's side here: PLL, DDI buffer, DP_TP_CTL patterns and the
  PHY's swing levels), the transcoder and pipe, then the DDI function and
  the backlight. Passive level, the Gen9 lock held; it waits (panel
  delays, AUX, PLL locks) and logs after the steps.
}
unit Drivers.IntelGen9Ddi;

{$mode objfpc}

interface

uses
  Abi.Graphics,
  Drivers.IntelGpuState;

{ Lights output Index of Gpu^.Gen9.Outputs on Pipe with Mode (its link
  rate and lanes chosen already for DP); nil when lit, else the step
  that failed (the port is darkened again). }
function EnableGen9Output(Gpu: PIntelGpu; Index, Pipe: LongInt; const Mode: TDrmModeModeinfo): PChar;
{ Darkens the output (and its pipe). }
procedure DisableGen9Output(Gpu: PIntelGpu; Index: LongInt);

implementation

uses
  Kernel.Scheduler,
  Drivers.IntelMmio,
  Drivers.IntelDisplayRegisters,
  Drivers.IntelModeTimings,
  Drivers.IntelDisplayClocks,
  Drivers.IntelAux,
  Drivers.IntelPlanes,
  Drivers.IntelPanelPower,
  Drivers.IntelGen9State,
  Drivers.IntelGen9Ddb,
  Drivers.IntelGen9DdiValues,
  Drivers.IntelGen9Dpll,
  Drivers.IntelGen9Backlight,
  Drivers.IntelBroxtonPhy,
  Drivers.IntelBroxtonPhyTables,
  Drivers.IntelDpTraining,
  Drivers.IntelGen9PowerMap,
  Drivers.IntelGen9Power,
  Drivers.IntelGen9Hdmi;

const
  DdiBufferActiveMicroseconds = 518;
  DdiBufferIdleMicroseconds = 16;
  DdiBufferWaitMicroseconds = 10000;
  IdleDoneWaitMicroseconds = 2000;
  TranscoderOffWaitMilliseconds = 100;
  TranscoderMultiplier = $6002C;
  ChickenTranscoderA = $420C0;
  ChickenTranscoderEdp = $420CC;
  FrameStartDelayMask = LongWord(3) shl 27;
  LineTimeWatermark = $45270;
  DisplayArbitrationControl2 = $45004;
  DisplayIpcEnable = $8;
  DpcdSetPower = $600;
  DpcdSetPowerD0 = 1;
  DpcdSetPowerD3 = 2;
  DpcdDownspreadControl = $107;
  DpcdTrainingAuxReadInterval = $0E;
  DdiFunctionPortSync = (LongWord(1) shl 15) or (LongWord(3) shl 18);
  DdiFunctionPortAndMode = (LongWord(7) shl 28) or (LongWord(7) shl 24);

type
  TTrainingContext = record
    Gpu: PIntelGpu;
    Output: ^TIntelGen9Output;
  end;
  PTrainingContext = ^TTrainingContext;

function GeminiLake(Gpu: PIntelGpu): Boolean;
begin
  Result := Gpu^.Facts.DisplayVersion >= 10;
end;

function DdiKindOf(const Output: TIntelGen9Output): TGen9DdiKind;
begin
  case Output.Kind of
    Gen9OutputEdp: Result := Gen9DdiEdp;
    { HDMI signalling (with infoframes) for an HDMI sink, DVI for
      another (intel_ddi_transcoder_func_reg_val_get). }
    Gen9OutputHdmi:
      if Output.Hdmi.HasHdmiSink then
        Result := Gen9DdiHdmi
      else
        Result := Gen9DdiDvi;
  else
    Result := Gen9DdiDisplayPort;
  end;
end;

function SwingTableOf(Gpu: PIntelGpu; const Output: TIntelGen9Output): PBroxtonSwingTable;
begin
  case Output.Kind of
    Gen9OutputEdp: Result := BroxtonSwingTable(BroxtonOutputEdp, Gpu^.Vbt.EdpLowSwing);
    Gen9OutputHdmi: Result := BroxtonSwingTable(BroxtonOutputHdmi, False);
  else
    Result := BroxtonSwingTable(BroxtonOutputDisplayPort, False);
  end;
end;

{ intel_wait_ddi_buf_active / intel_wait_ddi_buf_idle. }
procedure WaitBufferActive(Gpu: PIntelGpu; Port: LongInt);
begin
  if not GeminiLake(Gpu) then
    IntelDelayMicroseconds(DdiBufferActiveMicroseconds)
  else
    IntelSpinFor(Gpu^.Mmio, PortRegister(DdiBufferControl, Port), DdiBufferIdle, 0, DdiBufferWaitMicroseconds);
end;

procedure WaitBufferIdle(Gpu: PIntelGpu; Port: LongInt);
begin
  if not GeminiLake(Gpu) then
    IntelDelayMicroseconds(DdiBufferIdleMicroseconds)
  else
    IntelSpinFor(Gpu^.Mmio, PortRegister(DdiBufferControl, Port), DdiBufferIdle, DdiBufferIdle,
      DdiBufferWaitMicroseconds);
end;

{ intel_ddi_buf_disable. }
procedure DisableBuffer(Gpu: PIntelGpu; const Output: TIntelGen9Output);
begin
  IntelModify32(Gpu^.Mmio, PortRegister(DdiBufferControl, Output.Port), DdiBufferEnable, 0);
  if Output.Kind <> Gen9OutputHdmi then
    IntelModify32(Gpu^.Mmio, Gen9DdiRegister(DpTransportControlBase, Output.Port), DpTransportEnable, 0);
  WaitBufferIdle(Gpu, Output.Port);
end;

procedure SetLevels(Gpu: PIntelGpu; const Output: TIntelGen9Output; Level: LongInt; Lanes: LongInt);
var
  Levels: TBroxtonLaneLevels;
  Lane: LongInt;
begin
  for Lane := 0 to High(Levels) do
    Levels[Lane] := Level;
  SetBroxtonSignalLevels(Gpu, Output.Port, SwingTableOf(Gpu, Output), Lanes, Levels);
end;

function ProgramPll(Gpu: PIntelGpu; var Output: TIntelGen9Output; PortClock: LongWord): Boolean;
var
  Dividers: TBroxtonDividers;
begin
  if Output.Kind = Gen9OutputHdmi then
    Result := FindBroxtonHdmiDividers(PortClock, Dividers)
  else
    Result := BroxtonDisplayPortDividers(PortClock, Dividers);
  Result := Result and ComputeBroxtonPllState(Dividers, PortClock, Output.Pll) and
    EnableBroxtonPortPll(Gpu, Output.Port, Output.Pll);
  if Result then
    Output.PortClock := PortClock
  else
    Output.PortClock := 0;
end;

{ --- Link training's source side ------------------------------------------- }

function TrainingSetLink(Context: Pointer; LinkRate, Lanes: LongWord): Boolean;
var
  Gpu: PIntelGpu;
  Output: ^TIntelGen9Output;
  Port: LongInt;
begin
  Gpu := PTrainingContext(Context)^.Gpu;
  Output := PTrainingContext(Context)^.Output;
  Port := Output^.Port;
  { intel_ddi_prepare_link_retrain: the port off first if it runs. }
  if (IntelRead32(Gpu^.Mmio, PortRegister(DdiBufferControl, Port)) and DdiBufferEnable) <> 0 then
    DisableBuffer(Gpu, Output^);
  { A fallback to another rate: the PLL again (Linux does it with a
    modeset of the pipe). }
  if Output^.PortClock <> LinkRate then
  begin
    DisableBroxtonPortPll(Gpu, Port);
    if not ProgramPll(Gpu, Output^, LinkRate) then
      Exit(False);
  end;
  SetBroxtonLaneOptimization(Gpu, Port, BroxtonLaneOptimizationMask(Lanes));
  Output^.LinkRate := LinkRate;
  Output^.Lanes := Lanes;
  Output^.DdiBuffer := Gen9DdiBufferForDp(Port, Lanes, Output^.LaneReversal);
  IntelWrite32(Gpu^.Mmio, Gen9DdiRegister(DpTransportControlBase, Port),
    Gen9DpTransportStart((Output^.Dpcd[2] and $80) <> 0));
  IntelWrite32(Gpu^.Mmio, PortRegister(DdiBufferControl, Port), Output^.DdiBuffer or DdiBufferEnable);
  IntelRead32(Gpu^.Mmio, PortRegister(DdiBufferControl, Port));
  WaitBufferActive(Gpu, Port);
  Result := True;
end;

procedure TrainingSetSource(Context: Pointer; Pattern: LongWord; const Levels: TDpLaneLevels);
var
  Gpu: PIntelGpu;
  Output: ^TIntelGen9Output;
  Lane: LongInt;
  Entries: TBroxtonLaneLevels;
  Control: LongWord;
begin
  Gpu := PTrainingContext(Context)^.Gpu;
  Output := PTrainingContext(Context)^.Output;
  { intel_dp_set_signal_levels: each lane's swing and pre-emphasis as
    the Broxton table's entry. }
  for Lane := 0 to High(Entries) do
  begin
    Entries[Lane] := BroxtonDisplayPortLevel(Levels[Lane] and 3, (Levels[Lane] shr 3) and 3);
    if Entries[Lane] < 0 then
      Entries[Lane] := 0;
  end;
  SetBroxtonSignalLevels(Gpu, Output^.Port, SwingTableOf(Gpu, Output^), Output^.Lanes, Entries);
  Output^.Levels := Levels;
  Control := Gen9DdiRegister(DpTransportControlBase, Output^.Port);
  if Pattern = PatternNone then
  begin
    { intel_ddi_set_idle_link_train (port A does not wait before
      display 12), then the normal pattern (intel_dp_stop_link_train). }
    IntelModify32(Gpu^.Mmio, Control, DpTransportTrainMask, DpTransportTrainIdle);
    if Output^.Port <> 0 then
      IntelSpinFor(Gpu^.Mmio, Gen9DdiRegister(DpTransportStatusBase, Output^.Port), DpTransportIdleDone,
        DpTransportIdleDone, IdleDoneWaitMicroseconds);
  end;
  IntelModify32(Gpu^.Mmio, Control, DpTransportTrainMask, Gen9DpTransportPattern(Pattern));
  IntelRead32(Gpu^.Mmio, Control);
end;

function TrainingWrite(Context: Pointer; Address: LongWord; Data: PByte; Count: LongWord): Boolean;
begin
  Result := WriteIntelDpcd(PTrainingContext(Context)^.Gpu, PTrainingContext(Context)^.Output^.AuxIndex, Address,
    Data, Count);
end;

function TrainingRead(Context: Pointer; Address: LongWord; Data: PByte; Count: LongWord): Boolean;
begin
  Result := ReadIntelDpcd(PTrainingContext(Context)^.Gpu, PTrainingContext(Context)^.Output^.AuxIndex, Address,
    Data, Count);
end;

procedure TrainingDelay(Context: Pointer; Microseconds: LongWord);
begin
  if Microseconds >= 1000 then
    SleepMilliseconds((Microseconds + 999) div 1000)
  else
    IntelDelayMicroseconds(Microseconds);
end;

function SinkOf(const Output: TIntelGen9Output): TDpSinkCapabilities;
var
  Interval: LongWord;
  Index: LongInt;
begin
  Result.MaximumLinkRate := LongWord(Output.Dpcd[1]) * 27000;
  Result.MaximumLanes := Output.Dpcd[2] and $1F;
  Result.EnhancedFraming := (Output.Dpcd[2] and $80) <> 0;
  { TPS3 from DPCD 1.2 (bit 6), TPS4 from 1.4 (bit 7 of 3); Broxton's
    source has TPS3 (display 9 on), Gemini Lake's TPS4 too (10 on). }
  Result.SupportsPatternThree := (Output.Dpcd[0] >= $12) and ((Output.Dpcd[2] and $40) <> 0);
  Result.SupportsPatternFour := False;
  { drm_dp_read_channel_eq_delay: 400 us, or 4 ms a step (at most 4). }
  Interval := Output.Dpcd[DpcdTrainingAuxReadInterval] and $7F;
  if Interval > 4 then
    Interval := 4;
  if Interval = 0 then
    Result.EqualizationDelay := 400
  else
    Result.EqualizationDelay := Interval * 4000;
  { use_rate_select: an eDP 1.4 panel's rates by their index. }
  Result.RateTableCount := Output.SinkRates.Count;
  for Index := 0 to High(Result.RateTable) do
    if Index < Output.SinkRates.Count then
      Result.RateTable[Index] := Output.SinkRates.Rates[Index]
    else
      Result.RateTable[Index] := 0;
  if Result.RateTableCount > 0 then
    Result.MaximumLinkRate := Output.SinkRates.Rates[Output.SinkRates.Count - 1];
end;

{ intel_dp_start_link_train with the fallbacks of
  intel_dp_get_link_train_fallback_values that still fit the mode. }
function TrainLink(Gpu: PIntelGpu; var Output: TIntelGen9Output; const Mode: TDrmModeModeinfo): Boolean;
var
  Context: TTrainingContext;
  Callbacks: TDpTrainingCallbacks;
  Sink: TDpSinkCapabilities;
  Outcome: TDpTrainingResult;
  Rate: LongWord;
  Lanes: LongWord;
  Coding: array[0..1] of Byte;
  Common: TGen9DpRates;
begin
  Context.Gpu := Gpu;
  Context.Output := @Output;
  Callbacks.Context := @Context;
  Callbacks.SetLink := @TrainingSetLink;
  Callbacks.SetSource := @TrainingSetSource;
  Callbacks.WriteDpcd := @TrainingWrite;
  Callbacks.ReadDpcd := @TrainingRead;
  Callbacks.Delay := @TrainingDelay;
  Sink := SinkOf(Output);
  if GeminiLake(Gpu) then
    Sink.SupportsPatternFour := (Output.Dpcd[0] >= $14) and ((Output.Dpcd[3] and $80) <> 0);
  { intel_dp_link_training_set_mode: no downspread, 8b/10b. }
  Coding[0] := 0;
  Coding[1] := 1;
  WriteIntelDpcd(Gpu, Output.AuxIndex, DpcdDownspreadControl, @Coding[0], 2);
  Outcome.Attempts := 0;
  Outcome.Trained := False;
  Outcome.FailedStep := nil;
  Rate := Output.LinkRate;
  Lanes := Output.Lanes;
  { The fallbacks among the common rates up to the planned one. }
  Gen9CommonDpRates(LongWord(Output.Dpcd[1]) * 27000, Output.SinkRates, Output.MaximumLinkRate, Common);
  while (Common.Count > 0) and (Common.Rates[Common.Count - 1] > Rate) do
    Dec(Common.Count);
  repeat
    if ModeFitsLink(Output.BitsPerPixel, Mode.Clock, Lanes, Rate) and (Lanes <= Sink.MaximumLanes) and
       TrainDpLinkAt(Callbacks, Sink, Rate, Lanes, Outcome) then
      Exit(True);
  until not NextGen9DpFallback(Common, Rate, Lanes);
  Result := False;
end;

{ --- The steps ------------------------------------------------------------------ }

function ChickenTranscoder(Transcoder: LongInt): LongWord;
begin
  if Transcoder = IntelTranscoderEdp then
    Result := ChickenTranscoderEdp
  else
    Result := ChickenTranscoderA + LongWord(Transcoder) * 4;
end;

function SetSinkPower(Gpu: PIntelGpu; const Output: TIntelGen9Output; State: Byte): Boolean;
var
  Try_: LongInt;
begin
  { intel_dp_set_power: three tries a millisecond apart. }
  for Try_ := 1 to 3 do
  begin
    if WriteIntelDpcd(Gpu, Output.AuxIndex, DpcdSetPower, @State, 1) then
      Exit(True);
    SleepMilliseconds(1);
  end;
  Result := False;
end;

procedure WriteTimings(Gpu: PIntelGpu; const Output: TIntelGen9Output; Pipe: LongInt;
  const Mode: TDrmModeModeinfo);
var
  Registers: TIntelTimingRegisters;
  Values: TLinkMN;
  Transcoder: LongInt;
begin
  Transcoder := Output.Transcoder;
  if Output.Kind <> Gen9OutputHdmi then
  begin
    ComputeLinkMN(Output.BitsPerPixel, Output.Lanes, Mode.Clock, Output.LinkRate, Values);
    IntelWrite32(Gpu^.Mmio, TranscoderRegister(TranscoderDataM1, Transcoder),
      ((Values.TransferUnit - 1) shl TransferUnitShift) or Values.DataM);
    IntelWrite32(Gpu^.Mmio, TranscoderRegister(TranscoderDataN1, Transcoder), Values.DataN);
    IntelWrite32(Gpu^.Mmio, TranscoderRegister(TranscoderLinkM1, Transcoder), Values.LinkM);
    IntelWrite32(Gpu^.Mmio, TranscoderRegister(TranscoderLinkN1, Transcoder), Values.LinkN);
  end;
  ModeToTimingRegisters(Mode, Registers);
  IntelWrite32(Gpu^.Mmio, TranscoderRegister(TranscoderHtotal, Transcoder), Registers.Htotal);
  IntelWrite32(Gpu^.Mmio, TranscoderRegister(TranscoderHblank, Transcoder), Registers.Hblank);
  IntelWrite32(Gpu^.Mmio, TranscoderRegister(TranscoderHsync, Transcoder), Registers.Hsync);
  IntelWrite32(Gpu^.Mmio, TranscoderRegister(TranscoderVtotal, Transcoder), Registers.Vtotal);
  IntelWrite32(Gpu^.Mmio, TranscoderRegister(TranscoderVblank, Transcoder), Registers.Vblank);
  IntelWrite32(Gpu^.Mmio, TranscoderRegister(TranscoderVsync, Transcoder), Registers.Vsync);
  if Transcoder <> IntelTranscoderEdp then
    IntelWrite32(Gpu^.Mmio, TranscoderRegister(TranscoderMultiplier, Transcoder), 0);
  { hsw_set_frame_start_delay: one frame start delay (field 0). }
  IntelModify32(Gpu^.Mmio, ChickenTranscoder(Transcoder), FrameStartDelayMask, 0);
end;

function RunEnableStep(Gpu: PIntelGpu; var Output: TIntelGen9Output; Pipe: LongInt; const Mode: TDrmModeModeinfo;
  Step: TGen9DdiStep): Boolean;
var
  Transcoder: LongInt;
  PortClock: LongWord;
  Lanes: LongInt;
begin
  Result := True;
  Transcoder := Output.Transcoder;
  case Step of
    StepLaneOptimization:
      begin
        if Output.Kind = Gen9OutputHdmi then
          Lanes := 4
        else
          Lanes := Output.Lanes;
        SetBroxtonLaneOptimization(Gpu, Output.Port, BroxtonLaneOptimizationMask(Lanes));
      end;
    StepPortPll:
      begin
        if Output.Kind = Gen9OutputHdmi then
          PortClock := Mode.Clock
        else
          PortClock := Output.LinkRate;
        Result := ProgramPll(Gpu, Output, PortClock);
      end;
    StepPanelPowerOn:
      Result := IntelPanelPowerOn(Gpu);
    StepSignalLevels:
      if Output.Kind = Gen9OutputHdmi then
        SetLevels(Gpu, Output, BroxtonHdmiLevel(Output.HdmiLevelShift), 4)
      else
        SetLevels(Gpu, Output, 0, Output.Lanes);
    StepSinkPowerOn:
      SetSinkPower(Gpu, Output, DpcdSetPowerD0);
    StepLinkTraining:
      Result := TrainLink(Gpu, Output, Mode);
    StepTranscoderClock:
      IntelWrite32(Gpu^.Mmio, TranscoderClockSelectBase + LongWord(Transcoder) * 4,
        Gen9TranscoderClockSelect(Output.Port));
    StepInfoframes:
      SetGen9Infoframes(Gpu, Output, True);
    { A sink that does not take its SCDC settings is still lit, as in
      Linux (which only logs it). }
    StepSinkScrambling:
      Output.ScdcFailed := not SetGen9SinkScrambling(Gpu, Output, Output.Hdmi.HighTmdsClockRatio,
        Output.Hdmi.Scrambling);
    StepScramblingWait:
      Output.ScramblingUnseen := not WaitGen9SinkScrambling(Gpu, Output);
    StepMsa:
      IntelWrite32(Gpu^.Mmio, TranscoderRegister(TranscoderMsaMiscBase, Transcoder), Gen9MsaMisc(Output.BitsPerPixel));
    StepPipeSource:
      IntelWrite32(Gpu^.Mmio, TranscoderRegister(PipeSourceSize, Pipe),
        ((LongWord(Mode.Hdisplay) - 1) shl 16) or (LongWord(Mode.Vdisplay) - 1));
    StepPipeMisc:
      begin
        IntelWrite32(Gpu^.Mmio, PipeRegister(PipeMiscellaneous, Pipe), Gen9PipeMisc(Output.BitsPerPixel));
        LoadGen9PipeCsc(Gpu, Pipe, Output.Hdmi.LimitedColorRange);
      end;
    StepTranscoderTimings:
      WriteTimings(Gpu, Output, Pipe, Mode);
    StepTranscoderConfiguration:
      { hsw_set_transconf: progressive, off until intel_enable_transcoder. }
      IntelWrite32(Gpu^.Mmio, PipeRegister(TranscoderConfiguration, Transcoder), 0);
    StepLineTime:
      IntelWrite32(Gpu^.Mmio, LineTimeWatermark + LongWord(Pipe) * 4, Gen9LineTimeWatermark(Mode.Htotal, Mode.Clock,
        (IntelRead32(Gpu^.Mmio, DisplayArbitrationControl2) and DisplayIpcEnable) <> 0));
    StepDdiFunction:
      IntelWrite32(Gpu^.Mmio, TranscoderRegister(TranscoderDdiFunctionControl, Transcoder),
        Gen9TranscoderDdiFunction(DdiKindOf(Output), Output.Port, Pipe, Transcoder, Output.BitsPerPixel,
        Output.Lanes, (Mode.Flags and DrmModeFlagPhsync) <> 0, (Mode.Flags and DrmModeFlagPvsync) <> 0) or
        Gen9HdmiFunctionBits(Output));
    StepTranscoderOn:
      begin
        IntelModify32(Gpu^.Mmio, PipeRegister(TranscoderConfiguration, Transcoder), TranscoderEnable,
          TranscoderEnable);
        IntelRead32(Gpu^.Mmio, PipeRegister(TranscoderConfiguration, Transcoder));
      end;
    StepDdiBufferOn:
      begin
        Output.DdiBuffer := Gen9DdiBufferForHdmi(Output.Port, Output.LaneReversal);
        IntelWrite32(Gpu^.Mmio, PortRegister(DdiBufferControl, Output.Port), Output.DdiBuffer or DdiBufferEnable);
        WaitBufferActive(Gpu, Output.Port);
      end;
    StepBacklightOn:
      EnableIntelGen9Backlight(Gpu, Pipe);
    StepPanelBacklightOn:
      IntelPanelBacklightOn(Gpu);
  else
    { The vblanks are the KMS core's; the planes the mode set's. }
  end;
end;

procedure RunDisableStep(Gpu: PIntelGpu; var Output: TIntelGen9Output; Pipe: LongInt; Step: TGen9DdiStep);
var
  Transcoder: LongInt;
  Scaler: LongInt;
begin
  Transcoder := Output.Transcoder;
  case Step of
    StepPlanesOff:
      begin
        if Gpu^.Pipes[Pipe].PlaneOn then
          HidePrimaryPlane(Gpu, Pipe);
        if Gpu^.Pipes[Pipe].CursorOn then
          HideCursorPlane(Gpu, Pipe);
      end;
    StepSinkScramblingOff:
      SetGen9SinkScrambling(Gpu, Output, False, False);
    StepInfoframesOff:
      SetGen9Infoframes(Gpu, Output, False);
    StepPanelBacklightOff:
      IntelPanelBacklightOff(Gpu);
    StepBacklightOff:
      DisableIntelGen9Backlight(Gpu);
    StepTranscoderOff:
      begin
        IntelModify32(Gpu^.Mmio, PipeRegister(TranscoderConfiguration, Transcoder), TranscoderEnable, 0);
        IntelSleepFor(Gpu^.Mmio, PipeRegister(TranscoderConfiguration, Transcoder), TranscoderStateEnabled, 0,
          TranscoderOffWaitMilliseconds);
      end;
    StepDdiFunctionOff:
      IntelModify32(Gpu^.Mmio, TranscoderRegister(TranscoderDdiFunctionControl, Transcoder),
        DdiFunctionEnable or DdiFunctionPortSync or DdiFunctionPortAndMode, 0);
    StepScalersOff:
      { skl_detach_scaler on each of the pipe's scalers. }
      for Scaler := 0 to 1 do
        if (Pipe < 2) or (Scaler = 0) then
        begin
          IntelWrite32(Gpu^.Mmio, PipeScalerControl(Pipe, Scaler), 0);
          IntelWrite32(Gpu^.Mmio, PipeScalerControl(Pipe, Scaler) - $10, 0);
          IntelWrite32(Gpu^.Mmio, PipeScalerWindowSize(Pipe, Scaler), 0);
        end;
    StepSinkPowerOff:
      SetSinkPower(Gpu, Output, DpcdSetPowerD3);
    StepTranscoderClockOff:
      IntelWrite32(Gpu^.Mmio, TranscoderClockSelectBase + LongWord(Transcoder) * 4, 0);
    StepDdiBufferOff:
      DisableBuffer(Gpu, Output);
    StepPanelVddOn:
      IntelPanelVddOn(Gpu);
    StepPanelPowerOff:
      IntelPanelPowerOff(Gpu);
    StepPortPllOff:
      begin
        DisableBroxtonPortPll(Gpu, Output.Port);
        Output.PortClock := 0;
      end;
  else
  end;
end;

procedure DisableGen9Output(Gpu: PIntelGpu; Index: LongInt);
var
  Output: ^TIntelGen9Output;
  Steps: TGen9DdiSteps;
  Step: LongInt;
  Pipe: LongInt;
begin
  Output := @Gpu^.Gen9.Outputs[Index];
  Pipe := Output^.Pipe;
  if Pipe < 0 then
    Exit;
  Gen9DisableSteps(DdiKindOf(Output^), Steps);
  for Step := 0 to Steps.Count - 1 do
    RunDisableStep(Gpu, Output^, Pipe, Steps.Steps[Step]);
  Output^.Pipe := -1;
  Output^.FirmwareLit := False;
  Gpu^.Gen9.PipeOutput[Pipe] := -1;
  Gpu^.Pipes[Pipe].Readout.Lit := False;
  { The crtc's power domains given back after it went dark. }
  ReleaseGen9PipePower(Gpu, Pipe);
end;

function EnableGen9Output(Gpu: PIntelGpu; Index, Pipe: LongInt; const Mode: TDrmModeModeinfo): PChar;
var
  Output: ^TIntelGen9Output;
  Steps: TGen9DdiSteps;
  Step: LongInt;
begin
  Result := nil;
  Output := @Gpu^.Gen9.Outputs[Index];
  if Output^.Kind = Gen9OutputEdp then
    Output^.Transcoder := IntelTranscoderEdp
  else
    Output^.Transcoder := Pipe;
  Output^.Pipe := Pipe;
  Output^.Mode := Mode;
  if not PlanGen9Hdmi(Gpu, Output^, Mode) then
  begin
    Output^.Pipe := -1;
    Exit('the AVI infoframe');
  end;
  Gpu^.Gen9.PipeOutput[Pipe] := Index;
  { intel_modeset_get_crtc_power_domains before the crtc is enabled: the
    pipe, transcoder, lanes, DDI IO and (DP) the main link's AUX. }
  HoldGen9PipePower(Gpu, Pipe, Gen9PipePowerDomains(Pipe, Output^.Transcoder, Output^.Port,
    Output^.Kind <> Gen9OutputHdmi, False, False));
  Gen9EnableSteps(DdiKindOf(Output^), Steps);
  for Step := 0 to Steps.Count - 1 do
    if not RunEnableStep(Gpu, Output^, Pipe, Mode, Steps.Steps[Step]) then
    begin
      Result := Gen9DdiStepName(Steps.Steps[Step]);
      DisableGen9Output(Gpu, Index);
      Exit;
    end;
end;

end.
