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
{ rtw_coex_read_scbd. }
function ReadScoreBoard(Device: PAcDevice): Word;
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
{ rtw_coex_set_wl_pri_mask. }
procedure SetPriorityMask(Device: PAcDevice; Bit, Value: Byte);

implementation

uses
  Kernel.Clock,
  RealtekWirelessAc.Registers,
  RealtekWirelessAc.Firmware,
  RealtekWirelessAc.Commands;

const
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

{ rtw_coex_monitor_bt_enable (scbd_support). }
procedure MonitorBluetoothEnable(Device: PAcDevice);
var
  Disabled: Boolean;
begin
  Disabled := (ReadScoreBoard(Device) and CoexScbdOnoff) = 0;
  if Device^.CoexBluetoothDisabled <> Disabled then
  begin
    Device^.CoexBluetoothDisabled := Disabled;
    Device^.Coex.Bluetooth.BleScanType := 0;
    Device^.CoexBluetoothLnaLevel := 0;
    if not Disabled then
    begin
      Device^.Coex.Bluetooth.Reenable := True;
      Device^.Coex.ReenableDue := ClockNanoseconds + 15 * QWord(1000000000);
    end
    else
    begin
      Device^.Coex.Bluetooth.MailboxReply := False;
      Device^.Coex.Bluetooth.Reenable := False;
    end;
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

{ rtw_coex_set_wl_pri_mask. }
procedure SetPriorityMask(Device: PAcDevice; Bit, Value: Byte);
begin
  WriteMask8(Device, RegBtCoexTableH + Bit div 8, 1 shl (Bit mod 8), Value);
end;


end.
