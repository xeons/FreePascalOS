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
  The RTL8821CE as a wlan adapter of the 802.11 layer (Wireless.Adapters):
  its capabilities (rtw88's bands and rates, rtw_init_ht_cap and
  rtw_init_vht_cap for one stream), the driver routines in the order
  mac80211 calls rtw88's ops - the software scan, joining (the channel,
  the BSSID, the EDCA defaults, mgd_prepare_tx), the association
  (rtw_sta_add, BSS_CHANGED_ASSOC with the reserved pages, the WMM
  parameters), frames out, CCMP keys in the security CAM, power save
  (LPS when allowed, IPS while idle: IEEE80211_CONF_IDLE) - with
  rtw_leave_lps_deep first as each op does. The receive side is
  RealtekWirelessAc.ReceivePath's, the worker RealtekWirelessAc.Worker's.
}
unit RealtekWirelessAc.WlanAdapter;

{$mode objfpc}
{$pointermath on}

interface

uses
  RealtekWirelessAc.Device;

{ Registers the wlan adapter (passive level, after power on); False on
  failure. }
function RegisterAcAdapter(Device: PAcDevice; Description: PChar): Boolean;
{ The driver's stop, first (rtw_unregister_hw: ieee80211_unregister_hw):
  the adapter leaves the 802.11 layer, then the worker ends. False if
  the worker did not end in time. }
function StopAcAdapter(Device: PAcDevice): Boolean;
{ The driver's removal, after the hardware's stop: the link, its
  transmit slot and the receive aggregation state freed. }
procedure FreeAcAdapter(Device: PAcDevice);

implementation

uses
  Abi.SystemCalls,
  IntelWireless.Bytes,
  Kernel.PriorityLevel,
  Memory.KernelHeap,
  Kernel.SpinLock,
  Kernel.Events,
  Kernel.Threads,
  Processes.Thread,
  Wireless.Definitions,
  Wireless.Adapters,
  Wireless.Devices,
  Wireless.AdapterRemoval,
  Debug.Output,
  RealtekWirelessAc.Registers,
  RealtekWirelessAc.Descriptors,
  RealtekWirelessAc.RateSelection,
  RealtekWirelessAc.Station,
  RealtekWirelessAc.Coexistence,
  RealtekWirelessAc.Channel,
  RealtekWirelessAc.Transmit,
  RealtekWirelessAc.Scan,
  RealtekWirelessAc.Capabilities,
  RealtekWirelessAc.PowerSave,
  RealtekWirelessAc.ReservedPages,
  RealtekWirelessAc.Aggregation,
  RealtekWirelessAc.C2hEvents,
  RealtekWirelessAc.Link,
  RealtekWirelessAc.ReceivePath,
  RealtekWirelessAc.Worker;

const
  WorkerPriority = 12;
  WorkerStackBytes = 64 * 1024;

procedure TransmitSpaceFreed(Device: PAcDevice);
begin
  if (CurrentLink <> nil) and (CurrentLink^.Wireless <> nil) then
    WirelessTransmitReady(CurrentLink^.Wireless);
end;

{ ieee80211_recalc_idle: IEEE80211_CONF_IDLE when nothing is going on
  (rtw_ops_config enters IPS unless scanning). }
procedure RecalculateIdle(Device: PAcDevice);
begin
  if not Device^.PowerSave.Joined and not Device^.Scanning then
    EnterInactive(Device);
end;

{ --- Frames out, keys ---------------------------------------------------- }

function TransmitManagement(Context: Pointer; Frame: PByte; Length: Integer): Boolean;
begin
  Result := TransmitManagementFrame(PAcLink(Context)^.Device, Frame, Length);
end;

function TransmitData(Context: Pointer; Frame: PByte; Length: Integer; Flags: LongWord): Boolean;
begin
  Result := TransmitDataFrame(PAcLink(Context)^.Device, Frame, Length, (Flags and TransmitNoEncryption) = 0);
end;

function SetKey(Context: Pointer; const Key: TWirelessKey): Boolean;
var
  Device: PAcDevice;
  Previous: TPriorityLevel;
begin
  Device := PAcLink(Context)^.Device;
  { The IGTK and BIGTK stay with the layer (rtw88 leaves BIP to
    mac80211's software). }
  if (Key.Kind <> 1) and (Key.Kind <> 2) then
    Exit(True);
  { CCMP only (rtw_ops_set_key: GCMP and CCMP-256 are EOPNOTSUPP). }
  if (Key.Cipher <> WirelessCipherCcmp128) or (Key.KeyIndex > 3) then
    Exit(False);
  LeaveDeep(Device);
  Result := WriteKey(Device, Key.Kind = 1, Key.KeyIndex, Key.Address, @Key.Key[0]);
  if Result and (Key.Kind = 1) then
  begin
    Previous := AcquireSpinLock(Device^.TransmitLock);
    Device^.PairwiseKeyInstalled := True;
    Device^.PairwiseKeyIndex := Key.KeyIndex;
    Device^.TransmitPacketNumber := 0;
    ReleaseSpinLock(Device^.TransmitLock, Previous);
  end;
end;

procedure RemoveKeys(Context: Pointer);
var
  Device: PAcDevice;
  Previous: TPriorityLevel;
begin
  Device := PAcLink(Context)^.Device;
  Previous := AcquireSpinLock(Device^.TransmitLock);
  Device^.PairwiseKeyInstalled := False;
  ReleaseSpinLock(Device^.TransmitLock, Previous);
  LeaveDeep(Device);
  if Device^.PoweredOn then
    ClearKeys(Device)
  else
    Device^.SecurityCamUsed := 0;
end;

{ --- Scans, joins ------------------------------------------------------------ }

function StartScanRoutine(Context: Pointer; const Request: TWirelessScanRequest): Boolean;
var
  Link: PAcLink;
begin
  Link := PAcLink(Context);
  if Link^.Device^.Scanning or Link^.Device^.Recovery.Restarting then
    Exit(False);
  LeaveDeep(Link^.Device);
  { Out of IDLE for the scan. }
  if not LeaveInactive(Link^.Device) then
    Exit(False);
  Result := StartScan(Link^.Device, Request);
  if Result then
    QueueWork(Link, WorkScan)
  else
    RecalculateIdle(Link^.Device);
end;

procedure StopScanRoutine(Context: Pointer);
var
  Link: PAcLink;
begin
  Link := PAcLink(Context);
  if not Link^.Device^.Scanning then
    Exit;
  FinishScan(Link^.Device);
  WirelessScanFinished(Link^.Wireless, True);
  RecalculateIdle(Link^.Device);
end;

procedure SetEdca(Device: PAcDevice; Elements: PByte; Length: Integer; Capability: Word; SupportedRates: LongWord);
var
  Parameters: TEdcaSet;
begin
  { ieee80211_set_wmm_default: 11b timing on 2.4 GHz without OFDM. }
  DefaultEdca((Device^.Band = 0) and ((SupportedRates and $FF0) = 0), Parameters);
  ParseWmmParameters(Elements, Length, Parameters);
  ConfigureEdca(Device, Parameters, (Device^.Band = 1) or ((Capability and CapabilityShortSlotTime) <> 0));
end;

function JoinNetwork(Context: Pointer; const Join: TWirelessJoin): Boolean;
var
  Link: PAcLink;
  Device: PAcDevice;
begin
  Link := PAcLink(Context);
  Device := Link^.Device;
  if Device^.Recovery.Restarting then
    Exit(False);
  if Device^.Scanning then
    StopScanRoutine(Context);
  Device^.PowerSave.Joined := True;
  LeaveDeep(Device);
  if not LeaveInactive(Device) then
  begin
    Device^.PowerSave.Joined := False;
    Exit(False);
  end;
  if not TuneChannel(Device, Join.Frequency, Join.OperatingCenter, Join.OperatingWidth) then
    if not TuneChannel(Device, Join.Frequency, Join.Frequency, 20) then
    begin
      Device^.PowerSave.Joined := False;
      RecalculateIdle(Device);
      Exit(False);
    end;
  Device^.BasicRates := Join.BasicRates;
  SetBssid(Device, Join.Bssid);
  SetEdca(Device, nil, 0, Join.Capability, Join.SupportedRates);
  { mgd_prepare_tx before the authentication. }
  PrepareTransmit(Device);
  Result := True;
end;

procedure Leave(Context: Pointer);
const
  NoAddress: array[0..5] of Byte = (0, 0, 0, 0, 0, 0);
var
  Device: PAcDevice;
begin
  Device := PAcLink(Context)^.Device;
  LeaveDeep(Device);
  if Device^.Associated then
  begin
    { BSS_CHANGED_ASSOC off: rtw_leave_lps. }
    LeaveLeisure(Device);
    Device^.Associated := False;
    RecalculateLeisure(Device);
    EndAggregationSessions(Device);
    if Device^.PoweredOn then
    begin
      SetAssociated(Device, False, 0);
      CoexMediaStatusNotify(Device, CoexMediaDisconnect);
    end;
    RemoveStation(Device);
  end;
  RemoveKeys(Context);
  if Device^.PoweredOn then
    SetBssid(Device, NoAddress);
  Device^.BasicRates := 0;
  Device^.PowerSave.Authorized := False;
  Device^.Traffic.BeaconInterval := 0;
  Device^.PowerSave.Joined := False;
  RecalculateIdle(Device);
end;

function Associated(Context: Pointer; const Association: TWirelessAssociation): Boolean;
var
  Device: PAcDevice;
  Peer: TPeerCapabilities;
  Width40: Boolean;
begin
  Device := PAcLink(Context)^.Device;
  LeaveDeep(Device);
  if (ChannelWidthOf(Association.ChannelWidth) <> Device^.Bandwidth) or
    (Association.Frequency <> Device^.Frequency) then
    TuneChannel(Device, Association.Frequency, Association.CenterFrequency, Association.ChannelWidth);
  Width40 := (Device^.HardwareCapabilityBandwidth and (1 shl RtwChannelWidth40)) <> 0;
  ParsePeerCapabilities(Association.ResponseElements, Association.ResponseElementsLength, Width40, Peer);
  if not Peer.HasHt then
    ParsePeerCapabilities(Association.BssElements, Association.BssElementsLength, Width40, Peer);
  if not Association.UseHt then
    Peer.HasHt := False;
  if not Association.UseHt or not Association.UseVht then
    Peer.HasVht := False;
  Device^.Aggregation.PeerQos := Association.UseQos;
  Device^.Aggregation.ManagementProtection := Association.UseManagementProtection;
  { BSS_CHANGED_BEACON_INT: coex_stat->wl_beacon_interval; the beacon
    loss check's bss_conf.beacon_int. }
  Device^.Coex.BeaconInterval := Association.BeaconInterval;
  Device^.Traffic.BeaconInterval := Association.BeaconInterval;
  Device^.Traffic.BeaconLoss := False;
  { rtw_sta_add (AUTH to ASSOC), then BSS_CHANGED_ASSOC. }
  AddStation(Device, Peer, Association.SupportedRates, Device^.Bandwidth);
  Device^.Associated := True;
  CoexConnectNotify(Device, CoexAssociateFinish);
  DownloadStationReservedPages(Device);
  { rtw_fw_default_port leaves LPS first. }
  LeaveLeisure(Device);
  SetAssociated(Device, True, Association.AssociationId);
  CoexMediaStatusNotify(Device, CoexMediaConnect);
  if Association.UseQos then
    SetEdca(Device, Association.ResponseElements, Association.ResponseElementsLength, Association.Capability,
      Association.SupportedRates)
  else
    SetEdca(Device, nil, 0, Association.Capability, Association.SupportedRates);
  { BSS_CHANGED_PS. }
  RecalculateLeisure(Device);
  Say(Device, 'associated, AID ');
  DebugWriteDecimal(Association.AssociationId);
  DebugWrite(', channel ');
  DebugWriteDecimal(Device^.Channel);
  DebugWrite(' at ');
  DebugWriteDecimal(WidthMegahertz(Device^.Bandwidth));
  DebugWrite(' MHz, rate ID ');
  DebugWriteDecimal(Device^.StationRateId);
  DebugWrite(', mask 0x');
  DebugWriteHex(LongWord(Device^.StationRateMask), 8);
  DebugWrite(', data rate 0x');
  DebugWriteHex(Device^.StationDataRate, 2);
  SayEnd;
  Result := True;
end;

procedure PortAuthorized(Context: Pointer; Authorized: Boolean);
var
  Device: PAcDevice;
begin
  Device := PAcLink(Context)^.Device;
  { ieee80211_powersave_allowed needs the port authorized. }
  Device^.PowerSave.Authorized := Authorized;
  RecalculateLeisure(Device);
end;

function SetRadio(Context: Pointer; Enabled: Boolean): Boolean;
var
  Device: PAcDevice;
begin
  Device := PAcLink(Context)^.Device;
  { rtw_ops_stop: rtw_core_stop; the next scan or join starts it. }
  if not Enabled and not Device^.PowerSave.Joined and not Device^.Scanning then
  begin
    LeaveDeep(Device);
    ForceInactive(Device);
  end;
  Result := Enabled;
end;

procedure SetPowerSave(Context: Pointer; Enabled: Boolean);
var
  Device: PAcDevice;
begin
  Device := PAcLink(Context)^.Device;
  { ifmgd->powersave. }
  Device^.PowerSave.Wanted := Enabled;
  RecalculateLeisure(Device);
end;

procedure GetLinkInfo(Context: Pointer; out Info: TWirelessLinkInfo);
var
  Device: PAcDevice;
begin
  Device := PAcLink(Context)^.Device;
  Info.SignalDbm := Device^.LastSignal;
  { rtw_ops_sta_statistics: the firmware's last RA report, else the
    rate the station was set up with. }
  if Device^.RateReported then
    Info.TransmitRate := DescriptorRateBitrate(Device^.ReportedRate, Device^.ReportedBandwidth,
      Device^.ReportedShortGi)
  else
    Info.TransmitRate := DescriptorRateBitrate(Device^.StationDataRate, Device^.StationBandwidth,
      Device^.StationShortGi);
  Info.ReceiveRate := Device^.LastReceiveRate;
end;

{ --- Registering ------------------------------------------------------------- }

function RegisterAcAdapter(Device: PAcDevice; Description: PChar): Boolean;
var
  Link: PAcLink;
  Routines: TWirelessDriverRoutines;
  Capabilities: TWirelessCapabilities;
  Address: TWirelessAddress;
  Index: Integer;
begin
  Result := False;
  if CurrentLink <> nil then
    Exit;
  Link := AllocateZeroedKernelMemory(SizeOf(TAcLink));
  if Link = nil then
    Exit;
  Device^.TransmitBuffer := AllocateKernelMemory(TransmitSlotBytes);
  if (Device^.TransmitBuffer = nil) or not SetupAggregation(Device) then
  begin
    if Device^.TransmitBuffer <> nil then
      FreeKernelMemory(Device^.TransmitBuffer);
    Device^.TransmitBuffer := nil;
    FreeKernelMemory(Link);
    Exit;
  end;
  Link^.Device := Device;
  Device^.LastSignal := -90;
  { cfg80211's default power save (the layer's WirelessOptionPowerSave). }
  Device^.PowerSave.Wanted := True;
  InitializeSpinLock(Device^.TransmitLock);
  InitializeSpinLock(Device^.C2hQueue.Lock);
  InitializeSpinLock(Device^.Reports.Lock);
  InitializeEvent(Link^.WorkEvent, EventKindSynchronization, False);
  InitializeEvent(Link^.WorkerEnded, EventKindNotification, False);
  CurrentLink := Link;
  Device^.FrameHandler := @ReceiveFrame;
  Device^.C2hHandler := @ReceiveC2h;
  Device^.TransmitReadyHandler := @TransmitSpaceFreed;
  Device^.WakeWorkerHandler := @WakeWorkerForC2h;
  FillChar(Routines, SizeOf(Routines), 0);
  Routines.StartScan := @StartScanRoutine;
  Routines.StopScan := @StopScanRoutine;
  Routines.Join := @JoinNetwork;
  Routines.Leave := @Leave;
  Routines.Associated := @Associated;
  Routines.PortAuthorized := @PortAuthorized;
  Routines.TransmitManagement := @TransmitManagement;
  Routines.TransmitData := @TransmitData;
  Routines.SetKey := @SetKey;
  Routines.RemoveKeys := @RemoveKeys;
  Routines.SetRadio := @SetRadio;
  Routines.SetPowerSave := @SetPowerSave;
  Routines.GetLinkInfo := @GetLinkInfo;
  DescribeCapabilities(Device, Capabilities);
  for Index := 0 to 5 do
    Address[Index] := Device^.Address[Index];
  Link^.Wireless := RegisterWirelessAdapter(Routines, Link, Address, Description, Capabilities);
  if Link^.Wireless = nil then
  begin
    SayLine(Device, 'the 802.11 layer took no more adapters');
    Exit;
  end;
  Link^.WorkerRunning := CreateSystemThread(@RunWorker, Link, WorkerPriority, 'rtw88-work', False,
    WorkerStackBytes) <> nil;
  if not Link^.WorkerRunning then
    SayLine(Device, 'no worker thread: scans will not end');
  Result := True;
end;

const
  WorkerEndMilliseconds = 5000;

function StopAcAdapter(Device: PAcDevice): Boolean;
var
  Link: PAcLink;
begin
  Result := True;
  Link := CurrentLink;
  if (Link = nil) or (Link^.Device <> Device) then
    Exit;
  if Link^.Wireless <> nil then
    UnregisterWirelessAdapter(Link^.Wireless);
  Link^.Stopping := True;
  SignalEvent(Link^.WorkEvent);
  if Link^.WorkerRunning then
    Result := WaitForEventWithOptions(Link^.WorkerEnded, WorkerEndMilliseconds, False) = WaitSignaled;
  if Result then
    Link^.WorkerRunning := False;
end;

procedure FreeAcAdapter(Device: PAcDevice);
var
  Link: PAcLink;
begin
  Link := CurrentLink;
  if (Link = nil) or (Link^.Device <> Device) or Link^.WorkerRunning then
    Exit;
  CurrentLink := nil;
  Device^.FrameHandler := nil;
  Device^.C2hHandler := nil;
  Device^.TransmitReadyHandler := nil;
  Device^.WakeWorkerHandler := nil;
  if Device^.TransmitBuffer <> nil then
    FreeKernelMemory(Device^.TransmitBuffer);
  Device^.TransmitBuffer := nil;
  if Device^.Aggregation.Receive <> nil then
    FreeKernelMemory(Device^.Aggregation.Receive);
  Device^.Aggregation.Receive := nil;
  FreeKernelMemory(Link);
end;

end.
