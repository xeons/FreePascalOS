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
  HTT's messages as bytes (htt.h, htt_tx.c, htt_rx.c): what the host
  sends (VERSION_REQ, RX_RING_CFG, AGGR_CFG and a frame's 40-byte
  ath10k_htt_txbuf_32), and what the target's messages hold (the TLV
  firmware's T2H numbering). Pure: the host tests use it as it is.
}
unit AtherosWireless.HttMessages;

{$mode objfpc}
{$pointermath on}

interface

const
  { H2T messages. }
  HttVersionRequest = 0;
  HttTransmitFrame = 1;
  HttReceiveRingConfiguration = 2;
  HttAggregationConfiguration = 5;
  HttManagementTransmit = 7;
  { T2H messages of TLV firmware (HTT_TLV_T2H_MSG_TYPE_*). }
  HttVersionConfirm = $0;
  HttReceiveIndication = $1;
  HttReceiveFlush = $2;
  HttPeerMap = $3;
  HttPeerUnmap = $4;
  HttReceiveAddBa = $5;
  HttReceiveDelBa = $6;
  HttTransmitCompletion = $7;
  HttPacketLog = $8;
  HttStatisticsConfirm = $9;
  HttReceiveFragment = $A;
  HttSecurityIndication = $B;
  HttTransmitInspect = $D;
  HttManagementTransmitCompletion = $E;
  HttTransmitCreditUpdate = $F;
  HttReceivePacketNumber = $10;
  HttReceiveOffloadDeliver = $11;
  HttReceiveInOrder = $12;
  HttChannelChange = $15;
  HttTest = $17;

  { ATH10K_HW_TXRX_*. }
  TransmitModeRaw = 0;
  TransmitModeNativeWifi = 1;
  TransmitModeEthernet = 2;
  TransmitModeManagement = 3;
  { htt_data_tx_desc flags. }
  TransmitFlags0MacHeaderPresent = $01;
  TransmitFlags0NoEncrypt = $04;
  TransmitFlags0PacketTypeShift = 5;
  TransmitFlags1VdevMask = $003F;
  TransmitFlags1TidShift = 6;
  TransmitFlags1TidMask = $07C0;
  TransmitFlags1Postponed = $0800;
  TidNonQosMulticast = 16;
  TidManagement = 17;
  HttInvalidPeer = $FFFF;
  HttTransmitBufferBytes = 40;
  { Where the HTC header starts in the transmit buffer (after frags[2]),
    and how much from there CE4 sends (HTC header, cmd_hdr, cmd_tx). }
  HttTransmitHeaderOffset = 16;
  HttTransmitHeaderBytes = 24;
  { htt->prefetch_len for TLV firmware. }
  HttPrefetchBytes = 50;

  { HTT_RX_RING_FLAGS_*: everything Linux asks for. }
  HttReceiveRingFlags = $FFFF;
  HttReceiveBufferBytes = 2048;
  HttRingConfigurationBytes = 40;
  HttVersionRequestBytes = 4;
  HttAggregationBytes = 3;
  { htt_cmd_hdr and htt_mgmt_tx_desc: pad[3], msdu_paddr, desc_id, len,
    vdev_id, hdr[HTT_MGMT_FRM_HDR_DOWNLOAD_LEN], the qca99x0 rate. }
  HttManagementHeaderBytes = 32;
  HttManagementTransmitBytes = 56;
  { ATH10K_HTT_MAX_NUM_AMPDU_DEFAULT, ATH10K_HTT_MAX_NUM_AMSDU_DEFAULT. }
  HttMaximumAmpdu = 64;
  HttMaximumAmsdu = 3;

  { Transmit completion states (HTT_DATA_TX_STATUS_*). }
  HttTransmitOk = 0;
  HttTransmitDiscard = 1;
  HttTransmitNoAck = 2;
  HttTransmitPostpone = 3;
  { Management transmit completion (HTT_MGMT_TX_STATUS_*). }
  HttManagementOk = 0;
  HttManagementRetry = 1;
  HttManagementDrop = 2;

  HttInOrderOffload = $20;
  HttInOrderFragment = $40;
  HttInOrderDescriptorBytes = 8;
  HttInOrderHeaderBytes = 8;

type
  TTransmitDescription = record
    Endpoint: Byte;
    Mode: LongWord;
    NoEncrypt: Boolean;
    VdevId: LongWord;
    Tid: LongWord;
    FrameLength: Word;
    MsduId: Word;
    { Bus addresses of the frame and of this transmit buffer. }
    FrameAddress: LongWord;
    BufferAddress: LongWord;
    PrefetchLength: Word;
    { ath10k_mac_tx_frm_has_freq (HTT 3.4 and later): a 16-bit peer id
      and the frequency instead of a 32-bit peer id. }
    HasFrequency: Boolean;
    Frequency: Word;
  end;

function BuildVersionRequest(Buffer: PByte): Integer;
function BuildReceiveRingConfiguration(Buffer: PByte; AllocationIndexAddress, RingAddress: LongWord;
  RingSize, FirmwareIndex: Word): Integer;
function BuildAggregationConfiguration(Buffer: PByte; Ampdu, Amsdu: Byte): Integer;
{ ath10k_htt_mgmt_tx's MGMT_TX message (HttManagementTransmitBytes). }
procedure BuildManagementTransmit(Buffer: PByte; FrameAddress, DescriptorId, Length, VdevId: LongWord;
  Frame: PByte);
{ The 40-byte ath10k_htt_txbuf_32 of a frame (ath10k_htt_tx_32). }
procedure BuildTransmitBuffer(Buffer: PByte; const Description: TTransmitDescription);
{ What ath10k_htt_tx_32's prefetch is for a frame of Length bytes. }
function PrefetchLength(Length: LongWord): Word;
{ A data frame for TX_FRM in native wifi mode, changed in place, as
  mac80211 and ath10k_mac_op_tx make it: the Protected bit when Protect
  (a hardware key: mac80211 puts in no CCMP header with
  IEEE80211_KEY_FLAG_GENERATE_IV unset, ieee80211_tx_set_protected),
  ath10k_mac_tx_h_fill_cb's NO_HWCRYPT for a frame without it
  (NoEncrypt) and ATH10K_SKB_F_QOS, ath10k_tx_h_nwifi (the QoS control
  dropped, a QoS null function as a plain one), ath10k_htt_tx_get_tid
  (the QoS TID, else NON_QOS_MCAST_BCAST). The new length; 0 for a
  frame too short. }
function PrepareNativeWifiData(Frame: PByte; Length: Integer; Protect: Boolean; out NoEncrypt: Boolean;
  out Tid: LongWord): Integer;

{ The number of MPDUs of an RX_IND (the message from its type byte). }
function ReceiveIndicationMpdus(Message: PByte; Length: Integer): Integer;
{ TX_COMPL_IND: the status (htt_data_tx_completion flags bits 0-2) and
  the MSDU ids; False if the message is short. }
function ParseTransmitCompletion(Message: PByte; Length: Integer; out Status: LongWord; out Count: Integer;
  out Ids: PByte): Boolean;
{ An in-order indication: its MSDU count, offload and fragment flags,
  and the descriptors; False if the message is short. }
function ParseInOrderIndication(Message: PByte; Length: Integer; out PeerId: Word; out VdevId: Byte;
  out Count: Integer; out Offload, Fragment: Boolean; out Descriptors: PByte): Boolean;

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

function GetLe16(Data: PByte): Word; inline;
begin
  Result := Word(Data[0]) or (Word(Data[1]) shl 8);
end;

function GetLe32(Data: PByte): LongWord; inline;
begin
  Result := LongWord(Data[0]) or (LongWord(Data[1]) shl 8) or (LongWord(Data[2]) shl 16) or
    (LongWord(Data[3]) shl 24);
end;

function BuildVersionRequest(Buffer: PByte): Integer;
begin
  FillChar(Buffer^, HttVersionRequestBytes, 0);
  Buffer[0] := HttVersionRequest;
  Result := HttVersionRequestBytes;
end;

function BuildReceiveRingConfiguration(Buffer: PByte; AllocationIndexAddress, RingAddress: LongWord;
  RingSize, FirmwareIndex: Word): Integer;
const
  { offsetof(struct htt_rx_desc_v1, x) / 4. }
  Offsets: array[0..9] of Word = (
    59,  { rx_hdr_status (236) }
    75,  { msdu_payload (300) }
    21,  { ppdu_start (84) }
    31,  { ppdu_end (124) }
    3,   { mpdu_start (12) }
    20,  { mpdu_end (80) }
    6,   { msdu_start (24) }
    10,  { msdu_end (40) }
    1,   { attention (4) }
    2);  { frag_info (8) }
var
  Ring: PByte;
  Index: Integer;
begin
  FillChar(Buffer^, HttRingConfigurationBytes, 0);
  Buffer[0] := HttReceiveRingConfiguration;
  { htt_rx_ring_setup_hdr: num_rings, rsvd0. }
  Buffer[1] := 1;
  Ring := Buffer + 4;
  PutLe32(Ring, AllocationIndexAddress);
  PutLe32(Ring + 4, RingAddress);
  PutLe16(Ring + 8, RingSize);
  PutLe16(Ring + 10, HttReceiveBufferBytes);
  PutLe16(Ring + 12, HttReceiveRingFlags);
  PutLe16(Ring + 14, FirmwareIndex);
  for Index := 0 to 9 do
    PutLe16(Ring + 16 + Index * 2, Offsets[Index]);
  Result := HttRingConfigurationBytes;
end;

function BuildAggregationConfiguration(Buffer: PByte; Ampdu, Amsdu: Byte): Integer;
begin
  Buffer[0] := HttAggregationConfiguration;
  Buffer[1] := Ampdu;
  Buffer[2] := Amsdu;
  Result := HttAggregationBytes;
end;

procedure BuildManagementTransmit(Buffer: PByte; FrameAddress, DescriptorId, Length, VdevId: LongWord;
  Frame: PByte);
var
  Copy: LongWord;
begin
  FillChar(Buffer^, HttManagementTransmitBytes, 0);
  Buffer[0] := HttManagementTransmit;
  PutLe32(Buffer + 4, FrameAddress);
  PutLe32(Buffer + 8, DescriptorId);
  PutLe32(Buffer + 12, Length);
  PutLe32(Buffer + 16, VdevId);
  Copy := Length;
  if Copy > HttManagementHeaderBytes then
    Copy := HttManagementHeaderBytes;
  Move(Frame^, Buffer[20], Copy);
end;

function PrepareNativeWifiData(Frame: PByte; Length: Integer; Protect: Boolean; out NoEncrypt: Boolean;
  out Tid: LongWord): Integer;
const
  FrameControlProtected = $40;
  QosDataSubtype = $80;
  TypeMask = $0C;
  TypeData = $08;
  QosNullSubtype = $C0;
var
  HeaderLength: Integer;
begin
  NoEncrypt := True;
  Tid := TidNonQosMulticast;
  Result := 0;
  if Length < 24 then
    Exit;
  if Protect then
    Frame[1] := Frame[1] or FrameControlProtected;
  NoEncrypt := (Frame[1] and FrameControlProtected) = 0;
  if ((Frame[0] and TypeMask) = TypeData) and ((Frame[0] and QosDataSubtype) <> 0) then
  begin
    { ieee80211_get_qos_ctl: after the 24- or 30-byte header. }
    HeaderLength := 24;
    if (Frame[1] and 3) = 3 then
      HeaderLength := 30;
    if Length < HeaderLength + 2 then
      Exit;
    if (Frame[0] and $F0) <> QosNullSubtype then
      Tid := Frame[HeaderLength] and $0F;
    Move(Frame[HeaderLength + 2], Frame[HeaderLength], Length - HeaderLength - 2);
    Dec(Length, 2);
    Frame[0] := Frame[0] and not QosDataSubtype;
  end;
  Result := Length;
end;

function PrefetchLength(Length: LongWord): Word;
begin
  Result := HttPrefetchBytes;
  if Length < Result then
    Result := Length;
  Result := (Result + 3) and not Word(3);
end;

procedure BuildTransmitBuffer(Buffer: PByte; const Description: TTransmitDescription);
var
  Flags0: Byte;
  Flags1: Word;
  FragmentsAddress: LongWord;
  Header, Command: PByte;
begin
  FillChar(Buffer^, HttTransmitBufferBytes, 0);
  Flags0 := 0;
  case Description.Mode of
    TransmitModeRaw, TransmitModeNativeWifi, TransmitModeEthernet:
      begin
        if Description.Mode <> TransmitModeEthernet then
          Flags0 := Flags0 or TransmitFlags0MacHeaderPresent;
        { frags[0] the frame, frags[1] the terminator. }
        PutLe32(Buffer, Description.FrameAddress);
        PutLe32(Buffer + 4, Description.FrameLength);
        FragmentsAddress := Description.BufferAddress;
      end;
  else
    begin
      Flags0 := Flags0 or TransmitFlags0MacHeaderPresent;
      FragmentsAddress := Description.FrameAddress;
    end;
  end;
  Flags0 := Flags0 or Byte((Description.Mode shl TransmitFlags0PacketTypeShift) and $E0);
  if Description.NoEncrypt then
    Flags0 := Flags0 or TransmitFlags0NoEncrypt;
  Flags1 := (Description.VdevId and TransmitFlags1VdevMask) or
    ((Description.Tid shl TransmitFlags1TidShift) and TransmitFlags1TidMask) or TransmitFlags1Postponed;
  { The HTC header: the HTT endpoint has no credits, flags 0. }
  Header := Buffer + HttTransmitHeaderOffset;
  Header[0] := Description.Endpoint;
  PutLe16(Header + 2, 1 + 15 + Description.PrefetchLength);
  Command := Header + 8;
  Command[0] := HttTransmitFrame;
  Command[1] := Flags0;
  PutLe16(Command + 2, Flags1);
  PutLe16(Command + 4, Description.FrameLength);
  PutLe16(Command + 6, Description.MsduId);
  PutLe32(Command + 8, FragmentsAddress);
  if Description.HasFrequency then
  begin
    PutLe16(Command + 12, HttInvalidPeer);
    PutLe16(Command + 14, Description.Frequency);
  end
  else
    PutLe32(Command + 12, HttInvalidPeer);
end;

function ReceiveIndicationMpdus(Message: PByte; Length: Integer): Integer;
var
  Ranges, Index, Offset: Integer;
begin
  Result := 0;
  { resp hdr (1), htt_rx_indication_hdr (7), ppdu (36), prefix (4). }
  if Length < 48 then
    Exit;
  Ranges := GetLe32(Message + 4) shr 24;
  Offset := 48 + ((GetLe16(Message + 44) + 3) and not 3);
  if Offset + Ranges * 4 > Length then
    Exit;
  for Index := 0 to Ranges - 1 do
    Inc(Result, Message[Offset + Index * 4]);
end;

function ParseTransmitCompletion(Message: PByte; Length: Integer; out Status: LongWord; out Count: Integer;
  out Ids: PByte): Boolean;
begin
  Status := 0;
  Count := 0;
  Ids := nil;
  if Length < 4 then
    Exit(False);
  Status := Message[1] and $07;
  Count := Message[2];
  Ids := Message + 4;
  Result := 4 + Count * 2 <= Length;
end;

function ParseInOrderIndication(Message: PByte; Length: Integer; out PeerId: Word; out VdevId: Byte;
  out Count: Integer; out Offload, Fragment: Boolean; out Descriptors: PByte): Boolean;
begin
  PeerId := 0;
  VdevId := 0;
  Count := 0;
  Offload := False;
  Fragment := False;
  Descriptors := nil;
  if Length < HttInOrderHeaderBytes then
    Exit(False);
  Offload := (Message[1] and HttInOrderOffload) <> 0;
  Fragment := (Message[1] and HttInOrderFragment) <> 0;
  PeerId := GetLe16(Message + 2);
  VdevId := Message[4];
  Count := GetLe16(Message + 6);
  Descriptors := Message + HttInOrderHeaderBytes;
  Result := Length - HttInOrderHeaderBytes >= Count * HttInOrderDescriptorBytes;
end;

end.
