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
  The firmware's commands for a station before the MLD interface
  (firmware API 59-74 of the AX210 family: no IWL_UCODE_TLV_CAPA_MLD_API_SUPPORT),
  as iwlwifi's mvm sends them then (mac-ctxt.c, binding.c, sta.c,
  phy-ctxt.c, rs-fw.c, the gen2 transport's queue allocation):

    MAC_CONTEXT_CMD (iwl_mac_ctx_cmd), BINDING_CONTEXT_CMD (v2),
    ADD_STA (v12, iwl_mvm_add_sta_cmd), REMOVE_STA (v2), ADD_STA_KEY
    (v2/v3), SCD_QUEUE_CFG (iwl_tx_queue_cfg_cmd: queues before
    SCD_QUEUE_CONFIG v3), PHY_CONTEXT v3 (iwl_phy_context_cmd_v1 with
    its tail), TLC_MNG_CONFIG v3; and for every firmware RLC_CONFIG_CMD
    v2 (the receive chains, which PHY_CONTEXT v4 no longer carries).

  Pure: the host test checks them against iwlwifi's layouts.
}
unit IntelWireless.LegacyCommands;

{$mode objfpc}

interface

const
  CommandMacContext = $28;
  CommandBindingContext = $2B;
  CommandAddStation = $18;
  CommandAddStationKey = $17;
  CommandRemoveStation = $19;
  CommandScdQueueConfigLegacy = $1D;
  CommandRlcConfig = $08;
  AddStationSuccess = $01;
  AddStationStatusMask = $FF;
  MacTypeBssStationLegacy = 5;

  { PHY channel widths and control positions (fw/api/phy-ctxt.h). }
  PhyChannelMode20 = 0;
  PhyChannelMode40 = 1;
  PhyChannelMode80 = 2;
  PhyChannelMode160 = 3;
  PhyControlPositionAbove = $04;

type
  TLegacyMacParameters = record
    Action: LongWord;
    MacId: LongWord;
    Address: array[0..5] of Byte;
    Bssid: array[0..5] of Byte;
    HasBssid: Boolean;
    CckRates: LongWord;
    OfdmRates: LongWord;
    ShortPreamble: Boolean;
    ShortSlot: Boolean;
    Qos: Boolean;
    Ht: Boolean;
    He: Boolean;
    Associated: Boolean;
    AssociationId: Word;
    BeaconInterval: LongWord;
    DtimPeriod: LongWord;
  end;

  TLegacyStationParameters = record
    Modify: Boolean;
    StationId: Byte;
    MacId: LongWord;
    Address: array[0..5] of Byte;
    AssociationId: Word;
    { 20, 40, 80, 160; 0 for a station without HT. }
    ChannelWidth: LongWord;
    Streams: Integer;
    { A-MPDU: the largest the peer takes (exponent of 8K) and the
      density (802.11's minimum MPDU start spacing code). }
    AggregationSizeExponent: LongWord;
    MpduDensity: LongWord;
    Qos: Boolean;
  end;

{ The control channel's position in a wide channel (iwl_mvm_get_ctrl_pos). }
function ControlPosition(Primary, Center: LongWord): Byte;
function PhyChannelWidth(ChannelWidth: LongWord): Byte;

function EncodeMacContext(Buffer: PByte; const Mac: TLegacyMacParameters): Integer;
function EncodeBinding(Buffer: PByte; Action: LongWord; PhyId, MacId: LongWord): Integer;
function EncodeAddStation(Buffer: PByte; const Station: TLegacyStationParameters): Integer;
function EncodeRemoveStation(Buffer: PByte; StationId: Byte): Integer;
{ Cipher: the RSN suite. Version: ADD_STA_KEY's (2 puts the receive PN
  with a hole at bytes 2-3, as iwlwifi does for it). }
function EncodeAddStationKey(Buffer: PByte; Version: Integer; StationId, KeyOffset: Byte; KeyId: LongWord;
  Cipher: LongWord; Multicast: Boolean; Key: PByte; KeyLength: Integer; const ReceiveSequence: array of Byte): Integer;
function EncodeTxQueueConfig(Buffer: PByte; StationId, Tid: Byte; SizeCode: LongWord;
  ByteCountAddress, RingAddress: QWord): Integer;
function EncodePhyContextV1(Buffer: PByte; Action: LongWord; Channel: LongWord; Band, Width, Position: Byte;
  TxChains, RxChains: LongWord): Integer;
function EncodeRlcConfig(Buffer: PByte; PhyId: LongWord; RxChains: LongWord): Integer;
{ Whether RLC_CONFIG is sent after the PHY context: only version 2;
  from version 3 the firmware chooses the receive chains itself
  (iwl_mvm_has_rlc_offload), before 2 they are in the PHY context. }
function RlcConfigWanted(Version: Integer): Boolean;
function EncodeTlcConfigV3(Buffer: PByte; Version: Integer; StationId: Byte; Mode, MaximumWidth, Chains: Byte;
  NonHtRates, McsBitmap: Word; TwoStreams: Boolean; MaximumMpdu: Word; ShortGuardWidths: Byte): Integer;
{ The receive chains word of the PHY context (and RLC). }
function RxChainInfo(RxChains: LongWord): LongWord;

implementation

uses
  IntelWireless.Bytes,
  IntelWireless.Commands;

const
  RlcConfigBytes = 32;
  MacFilterAcceptGroup = $04;
  MacFilterInBeacon = $40;
  MacFilter11ax = $4000;
  MacQosUpdateEdca = $01;
  MacQosTgn = $02;
  MacShortSlot = $10;
  MacShortPreamble = $20;
  StationFlagFat40 = 1 shl 26;
  StationFlagFat80 = 2 shl 26;
  StationFlagFat160 = 3 shl 26;
  StationFlagFatMask = 3 shl 26;
  StationFlagMimo2 = 1 shl 28;
  StationFlagMimoMask = 3 shl 28;
  StationFlagRtsMimoProtection = 1 shl 17;
  StationFlagAggregationSizeShift = 19;
  StationFlagAggregationSizeMask = $F shl 19;
  StationFlagDensityShift = 23;
  StationFlagDensityMask = 7 shl 23;
  StationModifyUapsd = $04;
  KeyFlagCcm = 2;
  KeyFlagGcmp = 5;
  KeyFlagCmac = 6;
  KeyFlagExtended = 4;
  KeyFlagKeyIdShift = 8;
  KeyFlag32Bytes = $1000;
  KeyFlagMulticast = $4000;
  TxQueueEnable = $0001;
  PhyRxChainValidShift = 1;
  PhyRxChainCountShift = 10;
  PhyRxChainMimoCountShift = 12;

function ControlPosition(Primary, Center: LongWord): Byte;
var
  Offset: LongInt;
begin
  Offset := LongInt(Primary) - LongInt(Center);
  if Offset < 0 then
    Result := Byte(((-Offset) - 10) div 20) and $03
  else if Offset > 0 then
    Result := PhyControlPositionAbove or (Byte((Offset - 10) div 20) and $03)
  else
    Result := 0;
end;

function PhyChannelWidth(ChannelWidth: LongWord): Byte;
begin
  case ChannelWidth of
    40: Result := PhyChannelMode40;
    80: Result := PhyChannelMode80;
    160: Result := PhyChannelMode160;
  else
    Result := PhyChannelMode20;
  end;
end;

procedure PutAccessCategory(Buffer: PByte; Offset: Integer; CwMin, CwMax: Word; Aifsn, Fifo: Byte; Txop: Word);
begin
  PutWord(Buffer, Offset, CwMin);
  PutWord(Buffer, Offset + 2, CwMax);
  Buffer[Offset + 4] := Aifsn;
  Buffer[Offset + 5] := 1 shl Fifo;
  PutWord(Buffer, Offset + 6, Txop);
end;

function EncodeMacContext(Buffer: PByte; const Mac: TLegacyMacParameters): Integer;
var
  Filter, QosFlags: LongWord;
const
  StationData = 100;
begin
  { iwl_mac_ctx_cmd (iwl_mvm_mac_ctxt_cmd_common, _sta): id_and_color,
    action, mac_type, tsf_id, node_addr, bssid_addr, cck_rates,
    ofdm_rates, protection_flags, cck_short_preamble, short_slot,
    filter_flags, qos_flags, ac[AC_NUM + 1] (5, 8 bytes each), then
    iwl_mac_data_sta. }
  FillChar(Buffer^, 148, 0);
  PutLong(Buffer, 0, Mac.MacId);
  PutLong(Buffer, 4, Mac.Action);
  PutLong(Buffer, 8, MacTypeBssStationLegacy);
  PutLong(Buffer, 12, 0);
  Move(Mac.Address[0], Buffer[16], 6);
  if Mac.HasBssid then
    Move(Mac.Bssid[0], Buffer[24], 6)
  else
    FillChar(Buffer[24], 6, $FF);
  PutLong(Buffer, 32, Mac.CckRates);
  PutLong(Buffer, 36, Mac.OfdmRates);
  if Mac.ShortPreamble then
    PutLong(Buffer, 44, MacShortPreamble);
  if Mac.ShortSlot then
    PutLong(Buffer, 48, MacShortSlot);
  Filter := MacFilterAcceptGroup;
  if not Mac.Associated then
    Filter := Filter or MacFilterInBeacon;
  if Mac.He then
    Filter := Filter or MacFilter11ax;
  PutLong(Buffer, 52, Filter);
  QosFlags := 0;
  if Mac.Qos then
    QosFlags := QosFlags or MacQosUpdateEdca;
  if Mac.Ht then
    QosFlags := QosFlags or MacQosTgn;
  PutLong(Buffer, 56, QosFlags);
  { EDCA defaults by firmware AC (BK, BE, VI, VO), gen2 FIFOs 0-3; the
    TXOP in microseconds (802.11's 32 us units times 32). }
  PutAccessCategory(Buffer, 60, 15, 1023, 7, 0, 0);
  PutAccessCategory(Buffer, 68, 15, 1023, 3, 1, 0);
  PutAccessCategory(Buffer, 76, 7, 15, 2, 2, 94 * 32);
  PutAccessCategory(Buffer, 84, 3, 7, 2, 3, 47 * 32);
  { iwl_mac_data_sta: is_assoc, dtim_time, dtim_tsf, bi, reserved1,
    dtim_interval, data_policy, listen_interval, assoc_id,
    assoc_beacon_arrive_time. }
  if Mac.Associated then
    PutLong(Buffer, StationData + 0, 1);
  PutLong(Buffer, StationData + 16, Mac.BeaconInterval);
  PutLong(Buffer, StationData + 24, Mac.BeaconInterval * Mac.DtimPeriod);
  PutLong(Buffer, StationData + 32, 10);
  PutLong(Buffer, StationData + 36, Mac.AssociationId);
  Result := 148;
end;

function EncodeBinding(Buffer: PByte; Action: LongWord; PhyId, MacId: LongWord): Integer;
begin
  { iwl_binding_cmd (v2): id_and_color (the PHY's), action, macs[3]
    (the unused ones FW_CTXT_INVALID), phy, lmac_id (0: one LMAC). }
  FillChar(Buffer^, 28, 0);
  PutLong(Buffer, 0, PhyId);
  PutLong(Buffer, 4, Action);
  PutLong(Buffer, 8, MacId);
  PutLong(Buffer, 12, InvalidContext);
  PutLong(Buffer, 16, InvalidContext);
  PutLong(Buffer, 20, PhyId);
  PutLong(Buffer, 24, 0);
  Result := 28;
end;

function EncodeAddStation(Buffer: PByte; const Station: TLegacyStationParameters): Integer;
var
  Flags, Mask: LongWord;
begin
  { iwl_mvm_add_sta_cmd (iwl_mvm_sta_send_to_fw). }
  FillChar(Buffer^, 48, 0);
  Buffer[0] := Ord(Station.Modify);
  PutLong(Buffer, 4, Station.MacId);
  Move(Station.Address[0], Buffer[8], 6);
  Buffer[16] := Station.StationId;
  Mask := StationFlagFatMask or StationFlagMimoMask or StationFlagRtsMimoProtection;
  Flags := 0;
  case Station.ChannelWidth of
    160: Flags := Flags or StationFlagFat160;
    80: Flags := Flags or StationFlagFat80;
    40: Flags := Flags or StationFlagFat40;
  end;
  if Station.Streams >= 2 then
    Flags := Flags or StationFlagMimo2;
  if Station.ChannelWidth > 0 then
  begin
    Mask := Mask or StationFlagAggregationSizeMask or StationFlagDensityMask;
    Flags := Flags or (Station.AggregationSizeExponent shl StationFlagAggregationSizeShift) or
      (Station.MpduDensity shl StationFlagDensityShift);
  end;
  PutLong(Buffer, 20, Flags);
  PutLong(Buffer, 24, Mask);
  PutWord(Buffer, 36, Station.AssociationId);
  if Station.Qos then
  begin
    Buffer[17] := StationModifyUapsd;
    { No U-APSD AC; service period 128. }
    Buffer[46] := 128;
  end;
  Result := 48;
end;

function EncodeRemoveStation(Buffer: PByte; StationId: Byte): Integer;
begin
  FillChar(Buffer^, 4, 0);
  Buffer[0] := StationId;
  Result := 4;
end;

function EncodeAddStationKey(Buffer: PByte; Version: Integer; StationId, KeyOffset: Byte; KeyId: LongWord;
  Cipher: LongWord; Multicast: Boolean; Key: PByte; KeyLength: Integer; const ReceiveSequence: array of Byte): Integer;
var
  Flags: Word;
  Hole, Index: Integer;
begin
  { iwl_mvm_add_sta_key_cmd (v2, v3): common (sta_id, key_offset,
    key_flags, key[32], rx_secur_seq_cnt[16]), rx_mic_key, tx_mic_key,
    transmit_seq_cnt. }
  FillChar(Buffer^, 76, 0);
  Flags := Word((KeyId and 3) shl KeyFlagKeyIdShift);
  case Cipher of
    4, 10: Flags := Flags or KeyFlagCcm;
    8, 9: Flags := Flags or KeyFlagGcmp;
    6, 11, 12, 13: Flags := Flags or KeyFlagCmac;
  else
    Flags := Flags or KeyFlagExtended;
  end;
  if KeyLength = 32 then
    Flags := Flags or KeyFlag32Bytes;
  if Multicast then
    Flags := Flags or KeyFlagMulticast;
  Buffer[0] := StationId;
  Buffer[1] := KeyOffset;
  PutWord(Buffer, 2, Flags);
  if KeyLength > 32 then
    KeyLength := 32;
  Move(Key^, Buffer[4], KeyLength);
  { The PN, low byte first; before version 3 with a hole at 2-3. }
  if Version >= 3 then
    Hole := 0
  else
    Hole := 2;
  for Index := 0 to 5 do
    if Index <= High(ReceiveSequence) then
      if Index < 2 then
        Buffer[36 + Index] := ReceiveSequence[Index]
      else
        Buffer[36 + Index + Hole] := ReceiveSequence[Index];
  Result := 76;
end;

function EncodeTxQueueConfig(Buffer: PByte; StationId, Tid: Byte; SizeCode: LongWord;
  ByteCountAddress, RingAddress: QWord): Integer;
begin
  { iwl_tx_queue_cfg_cmd: sta_id, tid, flags (TX_QUEUE_CFG_ENABLE_QUEUE),
    cb_size, byte_cnt_addr, tfdq_addr. }
  FillChar(Buffer^, 24, 0);
  Buffer[0] := StationId;
  Buffer[1] := Tid;
  PutWord(Buffer, 2, TxQueueEnable);
  PutLong(Buffer, 4, SizeCode);
  PutQuad(Buffer, 8, ByteCountAddress);
  PutQuad(Buffer, 16, RingAddress);
  Result := 24;
end;

function RxChainInfo(RxChains: LongWord): LongWord;
begin
  { iwl_mvm_phy_ctxt_set_rxchain with one static and one dynamic chain,
    which becomes two for diversity: the valid chains, idle and MIMO
    counts 2. }
  Result := ((RxChains and 7) shl PhyRxChainValidShift) or (LongWord(2) shl PhyRxChainCountShift) or
    (LongWord(2) shl PhyRxChainMimoCountShift);
end;

function EncodePhyContextV1(Buffer: PByte; Action: LongWord; Channel: LongWord; Band, Width, Position: Byte;
  TxChains, RxChains: LongWord): Integer;
begin
  { iwl_phy_context_cmd_v1: id_and_color, action, apply_time,
    tx_param_color, ci (8 bytes: ultra-high-band channel info), tail
    (txchain_info, rxchain_info, acquisition_data, dsp_cfg_flags). }
  FillChar(Buffer^, 40, 0);
  PutLong(Buffer, 0, OurPhyId);
  PutLong(Buffer, 4, Action);
  PutLong(Buffer, 16, Channel);
  Buffer[20] := Band;
  Buffer[21] := Width;
  Buffer[22] := Position;
  PutLong(Buffer, 24, TxChains);
  PutLong(Buffer, 28, RxChainInfo(RxChains));
  Result := 40;
end;

function RlcConfigWanted(Version: Integer): Boolean;
begin
  Result := Version = 2;
end;

function EncodeRlcConfig(Buffer: PByte; PhyId: LongWord; RxChains: LongWord): Integer;
begin
  { iwl_rlc_config_cmd (v2, 32 bytes): phy_id, rlc (rx_chain_info,
    reserved), sad (chain A and B modes, MAC id, reserved: zeros, no
    antenna diversity), flags, reserved[3]. Sent 24 bytes long, the
    AX210's firmware 89 stopped with error 0x201002FD (data 0x20, 0x18:
    the size it wants, the size it got) at the first join. }
  FillChar(Buffer^, RlcConfigBytes, 0);
  PutLong(Buffer, 0, PhyId);
  PutLong(Buffer, 4, RxChainInfo(RxChains));
  Result := RlcConfigBytes;
end;

function EncodeTlcConfigV3(Buffer: PByte; Version: Integer; StationId: Byte; Mode, MaximumWidth, Chains: Byte;
  NonHtRates, McsBitmap: Word; TwoStreams: Boolean; MaximumMpdu: Word; ShortGuardWidths: Byte): Integer;
begin
  { iwl_tlc_config_cmd_v3: sta_id, reserved1[3], max_ch_width, mode,
    chains, amsdu, flags, non_ht_rates, ht_rates[2][2], max_mpdu_len,
    sgi_ch_width_supp, reserved2, max_tx_op. }
  FillChar(Buffer^, 32, 0);
  Buffer[0] := StationId;
  Buffer[4] := MaximumWidth;
  Buffer[5] := Mode;
  Buffer[6] := Chains;
  Buffer[7] := Ord(MaximumMpdu <> 0);
  PutWord(Buffer, 8, $0002);
  PutWord(Buffer, 10, NonHtRates);
  if Mode <> TlcModeNonHt then
  begin
    PutWord(Buffer, 12, McsBitmap);
    if MaximumWidth = TlcWidth160 then
      PutWord(Buffer, 14, McsBitmap);
    if TwoStreams then
    begin
      PutWord(Buffer, 16, McsBitmap);
      if MaximumWidth = TlcWidth160 then
        PutWord(Buffer, 18, McsBitmap);
    end;
  end;
  PutWord(Buffer, 20, MaximumMpdu);
  Buffer[22] := ShortGuardWidths;
  { Before version 3 the struct ends before max_tx_op (rs_fw_rate_init). }
  if Version < 3 then
    Result := 24
  else
    Result := 28;
end;

end.
