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

  Translated in part from Linux's iwlwifi driver
  (drivers/net/wireless/intel/iwlwifi), dual licensed GPL-2.0 OR
  BSD-3-Clause, used here under its BSD licence:

  Copyright (C) 2005-2014, 2018-2025 Intel Corporation
  Copyright (C) 2013-2015 Intel Mobile Communications GmbH
  Copyright (C) 2016-2017 Intel Deutschland GmbH
  All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted provided that the following conditions
  are met:

   * Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer.
   * Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in
     the documentation and/or other materials provided with the
     distribution.
   * Neither the name Intel Corporation nor the names of its
     contributors may be used to endorse or promote products derived
     from this software without specific prior written permission.

  THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
  "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
  LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
  A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
  OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
  SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
  LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
  DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
  THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
  OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
}

{
  The AX210 family as an access point, a P2P group owner or a P2P
  client, on the MLD interface (iwlwifi's mvm/mld-mac80211.c
  iwl_mvm_mld_start_ap_ibss and its stop, mld-sta.c, mac-ctxt.c,
  time-event.c, tx.c iwl_mvm_get_ctrl_vif_queue); the routines of
  TWirelessDriverExtensions:

    - SetMode: the station's (BSS or P2P client MAC type) or the access
      point's (AP and P2P GO both use the firmware's GO type); the
      station's contexts are left first; mesh is not offered;
    - StartAccessPoint: the PHY context on the channel and width, MAC
      (GO, probe requests and beacons passed), the link active with the
      beacon interval and DTIM, the beacon template, the multicast
      station (group traffic after DTIM beacons, queue TID 0) and the
      broadcast station (beacons, probe responses and the frames to
      stations not associated, queue TID 8);
    - AddStation: a peer station, its queue (TID 0) and rate scaling;
      RemoveStation; SetStationAuthorized (the layer keeps the port);
    - UpdateBeacon: the template again (TIM, CSA counters' offsets);
    - RemainOnChannel: the auxiliary station and its queue, ROC_CMD
      (P2P discovery; the hotspot activity for a station), ended by
      ROC_CMD remove; frames sent meanwhile go through the auxiliary
      queue (P2P over AUX);
    - SetChannel: the PHY context alone (a group owner before beacons);
    - transmit: frames to a client on its queue, group data on the
      multicast queue, other management frames on the broadcast queue
      at the lowest basic rate; keys: pairwise to the client's station,
      group keys to the multicast station. The IGTK is not given to the
      firmware: the 802.11 layer signs group-addressed robust frames
      with BIP itself (it would otherwise be signed twice).

  Not done: the P2P device MAC (ROC goes over the auxiliary station),
  notice of absence and opportunistic power save (CTWindow) for a GO,
  buffering for clients in power save beyond what the firmware does
  with the multicast queue and the TIM the layer writes, firmware
  before the MLD interface (station only there), HE for the AP.

  Boot option: iwl.ap=off leaves these routines out.
}
unit IntelWireless.AccessPoint;

{$mode objfpc}
{$pointermath on}

interface

uses
  Wireless.Definitions,
  Wireless.Adapters,
  IntelWireless.Operation;

function IntelSetMode(Context: Pointer; Mode: LongWord): Boolean;
function IntelStartAccessPoint(Context: Pointer; const Parameters: TWirelessAccessPointParameters): Boolean;
procedure IntelStopAccessPoint(Context: Pointer);
function IntelUpdateBeacon(Context: Pointer; Beacon: PByte; Length: Integer; TimOffset: Integer): Boolean;
function IntelAddStation(Context: Pointer; const Station: TWirelessStationParameters): Boolean;
procedure IntelRemoveStation(Context: Pointer; const Address: TWirelessAddress);
procedure IntelSetStationAuthorized(Context: Pointer; const Address: TWirelessAddress; Authorized: Boolean);
function IntelRemainOnChannel(Context: Pointer; Frequency: LongWord; Milliseconds: LongWord): Boolean;
function IntelSetChannel(Context: Pointer; Frequency: LongWord; ChannelWidth: LongWord): Boolean;

{ The routines registered in place of IntelTransmitData,
  IntelTransmitManagement and IntelSetKey: as an access point (or during
  remain-on-channel) they route here, otherwise to the station's. }
function IntelRoutedTransmitData(Context: Pointer; Frame: PByte; Length: Integer; Flags: LongWord): Boolean;
function IntelRoutedTransmitManagement(Context: Pointer; Frame: PByte; Length: Integer): Boolean;
function IntelRoutedSetKey(Context: Pointer; const Key: TWirelessKey): Boolean;

{ Fills Extensions for the device (nil routines where the firmware
  cannot) and says whether there is anything to offer. }
function IntelDriverExtensions(Device: PIntelDevice; out Extensions: TWirelessDriverExtensions): Boolean;
{ ROC_NOTIF (from the deferred routine). }
procedure NoteRemainOnChannel(Device: PIntelDevice; Payload: PByte; Length: Integer);
{ A transmit status for one of the AP's or the auxiliary station's
  queues: the slots up to Ssn are free again. }
procedure ReclaimAccessPointQueue(Device: PIntelDevice; QueueId: Word; Ssn: Word);
{ Diagnostics for the fixed legacy rate (rate_n_flags with
  IWL_TX_FLAGS_CMD_RATE) of the broadcast and auxiliary queues: the
  first status of each and its failures are logged with the rate the
  firmware reports (Status: the TX response's status word, InitialRate:
  its initial_rate). }
procedure NoteFixedRateStatus(Device: PIntelDevice; QueueId: Word; Status: Word; InitialRate: LongWord);

implementation

uses
  IntelWireless.QueueSizes,
  IntelWireless.Notifications,
  IntelWireless.Bytes,
  IntelWireless.Commands,
  IntelWireless.LinkSequence,
  IntelWireless.AccessPointCommands,
  IntelWireless.FirmwareFile,
  IntelWireless.Transport,
  Debug.Output;

const
  BroadcastStationId = 1;
  MulticastStationId = 2;
  AuxiliaryStationId = 3;
  { The P2P device's MAC beside the station's or AP's (OurMacId 0). }
  P2pDeviceMacId = 1;
  FirstClientStationId = 4;
  ManagementTid = 8;
  TxFlagCommandRate = $0001;
  TxFlagEncryptionOff = $0002;
  TxFlagHighPriority = $0004;
  MulticastAddress: array[0..5] of Byte = ($03, 0, 0, 0, 0, 0);
  BroadcastAddress: array[0..5] of Byte = ($FF, $FF, $FF, $FF, $FF, $FF);

var
  Buffer: TCommandBuffer;

procedure Say(Device: PIntelDevice; Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('iwlwifi');
  DebugWriteHex(Device^.Transport.Pci^.Bus, 2);
  DebugWrite(':');
  DebugWriteHex(Device^.Transport.Pci^.Device, 2);
  DebugWrite('.');
  DebugWriteDecimal(Device^.Transport.Pci^.FunctionNumber);
  DebugWrite(': ');
  DebugWrite(Text);
end;

procedure SayEnd;
begin
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure Report(Device: PIntelDevice; Text: PChar);
begin
  Say(Device, Text);
  SayEnd;
end;

function Send(Device: PIntelDevice; Group, Command: Byte; Length: Integer): Boolean;
begin
  Result := (Length > 0) and SendCommandBuffer(Device, Group, Command, Buffer, Length);
end;

function PhyBand(Frequency: LongWord): Byte;
begin
  case FrequencyBand(Frequency) of
    Band24Gigahertz: Result := PhyBand24;
    Band6Gigahertz: Result := PhyBand6;
  else
    Result := PhyBand5;
  end;
end;

function IsAccessPointMode(Mode: LongWord): Boolean;
begin
  Result := (Mode = WirelessModeAccessPoint) or (Mode = WirelessModePeerToPeerGroupOwner);
end;

{ --- Queues --------------------------------------------------------------------- }

{ Sizes as iwl_mvm_tvqm_enable_txq picks them: a client's TID 1024
  entries with HE (else 256), the management TID's 128, an internal
  station's data TID (the multicast one) IWL_MGMT_QUEUE_SIZE. }
function AddStationQueue(Device: PIntelDevice; Queue: PTransmitQueue; StationId: Byte; Tid: Byte;
  Size: Integer): Boolean;
var
  QueueId: Word;
begin
  Result := False;
  if not AllocateTransmitQueue(@Device^.Transport, Queue, Size) then
    Exit;
  FillChar(Queue^.Ring.Address^, Size * TfdBytes, 0);
  FillChar(Queue^.ByteCounts.Address^, ByteCountEntries * 2, 0);
  if not Send(Device, GroupDataPath, CommandScdQueueConfig, EncodeQueueAdd(@Buffer[0], LongWord(1) shl StationId, Tid,
    QueueSizeCode(Size), Queue^.ByteCounts.DeviceAddress, Queue^.Ring.DeviceAddress)) or
    not DecodeQueueResponse(@Device^.Transport.Response[0], Device^.Transport.ResponseLength, QueueId,
    Queue^.WritePointer) then
    Exit;
  Queue^.Id := QueueId;
  Queue^.ReadPointer := Queue^.WritePointer;
  Queue^.Active := True;
  Result := True;
end;

procedure RemoveStationQueue(Device: PIntelDevice; Queue: PTransmitQueue; StationId: Byte; Tid: Byte);
begin
  if not Queue^.Active then
    Exit;
  Queue^.Active := False;
  Send(Device, GroupDataPath, CommandScdQueueConfig, EncodeQueueRemove(@Buffer[0], LongWord(1) shl StationId, Tid));
end;

function InternalQueueSize(Tid: Byte): Integer;
begin
  if Tid = ManagementTid then
    Result := ManagementTidQueueSize
  else
    Result := ManagementQueueSize;
end;

function AddInternalStation(Device: PIntelDevice; StationId, StationType: LongWord; const Address: array of Byte;
  Queue: PTransmitQueue; Tid: Byte): Boolean;
begin
  Result := Send(Device, GroupMacConfiguration, CommandStaConfig, EncodeStaConfigTyped(@Buffer[0], StationId,
    OurLinkId, Address, StationType, 0, False, False)) and AddStationQueue(Device, Queue, StationId, Tid,
    InternalQueueSize(Tid));
end;

procedure RemoveStationId(Device: PIntelDevice; StationId: Byte);
begin
  Send(Device, GroupMacConfiguration, CommandStaRemove, EncodeStaRemove(@Buffer[0], StationId));
end;

{ --- Transmit -------------------------------------------------------------------- }

function HeaderLengthOf(Frame: PByte): Integer;
begin
  Result := 24;
  if ((Frame[0] and $0C) = $08) and ((Frame[0] and $80) <> 0) then
    Inc(Result, 2);
  if ((Frame[1] and $03) = $03) then
    Inc(Result, 6);
end;

{ The gen3 TX command (iwl_tx_cmd): with Rate, the band's lowest basic
  rate on antenna A (IWL_TX_FLAGS_CMD_RATE), as iwlwifi sends frames of
  stations without rate scaling. }
function TransmitOn(Device: PIntelDevice; Queue: PTransmitQueue; Frame: PByte; Length: Integer; Flags: Word;
  Rate: Boolean): Boolean;
var
  Command: array[0..127] of Byte;
  HeaderLength, CommandLength: Integer;
  RateFlags: LongWord;
begin
  Result := False;
  if not Device^.Running or not Queue^.Active or (Length < 24) then
    Exit;
  HeaderLength := HeaderLengthOf(Frame);
  if HeaderLength > Length then
    Exit;
  RateFlags := 0;
  if Rate then
  begin
    Flags := Flags or TxFlagCommandRate;
    { RATE_MCS_ANT_A, and on 5/6 GHz RATE_MCS_MOD_TYPE_LEGACY_OFDM
      (rate_n_flags version 2: TX_CMD 10, TX notification 7, RX_MPDU 5);
      index 0: 1 Mbit/s CCK or 6 Mbit/s OFDM. }
    RateFlags := LongWord(1) shl 14;
    if Device^.AccessPointBand <> Band24Gigahertz then
      RateFlags := RateFlags or (LongWord(1) shl 8);
  end;
  CommandLength := EncodeTransmitCommand(@Command[0], Frame, Length, HeaderLength, Flags, RateFlags);
  Result := TransmitFrame(@Device^.Transport, Queue, @Command[0], CommandLength, Length, Frame + HeaderLength,
    Length - HeaderLength);
end;

function FindStation(Device: PIntelDevice; Address: PByte): Integer;
var
  Index, Byte_: Integer;
  Same: Boolean;
begin
  for Index := 0 to MaximumAccessPointStations - 1 do
    if Device^.AccessPointStations[Index].Used then
    begin
      Same := True;
      for Byte_ := 0 to 5 do
        if Device^.AccessPointStations[Index].Address[Byte_] <> Address[Byte_] then
          Same := False;
      if Same then
        Exit(Index);
    end;
  Result := -1;
end;

function IsRobustManagement(Frame: PByte; Length: Integer): Boolean;
begin
  case Frame[0] of
    $A0, $C0: Result := True;
    $D0: Result := (Length > 24) and not ((Frame[24] and $7F) in [4, 7, 11, 15, 20, 21, 22, 127]);
  else
    Result := False;
  end;
end;

function TransmitAsAccessPoint(Device: PIntelDevice; Frame: PByte; Length: Integer; NoEncryption: Boolean): Boolean;
var
  Index: Integer;
  IsData, Group: Boolean;
  Flags: Word;
  Station: ^TAccessPointStation;
begin
  IsData := (Frame[0] and $0C) = $08;
  Group := (Frame[4] and 1) <> 0;
  Flags := TxFlagEncryptionOff;
  if Group then
  begin
    { Group data after the DTIM beacon (the multicast station); group
      management frames - BIP-signed by the layer if robust - on the
      broadcast station. }
    if IsData then
    begin
      if Device^.GroupKey and not NoEncryption then
      begin
        Frame[1] := Frame[1] or $40;
        Flags := 0;
      end;
      Exit(TransmitOn(Device, @Device^.MulticastQueue, Frame, Length, Flags, True));
    end;
    Exit(TransmitOn(Device, @Device^.BroadcastQueue, Frame, Length, Flags or TxFlagHighPriority, True));
  end;
  Index := FindStation(Device, Frame + 4);
  { iwl_mvm_get_ctrl_vif_queue: frames for stations we do not have, and
    deauthentication and disassociation, on the broadcast station. }
  if (Index < 0) or (not IsData and (Frame[0] in [$A0, $C0]) and not Device^.AccessPointStations[Index].PairwiseKey) then
    Exit(TransmitOn(Device, @Device^.BroadcastQueue, Frame, Length, Flags or TxFlagHighPriority, True));
  Station := @Device^.AccessPointStations[Index];
  if Station^.PairwiseKey and not NoEncryption and (IsData or (Station^.ManagementProtection and
    IsRobustManagement(Frame, Length))) then
  begin
    Frame[1] := Frame[1] or $40;
    Flags := 0;
  end;
  if not IsData then
    Flags := Flags or TxFlagHighPriority;
  Result := TransmitOn(Device, @Station^.Queue, Frame, Length, Flags, not IsData);
end;

function IntelRoutedTransmitData(Context: Pointer; Frame: PByte; Length: Integer; Flags: LongWord): Boolean;
var
  Device: PIntelDevice;
begin
  Device := PIntelDevice(Context);
  if Device^.AccessPointRunning then
    Result := TransmitAsAccessPoint(Device, Frame, Length, (Flags and TransmitNoEncryption) <> 0)
  else
    Result := IntelTransmitData(Context, Frame, Length, Flags);
end;

function IntelRoutedTransmitManagement(Context: Pointer; Frame: PByte; Length: Integer): Boolean;
var
  Device: PIntelDevice;
begin
  Device := PIntelDevice(Context);
  if Length < 24 then
    Exit(False);
  if Device^.AccessPointRunning then
    Result := TransmitAsAccessPoint(Device, Frame, Length, False)
  else if Device^.RemainOnChannelActive and Device^.AuxiliaryQueue.Active and not Device^.StationAdded then
    { Off-channel frames (P2P discovery and negotiation) through the
      auxiliary station. }
    Result := TransmitOn(Device, @Device^.AuxiliaryQueue, Frame, Length, TxFlagEncryptionOff or TxFlagHighPriority,
      True)
  else
    Result := IntelTransmitManagement(Context, Frame, Length);
end;

function IntelRoutedSetKey(Context: Pointer; const Key: TWirelessKey): Boolean;
var
  Device: PIntelDevice;
  Index: Integer;
  Sequence: QWord;
  Byte_: Integer;
begin
  Device := PIntelDevice(Context);
  if not Device^.AccessPointRunning then
    Exit(IntelSetKey(Context, Key));
  Result := False;
  Sequence := 0;
  for Byte_ := 5 downto 0 do
    Sequence := (Sequence shl 8) or Key.ReceiveSequence[Byte_];
  case Key.Kind of
    1:
      begin
        Index := FindStation(Device, @Key.Address[0]);
        if Index < 0 then
          Exit;
        Result := Send(Device, GroupDataPath, CommandSecurityKey, EncodeSecurityKey(@Buffer[0],
          LongWord(1) shl Device^.AccessPointStations[Index].StationId, Key.KeyIndex, Key.Cipher, False, @Key.Key[0],
          Key.KeyLength, Sequence));
        Device^.AccessPointStations[Index].PairwiseKey := Result;
      end;
    2:
      begin
        Result := Send(Device, GroupDataPath, CommandSecurityKey, EncodeSecurityKey(@Buffer[0],
          LongWord(1) shl MulticastStationId, Key.KeyIndex, Key.Cipher, True, @Key.Key[0], Key.KeyLength, 0));
        Device^.GroupKey := Device^.GroupKey or Result;
      end;
  else
    { The IGTK and BIGTK stay with the layer, which signs. }
    Result := False;
  end;
end;

{ --- The P2P device ----------------------------------------------------------------- }

{ iwl_mld_fill_mac_cmd_p2p_dev: all management frames passed (device
  and service discovery), extended discoverability while a GO runs. }
procedure AddP2pDevice(Device: PIntelDevice);
begin
  if Device^.P2pDeviceAdded then
    Exit;
  Device^.P2pDeviceAdded := Send(Device, GroupMacConfiguration, CommandMacConfig, EncodeMacConfigTyped(@Buffer[0],
    P2pDeviceMacId, ActionAdd, MacTypeP2pDevice, Device^.Address, MacFilterControlAndManagement, False, False,
    False, 0, Device^.AccessPointRunning));
  if Device^.P2pDeviceAdded then
    Say(Device, 'P2P device MAC added')
  else
    Say(Device, 'the P2P device MAC was refused; discovery goes over the auxiliary station alone');
  SayEnd;
end;

procedure RemoveP2pDevice(Device: PIntelDevice);
begin
  if not Device^.P2pDeviceAdded then
    Exit;
  Send(Device, GroupMacConfiguration, CommandMacConfig, EncodeMacConfigTyped(@Buffer[0], P2pDeviceMacId,
    ActionRemove, MacTypeP2pDevice, Device^.Address, 0, False, False, False, 0, False));
  Device^.P2pDeviceAdded := False;
end;

{ --- Modes ------------------------------------------------------------------------ }

function IntelSetMode(Context: Pointer; Mode: LongWord): Boolean;
var
  Device: PIntelDevice;
begin
  Device := PIntelDevice(Context);
  Result := False;
  if Mode = WirelessModeMesh then
    Exit;
  if (Mode <> WirelessModeStation) and not Device^.MldApi then
    Exit;
  if Mode = Device^.Mode then
    Exit(True);
  if Device^.AccessPointRunning then
    IntelStopAccessPoint(Context);
  { A connection ended first (IntelLeave), then the station interface
    removed (iwl_mvm_mld_mac_remove_interface). }
  if Device^.StationAdded or Device^.LinkActive or Device^.PhyAdded or
    (Device^.MacAdded and not Device^.MldApi) then
    IntelLeave(Context);
  RemoveStationInterface(Device);
  if Mode = WirelessModeStation then
    RemoveP2pDevice(Device);
  Device^.Mode := Mode;
  if Mode = WirelessModePeerToPeerClient then
    Device^.StationMacType := MacTypeP2pClient
  else
    Device^.StationMacType := 0;
  Say(Device, 'interface mode ');
  DebugWriteDecimal(Mode);
  SayEnd;
  Result := True;
end;

procedure AccessPointLinkSettings(Device: PIntelDevice; const Parameters: TWirelessAccessPointParameters;
  out Settings: TLinkSettings);
begin
  FillChar(Settings, SizeOf(Settings), 0);
  Move(Device^.Address[0], Settings.Address[0], 6);
  Settings.TwoGigahertz := Parameters.Band = Band24Gigahertz;
  Settings.ShortSlot := True;
  Settings.ShortPreamble := True;
  Settings.Qos := True;
  Settings.Ht := Parameters.ChannelWidth >= 20;
  Settings.BeaconInterval := Parameters.BeaconInterval;
  Settings.DtimPeriod := Parameters.DtimPeriod;
end;

function SendBeacon(Device: PIntelDevice; Beacon: PByte; Length: Integer): Boolean;
var
  Version: Integer;
begin
  Version := CommandVersion(Device^.Image^, GroupLong, CommandBeaconTemplate, 10);
  Result := Send(Device, GroupLong, CommandBeaconTemplate, EncodeBeaconTemplate(@Buffer[0], SizeOf(Buffer), Beacon,
    Length, Version, OurLinkId, Device^.AccessPointBand = Band24Gigahertz));
end;

function IntelStartAccessPoint(Context: Pointer; const Parameters: TWirelessAccessPointParameters): Boolean;
var
  Device: PIntelDevice;
  Link: TLinkParameters;
  Settings: TLinkSettings;
  Action: LongWord;
begin
  Device := PIntelDevice(Context);
  Result := False;
  if not Device^.Running or not Device^.MldApi or not IsAccessPointMode(Device^.Mode) then
    Exit;
  if Device^.AccessPointRunning then
    IntelStopAccessPoint(Context);
  { A connection ended first (IntelLeave), then the station interface
    removed (iwl_mvm_mld_mac_remove_interface). }
  if Device^.StationAdded or Device^.LinkActive or Device^.PhyAdded or
    (Device^.MacAdded and not Device^.MldApi) then
    IntelLeave(Context);
  RemoveStationInterface(Device);
  Device^.AccessPointFrequency := Parameters.Frequency;
  Device^.AccessPointBand := Parameters.Band;
  if Device^.PhyAdded then
    Action := ActionModify
  else
    Action := ActionAdd;
  if not SendPhyContext(Device, Action, Parameters.Frequency, Parameters.ChannelWidth, Parameters.CenterFrequency) then
  begin
    Report(Device, 'access point: the PHY context was refused');
    Exit;
  end;
  Device^.PhyAdded := True;
  if not Send(Device, GroupMacConfiguration, CommandMacConfig, EncodeMacConfigTyped(@Buffer[0], OurMacId, ActionAdd,
    MacTypeGroupOwner, Device^.Address, AccessPointFilterFlags, False, False, False, 0, False)) then
  begin
    Report(Device, 'access point: MAC_CONFIG (GO) was refused');
    Exit;
  end;
  Device^.MacAdded := True;
  { iwlwifi: the link added, given its PHY, activated (assign
    chanctx); after the beacon, everything else (start_ap_ibss). }
  AccessPointLinkSettings(Device, Parameters, Settings);
  LinkAdd(Settings, Link);
  if not Send(Device, GroupMacConfiguration, CommandLinkConfig, EncodeLinkConfig(@Buffer[0], Link)) then
    Exit;
  Device^.LinkAdded := True;
  LinkAttachPhy(Settings, Link);
  if not Send(Device, GroupMacConfiguration, CommandLinkConfig, EncodeLinkConfig(@Buffer[0], Link)) then
    Exit;
  LinkActivate(Settings, Link);
  if not Send(Device, GroupMacConfiguration, CommandLinkConfig, EncodeLinkConfig(@Buffer[0], Link)) then
    Exit;
  Device^.LinkActive := True;
  { iwl_mvm_mld_start_ap_ibss: the beacon, the multicast and broadcast
    stations. }
  if not SendBeacon(Device, Parameters.Beacon, Parameters.BeaconLength) then
  begin
    Report(Device, 'access point: the beacon template was refused');
    Exit;
  end;
  LinkStartAccessPoint(Settings, Link);
  if not Send(Device, GroupMacConfiguration, CommandLinkConfig, EncodeLinkConfig(@Buffer[0], Link)) then
  begin
    Report(Device, 'access point: LINK_CONFIG was refused');
    Exit;
  end;
  if not AddInternalStation(Device, MulticastStationId, StationTypeMulticast, MulticastAddress, @Device^.MulticastQueue,
    0) then
  begin
    Report(Device, 'access point: the multicast station was refused');
    Exit;
  end;
  Device^.MulticastAdded := True;
  if not AddInternalStation(Device, BroadcastStationId, StationTypeBroadcastManagement, BroadcastAddress,
    @Device^.BroadcastQueue, ManagementTid) then
  begin
    Report(Device, 'access point: the broadcast station was refused');
    Exit;
  end;
  Device^.BroadcastAdded := True;
  Device^.GroupKey := False;
  Device^.AccessPointRunning := True;
  Result := True;
  Say(Device, 'access point started on ');
  DebugWriteDecimal(Parameters.Frequency);
  DebugWrite(' MHz, ');
  DebugWriteDecimal(Parameters.ChannelWidth);
  DebugWrite(' MHz wide, beacon every ');
  DebugWriteDecimal(Parameters.BeaconInterval);
  DebugWrite(' TU, queues ');
  DebugWriteDecimal(Device^.BroadcastQueue.Id);
  DebugWrite('/');
  DebugWriteDecimal(Device^.MulticastQueue.Id);
  SayEnd;
end;

procedure RemoveClient(Device: PIntelDevice; Index: Integer);
var
  Station: ^TAccessPointStation;
begin
  Station := @Device^.AccessPointStations[Index];
  if not Station^.Used then
    Exit;
  RemoveStationQueue(Device, @Station^.Queue, Station^.StationId, 0);
  RemoveStationId(Device, Station^.StationId);
  Station^.Used := False;
  Station^.PairwiseKey := False;
  Station^.Authorized := False;
end;

procedure IntelStopAccessPoint(Context: Pointer);
var
  Device: PIntelDevice;
  Index: Integer;
  Link: TLinkParameters;
  Settings: TLinkSettings;
begin
  Device := PIntelDevice(Context);
  if not Device^.MacAdded and not Device^.AccessPointRunning then
    Exit;
  Device^.AccessPointRunning := False;
  for Index := 0 to MaximumAccessPointStations - 1 do
    RemoveClient(Device, Index);
  if Device^.BroadcastAdded then
  begin
    RemoveStationQueue(Device, @Device^.BroadcastQueue, BroadcastStationId, ManagementTid);
    RemoveStationId(Device, BroadcastStationId);
    Device^.BroadcastAdded := False;
  end;
  if Device^.MulticastAdded then
  begin
    RemoveStationQueue(Device, @Device^.MulticastQueue, MulticastStationId, 0);
    RemoveStationId(Device, MulticastStationId);
    Device^.MulticastAdded := False;
  end;
  if Device^.LinkAdded then
  begin
    FillChar(Settings, SizeOf(Settings), 0);
    Move(Device^.Address[0], Settings.Address[0], 6);
    if Device^.LinkActive then
    begin
      LinkDeactivate(Settings, Link);
      Send(Device, GroupMacConfiguration, CommandLinkConfig, EncodeLinkConfig(@Buffer[0], Link));
    end;
    LinkRemove(Link);
    Send(Device, GroupMacConfiguration, CommandLinkConfig, EncodeLinkConfig(@Buffer[0], Link));
    Device^.LinkAdded := False;
    Device^.LinkActive := False;
  end;
  if Device^.MacAdded then
    Send(Device, GroupMacConfiguration, CommandMacConfig, EncodeMacConfigTyped(@Buffer[0], OurMacId, ActionRemove,
      MacTypeGroupOwner, Device^.Address, 0, False, False, False, 0, False));
  Device^.MacAdded := False;
  if Device^.PhyAdded then
    SendPhyContext(Device, ActionRemove, Device^.PhyFrequency, 20, 0);
  Device^.PhyAdded := False;
  Device^.GroupKey := False;
  Report(Device, 'access point stopped');
end;

function IntelUpdateBeacon(Context: Pointer; Beacon: PByte; Length: Integer; TimOffset: Integer): Boolean;
var
  Device: PIntelDevice;
begin
  Device := PIntelDevice(Context);
  Result := Device^.AccessPointRunning and SendBeacon(Device, Beacon, Length);
end;

function IntelAddStation(Context: Pointer; const Station: TWirelessStationParameters): Boolean;
var
  Device: PIntelDevice;
  Index, Free: Integer;
  Entry: ^TAccessPointStation;
  Tlc: TTlcValues;
  Bitmap: Word;
  Length: Integer;
begin
  Device := PIntelDevice(Context);
  Result := False;
  if not Device^.AccessPointRunning then
    Exit;
  Index := FindStation(Device, @Station.Address[0]);
  if Index >= 0 then
    RemoveClient(Device, Index);
  Free := -1;
  for Index := MaximumAccessPointStations - 1 downto 0 do
    if not Device^.AccessPointStations[Index].Used then
      Free := Index;
  if Free < 0 then
  begin
    Report(Device, 'access point: no room for another station');
    Exit;
  end;
  Entry := @Device^.AccessPointStations[Free];
  Entry^.StationId := FirstClientStationId + Free;
  Entry^.Address := Station.Address;
  Entry^.AssociationId := Station.AssociationId;
  Entry^.ManagementProtection := Station.UseManagementProtection;
  Entry^.PairwiseKey := False;
  Entry^.Authorized := False;
  if not Send(Device, GroupMacConfiguration, CommandStaConfig, EncodeStaConfigTyped(@Buffer[0], Entry^.StationId,
    OurLinkId, Station.Address, StationTypePeer, Station.AssociationId, Station.UseManagementProtection,
    (Station.UseHt or Station.UseVht) and (Device^.TxChains = 3))) then
  begin
    Report(Device, 'access point: the station was refused');
    Exit;
  end;
  if not AddStationQueue(Device, @Entry^.Queue, Entry^.StationId, 0,
    StationQueueSize(Station.UseHe)) then
  begin
    RemoveStationId(Device, Entry^.StationId);
    Report(Device, 'access point: no queue for the station');
    Exit;
  end;
  Entry^.Used := True;
  { Firmware rate scaling for the client (TLC v4 with its station id). }
  FillChar(Tlc, SizeOf(Tlc), 0);
  if Station.UseVht then
  begin
    Tlc.Mode := TlcModeVht;
    Bitmap := $03FF;
  end
  else if Station.UseHt then
  begin
    Tlc.Mode := TlcModeHt;
    Bitmap := $00FF;
  end
  else
  begin
    Tlc.Mode := TlcModeNonHt;
    Bitmap := 0;
  end;
  Tlc.MaximumWidth := TlcWidth20;
  Tlc.Chains := Byte(Device^.TxChains);
  Tlc.Flags := $0002;
  Tlc.NonHtRates := $0FF0 or (Ord(Device^.AccessPointBand = Band24Gigahertz) * $000F);
  Tlc.HtRates[0, 0] := Bitmap;
  if Device^.TxChains = 3 then
    Tlc.HtRates[1, 0] := Bitmap;
  Tlc.MaximumMpdu := 3895;
  Tlc.ShortGuardWidths := Ord(Tlc.Mode <> TlcModeHe) * $0F;
  Length := EncodeTlcConfig(@Buffer[0], Entry^.StationId, Tlc);
  Send(Device, GroupDataPath, CommandTlcConfig, Length);
  Result := True;
  Say(Device, 'access point: station added, id ');
  DebugWriteDecimal(Entry^.StationId);
  DebugWrite(', AID ');
  DebugWriteDecimal(Station.AssociationId);
  DebugWrite(', queue ');
  DebugWriteDecimal(Entry^.Queue.Id);
  SayEnd;
end;

procedure IntelRemoveStation(Context: Pointer; const Address: TWirelessAddress);
var
  Device: PIntelDevice;
  Index: Integer;
begin
  Device := PIntelDevice(Context);
  Index := FindStation(Device, @Address[0]);
  if Index >= 0 then
    RemoveClient(Device, Index);
end;

procedure IntelSetStationAuthorized(Context: Pointer; const Address: TWirelessAddress; Authorized: Boolean);
var
  Device: PIntelDevice;
  Index: Integer;
begin
  Device := PIntelDevice(Context);
  Index := FindStation(Device, @Address[0]);
  if Index >= 0 then
    Device^.AccessPointStations[Index].Authorized := Authorized;
end;

{ --- Remain on channel, channel ---------------------------------------------------- }

function IntelRemainOnChannel(Context: Pointer; Frequency: LongWord; Milliseconds: LongWord): Boolean;
var
  Device: PIntelDevice;
  Version: Integer;
  Activity: LongWord;
begin
  Device := PIntelDevice(Context);
  Result := False;
  if not Device^.Running or not Device^.MldApi then
    Exit;
  Version := CommandVersion(Device^.Image^, GroupMacConfiguration, CommandRemainOnChannel, 0);
  if Version < 3 then
  begin
    Report(Device, 'remain-on-channel: the firmware has no ROC_CMD (version 3 or later)');
    Exit;
  end;
  if Device^.RemainOnChannelActive then
  begin
    Send(Device, GroupMacConfiguration, CommandRemainOnChannel, EncodeRemainOnChannel(@Buffer[0], Version,
      ActionRemove, Device^.RemainOnChannelActivity, AuxiliaryStationId, 0, 0, Device^.Address, 0, 0));
    Device^.RemainOnChannelActive := False;
    Device^.RemainOnChannelStarted := False;
  end;
  if Milliseconds = 0 then
    Exit(True);
  if not Device^.AuxiliaryAdded then
  begin
    if not Send(Device, GroupMacConfiguration, CommandAuxStation, EncodeAuxStation(@Buffer[0], AuxiliaryStationId, 0))
      or not AddStationQueue(Device, @Device^.AuxiliaryQueue, AuxiliaryStationId, ManagementTid,
      ManagementTidQueueSize) then
    begin
      Report(Device, 'remain-on-channel: the auxiliary station was refused');
      Exit;
    end;
    Device^.AuxiliaryAdded := True;
  end;
  if Device^.Mode = WirelessModeStation then
    Activity := RocActivityHotspot
  else
  begin
    { P2P: discovery on the P2P device's MAC (iwl_mld_start_roc for a
      P2P_DEVICE interface: ROC_ACTIVITY_P2P_DISC over the auxiliary
      station). }
    Activity := RocActivityP2pDiscovery;
    AddP2pDevice(Device);
  end;
  Device^.AccessPointBand := FrequencyBand(Frequency);
  Result := Send(Device, GroupMacConfiguration, CommandRemainOnChannel, EncodeRemainOnChannel(@Buffer[0], Version,
    ActionAdd, Activity, AuxiliaryStationId, FrequencyToChannel(Frequency), PhyBand(Frequency), Device^.Address,
    MillisecondsToTu(Milliseconds), RocMinimumDelayTu));
  if Result then
  begin
    Device^.RemainOnChannelActive := True;
    Device^.RemainOnChannelActivity := Activity;
  end
  else
    Report(Device, 'remain-on-channel was refused');
end;

procedure NoteRemainOnChannel(Device: PIntelDevice; Payload: PByte; Length: Integer);
begin
  if Length < 12 then
    Exit;
  { iwl_roc_notif: success, started, activity. }
  Device^.RemainOnChannelStarted := (GetLong(Payload, 0) <> 0) and (GetLong(Payload, 4) <> 0);
  if (GetLong(Payload, 4) = 0) and (GetLong(Payload, 8) = Device^.RemainOnChannelActivity) then
    Device^.RemainOnChannelActive := False;
end;

procedure ReclaimAccessPointQueue(Device: PIntelDevice; QueueId: Word; Ssn: Word);
var
  Index: Integer;

  procedure Reclaim(Queue: PTransmitQueue);
  begin
    if Queue^.Active and (Queue^.Id = QueueId) then
      ReclaimQueue(Queue, Ssn);
  end;

begin
  Reclaim(@Device^.BroadcastQueue);
  Reclaim(@Device^.MulticastQueue);
  Reclaim(@Device^.AuxiliaryQueue);
  for Index := 0 to MaximumAccessPointStations - 1 do
    if Device^.AccessPointStations[Index].Used then
      Reclaim(@Device^.AccessPointStations[Index].Queue);
end;

var
  FixedRateReports: array[0..1] of Integer;

procedure NoteFixedRateStatus(Device: PIntelDevice; QueueId: Word; Status: Word; InitialRate: LongWord);
const
  TransmitSuccess = $01;
  TransmitDirectDone = $02;
  MaximumReports = 8;
var
  Kind: Integer;
  Fine: Boolean;
begin
  if Device^.BroadcastQueue.Active and (Device^.BroadcastQueue.Id = QueueId) then
    Kind := 0
  else if Device^.AuxiliaryQueue.Active and (Device^.AuxiliaryQueue.Id = QueueId) then
    Kind := 1
  else
    Exit;
  Fine := (Status and $FF) in [TransmitSuccess, TransmitDirectDone];
  if (FixedRateReports[Kind] >= MaximumReports) or (Fine and (FixedRateReports[Kind] > 0)) then
    Exit;
  Inc(FixedRateReports[Kind]);
  if Kind = 0 then
    Say(Device, 'broadcast queue: ')
  else
    Say(Device, 'auxiliary queue: ');
  if Fine then
    DebugWrite('first frame at the fixed legacy rate sent')
  else
  begin
    DebugWrite('a frame at the fixed legacy rate failed, status 0x');
    DebugWriteHex(Status, 4);
  end;
  DebugWrite(' (rate_n_flags asked 0x');
  if Device^.AccessPointBand <> Band24Gigahertz then
    DebugWriteHex((LongWord(1) shl 14) or (LongWord(1) shl 8), 8)
  else
    DebugWriteHex(LongWord(1) shl 14, 8);
  DebugWrite(', the firmware''s initial rate 0x');
  DebugWriteHex(InitialRate, 8);
  DebugWrite(', TX_CMD version ');
  DebugWriteDecimal(CommandVersion(Device^.Image^, 0, $1C, 0));
  DebugWrite(')');
  SayEnd;
end;

function IntelSetChannel(Context: Pointer; Frequency: LongWord; ChannelWidth: LongWord): Boolean;
var
  Device: PIntelDevice;
  Action: LongWord;
begin
  Device := PIntelDevice(Context);
  Result := False;
  if not Device^.Running or not Device^.MldApi or Device^.StationAdded then
    Exit;
  if Device^.PhyAdded then
    Action := ActionModify
  else
    Action := ActionAdd;
  Result := SendPhyContext(Device, Action, Frequency, ChannelWidth, 0);
  if Result then
  begin
    Device^.PhyAdded := True;
    Device^.ChannelTuned := True;
    Device^.AccessPointBand := FrequencyBand(Frequency);
  end;
end;

function IntelDriverExtensions(Device: PIntelDevice; out Extensions: TWirelessDriverExtensions): Boolean;
begin
  FillChar(Extensions, SizeOf(Extensions), 0);
  Result := Device^.MldApi;
  if not Result then
    Exit;
  Extensions.SetMode := @IntelSetMode;
  Extensions.StartAccessPoint := @IntelStartAccessPoint;
  Extensions.StopAccessPoint := @IntelStopAccessPoint;
  Extensions.UpdateBeacon := @IntelUpdateBeacon;
  Extensions.AddStation := @IntelAddStation;
  Extensions.RemoveStation := @IntelRemoveStation;
  Extensions.SetStationAuthorized := @IntelSetStationAuthorized;
  Extensions.SetChannel := @IntelSetChannel;
  Extensions.Disassociating := @IntelDisassociating;
  if CommandVersion(Device^.Image^, GroupMacConfiguration, CommandRemainOnChannel, 0) >= 3 then
    Extensions.RemainOnChannel := @IntelRemainOnChannel;
end;

end.
