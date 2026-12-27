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
  The RTL8821C's initial gain (rtw88's phy.c and rtw8821c.c):
  rtw8821c_false_alarm_statistics, rtw_phy_dig (the false alarm
  thresholds and steps, linked or for coverage, the RSSI bounds, the
  damping check, rtw_phy_dig_recorder), rtw_phy_dig_write (one path, no
  CCK IGI on this chip), rtw_phy_dig_set_max_coverage and
  rtw_phy_dig_reset; rtw_phy_cck_pd with rtw8821c_phy_cck_pd_set (the
  CCK power detection threshold and CS ratio by level, 2.4 GHz only).
}
unit RealtekWirelessAc.InitialGain;

{$mode objfpc}
{$pointermath on}

interface

uses
  RealtekWirelessAc.Device;

{ rtw_phy_dig_write. }
procedure WriteInitialGain(Device: PAcDevice; Gain: Byte);
{ rtw_phy_statistics' false alarm part and rtw_phy_dig. }
procedure TrackPhy(Device: PAcDevice; Linked: Boolean);
{ rtw_phy_dig_set_max_coverage / rtw_phy_dig_reset (scan start, end). }
procedure SetMaximumCoverage(Device: PAcDevice);
procedure ResetInitialGain(Device: PAcDevice);
{ rtw_phy_cck_pd with rtw8821c_phy_cck_pd_set (after TrackPhy). }
procedure TrackCckPd(Device: PAcDevice; Linked: Boolean);

implementation

uses
  RealtekWirelessAc.Registers;

const
  { phy.c's CCK PD thresholds. }
  CckPdFalseAlarmLevel1Minimum = 1000;
  CckPdFalseAlarmLevel0Maximum = 500;
  CckPdIgiLevel4 = $38;
  CckPdIgiLevel3 = $2A;
  CckPdIgiLevel2 = $24;
  CckPdRssiLevel4 = 32;
  CckPdRssiLevel3 = 32;
  CckPdRssiLevel2 = 24;
  DigPerformanceFalseAlarmLow = 250;
  DigPerformanceFalseAlarmHigh = 500;
  DigPerformanceFalseAlarmExtraHigh = 750;
  DigPerformanceMaximum = $5A;
  DigPerformanceMiddle = $40;
  DigCoverageFalseAlarmLow = 2000;
  DigCoverageFalseAlarmHigh = 4000;
  DigCoverageFalseAlarmExtraHigh = 5000;
  DigCoverageMaximum = $2A;
  DigCoverageMiddle = $26;
  DigCoverageMinimum = $1C;
  DigRssiGainOffset = 15;

procedure WriteInitialGain(Device: PAcDevice; Gain: Byte);
begin
  { The 8821C has no dig_cck; one path. }
  WriteMask32(Device, ChipDigAddress, ChipDigMask, Gain);
end;

procedure SetMaximumCoverage(Device: PAcDevice);
begin
  WriteInitialGain(Device, DigCoverageMinimum);
end;

procedure ResetInitialGain(Device: PAcDevice);
begin
  WriteInitialGain(Device, Device^.GainHistory[0]);
end;

procedure CountFalseAlarms(Device: PAcDevice);
var
  CckEnabled: Boolean;
begin
  CckEnabled := (Read32(Device, RegRxpsel) and (1 shl 28)) <> 0;
  Device^.CckFalseAlarmCount := Read16(Device, RegFaCck);
  Device^.FalseAlarmCount := Read16(Device, RegFaOfdm);
  if CckEnabled then
    Inc(Device^.FalseAlarmCount, Device^.CckFalseAlarmCount);
  Set32(Device, RegFas, 1 shl 17);
  Clear32(Device, RegFas, 1 shl 17);
  Clear32(Device, RegRxdesc, 1 shl 15);
  Set32(Device, RegRxdesc, 1 shl 15);
  Set32(Device, RegCntrst, 1);
  Clear32(Device, RegCntrst, 1);
end;

function Clamp(Value, Lowest, Highest: Integer): Integer;
begin
  if Value < Lowest then
    Result := Lowest
  else if Value > Highest then
    Result := Highest
  else
    Result := Value;
end;

function CheckDamping(Device: PAcDevice): Boolean;
var
  Difference: Integer;
  Damping: Boolean;
begin
  if Device^.Damping then
  begin
    Difference := Integer(Device^.MinimumRssi) - Integer(Device^.DampingRssi);
    if Difference < 0 then
      Difference := -Difference;
    if Difference > 3 then
    begin
      Device^.Damping := False;
      Exit(False);
    end;
    Inc(Device^.DampingCount);
    if Device^.DampingCount > 21 then
    begin
      Device^.Damping := False;
      Exit(False);
    end;
    Exit(True);
  end;
  Damping := False;
  case Device^.GainBitmap and $F of
    5: Damping := (Device^.GainHistory[0] > Device^.GainHistory[1]) and
        (Device^.GainHistory[2] > Device^.GainHistory[3]) and
        (Device^.GainHistory[0] - Device^.GainHistory[1] >= 2) and
        (Device^.GainHistory[2] - Device^.GainHistory[3] >= 2) and
        (Device^.FalseAlarmHistory[0] > DigPerformanceFalseAlarmHigh) and
        (Device^.FalseAlarmHistory[1] < DigPerformanceFalseAlarmLow) and
        (Device^.FalseAlarmHistory[2] > DigPerformanceFalseAlarmHigh) and
        (Device^.FalseAlarmHistory[3] < DigPerformanceFalseAlarmLow);
    9: Damping := (Device^.GainHistory[0] > Device^.GainHistory[1]) and
        (Device^.GainHistory[3] > Device^.GainHistory[2]) and
        (Device^.GainHistory[0] - Device^.GainHistory[1] >= 4) and
        (Device^.GainHistory[3] - Device^.GainHistory[2] >= 2) and
        (Device^.FalseAlarmHistory[0] > DigPerformanceFalseAlarmHigh) and
        (Device^.FalseAlarmHistory[1] < DigPerformanceFalseAlarmLow) and
        (Device^.FalseAlarmHistory[2] < DigPerformanceFalseAlarmLow) and
        (Device^.FalseAlarmHistory[3] > DigPerformanceFalseAlarmHigh);
  end;
  if Damping then
  begin
    Device^.Damping := True;
    Device^.DampingCount := 0;
    Device^.DampingRssi := Device^.MinimumRssi;
  end;
  Result := Damping;
end;

procedure TrackPhy(Device: PAcDevice; Linked: Boolean);
var
  Thresholds: array[0..2] of Word;
  Steps: array[0..2] of Byte;
  Level, Previous, Current, Upper, Lower, DigMaximum, DigMiddle, DigMinimum, Rssi: Integer;
  FalseAlarms: Word;
begin
  CountFalseAlarms(Device);
  if Device^.Scanning or CheckDamping(Device) then
    Exit;
  if Device^.FalseAlarmCount > $FFFF then
    FalseAlarms := $FFFF
  else
    FalseAlarms := Device^.FalseAlarmCount;
  Previous := Device^.GainHistory[0];
  Steps[0] := 4;
  Steps[1] := 3;
  Steps[2] := 2;
  if Linked then
  begin
    Thresholds[0] := DigPerformanceFalseAlarmExtraHigh;
    Thresholds[1] := DigPerformanceFalseAlarmHigh;
    Thresholds[2] := DigPerformanceFalseAlarmLow;
    if Device^.PreviousMinimumRssi > Device^.MinimumRssi then
    begin
      Steps[0] := 6;
      Steps[1] := 4;
      Steps[2] := 2;
    end;
  end
  else
  begin
    Thresholds[0] := DigCoverageFalseAlarmExtraHigh;
    Thresholds[1] := DigCoverageFalseAlarmHigh;
    Thresholds[2] := DigCoverageFalseAlarmLow;
  end;
  Current := Previous;
  for Level := 0 to 2 do
    if FalseAlarms > Thresholds[Level] then
    begin
      Inc(Current, Steps[Level]);
      Break;
    end;
  Current := Byte(Current - 2);
  if Linked then
  begin
    DigMaximum := DigPerformanceMaximum;
    DigMiddle := DigPerformanceMiddle;
    DigMinimum := ChipDigMinimum;
    Rssi := Device^.MinimumRssi;
    if Rssi < DigMinimum then
      Rssi := DigMinimum;
  end
  else
  begin
    DigMaximum := DigCoverageMaximum;
    DigMiddle := DigCoverageMiddle;
    DigMinimum := DigCoverageMinimum;
    Rssi := DigMinimum;
  end;
  if Byte(Rssi + DigRssiGainOffset) < DigMaximum then
    DigMaximum := Byte(Rssi + DigRssiGainOffset);
  Lower := Clamp(Rssi, DigMinimum, DigMiddle);
  Upper := Clamp(Byte(Lower + DigRssiGainOffset), DigMinimum, DigMaximum);
  Current := Clamp(Current, Lower, Upper);
  { rtw_phy_dig_recorder. }
  Device^.GainBitmap := ((Device^.GainBitmap shl 1) and $FE) or Ord(Current > Device^.GainHistory[0]);
  Device^.GainHistory[3] := Device^.GainHistory[2];
  Device^.GainHistory[2] := Device^.GainHistory[1];
  Device^.GainHistory[1] := Device^.GainHistory[0];
  Device^.GainHistory[0] := Current;
  Device^.FalseAlarmHistory[3] := Device^.FalseAlarmHistory[2];
  Device^.FalseAlarmHistory[2] := Device^.FalseAlarmHistory[1];
  Device^.FalseAlarmHistory[1] := Device^.FalseAlarmHistory[0];
  Device^.FalseAlarmHistory[0] := FalseAlarms;
  if Current <> Previous then
    WriteInitialGain(Device, Current);
end;

{ rtw_phy_cck_pd_lv_unlink / _link. }
function CckPdLevelFor(Device: PAcDevice; Linked: Boolean): Byte;
var
  Gain, Rssi: Byte;
  Average: LongWord;
begin
  Average := Device^.CckFalseAlarmAverage;
  if Linked then
  begin
    Gain := Device^.GainHistory[0];
    Rssi := Device^.MinimumRssi;
    if (Gain > CckPdIgiLevel4) and (Rssi > CckPdRssiLevel4) then
      Exit(CckPdLv4);
    if (Gain > CckPdIgiLevel3) and (Rssi > CckPdRssiLevel3) then
      Exit(CckPdLv3);
    if (Gain > CckPdIgiLevel2) or (Rssi > CckPdRssiLevel2) then
      Exit(CckPdLv2);
  end;
  if Average > CckPdFalseAlarmLevel1Minimum then
    Exit(CckPdLv1);
  if Average < CckPdFalseAlarmLevel0Maximum then
    Exit(CckPdLv0);
  Result := CckPdLvMax;
end;

procedure TrackCckPd(Device: PAcDevice; Linked: Boolean);
const
  { rtw8821c_phy_cck_pd_set's pd[]. }
  Thresholds: array[CckPdLv0..CckPdLv4] of Byte = (3, 7, 13, 13, 13);
var
  Level: Byte;
begin
  if Device^.Band <> 0 then
    Exit;
  if Device^.CckFalseAlarmAverage = CckFaAvgReset then
    Device^.CckFalseAlarmAverage := Device^.CckFalseAlarmCount
  else
    Device^.CckFalseAlarmAverage := (Device^.CckFalseAlarmAverage * 3 + Device^.CckFalseAlarmCount) shr 2;
  Level := CckPdLevelFor(Device, Linked);
  if (Level >= CckPdLvMax) or (Device^.CckPdLevel = Level) then
    Exit;
  Device^.CckFalseAlarmAverage := CckFaAvgReset;
  Device^.CckPdLevel := Level;
  WriteMask32(Device, RegPwrth, $3F0000, Thresholds[Level]);
  WriteMask32(Device, RegPwrth2, $1F0000, Device^.CckPdDefault + Level * 2);
end;

end.
