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

  The register values and the order of the steps follow Linux's
  drivers/gpu/drm/i915/display/intel_ddi.c (intel_ddi_init_dp_buf_reg,
  intel_ddi_transcoder_func_reg_val_get, intel_ddi_set_dp_msa,
  intel_ddi_enable_transcoder_clock, intel_ddi_prepare_link_retrain,
  intel_ddi_set_link_train, intel_ddi_set_idle_link_train,
  hsw_ddi_pre_enable_dp, intel_ddi_pre_enable_hdmi, intel_ddi_enable,
  intel_ddi_enable_dp, intel_ddi_enable_hdmi, intel_ddi_disable_dp,
  intel_ddi_post_disable_dp, intel_ddi_post_disable_hdmi,
  intel_ddi_post_disable_hdmi_or_sst, intel_ddi_buf_disable,
  intel_ddi_a_force_4_lanes), intel_display.c (hsw_crtc_enable,
  hsw_crtc_disable, hsw_configure_cpu_transcoder, hsw_set_transconf,
  bdw_set_pipe_misc), intel_dp_link_training.c and
  intel_display_regs.h:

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
  The DDI ports of Broxton and Gemini Lake, the pure part of their
  enable and disable (docs/architecture/intel-graphics-gen9.md, "Mode
  setting"): DDI_BUF_CTL, DP_TP_CTL, TRANS_DDI_FUNC_CTL, TRANS_CLK_SEL,
  TRANS_MSA_MISC, PIPE_MISC and TRANSCONF values, and the order of the
  steps a pipe is lit and darkened in, which Drivers.IntelGen9Ddi carries
  out one by one. Tested on the host.
}
unit Drivers.IntelGen9DdiValues;

{$mode objfpc}

interface

const
  DpTransportControlBase = $64040;
  DpTransportStatusBase = $64044;
  DdiRegistersApart = $100;
  DpTransportEnable = LongWord(1) shl 31;
  DpTransportModeMst = LongWord(1) shl 27;
  DpTransportEnhancedFraming = LongWord(1) shl 18;
  DpTransportTrainMask = LongWord(7) shl 8;
  DpTransportTrainPattern1 = LongWord(0) shl 8;
  DpTransportTrainPattern2 = LongWord(1) shl 8;
  DpTransportTrainIdle = LongWord(2) shl 8;
  DpTransportTrainNormal = LongWord(3) shl 8;
  DpTransportTrainPattern3 = LongWord(4) shl 8;
  DpTransportTrainPattern4 = LongWord(5) shl 8;
  DpTransportIdleDone = LongWord(1) shl 25;
  DdiBufferPortReversal = LongWord(1) shl 16;
  DdiBufferA4Lanes = LongWord(1) shl 4;
  DdiBufferPortWidthShift = 1;
  TranscoderClockSelectBase = $46140;
  TranscoderClockSelectShift = 29;
  TranscoderMsaMiscBase = $60410;
  MsaMiscSynchronousClock = 1;
  PipeMiscDitherEnable = LongWord(1) shl 4;

type
  TGen9DdiKind = (Gen9DdiDisplayPort, Gen9DdiEdp, Gen9DdiHdmi, Gen9DdiDvi);

  { The steps of lighting a pipe (hsw_crtc_enable with the DDI encoder's
    hooks) and of darkening it (hsw_crtc_disable). }
  TGen9DdiStep = (
    StepLaneOptimization, StepPortPll, StepPanelPowerOn, StepSignalLevels, StepSinkPowerOn,
    StepLinkTraining, StepTranscoderClock, StepInfoframes, StepMsa, StepPipeSource, StepPipeMisc, StepTranscoderTimings,
    StepTranscoderConfiguration, StepLineTime, StepDdiFunction, StepTranscoderOn,
    StepVblanksOn, StepSinkScrambling, StepDdiBufferOn, StepScramblingWait, StepPanelBacklightOn,
    StepBacklightOn, StepPlanes, StepSinkScramblingOff, StepInfoframesOff, StepBacklightOff, StepPanelBacklightOff, StepVblanksOff, StepTranscoderOff, StepDdiFunctionOff,
    StepScalersOff, StepSinkPowerOff, StepTranscoderClockOff, StepDdiBufferOff, StepPanelVddOn,
    StepPanelPowerOff, StepPortPllOff, StepPlanesOff);

  TGen9DdiSteps = record
    Count: LongInt;
    Steps: array[0..23] of TGen9DdiStep;
  end;

  { Link rates (kHz), lowest first. }
  TGen9DpRates = record
    Count: LongInt;
    Rates: array[0..7] of LongWord;
  end;

{ The DDI port width field (DDI_PORT_WIDTH: 1, 2, 4 lanes as 0, 1, 3). }
function DdiPortWidth(Lanes: LongWord): LongWord;
{ intel_ddi_init_dp_buf_reg (without the enable bit: link training sets
  it); port A takes all four lanes on Broxton and Gemini Lake. }
function Gen9DdiBufferForDp(Port: LongInt; Lanes: LongWord; LaneReversal: Boolean): LongWord;
{ intel_ddi_enable_hdmi's DDI_BUF_CTL (without the enable bit). }
function Gen9DdiBufferForHdmi(Port: LongInt; LaneReversal: Boolean): LongWord;
{ intel_ddi_prepare_link_retrain's DP_TP_CTL. }
function Gen9DpTransportStart(EnhancedFraming: Boolean): LongWord;
{ intel_ddi_set_link_train: DP_TP_CTL's pattern field for DPCD pattern
  Pattern (0 none: normal, 1-3, 7 TPS4). }
function Gen9DpTransportPattern(Pattern: LongWord): LongWord;
{ intel_ddi_transcoder_func_reg_val_get for SST and HDMI/DVI; Transcoder
  the eDP transcoder (0Fh) takes Pipe as its input. }
function Gen9TranscoderDdiFunction(Kind: TGen9DdiKind; Port, Pipe, Transcoder: LongInt; BitsPerPixel, Lanes: LongWord;
  PositiveHsync, PositiveVsync: Boolean): LongWord;
{ TRANS_CLK_SEL_PORT. }
function Gen9TranscoderClockSelect(Port: LongInt): LongWord;
{ intel_ddi_set_dp_msa (RGB, full range). }
function Gen9MsaMisc(BitsPerPixel: LongWord): LongWord;
{ bdw_set_pipe_misc: the bits per colour, dithering at 6 bpc. }
function Gen9PipeMisc(BitsPerPixel: LongWord): LongWord;
{ The steps, in order, of lighting a pipe of Kind and of darkening it. }
procedure Gen9EnableSteps(Kind: TGen9DdiKind; out Steps: TGen9DdiSteps);
procedure Gen9DisableSteps(Kind: TGen9DdiKind; out Steps: TGen9DdiSteps);
{ A step's name for the log and the tests. }
function Gen9DdiStepName(Step: TGen9DdiStep): PChar;
function Gen9DdiRegister(Base: LongWord; Port: LongInt): LongWord;
{ intel_dp_compute_link_config_wide at one bpp: the lowest common rate
  (Broxton's source rates against the sink's standard ones up to
  SinkMaximumRate, and the VBT's limit; 0: none), then the fewest lanes
  (1, 2, 4 up to SinkMaximumLanes) the mode fits. UseMaximum (an eDP
  panel before eDP 1.4: intel_dp->use_max_params) takes the highest rate
  and most lanes, or nothing. }
function ChooseGen9DpLink(SinkMaximumRate, SinkMaximumLanes, VbtMaximumRate, PixelClock, BitsPerPixel: LongWord;
  UseMaximum: Boolean; out LinkRate, Lanes: LongWord): Boolean;
{ The same over Common (Gen9CommonDpRates). }
function ChooseGen9DpLinkFrom(const Common: TGen9DpRates; SinkMaximumLanes, PixelClock, BitsPerPixel: LongWord;
  UseMaximum: Boolean; out LinkRate, Lanes: LongWord): Boolean;
{ intel_edp_set_sink_rates' table: DP_SUPPORTED_LINK_RATES (16 bytes, 8
  little-endian entries in 200 kHz units) as link rates, up to the first
  zero. }
procedure DecodeEdpSinkRates(Data: PByte; out Table: TGen9DpRates);
{ intel_dp_get_common_rates: bxt_rates within the sink's rates (its eDP
  1.4 table when it has one, else the standard rates up to
  SinkMaximumRate, or 1.62 GHz alone when that is none:
  intel_dp_set_default_sink_rates) and the VBT's limit (0: none). }
procedure Gen9CommonDpRates(SinkMaximumRate: LongWord; const SinkTable: TGen9DpRates; VbtMaximumRate: LongWord;
  out Common: TGen9DpRates);
{ intel_dp_get_link_train_fallback_values: the next common rate down at
  the same lanes, else half the lanes at the highest common rate. }
function NextGen9DpFallback(const Common: TGen9DpRates; var LinkRate, Lanes: LongWord): Boolean;
{ The pipe's bits per pixel for DP: 24, or (eDP: pass the VBT's eDP
  bpp, else 0) the VBT's below it (intel_dp_max_bpp), or 18 when the
  EDID says 6 bits per colour. }
function Gen9DpBitsPerPixel(VbtBitsPerPixel: LongWord; Edid: PByte): LongWord;

implementation

uses
  Drivers.IntelDisplayClocks;

const
  IntelTranscoderEdp = $F;
  { intel_dp_set_source_rates: bxt_rates. }
  BroxtonSourceRates: array[0..6] of LongWord = (162000, 216000, 243000, 270000, 324000, 432000, 540000);
  { intel_dp_set_dpcd_sink_rates: dp_rates (no UHBR before DP 2.0). }
  DpStandardSinkRates: array[0..3] of LongWord = (162000, 270000, 540000, 810000);
  StepNames: array[TGen9DdiStep] of PChar = (
    'lane optimization', 'port PLL', 'panel power on', 'signal levels', 'sink D0', 'link training',
    'transcoder clock', 'infoframes', 'MSA', 'pipe source', 'PIPE_MISC', 'transcoder timings', 'TRANSCONF',
    'line time', 'DDI function', 'transcoder on', 'vblanks on', 'sink scrambling', 'DDI buffer on',
    'scrambling wait', 'panel backlight on', 'backlight on', 'planes, DDB and watermarks',
    'sink scrambling off', 'infoframes off', 'backlight off', 'panel backlight off', 'vblanks off', 'transcoder off', 'DDI function off',
    'scalers off', 'sink D3', 'transcoder clock off', 'DDI buffer off', 'panel VDD on', 'panel power off',
    'port PLL off', 'planes off');

function DdiPortWidth(Lanes: LongWord): LongWord;
begin
  if Lanes = 4 then
    Result := 3
  else if Lanes = 0 then
    Result := 0
  else
    Result := Lanes - 1;
end;

function Gen9DdiBufferForDp(Port: LongInt; Lanes: LongWord; LaneReversal: Boolean): LongWord;
begin
  { DDI_BUF_TRANS_SELECT(0): Broxton's swing is in the PHY. }
  Result := DdiPortWidth(Lanes) shl DdiBufferPortWidthShift;
  if LaneReversal then
    Result := Result or DdiBufferPortReversal;
  if Port = 0 then
    Result := Result or DdiBufferA4Lanes;
end;

function Gen9DdiBufferForHdmi(Port: LongInt; LaneReversal: Boolean): LongWord;
begin
  Result := 0;
  if LaneReversal then
    Result := Result or DdiBufferPortReversal;
  if Port = 0 then
    Result := Result or DdiBufferA4Lanes;
end;

function Gen9DpTransportStart(EnhancedFraming: Boolean): LongWord;
begin
  Result := DpTransportEnable or DpTransportTrainPattern1;
  if EnhancedFraming then
    Result := Result or DpTransportEnhancedFraming;
end;

function Gen9DpTransportPattern(Pattern: LongWord): LongWord;
begin
  case Pattern of
    1: Result := DpTransportTrainPattern1;
    2: Result := DpTransportTrainPattern2;
    3: Result := DpTransportTrainPattern3;
    7: Result := DpTransportTrainPattern4;
  else
    Result := DpTransportTrainNormal;
  end;
end;

function BpcField(BitsPerPixel: LongWord): LongWord;
begin
  case BitsPerPixel of
    18: Result := 2;
    30: Result := 1;
    36: Result := 3;
  else
    Result := 0;
  end;
end;

function Gen9TranscoderDdiFunction(Kind: TGen9DdiKind; Port, Pipe, Transcoder: LongInt; BitsPerPixel, Lanes: LongWord;
  PositiveHsync, PositiveVsync: Boolean): LongWord;
begin
  Result := LongWord(1) shl 31 or (LongWord(Port) shl 28) or (BpcField(BitsPerPixel) shl 20);
  if PositiveVsync then
    Result := Result or (LongWord(1) shl 17);
  if PositiveHsync then
    Result := Result or (LongWord(1) shl 16);
  if Transcoder = IntelTranscoderEdp then
    case Pipe of
      1: Result := Result or (LongWord(5) shl 12);
      2: Result := Result or (LongWord(6) shl 12);
    else
      { TRANS_DDI_EDP_INPUT_A_ON: no panel fitter forced through. }
      Result := Result or (LongWord(0) shl 12);
    end;
  case Kind of
    Gen9DdiHdmi: Result := Result or (LongWord(0) shl 24);
    Gen9DdiDvi: Result := Result or (LongWord(1) shl 24);
  else
    Result := Result or (LongWord(2) shl 24) or (DdiPortWidth(Lanes) shl 1);
  end;
end;

function Gen9TranscoderClockSelect(Port: LongInt): LongWord;
begin
  Result := LongWord(Port + 1) shl TranscoderClockSelectShift;
end;

function Gen9MsaMisc(BitsPerPixel: LongWord): LongWord;
var
  Bpc: LongWord;
begin
  case BitsPerPixel of
    18: Bpc := 0;
    30: Bpc := 2;
    36: Bpc := 3;
  else
    Bpc := 1;
  end;
  Result := MsaMiscSynchronousClock or (Bpc shl 5);
end;

function Gen9PipeMisc(BitsPerPixel: LongWord): LongWord;
begin
  case BitsPerPixel of
    18: Result := (LongWord(2) shl 5) or PipeMiscDitherEnable;
    30: Result := LongWord(1) shl 5;
  else
    Result := 0;
  end;
end;

procedure Add(var Steps: TGen9DdiSteps; Step: TGen9DdiStep);
begin
  Steps.Steps[Steps.Count] := Step;
  Inc(Steps.Count);
end;

procedure Gen9EnableSteps(Kind: TGen9DdiKind; out Steps: TGen9DdiSteps);
var
  DisplayPort: Boolean;
begin
  Steps.Count := 0;
  DisplayPort := Kind in [Gen9DdiDisplayPort, Gen9DdiEdp];
  { intel_ddi_pre_pll_enable, then the port's PLL. }
  Add(Steps, StepLaneOptimization);
  Add(Steps, StepPortPll);
  { intel_ddi_pre_enable: hsw_ddi_pre_enable_dp or
    intel_ddi_pre_enable_hdmi (whose signal levels come with the buffer,
    in intel_ddi_enable_hdmi). }
  if DisplayPort then
  begin
    if Kind = Gen9DdiEdp then
      Add(Steps, StepPanelPowerOn);
    Add(Steps, StepSignalLevels);
    Add(Steps, StepSinkPowerOn);
    Add(Steps, StepLinkTraining);
  end;
  { intel_ddi_enable_transcoder_clock: the eDP transcoder's clock is port
    A's. }
  if Kind <> Gen9DdiEdp then
    Add(Steps, StepTranscoderClock);
  { intel_ddi_pre_enable_hdmi: hsw_set_infoframes (DVI: all off). }
  if not DisplayPort then
    Add(Steps, StepInfoframes);
  if DisplayPort then
    Add(Steps, StepMsa);
  { The pipe and transcoder (hsw_configure_cpu_transcoder with the M/N). }
  Add(Steps, StepPipeSource);
  Add(Steps, StepPipeMisc);
  Add(Steps, StepTranscoderTimings);
  Add(Steps, StepTranscoderConfiguration);
  Add(Steps, StepLineTime);
  { intel_ddi_enable. }
  Add(Steps, StepDdiFunction);
  Add(Steps, StepTranscoderOn);
  Add(Steps, StepVblanksOn);
  if DisplayPort then
  begin
    if Kind = Gen9DdiEdp then
    begin
      { intel_edp_backlight_on: the PWM, then the panel's enable. }
      Add(Steps, StepBacklightOn);
      Add(Steps, StepPanelBacklightOn);
    end;
  end
  else
  begin
    { intel_ddi_enable_hdmi: the sink's SCDC first, the buffer, then the
      wait for the sink to see scrambled data. }
    Add(Steps, StepSinkScrambling);
    Add(Steps, StepSignalLevels);
    Add(Steps, StepDdiBufferOn);
    Add(Steps, StepScramblingWait);
  end;
  { skl_commit_modeset_enables: the planes (their DDB shares and
    watermarks) after the pipe is lit. }
  Add(Steps, StepPlanes);
end;

procedure Gen9DisableSteps(Kind: TGen9DdiKind; out Steps: TGen9DdiSteps);
var
  DisplayPort: Boolean;
begin
  Steps.Count := 0;
  DisplayPort := Kind in [Gen9DdiDisplayPort, Gen9DdiEdp];
  { The planes off first (intel_crtc_disable_planes). }
  Add(Steps, StepPlanesOff);
  { intel_ddi_disable_hdmi: the sink's scrambling and ratio reset. }
  if not DisplayPort then
    Add(Steps, StepSinkScramblingOff);
  { intel_ddi_disable_dp: intel_edp_backlight_off (the panel's enable
    bit and its delay, then the PWM). }
  if Kind = Gen9DdiEdp then
  begin
    Add(Steps, StepPanelBacklightOff);
    Add(Steps, StepBacklightOff);
  end;
  { intel_ddi_post_disable_hdmi_or_sst. }
  Add(Steps, StepVblanksOff);
  Add(Steps, StepTranscoderOff);
  Add(Steps, StepDdiFunctionOff);
  Add(Steps, StepScalersOff);
  { intel_ddi_post_disable_dp / _hdmi. }
  if DisplayPort then
    Add(Steps, StepSinkPowerOff)
  else
    { intel_ddi_post_disable_hdmi: the infoframes off first. }
    Add(Steps, StepInfoframesOff);
  if Kind <> Gen9DdiEdp then
    Add(Steps, StepTranscoderClockOff);
  Add(Steps, StepDdiBufferOff);
  if Kind = Gen9DdiEdp then
  begin
    Add(Steps, StepPanelVddOn);
    Add(Steps, StepPanelPowerOff);
  end;
  Add(Steps, StepPortPllOff);
end;

function Gen9DdiStepName(Step: TGen9DdiStep): PChar;
begin
  Result := StepNames[Step];
end;

function Gen9DdiRegister(Base: LongWord; Port: LongInt): LongWord;
begin
  Result := Base + LongWord(Port) * DdiRegistersApart;
end;

function ChooseGen9DpLink(SinkMaximumRate, SinkMaximumLanes, VbtMaximumRate, PixelClock, BitsPerPixel: LongWord;
  UseMaximum: Boolean; out LinkRate, Lanes: LongWord): Boolean;
var
  NoTable: TGen9DpRates;
  Common: TGen9DpRates;
begin
  NoTable.Count := 0;
  Gen9CommonDpRates(SinkMaximumRate, NoTable, VbtMaximumRate, Common);
  Result := ChooseGen9DpLinkFrom(Common, SinkMaximumLanes, PixelClock, BitsPerPixel, UseMaximum, LinkRate, Lanes);
end;

procedure DecodeEdpSinkRates(Data: PByte; out Table: TGen9DpRates);
var
  Rate: LongWord;
begin
  Table.Count := 0;
  while Table.Count < Length(Table.Rates) do
  begin
    Rate := (LongWord(Data[Table.Count * 2]) or (LongWord(Data[Table.Count * 2 + 1]) shl 8)) * 200 div 10;
    if Rate = 0 then
      Break;
    Table.Rates[Table.Count] := Rate;
    Inc(Table.Count);
  end;
end;

function SinkHasRate(SinkMaximumRate: LongWord; const SinkTable: TGen9DpRates; Rate: LongWord): Boolean;
var
  Index: LongInt;
begin
  if SinkTable.Count > 0 then
  begin
    for Index := 0 to SinkTable.Count - 1 do
      if SinkTable.Rates[Index] = Rate then
        Exit(True);
    Exit(False);
  end;
  if SinkMaximumRate < DpStandardSinkRates[0] then
    SinkMaximumRate := DpStandardSinkRates[0];
  for Index := Low(DpStandardSinkRates) to High(DpStandardSinkRates) do
    if (DpStandardSinkRates[Index] = Rate) and (Rate <= SinkMaximumRate) then
      Exit(True);
  Result := False;
end;

procedure Gen9CommonDpRates(SinkMaximumRate: LongWord; const SinkTable: TGen9DpRates; VbtMaximumRate: LongWord;
  out Common: TGen9DpRates);
var
  Index: LongInt;
begin
  Common.Count := 0;
  for Index := Low(BroxtonSourceRates) to High(BroxtonSourceRates) do
    if SinkHasRate(SinkMaximumRate, SinkTable, BroxtonSourceRates[Index]) and
       ((VbtMaximumRate = 0) or (BroxtonSourceRates[Index] <= VbtMaximumRate)) then
    begin
      Common.Rates[Common.Count] := BroxtonSourceRates[Index];
      Inc(Common.Count);
    end;
end;

function ChooseGen9DpLinkFrom(const Common: TGen9DpRates; SinkMaximumLanes, PixelClock, BitsPerPixel: LongWord;
  UseMaximum: Boolean; out LinkRate, Lanes: LongWord): Boolean;
var
  Index: LongInt;
begin
  LinkRate := 0;
  Lanes := 0;
  if UseMaximum then
  begin
    if Common.Count > 0 then
      LinkRate := Common.Rates[Common.Count - 1];
    Lanes := 4;
    while (Lanes > 1) and (Lanes > SinkMaximumLanes) do
      Lanes := Lanes div 2;
    if (LinkRate <> 0) and (SinkMaximumLanes <> 0) and ModeFitsLink(BitsPerPixel, PixelClock, Lanes, LinkRate) then
      Exit(True);
    LinkRate := 0;
    Lanes := 0;
    Exit(False);
  end;
  for Index := 0 to Common.Count - 1 do
  begin
    Lanes := 1;
    while Lanes <= SinkMaximumLanes do
    begin
      if ModeFitsLink(BitsPerPixel, PixelClock, Lanes, Common.Rates[Index]) then
      begin
        LinkRate := Common.Rates[Index];
        Exit(True);
      end;
      Lanes := Lanes * 2;
    end;
  end;
  Lanes := 0;
  Result := False;
end;

function NextGen9DpFallback(const Common: TGen9DpRates; var LinkRate, Lanes: LongWord): Boolean;
var
  Index: LongInt;
begin
  for Index := Common.Count - 1 downto 0 do
    if Common.Rates[Index] < LinkRate then
    begin
      LinkRate := Common.Rates[Index];
      Exit(True);
    end;
  if (Lanes > 1) and (Common.Count > 0) then
  begin
    Lanes := Lanes div 2;
    LinkRate := Common.Rates[Common.Count - 1];
    Exit(True);
  end;
  Result := False;
end;

function Gen9DpBitsPerPixel(VbtBitsPerPixel: LongWord; Edid: PByte): LongWord;
begin
  Result := 24;
  if (VbtBitsPerPixel <> 0) and (VbtBitsPerPixel < Result) then
    Result := VbtBitsPerPixel;
  { EDID 1.4 digital input: bits per colour in byte 20's 6:4 (1: 6). }
  if (Edid <> nil) and (Edid[18] = 1) and (Edid[19] >= 4) and ((Edid[20] and $80) <> 0) and
     (((Edid[20] shr 4) and 7) = 1) then
    Result := 18;
end;

end.
