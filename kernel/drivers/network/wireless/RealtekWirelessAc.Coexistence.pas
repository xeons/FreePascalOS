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
  configuration, rtw_coex_run_coex (the Wi-Fi link information, then the
  action for the Wi-Fi and Bluetooth state: RealtekWirelessAc.
  CoexistenceActions and CoexistenceProfiles), the notifications for
  scans, band switches, connects, the media status, LPS and IPS, the
  delayed works rtw88 queues, and the watchdog's part. The Bluetooth
  side's reports are RealtekWirelessAc.CoexistenceBluetooth's.
}
unit RealtekWirelessAc.Coexistence;

{$mode objfpc}

interface

uses
  RealtekWirelessAc.Device;

const
  CoexSwitchBandTo24g = 1;
  CoexSwitchBandTo5g = 2;
  CoexSwitchBandTo24gNotForScan = 3;

{ rtw_coex_power_on_setting. }
procedure CoexPowerOnSetting(Device: PAcDevice);
{ rtw_coex_init_hw_config. }
procedure CoexInitHardwareConfig(Device: PAcDevice; WifiOnly: Boolean);
{ rtw_coex_power_off_setting. }
procedure CoexPowerOffSetting(Device: PAcDevice);
{ rtw_coex_run_coex. }
procedure CoexRun(Device: PAcDevice; Reason: Byte);
{ rtw_coex_update_wl_ch_info. }
procedure UpdateChannelInfo(Device: PAcDevice; Kind: Byte);
procedure CoexScanNotify(Device: PAcDevice; Kind: Byte);
procedure CoexSwitchBandNotify(Device: PAcDevice; Kind: Byte);
procedure CoexConnectNotify(Device: PAcDevice; Kind: Byte);
procedure CoexMediaStatusNotify(Device: PAcDevice; Kind: Byte);
procedure CoexLpsNotify(Device: PAcDevice; Kind: Byte);
procedure CoexIpsNotify(Device: PAcDevice; Kind: Byte);
{ rtw_coex_wl_status_change_notify (the busy traffic flag changed). }
procedure CoexStatusChangeNotify(Device: PAcDevice);
{ rtw_coex_wl_status_check. }
procedure CoexStatusCheck(Device: PAcDevice);
{ The delayed works that are due (the worker, every pass). }
procedure CoexRunWorks(Device: PAcDevice);
{ rtw_core_stop's cancel_delayed_work_sync of each. }
procedure CoexCancelWorks(Device: PAcDevice);

implementation

uses
  IntelWireless.Bytes,
  Kernel.Clock,
  RealtekWirelessAc.Registers,
  RealtekWirelessAc.Descriptors,
  RealtekWirelessAc.Commands,
  RealtekWirelessAc.BluetoothInfo,
  RealtekWirelessAc.CoexistenceHardware,
  RealtekWirelessAc.CoexistenceTdma,
  RealtekWirelessAc.CoexistenceBluetooth,
  RealtekWirelessAc.CoexistenceActions,
  RealtekWirelessAc.CoexistenceProfiles;

const
  { wl_rssi_step_8821c. }
  WifiRssiSteps: array[0..3] of Byte = (101, 45, 101, 40);
  { bt_afh_span_bw20 and bt_afh_span_bw40. }
  AfhSpan20 = $24;
  AfhSpan40 = $36;
  SecondNanoseconds = 1000000000;

function Due(Seconds: LongWord): QWord;
begin
  Result := ClockNanoseconds + QWord(Seconds) * SecondNanoseconds;
end;

{ dm_info->cck_ok_cnt + cck_err_cnt: the 8821C's false alarm statistics
  (rtw8821c_false_alarm_statistics) fill neither, so rtw88 sees 0. }
function CckCounts(Device: PAcDevice): LongWord;
begin
  if Device = nil then
    Exit(0);
  Result := 0;
end;

{ rtw_coex_wl_noisy_detect. }
procedure NoisyDetect(Device: PAcDevice);
var
  CckCount: LongWord;
begin
  CckCount := CckCounts(Device);
  with Device^.Coex do
  begin
    if Device^.CoexWifiBusy then
      Exit;
    if CckCount > 250 then
    begin
      if WifiCounters[CoexCntWlNoisy2] < 5 then
        Inc(WifiCounters[CoexCntWlNoisy2]);
      if WifiCounters[CoexCntWlNoisy2] = 5 then
      begin
        WifiCounters[CoexCntWlNoisy0] := 0;
        WifiCounters[CoexCntWlNoisy1] := 0;
      end;
    end
    else if CckCount < 100 then
    begin
      if WifiCounters[CoexCntWlNoisy0] < 5 then
        Inc(WifiCounters[CoexCntWlNoisy0]);
      if WifiCounters[CoexCntWlNoisy0] = 5 then
      begin
        WifiCounters[CoexCntWlNoisy1] := 0;
        WifiCounters[CoexCntWlNoisy2] := 0;
      end;
    end
    else
    begin
      if WifiCounters[CoexCntWlNoisy1] < 5 then
        Inc(WifiCounters[CoexCntWlNoisy1]);
      if WifiCounters[CoexCntWlNoisy1] = 5 then
      begin
        WifiCounters[CoexCntWlNoisy0] := 0;
        WifiCounters[CoexCntWlNoisy2] := 0;
      end;
    end;
    if WifiCounters[CoexCntWlNoisy2] = 5 then
      NoisyLevel := 2
    else if WifiCounters[CoexCntWlNoisy1] = 5 then
      NoisyLevel := 1
    else
      NoisyLevel := 0;
  end;
end;

{ rtw_coex_update_wl_link_info. }
procedure UpdateLinkInfo(Device: PAcDevice; Reason: Byte);
var
  Index: Integer;
begin
  Device^.CoexWifiConnected := Device^.StationAdded;
  { wl_gl_busy: on at once, off after the 12 s wl_remain work. }
  if Device^.CoexBusyTraffic <> Device^.CoexWifiBusy then
  begin
    if Device^.CoexBusyTraffic then
      Device^.CoexWifiBusy := True
    else if Device^.Coex.WifiRemainDue = 0 then
      Device^.Coex.WifiRemainDue := Due(12);
  end;
  if Device^.Traffic.TransmitThroughput > Device^.Traffic.ReceiveThroughput then
    Device^.Coex.ThroughputDirection := CoexWlTputTx
  else
    Device^.Coex.ThroughputDirection := CoexWlTputRx;
  Device^.CoexLinkScan := Device^.Scanning or (Reason = CoexRsn2gconstart) or (Reason = CoexRsn2gscanstart) or
    (Reason = CoexRsn2gswitchband);
  NoisyDetect(Device);
  for Index := 0 to 3 do
    Device^.CoexRssiState[Index] := NextCoexRssiState(Device^.CoexRssiState[Index], Device^.MinimumRssi,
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

procedure CoexRun(Device: PAcDevice; Reason: Byte);
begin
  if not Device^.Running then
    Exit;
  Device^.CoexReason := Reason;
  UpdateLinkInfo(Device, Reason);
  MonitorBluetoothEnable(Device);
  if Device^.CoexStopped or Device^.Coex.UnderIps then
    Exit;
  if Device^.CoexFreeze and (Reason = CoexRsnBtinfo) and not Device^.Coex.Bluetooth.SetupLink then
    Exit;
  Inc(Device^.Coex.WifiCounters[CoexCntWlCoexrun]);
  Device^.Coex.Freerun := False;
  if Device^.CoexUnder5g then
  begin
    Device^.CoexMode := CoexWlink5g;
    ActionWifiUnder5g(Device);
  end
  else
  begin
    Device^.CoexMode := CoexWlink2g1port;
    if Device^.CoexBluetoothDisabled then
    begin
      { rf4ce_en is false. }
      if not Device^.CoexWifiConnected then
        ActionWifiNotConnected(Device)
      else
        ActionWifiOnly(Device);
    end
    else if Device^.Coex.UnderLps and not Device^.Coex.ForceLpsControl then
      ActionWifiNativeLps(Device)
    else if Device^.Coex.Bluetooth.GameHidExist and Device^.CoexWifiConnected then
      ActionBluetoothGameHid(Device)
    else if Device^.Coex.Bluetooth.WhckTest then
      ActionBluetoothWhqlTest(Device)
    else if Device^.Coex.Bluetooth.SetupLink then
      ActionBluetoothRelink(Device)
    else if Device^.Coex.Bluetooth.InquiryPage then
      ActionBluetoothInquiry(Device)
    else if ((Device^.CoexBluetoothStatus = CoexBtstatusNconIdle) or
      (Device^.CoexBluetoothStatus = CoexBtstatusConIdle)) and Device^.CoexWifiConnected then
      ActionBluetoothIdle(Device)
    else if Device^.CoexLinkScan and not Device^.Coex.Freerun then
      ActionWifiLinkScan(Device)
    else if Device^.CoexWifiConnected then
      ActionWifiConnected(Device)
    else
      ActionWifiNotConnected(Device);
  end;
  { wl_mimo_ps_support is false; rtw8821c's coex_set_gnt_fix is empty. }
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
  FillChar(Device^.Coex, SizeOf(Device^.Coex), 0);
  for Index := 0 to CoexRssiStep - 1 do
    Device^.Coex.Bluetooth.RssiState[Index] := CoexRssiStateLow;
  Device^.Coex.ReceiveRate := DescRate55m;
  Device^.Coex.RtsReceiveRate := DescRate55m;

  Device^.CoexKtVersion := Read8(Device, $F1) shr 4;
  MonitorBluetoothEnable(Device);
  SetSlotExtend(Device, Device^.CoexSlotExtend);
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
    Device^.Coex.WifiCounters[CoexCntWlScanap] := 30;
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
        Device^.Coex.WifiCounters[CoexCntWlConnpkt] := 2;
        Device^.Coex.ConnectingDue := Due(2);
        SetAntennaPath(Device, True, CoexSetAnt2g);
        CoexRun(Device, CoexRsn2gconstart);
        Device^.CoexFreeze := True;
        Device^.Coex.DefreezeDue := Due(5);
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

procedure CoexLpsNotify(Device: PAcDevice; Kind: Byte);
begin
  if Device^.CoexStopped then
    Exit;
  if Kind = CoexLpsEnable then
  begin
    Device^.Coex.UnderLps := True;
    if Device^.Coex.ForceLpsControl then
      { For PS-TDMA. }
      WriteScoreBoard(Device, CoexScbdActive, True)
    else
    begin
      { For native power save. }
      WriteScoreBoard(Device, CoexScbdActive, False);
      WriteScoreBoard(Device, CoexScbdWlbusy, False);
      CoexRun(Device, CoexRsnLps);
    end;
  end
  else if Kind = CoexLpsDisable then
  begin
    Device^.Coex.UnderLps := False;
    WriteScoreBoard(Device, CoexScbdActive, True);
    if not Device^.Coex.ForceLpsControl and not Device^.CoexBluetoothDisabled then
      QueryBluetoothInfo(Device);
    CoexRun(Device, CoexRsnLps);
  end;
end;

procedure CoexIpsNotify(Device: PAcDevice; Kind: Byte);
begin
  if Device^.CoexStopped then
    Exit;
  if Kind = CoexIpsEnter then
  begin
    Device^.Coex.UnderIps := True;
    WriteScoreBoard(Device, CoexScbdAll, False);
    SetAntennaPath(Device, True, CoexSetAntWoff);
    ActionCoexAllOff(Device);
  end
  else if Kind = CoexIpsLeave then
  begin
    WriteScoreBoard(Device, CoexScbdActive or CoexScbdOnoff, True);
    { The hardware set-up again, Wi-Fi only excluded. }
    CoexInitHardwareConfig(Device, False);
    Device^.Coex.UnderIps := False;
  end;
end;

procedure CoexStatusChangeNotify(Device: PAcDevice);
begin
  CoexRun(Device, CoexRsnWlstatus);
end;

{ rtw_coex_monitor_bt_ctr. }
procedure MonitorBluetoothCounters(Device: PAcDevice);
var
  Value: LongWord;
begin
  Value := Read32(Device, RegBtActStatistics);
  Device^.CoexHighPriorityTransmit := Value and $FFFF;
  Device^.CoexHighPriorityReceive := Value shr 16;
  Value := Read32(Device, RegBtActStatistics1);
  Device^.CoexLowPriorityTransmit := Value and $FFFF;
  Device^.CoexLowPriorityReceive := Value shr 16;
  Write8(Device, RegBtCoexEnhIntrCtrl, BitRGrantallWlmask or BitStatisBtEn);
  Device^.Coex.Bluetooth.CounterOk := not (Device^.Coex.UnderLps or Device^.Coex.UnderIps or
    ((Device^.CoexHighPriorityReceive > 60000) and (Device^.CoexHighPriorityTransmit = 60000) and
    (Device^.CoexLowPriorityReceive > 60000) and (Device^.CoexLowPriorityTransmit = 60000)));
end;

procedure CoexStatusCheck(Device: PAcDevice);
begin
  if (Device^.Coex.UnderLps and not Device^.Coex.ForceLpsControl) or Device^.Coex.UnderIps then
    Exit;
  MonitorBluetoothCounters(Device);
end;

{ True (and the work dequeued) when Work is due. }
function Take(var Work: QWord; Now: QWord): Boolean;
begin
  Result := (Work <> 0) and (Now >= Work);
  if Result then
    Work := 0;
end;

procedure CoexRunWorks(Device: PAcDevice);
var
  Now: QWord;
begin
  if not Device^.Running then
    Exit;
  Now := ClockNanoseconds;
  with Device^.Coex do
  begin
    { rtw_coex_bt_relink_work. }
    if Take(RelinkDue, Now) then
    begin
      Bluetooth.SetupLink := False;
      CoexRun(Device, CoexRsnWlstatus);
    end;
    { rtw_coex_bt_reenable_work. }
    if Take(ReenableDue, Now) then
      Bluetooth.Reenable := False;
    { rtw_coex_defreeze_work. }
    if Take(DefreezeDue, Now) then
    begin
      Device^.CoexFreeze := False;
      Device^.CoexHighPriorityTask1 := False;
      CoexRun(Device, CoexRsnWlstatus);
    end;
    { rtw_coex_wl_remain_work. }
    if Take(WifiRemainDue, Now) then
    begin
      Device^.CoexWifiBusy := Device^.CoexBusyTraffic;
      CoexRun(Device, CoexRsnWlstatus);
    end;
    { rtw_coex_bt_remain_work. }
    if Take(BluetoothRemainDue, Now) then
    begin
      Bluetooth.InquiryRemain := Bluetooth.InquiryPage;
      CoexRun(Device, CoexRsnBtstatus);
    end;
    { rtw_coex_wl_connecting_work. }
    if Take(ConnectingDue, Now) then
    begin
      Device^.CoexWifiConnecting := False;
      CoexRun(Device, CoexRsnWlstatus);
    end;
    { rtw_coex_bt_multi_link_remain_work. }
    if Take(MultiLinkRemainDue, Now) then
      Bluetooth.MultiLinkRemain := False;
    { rtw_coex_wl_ccklock_work. }
    if Take(CckLockDue, Now) then
      CckLock := False;
  end;
end;

procedure CoexCancelWorks(Device: PAcDevice);
begin
  with Device^.Coex do
  begin
    RelinkDue := 0;
    ReenableDue := 0;
    DefreezeDue := 0;
    WifiRemainDue := 0;
    BluetoothRemainDue := 0;
    ConnectingDue := 0;
    MultiLinkRemainDue := 0;
    CckLockDue := 0;
  end;
end;

end.
