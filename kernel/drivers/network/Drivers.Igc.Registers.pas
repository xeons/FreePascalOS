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
  Intel I225 and I226 Ethernet (Linux 7.3.7's drivers/net/ethernet/
  intel/igc): the register addresses and bits of igc_regs.h,
  igc_defines.h and igc_base.h, converted from the source's #defines in
  their order (IGC_CTRL_RST is IgcCtrlRst, BIT(n) is 1 shl n, GENMASK
  and FIELD_PREP worked out), then the indexed registers (IGC_RXDCTL(n)
  and the others) as functions, the constants of igc.h, igc_hw.h,
  igc_mac.h and igc_leds.c the driver uses, and the device IDs.
}
unit Drivers.Igc.Registers;

{$mode objfpc}

interface

const
  IgcCtrl = $0;
  IgcStatus = $8;
  IgcEecd = $10;
  IgcCtrlExt = $18;
  IgcMdic = $20;
  IgcConnsw = $34;
  IgcVet = $38;
  IgcLedctl = $E00;
  IgcI225Phpm = $E14;
  IgcGphyVersion = $1E;
  IgcRxpbs = $2404;
  IgcTxpbs = $3404;
  IgcEerd = $12014;
  IgcEewr = $12018;
  IgcFcal = $28;
  IgcFcah = $2C;
  IgcFct = $30;
  IgcFcttv = $170;
  IgcFcrtl = $2160;
  IgcFcrth = $2168;
  IgcFcrtv = $2460;
  IgcSwFwSync = $5B5C;
  IgcSwsm = $5B50;
  IgcFwsm = $5B54;
  IgcFactps = $5B30;
  IgcEicr = $1580;
  IgcEics = $1520;
  IgcEims = $1524;
  IgcEimc = $1528;
  IgcEiac = $152C;
  IgcEiam = $1530;
  IgcIcr = $1500;
  IgcIcs = $1504;
  IgcIms = $1508;
  IgcImc = $150C;
  IgcIam = $1510;
  IgcIvar0 = $1700;
  IgcIvarMisc = $1740;
  IgcGpie = $1514;
  IgcMrqc = $5818;
  IgcFhftsl = $5804;
  IgcEtqfFilterEnable = $4000000;
  IgcEtqfQueueEnable = $80000000;
  IgcEtqfQueueShift = $10;
  IgcEtqfQueueMask = $70000;
  IgcEtqfEtypeMask = $FFFF;
  IgcFhftLengthMask = $FF;
  IgcFhftQueueShift = $8;
  IgcFhftQueueMask = $700;
  IgcFhftPrioShift = $10;
  IgcFhftPrioMask = $70000;
  IgcFhftImmInt = $1000000;
  IgcFhftDrop = $2000000;
  IgcFhftslFtslShift = $0;
  IgcFhftslFtslMask = $3;
  IgcRctl = $100;
  IgcRxcsum = $5000;
  IgcRlpml = $5004;
  IgcRfctl = $5008;
  IgcMta = $5200;
  IgcRa = $5400;
  IgcUta = $A000;
  IgcVlanpqf = $55B0;
  IgcTctl = $400;
  IgcTipg = $410;
  IgcMmdac = $D;
  IgcMmdaad = $E;
  IgcCrcerrs = $4000;
  IgcAlgnerrc = $4004;
  IgcRxerrc = $400C;
  IgcMpc = $4010;
  IgcScc = $4014;
  IgcEcol = $4018;
  IgcMcc = $401C;
  IgcLatecol = $4020;
  IgcColc = $4028;
  IgcRerc = $402C;
  IgcDc = $4030;
  IgcTncrs = $4034;
  IgcHtdpmc = $403C;
  IgcRlec = $4040;
  IgcXonrxc = $4048;
  IgcXontxc = $404C;
  IgcXoffrxc = $4050;
  IgcXofftxc = $4054;
  IgcFcruc = $4058;
  IgcPrc64 = $405C;
  IgcPrc127 = $4060;
  IgcPrc255 = $4064;
  IgcPrc511 = $4068;
  IgcPrc1023 = $406C;
  IgcPrc1522 = $4070;
  IgcGprc = $4074;
  IgcBprc = $4078;
  IgcMprc = $407C;
  IgcGptc = $4080;
  IgcGorcl = $4088;
  IgcGorch = $408C;
  IgcGotcl = $4090;
  IgcGotch = $4094;
  IgcRnbc = $40A0;
  IgcRuc = $40A4;
  IgcRfc = $40A8;
  IgcRoc = $40AC;
  IgcRjc = $40B0;
  IgcMgtprc = $40B4;
  IgcMgtpdc = $40B8;
  IgcMgtptc = $40BC;
  IgcTorl = $40C0;
  IgcTorh = $40C4;
  IgcTotl = $40C8;
  IgcToth = $40CC;
  IgcTpr = $40D0;
  IgcTpt = $40D4;
  IgcPtc64 = $40D8;
  IgcPtc127 = $40DC;
  IgcPtc255 = $40E0;
  IgcPtc511 = $40E4;
  IgcPtc1023 = $40E8;
  IgcPtc1522 = $40EC;
  IgcMptc = $40F0;
  IgcBptc = $40F4;
  IgcTsctc = $40F8;
  IgcIac = $4100;
  IgcRpthc = $4104;
  IgcTlpic = $4148;
  IgcRlpic = $414C;
  IgcHgptc = $4118;
  IgcRxdmtc = $4120;
  IgcHgorcl = $4128;
  IgcHgorch = $412C;
  IgcHgotcl = $4130;
  IgcHgotch = $4134;
  IgcLenerrs = $4138;
  IgcTsicr = $B66C;
  IgcTsim = $B674;
  IgcTsauxc = $B640;
  IgcTsyncrxctl = $B620;
  IgcTsynctxctl = $B614;
  IgcTsyncrxcfg = $5F50;
  IgcTssdp = $3C;
  IgcTrgttiml0 = $B644;
  IgcTrgttimh0 = $B648;
  IgcTrgttiml1 = $B64C;
  IgcTrgttimh1 = $B650;
  IgcFreqout0 = $B654;
  IgcFreqout1 = $B658;
  IgcAuxstmpl0 = $B65C;
  IgcAuxstmph0 = $B660;
  IgcAuxstmpl1 = $B664;
  IgcAuxstmph1 = $B668;
  IgcPrmptdrcnt = $4284;
  IgcPrmevnttcnt = $4298;
  IgcPrmevntrcnt = $429C;
  IgcPrmexcprcnt = $42A0;
  IgcPrmexcprcntOooSmdc = $FF;
  IgcPrmexcprcntOooFrameCnt = $FF00;
  IgcPrmexcprcntOooFragCnt = $FF0000;
  IgcPrmexcprcntMissFrameFragCnt = $FF000000;
  IgcTqavctrl = $3570;
  IgcGtxoffset = $3310;
  IgcBasetL = $3314;
  IgcBasetH = $3318;
  IgcQbvcyclet = $331C;
  IgcQbvcycletS = $3320;
  IgcDtxmxpktsz = $355C;
  IgcTxarb = $3354;
  IgcSystiml = $B600;
  IgcSystimh = $B604;
  IgcSystimr = $B6F8;
  IgcTiminca = $B608;
  IgcSystiml1 = $B688;
  IgcSystimh1 = $B68C;
  IgcSystimr1 = $B684;
  IgcTiminca1 = $B690;
  IgcTxstmpl0 = $B618;
  IgcTxstmpl1 = $B698;
  IgcTxstmpl2 = $B6B8;
  IgcTxstmpl3 = $B6D8;
  IgcTxstmph0 = $B61C;
  IgcTxstmph1 = $B69C;
  IgcTxstmph2 = $B6BC;
  IgcTxstmph3 = $B6DC;
  IgcTxstmpl = $B618;
  IgcTxstmph = $B61C;
  IgcTimadj = $B60C;
  IgcPtmCtrl = $12540;
  IgcPtmStat = $12544;
  IgcPtmCycleCtrl = $1254C;
  IgcPtmT1Tim0L = $12558;
  IgcPtmT1Tim0H = $1255C;
  IgcPtmCurrT2L = $1258C;
  IgcPtmCurrT2H = $12590;
  IgcPtmPrevT2L = $12584;
  IgcPtmPrevT2H = $12588;
  IgcPtmPrevT4m1 = $12578;
  IgcPtmCurrT4m1 = $1257C;
  IgcPtmPrevT3m2 = $12580;
  IgcPtmTdelay = $12594;
  IgcPcieDigDelay = $12550;
  IgcPciePhyDelay = $12554;
  IgcManc = $5820;
  IgcSrwr = $12018;
  IgcWuc = $5800;
  IgcWufc = $5808;
  IgcWus = $5810;
  IgcWupl = $5900;
  IgcWufcExt = $580C;
  IgcEeer = $E30;
  IgcIpcnfg = $E38;
  IgcEeeSu = $E34;
  IgcAnegMultigbtAnCtrl = $20;
  IgcAnegEeeAb1 = $3C;
  IgcAnegEeeAb2 = $3E;
  IgcAnegEeeLpAb1 = $3D;
  IgcAnegEeeLpAb2 = $3F;
  IgcLtrc = $1A0;
  IgcLtrminv = $5BB0;
  IgcLtrmaxv = $5BB4;
  ReqTxDescriptorMultiple = $8;
  ReqRxDescriptorMultiple = $8;
  IgcCtrlExtSdp2Dir = $400;
  IgcCtrlExtSdp3Dir = $800;
  IgcCtrlExtDrvLoad = $10000000;
  IgcWucPmeEn = $2;
  IgcWufcLnkc = $1;
  IgcWufcMag = $2;
  IgcWufcEx = $4;
  IgcWufcMc = $8;
  IgcWufcBc = $10;
  IgcWufcFlexHq = $4000;
  IgcWufcFlx0 = $10000;
  IgcWufcFlx1 = $20000;
  IgcWufcFlx2 = $40000;
  IgcWufcFlx3 = $80000;
  IgcWufcFlx4 = $100000;
  IgcWufcFlx5 = $200000;
  IgcWufcFlx6 = $400000;
  IgcWufcFlx7 = $800000;
  IgcWufcFilterMask = $FFC000;
  IgcCtrlAdvd3wuc = $100000;
  IgcWusEx = $4;
  IgcWusArpd = $20;
  IgcWusIpv4 = $40;
  IgcWusIpv6 = $80;
  IgcWusNsd = $400;
  WakePktWus = $4E4;
  IgcWuplMask = $FFF;
  IgcWupmBytes = $80;
  IgcWufcExtFlx8 = $100;
  IgcWufcExtFlx9 = $200;
  IgcWufcExtFlx10 = $400;
  IgcWufcExtFlx11 = $800;
  IgcWufcExtFlx12 = $1000;
  IgcWufcExtFlx13 = $2000;
  IgcWufcExtFlx14 = $4000;
  IgcWufcExtFlx15 = $8000;
  IgcWufcExtFlx16 = $10000;
  IgcWufcExtFlx17 = $20000;
  IgcWufcExtFlx18 = $40000;
  IgcWufcExtFlx19 = $80000;
  IgcWufcExtFlx20 = $100000;
  IgcWufcExtFlx21 = $200000;
  IgcWufcExtFlx22 = $400000;
  IgcWufcExtFlx23 = $800000;
  IgcWufcExtFlx24 = $1000000;
  IgcWufcExtFlx25 = $2000000;
  IgcWufcExtFlx26 = $4000000;
  IgcWufcExtFlx27 = $8000000;
  IgcWufcExtFlx28 = $10000000;
  IgcWufcExtFlx29 = $20000000;
  IgcWufcExtFlx30 = $40000000;
  IgcWufcExtFlx31 = $80000000;
  IgcWufcExtFilterMask = $FFFFFF00;
  CopperLinkUpLimit = $A;
  PhyAutoNegLimit = $2D;
  MasterDisableTimeout = $320;
  IgcCtrlGioMasterDisable = $4;
  IgcStatusGioMasterEnable = $80000;
  IgcRahRahMask = $FFFF;
  IgcRahAselMask = $30000;
  IgcRahAselSrcAddr = $10000;
  IgcRahQselMask = $C0000;
  IgcRahQselShift = $12;
  IgcRahQselEnable = $10000000;
  IgcRahAv = $80000000;
  IgcRalMacAddrLen = $4;
  IgcRahMacAddrLen = $2;
  IgcSuccess = $0;
  IgcErrNvm = $1;
  IgcErrPhy = $2;
  IgcErrConfig = $3;
  IgcErrParam = $4;
  IgcErrMacInit = $5;
  IgcErrReset = $9;
  IgcErrMasterRequestsPending = $A;
  IgcErrBlkPhyReset = $C;
  IgcErrSwfwSync = $D;
  IgcCtrlFd = $1;
  IgcCtrlRst = $4000000;
  IgcCtrlPhyRst = $80000000;
  IgcCtrlSlu = $40;
  IgcCtrlSpeedMask = $700;
  IgcCtrlSpeed10 = $0;
  IgcCtrlSpeed100 = $100;
  IgcCtrlFrcspd = $800;
  IgcCtrlFrcdpx = $1000;
  IgcCtrlVme = $40000000;
  IgcCtrlRfce = $8000000;
  IgcCtrlTfce = $10000000;
  IgcCtrlSdp0Dir = $400000;
  IgcCtrlSdp1Dir = $800000;
  MaxJumboFrameSize = $2600;
  IgcPba34k = $22;
  IgcSwsmSmbi = $1;
  IgcSwsmSwesmbi = $2;
  IgcSwfwEepSm = $1;
  IgcSwfwPhy0Sm = $2;
  NwayAr10tHdCaps = $20;
  NwayAr10tFdCaps = $40;
  NwayAr100txHdCaps = $80;
  NwayAr100txFdCaps = $100;
  NwayArPause = $400;
  NwayArAsmDir = $800;
  NwayLparPause = $400;
  NwayLparAsmDir = $800;
  Cr1000tHdCaps = $100;
  Cr1000tFdCaps = $200;
  Sr1000tRemoteRxStatus = $1000;
  StandardAnRegMask = $7;
  MmdDevaddrShift = $10;
  Cr2500tFdCaps = $80;
  AutoReadDoneTimeout = $A;
  IgcEecdAutoRd = $200;
  IgcEecdReq = $40;
  IgcEecdGnt = $80;
  IgcEecdAddrBits = $400;
  IgcNvmGrantAttempts = $3E8;
  IgcEecdSizeExMask = $7800;
  IgcEecdSizeExShift = $B;
  IgcEecdFlupdI225 = $800000;
  IgcEecdFludoneI225 = $4000000;
  IgcEecdFlashDetectedI225 = $80000;
  IgcFludoneAttempts = $4E20;
  IgcEerdEewrMaxCount = $200;
  IgcNvmRwRegData = $10;
  IgcNvmRwRegDone = $2;
  IgcNvmRwRegStart = $1;
  IgcNvmRwAddrShift = $2;
  IgcNvmPollRead = $0;
  IgcNvmDevStarter = $5;
  NvmChecksumReg = $3F;
  NvmSum = $BABA;
  NvmWordSizeBaseShift = $6;
  IgcCollisionThreshold = $F;
  IgcCtShift = $4;
  IgcCollisionDistance = $3F;
  IgcColdShift = $C;
  IgcStatusFd = $1;
  IgcStatusLu = $2;
  IgcStatusFuncMask = $C;
  IgcStatusFuncShift = $2;
  IgcStatusTxoff = $10;
  IgcStatusSpeed100 = $40;
  IgcStatusSpeed1000 = $80;
  IgcStatusSpeed2500 = $400000;
  Speed10 = $A;
  Speed100 = $64;
  Speed1000 = $3E8;
  Speed2500 = $9C4;
  HalfDuplex = $1;
  FullDuplex = $2;
  Advertise10Half = $1;
  Advertise10Full = $2;
  Advertise100Half = $4;
  Advertise100Full = $8;
  Advertise1000Half = $10;
  Advertise1000Full = $20;
  Advertise2500Half = $40;
  Advertise2500Full = $80;
  IgcAllSpeedDuplex2500 = $AF;
  AutonegAdvertiseSpeedDefault2500 = $AF;
  IgcIcrTxdw = $1;
  IgcIcrTxqe = $2;
  IgcIcrLsc = $4;
  IgcIcrRxseq = $8;
  IgcIcrRxdmt0 = $10;
  IgcIcrRxo = $40;
  IgcIcrRxt0 = $80;
  IgcIcrTs = $80000;
  IgcIcrDrsta = $40000000;
  IgcIcrIntAsserted = $80000000;
  IgcIcsRxt0 = $80;
  IgcImsTxdw = $1;
  IgcImsRxseq = $8;
  IgcImsLsc = $4;
  IgcImsDrsta = $40000000;
  IgcImsRxt0 = $80;
  IgcImsRxdmt0 = $10;
  IgcImsTs = $80000;
  IgcQvectorMask = $7FFC;
  IgcItrValMask = $4;
  IgcIcsLsc = $4;
  IgcIcsRxdmt0 = $10;
  IgcIcrDoutsync = $10000000;
  IgcEitrCntIgnr = $80000000;
  IgcIvarValid = $80;
  IgcGpieNsicr = $1;
  IgcGpieMsixMode = $10;
  IgcGpieEiame = $40000000;
  IgcGpiePba = $80000000;
  IgcRxdStatDd = $1;
  IgcTxdDtypD = $100000;
  IgcTxdDtypC = $0;
  IgcTxdPoptsIxsm = $1;
  IgcTxdPoptsTxsm = $2;
  IgcTxdPoptsSmdMask = $3000;
  IgcTxdCmdEop = $1000000;
  IgcTxdCmdIc = $4000000;
  IgcTxdCmdDext = $20000000;
  IgcTxdCmdVle = $40000000;
  IgcTxdStatDd = $1;
  IgcTxdCmdTcp = $1000000;
  IgcTxdCmdIp = $2000000;
  IgcTxdCmdTse = $4000000;
  IgcTxdExtcmdTstamp = $10;
  IgcTxdPtp2Timer1 = $20;
  IgcAdvtxdL4lenShift = $8;
  IgcAdvtxdMssShift = $10;
  IgcAdvtxdTsnCntxFirst = $80;
  IgcTctlEn = $2;
  IgcTctlPsp = $8;
  IgcTctlCt = $FF0;
  IgcTctlCold = $3FF000;
  IgcTctlRtlc = $1000000;
  FlowControlAddressLow = $C28001;
  FlowControlAddressHigh = $100;
  FlowControlType = $8808;
  IgcFcrtlXone = $80000000;
  IgcMancRcvTcoEn = $20000;
  IgcMancBlkPhyRstOnIde = $40000;
  IgcRctlRst = $1;
  IgcRctlEn = $2;
  IgcRctlSbp = $4;
  IgcRctlUpe = $8;
  IgcRctlMpe = $10;
  IgcRctlLpe = $20;
  IgcRctlLbmMac = $40;
  IgcRctlLbmTcvr = $C0;
  IgcRctlRdmtsHalf = $0;
  IgcRctlBam = $8000;
  IgcSrrctlTimestamp = $40000000;
  IgcRxdStatSmdTypeV = $1;
  IgcRxdStatSmdTypeR = $2;
  IgcRxdStatEop = $2;
  IgcRxdStatIxsm = $4;
  IgcRxdStatUdpcs = $10;
  IgcRxdStatTcpcs = $20;
  IgcRxdStatVp = $8;
  IgcRxdextStaterrLb = $40000;
  IgcRxdadvStatSmdTypeMask = $6000;
  IgcRxdadvStatTsip = $8000;
  IgcRxdextStaterrL4e = $20000000;
  IgcRxdextStaterrIpe = $40000000;
  IgcRxdextStaterrRxe = $80000000;
  IgcMrqcEnableRssMq = $2;
  IgcMrqcRssFieldIpv4Tcp = $10000;
  IgcMrqcRssFieldIpv4 = $20000;
  IgcMrqcRssFieldIpv6TcpEx = $40000;
  IgcMrqcRssFieldIpv6 = $100000;
  IgcMrqcRssFieldIpv6Tcp = $200000;
  IgcMrqcRssFieldIpv4Udp = $400000;
  IgcMrqcRssFieldIpv6Udp = $800000;
  IgcMrqcDefaultQueueMask = $38;
  IgcRfctlIpv6ExDis = $10000;
  IgcRfctlLef = $40000;
  IgcRctlSz256 = $30000;
  IgcRctlMoShift = $C;
  IgcRctlCfien = $80000;
  IgcRctlDpf = $400000;
  IgcRctlPmcf = $800000;
  IgcRctlSecrc = $4000000;
  IgcRxpbsizeExpMask = $3F;
  IgcBmc2ospbsizeMask = $FC0;
  IgcRxpbsizeBeMask = $3F000;
  IgcRxpbsCfgTsEnMask = $80000000;
  IgcRxpbsCfgTsEn = $80000000;
  IgcRxpbsizeExpBmcDefault = $A2;
  IgcRxpbsizeExpBmcBeTsn = $F08F;
  IgcTxpb0sizeMask = $3F;
  IgcTxpb1sizeMask = $FC0;
  IgcTxpb2sizeMask = $3F000;
  IgcTxpb3sizeMask = $FC0000;
  IgcOs2bmcpbsizeMask = $3F000000;
  IgcTxpbsizeDefault = $4000014;
  IgcTxpbsizeTsn = $4145145;
  IgcDtxmxpktszTsn = $19;
  IgcDtxmxpktszDefault = $98;
  IgcRetxCtl = $41C;
  IgcRetxCtlWatermarkMask = $F;
  IgcRetxCtlQbvfullthShift = $8;
  IgcRetxCtlQbvfullen = $1000;
  IgcTxoffsetSpeed10 = $34BC;
  IgcTxoffsetSpeed100 = $578;
  IgcTxoffsetSpeed1000 = $12C;
  IgcTxoffsetSpeed2500 = $578;
  IgcTsicrSysWrap = $1;
  IgcTsicrTxts = $2;
  IgcTsicrTt0 = $8;
  IgcTsicrTt1 = $10;
  IgcTsicrAutt0 = $20;
  IgcTsicrAutt1 = $40;
  IgcTsicrInterrupts = $2;
  IgcFtqfVfBp = $8000;
  IgcFtqf1588TimeStamp = $8000000;
  IgcFtqfMask = $F0000000;
  IgcFtqfMaskProtoBp = $10000000;
  IgcTsyncrxctlTypeMask = $E;
  IgcTsyncrxctlTypeL2V2 = $0;
  IgcTsyncrxctlTypeL4V1 = $2;
  IgcTsyncrxctlTypeL2L4V2 = $4;
  IgcTsyncrxctlTypeAll = $8;
  IgcTsyncrxctlTypeEventV2 = $A;
  IgcTsyncrxctlEnabled = $10;
  IgcTsyncrxctlSyscfi = $20;
  IgcTsyncrxctlRxsynsig = $400;
  IgcTsyncrxcfgPtpV1CtrltMask = $FF;
  IgcTsyncrxcfgPtpV1SyncMessage = $0;
  IgcTsyncrxcfgPtpV1DelayReqMessage = $1;
  IgcImirClearMask = $F001FFFF;
  IgcImirPortBypass = $20000;
  IgcImirPriorityShift = $1D;
  IgcImirextClearMask = $7FFFF;
  IgcImirextCtrlBp = $80000;
  IgcImirextSizeBp = $1000;
  IgcTsynctxctlTxtt0 = $1;
  IgcTsynctxctlTxtt1 = $2;
  IgcTsynctxctlTxtt2 = $4;
  IgcTsynctxctlTxtt3 = $8;
  IgcTsynctxctlEnabled = $10;
  IgcTsynctxctlMaxAllowedDlyMask = $F000;
  IgcTsynctxctlSyncCompErr = $20000000;
  IgcTsynctxctlSyncComp = $40000000;
  IgcTsynctxctlStartSync = $80000000;
  IgcTsynctxctlTxsynsig = $20;
  IgcTsynctxctlTxttAny = $F;
  IgcAuxIoTimerSelSystim0 = $0;
  IgcAuxIoTimerSelSystim1 = $40000000;
  IgcAuxIoTimerSelSystim2 = $80000000;
  IgcAuxIoTimerSelSystim3 = $C0000000;
  IgcTtIoTimerSelSystim0 = $0;
  IgcTtIoTimerSelSystim1 = $40000000;
  IgcTtIoTimerSelSystim2 = $80000000;
  IgcTtIoTimerSelSystim3 = $C0000000;
  IgcTsauxcEnTt0 = $1;
  IgcTsauxcEnTt1 = $2;
  IgcTsauxcEnClk0 = $4;
  IgcTsauxcSt0 = $10;
  IgcTsauxcEnClk1 = $20;
  IgcTsauxcSt1 = $80;
  IgcTsauxcEnTs0 = $100;
  IgcTsauxcAutt0 = $200;
  IgcTsauxcEnTs1 = $400;
  IgcTsauxcAutt1 = $800;
  IgcTsauxcPlsg = $20000;
  IgcTsauxcDisable1 = $8000000;
  IgcTsauxcDisable2 = $10000000;
  IgcTsauxcDisable3 = $20000000;
  IgcTsauxcDisTsClear = $40000000;
  IgcTsauxcDisable0 = $80000000;
  IgcAux0SelSdp0 = $0;
  IgcAux0SelSdp1 = $1;
  IgcAux0SelSdp2 = $2;
  IgcAux0SelSdp3 = $3;
  IgcAux0TsSdpEn = $4;
  IgcAux1SelSdp0 = $0;
  IgcAux1SelSdp1 = $8;
  IgcAux1SelSdp2 = $10;
  IgcAux1SelSdp3 = $18;
  IgcAux1TsSdpEn = $20;
  IgcTsSdp0SelTt0 = $0;
  IgcTsSdp0SelTt1 = $40;
  IgcTsSdp0SelFc0 = $80;
  IgcTsSdp0SelFc1 = $C0;
  IgcTsSdp0En = $100;
  IgcTsSdp1SelTt0 = $0;
  IgcTsSdp1SelTt1 = $200;
  IgcTsSdp1SelFc0 = $400;
  IgcTsSdp1SelFc1 = $600;
  IgcTsSdp1En = $800;
  IgcTsSdp2SelTt0 = $0;
  IgcTsSdp2SelTt1 = $1000;
  IgcTsSdp2SelFc0 = $2000;
  IgcTsSdp2SelFc1 = $3000;
  IgcTsSdp2En = $4000;
  IgcTsSdp3SelTt0 = $0;
  IgcTsSdp3SelTt1 = $8000;
  IgcTsSdp3SelFc0 = $10000;
  IgcTsSdp3SelFc1 = $18000;
  IgcTsSdp3En = $20000;
  IgcTqavctrlTransmitModeTsn = $1;
  IgcTqavctrlPreemptEna = $2;
  IgcTqavctrlEnhancedQav = $8;
  IgcTqavctrlFutscddis = $80;
  IgcTqavctrlMinFragMask = $C000;
  IgcTxqctlQueueModeLauncht = $1;
  IgcTxqctlStrictCycle = $2;
  IgcTxqctlStrictEnd = $4;
  IgcTxqctlPreemptible = $8;
  IgcTxqctlQavSelMask = $C0;
  IgcTxqctlQavSelCbs0 = $80;
  IgcTxqctlQavSelCbs1 = $C0;
  IgcTqavccIdleslopeMask = $FFFF;
  IgcTqavccKeepCredits = $40000000;
  IgcMaxSrQueues = $2;
  IgcTxarbTxqPrio0Mask = $3;
  IgcTxarbTxqPrio1Mask = $C;
  IgcTxarbTxqPrio2Mask = $30;
  IgcTxarbTxqPrio3Mask = $C0;
  IgcRxcsumCrcofl = $800;
  IgcRxcsumPcsd = $2000;
  IgcPtmCtrlStartNow = $20000000;
  IgcPtmCtrlEn = $40000000;
  IgcPtmCtrlTrig = $80000000;
  IgcPtmShortCycDefault = $4;
  IgcPtmCycTimeDefault = $5;
  IgcPtmTimeoutDefault = $FF;
  IgcPcieDigDelayDefault = $1440000;
  IgcPciePhyDelayDefault = $40900000;
  IgcTimadjAdjustMeth = $40000000;
  IgcPtmStatValid = $1;
  IgcPtmStatRetErr = $2;
  IgcPtmStatBadPtmRes = $4;
  IgcPtmStatT4m1Ovfl = $8;
  IgcPtmStatAdjust1st = $10;
  IgcPtmStatAdjustCyc = $20;
  IgcPtmStatAll = $3F;
  IgcPtmCycleCtrlAutoCycEn = $80000000;
  GpyMmdMask = $FFFF0000;
  GpyMmdShift = $10;
  GpyRegMask = $FFFF;
  IgcMmdacFuncData = $4000;
  IgcFactpsMngcg = $20000000;
  IgcFwsmModeMask = $E;
  IgcFwsmModeShift = $1;
  IgcMancSmbusEn = $1;
  IgcMancAsfEn = $2;
  PhyRevisionMask = $FFFFFFF0;
  MaxPhyRegAddress = $1F;
  IgcGenPollTimeout = $780;
  MiiCrSpeedMask = $2040;
  MiiCrSpeed10 = $0;
  MiiCrSpeed100 = $2000;
  MiiCrDuplexEn = $100;
  MiiCrRestartAutoNeg = $200;
  MiiCrPowerDown = $800;
  MiiCrAutoNegEn = $1000;
  MiiSrLinkStatus = $4;
  MiiSrAutonegComplete = $20;
  IgcPhyRstComp = $100;
  PhyControl = $0;
  PhyStatus = $1;
  PhyId1 = $2;
  PhyId2 = $3;
  PhyAutonegAdv = $4;
  PhyLpAbility = $5;
  Phy1000tCtrl = $9;
  Phy1000tStatus = $A;
  IgcMdicDataMask = $FFFF;
  IgcMdicRegMask = $1F0000;
  IgcMdicRegShift = $10;
  IgcMdicPhyMask = $3E00000;
  IgcMdicPhyShift = $15;
  IgcMdicOpWrite = $4000000;
  IgcMdicOpRead = $8000000;
  IgcMdicReady = $10000000;
  IgcMdicError = $40000000;
  IgcEee2500btMask = $1;
  IgcEee1000btMask = $4;
  IgcEee100btMask = $2;
  IgcLpEee2500btMask = $1;
  IgcLpEee1000btMask = $4;
  IgcLpEee100btMask = $2;
  IgcN0Queue = -1;
  IgcMaxMacHdrLen = $7F;
  IgcMaxNetworkHdrLen = $1FF;
  IgcVlanpqfQueueMask = $3;
  IgcAdvtxdMaclenShift = $9;
  IgcAdvtxdTucmdIpv4 = $400;
  IgcAdvtxdTucmdL4tTcp = $800;
  IgcAdvtxdTucmdL4tSctp = $1000;
  MaxMtaReg = $80;
  IgcIpcnfgEee25gAn = $10;
  IgcIpcnfgEee1gAn = $8;
  IgcIpcnfgEee100mAn = $4;
  IgcEeerEeeNeg = $20000000;
  IgcEeerTxLpiEn = $10000;
  IgcEeerRxLpiEn = $20000;
  IgcEeerLpiFc = $40000;
  IgcEeeSuLpiClkStp = $800000;
  IgcLtrcEeemsEn = $20;
  IgcRxpbsSizeI225Mask = $3F;
  IgcTwSystem1000Mask = $FF;
  IgcTwSystem100Mask = $FF00;
  IgcTwSystem100Shift = $8;
  IgcLtrminvScale1024 = $2;
  IgcLtrminvScale32768 = $3;
  IgcLtrmaxvScale1024 = $2;
  IgcLtrmaxvScale32768 = $3;
  IgcLtrminvLtrvMask = $3FF;
  IgcLtrmaxvLtrvMask = $3FF;
  IgcLtrminvLsnpReq = $8000;
  IgcLtrminvScaleShift = $A;
  IgcLtrmaxvLsnpReq = $8000;
  IgcLtrmaxvScaleShift = $A;
  IgcAdvtxdMacTstamp = $80000;
  IgcAdvtxdTstampReg1 = $10000;
  IgcAdvtxdTstampReg2 = $20000;
  IgcAdvtxdTstampReg3 = $30000;
  IgcAdvtxdTstampTimer1 = $10000;
  IgcAdvtxdTstampTimer2 = $20000;
  IgcAdvtxdTstampTimer3 = $30000;
  IgcAdvtxdDtypCtxt = $200000;
  IgcAdvtxdDtypData = $300000;
  IgcAdvtxdDcmdEop = $1000000;
  IgcAdvtxdDcmdIfcs = $2000000;
  IgcAdvtxdDcmdRs = $8000000;
  IgcAdvtxdDcmdDext = $20000000;
  IgcAdvtxdDcmdVle = $40000000;
  IgcAdvtxdDcmdTse = $80000000;
  IgcAdvtxdPaylenMask = $FFFFC000;
  IgcAdvtxdPaylenShift = $E;
  IgcRarEntries = $10;
  IgcSrrctlBsizepktMask = $7F;
  IgcSrrctlBsizehdrMask = $3F00;
  IgcSrrctlDesctypeMask = $E000000;
  IgcSrrctlDesctypeAdvOnebuf = $2000000;
  ImsEnableMask = $9D;
  IgcImsDoutsync = $10000000;

  { igc_hw.h: the device IDs (igc_main.c's igc_pci_tbl takes all of them). }
  IgcDevIdI225Lm = $15F2;
  IgcDevIdI225V = $15F3;
  IgcDevIdI225I = $15F8;
  IgcDevIdI220V = $15F7;
  IgcDevIdI225K = $3100;
  IgcDevIdI225K2 = $3101;
  IgcDevIdI226K = $3102;
  IgcDevIdI225Lmvp = $5502;
  IgcDevIdI226Lmvp = $5503;
  IgcDevIdI225It = $0D9F;
  IgcDevIdI226Lm = $125B;
  IgcDevIdI226V = $125C;
  IgcDevIdI226It = $125D;
  IgcDevIdI221V = $125E;
  IgcDevIdI226BlankNvm = $125F;
  IgcDevIdI225BlankNvm = $15FD;

  { igc_mac.h: enum igc_mng_mode. }
  IgcMngModeNone = 0;
  IgcMngModeAsf = 1;
  IgcMngModePt = 2;
  IgcMngModeIpmi = 3;
  IgcMngModeHostIfOnly = 4;

  { igc.h. }
  IgcMaxRxQueues = 4;
  IgcMaxTxQueues = 4;
  MaxQVectors = 8;
  MaxStdJumboFrameSize = 9216;
  IgcRetaSize = 128;
  IgcRssKeySize = 40;
  IgcRssTypeMask = $0F;
  IgcStartItr = 648;
  Igc4kItr = 980;
  Igc20kItr = 196;
  Igc70kItr = 56;
  IgcDefaultItr = 3;
  NonQVectors = 1;
  IgcDefaultTxd = 256;
  IgcDefaultTxWork = 128;
  IgcDefaultRxd = 256;
  IgcRxbuffer256 = 256;
  IgcRxbuffer2048 = 2048;
  IgcRxbuffer3072 = 3072;
  IgcRxHdrLen = IgcRxbuffer256;
  IgcRxdctlPthresh = 8;
  IgcRxdctlHthresh = 8;
  IgcRxdctlWthresh = 4;
  IgcRxdctlQueueEnable = $02000000;
  IgcRxdctlSwflush = $04000000;
  IgcTxdctlQueueEnable = $02000000;
  IgcTxdctlSwflush = $04000000;
  IgcTsHdrLen = 16;
  { IGC_MAX_FRAME_BUILD_SKB for 4 KiB pages: SKB_WITH_OVERHEAD(2048)
    (2048 less the 320 bytes of an x86-64 skb_shared_info) less
    IGC_SKB_PAD (NET_SKB_PAD 64, NET_IP_ALIGN 0) less IGC_TS_HDR_LEN. }
  IgcMaxFrameBuildSkb = 2048 - 320 - 64 - IgcTsHdrLen;
  IgcRxBufferWrite = 16;
  IgcMaxTxdPwr = 15;
  IgcMaxDataPerTxd = 1 shl IgcMaxTxdPwr;
  { DESC_NEEDED: MAX_SKB_FRAGS (17) + 4. }
  DescNeeded = 17 + 4;
  IgcTxdDcmd = IgcAdvtxdDcmdEop or IgcAdvtxdDcmdRs;
  { igc_main.c's enum latency_range. }
  LowestLatency = 0;
  LowLatency = 1;
  BulkLatency = 2;
  LatencyInvalid = 255;
  { The adapter's flags (igc.h). }
  IgcFlagHasMsi = 1 shl 0;
  IgcFlagQueuePairs = 1 shl 3;
  IgcFlagDmac = 1 shl 4;
  IgcFlagRssFieldIpv4Udp = 1 shl 6;
  IgcFlagRssFieldIpv6Udp = 1 shl 7;
  IgcFlagWolSupported = 1 shl 8;
  IgcFlagNeedLinkUpdate = 1 shl 9;
  IgcFlagHasMsix = 1 shl 13;
  IgcFlagEee = 1 shl 14;
  IgcFlagVlanPromisc = 1 shl 15;

  { igc_leds.c. }
  IgcNumLeds = 3;
  IgcLedctlLed0ModeShift = 0;
  IgcLedctlLed0ModeMask = $0000000F;
  IgcLedctlLed0Blink = 1 shl 7;
  IgcLedctlLed1ModeShift = 8;
  IgcLedctlLed1ModeMask = $00000F00;
  IgcLedctlLed1Blink = 1 shl 15;
  IgcLedctlLed2ModeShift = 16;
  IgcLedctlLed2ModeMask = $000F0000;
  IgcLedctlLed2Blink = 1 shl 23;
  IgcLedctlModeOn = $00;
  IgcLedctlModeOff = $01;
  IgcLedctlModeLink10 = $05;
  IgcLedctlModeLink100 = $06;
  IgcLedctlModeLink1000 = $07;
  IgcLedctlModeLink2500 = $08;
  IgcLedctlModeActivity = $0B;

  { The Ethernet constants igc uses (if_ether.h, if_vlan.h, ethtool.h). }
  EthHlen = 14;
  EthFcsLen = 4;
  VlanHlen = 4;
  EthZlen = 60;
  EthFrameLen = 1514;
  EthP8021q = $8100;

{ The indexed registers (igc_regs.h's macros with an argument). }
function IgcEitr(Vector: LongWord): LongWord; inline;
function IgcReta(Index: LongWord): LongWord; inline;
function IgcRssrk(Index: LongWord): LongWord; inline;
function IgcSrrctl(Queue: LongWord): LongWord; inline;
function IgcPsrtype(Index: LongWord): LongWord; inline;
function IgcRdbal(Queue: LongWord): LongWord; inline;
function IgcRdbah(Queue: LongWord): LongWord; inline;
function IgcRdlen(Queue: LongWord): LongWord; inline;
function IgcRdh(Queue: LongWord): LongWord; inline;
function IgcRdt(Queue: LongWord): LongWord; inline;
function IgcRxdctl(Queue: LongWord): LongWord; inline;
function IgcRqdpc(Queue: LongWord): LongWord; inline;
function IgcRal(Index: LongWord): LongWord; inline;
function IgcRah(Index: LongWord): LongWord; inline;
function IgcTdbal(Queue: LongWord): LongWord; inline;
function IgcTdbah(Queue: LongWord): LongWord; inline;
function IgcTdlen(Queue: LongWord): LongWord; inline;
function IgcTdh(Queue: LongWord): LongWord; inline;
function IgcTdt(Queue: LongWord): LongWord; inline;
function IgcTxdctl(Queue: LongWord): LongWord; inline;
function IgcWupmReg(Index: LongWord): LongWord; inline;
{ IGC_SRRCTL_BSIZEPKT and IGC_SRRCTL_BSIZEHDR (sizes in bytes). }
function IgcSrrctlBsizepkt(Bytes: LongWord): LongWord; inline;
function IgcSrrctlBsizehdr(Bytes: LongWord): LongWord; inline;
{ IGC_TXDCTL_PTHRESH, _HTHRESH, _WTHRESH. }
function IgcTxdctlPthresh(Value: LongWord): LongWord; inline;
function IgcTxdctlHthresh(Value: LongWord): LongWord; inline;
function IgcTxdctlWthresh(Value: LongWord): LongWord; inline;

implementation

function IgcEitr(Vector: LongWord): LongWord;
begin
  Result := $01680 + 4 * Vector;
end;

function IgcReta(Index: LongWord): LongWord;
begin
  Result := $05C00 + Index * 4;
end;

function IgcRssrk(Index: LongWord): LongWord;
begin
  Result := $05C80 + Index * 4;
end;

function IgcSrrctl(Queue: LongWord): LongWord;
begin
  Result := $0C00C + Queue * $40;
end;

function IgcPsrtype(Index: LongWord): LongWord;
begin
  Result := $05480 + Index * 4;
end;

function IgcRdbal(Queue: LongWord): LongWord;
begin
  Result := $0C000 + Queue * $40;
end;

function IgcRdbah(Queue: LongWord): LongWord;
begin
  Result := $0C004 + Queue * $40;
end;

function IgcRdlen(Queue: LongWord): LongWord;
begin
  Result := $0C008 + Queue * $40;
end;

function IgcRdh(Queue: LongWord): LongWord;
begin
  Result := $0C010 + Queue * $40;
end;

function IgcRdt(Queue: LongWord): LongWord;
begin
  Result := $0C018 + Queue * $40;
end;

function IgcRxdctl(Queue: LongWord): LongWord;
begin
  Result := $0C028 + Queue * $40;
end;

function IgcRqdpc(Queue: LongWord): LongWord;
begin
  Result := $0C030 + Queue * $40;
end;

function IgcRal(Index: LongWord): LongWord;
begin
  Result := $05400 + Index * $08;
end;

function IgcRah(Index: LongWord): LongWord;
begin
  Result := $05404 + Index * $08;
end;

function IgcTdbal(Queue: LongWord): LongWord;
begin
  Result := $0E000 + Queue * $40;
end;

function IgcTdbah(Queue: LongWord): LongWord;
begin
  Result := $0E004 + Queue * $40;
end;

function IgcTdlen(Queue: LongWord): LongWord;
begin
  Result := $0E008 + Queue * $40;
end;

function IgcTdh(Queue: LongWord): LongWord;
begin
  Result := $0E010 + Queue * $40;
end;

function IgcTdt(Queue: LongWord): LongWord;
begin
  Result := $0E018 + Queue * $40;
end;

function IgcTxdctl(Queue: LongWord): LongWord;
begin
  Result := $0E028 + Queue * $40;
end;

function IgcWupmReg(Index: LongWord): LongWord;
begin
  Result := $05A00 + Index * 4;
end;

function IgcSrrctlBsizepkt(Bytes: LongWord): LongWord;
begin
  Result := (Bytes div 1024) and IgcSrrctlBsizepktMask;
end;

function IgcSrrctlBsizehdr(Bytes: LongWord): LongWord;
begin
  Result := ((Bytes div 64) shl 8) and IgcSrrctlBsizehdrMask;
end;

function IgcTxdctlPthresh(Value: LongWord): LongWord;
begin
  Result := Value and $1F;
end;

function IgcTxdctlHthresh(Value: LongWord): LongWord;
begin
  Result := (Value shl 8) and $1F00;
end;

function IgcTxdctlWthresh(Value: LongWord): LongWord;
begin
  Result := (Value shl 16) and $1F0000;
end;

end.
