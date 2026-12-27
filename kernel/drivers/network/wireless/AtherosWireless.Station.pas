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
  The station's connection as mac80211 drives ath10k: Join is the
  channel context's assignment (ath10k_mac_op_assign_vif_chanctx: the
  vdev started, power save, CTS protection), the transmit power
  (BSS_CHANGED_TXPOWER), the beacon interval and basic rates
  (BSS_CHANGED_BEACON_INT, _BASIC_RATES), then the access point's peer
  (ath10k_sta_state NOTEXIST to NONE). Associated is ath10k_conf_tx with
  the association's WMM parameters, then ath10k_bss_info_changed with
  BEACON_INFO, the ERP changes and ASSOC (ath10k_bss_assoc). Leave
  undoes them in mac80211's order (ath10k_bss_disassoc, the peer, the
  vdev stopped). Passive level; the configuration mutex is taken.
}
unit AtherosWireless.Station;

{$mode objfpc}
{$pointermath on}

interface

uses
  Wireless.Adapters,
  AtherosWireless.Types;

function AtherosJoin(Context: Pointer; const Join: TWirelessJoin): Boolean;
procedure AtherosLeave(Context: Pointer);
function AtherosAssociated(Context: Pointer; const Association: TWirelessAssociation): Boolean;
procedure AtherosPortAuthorized(Context: Pointer; Authorized: Boolean);
procedure AtherosSetPowerSave(Context: Pointer; Enabled: Boolean);
function AtherosSetRadio(Context: Pointer; Enabled: Boolean): Boolean;
procedure AtherosGetLinkInfo(Context: Pointer; out Info: TWirelessLinkInfo);
{ ath10k_mac_vif_setup_ps. The configuration mutex held. }
function SetupPowerSave(Device: PAtherosDevice): Integer;

implementation

uses
  AtherosWireless.Bytes,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.Mutex,
  Kernel.Timers,
  Debug.Output,
  Wireless.Definitions,
  Wireless.Elements,
  AtherosWireless.WmiConstants,
  AtherosWireless.WmiCommands,
  AtherosWireless.WmiPeerCommands,
  AtherosWireless.Capabilities,
  AtherosWireless.Association,
  AtherosWireless.Commands,
  AtherosWireless.Channels,
  AtherosWireless.ChannelRules,
  AtherosWireless.CoreStart,
  AtherosWireless.Scan;

const
  { mac80211's dynamic_ps_timeout when nothing forces one. }
  DynamicPowerSaveTimeout = 100;
  VdevProtectionMode = $1A;
  { WMI_RTSCTS_ENABLED with WMI_RTSCTS_FOR_SECOND_RATESERIES (no legacy
    stations on a station's vdev). }
  RtsCtsSecondRateSeries = $11;
  CapabilityShortPreamble = $0020;
  CapabilityShortSlotTime = $0400;
  ElementErp = 42;
  ErpUseProtection = $02;
  ErpBarkerPreamble = $04;
  { The firmware's beamforming bits (IEEE80211_VHT_CAP_*_BEAMFORMEE_
    CAPABLE, _BEAMFORMER_CAPABLE). }
  VhtBeamformingBits = $00180000 or $00000800 or $00001000;

function SetupPowerSave(Device: PAtherosDevice): Integer;
var
  Mode: LongWord;
begin
  if not Device^.VdevStarted then
    { Firmware burns more power with PS off on a vdev that is not
      running: force it on. }
    Mode := StaPowerSaveModeEnabled
  else if Device^.PowerSave then
  begin
    Mode := StaPowerSaveModeEnabled;
    Result := SetStaPowerSaveParameter(Device, StaPowerSaveInactivityTime, DynamicPowerSaveTimeout);
    if Result <> 0 then
    begin
      ReportNumber(Device, 'failed to set inactivity time for vdev: ', Result);
      Exit;
    end;
  end
  else
    Mode := StaPowerSaveModeDisabled;
  Result := SetPowerSaveMode(Device, Mode);
  if Result <> 0 then
    ReportNumber(Device, 'failed to set PS Mode for vdev: ', Result);
end;

{ ath10k_mac_vif_recalc_txbf (only when the firmware beamforms). }
procedure RecalculateBeamforming(Device: PAtherosDevice; Value: LongWord);
var
  Status: Integer;
begin
  if (Device^.VhtCapabilities and VhtBeamformingBits) = 0 then
    Exit;
  Status := SetVdevParameter(Device, VdevTransmitBeamforming, Value);
  if Status <> 0 then
    ReportNumber(Device, 'failed to submit vdev param txbf: ', Status);
end;

{ ath10k_bss_disassoc. }
procedure Disassociate(Device: PAtherosDevice);
var
  Status: Integer;
begin
  Status := VdevDown(Device);
  if Status <> 0 then
    ReportNumber(Device, 'failed to down vdev: ', Status);
  RecalculateBeamforming(Device, 0);
  Device^.VdevUp := False;
  if Device^.TransmitPower <> 0 then
    SetTransmitPower(Device, Device^.TransmitPower);
  Device^.ConnectionLossPending := False;
  CancelTimer(Device^.ConnectionLossTimer);
end;

procedure ClearPeers(Device: PAtherosDevice);
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Device^.PeerLock);
  FillChar(Device^.Peers, SizeOf(Device^.Peers), 0);
  ReleaseSpinLock(Device^.PeerLock, PreviousLevel);
end;

procedure LeaveLocked(Device: PAtherosDevice);
var
  Status: Integer;
begin
  if Device^.VdevUp then
    Disassociate(Device);
  if Device^.BssPeer then
  begin
    Status := DeletePeer(Device, Device^.Bssid);
    if Status <> 0 then
      ReportNumber(Device, 'failed to delete peer for vdev: ', Status);
    Device^.BssPeer := False;
    { ath10k_peer_map_cleanup of whatever the firmware did not unmap. }
    ClearPeers(Device);
  end;
  if Device^.VdevStarted then
  begin
    Status := StopVdev(Device);
    if Status <> 0 then
      ReportNumber(Device, 'failed to stop vdev: ', Status);
    Device^.VdevStarted := False;
    SetupPowerSave(Device);
  end;
  Device^.PairwiseKey := False;
  Device^.Authorized := False;
  Device^.UseManagementProtection := False;
  FillChar(Device^.KeyInstalled, SizeOf(Device^.KeyInstalled), 0);
  Device^.TransmitPaused := 0;
  Device^.UseCtsProtection := False;
  Device^.ShortPreamble := False;
  Device^.ShortSlot := False;
end;

function AtherosJoin(Context: Pointer; const Join: TWirelessJoin): Boolean;
var
  Device: PAtherosDevice;
  Channel: TWmiChannel;
  Width: LongWord;
  Status: Integer;
begin
  Device := PAtherosDevice(Context);
  Result := False;
  if not Device^.Running or not Device^.RadioEnabled or Device^.Crashed then
    Exit;
  AcquireMutex(Device^.ConfigurationMutex);
  LeaveLocked(Device);
  if not FindChannel(Device, Join.Frequency, Channel) then
  begin
    ReportNumber(Device, 'join: no such channel: ', Join.Frequency);
    ReleaseMutex(Device^.ConfigurationMutex);
    Exit;
  end;
  Move(Join.Bssid, Device^.Bssid, 6);
  Device^.Frequency := Join.Frequency;
  Device^.Band := Join.Band;
  Device^.BeaconInterval := Join.BeaconInterval;
  Device^.DtimPeriod := Join.DtimPeriod;
  { The channel context mac80211 makes: the access point's operating
    width as far as both sides allow; 20 MHz without HT. }
  Width := Join.OperatingWidth;
  if not Join.HighThroughput then
    Width := 0
  else if Width < 20 then
    Width := 20;
  Device^.ChannelWidth := Width;
  Channel.CenterFrequency1 := Join.Frequency;
  if (Width >= 40) and (Join.OperatingCenter <> 0) then
    Channel.CenterFrequency1 := Join.OperatingCenter;
  Device^.CenterFrequency := Channel.CenterFrequency1;
  Channel.Mode := ChannelPhyMode(Join.Band, Width, False);
  Status := StartVdev(Device, Channel);
  if Status <> 0 then
  begin
    ReportNumber(Device, 'failed to start vdev: ', Status);
    ReleaseMutex(Device^.ConfigurationMutex);
    Exit;
  end;
  Device^.VdevStarted := True;
  Status := SetupPowerSave(Device);
  if Status <> 0 then
  begin
    StopVdev(Device);
    Device^.VdevStarted := False;
    SetupPowerSave(Device);
    ReleaseMutex(Device^.ConfigurationMutex);
    Exit;
  end;
  Status := SetVdevParameter(Device, VdevProtectionMode, Ord(Device^.UseCtsProtection));
  if Status <> 0 then
    ReportNumber(Device, 'failed to set cts protection for vdev: ', Status);
  { BSS_CHANGED_TXPOWER: the channel's max_power (no access point level
    before the association's first beacon). }
  Device^.ChannelPower := ChannelPowerOf(Device, Join.Frequency);
  Device^.TransmitPower := Device^.ChannelPower;
  SetTransmitPower(Device, Device^.TransmitPower);
  Status := SetVdevParameter(Device, VdevBeaconInterval, Join.BeaconInterval);
  if Status <> 0 then
    ReportNumber(Device, 'failed to set beacon interval for vdev: ', Status);
  SetManagementRate(Device, Join.Band, Join.BasicRates);
  Status := CreatePeer(Device, Device^.Bssid);
  if Status <> 0 then
  begin
    ReportNumber(Device, 'failed to add peer for vdev: ', Status);
    LeaveLocked(Device);
    ReleaseMutex(Device^.ConfigurationMutex);
    Exit;
  end;
  Device^.BssPeer := True;
  Device^.ManagementPacketNumber := 0;
  ReleaseMutex(Device^.ConfigurationMutex);
  Result := True;
end;

procedure AtherosLeave(Context: Pointer);
var
  Device: PAtherosDevice;
begin
  Device := PAtherosDevice(Context);
  AcquireMutex(Device^.ConfigurationMutex);
  LeaveLocked(Device);
  ReleaseMutex(Device^.ConfigurationMutex);
end;

{ ieee80211_assoc_success's WMM: the response's parameter element, else
  the defaults with QoS on. }
procedure ConfigureWmm(Device: PAtherosDevice; const Association: TWirelessAssociation);
var
  Parameters: array[0..3] of TWmiWmmAccessCategory;
  AccessCategory: Integer;
  Use11b, Found: Boolean;
begin
  Found := ParseWmmParameters(Association.ResponseElements, Association.ResponseElementsLength, Parameters);
  { operating_11g_mode: an OFDM rate among the supported ones. }
  Use11b := (Association.Band = Band24Gigahertz) and ((Association.SupportedRates and $FF0) = 0);
  for AccessCategory := 0 to 3 do
  begin
    if not Found then
      DefaultWmmParameters(AccessCategory, True, Use11b, Parameters[AccessCategory]);
    ConfigureAccessCategory(Device, AccessCategory, Parameters[AccessCategory]);
  end;
end;

{ ieee80211_handle_bss_capability's changes, as ath10k_bss_info_changed
  applies them. }
procedure ApplyErp(Device: PAtherosDevice; const Association: TWirelessAssociation);
var
  Element: PByte;
  Protection, ShortPreamble, ShortSlot: Boolean;
  Status: Integer;
  Value: LongWord;
begin
  Element := FindElement(Association.BssElements, Association.BssElementsLength, ElementErp);
  if (Element <> nil) and (Element[1] >= 1) then
  begin
    Protection := (Element[2] and ErpUseProtection) <> 0;
    ShortPreamble := (Element[2] and ErpBarkerPreamble) = 0;
  end
  else
  begin
    Protection := False;
    ShortPreamble := (Association.Capability and CapabilityShortPreamble) <> 0;
  end;
  ShortSlot := ((Association.Capability and CapabilityShortSlotTime) <> 0) or (Association.Band = Band5Gigahertz);
  if Protection <> Device^.UseCtsProtection then
  begin
    Device^.UseCtsProtection := Protection;
    Status := SetVdevParameter(Device, VdevEnableRtsCts, RtsCtsSecondRateSeries);
    if Status <> 0 then
      ReportNumber(Device, 'failed to recalculate rts/cts prot for vdev: ', Status);
    Status := SetVdevParameter(Device, VdevProtectionMode, Ord(Protection));
    if Status <> 0 then
      ReportNumber(Device, 'failed to set cts protection for vdev: ', Status);
  end;
  if ShortSlot <> Device^.ShortSlot then
  begin
    Device^.ShortSlot := ShortSlot;
    if ShortSlot then
      Value := VdevSlotTimeShort
    else
      Value := VdevSlotTimeLong;
    Status := SetVdevParameter(Device, VdevSlotTime, Value);
    if Status <> 0 then
      ReportNumber(Device, 'failed to set erp slot for vdev: ', Status);
  end;
  if ShortPreamble <> Device^.ShortPreamble then
  begin
    Device^.ShortPreamble := ShortPreamble;
    if ShortPreamble then
      Value := VdevPreambleShort
    else
      Value := VdevPreambleLong;
    Status := SetVdevParameter(Device, VdevPreamble, Value);
    if Status <> 0 then
      ReportNumber(Device, 'failed to set preamble for vdev: ', Status);
  end;
end;

{ ieee80211_handle_pwr_constr on the access point's beacon (its
  elements as the scan kept them), then BSS_CHANGED_TXPOWER if the level
  mac80211 recalculates changes. }
procedure ApplyAccessPointPower(Device: PAtherosDevice; const Association: TWirelessAssociation);
var
  Level, Power: LongInt;
  HasLevel: Boolean;
begin
  HasLevel := AccessPointPowerLevel(Association.BssElements, Association.BssElementsLength, Association.Capability,
    Device^.Frequency, Level);
  Power := ConnectionPower(Device^.ChannelPower, HasLevel, Level);
  if Power = Device^.TransmitPower then
    Exit;
  SayDevice(Device, 'Limiting TX power to ');
  DebugWriteSignedDecimal(Power);
  DebugWrite(' dBm as advertised by the access point');
  SayEnd;
  Device^.TransmitPower := Power;
  SetTransmitPower(Device, Power);
end;

{ ath10k_bss_assoc. }
function AssociateLocked(Device: PAtherosDevice; const Association: TWirelessAssociation): Boolean;
var
  Settings: TAtherosPeerSettings;
  Status: Integer;
begin
  Result := False;
  PreparePeerAssociation(Device^.Own, Association, Device^.VdevId, Settings);
  Status := SendPeerAssociation(Device, Settings.Association);
  if Status <> 0 then
  begin
    ReportNumber(Device, 'failed to run peer assoc for vdev: ', Status);
    Exit;
  end;
  if Settings.HasSmps then
  begin
    Status := SetPeerParameter(Device, Device^.Bssid, PeerSmpsState, Settings.SmpsState);
    if Status <> 0 then
    begin
      ReportNumber(Device, 'failed to setup peer SMPS for vdev: ', Status);
      Exit;
    end;
  end;
  if Settings.HasBeamforming then
  begin
    Status := SetVdevParameter(Device, VdevTransmitBeamforming, Settings.Beamforming);
    if Status <> 0 then
    begin
      ReportNumber(Device, 'failed to recalc txbf for vdev: ', Status);
      Exit;
    end;
  end;
  Device^.AssociationId := Association.AssociationId;
  Status := SetPdevParameter(Device, PdevPeerStatsInfoEnable, 1);
  if Status <> 0 then
    ReportNumber(Device, 'failed to enable peer stats info: ', Status);
  Status := VdevUp(Device);
  if Status <> 0 then
  begin
    ReportNumber(Device, 'failed to set vdev up: ', Status);
    Exit;
  end;
  Device^.VdevUp := True;
  { ath10k_mac_set_sar_power: QCA6174 hw3.2 (dynamic SAR) recomputes the
    power once connected. }
  if Device^.Chip^.SupportsPeerStatsInfo and (Device^.TransmitPower <> 0) then
    SetTransmitPower(Device, Device^.TransmitPower);
  { The power save state machine of some firmware wants this poke. }
  Status := SetPeerParameter(Device, Device^.Bssid, PeerDummyVariable, 1);
  if Status <> 0 then
  begin
    ReportNumber(Device, 'failed to poke peer for ps workaround: ', Status);
    Exit;
  end;
  Result := True;
end;

function AtherosAssociated(Context: Pointer; const Association: TWirelessAssociation): Boolean;
var
  Device: PAtherosDevice;
  Status: Integer;
begin
  Device := PAtherosDevice(Context);
  Result := False;
  AcquireMutex(Device^.ConfigurationMutex);
  if Device^.BssPeer and not Device^.VdevUp then
  begin
    Device^.UseManagementProtection := Association.UseManagementProtection;
    ConfigureWmm(Device, Association);
    { BSS_CHANGED_BEACON_INFO. }
    Device^.DtimPeriod := Association.DtimPeriod;
    Status := SetVdevParameter(Device, VdevDtimPeriod, Association.DtimPeriod);
    if Status <> 0 then
      ReportNumber(Device, 'failed to set dtim period for vdev: ', Status);
    ApplyErp(Device, Association);
    Result := AssociateLocked(Device, Association);
    if Result then
      ApplyAccessPointPower(Device, Association);
  end;
  ReleaseMutex(Device^.ConfigurationMutex);
end;

procedure AtherosPortAuthorized(Context: Pointer; Authorized: Boolean);
begin
  { ASSOC to AUTHORIZED: nothing for a station that is not TDLS (the
    firmware's authorize comes with the pairwise key). }
  PAtherosDevice(Context)^.Authorized := Authorized;
end;

procedure AtherosSetPowerSave(Context: Pointer; Enabled: Boolean);
var
  Device: PAtherosDevice;
begin
  Device := PAtherosDevice(Context);
  if not Device^.Running then
    Exit;
  AcquireMutex(Device^.ConfigurationMutex);
  Device^.PowerSave := Enabled;
  SetupPowerSave(Device);
  ReleaseMutex(Device^.ConfigurationMutex);
end;

function AtherosSetRadio(Context: Pointer; Enabled: Boolean): Boolean;
var
  Device: PAtherosDevice;
begin
  Device := PAtherosDevice(Context);
  { The firmware keeps running (Linux would stop it with the interface):
    scans and joins are refused while the radio is off. }
  Device^.RadioEnabled := Enabled;
  if not Enabled then
  begin
    AcquireMutex(Device^.ConfigurationMutex);
    Device^.ScanNextBand := -1;
    AbortScan(Device);
    ReleaseMutex(Device^.ConfigurationMutex);
  end;
  Result := True;
end;

procedure AtherosGetLinkInfo(Context: Pointer; out Info: TWirelessLinkInfo);
begin
  FillChar(Info, SizeOf(Info), 0);
  Info.SignalDbm := PAtherosDevice(Context)^.LastSignal;
end;

end.
