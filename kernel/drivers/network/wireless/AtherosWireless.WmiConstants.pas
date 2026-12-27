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

  Translated in part from Linux's ath10k driver
  (drivers/net/wireless/ath/ath10k), licensed ISC:

  Copyright (c) 2005-2011 Atheros Communications Inc.
  Copyright (c) 2011-2017 Qualcomm Atheros, Inc.
  Copyright (c) 2018-2019, The Linux Foundation. All rights reserved.
  Copyright (c) Qualcomm Technologies, Inc. and/or its subsidiaries.

  Permission to use, copy, modify, and/or distribute this software for any
  purpose with or without fee is hereby granted, provided that the above
  copyright notice and this permission notice appear in all copies.

  THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES
  WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF
  MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR
  ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES
  WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN
  ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF
  OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.
}

{
  The WMI-TLV interface's numbers (wmi-tlv.h, wmi.h) that the station
  uses: command and event IDs, TLV tags, the parameters of the pdev,
  vdev, peer and station power save, the peer flags and the services as
  wmi_tlv_svc_map numbers them, the scan and channel flags, PHY modes.
  Every value was read from Linux 7.3.7's headers.
}
unit AtherosWireless.WmiConstants;

{$mode objfpc}

interface

type
  TWmiAddressBytes = array[0..5] of Byte;

const
  { Commands (WMI_TLV_*_CMDID). }
  WmiInitCommand = $1;
  WmiStartScanCommand = $3001;
  WmiStopScanCommand = $3002;
  WmiScanChannelListCommand = $3003;
  WmiScanProbeRequestOuiCommand = $3006;
  WmiPdevSetRegulatoryDomainCommand = $4001;
  WmiPdevSetParameterCommand = $4003;
  WmiVdevCreateCommand = $5001;
  WmiVdevDeleteCommand = $5002;
  WmiVdevStartCommand = $5003;
  WmiVdevUpCommand = $5005;
  WmiVdevStopCommand = $5006;
  WmiVdevDownCommand = $5007;
  WmiVdevSetParameterCommand = $5008;
  WmiVdevInstallKeyCommand = $5009;
  WmiVdevSetWmmCommand = $500D;
  WmiPeerCreateCommand = $6001;
  WmiPeerDeleteCommand = $6002;
  WmiPeerFlushTidsCommand = $6003;
  WmiPeerSetParameterCommand = $6004;
  WmiPeerAssociateCommand = $6005;
  WmiStaPowerSaveModeCommand = $9001;
  WmiStaPowerSaveParameterCommand = $9002;
  WmiPdevSuspendCommand = $11001;
  WmiPdevResumeCommand = $11002;
  WmiStaUapsdAutoTriggerCommand = $1C004;
  WmiStaKeepAliveCommand = $1C005;
  WmiAdaptiveOcsCommand = $21001;
  WmiPdevSetQuietModeCommand = $400A;
  WmiEchoCommand = $1D001;

  { Events (WMI_TLV_*_EVENTID). }
  WmiServiceReadyEvent = $1;
  WmiReadyEvent = $2;
  WmiServiceAvailableEvent = $3;
  WmiScanEvent = $3001;
  WmiPdevTpcConfigEvent = $4001;
  WmiChannelInfoEvent = $4002;
  WmiTransmitPauseEvent = $4005;
  WmiPdevTemperatureEvent = $4008;
  WmiVdevStartResponseEvent = $5001;
  WmiVdevStoppedEvent = $5002;
  WmiVdevInstallKeyCompleteEvent = $5003;
  WmiVdevDeleteResponseEvent = $5006;
  WmiPeerStaKickoutEvent = $6001;
  WmiPeerDeleteResponseEvent = $6007;
  WmiManagementReceiveEvent = $7001;
  WmiOffloadBeaconStatusEvent = $7004;
  WmiManagementTransmitCompletionEvent = $7006;
  WmiManagementTransmitBundleEvent = $7007;
  WmiRoamEvent = $B001;
  WmiEchoEvent = $1D001;
  WmiDebugMessageEvent = $1D003;
  WmiUpdateStatisticsEvent = $1D004;
  WmiPdevQvitEvent = $1D007;
  WmiRfkillStateChangeEvent = $1E004;

  { TLV tags (WMI_TLV_TAG_*). }
  TagArrayUint32 = $10;
  TagArrayByte = $11;
  TagArrayStruct = $12;
  TagArrayFixedStruct = $13;
  TagServiceReady = $20;
  TagHalRegulatoryCapabilities = $21;
  TagHostMemoryRequest = $22;
  TagReady = $23;
  TagScanEvent = $24;
  TagChannelInfoEvent = $26;
  TagVdevStartResponse = $28;
  TagVdevStopped = $29;
  TagVdevInstallKeyComplete = $2A;
  TagPeerStaKickout = $2B;
  TagManagementReceiveHeader = $2C;
  TagRoamEvent = $30;
  TagEchoEvent = $36;
  TagInitCommand = $4A;
  TagResourceConfig = $4B;
  TagHostMemoryChunk = $4C;
  TagStartScan = $4D;
  TagStopScan = $4E;
  TagScanChannelList = $4F;
  TagChannel = $50;
  TagPdevSetRegulatoryDomain = $51;
  TagPdevSetParameter = $52;
  TagWmmParameters = $54;
  TagVdevCreate = $56;
  TagVdevDelete = $57;
  TagVdevStartRequest = $58;
  TagVdevUp = $5C;
  TagVdevStop = $5D;
  TagVdevDown = $5E;
  TagVdevSetParameter = $5F;
  TagVdevInstallKey = $60;
  TagPeerCreate = $61;
  TagPeerDelete = $62;
  TagPeerFlushTids = $63;
  TagPeerSetParameter = $64;
  TagPeerAssociate = $65;
  TagVhtRateSet = $66;
  TagStaPowerSaveMode = $6C;
  TagStaPowerSaveParameter = $6D;
  TagPdevSuspend = $73;
  TagPdevResume = $74;
  TagStaUapsdAutoTrigger = $79;
  TagStaUapsdAutoTriggerParameter = $7A;
  TagStaKeepAlive = $7F;
  TagStaKeepAliveArpResponse = $80;
  TagEchoCommand = $95;
  TagVdevSetWmm = $C7;
  TagAdaptiveOcs = $CF;
  TagPdevSetQuiet = $55;
  TagTransmitPauseEvent = $E6;
  TagRfkillEvent = $E7;
  TagScanProbeRequestOui = $15D;
  TagManagementTransmitCompletion = $1A7;
  TagServiceAvailable = $22F;

  { The ABI (WMI_TLV_ABI_VER*). }
  WmiAbiVersion0 = $01000000;
  WmiAbiVersion1 = 53;
  WmiAbiNamespace0 = $5F414351;
  WmiAbiNamespace1 = $00004C4D;
  WmiAbiNamespace2 = $00000000;
  WmiAbiNamespace3 = $00000000;

  { Services (WMI_TLV_SERVICE_*; bit numbers). }
  ServiceStaUapsdBasicAutoTrigger = $1B;
  ServiceStaUapsdVariableAutoTrigger = $1C;
  ServiceStaKeepAlive = $1D;
  ServiceBurst = $25;
  ServiceAdaptiveOcs = $27;
  ServiceRxFullReorder = $41;
  ServiceManagementTransmitWmi = $4C;
  ServiceCoexistenceGpio = $55;
  ServiceSyncDeleteCommands = $5C;
  ServicePeerStatsInfo = $74;
  ServiceThermalThrottling = $8C;
  ServiceSpoofMacSupport = $9B;
  ServicePeerTidConfigs = $9C;
  ServiceTransmitDataAckRssi = $AE;
  ServiceSupportExtendedAddress = $B3;
  WmiMaximumService = $80;
  WmiMaximumExtendedService = 256;

  { pdev parameters (wmi_tlv_pdev_param_map). }
  PdevTransmitPowerLimit2Ghz = $3;
  PdevTransmitPowerLimit5Ghz = $4;
  PdevDynamicBandwidth = $A;
  PdevPmfQos = $22;
  PdevArpAccessCategoryOverride = $23;
  PdevAniEnable = $25;
  PdevIdlePowerSaveConfig = $2C;
  PdevBurstEnable = $30;
  PdevPeerStatsInfoEnable = $8B;
  PdevTransmitChainMask = $1;
  PdevReceiveChainMask = $2;
  PdevPeerStatsUpdatePeriod = $20;

  { vdev parameters (wmi_tlv_vdev_param_map). }
  VdevRtsThreshold = $1;
  VdevBeaconInterval = $3;
  VdevSlotTime = $7;
  VdevPreamble = $8;
  VdevDtimPeriod = $D;
  VdevEnableRtsCts = $2C;
  VdevTransmitBeamforming = $2D;
  VdevSpatialStreams = $22;
  VdevTransmitEncapsulation = $30;
  { ATH10K_HW_TXRX_NATIVE_WIFI. }
  EncapsulationNativeWifi = 1;
  VdevSlotTimeShort = 2;
  VdevSlotTimeLong = 1;
  VdevPreambleShort = 2;
  VdevPreambleLong = 1;
  TransmitBeamformingSuBeamformee = $1;
  TransmitBeamformingMuBeamformee = $2;
  TransmitBeamformingSuBeamformer = $4;
  TransmitBeamformingMuBeamformer = $8;

  { peer parameters (wmi_tlv_peer_param_map). }
  PeerSmpsState = $1;
  PeerAuthorize = $3;
  PeerChannelWidth = $4;
  PeerNss = $5;
  PeerDummyVariable = $FF;
  PeerSmpsStatic = 1;
  PeerSmpsDynamic = 2;
  PeerSmpsNone = 0;

  { Peer flags (wmi_tlv_peer_flags_map). }
  PeerFlagAuthenticated = $1;
  PeerFlagQos = $2;
  PeerFlagNeedPtk4Way = $4;
  PeerFlagNeedGtk2Way = $10;
  PeerFlagApsd = $800;
  PeerFlagHt = $1000;
  PeerFlag40Mhz = $2000;
  PeerFlagStbc = $8000;
  PeerFlagLdpc = $10000;
  PeerFlagDynamicMimoPowerSave = $20000;
  PeerFlagStaticMimoPowerSave = $40000;
  PeerFlagSpatialMultiplexing = $200000;
  PeerFlagVht = $2000000;
  PeerFlag80Mhz = $4000000;
  PeerFlagPmf = $8000000;
  PeerFlag160Mhz = $20000000;

  { Rate capabilities (WMI_RC_*). }
  RateCapabilityDualStream = $1;
  RateCapability40Mhz = $2;
  RateCapabilityShortGuard = $4;
  RateCapabilityHt = $8;
  RateCapabilityTransmitStbc = $20;
  RateCapabilityReceiveStbcShift = 6;
  RateCapabilityTripleStream = $200;
  RateCapabilityUapsd = $400;

  { Station power save (WMI_STA_PS_*). }
  StaPowerSaveReceiveWakePolicy = 0;
  StaPowerSaveTransmitWakeThreshold = 1;
  StaPowerSavePsPollCount = 2;
  StaPowerSaveInactivityTime = 3;
  StaPowerSaveUapsd = 4;
  { WMI_STA_UAPSD_MAX_INTERVAL_MSEC (UINT_MAX). }
  UapsdMaximumInterval = $FFFFFFFF;
  StaPowerSaveReceiveWakePolicyWake = 0;
  StaPowerSaveTransmitWakeThresholdNever = 0;
  StaPowerSaveTransmitWakeThresholdAlways = 1;
  StaPowerSavePsPollCountNoMaximum = 0;
  StaPowerSavePsPollCountUapsd = 3;
  StaPowerSaveModeDisabled = 0;
  StaPowerSaveModeEnabled = 1;
  StaKeepAliveMethodNullFrame = 1;
  StaKeepAliveIntervalDisable = 0;

  { vdevs and peers. }
  VdevTypeStation = 2;
  VdevSubtypeNone = 0;
  PeerTypeDefault = 0;
  VdevStartHiddenSsid = $1;
  VdevStartPmfEnabled = $2;

  { Keys (WMI_KEY_*, wmi_tlv_cipher_suites). }
  KeyPairwise = $0;
  KeyGroup = $1;
  KeyTransmitUsage = $2;
  CipherNone = 0;
  CipherWep = 1;
  CipherTkip = 2;
  CipherAesCcm = 4;
  CipherAesGcm = 9;
  MaximumKeyIndex = 3;

  { Scans. }
  ScanEventStarted = $1;
  ScanEventCompleted = $2;
  ScanEventBssChannel = $4;
  ScanEventForeignChannel = $8;
  ScanEventDequeued = $10;
  ScanEventPreempted = $20;
  ScanEventStartFailed = $40;
  ScanEventRestarted = $80;
  ScanEventForeignChannelExit = $100;
  ScanReasonCompleted = 0;
  ScanReasonCancelled = 1;
  ScanFlagPassive = $1;
  ScanFlagChannelStatisticsEvent = $10;
  ScanFlagFilterProbeRequest = $20;
  ScanFlagSpoofedMac = $1000;
  ScanPriorityLow = 1;
  ScanStopOne = 0;
  HostScanRequestIdPrefix = $A000;
  HostScanRequestorIdPrefix = $A000;
  { ATH10K_SCAN_ID. }
  AtherosScanId = 0;

  { Channels (WMI_CHAN_FLAG_*). }
  ChannelFlagHt40Plus = $40;
  ChannelFlagPassive = $80;
  ChannelFlagAdhocAllowed = $100;
  ChannelFlagDfs = $400;
  ChannelFlagAllowHt = $800;
  ChannelFlagAllowVht = $1000;

  { PHY modes (enum wmi_phy_mode). }
  Mode11A = 0;
  Mode11G = 1;
  Mode11B = 2;
  Mode11NaHt20 = 4;
  Mode11NgHt20 = 5;
  Mode11NaHt40 = 6;
  Mode11NgHt40 = 7;
  Mode11AcVht20 = 8;
  Mode11AcVht40 = 9;
  Mode11AcVht80 = 10;
  Mode11AcVht160 = 15;
  ModeUnknown = 16;

  { Events' values. }
  RoamReasonBeaconMiss = 2;
  ReceiveStatusCrcError = $01;
  ReceiveStatusDecryptError = $08;
  ReceiveStatusMicError = $10;
  ReceiveStatusKeyCacheMiss = $20;
  VdevResponseStart = 0;
  { The echo barrier value of ath10k_wmi_barrier. }
  WmiBarrierEchoValue = $0BA991E9;

  { Resource config flags. }
  ResourceFlagManagementBundleCompletion = $200;
  ResourceFlagTransmitAckRssi = $40000;
  SystemCapabilityRfkill = $2;
  { WHAL_WLAN_11A_CAPABILITY, WHAL_WLAN_11G_CAPABILITY. }
  PhyCapability11A = $1;
  PhyCapability11G = $2;
  { WMI_TLV_PDEV_PARAM_HW_RFKILL_CONFIG and _RFKILL_ENABLE; qca6174_values'
    rfkill pin 16, cfg 0, on level 1 (WMI_TLV_RFKILL_CFG_*); the radio
    states. }
  PdevHardwareRfkillConfig = $31;
  PdevRfkillEnable = $2E;
  RfkillConfiguration = (1 shl 6) or 16 or (0 shl 7);
  RfkillEnableRadioOn = 0;
  RfkillEnableRadioOff = 1;
  RfkillRadioStateOn = 2;
  WmiManagementReceiveRssiCount = 4;

  { HT and VHT capability bits from service ready (WMI_HT_CAP_*,
    WMI_VHT_CAP_*). }
  WmiHtEnabled = $0001;
  WmiHtHt20ShortGuard = $0002;
  WmiHtDynamicSmps = $0004;
  WmiHtTransmitStbc = $0008;
  WmiHtReceiveStbc = $0030;
  WmiHtReceiveStbcShift = 4;
  WmiHtLdpc = $0040;
  WmiHtLsigTxopProtection = $0080;
  WmiHtHt40ShortGuard = $0800;
  WmiHtReceiveLdpc = $1000;
  WmiHtTransmitLdpc = $2000;
  WmiVhtMaximumMpduMask = $00000003;

  { The TLV target's limits (TARGET_TLV_*, hw_params). }
  TargetVdevs = 4;
  TargetPeers = 33;
  TargetTids = 66;
  TargetTdlsVdevs = 1;
  TargetMsduDescriptors = 1056;
  TargetWowPatterns = 22;
  TargetAstSkidLimit = $10;
  TargetWdsEntries = $20;
  TargetDecapNativeWifi = 1;

implementation

end.
