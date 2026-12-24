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

  Translated in part from Linux's ath10k driver
  (drivers/net/wireless/ath/ath10k), licensed ISC:

  Copyright (c) 2005-2011 Atheros Communications Inc.
  Copyright (c) 2011-2017 Qualcomm Atheros, Inc.
  Copyright (c) 2018-2019, The Linux Foundation. All rights reserved.
  Copyright (c) Qualcomm Technologies, Inc. and/or its subsidiaries.

  Permission to use, copy, modify, and/or distribute this software for any
  purpose with or without fee is hereby granted, provided that the above
  copyright notice and this permission notice appear in all copies.

  THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES
  WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF
  MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR
  ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES
  WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN
  ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF
  OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.
}

{
  The WMI events of the station (wmi.c, wmi-tlv.c, mac.c): the scan's
  state machine (ath10k_wmi_event_scan and __ath10k_scan_finish),
  management frames (ath10k_wmi_event_mgmt_rx), the vdev and peer
  responses that complete a wait, beacon miss and its connection loss
  work (ath10k_mac_handle_beacon_miss, ATH10K_CONNECTION_LOSS_HZ), the
  peer kickout and the transmit pause (ath10k_wmi_tlv_event_tx_pause).
  Dispatch level, from the deferred service routine; what needs
  commands in answer (the scan timeout's abort) goes to the worker.
}
unit AtherosWireless.StationEvents;

{$mode objfpc}
{$pointermath on}

interface

uses
  AtherosWireless.Types;

const
  { ATH10K_CONNECTION_LOSS_HZ. }
  ConnectionLossMilliseconds = 3000;
  { The worker's jobs. }
  WorkScanTimeout = $01;
  WorkRfkill = $02;
  WorkScanNextBand = $04;
  WorkCrashed = $08;
  { ath10k_core_start_recovery without a crash (the receive ring lost
    its way); system resume's start (WoW off). }
  WorkRecovery = $10;
  WorkResume = $20;

procedure HandleStationEvent(Device: PAtherosDevice; Id: LongWord; Body: PByte; BodyLength: Integer);
{ __ath10k_scan_finish; the scan lock (PeerLock) not held. }
procedure FinishScan(Device: PAtherosDevice);
{ The connection loss timer's routine (ath10k_mac_vif_sta_connection_
  loss_work). }
procedure ConnectionLossRoutine(Context: Pointer);
{ The scan timer's routine: the abort is the worker's. }
procedure ScanTimeoutRoutine(Context: Pointer);
{ Marks work and wakes the worker; any level. }
procedure QueueAtherosWork(Device: PAtherosDevice; Work: PtrUInt);

implementation

uses
  AtherosWireless.Bytes,
  Runtime.Atomic,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.Events,
  Kernel.Timers,
  Wireless.Definitions,
  Wireless.Adapters,
  Wireless.Devices,
  AtherosWireless.WmiConstants,
  AtherosWireless.WmiEvents,
  AtherosWireless.WmiManagement,
  AtherosWireless.HttTransmit;

const
  { ATH10K_DEFAULT_NOISE_FLOOR, ATH10K_MAX_5G_CHAN. }
  DefaultNoiseFloor = -95;
  Maximum5GhzChannel = 173;
  CcmpMicBytes = 8;
  { The WMI_TLV_TX_PAUSE_ID_* Linux acts on (MCC, P2P_CLI_NOA, P2P_GO_PS,
    AP_PS, IBSS_PS) and the actions. }
  HandledPauseIds = [1, 4, 5, 7, 8];
  PauseStop = 0;
  PauseWake = 1;

procedure QueueAtherosWork(Device: PAtherosDevice; Work: PtrUInt);
begin
  if not Device^.WorkerStarted then
    Exit;
  AtomicOr(Device^.WorkPending, Work);
  SignalEvent(Device^.WorkEvent);
end;

{ __ath10k_scan_finish: a scan that was running is reported (aborted if
  it was being aborted); one still starting is not (StartScan's failure
  tells the layer, as hw_scan's return tells mac80211). }
procedure FinishScan(Device: PAtherosDevice);
var
  Aborted, Report, Finished: Boolean;
  PreviousLevel: TPriorityLevel;
begin
  Report := False;
  Aborted := False;
  Finished := False;
  PreviousLevel := AcquireSpinLock(Device^.ScanLock);
  case Device^.ScanState of
    ScanRunning, ScanAborting, ScanStarting:
      begin
        Report := Device^.ScanState <> ScanStarting;
        Aborted := Device^.ScanState = ScanAborting;
        Finished := True;
        Device^.ScanState := ScanIdle;
        Device^.ScanFrequency := 0;
      end;
  end;
  ReleaseSpinLock(Device^.ScanLock, PreviousLevel);
  if not Finished then
    Exit;
  CancelTimer(Device^.ScanTimer);
  { mac80211 scans one band at a time (no SINGLE_SCAN_ON_ALL_BANDS): the
    next band's scan is the worker's; the layer hears once all are
    done. }
  if Report and not Aborted and (Device^.ScanNextBand >= 0) then
    QueueAtherosWork(Device, WorkScanNextBand)
  else
  begin
    Device^.ScanNextBand := -1;
    if Report and (Device^.Wireless <> nil) then
      WirelessScanFinished(Device^.Wireless, Aborted);
  end;
  SignalEvent(Device^.ScanCompleted);
end;

{ ath10k_wmi_event_scan's per-type handlers. }
procedure HandleScanEvent(Device: PAtherosDevice; Body: PByte; BodyLength: Integer);
var
  Event: TWmiScanEventData;
  Finish, Started: Boolean;
  PreviousLevel: TPriorityLevel;
begin
  if ParseScanEvent(Body, BodyLength, Event) <> WmiEventOk then
    Exit;
  Finish := False;
  Started := False;
  PreviousLevel := AcquireSpinLock(Device^.ScanLock);
  case Event.EventType of
    ScanEventStarted:
      if Device^.ScanState = ScanStarting then
      begin
        Device^.ScanState := ScanRunning;
        Started := True;
      end;
    ScanEventStartFailed:
      if Device^.ScanState = ScanStarting then
      begin
        Started := True;
        Finish := True;
      end;
    ScanEventCompleted:
      Finish := Device^.ScanState in [ScanRunning, ScanAborting];
    ScanEventBssChannel:
      if Device^.ScanState in [ScanRunning, ScanAborting] then
        Device^.ScanFrequency := 0;
    ScanEventForeignChannel:
      if Device^.ScanState in [ScanRunning, ScanAborting] then
        Device^.ScanFrequency := Event.Frequency;
  end;
  ReleaseSpinLock(Device^.ScanLock, PreviousLevel);
  if Started then
    SignalEvent(Device^.ScanStarted);
  if Finish then
    FinishScan(Device);
end;

function IsRobustKind(Subtype: Byte): Boolean; inline;
begin
  Result := Subtype in [FrameAction, FrameDeauthentication, FrameDisassociation];
end;

procedure HandleManagementReceive(Device: PAtherosDevice; Body: PByte; BodyLength: Integer);
var
  Receive: TWmiManagementReceive;
  Info: TWirelessReceiveInfo;
  Frame: PByte;
  Band, Subtype: LongWord;
  Bssid: ^TWirelessAddress;
begin
  if ParseManagementReceive(Body, BodyLength, Receive) <> WmiEventOk then
    Exit;
  if (Receive.Status and (ReceiveStatusDecryptError or ReceiveStatusKeyCacheMiss or ReceiveStatusCrcError)) <> 0 then
    Exit;
  if (Receive.FrameLength < 24) or (Device^.Wireless = nil) then
    Exit;
  if (Receive.Channel >= 1) and (Receive.Channel <= 14) then
    Band := Band24Gigahertz
  else if (Receive.Channel >= 36) and (Receive.Channel <= Maximum5GhzChannel) then
    Band := Band5Gigahertz
  else
    Exit;
  FillChar(Info, SizeOf(Info), 0);
  Info.Frequency := ChannelToFrequency(Receive.Channel, Band);
  Info.SignalDbm := LongInt(Receive.Snr) + DefaultNoiseFloor;
  Info.Rate := Receive.Rate div 100;
  Frame := Receive.Frame;
  Subtype := Frame[0] and FrameSubtypeMask;
  if (Receive.Status and ReceiveStatusMicError) <> 0 then
    Info.Flags := Info.Flags or ReceiveDecryptFailed;
  { ath10k_wmi_rx_is_decrypted (sw_decrypt_mcast_mgmt is off for these
    chips). }
  if ((Frame[1] and $40) <> 0) and (Subtype <> FrameAuthentication) then
  begin
    Info.Flags := Info.Flags or ReceiveDecrypted;
    if not IsRobustKind(Subtype) then
      { IV and MIC stripped: the Protected bit goes. }
      Frame[1] := Frame[1] and not $40
    else
    begin
      { RX_FLAG_DECRYPTED alone: the CCMP header and the MIC are there
        for mac80211 to check the PN and strip. }
      Info.Flags := Info.Flags or ReceiveSecurityHeaderPresent or ReceiveMicPresent;
      Info.MicBytes := CcmpMicBytes;
    end;
  end;
  { ath10k_mac_handle_beacon: our access point's beacon ends the
    connection loss wait. }
  if (Subtype = FrameBeacon) and Device^.VdevUp then
  begin
    Bssid := Pointer(Frame + 16);
    if AddressesEqual(Bssid^, TWirelessAddress(Device^.Bssid)) and Device^.ConnectionLossPending then
    begin
      Device^.ConnectionLossPending := False;
      CancelTimer(Device^.ConnectionLossTimer);
    end;
  end;
  WirelessFrameReceived(Device^.Wireless, Frame, Receive.FrameLength, Info);
end;

procedure ConnectionLossRoutine(Context: Pointer);
var
  Device: PAtherosDevice;
begin
  Device := PAtherosDevice(Context);
  if not Device^.ConnectionLossPending then
    Exit;
  Device^.ConnectionLossPending := False;
  if Device^.VdevUp and (Device^.Wireless <> nil) then
    WirelessConnectionLost(Device^.Wireless);
end;

procedure ScanTimeoutRoutine(Context: Pointer);
begin
  QueueAtherosWork(PAtherosDevice(Context), WorkScanTimeout);
end;

{ ath10k_wmi_event_roam: beacon miss only (the others Linux ignores). }
procedure HandleRoam(Device: PAtherosDevice; Body: PByte; BodyLength: Integer);
var
  Roam: TWmiRoamEventData;
begin
  if ParseRoamEvent(Body, BodyLength, Roam) <> WmiEventOk then
    Exit;
  if (Roam.Reason <> RoamReasonBeaconMiss) or (Roam.VdevId <> Device^.VdevId) or not Device^.VdevUp then
    Exit;
  { ieee80211_beacon_loss: the layer probes on its own once the
    connection loss comes; the work waits 3 s for a beacon first. }
  Device^.ConnectionLossPending := True;
  SetTimer(Device^.ConnectionLossTimer, ConnectionLossMilliseconds, Device^.ConnectionLossCall);
end;

{ ath10k_mac_vif_tx_lock and _unlock for the station's vdev. }
procedure HandleTransmitPause(Device: PAtherosDevice; Body: PByte; BodyLength: Integer);
var
  Value: PByte;
  ValueLength: Integer;
  PauseId, Action, VdevMap: LongWord;
  Wake: Boolean;
begin
  if not FindTlv(Body, BodyLength, TagTransmitPauseEvent, Value, ValueLength) or (ValueLength < 20) then
    Exit;
  PauseId := ReadLe32At(Value);
  Action := ReadLe32At(Value + 4);
  VdevMap := ReadLe32At(Value + 8);
  if (PauseId > 8) or not (Byte(PauseId) in HandledPauseIds) then
    Exit;
  if (Device^.VdevId > 31) or ((VdevMap and (LongWord(1) shl Device^.VdevId)) = 0) then
    Exit;
  Wake := False;
  case Action of
    PauseStop:
      Device^.TransmitPaused := Device^.TransmitPaused or (LongWord(1) shl PauseId);
    PauseWake:
      begin
        Device^.TransmitPaused := Device^.TransmitPaused and not (LongWord(1) shl PauseId);
        Wake := Device^.TransmitPaused = 0;
      end;
  end;
  if Wake and (Device^.Wireless <> nil) then
    WirelessTransmitReady(Device^.Wireless);
end;

{ ath10k_wmi_tlv_event_rfkill_state_change: the switch on GPIO 16; the
  worker gives the firmware the radio's new state
  (ath10k_mac_rfkill_enable_radio). }
procedure HandleRfkill(Device: PAtherosDevice; Body: PByte; BodyLength: Integer);
var
  Value: PByte;
  ValueLength: Integer;
  RadioOn: Boolean;
begin
  if not FindTlv(Body, BodyLength, TagRfkillEvent, Value, ValueLength) or (ValueLength < 12) then
    Exit;
  RadioOn := ReadLe32At(Value + 8) = RfkillRadioStateOn;
  Device^.HardwareRadioOn := RadioOn;
  QueueAtherosWork(Device, WorkRfkill);
  if Device^.Wireless <> nil then
    WirelessRadioChanged(Device^.Wireless, not RadioOn);
end;

{ wmi_process_mgmt_tx_comp for each report (status 0: acknowledged).
  The bundle's status is its status array (Linux reads the descriptor
  ids twice there). }
procedure CompleteManagement(Device: PAtherosDevice; const Completions: TWmiManagementCompletions);
var
  Index: Integer;
begin
  for Index := 0 to Completions.Count - 1 do
    CompleteTransmit(Device, Completions.DescriptorIds[Index], Completions.Statuses[Index] = 0);
end;

procedure HandleStationEvent(Device: PAtherosDevice; Id: LongWord; Body: PByte; BodyLength: Integer);
var
  Response: TWmiVdevStartResponse;
  Address: TWmiAddressBytes;
  Completions: TWmiManagementCompletions;
begin
  case Id of
    WmiManagementTransmitCompletionEvent:
      if ParseManagementCompletion(Body, BodyLength, Completions) then
        CompleteManagement(Device, Completions);
    WmiManagementTransmitBundleEvent:
      if ParseManagementBundle(Body, BodyLength, Completions) then
        CompleteManagement(Device, Completions);
    WmiScanEvent:
      HandleScanEvent(Device, Body, BodyLength);
    WmiManagementReceiveEvent:
      HandleManagementReceive(Device, Body, BodyLength);
    WmiVdevStartResponseEvent:
      begin
        { ath10k_wmi_event_vdev_start_resp. }
        Device^.VdevStartStatus := 0;
        if ParseVdevStartResponse(Body, BodyLength, Response) <> WmiEventOk then
          Device^.VdevStartStatus := WmiEventProtocol
        else if Response.Status <> 0 then
          Device^.VdevStartStatus := WmiEventInvalid;
        SignalEvent(Device^.VdevSetupDone);
      end;
    WmiVdevStoppedEvent:
      SignalEvent(Device^.VdevSetupDone);
    WmiVdevDeleteResponseEvent:
      SignalEvent(Device^.VdevDeleteDone);
    WmiPeerDeleteResponseEvent:
      SignalEvent(Device^.PeerDeleteDone);
    WmiPeerStaKickoutEvent:
      { ieee80211_report_low_ack: a CQM packet loss report a station's
        supplicant does not act on. }
      if ParsePeerKickout(Body, BodyLength, Address) = WmiEventOk then
        Inc(Device^.Kickouts);
    WmiRoamEvent:
      HandleRoam(Device, Body, BodyLength);
    WmiTransmitPauseEvent:
      HandleTransmitPause(Device, Body, BodyLength);
    WmiRfkillStateChangeEvent:
      HandleRfkill(Device, Body, BodyLength);
  end;
end;

end.
