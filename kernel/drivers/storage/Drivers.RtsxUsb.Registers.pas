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
  Realtek's USB card readers (RTS5129, RTS5139, RTS5140, RTS5179): the
  chip's internal registers and their values, as Linux's
  include/linux/rtsx_usb.h names them. The registers are reached
  through the command buffer (Drivers.RtsxUsb.Commands) or one at a
  time by vendor requests on endpoint 0.
}
unit Drivers.RtsxUsb.Registers;

{$mode objfpc}

interface

const
  { The chips (rtsx_usb_usb_ids). }
  RealtekVendorId = $0BDA;
  Rts5129ProductId = $0129;
  Rts5139ProductId = $0139;
  Rts5140ProductId = $0140;

  { The vendor requests (RTSX_USB_REQ_*). }
  RequestRegisterOperation = $00;
  RequestPoll = $02;

  { SSC divider limits (MIN_DIV_N, MAX_DIV_N). }
  MinimumDivN = 60;
  MaximumDivN = 120;
  { Tuning (MAX_PHASE, RX_TUNING_CNT). }
  MaximumPhase = 15;
  RxTuningCount = 3;

  { The command and response buffers (IOBUF_SIZE). }
  IoBufferSize = 1024;

  { The card status word (rtsx_usb_get_card_status). }
  StatusSdCard = $01;
  StatusMsCard = $02;
  StatusXdCard = $04;
  StatusCardMask = StatusSdCard or StatusMsCard or StatusXdCard;
  StatusSdWriteProtect = $08;

  { OCPCTL. }
  MsOcpDetectEnable = $08;
  MsOcpInterruptEnable = $04;
  MsOcpInterruptClear = $02;
  MsOcpClear = $01;
  { OCPSTAT. }
  MsOcpDetect = $80;
  MsOcpNow = $02;
  MsOcpEver = $01;

  { Internal registers. }
  RegisterFpdControl = $FC00;
  RegisterHardwareVersion = $FC01;
  RegisterClockDivider = $FC03;
  RegisterStateMachineErrors = $FC04;
  RegisterSscDivN0 = $FC07;
  RegisterSscControl1 = $FC09;
  RegisterSscControl2 = $FC0A;
  RegisterConfigMode = $FC0E;
  RegisterConfigMode1 = $FC0F;
  RegisterCdDeglitchWidth = $FC20;
  RegisterCdDeglitchEnable = $FC21;
  RegisterSdVpClock0Control = $FC2A;
  RegisterSdVpClock1Control = $FC2B;
  RegisterCardClockSource = $FC2E;
  RegisterSystemDummy0 = $FC30;

  RegisterMsCfg = $FD40;
  RegisterMsTpc = $FD41;
  RegisterMsTransferConfig = $FD42;
  RegisterMsTransfer = $FD43;
  RegisterMsByteCount = $FD45;
  RegisterMsSectorCountLow = $FD46;
  RegisterMsSectorCountHigh = $FD47;

  RegisterCardShareMode = $FD51;
  RegisterCardDriveSelect = $FD52;
  RegisterCardStop = $FD53;
  RegisterCardOutputEnable = $FD54;
  RegisterCardGpio = $FD56;
  RegisterSd30DriveSelect = $FD57;
  RegisterCardDma1Control = $FD5C;
  RegisterCardDataSource = $FD5D;
  RegisterCardSelect = $FD5E;
  RegisterCardPullControl1 = $FD60;
  RegisterCardPullControl5 = $FD64;
  RegisterCardPullControl6 = $FD65;
  RegisterCardExist = $FD6F;
  RegisterCardInterruptPending = $FD71;
  RegisterCardClockEnable = $FD79;
  RegisterCardPowerControl = $FD7A;
  RegisterLdoPowerConfig = $FD7B;
  RegisterOcpControl = $FD80;
  RegisterOcpParameter1 = $FD81;
  RegisterOcpParameter2 = $FD82;
  RegisterOcpStatus = $FD83;

  RegisterSdCfg1 = $FDA0;
  RegisterSdCfg2 = $FDA1;
  RegisterSdStat1 = $FDA3;
  RegisterSdBusStat = $FDA5;
  RegisterSdPadControl = $FDA6;
  RegisterSdSamplePointControl = $FDA7;
  RegisterSdPushPointControl = $FDA8;
  RegisterSdCmd0 = $FDA9;
  RegisterSdCmd1 = $FDAA;
  RegisterSdCmd2 = $FDAB;
  RegisterSdCmd3 = $FDAC;
  RegisterSdCmd4 = $FDAD;
  RegisterSdByteCountLow = $FDAF;
  RegisterSdByteCountHigh = $FDB0;
  RegisterSdBlockCountLow = $FDB1;
  RegisterSdBlockCountHigh = $FDB2;
  RegisterSdTransfer = $FDB3;
  RegisterSdDataState = $FDB6;

  RegisterHsVControl = $FE26;
  RegisterHsVStatusIn = $FE27;
  RegisterHsVLoadM = $FE28;

  RegisterMcFifoControl = $FF02;
  RegisterMcDmaControl = $FF10;
  RegisterMcDmaTc0 = $FF11;
  RegisterMcDmaTc1 = $FF12;
  RegisterMcDmaTc2 = $FF13;
  RegisterMcDmaTc3 = $FF14;
  RegisterMcDmaReset = $FF15;

  { The ping-pong buffer the SD and MS responses and short data are in. }
  PingPongBuffer2 = $FA00;

  { CARD_PWR_CTL. }
  PowerOff = $03;
  PartialPowerOn = $02;
  PowerOn = $00;
  PowerMask = $03;
  Ldo3318PowerMask = $0C;
  LdoOn = $00;
  LdoSuspend = $08;
  ForceLdoPowerB = $60;

  { LDO_POWER_CFG. }
  TuneSd18Mask = $1C;
  TuneSd18At1V8 = $01 shl 2;
  TuneSd18At3V3 = $07 shl 2;

  { CLK_DIV. }
  ClockChange = $80;
  ClockDivide1 = $00;
  ClockDivide4 = $02;

  { FPDCTL. }
  SscPowerMask = $01;
  SscPowerDown = $01;
  SscPowerOn = $00;

  HardwareVersionMask = $0F;
  ExtendDma1AsyncSignal = $02;

  { CFG_MODE, CFG_MODE_1. }
  CrystalFree = $80;
  ClockModeMask = $03;
  ClockModeNonCrystal = $01;
  ConfigModeRts5179 = $02;

  { SYS_DUMMY0. }
  NyetEnable = $01;
  NyetMask = $01;

  Sd30DriveMask = $07;
  Sd20DriveMask = $03;
  XdCdDeglitchEnable = $04;

  { CARD_SHARE_MODE. }
  CardShareLqfpSelect = $04;
  CardShareSd = $01;
  CardShareMs = $02;
  CardShareMask = $03;

  { SD30_DRIVE_SEL. }
  DriverTypeD = $01;

  { SD_BUS_STAT. }
  SdClockToggleEnable = $80;
  SdClockForceStop = $40;
  SdDat3Status = $10;
  SdDat2Status = $08;
  SdDat1Status = $04;
  SdDat0Status = $02;

  { SD_PAD_CTL. }
  SdIoUsing1V8 = $80;
  SdIoUsing3V3 = $7F;

  { CARD_CLK_EN. }
  SdClockEnable = $04;
  MsClockEnable = $08;

  { CARD_SELECT. }
  SdModuleSelect = 2;
  MsModuleSelect = 3;

  { SSC_CTL1. }
  SscResetB = $80;
  Ssc8xEnable = $40;
  SscSelect4M = $10;

  { SSC_CTL2 (SSC_DEPTH_*). }
  SscDepthMask = $03;
  SscDepth2M = $01;
  SscDepth1M = $02;
  SscDepth512K = $03;

  { SD_VPCLK0_CTL. }
  PhaseNotReset = $40;

  { SD_TRANSFER. }
  SdTransferStart = $80;
  SdTransferEnd = $40;
  SdStateIdle = $20;
  SdTransferError = $10;
  SdTmAutoWrite3 = $01;
  SdTmAutoRead3 = $05;
  SdTmCommandResponse = $08;
  SdTmAutoWrite2 = $0A;
  SdTmNormalRead = $0C;
  SdTmAutoTuning = $0F;

  { SD_CFG1. }
  SdClockDivide0 = $00;
  SdClockDivide128 = $80;
  SdClockDivideMask = $C0;
  SdBusWidth1Bit = $00;
  SdBusWidth4Bit = $01;
  SdBusWidth8Bit = $02;
  SdAsyncFifoReset = $10;
  Sd20Mode = $00;
  SdDdrMode = $04;
  Sd30Mode = $08;

  { SD_CFG2. }
  SdCalculateCrc7 = $00;
  SdNoCalculateCrc7 = $80;
  SdCheckCrc16 = $00;
  SdNoWaitBusyEnd = $00;
  SdCheckCrc7 = $00;
  SdNoCheckCrc7 = $04;
  SdResponseLength0 = $00;
  SdResponseLength6 = $01;
  SdResponseTypeR0 = $04;
  SdResponseTypeR1 = $01;
  SdResponseTypeR1b = $09;
  SdResponseTypeR2 = $02;
  SdResponseTypeR3 = $05;

  { SD_STAT1. }
  SdCrc7Error = $80;

  { SD_DATA_STATE. }
  SdDataIdle = $80;

  { CARD_DATA_SOURCE. }
  SourcePingPongBuffer = $01;
  SourceRingBuffer = $00;

  { CARD_OE. }
  SdOutputEnable = $04;
  MsOutputEnable = $08;

  { CARD_STOP. }
  SdStop = $04;
  MsStop = $08;
  SdClearError = $40;
  MsClearError = $80;

  { CARD_CLK_SOURCE. }
  CrcFixClock = $00;
  CrcVarClock0 = $01;
  Sd30FixClock = $00 shl 2;
  Sd30VarClock0 = $01 shl 2;
  SampleVarClock1 = $02 shl 4;

  { SD_SAMPLE_POINT_CTL. }
  DdrVarRxData = $80;
  DdrVarRxCommand = $20;
  Sd20RxPositiveEdge = $00;
  Sd20Rx14Delay = $08;
  Sd20RxSelectMask = $08;

  { SD_PUSH_POINT_CTL. }
  DdrVarTxCommandData = $80;
  Sd20Tx14Ahead = $10;
  Sd20TxSelectMask = $10;

  { MS_CFG. }
  PushTimeDefault = $00;
  PushTimeOdd = $40;
  MsBusWidth1 = $00;
  MsBusWidth4 = $10;
  MsNoCheckInterrupt = $02;

  { MS_TRANS_CFG. }
  MsWaitInterrupt = $80;
  MsNoWaitInterrupt = $00;
  MsCrc16Error = $20;
  MsReadyTimeout = $10;
  MsInterruptCommandNak = $08;
  MsInterruptBufferRequest = $04;
  MsInterruptError = $02;
  MsInterruptCommandEnd = $01;

  { MS_TRANSFER. }
  MsTransferStart = $80;
  MsTransferEnd = $40;
  MsTransferError = $20;
  MsTmReadBytes = $00;
  MsTmNormalRead = $01;
  MsTmWriteBytes = $04;
  MsTmNormalWrite = $05;
  MsTmAutoRead = $08;
  MsTmAutoWrite = $0C;

  { MC_FIFO_CTL, MC_DMA_RST. }
  FifoFlush = $01;
  DmaReset = $01;

  { MC_DMA_CTL. }
  DmaDirectionToCard = $00;
  DmaDirectionFromCard = $02;
  DmaEnable = $01;
  Dma512 = 2 shl 2;
  DmaPackSizeMask = $0C;

  { CARD_INT_PEND. }
  XdInterrupt = $10;
  MsInterrupt = $08;
  SdInterrupt = $04;

implementation

end.
