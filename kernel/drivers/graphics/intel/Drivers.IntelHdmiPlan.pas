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

  The decisions and register values follow Linux's
  drivers/gpu/drm/i915/display/intel_hdmi.c (intel_hdmi_compute_config,
  intel_hdmi_source_max_tmds_clock, hdmi_port_clock_limit,
  hdmi_port_clock_valid, source_supports_scrambling,
  intel_hdmi_limited_color_range, intel_hdmi_has_audio,
  gcp_default_phase_possible, intel_hdmi_compute_gcp_infoframe,
  intel_hdmi_compute_avi_infoframe, intel_hdmi_compute_spd_infoframe,
  intel_hdmi_compute_hdmi_infoframe, intel_write_infoframe,
  hsw_write_infoframe, hsw_infoframe_enable, hsw_dip_data_reg,
  hsw_set_infoframes) and intel_display_regs.h, and the SCDC registers
  include/drm/display/drm_scdc.h:

  Copyright 2006 Dave Airlie <airlied@linux.ie>
  Copyright (c) 2006-2009 Intel Corporation
  Copyright (c) 2015 NVIDIA Corporation (drm_scdc_helper.c). All rights reserved.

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
  FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER
  DEALINGS IN THE SOFTWARE.
}

{
  What an HDMI pipe sends (docs/architecture/intel-graphics-gen9.md, "HDMI
  infoframes" and "HDMI 2.0 scrambling"): HDMI or DVI signalling, the
  infoframes and their data island registers (the HSW+ VIDEO_DIP ones),
  the colour range, audio, and scrambling with the 1/40 TMDS bit clock
  ratio above 340 MHz. Pure: tested on the host.
}
unit Drivers.IntelHdmiPlan;

{$mode objfpc}

interface

uses
  Abi.Graphics,
  Drivers.EdidCta,
  Drivers.HdmiInfoframes;

const
  { HSW_TVIDEO_DIP_* (transcoder A; _MMIO_TRANS2 adds the transcoder's
    offset). }
  HswVideoDipControl = $60200;
  HswVideoDipGcp = $60210;
  HswVideoDipAviData = $60220;
  HswVideoDipVendorData = $60260;
  HswVideoDipSpdData = $602A0;
  VideoDipDataBytes = 32;
  VideoDipEnableDrmGlk = LongWord(1) shl 28;
  VideoDipEnableVscHsw = LongWord(1) shl 20;
  VideoDipEnableGcpHsw = LongWord(1) shl 16;
  VideoDipEnableAviHsw = LongWord(1) shl 12;
  VideoDipEnableVendorHsw = LongWord(1) shl 8;
  VideoDipEnableGmpHsw = LongWord(1) shl 4;
  VideoDipEnableSpdHsw = LongWord(1) shl 0;
  { ADL's adaptive sync bit, cleared with the rest. }
  VideoDipEnableAsAdl = LongWord(1) shl 23;
  VideoDipEveryEnable = VideoDipEnableDrmGlk or VideoDipEnableVscHsw or VideoDipEnableGcpHsw or
    VideoDipEnableAviHsw or VideoDipEnableVendorHsw or VideoDipEnableGmpHsw or VideoDipEnableSpdHsw or
    VideoDipEnableAsAdl;
  { The GCP register's bits. }
  GcpColorIndication = 1 shl 2;
  GcpDefaultPhaseEnable = 1 shl 1;
  { TRANS_DDI_FUNC_CTL's HDMI bits. }
  TranscoderDdiHdmiScrambling = 1 shl 0;
  TranscoderDdiHighTmdsCharRate = 1 shl 4;
  { SCDC (I2C address 54h). }
  ScdcAddress = $54;
  ScdcTmdsConfig = $20;
  ScdcTmdsBitClockRatioBy40 = 1 shl 1;
  ScdcScramblingEnable = 1 shl 0;
  ScdcScramblerStatus = $21;
  ScdcScramblingStatus = 1 shl 0;
  { 200 ms for the sink to see scrambling (intel_hdmi_poll_for_scrambling_enable). }
  ScdcScramblingWaitMilliseconds = 200;
  { The pipe CSC (intel_color_regs.h, pipe A; pipes 100h apart) and
    ilk_csc_matrix_limited_range: 219/256 on the diagonal, 16 added. }
  PipeCscCoefficientRyGy = $49010;
  PipeCscMode = $49028;
  PipeCscPreOffsetHigh = $49030;
  PipeCscPostOffsetHigh = $49040;
  PipeCscRegistersApart = $100;
  PipeCscLimitedRangeCoefficient = (235 - 16) shl (12 - 8);
  PipeCscLimitedRangePostOffset = 16 shl (12 - 8);
  { SKL_BOTTOM_COLOR (pipes 1000h apart) and the planes' pipe CSC bits
    (PLANE_CTL before Gemini Lake, PLANE_COLOR_CTL on it). }
  SkylakeBottomColor = $70034;
  SkylakeBottomColorCscEnable = LongWord(1) shl 30;
  PlaneControlPipeCscEnable = LongWord(1) shl 23;
  PlaneColorPipeCscEnable = LongWord(1) shl 23;

type
  TIntelDipFrame = record
    { The VIDEO_DIP enable bit (0: none sent). }
    Enable: LongWord;
    DataRegister: LongWord;
    DwordCount: LongInt;
    Dwords: array[0..VideoDipDataBytes div 4 - 1] of LongWord;
  end;

  TIntelHdmiPlan = record
    HasHdmiSink: Boolean;
    HasInfoframe: Boolean;
    HasAudio: Boolean;
    LimitedColorRange: Boolean;
    Scrambling: Boolean;
    HighTmdsClockRatio: Boolean;
    { Whether GCP is sent and its value. }
    SendGcp: Boolean;
    Gcp: LongWord;
    Avi, Spd, Vendor: TIntelDipFrame;
  end;

{ intel_hdmi_source_max_tmds_clock for display versions 8-12 (594 MHz
  from 10 on, 300 MHz before), under the VBT's limit when it gives one. }
function IntelHdmiSourceMaximumTmds(DisplayVersion: LongInt; VbtMaximum: LongWord): LongWord;
{ hdmi_port_clock_limit with the downstream limits. }
function IntelHdmiPortClockLimit(SourceMaximum: LongWord; constref Sink: TCtaSinkInfo; HasHdmiSink: Boolean): LongWord;
{ hdmi_port_clock_valid for Broxton (GeminiLake False) and Gemini Lake:
  nil when the port clock can be made, else why not. }
function IntelHdmiPortClockProblem(Clock, Limit: LongWord; GeminiLake: Boolean): PChar;
{ gcp_default_phase_possible. }
function IntelGcpDefaultPhasePossible(PipeBpp: LongWord; const Mode: TDrmModeModeinfo): Boolean;
{ intel_write_infoframe and hsw_write_infoframe's data: the packed frame
  with the hole at byte 3, as little-endian dwords zero-padded to the
  32-byte buffer. }
procedure IntelDipFrameOf(Enable, DataRegister: LongWord; constref Bytes: THdmiFrameBytes; Length: LongInt;
  out Frame: TIntelDipFrame);
{ intel_hdmi_compute_config's sink, range, audio, scrambling and
  infoframe parts for RGB output. False for a frame Linux refuses (a
  bad AVI aspect). }
function PlanIntelHdmi(const Mode: TDrmModeModeinfo; constref Sink: TCtaSinkInfo; PipeBpp, PortClock,
  SourceMaximum: LongWord; out Plan: TIntelHdmiPlan): Boolean;
{ The register of a transcoder's (A-C or eDP 0Fh) DIP block. }
function IntelDipRegister(Base: LongWord; Transcoder: LongInt): LongWord;

implementation

uses
  Runtime.Memory;

function IntelHdmiSourceMaximumTmds(DisplayVersion: LongInt; VbtMaximum: LongWord): LongWord;
begin
  if DisplayVersion >= 10 then
    Result := 594000
  else
    Result := 300000;
  if (VbtMaximum <> 0) and (VbtMaximum < Result) then
    Result := VbtMaximum;
end;

function IntelHdmiPortClockLimit(SourceMaximum: LongWord; constref Sink: TCtaSinkInfo; HasHdmiSink: Boolean): LongWord;
begin
  Result := SourceMaximum;
  if Sink.MaximumTmdsClock <> 0 then
  begin
    if Sink.MaximumTmdsClock < Result then
      Result := Sink.MaximumTmdsClock;
  end
  else if not HasHdmiSink and (Result > 165000) then
    Result := 165000;
end;

function IntelHdmiPortClockProblem(Clock, Limit: LongWord; GeminiLake: Boolean): PChar;
begin
  Result := nil;
  if Clock < 25000 then
    Exit('slower than TMDS goes');
  if Clock > Limit then
    Exit('faster than the port or the monitor goes');
  if GeminiLake and (Clock > 446666) and (Clock < 480000) then
    Exit('the port PLL cannot make 446-480 MHz');
  if (Clock > 223333) and (Clock < 240000) then
    Exit('the port PLL cannot make 223-240 MHz');
end;

function IntelGcpDefaultPhasePossible(PipeBpp: LongWord; const Mode: TDrmModeModeinfo): Boolean;
var
  Group: LongWord;
begin
  case PipeBpp of
    30: Group := 4;
    36: Group := 2;
    48: Group := 1;
  else
    Exit(False);
  end;
  { The blanking starts where the active area ends and ends at the
    total (crtc_hblank_start/end without borders). }
  Result := (Mode.Hdisplay mod Group = 0) and (Mode.Htotal mod Group = 0) and
    (Mode.HsyncStart mod Group = 0) and (Mode.HsyncEnd mod Group = 0) and
    (((Mode.Flags and DrmModeFlagInterlace) = 0) or ((Mode.Htotal div 2) mod Group = 0));
end;

procedure IntelDipFrameOf(Enable, DataRegister: LongWord; constref Bytes: THdmiFrameBytes; Length: LongInt;
  out Frame: TIntelDipFrame);
var
  Buffer: array[0..VideoDipDataBytes - 1] of Byte;
  Index: LongInt;
begin
  ZeroMemory(@Buffer, SizeOf(Buffer));
  { The header bytes, the hole, then the checksum and the payload. }
  Buffer[0] := Bytes[0];
  Buffer[1] := Bytes[1];
  Buffer[2] := Bytes[2];
  Buffer[3] := 0;
  for Index := 3 to Length - 1 do
    if Index + 1 < VideoDipDataBytes then
      Buffer[Index + 1] := Bytes[Index];
  Frame.Enable := Enable;
  Frame.DataRegister := DataRegister;
  Frame.DwordCount := VideoDipDataBytes div 4;
  for Index := 0 to Frame.DwordCount - 1 do
    Frame.Dwords[Index] := Buffer[Index * 4] or (LongWord(Buffer[Index * 4 + 1]) shl 8) or
      (LongWord(Buffer[Index * 4 + 2]) shl 16) or (LongWord(Buffer[Index * 4 + 3]) shl 24);
end;

function PlanIntelHdmi(const Mode: TDrmModeModeinfo; constref Sink: TCtaSinkInfo; PipeBpp, PortClock,
  SourceMaximum: LongWord; out Plan: TIntelHdmiPlan): Boolean;
var
  Avi: THdmiAviInfoframe;
  Vendor: THdmiVendorInfoframe;
  Bytes: THdmiFrameBytes;
  Length: LongInt;
begin
  ZeroMemory(@Plan, SizeOf(Plan));
  Result := True;
  { intel_has_hdmi_sink (no clones here, force_audio automatic). }
  Plan.HasHdmiSink := Sink.IsHdmi;
  Plan.HasInfoframe := Plan.HasHdmiSink;
  Plan.HasAudio := Plan.HasHdmiSink and Sink.HasAudio;
  { intel_hdmi_limited_color_range (Broadcast RGB automatic). }
  Plan.LimitedColorRange := Plan.HasHdmiSink and (HdmiDefaultRgbQuantization(Mode) = HdmiQuantizationLimited);
  { source_supports_scrambling: a source maximum above 340 MHz. }
  if Sink.ScramblingSupported and (SourceMaximum > 340000) then
  begin
    if Sink.ScramblingLowRates then
      Plan.Scrambling := True;
    if PortClock > 340000 then
    begin
      Plan.Scrambling := True;
      Plan.HighTmdsClockRatio := True;
    end;
  end;
  if not Plan.HasInfoframe then
    Exit;
  { intel_hdmi_compute_gcp_infoframe. }
  Plan.SendGcp := True;
  if PipeBpp > 24 then
    Plan.Gcp := Plan.Gcp or GcpColorIndication;
  if IntelGcpDefaultPhasePossible(PipeBpp, Mode) then
    Plan.Gcp := Plan.Gcp or GcpDefaultPhaseEnable;
  if not BuildHdmiAviInfoframe(Mode, Sink, Plan.LimitedColorRange, Avi) then
    Exit(False);
  Length := PackHdmiAviInfoframe(Avi, Bytes);
  IntelDipFrameOf(VideoDipEnableAviHsw, HswVideoDipAviData, Bytes, Length, Plan.Avi);
  Length := PackHdmiSpdInfoframe('Intel', 'Integrated gfx', HdmiSpdSourcePc, Bytes);
  IntelDipFrameOf(VideoDipEnableSpdHsw, HswVideoDipSpdData, Bytes, Length, Plan.Spd);
  if Sink.HasHdmiInfoframe and BuildHdmiVendorInfoframe(Mode, Sink, Vendor) then
  begin
    Length := PackHdmiVendorInfoframe(Vendor, Bytes);
    IntelDipFrameOf(VideoDipEnableVendorHsw, HswVideoDipVendorData, Bytes, Length, Plan.Vendor);
  end;
end;

function IntelDipRegister(Base: LongWord; Transcoder: LongInt): LongWord;
begin
  Result := Base + LongWord(Transcoder) * $1000;
end;

end.
