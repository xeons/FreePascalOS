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
  The MT7921 family as an access point, a P2P group owner or a P2P
  client (mt7921/main.c mt7921_start_ap, _stop_ap, the beacon parts of
  mt7921_bss_info_changed, mt7921_mac_sta_add/_remove for an AP's
  clients, mt7921_remain_on_channel; the connection types of
  mt76_connac_mcu_uni_add_bss and _sta_basic_tlv); the routines of
  TWirelessDriverExtensions:

    - SetMode: the station's (infrastructure or P2P client) or the
      access point's (infrastructure AP or P2P GO): the BSS and peer
      records take the matching connection types;
    - StartAccessPoint: the channel (CHANNEL_SWITCH at the width), the
      BSS active as AP/GO with our address and the BSS's own entry as
      broadcast WTBL (uni_add_bss and its RLM record),
      SET_BSS_ABORT/SET_BSS_CONNECTED with the beacon interval and DTIM
      (mt7921_mcu_set_bss_pm), the BSS's own entry (broadcast address),
      the beacon offloaded with its TXD (MT_LMAC_BCN0) and its TIM's
      position, EDCA;
    - AddStation: a WTBL entry (2-17) and the client's station record
      in state ASSOC with the HT/VHT/HE it asked for; RemoveStation;
    - UpdateBeacon: the offload again;
    - RemainOnChannel: ROC of the remain-on-channel kind, aborted with 0
      milliseconds; SetChannel: CHANNEL_SWITCH alone;
    - transmit and keys as an AP: frames to a client with its WTBL entry
      and pairwise key, group frames and frames to stations not
      associated with the BSS's own entry and the group key.

  Not done: HE for the AP's BSS (HE basic and BSS colour from our own
  beacon), clients in power save beyond what the firmware does (U-APSD's
  STA_REC_APPS), notice of absence for a GO (SET_P2P_OPPPS), the probe
  response offload. mt7921.ap=off leaves these routines out.
}
unit MediatekWireless.AccessPoint;

{$mode objfpc}
{$pointermath on}

interface

uses
  Wireless.Definitions,
  Wireless.Adapters,
  MediatekWireless.Adapter;

function MediatekSetMode(Context: Pointer; Mode: LongWord): Boolean;
function MediatekStartAccessPoint(Context: Pointer; const Parameters: TWirelessAccessPointParameters): Boolean;
procedure MediatekStopAccessPoint(Context: Pointer);
function MediatekUpdateBeacon(Context: Pointer; Beacon: PByte; Length: Integer; TimOffset: Integer): Boolean;
function MediatekAddStation(Context: Pointer; const Station: TWirelessStationParameters): Boolean;
procedure MediatekRemoveStation(Context: Pointer; const Address: TWirelessAddress);
procedure MediatekSetStationAuthorized(Context: Pointer; const Address: TWirelessAddress; Authorized: Boolean);
function MediatekRemainOnChannel(Context: Pointer; Frequency: LongWord; Milliseconds: LongWord): Boolean;
function MediatekSetChannel(Context: Pointer; Frequency: LongWord; ChannelWidth: LongWord): Boolean;

{ Used in place of the station's routines: as an access point they
  route frames and keys to the clients, otherwise to the station's. }
function MediatekRoutedTransmitData(Context: Pointer; Frame: PByte; Length: Integer; Flags: LongWord): Boolean;
function MediatekRoutedTransmitManagement(Context: Pointer; Frame: PByte; Length: Integer): Boolean;
function MediatekRoutedSetKey(Context: Pointer; const Key: TWirelessKey): Boolean;

{ The extensions this adapter offers. }
procedure MediatekDriverExtensions(out Extensions: TWirelessDriverExtensions);

implementation

uses
  Kernel.Clock,
  IntelWireless.Bytes,
  MediatekWireless.Messages,
  MediatekWireless.Commands,
  MediatekWireless.AccessPointCommands,
  MediatekWireless.MacDescriptors,
  MediatekWireless.Device,
  MediatekWireless.Station,
  Debug.Output;

const
  BroadcastAddress: TWirelessAddress = ($FF, $FF, $FF, $FF, $FF, $FF);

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

function IsAccessPoint(Adapter: PMediatekAdapter): Boolean;
begin
  Result := Adapter^.Mode in [WirelessModeAccessPoint, WirelessModePeerToPeerGroupOwner];
end;

function SameAddress(const First, Second: TWirelessAddress): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to 5 do
    if First[Index] <> Second[Index] then
      Exit(False);
  Result := True;
end;

function FindClient(Adapter: PMediatekAdapter; Address: PByte): Integer;
var
  Index, Byte_: Integer;
  Same: Boolean;
begin
  for Index := 0 to MaximumClients - 1 do
    if Adapter^.Clients[Index].Used then
    begin
      Same := True;
      for Byte_ := 0 to 5 do
        if Adapter^.Clients[Index].Address[Byte_] <> Address[Byte_] then
          Same := False;
      if Same then
        Exit(Index);
    end;
  Result := -1;
end;

function MediatekSetMode(Context: Pointer; Mode: LongWord): Boolean;
var
  Adapter: PMediatekAdapter;
begin
  Adapter := PMediatekAdapter(Context);
  Result := Mode in [WirelessModeStation, WirelessModeAccessPoint, WirelessModePeerToPeerGroupOwner,
    WirelessModePeerToPeerClient];
  if not Result or (Mode = Adapter^.Mode) then
    Exit;
  if Adapter^.ApActive then
    MediatekStopAccessPoint(Context);
  if Adapter^.Joined then
    MediatekLeave(Context);
  Adapter^.Mode := Mode;
  SayDevice(@Adapter^.Device, 'mode ');
  case Mode of
    WirelessModeAccessPoint: DebugWrite('access point');
    WirelessModePeerToPeerGroupOwner: DebugWrite('P2P group owner');
    WirelessModePeerToPeerClient: DebugWrite('P2P client');
  else
    DebugWrite('station');
  end;
  SayEnd;
end;

function SwitchTo(Adapter: PMediatekAdapter; const Channel: TMediatekChannel): Boolean;
begin
  Clear(Adapter);
  Result := Send(Adapter, McuExtCommand($08), BuildChannelInfo(@Adapter^.CommandBuffer[0], Channel,
    Adapter^.AntennaMask, SwitchNormal, True), True);
end;

function SendApBss(Adapter: PMediatekAdapter; Enable: Boolean): Boolean;
var
  Bss: TBssParameters;
begin
  FillChar(Bss, SizeOf(Bss), 0);
  Bss.BssIndex := BssIndex;
  Bss.OwnMacIndex := OwnMacIndex;
  { Fully active or not in AP mode only (uni_add_bss). }
  Bss.Active := Enable;
  if Adapter^.Mode = WirelessModePeerToPeerGroupOwner then
    Bss.ConnectionType := ConnectionP2pGroupOwner
  else
    Bss.ConnectionType := ConnectionInfraAccessPoint;
  Bss.ConnectionState := Ord(not Enable);
  Move(Adapter^.Address[0], Bss.Bssid[0], 6);
  Bss.BroadcastWlanIndex := BssWlanIndex;
  Bss.StationWlanIndex := BssWlanIndex;
  Bss.BeaconInterval := Adapter^.ApBeaconInterval;
  Bss.DtimPeriod := Adapter^.ApDtimPeriod;
  Bss.Qos := True;
  case Adapter^.Channel.Band of
    1:
      begin
        Bss.PhyMode := PhyModeB or PhyModeG;
        if not Adapter^.NoHt then
          Bss.PhyMode := Bss.PhyMode or PhyModeGn;
        Bss.NonHtBasicPhy := PhyTypeHrDsss or PhyTypeErp;
      end;
  else
    Bss.PhyMode := PhyModeA;
    if not Adapter^.NoHt then
      Bss.PhyMode := Bss.PhyMode or PhyModeAn;
    if not Adapter^.NoVht then
      Bss.PhyMode := Bss.PhyMode or PhyModeAc;
    Bss.NonHtBasicPhy := PhyTypeOfdm;
  end;
  if not Adapter^.NoHt then
    Bss.NonHtBasicPhy := Bss.NonHtBasicPhy or PhyTypeHt;
  if not Adapter^.NoVht and (Adapter^.Channel.Band <> 1) then
    Bss.NonHtBasicPhy := Bss.NonHtBasicPhy or PhyTypeVht;
  Clear(Adapter);
  Result := Send(Adapter, McuUniCommand(McuUniBssInfo), BuildBssBasic(@Adapter^.CommandBuffer[0], Bss, True), True);
  if Result and Enable then
  begin
    Clear(Adapter);
    Result := Send(Adapter, McuUniCommand(McuUniBssInfo), BuildBssRlm(@Adapter^.CommandBuffer[0], BssIndex,
      Adapter^.Channel, Adapter^.AntennaMask, Adapter^.AntennaMask), True);
  end;
end;

{ mt7921_mcu_set_bss_pm. }
procedure SetBssPowerManagement(Adapter: PMediatekAdapter; Enable: Boolean);
begin
  Clear(Adapter);
  Send(Adapter, McuCeCommand(McuCeSetBssAbort), BuildBssAbort(@Adapter^.CommandBuffer[0], BssIndex), False);
  if not Enable then
    Exit;
  Clear(Adapter);
  Send(Adapter, McuCeCommand(McuCeSetBssConnected), BuildBssConnected(@Adapter^.CommandBuffer[0], BssIndex,
    Adapter^.ApDtimPeriod, 0, Adapter^.ApBeaconInterval), False);
end;

{ The BSS's own entry (mt7921_mcu_sta_update with no station): the
  broadcast address in AP mode. }
function SendOwnEntry(Adapter: PMediatekAdapter; Enable: Boolean): Boolean;
var
  Station: TStationRecordParameters;
begin
  FillChar(Station, SizeOf(Station), 0);
  Station.BssIndex := BssIndex;
  Station.OwnMacIndex := OwnMacIndex;
  Station.WlanIndex := BssWlanIndex;
  Station.Enable := Enable;
  Station.Newly := True;
  Station.State := StationStateNone;
  Station.WeAreStation := False;
  Station.Address := BroadcastAddress;
  Clear(Adapter);
  Result := Send(Adapter, McuUniCommand(McuUniStationRecord), BuildStationRecord(@Adapter^.CommandBuffer[0],
    SizeOf(Adapter^.CommandBuffer), Station), True);
end;

function BeaconDescription(Adapter: PMediatekAdapter): TTransmitDescription;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.WlanIndex := GlobalWlanIndex;
  Result.OwnMacIndex := OwnMacIndex;
  Result.BasicRateIndex := Adapter^.BasicRateIndex;
  Result.FiveGigahertz := Adapter^.Channel.Band <> 1;
  Result.AntennaMask := Adapter^.AntennaMask;
  Result.Beacon := True;
end;

function MediatekUpdateBeacon(Context: Pointer; Beacon: PByte; Length: Integer; TimOffset: Integer): Boolean;
var
  Adapter: PMediatekAdapter;
  Size: Integer;
begin
  Adapter := PMediatekAdapter(Context);
  Result := False;
  if not Adapter^.ApActive and not Adapter^.ApStarting then
    Exit;
  Clear(Adapter);
  Size := BuildBeaconOffload(@Adapter^.CommandBuffer[0], BssIndex, True, Beacon, Length, TimOffset,
    BeaconDescription(Adapter));
  if Size = 0 then
  begin
    Report(Adapter, 'the beacon is longer than the firmware''s offload takes (488 bytes)');
    Exit;
  end;
  Result := Send(Adapter, McuUniCommand(McuUniBssInfo), Size, True);
  if not Result then
    Report(Adapter, 'the firmware refused the beacon');
end;

function MediatekStartAccessPoint(Context: Pointer; const Parameters: TWirelessAccessPointParameters): Boolean;
var
  Adapter: PMediatekAdapter;
begin
  Adapter := PMediatekAdapter(Context);
  Result := False;
  if not Adapter^.Running or not IsAccessPoint(Adapter) then
    Exit;
  if Adapter^.ApActive then
    MediatekStopAccessPoint(Context);
  Adapter^.Channel := MediatekChannelOf(Parameters.Frequency, Parameters.ChannelWidth, Parameters.CenterFrequency);
  Adapter^.ApBeaconInterval := Parameters.BeaconInterval;
  Adapter^.ApDtimPeriod := Parameters.DtimPeriod;
  if Adapter^.ApDtimPeriod = 0 then
    Adapter^.ApDtimPeriod := 1;
  Adapter^.BasicRateIndex := 0;
  Adapter^.ApGroupKey := False;
  Adapter^.ApStarting := True;
  if not SwitchTo(Adapter, Adapter^.Channel) or not SendApBss(Adapter, True) then
  begin
    Report(Adapter, 'the access point''s BSS was refused');
    Adapter^.ApStarting := False;
    Exit;
  end;
  SetBssPowerManagement(Adapter, True);
  SendOwnEntry(Adapter, True);
  Result := MediatekUpdateBeacon(Context, Parameters.Beacon, Parameters.BeaconLength, Parameters.TimOffset);
  Adapter^.ApStarting := False;
  if not Result then
  begin
    SendApBss(Adapter, False);
    Exit;
  end;
  Clear(Adapter);
  Send(Adapter, McuCeCommand(McuCeSetEdca), BuildEdca(@Adapter^.CommandBuffer[0], BssIndex, 0, True), False);
  Adapter^.ApActive := True;
  SayDevice(@Adapter^.Device, 'beaconing on channel ');
  DebugWriteDecimal(Adapter^.Channel.Channel);
  DebugWrite(', interval ');
  DebugWriteDecimal(Adapter^.ApBeaconInterval);
  DebugWrite(' TU, DTIM ');
  DebugWriteDecimal(Adapter^.ApDtimPeriod);
  SayEnd;
end;

procedure MediatekStopAccessPoint(Context: Pointer);
var
  Adapter: PMediatekAdapter;
  Index: Integer;
begin
  Adapter := PMediatekAdapter(Context);
  if not Adapter^.ApActive then
    Exit;
  for Index := 0 to MaximumClients - 1 do
    if Adapter^.Clients[Index].Used then
      MediatekRemoveStation(Context, Adapter^.Clients[Index].Address);
  SetBssPowerManagement(Adapter, False);
  SendApBss(Adapter, False);
  Adapter^.ApActive := False;
  Adapter^.ApGroupKey := False;
end;

function ClientRecord(Adapter: PMediatekAdapter; Client: Integer; Enable: Boolean;
  const Parameters: TWirelessStationParameters; out Station: TStationRecordParameters): Integer;
var
  Own: array[0..9] of Byte;
begin
  FillChar(Station, SizeOf(Station), 0);
  Station.BssIndex := BssIndex;
  Station.OwnMacIndex := OwnMacIndex;
  Station.WlanIndex := Adapter^.Clients[Client].WlanIndex;
  Station.Enable := Enable;
  Station.Newly := True;
  Station.HasPeer := True;
  { The peer is a station (mt76_connac_mcu_sta_basic_tlv, AP case). }
  if Adapter^.Mode = WirelessModePeerToPeerGroupOwner then
    Station.ConnectionType := ConnectionP2pClient
  else
    Station.ConnectionType := ConnectionInfraStation;
  Station.State := StationStateAssociated;
  Move(Adapter^.Clients[Client].Address[0], Station.Address[0], 6);
  Station.AssociationId := Parameters.AssociationId;
  Station.Qos := Parameters.UseQos;
  Station.UseHt := Parameters.UseHt and not Adapter^.NoHt;
  Station.UseVht := Parameters.UseVht and not Adapter^.NoVht and (Adapter^.Channel.Band <> 1);
  Station.UseHe := False;
  Station.ReceiveStreams := 1;
  Move(Adapter^.Capabilities.HtCapabilities[5], Own[0], 10);
  ReadClientCapabilities(Parameters.Elements, Parameters.ElementsLength, Own, Station);
  if Adapter^.Channel.Band = 1 then
  begin
    Station.LegacyRates := ((Parameters.SupportedRates shr 4) and $FF) shl 6 or (Parameters.SupportedRates and $0F);
    Station.PhyType := PhyTypeHrDsss or PhyTypeErp;
  end
  else
  begin
    Station.LegacyRates := (Parameters.SupportedRates and $FF) shl 6;
    Station.PhyType := PhyTypeOfdm;
  end;
  if Station.UseHt then
    Station.PhyType := Station.PhyType or PhyTypeHt;
  if Station.UseVht then
    Station.PhyType := Station.PhyType or PhyTypeVht;
  Station.ChannelWidth := Adapter^.Channel.Width;
  Station.WeAreStation := False;
  Result := BuildStationRecord(@Adapter^.CommandBuffer[0], SizeOf(Adapter^.CommandBuffer), Station);
end;

function MediatekAddStation(Context: Pointer; const Station: TWirelessStationParameters): Boolean;
var
  Adapter: PMediatekAdapter;
  Client, Index: Integer;
  Record_: TStationRecordParameters;
begin
  Adapter := PMediatekAdapter(Context);
  Result := False;
  if not Adapter^.ApActive then
    Exit;
  Client := FindClient(Adapter, @Station.Address[0]);
  if Client < 0 then
    for Index := 0 to MaximumClients - 1 do
      if not Adapter^.Clients[Index].Used then
      begin
        Client := Index;
        Break;
      end;
  if Client < 0 then
  begin
    Report(Adapter, 'no WTBL entry left for another client');
    Exit;
  end;
  Adapter^.Clients[Client].Used := True;
  Adapter^.Clients[Client].Address := Station.Address;
  Adapter^.Clients[Client].WlanIndex := FirstClientWlanIndex + Client;
  Adapter^.Clients[Client].HasKey := False;
  Clear(Adapter);
  Result := Send(Adapter, McuUniCommand(McuUniStationRecord), ClientRecord(Adapter, Client, True, Station, Record_),
    True);
  if not Result then
  begin
    Adapter^.Clients[Client].Used := False;
    Report(Adapter, 'the client''s station record was refused');
  end;
end;

procedure MediatekRemoveStation(Context: Pointer; const Address: TWirelessAddress);
var
  Adapter: PMediatekAdapter;
  Client: Integer;
  Parameters: TWirelessStationParameters;
  Record_: TStationRecordParameters;
begin
  Adapter := PMediatekAdapter(Context);
  Client := FindClient(Adapter, @Address[0]);
  if Client < 0 then
    Exit;
  FillChar(Parameters, SizeOf(Parameters), 0);
  Clear(Adapter);
  Send(Adapter, McuUniCommand(McuUniStationRecord), ClientRecord(Adapter, Client, False, Parameters, Record_), True);
  Adapter^.Clients[Client].Used := False;
end;

procedure MediatekSetStationAuthorized(Context: Pointer; const Address: TWirelessAddress; Authorized: Boolean);
begin
  { The layer keeps the 802.1X port; the firmware needs nothing. }
end;

function MediatekRemainOnChannel(Context: Pointer; Frequency: LongWord; Milliseconds: LongWord): Boolean;
var
  Adapter: PMediatekAdapter;
begin
  Adapter := PMediatekAdapter(Context);
  Result := False;
  if not Adapter^.Running then
    Exit;
  if Milliseconds = 0 then
  begin
    ReleaseRemainOnChannel(Adapter);
    Exit(True);
  end;
  Result := RequestRemainOnChannel(Adapter, MediatekChannelOf(Frequency, 20, 0), Milliseconds);
end;

function MediatekSetChannel(Context: Pointer; Frequency: LongWord; ChannelWidth: LongWord): Boolean;
var
  Adapter: PMediatekAdapter;
begin
  Adapter := PMediatekAdapter(Context);
  Result := False;
  if not Adapter^.Running then
    Exit;
  Adapter^.Channel := MediatekChannelOf(Frequency, ChannelWidth, 0);
  Result := SwitchTo(Adapter, Adapter^.Channel);
end;

{ --- Frames and keys as an access point ---------------------------------------- }

function TransmitAsAccessPoint(Adapter: PMediatekAdapter; Frame: PByte; Length: Integer; Protect: Boolean): Boolean;
var
  Client: Integer;
  Description: TTransmitDescription;
begin
  FillChar(Description, SizeOf(Description), 0);
  Description.WlanIndex := BssWlanIndex;
  Client := -1;
  if (Frame[4] and 1) = 0 then
    Client := FindClient(Adapter, Frame + 4);
  if Client >= 0 then
    Description.WlanIndex := Adapter^.Clients[Client].WlanIndex;
  Description.OwnMacIndex := OwnMacIndex;
  Description.Protect := Protect;
  Description.BasicRateIndex := Adapter^.BasicRateIndex;
  Description.FiveGigahertz := Adapter^.Channel.Band <> 1;
  Description.AntennaMask := Adapter^.AntennaMask;
  Result := TransmitDescribedFrame(Adapter, Frame, Length, Description);
end;

function MediatekRoutedTransmitData(Context: Pointer; Frame: PByte; Length: Integer; Flags: LongWord): Boolean;
var
  Adapter: PMediatekAdapter;
  Client: Integer;
  Protect: Boolean;
begin
  Adapter := PMediatekAdapter(Context);
  if not IsAccessPoint(Adapter) then
    Exit(MediatekTransmitData(Context, Frame, Length, Flags));
  Result := False;
  if Length < 24 then
    Exit;
  if (Frame[4] and 1) <> 0 then
    Protect := Adapter^.ApGroupKey
  else
  begin
    Client := FindClient(Adapter, Frame + 4);
    Protect := (Client >= 0) and Adapter^.Clients[Client].HasKey;
  end;
  if (Flags and TransmitNoEncryption) <> 0 then
    Protect := False;
  if Protect then
    Frame[1] := Frame[1] or $40;
  Result := TransmitAsAccessPoint(Adapter, Frame, Length, Protect);
end;

function MediatekRoutedTransmitManagement(Context: Pointer; Frame: PByte; Length: Integer): Boolean;
var
  Adapter: PMediatekAdapter;
begin
  Adapter := PMediatekAdapter(Context);
  if not IsAccessPoint(Adapter) then
    Exit(MediatekTransmitManagement(Context, Frame, Length));
  Result := (Length >= 24) and TransmitAsAccessPoint(Adapter, Frame, Length, False);
end;

function MediatekRoutedSetKey(Context: Pointer; const Key: TWirelessKey): Boolean;
var
  Adapter: PMediatekAdapter;
  Client, Length: Integer;
  WlanIndex: Word;
begin
  Adapter := PMediatekAdapter(Context);
  if not IsAccessPoint(Adapter) then
    Exit(MediatekSetKey(Context, Key));
  Result := False;
  if not Adapter^.ApActive or (Key.Kind > 2) then
    Exit;
  { The layer signs group-addressed robust frames with BIP itself. }
  Client := -1;
  if Key.Kind = 1 then
  begin
    Client := FindClient(Adapter, @Key.Address[0]);
    if Client < 0 then
      Exit;
    WlanIndex := Adapter^.Clients[Client].WlanIndex;
  end
  else
    WlanIndex := BssWlanIndex;
  Clear(Adapter);
  Length := BuildKey(@Adapter^.CommandBuffer[0], BssIndex, OwnMacIndex, WlanIndex, False, Key.Cipher, Key.KeyIndex,
    @Key.Key[0], Key.KeyLength, nil, 0);
  Result := Send(Adapter, McuUniCommand(McuUniStationRecord), Length, True);
  if not Result then
    Exit;
  if Client >= 0 then
    Adapter^.Clients[Client].HasKey := True
  else
    Adapter^.ApGroupKey := True;
end;

procedure MediatekDriverExtensions(out Extensions: TWirelessDriverExtensions);
begin
  FillChar(Extensions, SizeOf(Extensions), 0);
  Extensions.SetMode := @MediatekSetMode;
  Extensions.StartAccessPoint := @MediatekStartAccessPoint;
  Extensions.StopAccessPoint := @MediatekStopAccessPoint;
  Extensions.UpdateBeacon := @MediatekUpdateBeacon;
  Extensions.AddStation := @MediatekAddStation;
  Extensions.RemoveStation := @MediatekRemoveStation;
  Extensions.SetStationAuthorized := @MediatekSetStationAuthorized;
  Extensions.RemainOnChannel := @MediatekRemainOnChannel;
  Extensions.SetChannel := @MediatekSetChannel;
end;

end.
