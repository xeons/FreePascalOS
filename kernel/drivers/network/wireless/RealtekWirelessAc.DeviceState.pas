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
  The parts of one RTL8821CE's state that came with power save,
  coexistence with Bluetooth, aggregation, TX reports and recovery
  (rtw_lps_conf, the rest of rtw_coex_stat and rtw_coex_dm, the C2H
  queue, rtw_tx_report, rtw_traffic_stats), kept here so that
  RealtekWirelessAc.Device stays small. TAcDevice holds one of each.
}
unit RealtekWirelessAc.DeviceState;

{$mode objfpc}

interface

uses
  Kernel.SpinLock,
  RealtekWirelessAc.BluetoothInfo,
  RealtekWirelessAc.BlockAckFrames;

const
  { The C2H packets kept for the worker (rtwdev->c2h_queue): their
    count and the payload bytes each (the 8821C's are at most 20). }
  C2hQueueEntries = 32;
  C2hPayloadBytes = 40;
  { The BT MP info answer kept for rtw_coex_info_request. }
  CoexResponseBytes = 16;
  { TX reports waiting for the firmware (rtw_tx_report's queue). }
  TransmitReportSlots = 16;
  { TIDs. }
  AggregationTids = 8;

type
  { The driver's rtw_core_start (rtw_power_on and the rest) and
    rtw_core_stop, for IPS and recovery: the device is a PAcDevice. }
  TAcCoreStart = function(Device: Pointer): Boolean;
  TAcCoreStop = procedure(Device: Pointer);

  TAcC2hEntry = record
    Id: Byte;
    Length: Byte;
    Payload: array[0..C2hPayloadBytes - 1] of Byte;
  end;

  { rtwdev->c2h_queue: filled by the receive deferred call, emptied by
    the worker (rtw_c2h_work). }
  TAcC2hQueue = record
    Lock: TSpinLock;
    Head, Tail: LongWord;
    Dropped: LongWord;
    Entries: array[0..C2hQueueEntries - 1] of TAcC2hEntry;
  end;

  { rtw_lps_conf and the PS flags of rtwdev->flags. }
  TAcPowerSave = record
    { mac80211's ifmgd->powersave (the layer's SetPowerSave) and the
      port authorized: ieee80211_powersave_allowed gives vif->cfg.ps. }
    Wanted: Boolean;
    Authorized: Boolean;
    { rtwdev->ps_enabled (rtw_recalc_lps). }
    Enabled: Boolean;
    { Not IEEE80211_CONF_IDLE: a connection is being made or held. }
    Joined: Boolean;
    { RTW_FLAG_LEISURE_PS, RTW_FLAG_LEISURE_PS_DEEP, and IPS (the radio
      off while idle: RTW_FLAG_POWERON clear). }
    Leisure: Boolean;
    Deep: Boolean;
    Inactive: Boolean;
    { rtw_lps_conf. }
    Mode: Byte;
    State: Byte;
    AwakeInterval: Byte;
    Rlbm: Byte;
    SmartPs: Byte;
    PortId: Byte;
    DeepMode: Byte;
    { The firmware's C2H_WLAN_RFON (lps_leave_check's completion): a
      count the receive deferred call raises. }
    RfOnCount: Int64;
    { The watchdog's traffic decision (stats->ps_active... rtwdev's
      ps_active in rtw_watch_dog_work). }
    TrafficActive: Boolean;
    EnterCount, LeaveCount, DeepCount, InactiveCount: LongWord;
    LeaveFailures, AckFailures, PowerUpFailures: LongWord;
    { rtw88.noips / rtw88.nolps (boot options). }
    InactiveDisabled, LeisureDisabled: Boolean;
    CoreStart: TAcCoreStart;
    CoreStop: TAcCoreStop;
  end;

  { rtw_traffic_stats and the beacon counter of rtw_dm_info. }
  TAcTraffic = record
    TransmitUnicastBytes, ReceiveUnicastBytes: QWord;
    TransmitCount, ReceiveCount: LongWord;
    { The EWMA (RTW_TP_SHIFT) internal values and the throughputs in
      Mbps. }
    TransmitEwma, ReceiveEwma: LongWord;
    TransmitThroughput, ReceiveThroughput: LongWord;
    { dm_info->cur_pkt_count.num_bcn_pkt. }
    Beacons: LongWord;
    BeaconLosses: LongWord;
    { bss_conf.beacon_int (TU) and rtwdev->beacon_loss. }
    BeaconInterval: Word;
    BeaconLoss: Boolean;
    { Data frames handed over since the scan's last channel step (the
      scan's stand-in for qdisc_all_tx_empty). }
    ScanStepFrames: LongWord;
    { The link report's counts since its last line (the worker's, not
      rtw88's): unicast data frames sent and refused for a full ring,
      unicast data from the access point and how many of those were
      retransmissions (the retry bit), the beacons, the frames the
      reorder buffer dropped (old or duplicates), and the sequence
      numbers it gave up on (holes) when a held frame timed out or a
      block-ack request moved its window. }
    ReportTransmitFrames, ReportTransmitRefused: LongWord;
    ReportReceiveFrames, ReportReceiveRetries: LongWord;
    ReportBeacons, ReportWatchdogs: LongWord;
    ReorderDropped, ReorderTimeoutHoles, ReorderRequestHoles, ReorderRequests: LongWord;
  end;

  { The rest of rtw_coex_stat and rtw_coex_dm (what RealtekWirelessAc.
    Device's Coex fields do not hold). }
  TAcCoexState = record
    UnderLps, UnderIps, ForceLpsControl: Boolean;
    SlotToggle, SlotToggleChange: Boolean;
    ToggleInterval: Byte;
    ToggleParameters: array[0..5] of Byte;
    CckLock, CckLockPrevious, CckLockEver: Boolean;
    NoisyLevel: Byte;
    ThroughputDirection: Byte;
    BeaconInterval: Word;
    ReceiveRate, RtsReceiveRate: Byte;
    Freerun: Boolean;
    WifiPowerLevel: Byte;
    FirmwareDebugInfo, FirmwareDebugInfoPrevious: array[0..7] of Byte;
    PsTdmaParameters, FirmwareTdmaParameters: array[0..4] of Byte;
    WifiCounters: array[0..7] of LongWord;
    { The Bluetooth side as its BT info reports tell it. }
    Bluetooth: TAcBluetoothInfo;
    { The delayed works, as clock times (0: not queued). }
    ConnectingDue, DefreezeDue, WifiRemainDue, BluetoothRemainDue: QWord;
    RelinkDue, ReenableDue, MultiLinkRemainDue, CckLockDue: QWord;
    { rtw_coex_info_response's queue: one answer at a time. }
    ResponseReady: PtrUInt;
    Response: array[0..CoexResponseBytes - 1] of Byte;
  end;

  TAcTransmitReport = record
    InUse: Boolean;
    Sequence: Byte;
    Due: QWord;
  end;

  { rtw_tx_report. }
  TAcTransmitReports = record
    Lock: TSpinLock;
    Sequence: LongWord;
    Slots: array[0..TransmitReportSlots - 1] of TAcTransmitReport;
    Acked, Failed, Purged: LongWord;
    { The last reported frame (the scan's null frames wait on it). }
    LastSequence: Byte;
    LastAcked: Boolean;
    LastCount: LongWord;
    { The purge timer (mod_timer on each frame sent with a report). }
    PurgeDue: QWord;
  end;

  { The TX block-ack sessions (rtw_txq_check_agg, rtw_ops_ampdu_action,
    mac80211's agg-tx.c) and the RX ones (agg-rx.c with the reorder
    buffer of MediatekWireless.Reorder). }
  TAcAggregation = record
    Transmit: array[0..AggregationTids - 1] of TAcAggregationTid;
    { sta->ampdu_mlme.dialog_token_allocator. }
    NextToken: Byte;
    { The access point's QoS (sta->sta.wme), management frame protection
      (WLAN_STA_MFP) and port (WLAN_STA_AUTHORIZED). }
    PeerQos: Boolean;
    ManagementProtection: Boolean;
    { The receive side's state (RealtekWirelessAc.Aggregation). }
    Receive: Pointer;
  end;

  { rtw_fw_recovery and __fw_recovery_work. }
  TAcRecovery = record
    { The C2HCMD interrupt saw VAL_FW_TRIGGER. }
    Requested: PtrUInt;
    { The C2HCMD interrupt saw no trigger ("unhandled firmware c2h
      interrupt", logged by the worker). }
    Unhandled: PtrUInt;
    Restarting: Boolean;
    Count: LongWord;
    LastRestart: QWord;
  end;

implementation

end.
