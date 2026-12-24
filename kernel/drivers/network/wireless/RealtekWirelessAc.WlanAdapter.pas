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
  (rtw_sta_add, BSS_CHANGED_ASSOC, the WMM parameters), frames out,
  CCMP keys in the security CAM - and the receive side: frames with the
  FCS stripped, decrypted ones flagged (the CCMP header and MIC stay, as
  rtw88 reports only RX_FLAG_DECRYPTED), the signal from the PHY status,
  the access point's RSSI average. A worker thread steps the scan and
  runs rtw88's 2 s watchdog.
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

implementation

uses
  Abi.SystemCalls,
  IntelWireless.Bytes,
  Runtime.Atomic,
  Kernel.PriorityLevel,
  Memory.KernelHeap,
  Kernel.SpinLock,
  Kernel.Events,
  Kernel.Mutex,
  Kernel.Clock,
  Processes.Thread,
  Wireless.Definitions,
  Wireless.Adapters,
  Wireless.Devices,
  Debug.Output,
  RealtekWirelessAc.Registers,
  RealtekWirelessAc.Descriptors,
  RealtekWirelessAc.RateSelection,
  RealtekWirelessAc.Phy,
  RealtekWirelessAc.InitialGain,
  RealtekWirelessAc.PowerTracking,
  RealtekWirelessAc.Station,
  RealtekWirelessAc.Coexistence,
  RealtekWirelessAc.Channel,
  RealtekWirelessAc.Transmit,
  RealtekWirelessAc.Scan,
  RealtekWirelessAc.Capabilities;

const
  { The 8821C's c2h_ra_report_size. }
  RaReportBytes = 7;
  WorkScan = $01;
  WatchdogNanoseconds = 2000 * 1000000;
  WorkerPriority = 12;
  WorkerStackBytes = 64 * 1024;
  FcsBytes = 4;
  { rtw_watch_dog_work's busy traffic threshold. }
  BusyFrames = 100;

type
  PAcLink = ^TAcLink;
  TAcLink = record
    Device: PAcDevice;
    Wireless: PWirelessDevice;
    WorkEvent: TEvent;
    WorkPending: PtrUInt;
  end;

var
  { The adapter for the receive and transmit callbacks (one RTL8821CE). }
  CurrentLink: PAcLink;

{ --- Receiving ---------------------------------------------------------------- }

function SameAddress(A, B: PByte): Boolean;
begin
  Result := (A[0] = B[0]) and (A[1] = B[1]) and (A[2] = B[2]) and (A[3] = B[3]) and (A[4] = B[4]) and (A[5] = B[5]);
end;

{ get_hdr_bssid. }
function FrameBssid(Frame: PByte): PByte;
begin
  case Frame[1] and 3 of
    0: Result := Frame + 16;
    1: Result := Frame + 4;
    2: Result := Frame + 10;
  else
    Result := nil;
  end;
end;

procedure ReceiveFrame(Device: PAcDevice; StatusPointer: Pointer; Frame: PByte; Length: Integer);
var
  Status: PReceiveStatus;
  Info: TWirelessReceiveInfo;
  Bssid: PByte;
begin
  if (CurrentLink = nil) or (CurrentLink^.Wireless = nil) then
    Exit;
  Status := StatusPointer;
  { mac80211 drops RX_FLAG_FAILED_FCS_CRC frames. }
  if Status^.CrcError or (Length < 10 + FcsBytes) then
    Exit;
  Dec(Length, FcsBytes);
  FillChar(Info, SizeOf(Info), 0);
  Info.Frequency := Device^.Frequency;
  if Status^.HasSignal then
    Info.SignalDbm := Status^.SignalPower
  else
    Info.SignalDbm := Device^.LastSignal;
  Info.Rate := DescriptorRateBitrate(Status^.Rate, Status^.Bandwidth, False);
  if Status^.Decrypted then
  begin
    Info.Flags := ReceiveDecrypted or ReceiveSecurityHeaderPresent or ReceiveMicPresent;
    Info.MicBytes := 8;
  end
  else if Status^.IcvError then
    Info.Flags := ReceiveDecryptFailed;
  { rtw_rx_addr_match: the access point's frames to us and its beacons
    feed its RSSI average. }
  if not Status^.IcvError and Status^.PhyStatus and ((Frame[0] and $0C) <> $04) and Device^.StationAdded then
  begin
    Bssid := FrameBssid(Frame);
    if (Bssid <> nil) and SameAddress(Bssid, @Device^.Bssid[0]) and
      (SameAddress(Frame + 4, @Device^.Address[0]) or (Frame[0] = $80)) then
    begin
      AddStationRssi(Device, Status^.Rssi);
      Device^.LastSignal := Info.SignalDbm;
      if Info.Rate <> 0 then
        Device^.LastReceiveRate := Info.Rate;
    end;
  end;
  if (Frame[0] and $0C) = $08 then
    Inc(Device^.ReceiveCount);
  WirelessFrameReceived(CurrentLink^.Wireless, Frame, Length, Info);
end;

procedure TransmitSpaceFreed(Device: PAcDevice);
begin
  if (CurrentLink <> nil) and (CurrentLink^.Wireless <> nil) then
    WirelessTransmitReady(CurrentLink^.Wireless);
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
  ClearKeys(Device);
end;

{ --- Scans, joins ------------------------------------------------------------ }

procedure QueueWork(Link: PAcLink; Work: PtrUInt);
begin
  AtomicOr(Link^.WorkPending, Work);
  SignalEvent(Link^.WorkEvent);
end;

function StartScanRoutine(Context: Pointer; const Request: TWirelessScanRequest): Boolean;
var
  Link: PAcLink;
begin
  Link := PAcLink(Context);
  if Link^.Device^.Scanning then
    Exit(False);
  Result := StartScan(Link^.Device, Request);
  if Result then
    QueueWork(Link, WorkScan);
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
  if Device^.Scanning then
    StopScanRoutine(Context);
  if not TuneChannel(Device, Join.Frequency, Join.OperatingCenter, Join.OperatingWidth) then
    if not TuneChannel(Device, Join.Frequency, Join.Frequency, 20) then
      Exit(False);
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
  if Device^.Associated then
  begin
    SetAssociated(Device, False, 0);
    RemoveStation(Device);
    Device^.Associated := False;
  end;
  RemoveKeys(Context);
  SetBssid(Device, NoAddress);
  Device^.BasicRates := 0;
end;

function Associated(Context: Pointer; const Association: TWirelessAssociation): Boolean;
var
  Device: PAcDevice;
  Peer: TPeerCapabilities;
  Width40: Boolean;
begin
  Device := PAcLink(Context)^.Device;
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
  { rtw_sta_add (AUTH to ASSOC), then BSS_CHANGED_ASSOC. }
  AddStation(Device, Peer, Association.SupportedRates, Device^.Bandwidth);
  Device^.Associated := True;
  CoexConnectNotify(Device, CoexAssociateFinish);
  SetAssociated(Device, True, Association.AssociationId);
  CoexMediaStatusNotify(Device, CoexMediaConnect);
  if Association.UseQos then
    SetEdca(Device, Association.ResponseElements, Association.ResponseElementsLength, Association.Capability,
      Association.SupportedRates)
  else
    SetEdca(Device, nil, 0, Association.Capability, Association.SupportedRates);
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
begin
end;

function SetRadio(Context: Pointer; Enabled: Boolean): Boolean;
begin
  Result := Enabled;
end;

procedure SetPowerSave(Context: Pointer; Enabled: Boolean);
begin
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

{ rtw_fw_c2h_cmd_handle's C2H_RA_RPT (rtw_fw_ra_report_handle and
  rtw_fw_ra_report_iter); the receive deferred call runs it, so it only
  stores. The other C2H commands are not used (see the notes). }
procedure HandleC2h(Device: PAcDevice; Id: Byte; Payload: PByte; Length: Integer);
begin
  if (Id <> C2hRaRpt) or (Length < RaReportBytes) then
    Exit;
  Device^.TransmitRate := Payload[0] and RtwC2hRaRptRate;
  if not Device^.StationAdded or (Payload[1] <> Device^.MacId) then
    Exit;
  Device^.ReportedRate := Payload[0] and RtwC2hRaRptRate;
  Device^.ReportedShortGi := (Payload[0] and RtwC2hRaRptSgi) <> 0;
  { offsetofend(rtw_c2h_ra_rpt, bw) is 7. }
  if Length >= 7 then
    Device^.ReportedBandwidth := Payload[6]
  else
    Device^.ReportedBandwidth := Device^.StationBandwidth;
  Device^.RateReported := True;
end;

{ --- The worker -------------------------------------------------------------- }

{ rtw_watch_dog_work. }
procedure Watchdog(Device: PAcDevice);
var
  Busy: Boolean;
begin
  Busy := (Device^.TransmitCount > BusyFrames) or (Device^.ReceiveCount > BusyFrames);
  Device^.TransmitCount := 0;
  Device^.ReceiveCount := 0;
  CoexWatchdog(Device, Busy);
  if Device^.Scanning then
    Exit;
  { rtw_phy_dynamic_mechanism: the statistics, DIG, CCK PD, RA, power tracking. }
  TrackStation(Device);
  TrackPhy(Device, Device^.Associated);
  TrackCckPd(Device, Device^.Associated);
  TrackStationRates(Device);
  TrackPower(Device);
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
    AtomicExchange(Link^.WorkPending, 0);
    Wait := 20;
    AcquireMutex(WirelessLock);
    { WorkScan only wakes the worker for the first channel. }
    if Device^.Scanning and (StepScan(Device, Wait) = ScanEnded) then
    begin
      WirelessScanFinished(Link^.Wireless, False);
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
  until False;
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
  if Device^.TransmitBuffer = nil then
  begin
    FreeKernelMemory(Link);
    Exit;
  end;
  Link^.Device := Device;
  Device^.LastSignal := -90;
  InitializeSpinLock(Device^.TransmitLock);
  InitializeEvent(Link^.WorkEvent, EventKindSynchronization, False);
  CurrentLink := Link;
  Device^.FrameHandler := @ReceiveFrame;
  Device^.C2hHandler := @HandleC2h;
  Device^.TransmitReadyHandler := @TransmitSpaceFreed;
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
  if CreateSystemThread(@RunWorker, Link, WorkerPriority, 'rtw88-work', False, WorkerStackBytes) = nil then
    SayLine(Device, 'no worker thread: scans will not end');
  Result := True;
end;

end.
