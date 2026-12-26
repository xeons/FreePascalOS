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
  brcmfmac's host test (make brcmfmac-test).

  The audit: the port's constants against Linux 7.3.7's, every expected
  number from tools/WirelessTest/WirelessTest.BroadcomLinux.inc, which
  make-brcmfmac-layouts.py has the C compiler read out of Linux's
  headers and sources.

  The model: a CYW43455 behind the SDIO core's modelled card
  (tools/SdioTest/SdioCardModel): function 1's registers and the
  backplane window, chipcommon, the EROM, the ARM CR4 and its TCM banks,
  the 802.11 and SDIO cores and their wrappers, the RAM; once the CR4
  runs, a firmware that answers BCDC commands on function 2 and sends
  escan events. The bus is probed, the image and NVRAM downloaded and
  started, and commands and events go through the protocol unit.
}
program BroadcomWirelessTest;

{$mode objfpc}{$H+}

uses
  Classes,
  SysUtils,
  TestChecks,
  Runtime.Memory,
  Drivers.Mmc.Host,
  Drivers.Mmc.SdCard,
  Drivers.Mmc.Sdio,
  Drivers.Mmc.Rescan,
  SdioCardModel,
  BroadcomWireless.Chip,
  BroadcomWireless.Firmware,
  BroadcomWireless.SdioBus,
  BroadcomWireless.Protocol,
  BroadcomWireless.Station;

{$i WirelessTest.BroadcomLinux.inc}

procedure Same(Actual, Expected: Int64; const Name: string);
begin
  if Actual = Expected then
    Check(True, 'brcmfmac audit: ' + Name)
  else
    Check(False, Format('brcmfmac audit: %s is %d ($%x), Linux has %d ($%x)', [Name, Actual, Actual, Expected,
      Expected]));
end;

procedure TestAudit;
begin
  { chip.c, chipcommon.h, brcm_hw_ids.h. }
  Same(ChipCommonChipId, BrcmAt_chipcregs_chipid, 'chipcregs.chipid');
  Same(ChipCommonCapabilities, BrcmAt_chipcregs_capabilities, 'chipcregs.capabilities');
  Same(ChipCommonGpioControl, BrcmAt_chipcregs_gpiocontrol, 'chipcregs.gpiocontrol');
  Same(ChipCommonCapabilitiesExtended, BrcmAt_chipcregs_capabilities_ext, 'chipcregs.capabilities_ext');
  Same(ChipCommonEromPointer, BrcmAt_chipcregs_eromptr, 'chipcregs.eromptr');
  Same(ChipCommonSrControl0, BrcmAt_chipcregs_sr_control0, 'chipcregs.sr_control0');
  Same(ChipCommonSrControl1, BrcmAt_chipcregs_sr_control1, 'chipcregs.sr_control1');
  Same(ChipCommonPmuControl, BrcmAt_chipcregs_pmucontrol, 'chipcregs.pmucontrol');
  Same(ChipCommonPmuCapabilities, BrcmAt_chipcregs_pmucapabilities, 'chipcregs.pmucapabilities');
  Same(ChipCommonPmuCapabilitiesExtended, BrcmAt_chipcregs_pmucapabilities_ext, 'chipcregs.pmucapabilities_ext');
  Same(ChipCommonChipControlAddress, BrcmAt_chipcregs_chipcontrol_addr, 'chipcregs.chipcontrol_addr');
  Same(ChipCommonChipControlData, BrcmAt_chipcregs_chipcontrol_data, 'chipcregs.chipcontrol_data');
  Same(ChipCommonRetentionControl, BrcmAt_chipcregs_retention_ctl, 'chipcregs.retention_ctl');
  Same(CcCapabilityPmu, BrcmValue_CC_CAP_PMU, 'CC_CAP_PMU');
  Same(SocramCoreInformation, BrcmAt_sbsocramregs_coreinfo, 'sbsocramregs.coreinfo');
  Same(SocramBankIndex, BrcmAt_sbsocramregs_bankidx, 'sbsocramregs.bankidx');
  Same(SocramBankInformation, BrcmAt_sbsocramregs_bankinfo, 'sbsocramregs.bankinfo');
  Same(SocramBankPda, BrcmAt_sbsocramregs_bankpda, 'sbsocramregs.bankpda');
  Same(ChipBcm4345, BrcmValue_BRCM_CC_4345_CHIP_ID, 'BRCM_CC_4345_CHIP_ID');
  Same(ChipBcm43454, BrcmValue_BRCM_CC_43454_CHIP_ID, 'BRCM_CC_43454_CHIP_ID');
  Same(ChipBcm43430, BrcmValue_BRCM_CC_43430_CHIP_ID, 'BRCM_CC_43430_CHIP_ID');
  Same(ChipBcm4339, BrcmValue_BRCM_CC_4339_CHIP_ID, 'BRCM_CC_4339_CHIP_ID');
  Same(ChipBcm4354, BrcmValue_BRCM_CC_4354_CHIP_ID, 'BRCM_CC_4354_CHIP_ID');
  Same(ChipBcm4356, BrcmValue_BRCM_CC_4356_CHIP_ID, 'BRCM_CC_4356_CHIP_ID');
  Same(ChipBcm4359, BrcmValue_BRCM_CC_4359_CHIP_ID, 'BRCM_CC_4359_CHIP_ID');
  Same(ChipBcm43751, BrcmValue_BRCM_CC_43751_CHIP_ID, 'BRCM_CC_43751_CHIP_ID');
  Same(ChipBcm43752, BrcmValue_BRCM_CC_43752_CHIP_ID, 'BRCM_CC_43752_CHIP_ID');
  Same(ChipCypress4373, BrcmValue_CY_CC_4373_CHIP_ID, 'CY_CC_4373_CHIP_ID');
  Same(ChipCypress43012, BrcmValue_CY_CC_43012_CHIP_ID, 'CY_CC_43012_CHIP_ID');
  Same(ChipCypress43439, BrcmValue_CY_CC_43439_CHIP_ID, 'CY_CC_43439_CHIP_ID');

  { mmc/sdio_ids.h. }
  Same(SdioVendorBroadcom, BrcmValue_SDIO_VENDOR_ID_BROADCOM, 'SDIO_VENDOR_ID_BROADCOM');
  Same(SdioVendorCypress, BrcmValue_SDIO_VENDOR_ID_CYPRESS, 'SDIO_VENDOR_ID_CYPRESS');
  Same(SdioDevice4345, BrcmValue_SDIO_DEVICE_ID_BROADCOM_4345, 'SDIO_DEVICE_ID_BROADCOM_4345');
  Same(SdioDevice43455, BrcmValue_SDIO_DEVICE_ID_BROADCOM_43455, 'SDIO_DEVICE_ID_BROADCOM_43455');
  Same(SdioDevice43430, BrcmValue_SDIO_DEVICE_ID_BROADCOM_43430, 'SDIO_DEVICE_ID_BROADCOM_43430');
  Same(SdioDevice43439, BrcmValue_SDIO_DEVICE_ID_BROADCOM_43439, 'SDIO_DEVICE_ID_BROADCOM_43439');
  Same(SdioDevice43751, BrcmValue_SDIO_DEVICE_ID_BROADCOM_43751, 'SDIO_DEVICE_ID_BROADCOM_43751');
  Same(SdioDevice43752, BrcmValue_SDIO_DEVICE_ID_BROADCOM_43752, 'SDIO_DEVICE_ID_BROADCOM_43752');
  Same(SdioDeviceCypress4373, BrcmValue_SDIO_DEVICE_ID_BROADCOM_CYPRESS_4373, 'SDIO_DEVICE_ID_BROADCOM_CYPRESS_4373');
  Same(SdioDeviceCypress43012, BrcmValue_SDIO_DEVICE_ID_BROADCOM_CYPRESS_43012,
    'SDIO_DEVICE_ID_BROADCOM_CYPRESS_43012');
  Same(SdioDeviceCypress89359, BrcmValue_SDIO_DEVICE_ID_BROADCOM_CYPRESS_89359,
    'SDIO_DEVICE_ID_BROADCOM_CYPRESS_89359');
  Same(SdioDeviceCypress43439Cypress, BrcmValue_SDIO_DEVICE_ID_BROADCOM_CYPRESS_43439,
    'SDIO_DEVICE_ID_BROADCOM_CYPRESS_43439');

  { sdio.h, sdio.c, bcmsdh.c. }
  Same(SbsdioWatermark, BrcmValue_SBSDIO_WATERMARK, 'SBSDIO_WATERMARK');
  Same(SbsdioDeviceControl, BrcmValue_SBSDIO_DEVICE_CTL, 'SBSDIO_DEVICE_CTL');
  Same(SbsdioFunction1SbAddressLow, BrcmValue_SBSDIO_FUNC1_SBADDRLOW, 'SBSDIO_FUNC1_SBADDRLOW');
  Same(SbsdioFunction1FrameControl, BrcmValue_SBSDIO_FUNC1_FRAMECTRL, 'SBSDIO_FUNC1_FRAMECTRL');
  Same(SbsdioFunction1ChipClockCsr, BrcmValue_SBSDIO_FUNC1_CHIPCLKCSR, 'SBSDIO_FUNC1_CHIPCLKCSR');
  Same(SbsdioFunction1SdioPullUp, BrcmValue_SBSDIO_FUNC1_SDIOPULLUP, 'SBSDIO_FUNC1_SDIOPULLUP');
  Same(SbsdioFunction1WriteFrameByteCountLow, BrcmValue_SBSDIO_FUNC1_WFRAMEBCLO, 'SBSDIO_FUNC1_WFRAMEBCLO');
  Same(SbsdioFunction1WriteFrameByteCountHigh, BrcmValue_SBSDIO_FUNC1_WFRAMEBCHI, 'SBSDIO_FUNC1_WFRAMEBCHI');
  Same(SbsdioFunction1ReadFrameByteCountLow, BrcmValue_SBSDIO_FUNC1_RFRAMEBCLO, 'SBSDIO_FUNC1_RFRAMEBCLO');
  Same(SbsdioFunction1ReadFrameByteCountHigh, BrcmValue_SBSDIO_FUNC1_RFRAMEBCHI, 'SBSDIO_FUNC1_RFRAMEBCHI');
  Same(SbsdioFunction1MesBusyControl, BrcmValue_SBSDIO_FUNC1_MESBUSYCTRL, 'SBSDIO_FUNC1_MESBUSYCTRL');
  Same(SbsdioFunction1WakeupControl, BrcmValue_SBSDIO_FUNC1_WAKEUPCTRL, 'SBSDIO_FUNC1_WAKEUPCTRL');
  Same(SbsdioFunction1SleepCsr, BrcmValue_SBSDIO_FUNC1_SLEEPCSR, 'SBSDIO_FUNC1_SLEEPCSR');
  Same(SbsdioFunction1WakeupHtWaitShift, BrcmValue_SBSDIO_FUNC1_WCTRL_HTWAIT_SHIFT, 'SBSDIO_FUNC1_WCTRL_HTWAIT_SHIFT');
  Same(SbsdioMesBusyControlEnable, BrcmValue_SBSDIO_MESBUSYCTRL_ENAB, 'SBSDIO_MESBUSYCTRL_ENAB');
  Same(SbsdioSbOffsetAddressMask, BrcmValue_SBSDIO_SB_OFT_ADDR_MASK, 'SBSDIO_SB_OFT_ADDR_MASK');
  Same(SbsdioSbOffsetAddressLimit, BrcmValue_SBSDIO_SB_OFT_ADDR_LIMIT, 'SBSDIO_SB_OFT_ADDR_LIMIT');
  Same(SbsdioSbWindowMask, BrcmValue_SBSDIO_SBWINDOW_MASK, 'SBSDIO_SBWINDOW_MASK');
  Same(SdioCccrBroadcomCardCapabilities, BrcmValue_SDIO_CCCR_BRCM_CARDCAP, 'SDIO_CCCR_BRCM_CARDCAP');
  Same(SdioCccrBroadcomCardCapabilitiesCmdNoDecode, BrcmValue_SDIO_CCCR_BRCM_CARDCAP_CMD_NODEC,
    'SDIO_CCCR_BRCM_CARDCAP_CMD_NODEC');
  Same(SdioCccrBroadcomCardControl, BrcmValue_SDIO_CCCR_BRCM_CARDCTRL, 'SDIO_CCCR_BRCM_CARDCTRL');
  Same(SdioCccrBroadcomCardControlWlanReset, BrcmValue_SDIO_CCCR_BRCM_CARDCTRL_WLANRESET,
    'SDIO_CCCR_BRCM_CARDCTRL_WLANRESET');
  Same(SbsdioDeviceControlCaInterruptOnly, BrcmValue_SBSDIO_DEVCTL_CA_INT_ONLY, 'SBSDIO_DEVCTL_CA_INT_ONLY');
  Same(SbsdioForceAlp, BrcmValue_SBSDIO_FORCE_ALP, 'SBSDIO_FORCE_ALP');
  Same(SbsdioForceHt, BrcmValue_SBSDIO_FORCE_HT, 'SBSDIO_FORCE_HT');
  Same(SbsdioAlpAvailableRequest, BrcmValue_SBSDIO_ALP_AVAIL_REQ, 'SBSDIO_ALP_AVAIL_REQ');
  Same(SbsdioHtAvailableRequest, BrcmValue_SBSDIO_HT_AVAIL_REQ, 'SBSDIO_HT_AVAIL_REQ');
  Same(SbsdioForceHardwareClockRequestOff, BrcmValue_SBSDIO_FORCE_HW_CLKREQ_OFF, 'SBSDIO_FORCE_HW_CLKREQ_OFF');
  Same(SbsdioAlpAvailable, BrcmValue_SBSDIO_ALP_AVAIL, 'SBSDIO_ALP_AVAIL');
  Same(SbsdioHtAvailable, BrcmValue_SBSDIO_HT_AVAIL, 'SBSDIO_HT_AVAIL');
  Same(SbsdioAvailableBits, BrcmValue_SBSDIO_AVBITS, 'SBSDIO_AVBITS');
  Same(SdioCoreInterruptStatus, BrcmAt_sdpcmd_regs_intstatus, 'sdpcmd_regs.intstatus');
  Same(SdioCoreHostInterruptMask, BrcmAt_sdpcmd_regs_hostintmask, 'sdpcmd_regs.hostintmask');
  Same(SdioCoreToSbMailbox, BrcmAt_sdpcmd_regs_tosbmailbox, 'sdpcmd_regs.tosbmailbox');
  Same(SdioCoreToHostMailbox, BrcmAt_sdpcmd_regs_tohostmailbox, 'sdpcmd_regs.tohostmailbox');
  Same(SdioCoreToSbMailboxData, BrcmAt_sdpcmd_regs_tosbmailboxdata, 'sdpcmd_regs.tosbmailboxdata');
  Same(SdioCoreToHostMailboxData, BrcmAt_sdpcmd_regs_tohostmailboxdata, 'sdpcmd_regs.tohostmailboxdata');
  Same(InterruptHostFlowControlState, BrcmValue_I_HMB_FC_STATE, 'I_HMB_FC_STATE');
  Same(InterruptHostFlowControlChange, BrcmValue_I_HMB_FC_CHANGE, 'I_HMB_FC_CHANGE');
  Same(InterruptHostFrameIndication, BrcmValue_I_HMB_FRAME_IND, 'I_HMB_FRAME_IND');
  Same(InterruptHostHostInterrupt, BrcmValue_I_HMB_HOST_INT, 'I_HMB_HOST_INT');
  Same(InterruptWriteOutOfSync, BrcmValue_I_WR_OOSYNC, 'I_WR_OOSYNC');
  Same(InterruptReadOutOfSync, BrcmValue_I_RD_OOSYNC, 'I_RD_OOSYNC');
  Same(InterruptSbInterrupt, BrcmValue_I_SBINT, 'I_SBINT');
  Same(InterruptChipActive, BrcmValue_I_CHIPACTIVE, 'I_CHIPACTIVE');
  Same(HostInterruptMask, BrcmValue_HOSTINTMASK, 'HOSTINTMASK');
  Same(SmbNak, BrcmValue_SMB_NAK, 'SMB_NAK');
  Same(SmbInterruptAck, BrcmValue_SMB_INT_ACK, 'SMB_INT_ACK');
  Same(SmbDataVersionShift, BrcmValue_SMB_DATA_VERSION_SHIFT, 'SMB_DATA_VERSION_SHIFT');
  Same(HmbDataNakHandled, BrcmValue_HMB_DATA_NAKHANDLED, 'HMB_DATA_NAKHANDLED');
  Same(HmbDataDeviceReady, BrcmValue_HMB_DATA_DEVREADY, 'HMB_DATA_DEVREADY');
  Same(HmbDataFlowControl, BrcmValue_HMB_DATA_FC, 'HMB_DATA_FC');
  Same(HmbDataFirmwareReady, BrcmValue_HMB_DATA_FWREADY, 'HMB_DATA_FWREADY');
  Same(HmbDataFirmwareHalt, BrcmValue_HMB_DATA_FWHALT, 'HMB_DATA_FWHALT');
  Same(HmbDataFlowControlDataMask, BrcmValue_HMB_DATA_FCDATA_MASK, 'HMB_DATA_FCDATA_MASK');
  Same(HmbDataFlowControlDataShift, BrcmValue_HMB_DATA_FCDATA_SHIFT, 'HMB_DATA_FCDATA_SHIFT');
  Same(HmbDataVersionMask, BrcmValue_HMB_DATA_VERSION_MASK, 'HMB_DATA_VERSION_MASK');
  Same(HmbDataVersionShift, BrcmValue_HMB_DATA_VERSION_SHIFT, 'HMB_DATA_VERSION_SHIFT');
  Same(SdpcmProtocolVersion, BrcmValue_SDPCM_PROT_VERSION, 'SDPCM_PROT_VERSION');
  Same(SdpcmHardwareHeaderBytes, BrcmValue_SDPCM_HWHDR_LEN, 'SDPCM_HWHDR_LEN');
  Same(SdpcmSoftwareHeaderBytes, BrcmValue_SDPCM_SWHDR_LEN, 'SDPCM_SWHDR_LEN');
  Same(SdpcmHeaderBytes, BrcmValue_SDPCM_HDRLEN, 'SDPCM_HDRLEN');
  Same(SdpcmSequenceMask, BrcmValue_SDPCM_SEQ_MASK, 'SDPCM_SEQ_MASK');
  Same(SdpcmSequenceWrap, BrcmValue_SDPCM_SEQ_WRAP, 'SDPCM_SEQ_WRAP');
  Same(SdpcmChannelMask, BrcmValue_SDPCM_CHANNEL_MASK, 'SDPCM_CHANNEL_MASK');
  Same(SdpcmChannelShift, BrcmValue_SDPCM_CHANNEL_SHIFT, 'SDPCM_CHANNEL_SHIFT');
  Same(SdpcmControlChannel, BrcmValue_SDPCM_CONTROL_CHANNEL, 'SDPCM_CONTROL_CHANNEL');
  Same(SdpcmEventChannel, BrcmValue_SDPCM_EVENT_CHANNEL, 'SDPCM_EVENT_CHANNEL');
  Same(SdpcmDataChannel, BrcmValue_SDPCM_DATA_CHANNEL, 'SDPCM_DATA_CHANNEL');
  Same(SdpcmGlomChannel, BrcmValue_SDPCM_GLOM_CHANNEL, 'SDPCM_GLOM_CHANNEL');
  Same(SdpcmNextLengthMask, BrcmValue_SDPCM_NEXTLEN_MASK, 'SDPCM_NEXTLEN_MASK');
  Same(SdpcmNextLengthShift, BrcmValue_SDPCM_NEXTLEN_SHIFT, 'SDPCM_NEXTLEN_SHIFT');
  Same(SdpcmDataOffsetMask, BrcmValue_SDPCM_DOFFSET_MASK, 'SDPCM_DOFFSET_MASK');
  Same(SdpcmDataOffsetShift, BrcmValue_SDPCM_DOFFSET_SHIFT, 'SDPCM_DOFFSET_SHIFT');
  Same(SdpcmFlowControlMask, BrcmValue_SDPCM_FCMASK_MASK, 'SDPCM_FCMASK_MASK');
  Same(SdpcmWindowMask, BrcmValue_SDPCM_WINDOW_MASK, 'SDPCM_WINDOW_MASK');
  Same(SdpcmWindowShift, BrcmValue_SDPCM_WINDOW_SHIFT, 'SDPCM_WINDOW_SHIFT');
  Same(FirstRead, BrcmValue_BRCMF_FIRSTREAD, 'BRCMF_FIRSTREAD');
  Same(MaximumReceiveData, BrcmValue_MAX_RX_DATASZ, 'MAX_RX_DATASZ');
  Same(ReceiveBound, BrcmValue_BRCMF_RXBOUND, 'BRCMF_RXBOUND');
  Same(TransmitBound, BrcmValue_BRCMF_TXBOUND, 'BRCMF_TXBOUND');
  Same(TransmitMinimumWhileReceiving, BrcmValue_BRCMF_TXMINMAX, 'BRCMF_TXMINMAX');
  Same(TransmitControlCredits, BrcmValue_TXCTL_CREDITS, 'TXCTL_CREDITS');
  Same(Function1BlockSize, BrcmValue_SDIO_FUNC1_BLOCKSIZE, 'SDIO_FUNC1_BLOCKSIZE');
  Same(Function2BlockSize, BrcmValue_SDIO_FUNC2_BLOCKSIZE, 'SDIO_FUNC2_BLOCKSIZE');
  Same(Function2BlockSize4373, BrcmValue_SDIO_4373_FUNC2_BLOCKSIZE, 'SDIO_4373_FUNC2_BLOCKSIZE');
  Same(Function2BlockSize435x, BrcmValue_SDIO_435X_FUNC2_BLOCKSIZE, 'SDIO_435X_FUNC2_BLOCKSIZE');
  Same(Function2BlockSize4329, BrcmValue_SDIO_4329_FUNC2_BLOCKSIZE, 'SDIO_4329_FUNC2_BLOCKSIZE');
  Same(PmuMaximumTransitionMicroseconds, BrcmValue_PMU_MAX_TRANSITION_DLY, 'PMU_MAX_TRANSITION_DLY');
  Same(DefaultF2Watermark, BrcmValue_DEFAULT_F2_WATERMARK, 'DEFAULT_F2_WATERMARK');
  Same(Cypress4373F2Watermark, BrcmValue_CY_4373_F2_WATERMARK, 'CY_4373_F2_WATERMARK');
  Same(Cypress43012F2Watermark, BrcmValue_CY_43012_F2_WATERMARK, 'CY_43012_F2_WATERMARK');
  Same(Cypress43012MesWatermark, BrcmValue_CY_43012_MES_WATERMARK, 'CY_43012_MES_WATERMARK');
  Same(Cypress4339F2Watermark, BrcmValue_CY_4339_F2_WATERMARK, 'CY_4339_F2_WATERMARK');
  Same(Cypress4339MesWatermark, BrcmValue_CY_4339_MES_WATERMARK, 'CY_4339_MES_WATERMARK');
  Same(Cypress43455F2Watermark, BrcmValue_CY_43455_F2_WATERMARK, 'CY_43455_F2_WATERMARK');
  Same(Cypress43455MesWatermark, BrcmValue_CY_43455_MES_WATERMARK, 'CY_43455_MES_WATERMARK');
  Same(Cypress435xF2Watermark, BrcmValue_CY_435X_F2_WATERMARK, 'CY_435X_F2_WATERMARK');

  { fwil.h, bcdc.c, fweh.h, core.h. }
  Same(CommandGetVersion, BrcmValue_BRCMF_C_GET_VERSION, 'BRCMF_C_GET_VERSION');
  Same(CommandUp, BrcmValue_BRCMF_C_UP, 'BRCMF_C_UP');
  Same(CommandDown, BrcmValue_BRCMF_C_DOWN, 'BRCMF_C_DOWN');
  Same(CommandSetInfrastructure, BrcmValue_BRCMF_C_SET_INFRA, 'BRCMF_C_SET_INFRA');
  Same(CommandGetBssid, BrcmValue_BRCMF_C_GET_BSSID, 'BRCMF_C_GET_BSSID');
  Same(CommandSetSsid, BrcmValue_BRCMF_C_SET_SSID, 'BRCMF_C_SET_SSID');
  Same(CommandSetKey, BrcmValue_BRCMF_C_SET_KEY, 'BRCMF_C_SET_KEY');
  Same(CommandSetPassiveScan, BrcmValue_BRCMF_C_SET_PASSIVE_SCAN, 'BRCMF_C_SET_PASSIVE_SCAN');
  Same(CommandDisassociate, BrcmValue_BRCMF_C_DISASSOC, 'BRCMF_C_DISASSOC');
  Same(CommandSetRoamTrigger, BrcmValue_BRCMF_C_SET_ROAM_TRIGGER, 'BRCMF_C_SET_ROAM_TRIGGER');
  Same(CommandSetCountry, BrcmValue_BRCMF_C_SET_COUNTRY, 'BRCMF_C_SET_COUNTRY');
  Same(CommandSetPowerManagement, BrcmValue_BRCMF_C_SET_PM, 'BRCMF_C_SET_PM');
  Same(CommandGetRevisionInformation, BrcmValue_BRCMF_C_GET_REVINFO, 'BRCMF_C_GET_REVINFO');
  Same(CommandSetScanChannelTime, BrcmValue_BRCMF_C_SET_SCAN_CHANNEL_TIME, 'BRCMF_C_SET_SCAN_CHANNEL_TIME');
  Same(CommandSetScanUnassociatedTime, BrcmValue_BRCMF_C_SET_SCAN_UNASSOC_TIME, 'BRCMF_C_SET_SCAN_UNASSOC_TIME');
  Same(CommandGetVariable, BrcmValue_BRCMF_C_GET_VAR, 'BRCMF_C_GET_VAR');
  Same(CommandSetVariable, BrcmValue_BRCMF_C_SET_VAR, 'BRCMF_C_SET_VAR');
  Same(BcdcDcmdError, BrcmValue_BCDC_DCMD_ERROR, 'BCDC_DCMD_ERROR');
  Same(BcdcDcmdSet, BrcmValue_BCDC_DCMD_SET, 'BCDC_DCMD_SET');
  Same(BcdcDcmdInterfaceMask, BrcmValue_BCDC_DCMD_IF_MASK, 'BCDC_DCMD_IF_MASK');
  Same(BcdcDcmdInterfaceShift, BrcmValue_BCDC_DCMD_IF_SHIFT, 'BCDC_DCMD_IF_SHIFT');
  Same(BcdcDcmdIdMask, BrcmValue_BCDC_DCMD_ID_MASK, 'BCDC_DCMD_ID_MASK');
  Same(BcdcDcmdIdShift, BrcmValue_BCDC_DCMD_ID_SHIFT, 'BCDC_DCMD_ID_SHIFT');
  Same(BcdcDcmdHeaderBytes, BrcmSize_brcmf_proto_bcdc_dcmd, 'sizeof(struct brcmf_proto_bcdc_dcmd)');
  Same(BcdcHeaderBytes, BrcmValue_BCDC_HEADER_LEN, 'BCDC_HEADER_LEN');
  Same(BcdcProtocolVersion, BrcmValue_BCDC_PROTO_VER, 'BCDC_PROTO_VER');
  Same(BcdcFlagVersionMask, BrcmValue_BCDC_FLAG_VER_MASK, 'BCDC_FLAG_VER_MASK');
  Same(BcdcFlagVersionShift, BrcmValue_BCDC_FLAG_VER_SHIFT, 'BCDC_FLAG_VER_SHIFT');
  Same(BcdcPriorityMask, BrcmValue_BCDC_PRIORITY_MASK, 'BCDC_PRIORITY_MASK');
  Same(BcdcFlag2InterfaceMask, BrcmValue_BCDC_FLAG2_IF_MASK, 'BCDC_FLAG2_IF_MASK');
  Same(BcdcRetries, BrcmValue_RETRIES, 'RETRIES');
  Same(TransmitIoctlMaximumBytes, BrcmValue_BRCMF_TX_IOCTL_MAX_MSG_SIZE, 'BRCMF_TX_IOCTL_MAX_MSG_SIZE');
  Same(DcmdSmallBytes, BrcmValue_BRCMF_DCMD_SMLEN, 'BRCMF_DCMD_SMLEN');
  Same(DcmdMediumBytes, BrcmValue_BRCMF_DCMD_MEDLEN, 'BRCMF_DCMD_MEDLEN');
  Same(DcmdMaximumBytes, BrcmValue_BRCMF_DCMD_MAXLEN, 'BRCMF_DCMD_MAXLEN');
  Same(EthernetTypeLinkControl, BrcmValue_ETH_P_LINK_CTL, 'ETH_P_LINK_CTL');
  Same(BcmilcpSubtypeVendorLong, BrcmValue_BCMILCP_SUBTYPE_VENDOR_LONG, 'BCMILCP_SUBTYPE_VENDOR_LONG');
  Same(BcmilcpBcmSubtypeEvent, BrcmValue_BCMILCP_BCM_SUBTYPE_EVENT, 'BCMILCP_BCM_SUBTYPE_EVENT');
  Same(EventMessageBytes, BrcmSize_brcmf_event_msg_be, 'sizeof(struct brcmf_event_msg_be)');
  Same(EventHeaderBytes, BrcmSize_brcmf_event, 'sizeof(struct brcmf_event)');
  Same(EventSetSsid, BrcmValue_BRCMF_E_SET_SSID, 'BRCMF_E_SET_SSID');
  Same(EventAuthentication, BrcmValue_BRCMF_E_AUTH, 'BRCMF_E_AUTH');
  Same(EventDeauthentication, BrcmValue_BRCMF_E_DEAUTH, 'BRCMF_E_DEAUTH');
  Same(EventDeauthenticationIndication, BrcmValue_BRCMF_E_DEAUTH_IND, 'BRCMF_E_DEAUTH_IND');
  Same(EventAssociation, BrcmValue_BRCMF_E_ASSOC, 'BRCMF_E_ASSOC');
  Same(EventDisassociation, BrcmValue_BRCMF_E_DISASSOC, 'BRCMF_E_DISASSOC');
  Same(EventDisassociationIndication, BrcmValue_BRCMF_E_DISASSOC_IND, 'BRCMF_E_DISASSOC_IND');
  Same(EventLink, BrcmValue_BRCMF_E_LINK, 'BRCMF_E_LINK');
  Same(EventPskSupplicant, BrcmValue_BRCMF_E_PSK_SUP, 'BRCMF_E_PSK_SUP');
  Same(EventInterface, BrcmValue_BRCMF_E_IF, 'BRCMF_E_IF');
  Same(EventEscanResult, BrcmValue_BRCMF_E_ESCAN_RESULT, 'BRCMF_E_ESCAN_RESULT');
  Same(EventStatusSuccess, BrcmValue_BRCMF_E_STATUS_SUCCESS, 'BRCMF_E_STATUS_SUCCESS');
  Same(EventStatusFail, BrcmValue_BRCMF_E_STATUS_FAIL, 'BRCMF_E_STATUS_FAIL');
  Same(EventStatusNoNetworks, BrcmValue_BRCMF_E_STATUS_NO_NETWORKS, 'BRCMF_E_STATUS_NO_NETWORKS');
  Same(EventStatusAbort, BrcmValue_BRCMF_E_STATUS_ABORT, 'BRCMF_E_STATUS_ABORT');
  Same(EventStatusPartial, BrcmValue_BRCMF_E_STATUS_PARTIAL, 'BRCMF_E_STATUS_PARTIAL');
  Same(EventMessageLink, BrcmValue_BRCMF_EVENT_MSG_LINK, 'BRCMF_EVENT_MSG_LINK');
end;

{ --- Firmware names and the NVRAM ----------------------------------------------------------------- }

procedure TestStationAudit;
begin
  { BroadcomWireless.Station: feature.h, feature.c, brcmu_wifi.h, defs.h, fwil_types.h, cfg80211.h,
    cfg80211.c, cyw/core.c and cyw/fwil_types.h. }
  Same(FeatureMbss, BrcmValue_BRCMF_FEAT_MBSS, 'BRCMF_FEAT_MBSS');
  Same(FeatureMchan, BrcmValue_BRCMF_FEAT_MCHAN, 'BRCMF_FEAT_MCHAN');
  Same(FeaturePno, BrcmValue_BRCMF_FEAT_PNO, 'BRCMF_FEAT_PNO');
  Same(FeatureWowl, BrcmValue_BRCMF_FEAT_WOWL, 'BRCMF_FEAT_WOWL');
  Same(FeatureP2p, BrcmValue_BRCMF_FEAT_P2P, 'BRCMF_FEAT_P2P');
  Same(FeatureRsdb, BrcmValue_BRCMF_FEAT_RSDB, 'BRCMF_FEAT_RSDB');
  Same(FeatureTdls, BrcmValue_BRCMF_FEAT_TDLS, 'BRCMF_FEAT_TDLS');
  Same(FeatureScanRandomMac, BrcmValue_BRCMF_FEAT_SCAN_RANDOM_MAC, 'BRCMF_FEAT_SCAN_RANDOM_MAC');
  Same(FeatureWowlNd, BrcmValue_BRCMF_FEAT_WOWL_ND, 'BRCMF_FEAT_WOWL_ND');
  Same(FeatureWowlGtk, BrcmValue_BRCMF_FEAT_WOWL_GTK, 'BRCMF_FEAT_WOWL_GTK');
  Same(FeatureWowlArpNd, BrcmValue_BRCMF_FEAT_WOWL_ARP_ND, 'BRCMF_FEAT_WOWL_ARP_ND');
  Same(FeatureMfp, BrcmValue_BRCMF_FEAT_MFP, 'BRCMF_FEAT_MFP');
  Same(FeatureGscan, BrcmValue_BRCMF_FEAT_GSCAN, 'BRCMF_FEAT_GSCAN');
  Same(FeatureFirmwareSupplicant, BrcmValue_BRCMF_FEAT_FWSUP, 'BRCMF_FEAT_FWSUP');
  Same(FeatureMonitor, BrcmValue_BRCMF_FEAT_MONITOR, 'BRCMF_FEAT_MONITOR');
  Same(FeatureMonitorFlag, BrcmValue_BRCMF_FEAT_MONITOR_FLAG, 'BRCMF_FEAT_MONITOR_FLAG');
  Same(FeatureMonitorRadiotap, BrcmValue_BRCMF_FEAT_MONITOR_FMT_RADIOTAP, 'BRCMF_FEAT_MONITOR_FMT_RADIOTAP');
  Same(FeatureMonitorHardwareHeader, BrcmValue_BRCMF_FEAT_MONITOR_FMT_HW_RX_HDR, 'BRCMF_FEAT_MONITOR_FMT_HW_RX_HDR');
  Same(FeatureDot11h, BrcmValue_BRCMF_FEAT_DOT11H, 'BRCMF_FEAT_DOT11H');
  Same(FeatureSae, BrcmValue_BRCMF_FEAT_SAE, 'BRCMF_FEAT_SAE');
  Same(FeatureFirmwareAuthenticator, BrcmValue_BRCMF_FEAT_FWAUTH, 'BRCMF_FEAT_FWAUTH');
  Same(FeatureDumpObss, BrcmValue_BRCMF_FEAT_DUMP_OBSS, 'BRCMF_FEAT_DUMP_OBSS');
  Same(FeatureScanV2, BrcmValue_BRCMF_FEAT_SCAN_V2, 'BRCMF_FEAT_SCAN_V2');
  Same(FeaturePmkidV2, BrcmValue_BRCMF_FEAT_PMKID_V2, 'BRCMF_FEAT_PMKID_V2');
  Same(FeaturePmkidV3, BrcmValue_BRCMF_FEAT_PMKID_V3, 'BRCMF_FEAT_PMKID_V3');
  Same(FeatureSaeExternal, BrcmValue_BRCMF_FEAT_SAE_EXT, 'BRCMF_FEAT_SAE_EXT');
  Same(FeatureCount, BrcmValue_BRCMF_FEAT_LAST, 'BRCMF_FEAT_LAST');
  Same(QuirkAutoAuthentication, BrcmValue_BRCMF_FEAT_QUIRK_AUTO_AUTH, 'BRCMF_FEAT_QUIRK_AUTO_AUTH');
  Same(QuirkNeedMpc, BrcmValue_BRCMF_FEAT_QUIRK_NEED_MPC, 'BRCMF_FEAT_QUIRK_NEED_MPC');
  Same(FirmwareUnsupported, BrcmValue_BRCMF_FW_UNSUPPORTED, 'BRCMF_FW_UNSUPPORTED');
  Same(MaximumCapabilityBytes, BrcmValue_MAX_CAPS_BUFFER_SIZE, 'MAX_CAPS_BUFFER_SIZE');
  Same(PfnMacAddressConfigVersion, BrcmValue_BRCMF_PFN_MACADDR_CFG_VER, 'BRCMF_PFN_MACADDR_CFG_VER');
  Same(WepEnabled, BrcmValue_WEP_ENABLED, 'WEP_ENABLED');
  Same(TkipEnabled, BrcmValue_TKIP_ENABLED, 'TKIP_ENABLED');
  Same(AesEnabled, BrcmValue_AES_ENABLED, 'AES_ENABLED');
  Same(WpaAuthDisabled, BrcmValue_WPA_AUTH_DISABLED, 'WPA_AUTH_DISABLED');
  Same(WpaAuthUnspecified, BrcmValue_WPA_AUTH_UNSPECIFIED, 'WPA_AUTH_UNSPECIFIED');
  Same(WpaAuthPsk, BrcmValue_WPA_AUTH_PSK, 'WPA_AUTH_PSK');
  Same(Wpa2AuthUnspecified, BrcmValue_WPA2_AUTH_UNSPECIFIED, 'WPA2_AUTH_UNSPECIFIED');
  Same(Wpa2AuthPsk, BrcmValue_WPA2_AUTH_PSK, 'WPA2_AUTH_PSK');
  Same(Wpa2Auth1XSha256, BrcmValue_WPA2_AUTH_1X_SHA256, 'WPA2_AUTH_1X_SHA256');
  Same(Wpa2AuthFastTransition, BrcmValue_WPA2_AUTH_FT, 'WPA2_AUTH_FT');
  Same(Wpa2AuthPskSha256, BrcmValue_WPA2_AUTH_PSK_SHA256, 'WPA2_AUTH_PSK_SHA256');
  Same(Wpa3AuthSaePsk, BrcmValue_WPA3_AUTH_SAE_PSK, 'WPA3_AUTH_SAE_PSK');
  Same(WfaAuthDpp, BrcmValue_WFA_AUTH_DPP, 'WFA_AUTH_DPP');
  Same(CryptoAlgorithmOff, BrcmValue_CRYPTO_ALGO_OFF, 'CRYPTO_ALGO_OFF');
  Same(CryptoAlgorithmWep1, BrcmValue_CRYPTO_ALGO_WEP1, 'CRYPTO_ALGO_WEP1');
  Same(CryptoAlgorithmTkip, BrcmValue_CRYPTO_ALGO_TKIP, 'CRYPTO_ALGO_TKIP');
  Same(CryptoAlgorithmWep128, BrcmValue_CRYPTO_ALGO_WEP128, 'CRYPTO_ALGO_WEP128');
  Same(CryptoAlgorithmAesCcm, BrcmValue_CRYPTO_ALGO_AES_CCM, 'CRYPTO_ALGO_AES_CCM');
  Same(BandAuto, BrcmValue_WLC_BAND_AUTO, 'WLC_BAND_AUTO');
  Same(Channel10MhzApart, BrcmValue_CH_10MHZ_APART, 'CH_10MHZ_APART');
  Same(Channel30MhzApart, BrcmValue_CH_30MHZ_APART, 'CH_30MHZ_APART');
  Same(Channel50MhzApart, BrcmValue_CH_50MHZ_APART, 'CH_50MHZ_APART');
  Same(Channel70MhzApart, BrcmValue_CH_70MHZ_APART, 'CH_70MHZ_APART');
  Same(MaximumChannel2Gigahertz, BrcmValue_CH_MAX_2G_CHANNEL, 'CH_MAX_2G_CHANNEL');
  Same(PowerManagementOff, BrcmValue_PM_OFF, 'PM_OFF');
  Same(PowerManagementFast, BrcmValue_PM_FAST, 'PM_FAST');
  Same(BandAll, BrcmValue_BRCM_BAND_ALL, 'BRCM_BAND_ALL');
  Same(PrimaryKey, BrcmValue_BRCMF_PRIMARY_KEY, 'BRCMF_PRIMARY_KEY');
  Same(MfpNone, BrcmValue_BRCMF_MFP_NONE, 'BRCMF_MFP_NONE');
  Same(MfpCapable, BrcmValue_BRCMF_MFP_CAPABLE, 'BRCMF_MFP_CAPABLE');
  Same(MfpRequired, BrcmValue_BRCMF_MFP_REQUIRED, 'BRCMF_MFP_REQUIRED');
  Same(ArpOffloadAgent, BrcmValue_BRCMF_ARP_OL_AGENT, 'BRCMF_ARP_OL_AGENT');
  Same(ArpOffloadPeerAutoReply, BrcmValue_BRCMF_ARP_OL_PEER_AUTO_REPLY, 'BRCMF_ARP_OL_PEER_AUTO_REPLY');
  Same(JoinPreferenceRssi, BrcmValue_BRCMF_JOIN_PREF_RSSI, 'BRCMF_JOIN_PREF_RSSI');
  Same(JoinPreferenceBand, BrcmValue_BRCMF_JOIN_PREF_BAND, 'BRCMF_JOIN_PREF_BAND');
  Same(JoinPreferenceRssiDelta, BrcmValue_BRCMF_JOIN_PREF_RSSI_DELTA, 'BRCMF_JOIN_PREF_RSSI_DELTA');
  Same(ScanParametersFixedBytes, BrcmValue_BRCMF_SCAN_PARAMS_FIXED_SIZE, 'BRCMF_SCAN_PARAMS_FIXED_SIZE');
  Same(ScanParametersV2FixedBytes, BrcmValue_BRCMF_SCAN_PARAMS_V2_FIXED_SIZE, 'BRCMF_SCAN_PARAMS_V2_FIXED_SIZE');
  Same(ScanParametersVersionV2, BrcmValue_BRCMF_SCAN_PARAMS_VERSION_V2, 'BRCMF_SCAN_PARAMS_VERSION_V2');
  Same(ScanParametersCountMask, BrcmValue_BRCMF_SCAN_PARAMS_COUNT_MASK, 'BRCMF_SCAN_PARAMS_COUNT_MASK');
  Same(ScanParametersSsidShift, BrcmValue_BRCMF_SCAN_PARAMS_NSSID_SHIFT, 'BRCMF_SCAN_PARAMS_NSSID_SHIFT');
  Same(BroadcomWireless.Station.ScanTypeActive, BrcmValue_BRCMF_SCANTYPE_ACTIVE, 'BRCMF_SCANTYPE_ACTIVE');
  Same(ScanTypePassive, BrcmValue_BRCMF_SCANTYPE_PASSIVE, 'BRCMF_SCANTYPE_PASSIVE');
  Same(Dot11BssTypeAny, BrcmValue_DOT11_BSSTYPE_ANY, 'DOT11_BSSTYPE_ANY');
  Same(BroadcomWireless.Station.EscanRequestVersion, BrcmValue_BRCMF_ESCAN_REQ_VERSION, 'BRCMF_ESCAN_REQ_VERSION');
  Same(EscanRequestVersionV2, BrcmValue_BRCMF_ESCAN_REQ_VERSION_V2, 'BRCMF_ESCAN_REQ_VERSION_V2');
  Same(BroadcomWireless.Station.EscanActionStart, BrcmValue_WL_ESCAN_ACTION_START, 'WL_ESCAN_ACTION_START');
  Same(SsidStructBytes, BrcmSize_brcmf_ssid_le, 'brcmf_ssid_le');
  Same(WsecKeyBytes, BrcmSize_brcmf_wsec_key_le, 'brcmf_wsec_key_le');
  Same(ScbValueBytes, BrcmSize_brcmf_scb_val_le, 'brcmf_scb_val_le');
  Same(RxManagementDataBytes, BrcmSize_brcmf_rx_mgmt_data, 'brcmf_rx_mgmt_data');
  Same(MaximumDefaultKeys, BrcmValue_BRCMF_MAX_DEFAULT_KEYS, 'BRCMF_MAX_DEFAULT_KEYS');
  Same(AssociationInformationMaximum, BrcmValue_WL_ASSOC_INFO_MAX, 'WL_ASSOC_INFO_MAX');
  Same(ExtraBufferMaximum, BrcmValue_WL_EXTRA_BUF_MAX, 'WL_EXTRA_BUF_MAX');
  Same(RoamTriggerLevel, BrcmValue_WL_ROAM_TRIGGER_LEVEL, 'WL_ROAM_TRIGGER_LEVEL');
  Same(RoamDelta, BrcmValue_WL_ROAM_DELTA, 'WL_ROAM_DELTA');
  Same(BeaconTimeoutRoamOn, BrcmValue_BRCMF_DEFAULT_BCN_TIMEOUT_ROAM_ON, 'BRCMF_DEFAULT_BCN_TIMEOUT_ROAM_ON');
  Same(BeaconTimeoutRoamOff, BrcmValue_BRCMF_DEFAULT_BCN_TIMEOUT_ROAM_OFF, 'BRCMF_DEFAULT_BCN_TIMEOUT_ROAM_OFF');
  Same(JoinActiveDwellMilliseconds, BrcmValue_BRCMF_SCAN_JOIN_ACTIVE_DWELL_TIME_MS, 'BRCMF_SCAN_JOIN_ACTIVE_DWELL_TIME_MS');
  Same(JoinPassiveDwellMilliseconds, BrcmValue_BRCMF_SCAN_JOIN_PASSIVE_DWELL_TIME_MS, 'BRCMF_SCAN_JOIN_PASSIVE_DWELL_TIME_MS');
  Same(JoinProbeIntervalMilliseconds, BrcmValue_BRCMF_SCAN_JOIN_PROBE_INTERVAL_MS, 'BRCMF_SCAN_JOIN_PROBE_INTERVAL_MS');
  Same(CypressEventExternalAuthenticationRequest, BrcmValue_BRCMF_CYW_E_EXT_AUTH_REQ, 'BRCMF_CYW_E_EXT_AUTH_REQ');
  Same(CypressEventExternalAuthenticationFrame, BrcmValue_BRCMF_CYW_E_EXT_AUTH_FRAME_RX, 'BRCMF_CYW_E_EXT_AUTH_FRAME_RX');
  Same(CypressEventManagementFrameStatus, BrcmValue_BRCMF_CYW_E_MGMT_FRAME_TXS, 'BRCMF_CYW_E_MGMT_FRAME_TXS');
  Same(CypressEventManagementFrameOffChannel, BrcmValue_BRCMF_CYW_E_MGMT_FRAME_TXS_OC, 'BRCMF_CYW_E_MGMT_FRAME_TXS_OC');
  Same(CypressEventCount, BrcmValue_BRCMF_CYW_E_LAST, 'BRCMF_CYW_E_LAST');
  Same(ManagementAuthenticationDwellMilliseconds, BrcmValue_MGMT_AUTH_FRAME_DWELL_TIME, 'MGMT_AUTH_FRAME_DWELL_TIME');
  Same(ExternalAuthenticationFail, BrcmValue_BRCMF_EXTAUTH_FAIL, 'BRCMF_EXTAUTH_FAIL');
  Same(ExternalAuthenticationSuccess, BrcmValue_BRCMF_EXTAUTH_SUCCESS, 'BRCMF_EXTAUTH_SUCCESS');
  Same(AuthenticationRequestStatusBytes, BrcmSize_brcmf_auth_req_status_le, 'brcmf_auth_req_status_le');
  Same(ManagementFrameParametersBytes, BrcmAt_brcmf_mf_params_le_data, 'brcmf_mf_params_le_data');
  Same(EventMessagesExtendedVersion, BrcmValue_EVENTMSGS_VER, 'EVENTMSGS_VER');
  Same(EventMessagesExtendedSetMask, BrcmValue_CYW_EVENTMSGS_SET_MASK, 'CYW_EVENTMSGS_SET_MASK');
  Same(EventAssociationIndication, BrcmValue_BRCMF_E_ASSOC_IND, 'BRCMF_E_ASSOC_IND');
  Same(EventReassociationIndication, BrcmValue_BRCMF_E_REASSOC_IND, 'BRCMF_E_REASSOC_IND');
  Same(EventMicError, BrcmValue_BRCMF_E_MIC_ERROR, 'BRCMF_E_MIC_ERROR');
  Same(EventRoam, BrcmValue_BRCMF_E_ROAM, 'BRCMF_E_ROAM');
  Same(EventStatusFirmwareSupplicantCompleted, BrcmValue_BRCMF_E_STATUS_FWSUP_COMPLETED, 'BRCMF_E_STATUS_FWSUP_COMPLETED');
  Same(CommandSetPowerManagement, BrcmValue_BRCMF_C_SET_PM, 'BRCMF_C_SET_PM');
  Same(CommandDisassociate, BrcmValue_BRCMF_C_DISASSOC, 'BRCMF_C_DISASSOC');
  Same(CommandSetRoamTrigger, BrcmValue_BRCMF_C_SET_ROAM_TRIGGER, 'BRCMF_C_SET_ROAM_TRIGGER');
  Same(CommandSetSsid, BrcmValue_BRCMF_C_SET_SSID, 'BRCMF_C_SET_SSID');
  Same(CommandGetBssid, BrcmValue_BRCMF_C_GET_BSSID, 'BRCMF_C_GET_BSSID');
  Same(CommandSetInfrastructure, BrcmValue_BRCMF_C_SET_INFRA, 'BRCMF_C_SET_INFRA');
  Same(CommandGetVersion, BrcmValue_BRCMF_C_GET_VERSION, 'BRCMF_C_GET_VERSION');
end;

procedure TestFirmwareNames;
var
  Names: TBroadcomFirmwareNames;
  Board: array[0..95] of Char;
  Text: AnsiString;
  Output: array[0..1023] of Byte;
  Used: LongWord;
  Address: array[0..5] of Byte = ($DC, $A6, $32, $01, $02, $03);
  Stripped: AnsiString;
begin
  MakeBoardType('raspberrypi,5-model-b', @Board[0], SizeOf(Board));
  Check(StrComp(@Board[0], 'raspberrypi,5-model-b') = 0, 'the board type is the root compatible');
  MakeBoardType('vendor,board/rev2', @Board[0], SizeOf(Board));
  Check(StrComp(@Board[0], 'vendor,board-rev2') = 0, 'of.c: a / in the board type becomes -');
  Check(MakeSdioFirmwareNames($4345, 6, 'raspberrypi,5-model-b', Names), 'the 4345 rev 6 has a firmware name');
  Check(StrComp(@Names.Base[0], 'brcm/brcmfmac43455-sdio') = 0, 'BRCMF_FW_DEF(43455, "brcmfmac43455-sdio")');
  Check(StrComp(@Names.BoardCode[0], 'brcm/brcmfmac43455-sdio.raspberrypi,5-model-b.bin') = 0,
    'the board''s image name first');
  Check(StrComp(@Names.Code[0], 'brcm/brcmfmac43455-sdio.bin') = 0, 'then the plain one');
  Check(StrComp(@Names.BoardNvram[0], 'brcm/brcmfmac43455-sdio.raspberrypi,5-model-b.txt') = 0, 'the board''s NVRAM');
  Check(StrComp(@Names.Clm[0], 'brcm/brcmfmac43455-sdio.clm_blob') = 0, 'the CLM blob');
  Check(MakeSdioFirmwareNames($4345, 9, nil, Names) and (StrComp(@Names.Base[0], 'brcm/brcmfmac43456-sdio') = 0),
    'the 4345 rev 9 is brcmfmac43456-sdio (0x00000200)');
  Check(StrComp(@Names.BoardCode[0], '') = 0, 'no board: no board names');
  Check(not MakeSdioFirmwareNames($4345, 3, nil, Names), 'the 4345 rev 3 has no entry (0xFFFFFDC0)');

  { firmware.c's brcmf_fw_strip_nvram: comments and blank lines dropped,
    entries NUL-separated, boardrev added, macaddr replaced, padded to 4
    bytes and the length token at the end. }
  Text := '# comment'#10'boardtype=0x6e4'#10#10'macaddr=00:90:4c:c5:12:38'#10'  aa=1 # tail'#10;
  Used := StripNvram(PByte(Text), Length(Text), @Address[0], @Output[0], SizeOf(Output));
  Check(Used > 0, 'the NVRAM strips');
  SetString(Stripped, PChar(@Output[0]), Used);
  Check(Pos('boardtype=0x6e4'#0, Stripped) = 1, 'the first entry');
  Check(Pos('macaddr=dc:a6:32:01:02:03'#0, Stripped) > 0, 'the platform MAC address replaces macaddr');
  Check(Pos('aa=1 '#0, Stripped) > 0, 'leading spaces skipped; a value ends at the #, its space kept');
  Check(Pos('boardrev=0xff'#0, Stripped) > 0, 'boardrev=0xff added when missing');
  Check(Used mod 4 = 0, 'padded to 4 bytes');
  Check((Output[Used - 4] or (Output[Used - 3] shl 8)) = (Used div 4 - 1), 'the token''s low half is the word count');
  Check((Output[Used - 2] or (Output[Used - 1] shl 8)) = Word(not (Used div 4 - 1)), 'its high half the complement');
end;

{ --- The modelled CYW43455 ------------------------------------------------------------------------ }

const
  ModelChipId = $4345 or (6 shl 16) or (1 shl 28);
  ModelCommonBase = $18000000;
  ModelD11Base = $18001000;
  ModelCr4Base = $18002000;
  ModelSdioBase = $18004000;
  ModelWrapperOffset = $100000;
  ModelEromBase = $18300000;
  ModelRamBase = $198000;
  ModelRamSize = $C8000;
  ModelMac: array[0..5] of Byte = ($B8, $27, $EB, $11, $22, $33);
  { The access point the modelled firmware joins. }
  ModelAp: array[0..5] of Byte = ($02, $00, $00, $00, $AB, $01);
  { What assoc_req_ies and assoc_resp_ies answer. }
  ModelRequestElements: array[0..5] of Byte = ($00, $04, $48, $6F, $6D, $65);
  ModelResponseElements: array[0..9] of Byte = ($01, $08, $82, $84, $8B, $96, $0C, $12, $18, $24);

type
  TRegister = record
    Address: LongWord;
    Value: LongWord;
  end;

  TOutgoing = record
    Bytes: array of Byte;
  end;

  TChipModel = class(TSdioCardModel)
  public
    Function1: array[$10000..$1001F] of Byte;
    Window: LongWord;
    Registers: array of TRegister;
    Ram: array of Byte;
    Vector: array[0..3] of Byte;
    Erom: array of LongWord;
    ReadWord: LongWord;
    ReadWordAddress: LongWord;
    WriteWord: LongWord;
    Running: Boolean;
    InterruptStatus: LongWord;
    HostInterruptMask: LongWord;
    MailboxData: LongWord;
    Outgoing: array of TOutgoing;
    OutgoingRead: LongWord;
    ReceiveSequence: Byte;
    TransmitSequence: Byte;
    CommandsSeen: TStringList;
    { The sets the host sent: their iovar name (or C and the command) and
      what follows the name. }
    SetNames: array of AnsiString;
    SetData: array of array of Byte;
    { The data channel's frames from the host (after the SDPCM header). }
    DataFrames: array of array of Byte;
    FramesFromHost: Integer;
    BadFrames: Integer;
    constructor Create;
    destructor Destroy; override;
    function ReadFunction(Fn: Integer; Address: LongWord): Byte; override;
    procedure WriteFunction(Fn: Integer; Address: LongWord; Value: Byte); override;
    procedure TransferFunction(Fn: Integer; Address: LongWord; Increment, Write: Boolean; Buffer: PByte;
      Count: LongWord); override;
    function GetRegister(Address: LongWord): LongWord;
    procedure SetRegister(Address, Value: LongWord);
    function ReadBackplane(Address: LongWord): LongWord;
    procedure WriteBackplane(Address, Value: LongWord);
    procedure AddCore(Id: Word; Revision: Byte; Base: LongWord; MasterWrappers: Byte);
    procedure HostFrame(Frame: PByte; FrameBytes: LongWord);
    procedure Answer(Channel: Byte; const Payload: array of Byte);
    procedure SendEvent(Code, Status: LongWord; const Data: array of Byte);
    procedure SendEventFrom(Code, Status, Flags, Reason: LongWord; const From: array of Byte;
      const Data: array of Byte);
    function LastSet(const Name: AnsiString; out Data: TBytes): Boolean;
    procedure SendData(const Ethernet: array of Byte);
  end;

constructor TChipModel.Create;
begin
  inherited Create(2);
  CommandsSeen := TStringList.Create;
  SetLength(Ram, ModelRamSize);
  { The EROM: chipcommon, 802.11, ARM CR4 (with a master port), the
    SDIO device core, the end. }
  AddCore(CoreChipCommon, 43, ModelCommonBase, 0);
  AddCore(Core80211, 42, ModelD11Base, 1);
  AddCore(CoreArmCr4, 7, ModelCr4Base, 1);
  AddCore(CoreSdioDevice, 21, ModelSdioBase, 1);
  SetLength(Erom, Length(Erom) + 1);
  Erom[High(Erom)] := DmpDescriptorEndOfTable;
end;

destructor TChipModel.Destroy;
begin
  CommandsSeen.Free;
  inherited Destroy;
end;

procedure TChipModel.AddCore(Id: Word; Revision: Byte; Base: LongWord; MasterWrappers: Byte);
var
  Count: Integer;
begin
  Count := Length(Erom);
  SetLength(Erom, Count + 5);
  { CIA: the part number; CIB: the revision and the wrapper counts. }
  Erom[Count] := (LongWord(Id) shl DmpComponentPartNumberShift) or DmpDescriptorComponent;
  Erom[Count + 1] := (LongWord(Revision) shl DmpComponentRevisionShift) or
    (LongWord(MasterWrappers) shl DmpComponentMasterWrappersShift) or (1 shl DmpComponentSlaveWrappersShift) or
    DmpDescriptorComponent;
  if MasterWrappers > 0 then
  begin
    Erom[Count + 2] := DmpDescriptorMasterPort;
    Erom[Count + 3] := Base or (DmpSlaveTypeSlave shl DmpSlaveTypeShift) or DmpDescriptorAddress;
    Erom[Count + 4] := (Base + ModelWrapperOffset) or (DmpSlaveTypeMasterWrapper shl DmpSlaveTypeShift) or
      DmpDescriptorAddress;
  end
  else
  begin
    Erom[Count + 2] := Base or (DmpSlaveTypeSlave shl DmpSlaveTypeShift) or DmpDescriptorAddress;
    Erom[Count + 3] := (Base + ModelWrapperOffset) or (DmpSlaveTypeSlaveWrapper shl DmpSlaveTypeShift) or
      DmpDescriptorAddress;
    SetLength(Erom, Count + 4);
  end;
end;

function TChipModel.GetRegister(Address: LongWord): LongWord;
var
  Index: Integer;
begin
  for Index := 0 to High(Registers) do
    if Registers[Index].Address = Address then
      Exit(Registers[Index].Value);
  Result := 0;
end;

procedure TChipModel.SetRegister(Address, Value: LongWord);
var
  Index: Integer;
begin
  for Index := 0 to High(Registers) do
    if Registers[Index].Address = Address then
    begin
      Registers[Index].Value := Value;
      Exit;
    end;
  SetLength(Registers, Length(Registers) + 1);
  Registers[High(Registers)].Address := Address;
  Registers[High(Registers)].Value := Value;
end;

function TChipModel.ReadBackplane(Address: LongWord): LongWord;
begin
  if (Address >= ModelEromBase) and (Address < ModelEromBase + LongWord(Length(Erom)) * 4) then
    Exit(Erom[(Address - ModelEromBase) div 4]);
  case Address of
    ModelCommonBase + ChipCommonChipId:
      Result := ModelChipId;
    ModelCommonBase + ChipCommonCapabilities:
      Result := CcCapabilityPmu;
    ModelCommonBase + ChipCommonEromPointer:
      Result := ModelEromBase;
    ModelCommonBase + ChipCommonPmuCapabilities:
      { PMU revision 16: not save/restore capable. }
      Result := 16;
    ModelCr4Base + ArmCr4Capabilities:
      Result := 1;
    ModelCr4Base + ArmCr4BankInformation:
      Result := ModelRamSize div ArmCr4BankSizeMultiplier - 1;
    ModelSdioBase + SdioCoreInterruptStatus:
      Result := InterruptStatus;
    ModelSdioBase + SdioCoreHostInterruptMask:
      Result := HostInterruptMask;
  else
    Result := GetRegister(Address);
  end;
end;

procedure TChipModel.WriteBackplane(Address, Value: LongWord);
begin
  case Address of
    ModelSdioBase + SdioCoreInterruptStatus:
      InterruptStatus := InterruptStatus and not Value;
    ModelSdioBase + SdioCoreHostInterruptMask:
      HostInterruptMask := Value;
    ModelSdioBase + SdioCoreToSbMailboxData:
      MailboxData := Value;
  else
    SetRegister(Address, Value);
  end;
  { The CR4 let go: halt cleared, out of reset, the clock on. }
  if (Address = ModelCr4Base + ModelWrapperOffset + BcmaIoctl) and (Value = BcmaIoctlClock) and
    (GetRegister(ModelCr4Base + ModelWrapperOffset + BcmaResetControl) = 0) then
    Running := True;
end;

function TChipModel.ReadFunction(Fn: Integer; Address: LongWord): Byte;
var
  Full, Word_: LongWord;
begin
  Result := 0;
  if Fn <> 1 then
    Exit;
  if (Address >= $10000) and (Address <= $1001F) then
  begin
    Result := Function1[Address];
    if Address = SbsdioFunction1ChipClockCsr then
    begin
      Result := Result and not SbsdioAvailableBits;
      if (Function1[Address] and (SbsdioAlpAvailableRequest or SbsdioForceAlp or SbsdioHtAvailableRequest or
        SbsdioForceHt)) <> 0 then
        Result := Result or SbsdioAlpAvailable;
      if Running and ((Function1[Address] and (SbsdioHtAvailableRequest or SbsdioForceHt)) <> 0) then
        Result := Result or SbsdioHtAvailable;
    end;
    Exit;
  end;
  if (Address and SbsdioSbAccess24ByteFlag) = 0 then
    Exit;
  Full := Window or (Address and SbsdioSbOffsetAddressMask);
  if (Full >= ModelRamBase) and (Full < ModelRamBase + ModelRamSize) then
    Exit(Ram[Full - ModelRamBase]);
  if Full < 4 then
    Exit(Vector[Full]);
  if (Full and 3) = 0 then
  begin
    ReadWord := ReadBackplane(Full);
    ReadWordAddress := Full;
  end;
  Word_ := ReadWord;
  if ReadWordAddress <> (Full and not LongWord(3)) then
    Word_ := ReadBackplane(Full and not LongWord(3));
  Result := (Word_ shr ((Full and 3) * 8)) and $FF;
end;

procedure TChipModel.WriteFunction(Fn: Integer; Address: LongWord; Value: Byte);
var
  Full: LongWord;
begin
  if Fn <> 1 then
    Exit;
  if (Address >= $10000) and (Address <= $1001F) then
  begin
    Function1[Address] := Value;
    if (Address >= SbsdioFunction1SbAddressLow) and (Address <= SbsdioFunction1SbAddressLow + 2) then
      Window := ((LongWord(Function1[SbsdioFunction1SbAddressLow]) shl 8) or
        (LongWord(Function1[SbsdioFunction1SbAddressLow + 1]) shl 16) or
        (LongWord(Function1[SbsdioFunction1SbAddressLow + 2]) shl 24)) and SbsdioSbWindowMask;
    Exit;
  end;
  if (Address and SbsdioSbAccess24ByteFlag) = 0 then
    Exit;
  Full := Window or (Address and SbsdioSbOffsetAddressMask);
  if (Full >= ModelRamBase) and (Full < ModelRamBase + ModelRamSize) then
  begin
    Ram[Full - ModelRamBase] := Value;
    Exit;
  end;
  if Full < 4 then
  begin
    Vector[Full] := Value;
    Exit;
  end;
  WriteWord := (WriteWord and not (LongWord($FF) shl ((Full and 3) * 8))) or (LongWord(Value) shl ((Full and 3) * 8));
  if (Full and 3) = 3 then
    WriteBackplane(Full and not LongWord(3), WriteWord);
end;

procedure TChipModel.TransferFunction(Fn: Integer; Address: LongWord; Increment, Write: Boolean; Buffer: PByte;
  Count: LongWord);
var
  Index: LongWord;
  Frame: ^TOutgoing;
begin
  if Fn <> 2 then
  begin
    inherited TransferFunction(Fn, Address, Increment, Write, Buffer, Count);
    Exit;
  end;
  if Write then
  begin
    HostFrame(Buffer, Count);
    Exit;
  end;
  { The receive FIFO: the frame at its head, zeros past its end; a read
    that reaches the end takes it off. }
  FillChar(Buffer^, Count, 0);
  if Length(Outgoing) = 0 then
    Exit;
  Frame := @Outgoing[0];
  Index := 0;
  while (Index < Count) and (OutgoingRead + Index < LongWord(Length(Frame^.Bytes))) do
  begin
    Buffer[Index] := Frame^.Bytes[OutgoingRead + Index];
    Inc(Index);
  end;
  Inc(OutgoingRead, Count);
  if OutgoingRead >= LongWord(Length(Frame^.Bytes)) then
  begin
    Delete(Outgoing, 0, 1);
    OutgoingRead := 0;
  end;
  if Length(Outgoing) = 0 then
    InterruptStatus := InterruptStatus and not LongWord(InterruptHostFrameIndication);
end;

{ An SDPCM frame on the channel, sequence numbered, the window open 8
  ahead of the host's last sequence. }
procedure TChipModel.Answer(Channel: Byte; const Payload: array of Byte);
var
  Frame: TOutgoing;
  Total: LongWord;
begin
  Total := SdpcmHeaderBytes + Length(Payload);
  SetLength(Frame.Bytes, Total);
  Frame.Bytes[0] := Total and $FF;
  Frame.Bytes[1] := Total shr 8;
  Frame.Bytes[2] := (not Total) and $FF;
  Frame.Bytes[3] := ((not Total) shr 8) and $FF;
  Frame.Bytes[4] := TransmitSequence;
  Frame.Bytes[5] := Channel;
  Frame.Bytes[6] := 0;
  Frame.Bytes[7] := SdpcmHeaderBytes;
  Frame.Bytes[8] := 0;
  Frame.Bytes[9] := Byte(ReceiveSequence + 8);
  Frame.Bytes[10] := 0;
  Frame.Bytes[11] := 0;
  if Length(Payload) > 0 then
    Move(Payload[0], Frame.Bytes[SdpcmHeaderBytes], Length(Payload));
  Inc(TransmitSequence);
  SetLength(Outgoing, Length(Outgoing) + 1);
  Outgoing[High(Outgoing)] := Frame;
  InterruptStatus := InterruptStatus or InterruptHostFrameIndication;
end;

procedure TChipModel.SendEvent(Code, Status: LongWord; const Data: array of Byte);
begin
  SendEventFrom(Code, Status, 0, 0, ModelMac, Data);
end;

function TChipModel.LastSet(const Name: AnsiString; out Data: TBytes): Boolean;
var
  Index: Integer;
begin
  Data := nil;
  for Index := High(SetNames) downto 0 do
    if SetNames[Index] = Name then
    begin
      Data := SetData[Index];
      Exit(True);
    end;
  Result := False;
end;

procedure TChipModel.SendData(const Ethernet: array of Byte);
var
  Payload: array of Byte;
begin
  SetLength(Payload, BcdcHeaderBytes + Length(Ethernet));
  FillChar(Payload[0], Length(Payload), 0);
  Payload[0] := BcdcProtocolVersion shl BcdcFlagVersionShift;
  Move(Ethernet[0], Payload[BcdcHeaderBytes], Length(Ethernet));
  Answer(SdpcmDataChannel, Payload);
end;

procedure TChipModel.SendEventFrom(Code, Status, Flags, Reason: LongWord; const From: array of Byte;
  const Data: array of Byte);
var
  Payload: array of Byte;
  Event: PByte;
  Total: Integer;
  procedure Be16(At: PByte; Value: Word);
  begin
    At[0] := Value shr 8;
    At[1] := Value and $FF;
  end;
  procedure Be32(At: PByte; Value: LongWord);
  begin
    At[0] := Value shr 24;
    At[1] := (Value shr 16) and $FF;
    At[2] := (Value shr 8) and $FF;
    At[3] := Value and $FF;
  end;
begin
  Total := BcdcHeaderBytes + EventHeaderBytes + Length(Data);
  SetLength(Payload, Total);
  FillChar(Payload[0], Total, 0);
  Payload[0] := BcdcProtocolVersion shl BcdcFlagVersionShift;
  Event := @Payload[BcdcHeaderBytes];
  FillChar(Event[0], 6, $FF);
  Move(ModelMac[0], Event[6], 6);
  Be16(Event + 12, EthernetTypeLinkControl);
  Be16(Event + 14, BcmilcpSubtypeVendorLong);
  Be16(Event + 16, EventMessageBytes + Length(Data));
  Event[18] := 0;
  Event[19] := $00;
  Event[20] := $10;
  Event[21] := $18;
  Be16(Event + 22, BcmilcpBcmSubtypeEvent);
  Be16(Event + 24, 2);
  Be16(Event + 26, Flags);
  Be32(Event + 28, Code);
  Be32(Event + 32, Status);
  Be32(Event + 36, Reason);
  Be32(Event + 44, Length(Data));
  Move(From[0], Event[48], 6);
  if Length(Data) > 0 then
    Move(Data[0], Event[EventHeaderBytes], Length(Data));
  Answer(SdpcmEventChannel, Payload);
end;

procedure TChipModel.HostFrame(Frame: PByte; FrameBytes: LongWord);
var
  FrameLength, Check_, Software, Command, DataLength, Flags: LongWord;
  Channel, Offset: Byte;
  Dcmd, Data: PByte;
  Name: AnsiString;
  Reply: array of Byte;
  ReplyData: array of Byte;
  Info: array of Byte;
  Results: array of Byte;
  Remembered: TBytes;
  Text: AnsiString;
begin
  Inc(FramesFromHost);
  FrameLength := Frame[0] or (Frame[1] shl 8);
  Check_ := Frame[2] or (Frame[3] shl 8);
  if (Word(FrameLength xor Check_) <> $FFFF) or (FrameLength > FrameBytes) then
  begin
    Inc(BadFrames);
    Exit;
  end;
  Software := Frame[4] or (Frame[5] shl 8) or (Frame[6] shl 16) or (LongWord(Frame[7]) shl 24);
  ReceiveSequence := Software and $FF;
  Channel := (Software shr 8) and $F;
  Offset := Software shr 24;
  if Channel = SdpcmDataChannel then
  begin
    SetLength(DataFrames, System.Length(DataFrames) + 1);
    SetLength(DataFrames[High(DataFrames)], FrameLength - Offset);
    Move(Frame[Offset], DataFrames[High(DataFrames)][0], FrameLength - Offset);
    Exit;
  end;
  if Channel <> SdpcmControlChannel then
    Exit;
  Dcmd := Frame + Offset;
  Command := Dcmd[0] or (Dcmd[1] shl 8) or (Dcmd[2] shl 16) or (LongWord(Dcmd[3]) shl 24);
  DataLength := Dcmd[4] or (Dcmd[5] shl 8) or (Dcmd[6] shl 16) or (LongWord(Dcmd[7]) shl 24);
  Flags := Dcmd[8] or (Dcmd[9] shl 8) or (Dcmd[10] shl 16) or (LongWord(Dcmd[11]) shl 24);
  Data := Dcmd + BcdcDcmdHeaderBytes;
  Name := '';
  if (Command = CommandGetVariable) or (Command = CommandSetVariable) then
    Name := StrPas(PChar(Data));
  if Name <> '' then
    CommandsSeen.Add(Format('%d %s', [Command, Name]))
  else
    CommandsSeen.Add(IntToStr(Command));
  if (Flags and BcdcDcmdSet) <> 0 then
  begin
    SetLength(SetNames, System.Length(SetNames) + 1);
    SetLength(SetData, System.Length(SetData) + 1);
    if Command = CommandSetVariable then
    begin
      SetNames[High(SetNames)] := Name;
      if DataLength > LongWord(System.Length(Name)) + 1 then
      begin
        SetLength(SetData[High(SetData)], DataLength - LongWord(System.Length(Name)) - 1);
        Move(Data[System.Length(Name) + 1], SetData[High(SetData)][0], System.Length(SetData[High(SetData)]));
      end;
    end
    else
    begin
      SetNames[High(SetNames)] := 'C' + IntToStr(Command);
      SetLength(SetData[High(SetData)], DataLength);
      if DataLength > 0 then
        Move(Data[0], SetData[High(SetData)][0], DataLength);
    end;
  end;
  { The answer: the same header and the data the get asks for. }
  SetLength(ReplyData, DataLength);
  if DataLength > 0 then
    FillChar(ReplyData[0], DataLength, 0);
  if Command = CommandGetVariable then
  begin
    Text := '';
    if Name = 'cur_etheraddr' then
      Move(ModelMac[0], ReplyData[0], 6)
    else if Name = 'ver' then
      Text := 'wl0: Jan  4 2021 19:56:29 version 7.45.229 (617f1f5 CY) FWID 01-2dbd9d2e'#10
    else if Name = 'clmver' then
      Text := 'API: 12.2'#10'Data: 9.10.105'#10
    else if (Name = 'assoc_info') and (DataLength >= 8) then
    begin
      ReplyData[0] := System.Length(ModelRequestElements);
      ReplyData[4] := System.Length(ModelResponseElements);
    end
    else if Name = 'assoc_req_ies' then
      Move(ModelRequestElements[0], ReplyData[0], System.Length(ModelRequestElements))
    else if Name = 'assoc_resp_ies' then
      Move(ModelResponseElements[0], ReplyData[0], System.Length(ModelResponseElements))
    { The firmware keeps what was set: a get answers it. }
    else if LastSet(Name, Remembered) and (System.Length(Remembered) > 0) and
      (LongWord(System.Length(Remembered)) <= DataLength) then
      Move(Remembered[0], ReplyData[0], System.Length(Remembered));
    if (Text <> '') and (LongWord(System.Length(Text)) < DataLength) then
      Move(Text[1], ReplyData[0], System.Length(Text));
  end;
  SetLength(Reply, BcdcDcmdHeaderBytes + DataLength);
  Move(Dcmd[0], Reply[0], BcdcDcmdHeaderBytes);
  if DataLength > 0 then
    Move(ReplyData[0], Reply[BcdcDcmdHeaderBytes], DataLength);
  Reply[8] := Flags and $FF;
  Answer(SdpcmControlChannel, Reply);
  if (Command = CommandSetVariable) and (Name = 'escan') then
  begin
    { One BSS, then the scan's end. }
    SetLength(Info, $80 + 8);
    FillChar(Info[0], System.Length(Info), 0);
    Info[4] := System.Length(Info);
    Info[8] := $02;
    Info[13] := $AB;
    Info[$12] := 4;
    Move(PChar('Home')^, Info[$13], 4);
    Info[$48] := 6;
    Info[$58] := 6;
    Info[$4E] := $C4;
    Info[$4F] := $FF;
    Info[$74] := $80;
    Info[$78] := 8;
    Info[$80] := 0;
    Info[$81] := 4;
    Move(PChar('Home')^, Info[$82], 4);
    Info[$86] := 1;
    Info[$87] := 0;
    SetLength(Results, $0C + System.Length(Info));
    FillChar(Results[0], System.Length(Results), 0);
    Results[0] := System.Length(Results);
    Results[4] := 1;
    Results[8] := $34;
    Results[9] := $12;
    Results[$0A] := 1;
    Move(Info[0], Results[$0C], System.Length(Info));
    SendEvent(EventEscanResult, EventStatusPartial, Results);
    SendEvent(EventEscanResult, EventStatusSuccess, []);
  end;
  { The join: the association's SET_SSID success, the link up, then the
    access point's first EAPOL frame. }
  if (Command = CommandSetVariable) and (Name = 'join') then
  begin
    SendEventFrom(EventSetSsid, EventStatusSuccess, 0, 0, ModelAp, []);
    SendEventFrom(EventLink, EventStatusSuccess, EventMessageLink, 0, ModelAp, []);
    SendData([ModelMac[0], ModelMac[1], ModelMac[2], ModelMac[3], ModelMac[4], ModelMac[5],
      ModelAp[0], ModelAp[1], ModelAp[2], ModelAp[3], ModelAp[4], ModelAp[5], $88, $8E,
      $02, $03, $00, $5F, $02, $00, $8A]);
  end;
end;

{ --- The test's upper layer ------------------------------------------------------------------------ }

var
  Model: TChipModel;
  TestBus: TBroadcomSdioBus;
  Events: array of TBroadcomEvent;
  EventBytes: array of array of Byte;
  DataFromFirmware: array of array of Byte;

procedure TestReceive(Context: Pointer; Frame: PByte; Length: Integer; IsEvent: Boolean);
var
  Offset, InterfaceIndex: Integer;
  Event: TBroadcomEvent;
begin
  Offset := PullBcdcHeader(Frame, Length, InterfaceIndex);
  if Offset < 0 then
    Exit;
  if not IsEvent then
  begin
    SetLength(DataFromFirmware, System.Length(DataFromFirmware) + 1);
    SetLength(DataFromFirmware[High(DataFromFirmware)], Length - Offset);
    Move(Frame[Offset], DataFromFirmware[High(DataFromFirmware)][0], Length - Offset);
    Exit;
  end;
  if ParseEvent(Frame + Offset, Length - Offset, Event) then
  begin
    SetLength(EventBytes, System.Length(EventBytes) + 1);
    SetLength(EventBytes[High(EventBytes)], Event.DataLength);
    if Event.DataLength > 0 then
      Move(Event.Data^, EventBytes[High(EventBytes)][0], Event.DataLength);
    SetLength(Events, System.Length(Events) + 1);
    Events[High(Events)] := Event;
  end;
end;

procedure TestWake(Context: Pointer);
begin
end;

function TestWait(Context: Pointer; Flag: PBoolean; Wanted: Boolean; Milliseconds: LongWord): Boolean;
var
  Round: Integer;
begin
  for Round := 1 to 20 do
  begin
    if Flag^ = Wanted then
      Exit(True);
    PollSdioBus(@TestBus);
    RunSdioBusDpc(@TestBus);
  end;
  Result := Flag^ = Wanted;
end;

function TestSendControl(Context: Pointer; Frame: PByte; Length: LongWord): LongInt;
begin
  Result := SdioBusSendControl(@TestBus, Frame, Length);
end;

function TestReceiveControl(Context: Pointer; Buffer: PByte; Capacity: LongWord): LongInt;
begin
  Result := SdioBusReceiveControl(@TestBus, Buffer, Capacity);
end;

{ --- The station against the modelled firmware ------------------------------------------------------ }

var
  ConnectDoneCount: Integer;
  ConnectDoneStatus: Word;
  ConnectDoneBssid: array[0..5] of Byte;
  ConnectDoneResponse: array of Byte;
  DisconnectedCount: Integer;
  DisconnectedReason: Word;
  DisconnectedLocally: Boolean;

procedure TestConnectDone(Context: Pointer; Status: Word; Bssid: PByte; Response: PByte; ResponseLength: Integer);
begin
  Inc(ConnectDoneCount);
  ConnectDoneStatus := Status;
  Move(Bssid^, ConnectDoneBssid[0], 6);
  SetLength(ConnectDoneResponse, ResponseLength);
  if ResponseLength > 0 then
    Move(Response^, ConnectDoneResponse[0], ResponseLength);
end;

procedure TestDisconnected(Context: Pointer; Reason: Word; LocallyGenerated: Boolean);
begin
  Inc(DisconnectedCount);
  DisconnectedReason := Reason;
  DisconnectedLocally := LocallyGenerated;
end;

procedure PumpBus;
var
  Round: Integer;
begin
  for Round := 1 to 6 do
  begin
    PollSdioBus(@TestBus);
    RunSdioBusDpc(@TestBus);
  end;
end;

{ The event worker: the events the DPC collected, handled after it. }
procedure HandleCollectedEvents(Station: PBroadcomStation; First: Integer);
var
  Index: Integer;
  Event: TBroadcomEvent;
begin
  for Index := First to High(Events) do
  begin
    Event := Events[Index];
    if Length(EventBytes[Index]) > 0 then
      Event.Data := @EventBytes[Index][0]
    else
      Event.Data := nil;
    StationHandleEvent(Station, Event);
  end;
end;

function LeAt(const Data: TBytes; Offset: Integer): LongWord;
begin
  if Offset + 4 > Length(Data) then
    Exit($DEADBEEF);
  Result := Data[Offset] or (Data[Offset + 1] shl 8) or (Data[Offset + 2] shl 16) or (LongWord(Data[Offset + 3]) shl 24);
end;

procedure TestModelledStation(Protocol: PBroadcomProtocol);
const
  { WPA2-PSK with CCMP: the RSN element the layer gives. }
  Rsn: array[0..21] of Byte = ($30, $14, $01, $00, $00, $0F, $AC, $04, $01, $00, $00, $0F, $AC, $04, $01, $00,
    $00, $0F, $AC, $02, $00, $00);
  PairwiseKey: array[0..15] of Byte = ($10, $11, $12, $13, $14, $15, $16, $17, $18, $19, $1A, $1B, $1C, $1D, $1E, $1F);
  GroupKey: array[0..15] of Byte = ($20, $21, $22, $23, $24, $25, $26, $27, $28, $29, $2A, $2B, $2C, $2D, $2E, $2F);
  GroupSequence: array[0..5] of Byte = ($05, $04, $03, $02, $01, $00);
var
  Station: TBroadcomStation;
  Request: TStationConnectRequest;
  Data: TBytes;
  First, Index, Used, Before: Integer;
  Frame: array[0..255] of Byte;
  Ethernet: array[0..255] of Byte;
  Packet: array[0..255] of Byte;
  Priority: Byte;
  Fine: Boolean;
begin
  FillChar(Station, SizeOf(Station), 0);
  Station.Protocol := Protocol;
  Station.CypressFirmware := True;
  Station.Chip := $4345;
  Station.IoType := 2;
  Station.Hooks.ConnectDone := @TestConnectDone;
  Station.Hooks.Disconnected := @TestDisconnected;
  Move(ModelMac[0], Station.Address[0], 6);

  { The connect, as the 802.11 layer asks it for a WPA2-PSK network. }
  FillChar(Request, SizeOf(Request), 0);
  Request.SsidLength := 4;
  Move(PChar('Home')^, Request.Ssid[0], 4);
  Move(ModelAp[0], Request.Bssid[0], 6);
  Request.HasBssid := True;
  Request.Channel := 6;
  Request.AuthenticationType := AuthenticationTypeOpen;
  Request.Akm := AkmPsk;
  Request.PairwiseCipher := CipherCcmp;
  Request.GroupCipher := CipherCcmp;
  Request.Privacy := True;
  Request.Elements := @Rsn[0];
  Request.ElementsLength := SizeOf(Rsn);
  First := Length(Events);
  Check(StationConnect(@Station, Request) = 0, 'station: the connect sent');
  Check(Model.LastSet('wpaie', Data) and (Length(Data) = SizeOf(Rsn)) and (CompareByte(Data[0], Rsn[0], SizeOf(Rsn)) = 0),
    'station: wpaie holds the RSN element');
  Check(Model.LastSet('wpa_auth', Data) and (LeAt(Data, 0) = BrcmValue_WPA2_AUTH_PSK), 'station: wpa_auth WPA2_AUTH_PSK');
  Check(Model.LastSet('auth', Data) and (LeAt(Data, 0) = 0), 'station: auth open (0)');
  Check(Model.LastSet('wsec', Data) and (LeAt(Data, 0) = BrcmValue_AES_ENABLED), 'station: wsec AES_ENABLED');
  Check(Model.LastSet('join', Data), 'station: the bsscfg join');
  if Length(Data) >= BrcmAt_brcmf_ext_join_params_le_assoc_le_chanspec_list + 2 then
  begin
    Check(LeAt(Data, BrcmAt_brcmf_ext_join_params_le_ssid_le_SSID_len) = 4, 'station: join SSID_len');
    Check(CompareByte(Data[BrcmAt_brcmf_ext_join_params_le_ssid_le_SSID], PChar('Home')^, 4) = 0, 'station: join SSID');
    Check(LeAt(Data, BrcmAt_brcmf_ext_join_params_le_scan_le_scan_type) and $FF = $FF,
      'station: join scan_type -1 (the firmware''s default)');
    Check(LeAt(Data, BrcmAt_brcmf_ext_join_params_le_scan_le_active_time) = BrcmValue_BRCMF_SCAN_JOIN_ACTIVE_DWELL_TIME_MS,
      'station: join active_time BRCMF_SCAN_JOIN_ACTIVE_DWELL_TIME_MS');
    Check(CompareByte(Data[BrcmAt_brcmf_ext_join_params_le_assoc_le_bssid], ModelAp[0], 6) = 0, 'station: join bssid');
    Check(LeAt(Data, BrcmAt_brcmf_ext_join_params_le_assoc_le_chanspec_num) = 1, 'station: join chanspec_num 1');
    Check(Data[BrcmAt_brcmf_ext_join_params_le_assoc_le_chanspec_list] = 6, 'station: join chanspec channel 6');
  end
  else
    Check(False, 'station: join with its chanspec');

  { The firmware's SET_SSID and LINK, and the EAPOL frame behind them. }
  PumpBus;
  Check(Length(Events) - First = 2, 'station: SET_SSID and LINK received');
  Check(Length(DataFromFirmware) = 1, 'station: the access point''s EAPOL frame received');
  HandleCollectedEvents(@Station, First);
  Check(ConnectDoneCount = 1, 'station: connect done reported once');
  Check(ConnectDoneStatus = 0, 'station: connect done with success');
  Check(CompareByte(ConnectDoneBssid[0], ModelAp[0], 6) = 0, 'station: connect done for the access point');
  Check((Length(ConnectDoneResponse) = SizeOf(ModelResponseElements)) and
    (CompareByte(ConnectDoneResponse[0], ModelResponseElements[0], SizeOf(ModelResponseElements)) = 0),
    'station: the association response elements from assoc_resp_ies');
  Check((Station.RequestElementsLength = SizeOf(ModelRequestElements)) and
    (CompareByte(Station.RequestElements[0], ModelRequestElements[0], SizeOf(ModelRequestElements)) = 0),
    'station: the request elements from assoc_req_ies');
  Check(Station.Connected and not Station.Connecting, 'station: connected');

  { The EAPOL frame as the layer gets it: data from the DS, not
    protected yet. }
  if Length(DataFromFirmware) = 1 then
  begin
    Used := EthernetToWireless(@DataFromFirmware[0][0], Length(DataFromFirmware[0]), @Station.Bssid[0], False,
      @Frame[0], SizeOf(Frame));
    Check(Used = WirelessHeaderBytes + 8 + Length(DataFromFirmware[0]) - 14, 'station: the EAPOL frame as 802.11');
    Check((Frame[0] = $08) and (Frame[1] = $02), 'station: a data frame from the DS');
    Check((CompareByte(Frame[4], ModelMac[0], 6) = 0) and (CompareByte(Frame[10], ModelAp[0], 6) = 0) and
      (CompareByte(Frame[16], ModelAp[0], 6) = 0), 'station: addresses DA, BSSID, SA');
    Check((Frame[24] = $AA) and (Frame[25] = $AA) and (Frame[26] = 3) and (Frame[30] = $88) and (Frame[31] = $8E),
      'station: RFC 1042 SNAP with 888e');
  end;

  { The supplicant's answer: the layer's QoS data frame to the DS, as
    the 802.3 frame with its BCDC header on the data channel. }
  FillChar(Frame, SizeOf(Frame), 0);
  Frame[0] := $88;
  Frame[1] := $01;
  Move(ModelAp[0], Frame[4], 6);
  Move(ModelMac[0], Frame[10], 6);
  Move(ModelAp[0], Frame[16], 6);
  Frame[24] := 6;
  Frame[26] := $AA;
  Frame[27] := $AA;
  Frame[28] := 3;
  Frame[32] := $88;
  Frame[33] := $8E;
  for Index := 0 to 9 do
    Frame[34 + Index] := Index;
  Used := WirelessToEthernet(@Frame[0], 44, @Ethernet[0], SizeOf(Ethernet), Priority);
  Check(Used = 14 + 10, 'station: the 802.11 frame as 802.3');
  Check(Priority = 6, 'station: the priority from the QoS TID');
  Before := Length(Model.DataFrames);
  PushBcdcHeader(@Packet[0], 0, Priority);
  Move(Ethernet[0], Packet[BcdcHeaderBytes], Used);
  Check(SdioBusSendData(@TestBus, @Packet[0], BcdcHeaderBytes + Used, Priority), 'station: queued on the bus');
  PumpBus;
  Check(Length(Model.DataFrames) = Before + 1, 'station: the firmware got the data frame');
  if Length(Model.DataFrames) = Before + 1 then
  begin
    Data := Model.DataFrames[Before];
    Fine := (Length(Data) >= BcdcHeaderBytes + Used) and
      (CompareByte(Data[BcdcHeaderBytes], ModelAp[0], 6) = 0) and
      (CompareByte(Data[BcdcHeaderBytes + 6], ModelMac[0], 6) = 0) and
      (Data[BcdcHeaderBytes + 12] = $88) and (Data[BcdcHeaderBytes + 13] = $8E) and
      (Data[BcdcHeaderBytes + 14 + 9] = 9);
    Check(Fine, 'station: DA, SA, EtherType and payload');
    Check((Data[0] shr BcdcFlagVersionShift) = BcdcProtocolVersion, 'station: BCDC version');
    Check((Data[1] and 7) = 6, 'station: BCDC priority 6');
  end;

  { The keys (as the supplicant installs them). }
  Check(StationAddKey(@Station, 0, True, @ModelAp[0], CipherCcmp, @PairwiseKey[0], 16, nil) = 0,
    'station: the pairwise key sent');
  Check(Model.LastSet('wsec_key', Data), 'station: wsec_key for the pairwise key');
  if Length(Data) = BrcmSize_brcmf_wsec_key_le then
  begin
    Check(LeAt(Data, BrcmAt_brcmf_wsec_key_le_index) = 0, 'station: pairwise index 0');
    Check(LeAt(Data, BrcmAt_brcmf_wsec_key_le_len) = 16, 'station: pairwise len 16');
    Check(CompareByte(Data[BrcmAt_brcmf_wsec_key_le_data], PairwiseKey[0], 16) = 0, 'station: pairwise data');
    Check(LeAt(Data, BrcmAt_brcmf_wsec_key_le_algo) = BrcmValue_CRYPTO_ALGO_AES_CCM, 'station: pairwise CRYPTO_ALGO_AES_CCM');
    Check(LeAt(Data, BrcmAt_brcmf_wsec_key_le_flags) = 0, 'station: pairwise flags 0');
    Check(CompareByte(Data[BrcmAt_brcmf_wsec_key_le_ea], ModelAp[0], 6) = 0, 'station: pairwise ea the access point');
  end
  else
    Check(False, 'station: wsec_key is sizeof(brcmf_wsec_key_le)');
  Check(StationAddKey(@Station, 1, False, nil, CipherCcmp, @GroupKey[0], 16, @GroupSequence[0]) = 0,
    'station: the group key sent');
  Check(Model.LastSet('wsec_key', Data) and (Length(Data) = BrcmSize_brcmf_wsec_key_le), 'station: wsec_key for the group key');
  if Length(Data) = BrcmSize_brcmf_wsec_key_le then
  begin
    Check(LeAt(Data, BrcmAt_brcmf_wsec_key_le_index) = 1, 'station: group index 1');
    Check(LeAt(Data, BrcmAt_brcmf_wsec_key_le_flags) = BrcmValue_BRCMF_PRIMARY_KEY, 'station: group BRCMF_PRIMARY_KEY');
    Check(LeAt(Data, BrcmAt_brcmf_wsec_key_le_iv_initialized) = 1, 'station: group iv_initialized');
    Check(LeAt(Data, BrcmAt_brcmf_wsec_key_le_rxiv) = $00010203, 'station: group rxiv.hi from the sequence');
    Check((Data[BrcmAt_brcmf_wsec_key_le_rxiv + 4] = 5) and (Data[BrcmAt_brcmf_wsec_key_le_rxiv + 5] = 4),
      'station: group rxiv.lo from the sequence');
    Check((Data[BrcmAt_brcmf_wsec_key_le_ea] = 0) and (Data[BrcmAt_brcmf_wsec_key_le_ea + 5] = 0), 'station: group ea zero');
  end;

  { Power save. }
  Check(StationSetPowerSave(@Station, True) = 0, 'station: power save on');
  Check(Model.LastSet('C' + IntToStr(BrcmValue_BRCMF_C_SET_PM), Data) and (LeAt(Data, 0) = BrcmValue_PM_FAST),
    'station: BRCMF_C_SET_PM PM_FAST');
  Check(StationSetPowerSave(@Station, False) = 0, 'station: power save off');
  Check(Model.LastSet('C' + IntToStr(BrcmValue_BRCMF_C_SET_PM), Data) and (LeAt(Data, 0) = BrcmValue_PM_OFF),
    'station: BRCMF_C_SET_PM PM_OFF');

  { The access point's deauthentication: the link down, reported as not
    locally generated, with the firmware told to stop (DISASSOC). }
  First := Length(Events);
  Before := Model.CommandsSeen.Count;
  Model.SendEventFrom(EventDeauthenticationIndication, EventStatusSuccess, 0, 7, ModelAp, []);
  PumpBus;
  HandleCollectedEvents(@Station, First);
  Check(DisconnectedCount = 1, 'station: the deauthentication reported');
  Check((DisconnectedReason = 7) and not DisconnectedLocally, 'station: reason 7, from the access point');
  Check(not Station.Connected, 'station: not connected after it');
  Check((Model.CommandsSeen.Count > Before) and
    (Model.CommandsSeen[Model.CommandsSeen.Count - 1] = IntToStr(BrcmValue_BRCMF_C_DISASSOC)),
    'station: BRCMF_C_DISASSOC after the link down');

  { The connect again and the layer's disconnect. }
  First := Length(Events);
  Check(StationConnect(@Station, Request) = 0, 'station: the second connect');
  PumpBus;
  HandleCollectedEvents(@Station, First);
  Check((ConnectDoneCount = 2) and Station.Connected, 'station: connected again');
  Check(StationDisconnect(@Station, 3) = 0, 'station: the disconnect sent');
  Check(Model.LastSet('C' + IntToStr(BrcmValue_BRCMF_C_DISASSOC), Data) and (Length(Data) = BrcmSize_brcmf_scb_val_le),
    'station: BRCMF_C_DISASSOC with an scb_val');
  if Length(Data) = BrcmSize_brcmf_scb_val_le then
  begin
    Check(LeAt(Data, BrcmAt_brcmf_scb_val_le_val) = 3, 'station: scb_val val the reason');
    Check(CompareByte(Data[BrcmAt_brcmf_scb_val_le_ea], ModelAp[0], 6) = 0, 'station: scb_val ea the access point');
  end;
  Check(not Station.Connected, 'station: not connected after the disconnect');
  { The firmware's LINK down after it reports nothing more. }
  First := Length(Events);
  Model.SendEventFrom(EventLink, EventStatusSuccess, 0, 0, ModelAp, []);
  PumpBus;
  HandleCollectedEvents(@Station, First);
  Check(DisconnectedCount = 1, 'station: no second report for our own disconnect');
end;

procedure SetUpChipCard(Card: TChipModel);
begin
  Card.Function0[SdioCccrCccr] := $43;
  Card.Function0[SdioCccrSd] := $03;
  Card.Function0[SdioCccrCapabilities] := SdioCccrCapabilityMultiBlock;
  Card.Function0[SdioCccrSpeed] := SdioSpeedSupportsHighSpeed;
  Card.Function0[SdioCccrCis] := $00;
  Card.Function0[SdioCccrCis + 1] := $10;
  Card.WriteCis($1000, [$20, $04, $D0, $02, $BF, $A9, $22, $04, $00, $40, $00, $32, $FF]);
  Card.Function0[$100 + SdioFbrCis + 1] := $11;
  Card.WriteCis($1100, [$20, $04, $D0, $02, $BF, $A9, $22, 42, $01]);
  Card.Function0[$1100 + 9 + 12 - 1] := $40;
  Card.Function0[$1100 + 9 + 42 - 1] := $FF;
  Card.Function0[$200 + SdioFbrCis + 1] := $12;
  Card.WriteCis($1200, [$22, 42, $01]);
  Card.Function0[$1200 + 2 + 13] := $02;
  Card.Function0[$1200 + 2 + 42] := $FF;
end;

procedure TestModelledChip;
var
  Sdio: TSdioCard;
  MemoryCard: TMmcCard;
  Failure: TMmcAttachFailure;
  IsSdio: Boolean;
  Code: array of Byte;
  Nvram: AnsiString;
  Index: Integer;
  Protocol: TBroadcomProtocol;
  Address: array[0..5] of Byte;
  Version: array[0..255] of Byte;
  Scan: array[0..$47] of Byte;
  Error: LongInt;
  CodeMatches: Boolean;
begin
  Model := TChipModel.Create;
  SetUpChipCard(Model);
  Check(MmcAttachAnyCard(@Model.Host, MemoryCard, @Sdio, IsSdio, Failure) and IsSdio, 'model: the CYW43455 attaches');
  Check((Sdio.Functions[2].Vendor = $02D0) and (Sdio.Functions[2].Device = SdioDevice43455),
    'model: function 2 is 02d0:a9bf');
  FillChar(TestBus, SizeOf(TestBus), 0);
  TestBus.Receive := @TestReceive;
  TestBus.Wake := @TestWake;
  TestBus.Wait := @TestWait;
  Error := ProbeSdioBus(@TestBus, @Sdio.Functions[2]);
  if Error <> 0 then
    WriteLn('probe: ', TestBus.Failure);
  Check(Error = 0, 'model: the bus probes');
  Check(Sdio.Functions[1].CurrentBlockSize = 64, 'model: function 1 block size 64 (SDIO_FUNC1_BLOCKSIZE)');
  Check(Sdio.Functions[2].CurrentBlockSize = 512, 'model: function 2 block size 512 (SDIO_FUNC2_BLOCKSIZE)');
  Check(TestBus.Chip.Chip = $4345, 'model: chip 4345');
  Check(TestBus.Chip.ChipRevision = 6, 'model: revision 6');
  Check(TestBus.Chip.CoreCount = 4, 'model: four cores from the EROM');
  Check((TestBus.SdioCore <> nil) and (TestBus.SdioCore^.Revision = 21), 'model: the SDIO core, revision 21');
  Check(TestBus.Chip.RamBase = ModelRamBase, 'model: the 4345''s TCM at 0x198000 (brcmf_chip_tcm_rambase)');
  Check(TestBus.Chip.RamSize = ModelRamSize, 'model: the RAM size from the CR4''s bank');
  Check((Model.Function1[SbsdioFunction1SleepCsr] and 1) = 1, 'model: KSO set (SDIO core 12 and later)');
  Check((Model.Function0[SdioCccrBroadcomCardControl] and SdioCccrBroadcomCardControlWlanReset) <> 0,
    'model: CARDCTRL WLANRESET set');
  Check((Model.GetRegister(ModelCommonBase + ChipCommonPmuControl) and $4000) <> 0,
    'model: the PMU resources reloaded (2 << 13)');
  Check((Model.GetRegister(ModelCr4Base + ModelWrapperOffset + BcmaIoctl) and ArmCr4IoctlCpuHalt) <> 0,
    'model: the CR4 held halted (set_passive)');
  Check(Model.GetRegister(ModelD11Base + ModelWrapperOffset + BcmaResetControl) = BcmaResetControlReset,
    'model: the 802.11 core left in reset for the firmware');
  Check(Model.Function1[SbsdioFunction1ChipClockCsr] = 0, 'model: the clock request dropped after the probe');

  SetLength(Code, 5000);
  for Index := 0 to High(Code) do
    Code[Index] := Byte(Index * 13 + 1);
  Code[0] := $3C;
  Code[1] := $0A;
  Code[2] := $00;
  Code[3] := $00;
  Nvram := 'boardtype=0x6e4'#0'boardrev=0xff'#0#0#0;
  Error := StartSdioBus(@TestBus, @Code[0], Length(Code), PByte(Nvram), Length(Nvram));
  if Error <> 0 then
    WriteLn('start: ', TestBus.Failure);
  Check(Error = 0, 'model: the image downloads and the firmware starts');
  CodeMatches := True;
  for Index := 0 to High(Code) do
    if Model.Ram[Index] <> Code[Index] then
      CodeMatches := False;
  Check(CodeMatches, 'model: the image at the RAM base, across the 32 KiB windows');
  Check(CompareByte(Model.Ram[ModelRamSize - Length(Nvram)], Nvram[1], Length(Nvram)) = 0,
    'model: the NVRAM at the end of the RAM');
  Check((Model.Vector[0] = $3C) and (Model.Vector[1] = $0A), 'model: the reset vector written at address 0');
  Check(Model.Running, 'model: the CR4 released');
  Check(Model.MailboxData = 4 shl 16, 'model: tosbmailboxdata = SDPCM_PROT_VERSION << SMB_DATA_VERSION_SHIFT');
  Check(Model.HostInterruptMask = HostInterruptMask, 'model: hostintmask = HOSTINTMASK');
  Check(Model.Function1[SbsdioWatermark] = Cypress43455F2Watermark, 'model: the 43455''s F2 watermark');
  Check(Model.Function1[SbsdioFunction1MesBusyControl] = Cypress43455MesWatermark or SbsdioMesBusyControlEnable,
    'model: MESBUSYCTRL with the 43455''s watermark');
  Check((Model.Function1[SbsdioDeviceControl] and SbsdioDeviceControlF2WatermarkEnable) <> 0,
    'model: F2WM_ENAB in the device control');
  Check((Model.Function0[SdioCccrIoEnable] and 4) <> 0, 'model: function 2 enabled');
  Check(TestBus.State = StateData, 'model: the bus in the data state');

  FillChar(Protocol, SizeOf(Protocol), 0);
  Protocol.SendControl := @TestSendControl;
  Protocol.ReceiveControl := @TestReceiveControl;
  FillChar(Address, SizeOf(Address), 0);
  Error := GetVariable(@Protocol, 'cur_etheraddr', @Address[0], 6);
  Check(Error = 0, 'model: the cur_etheraddr iovar answered');
  Check(CompareByte(Address[0], ModelMac[0], 6) = 0, 'model: the firmware''s MAC address read');
  Check(Model.BadFrames = 0, 'model: the host''s frames have a good SDPCM header');
  Check(Model.CommandsSeen[0] = '262 cur_etheraddr', 'model: BRCMF_C_GET_VAR with the iovar name');
  FillChar(Version, SizeOf(Version), 0);
  Check(GetVariable(@Protocol, 'ver', @Version[0], SizeOf(Version)) = 0, 'model: the ver iovar answered');
  Check(Pos('version 7.45.229', StrPas(PChar(@Version[0]))) > 0, 'model: the firmware version text');
  Check(SetVariableInteger(@Protocol, 'mpc', 1) = 0, 'model: a set iovar answered');
  Check(Model.CommandsSeen[2] = '263 mpc', 'model: BRCMF_C_SET_VAR');
  Check(SetCommandInteger(@Protocol, CommandSetScanChannelTime, 40) = 0, 'model: a plain command answered');
  Check(Model.CommandsSeen[3] = '185', 'model: BRCMF_C_SET_SCAN_CHANNEL_TIME');
  Check(Protocol.RequestId = 4, 'model: one request id each');

  FillChar(Scan, SizeOf(Scan), 0);
  Scan[0] := 1;
  Scan[4] := 1;
  Check(SetVariable(@Protocol, 'escan', @Scan[0], SizeOf(Scan)) = 0, 'model: the escan started');
  for Index := 1 to 4 do
  begin
    PollSdioBus(@TestBus);
    RunSdioBusDpc(@TestBus);
  end;
  Check(Length(Events) = 2, 'model: two escan events received');
  if Length(Events) = 2 then
  begin
    Check((Events[0].Code = EventEscanResult) and (Events[0].Status = EventStatusPartial),
      'model: the first a partial result');
    Check((Events[1].Code = EventEscanResult) and (Events[1].Status = EventStatusSuccess),
      'model: then the scan''s success');
    Check((Length(EventBytes[0]) > $0C + $80) and (EventBytes[0][$0A] = 1), 'model: the result holds one BSS');
    Check(CompareByte(Events[0].Address[0], ModelMac[0], 6) = 0, 'model: the event''s address parsed');
  end;
  Check(TestBus.ReceiveSequence = Model.TransmitSequence, 'model: the receive sequence follows the firmware''s');
  TestModelledStation(@Protocol);
  Check(Model.BadFrames = 0, 'model: every frame the host sent had a good SDPCM header');
  StopSdioBus(@TestBus);
  Check(Model.HostInterruptMask = 0, 'model: hostintmask cleared at the stop');
  Check((Model.Function0[SdioCccrIoEnable] and 4) = 0, 'model: function 2 disabled at the stop');
  Model.Free;
end;

begin
  TestAudit;
  TestStationAudit;
  TestFirmwareNames;
  TestModelledChip;
  FinishChecks('brcmfmac');
end.
