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
  The registers of the PCIe host interface of the Realtek 802.11ax chips
  (rtw89's pci.h; the values extracted from it): the TX/RX descriptor
  rings, the DMA stops, the PHY's MDIO, the interrupts.
}
unit RealtekWireless.PciRegisters;

{$mode objfpc}

interface

const
  { The PCIe host interface (pci.h, pci.c). }
  RegAch0TxbdNum = $1024;
  RegAch1TxbdNum = $1026;
  RegAch2TxbdNum = $1028;
  RegAch3TxbdNum = $102A;
  RegCh8TxbdNum = $1034;
  RegCh9TxbdNum = $1036;
  RegCh12TxbdNum = $1038;
  RegAch0TxbdIdx = $1058;
  RegAch1TxbdIdx = $105C;
  RegAch2TxbdIdx = $1060;
  RegAch3TxbdIdx = $1064;
  RegCh8TxbdIdx = $1078;
  RegCh9TxbdIdx = $107C;
  RegCh12TxbdIdx = $1080;
  RegAch0BdramCtrl = $1200;
  RegAch1BdramCtrl = $1204;
  RegAch2BdramCtrl = $1208;
  RegAch3BdramCtrl = $120C;
  RegCh8BdramCtrl = $1220;
  RegCh9BdramCtrl = $1224;
  RegCh12BdramCtrl = $1228;
  RegAch0TxbdDesaL = $1110;
  RegAch1TxbdDesaL = $1118;
  RegAch2TxbdDesaL = $1120;
  RegAch3TxbdDesaL = $1128;
  RegCh8TxbdDesaL = $1150;
  RegCh9TxbdDesaL = $1158;
  RegCh12TxbdDesaL = $1160;
  RegRxqRxbdNum = $1020;
  RegRpqRxbdNum = $1022;
  RegRxqRxbdIdx = $1050;
  RegRpqRxbdIdx = $1054;
  RegRxqRxbdDesaL = $1100;
  RegRpqRxbdDesaL = $1108;
  RegAch0BdramCtrlV1 = $1300;
  RegAch0TxbdDesaLV1 = $1230;
  RegRxqRxbdNumV1 = $1210;
  RegRxqRxbdIdxV1 = $1218;
  RegRxqRxbdDesaLV1 = $1220;
  RegRpqRxbdDesaLV1 = $1228;
  BdramSidxMask = $FF;
  BdramMaxMask = $FF00;
  BdramMinMask = $FF0000;
  TxbdHwIdxMask = $FFF0000;
  RegPcieInitCfg1 = $1000;
  BitRstBdram = $8;
  BitTxTruncMode = $20;
  BitRxTruncMode = $10;
  BitRxbdMode = $40000;
  BitPcieMaxTxdmaMask = $700;
  BitPcieMaxRxdmaMask = $1C000;
  BitLatencyControl = $1000;
  BitTxhciEn = $800;
  BitRxhciEn = $2000;
  BitPcieTxrstKeepReg = $400000;
  BitPcieRxrstKeepReg = $800000;
  BitDisRxdmaPre = $4;
  RegPcieInitCfg2 = $1004;
  BitWdItvlIdle = $F000000;
  BitWdItvlAct = $F0000;
  BitPcieRxApplenMask = $3FFF;
  RegPcieExpCtrl = $13F0;
  BitMaxTagNum = $70000;
  BitSicEnForceClkreq = $10;
  BitEnStuckDbg = $1;
  BitAsffFullNoStk = $2;
  BitEnChkdscNoRxStuck = $100000;
  RegTxAddressInfoModeSetting = $8810;
  BitHostAddrInfo8bSel = $1;
  RegPktinSetting = $9A00;
  BitWdAddrInfoLength = $2;
  RegTxbdRwptrClr1 = $1014;
  BitClrAch0Idx = $1;
  BitClrAch1Idx = $2;
  BitClrAch2Idx = $4;
  BitClrAch3Idx = $8;
  BitClrAch4Idx = $10;
  BitClrAch5Idx = $20;
  BitClrAch6Idx = $40;
  BitClrAch7Idx = $80;
  BitClrCh8Idx = $100;
  BitClrCh9Idx = $200;
  BitClrCh12Idx = $400;
  RegTxbdRwptrClr2 = $1314;
  BitClrCh10Idx = $1;
  BitClrCh11Idx = $2;
  RegRxbdRwptrClr = $1018;
  BitClrRxqIdx = $1;
  BitClrRpqIdx = $2;
  RegPcieDmaStop1 = $1010;
  BitStopPcieio = $100000;
  BitStopWpdma = $80000;
  BitTxStop1MaskV1 = $70F00;
  BitStopCh12 = $40000;
  BitTxStop1Mask = $7FF00;
  RegPcieDmaBusy1 = $101C;
  DmaBusy1CheckV1 = $70F00;
  DmaBusy1Check = $7FF00;
  BitRxqBusy = $1;
  BitRpqBusy = $2;
  RegPciePsCtrl = $1008;
  BitL1offPwrOffEn = $20;
  BitPsusOffCapcEn = $4000;
  BitPcieDisL2CtrlLdoHci = $8000;
  BitPcieDisWlsusAftPdn = $4000;
  RegHciOptCtrl = $74;
  BitWakeCtrl = $20;
  RegLbcWatchdog = $11D8;
  BitLbcTimer = $F0;
  BitLbcFlag = $2;
  BitLbcEn = $1;
  RegPcieDbgCtrl = $11C0;
  RegMdioCfg = $10A0;
  RegMdioRdata = $10A6;
  RegMdioWdata = $10A4;
  BitMdioPhyAddrMask = $3000;
  BitMdioRflag = $200;
  BitMdioWflag = $100;
  MdioPg0G1 = $0;
  MdioPg1G1 = $1;
  MdioPg0G2 = $2;
  MdioPg1G2 = $3;
  RacRegFld0 = $1D;
  BacAutokNMask = $C;
  PcieAutok4 = $3;
  RacRegRev2 = $1B;
  BacCmuEnDlyMask = $F000;
  PcieDphyDly25us = $1;
  RacCtrlPprV1 = $30;
  BitCalibEn = $2000;
  RacAna24 = $24;
  BitDeglitch = $F00;
  RacAna26 = $26;
  BitRxen = $C000;
  Rtw89PciePhyRate = $82;
  Rtw89PciePhyRateMask = $3;
  Rtw89PcieL1Ctrl = $719;
  Rtw89PcieBitL1 = $8;
  RegHimr0 = $1A0;
  RegHisr0 = $1A4;
  BitHaltC2hIntEn = $200000;
  BitWdtTimeoutIntEn = $400000;
  RegPcieHimr00 = $10B0;
  RegPcieHisr00 = $10B4;
  RegPcieHimr10 = $13B0;
  RegPcieHisr10 = $13B4;
  BitTxdmaStuckIntEn = $20000;
  BitRxdmaIntEn = $1;
  BitRxp1dmaIntEn = $2;
  BitRpqdmaIntEn = $4;
  BitRxdmaStuckIntEn = $40000;
  BitRduIntEn = $80000;
  BitRpqbdFullIntEn = $100000;
  BitHs0isrIndIntEn = $1000000;
  BitHc10isrIndIntEn = $10000000;
  BitRpqdmaInt = $4;
  BitRpqbdFullInt = $100000;
  BitRxp1dmaInt = $2;
  BitRxdmaInt = $1;
  BitRduInt = $80000;
  RegPcieHimr00V1 = $30B0;
  RegPcieHisr00V1 = $30B4;
  RegHaxiInitCfg1 = $1000;
  RegHaxiDmaStop1 = $1010;
  RegHaxiDmaBusy1 = $101C;

implementation

end.
