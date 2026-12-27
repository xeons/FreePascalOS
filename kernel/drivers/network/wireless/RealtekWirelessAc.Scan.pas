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
  Scanning as rtw88 has mac80211 do it (a software scan: rtw88 offloads
  scans only with FW_FEATURE_SCAN_OFFLOAD, which the RTL8821C's firmware
  does not have): rtw_core_scan_start (the coexistence scan notice, the
  firmware's scan notice if it has FW_FEATURE_NOTIFY_SCAN, DIG off at
  maximum coverage), every BSS's beacons let in (FIF_BCN_PRBRESP_PROMISC),
  then for each channel rtw_set_channel and, unless passive, probe
  requests (the band's rates and the layer's elements), a dwell, and
  rtw_core_scan_complete (DIG back, the notices, the filter).

  The worker runs StepScan with the wireless lock held; it returns the
  milliseconds to wait before the next step.
}
unit RealtekWirelessAc.Scan;

{$mode objfpc}
{$pointermath on}

interface

uses
  Wireless.Adapters,
  RealtekWirelessAc.Device;

const
  ScanContinues = 0;
  ScanEnded = 1;

{ rtw_core_scan_start and the first channel; False without memory. }
function StartScan(Device: PAcDevice; constref Request: TWirelessScanRequest): Boolean;
{ The next channel when the dwell is over: ScanEnded when every channel
  was visited (rtw_core_scan_complete done); Wait the milliseconds to the
  next step. }
function StepScan(Device: PAcDevice; out Wait: LongWord): Integer;
{ rtw_core_scan_complete now (a stop, a join). }
procedure FinishScan(Device: PAcDevice);
procedure FreeScan(Device: PAcDevice);

implementation

uses
  Kernel.Clock,
  RealtekWirelessAc.Registers,
  Memory.KernelHeap,
  Wireless.Frames,
  RealtekWirelessAc.FirmwareFile,
  RealtekWirelessAc.Commands,
  RealtekWirelessAc.Phy,
  RealtekWirelessAc.InitialGain,
  RealtekWirelessAc.Station,
  RealtekWirelessAc.Coexistence,
  RealtekWirelessAc.Channel,
  RealtekWirelessAc.Transmit,
  RealtekWirelessAc.PowerSave,
  RealtekWirelessAc.Flush;

const
  { mac80211's IEEE80211_PROBE_DELAY + IEEE80211_CHANNEL_TIME (HZ/33
    each) and IEEE80211_PASSIVE_CHANNEL_TIME (HZ/9). }
  DefaultActiveDwell = 60;
  DefaultPassiveDwell = 111;
  ProbeFrameBytes = 512;
  { ieee80211_scan_state_decision: at most HZ / 8 off the operating
    channel; ieee80211_scan_state_suspend: HZ / 5 back on it. }
  OffChannelLimit = 125;
  HomeDwell = 200;
  ScanSetChannel = 0;
  ScanSuspended = 1;
  Rates24: array[0..11] of Byte = ($02, $04, $0B, $16, $0C, $12, $18, $24, $30, $48, $60, $6C);
  Rates5: array[0..7] of Byte = ($0C, $12, $18, $24, $30, $48, $60, $6C);

type
  PScanState = ^TScanState;
  TScanState = record
    Request: TWirelessScanRequest;
    Next: Integer;
    DwellEnd: QWord;
    { The channel to come back to (an associated scan). }
    HomeFrequency, HomeCenter: LongWord;
    HomeWidth: Byte;
    { An associated scan (mac80211's offchannel PS and suspend). }
    Associated: Boolean;
    Phase: Integer;
    { local->leave_oper_channel_time (ns). }
    LeftHome: QWord;
    Sequence: Word;
    Frame: array[0..ProbeFrameBytes - 1] of Byte;
  end;

procedure SendProbe(Device: PAcDevice; State: PScanState; Ssid: PChar; SsidLength: Integer);
var
  FrameLength, Extra: Integer;
begin
  Extra := State^.Request.ProbeElementsLength;
  if Extra > ProbeFrameBytes - 64 then
    Extra := 0;
  if Device^.Band = 0 then
    FrameLength := BuildProbeRequest(@State^.Frame[0], Device^.Address, Ssid, SsidLength, @Rates24[0],
      Length(Rates24), @State^.Request.ProbeElements[0], Extra, State^.Sequence)
  else
    FrameLength := BuildProbeRequest(@State^.Frame[0], Device^.Address, Ssid, SsidLength, @Rates5[0],
      Length(Rates5), @State^.Request.ProbeElements[0], Extra, State^.Sequence);
  State^.Sequence := (State^.Sequence + 1) and $0FFF;
  if FrameLength > 0 then
    TransmitManagementFrame(Device, @State^.Frame[0], FrameLength);
end;

{ The scan's null frames (ieee80211_send_nullfunc), their TX reports
  counted. }
procedure SendNull(Device: PAcDevice; PowerSave: Boolean);
var
  Sequence: Byte;
begin
  TransmitNullFrame(Device, PowerSave, Sequence);
end;

function StartScan(Device: PAcDevice; constref Request: TWirelessScanRequest): Boolean;
var
  State: PScanState;
begin
  if Device^.ScanState = nil then
    Device^.ScanState := AllocateZeroedKernelMemory(SizeOf(TScanState));
  State := Device^.ScanState;
  if State = nil then
    Exit(False);
  State^.Request := Request;
  State^.Next := 0;
  State^.DwellEnd := 0;
  State^.HomeFrequency := Device^.Frequency;
  State^.HomeCenter := 0;
  State^.HomeWidth := Device^.Bandwidth;
  if Device^.CenterChannel > 14 then
    State^.HomeCenter := 5000 + LongWord(Device^.CenterChannel) * 5
  else if Device^.CenterChannel <> 0 then
    State^.HomeCenter := 2407 + LongWord(Device^.CenterChannel) * 5;
  { rtw_core_scan_start: out of LPS first. }
  LeaveLeisure(Device);
  CoexScanNotify(Device, CoexScanStart);
  if (Device^.FirmwareFeatures and FeatureNotifyScan) <> 0 then
    SendScanNotify(Device, True);
  Device^.Scanning := True;
  SetMaximumCoverage(Device);
  SetScanFilter(Device, True);
  { ieee80211_start_sw_scan: ieee80211_offchannel_stop_vifs (the access
    point told we sleep: no PS_NULLFUNC_STACK, so always), the queues
    flushed. }
  State^.Associated := Device^.Associated;
  State^.Phase := ScanSetChannel;
  State^.LeftHome := ClockNanoseconds;
  if State^.Associated then
  begin
    SendNull(Device, True);
    FlushTransmitQueues(Device);
  end;
  Device^.Traffic.ScanStepFrames := 0;
  Result := True;
end;

function ChannelTime(Passive: Boolean): LongWord;
begin
  if Passive then
    Result := DefaultPassiveDwell
  else
    Result := DefaultActiveDwell;
end;

{ ieee80211_scan_state_decision for the next channel: True to go home
  first (SCAN_SUSPEND). }
function GoHome(Device: PAcDevice; State: PScanState): Boolean;
var
  Pending: Boolean;
  Next: QWord;
begin
  Result := False;
  if not State^.Associated or not Device^.Associated then
    Exit;
  { qdisc_all_tx_empty: no data frames came while off the channel. }
  Pending := Device^.Traffic.ScanStepFrames <> 0;
  Device^.Traffic.ScanStepFrames := 0;
  Next := ClockNanoseconds + QWord(ChannelTime(State^.Request.Passive[State^.Next])) * 1000000;
  Result := Pending or (Next > State^.LeftHome + QWord(OffChannelLimit) * 1000000);
end;

function StepScan(Device: PAcDevice; out Wait: LongWord): Integer;
var
  State: PScanState;
  Now: QWord;
  Frequency: LongWord;
  Index: Integer;
  Passive: Boolean;
  Dwell: LongWord;
begin
  Wait := 0;
  State := Device^.ScanState;
  if (State = nil) or not Device^.Scanning then
    Exit(ScanEnded);
  Now := ClockNanoseconds;
  if Now < State^.DwellEnd then
  begin
    Wait := (State^.DwellEnd - Now) div 1000000 + 1;
    Exit(ScanContinues);
  end;
  if State^.Phase = ScanSuspended then
  begin
    { ieee80211_scan_state_resume: asleep again, the queues flushed. }
    State^.Phase := ScanSetChannel;
    SendNull(Device, True);
    FlushTransmitQueues(Device);
    State^.LeftHome := ClockNanoseconds;
    Device^.Traffic.ScanStepFrames := 0;
  end
  else if (State^.Next < State^.Request.ChannelCount) and GoHome(Device, State) then
  begin
    { ieee80211_scan_state_suspend: back on the operating channel,
      awake, for HZ / 5. }
    State^.Phase := ScanSuspended;
    TuneChannel(Device, State^.HomeFrequency, State^.HomeCenter, WidthMegahertz(State^.HomeWidth));
    SendNull(Device, False);
    State^.DwellEnd := ClockNanoseconds + QWord(HomeDwell) * 1000000;
    Wait := HomeDwell;
    Exit(ScanContinues);
  end;
  while State^.Next < State^.Request.ChannelCount do
  begin
    Frequency := State^.Request.Frequencies[State^.Next];
    Passive := State^.Request.Passive[State^.Next];
    Inc(State^.Next);
    if not TuneChannel(Device, Frequency, Frequency, 20) then
      Continue;
    if Passive then
    begin
      Dwell := State^.Request.PassiveDwell;
      if Dwell = 0 then
        Dwell := DefaultPassiveDwell;
    end
    else
    begin
      Dwell := State^.Request.ActiveDwell;
      if Dwell = 0 then
        Dwell := DefaultActiveDwell;
      if State^.Request.SsidCount = 0 then
        SendProbe(Device, State, nil, 0);
      for Index := 0 to State^.Request.SsidCount - 1 do
        SendProbe(Device, State, @State^.Request.Ssids[Index, 0], State^.Request.SsidLengths[Index]);
    end;
    State^.DwellEnd := ClockNanoseconds + QWord(Dwell) * 1000000;
    Wait := Dwell;
    Exit(ScanContinues);
  end;
  FinishScan(Device);
  Result := ScanEnded;
end;

procedure FinishScan(Device: PAcDevice);
var
  State: PScanState;
begin
  if not Device^.Scanning then
    Exit;
  State := Device^.ScanState;
  { rtw_core_scan_complete. }
  ResetInitialGain(Device);
  Device^.Scanning := False;
  if (Device^.FirmwareFeatures and FeatureNotifyScan) <> 0 then
    SendScanNotify(Device, False);
  SetScanFilter(Device, False);
  CoexScanNotify(Device, CoexScanFinish);
  { mac80211 goes back to the operating channel after a software scan,
    then ieee80211_offchannel_return: awake again. }
  if (State <> nil) and Device^.Associated and (State^.HomeFrequency <> 0) then
  begin
    TuneChannel(Device, State^.HomeFrequency, State^.HomeCenter, WidthMegahertz(State^.HomeWidth));
    if State^.Associated then
      SendNull(Device, False);
  end;
end;

procedure FreeScan(Device: PAcDevice);
begin
  if Device^.ScanState <> nil then
    FreeKernelMemory(Device^.ScanState);
  Device^.ScanState := nil;
end;

end.
