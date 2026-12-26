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

unit WirelessTest.AtherosAudit;

{ The ath10k port's constants and layouts against Linux 7.3.7's, field
  by field: every expected number comes from
  WirelessTest.AtherosLinux.inc, which make-ath10k-layouts.py has the C
  compiler read out of Linux's headers and tables. Only the pairing of
  a port constant with its Linux name is written here. }

{$mode objfpc}{$H+}
{$pointermath on}

interface

procedure TestAtherosAudit;

implementation

uses
  SysUtils,
  TestChecks,
  AtherosWireless.Registers,
  AtherosWireless.CopyEngine,
  AtherosWireless.HtcFrames,
  AtherosWireless.BmiMessages,
  AtherosWireless.FirmwareFile,
  AtherosWireless.HttMessages,
  AtherosWireless.ReceiveDescriptors,
  AtherosWireless.WmiConstants,
  AtherosWireless.WmiCommands,
  AtherosWireless.WmiPeerCommands,
  AtherosWireless.WmiManagement,
  AtherosWireless.WmiEvents;

{$i WirelessTest.AtherosLinux.inc}

procedure Same(Actual, Expected: Int64; const Name: string);
begin
  if Actual = Expected then
    Check(True, 'ath10k audit: ' + Name)
  else
    Check(False, Format('ath10k audit: %s is %d ($%x), Linux has %d ($%x)', [Name, Actual, Actual, Expected,
      Expected]));
end;

procedure SameText(const Actual, Expected, Name: string);
begin
  Check(Actual = Expected, Format('ath10k audit: %s is "%s", Linux has "%s"', [Name, Actual, Expected]));
end;

{ FIELD_PREP's shift: the mask's lowest set bit. }
function LowestBit(Mask: Int64): Int64;
begin
  Result := Mask and -Mask;
end;

procedure TestRegisters;
var
  Index: Integer;
begin
  Same(RtcSocBase, AthReg_qca6174_regs_rtc_soc_base_address, 'rtc_soc_base_address');
  Same(RtcWmacBase, AthReg_qca6174_regs_rtc_wmac_base_address, 'rtc_wmac_base_address');
  Same(SocCoreBase, AthReg_qca6174_regs_soc_core_base_address, 'soc_core_base_address');
  Same(CopyEngineWrapperBase, AthReg_qca6174_regs_ce_wrapper_base_address, 'ce_wrapper_base_address');
  Same(CopyEngine0Base, AthReg_qca6174_regs_ce0_base_address, 'ce0_base_address');
  Same(CopyEngineBase(1), AthReg_qca6174_regs_ce1_base_address, 'ce1_base_address');
  Same(CopyEngineBase(2), AthReg_qca6174_regs_ce2_base_address, 'ce2_base_address');
  Same(CopyEngineBase(3), AthReg_qca6174_regs_ce3_base_address, 'ce3_base_address');
  Same(CopyEngineBase(4), AthReg_qca6174_regs_ce4_base_address, 'ce4_base_address');
  Same(CopyEngineBase(5), AthReg_qca6174_regs_ce5_base_address, 'ce5_base_address');
  Same(CopyEngineBase(6), AthReg_qca6174_regs_ce6_base_address, 'ce6_base_address');
  Same(CopyEngineBase(7), AthReg_qca6174_regs_ce7_base_address, 'ce7_base_address');
  Same(SocResetControlSi0Reset, AthReg_qca6174_regs_soc_reset_control_si0_rst_mask, 'soc_reset_control_si0_rst_mask');
  Same(SocResetControlCopyEngineReset, AthReg_qca6174_regs_soc_reset_control_ce_rst_mask,
    'soc_reset_control_ce_rst_mask');
  Same(SocResetControlCpuWarmReset, AthValue_SOC_RESET_CONTROL_CPU_WARM_RST_MASK,
      'SOC_RESET_CONTROL_CPU_WARM_RST_MASK');
  Same(SocChipIdAddress, AthReg_qca6174_regs_soc_chip_id_address, 'soc_chip_id_address');
  Same(FirmwareIndicatorAddress, AthReg_qca6174_regs_fw_indicator_address, 'fw_indicator_address');
  Same(PcieLocalBase, AthReg_qca6174_regs_pcie_local_base_address, 'pcie_local_base_address');
  Same(CopyEngineSummaryMessageShift, AthReg_qca6174_regs_ce_wrap_intr_sum_host_msi_lsb,
      'ce_wrap_intr_sum_host_msi_lsb');
  Same(CopyEngineSummaryMessageMask, AthReg_qca6174_regs_ce_wrap_intr_sum_host_msi_mask,
    'ce_wrap_intr_sum_host_msi_mask');
  Same(PcieInterruptFirmwareMask, AthReg_qca6174_regs_pcie_intr_fw_mask, 'pcie_intr_fw_mask');
  Same(PcieInterruptCopyEngineMaskAll, AthReg_qca6174_regs_pcie_intr_ce_mask_all, 'pcie_intr_ce_mask_all');
  Same(PcieInterruptClearAddress, AthReg_qca6174_regs_pcie_intr_clr_address, 'pcie_intr_clr_address');
  Same(CpuPllInitAddress, AthReg_qca6174_regs_cpu_pll_init_address, 'cpu_pll_init_address');
  Same(CpuSpeedAddress, AthReg_qca6174_regs_cpu_speed_address, 'cpu_speed_address');
  Same(CoreClockDivideAddress, AthReg_qca6174_regs_core_clk_div_address, 'core_clk_div_address');
  Same(RtcStateOn, AthReg_qca6174_values_rtc_state_val_on, 'rtc_state_val_on');
  Same(CopyEngineCount, AthReg_qca6174_values_ce_count, 'ce_count');
  Same(TargetCopyEngineConfigCount, AthReg_qca6174_values_num_target_ce_config_wlan, 'num_target_ce_config_wlan');
  Same(CopyEngineMetaDataMask, AthReg_qca6174_values_ce_desc_meta_data_mask, 'ce_desc_meta_data_mask');
  Same(CopyEngineMetaDataShift, AthReg_qca6174_values_ce_desc_meta_data_lsb, 'ce_desc_meta_data_lsb');
  Same(RfkillConfiguration,
      (AthReg_qca6174_values_rfkill_on_level * LowestBit(AthValue_WMI_TLV_RFKILL_CFG_RADIO_LEVEL)) or
    (AthReg_qca6174_values_rfkill_pin * LowestBit(AthValue_WMI_TLV_RFKILL_CFG_GPIO_PIN_NUM)) or
    (AthReg_qca6174_values_rfkill_cfg * LowestBit(AthValue_WMI_TLV_RFKILL_CFG_PIN_AS_GPIO)), 'the rfkill config word');

  Same(RtcStateAddress, AthValue_RTC_STATE_ADDRESS, 'RTC_STATE_ADDRESS');
  Same(RtcStateMask, AthValue_RTC_STATE_V_MASK, 'RTC_STATE_V_MASK');
  Same(PcieSocWakeAddress, AthValue_PCIE_SOC_WAKE_ADDRESS, 'PCIE_SOC_WAKE_ADDRESS');
  Same(PcieSocWakeOn, AthValue_PCIE_SOC_WAKE_V_MASK, 'PCIE_SOC_WAKE_V_MASK');
  Same(PcieSocWakeReset, AthValue_PCIE_SOC_WAKE_RESET, 'PCIE_SOC_WAKE_RESET');
  Same(SocGlobalResetAddress, AthValue_SOC_GLOBAL_RESET_ADDRESS, 'SOC_GLOBAL_RESET_ADDRESS');
  Same(SocResetControlAddress, AthValue_SOC_RESET_CONTROL_ADDRESS, 'SOC_RESET_CONTROL_ADDRESS');
  Same(SocLowFrequencyTimerControl0, AthValue_SOC_LF_TIMER_CONTROL0_ADDRESS, 'SOC_LF_TIMER_CONTROL0_ADDRESS');
  Same(SocLowFrequencyTimerEnable, AthValue_SOC_LF_TIMER_CONTROL0_ENABLE_MASK, 'SOC_LF_TIMER_CONTROL0_ENABLE_MASK');
  Same(SocChipIdRevisionShift, AthValue_SOC_CHIP_ID_REV_LSB, 'SOC_CHIP_ID_REV_LSB');
  Same(SocChipIdRevisionMask, AthValue_SOC_CHIP_ID_REV_MASK, 'SOC_CHIP_ID_REV_MASK');
  Same(CoreControlAddress, AthValue_CORE_CTRL_ADDRESS, 'CORE_CTRL_ADDRESS');
  Same(CoreControlCpuInterrupt, AthValue_CORE_CTRL_CPU_INTR_MASK, 'CORE_CTRL_CPU_INTR_MASK');
  Same(CoreControlPcieRegister31, AthValue_CORE_CTRL_PCIE_REG_31_MASK, 'CORE_CTRL_PCIE_REG_31_MASK');
  Same(PcieInterruptEnableAddress, AthValue_PCIE_INTR_ENABLE_ADDRESS, 'PCIE_INTR_ENABLE_ADDRESS');
  Same(PcieInterruptCauseAddress, AthValue_PCIE_INTR_CAUSE_ADDRESS, 'PCIE_INTR_CAUSE_ADDRESS');
  Same(FirmwareRamConfigAddress, AthValue_FW_RAM_CONFIG_ADDRESS, 'FW_RAM_CONFIG_ADDRESS');
  Same(FirmwareIndicatorEventPending, AthValue_FW_IND_EVENT_PENDING, 'FW_IND_EVENT_PENDING');
  Same(FirmwareIndicatorInitialized, AthValue_FW_IND_INITIALIZED, 'FW_IND_INITIALIZED');
  Same(DramBaseAddress, AthValue_DRAM_BASE_ADDRESS, 'DRAM_BASE_ADDRESS');
  Same(RegionAccessSizeLimit, AthValue_REGION_ACCESS_SIZE_LIMIT, 'REGION_ACCESS_SIZE_LIMIT');
  Same(SocCpuClockOffset, AthValue_SOC_CPU_CLOCK_OFFSET, 'SOC_CPU_CLOCK_OFFSET');
  Same(SocCpuClockStandardMask, AthValue_SOC_CPU_CLOCK_STANDARD_MASK, 'SOC_CPU_CLOCK_STANDARD_MASK');
  Same(SocCoreClockControlOffset, AthValue_SOC_CORE_CLK_CTRL_OFFSET, 'SOC_CORE_CLK_CTRL_OFFSET');
  Same(SocCoreClockControlDivideMask, AthValue_SOC_CORE_CLK_CTRL_DIV_MASK, 'SOC_CORE_CLK_CTRL_DIV_MASK');
  Same(EfuseOffset, AthValue_EFUSE_OFFSET, 'EFUSE_OFFSET');
  Same(EfuseCrystalSelectShift, AthValue_EFUSE_XTAL_SEL_LSB, 'EFUSE_XTAL_SEL_LSB');
  Same(EfuseCrystalSelectMask, AthValue_EFUSE_XTAL_SEL_MASK, 'EFUSE_XTAL_SEL_MASK');
  Same(BasebandPllConfigOffset, AthValue_BB_PLL_CONFIG_OFFSET, 'BB_PLL_CONFIG_OFFSET');
  Same(BasebandPllFractionMask, AthValue_BB_PLL_CONFIG_FRAC_MASK, 'BB_PLL_CONFIG_FRAC_MASK');
  Same(BasebandPllOutputDivideShift, AthValue_BB_PLL_CONFIG_OUTDIV_LSB, 'BB_PLL_CONFIG_OUTDIV_LSB');
  Same(BasebandPllOutputDivideMask, AthValue_BB_PLL_CONFIG_OUTDIV_MASK, 'BB_PLL_CONFIG_OUTDIV_MASK');
  Same(WlanPllSettleOffset, AthValue_WLAN_PLL_SETTLE_OFFSET, 'WLAN_PLL_SETTLE_OFFSET');
  Same(WlanPllSettleTimeMask, AthValue_WLAN_PLL_SETTLE_TIME_MASK, 'WLAN_PLL_SETTLE_TIME_MASK');
  Same(WlanPllControlOffset, AthValue_WLAN_PLL_CONTROL_OFFSET, 'WLAN_PLL_CONTROL_OFFSET');
  Same(WlanPllControlDivideMask, AthValue_WLAN_PLL_CONTROL_DIV_MASK, 'WLAN_PLL_CONTROL_DIV_MASK');
  Same(WlanPllControlReferenceDivideShift, AthValue_WLAN_PLL_CONTROL_REFDIV_LSB, 'WLAN_PLL_CONTROL_REFDIV_LSB');
  Same(WlanPllControlReferenceDivideMask, AthValue_WLAN_PLL_CONTROL_REFDIV_MASK, 'WLAN_PLL_CONTROL_REFDIV_MASK');
  Same(WlanPllControlBypassMask, AthValue_WLAN_PLL_CONTROL_BYPASS_MASK, 'WLAN_PLL_CONTROL_BYPASS_MASK');
  Same(WlanPllControlNoPowerDownShift, AthValue_WLAN_PLL_CONTROL_NOPWD_LSB, 'WLAN_PLL_CONTROL_NOPWD_LSB');
  Same(WlanPllControlNoPowerDownMask, AthValue_WLAN_PLL_CONTROL_NOPWD_MASK, 'WLAN_PLL_CONTROL_NOPWD_MASK');
  Same(RtcSyncStatusOffset, AthValue_RTC_SYNC_STATUS_OFFSET, 'RTC_SYNC_STATUS_OFFSET');
  Same(RtcSyncStatusPllChanging, AthValue_RTC_SYNC_STATUS_PLL_CHANGING_MASK, 'RTC_SYNC_STATUS_PLL_CHANGING_MASK');

  { qcax_ce_regs. }
  Same(CopyEngineSourceRingBase, AthReg_qcax_ce_regs_sr_base_addr_lo, 'sr_base_addr_lo');
  Same(CopyEngineSourceRingSize, AthReg_qcax_ce_regs_sr_size_addr, 'sr_size_addr');
  Same(CopyEngineDestinationRingBase, AthReg_qcax_ce_regs_dr_base_addr_lo, 'dr_base_addr_lo');
  Same(CopyEngineDestinationRingSize, AthReg_qcax_ce_regs_dr_size_addr, 'dr_size_addr');
  Same(CopyEngineControl1, AthReg_qcax_ce_regs_ctrl1_regs_addr, 'ctrl1_regs->addr');
  Same(CopyEngineHostInterruptEnable, AthReg_qcax_ce_regs_host_ie_addr, 'host_ie_addr');
  Same(CopyEngineWatermarkStatus, AthReg_qcax_ce_regs_wm_regs_addr, 'wm_regs->addr');
  Same(CopyEngineMiscInterruptEnable, AthReg_qcax_ce_regs_misc_ie_addr, 'misc_ie_addr');
  Same(CopyEngineSourceWriteIndex, AthReg_qcax_ce_regs_sr_wr_index_addr, 'sr_wr_index_addr');
  Same(CopyEngineDestinationWriteIndex, AthReg_qcax_ce_regs_dst_wr_index_addr, 'dst_wr_index_addr');
  Same(CopyEngineCurrentSourceReadIndex, AthReg_qcax_ce_regs_current_srri_addr, 'current_srri_addr');
  Same(CopyEngineCurrentDestinationReadIndex, AthReg_qcax_ce_regs_current_drri_addr, 'current_drri_addr');
  Same(CopyEngineSourceWatermark, AthReg_qcax_ce_regs_wm_srcr_addr, 'wm_srcr->addr');
  Same(CopyEngineDestinationWatermark, AthReg_qcax_ce_regs_wm_dstr_addr, 'wm_dstr->addr');
  Same(CopyEngineControl1DmaxMask, AthReg_qcax_ce_regs_ctrl1_regs_dmax_mask, 'ctrl1 dmax mask');
  Same(CopyEngineControl1SourceSwap, AthReg_qcax_ce_regs_ctrl1_regs_src_ring_mask, 'ctrl1 src_ring mask');
  Same(CopyEngineControl1DestinationSwap, AthReg_qcax_ce_regs_ctrl1_regs_dst_ring_mask, 'ctrl1 dst_ring mask');
  Same(CopyEngineCopyComplete, AthReg_qcax_ce_regs_wm_regs_cc_mask, 'wm_regs->cc_mask');
  Same(CopyEngineWatermarkMask, AthReg_qcax_ce_regs_wm_regs_wm_mask, 'wm_regs->wm_mask');
  Same(CopyEngineMiscErrorMask, AthReg_qcax_ce_regs_misc_regs_err_mask, 'misc_regs->err_mask');
  Same(CopyEngineWatermarkLowMask, AthReg_qcax_ce_regs_wm_srcr_wm_low_mask, 'wm_srcr->wm_low->mask');
  Same(CopyEngineWatermarkHighMask, AthReg_qcax_ce_regs_wm_srcr_wm_high_mask, 'wm_srcr->wm_high->mask');
  Same(CopyEngineWatermarkLowMask, AthReg_qcax_ce_regs_wm_dstr_wm_low_mask, 'wm_dstr->wm_low->mask');
  Same(CopyEngineWatermarkHighMask, AthReg_qcax_ce_regs_wm_dstr_wm_high_mask, 'wm_dstr->wm_high->mask');

  { targaddrs.h. }
  Same(HostInterestAddress, AthValue_QCA988X_HOST_INTEREST_ADDRESS, 'QCA988X_HOST_INTEREST_ADDRESS');
  Same(HostInterestAppHostInterest, AthAt_host_interest_hi_app_host_interest, 'hi_app_host_interest');
  Same(HostInterestOptionFlag, AthAt_host_interest_hi_option_flag, 'hi_option_flag');
  Same(HostInterestSerialEnable, AthAt_host_interest_hi_serial_enable, 'hi_serial_enable');
  Same(HostInterestSkipClockInit, AthAt_host_interest_hi_skip_clock_init, 'hi_skip_clock_init');
  Same(HostInterestBigEndian, AthAt_host_interest_hi_be, 'hi_be');
  Same(HostInterestBoardData, AthAt_host_interest_hi_board_data, 'hi_board_data');
  Same(HostInterestBoardDataInitialized, AthAt_host_interest_hi_board_data_initialized, 'hi_board_data_initialized');
  Same(HostInterestDesiredBaudRate, AthAt_host_interest_hi_desired_baud_rate, 'hi_desired_baud_rate');
  Same(HostInterestDebugUartTransmitPin, AthAt_host_interest_hi_dbg_uart_txpin, 'hi_dbg_uart_txpin');
  Same(HostInterestBoardExtendedData, AthAt_host_interest_hi_board_ext_data, 'hi_board_ext_data');
  Same(HostInterestUartPowerParametersExtended, AthAt_host_interest_hi_hci_uart_pwr_mgmt_params_ext,
    'hi_hci_uart_pwr_mgmt_params_ext');
  Same(HostInterestOptionFlag2, AthAt_host_interest_hi_option_flag2, 'hi_option_flag2');
  Same(HostInterestInterconnectState, AthAt_host_interest_hi_interconnect_state, 'hi_interconnect_state');
  Same(HostInterestEarlyAllocation, AthAt_host_interest_hi_early_alloc, 'hi_early_alloc');
  Same(HostInterestFirmwareSwap, AthAt_host_interest_hi_fw_swap, 'hi_fw_swap');
  Same(HostInterestOptionNumberOfDevicesShift, AthValue_HI_OPTION_NUM_DEV_SHIFT, 'HI_OPTION_NUM_DEV_SHIFT');
  Same(HostInterestOptionFirmwareModeAccessPoint, AthValue_HI_OPTION_FW_MODE_AP, 'HI_OPTION_FW_MODE_AP');
  Same(HostInterestOptionFirmwareModeShift, AthValue_HI_OPTION_FW_MODE_SHIFT, 'HI_OPTION_FW_MODE_SHIFT');
  Same(HostInterestOptionMacAddressMethodShift, AthValue_HI_OPTION_MAC_ADDR_METHOD_SHIFT,
    'HI_OPTION_MAC_ADDR_METHOD_SHIFT');
  Same(HostInterestOptionFirmwareBridgeShift, AthValue_HI_OPTION_FW_BRIDGE_SHIFT, 'HI_OPTION_FW_BRIDGE_SHIFT');
  Same(HostInterestOptionFirmwareSubmodeShift, AthValue_HI_OPTION_FW_SUBMODE_SHIFT, 'HI_OPTION_FW_SUBMODE_SHIFT');
  Same(HostInterestOptionEarlyConfigurationDone, AthValue_HI_OPTION_EARLY_CFG_DONE, 'HI_OPTION_EARLY_CFG_DONE');
  Same(EarlyAllocationMagic, AthValue_HI_EARLY_ALLOC_MAGIC, 'HI_EARLY_ALLOC_MAGIC');
  Same(EarlyAllocationMagicShift, AthValue_HI_EARLY_ALLOC_MAGIC_SHIFT, 'HI_EARLY_ALLOC_MAGIC_SHIFT');
  Same(EarlyAllocationMagicMask, AthValue_HI_EARLY_ALLOC_MAGIC_MASK, 'HI_EARLY_ALLOC_MAGIC_MASK');
  Same(EarlyAllocationBanksMask, AthValue_HI_EARLY_ALLOC_IRAM_BANKS_MASK, 'HI_EARLY_ALLOC_IRAM_BANKS_MASK');
  Same(HtcProtocolVersion, AthValue_HTC_PROTOCOL_VERSION, 'HTC_PROTOCOL_VERSION');
  Same(PcieStatePipeConfiguration, AthAt_pcie_state_pipe_cfg_addr, 'pcie_state.pipe_cfg_addr');
  Same(PcieStateServiceMap, AthAt_pcie_state_svc_to_pipe_map, 'pcie_state.svc_to_pipe_map');
  Same(PcieStateConfigurationFlags, AthAt_pcie_state_config_flags, 'pcie_state.config_flags');
  Same(PcieConfigurationEnableL1, AthValue_PCIE_CONFIG_FLAG_ENABLE_L1, 'PCIE_CONFIG_FLAG_ENABLE_L1');

  { Chips, revisions and timeouts. }
  Same(Qca6174DeviceId, AthValue_QCA6174_2_1_DEVICE_ID, 'QCA6174_2_1_DEVICE_ID');
  Same(Qca6164DeviceId, AthValue_QCA6164_2_1_DEVICE_ID, 'QCA6164_2_1_DEVICE_ID');
  Same(Qca9377DeviceId, AthValue_QCA9377_1_0_DEVICE_ID, 'QCA9377_1_0_DEVICE_ID');
  Same(Qca6174Revision10, AthValue_QCA6174_HW_1_0_CHIP_ID_REV, 'QCA6174_HW_1_0_CHIP_ID_REV');
  Same(Qca6174Revision11, AthValue_QCA6174_HW_1_1_CHIP_ID_REV, 'QCA6174_HW_1_1_CHIP_ID_REV');
  Same(Qca6174Revision13, AthValue_QCA6174_HW_1_3_CHIP_ID_REV, 'QCA6174_HW_1_3_CHIP_ID_REV');
  Same(Qca6174Revision21, AthValue_QCA6174_HW_2_1_CHIP_ID_REV, 'QCA6174_HW_2_1_CHIP_ID_REV');
  Same(Qca6174Revision22, AthValue_QCA6174_HW_2_2_CHIP_ID_REV, 'QCA6174_HW_2_2_CHIP_ID_REV');
  Same(Qca6174Revision30, AthValue_QCA6174_HW_3_0_CHIP_ID_REV, 'QCA6174_HW_3_0_CHIP_ID_REV');
  Same(Qca6174Revision31, AthValue_QCA6174_HW_3_1_CHIP_ID_REV, 'QCA6174_HW_3_1_CHIP_ID_REV');
  Same(Qca6174Revision32, AthValue_QCA6174_HW_3_2_CHIP_ID_REV, 'QCA6174_HW_3_2_CHIP_ID_REV');
  Same(Qca9377Revision10, AthValue_QCA9377_HW_1_0_CHIP_ID_REV, 'QCA9377_HW_1_0_CHIP_ID_REV');
  Same(Qca9377Revision11, AthValue_QCA9377_HW_1_1_CHIP_ID_REV, 'QCA9377_HW_1_1_CHIP_ID_REV');
  Same(TargetWaitMilliseconds, AthValue_ATH10K_PCI_TARGET_WAIT, 'ATH10K_PCI_TARGET_WAIT');
  Same(PcieWakeTimeoutMicroseconds, AthValue_PCIE_WAKE_TIMEOUT, 'PCIE_WAKE_TIMEOUT');
  Same(PcieWakeLateMicroseconds, AthValue_PCIE_WAKE_LATE_US, 'PCIE_WAKE_LATE_US');
  Same(DiagTransferLimit, AthValue_DIAG_TRANSFER_LIMIT, 'DIAG_TRANSFER_LIMIT');
  Same(DiagAccessTimeoutMicroseconds, AthValue_DIAG_ACCESS_CE_TIMEOUT_US, 'DIAG_ACCESS_CE_TIMEOUT_US');
  Same(DiagAccessWaitMicroseconds, AthValue_DIAG_ACCESS_CE_WAIT_US, 'DIAG_ACCESS_CE_WAIT_US');
  Same(PatchLoadAddress, AthValue_QCA6174_HW_3_0_PATCH_LOAD_ADDR, 'QCA6174_HW_3_0_PATCH_LOAD_ADDR');
  Same(PatchLoadAddress, AthValue_QCA9377_HW_1_0_PATCH_LOAD_ADDR, 'QCA9377_HW_1_0_PATCH_LOAD_ADDR');

  { qca6174_clk. }
  Same(AtherosClockCount, AthValue_ATH10K_HW_REFCLK_COUNT, 'ATH10K_HW_REFCLK_COUNT');
  Same(AtherosClocks[0].ReferenceClock, AthReg_qca6174_clk_0_refclk, 'qca6174_clk[0].refclk');
  Same(AtherosClocks[0].Divide, AthReg_qca6174_clk_0_div, 'qca6174_clk[0].div');
  Same(AtherosClocks[0].Fraction, AthReg_qca6174_clk_0_rnfrac, 'qca6174_clk[0].rnfrac');
  Same(AtherosClocks[0].SettleTime, AthReg_qca6174_clk_0_settle_time, 'qca6174_clk[0].settle_time');
  Same(AtherosClocks[0].ReferenceDivide, AthReg_qca6174_clk_0_refdiv, 'qca6174_clk[0].refdiv');
  Same(AtherosClocks[0].OutputDivide, AthReg_qca6174_clk_0_outdiv, 'qca6174_clk[0].outdiv');
  Same(AtherosClocks[1].ReferenceClock, AthReg_qca6174_clk_1_refclk, 'qca6174_clk[1].refclk');
  Same(AtherosClocks[1].Divide, AthReg_qca6174_clk_1_div, 'qca6174_clk[1].div');
  Same(AtherosClocks[1].Fraction, AthReg_qca6174_clk_1_rnfrac, 'qca6174_clk[1].rnfrac');
  Same(AtherosClocks[1].SettleTime, AthReg_qca6174_clk_1_settle_time, 'qca6174_clk[1].settle_time');
  Same(AtherosClocks[2].ReferenceClock, AthReg_qca6174_clk_2_refclk, 'qca6174_clk[2].refclk');
  Same(AtherosClocks[2].Divide, AthReg_qca6174_clk_2_div, 'qca6174_clk[2].div');
  Same(AtherosClocks[2].Fraction, AthReg_qca6174_clk_2_rnfrac, 'qca6174_clk[2].rnfrac');
  Same(AtherosClocks[2].SettleTime, AthReg_qca6174_clk_2_settle_time, 'qca6174_clk[2].settle_time');
  Same(AtherosClocks[3].ReferenceClock, AthReg_qca6174_clk_3_refclk, 'qca6174_clk[3].refclk');
  Same(AtherosClocks[3].Divide, AthReg_qca6174_clk_3_div, 'qca6174_clk[3].div');
  Same(AtherosClocks[3].Fraction, AthReg_qca6174_clk_3_rnfrac, 'qca6174_clk[3].rnfrac');
  Same(AtherosClocks[3].SettleTime, AthReg_qca6174_clk_3_settle_time, 'qca6174_clk[3].settle_time');
  Same(AtherosClocks[4].ReferenceClock, AthReg_qca6174_clk_4_refclk, 'qca6174_clk[4].refclk');
  Same(AtherosClocks[4].Divide, AthReg_qca6174_clk_4_div, 'qca6174_clk[4].div');
  Same(AtherosClocks[4].Fraction, AthReg_qca6174_clk_4_rnfrac, 'qca6174_clk[4].rnfrac');
  Same(AtherosClocks[4].SettleTime, AthReg_qca6174_clk_4_settle_time, 'qca6174_clk[4].settle_time');
  Same(AtherosClocks[5].ReferenceClock, AthReg_qca6174_clk_5_refclk, 'qca6174_clk[5].refclk');
  Same(AtherosClocks[5].Divide, AthReg_qca6174_clk_5_div, 'qca6174_clk[5].div');
  Same(AtherosClocks[5].Fraction, AthReg_qca6174_clk_5_rnfrac, 'qca6174_clk[5].rnfrac');
  Same(AtherosClocks[5].SettleTime, AthReg_qca6174_clk_5_settle_time, 'qca6174_clk[5].settle_time');
  Same(AtherosClocks[6].ReferenceClock, AthReg_qca6174_clk_6_refclk, 'qca6174_clk[6].refclk');
  Same(AtherosClocks[6].Divide, AthReg_qca6174_clk_6_div, 'qca6174_clk[6].div');
  Same(AtherosClocks[6].Fraction, AthReg_qca6174_clk_6_rnfrac, 'qca6174_clk[6].rnfrac');
  Same(AtherosClocks[6].SettleTime, AthReg_qca6174_clk_6_settle_time, 'qca6174_clk[6].settle_time');
  Same(AtherosClocks[7].ReferenceClock, AthReg_qca6174_clk_7_refclk, 'qca6174_clk[7].refclk');
  Same(AtherosClocks[7].Divide, AthReg_qca6174_clk_7_div, 'qca6174_clk[7].div');
  Same(AtherosClocks[7].Fraction, AthReg_qca6174_clk_7_rnfrac, 'qca6174_clk[7].rnfrac');
  Same(AtherosClocks[7].SettleTime, AthReg_qca6174_clk_7_settle_time, 'qca6174_clk[7].settle_time');
  for Index := 1 to 7 do
    Same(AtherosClocks[Index].OutputDivide, AthReg_qca6174_clk_1_outdiv, 'qca6174_clk[].outdiv');
end;

procedure SameChip(Port: Integer; const Name, Directory: string; Id, DeviceId, UsesQca6174Ops, DiagDownload,
  CpuFrequency, PeerStats, BoardSize, BoardExtendedSize, CalibrationLength, OtpParameter, PatchAddress,
  Bus: Int64);
var
  Chip: TAtherosChip;
begin
  Chip := AtherosChips[Port];
  SameText(Chip.Name, Name, 'hw_params name');
  SameText(Chip.Directory, Directory, Name + ' fw.dir');
  Same(Chip.TargetVersion, Id, Name + ' id');
  Same(Chip.DeviceId, DeviceId, Name + ' dev_id');
  Same(Ord(Chip.EnablesPll), UsesQca6174Ops, Name + ' hw_ops is qca6174_ops (enable_pll_clk)');
  Same(Ord(Chip.DiagDownload), DiagDownload, Name + ' fw_diag_ce_download');
  Same(Chip.TargetCpuFrequency, CpuFrequency, Name + ' target_cpu_freq');
  Same(Ord(Chip.SupportsPeerStatsInfo), PeerStats, Name + ' supports_peer_stats_info');
  Same(BoardDataSize, BoardSize, Name + ' fw.board_size');
  Same(BoardExtendedDataSize, BoardExtendedSize, Name + ' fw.board_ext_size');
  Same(CalibrationDataLength, CalibrationLength, Name + ' cal_data_len');
  Same(OtpExecuteParameter, OtpParameter, Name + ' otp_exe_param');
  Same(PatchLoadAddress, PatchAddress, Name + ' patch_load_addr');
  Same(0, Bus, Name + ' bus (ATH10K_BUS_PCI)');
end;

procedure TestChips;
begin
  Same(AtherosChipCount, 6, 'the PCI QCA6174 family entries of ath10k_hw_params_list');
  Same(AthValue_ATH10K_BUS_PCI, 0, 'ATH10K_BUS_PCI');
  SameChip(0, AthText_ath10k_hw_params_list_4_name, AthText_ath10k_hw_params_list_4_fw_dir,
      AthTable_ath10k_hw_params_list_4_id, AthTable_ath10k_hw_params_list_4_dev_id,
    AthTable_ath10k_hw_params_list_4_uses_qca6174_ops, AthTable_ath10k_hw_params_list_4_fw_diag_ce_download,
        AthTable_ath10k_hw_params_list_4_target_cpu_freq,
    AthTable_ath10k_hw_params_list_4_supports_peer_stats_info, AthTable_ath10k_hw_params_list_4_fw_board_size,
        AthTable_ath10k_hw_params_list_4_fw_board_ext_size,
    AthTable_ath10k_hw_params_list_4_cal_data_len, AthTable_ath10k_hw_params_list_4_otp_exe_param,
        AthTable_ath10k_hw_params_list_4_patch_load_addr, AthTable_ath10k_hw_params_list_4_bus);
  SameChip(1, AthText_ath10k_hw_params_list_5_name, AthText_ath10k_hw_params_list_5_fw_dir,
      AthTable_ath10k_hw_params_list_5_id, AthTable_ath10k_hw_params_list_5_dev_id,
    AthTable_ath10k_hw_params_list_5_uses_qca6174_ops, AthTable_ath10k_hw_params_list_5_fw_diag_ce_download,
        AthTable_ath10k_hw_params_list_5_target_cpu_freq,
    AthTable_ath10k_hw_params_list_5_supports_peer_stats_info, AthTable_ath10k_hw_params_list_5_fw_board_size,
        AthTable_ath10k_hw_params_list_5_fw_board_ext_size,
    AthTable_ath10k_hw_params_list_5_cal_data_len, AthTable_ath10k_hw_params_list_5_otp_exe_param,
        AthTable_ath10k_hw_params_list_5_patch_load_addr, AthTable_ath10k_hw_params_list_5_bus);
  SameChip(2, AthText_ath10k_hw_params_list_6_name, AthText_ath10k_hw_params_list_6_fw_dir,
      AthTable_ath10k_hw_params_list_6_id, AthTable_ath10k_hw_params_list_6_dev_id,
    AthTable_ath10k_hw_params_list_6_uses_qca6174_ops, AthTable_ath10k_hw_params_list_6_fw_diag_ce_download,
        AthTable_ath10k_hw_params_list_6_target_cpu_freq,
    AthTable_ath10k_hw_params_list_6_supports_peer_stats_info, AthTable_ath10k_hw_params_list_6_fw_board_size,
        AthTable_ath10k_hw_params_list_6_fw_board_ext_size,
    AthTable_ath10k_hw_params_list_6_cal_data_len, AthTable_ath10k_hw_params_list_6_otp_exe_param,
        AthTable_ath10k_hw_params_list_6_patch_load_addr, AthTable_ath10k_hw_params_list_6_bus);
  SameChip(3, AthText_ath10k_hw_params_list_7_name, AthText_ath10k_hw_params_list_7_fw_dir,
      AthTable_ath10k_hw_params_list_7_id, AthTable_ath10k_hw_params_list_7_dev_id,
    AthTable_ath10k_hw_params_list_7_uses_qca6174_ops, AthTable_ath10k_hw_params_list_7_fw_diag_ce_download,
        AthTable_ath10k_hw_params_list_7_target_cpu_freq,
    AthTable_ath10k_hw_params_list_7_supports_peer_stats_info, AthTable_ath10k_hw_params_list_7_fw_board_size,
        AthTable_ath10k_hw_params_list_7_fw_board_ext_size,
    AthTable_ath10k_hw_params_list_7_cal_data_len, AthTable_ath10k_hw_params_list_7_otp_exe_param,
        AthTable_ath10k_hw_params_list_7_patch_load_addr, AthTable_ath10k_hw_params_list_7_bus);
  SameChip(4, AthText_ath10k_hw_params_list_11_name, AthText_ath10k_hw_params_list_11_fw_dir,
      AthTable_ath10k_hw_params_list_11_id, AthTable_ath10k_hw_params_list_11_dev_id,
    AthTable_ath10k_hw_params_list_11_uses_qca6174_ops, AthTable_ath10k_hw_params_list_11_fw_diag_ce_download,
        AthTable_ath10k_hw_params_list_11_target_cpu_freq,
    AthTable_ath10k_hw_params_list_11_supports_peer_stats_info, AthTable_ath10k_hw_params_list_11_fw_board_size,
        AthTable_ath10k_hw_params_list_11_fw_board_ext_size,
    AthTable_ath10k_hw_params_list_11_cal_data_len, AthTable_ath10k_hw_params_list_11_otp_exe_param,
        AthTable_ath10k_hw_params_list_11_patch_load_addr, AthTable_ath10k_hw_params_list_11_bus);
  SameChip(5, AthText_ath10k_hw_params_list_12_name, AthText_ath10k_hw_params_list_12_fw_dir,
      AthTable_ath10k_hw_params_list_12_id, AthTable_ath10k_hw_params_list_12_dev_id,
    AthTable_ath10k_hw_params_list_12_uses_qca6174_ops, AthTable_ath10k_hw_params_list_12_fw_diag_ce_download,
        AthTable_ath10k_hw_params_list_12_target_cpu_freq,
    AthTable_ath10k_hw_params_list_12_supports_peer_stats_info, AthTable_ath10k_hw_params_list_12_fw_board_size,
        AthTable_ath10k_hw_params_list_12_fw_board_ext_size,
    AthTable_ath10k_hw_params_list_12_cal_data_len, AthTable_ath10k_hw_params_list_12_otp_exe_param,
        AthTable_ath10k_hw_params_list_12_patch_load_addr, AthTable_ath10k_hw_params_list_12_bus);
end;

function Le32At(Data: PByte; Offset: Integer): Int64;
begin
  Result := LongWord(Data[Offset]) or (LongWord(Data[Offset + 1]) shl 8) or (LongWord(Data[Offset + 2]) shl 16) or
    (LongWord(Data[Offset + 3]) shl 24);
end;

function Le16At(Data: PByte; Offset: Integer): Int64;
begin
  Result := Word(Data[Offset]) or (Word(Data[Offset + 1]) shl 8);
end;

procedure SameAttributes(Engine: Integer; Flags, SourceEntries, SourceMaximum, DestinationEntries: Int64);
var
  Name: string;
begin
  Name := Format('pci_host_ce_config_wlan[%d]', [Engine]);
  Same(HostCopyEngineAttributes[Engine].Flags, Flags, Name + '.flags');
  Same(HostCopyEngineAttributes[Engine].SourceEntries, SourceEntries, Name + '.src_nentries');
  Same(HostCopyEngineAttributes[Engine].SourceMaximumBytes, SourceMaximum, Name + '.src_sz_max');
  Same(HostCopyEngineAttributes[Engine].DestinationEntries, DestinationEntries, Name + '.dest_nentries');
end;

procedure SamePipe(Data: PByte; Index: Integer; Pipe, Direction, Entries, MaximumBytes, Flags, Reserved: Int64);
var
  Name: string;
  Base: Integer;
begin
  Name := Format('pci_target_ce_config_wlan[%d]', [Index]);
  Base := Index * AthSize_ce_pipe_config;
  Same(Le32At(Data, Base + AthAt_ce_pipe_config_pipenum), Pipe, Name + '.pipenum');
  Same(Le32At(Data, Base + AthAt_ce_pipe_config_pipedir), Direction, Name + '.pipedir');
  Same(Le32At(Data, Base + AthAt_ce_pipe_config_nentries), Entries, Name + '.nentries');
  Same(Le32At(Data, Base + AthAt_ce_pipe_config_nbytes_max), MaximumBytes, Name + '.nbytes_max');
  Same(Le32At(Data, Base + AthAt_ce_pipe_config_flags), Flags, Name + '.flags');
  Same(Le32At(Data, Base + AthAt_ce_pipe_config_reserved), Reserved, Name + '.reserved');
end;

procedure SameService(Data: PByte; Index: Integer; Service, Direction, Pipe: Int64);
var
  Name: string;
  Base: Integer;
  Uplink, Downlink: Byte;
begin
  Name := Format('pci_target_service_to_ce_map_wlan[%d]', [Index]);
  Base := Index * AthSize_ce_service_to_pipe;
  Same(Le32At(Data, Base + AthAt_ce_service_to_pipe_service_id), Service, Name + '.service_id');
  Same(Le32At(Data, Base + AthAt_ce_service_to_pipe_pipedir), Direction, Name + '.pipedir');
  Same(Le32At(Data, Base + AthAt_ce_service_to_pipe_pipenum), Pipe, Name + '.pipenum');
  { ath10k_pci_hif_map_service_to_pipe reads the same table. }
  if (Service <> 0) and MapServiceToPipe(Service, Uplink, Downlink) then
  begin
    if Direction = AthValue_PIPEDIR_OUT then
      Same(Uplink, Pipe, Name + ': the uplink pipe MapServiceToPipe gives')
    else if Direction = AthValue_PIPEDIR_IN then
      Same(Downlink, Pipe, Name + ': the downlink pipe MapServiceToPipe gives');
  end
  else if Service <> 0 then
    Check(False, 'ath10k audit: ' + Name + ': MapServiceToPipe knows the service');
end;

procedure TestCopyEngines;
var
  Pipes: array[0..TargetPipeConfigurationBytes - 1] of Byte;
  Map: array[0..ServiceMapBytes - 1] of Byte;
  Descriptor: array[0..7] of Byte;
begin
  Same(HostCopyEngineCount, AthReg_qca6174_values_ce_count, 'the host copy engines (ce_count)');
  Same(DiagCopyEngine, AthValue_CE_DIAG_PIPE, 'CE_DIAG_PIPE');
  Same(CopyEngineDescriptorBytes, AthSize_ce_desc, 'sizeof(struct ce_desc)');
  Same(CopyEngineDescriptorAlignment, AthValue_CE_DESC_RING_ALIGN, 'CE_DESC_RING_ALIGN');
  Same(CopyEngineDescriptorGather, AthValue_CE_DESC_FLAGS_GATHER, 'CE_DESC_FLAGS_GATHER');
  Same(CopyEngineDescriptorByteSwap, AthValue_CE_DESC_FLAGS_BYTE_SWAP, 'CE_DESC_FLAGS_BYTE_SWAP');
  Same(CopyEngineSendGather, AthValue_CE_SEND_FLAG_GATHER, 'CE_SEND_FLAG_GATHER');
  Same(CopyEngineAttributeDisableInterrupt, AthValue_CE_ATTR_DIS_INTR, 'CE_ATTR_DIS_INTR');
  Same(CopyEngineAttributePoll, AthValue_CE_ATTR_POLL, 'CE_ATTR_POLL');
  Same(PipeDirectionNone, AthValue_PIPEDIR_NONE, 'PIPEDIR_NONE');
  Same(PipeDirectionIn, AthValue_PIPEDIR_IN, 'PIPEDIR_IN');
  Same(PipeDirectionOut, AthValue_PIPEDIR_OUT, 'PIPEDIR_OUT');
  Same(PipeDirectionInOut, AthValue_PIPEDIR_INOUT, 'PIPEDIR_INOUT');
  Same(ServiceReserved, AthValue_ATH10K_HTC_SVC_ID_RESERVED, 'ATH10K_HTC_SVC_ID_RESERVED');
  Same(ServiceReservedControl, AthValue_ATH10K_HTC_SVC_ID_RSVD_CTRL, 'ATH10K_HTC_SVC_ID_RSVD_CTRL');
  Same(ServiceWmiControl, AthValue_ATH10K_HTC_SVC_ID_WMI_CONTROL, 'ATH10K_HTC_SVC_ID_WMI_CONTROL');
  Same(ServiceWmiDataBestEffort, AthValue_ATH10K_HTC_SVC_ID_WMI_DATA_BE, 'ATH10K_HTC_SVC_ID_WMI_DATA_BE');
  Same(ServiceWmiDataBackground, AthValue_ATH10K_HTC_SVC_ID_WMI_DATA_BK, 'ATH10K_HTC_SVC_ID_WMI_DATA_BK');
  Same(ServiceWmiDataVideo, AthValue_ATH10K_HTC_SVC_ID_WMI_DATA_VI, 'ATH10K_HTC_SVC_ID_WMI_DATA_VI');
  Same(ServiceWmiDataVoice, AthValue_ATH10K_HTC_SVC_ID_WMI_DATA_VO, 'ATH10K_HTC_SVC_ID_WMI_DATA_VO');
  Same(ServiceHttData, AthValue_ATH10K_HTC_SVC_ID_HTT_DATA_MSG, 'ATH10K_HTC_SVC_ID_HTT_DATA_MSG');
  Same(ServiceTestRawStreams, AthValue_ATH10K_HTC_SVC_ID_TEST_RAW_STREAMS, 'ATH10K_HTC_SVC_ID_TEST_RAW_STREAMS');
  { The descriptor as ath10k_ce_send_nolock writes it. }
  WriteCopyEngineDescriptor(@Descriptor[0], $11223344, $5566, CopyEngineDescriptorFlags(9, True, False));
  Same(Le32At(@Descriptor[0], AthAt_ce_desc_addr), $11223344, 'ce_desc.addr');
  Same(Le16At(@Descriptor[0], AthAt_ce_desc_nbytes), $5566, 'ce_desc.nbytes');
  Same(Le16At(@Descriptor[0], AthAt_ce_desc_flags), ((9 shl AthReg_qca6174_values_ce_desc_meta_data_lsb) and
    AthReg_qca6174_values_ce_desc_meta_data_mask) or AthValue_CE_DESC_FLAGS_GATHER, 'ce_desc.flags');
  SameAttributes(0, AthTable_pci_host_ce_config_wlan_0_flags, AthTable_pci_host_ce_config_wlan_0_src_nentries,
    AthTable_pci_host_ce_config_wlan_0_src_sz_max, AthTable_pci_host_ce_config_wlan_0_dest_nentries);
  SameAttributes(1, AthTable_pci_host_ce_config_wlan_1_flags, AthTable_pci_host_ce_config_wlan_1_src_nentries,
    AthTable_pci_host_ce_config_wlan_1_src_sz_max, AthTable_pci_host_ce_config_wlan_1_dest_nentries);
  SameAttributes(2, AthTable_pci_host_ce_config_wlan_2_flags, AthTable_pci_host_ce_config_wlan_2_src_nentries,
    AthTable_pci_host_ce_config_wlan_2_src_sz_max, AthTable_pci_host_ce_config_wlan_2_dest_nentries);
  SameAttributes(3, AthTable_pci_host_ce_config_wlan_3_flags, AthTable_pci_host_ce_config_wlan_3_src_nentries,
    AthTable_pci_host_ce_config_wlan_3_src_sz_max, AthTable_pci_host_ce_config_wlan_3_dest_nentries);
  SameAttributes(4, AthTable_pci_host_ce_config_wlan_4_flags, AthTable_pci_host_ce_config_wlan_4_src_nentries,
    AthTable_pci_host_ce_config_wlan_4_src_sz_max, AthTable_pci_host_ce_config_wlan_4_dest_nentries);
  SameAttributes(5, AthTable_pci_host_ce_config_wlan_5_flags, AthTable_pci_host_ce_config_wlan_5_src_nentries,
    AthTable_pci_host_ce_config_wlan_5_src_sz_max, AthTable_pci_host_ce_config_wlan_5_dest_nentries);
  SameAttributes(6, AthTable_pci_host_ce_config_wlan_6_flags, AthTable_pci_host_ce_config_wlan_6_src_nentries,
    AthTable_pci_host_ce_config_wlan_6_src_sz_max, AthTable_pci_host_ce_config_wlan_6_dest_nentries);
  SameAttributes(7, AthTable_pci_host_ce_config_wlan_7_flags, AthTable_pci_host_ce_config_wlan_7_src_nentries,
    AthTable_pci_host_ce_config_wlan_7_src_sz_max, AthTable_pci_host_ce_config_wlan_7_dest_nentries);
  Same(TargetPipeConfigurationBytes, AthReg_qca6174_values_num_target_ce_config_wlan * AthSize_ce_pipe_config,
    'the pipe configuration ath10k_pci_init_config writes');
  BuildTargetPipeConfiguration(@Pipes[0]);
  SamePipe(Pipes, 0, AthTable_pci_target_ce_config_wlan_0_pipenum, AthTable_pci_target_ce_config_wlan_0_pipedir,
    AthTable_pci_target_ce_config_wlan_0_nentries, AthTable_pci_target_ce_config_wlan_0_nbytes_max,
    AthTable_pci_target_ce_config_wlan_0_flags, AthTable_pci_target_ce_config_wlan_0_reserved);
  SamePipe(Pipes, 1, AthTable_pci_target_ce_config_wlan_1_pipenum, AthTable_pci_target_ce_config_wlan_1_pipedir,
    AthTable_pci_target_ce_config_wlan_1_nentries, AthTable_pci_target_ce_config_wlan_1_nbytes_max,
    AthTable_pci_target_ce_config_wlan_1_flags, AthTable_pci_target_ce_config_wlan_1_reserved);
  SamePipe(Pipes, 2, AthTable_pci_target_ce_config_wlan_2_pipenum, AthTable_pci_target_ce_config_wlan_2_pipedir,
    AthTable_pci_target_ce_config_wlan_2_nentries, AthTable_pci_target_ce_config_wlan_2_nbytes_max,
    AthTable_pci_target_ce_config_wlan_2_flags, AthTable_pci_target_ce_config_wlan_2_reserved);
  SamePipe(Pipes, 3, AthTable_pci_target_ce_config_wlan_3_pipenum, AthTable_pci_target_ce_config_wlan_3_pipedir,
    AthTable_pci_target_ce_config_wlan_3_nentries, AthTable_pci_target_ce_config_wlan_3_nbytes_max,
    AthTable_pci_target_ce_config_wlan_3_flags, AthTable_pci_target_ce_config_wlan_3_reserved);
  SamePipe(Pipes, 4, AthTable_pci_target_ce_config_wlan_4_pipenum, AthTable_pci_target_ce_config_wlan_4_pipedir,
    AthTable_pci_target_ce_config_wlan_4_nentries, AthTable_pci_target_ce_config_wlan_4_nbytes_max,
    AthTable_pci_target_ce_config_wlan_4_flags, AthTable_pci_target_ce_config_wlan_4_reserved);
  SamePipe(Pipes, 5, AthTable_pci_target_ce_config_wlan_5_pipenum, AthTable_pci_target_ce_config_wlan_5_pipedir,
    AthTable_pci_target_ce_config_wlan_5_nentries, AthTable_pci_target_ce_config_wlan_5_nbytes_max,
    AthTable_pci_target_ce_config_wlan_5_flags, AthTable_pci_target_ce_config_wlan_5_reserved);
  SamePipe(Pipes, 6, AthTable_pci_target_ce_config_wlan_6_pipenum, AthTable_pci_target_ce_config_wlan_6_pipedir,
    AthTable_pci_target_ce_config_wlan_6_nentries, AthTable_pci_target_ce_config_wlan_6_nbytes_max,
    AthTable_pci_target_ce_config_wlan_6_flags, AthTable_pci_target_ce_config_wlan_6_reserved);
  Same(ServiceMapEntries, AthTable_pci_target_service_to_ce_map_wlan_count, 'the service map entries');
  Same(ServiceMapBytes, AthTable_pci_target_service_to_ce_map_wlan_count * AthSize_ce_service_to_pipe,
    'sizeof(pci_target_service_to_ce_map_wlan)');
  BuildServiceMap(@Map[0]);
  SameService(Map, 0, AthTable_pci_target_service_to_ce_map_wlan_0_service_id,
    AthTable_pci_target_service_to_ce_map_wlan_0_pipedir, AthTable_pci_target_service_to_ce_map_wlan_0_pipenum);
  SameService(Map, 1, AthTable_pci_target_service_to_ce_map_wlan_1_service_id,
    AthTable_pci_target_service_to_ce_map_wlan_1_pipedir, AthTable_pci_target_service_to_ce_map_wlan_1_pipenum);
  SameService(Map, 2, AthTable_pci_target_service_to_ce_map_wlan_2_service_id,
    AthTable_pci_target_service_to_ce_map_wlan_2_pipedir, AthTable_pci_target_service_to_ce_map_wlan_2_pipenum);
  SameService(Map, 3, AthTable_pci_target_service_to_ce_map_wlan_3_service_id,
    AthTable_pci_target_service_to_ce_map_wlan_3_pipedir, AthTable_pci_target_service_to_ce_map_wlan_3_pipenum);
  SameService(Map, 4, AthTable_pci_target_service_to_ce_map_wlan_4_service_id,
    AthTable_pci_target_service_to_ce_map_wlan_4_pipedir, AthTable_pci_target_service_to_ce_map_wlan_4_pipenum);
  SameService(Map, 5, AthTable_pci_target_service_to_ce_map_wlan_5_service_id,
    AthTable_pci_target_service_to_ce_map_wlan_5_pipedir, AthTable_pci_target_service_to_ce_map_wlan_5_pipenum);
  SameService(Map, 6, AthTable_pci_target_service_to_ce_map_wlan_6_service_id,
    AthTable_pci_target_service_to_ce_map_wlan_6_pipedir, AthTable_pci_target_service_to_ce_map_wlan_6_pipenum);
  SameService(Map, 7, AthTable_pci_target_service_to_ce_map_wlan_7_service_id,
    AthTable_pci_target_service_to_ce_map_wlan_7_pipedir, AthTable_pci_target_service_to_ce_map_wlan_7_pipenum);
  SameService(Map, 8, AthTable_pci_target_service_to_ce_map_wlan_8_service_id,
    AthTable_pci_target_service_to_ce_map_wlan_8_pipedir, AthTable_pci_target_service_to_ce_map_wlan_8_pipenum);
  SameService(Map, 9, AthTable_pci_target_service_to_ce_map_wlan_9_service_id,
    AthTable_pci_target_service_to_ce_map_wlan_9_pipedir, AthTable_pci_target_service_to_ce_map_wlan_9_pipenum);
  SameService(Map, 10, AthTable_pci_target_service_to_ce_map_wlan_10_service_id,
    AthTable_pci_target_service_to_ce_map_wlan_10_pipedir, AthTable_pci_target_service_to_ce_map_wlan_10_pipenum);
  SameService(Map, 11, AthTable_pci_target_service_to_ce_map_wlan_11_service_id,
    AthTable_pci_target_service_to_ce_map_wlan_11_pipedir, AthTable_pci_target_service_to_ce_map_wlan_11_pipenum);
  SameService(Map, 12, AthTable_pci_target_service_to_ce_map_wlan_12_service_id,
    AthTable_pci_target_service_to_ce_map_wlan_12_pipedir, AthTable_pci_target_service_to_ce_map_wlan_12_pipenum);
  SameService(Map, 13, AthTable_pci_target_service_to_ce_map_wlan_13_service_id,
    AthTable_pci_target_service_to_ce_map_wlan_13_pipedir, AthTable_pci_target_service_to_ce_map_wlan_13_pipenum);
  SameService(Map, 14, AthTable_pci_target_service_to_ce_map_wlan_14_service_id,
    AthTable_pci_target_service_to_ce_map_wlan_14_pipedir, AthTable_pci_target_service_to_ce_map_wlan_14_pipenum);
  SameService(Map, 15, AthTable_pci_target_service_to_ce_map_wlan_15_service_id,
    AthTable_pci_target_service_to_ce_map_wlan_15_pipedir, AthTable_pci_target_service_to_ce_map_wlan_15_pipenum);
  SameService(Map, 16, AthTable_pci_target_service_to_ce_map_wlan_16_service_id,
    AthTable_pci_target_service_to_ce_map_wlan_16_pipedir, AthTable_pci_target_service_to_ce_map_wlan_16_pipenum);
end;

procedure TestHtc;
var
  Buffer: array[0..63] of Byte;
  Length: Integer;
begin
  Same(HtcEndpointCount, AthValue_ATH10K_HTC_EP_COUNT, 'ATH10K_HTC_EP_COUNT');
  Same(HtcControlEndpoint, AthValue_ATH10K_HTC_EP_0, 'ATH10K_HTC_EP_0');
  Same(HtcHeaderBytes, AthSize_ath10k_htc_hdr, 'sizeof(struct ath10k_htc_hdr)');
  Same(HtcMaximumLength, AthValue_ATH10K_HTC_MAX_LEN, 'ATH10K_HTC_MAX_LEN');
  Same(HtcControlResponseCapacity, AthValue_ATH10K_HTC_MAX_CTRL_MSG_LEN, 'ATH10K_HTC_MAX_CTRL_MSG_LEN');
  Same(HtcRecordHeaderBytes, AthSize_ath10k_ath10k_htc_record_hdr, 'sizeof(struct ath10k_ath10k_htc_record_hdr)');
  Same(HtcCreditReportBytes, AthSize_ath10k_htc_credit_report, 'sizeof(struct ath10k_htc_credit_report)');
  Same(HtcLookaheadReportBytes, AthSize_ath10k_htc_lookahead_report, 'sizeof(struct ath10k_htc_lookahead_report)');
  Same(HtcLookaheadBundleBytes, AthSize_ath10k_htc_lookahead_bundle, 'sizeof(struct ath10k_htc_lookahead_bundle)');
  Same(HtcHostMaximumMessagesPerReceiveBundle, AthValue_HTC_HOST_MAX_MSG_PER_RX_BUNDLE,
      'HTC_HOST_MAX_MSG_PER_RX_BUNDLE');
  Same(HtcFlagNeedCreditUpdate, AthValue_ATH10K_HTC_FLAG_NEED_CREDIT_UPDATE, 'ATH10K_HTC_FLAG_NEED_CREDIT_UPDATE');
  Same(HtcFlagSendBundle, AthValue_ATH10K_HTC_FLAG_SEND_BUNDLE, 'ATH10K_HTC_FLAG_SEND_BUNDLE');
  Same(HtcFlagReceiveOneMoreBlock, AthValue_ATH10K_HTC_FLAGS_RECV_1MORE_BLOCK, 'ATH10K_HTC_FLAGS_RECV_1MORE_BLOCK');
  Same(HtcFlagTrailerPresent, AthValue_ATH10K_HTC_FLAG_TRAILER_PRESENT, 'ATH10K_HTC_FLAG_TRAILER_PRESENT');
  Same(HtcMessageReady, AthValue_ATH10K_HTC_MSG_READY_ID, 'ATH10K_HTC_MSG_READY_ID');
  Same(HtcMessageConnectService, AthValue_ATH10K_HTC_MSG_CONNECT_SERVICE_ID, 'ATH10K_HTC_MSG_CONNECT_SERVICE_ID');
  Same(HtcMessageConnectServiceResponse, AthValue_ATH10K_HTC_MSG_CONNECT_SERVICE_RESP_ID,
    'ATH10K_HTC_MSG_CONNECT_SERVICE_RESP_ID');
  Same(HtcMessageSetupComplete, AthValue_ATH10K_HTC_MSG_SETUP_COMPLETE_ID, 'ATH10K_HTC_MSG_SETUP_COMPLETE_ID');
  Same(HtcMessageSetupCompleteExtended, AthValue_ATH10K_HTC_MSG_SETUP_COMPLETE_EX_ID,
    'ATH10K_HTC_MSG_SETUP_COMPLETE_EX_ID');
  Same(HtcMessageSendSuspendComplete, AthValue_ATH10K_HTC_MSG_SEND_SUSPEND_COMPLETE,
    'ATH10K_HTC_MSG_SEND_SUSPEND_COMPLETE');
  Same(HtcRecordNull, AthValue_ATH10K_HTC_RECORD_NULL, 'ATH10K_HTC_RECORD_NULL');
  Same(HtcRecordCredits, AthValue_ATH10K_HTC_RECORD_CREDITS, 'ATH10K_HTC_RECORD_CREDITS');
  Same(HtcRecordLookahead, AthValue_ATH10K_HTC_RECORD_LOOKAHEAD, 'ATH10K_HTC_RECORD_LOOKAHEAD');
  Same(HtcRecordLookaheadBundle, AthValue_ATH10K_HTC_RECORD_LOOKAHEAD_BUNDLE, 'ATH10K_HTC_RECORD_LOOKAHEAD_BUNDLE');
  Same(HtcConnectReduceCreditDribble, AthValue_ATH10K_HTC_CONN_FLAGS_REDUCE_CREDIT_DRIBBLE,
    'ATH10K_HTC_CONN_FLAGS_REDUCE_CREDIT_DRIBBLE');
  Same(HtcConnectDisableCreditFlow, AthValue_ATH10K_HTC_CONN_FLAGS_DISABLE_CREDIT_FLOW_CTRL,
    'ATH10K_HTC_CONN_FLAGS_DISABLE_CREDIT_FLOW_CTRL');
  Same(HtcConnectReceiveAllocationMask, AthValue_ATH10K_HTC_CONN_FLAGS_RECV_ALLOC_MASK,
    'ATH10K_HTC_CONN_FLAGS_RECV_ALLOC_MASK');
  Same(HtcConnectReceiveAllocationShift, AthValue_ATH10K_HTC_CONN_FLAGS_RECV_ALLOC_LSB,
    'ATH10K_HTC_CONN_FLAGS_RECV_ALLOC_LSB');
  Same(HtcConnectStatusSuccess, AthValue_ATH10K_HTC_CONN_SVC_STATUS_SUCCESS, 'ATH10K_HTC_CONN_SVC_STATUS_SUCCESS');
  Same(HtcConnectStatusNotFound, AthValue_ATH10K_HTC_CONN_SVC_STATUS_NOT_FOUND, 'ATH10K_HTC_CONN_SVC_STATUS_NOT_FOUND');
  Same(HtcConnectStatusFailed, AthValue_ATH10K_HTC_CONN_SVC_STATUS_FAILED, 'ATH10K_HTC_CONN_SVC_STATUS_FAILED');
  Same(HtcConnectStatusNoResources, AthValue_ATH10K_HTC_CONN_SVC_STATUS_NO_RESOURCES,
    'ATH10K_HTC_CONN_SVC_STATUS_NO_RESOURCES');
  Same(HtcConnectStatusNoMoreEndpoints, AthValue_ATH10K_HTC_CONN_SVC_STATUS_NO_MORE_EP,
    'ATH10K_HTC_CONN_SVC_STATUS_NO_MORE_EP');
  Same(HtcReadyExtendedAlternateDataMask, AthValue_ATH10K_HTC_MSG_READY_EXT_ALT_DATA_MASK,
    'ATH10K_HTC_MSG_READY_EXT_ALT_DATA_MASK');
  Same(HtcReadyMessageBytes, AthSize_ath10k_ath10k_htc_msg_hdr + AthSize_ath10k_htc_ready,
    'sizeof(msg->hdr) + sizeof(msg->ready)');
  Same(HtcReadyExtendedMessageBytes, AthSize_ath10k_ath10k_htc_msg_hdr + AthSize_ath10k_htc_ready_extended,
    'sizeof(msg->hdr) + sizeof(msg->ready_ext)');
  Same(HtcConnectServiceMessageBytes, AthSize_ath10k_ath10k_htc_msg_hdr + AthSize_ath10k_htc_conn_svc,
    'sizeof(msg->hdr) + sizeof(msg->connect_service)');
  Same(HtcConnectServiceResponseBytes, AthSize_ath10k_ath10k_htc_msg_hdr + AthSize_ath10k_htc_conn_svc_response,
    'sizeof(msg->hdr) + sizeof(msg->connect_service_response)');
  Same(HtcSetupCompleteExtendedBytes, AthSize_ath10k_ath10k_htc_msg_hdr +
    AthSize_ath10k_htc_setup_complete_extended, 'sizeof(msg->hdr) + sizeof(msg->setup_complete_ext)');

  { The header, field by field. }
  WriteHtcHeader(@Buffer[0], 7, True, $1234, $56);
  Same(Buffer[AthAt_ath10k_htc_hdr_eid], 7, 'ath10k_htc_hdr.eid');
  Same(Buffer[AthAt_ath10k_htc_hdr_flags], AthValue_ATH10K_HTC_FLAG_NEED_CREDIT_UPDATE, 'ath10k_htc_hdr.flags');
  Same(Le16At(@Buffer[0], AthAt_ath10k_htc_hdr_len), $1234, 'ath10k_htc_hdr.len');
  Same(Buffer[AthAt_ath10k_htc_hdr_seq_no], $56, 'ath10k_htc_hdr.seq_no');
  Same(Buffer[AthAt_ath10k_htc_hdr_trailer_len], 0, 'ath10k_htc_hdr.trailer_len (zero on transmit)');
  Length := BuildHtcConnectService(@Buffer[0], $300, 5, True);
  Same(Le16At(@Buffer[0], 0), AthValue_ATH10K_HTC_MSG_CONNECT_SERVICE_ID, 'connect_service message_id');
  Same(Le16At(@Buffer[0], 2 + AthAt_ath10k_htc_conn_svc_service_id), $300, 'ath10k_htc_conn_svc.service_id');
  Same(Le16At(@Buffer[0], 2 + AthAt_ath10k_htc_conn_svc_flags), (5 shl AthValue_ATH10K_HTC_CONN_FLAGS_RECV_ALLOC_LSB) or
    AthValue_ATH10K_HTC_CONN_FLAGS_DISABLE_CREDIT_FLOW_CTRL, 'ath10k_htc_conn_svc.flags');
  Same(Length, HtcConnectServiceMessageBytes, 'connect_service length');
end;

procedure TestBmi;
var
  Message: array[0..BmiMessageCapacity - 1] of Byte;
begin
  Same(BmiCommandDone, AthValue_BMI_DONE, 'BMI_DONE');
  Same(BmiCommandReadMemory, AthValue_BMI_READ_MEMORY, 'BMI_READ_MEMORY');
  Same(BmiCommandWriteMemory, AthValue_BMI_WRITE_MEMORY, 'BMI_WRITE_MEMORY');
  Same(BmiCommandExecute, AthValue_BMI_EXECUTE, 'BMI_EXECUTE');
  Same(BmiCommandSetAppStart, AthValue_BMI_SET_APP_START, 'BMI_SET_APP_START');
  Same(BmiCommandReadSocRegister, AthValue_BMI_READ_SOC_REGISTER, 'BMI_READ_SOC_REGISTER');
  Same(BmiCommandWriteSocRegister, AthValue_BMI_WRITE_SOC_REGISTER, 'BMI_WRITE_SOC_REGISTER');
  Same(BmiCommandGetTargetInfo, AthValue_BMI_GET_TARGET_INFO, 'BMI_GET_TARGET_INFO');
  Same(BmiCommandLzStreamStart, AthValue_BMI_LZ_STREAM_START, 'BMI_LZ_STREAM_START');
  Same(BmiCommandLzData, AthValue_BMI_LZ_DATA, 'BMI_LZ_DATA');
  Same(BmiMaximumDataSize, AthValue_BMI_MAX_DATA_SIZE, 'BMI_MAX_DATA_SIZE');
  Same(BmiTimeoutMilliseconds, AthValue_BMI_COMMUNICATION_TIMEOUT_HZ * 1000 div AthValue_HZ,
    'BMI_COMMUNICATION_TIMEOUT_HZ');
  Same(BmiParameterGetEepromBoardId, AthValue_BMI_PARAM_GET_EEPROM_BOARD_ID, 'BMI_PARAM_GET_EEPROM_BOARD_ID');
  Same(BmiBoardIdFromOtpMask, AthValue_ATH10K_BMI_BOARD_ID_FROM_OTP_MASK, 'ATH10K_BMI_BOARD_ID_FROM_OTP_MASK');
  Same(BmiBoardIdFromOtpShift, AthValue_ATH10K_BMI_BOARD_ID_FROM_OTP_LSB, 'ATH10K_BMI_BOARD_ID_FROM_OTP_LSB');
  Same(BmiChipIdFromOtpMask, AthValue_ATH10K_BMI_CHIP_ID_FROM_OTP_MASK, 'ATH10K_BMI_CHIP_ID_FROM_OTP_MASK');
  Same(BmiChipIdFromOtpShift, AthValue_ATH10K_BMI_CHIP_ID_FROM_OTP_LSB, 'ATH10K_BMI_CHIP_ID_FROM_OTP_LSB');
  Same(BmiExtendedBoardIdSupport, AthValue_ATH10K_BMI_EXT_BOARD_ID_SUPPORT, 'ATH10K_BMI_EXT_BOARD_ID_SUPPORT');
  Same(BmiBoardIdStatusMask, AthValue_ATH10K_BMI_BOARD_ID_STATUS_MASK, 'ATH10K_BMI_BOARD_ID_STATUS_MASK');
  Same(SegmentedFileMagic, AthValue_BMI_SGMTFILE_MAGIC_NUM, 'BMI_SGMTFILE_MAGIC_NUM');
  Same(SegmentedFileDone, AthValue_BMI_SGMTFILE_DONE, 'BMI_SGMTFILE_DONE');
  Same(SegmentedFileBoardData, AthValue_BMI_SGMTFILE_BDDATA, 'BMI_SGMTFILE_BDDATA');
  Same(SegmentedFileBeginAddress, AthValue_BMI_SGMTFILE_BEGINADDR, 'BMI_SGMTFILE_BEGINADDR');
  Same(SegmentedFileExecute, AthValue_BMI_SGMTFILE_EXEC, 'BMI_SGMTFILE_EXEC');
  Same(BmiTargetInfoResponseBytes, AthSize_bmi_resp_get_target_info, 'sizeof(resp.get_target_info)');
  Same(BmiTargetInfoVersionOffset, AthSize_bmi_resp_get_target_info_version, 'get_target_info.version');
  Same(BmiTargetInfoTypeOffset, AthSize_bmi_resp_get_target_info_type, 'get_target_info.type');
  Same(BmiLzDataHeaderBytes, AthSize_bmi_cmd_id + AthSize_bmi_cmd_lz_data, 'sizeof(cmd.id) + sizeof(cmd.lz_data)');
  Same(BmiWriteMemoryHeaderBytes, AthSize_bmi_cmd_id + AthSize_bmi_cmd_write_mem,
    'sizeof(cmd.id) + sizeof(cmd.write_mem)');

  Same(BuildDoneMessage(@Message[0]), AthSize_bmi_cmd_id + AthSize_bmi_cmd_done, 'BMI_DONE length');
  Same(Le32At(@Message[0], AthAt_bmi_cmd_id), AthValue_BMI_DONE, 'BMI_DONE id');
  Same(BuildGetTargetInfoMessage(@Message[0]), AthSize_bmi_cmd_id + AthSize_bmi_cmd_get_target_info,
    'BMI_GET_TARGET_INFO length');
  Same(BuildReadMemoryMessage(@Message[0], $11, $22), AthSize_bmi_cmd_id + AthSize_bmi_cmd_read_mem,
    'BMI_READ_MEMORY length');
  Same(Le32At(@Message[0], AthAt_bmi_cmd_read_mem_addr), $11, 'read_mem.addr');
  Same(Le32At(@Message[0], AthAt_bmi_cmd_read_mem_len), $22, 'read_mem.len');
  Same(BuildWriteMemoryHeader(@Message[0], $33, $44), AthAt_bmi_cmd_write_mem_payload, 'write_mem.payload');
  Same(Le32At(@Message[0], AthAt_bmi_cmd_write_mem_addr), $33, 'write_mem.addr');
  Same(Le32At(@Message[0], AthAt_bmi_cmd_write_mem_len), $44, 'write_mem.len');
  Same(BuildExecuteMessage(@Message[0], $55, $66), AthSize_bmi_cmd_id + AthSize_bmi_cmd_execute, 'BMI_EXECUTE length');
  Same(Le32At(@Message[0], AthAt_bmi_cmd_execute_addr), $55, 'execute.addr');
  Same(Le32At(@Message[0], AthAt_bmi_cmd_execute_param), $66, 'execute.param');
  Same(BuildSetAppStartMessage(@Message[0], $77), AthSize_bmi_cmd_id + AthSize_bmi_cmd_set_app_start,
    'BMI_SET_APP_START length');
  Same(Le32At(@Message[0], AthAt_bmi_cmd_set_app_start_addr), $77, 'set_app_start.addr');
  Same(BuildReadSocRegisterMessage(@Message[0], $88), AthSize_bmi_cmd_id + AthSize_bmi_cmd_read_soc_reg,
    'BMI_READ_SOC_REGISTER length');
  Same(Le32At(@Message[0], AthAt_bmi_cmd_read_soc_reg_addr), $88, 'read_soc_reg.addr');
  Same(BuildWriteSocRegisterMessage(@Message[0], $99, $AA), AthSize_bmi_cmd_id + AthSize_bmi_cmd_write_soc_reg,
    'BMI_WRITE_SOC_REGISTER length');
  Same(Le32At(@Message[0], AthAt_bmi_cmd_write_soc_reg_addr), $99, 'write_soc_reg.addr');
  Same(Le32At(@Message[0], AthAt_bmi_cmd_write_soc_reg_value), $AA, 'write_soc_reg.value');
end;

procedure TestFirmwareFiles;
begin
  Same(FirmwareElementVersion, AthValue_ATH10K_FW_IE_FW_VERSION, 'ATH10K_FW_IE_FW_VERSION');
  Same(FirmwareElementTimestamp, AthValue_ATH10K_FW_IE_TIMESTAMP, 'ATH10K_FW_IE_TIMESTAMP');
  Same(FirmwareElementFeatures, AthValue_ATH10K_FW_IE_FEATURES, 'ATH10K_FW_IE_FEATURES');
  Same(FirmwareElementImage, AthValue_ATH10K_FW_IE_FW_IMAGE, 'ATH10K_FW_IE_FW_IMAGE');
  Same(FirmwareElementOtpImage, AthValue_ATH10K_FW_IE_OTP_IMAGE, 'ATH10K_FW_IE_OTP_IMAGE');
  Same(FirmwareElementWmiOpVersion, AthValue_ATH10K_FW_IE_WMI_OP_VERSION, 'ATH10K_FW_IE_WMI_OP_VERSION');
  Same(FirmwareElementHttOpVersion, AthValue_ATH10K_FW_IE_HTT_OP_VERSION, 'ATH10K_FW_IE_HTT_OP_VERSION');
  Same(FirmwareElementCodeSwapImage, AthValue_ATH10K_FW_IE_FW_CODE_SWAP_IMAGE, 'ATH10K_FW_IE_FW_CODE_SWAP_IMAGE');
  Same(BoardElementBoard, AthValue_ATH10K_BD_IE_BOARD, 'ATH10K_BD_IE_BOARD');
  Same(BoardElementBoardExtended, AthValue_ATH10K_BD_IE_BOARD_EXT, 'ATH10K_BD_IE_BOARD_EXT');
  Same(BoardElementName, AthValue_ATH10K_BD_IE_BOARD_NAME, 'ATH10K_BD_IE_BOARD_NAME');
  Same(BoardElementData, AthValue_ATH10K_BD_IE_BOARD_DATA, 'ATH10K_BD_IE_BOARD_DATA');
  Same(FeatureExtendedWmiManagementReceive, AthValue_ATH10K_FW_FEATURE_EXT_WMI_MGMT_RX,
    'ATH10K_FW_FEATURE_EXT_WMI_MGMT_RX');
  Same(FeatureWmi10x, AthValue_ATH10K_FW_FEATURE_WMI_10X, 'ATH10K_FW_FEATURE_WMI_10X');
  Same(FeatureHasWmiManagementTransmit, AthValue_ATH10K_FW_FEATURE_HAS_WMI_MGMT_TX,
      'ATH10K_FW_FEATURE_HAS_WMI_MGMT_TX');
  Same(FeatureNoP2p, AthValue_ATH10K_FW_FEATURE_NO_P2P, 'ATH10K_FW_FEATURE_NO_P2P');
  Same(FeatureWmi102, AthValue_ATH10K_FW_FEATURE_WMI_10_2, 'ATH10K_FW_FEATURE_WMI_10_2');
  Same(FeatureMultipleInterfacePowerSave, AthValue_ATH10K_FW_FEATURE_MULTI_VIF_PS_SUPPORT,
    'ATH10K_FW_FEATURE_MULTI_VIF_PS_SUPPORT');
  Same(FeatureWowlan, AthValue_ATH10K_FW_FEATURE_WOWLAN_SUPPORT, 'ATH10K_FW_FEATURE_WOWLAN_SUPPORT');
  Same(FeatureIgnoreOtpResult, AthValue_ATH10K_FW_FEATURE_IGNORE_OTP_RESULT, 'ATH10K_FW_FEATURE_IGNORE_OTP_RESULT');
  Same(FeatureNoNativeWifiFourAddressPadding, AthValue_ATH10K_FW_FEATURE_NO_NWIFI_DECAP_4ADDR_PADDING,
    'ATH10K_FW_FEATURE_NO_NWIFI_DECAP_4ADDR_PADDING');
  Same(FeatureSkipClockInit, AthValue_ATH10K_FW_FEATURE_SUPPORTS_SKIP_CLOCK_INIT,
    'ATH10K_FW_FEATURE_SUPPORTS_SKIP_CLOCK_INIT');
  Same(FeatureRawMode, AthValue_ATH10K_FW_FEATURE_RAW_MODE_SUPPORT, 'ATH10K_FW_FEATURE_RAW_MODE_SUPPORT');
  Same(FeatureAdaptiveCca, AthValue_ATH10K_FW_FEATURE_SUPPORTS_ADAPTIVE_CCA, 'ATH10K_FW_FEATURE_SUPPORTS_ADAPTIVE_CCA');
  Same(FeatureManagementFrameProtection, AthValue_ATH10K_FW_FEATURE_MFP_SUPPORT, 'ATH10K_FW_FEATURE_MFP_SUPPORT');
  Same(FeaturePeerFlowControl, AthValue_ATH10K_FW_FEATURE_PEER_FLOW_CONTROL, 'ATH10K_FW_FEATURE_PEER_FLOW_CONTROL');
  Same(FeatureBtCoexistenceParameter, AthValue_ATH10K_FW_FEATURE_BTCOEX_PARAM, 'ATH10K_FW_FEATURE_BTCOEX_PARAM');
  Same(FeatureSkipNullFunctionWorkaround, AthValue_ATH10K_FW_FEATURE_SKIP_NULL_FUNC_WAR,
    'ATH10K_FW_FEATURE_SKIP_NULL_FUNC_WAR');
  Same(FeatureAllowsMeshBroadcast, AthValue_ATH10K_FW_FEATURE_ALLOWS_MESH_BCAST, 'ATH10K_FW_FEATURE_ALLOWS_MESH_BCAST');
  Same(FeatureNoPowerSave, AthValue_ATH10K_FW_FEATURE_NO_PS, 'ATH10K_FW_FEATURE_NO_PS');
  Same(FeatureManagementTransmitByReference, AthValue_ATH10K_FW_FEATURE_MGMT_TX_BY_REF,
    'ATH10K_FW_FEATURE_MGMT_TX_BY_REF');
  Same(FeatureNonBmi, AthValue_ATH10K_FW_FEATURE_NON_BMI, 'ATH10K_FW_FEATURE_NON_BMI');
  Same(FeatureSingleChannelInfo, AthValue_ATH10K_FW_FEATURE_SINGLE_CHAN_INFO_PER_CHANNEL,
    'ATH10K_FW_FEATURE_SINGLE_CHAN_INFO_PER_CHANNEL');
  Same(FeaturePeerFixedRate, AthValue_ATH10K_FW_FEATURE_PEER_FIXED_RATE, 'ATH10K_FW_FEATURE_PEER_FIXED_RATE');
  Same(FeatureIramRecovery, AthValue_ATH10K_FW_FEATURE_IRAM_RECOVERY, 'ATH10K_FW_FEATURE_IRAM_RECOVERY');
  Same(FeatureCount, AthValue_ATH10K_FW_FEATURE_COUNT, 'ATH10K_FW_FEATURE_COUNT');
  Same(WmiOpVersionUnset, AthValue_ATH10K_FW_WMI_OP_VERSION_UNSET, 'ATH10K_FW_WMI_OP_VERSION_UNSET');
  Same(WmiOpVersionMain, AthValue_ATH10K_FW_WMI_OP_VERSION_MAIN, 'ATH10K_FW_WMI_OP_VERSION_MAIN');
  Same(WmiOpVersion101, AthValue_ATH10K_FW_WMI_OP_VERSION_10_1, 'ATH10K_FW_WMI_OP_VERSION_10_1');
  Same(WmiOpVersion102, AthValue_ATH10K_FW_WMI_OP_VERSION_10_2, 'ATH10K_FW_WMI_OP_VERSION_10_2');
  Same(WmiOpVersionTlv, AthValue_ATH10K_FW_WMI_OP_VERSION_TLV, 'ATH10K_FW_WMI_OP_VERSION_TLV');
  Same(WmiOpVersion1024, AthValue_ATH10K_FW_WMI_OP_VERSION_10_2_4, 'ATH10K_FW_WMI_OP_VERSION_10_2_4');
  Same(WmiOpVersion104, AthValue_ATH10K_FW_WMI_OP_VERSION_10_4, 'ATH10K_FW_WMI_OP_VERSION_10_4');
  Same(HttOpVersionUnset, AthValue_ATH10K_FW_HTT_OP_VERSION_UNSET, 'ATH10K_FW_HTT_OP_VERSION_UNSET');
  Same(HttOpVersionMain, AthValue_ATH10K_FW_HTT_OP_VERSION_MAIN, 'ATH10K_FW_HTT_OP_VERSION_MAIN');
  Same(HttOpVersion101, AthValue_ATH10K_FW_HTT_OP_VERSION_10_1, 'ATH10K_FW_HTT_OP_VERSION_10_1');
  Same(HttOpVersionTlv, AthValue_ATH10K_FW_HTT_OP_VERSION_TLV, 'ATH10K_FW_HTT_OP_VERSION_TLV');
  Same(HttOpVersion104, AthValue_ATH10K_FW_HTT_OP_VERSION_10_4, 'ATH10K_FW_HTT_OP_VERSION_10_4');
  Same(FirmwareApiNewest, AthValue_ATH10K_FW_API_MAX, 'ATH10K_FW_API_MAX');
  Same(FirmwareApiOldest, AthValue_ATH10K_FW_API_MIN, 'ATH10K_FW_API_MIN');
  Same(BoardVariantCapacity, AthValue_ATH10K_SMBIOS_BDF_EXT_STR_LENGTH, 'ATH10K_SMBIOS_BDF_EXT_STR_LENGTH');
  Same(AthSize_ath10k_fw_ie, 8, 'sizeof(struct ath10k_fw_ie): le32 id, le32 len');
  Same(AthAt_ath10k_fw_ie_id, 0, 'ath10k_fw_ie.id');
  Same(AthAt_ath10k_fw_ie_len, 4, 'ath10k_fw_ie.len');
end;

procedure TestReceiveDescriptors;
begin
  Same(ReceiveBufferBytes, AthValue_HTT_RX_BUF_SIZE, 'HTT_RX_BUF_SIZE');
  Same(ReceiveDescriptorBytes, AthSize_htt_rx_desc_v1, 'sizeof(struct htt_rx_desc_v1)');
  Same(ReceiveHeaderStatusBytes, AthValue_RX_HTT_HDR_STATUS_LEN, 'RX_HTT_HDR_STATUS_LEN');
  Same(AttentionOffset, AthAt_htt_rx_desc_v1_attention, 'htt_rx_desc_v1.attention');
  Same(FragmentInfoOffset, AthAt_htt_rx_desc_v1_frag_info, 'htt_rx_desc_v1.frag_info');
  Same(MpduStartOffset, AthAt_htt_rx_desc_v1_mpdu_start, 'htt_rx_desc_v1.mpdu_start');
  Same(MsduStartOffset, AthAt_htt_rx_desc_v1_msdu_start, 'htt_rx_desc_v1.msdu_start');
  Same(MsduEndOffset, AthAt_htt_rx_desc_v1_msdu_end, 'htt_rx_desc_v1.msdu_end');
  Same(MpduEndOffset, AthAt_htt_rx_desc_v1_mpdu_end, 'htt_rx_desc_v1.mpdu_end');
  Same(PpduStartOffset, AthAt_htt_rx_desc_v1_ppdu_start, 'htt_rx_desc_v1.ppdu_start');
  Same(PpduEndOffset, AthAt_htt_rx_desc_v1_ppdu_end, 'htt_rx_desc_v1.ppdu_end');
  Same(HeaderStatusOffset, AthAt_htt_rx_desc_v1_rx_hdr_status, 'htt_rx_desc_v1.rx_hdr_status');
  Same(PayloadOffset, AthAt_htt_rx_desc_v1_msdu_payload, 'htt_rx_desc_v1.msdu_payload');
  Same(FragmentRing2MoreCountOffset, AthAt_rx_frag_info_v1_common + AthAt_rx_frag_info_common_ring2_more_count,
    'rx_frag_info_v1.common.ring2_more_count');
  Same(MsduEndInfo0Offset, AthAt_rx_msdu_end_v1_common + AthAt_rx_msdu_end_common_info0, 'rx_msdu_end_common.info0');
  Same(MsduStartInfo1Offset, AthAt_rx_msdu_start_v1_common + AthAt_rx_msdu_start_common_info1,
    'rx_msdu_start_common.info1');
  Same(PpduStartCombinedRssiOffset, AthAt_rx_ppdu_start_rssi_comb, 'rx_ppdu_start.rssi_comb');
  Same(AthAt_rx_attention_flags, 0, 'rx_attention.flags');
  Same(AthAt_rx_mpdu_start_info0, 0, 'rx_mpdu_start.info0');
  Same(AthAt_rx_msdu_start_v1_common + AthAt_rx_msdu_start_common_info0, 0, 'rx_msdu_start_common.info0');
  Same(MsduStartLengthMask, AthValue_RX_MSDU_START_INFO0_MSDU_LENGTH_MASK, 'RX_MSDU_START_INFO0_MSDU_LENGTH_MASK');
  Same(MsduStartDecapFormatMask, AthValue_RX_MSDU_START_INFO1_DECAP_FORMAT_MASK,
    'RX_MSDU_START_INFO1_DECAP_FORMAT_MASK');
  Same(MsduStartDecapFormatShift, AthValue_RX_MSDU_START_INFO1_DECAP_FORMAT_LSB,
      'RX_MSDU_START_INFO1_DECAP_FORMAT_LSB');
  Same(MpduStartEncryptTypeShift, AthValue_RX_MPDU_START_INFO0_ENCRYPT_TYPE_LSB,
      'RX_MPDU_START_INFO0_ENCRYPT_TYPE_LSB');
  Same($FFFFFFFF shl MpduStartEncryptTypeShift and $FFFFFFFF, AthValue_RX_MPDU_START_INFO0_ENCRYPT_TYPE_MASK and
    $FFFFFFFF, 'RX_MPDU_START_INFO0_ENCRYPT_TYPE_MASK (the top bits)');
  Same(AttentionFirstMpdu, AthValue_RX_ATTENTION_FLAGS_FIRST_MPDU, 'RX_ATTENTION_FLAGS_FIRST_MPDU');
  Same(AttentionLastMpdu, AthValue_RX_ATTENTION_FLAGS_LAST_MPDU, 'RX_ATTENTION_FLAGS_LAST_MPDU');
  Same(AttentionMulticastBroadcast, AthValue_RX_ATTENTION_FLAGS_MCAST_BCAST, 'RX_ATTENTION_FLAGS_MCAST_BCAST');
  Same(AttentionPeerIndexInvalid, AthValue_RX_ATTENTION_FLAGS_PEER_IDX_INVALID, 'RX_ATTENTION_FLAGS_PEER_IDX_INVALID');
  Same(AttentionManagementType, AthValue_RX_ATTENTION_FLAGS_MGMT_TYPE, 'RX_ATTENTION_FLAGS_MGMT_TYPE');
  Same(AttentionControlType, AthValue_RX_ATTENTION_FLAGS_CTRL_TYPE, 'RX_ATTENTION_FLAGS_CTRL_TYPE');
  Same(AttentionMpduLengthError, AthValue_RX_ATTENTION_FLAGS_MPDU_LENGTH_ERR, 'RX_ATTENTION_FLAGS_MPDU_LENGTH_ERR');
  Same(AttentionMsduLengthError, AthValue_RX_ATTENTION_FLAGS_MSDU_LENGTH_ERR, 'RX_ATTENTION_FLAGS_MSDU_LENGTH_ERR');
  Same(AttentionTkipMicError, AthValue_RX_ATTENTION_FLAGS_TKIP_MIC_ERR, 'RX_ATTENTION_FLAGS_TKIP_MIC_ERR');
  Same(AttentionDecryptError, AthValue_RX_ATTENTION_FLAGS_DECRYPT_ERR, 'RX_ATTENTION_FLAGS_DECRYPT_ERR');
  Same(AttentionFcsError, AthValue_RX_ATTENTION_FLAGS_FCS_ERR, 'RX_ATTENTION_FLAGS_FCS_ERR');
  Same(AttentionMsduDone, AthValue_RX_ATTENTION_FLAGS_MSDU_DONE and $FFFFFFFF, 'RX_ATTENTION_FLAGS_MSDU_DONE');
  Same(MsduEndFirstMsdu, AthValue_RX_MSDU_END_INFO0_FIRST_MSDU, 'RX_MSDU_END_INFO0_FIRST_MSDU');
  Same(MsduEndLastMsdu, AthValue_RX_MSDU_END_INFO0_LAST_MSDU, 'RX_MSDU_END_INFO0_LAST_MSDU');
  Same(DecapRaw, AthValue_RX_MSDU_DECAP_RAW, 'RX_MSDU_DECAP_RAW');
  Same(DecapNativeWifi, AthValue_RX_MSDU_DECAP_NATIVE_WIFI, 'RX_MSDU_DECAP_NATIVE_WIFI');
  Same(DecapEthernet, AthValue_RX_MSDU_DECAP_ETHERNET2_DIX, 'RX_MSDU_DECAP_ETHERNET2_DIX');
  Same(DecapSnapLlc, AthValue_RX_MSDU_DECAP_8023_SNAP_LLC, 'RX_MSDU_DECAP_8023_SNAP_LLC');
  Same(EncryptWep40, AthValue_HTT_RX_MPDU_ENCRYPT_WEP40, 'HTT_RX_MPDU_ENCRYPT_WEP40');
  Same(EncryptWep104, AthValue_HTT_RX_MPDU_ENCRYPT_WEP104, 'HTT_RX_MPDU_ENCRYPT_WEP104');
  Same(EncryptTkipWithoutMic, AthValue_HTT_RX_MPDU_ENCRYPT_TKIP_WITHOUT_MIC, 'HTT_RX_MPDU_ENCRYPT_TKIP_WITHOUT_MIC');
  Same(EncryptWep128, AthValue_HTT_RX_MPDU_ENCRYPT_WEP128, 'HTT_RX_MPDU_ENCRYPT_WEP128');
  Same(EncryptTkip, AthValue_HTT_RX_MPDU_ENCRYPT_TKIP_WPA, 'HTT_RX_MPDU_ENCRYPT_TKIP_WPA');
  Same(EncryptWapi, AthValue_HTT_RX_MPDU_ENCRYPT_WAPI, 'HTT_RX_MPDU_ENCRYPT_WAPI');
  Same(EncryptCcmp, AthValue_HTT_RX_MPDU_ENCRYPT_AES_CCM_WPA2, 'HTT_RX_MPDU_ENCRYPT_AES_CCM_WPA2');
  Same(EncryptNone, AthValue_HTT_RX_MPDU_ENCRYPT_NONE, 'HTT_RX_MPDU_ENCRYPT_NONE');
  Same(EncryptCcmp256, AthValue_HTT_RX_MPDU_ENCRYPT_AES_CCM256_WPA2, 'HTT_RX_MPDU_ENCRYPT_AES_CCM256_WPA2');
  Same(EncryptGcmp, AthValue_HTT_RX_MPDU_ENCRYPT_AES_GCMP_WPA2, 'HTT_RX_MPDU_ENCRYPT_AES_GCMP_WPA2');
  Same(EncryptGcmp256, AthValue_HTT_RX_MPDU_ENCRYPT_AES_GCMP256_WPA2, 'HTT_RX_MPDU_ENCRYPT_AES_GCMP256_WPA2');
  Same(DecapAlignBytes, AthTable_ath10k_hw_params_list_12_decap_align_bytes, 'qca9377 hw1.1 decap_align_bytes');
  Same(DefaultNoiseFloor, AthValue_ATH10K_DEFAULT_NOISE_FLOOR, 'ATH10K_DEFAULT_NOISE_FLOOR');
end;

procedure TestHtt;
var
  Buffer: array[0..127] of Byte;
  Ring: Integer;
  Description: TTransmitDescription;
  Command: Integer;
begin
  Same(HttVersionRequest, AthValue_HTT_H2T_MSG_TYPE_VERSION_REQ, 'HTT_H2T_MSG_TYPE_VERSION_REQ');
  Same(HttTransmitFrame, AthValue_HTT_H2T_MSG_TYPE_TX_FRM, 'HTT_H2T_MSG_TYPE_TX_FRM');
  Same(HttReceiveRingConfiguration, AthValue_HTT_H2T_MSG_TYPE_RX_RING_CFG, 'HTT_H2T_MSG_TYPE_RX_RING_CFG');
  Same(HttAggregationConfiguration, AthValue_HTT_H2T_MSG_TYPE_AGGR_CFG, 'HTT_H2T_MSG_TYPE_AGGR_CFG');
  Same(HttManagementTransmit, AthValue_HTT_H2T_MSG_TYPE_MGMT_TX, 'HTT_H2T_MSG_TYPE_MGMT_TX');
  { htt_tlv_t2h_msg_types: the QCA6174 family's firmware is HTT TLV. }
  Same(HttVersionConfirm, AthValue_HTT_TLV_T2H_MSG_TYPE_VERSION_CONF, 'HTT_TLV_T2H_MSG_TYPE_VERSION_CONF');
  Same(HttReceiveIndication, AthValue_HTT_TLV_T2H_MSG_TYPE_RX_IND, 'HTT_TLV_T2H_MSG_TYPE_RX_IND');
  Same(HttReceiveFlush, AthValue_HTT_TLV_T2H_MSG_TYPE_RX_FLUSH, 'HTT_TLV_T2H_MSG_TYPE_RX_FLUSH');
  Same(HttPeerMap, AthValue_HTT_TLV_T2H_MSG_TYPE_PEER_MAP, 'HTT_TLV_T2H_MSG_TYPE_PEER_MAP');
  Same(HttPeerUnmap, AthValue_HTT_TLV_T2H_MSG_TYPE_PEER_UNMAP, 'HTT_TLV_T2H_MSG_TYPE_PEER_UNMAP');
  Same(HttReceiveAddBa, AthValue_HTT_TLV_T2H_MSG_TYPE_RX_ADDBA, 'HTT_TLV_T2H_MSG_TYPE_RX_ADDBA');
  Same(HttReceiveDelBa, AthValue_HTT_TLV_T2H_MSG_TYPE_RX_DELBA, 'HTT_TLV_T2H_MSG_TYPE_RX_DELBA');
  Same(HttTransmitCompletion, AthValue_HTT_TLV_T2H_MSG_TYPE_TX_COMPL_IND, 'HTT_TLV_T2H_MSG_TYPE_TX_COMPL_IND');
  Same(HttPacketLog, AthValue_HTT_TLV_T2H_MSG_TYPE_PKTLOG, 'HTT_TLV_T2H_MSG_TYPE_PKTLOG');
  Same(HttStatisticsConfirm, AthValue_HTT_TLV_T2H_MSG_TYPE_STATS_CONF, 'HTT_TLV_T2H_MSG_TYPE_STATS_CONF');
  Same(HttReceiveFragment, AthValue_HTT_TLV_T2H_MSG_TYPE_RX_FRAG_IND, 'HTT_TLV_T2H_MSG_TYPE_RX_FRAG_IND');
  Same(HttSecurityIndication, AthValue_HTT_TLV_T2H_MSG_TYPE_SEC_IND, 'HTT_TLV_T2H_MSG_TYPE_SEC_IND');
  Same(HttTransmitInspect, AthValue_HTT_TLV_T2H_MSG_TYPE_TX_INSPECT_IND, 'HTT_TLV_T2H_MSG_TYPE_TX_INSPECT_IND');
  Same(HttManagementTransmitCompletion, AthValue_HTT_TLV_T2H_MSG_TYPE_MGMT_TX_COMPL_IND,
    'HTT_TLV_T2H_MSG_TYPE_MGMT_TX_COMPL_IND');
  Same(HttTransmitCreditUpdate, AthValue_HTT_TLV_T2H_MSG_TYPE_TX_CREDIT_UPDATE_IND,
    'HTT_TLV_T2H_MSG_TYPE_TX_CREDIT_UPDATE_IND');
  Same(HttReceivePacketNumber, AthValue_HTT_TLV_T2H_MSG_TYPE_RX_PN_IND, 'HTT_TLV_T2H_MSG_TYPE_RX_PN_IND');
  Same(HttReceiveOffloadDeliver, AthValue_HTT_TLV_T2H_MSG_TYPE_RX_OFFLOAD_DELIVER_IND,
    'HTT_TLV_T2H_MSG_TYPE_RX_OFFLOAD_DELIVER_IND');
  Same(HttReceiveInOrder, AthValue_HTT_TLV_T2H_MSG_TYPE_RX_IN_ORD_PADDR_IND,
      'HTT_TLV_T2H_MSG_TYPE_RX_IN_ORD_PADDR_IND');
  Same(HttChannelChange, AthValue_HTT_TLV_T2H_MSG_TYPE_CHAN_CHANGE, 'HTT_TLV_T2H_MSG_TYPE_CHAN_CHANGE');
  Same(HttTest, AthValue_HTT_TLV_T2H_MSG_TYPE_TEST, 'HTT_TLV_T2H_MSG_TYPE_TEST');
  Same(TransmitModeRaw, AthValue_ATH10K_HW_TXRX_RAW, 'ATH10K_HW_TXRX_RAW');
  Same(TransmitModeNativeWifi, AthValue_ATH10K_HW_TXRX_NATIVE_WIFI, 'ATH10K_HW_TXRX_NATIVE_WIFI');
  Same(TransmitModeEthernet, AthValue_ATH10K_HW_TXRX_ETHERNET, 'ATH10K_HW_TXRX_ETHERNET');
  Same(TransmitModeManagement, AthValue_ATH10K_HW_TXRX_MGMT, 'ATH10K_HW_TXRX_MGMT');
  Same(TransmitFlags0MacHeaderPresent, AthValue_HTT_DATA_TX_DESC_FLAGS0_MAC_HDR_PRESENT,
    'HTT_DATA_TX_DESC_FLAGS0_MAC_HDR_PRESENT');
  Same(TransmitFlags0NoEncrypt, AthValue_HTT_DATA_TX_DESC_FLAGS0_NO_ENCRYPT, 'HTT_DATA_TX_DESC_FLAGS0_NO_ENCRYPT');
  Same(TransmitFlags0PacketTypeShift, AthValue_HTT_DATA_TX_DESC_FLAGS0_PKT_TYPE_LSB,
    'HTT_DATA_TX_DESC_FLAGS0_PKT_TYPE_LSB');
  Same(TransmitFlags1VdevMask, AthValue_HTT_DATA_TX_DESC_FLAGS1_VDEV_ID_MASK, 'HTT_DATA_TX_DESC_FLAGS1_VDEV_ID_MASK');
  Same(TransmitFlags1TidShift, AthValue_HTT_DATA_TX_DESC_FLAGS1_EXT_TID_LSB, 'HTT_DATA_TX_DESC_FLAGS1_EXT_TID_LSB');
  Same(TransmitFlags1TidMask, AthValue_HTT_DATA_TX_DESC_FLAGS1_EXT_TID_MASK, 'HTT_DATA_TX_DESC_FLAGS1_EXT_TID_MASK');
  Same(TransmitFlags1Postponed, AthValue_HTT_DATA_TX_DESC_FLAGS1_POSTPONED, 'HTT_DATA_TX_DESC_FLAGS1_POSTPONED');
  Same(TidNonQosMulticast, AthValue_HTT_DATA_TX_EXT_TID_NON_QOS_MCAST_BCAST, 'HTT_DATA_TX_EXT_TID_NON_QOS_MCAST_BCAST');
  Same(TidManagement, AthValue_HTT_DATA_TX_EXT_TID_MGMT, 'HTT_DATA_TX_EXT_TID_MGMT');
  Same(HttInvalidPeer, AthValue_HTT_INVALID_PEERID, 'HTT_INVALID_PEERID');
  Same(HttTransmitBufferBytes, AthSize_ath10k_htt_txbuf_32, 'sizeof(struct ath10k_htt_txbuf_32)');
  Same(HttTransmitHeaderOffset, AthAt_ath10k_htt_txbuf_32_htc_hdr, 'ath10k_htt_txbuf_32.htc_hdr');
  Same(HttTransmitHeaderBytes, AthAt_ath10k_htt_txbuf_32_cmd_hdr, 'ath10k_htt_txbuf_32.cmd_hdr');
  Same(HttPrefetchBytes, 36 + 4 + 8 + 2, 'htt->prefetch_len (htt.c)');
  Same(HttReceiveRingFlags, AthValue_HTT_RX_RING_FLAGS_MAC80211_HDR or AthValue_HTT_RX_RING_FLAGS_MSDU_PAYLOAD or
    AthValue_HTT_RX_RING_FLAGS_PPDU_START or AthValue_HTT_RX_RING_FLAGS_PPDU_END or
    AthValue_HTT_RX_RING_FLAGS_MPDU_START or AthValue_HTT_RX_RING_FLAGS_MPDU_END or
    AthValue_HTT_RX_RING_FLAGS_MSDU_START or AthValue_HTT_RX_RING_FLAGS_MSDU_END or
    AthValue_HTT_RX_RING_FLAGS_RX_ATTENTION or AthValue_HTT_RX_RING_FLAGS_FRAG_INFO or
    AthValue_HTT_RX_RING_FLAGS_UNICAST_RX or AthValue_HTT_RX_RING_FLAGS_MULTICAST_RX or
    AthValue_HTT_RX_RING_FLAGS_CTRL_RX or AthValue_HTT_RX_RING_FLAGS_MGMT_RX or AthValue_HTT_RX_RING_FLAGS_NULL_RX or
    AthValue_HTT_RX_RING_FLAGS_PHY_DATA_RX, 'the rx ring flags of ath10k_htt_send_rx_ring_cfg_32');
  Same(HttReceiveBufferBytes, AthValue_HTT_RX_BUF_SIZE, 'HTT_RX_BUF_SIZE');
  Same(HttRingConfigurationBytes, AthSize_htt_cmd_hdr
      + AthAt_htt_rx_ring_setup_32_rings - AthAt_htt_rx_ring_setup_32_hdr +
    AthSize_htt_rx_ring_setup_ring32, 'the RX_RING_CFG length');
  Same(HttVersionRequestBytes, AthSize_htt_cmd_hdr + AthSize_htt_ver_req, 'the VERSION_REQ length');
  Same(HttAggregationBytes, AthSize_htt_cmd_hdr + AthSize_htt_aggr_conf, 'the AGGR_CFG length');
  Same(HttManagementHeaderBytes, AthValue_HTT_MGMT_FRM_HDR_DOWNLOAD_LEN, 'HTT_MGMT_FRM_HDR_DOWNLOAD_LEN');
  Same(HttManagementTransmitBytes, AthSize_htt_cmd_hdr + AthSize_htt_mgmt_tx_desc, 'the MGMT_TX length');
  Same(HttMaximumAmpdu, AthValue_ATH10K_HTT_MAX_NUM_AMPDU_DEFAULT, 'ATH10K_HTT_MAX_NUM_AMPDU_DEFAULT');
  Same(HttMaximumAmsdu, AthValue_ATH10K_HTT_MAX_NUM_AMSDU_DEFAULT, 'ATH10K_HTT_MAX_NUM_AMSDU_DEFAULT');
  Same(HttTransmitOk, AthValue_HTT_DATA_TX_STATUS_OK, 'HTT_DATA_TX_STATUS_OK');
  Same(HttTransmitDiscard, AthValue_HTT_DATA_TX_STATUS_DISCARD, 'HTT_DATA_TX_STATUS_DISCARD');
  Same(HttTransmitNoAck, AthValue_HTT_DATA_TX_STATUS_NO_ACK, 'HTT_DATA_TX_STATUS_NO_ACK');
  Same(HttTransmitPostpone, AthValue_HTT_DATA_TX_STATUS_POSTPONE, 'HTT_DATA_TX_STATUS_POSTPONE');
  Same(HttManagementOk, AthValue_HTT_MGMT_TX_STATUS_OK, 'HTT_MGMT_TX_STATUS_OK');
  Same(HttManagementRetry, AthValue_HTT_MGMT_TX_STATUS_RETRY, 'HTT_MGMT_TX_STATUS_RETRY');
  Same(HttManagementDrop, AthValue_HTT_MGMT_TX_STATUS_DROP, 'HTT_MGMT_TX_STATUS_DROP');
  Same(HttInOrderOffload, AthValue_HTT_RX_IN_ORD_IND_INFO_OFFLOAD_MASK, 'HTT_RX_IN_ORD_IND_INFO_OFFLOAD_MASK');
  Same(HttInOrderFragment, AthValue_HTT_RX_IN_ORD_IND_INFO_FRAG_MASK, 'HTT_RX_IN_ORD_IND_INFO_FRAG_MASK');
  Same(HttInOrderDescriptorBytes, AthSize_htt_rx_in_ord_msdu_desc, 'sizeof(struct htt_rx_in_ord_msdu_desc)');
  Same(HttInOrderHeaderBytes, AthAt_htt_resp_rx_in_ord_ind_msdu_descs32, 'htt_resp.rx_in_ord_ind.msdu_descs32');

  { RX_RING_CFG, field by field. }
  BuildReceiveRingConfiguration(@Buffer[0], $11223344, $55667788, $99, $AB);
  Same(Buffer[AthAt_htt_cmd_hdr_msg_type], AthValue_HTT_H2T_MSG_TYPE_RX_RING_CFG, 'RX_RING_CFG msg_type');
  Same(Buffer[AthAt_htt_cmd_rx_setup_32_hdr_num_rings], 1, 'rx_setup_32.hdr.num_rings');
  Ring := AthAt_htt_cmd_rx_setup_32_rings;
  Same(Le32At(@Buffer[0], Ring + AthAt_htt_rx_ring_setup_ring32_fw_idx_shadow_reg_paddr), $11223344,
    'ring32.fw_idx_shadow_reg_paddr');
  Same(Le32At(@Buffer[0], Ring + AthAt_htt_rx_ring_setup_ring32_rx_ring_base_paddr), $55667788,
    'ring32.rx_ring_base_paddr');
  Same(Le16At(@Buffer[0], Ring + AthAt_htt_rx_ring_setup_ring32_rx_ring_len), $99, 'ring32.rx_ring_len');
  Same(Le16At(@Buffer[0], Ring + AthAt_htt_rx_ring_setup_ring32_rx_ring_bufsize), AthValue_HTT_RX_BUF_SIZE,
    'ring32.rx_ring_bufsize');
  Same(Le16At(@Buffer[0], Ring + AthAt_htt_rx_ring_setup_ring32_flags), HttReceiveRingFlags, 'ring32.flags');
  Same(Le16At(@Buffer[0], Ring + AthAt_htt_rx_ring_setup_ring32_fw_idx_init_val), $AB, 'ring32.fw_idx_init_val');
  Ring := Ring + AthAt_htt_rx_ring_setup_ring32_offsets;
  { ath10k_htt_rx_desc_get_offsets with qca988x_rx_desc_ops: the parts of
    htt_rx_desc_v1 in 4-byte words. }
  Same(Le16At(@Buffer[0], Ring + AthAt_htt_rx_ring_rx_desc_offsets_mac80211_hdr_offset),
    AthAt_htt_rx_desc_v1_rx_hdr_status div 4, 'offsets.mac80211_hdr_offset');
  Same(Le16At(@Buffer[0], Ring + AthAt_htt_rx_ring_rx_desc_offsets_msdu_payload_offset),
    AthAt_htt_rx_desc_v1_msdu_payload div 4, 'offsets.msdu_payload_offset');
  Same(Le16At(@Buffer[0], Ring + AthAt_htt_rx_ring_rx_desc_offsets_ppdu_start_offset),
    AthAt_htt_rx_desc_v1_ppdu_start div 4, 'offsets.ppdu_start_offset');
  Same(Le16At(@Buffer[0], Ring + AthAt_htt_rx_ring_rx_desc_offsets_ppdu_end_offset),
    AthAt_htt_rx_desc_v1_ppdu_end div 4, 'offsets.ppdu_end_offset');
  Same(Le16At(@Buffer[0], Ring + AthAt_htt_rx_ring_rx_desc_offsets_mpdu_start_offset),
    AthAt_htt_rx_desc_v1_mpdu_start div 4, 'offsets.mpdu_start_offset');
  Same(Le16At(@Buffer[0], Ring + AthAt_htt_rx_ring_rx_desc_offsets_mpdu_end_offset),
    AthAt_htt_rx_desc_v1_mpdu_end div 4, 'offsets.mpdu_end_offset');
  Same(Le16At(@Buffer[0], Ring + AthAt_htt_rx_ring_rx_desc_offsets_msdu_start_offset),
    AthAt_htt_rx_desc_v1_msdu_start div 4, 'offsets.msdu_start_offset');
  Same(Le16At(@Buffer[0], Ring + AthAt_htt_rx_ring_rx_desc_offsets_msdu_end_offset),
    AthAt_htt_rx_desc_v1_msdu_end div 4, 'offsets.msdu_end_offset');
  Same(Le16At(@Buffer[0], Ring + AthAt_htt_rx_ring_rx_desc_offsets_rx_attention_offset),
    AthAt_htt_rx_desc_v1_attention div 4, 'offsets.rx_attention_offset');
  Same(Le16At(@Buffer[0], Ring + AthAt_htt_rx_ring_rx_desc_offsets_frag_info_offset),
    AthAt_htt_rx_desc_v1_frag_info div 4, 'offsets.frag_info_offset');

  BuildVersionRequest(@Buffer[0]);
  Same(Buffer[AthAt_htt_cmd_hdr_msg_type], AthValue_HTT_H2T_MSG_TYPE_VERSION_REQ, 'VERSION_REQ msg_type');
  BuildAggregationConfiguration(@Buffer[0], 64, 3);
  Same(Buffer[AthAt_htt_cmd_aggr_conf_max_num_ampdu_subframes], 64, 'aggr_conf.max_num_ampdu_subframes');
  Same(Buffer[AthAt_htt_cmd_aggr_conf_max_num_amsdu_subframes], 3, 'aggr_conf.max_num_amsdu_subframes');

  FillChar(Buffer, SizeOf(Buffer), $EE);
  BuildManagementTransmit(@Buffer[0], $10203040, $55, $66, $77, @Buffer[100]);
  Same(Buffer[AthAt_htt_cmd_hdr_msg_type], AthValue_HTT_H2T_MSG_TYPE_MGMT_TX, 'MGMT_TX msg_type');
  Same(Le32At(@Buffer[0], AthAt_htt_cmd_mgmt_tx_msdu_paddr), $10203040, 'mgmt_tx.msdu_paddr');
  Same(Le32At(@Buffer[0], AthAt_htt_cmd_mgmt_tx_desc_id), $55, 'mgmt_tx.desc_id');
  Same(Le32At(@Buffer[0], AthAt_htt_cmd_mgmt_tx_len), $66, 'mgmt_tx.len');
  Same(Le32At(@Buffer[0], AthAt_htt_cmd_mgmt_tx_vdev_id), $77, 'mgmt_tx.vdev_id');
  Same(Buffer[AthAt_htt_cmd_mgmt_tx_hdr], $EE, 'mgmt_tx.hdr (the frame''s first bytes)');

  { TX_FRM in ath10k_htt_txbuf_32. }
  FillChar(Description, SizeOf(Description), 0);
  Description.Endpoint := 2;
  Description.Mode := TransmitModeNativeWifi;
  Description.NoEncrypt := True;
  Description.VdevId := 3;
  Description.Tid := 5;
  Description.FrameLength := $1234;
  Description.MsduId := $56;
  Description.FrameAddress := $0A0B0C0D;
  Description.BufferAddress := $01020304;
  Description.PrefetchLength := PrefetchLength($1234);
  BuildTransmitBuffer(@Buffer[0], Description);
  Same(Le32At(@Buffer[0], AthAt_ath10k_htt_txbuf_32_frags), $0A0B0C0D, 'txbuf_32.frags[0].paddr');
  Same(Le32At(@Buffer[0], AthAt_ath10k_htt_txbuf_32_frags + 4), $1234, 'txbuf_32.frags[0].len');
  Same(Le32At(@Buffer[0], AthAt_ath10k_htt_txbuf_32_frags + 8), 0, 'txbuf_32.frags[1] (the terminator)');
  Same(Buffer[AthAt_ath10k_htt_txbuf_32_htc_hdr + AthAt_ath10k_htc_hdr_eid], 2, 'txbuf_32.htc_hdr.eid');
  Same(Le16At(@Buffer[0], AthAt_ath10k_htt_txbuf_32_htc_hdr + AthAt_ath10k_htc_hdr_len), AthSize_htt_cmd_hdr +
    AthSize_htt_data_tx_desc + Description.PrefetchLength, 'txbuf_32.htc_hdr.len');
  Same(Buffer[AthAt_ath10k_htt_txbuf_32_cmd_hdr], AthValue_HTT_H2T_MSG_TYPE_TX_FRM, 'txbuf_32.cmd_hdr.msg_type');
  Command := AthAt_ath10k_htt_txbuf_32_cmd_tx;
  Same(Buffer[Command + AthAt_htt_data_tx_desc_flags0], AthValue_HTT_DATA_TX_DESC_FLAGS0_MAC_HDR_PRESENT or
    AthValue_HTT_DATA_TX_DESC_FLAGS0_NO_ENCRYPT or (AthValue_ATH10K_HW_TXRX_NATIVE_WIFI shl
    AthValue_HTT_DATA_TX_DESC_FLAGS0_PKT_TYPE_LSB), 'tx_frm.flags0');
  Same(Le16At(@Buffer[0], Command + AthAt_htt_data_tx_desc_flags1), 3 or (5 shl
    AthValue_HTT_DATA_TX_DESC_FLAGS1_EXT_TID_LSB) or AthValue_HTT_DATA_TX_DESC_FLAGS1_POSTPONED, 'tx_frm.flags1');
  Same(Le16At(@Buffer[0], Command + AthAt_htt_data_tx_desc_len), $1234, 'tx_frm.len');
  Same(Le16At(@Buffer[0], Command + AthAt_htt_data_tx_desc_id), $56, 'tx_frm.id');
  Same(Le32At(@Buffer[0], Command + AthAt_htt_data_tx_desc_frags_paddr), $01020304, 'tx_frm.frags_paddr');
  Same(Le32At(@Buffer[0], Command + AthAt_htt_data_tx_desc_frags_paddr + 4), AthValue_HTT_INVALID_PEERID,
    'tx_frm.peerid');
  Same(PrefetchLength($1234), (36 + 4 + 8 + 2 + 3) and not 3, 'prefetch_len = roundup(min(prefetch_len, len), 4)');
  Same(PrefetchLength(10), 12, 'prefetch_len of a short frame');
end;

procedure TestWmiConstants;
begin
  Same(WmiInitCommand, AthValue_WMI_TLV_INIT_CMDID, 'WMI_TLV_INIT_CMDID');
  Same(WmiStartScanCommand, AthValue_WMI_TLV_START_SCAN_CMDID, 'WMI_TLV_START_SCAN_CMDID');
  Same(WmiStopScanCommand, AthValue_WMI_TLV_STOP_SCAN_CMDID, 'WMI_TLV_STOP_SCAN_CMDID');
  Same(WmiScanChannelListCommand, AthValue_WMI_TLV_SCAN_CHAN_LIST_CMDID, 'WMI_TLV_SCAN_CHAN_LIST_CMDID');
  Same(WmiScanProbeRequestOuiCommand, AthValue_WMI_TLV_SCAN_PROB_REQ_OUI_CMDID, 'WMI_TLV_SCAN_PROB_REQ_OUI_CMDID');
  Same(WmiPdevSetRegulatoryDomainCommand, AthValue_WMI_TLV_PDEV_SET_REGDOMAIN_CMDID,
    'WMI_TLV_PDEV_SET_REGDOMAIN_CMDID');
  Same(WmiPdevSetParameterCommand, AthValue_WMI_TLV_PDEV_SET_PARAM_CMDID, 'WMI_TLV_PDEV_SET_PARAM_CMDID');
  Same(WmiVdevCreateCommand, AthValue_WMI_TLV_VDEV_CREATE_CMDID, 'WMI_TLV_VDEV_CREATE_CMDID');
  Same(WmiVdevDeleteCommand, AthValue_WMI_TLV_VDEV_DELETE_CMDID, 'WMI_TLV_VDEV_DELETE_CMDID');
  Same(WmiVdevStartCommand, AthValue_WMI_TLV_VDEV_START_REQUEST_CMDID, 'WMI_TLV_VDEV_START_REQUEST_CMDID');
  Same(WmiVdevUpCommand, AthValue_WMI_TLV_VDEV_UP_CMDID, 'WMI_TLV_VDEV_UP_CMDID');
  Same(WmiVdevStopCommand, AthValue_WMI_TLV_VDEV_STOP_CMDID, 'WMI_TLV_VDEV_STOP_CMDID');
  Same(WmiVdevDownCommand, AthValue_WMI_TLV_VDEV_DOWN_CMDID, 'WMI_TLV_VDEV_DOWN_CMDID');
  Same(WmiVdevSetParameterCommand, AthValue_WMI_TLV_VDEV_SET_PARAM_CMDID, 'WMI_TLV_VDEV_SET_PARAM_CMDID');
  Same(WmiVdevInstallKeyCommand, AthValue_WMI_TLV_VDEV_INSTALL_KEY_CMDID, 'WMI_TLV_VDEV_INSTALL_KEY_CMDID');
  Same(WmiVdevSetWmmCommand, AthValue_WMI_TLV_VDEV_SET_WMM_PARAMS_CMDID, 'WMI_TLV_VDEV_SET_WMM_PARAMS_CMDID');
  Same(WmiPeerCreateCommand, AthValue_WMI_TLV_PEER_CREATE_CMDID, 'WMI_TLV_PEER_CREATE_CMDID');
  Same(WmiPeerDeleteCommand, AthValue_WMI_TLV_PEER_DELETE_CMDID, 'WMI_TLV_PEER_DELETE_CMDID');
  Same(WmiPeerFlushTidsCommand, AthValue_WMI_TLV_PEER_FLUSH_TIDS_CMDID, 'WMI_TLV_PEER_FLUSH_TIDS_CMDID');
  Same(WmiPeerSetParameterCommand, AthValue_WMI_TLV_PEER_SET_PARAM_CMDID, 'WMI_TLV_PEER_SET_PARAM_CMDID');
  Same(WmiPeerAssociateCommand, AthValue_WMI_TLV_PEER_ASSOC_CMDID, 'WMI_TLV_PEER_ASSOC_CMDID');
  Same(WmiStaPowerSaveModeCommand, AthValue_WMI_TLV_STA_POWERSAVE_MODE_CMDID, 'WMI_TLV_STA_POWERSAVE_MODE_CMDID');
  Same(WmiStaPowerSaveParameterCommand, AthValue_WMI_TLV_STA_POWERSAVE_PARAM_CMDID,
    'WMI_TLV_STA_POWERSAVE_PARAM_CMDID');
  Same(WmiPdevSuspendCommand, AthValue_WMI_TLV_PDEV_SUSPEND_CMDID, 'WMI_TLV_PDEV_SUSPEND_CMDID');
  Same(WmiPdevResumeCommand, AthValue_WMI_TLV_PDEV_RESUME_CMDID, 'WMI_TLV_PDEV_RESUME_CMDID');
  Same(WmiStaUapsdAutoTriggerCommand, AthValue_WMI_TLV_STA_UAPSD_AUTO_TRIG_CMDID, 'WMI_TLV_STA_UAPSD_AUTO_TRIG_CMDID');
  Same(WmiStaKeepAliveCommand, AthValue_WMI_TLV_STA_KEEPALIVE_CMDID, 'WMI_TLV_STA_KEEPALIVE_CMDID');
  Same(WmiAdaptiveOcsCommand, AthValue_WMI_TLV_RESMGR_ADAPTIVE_OCS_CMDID, 'WMI_TLV_RESMGR_ADAPTIVE_OCS_CMDID');
  Same(WmiPdevSetQuietModeCommand, AthValue_WMI_TLV_PDEV_SET_QUIET_MODE_CMDID, 'WMI_TLV_PDEV_SET_QUIET_MODE_CMDID');
  Same(WmiEchoCommand, AthValue_WMI_TLV_ECHO_CMDID, 'WMI_TLV_ECHO_CMDID');
  Same(WmiServiceReadyEvent, AthValue_WMI_TLV_SERVICE_READY_EVENTID, 'WMI_TLV_SERVICE_READY_EVENTID');
  Same(WmiReadyEvent, AthValue_WMI_TLV_READY_EVENTID, 'WMI_TLV_READY_EVENTID');
  Same(WmiServiceAvailableEvent, AthValue_WMI_TLV_SERVICE_AVAILABLE_EVENTID, 'WMI_TLV_SERVICE_AVAILABLE_EVENTID');
  Same(WmiScanEvent, AthValue_WMI_TLV_SCAN_EVENTID, 'WMI_TLV_SCAN_EVENTID');
  Same(WmiPdevTpcConfigEvent, AthValue_WMI_TLV_PDEV_TPC_CONFIG_EVENTID, 'WMI_TLV_PDEV_TPC_CONFIG_EVENTID');
  Same(WmiChannelInfoEvent, AthValue_WMI_TLV_CHAN_INFO_EVENTID, 'WMI_TLV_CHAN_INFO_EVENTID');
  Same(WmiTransmitPauseEvent, AthValue_WMI_TLV_TX_PAUSE_EVENTID, 'WMI_TLV_TX_PAUSE_EVENTID');
  Same(WmiPdevTemperatureEvent, AthValue_WMI_TLV_PDEV_TEMPERATURE_EVENTID, 'WMI_TLV_PDEV_TEMPERATURE_EVENTID');
  Same(WmiVdevStartResponseEvent, AthValue_WMI_TLV_VDEV_START_RESP_EVENTID, 'WMI_TLV_VDEV_START_RESP_EVENTID');
  Same(WmiVdevStoppedEvent, AthValue_WMI_TLV_VDEV_STOPPED_EVENTID, 'WMI_TLV_VDEV_STOPPED_EVENTID');
  Same(WmiVdevInstallKeyCompleteEvent, AthValue_WMI_TLV_VDEV_INSTALL_KEY_COMPLETE_EVENTID,
    'WMI_TLV_VDEV_INSTALL_KEY_COMPLETE_EVENTID');
  Same(WmiVdevDeleteResponseEvent, AthValue_WMI_TLV_VDEV_DELETE_RESP_EVENTID, 'WMI_TLV_VDEV_DELETE_RESP_EVENTID');
  Same(WmiPeerStaKickoutEvent, AthValue_WMI_TLV_PEER_STA_KICKOUT_EVENTID, 'WMI_TLV_PEER_STA_KICKOUT_EVENTID');
  Same(WmiPeerDeleteResponseEvent, AthValue_WMI_TLV_PEER_DELETE_RESP_EVENTID, 'WMI_TLV_PEER_DELETE_RESP_EVENTID');
  Same(WmiManagementReceiveEvent, AthValue_WMI_TLV_MGMT_RX_EVENTID, 'WMI_TLV_MGMT_RX_EVENTID');
  Same(WmiOffloadBeaconStatusEvent, AthValue_WMI_TLV_OFFLOAD_BCN_TX_STATUS_EVENTID,
    'WMI_TLV_OFFLOAD_BCN_TX_STATUS_EVENTID');
  Same(WmiManagementTransmitCompletionEvent, AthValue_WMI_TLV_MGMT_TX_COMPLETION_EVENTID,
    'WMI_TLV_MGMT_TX_COMPLETION_EVENTID');
  Same(WmiManagementTransmitBundleEvent, AthValue_WMI_TLV_MGMT_TX_BUNDLE_COMPLETION_EVENTID,
    'WMI_TLV_MGMT_TX_BUNDLE_COMPLETION_EVENTID');
  Same(WmiRoamEvent, AthValue_WMI_TLV_ROAM_EVENTID, 'WMI_TLV_ROAM_EVENTID');
  Same(WmiEchoEvent, AthValue_WMI_TLV_ECHO_EVENTID, 'WMI_TLV_ECHO_EVENTID');
  Same(WmiDebugMessageEvent, AthValue_WMI_TLV_DEBUG_MESG_EVENTID, 'WMI_TLV_DEBUG_MESG_EVENTID');
  Same(WmiUpdateStatisticsEvent, AthValue_WMI_TLV_UPDATE_STATS_EVENTID, 'WMI_TLV_UPDATE_STATS_EVENTID');
  Same(WmiPdevQvitEvent, AthValue_WMI_TLV_PDEV_QVIT_EVENTID, 'WMI_TLV_PDEV_QVIT_EVENTID');
  Same(WmiRfkillStateChangeEvent, AthValue_WMI_TLV_RFKILL_STATE_CHANGE_EVENTID, 'WMI_TLV_RFKILL_STATE_CHANGE_EVENTID');
  Same(TagArrayUint32, AthValue_WMI_TLV_TAG_ARRAY_UINT32, 'WMI_TLV_TAG_ARRAY_UINT32');
  Same(TagArrayByte, AthValue_WMI_TLV_TAG_ARRAY_BYTE, 'WMI_TLV_TAG_ARRAY_BYTE');
  Same(TagArrayStruct, AthValue_WMI_TLV_TAG_ARRAY_STRUCT, 'WMI_TLV_TAG_ARRAY_STRUCT');
  Same(TagArrayFixedStruct, AthValue_WMI_TLV_TAG_ARRAY_FIXED_STRUCT, 'WMI_TLV_TAG_ARRAY_FIXED_STRUCT');
  Same(TagServiceReady, AthValue_WMI_TLV_TAG_STRUCT_SERVICE_READY_EVENT, 'WMI_TLV_TAG_STRUCT_SERVICE_READY_EVENT');
  Same(TagHalRegulatoryCapabilities, AthValue_WMI_TLV_TAG_STRUCT_HAL_REG_CAPABILITIES,
    'WMI_TLV_TAG_STRUCT_HAL_REG_CAPABILITIES');
  Same(TagHostMemoryRequest, AthValue_WMI_TLV_TAG_STRUCT_WLAN_HOST_MEM_REQ, 'WMI_TLV_TAG_STRUCT_WLAN_HOST_MEM_REQ');
  Same(TagReady, AthValue_WMI_TLV_TAG_STRUCT_READY_EVENT, 'WMI_TLV_TAG_STRUCT_READY_EVENT');
  Same(TagScanEvent, AthValue_WMI_TLV_TAG_STRUCT_SCAN_EVENT, 'WMI_TLV_TAG_STRUCT_SCAN_EVENT');
  Same(TagChannelInfoEvent, AthValue_WMI_TLV_TAG_STRUCT_CHAN_INFO_EVENT, 'WMI_TLV_TAG_STRUCT_CHAN_INFO_EVENT');
  Same(TagVdevStartResponse, AthValue_WMI_TLV_TAG_STRUCT_VDEV_START_RESPONSE_EVENT,
    'WMI_TLV_TAG_STRUCT_VDEV_START_RESPONSE_EVENT');
  Same(TagVdevStopped, AthValue_WMI_TLV_TAG_STRUCT_VDEV_STOPPED_EVENT, 'WMI_TLV_TAG_STRUCT_VDEV_STOPPED_EVENT');
  Same(TagVdevInstallKeyComplete, AthValue_WMI_TLV_TAG_STRUCT_VDEV_INSTALL_KEY_COMPLETE_EVENT,
    'WMI_TLV_TAG_STRUCT_VDEV_INSTALL_KEY_COMPLETE_EVENT');
  Same(TagPeerStaKickout, AthValue_WMI_TLV_TAG_STRUCT_PEER_STA_KICKOUT_EVENT,
    'WMI_TLV_TAG_STRUCT_PEER_STA_KICKOUT_EVENT');
  Same(TagManagementReceiveHeader, AthValue_WMI_TLV_TAG_STRUCT_MGMT_RX_HDR, 'WMI_TLV_TAG_STRUCT_MGMT_RX_HDR');
  Same(TagRoamEvent, AthValue_WMI_TLV_TAG_STRUCT_ROAM_EVENT, 'WMI_TLV_TAG_STRUCT_ROAM_EVENT');
  Same(TagEchoEvent, AthValue_WMI_TLV_TAG_STRUCT_ECHO_EVENT, 'WMI_TLV_TAG_STRUCT_ECHO_EVENT');
  Same(TagInitCommand, AthValue_WMI_TLV_TAG_STRUCT_INIT_CMD, 'WMI_TLV_TAG_STRUCT_INIT_CMD');
  Same(TagResourceConfig, AthValue_WMI_TLV_TAG_STRUCT_RESOURCE_CONFIG, 'WMI_TLV_TAG_STRUCT_RESOURCE_CONFIG');
  Same(TagHostMemoryChunk, AthValue_WMI_TLV_TAG_STRUCT_WLAN_HOST_MEMORY_CHUNK,
    'WMI_TLV_TAG_STRUCT_WLAN_HOST_MEMORY_CHUNK');
  Same(TagStartScan, AthValue_WMI_TLV_TAG_STRUCT_START_SCAN_CMD, 'WMI_TLV_TAG_STRUCT_START_SCAN_CMD');
  Same(TagStopScan, AthValue_WMI_TLV_TAG_STRUCT_STOP_SCAN_CMD, 'WMI_TLV_TAG_STRUCT_STOP_SCAN_CMD');
  Same(TagScanChannelList, AthValue_WMI_TLV_TAG_STRUCT_SCAN_CHAN_LIST_CMD, 'WMI_TLV_TAG_STRUCT_SCAN_CHAN_LIST_CMD');
  Same(TagChannel, AthValue_WMI_TLV_TAG_STRUCT_CHANNEL, 'WMI_TLV_TAG_STRUCT_CHANNEL');
  Same(TagPdevSetRegulatoryDomain, AthValue_WMI_TLV_TAG_STRUCT_PDEV_SET_REGDOMAIN_CMD,
    'WMI_TLV_TAG_STRUCT_PDEV_SET_REGDOMAIN_CMD');
  Same(TagPdevSetParameter, AthValue_WMI_TLV_TAG_STRUCT_PDEV_SET_PARAM_CMD, 'WMI_TLV_TAG_STRUCT_PDEV_SET_PARAM_CMD');
  Same(TagWmmParameters, AthValue_WMI_TLV_TAG_STRUCT_WMM_PARAMS, 'WMI_TLV_TAG_STRUCT_WMM_PARAMS');
  Same(TagVdevCreate, AthValue_WMI_TLV_TAG_STRUCT_VDEV_CREATE_CMD, 'WMI_TLV_TAG_STRUCT_VDEV_CREATE_CMD');
  Same(TagVdevDelete, AthValue_WMI_TLV_TAG_STRUCT_VDEV_DELETE_CMD, 'WMI_TLV_TAG_STRUCT_VDEV_DELETE_CMD');
  Same(TagVdevStartRequest, AthValue_WMI_TLV_TAG_STRUCT_VDEV_START_REQUEST_CMD,
    'WMI_TLV_TAG_STRUCT_VDEV_START_REQUEST_CMD');
  Same(TagVdevUp, AthValue_WMI_TLV_TAG_STRUCT_VDEV_UP_CMD, 'WMI_TLV_TAG_STRUCT_VDEV_UP_CMD');
  Same(TagVdevStop, AthValue_WMI_TLV_TAG_STRUCT_VDEV_STOP_CMD, 'WMI_TLV_TAG_STRUCT_VDEV_STOP_CMD');
  Same(TagVdevDown, AthValue_WMI_TLV_TAG_STRUCT_VDEV_DOWN_CMD, 'WMI_TLV_TAG_STRUCT_VDEV_DOWN_CMD');
  Same(TagVdevSetParameter, AthValue_WMI_TLV_TAG_STRUCT_VDEV_SET_PARAM_CMD, 'WMI_TLV_TAG_STRUCT_VDEV_SET_PARAM_CMD');
  Same(TagVdevInstallKey, AthValue_WMI_TLV_TAG_STRUCT_VDEV_INSTALL_KEY_CMD, 'WMI_TLV_TAG_STRUCT_VDEV_INSTALL_KEY_CMD');
  Same(TagPeerCreate, AthValue_WMI_TLV_TAG_STRUCT_PEER_CREATE_CMD, 'WMI_TLV_TAG_STRUCT_PEER_CREATE_CMD');
  Same(TagPeerDelete, AthValue_WMI_TLV_TAG_STRUCT_PEER_DELETE_CMD, 'WMI_TLV_TAG_STRUCT_PEER_DELETE_CMD');
  Same(TagPeerFlushTids, AthValue_WMI_TLV_TAG_STRUCT_PEER_FLUSH_TIDS_CMD, 'WMI_TLV_TAG_STRUCT_PEER_FLUSH_TIDS_CMD');
  Same(TagPeerSetParameter, AthValue_WMI_TLV_TAG_STRUCT_PEER_SET_PARAM_CMD, 'WMI_TLV_TAG_STRUCT_PEER_SET_PARAM_CMD');
  Same(TagPeerAssociate, AthValue_WMI_TLV_TAG_STRUCT_PEER_ASSOC_COMPLETE_CMD,
    'WMI_TLV_TAG_STRUCT_PEER_ASSOC_COMPLETE_CMD');
  Same(TagVhtRateSet, AthValue_WMI_TLV_TAG_STRUCT_VHT_RATE_SET, 'WMI_TLV_TAG_STRUCT_VHT_RATE_SET');
  Same(TagStaPowerSaveMode, AthValue_WMI_TLV_TAG_STRUCT_STA_POWERSAVE_MODE_CMD,
    'WMI_TLV_TAG_STRUCT_STA_POWERSAVE_MODE_CMD');
  Same(TagStaPowerSaveParameter, AthValue_WMI_TLV_TAG_STRUCT_STA_POWERSAVE_PARAM_CMD,
    'WMI_TLV_TAG_STRUCT_STA_POWERSAVE_PARAM_CMD');
  Same(TagPdevSuspend, AthValue_WMI_TLV_TAG_STRUCT_PDEV_SUSPEND_CMD, 'WMI_TLV_TAG_STRUCT_PDEV_SUSPEND_CMD');
  Same(TagPdevResume, AthValue_WMI_TLV_TAG_STRUCT_PDEV_RESUME_CMD, 'WMI_TLV_TAG_STRUCT_PDEV_RESUME_CMD');
  Same(TagStaUapsdAutoTrigger, AthValue_WMI_TLV_TAG_STRUCT_STA_UAPSD_AUTO_TRIG_CMD,
    'WMI_TLV_TAG_STRUCT_STA_UAPSD_AUTO_TRIG_CMD');
  Same(TagStaUapsdAutoTriggerParameter, AthValue_WMI_TLV_TAG_STRUCT_STA_UAPSD_AUTO_TRIG_PARAM,
    'WMI_TLV_TAG_STRUCT_STA_UAPSD_AUTO_TRIG_PARAM');
  Same(TagStaKeepAlive, AthValue_WMI_TLV_TAG_STRUCT_STA_KEEPALIVE_CMD, 'WMI_TLV_TAG_STRUCT_STA_KEEPALIVE_CMD');
  Same(TagStaKeepAliveArpResponse, AthValue_WMI_TLV_TAG_STRUCT_STA_KEEPALVE_ARP_RESPONSE,
    'WMI_TLV_TAG_STRUCT_STA_KEEPALVE_ARP_RESPONSE');
  Same(TagEchoCommand, AthValue_WMI_TLV_TAG_STRUCT_ECHO_CMD, 'WMI_TLV_TAG_STRUCT_ECHO_CMD');
  Same(TagVdevSetWmm, AthValue_WMI_TLV_TAG_STRUCT_VDEV_SET_WMM_PARAMS_CMD,
    'WMI_TLV_TAG_STRUCT_VDEV_SET_WMM_PARAMS_CMD');
  Same(TagAdaptiveOcs, AthValue_WMI_TLV_TAG_STRUCT_RESMGR_ADAPTIVE_OCS_CMD,
    'WMI_TLV_TAG_STRUCT_RESMGR_ADAPTIVE_OCS_CMD');
  Same(TagPdevSetQuiet, AthValue_WMI_TLV_TAG_STRUCT_PDEV_SET_QUIET_CMD, 'WMI_TLV_TAG_STRUCT_PDEV_SET_QUIET_CMD');
  Same(TagTransmitPauseEvent, AthValue_WMI_TLV_TAG_STRUCT_TX_PAUSE_EVENT, 'WMI_TLV_TAG_STRUCT_TX_PAUSE_EVENT');
  Same(TagRfkillEvent, AthValue_WMI_TLV_TAG_STRUCT_RFKILL_EVENT, 'WMI_TLV_TAG_STRUCT_RFKILL_EVENT');
  Same(TagScanProbeRequestOui, AthValue_WMI_TLV_TAG_STRUCT_SCAN_PROB_REQ_OUI_CMD,
    'WMI_TLV_TAG_STRUCT_SCAN_PROB_REQ_OUI_CMD');
  Same(TagManagementTransmitCompletion, AthValue_WMI_TLV_TAG_STRUCT_MGMT_TX_COMPL_EVENT,
    'WMI_TLV_TAG_STRUCT_MGMT_TX_COMPL_EVENT');
  Same(TagServiceAvailable, AthValue_WMI_TLV_TAG_STRUCT_SERVICE_AVAILABLE_EVENT,
    'WMI_TLV_TAG_STRUCT_SERVICE_AVAILABLE_EVENT');
  Same(WmiAbiVersion0, AthValue_WMI_TLV_ABI_VER0, 'WMI_TLV_ABI_VER0');
  Same(WmiAbiVersion1, AthValue_WMI_TLV_ABI_VER1, 'WMI_TLV_ABI_VER1');
  Same(WmiAbiNamespace0, AthValue_WMI_TLV_ABI_VER_NS0, 'WMI_TLV_ABI_VER_NS0');
  Same(WmiAbiNamespace1, AthValue_WMI_TLV_ABI_VER_NS1, 'WMI_TLV_ABI_VER_NS1');
  Same(WmiAbiNamespace2, AthValue_WMI_TLV_ABI_VER_NS2, 'WMI_TLV_ABI_VER_NS2');
  Same(WmiAbiNamespace3, AthValue_WMI_TLV_ABI_VER_NS3, 'WMI_TLV_ABI_VER_NS3');
  Same(ServiceStaUapsdBasicAutoTrigger, AthValue_WMI_TLV_SERVICE_STA_UAPSD_BASIC_AUTO_TRIG,
    'WMI_TLV_SERVICE_STA_UAPSD_BASIC_AUTO_TRIG');
  Same(ServiceStaUapsdVariableAutoTrigger, AthValue_WMI_TLV_SERVICE_STA_UAPSD_VAR_AUTO_TRIG,
    'WMI_TLV_SERVICE_STA_UAPSD_VAR_AUTO_TRIG');
  Same(ServiceStaKeepAlive, AthValue_WMI_TLV_SERVICE_STA_KEEP_ALIVE, 'WMI_TLV_SERVICE_STA_KEEP_ALIVE');
  Same(ServiceBurst, AthValue_WMI_TLV_SERVICE_BURST, 'WMI_TLV_SERVICE_BURST');
  Same(ServiceAdaptiveOcs, AthValue_WMI_TLV_SERVICE_ADAPTIVE_OCS, 'WMI_TLV_SERVICE_ADAPTIVE_OCS');
  Same(ServiceRxFullReorder, AthValue_WMI_TLV_SERVICE_RX_FULL_REORDER, 'WMI_TLV_SERVICE_RX_FULL_REORDER');
  Same(ServiceManagementTransmitWmi, AthValue_WMI_TLV_SERVICE_MGMT_TX_WMI, 'WMI_TLV_SERVICE_MGMT_TX_WMI');
  Same(ServiceCoexistenceGpio, AthValue_WMI_TLV_SERVICE_COEX_GPIO, 'WMI_TLV_SERVICE_COEX_GPIO');
  Same(ServiceSyncDeleteCommands, AthValue_WMI_TLV_SERVICE_SYNC_DELETE_CMDS, 'WMI_TLV_SERVICE_SYNC_DELETE_CMDS');
  Same(ServicePeerStatsInfo, AthValue_WMI_TLV_SERVICE_PEER_STATS_INFO, 'WMI_TLV_SERVICE_PEER_STATS_INFO');
  Same(ServiceThermalThrottling, AthValue_WMI_TLV_SERVICE_THERM_THROT, 'WMI_TLV_SERVICE_THERM_THROT');
  Same(ServiceSpoofMacSupport, AthValue_WMI_TLV_SERVICE_SPOOF_MAC_SUPPORT, 'WMI_TLV_SERVICE_SPOOF_MAC_SUPPORT');
  Same(ServicePeerTidConfigs, AthValue_WMI_TLV_SERVICE_PEER_TID_CONFIGS_SUPPORT,
    'WMI_TLV_SERVICE_PEER_TID_CONFIGS_SUPPORT');
  Same(ServiceTransmitDataAckRssi, AthValue_WMI_TLV_SERVICE_TX_DATA_MGMT_ACK_RSSI,
    'WMI_TLV_SERVICE_TX_DATA_MGMT_ACK_RSSI');
  Same(ServiceSupportExtendedAddress, AthValue_WMI_TLV_SERVICE_SUPPORT_EXTEND_ADDRESS,
    'WMI_TLV_SERVICE_SUPPORT_EXTEND_ADDRESS');
  Same(WmiMaximumService, AthValue_WMI_TLV_MAX_SERVICE, 'WMI_TLV_MAX_SERVICE');
  Same(WmiMaximumExtendedService, AthValue_WMI_TLV_MAX_EXT_SERVICE, 'WMI_TLV_MAX_EXT_SERVICE');
  Same(PdevTransmitPowerLimit2Ghz, AthValue_WMI_TLV_PDEV_PARAM_TXPOWER_LIMIT2G, 'WMI_TLV_PDEV_PARAM_TXPOWER_LIMIT2G');
  Same(PdevTransmitPowerLimit5Ghz, AthValue_WMI_TLV_PDEV_PARAM_TXPOWER_LIMIT5G, 'WMI_TLV_PDEV_PARAM_TXPOWER_LIMIT5G');
  Same(PdevDynamicBandwidth, AthValue_WMI_TLV_PDEV_PARAM_DYNAMIC_BW, 'WMI_TLV_PDEV_PARAM_DYNAMIC_BW');
  Same(PdevPmfQos, AthValue_WMI_TLV_PDEV_PARAM_PMF_QOS, 'WMI_TLV_PDEV_PARAM_PMF_QOS');
  Same(PdevArpAccessCategoryOverride, AthValue_WMI_TLV_PDEV_PARAM_ARP_AC_OVERRIDE,
    'WMI_TLV_PDEV_PARAM_ARP_AC_OVERRIDE');
  Same(PdevAniEnable, AthValue_WMI_TLV_PDEV_PARAM_ANI_ENABLE, 'WMI_TLV_PDEV_PARAM_ANI_ENABLE');
  Same(PdevIdlePowerSaveConfig, AthValue_WMI_TLV_PDEV_PARAM_IDLE_PS_CONFIG, 'WMI_TLV_PDEV_PARAM_IDLE_PS_CONFIG');
  Same(PdevBurstEnable, AthValue_WMI_TLV_PDEV_PARAM_BURST_ENABLE, 'WMI_TLV_PDEV_PARAM_BURST_ENABLE');
  Same(PdevPeerStatsInfoEnable, AthValue_WMI_TLV_PDEV_PARAM_PEER_STATS_INFO_ENABLE,
    'WMI_TLV_PDEV_PARAM_PEER_STATS_INFO_ENABLE');
  Same(PdevTransmitChainMask, AthValue_WMI_TLV_PDEV_PARAM_TX_CHAIN_MASK, 'WMI_TLV_PDEV_PARAM_TX_CHAIN_MASK');
  Same(PdevReceiveChainMask, AthValue_WMI_TLV_PDEV_PARAM_RX_CHAIN_MASK, 'WMI_TLV_PDEV_PARAM_RX_CHAIN_MASK');
  Same(PdevPeerStatsUpdatePeriod, AthValue_WMI_TLV_PDEV_PARAM_PEER_STATS_UPDATE_PERIOD,
    'WMI_TLV_PDEV_PARAM_PEER_STATS_UPDATE_PERIOD');
  Same(VdevRtsThreshold, AthValue_WMI_TLV_VDEV_PARAM_RTS_THRESHOLD, 'WMI_TLV_VDEV_PARAM_RTS_THRESHOLD');
  Same(VdevBeaconInterval, AthValue_WMI_TLV_VDEV_PARAM_BEACON_INTERVAL, 'WMI_TLV_VDEV_PARAM_BEACON_INTERVAL');
  Same(VdevSlotTime, AthValue_WMI_TLV_VDEV_PARAM_SLOT_TIME, 'WMI_TLV_VDEV_PARAM_SLOT_TIME');
  Same(VdevPreamble, AthValue_WMI_TLV_VDEV_PARAM_PREAMBLE, 'WMI_TLV_VDEV_PARAM_PREAMBLE');
  Same(VdevDtimPeriod, AthValue_WMI_TLV_VDEV_PARAM_DTIM_PERIOD, 'WMI_TLV_VDEV_PARAM_DTIM_PERIOD');
  Same(VdevEnableRtsCts, AthValue_WMI_TLV_VDEV_PARAM_ENABLE_RTSCTS, 'WMI_TLV_VDEV_PARAM_ENABLE_RTSCTS');
  Same(VdevTransmitBeamforming, AthValue_WMI_TLV_VDEV_PARAM_TXBF, 'WMI_TLV_VDEV_PARAM_TXBF');
  Same(VdevSpatialStreams, AthValue_WMI_TLV_VDEV_PARAM_NSS, 'WMI_TLV_VDEV_PARAM_NSS');
  Same(VdevTransmitEncapsulation, AthValue_WMI_TLV_VDEV_PARAM_TX_ENCAP_TYPE, 'WMI_TLV_VDEV_PARAM_TX_ENCAP_TYPE');
  Same(EncapsulationNativeWifi, AthValue_ATH10K_HW_TXRX_NATIVE_WIFI, 'ATH10K_HW_TXRX_NATIVE_WIFI');
  Same(VdevSlotTimeShort, AthValue_WMI_VDEV_SLOT_TIME_SHORT, 'WMI_VDEV_SLOT_TIME_SHORT');
  Same(VdevSlotTimeLong, AthValue_WMI_VDEV_SLOT_TIME_LONG, 'WMI_VDEV_SLOT_TIME_LONG');
  Same(VdevPreambleShort, AthValue_WMI_VDEV_PREAMBLE_SHORT, 'WMI_VDEV_PREAMBLE_SHORT');
  Same(VdevPreambleLong, AthValue_WMI_VDEV_PREAMBLE_LONG, 'WMI_VDEV_PREAMBLE_LONG');
  Same(TransmitBeamformingSuBeamformee, AthValue_WMI_VDEV_PARAM_TXBF_SU_TX_BFEE, 'WMI_VDEV_PARAM_TXBF_SU_TX_BFEE');
  Same(TransmitBeamformingMuBeamformee, AthValue_WMI_VDEV_PARAM_TXBF_MU_TX_BFEE, 'WMI_VDEV_PARAM_TXBF_MU_TX_BFEE');
  Same(TransmitBeamformingSuBeamformer, AthValue_WMI_VDEV_PARAM_TXBF_SU_TX_BFER, 'WMI_VDEV_PARAM_TXBF_SU_TX_BFER');
  Same(TransmitBeamformingMuBeamformer, AthValue_WMI_VDEV_PARAM_TXBF_MU_TX_BFER, 'WMI_VDEV_PARAM_TXBF_MU_TX_BFER');
  Same(PeerSmpsState, AthValue_WMI_TLV_PEER_SMPS_STATE, 'WMI_TLV_PEER_SMPS_STATE');
  Same(PeerAuthorize, AthValue_WMI_TLV_PEER_AUTHORIZE, 'WMI_TLV_PEER_AUTHORIZE');
  Same(PeerChannelWidth, AthValue_WMI_TLV_PEER_CHAN_WIDTH, 'WMI_TLV_PEER_CHAN_WIDTH');
  Same(PeerNss, AthValue_WMI_TLV_PEER_NSS, 'WMI_TLV_PEER_NSS');
  Same(PeerDummyVariable, AthValue_WMI_TLV_PEER_DUMMY_VAR, 'WMI_TLV_PEER_DUMMY_VAR');
  Same(PeerSmpsStatic, AthValue_WMI_PEER_SMPS_STATIC, 'WMI_PEER_SMPS_STATIC');
  Same(PeerSmpsDynamic, AthValue_WMI_PEER_SMPS_DYNAMIC, 'WMI_PEER_SMPS_DYNAMIC');
  Same(PeerSmpsNone, AthValue_WMI_PEER_SMPS_PS_NONE, 'WMI_PEER_SMPS_PS_NONE');
  Same(PeerFlagAuthenticated, AthValue_WMI_TLV_PEER_AUTH, 'WMI_TLV_PEER_AUTH');
  Same(PeerFlagQos, AthValue_WMI_TLV_PEER_QOS, 'WMI_TLV_PEER_QOS');
  Same(PeerFlagNeedPtk4Way, AthValue_WMI_TLV_PEER_NEED_PTK_4_WAY, 'WMI_TLV_PEER_NEED_PTK_4_WAY');
  Same(PeerFlagNeedGtk2Way, AthValue_WMI_TLV_PEER_NEED_GTK_2_WAY, 'WMI_TLV_PEER_NEED_GTK_2_WAY');
  Same(PeerFlagApsd, AthValue_WMI_TLV_PEER_APSD, 'WMI_TLV_PEER_APSD');
  Same(PeerFlagHt, AthValue_WMI_TLV_PEER_HT, 'WMI_TLV_PEER_HT');
  Same(PeerFlag40Mhz, AthValue_WMI_TLV_PEER_40MHZ, 'WMI_TLV_PEER_40MHZ');
  Same(PeerFlagStbc, AthValue_WMI_TLV_PEER_STBC, 'WMI_TLV_PEER_STBC');
  Same(PeerFlagLdpc, AthValue_WMI_TLV_PEER_LDPC, 'WMI_TLV_PEER_LDPC');
  Same(PeerFlagDynamicMimoPowerSave, AthValue_WMI_TLV_PEER_DYN_MIMOPS, 'WMI_TLV_PEER_DYN_MIMOPS');
  Same(PeerFlagStaticMimoPowerSave, AthValue_WMI_TLV_PEER_STATIC_MIMOPS, 'WMI_TLV_PEER_STATIC_MIMOPS');
  Same(PeerFlagSpatialMultiplexing, AthValue_WMI_TLV_PEER_SPATIAL_MUX, 'WMI_TLV_PEER_SPATIAL_MUX');
  Same(PeerFlagVht, AthValue_WMI_TLV_PEER_VHT, 'WMI_TLV_PEER_VHT');
  Same(PeerFlag80Mhz, AthValue_WMI_TLV_PEER_80MHZ, 'WMI_TLV_PEER_80MHZ');
  Same(PeerFlagPmf, AthValue_WMI_TLV_PEER_PMF, 'WMI_TLV_PEER_PMF');
  Same(PeerFlag160Mhz, AthValue_WMI_TLV_PEER_160MHZ, 'WMI_TLV_PEER_160MHZ');
  Same(RateCapabilityDualStream, AthValue_WMI_RC_DS_FLAG, 'WMI_RC_DS_FLAG');
  Same(RateCapability40Mhz, AthValue_WMI_RC_CW40_FLAG, 'WMI_RC_CW40_FLAG');
  Same(RateCapabilityShortGuard, AthValue_WMI_RC_SGI_FLAG, 'WMI_RC_SGI_FLAG');
  Same(RateCapabilityHt, AthValue_WMI_RC_HT_FLAG, 'WMI_RC_HT_FLAG');
  Same(RateCapabilityTransmitStbc, AthValue_WMI_RC_TX_STBC_FLAG, 'WMI_RC_TX_STBC_FLAG');
  Same(RateCapabilityReceiveStbcShift, AthValue_WMI_RC_RX_STBC_FLAG_S, 'WMI_RC_RX_STBC_FLAG_S');
  Same(RateCapabilityTripleStream, AthValue_WMI_RC_TS_FLAG, 'WMI_RC_TS_FLAG');
  Same(RateCapabilityUapsd, AthValue_WMI_RC_UAPSD_FLAG, 'WMI_RC_UAPSD_FLAG');
  Same(StaPowerSaveReceiveWakePolicy, AthValue_WMI_STA_PS_PARAM_RX_WAKE_POLICY, 'WMI_STA_PS_PARAM_RX_WAKE_POLICY');
  Same(StaPowerSaveTransmitWakeThreshold, AthValue_WMI_STA_PS_PARAM_TX_WAKE_THRESHOLD,
    'WMI_STA_PS_PARAM_TX_WAKE_THRESHOLD');
  Same(StaPowerSavePsPollCount, AthValue_WMI_STA_PS_PARAM_PSPOLL_COUNT, 'WMI_STA_PS_PARAM_PSPOLL_COUNT');
  Same(StaPowerSaveInactivityTime, AthValue_WMI_STA_PS_PARAM_INACTIVITY_TIME, 'WMI_STA_PS_PARAM_INACTIVITY_TIME');
  Same(StaPowerSaveUapsd, AthValue_WMI_STA_PS_PARAM_UAPSD, 'WMI_STA_PS_PARAM_UAPSD');
  Same(UapsdMaximumInterval, AthValue_WMI_STA_UAPSD_MAX_INTERVAL_MSEC, 'WMI_STA_UAPSD_MAX_INTERVAL_MSEC');
  Same(StaPowerSaveReceiveWakePolicyWake, AthValue_WMI_STA_PS_RX_WAKE_POLICY_WAKE, 'WMI_STA_PS_RX_WAKE_POLICY_WAKE');
  Same(StaPowerSaveTransmitWakeThresholdNever, AthValue_WMI_STA_PS_TX_WAKE_THRESHOLD_NEVER,
    'WMI_STA_PS_TX_WAKE_THRESHOLD_NEVER');
  Same(StaPowerSaveTransmitWakeThresholdAlways, AthValue_WMI_STA_PS_TX_WAKE_THRESHOLD_ALWAYS,
    'WMI_STA_PS_TX_WAKE_THRESHOLD_ALWAYS');
  Same(StaPowerSavePsPollCountNoMaximum, AthValue_WMI_STA_PS_PSPOLL_COUNT_NO_MAX, 'WMI_STA_PS_PSPOLL_COUNT_NO_MAX');
  Same(StaPowerSavePsPollCountUapsd, AthValue_WMI_STA_PS_PSPOLL_COUNT_UAPSD, 'WMI_STA_PS_PSPOLL_COUNT_UAPSD');
  Same(StaPowerSaveModeDisabled, AthValue_WMI_STA_PS_MODE_DISABLED, 'WMI_STA_PS_MODE_DISABLED');
  Same(StaPowerSaveModeEnabled, AthValue_WMI_STA_PS_MODE_ENABLED, 'WMI_STA_PS_MODE_ENABLED');
  Same(StaKeepAliveMethodNullFrame, AthValue_WMI_STA_KEEPALIVE_METHOD_NULL_FRAME,
    'WMI_STA_KEEPALIVE_METHOD_NULL_FRAME');
  Same(StaKeepAliveIntervalDisable, AthValue_WMI_STA_KEEPALIVE_INTERVAL_DISABLE, 'WMI_STA_KEEPALIVE_INTERVAL_DISABLE');
  Same(VdevTypeStation, AthValue_WMI_VDEV_TYPE_STA, 'WMI_VDEV_TYPE_STA');
  Same(VdevSubtypeNone, AthValue_WMI_VDEV_SUBTYPE_NONE, 'WMI_VDEV_SUBTYPE_NONE');
  Same(PeerTypeDefault, AthValue_WMI_PEER_TYPE_DEFAULT, 'WMI_PEER_TYPE_DEFAULT');
  Same(VdevStartHiddenSsid, AthValue_WMI_VDEV_START_HIDDEN_SSID, 'WMI_VDEV_START_HIDDEN_SSID');
  Same(VdevStartPmfEnabled, AthValue_WMI_VDEV_START_PMF_ENABLED, 'WMI_VDEV_START_PMF_ENABLED');
  Same(KeyPairwise, AthValue_WMI_KEY_PAIRWISE, 'WMI_KEY_PAIRWISE');
  Same(KeyGroup, AthValue_WMI_KEY_GROUP, 'WMI_KEY_GROUP');
  Same(KeyTransmitUsage, AthValue_WMI_KEY_TX_USAGE, 'WMI_KEY_TX_USAGE');
  Same(CipherNone, AthValue_WMI_TLV_CIPHER_NONE, 'WMI_TLV_CIPHER_NONE');
  Same(CipherWep, AthValue_WMI_TLV_CIPHER_WEP, 'WMI_TLV_CIPHER_WEP');
  Same(CipherTkip, AthValue_WMI_TLV_CIPHER_TKIP, 'WMI_TLV_CIPHER_TKIP');
  Same(CipherAesCcm, AthValue_WMI_TLV_CIPHER_AES_CCM, 'WMI_TLV_CIPHER_AES_CCM');
  Same(CipherAesGcm, AthValue_WMI_TLV_CIPHER_AES_GCM, 'WMI_TLV_CIPHER_AES_GCM');
  Same(MaximumKeyIndex, AthValue_WMI_MAX_KEY_INDEX, 'WMI_MAX_KEY_INDEX');
  Same(ScanEventStarted, AthValue_WMI_SCAN_EVENT_STARTED, 'WMI_SCAN_EVENT_STARTED');
  Same(ScanEventCompleted, AthValue_WMI_SCAN_EVENT_COMPLETED, 'WMI_SCAN_EVENT_COMPLETED');
  Same(ScanEventBssChannel, AthValue_WMI_SCAN_EVENT_BSS_CHANNEL, 'WMI_SCAN_EVENT_BSS_CHANNEL');
  Same(ScanEventForeignChannel, AthValue_WMI_SCAN_EVENT_FOREIGN_CHANNEL, 'WMI_SCAN_EVENT_FOREIGN_CHANNEL');
  Same(ScanEventDequeued, AthValue_WMI_SCAN_EVENT_DEQUEUED, 'WMI_SCAN_EVENT_DEQUEUED');
  Same(ScanEventPreempted, AthValue_WMI_SCAN_EVENT_PREEMPTED, 'WMI_SCAN_EVENT_PREEMPTED');
  Same(ScanEventStartFailed, AthValue_WMI_SCAN_EVENT_START_FAILED, 'WMI_SCAN_EVENT_START_FAILED');
  Same(ScanEventRestarted, AthValue_WMI_SCAN_EVENT_RESTARTED, 'WMI_SCAN_EVENT_RESTARTED');
  Same(ScanEventForeignChannelExit, AthValue_WMI_SCAN_EVENT_FOREIGN_CHANNEL_EXIT,
    'WMI_SCAN_EVENT_FOREIGN_CHANNEL_EXIT');
  Same(ScanReasonCompleted, AthValue_WMI_SCAN_REASON_COMPLETED, 'WMI_SCAN_REASON_COMPLETED');
  Same(ScanReasonCancelled, AthValue_WMI_SCAN_REASON_CANCELLED, 'WMI_SCAN_REASON_CANCELLED');
  Same(ScanFlagPassive, AthValue_WMI_SCAN_FLAG_PASSIVE, 'WMI_SCAN_FLAG_PASSIVE');
  Same(ScanFlagChannelStatisticsEvent, AthValue_WMI_SCAN_CHAN_STAT_EVENT, 'WMI_SCAN_CHAN_STAT_EVENT');
  Same(ScanFlagFilterProbeRequest, AthValue_WMI_SCAN_FILTER_PROBE_REQ, 'WMI_SCAN_FILTER_PROBE_REQ');
  Same(ScanFlagSpoofedMac, AthValue_WMI_SCAN_ADD_SPOOFED_MAC_IN_PROBE_REQ, 'WMI_SCAN_ADD_SPOOFED_MAC_IN_PROBE_REQ');
  Same(ScanPriorityLow, AthValue_WMI_SCAN_PRIORITY_LOW, 'WMI_SCAN_PRIORITY_LOW');
  Same(ScanStopOne, AthValue_WMI_SCAN_STOP_ONE, 'WMI_SCAN_STOP_ONE');
  Same(HostScanRequestIdPrefix, AthValue_WMI_HOST_SCAN_REQ_ID_PREFIX, 'WMI_HOST_SCAN_REQ_ID_PREFIX');
  Same(HostScanRequestorIdPrefix, AthValue_WMI_HOST_SCAN_REQUESTOR_ID_PREFIX, 'WMI_HOST_SCAN_REQUESTOR_ID_PREFIX');
  Same(AtherosScanId, AthValue_ATH10K_SCAN_ID, 'ATH10K_SCAN_ID');
  Same(ChannelFlagHt40Plus, AthValue_WMI_CHAN_FLAG_HT40_PLUS, 'WMI_CHAN_FLAG_HT40_PLUS');
  Same(ChannelFlagPassive, AthValue_WMI_CHAN_FLAG_PASSIVE, 'WMI_CHAN_FLAG_PASSIVE');
  Same(ChannelFlagAdhocAllowed, AthValue_WMI_CHAN_FLAG_ADHOC_ALLOWED, 'WMI_CHAN_FLAG_ADHOC_ALLOWED');
  Same(ChannelFlagDfs, AthValue_WMI_CHAN_FLAG_DFS, 'WMI_CHAN_FLAG_DFS');
  Same(ChannelFlagAllowHt, AthValue_WMI_CHAN_FLAG_ALLOW_HT, 'WMI_CHAN_FLAG_ALLOW_HT');
  Same(ChannelFlagAllowVht, AthValue_WMI_CHAN_FLAG_ALLOW_VHT, 'WMI_CHAN_FLAG_ALLOW_VHT');
  Same(Mode11A, AthValue_MODE_11A, 'MODE_11A');
  Same(Mode11G, AthValue_MODE_11G, 'MODE_11G');
  Same(Mode11B, AthValue_MODE_11B, 'MODE_11B');
  Same(Mode11NaHt20, AthValue_MODE_11NA_HT20, 'MODE_11NA_HT20');
  Same(Mode11NgHt20, AthValue_MODE_11NG_HT20, 'MODE_11NG_HT20');
  Same(Mode11NaHt40, AthValue_MODE_11NA_HT40, 'MODE_11NA_HT40');
  Same(Mode11NgHt40, AthValue_MODE_11NG_HT40, 'MODE_11NG_HT40');
  Same(Mode11AcVht20, AthValue_MODE_11AC_VHT20, 'MODE_11AC_VHT20');
  Same(Mode11AcVht40, AthValue_MODE_11AC_VHT40, 'MODE_11AC_VHT40');
  Same(Mode11AcVht80, AthValue_MODE_11AC_VHT80, 'MODE_11AC_VHT80');
  Same(Mode11AcVht160, AthValue_MODE_11AC_VHT160, 'MODE_11AC_VHT160');
  Same(ModeUnknown, AthValue_MODE_UNKNOWN, 'MODE_UNKNOWN');
  Same(RoamReasonBeaconMiss, AthValue_WMI_ROAM_REASON_BEACON_MISS, 'WMI_ROAM_REASON_BEACON_MISS');
  Same(ReceiveStatusCrcError, AthValue_WMI_RX_STATUS_ERR_CRC, 'WMI_RX_STATUS_ERR_CRC');
  Same(ReceiveStatusDecryptError, AthValue_WMI_RX_STATUS_ERR_DECRYPT, 'WMI_RX_STATUS_ERR_DECRYPT');
  Same(ReceiveStatusMicError, AthValue_WMI_RX_STATUS_ERR_MIC, 'WMI_RX_STATUS_ERR_MIC');
  Same(ReceiveStatusKeyCacheMiss, AthValue_WMI_RX_STATUS_ERR_KEY_CACHE_MISS, 'WMI_RX_STATUS_ERR_KEY_CACHE_MISS');
  Same(VdevResponseStart, AthValue_WMI_VDEV_RESP_START_EVENT, 'WMI_VDEV_RESP_START_EVENT');
  Same(WmiBarrierEchoValue, AthValue_ATH10K_WMI_BARRIER_ECHO_ID, 'ATH10K_WMI_BARRIER_ECHO_ID');
  Same(ResourceFlagManagementBundleCompletion, AthValue_WMI_TLV_FLAG_MGMT_BUNDLE_TX_COMPL,
    'WMI_TLV_FLAG_MGMT_BUNDLE_TX_COMPL');
  Same(ResourceFlagTransmitAckRssi, AthValue_WMI_RSRC_CFG_FLAG_TX_ACK_RSSI, 'WMI_RSRC_CFG_FLAG_TX_ACK_RSSI');
  Same(SystemCapabilityRfkill, AthValue_WMI_TLV_SYS_CAP_INFO_RFKILL, 'WMI_TLV_SYS_CAP_INFO_RFKILL');
  Same(PhyCapability11A, AthValue_WHAL_WLAN_11A_CAPABILITY, 'WHAL_WLAN_11A_CAPABILITY');
  Same(PhyCapability11G, AthValue_WHAL_WLAN_11G_CAPABILITY, 'WHAL_WLAN_11G_CAPABILITY');
  Same(PdevHardwareRfkillConfig, AthValue_WMI_TLV_PDEV_PARAM_HW_RFKILL_CONFIG, 'WMI_TLV_PDEV_PARAM_HW_RFKILL_CONFIG');
  Same(PdevRfkillEnable, AthValue_WMI_TLV_PDEV_PARAM_RFKILL_ENABLE, 'WMI_TLV_PDEV_PARAM_RFKILL_ENABLE');
  Same(RfkillEnableRadioOn, AthValue_WMI_TLV_RFKILL_ENABLE_RADIO_ON, 'WMI_TLV_RFKILL_ENABLE_RADIO_ON');
  Same(RfkillEnableRadioOff, AthValue_WMI_TLV_RFKILL_ENABLE_RADIO_OFF, 'WMI_TLV_RFKILL_ENABLE_RADIO_OFF');
  Same(RfkillRadioStateOn, AthValue_WMI_TLV_RFKILL_RADIO_STATE_ON, 'WMI_TLV_RFKILL_RADIO_STATE_ON');
  Same(WmiManagementReceiveRssiCount, AthValue_WMI_MGMT_RX_NUM_RSSI, 'WMI_MGMT_RX_NUM_RSSI');
  Same(WmiHtEnabled, AthValue_WMI_HT_CAP_ENABLED, 'WMI_HT_CAP_ENABLED');
  Same(WmiHtHt20ShortGuard, AthValue_WMI_HT_CAP_HT20_SGI, 'WMI_HT_CAP_HT20_SGI');
  Same(WmiHtDynamicSmps, AthValue_WMI_HT_CAP_DYNAMIC_SMPS, 'WMI_HT_CAP_DYNAMIC_SMPS');
  Same(WmiHtTransmitStbc, AthValue_WMI_HT_CAP_TX_STBC, 'WMI_HT_CAP_TX_STBC');
  Same(WmiHtReceiveStbc, AthValue_WMI_HT_CAP_RX_STBC, 'WMI_HT_CAP_RX_STBC');
  Same(WmiHtReceiveStbcShift, AthValue_WMI_HT_CAP_RX_STBC_MASK_SHIFT, 'WMI_HT_CAP_RX_STBC_MASK_SHIFT');
  Same(WmiHtLdpc, AthValue_WMI_HT_CAP_LDPC, 'WMI_HT_CAP_LDPC');
  Same(WmiHtLsigTxopProtection, AthValue_WMI_HT_CAP_L_SIG_TXOP_PROT, 'WMI_HT_CAP_L_SIG_TXOP_PROT');
  Same(WmiHtHt40ShortGuard, AthValue_WMI_HT_CAP_HT40_SGI, 'WMI_HT_CAP_HT40_SGI');
  Same(WmiHtReceiveLdpc, AthValue_WMI_HT_CAP_RX_LDPC, 'WMI_HT_CAP_RX_LDPC');
  Same(WmiHtTransmitLdpc, AthValue_WMI_HT_CAP_TX_LDPC, 'WMI_HT_CAP_TX_LDPC');
  Same(WmiVhtMaximumMpduMask, AthValue_WMI_VHT_CAP_MAX_MPDU_LEN_MASK, 'WMI_VHT_CAP_MAX_MPDU_LEN_MASK');
  Same(TargetVdevs, AthValue_TARGET_TLV_NUM_VDEVS, 'TARGET_TLV_NUM_VDEVS');
  Same(TargetPeers, AthValue_TARGET_TLV_NUM_PEERS, 'TARGET_TLV_NUM_PEERS');
  Same(TargetTids, AthValue_TARGET_TLV_NUM_TIDS, 'TARGET_TLV_NUM_TIDS');
  Same(TargetTdlsVdevs, AthValue_TARGET_TLV_NUM_TDLS_VDEVS, 'TARGET_TLV_NUM_TDLS_VDEVS');
  Same(TargetMsduDescriptors, AthValue_TARGET_TLV_NUM_MSDU_DESC, 'TARGET_TLV_NUM_MSDU_DESC');
  Same(TargetWowPatterns, AthValue_TARGET_TLV_NUM_WOW_PATTERNS, 'TARGET_TLV_NUM_WOW_PATTERNS');
  { ath10k_wmi_tlv_op_gen_init takes these from hw_params and ar->wmi. }
  Same(TargetAstSkidLimit, AthTable_ath10k_hw_params_list_12_ast_skid_limit, 'qca9377 hw1.1 ast_skid_limit');
  Same(TargetWdsEntries, AthTable_ath10k_hw_params_list_12_num_wds_entries, 'qca9377 hw1.1 num_wds_entries');
  Same(TargetAstSkidLimit, AthTable_ath10k_hw_params_list_7_ast_skid_limit, 'qca6174 hw3.2 ast_skid_limit');
  Same(TargetWdsEntries, AthTable_ath10k_hw_params_list_7_num_wds_entries, 'qca6174 hw3.2 num_wds_entries');
  Same(TargetDecapNativeWifi, AthValue_ATH10K_HW_TXRX_NATIVE_WIFI,
      'ar->wmi.rx_decap_mode (ATH10K_HW_TXRX_NATIVE_WIFI)');
end;

var
  WmiBuffer: array[0..4095] of Byte;

{ The structure at Position: its wmi_tlv header (len at 0, tag at 2) holds
  Linux's tag and sizeof; the value's offset; Position moves past it. }
function TlvAt(var Position: Integer; Tag, Size: Int64; const Name: AnsiString): Integer;
begin
  Same(Le16At(@WmiBuffer[0], Position + AthAt_wmi_tlv_len), Size, Name + ' tlv len');
  Same(Le16At(@WmiBuffer[0], Position + AthAt_wmi_tlv_tag), Tag, Name + ' tlv tag');
  Result := Position + AthAt_wmi_tlv_value;
  Position := Result + Size;
end;

function TestAddress(Seed: Byte): TWmiAddress;
var
  Index: Integer;
begin
  for Index := 0 to 5 do
    Result[Index] := Seed + Index;
end;

procedure SameAddress(Offset: Integer; Seed: Byte; const Name: AnsiString);
var
  Index: Integer;
  Good: Boolean;
begin
  Good := True;
  for Index := 0 to 5 do
    if WmiBuffer[Offset + Index] <> Seed + Index then
      Good := False;
  Same(Ord(Good), 1, Name + ' (the address, wmi_mac_addr)');
end;

procedure TestWmiFixedCommands;
var
  Length, Position, Value: Integer;
begin
  Same(TlvHeaderBytes, AthSize_wmi_tlv, 'sizeof(struct wmi_tlv)');
  Same(ResourceConfigBytes, AthSize_wmi_tlv_resource_config, 'sizeof(struct wmi_tlv_resource_config)');

  FillChar(WmiBuffer, SizeOf(WmiBuffer), $CC);
  Length := BuildPdevSetParameter(@WmiBuffer[0], $1111, $2222);
  Position := 0;
  Value := TlvAt(Position, AthValue_WMI_TLV_TAG_STRUCT_PDEV_SET_PARAM_CMD, AthSize_wmi_tlv_pdev_set_param_cmd,
    'pdev_set_param');
  Same(Length, Position, 'pdev_set_param length');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_pdev_set_param_cmd_pdev_id), 0, 'pdev_set_param.pdev_id');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_pdev_set_param_cmd_param_id), $1111, 'pdev_set_param.param_id');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_pdev_set_param_cmd_param_value), $2222,
    'pdev_set_param.param_value');

  FillChar(WmiBuffer, SizeOf(WmiBuffer), $CC);
  Length := BuildPdevSetRegulatoryDomain(@WmiBuffer[0], $11, $22, $33, $44, $55);
  Position := 0;
  Value := TlvAt(Position, AthValue_WMI_TLV_TAG_STRUCT_PDEV_SET_REGDOMAIN_CMD, AthSize_wmi_tlv_pdev_set_rd_cmd,
    'pdev_set_rd');
  Same(Length, Position, 'pdev_set_rd length');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_pdev_set_rd_cmd_pdev_id), 0, 'pdev_set_rd.pdev_id');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_pdev_set_rd_cmd_regd), $11, 'pdev_set_rd.regd');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_pdev_set_rd_cmd_regd_2ghz), $22, 'pdev_set_rd.regd_2ghz');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_pdev_set_rd_cmd_regd_5ghz), $33, 'pdev_set_rd.regd_5ghz');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_pdev_set_rd_cmd_conform_limit_2ghz), $44,
    'pdev_set_rd.conform_limit_2ghz');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_pdev_set_rd_cmd_conform_limit_5ghz), $55,
    'pdev_set_rd.conform_limit_5ghz');

  FillChar(WmiBuffer, SizeOf(WmiBuffer), $CC);
  Length := BuildVdevCreate(@WmiBuffer[0], 3, 2, 1, TestAddress($40));
  Position := 0;
  Value := TlvAt(Position, AthValue_WMI_TLV_TAG_STRUCT_VDEV_CREATE_CMD, AthSize_wmi_vdev_create_cmd, 'vdev_create');
  Same(Length, Position, 'vdev_create length');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_vdev_create_cmd_vdev_id), 3, 'vdev_create.vdev_id');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_vdev_create_cmd_vdev_type), 2, 'vdev_create.vdev_type');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_vdev_create_cmd_vdev_subtype), 1, 'vdev_create.vdev_subtype');
  SameAddress(Value + AthAt_wmi_vdev_create_cmd_vdev_macaddr, $40, 'vdev_create.vdev_macaddr');

  FillChar(WmiBuffer, SizeOf(WmiBuffer), $CC);
  Length := BuildVdevId(@WmiBuffer[0], TagVdevDelete, 7);
  Position := 0;
  Value := TlvAt(Position, AthValue_WMI_TLV_TAG_STRUCT_VDEV_DELETE_CMD, AthSize_wmi_vdev_delete_cmd, 'vdev_delete');
  Same(Length, Position, 'vdev_delete length');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_vdev_delete_cmd_vdev_id), 7, 'vdev_delete.vdev_id');

  FillChar(WmiBuffer, SizeOf(WmiBuffer), $CC);
  Length := BuildVdevUp(@WmiBuffer[0], 2, $77, TestAddress($50));
  Position := 0;
  Value := TlvAt(Position, AthValue_WMI_TLV_TAG_STRUCT_VDEV_UP_CMD, AthSize_wmi_vdev_up_cmd, 'vdev_up');
  Same(Length, Position, 'vdev_up length');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_vdev_up_cmd_vdev_id), 2, 'vdev_up.vdev_id');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_vdev_up_cmd_vdev_assoc_id), $77, 'vdev_up.vdev_assoc_id');
  SameAddress(Value + AthAt_wmi_vdev_up_cmd_vdev_bssid, $50, 'vdev_up.vdev_bssid');

  FillChar(WmiBuffer, SizeOf(WmiBuffer), $CC);
  Length := BuildVdevSetParameter(@WmiBuffer[0], 1, $33, $44);
  Position := 0;
  Value := TlvAt(Position, AthValue_WMI_TLV_TAG_STRUCT_VDEV_SET_PARAM_CMD, AthSize_wmi_vdev_set_param_cmd,
    'vdev_set_param');
  Same(Length, Position, 'vdev_set_param length');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_vdev_set_param_cmd_vdev_id), 1, 'vdev_set_param.vdev_id');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_vdev_set_param_cmd_param_id), $33, 'vdev_set_param.param_id');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_vdev_set_param_cmd_param_value), $44, 'vdev_set_param.param_value');

  FillChar(WmiBuffer, SizeOf(WmiBuffer), $CC);
  Length := BuildStopScan(@WmiBuffer[0], 5, 6, 7);
  Position := 0;
  Value := TlvAt(Position, AthValue_WMI_TLV_TAG_STRUCT_STOP_SCAN_CMD, AthSize_wmi_stop_scan_cmd, 'stop_scan');
  Same(Length, Position, 'stop_scan length');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_stop_scan_cmd_scan_req_id),
      5 or AthValue_WMI_HOST_SCAN_REQUESTOR_ID_PREFIX,
    'stop_scan.scan_req_id');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_stop_scan_cmd_scan_id), 6 or AthValue_WMI_HOST_SCAN_REQ_ID_PREFIX,
    'stop_scan.scan_id');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_stop_scan_cmd_req_type), AthValue_WMI_SCAN_STOP_ONE,
      'stop_scan.req_type');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_stop_scan_cmd_vdev_id), 7, 'stop_scan.vdev_id');

  FillChar(WmiBuffer, SizeOf(WmiBuffer), $CC);
  Length := BuildEcho(@WmiBuffer[0], AthValue_ATH10K_WMI_BARRIER_ECHO_ID);
  Position := 0;
  Value := TlvAt(Position, AthValue_WMI_TLV_TAG_STRUCT_ECHO_CMD, AthSize_wmi_echo_cmd, 'echo');
  Same(Length, Position, 'echo length');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_echo_cmd_value), AthValue_ATH10K_WMI_BARRIER_ECHO_ID, 'echo.value');

  FillChar(WmiBuffer, SizeOf(WmiBuffer), $CC);
  Length := BuildScanProbeRequestOui(@WmiBuffer[0], $123456);
  Position := 0;
  Value := TlvAt(Position, AthValue_WMI_TLV_TAG_STRUCT_SCAN_PROB_REQ_OUI_CMD, AthSize_wmi_scan_prob_req_oui_cmd,
    'scan_prob_req_oui');
  Same(Length, Position, 'scan_prob_req_oui length');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_scan_prob_req_oui_cmd_prob_req_oui), $123456,
    'scan_prob_req_oui.prob_req_oui');

  FillChar(WmiBuffer, SizeOf(WmiBuffer), $CC);
  Length := BuildAdaptiveOcs(@WmiBuffer[0], True);
  Position := 0;
  Value := TlvAt(Position, AthValue_WMI_TLV_TAG_STRUCT_RESMGR_ADAPTIVE_OCS_CMD, AthSize_wmi_tlv_adaptive_qcs,
    'adaptive_qcs');
  Same(Length, Position, 'adaptive_qcs length');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_adaptive_qcs_enable), 1, 'adaptive_qcs.enable');

  FillChar(WmiBuffer, SizeOf(WmiBuffer), $CC);
  Length := BuildPdevSetQuietMode(@WmiBuffer[0], $11, $22, $33, 1);
  Position := 0;
  Value := TlvAt(Position, AthValue_WMI_TLV_TAG_STRUCT_PDEV_SET_QUIET_CMD, AthSize_wmi_tlv_set_quiet_cmd, 'set_quiet');
  Same(Length, Position, 'set_quiet length');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_set_quiet_cmd_vdev_id), 0, 'set_quiet.vdev_id');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_set_quiet_cmd_period), $11, 'set_quiet.period');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_set_quiet_cmd_duration), $22, 'set_quiet.duration');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_set_quiet_cmd_next_start), $33, 'set_quiet.next_start');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_set_quiet_cmd_enabled), 1, 'set_quiet.enabled');

  FillChar(WmiBuffer, SizeOf(WmiBuffer), $CC);
  Length := BuildPdevSuspend(@WmiBuffer[0], 2);
  Position := 0;
  Value := TlvAt(Position, AthValue_WMI_TLV_TAG_STRUCT_PDEV_SUSPEND_CMD, AthSize_wmi_tlv_pdev_suspend, 'pdev_suspend');
  Same(Length, Position, 'pdev_suspend length');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_pdev_suspend_pdev_id), 0, 'pdev_suspend.pdev_id');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_pdev_suspend_opt), 2, 'pdev_suspend.opt');

  FillChar(WmiBuffer, SizeOf(WmiBuffer), $CC);
  Length := BuildPdevResume(@WmiBuffer[0]);
  Position := 0;
  Value := TlvAt(Position, AthValue_WMI_TLV_TAG_STRUCT_PDEV_RESUME_CMD, AthSize_wmi_tlv_resume_cmd, 'pdev_resume');
  Same(Length, Position, 'pdev_resume length');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_resume_cmd_reserved), 0, 'pdev_resume.reserved');
end;

procedure TestWmiPeerCommands;
var
  Length, Position, Value: Integer;
  Key: TWmiKeyParameters;
  Wmm: TWmiWmmParameters;
  Category: Integer;
begin
  FillChar(WmiBuffer, SizeOf(WmiBuffer), $CC);
  Length := BuildPeerCreate(@WmiBuffer[0], 3, TestAddress($60), 0);
  Position := 0;
  Value := TlvAt(Position, AthValue_WMI_TLV_TAG_STRUCT_PEER_CREATE_CMD, AthSize_wmi_tlv_peer_create_cmd, 'peer_create');
  Same(Length, Position, 'peer_create length');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_peer_create_cmd_vdev_id), 3, 'peer_create.vdev_id');
  SameAddress(Value + AthAt_wmi_tlv_peer_create_cmd_peer_addr, $60, 'peer_create.peer_addr');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_peer_create_cmd_peer_type), AthValue_WMI_TLV_PEER_TYPE_DEFAULT,
    'peer_create.peer_type');

  FillChar(WmiBuffer, SizeOf(WmiBuffer), $CC);
  Length := BuildPeerDelete(@WmiBuffer[0], 4, TestAddress($70));
  Position := 0;
  Value := TlvAt(Position, AthValue_WMI_TLV_TAG_STRUCT_PEER_DELETE_CMD, AthSize_wmi_peer_delete_cmd, 'peer_delete');
  Same(Length, Position, 'peer_delete length');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_peer_delete_cmd_vdev_id), 4, 'peer_delete.vdev_id');
  SameAddress(Value + AthAt_wmi_peer_delete_cmd_peer_macaddr, $70, 'peer_delete.peer_macaddr');

  FillChar(WmiBuffer, SizeOf(WmiBuffer), $CC);
  Length := BuildPeerFlushTids(@WmiBuffer[0], 5, TestAddress($80), $FFFF);
  Position := 0;
  Value := TlvAt(Position, AthValue_WMI_TLV_TAG_STRUCT_PEER_FLUSH_TIDS_CMD, AthSize_wmi_peer_flush_tids_cmd,
    'peer_flush_tids');
  Same(Length, Position, 'peer_flush_tids length');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_peer_flush_tids_cmd_vdev_id), 5, 'peer_flush_tids.vdev_id');
  SameAddress(Value + AthAt_wmi_peer_flush_tids_cmd_peer_macaddr, $80, 'peer_flush_tids.peer_macaddr');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_peer_flush_tids_cmd_peer_tid_bitmap), $FFFF,
    'peer_flush_tids.peer_tid_bitmap');

  FillChar(WmiBuffer, SizeOf(WmiBuffer), $CC);
  Length := BuildPeerSetParameter(@WmiBuffer[0], 6, TestAddress($90), $12, $34);
  Position := 0;
  Value := TlvAt(Position, AthValue_WMI_TLV_TAG_STRUCT_PEER_SET_PARAM_CMD, AthSize_wmi_peer_set_param_cmd,
    'peer_set_param');
  Same(Length, Position, 'peer_set_param length');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_peer_set_param_cmd_vdev_id), 6, 'peer_set_param.vdev_id');
  SameAddress(Value + AthAt_wmi_peer_set_param_cmd_peer_macaddr, $90, 'peer_set_param.peer_macaddr');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_peer_set_param_cmd_param_id), $12, 'peer_set_param.param_id');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_peer_set_param_cmd_param_value), $34, 'peer_set_param.param_value');

  FillChar(WmiBuffer, SizeOf(WmiBuffer), $CC);
  Length := BuildStaPowerSaveMode(@WmiBuffer[0], 1, 1);
  Position := 0;
  Value := TlvAt(Position, AthValue_WMI_TLV_TAG_STRUCT_STA_POWERSAVE_MODE_CMD, AthSize_wmi_sta_powersave_mode_cmd,
    'sta_powersave_mode');
  Same(Length, Position, 'sta_powersave_mode length');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_sta_powersave_mode_cmd_vdev_id), 1, 'sta_powersave_mode.vdev_id');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_sta_powersave_mode_cmd_sta_ps_mode), 1,
    'sta_powersave_mode.sta_ps_mode');

  FillChar(WmiBuffer, SizeOf(WmiBuffer), $CC);
  Length := BuildStaPowerSaveParameter(@WmiBuffer[0], 2, 3, 4);
  Position := 0;
  Value := TlvAt(Position, AthValue_WMI_TLV_TAG_STRUCT_STA_POWERSAVE_PARAM_CMD, AthSize_wmi_sta_powersave_param_cmd,
    'sta_powersave_param');
  Same(Length, Position, 'sta_powersave_param length');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_sta_powersave_param_cmd_vdev_id), 2, 'sta_powersave_param.vdev_id');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_sta_powersave_param_cmd_param_id), 3, 'sta_powersave_param.param_id');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_sta_powersave_param_cmd_param_value), 4,
    'sta_powersave_param.param_value');

  FillChar(WmiBuffer, SizeOf(WmiBuffer), $CC);
  Length := BuildStaKeepAlive(@WmiBuffer[0], 1, 1, AthValue_WMI_STA_KEEPALIVE_METHOD_NULL_FRAME, 30);
  Position := 0;
  Value := TlvAt(Position, AthValue_WMI_TLV_TAG_STRUCT_STA_KEEPALIVE_CMD, AthSize_wmi_tlv_sta_keepalive_cmd,
    'sta_keepalive');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_sta_keepalive_cmd_vdev_id), 1, 'sta_keepalive.vdev_id');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_sta_keepalive_cmd_enabled), 1, 'sta_keepalive.enabled');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_sta_keepalive_cmd_method),
      AthValue_WMI_STA_KEEPALIVE_METHOD_NULL_FRAME,
    'sta_keepalive.method');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_sta_keepalive_cmd_interval), 30, 'sta_keepalive.interval');
  Value := TlvAt(Position, AthValue_WMI_TLV_TAG_STRUCT_STA_KEEPALVE_ARP_RESPONSE, AthSize_wmi_sta_keepalive_arp_resp,
    'sta_keepalive arp_resp');
  Same(Length, Position, 'sta_keepalive length');

  FillChar(Key, SizeOf(Key), 0);
  Key.VdevId := 1;
  Key.KeyIndex := 2;
  Key.KeyFlags := AthValue_WMI_KEY_PAIRWISE;
  Key.Cipher := AthValue_WMI_TLV_CIPHER_AES_CCM;
  Key.KeyLength := 16;
  Key.TransmitMicLength := 0;
  Key.ReceiveMicLength := 0;
  Key.Address := TestAddress($A0);
  Key.HasKey := True;
  for Category := 0 to 15 do
    Key.Key[Category] := $D0 + Category;
  FillChar(WmiBuffer, SizeOf(WmiBuffer), $CC);
  Length := BuildVdevInstallKey(@WmiBuffer[0], Key);
  Position := 0;
  Value := TlvAt(Position, AthValue_WMI_TLV_TAG_STRUCT_VDEV_INSTALL_KEY_CMD, AthSize_wmi_vdev_install_key_cmd,
    'vdev_install_key');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_vdev_install_key_cmd_vdev_id), 1, 'vdev_install_key.vdev_id');
  SameAddress(Value + AthAt_wmi_vdev_install_key_cmd_peer_macaddr, $A0, 'vdev_install_key.peer_macaddr');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_vdev_install_key_cmd_key_idx), 2, 'vdev_install_key.key_idx');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_vdev_install_key_cmd_key_flags), AthValue_WMI_KEY_PAIRWISE,
    'vdev_install_key.key_flags');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_vdev_install_key_cmd_key_cipher), AthValue_WMI_TLV_CIPHER_AES_CCM,
    'vdev_install_key.key_cipher');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_vdev_install_key_cmd_key_rsc_counter), 0,
    'vdev_install_key.key_rsc_counter');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_vdev_install_key_cmd_key_len), 16, 'vdev_install_key.key_len');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_vdev_install_key_cmd_key_txmic_len), 0,
    'vdev_install_key.key_txmic_len');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_vdev_install_key_cmd_key_rxmic_len), 0,
    'vdev_install_key.key_rxmic_len');
  Value := TlvAt(Position, AthValue_WMI_TLV_TAG_ARRAY_BYTE, 16, 'vdev_install_key key_data');
  Same(WmiBuffer[Value], $D0, 'vdev_install_key key_data[0]');
  Same(WmiBuffer[Value + 15], $DF, 'vdev_install_key key_data[15]');
  Same(Length, Position, 'vdev_install_key length');

  for Category := 0 to 3 do
  begin
    Wmm[Category].ContentionWindowMinimum := Category * 16 + 1;
    Wmm[Category].ContentionWindowMaximum := Category * 16 + 2;
    Wmm[Category].Aifs := Category * 16 + 3;
    Wmm[Category].Txop := Category * 16 + 4;
    Wmm[Category].Acm := Category * 16 + 5;
    Wmm[Category].NoAck := Category * 16 + 6;
  end;
  FillChar(WmiBuffer, SizeOf(WmiBuffer), $CC);
  Length := BuildVdevSetWmm(@WmiBuffer[0], 2, Wmm);
  Position := 0;
  Value := TlvAt(Position, AthValue_WMI_TLV_TAG_STRUCT_VDEV_SET_WMM_PARAMS_CMD, AthSize_wmi_tlv_vdev_set_wmm_cmd,
    'vdev_set_wmm');
  Same(Length, Position, 'vdev_set_wmm length');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_vdev_set_wmm_cmd_vdev_id), 2, 'vdev_set_wmm.vdev_id');
  { vdev_wmm_params[4]: wmi_tlv_vdev_wmm_params, a zero dummy word and
    wmi_wmm_params (ath10k_wmi_set_wmm_param; no TLV header inside). }
  Same(AthSize_wmi_tlv_vdev_set_wmm_cmd, AthAt_wmi_tlv_vdev_set_wmm_cmd_vdev_wmm_params +
    4 * AthSize_wmi_tlv_vdev_wmm_params, 'sizeof(struct wmi_tlv_vdev_set_wmm_cmd)');
  for Category := 0 to 3 do
  begin
    Position := Value + AthAt_wmi_tlv_vdev_set_wmm_cmd_vdev_wmm_params + Category * AthSize_wmi_tlv_vdev_wmm_params;
    Same(Le32At(@WmiBuffer[0], Position + AthAt_wmi_tlv_vdev_wmm_params_dummy), 0, 'vdev_wmm_params.dummy');
    Position := Position + AthAt_wmi_tlv_vdev_wmm_params_params;
    Same(Le32At(@WmiBuffer[0], Position + AthAt_wmi_wmm_params_cwmin), Category * 16 + 1, 'wmm_params.cwmin');
    Same(Le32At(@WmiBuffer[0], Position + AthAt_wmi_wmm_params_cwmax), Category * 16 + 2, 'wmm_params.cwmax');
    Same(Le32At(@WmiBuffer[0], Position + AthAt_wmi_wmm_params_aifs), Category * 16 + 3, 'wmm_params.aifs');
    Same(Le32At(@WmiBuffer[0], Position + AthAt_wmi_wmm_params_txop), Category * 16 + 4, 'wmm_params.txop');
    Same(Le32At(@WmiBuffer[0], Position + AthAt_wmi_wmm_params_acm), Category * 16 + 5, 'wmm_params.acm');
    Same(Le32At(@WmiBuffer[0], Position + AthAt_wmi_wmm_params_no_ack), Category * 16 + 6, 'wmm_params.no_ack');
  end;

  FillChar(WmiBuffer, SizeOf(WmiBuffer), $CC);
  Length := BuildStaUapsdAutoTrigger(@WmiBuffer[0], 1, TestAddress($B0), 2, 5);
  Position := 0;
  Value := TlvAt(Position, AthValue_WMI_TLV_TAG_STRUCT_STA_UAPSD_AUTO_TRIG_CMD,
    AthSize_wmi_sta_uapsd_auto_trig_cmd_fixed_param, 'sta_uapsd_auto_trig');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_sta_uapsd_auto_trig_cmd_fixed_param_vdev_id), 1,
    'sta_uapsd_auto_trig.vdev_id');
  SameAddress(Value + AthAt_wmi_sta_uapsd_auto_trig_cmd_fixed_param_peer_macaddr, $B0,
    'sta_uapsd_auto_trig.peer_macaddr');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_sta_uapsd_auto_trig_cmd_fixed_param_num_ac), 1,
    'sta_uapsd_auto_trig.num_ac');
  Value := TlvAt(Position, AthValue_WMI_TLV_TAG_ARRAY_STRUCT, AthSize_wmi_tlv + AthSize_wmi_sta_uapsd_auto_trig_param,
    'sta_uapsd_auto_trig ac array');
  Position := Value;
  Value := TlvAt(Position, AthValue_WMI_TLV_TAG_STRUCT_STA_UAPSD_AUTO_TRIG_PARAM, AthSize_wmi_sta_uapsd_auto_trig_param,
    'sta_uapsd_auto_trig_param');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_sta_uapsd_auto_trig_param_wmm_ac), 2, 'uapsd_auto_trig_param.wmm_ac');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_sta_uapsd_auto_trig_param_user_priority), 5,
    'uapsd_auto_trig_param.user_priority');
  Same(Length, Position, 'sta_uapsd_auto_trig length');
end;

procedure TestWmiInit;
var
  Parameters: TWmiInitParameters;
  Length, Position, Value, Config, Chunks: Integer;
begin
  FillChar(Parameters, SizeOf(Parameters), 0);
  Parameters.RxFullReorder := True;
  Parameters.TransmitDataAckRssi := True;
  Parameters.ExtendedAddress := True;
  Parameters.ChunkCount := 2;
  Parameters.Chunks[0].RequestId := 1;
  Parameters.Chunks[0].Address := $0000000112345000;
  Parameters.Chunks[0].Length := $8000;
  Parameters.Chunks[1].RequestId := 2;
  Parameters.Chunks[1].Address := $00000000ABCDE000;
  Parameters.Chunks[1].Length := $1000;
  FillChar(WmiBuffer, SizeOf(WmiBuffer), $CC);
  Length := BuildInit(@WmiBuffer[0], Parameters);
  Position := 0;
  Value := TlvAt(Position, AthValue_WMI_TLV_TAG_STRUCT_INIT_CMD, AthSize_wmi_tlv_init_cmd, 'init');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_init_cmd_abi + AthAt_wmi_tlv_abi_version_abi_ver0),
      AthValue_WMI_TLV_ABI_VER0, 'init.abi.abi_ver0');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_init_cmd_abi + AthAt_wmi_tlv_abi_version_abi_ver1),
      AthValue_WMI_TLV_ABI_VER1, 'init.abi.abi_ver1');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_init_cmd_abi + AthAt_wmi_tlv_abi_version_abi_ver_ns0),
      AthValue_WMI_TLV_ABI_VER_NS0, 'init.abi.abi_ver_ns0');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_init_cmd_abi + AthAt_wmi_tlv_abi_version_abi_ver_ns1),
      AthValue_WMI_TLV_ABI_VER_NS1, 'init.abi.abi_ver_ns1');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_init_cmd_abi + AthAt_wmi_tlv_abi_version_abi_ver_ns2),
      AthValue_WMI_TLV_ABI_VER_NS2, 'init.abi.abi_ver_ns2');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_init_cmd_abi + AthAt_wmi_tlv_abi_version_abi_ver_ns3),
      AthValue_WMI_TLV_ABI_VER_NS3, 'init.abi.abi_ver_ns3');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_init_cmd_num_host_mem_chunks), 2, 'init.num_host_mem_chunks');
  Config := TlvAt(Position, AthValue_WMI_TLV_TAG_STRUCT_RESOURCE_CONFIG, AthSize_wmi_tlv_resource_config,
      'resource_config');
  { ath10k_wmi_tlv_op_gen_init for a QCA6174/QCA9377 (hw_params.num_peers 0) with WMI_SERVICE_RX_FULL_REORDER and
    WMI_SERVICE_TX_DATA_ACK_RSSI. }
  Same(Le32At(@WmiBuffer[0], Config + AthAt_wmi_tlv_resource_config_num_vdevs), AthValue_TARGET_TLV_NUM_VDEVS,
    'resource_config.num_vdevs');
  Same(Le32At(@WmiBuffer[0], Config + AthAt_wmi_tlv_resource_config_num_peers), AthValue_TARGET_TLV_NUM_PEERS,
    'resource_config.num_peers');
  Same(Le32At(@WmiBuffer[0], Config + AthAt_wmi_tlv_resource_config_num_offload_peers), AthValue_TARGET_TLV_NUM_VDEVS,
    'resource_config.num_offload_peers');
  Same(Le32At(@WmiBuffer[0], Config + AthAt_wmi_tlv_resource_config_num_offload_reorder_bufs),
      AthValue_TARGET_TLV_NUM_VDEVS,
    'resource_config.num_offload_reorder_bufs');
  Same(Le32At(@WmiBuffer[0], Config + AthAt_wmi_tlv_resource_config_num_peer_keys), 2,
    'resource_config.num_peer_keys');
  Same(Le32At(@WmiBuffer[0], Config + AthAt_wmi_tlv_resource_config_num_tids), AthValue_TARGET_TLV_NUM_TIDS,
    'resource_config.num_tids');
  Same(Le32At(@WmiBuffer[0], Config + AthAt_wmi_tlv_resource_config_ast_skid_limit),
      AthTable_ath10k_hw_params_list_12_ast_skid_limit,
    'resource_config.ast_skid_limit');
  Same(Le32At(@WmiBuffer[0], Config + AthAt_wmi_tlv_resource_config_tx_chain_mask), $7,
    'resource_config.tx_chain_mask');
  Same(Le32At(@WmiBuffer[0], Config + AthAt_wmi_tlv_resource_config_rx_chain_mask), $7,
    'resource_config.rx_chain_mask');
  Same(Le32At(@WmiBuffer[0], Config + AthAt_wmi_tlv_resource_config_rx_timeout_pri), $64,
    'resource_config.rx_timeout_pri');
  Same(Le32At(@WmiBuffer[0], Config + AthAt_wmi_tlv_resource_config_rx_timeout_pri + 4), $64,
    'resource_config.rx_timeout_pri[1]');
  Same(Le32At(@WmiBuffer[0], Config + AthAt_wmi_tlv_resource_config_rx_timeout_pri + 8), $64,
    'resource_config.rx_timeout_pri[2]');
  Same(Le32At(@WmiBuffer[0], Config + AthAt_wmi_tlv_resource_config_rx_timeout_pri + 12), $28,
    'resource_config.rx_timeout_pri[3]');
  Same(Le32At(@WmiBuffer[0], Config + AthAt_wmi_tlv_resource_config_rx_decap_mode), AthValue_ATH10K_HW_TXRX_NATIVE_WIFI,
    'resource_config.rx_decap_mode');
  Same(Le32At(@WmiBuffer[0], Config + AthAt_wmi_tlv_resource_config_scan_max_pending_reqs), 4,
    'resource_config.scan_max_pending_reqs');
  Same(Le32At(@WmiBuffer[0], Config + AthAt_wmi_tlv_resource_config_bmiss_offload_max_vdev),
      AthValue_TARGET_TLV_NUM_VDEVS,
    'resource_config.bmiss_offload_max_vdev');
  Same(Le32At(@WmiBuffer[0], Config + AthAt_wmi_tlv_resource_config_roam_offload_max_vdev),
      AthValue_TARGET_TLV_NUM_VDEVS,
    'resource_config.roam_offload_max_vdev');
  Same(Le32At(@WmiBuffer[0], Config + AthAt_wmi_tlv_resource_config_roam_offload_max_ap_profiles), 8,
    'resource_config.roam_offload_max_ap_profiles');
  Same(Le32At(@WmiBuffer[0], Config + AthAt_wmi_tlv_resource_config_num_mcast_groups), 0,
    'resource_config.num_mcast_groups');
  Same(Le32At(@WmiBuffer[0], Config + AthAt_wmi_tlv_resource_config_num_mcast_table_elems), 0,
    'resource_config.num_mcast_table_elems');
  Same(Le32At(@WmiBuffer[0], Config + AthAt_wmi_tlv_resource_config_mcast2ucast_mode), 0,
    'resource_config.mcast2ucast_mode');
  Same(Le32At(@WmiBuffer[0], Config + AthAt_wmi_tlv_resource_config_tx_dbg_log_size), $400,
    'resource_config.tx_dbg_log_size');
  Same(Le32At(@WmiBuffer[0], Config + AthAt_wmi_tlv_resource_config_num_wds_entries),
      AthTable_ath10k_hw_params_list_12_num_wds_entries,
    'resource_config.num_wds_entries');
  Same(Le32At(@WmiBuffer[0], Config + AthAt_wmi_tlv_resource_config_dma_burst_size), 0,
    'resource_config.dma_burst_size');
  Same(Le32At(@WmiBuffer[0], Config + AthAt_wmi_tlv_resource_config_mac_aggr_delim), 0,
    'resource_config.mac_aggr_delim');
  Same(Le32At(@WmiBuffer[0], Config + AthAt_wmi_tlv_resource_config_rx_skip_defrag_timeout_dup_detection_check), 0,
    'resource_config.rx_skip_defrag_timeout_dup_detection_check');
  Same(Le32At(@WmiBuffer[0], Config + AthAt_wmi_tlv_resource_config_vow_config), 0,
    'resource_config.vow_config');
  Same(Le32At(@WmiBuffer[0], Config + AthAt_wmi_tlv_resource_config_gtk_offload_max_vdev), 2,
    'resource_config.gtk_offload_max_vdev');
  Same(Le32At(@WmiBuffer[0], Config + AthAt_wmi_tlv_resource_config_num_msdu_desc), AthValue_TARGET_TLV_NUM_MSDU_DESC,
    'resource_config.num_msdu_desc');
  Same(Le32At(@WmiBuffer[0], Config + AthAt_wmi_tlv_resource_config_max_frag_entries), 2,
    'resource_config.max_frag_entries');
  Same(Le32At(@WmiBuffer[0], Config + AthAt_wmi_tlv_resource_config_num_tdls_vdevs), AthValue_TARGET_TLV_NUM_TDLS_VDEVS,
    'resource_config.num_tdls_vdevs');
  Same(Le32At(@WmiBuffer[0], Config + AthAt_wmi_tlv_resource_config_num_tdls_conn_table_entries), $20,
    'resource_config.num_tdls_conn_table_entries');
  Same(Le32At(@WmiBuffer[0], Config + AthAt_wmi_tlv_resource_config_beacon_tx_offload_max_vdev), 2,
    'resource_config.beacon_tx_offload_max_vdev');
  Same(Le32At(@WmiBuffer[0], Config + AthAt_wmi_tlv_resource_config_num_multicast_filter_entries), 5,
    'resource_config.num_multicast_filter_entries');
  Same(Le32At(@WmiBuffer[0], Config + AthAt_wmi_tlv_resource_config_num_wow_filters),
      AthValue_TARGET_TLV_NUM_WOW_PATTERNS,
    'resource_config.num_wow_filters');
  Same(Le32At(@WmiBuffer[0], Config + AthAt_wmi_tlv_resource_config_num_keep_alive_pattern), 6,
    'resource_config.num_keep_alive_pattern');
  Same(Le32At(@WmiBuffer[0], Config + AthAt_wmi_tlv_resource_config_keep_alive_pattern_size), 0,
    'resource_config.keep_alive_pattern_size');
  Same(Le32At(@WmiBuffer[0], Config + AthAt_wmi_tlv_resource_config_max_tdls_concurrent_sleep_sta), 1,
    'resource_config.max_tdls_concurrent_sleep_sta');
  Same(Le32At(@WmiBuffer[0], Config + AthAt_wmi_tlv_resource_config_max_tdls_concurrent_buffer_sta), 1,
    'resource_config.max_tdls_concurrent_buffer_sta');
  Same(Le32At(@WmiBuffer[0], Config + AthAt_wmi_tlv_resource_config_wmi_send_separate), 0,
    'resource_config.wmi_send_separate');
  Same(Le32At(@WmiBuffer[0], Config + AthAt_wmi_tlv_resource_config_num_ocb_vdevs), 0,
    'resource_config.num_ocb_vdevs');
  Same(Le32At(@WmiBuffer[0], Config + AthAt_wmi_tlv_resource_config_num_ocb_channels), 0,
    'resource_config.num_ocb_channels');
  Same(Le32At(@WmiBuffer[0], Config + AthAt_wmi_tlv_resource_config_num_ocb_schedules), 0,
    'resource_config.num_ocb_schedules');
  Same(Le32At(@WmiBuffer[0], Config + AthAt_wmi_tlv_resource_config_host_capab),
      AthValue_WMI_TLV_FLAG_MGMT_BUNDLE_TX_COMPL or AthValue_WMI_RSRC_CFG_FLAG_TX_ACK_RSSI,
    'resource_config.host_capab');
  Chunks := TlvAt(Position, AthValue_WMI_TLV_TAG_ARRAY_STRUCT, 2 * (AthSize_wmi_tlv + AthSize_host_memory_chunk_tlv),
    'host_mem_chunks array');
  Position := Chunks;
  Value := TlvAt(Position, AthValue_WMI_TLV_TAG_STRUCT_WLAN_HOST_MEMORY_CHUNK, AthSize_host_memory_chunk_tlv,
      'chunk 0');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_host_memory_chunk_tlv_req_id), 1, 'chunk.req_id');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_host_memory_chunk_tlv_ptr), $12345000, 'chunk.ptr');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_host_memory_chunk_tlv_size), $8000, 'chunk.size');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_host_memory_chunk_tlv_ptr_high), 1,
      'chunk.ptr_high (WMI_SERVICE_SUPPORT_EXTEND_ADDRESS)');
  Value := TlvAt(Position, AthValue_WMI_TLV_TAG_STRUCT_WLAN_HOST_MEMORY_CHUNK, AthSize_host_memory_chunk_tlv,
      'chunk 1');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_host_memory_chunk_tlv_req_id), 2, 'chunk 1 req_id');
  Same(Length, Position, 'init length');
end;

procedure SameChannel(Value: Integer; const Name: AnsiString);
begin
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_channel_mhz), 5180, Name + '.mhz');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_channel_band_center_freq1), 5210, Name + '.band_center_freq1');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_channel_band_center_freq2), 0, Name + '.band_center_freq2');
  { mode in the flags word's low byte (the unions of struct wmi_channel). }
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_channel_flags), AthValue_MODE_11AC_VHT80 or
    AthValue_WMI_CHAN_FLAG_PASSIVE or AthValue_WMI_CHAN_FLAG_ALLOW_HT or AthValue_WMI_CHAN_FLAG_ALLOW_VHT or
    AthValue_WMI_CHAN_FLAG_DFS, Name + '.flags and mode');
  Same(WmiBuffer[Value + AthAt_wmi_channel_min_power], 0, Name + '.min_power');
  Same(WmiBuffer[Value + AthAt_wmi_channel_max_power], 46, Name + '.max_power');
  Same(WmiBuffer[Value + AthAt_wmi_channel_reg_power], 47, Name + '.reg_power');
  Same(WmiBuffer[Value + AthAt_wmi_channel_reg_classid], 0, Name + '.reg_classid');
  Same(WmiBuffer[Value + AthAt_wmi_channel_antenna_max], 3, Name + '.antenna_max');
  Same(WmiBuffer[Value + AthAt_wmi_channel_max_tx_power], 46, Name + '.max_tx_power');
end;

function TestChannel: TWmiChannel;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.Frequency := 5180;
  Result.CenterFrequency1 := 5210;
  Result.Mode := AthValue_MODE_11AC_VHT80;
  Result.Passive := True;
  Result.AllowHt := True;
  Result.AllowVht := True;
  Result.Radar := True;
  Result.MaximumPower := 46;
  Result.MaximumRegulatoryPower := 47;
  Result.MaximumAntennaGain := 3;
end;

procedure TestWmiScanAndVdevStart;
var
  Length, Position, Value, Common, Index: Integer;
  Scan: TWmiScanParameters;
  Channels: array[0..1] of TWmiChannel;
begin
  Same(AthSize_wmi_channel, 24, 'sizeof(struct wmi_channel)');
  InitializeScanParameters(Scan);
  Same(Scan.ScanRequestId, 1, 'ath10k_wmi_start_scan_init scan_req_id');
  Same(Scan.Priority, AthValue_WMI_SCAN_PRIORITY_LOW, 'ath10k_wmi_start_scan_init scan_priority');
  Same(Scan.DwellActive, 50, 'ath10k_wmi_start_scan_init dwell_time_active');
  Same(Scan.DwellPassive, 150, 'ath10k_wmi_start_scan_init dwell_time_passive');
  Same(Scan.MinimumRest, 50, 'ath10k_wmi_start_scan_init min_rest_time');
  Same(Scan.MaximumRest, 500, 'ath10k_wmi_start_scan_init max_rest_time');
  Same(Scan.MaximumScanTime, 20000, 'ath10k_wmi_start_scan_init max_scan_time');
  Same(Scan.ProbeDelay, 5, 'ath10k_wmi_start_scan_init probe_delay');
  Same(Scan.NotifyEvents, AthValue_WMI_SCAN_EVENT_STARTED or AthValue_WMI_SCAN_EVENT_COMPLETED or
    AthValue_WMI_SCAN_EVENT_BSS_CHANNEL or AthValue_WMI_SCAN_EVENT_FOREIGN_CHANNEL or
    AthValue_WMI_SCAN_EVENT_FOREIGN_CHANNEL_EXIT or AthValue_WMI_SCAN_EVENT_DEQUEUED,
    'ath10k_wmi_start_scan_init notify_scan_events');
  Same(Scan.ControlFlags, AthValue_WMI_SCAN_CHAN_STAT_EVENT, 'ath10k_wmi_start_scan_init scan_ctrl_flags');
  Same(Scan.BssidCount, 1, 'ath10k_wmi_start_scan_init n_bssids');

  Scan.ScanId := 0;
  Scan.VdevId := 1;
  Scan.ChannelCount := 2;
  Scan.Channels[0] := 2412;
  Scan.Channels[1] := 5180;
  Scan.SsidCount := 1;
  Scan.SsidLengths[0] := 4;
  Move(PAnsiChar('home')^, Scan.Ssids[0][0], 4);
  Scan.ElementsLength := 5;
  for Index := 0 to 4 do
    Scan.Elements[Index] := $E0 + Index;
  FillChar(WmiBuffer, SizeOf(WmiBuffer), $CC);
  Length := BuildStartScan(@WmiBuffer[0], Scan);
  Position := 0;
  Value := TlvAt(Position, AthValue_WMI_TLV_TAG_STRUCT_START_SCAN_CMD, AthSize_wmi_tlv_start_scan_cmd, 'start_scan');
  Common := Value + AthAt_wmi_tlv_start_scan_cmd_common;
  Same(Le32At(@WmiBuffer[0], Common + AthAt_wmi_start_scan_common_scan_id), AthValue_WMI_HOST_SCAN_REQ_ID_PREFIX,
    'start_scan.common.scan_id');
  Same(Le32At(@WmiBuffer[0], Common + AthAt_wmi_start_scan_common_scan_req_id), 1 or
    AthValue_WMI_HOST_SCAN_REQUESTOR_ID_PREFIX, 'start_scan.common.scan_req_id');
  Same(Le32At(@WmiBuffer[0], Common + AthAt_wmi_start_scan_common_vdev_id), 1, 'start_scan.common.vdev_id');
  Same(Le32At(@WmiBuffer[0], Common + AthAt_wmi_start_scan_common_scan_priority), AthValue_WMI_SCAN_PRIORITY_LOW,
    'start_scan.common.scan_priority');
  Same(Le32At(@WmiBuffer[0], Common + AthAt_wmi_start_scan_common_notify_scan_events), Scan.NotifyEvents,
    'start_scan.common.notify_scan_events');
  Same(Le32At(@WmiBuffer[0], Common + AthAt_wmi_start_scan_common_dwell_time_active), 50,
    'start_scan.common.dwell_time_active');
  Same(Le32At(@WmiBuffer[0], Common + AthAt_wmi_start_scan_common_dwell_time_passive), 150,
    'start_scan.common.dwell_time_passive');
  Same(Le32At(@WmiBuffer[0], Common + AthAt_wmi_start_scan_common_min_rest_time), 50,
      'start_scan.common.min_rest_time');
  Same(Le32At(@WmiBuffer[0], Common + AthAt_wmi_start_scan_common_max_rest_time), 500,
    'start_scan.common.max_rest_time');
  Same(Le32At(@WmiBuffer[0], Common + AthAt_wmi_start_scan_common_repeat_probe_time), 0,
    'start_scan.common.repeat_probe_time');
  Same(Le32At(@WmiBuffer[0], Common + AthAt_wmi_start_scan_common_probe_spacing_time), 0,
    'start_scan.common.probe_spacing_time');
  Same(Le32At(@WmiBuffer[0], Common + AthAt_wmi_start_scan_common_idle_time), 0, 'start_scan.common.idle_time');
  Same(Le32At(@WmiBuffer[0], Common + AthAt_wmi_start_scan_common_max_scan_time), 20000,
    'start_scan.common.max_scan_time');
  Same(Le32At(@WmiBuffer[0], Common + AthAt_wmi_start_scan_common_probe_delay), 5, 'start_scan.common.probe_delay');
  { ath10k_wmi_tlv_op_gen_start_scan flips WMI_SCAN_FILTER_PROBE_REQ. }
  Same(Le32At(@WmiBuffer[0], Common + AthAt_wmi_start_scan_common_scan_ctrl_flags),
      AthValue_WMI_SCAN_CHAN_STAT_EVENT xor
    AthValue_WMI_SCAN_FILTER_PROBE_REQ, 'start_scan.common.scan_ctrl_flags');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_start_scan_cmd_burst_duration_ms), 0,
      'start_scan.burst_duration_ms');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_start_scan_cmd_num_channels), 2, 'start_scan.num_channels');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_start_scan_cmd_num_bssids), 1, 'start_scan.num_bssids');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_start_scan_cmd_num_ssids), 1, 'start_scan.num_ssids');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_start_scan_cmd_ie_len), 5, 'start_scan.ie_len');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_start_scan_cmd_num_probes), 3, 'start_scan.num_probes');
  Value := TlvAt(Position, AthValue_WMI_TLV_TAG_ARRAY_UINT32, 2 * 4, 'start_scan channels');
  Same(Le32At(@WmiBuffer[0], Value + 4), 5180, 'start_scan channels[1]');
  Value := TlvAt(Position, AthValue_WMI_TLV_TAG_ARRAY_FIXED_STRUCT, AthSize_wmi_ssid, 'start_scan ssids');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_ssid_ssid_len), 4, 'wmi_ssid.ssid_len');
  Same(WmiBuffer[Value + AthAt_wmi_ssid_ssid], Ord('h'), 'wmi_ssid.ssid');
  Value := TlvAt(Position, AthValue_WMI_TLV_TAG_ARRAY_FIXED_STRUCT, AthSize_wmi_mac_addr, 'start_scan bssids');
  Same(WmiBuffer[Value], $FF, 'start_scan bssids[0]');
  Value := TlvAt(Position, AthValue_WMI_TLV_TAG_ARRAY_BYTE, 8, 'start_scan ie (roundup(ie_len, 4))');
  Same(WmiBuffer[Value + 4], $E4, 'start_scan ie[4]');
  Same(Length, Position, 'start_scan length');

  Channels[0] := TestChannel;
  Channels[1] := TestChannel;
  FillChar(WmiBuffer, SizeOf(WmiBuffer), $CC);
  Length := BuildScanChannelList(@WmiBuffer[0], Channels, 2);
  Position := 0;
  Value := TlvAt(Position, AthValue_WMI_TLV_TAG_STRUCT_SCAN_CHAN_LIST_CMD, AthSize_wmi_tlv_scan_chan_list_cmd,
    'scan_chan_list');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_scan_chan_list_cmd_num_scan_chans), 2,
      'scan_chan_list.num_scan_chans');
  Value := TlvAt(Position, AthValue_WMI_TLV_TAG_ARRAY_STRUCT, 2 * (AthSize_wmi_tlv + AthSize_wmi_channel),
    'scan_chan_list channels');
  Position := Value;
  SameChannel(TlvAt(Position, AthValue_WMI_TLV_TAG_STRUCT_CHANNEL, AthSize_wmi_channel, 'chan_list[0]'),
      'chan_list[0]');
  SameChannel(TlvAt(Position, AthValue_WMI_TLV_TAG_STRUCT_CHANNEL, AthSize_wmi_channel, 'chan_list[1]'),
      'chan_list[1]');
  Same(Length, Position, 'scan_chan_list length');

  FillChar(WmiBuffer, SizeOf(WmiBuffer), $CC);
  Length := BuildVdevStart(@WmiBuffer[0], 1, 100, 3, True, TestChannel);
  Position := 0;
  Value := TlvAt(Position, AthValue_WMI_TLV_TAG_STRUCT_VDEV_START_REQUEST_CMD, AthSize_wmi_tlv_vdev_start_cmd,
    'vdev_start');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_vdev_start_cmd_vdev_id), 1, 'vdev_start.vdev_id');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_vdev_start_cmd_requestor_id), 0, 'vdev_start.requestor_id');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_vdev_start_cmd_bcn_intval), 100, 'vdev_start.bcn_intval');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_vdev_start_cmd_dtim_period), 3, 'vdev_start.dtim_period');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_vdev_start_cmd_flags), AthValue_WMI_VDEV_START_PMF_ENABLED,
    'vdev_start.flags');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_vdev_start_cmd_ssid), 0, 'vdev_start.ssid.ssid_len (a station)');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_vdev_start_cmd_bcn_tx_rate), 0, 'vdev_start.bcn_tx_rate');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_vdev_start_cmd_bcn_tx_power), 0, 'vdev_start.bcn_tx_power');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_vdev_start_cmd_num_noa_descr), 0, 'vdev_start.num_noa_descr');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_vdev_start_cmd_disable_hw_ack), 0, 'vdev_start.disable_hw_ack');
  SameChannel(TlvAt(Position, AthValue_WMI_TLV_TAG_STRUCT_CHANNEL, AthSize_wmi_channel, 'vdev_start channel'),
    'vdev_start channel');
  TlvAt(Position, AthValue_WMI_TLV_TAG_ARRAY_STRUCT, 0, 'vdev_start noa descriptors');
  Same(Length, Position, 'vdev_start length');
end;

procedure TestWmiAssociateAndManagement;
var
  Length, Position, Value, Index: Integer;
  Association: TWmiPeerAssociation;
  Frame: array[0..99] of Byte;
begin
  FillChar(Association, SizeOf(Association), 0);
  Association.Address := TestAddress($C0);
  Association.VdevId := 1;
  Association.Reassociation := False;
  Association.AssociationId := $C001;
  Association.Flags := $11;
  Association.Capabilities := $22;
  Association.ListenInterval := $33;
  Association.HtCapabilities := $44;
  Association.MaximumMpdu := $55;
  Association.MpduDensity := $66;
  Association.RateCapabilities := $77;
  Association.SpatialStreams := 1;
  Association.VhtCapabilities := $88;
  Association.PhyMode := AthValue_MODE_11AC_VHT80;
  Association.LegacyRateCount := 5;
  for Index := 0 to 4 do
    Association.LegacyRates[Index] := $10 + Index;
  Association.HtRateCount := 8;
  for Index := 0 to 7 do
    Association.HtRates[Index] := Index;
  Association.VhtReceiveMaximumRate := 433;
  Association.VhtReceiveMcsSet := $FFFE;
  Association.VhtTransmitMaximumRate := 434;
  Association.VhtTransmitMcsSet := $FFFD;
  FillChar(WmiBuffer, SizeOf(WmiBuffer), $CC);
  Length := BuildPeerAssociate(@WmiBuffer[0], Association);
  Position := 0;
  Value := TlvAt(Position, AthValue_WMI_TLV_TAG_STRUCT_PEER_ASSOC_COMPLETE_CMD, AthSize_wmi_tlv_peer_assoc_cmd,
    'peer_assoc');
  SameAddress(Value + AthAt_wmi_tlv_peer_assoc_cmd_mac_addr, $C0, 'peer_assoc.mac_addr');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_peer_assoc_cmd_vdev_id), 1, 'peer_assoc.vdev_id');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_peer_assoc_cmd_new_assoc), 1, 'peer_assoc.new_assoc');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_peer_assoc_cmd_assoc_id), $C001, 'peer_assoc.assoc_id');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_peer_assoc_cmd_flags), $11, 'peer_assoc.flags');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_peer_assoc_cmd_caps), $22, 'peer_assoc.caps');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_peer_assoc_cmd_listen_intval), $33, 'peer_assoc.listen_intval');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_peer_assoc_cmd_ht_caps), $44, 'peer_assoc.ht_caps');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_peer_assoc_cmd_max_mpdu), $55, 'peer_assoc.max_mpdu');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_peer_assoc_cmd_mpdu_density), $66, 'peer_assoc.mpdu_density');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_peer_assoc_cmd_rate_caps), $77, 'peer_assoc.rate_caps');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_peer_assoc_cmd_nss), 1, 'peer_assoc.nss');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_peer_assoc_cmd_vht_caps), $88, 'peer_assoc.vht_caps');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_peer_assoc_cmd_phy_mode), AthValue_MODE_11AC_VHT80,
    'peer_assoc.phy_mode');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_peer_assoc_cmd_ht_info), 0, 'peer_assoc.ht_info[0]');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_peer_assoc_cmd_num_legacy_rates), 5, 'peer_assoc.num_legacy_rates');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_peer_assoc_cmd_num_ht_rates), 8, 'peer_assoc.num_ht_rates');
  Value := TlvAt(Position, AthValue_WMI_TLV_TAG_ARRAY_BYTE, 8, 'peer_assoc legacy rates (roundup(5, 4))');
  Same(WmiBuffer[Value + 4], $14, 'peer_assoc legacy rates[4]');
  Value := TlvAt(Position, AthValue_WMI_TLV_TAG_ARRAY_BYTE, 8, 'peer_assoc ht rates');
  Same(WmiBuffer[Value + 7], 7, 'peer_assoc ht rates[7]');
  Value := TlvAt(Position, AthValue_WMI_TLV_TAG_STRUCT_VHT_RATE_SET, AthSize_wmi_vht_rate_set, 'peer_assoc vht_rate');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_vht_rate_set_rx_max_rate), 433, 'vht_rate_set.rx_max_rate');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_vht_rate_set_rx_mcs_set), $FFFE, 'vht_rate_set.rx_mcs_set');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_vht_rate_set_tx_max_rate), 434, 'vht_rate_set.tx_max_rate');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_vht_rate_set_tx_mcs_set), $FFFD, 'vht_rate_set.tx_mcs_set');
  Same(Length, Position, 'peer_assoc length');

  Same(ManagementFrameCopyBytes, AthValue_WMI_TLV_MGMT_TX_FRAME_MAX_LEN, 'WMI_TLV_MGMT_TX_FRAME_MAX_LEN');
  Same(WmiManagementTransmitSendCommand, AthValue_WMI_TLV_MGMT_TX_SEND_CMD, 'WMI_TLV_MGMT_TX_SEND_CMD');
  Same(TagManagementTransmitCommand, AthValue_WMI_TLV_TAG_STRUCT_MGMT_TX_CMD, 'WMI_TLV_TAG_STRUCT_MGMT_TX_CMD');
  Same(TagManagementTransmitBundle, AthValue_WMI_TLV_TAG_STRUCT_MGMT_TX_COMPL_BUNDLE_EVENT,
    'WMI_TLV_TAG_STRUCT_MGMT_TX_COMPL_BUNDLE_EVENT');
  for Index := 0 to High(Frame) do
    Frame[Index] := Index;
  FillChar(WmiBuffer, SizeOf(WmiBuffer), $CC);
  Length := BuildManagementTransmitSend(@WmiBuffer[0], 1, 9, $0000000287654320, @Frame[0], 30);
  Position := 0;
  Value := TlvAt(Position, AthValue_WMI_TLV_TAG_STRUCT_MGMT_TX_CMD, AthSize_wmi_tlv_mgmt_tx_cmd, 'mgmt_tx');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_mgmt_tx_cmd_vdev_id), 1, 'mgmt_tx.vdev_id');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_mgmt_tx_cmd_desc_id), 9, 'mgmt_tx.desc_id');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_mgmt_tx_cmd_chanfreq), 0, 'mgmt_tx.chanfreq');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_mgmt_tx_cmd_paddr), $87654320, 'mgmt_tx.paddr (low)');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_mgmt_tx_cmd_paddr + 4), 2, 'mgmt_tx.paddr (high)');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_mgmt_tx_cmd_frame_len), 30, 'mgmt_tx.frame_len');
  Same(Le32At(@WmiBuffer[0], Value + AthAt_wmi_tlv_mgmt_tx_cmd_buf_len), 32, 'mgmt_tx.buf_len (round_up(30, 4))');
  Value := TlvAt(Position, AthValue_WMI_TLV_TAG_ARRAY_BYTE, 32, 'mgmt_tx frame');
  Same(WmiBuffer[Value + 29], 29, 'mgmt_tx frame[29]');
  Same(Length, Position, 'mgmt_tx length');
  FillChar(WmiBuffer, SizeOf(WmiBuffer), $CC);
  BuildManagementTransmitSend(@WmiBuffer[0], 1, 9, 0, @Frame[0], 100);
  Same(Le32At(@WmiBuffer[0], AthSize_wmi_tlv + AthAt_wmi_tlv_mgmt_tx_cmd_buf_len),
      AthValue_WMI_TLV_MGMT_TX_FRAME_MAX_LEN,
    'mgmt_tx.buf_len (min(len, WMI_TLV_MGMT_TX_FRAME_MAX_LEN))');
end;

{ An event TLV at Position, zeroed: its value's offset. }
function PutEventTlv(var Position: Integer; Tag, Size: Integer): Integer;
begin
  WmiBuffer[Position + AthAt_wmi_tlv_len] := Size and $FF;
  WmiBuffer[Position + AthAt_wmi_tlv_len + 1] := Size shr 8;
  WmiBuffer[Position + AthAt_wmi_tlv_tag] := Tag and $FF;
  WmiBuffer[Position + AthAt_wmi_tlv_tag + 1] := Tag shr 8;
  Result := Position + AthAt_wmi_tlv_value;
  FillChar(WmiBuffer[Result], Size, 0);
  Position := Result + Size;
end;

procedure PutEventLe32(Offset: Integer; Value: LongWord);
begin
  WmiBuffer[Offset] := Value and $FF;
  WmiBuffer[Offset + 1] := (Value shr 8) and $FF;
  WmiBuffer[Offset + 2] := (Value shr 16) and $FF;
  WmiBuffer[Offset + 3] := Value shr 24;
end;

procedure TestWmiEvents;
var
  Position, Value, Request, Index: Integer;
  Ready: TWmiServiceReady;
  Address: TWmiAddressBytes;
  Status, Echo: LongWord;
  Scan: TWmiScanEventData;
  Receive: TWmiManagementReceive;
  Start: TWmiVdevStartResponse;
  Roam: TWmiRoamEventData;
  Completions: TWmiManagementCompletions;
  Services: TWmiServices;
begin
  { ath10k_wmi_tlv_op_pull_svc_rdy_ev. }
  FillChar(WmiBuffer, SizeOf(WmiBuffer), 0);
  Position := 0;
  Value := PutEventTlv(Position, AthValue_WMI_TLV_TAG_STRUCT_SERVICE_READY_EVENT, AthSize_wmi_tlv_svc_rdy_ev);
  PutEventLe32(Value + AthAt_wmi_tlv_svc_rdy_ev_fw_build_vers, $01020304);
  { ath10k_wmi_tlv_op_pull_svc_rdy_ev refuses another ABI (-EOPNOTSUPP). }
  PutEventLe32(Value + AthAt_wmi_tlv_svc_rdy_ev_abi + AthAt_wmi_tlv_abi_version_abi_ver0, AthValue_WMI_TLV_ABI_VER0);
  PutEventLe32(Value + AthAt_wmi_tlv_svc_rdy_ev_abi + AthAt_wmi_tlv_abi_version_abi_ver1, AthValue_WMI_TLV_ABI_VER1);
  PutEventLe32(Value + AthAt_wmi_tlv_svc_rdy_ev_abi + AthAt_wmi_tlv_abi_version_abi_ver_ns0,
      AthValue_WMI_TLV_ABI_VER_NS0);
  PutEventLe32(Value + AthAt_wmi_tlv_svc_rdy_ev_abi + AthAt_wmi_tlv_abi_version_abi_ver_ns1,
      AthValue_WMI_TLV_ABI_VER_NS1);
  PutEventLe32(Value + AthAt_wmi_tlv_svc_rdy_ev_phy_capability, 3);
  PutEventLe32(Value + AthAt_wmi_tlv_svc_rdy_ev_num_rf_chains, 1);
  PutEventLe32(Value + AthAt_wmi_tlv_svc_rdy_ev_ht_cap_info, $21);
  PutEventLe32(Value + AthAt_wmi_tlv_svc_rdy_ev_vht_cap_info, $22);
  PutEventLe32(Value + AthAt_wmi_tlv_svc_rdy_ev_vht_supp_mcs, $23);
  PutEventLe32(Value + AthAt_wmi_tlv_svc_rdy_ev_hw_min_tx_power, $24);
  PutEventLe32(Value + AthAt_wmi_tlv_svc_rdy_ev_hw_max_tx_power, $25);
  PutEventLe32(Value + AthAt_wmi_tlv_svc_rdy_ev_sys_cap_info, AthValue_WMI_TLV_SYS_CAP_INFO_RFKILL);
  PutEventLe32(Value + AthAt_wmi_tlv_svc_rdy_ev_num_mem_reqs, 1);
  Value := PutEventTlv(Position, AthValue_WMI_TLV_TAG_STRUCT_HAL_REG_CAPABILITIES, AthSize_hal_reg_capabilities);
  PutEventLe32(Value + AthAt_hal_reg_capabilities_eeprom_rd, $6C);
  PutEventLe32(Value + AthAt_hal_reg_capabilities_low_2ghz_chan, 2312);
  PutEventLe32(Value + AthAt_hal_reg_capabilities_high_2ghz_chan, 2732);
  PutEventLe32(Value + AthAt_hal_reg_capabilities_low_5ghz_chan, 4920);
  PutEventLe32(Value + AthAt_hal_reg_capabilities_high_5ghz_chan, 5925);
  Value := PutEventTlv(Position, AthValue_WMI_TLV_TAG_ARRAY_UINT32, 128);
  { WMI_SERVICE_IS_ENABLED: word id / 4, bit id % 4. }
  PutEventLe32(Value + (AthValue_WMI_TLV_SERVICE_RX_FULL_REORDER div 4) * 4,
    1 shl (AthValue_WMI_TLV_SERVICE_RX_FULL_REORDER mod 4));
  Value := PutEventTlv(Position, AthValue_WMI_TLV_TAG_ARRAY_STRUCT, AthSize_wmi_tlv + AthSize_wlan_host_mem_req);
  Request := Value;
  Value := PutEventTlv(Request, AthValue_WMI_TLV_TAG_STRUCT_WLAN_HOST_MEM_REQ, AthSize_wlan_host_mem_req);
  PutEventLe32(Value + AthAt_wlan_host_mem_req_req_id, 7);
  PutEventLe32(Value + AthAt_wlan_host_mem_req_unit_size, $100);
  PutEventLe32(Value + AthAt_wlan_host_mem_req_num_unit_info, 2);
  PutEventLe32(Value + AthAt_wlan_host_mem_req_num_units, 9);
  Same(ParseServiceReady(@WmiBuffer[0], Position, Ready), WmiEventOk, 'service ready parses');
  Same(Ready.FirmwareBuild, $01020304, 'svc_rdy_ev.fw_build_vers');
  Same(Ready.SoftwareVersion0, AthValue_WMI_TLV_ABI_VER0, 'svc_rdy_ev.abi.abi_ver0 (sw_ver0)');
  Same(Ready.SoftwareVersion1, AthValue_WMI_TLV_ABI_VER1, 'svc_rdy_ev.abi.abi_ver1 (sw_ver1)');
  Same(Ready.PhyCapability, 3, 'svc_rdy_ev.phy_capability');
  Same(Ready.RfChainCount, 1, 'svc_rdy_ev.num_rf_chains');
  Same(Ready.HtCapabilities, $21, 'svc_rdy_ev.ht_cap_info');
  Same(Ready.VhtCapabilities, $22, 'svc_rdy_ev.vht_cap_info');
  Same(Ready.VhtSupportedMcs, $23, 'svc_rdy_ev.vht_supp_mcs');
  Same(Ready.MinimumTransmitPower, $24, 'svc_rdy_ev.hw_min_tx_power');
  Same(Ready.MaximumTransmitPower, $25, 'svc_rdy_ev.hw_max_tx_power');
  Same(Ready.SystemCapabilities, AthValue_WMI_TLV_SYS_CAP_INFO_RFKILL, 'svc_rdy_ev.sys_cap_info');
  Same(Ready.EepromRegulatoryDomain, $6C, 'hal_reg_capabilities.eeprom_rd');
  Same(Ready.Low2GhzChannel, 2312, 'hal_reg_capabilities.low_2ghz_chan');
  Same(Ready.High2GhzChannel, 2732, 'hal_reg_capabilities.high_2ghz_chan');
  Same(Ready.Low5GhzChannel, 4920, 'hal_reg_capabilities.low_5ghz_chan');
  Same(Ready.High5GhzChannel, 5925, 'hal_reg_capabilities.high_5ghz_chan');
  Same(Ready.MemoryRequestCount, 1, 'the memory requests');
  Same(Ready.MemoryRequests[0].RequestId, 7, 'wlan_host_mem_req.req_id');
  Same(Ready.MemoryRequests[0].UnitSize, $100, 'wlan_host_mem_req.unit_size');
  Same(Ready.MemoryRequests[0].UnitInfo, 2, 'wlan_host_mem_req.num_unit_info');
  Same(Ready.MemoryRequests[0].UnitCount, 9, 'wlan_host_mem_req.num_units');
  Same(Ready.ServiceBitmapLength, 128, 'the service bitmap length');
  FillChar(Services, SizeOf(Services), 0);
  SetServiceBitmap(Services, Ready);
  Same(Ord(ServiceEnabled(Services, AthValue_WMI_TLV_SERVICE_RX_FULL_REORDER)), 1,
    'WMI_TLV_SERVICE_RX_FULL_REORDER through WMI_SERVICE_IS_ENABLED');
  Same(Ord(ServiceEnabled(Services, AthValue_WMI_TLV_SERVICE_RX_FULL_REORDER + 1)), 0, 'the next service bit clear');

  { WMI_TLV_EXT_SERVICE_IS_ENABLED with len WMI_TLV_MAX_SERVICE. }
  FillChar(WmiBuffer, SizeOf(WmiBuffer), 0);
  Position := 0;
  Value := PutEventTlv(Position, AthValue_WMI_TLV_TAG_STRUCT_SERVICE_AVAILABLE_EVENT, 4 + 16);
  PutEventLe32(Value, 4);
  Index := AthValue_WMI_TLV_SERVICE_TX_DATA_MGMT_ACK_RSSI - AthValue_WMI_TLV_MAX_SERVICE;
  PutEventLe32(Value + 4 + (Index div 32) * 4, LongWord(1) shl (Index mod 32));
  Same(ParseServiceAvailable(@WmiBuffer[0], Position, Services), WmiEventOk, 'service available parses');
  Same(Ord(ServiceEnabled(Services, AthValue_WMI_TLV_SERVICE_TX_DATA_MGMT_ACK_RSSI)), 1,
    'WMI_TLV_SERVICE_TX_DATA_MGMT_ACK_RSSI from service_map_ext');
  Same(Ord(ServiceEnabled(Services, AthValue_WMI_TLV_SERVICE_SUPPORT_EXTEND_ADDRESS)), 0,
    'WMI_TLV_SERVICE_SUPPORT_EXTEND_ADDRESS clear');

  { ath10k_wmi_tlv_op_pull_rdy_ev. }
  FillChar(WmiBuffer, SizeOf(WmiBuffer), 0);
  Position := 0;
  Value := PutEventTlv(Position, AthValue_WMI_TLV_TAG_STRUCT_READY_EVENT, AthSize_wmi_tlv_rdy_ev);
  for Index := 0 to 5 do
    WmiBuffer[Value + AthAt_wmi_tlv_rdy_ev_mac_addr + Index] := $20 + Index;
  PutEventLe32(Value + AthAt_wmi_tlv_rdy_ev_status, 0);
  Same(ParseReady(@WmiBuffer[0], Position, Address, Status), WmiEventOk, 'ready parses');
  Same(Address[0], $20, 'rdy_ev.mac_addr[0]');
  Same(Address[5], $25, 'rdy_ev.mac_addr[5]');
  Same(Status, 0, 'rdy_ev.status');

  FillChar(WmiBuffer, SizeOf(WmiBuffer), 0);
  Position := 0;
  Value := PutEventTlv(Position, AthValue_WMI_TLV_TAG_STRUCT_SCAN_EVENT, AthSize_wmi_scan_event);
  PutEventLe32(Value + AthAt_wmi_scan_event_event_type, AthValue_WMI_SCAN_EVENT_FOREIGN_CHANNEL);
  PutEventLe32(Value + AthAt_wmi_scan_event_reason, AthValue_WMI_SCAN_REASON_CANCELLED);
  PutEventLe32(Value + AthAt_wmi_scan_event_channel_freq, 5180);
  PutEventLe32(Value + AthAt_wmi_scan_event_scan_req_id, $A001);
  PutEventLe32(Value + AthAt_wmi_scan_event_scan_id, $A000);
  PutEventLe32(Value + AthAt_wmi_scan_event_vdev_id, 1);
  Same(ParseScanEvent(@WmiBuffer[0], Position, Scan), WmiEventOk, 'scan event parses');
  Same(Scan.EventType, AthValue_WMI_SCAN_EVENT_FOREIGN_CHANNEL, 'scan_event.event_type');
  Same(Scan.Reason, AthValue_WMI_SCAN_REASON_CANCELLED, 'scan_event.reason');
  Same(Scan.Frequency, 5180, 'scan_event.channel_freq');
  Same(Scan.RequestId, $A001, 'scan_event.scan_req_id');
  Same(Scan.ScanId, $A000, 'scan_event.scan_id');
  Same(Scan.VdevId, 1, 'scan_event.vdev_id');

  FillChar(WmiBuffer, SizeOf(WmiBuffer), 0);
  Position := 0;
  Value := PutEventTlv(Position, AthValue_WMI_TLV_TAG_STRUCT_MGMT_RX_HDR, AthSize_wmi_tlv_mgmt_rx_ev);
  PutEventLe32(Value + AthAt_wmi_tlv_mgmt_rx_ev_channel, 36);
  PutEventLe32(Value + AthAt_wmi_tlv_mgmt_rx_ev_snr, 40);
  PutEventLe32(Value + AthAt_wmi_tlv_mgmt_rx_ev_rate, 6);
  PutEventLe32(Value + AthAt_wmi_tlv_mgmt_rx_ev_phy_mode, AthValue_MODE_11A);
  PutEventLe32(Value + AthAt_wmi_tlv_mgmt_rx_ev_buf_len, 24);
  PutEventLe32(Value + AthAt_wmi_tlv_mgmt_rx_ev_status, AthValue_WMI_RX_STATUS_ERR_MIC);
  for Index := 0 to 3 do
    PutEventLe32(Value + AthAt_wmi_tlv_mgmt_rx_ev_rssi + Index * 4, $80 + Index);
  Value := PutEventTlv(Position, AthValue_WMI_TLV_TAG_ARRAY_BYTE, 24);
  WmiBuffer[Value] := $80;
  Same(ParseManagementReceive(@WmiBuffer[0], Position, Receive), WmiEventOk, 'mgmt rx parses');
  Same(Receive.Channel, 36, 'mgmt_rx_ev.channel');
  Same(Receive.Snr, 40, 'mgmt_rx_ev.snr');
  Same(Receive.Rate, 6, 'mgmt_rx_ev.rate');
  Same(Receive.PhyMode, AthValue_MODE_11A, 'mgmt_rx_ev.phy_mode');
  Same(Receive.Status, AthValue_WMI_RX_STATUS_ERR_MIC, 'mgmt_rx_ev.status');
  Same(Receive.Rssi[3], $83, 'mgmt_rx_ev.rssi[3]');
  Same(Receive.FrameLength, 24, 'mgmt_rx_ev.buf_len');
  Same(Ord(Receive.Frame = @WmiBuffer[Value]), 1, 'mgmt rx frame is the ARRAY_BYTE value');
  { skb->len < (frame - skb->data) + msdu_len: -EPROTO. }
  Same(Ord(ParseManagementReceive(@WmiBuffer[0], Position - 1, Receive) <> WmiEventOk), 1,
    'mgmt rx shorter than buf_len refused');

  FillChar(WmiBuffer, SizeOf(WmiBuffer), 0);
  Position := 0;
  Value := PutEventTlv(Position, AthValue_WMI_TLV_TAG_STRUCT_VDEV_START_RESPONSE_EVENT,
    AthSize_wmi_vdev_start_response_event);
  PutEventLe32(Value + AthAt_wmi_vdev_start_response_event_vdev_id, 1);
  PutEventLe32(Value + AthAt_wmi_vdev_start_response_event_req_id, 2);
  PutEventLe32(Value + AthAt_wmi_vdev_start_response_event_resp_type, AthValue_WMI_VDEV_RESP_START_EVENT);
  PutEventLe32(Value + AthAt_wmi_vdev_start_response_event_status, AthValue_WMI_VDEV_START_OK);
  Same(ParseVdevStartResponse(@WmiBuffer[0], Position, Start), WmiEventOk, 'vdev start response parses');
  Same(Start.VdevId, 1, 'vdev_start_response.vdev_id');
  Same(Start.RequestId, 2, 'vdev_start_response.req_id');
  Same(Start.ResponseType, AthValue_WMI_VDEV_RESP_START_EVENT, 'vdev_start_response.resp_type');
  Same(Start.Status, AthValue_WMI_VDEV_START_OK, 'vdev_start_response.status');

  FillChar(WmiBuffer, SizeOf(WmiBuffer), 0);
  Position := 0;
  Value := PutEventTlv(Position, AthValue_WMI_TLV_TAG_STRUCT_PEER_STA_KICKOUT_EVENT,
      AthSize_wmi_peer_sta_kickout_event);
  for Index := 0 to 5 do
    WmiBuffer[Value + AthAt_wmi_peer_sta_kickout_event_peer_macaddr + Index] := $30 + Index;
  Same(ParsePeerKickout(@WmiBuffer[0], Position, Address), WmiEventOk, 'kickout parses');
  Same(Address[5], $35, 'peer_sta_kickout_event.peer_macaddr');

  FillChar(WmiBuffer, SizeOf(WmiBuffer), 0);
  Position := 0;
  Value := PutEventTlv(Position, AthValue_WMI_TLV_TAG_STRUCT_ROAM_EVENT, AthSize_wmi_tlv_roam_ev);
  PutEventLe32(Value + AthAt_wmi_tlv_roam_ev_vdev_id, 1);
  PutEventLe32(Value + AthAt_wmi_tlv_roam_ev_reason, AthValue_WMI_ROAM_REASON_BEACON_MISS);
  PutEventLe32(Value + AthAt_wmi_tlv_roam_ev_rssi, 26);
  Same(ParseRoamEvent(@WmiBuffer[0], Position, Roam), WmiEventOk, 'roam parses');
  Same(Roam.VdevId, 1, 'roam_ev.vdev_id');
  Same(Roam.Reason, AthValue_WMI_ROAM_REASON_BEACON_MISS, 'roam_ev.reason');
  { ath10k_wmi_event_roam adds WMI_SPECTRAL_NOISE_FLOOR_REF_DEFAULT. }
  Same(Roam.Rssi, 26 + AthValue_WMI_SPECTRAL_NOISE_FLOOR_REF_DEFAULT, 'roam_ev.rssi');

  FillChar(WmiBuffer, SizeOf(WmiBuffer), 0);
  Position := 0;
  Value := PutEventTlv(Position, AthValue_WMI_TLV_TAG_STRUCT_ECHO_EVENT, AthSize_wmi_echo_event);
  PutEventLe32(Value + AthAt_wmi_echo_event_value, AthValue_ATH10K_WMI_BARRIER_ECHO_ID);
  Same(ParseEcho(@WmiBuffer[0], Position, Echo), WmiEventOk, 'echo parses');
  Same(Echo, AthValue_ATH10K_WMI_BARRIER_ECHO_ID, 'echo_event.value');

  FillChar(WmiBuffer, SizeOf(WmiBuffer), 0);
  Position := 0;
  Value := PutEventTlv(Position, AthValue_WMI_TLV_TAG_STRUCT_MGMT_TX_COMPL_EVENT, AthSize_wmi_tlv_mgmt_tx_compl_ev);
  PutEventLe32(Value + AthAt_wmi_tlv_mgmt_tx_compl_ev_desc_id, 5);
  PutEventLe32(Value + AthAt_wmi_tlv_mgmt_tx_compl_ev_status, 1);
  Same(Ord(ParseManagementCompletion(@WmiBuffer[0], Position, Completions)), 1, 'mgmt tx completion parses');
  Same(Completions.Count, 1, 'mgmt tx completion count');
  Same(Completions.DescriptorIds[0], 5, 'mgmt_tx_compl_ev.desc_id');
  Same(Completions.Statuses[0], 1, 'mgmt_tx_compl_ev.status');

  { ath10k_wmi_tlv_mgmt_tx_bundle_compl_parse: num_reports, then the
    desc_ids and status arrays in that order. }
  FillChar(WmiBuffer, SizeOf(WmiBuffer), 0);
  Position := 0;
  Value := PutEventTlv(Position, AthValue_WMI_TLV_TAG_STRUCT_MGMT_TX_COMPL_BUNDLE_EVENT, 4);
  PutEventLe32(Value, 2);
  Value := PutEventTlv(Position, AthValue_WMI_TLV_TAG_ARRAY_UINT32, 8);
  PutEventLe32(Value, 10);
  PutEventLe32(Value + 4, 11);
  Value := PutEventTlv(Position, AthValue_WMI_TLV_TAG_ARRAY_UINT32, 8);
  PutEventLe32(Value, 0);
  PutEventLe32(Value + 4, 2);
  Same(Ord(ParseManagementBundle(@WmiBuffer[0], Position, Completions)), 1, 'mgmt tx bundle parses');
  Same(Completions.Count, 2, 'bundle num_reports');
  Same(Completions.DescriptorIds[1], 11, 'bundle desc_ids[1]');
  Same(Completions.Statuses[1], 2, 'bundle status[1]');
end;

procedure TestAtherosAudit;
begin
  TestRegisters;
  TestChips;
  TestCopyEngines;
  TestHtc;
  TestBmi;
  TestFirmwareFiles;
  TestReceiveDescriptors;
  TestHtt;
  TestWmiConstants;
  TestWmiFixedCommands;
  TestWmiPeerCommands;
  TestWmiInit;
  TestWmiScanAndVdevStart;
  TestWmiAssociateAndManagement;
  TestWmiEvents;
end;

end.
