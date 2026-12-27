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
  What the Raspberry Pi 5's display driver writes to the hardware, kept
  apart from the hardware so the host test (tools/Vc4Test) can run it
  against the writes of Linux's own functions: each routine here is one
  of Linux 7.3.7's vc4 functions, in its order, for the BCM2712 (vc4
  generation 6, the C or D stepping of the HVS):

    ProgramHdmiPhy        vc6_hdmi_phy_init
    ResetHdmiPhy          vc6_hdmi_phy_disable
    ProgramHdmiTimings    vc5_hdmi_set_timings
    ProgramHdmiRgbCsc     vc5_hdmi_csc_setup for RGB 4:4:4
    ResetPixelValve       vc4_crtc_pixelvalve_reset
    ProgramPixelValve     vc4_crtc_config_pv for an HDMI encoder
    InitializeHvs         vc6_hvs_hw_init and vc4_hvs_cob_init
    StartHvsChannel       vc6_hvs_init_channel
    StopHvsChannel        __vc6_hvs_stop_channel
    UploadHvsKernel       vc4_hvs_upload_linear_kernel

  The registers are reached through a TRegisterAccess: the driver's
  reads and writes the memory-mapped blocks, the test's a register file.
  HDMI registers are Drivers.Vc4Registers's HdmiRegister numbers; the
  others byte offsets in their block (the display list's: in the HVS's
  list memory, from its start).
}
unit Drivers.Vc4Program;

{$mode objfpc}

interface

uses
  Abi.Graphics;

const
  { DRM_MODE_FLAG_DBLCLK (not in the ABI's list: no mode programs see
    has it unless the driver made it). }
  ModeFlagDoubleClock = LongWord(1) shl 12;
  { The FIFO of the BCM2712's pixel valves (vc4_crtc.c's
    bcm2712_pv0_data and pv1_data). }
  PixelValveFifoBytes = 64;
  { VC4_LINEAR_PHASE_KERNEL_DWORDS and VC4_KERNEL_DWORDS. }
  HvsKernelWords = 11;
  { vc4_hvs_cob_init's lines for generation 6. }
  HvsCobLineWidth = 3840;
  HvsCobLines = 4;

type
  TRegisterRead = function(Context: Pointer; Register: LongWord): LongWord;
  TRegisterWrite = procedure(Context: Pointer; Register, Value: LongWord);
  TRegisterAccess = record
    Context: Pointer;
    Read: TRegisterRead;
    Write: TRegisterWrite;
  end;

  { A mode as drm_mode_set_crtcinfo(CRTC_INTERLACE_HALVE_V) leaves its
    crtc_ values (drm_mode_convert_umode does it for every mode a
    program sets). }
  TVc4Timings = record
    ClockKilohertz: LongWord;
    Hdisplay: LongWord;
    HsyncStart: LongWord;
    HsyncEnd: LongWord;
    Htotal: LongWord;
    Vdisplay: LongWord;
    VsyncStart: LongWord;
    VsyncEnd: LongWord;
    Vtotal: LongWord;
    CrtcVdisplay: LongWord;
    CrtcVsyncStart: LongWord;
    CrtcVsyncEnd: LongWord;
    CrtcVtotal: LongWord;
    Flags: LongWord;
  end;

  TPhyRange = record
    MinimumHertz: QWord;
    MaximumHertz: QWord;
    Lanes: array[0..3] of LongWord;
  end;

  { hvs_formats's entry for a format the planes take: HVS_PIXEL_FORMAT_*,
    pixel_order_hvs5, and drm_fourcc.c's bytes per pixel and alpha. }
  TVc4Format = record
    Drm: LongWord;
    Hvs: LongWord;
    Order: LongWord;
    BytesPerPixel: LongWord;
    HasAlpha: Boolean;
  end;

{$i Drivers.Vc4Tables.inc}

procedure TimingsOfMode(const Mode: TDrmModeModeinfo; out Timings: TVc4Timings);
{ vc6_phy_get_vco_freq: the VCO's rate for a TMDS rate and its divider. }
function PhyVcoHertz(TmdsHertz: QWord; out Divider: LongWord): QWord;
{ phy_get_rm_offset: the rate manager's 9.22 offset for the VCO. }
function PhyRateManagerOffset(VcoHertz: QWord): LongWord;
{ vc6_phy_get_settings: the range a TMDS rate is in (the last above
  them all). }
function PhyRangeOf(TmdsHertz: QWord): LongInt;

procedure ProgramHdmiPhy(const Hdmi: TRegisterAccess; TmdsHertz: QWord);
procedure ResetHdmiPhy(const Hdmi: TRegisterAccess);
procedure ProgramHdmiTimings(const Hdmi: TRegisterAccess; const Timings: TVc4Timings; BitsPerComponent: LongWord);
procedure ProgramHdmiRgbCsc(const Hdmi: TRegisterAccess; LimitedRange: Boolean);
procedure ResetPixelValve(const PixelValve: TRegisterAccess);
procedure ProgramPixelValve(const PixelValve: TRegisterAccess; const Timings: TVc4Timings);
{ vc4_crtc_get_fifo_full_level_bits for the 24-bit format. }
function PixelValveFifoLevelBits: LongWord;
procedure InitializeHvs(const Hvs: TRegisterAccess; SteppingD: Boolean);
procedure StartHvsChannel(const Hvs: TRegisterAccess; SteppingD: Boolean; Channel: LongWord;
  const Timings: TVc4Timings; OneShot: Boolean);
{ False if the channel did not say it stopped (Linux warns). }
function StopHvsChannel(const Hvs: TRegisterAccess; SteppingD: Boolean; Channel: LongWord): Boolean;
{ The kernel's words at word Start of the list memory (Linux's
  dlist_mm gives it the first room after the bootloader's list). }
procedure UploadHvsKernel(const List: TRegisterAccess; Start: LongWord);

implementation

uses
  Drivers.Vc4Registers;

{ VC4_SET_FIELD: the value shifted into the field, what does not fit cut
  off (Linux warns and FIELD_PREP masks). }
function SetField(Value: QWord; Mask: LongWord): LongWord;
var
  Shift: LongWord;
begin
  Shift := 0;
  while (Shift < 31) and (((Mask shr Shift) and 1) = 0) do
    Inc(Shift);
  Result := LongWord((Value shl Shift) and Mask);
end;

procedure WriteRegister(const Access: TRegisterAccess; Register, Value: LongWord); inline;
begin
  Access.Write(Access.Context, Register, Value);
end;

function ReadRegister(const Access: TRegisterAccess; Register: LongWord): LongWord; inline;
begin
  Result := Access.Read(Access.Context, Register);
end;

procedure TimingsOfMode(const Mode: TDrmModeModeinfo; out Timings: TVc4Timings);
begin
  Timings.ClockKilohertz := Mode.Clock;
  Timings.Hdisplay := Mode.Hdisplay;
  Timings.HsyncStart := Mode.HsyncStart;
  Timings.HsyncEnd := Mode.HsyncEnd;
  Timings.Htotal := Mode.Htotal;
  Timings.Vdisplay := Mode.Vdisplay;
  Timings.VsyncStart := Mode.VsyncStart;
  Timings.VsyncEnd := Mode.VsyncEnd;
  Timings.Vtotal := Mode.Vtotal;
  Timings.Flags := Mode.Flags;
  Timings.CrtcVdisplay := Mode.Vdisplay;
  Timings.CrtcVsyncStart := Mode.VsyncStart;
  Timings.CrtcVsyncEnd := Mode.VsyncEnd;
  Timings.CrtcVtotal := Mode.Vtotal;
  if (Mode.Flags and DrmModeFlagInterlace) <> 0 then
  begin
    Timings.CrtcVdisplay := Timings.CrtcVdisplay div 2;
    Timings.CrtcVsyncStart := Timings.CrtcVsyncStart div 2;
    Timings.CrtcVsyncEnd := Timings.CrtcVsyncEnd div 2;
    Timings.CrtcVtotal := Timings.CrtcVtotal div 2;
  end;
  { Double scan is refused by the atomic check (vc4_crtc_atomic_check),
    and vscan above 1 too, so neither is applied here. }
end;

{ --- The PHY ------------------------------------------------------------- }

function PhyVcoHertz(TmdsHertz: QWord; out Divider: LongWord): QWord;
var
  Minimum: LongWord;
  Maximum: LongWord;
begin
  Divider := 0;
  Result := 0;
  if TmdsHertz = 0 then
    Exit;
  while TmdsHertz * Divider * 10 < PhyVcoMinimumHertz do
    Inc(Divider);
  Minimum := Divider;
  while TmdsHertz * (Divider + 1) * 10 < PhyVcoMaximumHertz do
    Inc(Divider);
  Maximum := Divider;
  Divider := Minimum + (Maximum - Minimum) div 2;
  Result := TmdsHertz * Divider * 10;
end;

function PhyRateManagerOffset(VcoHertz: QWord): LongWord;
var
  Offset: QWord;
begin
  Offset := (VcoHertz * 2) shl 22;
  Offset := Offset div PhyOscillatorHertz;
  Result := LongWord(Offset shr 2);
end;

function PhyRangeOf(TmdsHertz: QWord): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to PhyRangeCount - 1 do
    if (TmdsHertz >= PhyRanges[Index].MinimumHertz) and (TmdsHertz <= PhyRanges[Index].MaximumHertz) then
      Exit(Index);
  Result := PhyRangeCount - 1;
end;

procedure ResetHdmiPhy(const Hdmi: TRegisterAccess);
begin
  WriteRegister(Hdmi, HdmiPhyResetControl, 0);
  WriteRegister(Hdmi, HdmiPhyPowerupControl, 0);
end;

const
  PllMiscWords: array[0..PhyPllMiscCount - 1] of LongWord = ($810C6000, $00B8C451, $46402E31, $00B8C005,
    $42410261, $CC021001, $C8301C80, $B0804444, $F80F8000);

procedure ProgramHdmiPhy(const Hdmi: TRegisterAccess; TmdsHertz: QWord);
var
  VcoHertz: QWord;
  Divider: LongWord;
  Index: LongWord;
  Range: LongInt;
  WordSelect: LongWord;
begin
  VcoHertz := PhyVcoHertz(TmdsHertz, Divider);
  ResetHdmiPhy(Hdmi);
  for Index := 0 to PhyPllMiscCount - 1 do
    WriteRegister(Hdmi, HdmiPhyPllMisc0 + Index * 4, PllMiscWords[Index]);
  WriteRegister(Hdmi, HdmiPhyPllReferenceClock, PhyReferenceClockCmos or SetField(54, PhyReferenceFrequencyMask));
  WriteRegister(Hdmi, HdmiPhyResetControl, $7F);
  WriteRegister(Hdmi, HdmiRateManagerOffset,
    RateManagerOffsetOnly or SetField(PhyRateManagerOffset(VcoHertz), RateManagerOffsetMask));
  WriteRegister(Hdmi, HdmiPhyPllVcoClockDivider, PhyVcoDividerEnable or SetField(Divider, PhyVcoDividerMask));
  WriteRegister(Hdmi, HdmiPhyPllConfig, SetField(0, PhyPllConfigPdivMask));
  WriteRegister(Hdmi, HdmiPhyPllPostDivider,
    SetField(2, PhyPostDividerClock0SelectMask) or SetField(1, PhyPostDividerKdivMask));
  { The BCM2712's lanes are not swapped (phy_lane_mapping 0, 1, 2, CK). }
  Range := PhyRangeOf(TmdsHertz);
  WriteRegister(Hdmi, HdmiPhyControl0, PhyRanges[Range].Lanes[0]);
  WriteRegister(Hdmi, HdmiPhyControl1, PhyRanges[Range].Lanes[1]);
  WriteRegister(Hdmi, HdmiPhyControl2, PhyRanges[Range].Lanes[2]);
  WriteRegister(Hdmi, HdmiPhyControlClock, PhyRanges[Range].Lanes[3]);
  WordSelect := 0;
  if TmdsHertz >= 340000000 then
    WordSelect := 3;
  WriteRegister(Hdmi, HdmiPhyTmdsClockWordSelect, WordSelect);
  WriteRegister(Hdmi, HdmiPhyPowerupControl, PhyPowerupBandgap or PhyPowerupLdo or PhyPowerupBias or
    PhyPowerupTxClock or PhyPowerupTx2 or PhyPowerupTx1 or PhyPowerupTx0);
  WriteRegister(Hdmi, HdmiPhyPllPowerupControl, PhyPllPowerup);
  WriteRegister(Hdmi, HdmiPhyPllResetControl, ReadRegister(Hdmi, HdmiPhyPllResetControl) and not PhyPllResetB);
  WriteRegister(Hdmi, HdmiPhyPllResetControl, ReadRegister(Hdmi, HdmiPhyPllResetControl) or PhyPllResetB);
end;

{ --- HDMI timings and colour ------------------------------------------- }

procedure ProgramHdmiTimings(const Hdmi: TRegisterAccess; const Timings: TVc4Timings; BitsPerComponent: LongWord);
var
  PixelRepeat: LongWord;
  Interlaced: LongWord;
  VerticalA: LongWord;
  VerticalB: LongWord;
  VerticalBEven: LongWord;
  Value: LongWord;
  GeneralControl: LongWord;
begin
  PixelRepeat := 1;
  if (Timings.Flags and ModeFlagDoubleClock) <> 0 then
    PixelRepeat := 2;
  Interlaced := 0;
  if (Timings.Flags and DrmModeFlagInterlace) <> 0 then
    Interlaced := 1;
  VerticalA := SetField(Timings.CrtcVsyncEnd - Timings.CrtcVsyncStart, HdmiVerticalASyncMask) or
    SetField(Timings.CrtcVsyncStart - Timings.CrtcVdisplay, HdmiVerticalAFrontPorchMask) or
    SetField(Timings.CrtcVdisplay, HdmiVerticalAActiveMask);
  VerticalB := SetField(Timings.Htotal shr (2 - PixelRepeat), HdmiVerticalBSyncOffsetMask) or
    SetField(Timings.CrtcVtotal - Timings.CrtcVsyncEnd + Interlaced, HdmiVerticalBBackPorchMask);
  VerticalBEven := SetField(0, HdmiVerticalBSyncOffsetMask) or
    SetField(Timings.CrtcVtotal - Timings.CrtcVsyncEnd, HdmiVerticalBBackPorchMask);
  Value := SetField(Timings.Hdisplay * PixelRepeat, HdmiHorizontalAActiveMask) or
    SetField((Timings.HsyncStart - Timings.Hdisplay) * PixelRepeat, HdmiHorizontalAFrontPorchMask);
  if (Timings.Flags and DrmModeFlagPvsync) <> 0 then
    Value := Value or HdmiHorizontalAVsyncPositive;
  if (Timings.Flags and DrmModeFlagPhsync) <> 0 then
    Value := Value or HdmiHorizontalAHsyncPositive;
  WriteRegister(Hdmi, HdmiHorizontalA, Value);
  WriteRegister(Hdmi, HdmiHorizontalB,
    SetField((Timings.Htotal - Timings.HsyncEnd) * PixelRepeat, HdmiHorizontalBBackPorchMask) or
    SetField((Timings.HsyncEnd - Timings.HsyncStart) * PixelRepeat, HdmiHorizontalBSyncMask));
  WriteRegister(Hdmi, HdmiVerticalA0, VerticalA);
  WriteRegister(Hdmi, HdmiVerticalA1, VerticalA);
  WriteRegister(Hdmi, HdmiVerticalB0, VerticalBEven);
  WriteRegister(Hdmi, HdmiVerticalB1, VerticalB);
  case BitsPerComponent of
    12: GeneralControl := 6;
    10: GeneralControl := 5;
  else
    GeneralControl := 0;
  end;
  Value := ReadRegister(Hdmi, HdmiDeepColorConfig1) and not (HdmiDeepColorPackPhaseMask or HdmiDeepColorDepthMask);
  Value := Value or SetField(2, HdmiDeepColorPackPhaseMask) or SetField(GeneralControl, HdmiDeepColorDepthMask);
  WriteRegister(Hdmi, HdmiDeepColorConfig1, Value);
  Value := ReadRegister(Hdmi, HdmiGcpWord1) and not HdmiGcpByte1Mask;
  Value := Value or SetField(GeneralControl, HdmiGcpByte1Mask);
  Value := (Value and not HdmiGcpByte0Mask) or HdmiGcpByte0ClearAvmute;
  WriteRegister(Hdmi, HdmiGcpWord1, Value);
  WriteRegister(Hdmi, HdmiGcpConfig, ReadRegister(Hdmi, HdmiGcpConfig) or HdmiGcpEnable);
  Value := ReadRegister(Hdmi, HdmiMiscControl) and not HdmiMiscPixelRepeatMask;
  WriteRegister(Hdmi, HdmiMiscControl, Value or SetField(PixelRepeat - 1, HdmiMiscPixelRepeatMask));
  WriteRegister(Hdmi, HdmiClockStop, 0);
end;

procedure ProgramHdmiRgbCsc(const Hdmi: TRegisterAccess; LimitedRange: Boolean);
var
  Range: LongInt;
  Row: LongInt;
  Registers: array[0..5] of LongWord;
begin
  Range := 0;
  if LimitedRange then
    Range := 1;
  Registers[0] := HdmiCsc12And11;
  Registers[1] := HdmiCsc14And13;
  Registers[2] := HdmiCsc22And21;
  Registers[3] := HdmiCsc24And23;
  Registers[4] := HdmiCsc32And31;
  Registers[5] := HdmiCsc34And33;
  for Row := 0 to 5 do
    WriteRegister(Hdmi, Registers[Row],
      (LongWord(HdmiRgbCsc[Range, Row * 2 + 1]) shl 16) or HdmiRgbCsc[Range, Row * 2]);
  WriteRegister(Hdmi, HdmiVecInterfaceConfig, 0);
  WriteRegister(Hdmi, HdmiVecInterfaceXbar, $354021);
  WriteRegister(Hdmi, HdmiCscChannelControl, 0);
  WriteRegister(Hdmi, HdmiCscControl, HdmiCscEnable or SetField(HdmiCscModeCustom, HdmiCscModeMask));
end;

{ --- The pixel valve ------------------------------------------------------ }

procedure ResetPixelValve(const PixelValve: TRegisterAccess);
begin
  WriteRegister(PixelValve, PixelValveControl,
    ReadRegister(PixelValve, PixelValveControl) and not PixelValveControlEnable);
  WriteRegister(PixelValve, PixelValveControl,
    ReadRegister(PixelValve, PixelValveControl) or PixelValveControlFifoClear);
end;

function PixelValveFifoLevelBits: LongWord;
var
  Level: LongWord;
begin
  Level := PixelValveFifoBytes - 3 * HvsFifoLatencyPixels;
  Result := SetField(Level shr 6, PixelValveControlFifoLevelHighMask) or
    SetField(Level and $3F, PixelValveControlFifoLevelMask);
end;

procedure ProgramPixelValve(const PixelValve: TRegisterAccess; const Timings: TVc4Timings);
var
  BackPorch: LongWord;
  Sync: LongWord;
  FrontPorch: LongWord;
  FieldDelay: LongWord;
begin
  { HDMI: no pixel repeat in the pixel valve (the HDMI block repeats),
    one pixel a clock. }
  BackPorch := Word(Timings.CrtcVtotal - Timings.CrtcVsyncEnd);
  Sync := Word(Timings.CrtcVsyncEnd - Timings.CrtcVsyncStart);
  FrontPorch := Word(Timings.CrtcVsyncStart - Timings.CrtcVdisplay);
  ResetPixelValve(PixelValve);
  WriteRegister(PixelValve, PixelValveHorizontalA,
    SetField(Timings.Htotal - Timings.HsyncEnd, PixelValveLowMask shl PixelValveHighShift) or
    SetField(Timings.HsyncEnd - Timings.HsyncStart, PixelValveLowMask));
  WriteRegister(PixelValve, PixelValveHorizontalB,
    SetField(Timings.HsyncStart - Timings.Hdisplay, PixelValveLowMask shl PixelValveHighShift) or
    SetField(Timings.Hdisplay, PixelValveLowMask));
  if (Timings.Flags and DrmModeFlagInterlace) <> 0 then
  begin
    FieldDelay := Timings.Htotal div 2;
    WriteRegister(PixelValve, PixelValveVerticalAEven,
      SetField(BackPorch, PixelValveLowMask shl PixelValveHighShift) or SetField(Sync, PixelValveLowMask));
    WriteRegister(PixelValve, PixelValveVerticalBEven,
      SetField(FrontPorch, PixelValveLowMask shl PixelValveHighShift) or
      SetField(Timings.CrtcVdisplay, PixelValveLowMask));
    { The first field even (HDMI): the odd field's back porch a line
      longer. }
    BackPorch := Word(BackPorch + 1);
    WriteRegister(PixelValve, PixelValveVerticalControl, PixelValveVerticalContinuous or
      PixelValveVerticalOddTiming or PixelValveVerticalInterlace or
      SetField(FieldDelay, PixelValveVerticalOddDelayMask));
    WriteRegister(PixelValve, PixelValveVsyncDelayEven, 0);
  end
  else
  begin
    WriteRegister(PixelValve, PixelValveVerticalControl, PixelValveVerticalContinuous or
      PixelValveVerticalOddTiming);
    WriteRegister(PixelValve, PixelValveVsyncDelayEven, 0);
  end;
  WriteRegister(PixelValve, PixelValveVerticalA,
    SetField(BackPorch, PixelValveLowMask shl PixelValveHighShift) or SetField(Sync, PixelValveLowMask));
  WriteRegister(PixelValve, PixelValveVerticalB,
    SetField(FrontPorch, PixelValveLowMask shl PixelValveHighShift) or
    SetField(Timings.CrtcVdisplay, PixelValveLowMask));
  WriteRegister(PixelValve, PixelValveMuxConfig, SetField(PixelValveMuxNoSwap, PixelValveMuxModeMask));
  WriteRegister(PixelValve, PixelValvePipeInitControl, SetField(1, PixelValvePipeInitWidthMask) or
    SetField(1, PixelValvePipeInitIdleMask) or PixelValvePipeInitEnable);
  WriteRegister(PixelValve, PixelValveControl, PixelValveControlFifoClear or PixelValveFifoLevelBits or
    SetField(PixelValveFormat24, PixelValveControlFormatMask) or SetField(0, PixelValveControlPixelRepeatMask) or
    PixelValveControlClearAtStart or PixelValveControlTriggerUnderflow or PixelValveControlWaitHorizontalStart or
    SetField(PixelValveClockSelectHdmi, PixelValveControlClockSelectMask));
end;

{ --- The HVS ------------------------------------------------------------- }

procedure InitializeHvs(const Hvs: TRegisterAccess; SteppingD: Boolean);
var
  Converter: LongWord;
  Coefficient: LongWord;
  Base: LongWord;
  Top: LongWord;
begin
  WriteRegister(Hvs, HvsControl, HvsControlEnable or SetField(8, HvsControlPrefetchLinesMask) or
    SetField(15, HvsControlMaximumRequestsMask));
  WriteRegister(Hvs, HvsPriorityMap0(SteppingD), $FFFFFFFF);
  WriteRegister(Hvs, HvsPriorityMap1(SteppingD), $FFFFFFFF);
  if not SteppingD then
    for Converter := 0 to 5 do
    begin
      { C00..C04, C10..C14, C20..C24: one after the other. }
      for Coefficient := 0 to 14 do
        WriteRegister(Hvs, HvsCfcCoefficientC00 + Converter * HvsCfcStride + Coefficient * 4,
          HvsCscCoefficients[Converter, Coefficient]);
      WriteRegister(Hvs, HvsCfcNonLinearControl + Converter * HvsCfcStride, LongWord(1) shl 15);
    end
  else
    for Converter := 0 to 7 do
    begin
      Base := Converter * HvsPiCscStride;
      WriteRegister(Hvs, HvsPiCscRed0 + Base, $1F002566);
      WriteRegister(Hvs, HvsPiCscRed1 + Base, $3994);
      WriteRegister(Hvs, HvsPiCscRedClamp + Base, $FFF00000);
      WriteRegister(Hvs, HvsPiCscConfig + Base, $1);
      WriteRegister(Hvs, HvsPiCscGreen0 + Base, $18002566);
      WriteRegister(Hvs, HvsPiCscGreen1 + Base, $F927EEE2);
      WriteRegister(Hvs, HvsPiCscGreenClamp + Base, $FFF00000);
      WriteRegister(Hvs, HvsPiCscBlue0 + Base, $18002566);
      WriteRegister(Hvs, HvsPiCscBlue1 + Base, $43D80000);
      WriteRegister(Hvs, HvsPiCscBlueClamp + Base, $FFF00000);
    end;
  { The composite output buffer: a line for channel 2, four for 1 and 0. }
  Base := 0;
  Top := HvsCobLineWidth;
  WriteRegister(Hvs, HvsChannelRegister(SteppingD, 2, HvsCob(SteppingD)),
    SetField(Top, HvsCobTopMask) or SetField(Base, HvsCobBaseMask));
  Base := Top + 16;
  Inc(Top, HvsCobLineWidth * HvsCobLines);
  WriteRegister(Hvs, HvsChannelRegister(SteppingD, 1, HvsCob(SteppingD)),
    SetField(Top, HvsCobTopMask) or SetField(Base, HvsCobBaseMask));
  Base := Top + 16;
  Inc(Top, HvsCobLineWidth * HvsCobLines);
  WriteRegister(Hvs, HvsChannelRegister(SteppingD, 0, HvsCob(SteppingD)),
    SetField(Top, HvsCobTopMask) or SetField(Base, HvsCobBaseMask));
end;

procedure StartHvsChannel(const Hvs: TRegisterAccess; SteppingD: Boolean; Channel: LongWord;
  const Timings: TVc4Timings; OneShot: Boolean);
var
  Control1: LongWord;
  Control0: LongWord;
begin
  WriteRegister(Hvs, HvsChannelRegister(SteppingD, Channel, HvsChannelControl0), HvsControl0Reset);
  Control1 := ReadRegister(Hvs, HvsChannelRegister(SteppingD, Channel, HvsChannelControl1)) and
    not HvsControl1Interlace;
  if (Timings.Flags and DrmModeFlagInterlace) <> 0 then
    Control1 := Control1 or HvsControl1Interlace;
  WriteRegister(Hvs, HvsChannelRegister(SteppingD, Channel, HvsChannelControl1), Control1);
  Control0 := HvsControl0Enable or SetField(Timings.Hdisplay - 1, HvsControl0WidthMask) or
    SetField(Timings.Vdisplay - 1, HvsControl0LinesMask);
  if OneShot then
    Control0 := Control0 or HvsControl0OneShot;
  WriteRegister(Hvs, HvsChannelRegister(SteppingD, Channel, HvsChannelControl0), Control0);
end;

function StopHvsChannel(const Hvs: TRegisterAccess; SteppingD: Boolean; Channel: LongWord): Boolean;
var
  Control0: LongWord;
  Status: LongWord;
begin
  Result := True;
  Control0 := HvsChannelRegister(SteppingD, Channel, HvsChannelControl0);
  if (ReadRegister(Hvs, Control0) and HvsControl0Enable) = 0 then
    Exit;
  WriteRegister(Hvs, Control0, ReadRegister(Hvs, Control0) or HvsControl0Reset);
  WriteRegister(Hvs, Control0, ReadRegister(Hvs, Control0) and not HvsControl0Enable);
  Status := ReadRegister(Hvs, HvsChannelRegister(SteppingD, Channel, HvsStatus(SteppingD)));
  Result := (Status and HvsStatusModeMask) shr HvsStatusModeShift = HvsStatusModeDisabled;
end;

procedure UploadHvsKernel(const List: TRegisterAccess; Start: LongWord);
var
  Index: LongWord;
begin
  for Index := 0 to HvsKernelWords - 1 do
    if Index < HvsKernelHalfWords then
      WriteRegister(List, (Start + Index) * 4, HvsFilterKernel[Index])
    else
      WriteRegister(List, (Start + Index) * 4, HvsFilterKernel[HvsKernelWords - Index - 1]);
end;

end.
