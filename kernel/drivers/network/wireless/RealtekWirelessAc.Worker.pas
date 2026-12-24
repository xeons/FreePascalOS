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
  check.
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
