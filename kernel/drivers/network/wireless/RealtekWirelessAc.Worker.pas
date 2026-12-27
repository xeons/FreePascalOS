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
  The RTL8821CE's worker thread: what rtw88 runs on mac80211's
  workqueue - the software scan's steps (mac80211's scan_work), the C2H
  queue (rtw_c2h_work), the coexistence's delayed works, the TX report
  purge timer, the block-ack sessions, the firmware recovery - and the
  2 s watchdog (rtw_watch_dog_work): the busy traffic flag, the
  throughput, LPS left for the dynamic mechanism and entered again when
  the link is quiet, the coexistence's status check, the beacon loss
  check; and, while associated, a link report of its own (not rtw88's)
  every 10 s when the link carries traffic, every 60 s when it does not:
  the firmware's TX rate, the last RX rate, the RSSI, the frames sent
  and refused, received and retransmitted, the reorder buffer's holes,
  the beacons, the throughput, LPS and the coexistence's table and
  TDMA.
}
unit RealtekWirelessAc.Worker;

{$mode objfpc}

interface

uses
  RealtekWirelessAc.Link;

{ The thread's routine; Context is the PAcLink. }
procedure RunWorker(Context: Pointer);

implementation

uses
  Runtime.Atomic,
  Kernel.Events,
  Kernel.Mutex,
  Kernel.Clock,
  Kernel.LedgerOwners,
  Wireless.Devices,
  Debug.Output,
  RealtekWirelessAc.Device,
  RealtekWirelessAc.RateSelection,
  RealtekWirelessAc.Phy,
  RealtekWirelessAc.InitialGain,
  RealtekWirelessAc.PowerTracking,
  RealtekWirelessAc.Station,
  RealtekWirelessAc.Coexistence,
  RealtekWirelessAc.PowerSave,
  RealtekWirelessAc.C2hEvents,
  RealtekWirelessAc.TransmitReport,
  RealtekWirelessAc.Aggregation,
  RealtekWirelessAc.Recovery,
  RealtekWirelessAc.Scan;

const
  WatchdogNanoseconds = 2000 * 1000000;
  { rtw_watch_dog_work's busy traffic threshold and RTW_LPS_THRESHOLD. }
  BusyFrames = 100;
  LeisureThreshold = 50;
  { RTW_TP_SHIFT: bytes per 2 s to Mbps. }
  ThroughputShift = 18;
  { DECLARE_EWMA(tp, 10, 2). }
  EwmaPrecision = 10;
  EwmaWeightShift = 1;
  { 2000000 / 1024: the watchdog's period in TU. }
  WatchdogTimeUnits = 1953;
  { The link report: every ReportBusyWatchdogs runs (10 s) when more
    than LeisureThreshold frames went each way per run on average,
    every ReportQuietWatchdogs (60 s) otherwise. }
  ReportBusyWatchdogs = 5;
  ReportQuietWatchdogs = 30;

{ ewma_tp_add, then ewma_tp_read. }
function AddAverage(var Internal: LongWord; Value: LongWord): LongWord;
begin
  if Internal <> 0 then
    Internal := ((Internal shl EwmaWeightShift) - Internal + (Value shl EwmaPrecision)) shr EwmaWeightShift
  else
    Internal := Value shl EwmaPrecision;
  Result := Internal shr EwmaPrecision;
end;

{ rtw_sw_beacon_loss_check (no FW_FEATURE_BCN_FILTER in this firmware). }
procedure CheckBeaconLoss(Device: PAcDevice; Received: LongWord);
var
  Expected: LongWord;
  Lost: Boolean;
begin
  if not Device^.Associated or (Device^.Traffic.BeaconInterval = 0) then
  begin
    Device^.Traffic.BeaconLoss := False;
    Exit;
  end;
  Expected := (WatchdogTimeUnits + Device^.Traffic.BeaconInterval - 1) div Device^.Traffic.BeaconInterval;
  Lost := Received < Expected div 2;
  if Lost and not Device^.Traffic.BeaconLoss then
  begin
    Inc(Device^.Traffic.BeaconLosses);
    if Device^.Traffic.BeaconLosses <= 3 then
    begin
      Say(Device, 'beacon loss: ');
      DebugWriteDecimal(Received);
      DebugWrite(' of ');
      DebugWriteDecimal(Expected);
      DebugWrite(' beacons in 2 s; LPS held off');
      SayEnd;
    end;
  end;
  Device^.Traffic.BeaconLoss := Lost;
end;

{ A rate in 100 kbit/s as "65.0". }
procedure WriteRate(Rate: LongWord);
begin
  DebugWriteDecimal(Rate div 10);
  DebugWrite('.');
  DebugWriteDecimal(Rate mod 10);
end;

procedure ClearReport(Device: PAcDevice);
begin
  with Device^.Traffic do
  begin
    ReportTransmitFrames := 0;
    ReportTransmitRefused := 0;
    ReportReceiveFrames := 0;
    ReportReceiveRetries := 0;
    ReportBeacons := 0;
    ReportWatchdogs := 0;
    ReorderDropped := 0;
    ReorderTimeoutHoles := 0;
    ReorderRequestHoles := 0;
    ReorderRequests := 0;
  end;
end;

{ The link report (once a watchdog run is done). Every value is read
  before the line is begun. }
procedure ReportLink(Device: PAcDevice; Received: LongWord);
var
  Frames, Expected, TransmitBitrate: LongWord;
  TransmitFrames, Refused, ReceiveFrames, Retries, Beacons, Runs: LongWord;
  Dropped, TimeoutHoles, RequestHoles, Requests: LongWord;
  ReceiveBitrate, TransmitMbps, ReceiveMbps: LongWord;
  Rssi, Rate, Table, Tdma: Byte;
  Reported, Leisure, BluetoothOff: Boolean;
begin
  if not Device^.Associated or not Device^.StationAdded then
  begin
    ClearReport(Device);
    Exit;
  end;
  Inc(Device^.Traffic.ReportBeacons, Received);
  Inc(Device^.Traffic.ReportWatchdogs);
  Runs := Device^.Traffic.ReportWatchdogs;
  Frames := Device^.Traffic.ReportTransmitFrames + Device^.Traffic.ReportReceiveFrames;
  if Runs < ReportBusyWatchdogs then
    Exit;
  if (Runs < ReportQuietWatchdogs) and (Frames <= Runs * LeisureThreshold) then
    Exit;
  { No with: its fields (Beacons among them) would hide the locals. }
  TransmitFrames := Device^.Traffic.ReportTransmitFrames;
  Refused := Device^.Traffic.ReportTransmitRefused;
  ReceiveFrames := Device^.Traffic.ReportReceiveFrames;
  Retries := Device^.Traffic.ReportReceiveRetries;
  Beacons := Device^.Traffic.ReportBeacons;
  Dropped := Device^.Traffic.ReorderDropped;
  TimeoutHoles := Device^.Traffic.ReorderTimeoutHoles;
  RequestHoles := Device^.Traffic.ReorderRequestHoles;
  Requests := Device^.Traffic.ReorderRequests;
  TransmitMbps := Device^.Traffic.TransmitThroughput;
  ReceiveMbps := Device^.Traffic.ReceiveThroughput;
  if Device^.Traffic.BeaconInterval <> 0 then
    Expected := Runs * ((WatchdogTimeUnits + Device^.Traffic.BeaconInterval - 1) div Device^.Traffic.BeaconInterval)
  else
    Expected := 0;
  ClearReport(Device);
  Reported := Device^.RateReported;
  Rate := Device^.ReportedRate;
  TransmitBitrate := 0;
  if Reported then
    TransmitBitrate := DescriptorRateBitrate(Rate, Device^.ReportedBandwidth, Device^.ReportedShortGi);
  ReceiveBitrate := Device^.LastReceiveRate;
  Rssi := Device^.StationRssiAverage shr 10;
  Leisure := Device^.PowerSave.Leisure;
  Table := Device^.CoexTable;
  Tdma := Device^.CoexTdma;
  BluetoothOff := Device^.CoexBluetoothDisabled;
  Say(Device, 'link: TX ');
  if Reported then
  begin
    WriteRate(TransmitBitrate);
    DebugWrite(' Mbit/s (rate 0x');
    DebugWriteHex(Rate, 2);
    DebugWrite(')');
  end
  else
    DebugWrite('rate not reported yet');
  DebugWrite(', RX ');
  WriteRate(ReceiveBitrate);
  DebugWrite(' Mbit/s, RSSI ');
  DebugWriteDecimal(Rssi);
  DebugWrite('; ');
  DebugWriteDecimal(Runs * 2);
  DebugWrite(' s: TX ');
  DebugWriteDecimal(TransmitFrames);
  DebugWrite(' frames (');
  DebugWriteDecimal(Refused);
  DebugWrite(' ring full), RX ');
  DebugWriteDecimal(ReceiveFrames);
  DebugWrite(' (');
  DebugWriteDecimal(Retries);
  DebugWrite(' retransmitted), reorder: ');
  DebugWriteDecimal(TimeoutHoles);
  DebugWrite(' lost by timeout, ');
  DebugWriteDecimal(RequestHoles);
  DebugWrite(' by ');
  DebugWriteDecimal(Requests);
  DebugWrite(' BARs, ');
  DebugWriteDecimal(Dropped);
  DebugWrite(' dropped; beacons ');
  DebugWriteDecimal(Beacons);
  DebugWrite(' of ');
  DebugWriteDecimal(Expected);
  DebugWrite('; ');
  DebugWriteDecimal(ReceiveMbps);
  DebugWrite('/');
  DebugWriteDecimal(TransmitMbps);
  DebugWrite(' Mbit/s RX/TX; LPS ');
  if Leisure then
    DebugWrite('on')
  else
    DebugWrite('off');
  DebugWrite('; coex table ');
  DebugWriteDecimal(Table);
  DebugWrite(' TDMA ');
  DebugWriteDecimal(Tdma);
  if BluetoothOff then
    DebugWrite(', Bluetooth off')
  else
    DebugWrite(', Bluetooth on');
  SayEnd;
end;

{ rtw_watch_dog_work. }
procedure Watchdog(Device: PAcDevice);
var
  BusyBefore, LinkActive: Boolean;
  Received: LongWord;
begin
  if not Device^.Running then
    Exit;
  Received := Device^.Traffic.Beacons;
  BusyBefore := Device^.CoexBusyTraffic;
  Device^.CoexBusyTraffic := (Device^.Traffic.TransmitCount > BusyFrames) or
    (Device^.Traffic.ReceiveCount > BusyFrames);
  if BusyBefore <> Device^.CoexBusyTraffic then
    CoexStatusChangeNotify(Device);
  LinkActive := (Device^.Traffic.TransmitCount > LeisureThreshold) or
    (Device^.Traffic.ReceiveCount > LeisureThreshold);
  with Device^.Traffic do
  begin
    TransmitThroughput := AddAverage(TransmitEwma, LongWord(TransmitUnicastBytes shr ThroughputShift));
    ReceiveThroughput := AddAverage(ReceiveEwma, LongWord(ReceiveUnicastBytes shr ThroughputShift));
    TransmitUnicastBytes := 0;
    ReceiveUnicastBytes := 0;
    TransmitCount := 0;
    ReceiveCount := 0;
  end;
  if Device^.Scanning then
    Exit;
  { Make sure BB/RF is working for the dynamic mechanism. }
  LeaveLeisure(Device);
  CoexStatusCheck(Device);
  { rtw_phy_dynamic_mechanism: the statistics, DIG, CCK PD, RA, power
    tracking; the packet counts start again. }
  TrackStation(Device);
  TrackPhy(Device, Device^.Associated);
  TrackCckPd(Device, Device^.Associated);
  TrackStationRates(Device);
  TrackPower(Device);
  Device^.Traffic.Beacons := 0;
  CheckBeaconLoss(Device, Received);
  if Device^.PowerSave.Enabled and Device^.Associated and not LinkActive and not Device^.Traffic.BeaconLoss then
    EnterLeisure(Device);
  Inc(Device^.WatchdogCount);
  ReportLink(Device, Received);
end;

procedure RunWorker(Context: Pointer);
var
  Link: PAcLink;
  Device: PAcDevice;
  LastWatchdog: QWord;
  Wait: LongWord;
begin
  Link := PAcLink(Context);
  Device := Link^.Device;
  LastWatchdog := ClockNanoseconds;
  Wait := 20;
  repeat
    WaitForEventWithOptions(Link^.WorkEvent, Wait, False);
    if Link^.Stopping then
      Break;
    AtomicExchange(Link^.WorkPending, 0);
    Wait := 20;
    AcquireMutex(WirelessLock);
    RunRecovery(Device, Link^.Wireless);
    HandleQueuedC2h(Device);
    CoexRunWorks(Device);
    PurgeTransmitReports(Device);
    RunAggregationWork(Device);
    { WorkScan only wakes the worker for the first channel. }
    if Device^.Scanning and (StepScan(Device, Wait) = ScanEnded) then
    begin
      WirelessScanFinished(Link^.Wireless, False);
      { ieee80211_recalc_idle after the scan. }
      if not Device^.PowerSave.Joined then
        EnterInactive(Device);
      Wait := 20;
    end;
    if Wait = 0 then
      Wait := 1;
    if ClockNanoseconds - LastWatchdog >= WatchdogNanoseconds then
    begin
      LastWatchdog := ClockNanoseconds;
      Watchdog(Device);
    end;
    ReleaseMutex(WirelessLock);
  until Link^.Stopping;
  { The driver's stop waits for this: the thread leaves its node first. }
  EnterLedgerOwner(LedgerOwnerKernel);
  SignalEvent(Link^.WorkerEnded);
end;

end.
