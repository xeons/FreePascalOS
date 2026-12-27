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

{ Written by tools/Vc4Test/make-vc4-values.py from Linux 7.3.7's vc4 driver: do not edit. }

procedure CheckLinuxConstants;
begin
  CheckConstant('HvsDisplayListStart', HvsDisplayListStart, 16384);
  CheckConstant('HvsVersion', HvsVersion, 0);
  CheckConstant('HvsVersionMask', HvsVersionMask, 255);
  CheckConstant('HvsVersionC0', HvsVersionC0, 83);
  CheckConstant('HvsVersionD0', HvsVersionD0, 84);
  CheckConstant('HvsContextMemorySize', HvsContextMemorySize, 4);
  CheckConstant('HvsLineBufferSize', HvsLineBufferSize, 8);
  CheckConstant('HvsUpmSize', HvsUpmSize, 12);
  CheckConstant('HvsCobaSize', HvsCobaSize, 16);
  CheckConstant('HvsCobSize', HvsCobSize, 20);
  CheckConstant('HvsControl', HvsControl, 32);
  CheckConstant('HvsControlEnable', HvsControlEnable, 2147483648);
  CheckConstant('HvsControlPrefetchLinesMask', HvsControlPrefetchLinesMask, 8126464);
  CheckConstant('HvsControlPrefetchLinesShift', HvsControlPrefetchLinesShift, 18);
  CheckConstant('HvsControlAbortOnEmpty', HvsControlAbortOnEmpty, 65536);
  CheckConstant('HvsControlDisplay1TargetMask', HvsControlDisplay1TargetMask, 12288);
  CheckConstant('HvsControlDisplay1TargetShift', HvsControlDisplay1TargetShift, 12);
  CheckConstant('HvsControlMaximumRequestsMask', HvsControlMaximumRequestsMask, 240);
  CheckConstant('HvsControlMaximumRequestsShift', HvsControlMaximumRequestsShift, 4);
  CheckConstant('HvsHandleError', HvsHandleError, 44);
  CheckConstant('HvsPriorityMap0C', HvsPriorityMap0C, 184);
  CheckConstant('HvsPriorityMap1C', HvsPriorityMap1C, 188);
  CheckConstant('HvsPriorityMap0D', HvsPriorityMap0D, 56);
  CheckConstant('HvsPriorityMap1D', HvsPriorityMap1D, 60);
  CheckConstant('HvsChannelBaseC', HvsChannelBaseC, 48);
  CheckConstant('HvsChannelStrideC', HvsChannelStrideC, 32);
  CheckConstant('HvsChannelBaseD', HvsChannelBaseD, 256);
  CheckConstant('HvsChannelStrideD', HvsChannelStrideD, 64);
  CheckConstant('HvsChannelControl1', HvsChannelControl1, 4);
  CheckConstant('HvsChannelBackground', HvsChannelBackground, 8);
  CheckConstant('HvsChannelListPointersC', HvsChannelListPointersC, 12);
  CheckConstant('HvsChannelCobC', HvsChannelCobC, 16);
  CheckConstant('HvsChannelStatusC', HvsChannelStatusC, 20);
  CheckConstant('HvsChannelDisplayListC', HvsChannelDisplayListC, 24);
  CheckConstant('HvsChannelListPointersD', HvsChannelListPointersD, 16);
  CheckConstant('HvsChannelCobD', HvsChannelCobD, 20);
  CheckConstant('HvsChannelStatusD', HvsChannelStatusD, 24);
  CheckConstant('HvsChannelDisplayListD', HvsChannelDisplayListD, 28);
  CheckConstant('HvsControl0Enable', HvsControl0Enable, 2147483648);
  CheckConstant('HvsControl0Reset', HvsControl0Reset, 1073741824);
  CheckConstant('HvsControl0WidthMask', HvsControl0WidthMask, 536805376);
  CheckConstant('HvsControl0WidthShift', HvsControl0WidthShift, 16);
  CheckConstant('HvsControl0OneShot', HvsControl0OneShot, 32768);
  CheckConstant('HvsControl0LinesMask', HvsControl0LinesMask, 8191);
  CheckConstant('HvsControl1BackgroundEnable', HvsControl1BackgroundEnable, 256);
  CheckConstant('HvsControl1Interlace', HvsControl1Interlace, 1);
  CheckConstant('HvsListPointersHeadMask', HvsListPointersHeadMask, 4095);
  CheckConstant('HvsCobTopMask', HvsCobTopMask, 4294901760);
  CheckConstant('HvsCobBaseMask', HvsCobBaseMask, 65535);
  CheckConstant('HvsStatusEmpty', HvsStatusEmpty, 4194304);
  CheckConstant('HvsStatusFrameCountMask', HvsStatusFrameCountMask, 4128768);
  CheckConstant('HvsStatusFrameCountShift', HvsStatusFrameCountShift, 16);
  CheckConstant('HvsStatusModeMask', HvsStatusModeMask, 24576);
  CheckConstant('HvsStatusModeShift', HvsStatusModeShift, 13);
  CheckConstant('HvsStatusModeDisabled', HvsStatusModeDisabled, 0);
  CheckConstant('HvsStatusModeInit', HvsStatusModeInit, 1);
  CheckConstant('HvsStatusModeRun', HvsStatusModeRun, 2);
  CheckConstant('HvsStatusModeEndOfFrame', HvsStatusModeEndOfFrame, 3);
  CheckConstant('HvsStatusLineMask', HvsStatusLineMask, 8191);
  CheckConstant('HvsDisplayListActiveMask', HvsDisplayListActiveMask, 4095);
  CheckConstant('HvsBootloaderDisplayListEnd', HvsBootloaderDisplayListEnd, 32);
  CheckConstant('HvsUpmWordBytes', HvsUpmWordBytes, 256);
  CheckConstant('HvsCfcNonLinearControl', HvsCfcNonLinearControl, 40960);
  CheckConstant('HvsCfcCoefficientC00', HvsCfcCoefficientC00, 40968);
  CheckConstant('HvsCfcStride', HvsCfcStride, 12288);
  CheckConstant('HvsPiCscRed0', HvsPiCscRed0, 512);
  CheckConstant('HvsPiCscRed1', HvsPiCscRed1, 516);
  CheckConstant('HvsPiCscRedClamp', HvsPiCscRedClamp, 520);
  CheckConstant('HvsPiCscConfig', HvsPiCscConfig, 524);
  CheckConstant('HvsPiCscGreen0', HvsPiCscGreen0, 528);
  CheckConstant('HvsPiCscGreen1', HvsPiCscGreen1, 532);
  CheckConstant('HvsPiCscGreenClamp', HvsPiCscGreenClamp, 536);
  CheckConstant('HvsPiCscBlue0', HvsPiCscBlue0, 544);
  CheckConstant('HvsPiCscBlue1', HvsPiCscBlue1, 548);
  CheckConstant('HvsPiCscBlueClamp', HvsPiCscBlueClamp, 552);
  CheckConstant('HvsPiCscStride', HvsPiCscStride, 64);
  CheckConstant('ListControlEnd', ListControlEnd, 2147483648);
  CheckConstant('ListControlValid', ListControlValid, 1073741824);
  CheckConstant('ListControlNextMask', ListControlNextMask, 1056964608);
  CheckConstant('ListControlNextShift', ListControlNextShift, 24);
  CheckConstant('ListControlRgbTransparency', ListControlRgbTransparency, 8388608);
  CheckConstant('ListControlAddressModeMask', ListControlAddressModeMask, 7340032);
  CheckConstant('ListControlAddressModeShift', ListControlAddressModeShift, 20);
  CheckConstant('ListAddressModeLinear', ListAddressModeLinear, 0);
  CheckConstant('ListAddressMode128Bytes', ListAddressMode128Bytes, 1);
  CheckConstant('ListAddressMode256Bytes', ListAddressMode256Bytes, 2);
  CheckConstant('ListControlAlphaMaskMask', ListControlAlphaMaskMask, 786432);
  CheckConstant('ListControlAlphaMaskShift', ListControlAlphaMaskShift, 18);
  CheckConstant('ListAlphaMaskNone', ListAlphaMaskNone, 0);
  CheckConstant('ListAlphaMaskFixedD', ListAlphaMaskFixedD, 3);
  CheckConstant('ListControlUnity', ListControlUnity, 32768);
  CheckConstant('ListControlOrderMask', ListControlOrderMask, 24576);
  CheckConstant('ListControlOrderShift', ListControlOrderShift, 13);
  CheckConstant('ListControlScale1Mask', ListControlScale1Mask, 1792);
  CheckConstant('ListControlScale1Shift', ListControlScale1Shift, 8);
  CheckConstant('ListControlScale0Mask', ListControlScale0Mask, 224);
  CheckConstant('ListControlScale0Shift', ListControlScale0Shift, 5);
  CheckConstant('ListControlFormatMask', ListControlFormatMask, 31);
  CheckConstant('ListPosition0StartYMask', ListPosition0StartYMask, 536805376);
  CheckConstant('ListPosition0StartYShift', ListPosition0StartYShift, 16);
  CheckConstant('ListPosition0HorizontalFlip', ListPosition0HorizontalFlip, 32768);
  CheckConstant('ListPosition0StartXMask', ListPosition0StartXMask, 8191);
  CheckConstant('ListControl2AlphaModeMask', ListControl2AlphaModeMask, 3221225472);
  CheckConstant('ListControl2AlphaModeShift', ListControl2AlphaModeShift, 30);
  CheckConstant('ListControl2AlphaPremultiplied', ListControl2AlphaPremultiplied, 536870912);
  CheckConstant('ListControl2AlphaMix', ListControl2AlphaMix, 268435456);
  CheckConstant('ListControl2AlphaMask', ListControl2AlphaMask, 65520);
  CheckConstant('ListControl2AlphaShift', ListControl2AlphaShift, 4);
  CheckConstant('ListControl2CscEnableD', ListControl2CscEnableD, 524288);
  CheckConstant('ListControl2CfcControlMaskD', ListControl2CfcControlMaskD, 7340032);
  CheckConstant('ListAlphaModePipeline', ListAlphaModePipeline, 0);
  CheckConstant('ListAlphaModeFixed', ListAlphaModeFixed, 1);
  CheckConstant('ListPosition1LinesMask', ListPosition1LinesMask, 536805376);
  CheckConstant('ListPosition1WidthMask', ListPosition1WidthMask, 8191);
  CheckConstant('ListPosition2LinesMask', ListPosition2LinesMask, 536805376);
  CheckConstant('ListPosition2WidthMask', ListPosition2WidthMask, 8191);
  CheckConstant('ListPointer0VerticalFlip', ListPointer0VerticalFlip, 2147483648);
  CheckConstant('ListPointer0UpmBaseMask', ListPointer0UpmBaseMask, 536805376);
  CheckConstant('ListPointer0UpmHandleMask', ListPointer0UpmHandleMask, 31744);
  CheckConstant('ListPointer0UpmHandleShift', ListPointer0UpmHandleShift, 10);
  CheckConstant('ListPointer0UpmBufferSizeMask', ListPointer0UpmBufferSizeMask, 768);
  CheckConstant('ListUpmBufferSize2Lines', ListUpmBufferSize2Lines, 0);
  CheckConstant('ListPointer0UpperAddressMask', ListPointer0UpperAddressMask, 255);
  CheckConstant('ListPointer2PitchMask', ListPointer2PitchMask, 131071);
  CheckConstant('ScaleHorizontalPpfVerticalPpf', ScaleHorizontalPpfVerticalPpf, 0);
  CheckConstant('ScaleHorizontalTpzVerticalPpf', ScaleHorizontalTpzVerticalPpf, 1);
  CheckConstant('ScaleHorizontalPpfVerticalTpz', ScaleHorizontalPpfVerticalTpz, 2);
  CheckConstant('ScaleHorizontalTpzVerticalTpz', ScaleHorizontalTpzVerticalTpz, 3);
  CheckConstant('ScaleHorizontalPpfVerticalNone', ScaleHorizontalPpfVerticalNone, 4);
  CheckConstant('ScaleHorizontalNoneVerticalPpf', ScaleHorizontalNoneVerticalPpf, 5);
  CheckConstant('ScaleHorizontalNoneVerticalTpz', ScaleHorizontalNoneVerticalTpz, 6);
  CheckConstant('ScaleHorizontalTpzVerticalNone', ScaleHorizontalTpzVerticalNone, 7);
  CheckConstant('TpzScaleMask', TpzScaleMask, 536870656);
  CheckConstant('TpzScaleShift', TpzScaleShift, 8);
  CheckConstant('TpzInitialPhaseMask', TpzInitialPhaseMask, 255);
  CheckConstant('TpzRecipMask', TpzRecipMask, 65535);
  CheckConstant('PpfAutomaticGainControl', PpfAutomaticGainControl, 1073741824);
  CheckConstant('PpfScaleMask', PpfScaleMask, 33554176);
  CheckConstant('PpfScaleShift', PpfScaleShift, 8);
  CheckConstant('PpfInitialPhaseMask', PpfInitialPhaseMask, 127);
  CheckConstant('PpfKernelOffsetMask', PpfKernelOffsetMask, 16383);
  CheckConstant('HvsFormatRgb565', HvsFormatRgb565, 4);
  CheckConstant('HvsFormatRgb888', HvsFormatRgb888, 5);
  CheckConstant('HvsFormatRgba8888', HvsFormatRgba8888, 7);
  CheckConstant('HvsFormatRgba1010102', HvsFormatRgba1010102, 16);
  CheckConstant('HvsOrderRgba', HvsOrderRgba, 0);
  CheckConstant('HvsOrderBgra', HvsOrderBgra, 1);
  CheckConstant('HvsOrderArgb', HvsOrderArgb, 2);
  CheckConstant('HvsOrderAbgr', HvsOrderAbgr, 3);
  CheckConstant('HvsOrderXrbg', HvsOrderXrbg, 1);
  CheckConstant('HvsOrderXrgb', HvsOrderXrgb, 2);
  CheckConstant('HvsOrderXbgr', HvsOrderXbgr, 3);
  CheckConstant('PixelValveControl', PixelValveControl, 0);
  CheckConstant('PixelValveControlFifoLevelHighMask', PixelValveControlFifoLevelHighMask, 100663296);
  CheckConstant('PixelValveControlFifoLevelHighShift', PixelValveControlFifoLevelHighShift, 25);
  CheckConstant('PixelValveControlFormatMask', PixelValveControlFormatMask, 14680064);
  CheckConstant('PixelValveControlFormatShift', PixelValveControlFormatShift, 21);
  CheckConstant('PixelValveFormat24', PixelValveFormat24, 0);
  CheckConstant('PixelValveControlFifoLevelMask', PixelValveControlFifoLevelMask, 2064384);
  CheckConstant('PixelValveControlFifoLevelShift', PixelValveControlFifoLevelShift, 15);
  CheckConstant('PixelValveControlClearAtStart', PixelValveControlClearAtStart, 16384);
  CheckConstant('PixelValveControlTriggerUnderflow', PixelValveControlTriggerUnderflow, 8192);
  CheckConstant('PixelValveControlWaitHorizontalStart', PixelValveControlWaitHorizontalStart, 4096);
  CheckConstant('PixelValveControlPixelRepeatMask', PixelValveControlPixelRepeatMask, 48);
  CheckConstant('PixelValveControlPixelRepeatShift', PixelValveControlPixelRepeatShift, 4);
  CheckConstant('PixelValveControlClockSelectMask', PixelValveControlClockSelectMask, 12);
  CheckConstant('PixelValveControlClockSelectShift', PixelValveControlClockSelectShift, 2);
  CheckConstant('PixelValveClockSelectHdmi', PixelValveClockSelectHdmi, 1);
  CheckConstant('PixelValveControlFifoClear', PixelValveControlFifoClear, 2);
  CheckConstant('PixelValveControlEnable', PixelValveControlEnable, 1);
  CheckConstant('PixelValveVerticalControl', PixelValveVerticalControl, 4);
  CheckConstant('PixelValveVerticalOddTiming', PixelValveVerticalOddTiming, 536870912);
  CheckConstant('PixelValveVerticalOddDelayMask', PixelValveVerticalOddDelayMask, 8388544);
  CheckConstant('PixelValveVerticalOddDelayShift', PixelValveVerticalOddDelayShift, 6);
  CheckConstant('PixelValveVerticalOddFirst', PixelValveVerticalOddFirst, 32);
  CheckConstant('PixelValveVerticalInterlace', PixelValveVerticalInterlace, 16);
  CheckConstant('PixelValveVerticalContinuous', PixelValveVerticalContinuous, 2);
  CheckConstant('PixelValveVerticalVideoEnable', PixelValveVerticalVideoEnable, 1);
  CheckConstant('PixelValveVsyncDelayEven', PixelValveVsyncDelayEven, 8);
  CheckConstant('PixelValveHorizontalA', PixelValveHorizontalA, 12);
  CheckConstant('PixelValveHorizontalB', PixelValveHorizontalB, 16);
  CheckConstant('PixelValveVerticalA', PixelValveVerticalA, 20);
  CheckConstant('PixelValveVerticalB', PixelValveVerticalB, 24);
  CheckConstant('PixelValveVerticalAEven', PixelValveVerticalAEven, 28);
  CheckConstant('PixelValveVerticalBEven', PixelValveVerticalBEven, 32);
  CheckConstant('PixelValveHighShift', PixelValveHighShift, 16);
  CheckConstant('PixelValveLowMask', PixelValveLowMask, 65535);
  CheckConstant('PixelValveInterruptEnable', PixelValveInterruptEnable, 36);
  CheckConstant('PixelValveInterruptStatus', PixelValveInterruptStatus, 40);
  CheckConstant('PixelValveInterruptFrontPorchStart', PixelValveInterruptFrontPorchStart, 128);
  CheckConstant('PixelValveStatus', PixelValveStatus, 44);
  CheckConstant('PixelValveMuxConfig', PixelValveMuxConfig, 52);
  CheckConstant('PixelValveMuxModeMask', PixelValveMuxModeMask, 60);
  CheckConstant('PixelValveMuxModeShift', PixelValveMuxModeShift, 2);
  CheckConstant('PixelValveMuxNoSwap', PixelValveMuxNoSwap, 8);
  CheckConstant('PixelValvePipeInitControl', PixelValvePipeInitControl, 148);
  CheckConstant('PixelValvePipeInitWidthMask', PixelValvePipeInitWidthMask, 3840);
  CheckConstant('PixelValvePipeInitIdleMask', PixelValvePipeInitIdleMask, 240);
  CheckConstant('PixelValvePipeInitEnable', PixelValvePipeInitEnable, 1);
  CheckConstant('HvsFifoLatencyPixels', HvsFifoLatencyPixels, 6);
  CheckConstant('HdmiSchedulerModeHdmi', HdmiSchedulerModeHdmi, 1);
  CheckConstant('HdmiSchedulerHdmiActive', HdmiSchedulerHdmiActive, 2);
  CheckConstant('HdmiSchedulerIgnoreVsyncPredicts', HdmiSchedulerIgnoreVsyncPredicts, 32);
  CheckConstant('HdmiSchedulerManualFormat', HdmiSchedulerManualFormat, 32768);
  CheckConstant('HdmiVideoBlankInsert', HdmiVideoBlankInsert, 65536);
  CheckConstant('HdmiVideoBlankPixels', HdmiVideoBlankPixels, 262144);
  CheckConstant('HdmiVideoClearRgb', HdmiVideoClearRgb, 8388608);
  CheckConstant('HdmiVideoHsyncLow', HdmiVideoHsyncLow, 134217728);
  CheckConstant('HdmiVideoVsyncLow', HdmiVideoVsyncLow, 268435456);
  CheckConstant('HdmiVideoFrameCounterReset', HdmiVideoFrameCounterReset, 536870912);
  CheckConstant('HdmiVideoUnderflowEnable', HdmiVideoUnderflowEnable, 1073741824);
  CheckConstant('HdmiVideoEnable', HdmiVideoEnable, 2147483648);
  CheckConstant('HdmiRamPacketEnable', HdmiRamPacketEnable, 65536);
  CheckConstant('HdmiPacketStride', HdmiPacketStride, 36);
  CheckConstant('HdmiFifoMasterSlaveN', HdmiFifoMasterSlaveN, 1);
  CheckConstant('HdmiFifoRecenter', HdmiFifoRecenter, 64);
  CheckConstant('HdmiFifoRecenterDone', HdmiFifoRecenterDone, 16384);
  CheckConstant('HdmiFifoValidWriteMask', HdmiFifoValidWriteMask, 61439);
  CheckConstant('HdmiHotplugConnected', HdmiHotplugConnected, 1);
  CheckConstant('HdmiScramblerEnable', HdmiScramblerEnable, 1);
  CheckConstant('HdmiClockStopPixel', HdmiClockStopPixel, 2);
  CheckConstant('HdmiHorizontalAActiveMask', HdmiHorizontalAActiveMask, 16383);
  CheckConstant('HdmiHorizontalAHsyncPositive', HdmiHorizontalAHsyncPositive, 16384);
  CheckConstant('HdmiHorizontalAVsyncPositive', HdmiHorizontalAVsyncPositive, 32768);
  CheckConstant('HdmiHorizontalAFrontPorchMask', HdmiHorizontalAFrontPorchMask, 536805376);
  CheckConstant('HdmiHorizontalAFrontPorchShift', HdmiHorizontalAFrontPorchShift, 16);
  CheckConstant('HdmiHorizontalBSyncMask', HdmiHorizontalBSyncMask, 2047);
  CheckConstant('HdmiHorizontalBBackPorchMask', HdmiHorizontalBBackPorchMask, 134152192);
  CheckConstant('HdmiHorizontalBBackPorchShift', HdmiHorizontalBBackPorchShift, 16);
  CheckConstant('HdmiVerticalAActiveMask', HdmiVerticalAActiveMask, 8191);
  CheckConstant('HdmiVerticalAFrontPorchMask', HdmiVerticalAFrontPorchMask, 8323072);
  CheckConstant('HdmiVerticalAFrontPorchShift', HdmiVerticalAFrontPorchShift, 16);
  CheckConstant('HdmiVerticalASyncMask', HdmiVerticalASyncMask, 520093696);
  CheckConstant('HdmiVerticalASyncShift', HdmiVerticalASyncShift, 24);
  CheckConstant('HdmiVerticalBBackPorchMask', HdmiVerticalBBackPorchMask, 511);
  CheckConstant('HdmiVerticalBSyncOffsetMask', HdmiVerticalBSyncOffsetMask, 1073676288);
  CheckConstant('HdmiVerticalBSyncOffsetShift', HdmiVerticalBSyncOffsetShift, 16);
  CheckConstant('HdmiDeepColorDepthMask', HdmiDeepColorDepthMask, 15);
  CheckConstant('HdmiDeepColorPackPhaseMask', HdmiDeepColorPackPhaseMask, 1792);
  CheckConstant('HdmiDeepColorPackPhaseShift', HdmiDeepColorPackPhaseShift, 8);
  CheckConstant('HdmiGcpEnable', HdmiGcpEnable, 2147483648);
  CheckConstant('HdmiGcpByte0ClearAvmute', HdmiGcpByte0ClearAvmute, 16);
  CheckConstant('HdmiGcpByte0Mask', HdmiGcpByte0Mask, 255);
  CheckConstant('HdmiGcpByte1Mask', HdmiGcpByte1Mask, 65280);
  CheckConstant('HdmiGcpByte1Shift', HdmiGcpByte1Shift, 8);
  CheckConstant('HdmiMiscPixelRepeatMask', HdmiMiscPixelRepeatMask, 15);
  CheckConstant('HdmiCscEnable', HdmiCscEnable, 4);
  CheckConstant('HdmiCscModeMask', HdmiCscModeMask, 3);
  CheckConstant('HdmiCscModeCustom', HdmiCscModeCustom, 3);
  CheckConstant('PhyPowerupBandgap', PhyPowerupBandgap, 256);
  CheckConstant('PhyPowerupLdo', PhyPowerupLdo, 128);
  CheckConstant('PhyPowerupBias', PhyPowerupBias, 64);
  CheckConstant('PhyPowerupTxClock', PhyPowerupTxClock, 8);
  CheckConstant('PhyPowerupTx2', PhyPowerupTx2, 4);
  CheckConstant('PhyPowerupTx1', PhyPowerupTx1, 2);
  CheckConstant('PhyPowerupTx0', PhyPowerupTx0, 1);
  CheckConstant('PhyReferenceClockCmos', PhyReferenceClockCmos, 8192);
  CheckConstant('PhyReferenceFrequencyMask', PhyReferenceFrequencyMask, 1023);
  CheckConstant('PhyPostDividerClock0SelectMask', PhyPostDividerClock0SelectMask, 12);
  CheckConstant('PhyPostDividerKdivMask', PhyPostDividerKdivMask, 3);
  CheckConstant('PhyVcoDividerEnable', PhyVcoDividerEnable, 1024);
  CheckConstant('PhyVcoDividerMask', PhyVcoDividerMask, 1023);
  CheckConstant('PhyPllConfigPdivMask', PhyPllConfigPdivMask, 15);
  CheckConstant('PhyPllResetB', PhyPllResetB, 1);
  CheckConstant('PhyPllPowerup', PhyPllPowerup, 1);
  CheckConstant('RateManagerOffsetOnly', RateManagerOffsetOnly, 2147483648);
  CheckConstant('RateManagerOffsetMask', RateManagerOffsetMask, 2147483647);
  CheckConstant('PhyOscillatorHertz', PhyOscillatorHertz, 54000000);
  CheckConstant('PhyVcoMinimumHertz', PhyVcoMinimumHertz, 8000000000);
  CheckConstant('PhyVcoMaximumHertz', PhyVcoMaximumHertz, 12000000000);
  CheckConstant('HdmiDvpControl', HdmiDvpControl, 131072);
  CheckConstant('HdmiFifoControl', HdmiFifoControl, 65660);
  CheckConstant('HdmiAudioPacketConfig', HdmiAudioPacketConfig, 65728);
  CheckConstant('HdmiRamPacketConfig', HdmiRamPacketConfig, 65732);
  CheckConstant('HdmiRamPacketStatus', HdmiRamPacketStatus, 65740);
  CheckConstant('HdmiSchedulerControl', HdmiSchedulerControl, 65768);
  CheckConstant('HdmiHorizontalA', HdmiHorizontalA, 65772);
  CheckConstant('HdmiHorizontalB', HdmiHorizontalB, 65776);
  CheckConstant('HdmiVerticalA0', HdmiVerticalA0, 65780);
  CheckConstant('HdmiVerticalB0', HdmiVerticalB0, 65784);
  CheckConstant('HdmiVerticalA1', HdmiVerticalA1, 65792);
  CheckConstant('HdmiVerticalB1', HdmiVerticalB1, 65796);
  CheckConstant('HdmiMiscControl', HdmiMiscControl, 65812);
  CheckConstant('HdmiDeepColorConfig1', HdmiDeepColorConfig1, 65932);
  CheckConstant('HdmiGcpConfig', HdmiGcpConfig, 65940);
  CheckConstant('HdmiGcpWord1', HdmiGcpWord1, 65944);
  CheckConstant('HdmiHotplug', HdmiHotplug, 65992);
  CheckConstant('HdmiScramblerControl', HdmiScramblerControl, 66020);
  CheckConstant('HdmiClockStop', HdmiClockStop, 327868);
  CheckConstant('HdmiVecInterfaceConfig', HdmiVecInterfaceConfig, 327920);
  CheckConstant('HdmiVecInterfaceXbar', HdmiVecInterfaceXbar, 327924);
  CheckConstant('HdmiPhyResetControl', HdmiPhyResetControl, 393216);
  CheckConstant('HdmiPhyPowerupControl', HdmiPhyPowerupControl, 393220);
  CheckConstant('HdmiPhyControl0', HdmiPhyControl0, 393224);
  CheckConstant('HdmiPhyControl1', HdmiPhyControl1, 393228);
  CheckConstant('HdmiPhyControl2', HdmiPhyControl2, 393232);
  CheckConstant('HdmiPhyControlClock', HdmiPhyControlClock, 393236);
  CheckConstant('HdmiPhyPllReferenceClock', HdmiPhyPllReferenceClock, 393244);
  CheckConstant('HdmiPhyPllPostDivider', HdmiPhyPllPostDivider, 393256);
  CheckConstant('HdmiPhyPllVcoClockDivider', HdmiPhyPllVcoClockDivider, 393260);
  CheckConstant('HdmiPhyPllConfig', HdmiPhyPllConfig, 393284);
  CheckConstant('HdmiPhyTmdsClockWordSelect', HdmiPhyTmdsClockWordSelect, 393300);
  CheckConstant('HdmiPhyPllMisc0', HdmiPhyPllMisc0, 393312);
  CheckConstant('HdmiPhyPllResetControl', HdmiPhyPllResetControl, 393616);
  CheckConstant('HdmiPhyPllPowerupControl', HdmiPhyPllPowerupControl, 393620);
  CheckConstant('HdmiRateManagerControl', HdmiRateManagerControl, 524288);
  CheckConstant('HdmiRateManagerOffset', HdmiRateManagerOffset, 524312);
  CheckConstant('HdmiRateManagerFormat', HdmiRateManagerFormat, 524316);
  CheckConstant('HdmiRamPacketStart', HdmiRamPacketStart, 458752);
  CheckConstant('HdmiCscControl', HdmiCscControl, 262144);
  CheckConstant('HdmiCsc12And11', HdmiCsc12And11, 262148);
  CheckConstant('HdmiCsc14And13', HdmiCsc14And13, 262152);
  CheckConstant('HdmiCsc22And21', HdmiCsc22And21, 262156);
  CheckConstant('HdmiCsc24And23', HdmiCsc24And23, 262160);
  CheckConstant('HdmiCsc32And31', HdmiCsc32And31, 262164);
  CheckConstant('HdmiCsc34And33', HdmiCsc34And33, 262168);
  CheckConstant('HdmiCscChannelControl', HdmiCscChannelControl, 262188);
  CheckConstant('HdmiVideoControlPort0', HdmiVideoControlPort0, 131140);
  CheckConstant('HdmiVideoControlPort1', HdmiVideoControlPort1, 131144);
end;

const
  LinuxPhy25175000Count = 26;
  LinuxPhy25175000: array[0..25] of TRegisterWrite = (
    (Register: $00060000; Value: $00000000),
    (Register: $00060004; Value: $00000000),
    (Register: $00060060; Value: $810C6000),
    (Register: $00060064; Value: $00B8C451),
    (Register: $00060068; Value: $46402E31),
    (Register: $0006006C; Value: $00B8C005),
    (Register: $00060070; Value: $42410261),
    (Register: $00060074; Value: $CC021001),
    (Register: $00060078; Value: $C8301C80),
    (Register: $0006007C; Value: $B0804444),
    (Register: $00060080; Value: $F80F8000),
    (Register: $0006001C; Value: $00002036),
    (Register: $00060000; Value: $0000007F),
    (Register: $00080018; Value: $96BA38E3),
    (Register: $0006002C; Value: $00000427),
    (Register: $00060044; Value: $00000000),
    (Register: $00060028; Value: $00000009),
    (Register: $00060008; Value: $80828700),
    (Register: $0006000C; Value: $80828700),
    (Register: $00060010; Value: $80828700),
    (Register: $00060014; Value: $80828700),
    (Register: $00060054; Value: $00000000),
    (Register: $00060004; Value: $000001CF),
    (Register: $00060194; Value: $00000001),
    (Register: $00060190; Value: $00000000),
    (Register: $00060190; Value: $00000001));
  LinuxPhy74250000Count = 26;
  LinuxPhy74250000: array[0..25] of TRegisterWrite = (
    (Register: $00060000; Value: $00000000),
    (Register: $00060004; Value: $00000000),
    (Register: $00060060; Value: $810C6000),
    (Register: $00060064; Value: $00B8C451),
    (Register: $00060068; Value: $46402E31),
    (Register: $0006006C; Value: $00B8C005),
    (Register: $00060070; Value: $42410261),
    (Register: $00060074; Value: $CC021001),
    (Register: $00060078; Value: $C8301C80),
    (Register: $0006007C; Value: $B0804444),
    (Register: $00060080; Value: $F80F8000),
    (Register: $0006001C; Value: $00002036),
    (Register: $00060000; Value: $0000007F),
    (Register: $00080018; Value: $96580000),
    (Register: $0006002C; Value: $0000040D),
    (Register: $00060044; Value: $00000000),
    (Register: $00060028; Value: $00000009),
    (Register: $00060008; Value: $80828700),
    (Register: $0006000C; Value: $80828700),
    (Register: $00060010; Value: $80828700),
    (Register: $00060014; Value: $80828700),
    (Register: $00060054; Value: $00000000),
    (Register: $00060004; Value: $000001CF),
    (Register: $00060194; Value: $00000001),
    (Register: $00060190; Value: $00000000),
    (Register: $00060190; Value: $00000001));
  LinuxPhy148500000Count = 26;
  LinuxPhy148500000: array[0..25] of TRegisterWrite = (
    (Register: $00060000; Value: $00000000),
    (Register: $00060004; Value: $00000000),
    (Register: $00060060; Value: $810C6000),
    (Register: $00060064; Value: $00B8C451),
    (Register: $00060068; Value: $46402E31),
    (Register: $0006006C; Value: $00B8C005),
    (Register: $00060070; Value: $42410261),
    (Register: $00060074; Value: $CC021001),
    (Register: $00060078; Value: $C8301C80),
    (Register: $0006007C; Value: $B0804444),
    (Register: $00060080; Value: $F80F8000),
    (Register: $0006001C; Value: $00002036),
    (Register: $00060000; Value: $0000007F),
    (Register: $00080018; Value: $98100000),
    (Register: $0006002C; Value: $00000407),
    (Register: $00060044; Value: $00000000),
    (Register: $00060028; Value: $00000009),
    (Register: $00060008; Value: $80828700),
    (Register: $0006000C; Value: $80828700),
    (Register: $00060010; Value: $80828700),
    (Register: $00060014; Value: $80828700),
    (Register: $00060054; Value: $00000000),
    (Register: $00060004; Value: $000001CF),
    (Register: $00060194; Value: $00000001),
    (Register: $00060190; Value: $00000000),
    (Register: $00060190; Value: $00000001));
  LinuxPhy222000000Count = 26;
  LinuxPhy222000000: array[0..25] of TRegisterWrite = (
    (Register: $00060000; Value: $00000000),
    (Register: $00060004; Value: $00000000),
    (Register: $00060060; Value: $810C6000),
    (Register: $00060064; Value: $00B8C451),
    (Register: $00060068; Value: $46402E31),
    (Register: $0006006C; Value: $00B8C005),
    (Register: $00060070; Value: $42410261),
    (Register: $00060074; Value: $CC021001),
    (Register: $00060078; Value: $C8301C80),
    (Register: $0006007C; Value: $B0804444),
    (Register: $00060080; Value: $F80F8000),
    (Register: $0006001C; Value: $00002036),
    (Register: $00060000; Value: $0000007F),
    (Register: $00080018; Value: $948E38E3),
    (Register: $0006002C; Value: $00000404),
    (Register: $00060044; Value: $00000000),
    (Register: $00060028; Value: $00000009),
    (Register: $00060008; Value: $80828700),
    (Register: $0006000C; Value: $80828700),
    (Register: $00060010; Value: $80828700),
    (Register: $00060014; Value: $80828700),
    (Register: $00060054; Value: $00000000),
    (Register: $00060004; Value: $000001CF),
    (Register: $00060194; Value: $00000001),
    (Register: $00060190; Value: $00000000),
    (Register: $00060190; Value: $00000001));
  LinuxPhy222000001Count = 26;
  LinuxPhy222000001: array[0..25] of TRegisterWrite = (
    (Register: $00060000; Value: $00000000),
    (Register: $00060004; Value: $00000000),
    (Register: $00060060; Value: $810C6000),
    (Register: $00060064; Value: $00B8C451),
    (Register: $00060068; Value: $46402E31),
    (Register: $0006006C; Value: $00B8C005),
    (Register: $00060070; Value: $42410261),
    (Register: $00060074; Value: $CC021001),
    (Register: $00060078; Value: $C8301C80),
    (Register: $0006007C; Value: $B0804444),
    (Register: $00060080; Value: $F80F8000),
    (Register: $0006001C; Value: $00002036),
    (Register: $00060000; Value: $0000007F),
    (Register: $00080018; Value: $948E38E5),
    (Register: $0006002C; Value: $00000404),
    (Register: $00060044; Value: $00000000),
    (Register: $00060028; Value: $00000009),
    (Register: $00060008; Value: $C0870000),
    (Register: $0006000C; Value: $C0870000),
    (Register: $00060010; Value: $C0870000),
    (Register: $00060014; Value: $C0870800),
    (Register: $00060054; Value: $00000000),
    (Register: $00060004; Value: $000001CF),
    (Register: $00060194; Value: $00000001),
    (Register: $00060190; Value: $00000000),
    (Register: $00060190; Value: $00000001));
  LinuxPhy297000000Count = 26;
  LinuxPhy297000000: array[0..25] of TRegisterWrite = (
    (Register: $00060000; Value: $00000000),
    (Register: $00060004; Value: $00000000),
    (Register: $00060060; Value: $810C6000),
    (Register: $00060064; Value: $00B8C451),
    (Register: $00060068; Value: $46402E31),
    (Register: $0006006C; Value: $00B8C005),
    (Register: $00060070; Value: $42410261),
    (Register: $00060074; Value: $CC021001),
    (Register: $00060078; Value: $C8301C80),
    (Register: $0006007C; Value: $B0804444),
    (Register: $00060080; Value: $F80F8000),
    (Register: $0006001C; Value: $00002036),
    (Register: $00060000; Value: $0000007F),
    (Register: $00080018; Value: $94A00000),
    (Register: $0006002C; Value: $00000403),
    (Register: $00060044; Value: $00000000),
    (Register: $00060028; Value: $00000009),
    (Register: $00060008; Value: $C0870000),
    (Register: $0006000C; Value: $C0870000),
    (Register: $00060010; Value: $C0870000),
    (Register: $00060014; Value: $C0870800),
    (Register: $00060054; Value: $00000000),
    (Register: $00060004; Value: $000001CF),
    (Register: $00060194; Value: $00000001),
    (Register: $00060190; Value: $00000000),
    (Register: $00060190; Value: $00000001));
  LinuxPhy297000001Count = 26;
  LinuxPhy297000001: array[0..25] of TRegisterWrite = (
    (Register: $00060000; Value: $00000000),
    (Register: $00060004; Value: $00000000),
    (Register: $00060060; Value: $810C6000),
    (Register: $00060064; Value: $00B8C451),
    (Register: $00060068; Value: $46402E31),
    (Register: $0006006C; Value: $00B8C005),
    (Register: $00060070; Value: $42410261),
    (Register: $00060074; Value: $CC021001),
    (Register: $00060078; Value: $C8301C80),
    (Register: $0006007C; Value: $B0804444),
    (Register: $00060080; Value: $F80F8000),
    (Register: $0006001C; Value: $00002036),
    (Register: $00060000; Value: $0000007F),
    (Register: $00080018; Value: $94A00001),
    (Register: $0006002C; Value: $00000403),
    (Register: $00060044; Value: $00000000),
    (Register: $00060028; Value: $00000009),
    (Register: $00060008; Value: $848F8700),
    (Register: $0006000C; Value: $848F8700),
    (Register: $00060010; Value: $848F8700),
    (Register: $00060014; Value: $849F8F00),
    (Register: $00060054; Value: $00000000),
    (Register: $00060004; Value: $000001CF),
    (Register: $00060194; Value: $00000001),
    (Register: $00060190; Value: $00000000),
    (Register: $00060190; Value: $00000001));
  LinuxPhy340000000Count = 26;
  LinuxPhy340000000: array[0..25] of TRegisterWrite = (
    (Register: $00060000; Value: $00000000),
    (Register: $00060004; Value: $00000000),
    (Register: $00060060; Value: $810C6000),
    (Register: $00060064; Value: $00B8C451),
    (Register: $00060068; Value: $46402E31),
    (Register: $0006006C; Value: $00B8C005),
    (Register: $00060070; Value: $42410261),
    (Register: $00060074; Value: $CC021001),
    (Register: $00060078; Value: $C8301C80),
    (Register: $0006007C; Value: $B0804444),
    (Register: $00060080; Value: $F80F8000),
    (Register: $0006001C; Value: $00002036),
    (Register: $00060000; Value: $0000007F),
    (Register: $00080018; Value: $979C71C7),
    (Register: $0006002C; Value: $00000403),
    (Register: $00060044; Value: $00000000),
    (Register: $00060028; Value: $00000009),
    (Register: $00060008; Value: $848F8700),
    (Register: $0006000C; Value: $848F8700),
    (Register: $00060010; Value: $848F8700),
    (Register: $00060014; Value: $849F8F00),
    (Register: $00060054; Value: $00000003),
    (Register: $00060004; Value: $000001CF),
    (Register: $00060194; Value: $00000001),
    (Register: $00060190; Value: $00000000),
    (Register: $00060190; Value: $00000001));
  LinuxPhy594000000Count = 26;
  LinuxPhy594000000: array[0..25] of TRegisterWrite = (
    (Register: $00060000; Value: $00000000),
    (Register: $00060004; Value: $00000000),
    (Register: $00060060; Value: $810C6000),
    (Register: $00060064; Value: $00B8C451),
    (Register: $00060068; Value: $46402E31),
    (Register: $0006006C; Value: $00B8C005),
    (Register: $00060070; Value: $42410261),
    (Register: $00060074; Value: $CC021001),
    (Register: $00060078; Value: $C8301C80),
    (Register: $0006007C; Value: $B0804444),
    (Register: $00060080; Value: $F80F8000),
    (Register: $0006001C; Value: $00002036),
    (Register: $00060000; Value: $0000007F),
    (Register: $00080018; Value: $9B800000),
    (Register: $0006002C; Value: $00000402),
    (Register: $00060044; Value: $00000000),
    (Register: $00060028; Value: $00000009),
    (Register: $00060008; Value: $848F8700),
    (Register: $0006000C; Value: $848F8700),
    (Register: $00060010; Value: $848F8700),
    (Register: $00060014; Value: $849F8F00),
    (Register: $00060054; Value: $00000003),
    (Register: $00060004; Value: $000001CF),
    (Register: $00060194; Value: $00000001),
    (Register: $00060190; Value: $00000000),
    (Register: $00060190; Value: $00000001));
  LinuxPhy600000000Count = 26;
  LinuxPhy600000000: array[0..25] of TRegisterWrite = (
    (Register: $00060000; Value: $00000000),
    (Register: $00060004; Value: $00000000),
    (Register: $00060060; Value: $810C6000),
    (Register: $00060064; Value: $00B8C451),
    (Register: $00060068; Value: $46402E31),
    (Register: $0006006C; Value: $00B8C005),
    (Register: $00060070; Value: $42410261),
    (Register: $00060074; Value: $CC021001),
    (Register: $00060078; Value: $C8301C80),
    (Register: $0006007C; Value: $B0804444),
    (Register: $00060080; Value: $F80F8000),
    (Register: $0006001C; Value: $00002036),
    (Register: $00060000; Value: $0000007F),
    (Register: $00080018; Value: $9BC71C71),
    (Register: $0006002C; Value: $00000402),
    (Register: $00060044; Value: $00000000),
    (Register: $00060028; Value: $00000009),
    (Register: $00060008; Value: $848F8700),
    (Register: $0006000C; Value: $848F8700),
    (Register: $00060010; Value: $848F8700),
    (Register: $00060014; Value: $849F8F00),
    (Register: $00060054; Value: $00000003),
    (Register: $00060004; Value: $000001CF),
    (Register: $00060194; Value: $00000001),
    (Register: $00060190; Value: $00000000),
    (Register: $00060190; Value: $00000001));
  LinuxPhyDisableCount = 2;
  LinuxPhyDisable: array[0..1] of TRegisterWrite = (
    (Register: $00060000; Value: $00000000),
    (Register: $00060004; Value: $00000000));
  LinuxTimingsVga8Count = 11;
  LinuxTimingsVga8: array[0..10] of TRegisterWrite = (
    (Register: $000100EC; Value: $00100280),
    (Register: $000100F0; Value: $00300060),
    (Register: $000100F4; Value: $020A01E0),
    (Register: $00010100; Value: $020A01E0),
    (Register: $000100F8; Value: $00000021),
    (Register: $00010104; Value: $01900021),
    (Register: $0001018C; Value: $00000200),
    (Register: $00010198; Value: $00000010),
    (Register: $00010194; Value: $80000000),
    (Register: $00010114; Value: $00000000),
    (Register: $000500BC; Value: $00000000));
  LinuxTimingsVga10Count = 11;
  LinuxTimingsVga10: array[0..10] of TRegisterWrite = (
    (Register: $000100EC; Value: $00100280),
    (Register: $000100F0; Value: $00300060),
    (Register: $000100F4; Value: $020A01E0),
    (Register: $00010100; Value: $020A01E0),
    (Register: $000100F8; Value: $00000021),
    (Register: $00010104; Value: $01900021),
    (Register: $0001018C; Value: $00000205),
    (Register: $00010198; Value: $00000510),
    (Register: $00010194; Value: $80000000),
    (Register: $00010114; Value: $00000000),
    (Register: $000500BC; Value: $00000000));
  LinuxTimingsVga12Count = 11;
  LinuxTimingsVga12: array[0..10] of TRegisterWrite = (
    (Register: $000100EC; Value: $00100280),
    (Register: $000100F0; Value: $00300060),
    (Register: $000100F4; Value: $020A01E0),
    (Register: $00010100; Value: $020A01E0),
    (Register: $000100F8; Value: $00000021),
    (Register: $00010104; Value: $01900021),
    (Register: $0001018C; Value: $00000206),
    (Register: $00010198; Value: $00000610),
    (Register: $00010194; Value: $80000000),
    (Register: $00010114; Value: $00000000),
    (Register: $000500BC; Value: $00000000));
  LinuxPixelValveVgaCount = 11;
  LinuxPixelValveVga: array[0..10] of TRegisterWrite = (
    (Register: $0A000000; Value: $00000000),
    (Register: $0A000000; Value: $00000002),
    (Register: $0A00000C; Value: $00300060),
    (Register: $0A000010; Value: $00100280),
    (Register: $0A000004; Value: $20000002),
    (Register: $0A000008; Value: $00000000),
    (Register: $0A000014; Value: $00210002),
    (Register: $0A000018; Value: $000A01E0),
    (Register: $0A000034; Value: $00000020),
    (Register: $0A000094; Value: $00000111),
    (Register: $0A000000; Value: $00177006));
  LinuxHvsChannelCVga0Count = 3;
  LinuxHvsChannelCVga0: array[0..2] of TRegisterWrite = (
    (Register: $09000030; Value: $40000000),
    (Register: $09000034; Value: $00000000),
    (Register: $09000030; Value: $827F01DF));
  LinuxHvsChannelCVga1Count = 3;
  LinuxHvsChannelCVga1: array[0..2] of TRegisterWrite = (
    (Register: $09000050; Value: $40000000),
    (Register: $09000054; Value: $00000000),
    (Register: $09000050; Value: $827F01DF));
  LinuxHvsChannelDVga0Count = 3;
  LinuxHvsChannelDVga0: array[0..2] of TRegisterWrite = (
    (Register: $09000100; Value: $40000000),
    (Register: $09000104; Value: $00000000),
    (Register: $09000100; Value: $827F01DF));
  LinuxHvsChannelDVga1Count = 3;
  LinuxHvsChannelDVga1: array[0..2] of TRegisterWrite = (
    (Register: $09000140; Value: $40000000),
    (Register: $09000144; Value: $00000000),
    (Register: $09000140; Value: $827F01DF));
  LinuxTimingsHd7208Count = 11;
  LinuxTimingsHd7208: array[0..10] of TRegisterWrite = (
    (Register: $000100EC; Value: $006EC500),
    (Register: $000100F0; Value: $00DC0028),
    (Register: $000100F4; Value: $050502D0),
    (Register: $00010100; Value: $050502D0),
    (Register: $000100F8; Value: $00000014),
    (Register: $00010104; Value: $03390014),
    (Register: $0001018C; Value: $00000200),
    (Register: $00010198; Value: $00000010),
    (Register: $00010194; Value: $80000000),
    (Register: $00010114; Value: $00000000),
    (Register: $000500BC; Value: $00000000));
  LinuxTimingsHd72010Count = 11;
  LinuxTimingsHd72010: array[0..10] of TRegisterWrite = (
    (Register: $000100EC; Value: $006EC500),
    (Register: $000100F0; Value: $00DC0028),
    (Register: $000100F4; Value: $050502D0),
    (Register: $00010100; Value: $050502D0),
    (Register: $000100F8; Value: $00000014),
    (Register: $00010104; Value: $03390014),
    (Register: $0001018C; Value: $00000205),
    (Register: $00010198; Value: $00000510),
    (Register: $00010194; Value: $80000000),
    (Register: $00010114; Value: $00000000),
    (Register: $000500BC; Value: $00000000));
  LinuxTimingsHd72012Count = 11;
  LinuxTimingsHd72012: array[0..10] of TRegisterWrite = (
    (Register: $000100EC; Value: $006EC500),
    (Register: $000100F0; Value: $00DC0028),
    (Register: $000100F4; Value: $050502D0),
    (Register: $00010100; Value: $050502D0),
    (Register: $000100F8; Value: $00000014),
    (Register: $00010104; Value: $03390014),
    (Register: $0001018C; Value: $00000206),
    (Register: $00010198; Value: $00000610),
    (Register: $00010194; Value: $80000000),
    (Register: $00010114; Value: $00000000),
    (Register: $000500BC; Value: $00000000));
  LinuxPixelValveHd720Count = 11;
  LinuxPixelValveHd720: array[0..10] of TRegisterWrite = (
    (Register: $0A000000; Value: $00000000),
    (Register: $0A000000; Value: $00000002),
    (Register: $0A00000C; Value: $00DC0028),
    (Register: $0A000010; Value: $006E0500),
    (Register: $0A000004; Value: $20000002),
    (Register: $0A000008; Value: $00000000),
    (Register: $0A000014; Value: $00140005),
    (Register: $0A000018; Value: $000502D0),
    (Register: $0A000034; Value: $00000020),
    (Register: $0A000094; Value: $00000111),
    (Register: $0A000000; Value: $00177006));
  LinuxHvsChannelCHd7200Count = 3;
  LinuxHvsChannelCHd7200: array[0..2] of TRegisterWrite = (
    (Register: $09000030; Value: $40000000),
    (Register: $09000034; Value: $00000000),
    (Register: $09000030; Value: $84FF02CF));
  LinuxHvsChannelCHd7201Count = 3;
  LinuxHvsChannelCHd7201: array[0..2] of TRegisterWrite = (
    (Register: $09000050; Value: $40000000),
    (Register: $09000054; Value: $00000000),
    (Register: $09000050; Value: $84FF02CF));
  LinuxHvsChannelDHd7200Count = 3;
  LinuxHvsChannelDHd7200: array[0..2] of TRegisterWrite = (
    (Register: $09000100; Value: $40000000),
    (Register: $09000104; Value: $00000000),
    (Register: $09000100; Value: $84FF02CF));
  LinuxHvsChannelDHd7201Count = 3;
  LinuxHvsChannelDHd7201: array[0..2] of TRegisterWrite = (
    (Register: $09000140; Value: $40000000),
    (Register: $09000144; Value: $00000000),
    (Register: $09000140; Value: $84FF02CF));
  LinuxTimingsHd10808Count = 11;
  LinuxTimingsHd10808: array[0..10] of TRegisterWrite = (
    (Register: $000100EC; Value: $0058C780),
    (Register: $000100F0; Value: $0094002C),
    (Register: $000100F4; Value: $05040438),
    (Register: $00010100; Value: $05040438),
    (Register: $000100F8; Value: $00000024),
    (Register: $00010104; Value: $044C0024),
    (Register: $0001018C; Value: $00000200),
    (Register: $00010198; Value: $00000010),
    (Register: $00010194; Value: $80000000),
    (Register: $00010114; Value: $00000000),
    (Register: $000500BC; Value: $00000000));
  LinuxTimingsHd108010Count = 11;
  LinuxTimingsHd108010: array[0..10] of TRegisterWrite = (
    (Register: $000100EC; Value: $0058C780),
    (Register: $000100F0; Value: $0094002C),
    (Register: $000100F4; Value: $05040438),
    (Register: $00010100; Value: $05040438),
    (Register: $000100F8; Value: $00000024),
    (Register: $00010104; Value: $044C0024),
    (Register: $0001018C; Value: $00000205),
    (Register: $00010198; Value: $00000510),
    (Register: $00010194; Value: $80000000),
    (Register: $00010114; Value: $00000000),
    (Register: $000500BC; Value: $00000000));
  LinuxTimingsHd108012Count = 11;
  LinuxTimingsHd108012: array[0..10] of TRegisterWrite = (
    (Register: $000100EC; Value: $0058C780),
    (Register: $000100F0; Value: $0094002C),
    (Register: $000100F4; Value: $05040438),
    (Register: $00010100; Value: $05040438),
    (Register: $000100F8; Value: $00000024),
    (Register: $00010104; Value: $044C0024),
    (Register: $0001018C; Value: $00000206),
    (Register: $00010198; Value: $00000610),
    (Register: $00010194; Value: $80000000),
    (Register: $00010114; Value: $00000000),
    (Register: $000500BC; Value: $00000000));
  LinuxPixelValveHd1080Count = 11;
  LinuxPixelValveHd1080: array[0..10] of TRegisterWrite = (
    (Register: $0A000000; Value: $00000000),
    (Register: $0A000000; Value: $00000002),
    (Register: $0A00000C; Value: $0094002C),
    (Register: $0A000010; Value: $00580780),
    (Register: $0A000004; Value: $20000002),
    (Register: $0A000008; Value: $00000000),
    (Register: $0A000014; Value: $00240005),
    (Register: $0A000018; Value: $00040438),
    (Register: $0A000034; Value: $00000020),
    (Register: $0A000094; Value: $00000111),
    (Register: $0A000000; Value: $00177006));
  LinuxHvsChannelCHd10800Count = 3;
  LinuxHvsChannelCHd10800: array[0..2] of TRegisterWrite = (
    (Register: $09000030; Value: $40000000),
    (Register: $09000034; Value: $00000000),
    (Register: $09000030; Value: $877F0437));
  LinuxHvsChannelCHd10801Count = 3;
  LinuxHvsChannelCHd10801: array[0..2] of TRegisterWrite = (
    (Register: $09000050; Value: $40000000),
    (Register: $09000054; Value: $00000000),
    (Register: $09000050; Value: $877F0437));
  LinuxHvsChannelDHd10800Count = 3;
  LinuxHvsChannelDHd10800: array[0..2] of TRegisterWrite = (
    (Register: $09000100; Value: $40000000),
    (Register: $09000104; Value: $00000000),
    (Register: $09000100; Value: $877F0437));
  LinuxHvsChannelDHd10801Count = 3;
  LinuxHvsChannelDHd10801: array[0..2] of TRegisterWrite = (
    (Register: $09000140; Value: $40000000),
    (Register: $09000144; Value: $00000000),
    (Register: $09000140; Value: $877F0437));
  LinuxTimingsHd1080Interlaced8Count = 11;
  LinuxTimingsHd1080Interlaced8: array[0..10] of TRegisterWrite = (
    (Register: $000100EC; Value: $0058C780),
    (Register: $000100F0; Value: $0094002C),
    (Register: $000100F4; Value: $0502021C),
    (Register: $00010100; Value: $0502021C),
    (Register: $000100F8; Value: $0000000F),
    (Register: $00010104; Value: $044C0010),
    (Register: $0001018C; Value: $00000200),
    (Register: $00010198; Value: $00000010),
    (Register: $00010194; Value: $80000000),
    (Register: $00010114; Value: $00000000),
    (Register: $000500BC; Value: $00000000));
  LinuxTimingsHd1080Interlaced10Count = 11;
  LinuxTimingsHd1080Interlaced10: array[0..10] of TRegisterWrite = (
    (Register: $000100EC; Value: $0058C780),
    (Register: $000100F0; Value: $0094002C),
    (Register: $000100F4; Value: $0502021C),
    (Register: $00010100; Value: $0502021C),
    (Register: $000100F8; Value: $0000000F),
    (Register: $00010104; Value: $044C0010),
    (Register: $0001018C; Value: $00000205),
    (Register: $00010198; Value: $00000510),
    (Register: $00010194; Value: $80000000),
    (Register: $00010114; Value: $00000000),
    (Register: $000500BC; Value: $00000000));
  LinuxTimingsHd1080Interlaced12Count = 11;
  LinuxTimingsHd1080Interlaced12: array[0..10] of TRegisterWrite = (
    (Register: $000100EC; Value: $0058C780),
    (Register: $000100F0; Value: $0094002C),
    (Register: $000100F4; Value: $0502021C),
    (Register: $00010100; Value: $0502021C),
    (Register: $000100F8; Value: $0000000F),
    (Register: $00010104; Value: $044C0010),
    (Register: $0001018C; Value: $00000206),
    (Register: $00010198; Value: $00000610),
    (Register: $00010194; Value: $80000000),
    (Register: $00010114; Value: $00000000),
    (Register: $000500BC; Value: $00000000));
  LinuxPixelValveHd1080InterlacedCount = 13;
  LinuxPixelValveHd1080Interlaced: array[0..12] of TRegisterWrite = (
    (Register: $0A000000; Value: $00000000),
    (Register: $0A000000; Value: $00000002),
    (Register: $0A00000C; Value: $0094002C),
    (Register: $0A000010; Value: $00580780),
    (Register: $0A00001C; Value: $000F0005),
    (Register: $0A000020; Value: $0002021C),
    (Register: $0A000004; Value: $20011312),
    (Register: $0A000008; Value: $00000000),
    (Register: $0A000014; Value: $00100005),
    (Register: $0A000018; Value: $0002021C),
    (Register: $0A000034; Value: $00000020),
    (Register: $0A000094; Value: $00000111),
    (Register: $0A000000; Value: $00177006));
  LinuxHvsChannelCHd1080Interlaced0Count = 3;
  LinuxHvsChannelCHd1080Interlaced0: array[0..2] of TRegisterWrite = (
    (Register: $09000030; Value: $40000000),
    (Register: $09000034; Value: $00000001),
    (Register: $09000030; Value: $877F0437));
  LinuxHvsChannelCHd1080Interlaced1Count = 3;
  LinuxHvsChannelCHd1080Interlaced1: array[0..2] of TRegisterWrite = (
    (Register: $09000050; Value: $40000000),
    (Register: $09000054; Value: $00000001),
    (Register: $09000050; Value: $877F0437));
  LinuxHvsChannelDHd1080Interlaced0Count = 3;
  LinuxHvsChannelDHd1080Interlaced0: array[0..2] of TRegisterWrite = (
    (Register: $09000100; Value: $40000000),
    (Register: $09000104; Value: $00000001),
    (Register: $09000100; Value: $877F0437));
  LinuxHvsChannelDHd1080Interlaced1Count = 3;
  LinuxHvsChannelDHd1080Interlaced1: array[0..2] of TRegisterWrite = (
    (Register: $09000140; Value: $40000000),
    (Register: $09000144; Value: $00000001),
    (Register: $09000140; Value: $877F0437));
  LinuxTimingsSd480Interlaced8Count = 11;
  LinuxTimingsSd480Interlaced8: array[0..10] of TRegisterWrite = (
    (Register: $000100EC; Value: $004C0B40),
    (Register: $000100F0; Value: $00E400F8),
    (Register: $000100F4; Value: $030400F0),
    (Register: $00010100; Value: $030400F0),
    (Register: $000100F8; Value: $0000000F),
    (Register: $00010104; Value: $06B40010),
    (Register: $0001018C; Value: $00000200),
    (Register: $00010198; Value: $00000010),
    (Register: $00010194; Value: $80000000),
    (Register: $00010114; Value: $00000001),
    (Register: $000500BC; Value: $00000000));
  LinuxTimingsSd480Interlaced10Count = 11;
  LinuxTimingsSd480Interlaced10: array[0..10] of TRegisterWrite = (
    (Register: $000100EC; Value: $004C0B40),
    (Register: $000100F0; Value: $00E400F8),
    (Register: $000100F4; Value: $030400F0),
    (Register: $00010100; Value: $030400F0),
    (Register: $000100F8; Value: $0000000F),
    (Register: $00010104; Value: $06B40010),
    (Register: $0001018C; Value: $00000205),
    (Register: $00010198; Value: $00000510),
    (Register: $00010194; Value: $80000000),
    (Register: $00010114; Value: $00000001),
    (Register: $000500BC; Value: $00000000));
  LinuxTimingsSd480Interlaced12Count = 11;
  LinuxTimingsSd480Interlaced12: array[0..10] of TRegisterWrite = (
    (Register: $000100EC; Value: $004C0B40),
    (Register: $000100F0; Value: $00E400F8),
    (Register: $000100F4; Value: $030400F0),
    (Register: $00010100; Value: $030400F0),
    (Register: $000100F8; Value: $0000000F),
    (Register: $00010104; Value: $06B40010),
    (Register: $0001018C; Value: $00000206),
    (Register: $00010198; Value: $00000610),
    (Register: $00010194; Value: $80000000),
    (Register: $00010114; Value: $00000001),
    (Register: $000500BC; Value: $00000000));
  LinuxPixelValveSd480InterlacedCount = 13;
  LinuxPixelValveSd480Interlaced: array[0..12] of TRegisterWrite = (
    (Register: $0A000000; Value: $00000000),
    (Register: $0A000000; Value: $00000002),
    (Register: $0A00000C; Value: $0072007C),
    (Register: $0A000010; Value: $002605A0),
    (Register: $0A00001C; Value: $000F0003),
    (Register: $0A000020; Value: $000400F0),
    (Register: $0A000004; Value: $2000D692),
    (Register: $0A000008; Value: $00000000),
    (Register: $0A000014; Value: $00100003),
    (Register: $0A000018; Value: $000400F0),
    (Register: $0A000034; Value: $00000020),
    (Register: $0A000094; Value: $00000111),
    (Register: $0A000000; Value: $00177006));
  LinuxHvsChannelCSd480Interlaced0Count = 3;
  LinuxHvsChannelCSd480Interlaced0: array[0..2] of TRegisterWrite = (
    (Register: $09000030; Value: $40000000),
    (Register: $09000034; Value: $00000001),
    (Register: $09000030; Value: $859F01DF));
  LinuxHvsChannelCSd480Interlaced1Count = 3;
  LinuxHvsChannelCSd480Interlaced1: array[0..2] of TRegisterWrite = (
    (Register: $09000050; Value: $40000000),
    (Register: $09000054; Value: $00000001),
    (Register: $09000050; Value: $859F01DF));
  LinuxHvsChannelDSd480Interlaced0Count = 3;
  LinuxHvsChannelDSd480Interlaced0: array[0..2] of TRegisterWrite = (
    (Register: $09000100; Value: $40000000),
    (Register: $09000104; Value: $00000001),
    (Register: $09000100; Value: $859F01DF));
  LinuxHvsChannelDSd480Interlaced1Count = 3;
  LinuxHvsChannelDSd480Interlaced1: array[0..2] of TRegisterWrite = (
    (Register: $09000140; Value: $40000000),
    (Register: $09000144; Value: $00000001),
    (Register: $09000140; Value: $859F01DF));
  LinuxTimingsUhd21608Count = 11;
  LinuxTimingsUhd21608: array[0..10] of TRegisterWrite = (
    (Register: $000100EC; Value: $00B0CF00),
    (Register: $000100F0; Value: $01280058),
    (Register: $000100F4; Value: $0A080870),
    (Register: $00010100; Value: $0A080870),
    (Register: $000100F8; Value: $00000048),
    (Register: $00010104; Value: $08980048),
    (Register: $0001018C; Value: $00000200),
    (Register: $00010198; Value: $00000010),
    (Register: $00010194; Value: $80000000),
    (Register: $00010114; Value: $00000000),
    (Register: $000500BC; Value: $00000000));
  LinuxTimingsUhd216010Count = 11;
  LinuxTimingsUhd216010: array[0..10] of TRegisterWrite = (
    (Register: $000100EC; Value: $00B0CF00),
    (Register: $000100F0; Value: $01280058),
    (Register: $000100F4; Value: $0A080870),
    (Register: $00010100; Value: $0A080870),
    (Register: $000100F8; Value: $00000048),
    (Register: $00010104; Value: $08980048),
    (Register: $0001018C; Value: $00000205),
    (Register: $00010198; Value: $00000510),
    (Register: $00010194; Value: $80000000),
    (Register: $00010114; Value: $00000000),
    (Register: $000500BC; Value: $00000000));
  LinuxTimingsUhd216012Count = 11;
  LinuxTimingsUhd216012: array[0..10] of TRegisterWrite = (
    (Register: $000100EC; Value: $00B0CF00),
    (Register: $000100F0; Value: $01280058),
    (Register: $000100F4; Value: $0A080870),
    (Register: $00010100; Value: $0A080870),
    (Register: $000100F8; Value: $00000048),
    (Register: $00010104; Value: $08980048),
    (Register: $0001018C; Value: $00000206),
    (Register: $00010198; Value: $00000610),
    (Register: $00010194; Value: $80000000),
    (Register: $00010114; Value: $00000000),
    (Register: $000500BC; Value: $00000000));
  LinuxPixelValveUhd2160Count = 11;
  LinuxPixelValveUhd2160: array[0..10] of TRegisterWrite = (
    (Register: $0A000000; Value: $00000000),
    (Register: $0A000000; Value: $00000002),
    (Register: $0A00000C; Value: $01280058),
    (Register: $0A000010; Value: $00B00F00),
    (Register: $0A000004; Value: $20000002),
    (Register: $0A000008; Value: $00000000),
    (Register: $0A000014; Value: $0048000A),
    (Register: $0A000018; Value: $00080870),
    (Register: $0A000034; Value: $00000020),
    (Register: $0A000094; Value: $00000111),
    (Register: $0A000000; Value: $00177006));
  LinuxHvsChannelCUhd21600Count = 3;
  LinuxHvsChannelCUhd21600: array[0..2] of TRegisterWrite = (
    (Register: $09000030; Value: $40000000),
    (Register: $09000034; Value: $00000000),
    (Register: $09000030; Value: $8EFF086F));
  LinuxHvsChannelCUhd21601Count = 3;
  LinuxHvsChannelCUhd21601: array[0..2] of TRegisterWrite = (
    (Register: $09000050; Value: $40000000),
    (Register: $09000054; Value: $00000000),
    (Register: $09000050; Value: $8EFF086F));
  LinuxHvsChannelDUhd21600Count = 3;
  LinuxHvsChannelDUhd21600: array[0..2] of TRegisterWrite = (
    (Register: $09000100; Value: $40000000),
    (Register: $09000104; Value: $00000000),
    (Register: $09000100; Value: $8EFF086F));
  LinuxHvsChannelDUhd21601Count = 3;
  LinuxHvsChannelDUhd21601: array[0..2] of TRegisterWrite = (
    (Register: $09000140; Value: $40000000),
    (Register: $09000144; Value: $00000000),
    (Register: $09000140; Value: $8EFF086F));
  LinuxCsc0Count = 10;
  LinuxCsc0: array[0..9] of TRegisterWrite = (
    (Register: $00040004; Value: $00002000),
    (Register: $00040008; Value: $00000000),
    (Register: $0004000C; Value: $20000000),
    (Register: $00040010; Value: $00000000),
    (Register: $00040014; Value: $00000000),
    (Register: $00040018; Value: $00002000),
    (Register: $000500F0; Value: $00000000),
    (Register: $000500F4; Value: $00354021),
    (Register: $0004002C; Value: $00000000),
    (Register: $00040000; Value: $00000007));
  LinuxCsc1Count = 10;
  LinuxCsc1: array[0..9] of TRegisterWrite = (
    (Register: $00040004; Value: $00001B80),
    (Register: $00040008; Value: $04000000),
    (Register: $0004000C; Value: $1B800000),
    (Register: $00040010; Value: $04000000),
    (Register: $00040014; Value: $00000000),
    (Register: $00040018; Value: $04001B80),
    (Register: $000500F0; Value: $00000000),
    (Register: $000500F4; Value: $00354021),
    (Register: $0004002C; Value: $00000000),
    (Register: $00040000; Value: $00000007));
  LinuxHvsInitCCount = 102;
  LinuxHvsInitC: array[0..101] of TRegisterWrite = (
    (Register: $09000020; Value: $802000F0),
    (Register: $090000B8; Value: $FFFFFFFF),
    (Register: $090000BC; Value: $FFFFFFFF),
    (Register: $0900A008; Value: $004A8542),
    (Register: $0900A00C; Value: $00000000),
    (Register: $0900A010; Value: $0066254A),
    (Register: $0900A014; Value: $00000000),
    (Register: $0900A018; Value: $FF908A0D),
    (Register: $0900A01C; Value: $004A8542),
    (Register: $0900A020; Value: $FFE6ED5D),
    (Register: $0900A024; Value: $FFCBF856),
    (Register: $0900A028; Value: $00000000),
    (Register: $0900A02C; Value: $0043C9A3),
    (Register: $0900A030; Value: $004A8542),
    (Register: $0900A034; Value: $00811A54),
    (Register: $0900A038; Value: $00000000),
    (Register: $0900A03C; Value: $00000000),
    (Register: $0900A040; Value: $FF759502),
    (Register: $0900A000; Value: $00008000),
    (Register: $0900D008; Value: $004A8542),
    (Register: $0900D00C; Value: $00000000),
    (Register: $0900D010; Value: $0072BC44),
    (Register: $0900D014; Value: $00000000),
    (Register: $0900D018; Value: $FF83F312),
    (Register: $0900D01C; Value: $004A8542),
    (Register: $0900D020; Value: $FFF25A22),
    (Register: $0900D024; Value: $FFDDE4D0),
    (Register: $0900D028; Value: $00000000),
    (Register: $0900D02C; Value: $00267064),
    (Register: $0900D030; Value: $004A8542),
    (Register: $0900D034; Value: $00873197),
    (Register: $0900D038; Value: $00000000),
    (Register: $0900D03C; Value: $00000000),
    (Register: $0900D040; Value: $FF6F7DC0),
    (Register: $0900D000; Value: $00008000),
    (Register: $09010008; Value: $004A8542),
    (Register: $0901000C; Value: $00000000),
    (Register: $09010010; Value: $006B4A17),
    (Register: $09010014; Value: $00000000),
    (Register: $09010018; Value: $FF8B653F),
    (Register: $0901001C; Value: $004A8542),
    (Register: $09010020; Value: $FFF402D9),
    (Register: $09010024; Value: $FFDDE4D0),
    (Register: $09010028; Value: $00000000),
    (Register: $0901002C; Value: $0024C7AE),
    (Register: $09010030; Value: $004A8542),
    (Register: $09010034; Value: $008912CC),
    (Register: $09010038; Value: $00000000),
    (Register: $0901003C; Value: $00000000),
    (Register: $09010040; Value: $FF6D9C8B),
    (Register: $09010000; Value: $00008000),
    (Register: $09013008; Value: $00400000),
    (Register: $0901300C; Value: $00000000),
    (Register: $09013010; Value: $0059BA5E),
    (Register: $09013014; Value: $00000000),
    (Register: $09013018; Value: $FFA645A1),
    (Register: $0901301C; Value: $00400000),
    (Register: $09013020; Value: $FFE9F9AC),
    (Register: $09013024; Value: $FFD24B97),
    (Register: $09013028; Value: $00000000),
    (Register: $0901302C; Value: $0043BABB),
    (Register: $09013030; Value: $00400000),
    (Register: $09013034; Value: $00716872),
    (Register: $09013038; Value: $00000000),
    (Register: $0901303C; Value: $00000000),
    (Register: $09013040; Value: $FF8E978D),
    (Register: $09013000; Value: $00008000),
    (Register: $09016008; Value: $00400000),
    (Register: $0901600C; Value: $00000000),
    (Register: $09016010; Value: $0064C985),
    (Register: $09016014; Value: $00000000),
    (Register: $09016018; Value: $FF9B367A),
    (Register: $0901601C; Value: $00400000),
    (Register: $09016020; Value: $FFF402E1),
    (Register: $09016024; Value: $FFE20A40),
    (Register: $09016028; Value: $00000000),
    (Register: $0901602C; Value: $0029F2DE),
    (Register: $09016030; Value: $00400000),
    (Register: $09016034; Value: $0076C226),
    (Register: $09016038; Value: $00000000),
    (Register: $0901603C; Value: $00000000),
    (Register: $09016040; Value: $FF893DD9),
    (Register: $09016000; Value: $00008000),
    (Register: $09019008; Value: $00400000),
    (Register: $0901900C; Value: $00000000),
    (Register: $09019010; Value: $005E3F14),
    (Register: $09019014; Value: $00000000),
    (Register: $09019018; Value: $FFA1C0EB),
    (Register: $0901901C; Value: $00400000),
    (Register: $09019020; Value: $FFF577F6),
    (Register: $09019024; Value: $FFDB580F),
    (Register: $09019028; Value: $00000000),
    (Register: $0901902C; Value: $002F2FFA),
    (Register: $09019030; Value: $00400000),
    (Register: $09019034; Value: $007868DB),
    (Register: $09019038; Value: $00000000),
    (Register: $0901903C; Value: $00000000),
    (Register: $09019040; Value: $FF879724),
    (Register: $09019000; Value: $00008000),
    (Register: $09000080; Value: $0F000000),
    (Register: $09000060; Value: $4B000F10),
    (Register: $09000040; Value: $87004B10));
  LinuxHvsStopC0Count = 2;
  LinuxHvsStopC0: array[0..1] of TRegisterWrite = (
    (Register: $09000030; Value: $C0001234),
    (Register: $09000030; Value: $40001234));
  LinuxHvsStopC1Count = 2;
  LinuxHvsStopC1: array[0..1] of TRegisterWrite = (
    (Register: $09000050; Value: $C0001234),
    (Register: $09000050; Value: $40001234));
  LinuxHvsStopC2Count = 2;
  LinuxHvsStopC2: array[0..1] of TRegisterWrite = (
    (Register: $09000070; Value: $C0001234),
    (Register: $09000070; Value: $40001234));
  LinuxHvsInitDCount = 86;
  LinuxHvsInitD: array[0..85] of TRegisterWrite = (
    (Register: $09000020; Value: $802000F0),
    (Register: $09000038; Value: $FFFFFFFF),
    (Register: $0900003C; Value: $FFFFFFFF),
    (Register: $09000200; Value: $1F002566),
    (Register: $09000204; Value: $00003994),
    (Register: $09000208; Value: $FFF00000),
    (Register: $0900020C; Value: $00000001),
    (Register: $09000210; Value: $18002566),
    (Register: $09000214; Value: $F927EEE2),
    (Register: $09000218; Value: $FFF00000),
    (Register: $09000220; Value: $18002566),
    (Register: $09000224; Value: $43D80000),
    (Register: $09000228; Value: $FFF00000),
    (Register: $09000240; Value: $1F002566),
    (Register: $09000244; Value: $00003994),
    (Register: $09000248; Value: $FFF00000),
    (Register: $0900024C; Value: $00000001),
    (Register: $09000250; Value: $18002566),
    (Register: $09000254; Value: $F927EEE2),
    (Register: $09000258; Value: $FFF00000),
    (Register: $09000260; Value: $18002566),
    (Register: $09000264; Value: $43D80000),
    (Register: $09000268; Value: $FFF00000),
    (Register: $09000280; Value: $1F002566),
    (Register: $09000284; Value: $00003994),
    (Register: $09000288; Value: $FFF00000),
    (Register: $0900028C; Value: $00000001),
    (Register: $09000290; Value: $18002566),
    (Register: $09000294; Value: $F927EEE2),
    (Register: $09000298; Value: $FFF00000),
    (Register: $090002A0; Value: $18002566),
    (Register: $090002A4; Value: $43D80000),
    (Register: $090002A8; Value: $FFF00000),
    (Register: $090002C0; Value: $1F002566),
    (Register: $090002C4; Value: $00003994),
    (Register: $090002C8; Value: $FFF00000),
    (Register: $090002CC; Value: $00000001),
    (Register: $090002D0; Value: $18002566),
    (Register: $090002D4; Value: $F927EEE2),
    (Register: $090002D8; Value: $FFF00000),
    (Register: $090002E0; Value: $18002566),
    (Register: $090002E4; Value: $43D80000),
    (Register: $090002E8; Value: $FFF00000),
    (Register: $09000300; Value: $1F002566),
    (Register: $09000304; Value: $00003994),
    (Register: $09000308; Value: $FFF00000),
    (Register: $0900030C; Value: $00000001),
    (Register: $09000310; Value: $18002566),
    (Register: $09000314; Value: $F927EEE2),
    (Register: $09000318; Value: $FFF00000),
    (Register: $09000320; Value: $18002566),
    (Register: $09000324; Value: $43D80000),
    (Register: $09000328; Value: $FFF00000),
    (Register: $09000340; Value: $1F002566),
    (Register: $09000344; Value: $00003994),
    (Register: $09000348; Value: $FFF00000),
    (Register: $0900034C; Value: $00000001),
    (Register: $09000350; Value: $18002566),
    (Register: $09000354; Value: $F927EEE2),
    (Register: $09000358; Value: $FFF00000),
    (Register: $09000360; Value: $18002566),
    (Register: $09000364; Value: $43D80000),
    (Register: $09000368; Value: $FFF00000),
    (Register: $09000380; Value: $1F002566),
    (Register: $09000384; Value: $00003994),
    (Register: $09000388; Value: $FFF00000),
    (Register: $0900038C; Value: $00000001),
    (Register: $09000390; Value: $18002566),
    (Register: $09000394; Value: $F927EEE2),
    (Register: $09000398; Value: $FFF00000),
    (Register: $090003A0; Value: $18002566),
    (Register: $090003A4; Value: $43D80000),
    (Register: $090003A8; Value: $FFF00000),
    (Register: $090003C0; Value: $1F002566),
    (Register: $090003C4; Value: $00003994),
    (Register: $090003C8; Value: $FFF00000),
    (Register: $090003CC; Value: $00000001),
    (Register: $090003D0; Value: $18002566),
    (Register: $090003D4; Value: $F927EEE2),
    (Register: $090003D8; Value: $FFF00000),
    (Register: $090003E0; Value: $18002566),
    (Register: $090003E4; Value: $43D80000),
    (Register: $090003E8; Value: $FFF00000),
    (Register: $09000194; Value: $0F000000),
    (Register: $09000154; Value: $4B000F10),
    (Register: $09000114; Value: $87004B10));
  LinuxHvsStopD0Count = 2;
  LinuxHvsStopD0: array[0..1] of TRegisterWrite = (
    (Register: $09000100; Value: $C0001234),
    (Register: $09000100; Value: $40001234));
  LinuxHvsStopD1Count = 2;
  LinuxHvsStopD1: array[0..1] of TRegisterWrite = (
    (Register: $09000140; Value: $C0001234),
    (Register: $09000140; Value: $40001234));
  LinuxHvsStopD2Count = 2;
  LinuxHvsStopD2: array[0..1] of TRegisterWrite = (
    (Register: $09000180; Value: $C0001234),
    (Register: $09000180; Value: $40001234));
  LinuxKernelUploadCount = 11;
  LinuxKernelUpload: array[0..10] of TRegisterWrite = (
    (Register: $0B000080; Value: $07EBFC00),
    (Register: $0B000084; Value: $07E3EDF8),
    (Register: $0B000088; Value: $004805FD),
    (Register: $0B00008C; Value: $01DCA432),
    (Register: $0B000090; Value: $0355769B),
    (Register: $0B000094; Value: $0001C6E3),
    (Register: $0B000098; Value: $0355769B),
    (Register: $0B00009C; Value: $01DCA432),
    (Register: $0B0000A0; Value: $004805FD),
    (Register: $0B0000A4; Value: $07E3EDF8),
    (Register: $0B0000A8; Value: $07EBFC00));
