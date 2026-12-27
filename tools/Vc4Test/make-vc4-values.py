#!/usr/bin/env python3
# FreePascalOS
# Copyright (C) 2026 Brandon Scott
#
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with this program.  If not, see <https://www.gnu.org/licenses/>.

"""
What Linux's vc4 driver says about the Raspberry Pi 5's display, as the
C compiler reads it from Linux's own sources (drivers/gpu/drm/vc4):

  kernel/drivers/graphics/vc4/Drivers.Vc4Tables.inc   the driver's tables:
      the HDMI PHY's lane settings by TMDS rate (vc6_hdmi_phy_settings,
      packed as vc6_hdmi_phy_init writes them), the HVS's colour space
      coefficients (csc_coeffs), its filter kernel as
      vc4_hvs_upload_linear_kernel lays it out, and the HDMI RGB
      converters (vc5_hdmi_csc_full_rgb_to_rgb);
  tools/Vc4Test/Vc4Test.Linux.inc   for the host test: every register
      constant of Drivers.Vc4Registers next to Linux's value, and the
      register writes of Linux's functions run in scenarios
      (vc6_hdmi_phy_init, vc5_hdmi_set_timings, vc5_hdmi_csc_setup,
      vc4_crtc_config_pv, vc6_hvs_hw_init, vc4_hvs_cob_init,
      vc6_hvs_init_channel, __vc6_hvs_stop_channel, the kernel upload),
      the functions copied out of the sources' text and compiled with
      stand-ins that record each write. Reads return what was last
      written (0 at first), as the host test's register file does.

    make-vc4-values.py [LINUX_DIRECTORY]

The output holds numbers only.
"""

import os
import re
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
DEFAULT = os.path.expanduser('~/Downloads/sources/linux-vc4/linux-7.3.7')
TEST_OUTPUT = os.path.join(HERE, 'Vc4Test.Linux.inc')
TABLE_OUTPUT = os.path.join(ROOT, 'kernel', 'drivers', 'graphics', 'vc4', 'Drivers.Vc4Tables.inc')

LICENSE = '''{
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
'''

# Drivers.Vc4Registers's constants and the C expression of each (gen is
# the stepping for SCALER6(...) and SCALER6_DISPX_*).
CONSTANTS = [
    ('HvsDisplayListStart', 'SCALER5_DLIST_START'),
    ('HvsVersion', 'SCALER6_VERSION'), ('HvsVersionMask', 'SCALER6_VERSION_MASK'),
    ('HvsVersionC0', 'SCALER6_VERSION_C0'), ('HvsVersionD0', 'SCALER6_VERSION_D0'),
    ('HvsContextMemorySize', 'SCALER6_CXM_SIZE'), ('HvsLineBufferSize', 'SCALER6_LBM_SIZE'),
    ('HvsUpmSize', 'SCALER6_UBM_SIZE'), ('HvsCobaSize', 'SCALER6_COBA_SIZE'), ('HvsCobSize', 'SCALER6_COB_SIZE'),
    ('HvsControl', 'SCALER6_CONTROL'), ('HvsControlEnable', 'SCALER6_CONTROL_HVS_EN'),
    ('HvsControlPrefetchLinesMask', 'SCALER6_CONTROL_PF_LINES_MASK'),
    ('HvsControlPrefetchLinesShift', '__builtin_ctz(SCALER6_CONTROL_PF_LINES_MASK)'),
    ('HvsControlAbortOnEmpty', 'SCALER6_CONTROL_ABORT_ON_EMPTY'),
    ('HvsControlDisplay1TargetMask', 'SCALER6_CONTROL_DSP1_TARGET_MASK'),
    ('HvsControlDisplay1TargetShift', '__builtin_ctz(SCALER6_CONTROL_DSP1_TARGET_MASK)'),
    ('HvsControlMaximumRequestsMask', 'SCALER6_CONTROL_MAX_REQS_MASK'),
    ('HvsControlMaximumRequestsShift', '__builtin_ctz(SCALER6_CONTROL_MAX_REQS_MASK)'),
    ('HvsHandleError', 'SCALER6_HANDLE_ERROR'),
    ('HvsPriorityMap0C', 'SCALER6_PRI_MAP0'), ('HvsPriorityMap1C', 'SCALER6_PRI_MAP1'),
    ('HvsPriorityMap0D', 'SCALER6D_PRI_MAP0'), ('HvsPriorityMap1D', 'SCALER6D_PRI_MAP1'),
    ('HvsChannelBaseC', 'SCALER6_DISP0_CTRL0'), ('HvsChannelStrideC', 'SCALER6_DISP1_CTRL0 - SCALER6_DISP0_CTRL0'),
    ('HvsChannelBaseD', 'SCALER6D_DISP0_CTRL0'), ('HvsChannelStrideD', 'SCALER6D_DISP1_CTRL0 - SCALER6D_DISP0_CTRL0'),
    ('HvsChannelControl1', 'SCALER6_DISP0_CTRL1 - SCALER6_DISP0_CTRL0'),
    ('HvsChannelBackground', 'SCALER6_DISP0_BGND - SCALER6_DISP0_CTRL0'),
    ('HvsChannelListPointersC', 'SCALER6_DISP0_LPTRS - SCALER6_DISP0_CTRL0'),
    ('HvsChannelCobC', 'SCALER6_DISP0_COB - SCALER6_DISP0_CTRL0'),
    ('HvsChannelStatusC', 'SCALER6_DISP0_STATUS - SCALER6_DISP0_CTRL0'),
    ('HvsChannelDisplayListC', 'SCALER6_DISP0_DL - SCALER6_DISP0_CTRL0'),
    ('HvsChannelListPointersD', 'SCALER6D_DISP0_LPTRS - SCALER6D_DISP0_CTRL0'),
    ('HvsChannelCobD', 'SCALER6D_DISP0_COB - SCALER6D_DISP0_CTRL0'),
    ('HvsChannelStatusD', 'SCALER6D_DISP0_STATUS - SCALER6D_DISP0_CTRL0'),
    ('HvsChannelDisplayListD', 'SCALER6D_DISP0_DL - SCALER6D_DISP0_CTRL0'),
    ('HvsControl0Enable', 'SCALER6_DISPX_CTRL0_ENB'), ('HvsControl0Reset', 'SCALER6_DISPX_CTRL0_RESET'),
    ('HvsControl0WidthMask', 'SCALER6_DISPX_CTRL0_FWIDTH_MASK'),
    ('HvsControl0WidthShift', '__builtin_ctz(SCALER6_DISPX_CTRL0_FWIDTH_MASK)'),
    ('HvsControl0OneShot', 'SCALER6_DISPX_CTRL0_ONESHOT'),
    ('HvsControl0LinesMask', 'SCALER6_DISPX_CTRL0_LINES_MASK'),
    ('HvsControl1BackgroundEnable', 'SCALER6_DISPX_CTRL1_BGENB'),
    ('HvsControl1Interlace', 'SCALER6_DISPX_CTRL1_INTLACE'),
    ('HvsListPointersHeadMask', 'SCALER6_DISPX_LPTRS_HEADE_MASK'),
    ('HvsCobTopMask', 'SCALER6_DISPX_COB_TOP_MASK'), ('HvsCobBaseMask', 'SCALER6_DISPX_COB_BASE_MASK'),
    ('HvsStatusEmpty', 'SCALER6_DISPX_STATUS_EMPTY'),
    ('HvsStatusFrameCountMask', 'SCALER6_DISPX_STATUS_FRCNT_MASK'),
    ('HvsStatusFrameCountShift', '__builtin_ctz(SCALER6_DISPX_STATUS_FRCNT_MASK)'),
    ('HvsStatusModeMask', 'SCALER6_DISPX_STATUS_MODE_MASK'),
    ('HvsStatusModeShift', '__builtin_ctz(SCALER6_DISPX_STATUS_MODE_MASK)'),
    ('HvsStatusModeDisabled', 'SCALER6_DISPX_STATUS_MODE_DISABLED'),
    ('HvsStatusModeInit', 'SCALER6_DISPX_STATUS_MODE_INIT'),
    ('HvsStatusModeRun', 'SCALER6_DISPX_STATUS_MODE_RUN'),
    ('HvsStatusModeEndOfFrame', 'SCALER6_DISPX_STATUS_MODE_EOF'),
    ('HvsStatusLineMask', 'SCALER6_DISPX_STATUS_YLINE_MASK'),
    ('HvsDisplayListActiveMask', 'SCALER6_DISPX_DL_LACT_MASK'),
    ('HvsBootloaderDisplayListEnd', 'HVS_BOOTLOADER_DLIST_END'),
    ('HvsUpmWordBytes', 'HVS_UBM_WORD_SIZE'),
    ('HvsCfcNonLinearControl', 'CFC1_N_NL_CSC_CTRL(0)'), ('HvsCfcCoefficientC00', 'CFC1_N_MA_CSC_COEFF_C00(0)'),
    ('HvsCfcStride', 'CFC1_N_NL_CSC_CTRL(1) - CFC1_N_NL_CSC_CTRL(0)'),
    ('HvsPiCscRed0', 'SCALER_PI_CMP_CSC_RED0(0)'), ('HvsPiCscRed1', 'SCALER_PI_CMP_CSC_RED1(0)'),
    ('HvsPiCscRedClamp', 'SCALER_PI_CMP_CSC_RED_CLAMP(0)'), ('HvsPiCscConfig', 'SCALER_PI_CMP_CSC_CFG(0)'),
    ('HvsPiCscGreen0', 'SCALER_PI_CMP_CSC_GREEN0(0)'), ('HvsPiCscGreen1', 'SCALER_PI_CMP_CSC_GREEN1(0)'),
    ('HvsPiCscGreenClamp', 'SCALER_PI_CMP_CSC_GREEN_CLAMP(0)'), ('HvsPiCscBlue0', 'SCALER_PI_CMP_CSC_BLUE0(0)'),
    ('HvsPiCscBlue1', 'SCALER_PI_CMP_CSC_BLUE1(0)'), ('HvsPiCscBlueClamp', 'SCALER_PI_CMP_CSC_BLUE_CLAMP(0)'),
    ('HvsPiCscStride', 'SCALER_PI_CMP_CSC_RED0(1) - SCALER_PI_CMP_CSC_RED0(0)'),
    ('ListControlEnd', 'SCALER6_CTL0_END'), ('ListControlValid', 'SCALER6_CTL0_VALID'),
    ('ListControlNextMask', 'SCALER6_CTL0_NEXT_MASK'),
    ('ListControlNextShift', '__builtin_ctz(SCALER6_CTL0_NEXT_MASK)'),
    ('ListControlRgbTransparency', 'SCALER6_CTL0_RGB_TRANS'),
    ('ListControlAddressModeMask', 'SCALER6_CTL0_ADDR_MODE_MASK'),
    ('ListControlAddressModeShift', '__builtin_ctz(SCALER6_CTL0_ADDR_MODE_MASK)'),
    ('ListAddressModeLinear', 'SCALER6_CTL0_ADDR_MODE_LINEAR'),
    ('ListAddressMode128Bytes', 'SCALER6_CTL0_ADDR_MODE_128B'),
    ('ListAddressMode256Bytes', 'SCALER6_CTL0_ADDR_MODE_256B'),
    ('ListControlAlphaMaskMask', 'SCALER6_CTL0_ALPHA_MASK_MASK'),
    ('ListControlAlphaMaskShift', '__builtin_ctz(SCALER6_CTL0_ALPHA_MASK_MASK)'),
    ('ListAlphaMaskNone', 'SCALER6_CTL0_ALPHA_MASK_NONE'), ('ListAlphaMaskFixedD', 'SCALER6D_CTL0_ALPHA_MASK_FIXED'),
    ('ListControlUnity', 'SCALER6_CTL0_UNITY'),
    ('ListControlOrderMask', 'SCALER6_CTL0_ORDERRGBA_MASK'),
    ('ListControlOrderShift', '__builtin_ctz(SCALER6_CTL0_ORDERRGBA_MASK)'),
    ('ListControlScale1Mask', 'SCALER6_CTL0_SCL1_MODE_MASK'),
    ('ListControlScale1Shift', '__builtin_ctz(SCALER6_CTL0_SCL1_MODE_MASK)'),
    ('ListControlScale0Mask', 'SCALER6_CTL0_SCL0_MODE_MASK'),
    ('ListControlScale0Shift', '__builtin_ctz(SCALER6_CTL0_SCL0_MODE_MASK)'),
    ('ListControlFormatMask', 'SCALER6_CTL0_PIXEL_FORMAT_MASK'),
    ('ListPosition0StartYMask', 'SCALER6_POS0_START_Y_MASK'),
    ('ListPosition0StartYShift', '__builtin_ctz(SCALER6_POS0_START_Y_MASK)'),
    ('ListPosition0HorizontalFlip', 'SCALER6_POS0_HFLIP'), ('ListPosition0StartXMask', 'SCALER6_POS0_START_X_MASK'),
    ('ListControl2AlphaModeMask', 'SCALER6_CTL2_ALPHA_MODE_MASK'),
    ('ListControl2AlphaModeShift', '__builtin_ctz(SCALER6_CTL2_ALPHA_MODE_MASK)'),
    ('ListControl2AlphaPremultiplied', 'SCALER6_CTL2_ALPHA_PREMULT'), ('ListControl2AlphaMix', 'SCALER6_CTL2_ALPHA_MIX'),
    ('ListControl2AlphaMask', 'SCALER6_CTL2_ALPHA_MASK'),
    ('ListControl2AlphaShift', '__builtin_ctz(SCALER6_CTL2_ALPHA_MASK)'),
    ('ListControl2CscEnableD', 'SCALER6D_CTL2_CSC_ENABLE'),
    ('ListControl2CfcControlMaskD', 'SCALER6D_CTL2_BRCM_CFC_CONTROL_MASK'),
    ('ListAlphaModePipeline', 'SCALER5_CTL2_ALPHA_MODE_PIPELINE'), ('ListAlphaModeFixed', 'SCALER5_CTL2_ALPHA_MODE_FIXED'),
    ('ListPosition1LinesMask', 'SCALER6_POS1_SCL_LINES_MASK'), ('ListPosition1WidthMask', 'SCALER6_POS1_SCL_WIDTH_MASK'),
    ('ListPosition2LinesMask', 'SCALER6_POS2_SRC_LINES_MASK'), ('ListPosition2WidthMask', 'SCALER6_POS2_SRC_WIDTH_MASK'),
    ('ListPointer0VerticalFlip', 'SCALER6_PTR0_VFLIP'),
    ('ListPointer0UpmBaseMask', 'SCALER6_PTR0_UPM_BASE_MASK'),
    ('ListPointer0UpmHandleMask', 'SCALER6_PTR0_UPM_HANDLE_MASK'),
    ('ListPointer0UpmHandleShift', '__builtin_ctz(SCALER6_PTR0_UPM_HANDLE_MASK)'),
    ('ListPointer0UpmBufferSizeMask', 'SCALER6_PTR0_UPM_BUFF_SIZE_MASK'),
    ('ListUpmBufferSize2Lines', 'SCALER6_PTR0_UPM_BUFF_SIZE_2_LINES'),
    ('ListPointer0UpperAddressMask', 'SCALER6_PTR0_UPPER_ADDR_MASK'),
    ('ListPointer2PitchMask', 'SCALER6_PTR2_PITCH_MASK'),
    ('ScaleHorizontalPpfVerticalPpf', 'SCALER_CTL0_SCL_H_PPF_V_PPF'),
    ('ScaleHorizontalTpzVerticalPpf', 'SCALER_CTL0_SCL_H_TPZ_V_PPF'),
    ('ScaleHorizontalPpfVerticalTpz', 'SCALER_CTL0_SCL_H_PPF_V_TPZ'),
    ('ScaleHorizontalTpzVerticalTpz', 'SCALER_CTL0_SCL_H_TPZ_V_TPZ'),
    ('ScaleHorizontalPpfVerticalNone', 'SCALER_CTL0_SCL_H_PPF_V_NONE'),
    ('ScaleHorizontalNoneVerticalPpf', 'SCALER_CTL0_SCL_H_NONE_V_PPF'),
    ('ScaleHorizontalNoneVerticalTpz', 'SCALER_CTL0_SCL_H_NONE_V_TPZ'),
    ('ScaleHorizontalTpzVerticalNone', 'SCALER_CTL0_SCL_H_TPZ_V_NONE'),
    ('TpzScaleMask', 'SCALER_TPZ0_SCALE_MASK'), ('TpzScaleShift', 'SCALER_TPZ0_SCALE_SHIFT'),
    ('TpzInitialPhaseMask', 'SCALER_TPZ0_IPHASE_MASK'), ('TpzRecipMask', 'SCALER_TPZ1_RECIP_MASK'),
    ('PpfAutomaticGainControl', 'SCALER_PPF_AGC'), ('PpfScaleMask', 'SCALER_PPF_SCALE_MASK'),
    ('PpfScaleShift', 'SCALER_PPF_SCALE_SHIFT'), ('PpfInitialPhaseMask', 'SCALER_PPF_IPHASE_MASK'),
    ('PpfKernelOffsetMask', 'SCALER_PPF_KERNEL_OFFSET_MASK'),
    ('HvsFormatRgb565', 'HVS_PIXEL_FORMAT_RGB565'), ('HvsFormatRgb888', 'HVS_PIXEL_FORMAT_RGB888'),
    ('HvsFormatRgba8888', 'HVS_PIXEL_FORMAT_RGBA8888'), ('HvsFormatRgba1010102', 'HVS_PIXEL_FORMAT_RGBA1010102'),
    ('HvsOrderRgba', 'HVS_PIXEL_ORDER_RGBA'), ('HvsOrderBgra', 'HVS_PIXEL_ORDER_BGRA'),
    ('HvsOrderArgb', 'HVS_PIXEL_ORDER_ARGB'), ('HvsOrderAbgr', 'HVS_PIXEL_ORDER_ABGR'),
    ('HvsOrderXrbg', 'HVS_PIXEL_ORDER_XRBG'), ('HvsOrderXrgb', 'HVS_PIXEL_ORDER_XRGB'),
    ('HvsOrderXbgr', 'HVS_PIXEL_ORDER_XBGR'),
    ('PixelValveControl', 'PV_CONTROL'),
    ('PixelValveControlFifoLevelHighMask', 'PV5_CONTROL_FIFO_LEVEL_HIGH_MASK'),
    ('PixelValveControlFifoLevelHighShift', 'PV5_CONTROL_FIFO_LEVEL_HIGH_SHIFT'),
    ('PixelValveControlFormatMask', 'PV_CONTROL_FORMAT_MASK'),
    ('PixelValveControlFormatShift', 'PV_CONTROL_FORMAT_SHIFT'),
    ('PixelValveFormat24', 'PV_CONTROL_FORMAT_24'),
    ('PixelValveControlFifoLevelMask', 'PV_CONTROL_FIFO_LEVEL_MASK'),
    ('PixelValveControlFifoLevelShift', 'PV_CONTROL_FIFO_LEVEL_SHIFT'),
    ('PixelValveControlClearAtStart', 'PV_CONTROL_CLR_AT_START'),
    ('PixelValveControlTriggerUnderflow', 'PV_CONTROL_TRIGGER_UNDERFLOW'),
    ('PixelValveControlWaitHorizontalStart', 'PV_CONTROL_WAIT_HSTART'),
    ('PixelValveControlPixelRepeatMask', 'PV_CONTROL_PIXEL_REP_MASK'),
    ('PixelValveControlPixelRepeatShift', 'PV_CONTROL_PIXEL_REP_SHIFT'),
    ('PixelValveControlClockSelectMask', 'PV_CONTROL_CLK_SELECT_MASK'),
    ('PixelValveControlClockSelectShift', 'PV_CONTROL_CLK_SELECT_SHIFT'),
    ('PixelValveClockSelectHdmi', 'PV_CONTROL_CLK_SELECT_DPI_SMI_HDMI'),
    ('PixelValveControlFifoClear', 'PV_CONTROL_FIFO_CLR'), ('PixelValveControlEnable', 'PV_CONTROL_EN'),
    ('PixelValveVerticalControl', 'PV_V_CONTROL'),
    ('PixelValveVerticalOddTiming', 'PV_VCONTROL_ODD_TIMING'),
    ('PixelValveVerticalOddDelayMask', 'PV_VCONTROL_ODD_DELAY_MASK'),
    ('PixelValveVerticalOddDelayShift', 'PV_VCONTROL_ODD_DELAY_SHIFT'),
    ('PixelValveVerticalOddFirst', 'PV_VCONTROL_ODD_FIRST'),
    ('PixelValveVerticalInterlace', 'PV_VCONTROL_INTERLACE'),
    ('PixelValveVerticalContinuous', 'PV_VCONTROL_CONTINUOUS'),
    ('PixelValveVerticalVideoEnable', 'PV_VCONTROL_VIDEN'),
    ('PixelValveVsyncDelayEven', 'PV_VSYNCD_EVEN'),
    ('PixelValveHorizontalA', 'PV_HORZA'), ('PixelValveHorizontalB', 'PV_HORZB'),
    ('PixelValveVerticalA', 'PV_VERTA'), ('PixelValveVerticalB', 'PV_VERTB'),
    ('PixelValveVerticalAEven', 'PV_VERTA_EVEN'), ('PixelValveVerticalBEven', 'PV_VERTB_EVEN'),
    ('PixelValveHighShift', 'PV_HORZA_HBP_SHIFT'), ('PixelValveLowMask', 'PV_HORZA_HSYNC_MASK'),
    ('PixelValveInterruptEnable', 'PV_INTEN'), ('PixelValveInterruptStatus', 'PV_INTSTAT'),
    ('PixelValveInterruptFrontPorchStart', 'PV_INT_VFP_START'),
    ('PixelValveStatus', 'PV_STAT'), ('PixelValveMuxConfig', 'PV_MUX_CFG'),
    ('PixelValveMuxModeMask', 'PV_MUX_CFG_RGB_PIXEL_MUX_MODE_MASK'),
    ('PixelValveMuxModeShift', 'PV_MUX_CFG_RGB_PIXEL_MUX_MODE_SHIFT'),
    ('PixelValveMuxNoSwap', 'PV_MUX_CFG_RGB_PIXEL_MUX_MODE_NO_SWAP'),
    ('PixelValvePipeInitControl', 'PV_PIPE_INIT_CTRL'),
    ('PixelValvePipeInitWidthMask', 'PV_PIPE_INIT_CTRL_PV_INIT_WIDTH_MASK'),
    ('PixelValvePipeInitIdleMask', 'PV_PIPE_INIT_CTRL_PV_INIT_IDLE_MASK'),
    ('PixelValvePipeInitEnable', 'PV_PIPE_INIT_CTRL_PV_INIT_EN'),
    ('HvsFifoLatencyPixels', 'HVS_FIFO_LATENCY_PIX'),
    ('HdmiSchedulerModeHdmi', 'VC4_HDMI_SCHEDULER_CONTROL_MODE_HDMI'),
    ('HdmiSchedulerHdmiActive', 'VC4_HDMI_SCHEDULER_CONTROL_HDMI_ACTIVE'),
    ('HdmiSchedulerIgnoreVsyncPredicts', 'VC4_HDMI_SCHEDULER_CONTROL_IGNORE_VSYNC_PREDICTS'),
    ('HdmiSchedulerManualFormat', 'VC4_HDMI_SCHEDULER_CONTROL_MANUAL_FORMAT'),
    ('HdmiVideoBlankInsert', 'VC4_HD_VID_CTL_BLANK_INSERT_EN'), ('HdmiVideoBlankPixels', 'VC4_HD_VID_CTL_BLANKPIX'),
    ('HdmiVideoClearRgb', 'VC4_HD_VID_CTL_CLRRGB'), ('HdmiVideoHsyncLow', 'VC4_HD_VID_CTL_HSYNC_LOW'),
    ('HdmiVideoVsyncLow', 'VC4_HD_VID_CTL_VSYNC_LOW'),
    ('HdmiVideoFrameCounterReset', 'VC4_HD_VID_CTL_FRAME_COUNTER_RESET'),
    ('HdmiVideoUnderflowEnable', 'VC4_HD_VID_CTL_UNDERFLOW_ENABLE'), ('HdmiVideoEnable', 'VC4_HD_VID_CTL_ENABLE'),
    ('HdmiRamPacketEnable', 'VC4_HDMI_RAM_PACKET_ENABLE'), ('HdmiPacketStride', 'VC4_HDMI_PACKET_STRIDE'),
    ('HdmiFifoMasterSlaveN', 'VC4_HDMI_FIFO_CTL_MASTER_SLAVE_N'), ('HdmiFifoRecenter', 'VC4_HDMI_FIFO_CTL_RECENTER'),
    ('HdmiFifoRecenterDone', 'VC4_HDMI_FIFO_CTL_RECENTER_DONE'),
    ('HdmiFifoValidWriteMask', 'VC4_HDMI_FIFO_VALID_WRITE_MASK'),
    ('HdmiHotplugConnected', 'VC4_HDMI_HOTPLUG_CONNECTED'), ('HdmiScramblerEnable', 'VC5_HDMI_SCRAMBLER_CTL_ENABLE'),
    ('HdmiClockStopPixel', 'VC4_DVP_HT_CLOCK_STOP_PIXEL'),
    ('HdmiHorizontalAActiveMask', 'VC5_HDMI_HORZA_HAP_MASK'), ('HdmiHorizontalAHsyncPositive', 'VC5_HDMI_HORZA_HPOS'),
    ('HdmiHorizontalAVsyncPositive', 'VC5_HDMI_HORZA_VPOS'),
    ('HdmiHorizontalAFrontPorchMask', 'VC5_HDMI_HORZA_HFP_MASK'),
    ('HdmiHorizontalAFrontPorchShift', 'VC5_HDMI_HORZA_HFP_SHIFT'),
    ('HdmiHorizontalBSyncMask', 'VC5_HDMI_HORZB_HSP_MASK'),
    ('HdmiHorizontalBBackPorchMask', 'VC5_HDMI_HORZB_HBP_MASK'),
    ('HdmiHorizontalBBackPorchShift', 'VC5_HDMI_HORZB_HBP_SHIFT'),
    ('HdmiVerticalAActiveMask', 'VC5_HDMI_VERTA_VAL_MASK'),
    ('HdmiVerticalAFrontPorchMask', 'VC5_HDMI_VERTA_VFP_MASK'),
    ('HdmiVerticalAFrontPorchShift', 'VC5_HDMI_VERTA_VFP_SHIFT'),
    ('HdmiVerticalASyncMask', 'VC5_HDMI_VERTA_VSP_MASK'), ('HdmiVerticalASyncShift', 'VC5_HDMI_VERTA_VSP_SHIFT'),
    ('HdmiVerticalBBackPorchMask', 'VC4_HDMI_VERTB_VBP_MASK'),
    ('HdmiVerticalBSyncOffsetMask', 'VC5_HDMI_VERTB_VSPO_MASK'),
    ('HdmiVerticalBSyncOffsetShift', 'VC5_HDMI_VERTB_VSPO_SHIFT'),
    ('HdmiDeepColorDepthMask', 'VC5_HDMI_DEEP_COLOR_CONFIG_1_COLOR_DEPTH_MASK'),
    ('HdmiDeepColorPackPhaseMask', 'VC5_HDMI_DEEP_COLOR_CONFIG_1_INIT_PACK_PHASE_MASK'),
    ('HdmiDeepColorPackPhaseShift', 'VC5_HDMI_DEEP_COLOR_CONFIG_1_INIT_PACK_PHASE_SHIFT'),
    ('HdmiGcpEnable', 'VC5_HDMI_GCP_CONFIG_GCP_ENABLE'),
    ('HdmiGcpByte0ClearAvmute', 'VC5_HDMI_GCP_WORD_1_GCP_SUBPACKET_BYTE_0_CLEAR_AVMUTE'),
    ('HdmiGcpByte0Mask', 'VC5_HDMI_GCP_WORD_1_GCP_SUBPACKET_BYTE_0_MASK'),
    ('HdmiGcpByte1Mask', 'VC5_HDMI_GCP_WORD_1_GCP_SUBPACKET_BYTE_1_MASK'),
    ('HdmiGcpByte1Shift', 'VC5_HDMI_GCP_WORD_1_GCP_SUBPACKET_BYTE_1_SHIFT'),
    ('HdmiMiscPixelRepeatMask', 'VC5_HDMI_MISC_CONTROL_PIXEL_REP_MASK'),
    ('HdmiCscEnable', 'VC5_MT_CP_CSC_CTL_ENABLE'), ('HdmiCscModeMask', 'VC5_MT_CP_CSC_CTL_MODE_MASK'),
    ('HdmiCscModeCustom', 'VC4_HD_CSC_CTL_MODE_CUSTOM'),
    ('PhyPowerupBandgap', 'VC6_HDMI_TX_PHY_HDMI_POWERUP_CTL_BG_PWRUP'),
    ('PhyPowerupLdo', 'VC6_HDMI_TX_PHY_HDMI_POWERUP_CTL_LDO_PWRUP'),
    ('PhyPowerupBias', 'VC6_HDMI_TX_PHY_HDMI_POWERUP_CTL_BIAS_PWRUP'),
    ('PhyPowerupTxClock', 'VC6_HDMI_TX_PHY_HDMI_POWERUP_CTL_TX_CK_PWRUP'),
    ('PhyPowerupTx2', 'VC6_HDMI_TX_PHY_HDMI_POWERUP_CTL_TX_2_PWRUP'),
    ('PhyPowerupTx1', 'VC6_HDMI_TX_PHY_HDMI_POWERUP_CTL_TX_1_PWRUP'),
    ('PhyPowerupTx0', 'VC6_HDMI_TX_PHY_HDMI_POWERUP_CTL_TX_0_PWRUP'),
    ('PhyReferenceClockCmos', 'VC6_HDMI_TX_PHY_PLL_REFCLK_REFCLK_SEL_CMOS'),
    ('PhyReferenceFrequencyMask', 'VC6_HDMI_TX_PHY_PLL_REFCLK_REFFRQ_MASK'),
    ('PhyPostDividerClock0SelectMask', 'VC6_HDMI_TX_PHY_PLL_POST_KDIV_CLK0_SEL_MASK'),
    ('PhyPostDividerKdivMask', 'VC6_HDMI_TX_PHY_PLL_POST_KDIV_KDIV_MASK'),
    ('PhyVcoDividerEnable', 'VC6_HDMI_TX_PHY_PLL_VCOCLK_DIV_VCODIV_EN'),
    ('PhyVcoDividerMask', 'VC6_HDMI_TX_PHY_PLL_VCOCLK_DIV_VCODIV_MASK'),
    ('PhyPllConfigPdivMask', 'VC4_HDMI_TX_PHY_PLL_CFG_PDIV_MASK'),
    ('PhyPllResetB', 'VC6_HDMI_TX_PHY_PLL_RESET_CTL_PLL_RESETB'),
    ('PhyPllPowerup', 'VC6_HDMI_TX_PHY_PLL_POWERUP_CTL_PLL_PWRUP'),
    ('RateManagerOffsetOnly', 'VC4_HDMI_RM_OFFSET_ONLY'), ('RateManagerOffsetMask', 'VC4_HDMI_RM_OFFSET_OFFSET_MASK'),
    ('PhyOscillatorHertz', 'OSCILLATOR_FREQUENCY'),
    ('PhyVcoMinimumHertz', 'VC6_VCO_MIN_FREQ'), ('PhyVcoMaximumHertz', 'VC6_VCO_MAX_FREQ'),
]

# The HDMI registers by Linux's field name (vc6_hdmi_hdmi0_fields).
HDMI_REGISTERS = [
    ('HdmiDvpControl', 'HDMI_DVP_CTL'), ('HdmiFifoControl', 'HDMI_FIFO_CTL'),
    ('HdmiAudioPacketConfig', 'HDMI_AUDIO_PACKET_CONFIG'), ('HdmiRamPacketConfig', 'HDMI_RAM_PACKET_CONFIG'),
    ('HdmiRamPacketStatus', 'HDMI_RAM_PACKET_STATUS'), ('HdmiSchedulerControl', 'HDMI_SCHEDULER_CONTROL'),
    ('HdmiHorizontalA', 'HDMI_HORZA'), ('HdmiHorizontalB', 'HDMI_HORZB'),
    ('HdmiVerticalA0', 'HDMI_VERTA0'), ('HdmiVerticalB0', 'HDMI_VERTB0'),
    ('HdmiVerticalA1', 'HDMI_VERTA1'), ('HdmiVerticalB1', 'HDMI_VERTB1'),
    ('HdmiMiscControl', 'HDMI_MISC_CONTROL'), ('HdmiDeepColorConfig1', 'HDMI_DEEP_COLOR_CONFIG_1'),
    ('HdmiGcpConfig', 'HDMI_GCP_CONFIG'), ('HdmiGcpWord1', 'HDMI_GCP_WORD_1'), ('HdmiHotplug', 'HDMI_HOTPLUG'),
    ('HdmiScramblerControl', 'HDMI_SCRAMBLER_CTL'), ('HdmiClockStop', 'HDMI_CLOCK_STOP'),
    ('HdmiVecInterfaceConfig', 'HDMI_VEC_INTERFACE_CFG'), ('HdmiVecInterfaceXbar', 'HDMI_VEC_INTERFACE_XBAR'),
    ('HdmiPhyResetControl', 'HDMI_TX_PHY_RESET_CTL'), ('HdmiPhyPowerupControl', 'HDMI_TX_PHY_POWERUP_CTL'),
    ('HdmiPhyControl0', 'HDMI_TX_PHY_CTL_0'), ('HdmiPhyControl1', 'HDMI_TX_PHY_CTL_1'),
    ('HdmiPhyControl2', 'HDMI_TX_PHY_CTL_2'), ('HdmiPhyControlClock', 'HDMI_TX_PHY_CTL_CK'),
    ('HdmiPhyPllReferenceClock', 'HDMI_TX_PHY_PLL_REFCLK'), ('HdmiPhyPllPostDivider', 'HDMI_TX_PHY_PLL_POST_KDIV'),
    ('HdmiPhyPllVcoClockDivider', 'HDMI_TX_PHY_PLL_VCOCLK_DIV'), ('HdmiPhyPllConfig', 'HDMI_TX_PHY_PLL_CFG'),
    ('HdmiPhyTmdsClockWordSelect', 'HDMI_TX_PHY_TMDS_CLK_WORD_SEL'), ('HdmiPhyPllMisc0', 'HDMI_TX_PHY_PLL_MISC_0'),
    ('HdmiPhyPllResetControl', 'HDMI_TX_PHY_PLL_RESET_CTL'),
    ('HdmiPhyPllPowerupControl', 'HDMI_TX_PHY_PLL_POWERUP_CTL'),
    ('HdmiRateManagerControl', 'HDMI_RM_CONTROL'), ('HdmiRateManagerOffset', 'HDMI_RM_OFFSET'),
    ('HdmiRateManagerFormat', 'HDMI_RM_FORMAT'), ('HdmiRamPacketStart', 'HDMI_RAM_PACKET_START'),
    ('HdmiCscControl', 'HDMI_CSC_CTL'), ('HdmiCsc12And11', 'HDMI_CSC_12_11'), ('HdmiCsc14And13', 'HDMI_CSC_14_13'),
    ('HdmiCsc22And21', 'HDMI_CSC_22_21'), ('HdmiCsc24And23', 'HDMI_CSC_24_23'),
    ('HdmiCsc32And31', 'HDMI_CSC_32_31'), ('HdmiCsc34And33', 'HDMI_CSC_34_33'),
    ('HdmiCscChannelControl', 'HDMI_CSC_CHANNEL_CTL'), ('HdmiVideoControlPort0', 'HDMI_VID_CTL'),
]
HDMI1_REGISTERS = [('HdmiVideoControlPort1', 'HDMI_VID_CTL')]

# CEA timings (CTA-861): name, clock kHz, h display/sync start/sync end/
# total, v the same, flags (DRM_MODE_FLAG_*: PHSYNC 1, NHSYNC 2, PVSYNC
# 4, NVSYNC 8, INTERLACE 16, DBLCLK 4096).
MODES = [
    ('Vga', 25175, 640, 656, 752, 800, 480, 490, 492, 525, 2 | 8),
    ('Hd720', 74250, 1280, 1390, 1430, 1650, 720, 725, 730, 750, 1 | 4),
    ('Hd1080', 148500, 1920, 2008, 2052, 2200, 1080, 1084, 1089, 1125, 1 | 4),
    ('Hd1080Interlaced', 74250, 1920, 2008, 2052, 2200, 1080, 1084, 1094, 1125, 1 | 4 | 16),
    ('Sd480Interlaced', 27000, 1440, 1478, 1602, 1716, 480, 488, 494, 525, 2 | 8 | 16 | 4096),
    ('Uhd2160', 594000, 3840, 4016, 4104, 4400, 2160, 2168, 2178, 2250, 1 | 4),
]
PHY_RATES = [25175000, 74250000, 148500000, 222000000, 222000001, 297000000, 297000001, 340000000, 594000000,
             600000000]


def read(path):
    with open(path, encoding='utf-8', errors='replace') as stream:
        return stream.read()


def function_text(text, name):
    """The definition of function name: from the line its signature
    starts on to the first closing brace in column 0."""
    match = re.search(r'^(?:[a-z][^\n;=]*[ *])?' + re.escape(name) + r'\([^;]*?\)\s*\{', text, re.M | re.S)
    if match is None:
        sys.exit('no function ' + name)
    start = match.start()
    # A return type on the line before.
    before = text.rfind('\n', 0, start - 1)
    previous = text[before + 1:start - 1]
    if re.match(r'^(static |const |unsigned |struct |enum |void|int|u8|u16|u32|u64|bool)', previous) and \
            not previous.rstrip().endswith((';', '}', ')')):
        start = before + 1
    end = text.index('\n}\n', match.start())
    return text[start:end + 3]


def block_text(text, start, end_marker='\n};\n'):
    position = text.index(start)
    return text[position:text.index(end_marker, position) + len(end_marker)]


def lines_between(text, first, last):
    start = text.index(first)
    end = text.index(last, start)
    return text[start:end + len(last)]


STUBS = r'''
#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include <stdbool.h>
#include <errno.h>
#define __iomem
typedef uint8_t u8; typedef uint16_t u16; typedef uint32_t u32; typedef uint64_t u64;
typedef int32_t s32; typedef int16_t s16;
#define BIT(n) (1U << (n))
#define BIT_ULL(n) (1ULL << (n))
#define GENMASK(h, l) ((u32)(((~0ULL) << (l)) & (~0ULL >> (63 - (h)))))
#define FIELD_PREP(mask, val) ((u32)((((u64)(val)) << __builtin_ctz(mask)) & (mask)))
#define FIELD_GET(mask, reg) ((u32)(((reg) & (mask)) >> __builtin_ctz(mask)))
#define FIELD_FIT(mask, val) (!((((u64)(val)) << __builtin_ctz(mask)) & ~(u64)(mask)))
#define WARN_ON(x) (x)
#define WARN_ON_ONCE(x) (x)
#define WARN_ONCE(x, ...) (x)
#define do_div(n, base) ({ u32 __rem = (n) % (base); (n) /= (base); __rem; })
#define spin_lock_irqsave(l, f) ((void)(f = 0))
#define spin_unlock_irqrestore(l, f) ((void)(f))
#define lockdep_assert_held(l) ((void)0)
#define drm_dev_enter(d, i) (*(i) = 0, 1)
#define drm_dev_exit(i) ((void)(i))
#define ARRAY_SIZE(a) (sizeof(a) / sizeof((a)[0]))
#define __maybe_unused
#define max(a, b) ((a) > (b) ? (a) : (b))
#define min(a, b) ((a) < (b) ? (a) : (b))
#define DRM_MODE_FLAG_PHSYNC (1 << 0)
#define DRM_MODE_FLAG_NHSYNC (1 << 1)
#define DRM_MODE_FLAG_PVSYNC (1 << 2)
#define DRM_MODE_FLAG_NVSYNC (1 << 3)
#define DRM_MODE_FLAG_INTERLACE (1 << 4)
#define DRM_MODE_FLAG_DBLSCAN (1 << 5)
#define DRM_MODE_FLAG_DBLCLK (1 << 12)
#define DRM_MODE_FLAG_3D_MASK (0x1f << 14)
#define DRM_MODE_FLAG_3D_FRAME_PACKING (1 << 14)
#define CRTC_INTERLACE_HALVE_V (1 << 0)
#define CRTC_STEREO_DOUBLE (1 << 1)
#define CRTC_NO_DBLSCAN (1 << 2)
#define CRTC_NO_VSCAN (1 << 3)
enum { DRM_OUTPUT_COLOR_FORMAT_RGB444, DRM_OUTPUT_COLOR_FORMAT_YCBCR444, DRM_OUTPUT_COLOR_FORMAT_YCBCR422,
       DRM_OUTPUT_COLOR_FORMAT_YCBCR420 };
enum vc4_gen { VC4_GEN_4, VC4_GEN_5, VC4_GEN_6_C, VC4_GEN_6_D };
enum vc4_encoder_type { VC4_ENCODER_TYPE_NONE, VC4_ENCODER_TYPE_HDMI0, VC4_ENCODER_TYPE_HDMI1,
  VC4_ENCODER_TYPE_VEC, VC4_ENCODER_TYPE_DSI0, VC4_ENCODER_TYPE_DSI1, VC4_ENCODER_TYPE_SMI,
  VC4_ENCODER_TYPE_DPI, VC4_ENCODER_TYPE_TXP0, VC4_ENCODER_TYPE_TXP1 };
struct drm_display_mode {
  int clock, hdisplay, hsync_start, hsync_end, htotal, hskew, vdisplay, vsync_start, vsync_end, vtotal, vscan;
  u32 flags;
  int crtc_clock, crtc_hdisplay, crtc_hblank_start, crtc_hblank_end, crtc_hsync_start, crtc_hsync_end,
      crtc_htotal, crtc_hskew, crtc_vdisplay, crtc_vblank_start, crtc_vblank_end, crtc_vsync_start,
      crtc_vsync_end, crtc_vtotal;
};
struct drm_device { int unused; };
struct vc4_dev { struct drm_device base; enum vc4_gen gen; struct vc4_hvs *hvs; };
struct vc4_hvs { struct vc4_dev *vc4; void *regs; u32 *dlist; };
struct drm_connector { struct drm_device *dev; };
struct drm_connector_state {
  struct { unsigned long long tmds_char_rate; unsigned int output_bpc; int output_format; bool is_limited_range; } hdmi;
  int colorspace;
};
enum vc4_hdmi_phy_channel { PHY_LANE_0 = 0, PHY_LANE_1, PHY_LANE_2, PHY_LANE_CK };
struct vc4_hdmi_variant { enum vc4_hdmi_phy_channel phy_lane_mapping[4]; };
struct vc4_hdmi { const struct vc4_hdmi_variant *variant; struct drm_connector connector; int hw_lock; };
static struct vc4_dev the_vc4;
static struct drm_device the_drm;

/* One register file per block (the HDMI blocks 1-8, the HVS 9, the
   pixel valve 10, the display list 11): reads give the last write. The
   HDMI writes are named block shl 16 or offset (Drivers.Vc4Registers's
   HDMI register numbers), the others block shl 24 or offset. */
static u32 files[12][0x20000];
static void record(int block, u32 offset, u32 value)
{
  files[block][offset / 4] = value;
  printf("W %u %u\n", (unsigned)((block << 24) | offset), value);
}
'''


def harness(linux):
    vc4 = os.path.join(linux, 'drivers/gpu/drm/vc4')
    regs = read(os.path.join(vc4, 'vc4_regs.h'))
    hdmi_regs = read(os.path.join(vc4, 'vc4_hdmi_regs.h'))
    hdmi = read(os.path.join(vc4, 'vc4_hdmi.c'))
    phy = read(os.path.join(vc4, 'vc4_hdmi_phy.c'))
    hvs = read(os.path.join(vc4, 'vc4_hvs.c'))
    crtc = read(os.path.join(vc4, 'vc4_crtc.c'))
    modes = read(os.path.join(linux, 'drivers/gpu/drm/drm_modes.c'))
    out = [STUBS]
    drv = read(os.path.join(vc4, 'vc4_drv.h'))
    out.append(''.join(line + '\n' for line in drv.splitlines()
                       if re.match(r'#define (HVS_UBM_WORD_SIZE|HVS_BOOTLOADER_DLIST_END)\s', line)))
    out.append(''.join(line + '\n' for line in hdmi_regs.splitlines()
                       if re.match(r'#define VC4_HDMI_PACKET_STRIDE\s', line)))
    # vc4_regs.h without its includes.
    out.append(re.sub(r'#include <[^>]*>', '', regs))
    # The HDMI field tables.
    out.append(block_text(hdmi_regs, 'enum vc4_hdmi_regs {', '\n};\n'))
    out.append(block_text(hdmi_regs, 'enum vc4_hdmi_field {', '\n};\n'))
    out.append('struct vc4_hdmi_register { const char *name; enum vc4_hdmi_regs reg; unsigned int offset; };\n')
    out.append(lines_between(hdmi_regs, '#define _VC4_REG(', '_VC4_REG(VC5_RM, reg, offset)\n'))
    out.append(block_text(hdmi_regs, 'static const struct vc4_hdmi_register __maybe_unused vc6_hdmi_hdmi0_fields[]'))
    out.append(block_text(hdmi_regs, 'static const struct vc4_hdmi_register __maybe_unused vc6_hdmi_hdmi1_fields[]'))
    out.append(r'''
static const struct vc4_hdmi_register *hdmi_fields = vc6_hdmi_hdmi0_fields;
static int quiet;
static u32 hdmi_id(int field) { return (hdmi_fields[field].reg << 16) | hdmi_fields[field].offset; }
static void hdmi_write(int field, u32 value)
{
  if (hdmi_fields[field].reg == 0) { printf("BAD %d\n", field); return; }
  files[hdmi_fields[field].reg][hdmi_fields[field].offset / 4] = value;
  if (!quiet)
    printf("W %u %u\n", hdmi_id(field), value);
}
static u32 hdmi_read(int field) { return files[hdmi_fields[field].reg][hdmi_fields[field].offset / 4]; }
#define HDMI_WRITE(field, value) hdmi_write(field, value)
#define HDMI_READ(field) hdmi_read(field)
static void hvs_write(u32 offset, u32 value) { record(9, offset, value); }
static u32 hvs_read(u32 offset) { return files[9][offset / 4]; }
#undef HVS_WRITE
#undef HVS_READ
#define HVS_WRITE(offset, value) hvs_write(offset, value)
#define HVS_READ(offset) hvs_read(offset)
#define writel(value, address) record(11, (u32)((u32 *)(address) - the_dlist) * 4, value)
static u32 the_dlist[4096];
''')
    # The PHY.
    out.append(lines_between(phy, '#define VC4_HDMI_TX_PHY_PLL_CFG_PDIV_SHIFT', 'VC4_MASK(3, 0)\n'))
    out.append(lines_between(phy, '#define VC4_HDMI_RM_OFFSET_ONLY', '54000000\n'))
    out.append(function_text(phy, 'phy_get_rm_offset'))
    out.append(lines_between(phy, '#define VC6_VCO_MIN_FREQ', '(12ULL * 1000 * 1000 * 1000)\n'))
    out.append(function_text(phy, 'vc6_phy_get_vco_freq'))
    out.append(block_text(phy, 'struct vc6_phy_lane_settings {', '\n};\n'))
    out.append(block_text(phy, 'struct vc6_phy_settings {', '\n};\n'))
    out.append(block_text(phy, 'static const struct vc6_phy_settings vc6_hdmi_phy_settings[]'))
    out.append(function_text(phy, 'vc6_phy_get_settings'))
    out.append(function_text(phy, 'vc6_phy_get_channel_settings'))
    out.append(function_text(phy, 'vc6_hdmi_reset_phy'))
    out.append(function_text(phy, 'vc6_hdmi_phy_init'))
    out.append(function_text(phy, 'vc6_hdmi_phy_disable'))
    # HDMI timings and the converter, with vc4_hdmi.c's own field macros.
    out.append(''.join(line + '\n' for line in hdmi.splitlines()
                       if re.match(r'#\s*define\s+(VC4|VC5|VC6)_\w+\s+\S', line) and not line.endswith('\\')))
    out.append(function_text(hdmi, 'vc5_hdmi_set_timings'))
    out.append(block_text(hdmi, 'static const u16 vc5_hdmi_csc_full_rgb_to_rgb[2][3][4]'))
    out.append(function_text(hdmi, 'vc5_hdmi_set_csc_coeffs'))
    # Only the RGB path is taken: the YUV helpers are left empty.
    out.append('static const u16 (*vc5_hdmi_find_yuv_csc_coeffs(struct vc4_hdmi *h, int c, bool l))[4] '
               '{ return 0; }\nstatic void vc5_hdmi_set_csc_coeffs_swap(struct vc4_hdmi *h, const u16 c[3][4]) {}\n')
    out.append(function_text(hdmi, 'vc5_hdmi_csc_setup'))
    # The pixel valve.
    out.append(r'''
struct vc4_pv_data { unsigned int fifo_depth; u8 pixels_per_clock; };
struct vc4_crtc_data { u32 hvs_available_channels; int hvs_output; };
struct drm_crtc_state { struct drm_display_mode adjusted_mode; };
struct drm_crtc { struct drm_device *dev; struct drm_crtc_state *state; };
struct vc4_crtc { struct drm_crtc base; };
struct drm_encoder { int unused; };
struct vc4_encoder { struct drm_encoder base; enum vc4_encoder_type type; u32 clock_select; };
struct drm_atomic_commit { int unused; };
static struct vc4_pv_data the_pv_data = { 64, 1 };
static struct vc4_crtc_data the_crtc_data = { 1, 0 };
static struct vc4_encoder the_encoder = { { 0 }, VC4_ENCODER_TYPE_HDMI0, 1 };
static struct vc4_crtc the_crtc;
#define to_vc4_dev(d) (&the_vc4)
#define to_vc4_encoder(e) (&the_encoder)
#define to_vc4_crtc(c) (&the_crtc)
#define vc4_crtc_to_vc4_pv_data(c) (&the_pv_data)
#define vc4_crtc_to_vc4_crtc_data(c) (&the_crtc_data)
#define CRTC_WRITE(offset, value) record(10, offset, value)
#define CRTC_READ(offset) files[10][(offset) / 4]
#define HVS_FIFO_LATENCY_PIX 6
''')
    out.append(function_text(crtc, 'vc4_get_fifo_full_level'))
    out.append(function_text(crtc, 'vc4_crtc_get_fifo_full_level_bits'))
    out.append(function_text(crtc, 'vc4_crtc_pixelvalve_reset'))
    out.append(re.sub(r'\n\tif \(debug_dump_regs\) \{.*?\n\t\}\n', '\n', function_text(crtc, 'vc4_crtc_config_pv'),
                      flags=re.S).replace('bool debug_dump_regs = false;', ''))
    out.append(function_text(modes, 'drm_mode_set_crtcinfo'))
    # The HVS.
    out.append(lines_between(hvs, '#define CFC1_N_NL_CSC_CTRL(x)', '(0x228 + ((x) * 0x40))\n'))
    out.append('enum { DRM_COLOR_YCBCR_LIMITED_RANGE, DRM_COLOR_YCBCR_FULL_RANGE };\n'
               'enum { DRM_COLOR_YCBCR_BT601, DRM_COLOR_YCBCR_BT709, DRM_COLOR_YCBCR_BT2020 };\n')
    out.append(block_text(hvs, 'struct vc6_csc_coeff_entry {', '\n};\n'))
    out.append(block_text(hvs, 'static const struct vc6_csc_coeff_entry csc_coeffs[2][3]'))
    out.append(function_text(hvs, 'vc6_hvs_hw_init'))
    out.append(function_text(hvs, 'vc4_hvs_cob_init'))
    out.append(lines_between(hvs, '#define VC4_INT_TO_COEFF', '(VC4_LINEAR_PHASE_KERNEL_DWORDS * 2 - 1)\n'))
    out.append(lines_between(hvs, 'static const u32 mitchell_netravali_1_3_1_3_kernel[] =', ');\n'))
    out.append(r'''
struct drm_mm_node { unsigned long start; };
#define drm_mm_insert_node(mm, node, size) ((node)->start = 32, 0)
#define drm_err(...) ((void)0)
struct vc4_crtc_state { struct drm_crtc base; unsigned int assigned_channel; struct drm_mm_node mm; };
static struct vc4_crtc_state the_crtc_state;
#define to_vc4_crtc_state(s) (&the_crtc_state)
''')
    upload = function_text(hvs, 'vc4_hvs_upload_linear_kernel').replace('&hvs->dlist_mm', '0')
    out.append(upload)
    out.append(function_text(hvs, 'vc6_hvs_init_channel'))
    out.append(function_text(hvs, '__vc6_hvs_stop_channel'))
    out.append(main_text())
    return ''.join(out)


def main_text():
    lines = ['\nstatic void constants(void)\n{\n  struct vc4_hvs *hvs = 0; (void)hvs;\n']
    for name, expression in CONSTANTS:
        lines.append('  printf("C %s %%llu\\n", (unsigned long long)(%s));\n' % (name, expression))
    for name, field in HDMI_REGISTERS:
        lines.append('  hdmi_fields = vc6_hdmi_hdmi0_fields; printf("C %s %%u\\n", hdmi_id(%s));\n' % (name, field))
    for name, field in HDMI1_REGISTERS:
        lines.append('  hdmi_fields = vc6_hdmi_hdmi1_fields; printf("C %s %%u\\n", hdmi_id(%s));\n' % (name, field))
    lines.append('  hdmi_fields = vc6_hdmi_hdmi0_fields;\n}\n')
    lines.append('''
static void set_mode(struct drm_display_mode *m, int clock, int hd, int hss, int hse, int ht, int vd, int vss,
                     int vse, int vt, u32 flags)
{
  memset(m, 0, sizeof(*m));
  m->clock = clock; m->hdisplay = hd; m->hsync_start = hss; m->hsync_end = hse; m->htotal = ht;
  m->vdisplay = vd; m->vsync_start = vss; m->vsync_end = vse; m->vtotal = vt; m->flags = flags;
  drm_mode_set_crtcinfo(m, CRTC_INTERLACE_HALVE_V);
}

static const struct vc4_hdmi_variant the_variant = { { PHY_LANE_0, PHY_LANE_1, PHY_LANE_2, PHY_LANE_CK } };

static void tables(void)
{
  struct vc4_hdmi h = { &the_variant };
  unsigned int i, lane;
  for (i = 0; i < ARRAY_SIZE(vc6_hdmi_phy_settings); i++) {
    printf("P %llu %llu", vc6_hdmi_phy_settings[i].min_rate, vc6_hdmi_phy_settings[i].max_rate);
    for (lane = 0; lane < 4; lane++) {
      struct drm_connector_state s;
      /* A rate inside the range (the first starts at 0, which has no
         VCO divider). */
      unsigned long long rate = vc6_hdmi_phy_settings[i].max_rate;
      memset(&s, 0, sizeof(s));
      s.hdmi.tmds_char_rate = rate;
      memset(files, 0, sizeof(files));
      quiet = 1;
      vc6_hdmi_phy_init(&h, &s);
      quiet = 0;
      printf(" %u", files[VC5_PHY][(lane == 3 ? 0x014 : 0x008 + lane * 4) / 4]);
    }
    printf("\\n");
  }
  for (i = 0; i < 6; i++) {
    const struct vc6_csc_coeff_entry *c = &csc_coeffs[i / 3][i % 3];
    unsigned int r, k;
    printf("S");
    for (r = 0; r < 3; r++)
      for (k = 0; k < 5; k++)
        printf(" %u", c->csc[r][k]);
    printf("\\n");
  }
  printf("K");
  for (i = 0; i < ARRAY_SIZE(mitchell_netravali_1_3_1_3_kernel); i++)
    printf(" %u", mitchell_netravali_1_3_1_3_kernel[i]);
  printf("\\n");
  for (i = 0; i < 2; i++) {
    unsigned int r, k;
    printf("R");
    for (r = 0; r < 3; r++)
      for (k = 0; k < 4; k++)
        printf(" %u", vc5_hdmi_csc_full_rgb_to_rgb[i][r][k]);
    printf("\\n");
  }
}

int main(void)
{
  struct vc4_hdmi h = { &the_variant };
  struct drm_connector_state s;
  struct drm_display_mode m;
  struct drm_crtc_state crtc_state;
  struct vc4_hvs hvs_record = { &the_vc4, 0, the_dlist };
  struct drm_mm_node space;
  struct vc4_hvs *hvs = &hvs_record;
  unsigned int i;
  setvbuf(stdout, 0, _IONBF, 0);
  the_vc4.gen = VC4_GEN_6_C;
  h.connector.dev = &the_drm;
  the_crtc.base.dev = &the_drm;
  the_crtc.base.state = &crtc_state;
  the_crtc_state.base.state = &crtc_state;
  constants();
  tables();
''')
    for rate in PHY_RATES:
        lines.append('  memset(files, 0, sizeof(files)); memset(&s, 0, sizeof(s)); s.hdmi.tmds_char_rate = %dULL;\n'
                     '  printf("B Phy%d\\n"); vc6_hdmi_phy_init(&h, &s); printf("E\\n");\n' % (rate, rate))
    lines.append('  memset(files, 0, sizeof(files)); printf("B PhyDisable\\n"); vc6_hdmi_phy_disable(&h); '
                 'printf("E\\n");\n')
    for name, clock, hd, hss, hse, ht, vd, vss, vse, vt, flags in MODES:
        mode = '%d, %d, %d, %d, %d, %d, %d, %d, %d, %d' % (clock, hd, hss, hse, ht, vd, vss, vse, vt, flags)
        for bpc in (8, 10, 12):
            lines.append('  set_mode(&m, %s); memset(files, 0, sizeof(files)); memset(&s, 0, sizeof(s));\n'
                         '  s.hdmi.output_bpc = %d; printf("B Timings%s%d\\n"); vc5_hdmi_set_timings(&h, &s, &m); '
                         'printf("E\\n");\n' % (mode, bpc, name, bpc))
        lines.append('  set_mode(&crtc_state.adjusted_mode, %s); memset(files, 0, sizeof(files));\n'
                     '  files[10][0] = PV_CONTROL_EN;\n'
                     '  printf("B PixelValve%s\\n"); vc4_crtc_config_pv(&the_crtc.base, &the_encoder.base, 0); '
                     'printf("E\\n");\n' % (mode, name))
        for gen, step in (('VC4_GEN_6_C', 'C'), ('VC4_GEN_6_D', 'D')):
            for channel in (0, 1):
                lines.append('  the_vc4.gen = %s; set_mode(&crtc_state.adjusted_mode, %s); '
                             'memset(files, 0, sizeof(files));\n'
                             '  the_crtc_state.assigned_channel = %d;\n'
                             '  printf("B HvsChannel%s%s%d\\n"); vc6_hvs_init_channel(&hvs_record, &the_crtc.base, '
                             '&crtc_state.adjusted_mode, false); printf("E\\n"); the_vc4.gen = VC4_GEN_6_C;\n'
                             % (gen, mode, channel, step, name, channel))
    for limited in (0, 1):
        lines.append('  memset(files, 0, sizeof(files)); memset(&s, 0, sizeof(s)); s.hdmi.is_limited_range = %d;\n'
                     '  s.hdmi.output_format = DRM_OUTPUT_COLOR_FORMAT_RGB444;\n'
                     '  printf("B Csc%d\\n"); vc5_hdmi_csc_setup(&h, &s, &m); printf("E\\n");\n'
                     % (limited, limited))
    for gen, step in (('VC4_GEN_6_C', 'C'), ('VC4_GEN_6_D', 'D')):
        lines.append('  the_vc4.gen = %s; memset(files, 0, sizeof(files));\n'
                     '  printf("B HvsInit%s\\n"); vc6_hvs_hw_init(&hvs_record); vc4_hvs_cob_init(&hvs_record); '
                     'printf("E\\n");\n' % (gen, step))
        for channel in (0, 1, 2):
            lines.append('  memset(files, 0, sizeof(files)); files[9][SCALER6_DISPX_CTRL0(%d) / 4] = '
                         'SCALER6_DISPX_CTRL0_ENB | 0x1234;\n'
                         '  printf("B HvsStop%s%d\\n"); '
                         '__vc6_hvs_stop_channel(hvs, %d); printf("E\\n");\n' % (channel, step, channel, channel))
    lines.append('  the_vc4.gen = VC4_GEN_6_C; memset(files, 0, sizeof(files));\n'
                 '  printf("B KernelUpload\\n"); vc4_hvs_upload_linear_kernel(&hvs_record, &space, '
                 'mitchell_netravali_1_3_1_3_kernel); printf("E\\n");\n')
    lines.append('  (void)i;\n  return 0;\n}\n')
    return ''.join(lines)


def compile_and_run(source):
    with tempfile.TemporaryDirectory() as work:
        path = os.path.join(work, 'vc4.c')
        with open(path, 'w') as stream:
            stream.write(source)
        program = os.path.join(work, 'vc4')
        build = subprocess.run(['cc', '-O0', '-w', '-o', program, path], capture_output=True, text=True)
        if build.returncode != 0:
            sys.stderr.write(build.stderr[:6000])
            sys.exit('the harness did not compile')
        run = subprocess.run([program], capture_output=True, text=True)
        if run.returncode != 0:
            sys.exit('the harness failed')
        return run.stdout.splitlines()


def write_tables(lines):
    phy = [line.split()[1:] for line in lines if line.startswith('P ')]
    csc = [line.split()[1:] for line in lines if line.startswith('S ')]
    kernel = [line.split()[1:] for line in lines if line.startswith('K ')][0]
    rgb = [line.split()[1:] for line in lines if line.startswith('R ')]
    out = [LICENSE, '\n{ Written by tools/Vc4Test/make-vc4-values.py from Linux 7.3.7\'s vc4 driver: do not edit. }\n\n']
    out.append('const\n')
    out.append('  { vc6_hdmi_phy_settings: TMDS rates from, to, and the four lanes\' words\n'
               '    (TX_PHY_CTL_0, _1, _2, _CK) vc6_hdmi_phy_init writes for them. }\n')
    out.append('  PhyRangeCount = %d;\n' % len(phy))
    out.append('  PhyRanges: array[0..PhyRangeCount - 1] of TPhyRange = (\n')
    rows = []
    for row in phy:
        rows.append('    (MinimumHertz: %s; MaximumHertz: %s; Lanes: ($%08X, $%08X, $%08X, $%08X))'
                    % (row[0], row[1], int(row[2]), int(row[3]), int(row[4]), int(row[5])))
    out.append(',\n'.join(rows) + ');\n')
    out.append('  { csc_coeffs[range][colour space], three rows of five, for the C\n'
               '    stepping\'s converters 0-5 (range limited first). }\n')
    out.append('  HvsCscCoefficients: array[0..5, 0..14] of LongWord = (\n')
    out.append(',\n'.join('    (' + ', '.join('$%08X' % int(v) for v in row) + ')' for row in csc) + ');\n')
    out.append('  { mitchell_netravali_1_3_1_3_kernel (its six words; the upload mirrors\n'
               '    five of them after). }\n')
    out.append('  HvsKernelHalfWords = %d;\n' % len(kernel))
    out.append('  HvsFilterKernel: array[0..HvsKernelHalfWords - 1] of LongWord = (' +
               ', '.join('$%08X' % int(v) for v in kernel) + ');\n')
    out.append('  { vc5_hdmi_csc_full_rgb_to_rgb[limited range]. }\n')
    out.append('  HdmiRgbCsc: array[0..1, 0..11] of Word = (\n')
    out.append(',\n'.join('    (' + ', '.join('$%04X' % int(v) for v in row) + ')' for row in rgb) + ');\n')
    with open(TABLE_OUTPUT, 'w') as stream:
        stream.write(''.join(out))


def write_test(lines):
    out = [LICENSE, '\n{ Written by tools/Vc4Test/make-vc4-values.py from Linux 7.3.7\'s vc4 driver: do not edit. }\n\n']
    constants = [line.split() for line in lines if line.startswith('C ')]
    scenarios = []
    current = None
    for line in lines:
        if line.startswith('B '):
            current = [line.split()[1], []]
        elif line.startswith('W ') and current is not None:
            _, register, value = line.split()
            current[1].append((int(register), int(value)))
        elif line.startswith('BAD'):
            sys.exit('a field the table lacks: ' + line)
        elif line == 'E':
            scenarios.append(current)
            current = None
    out.append('procedure CheckLinuxConstants;\nbegin\n')
    for _, name, value in constants:
        out.append("  CheckConstant('%s', %s, %s);\n" % (name, name, value))
    out.append('end;\n\n')
    out.append('const\n')
    for name, writes in scenarios:
        out.append('  Linux%sCount = %d;\n' % (name, len(writes)))
        if writes:
            out.append('  Linux%s: array[0..%d] of TRegisterWrite = (\n' % (name, len(writes) - 1))
            out.append(',\n'.join('    (Register: $%08X; Value: $%08X)' % (r, v) for r, v in writes) + ');\n')
    with open(TEST_OUTPUT, 'w') as stream:
        stream.write(''.join(out))
    return len(constants), len(scenarios)


def main():
    linux = sys.argv[1] if len(sys.argv) > 1 else DEFAULT
    lines = compile_and_run(harness(linux))
    write_tables(lines)
    count, scenarios = write_test(lines)
    print('%d constants, %d scenarios' % (count, scenarios))


if __name__ == '__main__':
    main()
