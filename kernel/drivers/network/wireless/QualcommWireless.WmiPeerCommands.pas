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
}

{
  The WMI commands ath11k's mac.c and dp_rx.c send to connect a station
  (Linux 7.3.7's wmi.c): vdev start and restart (with
  ath11k_wmi_put_wmi_channel), up, down and stop; peer create, delete,
  parameters, flush, association (ath11k_wmi_copy_peer_flags and the
  rate sets) and the RX reorder queue; key installation; management
  frames by reference (ath11k_wmi_mgmt_send); the station power save
  mode, keep-alive and WMM parameters. Pure: each builds the command in
  TAth11kWmi's buffer and sends it with Ath11kWmiSend; the host test
  compares every byte with Linux's own functions
  (qualcomm_wmi_command_trace.py).
}
unit QualcommWireless.WmiPeerCommands;

{$mode objfpc}
{$pointermath on}

interface

uses
  QualcommWireless.HalDefinitions,
  QualcommWireless.WmiDefinitions,
  QualcommWireless.Wmi;

type
  { struct wmi_vdev_start_req_arg with the SSID in place of its pointer,
    and ATH11K_FLAG_HW_CRYPTO_DISABLED of ab->dev_flags. }
  TAth11kVdevStartArgument = record
    VdevId: LongWord;
    Channel: TWmiChannelArg;
    BeaconInterval: LongWord;
    DtimPeriod: LongWord;
    SsidLength: LongWord;
    Ssid: array[0..31] of Byte;
    BeaconTransmitRate: LongWord;
    HiddenSsid: Boolean;
    PmfEnabled: Boolean;
    HeOperations: LongWord;
    CacDuration: LongWord;
    RegulatoryDomain: LongWord;
    PreferredReceiveStreams: LongWord;
    PreferredTransmitStreams: LongWord;
    NoaDescriptors: LongWord;
    MbssidFlags: LongWord;
    MbssidTransmitVdev: LongWord;
    HardwareCryptoDisabled: Boolean;
  end;

  { struct wmi_vdev_install_key_arg with the key in place of its pointer. }
  TAth11kInstallKeyArgument = record
    VdevId: LongWord;
    Address: array[0..5] of Byte;
    KeyIndex: LongWord;
    KeyFlags: LongWord;
    KeyCipher: LongWord;
    KeyLength: LongWord;
    TransmitMicLength: LongWord;
    ReceiveMicLength: LongWord;
    ReceiveSequenceCounter: QWord;
    { The key, read rounded up to four bytes as Linux's memcpy does. }
    Key: array[0..35] of Byte;
  end;

{ ath11k_wmi_vdev_start: WMI_VDEV_RESTART_REQUEST_CMDID when Restart. }
function Ath11kWmiVdevStart(var Wmi: TAth11kWmi; Radio: Integer; const Argument: TAth11kVdevStartArgument;
  Restart: Boolean): Integer;
{ ath11k_wmi_vdev_up; TransmitterBssid nil for none. }
function Ath11kWmiVdevUp(var Wmi: TAth11kWmi; Radio: Integer; VdevId, AssociationId: LongWord;
  const Bssid: array of Byte; TransmitterBssid: PByte; ProfileIndex, ProfileCount: LongWord): Integer;
function Ath11kWmiVdevDown(var Wmi: TAth11kWmi; Radio: Integer; VdevId: Byte): Integer;
function Ath11kWmiVdevStop(var Wmi: TAth11kWmi; Radio: Integer; VdevId: Byte): Integer;
{ ath11k_wmi_send_peer_create_cmd. }
function Ath11kWmiPeerCreate(var Wmi: TAth11kWmi; Radio: Integer; const Address: array of Byte;
  PeerType, VdevId: LongWord): Integer;
{ ath11k_wmi_send_peer_delete_cmd. }
function Ath11kWmiPeerDelete(var Wmi: TAth11kWmi; Radio: Integer; const Address: array of Byte; VdevId: Byte): Integer;
{ ath11k_wmi_set_peer_param. }
function Ath11kWmiPeerSetParam(var Wmi: TAth11kWmi; Radio: Integer; const Address: array of Byte;
  VdevId, ParamId, ParamValue: LongWord): Integer;
{ ath11k_wmi_send_peer_flush_tids_cmd. }
function Ath11kWmiPeerFlushTids(var Wmi: TAth11kWmi; Radio: Integer; const Address: array of Byte;
  TidBitmap: LongWord; VdevId: Byte): Integer;
{ ath11k_wmi_send_peer_assoc_cmd (ATH11K_FLAG_HW_CRYPTO_DISABLED as
  HardwareCryptoDisabled). }
function Ath11kWmiPeerAssoc(var Wmi: TAth11kWmi; Radio: Integer; const Parameters: TPeerAssocParams;
  HardwareCryptoDisabled: Boolean): Integer;
{ ath11k_wmi_peer_rx_reorder_queue_setup. }
function Ath11kWmiPeerReorderQueueSetup(var Wmi: TAth11kWmi; Radio: Integer; VdevId: LongInt;
  const Address: array of Byte; QueueBus: QWord; Tid, WindowSizeValid: Byte; WindowSize: LongWord): Integer;
{ ath11k_wmi_vdev_install_key. }
function Ath11kWmiVdevInstallKey(var Wmi: TAth11kWmi; Radio: Integer; const Argument: TAth11kInstallKeyArgument): Integer;
{ ath11k_wmi_mgmt_send: the frame by its bus address, its first
  WMI_MGMT_SEND_DOWNLD_LEN bytes copied in; Frequency as
  ath11k_wmi_mgmt_get_freq gives it (0 but for off-channel frames). }
function Ath11kWmiManagementSend(var Wmi: TAth11kWmi; Radio: Integer; VdevId, DescriptorId: LongWord; Frame: PByte;
  FrameLength: LongWord; FrameBus: QWord; Frequency: LongWord; TransmitParametersValid: Boolean): Integer;
{ ath11k_wmi_pdev_set_ps_mode. }
function Ath11kWmiSetPowerSaveMode(var Wmi: TAth11kWmi; Radio: Integer; VdevId: LongInt; Mode: LongWord): Integer;
{ ath11k_wmi_sta_keepalive. }
function Ath11kWmiStationKeepalive(var Wmi: TAth11kWmi; Radio: Integer; const Argument: TWmiStaKeepaliveArg): Integer;
{ ath11k_wmi_send_wmm_update_cmd_tlv. }
function Ath11kWmiWmmUpdate(var Wmi: TAth11kWmi; Radio: Integer; VdevId: LongWord; const Parameters: TWmiWmmParamsAllArg;
  ParameterType: LongWord): Integer;

implementation

uses
  Runtime.Memory;

const
  TlvHeaderSize = 4;

function Shift(Mask: LongWord): Integer;
begin
  Result := 0;
  while (Mask and 1) = 0 do
  begin
    Mask := Mask shr 1;
    Inc(Result);
  end;
end;

function Prepare(Mask: LongWord; Value: QWord): LongWord;
begin
  Result := LongWord((Value shl Shift(Mask)) and Mask);
end;

function Header(Tag, Size: LongWord): LongWord;
begin
  Result := Ath11kWmiTlvHeader(Tag, Size - TlvHeaderSize);
end;

procedure CopyAddress(var Target: TWmiMacAddr; const Address: array of Byte);
begin
  MoveMemory(@Target.Addr[0], @Address[0], 6);
end;

function RoundUp4(Value: LongWord): LongWord;
begin
  Result := (Value + 3) and not LongWord(3);
end;

{ ath11k_wmi_put_wmi_channel. }
procedure PutChannel(Channel: PWmiChannel; const Argument: TAth11kVdevStartArgument);
var
  Center: LongWord;
begin
  Center := Argument.Channel.BandCenterFreq1;
  ZeroMemory(Channel, SizeOf(TWmiChannel));
  Channel^.Mhz := Argument.Channel.Freq;
  Channel^.BandCenterFreq1 := Argument.Channel.BandCenterFreq1;
  if Argument.Channel.Mode = Mode11axHe160 then
  begin
    if Argument.Channel.Freq > Argument.Channel.BandCenterFreq1 then
      Channel^.BandCenterFreq1 := Center + 40
    else
      Channel^.BandCenterFreq1 := Center - 40;
    Channel^.BandCenterFreq2 := Argument.Channel.BandCenterFreq1;
  end
  else if (Argument.Channel.Mode = Mode11acVht8080) or (Argument.Channel.Mode = Mode11axHe8080) then
    Channel^.BandCenterFreq2 := Argument.Channel.BandCenterFreq2
  else
    Channel^.BandCenterFreq2 := 0;
  Channel^.Info := Channel^.Info or Prepare(WmiChanInfoMode, Argument.Channel.Mode);
  if Argument.Channel.Passive then
    Channel^.Info := Channel^.Info or WmiChanInfoPassive;
  if Argument.Channel.AllowIbss then
    Channel^.Info := Channel^.Info or WmiChanInfoAdhocAllowed;
  if Argument.Channel.AllowHt then
    Channel^.Info := Channel^.Info or WmiChanInfoAllowHt;
  if Argument.Channel.AllowVht then
    Channel^.Info := Channel^.Info or WmiChanInfoAllowVht;
  if Argument.Channel.AllowHe then
    Channel^.Info := Channel^.Info or WmiChanInfoAllowHe;
  if Argument.Channel.Ht40plus then
    Channel^.Info := Channel^.Info or WmiChanInfoHt40Plus;
  if Argument.Channel.ChanRadar then
    Channel^.Info := Channel^.Info or WmiChanInfoDfs;
  if Argument.Channel.Freq2Radar then
    Channel^.Info := Channel^.Info or WmiChanInfoDfsFreq2;
  Channel^.RegInfo1 := Prepare(WmiChanRegInfo1MaxPwr, Argument.Channel.MaxPower) or
    Prepare(WmiChanRegInfo1MaxRegPwr, Argument.Channel.MaxRegPower);
  Channel^.RegInfo2 := Prepare(WmiChanRegInfo2AntMax, Argument.Channel.MaxAntennaGain) or
    Prepare(WmiChanRegInfo2MaxTxPwr, Argument.Channel.MaxPower);
end;

function Ath11kWmiVdevStart(var Wmi: TAth11kWmi; Radio: Integer; const Argument: TAth11kVdevStartArgument;
  Restart: Boolean): Integer;
var
  Buffer: PByte;
  Command: PWmiVdevStartRequestCmd;
  Channel: PWmiChannel;
  Length: LongWord;
begin
  if Argument.SsidLength > 32 then
    Exit(Ath11kWmiErrorInvalid);
  Buffer := Ath11kWmiCommandBuffer(Wmi, SizeOf(TWmiVdevStartRequestCmd) + SizeOf(TWmiChannel) + TlvHeaderSize, Length);
  if Buffer = nil then
    Exit(Ath11kWmiErrorNoMemory);
  Command := PWmiVdevStartRequestCmd(Buffer);
  Command^.TlvHeader := Header(WmiTagVdevStartRequestCmd, SizeOf(TWmiVdevStartRequestCmd));
  Command^.VdevId := Argument.VdevId;
  Command^.BeaconInterval := Argument.BeaconInterval;
  Command^.BcnTxRate := Argument.BeaconTransmitRate;
  Command^.DtimPeriod := Argument.DtimPeriod;
  Command^.NumNoaDescriptors := Argument.NoaDescriptors;
  Command^.PreferredRxStreams := Argument.PreferredReceiveStreams;
  Command^.PreferredTxStreams := Argument.PreferredTransmitStreams;
  Command^.CacDurationMs := Argument.CacDuration;
  Command^.Regdomain := Argument.RegulatoryDomain;
  Command^.HeOps := Argument.HeOperations;
  Command^.MbssidFlags := Argument.MbssidFlags;
  Command^.MbssidTxVdevId := Argument.MbssidTransmitVdev;
  if not Restart then
  begin
    if Argument.SsidLength > 0 then
    begin
      Command^.Ssid.SsidLen := Argument.SsidLength;
      MoveMemory(@Command^.Ssid.Ssid[0], @Argument.Ssid[0], Argument.SsidLength);
    end;
    if Argument.HiddenSsid then
      Command^.Flags := Command^.Flags or WmiVdevStartHiddenSsid;
    if Argument.PmfEnabled then
      Command^.Flags := Command^.Flags or WmiVdevStartPmfEnabled;
  end;
  Command^.Flags := Command^.Flags or WmiVdevStartLdpcRxEnabled;
  if Argument.HardwareCryptoDisabled then
    Command^.Flags := Command^.Flags or WmiVdevStartHwEncryptionDisabled;
  Channel := PWmiChannel(Buffer + SizeOf(TWmiVdevStartRequestCmd));
  PutChannel(Channel, Argument);
  Channel^.TlvHeader := Header(WmiTagChannel, SizeOf(TWmiChannel));
  PLongWord(Buffer + SizeOf(TWmiVdevStartRequestCmd) + SizeOf(TWmiChannel))^ :=
    Ath11kWmiTlvHeader(WmiTagArrayStruct, 0);
  if Restart then
    Result := Ath11kWmiSend(Wmi, Radio, WmiVdevRestartRequestCmdid, Buffer, Length)
  else
    Result := Ath11kWmiSend(Wmi, Radio, WmiVdevStartRequestCmdid, Buffer, Length);
end;

function Ath11kWmiVdevUp(var Wmi: TAth11kWmi; Radio: Integer; VdevId, AssociationId: LongWord;
  const Bssid: array of Byte; TransmitterBssid: PByte; ProfileIndex, ProfileCount: LongWord): Integer;
var
  Command: PWmiVdevUpCmd;
  Length: LongWord;
begin
  Command := PWmiVdevUpCmd(Ath11kWmiCommandBuffer(Wmi, SizeOf(TWmiVdevUpCmd), Length));
  Command^.TlvHeader := Header(WmiTagVdevUpCmd, SizeOf(TWmiVdevUpCmd));
  Command^.VdevId := VdevId;
  Command^.VdevAssocId := AssociationId;
  CopyAddress(Command^.VdevBssid, Bssid);
  Command^.NontxProfileIdx := ProfileIndex;
  Command^.NontxProfileCnt := ProfileCount;
  if TransmitterBssid <> nil then
    MoveMemory(@Command^.TxVdevBssid.Addr[0], TransmitterBssid, 6);
  Result := Ath11kWmiSend(Wmi, Radio, WmiVdevUpCmdid, PByte(Command), Length);
end;

function Ath11kWmiVdevDown(var Wmi: TAth11kWmi; Radio: Integer; VdevId: Byte): Integer;
var
  Command: PWmiVdevDownCmd;
  Length: LongWord;
begin
  Command := PWmiVdevDownCmd(Ath11kWmiCommandBuffer(Wmi, SizeOf(TWmiVdevDownCmd), Length));
  Command^.TlvHeader := Header(WmiTagVdevDownCmd, SizeOf(TWmiVdevDownCmd));
  Command^.VdevId := VdevId;
  Result := Ath11kWmiSend(Wmi, Radio, WmiVdevDownCmdid, PByte(Command), Length);
end;

function Ath11kWmiVdevStop(var Wmi: TAth11kWmi; Radio: Integer; VdevId: Byte): Integer;
var
  Command: PWmiVdevStopCmd;
  Length: LongWord;
begin
  Command := PWmiVdevStopCmd(Ath11kWmiCommandBuffer(Wmi, SizeOf(TWmiVdevStopCmd), Length));
  Command^.TlvHeader := Header(WmiTagVdevStopCmd, SizeOf(TWmiVdevStopCmd));
  Command^.VdevId := VdevId;
  Result := Ath11kWmiSend(Wmi, Radio, WmiVdevStopCmdid, PByte(Command), Length);
end;

function Ath11kWmiPeerCreate(var Wmi: TAth11kWmi; Radio: Integer; const Address: array of Byte;
  PeerType, VdevId: LongWord): Integer;
var
  Command: PWmiPeerCreateCmd;
  Length: LongWord;
begin
  Command := PWmiPeerCreateCmd(Ath11kWmiCommandBuffer(Wmi, SizeOf(TWmiPeerCreateCmd), Length));
  Command^.TlvHeader := Header(WmiTagPeerCreateCmd, SizeOf(TWmiPeerCreateCmd));
  CopyAddress(Command^.PeerMacaddr, Address);
  Command^.PeerType := PeerType;
  Command^.VdevId := VdevId;
  Result := Ath11kWmiSend(Wmi, Radio, WmiPeerCreateCmdid, PByte(Command), Length);
end;

function Ath11kWmiPeerDelete(var Wmi: TAth11kWmi; Radio: Integer; const Address: array of Byte; VdevId: Byte): Integer;
var
  Command: PWmiPeerDeleteCmd;
  Length: LongWord;
begin
  Command := PWmiPeerDeleteCmd(Ath11kWmiCommandBuffer(Wmi, SizeOf(TWmiPeerDeleteCmd), Length));
  Command^.TlvHeader := Header(WmiTagPeerDeleteCmd, SizeOf(TWmiPeerDeleteCmd));
  CopyAddress(Command^.PeerMacaddr, Address);
  Command^.VdevId := VdevId;
  Result := Ath11kWmiSend(Wmi, Radio, WmiPeerDeleteCmdid, PByte(Command), Length);
end;

function Ath11kWmiPeerSetParam(var Wmi: TAth11kWmi; Radio: Integer; const Address: array of Byte;
  VdevId, ParamId, ParamValue: LongWord): Integer;
var
  Command: PWmiPeerSetParamCmd;
  Length: LongWord;
begin
  Command := PWmiPeerSetParamCmd(Ath11kWmiCommandBuffer(Wmi, SizeOf(TWmiPeerSetParamCmd), Length));
  Command^.TlvHeader := Header(WmiTagPeerSetParamCmd, SizeOf(TWmiPeerSetParamCmd));
  CopyAddress(Command^.PeerMacaddr, Address);
  Command^.VdevId := VdevId;
  Command^.ParamId := ParamId;
  Command^.ParamValue := ParamValue;
  Result := Ath11kWmiSend(Wmi, Radio, WmiPeerSetParamCmdid, PByte(Command), Length);
end;

function Ath11kWmiPeerFlushTids(var Wmi: TAth11kWmi; Radio: Integer; const Address: array of Byte;
  TidBitmap: LongWord; VdevId: Byte): Integer;
var
  Command: PWmiPeerFlushTidsCmd;
  Length: LongWord;
begin
  Command := PWmiPeerFlushTidsCmd(Ath11kWmiCommandBuffer(Wmi, SizeOf(TWmiPeerFlushTidsCmd), Length));
  Command^.TlvHeader := Header(WmiTagPeerFlushTidsCmd, SizeOf(TWmiPeerFlushTidsCmd));
  CopyAddress(Command^.PeerMacaddr, Address);
  Command^.PeerTidBitmap := TidBitmap;
  Command^.VdevId := VdevId;
  Result := Ath11kWmiSend(Wmi, Radio, WmiPeerFlushTidsCmdid, PByte(Command), Length);
end;

{ ath11k_wmi_copy_peer_flags. }
procedure CopyPeerFlags(Command: PWmiPeerAssocCompleteCmd; const Parameters: TPeerAssocParams;
  HardwareCryptoDisabled: Boolean);
var
  Flags: LongWord;
begin
  Flags := 0;
  if Parameters.IsWmeSet then
  begin
    if Parameters.QosFlag then
      Flags := Flags or WmiPeerQos;
    if Parameters.ApsdFlag then
      Flags := Flags or WmiPeerApsd;
    if Parameters.HtFlag then
      Flags := Flags or WmiPeerHt;
    if Parameters.Bw40 then
      Flags := Flags or WmiPeer40mhz;
    if Parameters.Bw80 then
      Flags := Flags or WmiPeer80mhz;
    if Parameters.Bw160 then
      Flags := Flags or WmiPeer160mhz;
    if Parameters.StbcFlag then
      Flags := Flags or WmiPeerStbc;
    if Parameters.LdpcFlag then
      Flags := Flags or WmiPeerLdpc;
    if Parameters.StaticMimopsFlag then
      Flags := Flags or WmiPeerStaticMimops;
    if Parameters.DynamicMimopsFlag then
      Flags := Flags or WmiPeerDynMimops;
    if Parameters.SpatialMuxFlag then
      Flags := Flags or WmiPeerSpatialMux;
    if Parameters.VhtFlag then
      Flags := Flags or WmiPeerVht;
    if Parameters.HeFlag then
      Flags := Flags or WmiPeerHe;
    if Parameters.TwtRequester then
      Flags := Flags or WmiPeerTwtReq;
    if Parameters.TwtResponder then
      Flags := Flags or WmiPeerTwtResp;
  end;
  { Authorization waits for the key of modes with a 4-way handshake. }
  if Parameters.AuthFlag then
    Flags := Flags or WmiPeerAuth;
  if Parameters.NeedPtk4Way then
  begin
    Flags := Flags or WmiPeerNeedPtk4Way;
    if not HardwareCryptoDisabled and Parameters.IsAssoc then
      Flags := Flags and not WmiPeerAuth;
  end;
  if Parameters.NeedGtk2Way then
    Flags := Flags or WmiPeerNeedGtk2Way;
  if Parameters.SafeModeEnabled then
    Flags := Flags and not (WmiPeerNeedPtk4Way or WmiPeerNeedGtk2Way);
  if Parameters.IsPmfEnabled then
    Flags := Flags or WmiPeerPmf;
  { The target asserts on an HT node with every MCS off. }
  if Parameters.PeerHtRates.NumRates = 0 then
    Flags := Flags and not WmiPeerHt;
  Command^.PeerFlags := Flags;
end;

function Ath11kWmiPeerAssoc(var Wmi: TAth11kWmi; Radio: Integer; const Parameters: TPeerAssocParams;
  HardwareCryptoDisabled: Boolean): Integer;
var
  Buffer, At: PByte;
  Command: PWmiPeerAssocCompleteCmd;
  Rates: PWmiVhtRateSet;
  HeRates: PWmiHeRateSet;
  LegacyAligned, HtAligned, Length: LongWord;
  Index: Integer;
begin
  if (Parameters.PeerLegacyRates.NumRates > WmiMaxSupportedRates) or
    (Parameters.PeerHtRates.NumRates > WmiMaxSupportedRates) or
    (Parameters.PeerHeMcsCount > WmiHostMaxHeRateSet) then
    Exit(Ath11kWmiErrorInvalid);
  LegacyAligned := RoundUp4(Parameters.PeerLegacyRates.NumRates);
  HtAligned := RoundUp4(Parameters.PeerHtRates.NumRates);
  Buffer := Ath11kWmiCommandBuffer(Wmi, SizeOf(TWmiPeerAssocCompleteCmd) + TlvHeaderSize + LegacyAligned +
    TlvHeaderSize + HtAligned + SizeOf(TWmiVhtRateSet) + TlvHeaderSize +
    SizeOf(TWmiHeRateSet) * Parameters.PeerHeMcsCount, Length);
  if Buffer = nil then
    Exit(Ath11kWmiErrorNoMemory);
  Command := PWmiPeerAssocCompleteCmd(Buffer);
  Command^.TlvHeader := Header(WmiTagPeerAssocCompleteCmd, SizeOf(TWmiPeerAssocCompleteCmd));
  Command^.VdevId := Parameters.VdevId;
  Command^.PeerNewAssoc := Parameters.PeerNewAssoc;
  Command^.PeerAssocid := Parameters.PeerAssocid;
  CopyPeerFlags(Command, Parameters, HardwareCryptoDisabled);
  MoveMemory(@Command^.PeerMacaddr.Addr[0], @Parameters.PeerMac[0], 6);
  Command^.PeerRateCaps := Parameters.PeerRateCaps;
  Command^.PeerCaps := Parameters.PeerCaps;
  Command^.PeerListenIntval := Parameters.PeerListenIntval;
  Command^.PeerHtCaps := Parameters.PeerHtCaps;
  Command^.PeerMaxMpdu := Parameters.PeerMaxMpdu;
  Command^.PeerMpduDensity := Parameters.PeerMpduDensity;
  Command^.PeerVhtCaps := Parameters.PeerVhtCaps;
  Command^.PeerPhymode := Parameters.PeerPhymode;
  Command^.PeerHeCapInfo := Parameters.PeerHeCapMacinfo[0];
  Command^.PeerHeCapInfoExt := Parameters.PeerHeCapMacinfo[1];
  Command^.PeerHeCapInfoInternal := Parameters.PeerHeCapMacinfoInternal;
  Command^.PeerHeCaps6ghz := Parameters.PeerHeCaps6ghz;
  Command^.PeerHeOps := Parameters.PeerHeOps;
  MoveMemory(@Command^.PeerHeCapPhy[0], @Parameters.PeerHeCapPhyinfo[0], SizeOf(Parameters.PeerHeCapPhyinfo));
  MoveMemory(@Command^.PeerPpet, @Parameters.PeerPpet, SizeOf(Parameters.PeerPpet));
  At := Buffer + SizeOf(TWmiPeerAssocCompleteCmd);
  PLongWord(At)^ := Ath11kWmiTlvHeader(WmiTagArrayByte, LegacyAligned);
  Inc(At, TlvHeaderSize);
  Command^.NumPeerLegacyRates := Parameters.PeerLegacyRates.NumRates;
  MoveMemory(At, @Parameters.PeerLegacyRates.Rates[0], Parameters.PeerLegacyRates.NumRates);
  Inc(At, LegacyAligned);
  PLongWord(At)^ := Ath11kWmiTlvHeader(WmiTagArrayByte, HtAligned);
  Inc(At, TlvHeaderSize);
  Command^.NumPeerHtRates := Parameters.PeerHtRates.NumRates;
  MoveMemory(At, @Parameters.PeerHtRates.Rates[0], Parameters.PeerHtRates.NumRates);
  Inc(At, HtAligned);
  Rates := PWmiVhtRateSet(At);
  Rates^.TlvHeader := Header(WmiTagVhtRateSet, SizeOf(TWmiVhtRateSet));
  Command^.PeerNss := Parameters.PeerNss;
  Command^.PeerBwRxnssOverride := Parameters.PeerBwRxnssOverride;
  if Parameters.VhtCapable <> 0 then
  begin
    { The firmware reads tx_mcs_set as the peer's receive capability. }
    Rates^.TxMaxRate := Parameters.RxMaxRate;
    Rates^.TxMcsSet := Parameters.RxMcsSet;
    Rates^.RxMaxRate := Parameters.TxMaxRate;
    Rates^.RxMcsSet := Parameters.TxMcsSet;
  end;
  Command^.PeerHeMcs := Parameters.PeerHeMcsCount;
  Command^.MinDataRate := Parameters.MinDataRate;
  Inc(At, SizeOf(TWmiVhtRateSet));
  PLongWord(At)^ := Ath11kWmiTlvHeader(WmiTagArrayStruct, Parameters.PeerHeMcsCount * SizeOf(TWmiHeRateSet));
  Inc(At, TlvHeaderSize);
  if Parameters.PeerHeMcsCount > 0 then
    for Index := 0 to Integer(Parameters.PeerHeMcsCount) - 1 do
    begin
      HeRates := PWmiHeRateSet(At);
      HeRates^.TlvHeader := Header(WmiTagHeRateSet, SizeOf(TWmiHeRateSet));
      HeRates^.RxMcsSet := Parameters.PeerHeRxMcsSet[Index];
      HeRates^.TxMcsSet := Parameters.PeerHeTxMcsSet[Index];
      Inc(At, SizeOf(TWmiHeRateSet));
    end;
  Result := Ath11kWmiSend(Wmi, Radio, WmiPeerAssocCmdid, Buffer, Length);
end;

function Ath11kWmiPeerReorderQueueSetup(var Wmi: TAth11kWmi; Radio: Integer; VdevId: LongInt;
  const Address: array of Byte; QueueBus: QWord; Tid, WindowSizeValid: Byte; WindowSize: LongWord): Integer;
var
  Command: PWmiPeerReorderQueueSetupCmd;
  Length: LongWord;
begin
  Command := PWmiPeerReorderQueueSetupCmd(Ath11kWmiCommandBuffer(Wmi, SizeOf(TWmiPeerReorderQueueSetupCmd), Length));
  Command^.TlvHeader := Header(WmiTagReorderQueueSetupCmd, SizeOf(TWmiPeerReorderQueueSetupCmd));
  CopyAddress(Command^.PeerMacaddr, Address);
  Command^.VdevId := LongWord(VdevId);
  Command^.Tid := Tid;
  Command^.QueuePtrLo := LongWord(QueueBus);
  Command^.QueuePtrHi := LongWord(QueueBus shr 32);
  Command^.QueueNo := Tid;
  Command^.BaWindowSizeValid := WindowSizeValid;
  Command^.BaWindowSize := WindowSize;
  Result := Ath11kWmiSend(Wmi, Radio, WmiPeerReorderQueueSetupCmdid, PByte(Command), Length);
end;

function Ath11kWmiVdevInstallKey(var Wmi: TAth11kWmi; Radio: Integer; const Argument: TAth11kInstallKeyArgument): Integer;
var
  Buffer: PByte;
  Command: PWmiVdevInstallKeyCmd;
  Aligned, Length: LongWord;
begin
  Aligned := RoundUp4(Argument.KeyLength);
  if Aligned > SizeOf(Argument.Key) then
    Exit(Ath11kWmiErrorInvalid);
  Buffer := Ath11kWmiCommandBuffer(Wmi, SizeOf(TWmiVdevInstallKeyCmd) + TlvHeaderSize + Aligned, Length);
  if Buffer = nil then
    Exit(Ath11kWmiErrorNoMemory);
  Command := PWmiVdevInstallKeyCmd(Buffer);
  Command^.TlvHeader := Header(WmiTagVdevInstallKeyCmd, SizeOf(TWmiVdevInstallKeyCmd));
  Command^.VdevId := Argument.VdevId;
  CopyAddress(Command^.PeerMacaddr, Argument.Address);
  Command^.KeyIdx := Argument.KeyIndex;
  Command^.KeyFlags := Argument.KeyFlags;
  Command^.KeyCipher := Argument.KeyCipher;
  Command^.KeyLen := Argument.KeyLength;
  Command^.KeyTxmicLen := Argument.TransmitMicLength;
  Command^.KeyRxmicLen := Argument.ReceiveMicLength;
  if Argument.ReceiveSequenceCounter <> 0 then
    MoveMemory(@Command^.KeyRscCounter, @Argument.ReceiveSequenceCounter, SizeOf(TWmiKeySeqCounter));
  PLongWord(Buffer + SizeOf(TWmiVdevInstallKeyCmd))^ := Ath11kWmiTlvHeader(WmiTagArrayByte, Aligned);
  MoveMemory(Buffer + SizeOf(TWmiVdevInstallKeyCmd) + TlvHeaderSize, @Argument.Key[0], Aligned);
  Result := Ath11kWmiSend(Wmi, Radio, WmiVdevInstallKeyCmdid, Buffer, Length);
end;

function Ath11kWmiManagementSend(var Wmi: TAth11kWmi; Radio: Integer; VdevId, DescriptorId: LongWord; Frame: PByte;
  FrameLength: LongWord; FrameBus: QWord; Frequency: LongWord; TransmitParametersValid: Boolean): Integer;
var
  Buffer: PByte;
  Command: PWmiMgmtSendCmd;
  Parameters: PWmiMgmtSendParams;
  Copied, Size, Length: LongWord;
begin
  if FrameLength < WmiMgmtSendDownldLen then
    Copied := FrameLength
  else
    Copied := WmiMgmtSendDownldLen;
  Size := SizeOf(TWmiMgmtSendCmd) + TlvHeaderSize + RoundUp4(Copied);
  if TransmitParametersValid then
    Inc(Size, SizeOf(TWmiMgmtSendParams));
  Buffer := Ath11kWmiCommandBuffer(Wmi, Size, Length);
  if Buffer = nil then
    Exit(Ath11kWmiErrorNoMemory);
  Command := PWmiMgmtSendCmd(Buffer);
  Command^.TlvHeader := Header(WmiTagMgmtTxSendCmd, SizeOf(TWmiMgmtSendCmd));
  Command^.VdevId := VdevId;
  Command^.DescId := DescriptorId;
  Command^.Chanfreq := Frequency;
  Command^.PaddrLo := LongWord(FrameBus);
  Command^.PaddrHi := LongWord(FrameBus shr 32);
  Command^.FrameLen := FrameLength;
  Command^.BufLen := Copied;
  Command^.TxParamsValid := Ord(TransmitParametersValid);
  PLongWord(Buffer + SizeOf(TWmiMgmtSendCmd))^ := Ath11kWmiTlvHeader(WmiTagArrayByte, Copied);
  { ath11k_ce_byte_swap does nothing on a little-endian host. }
  MoveMemory(Buffer + SizeOf(TWmiMgmtSendCmd) + TlvHeaderSize, Frame, Copied);
  if TransmitParametersValid then
  begin
    Parameters := PWmiMgmtSendParams(Buffer + Size - SizeOf(TWmiMgmtSendParams));
    Parameters^.TlvHeader := Header(WmiTagTxSendParams, SizeOf(TWmiMgmtSendParams));
    Parameters^.TxParamsDword1 := Parameters^.TxParamsDword1 or WmiTxParamsDword1CfrCapture;
  end;
  Result := Ath11kWmiSend(Wmi, Radio, WmiMgmtTxSendCmdid, Buffer, Length);
end;

function Ath11kWmiSetPowerSaveMode(var Wmi: TAth11kWmi; Radio: Integer; VdevId: LongInt; Mode: LongWord): Integer;
var
  Command: PWmiPdevSetPsModeCmd;
  Length: LongWord;
begin
  Command := PWmiPdevSetPsModeCmd(Ath11kWmiCommandBuffer(Wmi, SizeOf(TWmiPdevSetPsModeCmd), Length));
  Command^.TlvHeader := Header(WmiTagStaPowersaveModeCmd, SizeOf(TWmiPdevSetPsModeCmd));
  Command^.VdevId := LongWord(VdevId);
  Command^.StaPsMode := Mode;
  Result := Ath11kWmiSend(Wmi, Radio, WmiStaPowersaveModeCmdid, PByte(Command), Length);
end;

function Ath11kWmiStationKeepalive(var Wmi: TAth11kWmi; Radio: Integer; const Argument: TWmiStaKeepaliveArg): Integer;
var
  Buffer: PByte;
  Command: PWmiStaKeepaliveCmd;
  Response: PWmiStaKeepaliveArpResp;
  Length: LongWord;
begin
  Buffer := Ath11kWmiCommandBuffer(Wmi, SizeOf(TWmiStaKeepaliveCmd) + SizeOf(TWmiStaKeepaliveArpResp), Length);
  Command := PWmiStaKeepaliveCmd(Buffer);
  Command^.TlvHeader := Header(WmiTagStaKeepaliveCmd, SizeOf(TWmiStaKeepaliveCmd));
  Command^.VdevId := Argument.VdevId;
  Command^.Enabled := Argument.Enabled;
  Command^.Interval := Argument.Interval;
  Command^.Method := Argument.Method;
  Response := PWmiStaKeepaliveArpResp(Buffer + SizeOf(TWmiStaKeepaliveCmd));
  Response^.TlvHeader := Header(WmiTagStaKeepaliveArpResponse, SizeOf(TWmiStaKeepaliveArpResp));
  if (Argument.Method = WmiStaKeepaliveMethodUnsolicitedArpResponse) or
    (Argument.Method = WmiStaKeepaliveMethodGratuitousArpRequest) then
  begin
    Response^.SrcIp4Addr := Argument.SrcIp4Addr;
    Response^.DestIp4Addr := Argument.DestIp4Addr;
    CopyAddress(Response^.DestMacAddr, Argument.DestMacAddr);
  end;
  Result := Ath11kWmiSend(Wmi, Radio, WmiStaKeepaliveCmdid, Buffer, Length);
end;

function Ath11kWmiWmmUpdate(var Wmi: TAth11kWmi; Radio: Integer; VdevId: LongWord; const Parameters: TWmiWmmParamsAllArg;
  ParameterType: LongWord): Integer;
var
  Command: PWmiVdevSetWmmParamsCmd;
  Argument: PWmiWmmParamsArg;
  Target: PWmiWmmParams;
  Length: LongWord;
  AccessCategory: Integer;
begin
  Command := PWmiVdevSetWmmParamsCmd(Ath11kWmiCommandBuffer(Wmi, SizeOf(TWmiVdevSetWmmParamsCmd), Length));
  Command^.TlvHeader := Header(WmiTagVdevSetWmmParamsCmd, SizeOf(TWmiVdevSetWmmParamsCmd));
  Command^.VdevId := VdevId;
  Command^.WmmParamType := ParameterType;
  for AccessCategory := 0 to WmeNumAc - 1 do
  begin
    case AccessCategory of
      WmeAcBe: Argument := @Parameters.AcBe;
      WmeAcBk: Argument := @Parameters.AcBk;
      WmeAcVi: Argument := @Parameters.AcVi;
    else
      Argument := @Parameters.AcVo;
    end;
    Target := @Command^.WmmParams[AccessCategory];
    Target^.TlvHeader := Header(WmiTagVdevSetWmmParamsCmd, SizeOf(TWmiWmmParams));
    Target^.Aifs := Argument^.Aifs;
    Target^.Cwmin := Argument^.Cwmin;
    Target^.Cwmax := Argument^.Cwmax;
    Target^.Txoplimit := Argument^.Txop;
    Target^.Acm := Argument^.Acm;
    Target^.NoAck := Argument^.NoAck;
  end;
  Result := Ath11kWmiSend(Wmi, Radio, WmiVdevSetWmmParamsCmdid, PByte(Command), Length);
end;

end.
