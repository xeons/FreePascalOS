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
      vc6_hvs_init_channel, __vc6_hvs_stop_channel, the kernel upload,
      vc4_hdmi's runtime resume and suspend, and full modesets through
      vc4_crtc_atomic_enable and vc4_crtc_disable with the encoder's
      hooks, the clocks, SCDC and reset line recorded as writes),
      the functions copied out of the sources' text and compiled with
      stand-ins that record each write. Reads return what was last
      written (0 at first), as the host test's register file does;
      and, from a second program built with Linux's drm_mm.c and
      lib/rbtree.c, the planes: vc4_plane_atomic_check's display lists
      (vc6_plane_mode_set with drm_atomic_helper_check_plane_state's
      clipping, the LBM and UPM allocations, the loads), drm_mm's best
      fit in four runs of inserts and removals, and commits through
      vc4_hvs_atomic_check and vc4_hvs_atomic_flush. The formats'
      table (hvs_formats with drm_fourcc.c's facts) goes to the tables.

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
enum drm_output_color_format { DRM_OUTPUT_COLOR_FORMAT_RGB444, DRM_OUTPUT_COLOR_FORMAT_YCBCR444, DRM_OUTPUT_COLOR_FORMAT_YCBCR422,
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
struct drm_atomic_commit;
struct drm_connector_state;
struct drm_display_info { bool is_hdmi; bool has_hdmi_infoframe;
  struct { struct { bool supported; struct { bool supported; } scrambling; } scdc; } hdmi; };
struct drm_connector {
  struct drm_device *dev; struct drm_connector_state *state; struct drm_display_info display_info;
};
struct drm_connector_state {
  struct { unsigned long long tmds_char_rate; unsigned int output_bpc; int output_format; bool is_limited_range; } hdmi;
  int colorspace;
};
enum vc4_hdmi_phy_channel { PHY_LANE_0 = 0, PHY_LANE_1, PHY_LANE_2, PHY_LANE_CK };
struct vc4_hdmi;
struct vc4_hdmi_register;
struct vc4_hdmi_variant { enum vc4_hdmi_phy_channel phy_lane_mapping[4];
  void (*csc_setup)(struct vc4_hdmi *, struct drm_connector_state *, const struct drm_display_mode *);
  void (*reset)(struct vc4_hdmi *);
  void (*set_timings)(struct vc4_hdmi *, struct drm_connector_state *, const struct drm_display_mode *);
  void (*phy_init)(struct vc4_hdmi *, struct drm_connector_state *);
  void (*phy_disable)(struct vc4_hdmi *);
  const struct vc4_hdmi_register *registers;
};
struct clk { int id; };
struct vc4_hdmi { const struct vc4_hdmi_variant *variant; struct drm_connector connector; int hw_lock;
  struct drm_display_mode saved_adjusted_mode; unsigned int output_bpc; int output_format; int mutex;
  struct { int dev; } *pdev; struct clk *hsm_clock, *pixel_clock, *pixel_bvb_clock, *audio_clock;
  bool packet_ram_enabled, scdc_enabled; int scrambling_work; void *reset; };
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
struct drm_crtc_state { struct drm_display_mode adjusted_mode; struct { int pipe; } *event; };
struct drm_crtc { struct drm_device *dev; struct drm_crtc_state *state; };
struct vc4_crtc { struct drm_crtc base; int irq_lock; u32 current_dlist; bool feeds_txp; void *event; };
struct drm_encoder { int unused; };
struct vc4_encoder { struct drm_encoder base; enum vc4_encoder_type type; u32 clock_select;
  void (*pre_crtc_configure)(struct drm_encoder *, struct drm_atomic_commit *);
  void (*pre_crtc_enable)(struct drm_encoder *, struct drm_atomic_commit *);
  void (*post_crtc_enable)(struct drm_encoder *, struct drm_atomic_commit *);
  void (*post_crtc_disable)(struct drm_encoder *, struct drm_atomic_commit *);
  void (*post_crtc_powerdown)(struct drm_encoder *, struct drm_atomic_commit *);
};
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
struct vc4_crtc_state { struct drm_crtc base; unsigned int assigned_channel; struct drm_mm_node mm; bool txp_armed; };
static struct vc4_crtc_state the_crtc_state;
#define to_vc4_crtc_state(s) (&the_crtc_state)
''')
    upload = function_text(hvs, 'vc4_hvs_upload_linear_kernel').replace('&hvs->dlist_mm', '0')
    out.append(upload)
    out.append(function_text(hvs, 'vc6_hvs_init_channel'))
    out.append(function_text(hvs, '__vc6_hvs_stop_channel'))
    out.append(encoder_text(linux, hdmi, hvs, crtc))
    out.append(main_text())
    return ''.join(out)


# The infoframes the modeset scenarios send (AVI and SPD as
# hdmi_infoframe_pack would lay them out: any bytes do for the path).
TEST_PACKETS = [
    (0x82, [0x82, 0x02, 0x0D, 0x37, 0x10, 0x28, 0x00, 0x10, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]),
    (0x83, [0x83, 0x01, 0x19, 0x60] + [ord(c) for c in 'FreePascalOS\0\0\0\0Videocore'] + [0x00, 0x00, 0x09]),
]

# Full modesets: name, mode (as MODES), channel/port, stepping, HDMI or
# DVI, the sink scrambles.
MODESETS = [
    ('Hd1080', 0, 'C', True, False), ('Hd1080', 0, 'D', True, False), ('Hd1080', 1, 'D', True, False),
    ('Vga', 0, 'C', False, False), ('Uhd2160', 0, 'D', True, True), ('Uhd2160', 1, 'C', True, False),
    ('Hd720', 1, 'C', True, True),
]


def encoder_text(linux, hdmi, hvs, crtc):
    """vc4_hdmi's encoder hooks and vc4_crtc's enable and disable,
    with the clocks, SCDC, reset line and runtime power recorded."""
    helper = read(os.path.join(linux, 'drivers/gpu/drm/display/drm_hdmi_helper.c'))
    out = [r'''
#undef writel
static void raw_write(uintptr_t address, u32 value)
{
  files[(address >> 16) & 15][(address & 0xffff) / 4] = value;
  printf("W %u %u\n", (unsigned)address, value);
}
#define writel(value, address) raw_write((uintptr_t)(address), value)
#define __vc4_hdmi_get_field_base(h, reg) ((void __iomem *)(uintptr_t)((u32)(reg) << 16))
static struct clk the_clocks[5] = { { 0 }, { 1 }, { 2 }, { 3 }, { 4 } };
static int clk_op(struct clk *c, int op, unsigned long long rate)
{
  printf("W %u %u\n", 0x7E000000u | (c->id << 8) | op, (u32)(rate / 1000));
  return 0;
}
#define clk_set_min_rate(c, r) clk_op(c, 1, r)
#define clk_set_rate(c, r) clk_op(c, 2, r)
#define clk_prepare_enable(c) clk_op(c, 3, 0)
#define clk_disable_unprepare(c) clk_op(c, 4, 0)
#define clk_get_rate(c) 1
static void scdc(int kind, bool on) { printf("W %u %u\n", 0x7D000000u | kind, (u32)on); }
#define drm_scdc_set_high_tmds_clock_ratio(c, on) scdc(1, on)
#define drm_scdc_set_scrambling(c, on) scdc(2, on)
#define reset_control_reset(r) printf("W %u %u\n", 0x7C000001u, 1u)
#define mutex_lock(m) ((void)0)
#define mutex_unlock(m) ((void)0)
#define mdelay(m) ((void)0)
#define usleep_range(a, b) ((void)0)
#define wait_for(cond, ms) ({ (void)(cond); 0; })
#define pm_runtime_resume_and_get(d) 0
#define pm_runtime_put(d) 0
#define queue_delayed_work(...) ((void)0)
#define cancel_delayed_work_sync(w) ((void)0)
#define msecs_to_jiffies(m) (m)
#define vc4_hdmi_cec_update_clk_div(h) ((void)0)
#define encoder_to_vc4_hdmi(e) (&the_hdmi)
#define connector_to_vc4_hdmi(c) (&the_hdmi)
#define dev_get_drvdata(d) (&the_hdmi)
#define drm_atomic_get_new_connector_state(s, c) ((c)->state)
#define drm_atomic_get_new_crtc_state(s, c) ((c)->state)
#define drm_match_cea_mode(m) 0
#define DIV_ROUND_CLOSEST_ULL(x, d) ((unsigned long long)(((unsigned long long)(x) + ((d) / 2)) / (d)))
#define drm_crtc_vblank_on(c) ((void)0)
#define require_hvs_enabled(d) ((void)0)
#define drm_dbg(...) ((void)0)
#define drm_crtc_index(c) 0
#define drm_crtc_vblank_get(c) 0
#define vc4_get_crtc_encoder(c, s) (&the_encoder.base)
#define __vc4_hvs_stop_channel(h, c) ((void)0)
#define max_t(t, a, b) ((t)(a) > (t)(b) ? (t)(a) : (t)(b))
#define div_u64(a, b) ((unsigned long long)(a) / (b))
enum hdmi_infoframe_type { HDMI_INFOFRAME_TYPE_VENDOR = 0x81, HDMI_INFOFRAME_TYPE_AVI = 0x82,
  HDMI_INFOFRAME_TYPE_SPD = 0x83, HDMI_INFOFRAME_TYPE_AUDIO = 0x84, HDMI_INFOFRAME_TYPE_DRM = 0x87 };
int system_percpu_wq;
static struct vc4_hdmi the_hdmi;
static int drm_atomic_helper_connector_hdmi_update_infoframes(struct drm_connector *connector,
                                                              struct drm_atomic_commit *state);
''']
    out.append(''.join(line + '\n' for line in hdmi.splitlines()
                       if re.match(r'#define (HSM_MIN_CLOCK_FREQ|HDMI_14_MAX_TMDS_CLK|SCRAMBLING_POLLING_DELAY_MS)\s',
                                   line)))
    out.append(function_text(helper, 'drm_hdmi_compute_mode_clock'))
    for name in ('vc4_hdmi_supports_scrambling', 'vc4_hdmi_mode_needs_scrambling', 'vc4_hdmi_enable_scrambling',
                 'vc4_hdmi_disable_scrambling', 'vc4_hdmi_recenter_fifo', 'vc4_hdmi_stop_packet',
                 'vc4_hdmi_write_infoframe', 'vc5_hdmi_reset', 'vc4_hdmi_runtime_suspend',
                 'vc4_hdmi_runtime_resume', 'vc4_hdmi_encoder_pre_crtc_configure',
                 'vc4_hdmi_encoder_pre_crtc_enable', 'vc4_hdmi_encoder_post_crtc_enable',
                 'vc4_hdmi_encoder_post_crtc_disable', 'vc4_hdmi_encoder_post_crtc_powerdown',
                 'vc5_hdmi_hp_detect'):
        out.append(function_text(hdmi, name))
    packets = []
    for kind, data in TEST_PACKETS:
        packets.append('  { static const u8 b[] = { %s }; vc4_hdmi_write_infoframe(connector, 0x%02x, b, sizeof(b)); }\n'
                       % (', '.join(str(v) for v in data), kind))
    out.append('static int drm_atomic_helper_connector_hdmi_update_infoframes(struct drm_connector *connector,\n'
               '                                                              struct drm_atomic_commit *state)\n'
               '{\n  if (!connector->display_info.is_hdmi) return 0;\n' + ''.join(packets) + '  return 0;\n}\n')
    for name in ('vc4_hvs_install_dlist', 'vc4_hvs_update_dlist', 'vc4_hvs_atomic_enable', 'vc4_hvs_stop_channel'):
        out.append(function_text(hvs, name).replace('vc4_hvs_init_channel(vc4->hvs, crtc, mode, oneshot)', '0'))
    out.append(function_text(crtc, 'vc4_crtc_disable'))
    out.append(function_text(crtc, 'vc4_crtc_atomic_enable'))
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
    lines.append(modeset_text())
    lines.append('  (void)i;\n  return 0;\n}\n')
    return ''.join(lines)


def modeset_text():
    modes = {entry[0]: entry for entry in MODES}
    lines = ['''  {
    static struct vc4_hdmi_variant full = { { PHY_LANE_0, PHY_LANE_1, PHY_LANE_2, PHY_LANE_CK },
      vc5_hdmi_csc_setup, vc5_hdmi_reset, vc5_hdmi_set_timings, vc6_hdmi_phy_init, vc6_hdmi_phy_disable };
    static struct drm_connector_state cs;
    static struct { int dev; } pdev;
    the_hdmi.variant = &full;
    the_hdmi.connector.dev = &the_drm;
    the_hdmi.connector.state = &cs;
    the_hdmi.pdev = (void *)&pdev;
    the_hdmi.hsm_clock = &the_clocks[1]; the_hdmi.pixel_clock = &the_clocks[2];
    the_hdmi.pixel_bvb_clock = &the_clocks[3]; the_hdmi.audio_clock = &the_clocks[4];
    the_encoder.pre_crtc_configure = vc4_hdmi_encoder_pre_crtc_configure;
    the_encoder.pre_crtc_enable = vc4_hdmi_encoder_pre_crtc_enable;
    the_encoder.post_crtc_enable = vc4_hdmi_encoder_post_crtc_enable;
    the_encoder.post_crtc_disable = vc4_hdmi_encoder_post_crtc_disable;
    the_encoder.post_crtc_powerdown = vc4_hdmi_encoder_post_crtc_powerdown;
    the_vc4.hvs = &hvs_record;
    crtc_state.event = 0;
''']
    for gen, step in (('VC4_GEN_6_C', 'C'), ('VC4_GEN_6_D', 'D')):
        lines.append('    the_vc4.gen = %s; hdmi_fields = vc6_hdmi_hdmi0_fields; full.registers = hdmi_fields;\n'
                     '    memset(files, 0, sizeof(files));\n'
                     '    printf("B HdmiResume%s\\n"); vc4_hdmi_runtime_resume(0); vc4_hdmi_runtime_suspend(0); '
                     'printf("E\\n");\n' % (gen, step))
    for name, port, step, is_hdmi, scrambles in MODESETS:
        entry = modes[name]
        mode = ', '.join(str(v) for v in entry[1:])
        lines.append('    the_vc4.gen = %s; hdmi_fields = %s; full.registers = hdmi_fields; memset(files, 0, sizeof(files));\n'
                     % ('VC4_GEN_6_D' if step == 'D' else 'VC4_GEN_6_C',
                        'vc6_hdmi_hdmi1_fields' if port else 'vc6_hdmi_hdmi0_fields'))
        lines.append('    set_mode(&crtc_state.adjusted_mode, %s); the_hdmi.saved_adjusted_mode = crtc_state.adjusted_mode;\n'
                     % mode)
        lines.append('    memset(&cs, 0, sizeof(cs)); cs.hdmi.output_bpc = 8; '
                     'cs.hdmi.output_format = DRM_OUTPUT_COLOR_FORMAT_RGB444;\n'
                     '    cs.hdmi.tmds_char_rate = drm_hdmi_compute_mode_clock(&crtc_state.adjusted_mode, 8, '
                     'DRM_OUTPUT_COLOR_FORMAT_RGB444);\n'
                     '    the_hdmi.output_bpc = 8; the_hdmi.output_format = DRM_OUTPUT_COLOR_FORMAT_RGB444; '
                     'the_hdmi.scdc_enabled = true;\n'
                     '    the_hdmi.connector.display_info.is_hdmi = %d;\n'
                     '    the_hdmi.connector.display_info.hdmi.scdc.supported = %d;\n'
                     '    the_hdmi.connector.display_info.hdmi.scdc.scrambling.supported = %d;\n'
                     '    the_crtc_state.assigned_channel = %d; the_crtc_state.mm.start = 43;\n'
                     % (is_hdmi, scrambles, scrambles, port))
        lines.append('    printf("B Modeset%s%d%s\\n"); vc4_crtc_atomic_enable(&the_crtc.base, 0);\n'
                     '    vc4_crtc_disable(&the_crtc.base, &the_encoder.base, 0, %d); printf("E\\n");\n'
                     % (name, port, step, port))
    lines.append('  }\n')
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
    formats = [line.split()[1:] for line in lines if line.startswith('F ')]
    formats = [row for row in formats if row[5] == '1' and row[6] == '0']
    out.append('  { hvs_formats\'s one-plane RGB formats: DRM_FORMAT_*, HVS_PIXEL_FORMAT_*,\n'
               '    pixel_order_hvs5, and drm_fourcc.c\'s cpp and has_alpha. }\n')
    out.append('  HvsFormatCount = %d;\n' % len(formats))
    out.append('  HvsFormats: array[0..HvsFormatCount - 1] of TVc4Format = (\n')
    out.append(',\n'.join('    (Drm: $%08X; Hvs: %s; Order: %s; BytesPerPixel: %s; HasAlpha: %s)'
                           % (int(row[0]), row[1], row[2], row[3], 'True' if row[4] == '1' else 'False')
                           for row in formats) + ');\n')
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
    out.append(plane_inputs_text())
    with open(TEST_OUTPUT, 'w') as stream:
        stream.write(''.join(out))
    return len(constants), len(scenarios)


FOURCC = {'XRGB8888': 'XR24', 'ARGB8888': 'AR24', 'XBGR8888': 'XB24', 'ABGR8888': 'AB24', 'RGB565': 'RG16'}


def plane_inputs_text():
    """What the plane, allocator and commit scenarios set, for the
    Pascal side to set the same."""
    out = ['  TestPacketCount = %d;\n  TestPackets: array[0..TestPacketCount - 1] of THdmiPacket = (\n' % len(TEST_PACKETS)]
    rows = []
    for kind, data in TEST_PACKETS:
        padded = data + [0] * (0x24 - len(data))
        rows.append('    (Kind: $%02X; Length: %d; Bytes: (%s))' % (kind, len(data), ', '.join(str(v) for v in padded)))
    out.append(',\n'.join(rows) + ');\n')
    out += ['  TestModeWidth = %d;\n  TestModeHeight = %d;\n  TestModeClock = %d;\n  TestModeHtotal = %d;\n'
           '  TestModeVtotal = %d;\n' % PLANE_MODE]
    out.append('  TestPlaneCount = %d;\n' % len(PLANES))
    out.append('  TestPlanes: array[0..TestPlaneCount - 1] of TTestPlane = (\n')
    rows = []
    for (name, fmt, fb_w, fb_h, pitch, offset, address, sx, sy, sw, sh, cx, cy, cw, ch, rotation) in PLANES:
        code = FOURCC[fmt]
        fourcc = ord(code[0]) | ord(code[1]) << 8 | ord(code[2]) << 16 | ord(code[3]) << 24
        rows.append("    (Name: '%s'; Format: $%08X; FramebufferWidth: %d; FramebufferHeight: %d; Pitch: %d; "
                    "Offset: %d; Address: $%X; SourceX: $%X; SourceY: $%X; SourceWidth: $%X; SourceHeight: $%X; "
                    "CrtcX: %d; CrtcY: %d; CrtcWidth: %d; CrtcHeight: %d; Rotation: $%X)"
                    % (name, fourcc, fb_w, fb_h, pitch, offset, address, sx, sy, sw, sh, cx, cy, cw, ch, rotation))
    out.append(',\n'.join(rows) + ');\n')
    for name, start, size, alignment, steps in ALLOCATORS:
        out.append('  Test%sStart = %d;\n  Test%sSize = %d;\n  Test%sAlignment = %d;\n'
                   % (name, start, name, size, name, alignment))
        out.append('  Test%s: array[0..%d] of TAllocatorStep = (\n' % (name, len(steps) - 1))
        out.append(',\n'.join('    (Slot: %d; Size: %d)' % step for step in steps) + ');\n')
    names = [entry[0] for entry in PLANES]
    for name, commits in COMMITS:
        rows = []
        for number, commit in enumerate(commits):
            ranks = sorted((zpos, slot) for slot, _, zpos in commit)
            for slot, plane_name, zpos in commit:
                rows.append('    (Commit: %d; Slot: %d; Plane: %d; Rank: %d)'
                            % (number, slot, names.index(plane_name), ranks.index((zpos, slot))))
        out.append('  Test%sCommits = %d;\n' % (name, len(commits)))
        out.append('  Test%s: array[0..%d] of TTestCommitPlane = (\n' % (name, len(rows) - 1))
        out.append(',\n'.join(rows) + ');\n')
    # The scenarios run.
    out.append('\nprocedure RunPlaneCases;\nbegin\n')
    for step in ('C', 'D'):
        for index, entry in enumerate(PLANES):
            out.append("  PlaneCase('Plane%s%s', %d, %s, LinuxPlane%s%s, LinuxPlane%s%sCount);\n"
                       % (entry[0], step, index, 'True' if step == 'D' else 'False', entry[0], step, entry[0], step))
    for name, start, size, alignment, steps in ALLOCATORS:
        out.append("  AllocatorCase('Allocator%s', Test%s, Test%sStart, Test%sSize, Test%sAlignment, "
                   "LinuxAllocator%s, LinuxAllocator%sCount);\n" % (name, name, name, name, name, name, name))
    for step in ('C', 'D'):
        for name, commits in COMMITS:
            out.append("  CommitCase('%s%s', %s, Test%s, Test%sCommits, Linux%s%s, Linux%s%sCount);\n"
                       % (name, step, 'True' if step == 'D' else 'False', name, name, name, step, name, step))
    for name, port, step, is_hdmi, scrambles in MODESETS:
        entry = [m for m in MODES if m[0] == name][0]
        out.append("  ModesetCase('Modeset%s%d%s', Mode(%s), %d, %s, %s, %s, LinuxModeset%s%d%s, LinuxModeset%s%d%sCount);\n"
                   % (name, port, step, ', '.join(str(v) for v in entry[1:]), port,
                      'True' if step == 'D' else 'False', 'True' if is_hdmi else 'False',
                      'True' if scrambles else 'False', name, port, step, name, port, step))
    for step in ('C', 'D'):
        out.append("  ResumeCase('HdmiResume%s', LinuxHdmiResume%s, LinuxHdmiResume%sCount);\n" % (step, step, step))
    out.append('end;\n')
    return ''.join(out)



# --- The planes: vc6_plane_mode_set, the HVS's three allocators (drm_mm)
# and vc4_hvs_atomic_flush, built apart from the register harness with
# Linux's own drm_mm.c and lib/rbtree.c.

# The headers drm_mm.c and rbtree.c reach, as empty files or stand-ins.
MM_STUB_HEADERS = ['linux/export.h', 'linux/seq_file.h', 'linux/slab.h', 'linux/stacktrace.h', 'linux/bug.h',
                   'linux/limits.h', 'linux/mm_types.h', 'linux/spinlock.h', 'linux/stackdepot.h',
                   'linux/compiler.h', 'linux/rcupdate.h', 'linux/stddef.h', 'linux/poison.h', 'linux/const.h',
                   'linux/container_of.h', 'asm/barrier.h', 'drm/drm_print.h']

MM_TYPES = r'''
#ifndef STUB_TYPES
#define STUB_TYPES
#include <stdint.h>
#include <stdbool.h>
#include <stddef.h>
#include <string.h>
#include <stdlib.h>
typedef uint8_t u8; typedef uint16_t u16; typedef uint32_t u32; typedef uint64_t u64;
typedef int64_t s64; typedef int32_t s32; typedef int16_t s16;
typedef uint32_t __u32; typedef uint64_t __u64;
typedef unsigned int gfp_t;
typedef u64 dma_addr_t;
struct list_head { struct list_head *next, *prev; };
struct hlist_head { struct hlist_node *first; };
struct hlist_node { struct hlist_node *next, **pprev; };
#define __always_inline inline
#define WRITE_ONCE(x, v) ((x) = (v))
#define READ_ONCE(x) (x)
#define likely(x) (x)
#define unlikely(x) (x)
#define BUILD_BUG_ON_INVALID(e) ((void)(sizeof((long)(e))))
#define BUG_ON(x) ((void)(x))
#define WARN_ON(x) (x)
#define WARN_ON_ONCE(x) (x)
#define WARN(c, ...) (c)
#define EXPORT_SYMBOL(x)
#define EXPORT_SYMBOL_GPL(x)
#define container_of(ptr, type, member) ((type *)((char *)(ptr) - offsetof(type, member)))
#define container_of_const(ptr, type, member) container_of(ptr, type, member)
#define rcu_assign_pointer(p, v) ((p) = (v))
#define rcu_dereference_raw(p) (p)
#define __context_unsafe(...)
#define U64_MAX UINT64_MAX
#define INT_MAX 2147483647
#define max(a, b) ((a) > (b) ? (a) : (b))
#define min(a, b) ((a) < (b) ? (a) : (b))
#define max_t(t, a, b) ((t)(a) > (t)(b) ? (t)(a) : (t)(b))
#define min_t(t, a, b) ((t)(a) < (t)(b) ? (t)(a) : (t)(b))
#define is_power_of_2(n) ((n) != 0 && (((n) & ((n) - 1)) == 0))
#define EINVAL 22
#define ENOSPC 28
#define ERANGE 34
static inline u64 div64_u64_rem(u64 a, u64 b, u64 *r) { *r = a % b; return a / b; }
#define POISON_POINTER_DELTA 0
#define LIST_POISON1 ((void *) 0x100)
#define LIST_POISON2 ((void *) 0x122)
#define smp_load_acquire(p) (*(p))
#define smp_store_release(p, v) (*(p) = (v))
#define BIT(n) (1UL << (n))
#define __maybe_unused
#define __set_bit(n, a) (*(a) |= (1UL << (n)))
#define __clear_bit(n, a) (*(a) &= ~(1UL << (n)))
#define clear_bit_unlock(n, a) __clear_bit(n, a)
#define test_bit(n, a) ((*(a) >> (n)) & 1)
#define drm_printf(...) ((void)0)
#define rb_entry_safe(ptr, type, member) \
  ({ typeof(ptr) ____ptr = (ptr); ____ptr ? rb_entry(____ptr, type, member) : NULL; })
#endif
'''

PLANE_STUBS = r'''
#include <stdio.h>
#include <linux/types.h>
#include <drm/drm_mm.h>
#define __iomem
#define BIT_ULL(n) (1ULL << (n))
#define GENMASK(h, l) ((u32)(((~0ULL) << (l)) & (~0ULL >> (63 - (h)))))
#define FIELD_PREP(mask, val) ((u32)((((u64)(val)) << __builtin_ctz(mask)) & (mask)))
#define FIELD_GET(mask, reg) ((u32)(((reg) & (mask)) >> __builtin_ctz(mask)))
#define FIELD_FIT(mask, val) (!((((u64)(val)) << __builtin_ctz(mask)) & ~(u64)(mask)))
#define WARN_ONCE(x, ...) (x)
#define ARRAY_SIZE(a) (sizeof(a) / sizeof((a)[0]))
#define DIV_ROUND_UP(n, d) (((n) + (d) - 1) / (d))
#define DIV_ROUND_UP_ULL(n, d) ((u64)(((u64)(n) + (d) - 1) / (d)))
#define DIV_ROUND_DOWN_ULL(n, d) ((u64)((u64)(n) / (d)))
#define DIV_ROUND_CLOSEST(x, d) (((x) + ((d) / 2)) / (d))
#define DIV_ROUND_CLOSEST_ULL(x, d) ((u64)(((u64)(x) + ((d) / 2)) / (d)))
#define round_up(x, y) ((((x) - 1) | ((y) - 1)) + 1)
#define roundup(x, y) ((((x) + ((y) - 1)) / (y)) * (y))
#define ALIGN(x, a) (((x) + (a) - 1) & ~((typeof(x))(a) - 1))
#define upper_32_bits(n) ((u32)(((n) >> 16) >> 16))
#define lower_32_bits(n) ((u32)((n) & 0xffffffff))
#define mul_u32_u32(a, b) ((u64)(a) * (u64)(b))
#define check_mul_overflow(a, b, d) __builtin_mul_overflow(a, b, d)
#define ffs(x) __builtin_ffs(x)
#define spin_lock_irqsave(l, f) ((void)(f = 0))
#define spin_unlock_irqrestore(l, f) ((void)(f))
#define drm_dev_enter(d, i) (*(i) = 0, 1)
#define drm_dev_exit(i) ((void)(i))
#define drm_dbg_driver(...) ((void)0)
#define drm_dbg_kms(...) ((void)0)
#define drm_dbg(...) ((void)0)
#define drm_err(...) ((void)0)
#define DRM_DEBUG_KMS(...) ((void)0)
#define drm_rect_debug_print(...) ((void)0)
#define kmalloc_array(n, s, f) malloc((n) * (s))
#define kfree(p) free(p)
#define kmemdup(p, s, f) memcpy(malloc(s), p, s)
#define GFP_KERNEL 0
#define hweight32(x) __builtin_popcount(x)
typedef struct { int refs; } refcount_t;
#define refcount_set(r, v) ((r)->refs = (v))
#define refcount_inc(r) ((r)->refs++)
#define refcount_dec_and_test(r) (--(r)->refs == 0)
/* ida: the lowest free number from min to max, as lib/idr.c's
   ida_alloc_range gives it. */
struct ida { unsigned char used[64]; };
static int ida_alloc_range(struct ida *ida, unsigned int min, unsigned int max, gfp_t gfp)
{
  unsigned int i;
  for (i = min; i <= max; i++)
    if (!ida->used[i]) { ida->used[i] = 1; return i; }
  return -ENOSPC;
}
static void ida_free(struct ida *ida, unsigned int id) { ida->used[id] = 0; }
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
#define CRTC_STEREO_DOUBLE_ONLY (CRTC_STEREO_DOUBLE | CRTC_NO_DBLSCAN | CRTC_NO_VSCAN)
#define DRM_MODE_BLEND_PREMULTI 0
#define DRM_MODE_BLEND_COVERAGE 1
#define DRM_MODE_BLEND_PIXEL_NONE 2
#define DRM_BLEND_ALPHA_OPAQUE 0xffff
#define DRM_MODE_ROTATE_0 (1 << 0)
#define DRM_MODE_ROTATE_90 (1 << 1)
#define DRM_MODE_ROTATE_180 (1 << 2)
#define DRM_MODE_ROTATE_270 (1 << 3)
#define DRM_MODE_ROTATE_MASK (DRM_MODE_ROTATE_0 | DRM_MODE_ROTATE_90 | DRM_MODE_ROTATE_180 | DRM_MODE_ROTATE_270)
#define DRM_MODE_REFLECT_X (1 << 4)
#define DRM_MODE_REFLECT_Y (1 << 5)
#define DRM_MODE_REFLECT_MASK (DRM_MODE_REFLECT_X | DRM_MODE_REFLECT_Y)
#define DRM_FORMAT_MAX_PLANES 4u
enum drm_color_encoding { DRM_COLOR_YCBCR_BT601, DRM_COLOR_YCBCR_BT709, DRM_COLOR_YCBCR_BT2020,
  DRM_COLOR_ENCODING_MAX };
enum drm_color_range { DRM_COLOR_YCBCR_LIMITED_RANGE, DRM_COLOR_YCBCR_FULL_RANGE, DRM_COLOR_RANGE_MAX };
enum vc4_gen { VC4_GEN_4, VC4_GEN_5, VC4_GEN_6_C, VC4_GEN_6_D };
struct drm_display_mode {
  int clock, hdisplay, hsync_start, hsync_end, htotal, hskew, vdisplay, vsync_start, vsync_end, vtotal, vscan;
  u32 flags;
  int crtc_clock, crtc_hdisplay, crtc_hblank_start, crtc_hblank_end, crtc_hsync_start, crtc_hsync_end,
      crtc_htotal, crtc_hskew, crtc_vdisplay, crtc_vblank_start, crtc_vblank_end, crtc_vsync_start,
      crtc_vsync_end, crtc_vtotal;
};
#define drm_mode_init(d, s) (*(d) = *(s))
struct drm_rect { int x1, y1, x2, y2; };
struct drm_device { int unused; };
struct vc4_dev { struct drm_device base; enum vc4_gen gen; struct vc4_hvs *hvs; };
struct drm_atomic_commit { struct drm_device *dev; };
struct drm_crtc_state {
  struct drm_crtc *crtc; bool enable, active, color_mgmt_changed; void *gamma_lut;
  struct { int pipe; } *event;
  u32 connector_mask; struct drm_display_mode mode, adjusted_mode;
};
struct drm_crtc { struct drm_device *dev; struct drm_crtc_state *state; struct drm_display_mode mode; };
struct drm_plane { struct drm_device *dev; struct drm_plane_state *state; struct { int id; } base; const char *name; };
struct drm_gem_dma_object { dma_addr_t dma_addr; };
struct drm_framebuffer {
  const struct drm_format_info *format; u64 modifier; unsigned int width, height;
  unsigned int pitches[4], offsets[4]; struct drm_gem_dma_object *objects[4];
};
#define drm_fb_dma_get_gem_obj(fb, i) ((fb)->objects[i])
struct drm_plane_state {
  struct drm_plane *plane; struct drm_crtc *crtc; struct drm_framebuffer *fb;
  s32 crtc_x, crtc_y; u32 crtc_w, crtc_h; u32 src_x, src_y, src_w, src_h;
  u16 alpha; u16 pixel_blend_mode; unsigned int rotation; unsigned int zpos, normalized_zpos;
  enum drm_color_encoding color_encoding; enum drm_color_range color_range;
  struct drm_rect src, dst; bool visible; struct drm_atomic_commit *state;
};
#define drm_atomic_get_new_crtc_state(s, c) ((c)->state)
#define __drm_atomic_helper_plane_duplicate_state(p, s) ((void)0)
#define __drm_atomic_helper_plane_destroy_state(s) ((void)0)
#define vc4_crtc_get_margins(s, l, r, t, b) (*(l) = *(r) = *(t) = *(b) = 0)
'''


def plane_harness(linux):
    vc4 = os.path.join(linux, 'drivers/gpu/drm/vc4')
    drm = os.path.join(linux, 'drivers/gpu/drm')
    regs = read(os.path.join(vc4, 'vc4_regs.h'))
    drv = read(os.path.join(vc4, 'vc4_drv.h'))
    plane = read(os.path.join(vc4, 'vc4_plane.c'))
    hvs = read(os.path.join(vc4, 'vc4_hvs.c'))
    modes = read(os.path.join(drm, 'drm_modes.c'))
    helper = read(os.path.join(drm, 'drm_atomic_helper.c'))
    rect = read(os.path.join(drm, 'drm_rect.c'))
    rect_h = read(os.path.join(linux, 'include/drm/drm_rect.h'))
    plane_h = read(os.path.join(linux, 'include/drm/drm_plane.h'))
    blend = read(os.path.join(drm, 'drm_blend.c'))
    fourcc = read(os.path.join(drm, 'drm_fourcc.c'))
    fourcc_h = read(os.path.join(linux, 'include/drm/drm_fourcc.h'))
    fourcc_uapi = read(os.path.join(linux, 'include/uapi/drm/drm_fourcc.h'))
    out = [PLANE_STUBS]
    out.append(fourcc_uapi.replace('#include "drm.h"', ''))
    out.append(block_text(fourcc_h, 'struct drm_format_info {', '\n};\n'))
    out.append(function_text(fourcc, '__drm_format_info'))
    out.append(''.join(line + '\n' for line in drv.splitlines()
                       if re.match(r'#define (HVS_UBM_WORD_SIZE|HVS_BOOTLOADER_DLIST_END|VC4_NUM_UPM_HANDLES|'
                                   r'VC4_HVS_CHANNEL_DISABLED)\s', line)))
    out.append(re.sub(r'#include <[^>]*>', '', regs))
    out.append(block_text(drv, 'enum vc4_scaling_mode {', '\n};\n'))
    out.append(r'''
struct vc4_hvs;
struct vc4_upm_refcounts { refcount_t refcount; size_t size; struct drm_mm_node upm; struct vc4_hvs *hvs; };
struct vc4_hvs {
  struct vc4_dev *vc4; u32 *dlist; struct drm_mm dlist_mm, lbm_mm, upm_mm; struct ida upm_handles;
  struct vc4_upm_refcounts upm_refcounts[VC4_NUM_UPM_HANDLES + 1]; int mm_lock;
  struct drm_mm_node mitchell_netravali_filter;
};
''')
    out.append(block_text(drv, 'struct vc4_plane_state {', '\n};\n'))
    out.append(r'''
struct vc4_crtc_state { struct drm_crtc_state base; struct drm_mm_node mm; unsigned int assigned_channel;
  bool txp_armed; };
struct vc4_crtc { struct drm_crtc base; int irq_lock; u32 current_dlist; unsigned int current_hvs_channel;
  bool feeds_txp; void *event; };
static struct vc4_dev the_vc4;
static struct drm_device the_drm;
static struct vc4_hvs the_hvs;
static u32 files[12][0x20000];
static u32 the_dlist[8192];
static void record(int block, u32 offset, u32 value)
{
  files[block][offset / 4] = value;
  printf("W %u %u\n", (unsigned)((block << 24) | offset), value);
}
#define to_vc4_dev(d) (&the_vc4)
#define to_vc4_plane_state(s) container_of(s, struct vc4_plane_state, base)
#define to_vc4_crtc_state(s) container_of(s, struct vc4_crtc_state, base)
#define to_vc4_crtc(c) container_of(c, struct vc4_crtc, base)
#define HVS_WRITE(offset, value) record(9, offset, value)
#define HVS_READ(offset) files[9][(offset) / 4]
#define writel(value, address) record(11, (u32)((u32 *)(address) - the_dlist) * 4, value)
#define vc4_crtc_send_vblank(c) ((void)0)
#define drm_crtc_index(c) 0
#define drm_crtc_vblank_get(c) 0
#define drm_atomic_get_old_crtc_state(s, c) (the_old_crtc_state)
static struct drm_crtc_state *the_old_crtc_state;
static struct drm_plane *the_planes[8];
static int the_plane_count;
#define drm_atomic_crtc_for_each_plane(plane, crtc) \
  for (int _p = 0; _p < the_plane_count && ((plane) = the_planes[_p], 1); _p++)
#define drm_atomic_crtc_state_for_each_plane_state(plane, plane_state, crtc_state) \
  for (int _p = 0; _p < the_plane_count && ((plane) = the_planes[_p], (plane_state) = (plane)->state, 1); _p++)
#define vc4_hvs_update_gamma_lut(h, c) ((void)0)
''')
    for name in ('drm_rect_width', 'drm_rect_height', 'drm_rect_visible', 'drm_rect_equals'):
        out.append(function_text(rect_h, name))
    out.append(function_text(plane_h, 'drm_plane_state_src'))
    out.append(function_text(plane_h, 'drm_plane_state_dest'))
    for name in ('clip_scaled', 'drm_rect_clip_scaled', 'drm_calc_scale', 'drm_rect_calc_hscale',
                 'drm_rect_calc_vscale', 'drm_rect_rotate', 'drm_rect_rotate_inv'):
        out.append(function_text(rect, name))
    out.append(function_text(blend, 'drm_rotation_simplify'))
    out.append(function_text(modes, 'drm_mode_set_crtcinfo'))
    out.append(function_text(modes, 'drm_mode_vrefresh'))
    out.append(function_text(modes, 'drm_mode_get_hv_timing'))
    out.append(function_text(helper, 'drm_atomic_helper_check_plane_state'))
    out.append(block_text(plane, 'static const struct hvs_format {', '\n};\n'))
    for name in ('vc4_get_hvs_format', 'vc4_get_scaling_mode', 'plane_enabled', 'vc4_plane_duplicate_state',
                 'vc4_plane_release_upm_ida', 'vc4_plane_destroy_state', 'vc4_dlist_counter_increment',
                 'vc4_dlist_write', 'vc4_get_scl_field', 'vc4_plane_margins_adj',
                 'vc4_plane_setup_clipping_and_scaling', 'vc4_write_tpz'):
        out.append(function_text(plane, name))
    out.append('#define PHASE_BITS 6\n')
    for name in ('vc4_write_ppf', '__vc4_lbm_size', 'vc4_lbm_words_per_component', 'vc4_lbm_components',
                 'vc4_lbm_channel_size', '__vc6_lbm_size', 'vc4_lbm_size', 'vc6_upm_size',
                 'vc4_write_scaling_parameters', 'vc4_plane_calc_load', 'vc4_plane_allocate_lbm',
                 'vc6_plane_allocate_upm', 'vc6_plane_free_upm', 'vc4_hvs5_get_alpha_blend_mode',
                 'vc4_hvs6_get_alpha_mask_mode', 'vc6_plane_get_csc_mode', 'vc6_plane_mode_set'):
        out.append(function_text(plane, name))
    # vc4_plane_atomic_check without the generation 4 branch (vc4_plane_mode_set is not compiled).
    check = function_text(plane, 'vc4_plane_atomic_check')
    check = check.replace('drm_atomic_get_new_plane_state(state,\n\t\t\t\t\t\t\t\t\t\t plane)', 'plane->state')
    check = check.replace('drm_atomic_get_old_plane_state(state, plane)', 'the_old_plane_state')
    check = check.replace('ret = vc4_plane_mode_set(plane, new_plane_state);', 'ret = -EINVAL;')
    out.append('static struct drm_plane_state *the_old_plane_state;\n')
    out.append(check)
    out.append(function_text(plane, 'vc4_plane_write_dlist'))
    out.append(function_text(plane, 'vc4_plane_dlist_size'))
    out.append(function_text(hvs, 'vc4_hvs_atomic_check'))
    out.append(function_text(hvs, 'vc4_hvs_install_dlist'))
    out.append(function_text(hvs, 'vc4_hvs_update_dlist'))
    flush = function_text(hvs, 'vc4_hvs_atomic_flush')
    flush = re.sub(r'\n\tif \(debug_dump_regs\) \{.*?\n\t\}\n', '\n', flush, flags=re.S)
    out.append(flush)
    out.append(plane_main_text())
    return ''.join(out)


# Planes the test sets: name, format, framebuffer width, height, pitch,
# offset, address; source x, y, w, h (16.16); CRTC x, y, w, h; rotation;
# the mode's width, height, clock, htotal, vtotal.
PLANE_MODE = (1920, 1080, 148500, 2200, 1125)
PLANES = [
    ('Fullscreen', 'XRGB8888', 1920, 1080, 7680, 0, 0x123400000, 0, 0, 1920 << 16, 1080 << 16, 0, 0, 1920, 1080, 1),
    ('FullscreenAlpha', 'ARGB8888', 1920, 1080, 7680, 0, 0x40000000, 0, 0, 1920 << 16, 1080 << 16, 0, 0, 1920,
     1080, 1),
    ('Window565', 'RGB565', 640, 480, 1280, 4096, 0x20000000, 0, 0, 640 << 16, 480 << 16, 100, 50, 640, 480, 1),
    ('CursorClipped', 'ARGB8888', 64, 64, 256, 0, 0x30000000, 0, 0, 64 << 16, 64 << 16, 1900, 1060, 64, 64, 1),
    ('CursorNegative', 'ARGB8888', 64, 64, 256, 0, 0x30000000, 0, 0, 64 << 16, 64 << 16, -10, -20, 64, 64, 1),
    ('Offscreen', 'XRGB8888', 64, 64, 256, 0, 0x30000000, 0, 0, 64 << 16, 64 << 16, 5000, 20, 64, 64, 1),
    ('ScaledUp', 'XRGB8888', 1280, 720, 5120, 0, 0x50000000, 0, 0, 1280 << 16, 720 << 16, 0, 0, 1920, 1080, 1),
    ('ScaledDown', 'XRGB8888', 3840, 2160, 15360, 0, 0x60000000, 0, 0, 3840 << 16, 2160 << 16, 0, 0, 1920, 1080, 1),
    ('ScaledHalfHeight', 'XRGB8888', 1920, 1080, 7680, 0, 0x60000000, 0, 0, 1920 << 16, 1080 << 16, 0, 0, 1920,
     540, 1),
    ('ScaledWidth', 'XBGR8888', 1000, 1080, 4000, 0, 0x60000000, 0, 0, 1000 << 16, 1080 << 16, 0, 0, 1920, 1080, 1),
    ('ScaledAlpha', 'ABGR8888', 800, 600, 3200, 0, 0x70000000, 0, 0, 800 << 16, 600 << 16, 200, 100, 1200, 700, 1),
    ('ScaledDownSmall', 'RGB565', 1920, 1080, 3840, 0, 0x70000000, 0, 0, 1920 << 16, 1080 << 16, 10, 10, 1000,
     500, 1),
    ('Fractional', 'XRGB8888', 400, 300, 1600, 0, 0x70000000, 0x8000, 0x4000, (200 << 16) + 0x8000, 150 << 16, 30,
     40, 300, 225, 1),
    ('SourceOffset', 'XRGB8888', 2000, 2000, 8000, 0, 0x70000000, 100 << 16, 200 << 16, 640 << 16, 480 << 16, 0, 0,
     640, 480, 1),
    ('ReflectX', 'XRGB8888', 1920, 1080, 7680, 0, 0x70000000, 0, 0, 1920 << 16, 1080 << 16, 0, 0, 1920, 1080, 0x11),
    ('ReflectY', 'XRGB8888', 1920, 1080, 7680, 0, 0x70000000, 0, 0, 1920 << 16, 1080 << 16, 0, 0, 1920, 1080, 0x21),
    ('Rotate180', 'ARGB8888', 640, 480, 2560, 0, 0x70000000, 0, 0, 640 << 16, 480 << 16, 0, 0, 640, 480, 0x04),
    ('High', 'XRGB8888', 1920, 1080, 7680, 0, 0xFF12345600, 0, 0, 1920 << 16, 1080 << 16, 0, 0, 1920, 1080, 1),
]

# What the plane scenarios report after the list's words (register
# numbers past any the list has).
PLANE_FACTS = ['Result', 'Count', 'BackgroundFill', 'LbmStart', 'LbmSize', 'UpmStart', 'UpmHandle',
               'HvsLoadLow', 'HvsLoadHigh', 'MemoryLoadLow', 'MemoryLoadHigh', 'Unity', 'CrtcX', 'CrtcY',
               'CrtcWidth', 'CrtcHeight', 'SourceX', 'SourceY', 'SourceWidth', 'SourceHeight', 'Lbm', 'Pointer0']
PLANE_FACT_BASE = 0x7F000000

# The allocators' scenarios: (name, start, size, alignment, steps), a
# step an insert of size into slot, or a removal (size 0) of the slot's.
def allocator_steps(seed, count, slots, sizes):
    import random
    generator = random.Random(seed)
    used = set()
    steps = []
    for _ in range(count):
        slot = generator.randrange(slots)
        if slot in used:
            steps.append((slot, 0))
            used.discard(slot)
        else:
            steps.append((slot, generator.choice(sizes)))
            used.add(slot)
    return steps


ALLOCATORS = [
    ('LbmArea', 0, 1024, 1, allocator_steps(1, 200, 12, [1, 7, 30, 60, 96, 120, 240, 300, 480, 512])),
    ('UpmArea', 0, 1024 * 256, 256, allocator_steps(2, 200, 32, [512, 768, 2304, 7936, 15616, 31232, 61440])),
    ('ListArea', 32, 4096, 0, allocator_steps(3, 200, 10, [12, 19, 27, 40, 55, 300, 1000, 2000])),
    ('OddAlignment', 5, 3000, 24, allocator_steps(4, 120, 10, [10, 24, 25, 100, 700])),
]

# Commits of planes on one CRTC (HVS channel 1, 1920x1080), one after the
# other on the same allocators: name, then per commit the planes as
# (plane slot, PLANES name, zpos) and the CRTC's active state before.
COMMITS = [
    ('CommitPrimary', [[(0, 'Fullscreen', 0)]]),
    ('CommitCursor', [[(0, 'Fullscreen', 0), (1, 'CursorClipped', 2)]]),
    ('CommitOverlays', [[(0, 'Window565', 0), (2, 'ScaledAlpha', 1), (1, 'CursorNegative', 2)]]),
    ('CommitSequence', [[(0, 'Fullscreen', 0)],
                        [(0, 'ScaledUp', 0), (2, 'ScaledDown', 1)],
                        [(0, 'ScaledUp', 0), (2, 'Window565', 1), (1, 'CursorClipped', 3)],
                        [(0, 'Fullscreen', 0)]]),
]


def plane_setup_text(slot, entry):
    (_, fmt, fb_w, fb_h, pitch, offset, address, sx, sy, sw, sh, cx, cy, cw, ch, rotation) = entry
    return ('  set_plane(%d, DRM_FORMAT_%s, %d, %d, %d, %d, %dULL, %uU, %uU, %uU, %uU, %d, %d, %d, %d, %d);\n'
            % (slot, fmt, fb_w, fb_h, pitch, offset, address, sx, sy, sw, sh, cx, cy, cw, ch, rotation))


def plane_main_text():
    planes = {entry[0]: entry for entry in PLANES}
    lines = [r'''
static struct drm_plane the_plane_objects[8];
static struct vc4_plane_state *the_plane_states[8];
static struct drm_framebuffer the_fbs[8];
static struct drm_gem_dma_object the_objects[8];
static struct drm_atomic_commit the_commit = { &the_drm };
static struct vc4_crtc the_crtc;
static struct vc4_crtc_state the_crtc_states[2];
static int the_current;

static void set_mode(struct drm_display_mode *m, int clock, int hd, int ht, int vd, int vt)
{
  memset(m, 0, sizeof(*m));
  m->clock = clock; m->hdisplay = hd; m->hsync_start = hd + 88; m->hsync_end = hd + 132; m->htotal = ht;
  m->vdisplay = vd; m->vsync_start = vd + 4; m->vsync_end = vd + 9; m->vtotal = vt;
  m->flags = DRM_MODE_FLAG_PHSYNC | DRM_MODE_FLAG_PVSYNC;
  drm_mode_set_crtcinfo(m, CRTC_INTERLACE_HALVE_V);
}

static void reset_hvs(void)
{
  unsigned int i;
  memset(&the_hvs.dlist_mm, 0, sizeof(the_hvs.dlist_mm));
  memset(&the_hvs.lbm_mm, 0, sizeof(the_hvs.lbm_mm));
  memset(&the_hvs.upm_mm, 0, sizeof(the_hvs.upm_mm));
  memset(&the_hvs.upm_handles, 0, sizeof(the_hvs.upm_handles));
  memset(&the_hvs.mitchell_netravali_filter, 0, sizeof(the_hvs.mitchell_netravali_filter));
  the_hvs.vc4 = &the_vc4;
  the_hvs.dlist = the_dlist;
  drm_mm_init(&the_hvs.dlist_mm, HVS_BOOTLOADER_DLIST_END, 4096);
  drm_mm_init(&the_hvs.lbm_mm, 0, 1024);
  drm_mm_init(&the_hvs.upm_mm, 0, 1024 * HVS_UBM_WORD_SIZE);
  for (i = 0; i < VC4_NUM_UPM_HANDLES; i++) {
    refcount_set(&the_hvs.upm_refcounts[i].refcount, 0);
    the_hvs.upm_refcounts[i].hvs = &the_hvs;
  }
  /* vc4_hvs_bind's kernel upload takes the list memory's first words. */
  drm_mm_insert_node(&the_hvs.dlist_mm, &the_hvs.mitchell_netravali_filter, 11);
  the_vc4.hvs = &the_hvs;
  for (i = 0; i < 8; i++) {
    the_plane_states[i] = 0;
    the_plane_objects[i].dev = &the_drm;
    the_plane_objects[i].state = 0;
    the_plane_objects[i].name = "plane";
  }
  memset(&the_crtc_states[0].mm, 0, sizeof(the_crtc_states[0].mm));
  memset(&the_crtc_states[1].mm, 0, sizeof(the_crtc_states[1].mm));
  the_current = 0;
  the_crtc_states[0].base.active = 0;
  the_crtc.base.state = &the_crtc_states[0].base;
}

/* A new state for the plane: the old one duplicated (vc4_plane_duplicate_state),
   or a cleared one. */
static struct vc4_plane_state *new_state(int slot)
{
  struct drm_plane *plane = &the_plane_objects[slot];
  struct vc4_plane_state *state;
  if (plane->state) {
    struct drm_plane_state *copy = vc4_plane_duplicate_state(plane);
    state = to_vc4_plane_state(copy);
  } else {
    state = calloc(1, sizeof(*state));
    state->base.plane = plane;
    state->base.alpha = DRM_BLEND_ALPHA_OPAQUE;
    state->base.pixel_blend_mode = DRM_MODE_BLEND_PREMULTI;
    state->base.rotation = DRM_MODE_ROTATE_0;
  }
  return state;
}

static struct vc4_plane_state *the_new_states[8];

static void set_plane(int slot, u32 format, int fb_w, int fb_h, int pitch, int offset, u64 address, u32 sx,
                      u32 sy, u32 sw, u32 sh, int cx, int cy, int cw, int ch, int rotation)
{
  struct vc4_plane_state *state = new_state(slot);
  struct drm_framebuffer *fb = &the_fbs[slot];
  memset(fb, 0, sizeof(*fb));
  fb->format = __drm_format_info(format);
  fb->modifier = DRM_FORMAT_MOD_LINEAR;
  fb->width = fb_w; fb->height = fb_h; fb->pitches[0] = pitch; fb->offsets[0] = offset;
  the_objects[slot].dma_addr = address;
  fb->objects[0] = &the_objects[slot];
  state->base.fb = fb;
  state->base.crtc = &the_crtc.base;
  state->base.state = &the_commit;
  state->base.src_x = sx; state->base.src_y = sy; state->base.src_w = sw; state->base.src_h = sh;
  state->base.crtc_x = cx; state->base.crtc_y = cy; state->base.crtc_w = cw; state->base.crtc_h = ch;
  state->base.rotation = rotation;
  the_new_states[slot] = state;
}

static void facts(struct vc4_plane_state *s, int ret)
{
  u32 base = 0x7F000000;
  u32 values[] = { (u32)ret, s->dlist_count, s->needs_bg_fill, (u32)s->lbm.start, (u32)s->lbm.size,
    s->upm_handle[0] ? (u32)the_hvs.upm_refcounts[s->upm_handle[0]].upm.start : 0, s->upm_handle[0],
    (u32)s->hvs_load, (u32)(s->hvs_load >> 32), (u32)s->membus_load, (u32)(s->membus_load >> 32), s->is_unity,
    (u32)s->crtc_x, (u32)s->crtc_y, (u32)s->crtc_w, (u32)s->crtc_h, s->src_x, s->src_y, s->src_w[0], s->src_h[0],
    s->lbm_offset, s->ptr0_offset[0] };
  unsigned int i;
  for (i = 0; i < s->dlist_count; i++)
    printf("W %u %u\n", i * 4, s->dlist[i]);
  for (i = 0; i < ARRAY_SIZE(values); i++)
    printf("W %u %u\n", base + i, values[i]);
}

/* vc4_plane_atomic_check for the plane's new state, the old kept. */
static int check_plane(int slot)
{
  struct drm_plane *plane = &the_plane_objects[slot];
  struct drm_plane_state *old = plane->state;
  int ret;
  the_old_plane_state = old;
  plane->state = &the_new_states[slot]->base;
  ret = vc4_plane_atomic_check(plane, &the_commit);
  plane->state = old;
  return ret;
}

/* The commit swaps the states in and destroys the old ones. */
static void swap_plane(int slot)
{
  struct drm_plane *plane = &the_plane_objects[slot];
  struct drm_plane_state *old = plane->state;
  plane->state = &the_new_states[slot]->base;
  the_plane_states[slot] = the_new_states[slot];
  the_new_states[slot] = 0;
  if (old)
    vc4_plane_destroy_state(plane, old);
}

/* A plane turned off: a new state without a framebuffer, checked
   (vc6_plane_free_upm), swapped in. */
static void clear_plane(int slot)
{
  struct vc4_plane_state *state = new_state(slot);
  state->base.fb = 0;
  state->base.crtc = 0;
  state->base.state = &the_commit;
  the_new_states[slot] = state;
}

static void allocator(u64 start, u64 size, u64 alignment, const int *steps, int count)
{
  struct drm_mm mm;
  struct drm_mm_node nodes[64];
  int i;
  memset(&mm, 0, sizeof(mm));
  memset(nodes, 0, sizeof(nodes));
  drm_mm_init(&mm, start, size);
  for (i = 0; i < count; i++) {
    int slot = steps[i * 2], length = steps[i * 2 + 1];
    if (length) {
      int ret = drm_mm_insert_node_generic(&mm, &nodes[slot], length, alignment, 0, DRM_MM_INSERT_BEST);
      printf("W %u %u\n", i, ret ? 0xFFFFFFFFu : (u32)nodes[slot].start);
    } else if (drm_mm_node_allocated(&nodes[slot])) {
      drm_mm_remove_node(&nodes[slot]);
      memset(&nodes[slot], 0, sizeof(nodes[slot]));
    }
  }
}

int main(void)
{
  int ret;
  setvbuf(stdout, 0, _IONBF, 0);
  the_crtc.base.dev = &the_drm;
  the_crtc_states[0].base.crtc = the_crtc_states[1].base.crtc = &the_crtc.base;
''']
    lines.append('  set_mode(&the_crtc.base.mode, %d, %d, %d, %d, %d);\n'
                 % (PLANE_MODE[2], PLANE_MODE[0], PLANE_MODE[3], PLANE_MODE[1], PLANE_MODE[4]))
    lines.append('  { int i; for (i = 0; i < 2; i++) { the_crtc_states[i].base.mode = the_crtc.base.mode;\n'
                 '    the_crtc_states[i].base.adjusted_mode = the_crtc.base.mode;\n'
                 '    the_crtc_states[i].base.enable = 1; the_crtc_states[i].base.active = 1; } }\n'
                 '  the_crtc.base.state = &the_crtc_states[0].base;\n')
    # Every format of the table, with what drm_fourcc.c says of it.
    lines.append('  { unsigned int i; for (i = 0; i < ARRAY_SIZE(hvs_formats); i++) {\n'
                 '    const struct drm_format_info *f = __drm_format_info(hvs_formats[i].drm);\n'
                 '    printf("F %u %u %u %u %u %u %u %u\\n", hvs_formats[i].drm, hvs_formats[i].hvs,\n'
                 '      hvs_formats[i].pixel_order_hvs5, f->cpp[0], f->has_alpha, f->num_planes, f->is_yuv,\n'
                 '      hvs_formats[i].hvs5_only); } }\n')
    for gen, step in (('VC4_GEN_6_C', 'C'), ('VC4_GEN_6_D', 'D')):
        for entry in PLANES:
            lines.append('  the_vc4.gen = %s; reset_hvs();\n' % gen)
            lines.append(plane_setup_text(0, entry))
            lines.append('  printf("B Plane%s%s\\n"); ret = check_plane(0); facts(the_new_states[0], ret); '
                         'printf("E\\n");\n' % (entry[0], step))
    for name, start, size, alignment, steps in ALLOCATORS:
        flat = ', '.join('%d, %d' % step for step in steps)
        lines.append('  { static const int steps[] = { %s };\n' % flat)
        lines.append('    printf("B Allocator%s\\n"); allocator(%d, %d, %d, steps, %d); printf("E\\n"); }\n'
                     % (name, start, size, alignment, len(steps)))
    for gen, step in (('VC4_GEN_6_C', 'C'), ('VC4_GEN_6_D', 'D')):
        for name, commits in COMMITS:
            lines.append('  the_vc4.gen = %s; reset_hvs(); memset(files, 0, sizeof(files));\n' % gen)
            lines.append('  printf("B %s%s\\n");\n' % (name, step))
            previous = set()
            for commit in commits:
                slots = [slot for slot, _, _ in commit]
                # drm_atomic_normalize_zpos: ranks by zpos, then plane.
                ranks = sorted((zpos, slot) for slot, _, zpos in commit)
                for slot, plane_name, zpos in commit:
                    lines.append(plane_setup_text(slot, planes[plane_name]))
                    lines.append('  the_new_states[%d]->base.zpos = %d; the_new_states[%d]->base.normalized_zpos = %d;\n'
                                 % (slot, zpos, slot, ranks.index((zpos, slot))))
                for slot in sorted(previous - set(slots)):
                    lines.append('  clear_plane(%d);\n' % slot)
                every = sorted(set(slots) | previous)
                lines.append('  the_plane_count = 0;\n')
                for slot in every:
                    lines.append('  ret = check_plane(%d); printf("W %%u %%u\\n", 0x7F100000u + %d, (u32)ret);\n'
                                 % (slot, slot))
                # vc4_hvs_atomic_check sees the new states; the CRTC's
                # new state gets a fresh list node.
                lines.append('  { struct drm_plane_state *olds[8]; int i;\n'
                             '    struct vc4_crtc_state *next = &the_crtc_states[1 - the_current];\n'
                             '    the_old_crtc_state = &the_crtc_states[the_current].base;\n'
                             '    memset(&next->mm, 0, sizeof(next->mm)); next->assigned_channel = 1;\n'
                             '    next->base.active = 1; the_crtc.base.state = &next->base;\n')
                for slot in every:
                    lines.append('    olds[%d] = the_plane_objects[%d].state; '
                                 'the_plane_objects[%d].state = &the_new_states[%d]->base;\n'
                                 % (slot, slot, slot, slot))
                    lines.append('    if (the_new_states[%d]->base.fb) the_planes[the_plane_count++] = '
                                 '&the_plane_objects[%d];\n' % (slot, slot))
                lines.append('    ret = vc4_hvs_atomic_check(&the_crtc.base, &the_commit);\n'
                             '    printf("W %u %u\\n", 0x7F200000u, (u32)ret);\n'
                             '    printf("W %u %u\\n", 0x7F200001u, (u32)next->mm.start);\n')
                for slot in every:
                    lines.append('    the_plane_objects[%d].state = olds[%d];\n' % (slot, slot))
                lines.append('    (void)i; }\n')
                for slot in every:
                    lines.append('  swap_plane(%d);\n' % slot)
                lines.append('  vc4_hvs_atomic_flush(&the_crtc.base, &the_commit);\n')
                # The old CRTC state's list goes (vc4_crtc_destroy_state).
                lines.append('  if (drm_mm_node_allocated(&the_crtc_states[the_current].mm)) '
                             'drm_mm_remove_node(&the_crtc_states[the_current].mm);\n'
                             '  the_current = 1 - the_current;\n')
                previous = set(slots)
            lines.append('  printf("E\\n");\n')
    lines.append('  return 0;\n}\n')
    return ''.join(lines)


def compile_and_run_planes(linux):
    source = plane_harness(linux)
    with tempfile.TemporaryDirectory() as work:
        stubs = os.path.join(work, 'stubs')
        for header in MM_STUB_HEADERS:
            os.makedirs(os.path.dirname(os.path.join(stubs, header)), exist_ok=True)
            open(os.path.join(stubs, header), 'w').close()
        with open(os.path.join(stubs, 'linux/types.h'), 'w') as stream:
            stream.write(MM_TYPES)
        path = os.path.join(work, 'planes.c')
        with open(path, 'w') as stream:
            stream.write(source)
        program = os.path.join(work, 'planes')
        include = ['-I' + stubs, '-I' + os.path.join(linux, 'include'), '-include', 'linux/types.h']
        build = subprocess.run(['cc', '-O0', '-w'] + include + ['-o', program, path,
                                os.path.join(linux, 'drivers/gpu/drm/drm_mm.c'),
                                os.path.join(linux, 'lib/rbtree.c')], capture_output=True, text=True)
        if build.returncode != 0:
            sys.stderr.write(build.stderr[:8000])
            sys.exit('the plane harness did not compile')
        run = subprocess.run([program], capture_output=True, text=True)
        if run.returncode != 0:
            sys.stderr.write(run.stdout[-2000:])
            sys.exit('the plane harness failed')
        return run.stdout.splitlines()


def main():
    linux = sys.argv[1] if len(sys.argv) > 1 else DEFAULT
    lines = compile_and_run(harness(linux)) + compile_and_run_planes(linux)
    write_tables(lines)
    count, scenarios = write_test(lines)
    print('%d constants, %d scenarios' % (count, scenarios))


if __name__ == '__main__':
    main()
