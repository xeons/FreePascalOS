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
  The coexistence mechanism's actions for a connected Wi-Fi by the
  Bluetooth profiles in use (rtw88's coex.c: rtw_coex_action_wl_connected
  with rtw_coex_algorithm, the HFP, HID, A2DP, A2DP sink, PAN and
  combined profiles' actions, the free-run check and action for separate
  antennas).
}
unit RealtekWirelessAc.CoexistenceProfiles;

{$mode objfpc}

interface

uses
  RealtekWirelessAc.Device;

{ rtw_coex_action_wl_connected: by rtw_coex_algorithm's profile. }
procedure ActionWifiConnected(Device: PAcDevice);

implementation

uses
  RealtekWirelessAc.Registers,
  RealtekWirelessAc.BluetoothInfo,
  RealtekWirelessAc.CoexistenceHardware,
  RealtekWirelessAc.CoexistenceTdma,
  RealtekWirelessAc.CoexistenceActions,
  RealtekWirelessAc.Coexistence;

{ rtw_coex_freerun_check (ant_distance 10). }
function FreerunCheck(Device: PAcDevice): Boolean;
var
  BluetoothRssi: Byte;
begin
  Result := False;
  if Device^.CoexBluetoothDisabled then
    Exit;
  if Device^.Efuse.SharedAntenna or not Device^.CoexWifiBusy then
    Exit;
  if Device^.Coex.Bluetooth.HidPairCount >= 2 then
    Exit(True);
  if RssiHigh(Device^.CoexRssiState[1]) and RssiHigh(Device^.Coex.Bluetooth.RssiState[0]) then
    Exit(True);
  if Device^.Coex.ThroughputDirection = CoexWlTputTx then
    BluetoothRssi := Device^.Coex.Bluetooth.RssiState[0]
  else
    BluetoothRssi := Device^.Coex.Bluetooth.RssiState[1];
  Result := RssiHigh(Device^.CoexRssiState[3]) and RssiHigh(BluetoothRssi) and
    (Device^.Coex.WifiCounters[CoexCntWlScanap] <= 5);
end;

procedure ActionFreerun(Device: PAcDevice);
var
  Level: Byte;
begin
  if Device^.Efuse.SharedAntenna then
    Exit;
  Device^.Coex.Freerun := True;
  { bt_afh_loss. }
  UpdateChannelInfo(Device, CoexMediaConnect);
  SetAntennaPath(Device, False, CoexSetAnt2gFreerun);
  WriteScoreBoard(Device, CoexScbdFix2m, False);
  if RssiHigh(Device^.CoexRssiState[0]) then
    Level := 2
  else if RssiHigh(Device^.CoexRssiState[1]) then
    Level := 3
  else if RssiHigh(Device^.CoexRssiState[2]) then
    Level := 4
  else
    Level := 5;
  SetRfParameters(Device, Device^.Coex.ThroughputDirection = CoexWlTputTx, Level);
  Apply(Device, 100, 100);
end;

procedure ActionBluetoothHfp(Device: PAcDevice);
begin
  Begin2g(Device);
  if Device^.Efuse.SharedAntenna then
    Apply(Device, 10, 5)
  else if Device^.Coex.Bluetooth.MultiLink then
    Apply(Device, 112, 117)
  else
    Apply(Device, 105, 100);
end;

procedure ActionBluetoothHid(Device: PAcDevice);
var
  CounterHigh, Toggle: Boolean;
  Table, Tdma: Byte;
  Slot: LongWord;
begin
  Begin2g(Device);
  Toggle := False;
  Slot := 0;
  CounterHigh := Device^.Coex.Bluetooth.CounterOk and
    (LongWord(Device^.CoexLowPriorityReceive) + Device^.CoexLowPriorityTransmit > 360);
  with Device^.Coex.Bluetooth do
    if Device^.Efuse.SharedAntenna then
    begin
      if BleExist then
      begin
        { RCU. }
        if Device^.Coex.WifiCounters[CoexCntWlScanap] > 5 then
        begin
          Table := 26;
          Tdma := 2;
        end
        else
        begin
          Table := 27;
          Tdma := 9;
        end;
      end
      else if A2dpActive then
      begin
        Table := 9;
        Tdma := 18;
      end
      else if (ProfileCount = 1) and (MultiLink and (CounterHigh or Slave or MultiLinkRemain)) then
      begin
        if Device^.CoexWifiBusy and ((Device^.Coex.ReceiveRate <= 3) or (Device^.Coex.RtsReceiveRate <= 3)) then
          Table := 13
        else
          Table := 12;
        Tdma := 26;
      end
      else if Hid418Exist and Device^.CoexWifiBusy then
      begin
        Toggle := True;
        Slot := Tdma4slot;
        Table := 32;
        Tdma := 27;
      end
      else if BleHidExist and Device^.CoexWifiBusy then
      begin
        Table := 36;
        Tdma := 0;
      end
      else
      begin
        Table := 9;
        Tdma := 9;
      end;
    end
    else if BleExist then
    begin
      if Device^.Coex.WifiCounters[CoexCntWlScanap] > 5 then
      begin
        Table := 121;
        Tdma := 102;
      end
      else
      begin
        Table := 122;
        Tdma := 109;
      end;
    end
    else if A2dpActive then
    begin
      Table := 113;
      Tdma := 118;
    end
    else
    begin
      Table := 113;
      Tdma := 104;
    end;
  SetTable(Device, False, Table);
  if Toggle then
  begin
    SetToggleTableA(Device, Table);
    SetToggleTableB(Device, 1, CoexSlotToggleTable);
  end;
  SetTdma(Device, False, Tdma or Slot);
end;

procedure ActionBluetoothA2dp(Device: PAcDevice);
var
  Table, Tdma: Byte;
begin
  Begin2g(Device);
  if Device^.Efuse.SharedAntenna then
  begin
    if Device^.CoexWifiBusy and (Device^.Coex.NoisyLevel = 0) then
      Table := 12
    else
      Table := 9;
    if Device^.CoexWifiConnecting or not Device^.CoexWifiBusy then
      Tdma := 14
    else
      Tdma := 13;
  end
  else
  begin
    Table := 112;
    if RssiHigh(Device^.CoexRssiState[1]) then
      Tdma := 112
    else
      Tdma := 113;
  end;
  Apply(Device, Table, Tdma or Tdma4slot);
end;

procedure ActionBluetoothA2dpSink(Device: PAcDevice);
begin
  Begin2g(Device);
  { ap_enable is false. }
  if Device^.Efuse.SharedAntenna then
  begin
    if Device^.CoexWifiBusy then
      Apply(Device, 28, 20)
    else
      Apply(Device, 28, 26);
  end
  else
    Apply(Device, 119, 120);
end;

{ The PAN family: the tables and TDMA cases by busy traffic. }
procedure ActionBusy(Device: PAcDevice; SharedBusy, SharedIdle, SharedTdmaBusy, SharedTdmaIdle, SeparateTable,
  SeparateTdmaBusy, SeparateTdmaIdle: Byte);
var
  Table, Tdma: Byte;
begin
  Begin2g(Device);
  if Device^.Efuse.SharedAntenna then
  begin
    if Device^.CoexWifiBusy and (Device^.Coex.NoisyLevel = 0) then
      Table := SharedBusy
    else
      Table := SharedIdle;
    if Device^.CoexWifiBusy then
      Tdma := SharedTdmaBusy
    else
      Tdma := SharedTdmaIdle;
  end
  else
  begin
    Table := SeparateTable;
    if Device^.CoexWifiBusy then
      Tdma := SeparateTdmaBusy
    else
      Tdma := SeparateTdmaIdle;
  end;
  Apply(Device, Table, Tdma);
end;

procedure ActionBluetoothA2dpHid(Device: PAcDevice);
var
  Table, Tdma, Interval: Byte;
  Toggle: Boolean;
begin
  Begin2g(Device);
  Interval := 0;
  Toggle := False;
  with Device^.Coex.Bluetooth do
    if Device^.Efuse.SharedAntenna then
    begin
      if BleExist then
        Table := 26
      else if Hid418Exist then
      begin
        Table := 9;
        Interval := 1;
      end
      else
        Table := 9;
      if Device^.CoexWifiConnecting or not Device^.CoexWifiBusy then
        Tdma := 14
      else if Hid418Exist then
      begin
        Toggle := True;
        Tdma := 23;
      end
      else
        Tdma := 13;
    end
    else
    begin
      if BleExist then
        Table := 121
      else
        Table := 113;
      if RssiHigh(Device^.CoexRssiState[1]) then
        Tdma := 112
      else
        Tdma := 113;
    end;
  SetTable(Device, False, Table);
  if Toggle then
  begin
    SetToggleTableA(Device, Table);
    SetToggleTableB(Device, Interval, CoexSlotToggleTable);
  end;
  SetTdma(Device, False, Tdma or Tdma4slot);
end;

procedure ActionWifiConnected(Device: PAcDevice);
begin
  case CoexAlgorithm(Device^.Coex.Bluetooth) of
    CoexAlgoHfp:
      ActionBluetoothHfp(Device);
    CoexAlgoHid:
      if FreerunCheck(Device) then
        ActionFreerun(Device)
      else
        ActionBluetoothHid(Device);
    CoexAlgoA2dp:
      if FreerunCheck(Device) then
        ActionFreerun(Device)
      else if Device^.Coex.Bluetooth.A2dpSink then
        ActionBluetoothA2dpSink(Device)
      else
        ActionBluetoothA2dp(Device);
    CoexAlgoPan:
      ActionBusy(Device, 14, 10, 17, 20, 112, 117, 119);
    CoexAlgoA2dpHid:
      if FreerunCheck(Device) then
        ActionFreerun(Device)
      else
        ActionBluetoothA2dpHid(Device);
    CoexAlgoA2dpPan:
      ActionBusy(Device, 14, 10, 15, 20, 112, 115, 120);
    CoexAlgoPanHid:
      ActionBusy(Device, 9, 9, 18, 19, 113, 117, 119);
    CoexAlgoA2dpPanHid:
      ActionBusy(Device, 10, 10, 15, 20, 113, 115, 120);
  else
    ActionBluetoothIdle(Device);
  end;
end;

end.
