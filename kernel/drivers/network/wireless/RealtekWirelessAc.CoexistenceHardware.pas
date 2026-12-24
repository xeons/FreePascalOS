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

  Translated in part from Linux's rtw88 driver
  (drivers/net/wireless/realtek/rtw88), dual licensed GPL-2.0 OR
  BSD-3-Clause, used here under its BSD licence:

  Copyright (c) 2018-2019 Realtek Corporation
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
  The RTL8821C's coexistence hardware (rtw88's coex.c and the 8821C hooks
  in rtw8821c.c): the score board, the RFE type, the antenna switch and
  path, the PTA set up, the grant signals through the LTE coexistence
  window, the coexistence tables and TDMA cases, the Wi-Fi priority
  mask, the RF parameters and the TX limits.
}
unit RealtekWirelessAc.CoexistenceHardware;

{$mode objfpc}

interface

uses
  RealtekWirelessAc.Device;

{ rtw_coex_write_scbd. }
procedure WriteScoreBoard(Device: PAcDevice; Bits: Word; Enable: Boolean);
{ rtw_coex_monitor_bt_enable. }
procedure MonitorBluetoothEnable(Device: PAcDevice);
{ rtw8821c_coex_cfg_rfe_type. }
procedure SetRfeType(Device: PAcDevice);
{ rtw8821c_coex_cfg_init. }
procedure SetInitial(Device: PAcDevice);
{ rtw8821c_coex_cfg_gnt_debug. }
procedure SetGrantDebug(Device: PAcDevice);
{ rtw_coex_set_ant_path. }
procedure SetAntennaPath(Device: PAcDevice; Force: Boolean; Phase: Byte);
{ rtw_coex_table: a shared antenna case below 100, else 100 and up. }
procedure SetTable(Device: PAcDevice; Force: Boolean; Kind: Byte);
{ rtw_coex_tdma. }
procedure SetTdma(Device: PAcDevice; Force: Boolean; Kind: Byte);
{ rtw_coex_set_wl_pri_mask. }
procedure SetPriorityMask(Device: PAcDevice; Bit, Value: Byte);
{ rtw_coex_set_rf_para(wl_rf_para_rx[0]). }
procedure SetNormalRfParameters(Device: PAcDevice);
{ rtw_coex_limited_wl. }
procedure LimitTransmit(Device: PAcDevice);

implementation

uses
  RealtekWirelessAc.Registers,
  RealtekWirelessAc.Firmware,
  RealtekWirelessAc.Commands;

type
  TCoexTable = record
    Bluetooth, Wifi: LongWord;
  end;
  TCoexTdma = array[0..4] of Byte;

const
  { table_sant_8821c and table_nsant_8821c. }
  SharedTables: array[0..37] of TCoexTable = (
    (Bluetooth: $55555555; Wifi: $55555555), (Bluetooth: $55555555; Wifi: $55555555),
    (Bluetooth: $66555555; Wifi: $66555555), (Bluetooth: $AAAAAAAA; Wifi: $AAAAAAAA),
    (Bluetooth: $5A5A5A5A; Wifi: $5A5A5A5A), (Bluetooth: $FAFAFAFA; Wifi: $FAFAFAFA),
    (Bluetooth: $6A5A5555; Wifi: $AAAAAAAA), (Bluetooth: $6A5A56AA; Wifi: $6A5A56AA),
    (Bluetooth: $6A5A5A5A; Wifi: $6A5A5A5A), (Bluetooth: $66555555; Wifi: $5A5A5A5A),
    (Bluetooth: $66555555; Wifi: $6A5A5A5A), (Bluetooth: $66555555; Wifi: $AAAAAAAA),
    (Bluetooth: $66555555; Wifi: $6A5A5AAA), (Bluetooth: $66555555; Wifi: $6AAA6AAA),
    (Bluetooth: $66555555; Wifi: $6A5A5AAA), (Bluetooth: $66555555; Wifi: $AAAAAAAA),
    (Bluetooth: $FFFF55FF; Wifi: $FAFAFAFA), (Bluetooth: $FFFF55FF; Wifi: $6AFA5AFA),
    (Bluetooth: $AAFFFFAA; Wifi: $FAFAFAFA), (Bluetooth: $AA5555AA; Wifi: $5A5A5A5A),
    (Bluetooth: $AA5555AA; Wifi: $6A5A5A5A), (Bluetooth: $AA5555AA; Wifi: $AAAAAAAA),
    (Bluetooth: $FFFFFFFF; Wifi: $55555555), (Bluetooth: $FFFFFFFF; Wifi: $5A5A5A5A),
    (Bluetooth: $FFFFFFFF; Wifi: $5A5A5A5A), (Bluetooth: $FFFFFFFF; Wifi: $5A5A5AAA),
    (Bluetooth: $55555555; Wifi: $5A5A5A5A), (Bluetooth: $55555555; Wifi: $AAAAAAAA),
    (Bluetooth: $66555555; Wifi: $6A5A6A5A), (Bluetooth: $66556655; Wifi: $66556655),
    (Bluetooth: $66556AAA; Wifi: $6A5A6AAA), (Bluetooth: $FFFFFFFF; Wifi: $5AAA5AAA),
    (Bluetooth: $56555555; Wifi: $5A5A5AAA), (Bluetooth: $DAFFDAFF; Wifi: $DAFFDAFF),
    (Bluetooth: $DDFFDDFF; Wifi: $DDFFDDFF), (Bluetooth: $E5555555; Wifi: $E5555555),
    (Bluetooth: $EA5A5A5A; Wifi: $EA5A5A5A), (Bluetooth: $EA6A6A6A; Wifi: $EA6A6A6A));
  SeparateTables: array[0..23] of TCoexTable = (
    (Bluetooth: $FFFFFFFF; Wifi: $FFFFFFFF), (Bluetooth: $FFFF55FF; Wifi: $FAFAFAFA),
    (Bluetooth: $66555555; Wifi: $66555555), (Bluetooth: $AAAAAAAA; Wifi: $AAAAAAAA),
    (Bluetooth: $5A5A5A5A; Wifi: $5A5A5A5A), (Bluetooth: $FFFFFFFF; Wifi: $FFFFFFFF),
    (Bluetooth: $5AFA5AFA; Wifi: $5AFA5AFA), (Bluetooth: $55555555; Wifi: $FAFAFAFA),
    (Bluetooth: $66555555; Wifi: $FAFAFAFA), (Bluetooth: $66555555; Wifi: $5A5A5A5A),
    (Bluetooth: $66555555; Wifi: $6A5A5A5A), (Bluetooth: $66555555; Wifi: $AAAAAAAA),
    (Bluetooth: $FFFF55FF; Wifi: $FAFAFAFA), (Bluetooth: $FFFF55FF; Wifi: $5AFA5AFA),
    (Bluetooth: $FFFF55FF; Wifi: $AAAAAAAA), (Bluetooth: $FFFF55FF; Wifi: $FFFF55FF),
    (Bluetooth: $AAFFFFAA; Wifi: $5AFA5AFA), (Bluetooth: $AAFFFFAA; Wifi: $AAAAAAAA),
    (Bluetooth: $FFFFFFFF; Wifi: $FAFAFAFA), (Bluetooth: $FFFF55FF; Wifi: $FAFAFAFA),
    (Bluetooth: $FFFFFFFF; Wifi: $AAAAAAAA), (Bluetooth: $FFFF55FF; Wifi: $5AFA5AFA),
    (Bluetooth: $FFFF55FF; Wifi: $5AFA5AFA), (Bluetooth: $55FF55FF; Wifi: $55FF55FF));
  { tdma_sant_8821c and tdma_nsant_8821c. }
  SharedTdma: array[0..27] of TCoexTdma = (
    ($00, $00, $00, $00, $00), ($61, $45, $03, $11, $11), ($61, $3A, $03, $11, $11),
    ($61, $35, $03, $11, $11), ($61, $20, $03, $11, $11), ($61, $3A, $03, $11, $11),
    ($61, $45, $03, $11, $10), ($61, $35, $03, $11, $10), ($61, $30, $03, $11, $10),
    ($61, $20, $03, $11, $10), ($61, $10, $03, $11, $10), ($61, $08, $03, $11, $15),
    ($61, $08, $03, $10, $14), ($51, $08, $03, $10, $54), ($51, $08, $03, $10, $55),
    ($51, $08, $07, $10, $54), ($51, $45, $03, $10, $50), ($51, $3A, $03, $11, $50),
    ($51, $30, $03, $10, $50), ($51, $21, $03, $10, $50), ($51, $10, $03, $10, $50),
    ($51, $4A, $03, $10, $50), ($51, $08, $03, $30, $54), ($55, $08, $03, $10, $54),
    ($65, $10, $03, $11, $10), ($51, $10, $03, $10, $51), ($51, $21, $03, $10, $50),
    ($61, $08, $03, $11, $11));
  SeparateTdma: array[0..21] of TCoexTdma = (
    ($00, $00, $00, $40, $00), ($61, $45, $03, $11, $11), ($61, $25, $03, $11, $11),
    ($61, $35, $03, $11, $11), ($61, $20, $03, $11, $11), ($61, $10, $03, $11, $11),
    ($61, $45, $03, $11, $10), ($61, $30, $03, $11, $10), ($61, $30, $03, $11, $10),
    ($61, $20, $03, $11, $10), ($61, $10, $03, $11, $10), ($61, $10, $03, $11, $11),
    ($61, $08, $03, $10, $14), ($51, $08, $03, $10, $54), ($51, $08, $03, $10, $55),
    ($51, $08, $07, $10, $54), ($51, $45, $03, $10, $50), ($51, $3A, $03, $10, $50),
    ($51, $30, $03, $10, $50), ($51, $21, $03, $10, $50), ($51, $21, $03, $10, $50),
    ($51, $10, $03, $10, $50));
  { rf_para_rx_8821c[0], the one the actions here use: no Wi-Fi or
    Bluetooth TX power decrease, no Wi-Fi low gain, BT LNA level 7. }
  NormalBluetoothPowerLevel = 0;
  NormalBluetoothLnaLevel = 7;
  DefaultBreakTable = $F0FFFFFF;
  TdmaTimerType2Slot = 0;
  NoBluetoothIqk = $FF;

{ rtw_coex_write_scbd (scbd_support, the old score board bit 10). }
procedure WriteScoreBoard(Device: PAcDevice; Bits: Word; Enable: Boolean);
var
  Value: Word;
begin
  Value := 2 or Device^.CoexScoreBoard;
  if (Bits and CoexScbdFix2m) <> 0 then
  begin
    if Enable then
      Value := Value and not CoexScbdFix2m
    else
      Value := Value or CoexScbdFix2m;
  end
  else if Enable then
    Value := Value or Bits
  else
    Value := Value and not Bits;
  if Value <> Device^.CoexScoreBoard then
  begin
    Device^.CoexScoreBoard := Value;
    Write16(Device, RegWifiBtInfo, Value or BitBtIntEn);
  end;
end;

function ReadScoreBoard(Device: PAcDevice): Word;
begin
  Result := Read16(Device, RegWifiBtInfo) and not Word(BitBtIntEn);
end;

{ rtw_coex_monitor_bt_enable. }
procedure MonitorBluetoothEnable(Device: PAcDevice);
var
  Disabled: Boolean;
begin
  Disabled := (ReadScoreBoard(Device) and CoexScbdOnoff) = 0;
  if Device^.CoexBluetoothDisabled <> Disabled then
  begin
    Device^.CoexBluetoothDisabled := Disabled;
    Device^.CoexBluetoothLnaLevel := 0;
  end;
end;

{ rtw8821c_coex_cfg_rfe_type. }
procedure SetRfeType(Device: PAcDevice);
begin
  Device^.CoexRfeModule := Device^.Efuse.RfeOption;
  Device^.CoexAntennaPolarity := 0;
  Device^.CoexAntennaSwitchExists := True;
  Device^.CoexWlgAtBtg := False;
  case Device^.CoexRfeModule of
    2, 10, 7, 15:
      Device^.CoexWlgAtBtg := True;
    3, 11:
      Device^.CoexAntennaPolarity := 1;
    4, 12:
      begin
        Device^.CoexWlgAtBtg := True;
        Device^.CoexAntennaPolarity := 1;
      end;
    5, 13, 6, 14:
      Device^.CoexAntennaSwitchExists := False;
  end;
end;

{ rtw8821c_coex_cfg_ant_switch. }
procedure SetAntennaSwitch(Device: PAcDevice; ControlType, Position: Byte);
var
  Status: LongWord;
  Inverse: Boolean;
  Value: Byte;
begin
  Status := (LongWord(ControlType) shl LowestBit(CtrlTypeMask)) or Position;
  if Status = Device^.CoexSwitchStatus then
    Exit;
  if Device^.CoexWlgAtBtg then
  begin
    ControlType := CoexSwitchCtrlByBbsw;
    if Device^.CoexAntennaPolarity <> 0 then
      Position := CoexSwitchToWla
    else
      Position := CoexSwitchToWlgBt;
  end;
  Device^.CoexSwitchStatus := Status;
  Inverse := Device^.CoexAntennaPolarity = 1;
  case ControlType of
    CoexSwitchCtrlByPta:
      begin
        Clear32(Device, RegLedCfg, BitDpdtSelEn);
        Set32(Device, RegLedCfg, BitDpdtWlSel);
        WriteMask8(Device, RegRfeCtrl8, BitMaskRfeSel89, PtaCtrlPin);
        if Inverse then
          Value := 1
        else
          Value := 2;
        WriteMask32(Device, RegRfeCtrl8, BitMaskRRfeSel15, Value);
      end;
    CoexSwitchCtrlByAntdiv:
      begin
        Clear32(Device, RegLedCfg, BitDpdtSelEn);
        Set32(Device, RegLedCfg, BitDpdtWlSel);
        WriteMask8(Device, RegRfeCtrl8, BitMaskRfeSel89, AntdicCtrlPin);
      end;
    CoexSwitchCtrlByMac:
      begin
        Set32(Device, RegLedCfg, BitDpdtSelEn);
        if Inverse then
          Value := 1
        else
          Value := 0;
        WriteMask8(Device, RegPadCtrl1, BitSwDpdtSelData, Value);
      end;
    CoexSwitchCtrlByFw:
      begin
        Clear32(Device, RegLedCfg, BitDpdtSelEn);
        Set32(Device, RegLedCfg, BitDpdtWlSel);
      end;
    CoexSwitchCtrlByBt:
      begin
        Clear32(Device, RegLedCfg, BitDpdtSelEn);
        Clear32(Device, RegLedCfg, BitDpdtWlSel);
      end;
  else
    Clear32(Device, RegLedCfg, BitDpdtSelEn);
    Set32(Device, RegLedCfg, BitDpdtWlSel);
    WriteMask8(Device, RegRfeCtrl8, BitMaskRfeSel89, DpdtCtrlPin);
    if Position = CoexSwitchToWlgBt then
    begin
      if (Device^.CoexRfeModule <> 4) and (Device^.CoexRfeModule <> 2) then
        Value := 3
      else if Inverse then
        Value := 1
      else
        Value := 2;
    end
    else if Position = CoexSwitchToWlg then
    begin
      if Inverse then
        Value := 1
      else
        Value := 2;
    end
    else if Inverse then
      Value := 2
    else
      Value := 1;
    WriteMask32(Device, RegRfeCtrl8, BitMaskRRfeSel15, Value);
  end;
  if ControlType = CoexSwitchCtrlByBt then
  begin
    Clear8(Device, RegCtrlType, BitCtrlType1);
    Clear8(Device, RegCtrlType, BitCtrlType2);
  end
  else
  begin
    Set8(Device, RegCtrlType, BitCtrlType1);
    Set8(Device, RegCtrlType, BitCtrlType2);
  end;
end;

{ rtw8821c_coex_cfg_init. }
procedure SetInitial(Device: PAcDevice);
begin
  Set8(Device, RegBcnCtrl, BitEnBcnFunction);
  WriteMask8(Device, RegBtTdmaTime, BitMaskSampleRate, 5);
  Write8(Device, RegBtStatCtrl, BtCntEnable);
  Set32(Device, RegGpioMuxcfg, BitBtPtaEn);
  Set32(Device, RegGpioMuxcfg, BitPoBtPtaPins);
  Set8(Device, RegQueueCtrl, BitPtaWlTxEn);
  Clear8(Device, RegQueueCtrl, BitPtaEdccaEn);
  Set16(Device, RegBtCoexV2, BitGntBtPolarity);
  WriteMask8(Device, RegBtCoexTableH + 3, BitBcnQueue, BcnPriEn);
end;

{ rtw8821c_coex_cfg_gnt_debug. }
procedure SetGrantDebug(Device: PAcDevice);
begin
  Clear32(Device, RegPadCtrl1, BitBtgpSpiEn);
  Clear32(Device, RegPadCtrl1, BitBtgpJtagEn);
  Clear32(Device, RegGpioMuxcfg, BitFspiEn);
  Clear32(Device, RegPadCtrl1, BitLed1dis);
  Clear32(Device, RegSysSdioCtrl, BitSdioInt);
  Clear32(Device, RegSysSdioCtrl, BitDbgGntWlBt);
end;

{ rtw_coex_write_indirect_reg. }
procedure WriteIndirect(Device: PAcDevice; Offset: Word; Mask, Value: LongWord);
var
  Current: LongWord;
begin
  if not LteCoexRead(Device, Offset, Current) then
  begin
    SayLine(Device, 'coexistence: failed to read indirect register');
    Current := 0;
  end;
  Current := (Current and not Mask) or ((Value shl LowestBit(Mask)) and Mask);
  if not LteCoexWrite(Device, Offset, Current) then
    SayLine(Device, 'coexistence: failed to write indirect register');
end;

procedure SetGrantBluetooth(Device: PAcDevice; State: Byte);
begin
  WriteIndirect(Device, LteCoexCtrl, $C000, State);
  WriteIndirect(Device, LteCoexCtrl, $0C00, State);
end;

procedure SetGrantWifi(Device: PAcDevice; State: Byte);
begin
  WriteIndirect(Device, LteCoexCtrl, $3000, State);
  WriteIndirect(Device, LteCoexCtrl, $0300, State);
end;

{ rtw_coex_coex_ctrl_owner (the 8821C has no btg_reg). }
procedure SetControlOwner(Device: PAcDevice; Wifi: Boolean);
begin
  if Wifi then
    Set8(Device, RegSysSdioCtrl + 3, BitLteMuxCtrlPath shr 24)
  else
    Clear8(Device, RegSysSdioCtrl + 3, BitLteMuxCtrlPath shr 24);
end;

{ rtw_coex_check_rfk. }
procedure CheckCalibration(Device: PAcDevice);
var
  Count: Integer;
  BluetoothBusy, WifiBusy: Boolean;
begin
  if not Device^.CoexWlgAtBtg or (Device^.CoexBluetoothIqkState = NoBluetoothIqk) then
    Exit;
  Count := 0;
  repeat
    BluetoothBusy := (ReadScoreBoard(Device) and CoexScbdBtRfk) <> 0;
    WifiBusy := (Read8(Device, RegArfr4) and BitWlRfk) <> 0;
    if not BluetoothBusy and not WifiBusy then
      Break;
    WaitMilliseconds(CoexMinDelay);
    Inc(Count);
  until Count >= CoexRfkTimeout div CoexMinDelay;
  if Count >= CoexRfkTimeout div CoexMinDelay then
    Device^.CoexBluetoothIqkState := NoBluetoothIqk;
end;

{ rtw_coex_set_ant_path. }
procedure SetAntennaPath(Device: PAcDevice; Force: Boolean; Phase: Byte);
var
  ControlType, Position: Byte;
begin
  if not Force and (Device^.CoexAntennaPhase = Phase) then
    Exit;
  Device^.CoexAntennaPhase := Phase;
  CheckCalibration(Device);
  case Phase of
    CoexSetAntPoweron:
      begin
        SetControlOwner(Device, Device^.CoexBluetoothDisabled);
        ControlType := CoexSwitchCtrlByBbsw;
        Position := CoexSwitchToBt;
      end;
    CoexSetAntInit:
      begin
        if Device^.CoexBluetoothDisabled then
        begin
          SetGrantBluetooth(Device, CoexGntSetSwLow);
          SetGrantWifi(Device, CoexGntSetSwHigh);
        end
        else
        begin
          SetGrantBluetooth(Device, CoexGntSetSwHigh);
          SetGrantWifi(Device, CoexGntSetSwLow);
        end;
        SetControlOwner(Device, True);
        ControlType := CoexSwitchCtrlByBbsw;
        Position := CoexSwitchToBt;
      end;
    CoexSetAntWonly:
      begin
        SetGrantBluetooth(Device, CoexGntSetSwLow);
        SetGrantWifi(Device, CoexGntSetSwHigh);
        SetControlOwner(Device, True);
        ControlType := CoexSwitchCtrlByBbsw;
        Position := CoexSwitchToWlg;
      end;
    CoexSetAntWoff:
      begin
        SetControlOwner(Device, False);
        ControlType := CoexSwitchCtrlByBt;
        Position := CoexSwitchToNocare;
      end;
    CoexSetAnt2g:
      begin
        SetGrantBluetooth(Device, CoexGntSetHwPta);
        SetGrantWifi(Device, CoexGntSetHwPta);
        SetControlOwner(Device, True);
        ControlType := CoexSwitchCtrlByPta;
        Position := CoexSwitchToNocare;
      end;
    CoexSetAnt5g:
      begin
        SetGrantBluetooth(Device, CoexGntSetHwPta);
        SetGrantWifi(Device, CoexGntSetSwHigh);
        SetControlOwner(Device, True);
        ControlType := CoexSwitchCtrlByBbsw;
        Position := CoexSwitchToWla;
      end;
    CoexSetAnt2gFreerun:
      begin
        SetGrantBluetooth(Device, CoexGntSetHwPta);
        SetGrantWifi(Device, CoexGntSetSwHigh);
        SetControlOwner(Device, True);
        ControlType := CoexSwitchCtrlByBbsw;
        Position := CoexSwitchToWlgBt;
      end;
    CoexSetAnt2gWlbt:
      begin
        SetGrantBluetooth(Device, CoexGntSetHwPta);
        SetGrantWifi(Device, CoexGntSetHwPta);
        SetControlOwner(Device, True);
        ControlType := CoexSwitchCtrlByBbsw;
        Position := CoexSwitchToWlgBt;
      end;
  else
    Exit;
  end;
  if Device^.CoexAntennaSwitchExists then
    SetAntennaSwitch(Device, ControlType, Position);
end;

{ rtw_coex_set_table and rtw_coex_table. }
procedure SetTable(Device: PAcDevice; Force: Boolean; Kind: Byte);
var
  Table: TCoexTable;
begin
  Device^.CoexTable := Kind;
  if Device^.Efuse.SharedAntenna then
  begin
    if Kind > High(SharedTables) then
      Exit;
    Table := SharedTables[Kind];
  end
  else
  begin
    Kind := Byte(Kind - 100);
    if Kind > High(SeparateTables) then
      Exit;
    Table := SeparateTables[Kind];
  end;
  if not Force and (Device^.CoexReason <> CoexRsnLps) and (Read32(Device, RegBtCoexTable0) = Table.Bluetooth) and
    (Read32(Device, RegBtCoexTable1) = Table.Wifi) then
    Exit;
  Write32(Device, RegBtCoexTable0, Table.Bluetooth);
  Write32(Device, RegBtCoexTable1, Table.Wifi);
  Write32(Device, RegBtCoexBrkTable, DefaultBreakTable);
end;

{ rtw_coex_tdma and rtw_coex_set_tdma (2-slot only: the 4-slot cases are
  A2DP's; no LPS, so the forced LPS off leaves nothing to undo). }
procedure SetTdma(Device: PAcDevice; Force: Boolean; Kind: Byte);
var
  TurnOn: Boolean;
  Index: Byte;
  Tdma: TCoexTdma;
begin
  { rtw_coex_tdma_timer_base(2 slot): the timer base starts as 2 slot. }
  if Device^.CoexTimerBase <> TdmaTimerType2Slot then
  begin
    Device^.CoexTimerBase := TdmaTimerType2Slot;
    SendBluetoothWifiControl(Device, CoexH2c69TdmaSlot, [Para1H2c69Tdma2slot, 0, 0, 0, 0]);
  end;
  TurnOn := (Kind <> 0) and (Kind <> 100);
  if not Force and (TurnOn = Device^.CoexTdmaOn) and (Kind = Device^.CoexTdma) then
    Exit;
  WriteScoreBoard(Device, CoexScbdTdma, Device^.CoexBusyTraffic);
  Device^.CoexTdmaOn := TurnOn;
  Device^.CoexTdma := Kind;
  if Device^.Efuse.SharedAntenna then
  begin
    if Kind > High(SharedTdma) then
      Exit;
    Tdma := SharedTdma[Kind];
  end
  else
  begin
    Index := Byte(Kind - 100);
    if Index > High(SeparateTdma) then
      Exit;
    Tdma := SeparateTdma[Index];
  end;
  SendCoexTdmaType(Device, Tdma[0], Tdma[1], Tdma[2], Tdma[3], Tdma[4]);
end;

{ rtw_coex_set_wl_pri_mask. }
procedure SetPriorityMask(Device: PAcDevice; Bit, Value: Byte);
begin
  WriteMask8(Device, RegBtCoexTableH + Bit div 8, 1 shl (Bit mod 8), Value);
end;

{ rtw_coex_set_rf_para(wl_rf_para_rx[0]): the Wi-Fi TX power and low
  gain hooks do nothing on the 8821C. }
procedure SetNormalRfParameters(Device: PAcDevice);
begin
  if Device^.CoexBluetoothPowerLevel <> NormalBluetoothPowerLevel then
  begin
    Device^.CoexBluetoothPowerLevel := NormalBluetoothPowerLevel;
    SendForceBluetoothPower(Device, NormalBluetoothPowerLevel);
  end;
  if Device^.CoexBluetoothLnaLevel <> NormalBluetoothLnaLevel then
  begin
    Device^.CoexBluetoothLnaLevel := NormalBluetoothLnaLevel;
    WriteScoreBoard(Device, CoexScbdRxgain, False);
  end;
end;

{ rtw_coex_limited_tx through rtw_coex_limited_wl. }
procedure LimitTransmit(Device: PAcDevice);
var
  Limit: Boolean;
begin
  Limit := not Device^.CoexUnder5g and (Device^.CoexBluetoothStatus <> CoexBtstatusNconIdle);
  if (Device^.CoexTransmitLimit = Limit) and (Device^.CoexAmpduLimit = Limit) then
    Exit;
  if not Device^.CoexTransmitLimit then
  begin
    Device^.CoexSavedDarfrc := Read32(Device, RegDarfrc);
    Device^.CoexSavedDarfrch := Read32(Device, RegDarfrch);
    Device^.CoexSavedRetryLimit := Read16(Device, RegRetryLimit);
  end;
  if not Device^.CoexAmpduLimit then
    Device^.CoexSavedAmpduTime := Read8(Device, RegAmpduMaxTimeV1);
  Device^.CoexTransmitLimit := Limit;
  Device^.CoexAmpduLimit := Limit;
  if Limit then
  begin
    Set8(Device, RegTxHangCtrl, BitEnGntBtAwake);
    Set8(Device, RegLifetimeEn, $F);
    Write16(Device, RegRetryLimit, $0808);
    Write32(Device, RegDarfrc, $1000000);
    Write32(Device, RegDarfrch, $4030201);
    Write8(Device, RegAmpduMaxTimeV1, $20);
  end
  else
  begin
    Clear8(Device, RegTxHangCtrl, BitEnGntBtAwake);
    Clear8(Device, RegLifetimeEn, $F);
    Write16(Device, RegRetryLimit, Device^.CoexSavedRetryLimit);
    Write32(Device, RegDarfrc, Device^.CoexSavedDarfrc);
    Write32(Device, RegDarfrch, Device^.CoexSavedDarfrch);
    Write8(Device, RegAmpduMaxTimeV1, Device^.CoexSavedAmpduTime);
  end;
end;

end.
