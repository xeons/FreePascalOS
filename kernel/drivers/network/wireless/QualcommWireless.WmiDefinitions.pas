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

  Generated from Linux 7.3.7's drivers/net/wireless/ath/ath11k (wmi.h, wmi.c),
  licensed BSD-3-Clause-Clear:

  Copyright (c) 2018-2020 The Linux Foundation. All rights reserved.
  Copyright (c) Qualcomm Technologies, Inc. and/or its subsidiaries.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted (subject to the limitations in the
  disclaimer below) provided that the conditions of the BSD-3-Clause-Clear
  licence are met; NO EXPRESS OR IMPLIED LICENSES TO ANY PARTY'S PATENT
  RIGHTS ARE GRANTED BY THIS LICENSE.
}

{
  ath11k's WMI definitions, made by tools/WirelessTest/make-qualcomm-wlan.py
  from Linux's wmi.h with the numbers gcc has: the tag, command and event
  ids and every other enum and #define, the wmi_* structures laid out at
  gcc's offsets, and wmi.c's TLV policy (the least length of each tag).
  Do not edit; run the script again.
}
unit QualcommWireless.WmiDefinitions;

{$mode objfpc}

interface

uses
  QualcommWireless.HalDefinitions;

const
  PsocHostMaxNumSs = 8;
  MaxHeNss = 8;
  MaxHeModulation = 8;
  MaxHeRu = 4;
  HeModulationNone = 7;
  HePet0Usec = 0;
  HePet8Usec = 1;
  HePet16Usec = 2;
  WmiMaxChains = 8;
  WmiMaxNumSs = 8;
  WmiMaxNumRu = 4;
  WmiTlvCmdUnsupported = 0;
  WmiTlvPdevParamUnsupported = 0;
  WmiTlvVdevParamUnsupported = 0;
  WmiTlvLen = $FFFF;
  WmiTlvTag = $FFFF0000;
  TlvHdrSize = 4;
  WmiCmdHdrCmdId = $FFFFFF;
  WmiMaxMemReqs = $20;
  Ath11kMaxHwListenInterval = 5;
  WlanScanMaxHintSSsid = $A;
  WlanScanMaxHintBssid = $A;
  MaxRnrBss = 5;
  WlanScanParamsMaxSsid = $10;
  WlanScanParamsMaxBssid = 4;
  WlanScanParamsMaxIeLen = $200;
  WmiAppendToExistingChanListFlag = 1;
  MaxWmiUtfLen = $FC;
  WmiBaModeBufferSize256 = 3;
  WmiCmdUnsupported = 0;
  WmiTpcChainmaskConfigBand2g = 0;
  WmiTpcChainmaskConfigBand5g = 1;
  WmiNumSupportedBandMax = 2;
  WmiPeerMimoPsState = 1;
  WmiPeerAmpdu = 2;
  WmiPeerAuthorize = 3;
  WmiPeerChwidth = 4;
  WmiPeerNss = 5;
  WmiPeerUse4addr = 6;
  WmiPeerMembership = 7;
  WmiPeerUserpos = 8;
  WmiPeerCritProtoHintEnabled = 9;
  WmiPeerTxFailCntThr = $A;
  WmiPeerSetHwRetryCts2s = $B;
  WmiPeerIbssAtimWindowLength = $C;
  WmiPeerPhymode = $D;
  WmiPeerUseFixedPwr = $E;
  WmiPeerParamFixedRate = $F;
  WmiPeerSetMuWhitelist = $10;
  WmiPeerSetMaxTxRate = $11;
  WmiPeerSetMinTxRate = $12;
  WmiPeerSetDefaultRouting = $13;
  WmiVdevSlotTimeLong = 1;
  WmiVdevSlotTimeShort = 2;
  WmiVdevPreambleLong = 1;
  WmiVdevPreambleShort = 2;
  PsocHostMaxPhySize = 3;
  Ath11k11bSupport = 1;
  Ath11k11gSupport = 2;
  Ath11k11aSupport = 4;
  Ath11k11nSupport = 8;
  Ath11k11acSupport = $10;
  Ath11k11axSupport = $20;
  WmiHostMaxPdev = 3;
  HwBdInfoSize = 5;
  WmiRsrcCfgFlag1BssChannelInfo64 = $20;
  WmiRsrcCfgFlag2CalcNextDtimCountSet = $200;
  WmiRsrcCfgFlag1AckRssi = $40000;
  WmiCfgHostServiceFlagRegCcExt = 4;
  WmiServiceBmSize = $20;
  WmiServiceSegmentBmSize32 = 4;
  WmiServiceExtBmSize = $10;
  WmiAvailServiceBitsInSize32 = $20;
  WmiServiceBitsInSize32 = 4;
  WmiMaxHecapPhySize = 3;
  WmiNssRatioEnableDisableBitpos = 1;
  WmiNssRatioInfoBitpos = $1E;
  WmiVdevStartHiddenSsid = 1;
  WmiVdevStartPmfEnabled = 2;
  WmiVdevStartLdpcRxEnabled = 8;
  WmiVdevStartHwEncryptionDisabled = $10;
  Ath11kVdevSetupTimeoutHz = $3E8;
  MgmtTxDlFrmLen = $40;
  WmiMacMaxSsidLength = $20;
  WmiHostPdevIdSoc = $FF;
  WmiHostPdevId0 = 0;
  WmiHostPdevId1 = 1;
  WmiHostPdevId2 = 2;
  WmiPdevIdSoc = 0;
  WmiPdevId1st = 1;
  WmiPdevId2nd = 2;
  WmiPdevId3rd = 3;
  RegRuleStartFreq = $FFFF;
  RegRuleEndFreq = $FFFF0000;
  RegRuleFlags = $FFFF;
  RegRuleMaxBw = $FFFF;
  RegRuleRegPwr = $FF0000;
  RegRuleAntGain = $FF000000;
  RegRulePsdInfo = 1;
  RegRulePsdEirp = $FF0000;
  WmiVdevParamTxbfSuTxBfee = 1;
  WmiVdevParamTxbfMuTxBfee = 2;
  WmiVdevParamTxbfSuTxBfer = 4;
  WmiVdevParamTxbfMuTxBfer = 8;
  HePhycapByte0 = 0;
  HePhycapByte1 = 1;
  HePhycapByte2 = 2;
  HePhycapByte3 = 3;
  HePhycapByte4 = 4;
  HecapPhySuBfer = $80;
  HecapPhySuBfee = 1;
  HecapPhyMuBfer = 2;
  HecapPhyUlMumimo = $40;
  HecapPhyUlMuofdma = $80;
  HeModeSuTxBfee = 1;
  HeModeSuTxBfer = 2;
  HeModeMuTxBfee = 4;
  HeModeMuTxBfer = 8;
  HeModeDlOfdma = $10;
  HeModeUlOfdma = $20;
  HeModeUlMumimo = $40;
  HeDlMuofdmaEnable = 1;
  HeUlMuofdmaEnable = 1;
  HeDlMumimoEnable = 1;
  HeUlMumimoEnable = 1;
  HeMuBfeeEnable = 1;
  HeSuBfeeEnable = 1;
  HeMuBferEnable = 1;
  HeSuBferEnable = 1;
  HeVhtSoundingModeEnable = 1;
  HeSuMuSoundingModeEnable = 1;
  HeTrigNontrigSoundingModeEnable = 1;
  HeVhtSoundingMode = 1;
  HeSuMuSoundingMode = 4;
  HeTrigNontrigSoundingMode = 8;
  WmiTxbfStsCapOffsetLsb = 4;
  WmiTxbfStsCapOffsetMask = $70;
  WmiBfSoundDimOffsetLsb = 8;
  WmiBfSoundDimOffsetMask = $700;
  WlanSsidMaxLen = $20;
  WmiIeBitmapSize = 8;
  WmiHostScanRequestorIdPrefix = $A000;
  WmiHostScanReqIdPrefix = $A000;
  WmiScanChanMinTimeMsec = $28;
  WmiScanFlagPassive = 1;
  WmiScanAddBcastProbeReq = 2;
  WmiScanAddCckRates = 4;
  WmiScanAddOfdmRates = 8;
  WmiScanChanStatEvent = $10;
  WmiScanFilterProbeReq = $20;
  WmiScanBypassDfsChn = $40;
  WmiScanContinueOnError = $80;
  WmiScanFilterPromiscuos = $100;
  WmiScanFlagForceActiveOnDfs = $200;
  WmiScanAddTpcIeInProbeReq = $400;
  WmiScanAddDsIeInProbeReq = $800;
  WmiScanAddSpoofMacInProbeReq = $1000;
  WmiScanOffchanMgmtTx = $2000;
  WmiScanOffchanDataTx = $4000;
  WmiScanCapturePhyError = $8000;
  WmiScanFlagStrictPassiveOnPchn = $10000;
  WmiScanFlagHalfRateSupport = $20000;
  WmiScanFlagQuarterRateSupport = $40000;
  WmiScanRandomSeqNoInProbeReq = $80000;
  WmiScanEnableIeWhtelistInProbeReq = $100000;
  WmiScanDwellModeMask = $E00000;
  WmiScanDwellModeShift = $15;
  WmiScanFlagExtPassiveScanStartTimeEnhance = $800;
  WmiScanConfigPerChannelMask = $FFFFF;
  WmiScanChFlagScanOnlyIfRnrFound = $100000;
  WmiScanStopOne = 0;
  WmiScnStopVapAll = $1000000;
  WmiScanStopAll = $4000000;
  Ath11kScanId = $A000;
  WmiChanInfoMode = $3F;
  WmiChanInfoHt40Plus = $40;
  WmiChanInfoPassive = $80;
  WmiChanInfoAdhocAllowed = $100;
  WmiChanInfoApDisabled = $200;
  WmiChanInfoDfs = $400;
  WmiChanInfoAllowHt = $800;
  WmiChanInfoAllowVht = $1000;
  WmiChanInfoChanChangeCauseCsa = $2000;
  WmiChanInfoHalfRate = $4000;
  WmiChanInfoQuarterRate = $8000;
  WmiChanInfoDfsFreq2 = $10000;
  WmiChanInfoAllowHe = $20000;
  WmiChanInfoPsc = $40000;
  WmiChanRegInfo1MinPwr = $FF;
  WmiChanRegInfo1MaxPwr = $FF00;
  WmiChanRegInfo1MaxRegPwr = $FF0000;
  WmiChanRegInfo1RegCls = $FF000000;
  WmiChanRegInfo2AntMax = $FF;
  WmiChanRegInfo2MaxTxPwr = $FF00;
  WmiSmpsMaskLower16bits = $FF;
  WmiSmpsMaskUpper3bits = 7;
  WmiSmpsParamValueShift = $1D;
  Ath11kWmiFwHangAssertType = 1;
  Ath11kWmiFwHangDelay = 0;
  WmiP2pMaxNoaDescriptors = 4;
  WmiP2pNoaInfoChangedFlag = 1;
  WmiP2pNoaInfoIndex = $FF00;
  WmiP2pNoaInfoOppPs = $10000;
  WmiP2pNoaInfoCtwinTu = $FE0000;
  WmiP2pNoaInfoDescNum = $FF000000;
  WmiBeaconTxBufferSize = $200;
  WmiEmaTmplIdxShift = 8;
  WmiEmaFirstTmplShift = $10;
  WmiEmaLastTmplShift = $18;
  WmiMaxSupportedRates = $80;
  WmiHostMaxHecapPhySize = 3;
  WmiHostMaxHeRateSet = 3;
  WmiHecapTxrxMcsNssIdx80 = 0;
  WmiHecapTxrxMcsNssIdx160 = 1;
  WmiHecapTxrxMcsNssIdx8080 = 2;
  WmiMgmtSendDownldLen = $40;
  WmiTxParamsDword0Power = $FF;
  WmiTxParamsDword0McsMask = $FFF00;
  WmiTxParamsDword0NssMask = $FF00000;
  WmiTxParamsDword0RetryLimit = $F0000000;
  WmiTxParamsDword1ChainMask = $FF;
  WmiTxParamsDword1BwMask = $7F00;
  WmiTxParamsDword1PreambleType = $F8000;
  WmiTxParamsDword1FrameType = $100000;
  WmiTxParamsDword1CfrCapture = $200000;
  WmiTxParamsDword1Rsvd = $FFC00000;
  ThermalLevels = 1;
  DfsPhyerrUnitTestCmd = 0;
  DfsUnitTestModule = $2B;
  DfsUnitTestToken = $AA;
  MaxSupportedRates = $80;
  MaxRegRules = $A;
  RegAlpha2Len = 2;
  Max6ghzRegRules = 5;
  RegulatoryChanDisabled = 1;
  RegulatoryChanNoIr = 2;
  RegulatoryChanRadar = 8;
  RegulatoryChanNoOfdm = $40;
  RegulatoryChanIndoorOnly = $200;
  RegulatoryChanNoHt40 = $10;
  RegulatoryChanNo80mhz = $80;
  RegulatoryChanNo160mhz = $100;
  RegulatoryChanNo20mhz = $800;
  RegulatoryChanNo10mhz = $1000;
  WmiCfrFrameTxStatus = 3;
  WmiCfrCaptureStatusPeerPs = $40000000;
  WmiCfrPeerCaptureStatus = $80000000;
  WmiCfrCorrelationInfo2BufAddrHigh = $F;
  WmiCfrCorrelationInfo2PpduId = $FFFF0000;
  WmiCfrCfoMeasurementValid = 1;
  WmiCfrCfoMeasurementRawData = $7FFE;
  WmiPeerCfrCaptureEnable = 1;
  WmiPeerCfrCaptureDisable = 0;
  WmiPeerCfrPeriodicityMax = $927C0;
  WmiRegClientMax = 4;
  WmiVdevInstallKeyComplStatusSuccess = 0;
  WlanMaxAc = 4;
  MaxTxRateValues = $A;
  WmiRxStatusOk = 0;
  WmiRxStatusErrCrc = 1;
  WmiRxStatusErrDecrypt = 8;
  WmiRxStatusErrMic = $10;
  WmiRxStatusErrKeyCacheMiss = $20;
  WlanMgmtTxrxHostMaxAntenna = 4;
  AthMaxAntenna = 4;
  MaxAntennaEight = 8;
  WmiChanInfoStartResp = 0;
  WmiChanInfoEndResp = 1;
  WmiUapsdAcTypeDeli = 0;
  WmiUapsdAcTypeTrig = 1;
  DisableSifsResponseTrigger = 0;
  WmiMaxKeyIndex = 3;
  WmiMaxKeyLen = $20;
  WmiKeyPairwise = 0;
  WmiKeyGroup = 1;
  WmiCipherNone = 0;
  WmiCipherWep = 1;
  WmiCipherTkip = 2;
  WmiCipherAesOcb = 3;
  WmiCipherAesCcm = 4;
  WmiCipherWapi = 5;
  WmiCipherCkip = 6;
  WmiCipherAesCmac = 7;
  WmiCipherAny = 8;
  WmiCipherAesGcm = 9;
  WmiCipherAesGmac = $A;
  WmiFixedRateNone = $FFFF;
  Ath11kRcVersionOffset = $1C;
  Ath11kRcPreambleOffset = 8;
  Ath11kRcNssOffset = 5;
  WmiSkbHeadroom = 4;
  Ath11kTwtDefStaCongTimerMs = $1388;
  Ath11kTwtDefDefaultSlotSize = $A;
  Ath11kTwtDefCongestionThreshSetup = $32;
  Ath11kTwtDefCongestionThreshTeardown = $14;
  Ath11kTwtDefCongestionThreshCritical = $64;
  Ath11kTwtDefInterferenceThreshTeardown = $50;
  Ath11kTwtDefInterferenceThreshSetup = $32;
  Ath11kTwtDefMinNoStaSetup = $A;
  Ath11kTwtDefMinNoStaTeardown = 2;
  Ath11kTwtDefNoOfBcastMcastSlots = 2;
  Ath11kTwtDefMinNoTwtSlots = 2;
  Ath11kTwtDefMaxNoStaTwt = $1F4;
  Ath11kTwtDefModeCheckInterval = $2710;
  Ath11kTwtDefAddStaSlotInterval = $3E8;
  Ath11kTwtDefRemoveStaSlotInterval = $1388;
  WmiTwtAddDialogFlagBcast = $100;
  WmiTwtAddDialogFlagTrigger = $200;
  WmiTwtAddDialogFlagFlowType = $400;
  WmiTwtAddDialogFlagProtection = $800;
  Ath11kBssColorCollisionScanPeriodMs = $C8;
  Ath11kObssColorCollisionDetectionDisable = 0;
  Ath11kObssColorCollisionDetection = 1;
  Ath11kBssColorCollisionDetectionStaPeriodMs = $2710;
  Ath11kBssColorCollisionDetectionApPeriodMs = $1388;
  Ath11kIpv4ThSeedSize = 5;
  Ath11kIpv6ThSeedSize = $B;
  Ath11kWmiSpectralCountDefault = 0;
  Ath11kWmiSpectralPeriodDefault = $E0;
  Ath11kWmiSpectralPriorityDefault = 1;
  Ath11kWmiSpectralFftSizeDefault = 7;
  Ath11kWmiSpectralGcEnaDefault = 1;
  Ath11kWmiSpectralRestartEnaDefault = 0;
  Ath11kWmiSpectralNoiseFloorRefDefault = -96;
  Ath11kWmiSpectralInitDelayDefault = $50;
  Ath11kWmiSpectralNbToneThrDefault = $C;
  Ath11kWmiSpectralStrBinThrDefault = 8;
  Ath11kWmiSpectralWbRptModeDefault = 0;
  Ath11kWmiSpectralRssiRptModeDefault = 0;
  Ath11kWmiSpectralRssiThrDefault = $F0;
  Ath11kWmiSpectralPwrFormatDefault = 0;
  Ath11kWmiSpectralRptModeDefault = 2;
  Ath11kWmiSpectralBinScaleDefault = 1;
  Ath11kWmiSpectralDbmAdjDefault = 1;
  Ath11kWmiSpectralChnMaskDefault = 1;
  Ath11kWmiSpectralTriggerCmdTrigger = 1;
  Ath11kWmiSpectralTriggerCmdClear = 2;
  Ath11kWmiSpectralEnableCmdEnable = 1;
  Ath11kWmiSpectralEnableCmdDisable = 2;
  WmiSpectralMetaInfo1Freq1 = $FFFF;
  WmiSpectralMetaInfo1Freq2 = $FFFF0000;
  WmiSpectralMetaInfo2ChnWidth = $FF;
  WmiServiceReadyTimeoutHz = $1388;
  WmiSendTimeoutHz = $BB8;
  WowDefaultBitmapPatternSize = $94;
  WowDefaultBitmaskSize = $94;
  WowMinPatternSize = 1;
  WowMaxPatternSize = $94;
  WowMaxPktOffset = $80;
  WmiPnoMaxSchedScanPlans = 2;
  WmiPnoMaxSchedScanPlanInt = $1C20;
  WmiPnoMaxSchedScanPlanItrns = $64;
  WmiPnoMaxNetwChannels = $1A;
  WmiPnoMaxNetwChannelsEx = $3C;
  WmiPnoMaxSuppNetworks = $10;
  WmiPnoMaxIeLength = $200;
  WmiPnoMaxPbReqSize = $1C2;
  WmiPno24gDefaultCh = 1;
  WmiPno5gDefaultCh = $24;
  WmiActiveMaxChannelTime = $28;
  WmiPassiveMaxChannelTime = $6E;
  WmiNloMaxSsids = $10;
  WmiNloMaxChan = $30;
  WmiNloConfigStop = 1;
  WmiNloConfigStart = 2;
  WmiNloConfigReset = 4;
  WmiNloConfigSlowScan = $10;
  WmiNloConfigFastScan = $20;
  WmiNloConfigSsidHideEn = $40;
  WmiNloConfigEnlo = $80;
  WmiNloConfigScanPassive = $100;
  WmiNloConfigEnloReset = $200;
  WmiNloConfigSpoofedMacInProbeReq = $400;
  WmiNloConfigRandomSeqNoInProbeReq = $800;
  WmiNloConfigEnableIeWhitelistInProbeReq = $1000;
  WmiNloConfigEnableCnloRssiConfig = $2000;
  WmiMaxNsOffloads = 2;
  WmiMaxArpOffloads = 2;
  WmiArpolFlagsValid = 1;
  WmiArpolFlagsMacValid = 2;
  WmiArpolFlagsRemoteIpValid = 4;
  WmiNsolFlagsValid = 1;
  WmiNsolFlagsMacValid = 2;
  WmiNsolFlagsRemoteIpValid = 4;
  WmiNsolFlagsIsIpv6Anycast = 8;
  WmiNsolMaxTargetIps = 2;
  GtkOffloadOpcodeMask = $FF000000;
  GtkOffloadEnableOpcode = $1000000;
  GtkOffloadDisableOpcode = $2000000;
  GtkOffloadRequestStatusOpcode = $4000000;
  GtkOffloadKekBytes = $10;
  GtkOffloadKckBytes = $10;
  GtkReplayCounterBytes = 8;
  IgtkPnSize = 6;
  BiosSarTableLen = $16;
  BiosSarRsvd1Len = 6;
  BiosSarRsvd2Len = $12;
  WmiStaKeepaliveIntervalDefault = $1E;
  WmiStaKeepaliveIntervalDisable = 0;
  WmiHostHwModeSingle = 0;
  WmiHostHwModeDbs = 1;
  WmiHostHwModeSbsPassive = 2;
  WmiHostHwModeSbs = 3;
  WmiHostHwModeDbsSbs = 4;
  WmiHostHwModeDbsOrSbs = 5;
  WmiHostHwModeMax = 6;
  WmiHostHwModeDbsSbsPri = 0;
  WmiHostHwModeDbsPri = 1;
  WmiHostHwModeDbsOrSbsPri = 2;
  WmiHostHwModeSbsPri = 3;
  WmiHostHwModeSbsPassivePri = 4;
  WmiHostHwModeSinglePri = 5;
  WmiHostHwModeMaxPri = 6;
  WmiHostWlan2gCap = 1;
  WmiHostWlan5gCap = 2;
  WmiHostWlan2g5gCap = 3;
  WmiHeAutorateLtf1x = 1;
  WmiHeAutorateLtf2x = 2;
  WmiHeAutorateLtf4x = 4;
  WmiAutorate400nsGi = $100;
  WmiAutorate800nsGi = $200;
  WmiAutorate1600nsGi = $400;
  WmiAutorate3200nsGi = $800;
  WmiHostVdevFlagsNonMbssidAp = 1;
  WmiHostVdevFlagsTransmitAp = 2;
  WmiHostVdevFlagsNonTransmitAp = 4;
  WmiHostVdevFlagsEmaMode = 8;
  WmiHostVdevFlagsScanModeVap = $10;
  WmiGrpStart = 3;
  WmiGrpScan = 3;
  WmiGrpPdev = 4;
  WmiGrpVdev = 5;
  WmiGrpPeer = 6;
  WmiGrpMgmt = 7;
  WmiGrpBaNeg = 8;
  WmiGrpStaPs = 9;
  WmiGrpDfs = $A;
  WmiGrpRoam = $B;
  WmiGrpOflScan = $C;
  WmiGrpP2p = $D;
  WmiGrpApPs = $E;
  WmiGrpRateCtrl = $F;
  WmiGrpProfile = $10;
  WmiGrpSuspend = $11;
  WmiGrpBcnFilter = $12;
  WmiGrpWow = $13;
  WmiGrpRtt = $14;
  WmiGrpSpectral = $15;
  WmiGrpStats = $16;
  WmiGrpArpNsOfl = $17;
  WmiGrpNloOfl = $18;
  WmiGrpGtkOfl = $19;
  WmiGrpCsaOfl = $1A;
  WmiGrpChatter = $1B;
  WmiGrpTidAddba = $1C;
  WmiGrpMisc = $1D;
  WmiGrpGpio = $1E;
  WmiGrpFwtest = $1F;
  WmiGrpTdls = $20;
  WmiGrpResmgr = $21;
  WmiGrpStaSmps = $22;
  WmiGrpWlanHb = $23;
  WmiGrpRmc = $24;
  WmiGrpMhfOfl = $25;
  WmiGrpLocationScan = $26;
  WmiGrpOem = $27;
  WmiGrpNan = $28;
  WmiGrpCoex = $29;
  WmiGrpObssOfl = $2A;
  WmiGrpLpi = $2B;
  WmiGrpExtscan = $2C;
  WmiGrpDhcpOfl = $2D;
  WmiGrpIpa = $2E;
  WmiGrpMdnsOfl = $2F;
  WmiGrpSapOfl = $30;
  WmiGrpOcb = $31;
  WmiGrpSoc = $32;
  WmiGrpPktFilter = $33;
  WmiGrpMawc = $34;
  WmiGrpPmfOffload = $35;
  WmiGrpBpfOffload = $36;
  WmiGrpNanData = $37;
  WmiGrpPrototype = $38;
  WmiGrpMonitor = $39;
  WmiGrpRegulatory = $3A;
  WmiGrpHwDataFilter = $3B;
  WmiGrpWlm = $3C;
  WmiGrp11kOffload = $3D;
  WmiGrpTwt = $3E;
  WmiGrpMotionDet = $3F;
  WmiGrpSpatialReuse = $40;
  WmiInitCmdid = 1;
  WmiStartScanCmdid = $3001;
  WmiStopScanCmdid = $3002;
  WmiScanChanListCmdid = $3003;
  WmiScanSchPrioTblCmdid = $3004;
  WmiScanUpdateRequestCmdid = $3005;
  WmiScanProbReqOuiCmdid = $3006;
  WmiScanAdaptiveDwellConfigCmdid = $3007;
  WmiPdevSetRegdomainCmdid = $4001;
  WmiPdevSetChannelCmdid = $4002;
  WmiPdevSetParamCmdid = $4003;
  WmiPdevPktlogEnableCmdid = $4004;
  WmiPdevPktlogDisableCmdid = $4005;
  WmiPdevSetWmmParamsCmdid = $4006;
  WmiPdevSetHtCapIeCmdid = $4007;
  WmiPdevSetVhtCapIeCmdid = $4008;
  WmiPdevSetDscpTidMapCmdid = $4009;
  WmiPdevSetQuietModeCmdid = $400A;
  WmiPdevGreenApPsEnableCmdid = $400B;
  WmiPdevGetTpcConfigCmdid = $400C;
  WmiPdevSetBaseMacaddrCmdid = $400D;
  WmiPdevDumpCmdid = $400E;
  WmiPdevSetLedConfigCmdid = $400F;
  WmiPdevGetTemperatureCmdid = $4010;
  WmiPdevSetLedFlashingCmdid = $4011;
  WmiPdevSmartAntEnableCmdid = $4012;
  WmiPdevSmartAntSetRxAntennaCmdid = $4013;
  WmiPdevSetAntennaSwitchTableCmdid = $4014;
  WmiPdevSetCtlTableCmdid = $4015;
  WmiPdevSetMimogainTableCmdid = $4016;
  WmiPdevFipsCmdid = $4017;
  WmiPdevGetAniCckConfigCmdid = $4018;
  WmiPdevGetAniOfdmConfigCmdid = $4019;
  WmiPdevGetNfcalPowerCmdid = $401A;
  WmiPdevGetTpcCmdid = $401B;
  WmiMibStatsEnableCmdid = $401C;
  WmiPdevSetPclCmdid = $401D;
  WmiPdevSetHwModeCmdid = $401E;
  WmiPdevSetMacConfigCmdid = $401F;
  WmiPdevSetAntennaModeCmdid = $4020;
  WmiSetPeriodicChannelStatsConfigCmdid = $4021;
  WmiPdevWalPowerDebugCmdid = $4022;
  WmiPdevSetReorderTimeoutValCmdid = $4023;
  WmiPdevSetWakeupConfigCmdid = $4024;
  WmiPdevGetAntdivStatusCmdid = $4025;
  WmiPdevGetChipPowerStatsCmdid = $4026;
  WmiPdevSetStatsThresholdCmdid = $4027;
  WmiPdevMultipleVdevRestartRequestCmdid = $4028;
  WmiPdevUpdatePktRoutingCmdid = $4029;
  WmiPdevCheckCalVersionCmdid = $402A;
  WmiPdevSetDiversityGainCmdid = $402B;
  WmiPdevDivGetRssiAntidCmdid = $402C;
  WmiPdevBssChanInfoRequestCmdid = $402D;
  WmiPdevUpdatePmkCacheCmdid = $402E;
  WmiPdevUpdateFilsHlpPktCmdid = $402F;
  WmiPdevUpdateCtltableRequestCmdid = $4030;
  WmiPdevConfigVendorOuiActionCmdid = $4031;
  WmiPdevSetAcTxQueueOptimizedCmdid = $4032;
  WmiPdevSetRxFilterPromiscuousCmdid = $4033;
  WmiPdevDmaRingCfgReqCmdid = $4034;
  WmiPdevHeTbActionFrmCmdid = $4035;
  WmiPdevPktlogFilterCmdid = $4036;
  WmiPdevSetRapConfigCmdid = $4037;
  WmiPdevDsmFilterCmdid = $4038;
  WmiPdevFrameInjectCmdid = $4039;
  WmiPdevTbttOffsetSyncCmdid = $403A;
  WmiPdevSetSrgBssColorBitmapCmdid = $403B;
  WmiPdevSetSrgPartialBssidBitmapCmdid = $403C;
  WmiPdevSetSrgObssColorEnableBitmapCmdid = $403D;
  WmiPdevSetSrgObssBssidEnableBitmapCmdid = $403E;
  WmiPdevSetNonSrgObssColorEnableBitmapCmdid = $403F;
  WmiPdevSetNonSrgObssBssidEnableBitmapCmdid = $4040;
  WmiPdevGetTpcStatsCmdid = $4041;
  WmiPdevEnableDurationBasedTxModeSelectionCmdid = $4042;
  WmiPdevGetDpdStatusCmdid = $4043;
  WmiPdevSetBiosSarTableCmdid = $4044;
  WmiPdevSetBiosGeoTableCmdid = $4045;
  WmiVdevCreateCmdid = $5001;
  WmiVdevDeleteCmdid = $5002;
  WmiVdevStartRequestCmdid = $5003;
  WmiVdevRestartRequestCmdid = $5004;
  WmiVdevUpCmdid = $5005;
  WmiVdevStopCmdid = $5006;
  WmiVdevDownCmdid = $5007;
  WmiVdevSetParamCmdid = $5008;
  WmiVdevInstallKeyCmdid = $5009;
  WmiVdevWnmSleepmodeCmdid = $500A;
  WmiVdevWmmAddtsCmdid = $500B;
  WmiVdevWmmDeltsCmdid = $500C;
  WmiVdevSetWmmParamsCmdid = $500D;
  WmiVdevSetGtxParamsCmdid = $500E;
  WmiVdevIpsecNatkeepaliveFilterCmdid = $500F;
  WmiVdevPlmreqStartCmdid = $5010;
  WmiVdevPlmreqStopCmdid = $5011;
  WmiVdevTsfTstampActionCmdid = $5012;
  WmiVdevSetIeCmdid = $5013;
  WmiVdevRatemaskCmdid = $5014;
  WmiVdevAtfRequestCmdid = $5015;
  WmiVdevSetDscpTidMapCmdid = $5016;
  WmiVdevFilterNeighborRxPacketsCmdid = $5017;
  WmiVdevSetQuietModeCmdid = $5018;
  WmiVdevSetCustomAggrSizeCmdid = $5019;
  WmiVdevEncryptDecryptDataReqCmdid = $501A;
  WmiVdevAddMacAddrToRxFilterCmdid = $501B;
  WmiVdevSetArpStatCmdid = $501C;
  WmiVdevGetArpStatCmdid = $501D;
  WmiVdevGetTxPowerCmdid = $501E;
  WmiVdevLimitOffchanCmdid = $501F;
  WmiVdevSetCustomSwRetryThCmdid = $5020;
  WmiVdevChainmaskConfigCmdid = $5021;
  WmiVdevGetBcnReceptionStatsCmdid = $5022;
  WmiVdevGetMwsCoexInfoCmdid = $5023;
  WmiVdevDeleteAllPeerCmdid = $5024;
  WmiVdevBssMaxIdleTimeCmdid = $5025;
  WmiVdevAudioSyncTriggerCmdid = $5026;
  WmiVdevAudioSyncQtimerCmdid = $5027;
  WmiVdevSetPclCmdid = $5028;
  WmiVdevGetBigDataCmdid = $5029;
  WmiVdevGetBigDataP2Cmdid = $502A;
  WmiVdevSetTpcPowerCmdid = $502B;
  WmiPeerCreateCmdid = $6001;
  WmiPeerDeleteCmdid = $6002;
  WmiPeerFlushTidsCmdid = $6003;
  WmiPeerSetParamCmdid = $6004;
  WmiPeerAssocCmdid = $6005;
  WmiPeerAddWdsEntryCmdid = $6006;
  WmiPeerRemoveWdsEntryCmdid = $6007;
  WmiPeerMcastGroupCmdid = $6008;
  WmiPeerInfoReqCmdid = $6009;
  WmiPeerGetEstimatedLinkspeedCmdid = $600A;
  WmiPeerSetRateReportConditionCmdid = $600B;
  WmiPeerUpdateWdsEntryCmdid = $600C;
  WmiPeerAddProxyStaEntryCmdid = $600D;
  WmiPeerSmartAntSetTxAntennaCmdid = $600E;
  WmiPeerSmartAntSetTrainInfoCmdid = $600F;
  WmiPeerSmartAntSetNodeConfigOpsCmdid = $6010;
  WmiPeerAtfRequestCmdid = $6011;
  WmiPeerBwfRequestCmdid = $6012;
  WmiPeerReorderQueueSetupCmdid = $6013;
  WmiPeerReorderQueueRemoveCmdid = $6014;
  WmiPeerSetRxBlocksizeCmdid = $6015;
  WmiPeerAntdivInfoReqCmdid = $6016;
  WmiPeerReserved0Cmdid = $6017;
  WmiPeerTidMsduqQdepthThreshUpdateCmdid = $6018;
  WmiPeerTidConfigurationsCmdid = $6019;
  WmiPeerCfrCaptureCmdid = $601A;
  WmiBcnTxCmdid = $7001;
  WmiPdevSendBcnCmdid = $7002;
  WmiBcnTmplCmdid = $7003;
  WmiBcnFilterRxCmdid = $7004;
  WmiPrbReqFilterRxCmdid = $7005;
  WmiMgmtTxCmdid = $7006;
  WmiPrbTmplCmdid = $7007;
  WmiMgmtTxSendCmdid = $7008;
  WmiOffchanDataTxSendCmdid = $7009;
  WmiPdevSendFdCmdid = $700A;
  WmiBcnOffloadCtrlCmdid = $700B;
  WmiBssColorChangeEnableCmdid = $700C;
  WmiVdevBcnOffloadQuietConfigCmdid = $700D;
  WmiFilsDiscoveryTmplCmdid = $700E;
  WmiAddbaClearRespCmdid = $8001;
  WmiAddbaSendCmdid = $8002;
  WmiAddbaStatusCmdid = $8003;
  WmiDelbaSendCmdid = $8004;
  WmiAddbaSetRespCmdid = $8005;
  WmiSendSingleamsduCmdid = $8006;
  WmiStaPowersaveModeCmdid = $9001;
  WmiStaPowersaveParamCmdid = $9002;
  WmiStaMimoPsModeCmdid = $9003;
  WmiPdevDfsEnableCmdid = $A001;
  WmiPdevDfsDisableCmdid = $A002;
  WmiDfsPhyerrFilterEnaCmdid = $A003;
  WmiDfsPhyerrFilterDisCmdid = $A004;
  WmiPdevDfsPhyerrOffloadEnableCmdid = $A005;
  WmiPdevDfsPhyerrOffloadDisableCmdid = $A006;
  WmiVdevAdfsChCfgCmdid = $A007;
  WmiVdevAdfsOcacAbortCmdid = $A008;
  WmiRoamScanMode = $B001;
  WmiRoamScanRssiThreshold = $B002;
  WmiRoamScanPeriod = $B003;
  WmiRoamScanRssiChangeThreshold = $B004;
  WmiRoamApProfile = $B005;
  WmiRoamChanList = $B006;
  WmiRoamScanCmd = $B007;
  WmiRoamSynchComplete = $B008;
  WmiRoamSetRicRequestCmdid = $B009;
  WmiRoamInvokeCmdid = $B00A;
  WmiRoamFilterCmdid = $B00B;
  WmiRoamSubnetChangeConfigCmdid = $B00C;
  WmiRoamConfigureMawcCmdid = $B00D;
  WmiRoamSetMboParamCmdid = $B00E;
  WmiRoamPerConfigCmdid = $B00F;
  WmiRoamBtmConfigCmdid = $B010;
  WmiEnableFilsCmdid = $B011;
  WmiOflScanAddApProfile = $C001;
  WmiOflScanRemoveApProfile = $C002;
  WmiOflScanPeriod = $C003;
  WmiP2pDevSetDeviceInfo = $D001;
  WmiP2pDevSetDiscoverability = $D002;
  WmiP2pGoSetBeaconIe = $D003;
  WmiP2pGoSetProbeRespIe = $D004;
  WmiP2pSetVendorIeDataCmdid = $D005;
  WmiP2pDiscOffloadConfigCmdid = $D006;
  WmiP2pDiscOffloadAppieCmdid = $D007;
  WmiP2pDiscOffloadPatternCmdid = $D008;
  WmiP2pSetOpppsParamCmdid = $D009;
  WmiP2pListenOffloadStartCmdid = $D00A;
  WmiP2pListenOffloadStopCmdid = $D00B;
  WmiApPsPeerParamCmdid = $E001;
  WmiApPsPeerUapsdCoexCmdid = $E002;
  WmiApPsEgapParamCmdid = $E003;
  WmiPeerRateRetrySchedCmdid = $F001;
  WmiWlanProfileTriggerCmdid = $10001;
  WmiWlanProfileSetHistIntvlCmdid = $10002;
  WmiWlanProfileGetProfileDataCmdid = $10003;
  WmiWlanProfileEnableProfileIdCmdid = $10004;
  WmiWlanProfileListProfileIdCmdid = $10005;
  WmiPdevSuspendCmdid = $11001;
  WmiPdevResumeCmdid = $11002;
  WmiAddBcnFilterCmdid = $12001;
  WmiRmvBcnFilterCmdid = $12002;
  WmiWowAddWakePatternCmdid = $13001;
  WmiWowDelWakePatternCmdid = $13002;
  WmiWowEnableDisableWakeEventCmdid = $13003;
  WmiWowEnableCmdid = $13004;
  WmiWowHostwakeupFromSleepCmdid = $13005;
  WmiWowIoacAddKeepaliveCmdid = $13006;
  WmiWowIoacDelKeepaliveCmdid = $13007;
  WmiWowIoacAddWakePatternCmdid = $13008;
  WmiWowIoacDelWakePatternCmdid = $13009;
  WmiD0WowEnableDisableCmdid = $1300A;
  WmiExtwowEnableCmdid = $1300B;
  WmiExtwowSetAppType1ParamsCmdid = $1300C;
  WmiExtwowSetAppType2ParamsCmdid = $1300D;
  WmiWowEnableIcmpv6NaFltCmdid = $1300E;
  WmiWowUdpSvcOfldCmdid = $1300F;
  WmiWowHostwakeupGpioPinPatternConfigCmdid = $13010;
  WmiWowSetActionWakeUpCmdid = $13011;
  WmiRttMeasreqCmdid = $14001;
  WmiRttTsfCmdid = $14002;
  WmiVdevSpectralScanConfigureCmdid = $15001;
  WmiVdevSpectralScanEnableCmdid = $15002;
  WmiRequestStatsCmdid = $16001;
  WmiMccSchedTrafficStatsCmdid = $16002;
  WmiRequestStatsExtCmdid = $16003;
  WmiRequestLinkStatsCmdid = $16004;
  WmiStartLinkStatsCmdid = $16005;
  WmiClearLinkStatsCmdid = $16006;
  WmiGetFwMemDumpCmdid = $16007;
  WmiDebugMesgFlushCmdid = $16008;
  WmiDiagEventLogConfigCmdid = $16009;
  WmiRequestWlanStatsCmdid = $1600A;
  WmiRequestRcpiCmdid = $1600B;
  WmiRequestPeerStatsInfoCmdid = $1600C;
  WmiRequestRadioChanStatsCmdid = $1600D;
  WmiSetArpNsOffloadCmdid = $17001;
  WmiAddProactiveArpRspPatternCmdid = $17002;
  WmiDelProactiveArpRspPatternCmdid = $17003;
  WmiNetworkListOffloadConfigCmdid = $18001;
  WmiApfindCmdid = $18002;
  WmiPasspointListConfigCmdid = $18003;
  WmiNloConfigureMawcCmdid = $18004;
  WmiGtkOffloadCmdid = $19001;
  WmiCsaOffloadEnableCmdid = $1A001;
  WmiCsaOffloadChanswitchCmdid = $1A002;
  WmiChatterSetModeCmdid = $1B001;
  WmiChatterAddCoalescingFilterCmdid = $1B002;
  WmiChatterDeleteCoalescingFilterCmdid = $1B003;
  WmiChatterCoalescingQueryCmdid = $1B004;
  WmiPeerTidAddbaCmdid = $1C001;
  WmiPeerTidDelbaCmdid = $1C002;
  WmiStaDtimPsMethodCmdid = $1C003;
  WmiStaUapsdAutoTrigCmdid = $1C004;
  WmiStaKeepaliveCmdid = $1C005;
  WmiBaReqSsnCmdid = $1C006;
  WmiEchoCmdid = $1D001;
  WmiPdevUtfCmdid = $1D002;
  WmiDbglogCfgCmdid = $1D003;
  WmiPdevQvitCmdid = $1D004;
  WmiPdevFtmIntgCmdid = $1D005;
  WmiVdevSetKeepaliveCmdid = $1D006;
  WmiVdevGetKeepaliveCmdid = $1D007;
  WmiForceFwHangCmdid = $1D008;
  WmiSetMcastbcastFilterCmdid = $1D009;
  WmiThermalMgmtCmdid = $1D00A;
  WmiHostAutoShutdownCfgCmdid = $1D00B;
  WmiTpcChainmaskConfigCmdid = $1D00C;
  WmiSetAntennaDiversityCmdid = $1D00D;
  WmiOcbSetSchedCmdid = $1D00E;
  WmiRssiBreachMonitorConfigCmdid = $1D00F;
  WmiLroConfigCmdid = $1D010;
  WmiTransferDataToFlashCmdid = $1D011;
  WmiConfigEnhancedMcastFilterCmdid = $1D012;
  WmiVdevWisaCmdid = $1D013;
  WmiDbglogTimeStampSyncCmdid = $1D014;
  WmiSetMultipleMcastFilterCmdid = $1D015;
  WmiReadDataFromFlashCmdid = $1D016;
  WmiThermThrotSetConfCmdid = $1D017;
  WmiRuntimeDpdRecalCmdid = $1D018;
  WmiGetTpcPowerCmdid = $1D019;
  WmiIdleTriggerMonitorCmdid = $1D01A;
  WmiGpioConfigCmdid = $1E001;
  WmiGpioOutputCmdid = $1E002;
  WmiTxbfCmdid = $1E003;
  WmiFwtestVdevMccSetTbttModeCmdid = $1F001;
  WmiFwtestP2pSetNoaParamCmdid = $1F002;
  WmiUnitTestCmdid = $1F003;
  WmiFwtestCmdid = $1F004;
  WmiQboostCfgCmdid = $1F005;
  WmiTdlsSetStateCmdid = $20001;
  WmiTdlsPeerUpdateCmdid = $20002;
  WmiTdlsSetOffchanModeCmdid = $20003;
  WmiResmgrAdaptiveOcsEnDisCmdid = $21001;
  WmiResmgrSetChanTimeQuotaCmdid = $21002;
  WmiResmgrSetChanLatencyCmdid = $21003;
  WmiStaSmpsForceModeCmdid = $22001;
  WmiStaSmpsParamCmdid = $22002;
  WmiHbSetEnableCmdid = $23001;
  WmiHbSetTcpParamsCmdid = $23002;
  WmiHbSetTcpPktFilterCmdid = $23003;
  WmiHbSetUdpParamsCmdid = $23004;
  WmiHbSetUdpPktFilterCmdid = $23005;
  WmiRmcSetModeCmdid = $24001;
  WmiRmcSetActionPeriodCmdid = $24002;
  WmiRmcConfigCmdid = $24003;
  WmiRmcSetManualLeaderCmdid = $24004;
  WmiMhfOffloadSetModeCmdid = $25001;
  WmiMhfOffloadPlumbRoutingTblCmdid = $25002;
  WmiBatchScanEnableCmdid = $26001;
  WmiBatchScanDisableCmdid = $26002;
  WmiBatchScanTriggerResultCmdid = $26003;
  WmiOemReqCmdid = $27001;
  WmiOemRequestCmdid = $27002;
  WmiLpiOemReqCmdid = $27003;
  WmiNanCmdid = $28001;
  WmiModemPowerStateCmdid = $29001;
  WmiChanAvoidUpdateCmdid = $29002;
  WmiCoexConfigCmdid = $29003;
  WmiChanAvoidRptAllowCmdid = $29004;
  WmiCoexGetAntennaIsolationCmdid = $29005;
  WmiSarLimitsCmdid = $29006;
  WmiObssScanEnableCmdid = $2A001;
  WmiObssScanDisableCmdid = $2A002;
  WmiObssColorCollisionDetConfigCmdid = $2A003;
  WmiLpiMgmtSnoopingConfigCmdid = $2B001;
  WmiLpiStartScanCmdid = $2B002;
  WmiLpiStopScanCmdid = $2B003;
  WmiExtscanStartCmdid = $2C001;
  WmiExtscanStopCmdid = $2C002;
  WmiExtscanConfigureWlanChangeMonitorCmdid = $2C003;
  WmiExtscanConfigureHotlistMonitorCmdid = $2C004;
  WmiExtscanGetCachedResultsCmdid = $2C005;
  WmiExtscanGetWlanChangeResultsCmdid = $2C006;
  WmiExtscanSetCapabilitiesCmdid = $2C007;
  WmiExtscanGetCapabilitiesCmdid = $2C008;
  WmiExtscanConfigureHotlistSsidMonitorCmdid = $2C009;
  WmiExtscanConfigureMawcCmdid = $2C00A;
  WmiSetDhcpServerOffloadCmdid = $2D001;
  WmiIpaOffloadEnableDisableCmdid = $2E001;
  WmiMdnsOffloadEnableCmdid = $2F001;
  WmiMdnsSetFqdnCmdid = $2F002;
  WmiMdnsSetResponseCmdid = $2F003;
  WmiMdnsGetStatsCmdid = $2F004;
  WmiSapOflEnableCmdid = $30001;
  WmiSapSetBlacklistParamCmdid = $30002;
  WmiOcbSetConfigCmdid = $31001;
  WmiOcbSetUtcTimeCmdid = $31002;
  WmiOcbStartTimingAdvertCmdid = $31003;
  WmiOcbStopTimingAdvertCmdid = $31004;
  WmiOcbGetTsfTimerCmdid = $31005;
  WmiDccGetStatsCmdid = $31006;
  WmiDccClearStatsCmdid = $31007;
  WmiDccUpdateNdlCmdid = $31008;
  WmiSocSetPclCmdid = $32001;
  WmiSocSetHwModeCmdid = $32002;
  WmiSocSetDualMacConfigCmdid = $32003;
  WmiSocSetAntennaModeCmdid = $32004;
  WmiPacketFilterConfigCmdid = $33001;
  WmiPacketFilterEnableCmdid = $33002;
  WmiMawcSensorReportIndCmdid = $34001;
  WmiPmfOffloadSetSaQueryCmdid = $35001;
  WmiBpfGetCapabilityCmdid = $36001;
  WmiBpfGetVdevStatsCmdid = $36002;
  WmiBpfSetVdevInstructionsCmdid = $36003;
  WmiBpfDelVdevInstructionsCmdid = $36004;
  WmiBpfSetVdevActiveModeCmdid = $36005;
  WmiMntFilterCmdid = $39001;
  WmiSetCurrentCountryCmdid = $3A001;
  Wmi11dScanStartCmdid = $3A002;
  Wmi11dScanStopCmdid = $3A003;
  WmiSetInitCountryCmdid = $3A004;
  WmiNdiGetCapReqCmdid = $38001;
  WmiNdpInitiatorReqCmdid = $38002;
  WmiNdpResponderReqCmdid = $38003;
  WmiNdpEndReqCmdid = $38004;
  WmiHwDataFilterCmdid = $3B001;
  WmiTwtEnableCmdid = $3E001;
  WmiTwtDisableCmdid = $3E002;
  WmiTwtAddDialogCmdid = $3E003;
  WmiTwtDelDialogCmdid = $3E004;
  WmiTwtPauseDialogCmdid = $3E005;
  WmiTwtResumeDialogCmdid = $3E006;
  WmiPdevObssPdSpatialReuseCmdid = $40001;
  WmiPdevObssPdSpatialReuseSetDefObssThreshCmdid = $40002;
  WmiServiceReadyEventid = 1;
  WmiReadyEventid = 2;
  WmiServiceAvailableEventid = 3;
  WmiScanEventid = $3001;
  WmiPdevTpcConfigEventid = $4001;
  WmiChanInfoEventid = $4002;
  WmiPhyerrEventid = $4003;
  WmiPdevDumpEventid = $4004;
  WmiTxPauseEventid = $4005;
  WmiDfsRadarEventid = $4006;
  WmiPdevL1ssTrackEventid = $4007;
  WmiPdevTemperatureEventid = $4008;
  WmiServiceReadyExtEventid = $4009;
  WmiPdevFipsEventid = $400A;
  WmiPdevChannelHoppingEventid = $400B;
  WmiPdevAniCckLevelEventid = $400C;
  WmiPdevAniOfdmLevelEventid = $400D;
  WmiPdevTpcEventid = $400E;
  WmiPdevNfcalPowerAllChannelsEventid = $400F;
  WmiPdevSetHwModeRespEventid = $4010;
  WmiPdevHwModeTransitionEventid = $4011;
  WmiPdevSetMacConfigRespEventid = $4012;
  WmiPdevAntdivStatusEventid = $4013;
  WmiPdevChipPowerStatsEventid = $4014;
  WmiPdevChipPowerSaveFailureDetectedEventid = $4015;
  WmiPdevCsaSwitchCountStatusEventid = $4016;
  WmiPdevCheckCalVersionEventid = $4017;
  WmiPdevDivRssiAntidEventid = $4018;
  WmiPdevBssChanInfoEventid = $4019;
  WmiPdevUpdateCtltableEventid = $401A;
  WmiPdevDmaRingCfgRspEventid = $401B;
  WmiPdevDmaRingBufReleaseEventid = $401C;
  WmiPdevCtlFailsafeCheckEventid = $401D;
  WmiPdevCscSwitchCountStatusEventid = $401E;
  WmiPdevColdBootCalDataEventid = $401F;
  WmiPdevRapInfoEventid = $4020;
  WmiChanRfCharacterizationInfoEventid = $4021;
  WmiServiceReadyExt2Eventid = $4022;
  WmiVdevStartRespEventid = $5001;
  WmiVdevStoppedEventid = $5002;
  WmiVdevInstallKeyCompleteEventid = $5003;
  WmiVdevMccBcnIntervalChangeReqEventid = $5004;
  WmiVdevTsfReportEventid = $5005;
  WmiVdevDeleteRespEventid = $5006;
  WmiVdevEncryptDecryptDataRespEventid = $5007;
  WmiVdevAddMacAddrToRxFilterStatusEventid = $5008;
  WmiPeerStaKickoutEventid = $6001;
  WmiPeerInfoEventid = $6002;
  WmiPeerTxFailCntThrEventid = $6003;
  WmiPeerEstimatedLinkspeedEventid = $6004;
  WmiPeerStateEventid = $6005;
  WmiPeerAssocConfEventid = $6006;
  WmiPeerDeleteRespEventid = $6007;
  WmiPeerRatecodeListEventid = $6008;
  WmiWdsPeerEventid = $6009;
  WmiPeerStaPsStatechgEventid = $600A;
  WmiPeerAntdivInfoEventid = $600B;
  WmiPeerReserved0Eventid = $600C;
  WmiPeerReserved1Eventid = $600D;
  WmiPeerReserved2Eventid = $600E;
  WmiPeerReserved3Eventid = $600F;
  WmiPeerReserved4Eventid = $6010;
  WmiPeerReserved5Eventid = $6011;
  WmiPeerReserved6Eventid = $6012;
  WmiPeerReserved7Eventid = $6013;
  WmiPeerReserved8Eventid = $6014;
  WmiPeerReserved9Eventid = $6015;
  WmiPeerReserved10Eventid = $6016;
  WmiPeerOperModeChangeEventid = $6017;
  WmiPeerTxPnResponseEventid = $6018;
  WmiPeerCfrCaptureEventid = $6019;
  WmiPeerCreateConfEventid = $601A;
  WmiMgmtRxEventid = $7001;
  WmiHostSwbaEventid = $7002;
  WmiTbttoffsetUpdateEventid = $7003;
  WmiOffloadBcnTxStatusEventid = $7004;
  WmiOffloadProbRespTxStatusEventid = $7005;
  WmiMgmtTxCompletionEventid = $7006;
  WmiMgmtTxBundleCompletionEventid = $7007;
  WmiTbttoffsetExtUpdateEventid = $7008;
  WmiOffchanDataTxCompletionEventid = $7009;
  WmiHostFilsDiscoveryEventid = $700A;
  WmiTxDelbaCompleteEventid = $8001;
  WmiTxAddbaCompleteEventid = $8002;
  WmiBaRspSsnEventid = $8003;
  WmiAggrStateTrigEventid = $8004;
  WmiRoamEventid = $B001;
  WmiProfileMatch = $B002;
  WmiRoamSynchEventid = $B003;
  WmiP2pDiscEventid = $D001;
  WmiP2pNoaEventid = $D002;
  WmiP2pListenOffloadStoppedEventid = $D003;
  WmiApPsEgapInfoEventid = $E001;
  WmiPdevResumeEventid = $11001;
  WmiWowWakeupHostEventid = $13001;
  WmiD0WowDisableAckEventid = $13002;
  WmiWowInitialWakeupEventid = $13003;
  WmiRttMeasurementReportEventid = $14001;
  WmiTsfMeasurementReportEventid = $14002;
  WmiRttErrorReportEventid = $14003;
  WmiStatsExtEventid = $16001;
  WmiIfaceLinkStatsEventid = $16002;
  WmiPeerLinkStatsEventid = $16003;
  WmiRadioLinkStatsEventid = $16004;
  WmiUpdateFwMemDumpEventid = $16005;
  WmiDiagEventLogSupportedEventid = $16006;
  WmiInstRssiStatsEventid = $16007;
  WmiRadioTxPowerLevelStatsEventid = $16008;
  WmiReportStatsEventid = $16009;
  WmiUpdateRcpiEventid = $1600A;
  WmiPeerStatsInfoEventid = $1600B;
  WmiRadioChanStatsEventid = $1600C;
  WmiNloMatchEventid = $18001;
  WmiNloScanCompleteEventid = $18002;
  WmiApfindEventid = $18003;
  WmiPasspointMatchEventid = $18004;
  WmiGtkOffloadStatusEventid = $19001;
  WmiGtkRekeyFailEventid = $19002;
  WmiCsaHandlingEventid = $1A001;
  WmiChatterPcQueryEventid = $1B001;
  WmiPdevDfsRadarDetectionEventid = $A001;
  WmiVdevDfsCacCompleteEventid = $A002;
  WmiVdevAdfsOcacCompleteEventid = $A003;
  WmiEchoEventid = $1D001;
  WmiPdevUtfEventid = $1D002;
  WmiDebugMesgEventid = $1D003;
  WmiUpdateStatsEventid = $1D004;
  WmiDebugPrintEventid = $1D005;
  WmiDcsInterferenceEventid = $1D006;
  WmiPdevQvitEventid = $1D007;
  WmiWlanProfileDataEventid = $1D008;
  WmiPdevFtmIntgEventid = $1D009;
  WmiWlanFreqAvoidEventid = $1D00A;
  WmiVdevGetKeepaliveEventid = $1D00B;
  WmiThermalMgmtEventid = $1D00C;
  WmiDiagDataContainerEventid = $1D00D;
  WmiHostAutoShutdownEventid = $1D00E;
  WmiUpdateWhalMibStatsEventid = $1D00F;
  WmiUpdateVdevRateStatsEventid = $1D010;
  WmiDiagEventid = $1D011;
  WmiOcbSetSchedEventid = $1D012;
  WmiDebugMesgFlushCompleteEventid = $1D013;
  WmiRssiBreachEventid = $1D014;
  WmiTransferDataToFlashCompleteEventid = $1D015;
  WmiPdevUtfScpcEventid = $1D016;
  WmiReadDataFromFlashEventid = $1D017;
  WmiReportRxAggrFailureEventid = $1D018;
  WmiPkgidEventid = $1D019;
  WmiGpioInputEventid = $1E001;
  WmiUploadhEventid = $1E002;
  WmiCapturehEventid = $1E003;
  WmiRfkillStateChangeEventid = $1E004;
  WmiTdlsPeerEventid = $20001;
  WmiStaSmpsForceModeComplEventid = $22001;
  WmiBatchScanEnabledEventid = $26001;
  WmiBatchScanResultEventid = $26002;
  WmiOemCapabilityEventid = $27001;
  WmiOemMeasurementReportEventid = $27002;
  WmiOemErrorReportEventid = $27003;
  WmiOemResponseEventid = $27004;
  WmiNanEventid = $28001;
  WmiNanDiscIfaceCreatedEventid = $28002;
  WmiNanDiscIfaceDeletedEventid = $28003;
  WmiNanStartedClusterEventid = $28004;
  WmiNanJoinedClusterEventid = $28005;
  WmiCoexReportAntennaIsolationEventid = $29001;
  WmiLpiResultEventid = $2B001;
  WmiLpiStatusEventid = $2B002;
  WmiLpiHandoffEventid = $2B003;
  WmiExtscanStartStopEventid = $2C001;
  WmiExtscanOperationEventid = $2C002;
  WmiExtscanTableUsageEventid = $2C003;
  WmiExtscanCachedResultsEventid = $2C004;
  WmiExtscanWlanChangeResultsEventid = $2C005;
  WmiExtscanHotlistMatchEventid = $2C006;
  WmiExtscanCapabilitiesEventid = $2C007;
  WmiExtscanHotlistSsidMatchEventid = $2C008;
  WmiMdnsStatsEventid = $2F001;
  WmiSapOflAddStaEventid = $30001;
  WmiSapOflDelStaEventid = $30002;
  WmiObssColorCollisionDetectionEventid = $2A001;
  WmiOcbSetConfigRespEventid = $31001;
  WmiOcbGetTsfTimerRespEventid = $31002;
  WmiDccGetStatsRespEventid = $31003;
  WmiDccUpdateNdlRespEventid = $31004;
  WmiDccStatsEventid = $31005;
  WmiSocSetHwModeRespEventid = $32001;
  WmiSocHwModeTransitionEventid = $32002;
  WmiSocSetDualMacConfigRespEventid = $32003;
  WmiMawcEnableSensorEventid = $34001;
  WmiBpfCapabiliyInfoEventid = $36001;
  WmiBpfVdevStatsInfoEventid = $36002;
  WmiRmcNewLeaderEventid = $24001;
  WmiRegChanListCcEventid = $3A001;
  Wmi11dNewCountryEventid = $3A002;
  WmiRegChanListCcExtEventid = $3A003;
  WmiNdiCapRspEventid = $38001;
  WmiNdpInitiatorRspEventid = $38002;
  WmiNdpResponderRspEventid = $38003;
  WmiNdpEndRspEventid = $38004;
  WmiNdpIndicationEventid = $38005;
  WmiNdpConfirmEventid = $38006;
  WmiNdpEndIndicationEventid = $38007;
  WmiTwtEnableEventid = $3E001;
  WmiTwtDisableEventid = $3E002;
  WmiTwtAddDialogEventid = $3E003;
  WmiTwtDelDialogEventid = $3E004;
  WmiTwtPauseDialogEventid = $3E005;
  WmiTwtResumeDialogEventid = $3E006;
  WmiPdevParamTxChainMask = 1;
  WmiPdevParamRxChainMask = 2;
  WmiPdevParamTxpowerLimit2g = 3;
  WmiPdevParamTxpowerLimit5g = 4;
  WmiPdevParamTxpowerScale = 5;
  WmiPdevParamBeaconGenMode = 6;
  WmiPdevParamBeaconTxMode = 7;
  WmiPdevParamResmgrOffchanMode = 8;
  WmiPdevParamProtectionMode = 9;
  WmiPdevParamDynamicBw = $A;
  WmiPdevParamNonAggSwRetryTh = $B;
  WmiPdevParamAggSwRetryTh = $C;
  WmiPdevParamStaKickoutTh = $D;
  WmiPdevParamAcAggrsizeScaling = $E;
  WmiPdevParamLtrEnable = $F;
  WmiPdevParamLtrAcLatencyBe = $10;
  WmiPdevParamLtrAcLatencyBk = $11;
  WmiPdevParamLtrAcLatencyVi = $12;
  WmiPdevParamLtrAcLatencyVo = $13;
  WmiPdevParamLtrAcLatencyTimeout = $14;
  WmiPdevParamLtrSleepOverride = $15;
  WmiPdevParamLtrRxOverride = $16;
  WmiPdevParamLtrTxActivityTimeout = $17;
  WmiPdevParamL1ssEnable = $18;
  WmiPdevParamDsleepEnable = $19;
  WmiPdevParamPcielpTxbufFlush = $1A;
  WmiPdevParamPcielpTxbufWatermark = $1B;
  WmiPdevParamPcielpTxbufTmoEn = $1C;
  WmiPdevParamPcielpTxbufTmoValue = $1D;
  WmiPdevParamPdevStatsUpdatePeriod = $1E;
  WmiPdevParamVdevStatsUpdatePeriod = $1F;
  WmiPdevParamPeerStatsUpdatePeriod = $20;
  WmiPdevParamBcnfltStatsUpdatePeriod = $21;
  WmiPdevParamPmfQos = $22;
  WmiPdevParamArpAcOverride = $23;
  WmiPdevParamDcs = $24;
  WmiPdevParamAniEnable = $25;
  WmiPdevParamAniPollPeriod = $26;
  WmiPdevParamAniListenPeriod = $27;
  WmiPdevParamAniOfdmLevel = $28;
  WmiPdevParamAniCckLevel = $29;
  WmiPdevParamDyntxchain = $2A;
  WmiPdevParamProxySta = $2B;
  WmiPdevParamIdlePsConfig = $2C;
  WmiPdevParamPowerGatingSleep = $2D;
  WmiPdevParamRfkillEnable = $2E;
  WmiPdevParamBurstDur = $2F;
  WmiPdevParamBurstEnable = $30;
  WmiPdevParamHwRfkillConfig = $31;
  WmiPdevParamLowPowerRfEnable = $32;
  WmiPdevParamL1ssTrack = $33;
  WmiPdevParamHystEn = $34;
  WmiPdevParamPowerCollapseEnable = $35;
  WmiPdevParamLedSysState = $36;
  WmiPdevParamLedEnable = $37;
  WmiPdevParamAudioOverWlanLatency = $38;
  WmiPdevParamAudioOverWlanEnable = $39;
  WmiPdevParamWhalMibStatsUpdateEnable = $3A;
  WmiPdevParamVdevRateStatsUpdatePeriod = $3B;
  WmiPdevParamCtsCbw = $3C;
  WmiPdevParamWntsConfig = $3D;
  WmiPdevParamAdaptiveEarlyRxEnable = $3E;
  WmiPdevParamAdaptiveEarlyRxMinSleepSlop = $3F;
  WmiPdevParamAdaptiveEarlyRxIncDecStep = $40;
  WmiPdevParamEarlyRxFixSleepSlop = $41;
  WmiPdevParamBmissBasedAdaptiveBtoEnable = $42;
  WmiPdevParamBmissBtoMinBcnTimeout = $43;
  WmiPdevParamBmissBtoIncDecStep = $44;
  WmiPdevParamBtoFixBcnTimeout = $45;
  WmiPdevParamCeBasedAdaptiveBtoEnable = $46;
  WmiPdevParamCeBtoComboCeValue = $47;
  WmiPdevParamTxChainMask2g = $48;
  WmiPdevParamRxChainMask2g = $49;
  WmiPdevParamTxChainMask5g = $4A;
  WmiPdevParamRxChainMask5g = $4B;
  WmiPdevParamTxChainMaskCck = $4C;
  WmiPdevParamTxChainMask1ss = $4D;
  WmiPdevParamCts2selfForP2pGoConfig = $4E;
  WmiPdevParamTxpowerDecrDb = $4F;
  WmiPdevParamAggrBurst = $50;
  WmiPdevParamRxDecapMode = $51;
  WmiPdevParamFastChannelReset = $52;
  WmiPdevParamSmartAntennaDefaultAntenna = $53;
  WmiPdevParamAntennaGain = $54;
  WmiPdevParamRxFilter = $55;
  WmiPdevSetMcastToUcastTid = $56;
  WmiPdevParamProxyStaMode = $57;
  WmiPdevParamSetMcast2ucastMode = $58;
  WmiPdevParamSetMcast2ucastBuffer = $59;
  WmiPdevParamRemoveMcast2ucastBuffer = $5A;
  WmiPdevPeerStaPsStatechgEnable = $5B;
  WmiPdevParamIgmpmldAcOverride = $5C;
  WmiPdevParamBlockInterbss = $5D;
  WmiPdevParamSetDisableResetCmdid = $5E;
  WmiPdevParamSetMsduTtlCmdid = $5F;
  WmiPdevParamSetPpduDurationCmdid = $60;
  WmiPdevParamTxbfSoundPeriodCmdid = $61;
  WmiPdevParamSetPromiscModeCmdid = $62;
  WmiPdevParamSetBurstModeCmdid = $63;
  WmiPdevParamEnStats = $64;
  WmiPdevParamMuGroupPolicy = $65;
  WmiPdevParamNoiseDetection = $66;
  WmiPdevParamNoiseThreshold = $67;
  WmiPdevParamDpdEnable = $68;
  WmiPdevParamSetMcastBcastEcho = $69;
  WmiPdevParamAtfStrictSch = $6A;
  WmiPdevParamAtfSchedDuration = $6B;
  WmiPdevParamAntPlzn = $6C;
  WmiPdevParamMgmtRetryLimit = $6D;
  WmiPdevParamSensitivityLevel = $6E;
  WmiPdevParamSignedTxpower2g = $6F;
  WmiPdevParamSignedTxpower5g = $70;
  WmiPdevParamEnablePerTidAmsdu = $71;
  WmiPdevParamEnablePerTidAmpdu = $72;
  WmiPdevParamCcaThreshold = $73;
  WmiPdevParamRtsFixedRate = $74;
  WmiPdevParamPdevReset = $75;
  WmiPdevParamWapiMbssidOffset = $76;
  WmiPdevParamArpDbgSrcaddr = $77;
  WmiPdevParamArpDbgDstaddr = $78;
  WmiPdevParamAtfObssNoiseSch = $79;
  WmiPdevParamAtfObssNoiseScalingFactor = $7A;
  WmiPdevParamCustTxpowerScale = $7B;
  WmiPdevParamAtfDynamicEnable = $7C;
  WmiPdevParamCtrlRetryLimit = $7D;
  WmiPdevParamPropagationDelay = $7E;
  WmiPdevParamEnaAntDiv = $7F;
  WmiPdevParamForceChainAnt = $80;
  WmiPdevParamAntDivSelftest = $81;
  WmiPdevParamAntDivSelftestIntvl = $82;
  WmiPdevParamStatsObservationPeriod = $83;
  WmiPdevParamTxPpduDelayBinSizeMs = $84;
  WmiPdevParamTxPpduDelayArrayLen = $85;
  WmiPdevParamTxMpduAggrArrayLen = $86;
  WmiPdevParamRxMpduAggrArrayLen = $87;
  WmiPdevParamTxSchDelay = $88;
  WmiPdevParamEnableRtsSifsBursting = $89;
  WmiPdevParamMaxMpdusInAmpdu = $8A;
  WmiPdevParamPeerStatsInfoEnable = $8B;
  WmiPdevParamFastPwrTransition = $8C;
  WmiPdevParamRadioChanStatsEnable = $8D;
  WmiPdevParamRadioDiagnosisEnable = $8E;
  WmiPdevParamMeshMcastEnable = $8F;
  WmiPdevParamPerPeerCfrEnable = $A8;
  WmiPdevParamSetCmdObssPdThreshold = $BC;
  WmiPdevParamSetCmdObssPdPerAc = $BE;
  WmiPdevParamEnableSrProhibit = $C6;
  WmiVdevParamRtsThreshold = 1;
  WmiVdevParamFragmentationThreshold = 2;
  WmiVdevParamBeaconInterval = 3;
  WmiVdevParamListenInterval = 4;
  WmiVdevParamMulticastRate = 5;
  WmiVdevParamMgmtTxRate = 6;
  WmiVdevParamSlotTime = 7;
  WmiVdevParamPreamble = 8;
  WmiVdevParamSwbaTime = 9;
  WmiVdevStatsUpdatePeriod = $A;
  WmiVdevPwrsaveAgeoutTime = $B;
  WmiVdevHostSwbaInterval = $C;
  WmiVdevParamDtimPeriod = $D;
  WmiVdevOcSchedulerAirTimeLimit = $E;
  WmiVdevParamWds = $F;
  WmiVdevParamAtimWindow = $10;
  WmiVdevParamBmissCountMax = $11;
  WmiVdevParamBmissFirstBcnt = $12;
  WmiVdevParamBmissFinalBcnt = $13;
  WmiVdevParamFeatureWmm = $14;
  WmiVdevParamChwidth = $15;
  WmiVdevParamChextoffset = $16;
  WmiVdevParamDisableHtprotection = $17;
  WmiVdevParamStaQuickkickout = $18;
  WmiVdevParamMgmtRate = $19;
  WmiVdevParamProtectionMode = $1A;
  WmiVdevParamFixedRate = $1B;
  WmiVdevParamSgi = $1C;
  WmiVdevParamLdpc = $1D;
  WmiVdevParamTxStbc = $1E;
  WmiVdevParamRxStbc = $1F;
  WmiVdevParamIntraBssFwd = $20;
  WmiVdevParamDefKeyid = $21;
  WmiVdevParamNss = $22;
  WmiVdevParamBcastDataRate = $23;
  WmiVdevParamMcastDataRate = $24;
  WmiVdevParamMcastIndicate = $25;
  WmiVdevParamDhcpIndicate = $26;
  WmiVdevParamUnknownDestIndicate = $27;
  WmiVdevParamApKeepaliveMinIdleInactiveTimeSecs = $28;
  WmiVdevParamApKeepaliveMaxIdleInactiveTimeSecs = $29;
  WmiVdevParamApKeepaliveMaxUnresponsiveTimeSecs = $2A;
  WmiVdevParamApEnableNawds = $2B;
  WmiVdevParamEnableRtscts = $2C;
  WmiVdevParamTxbf = $2D;
  WmiVdevParamPacketPowersave = $2E;
  WmiVdevParamDropUnencry = $2F;
  WmiVdevParamTxEncapType = $30;
  WmiVdevParamApDetectOutOfSyncSleepingStaTimeSecs = $31;
  WmiVdevParamEarlyRxAdjustEnable = $32;
  WmiVdevParamEarlyRxTgtBmissNum = $33;
  WmiVdevParamEarlyRxBmissSampleCycle = $34;
  WmiVdevParamEarlyRxSlopStep = $35;
  WmiVdevParamEarlyRxInitSlop = $36;
  WmiVdevParamEarlyRxAdjustPause = $37;
  WmiVdevParamTxPwrlimit = $38;
  WmiVdevParamSnrNumForCal = $39;
  WmiVdevParamRoamFwOffload = $3A;
  WmiVdevParamEnableRmc = $3B;
  WmiVdevParamIbssMaxBcnLostMs = $3C;
  WmiVdevParamMaxRate = $3D;
  WmiVdevParamEarlyRxDriftSample = $3E;
  WmiVdevParamSetIbssTxFailCntThr = $3F;
  WmiVdevParamEbtResyncTimeout = $40;
  WmiVdevParamAggrTrigEventEnable = $41;
  WmiVdevParamIsIbssPowerSaveAllowed = $42;
  WmiVdevParamIsPowerCollapseAllowed = $43;
  WmiVdevParamIsAwakeOnTxrxEnabled = $44;
  WmiVdevParamInactivityCnt = $45;
  WmiVdevParamTxspEndInactivityTimeMs = $46;
  WmiVdevParamDtimPolicy = $47;
  WmiVdevParamIbssPsWarmupTimeSecs = $48;
  WmiVdevParamIbssPs1rxChainInAtimWindowEnable = $49;
  WmiVdevParamRxLeakWindow = $4A;
  WmiVdevParamStatsAvgFactor = $4B;
  WmiVdevParamDisconnectTh = $4C;
  WmiVdevParamRtsctsRate = $4D;
  WmiVdevParamMccRtsctsProtectionEnable = $4E;
  WmiVdevParamMccBroadcastProbeEnable = $4F;
  WmiVdevParamTxpowerScale = $50;
  WmiVdevParamTxpowerScaleDecrDb = $51;
  WmiVdevParamMcast2ucastSet = $52;
  WmiVdevParamRcNumRetries = $53;
  WmiVdevParamCabqMaxdur = $54;
  WmiVdevParamMfptestSet = $55;
  WmiVdevParamRtsFixedRate = $56;
  WmiVdevParamVhtSgimask = $57;
  WmiVdevParamVht80Ratemask = $58;
  WmiVdevParamProxySta = $59;
  WmiVdevParamVirtualCellMode = $5A;
  WmiVdevParamRxDecapType = $5B;
  WmiVdevParamBwNssRatemask = $5C;
  WmiVdevParamSensorAp = $5D;
  WmiVdevParamBeaconRate = $5E;
  WmiVdevParamDtimEnableCts = $5F;
  WmiVdevParamStaKickout = $60;
  WmiVdevParamCapabilities = $61;
  WmiVdevParamTsfIncrement = $62;
  WmiVdevParamAmpduPerAc = $63;
  WmiVdevParamRxFilter = $64;
  WmiVdevParamMgmtTxPower = $65;
  WmiVdevParamNonAggSwRetryTh = $66;
  WmiVdevParamAggSwRetryTh = $67;
  WmiVdevParamDisableDynBwRts = $68;
  WmiVdevParamAtfSsidSchedPolicy = $69;
  WmiVdevParamHeDcm = $6A;
  WmiVdevParamHeRangeExt = $6B;
  WmiVdevParamEnableBcastProbeResponse = $6C;
  WmiVdevParamFilsMaxChannelGuardTime = $6D;
  WmiVdevParamHeLtf = $74;
  WmiVdevParamEnableDisableRttResponderRole = $7D;
  WmiVdevParamBaMode = $7E;
  WmiVdevParamAutorateMiscCfg = $80;
  WmiVdevParamSetHeSoundingMode = $87;
  WmiVdevParam6ghzParams = $99;
  WmiVdevParamPrototype = $8000;
  WmiVdevParamBssColor = $8001;
  WmiVdevParamSetHemuMode = $8002;
  WmiVdevParamHeops031 = $8003;
  WmiPeerAuth = 1;
  WmiPeerQos = 2;
  WmiPeerNeedPtk4Way = 4;
  WmiPeerNeedGtk2Way = $10;
  WmiPeerHe = $400;
  WmiPeerApsd = $800;
  WmiPeerHt = $1000;
  WmiPeer40mhz = $2000;
  WmiPeerStbc = $8000;
  WmiPeerLdpc = $10000;
  WmiPeerDynMimops = $20000;
  WmiPeerStaticMimops = $40000;
  WmiPeerSpatialMux = $200000;
  WmiPeerTwtReq = $400000;
  WmiPeerTwtResp = $800000;
  WmiPeerVht = $2000000;
  WmiPeer80mhz = $4000000;
  WmiPeerPmf = $8000000;
  WmiPeerIsP2pCapable = $20000000;
  WmiPeer160mhz = $40000000;
  WmiPeerSafemodeEn = $80000000;
  WmiTagLastReserved = $F;
  WmiTagFirstArrayEnum = $10;
  WmiTagArrayUint32 = $10;
  WmiTagArrayByte = $11;
  WmiTagArrayStruct = $12;
  WmiTagArrayFixedStruct = $13;
  WmiTagLastArrayEnum = $1F;
  WmiTagServiceReadyEvent = $20;
  WmiTagHalRegCapabilities = $21;
  WmiTagWlanHostMemReq = $22;
  WmiTagReadyEvent = $23;
  WmiTagScanEvent = $24;
  WmiTagPdevTpcConfigEvent = $25;
  WmiTagChanInfoEvent = $26;
  WmiTagCombPhyerrRxHdr = $27;
  WmiTagVdevStartResponseEvent = $28;
  WmiTagVdevStoppedEvent = $29;
  WmiTagVdevInstallKeyCompleteEvent = $2A;
  WmiTagPeerStaKickoutEvent = $2B;
  WmiTagMgmtRxHdr = $2C;
  WmiTagTbttOffsetEvent = $2D;
  WmiTagTxDelbaCompleteEvent = $2E;
  WmiTagTxAddbaCompleteEvent = $2F;
  WmiTagRoamEvent = $30;
  WmiTagWowEventInfo = $31;
  WmiTagWowEventInfoSectionBitmap = $32;
  WmiTagRttEventHeader = $33;
  WmiTagRttErrorReportEvent = $34;
  WmiTagRttMeasEvent = $35;
  WmiTagEchoEvent = $36;
  WmiTagFtmIntgEvent = $37;
  WmiTagVdevGetKeepaliveEvent = $38;
  WmiTagGpioInputEvent = $39;
  WmiTagCsaEvent = $3A;
  WmiTagGtkOffloadStatusEvent = $3B;
  WmiTagIgtkInfo = $3C;
  WmiTagDcsInterferenceEvent = $3D;
  WmiTagAthDcsCwInt = $3E;
  WmiTagWlanDcsCwInt = $3E;
  WmiTagAthDcsWlanIntStat = $3F;
  WmiTagWlanDcsImTgtStatsT = $3F;
  WmiTagWlanProfileCtxT = $40;
  WmiTagWlanProfileT = $41;
  WmiTagPdevQvitEvent = $42;
  WmiTagHostSwbaEvent = $43;
  WmiTagTimInfo = $44;
  WmiTagP2pNoaInfo = $45;
  WmiTagStatsEvent = $46;
  WmiTagAvoidFreqRangesEvent = $47;
  WmiTagAvoidFreqRangeDesc = $48;
  WmiTagGtkRekeyFailEvent = $49;
  WmiTagInitCmd = $4A;
  WmiTagResourceConfig = $4B;
  WmiTagWlanHostMemoryChunk = $4C;
  WmiTagStartScanCmd = $4D;
  WmiTagStopScanCmd = $4E;
  WmiTagScanChanListCmd = $4F;
  WmiTagChannel = $50;
  WmiTagPdevSetRegdomainCmd = $51;
  WmiTagPdevSetParamCmd = $52;
  WmiTagPdevSetWmmParamsCmd = $53;
  WmiTagWmmParams = $54;
  WmiTagPdevSetQuietCmd = $55;
  WmiTagVdevCreateCmd = $56;
  WmiTagVdevDeleteCmd = $57;
  WmiTagVdevStartRequestCmd = $58;
  WmiTagP2pNoaDescriptor = $59;
  WmiTagP2pGoSetBeaconIe = $5A;
  WmiTagGtkOffloadCmd = $5B;
  WmiTagVdevUpCmd = $5C;
  WmiTagVdevStopCmd = $5D;
  WmiTagVdevDownCmd = $5E;
  WmiTagVdevSetParamCmd = $5F;
  WmiTagVdevInstallKeyCmd = $60;
  WmiTagPeerCreateCmd = $61;
  WmiTagPeerDeleteCmd = $62;
  WmiTagPeerFlushTidsCmd = $63;
  WmiTagPeerSetParamCmd = $64;
  WmiTagPeerAssocCompleteCmd = $65;
  WmiTagVhtRateSet = $66;
  WmiTagBcnTmplCmd = $67;
  WmiTagPrbTmplCmd = $68;
  WmiTagBcnPrbInfo = $69;
  WmiTagPeerTidAddbaCmd = $6A;
  WmiTagPeerTidDelbaCmd = $6B;
  WmiTagStaPowersaveModeCmd = $6C;
  WmiTagStaPowersaveParamCmd = $6D;
  WmiTagStaDtimPsMethodCmd = $6E;
  WmiTagRoamScanMode = $6F;
  WmiTagRoamScanRssiThreshold = $70;
  WmiTagRoamScanPeriod = $71;
  WmiTagRoamScanRssiChangeThreshold = $72;
  WmiTagPdevSuspendCmd = $73;
  WmiTagPdevResumeCmd = $74;
  WmiTagAddBcnFilterCmd = $75;
  WmiTagRmvBcnFilterCmd = $76;
  WmiTagWowEnableCmd = $77;
  WmiTagWowHostwakeupFromSleepCmd = $78;
  WmiTagStaUapsdAutoTrigCmd = $79;
  WmiTagStaUapsdAutoTrigParam = $7A;
  WmiTagSetArpNsOffloadCmd = $7B;
  WmiTagArpOffloadTuple = $7C;
  WmiTagNsOffloadTuple = $7D;
  WmiTagFtmIntgCmd = $7E;
  WmiTagStaKeepaliveCmd = $7F;
  WmiTagStaKeepaliveArpResponse = $80;
  WmiTagP2pSetVendorIeDataCmd = $81;
  WmiTagApPsPeerCmd = $82;
  WmiTagPeerRateRetrySchedCmd = $83;
  WmiTagWlanProfileTriggerCmd = $84;
  WmiTagWlanProfileSetHistIntvlCmd = $85;
  WmiTagWlanProfileGetProfDataCmd = $86;
  WmiTagWlanProfileEnableProfileIdCmd = $87;
  WmiTagWowDelPatternCmd = $88;
  WmiTagWowAddDelEvtCmd = $89;
  WmiTagRttMeasreqHead = $8A;
  WmiTagRttMeasreqBody = $8B;
  WmiTagRttTsfCmd = $8C;
  WmiTagVdevSpectralConfigureCmd = $8D;
  WmiTagVdevSpectralEnableCmd = $8E;
  WmiTagRequestStatsCmd = $8F;
  WmiTagNloConfigCmd = $90;
  WmiTagNloConfiguredParameters = $91;
  WmiTagCsaOffloadEnableCmd = $92;
  WmiTagCsaOffloadChanswitchCmd = $93;
  WmiTagChatterSetModeCmd = $94;
  WmiTagEchoCmd = $95;
  WmiTagVdevSetKeepaliveCmd = $96;
  WmiTagVdevGetKeepaliveCmd = $97;
  WmiTagForceFwHangCmd = $98;
  WmiTagGpioConfigCmd = $99;
  WmiTagGpioOutputCmd = $9A;
  WmiTagPeerAddWdsEntryCmd = $9B;
  WmiTagPeerRemoveWdsEntryCmd = $9C;
  WmiTagBcnTxHdr = $9D;
  WmiTagBcnSendFromHostCmd = $9E;
  WmiTagMgmtTxHdr = $9F;
  WmiTagAddbaClearRespCmd = $A0;
  WmiTagAddbaSendCmd = $A1;
  WmiTagDelbaSendCmd = $A2;
  WmiTagAddbaSetresponseCmd = $A3;
  WmiTagSendSingleamsduCmd = $A4;
  WmiTagPdevPktlogEnableCmd = $A5;
  WmiTagPdevPktlogDisableCmd = $A6;
  WmiTagPdevSetHtIeCmd = $A7;
  WmiTagPdevSetVhtIeCmd = $A8;
  WmiTagPdevSetDscpTidMapCmd = $A9;
  WmiTagPdevGreenApPsEnableCmd = $AA;
  WmiTagPdevGetTpcConfigCmd = $AB;
  WmiTagPdevSetBaseMacaddrCmd = $AC;
  WmiTagPeerMcastGroupCmd = $AD;
  WmiTagRoamApProfile = $AE;
  WmiTagApProfile = $AF;
  WmiTagScanSchPriorityTableCmd = $B0;
  WmiTagPdevDfsEnableCmd = $B1;
  WmiTagPdevDfsDisableCmd = $B2;
  WmiTagWowAddPatternCmd = $B3;
  WmiTagWowBitmapPatternT = $B4;
  WmiTagWowIpv4SyncPatternT = $B5;
  WmiTagWowIpv6SyncPatternT = $B6;
  WmiTagWowMagicPatternCmd = $B7;
  WmiTagScanUpdateRequestCmd = $B8;
  WmiTagChatterPktCoalescingFilter = $B9;
  WmiTagChatterCoalescingAddFilterCmd = $BA;
  WmiTagChatterCoalescingDeleteFilterCmd = $BB;
  WmiTagChatterCoalescingQueryCmd = $BC;
  WmiTagTxbfCmd = $BD;
  WmiTagDebugLogConfigCmd = $BE;
  WmiTagNloEvent = $BF;
  WmiTagChatterQueryReplyEvent = $C0;
  WmiTagUploadHHdr = $C1;
  WmiTagCaptureHEventHdr = $C2;
  WmiTagVdevWnmSleepmodeCmd = $C3;
  WmiTagVdevIpsecNatkeepaliveFilterCmd = $C4;
  WmiTagVdevWmmAddtsCmd = $C5;
  WmiTagVdevWmmDeltsCmd = $C6;
  WmiTagVdevSetWmmParamsCmd = $C7;
  WmiTagTdlsSetStateCmd = $C8;
  WmiTagTdlsPeerUpdateCmd = $C9;
  WmiTagTdlsPeerEvent = $CA;
  WmiTagTdlsPeerCapabilities = $CB;
  WmiTagVdevMccSetTbttModeCmd = $CC;
  WmiTagRoamChanList = $CD;
  WmiTagVdevMccBcnIntvlChangeEvent = $CE;
  WmiTagResmgrAdaptiveOcsEnableDisableCmd = $CF;
  WmiTagResmgrSetChanTimeQuotaCmd = $D0;
  WmiTagResmgrSetChanLatencyCmd = $D1;
  WmiTagBaReqSsnCmd = $D2;
  WmiTagBaRspSsnEvent = $D3;
  WmiTagStaSmpsForceModeCmd = $D4;
  WmiTagSetMcastbcastFilterCmd = $D5;
  WmiTagP2pSetOpppsCmd = $D6;
  WmiTagP2pSetNoaCmd = $D7;
  WmiTagBaReqSsnCmdSubStructParam = $D8;
  WmiTagBaReqSsnEventSubStructParam = $D9;
  WmiTagStaSmpsParamCmd = $DA;
  WmiTagVdevSetGtxParamsCmd = $DB;
  WmiTagMccSchedTrafficStatsCmd = $DC;
  WmiTagMccSchedStaTrafficStats = $DD;
  WmiTagOffloadBcnTxStatusEvent = $DE;
  WmiTagP2pNoaEvent = $DF;
  WmiTagHbSetEnableCmd = $E0;
  WmiTagHbSetTcpParamsCmd = $E1;
  WmiTagHbSetTcpPktFilterCmd = $E2;
  WmiTagHbSetUdpParamsCmd = $E3;
  WmiTagHbSetUdpPktFilterCmd = $E4;
  WmiTagHbIndEvent = $E5;
  WmiTagTxPauseEvent = $E6;
  WmiTagRfkillEvent = $E7;
  WmiTagDfsRadarEvent = $E8;
  WmiTagDfsPhyerrFilterEnaCmd = $E9;
  WmiTagDfsPhyerrFilterDisCmd = $EA;
  WmiTagBatchScanResultScanList = $EB;
  WmiTagBatchScanResultNetworkInfo = $EC;
  WmiTagBatchScanEnableCmd = $ED;
  WmiTagBatchScanDisableCmd = $EE;
  WmiTagBatchScanTriggerResultCmd = $EF;
  WmiTagBatchScanEnabledEvent = $F0;
  WmiTagBatchScanResultEvent = $F1;
  WmiTagVdevPlmreqStartCmd = $F2;
  WmiTagVdevPlmreqStopCmd = $F3;
  WmiTagThermalMgmtCmd = $F4;
  WmiTagThermalMgmtEvent = $F5;
  WmiTagPeerInfoReqCmd = $F6;
  WmiTagPeerInfoEvent = $F7;
  WmiTagPeerInfo = $F8;
  WmiTagPeerTxFailCntThrEvent = $F9;
  WmiTagRmcSetModeCmd = $FA;
  WmiTagRmcSetActionPeriodCmd = $FB;
  WmiTagRmcConfigCmd = $FC;
  WmiTagMhfOffloadSetModeCmd = $FD;
  WmiTagMhfOffloadPlumbRoutingTableCmd = $FE;
  WmiTagAddProactiveArpRspPatternCmd = $FF;
  WmiTagDelProactiveArpRspPatternCmd = $100;
  WmiTagNanCmdParam = $101;
  WmiTagNanEventHdr = $102;
  WmiTagPdevL1ssTrackEvent = $103;
  WmiTagDiagDataContainerEvent = $104;
  WmiTagModemPowerStateCmdParam = $105;
  WmiTagPeerGetEstimatedLinkspeedCmd = $106;
  WmiTagPeerEstimatedLinkspeedEvent = $107;
  WmiTagAggrStateTrigEvent = $108;
  WmiTagMhfOffloadRoutingTableEntry = $109;
  WmiTagRoamScanCmd = $10A;
  WmiTagReqStatsExtCmd = $10B;
  WmiTagStatsExtEvent = $10C;
  WmiTagObssScanEnableCmd = $10D;
  WmiTagObssScanDisableCmd = $10E;
  WmiTagOffloadPrbRspTxStatusEvent = $10F;
  WmiTagPdevSetLedConfigCmd = $110;
  WmiTagHostAutoShutdownCfgCmd = $111;
  WmiTagHostAutoShutdownEvent = $112;
  WmiTagUpdateWhalMibStatsEvent = $113;
  WmiTagChanAvoidUpdateCmdParam = $114;
  WmiTagWowIoacPktPatternT = $115;
  WmiTagWowIoacTmrPatternT = $116;
  WmiTagWowIoacAddKeepaliveCmd = $117;
  WmiTagWowIoacDelKeepaliveCmd = $118;
  WmiTagWowIoacKeepaliveT = $119;
  WmiTagWowIoacAddPatternCmd = $11A;
  WmiTagWowIoacDelPatternCmd = $11B;
  WmiTagStartLinkStatsCmd = $11C;
  WmiTagClearLinkStatsCmd = $11D;
  WmiTagRequestLinkStatsCmd = $11E;
  WmiTagIfaceLinkStatsEvent = $11F;
  WmiTagRadioLinkStatsEvent = $120;
  WmiTagPeerStatsEvent = $121;
  WmiTagChannelStats = $122;
  WmiTagRadioLinkStats = $123;
  WmiTagRateStats = $124;
  WmiTagPeerLinkStats = $125;
  WmiTagWmmAcStats = $126;
  WmiTagIfaceLinkStats = $127;
  WmiTagLpiMgmtSnoopingConfigCmd = $128;
  WmiTagLpiStartScanCmd = $129;
  WmiTagLpiStopScanCmd = $12A;
  WmiTagLpiResultEvent = $12B;
  WmiTagPeerStateEvent = $12C;
  WmiTagExtscanBucketCmd = $12D;
  WmiTagExtscanBucketChannelEvent = $12E;
  WmiTagExtscanStartCmd = $12F;
  WmiTagExtscanStopCmd = $130;
  WmiTagExtscanConfigureWlanChangeMonitorCmd = $131;
  WmiTagExtscanWlanChangeBssidParamCmd = $132;
  WmiTagExtscanConfigureHotlistMonitorCmd = $133;
  WmiTagExtscanGetCachedResultsCmd = $134;
  WmiTagExtscanGetWlanChangeResultsCmd = $135;
  WmiTagExtscanSetCapabilitiesCmd = $136;
  WmiTagExtscanGetCapabilitiesCmd = $137;
  WmiTagExtscanOperationEvent = $138;
  WmiTagExtscanStartStopEvent = $139;
  WmiTagExtscanTableUsageEvent = $13A;
  WmiTagExtscanWlanDescriptorEvent = $13B;
  WmiTagExtscanRssiInfoEvent = $13C;
  WmiTagExtscanCachedResultsEvent = $13D;
  WmiTagExtscanWlanChangeResultsEvent = $13E;
  WmiTagExtscanWlanChangeResultBssidEvent = $13F;
  WmiTagExtscanHotlistMatchEvent = $140;
  WmiTagExtscanCapabilitiesEvent = $141;
  WmiTagExtscanCacheCapabilitiesEvent = $142;
  WmiTagExtscanWlanChangeMonitorCapabilitiesEvent = $143;
  WmiTagExtscanHotlistMonitorCapabilitiesEvent = $144;
  WmiTagD0WowEnableDisableCmd = $145;
  WmiTagD0WowDisableAckEvent = $146;
  WmiTagUnitTestCmd = $147;
  WmiTagRoamOffloadTlvParam = $148;
  WmiTagRoam11iOffloadTlvParam = $149;
  WmiTagRoam11rOffloadTlvParam = $14A;
  WmiTagRoamEseOffloadTlvParam = $14B;
  WmiTagRoamSynchEvent = $14C;
  WmiTagRoamSynchComplete = $14D;
  WmiTagExtwowEnableCmd = $14E;
  WmiTagExtwowSetAppType1ParamsCmd = $14F;
  WmiTagExtwowSetAppType2ParamsCmd = $150;
  WmiTagLpiStatusEvent = $151;
  WmiTagLpiHandoffEvent = $152;
  WmiTagVdevRateStatsEvent = $153;
  WmiTagVdevRateHtInfo = $154;
  WmiTagRicRequest = $155;
  WmiTagPdevGetTemperatureCmd = $156;
  WmiTagPdevTemperatureEvent = $157;
  WmiTagSetDhcpServerOffloadCmd = $158;
  WmiTagTpcChainmaskConfigCmd = $159;
  WmiTagRicTspec = $15A;
  WmiTagTpcChainmaskConfig = $15B;
  WmiTagIpaOffloadEnableDisableCmd = $15C;
  WmiTagScanProbReqOuiCmd = $15D;
  WmiTagKeyMaterial = $15E;
  WmiTagTdlsSetOffchanModeCmd = $15F;
  WmiTagSetLedFlashingCmd = $160;
  WmiTagMdnsOffloadCmd = $161;
  WmiTagMdnsSetFqdnCmd = $162;
  WmiTagMdnsSetRespCmd = $163;
  WmiTagMdnsGetStatsCmd = $164;
  WmiTagMdnsStatsEvent = $165;
  WmiTagRoamInvokeCmd = $166;
  WmiTagPdevResumeEvent = $167;
  WmiTagPdevSetAntennaDiversityCmd = $168;
  WmiTagSapOflEnableCmd = $169;
  WmiTagSapOflAddStaEvent = $16A;
  WmiTagSapOflDelStaEvent = $16B;
  WmiTagApfindCmdParam = $16C;
  WmiTagApfindEventHdr = $16D;
  WmiTagOcbSetSchedCmd = $16E;
  WmiTagOcbSetSchedEvent = $16F;
  WmiTagOcbSetConfigCmd = $170;
  WmiTagOcbSetConfigRespEvent = $171;
  WmiTagOcbSetUtcTimeCmd = $172;
  WmiTagOcbStartTimingAdvertCmd = $173;
  WmiTagOcbStopTimingAdvertCmd = $174;
  WmiTagOcbGetTsfTimerCmd = $175;
  WmiTagOcbGetTsfTimerRespEvent = $176;
  WmiTagDccGetStatsCmd = $177;
  WmiTagDccChannelStatsRequest = $178;
  WmiTagDccGetStatsRespEvent = $179;
  WmiTagDccClearStatsCmd = $17A;
  WmiTagDccUpdateNdlCmd = $17B;
  WmiTagDccUpdateNdlRespEvent = $17C;
  WmiTagDccStatsEvent = $17D;
  WmiTagOcbChannel = $17E;
  WmiTagOcbScheduleElement = $17F;
  WmiTagDccNdlStatsPerChannel = $180;
  WmiTagDccNdlChan = $181;
  WmiTagQosParameter = $182;
  WmiTagDccNdlActiveStateConfig = $183;
  WmiTagRoamScanExtendedThresholdParam = $184;
  WmiTagRoamFilter = $185;
  WmiTagPasspointConfigCmd = $186;
  WmiTagPasspointEventHdr = $187;
  WmiTagExtscanConfigureHotlistSsidMonitorCmd = $188;
  WmiTagExtscanHotlistSsidMatchEvent = $189;
  WmiTagVdevTsfTstampActionCmd = $18A;
  WmiTagVdevTsfReportEvent = $18B;
  WmiTagGetFwMemDump = $18C;
  WmiTagUpdateFwMemDump = $18D;
  WmiTagFwMemDumpParams = $18E;
  WmiTagDebugMesgFlush = $18F;
  WmiTagDebugMesgFlushComplete = $190;
  WmiTagPeerSetRateReportCondition = $191;
  WmiTagRoamSubnetChangeConfig = $192;
  WmiTagVdevSetIeCmd = $193;
  WmiTagRssiBreachMonitorConfig = $194;
  WmiTagRssiBreachEvent = $195;
  WmiTagWowEventInitialWakeup = $196;
  WmiTagSocSetPclCmd = $197;
  WmiTagSocSetHwModeCmd = $198;
  WmiTagSocSetHwModeResponseEvent = $199;
  WmiTagSocHwModeTransitionEvent = $19A;
  WmiTagVdevTxrxStreams = $19B;
  WmiTagSocSetHwModeResponseVdevMacEntry = $19C;
  WmiTagSocSetDualMacConfigCmd = $19D;
  WmiTagSocSetDualMacConfigResponseEvent = $19E;
  WmiTagWowIoacSockPatternT = $19F;
  WmiTagWowEnableIcmpv6NaFltCmd = $1A0;
  WmiTagDiagEventLogConfig = $1A1;
  WmiTagDiagEventLogSupportedEventFixedParams = $1A2;
  WmiTagPacketFilterConfig = $1A3;
  WmiTagPacketFilterEnable = $1A4;
  WmiTagSapSetBlacklistParamCmd = $1A5;
  WmiTagMgmtTxSendCmd = $1A6;
  WmiTagMgmtTxComplEvent = $1A7;
  WmiTagSocSetAntennaModeCmd = $1A8;
  WmiTagWowUdpSvcOfldCmd = $1A9;
  WmiTagLroInfoCmd = $1AA;
  WmiTagRoamEarlystopRssiThresParam = $1AB;
  WmiTagServiceReadyExtEvent = $1AC;
  WmiTagMawcSensorReportIndCmd = $1AD;
  WmiTagMawcEnableSensorEvent = $1AE;
  WmiTagRoamConfigureMawcCmd = $1AF;
  WmiTagNloConfigureMawcCmd = $1B0;
  WmiTagExtscanConfigureMawcCmd = $1B1;
  WmiTagPeerAssocConfEvent = $1B2;
  WmiTagWowHostwakeupGpioPinPatternConfigCmd = $1B3;
  WmiTagApPsEgapParamCmd = $1B4;
  WmiTagApPsEgapInfoEvent = $1B5;
  WmiTagPmfOffloadSetSaQueryCmd = $1B6;
  WmiTagTransferDataToFlashCmd = $1B7;
  WmiTagTransferDataToFlashCompleteEvent = $1B8;
  WmiTagScpcEvent = $1B9;
  WmiTagApPsEgapInfoChainmaskList = $1BA;
  WmiTagStaSmpsForceModeCompleteEvent = $1BB;
  WmiTagBpfGetCapabilityCmd = $1BC;
  WmiTagBpfCapabilityInfoEvt = $1BD;
  WmiTagBpfGetVdevStatsCmd = $1BE;
  WmiTagBpfVdevStatsInfoEvt = $1BF;
  WmiTagBpfSetVdevInstructionsCmd = $1C0;
  WmiTagBpfDelVdevInstructionsCmd = $1C1;
  WmiTagVdevDeleteRespEvent = $1C2;
  WmiTagPeerDeleteRespEvent = $1C3;
  WmiTagRoamDenseThresParam = $1C4;
  WmiTagEnloCandidateScoreParam = $1C5;
  WmiTagPeerUpdateWdsEntryCmd = $1C6;
  WmiTagVdevConfigRatemask = $1C7;
  WmiTagPdevFipsCmd = $1C8;
  WmiTagPdevSmartAntEnableCmd = $1C9;
  WmiTagPdevSmartAntSetRxAntennaCmd = $1CA;
  WmiTagPeerSmartAntSetTxAntennaCmd = $1CB;
  WmiTagPeerSmartAntSetTrainAntennaCmd = $1CC;
  WmiTagPeerSmartAntSetNodeConfigOpsCmd = $1CD;
  WmiTagPdevSetAntSwitchTblCmd = $1CE;
  WmiTagPdevSetCtlTableCmd = $1CF;
  WmiTagPdevSetMimogainTableCmd = $1D0;
  WmiTagFwtestSetParamCmd = $1D1;
  WmiTagPeerAtfRequest = $1D2;
  WmiTagVdevAtfRequest = $1D3;
  WmiTagPdevGetAniCckConfigCmd = $1D4;
  WmiTagPdevGetAniOfdmConfigCmd = $1D5;
  WmiTagInstRssiStatsResp = $1D6;
  WmiTagMedUtilReportEvent = $1D7;
  WmiTagPeerStaPsStatechangeEvent = $1D8;
  WmiTagWdsAddrEvent = $1D9;
  WmiTagPeerRatecodeListEvent = $1DA;
  WmiTagPdevNfcalPowerAllChannelsEvent = $1DB;
  WmiTagPdevTpcEvent = $1DC;
  WmiTagAniOfdmEvent = $1DD;
  WmiTagAniCckEvent = $1DE;
  WmiTagPdevChannelHoppingEvent = $1DF;
  WmiTagPdevFipsEvent = $1E0;
  WmiTagAtfPeerInfo = $1E1;
  WmiTagPdevGetTpcCmd = $1E2;
  WmiTagVdevFilterNrpConfigCmd = $1E3;
  WmiTagQboostCfgCmd = $1E4;
  WmiTagPdevSmartAntGpioHandle = $1E5;
  WmiTagPeerSmartAntSetTxAntennaSeries = $1E6;
  WmiTagPeerSmartAntSetTrainAntennaParam = $1E7;
  WmiTagPdevSetAntCtrlChain = $1E8;
  WmiTagPeerCckOfdmRateInfo = $1E9;
  WmiTagPeerMcsRateInfo = $1EA;
  WmiTagPdevNfcalPowerAllChannelsNfdbr = $1EB;
  WmiTagPdevNfcalPowerAllChannelsNfdbm = $1EC;
  WmiTagPdevNfcalPowerAllChannelsFreqnum = $1ED;
  WmiTagMuReportTotalMu = $1EE;
  WmiTagVdevSetDscpTidMapCmd = $1EF;
  WmiTagRoamSetMbo = $1F0;
  WmiTagMibStatsEnableCmd = $1F1;
  WmiTagNanDiscIfaceCreatedEvent = $1F2;
  WmiTagNanDiscIfaceDeletedEvent = $1F3;
  WmiTagNanStartedClusterEvent = $1F4;
  WmiTagNanJoinedClusterEvent = $1F5;
  WmiTagNdiGetCapReq = $1F6;
  WmiTagNdpInitiatorReq = $1F7;
  WmiTagNdpResponderReq = $1F8;
  WmiTagNdpEndReq = $1F9;
  WmiTagNdiCapRspEvent = $1FA;
  WmiTagNdpInitiatorRspEvent = $1FB;
  WmiTagNdpResponderRspEvent = $1FC;
  WmiTagNdpEndRspEvent = $1FD;
  WmiTagNdpIndicationEvent = $1FE;
  WmiTagNdpConfirmEvent = $1FF;
  WmiTagNdpEndIndicationEvent = $200;
  WmiTagVdevSetQuietCmd = $201;
  WmiTagPdevSetPclCmd = $202;
  WmiTagPdevSetHwModeCmd = $203;
  WmiTagPdevSetMacConfigCmd = $204;
  WmiTagPdevSetAntennaModeCmd = $205;
  WmiTagPdevSetHwModeResponseEvent = $206;
  WmiTagPdevHwModeTransitionEvent = $207;
  WmiTagPdevSetHwModeResponseVdevMacEntry = $208;
  WmiTagPdevSetMacConfigResponseEvent = $209;
  WmiTagCoexConfigCmd = $20A;
  WmiTagConfigEnhancedMcastFilter = $20B;
  WmiTagChanAvoidRptAllowCmd = $20C;
  WmiTagSetPeriodicChannelStatsConfig = $20D;
  WmiTagVdevSetCustomAggrSizeCmd = $20E;
  WmiTagPdevWalPowerDebugCmd = $20F;
  WmiTagMacPhyCapabilities = $210;
  WmiTagHwModeCapabilities = $211;
  WmiTagSocMacPhyHwModeCaps = $212;
  WmiTagHalRegCapabilitiesExt = $213;
  WmiTagSocHalRegCapabilities = $214;
  WmiTagVdevWisaCmd = $215;
  WmiTagTxPowerLevelStatsEvt = $216;
  WmiTagScanAdaptiveDwellParametersTlv = $217;
  WmiTagScanAdaptiveDwellConfig = $218;
  WmiTagWowSetActionWakeUpCmd = $219;
  WmiTagNdpEndRspPerNdi = $21A;
  WmiTagPeerBwfRequest = $21B;
  WmiTagBwfPeerInfo = $21C;
  WmiTagDbglogTimeStampSyncCmd = $21D;
  WmiTagRmcSetLeaderCmd = $21E;
  WmiTagRmcManualLeaderEvent = $21F;
  WmiTagPerChainRssiStats = $220;
  WmiTagRssiStats = $221;
  WmiTagP2pLoStartCmd = $222;
  WmiTagP2pLoStopCmd = $223;
  WmiTagP2pLoStoppedEvent = $224;
  WmiTagReorderQueueSetupCmd = $225;
  WmiTagReorderQueueRemoveCmd = $226;
  WmiTagSetMultipleMcastFilterCmd = $227;
  WmiTagMgmtTxComplBundleEvent = $228;
  WmiTagReadDataFromFlashCmd = $229;
  WmiTagReadDataFromFlashEvent = $22A;
  WmiTagPdevSetReorderTimeoutValCmd = $22B;
  WmiTagPeerSetRxBlocksizeCmd = $22C;
  WmiTagPdevSetWakeupConfigCmdid = $22D;
  WmiTagTlvBufLenParam = $22E;
  WmiTagServiceAvailableEvent = $22F;
  WmiTagPeerAntdivInfoReqCmd = $230;
  WmiTagPeerAntdivInfoEvent = $231;
  WmiTagPeerAntdivInfo = $232;
  WmiTagPdevGetAntdivStatusCmd = $233;
  WmiTagPdevAntdivStatusEvent = $234;
  WmiTagMntFilterCmd = $235;
  WmiTagGetChipPowerStatsCmd = $236;
  WmiTagPdevChipPowerStatsEvent = $237;
  WmiTagCoexGetAntennaIsolationCmd = $238;
  WmiTagCoexReportIsolationEvent = $239;
  WmiTagChanCcaStats = $23A;
  WmiTagPeerSignalStats = $23B;
  WmiTagTxStats = $23C;
  WmiTagPeerAcTxStats = $23D;
  WmiTagRxStats = $23E;
  WmiTagPeerAcRxStats = $23F;
  WmiTagReportStatsEvent = $240;
  WmiTagChanCcaStatsThresh = $241;
  WmiTagPeerSignalStatsThresh = $242;
  WmiTagTxStatsThresh = $243;
  WmiTagRxStatsThresh = $244;
  WmiTagPdevSetStatsThresholdCmd = $245;
  WmiTagRequestWlanStatsCmd = $246;
  WmiTagRxAggrFailureEvent = $247;
  WmiTagRxAggrFailureInfo = $248;
  WmiTagVdevEncryptDecryptDataReqCmd = $249;
  WmiTagVdevEncryptDecryptDataRespEvent = $24A;
  WmiTagPdevBandToMac = $24B;
  WmiTagTbttOffsetInfo = $24C;
  WmiTagTbttOffsetExtEvent = $24D;
  WmiTagSarLimitsCmd = $24E;
  WmiTagSarLimitCmdRow = $24F;
  WmiTagPdevDfsPhyerrOffloadEnableCmd = $250;
  WmiTagPdevDfsPhyerrOffloadDisableCmd = $251;
  WmiTagVdevAdfsChCfgCmd = $252;
  WmiTagVdevAdfsOcacAbortCmd = $253;
  WmiTagPdevDfsRadarDetectionEvent = $254;
  WmiTagVdevAdfsOcacCompleteEvent = $255;
  WmiTagVdevDfsCacCompleteEvent = $256;
  WmiTagVendorOui = $257;
  WmiTagRequestRcpiCmd = $258;
  WmiTagUpdateRcpiEvent = $259;
  WmiTagRequestPeerStatsInfoCmd = $25A;
  WmiTagPeerStatsInfo = $25B;
  WmiTagPeerStatsInfoEvent = $25C;
  WmiTagPkgidEvent = $25D;
  WmiTagConnectedNloRssiParams = $25E;
  WmiTagSetCurrentCountryCmd = $25F;
  WmiTagRegulatoryRuleStruct = $260;
  WmiTagRegChanListCcEvent = $261;
  WmiTag11dScanStartCmd = $262;
  WmiTag11dScanStopCmd = $263;
  WmiTag11dNewCountryEvent = $264;
  WmiTagRequestRadioChanStatsCmd = $265;
  WmiTagRadioChanStats = $266;
  WmiTagRadioChanStatsEvent = $267;
  WmiTagRoamPerConfig = $268;
  WmiTagVdevAddMacAddrToRxFilterCmd = $269;
  WmiTagVdevAddMacAddrToRxFilterStatusEvent = $26A;
  WmiTagBpfSetVdevActiveModeCmd = $26B;
  WmiTagHwDataFilterCmd = $26C;
  WmiTagConnectedNloBssBandRssiPref = $26D;
  WmiTagPeerOperModeChangeEvent = $26E;
  WmiTagChipPowerSaveFailureDetected = $26F;
  WmiTagPdevMultipleVdevRestartRequestCmd = $270;
  WmiTagPdevCsaSwitchCountStatusEvent = $271;
  WmiTagPdevUpdatePktRoutingCmd = $272;
  WmiTagPdevCheckCalVersionCmd = $273;
  WmiTagPdevCheckCalVersionEvent = $274;
  WmiTagPdevSetDiversityGainCmd = $275;
  WmiTagMacPhyChainmaskCombo = $276;
  WmiTagMacPhyChainmaskCapability = $277;
  WmiTagVdevSetArpStatsCmd = $278;
  WmiTagVdevGetArpStatsCmd = $279;
  WmiTagVdevGetArpStatsEvent = $27A;
  WmiTagIfaceOffloadStats = $27B;
  WmiTagRequestStatsCmdSubStructParam = $27C;
  WmiTagRssiCtlExt = $27D;
  WmiTagSinglePhyerrExtRxHdr = $27E;
  WmiTagCoexBtActivityEvent = $27F;
  WmiTagVdevGetTxPowerCmd = $280;
  WmiTagVdevTxPowerEvent = $281;
  WmiTagOffchanDataTxComplEvent = $282;
  WmiTagOffchanDataTxSendCmd = $283;
  WmiTagTxSendParams = $284;
  WmiTagHeRateSet = $285;
  WmiTagCongestionStats = $286;
  WmiTagSetInitCountryCmd = $287;
  WmiTagScanDbsDutyCycle = $288;
  WmiTagScanDbsDutyCycleParamTlv = $289;
  WmiTagPdevDivGetRssiAntid = $28A;
  WmiTagThermThrotConfigRequest = $28B;
  WmiTagThermThrotLevelConfigInfo = $28C;
  WmiTagThermThrotStatsEvent = $28D;
  WmiTagThermThrotLevelStatsInfo = $28E;
  WmiTagPdevDivRssiAntidEvent = $28F;
  WmiTagOemDmaRingCapabilities = $290;
  WmiTagOemDmaRingCfgReq = $291;
  WmiTagOemDmaRingCfgRsp = $292;
  WmiTagOemIndirectData = $293;
  WmiTagOemDmaBufRelease = $294;
  WmiTagOemDmaBufReleaseEntry = $295;
  WmiTagPdevBssChanInfoRequest = $296;
  WmiTagPdevBssChanInfoEvent = $297;
  WmiTagRoamLcaDisallowConfig = $298;
  WmiTagVdevLimitOffchanCmd = $299;
  WmiTagRoamRssiRejectionOceConfig = $29A;
  WmiTagUnitTestEvent = $29B;
  WmiTagRoamFilsOffload = $29C;
  WmiTagPdevUpdatePmkCacheCmd = $29D;
  WmiTagPmkCache = $29E;
  WmiTagPdevUpdateFilsHlpPktCmd = $29F;
  WmiTagRoamFilsSynch = $2A0;
  WmiTagGtkOffloadExtended = $2A1;
  WmiTagRoamBgScanRoaming = $2A2;
  WmiTagOicPingOffloadParamsCmd = $2A3;
  WmiTagOicPingOffloadSetEnableCmd = $2A4;
  WmiTagOicPingHandoffEvent = $2A5;
  WmiTagDhcpLeaseRenewOffloadCmd = $2A6;
  WmiTagDhcpLeaseRenewEvent = $2A7;
  WmiTagBtmConfig = $2A8;
  WmiTagDebugMesgFwDataStall = $2A9;
  WmiTagWlmConfigCmd = $2AA;
  WmiTagPdevUpdateCtltableRequest = $2AB;
  WmiTagPdevUpdateCtltableEvent = $2AC;
  WmiTagRoamCndScoringParam = $2AD;
  WmiTagPdevConfigVendorOuiAction = $2AE;
  WmiTagVendorOuiExt = $2AF;
  WmiTagRoamSynchFrameEvent = $2B0;
  WmiTagFdSendFromHostCmd = $2B1;
  WmiTagEnableFilsCmd = $2B2;
  WmiTagHostSwfdaEvent = $2B3;
  WmiTagBcnOffloadCtrlCmd = $2B4;
  WmiTagPdevSetAcTxQueueOptimizedCmd = $2B5;
  WmiTagStatsPeriod = $2B6;
  WmiTagNdlScheduleUpdate = $2B7;
  WmiTagPeerTidMsduqQdepthThreshUpdateCmd = $2B8;
  WmiTagMsduqQdepthThreshUpdate = $2B9;
  WmiTagPdevSetRxFilterPromiscuousCmd = $2BA;
  WmiTagSar2ResultEvent = $2BB;
  WmiTagSarCapabilities = $2BC;
  WmiTagSapObssDetectionCfgCmd = $2BD;
  WmiTagSapObssDetectionInfoEvt = $2BE;
  WmiTagDmaRingCapabilities = $2BF;
  WmiTagDmaRingCfgReq = $2C0;
  WmiTagDmaRingCfgRsp = $2C1;
  WmiTagDmaBufRelease = $2C2;
  WmiTagDmaBufReleaseEntry = $2C3;
  WmiTagSarGetLimitsCmd = $2C4;
  WmiTagSarGetLimitsEvent = $2C5;
  WmiTagSarGetLimitsEventRow = $2C6;
  WmiTagOffload11kReport = $2C7;
  WmiTagInvokeNeighborReport = $2C8;
  WmiTagNeighborReportOffload = $2C9;
  WmiTagVdevSetConnectivityCheckStats = $2CA;
  WmiTagVdevGetConnectivityCheckStats = $2CB;
  WmiTagBpfSetVdevEnableCmd = $2CC;
  WmiTagBpfSetVdevWorkMemoryCmd = $2CD;
  WmiTagBpfGetVdevWorkMemoryCmd = $2CE;
  WmiTagBpfGetVdevWorkMemoryRespEvt = $2CF;
  WmiTagPdevGetNfcalPower = $2D0;
  WmiTagBssColorChangeEnable = $2D1;
  WmiTagObssColorCollisionDetConfig = $2D2;
  WmiTagObssColorCollisionEvt = $2D3;
  WmiTagRuntimeDpdRecalCmd = $2D4;
  WmiTagTwtEnableCmd = $2D5;
  WmiTagTwtDisableCmd = $2D6;
  WmiTagTwtAddDialogCmd = $2D7;
  WmiTagTwtDelDialogCmd = $2D8;
  WmiTagTwtPauseDialogCmd = $2D9;
  WmiTagTwtResumeDialogCmd = $2DA;
  WmiTagTwtEnableCompleteEvent = $2DB;
  WmiTagTwtDisableCompleteEvent = $2DC;
  WmiTagTwtAddDialogCompleteEvent = $2DD;
  WmiTagTwtDelDialogCompleteEvent = $2DE;
  WmiTagTwtPauseDialogCompleteEvent = $2DF;
  WmiTagTwtResumeDialogCompleteEvent = $2E0;
  WmiTagRequestRoamScanStatsCmd = $2E1;
  WmiTagRoamScanStatsEvent = $2E2;
  WmiTagPeerTidConfigurationsCmd = $2E3;
  WmiTagVdevSetCustomSwRetryThCmd = $2E4;
  WmiTagGetTpcPowerCmd = $2E5;
  WmiTagGetTpcPowerEvent = $2E6;
  WmiTagDmaBufReleaseSpectralMetaData = $2E7;
  WmiTagMotionDetConfigParamsCmd = $2E8;
  WmiTagMotionDetBaseLineConfigParamsCmd = $2E9;
  WmiTagMotionDetStartStopCmd = $2EA;
  WmiTagMotionDetBaseLineStartStopCmd = $2EB;
  WmiTagMotionDetEvent = $2EC;
  WmiTagMotionDetBaseLineEvent = $2ED;
  WmiTagNdpTransportIp = $2EE;
  WmiTagObssSpatialReuseSetCmd = $2EF;
  WmiTagEspEstimateEvent = $2F0;
  WmiTagNanHostConfig = $2F1;
  WmiTagSpectralBinScalingParams = $2F2;
  WmiTagPeerCfrCaptureCmd = $2F3;
  WmiTagPeerChanWidthSwitchCmd = $2F4;
  WmiTagChanWidthPeerList = $2F5;
  WmiTagObssSpatialReuseSetDefObssThreshCmd = $2F6;
  WmiTagPdevHeTbActionFrmCmd = $2F7;
  WmiTagPeerExtd2Stats = $2F8;
  WmiTagHpcsPulseStartCmd = $2F9;
  WmiTagPdevCtlFailsafeCheckEvent = $2FA;
  WmiTagVdevChainmaskConfigCmd = $2FB;
  WmiTagVdevBcnOffloadQuietConfigCmd = $2FC;
  WmiTagNanEventInfo = $2FD;
  WmiTagNdpChannelInfo = $2FE;
  WmiTagNdpCmd = $2FF;
  WmiTagNdpEvent = $300;
  WmiTagPdevPeerPktlogFilterCmd = $301;
  WmiTagPdevPeerPktlogFilterInfo = $302;
  WmiTagPeerCfrCaptureEvent = $317;
  WmiTagCfrCapturePhaseParam = $33B;
  WmiTagFilsDiscoveryTmplCmd = $344;
  WmiTagPdevSrgBssColorBitmapCmd = $37B;
  WmiTagPdevSrgPartialBssidBitmapCmd = $37C;
  WmiTagPdevSrgObssColorEnableBitmapCmd = $381;
  WmiTagPdevSrgObssBssidEnableBitmapCmd = $382;
  WmiTagPdevNonSrgObssColorEnableBitmapCmd = $383;
  WmiTagPdevNonSrgObssBssidEnableBitmapCmd = $384;
  WmiTagRegulatoryRuleExtStruct = $3A9;
  WmiTagRegChanListCcExtEvent = $3AA;
  WmiTagVdevSetTpcPowerCmd = $3B5;
  WmiTagVdevChPowerInfo = $3B6;
  WmiTagPdevSetBiosSarTableCmd = $3D8;
  WmiTagPdevSetBiosGeoTableCmd = $3D9;
  WmiTagMax = $3DA;
  WmiTlvServiceBeaconOffload = 0;
  WmiTlvServiceScanOffload = 1;
  WmiTlvServiceRoamScanOffload = 2;
  WmiTlvServiceBcnMissOffload = 3;
  WmiTlvServiceStaPwrsave = 4;
  WmiTlvServiceStaAdvancedPwrsave = 5;
  WmiTlvServiceApUapsd = 6;
  WmiTlvServiceApDfs = 7;
  WmiTlvService11ac = 8;
  WmiTlvServiceBlockack = 9;
  WmiTlvServicePhyerr = $A;
  WmiTlvServiceBcnFilter = $B;
  WmiTlvServiceRtt = $C;
  WmiTlvServiceWow = $D;
  WmiTlvServiceRatectrlCache = $E;
  WmiTlvServiceIramTids = $F;
  WmiTlvServiceArpnsOffload = $10;
  WmiTlvServiceNlo = $11;
  WmiTlvServiceGtkOffload = $12;
  WmiTlvServiceScanSch = $13;
  WmiTlvServiceCsaOffload = $14;
  WmiTlvServiceChatter = $15;
  WmiTlvServiceCoexFreqavoid = $16;
  WmiTlvServicePacketPowerSave = $17;
  WmiTlvServiceForceFwHang = $18;
  WmiTlvServiceGpio = $19;
  WmiTlvServiceStaDtimPsModulatedDtim = $1A;
  WmiStaUapsdBasicAutoTrig = $1B;
  WmiStaUapsdVarAutoTrig = $1C;
  WmiTlvServiceStaKeepAlive = $1D;
  WmiTlvServiceTxEncap = $1E;
  WmiTlvServiceApPsDetectOutOfSync = $1F;
  WmiTlvServiceEarlyRx = $20;
  WmiTlvServiceStaSmps = $21;
  WmiTlvServiceFwtest = $22;
  WmiTlvServiceStaWmmac = $23;
  WmiTlvServiceTdls = $24;
  WmiTlvServiceBurst = $25;
  WmiTlvServiceMccBcnIntervalChange = $26;
  WmiTlvServiceAdaptiveOcs = $27;
  WmiTlvServiceBaSsnSupport = $28;
  WmiTlvServiceFilterIpsecNatkeepalive = $29;
  WmiTlvServiceWlanHb = $2A;
  WmiTlvServiceLteAntShareSupport = $2B;
  WmiTlvServiceBatchScan = $2C;
  WmiTlvServiceQpower = $2D;
  WmiTlvServicePlmreq = $2E;
  WmiTlvServiceThermalMgmt = $2F;
  WmiTlvServiceRmc = $30;
  WmiTlvServiceMhfOffload = $31;
  WmiTlvServiceCoexSar = $32;
  WmiTlvServiceBcnTxrateOverride = $33;
  WmiTlvServiceNan = $34;
  WmiTlvServiceL1ssStat = $35;
  WmiTlvServiceEstimateLinkspeed = $36;
  WmiTlvServiceObssScan = $37;
  WmiTlvServiceTdlsOffchan = $38;
  WmiTlvServiceTdlsUapsdBufferSta = $39;
  WmiTlvServiceTdlsUapsdSleepSta = $3A;
  WmiTlvServiceIbssPwrsave = $3B;
  WmiTlvServiceLpass = $3C;
  WmiTlvServiceExtscan = $3D;
  WmiTlvServiceD0wow = $3E;
  WmiTlvServiceHsoffload = $3F;
  WmiTlvServiceRoamHoOffload = $40;
  WmiTlvServiceRxFullReorder = $41;
  WmiTlvServiceDhcpOffload = $42;
  WmiTlvServiceStaRxIpaOffloadSupport = $43;
  WmiTlvServiceMdnsOffload = $44;
  WmiTlvServiceSapAuthOffload = $45;
  WmiTlvServiceDualBandSimultaneousSupport = $46;
  WmiTlvServiceOcb = $47;
  WmiTlvServiceApArpnsOffload = $48;
  WmiTlvServicePerBandChainmaskSupport = $49;
  WmiTlvServicePacketFilterOffload = $4A;
  WmiTlvServiceMgmtTxHtt = $4B;
  WmiTlvServiceMgmtTxWmi = $4C;
  WmiTlvServiceExtMsg = $4D;
  WmiTlvServiceMawc = $4E;
  WmiTlvServicePeerAssocConf = $4F;
  WmiTlvServiceEgap = $50;
  WmiTlvServiceStaPmfOffload = $51;
  WmiTlvServiceUnifiedWowCapability = $52;
  WmiTlvServiceEnhancedProxySta = $53;
  WmiTlvServiceAtf = $54;
  WmiTlvServiceCoexGpio = $55;
  WmiTlvServiceAuxSpectralIntf = $56;
  WmiTlvServiceAuxChanLoadIntf = $57;
  WmiTlvServiceBssChannelInfo64 = $58;
  WmiTlvServiceEnterpriseMesh = $59;
  WmiTlvServiceRestrtChnlSupport = $5A;
  WmiTlvServiceBpfOffload = $5B;
  WmiTlvServiceSyncDeleteCmds = $5C;
  WmiTlvServiceSmartAntennaSwSupport = $5D;
  WmiTlvServiceSmartAntennaHwSupport = $5E;
  WmiTlvServiceRatectrlLimitMaxMinRates = $5F;
  WmiTlvServiceNanData = $60;
  WmiTlvServiceNanRtt = $61;
  WmiTlvService11ax = $62;
  WmiTlvServiceDeprecatedReplace = $63;
  WmiTlvServiceTdlsConnTrackerInHostMode = $64;
  WmiTlvServiceEnhancedMcastFilter = $65;
  WmiTlvServicePeriodicChanStatSupport = $66;
  WmiTlvServiceMesh11s = $67;
  WmiTlvServiceHalfRateQuarterRateSupport = $68;
  WmiTlvServiceVdevRxFilter = $69;
  WmiTlvServiceP2pListenOffloadSupport = $6A;
  WmiTlvServiceMarkFirstWakeupPacket = $6B;
  WmiTlvServiceMultipleMcastFilterSet = $6C;
  WmiTlvServiceHostManagedRxReorder = $6D;
  WmiTlvServiceFlashRdwrSupport = $6E;
  WmiTlvServiceWlanStatsReport = $6F;
  WmiTlvServiceTxMsduIdNewPartitionSupport = $70;
  WmiTlvServiceDfsPhyerrOffload = $71;
  WmiTlvServiceRcpiSupport = $72;
  WmiTlvServiceFwMemDumpSupport = $73;
  WmiTlvServicePeerStatsInfo = $74;
  WmiTlvServiceRegulatoryDb = $75;
  WmiTlvService11dOffload = $76;
  WmiTlvServiceHwDataFiltering = $77;
  WmiTlvServiceMultipleVdevRestart = $78;
  WmiTlvServicePktRouting = $79;
  WmiTlvServiceCheckCalVersion = $7A;
  WmiTlvServiceOffchanTxWmi = $7B;
  WmiTlvService8ssTxBfee = $7C;
  WmiTlvServiceExtendedNssSupport = $7D;
  WmiTlvServiceAckTimeout = $7E;
  WmiTlvServicePdevBssChannelInfo64 = $7F;
  WmiMaxService = $80;
  WmiTlvServiceChanLoadInfo = $80;
  WmiTlvServiceTxPpduInfoStatsSupport = $81;
  WmiTlvServiceVdevLimitOffchanSupport = $82;
  WmiTlvServiceFilsSupport = $83;
  WmiTlvServiceWlanOicPingOffload = $84;
  WmiTlvServiceWlanDhcpRenew = $85;
  WmiTlvServiceMawcSupport = $86;
  WmiTlvServiceVdevLatencyConfig = $87;
  WmiTlvServicePdevUpdateCtltableSupport = $88;
  WmiTlvServicePktlogSupportOverHtt = $89;
  WmiTlvServiceVdevMultiGroupKeySupport = $8A;
  WmiTlvServiceScanPhymodeSupport = $8B;
  WmiTlvServiceThermThrot = $8C;
  WmiTlvServiceBcnOffloadStartStopSupport = $8D;
  WmiTlvServiceWowWakeupByTimerPattern = $8E;
  WmiTlvServicePeerMapUnmapV2Support = $8F;
  WmiTlvServiceOffchanDataTidSupport = $90;
  WmiTlvServiceRxPromiscEnableSupport = $91;
  WmiTlvServiceSupportDirectDma = $92;
  WmiTlvServiceApObssDetectionOffload = $93;
  WmiTlvService11kNeighbourReportSupport = $94;
  WmiTlvServiceListenIntervalOffloadSupport = $95;
  WmiTlvServiceBssColorOffload = $96;
  WmiTlvServiceRuntimeDpdRecal = $97;
  WmiTlvServiceStaTwt = $98;
  WmiTlvServiceApTwt = $99;
  WmiTlvServiceGmacOffloadSupport = $9A;
  WmiTlvServiceSpoofMacSupport = $9B;
  WmiTlvServicePeerTidConfigsSupport = $9C;
  WmiTlvServiceVdevSwretryPerAcConfigSupport = $9D;
  WmiTlvServiceDualBeaconOnSingleMacSccSupport = $9E;
  WmiTlvServiceDualBeaconOnSingleMacMccSupport = $9F;
  WmiTlvServiceMotionDet = $A0;
  WmiTlvServiceInfraMbssid = $A1;
  WmiTlvServiceObssSpatialReuse = $A2;
  WmiTlvServiceVdevDifferentBeaconIntervalSupport = $A3;
  WmiTlvServiceNanDbsSupport = $A4;
  WmiTlvServiceNdiDbsSupport = $A5;
  WmiTlvServiceNanSapSupport = $A6;
  WmiTlvServiceNdiSapSupport = $A7;
  WmiTlvServiceCfrCaptureSupport = $A8;
  WmiTlvServiceCfrCaptureIndMsgType1 = $A9;
  WmiTlvServiceEspSupport = $AA;
  WmiTlvServicePeerChwidthChange = $AB;
  WmiTlvServiceWlanHpcsPulse = $AC;
  WmiTlvServicePerVdevChainmaskConfigSupport = $AD;
  WmiTlvServiceTxDataMgmtAckRssi = $AE;
  WmiTlvServiceNanDisableSupport = $AF;
  WmiTlvServiceHttH2tNoHtcHdrLenInMsgLen = $B0;
  WmiTlvServiceCoexSupportUnequalIsolation = $B1;
  WmiTlvServiceHwDb2dbmConversionSupport = $B2;
  WmiTlvServiceSupportExtendAddress = $B3;
  WmiTlvServiceBeaconReceptionStats = $B4;
  WmiTlvServiceFetchTxPn = $B5;
  WmiTlvServicePeerUnmapResponseSupport = $B6;
  WmiTlvServiceTxPerPeerAmpduSize = $B7;
  WmiTlvServiceBssColorSwitchCount = $B8;
  WmiTlvServiceHttPeerStatsSupport = $B9;
  WmiTlvServiceUlRu26Allowed = $BA;
  WmiTlvServiceGetMwsCoexState = $BB;
  WmiTlvServiceGetMwsDpwbState = $BC;
  WmiTlvServiceGetMwsTdmState = $BD;
  WmiTlvServiceGetMwsIdrxState = $BE;
  WmiTlvServiceGetMwsAntennaSharingState = $BF;
  WmiTlvServiceEnhancedTpcConfigEvent = $C0;
  WmiTlvServiceWlmStatsRequest = $C1;
  WmiTlvServiceExtPeerTidConfigsSupport = $C2;
  WmiTlvServiceWpa3FtSaeSupport = $C3;
  WmiTlvServiceWpa3FtSuiteBSupport = $C4;
  WmiTlvServiceVowEnable = $C5;
  WmiTlvServiceCfrCaptureIndEvtType1 = $C6;
  WmiTlvServiceBroadcastTwt = $C7;
  WmiTlvServiceRapDetectionSupport = $C8;
  WmiTlvServicePsTdcc = $C9;
  WmiTlvServiceThreeWayCoexConfigLegacy = $CA;
  WmiTlvServiceThreeWayCoexConfigOverride = $CB;
  WmiTlvServiceTxPwrPerPeer = $CC;
  WmiTlvServiceStaPlusStaSupport = $CD;
  WmiTlvServiceWpa3FtFils = $CE;
  WmiTlvServiceAdaptive11rRoam = $CF;
  WmiTlvServiceChanRfCharacterizationInfo = $D0;
  WmiTlvServiceFwIfaceCombinationSupport = $D1;
  WmiTlvServiceTxComplTsf64 = $D2;
  WmiTlvServiceDsmRoamFilter = $D3;
  WmiTlvServicePacketCaptureSupport = $D4;
  WmiTlvServicePerPeerHttStatsReset = $D5;
  WmiTlvServiceFreqinfoInMetadata = $DB;
  WmiTlvServiceExt2Msg = $DC;
  WmiTlvServicePeerPowerSaveDurationSupport = $F6;
  WmiTlvServiceSrgSrpSpatialReuseSupport = $F9;
  WmiTlvServiceMbssParamInVdevStartSupport = $FD;
  WmiTlvServicePassiveScanStartTimeEnhance = $107;
  WmiMaxExtService = $100;
  WmiTlvServiceScanConfigPerChannel = $109;
  WmiTlvServiceExtTpcRegSupport = $118;
  WmiTlvServiceRegCcExtEventSupport = $119;
  WmiTlvServiceBiosSarSupport = $146;
  WmiTlvServiceSupport11dForHostScan = $165;
  WmiMaxExt2Service = $180;
  WmiSmpsForcedModeNone = 0;
  WmiSmpsForcedModeDisabled = 1;
  WmiSmpsForcedModeStatic = 2;
  WmiSmpsForcedModeDynamic = 3;
  WmiPeerSmpsPsNone = 0;
  WmiPeerSmpsStatic = 1;
  WmiPeerSmpsDynamic = 2;
  WmiPeerChwidth20mhz = 0;
  WmiPeerChwidth40mhz = 1;
  WmiPeerChwidth80mhz = 2;
  WmiPeerChwidth160mhz = 3;
  WmiBeaconStaggeredMode = 0;
  WmiBeaconBurstMode = 1;
  WmiDirectBufSpectral = 0;
  WmiDirectBufCfr = 1;
  WmiDirectBufMax = 2;
  WmiNssRatio1by2Nss = 0;
  WmiNssRatio3by4Nss = 1;
  WmiNssRatio1Nss = 2;
  WmiNssRatio2Nss = 3;
  WmiDtimPolicyIgnore = 1;
  WmiDtimPolicyNormal = 2;
  WmiDtimPolicyStick = 3;
  WmiDtimPolicyAuto = 4;
  Mode11a = 0;
  Mode11g = 1;
  Mode11b = 2;
  Mode11gonly = 3;
  Mode11naHt20 = 4;
  Mode11ngHt20 = 5;
  Mode11naHt40 = 6;
  Mode11ngHt40 = 7;
  Mode11acVht20 = 8;
  Mode11acVht40 = 9;
  Mode11acVht80 = $A;
  Mode11acVht202g = $B;
  Mode11acVht402g = $C;
  Mode11acVht802g = $D;
  Mode11acVht8080 = $E;
  Mode11acVht160 = $F;
  Mode11axHe20 = $10;
  Mode11axHe40 = $11;
  Mode11axHe80 = $12;
  Mode11axHe8080 = $13;
  Mode11axHe160 = $14;
  Mode11axHe202g = $15;
  Mode11axHe402g = $16;
  Mode11axHe802g = $17;
  ModeUnknown = $18;
  ModeMax = $18;
  WmiPeerTypeDefault = 0;
  WmiPeerTypeBss = 1;
  WmiPeerTypeTdls = 2;
  WmiGpioPullNone = 0;
  WmiGpioPullUp = 1;
  WmiGpioPullDown = 2;
  WmiGpioInttypeDisable = 0;
  WmiGpioInttypeRisingEdge = 1;
  WmiGpioInttypeFallingEdge = 2;
  WmiGpioInttypeBothEdge = 3;
  WmiGpioInttypeLevelLow = 4;
  WmiGpioInttypeLevelHigh = 5;
  WmiBssSurveyReqTypeRead = 1;
  WmiBssSurveyReqTypeReadClear = 2;
  ScanDwellModeDefault = 0;
  ScanDwellModeConservative = 1;
  ScanDwellModeModerate = 2;
  ScanDwellModeAggressive = 3;
  ScanDwellModeStatic = 4;
  WmiScanPriorityVeryLow = 0;
  WmiScanPriorityLow = 1;
  WmiScanPriorityMedium = 2;
  WmiScanPriorityHigh = 3;
  WmiScanPriorityVeryHigh = 4;
  WmiScanPriorityCount = 5;
  WmiScanEventStarted = 1;
  WmiScanEventCompleted = 2;
  WmiScanEventBssChannel = 4;
  WmiScanEventForeignChan = 8;
  WmiScanEventDequeued = $10;
  WmiScanEventPreempted = $20;
  WmiScanEventStartFailed = $40;
  WmiScanEventRestarted = $80;
  WmiScanEventForeignChanExit = $100;
  WmiScanEventSuspended = $200;
  WmiScanEventResumed = $400;
  WmiScanEventMax = $8000;
  WmiScanReasonCompleted = 0;
  WmiScanReasonCancelled = 1;
  WmiScanReasonPreempted = 2;
  WmiScanReasonTimedout = 3;
  WmiScanReasonInternalFailure = 4;
  WmiScanReasonMax = 5;
  WmiScanDwellModeDefault = 0;
  WmiScanDwellModeConservative = 1;
  WmiScanDwellModeModerate = 2;
  WmiScanDwellModeAggressive = 3;
  WmiScanDwellModeStatic = 4;
  WlanScanCancelSingle = 1;
  WlanScanCancelVdevAll = 2;
  WlanScanCancelPdevAll = 3;
  WmiStaPsModeDisabled = 0;
  WmiStaPsModeEnabled = 1;
  WmiRequestPeerStat = 1;
  WmiRequestApStat = 2;
  WmiRequestPdevStat = 4;
  WmiRequestVdevStat = 8;
  WmiRequestBcnfltStat = $10;
  WmiRequestVdevRateStat = $20;
  WmiRequestInstStat = $40;
  WmiRequestMibStat = $80;
  WmiRequestRssiPerChainStat = $100;
  WmiRequestCongestionStat = $200;
  WmiRequestPeerExtdStat = $400;
  WmiRequestBcnStat = $800;
  WmiRequestBcnStatReset = $1000;
  WmiRequestPeerExtd2Stat = $2000;
  WmiPdevSuspend = 0;
  WmiPdevSuspendAndDisableIntr = 1;
  WmiCountryInfoTypeAlpha = 0;
  WmiCountryInfoTypeCountryCode = 1;
  WmiCountryInfoTypeRegdomain = 2;
  InvalidCc = 0;
  CcIsSet = 1;
  RegdmnIsSet = 2;
  AlphaIsSet = 3;
  Ath11kWmiPktlogEnableAuto = 0;
  Ath11kWmiPktlogEnableForce = 1;
  DfsTestCmdid = 0;
  DfsTestPdevId = 1;
  DfsTestRadarParam = 2;
  DfsMaxTestArgs = 3;
  WmiVdevStartRespEvent = 0;
  WmiVdevRestartRespEvent = 1;
  WmiVdevStartResponseStatusSuccess = 0;
  WmiVdevStartResponseInvalidVdevid = 1;
  WmiVdevStartResponseNotSupported = 2;
  WmiVdevStartResponseDfsViolation = 3;
  WmiVdevStartResponseInvalidRegdomain = 4;
  WmiRegChanListCcId = 0;
  WmiRegChanListCcExtId = 1;
  WmiRegSetCcStatusPass = 0;
  WmiRegCurrentAlpha2NotFound = 1;
  WmiRegInitAlpha2NotFound = 2;
  WmiRegSetCcChangeNotAllowed = 3;
  WmiRegSetCcStatusNoMemory = 4;
  WmiRegSetCcStatusFail = 5;
  RegSetCcStatusPass = 0;
  RegCurrentAlpha2NotFound = 1;
  RegInitAlpha2NotFound = 2;
  RegSetCcChangeNotAllowed = 3;
  RegSetCcStatusNoMemory = 4;
  RegSetCcStatusFail = 5;
  WmiPeerCfrCaptureBw20 = 0;
  WmiPeerCfrCaptureBw40 = 1;
  WmiPeerCfrCaptureBw80 = 2;
  WmiPeerCfrCaptureBwMax = 3;
  WmiCfrCaptureMethodNullFrame = 0;
  WmiCfrCaptureMethodNullFrameWithPhase = 1;
  WmiCfrCaptureMethodProbeResp = 2;
  WmiCfrCaptureMethodMax = 3;
  WmiFrameTxStatusOk = 0;
  WmiFrameTxStatusXretry = 1;
  WmiFrameTxStatusDrop = 2;
  WmiFrameTxStatusFiltered = 3;
  WmiRegIndoorAp = 0;
  WmiRegStandardPowerAp = 1;
  WmiRegVeryLowPowerAp = 2;
  WmiRegCurrentMaxApType = 3;
  WmiRegMaxApType = 7;
  WmiRegDefaultClient = 0;
  WmiRegSubordinateClient = 1;
  WmiRegMaxClientType = 2;
  Empty6ghz = 0;
  Fcc1ClientLpiRegular6ghz = 1;
  Fcc1ClientSp6ghz = 2;
  Fcc1ApLpi6ghz = 3;
  Fcc1ClientLpiSubordinate = 3;
  Fcc1ApSp6ghz = 4;
  Etsi1Lpi6ghz = $10;
  Etsi1Vlp6ghz = $11;
  Etsi2Lpi6ghz = $12;
  Etsi2Vlp6ghz = $13;
  Apl1Lpi6ghz = $20;
  Apl1Vlp6ghz = $21;
  Fcc16ghz = 1;
  Etsi16ghz = 2;
  Etsi26ghz = 3;
  Apl16ghz = 4;
  Fcc16ghzCl = 5;
  WmiRoamReasonBetterAp = 1;
  WmiRoamReasonBeaconMiss = 2;
  WmiRoamReasonLowRssi = 3;
  WmiRoamReasonSuitableApFound = 4;
  WmiRoamReasonHoFailed = 5;
  WmiRoamReasonMax = 6;
  WmiVdevTypeUnspec = 0;
  WmiVdevTypeAp = 1;
  WmiVdevTypeSta = 2;
  WmiVdevTypeIbss = 3;
  WmiVdevTypeMonitor = 4;
  WmiVdevSubtypeNone = 0;
  WmiVdevSubtypeP2pDevice = 1;
  WmiVdevSubtypeP2pClient = 2;
  WmiVdevSubtypeP2pGo = 3;
  WmiVdevSubtypeProxySta = 4;
  WmiVdevSubtypeMeshNon11s = 5;
  WmiVdevSubtypeMesh11s = 6;
  WmiStaPsParamRxWakePolicy = 0;
  WmiStaPsParamTxWakeThreshold = 1;
  WmiStaPsParamPspollCount = 2;
  WmiStaPsParamInactivityTime = 3;
  WmiStaPsParamUapsd = 4;
  WmiStaPsUapsdAc0DeliveryEn = 1;
  WmiStaPsUapsdAc0TriggerEn = 2;
  WmiStaPsUapsdAc1DeliveryEn = 4;
  WmiStaPsUapsdAc1TriggerEn = 8;
  WmiStaPsUapsdAc2DeliveryEn = $10;
  WmiStaPsUapsdAc2TriggerEn = $20;
  WmiStaPsUapsdAc3DeliveryEn = $40;
  WmiStaPsUapsdAc3TriggerEn = $80;
  WmiStaPsTxWakeThresholdNever = 0;
  WmiStaPsTxWakeThresholdAlways = 1;
  WmiStaPsPspollCountNoMax = 0;
  WmiApPsUapsdAc0DeliveryEn = 1;
  WmiApPsUapsdAc0TriggerEn = 2;
  WmiApPsUapsdAc1DeliveryEn = 4;
  WmiApPsUapsdAc1TriggerEn = 8;
  WmiApPsUapsdAc2DeliveryEn = $10;
  WmiApPsUapsdAc2TriggerEn = $20;
  WmiApPsUapsdAc3DeliveryEn = $40;
  WmiApPsUapsdAc3TriggerEn = $80;
  WmiApPsPeerParamMaxSpUnlimited = 0;
  WmiApPsPeerParamMaxSp2 = 1;
  WmiApPsPeerParamMaxSp4 = 2;
  WmiApPsPeerParamMaxSp6 = 3;
  MaxWmiApPsPeerParamMaxSp = 4;
  WmiApPsPeerParamUapsd = 0;
  WmiApPsPeerParamMaxSp = 1;
  WmiApPsPeerParamAgeoutTime = 2;
  WmiApPsPeerParamSifsRespFrmtype = 3;
  WmiApPsPeerParamSifsRespUapsd = 4;
  WmiApPsPeerParamWnmSleep = 5;
  WmiRatePreambleOfdm = 0;
  WmiRatePreambleCck = 1;
  WmiRatePreambleHt = 2;
  WmiRatePreambleVht = 3;
  WmiRatePreambleHe = 4;
  WmiRtsCtsDisabled = 0;
  WmiUseRtsCts = 1;
  WmiUseCts2self = 2;
  WmiRtsctsForNoRateseries = 0;
  WmiRtsctsForSecondRateseries = 1;
  WmiRtsctsAcrossSwRetries = 2;
  WmiRtsctsErp = 3;
  WmiRtsctsForAllRateseries = 4;
  WmiStaPsRxWakePolicyWake = 0;
  WmiStaPsRxWakePolicyPollUapsd = 1;
  Ath11kHwTxrxRaw = 0;
  Ath11kHwTxrxNativeWifi = 1;
  Ath11kHwTxrxEthernet = 2;
  WmiHostTwtCommandRequestTwt = 0;
  WmiHostTwtCommandSuggestTwt = 1;
  WmiHostTwtCommandDemandTwt = 2;
  WmiHostTwtCommandTwtGrouping = 3;
  WmiHostTwtCommandAcceptTwt = 4;
  WmiHostTwtCommandAlternateTwt = 5;
  WmiHostTwtCommandDictateTwt = 6;
  WmiHostTwtCommandRejectTwt = 7;
  WmiAddTwtStatusOk = 0;
  WmiAddTwtStatusTwtNotEnabled = 1;
  WmiAddTwtStatusUsedDialogId = 2;
  WmiAddTwtStatusInvalidParam = 3;
  WmiAddTwtStatusNotReady = 4;
  WmiAddTwtStatusNoResource = 5;
  WmiAddTwtStatusNoAck = 6;
  WmiAddTwtStatusNoResponse = 7;
  WmiAddTwtStatusDenied = 8;
  WmiAddTwtStatusUnknownError = 9;
  WmiBssColorCollisionDisable = 0;
  WmiBssColorCollisionDetection = 1;
  WmiBssColorFreeSlotTimerExpiry = 2;
  WmiBssColorFreeSlotAvailable = 3;
  WmiFilsDiscoveryCmd = 0;
  WmiUnsolBcastProbeResp = 1;
  WmiDebugLogParamLogLevel = 1;
  WmiDebugLogParamVdevEnable = 2;
  WmiDebugLogParamVdevDisable = 3;
  WmiDebugLogParamVdevEnableBitmap = 4;
  WmiDebugLogParamModEnableBitmap = 5;
  WmiDebugLogParamWowModEnableBitmap = 6;
  WmiPeerPsStateOff = 0;
  WmiPeerPsStateOn = 1;
  WmiPeerPsStateDisabled = 2;
  WmiPeerPsValid = 1;
  WmiPeerPsStateTimestamp = 2;
  WmiHwDataFilterDropNonArpBc = 1;
  WmiHwDataFilterDropNonIcmpv6Mc = 2;
  WowBmissEvent = 0;
  WowBetterApEvent = 1;
  WowDeauthRecvdEvent = 2;
  WowMagicPktRecvdEvent = 3;
  WowGtkErrEvent = 4;
  WowFourwayHshakeEvent = 5;
  WowEapolRecvdEvent = 6;
  WowNloDetectedEvent = 7;
  WowDisassocRecvdEvent = 8;
  WowPatternMatchEvent = 9;
  WowCsaIeEvent = $A;
  WowProbeReqWpsIeEvent = $B;
  WowAuthReqEvent = $C;
  WowAssocReqEvent = $D;
  WowHttEvent = $E;
  WowRaMatchEvent = $F;
  WowHostAutoShutdownEvent = $10;
  WowIoacMagicEvent = $11;
  WowIoacShortEvent = $12;
  WowIoacExtendEvent = $13;
  WowIoacTimerEvent = $14;
  WowDfsPhyerrRadarEvent = $15;
  WowBeaconEvent = $16;
  WowClientKickoutEvent = $17;
  WowEventMax = $18;
  WowIfacePauseEnabled = 0;
  WowIfacePauseDisabled = 1;
  WowReasonUnspecified = -1;
  WowReasonNlod = 0;
  WowReasonApAssocLost = 1;
  WowReasonLowRssi = 2;
  WowReasonDeauthRecvd = 3;
  WowReasonDisassocRecvd = 4;
  WowReasonGtkHsErr = 5;
  WowReasonEapReq = 6;
  WowReasonFourwayHsRecv = 7;
  WowReasonTimerIntrRecv = 8;
  WowReasonPatternMatchFound = 9;
  WowReasonRecvMagicPattern = $A;
  WowReasonP2pDisc = $B;
  WowReasonWlanHb = $C;
  WowReasonCsaEvent = $D;
  WowReasonProbeReqWpsIeRecv = $E;
  WowReasonAuthReqRecv = $F;
  WowReasonAssocReqRecv = $10;
  WowReasonHttEvent = $11;
  WowReasonRaMatch = $12;
  WowReasonHostAutoShutdown = $13;
  WowReasonIoacMagicEvent = $14;
  WowReasonIoacShortEvent = $15;
  WowReasonIoacExtendEvent = $16;
  WowReasonIoacTimerEvent = $17;
  WowReasonRoamHo = $18;
  WowReasonDfsPhyerrRadadrEvent = $19;
  WowReasonBeaconRecv = $1A;
  WowReasonClientKickoutEvent = $1B;
  WowReasonPageFault = $3A;
  WowReasonDebugTest = $FF;
  WowPatternMin = 0;
  WowBitmapPattern = 0;
  WowIpv4SyncPattern = 1;
  WowIpv6SyncPattern = 2;
  WowWildCardPattern = 3;
  WowTimerPattern = 4;
  WowMagicPattern = 5;
  WowIpv6RaPattern = 6;
  WowIoacPktPattern = 7;
  WowIoacTmrPattern = 8;
  WowPatternMax = 9;
  BcastUnknown = 0;
  BcastNormal = 1;
  BcastHidden = 2;
  WmiStaKeepaliveMethodNullFrame = 1;
  WmiStaKeepaliveMethodUnsolicitedArpResponse = 2;
  WmiStaKeepaliveMethodEthernetLoopback = 3;
  WmiStaKeepaliveMethodGratuitousArpRequest = 4;
  WmiStaKeepaliveMethodMgmtVendorAction = 5;
  WmiWmmParamTypeLegacy = 0;
  WmiWmmParamType11axMuEdca = 1;
  Ath11kWmiTlvPolicyCount = 939;

type
  { struct wmi_cmd_hdr (wmi.h), 4 bytes. }
  TWmiCmdHdr = packed record
    CmdId: LongWord;
  end;
  PWmiCmdHdr = ^TWmiCmdHdr;

  { struct wmi_tlv (wmi.h), 4 bytes. }
  TWmiTlv = packed record
    Header: LongWord;
  end;
  PWmiTlv = ^TWmiTlv;

  { struct wmi_host_pdev_band_to_mac (wmi.h), 12 bytes. }
  TWmiHostPdevBandToMac = packed record
    PdevId: LongWord;
    StartFreq: LongWord;
    EndFreq: LongWord;
  end;
  PWmiHostPdevBandToMac = ^TWmiHostPdevBandToMac;

  { struct ath11k_ppe_threshold (wmi.h), 40 bytes. }
  TAth11kPpeThreshold = packed record
    NumssM1: LongWord;
    RuBitMask: LongWord;
    Ppet16Ppet8Ru3Ru0: array[0..7] of LongWord;
  end;
  PAth11kPpeThreshold = ^TAth11kPpeThreshold;

  { struct ath11k_service_ext_param (wmi.h), 68 bytes. }
  TAth11kServiceExtParam = packed record
    DefaultConcScanConfigBits: LongWord;
    DefaultFwConfigBits: LongWord;
    Ppet: TAth11kPpeThreshold;
    HeCapInfo: LongWord;
    MpduDensity: LongWord;
    MaxBssidRxFilters: LongWord;
    NumHwModes: LongWord;
    NumPhy: LongWord;
  end;
  PAth11kServiceExtParam = ^TAth11kServiceExtParam;

  { struct ath11k_hw_mode_caps (wmi.h), 12 bytes. }
  TAth11kHwModeCaps = packed record
    HwModeId: LongWord;
    PhyIdMap: LongWord;
    HwModeConfigType: LongWord;
  end;
  PAth11kHwModeCaps = ^TAth11kHwModeCaps;

  { struct ath11k_hal_reg_capabilities_ext (wmi.h), 40 bytes. }
  TAth11kHalRegCapabilitiesExt = packed record
    PhyId: LongWord;
    EepromRegDomain: LongWord;
    EepromRegDomainExt: LongWord;
    Regcap1: LongWord;
    Regcap2: LongWord;
    WirelessModes: LongWord;
    Low2ghzChan: LongWord;
    High2ghzChan: LongWord;
    Low5ghzChan: LongWord;
    High5ghzChan: LongWord;
  end;
  PAth11kHalRegCapabilitiesExt = ^TAth11kHalRegCapabilitiesExt;

  { struct wlan_host_mem_chunk (wmi.h), 16 bytes. }
  TWlanHostMemChunk = packed record
    TlvHeader: LongWord;
    ReqId: LongWord;
    Ptr: LongWord;
    Size: LongWord;
  end;
  PWlanHostMemChunk = ^TWlanHostMemChunk;

  { struct wmi_pdev_band_to_mac (wmi.h), 16 bytes. }
  TWmiPdevBandToMac = packed record
    TlvHeader: LongWord;
    PdevId: LongWord;
    StartFreq: LongWord;
    EndFreq: LongWord;
  end;
  PWmiPdevBandToMac = ^TWmiPdevBandToMac;

  { struct wmi_pdev_set_hw_mode_cmd_param (wmi.h), 16 bytes. }
  TWmiPdevSetHwModeCmdParam = packed record
    TlvHeader: LongWord;
    PdevId: LongWord;
    HwModeIndex: LongWord;
    NumBandToMac: LongWord;
  end;
  PWmiPdevSetHwModeCmdParam = ^TWmiPdevSetHwModeCmdParam;

  { struct wmi_ppe_threshold (wmi.h), 40 bytes. }
  TWmiPpeThreshold = packed record
    NumssM1: LongWord;
    RuCount: LongWord;
    Ppet16Ppet8Ru3Ru0: array[0..7] of LongWord;
  end;
  PWmiPpeThreshold = ^TWmiPpeThreshold;

  { struct wmi_abi_version (wmi.h), 24 bytes. }
  TWmiAbiVersion = packed record
    AbiVersion0: LongWord;
    AbiVersion1: LongWord;
    AbiVersionNs0: LongWord;
    AbiVersionNs1: LongWord;
    AbiVersionNs2: LongWord;
    AbiVersionNs3: LongWord;
  end;
  PWmiAbiVersion = ^TWmiAbiVersion;

  { struct wmi_init_cmd (wmi.h), 32 bytes. }
  TWmiInitCmd = packed record
    TlvHeader: LongWord;
    HostAbiVers: TWmiAbiVersion;
    NumHostMemChunks: LongWord;
  end;
  PWmiInitCmd = ^TWmiInitCmd;

  { struct wmi_resource_config (wmi.h), 292 bytes. }
  TWmiResourceConfig = packed record
    TlvHeader: LongWord;
    NumVdevs: LongWord;
    NumPeers: LongWord;
    NumOffloadPeers: LongWord;
    NumOffloadReorderBuffs: LongWord;
    NumPeerKeys: LongWord;
    NumTids: LongWord;
    AstSkidLimit: LongWord;
    TxChainMask: LongWord;
    RxChainMask: LongWord;
    RxTimeoutPri: array[0..3] of LongWord;
    RxDecapMode: LongWord;
    ScanMaxPendingReq: LongWord;
    BmissOffloadMaxVdev: LongWord;
    RoamOffloadMaxVdev: LongWord;
    RoamOffloadMaxApProfiles: LongWord;
    NumMcastGroups: LongWord;
    NumMcastTableElems: LongWord;
    Mcast2ucastMode: LongWord;
    TxDbgLogSize: LongWord;
    NumWdsEntries: LongWord;
    DmaBurstSize: LongWord;
    MacAggrDelim: LongWord;
    RxSkipDefragTimeoutDupDetectionCheck: LongWord;
    VowConfig: LongWord;
    GtkOffloadMaxVdev: LongWord;
    NumMsduDesc: LongWord;
    MaxFragEntries: LongWord;
    NumTdlsVdevs: LongWord;
    NumTdlsConnTableEntries: LongWord;
    BeaconTxOffloadMaxVdev: LongWord;
    NumMulticastFilterEntries: LongWord;
    NumWowFilters: LongWord;
    NumKeepAlivePattern: LongWord;
    KeepAlivePatternSize: LongWord;
    MaxTdlsConcurrentSleepSta: LongWord;
    MaxTdlsConcurrentBufferSta: LongWord;
    WmiSendSeparate: LongWord;
    NumOcbVdevs: LongWord;
    NumOcbChannels: LongWord;
    NumOcbSchedules: LongWord;
    Flag1: LongWord;
    SmartAntCap: LongWord;
    BkMinfree: LongWord;
    BeMinfree: LongWord;
    ViMinfree: LongWord;
    VoMinfree: LongWord;
    AllocFragDescForDataPkt: LongWord;
    NumNsExtTuplesCfg: LongWord;
    BpfInstructionSize: LongWord;
    MaxBssidRxFilters: LongWord;
    UsePdevId: LongWord;
    MaxNumDbsScanDutyCycle: LongWord;
    MaxNumGroupKeys: LongWord;
    PeerMapUnmapV2Support: LongWord;
    SchedParams: LongWord;
    TwtApPdevCount: LongWord;
    TwtApStaCount: LongWord;
    MaxNloSsids: LongWord;
    NumPktFilters: LongWord;
    NumMaxStaVdevs: LongWord;
    MaxBssidIndicator: LongWord;
    UlRespConfig: LongWord;
    MsduFlowOverrideConfig0: LongWord;
    MsduFlowOverrideConfig1: LongWord;
    Flags2: LongWord;
    HostServiceFlags: LongWord;
    MaxRnrNeighbours: LongWord;
    EmaMaxVapCnt: LongWord;
    EmaMaxProfilePeriod: LongWord;
  end;
  PWmiResourceConfig = ^TWmiResourceConfig;

  { struct wmi_service_ready_event (wmi.h), 128 bytes. }
  TWmiServiceReadyEvent = packed record
    FwBuildVers: LongWord;
    FwAbiVers: TWmiAbiVersion;
    PhyCapability: LongWord;
    MaxFragEntry: LongWord;
    NumRfChains: LongWord;
    HtCapInfo: LongWord;
    VhtCapInfo: LongWord;
    VhtSuppMcs: LongWord;
    HwMinTxPower: LongWord;
    HwMaxTxPower: LongWord;
    SysCapInfo: LongWord;
    MinPktSizeEnable: LongWord;
    MaxBcnIeSize: LongWord;
    NumMemReqs: LongWord;
    MaxNumScanChannels: LongWord;
    HwBdId: LongWord;
    HwBdInfo: array[0..4] of LongWord;
    MaxSupportedMacs: LongWord;
    WmiFwSubFeatCaps: LongWord;
    NumDbsHwModes: LongWord;
    TxrxChainmask: LongWord;
    DefaultDbsHwModeIndex: LongWord;
    NumMsduDesc: LongWord;
  end;
  PWmiServiceReadyEvent = ^TWmiServiceReadyEvent;

  { struct wmi_service_ready_ext_event (wmi.h), 76 bytes. }
  TWmiServiceReadyExtEvent = packed record
    DefaultConcScanConfigBits: LongWord;
    DefaultFwConfigBits: LongWord;
    Ppet: TWmiPpeThreshold;
    HeCapInfo: LongWord;
    MpduDensity: LongWord;
    MaxBssidRxFilters: LongWord;
    FwBuildVersExt: LongWord;
    MaxNloSsids: LongWord;
    MaxBssidIndicator: LongWord;
    HeCapInfoExt: LongWord;
  end;
  PWmiServiceReadyExtEvent = ^TWmiServiceReadyExtEvent;

  { struct wmi_soc_mac_phy_hw_mode_caps (wmi.h), 8 bytes. }
  TWmiSocMacPhyHwModeCaps = packed record
    NumHwModes: LongWord;
    NumChainmaskTables: LongWord;
  end;
  PWmiSocMacPhyHwModeCaps = ^TWmiSocMacPhyHwModeCaps;

  { struct wmi_hw_mode_capabilities (wmi.h), 16 bytes. }
  TWmiHwModeCapabilities = packed record
    TlvHeader: LongWord;
    HwModeId: LongWord;
    PhyIdMap: LongWord;
    HwModeConfigType: LongWord;
  end;
  PWmiHwModeCapabilities = ^TWmiHwModeCapabilities;

  { struct wmi_mac_phy_capabilities (wmi.h), 236 bytes. }
  TWmiMacPhyCapabilities = packed record
    HwModeId: LongWord;
    PdevId: LongWord;
    PhyId: LongWord;
    SupportedFlags: LongWord;
    SupportedBands: LongWord;
    AmpduDensity: LongWord;
    MaxBwSupported2g: LongWord;
    HtCapInfo2g: LongWord;
    VhtCapInfo2g: LongWord;
    VhtSuppMcs2g: LongWord;
    HeCapInfo2g: LongWord;
    HeSuppMcs2g: LongWord;
    TxChainMask2g: LongWord;
    RxChainMask2g: LongWord;
    MaxBwSupported5g: LongWord;
    HtCapInfo5g: LongWord;
    VhtCapInfo5g: LongWord;
    VhtSuppMcs5g: LongWord;
    HeCapInfo5g: LongWord;
    HeSuppMcs5g: LongWord;
    TxChainMask5g: LongWord;
    RxChainMask5g: LongWord;
    HeCapPhyInfo2g: array[0..2] of LongWord;
    HeCapPhyInfo5g: array[0..2] of LongWord;
    HePpet2g: TWmiPpeThreshold;
    HePpet5g: TWmiPpeThreshold;
    ChainmaskTableId: LongWord;
    LmacId: LongWord;
    HeCapInfo2gExt: LongWord;
    HeCapInfo5gExt: LongWord;
    HeCapInfoInternal: LongWord;
    WirelessModes: LongWord;
    Low2ghzChanFreq: LongWord;
    High2ghzChanFreq: LongWord;
    Low5ghzChanFreq: LongWord;
    High5ghzChanFreq: LongWord;
    NssRatio: LongWord;
  end;
  PWmiMacPhyCapabilities = ^TWmiMacPhyCapabilities;

  { struct wmi_hal_reg_capabilities_ext (wmi.h), 44 bytes. }
  TWmiHalRegCapabilitiesExt = packed record
    TlvHeader: LongWord;
    PhyId: LongWord;
    EepromRegDomain: LongWord;
    EepromRegDomainExt: LongWord;
    Regcap1: LongWord;
    Regcap2: LongWord;
    WirelessModes: LongWord;
    Low2ghzChan: LongWord;
    High2ghzChan: LongWord;
    Low5ghzChan: LongWord;
    High5ghzChan: LongWord;
  end;
  PWmiHalRegCapabilitiesExt = ^TWmiHalRegCapabilitiesExt;

  { struct wmi_soc_hal_reg_capabilities (wmi.h), 4 bytes. }
  TWmiSocHalRegCapabilities = packed record
    NumPhy: LongWord;
  end;
  PWmiSocHalRegCapabilities = ^TWmiSocHalRegCapabilities;

  { struct wmi_mac_addr (wmi.h), 8 bytes. }
  TWmiMacAddr = packed record
    Addr: array[0..5] of Byte;
    Reserved6: array[0..1] of Byte;
  end;
  PWmiMacAddr = ^TWmiMacAddr;

  { struct wmi_dma_ring_capabilities (wmi.h), 24 bytes. }
  TWmiDmaRingCapabilities = packed record
    TlvHeader: LongWord;
    PdevId: LongWord;
    ModuleId: LongWord;
    MinElem: LongWord;
    MinBufSz: LongWord;
    MinBufAlign: LongWord;
  end;
  PWmiDmaRingCapabilities = ^TWmiDmaRingCapabilities;

  { struct wmi_ready_event_min (wmi.h), 52 bytes. }
  TWmiReadyEventMin = packed record
    FwAbiVers: TWmiAbiVersion;
    MacAddr: TWmiMacAddr;
    Status: LongWord;
    NumDscpTable: LongWord;
    NumExtraMacAddr: LongWord;
    NumTotalPeers: LongWord;
    NumExtraPeers: LongWord;
  end;
  PWmiReadyEventMin = ^TWmiReadyEventMin;

  { struct wmi_ready_event (wmi.h), 60 bytes. }
  TWmiReadyEvent = packed record
    ReadyEventMin: TWmiReadyEventMin;
    MaxAstIndex: LongWord;
    PktlogDefsChecksum: LongWord;
  end;
  PWmiReadyEvent = ^TWmiReadyEvent;

  { struct wmi_service_available_event (wmi.h), 20 bytes. }
  TWmiServiceAvailableEvent = packed record
    WmiServiceSegmentOffset: LongWord;
    WmiServiceSegmentBitmap: array[0..3] of LongWord;
  end;
  PWmiServiceAvailableEvent = ^TWmiServiceAvailableEvent;

  { struct vdev_create_params (wmi.h), 36 bytes. }
  TVdevCreateParams = packed record
    IfId: Byte;
    Reserved1: array[0..2] of Byte;
    Kind: LongWord;
    Subtype: LongWord;
    Chains: array[0..11] of Byte;
    PdevId: LongWord;
    MbssidFlags: LongWord;
    MbssidTxVdevId: LongWord;
  end;
  PVdevCreateParams = ^TVdevCreateParams;

  { struct wmi_vdev_create_cmd (wmi.h), 40 bytes. }
  TWmiVdevCreateCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
    VdevType: LongWord;
    VdevSubtype: LongWord;
    VdevMacaddr: TWmiMacAddr;
    NumCfgTxrxStreams: LongWord;
    PdevId: LongWord;
    MbssidFlags: LongWord;
    MbssidTxVdevId: LongWord;
  end;
  PWmiVdevCreateCmd = ^TWmiVdevCreateCmd;

  { struct wmi_vdev_txrx_streams (wmi.h), 16 bytes. }
  TWmiVdevTxrxStreams = packed record
    TlvHeader: LongWord;
    Band: LongWord;
    SupportedTxStreams: LongWord;
    SupportedRxStreams: LongWord;
  end;
  PWmiVdevTxrxStreams = ^TWmiVdevTxrxStreams;

  { struct wmi_vdev_delete_cmd (wmi.h), 8 bytes. }
  TWmiVdevDeleteCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
  end;
  PWmiVdevDeleteCmd = ^TWmiVdevDeleteCmd;

  { struct wmi_vdev_up_cmd (wmi.h), 36 bytes. }
  TWmiVdevUpCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
    VdevAssocId: LongWord;
    VdevBssid: TWmiMacAddr;
    TxVdevBssid: TWmiMacAddr;
    NontxProfileIdx: LongWord;
    NontxProfileCnt: LongWord;
  end;
  PWmiVdevUpCmd = ^TWmiVdevUpCmd;

  { struct wmi_vdev_stop_cmd (wmi.h), 8 bytes. }
  TWmiVdevStopCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
  end;
  PWmiVdevStopCmd = ^TWmiVdevStopCmd;

  { struct wmi_vdev_down_cmd (wmi.h), 8 bytes. }
  TWmiVdevDownCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
  end;
  PWmiVdevDownCmd = ^TWmiVdevDownCmd;

  { struct wmi_ssid (wmi.h), 36 bytes. }
  TWmiSsid = packed record
    SsidLen: LongWord;
    Ssid: array[0..7] of LongWord;
  end;
  PWmiSsid = ^TWmiSsid;

  { struct wmi_vdev_start_request_cmd (wmi.h), 108 bytes. }
  TWmiVdevStartRequestCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
    RequestorId: LongWord;
    BeaconInterval: LongWord;
    DtimPeriod: LongWord;
    Flags: LongWord;
    Ssid: TWmiSsid;
    BcnTxRate: LongWord;
    BcnTxpower: LongWord;
    NumNoaDescriptors: LongWord;
    DisableHwAck: LongWord;
    PreferredTxStreams: LongWord;
    PreferredRxStreams: LongWord;
    HeOps: LongWord;
    CacDurationMs: LongWord;
    Regdomain: LongWord;
    MinDataRate: LongWord;
    MbssidFlags: LongWord;
    MbssidTxVdevId: LongWord;
  end;
  PWmiVdevStartRequestCmd = ^TWmiVdevStartRequestCmd;

  { struct mac_ssid (wmi.h), 33 bytes. }
  TMacSsid = packed record
    Length: Byte;
    MacSsid: array[0..31] of Byte;
  end;
  PMacSsid = ^TMacSsid;

  { struct wmi_p2p_noa_descriptor (wmi.h), 16 bytes. }
  TWmiP2pNoaDescriptor = packed record
    TypeCount: LongWord;
    Duration: LongWord;
    Interval: LongWord;
    StartTime: LongWord;
  end;
  PWmiP2pNoaDescriptor = ^TWmiP2pNoaDescriptor;

  { struct channel_param (wmi.h), 25 bytes. }
  TChannelParam = packed record
    ChanId: Byte;
    Pwr: Byte;
    Mhz: LongWord;
    Reserved6: array[0..1] of Byte;
    PhyMode: LongWord;
    Cfreq1: LongWord;
    Cfreq2: LongWord;
    Maxpower: Char;
    Minpower: Char;
    Maxregpower: Char;
    Antennamax: Byte;
    RegClassId: Byte;
  end;
  PChannelParam = ^TChannelParam;

  { struct wmi_channel_arg (wmi.h), 40 bytes. }
  TWmiChannelArg = packed record
    Freq: LongWord;
    BandCenterFreq1: LongWord;
    BandCenterFreq2: LongWord;
    Passive: Boolean;
    AllowIbss: Boolean;
    AllowHt: Boolean;
    AllowVht: Boolean;
    Ht40plus: Boolean;
    ChanRadar: Boolean;
    Freq2Radar: Boolean;
    AllowHe: Boolean;
    MinPower: LongWord;
    MaxPower: LongWord;
    MaxRegPower: LongWord;
    MaxAntennaGain: LongWord;
    Mode: LongWord;
  end;
  PWmiChannelArg = ^TWmiChannelArg;

  { struct peer_delete_params (wmi.h), 1 bytes. }
  TPeerDeleteParams = packed record
    VdevId: Byte;
  end;
  PPeerDeleteParams = ^TPeerDeleteParams;

  { struct peer_flush_params (wmi.h), 8 bytes. }
  TPeerFlushParams = packed record
    PeerTidBitmap: LongWord;
    VdevId: Byte;
    Reserved5: array[0..2] of Byte;
  end;
  PPeerFlushParams = ^TPeerFlushParams;

  { struct pdev_set_regdomain_params (wmi.h), 24 bytes. }
  TPdevSetRegdomainParams = packed record
    CurrentRdInUse: Word;
    CurrentRd2g: Word;
    CurrentRd5g: Word;
    Reserved6: array[0..1] of Byte;
    Ctl2g: LongWord;
    Ctl5g: LongWord;
    DfsDomain: Byte;
    Reserved17: array[0..2] of Byte;
    PdevId: LongWord;
  end;
  PPdevSetRegdomainParams = ^TPdevSetRegdomainParams;

  { struct pdev_params (wmi.h), 8 bytes. }
  TPdevParams = packed record
    ParamId: LongWord;
    ParamValue: LongWord;
  end;
  PPdevParams = ^TPdevParams;

  { struct wmi_peer_create_cmd (wmi.h), 20 bytes. }
  TWmiPeerCreateCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
    PeerMacaddr: TWmiMacAddr;
    PeerType: LongWord;
  end;
  PWmiPeerCreateCmd = ^TWmiPeerCreateCmd;

  { struct wmi_peer_delete_cmd (wmi.h), 16 bytes. }
  TWmiPeerDeleteCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
    PeerMacaddr: TWmiMacAddr;
  end;
  PWmiPeerDeleteCmd = ^TWmiPeerDeleteCmd;

  { struct wmi_peer_reorder_queue_setup_cmd (wmi.h), 40 bytes. }
  TWmiPeerReorderQueueSetupCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
    PeerMacaddr: TWmiMacAddr;
    Tid: LongWord;
    QueuePtrLo: LongWord;
    QueuePtrHi: LongWord;
    QueueNo: LongWord;
    BaWindowSizeValid: LongWord;
    BaWindowSize: LongWord;
  end;
  PWmiPeerReorderQueueSetupCmd = ^TWmiPeerReorderQueueSetupCmd;

  { struct wmi_peer_reorder_queue_remove_cmd (wmi.h), 20 bytes. }
  TWmiPeerReorderQueueRemoveCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
    PeerMacaddr: TWmiMacAddr;
    TidMask: LongWord;
  end;
  PWmiPeerReorderQueueRemoveCmd = ^TWmiPeerReorderQueueRemoveCmd;

  { struct gpio_config_params (wmi.h), 16 bytes. }
  TGpioConfigParams = packed record
    GpioNum: LongWord;
    Input: LongWord;
    PullType: LongWord;
    IntrMode: LongWord;
  end;
  PGpioConfigParams = ^TGpioConfigParams;

  { struct wmi_gpio_config_cmd_param (wmi.h), 20 bytes. }
  TWmiGpioConfigCmdParam = packed record
    TlvHeader: LongWord;
    GpioNum: LongWord;
    Input: LongWord;
    PullType: LongWord;
    IntrMode: LongWord;
  end;
  PWmiGpioConfigCmdParam = ^TWmiGpioConfigCmdParam;

  { struct gpio_output_params (wmi.h), 8 bytes. }
  TGpioOutputParams = packed record
    GpioNum: LongWord;
    SetValue: LongWord;
  end;
  PGpioOutputParams = ^TGpioOutputParams;

  { struct wmi_gpio_output_cmd_param (wmi.h), 12 bytes. }
  TWmiGpioOutputCmdParam = packed record
    TlvHeader: LongWord;
    GpioNum: LongWord;
    SetValue: LongWord;
  end;
  PWmiGpioOutputCmdParam = ^TWmiGpioOutputCmdParam;

  { struct set_fwtest_params (wmi.h), 8 bytes. }
  TSetFwtestParams = packed record
    Arg: LongWord;
    Value: LongWord;
  end;
  PSetFwtestParams = ^TSetFwtestParams;

  { struct wmi_fwtest_set_param_cmd_param (wmi.h), 12 bytes. }
  TWmiFwtestSetParamCmdParam = packed record
    TlvHeader: LongWord;
    ParamId: LongWord;
    ParamValue: LongWord;
  end;
  PWmiFwtestSetParamCmdParam = ^TWmiFwtestSetParamCmdParam;

  { struct wmi_pdev_set_param_cmd (wmi.h), 16 bytes. }
  TWmiPdevSetParamCmd = packed record
    TlvHeader: LongWord;
    PdevId: LongWord;
    ParamId: LongWord;
    ParamValue: LongWord;
  end;
  PWmiPdevSetParamCmd = ^TWmiPdevSetParamCmd;

  { struct wmi_pdev_set_ps_mode_cmd (wmi.h), 12 bytes. }
  TWmiPdevSetPsModeCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
    StaPsMode: LongWord;
  end;
  PWmiPdevSetPsModeCmd = ^TWmiPdevSetPsModeCmd;

  { struct wmi_pdev_suspend_cmd (wmi.h), 12 bytes. }
  TWmiPdevSuspendCmd = packed record
    TlvHeader: LongWord;
    PdevId: LongWord;
    SuspendOpt: LongWord;
  end;
  PWmiPdevSuspendCmd = ^TWmiPdevSuspendCmd;

  { struct wmi_pdev_resume_cmd (wmi.h), 8 bytes. }
  TWmiPdevResumeCmd = packed record
    TlvHeader: LongWord;
    PdevId: LongWord;
  end;
  PWmiPdevResumeCmd = ^TWmiPdevResumeCmd;

  { struct wmi_pdev_bss_chan_info_req_cmd (wmi.h), 12 bytes. }
  TWmiPdevBssChanInfoReqCmd = packed record
    TlvHeader: LongWord;
    ReqType: LongWord;
    PdevId: LongWord;
  end;
  PWmiPdevBssChanInfoReqCmd = ^TWmiPdevBssChanInfoReqCmd;

  { struct wmi_ap_ps_peer_cmd (wmi.h), 24 bytes. }
  TWmiApPsPeerCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
    PeerMacaddr: TWmiMacAddr;
    Param: LongWord;
    Value: LongWord;
  end;
  PWmiApPsPeerCmd = ^TWmiApPsPeerCmd;

  { struct wmi_sta_powersave_param_cmd (wmi.h), 16 bytes. }
  TWmiStaPowersaveParamCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
    Param: LongWord;
    Value: LongWord;
  end;
  PWmiStaPowersaveParamCmd = ^TWmiStaPowersaveParamCmd;

  { struct wmi_pdev_set_regdomain_cmd (wmi.h), 32 bytes. }
  TWmiPdevSetRegdomainCmd = packed record
    TlvHeader: LongWord;
    PdevId: LongWord;
    RegDomain: LongWord;
    RegDomain2g: LongWord;
    RegDomain5g: LongWord;
    ConformanceTestLimit2g: LongWord;
    ConformanceTestLimit5g: LongWord;
    DfsDomain: LongWord;
  end;
  PWmiPdevSetRegdomainCmd = ^TWmiPdevSetRegdomainCmd;

  { struct wmi_peer_set_param_cmd (wmi.h), 24 bytes. }
  TWmiPeerSetParamCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
    PeerMacaddr: TWmiMacAddr;
    ParamId: LongWord;
    ParamValue: LongWord;
  end;
  PWmiPeerSetParamCmd = ^TWmiPeerSetParamCmd;

  { struct wmi_peer_flush_tids_cmd (wmi.h), 20 bytes. }
  TWmiPeerFlushTidsCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
    PeerMacaddr: TWmiMacAddr;
    PeerTidBitmap: LongWord;
  end;
  PWmiPeerFlushTidsCmd = ^TWmiPeerFlushTidsCmd;

  { struct wmi_dfs_phyerr_offload_cmd (wmi.h), 8 bytes. }
  TWmiDfsPhyerrOffloadCmd = packed record
    TlvHeader: LongWord;
    PdevId: LongWord;
  end;
  PWmiDfsPhyerrOffloadCmd = ^TWmiDfsPhyerrOffloadCmd;

  { struct wmi_bcn_offload_ctrl_cmd (wmi.h), 12 bytes. }
  TWmiBcnOffloadCtrlCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
    BcnCtrlOp: LongWord;
  end;
  PWmiBcnOffloadCtrlCmd = ^TWmiBcnOffloadCtrlCmd;

  { struct wlan_ssid (wmi.h), 33 bytes. }
  TWlanSsid = packed record
    Length: Byte;
    Ssid: array[0..31] of Byte;
  end;
  PWlanSsid = ^TWlanSsid;

  { struct wmi_vdev_ch_power_info (wmi.h), 12 bytes. }
  TWmiVdevChPowerInfo = packed record
    TlvHeader: LongWord;
    ChanCfreq: LongWord;
    TxPower: LongWord;
  end;
  PWmiVdevChPowerInfo = ^TWmiVdevChPowerInfo;

  { struct wmi_vdev_set_tpc_power_cmd (wmi.h), 20 bytes. }
  TWmiVdevSetTpcPowerCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
    PsdPower: LongWord;
    EirpPower: LongWord;
    PowerType6ghz: LongWord;
  end;
  PWmiVdevSetTpcPowerCmd = ^TWmiVdevSetTpcPowerCmd;

  { struct wmi_start_scan_cmd (wmi.h), 160 bytes. }
  TWmiStartScanCmd = packed record
    TlvHeader: LongWord;
    ScanId: LongWord;
    ScanReqId: LongWord;
    VdevId: LongWord;
    ScanPriority: LongWord;
    NotifyScanEvents: LongWord;
    DwellTimeActive: LongWord;
    DwellTimePassive: LongWord;
    MinRestTime: LongWord;
    MaxRestTime: LongWord;
    RepeatProbeTime: LongWord;
    ProbeSpacingTime: LongWord;
    IdleTime: LongWord;
    MaxScanTime: LongWord;
    ProbeDelay: LongWord;
    ScanCtrlFlags: LongWord;
    BurstDuration: LongWord;
    NumChan: LongWord;
    NumBssid: LongWord;
    NumSsids: LongWord;
    IeLen: LongWord;
    NProbes: LongWord;
    MacAddr: TWmiMacAddr;
    MacMask: TWmiMacAddr;
    IeBitmap: array[0..7] of LongWord;
    NumVendorOui: LongWord;
    ScanCtrlFlagsExt: LongWord;
    DwellTimeActive2g: LongWord;
    DwellTimeActive6g: LongWord;
    DwellTimePassive6g: LongWord;
    ScanStartOffset: LongWord;
  end;
  PWmiStartScanCmd = ^TWmiStartScanCmd;

  { struct hint_short_ssid (wmi.h), 8 bytes. }
  THintShortSsid = packed record
    FreqFlags: LongWord;
    ShortSsid: LongWord;
  end;
  PHintShortSsid = ^THintShortSsid;

  { struct hint_bssid (wmi.h), 12 bytes. }
  THintBssid = packed record
    FreqFlags: LongWord;
    Bssid: TWmiMacAddr;
  end;
  PHintBssid = ^THintBssid;

  { struct scan_req_params (wmi.h), 944 bytes. }
  TScanReqParams = packed record
    ScanId: LongWord;
    ScanReqId: LongWord;
    VdevId: LongWord;
    PdevId: LongWord;
    ScanPriority: LongWord;
    Reserved20: array[0..3] of Byte;
    ScanCtrlFlagsExt: LongWord;
    DwellTimeActive: LongWord;
    DwellTimeActive2g: LongWord;
    DwellTimePassive: LongWord;
    DwellTimeActive6g: LongWord;
    DwellTimePassive6g: LongWord;
    MinRestTime: LongWord;
    MaxRestTime: LongWord;
    RepeatProbeTime: LongWord;
    ProbeSpacingTime: LongWord;
    IdleTime: LongWord;
    MaxScanTime: LongWord;
    ProbeDelay: LongWord;
    Reserved76: array[0..3] of Byte;
    AdaptiveDwellTimeMode: LongWord;
    BurstDuration: LongWord;
    NumChan: LongWord;
    NumBssid: LongWord;
    NumSsids: LongWord;
    NProbes: LongWord;
    NotifyScanEvents: LongWord;
    Ssid: array[0..15] of TWlanSsid;
    BssidList: array[0..3] of TWmiMacAddr;
    Reserved668: array[0..3] of Byte;
    Extraie: array[0..15] of Byte;
    Htcap: array[0..15] of Byte;
    Vhtcap: array[0..15] of Byte;
    NumHintSSsid: LongWord;
    NumHintBssid: LongWord;
    HintSSsid: array[0..9] of THintShortSsid;
    HintBssid: array[0..9] of THintBssid;
    MacAddr: TWmiMacAddr;
    MacMask: TWmiMacAddr;
  end;
  PScanReqParams = ^TScanReqParams;

  { struct scan_cancel_param (wmi.h), 20 bytes. }
  TScanCancelParam = packed record
    Requester: LongWord;
    ScanId: LongWord;
    ReqType: LongWord;
    VdevId: LongWord;
    PdevId: LongWord;
  end;
  PScanCancelParam = ^TScanCancelParam;

  { struct wmi_channel (wmi.h), 28 bytes. }
  TWmiChannel = packed record
    TlvHeader: LongWord;
    Mhz: LongWord;
    BandCenterFreq1: LongWord;
    BandCenterFreq2: LongWord;
    Info: LongWord;
    RegInfo1: LongWord;
    RegInfo2: LongWord;
  end;
  PWmiChannel = ^TWmiChannel;

  { struct wmi_force_fw_hang_cmd (wmi.h), 12 bytes. }
  TWmiForceFwHangCmd = packed record
    TlvHeader: LongWord;
    Kind: LongWord;
    DelayTimeMs: LongWord;
  end;
  PWmiForceFwHangCmd = ^TWmiForceFwHangCmd;

  { struct wmi_vdev_set_param_cmd (wmi.h), 16 bytes. }
  TWmiVdevSetParamCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
    ParamId: LongWord;
    ParamValue: LongWord;
  end;
  PWmiVdevSetParamCmd = ^TWmiVdevSetParamCmd;

  { struct wmi_request_stats_cmd (wmi.h), 24 bytes. }
  TWmiRequestStatsCmd = packed record
    TlvHeader: LongWord;
    StatsId: LongWord;
    VdevId: LongWord;
    PeerMacaddr: TWmiMacAddr;
    PdevId: LongWord;
  end;
  PWmiRequestStatsCmd = ^TWmiRequestStatsCmd;

  { struct wmi_get_pdev_temperature_cmd (wmi.h), 12 bytes. }
  TWmiGetPdevTemperatureCmd = packed record
    TlvHeader: LongWord;
    Param: LongWord;
    PdevId: LongWord;
  end;
  PWmiGetPdevTemperatureCmd = ^TWmiGetPdevTemperatureCmd;

  { struct wmi_ftm_seg_hdr (wmi.h), 16 bytes. }
  TWmiFtmSegHdr = packed record
    Len: LongWord;
    Msgref: LongWord;
    Segmentinfo: LongWord;
    PdevId: LongWord;
  end;
  PWmiFtmSegHdr = ^TWmiFtmSegHdr;

  { struct wmi_ftm_cmd (wmi.h), 20 bytes. }
  TWmiFtmCmd = packed record
    TlvHeader: LongWord;
    SegHdr: TWmiFtmSegHdr;
  end;
  PWmiFtmCmd = ^TWmiFtmCmd;

  { struct wmi_ftm_event_msg (wmi.h), 16 bytes. }
  TWmiFtmEventMsg = packed record
    SegHdr: TWmiFtmSegHdr;
  end;
  PWmiFtmEventMsg = ^TWmiFtmEventMsg;

  { struct wmi_p2p_noa_event (wmi.h), 4 bytes. }
  TWmiP2pNoaEvent = packed record
    VdevId: LongWord;
  end;
  PWmiP2pNoaEvent = ^TWmiP2pNoaEvent;

  { struct ath11k_wmi_p2p_noa_descriptor (wmi.h), 16 bytes. }
  TAth11kWmiP2pNoaDescriptor = packed record
    TypeCount: LongWord;
    Duration: LongWord;
    Interval: LongWord;
    StartTime: LongWord;
  end;
  PAth11kWmiP2pNoaDescriptor = ^TAth11kWmiP2pNoaDescriptor;

  { struct ath11k_wmi_p2p_noa_info (wmi.h), 68 bytes. }
  TAth11kWmiP2pNoaInfo = packed record
    NoaAttr: LongWord;
    Descriptors: array[0..3] of TAth11kWmiP2pNoaDescriptor;
  end;
  PAth11kWmiP2pNoaInfo = ^TAth11kWmiP2pNoaInfo;

  { struct wmi_bcn_tmpl_cmd (wmi.h), 56 bytes. }
  TWmiBcnTmplCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
    TimIeOffset: LongWord;
    BufLen: LongWord;
    CsaSwitchCountOffset: LongWord;
    ExtCsaSwitchCountOffset: LongWord;
    CsaEventBitmap: LongWord;
    MbssidIeOffset: LongWord;
    EspIeOffset: LongWord;
    CscSwitchCountOffset: LongWord;
    CscEventBitmap: LongWord;
    MuEdcaIeOffset: LongWord;
    FeatureEnableBitmap: LongWord;
    EmaParams: LongWord;
  end;
  PWmiBcnTmplCmd = ^TWmiBcnTmplCmd;

  { struct wmi_p2p_go_set_beacon_ie_cmd (wmi.h), 12 bytes. }
  TWmiP2pGoSetBeaconIeCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
    IeBufLen: LongWord;
  end;
  PWmiP2pGoSetBeaconIeCmd = ^TWmiP2pGoSetBeaconIeCmd;

  { struct wmi_key_seq_counter (wmi.h), 8 bytes. }
  TWmiKeySeqCounter = packed record
    KeySeqCounterL: LongWord;
    KeySeqCounterH: LongWord;
  end;
  PWmiKeySeqCounter = ^TWmiKeySeqCounter;

  { struct wmi_vdev_install_key_cmd (wmi.h), 104 bytes. }
  TWmiVdevInstallKeyCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
    PeerMacaddr: TWmiMacAddr;
    KeyIdx: LongWord;
    KeyFlags: LongWord;
    KeyCipher: LongWord;
    KeyRscCounter: TWmiKeySeqCounter;
    KeyGlobalRscCounter: TWmiKeySeqCounter;
    KeyTscCounter: TWmiKeySeqCounter;
    WpiKeyRscCounter: array[0..15] of Byte;
    WpiKeyTscCounter: array[0..15] of Byte;
    KeyLen: LongWord;
    KeyTxmicLen: LongWord;
    KeyRxmicLen: LongWord;
    IsGroupKeyIdValid: LongWord;
    GroupKeyId: LongWord;
  end;
  PWmiVdevInstallKeyCmd = ^TWmiVdevInstallKeyCmd;

  { struct wmi_rate_set_arg (wmi.h), 132 bytes. }
  TWmiRateSetArg = packed record
    NumRates: LongWord;
    Rates: array[0..127] of Byte;
  end;
  PWmiRateSetArg = ^TWmiRateSetArg;

  { struct peer_assoc_params (wmi.h), 492 bytes. }
  TPeerAssocParams = packed record
    PeerMacaddr: TWmiMacAddr;
    VdevId: LongWord;
    PeerNewAssoc: LongWord;
    PeerAssocid: LongWord;
    PeerFlags: LongWord;
    PeerCaps: LongWord;
    PeerListenIntval: LongWord;
    PeerHtCaps: LongWord;
    PeerMaxMpdu: LongWord;
    PeerMpduDensity: LongWord;
    PeerRateCaps: LongWord;
    PeerNss: LongWord;
    PeerVhtCaps: LongWord;
    PeerPhymode: LongWord;
    PeerHtInfo: array[0..1] of LongWord;
    PeerLegacyRates: TWmiRateSetArg;
    PeerHtRates: TWmiRateSetArg;
    RxMaxRate: LongWord;
    RxMcsSet: LongWord;
    TxMaxRate: LongWord;
    TxMcsSet: LongWord;
    VhtCapable: Byte;
    MinDataRate: Byte;
    Reserved350: array[0..1] of Byte;
    TxMaxMcsNss: LongWord;
    PeerBwRxnssOverride: LongWord;
    IsPmfEnabled: Boolean;
    IsWmeSet: Boolean;
    QosFlag: Boolean;
    ApsdFlag: Boolean;
    HtFlag: Boolean;
    Bw40: Boolean;
    Bw80: Boolean;
    Bw160: Boolean;
    StbcFlag: Boolean;
    LdpcFlag: Boolean;
    StaticMimopsFlag: Boolean;
    DynamicMimopsFlag: Boolean;
    SpatialMuxFlag: Boolean;
    VhtFlag: Boolean;
    VhtNgFlag: Boolean;
    NeedPtk4Way: Boolean;
    NeedGtk2Way: Boolean;
    AuthFlag: Boolean;
    SafeModeEnabled: Boolean;
    AmsduDisable: Boolean;
    PeerMac: array[0..5] of Byte;
    HeFlag: Boolean;
    Reserved387: array[0..0] of Byte;
    PeerHeCapMacinfo: array[0..1] of LongWord;
    PeerHeCapMacinfoInternal: LongWord;
    PeerHeCaps6ghz: LongWord;
    PeerHeOps: LongWord;
    PeerHeCapPhyinfo: array[0..2] of LongWord;
    PeerHeMcsCount: LongWord;
    PeerHeRxMcsSet: array[0..2] of LongWord;
    PeerHeTxMcsSet: array[0..2] of LongWord;
    TwtResponder: Boolean;
    TwtRequester: Boolean;
    IsAssoc: Boolean;
    Reserved451: array[0..0] of Byte;
    PeerPpet: TAth11kPpeThreshold;
  end;
  PPeerAssocParams = ^TPeerAssocParams;

  { struct wmi_peer_assoc_complete_cmd (wmi.h), 164 bytes. }
  TWmiPeerAssocCompleteCmd = packed record
    TlvHeader: LongWord;
    PeerMacaddr: TWmiMacAddr;
    VdevId: LongWord;
    PeerNewAssoc: LongWord;
    PeerAssocid: LongWord;
    PeerFlags: LongWord;
    PeerCaps: LongWord;
    PeerListenIntval: LongWord;
    PeerHtCaps: LongWord;
    PeerMaxMpdu: LongWord;
    PeerMpduDensity: LongWord;
    PeerRateCaps: LongWord;
    PeerNss: LongWord;
    PeerVhtCaps: LongWord;
    PeerPhymode: LongWord;
    PeerHtInfo: array[0..1] of LongWord;
    NumPeerLegacyRates: LongWord;
    NumPeerHtRates: LongWord;
    PeerBwRxnssOverride: LongWord;
    PeerPpet: TWmiPpeThreshold;
    PeerHeCapInfo: LongWord;
    PeerHeOps: LongWord;
    PeerHeCapPhy: array[0..2] of LongWord;
    PeerHeMcs: LongWord;
    PeerHeCapInfoExt: LongWord;
    PeerHeCapInfoInternal: LongWord;
    MinDataRate: LongWord;
    PeerHeCaps6ghz: LongWord;
  end;
  PWmiPeerAssocCompleteCmd = ^TWmiPeerAssocCompleteCmd;

  { struct wmi_stop_scan_cmd (wmi.h), 24 bytes. }
  TWmiStopScanCmd = packed record
    TlvHeader: LongWord;
    Requestor: LongWord;
    ScanId: LongWord;
    ReqType: LongWord;
    VdevId: LongWord;
    PdevId: LongWord;
  end;
  PWmiStopScanCmd = ^TWmiStopScanCmd;

  { struct wmi_scan_chan_list_cmd (wmi.h), 16 bytes. }
  TWmiScanChanListCmd = packed record
    TlvHeader: LongWord;
    NumScanChans: LongWord;
    Flags: LongWord;
    PdevId: LongWord;
  end;
  PWmiScanChanListCmd = ^TWmiScanChanListCmd;

  { struct wmi_scan_prob_req_oui_cmd (wmi.h), 8 bytes. }
  TWmiScanProbReqOuiCmd = packed record
    TlvHeader: LongWord;
    ProbReqOui: LongWord;
  end;
  PWmiScanProbReqOuiCmd = ^TWmiScanProbReqOuiCmd;

  { struct wmi_mgmt_send_params (wmi.h), 12 bytes. }
  TWmiMgmtSendParams = packed record
    TlvHeader: LongWord;
    TxParamsDword0: LongWord;
    TxParamsDword1: LongWord;
  end;
  PWmiMgmtSendParams = ^TWmiMgmtSendParams;

  { struct wmi_mgmt_send_cmd (wmi.h), 36 bytes. }
  TWmiMgmtSendCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
    DescId: LongWord;
    Chanfreq: LongWord;
    PaddrLo: LongWord;
    PaddrHi: LongWord;
    FrameLen: LongWord;
    BufLen: LongWord;
    TxParamsValid: LongWord;
  end;
  PWmiMgmtSendCmd = ^TWmiMgmtSendCmd;

  { struct wmi_sta_powersave_mode_cmd (wmi.h), 12 bytes. }
  TWmiStaPowersaveModeCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
    StaPsMode: LongWord;
  end;
  PWmiStaPowersaveModeCmd = ^TWmiStaPowersaveModeCmd;

  { struct wmi_sta_smps_force_mode_cmd (wmi.h), 12 bytes. }
  TWmiStaSmpsForceModeCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
    ForcedMode: LongWord;
  end;
  PWmiStaSmpsForceModeCmd = ^TWmiStaSmpsForceModeCmd;

  { struct wmi_sta_smps_param_cmd (wmi.h), 16 bytes. }
  TWmiStaSmpsParamCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
    Param: LongWord;
    Value: LongWord;
  end;
  PWmiStaSmpsParamCmd = ^TWmiStaSmpsParamCmd;

  { struct wmi_bcn_prb_info (wmi.h), 12 bytes. }
  TWmiBcnPrbInfo = packed record
    TlvHeader: LongWord;
    Caps: LongWord;
    Erp: LongWord;
  end;
  PWmiBcnPrbInfo = ^TWmiBcnPrbInfo;

  { struct green_ap_ps_params (wmi.h), 4 bytes. }
  TGreenApPsParams = packed record
    Value: LongWord;
  end;
  PGreenApPsParams = ^TGreenApPsParams;

  { struct wmi_pdev_green_ap_ps_enable_cmd_param (wmi.h), 12 bytes. }
  TWmiPdevGreenApPsEnableCmdParam = packed record
    TlvHeader: LongWord;
    PdevId: LongWord;
    Enable: LongWord;
  end;
  PWmiPdevGreenApPsEnableCmdParam = ^TWmiPdevGreenApPsEnableCmdParam;

  { struct ap_ps_params (wmi.h), 12 bytes. }
  TApPsParams = packed record
    VdevId: LongWord;
    Param: LongWord;
    Value: LongWord;
  end;
  PApPsParams = ^TApPsParams;

  { struct vdev_set_params (wmi.h), 12 bytes. }
  TVdevSetParams = packed record
    IfId: LongWord;
    ParamId: LongWord;
    ParamValue: LongWord;
  end;
  PVdevSetParams = ^TVdevSetParams;

  { struct stats_request_params (wmi.h), 12 bytes. }
  TStatsRequestParams = packed record
    StatsId: LongWord;
    VdevId: LongWord;
    PdevId: LongWord;
  end;
  PStatsRequestParams = ^TStatsRequestParams;

  { struct wmi_set_current_country_params (wmi.h), 3 bytes. }
  TWmiSetCurrentCountryParams = packed record
    Alpha2: array[0..2] of Byte;
  end;
  PWmiSetCurrentCountryParams = ^TWmiSetCurrentCountryParams;

  { struct wmi_set_current_country_cmd (wmi.h), 12 bytes. }
  TWmiSetCurrentCountryCmd = packed record
    TlvHeader: LongWord;
    PdevId: LongWord;
    NewAlpha2: LongWord;
  end;
  PWmiSetCurrentCountryCmd = ^TWmiSetCurrentCountryCmd;

  { struct wmi_init_country_params (wmi.h), 8 bytes. }
  TWmiInitCountryParams = packed record
    CcInfo: array[0..3] of Byte;
    Flags: LongWord;
  end;
  PWmiInitCountryParams = ^TWmiInitCountryParams;

  { struct wmi_init_country_cmd (wmi.h), 16 bytes. }
  TWmiInitCountryCmd = packed record
    TlvHeader: LongWord;
    PdevId: LongWord;
    InitCcType: LongWord;
    CcInfo: array[0..3] of Byte;
  end;
  PWmiInitCountryCmd = ^TWmiInitCountryCmd;

  { struct wmi_11d_scan_start_params (wmi.h), 12 bytes. }
  TWmi11dScanStartParams = packed record
    VdevId: LongWord;
    ScanPeriodMsec: LongWord;
    StartIntervalMsec: LongWord;
  end;
  PWmi11dScanStartParams = ^TWmi11dScanStartParams;

  { struct wmi_11d_scan_start_cmd (wmi.h), 16 bytes. }
  TWmi11dScanStartCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
    ScanPeriodMsec: LongWord;
    StartIntervalMsec: LongWord;
  end;
  PWmi11dScanStartCmd = ^TWmi11dScanStartCmd;

  { struct wmi_11d_scan_stop_cmd (wmi.h), 8 bytes. }
  TWmi11dScanStopCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
  end;
  PWmi11dScanStopCmd = ^TWmi11dScanStopCmd;

  { struct wmi_11d_new_cc_ev (wmi.h), 4 bytes. }
  TWmi11dNewCcEv = packed record
    NewAlpha2: LongWord;
  end;
  PWmi11dNewCcEv = ^TWmi11dNewCcEv;

  { struct tt_level_config (wmi.h), 16 bytes. }
  TTtLevelConfig = packed record
    Tmplwm: LongWord;
    Tmphwm: LongWord;
    Dcoffpercent: LongWord;
    Priority: LongWord;
  end;
  PTtLevelConfig = ^TTtLevelConfig;

  { struct thermal_mitigation_params (wmi.h), 32 bytes. }
  TThermalMitigationParams = packed record
    PdevId: LongWord;
    Enable: LongWord;
    Dc: LongWord;
    DcPerEvent: LongWord;
    Levelconf: array[0..0] of TTtLevelConfig;
  end;
  PThermalMitigationParams = ^TThermalMitigationParams;

  { struct wmi_therm_throt_config_request_cmd (wmi.h), 24 bytes. }
  TWmiThermThrotConfigRequestCmd = packed record
    TlvHeader: LongWord;
    PdevId: LongWord;
    Enable: LongWord;
    Dc: LongWord;
    DcPerEvent: LongWord;
    ThermThrotLevels: LongWord;
  end;
  PWmiThermThrotConfigRequestCmd = ^TWmiThermThrotConfigRequestCmd;

  { struct wmi_therm_throt_level_config_info (wmi.h), 20 bytes. }
  TWmiThermThrotLevelConfigInfo = packed record
    TlvHeader: LongWord;
    TempLwm: LongWord;
    TempHwm: LongWord;
    DcOffPercent: LongWord;
    Prio: LongWord;
  end;
  PWmiThermThrotLevelConfigInfo = ^TWmiThermThrotLevelConfigInfo;

  { struct wmi_delba_send_cmd (wmi.h), 28 bytes. }
  TWmiDelbaSendCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
    PeerMacaddr: TWmiMacAddr;
    Tid: LongWord;
    Initiator: LongWord;
    Reasoncode: LongWord;
  end;
  PWmiDelbaSendCmd = ^TWmiDelbaSendCmd;

  { struct wmi_addba_setresponse_cmd (wmi.h), 24 bytes. }
  TWmiAddbaSetresponseCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
    PeerMacaddr: TWmiMacAddr;
    Tid: LongWord;
    Statuscode: LongWord;
  end;
  PWmiAddbaSetresponseCmd = ^TWmiAddbaSetresponseCmd;

  { struct wmi_addba_send_cmd (wmi.h), 24 bytes. }
  TWmiAddbaSendCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
    PeerMacaddr: TWmiMacAddr;
    Tid: LongWord;
    Buffersize: LongWord;
  end;
  PWmiAddbaSendCmd = ^TWmiAddbaSendCmd;

  { struct wmi_addba_clear_resp_cmd (wmi.h), 16 bytes. }
  TWmiAddbaClearRespCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
    PeerMacaddr: TWmiMacAddr;
  end;
  PWmiAddbaClearRespCmd = ^TWmiAddbaClearRespCmd;

  { struct wmi_pdev_pktlog_filter_info (wmi.h), 12 bytes. }
  TWmiPdevPktlogFilterInfo = packed record
    TlvHeader: LongWord;
    PeerMacaddr: TWmiMacAddr;
  end;
  PWmiPdevPktlogFilterInfo = ^TWmiPdevPktlogFilterInfo;

  { struct wmi_pdev_pktlog_filter_cmd (wmi.h), 20 bytes. }
  TWmiPdevPktlogFilterCmd = packed record
    TlvHeader: LongWord;
    PdevId: LongWord;
    Enable: LongWord;
    FilterType: LongWord;
    NumMac: LongWord;
  end;
  PWmiPdevPktlogFilterCmd = ^TWmiPdevPktlogFilterCmd;

  { struct wmi_pktlog_enable_cmd (wmi.h), 16 bytes. }
  TWmiPktlogEnableCmd = packed record
    TlvHeader: LongWord;
    PdevId: LongWord;
    Evlist: LongWord;
    Enable: LongWord;
  end;
  PWmiPktlogEnableCmd = ^TWmiPktlogEnableCmd;

  { struct wmi_pktlog_disable_cmd (wmi.h), 8 bytes. }
  TWmiPktlogDisableCmd = packed record
    TlvHeader: LongWord;
    PdevId: LongWord;
  end;
  PWmiPktlogDisableCmd = ^TWmiPktlogDisableCmd;

  { struct wmi_dfs_unit_test_arg (wmi.h), 12 bytes. }
  TWmiDfsUnitTestArg = packed record
    CmdId: LongWord;
    PdevId: LongWord;
    RadarParam: LongWord;
  end;
  PWmiDfsUnitTestArg = ^TWmiDfsUnitTestArg;

  { struct wmi_unit_test_cmd (wmi.h), 20 bytes. }
  TWmiUnitTestCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
    ModuleId: LongWord;
    NumArgs: LongWord;
    DiagToken: LongWord;
  end;
  PWmiUnitTestCmd = ^TWmiUnitTestCmd;

  { struct wmi_vht_rate_set (wmi.h), 24 bytes. }
  TWmiVhtRateSet = packed record
    TlvHeader: LongWord;
    RxMaxRate: LongWord;
    RxMcsSet: LongWord;
    TxMaxRate: LongWord;
    TxMcsSet: LongWord;
    TxMaxMcsNss: LongWord;
  end;
  PWmiVhtRateSet = ^TWmiVhtRateSet;

  { struct wmi_he_rate_set (wmi.h), 12 bytes. }
  TWmiHeRateSet = packed record
    TlvHeader: LongWord;
    RxMcsSet: LongWord;
    TxMcsSet: LongWord;
  end;
  PWmiHeRateSet = ^TWmiHeRateSet;

  { struct wmi_vdev_start_resp_event (wmi.h), 40 bytes. }
  TWmiVdevStartRespEvent = packed record
    VdevId: LongWord;
    RequestorId: LongWord;
    RespType: LongWord;
    Status: LongWord;
    ChainMask: LongWord;
    SmpsMode: LongWord;
    MacId: LongWord;
    CfgdTxStreams: LongWord;
    CfgdRxStreams: LongWord;
    MaxAllowedTxPower: LongInt;
  end;
  PWmiVdevStartRespEvent = ^TWmiVdevStartRespEvent;

  { struct ath11k_wmi_cfr_peer_tx_event_param (wmi.h), 100 bytes. }
  TAth11kWmiCfrPeerTxEventParam = packed record
    CaptureMethod: LongWord;
    VdevId: LongWord;
    MacAddr: TWmiMacAddr;
    ChanMhz: LongWord;
    Bandwidth: LongWord;
    PhyMode: LongWord;
    BandCenterFreq1: LongWord;
    BandCenterFreq2: LongWord;
    StsCount: LongWord;
    CorrelationInfo1: LongWord;
    CorrelationInfo2: LongWord;
    Status: LongWord;
    TimestampUs: LongWord;
    Counter: LongWord;
    ChainRssi: array[0..7] of LongWord;
    CfoMeasurement: LongWord;
    RxStartTs: LongWord;
  end;
  PAth11kWmiCfrPeerTxEventParam = ^TAth11kWmiCfrPeerTxEventParam;

  { struct ath11k_wmi_cfr_peer_tx_event_phase_param (wmi.h), 40 bytes. }
  TAth11kWmiCfrPeerTxEventPhaseParam = packed record
    ChainPhase: array[0..7] of LongWord;
    AgcGain: array[0..7] of Byte;
  end;
  PAth11kWmiCfrPeerTxEventPhaseParam = ^TAth11kWmiCfrPeerTxEventPhaseParam;

  { struct wmi_peer_cfr_capture_conf_arg (wmi.h), 16 bytes. }
  TWmiPeerCfrCaptureConfArg = packed record
    Bw: LongWord;
    Method: LongWord;
    Request: LongWord;
    Periodicity: LongWord;
  end;
  PWmiPeerCfrCaptureConfArg = ^TWmiPeerCfrCaptureConfArg;

  { struct wmi_peer_cfr_capture_cmd_fixed_param (wmi.h), 32 bytes. }
  TWmiPeerCfrCaptureCmdFixedParam = packed record
    TlvHeader: LongWord;
    Request: LongWord;
    MacAddr: TWmiMacAddr;
    VdevId: LongWord;
    Periodicity: LongWord;
    Bandwidth: LongWord;
    CaptureMethod: LongWord;
  end;
  PWmiPeerCfrCaptureCmdFixedParam = ^TWmiPeerCfrCaptureCmdFixedParam;

  { struct cur_reg_rule (wmi.h), 12 bytes. }
  TCurRegRule = packed record
    StartFreq: Word;
    EndFreq: Word;
    MaxBw: Word;
    RegPower: Byte;
    AntGain: Byte;
    Flags: Word;
    PsdFlag: Boolean;
    PsdEirp: ShortInt;
  end;
  PCurRegRule = ^TCurRegRule;

  { struct wmi_reg_chan_list_cc_event (wmi.h), 56 bytes. }
  TWmiRegChanListCcEvent = packed record
    StatusCode: LongWord;
    PhyId: LongWord;
    Alpha2: LongWord;
    NumPhy: LongWord;
    CountryId: LongWord;
    DomainCode: LongWord;
    DfsRegion: LongWord;
    Phybitmap: LongWord;
    MinBw2ghz: LongWord;
    MaxBw2ghz: LongWord;
    MinBw5ghz: LongWord;
    MaxBw5ghz: LongWord;
    Num2ghzRegRules: LongWord;
    Num5ghzRegRules: LongWord;
  end;
  PWmiRegChanListCcEvent = ^TWmiRegChanListCcEvent;

  { struct wmi_regulatory_rule_struct (wmi.h), 16 bytes. }
  TWmiRegulatoryRuleStruct = packed record
    TlvHeader: LongWord;
    FreqInfo: LongWord;
    BwPwrInfo: LongWord;
    FlagInfo: LongWord;
  end;
  PWmiRegulatoryRuleStruct = ^TWmiRegulatoryRuleStruct;

  { struct wmi_reg_chan_list_cc_ext_event (wmi.h), 312 bytes. }
  TWmiRegChanListCcExtEvent = packed record
    StatusCode: LongWord;
    PhyId: LongWord;
    Alpha2: LongWord;
    NumPhy: LongWord;
    CountryId: LongWord;
    DomainCode: LongWord;
    DfsRegion: LongWord;
    Phybitmap: LongWord;
    MinBw2ghz: LongWord;
    MaxBw2ghz: LongWord;
    MinBw5ghz: LongWord;
    MaxBw5ghz: LongWord;
    Num2ghzRegRules: LongWord;
    Num5ghzRegRules: LongWord;
    ClientType: LongWord;
    RnrTpeUsable: LongWord;
    UnspecifiedApUsable: LongWord;
    DomainCode6ghzApLpi: LongWord;
    DomainCode6ghzApSp: LongWord;
    DomainCode6ghzApVlp: LongWord;
    DomainCode6ghzClientLpi: array[0..3] of LongWord;
    DomainCode6ghzClientSp: array[0..3] of LongWord;
    DomainCode6ghzClientVlp: array[0..3] of LongWord;
    DomainCode6ghzSuperId: LongWord;
    MinBw6ghzApSp: LongWord;
    MaxBw6ghzApSp: LongWord;
    MinBw6ghzApLpi: LongWord;
    MaxBw6ghzApLpi: LongWord;
    MinBw6ghzApVlp: LongWord;
    MaxBw6ghzApVlp: LongWord;
    MinBw6ghzClientSp: array[0..3] of LongWord;
    MaxBw6ghzClientSp: array[0..3] of LongWord;
    MinBw6ghzClientLpi: array[0..3] of LongWord;
    MaxBw6ghzClientLpi: array[0..3] of LongWord;
    MinBw6ghzClientVlp: array[0..3] of LongWord;
    MaxBw6ghzClientVlp: array[0..3] of LongWord;
    Num6ghzRegRulesApSp: LongWord;
    Num6ghzRegRulesApLpi: LongWord;
    Num6ghzRegRulesApVlp: LongWord;
    Num6ghzRegRulesClientSp: array[0..3] of LongWord;
    Num6ghzRegRulesClientLpi: array[0..3] of LongWord;
    Num6ghzRegRulesClientVlp: array[0..3] of LongWord;
  end;
  PWmiRegChanListCcExtEvent = ^TWmiRegChanListCcExtEvent;

  { struct wmi_regulatory_ext_rule (wmi.h), 20 bytes. }
  TWmiRegulatoryExtRule = packed record
    TlvHeader: LongWord;
    FreqInfo: LongWord;
    BwPwrInfo: LongWord;
    FlagInfo: LongWord;
    PsdPowerInfo: LongWord;
  end;
  PWmiRegulatoryExtRule = ^TWmiRegulatoryExtRule;

  { struct wmi_vdev_delete_resp_event (wmi.h), 4 bytes. }
  TWmiVdevDeleteRespEvent = packed record
    VdevId: LongWord;
  end;
  PWmiVdevDeleteRespEvent = ^TWmiVdevDeleteRespEvent;

  { struct wmi_peer_delete_resp_event (wmi.h), 12 bytes. }
  TWmiPeerDeleteRespEvent = packed record
    VdevId: LongWord;
    PeerMacaddr: TWmiMacAddr;
  end;
  PWmiPeerDeleteRespEvent = ^TWmiPeerDeleteRespEvent;

  { struct wmi_bcn_tx_status_event (wmi.h), 8 bytes. }
  TWmiBcnTxStatusEvent = packed record
    VdevId: LongWord;
    TxStatus: LongWord;
  end;
  PWmiBcnTxStatusEvent = ^TWmiBcnTxStatusEvent;

  { struct wmi_vdev_stopped_event (wmi.h), 4 bytes. }
  TWmiVdevStoppedEvent = packed record
    VdevId: LongWord;
  end;
  PWmiVdevStoppedEvent = ^TWmiVdevStoppedEvent;

  { struct wmi_pdev_bss_chan_info_event (wmi.h), 52 bytes. }
  TWmiPdevBssChanInfoEvent = packed record
    Freq: LongWord;
    NoiseFloor: LongWord;
    RxClearCountLow: LongWord;
    RxClearCountHigh: LongWord;
    CycleCountLow: LongWord;
    CycleCountHigh: LongWord;
    TxCycleCountLow: LongWord;
    TxCycleCountHigh: LongWord;
    RxCycleCountLow: LongWord;
    RxCycleCountHigh: LongWord;
    RxBssCycleCountLow: LongWord;
    RxBssCycleCountHigh: LongWord;
    PdevId: LongWord;
  end;
  PWmiPdevBssChanInfoEvent = ^TWmiPdevBssChanInfoEvent;

  { struct wmi_vdev_install_key_compl_event (wmi.h), 24 bytes. }
  TWmiVdevInstallKeyComplEvent = packed record
    VdevId: LongWord;
    PeerMacaddr: TWmiMacAddr;
    KeyIdx: LongWord;
    KeyFlags: LongWord;
    Status: LongWord;
  end;
  PWmiVdevInstallKeyComplEvent = ^TWmiVdevInstallKeyComplEvent;

  { struct wmi_peer_assoc_conf_event (wmi.h), 12 bytes. }
  TWmiPeerAssocConfEvent = packed record
    VdevId: LongWord;
    PeerMacaddr: TWmiMacAddr;
  end;
  PWmiPeerAssocConfEvent = ^TWmiPeerAssocConfEvent;

  { struct wmi_fils_discovery_event (wmi.h), 12 bytes. }
  TWmiFilsDiscoveryEvent = packed record
    VdevId: LongWord;
    FilsTt: LongWord;
    Tbtt: LongWord;
  end;
  PWmiFilsDiscoveryEvent = ^TWmiFilsDiscoveryEvent;

  { struct wmi_probe_resp_tx_status_event (wmi.h), 8 bytes. }
  TWmiProbeRespTxStatusEvent = packed record
    VdevId: LongWord;
    TxStatus: LongWord;
  end;
  PWmiProbeRespTxStatusEvent = ^TWmiProbeRespTxStatusEvent;

  { struct wmi_pdev_stats_base (wmi.h), 28 bytes. }
  TWmiPdevStatsBase = packed record
    ChanNf: LongInt;
    TxFrameCount: LongWord;
    RxFrameCount: LongWord;
    RxClearCount: LongWord;
    CycleCount: LongWord;
    PhyErrCount: LongWord;
    ChanTxPwr: LongWord;
  end;
  PWmiPdevStatsBase = ^TWmiPdevStatsBase;

  { struct wmi_pdev_stats_extra (wmi.h), 24 bytes. }
  TWmiPdevStatsExtra = packed record
    AckRxBad: LongWord;
    RtsBad: LongWord;
    RtsGood: LongWord;
    FcsBad: LongWord;
    NoBeacons: LongWord;
    MibIntCount: LongWord;
  end;
  PWmiPdevStatsExtra = ^TWmiPdevStatsExtra;

  { struct wmi_pdev_stats_tx (wmi.h), 140 bytes. }
  TWmiPdevStatsTx = packed record
    CompQueued: LongInt;
    CompDelivered: LongInt;
    MsduEnqued: LongInt;
    MpduEnqued: LongInt;
    WmmDrop: LongInt;
    LocalEnqued: LongInt;
    LocalFreed: LongInt;
    HwQueued: LongInt;
    HwReaped: LongInt;
    Underrun: LongInt;
    HwPaused: LongWord;
    TxAbort: LongInt;
    MpdusRequeued: LongInt;
    TxKo: LongWord;
    TxXretry: LongWord;
    DataRc: LongWord;
    SelfTriggers: LongWord;
    SwRetryFailure: LongWord;
    IllglRatePhyErr: LongWord;
    PdevContXretry: LongWord;
    PdevTxTimeout: LongWord;
    PdevResets: LongWord;
    StatelessTidAllocFailure: LongWord;
    PhyUnderrun: LongWord;
    TxopOvf: LongWord;
    SeqPosted: LongWord;
    SeqFailedQueueing: LongWord;
    SeqCompleted: LongWord;
    SeqRestarted: LongWord;
    MuSeqPosted: LongWord;
    MpdusSwFlush: LongInt;
    MpdusHwFilter: LongInt;
    MpdusTruncated: LongInt;
    MpdusAckFailed: LongInt;
    MpdusExpired: LongInt;
  end;
  PWmiPdevStatsTx = ^TWmiPdevStatsTx;

  { struct wmi_pdev_stats_rx (wmi.h), 60 bytes. }
  TWmiPdevStatsRx = packed record
    MidPpduRouteChange: LongInt;
    StatusRcvd: LongInt;
    R0Frags: LongInt;
    R1Frags: LongInt;
    R2Frags: LongInt;
    R3Frags: LongInt;
    HttMsdus: LongInt;
    HttMpdus: LongInt;
    LocMsdus: LongInt;
    LocMpdus: LongInt;
    OversizeAmsdu: LongInt;
    PhyErrs: LongInt;
    PhyErrDrop: LongInt;
    MpduErrs: LongInt;
    RxOvflErrs: LongInt;
  end;
  PWmiPdevStatsRx = ^TWmiPdevStatsRx;

  { struct wmi_pdev_stats (wmi.h), 228 bytes. }
  TWmiPdevStats = packed record
    Base: TWmiPdevStatsBase;
    Tx: TWmiPdevStatsTx;
    Rx: TWmiPdevStatsRx;
  end;
  PWmiPdevStats = ^TWmiPdevStats;

  { struct wmi_vdev_stats (wmi.h), 164 bytes. }
  TWmiVdevStats = packed record
    VdevId: LongWord;
    BeaconSnr: LongWord;
    DataSnr: LongWord;
    NumTxFrames: array[0..3] of LongWord;
    NumRxFrames: LongWord;
    NumTxFramesRetries: array[0..3] of LongWord;
    NumTxFramesFailures: array[0..3] of LongWord;
    NumRtsFail: LongWord;
    NumRtsSuccess: LongWord;
    NumRxErr: LongWord;
    NumRxDiscard: LongWord;
    NumTxNotAcked: LongWord;
    TxRateHistory: array[0..9] of LongWord;
    BeaconRssiHistory: array[0..9] of LongWord;
  end;
  PWmiVdevStats = ^TWmiVdevStats;

  { struct wmi_bcn_stats (wmi.h), 12 bytes. }
  TWmiBcnStats = packed record
    VdevId: LongWord;
    TxBcnSuccCnt: LongWord;
    TxBcnOutageCnt: LongWord;
  end;
  PWmiBcnStats = ^TWmiBcnStats;

  { struct wmi_stats_event (wmi.h), 44 bytes. }
  TWmiStatsEvent = packed record
    StatsId: LongWord;
    NumPdevStats: LongWord;
    NumVdevStats: LongWord;
    NumPeerStats: LongWord;
    NumBcnfltStats: LongWord;
    NumChanStats: LongWord;
    NumMibStats: LongWord;
    PdevId: LongWord;
    NumBcnStats: LongWord;
    NumPeerExtdStats: LongWord;
    NumPeerExtd2Stats: LongWord;
  end;
  PWmiStatsEvent = ^TWmiStatsEvent;

  { struct wmi_rssi_stats (wmi.h), 76 bytes. }
  TWmiRssiStats = packed record
    VdevId: LongWord;
    RssiAvgBeacon: array[0..7] of LongWord;
    RssiAvgData: array[0..7] of LongWord;
    PeerMacaddr: TWmiMacAddr;
  end;
  PWmiRssiStats = ^TWmiRssiStats;

  { struct wmi_per_chain_rssi_stats (wmi.h), 4 bytes. }
  TWmiPerChainRssiStats = packed record
    NumPerChainRssiStats: LongWord;
  end;
  PWmiPerChainRssiStats = ^TWmiPerChainRssiStats;

  { struct wmi_pdev_ctl_failsafe_chk_event (wmi.h), 8 bytes. }
  TWmiPdevCtlFailsafeChkEvent = packed record
    PdevId: LongWord;
    CtlFailsafeStatus: LongWord;
  end;
  PWmiPdevCtlFailsafeChkEvent = ^TWmiPdevCtlFailsafeChkEvent;

  { struct wmi_pdev_csa_switch_ev (wmi.h), 12 bytes. }
  TWmiPdevCsaSwitchEv = packed record
    PdevId: LongWord;
    CurrentSwitchCount: LongWord;
    NumVdevs: LongWord;
  end;
  PWmiPdevCsaSwitchEv = ^TWmiPdevCsaSwitchEv;

  { struct wmi_pdev_radar_ev (wmi.h), 40 bytes. }
  TWmiPdevRadarEv = packed record
    PdevId: LongWord;
    DetectionMode: LongWord;
    ChanFreq: LongWord;
    ChanWidth: LongWord;
    DetectorId: LongWord;
    SegmentId: LongWord;
    Timestamp: LongWord;
    IsChirp: LongWord;
    FreqOffset: LongInt;
    Sidx: LongInt;
  end;
  PWmiPdevRadarEv = ^TWmiPdevRadarEv;

  { struct wmi_pdev_temperature_event (wmi.h), 8 bytes. }
  TWmiPdevTemperatureEvent = packed record
    Temp: LongInt;
    PdevId: LongWord;
  end;
  PWmiPdevTemperatureEvent = ^TWmiPdevTemperatureEvent;

  { struct mgmt_rx_event_params (wmi.h), 48 bytes. }
  TMgmtRxEventParams = packed record
    ChanFreq: LongWord;
    Channel: LongWord;
    Snr: LongWord;
    RssiCtl: array[0..3] of Byte;
    Rate: LongWord;
    PhyMode: LongWord;
    BufLen: LongWord;
    Status: LongInt;
    Flags: LongWord;
    Rssi: LongInt;
    TsfDelta: LongWord;
    PdevId: Byte;
    Reserved45: array[0..2] of Byte;
  end;
  PMgmtRxEventParams = ^TMgmtRxEventParams;

  { struct wmi_mgmt_rx_hdr (wmi.h), 68 bytes. }
  TWmiMgmtRxHdr = packed record
    Channel: LongWord;
    Snr: LongWord;
    Rate: LongWord;
    PhyMode: LongWord;
    BufLen: LongWord;
    Status: LongWord;
    RssiCtl: array[0..3] of LongWord;
    Flags: LongWord;
    Rssi: LongInt;
    TsfDelta: LongWord;
    RxTsfL32: LongWord;
    RxTsfU32: LongWord;
    PdevId: LongWord;
    ChanFreq: LongWord;
  end;
  PWmiMgmtRxHdr = ^TWmiMgmtRxHdr;

  { struct wmi_rssi_ctl_ext (wmi.h), 20 bytes. }
  TWmiRssiCtlExt = packed record
    TlvHeader: LongWord;
    RssiCtlExt: array[0..3] of LongWord;
  end;
  PWmiRssiCtlExt = ^TWmiRssiCtlExt;

  { struct wmi_mgmt_tx_compl_event (wmi.h), 20 bytes. }
  TWmiMgmtTxComplEvent = packed record
    DescId: LongWord;
    Status: LongWord;
    PdevId: LongWord;
    PpduId: LongWord;
    AckRssi: LongWord;
  end;
  PWmiMgmtTxComplEvent = ^TWmiMgmtTxComplEvent;

  { struct wmi_scan_event (wmi.h), 28 bytes. }
  TWmiScanEvent = packed record
    EventType: LongWord;
    Reason: LongWord;
    ChannelFreq: LongWord;
    ScanReqId: LongWord;
    ScanId: LongWord;
    VdevId: LongWord;
    TsfTimestamp: LongWord;
  end;
  PWmiScanEvent = ^TWmiScanEvent;

  { struct wmi_peer_sta_kickout_event (wmi.h), 8 bytes. }
  TWmiPeerStaKickoutEvent = packed record
    PeerMacaddr: TWmiMacAddr;
  end;
  PWmiPeerStaKickoutEvent = ^TWmiPeerStaKickoutEvent;

  { struct wmi_roam_event (wmi.h), 12 bytes. }
  TWmiRoamEvent = packed record
    VdevId: LongWord;
    Reason: LongWord;
    Rssi: LongWord;
  end;
  PWmiRoamEvent = ^TWmiRoamEvent;

  { struct wmi_chan_info_event (wmi.h), 56 bytes. }
  TWmiChanInfoEvent = packed record
    ErrCode: LongWord;
    Freq: LongWord;
    CmdFlags: LongWord;
    NoiseFloor: LongWord;
    RxClearCount: LongWord;
    CycleCount: LongWord;
    ChanTxPwrRange: LongWord;
    ChanTxPwrTp: LongWord;
    RxFrameCount: LongWord;
    MyBssRxCycleCount: LongWord;
    Rx11bModeDataDuration: LongWord;
    TxFrameCnt: LongWord;
    MacClkMhz: LongWord;
    VdevId: LongWord;
  end;
  PWmiChanInfoEvent = ^TWmiChanInfoEvent;

  { struct ath11k_targ_cap (wmi.h), 68 bytes. }
  TAth11kTargCap = packed record
    PhyCapability: LongWord;
    MaxFragEntry: LongWord;
    NumRfChains: LongWord;
    HtCapInfo: LongWord;
    VhtCapInfo: LongWord;
    VhtSuppMcs: LongWord;
    HwMinTxPower: LongWord;
    HwMaxTxPower: LongWord;
    SysCapInfo: LongWord;
    MinPktSizeEnable: LongWord;
    MaxBcnIeSize: LongWord;
    MaxNumScanChannels: LongWord;
    MaxSupportedMacs: LongWord;
    WmiFwSubFeatCaps: LongWord;
    TxrxChainmask: LongWord;
    DefaultDbsHwModeIndex: LongWord;
    NumMsduDesc: LongWord;
  end;
  PAth11kTargCap = ^TAth11kTargCap;

  { struct wmi_sta_uapsd_auto_trig_param (wmi.h), 20 bytes. }
  TWmiStaUapsdAutoTrigParam = packed record
    WmmAc: LongWord;
    UserPriority: LongWord;
    ServiceInterval: LongWord;
    SuspendInterval: LongWord;
    DelayInterval: LongWord;
  end;
  PWmiStaUapsdAutoTrigParam = ^TWmiStaUapsdAutoTrigParam;

  { struct wmi_sta_uapsd_auto_trig_cmd_fixed_param (wmi.h), 16 bytes. }
  TWmiStaUapsdAutoTrigCmdFixedParam = packed record
    VdevId: LongWord;
    PeerMacaddr: TWmiMacAddr;
    NumAc: LongWord;
  end;
  PWmiStaUapsdAutoTrigCmdFixedParam = ^TWmiStaUapsdAutoTrigCmdFixedParam;

  { struct wmi_sta_uapsd_auto_trig_arg (wmi.h), 20 bytes. }
  TWmiStaUapsdAutoTrigArg = packed record
    WmmAc: LongWord;
    UserPriority: LongWord;
    ServiceInterval: LongWord;
    SuspendInterval: LongWord;
    DelayInterval: LongWord;
  end;
  PWmiStaUapsdAutoTrigArg = ^TWmiStaUapsdAutoTrigArg;

  { struct ath11k_hal_reg_cap (wmi.h), 36 bytes. }
  TAth11kHalRegCap = packed record
    EepromRd: LongWord;
    EepromRdExt: LongWord;
    Regcap1: LongWord;
    Regcap2: LongWord;
    WirelessModes: LongWord;
    Low2ghzChan: LongWord;
    High2ghzChan: LongWord;
    Low5ghzChan: LongWord;
    High5ghzChan: LongWord;
  end;
  PAth11kHalRegCap = ^TAth11kHalRegCap;

  { struct wmi_wmm_params (wmi.h), 28 bytes. }
  TWmiWmmParams = packed record
    TlvHeader: LongWord;
    Cwmin: LongWord;
    Cwmax: LongWord;
    Aifs: LongWord;
    Txoplimit: LongWord;
    Acm: LongWord;
    NoAck: LongWord;
  end;
  PWmiWmmParams = ^TWmiWmmParams;

  { struct wmi_wmm_params_arg (wmi.h), 10 bytes. }
  TWmiWmmParamsArg = packed record
    Acm: Byte;
    Aifs: Byte;
    Cwmin: Word;
    Cwmax: Word;
    Txop: Word;
    NoAck: Byte;
    Reserved9: array[0..0] of Byte;
  end;
  PWmiWmmParamsArg = ^TWmiWmmParamsArg;

  { struct wmi_vdev_set_wmm_params_cmd (wmi.h), 124 bytes. }
  TWmiVdevSetWmmParamsCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
    WmmParams: array[0..3] of TWmiWmmParams;
    WmmParamType: LongWord;
  end;
  PWmiVdevSetWmmParamsCmd = ^TWmiVdevSetWmmParamsCmd;

  { struct wmi_wmm_params_all_arg (wmi.h), 40 bytes. }
  TWmiWmmParamsAllArg = packed record
    AcBe: TWmiWmmParamsArg;
    AcBk: TWmiWmmParamsArg;
    AcVi: TWmiWmmParamsArg;
    AcVo: TWmiWmmParamsArg;
  end;
  PWmiWmmParamsAllArg = ^TWmiWmmParamsAllArg;

  { struct wmi_twt_enable_params (wmi.h), 64 bytes. }
  TWmiTwtEnableParams = packed record
    StaCongTimerMs: LongWord;
    MbssSupport: LongWord;
    DefaultSlotSize: LongWord;
    CongestionThreshSetup: LongWord;
    CongestionThreshTeardown: LongWord;
    CongestionThreshCritical: LongWord;
    InterferenceThreshTeardown: LongWord;
    InterferenceThreshSetup: LongWord;
    MinNoStaSetup: LongWord;
    MinNoStaTeardown: LongWord;
    NoOfBcastMcastSlots: LongWord;
    MinNoTwtSlots: LongWord;
    MaxNoStaTwt: LongWord;
    ModeCheckInterval: LongWord;
    AddStaSlotInterval: LongWord;
    RemoveStaSlotInterval: LongWord;
  end;
  PWmiTwtEnableParams = ^TWmiTwtEnableParams;

  { struct wmi_twt_enable_params_cmd (wmi.h), 72 bytes. }
  TWmiTwtEnableParamsCmd = packed record
    TlvHeader: LongWord;
    PdevId: LongWord;
    StaCongTimerMs: LongWord;
    MbssSupport: LongWord;
    DefaultSlotSize: LongWord;
    CongestionThreshSetup: LongWord;
    CongestionThreshTeardown: LongWord;
    CongestionThreshCritical: LongWord;
    InterferenceThreshTeardown: LongWord;
    InterferenceThreshSetup: LongWord;
    MinNoStaSetup: LongWord;
    MinNoStaTeardown: LongWord;
    NoOfBcastMcastSlots: LongWord;
    MinNoTwtSlots: LongWord;
    MaxNoStaTwt: LongWord;
    ModeCheckInterval: LongWord;
    AddStaSlotInterval: LongWord;
    RemoveStaSlotInterval: LongWord;
  end;
  PWmiTwtEnableParamsCmd = ^TWmiTwtEnableParamsCmd;

  { struct wmi_twt_disable_params_cmd (wmi.h), 8 bytes. }
  TWmiTwtDisableParamsCmd = packed record
    TlvHeader: LongWord;
    PdevId: LongWord;
  end;
  PWmiTwtDisableParamsCmd = ^TWmiTwtDisableParamsCmd;

  { struct wmi_twt_add_dialog_params_cmd (wmi.h), 40 bytes. }
  TWmiTwtAddDialogParamsCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
    PeerMacaddr: TWmiMacAddr;
    DialogId: LongWord;
    WakeIntvlUs: LongWord;
    WakeIntvlMantis: LongWord;
    WakeDuraUs: LongWord;
    SpOffsetUs: LongWord;
    Flags: LongWord;
  end;
  PWmiTwtAddDialogParamsCmd = ^TWmiTwtAddDialogParamsCmd;

  { struct wmi_twt_add_dialog_params (wmi.h), 35 bytes. }
  TWmiTwtAddDialogParams = packed record
    VdevId: LongWord;
    PeerMacaddr: array[0..5] of Byte;
    DialogId: LongWord;
    WakeIntvlUs: LongWord;
    WakeIntvlMantis: LongWord;
    WakeDuraUs: LongWord;
    SpOffsetUs: LongWord;
    TwtCmd: Byte;
    FlagBcast: Byte;
    FlagTrigger: Byte;
    FlagFlowType: Byte;
    FlagProtection: Byte;
  end;
  PWmiTwtAddDialogParams = ^TWmiTwtAddDialogParams;

  { struct wmi_twt_add_dialog_event (wmi.h), 20 bytes. }
  TWmiTwtAddDialogEvent = packed record
    VdevId: LongWord;
    PeerMacaddr: TWmiMacAddr;
    DialogId: LongWord;
    Status: LongWord;
  end;
  PWmiTwtAddDialogEvent = ^TWmiTwtAddDialogEvent;

  { struct wmi_twt_del_dialog_params (wmi.h), 14 bytes. }
  TWmiTwtDelDialogParams = packed record
    VdevId: LongWord;
    PeerMacaddr: array[0..5] of Byte;
    DialogId: LongWord;
  end;
  PWmiTwtDelDialogParams = ^TWmiTwtDelDialogParams;

  { struct wmi_twt_del_dialog_params_cmd (wmi.h), 20 bytes. }
  TWmiTwtDelDialogParamsCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
    PeerMacaddr: TWmiMacAddr;
    DialogId: LongWord;
  end;
  PWmiTwtDelDialogParamsCmd = ^TWmiTwtDelDialogParamsCmd;

  { struct wmi_twt_pause_dialog_params (wmi.h), 14 bytes. }
  TWmiTwtPauseDialogParams = packed record
    VdevId: LongWord;
    PeerMacaddr: array[0..5] of Byte;
    DialogId: LongWord;
  end;
  PWmiTwtPauseDialogParams = ^TWmiTwtPauseDialogParams;

  { struct wmi_twt_pause_dialog_params_cmd (wmi.h), 20 bytes. }
  TWmiTwtPauseDialogParamsCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
    PeerMacaddr: TWmiMacAddr;
    DialogId: LongWord;
  end;
  PWmiTwtPauseDialogParamsCmd = ^TWmiTwtPauseDialogParamsCmd;

  { struct wmi_twt_resume_dialog_params (wmi.h), 22 bytes. }
  TWmiTwtResumeDialogParams = packed record
    VdevId: LongWord;
    PeerMacaddr: array[0..5] of Byte;
    DialogId: LongWord;
    SpOffsetUs: LongWord;
    NextTwtSize: LongWord;
  end;
  PWmiTwtResumeDialogParams = ^TWmiTwtResumeDialogParams;

  { struct wmi_twt_resume_dialog_params_cmd (wmi.h), 28 bytes. }
  TWmiTwtResumeDialogParamsCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
    PeerMacaddr: TWmiMacAddr;
    DialogId: LongWord;
    SpOffsetUs: LongWord;
    NextTwtSize: LongWord;
  end;
  PWmiTwtResumeDialogParamsCmd = ^TWmiTwtResumeDialogParamsCmd;

  { struct wmi_obss_spatial_reuse_params_cmd (wmi.h), 24 bytes. }
  TWmiObssSpatialReuseParamsCmd = packed record
    TlvHeader: LongWord;
    PdevId: LongWord;
    Enable: LongWord;
    ObssMin: LongInt;
    ObssMax: LongInt;
    VdevId: LongWord;
  end;
  PWmiObssSpatialReuseParamsCmd = ^TWmiObssSpatialReuseParamsCmd;

  { struct wmi_pdev_obss_pd_bitmap_cmd (wmi.h), 16 bytes. }
  TWmiPdevObssPdBitmapCmd = packed record
    TlvHeader: LongWord;
    PdevId: LongWord;
    Bitmap: array[0..1] of LongWord;
  end;
  PWmiPdevObssPdBitmapCmd = ^TWmiPdevObssPdBitmapCmd;

  { struct wmi_obss_color_collision_cfg_params_cmd (wmi.h), 32 bytes. }
  TWmiObssColorCollisionCfgParamsCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
    Flags: LongWord;
    EvtType: LongWord;
    CurrentBssColor: LongWord;
    DetectionPeriodMs: LongWord;
    ScanPeriodMs: LongWord;
    FreeSlotExpiryTimeMs: LongWord;
  end;
  PWmiObssColorCollisionCfgParamsCmd = ^TWmiObssColorCollisionCfgParamsCmd;

  { struct wmi_bss_color_change_enable_params_cmd (wmi.h), 12 bytes. }
  TWmiBssColorChangeEnableParamsCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
    Enable: LongWord;
  end;
  PWmiBssColorChangeEnableParamsCmd = ^TWmiBssColorChangeEnableParamsCmd;

  { struct wmi_obss_color_collision_event (wmi.h), 16 bytes. }
  TWmiObssColorCollisionEvent = packed record
    VdevId: LongWord;
    EvtType: LongWord;
    ObssColorBitmap: QWord;
  end;
  PWmiObssColorCollisionEvent = ^TWmiObssColorCollisionEvent;

  { struct ath11k_wmi_pdev_lro_config_cmd (wmi.h), 80 bytes. }
  TAth11kWmiPdevLroConfigCmd = packed record
    TlvHeader: LongWord;
    LroEnable: LongWord;
    Res: LongWord;
    Th4: array[0..4] of LongWord;
    Th6: array[0..10] of LongWord;
    PdevId: LongWord;
  end;
  PAth11kWmiPdevLroConfigCmd = ^TAth11kWmiPdevLroConfigCmd;

  { struct ath11k_wmi_vdev_spectral_conf_param (wmi.h), 76 bytes. }
  TAth11kWmiVdevSpectralConfParam = packed record
    VdevId: LongWord;
    ScanCount: LongWord;
    ScanPeriod: LongWord;
    ScanPriority: LongWord;
    ScanFftSize: LongWord;
    ScanGcEna: LongWord;
    ScanRestartEna: LongWord;
    ScanNoiseFloorRef: LongWord;
    ScanInitDelay: LongWord;
    ScanNbToneThr: LongWord;
    ScanStrBinThr: LongWord;
    ScanWbRptMode: LongWord;
    ScanRssiRptMode: LongWord;
    ScanRssiThr: LongWord;
    ScanPwrFormat: LongWord;
    ScanRptMode: LongWord;
    ScanBinScale: LongWord;
    ScanDbmAdj: LongWord;
    ScanChnMask: LongWord;
  end;
  PAth11kWmiVdevSpectralConfParam = ^TAth11kWmiVdevSpectralConfParam;

  { struct ath11k_wmi_vdev_spectral_conf_cmd (wmi.h), 80 bytes. }
  TAth11kWmiVdevSpectralConfCmd = packed record
    TlvHeader: LongWord;
    Param: TAth11kWmiVdevSpectralConfParam;
  end;
  PAth11kWmiVdevSpectralConfCmd = ^TAth11kWmiVdevSpectralConfCmd;

  { struct ath11k_wmi_vdev_spectral_enable_cmd (wmi.h), 16 bytes. }
  TAth11kWmiVdevSpectralEnableCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
    TriggerCmd: LongWord;
    EnableCmd: LongWord;
  end;
  PAth11kWmiVdevSpectralEnableCmd = ^TAth11kWmiVdevSpectralEnableCmd;

  { struct ath11k_wmi_pdev_dma_ring_cfg_req_cmd (wmi.h), 52 bytes. }
  TAth11kWmiPdevDmaRingCfgReqCmd = packed record
    TlvHeader: LongWord;
    PdevId: LongWord;
    ModuleId: LongWord;
    BasePaddrLo: LongWord;
    BasePaddrHi: LongWord;
    HeadIdxPaddrLo: LongWord;
    HeadIdxPaddrHi: LongWord;
    TailIdxPaddrLo: LongWord;
    TailIdxPaddrHi: LongWord;
    NumElems: LongWord;
    BufSize: LongWord;
    NumRespPerEvent: LongWord;
    EventTimeoutMs: LongWord;
  end;
  PAth11kWmiPdevDmaRingCfgReqCmd = ^TAth11kWmiPdevDmaRingCfgReqCmd;

  { struct ath11k_wmi_dma_buf_release_fixed_param (wmi.h), 16 bytes. }
  TAth11kWmiDmaBufReleaseFixedParam = packed record
    PdevId: LongWord;
    ModuleId: LongWord;
    NumBufReleaseEntry: LongWord;
    NumMetaDataEntry: LongWord;
  end;
  PAth11kWmiDmaBufReleaseFixedParam = ^TAth11kWmiDmaBufReleaseFixedParam;

  { struct wmi_dma_buf_release_entry (wmi.h), 12 bytes. }
  TWmiDmaBufReleaseEntry = packed record
    TlvHeader: LongWord;
    PaddrLo: LongWord;
    PaddrHi: LongWord;
  end;
  PWmiDmaBufReleaseEntry = ^TWmiDmaBufReleaseEntry;

  { struct wmi_dma_buf_release_meta_data (wmi.h), 52 bytes. }
  TWmiDmaBufReleaseMetaData = packed record
    TlvHeader: LongWord;
    NoiseFloor: array[0..7] of LongInt;
    ResetDelay: LongWord;
    Freq1: LongWord;
    Freq2: LongWord;
    ChWidth: LongWord;
  end;
  PWmiDmaBufReleaseMetaData = ^TWmiDmaBufReleaseMetaData;

  { struct wmi_fils_discovery_cmd (wmi.h), 16 bytes. }
  TWmiFilsDiscoveryCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
    Interval: LongWord;
    Config: LongWord;
  end;
  PWmiFilsDiscoveryCmd = ^TWmiFilsDiscoveryCmd;

  { struct wmi_fils_discovery_tmpl_cmd (wmi.h), 12 bytes. }
  TWmiFilsDiscoveryTmplCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
    BufLen: LongWord;
  end;
  PWmiFilsDiscoveryTmplCmd = ^TWmiFilsDiscoveryTmplCmd;

  { struct wmi_probe_tmpl_cmd (wmi.h), 12 bytes. }
  TWmiProbeTmplCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
    BufLen: LongWord;
  end;
  PWmiProbeTmplCmd = ^TWmiProbeTmplCmd;

  { struct target_resource_config (wmi.h), 264 bytes. }
  TTargetResourceConfig = packed record
    NumVdevs: LongWord;
    NumPeers: LongWord;
    NumActivePeers: LongWord;
    NumOffloadPeers: LongWord;
    NumOffloadReorderBuffs: LongWord;
    NumPeerKeys: LongWord;
    NumTids: LongWord;
    AstSkidLimit: LongWord;
    TxChainMask: LongWord;
    RxChainMask: LongWord;
    RxTimeoutPri: array[0..3] of LongWord;
    RxDecapMode: LongWord;
    ScanMaxPendingReq: LongWord;
    BmissOffloadMaxVdev: LongWord;
    RoamOffloadMaxVdev: LongWord;
    RoamOffloadMaxApProfiles: LongWord;
    NumMcastGroups: LongWord;
    NumMcastTableElems: LongWord;
    Mcast2ucastMode: LongWord;
    TxDbgLogSize: LongWord;
    NumWdsEntries: LongWord;
    DmaBurstSize: LongWord;
    MacAggrDelim: LongWord;
    RxSkipDefragTimeoutDupDetectionCheck: LongWord;
    VowConfig: LongWord;
    GtkOffloadMaxVdev: LongWord;
    NumMsduDesc: LongWord;
    MaxFragEntries: LongWord;
    MaxPeerExtStats: LongWord;
    SmartAntCap: LongWord;
    BkMinfree: LongWord;
    BeMinfree: LongWord;
    ViMinfree: LongWord;
    VoMinfree: LongWord;
    RxBatchmode: LongWord;
    TtSupport: LongWord;
    Flag1: LongWord;
    IphdrPadConfig: LongWord;
    Reserved164: array[0..3] of Byte;
    NumTdlsVdevs: LongWord;
    NumTdlsConnTableEntries: LongWord;
    BeaconTxOffloadMaxVdev: LongWord;
    NumMulticastFilterEntries: LongWord;
    NumWowFilters: LongWord;
    NumKeepAlivePattern: LongWord;
    KeepAlivePatternSize: LongWord;
    MaxTdlsConcurrentSleepSta: LongWord;
    MaxTdlsConcurrentBufferSta: LongWord;
    WmiSendSeparate: LongWord;
    NumOcbVdevs: LongWord;
    NumOcbChannels: LongWord;
    NumOcbSchedules: LongWord;
    NumNsExtTuplesCfg: LongWord;
    BpfInstructionSize: LongWord;
    MaxBssidRxFilters: LongWord;
    UsePdevId: LongWord;
    PeerMapUnmapV2Support: LongWord;
    SchedParams: LongWord;
    TwtApPdevCount: LongWord;
    TwtApStaCount: LongWord;
    IsRegCcExtEventSupported: Byte;
    Reserved253: array[0..2] of Byte;
    EmaMaxVapCnt: LongWord;
    EmaMaxProfilePeriod: LongWord;
  end;
  PTargetResourceConfig = ^TTargetResourceConfig;

  { struct wmi_debug_log_config_cmd_fixed_param (wmi.h), 12 bytes. }
  TWmiDebugLogConfigCmdFixedParam = packed record
    TlvHeader: LongWord;
    DbgLogParam: LongWord;
    Value: LongWord;
  end;
  PWmiDebugLogConfigCmdFixedParam = ^TWmiDebugLogConfigCmdFixedParam;

  { struct wmi_peer_sta_ps_state_chg_event (wmi.h), 24 bytes. }
  TWmiPeerStaPsStateChgEvent = packed record
    PeerMacaddr: TWmiMacAddr;
    PeerPsState: LongWord;
    PsSupportedBitmap: LongWord;
    PeerPsValid: LongWord;
    PeerPsTimestamp: LongWord;
  end;
  PWmiPeerStaPsStateChgEvent = ^TWmiPeerStaPsStateChgEvent;

  { struct wmi_hw_data_filter_cmd (wmi.h), 16 bytes. }
  TWmiHwDataFilterCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
    Enable: LongWord;
    HwFilterBitmap: LongWord;
  end;
  PWmiHwDataFilterCmd = ^TWmiHwDataFilterCmd;

  { struct wmi_wow_ev_arg (wmi.h), 16 bytes. }
  TWmiWowEvArg = packed record
    VdevId: LongWord;
    Flag: LongWord;
    WakeReason: LongWord;
    DataLen: LongWord;
  end;
  PWmiWowEvArg = ^TWmiWowEvArg;

  { struct wmi_wow_add_del_event_cmd (wmi.h), 16 bytes. }
  TWmiWowAddDelEventCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
    IsAdd: LongWord;
    EventBitmap: LongWord;
  end;
  PWmiWowAddDelEventCmd = ^TWmiWowAddDelEventCmd;

  { struct wmi_wow_enable_cmd (wmi.h), 16 bytes. }
  TWmiWowEnableCmd = packed record
    TlvHeader: LongWord;
    Enable: LongWord;
    PauseIfaceConfig: LongWord;
    Flags: LongWord;
  end;
  PWmiWowEnableCmd = ^TWmiWowEnableCmd;

  { struct wmi_wow_host_wakeup_ind (wmi.h), 8 bytes. }
  TWmiWowHostWakeupInd = packed record
    TlvHeader: LongWord;
    Reserved: LongWord;
  end;
  PWmiWowHostWakeupInd = ^TWmiWowHostWakeupInd;

  { struct wmi_tlv_wow_event_info (wmi.h), 16 bytes. }
  TWmiTlvWowEventInfo = packed record
    VdevId: LongWord;
    Flag: LongWord;
    WakeReason: LongWord;
    DataLen: LongWord;
  end;
  PWmiTlvWowEventInfo = ^TWmiTlvWowEventInfo;

  { struct wmi_wow_bitmap_pattern (wmi.h), 316 bytes. }
  TWmiWowBitmapPattern = packed record
    TlvHeader: LongWord;
    Patternbuf: array[0..147] of Byte;
    Bitmaskbuf: array[0..147] of Byte;
    PatternOffset: LongWord;
    PatternLen: LongWord;
    BitmaskLen: LongWord;
    PatternId: LongWord;
  end;
  PWmiWowBitmapPattern = ^TWmiWowBitmapPattern;

  { struct wmi_wow_add_pattern_cmd (wmi.h), 16 bytes. }
  TWmiWowAddPatternCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
    PatternId: LongWord;
    PatternType: LongWord;
  end;
  PWmiWowAddPatternCmd = ^TWmiWowAddPatternCmd;

  { struct wmi_wow_del_pattern_cmd (wmi.h), 16 bytes. }
  TWmiWowDelPatternCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
    PatternId: LongWord;
    PatternType: LongWord;
  end;
  PWmiWowDelPatternCmd = ^TWmiWowDelPatternCmd;

  { struct wmi_nlo_ssid_param (wmi.h), 40 bytes. }
  TWmiNloSsidParam = packed record
    Valid: LongWord;
    Ssid: TWmiSsid;
  end;
  PWmiNloSsidParam = ^TWmiNloSsidParam;

  { struct wmi_nlo_enc_param (wmi.h), 8 bytes. }
  TWmiNloEncParam = packed record
    Valid: LongWord;
    EncType: LongWord;
  end;
  PWmiNloEncParam = ^TWmiNloEncParam;

  { struct wmi_nlo_auth_param (wmi.h), 8 bytes. }
  TWmiNloAuthParam = packed record
    Valid: LongWord;
    AuthType: LongWord;
  end;
  PWmiNloAuthParam = ^TWmiNloAuthParam;

  { struct wmi_nlo_bcast_nw_param (wmi.h), 8 bytes. }
  TWmiNloBcastNwParam = packed record
    Valid: LongWord;
    BcastNwType: LongWord;
  end;
  PWmiNloBcastNwParam = ^TWmiNloBcastNwParam;

  { struct wmi_nlo_rssi_param (wmi.h), 8 bytes. }
  TWmiNloRssiParam = packed record
    Valid: LongWord;
    Rssi: LongInt;
  end;
  PWmiNloRssiParam = ^TWmiNloRssiParam;

  { struct nlo_configured_parameters (wmi.h), 76 bytes. }
  TNloConfiguredParameters = packed record
    TlvHeader: LongWord;
    Ssid: TWmiNloSsidParam;
    EncType: TWmiNloEncParam;
    AuthType: TWmiNloAuthParam;
    RssiCond: TWmiNloRssiParam;
    BcastNwType: TWmiNloBcastNwParam;
  end;
  PNloConfiguredParameters = ^TNloConfiguredParameters;

  { struct wmi_network_type (wmi.h), 176 bytes. }
  TWmiNetworkType = packed record
    Ssid: TWmiSsid;
    Authentication: LongWord;
    Encryption: LongWord;
    BcastNwType: LongWord;
    ChannelCount: Byte;
    Reserved49: array[0..0] of Byte;
    Channels: array[0..59] of Word;
    Reserved170: array[0..1] of Byte;
    RssiThreshold: LongInt;
  end;
  PWmiNetworkType = ^TWmiNetworkType;

  { struct wmi_pno_scan_req (wmi.h), 2868 bytes. }
  TWmiPnoScanReq = packed record
    Enable: Byte;
    VdevId: Byte;
    UcNetworksCount: Byte;
    Reserved3: array[0..0] of Byte;
    ANetworks: array[0..15] of TWmiNetworkType;
    FastScanPeriod: LongWord;
    SlowScanPeriod: LongWord;
    FastScanMaxCycles: Byte;
    DoPassiveScan: Boolean;
    Reserved2830: array[0..1] of Byte;
    DelayStartTime: LongWord;
    ActiveMinTime: LongWord;
    ActiveMaxTime: LongWord;
    PassiveMinTime: LongWord;
    PassiveMaxTime: LongWord;
    EnablePnoScanRandomization: LongWord;
    MacAddr: array[0..5] of Byte;
    MacAddrMask: array[0..5] of Byte;
  end;
  PWmiPnoScanReq = ^TWmiPnoScanReq;

  { struct wmi_wow_nlo_config_cmd (wmi.h), 116 bytes. }
  TWmiWowNloConfigCmd = packed record
    TlvHeader: LongWord;
    Flags: LongWord;
    VdevId: LongWord;
    FastScanMaxCycles: LongWord;
    ActiveDwellTime: LongWord;
    PassiveDwellTime: LongWord;
    ProbeBundleSize: LongWord;
    RestTime: LongWord;
    MaxRestTime: LongWord;
    ScanBackoffMultiplier: LongWord;
    FastScanPeriod: LongWord;
    SlowScanPeriod: LongWord;
    NoOfSsids: LongWord;
    NumOfChannels: LongWord;
    DelayStartTime: LongWord;
    MacAddr: TWmiMacAddr;
    MacMask: TWmiMacAddr;
    IeBitmap: array[0..7] of LongWord;
    NumVendorOui: LongWord;
    NumCnloBandPref: LongWord;
  end;
  PWmiWowNloConfigCmd = ^TWmiWowNloConfigCmd;

  { struct wmi_arp_offload_tuple (wmi.h), 24 bytes. }
  TWmiArpOffloadTuple = packed record
    TlvHeader: LongWord;
    Flags: LongWord;
    TargetIpaddr: array[0..3] of Byte;
    RemoteIpaddr: array[0..3] of Byte;
    TargetMac: TWmiMacAddr;
  end;
  PWmiArpOffloadTuple = ^TWmiArpOffloadTuple;

  { struct wmi_ns_offload_tuple (wmi.h), 80 bytes. }
  TWmiNsOffloadTuple = packed record
    TlvHeader: LongWord;
    Flags: LongWord;
    TargetIpaddr: array[0..31] of Byte;
    SolicitationIpaddr: array[0..15] of Byte;
    RemoteIpaddr: array[0..15] of Byte;
    TargetMac: TWmiMacAddr;
  end;
  PWmiNsOffloadTuple = ^TWmiNsOffloadTuple;

  { struct wmi_set_arp_ns_offload_cmd (wmi.h), 16 bytes. }
  TWmiSetArpNsOffloadCmd = packed record
    TlvHeader: LongWord;
    Flags: LongWord;
    VdevId: LongWord;
    NumNsExtTuples: LongWord;
  end;
  PWmiSetArpNsOffloadCmd = ^TWmiSetArpNsOffloadCmd;

  { struct wmi_replayc_cnt (wmi.h), 8 bytes. }
  TWmiReplaycCnt = packed record
    Counter: array[0..7] of Byte;
  end;
  PWmiReplaycCnt = ^TWmiReplaycCnt;

  { struct wmi_gtk_offload_status_event (wmi.h), 102 bytes. }
  TWmiGtkOffloadStatusEvent = packed record
    VdevId: LongWord;
    Flags: LongWord;
    RefreshCnt: LongWord;
    ReplayCtr: TWmiReplaycCnt;
    IgtkKeyIndex: Byte;
    IgtkKeyLength: Byte;
    IgtkKeyRsc: array[0..5] of Byte;
    IgtkKey: array[0..31] of Byte;
    GtkKeyIndex: Byte;
    GtkKeyLength: Byte;
    GtkKeyRsc: array[0..7] of Byte;
    GtkKey: array[0..31] of Byte;
  end;
  PWmiGtkOffloadStatusEvent = ^TWmiGtkOffloadStatusEvent;

  { struct wmi_gtk_rekey_offload_cmd (wmi.h), 52 bytes. }
  TWmiGtkRekeyOffloadCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
    Flags: LongWord;
    Kek: array[0..15] of Byte;
    Kck: array[0..15] of Byte;
    ReplayCtr: array[0..7] of Byte;
  end;
  PWmiGtkRekeyOffloadCmd = ^TWmiGtkRekeyOffloadCmd;

  { struct wmi_pdev_set_sar_table_cmd (wmi.h), 16 bytes. }
  TWmiPdevSetSarTableCmd = packed record
    TlvHeader: LongWord;
    PdevId: LongWord;
    SarLen: LongWord;
    RsvdLen: LongWord;
  end;
  PWmiPdevSetSarTableCmd = ^TWmiPdevSetSarTableCmd;

  { struct wmi_pdev_set_geo_table_cmd (wmi.h), 12 bytes. }
  TWmiPdevSetGeoTableCmd = packed record
    TlvHeader: LongWord;
    PdevId: LongWord;
    RsvdLen: LongWord;
  end;
  PWmiPdevSetGeoTableCmd = ^TWmiPdevSetGeoTableCmd;

  { struct wmi_sta_keepalive_cmd (wmi.h), 20 bytes. }
  TWmiStaKeepaliveCmd = packed record
    TlvHeader: LongWord;
    VdevId: LongWord;
    Enabled: LongWord;
    Method: LongWord;
    Interval: LongWord;
  end;
  PWmiStaKeepaliveCmd = ^TWmiStaKeepaliveCmd;

  { struct wmi_sta_keepalive_arp_resp (wmi.h), 20 bytes. }
  TWmiStaKeepaliveArpResp = packed record
    TlvHeader: LongWord;
    SrcIp4Addr: LongWord;
    DestIp4Addr: LongWord;
    DestMacAddr: TWmiMacAddr;
  end;
  PWmiStaKeepaliveArpResp = ^TWmiStaKeepaliveArpResp;

  { struct wmi_sta_keepalive_arg (wmi.h), 32 bytes. }
  TWmiStaKeepaliveArg = packed record
    VdevId: LongWord;
    Enabled: LongWord;
    Method: LongWord;
    Interval: LongWord;
    SrcIp4Addr: LongWord;
    DestIp4Addr: LongWord;
    DestMacAddr: array[0..5] of Byte;
    Reserved30: array[0..1] of Byte;
  end;
  PWmiStaKeepaliveArg = ^TWmiStaKeepaliveArg;

const
  { wmi_tlv_policies[].min_len, by tag (0: no least length). }
  Ath11kWmiTlvMinimumLengths: array[0..938] of Word = (
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    128, 0, 0, 52, 28, 0, 56, 0, 40, 4, 24, 8, 68, 0, 0, 0,
    12, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 68, 44, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 8, 4,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 8,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 20, 0, 0, 0, 0, 76, 0, 0, 0,
    0, 0, 12, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 4, 12, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 8, 0, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 20,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 56, 0, 0, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 12, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 52, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 12, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 16, 0, 0, 0, 0, 0, 0, 0, 0, 0, 20, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 8, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 312);

implementation

end.
