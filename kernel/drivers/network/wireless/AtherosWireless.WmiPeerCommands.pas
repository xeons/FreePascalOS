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
  WMI-TLV commands of a vdev's peers, built as wmi-tlv.c builds them,
  pure: keys (ath10k_wmi_tlv_op_gen_vdev_install_key), peers (create,
  delete, flush, set param, assoc), station power save, keep-alive and
  WMM parameters.
}
unit AtherosWireless.WmiPeerCommands;

{$mode objfpc}
{$pointermath on}

interface

uses
  Wireless.Adapters,
  AtherosWireless.WmiConstants,
  AtherosWireless.WmiCommands;

type
  TWmiKeyParameters = record
    VdevId: LongWord;
    KeyIndex: LongWord;
    KeyFlags: LongWord;
    Cipher: LongWord;
    KeyLength: LongWord;
    TransmitMicLength: LongWord;
    ReceiveMicLength: LongWord;
    Address: TWmiAddress;
    HasKey: Boolean;
    Key: array[0..31] of Byte;
  end;

  { wmi_peer_assoc_complete_arg. }
  TWmiPeerAssociation = record
    Address: TWmiAddress;
    VdevId: LongWord;
    Reassociation: Boolean;
    AssociationId: LongWord;
    Flags: LongWord;
    Capabilities: LongWord;
    ListenInterval: LongWord;
    HtCapabilities: LongWord;
    MaximumMpdu: LongWord;
    MpduDensity: LongWord;
    RateCapabilities: LongWord;
    SpatialStreams: LongWord;
    VhtCapabilities: LongWord;
    PhyMode: LongWord;
    LegacyRateCount: Integer;
    LegacyRates: array[0..MaximumRateSetEntries - 1] of Byte;
    HtRateCount: Integer;
    HtRates: array[0..MaximumRateSetEntries - 1] of Byte;
    VhtReceiveMaximumRate: LongWord;
    VhtReceiveMcsSet: LongWord;
    VhtTransmitMaximumRate: LongWord;
    VhtTransmitMcsSet: LongWord;
  end;

  TWmiWmmAccessCategory = record
    ContentionWindowMinimum, ContentionWindowMaximum, Aifs, Txop, Acm, NoAck: LongWord;
  end;
  { In wmi_tlv_vdev_set_wmm_cmd's order: BE, BK, VI, VO. }
  TWmiWmmParameters = array[0..3] of TWmiWmmAccessCategory;

{ ath10k_set_key and ath10k_send_key for a station's key (the ABI's
  kinds: 1 pairwise, 2 group): WMI_KEY_PAIRWISE with the access point's
  address (sta->addr), WMI_KEY_GROUP with the BSSID (bss_conf.bssid, sta
  NULL); the cipher and MIC lengths; Disable: DISABLE_KEY, the pairwise
  key as WMI_CIPHER_NONE without data, a group key with its data (the
  caller puts junk there). 0, or -95 for a cipher the firmware does not
  do, -22 for a key too long. }
function FillKeyParameters(VdevId: LongWord; const Key: TWirelessKey; const Bssid: TWmiAddress; Disable: Boolean;
  out Parameters: TWmiKeyParameters): Integer;
function BuildVdevInstallKey(Buffer: PByte; const Key: TWmiKeyParameters): Integer;
function BuildPeerCreate(Buffer: PByte; VdevId: LongWord; const Address: TWmiAddress; PeerType: LongWord): Integer;
function BuildPeerDelete(Buffer: PByte; VdevId: LongWord; const Address: TWmiAddress): Integer;
function BuildPeerFlushTids(Buffer: PByte; VdevId: LongWord; const Address: TWmiAddress; Tids: LongWord): Integer;
function BuildPeerSetParameter(Buffer: PByte; VdevId: LongWord; const Address: TWmiAddress;
  Parameter, Value: LongWord): Integer;
function BuildPeerAssociate(Buffer: PByte; const Association: TWmiPeerAssociation): Integer;
function BuildStaPowerSaveMode(Buffer: PByte; VdevId, Mode: LongWord): Integer;
function BuildStaPowerSaveParameter(Buffer: PByte; VdevId, Parameter, Value: LongWord): Integer;
function BuildStaKeepAlive(Buffer: PByte; VdevId, Enabled, Method, Interval: LongWord): Integer;
function BuildVdevSetWmm(Buffer: PByte; VdevId: LongWord; const Wmm: TWmiWmmParameters): Integer;
{ ath10k_wmi_tlv_op_gen_vdev_sta_uapsd for one access category, as
  ath10k_conf_tx_uapsd sends it (service interval 0, suspend and delay
  intervals WMI_STA_UAPSD_MAX_INTERVAL_MSEC). }
function BuildStaUapsdAutoTrigger(Buffer: PByte; VdevId: LongWord; const Peer: TWmiAddress;
  AccessCategory, UserPriority: LongWord): Integer;

implementation

uses
  AtherosWireless.Bytes;

const
  KeyKindPairwise = 1;
  CipherSuiteTkip = 2;
  CipherSuiteCcmp = 4;
  ErrorInvalid = -22;
  ErrorNotSupported = -95;

function FillKeyParameters(VdevId: LongWord; const Key: TWirelessKey; const Bssid: TWmiAddress; Disable: Boolean;
  out Parameters: TWmiKeyParameters): Integer;
begin
  FillChar(Parameters, SizeOf(Parameters), 0);
  Parameters.VdevId := VdevId;
  Parameters.KeyIndex := Key.KeyIndex;
  Parameters.KeyLength := Key.KeyLength;
  if Key.Kind = KeyKindPairwise then
  begin
    Parameters.KeyFlags := KeyPairwise;
    Move(Key.Address, Parameters.Address, 6);
  end
  else
  begin
    Parameters.KeyFlags := KeyGroup;
    Parameters.Address := Bssid;
  end;
  case Key.Cipher of
    CipherSuiteCcmp:
      Parameters.Cipher := CipherAesCcm;
    CipherSuiteTkip:
      begin
        Parameters.Cipher := CipherTkip;
        Parameters.TransmitMicLength := 8;
        Parameters.ReceiveMicLength := 8;
      end;
  else
    Exit(ErrorNotSupported);
  end;
  if Key.KeyLength > SizeOf(Parameters.Key) then
    Exit(ErrorInvalid);
  Parameters.HasKey := True;
  Move(Key.Key[0], Parameters.Key[0], Key.KeyLength);
  if Disable and (Key.Kind = KeyKindPairwise) then
  begin
    Parameters.Cipher := CipherNone;
    Parameters.HasKey := False;
  end;
  Result := 0;
end;

function BuildVdevInstallKey(Buffer: PByte; const Key: TWmiKeyParameters): Integer;
var
  Command: PByte;
  Length: LongWord;
begin
  Result := 0;
  { wmi_vdev_install_key_cmd: the sequence counters stay zero. }
  Command := StartStructure(Buffer, Result, TagVdevInstallKey, 92);
  PutLe32(Command, Key.VdevId);
  PutAddress(Command + 4, Key.Address);
  PutLe32(Command + 12, Key.KeyIndex);
  PutLe32(Command + 16, Key.KeyFlags);
  PutLe32(Command + 20, Key.Cipher);
  PutLe32(Command + 80, Key.KeyLength);
  PutLe32(Command + 84, Key.TransmitMicLength);
  PutLe32(Command + 88, Key.ReceiveMicLength);
  Length := RoundUp4(Key.KeyLength);
  PutTlv(Buffer + Result, TagArrayByte, Length);
  Inc(Result, TlvHeaderBytes);
  FillChar((Buffer + Result)^, Length, 0);
  if Key.HasKey then
    Move(Key.Key[0], (Buffer + Result)^, Key.KeyLength);
  Inc(Result, Length);
end;

function BuildPeerCreate(Buffer: PByte; VdevId: LongWord; const Address: TWmiAddress; PeerType: LongWord): Integer;
var
  Command: PByte;
begin
  Result := 0;
  Command := StartStructure(Buffer, Result, TagPeerCreate, 16);
  PutLe32(Command, VdevId);
  PutAddress(Command + 4, Address);
  PutLe32(Command + 12, PeerType);
end;

function BuildPeerDelete(Buffer: PByte; VdevId: LongWord; const Address: TWmiAddress): Integer;
var
  Command: PByte;
begin
  Result := 0;
  Command := StartStructure(Buffer, Result, TagPeerDelete, 12);
  PutLe32(Command, VdevId);
  PutAddress(Command + 4, Address);
end;

function BuildPeerFlushTids(Buffer: PByte; VdevId: LongWord; const Address: TWmiAddress; Tids: LongWord): Integer;
var
  Command: PByte;
begin
  Result := 0;
  Command := StartStructure(Buffer, Result, TagPeerFlushTids, 16);
  PutLe32(Command, VdevId);
  PutAddress(Command + 4, Address);
  PutLe32(Command + 12, Tids);
end;

function BuildPeerSetParameter(Buffer: PByte; VdevId: LongWord; const Address: TWmiAddress;
  Parameter, Value: LongWord): Integer;
var
  Command: PByte;
begin
  Result := 0;
  Command := StartStructure(Buffer, Result, TagPeerSetParameter, 20);
  PutLe32(Command, VdevId);
  PutAddress(Command + 4, Address);
  PutLe32(Command + 12, Parameter);
  PutLe32(Command + 16, Value);
end;

function BuildPeerAssociate(Buffer: PByte; const Association: TWmiPeerAssociation): Integer;
var
  Command, Rates: PByte;
  Length: LongWord;
begin
  Result := 0;
  Command := StartStructure(Buffer, Result, TagPeerAssociate, 76);
  PutAddress(Command, Association.Address);
  PutLe32(Command + 8, Association.VdevId);
  if Association.Reassociation then
    PutLe32(Command + 12, 0)
  else
    PutLe32(Command + 12, 1);
  PutLe32(Command + 16, Association.AssociationId);
  PutLe32(Command + 20, Association.Flags);
  PutLe32(Command + 24, Association.Capabilities);
  PutLe32(Command + 28, Association.ListenInterval);
  PutLe32(Command + 32, Association.HtCapabilities);
  PutLe32(Command + 36, Association.MaximumMpdu);
  PutLe32(Command + 40, Association.MpduDensity);
  PutLe32(Command + 44, Association.RateCapabilities);
  PutLe32(Command + 48, Association.SpatialStreams);
  PutLe32(Command + 52, Association.VhtCapabilities);
  PutLe32(Command + 56, Association.PhyMode);
  { ht_info[2] stays zero. }
  PutLe32(Command + 68, Association.LegacyRateCount);
  PutLe32(Command + 72, Association.HtRateCount);
  Length := RoundUp4(Association.LegacyRateCount);
  PutTlv(Buffer + Result, TagArrayByte, Length);
  Rates := Buffer + Result + TlvHeaderBytes;
  FillChar(Rates^, Length, 0);
  if Association.LegacyRateCount > 0 then
    Move(Association.LegacyRates[0], Rates^, Association.LegacyRateCount);
  Inc(Result, TlvHeaderBytes + Length);
  Length := RoundUp4(Association.HtRateCount);
  PutTlv(Buffer + Result, TagArrayByte, Length);
  Rates := Buffer + Result + TlvHeaderBytes;
  FillChar(Rates^, Length, 0);
  if Association.HtRateCount > 0 then
    Move(Association.HtRates[0], Rates^, Association.HtRateCount);
  Inc(Result, TlvHeaderBytes + Length);
  Command := StartStructure(Buffer, Result, TagVhtRateSet, 16);
  PutLe32(Command, Association.VhtReceiveMaximumRate);
  PutLe32(Command + 4, Association.VhtReceiveMcsSet);
  PutLe32(Command + 8, Association.VhtTransmitMaximumRate);
  PutLe32(Command + 12, Association.VhtTransmitMcsSet);
end;

function BuildStaPowerSaveMode(Buffer: PByte; VdevId, Mode: LongWord): Integer;
var
  Command: PByte;
begin
  Result := 0;
  Command := StartStructure(Buffer, Result, TagStaPowerSaveMode, 8);
  PutLe32(Command, VdevId);
  PutLe32(Command + 4, Mode);
end;

function BuildStaPowerSaveParameter(Buffer: PByte; VdevId, Parameter, Value: LongWord): Integer;
var
  Command: PByte;
begin
  Result := 0;
  Command := StartStructure(Buffer, Result, TagStaPowerSaveParameter, 12);
  PutLe32(Command, VdevId);
  PutLe32(Command + 4, Parameter);
  PutLe32(Command + 8, Value);
end;

function BuildStaKeepAlive(Buffer: PByte; VdevId, Enabled, Method, Interval: LongWord): Integer;
var
  Command: PByte;
begin
  Result := 0;
  Command := StartStructure(Buffer, Result, TagStaKeepAlive, 16);
  PutLe32(Command, VdevId);
  PutLe32(Command + 4, Enabled);
  PutLe32(Command + 8, Method);
  PutLe32(Command + 12, Interval);
  { wmi_sta_keepalive_arp_resp: the addresses zero (not given). }
  StartStructure(Buffer, Result, TagStaKeepAliveArpResponse, 16);
end;

function BuildVdevSetWmm(Buffer: PByte; VdevId: LongWord; const Wmm: TWmiWmmParameters): Integer;
var
  Command, Category: PByte;
  Index: Integer;
begin
  Result := 0;
  Command := StartStructure(Buffer, Result, TagVdevSetWmm, 4 + 4 * 28);
  PutLe32(Command, VdevId);
  for Index := 0 to 3 do
  begin
    Category := Command + 4 + Index * 28 + 4;
    PutLe32(Category, Wmm[Index].ContentionWindowMinimum);
    PutLe32(Category + 4, Wmm[Index].ContentionWindowMaximum);
    PutLe32(Category + 8, Wmm[Index].Aifs);
    PutLe32(Category + 12, Wmm[Index].Txop);
    PutLe32(Category + 16, Wmm[Index].Acm);
    PutLe32(Category + 20, Wmm[Index].NoAck);
  end;
end;

function BuildStaUapsdAutoTrigger(Buffer: PByte; VdevId: LongWord; const Peer: TWmiAddress;
  AccessCategory, UserPriority: LongWord): Integer;
var
  Command, Parameters: PByte;
begin
  Result := 0;
  { wmi_sta_uapsd_auto_trig_cmd_fixed_param: vdev, peer, num_ac. }
  Command := StartStructure(Buffer, Result, TagStaUapsdAutoTrigger, 4 + 8 + 4);
  PutLe32(Command, VdevId);
  PutAddress(Command + 4, Peer);
  PutLe32(Command + 12, 1);
  PutTlv(Buffer + Result, TagArrayStruct, TlvHeaderBytes + 20);
  Inc(Result, TlvHeaderBytes);
  Parameters := StartStructure(Buffer, Result, TagStaUapsdAutoTriggerParameter, 20);
  PutLe32(Parameters, AccessCategory);
  PutLe32(Parameters + 4, UserPriority);
  PutLe32(Parameters + 8, 0);
  PutLe32(Parameters + 12, UapsdMaximumInterval);
  PutLe32(Parameters + 16, UapsdMaximumInterval);
end;

end.
