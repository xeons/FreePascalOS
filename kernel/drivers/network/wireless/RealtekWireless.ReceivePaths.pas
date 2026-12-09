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
  The RTL8852B's receive side after the tables (rtw89_phy_dm_init's
  parts the station needs): which IEs the PHY status reports carry
  (__rtw89_physts_parsing_init: no reports of failed searches, IE01 on
  CCK packets, the per-path IEs dropped), and both RF paths receiving
  two streams (__rtw8852bx_bb_cfg_txrx_path with RF_AB: the RX paths,
  the RF modes, the MCS/NSS limits, the 2.4 GHz path B shared with
  Bluetooth, the MAC's PHY selection).
}
unit RealtekWireless.ReceivePaths;

{$mode objfpc}

interface

uses
  RealtekWireless.Device;

procedure InitializePhyStatus(Device: PRealtekDevice);
procedure ConfigureReceivePaths(Device: PRealtekDevice);

implementation

uses
  RealtekWireless.Models,
  RealtekWireless.ChannelPlan,
  RealtekWireless.Phy,
  RealtekWireless.Channel;

const
  RegPlcpHistogram = $738;
  BitStsDisTrigByFail = $8;
  BitStsDisTrigByBrk = $4;
  RegPhyStatusBitmapStart = $73C;
  BitPhyStatusBitmap8852a = $337CFF3F;
  { enum rtw89_phy_status_bitmap / rtw89_phy_status_ie_type. }
  PageHeMu = 6;
  PageVhtMu = 7;
  PageReserved9 = 9;
  PageTriggerBased = 10;
  PageCck = 11;
  PageHt = 13;
  PageEht = 16;
  IeCommonOfdm = 1;
  IePathA = 4;
  IePathD = 7;
  IeDownlinkMu = 13;
  IeOfdmUserSegment0 = 20;

  RegChbwModV1 = $49C4;
  BitAntRxSeg0 = $F;
  BitBtShare = $4000;
  RegFc0BwV1 = $49C0;
  BitAntRx1rccaSeg0 = $3C000;
  BitAntRx1rccaSeg1 = $3C0000;
  BitAntRxBtSeg0 = $3C00000;
  RegRxhtMcsLimit = $D18;
  BitRxhtMcsLimit = $300;
  BitRxvhtMcsLimit = $600000;
  RegRxhe = $D80;
  BitRxheUserMax = $3FC0;
  BitRxheMaxNss = $1C000;
  BitRxhetbMaxNss = $3800000;
  RegP1TxpwRstb = $78DC;
  BitTxpwRstbManonTssi = $C0000000;
  RegP0Rfmode = $12AC;
  RegP1Rfmode = $32AC;
  BitRfmodeOriTxrxFtmTx = $FFFFFFF0;
  RegP0RfmodeFtmRx = $12B0;
  RegP1RfmodeFtmRx = $32B0;
  BitRfmodeFtmRx = $FFF;
  RegMacSel = $9A4;
  BitMacSelMod = $1C;
  RegPath0BandSelV1 = $4738;
  RegPath1BandSelV1 = $4AA4;
  BitPathBtShare = $80000;
  BitPathBtgPath = $400000;
  RegPath1GLna6Op1dbV1 = $476C;
  BitPath1GLna6Op1dbV1 = $FF000000;
  RegPath1GTia0Lna6Op1dbV1 = $4778;
  BitPath1GTia0Lna6Op1dbV1 = $FF;
  RegPmacGnt = $980;
  BitPmacGntP1 = $1E0000;
  RegBtDynDcEstEnV1 = $4420;
  BitBtDynDcEstEnMsk = $80000000;
  RegGntBtWgtEn = $C6C;
  BitGntBtWgtEn = $200000;

procedure InitializePhyStatus(Device: PRealtekDevice);
var
  Page, Slot: Integer;
  Value, Address: LongWord;
begin
  BbWriteMask32(Device, RegPlcpHistogram, BitStsDisTrigByFail, 1);
  BbWriteMask32(Device, RegPlcpHistogram, BitStsDisTrigByBrk, 1);
  for Page := 0 to PageEht - 1 do
  begin
    if Page = PageReserved9 then
      Continue;
    { rtw89_physts_ie_page_valid: the pages after the reserved one sit
      a slot lower. }
    Slot := Page;
    if Page > PageReserved9 then
      Dec(Slot);
    Address := RegPhyStatusBitmapStart + LongWord(Slot) * 4;
    Value := BbRead32(Device, Address);
    if (Page = PageHeMu) or (Page = PageVhtMu) then
      Value := Value or (1 shl IeDownlinkMu)
    else if Page = PageTriggerBased then
      Value := Value or (1 shl IeDownlinkMu) or (1 shl IeCommonOfdm)
    else if Page >= PageCck then
    begin
      Value := Value and not (((1 shl (IePathD + 1)) - 1) and not ((1 shl IePathA) - 1));
      if Page = PageCck then
        Value := Value or (1 shl IeCommonOfdm)
      else if Page >= PageHt then
        Value := Value or (1 shl IeOfdmUserSegment0);
    end;
    if Device^.Model^.Chip = ChipRtl8852a then
      Value := Value and BitPhyStatusBitmap8852a;
    BbWrite32(Device, Address, Value);
  end;
end;

{ __rtw8852bx_ctrl_btg_bt_rx. }
procedure ShareBluetoothReceive(Device: PRealtekDevice; Enable: Boolean);
begin
  BbWriteMask32(Device, RegPath0BandSelV1, BitPathBtShare, Ord(Enable));
  BbWriteMask32(Device, RegPath0BandSelV1, BitPathBtgPath, 0);
  BbWriteMask32(Device, RegPath1BandSelV1, BitPathBtShare, Ord(Enable));
  BbWriteMask32(Device, RegPath1BandSelV1, BitPathBtgPath, Ord(Enable));
  BbWriteMask32(Device, RegChbwModV1, BitBtShare, Ord(Enable));
  BbWriteMask32(Device, RegBtDynDcEstEnV1, BitBtDynDcEstEnMsk, 1);
  BbWriteMask32(Device, RegGntBtWgtEn, BitGntBtWgtEn, Ord(Enable));
  if Enable then
  begin
    BbWriteMask32(Device, RegPath1GLna6Op1dbV1, BitPath1GLna6Op1dbV1, $20);
    BbWriteMask32(Device, RegPath1GTia0Lna6Op1dbV1, BitPath1GTia0Lna6Op1dbV1, $30);
    BbWriteMask32(Device, RegPmacGnt, BitPmacGntP1, 0);
    BbWriteMask32(Device, RegFc0BwV1, BitAntRxBtSeg0, 2);
  end
  else
  begin
    BbWriteMask32(Device, RegPath1GLna6Op1dbV1, BitPath1GLna6Op1dbV1, $1A);
    BbWriteMask32(Device, RegPath1GTia0Lna6Op1dbV1, BitPath1GTia0Lna6Op1dbV1, $2A);
    BbWriteMask32(Device, RegPmacGnt, BitPmacGntP1, $C);
    BbWriteMask32(Device, RegFc0BwV1, BitAntRxBtSeg0, 0);
  end;
end;

procedure ConfigureReceivePaths(Device: PRealtekDevice);
begin
  if Device^.Model^.Chip <> ChipRtl8852b then
    Exit;
  { __rtw8852bx_bb_ctrl_rx_path (RF_AB). }
  BbWriteMask32(Device, RegChbwModV1, BitAntRxSeg0, 3);
  BbWriteMask32(Device, RegFc0BwV1, BitAntRx1rccaSeg0, 3);
  BbWriteMask32(Device, RegFc0BwV1, BitAntRx1rccaSeg1, 3);
  BbWriteMask32(Device, RegRxhtMcsLimit, BitRxhtMcsLimit, 1);
  BbWriteMask32(Device, RegRxhtMcsLimit, BitRxvhtMcsLimit, 1);
  BbWriteMask32(Device, RegRxhe, BitRxheUserMax, 4);
  BbWriteMask32(Device, RegRxhe, BitRxheMaxNss, 1);
  BbWriteMask32(Device, RegRxhe, BitRxhetbMaxNss, 1);
  SetGainOffset(Device, Device^.Channel.Subband);
  ShareBluetoothReceive(Device, Device^.Channel.Band = RealtekBand2Ghz);
  BbWriteMask32(Device, RegP1TxpwRstb, BitTxpwRstbManonTssi, 1);
  BbWriteMask32(Device, RegP1TxpwRstb, BitTxpwRstbManonTssi, 3);
  { rtw8852bx_bb_ctrl_rf_mode_rx_path (RF_AB). }
  BbWriteMask32(Device, RegP0Rfmode, BitRfmodeOriTxrxFtmTx, $1233312);
  BbWriteMask32(Device, RegP0RfmodeFtmRx, BitRfmodeFtmRx, $333);
  BbWriteMask32(Device, RegP1Rfmode, BitRfmodeOriTxrxFtmTx, $1233312);
  BbWriteMask32(Device, RegP1RfmodeFtmRx, BitRfmodeFtmRx, $333);
  { Two streams. }
  BbWriteMask32(Device, RegRxhtMcsLimit, BitRxhtMcsLimit, 1);
  BbWriteMask32(Device, RegRxhtMcsLimit, BitRxvhtMcsLimit, 1);
  BbWriteMask32(Device, RegRxhe, BitRxheMaxNss, 1);
  BbWriteMask32(Device, RegRxhe, BitRxhetbMaxNss, 1);
  BbWriteMask32(Device, RegMacSel, BitMacSelMod, 0);
end;

end.
