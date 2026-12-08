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
  The registers of the Realtek 802.11ax chips the driver uses so far
  (rtw89's reg.h; the values extracted from it).
}
unit RealtekWireless.Registers;

{$mode objfpc}

interface

const
  RegSysIsoCtrl = $0;
  RegSysPwCtrl = $4;
  RegSysWlEfuseCtrl = $A;
  RegSysAdiePadPwrCtrl = $18;
  RegAfeLdoCtrl = $20;
  RegEfuseCtrl = $30;
  RegEfuseCtrl1V1 = $38;
  RegSysSdioCtrl = $70;
  RegHciLdoCtrl = $7A;
  RegPlatformEnable = $88;
  RegWllpsCtrl = $90;
  RegPmcDbgCtrl2 = $CC;
  RegSysCfg1 = $F0;
  RegSysStatus1 = $F4;
  RegSpsDigOnCtrl0 = $200;
  RegSpsAnaOnCtrl2 = $228;
  RegWlanXtalSiCtrl = $270;
  RegGpio07FuncSel = $2D0;
  RegEecsEeskFuncSel = $2D8;
  RegIcPwrState = $3F0;
  RegSpsDigOffCtrl0 = $400;
  RegDmacFuncEn = $8400;
  RegCmacFuncEn = $C000;

  BitC1L1Mask = $3;
  BitC2L1Mask = $C;
  BitC3L1Mask = $30;
  BitR1L1Mask = $C0;
  BitAfsmWlsusEn = $800;
  BitAfsmPcieSusEn = $1000;
  BitDisWlbtPdnsusenSopc = $40000;
  BitApdmHpdn = $8000;
  BitApfmSwlps = $400;
  BitRdySyspwr = $20000;
  BitEnWlon = $10000;
  BitApfnOnmac = $100;
  BitDisWlbtLpsenLopc = $2;
  BitAonOffPcEn = $800000;
  BitPlatformEn = $1;
  BitPcieCalibEnV1 = $1000;
  BitSymPadpdnWlPta1p3 = $40;
  BitSymPadpdnWlRfc1p3 = $20;
  BitSysonDisPmcrAxWrmsk = $4;
  BitIsoEb2core = $100;
  BitPwcEv2efB15 = $8000;
  BitPwcEv2efB14 = $4000;
  BitVolL1Mask = $F;
  BitVrefpfmLMask = $3C00000;
  BitRAxVadjMask = $F;
  BitPinmuxEeskFuncSelMask = $F0;
  PinmuxEeskFuncSelBtLog = $1;
  BitWlXtalSiAddrMask = $FF;
  BitWlXtalSiDataMask = $FF00;
  BitWlXtalSiBitmaskMask = $FF0000;
  BitWlXtalSiModeMask = $3000000;
  BitWlXtalSiCmdPoll = $80000000;
  XtalSiNormalWrite = $0;
  XtalSiNormalRead = $1;
  BitWlmacPwrSteMask = $300;
  MacAxMacOn = $1;
  BitChipVerMask = $F000;
  BitEfAddrMask = $7FF0000;
  BitEfRdy = $20000000;
  BitAutoloadSus = $20;
  BitEfBurst = $80000;

  { DMAC and CMAC function enables of the power-on's end. }
  DmacFunctions = $40000000 or $20000000 or $10000000 or $8000000 or $4000000 or $2000000 or $1000000 or
    $800000 or $400000 or $200000 or $100000 or $80000 or $40000 or $20000 or $10000 or $8000;
  CmacFunctions = $40000000 or $20000000 or $10000000 or $8000 or $20 or $10 or $8 or $4 or $2 or $1;

  { XTAL SI (the crystal's serial interface) registers and bits. }
  XtalSiAnaparWl = $90;
  XtalSiGndShdnWl = $40;
  XtalSiShdnWl = $20;
  XtalSiOffWei = $4;
  XtalSiOffEi = $8;
  XtalSiRfc2rf = $10;
  XtalSiPonWei = $1;
  XtalSiPonEi = $2;
  XtalSiSram2rfc = $80;
  XtalSiSramCtrl = $A1;
  XtalSiSramDis = $2;
  XtalSiXtalXmd2 = $24;
  XtalSiLdoLps = $70;
  XtalSiXtalXmd4 = $26;
  XtalSiLpsCap = $F;
  XtalSiCv = $41;

  ChipVersionCav = 0;
  ChipVersionCbv = 1;
  Rtl8852bRfe05SpsAna = $4A82;
  RegisterDead = $DEADBEEF;

implementation

end.
