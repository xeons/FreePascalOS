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
  Bluetooth coexistence, the least the WLAN needs on a combined card:
  the packet traffic arbiter set up in Realtek mode (rtw89_mac_coex_init
  through __rtw8852bx_btc_init_cfg: the WLAN's responses and beacons at
  high priority, the RF's TRX masks for a shared antenna, the break
  table), the antenna's control path given to the WLAN
  (rtw89_mac_cfg_ctrl_path) and the grant forced to the WLAN on both
  paths (rtw89_mac_cfg_gnt through the LTE indirect registers). There
  is no time sharing with Bluetooth: while the WLAN runs, Bluetooth on
  the same antenna gets no air time.
}
unit RealtekWireless.Coexistence;

{$mode objfpc}

interface

uses
  RealtekWireless.Device;

procedure InitializeCoexistence(Device: PRealtekDevice);
{ The antenna and the grant to the WLAN (True) or back to the
  Bluetooth side (False). }
procedure GrantAntennaToWlan(Device: PRealtekDevice; Wlan: Boolean);

implementation

uses
  RealtekWireless.Models,
  RealtekWireless.Phy,
  Debug.Output;

const
  RegGpioMuxcfg = $40;
  BitEnbt = $20;
  BitBtmodeMask = $C0;
  RegBtcFuncEn = $DA20;
  BitPtaWlTxEn = $2;
  RegBtCoexCfg2 = $DA34;
  BitGntBtPolarityHigh = $1;
  RegCsrMode = $DA40;
  BitStatisBtEn = $4;
  BitWlActMsk = $8;
  BitBtCntRst = $10000;
  RegTrxptclResp0 = $CC04;
  BitRspChkBtccaHigh = $2;
  RegCcaCfg0 = $C340;
  BitBtccaEn = $20;
  BitBtccaBrkTxopEn = $200;
  RegLteSwCfg1 = $38;
  RegLteSwCfg2 = $3C;
  BitWlRxCtrl = $100;
  RegTdmaMode = $DA4C;
  BitRtkBtEnable = $1;
  RegBtCoexCfg5 = $DA6C;
  BitBtRptSampleRateMask = $3F;
  RtkSampleRate = 5;
  RegLteCtrl = $DAF0;
  RegLteWdata = $DAF4;
  RegLteRdata = $DAF8;
  RegSysSdioCtrl = $70;
  RegBtcBreakTable = $DA2C;
  BtcBreakParam = $F0FFFFFF;
  RegBtcBtCoexMskTable = $DA30;
  BitPriMaskTxResp = $8;
  RegWlPriMsk = $DA10;
  BitPtaWlPriMaskBcnq = $100;

  { The software grant values and controls of rtw89_mac_cfg_gnt. }
  GrantWlanPath0 = $2000 or $200;
  GrantWlanControlPath0 = $1000 or $100;
  GrantBtControlPath0 = $4000 or $400;
  GrantWlanPath1 = $20000000 or $2000000;
  GrantWlanControlPath1 = $10000000 or $1000000;
  GrantBtControlPath1 = $40000000 or $4000000;

  RfWlsel = $2;
  RfLutwe = $EF;
  RfLutwa = $33;
  RfLutwd0 = $3F;
  RfMask = $FFFFF;
  BtSsGroup = 0;
  BtTxGroup = 2;

function WaitLteReady(Device: PRealtekDevice): Boolean;
var
  Waited: Integer;
begin
  Waited := 0;
  while (Read8(Device, RegLteCtrl + 3) and $20) = 0 do
  begin
    if Waited >= 1000 then
    begin
      SayLine(Device, 'coexistence: the LTE register interface is not ready');
      Exit(False);
    end;
    WaitMicroseconds(50);
    Inc(Waited);
  end;
  Result := True;
end;

procedure WriteLte(Device: PRealtekDevice; Offset, Value: LongWord);
begin
  WaitLteReady(Device);
  Write32(Device, RegLteWdata, Value);
  Write32(Device, RegLteCtrl, $C00F0000 or Offset);
end;

function ReadLte(Device: PRealtekDevice; Offset: LongWord): LongWord;
begin
  WaitLteReady(Device);
  Write32(Device, RegLteCtrl, $800F0000 or Offset);
  Result := Read32(Device, RegLteRdata);
end;

procedure SetTrxMask(Device: PRealtekDevice; Path: Integer; Group, Value: LongWord);
begin
  RfWrite(Device, Path, RfLutwe, RfMask, $20000);
  RfWrite(Device, Path, RfLutwa, RfMask, Group);
  RfWrite(Device, Path, RfLutwd0, RfMask, Value);
  RfWrite(Device, Path, RfLutwe, RfMask, 0);
end;

procedure InitializeCoexistence(Device: PRealtekDevice);
var
  Value16: Word;
begin
  { rtw89_mac_coex_init: RTK mode, inner direction. }
  Set8(Device, RegGpioMuxcfg, BitEnbt);
  Set8(Device, RegBtcFuncEn, BitPtaWlTxEn);
  Set8(Device, RegBtCoexCfg2 + 1, BitGntBtPolarityHigh);
  Set8(Device, RegCsrMode, BitStatisBtEn or BitWlActMsk);
  Set8(Device, RegCsrMode + 2, BitBtCntRst shr 16);
  Clear8(Device, RegTrxptclResp0 + 3, BitRspChkBtccaHigh);
  Value16 := Read16(Device, RegCcaCfg0);
  Value16 := (Value16 or BitBtccaEn) and not BitBtccaBrkTxopEn;
  Write16(Device, RegCcaCfg0, Value16);
  WriteLte(Device, RegLteSwCfg2, ReadLte(Device, RegLteSwCfg2) and BitWlRxCtrl);
  Write8(Device, RegGpioMuxcfg, Read8(Device, RegGpioMuxcfg) and not BitBtmodeMask);
  Write8(Device, RegTdmaMode, Read8(Device, RegTdmaMode) or BitRtkBtEnable);
  Write8(Device, RegBtCoexCfg5, (Read8(Device, RegBtCoexCfg5) and not BitBtRptSampleRateMask) or RtkSampleRate);
  Write8(Device, RegGpioMuxcfg + 1, (Read8(Device, RegGpioMuxcfg + 1) and not $4) or $2);

  { __rtw8852bx_btc_init_cfg (the RTL8852A's own is not translated:
    it keeps the arbiter's defaults besides the grant). }
  Set32(Device, RegBtcBtCoexMskTable, BitPriMaskTxResp);
  Set32(Device, RegWlPriMsk, BitPtaWlPriMaskBcnq);
  if Device^.Model^.Chip <> ChipRtl8852b then
  begin
    GrantAntennaToWlan(Device, True);
    Exit;
  end;
  RfWrite(Device, 0, RfWlsel, RfMask, 0);
  RfWrite(Device, 1, RfWlsel, RfMask, 0);
  SetTrxMask(Device, 0, BtSsGroup, $5FF);
  SetTrxMask(Device, 1, BtSsGroup, $5FF);
  SetTrxMask(Device, 0, BtTxGroup, $5FF);
  SetTrxMask(Device, 1, BtTxGroup, $55F);
  Write32(Device, RegBtcBreakTable, BtcBreakParam);
  Set32(Device, RegCsrMode, BitBtCntRst or BitStatisBtEn);
  GrantAntennaToWlan(Device, True);
end;

procedure GrantAntennaToWlan(Device: PRealtekDevice; Wlan: Boolean);
var
  Value: Byte;
begin
  { rtw89_mac_cfg_ctrl_path. }
  Value := Read8(Device, RegSysSdioCtrl + 3);
  if Wlan then
    Value := Value or $4
  else
    Value := Value and not $4;
  Write8(Device, RegSysSdioCtrl + 3, Value);
  { rtw89_mac_cfg_gnt: software control of both grants; the WLAN's set
    (or nothing, handing the arbitration back to the hardware). }
  if Wlan then
    WriteLte(Device, RegLteSwCfg1, GrantWlanPath0 or GrantWlanControlPath0 or GrantBtControlPath0 or
      GrantWlanPath1 or GrantWlanControlPath1 or GrantBtControlPath1)
  else
    WriteLte(Device, RegLteSwCfg1, 0);
end;

end.
