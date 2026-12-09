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
  The BB's packet generator (PMAC) as TSSI alignment drives it
  (rtw8852b_common.c): an HT20 MCS7 PLCP (__rtw8852bx_bb_set_plcp_tx),
  the transmit and receive paths (__rtw8852bx_bb_cfg_tx_path,
  __rtw8852bx_bb_ctrl_rx_path with the BT share of path B), the test
  power (__rtw8852bx_bb_set_power), packet transmission on and off
  (__rtw8852bx_bb_set_pmac_pkt_tx), the switch back to the MAC's
  transmissions (__rtw8852bx_bb_tx_mode_switch), and the backup of
  what it changes (__rtw8852bx_bb_backup_tssi/restore_tssi).
}
unit RealtekWireless.CalibrationTestTransmit;

{$mode objfpc}

interface

uses
  RealtekWireless.Device,
  RealtekWireless.ChannelPlan;

type
  { struct rtw8852bx_bb_tssi_bak. }
  TTestTransmitBackup = record
    TxPath: Byte;
    RxPath: Byte;
    Path0RfMode: LongWord;
    Path0RfModeFtm: LongWord;
    Path1RfMode: LongWord;
    Path1RfModeFtm: LongWord;
    TxPower: LongInt;
  end;

procedure SetTestPlcp(Device: PRealtekDevice);
{ TxPath: an rtw89_rf_path (PathA, PathB, PathAB; others change only
  the MAC selection). }
procedure ConfigureTestTransmitPath(Device: PRealtekDevice; TxPath: Integer);
{ RxPath: an rtw89_rf_path_bit set. }
procedure ControlReceivePath(Device: PRealtekDevice; RxPath: Integer; const Channel: TRealtekChannel);
procedure SetTestPower(Device: PRealtekDevice; PowerDbm: SmallInt);
procedure SetTestPacketTransmit(Device: PRealtekDevice; Enable: Boolean; Count, Period, TransmitTime: Word;
  const Channel: TRealtekChannel);
procedure SwitchTransmitMode(Device: PRealtekDevice; Mode: Byte);
procedure BackupTestTransmit(Device: PRealtekDevice; out Backup: TTestTransmitBackup);
procedure RestoreTestTransmit(Device: PRealtekDevice; const Backup: TTestTransmitBackup);

implementation

uses
  RealtekWireless.Phy,
  RealtekWireless.Channel,
  RealtekWireless.CalibrationRegisters,
  RealtekWireless.CalibrationTables,
  RealtekWireless.CalibrationState;

const
  { rtw8852bx_pmac_ht20_mcs7_tbl. }
  PmacHt20Mcs7Settings: array[0..119] of TCalibrationRegister = (
    (Address: $4580; Mask: $FFFF; Value: $0),
    (Address: $4580; Mask: $FFFF0000; Value: $0),
    (Address: $4584; Mask: $FFFF; Value: $0),
    (Address: $4584; Mask: $FFFF0000; Value: $0),
    (Address: $4580; Mask: $FFFF; Value: $1),
    (Address: $4578; Mask: $FFFFFF; Value: $2018B),
    (Address: $4570; Mask: $3FFFFFF; Value: $7),
    (Address: $4574; Mask: $3FFFFFF; Value: $32407),
    (Address: $45B8; Mask: $10; Value: $0),
    (Address: $45B8; Mask: $100; Value: $0),
    (Address: $45B8; Mask: $80; Value: $0),
    (Address: $45B8; Mask: $8; Value: $0),
    (Address: $45A0; Mask: $FF00; Value: $0),
    (Address: $45A0; Mask: $FF000000; Value: $1),
    (Address: $45A4; Mask: $FF00; Value: $2),
    (Address: $45A4; Mask: $FF000000; Value: $3),
    (Address: $45B8; Mask: $20; Value: $0),
    (Address: $4568; Mask: $E0000000; Value: $0),
    (Address: $45B8; Mask: $2; Value: $1),
    (Address: $456C; Mask: $E0000000; Value: $0),
    (Address: $45B4; Mask: $6000; Value: $0),
    (Address: $45B4; Mask: $1800; Value: $1),
    (Address: $45B8; Mask: $40; Value: $0),
    (Address: $45B8; Mask: $4; Value: $0),
    (Address: $45B8; Mask: $200; Value: $0),
    (Address: $4598; Mask: $F8000000; Value: $0),
    (Address: $45B8; Mask: $100000; Value: $0),
    (Address: $45A8; Mask: $FC0; Value: $0),
    (Address: $45B8; Mask: $200000; Value: $0),
    (Address: $45B0; Mask: $38; Value: $0),
    (Address: $45B0; Mask: $1C0; Value: $0),
    (Address: $45A0; Mask: $FF; Value: $0),
    (Address: $45B8; Mask: $400000; Value: $0),
    (Address: $4590; Mask: $7FF; Value: $0),
    (Address: $45B0; Mask: $E00; Value: $0),
    (Address: $45AC; Mask: $1F; Value: $0),
    (Address: $45B8; Mask: $800000; Value: $0),
    (Address: $45A8; Mask: $3F000; Value: $0),
    (Address: $45B8; Mask: $1000000; Value: $0),
    (Address: $45B0; Mask: $7000; Value: $0),
    (Address: $45B0; Mask: $38000; Value: $0),
    (Address: $45A0; Mask: $FF0000; Value: $0),
    (Address: $45B8; Mask: $2000000; Value: $0),
    (Address: $4590; Mask: $3FF800; Value: $0),
    (Address: $45B0; Mask: $1C0000; Value: $0),
    (Address: $45AC; Mask: $3E0; Value: $0),
    (Address: $45B8; Mask: $4000000; Value: $0),
    (Address: $45A8; Mask: $FC0000; Value: $0),
    (Address: $45B8; Mask: $8000000; Value: $0),
    (Address: $45B0; Mask: $E00000; Value: $0),
    (Address: $45B0; Mask: $7000000; Value: $0),
    (Address: $45A4; Mask: $FF; Value: $0),
    (Address: $45B8; Mask: $10000000; Value: $0),
    (Address: $4594; Mask: $7FF; Value: $0),
    (Address: $45B0; Mask: $38000000; Value: $0),
    (Address: $45AC; Mask: $7C00; Value: $0),
    (Address: $45B8; Mask: $20000000; Value: $0),
    (Address: $45A8; Mask: $3F000000; Value: $0),
    (Address: $45B8; Mask: $40000000; Value: $0),
    (Address: $45B4; Mask: $7; Value: $0),
    (Address: $45B4; Mask: $38; Value: $0),
    (Address: $45A4; Mask: $FF0000; Value: $0),
    (Address: $45B8; Mask: $80000000; Value: $0),
    (Address: $4594; Mask: $3FF800; Value: $0),
    (Address: $45B4; Mask: $1C0; Value: $0),
    (Address: $4598; Mask: $F8000000; Value: $0),
    (Address: $45B8; Mask: $100000; Value: $0),
    (Address: $45A8; Mask: $FC0; Value: $7),
    (Address: $45B8; Mask: $200000; Value: $0),
    (Address: $45B0; Mask: $38; Value: $0),
    (Address: $45B0; Mask: $1C0; Value: $0),
    (Address: $45A0; Mask: $FF; Value: $0),
    (Address: $45B4; Mask: $6000000; Value: $0),
    (Address: $45B0; Mask: $7; Value: $0),
    (Address: $45B8; Mask: $80000; Value: $0),
    (Address: $45A8; Mask: $3F; Value: $0),
    (Address: $457C; Mask: $FFE00000; Value: $1),
    (Address: $4530; Mask: $FFFFFFFF; Value: $0),
    (Address: $4588; Mask: $3FFF; Value: $0),
    (Address: $4598; Mask: $1FF; Value: $0),
    (Address: $4534; Mask: $FFFFFFFF; Value: $0),
    (Address: $4538; Mask: $FFFFFFFF; Value: $0),
    (Address: $453C; Mask: $FFFFFFFF; Value: $0),
    (Address: $4588; Mask: $FFFC000; Value: $0),
    (Address: $4598; Mask: $3FE00; Value: $0),
    (Address: $4540; Mask: $FFFFFFFF; Value: $0),
    (Address: $4544; Mask: $FFFFFFFF; Value: $0),
    (Address: $4548; Mask: $FFFFFFFF; Value: $0),
    (Address: $458C; Mask: $3FFF; Value: $0),
    (Address: $4598; Mask: $7FC0000; Value: $0),
    (Address: $454C; Mask: $FFFFFFFF; Value: $0),
    (Address: $4550; Mask: $FFFFFFFF; Value: $0),
    (Address: $4554; Mask: $FFFFFFFF; Value: $0),
    (Address: $458C; Mask: $FFFC000; Value: $0),
    (Address: $459C; Mask: $1FF; Value: $0),
    (Address: $4558; Mask: $FFFFFFFF; Value: $0),
    (Address: $455C; Mask: $FFFFFFFF; Value: $0),
    (Address: $4530; Mask: $FFFFFFFF; Value: $4E790001),
    (Address: $4588; Mask: $3FFF; Value: $0),
    (Address: $4598; Mask: $1FF; Value: $1),
    (Address: $4534; Mask: $FFFFFFFF; Value: $0),
    (Address: $4538; Mask: $FFFFFFFF; Value: $4B),
    (Address: $45AC; Mask: $38000000; Value: $7),
    (Address: $4588; Mask: $F0000000; Value: $0),
    (Address: $459C; Mask: $7E000000; Value: $0),
    (Address: $45B8; Mask: $40000; Value: $0),
    (Address: $45B8; Mask: $20000; Value: $0),
    (Address: $4590; Mask: $FFC00000; Value: $0),
    (Address: $45B8; Mask: $4000; Value: $0),
    (Address: $4578; Mask: $FF000000; Value: $0),
    (Address: $45B8; Mask: $400; Value: $0),
    (Address: $45B8; Mask: $800; Value: $0),
    (Address: $45B8; Mask: $1000; Value: $0),
    (Address: $45B8; Mask: $2000; Value: $0),
    (Address: $45B4; Mask: $18000; Value: $0),
    (Address: $45AC; Mask: $7800000; Value: $0),
    (Address: $45B4; Mask: $600; Value: $2),
    (Address: $459C; Mask: $1FE00; Value: $80),
    (Address: $45AC; Mask: $78000; Value: $3),
    (Address: $459C; Mask: $1FE0000; Value: $1));

  { enum rtw8852bx_pmac_mode. }
  PmacPacketsTransmit = 1;
  PmacContinuousTransmit = 3;

type
  { struct rtw8852bx_bb_pmac_info. }
  TPmacInfo = record
    Enable: Boolean;
    Cck: Boolean;
    Mode: Byte;
    Count: Word;
    Period: Word;
    TransmitTime: Word;
  end;

procedure SetTestPlcp(Device: PRealtekDevice);
begin
  WriteCalibrationRegisters(Device, PmacHt20Mcs7Settings);
end;

{ rtw8852bx_stop_pmac_tx. }
procedure StopPmacTransmit(Device: PRealtekDevice; const Info: TPmacInfo);
begin
  if Info.Mode = PmacContinuousTransmit then
    BbWriteMask32(Device, RegPmacTxPrd, BitPmacCtxEn, 0)
  else if Info.Mode = PmacPacketsTransmit then
    BbWriteMask32(Device, RegPmacTxPrd, BitPmacPtxEn, 0);
end;

{ rtw8852bx_start_pmac_tx. }
procedure StartPmacTransmit(Device: PRealtekDevice; const Info: TPmacInfo);
begin
  if (Info.Mode = PmacContinuousTransmit) and not Info.Cck then
    BbWriteMask32(Device, RegPmacTxPrd, BitPmacCtxEn, 1)
  else if Info.Mode = PmacPacketsTransmit then
  begin
    BbWriteMask32(Device, RegPmacTxPrd, BitPmacPtxEn, 1);
    BbWriteMask32(Device, RegPmacTxPrd, BitPmacTxPrdMsk, Info.Period);
    BbWriteMask32(Device, RegPmacTxCnt, BitPmacTxCntMsk, Info.Count);
  end;
  BbWriteMask32(Device, RegPmacTxCtrl, BitPmacTxenDis, 1);
  BbWriteMask32(Device, RegPmacTxCtrl, BitPmacTxenDis, 0);
end;

{ rtw8852bx_bb_set_pmac_tx. }
procedure SetPmacTransmit(Device: PRealtekDevice; const Info: TPmacInfo; const Channel: TRealtekChannel);
begin
  if not Info.Enable then
  begin
    StopPmacTransmit(Device, Info);
    BbWriteMask32(Device, RegPdCtrl, BitPdHitDis, 0);
    if Channel.Band = RealtekBand2Ghz then
      BbClear32(Device, RegRxcca, BitRxccaDis);
    Exit;
  end;
  BbWriteMask32(Device, RegPmacGnt, BitPmacGntTxen, 1);
  BbWriteMask32(Device, RegPmacGnt, BitPmacGntRxen, 1);
  BbWriteMask32(Device, RegPmacRxCfg1, BitPmacOpt1Msk, $3F);
  BbWriteMask32(Device, RegRstbAsync, BitRstbAsyncAll, 0);
  BbWriteMask32(Device, RegPdCtrl, BitPdHitDis, 1);
  BbSet32(Device, RegRxcca, BitRxccaDis);
  BbWriteMask32(Device, RegRstbAsync, BitRstbAsyncAll, 1);
  StartPmacTransmit(Device, Info);
end;

procedure SetTestPacketTransmit(Device: PRealtekDevice; Enable: Boolean; Count, Period, TransmitTime: Word;
  const Channel: TRealtekChannel);
var
  Info: TPmacInfo;
begin
  Info.Enable := Enable;
  Info.Cck := False;
  Info.Mode := PmacPacketsTransmit;
  Info.Count := Count;
  Info.Period := Period;
  Info.TransmitTime := TransmitTime;
  SetPmacTransmit(Device, Info, Channel);
end;

procedure SetTestPower(Device: PRealtekDevice; PowerDbm: SmallInt);
begin
  BbWriteMask32(Device, RegMacSel, BitMacSelPwrEn, 1);
  BbWriteMask32(Device, RegTxpwr, BitTxpwrMsk, LongWord(LongInt(PowerDbm)));
end;

procedure ConfigureTestTransmitPath(Device: PRealtekDevice; TxPath: Integer);
begin
  BbWriteMask32(Device, RegMacSel, BitMacSelMod, 7);
  if TxPath = PathA then
  begin
    BbWriteMask32(Device, RegTxpathSel, BitTxpathSelMsk, 1);
    BbWriteMask32(Device, RegTxnssMap, BitTxnssMapMsk, 0);
  end
  else if TxPath = PathB then
  begin
    BbWriteMask32(Device, RegTxpathSel, BitTxpathSelMsk, 2);
    BbWriteMask32(Device, RegTxnssMap, BitTxnssMapMsk, 0);
  end
  else if TxPath = PathAB then
  begin
    BbWriteMask32(Device, RegTxpathSel, BitTxpathSelMsk, 3);
    BbWriteMask32(Device, RegTxnssMap, BitTxnssMapMsk, 4);
  end;
end;

procedure SwitchTransmitMode(Device: PRealtekDevice; Mode: Byte);
begin
  if Mode <> 0 then
    Exit;
  BbWriteMask32(Device, RegPmacGnt, BitPmacGntTxen, 0);
  BbWriteMask32(Device, RegPmacGnt, BitPmacGntRxen, 0);
  BbWriteMask32(Device, RegPmacRxCfg1, BitPmacOpt1Msk, 0);
  BbWriteMask32(Device, RegPmacRxmod, BitPmacRxmodMsk, 0);
  BbWriteMask32(Device, RegMacSel, BitMacSelDpdEn, 0);
  BbWriteMask32(Device, RegMacSel, BitMacSelMod, 0);
  BbWriteMask32(Device, RegMacSel, BitMacSelPwrEn, 0);
end;

procedure BackupTestTransmit(Device: PRealtekDevice; out Backup: TTestTransmitBackup);
begin
  Backup.TxPath := BbReadMask32(Device, RegTxpathSel, BitTxpathSelMsk);
  Backup.RxPath := BbReadMask32(Device, RegChbwModV1, BitAntRxSeg0);
  Backup.Path0RfMode := BbReadMask32(Device, RegP0Rfmode, MaskDword);
  Backup.Path0RfModeFtm := BbReadMask32(Device, RegP0RfmodeFtmRx, MaskDword);
  Backup.Path1RfMode := BbReadMask32(Device, RegP1Rfmode, MaskDword);
  Backup.Path1RfModeFtm := BbReadMask32(Device, RegP1RfmodeFtmRx, MaskDword);
  Backup.TxPower := SignExtend32(BbReadMask32(Device, RegTxpwr, BitTxpwrMsk), 8);
end;

procedure RestoreTestTransmit(Device: PRealtekDevice; const Backup: TTestTransmitBackup);
begin
  BbWriteMask32(Device, RegTxpathSel, BitTxpathSelMsk, Backup.TxPath);
  if Backup.TxPath = PathBitsAB then
    BbWriteMask32(Device, RegTxnssMap, BitTxnssMapMsk, $4)
  else
    BbWriteMask32(Device, RegTxnssMap, BitTxnssMapMsk, $0);
  BbWriteMask32(Device, RegChbwModV1, BitAntRxSeg0, Backup.RxPath);
  BbWriteMask32(Device, RegMacSel, BitMacSelPwrEn, 1);
  BbWriteMask32(Device, RegP0Rfmode, MaskDword, Backup.Path0RfMode);
  BbWriteMask32(Device, RegP0RfmodeFtmRx, MaskDword, Backup.Path0RfModeFtm);
  BbWriteMask32(Device, RegP1Rfmode, MaskDword, Backup.Path1RfMode);
  BbWriteMask32(Device, RegP1RfmodeFtmRx, MaskDword, Backup.Path1RfModeFtm);
  BbWriteMask32(Device, RegTxpwr, BitTxpwrMsk, LongWord(Backup.TxPower));
end;

{ __rtw8852bx_ctrl_btg_bt_rx: path B's 2 GHz LNA shared with the BT. }
procedure ControlBtgBluetoothReceive(Device: PRealtekDevice; Enable: Boolean);
begin
  if Enable then
  begin
    BbWriteMask32(Device, RegPath0BtShareV1, BitPath0BtShareV1, $1);
    BbWriteMask32(Device, RegPath0BtgPathV1, BitPath0BtgPathV1, $0);
    BbWriteMask32(Device, RegPath1GLna6Op1dbV1, BitPath1GLna6Op1dbV1, $20);
    BbWriteMask32(Device, RegPath1GTia0Lna6Op1dbV1, BitPath1GTia0Lna6Op1dbV1, $30);
    BbWriteMask32(Device, RegPath1BtShareV1, BitPath1BtShareV1, $1);
    BbWriteMask32(Device, RegPath1BtgPathV1, BitPath1BtgPathV1, $1);
    BbWriteMask32(Device, RegPmacGnt, BitPmacGntP1, $0);
    BbWriteMask32(Device, RegChbwModV1, BitBtShare, $1);
    BbWriteMask32(Device, RegFc0BwV1, BitAntRxBtSeg0, $2);
    BbWriteMask32(Device, RegBtDynDcEstEnV1, BitBtDynDcEstEnMsk, $1);
    BbWriteMask32(Device, RegGntBtWgtEn, BitGntBtWgtEn, $1);
  end
  else
  begin
    BbWriteMask32(Device, RegPath0BtShareV1, BitPath0BtShareV1, $0);
    BbWriteMask32(Device, RegPath0BtgPathV1, BitPath0BtgPathV1, $0);
    BbWriteMask32(Device, RegPath1GLna6Op1dbV1, BitPath1GLna6Op1dbV1, $1A);
    BbWriteMask32(Device, RegPath1GTia0Lna6Op1dbV1, BitPath1GTia0Lna6Op1dbV1, $2A);
    BbWriteMask32(Device, RegPath1BtShareV1, BitPath1BtShareV1, $0);
    BbWriteMask32(Device, RegPath1BtgPathV1, BitPath1BtgPathV1, $0);
    BbWriteMask32(Device, RegPmacGnt, BitPmacGntP1, $C);
    BbWriteMask32(Device, RegChbwModV1, BitBtShare, $0);
    BbWriteMask32(Device, RegFc0BwV1, BitAntRxBtSeg0, $0);
    BbWriteMask32(Device, RegBtDynDcEstEnV1, BitBtDynDcEstEnMsk, $1);
    BbWriteMask32(Device, RegGntBtWgtEn, BitGntBtWgtEn, $0);
  end;
end;

{ The receive limits of one (Selection 1 or 2) or both (3) paths. }
procedure SetReceivePaths(Device: PRealtekDevice; Selection, Limit: LongWord);
begin
  BbWriteMask32(Device, RegChbwModV1, BitAntRxSeg0, Selection);
  BbWriteMask32(Device, RegFc0BwV1, BitAntRx1rccaSeg0, Selection);
  BbWriteMask32(Device, RegFc0BwV1, BitAntRx1rccaSeg1, Selection);
  BbWriteMask32(Device, RegRxhtMcsLimit, BitRxhtMcsLimit, Limit);
  BbWriteMask32(Device, RegRxvhtMcsLimit, BitRxvhtMcsLimit, Limit);
  BbWriteMask32(Device, RegRxhe, BitRxheUserMax, 4);
  BbWriteMask32(Device, RegRxhe, BitRxheMaxNss, Limit);
  BbWriteMask32(Device, RegRxhe, BitRxhetbMaxNss, Limit);
end;

procedure ControlReceivePath(Device: PRealtekDevice; RxPath: Integer; const Channel: TRealtekChannel);
var
  ResetMask0, ResetMask1: LongWord;
begin
  if RxPath = PathBitA then
    SetReceivePaths(Device, 1, 0)
  else if RxPath = PathBitB then
    SetReceivePaths(Device, 2, 0)
  else if RxPath = PathBitsAB then
    SetReceivePaths(Device, 3, 1);

  SetGainOffset(Device, Channel.Subband);

  ControlBtgBluetoothReceive(Device, (Channel.Band = RealtekBand2Ghz) and
    ((RxPath = PathBitB) or (RxPath = PathBitsAB)));

  ResetMask0 := BitP0TxpwRstbManon or BitP0TxpwRstbTssi;
  ResetMask1 := BitP1TxpwRstbManon or BitP1TxpwRstbTssi;
  if RxPath = PathBitA then
  begin
    BbWriteMask32(Device, RegP0TxpwRstb, ResetMask0, 1);
    BbWriteMask32(Device, RegP0TxpwRstb, ResetMask0, 3);
  end
  else
  begin
    BbWriteMask32(Device, RegP1TxpwRstb, ResetMask1, 1);
    BbWriteMask32(Device, RegP1TxpwRstb, ResetMask1, 3);
  end;
end;

end.
