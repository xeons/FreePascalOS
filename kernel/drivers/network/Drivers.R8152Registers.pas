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
  Realtek RTL8152, RTL8153, RTL8156 and RTL8157 USB Ethernet (Linux
  7.3.7's drivers/net/usb/r8152.c and include/linux/usb/r8152.h): the
  register addresses and bits, converted from the source's #defines in
  their order (PLA_RCR is PlaRcr, BIT(n) is 1 shl n), and its enums.
}
unit Drivers.R8152Registers;

{$mode objfpc}

interface

const
  Rtl8152ReqtRead = $C0;
  Rtl8152ReqtWrite = $40;
  Rtl8152ReqGetRegs = $05;
  Rtl8152ReqSetRegs = $05;
  ByteEnDword = $FF;
  ByteEnWord = $33;
  ByteEnByte = $11;
  ByteEnSixBytes = $3F;
  ByteEnStartMask = $0F;
  ByteEnEndMask = $F0;
  McuTypePla = $0100;
  McuTypeUsb = $0000;
  VendorIdRealtek = $0BDA;
  VendorIdMicrosoft = $045E;
  VendorIdSamsung = $04E8;
  VendorIdLenovo = $17EF;
  VendorIdLinksys = $13B1;
  VendorIdNvidia = $0955;
  VendorIdTplink = $2357;
  VendorIdDlink = $2001;
  VendorIdDell = $413C;
  VendorIdAsus = $0B05;
  VendorIdTrendnet = $20F4;
  R8152PhyId = 32;
  PlaIdr = $C000;
  PlaRcr = $C010;
  PlaRcr1 = $C012;
  PlaRms = $C016;
  PlaRxfifoCtrl0 = $C0A0;
  PlaRxfifoFull = $C0A2;
  PlaRxfifoCtrl1 = $C0A4;
  PlaRxFifoFullStatus = $C0A6;
  PlaRxfifoCtrl2 = $C0A8;
  PlaRxFifoEmpty = $C0AA;
  PlaDmyReg0 = $C0B0;
  PlaFmc = $C0B4;
  PlaCfgWol = $C0B6;
  PlaTeredoCfg = $C0BC;
  PlaTeredoWakeBase = $C0C4;
  PlaMar = $CD00;
  PlaBackup = $D000;
  PlaBdcCr = $D1A0;
  PlaTeredoTimer = $D2CC;
  PlaRealwowTimer = $D2E8;
  PlaUphyTimer = $D388;
  PlaSuspendFlag = $D38A;
  PlaIndicateFalg = $D38C;
  PlaMacdbgPre = $D38C;
  PlaMacdbgPost = $D38E;
  PlaExtraStatus = $D398;
  PlaGphyCtrl = $D3AE;
  PlaPolGpioCtrl = $DC6A;
  PlaEfuseData = $DD00;
  PlaEfuseCmd = $DD02;
  PlaLedsel = $DD90;
  PlaLedFeature = $DD92;
  PlaPhyar = $DE00;
  PlaBootCtrl = $E004;
  PlaLwakeCtrlReg = $E007;
  PlaGphyIntrImr = $E022;
  PlaEeeCr = $E040;
  PlaEeeTxtwsys = $E04C;
  PlaEeeTxtwsys2p5g = $E058;
  PlaEeepCr = $E080;
  PlaMacPwrCtrl = $E0C0;
  PlaMacPwrCtrl2 = $E0CA;
  PlaMacPwrCtrl3 = $E0CC;
  PlaMacPwrCtrl4 = $E0CE;
  PlaWdt6Ctrl = $E428;
  PlaTcr0 = $E610;
  PlaTcr1 = $E612;
  PlaMtps = $E615;
  PlaTxfifoCtrl = $E618;
  PlaTxfifoFull = $E61A;
  PlaRsttally = $E800;
  PlaCr = $E813;
  PlaCrwecr = $E81C;
  PlaConfig12 = $E81E;
  PlaConfig34 = $E820;
  PlaConfig5 = $E822;
  PlaPhyPwr = $E84C;
  PlaOobCtrl = $E84F;
  PlaCpcr = $E854;
  PlaMisc0 = $E858;
  PlaMisc1 = $E85A;
  PlaOcpGphyBase = $E86C;
  PlaTallycnt = $E890;
  PlaSffSts7 = $E8DE;
  PlaPhystatus = $E908;
  PlaConfig6 = $E90A;
  PlaUsbCfg = $E952;
  PlaBpBa = $FC26;
  PlaBp0 = $FC28;
  PlaBp1 = $FC2A;
  PlaBp2 = $FC2C;
  PlaBp3 = $FC2E;
  PlaBp4 = $FC30;
  PlaBp5 = $FC32;
  PlaBp6 = $FC34;
  PlaBp7 = $FC36;
  PlaBpEn = $FC38;
  UsbUsb2phy = $B41E;
  UsbSsphylink1 = $B426;
  UsbSsphylink2 = $B428;
  UsbL1Ctrl = $B45E;
  UsbU2p3Ctrl = $B460;
  UsbCsrDummy1 = $B464;
  UsbCsrDummy2 = $B466;
  UsbDevStat = $B808;
  UsbU2p3V2Ctrl = $C2C0;
  UsbConnectTimer = $CBF8;
  UsbMscTimer = $CBFC;
  UsbBurstSize = $CFC0;
  UsbFwFixEn0 = $CFCA;
  UsbFwFixEn1 = $CFCC;
  UsbLpmConfig = $CFD8;
  UsbEcmOption = $CFEE;
  UsbCstmr = $CFEF;
  UsbMisc2 = $CFFF;
  UsbEcmOp = $D26B;
  UsbGphyCtrl = $D284;
  UsbSpeedOption = $D32A;
  UsbFwCtrl = $D334;
  UsbFcTimer = $D340;
  UsbUsbCtrl = $D406;
  UsbPhyCtrl = $D408;
  UsbTxAgg = $D40A;
  UsbRxBufTh = $D40C;
  UsbUsbTimer = $D428;
  UsbRxEarlyTimeout = $D42C;
  UsbRxEarlySize = $D42E;
  UsbPmCtrlStatus = $D432;
  UsbRxExtraAggrTmr = $D432;
  UsbTxDma = $D434;
  UsbUptRxdmaOwn = $D437;
  UsbUphy3Mdcmdio = $D480;
  UsbTolerance = $D490;
  UsbLpmCtrl = $D41A;
  UsbBmuReset = $D4B0;
  UsbBmuConfig = $D4B4;
  UsbU1u2Timer = $D4DA;
  UsbFwTask = $D4E8;
  UsbRxAggrNum = $D4EE;
  UsbAdvAddr = $D5D6;
  UsbAdvData = $D5D8;
  UsbAdvCmd = $D5DC;
  UsbUpsCtrl = $D800;
  UsbPowerCut = $D80A;
  UsbMisc0 = $D81A;
  UsbMisc1 = $D81F;
  UsbAfeCtrl2 = $D824;
  UsbUphyXtal = $D826;
  UsbUpsCfg = $D842;
  UsbUpsFlags = $D848;
  UsbWdt1Ctrl = $E404;
  UsbWdt11Ctrl = $E43C;
  UsbBpBa = PlaBpBa;
  UsbBp0 = PlaBp0;
  UsbBp1 = PlaBp1;
  UsbBp2 = PlaBp2;
  UsbBp3 = PlaBp3;
  UsbBp4 = PlaBp4;
  UsbBp5 = PlaBp5;
  UsbBp6 = PlaBp6;
  UsbBp7 = PlaBp7;
  UsbBpEn = PlaBpEn;
  UsbBp8 = $FC38;
  UsbBp9 = $FC3A;
  UsbBp10 = $FC3C;
  UsbBp11 = $FC3E;
  UsbBp12 = $FC40;
  UsbBp13 = $FC42;
  UsbBp14 = $FC44;
  UsbBp15 = $FC46;
  UsbBp2En = $FC48;
  OcpAldpsConfig = $2010;
  OcpEeeConfig1 = $2080;
  OcpEeeConfig2 = $2092;
  OcpEeeConfig3 = $2094;
  OcpBaseMii = $A400;
  OcpEeeAr = $A41A;
  OcpEeeData = $A41C;
  OcpPhyStatus = $A420;
  OcpIntrEn = $A424;
  OcpNctlCfg = $A42C;
  OcpPowerCfg = $A430;
  OcpEeeCfg = $A432;
  OcpSramAddr = $A436;
  OcpSramData = $A438;
  OcpDownSpeed = $A442;
  OcpEeeAble = $A5C4;
  OcpEeeAdv = $A5D0;
  OcpEeeLpable = $A5D2;
  Ocp10gbtCtrl = $A5D4;
  Ocp10gbtStat = $A5D6;
  OcpEeeLpable2 = $A6D0;
  OcpEeeAdv2 = $A6D4;
  OcpPhyState = $A708;
  OcpPhyPatchStat = $B800;
  OcpPhyPatchCmd = $B820;
  OcpPhyLock = $B82E;
  OcpSram2Addr = $B87C;
  OcpSram2Data = $B87E;
  OcpAdcIoffset = $BCFC;
  OcpAdcCfg = $BC06;
  OcpSysclkCfg = $C416;
  SramGreenCfg = $8011;
  SramLpfCfg = $8012;
  SramGphyFwVer = $801E;
  Sram10mAmp1 = $8080;
  Sram10mAmp2 = $8082;
  SramImpedance = $8084;
  SramPhyLock = $B82E;
  RcrAap = $00000001;
  RcrApm = $00000002;
  RcrAm = $00000004;
  RcrAb = $00000008;
  RcrAcptAll = (RcrAap or RcrApm or RcrAm or RcrAb);
  SlotEn = (1 shl 11);
  OuterVlan = (1 shl 7);
  InnerVlan = (1 shl 6);
  RxfifoThr1Normal = $00080002;
  RxfifoThr1Oob = $01800003;
  RxfifoFullMask = $FFF;
  RxfifoThr2Full = $00000060;
  RxfifoThr2High = $00000038;
  RxfifoThr2Oob = $0000004A;
  RxfifoThr2Normal = $00A0;
  RxfifoThr3Full = $00000078;
  RxfifoThr3High = $00000048;
  RxfifoThr3Oob = $0000005A;
  RxfifoThr3Normal = $0110;
  TxfifoThrNormal = $00400008;
  TxfifoThrNormal2 = $01000008;
  EcmAldps = $0002;
  FmcFcrMcuEn = $0001;
  EeepCrEeepTx = $0002;
  Wdt6SetMode = $0010;
  Tcr0TxEmpty = $0800;
  Tcr0AutoFifo = $0080;
  VersionMask = $7CF0;
  IfgMask = ((1 shl 3) or (1 shl 9) or (1 shl 8));
  Ifg144ns = (1 shl 9);
  Ifg96ns = ((1 shl 9) or (1 shl 8));
  MtpsJumbo = (12 * 1024 div 64);
  MtpsDefault = (6 * 1024 div 64);
  TallyReset = $0001;
  CrRst = $10;
  CrRe = $08;
  CrTe = $04;
  CrwecrNoraml = $00;
  CrwecrConfig = $C0;
  NowIsOob = $80;
  TxfifoEmpty = $20;
  RxfifoEmpty = $10;
  LinkListReady = $02;
  DisMcuClroob = $01;
  FifoEmpty = (TxfifoEmpty or RxfifoEmpty);
  RxdyGatedEnBit = $0008;
  ReInitLl = $8000;
  McuBorwEn = $4000;
  FlowCtrlEn = (1 shl 0);
  CpcrRxVlan = $0040;
  MagicEn = $0001;
  TeredoSel = $8000;
  TeredoWakeMask = $7F00;
  TeredoRsEventMask = $00FE;
  OobTeredoEn = $0001;
  AldpsProxyMode = $0001;
  EfuseReadCmd = (1 shl 15);
  EfuseDataBit16 = (1 shl 7);
  LinkOnWakeEn = $0010;
  LinkOffWakeEn = $0008;
  LanwakeClrEn = (1 shl 0);
  EnXgLip = (1 shl 1);
  EnGLip = (1 shl 2);
  BwfEn = $0040;
  MwfEn = $0020;
  UwfEn = $0010;
  LanWakeEn = $0002;
  LedModeMask = $0700;
  Tx10mIdleEn = $0080;
  PfmPwmSwitch = $0040;
  TestIoOff = (1 shl 4);
  D3ClkGatedEn = $00004000;
  McuClkRatio = $07010F07;
  McuClkRatioMask = $0F0F0F0F;
  AldpsSpdwnRatio = $0F87;
  EeeSpdwnRatio = $8007;
  MacClkSpdwnEn = (1 shl 15);
  EeeSpdwnRatioMask = $FF;
  PlaMcuSpdwnEn = (1 shl 14);
  PktAvailSpdwnEn = $0100;
  SuspendSpdwnEn = $0004;
  U1u2SpdwnEn = $0002;
  L1SpdwnEn = $0001;
  PwrsaveSpdwnEn = $1000;
  RxdvSpdwnEn = $0800;
  Tx10MIdleEnPowerControl4 = $0100;
  IdleSpdwnEn = (1 shl 6);
  Tp100SpdwnEn = $0020;
  Tp500SpdwnEn = $0010;
  Tp1000SpdwnEn = $0008;
  EeeSpdwnEn = $0001;
  GphyStsMsk = $0001;
  SpeedDownMsk = $0002;
  SpdwnRxdvMsk = $0004;
  SpdwnLinkchgMsk = $0008;
  PhyarFlag = $80000000;
  EeeRxEn = $0001;
  EeeTxEn = $0002;
  AutoloadDone = $0002;
  LanwakePin = (1 shl 7);
  LinkChgEvent = (1 shl 0);
  UpcomingRuntimeD3 = (1 shl 0);
  DebugOe = (1 shl 0);
  DebugLtssm = $0082;
  CurLinkOk = (1 shl 15);
  U3p3CheckEn = (1 shl 7);
  LinkChangeFlag = (1 shl 8);
  PollLinkChg = (1 shl 0);
  GphyFlash = (1 shl 1);
  DackDetEn = (1 shl 15);
  PolGphyPatch = (1 shl 4);
  Usb2phySuspend = $0001;
  Usb2phyL1 = $0002;
  DelayPhyPwrChg = (1 shl 1);
  PwdDnScaleMask = $3FFE;
  DynamicBurst = $0001;
  Ep4FullFc = $0001;
  StatSpeedMask = $0006;
  StatSpeedHigh = $0000;
  StatSpeedFull = $0002;
  FwFixSuspend = (1 shl 14);
  FwIpResetEn = (1 shl 9);
  LpmU1u2En = (1 shl 0);
  TxAggMaxThreshold = $03;
  RxThrSupper = $0C350180;
  RxThrHigh = $7A120180;
  RxThrSlow = $FFFF0180;
  RxThrB = $00010001;
  TestModeDisable = $00000001;
  TxSizeAdjust1 = $00000100;
  BmuResetEpIn = $01;
  BmuResetEpOut = $02;
  ActOdma = (1 shl 1);
  OwnUpdate = (1 shl 0);
  OwnClear = (1 shl 1);
  FcPatchTask = (1 shl 1);
  RxAggrNumMask = $1FF;
  AdvCmdBmu = 0;
  AdvCmdBusy = (1 shl 0);
  AdvCmdWr = (1 shl 1);
  AdvCmdIp = (1 shl 2);
  PowerCut = $0100;
  ResumeIndicate = $0001;
  BypassMacReset = (1 shl 5);
  ForceSuper = (1 shl 0);
  UpsForcePwrDown = (1 shl 0);
  EnAllSpeed = (1 shl 0);
  GphyPatchDone = (1 shl 2);
  BypassFlash = (1 shl 5);
  BackupRestrore = (1 shl 6);
  RgPwrdnEn = (1 shl 8);
  AllSpeedOff = (1 shl 9);
  FlowCtrlPatchOpt = (1 shl 1);
  AutoSpeedup = (1 shl 3);
  FlowCtrlPatch2 = (1 shl 8);
  CtrlTimerEn = (1 shl 15);
  CdcEcmEn = (1 shl 3);
  RxAggDisable = $0010;
  RxZeroEn = $0080;
  RxDesc16b = $0400;
  U2p3Enable = $0001;
  RxDetect8 = (1 shl 3);
  U2p3V2Enable = (1 shl 29);
  PwrEn = $0001;
  Phase2En = $0008;
  UpsEn = (1 shl 4);
  UspPrewake = (1 shl 5);
  PcutStatus = $0001;
  CoalesceSuper = 85000;
  CoalesceHigh = 250000;
  CoalesceSlow = 524280;
  Wtd1En = (1 shl 0);
  Timer11En = $0001;
  FifoEmpty1fb = $30;
  LpmTimerMask = $0C;
  LpmTimer500ms = $04;
  LpmTimer500us = $0C;
  RokExitLpm = $02;
  SenValMask = $F800;
  SenValNormal = $A000;
  SelRxidle = $0100;
  OobsPolling = (1 shl 8);
  SawCnt1msMask = $0FFF;
  MidReverse = (1 shl 5);
  UpsFlagsRTune = (1 shl 0);
  UpsFlagsEn10mCkdiv = (1 shl 1);
  UpsFlags250mCkdiv = (1 shl 2);
  UpsFlagsEnAldps = (1 shl 3);
  UpsFlagsCtapShortDis = (1 shl 4);
  UpsFlagsSpeedMask = ($F shl 16);
  UpsFlagsEnEee = (1 shl 20);
  UpsFlagsEn500mEee = (1 shl 21);
  UpsFlagsEnEeeCkdiv = (1 shl 22);
  UpsFlagsEeePlloff100 = (1 shl 23);
  UpsFlagsEeePlloffGiga = (1 shl 24);
  UpsFlagsEeeCmodLvEn = (1 shl 25);
  UpsFlagsEnGreen = (1 shl 26);
  UpsFlagsEnFlowCtr = (1 shl 27);
  Enpwrsave = $8000;
  Enpdnps = $0200;
  Linkena = $0100;
  DisSdsave = $0010;
  PhyStatMask = $0007;
  PhyStatExtInit = 2;
  PhyStatLanOn = 3;
  PhyStatPwrdn = 5;
  IntrSpeedForce = (1 shl 3);
  PgaReturnEn = (1 shl 1);
  EeeClkdivEn = $8000;
  EnAldps = $0004;
  En10mPlloff = $0001;
  RgTxlpiMskHfdup = $8000;
  RgMatclrEn = $4000;
  Eee10Cap = $2000;
  EeeNwayEn = $1000;
  TxQuietEn = $0200;
  RxQuietEn = $0100;
  SdRiseTimeMask = $0070;
  RgRxlpiMskHfdup = $0008;
  Sdfalltime = $0007;
  RgLpihysNum = $7000;
  RgDacquietEn = $0400;
  RgLdvquietEn = $0200;
  RgCkrsel = $0020;
  RgEeeprgEn = $0010;
  FastSnrMask = $FF80;
  RgLfsSel = $0060;
  MskPh = $0006;
  FunAddr = $0000;
  FunData = $4000;
  CtapShortEn = $0040;
  Eee10En = $0010;
  EnEeeCmode = (1 shl 14);
  EnEee1000 = (1 shl 13);
  EnEee100 = (1 shl 12);
  En10mClkdiv = (1 shl 11);
  En10mBgoff = $0080;
  RtlAdv25gFR = (1 shl 5);
  TxdisState = $01;
  AbdState = $02;
  PatchReady = (1 shl 6);
  PatchRequest = (1 shl 4);
  PatchLock = (1 shl 0);
  CkadselL = $0100;
  AdcEn = $0080;
  EnEmiL = $0040;
  GreenEthEn = (1 shl 15);
  RTuneEn = (1 shl 11);
  LpfAutoTune = $8000;
  GdacIbUpall = $0008;
  AmpDn = $0200;
  RxDrivingMask = $6000;
  PhyPatchLock = $0001;
  AdMask = $FEE0;
  BndMask = $0004;
  BdMask = $0001;
  Efuse = $CFDB;
  PassThruMask = $1;
  Bp4SuperOnly = $1578;
  Rtl8152MaxTx = 4;
  Rtl8152MaxRx = 10;
  Intbufsize = 2;
  Rtl8152RxMaxPending = 4096;
  Rtl8152RxfgHeadsz = 256;
  IntrLink = $0004;
  DeviceIdLenovoUsbCTravelHub = $721E;
  DeviceIdThinkpadOnelinkPlusDock = $3054;
  DeviceIdThinkpadThunderbolt3DockGen2 = $3082;
  DeviceIdThinkpadUsbCDongle = $720C;
  DeviceIdThinkpadUsbCDockGen2 = $A387;
  DeviceIdThinkpadUsbCDockGen3 = $3062;
  DeviceIdThinkpadHybridUsbCDock = $A359;
  RxLenMask = $7FFF;
  RdUdpCs = (1 shl 23);
  RdTcpCs = (1 shl 22);
  RdIpv6Cs = (1 shl 20);
  RdIpv4Cs = (1 shl 19);
  Ipf = (1 shl 23);
  Udpf = (1 shl 22);
  Tcpf = (1 shl 21);
  RxVlanTag = (1 shl 16);
  TxFs = (1 shl 31);
  TxLs = (1 shl 30);
  Gtsendv4 = (1 shl 28);
  Gtsendv6 = (1 shl 27);
  GttcphoShift = 18;
  GttcphoMax = $7F;
  TxLenMax = $3FFFF;
  UdpCs = (1 shl 31);
  TcpCs = (1 shl 30);
  Ipv4Cs = (1 shl 29);
  Ipv6Cs = (1 shl 28);
  MssShift = 17;
  MssMax = $7FF;
  TcphoShift = 17;
  TcphoMax = $7FF;
  TxVlanTag = (1 shl 16);
  RxLenMask2 = $FFFE0000;
  RxVlanTag2 = (1 shl 3);
  RxVerMask = $3;
  Ipf2 = (1 shl 26);
  Udpf2 = (1 shl 25);
  Tcpf2 = (1 shl 24);
  RdIpv6Cs2 = (1 shl 15);
  RdIpv4Cs2 = (1 shl 14);
  RdUdpCs2 = (1 shl 11);
  RdTcpCs2 = (1 shl 10);
  TcphoMax2 = $3FF;
  TxSig = ($15 shl 27);
  RtlVerSize = 32;
  RtlAdvertised10Half = (1 shl 0);
  RtlAdvertised10Full = (1 shl 1);
  RtlAdvertised100Half = (1 shl 2);
  RtlAdvertised100Full = (1 shl 3);
  RtlAdvertised1000Half = (1 shl 4);
  RtlAdvertised1000Full = (1 shl 5);
  RtlAdvertised2500Full = (1 shl 6);
  RtlAdvertised5000Full = (1 shl 7);
  RtlAdvertised10000Full = (1 shl 8);
  RegisterAccessMaxResets = 3;
  Rtl8152ProbeTries = 3;

  { The chip versions (enum rtl_version; RTL_TEST_01 sits between 09
    and 10). }
  RtlVerUnknown = 0;
  RtlVer01 = 1;
  RtlVer02 = 2;
  RtlVer03 = 3;
  RtlVer04 = 4;
  RtlVer05 = 5;
  RtlVer06 = 6;
  RtlVer07 = 7;
  RtlVer08 = 8;
  RtlVer09 = 9;
  RtlTest01 = 10;
  RtlVer10 = 11;
  RtlVer11 = 12;
  RtlVer12 = 13;
  RtlVer13 = 14;
  RtlVer14 = 15;
  RtlVer15 = 16;
  RtlVer16 = 17;
  RtlVer17 = 18;
  RtlVerMax = 19;

  { enum spd_duplex (the UPS speed field). }
  Nway10MHalf = 0;
  Nway10MFull = 1;
  Nway100MHalf = 2;
  Nway100MFull = 3;
  Nway1000MFull = 4;
  Force10MHalf = 5;
  Force10MFull = 6;
  Force100MHalf = 7;
  Force100MFull = 8;
  Force1000MFull = 9;
  Nway2500MFull = 10;
  Nway5000MFull = 11;
  Nway10000MFull = 12;

  { enum rtl_register_content: PLA_PHYSTATUS's bits. }
  Speed10000bps = 1 shl 14;
  Speed5000bps = 1 shl 12;
  Speed2500bps = 1 shl 10;
  Speed1250bps = 1 shl 9;
  Speed500bps = 1 shl 8;
  SpeedTxFlow = 1 shl 6;
  SpeedRxFlow = 1 shl 5;
  Speed1000bps = $10;
  Speed100bps = $08;
  Speed10bps = $04;
  SpeedLinkStatus = $02;
  SpeedFullDuplex = $01;

  { enum rtl8152_flags: bit numbers of TR8152.Flags. }
  FlagInaccessible = 0;
  FlagSetRxMode = 1;
  FlagWorkEnable = 2;
  FlagLinkChange = 3;
  FlagSelectiveSuspend = 4;
  FlagPhyReset = 5;
  FlagScheduleTasklet = 6;
  FlagGreenEthernet = 7;
  FlagRxEproto = 8;
  FlagInPreReset = 9;
  FlagProbedWithNoErrors = 10;
  FlagProbeShouldRetry = 11;

  { enum rtl8152_fw_flags: bit numbers of the firmware check's mask. }
  FwFlagsUsb = 0;
  FwFlagsPla = 1;
  FwFlagsStart = 2;
  FwFlagsStop = 3;
  FwFlagsNc = 4;
  FwFlagsNc1 = 5;
  FwFlagsNc2 = 6;
  FwFlagsUc2 = 7;
  FwFlagsUc = 8;
  FwFlagsSpeedUp = 9;
  FwFlagsVer = 10;

  { enum rtl8152_fw_fixup_cmd. }
  FwFixupAnd = 0;
  FwFixupOr = 1;
  FwFixupNot = 2;
  FwFixupXor = 3;

  { enum rtl_fw_type. }
  RtlFwEnd = 0;
  RtlFwPla = 1;
  RtlFwUsb = 2;
  RtlFwPhyStart = 3;
  RtlFwPhyStop = 4;
  RtlFwPhyNc = 5;
  RtlFwPhyFixup = 6;
  RtlFwPhyUnionNc = 7;
  RtlFwPhyUnionNc1 = 8;
  RtlFwPhyUnionNc2 = 9;
  RtlFwPhyUnionUc2 = 10;
  RtlFwPhyUnionUc = 11;
  RtlFwPhyUnionMisc = 12;
  RtlFwPhySpeedUp = 13;
  RtlFwPhyVer = 14;

  { enum tx_csum_stat. }
  TxCsumSuccess = 0;
  TxCsumTso = 1;
  TxCsumNone = 2;

  { include/uapi/linux/ethtool.h's wake options. }
  WakePhy = 1 shl 0;
  WakeUcast = 1 shl 1;
  WakeMcast = 1 shl 2;
  WakeBcast = 1 shl 3;
  WakeArp = 1 shl 4;
  WakeMagic = 1 shl 5;
  WakeMagicSecure = 1 shl 6;
  WakeFilter = 1 shl 7;

  WakeAny = WakePhy or WakeMagic or WakeUcast or WakeBcast or WakeMcast;

  { From the headers r8152.c includes (include/uapi/linux/mii.h,
    mdio.h, if_ether.h, ethtool.h, include/linux/usb/ch9.h). }
  MiiBmcr = $00;
  MiiBmsr = $01;
  MiiAdvertise = $04;
  MiiLpa = $05;
  MiiCtrl1000 = $09;
  BmcrSpeed1000 = $0040;
  BmcrFullDuplex = $0100;
  BmcrAutonegotiationRestart = $0200;
  BmcrPowerDown = $0800;
  BmcrAutonegotiationEnable = $1000;
  BmcrSpeed100 = $2000;
  BmcrSpeed10 = $0000;
  BmcrReset = $8000;
  BmsrLinkStatus = $0004;
  Advertise10Half = $0020;
  Advertise10Full = $0040;
  Advertise100Half = $0080;
  Advertise100Full = $0100;
  AdvertisePauseCap = $0400;
  AdvertisePauseAsym = $0800;
  Advertise1000Half = $0100;
  Advertise1000Full = $0200;
  MdioMmdPcs = 3;
  MdioMmdAn = 7;
  MdioPcsEeeAble = 20;
  MdioAnEeeAdv = 60;
  MdioAnEeeLpable = 61;
  MdioEee100Tx = $0002;
  MdioEee1000T = $0004;
  MdioEee10GT = $0008;
  MdioEee2500T = $0001;
  MdioEee5GT = $0002;
  MdioAn10GbtCtrlAdv2500 = $0080;
  MdioAn10GbtCtrlAdv5G = $0100;
  MdioAn10GbtCtrlAdv10G = $1000;
  MdioAn10GbtStatLp2500 = $0020;
  MdioAn10GbtStatLp5G = $0040;
  MdioAn10GbtStatLp10G = $0800;
  Speed10 = 10;
  Speed100 = 100;
  Speed1000 = 1000;
  Speed2500 = 2500;
  Speed5000 = 5000;
  Speed10000 = 10000;
  DuplexHalf = 0;
  DuplexFull = 1;
  AutonegDisable = 0;
  AutonegEnable = 1;
  EthZlen = 60;
  EthFcsLen = 4;
  EthDataLen = 1500;
  EthMinMtu = 68;
  VlanEthHlen = 18;
  VlanEthFrameLen = 1518;
  EthP8021Q = $8100;
  { struct usb_device's speed (enum usb_device_speed). }
  UsbSpeedLowValue = 1;
  UsbSpeedFullValue = 2;
  UsbSpeedHighValue = 3;
  UsbSpeedWirelessValue = 4;
  UsbSpeedSuperValue = 5;
  UsbSpeedSuperPlusValue = 6;

  { The descriptor sizes (struct rx_desc, tx_desc, rx_desc_v2,
    tx_desc_v2). }
  RxDescBytes = 24;
  TxDescBytes = 8;
  RxDescV2Bytes = 16;
  TxDescV2Bytes = 16;
  { agg_buf_sz. }
  AggBufferBytes = 16384;
  { RTL8152_RMS (VLAN_ETH_FRAME_LEN + ETH_FCS_LEN; RTL8153_RMS names
    an undefined RTL8153_MAX_PACKET and is never used). }
  Rtl8152Rms = VlanEthFrameLen + EthFcsLen;

{ mtu_to_size, size_to_mtu. }
function MtuToSize(Mtu: LongWord): LongWord;
function SizeToMtu(Size: LongWord): LongWord;
{ pwd_dn_scale(x), sd_rise_time(x), fast_snr(x), sysclk_div_expo(x),
  clk_div_expo(x), ups_flags_speed(x), rx_v2_get_len(x),
  tx_v2_set_len(x). }
function PwdDnScale(Value: LongWord): LongWord;
function SdRiseTime(Value: LongWord): LongWord;
function FastSnr(Value: LongWord): LongWord;
function SysclkDivExpo(Value: LongWord): LongWord;
function ClkDivExpo(Value: LongWord): LongWord;
function UpsFlagsSpeed(Value: LongWord): LongWord;
function RxV2GetLength(Value: LongWord): LongWord;
function TxV2SetLength(Value: LongWord): LongWord;
{ is_speed_2500, is_speed_5000, is_speed_10000, is_flow_control. }
function IsSpeed2500(Speed: LongWord): Boolean;
function IsSpeed5000(Speed: LongWord): Boolean;
function IsSpeed10000(Speed: LongWord): Boolean;
function IsFlowControl(Speed: LongWord): Boolean;

implementation

function MinimumOf(Value, Limit: LongWord): LongWord;
begin
  if Value < Limit then
    Result := Value
  else
    Result := Limit;
end;

function MtuToSize(Mtu: LongWord): LongWord;
begin
  Result := Mtu + VlanEthHlen + EthFcsLen;
end;

function SizeToMtu(Size: LongWord): LongWord;
begin
  Result := Size - VlanEthHlen - EthFcsLen;
end;

function PwdDnScale(Value: LongWord): LongWord;
begin
  Result := Value shl 1;
end;

function SdRiseTime(Value: LongWord): LongWord;
begin
  Result := MinimumOf(Value, 7) shl 4;
end;

function FastSnr(Value: LongWord): LongWord;
begin
  Result := MinimumOf(Value, $1FF) shl 7;
end;

function SysclkDivExpo(Value: LongWord): LongWord;
begin
  Result := MinimumOf(Value, 5) shl 8;
end;

function ClkDivExpo(Value: LongWord): LongWord;
begin
  Result := MinimumOf(Value, 5) shl 4;
end;

function UpsFlagsSpeed(Value: LongWord): LongWord;
begin
  Result := Value shl 16;
end;

function RxV2GetLength(Value: LongWord): LongWord;
begin
  Result := (Value and RxLenMask2) shr 17;
end;

function TxV2SetLength(Value: LongWord): LongWord;
begin
  Result := Value shl 4;
end;

function IsSpeed2500(Speed: LongWord): Boolean;
begin
  Result := (Speed and (Speed2500bps or SpeedLinkStatus)) = (Speed2500bps or SpeedLinkStatus);
end;

function IsSpeed5000(Speed: LongWord): Boolean;
begin
  Result := (Speed and (Speed5000bps or SpeedLinkStatus)) = (Speed5000bps or SpeedLinkStatus);
end;

function IsSpeed10000(Speed: LongWord): Boolean;
begin
  Result := (Speed and (Speed10000bps or SpeedLinkStatus)) = (Speed10000bps or SpeedLinkStatus);
end;

function IsFlowControl(Speed: LongWord): Boolean;
begin
  Result := (Speed and (SpeedTxFlow or SpeedRxFlow)) = (SpeedTxFlow or SpeedRxFlow);
end;

end.
