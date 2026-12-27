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
  The coexistence mechanism's actions for the Wi-Fi states and the
  Bluetooth link states (rtw88's coex.c, rtw_coex_action_*): the antenna
  path, RF parameters, coexistence table and TDMA case the RTL8821C
  gets, with a shared antenna (cases below 100) or separate ones (100
  and up). The Bluetooth profiles' actions are in RealtekWirelessAc.
  CoexistenceProfiles; rtw_coex_run_coex (RealtekWirelessAc.
  Coexistence) picks one.
}
unit RealtekWirelessAc.CoexistenceActions;

{$mode objfpc}

interface

uses
  RealtekWirelessAc.Device;

procedure ActionCoexAllOff(Device: PAcDevice);
procedure ActionBluetoothWhqlTest(Device: PAcDevice);
procedure ActionBluetoothRelink(Device: PAcDevice);
procedure ActionBluetoothIdle(Device: PAcDevice);
procedure ActionBluetoothInquiry(Device: PAcDevice);
procedure ActionBluetoothGameHid(Device: PAcDevice);
procedure ActionWifiUnder5g(Device: PAcDevice);
procedure ActionWifiOnly(Device: PAcDevice);
procedure ActionWifiNativeLps(Device: PAcDevice);
procedure ActionWifiLinkScan(Device: PAcDevice);
procedure ActionWifiNotConnected(Device: PAcDevice);

function RssiHigh(State: Byte): Boolean; inline;
{ rtw_coex_table and rtw_coex_tdma; the shared antenna's case or the
  separate antennas'. }
procedure Apply(Device: PAcDevice; Table: Byte; Tdma: LongWord);
procedure Choose(Device: PAcDevice; SharedTable: Byte; SharedTdma: LongWord; SeparateTable: Byte;
  SeparateTdma: LongWord);
{ The 2.4 GHz antenna path and rf_para_rx[0], as most actions start. }
procedure Begin2g(Device: PAcDevice);

implementation

uses
  RealtekWirelessAc.Registers,
  RealtekWirelessAc.CoexistenceHardware,
  RealtekWirelessAc.CoexistenceTdma,
  RealtekWirelessAc.Coexistence;

function RssiHigh(State: Byte): Boolean; inline;
begin
  Result := (State = CoexRssiStateHigh) or (State = CoexRssiStateStayHigh);
end;

{ The table and TDMA case for the antenna arrangement. }
procedure Apply(Device: PAcDevice; Table: Byte; Tdma: LongWord);
begin
  SetTable(Device, False, Table);
  SetTdma(Device, False, Tdma);
end;

procedure Choose(Device: PAcDevice; SharedTable: Byte; SharedTdma: LongWord; SeparateTable: Byte;
  SeparateTdma: LongWord);
begin
  if Device^.Efuse.SharedAntenna then
    Apply(Device, SharedTable, SharedTdma)
  else
    Apply(Device, SeparateTable, SeparateTdma);
end;

{ The start most actions share. }
procedure Begin2g(Device: PAcDevice);
begin
  SetAntennaPath(Device, False, CoexSetAnt2g);
  SetNormalRfParameters(Device);
end;

procedure ActionCoexAllOff(Device: PAcDevice);
begin
  SetNormalRfParameters(Device);
  Choose(Device, 2, 0, 100, 100);
end;

procedure ActionBluetoothWhqlTest(Device: PAcDevice);
begin
  Begin2g(Device);
  Choose(Device, 2, 0, 100, 100);
end;

procedure ActionBluetoothRelink(Device: PAcDevice);
begin
  Begin2g(Device);
  if Device^.Efuse.SharedAntenna then
  begin
    if Device^.CoexWifiBusy then
    begin
      if Device^.Coex.Bluetooth.HidExist and (Device^.Coex.Bluetooth.ProfileCount = 1) then
        Apply(Device, 26, 20 or Tdma4slot)
      else
        Apply(Device, 26, 20);
    end
    else
      Apply(Device, 1, 0);
  end
  else if Device^.CoexWifiBusy then
    Apply(Device, 115, 100)
  else
    Apply(Device, 100, 100);
end;

procedure ActionBluetoothIdle(Device: PAcDevice);
var
  Table, Tdma: Byte;
begin
  SetNormalRfParameters(Device);
  { ant_switch_with_bt is not set on the 8821C. }
  SetAntennaPath(Device, False, CoexSetAnt2g);
  if Device^.Efuse.SharedAntenna then
  begin
    if not Device^.CoexWifiBusy then
    begin
      Table := 10;
      Tdma := 3;
    end
    else if Device^.CoexBluetoothStatus = CoexBtstatusNconIdle then
    begin
      Table := 11;
      if LongWord(Device^.CoexLowPriorityReceive) + Device^.CoexLowPriorityTransmit > 250 then
        Tdma := 17
      else
        Tdma := 7;
    end
    else
    begin
      Table := 12;
      Tdma := 7;
    end;
  end
  else if not Device^.CoexWifiBusy then
  begin
    Table := 112;
    Tdma := 104;
  end
  else if ((Device^.Coex.Bluetooth.BleScanType and 2) <> 0) and
    (Device^.CoexBluetoothStatus = CoexBtstatusNconIdle) then
  begin
    Table := 114;
    Tdma := 103;
  end
  else
  begin
    Table := 112;
    Tdma := 103;
  end;
  Apply(Device, Table, Tdma);
end;

procedure ActionBluetoothInquiry(Device: PAcDevice);
var
  HighPriority: Boolean;
  Table, Tdma: Byte;
  Slot: LongWord;
begin
  Begin2g(Device);
  Slot := 0;
  HighPriority := Device^.CoexLinkScan or Device^.CoexHighPriorityTask1 or Device^.CoexHighPriorityTask2;
  with Device^.Coex.Bluetooth do
    if Device^.Efuse.SharedAntenna then
    begin
      if HighPriority then
      begin
        Table := 15;
        if ProfileCount > 0 then
          Tdma := 10
        else if Device^.CoexHighPriorityTask1 then
          Tdma := 6
        else if not Page then
          Tdma := 8
        else
          Tdma := 9;
      end
      else if Device^.CoexWifiBusy then
      begin
        Table := 12;
        if ProfileCount = 0 then
          Tdma := 18
        else if (ProfileCount = 1) and not A2dpExist then
        begin
          Slot := Tdma4slot;
          Tdma := 20;
        end
        else
        begin
          Slot := Tdma4slot;
          Tdma := 26;
        end;
      end
      else if Device^.CoexWifiConnected then
      begin
        Table := 9;
        Tdma := 27;
      end
      else
      begin
        Table := 1;
        Tdma := 0;
      end;
    end
    else if HighPriority then
    begin
      Table := 114;
      if ProfileCount > 0 then
        Tdma := 110
      else if Device^.CoexHighPriorityTask1 then
        Tdma := 106
      else if not Page then
        Tdma := 108
      else
        Tdma := 109;
    end
    else if Device^.CoexWifiBusy then
    begin
      Table := 114;
      Tdma := 121;
    end
    else
    begin
      Table := 101;
      Tdma := 100;
    end;
  Apply(Device, Table, Tdma or Slot);
end;

procedure ActionBluetoothGameHid(Device: PAcDevice);
var
  Table, Tdma: Byte;
begin
  SetAntennaPath(Device, False, CoexSetAnt2g);
  with Device^.Coex.Bluetooth do
    if Device^.Efuse.SharedAntenna then
    begin
      Device^.CoexMode := CoexWlink2gfree;
      if WhckTest then
        Table := 2
      else if Device^.CoexLinkScan or HidExist then
        Table := 33
      else if SetupLink or InquiryPage then
        Table := 0
      else if A2dpExist then
        Table := 34
      else
        Table := 33;
      Tdma := 0;
    end
    else
    begin
      if RssiHigh(Device^.CoexRssiState[1]) then
        Tdma := 112
      else
        Tdma := 113;
      Table := 121;
    end;
  if Device^.CoexMode = CoexWlink2gfree then
  begin
    { wl_rf_para_tx[6] in rtw88 (one past the 8821C's table; clamped). }
    if Device^.Coex.ThroughputDirection = CoexWlTputTx then
      SetRfParameters(Device, True, 6)
    else
      SetRfParameters(Device, False, 5);
  end
  else
    SetNormalRfParameters(Device);
  Apply(Device, Table, Tdma);
end;

procedure ActionWifiUnder5g(Device: PAcDevice);
begin
  SetAntennaPath(Device, True, CoexSetAnt5g);
  SetNormalRfParameters(Device);
  WriteScoreBoard(Device, CoexScbdFix2m, False);
  if Device^.Coex.Bluetooth.GameHidExist and Device^.CoexLinkScan then
    Device^.CoexMode := CoexWlink2gfree;
  Choose(Device, 0, 0, 100, 100);
end;

procedure ActionWifiOnly(Device: PAcDevice);
begin
  Begin2g(Device);
  Choose(Device, 2, 0, 100, 100);
end;

procedure ActionWifiNativeLps(Device: PAcDevice);
var
  Table, Tdma: Byte;
begin
  if Device^.CoexUnder5g then
    Exit;
  if Device^.Efuse.SharedAntenna then
  begin
    Table := 28;
    Tdma := 0;
  end
  else
  begin
    Table := 100;
    Tdma := 100;
  end;
  SetAntennaPath(Device, False, CoexSetAnt2g);
  if Device^.Coex.Bluetooth.GameHidExist then
  begin
    Device^.CoexMode := CoexWlink2gfree;
    if Device^.Coex.ThroughputDirection = CoexWlTputTx then
      SetRfParameters(Device, True, 6)
    else
      SetRfParameters(Device, False, 5);
  end
  else
    SetNormalRfParameters(Device);
  Apply(Device, Table, Tdma);
end;

procedure ActionWifiLinkScan(Device: PAcDevice);
begin
  Begin2g(Device);
  if Device^.Efuse.SharedAntenna then
  begin
    if Device^.Coex.Bluetooth.A2dpExist then
    begin
      if Device^.CoexWifiBusy then
        Apply(Device, 26, 11 or Tdma4slot)
      else
        Apply(Device, 9, 11 or Tdma4slot);
    end
    else
      Apply(Device, 9, 7);
  end
  else if Device^.Coex.Bluetooth.A2dpExist then
    Apply(Device, 112, 111 or Tdma4slot)
  else
    Apply(Device, 112, 107);
end;

procedure ActionWifiNotConnected(Device: PAcDevice);
begin
  Begin2g(Device);
  Choose(Device, 1, 0, 100, 100);
end;


end.
