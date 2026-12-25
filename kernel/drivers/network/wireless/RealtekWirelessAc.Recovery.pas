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
  The firmware's crash recovery (rtw88's rtw_fw_c2h_cmd_isr with
  VAL_FW_TRIGGER, rtw_fw_recovery, __fw_recovery_work, then mac80211's
  ieee80211_restart_hw bringing the chip up again): the keys, the
  station and the interface's association are dropped, the chip goes
  through IPS (rtw_core_stop) and is started again (rtw_core_start, the
  channel and the port). The 802.11 layer ends the connection when told
  of the failure (WirelessFirmwareFailed) and may connect again once
  told of the recovery; mac80211 reassociates by itself instead.
  rtw88 has no limit on restarts; here a fourth one within a minute
  leaves the adapter failed, and the device's recovery (Io.DeviceRecovery)
  restarts the driver around a reset of its function.
}
unit RealtekWirelessAc.Recovery;

{$mode objfpc}

interface

uses
  Wireless.Devices,
  RealtekWirelessAc.Device;

{ rtw_fw_c2h_cmd_isr (the interrupt's deferred call). }
procedure NoteFirmwareTrigger(Device: PAcDevice);
{ The worker, with the wireless lock held: rtw_fw_recovery_work when
  the firmware asked. }
procedure RunRecovery(Device: PAcDevice; Wireless: PWirelessDevice);

implementation

uses
  Runtime.Atomic,
  Kernel.Clock,
  Debug.Output,
  Abi.SystemCalls,
  Io.DeviceNodes,
  Io.RecoveryPolicy,
  Io.DeviceRecovery,
  RealtekWirelessAc.Registers,
  RealtekWirelessAc.Station,
  RealtekWirelessAc.Aggregation,
  RealtekWirelessAc.PowerSave;

const
  RestartWindowMilliseconds = 60000;
  RestartsPerWindow = 3;

{ The driver's own recovery gave up: the device's (driver-framework-
  recovery.md) restarts the driver around a reset of its function. }
procedure GiveToDeviceRecovery(Device: PAcDevice; Why: PChar);
begin
  if Device^.Pci <> nil then
    ReportDeviceFailure(FindDeviceNodeOfBusDevice(DeviceBusPci, Device^.Pci), DeviceFailureDeviceError, Why);
end;

procedure NoteFirmwareTrigger(Device: PAcDevice);
begin
  { RTW_FLAG_RESTARTING: one recovery at a time. }
  if Device^.Recovery.Restarting then
    Exit;
  AtomicOr(Device^.Recovery.Requested, 1);
  if Assigned(Device^.WakeWorkerHandler) then
    Device^.WakeWorkerHandler(Device);
end;

procedure RunRecovery(Device: PAcDevice; Wireless: PWirelessDevice);
var
  Now: QWord;
begin
  if AtomicExchange(Device^.Recovery.Unhandled, 0) <> 0 then
    SayLine(Device, 'unhandled firmware c2h interrupt');
  if AtomicExchange(Device^.Recovery.Requested, 0) = 0 then
    Exit;
  if Device^.Recovery.Restarting then
    Exit;
  Device^.Recovery.Restarting := True;
  Now := UptimeMilliseconds;
  if (Device^.Recovery.Count = 0) or (Now >= Device^.Recovery.LastRestart + RestartWindowMilliseconds) then
    Device^.Recovery.Count := 0;
  Inc(Device^.Recovery.Count);
  Device^.Recovery.LastRestart := Now;
  { rtw_fwcd_* (the crash dump for devcoredump) is not kept. }
  Write8(Device, RegMcuTstCfg, 0);
  SayLine(Device, 'firmware crash, start reset and recover');
  if Wireless <> nil then
    WirelessFirmwareFailed(Wireless);
  { rtw_reset_key_iter, rtw_reset_sta_iter, rtw_reset_vif_iter. }
  Device^.PairwiseKeyInstalled := False;
  ClearKeys(Device);
  EndAggregationSessions(Device);
  if Device^.StationAdded then
    RemoveStation(Device);
  if Device^.Associated then
    SetAssociated(Device, False, 0);
  Device^.Associated := False;
  LeaveLeisure(Device);
  { rtw_enter_ips, then ieee80211_restart_hw: rtw_ops_start. }
  ForceInactive(Device);
  if Device^.Recovery.Count > RestartsPerWindow then
  begin
    SayLine(Device, 'the firmware keeps crashing; the adapter stays off');
    GiveToDeviceRecovery(Device, 'the firmware keeps crashing');
    Exit;
  end;
  if not LeaveInactive(Device) then
  begin
    SayLine(Device, 'the firmware could not be restarted; the adapter stays off');
    GiveToDeviceRecovery(Device, 'the firmware could not be restarted');
    Exit;
  end;
  { rtw_ops_reconfig_complete. }
  Device^.Recovery.Restarting := False;
  SayLine(Device, 'firmware restarted');
  if Wireless <> nil then
    WirelessFirmwareRecovered(Wireless);
end;

end.
