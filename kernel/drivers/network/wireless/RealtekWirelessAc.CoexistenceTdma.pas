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
  The coexistence mechanism's knobs on the RTL8821C (rtw88's coex.c with
  rtw8821c.c's tables): the coexistence tables (rtw_coex_table and the
  slot toggle's table A), the TDMA cases (rtw_coex_tdma with the timer
  base, rtw_coex_set_tdma with the power save state it implies, the slot
  toggle's table B), the RF parameters (rtw_coex_set_rf_para: the Wi-Fi
  and BT TX power, the BT LNA constraint) and the TX limits.
}
unit RealtekWirelessAc.CoexistenceTdma;

{$mode objfpc}

interface

uses
  RealtekWirelessAc.Device;

const
  { rf_para_tx_8821c / rf_para_rx_8821c's count (wl_rf_para_num). }
  CoexRfParameterCount = 6;
  { COEX_WL_SLOT_TOGLLE. }
  CoexSlotToggleTable = $5A5A5AAA;

{ rtw_coex_table: a shared antenna case below 100, else 100 and up. }
procedure SetTable(Device: PAcDevice; Force: Boolean; Kind: Byte);
{ rtw_btc_wltoggle_table_a / _b. }
procedure SetToggleTableA(Device: PAcDevice; Kind: Byte);
procedure SetToggleTableB(Device: PAcDevice; Interval: Byte; Table: LongWord);
{ rtw_coex_tdma: Kind is the case, with TDMA_4SLOT for the 4-slot timer. }
procedure SetTdma(Device: PAcDevice; Force: Boolean; Kind: LongWord);
{ rtw_coex_tdma_timer_base. }
procedure SetTdmaTimerBase(Device: PAcDevice; Kind: Byte);
{ rtw_coex_set_rf_para with rf_para_rx_8821c[Level] (Transmit:
  rf_para_tx_8821c). }
procedure SetRfParameters(Device: PAcDevice; Transmit: Boolean; Level: Byte);
procedure SetNormalRfParameters(Device: PAcDevice);
{ rtw_coex_limited_wl. }
procedure LimitTransmit(Device: PAcDevice);

implementation

uses
  RealtekWirelessAc.Registers,
  RealtekWirelessAc.Commands,
  RealtekWirelessAc.CoexistenceHardware,
  RealtekWirelessAc.CoexistenceBluetooth,
  RealtekWirelessAc.PowerSave;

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

type
  TCoexRfParameter = record
    WifiPowerDecrease, BluetoothPowerDecrease: Byte;
    WifiLowGain: Boolean;
    BluetoothLna: Byte;
  end;

const
  { rf_para_tx_8821c and rf_para_rx_8821c. }
  TransmitRfParameters: array[0..CoexRfParameterCount - 1] of TCoexRfParameter = (
    (WifiPowerDecrease: 0; BluetoothPowerDecrease: 0; WifiLowGain: False; BluetoothLna: 7),
    (WifiPowerDecrease: 0; BluetoothPowerDecrease: 20; WifiLowGain: False; BluetoothLna: 7),
    (WifiPowerDecrease: 8; BluetoothPowerDecrease: 17; WifiLowGain: True; BluetoothLna: 4),
    (WifiPowerDecrease: 7; BluetoothPowerDecrease: 18; WifiLowGain: True; BluetoothLna: 4),
    (WifiPowerDecrease: 6; BluetoothPowerDecrease: 19; WifiLowGain: True; BluetoothLna: 4),
    (WifiPowerDecrease: 5; BluetoothPowerDecrease: 20; WifiLowGain: True; BluetoothLna: 4));
  ReceiveRfParameters: array[0..CoexRfParameterCount - 1] of TCoexRfParameter = (
    (WifiPowerDecrease: 0; BluetoothPowerDecrease: 0; WifiLowGain: False; BluetoothLna: 7),
    (WifiPowerDecrease: 0; BluetoothPowerDecrease: 20; WifiLowGain: False; BluetoothLna: 7),
    (WifiPowerDecrease: 3; BluetoothPowerDecrease: 24; WifiLowGain: True; BluetoothLna: 5),
    (WifiPowerDecrease: 2; BluetoothPowerDecrease: 26; WifiLowGain: True; BluetoothLna: 5),
    (WifiPowerDecrease: 1; BluetoothPowerDecrease: 27; WifiLowGain: True; BluetoothLna: 5),
    (WifiPowerDecrease: 0; BluetoothPowerDecrease: 28; WifiLowGain: True; BluetoothLna: 5));
  DefaultBreakTable = $F0FFFFFF;
  DefaultToggleWifiTable = $5A5A5A5A;

function WifiTableOf(Device: PAcDevice; Kind: Byte; out Table: TCoexTable): Boolean;
begin
  Result := False;
  if Device^.Efuse.SharedAntenna then
  begin
    if Kind <= High(SharedTables) then
    begin
      Table := SharedTables[Kind];
      Result := True;
    end;
  end
  else if Kind <= High(SeparateTables) then
  begin
    Table := SeparateTables[Kind];
    Result := True;
  end;
end;

{ rtw_coex_set_table. }
procedure WriteTable(Device: PAcDevice; Force: Boolean; constref Table: TCoexTable);
begin
  if not Force and (Device^.CoexReason <> CoexRsnLps) and (Read32(Device, RegBtCoexTable0) = Table.Bluetooth) and
    (Read32(Device, RegBtCoexTable1) = Table.Wifi) then
    Exit;
  Write32(Device, RegBtCoexTable0, Table.Bluetooth);
  Write32(Device, RegBtCoexTable1, Table.Wifi);
  Write32(Device, RegBtCoexBrkTable, DefaultBreakTable);
end;

procedure SetToggleTableA(Device: PAcDevice; Kind: Byte);
var
  Table: TCoexTable;
  Wifi: LongWord;
begin
  { table_case as rtw_btc_wltoggle_table_a gets it (a non-shared case
    already less 100 from rtw_coex_table, not from the actions). }
  Wifi := DefaultToggleWifiTable;
  if WifiTableOf(Device, Kind, Table) then
    Wifi := Table.Wifi;
  SendBluetoothWifiControl(Device, CoexH2c69ToggleTableA, [1, Byte(Wifi), Byte(Wifi shr 8), Byte(Wifi shr 16),
    Byte(Wifi shr 24)]);
end;

procedure SetToggleTableB(Device: PAcDevice; Interval: Byte; Table: LongWord);
begin
  Device^.Coex.ToggleInterval := Interval;
  Device^.Coex.ToggleParameters[0] := CoexH2c69ToggleTableB;
  Device^.Coex.ToggleParameters[1] := Interval;
  Device^.Coex.ToggleParameters[2] := Byte(Table);
  Device^.Coex.ToggleParameters[3] := Byte(Table shr 8);
  Device^.Coex.ToggleParameters[4] := Byte(Table shr 16);
  Device^.Coex.ToggleParameters[5] := Byte(Table shr 24);
  SendBluetoothWifiControl(Device, CoexH2c69ToggleTableB, [Interval, Byte(Table), Byte(Table shr 8),
    Byte(Table shr 16), Byte(Table shr 24)]);
end;

procedure SetTable(Device: PAcDevice; Force: Boolean; Kind: Byte);
var
  Table: TCoexTable;
begin
  Device^.CoexTable := Kind;
  if not Device^.Efuse.SharedAntenna then
    Kind := Byte(Kind - 100);
  if WifiTableOf(Device, Kind, Table) then
    WriteTable(Device, Force, Table);
  if Device^.Coex.SlotToggleChange then
    SetToggleTableA(Device, Kind);
end;

procedure SetTdmaTimerBase(Device: PAcDevice; Kind: Byte);
var
  Interval: Word;
  Times, Parameter: Byte;
begin
  if Device^.CoexTimerBase = Kind then
    Exit;
  Device^.CoexTimerBase := Kind;
  Interval := Device^.Coex.BeaconInterval;
  if (Kind = TdmaTimerType4slot) and (Interval < 120) then
    Parameter := Para1H2c69Tdma4slot
  else if (Interval < 80) and (Interval > 0) then
  begin
    Times := 100 div Interval;
    if 100 mod Interval <> 0 then
      Inc(Times);
    Parameter := Times and Para1H2c69TbttTimes;
  end
  else if Interval >= 180 then
  begin
    Times := Interval div 100;
    if Interval mod 100 <= 80 then
      Dec(Times);
    Parameter := (Times and Para1H2c69TbttTimes) or Para1H2c69TbttDiv100;
  end
  else
    Parameter := Para1H2c69Tdma2slot;
  SendBluetoothWifiControl(Device, CoexH2c69TdmaSlot, [Parameter, 0, 0, 0, 0]);
  { No 5 ms slot extension in 4-slot mode. }
  if Device^.CoexTimerBase = 3 then
    CckLockAction(Device);
end;

{ rtw_coex_power_save_state. }
procedure SetPowerSaveState(Device: PAcDevice; Kind: Byte);
begin
  case Kind of
    CoexPsWifiNative:
      begin
        { Back to the 32k low power setting. }
        Device^.Coex.ForceLpsControl := False;
        LeaveLeisure(Device);
      end;
    CoexPsLpsOff:
      begin
        Device^.Coex.ForceLpsControl := True;
        if Device^.PowerSave.Mode <> 0 then
          SendCoexTdmaType(Device, 0, 0, 0, 0, 0);
        LeaveLeisure(Device);
      end;
  end;
end;

{ rtw_coex_set_tdma (ap_enable is false: no AP mode here). }
procedure WriteTdma(Device: PAcDevice; constref Tdma: TCoexTdma);
var
  Index: Integer;
begin
  if (((Tdma[0] and $10) <> 0) and ((Tdma[0] and $20) = 0)) or (Device^.CoexMode = CoexWlink2gfree) then
    { pstdma_type is COEX_PSTDMA_FORCE_LPSOFF on the 8821C. }
    SetPowerSaveState(Device, CoexPsLpsOff)
  else
    SetPowerSaveState(Device, CoexPsWifiNative);
  for Index := 0 to 4 do
    Device^.Coex.PsTdmaParameters[Index] := Tdma[Index];
  SendCoexTdmaType(Device, Tdma[0], Tdma[1], Tdma[2], Tdma[3], Tdma[4]);
  if (Tdma[0] and $04) <> 0 then
  begin
    Device^.Coex.SlotToggle := True;
    Device^.Coex.SlotToggleChange := False;
  end
  else
  begin
    Device^.Coex.SlotToggleChange := Device^.Coex.SlotToggle;
    Device^.Coex.SlotToggle := False;
  end;
end;

procedure SetTdma(Device: PAcDevice; Force: Boolean; Kind: LongWord);
var
  TurnOn: Boolean;
  Case_, Index: Byte;
begin
  if (Kind and Tdma4slot) <> 0 then
    SetTdmaTimerBase(Device, TdmaTimerType4slot)
  else
    SetTdmaTimerBase(Device, TdmaTimerType2slot);
  Case_ := Byte(Kind and $FF);
  TurnOn := (Case_ <> 0) and (Case_ <> 100);
  if not Force and (TurnOn = Device^.CoexTdmaOn) and (Case_ = Device^.CoexTdma) then
    Exit;
  if (Device^.Coex.Bluetooth.A2dpExist and (Device^.Coex.Bluetooth.InquiryRemain or
    Device^.Coex.Bluetooth.MultiLink)) or not Device^.CoexBusyTraffic then
    WriteScoreBoard(Device, CoexScbdTdma, False)
  else
    WriteScoreBoard(Device, CoexScbdTdma, True);
  Device^.CoexTdmaOn := TurnOn;
  Device^.CoexTdma := Case_;
  if Device^.Efuse.SharedAntenna then
  begin
    if Case_ <= High(SharedTdma) then
      WriteTdma(Device, SharedTdma[Case_]);
  end
  else
  begin
    Index := Byte(Case_ - 100);
    if Index <= High(SeparateTdma) then
      WriteTdma(Device, SeparateTdma[Index]);
  end;
end;

{ rtw_coex_set_bt_rx_gain. }
procedure SetBluetoothReceiveGain(Device: PAcDevice; Level: Byte);
begin
  if Level = Device^.CoexBluetoothLnaLevel then
    Exit;
  Device^.CoexBluetoothLnaLevel := Level;
  { Tell BT its RX gain table changed. }
  if Level < 7 then
  begin
    SetLnaConstraintLevel(Device, Level);
    WriteScoreBoard(Device, CoexScbdRxgain, True);
  end
  else
    WriteScoreBoard(Device, CoexScbdRxgain, False);
end;

procedure SetRfParameters(Device: PAcDevice; Transmit: Boolean; Level: Byte);
var
  Parameter: TCoexRfParameter;
  Offset: Byte;
begin
  if Level >= CoexRfParameterCount then
    Level := CoexRfParameterCount - 1;
  if Transmit then
    Parameter := TransmitRfParameters[Level]
  else
    Parameter := ReceiveRfParameters[Level];
  Offset := 0;
  if Device^.Coex.Freerun and (Device^.Coex.WifiCounters[CoexCntWlScanap] <= 5) then
    Offset := 3;
  { rtw8821c_coex_cfg_wl_tx_power: only recorded, and only with
    separate antennas. }
  if not Device^.Efuse.SharedAntenna then
    Device^.Coex.WifiPowerLevel := Parameter.WifiPowerDecrease;
  { rtw_coex_set_bt_tx_power. }
  if Parameter.BluetoothPowerDecrease + Offset <> Device^.CoexBluetoothPowerLevel then
  begin
    Device^.CoexBluetoothPowerLevel := Parameter.BluetoothPowerDecrease + Offset;
    SendForceBluetoothPower(Device, Device^.CoexBluetoothPowerLevel);
  end;
  { rtw8821c_coex_cfg_wl_rx_gain does nothing. }
  SetBluetoothReceiveGain(Device, Parameter.BluetoothLna);
end;

procedure SetNormalRfParameters(Device: PAcDevice);
begin
  SetRfParameters(Device, False, 0);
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
