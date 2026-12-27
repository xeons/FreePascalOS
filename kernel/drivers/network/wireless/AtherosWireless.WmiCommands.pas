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
  WMI-TLV commands, built as wmi-tlv.c's ath10k_wmi_tlv_op_gen_*
  functions build them, pure: each fills Buffer with its TLVs (le16 tag,
  le16 length, the value) and returns the length; the 4-byte command
  header goes in front when it is sent. The station's commands only:
  init, scans, the channel list, the regulatory domain, parameters,
  vdevs, peers, keys, association, power save, keep-alive, WMM, echo,
  suspend and resume. Checked by the host test against the layouts.
}
unit AtherosWireless.WmiCommands;

{$mode objfpc}
{$pointermath on}

interface

uses
  AtherosWireless.WmiConstants;

const
  MaximumScanChannelsCommand = 64;
  MaximumScanSsidsCommand = 16;
  MaximumScanBssids = 4;
  MaximumScanElements = 256;
  MaximumHostMemoryChunks = 16;
  MaximumRateSetEntries = 128;
  TlvHeaderBytes = 4;
  ResourceConfigBytes = 44 * 4;

type
  TWmiAddress = TWmiAddressBytes;

  TWmiChannel = record
    Frequency: LongWord;
    CenterFrequency1: LongWord;
    CenterFrequency2: LongWord;
    Mode: Byte;
    Passive: Boolean;
    AllowIbss: Boolean;
    AllowHt: Boolean;
    AllowVht: Boolean;
    Ht40Plus: Boolean;
    Radar: Boolean;
    MinimumPower: Byte;
    MaximumPower: Byte;
    MaximumRegulatoryPower: Byte;
    MaximumAntennaGain: Byte;
  end;

  THostMemoryChunk = record
    RequestId: LongWord;
    Address: QWord;
    Length: LongWord;
  end;

  TWmiInitParameters = record
    RxFullReorder: Boolean;
    TransmitDataAckRssi: Boolean;
    ExtendedAddress: Boolean;
    ChunkCount: Integer;
    Chunks: array[0..MaximumHostMemoryChunks - 1] of THostMemoryChunk;
  end;

  { wmi_start_scan_arg (ath10k_wmi_start_scan_init's values). }
  TWmiScanParameters = record
    ScanId: LongWord;
    ScanRequestId: LongWord;
    VdevId: LongWord;
    Priority: LongWord;
    NotifyEvents: LongWord;
    DwellActive: LongWord;
    DwellPassive: LongWord;
    MinimumRest: LongWord;
    MaximumRest: LongWord;
    RepeatProbe: LongWord;
    ProbeSpacing: LongWord;
    Idle: LongWord;
    MaximumScanTime: LongWord;
    ProbeDelay: LongWord;
    ControlFlags: LongWord;
    BurstDuration: LongWord;
    ChannelCount: Integer;
    Channels: array[0..MaximumScanChannelsCommand - 1] of LongWord;
    SsidCount: Integer;
    SsidLengths: array[0..MaximumScanSsidsCommand - 1] of Byte;
    Ssids: array[0..MaximumScanSsidsCommand - 1, 0..31] of Byte;
    BssidCount: Integer;
    Bssids: array[0..MaximumScanBssids - 1] of TWmiAddress;
    ElementsLength: Integer;
    Elements: array[0..MaximumScanElements - 1] of Byte;
    MacAddress: TWmiAddress;
    MacMask: TWmiAddress;
  end;

procedure PutLe16(Data: PByte; Value: Word); inline;
procedure PutLe32(Data: PByte; Value: LongWord); inline;
{ A TLV header at Data. }
procedure PutTlv(Data: PByte; Tag, Length: Word); inline;
procedure PutAddress(Data: PByte; const Address: TWmiAddress);
function RoundUp4(Value: LongWord): LongWord; inline;
{ A fixed structure of Length bytes with Tag at Buffer + Position, zeroed;
  its value's address (Position moves past it). }
function StartStructure(Buffer: PByte; var Position: Integer; Tag: Word; Length: Integer): PByte;

function BuildInit(Buffer: PByte; const Parameters: TWmiInitParameters): Integer;
function BuildStartScan(Buffer: PByte; const Scan: TWmiScanParameters): Integer;
function BuildStopScan(Buffer: PByte; RequestId, ScanId, VdevId: LongWord): Integer;
function BuildScanChannelList(Buffer: PByte; const Channels: array of TWmiChannel; Count: Integer): Integer;
function BuildPdevSetRegulatoryDomain(Buffer: PByte; Domain, Domain2Ghz, Domain5Ghz, Control2Ghz,
  Control5Ghz: LongWord): Integer;
function BuildPdevSetParameter(Buffer: PByte; Parameter, Value: LongWord): Integer;
function BuildVdevCreate(Buffer: PByte; VdevId, VdevType, Subtype: LongWord; const Address: TWmiAddress): Integer;
function BuildVdevId(Buffer: PByte; Tag: Word; VdevId: LongWord): Integer;
function BuildVdevStart(Buffer: PByte; VdevId, BeaconInterval, DtimPeriod: LongWord; PmfEnabled: Boolean;
  const Channel: TWmiChannel): Integer;
function BuildVdevUp(Buffer: PByte; VdevId, AssociationId: LongWord; const Bssid: TWmiAddress): Integer;
function BuildVdevSetParameter(Buffer: PByte; VdevId, Parameter, Value: LongWord): Integer;
function BuildScanProbeRequestOui(Buffer: PByte; Oui: LongWord): Integer;
function BuildEcho(Buffer: PByte; Value: LongWord): Integer;
{ ath10k_wmi_tlv_op_gen_adaptive_qcs. }
function BuildAdaptiveOcs(Buffer: PByte; Enable: Boolean): Integer;
{ ath10k_wmi_tlv_op_gen_pdev_set_quiet_mode (vdev_id 0). }
function BuildPdevSetQuietMode(Buffer: PByte; Period, Duration, NextStart, Enabled: LongWord): Integer;
function BuildPdevSuspend(Buffer: PByte; Option: LongWord): Integer;
function BuildPdevResume(Buffer: PByte): Integer;
{ ath10k_wmi_start_scan_init. }
procedure InitializeScanParameters(out Scan: TWmiScanParameters);

implementation

uses
  AtherosWireless.Bytes;

procedure PutLe16(Data: PByte; Value: Word); inline;
begin
  Data[0] := Value and $FF;
  Data[1] := Value shr 8;
end;

procedure PutLe32(Data: PByte; Value: LongWord); inline;
begin
  Data[0] := Value and $FF;
  Data[1] := (Value shr 8) and $FF;
  Data[2] := (Value shr 16) and $FF;
  Data[3] := Value shr 24;
end;

{ struct wmi_tlv: the length first, then the tag (the firmware's header
  word has the tag in its high half). }
procedure PutTlv(Data: PByte; Tag, Length: Word); inline;
begin
  PutLe16(Data, Length);
  PutLe16(Data + 2, Tag);
end;

procedure PutAddress(Data: PByte; const Address: TWmiAddress);
begin
  { wmi_mac_addr: six bytes and two of padding. }
  FillChar(Data^, 8, 0);
  Move(Address[0], Data^, 6);
end;

function RoundUp4(Value: LongWord): LongWord; inline;
begin
  Result := (Value + 3) and not LongWord(3);
end;

function StartStructure(Buffer: PByte; var Position: Integer; Tag: Word; Length: Integer): PByte;
begin
  PutTlv(Buffer + Position, Tag, Length);
  Result := Buffer + Position + TlvHeaderBytes;
  FillChar(Result^, Length, 0);
  Inc(Position, TlvHeaderBytes + Length);
end;

procedure PutWmiChannel(Data: PByte; const Channel: TWmiChannel);
var
  Flags: LongWord;
begin
  { ath10k_wmi_put_wmi_channel (20/40/80 MHz: no second segment). }
  FillChar(Data^, 24, 0);
  Flags := 0;
  if Channel.Passive then
    Flags := Flags or ChannelFlagPassive;
  if Channel.AllowIbss then
    Flags := Flags or ChannelFlagAdhocAllowed;
  if Channel.AllowHt then
    Flags := Flags or ChannelFlagAllowHt;
  if Channel.AllowVht then
    Flags := Flags or ChannelFlagAllowVht;
  if Channel.Ht40Plus then
    Flags := Flags or ChannelFlagHt40Plus;
  if Channel.Radar then
    Flags := Flags or ChannelFlagDfs;
  PutLe32(Data, Channel.Frequency);
  PutLe32(Data + 4, Channel.CenterFrequency1);
  PutLe32(Data + 8, 0);
  { mode shares the flags' first byte. }
  PutLe32(Data + 12, Channel.Mode or Flags);
  Data[16] := Channel.MinimumPower;
  Data[17] := Channel.MaximumPower;
  Data[18] := Channel.MaximumRegulatoryPower;
  Data[19] := 0;
  Data[20] := Channel.MaximumAntennaGain;
  Data[21] := Channel.MaximumPower;
end;

function BuildInit(Buffer: PByte; const Parameters: TWmiInitParameters): Integer;
var
  Command, Config, Chunk: PByte;
  Index: Integer;
  HostCapabilities: LongWord;
begin
  Result := 0;
  Command := StartStructure(Buffer, Result, TagInitCommand, 28);
  PutLe32(Command, WmiAbiVersion0);
  PutLe32(Command + 4, WmiAbiVersion1);
  PutLe32(Command + 8, WmiAbiNamespace0);
  PutLe32(Command + 12, WmiAbiNamespace1);
  PutLe32(Command + 16, WmiAbiNamespace2);
  PutLe32(Command + 20, WmiAbiNamespace3);
  PutLe32(Command + 24, Parameters.ChunkCount);
  { wmi_tlv_resource_config: 41 fields, rx_timeout_pri[4] among them. }
  Config := StartStructure(Buffer, Result, TagResourceConfig, ResourceConfigBytes);
  PutLe32(Config + 0 * 4, TargetVdevs);
  PutLe32(Config + 1 * 4, TargetPeers);
  if Parameters.RxFullReorder then
  begin
    PutLe32(Config + 2 * 4, TargetVdevs);
    PutLe32(Config + 3 * 4, TargetVdevs);
  end;
  PutLe32(Config + 4 * 4, 2);
  PutLe32(Config + 5 * 4, TargetTids);
  PutLe32(Config + 6 * 4, TargetAstSkidLimit);
  PutLe32(Config + 7 * 4, $7);
  PutLe32(Config + 8 * 4, $7);
  PutLe32(Config + 9 * 4, $64);
  PutLe32(Config + 10 * 4, $64);
  PutLe32(Config + 11 * 4, $64);
  PutLe32(Config + 12 * 4, $28);
  PutLe32(Config + 13 * 4, TargetDecapNativeWifi);
  PutLe32(Config + 14 * 4, 4);
  PutLe32(Config + 15 * 4, TargetVdevs);
  PutLe32(Config + 16 * 4, TargetVdevs);
  PutLe32(Config + 17 * 4, 8);
  { num_mcast_groups, num_mcast_table_elems, mcast2ucast_mode: 0. }
  PutLe32(Config + 21 * 4, $400);
  PutLe32(Config + 22 * 4, TargetWdsEntries);
  { dma_burst_size, mac_aggr_delim, rx_skip_defrag..., vow_config: 0. }
  PutLe32(Config + 27 * 4, 2);
  PutLe32(Config + 28 * 4, TargetMsduDescriptors);
  PutLe32(Config + 29 * 4, 2);
  PutLe32(Config + 30 * 4, TargetTdlsVdevs);
  PutLe32(Config + 31 * 4, $20);
  PutLe32(Config + 32 * 4, 2);
  PutLe32(Config + 33 * 4, 5);
  PutLe32(Config + 34 * 4, TargetWowPatterns);
  PutLe32(Config + 35 * 4, 6);
  PutLe32(Config + 36 * 4, 0);
  PutLe32(Config + 37 * 4, 1);
  PutLe32(Config + 38 * 4, 1);
  { wmi_send_separate, num_ocb_vdevs, num_ocb_channels, num_ocb_schedules: 0. }
  HostCapabilities := ResourceFlagManagementBundleCompletion;
  if Parameters.TransmitDataAckRssi then
    HostCapabilities := HostCapabilities or ResourceFlagTransmitAckRssi;
  PutLe32(Config + 43 * 4, HostCapabilities);
  PutTlv(Buffer + Result, TagArrayStruct, Parameters.ChunkCount * (TlvHeaderBytes + 16));
  Inc(Result, TlvHeaderBytes);
  for Index := 0 to Parameters.ChunkCount - 1 do
  begin
    Chunk := StartStructure(Buffer, Result, TagHostMemoryChunk, 16);
    PutLe32(Chunk, Parameters.Chunks[Index].RequestId);
    PutLe32(Chunk + 4, LongWord(Parameters.Chunks[Index].Address));
    PutLe32(Chunk + 8, Parameters.Chunks[Index].Length);
    if Parameters.ExtendedAddress then
      PutLe32(Chunk + 12, LongWord(Parameters.Chunks[Index].Address shr 32));
  end;
end;

procedure InitializeScanParameters(out Scan: TWmiScanParameters);
begin
  FillChar(Scan, SizeOf(Scan), 0);
  Scan.ScanRequestId := 1;
  Scan.Priority := ScanPriorityLow;
  Scan.DwellActive := 50;
  Scan.DwellPassive := 150;
  Scan.MinimumRest := 50;
  Scan.MaximumRest := 500;
  Scan.MaximumScanTime := 20000;
  Scan.ProbeDelay := 5;
  Scan.NotifyEvents := ScanEventStarted or ScanEventCompleted or ScanEventBssChannel or ScanEventForeignChannel or
    ScanEventForeignChannelExit or ScanEventDequeued;
  Scan.ControlFlags := ScanFlagChannelStatisticsEvent;
  Scan.BssidCount := 1;
  FillChar(Scan.Bssids[0], 6, $FF);
end;

function BuildStartScan(Buffer: PByte; const Scan: TWmiScanParameters): Integer;
var
  Command, Value: PByte;
  Index, Length: Integer;
begin
  Result := 0;
  Command := StartStructure(Buffer, Result, TagStartScan, 100);
  { ath10k_wmi_put_start_scan_common. }
  PutLe32(Command, HostScanRequestIdPrefix or Scan.ScanId);
  PutLe32(Command + 4, HostScanRequestorIdPrefix or Scan.ScanRequestId);
  PutLe32(Command + 8, Scan.VdevId);
  PutLe32(Command + 12, Scan.Priority);
  PutLe32(Command + 16, Scan.NotifyEvents);
  PutLe32(Command + 20, Scan.DwellActive);
  PutLe32(Command + 24, Scan.DwellPassive);
  PutLe32(Command + 28, Scan.MinimumRest);
  PutLe32(Command + 32, Scan.MaximumRest);
  PutLe32(Command + 36, Scan.RepeatProbe);
  PutLe32(Command + 40, Scan.ProbeSpacing);
  PutLe32(Command + 44, Scan.Idle);
  PutLe32(Command + 48, Scan.MaximumScanTime);
  PutLe32(Command + 52, Scan.ProbeDelay);
  { WMI-TLV inverts WMI_SCAN_FILTER_PROBE_REQ. }
  PutLe32(Command + 56, Scan.ControlFlags xor ScanFlagFilterProbeRequest);
  PutLe32(Command + 60, Scan.BurstDuration);
  PutLe32(Command + 64, Scan.ChannelCount);
  PutLe32(Command + 68, Scan.BssidCount);
  PutLe32(Command + 72, Scan.SsidCount);
  PutLe32(Command + 76, Scan.ElementsLength);
  PutLe32(Command + 80, 3);
  PutAddress(Command + 84, Scan.MacAddress);
  PutAddress(Command + 92, Scan.MacMask);
  PutTlv(Buffer + Result, TagArrayUint32, Scan.ChannelCount * 4);
  Inc(Result, TlvHeaderBytes);
  for Index := 0 to Scan.ChannelCount - 1 do
  begin
    PutLe32(Buffer + Result, Scan.Channels[Index]);
    Inc(Result, 4);
  end;
  PutTlv(Buffer + Result, TagArrayFixedStruct, Scan.SsidCount * 36);
  Inc(Result, TlvHeaderBytes);
  for Index := 0 to Scan.SsidCount - 1 do
  begin
    Value := Buffer + Result;
    FillChar(Value^, 36, 0);
    PutLe32(Value, Scan.SsidLengths[Index]);
    Move(Scan.Ssids[Index, 0], Value[4], Scan.SsidLengths[Index]);
    Inc(Result, 36);
  end;
  PutTlv(Buffer + Result, TagArrayFixedStruct, Scan.BssidCount * 8);
  Inc(Result, TlvHeaderBytes);
  for Index := 0 to Scan.BssidCount - 1 do
  begin
    PutAddress(Buffer + Result, Scan.Bssids[Index]);
    Inc(Result, 8);
  end;
  Length := RoundUp4(Scan.ElementsLength);
  PutTlv(Buffer + Result, TagArrayByte, Length);
  Inc(Result, TlvHeaderBytes);
  FillChar((Buffer + Result)^, Length, 0);
  if Scan.ElementsLength > 0 then
    Move(Scan.Elements[0], (Buffer + Result)^, Scan.ElementsLength);
  Inc(Result, Length);
end;

function BuildStopScan(Buffer: PByte; RequestId, ScanId, VdevId: LongWord): Integer;
var
  Command: PByte;
begin
  Result := 0;
  Command := StartStructure(Buffer, Result, TagStopScan, 16);
  PutLe32(Command, RequestId or HostScanRequestorIdPrefix);
  PutLe32(Command + 4, ScanId or HostScanRequestIdPrefix);
  PutLe32(Command + 8, ScanStopOne);
  PutLe32(Command + 12, VdevId);
end;

function BuildScanChannelList(Buffer: PByte; const Channels: array of TWmiChannel; Count: Integer): Integer;
var
  Command: PByte;
  Index: Integer;
begin
  Result := 0;
  Command := StartStructure(Buffer, Result, TagScanChannelList, 4);
  PutLe32(Command, Count);
  PutTlv(Buffer + Result, TagArrayStruct, Count * (TlvHeaderBytes + 24));
  Inc(Result, TlvHeaderBytes);
  for Index := 0 to Count - 1 do
    PutWmiChannel(StartStructure(Buffer, Result, TagChannel, 24), Channels[Index]);
end;

function BuildPdevSetRegulatoryDomain(Buffer: PByte; Domain, Domain2Ghz, Domain5Ghz, Control2Ghz,
  Control5Ghz: LongWord): Integer;
var
  Command: PByte;
begin
  Result := 0;
  Command := StartStructure(Buffer, Result, TagPdevSetRegulatoryDomain, 24);
  PutLe32(Command + 4, Domain);
  PutLe32(Command + 8, Domain2Ghz);
  PutLe32(Command + 12, Domain5Ghz);
  PutLe32(Command + 16, Control2Ghz);
  PutLe32(Command + 20, Control5Ghz);
end;

function BuildPdevSetParameter(Buffer: PByte; Parameter, Value: LongWord): Integer;
var
  Command: PByte;
begin
  Result := 0;
  Command := StartStructure(Buffer, Result, TagPdevSetParameter, 12);
  PutLe32(Command + 4, Parameter);
  PutLe32(Command + 8, Value);
end;

function BuildVdevCreate(Buffer: PByte; VdevId, VdevType, Subtype: LongWord; const Address: TWmiAddress): Integer;
var
  Command: PByte;
begin
  Result := 0;
  Command := StartStructure(Buffer, Result, TagVdevCreate, 20);
  PutLe32(Command, VdevId);
  PutLe32(Command + 4, VdevType);
  PutLe32(Command + 8, Subtype);
  PutAddress(Command + 12, Address);
end;

function BuildVdevId(Buffer: PByte; Tag: Word; VdevId: LongWord): Integer;
begin
  Result := 0;
  PutLe32(StartStructure(Buffer, Result, Tag, 4), VdevId);
end;

function BuildVdevStart(Buffer: PByte; VdevId, BeaconInterval, DtimPeriod: LongWord; PmfEnabled: Boolean;
  const Channel: TWmiChannel): Integer;
var
  Command: PByte;
  Flags: LongWord;
begin
  Result := 0;
  Flags := 0;
  if PmfEnabled then
    Flags := Flags or VdevStartPmfEnabled;
  Command := StartStructure(Buffer, Result, TagVdevStartRequest, 72);
  PutLe32(Command, VdevId);
  PutLe32(Command + 8, BeaconInterval);
  PutLe32(Command + 12, DtimPeriod);
  PutLe32(Command + 16, Flags);
  PutWmiChannel(StartStructure(Buffer, Result, TagChannel, 24), Channel);
  { The P2P NoA descriptors: none. }
  PutTlv(Buffer + Result, TagArrayStruct, 0);
  Inc(Result, TlvHeaderBytes);
end;

function BuildVdevUp(Buffer: PByte; VdevId, AssociationId: LongWord; const Bssid: TWmiAddress): Integer;
var
  Command: PByte;
begin
  Result := 0;
  Command := StartStructure(Buffer, Result, TagVdevUp, 16);
  PutLe32(Command, VdevId);
  PutLe32(Command + 4, AssociationId);
  PutAddress(Command + 8, Bssid);
end;

function BuildVdevSetParameter(Buffer: PByte; VdevId, Parameter, Value: LongWord): Integer;
var
  Command: PByte;
begin
  Result := 0;
  Command := StartStructure(Buffer, Result, TagVdevSetParameter, 12);
  PutLe32(Command, VdevId);
  PutLe32(Command + 4, Parameter);
  PutLe32(Command + 8, Value);
end;

function BuildScanProbeRequestOui(Buffer: PByte; Oui: LongWord): Integer;
begin
  Result := 0;
  PutLe32(StartStructure(Buffer, Result, TagScanProbeRequestOui, 4), Oui);
end;

function BuildAdaptiveOcs(Buffer: PByte; Enable: Boolean): Integer;
var
  Command: PByte;
begin
  Result := 0;
  Command := StartStructure(Buffer, Result, TagAdaptiveOcs, 4);
  PutLe32(Command, Ord(Enable));
end;

function BuildPdevSetQuietMode(Buffer: PByte; Period, Duration, NextStart, Enabled: LongWord): Integer;
var
  Command: PByte;
begin
  Result := 0;
  Command := StartStructure(Buffer, Result, TagPdevSetQuiet, 20);
  PutLe32(Command, 0);
  PutLe32(Command + 4, Period);
  PutLe32(Command + 8, Duration);
  PutLe32(Command + 12, NextStart);
  PutLe32(Command + 16, Enabled);
end;

function BuildEcho(Buffer: PByte; Value: LongWord): Integer;
begin
  Result := 0;
  PutLe32(StartStructure(Buffer, Result, TagEchoCommand, 4), Value);
end;

function BuildPdevSuspend(Buffer: PByte; Option: LongWord): Integer;
var
  Command: PByte;
begin
  Result := 0;
  Command := StartStructure(Buffer, Result, TagPdevSuspend, 8);
  PutLe32(Command + 4, Option);
end;

function BuildPdevResume(Buffer: PByte): Integer;
begin
  Result := 0;
  StartStructure(Buffer, Result, TagPdevResume, 4);
end;

end.
