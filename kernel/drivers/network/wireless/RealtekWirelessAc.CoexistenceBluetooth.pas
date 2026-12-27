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
  The Bluetooth side of the coexistence (rtw88's coex.c): the BT info
  C2H (rtw_coex_bt_info_notify, decoded by RealtekWirelessAc.
  BluetoothInfo, with the delayed works and H2Cs it asks for),
  rtw_coex_update_bt_link_info, the BT MP info requests the firmware
  answers in C2H_BT_MP_INFO (rtw_coex_info_request: the BLE scan type,
  the LNA constraint), the firmware's Wi-Fi debug info (C2H_WLAN_INFO:
  rtw_coex_wl_fwdbginfo_notify) and the CCK lock handling and 5 ms slot
  extension it drives.
}
unit RealtekWirelessAc.CoexistenceBluetooth;

{$mode objfpc}
{$pointermath on}

interface

uses
  RealtekWirelessAc.Device;

{ rtw_coex_bt_info_notify (the worker, wireless lock held). }
procedure BluetoothInfoNotify(Device: PAcDevice; Payload: PByte; Length: Integer);
{ rtw_coex_wl_fwdbginfo_notify. }
procedure WlanInfoNotify(Device: PAcDevice; Payload: PByte; Length: Integer);
{ rtw_coex_info_response (the receive deferred call): kept if the
  firmware acked it (payload[0] COEX_RESP_ACK_BY_WL_FW). }
procedure CoexInfoResponse(Device: PAcDevice; Payload: PByte; Length: Integer);
{ rtw_coex_update_bt_link_info. }
procedure UpdateBluetoothLinkInfo(Device: PAcDevice);
{ rtw_coex_set_lna_constrain_level. }
function SetLnaConstraintLevel(Device: PAcDevice; Level: Byte): Boolean;
{ rtw_coex_ignore_wlan_act. }
procedure IgnoreWlanAction(Device: PAcDevice; Enable: Boolean);
{ rtw_coex_wl_slot_extend. }
procedure SetSlotExtend(Device: PAcDevice; Enable: Boolean);
{ rtw_coex_wl_ccklock_action / _detect. }
procedure CckLockAction(Device: PAcDevice);
procedure CckLockDetect(Device: PAcDevice);

implementation

uses
  IntelWireless.Bytes,
  Runtime.Atomic,
  Kernel.Clock,
  RealtekWirelessAc.Registers,
  RealtekWirelessAc.Commands,
  RealtekWirelessAc.CommandLayouts,
  RealtekWirelessAc.DeviceState,
  RealtekWirelessAc.BluetoothInfo,
  RealtekWirelessAc.CoexistenceHardware,
  RealtekWirelessAc.Coexistence;

const
  SecondNanoseconds = 1000000000;
  { COEX_REQUEST_TIMEOUT. }
  RequestTimeoutMilliseconds = 10;

function Due(Seconds: LongWord): QWord;
begin
  Result := ClockNanoseconds + QWord(Seconds) * SecondNanoseconds;
end;

procedure CoexInfoResponse(Device: PAcDevice; Payload: PByte; Length: Integer);
var
  Count: Integer;
begin
  if (Length < 1) or (Payload[0] <> CoexRespAckByWlFw) then
    Exit;
  Count := Length;
  if Count > CoexResponseBytes then
    Count := CoexResponseBytes;
  Move(Payload^, Device^.Coex.Response[0], Count);
  AtomicExchange(Device^.Coex.ResponseReady, 1);
end;

{ rtw_coex_info_request: True with the answer in Device^.Coex.Response. }
function InfoRequest(Device: PAcDevice; OpCode, Parameter1: Byte): Boolean;
var
  Command: TH2cCommand;
  Waited: Integer;
begin
  AtomicExchange(Device^.Coex.ResponseReady, 0);
  BuildBluetoothMpInfoQuery(Command, OpCode, Parameter1, 0, 0);
  SendCommand(Device, Command);
  Waited := 0;
  while Device^.Coex.ResponseReady = 0 do
  begin
    if Waited >= RequestTimeoutMilliseconds then
    begin
      SayLine(Device, 'coex request time out');
      Exit(False);
    end;
    WaitMilliseconds(1);
    Inc(Waited);
  end;
  AtomicExchange(Device^.Coex.ResponseReady, 0);
  Result := True;
end;

function SetLnaConstraintLevel(Device: PAcDevice; Level: Byte): Boolean;
begin
  Result := InfoRequest(Device, BtMpInfoOpLnaConstraint, Level);
end;

procedure IgnoreWlanAction(Device: PAcDevice; Enable: Boolean);
var
  Command: TH2cCommand;
begin
  if Device^.CoexStopped then
    Exit;
  BuildIgnoreWlanAction(Command, Enable);
  SendCommand(Device, Command);
end;

procedure UpdateBluetoothLinkInfo(Device: PAcDevice);
begin
  UpdateBluetoothRssiStates(Device^.Coex.Bluetooth);
  if WantsBluetoothScanType(Device^.Coex.Bluetooth) and InfoRequest(Device, BtMpInfoOpScanType, 0) then
    { GET_COEX_RESP_BT_SCAN_TYPE: bits 31:24 of the payload. }
    SetBluetoothScanType(Device^.Coex.Bluetooth, Device^.Coex.Response[3]);
  Device^.CoexBluetoothStatus := UpdateBluetoothProfiles(Device^.Coex.Bluetooth);
end;

procedure BluetoothInfoNotify(Device: PAcDevice; Payload: PByte; Length: Integer);
var
  Outcome: TBluetoothInfoResult;
  Disabled: Boolean;
begin
  Disabled := Device^.CoexBluetoothDisabled;
  ParseBluetoothInfo(Device^.Coex.Bluetooth, Payload, Length, Disabled, Device^.CoexHighPriorityReceive,
    Device^.CoexHighPriorityTransmit, Outcome);
  Device^.CoexBluetoothDisabled := Disabled;
  if Outcome.Outcome = BluetoothInfoCalibration then
    Device^.CoexBluetoothIqkState := Device^.Coex.Bluetooth.IqkState;
  if (Outcome.Actions and BluetoothQueueReenable) <> 0 then
    Device^.Coex.ReenableDue := Due(15);
  case Outcome.Outcome of
    BluetoothInfoScoreBoard:
      begin
        MonitorBluetoothEnable(Device);
        if Device^.CoexBluetoothDisabled <> Device^.Coex.Bluetooth.DisabledPrevious then
        begin
          Device^.Coex.Bluetooth.DisabledPrevious := Device^.CoexBluetoothDisabled;
          CoexRun(Device, CoexRsnBtinfo);
        end;
      end;
    BluetoothInfoFirmware:
      UpdateBluetoothLinkInfo(Device);
    BluetoothInfoUpdated:
      begin
        if (Outcome.Actions and BluetoothCancelRemain) <> 0 then
          Device^.Coex.BluetoothRemainDue := 0;
        if (Outcome.Actions and BluetoothQueueRemain) <> 0 then
          Device^.Coex.BluetoothRemainDue := Due(4);
        if (Outcome.Actions and BluetoothQueueRelink) <> 0 then
          Device^.Coex.RelinkDue := Due(Outcome.RelinkSeconds);
        if (Outcome.Actions and BluetoothQueueMultiLinkRemain) <> 0 then
          Device^.Coex.MultiLinkRemainDue := Due(3);
        if (Outcome.Actions and BluetoothResendChannelInfo) <> 0 then
        begin
          if Device^.CoexWifiConnected then
            UpdateChannelInfo(Device, CoexMediaConnect)
          else
            UpdateChannelInfo(Device, CoexMediaDisconnect);
        end;
        if (Outcome.Actions and BluetoothStopIgnoringWlan) <> 0 then
          IgnoreWlanAction(Device, False);
        UpdateBluetoothLinkInfo(Device);
        CoexRun(Device, CoexRsnBtinfo);
      end;
  end;
end;

procedure SetSlotExtend(Device: PAcDevice; Enable: Boolean);
var
  Parameter: Byte;
begin
  Parameter := Para1H2c69Dis5ms;
  if Enable then
    Parameter := Para1H2c69En5ms
  else
    Device^.Coex.WifiCounters[CoexCntWl5msNoextend] := 0;
  Device^.CoexSlotExtend := Enable;
  SendBluetoothWifiControl(Device, CoexH2c69WlLeakap, [Parameter, 0, 0, 0, 0]);
end;

procedure CckLockAction(Device: PAcDevice);
begin
  if Device^.CoexStopped then
    Exit;
  if (Device^.CoexTimerBase = 3) and Device^.CoexSlotExtend then
  begin
    SetSlotExtend(Device, False);
    Exit;
  end;
  if Device^.CoexSlotExtend and Device^.Coex.ForceLpsControl and not Device^.Coex.CckLockEver then
  begin
    if Device^.Coex.FirmwareDebugInfo[7] <= 5 then
      Inc(Device^.Coex.WifiCounters[CoexCntWl5msNoextend])
    else
      Device^.Coex.WifiCounters[CoexCntWl5msNoextend] := 0;
    if Device^.Coex.WifiCounters[CoexCntWl5msNoextend] = 7 then
      SetSlotExtend(Device, False);
  end
  else if not Device^.CoexSlotExtend and Device^.Coex.CckLock then
    SetSlotExtend(Device, True);
end;

function RssiHigh(State: Byte): Boolean; inline;
begin
  Result := (State = CoexRssiStateHigh) or (State = CoexRssiStateStayHigh);
end;

procedure CckLockDetect(Device: PAcDevice);
var
  LockRate: Boolean;
begin
  if (Device^.CoexMode <> CoexWlink2g1port) and (Device^.CoexMode <> CoexWlink2gfree) then
    Exit;
  if (Device^.CoexBluetoothStatus = CoexBtstatusInqPage) or Device^.Coex.Bluetooth.SetupLink then
  begin
    Device^.Coex.CckLock := False;
    Device^.Coex.CckLockPrevious := False;
    Exit;
  end;
  LockRate := (Device^.Coex.ReceiveRate <= CoexCck2) or (Device^.Coex.RtsReceiveRate <= CoexCck2);
  Device^.Coex.CckLock := Device^.CoexWifiConnected and Device^.CoexWifiBusy and
    RssiHigh(Device^.CoexRssiState[3]) and ((Device^.CoexBluetoothStatus = CoexBtstatusAclBusy) or
    (Device^.CoexBluetoothStatus = CoexBtstatusAclScoBusy) or (Device^.CoexBluetoothStatus = CoexBtstatusScoBusy)) and
    LockRate;
  { The CCK lock identified: wl_ccklock_work in 3 s. }
  if Device^.Coex.CckLock and not Device^.Coex.CckLockPrevious then
    Device^.Coex.CckLockDue := Due(3);
  Device^.Coex.CckLockPrevious := Device^.Coex.CckLock;
end;

procedure WlanInfoNotify(Device: PAcDevice; Payload: PByte; Length: Integer);
var
  Index: Integer;
  Previous: Byte;
begin
  if Length < 8 then
  begin
    SayLine(Device, 'invalid wl info c2h length');
    Exit;
  end;
  if Payload[0] <> $08 then
    Exit;
  for Index := 1 to 7 do
  begin
    Previous := Device^.Coex.FirmwareDebugInfoPrevious[Index];
    if Payload[Index] >= Previous then
      Device^.Coex.FirmwareDebugInfo[Index] := Payload[Index] - Previous
    else
      Device^.Coex.FirmwareDebugInfo[Index] := Byte(255 - Previous + Payload[Index]);
    Device^.Coex.FirmwareDebugInfoPrevious[Index] := Payload[Index];
  end;
  Inc(Device^.Coex.WifiCounters[CoexCntWlFwNotify]);
  CckLockAction(Device);
  CckLockDetect(Device);
end;

end.
