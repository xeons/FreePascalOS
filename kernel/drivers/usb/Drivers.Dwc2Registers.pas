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
  The registers of Synopsys DesignWare HS OTG controllers (DWC2) that a
  host uses, with Linux 7.3.7's drivers/usb/dwc2/hw.h values (the
  device mode's endpoint registers are left out: this is a host
  driver), and core.h's release numbers and scheduling constants.

  Plain constants, no code: Drivers.Dwc2Params, Drivers.Dwc2Schedule,
  Drivers.Dwc2Channels (host tested) and Drivers.Dwc2 use them.
}
unit Drivers.Dwc2Registers;

{$mode objfpc}

interface

const
  { --- Core global registers --- }
  Dwc2OtgControl = $000;              { GOTGCTL }
  OtgControlEusb2DisconnectSupport = LongWord(1) shl 28;
  OtgControlChirpEnable = LongWord(1) shl 27;
  OtgControlCurrentModeHost = LongWord(1) shl 21;
  OtgControlOtgVersion = LongWord(1) shl 20;
  OtgControlBSessionValid = LongWord(1) shl 19;
  OtgControlASessionValid = LongWord(1) shl 18;
  OtgControlDebounceShort = LongWord(1) shl 17;
  OtgControlConnectorIdB = LongWord(1) shl 16;
  OtgControlDebounceFilterBypass = LongWord(1) shl 15;
  OtgControlDeviceHnpEnable = LongWord(1) shl 11;
  OtgControlHostSetHnpEnable = LongWord(1) shl 10;
  OtgControlHnpRequest = LongWord(1) shl 9;
  OtgControlHostNegotiationSuccess = LongWord(1) shl 8;
  OtgControlBValidOverrideValue = LongWord(1) shl 7;
  OtgControlBValidOverrideEnable = LongWord(1) shl 6;
  OtgControlAValidOverrideValue = LongWord(1) shl 5;
  OtgControlAValidOverrideEnable = LongWord(1) shl 4;
  OtgControlVbusValidOverrideValue = LongWord(1) shl 3;
  OtgControlVbusValidOverrideEnable = LongWord(1) shl 2;
  OtgControlSessionRequest = LongWord(1) shl 1;
  OtgControlSessionRequestSuccess = LongWord(1) shl 0;

  Dwc2OtgInterrupt = $004;            { GOTGINT }
  OtgInterruptDebounceDone = LongWord(1) shl 19;
  OtgInterruptADeviceTimeoutChange = LongWord(1) shl 18;
  OtgInterruptHostNegotiationDetected = LongWord(1) shl 17;
  OtgInterruptHostNegotiationChange = LongWord(1) shl 9;
  OtgInterruptSessionRequestChange = LongWord(1) shl 8;
  OtgInterruptSessionEndDetected = LongWord(1) shl 2;

  Dwc2AhbConfig = $008;               { GAHBCFG }
  AhbConfigSingle = LongWord(1) shl 23;
  AhbConfigNotifyAllDmaWrites = LongWord(1) shl 22;
  AhbConfigRemoteMemorySupport = LongWord(1) shl 21;
  AhbConfigPeriodicTxFifoEmptyLevel = LongWord(1) shl 8;
  AhbConfigNonPeriodicTxFifoEmptyLevel = LongWord(1) shl 7;
  AhbConfigDmaEnable = LongWord(1) shl 5;
  AhbConfigBurstLengthMask = LongWord($F) shl 1;
  AhbConfigBurstLengthShift = 1;
  AhbBurstSingle = 0;
  AhbBurstIncr = 1;
  AhbBurstIncr4 = 3;
  AhbBurstIncr8 = 5;
  AhbBurstIncr16 = 7;
  AhbConfigGlobalInterruptEnable = LongWord(1) shl 0;
  { GAHBCFG_CTRL_MASK: the bits a platform's ahbcfg does not replace. }
  AhbConfigControlMask = AhbConfigPeriodicTxFifoEmptyLevel or AhbConfigNonPeriodicTxFifoEmptyLevel or
    AhbConfigDmaEnable or AhbConfigGlobalInterruptEnable;

  Dwc2UsbConfig = $00C;               { GUSBCFG }
  UsbConfigForceDeviceMode = LongWord(1) shl 30;
  UsbConfigForceHostMode = LongWord(1) shl 29;
  UsbConfigTxEndDelay = LongWord(1) shl 28;
  UsbConfigIcTrafficPullRemove = LongWord(1) shl 27;
  UsbConfigIcUsbCapable = LongWord(1) shl 26;
  UsbConfigUlpiInterfaceProtectDisable = LongWord(1) shl 25;
  UsbConfigIndicatorPassThrough = LongWord(1) shl 24;
  UsbConfigIndicatorComplement = LongWord(1) shl 23;
  UsbConfigTermSelectDlinePulse = LongWord(1) shl 22;
  UsbConfigUlpiInternalVbusIndicator = LongWord(1) shl 21;
  UsbConfigUlpiExternalVbusDrive = LongWord(1) shl 20;
  UsbConfigUlpiClockSuspendM = LongWord(1) shl 19;
  UsbConfigUlpiAutoResume = LongWord(1) shl 18;
  UsbConfigUlpiFsLs = LongWord(1) shl 17;
  UsbConfigOtgUtmiFsSelect = LongWord(1) shl 16;
  UsbConfigPhyLowPowerClockSelect = LongWord(1) shl 15;
  UsbConfigTurnaroundTimeMask = LongWord($F) shl 10;
  UsbConfigTurnaroundTimeShift = 10;
  UsbConfigHnpCapable = LongWord(1) shl 9;
  UsbConfigSrpCapable = LongWord(1) shl 8;
  UsbConfigDdrSelect = LongWord(1) shl 7;
  UsbConfigPhySelect = LongWord(1) shl 6;
  UsbConfigFsInterface = LongWord(1) shl 5;
  UsbConfigUlpiUtmiSelect = LongWord(1) shl 4;
  UsbConfigPhyInterface16 = LongWord(1) shl 3;
  UsbConfigTimeoutCalibrationMask = LongWord($7);
  UsbConfigTimeoutCalibrationLimit = 7;

  Dwc2ResetControl = $010;            { GRSTCTL }
  ResetControlAhbIdle = LongWord(1) shl 31;
  ResetControlDmaRequest = LongWord(1) shl 30;
  ResetControlSoftResetDone = LongWord(1) shl 29;
  ResetControlClockSwitchTimerMask = LongWord($7) shl 11;
  ResetControlClockSwitchTimerShift = 11;
  ClockSwitchTimer19 = 0;
  ClockSwitchTimer15 = 1;
  ClockSwitchTimer147 = 2;
  ClockSwitchTimer50 = 3;
  ClockSwitchTimer100 = 4;
  ClockSwitchTimer125 = 5;
  ClockSwitchTimer200 = 6;
  ClockSwitchTimerDisabled = 7;
  ResetControlTxFifoNumberMask = LongWord($1F) shl 6;
  ResetControlTxFifoNumberShift = 6;
  ResetControlTxFifoFlush = LongWord(1) shl 5;
  ResetControlRxFifoFlush = LongWord(1) shl 4;
  ResetControlInTokenQueueFlush = LongWord(1) shl 3;
  ResetControlFrameCounterReset = LongWord(1) shl 2;
  ResetControlHclkSoftReset = LongWord(1) shl 1;
  ResetControlCoreSoftReset = LongWord(1) shl 0;
  { dwc2_flush_tx_fifo's number for every TX FIFO. }
  AllTxFifos = $10;

  Dwc2InterruptStatus = $014;         { GINTSTS }
  Dwc2InterruptMask = $018;           { GINTMSK }
  InterruptWakeup = LongWord(1) shl 31;
  InterruptSessionRequest = LongWord(1) shl 30;
  InterruptDisconnect = LongWord(1) shl 29;
  InterruptConnectorIdChange = LongWord(1) shl 28;
  InterruptLpmTransactionReceived = LongWord(1) shl 27;
  InterruptPeriodicTxFifoEmpty = LongWord(1) shl 26;
  InterruptHostChannel = LongWord(1) shl 25;
  InterruptPort = LongWord(1) shl 24;
  InterruptResetDetected = LongWord(1) shl 23;
  InterruptFetchSuspended = LongWord(1) shl 22;
  InterruptIncompletePeriodic = LongWord(1) shl 21;
  InterruptIncompleteIsochronousIn = LongWord(1) shl 20;
  InterruptRestoreDone = LongWord(1) shl 16;
  InterruptEndOfPeriodicFrame = LongWord(1) shl 15;
  InterruptUsbSuspend = LongWord(1) shl 11;
  InterruptEarlySuspend = LongWord(1) shl 10;
  InterruptI2c = LongWord(1) shl 9;
  InterruptUlpiCarKit = LongWord(1) shl 8;
  InterruptNonPeriodicTxFifoEmpty = LongWord(1) shl 5;
  InterruptRxFifoLevel = LongWord(1) shl 4;
  InterruptStartOfFrame = LongWord(1) shl 3;
  InterruptOtg = LongWord(1) shl 2;
  InterruptModeMismatch = LongWord(1) shl 1;
  InterruptCurrentModeHost = LongWord(1) shl 0;
  { core_intr.c's GINTMSK_COMMON. }
  InterruptCommonMask = InterruptWakeup or InterruptSessionRequest or InterruptConnectorIdChange or InterruptOtg or
    InterruptModeMismatch or InterruptDisconnect or InterruptUsbSuspend or InterruptPort or
    InterruptLpmTransactionReceived;

  Dwc2RxStatusRead = $01C;            { GRXSTSR }
  Dwc2RxStatusPop = $020;             { GRXSTSP }
  RxStatusPacketStatusMask = LongWord($F) shl 17;
  RxStatusPacketStatusShift = 17;
  RxPacketHostIn = 2;
  RxPacketHostInTransferComplete = 3;
  RxPacketDataToggleError = 5;
  RxPacketHostChannelHalted = 7;
  RxStatusChannelMask = LongWord($F);
  RxStatusDataPidMask = LongWord($3) shl 15;
  RxStatusDataPidShift = 15;
  RxStatusByteCountMask = LongWord($7FF) shl 4;
  RxStatusByteCountShift = 4;

  Dwc2RxFifoSize = $024;              { GRXFSIZ }
  RxFifoDepthMask = LongWord($FFFF);
  Dwc2NonPeriodicTxFifoSize = $028;   { GNPTXFSIZ }
  Dwc2NonPeriodicTxStatus = $02C;     { GNPTXSTS }
  Dwc2I2cControl = $030;              { GI2CCTL }
  I2cControlDeviceAddressMask = LongWord($3) shl 26;
  I2cControlDeviceAddressShift = 26;
  I2cControlEnable = LongWord(1) shl 23;
  Dwc2PhyVendorControl = $034;        { GPVNDCTL }
  Dwc2GeneralIo = $038;               { GGPIO }
  GeneralIoStm32PowerDown = LongWord(1) shl 16;
  GeneralIoStm32VbusDetect = LongWord(1) shl 21;
  GeneralIoStm32IdDetect = LongWord(1) shl 22;
  Dwc2UserId = $03C;                  { GUID }
  Dwc2SynopsysId = $040;              { GSNPSID }
  SynopsysIdMask = LongWord($FFFF0000);
  Dwc2HardwareConfig1 = $044;         { GHWCFG1 }

  Dwc2HardwareConfig2 = $048;         { GHWCFG2 }
  Config2OtgEnableIcUsb = LongWord(1) shl 31;
  Config2DeviceTokenQueueDepthMask = LongWord($1F) shl 26;
  Config2DeviceTokenQueueDepthShift = 26;
  Config2HostPeriodicTxQueueDepthMask = LongWord($3) shl 24;
  Config2HostPeriodicTxQueueDepthShift = 24;
  Config2NonPeriodicTxQueueDepthMask = LongWord($3) shl 22;
  Config2NonPeriodicTxQueueDepthShift = 22;
  Config2MultiProcessorInterrupt = LongWord(1) shl 20;
  Config2DynamicFifo = LongWord(1) shl 19;
  Config2PeriodicEndpointSupported = LongWord(1) shl 18;
  Config2HostChannelsMask = LongWord($F) shl 14;
  Config2HostChannelsShift = 14;
  Config2DeviceEndpointsMask = LongWord($F) shl 10;
  Config2DeviceEndpointsShift = 10;
  Config2FsPhyTypeMask = LongWord($3) shl 8;
  Config2FsPhyTypeShift = 8;
  FsPhyNotSupported = 0;
  FsPhyDedicated = 1;
  FsPhySharedUtmi = 2;
  FsPhySharedUlpi = 3;
  Config2HsPhyTypeMask = LongWord($3) shl 6;
  Config2HsPhyTypeShift = 6;
  HsPhyNotSupported = 0;
  HsPhyUtmi = 1;
  HsPhyUlpi = 2;
  HsPhyUtmiUlpi = 3;
  Config2PointToPoint = LongWord(1) shl 5;
  Config2ArchitectureMask = LongWord($3) shl 3;
  Config2ArchitectureShift = 3;
  ArchitectureSlaveOnly = 0;
  ArchitectureExternalDma = 1;
  ArchitectureInternalDma = 2;
  Config2OperatingModeMask = LongWord($7);
  OpModeHnpSrpCapable = 0;
  OpModeSrpOnlyCapable = 1;
  OpModeNoHnpSrpCapable = 2;
  OpModeSrpCapableDevice = 3;
  OpModeNoSrpCapableDevice = 4;
  OpModeSrpCapableHost = 5;
  OpModeNoSrpCapableHost = 6;
  OpModeUndefined = 7;

  Dwc2HardwareConfig3 = $04C;         { GHWCFG3 }
  Config3FifoDepthMask = LongWord($FFFF) shl 16;
  Config3FifoDepthShift = 16;
  Config3OtgLpmEnable = LongWord(1) shl 15;
  Config3BatteryChargeSupport = LongWord(1) shl 14;
  Config3OtgEnableHsic = LongWord(1) shl 13;
  Config3AdpSupport = LongWord(1) shl 12;
  Config3SynchronousResetType = LongWord(1) shl 11;
  Config3OptionalFeatures = LongWord(1) shl 10;
  Config3VendorControlInterface = LongWord(1) shl 9;
  Config3I2c = LongWord(1) shl 8;
  Config3OtgFunction = LongWord(1) shl 7;
  Config3PacketSizeCounterWidthMask = LongWord($7) shl 4;
  Config3PacketSizeCounterWidthShift = 4;
  Config3TransferSizeCounterWidthMask = LongWord($F);

  Dwc2HardwareConfig4 = $050;         { GHWCFG4 }
  Config4DescriptorDmaDynamic = LongWord(1) shl 31;
  Config4DescriptorDma = LongWord(1) shl 30;
  Config4InEndpointsMask = LongWord($F) shl 26;
  Config4InEndpointsShift = 26;
  Config4DedicatedFifoEnable = LongWord(1) shl 25;
  Config4SessionEndFilterEnable = LongWord(1) shl 24;
  Config4BValidFilterEnable = LongWord(1) shl 23;
  Config4AValidFilterEnable = LongWord(1) shl 22;
  Config4VbusValidFilterEnable = LongWord(1) shl 21;
  Config4IdDigFilterEnable = LongWord(1) shl 20;
  Config4UtmiPhyDataWidthMask = LongWord($3) shl 14;
  Config4UtmiPhyDataWidthShift = 14;
  UtmiPhyDataWidth8 = 0;
  UtmiPhyDataWidth16 = 1;
  UtmiPhyDataWidth8Or16 = 2;
  Config4ActiveClockGatingSupported = LongWord(1) shl 12;
  Config4IpgIsochronousSupported = LongWord(1) shl 11;
  Config4ServiceIntervalSupported = LongWord(1) shl 10;
  Config4ExtendedHibernation = LongWord(1) shl 7;
  Config4Hibernation = LongWord(1) shl 6;
  Config4MinimumAhbFrequency = LongWord(1) shl 5;
  Config4PowerOptimized = LongWord(1) shl 4;
  Config4PeriodicInEndpointsMask = LongWord($F);

  Dwc2LpmConfig = $054;               { GLPMCFG }
  Dwc2PowerDown = $058;               { GPWRDN }
  Dwc2DynamicFifoConfig = $05C;       { GDFIFOCFG }
  DynamicFifoEndpointInfoBaseMask = LongWord($FFFF) shl 16;
  DynamicFifoEndpointInfoBaseShift = 16;
  Dwc2AdpControl = $060;              { ADPCTL }
  Dwc2ReferenceClock = $064;          { GREFCLK }
  Dwc2InterruptMask2 = $068;          { GINTMSK2 }
  Dwc2InterruptStatus2 = $06C;        { GINTSTS2 }

  Dwc2HostPeriodicTxFifoSize = $100;  { HPTXFSIZ }
  { GNPTXFSIZ, HPTXFSIZ and DPTXFSIZn. }
  FifoSizeDepthMask = LongWord($FFFF) shl 16;
  FifoSizeDepthShift = 16;
  FifoSizeStartAddressMask = LongWord($FFFF);

  { --- Power and clock gating --- }
  Dwc2PowerClockGating = $E00;        { PCGCTL }
  PowerClockPortPower = LongWord(1) shl 16;
  PowerClockEnableSleepGating = LongWord(1) shl 5;
  PowerClockPhyInSleep = LongWord(1) shl 6;
  PowerClockResetPowerDownModule = LongWord(1) shl 3;
  PowerClockPowerClamp = LongWord(1) shl 2;
  PowerClockGateHclk = LongWord(1) shl 1;
  PowerClockStopPclk = LongWord(1) shl 0;
  Dwc2PowerClockGating1 = $E04;       { PCGCCTL1 }
  PowerClock1GateEnable = LongWord(1) shl 0;

  { --- Host mode registers --- }
  Dwc2HostConfig = $400;              { HCFG }
  HostConfigModeChangeTimeEnable = LongWord(1) shl 31;
  HostConfigPeriodicScheduleEnable = LongWord(1) shl 26;
  HostConfigFrameListEntriesMask = LongWord($3) shl 24;
  HostConfigFrameListEntriesShift = 24;
  HostConfigDescriptorDma = LongWord(1) shl 23;
  HostConfigResumeValidMask = LongWord($FF) shl 8;
  HostConfigEnable32Khz = LongWord(1) shl 7;
  HostConfigFsLsSupportOnly = LongWord(1) shl 2;
  HostConfigFsLsClockSelectMask = LongWord($3);
  FsLsClock30Or60Mhz = 0;
  FsLsClock48Mhz = 1;
  FsLsClock6Mhz = 2;

  Dwc2HostFrameInterval = $404;       { HFIR }
  FrameIntervalMask = LongWord($FFFF);
  FrameIntervalReloadControl = LongWord(1) shl 16;

  Dwc2HostFrameNumber = $408;         { HFNUM }
  FrameRemainingMask = LongWord($FFFF) shl 16;
  FrameRemainingShift = 16;
  FrameNumberMask = LongWord($FFFF);
  { HFNUM_MAX_FRNUM: the (micro)frame numbers wrap at 4000h. }
  MaximumFrameNumber = $3FFF;

  Dwc2HostPeriodicTxStatus = $410;    { HPTXSTS }
  { GNPTXSTS and HPTXSTS (TXSTS_*). }
  TxStatusQueueTopOdd = LongWord(1) shl 31;
  TxStatusQueueSpaceMask = LongWord($7F) shl 16;
  TxStatusQueueSpaceShift = 16;
  TxStatusFifoSpaceMask = LongWord($FFFF);

  Dwc2HostAllChannelsInterrupt = $414;      { HAINT }
  Dwc2HostAllChannelsInterruptMask = $418;  { HAINTMSK }
  Dwc2HostFrameListBase = $41C;       { HFLBADDR }

  Dwc2HostPort = $440;                { HPRT0 }
  PortSpeedMask = LongWord($3) shl 17;
  PortSpeedShift = 17;
  PortSpeedHigh = 0;
  PortSpeedFull = 1;
  PortSpeedLow = 2;
  PortTestControlMask = LongWord($F) shl 13;
  PortTestControlShift = 13;
  PortPower = LongWord(1) shl 12;
  PortLineStatusMask = LongWord($3) shl 10;
  PortLineStatusShift = 10;
  PortReset = LongWord(1) shl 8;
  PortSuspend = LongWord(1) shl 7;
  PortResume = LongWord(1) shl 6;
  PortOverCurrentChange = LongWord(1) shl 5;
  PortOverCurrentActive = LongWord(1) shl 4;
  PortEnableChange = LongWord(1) shl 3;
  PortEnable = LongWord(1) shl 2;
  PortConnectDetected = LongWord(1) shl 1;
  PortConnectStatus = LongWord(1) shl 0;
  { The write-1-to-clear bits (and ENA, which a write of 1 disables):
    dwc2_read_hprt0 masks them. }
  PortWriteClearBits = PortEnable or PortConnectDetected or PortEnableChange or PortOverCurrentChange;

  { --- Host channel registers, 20h apart --- }
  Dwc2ChannelStride = $20;
  Dwc2ChannelCharacteristicsBase = $500;   { HCCHAR(n) }
  CharacteristicsEnable = LongWord(1) shl 31;
  CharacteristicsDisable = LongWord(1) shl 30;
  CharacteristicsOddFrame = LongWord(1) shl 29;
  CharacteristicsDeviceAddressMask = LongWord($7F) shl 22;
  CharacteristicsDeviceAddressShift = 22;
  CharacteristicsMultiCountMask = LongWord($3) shl 20;
  CharacteristicsMultiCountShift = 20;
  CharacteristicsEndpointTypeMask = LongWord($3) shl 18;
  CharacteristicsEndpointTypeShift = 18;
  CharacteristicsLowSpeedDevice = LongWord(1) shl 17;
  CharacteristicsEndpointIn = LongWord(1) shl 15;
  CharacteristicsEndpointNumberMask = LongWord($F) shl 11;
  CharacteristicsEndpointNumberShift = 11;
  CharacteristicsMaximumPacketMask = LongWord($7FF);

  Dwc2ChannelSplitBase = $504;             { HCSPLT(n) }
  SplitEnable = LongWord(1) shl 31;
  SplitCompleteSplit = LongWord(1) shl 16;
  SplitTransactionPositionMask = LongWord($3) shl 14;
  SplitTransactionPositionShift = 14;
  SplitPositionMid = 0;
  SplitPositionEnd = 1;
  SplitPositionBegin = 2;
  SplitPositionAll = 3;
  SplitHubAddressMask = LongWord($7F) shl 7;
  SplitHubAddressShift = 7;
  SplitPortAddressMask = LongWord($7F);

  Dwc2ChannelInterruptBase = $508;         { HCINT(n) }
  Dwc2ChannelInterruptMaskBase = $50C;     { HCINTMSK(n) }
  ChannelInterruptReserved = LongWord($3FFFF) shl 14;
  ChannelFrameListRollover = LongWord(1) shl 13;
  ChannelExcessiveTransactionErrors = LongWord(1) shl 12;
  ChannelBufferNotAvailable = LongWord(1) shl 11;
  ChannelDataToggleError = LongWord(1) shl 10;
  ChannelFrameOverrun = LongWord(1) shl 9;
  ChannelBabbleError = LongWord(1) shl 8;
  ChannelTransactionError = LongWord(1) shl 7;
  ChannelNyet = LongWord(1) shl 6;
  ChannelAck = LongWord(1) shl 5;
  ChannelNak = LongWord(1) shl 4;
  ChannelStall = LongWord(1) shl 3;
  ChannelAhbError = LongWord(1) shl 2;
  ChannelHalted = LongWord(1) shl 1;
  ChannelTransferComplete = LongWord(1) shl 0;

  Dwc2ChannelTransferSizeBase = $510;      { HCTSIZ(n) }
  TransferSizeDoPing = LongWord(1) shl 31;
  TransferSizePidMask = LongWord($3) shl 29;
  TransferSizePidShift = 29;
  PidData0 = 0;
  PidData2 = 1;
  PidData1 = 2;
  PidMdata = 3;
  PidSetup = 3;
  TransferSizePacketCountMask = LongWord($3FF) shl 19;
  TransferSizePacketCountShift = 19;
  TransferSizeDescriptorCountMask = LongWord($FF) shl 8;
  TransferSizeDescriptorCountShift = 8;
  TransferSizeScheduleInfoMask = LongWord($FF);
  TransferSizeBytesMask = LongWord($7FFFF);

  Dwc2ChannelDmaBase = $514;               { HCDMA(n) }
  Dwc2ChannelDmaBufferBase = $51C;         { HCDMAB(n) }
  { The data FIFOs (HCFIFO(n)), 1000h apart from 1000h. }
  Dwc2ChannelFifoBase = $1000;
  Dwc2ChannelFifoStride = $1000;

  { --- Host DMA descriptors (descriptor DMA) --- }
  HostDescriptorActive = LongWord(1) shl 31;
  HostDescriptorStatusMask = LongWord($3) shl 28;
  HostDescriptorStatusShift = 28;
  HostDescriptorPacketError = LongWord(1) shl 28;
  HostDescriptorEndOfList = LongWord(1) shl 26;
  HostDescriptorInterruptOnComplete = LongWord(1) shl 25;
  HostDescriptorSetupPacket = LongWord(1) shl 24;
  HostDescriptorAlternateQtd = LongWord(1) shl 23;
  HostDescriptorQtdOffsetMask = LongWord($3F) shl 17;
  HostDescriptorQtdOffsetShift = 17;
  HostDescriptorIsochronousBytesMask = LongWord($FFF);
  HostDescriptorBytesMask = LongWord($1FFFF);
  HostDescriptorBytesLimit = 131071;
  MaximumDescriptorsGeneric = 64;
  MaximumDescriptorsHighSpeedIsochronous = 256;

  { --- core.h --- }
  MaximumHostChannels = 16;
  Dwc2CoreRevision271a = LongWord($4F54271A);
  Dwc2CoreRevision272a = LongWord($4F54272A);
  Dwc2CoreRevision280a = LongWord($4F54280A);
  Dwc2CoreRevision290a = LongWord($4F54290A);
  Dwc2CoreRevision291a = LongWord($4F54291A);
  Dwc2CoreRevision292a = LongWord($4F54292A);
  Dwc2CoreRevision294a = LongWord($4F54294A);
  Dwc2CoreRevision300a = LongWord($4F54300A);
  Dwc2CoreRevision310a = LongWord($4F54310A);
  Dwc2CoreRevision400a = LongWord($4F54400A);
  Dwc2CoreRevision420a = LongWord($4F54420A);
  Dwc2CoreRevision430a = LongWord($4F54430A);
  Dwc2CoreRevision500a = LongWord($4F54500A);
  Dwc2CoreRevisionMask = LongWord($0000FFFF);
  Dwc2OtgId = LongWord($4F540000);
  Dwc2FsIotId = LongWord($55310000);
  Dwc2HsIotId = LongWord($55320000);
  { The status stage's buffer (DWC2_HCD_STATUS_BUF_SIZE) and the
    unaligned split IN buffer (DWC2_KMEM_UNALIGNED_BUF_SIZE). }
  StatusBufferBytes = 64;
  UnalignedBufferBytes = 1024;

  { Endpoint types as HCCHAR has them (USB_ENDPOINT_XFER_*). }
  EndpointControl = 0;
  EndpointIsochronous = 1;
  EndpointBulk = 2;
  EndpointInterrupt = 3;

implementation

end.
