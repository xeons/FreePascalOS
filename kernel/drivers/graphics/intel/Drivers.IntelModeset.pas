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
}

{
  Modesetting behind intel.modeset=on (docs/architecture/intel-graphics.md, "Full
  modesetting"; off by default until it is proven on the hardware).

  At boot it probes what the full sequence will need and logs it: the
  display's reference clock and CDCLK, each DPLL's settings read back as
  a port clock (Drivers.IntelDisplayClocks), every DisplayPort and eDP
  output's DPCD capabilities and EDID over AUX (Drivers.IntelAux), every
  HDMI output's EDID over GMBUS (Drivers.IntelGmbus), the eDP panel's
  power sequencer.

  A KMS commit that changes the mode of a lit DisplayPort or eDP pipe is
  carried out when the new mode fits the link the firmware trained and
  the CDCLK it set: the primary plane and the transcoder off, the
  timings, pipe source and M/N written, the transcoder on again (the
  link, its PLL and the PHY untouched). What needs more - another link
  rate (PLL and PHY programming, then link training with
  Drivers.IntelDpTraining), a CDCLK change (pcode's voltage handshake),
  HDMI, enabling a port the firmware left dark, the Type-C PHYs - is
  refused with its reason logged.
}
unit Drivers.IntelModeset;

{$mode objfpc}

interface

uses
  Abi.Graphics,
  Drivers.IntelGpuState;

{ The boot's probe (logged). }
procedure ProbeIntelOutputs(Gpu: PIntelGpu);
{ Why Mode cannot be set on Pipe now; nil if it can. }
function CheckIntelModeChange(Gpu: PIntelGpu; Pipe: LongInt; const Mode: TDrmModeModeinfo): PChar;
{ Sets Mode on Pipe (checked); False (logged) if a step failed. }
function ApplyIntelModeChange(Gpu: PIntelGpu; Pipe: LongInt; const Mode: TDrmModeModeinfo): Boolean;
{ The CDCLK the display runs at, in kHz. }
function CurrentCdclk(Gpu: PIntelGpu): LongWord;
{ The VBT's AUX channel as a register index: A-C, then the Type-C ones
  (display 13 numbers them from DP_AUX_F, display 12 from DP_AUX_D). }
function AuxIndexOf(Gpu: PIntelGpu; VbtAux: Byte): LongInt;
{ The link the firmware trained on Pipe: its rate (kHz, as i915's
  port_clock) from the link M/N. }
function CurrentLinkRate(Gpu: PIntelGpu; Pipe, Transcoder: LongInt): LongWord;

implementation

uses
  Debug.Output,
  Drivers.Edid,
  Drivers.IntelMmio,
  Drivers.IntelVbt,
  Drivers.IntelDisplayRegisters,
  Drivers.IntelModeTimings,
  Drivers.IntelDisplayClocks,
  Drivers.IntelAux,
  Drivers.IntelGmbus;

const
  { DSSM: the display's reference clock (bits 31:29). }
  DisplayStrapState = $51004;
  CdclkControl = $46000;
  CdclkDecimalMask = $7FF;
  DpllConfiguration0: array[0..1] of LongWord = ($164284, $16428C);
  DpllConfiguration1: array[0..1] of LongWord = ($164288, $164290);
  DpllEnable: array[0..1] of LongWord = ($46010, $46014);
  DpllEnableBit = LongWord(1) shl 31;
  PanelPowerStatus = $C7200;
  PanelPowerControl = $C7204;
  PanelPowerOn = LongWord(1) shl 31;
  TranscoderOffWaitMicroseconds = 50000;
  BitsPerPixel = 24;
  DpcdCapabilityBytes = 16;

procedure LogLine(What: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWriteLine(What);
  DebugEndMessage;
end;

function ReferenceClock(Gpu: PIntelGpu): LongWord;
begin
  case (IntelRead32(Gpu^.Mmio, DisplayStrapState) shr 29) and 7 of
    0: Result := 24000;
    1: Result := 19200;
  else
    Result := 38400;
  end;
end;

function CurrentCdclk(Gpu: PIntelGpu): LongWord;
begin
  { The decimal field: (MHz - 1) in halves. }
  Result := ((IntelRead32(Gpu^.Mmio, CdclkControl) and CdclkDecimalMask) * 500) + 1000;
end;

{ The VBT's AUX channel as a register index: A-C, then the Type-C ones
  (display 13 numbers them from DP_AUX_F, display 12 from DP_AUX_D). }
function AuxIndexOf(Gpu: PIntelGpu; VbtAux: Byte): LongInt;
begin
  case VbtAux of
    $40: Result := 0;
    $10: Result := 1;
    $20: Result := 2;
    $30: Result := 3;
    $50: Result := 4;
    $60: Result := 5;
    $70: Result := 6;
    $80: Result := 7;
    $90: Result := 8;
  else
    Exit(-1);
  end;
  { adlp_aux_ch_map: DP_AUX_F-I are USBC1-4 (index 3-6). }
  if (Gpu^.Facts.DisplayVersion >= 13) and (VbtAux >= $60) then
    Result := Result - 2;
end;

procedure ProbeDisplayPort(Gpu: PIntelGpu; const Child: TIntelVbtChild);
var
  Aux: LongInt;
  Caps: array[0..DpcdCapabilityBytes - 1] of Byte;
  Edid: array[0..127] of Byte;
  Answered: Boolean;
  EdidRead: Boolean;
begin
  { The transfers come first: a message holds the log at HighLevel, and
    they may spin for milliseconds. }
  Aux := AuxIndexOf(Gpu, Child.AuxChannel);
  Answered := (Aux >= 0) and ReadIntelDpcd(Gpu, Aux, 0, @Caps[0], DpcdCapabilityBytes);
  EdidRead := Answered and ReadIntelEdidOverAux(Gpu, Aux, 0, @Edid[0]) and (Edid[0] = 0) and (Edid[1] = $FF);
  DebugBeginMessage;
  DebugWriteTag('intel');
  if Child.IsEdp then
    DebugWrite('eDP')
  else
    DebugWrite('DP');
  DebugWrite(' on port ');
  DebugWrite(PortName(Child.Port));
  DebugWrite(' (AUX index ');
  DebugWriteDecimal(Aux);
  DebugWrite('): ');
  if not Answered then
  begin
    DebugWriteLine('no DPCD answer (nothing connected, or its AUX power well is off)');
    DebugEndMessage;
    Exit;
  end;
  DebugWrite('DPCD ');
  DebugWriteDecimal(Caps[0] shr 4);
  DebugWrite('.');
  DebugWriteDecimal(Caps[0] and $F);
  DebugWrite(', max ');
  DebugWriteDecimal(LongWord(Caps[1]) * 270);
  DebugWrite(' Mbit/s x');
  DebugWriteDecimal(Caps[2] and $1F);
  if (Caps[2] and $40) <> 0 then
    DebugWrite(', TPS3');
  if (Caps[3] and $80) <> 0 then
    DebugWrite(', TPS4');
  if (Caps[2] and $80) <> 0 then
    DebugWrite(', enhanced framing');
  if EdidRead then
    DebugWrite(', EDID over AUX read')
  else
    DebugWrite(', no EDID over AUX');
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure ProbeHdmi(Gpu: PIntelGpu; const Child: TIntelVbtChild);
var
  Edid: array[0..127] of Byte;
  EdidRead: Boolean;
begin
  EdidRead := (Child.DdcPin <> 0) and ReadIntelEdidOverGmbus(Gpu, Child.DdcPin, 0, @Edid[0]) and
    (Edid[0] = 0) and (Edid[1] = $FF);
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite('HDMI on port ');
  DebugWrite(PortName(Child.Port));
  DebugWrite(' (GMBUS pin ');
  DebugWriteDecimal(Child.DdcPin);
  DebugWrite('): ');
  if EdidRead then
    DebugWriteLine('EDID read over GMBUS')
  else
    DebugWriteLine('no EDID (nothing connected)');
  DebugEndMessage;
end;

procedure ProbeIntelOutputs(Gpu: PIntelGpu);
var
  Reference: LongWord;
  Index: LongInt;
begin
  if not Gpu^.ModesetAllowed then
    Exit;
  Reference := ReferenceClock(Gpu);
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite('modeset probe: reference clock ');
  DebugWriteDecimal(Reference);
  DebugWrite(' kHz, CDCLK ');
  DebugWriteDecimal(CurrentCdclk(Gpu));
  DebugWrite(' kHz');
  for Index := 0 to 1 do
    if (IntelRead32(Gpu^.Mmio, DpllEnable[Index]) and DpllEnableBit) <> 0 then
    begin
      DebugWrite(', DPLL');
      DebugWriteDecimal(Index);
      DebugWrite(' ');
      DebugWriteDecimal(ComboPllPortClock(IntelRead32(Gpu^.Mmio, DpllConfiguration0[Index]),
        IntelRead32(Gpu^.Mmio, DpllConfiguration1[Index]), Reference));
      DebugWrite(' kHz (CFGCR0 0x');
      DebugWriteHex(IntelRead32(Gpu^.Mmio, DpllConfiguration0[Index]), 8);
      DebugWrite(' CFGCR1 0x');
      DebugWriteHex(IntelRead32(Gpu^.Mmio, DpllConfiguration1[Index]), 8);
      DebugWrite(')');
    end;
  DebugWrite(', panel power ');
  if (IntelRead32(Gpu^.Mmio, PanelPowerStatus) and PanelPowerOn) <> 0 then
    DebugWrite('on')
  else
    DebugWrite('off');
  DebugWrite(' (PP_CONTROL 0x');
  DebugWriteHex(IntelRead32(Gpu^.Mmio, PanelPowerControl), 8);
  DebugWriteLine(')');
  DebugEndMessage;
  for Index := 0 to Gpu^.Vbt.ChildCount - 1 do
    if Gpu^.Vbt.Children[Index].IsDisplayPort or Gpu^.Vbt.Children[Index].IsEdp then
      ProbeDisplayPort(Gpu, Gpu^.Vbt.Children[Index])
    else if Gpu^.Vbt.Children[Index].IsHdmi then
      ProbeHdmi(Gpu, Gpu^.Vbt.Children[Index]);
end;

{ The link the firmware trained: its rate from the link M/N (the pixel
  clock times N / M) and its lanes. }
function CurrentLinkRate(Gpu: PIntelGpu; Pipe, Transcoder: LongInt): LongWord;
var
  LinkM: LongWord;
  LinkN: LongWord;
begin
  LinkM := IntelRead32(Gpu^.Mmio, TranscoderRegister(TranscoderLinkM1, Transcoder)) and LinkMnValueMask;
  LinkN := IntelRead32(Gpu^.Mmio, TranscoderRegister(TranscoderLinkN1, Transcoder)) and LinkMnValueMask;
  if LinkM = 0 then
    Exit(0);
  Result := LongWord((QWord(Gpu^.Pipes[Pipe].Readout.Mode.Clock) * LinkN) div LinkM);
end;

function CheckIntelModeChange(Gpu: PIntelGpu; Pipe: LongInt; const Mode: TDrmModeModeinfo): PChar;
var
  Readout: ^TIntelPipeReadout;
  LinkRate: LongWord;
begin
  Result := nil;
  Readout := @Gpu^.Pipes[Pipe].Readout;
  if not Gpu^.ModesetAllowed then
    Exit('only the mode the firmware set can be shown (intel.modeset=on to try others)');
  if not Readout^.Lit then
    Exit('the pipe is dark: enabling a port is not written yet');
  if Readout^.DdiMode <> DdiModeDisplayPortSst then
    Exit('only DisplayPort and eDP modes can be changed yet (not HDMI)');
  if Readout^.Scaled then
    Exit('the pipe''s scaler is on');
  if (Mode.Clock = 0) or (Mode.Hdisplay = 0) or (Mode.Vdisplay = 0) then
    Exit('the mode has no clock or size');
  LinkRate := CurrentLinkRate(Gpu, Pipe, Pipe);
  if (LinkRate = 0) or not ModeFitsLink(BitsPerPixel, Mode.Clock, Readout^.LaneCount, LinkRate) then
    Exit('the mode needs another link rate (link training at a new rate is not written yet)');
  if MinimumCdclkForPixelRate(Mode.Clock) > CurrentCdclk(Gpu) then
    Exit('the mode needs a higher CDCLK (the CDCLK change is not written yet)');
end;

function ApplyIntelModeChange(Gpu: PIntelGpu; Pipe: LongInt; const Mode: TDrmModeModeinfo): Boolean;
var
  Readout: ^TIntelPipeReadout;
  Registers: TIntelTimingRegisters;
  Values: TLinkMN;
  LinkRate: LongWord;
  Function_: LongWord;
begin
  Result := False;
  if CheckIntelModeChange(Gpu, Pipe, Mode) <> nil then
    Exit;
  Readout := @Gpu^.Pipes[Pipe].Readout;
  LinkRate := CurrentLinkRate(Gpu, Pipe, Pipe);
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite('pipe ');
  DebugWrite(PipeLetter(Pipe));
  DebugWrite(': mode ');
  DebugWriteDecimal(Mode.Hdisplay);
  DebugWrite('x');
  DebugWriteDecimal(Mode.Vdisplay);
  DebugWrite(' at ');
  DebugWriteDecimal(Mode.Clock);
  DebugWrite(' kHz on the trained link (');
  DebugWriteDecimal(LinkRate);
  DebugWrite(' kHz x');
  DebugWriteDecimal(Readout^.LaneCount);
  DebugWriteLine(')');
  DebugEndMessage;
  { The plane and the transcoder off. }
  IntelWrite32(Gpu^.Mmio, PlaneRegister(PlaneControl, Pipe, 0), 0);
  IntelWrite32(Gpu^.Mmio, PlaneRegister(PlaneSurface, Pipe, 0), 0);
  IntelWrite32(Gpu^.Mmio, PipeRegister(TranscoderConfiguration, Pipe),
    IntelRead32(Gpu^.Mmio, PipeRegister(TranscoderConfiguration, Pipe)) and not TranscoderEnable);
  if not IntelSpinFor(Gpu^.Mmio, PipeRegister(TranscoderConfiguration, Pipe), TranscoderStateEnabled, 0,
     TranscoderOffWaitMicroseconds) then
  begin
    LogLine('the transcoder did not stop in 50 ms: the mode change is abandoned');
    Exit;
  end;
  { The new timings, pipe source, M/N and sync polarities. }
  ModeToTimingRegisters(Mode, Registers);
  IntelWrite32(Gpu^.Mmio, TranscoderRegister(TranscoderHtotal, Pipe), Registers.Htotal);
  IntelWrite32(Gpu^.Mmio, TranscoderRegister(TranscoderHblank, Pipe), Registers.Hblank);
  IntelWrite32(Gpu^.Mmio, TranscoderRegister(TranscoderHsync, Pipe), Registers.Hsync);
  IntelWrite32(Gpu^.Mmio, TranscoderRegister(TranscoderVtotal, Pipe), Registers.Vtotal);
  IntelWrite32(Gpu^.Mmio, TranscoderRegister(TranscoderVblank, Pipe), Registers.Vblank);
  IntelWrite32(Gpu^.Mmio, TranscoderRegister(TranscoderVsync, Pipe), Registers.Vsync);
  IntelWrite32(Gpu^.Mmio, TranscoderRegister(PipeSourceSize, Pipe), Registers.PipeSource);
  ComputeLinkMN(BitsPerPixel, Readout^.LaneCount, Mode.Clock, LinkRate, Values);
  IntelWrite32(Gpu^.Mmio, TranscoderRegister(TranscoderDataM1, Pipe),
    ((Values.TransferUnit - 1) shl TransferUnitShift) or Values.DataM);
  IntelWrite32(Gpu^.Mmio, TranscoderRegister(TranscoderDataN1, Pipe), Values.DataN);
  IntelWrite32(Gpu^.Mmio, TranscoderRegister(TranscoderLinkM1, Pipe), Values.LinkM);
  IntelWrite32(Gpu^.Mmio, TranscoderRegister(TranscoderLinkN1, Pipe), Values.LinkN);
  Function_ := IntelRead32(Gpu^.Mmio, TranscoderRegister(TranscoderDdiFunctionControl, Pipe)) and
    not LongWord(DdiFunctionPositiveVsync or DdiFunctionPositiveHsync);
  if (Mode.Flags and DrmModeFlagPhsync) <> 0 then
    Function_ := Function_ or DdiFunctionPositiveHsync;
  if (Mode.Flags and DrmModeFlagPvsync) <> 0 then
    Function_ := Function_ or DdiFunctionPositiveVsync;
  IntelWrite32(Gpu^.Mmio, TranscoderRegister(TranscoderDdiFunctionControl, Pipe), Function_);
  { On again; the plane comes back with the commit's framebuffer. }
  IntelWrite32(Gpu^.Mmio, PipeRegister(TranscoderConfiguration, Pipe),
    IntelRead32(Gpu^.Mmio, PipeRegister(TranscoderConfiguration, Pipe)) or TranscoderEnable);
  if not IntelSpinFor(Gpu^.Mmio, PipeRegister(TranscoderConfiguration, Pipe), TranscoderStateEnabled,
     TranscoderStateEnabled, TranscoderOffWaitMicroseconds) then
  begin
    LogLine('the transcoder did not start again in 50 ms');
    Exit;
  end;
  Readout^.Mode := Mode;
  Readout^.SourceWidth := Mode.Hdisplay;
  Readout^.SourceHeight := Mode.Vdisplay;
  Gpu^.Pipes[Pipe].PlaneOn := False;
  Gpu^.Pipes[Pipe].ShownFramebuffer := nil;
  Result := True;
end;

end.
