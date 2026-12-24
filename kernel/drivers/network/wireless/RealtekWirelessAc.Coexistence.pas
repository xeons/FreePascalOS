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
  Wi-Fi and Bluetooth sharing the RTL8821C's antenna (rtw88's coex.c with
  the 8821C's hooks from rtw8821c.c): the power on setting, the hardware
  configuration (PTA, the priority masks, the antenna path, the
  coexistence table and TDMA), the score board shared with the
  Bluetooth side, and the notifications for scans, band switches,
  connects and the media status, which run rtw_coex_run_coex.

  The Bluetooth side's status comes from its BT info reports, which this
  driver does not parse; it stays COEX_BTSTATUS_NCON_IDLE, as rtw88 has it
  until the first report, so only the actions for that state (5 GHz, BT
  off, not connected, link or scan, BT idle) are taken.
}
unit RealtekWirelessAc.Coexistence;

{$mode objfpc}

interface

uses
  RealtekWirelessAc.Device;

const
  CoexScanFinish = 0;
  CoexScanStart = 1;
  CoexScanStart2g = 2;
  CoexScanStart5g = 3;

  CoexAssociateFinish = 0;
  CoexAssociateStart = 1;
  CoexAssociate5gFinish = 2;
  CoexAssociate5gStart = 3;

  CoexMediaDisconnect = 0;
  CoexMediaConnect = 1;
  CoexMediaConnect5g = 2;

  CoexSwitchBandTo24g = 1;
  CoexSwitchBandTo5g = 2;
  CoexSwitchBandTo24gNotForScan = 3;

{ rtw_coex_power_on_setting. }
procedure CoexPowerOnSetting(Device: PAcDevice);
{ rtw_coex_init_hw_config. }
procedure CoexInitHardwareConfig(Device: PAcDevice; WifiOnly: Boolean);
{ rtw_coex_power_off_setting. }
procedure CoexPowerOffSetting(Device: PAcDevice);
procedure CoexScanNotify(Device: PAcDevice; Kind: Byte);
procedure CoexSwitchBandNotify(Device: PAcDevice; Kind: Byte);
procedure CoexConnectNotify(Device: PAcDevice; Kind: Byte);
procedure CoexMediaStatusNotify(Device: PAcDevice; Kind: Byte);
{ The watchdog's part (every 2 s): the busy traffic flag
  (rtw_coex_wl_status_change_notify when it changes),
  rtw_coex_wl_status_check, and the delayed works rtw88 queues
  (wl_connecting 2 s, defreeze 5 s, wl_remain 12 s). }
procedure CoexWatchdog(Device: PAcDevice; Busy: Boolean);

implementation

uses
  Kernel.Clock,
  RealtekWirelessAc.Registers,
  RealtekWirelessAc.Commands,
  RealtekWirelessAc.CoexistenceHardware;

const
  { wl_rssi_step_8821c and rssi_tolerance. }
  WifiRssiSteps: array[0..3] of Byte = (101, 45, 101, 40);
  RssiTolerance = 2;
  { bt_afh_span_bw20 and bt_afh_span_bw40. }
  AfhSpan20 = $24;
  AfhSpan40 = $36;
  WatchdogSeconds = 1000000000;

var
  { The delayed works, as clock times (0: not queued). One adapter. }
  ConnectingDue, DefreezeDue, RemainDue: QWord;

{ rtw_coex_next_rssi_state. }
function NextRssiState(Previous, Rssi, Threshold: Byte): Byte;
begin
  if (Previous = CoexRssiStateLow) or (Previous = CoexRssiStateStayLow) then
  begin
    if Rssi >= Threshold + RssiTolerance then
      Result := CoexRssiStateHigh
    else
      Result := CoexRssiStateStayLow;
  end
  else if Rssi < Threshold then
    Result := CoexRssiStateLow
  else
    Result := CoexRssiStateStayHigh;
end;

{ rtw_coex_update_wl_link_info (the noisy detection is for CCK lock
  workarounds the 8821C's actions here do not use). }
procedure UpdateLinkInfo(Device: PAcDevice; Reason: Byte);
var
  Index: Integer;
begin
  Device^.CoexWifiConnected := Device^.Associated;
  { wl_gl_busy: on at once, off after the 12 s wl_remain work. }
  if Device^.CoexBusyTraffic <> Device^.CoexWifiBusy then
  begin
    if Device^.CoexBusyTraffic then
      Device^.CoexWifiBusy := True
    else if RemainDue = 0 then
      RemainDue := ClockNanoseconds + 12 * QWord(WatchdogSeconds);
  end;
  Device^.CoexLinkScan := Device^.Scanning or (Reason = CoexRsn2gconstart) or (Reason = CoexRsn2gscanstart) or
    (Reason = CoexRsn2gswitchband);
  for Index := 0 to 3 do
    Device^.CoexRssiState[Index] := NextRssiState(Device^.CoexRssiState[Index], Device^.MinimumRssi,
      WifiRssiSteps[Index]);
  WriteScoreBoard(Device, CoexScbdScan, Device^.CoexLinkScan or Device^.CoexHighPriorityTask1 or
    Device^.CoexHighPriorityTask2 or Device^.CoexWifiBusy);
  case Reason of
    CoexRsn5gscanstart, CoexRsn5gswitchband, CoexRsn5gconstart:
      Device^.CoexUnder5g := True;
    CoexRsn2gscanstart, CoexRsn2gswitchband, CoexRsn2gconstart:
      Device^.CoexUnder5g := False;
  else
    Device^.CoexUnder5g := Device^.Band = 1;
  end;
end;

procedure TableAndTdma(Device: PAcDevice; SharedTable, SharedTdmaCase, SeparateTable, SeparateTdmaCase: Byte);
begin
  if Device^.Efuse.SharedAntenna then
  begin
    SetTable(Device, False, SharedTable);
    SetTdma(Device, False, SharedTdmaCase);
  end
  else
  begin
    SetTable(Device, False, SeparateTable);
    SetTdma(Device, False, SeparateTdmaCase);
  end;
end;

{ rtw_coex_action_bt_idle with ant_switch_with_bt unset. }
procedure ActionBluetoothIdle(Device: PAcDevice);
var
  Busy: Boolean;
  Tdma: Byte;
begin
  SetNormalRfParameters(Device);
  SetAntennaPath(Device, False, CoexSetAnt2g);
  Busy := Device^.CoexWifiBusy;
  if Device^.Efuse.SharedAntenna then
  begin
    if not Busy then
    begin
      SetTable(Device, False, 10);
      SetTdma(Device, False, 3);
    end
    else if Device^.CoexBluetoothStatus = CoexBtstatusNconIdle then
    begin
      if Device^.CoexLowPriorityReceive + Device^.CoexLowPriorityTransmit > 250 then
        Tdma := 17
      else
        Tdma := 7;
      SetTable(Device, False, 11);
      SetTdma(Device, False, Tdma);
    end
    else
    begin
      SetTable(Device, False, 12);
      SetTdma(Device, False, 7);
    end;
  end
  else
  begin
    SetTable(Device, False, 112);
    if Busy then
      SetTdma(Device, False, 103)
    else
      SetTdma(Device, False, 104);
  end;
end;

{ rtw_coex_run_coex, as far as the Bluetooth status stays NCON_IDLE. }
procedure CoexRun(Device: PAcDevice; Reason: Byte);
begin
  if not Device^.Running then
    Exit;
  Device^.CoexReason := Reason;
  UpdateLinkInfo(Device, Reason);
  MonitorBluetoothEnable(Device);
  if Device^.CoexStopped then
    Exit;
  if Device^.CoexFreeze and (Reason = CoexRsnBtinfo) then
    Exit;
  if Device^.CoexUnder5g then
  begin
    { rtw_coex_action_wl_under5g. }
    Device^.CoexMode := CoexWlink5g;
    SetAntennaPath(Device, True, CoexSetAnt5g);
    SetNormalRfParameters(Device);
    WriteScoreBoard(Device, CoexScbdFix2m, False);
    TableAndTdma(Device, 0, 0, 100, 100);
  end
  else
  begin
    Device^.CoexMode := CoexWlink2g1port;
    if not Device^.CoexBluetoothDisabled and Device^.CoexWifiConnected then
      ActionBluetoothIdle(Device)
    else
    begin
      { rtw_coex_action_wl_only, _wl_not_connected and _wl_linkscan
        (without A2DP). }
      SetAntennaPath(Device, False, CoexSetAnt2g);
      SetNormalRfParameters(Device);
      if Device^.CoexBluetoothDisabled and Device^.CoexWifiConnected then
        TableAndTdma(Device, 2, 0, 100, 100)
      else if not Device^.CoexBluetoothDisabled and Device^.CoexLinkScan then
        TableAndTdma(Device, 9, 7, 112, 107)
      else
        TableAndTdma(Device, 1, 0, 100, 100);
    end;
  end;
  LimitTransmit(Device);
end;

{ rtw_coex_update_wl_ch_info (afh_5g_num is 1: no 5 GHz skip). }
procedure UpdateChannelInfo(Device: PAcDevice; Kind: Byte);
var
  Link, Center, Width: Byte;
begin
  Link := 0;
  Width := Device^.Bandwidth;
  Center := 0;
  if Kind <> CoexMediaDisconnect then
    Center := Device^.CenterChannel;
  if (Center = 0) or (Device^.Efuse.SharedAntenna and (Center <= 14) and (Device^.CoexMode <> CoexWlink2gfree)) then
  begin
    Center := 0;
    Width := 0;
  end
  else if Center <= 14 then
  begin
    Link := 1;
    if Width = 1 then
      Width := AfhSpan40
    else
      Width := AfhSpan20;
  end;
  Device^.CoexChannelInfo[0] := Link;
  Device^.CoexChannelInfo[1] := Center;
  Device^.CoexChannelInfo[2] := Width;
  SendWlanChannelInfo(Device, Link, Center, Width);
end;

procedure CoexPowerOnSetting(Device: PAcDevice);
begin
  Device^.CoexStopped := True;
  Device^.CoexWifiRadioOff := False;
  Set8(Device, RegSysFuncEn, BitFenBbGlbRst or BitFenBbRstb);
  MonitorBluetoothEnable(Device);
  SetRfeType(Device);
  SetAntennaPath(Device, True, CoexSetAntPoweron);
  SetTable(Device, True, 1);
  Write8(Device, $FF1A, 0);
  SetGrantDebug(Device);
end;

procedure CoexInitHardwareConfig(Device: PAcDevice; WifiOnly: Boolean);
var
  Index: Integer;
begin
  { rtw_coex_init_coex_var: the dm and stat state cleared. }
  Device^.CoexSwitchStatus := 0;
  Device^.CoexAntennaPhase := 0;
  Device^.CoexTable := 0;
  Device^.CoexTdma := 0;
  Device^.CoexTdmaOn := False;
  Device^.CoexTimerBase := 0;
  Device^.CoexReason := 0;
  Device^.CoexScoreBoard := 0;
  Device^.CoexWifiPowerLevel := 0;
  Device^.CoexBluetoothPowerLevel := 0;
  Device^.CoexBluetoothLnaLevel := 0;
  Device^.CoexBluetoothDisabled := False;
  Device^.CoexBluetoothDisableCount := 0;
  Device^.CoexBluetoothStatus := CoexBtstatusNconIdle;
  Device^.CoexBluetoothIqkState := 0;
  Device^.CoexSlotExtend := False;
  Device^.CoexWifiConnected := False;
  Device^.CoexWifiConnecting := False;
  Device^.CoexLinkScan := False;
  Device^.CoexHighPriorityTask1 := False;
  Device^.CoexHighPriorityTask2 := False;
  Device^.CoexWifiBusy := False;
  Device^.CoexTransmitLimit := False;
  Device^.CoexAmpduLimit := False;
  for Index := 0 to 3 do
    Device^.CoexRssiState[Index] := CoexRssiStateLow;
  Device^.CoexMode := CoexWlinkMax;
  ConnectingDue := 0;
  DefreezeDue := 0;
  RemainDue := 0;
  Device^.CoexBusyTraffic := False;

  Device^.CoexKtVersion := Read8(Device, $F1) shr 4;
  MonitorBluetoothEnable(Device);
  { rtw_coex_wl_slot_extend(false). }
  SendBluetoothWifiControl(Device, CoexH2c69WlLeakap, [Para1H2c69Dis5ms, 0, 0, 0, 0]);
  Set8(Device, RegBcnCtrl, BitEnBcnFunction);
  SetRfeType(Device);
  SetInitial(Device);
  SetPriorityMask(Device, CoexWlpriTxRsp, 1);
  SetPriorityMask(Device, CoexWlpriTxBeacon, 1);
  SetPriorityMask(Device, CoexWlpriTxBeaconq, 1);
  if Device^.CoexWifiRadioOff then
  begin
    SetAntennaPath(Device, True, CoexSetAntWoff);
    WriteScoreBoard(Device, CoexScbdAll, False);
    Device^.CoexStopped := True;
  end
  else if WifiOnly then
  begin
    SetAntennaPath(Device, True, CoexSetAntWonly);
    WriteScoreBoard(Device, CoexScbdActive or CoexScbdOnoff, True);
    Device^.CoexStopped := True;
  end
  else
  begin
    SetAntennaPath(Device, True, CoexSetAntInit);
    WriteScoreBoard(Device, CoexScbdActive or CoexScbdOnoff, True);
    Device^.CoexStopped := False;
    Device^.CoexFreeze := True;
  end;
  SetTable(Device, True, 1);
  SetTdma(Device, True, 0);
  if not Device^.CoexBluetoothDisabled then
    QueryBluetoothInfo(Device);
end;

procedure CoexPowerOffSetting(Device: PAcDevice);
begin
  Write16(Device, RegWifiBtInfo, BitBtIntEn);
end;

procedure CoexScanNotify(Device: PAcDevice; Kind: Byte);
begin
  if Device^.CoexStopped then
    Exit;
  Device^.CoexFreeze := False;
  WriteScoreBoard(Device, CoexScbdActive or CoexScbdOnoff, True);
  if Kind = CoexScanStart5g then
  begin
    SetAntennaPath(Device, True, CoexSetAnt5g);
    CoexRun(Device, CoexRsn5gscanstart);
  end
  else if (Kind = CoexScanStart2g) or (Kind = CoexScanStart) then
  begin
    Device^.CoexHighPriorityTask2 := True;
    SetAntennaPath(Device, True, CoexSetAnt2g);
    CoexRun(Device, CoexRsn2gscanstart);
  end
  else
  begin
    Device^.CoexHighPriorityTask2 := False;
    CoexRun(Device, CoexRsnScanfinish);
  end;
end;

procedure CoexSwitchBandNotify(Device: PAcDevice; Kind: Byte);
begin
  if Device^.CoexStopped then
    Exit;
  if Kind = CoexSwitchBandTo5g then
    CoexRun(Device, CoexRsn5gswitchband)
  else if Kind = CoexSwitchBandTo24gNotForScan then
    CoexRun(Device, CoexRsn2gswitchband)
  else
    CoexScanNotify(Device, CoexScanStart2g);
end;

procedure CoexConnectNotify(Device: PAcDevice; Kind: Byte);
begin
  if Device^.CoexStopped then
    Exit;
  WriteScoreBoard(Device, CoexScbdActive or CoexScbdOnoff, True);
  case Kind of
    CoexAssociate5gStart:
      begin
        SetAntennaPath(Device, True, CoexSetAnt5g);
        CoexRun(Device, CoexRsn5gconstart);
      end;
    CoexAssociate5gFinish:
      begin
        SetAntennaPath(Device, True, CoexSetAnt5g);
        CoexRun(Device, CoexRsn5gconfinish);
      end;
    CoexAssociateStart:
      begin
        Device^.CoexHighPriorityTask1 := True;
        Device^.CoexWifiConnecting := True;
        ConnectingDue := ClockNanoseconds + 2 * QWord(WatchdogSeconds);
        SetAntennaPath(Device, True, CoexSetAnt2g);
        CoexRun(Device, CoexRsn2gconstart);
        Device^.CoexFreeze := True;
        DefreezeDue := ClockNanoseconds + 5 * QWord(WatchdogSeconds);
      end;
  else
    Device^.CoexHighPriorityTask1 := False;
    Device^.CoexFreeze := False;
    Device^.CoexWifiConnecting := False;
    CoexRun(Device, CoexRsn2gconfinish);
  end;
end;

procedure CoexMediaStatusNotify(Device: PAcDevice; Kind: Byte);
begin
  if Device^.CoexStopped then
    Exit;
  if Kind = CoexMediaConnect5g then
  begin
    WriteScoreBoard(Device, CoexScbdActive, True);
    SetAntennaPath(Device, True, CoexSetAnt5g);
    CoexRun(Device, CoexRsn5gmedia);
  end
  else if Kind = CoexMediaConnect then
  begin
    Device^.CoexWifiConnecting := False;
    WriteScoreBoard(Device, CoexScbdActive, True);
    SetAntennaPath(Device, True, CoexSetAnt2g);
    SetPriorityMask(Device, CoexWlpriRxCck, 1);
    CoexRun(Device, CoexRsn2gmedia);
  end
  else
  begin
    SetPriorityMask(Device, CoexWlpriRxCck, 0);
    CoexRun(Device, CoexRsnMediadiscon);
  end;
  UpdateChannelInfo(Device, Kind);
end;

procedure CoexWatchdog(Device: PAcDevice; Busy: Boolean);
var
  Now: QWord;
  Value: LongWord;
  Changed: Boolean;
begin
  Now := ClockNanoseconds;
  Changed := Busy <> Device^.CoexBusyTraffic;
  Device^.CoexBusyTraffic := Busy;
  if Changed then
    CoexRun(Device, CoexRsnWlstatus);
  if (ConnectingDue <> 0) and (Now >= ConnectingDue) then
  begin
    ConnectingDue := 0;
    Device^.CoexWifiConnecting := False;
    CoexRun(Device, CoexRsnWlstatus);
  end;
  if (DefreezeDue <> 0) and (Now >= DefreezeDue) then
  begin
    DefreezeDue := 0;
    Device^.CoexFreeze := False;
    Device^.CoexHighPriorityTask1 := False;
    CoexRun(Device, CoexRsnWlstatus);
  end;
  if (RemainDue <> 0) and (Now >= RemainDue) then
  begin
    RemainDue := 0;
    Device^.CoexWifiBusy := Device^.CoexBusyTraffic;
    CoexRun(Device, CoexRsnWlstatus);
  end;
  { rtw_coex_wl_status_check: rtw_coex_monitor_bt_ctr. }
  Value := Read32(Device, RegBtActStatistics);
  Device^.CoexHighPriorityTransmit := Value and $FFFF;
  Device^.CoexHighPriorityReceive := Value shr 16;
  Value := Read32(Device, RegBtActStatistics1);
  Device^.CoexLowPriorityTransmit := Value and $FFFF;
  Device^.CoexLowPriorityReceive := Value shr 16;
  Write8(Device, RegBtCoexEnhIntrCtrl, BitRGrantallWlmask or BitStatisBtEn);
end;

end.
