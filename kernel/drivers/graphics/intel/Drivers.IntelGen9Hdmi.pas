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

  The sequences follow Linux's drivers/gpu/drm/i915/display/intel_hdmi.c
  (hsw_set_infoframes, hsw_write_infoframe, intel_hdmi_set_gcp_infoframe,
  intel_hdmi_handle_sink_scrambling, intel_hdmi_poll_for_scrambling_enable)
  and drivers/gpu/drm/display/drm_scdc_helper.c (drm_scdc_set_scrambling,
  drm_scdc_set_high_tmds_clock_ratio, drm_scdc_get_scrambling_status):

  Copyright 2006 Dave Airlie <airlied@linux.ie>
  Copyright (c) 2006-2009 Intel Corporation
  Copyright (c) 2015 NVIDIA Corporation. All rights reserved.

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
  A Gen9 LP HDMI pipe's infoframes and the sink's SCDC scrambling
  (docs/architecture/intel-graphics-gen9.md, "HDMI infoframes" and "HDMI
  2.0 scrambling"). Drivers.IntelHdmiPlan decides what is sent; this
  writes it. Passive level, the Gen9 lock held (SCDC is I2C over GMBUS
  with waits); nothing here logs.
}
unit Drivers.IntelGen9Hdmi;

{$mode objfpc}

interface

uses
  Abi.Graphics,
  Drivers.IntelGpuState,
  Drivers.IntelGen9State;

{ intel_hdmi_compute_config's HDMI parts for an HDMI output about to be
  lit with Mode at 8 bits per colour (the plan cleared for another
  kind); False when the AVI frame cannot carry the mode. }
function PlanGen9Hdmi(Gpu: PIntelGpu; var Output: TIntelGen9Output; const Mode: TDrmModeModeinfo): Boolean;
{ TRANS_DDI_HDMI_SCRAMBLING and TRANS_DDI_HIGH_TMDS_CHAR_RATE for the
  transcoder's DDI function. }
function Gen9HdmiFunctionBits(const Output: TIntelGen9Output): LongWord;

{ hsw_set_infoframes: every DIP off, then (Enable) GCP, AVI, SPD and the
  vendor frame as the output's plan has them. }
procedure SetGen9Infoframes(Gpu: PIntelGpu; const Output: TIntelGen9Output; Enable: Boolean);
{ intel_hdmi_handle_sink_scrambling: the TMDS bit clock ratio, then
  scrambling, in the sink's SCDC; True when the sink has no scrambling
  or took both. }
function SetGen9SinkScrambling(Gpu: PIntelGpu; const Output: TIntelGen9Output;
  HighTmdsClockRatio, Scrambling: Boolean): Boolean;
{ ilk_load_csc_matrix and skl_color_commit_arm for an RGB pipe without
  a CTM or LUTs: the limited range matrix and the CSC on, or the CSC
  off (Linux's csc_enable). }
procedure LoadGen9PipeCsc(Gpu: PIntelGpu; Pipe: LongInt; LimitedRange: Boolean);
{ intel_hdmi_poll_for_scrambling_enable: up to 200 ms for the sink to
  report scrambled data; False when it did not. }
function WaitGen9SinkScrambling(Gpu: PIntelGpu; const Output: TIntelGen9Output): Boolean;

implementation

uses
  Runtime.Memory,
  Kernel.Scheduler,
  Drivers.IntelMmio,
  Drivers.IntelGmbus,
  Drivers.IntelHdmiPlan;

function PlanGen9Hdmi(Gpu: PIntelGpu; var Output: TIntelGen9Output; const Mode: TDrmModeModeinfo): Boolean;
begin
  ZeroMemory(@Output.Hdmi, SizeOf(Output.Hdmi));
  Output.ScdcFailed := False;
  Output.ScramblingUnseen := False;
  if Output.Kind <> Gen9OutputHdmi then
    Exit(True);
  Result := PlanIntelHdmi(Mode, Output.Sink, 24, Mode.Clock,
    IntelHdmiSourceMaximumTmds(Gpu^.Facts.DisplayVersion, Output.HdmiMaximumClock), Output.Hdmi);
end;

function Gen9HdmiFunctionBits(const Output: TIntelGen9Output): LongWord;
begin
  Result := 0;
  if Output.Kind <> Gen9OutputHdmi then
    Exit;
  if Output.Hdmi.Scrambling then
    Result := Result or TranscoderDdiHdmiScrambling;
  if Output.Hdmi.HighTmdsClockRatio then
    Result := Result or TranscoderDdiHighTmdsCharRate;
end;

procedure LoadGen9PipeCsc(Gpu: PIntelGpu; Pipe: LongInt; LimitedRange: Boolean);
var
  Base: LongWord;
  Index: LongInt;
begin
  if not LimitedRange then
  begin
    IntelWrite32(Gpu^.Mmio, SkylakeBottomColor + LongWord(Pipe) * $1000, 0);
    Exit;
  end;
  Base := LongWord(Pipe) * PipeCscRegistersApart;
  for Index := 0 to 2 do
    IntelWrite32(Gpu^.Mmio, PipeCscPreOffsetHigh + Base + LongWord(Index) * 4, 0);
  { RY/GY, BY, RU/GU, BU, RV/GV, BV: the diagonal only. }
  IntelWrite32(Gpu^.Mmio, PipeCscCoefficientRyGy + Base, PipeCscLimitedRangeCoefficient shl 16);
  IntelWrite32(Gpu^.Mmio, PipeCscCoefficientRyGy + Base + 4, 0);
  IntelWrite32(Gpu^.Mmio, PipeCscCoefficientRyGy + Base + 8, PipeCscLimitedRangeCoefficient);
  IntelWrite32(Gpu^.Mmio, PipeCscCoefficientRyGy + Base + 12, 0);
  IntelWrite32(Gpu^.Mmio, PipeCscCoefficientRyGy + Base + 16, 0);
  IntelWrite32(Gpu^.Mmio, PipeCscCoefficientRyGy + Base + 20, PipeCscLimitedRangeCoefficient shl 16);
  for Index := 0 to 2 do
    IntelWrite32(Gpu^.Mmio, PipeCscPostOffsetHigh + Base + LongWord(Index) * 4, PipeCscLimitedRangePostOffset);
  { ivb_csc_mode: the CSC after the gamma for the range. }
  IntelWrite32(Gpu^.Mmio, PipeCscMode + Base, 0);
  IntelWrite32(Gpu^.Mmio, SkylakeBottomColor + LongWord(Pipe) * $1000, SkylakeBottomColorCscEnable);
end;

procedure WriteFrame(Gpu: PIntelGpu; Transcoder: LongInt; constref Frame: TIntelDipFrame);
var
  Control: LongWord;
  Value: LongWord;
  Index: LongInt;
begin
  if Frame.Enable = 0 then
    Exit;
  { hsw_write_infoframe: its enable off, the data, the padding to the
    buffer's 32 bytes (for the ECC), its enable on. }
  Control := IntelDipRegister(HswVideoDipControl, Transcoder);
  Value := IntelRead32(Gpu^.Mmio, Control) and not Frame.Enable;
  IntelWrite32(Gpu^.Mmio, Control, Value);
  for Index := 0 to VideoDipDataBytes div 4 - 1 do
    IntelWrite32(Gpu^.Mmio, IntelDipRegister(Frame.DataRegister, Transcoder) + LongWord(Index) * 4,
      Frame.Dwords[Index]);
  IntelWrite32(Gpu^.Mmio, Control, Value or Frame.Enable);
  IntelRead32(Gpu^.Mmio, Control);
end;

procedure SetGen9Infoframes(Gpu: PIntelGpu; const Output: TIntelGen9Output; Enable: Boolean);
var
  Control: LongWord;
  Value: LongWord;
begin
  Control := IntelDipRegister(HswVideoDipControl, Output.Transcoder);
  Value := IntelRead32(Gpu^.Mmio, Control) and not VideoDipEveryEnable;
  if not Enable or not Output.Hdmi.HasInfoframe then
  begin
    IntelWrite32(Gpu^.Mmio, Control, Value);
    IntelRead32(Gpu^.Mmio, Control);
    Exit;
  end;
  { intel_hdmi_set_gcp_infoframe. }
  if Output.Hdmi.SendGcp then
  begin
    IntelWrite32(Gpu^.Mmio, IntelDipRegister(HswVideoDipGcp, Output.Transcoder), Output.Hdmi.Gcp);
    Value := Value or VideoDipEnableGcpHsw;
  end;
  IntelWrite32(Gpu^.Mmio, Control, Value);
  IntelRead32(Gpu^.Mmio, Control);
  WriteFrame(Gpu, Output.Transcoder, Output.Hdmi.Avi);
  WriteFrame(Gpu, Output.Transcoder, Output.Hdmi.Spd);
  WriteFrame(Gpu, Output.Transcoder, Output.Hdmi.Vendor);
end;

function ReadScdc(Gpu: PIntelGpu; const Output: TIntelGen9Output; Offset: Byte; out Value: Byte): Boolean;
begin
  Value := 0;
  Result := (Output.DdcPin <> 0) and ReadIntelI2cOverGmbus(Gpu, Output.DdcPin, ScdcAddress, Offset, @Value, 1);
end;

function WriteScdc(Gpu: PIntelGpu; const Output: TIntelGen9Output; Offset, Value: Byte): Boolean;
var
  Bytes: array[0..1] of Byte;
begin
  Bytes[0] := Offset;
  Bytes[1] := Value;
  Result := (Output.DdcPin <> 0) and WriteIntelI2cOverGmbus(Gpu, Output.DdcPin, ScdcAddress, @Bytes[0], 2);
end;

function SetGen9SinkScrambling(Gpu: PIntelGpu; const Output: TIntelGen9Output;
  HighTmdsClockRatio, Scrambling: Boolean): Boolean;
var
  Config: Byte;
begin
  if not Output.Sink.ScramblingSupported then
    Exit(True);
  { drm_scdc_set_high_tmds_clock_ratio, then 1-2 ms for the sink. }
  if not ReadScdc(Gpu, Output, ScdcTmdsConfig, Config) then
    Exit(False);
  Config := Config and not Byte(ScdcTmdsBitClockRatioBy40);
  if HighTmdsClockRatio then
    Config := Config or ScdcTmdsBitClockRatioBy40;
  if not WriteScdc(Gpu, Output, ScdcTmdsConfig, Config) then
    Exit(False);
  SleepMilliseconds(2);
  { drm_scdc_set_scrambling. }
  if not ReadScdc(Gpu, Output, ScdcTmdsConfig, Config) then
    Exit(False);
  Config := Config and not Byte(ScdcScramblingEnable);
  if Scrambling then
    Config := Config or ScdcScramblingEnable;
  Result := WriteScdc(Gpu, Output, ScdcTmdsConfig, Config);
end;

function WaitGen9SinkScrambling(Gpu: PIntelGpu; const Output: TIntelGen9Output): Boolean;
var
  Waited: LongInt;
  Status: Byte;
begin
  if not Output.Hdmi.Scrambling then
    Exit(True);
  for Waited := 0 to ScdcScramblingWaitMilliseconds do
  begin
    if ReadScdc(Gpu, Output, ScdcScramblerStatus, Status) and ((Status and ScdcScramblingStatus) <> 0) then
      Exit(True);
    SleepMilliseconds(1);
  end;
  Result := False;
end;

end.
