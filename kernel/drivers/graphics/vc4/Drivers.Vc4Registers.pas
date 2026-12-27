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
  The registers of the Raspberry Pi 5's display (BCM2712: HVS gen 6,
  the pixel valves, the HDMI ports and their PHYs), as Linux 7.3.7's
  vc4_regs.h, vc4_hdmi_regs.h (vc6_hdmi_hdmi0_fields, -hdmi1_fields),
  vc4_hdmi_phy.c and vc4_hvs.c give them. tools/Vc4Test checks every
  value here against those files compiled on the host
  (make-vc4-values.py).

  HDMI registers are named by their block (the node's reg-names) and
  offset: HdmiRegister = block shl 16 or offset. The HD block's MAI and
  video registers are at other offsets on the second port.

  The HVS's C and D steppings (SCALER6_VERSION 0x53 and 0x54) put the
  channel registers in different places: the HvsChannel* routines take
  the stepping (Linux's SCALER6_DISPX_* macros).
}
unit Drivers.Vc4Registers;

{$mode objfpc}

interface

const
  { --- The HVS (vc4_regs.h, SCALER6 and SCALER6D) --------------------- }
  HvsDisplayListStart = $4000;
  HvsVersion = $0000;
  HvsVersionMask = $000000FF;
  HvsVersionC0 = $53;
  HvsVersionD0 = $54;
  HvsContextMemorySize = $0004;
  HvsLineBufferSize = $0008;
  HvsUpmSize = $000C;
  HvsCobaSize = $0010;
  HvsCobSize = $0014;
  HvsControl = $0020;
  HvsControlEnable = LongWord(1) shl 31;
  HvsControlPrefetchLinesShift = 18;
  HvsControlPrefetchLinesMask = $007C0000;
  HvsControlAbortOnEmpty = LongWord(1) shl 16;
  HvsControlDisplay1TargetShift = 12;
  HvsControlDisplay1TargetMask = $00003000;
  HvsControlMaximumRequestsShift = 4;
  HvsControlMaximumRequestsMask = $000000F0;
  HvsHandleError = $002C;
  { The arbiter's priority maps (SCALER6(PRI_MAP0)): C stepping, D. }
  HvsPriorityMap0C = $00B8;
  HvsPriorityMap1C = $00BC;
  HvsPriorityMap0D = $0038;
  HvsPriorityMap1D = $003C;
  { Channel registers: the first channel's, and the distance to the next. }
  HvsChannelBaseC = $0030;
  HvsChannelStrideC = $0020;
  HvsChannelBaseD = $0100;
  HvsChannelStrideD = $0040;
  { Each channel register's place from the channel's first (CTRL0). }
  HvsChannelControl0 = $00;
  HvsChannelControl1 = $04;
  HvsChannelBackground = $08;
  HvsChannelListPointersC = $0C;
  HvsChannelCobC = $10;
  HvsChannelStatusC = $14;
  HvsChannelDisplayListC = $18;
  HvsChannelListPointersD = $10;
  HvsChannelCobD = $14;
  HvsChannelStatusD = $18;
  HvsChannelDisplayListD = $1C;
  HvsControl0Enable = LongWord(1) shl 31;
  HvsControl0Reset = LongWord(1) shl 30;
  HvsControl0WidthShift = 16;
  HvsControl0WidthMask = $1FFF0000;
  HvsControl0OneShot = LongWord(1) shl 15;
  HvsControl0LinesShift = 0;
  HvsControl0LinesMask = $00001FFF;
  HvsControl1BackgroundEnable = LongWord(1) shl 8;
  HvsControl1Interlace = LongWord(1) shl 0;
  HvsListPointersHeadMask = $00000FFF;
  HvsCobTopShift = 16;
  HvsCobTopMask = $FFFF0000;
  HvsCobBaseMask = $0000FFFF;
  HvsStatusEmpty = LongWord(1) shl 22;
  HvsStatusFrameCountShift = 16;
  HvsStatusFrameCountMask = $003F0000;
  HvsStatusModeShift = 13;
  HvsStatusModeMask = $00006000;
  HvsStatusModeDisabled = 0;
  HvsStatusModeInit = 1;
  HvsStatusModeRun = 2;
  HvsStatusModeEndOfFrame = 3;
  HvsStatusLineMask = $00001FFF;
  HvsDisplayListActiveMask = $00000FFF;
  { The display list's first words are the bootloader's (vc4_drv.h). }
  HvsBootloaderDisplayListEnd = 32;
  { One unit of the UPM, in bytes (HVS_UBM_WORD_SIZE). }
  HvsUpmWordBytes = 256;
  { The C stepping's colour space converters (vc4_hvs.c's CFC1_N_*):
    converter N's registers, N * 3000h on. }
  HvsCfcNonLinearControl = $A000;
  HvsCfcCoefficientC00 = $A008;
  HvsCfcStride = $3000;
  { The D stepping's (SCALER_PI_CMP_CSC_*): converter N's, N * 40h on. }
  HvsPiCscRed0 = $0200;
  HvsPiCscRed1 = $0204;
  HvsPiCscRedClamp = $0208;
  HvsPiCscConfig = $020C;
  HvsPiCscGreen0 = $0210;
  HvsPiCscGreen1 = $0214;
  HvsPiCscGreenClamp = $0218;
  HvsPiCscBlue0 = $0220;
  HvsPiCscBlue1 = $0224;
  HvsPiCscBlueClamp = $0228;
  HvsPiCscStride = $40;

  { --- Display list words (SCALER6_CTL0 ...) -------------------------- }
  ListControlEnd = LongWord(1) shl 31;
  ListControlValid = LongWord(1) shl 30;
  ListControlNextShift = 24;
  ListControlNextMask = $3F000000;
  ListControlRgbTransparency = LongWord(1) shl 23;
  ListControlAddressModeShift = 20;
  ListControlAddressModeMask = $00700000;
  ListAddressModeLinear = 0;
  ListAddressMode128Bytes = 1;
  ListAddressMode256Bytes = 2;
  ListControlAlphaMaskShift = 18;
  ListControlAlphaMaskMask = $000C0000;
  ListAlphaMaskNone = 0;
  ListAlphaMaskFixedD = 3;
  ListControlUnity = LongWord(1) shl 15;
  ListControlOrderShift = 13;
  ListControlOrderMask = $00006000;
  ListControlScale1Shift = 8;
  ListControlScale1Mask = $00000700;
  ListControlScale0Shift = 5;
  ListControlScale0Mask = $000000E0;
  ListControlFormatMask = $0000001F;
  ListPosition0StartYShift = 16;
  ListPosition0StartYMask = $1FFF0000;
  ListPosition0HorizontalFlip = LongWord(1) shl 15;
  ListPosition0StartXMask = $00001FFF;
  ListControl2AlphaModeShift = 30;
  ListControl2AlphaModeMask = $C0000000;
  ListControl2AlphaPremultiplied = LongWord(1) shl 29;
  ListControl2AlphaMix = LongWord(1) shl 28;
  ListControl2AlphaShift = 4;
  ListControl2AlphaMask = $0000FFF0;
  ListControl2CscEnableD = LongWord(1) shl 19;
  ListControl2CfcControlShiftD = 20;
  ListControl2CfcControlMaskD = $00700000;
  { SCALER5_CTL2_ALPHA_MODE_*. }
  ListAlphaModePipeline = 0;
  ListAlphaModeFixed = 1;
  ListPosition1LinesShift = 16;
  ListPosition1LinesMask = $1FFF0000;
  ListPosition1WidthMask = $00001FFF;
  ListPosition2LinesShift = 16;
  ListPosition2LinesMask = $1FFF0000;
  ListPosition2WidthMask = $00001FFF;
  ListPointer0VerticalFlip = LongWord(1) shl 31;
  ListPointer0UpmBaseShift = 16;
  ListPointer0UpmBaseMask = $1FFF0000;
  ListPointer0UpmHandleShift = 10;
  ListPointer0UpmHandleMask = $00007C00;
  ListPointer0UpmBufferSizeShift = 8;
  ListPointer0UpmBufferSizeMask = $00000300;
  ListUpmBufferSize2Lines = 0;
  ListPointer0UpperAddressMask = $000000FF;
  ListPointer2PitchMask = $0001FFFF;
  { The scaling modes of SCALER6_CTL0_SCL0/1 (SCALER_CTL0_SCL_H_*_V_*). }
  ScaleHorizontalPpfVerticalPpf = 0;
  ScaleHorizontalTpzVerticalPpf = 1;
  ScaleHorizontalPpfVerticalTpz = 2;
  ScaleHorizontalTpzVerticalTpz = 3;
  ScaleHorizontalPpfVerticalNone = 4;
  ScaleHorizontalNoneVerticalPpf = 5;
  ScaleHorizontalNoneVerticalTpz = 6;
  ScaleHorizontalTpzVerticalNone = 7;
  TpzScaleShift = 8;
  TpzScaleMask = $1FFFFF00;
  TpzInitialPhaseMask = $000000FF;
  TpzRecipMask = $0000FFFF;
  PpfAutomaticGainControl = LongWord(1) shl 30;
  PpfScaleShift = 8;
  PpfScaleMask = $01FFFF00;
  PpfInitialPhaseMask = $0000007F;
  PpfKernelOffsetMask = $00003FFF;
  { enum hvs_pixel_format and the orders. }
  HvsFormatRgb565 = 4;
  HvsFormatRgb888 = 5;
  HvsFormatRgba8888 = 7;
  HvsFormatRgba1010102 = 16;
  HvsOrderRgba = 0;
  HvsOrderBgra = 1;
  HvsOrderArgb = 2;
  HvsOrderAbgr = 3;
  HvsOrderXrbg = 1;
  HvsOrderXrgb = 2;
  HvsOrderXbgr = 3;

  { --- The pixel valves (PV_*) ------------------------------------------ }
  PixelValveControl = $00;
  PixelValveControlFifoLevelHighShift = 25;
  PixelValveControlFifoLevelHighMask = $06000000;
  PixelValveControlFormatShift = 21;
  PixelValveControlFormatMask = $00E00000;
  PixelValveFormat24 = 0;
  PixelValveControlFifoLevelShift = 15;
  PixelValveControlFifoLevelMask = $001F8000;
  PixelValveControlClearAtStart = LongWord(1) shl 14;
  PixelValveControlTriggerUnderflow = LongWord(1) shl 13;
  PixelValveControlWaitHorizontalStart = LongWord(1) shl 12;
  PixelValveControlPixelRepeatShift = 4;
  PixelValveControlPixelRepeatMask = $00000030;
  PixelValveControlClockSelectShift = 2;
  PixelValveControlClockSelectMask = $0000000C;
  PixelValveClockSelectHdmi = 1;
  PixelValveControlFifoClear = LongWord(1) shl 1;
  PixelValveControlEnable = LongWord(1) shl 0;
  PixelValveVerticalControl = $04;
  PixelValveVerticalOddTiming = LongWord(1) shl 29;
  PixelValveVerticalOddDelayShift = 6;
  PixelValveVerticalOddDelayMask = $007FFFC0;
  PixelValveVerticalOddFirst = LongWord(1) shl 5;
  PixelValveVerticalInterlace = LongWord(1) shl 4;
  PixelValveVerticalContinuous = LongWord(1) shl 1;
  PixelValveVerticalVideoEnable = LongWord(1) shl 0;
  PixelValveVsyncDelayEven = $08;
  PixelValveHorizontalA = $0C;
  PixelValveHorizontalB = $10;
  PixelValveVerticalA = $14;
  PixelValveVerticalB = $18;
  PixelValveVerticalAEven = $1C;
  PixelValveVerticalBEven = $20;
  { Each of the four timing registers holds two 16-bit fields. }
  PixelValveHighShift = 16;
  PixelValveLowMask = $0000FFFF;
  PixelValveInterruptEnable = $24;
  PixelValveInterruptStatus = $28;
  PixelValveInterruptFrontPorchStart = LongWord(1) shl 7;
  PixelValveStatus = $2C;
  PixelValveMuxConfig = $34;
  PixelValveMuxModeShift = 2;
  PixelValveMuxModeMask = $0000003C;
  PixelValveMuxNoSwap = 8;
  PixelValvePipeInitControl = $94;
  PixelValvePipeInitWidthShift = 8;
  PixelValvePipeInitWidthMask = $00000F00;
  PixelValvePipeInitIdleShift = 4;
  PixelValvePipeInitIdleMask = $000000F0;
  PixelValvePipeInitEnable = LongWord(1) shl 0;
  { vc4_crtc.c: the pixel fetch's latency. }
  HvsFifoLatencyPixels = 6;

  { --- HDMI (vc6_hdmi_hdmi0_fields) -------------------------------------- }
  { The blocks (enum vc4_hdmi_regs's order). }
  HdmiBlockCore = 1;
  HdmiBlockHd = 2;
  HdmiBlockCec = 3;
  HdmiBlockCsc = 4;
  HdmiBlockDvp = 5;
  HdmiBlockPhy = 6;
  HdmiBlockRam = 7;
  HdmiBlockRm = 8;
  HdmiBlockShift = 16;
  HdmiOffsetMask = $FFFF;

  HdmiDvpControl = (HdmiBlockHd shl HdmiBlockShift) or $0000;
  HdmiFifoControl = (HdmiBlockCore shl HdmiBlockShift) or $07C;
  HdmiAudioPacketConfig = (HdmiBlockCore shl HdmiBlockShift) or $0C0;
  HdmiRamPacketConfig = (HdmiBlockCore shl HdmiBlockShift) or $0C4;
  HdmiRamPacketStatus = (HdmiBlockCore shl HdmiBlockShift) or $0CC;
  HdmiSchedulerControl = (HdmiBlockCore shl HdmiBlockShift) or $0E8;
  HdmiHorizontalA = (HdmiBlockCore shl HdmiBlockShift) or $0EC;
  HdmiHorizontalB = (HdmiBlockCore shl HdmiBlockShift) or $0F0;
  HdmiVerticalA0 = (HdmiBlockCore shl HdmiBlockShift) or $0F4;
  HdmiVerticalB0 = (HdmiBlockCore shl HdmiBlockShift) or $0F8;
  HdmiVerticalA1 = (HdmiBlockCore shl HdmiBlockShift) or $100;
  HdmiVerticalB1 = (HdmiBlockCore shl HdmiBlockShift) or $104;
  HdmiMiscControl = (HdmiBlockCore shl HdmiBlockShift) or $114;
  HdmiDeepColorConfig1 = (HdmiBlockCore shl HdmiBlockShift) or $18C;
  HdmiGcpConfig = (HdmiBlockCore shl HdmiBlockShift) or $194;
  HdmiGcpWord1 = (HdmiBlockCore shl HdmiBlockShift) or $198;
  HdmiHotplug = (HdmiBlockCore shl HdmiBlockShift) or $1C8;
  HdmiScramblerControl = (HdmiBlockCore shl HdmiBlockShift) or $1E4;
  HdmiClockStop = (HdmiBlockDvp shl HdmiBlockShift) or $0BC;
  HdmiVecInterfaceConfig = (HdmiBlockDvp shl HdmiBlockShift) or $0F0;
  HdmiVecInterfaceXbar = (HdmiBlockDvp shl HdmiBlockShift) or $0F4;
  HdmiPhyResetControl = (HdmiBlockPhy shl HdmiBlockShift) or $000;
  HdmiPhyPowerupControl = (HdmiBlockPhy shl HdmiBlockShift) or $004;
  HdmiPhyControl0 = (HdmiBlockPhy shl HdmiBlockShift) or $008;
  HdmiPhyControl1 = (HdmiBlockPhy shl HdmiBlockShift) or $00C;
  HdmiPhyControl2 = (HdmiBlockPhy shl HdmiBlockShift) or $010;
  HdmiPhyControlClock = (HdmiBlockPhy shl HdmiBlockShift) or $014;
  HdmiPhyPllReferenceClock = (HdmiBlockPhy shl HdmiBlockShift) or $01C;
  HdmiPhyPllPostDivider = (HdmiBlockPhy shl HdmiBlockShift) or $028;
  HdmiPhyPllVcoClockDivider = (HdmiBlockPhy shl HdmiBlockShift) or $02C;
  HdmiPhyPllConfig = (HdmiBlockPhy shl HdmiBlockShift) or $044;
  HdmiPhyTmdsClockWordSelect = (HdmiBlockPhy shl HdmiBlockShift) or $054;
  HdmiPhyPllMisc0 = (HdmiBlockPhy shl HdmiBlockShift) or $060;
  HdmiPhyPllResetControl = (HdmiBlockPhy shl HdmiBlockShift) or $190;
  HdmiPhyPllPowerupControl = (HdmiBlockPhy shl HdmiBlockShift) or $194;
  HdmiRateManagerControl = (HdmiBlockRm shl HdmiBlockShift) or $000;
  HdmiRateManagerOffset = (HdmiBlockRm shl HdmiBlockShift) or $018;
  HdmiRateManagerFormat = (HdmiBlockRm shl HdmiBlockShift) or $01C;
  HdmiRamPacketStart = (HdmiBlockRam shl HdmiBlockShift) or $000;
  HdmiCscControl = (HdmiBlockCsc shl HdmiBlockShift) or $000;
  HdmiCsc12And11 = (HdmiBlockCsc shl HdmiBlockShift) or $004;
  HdmiCsc14And13 = (HdmiBlockCsc shl HdmiBlockShift) or $008;
  HdmiCsc22And21 = (HdmiBlockCsc shl HdmiBlockShift) or $00C;
  HdmiCsc24And23 = (HdmiBlockCsc shl HdmiBlockShift) or $010;
  HdmiCsc32And31 = (HdmiBlockCsc shl HdmiBlockShift) or $014;
  HdmiCsc34And33 = (HdmiBlockCsc shl HdmiBlockShift) or $018;
  HdmiCscChannelControl = (HdmiBlockCsc shl HdmiBlockShift) or $02C;
  { HDMI_VID_CTL and HDMI_FRAME_COUNT: per port. }
  HdmiVideoControlPort0 = (HdmiBlockHd shl HdmiBlockShift) or $044;
  HdmiVideoControlPort1 = (HdmiBlockHd shl HdmiBlockShift) or $048;

  { Their fields. }
  HdmiSchedulerModeHdmi = LongWord(1) shl 0;
  HdmiSchedulerHdmiActive = LongWord(1) shl 1;
  HdmiSchedulerIgnoreVsyncPredicts = LongWord(1) shl 5;
  HdmiSchedulerManualFormat = LongWord(1) shl 15;
  HdmiVideoBlankInsert = LongWord(1) shl 16;
  HdmiVideoBlankPixels = LongWord(1) shl 18;
  HdmiVideoClearRgb = LongWord(1) shl 23;
  HdmiVideoHsyncLow = LongWord(1) shl 27;
  HdmiVideoVsyncLow = LongWord(1) shl 28;
  HdmiVideoFrameCounterReset = LongWord(1) shl 29;
  HdmiVideoUnderflowEnable = LongWord(1) shl 30;
  HdmiVideoEnable = LongWord(1) shl 31;
  HdmiRamPacketEnable = LongWord(1) shl 16;
  HdmiPacketStride = $24;
  HdmiFifoMasterSlaveN = LongWord(1) shl 0;
  HdmiFifoRecenter = LongWord(1) shl 6;
  HdmiFifoRecenterDone = LongWord(1) shl 14;
  HdmiFifoValidWriteMask = $EFFF;
  HdmiHotplugConnected = LongWord(1) shl 0;
  HdmiScramblerEnable = LongWord(1) shl 0;
  HdmiClockStopPixel = LongWord(1) shl 1;
  HdmiHorizontalAActiveShift = 0;
  HdmiHorizontalAActiveMask = $00003FFF;
  HdmiHorizontalAHsyncPositive = LongWord(1) shl 14;
  HdmiHorizontalAVsyncPositive = LongWord(1) shl 15;
  HdmiHorizontalAFrontPorchShift = 16;
  HdmiHorizontalAFrontPorchMask = $1FFF0000;
  HdmiHorizontalBSyncShift = 0;
  HdmiHorizontalBSyncMask = $000007FF;
  HdmiHorizontalBBackPorchShift = 16;
  HdmiHorizontalBBackPorchMask = $07FF0000;
  HdmiVerticalAActiveShift = 0;
  HdmiVerticalAActiveMask = $00001FFF;
  HdmiVerticalAFrontPorchShift = 16;
  HdmiVerticalAFrontPorchMask = $007F0000;
  HdmiVerticalASyncShift = 24;
  HdmiVerticalASyncMask = $1F000000;
  HdmiVerticalBBackPorchShift = 0;
  HdmiVerticalBBackPorchMask = $000001FF;
  HdmiVerticalBSyncOffsetShift = 16;
  HdmiVerticalBSyncOffsetMask = $3FFF0000;
  HdmiDeepColorDepthShift = 0;
  HdmiDeepColorDepthMask = $0000000F;
  HdmiDeepColorPackPhaseShift = 8;
  HdmiDeepColorPackPhaseMask = $00000700;
  HdmiGcpEnable = LongWord(1) shl 31;
  HdmiGcpByte0ClearAvmute = LongWord(1) shl 4;
  HdmiGcpByte0Mask = $000000FF;
  HdmiGcpByte1Shift = 8;
  HdmiGcpByte1Mask = $0000FF00;
  HdmiMiscPixelRepeatShift = 0;
  HdmiMiscPixelRepeatMask = $0000000F;
  HdmiCscEnable = LongWord(1) shl 2;
  HdmiCscModeShift = 0;
  HdmiCscModeMask = $00000003;
  HdmiCscModeCustom = 3;

  { --- The PHY (vc4_hdmi_phy.c, VC6_*) ------------------------------------ }
  PhyPowerupBandgap = LongWord(1) shl 8;
  PhyPowerupLdo = LongWord(1) shl 7;
  PhyPowerupBias = LongWord(1) shl 6;
  PhyPowerupTxClock = LongWord(1) shl 3;
  PhyPowerupTx2 = LongWord(1) shl 2;
  PhyPowerupTx1 = LongWord(1) shl 1;
  PhyPowerupTx0 = LongWord(1) shl 0;
  PhyReferenceClockCmos = LongWord(1) shl 13;
  PhyReferenceFrequencyMask = $000003FF;
  PhyPostDividerClock0SelectShift = 2;
  PhyPostDividerClock0SelectMask = $0000000C;
  PhyPostDividerKdivMask = $00000003;
  PhyVcoDividerEnable = LongWord(1) shl 10;
  PhyVcoDividerMask = $000003FF;
  PhyPllConfigPdivMask = $0000000F;
  PhyPllResetB = LongWord(1) shl 0;
  PhyPllPowerup = LongWord(1) shl 0;
  RateManagerOffsetOnly = LongWord(1) shl 31;
  RateManagerOffsetMask = $7FFFFFFF;
  { The PHY's reference (OSCILLATOR_FREQUENCY) and VCO range. }
  PhyOscillatorHertz = 54000000;
  PhyVcoMinimumHertz = QWord(8000000000);
  PhyVcoMaximumHertz = QWord(12000000000);
  PhyPllMiscCount = 9;

{ HVS channel register Register (HvsChannel*) of Channel 0-2 on the C
  (SteppingD False) or D stepping. }
function HvsChannelRegister(SteppingD: Boolean; Channel, Register: LongWord): LongWord;
{ The places that differ between the steppings. }
function HvsListPointers(SteppingD: Boolean): LongWord;
function HvsCob(SteppingD: Boolean): LongWord;
function HvsStatus(SteppingD: Boolean): LongWord;
function HvsDisplayList(SteppingD: Boolean): LongWord;
function HvsPriorityMap0(SteppingD: Boolean): LongWord;
function HvsPriorityMap1(SteppingD: Boolean): LongWord;
{ HDMI_VID_CTL of port 0 or 1. }
function HdmiVideoControl(Port: LongWord): LongWord;

implementation

function HvsChannelRegister(SteppingD: Boolean; Channel, Register: LongWord): LongWord;
begin
  if SteppingD then
    Result := HvsChannelBaseD + Channel * HvsChannelStrideD + Register
  else
    Result := HvsChannelBaseC + Channel * HvsChannelStrideC + Register;
end;

function HvsListPointers(SteppingD: Boolean): LongWord;
begin
  if SteppingD then
    Result := HvsChannelListPointersD
  else
    Result := HvsChannelListPointersC;
end;

function HvsCob(SteppingD: Boolean): LongWord;
begin
  if SteppingD then
    Result := HvsChannelCobD
  else
    Result := HvsChannelCobC;
end;

function HvsStatus(SteppingD: Boolean): LongWord;
begin
  if SteppingD then
    Result := HvsChannelStatusD
  else
    Result := HvsChannelStatusC;
end;

function HvsDisplayList(SteppingD: Boolean): LongWord;
begin
  if SteppingD then
    Result := HvsChannelDisplayListD
  else
    Result := HvsChannelDisplayListC;
end;

function HvsPriorityMap0(SteppingD: Boolean): LongWord;
begin
  if SteppingD then
    Result := HvsPriorityMap0D
  else
    Result := HvsPriorityMap0C;
end;

function HvsPriorityMap1(SteppingD: Boolean): LongWord;
begin
  if SteppingD then
    Result := HvsPriorityMap1D
  else
    Result := HvsPriorityMap1C;
end;

function HdmiVideoControl(Port: LongWord): LongWord;
begin
  if Port = 1 then
    Result := HdmiVideoControlPort1
  else
    Result := HdmiVideoControlPort0;
end;

end.
