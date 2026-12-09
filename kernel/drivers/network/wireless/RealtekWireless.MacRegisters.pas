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
  The MAC registers of the Realtek 802.11ax chips the initialisation
  after the firmware download writes (rtw89's reg.h; the values
  extracted from it): scheduler, address CAM, RX filters, CCA and NAV,
  TMAC, RMAC, protocol, the release reports.
}
unit RealtekWireless.MacRegisters;

{$mode objfpc}

interface

const
  { The DMAC and CMAC initialisation (trx_init_ax). }
  RegSsCtrl = $9E10;
  BitSsEn = $1;
  BitSsInitDone1 = $80000000;
  BitSsWarmInitFlg = $20000000;
  BitSsNonemptySs2finfoEn = $10000000;
  RegActionFwd0 = $9C04;
  TrxcfgMpduProcActFrwd = $2A95A95;
  RegTfFwd = $9C14;
  TrxcfgMpduProcTfFrwd = $AA55;
  RegMpduProc = $9C00;
  BitAppendFcs = $1;
  BitAIcvErr = $2;
  RegCutAmsduCtrl = $9C40;
  TrxcfgMpduProcCutCtrl = $10E05F0;
  RegSecEngCtrl = $9D00;
  BitClkEnCgcmp = $400;
  BitClkEnWapi = $200;
  BitClkEnWepTkip = $100;
  BitSecTxEnc = $1;
  BitSecRxDec = $2;
  BitMcDec = $8;
  BitBcDec = $4;
  BitUcMgntDec = $10;
  BitBmcMgntDec = $20;
  BitTxPartialMode = $800;
  RegSecMpduProc = $9D04;
  BitAppendIcv = $2;
  BitAppendMic = $1;
  RegAddrCamCtrl = $CE34;
  BitAddrCamRangeMask = $FF0000;
  BitAddrCamClr = $100;
  BitAddrCamEn = $1;
  RegPrebkfCfg1 = $C33C;
  BitSifsMactxenT1Mask = $7F;
  SifsMactxenT1 = $47;
  RegSchExtCtrl = $C3FC;
  BitPortRstTsfAdv = $2;
  RegCcaCfg0 = $C340;
  BitBtccaEn = $20;
  RegPrebkfCfg0 = $C338;
  BitPrebkfTimeMask = $1F;
  SchPrebkf24us = $18;
  RegMgntFltr = $CE28;
  RegCtrlFltr = $CE24;
  RegDataFltr = $CE2C;
  RxFltrFrameToHost = $55555555;
  RegRxFltrOpt = $CE20;
  RegPlcpHdrFltr = $CE04;
  BitRxMpduMaxLenMask = $3F0000;
  BitCckCrcChk = $1;
  BitCckSigChk = $2;
  BitLsigParityChkEn = $4;
  BitSigaCrcChk = $8;
  BitVhtSuSigbCrcChk = $10;
  BitVhtMuSigbCrcChk = $20;
  BitHeSigbCrcChk = $40;
  BitAA1Match = $2;
  BitABc = $4;
  BitAMc = $8;
  BitABcnChkEn = $80;
  BitAUcCamMatch = $10;
  BitABcCamMatch = $20;
  RegRspChkSig = $CC00;
  BitRspChkTxnav = $80000;
  BitRspChkIntraNav = $100000;
  BitRspChkBasicNav = $200000;
  RegTrxptclResp0 = $CC04;
  BitRspChkSecCca80 = $10000000;
  BitRspChkSecCca40 = $8000000;
  BitRspChkSecCca20 = $4000000;
  BitRspChkBtcca = $2000000;
  BitRspChkEdcca = $1000000;
  BitRspChkCca = $800000;
  RegCcaControl = $C390;
  BitTbChkBasicNav = $40000000;
  BitTbChkBtcca = $20000000;
  BitTbChkEdcca = $10000000;
  BitTbChkCcaP20 = $1000000;
  BitSifsChkBtcca = $200000;
  BitSifsChkCcaP20 = $10000;
  BitCtnChkIntraNav = $80;
  BitCtnChkBasicNav = $40;
  BitCtnChkBtcca = $20;
  BitCtnChkEdcca = $10;
  BitCtnChkCcaS80 = $8;
  BitCtnChkCcaS40 = $4;
  BitCtnChkCcaS20 = $2;
  BitCtnChkCcaP20 = $1;
  BitTbChkTxNav = $80000000;
  BitTbChkCcaS80 = $8000000;
  BitTbChkCcaS40 = $4000000;
  BitTbChkCcaS20 = $2000000;
  BitSifsChkCcaS80 = $80000;
  BitSifsChkCcaS40 = $40000;
  BitSifsChkCcaS20 = $20000;
  BitCtnChkTxnav = $100;
  BitSifsChkEdcca = $100000;
  RegWmacNavCtl = $CC80;
  BitWmacPlcpUpNavEn = $20000;
  BitWmacTfUpNavEn = $10000;
  BitWmacNavUpperEn = $4000000;
  BitWmacNavUpperMask = $FF00;
  Nav25ms = $C4;
  RegRxSrCtrl = $CE4A;
  BitSrEn = $1;
  RegBssidSrcCtrl = $CE4B;
  BitPlcpSrcEn = $1;
  RegMacLoopback = $CC20;
  BitMaclbkEn = $1;
  RegTcr0 = $CA00;
  BitTcrUdfThsdMask = $7F0000;
  TcrUdfThsd = $6;
  RegTxdFifoCtrl = $CA1C;
  BitTxdfifoHighMcsThreMask = $F000;
  TxdfifoHighMcsThre = $7;
  BitTxdfifoLowMcsThreMask = $F00;
  TxdfifoLowMcsThre = $7;
  BitWmacSpecSifsCckMask = $FF;
  WmacSpecSifsCck = $A;
  BitWmacSpecSifsOfdmMask = $FF00;
  WmacSpecSifsOfdm52a = $15;
  WmacSpecSifsOfdm52b = $11;
  WmacSpecSifsOfdm52c = $11;
  RegRxtrigTestUser2 = $CCB0;
  BitRxtrigFcschkEn = $100000;
  RegTrxptclRrsrCtl0 = $CC08;
  BitWmacRespRefRateSel = $200;
  BitWmacRespRscMask = $C00;
  RegRespbaCamCtrl = $CE3C;
  BitBacamRstMask = $3;
  SAxBacamRstAll = $2;
  BitSsnSel = $4;
  RegDlkProtectCtl = $CE02;
  BitRxDlkDataTimeMask = $F0;
  BitRxDlkCcaTimeMask = $FF00;
  RegRcr = $CE00;
  BitChEnMask = $F;
  RegTxSubCarrierValue = $C088;
  BitTxsc20mMask = $F;
  BitTxsc40mMask = $F0;
  BitTxsc80mMask = $F00;
  RegPtclRrsr1 = $C090;
  BitRrsrRateEnMask = $F00;
  RrsrOfdmCckEn = $3;
  RegSifsSetting = $C624;
  SAxCts2sTh1k = $4;
  BitHwCts2selfPktLenThMask = $FF000000;
  SAxCts2sThSec256b = $1;
  BitHwCts2selfPktLenThTwwMask = $FC0000;
  BitHwCts2selfEn = $10000;
  RegPtclFsmMon = $C6E8;
  SAxPtclTo2ms = $3F;
  BitPtclTxArbToThrMask = $3F;
  BitPtclTxArbToMode = $40;
  RegPtclCommonSetting0 = $C600;
  BitCmacTxMode0 = $1;
  BitCmacTxMode1 = $2;
  BitPtclTriggerSsEn0 = $4;
  BitPtclTriggerSsEn1 = $8;
  BitPtclTriggerSsEnUl = $10;
  RegPtclrptFullHdl = $C660;
  BitSpeRptPathMask = $30;
  FwdToWlcpu = $1;
  RegAggLenVht0 = $C618;
  BitAmpduMaxLenVhtMask = $FFFFF;
  RegRxdmaCtrl0 = $C804;
  RxFullMode = $3F;
  RegWdrlsCfg = $9408;
  BitWdrlsModeMask = $3;
  Rtw89RprModePoh = $0;
  RegRlsrpt0Cfg0 = $9410;
  BitRlsrpt0FltrMapMask = $F000000;
  RegRlsrpt0Cfg1 = $9414;
  BitRlsrpt0AggnumMask = $FF;
  BitRlsrpt0ToMask = $FF0000;
  BitRspStaticRtsChkServBwEn = $40000000;
  DefaultReceiveFilter = $030044BE;

implementation

end.
