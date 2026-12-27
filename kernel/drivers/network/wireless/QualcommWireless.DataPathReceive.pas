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

  Translated from Linux 7.3.7's drivers/net/wireless/ath/ath11k/dp_rx.c
  (ath11k_dp_process_rx, ath11k_dp_rx_process_msdu,
  ath11k_dp_rx_msdu_coalesce, ath11k_dp_rx_h_ppdu, ath11k_dp_rx_h_mpdu,
  ath11k_dp_rx_h_undecap_nwifi, the crypto lengths, ath11k_dp_rx_process_wbm_err's
  reaping), licensed BSD-3-Clause-Clear:

  Copyright (c) 2018-2019 The Linux Foundation. All rights reserved.
  Copyright (c) Qualcomm Technologies, Inc. and/or its subsidiaries.
}

{
  ath11k's receive data path at run time: the REO destination rings'
  MSDUs into 802.11 frames for the wireless layer.

  Each entry's cookie names the refill ring's buffer (bufs_idr); an MSDU
  that spans buffers (MSDU_CONTINUATION) is joined as
  ath11k_dp_rx_msdu_coalesce does. The frame is built in a work buffer
  with head room, as the skb's pushes and pulls are: the native Wi-Fi
  header the chip left replaced by the received one (hdr_status) for the
  first MSDU, or rebuilt with a QoS control for the others, the crypto
  header put back unless the IV was stripped. A unicast frame the chip
  decrypted has its IV stripped and its PN checked (RX_FLAG_IV_STRIPPED,
  RX_FLAG_PN_VALIDATED) and goes without the protected bit; a group
  frame keeps its crypto header for the wireless layer's PN check
  (RX_FLAG_MIC_STRIPPED, RX_FLAG_ICV_STRIPPED).

  The WBM error release ring's buffers are taken back (their frames are
  dropped and counted by reason). Runs on the driver's thread. Pure.
}

unit QualcommWireless.DataPathReceive;

{$mode objfpc}
{$pointermath on}

interface

uses
  QualcommWireless.HardwareTables,
  QualcommWireless.HalDefinitions,
  QualcommWireless.Hal,
  QualcommWireless.DataPath,
  QualcommWireless.DataPathTransmit,
  QualcommWireless.RxDescriptors;

const
  { mac80211's RX_FLAG_* that ath11k sets, as bits of the info's Flags. }
  Ath11kReceiveFailedFcs = $0001;
  Ath11kReceiveMichaelError = $0002;
  Ath11kReceiveDecrypted = $0004;
  Ath11kReceiveIvStripped = $0008;
  Ath11kReceiveMichaelStripped = $0010;
  Ath11kReceiveMicStripped = $0020;
  Ath11kReceiveIcvStripped = $0040;
  Ath11kReceivePnValidated = $0080;
  { The MSDUs taken off a ring in one call (the NAPI budget). }
  Ath11kReceiveBudget = 64;
  { Room for an MSDU joined from buffers, with the head room the headers
    are pushed into. }
  Ath11kReceiveHeadRoom = 128;
  Ath11kReceiveWorkSize = Ath11kReceiveHeadRoom + 4 * DpRxBufferSize;

type
  { What ath11k leaves in ieee80211_rx_status for a frame. }
  TAth11kReceiveInfo = record
    Frequency: LongWord;
    Band: LongWord;
    Flags: LongWord;
    Multicast: Boolean;
    PeerId: LongWord;
    Tid: LongWord;
    SequenceNumber: LongWord;
    { The legacy, HT, VHT or HE rate (ath11k_dp_rx_h_rate's inputs). }
    PacketType: Byte;
    RateMcs: Byte;
    Nss: Byte;
    Bandwidth: Byte;
    ShortGuard: Byte;
  end;

  TAth11kReceiveDeliver = procedure(Context: Pointer; Frame: PByte; Length: LongWord; const Info: TAth11kReceiveInfo);

  TAth11kDpReceivePlatform = record
    Context: Pointer;
    Deliver: TAth11kReceiveDeliver;
    Report: TAth11kDpReport;
  end;

  { One buffer reaped (an skb on msdu_list with its ath11k_skb_rxcb). }
  TAth11kReceiveBuffer = record
    Data: PByte;
    Bus: QWord;
    MacId: LongWord;
    FirstMsdu: Boolean;
    LastMsdu: Boolean;
    Continuation: Boolean;
    PeerId: LongWord;
    SequenceNumber: LongWord;
    Tid: LongWord;
  end;

  TAth11kDpReceiveCounters = record
    Delivered: QWord;
    { soc_stats.hal_reo_error per ring. }
    ReoErrors: array[0..DpReoDstRingMax - 1] of QWord;
    InvalidBufferIds: QWord;
    LengthErrors: QWord;
    NotDone: QWord;
    InvalidLength: QWord;
    InvalidHeader: QWord;
    FcsFailures: QWord;
    WbmErrors: QWord;
    WbmReoErrors: QWord;
    WbmRxdmaErrors: QWord;
  end;

  TAth11kDpReceive = record
    Platform: TAth11kDpReceivePlatform;
    Dp: PAth11kDataPath;
    Transmit: PAth11kDpTransmit;
    Operations: PAth11kRxDescriptorOperations;
    DescriptorSize: LongWord;
    { ar->rx_channel: the frequency and band when the descriptor's channel
      is not one of a band. }
    ChannelFrequency: LongWord;
    ChannelBand: LongWord;
    Buffers: array[0..2 * Ath11kReceiveBudget - 1] of TAth11kReceiveBuffer;
    BufferCount: Integer;
    { The status kept from MSDU to MSDU of one list (rx_status). }
    Status: TAth11kReceiveInfo;
    Work: array[0..Ath11kReceiveWorkSize - 1] of Byte;
    Counters: TAth11kDpReceiveCounters;
  end;
  PAth11kDpReceive = ^TAth11kDpReceive;

procedure Ath11kDpReceiveInitialize(var Receive: TAth11kDpReceive; const Platform: TAth11kDpReceivePlatform;
  Dp: PAth11kDataPath; Transmit: PAth11kDpTransmit; Operations: LongInt; DescriptorSize: LongWord);
{ ath11k_dp_process_rx of REO destination ring RingId: the MSDUs reaped. }
function Ath11kDpProcessReceive(var Receive: TAth11kDpReceive; RingId: Integer; Budget: Integer): Integer;
{ The WBM error release ring's buffers back to their rings (the frames
  dropped): the entries reaped. }
function Ath11kDpProcessWbmErrors(var Receive: TAth11kDpReceive; Budget: Integer): Integer;
{ ath11k_dp_rx_crypto_mic_len, _param_len and _icv_len. }
function Ath11kDpCryptoMicLength(EncryptType: LongWord): Integer;
function Ath11kDpCryptoParameterLength(EncryptType: LongWord): Integer;
function Ath11kDpCryptoIcvLength(EncryptType: LongWord): Integer;
{ ieee80211_hdrlen. }
function Ath11kIeee80211HeaderLength(FrameControl: Word): LongWord;
{ ath11k_dp_rx_h_undecap_nwifi over Data (Length bytes, with head room
  before it): the frame's new start and length. }
procedure Ath11kDpUndecapNativeWifi(var Data: PByte; var Length: LongWord; FirstHeader: PByte; FirstMsdu: Boolean;
  Tid: LongWord; MeshControl: Boolean; EncryptType: LongWord; IvStripped: Boolean);

implementation

uses
  Runtime.Memory;

const
  Ieee80211QosControlAmsduPresent = $80;
  Ieee80211QosControlMeshControlPresent = $100;
  FrameControlOrder = $8000;
  FrameControlProtected = $4000;
  FrameControlQosData = $0080;
  Nl80211Band2Ghz = 0;
  Nl80211Band5Ghz = 1;
  Nl80211Band6Ghz = 3;
  HalWbmRelSrcModuleRxdmaValue = 1;
  HalWbmRelSrcModuleReoValue = 2;

function ReadWord(Data: PByte): Word; inline;
begin
  Result := Data[0] or (Word(Data[1]) shl 8);
end;

procedure WriteWord(Data: PByte; Value: Word); inline;
begin
  Data[0] := Byte(Value);
  Data[1] := Byte(Value shr 8);
end;

procedure Report(var Receive: TAth11kDpReceive; Text: PChar; Value: Int64);
begin
  if Assigned(Receive.Platform.Report) then
    Receive.Platform.Report(Receive.Platform.Context, Text, Value);
end;

procedure Ath11kDpReceiveInitialize(var Receive: TAth11kDpReceive; const Platform: TAth11kDpReceivePlatform;
  Dp: PAth11kDataPath; Transmit: PAth11kDpTransmit; Operations: LongInt; DescriptorSize: LongWord);
begin
  ZeroMemory(@Receive, SizeOf(Receive));
  Receive.Platform := Platform;
  Receive.Dp := Dp;
  Receive.Transmit := Transmit;
  Receive.Operations := Ath11kRxDescriptorOperations(Operations);
  Receive.DescriptorSize := DescriptorSize;
end;

function Ath11kDpCryptoMicLength(EncryptType: LongWord): Integer;
begin
  case EncryptType of
    HalEncryptTypeCcmp128: Result := 8;
    HalEncryptTypeCcmp256: Result := 16;
    HalEncryptTypeGcmp128, HalEncryptTypeAesGcmp256: Result := 16;
  else
    Result := 0;
  end;
end;

function Ath11kDpCryptoParameterLength(EncryptType: LongWord): Integer;
begin
  case EncryptType of
    HalEncryptTypeTkipNoMic, HalEncryptTypeTkipMic: Result := 8;
    HalEncryptTypeCcmp128, HalEncryptTypeCcmp256, HalEncryptTypeGcmp128, HalEncryptTypeAesGcmp256: Result := 8;
  else
    Result := 0;
  end;
end;

function Ath11kDpCryptoIcvLength(EncryptType: LongWord): Integer;
begin
  case EncryptType of
    HalEncryptTypeTkipNoMic, HalEncryptTypeTkipMic: Result := 4;
  else
    Result := 0;
  end;
end;

function Ath11kIeee80211HeaderLength(FrameControl: Word): LongWord;
begin
  Result := 24;
  case FrameControl and $0C of
    $08:
      begin
        if (FrameControl and $0300) = $0300 then
          Result := 30;
        if (FrameControl and FrameControlQosData) <> 0 then
        begin
          Inc(Result, 2);
          if (FrameControl and FrameControlOrder) <> 0 then
            Inc(Result, 4);
        end;
      end;
    $00:
      if (FrameControl and FrameControlOrder) <> 0 then
        Inc(Result, 4);
    $04:
      case FrameControl and $F0 of
        $C0, $D0: Result := 10;
      else
        Result := 16;
      end;
  end;
end;

{ ieee80211_get_DA and ieee80211_get_SA: the offsets in the header. }
function DestinationOffset(FrameControl: Word): Integer;
begin
  if (FrameControl and $0100) <> 0 then
    Result := 16
  else
    Result := 4;
end;

function SourceOffset(FrameControl: Word): Integer;
begin
  if (FrameControl and $0300) = $0300 then
    Result := 24
  else if (FrameControl and $0200) <> 0 then
    Result := 16
  else
    Result := 10;
end;

procedure Ath11kDpUndecapNativeWifi(var Data: PByte; var Length: LongWord; FirstHeader: PByte; FirstMsdu: Boolean;
  Tid: LongWord; MeshControl: Boolean; EncryptType: LongWord; IvStripped: Boolean);
var
  Header: PByte;
  HeaderLength, CryptoLength: LongWord;
  Destination, Source: array[0..5] of Byte;
  DecapHeader: array[0..DpMaxNwifiHdrLen - 1] of Byte;
  FrameControl, QosControl: Word;
begin
  Header := Data;
  FrameControl := ReadWord(Header);
  HeaderLength := Ath11kIeee80211HeaderLength(FrameControl);
  MoveMemory(@Destination[0], @Header[DestinationOffset(FrameControl)], 6);
  MoveMemory(@Source[0], @Header[SourceOffset(FrameControl)], 6);
  { skb_pull of the decapped header. }
  Inc(Data, HeaderLength);
  Dec(Length, HeaderLength);
  QosControl := 0;
  if FirstMsdu then
  begin
    { The received header is valid for the first MSDU; each A-MSDU
      subframe goes alone, so the A-MSDU bit comes off the QoS control. }
    Header := FirstHeader;
    FrameControl := ReadWord(Header);
    HeaderLength := Ath11kIeee80211HeaderLength(FrameControl);
    if ((FrameControl and $0C) = $08) and ((FrameControl and FrameControlQosData) <> 0) then
      Header[HeaderLength - 2 - LongWord(Ord((FrameControl and FrameControlOrder) <> 0)) * 4] :=
        Header[HeaderLength - 2 - LongWord(Ord((FrameControl and FrameControlOrder) <> 0)) * 4] and
        not Ieee80211QosControlAmsduPresent;
  end
  else
  begin
    { A middle or last MSDU: its QoS header rebuilt, the order bit off
      (the HT control was stripped). }
    FrameControl := (FrameControl or FrameControlQosData) and not FrameControlOrder;
    WriteWord(Header, FrameControl);
    QosControl := Tid;
    if MeshControl then
      QosControl := QosControl or Ieee80211QosControlMeshControlPresent;
    MoveMemory(@DecapHeader[0], Header, HeaderLength);
  end;
  if not IvStripped then
  begin
    CryptoLength := Ath11kDpCryptoParameterLength(EncryptType);
    Dec(Data, CryptoLength);
    Inc(Length, CryptoLength);
    MoveMemory(Data, @Header[HeaderLength], CryptoLength);
  end;
  if not FirstMsdu then
  begin
    Dec(Data, 2);
    Inc(Length, 2);
    WriteWord(Data, QosControl);
    Dec(Data, HeaderLength);
    Inc(Length, HeaderLength);
    MoveMemory(Data, @DecapHeader[0], HeaderLength);
    Exit;
  end;
  Dec(Data, HeaderLength);
  Inc(Length, HeaderLength);
  MoveMemory(Data, Header, HeaderLength);
  { The received header has another DA, and with four addresses maybe
    another SA. }
  FrameControl := ReadWord(Data);
  MoveMemory(@Data[DestinationOffset(FrameControl)], @Destination[0], 6);
  MoveMemory(@Data[SourceOffset(FrameControl)], @Source[0], 6);
end;

function Attention(var Receive: TAth11kDpReceive; Descriptor: PByte): PRxAttention; inline;
begin
  Result := PRxAttention(Receive.Operations^.RxDescGetAttention(Descriptor));
end;

{ ath11k_dp_rx_h_attn_mpdu_err. }
function MpduErrors(Attention: PRxAttention): LongWord;
var
  Info: LongWord;
begin
  Info := Attention^.Info1;
  Result := 0;
  if (Info and RxAttentionInfo1FcsErr) <> 0 then
    Result := Result or DpRxMpduErrFcs;
  if (Info and RxAttentionInfo1DecryptErr) <> 0 then
    Result := Result or DpRxMpduErrDecrypt;
  if (Info and RxAttentionInfo1TkipMicErr) <> 0 then
    Result := Result or DpRxMpduErrTkipMic;
  if (Info and RxAttentionInfo1AMsduError) <> 0 then
    Result := Result or DpRxMpduErrAmsduErr;
  if (Info and RxAttentionInfo1OverflowErr) <> 0 then
    Result := Result or DpRxMpduErrOverflow;
  if (Info and RxAttentionInfo1MsduLenErr) <> 0 then
    Result := Result or DpRxMpduErrMsduLen;
  if (Info and RxAttentionInfo1MpduLenErr) <> 0 then
    Result := Result or DpRxMpduErrMpduLen;
end;

{ ieee80211_channel_to_frequency. }
function ChannelToFrequency(Channel, Band: LongWord): LongWord;
begin
  Result := 0;
  if Channel = 0 then
    Exit;
  case Band of
    Nl80211Band2Ghz:
      if Channel = 14 then
        Result := 2484
      else if Channel < 14 then
        Result := 2407 + Channel * 5;
    Nl80211Band5Ghz:
      if (Channel >= 182) and (Channel <= 196) then
        Result := 4000 + Channel * 5
      else
        Result := 5000 + Channel * 5;
    Nl80211Band6Ghz:
      if Channel = 2 then
        Result := 5935
      else if Channel <= 233 then
        Result := 5950 + Channel * 5;
  end;
end;

{ ath11k_dp_rx_h_ppdu: the band and frequency of the descriptor's
  channel, and what ath11k_dp_rx_h_rate reads. }
procedure ReceivePpdu(var Receive: TAth11kDpReceive; Descriptor: PByte; var Status: TAth11kReceiveInfo);
var
  MetaData, Channel, Center: LongWord;
begin
  Status.Frequency := 0;
  MetaData := Receive.Operations^.RxDescGetMsduFreq(Descriptor);
  Channel := Byte(MetaData);
  Center := MetaData shr 16;
  if (Center >= Ath11kMin6gFreq) and (Center <= Ath11kMax6gFreq) then
  begin
    Status.Band := Nl80211Band6Ghz;
    Status.Frequency := Center;
  end
  else if (Channel >= 1) and (Channel <= 14) then
    Status.Band := Nl80211Band2Ghz
  else if (Channel >= 36) and (Channel <= 177) then
    Status.Band := Nl80211Band5Ghz
  else if Receive.ChannelFrequency <> 0 then
  begin
    Status.Band := Receive.ChannelBand;
    case Receive.ChannelBand of
      Nl80211Band2Ghz:
        if Receive.ChannelFrequency = 2484 then
          Channel := 14
        else
          Channel := (Receive.ChannelFrequency - 2407) div 5;
      Nl80211Band6Ghz:
        Channel := (Receive.ChannelFrequency - 5950) div 5;
    else
      Channel := (Receive.ChannelFrequency - 5000) div 5;
    end;
  end;
  if Status.Band <> Nl80211Band6Ghz then
    Status.Frequency := ChannelToFrequency(Channel, Status.Band);
  Status.PacketType := Receive.Operations^.RxDescGetMsduPktType(Descriptor);
  Status.RateMcs := Receive.Operations^.RxDescGetMsduRateMcs(Descriptor);
  Status.Nss := Receive.Operations^.RxDescGetMsduNss(Descriptor);
  Status.Bandwidth := Receive.Operations^.RxDescGetMsduRxBw(Descriptor);
  Status.ShortGuard := Receive.Operations^.RxDescGetMsduSgi(Descriptor);
end;

{ ath11k_dp_rx_h_mpdu and the undecap: the frame in Data rewritten. }
procedure ReceiveMpdu(var Receive: TAth11kDpReceive; Descriptor, LastDescriptor: PByte;
  const Buffer: TAth11kReceiveBuffer; var Data: PByte; var Length: LongWord; var Status: TAth11kReceiveInfo);
var
  FillCryptoHeader, Decrypted: Boolean;
  EncryptType, Errors, PeerId: LongWord;
  Peer: PAth11kPeer;
  Address: PByte;
  Attn: PRxAttention;
  FrameControl: Word;
begin
  Attn := Attention(Receive, LastDescriptor);
  FillCryptoHeader := Receive.Operations^.RxDescGetFirstMsdu(Descriptor) and
    ((Attn^.Info1 and RxAttentionInfo1McastBcast) <> 0);
  Status.Multicast := FillCryptoHeader;
  PeerId := Buffer.PeerId;
  Status.SequenceNumber := Buffer.SequenceNumber;
  if FillCryptoHeader then
  begin
    PeerId := Receive.Operations^.RxDescGetMpduPeerId(Descriptor);
    Status.SequenceNumber := Receive.Operations^.RxDescGetMpduStartSeqNo(Descriptor);
  end;
  Status.PeerId := PeerId;
  Status.Tid := Buffer.Tid;
  { ath11k_dp_rx_h_find_peer: by id, else by the transmitter's address. }
  Peer := Ath11kPeerFindById(Receive.Transmit^, PeerId);
  if (Peer = nil) and Receive.Operations^.RxDescMacAddr2Valid(Descriptor) then
  begin
    Address := Receive.Operations^.RxDescMpduStartAddr2(Descriptor);
    Peer := Ath11kPeerFindByAddress(Receive.Transmit^, [Address[0], Address[1], Address[2], Address[3], Address[4],
      Address[5]]);
  end;
  if Peer <> nil then
  begin
    if FillCryptoHeader then
      EncryptType := Peer^.SecurityTypeGroup
    else
      EncryptType := Peer^.SecurityType;
  end
  else
    EncryptType := Receive.Operations^.RxDescGetEncryptType(Descriptor);
  Errors := MpduErrors(Attn);
  Decrypted := False;
  if (EncryptType <> HalEncryptTypeOpen) and (Errors = 0) then
    Decrypted := FieldGet(RxAttentionInfo2DcryptStatusCode, Attn^.Info2) = RxDescDecryptStatusCodeOk;
  { The per-MPDU flags cleared, the per-PPDU ones kept. }
  Status.Flags := Status.Flags and not (Ath11kReceiveFailedFcs or Ath11kReceiveMichaelError or
    Ath11kReceiveDecrypted or Ath11kReceiveIvStripped or Ath11kReceiveMichaelStripped);
  if (Errors and DpRxMpduErrFcs) <> 0 then
    Status.Flags := Status.Flags or Ath11kReceiveFailedFcs;
  if (Errors and DpRxMpduErrTkipMic) <> 0 then
    Status.Flags := Status.Flags or Ath11kReceiveMichaelError;
  if Decrypted then
  begin
    Status.Flags := Status.Flags or Ath11kReceiveDecrypted or Ath11kReceiveMichaelStripped;
    if FillCryptoHeader then
      Status.Flags := Status.Flags or Ath11kReceiveMicStripped or Ath11kReceiveIcvStripped
    else
      Status.Flags := Status.Flags or Ath11kReceiveIvStripped or Ath11kReceivePnValidated;
  end;
  { ath11k_dp_rx_h_undecap: native Wi-Fi, as the station's vdev has it;
    the others are delivered as the chip left them. }
  if Receive.Operations^.RxDescGetDecapType(Descriptor) = DpRxDecapTypeNativeWifi then
    Ath11kDpUndecapNativeWifi(Data, Length, Receive.Operations^.RxDescGetHdrStatus(Descriptor), Buffer.FirstMsdu,
      Buffer.Tid, Receive.Operations^.RxDescGetMeshCtl(Descriptor) <> 0, EncryptType,
      (Status.Flags and Ath11kReceiveIvStripped) <> 0);
  if not Decrypted or FillCryptoHeader then
    Exit;
  if Receive.Operations^.RxDescGetDecapType(Descriptor) <> DpRxDecapTypeEthernet2Dix then
  begin
    FrameControl := ReadWord(Data) and not FrameControlProtected;
    WriteWord(Data, FrameControl);
  end;
end;

procedure BufferFree(var Receive: TAth11kDpReceive; const Buffer: TAth11kReceiveBuffer);
begin
  Receive.Dp^.Platform.FreeReceiveBuffer(Receive.Dp^.Platform.Context, Buffer.Data, Buffer.Bus);
end;

{ ath11k_dp_rx_process_received_packets over the buffers reaped for
  MacId. }
procedure ProcessReceived(var Receive: TAth11kDpReceive; MacId: LongWord);
var
  Index, Last, Next: Integer;
  Descriptor, LastDescriptor: PByte;
  MsduLength, L3Pad, Size, FirstLength, Remaining, Part: LongWord;
  Data: PByte;
  Length: LongWord;
  Failed: Boolean;
begin
  ZeroMemory(@Receive.Status, SizeOf(Receive.Status));
  Size := Receive.DescriptorSize;
  Index := 0;
  while Index < Receive.BufferCount do
  begin
    if Receive.Buffers[Index].MacId <> MacId then
    begin
      Inc(Index);
      Continue;
    end;
    { ath11k_dp_rx_get_msdu_last_buf. }
    Last := Index;
    while (Last < Receive.BufferCount) and Receive.Buffers[Last].Continuation do
      Inc(Last);
    Next := Last + 1;
    Failed := False;
    if Last >= Receive.BufferCount then
    begin
      Report(Receive, 'No valid Rx buffer to access Atten/MSDU_END/MPDU_END tlvs', Index);
      Last := Receive.BufferCount - 1;
      Next := Receive.BufferCount;
      Failed := True;
    end;
    Descriptor := Receive.Buffers[Index].Data;
    LastDescriptor := Receive.Buffers[Last].Data;
    if not Failed and ((MpduErrors(Attention(Receive, Descriptor)) and DpRxMpduErrMsduLen) <> 0) then
    begin
      Inc(Receive.Counters.LengthErrors);
      Report(Receive, 'msdu len not valid', Index);
      Failed := True;
    end;
    if not Failed and ((Attention(Receive, LastDescriptor)^.Info2 and RxAttentionInfo2MsduDone) = 0) then
    begin
      Inc(Receive.Counters.NotDone);
      Report(Receive, 'msdu_done bit in attention is not set', Index);
      Failed := True;
    end;
    Data := @Receive.Work[Ath11kReceiveHeadRoom];
    Length := 0;
    if not Failed then
    begin
      MsduLength := Receive.Operations^.RxDescGetMsduLen(Descriptor);
      L3Pad := Receive.Operations^.RxDescGetL3PadBytes(LastDescriptor);
      if not Receive.Buffers[Index].Continuation then
      begin
        if MsduLength + Size > DpRxBufferSize then
        begin
          Inc(Receive.Counters.InvalidLength);
          Report(Receive, 'invalid msdu len ', MsduLength);
          Failed := True;
        end
        else
        begin
          MoveMemory(Data, @Descriptor[Size + L3Pad], MsduLength);
          Length := MsduLength;
        end;
      end
      else
      begin
        { ath11k_dp_rx_msdu_coalesce. }
        FirstLength := DpRxBufferSize - (Size + L3Pad);
        if MsduLength <= FirstLength then
        begin
          MoveMemory(Data, @Descriptor[Size + L3Pad], MsduLength);
          Length := MsduLength;
        end
        else if MsduLength > Ath11kReceiveWorkSize - Ath11kReceiveHeadRoom then
        begin
          Inc(Receive.Counters.InvalidLength);
          Report(Receive, 'failed to coalesce msdu rx buffer, length ', MsduLength);
          Failed := True;
        end
        else
        begin
          Receive.Buffers[Index].FirstMsdu := Receive.Operations^.RxDescGetFirstMsdu(LastDescriptor);
          Receive.Buffers[Index].LastMsdu := Receive.Operations^.RxDescGetLastMsdu(LastDescriptor);
          Receive.Operations^.RxDescCopyAttnEndTlv(Descriptor, LastDescriptor);
          MoveMemory(Data, @Descriptor[Size + L3Pad], FirstLength);
          Length := FirstLength;
          Remaining := MsduLength - FirstLength;
          Part := Index + 1;
          while (Integer(Part) <= Last) and (Remaining > 0) do
          begin
            if Receive.Buffers[Part].Continuation then
              FirstLength := DpRxBufferSize - Size
            else
              FirstLength := Remaining;
            if FirstLength > DpRxBufferSize - Size then
            begin
              Failed := True;
              Break;
            end;
            MoveMemory(@Data[Length], @Receive.Buffers[Part].Data[Size], FirstLength);
            Inc(Length, FirstLength);
            Dec(Remaining, FirstLength);
            Inc(Part);
          end;
        end;
      end;
    end;
    { ath11k_dp_rx_check_nwifi_hdr_len_valid. }
    if not Failed and (Receive.Operations^.RxDescGetDecapType(Descriptor) = DpRxDecapTypeNativeWifi) and
      ((Length < 2) or (Ath11kIeee80211HeaderLength(ReadWord(Data)) > DpMaxNwifiHdrLen) or
      (Length < Ath11kIeee80211HeaderLength(ReadWord(Data)))) then
    begin
      Inc(Receive.Counters.InvalidHeader);
      Failed := True;
    end;
    if not Failed then
    begin
      ReceivePpdu(Receive, Descriptor, Receive.Status);
      ReceiveMpdu(Receive, Descriptor, LastDescriptor, Receive.Buffers[Index], Data, Length, Receive.Status);
      { mac80211 drops a frame that failed its FCS. }
      if (Receive.Status.Flags and Ath11kReceiveFailedFcs) <> 0 then
        Inc(Receive.Counters.FcsFailures)
      else
      begin
        Inc(Receive.Counters.Delivered);
        if Assigned(Receive.Platform.Deliver) then
          Receive.Platform.Deliver(Receive.Platform.Context, Data, Length, Receive.Status);
      end;
    end;
    while Index < Next do
    begin
      if Receive.Buffers[Index].MacId = MacId then
        BufferFree(Receive, Receive.Buffers[Index]);
      Receive.Buffers[Index].MacId := $FFFFFFFF;
      Inc(Index);
    end;
  end;
end;

function Ath11kDpProcessReceive(var Receive: TAth11kDpReceive; RingId: Integer; Budget: Integer): Integer;
var
  Dp: PAth11kDataPath;
  Srng: PAth11kSrng;
  Entry: PHalReoDestRing;
  Cookie, BufferId, MacId, PushReason: LongWord;
  Pdev: PAth11kDpPdev;
  Reaped: array[0..Ath11kDpMaximumPdevs - 1] of Integer;
  Done: Boolean;
  Index: Integer;
  Buffer: ^TAth11kReceiveBuffer;
begin
  Dp := Receive.Dp;
  Result := 0;
  for Index := 0 to Ath11kDpMaximumPdevs - 1 do
    Reaped[Index] := 0;
  if Budget > Ath11kReceiveBudget then
    Budget := Ath11kReceiveBudget;
  Receive.BufferCount := 0;
  Srng := @Dp^.Hal^.Srngs[Dp^.ReoDestination[RingId].RingId];
  Done := False;
  repeat
    Ath11kHalAccessBegin(Dp^.Hal^, Srng^);
    while Receive.BufferCount < Length(Receive.Buffers) do
    begin
      Entry := PHalReoDestRing(Ath11kHalDestinationNextEntry(Srng^));
      if Entry = nil then
        Break;
      Cookie := FieldGet(BufferAddrInfo1SwCookie, Entry^.BufAddrInfo.Info1);
      BufferId := FieldGet(DpRxdmaBufCookieBufId, Cookie);
      MacId := FieldGet(DpRxdmaBufCookiePdevId, Cookie);
      if BufferId = 0 then
        Continue;
      Pdev := Ath11kDpPdevOfMac(Dp^, MacId);
      if (Pdev = nil) or (Integer(BufferId) >= Pdev^.Refill.BufferSlots) or
        (Pdev^.Refill.Buffers[BufferId].Data = nil) then
      begin
        Inc(Receive.Counters.InvalidBufferIds);
        Report(Receive, 'frame rx with invalid buf_id ', BufferId);
        Continue;
      end;
      Buffer := @Receive.Buffers[Receive.BufferCount];
      Buffer^.Data := Pdev^.Refill.Buffers[BufferId].Data;
      Buffer^.Bus := Pdev^.Refill.Buffers[BufferId].Bus;
      Pdev^.Refill.Buffers[BufferId].Data := nil;
      Inc(Reaped[MacId]);
      PushReason := FieldGet(HalReoDestRingInfo0PushReason, Entry^.Info0);
      if PushReason <> HalReoDestRingPushReasonRoutingInstruction then
      begin
        Dp^.Platform.FreeReceiveBuffer(Dp^.Platform.Context, Buffer^.Data, Buffer^.Bus);
        Inc(Receive.Counters.ReoErrors[RingId]);
        Continue;
      end;
      Buffer^.MacId := MacId;
      Buffer^.FirstMsdu := (Entry^.RxMsduInfo.Info0 and RxMsduDescInfo0FirstMsduInMpdu) <> 0;
      Buffer^.LastMsdu := (Entry^.RxMsduInfo.Info0 and RxMsduDescInfo0LastMsduInMpdu) <> 0;
      Buffer^.Continuation := (Entry^.RxMsduInfo.Info0 and RxMsduDescInfo0MsduContinuation) <> 0;
      Buffer^.PeerId := FieldGet(RxMpduDescMetaDataPeerId, Entry^.RxMpduInfo.MetaData);
      Buffer^.SequenceNumber := FieldGet(RxMpduDescInfo0SeqNum, Entry^.RxMpduInfo.Info0);
      Buffer^.Tid := FieldGet(HalReoDestRingInfo0RxQueueNum, Entry^.Info0);
      Inc(Receive.BufferCount);
      if Buffer^.Continuation then
        Done := False
      else
      begin
        Inc(Result);
        Done := True;
      end;
      if Result >= Budget then
        Break;
    end;
    { The chip may have moved the head after it was read: another try so
      that a whole MPDU is taken. }
    if not Done and (Receive.BufferCount < Length(Receive.Buffers)) and
      (Ath11kHalDestinationFree(Srng^, True) > 0) then
    begin
      Ath11kHalAccessEnd(Dp^.Hal^, Srng^);
      Continue;
    end;
    Break;
  until False;
  Ath11kHalAccessEnd(Dp^.Hal^, Srng^);
  if Result = 0 then
    Exit;
  for Index := 0 to Dp^.RadioCount - 1 do
  begin
    if Reaped[Index] = 0 then
      Continue;
    ProcessReceived(Receive, LongWord(Index));
    Ath11kDpReplenish(Dp^, LongWord(Index), Dp^.Pdevs[Index].Refill, Reaped[Index],
      Dp^.HalParameters^.ReceiveBufferManager);
  end;
end;

function Ath11kDpProcessWbmErrors(var Receive: TAth11kDpReceive; Budget: Integer): Integer;
var
  Dp: PAth11kDataPath;
  Srng: PAth11kSrng;
  Entry: PHalWbmReleaseRing;
  Cookie, BufferId, MacId, Source: LongWord;
  Pdev: PAth11kDpPdev;
  Reaped: array[0..Ath11kDpMaximumPdevs - 1] of Integer;
  Index: Integer;
begin
  Dp := Receive.Dp;
  Result := 0;
  for Index := 0 to Ath11kDpMaximumPdevs - 1 do
    Reaped[Index] := 0;
  Srng := @Dp^.Hal^.Srngs[Dp^.ReceiveRelease.RingId];
  Ath11kHalAccessBegin(Dp^.Hal^, Srng^);
  while Result < Budget do
  begin
    Entry := PHalWbmReleaseRing(Ath11kHalDestinationNextEntry(Srng^));
    if Entry = nil then
      Break;
    Cookie := FieldGet(BufferAddrInfo1SwCookie, Entry^.BufAddrInfo.Info1);
    BufferId := FieldGet(DpRxdmaBufCookieBufId, Cookie);
    MacId := FieldGet(DpRxdmaBufCookiePdevId, Cookie);
    Pdev := Ath11kDpPdevOfMac(Dp^, MacId);
    if (Pdev = nil) or (BufferId = 0) or (Integer(BufferId) >= Pdev^.Refill.BufferSlots) or
      (Pdev^.Refill.Buffers[BufferId].Data = nil) then
    begin
      Inc(Receive.Counters.InvalidBufferIds);
      Report(Receive, 'frame rx with invalid buf_id ', BufferId);
      Continue;
    end;
    Dp^.Platform.FreeReceiveBuffer(Dp^.Platform.Context, Pdev^.Refill.Buffers[BufferId].Data,
      Pdev^.Refill.Buffers[BufferId].Bus);
    Pdev^.Refill.Buffers[BufferId].Data := nil;
    Inc(Reaped[MacId]);
    Inc(Result);
    Inc(Receive.Counters.WbmErrors);
    Source := FieldGet(HalWbmReleaseInfo0RelSrcModule, Entry^.Info0);
    if Source = HalWbmRelSrcModuleReoValue then
      Inc(Receive.Counters.WbmReoErrors)
    else if Source = HalWbmRelSrcModuleRxdmaValue then
      Inc(Receive.Counters.WbmRxdmaErrors);
  end;
  Ath11kHalAccessEnd(Dp^.Hal^, Srng^);
  for Index := 0 to Dp^.RadioCount - 1 do
    if Reaped[Index] > 0 then
      Ath11kDpReplenish(Dp^, LongWord(Index), Dp^.Pdevs[Index].Refill, Reaped[Index],
        Dp^.HalParameters^.ReceiveBufferManager);
end;

end.
