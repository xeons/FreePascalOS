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
  The firmware commands of an access point, a P2P group owner and a P2P
  client on the MLD interface (iwlwifi's mvm/mld-mac.c, mld-sta.c,
  mac-ctxt.c, time-event.c; fw/api/mac-cfg.h, tx.h, time-event.h):

    - MAC_CONFIG with the MAC type (BSS station, P2P client, GO - which
      is also the AP's type - and the P2P device) and the filter flags
      of each (iwl_mvm_mld_mac_ctxt_cmd_ap_go: probe requests and
      beacons; the station's: multicast, beacons until associated);
    - STA_CONFIG for the AP's internal stations (the broadcast station
      for management frames, the multicast station for group traffic
      after DTIM beacons) and for each associated client (a peer);
      AUX_STA_CMD for the auxiliary station remain-on-channel uses;
    - BEACON_TEMPLATE_CMD (v10-v14, iwl_mvm_mac_ctxt_send_beacon_v9):
      the template, the TIM's offset and size, the CSA and ECSA
      counters' elements (and the broadcast TWT's from v14), the beacon
      rate flags (CCK on 2.4 GHz, the firmware's rate index);
    - ROC_CMD (v3-v6, iwl_mvm_roc_add_cmd): remain on a channel for P2P
      discovery or negotiation, its duration and delay in TU; and its
      ROC_NOTIF.

  Pure: the host test checks them against iwlwifi's layouts.
}
unit IntelWireless.AccessPointCommands;

{$mode objfpc}
{$pointermath on}

interface

const
  { FW_MAC_TYPE_*. }
  MacTypeP2pDevice = 6;
  MacTypeP2pClient = 7;
  MacTypeGroupOwner = 8;
  { MAC_CFG_FILTER_*. }
  MacFilterPromiscuous = $01;
  MacFilterControlAndManagement = $02;
  MacFilterGroup = $04;
  MacFilterBeacon = $08;
  MacFilterBroadcastProbeResponse = $10;
  MacFilterProbeRequest = $20;
  { enum iwl_fw_sta_type. }
  StationTypePeer = 0;
  StationTypeBroadcastManagement = 1;
  StationTypeMulticast = 2;
  { Commands. }
  CommandAuxStation = $0B;
  CommandRemainOnChannel = $0E;
  CommandRemainOnChannelNotification = $F8;
  CommandBeaconTemplate = $91;
  CommandBeaconNotification = $90;
  { enum iwl_roc_activity. }
  RocActivityHotspot = 0;
  RocActivityP2pDiscovery = 1;
  RocActivityP2pTransmitReceive = 2;
  RocActivityP2pNegotiation = 3;
  BeaconTemplateHeaderBytes = 32;
  { IWL_MAC_BEACON_CCK (v11 on) and _V1. }
  BeaconFlagCck = $20;
  BeaconFlagCckVersion1 = $100;
  { AUX_ROC_MIN_DELAY: 200 ms in TU. }
  RocMinimumDelayTu = 195;

{ MAC_CONFIG (iwl_mac_config_cmd_v3, 52 bytes) for any MAC type. }
function EncodeMacConfigTyped(Buffer: PByte; MacId, Action, MacType: LongWord; const Address: array of Byte;
  Filter: LongWord; HeSupport, HeApSupport: Boolean; Associated: Boolean; AssociationId: Word;
  DiscoverabilityExtended: Boolean): Integer;
{ The filter flags iwlwifi gives each kind of MAC. }
function AccessPointFilterFlags: LongWord;
function StationFilterFlags(Associated: Boolean): LongWord;
{ STA_CONFIG (iwl_sta_cfg_cmd_v1, 96 bytes). }
function EncodeStaConfigTyped(Buffer: PByte; StationId, LinkId: LongWord; const PeerAddress: array of Byte;
  StationType: LongWord; AssociationId: Word; ManagementProtection, Mimo: Boolean): Integer;
{ AUX_STA_CMD (iwl_aux_sta_cmd). }
function EncodeAuxStation(Buffer: PByte; StationId, LmacId: LongWord): Integer;
{ BEACON_TEMPLATE_CMD: the 32-byte header and the frame after it.
  Version: the command's version (10-14); TwoGigahertz picks 1 Mbit/s
  CCK over 6 Mbit/s OFDM. 0 if the frame is no beacon or too long. }
function EncodeBeaconTemplate(Buffer: PByte; Capacity: Integer; Frame: PByte; Length: Integer; Version: Integer;
  LinkId: LongWord; TwoGigahertz: Boolean): Integer;
{ iwl_find_ie_offset: the offset of element Id in a beacon or probe
  response (from the frame's start), 0 if absent. }
function FindElementOffset(Frame: PByte; Length: Integer; Id: Byte): Integer;
{ ROC_CMD; Version 6 and up carry the interval and repetitions. }
function EncodeRemainOnChannel(Buffer: PByte; Version: Integer; Action, Activity, StationId: LongWord;
  Channel: LongWord; Band: Byte; const Address: array of Byte; DurationTu, DelayTu: LongWord): Integer;
function MillisecondsToTu(Milliseconds: LongWord): LongWord;

implementation

uses
  IntelWireless.Bytes,
  IntelWireless.Commands;

procedure Zero(Buffer: PByte; Count: Integer);
begin
  FillChar(Buffer^, Count, 0);
end;

function EncodeMacConfigTyped(Buffer: PByte; MacId, Action, MacType: LongWord; const Address: array of Byte;
  Filter: LongWord; HeSupport, HeApSupport: Boolean; Associated: Boolean; AssociationId: Word;
  DiscoverabilityExtended: Boolean): Integer;
begin
  Zero(Buffer, 52);
  PutLong(Buffer, 0, MacId);
  PutLong(Buffer, 4, Action);
  PutLong(Buffer, 8, MacType);
  Move(Address[0], Buffer[12], 6);
  PutLong(Buffer, 20, Filter);
  { wifi_gen_v2: he_support, he_ap_support (the AP's own HE). }
  if HeSupport then
    PutWord(Buffer, 24, 1);
  if HeApSupport then
    PutWord(Buffer, 26, 1);
  { nic_not_ack_enabled for every MAC type
    (iwl_mvm_mld_mac_ctxt_cmd_common): our HE has no ACK_EN. }
  PutLong(Buffer, 32, 1);
  if MacType = MacTypeP2pDevice then
    PutLong(Buffer, 36, Ord(DiscoverabilityExtended))
  else if Associated then
  begin
    Buffer[36] := 1;
    PutWord(Buffer, 40, AssociationId);
  end;
  Result := 52;
end;

function AccessPointFilterFlags: LongWord;
begin
  { iwl_mvm_mac_ctxt_cmd_ap_set_filter_flags with beacons always passed
    (needed for HT protection; mvm->drop_bcn_ap_mode off). }
  Result := MacFilterProbeRequest or MacFilterBeacon;
end;

function StationFilterFlags(Associated: Boolean): LongWord;
begin
  Result := MacFilterGroup;
  if not Associated then
    Result := Result or MacFilterBeacon;
end;

function EncodeStaConfigTyped(Buffer: PByte; StationId, LinkId: LongWord; const PeerAddress: array of Byte;
  StationType: LongWord; AssociationId: Word; ManagementProtection, Mimo: Boolean): Integer;
begin
  Zero(Buffer, 96);
  PutLong(Buffer, 0, StationId);
  PutLong(Buffer, 4, LinkId);
  Move(PeerAddress[0], Buffer[8], 6);
  Move(PeerAddress[0], Buffer[16], 6);
  PutLong(Buffer, 24, StationType);
  PutLong(Buffer, 28, AssociationId);
  PutLong(Buffer, 36, Ord(ManagementProtection));
  PutLong(Buffer, 40, Ord(Mimo));
  if StationType = StationTypePeer then
    { tx_ampdu_max_size: 64 KiB (exponent 3). }
    PutLong(Buffer, 60, 3);
  Result := 96;
end;

function EncodeAuxStation(Buffer: PByte; StationId, LmacId: LongWord): Integer;
begin
  Zero(Buffer, 16);
  PutLong(Buffer, 0, StationId);
  PutLong(Buffer, 4, LmacId);
  Result := 16;
end;

function FindElementOffset(Frame: PByte; Length: Integer; Id: Byte): Integer;
var
  Offset: Integer;
begin
  Result := 0;
  { The elements of a beacon or probe response start after the 24-byte
    header, the timestamp, the interval and the capability. }
  Offset := 36;
  while Offset + 2 <= Length do
  begin
    if Offset + 2 + Frame[Offset + 1] > Length then
      Exit;
    if Frame[Offset] = Id then
      Exit(Offset);
    Inc(Offset, 2 + Frame[Offset + 1]);
  end;
end;

function EncodeBeaconTemplate(Buffer: PByte; Capacity: Integer; Frame: PByte; Length: Integer; Version: Integer;
  LinkId: LongWord; TwoGigahertz: Boolean): Integer;
var
  Flags: Word;
  Tim: Integer;
begin
  Result := 0;
  if (Length < 36) or (Frame[0] <> $80) or (BeaconTemplateHeaderBytes + Length > Capacity) then
    Exit;
  Zero(Buffer, BeaconTemplateHeaderBytes);
  { iwl_mvm_mac_ctxt_get_beacon_flags: the lowest basic rate, rate index
    0 either way (1 Mbit/s CCK, or 6 Mbit/s as OFDM index 0). }
  Flags := 0;
  if TwoGigahertz then
    if Version > 10 then
      Flags := BeaconFlagCck
    else
      Flags := BeaconFlagCckVersion1;
  PutWord(Buffer, 0, Length);
  PutWord(Buffer, 2, Flags);
  PutLong(Buffer, 12, LinkId);
  Tim := FindElementOffset(Frame, Length, 5);
  if Tim > 0 then
  begin
    PutLong(Buffer, 16, Tim);
    if Version < 14 then
      PutLong(Buffer, 20, Frame[Tim + 1]);
  end;
  if Version >= 14 then
    PutLong(Buffer, 20, FindElementOffset(Frame, Length, 216));
  PutLong(Buffer, 24, FindElementOffset(Frame, Length, 60));
  PutLong(Buffer, 28, FindElementOffset(Frame, Length, 37));
  Move(Frame^, Buffer[BeaconTemplateHeaderBytes], Length);
  Result := BeaconTemplateHeaderBytes + Length;
end;

function MillisecondsToTu(Milliseconds: LongWord): LongWord;
begin
  { MSEC_TO_TU: x * 1000 / 1024. }
  Result := (QWord(Milliseconds) * 1000) div 1024;
end;

function EncodeRemainOnChannel(Buffer: PByte; Version: Integer; Action, Activity, StationId: LongWord;
  Channel: LongWord; Band: Byte; const Address: array of Byte; DurationTu, DelayTu: LongWord): Integer;
begin
  Zero(Buffer, 44);
  PutLong(Buffer, 0, Action);
  PutLong(Buffer, 4, Activity);
  PutLong(Buffer, 8, StationId);
  { iwl_fw_channel_info: channel, band, width 20 MHz, control position. }
  PutLong(Buffer, 12, Channel);
  Buffer[16] := Band;
  Buffer[17] := 0;
  Buffer[18] := 0;
  Move(Address[0], Buffer[20], 6);
  PutLong(Buffer, 28, DelayTu);
  PutLong(Buffer, 32, DurationTu);
  if Version >= 6 then
    Result := 44
  else
    Result := 36;
end;

end.
