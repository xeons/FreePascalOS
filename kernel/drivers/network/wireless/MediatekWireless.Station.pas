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

  Translated in part from Linux's mt76 driver
  (drivers/net/wireless/mediatek/mt76), licensed BSD-3-Clause-Clear:

  The Clear BSD License

  Copyright (c) 2020-2025 MediaTek Inc.
  All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted (subject to the limitations in the
  disclaimer below) provided that the following conditions are met:

   * Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer.

   * Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in the
     documentation and/or other materials provided with the distribution.

   * Neither the name of MediaTek Inc. nor the names of its contributors
     may be used to endorse or promote products derived from this
     software without specific prior written permission.

  NO EXPRESS OR IMPLIED LICENSES TO ANY PARTY'S PATENT RIGHTS ARE GRANTED
  BY THIS LICENSE. THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND
  CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING,
  BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND
  FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE
  COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT,
  INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT
  NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF
  USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON
  ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF
  THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
}

{
  The MediaTek adapter as a station for the 802.11 layer (the routines
  of TWirelessDriverRoutines), after mt7921's mac80211 callbacks:

    - scans: the firmware's hardware scan (mt7921_hw_scan ->
      mt76_connac_mcu_hw_scan), beacons and probe responses arriving as
      frames, the end from MCU_EVENT_SCAN_DONE (which also carries the
      country the firmware heard: WirelessRegulatoryHint);
    - joining: the channel (CHANNEL_SWITCH), the access point's station
      record (mt7921_mac_sta_add), remain-on-channel "join" around the
      authentication and association frames (mt7921_mgd_prepare_tx);
    - association: the BSS (mt76_connac_mcu_uni_add_bss with its RLM
      record), the access point's record with its HT/VHT capabilities
      (state ASSOC), the BSS's own record, the beacon filter
      (mt7921_mcu_set_beacon_filter), the EDCA parameters; the join ROC
      held until the port is authorized;
    - leaving: the records removed, the BSS deactivated;
    - the data path: each frame copied into a token buffer behind its
      TXD and TXP; tokens come back with the firmware's transmit-free
      reports; received frames parsed from their RXD, the CCMP/GCMP
      header rebuilt from the IV so the layer checks the packet numbers;
    - keys (STA_REC_KEY_V2 on the access point's entry), power save
      (UNI_BSS_INFO_PS), the radio (MAC_INIT_CTRL).

  Beacon loss comes from the firmware (MCU_EVENT_BSS_BEACON_LOSS).
}
unit MediatekWireless.Station;

{$mode objfpc}
{$pointermath on}

interface

uses
  Wireless.Adapters,
  MediatekWireless.Messages,
  MediatekWireless.Commands,
  MediatekWireless.MacDescriptors,
  MediatekWireless.Adapter;

function MediatekStartScan(Context: Pointer; const Request: TWirelessScanRequest): Boolean;
procedure MediatekStopScan(Context: Pointer);
function MediatekJoin(Context: Pointer; const Join: TWirelessJoin): Boolean;
procedure MediatekLeave(Context: Pointer);
function MediatekAssociated(Context: Pointer; const Association: TWirelessAssociation): Boolean;
procedure MediatekPortAuthorized(Context: Pointer; Authorized: Boolean);
function MediatekTransmitManagement(Context: Pointer; Frame: PByte; Length: Integer): Boolean;
function MediatekTransmitData(Context: Pointer; Frame: PByte; Length: Integer; Flags: LongWord): Boolean;
function MediatekSetKey(Context: Pointer; const Key: TWirelessKey): Boolean;
procedure MediatekRemoveKeys(Context: Pointer);
function MediatekSetRadio(Context: Pointer; Enabled: Boolean): Boolean;
procedure MediatekSetPowerSave(Context: Pointer; Enabled: Boolean);
procedure MediatekGetLinkInfo(Context: Pointer; out Info: TWirelessLinkInfo);

{ Sends a management frame the driver built (protected when it is a
  robust one and management frame protection is on); any level. }
function SendMediatekManagement(Adapter: PMediatekAdapter; Frame: PByte; Length: Integer): Boolean;
{ A frame with its descriptor's fields given (the access point's
  routing); dispatch level or below. }
function TransmitDescribedFrame(Adapter: PMediatekAdapter; Frame: PByte; Length: Integer;
  const Description: TTransmitDescription): Boolean;
{ Remain-on-channel of the ROC kind (P2P), and its end. }
function RequestRemainOnChannel(Adapter: PMediatekAdapter; const Channel: TMediatekChannel;
  Milliseconds: LongWord): Boolean;
procedure ReleaseRemainOnChannel(Adapter: PMediatekAdapter);

{ The device's handlers (dispatch level). }
procedure HandleMediatekEvent(Context: Pointer; const Event: TMcuEvent);
procedure HandleMediatekPacket(Context: Pointer; PacketType: Byte; Data: PByte; Length: Integer);

implementation

uses
  Runtime.Memory,
  Kernel.Events,
  Kernel.Clock,
  IntelWireless.Bytes,
  Wireless.Definitions,
  Wireless.Devices,
  MediatekWireless.HighEfficiency,
  MediatekWireless.Device,
  MediatekWireless.BringUp,
  MediatekWireless.Country,
  MediatekWireless.BlockAck,
  MediatekWireless.BlockAckCommands,
  Debug.Output;

const
  RocJoinMilliseconds = 3000;
  RocWaitMilliseconds = 1000;

function Send(Adapter: PMediatekAdapter; Command: LongWord; Length: Integer; Wait: Boolean): Boolean;
var
  Status: LongInt;
begin
  Result := (Length > 0) and SendMcu(@Adapter^.Device, Command, @Adapter^.CommandBuffer[0], Length, Wait, Status) and
    (Status = 0);
end;

procedure Clear(Adapter: PMediatekAdapter);
begin
  FillChar(Adapter^.CommandBuffer, SizeOf(Adapter^.CommandBuffer), 0);
end;

procedure Report(Adapter: PMediatekAdapter; Text: PChar);
begin
  SayDevice(@Adapter^.Device, Text);
  SayEnd;
end;

{ --- Scans ---------------------------------------------------------------------- }

function MediatekStartScan(Context: Pointer; const Request: TWirelessScanRequest): Boolean;
var
  Adapter: PMediatekAdapter;
  Channels: array[0..63] of TMediatekChannel;
  Ssids: array[0..3] of ShortString;
  Elements: array[0..ScanIeCapacity - 1] of Byte;
  ElementsLength, Index, Count, SsidCount: Integer;
  Has24, Active: Boolean;
  Buffer: PByte;
begin
  Adapter := PMediatekAdapter(Context);
  Result := False;
  if not Adapter^.Running or Adapter^.ScanRunning then
    Exit;
  ApplyCountry(Adapter, False);
  Count := 0;
  Has24 := False;
  Active := False;
  for Index := 0 to Request.ChannelCount - 1 do
  begin
    if Count >= Length(Channels) then
      Break;
    Channels[Count] := MediatekChannelOf(Request.Frequencies[Index], 20, 0);
    if Channels[Count].Band = 1 then
      Has24 := True;
    if not Request.Passive[Index] then
      Active := True;
    Inc(Count);
  end;
  if Count = 0 then
    Exit;
  SsidCount := 0;
  for Index := 0 to Request.SsidCount - 1 do
    if (Index < 4) and (Request.SsidLengths[Index] > 0) then
    begin
      Ssids[SsidCount][0] := Char(Request.SsidLengths[Index]);
      Move(Request.Ssids[Index][0], Ssids[SsidCount][1], Request.SsidLengths[Index]);
      Inc(SsidCount);
    end;
  { The probe request's elements after the SSID: mac80211 gives the
    supported rates first; the layer's elements follow. One set for
    every channel: the 2.4 GHz rates when 2.4 GHz is scanned. }
  ElementsLength := 0;
  if Has24 then
  begin
    Elements[0] := 1;
    Elements[1] := 8;
    Elements[2] := $82;
    Elements[3] := $84;
    Elements[4] := $8B;
    Elements[5] := $96;
    Elements[6] := 12;
    Elements[7] := 18;
    Elements[8] := 24;
    Elements[9] := 36;
    Elements[10] := 50;
    Elements[11] := 4;
    Elements[12] := 48;
    Elements[13] := 72;
    Elements[14] := 96;
    Elements[15] := 108;
    ElementsLength := 16;
  end
  else
  begin
    Elements[0] := 1;
    Elements[1] := 8;
    Elements[2] := $8C;
    Elements[3] := 18;
    Elements[4] := $98;
    Elements[5] := 36;
    Elements[6] := $B0;
    Elements[7] := 72;
    Elements[8] := 96;
    Elements[9] := 108;
    ElementsLength := 10;
  end;
  if Request.ProbeElementsLength + ElementsLength <= ScanIeCapacity then
  begin
    Move(Request.ProbeElements[0], Elements[ElementsLength], Request.ProbeElementsLength);
    Inc(ElementsLength, Request.ProbeElementsLength);
  end;
  Adapter^.ScanSequence := (Adapter^.ScanSequence + 1) and $7F;
  Buffer := @Adapter^.CommandBuffer[0];
  FillChar(Buffer^, ScanRequestBytes, 0);
  BuildScanRequest(Buffer, Adapter^.ScanSequence, BssIndex, Active, Ssids, SsidCount, Channels, Count,
    @Elements[0], ElementsLength);
  Adapter^.ScanRunning := True;
  Result := Send(Adapter, McuCeCommand(McuCeStartScan), ScanRequestBytes, False);
  if not Result then
  begin
    Adapter^.ScanRunning := False;
    Report(Adapter, 'the scan request was not sent');
  end;
end;

procedure MediatekStopScan(Context: Pointer);
var
  Adapter: PMediatekAdapter;
begin
  Adapter := PMediatekAdapter(Context);
  if not Adapter^.ScanRunning then
    Exit;
  Clear(Adapter);
  Send(Adapter, McuCeCommand(McuCeCancelScan), BuildCancelScan(@Adapter^.CommandBuffer[0], Adapter^.ScanSequence),
    False);
  Adapter^.ScanRunning := False;
  WirelessScanFinished(Adapter^.Wireless, True);
end;

{ --- Remain on channel ------------------------------------------------------------ }

function AcquireRoc(Adapter: PMediatekAdapter; const Channel: TMediatekChannel; Milliseconds: LongWord;
  RequestType: Byte): Boolean;
begin
  if Adapter^.RocActive and Adapter^.RocGranted and (UptimeMilliseconds + 200 < Adapter^.RocUntil) then
    Exit(True);
  Adapter^.RocToken := Adapter^.RocToken + 1;
  Adapter^.RocGranted := False;
  ResetEvent(Adapter^.RocDone);
  Clear(Adapter);
  Result := Send(Adapter, McuUniCommand(McuUniRoc), BuildRoc(@Adapter^.CommandBuffer[0], BssIndex, Adapter^.RocToken,
    Channel, Milliseconds, RequestType), False);
  if not Result then
    Exit;
  Adapter^.RocActive := True;
  Adapter^.RocRequested := UptimeMilliseconds;
  Adapter^.RocKind := RequestType;
  WaitForEventWithOptions(Adapter^.RocDone, RocWaitMilliseconds, False);
  Result := Adapter^.RocGranted;
  if Result then
  begin
    { Diagnostics for the join's timing (SAE needs the channel through
      commit and confirm). }
    SayDevice(@Adapter^.Device, 'remain-on-channel (');
    if RequestType = RocRequestJoin then
      DebugWrite('join')
    else
      DebugWrite('listen');
    DebugWrite(') granted after ');
    DebugWriteDecimal(UptimeMilliseconds - Adapter^.RocRequested);
    DebugWrite(' ms, until ');
    if Adapter^.RocUntil > UptimeMilliseconds then
      DebugWriteDecimal(Adapter^.RocUntil - UptimeMilliseconds)
    else
      DebugWriteDecimal(0);
    DebugWrite(' ms from now');
    SayEnd;
  end;
  if not Result then
  begin
    Report(Adapter, 'remain-on-channel was not granted in time');
    Clear(Adapter);
    Send(Adapter, McuUniCommand(McuUniRoc), BuildAbortRoc(@Adapter^.CommandBuffer[0], BssIndex, Adapter^.RocToken),
      False);
    Adapter^.RocActive := False;
  end;
end;

procedure AbortRoc(Adapter: PMediatekAdapter);
begin
  if not Adapter^.RocActive then
    Exit;
  Adapter^.RocActive := False;
  Adapter^.RocGranted := False;
  Clear(Adapter);
  Send(Adapter, McuUniCommand(McuUniRoc), BuildAbortRoc(@Adapter^.CommandBuffer[0], BssIndex, Adapter^.RocToken),
    False);
end;

function RequestRemainOnChannel(Adapter: PMediatekAdapter; const Channel: TMediatekChannel;
  Milliseconds: LongWord): Boolean;
begin
  AbortRoc(Adapter);
  Adapter^.Channel := Channel;
  Result := AcquireRoc(Adapter, Channel, Milliseconds, RocRequestRemainOnChannel);
end;

procedure ReleaseRemainOnChannel(Adapter: PMediatekAdapter);
begin
  AbortRoc(Adapter);
end;

{ --- Station records ------------------------------------------------------------- }

function FindElement(Elements: PByte; Length: Integer; Id: Byte; out Body: PByte; out BodyLength: Integer): Boolean;
var
  Offset: Integer;
begin
  Offset := 0;
  while Offset + 2 <= Length do
  begin
    if Offset + 2 + Elements[Offset + 1] > Length then
      Break;
    if Elements[Offset] = Id then
    begin
      Body := Elements + Offset + 2;
      BodyLength := Elements[Offset + 1];
      Exit(True);
    end;
    Inc(Offset, 2 + Elements[Offset + 1]);
  end;
  Body := nil;
  BodyLength := 0;
  Result := False;
end;

function LegacyRatesOf(Adapter: PMediatekAdapter; Rates: LongWord): Word;
begin
  if Adapter^.Channel.Band = 1 then
    Result := ((Rates shr 4) and $FF) shl 6 or (Rates and $0F)
  else
    Result := (Rates and $FF) shl 6;
end;

function PhyTypeOf(Adapter: PMediatekAdapter; Ht, Vht: Boolean; He: Boolean = False): Byte;
begin
  if Adapter^.Channel.Band = 1 then
    Result := PhyTypeHrDsss or PhyTypeErp
  else
    Result := PhyTypeOfdm;
  if Ht then
    Result := Result or PhyTypeHt;
  if Vht and (Adapter^.Channel.Band <> 1) then
    Result := Result or PhyTypeVht;
  if He then
    Result := Result or PhyTypeHe;
end;

procedure PrepareStation(Adapter: PMediatekAdapter; out Station: TStationRecordParameters; Enable: Boolean;
  State: Byte);
begin
  FillChar(Station, SizeOf(Station), 0);
  Station.BssIndex := BssIndex;
  Station.OwnMacIndex := OwnMacIndex;
  Station.WlanIndex := AccessPointWlanIndex;
  Station.Enable := Enable;
  Station.Newly := State <> StationStateAssociated;
  Station.HasPeer := True;
  { The peer is the access point, or a P2P group owner. }
  if Adapter^.Mode = WirelessModePeerToPeerClient then
    Station.ConnectionType := ConnectionP2pGroupOwner
  else
    Station.ConnectionType := ConnectionInfraAccessPoint;
  Station.State := State;
  Move(Adapter^.Bssid[0], Station.Address[0], 6);
  Station.BasicRates := Adapter^.BasicRates and $FFFF;
  Station.LegacyRates := LegacyRatesOf(Adapter, Adapter^.SupportedRates);
  Station.PhyType := PhyTypeOf(Adapter, False, False);
  Station.ReceiveStreams := 1;
  Station.WeAreStation := True;
end;

function SendStation(Adapter: PMediatekAdapter; const Station: TStationRecordParameters): Boolean;
begin
  Clear(Adapter);
  Result := Send(Adapter, McuUniCommand(McuUniStationRecord), BuildStationRecord(@Adapter^.CommandBuffer[0],
    SizeOf(Adapter^.CommandBuffer), Station), True);
end;

{ The BSS's own entry (mt7921_mcu_sta_update with no station). }
function SendBssEntry(Adapter: PMediatekAdapter; Enable: Boolean; State: Byte): Boolean;
var
  Station: TStationRecordParameters;
begin
  FillChar(Station, SizeOf(Station), 0);
  Station.BssIndex := BssIndex;
  Station.OwnMacIndex := OwnMacIndex;
  Station.WlanIndex := BssWlanIndex;
  Station.Enable := Enable;
  Station.Newly := True;
  Station.State := State;
  Station.WeAreStation := True;
  Move(Adapter^.Bssid[0], Station.Address[0], 6);
  Result := SendStation(Adapter, Station);
end;

function SendBss(Adapter: PMediatekAdapter; Enable: Boolean; BeaconInterval: Word; DtimPeriod: Byte;
  Qos: Boolean; He: Boolean = False; ColorEnabled: Boolean = False; Color: Byte = 0): Boolean;
var
  Bss: TBssParameters;
  OwnHe: Boolean;
begin
  OwnHe := Adapter^.OwnHe.Present;
  FillChar(Bss, SizeOf(Bss), 0);
  Bss.BssIndex := BssIndex;
  Bss.OwnMacIndex := OwnMacIndex;
  Bss.Active := True;
  if Adapter^.Mode = WirelessModePeerToPeerClient then
    Bss.ConnectionType := ConnectionP2pClient
  else
    Bss.ConnectionType := ConnectionInfraStation;
  Bss.ConnectionState := Ord(not Enable);
  Move(Adapter^.Bssid[0], Bss.Bssid[0], 6);
  Bss.BroadcastWlanIndex := BssWlanIndex;
  Bss.StationWlanIndex := BssWlanIndex;
  Bss.BeaconInterval := BeaconInterval;
  Bss.DtimPeriod := DtimPeriod;
  Bss.Qos := Qos;
  case Adapter^.Channel.Band of
    1:
      begin
        Bss.PhyMode := PhyModeB or PhyModeG;
        if not Adapter^.NoHt then
          Bss.PhyMode := Bss.PhyMode or PhyModeGn;
        if OwnHe then
          Bss.PhyMode := Bss.PhyMode or PhyModeAx24;
      end;
    3:
      begin
        Bss.PhyMode := PhyModeA or PhyModeAn or PhyModeAc or PhyModeAx5;
        Bss.PhyModeExtended := PhyModeExtAx6;
      end;
  else
    Bss.PhyMode := PhyModeA;
    if not Adapter^.NoHt then
      Bss.PhyMode := Bss.PhyMode or PhyModeAn;
    if not Adapter^.NoVht then
      Bss.PhyMode := Bss.PhyMode or PhyModeAc;
    if OwnHe then
      Bss.PhyMode := Bss.PhyMode or PhyModeAx5;
  end;
  Bss.NonHtBasicPhy := PhyTypeOf(Adapter, not Adapter^.NoHt, not Adapter^.NoVht, OwnHe);
  Clear(Adapter);
  Result := Send(Adapter, McuUniCommand(McuUniBssInfo), BuildBssBasic(@Adapter^.CommandBuffer[0], Bss, True), True);
  if Result and He and OwnHe then
  begin
    { The access point does HE: its HE basic record and BSS colour. }
    Clear(Adapter);
    Result := Send(Adapter, McuUniCommand(McuUniBssInfo), BuildBssHe(@Adapter^.CommandBuffer[0], BssIndex, Enable,
      ColorEnabled, Color, Adapter^.OwnHe), True);
  end;
  if Result and Enable then
  begin
    Clear(Adapter);
    Result := Send(Adapter, McuUniCommand(McuUniBssInfo), BuildBssRlm(@Adapter^.CommandBuffer[0], BssIndex,
      Adapter^.Channel, Adapter^.AntennaMask, Adapter^.AntennaMask), True);
  end;
end;

function SwitchChannel(Adapter: PMediatekAdapter; const Channel: TMediatekChannel): Boolean;
begin
  Clear(Adapter);
  Result := Send(Adapter, McuExtCommand($08), BuildChannelInfo(@Adapter^.CommandBuffer[0], Channel,
    Adapter^.AntennaMask, SwitchNormal, True), True);
end;

{ --- Joining ---------------------------------------------------------------------- }

function LowestBit(Value: LongWord): Integer;
begin
  Result := 0;
  if Value = 0 then
    Exit;
  while (Value and 1) = 0 do
  begin
    Value := Value shr 1;
    Inc(Result);
  end;
end;

function MediatekJoin(Context: Pointer; const Join: TWirelessJoin): Boolean;
var
  Adapter: PMediatekAdapter;
  Station: TStationRecordParameters;
begin
  Adapter := PMediatekAdapter(Context);
  Result := False;
  if not Adapter^.Running then
    Exit;
  if Adapter^.Joined then
    MediatekLeave(Context);
  ApplyCountry(Adapter, False);
  Adapter^.Bssid := Join.Bssid;
  Adapter^.Channel := MediatekChannelOf(Join.Frequency, 20, 0);
  Adapter^.BasicRates := Join.BasicRates;
  Adapter^.SupportedRates := Join.SupportedRates;
  Adapter^.BasicRateIndex := LowestBit(Join.BasicRates);
  Adapter^.PairwiseKey := False;
  Adapter^.HaveCcmpKey := False;
  if not SwitchChannel(Adapter, Adapter^.Channel) then
  begin
    Report(Adapter, 'CHANNEL_SWITCH for the access point failed');
    Exit;
  end;
  { mt7921_mac_sta_add: the access point's entry, state NONE. }
  PrepareStation(Adapter, Station, True, StationStateNone);
  if not SendStation(Adapter, Station) then
  begin
    Report(Adapter, 'the access point''s station record was refused');
    Exit;
  end;
  Adapter^.Joined := True;
  Adapter^.Associated := False;
  Result := True;
  SayDevice(@Adapter^.Device, 'joining on channel ');
  DebugWriteDecimal(Adapter^.Channel.Channel);
  SayEnd;
end;

procedure MediatekLeave(Context: Pointer);
var
  Adapter: PMediatekAdapter;
  Station: TStationRecordParameters;
begin
  Adapter := PMediatekAdapter(Context);
  if not Adapter^.Joined then
    Exit;
  AbortRoc(Adapter);
  EndMediatekBlockAckSessions(Adapter);
  if Adapter^.Associated then
  begin
    { mt7921_mcu_set_beacon_filter(false): SET_BSS_ABORT, other BSS's
      beacons back. }
    Clear(Adapter);
    Send(Adapter, McuCeCommand(McuCeSetBssAbort), BuildBssAbort(@Adapter^.CommandBuffer[0], BssIndex), False);
    Clear(Adapter);
    Send(Adapter, McuCeCommand(McuCeSetRxFilter), BuildRxFilter(@Adapter^.CommandBuffer[0], 0, RxFilterBitClear,
      RxFilterDropOtherBeacon), False);
  end;
  { mt7921_mac_sta_remove. }
  PrepareStation(Adapter, Station, False, StationStateNone);
  SendStation(Adapter, Station);
  if Adapter^.Associated then
    SendBss(Adapter, False, 100, 1, False);
  Adapter^.Joined := False;
  Adapter^.Associated := False;
  Adapter^.PairwiseKey := False;
  Adapter^.HaveCcmpKey := False;
end;

function MediatekAssociated(Context: Pointer; const Association: TWirelessAssociation): Boolean;
var
  Adapter: PMediatekAdapter;
  Station: TStationRecordParameters;
  Body: PByte;
  BodyLength, Index: Integer;
  Width: LongWord;
  OwnHt: Word;
  PeerHe: THeCapabilities;
  UseHe, ColorEnabled: Boolean;
  Color: Byte;
begin
  Adapter := PMediatekAdapter(Context);
  Result := False;
  if not Adapter^.Joined then
    Exit;
  { HE when the layer chose it and the access point's element reads. }
  UseHe := Association.UseHe and Adapter^.OwnHe.Present and FindExtensionElement(Association.BssElements,
    Association.BssElementsLength, ExtensionHeCapabilities, Body, BodyLength) and
    ParseHeCapabilities(Body, BodyLength, PeerHe);
  ColorEnabled := False;
  Color := 0;
  if UseHe and FindExtensionElement(Association.BssElements, Association.BssElementsLength, ExtensionHeOperation,
    Body, BodyLength) then
    ColorEnabled := ParseHeOperationColor(Body, BodyLength, Color);
  Width := Association.ChannelWidth;
  if (Width > 40) and (Adapter^.NoVht or not Association.UseVht) and not (UseHe and
    (FrequencyBand(Association.Frequency) = Band6Gigahertz)) then
    Width := 40;
  if (Width > 20) and (Adapter^.NoHt or not Association.UseHt) and not UseHe then
    Width := 20;
  if (Width = 160) and (Adapter^.Device.Model^.Chip <> 2) then
    Width := 80;
  Adapter^.Channel := MediatekChannelOf(Association.Frequency, Width, Association.CenterFrequency);
  Adapter^.ManagementProtection := Association.UseManagementProtection;
  if Width > 20 then
    SwitchChannel(Adapter, Adapter^.Channel);
  { mt7921_mac_sta_event(ASSOC): the BSS, then the access point's entry. }
  if not SendBss(Adapter, True, Association.BeaconInterval, Association.DtimPeriod, Association.UseQos, UseHe,
    ColorEnabled, Color) then
  begin
    Report(Adapter, 'the BSS record was refused');
    Exit;
  end;
  PrepareStation(Adapter, Station, True, StationStateAssociated);
  Station.AssociationId := Association.AssociationId;
  Station.Qos := Association.UseQos;
  Station.BasicRates := Association.BasicRates and $FFFF;
  Station.LegacyRates := LegacyRatesOf(Adapter, Association.SupportedRates);
  if Association.UseHt and not Adapter^.NoHt and FindElement(Association.BssElements, Association.BssElementsLength,
    45, Body, BodyLength) and (BodyLength >= 26) then
  begin
    Station.UseHt := True;
    OwnHt := GetWord(@Adapter^.Capabilities.HtCapabilities[0], 2);
    { What both sides do (mac80211's intersection, roughly): LDPC, the
      width, SGI, STBC as the peer has them and we do. }
    Station.HtCapability := GetWord(Body, 0) and (OwnHt or $0300);
    Station.HtAmpduParameters := Body[2];
    for Index := 0 to 9 do
      Station.HtMcs[Index] := Body[3 + Index] and Adapter^.Capabilities.HtCapabilities[5 + Index];
  end;
  if Station.UseHt and Association.UseVht and not Adapter^.NoVht and FindElement(Association.BssElements,
    Association.BssElementsLength, 191, Body, BodyLength) and (BodyLength >= 12) then
  begin
    Station.UseVht := True;
    Station.VhtCapability := GetLong(Body, 0);
    Station.VhtRxMcsMap := GetWord(Body, 4);
    Station.VhtTxMcsMap := GetWord(Body, 8);
    Station.ReceiveStreams := 1;
    if (Station.VhtRxMcsMap and $000C) <> $000C then
      Station.ReceiveStreams := 2;
  end;
  if UseHe then
  begin
    Station.UseHe := True;
    IntersectHeCapabilities(PeerHe, Adapter^.OwnHe, Station.He);
    if (Station.He.ReceiveMcs80 and $000C) <> $000C then
      Station.ReceiveStreams := 2;
    Station.SixGigahertz := Adapter^.Channel.Band = 3;
    if Station.SixGigahertz and FindExtensionElement(Association.BssElements, Association.BssElementsLength,
      ExtensionHe6GhzCapabilities, Body, BodyLength) and (BodyLength >= 2) then
      Station.He6GhzCapability := GetWord(Body, 0);
  end;
  Station.PhyType := PhyTypeOf(Adapter, Station.UseHt, Station.UseVht, Station.UseHe);
  Station.ChannelWidth := Adapter^.Channel.Width;
  if not SendStation(Adapter, Station) then
  begin
    Report(Adapter, 'the access point''s association record was refused');
    Exit;
  end;
  { bss_info_changed(ASSOC): the BSS's own entry, the beacon filter. }
  SendBssEntry(Adapter, True, StationStateAssociated);
  Clear(Adapter);
  Send(Adapter, McuUniCommand(McuUniBssInfo), BuildBssBeaconFilter(@Adapter^.CommandBuffer[0], BssIndex,
    Association.BeaconInterval, Association.DtimPeriod), True);
  Clear(Adapter);
  Send(Adapter, McuCeCommand(McuCeSetRxFilter), BuildRxFilter(@Adapter^.CommandBuffer[0], 0, RxFilterBitSet,
    RxFilterDropOtherBeacon), False);
  Clear(Adapter);
  Send(Adapter, McuCeCommand(McuCeSetEdca), BuildEdca(@Adapter^.CommandBuffer[0], BssIndex, 0, Association.UseQos),
    False);
  { sta_info_alloc: last_seq_ctrl starts at USHRT_MAX. }
  for Index := Low(Adapter^.LastSequenceControl) to High(Adapter^.LastSequenceControl) do
    Adapter^.LastSequenceControl[Index] := $FFFF;
  Adapter^.Associated := True;
  Adapter^.PowerSave := False;
  Result := True;
  SayDevice(@Adapter^.Device, 'associated, AID ');
  DebugWriteDecimal(Association.AssociationId);
  DebugWrite(', channel ');
  DebugWriteDecimal(Adapter^.Channel.Channel);
  DebugWrite(', width ');
  DebugWriteDecimal(Width);
  if Station.UseHe then
    DebugWrite(' MHz, HE')
  else if Station.UseVht then
    DebugWrite(' MHz, VHT')
  else if Station.UseHt then
    DebugWrite(' MHz, HT')
  else
    DebugWrite(' MHz, legacy');
  SayEnd;
end;

procedure MediatekPortAuthorized(Context: Pointer; Authorized: Boolean);
begin
  { mt7921_mac_sta_event(AUTHORIZE) releases the join ROC. }
  if Authorized then
    AbortRoc(PMediatekAdapter(Context));
end;

{ --- Transmit ------------------------------------------------------------------- }

function IsRobustManagement(Frame: PByte; Length: Integer): Boolean;
begin
  case Frame[0] of
    $A0, $C0: Result := True;
    $D0: Result := (Length > 24) and not ((Frame[24] and $7F) in [4, 7, 11, 15, 20, 21, 22, 127]);
  else
    Result := False;
  end;
end;

function TransmitDescribedFrame(Adapter: PMediatekAdapter; Frame: PByte; Length: Integer;
  const Description: TTransmitDescription): Boolean;
var
  Device: PMediatekDevice;
  Token: Integer;
  Buffer: PByte;
begin
  Result := False;
  Device := @Adapter^.Device;
  if not Adapter^.Running or (Length < 10) or (Length > 4096 - TokenHeaderBytes) then
    Exit;
  Token := AllocateToken(Device);
  if Token < 0 then
  begin
    Adapter^.TokensExhausted := True;
    Exit;
  end;
  Buffer := Device^.Tokens[Token].Address;
  Move(Frame^, Buffer[TokenHeaderBytes], Length);
  WriteTransmitDescriptor(Buffer, Buffer + TokenHeaderBytes, Length, Description, Token,
    Device^.Tokens[Token].DeviceAddress + TokenHeaderBytes);
  Result := QueueDataToken(Device, Token);
  if not Result then
  begin
    FreeToken(Device, Token);
    Adapter^.TokensExhausted := True;
  end;
end;

function TransmitFrame(Adapter: PMediatekAdapter; Frame: PByte; Length: Integer; Protect: Boolean): Boolean;
var
  Description: TTransmitDescription;
begin
  FillChar(Description, SizeOf(Description), 0);
  if Adapter^.Joined then
    Description.WlanIndex := AccessPointWlanIndex
  else
    Description.WlanIndex := GlobalWlanIndex;
  Description.OwnMacIndex := OwnMacIndex;
  Description.Protect := Protect;
  Description.BasicRateIndex := Adapter^.BasicRateIndex;
  Description.FiveGigahertz := (Adapter^.Joined or Adapter^.RocActive) and (Adapter^.Channel.Band <> 1);
  Description.AntennaMask := Adapter^.AntennaMask;
  Result := TransmitDescribedFrame(Adapter, Frame, Length, Description);
end;

function MediatekTransmitManagement(Context: Pointer; Frame: PByte; Length: Integer): Boolean;
var
  Adapter: PMediatekAdapter;
  Protect: Boolean;
begin
  Adapter := PMediatekAdapter(Context);
  Result := False;
  if Length < 24 then
    Exit;
  { mt7921_mgd_prepare_tx: stay on the channel for authentication and
    association (and their SAE exchanges). }
  if Adapter^.Joined and not Adapter^.Associated and (Frame[0] in [$00, $20, $B0]) then
  begin
    AcquireRoc(Adapter, Adapter^.Channel, RocJoinMilliseconds, RocRequestJoin);
    { SAE (authentication algorithm 3): how much of the join's channel
      time is left for this commit or confirm. }
    if (Frame[0] = $B0) and (Length >= 30) and (GetWord(Frame, 24) = 3) then
    begin
      SayDevice(@Adapter^.Device, 'SAE ');
      if GetWord(Frame, 26) = 1 then
        DebugWrite('commit')
      else
        DebugWrite('confirm');
      DebugWrite(' sent; remain-on-channel ');
      if Adapter^.RocGranted and (Adapter^.RocUntil > UptimeMilliseconds) then
      begin
        DebugWriteDecimal(Adapter^.RocUntil - UptimeMilliseconds);
        DebugWrite(' ms left');
      end
      else
        DebugWrite('not held (the frame may go out off channel)');
      SayEnd;
    end;
  end;
  Protect := Adapter^.ManagementProtection and Adapter^.PairwiseKey and ((Frame[4] and 1) = 0) and
    IsRobustManagement(Frame, Length);
  if Protect then
    Frame[1] := Frame[1] or $40;
  Result := TransmitFrame(Adapter, Frame, Length, Protect);
end;

function SendMediatekManagement(Adapter: PMediatekAdapter; Frame: PByte; Length: Integer): Boolean;
var
  Protect: Boolean;
begin
  Protect := Adapter^.ManagementProtection and Adapter^.PairwiseKey and ((Frame[4] and 1) = 0) and
    IsRobustManagement(Frame, Length);
  if Protect then
    Frame[1] := Frame[1] or $40;
  Result := TransmitFrame(Adapter, Frame, Length, Protect);
end;

function MediatekTransmitData(Context: Pointer; Frame: PByte; Length: Integer; Flags: LongWord): Boolean;
var
  Adapter: PMediatekAdapter;
  Protect: Boolean;
begin
  Adapter := PMediatekAdapter(Context);
  Protect := Adapter^.PairwiseKey and ((Flags and TransmitNoEncryption) = 0);
  { As mac80211 hands frames over: the Protected bit, no room for the
    CCMP header (the hardware adds it and the MIC). }
  if Protect then
    Frame[1] := Frame[1] or $40;
  Result := TransmitFrame(Adapter, Frame, Length, Protect);
end;

{ --- Keys, radio, power ------------------------------------------------------------ }

function MediatekSetKey(Context: Pointer; const Key: TWirelessKey): Boolean;
var
  Adapter: PMediatekAdapter;
  Length: Integer;
  BipKey: PByte;
begin
  Adapter := PMediatekAdapter(Context);
  Result := False;
  if not Adapter^.Running or not Adapter^.Joined then
    Exit;
  { The firmware verifies and signs BIP only with CMAC-128 and the CCMP
    key it keeps for it; the layer does BIP itself, the IGTK is given as
    mt76 gives it. Beacon protection stays with the layer. }
  BipKey := nil;
  if Key.Kind = 3 then
  begin
    if (Key.Cipher <> 6) or not Adapter^.HaveCcmpKey then
      Exit;
    BipKey := @Adapter^.CcmpKey[0];
  end;
  if Key.Kind > 3 then
    Exit;
  Clear(Adapter);
  Length := BuildKey(@Adapter^.CommandBuffer[0], BssIndex, OwnMacIndex, AccessPointWlanIndex, False, Key.Cipher,
    Key.KeyIndex, @Key.Key[0], Key.KeyLength, BipKey, Adapter^.CcmpKeyIndex);
  if Length = 0 then
    Exit;
  Result := Send(Adapter, McuUniCommand(McuUniStationRecord), Length, True);
  if not Result then
  begin
    Report(Adapter, 'the firmware refused a key');
    Exit;
  end;
  if (Key.Cipher = 4) and (Key.KeyLength = 16) then
  begin
    Move(Key.Key[0], Adapter^.CcmpKey[0], 16);
    Adapter^.CcmpKeyIndex := Key.KeyIndex;
    Adapter^.HaveCcmpKey := True;
  end;
  if Key.Kind = 1 then
    Adapter^.PairwiseKey := True;
  SayDevice(@Adapter^.Device, 'key installed: ');
  case Key.Kind of
    1: DebugWrite('pairwise');
    2: DebugWrite('group');
  else
    DebugWrite('management group');
  end;
  DebugWrite(', cipher ');
  DebugWriteDecimal(Key.Cipher);
  DebugWrite(', index ');
  DebugWriteDecimal(Key.KeyIndex);
  SayEnd;
end;

procedure MediatekRemoveKeys(Context: Pointer);
begin
  { Removing the access point's entry (MediatekLeave) takes its keys. }
  PMediatekAdapter(Context)^.PairwiseKey := False;
  PMediatekAdapter(Context)^.HaveCcmpKey := False;
end;

function MediatekSetRadio(Context: Pointer; Enabled: Boolean): Boolean;
var
  Adapter: PMediatekAdapter;
begin
  Adapter := PMediatekAdapter(Context);
  if not Adapter^.Running then
    Exit(not Enabled);
  if not Enabled then
    MediatekLeave(Context);
  Result := SetMacEnabled(Adapter, Enabled);
end;

procedure MediatekSetPowerSave(Context: Pointer; Enabled: Boolean);
var
  Adapter: PMediatekAdapter;
begin
  Adapter := PMediatekAdapter(Context);
  Adapter^.PowerSave := Enabled and Adapter^.PowerSaveAllowed;
  if not Adapter^.Associated then
    Exit;
  { mt7921_mcu_uni_bss_ps: 2 dynamic power save, 0 awake. }
  Clear(Adapter);
  Send(Adapter, McuUniCommand(McuUniBssInfo), BuildBssPowerSave(@Adapter^.CommandBuffer[0], BssIndex,
    2 * Ord(Adapter^.PowerSave)), True);
end;

procedure MediatekGetLinkInfo(Context: Pointer; out Info: TWirelessLinkInfo);
begin
  FillChar(Info, SizeOf(Info), 0);
  Info.SignalDbm := PMediatekAdapter(Context)^.LastSignal;
end;

{ --- Events and received frames -------------------------------------------------- }

procedure HandleMediatekEvent(Context: Pointer; const Event: TMcuEvent);
var
  Adapter: PMediatekAdapter;
  Sequence, Token: Byte;
  Code0, Code1: Char;
  Milliseconds: LongWord;
begin
  Adapter := PMediatekAdapter(Context);
  if (Event.Option and McuOptionUnsolicitedUnified) <> 0 then
  begin
    if (Event.EventId = McuUniEventRoc) and (Event.PayloadLength > 4) and
      ParseRocGrant(Event.Payload + 4, Event.PayloadLength - 4, Token, Milliseconds) and
      (Token = Adapter^.RocToken) then
    begin
      Adapter^.RocGranted := True;
      Adapter^.RocUntil := UptimeMilliseconds + Milliseconds;
      SignalEvent(Adapter^.RocDone);
    end;
    Exit;
  end;
  case Event.EventId of
    McuEventScanDone, McuEventScheduledScanDone:
      begin
        if ParseScanDone(Event.Payload, Event.PayloadLength, Sequence, Code0, Code1) and (Code0 in ['A'..'Z']) and
          (Code1 in ['A'..'Z']) and (Adapter^.Wireless <> nil) then
          WirelessRegulatoryHint(Adapter^.Wireless, Code0, Code1);
        if Adapter^.ScanRunning then
        begin
          Adapter^.ScanRunning := False;
          if Adapter^.Wireless <> nil then
            WirelessScanFinished(Adapter^.Wireless, False);
        end;
      end;
    McuEventBeaconLoss:
      if Adapter^.Associated and (Adapter^.Wireless <> nil) then
        WirelessConnectionLost(Adapter^.Wireless);
    McuEventDebugMessage:
      if Adapter^.FirmwareLog and (Event.PayloadLength > 10) then
      begin
        SayDevice(@Adapter^.Device, 'firmware log entry, type ');
        DebugWriteDecimal(Event.Payload[2]);
        SayEnd;
      end;
    McuEventCoreDump:
      begin
        Adapter^.Failed := True;
        Report(Adapter, 'the firmware crashed (core dump event)');
        if Adapter^.Wireless <> nil then
          WirelessFirmwareFailed(Adapter^.Wireless);
      end;
  end;
end;

procedure ReleaseToken(Context: Pointer; Token: Word);
begin
  FreeToken(@PMediatekAdapter(Context)^.Device, Token);
end;

function SameAddress(First, Second: PByte): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to 5 do
    if First[Index] <> Second[Index] then
      Exit(False);
  Result := True;
end;

procedure Deliver(Adapter: PMediatekAdapter; Frame: PByte; Length: Integer; const Info: TWirelessReceiveInfo);
begin
  if not ReorderMediatekReceived(Adapter, Frame, Length, Info) then
    WirelessFrameReceived(Adapter^.Wireless, Frame, Length, Info);
end;

{ The TIDs with a receive block-ack session (wcid->aggr), bit n for
  TID n. }
function ActiveReorderTids(Adapter: PMediatekAdapter): Byte;
var
  Tid: Integer;
begin
  Result := 0;
  for Tid := 0 to 7 do
    if Adapter^.Reorder[Tid].Active then
      Result := Result or Byte(1 shl Tid);
end;

procedure ReceiveFrame(Adapter: PMediatekAdapter; Data: PByte; Length: Integer);
var
  Frame: TReceivedFrame;
  Info: TWirelessReceiveInfo;
  Body: PByte;
  HeaderLength: Integer;
  Target: PByte;
begin
  if not ParseReceivedFrame(Data, Length, Frame) or (Adapter^.Wireless = nil) then
    Exit;
  Body := Data + Frame.Offset;
  FillChar(Info, SizeOf(Info), 0);
  Info.Frequency := Frame.Frequency;
  if Frame.HasSignal then
    Info.SignalDbm := Frame.SignalDbm
  else
    Info.SignalDbm := -90;
  if Frame.DecryptFailed then
    Info.Flags := ReceiveDecryptFailed;
  if Frame.HasSignal and Adapter^.Associated and (Frame.Length >= 16) and
    SameAddress(@Body[10], @Adapter^.Bssid[0]) then
    Adapter^.LastSignal := Frame.SignalDbm;
  { mt76_rx_aggr_check_ctl and ieee80211_rx_h_ctrl: a block-ack request
    moves its TID's reorder window (the 802.11 layer drops control
    frames). }
  if InterceptMediatekBlockAckRequest(Adapter, Body, Frame.Length) then
    Exit;
  { mac80211's ieee80211_rx_h_check_dup for the access point's frames,
    except those mt76's reordering marked RX_FLAG_DUP_VALIDATED (QoS
    data of a TID with a session: the reorder buffer drops the copies). }
  if Adapter^.Associated and (Frame.Length >= 24) and SameAddress(@Body[10], @Adapter^.Bssid[0]) and
    not ReorderValidatesDuplicates(Body, Frame.Length, ActiveReorderTids(Adapter)) and
    IsDuplicateFrame(Adapter^.LastSequenceControl, Body, Frame.Length) then
    Exit;
  { Block-ack requests and DELBAs are the driver's (mac80211's for mt76). }
  if (Body[0] = $D0) and not Frame.DecryptFailed and (((Body[1] and $40) = 0) or Frame.Decrypted) and
    InterceptMediatekBlockAck(Adapter, Body, Frame.Length) then
    Exit;
  if Frame.Decrypted then
  begin
    Info.Flags := Info.Flags or ReceiveDecrypted;
    HeaderLength := Ieee80211HeaderLength(Body, Frame.Length);
    if Frame.HasIv and (Frame.SecurityMode in [4, 9, 10, 11, 12]) and (HeaderLength > 0) and
      (Frame.Length + 8 <= ScratchBytes) and (Adapter^.Scratch <> nil) then
    begin
      { mt76_insert_ccmp_hdr: PN0, PN1, 0, the key id with ExtIV, PN2-5. }
      Target := Adapter^.Scratch;
      Move(Body^, Target^, HeaderLength);
      Target[HeaderLength] := Frame.PacketNumber[0];
      Target[HeaderLength + 1] := Frame.PacketNumber[1];
      Target[HeaderLength + 2] := 0;
      Target[HeaderLength + 3] := $20 or (Frame.KeyId shl 6);
      Target[HeaderLength + 4] := Frame.PacketNumber[2];
      Target[HeaderLength + 5] := Frame.PacketNumber[3];
      Target[HeaderLength + 6] := Frame.PacketNumber[4];
      Target[HeaderLength + 7] := Frame.PacketNumber[5];
      Move(Body[HeaderLength], Target[HeaderLength + 8], Frame.Length - HeaderLength);
      Info.Flags := Info.Flags or ReceiveSecurityHeaderPresent;
      Deliver(Adapter, Target, Frame.Length + 8, Info);
      Exit;
    end;
  end;
  Deliver(Adapter, Body, Frame.Length, Info);
end;

procedure HandleMediatekPacket(Context: Pointer; PacketType: Byte; Data: PByte; Length: Integer);
var
  Adapter: PMediatekAdapter;
begin
  Adapter := PMediatekAdapter(Context);
  case PacketType of
    PacketTypeNormal, PacketTypeNormalMcu:
      ReceiveFrame(Adapter, Data, Length);
    PacketTypeTransmitFree:
      begin
        ParseTransmitFree(Data, Length, @ReleaseToken, Adapter);
        if Adapter^.TokensExhausted and (Adapter^.Wireless <> nil) then
        begin
          Adapter^.TokensExhausted := False;
          WirelessTransmitReady(Adapter^.Wireless);
        end;
      end;
  end;
end;

end.
