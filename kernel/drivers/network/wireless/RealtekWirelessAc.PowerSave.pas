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
  Power save (rtw88's ps.c, with pci.c's deep_ps and link_ps):

    - LPS, the leisure power save of an associated station: the
      firmware told to sleep between beacons (SET_PWR_MODE: RF off,
      rlbm 1, smart_ps 2, awake interval 1) and woken again (all on,
      waiting for its C2H_WLAN_RFON for 100 ms, then REG_TCR's
      PWRMGT_HWDATA_EN cleared if it did not come); ASPM L1 allowed
      while asleep (rtw_hci_link_ps);
    - deep LPS (LCLK, the only deep mode the 8821C has): the RPWM toggle
      the firmware acks in CPWM (rtw_power_mode_change), entered once
      the TX rings are empty, left before the next frame is kicked;
    - IPS, the inactive power save: the chip powered off while there is
      no connection and no scan (rtw_enter_ips / rtw_leave_ips, the
      core stopped and started again through the driver's routines).

  The worker calls these with the wireless lock held (rtwdev->mutex);
  LeaveDeepForTransmit is the TX path's, under RingLock.
}
unit RealtekWirelessAc.PowerSave;

{$mode objfpc}

interface

uses
  RealtekWirelessAc.Device;

{ rtw_update_lps_deep_mode (rtw_core_start). }
procedure UpdateDeepMode(Device: PAcDevice);
{ rtw_enter_lps (port 0). }
procedure EnterLeisure(Device: PAcDevice);
{ rtw_leave_lps. }
procedure LeaveLeisure(Device: PAcDevice);
{ rtw_leave_lps_deep. }
procedure LeaveDeep(Device: PAcDevice);
{ rtw_pci_deep_ps_leave from rtw_pci_tx_kick_off_queue: RingLock held. }
procedure LeaveDeepForTransmit(Device: PAcDevice);
{ rtw_recalc_lps: one station interface, associated, with power save
  allowed (ieee80211_powersave_allowed: wanted, port authorized). }
procedure RecalculateLeisure(Device: PAcDevice);
{ rtw_enter_ips / rtw_leave_ips. Leave: False if the chip did not come
  back. }
procedure EnterInactive(Device: PAcDevice);
function LeaveInactive(Device: PAcDevice): Boolean;
{ rtw_enter_ips for the firmware recovery (rtw88.noips aside). }
procedure ForceInactive(Device: PAcDevice);
{ C2H_WLAN_RFON (from the receive deferred call). }
procedure NoteRfOn(Device: PAcDevice);

implementation

uses
  Runtime.Atomic,
  Kernel.Clock,
  Kernel.PriorityLevel,
  Kernel.SpinLock,
  Debug.Output,
  RealtekWirelessAc.Registers,
  RealtekWirelessAc.FirmwareFile,
  RealtekWirelessAc.CommandLayouts,
  RealtekWirelessAc.Commands,
  RealtekWirelessAc.PciLink,
  RealtekWirelessAc.Coexistence,
  RealtekWirelessAc.Station,
  RealtekWirelessAc.Channel;

const
  { ps.h: LEAVE_LPS_TRY_CNT and LEAVE_LPS_TIMEOUT. }
  LeaveTries = 5;
  LeaveTimeoutMilliseconds = 100;
  { rtw_power_mode_change's poll: 100 us steps up to 15 ms. }
  AckPollMicroseconds = 100;
  AckTimeoutMicroseconds = 15000;

procedure UpdateDeepMode(Device: PAcDevice);
begin
  { lps_deep_mode_supported = BIT(LPS_DEEP_MODE_LCLK) on the 8821C. }
  if Device^.FirmwareFeatures = 0 then
    Device^.PowerSave.DeepMode := LpsDeepModeNone
  else if (Device^.FirmwareFeatures and FeatureLclk) <> 0 then
    Device^.PowerSave.DeepMode := LpsDeepModeLclk
  else
    Device^.PowerSave.DeepMode := LpsDeepModeNone;
end;

procedure SendPowerMode(Device: PAcDevice);
var
  Command: TH2cCommand;
begin
  with Device^.PowerSave do
    BuildSetPowerMode(Command, Mode, Rlbm, SmartPs, AwakeInterval, PortId, State);
  SendCommand(Device, Command);
end;

{ rtw_power_mode_change: RingLock held. }
procedure ChangePowerMode(Device: PAcDevice; Enter: Boolean);
var
  Request, Confirm: Byte;
  Waited: LongWord;
begin
  Request := Read8(Device, PcieRpwmAddress);
  Confirm := Read8(Device, PcieCpwmAddress);
  { Toggle to request the mode, the other bits 0. }
  Request := Request xor (Request or BitRpwmToggle);
  if Enter then
    Request := Request or PowerModeLclk;
  Request := Request or PowerModeAck;
  if (Device^.FirmwareFeatures and FeatureTransmitWake) <> 0 then
    Request := Request or PowerTxWake;
  Write8(Device, PcieRpwmAddress, Request);
  Waited := 0;
  while ((Read8(Device, PcieCpwmAddress) xor Confirm) and BitRpwmToggle) = 0 do
  begin
    if Waited >= AckTimeoutMicroseconds then
    begin
      { WARN in rtw88: the firmware did not ack the request. }
      Inc(Device^.PowerSave.AckFailures);
      Exit;
    end;
    WaitMicroseconds(AckPollMicroseconds);
    Inc(Waited, AckPollMicroseconds);
  end;
end;

procedure LeaveDeepForTransmit(Device: PAcDevice);
begin
  if Device^.PowerSave.Deep then
  begin
    Device^.PowerSave.Deep := False;
    ChangePowerMode(Device, False);
  end;
end;

{ rtw_pci_deep_ps. }
procedure DeepPowerSave(Device: PAcDevice; Enter: Boolean);
var
  Previous: TPriorityLevel;
  Queue: Integer;
  Empty: Boolean;
begin
  Previous := AcquireSpinLock(Device^.RingLock);
  if Enter and not Device^.PowerSave.Deep then
  begin
    { rtw_pci_deep_ps_enter: no TX DMA in deep PS (the beacon queue is
      the reserved page, the H2C queue the firmware's). }
    Empty := True;
    if (Device^.FirmwareFeatures and FeatureTransmitWake) = 0 then
      for Queue := 0 to TransmitQueueCount - 1 do
        if (Queue <> RtwTxQueueBcn) and (Queue <> RtwTxQueueH2c) and
          (Device^.Rings[Queue].ReadPointer <> Device^.Rings[Queue].WritePointer) then
          Empty := False;
    if Empty then
    begin
      Device^.PowerSave.Deep := True;
      Inc(Device^.PowerSave.DeepCount);
      ChangePowerMode(Device, True);
    end;
  end
  else if not Enter and Device^.PowerSave.Deep then
    LeaveDeepForTransmit(Device);
  ReleaseSpinLock(Device^.RingLock, Previous);
end;

{ rtw_fw_leave_lps_check. }
procedure CheckLeave(Device: PAcDevice; RfOnBefore: Int64);
var
  Waited: Integer;
  Left: Boolean;
begin
  Left := False;
  if (Device^.FirmwareFeatures and FeatureLpsC2h) <> 0 then
  begin
    { __rtw_fw_leave_lps_check_c2h: C2H_WLAN_RFON within 100 ms. }
    Waited := 0;
    repeat
      if Device^.PowerSave.RfOnCount <> RfOnBefore then
      begin
        Left := True;
        Break;
      end;
      WaitMilliseconds(1);
      Inc(Waited);
    until Waited > LeaveTimeoutMilliseconds;
  end
  else
    for Waited := 1 to LeaveTries do
    begin
      if (Read32(Device, RegTcr) and BitPwrmgtHwdataEn) = 0 then
      begin
        Left := True;
        Break;
      end;
      WaitMilliseconds(20);
    end;
  if not Left then
  begin
    Clear32(Device, RegTcr, BitPwrmgtHwdataEn);
    Inc(Device^.PowerSave.LeaveFailures);
    SayLine(Device, 'firmware failed to leave lps state');
  end;
end;

{ rtw_enter_lps_core. }
procedure EnterLeisureCore(Device: PAcDevice);
begin
  with Device^.PowerSave do
  begin
    State := RtwRfOff;
    AwakeInterval := 1;
    Rlbm := 1;
    SmartPs := 2;
  end;
  CoexLpsNotify(Device, CoexLpsEnable);
  SendPowerMode(Device);
  LinkPowerSave(Device, True);
  Device^.PowerSave.Leisure := True;
  Inc(Device^.PowerSave.EnterCount);
  if Device^.PowerSave.EnterCount = 1 then
  begin
    Say(Device, 'entered LPS (rlbm 1, smart_ps 2, deep mode ');
    if Device^.PowerSave.DeepMode = LpsDeepModeLclk then
      DebugWrite('LCLK)')
    else
      DebugWrite('none)');
    SayEnd;
  end;
end;

{ rtw_leave_lps_core. }
procedure LeaveLeisureCore(Device: PAcDevice);
var
  RfOnBefore: Int64;
begin
  with Device^.PowerSave do
  begin
    State := RtwAllOn;
    AwakeInterval := 1;
    Rlbm := 0;
    SmartPs := 0;
  end;
  LinkPowerSave(Device, False);
  { rtw_fw_leave_lps_check_prepare. }
  RfOnBefore := Device^.PowerSave.RfOnCount;
  SendPowerMode(Device);
  CheckLeave(Device, RfOnBefore);
  Device^.PowerSave.Leisure := False;
  Inc(Device^.PowerSave.LeaveCount);
  CoexLpsNotify(Device, CoexLpsDisable);
end;

procedure EnterLeisure(Device: PAcDevice);
begin
  if Device^.Coex.ForceLpsControl or Device^.PowerSave.LeisureDisabled then
    Exit;
  { __rtw_enter_lps. }
  if not Device^.PowerSave.Leisure then
  begin
    Device^.PowerSave.Mode := RtwModeLps;
    Device^.PowerSave.PortId := Device^.Port;
    EnterLeisureCore(Device);
  end;
  { __rtw_enter_lps_deep. }
  if Device^.PowerSave.DeepMode = LpsDeepModeNone then
    Exit;
  if not Device^.PowerSave.Leisure then
    Exit;
  DeepPowerSave(Device, True);
end;

procedure LeaveDeep(Device: PAcDevice);
begin
  DeepPowerSave(Device, False);
end;

procedure LeaveLeisure(Device: PAcDevice);
begin
  DeepPowerSave(Device, False);
  if not Device^.PowerSave.Leisure then
    Exit;
  Device^.PowerSave.Mode := RtwModeActive;
  LeaveLeisureCore(Device);
end;

procedure RecalculateLeisure(Device: PAcDevice);
begin
  if Device^.Associated and Device^.PowerSave.Wanted and Device^.PowerSave.Authorized then
    Device^.PowerSave.Enabled := True
  else
  begin
    Device^.PowerSave.Enabled := False;
    LeaveLeisure(Device);
  end;
end;

procedure EnterInactive(Device: PAcDevice);
begin
  { RTW_FLAG_POWERON. }
  if Device^.PowerSave.InactiveDisabled or not Device^.PoweredOn or not Assigned(Device^.PowerSave.CoreStop) then
    Exit;
  ForceInactive(Device);
  Inc(Device^.PowerSave.InactiveCount);
  if Device^.PowerSave.InactiveCount = 1 then
    SayLine(Device, 'idle: powered off (IPS) until the next scan or connection');
end;

procedure ForceInactive(Device: PAcDevice);
begin
  if not Device^.PoweredOn then
    Exit;
  CoexIpsNotify(Device, CoexIpsEnter);
  Device^.PowerSave.CoreStop(Device);
  LinkPowerSave(Device, True);
  Device^.PowerSave.Inactive := True;
end;

function LeaveInactive(Device: PAcDevice): Boolean;
begin
  Result := True;
  if Device^.PoweredOn or not Assigned(Device^.PowerSave.CoreStart) then
    Exit;
  LinkPowerSave(Device, False);
  { rtw_ips_pwr_up. }
  Result := Device^.PowerSave.CoreStart(Device);
  if not Result then
  begin
    Inc(Device^.PowerSave.PowerUpFailures);
    SayLine(Device, 'leave idle state failed');
  end;
  CoexIpsNotify(Device, CoexIpsLeave);
  Device^.PowerSave.Inactive := not Result;
  if not Result then
  begin
    SayLine(Device, 'failed to leave ips state');
    Exit;
  end;
  { rtw_set_channel, then rtw_restore_port_cfg_iter. }
  TuneChannel(Device, Device^.Frequency, CenterFrequencyOf(Device), WidthMegahertz(Device^.Bandwidth));
  RestorePortConfiguration(Device);
end;

procedure NoteRfOn(Device: PAcDevice);
begin
  AtomicIncrement(Device^.PowerSave.RfOnCount);
end;

end.
