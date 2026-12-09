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

  Translated in part from Linux's rtw89 driver
  (drivers/net/wireless/realtek/rtw89), dual licensed GPL-2.0 OR
  BSD-3-Clause, used here under its BSD licence:

  Copyright (c) 2019-2025 Realtek Corporation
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
  The RTL8852B's RF calibrations as rtw8852b.c's chip operations call
  them (rfk_init, rfk_channel, rfk_band_changed, rfk_scan, rfk_track):
  the DC calibrations once after the PHY tables, RX DCK, IQK, TSSI and
  DPK on each channel, the TSSI set-up again when a scan changes band,
  the TSSI defaults around a scan, DPK tracking every two seconds. Each
  calibration logs a summary line. The BT coexistence notifications
  around them and the MCC bookkeeping have no counterpart here (one
  channel context, no BT coexistence mechanism yet).
}
unit RealtekWireless.Calibration;

{$mode objfpc}

interface

uses
  RealtekWireless.Device;

{ rtw8852b_rfk_init: TSSI mode off, DPK init, RCK, DACK, RX DCK. }
procedure InitializeCalibration(Device: PRealtekDevice);
{ rtw8852b_rfk_channel: RX DCK, IQK, TSSI (with test packets), DPK on
  Device^.Channel. }
procedure CalibrateChannel(Device: PRealtekDevice);
{ rtw8852b_rfk_band_changed: rtw8852b_tssi_scan on Device^.Channel. }
procedure CalibrationBandChanged(Device: PRealtekDevice);
{ rtw8852b_wifi_scan_notify. }
procedure CalibrationScanNotify(Device: PRealtekDevice; Start: Boolean);
{ rtw8852b_rfk_track (rtw8852b_dpk_track), every two seconds or so. }
procedure TrackCalibration(Device: PRealtekDevice);

implementation

uses
  RealtekWireless.CalibrationState,
  RealtekWireless.CalibrationDack,
  RealtekWireless.CalibrationIqk,
  RealtekWireless.CalibrationTssi,
  RealtekWireless.CalibrationDpk;

procedure InitializeCalibration(Device: PRealtekDevice);
var
  State: PCalibrationState;
begin
  State := CalibrationStateOf(Device);
  if State = nil then
  begin
    SayLine(Device, 'calibration: no memory for the calibration state');
    Exit;
  end;
  State^.TssiMode[PathA] := False;
  State^.TssiMode[PathB] := False;
  InitializeDpk(Device);
  CalibrateResistors(Device);
  CalibrateDac(Device);
  CalibrateReceiveDc(Device);
end;

procedure CalibrateChannel(Device: PRealtekDevice);
begin
  if (CalibrationStateOf(Device) = nil) or not Device^.Channel.Valid then
    Exit;
  CalibrateReceiveDc(Device);
  CalibrateIq(Device);
  CalibrateTssi(Device, True);
  CalibrateDpk(Device);
end;

procedure CalibrationBandChanged(Device: PRealtekDevice);
begin
  if (CalibrationStateOf(Device) = nil) or not Device^.Channel.Valid then
    Exit;
  ScanTssi(Device);
end;

procedure CalibrationScanNotify(Device: PRealtekDevice; Start: Boolean);
begin
  if (CalibrationStateOf(Device) = nil) or not Device^.Channel.Valid then
    Exit;
  SetTssiDefaults(Device, Start);
  if Start then
    SayLine(Device, 'calibration: scan started (TSSI on)')
  else
    SayLine(Device, 'calibration: scan ended, TSSI offsets and alignments back');
end;

procedure TrackCalibration(Device: PRealtekDevice);
begin
  if CalibrationStateOf(Device) = nil then
    Exit;
  TrackDpk(Device);
end;

end.
