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

  Translated in part from Linux's rtw89 driver
  (drivers/net/wireless/realtek/rtw89), dual licensed GPL-2.0 OR
  BSD-3-Clause, used here under its BSD licence:

  Copyright (c) 2019-2025 Realtek Corporation
  All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted provided that the following conditions
  are met:

  1. Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer.
  2. Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in the
     documentation and/or other materials provided with the distribution.
  3. Neither the name of the copyright holder nor the names of its
     contributors may be used to endorse or promote products derived
     from this software without specific prior written permission.

  THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
  "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
  LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
  A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
  HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
  SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
  LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
  DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
  THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
  OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
}

{
  The registers and fields the RTL8852B's RF calibrations use (rtw89's
  reg.h names: R_* as Reg*, B_* as Bit*, the RF registers RR_* and
  their fields as Rf*), with the masks of phy.h (MASKDWORD, ...).
}
unit RealtekWireless.CalibrationRegisters;

{$mode objfpc}

interface

const
  MaskDword = $FFFFFFFF;
  MaskHighWord = $FFFF0000;
  MaskLowWord = $0000FFFF;
  MaskByte0 = $000000FF;
  MaskByte1 = $0000FF00;
  MaskByte2 = $00FF0000;
  MaskByte3 = $FF000000;
  { RFREG_MASK: the 20 bits of an RF register. }
  RfRegisterMask = $FFFFF;
  { RFREG_MASKRXBB and RFREG_MASKMODE of rtw8852b_rfk.c. }
  RfRegisterMaskRxbb = $003E0;
  RfRegisterMaskMode = $F0000;
  { INV_RF_DATA. }
  InvalidRfData = $FFFFFFFF;

  { BB (rtw89_phy_write32: offsets from the BB base) and MAC registers. }
  RegAddck0 = $C0F4;
  RegAddck0d = $C0F0;
  RegAddck1 = $C1F4;
  RegAddck1d = $C1F0;
  RegAddckr0 = $C0FC;
  RegAddckr1 = $C1FC;
  RegAnapar = $32C;
  RegAnaparPw15 = $30C;
  RegPhyregSet = $8040;
  RegBtDynDcEstEnV1 = $4420;
  RegCfirLut = $8154;
  RegCfirSys = $8120;
  RegChbwModV1 = $49C4;
  RegCirst = $35C;
  RegCoefSel = $8104;
  RegDack10 = $C100;
  RegDack10s = $C15C;
  RegDack11 = $C120;
  RegDack11s = $C180;
  RegDackBias00 = $C048;
  RegDackBias01 = $C06C;
  RegDackBias10 = $C148;
  RegDackBias11 = $C16C;
  RegDackDadck00 = $C060;
  RegDackDadck01 = $C084;
  RegDackDadck10 = $C160;
  RegDackDadck11 = $C184;
  RegDackS0p0 = $C040;
  RegDackS0p1 = $C064;
  RegDackS0p2 = $C05C;
  RegDackS0p3 = $C080;
  RegDackS1p0 = $C140;
  RegDackS1p1 = $C164;
  RegDbg32D = $1730;
  RegDcof0 = $C000;
  RegDcof8 = $C020;
  RegDpdBf = $44A0;
  RegDpdBnd = $81B4;
  RegDpdCh0 = $81AC;
  RegDpdCh0a = $81BC;
  RegDpdCom = $81C8;
  RegDpdV1 = $81A0;
  RegDpkCfg2 = $80BC;
  RegDpkCfg3 = $80C0;
  RegDpkTrk = $80F0;
  RegDrckFh = $C094;
  RegDrckRs = $C0D0;
  RegDrckV1 = $C0CC;
  RegFc0BwV1 = $49C0;
  RegGntBtWgtEn = $C6C;
  RegIqkch = $9FE4;
  RegIqkDif4 = $802C;
  RegIqkinf = $9FE0;
  RegIqkinf2 = $9FE8;
  RegIqkRes = $8124;
  RegIqrsn = $8220;
  RegKipIqp = $81CC;
  RegKipMod = $8078;
  RegKipRpt1 = $80D4;
  RegKipSyscfg = $8088;
  RegKpathCfg = $80D0;
  RegLdlNorm = $80A0;
  RegLoadCoef = $81DC;
  RegMacSel = $9A4;
  RegMdpkRxDck = $8074;
  RegMdpkSync = $8070;
  RegNctlCfg = $8000;
  RegNctlN1 = $8010;
  RegNctlRpt = $8008;
  RegP0CfchBw1 = $C0D8;
  RegP0Nrbw = $12B8;
  RegP0Rfctm = $5864;
  RegP0RfctmRdy = $4000000;
  RegP0Rfmode = $12AC;
  RegP0RfmodeFtmRx = $12B0;
  RegP0Rxck = $12A0;
  RegP0Tmeter = $5810;
  RegP0TssiAlim1 = $5630;
  RegP0TssiAlim2 = $563C;
  RegP0TssiAlim3 = $5634;
  RegP0TssiAlim4 = $5640;
  RegP0TssiAvg = $5820;
  RegP0TssiBase = $5C00;
  RegP0Tssic = $5814;
  RegP0TssiMvAvg = $58E4;
  RegP0TssiTrk = $5818;
  RegP0Txdpd = $58D4;
  RegP0TxpwRstb = $58DC;
  RegP1Dbgmod = $32B8;
  RegP1Rfctm = $7864;
  RegP1RfctmRdy = $4000000;
  RegP1Rfmode = $32AC;
  RegP1RfmodeFtmRx = $32B0;
  RegP1Rxck = $32A0;
  RegP1Tmeter = $7810;
  RegP1TssiAlim1 = $7630;
  RegP1TssiAlim2 = $763C;
  RegP1TssiAlim3 = $7634;
  RegP1TssiAvg = $7820;
  RegP1Tssic = $7814;
  RegP1TssiMvAvg = $78E4;
  RegP1TssiTrk = $7818;
  RegP1TxpwRstb = $78DC;
  RegPath0BtgPathV1 = $4738;
  RegPath0BtShareV1 = $4738;
  RegPath0SamplDlyTV1 = $C0D4;
  RegPath1BtgPathV1 = $4AA4;
  RegPath1BtShareV1 = $4AA4;
  RegPath1BwSelV1 = $C1D8;
  RegPath1GLna6Op1dbV1 = $476C;
  RegPath1GTia0Lna6Op1dbV1 = $4778;
  RegPath1SamplDlyTV1 = $C1D4;
  RegPdCtrl = $C3C;
  RegPmacGnt = $980;
  RegPmacRxCfg1 = $988;
  RegPmacRxmod = $994;
  RegPmacTxCnt = $9C8;
  RegPmacTxCtrl = $9C0;
  RegPmacTxPrd = $9C4;
  RegRptCom = $80FC;
  RegRstbAsync = $704;
  RegRxcca = $2344;
  RegRxhe = $D80;
  RegRxhtMcsLimit = $D18;
  RegRxiqc = $813C;
  RegRxvhtMcsLimit = $D18;
  RegTpgMod = $806C;
  RegTssiPaK1 = $5600;
  RegTssiPaK2 = $5604;
  RegTssiPaK5 = $5638;
  RegTssiPaK8 = $5644;
  RegTssiThof = $7C00;
  RegTxagcBb = $1C60;
  RegTxagcRfk = $81C4;
  RegTxagcTp = $1C04;
  RegTxCounter = $1A40;
  RegTxiqc = $8138;
  RegTxnssMap = $45B4;
  RegTxpathSel = $458C;
  RegTxpwr = $4594;
  RegUpdClkAdc = $700;

  { Their fields. }
  BitAddck0 = $300;
  BitAddck0dVal = $3FF0000;
  BitAddck0dVal2 = $FC000000;
  BitAddck0Man = $30;
  BitAddck0Trg = $800;
  BitAddck0Val = $F;
  BitAddck1 = $300;
  BitAddck1dVal = $3FF0000;
  BitAddck1dVal2 = $FC000000;
  BitAddck1Man = $30;
  BitAddck1Trg = $800;
  BitAddckr0A0 = $FFC00;
  BitAddckr0A1 = $3FF;
  BitAddckr1A0 = $FFC00;
  BitAddckr1A1 = $3FF;
  BitAnapar15 = $FFFF0000;
  BitAnaparAdcclk = $40000000;
  BitAnaparEn = $10000;
  BitAnaparFltrst = $400000;
  BitAnaparPw15 = $FF000000;
  BitAnaparPw15H = $F000000;
  BitAntRx1rccaSeg0 = $3C000;
  BitAntRx1rccaSeg1 = $3C0000;
  BitAntRxBtSeg0 = $3C00000;
  BitAntRxSeg0 = $F;
  BitBtDynDcEstEnMsk = $80000000;
  BitBtShare = $4000;
  BitCfirLutG2 = $4;
  BitCfirLutG3 = $8;
  BitCfirLutGp = $3;
  BitCfirLutGpV1 = $7;
  BitCfirLutSel = $100;
  BitCfirLutSet = $10;
  BitCirstSyn = $C00;
  BitCoefSelIqc = $1;
  BitCoefSelMdpd = $100;
  BitDack10 = $1E;
  BitDack10s = $FF000000;
  BitDack11 = $1E;
  BitDack11s = $FF000000;
  BitDackBias00 = $FFC;
  BitDackBias01 = $FFC;
  BitDackBias10 = $FFC;
  BitDackBias11 = $FFC;
  BitDackDadck00 = $FF000000;
  BitDackDadck01 = $FF000000;
  BitDackDadck10 = $FF000000;
  BitDackDadck11 = $FF000000;
  BitDackS0m0 = $FF000000;
  BitDackS0m1 = $FF000000;
  BitDackS0p0Ok = $80000000;
  BitDackS0p1Ok = $80000000;
  BitDackS0p2Ok = $4;
  BitDackS0p3Ok = $4;
  BitDackS1p0Ok = $80000000;
  BitDackS1p1Ok = $80000000;
  BitDackS1p2Ok = $4;
  BitDackS1p3Ok = $4;
  BitDcof0V = $1E;
  BitDcof8V = $1E;
  BitDpdBfOfdm = $1F000;
  BitDpdBfSca = $7F;
  BitDpdBnd0 = $1FF;
  BitDpdBnd1 = $1FF0000;
  BitDpdCfg = $7FFFFF;
  BitDpdComOf = $8000;
  BitDpdOrderV1 = $6000000;
  BitDpkCfg2St = $4000;
  BitDpkTrkDis = $80000000;
  BitDrckLat = $200;
  BitDrckRsDone = $8;
  BitDrckRsLps = $F8000;
  BitDrckV1Cv = $1F;
  BitDrckV1Kick = $40;
  BitDrckV1Sel = $200;
  BitGntBtWgtEn = $200000;
  BitIqkchBand = $F;
  BitIqkchBw = $F0;
  BitIqkchCh = $FF00;
  BitIqkDif4Rxt = $FFF0000;
  BitIqkDif4Txt = $FFF;
  BitIqkinf2Fcnt = $FF0000;
  BitIqkinf2Kcnt = $FF00;
  BitIqkinfFail = $F;
  BitIqkinfFcor = $1;
  BitIqkinfFfin = $2;
  BitIqkinfFRx = $8;
  BitIqkinfFtx = $4;
  BitIqkinfVer = $FF000000;
  BitIqkResK = $10000000;
  BitIqkResRxcfir = $F;
  BitIqkResTxcfir = $F00;
  BitIqrsnK1 = $10000000;
  BitIqrsnK2 = $10000;
  BitKipMod = $FFFFF;
  BitKipRpt1Sel = $3F0000;
  BitKipRpt1SelV1 = $F0000;
  BitKpathCfgEd = $300000;
  BitLdlNormOp = $3;
  BitLdlNormPn = $1F00;
  BitLoadCoefDi = $2;
  BitLoadCoefMdpd = $10000;
  BitMacSelDpdEn = $400;
  BitMacSelMod = $1C;
  BitMacSelPwrEn = $10000;
  BitMdpkRxDckEn = $80000000;
  BitMdpkSyncMan = $F0000000;
  BitMdpkSyncSel = $80000000;
  BitNctlN1Cip = $FF;
  BitNctlRptFlg = $4000000;
  BitP0CfchEx = $2000;
  BitP0NrbwDbg = $40000000;
  BitP0RfctmEn = $20000000;
  BitP0RfctmVal = $3F00000;
  BitP0RxckOn = $80000;
  BitP0RxckVal = $70000;
  BitP0Tmeter = $FC00;
  BitP0TmeterDis = $10000;
  BitP0TmeterTrk = $1000000;
  BitP0TssiAlim1 = $3FFFFFFF;
  BitP0TssiAlim11 = $3FF00000;
  BitP0TssiAlim12 = $FFC00;
  BitP0TssiAlim13 = $3FF;
  BitP0TssiAlim2 = $3FFFFFFF;
  BitP0TssiAlim31 = $3FF;
  BitP0TssiAvg = $F000;
  BitP0TssicBypass = $800;
  BitP0TssiEn = $80000000;
  BitP0TssiMvAvg = $3800;
  BitP0TssiMvClr = $4000;
  BitP0TssiMvMix = $FF800;
  BitP0TssiOft = $FF;
  BitP0TssiOftEn = $10000000;
  BitP0TssiRfc = $18000000;
  BitP0TssiTrkEn = $40000000;
  BitP0Txdpd = $F0000000;
  BitP0TxpwRstbManon = $40000000;
  BitP0TxpwRstbTssi = $80000000;
  BitP1DbgmodOn = $40000000;
  BitP1RfctmDel = $FF800;
  BitP1RfctmVal = $3F00000;
  BitP1RxckOn = $80000;
  BitP1RxckVal = $70000;
  BitP1Tmeter = $FC00;
  BitP1TmeterDis = $10000;
  BitP1TmeterTrk = $1000000;
  BitP1TssiAlim1 = $3FFFFFFF;
  BitP1TssiAlim11 = $3FF00000;
  BitP1TssiAlim12 = $FFC00;
  BitP1TssiAlim13 = $3FF;
  BitP1TssiAlim2 = $3FFFFFFF;
  BitP1TssiAlim31 = $3FF;
  BitP1TssiAvg = $F000;
  BitP1TssicBypass = $800;
  BitP1TssiEn = $80000000;
  BitP1TssiMvAvg = $3800;
  BitP1TssiMvClr = $4000;
  BitP1TssiOft = $FF;
  BitP1TssiOftEn = $10000000;
  BitP1TssiRfc = $18000000;
  BitP1TxpwRstbManon = $40000000;
  BitP1TxpwRstbTssi = $80000000;
  BitPath0BtgPathV1 = $400000;
  BitPath0BtShareV1 = $80000;
  BitPath1BtgPathV1 = $400000;
  BitPath1BtShareV1 = $80000;
  BitPath1BwSelEx = $2000;
  BitPath1GLna6Op1dbV1 = $FF000000;
  BitPath1GTia0Lna6Op1dbV1 = $FF;
  BitPdHitDis = $200;
  BitPmacCtxEn = $1;
  BitPmacGntP1 = $1E0000;
  BitPmacGntRxen = $10000;
  BitPmacGntTxen = $1;
  BitPmacOpt1Msk = $FFF;
  BitPmacPtxEn = $10;
  BitPmacRxmodMsk = $F0;
  BitPmacTxCntMsk = $FFFFFFFF;
  BitPmacTxenDis = $1;
  BitPmacTxPrdMsk = $FFFFFF00;
  BitPrtComCori = $FF;
  BitPrtComCorv = $FF00;
  BitPrtComDci = $FFF0000;
  BitPrtComDcq = $FFF;
  BitPrtComGl = $F0;
  BitPrtComRxbbV1 = $1F;
  BitRstbAsyncAll = $2;
  BitRxccaDis = $80000000;
  BitRxheMaxNss = $1C000;
  BitRxhetbMaxNss = $3800000;
  BitRxheUserMax = $3FC0;
  BitRxhtMcsLimit = $300;
  BitRxiqcBypass = $1;
  BitRxiqcBypass2 = $4;
  BitRxvhtMcsLimit = $600000;
  BitTpgModF = $6;
  BitTssiCwrpt = $1FF;
  BitTssiCwrptRdy = $10000;
  BitTxagcTp = $7;
  BitTxnssMapMsk = $1E0000;
  BitTxpathSelMsk = $F0000000;
  BitTxpwrMsk = $7FC00000;
  BitUpdClkAdcOn = $1000000;
  BitUpdClkAdcVal = $6000000;

  { The RF registers and their fields. }
  RfBbdc = $10005;
  RfBbdcSel = $1;
  RfBiasa = $60;
  RfBiasaA = $7;
  RfBtc = $1A;
  RfBtcRxbb = $C00;
  RfBtcTxbb = $7000;
  RfCfgch = $18;
  RfCfgchBcn = $2000;
  RfCfgchBw = $C00;
  RfCfgchBw2 = $1000;
  RfCfgchPowLck = $8000;
  RfCfgchTrxAh = $4000;
  RfCfgchV1 = $10018;
  RfDck = $92;
  RfDck1 = $93;
  RfDck1Clr = $F;
  RfDckFine = $2;
  RfDckLv = $1;
  RfEnTiaIda = $C00;
  RfIqgen = $97;
  RfLokvb = $A;
  RfLokvbCoi = $FC000;
  RfLokvbCoq = $3F0;
  RfLutdbg = $DF;
  RfLutdbgTia = $1000;
  RfLutwa = $33;
  RfLutwaM1 = $FF;
  RfLutwd0 = $3F;
  RfLutwe = $EF;
  RfLutweLok = $4;
  RfMod = $0;
  RfModIqk = $FFFF0;
  RfModMask = $F0000;
  RfModopt = $1;
  RfModRgm = $3FF0;
  RfModVRx = $3;
  RfRaa2Swatt = $FE00;
  RfRckc = $1B;
  RfRckcCa = $7C00;
  RfRckd = $DE;
  RfRckdBw = $4;
  RfRcks = $1C;
  RfRsv1 = $5;
  RfRsv1Rst = $1;
  RfRsv4 = $1F;
  RfRxa2 = $8C;
  RfRxa2Cc2 = $180;
  RfRxa2Hatt = $7F;
  RfRxaLna = $8B;
  RfRxbb = $83;
  RfRxbb2 = $8F;
  RfRxbbC1g = $300;
  RfRxbbC2g = $1FC00;
  RfRxbbFatt = $FF;
  RfRxk = $20;
  RfRxkpll = $1E;
  RfRxkPllen = $20;
  RfRxkpllPow = $80000;
  RfRxkSel2g = $100;
  RfRxkSel5g = $80;
  RfTia = $9E;
  RfTiaN6 = $100;
  RfTm = $42;
  RfTmTri = $80000;
  RfTmVal = $7E;
  RfTxa = $5D;
  RfTxagc = $10001;
  RfTxaTrk = $FC000;
  RfTxg1 = $51;
  RfTxg1Att1 = $800;
  RfTxg1Att2 = $80000;
  RfTxg2 = $52;
  RfTxg2Att0 = $800;
  RfTxga = $55;
  RfTxgaLokExt = $1F;
  RfTxgaV1 = $10055;
  RfTxgaV1TrkEn = $80;
  RfTxig = $11;
  RfTxigGr0 = $3;
  RfTxigGr1 = $70;
  RfTxigTg = $1F000;
  RfTxiqk = $98;
  RfTxiqkAtt1 = $7F;
  RfTxmo = $58;
  RfTxmoCoi = $F8000;
  RfTxmoCoq = $7C00;
  RfTxpow = $7F;
  RfTxpowTxa = $100;
  RfTxpowTxg = $2;
  RfTxvbuf = $7C;
  RfTxvbufDacen = $20;
  RfXalna2 = $90;
  RfXalna2Sw2 = $300;
  RfXglna2 = $85;
  RfXglna2Sw = $3;

implementation

end.
