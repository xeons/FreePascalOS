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
  The receive descriptors of the HTT receive ring (rx_desc.h, struct
  htt_rx_desc_v1 of the QCA988x family the QCA6174 and QCA9377 use) and
  what htt_rx.c makes of an MPDU's MSDUs, pure: ath10k_htt_rx_h_mpdu's
  flags, ath10k_htt_rx_validate_amsdu, and the undecapping back to an
  802.11 frame (ath10k_htt_rx_h_undecap_raw, _nwifi, _eth, _snap).

  A buffer is 2048 bytes: the 300-byte descriptor (attention at 4,
  frag info at 8, MPDU start at 12, MSDU start at 24, MSDU end at 40,
  MPDU end at 80, PPDU start at 84, PPDU end at 124, the first 64 bytes
  of the 802.11 header and crypto parameters at 236), then the MSDU.
  The offsets were computed from Linux's structures with the compiler.
}
unit AtherosWireless.ReceiveDescriptors;

{$mode objfpc}
{$pointermath on}

interface

const
  ReceiveBufferBytes = 2048;
  ReceiveDescriptorBytes = 300;
  ReceiveHeaderStatusBytes = 64;
  { Offsets in the descriptor. }
  AttentionOffset = 4;
  FragmentInfoOffset = 8;
  MpduStartOffset = 12;
  MsduStartOffset = 24;
  MsduEndOffset = 40;
  MpduEndOffset = 80;
  PpduStartOffset = 84;
  PpduEndOffset = 124;
  HeaderStatusOffset = 236;
  PayloadOffset = 300;
  { Inside the parts: rx_frag_info_common.ring2_more_count (the chained
    buffers htt_rx.c counts), rx_msdu_end_common.info0,
    rx_msdu_start_common.info1, rx_ppdu_start.rssi_comb. }
  FragmentRing2MoreCountOffset = 2;
  MsduEndInfo0Offset = 16;
  MsduStartInfo1Offset = 8;
  PpduStartCombinedRssiOffset = 16;
  MsduStartLengthMask = $3FFF;
  MsduStartDecapFormatMask = $300;
  MsduStartDecapFormatShift = 8;
  MpduStartEncryptTypeShift = 28;

  AttentionFirstMpdu = $00000001;
  AttentionLastMpdu = $00000002;
  AttentionMulticastBroadcast = $00000004;
  AttentionPeerIndexInvalid = $00000008;
  AttentionManagementType = $00000100;
  AttentionControlType = $00000200;
  AttentionMpduLengthError = $08000000;
  AttentionMsduLengthError = $00020000;
  AttentionTkipMicError = $10000000;
  AttentionDecryptError = $20000000;
  AttentionFcsError = $40000000;
  AttentionMsduDone = $80000000;

  MsduEndFirstMsdu = $00004000;
  MsduEndLastMsdu = $00008000;

  DecapRaw = 0;
  DecapNativeWifi = 1;
  DecapEthernet = 2;
  DecapSnapLlc = 3;

  EncryptWep40 = 0;
  EncryptWep104 = 1;
  EncryptTkipWithoutMic = 2;
  EncryptWep128 = 3;
  EncryptTkip = 4;
  EncryptWapi = 5;
  EncryptCcmp = 6;
  EncryptNone = 7;
  EncryptCcmp256 = 8;
  EncryptGcmp = 9;
  EncryptGcmp256 = 10;

  { ath10k_hw_params.decap_align_bytes of the QCA6174 family. }
  DecapAlignBytes = 4;
  { ATH10K_DEFAULT_NOISE_FLOOR. }
  DefaultNoiseFloor = -95;
  { The largest frame BuildReceivedFrame makes. }
  MaximumReceivedFrame = ReceiveBufferBytes + 128;

type
  { What ath10k_htt_rx_h_mpdu works out for an MPDU's MSDUs. }
  TAtherosMpdu = record
    EncryptType: LongWord;
    Decrypted: Boolean;
    Management: Boolean;
    FcsError: Boolean;
    TkipMicError: Boolean;
    { fill_crypt_header: the receive indication path keeps the crypto
      header (MIC and ICV stripped); the in-order path strips the IV. }
    KeepCryptoHeader: Boolean;
    { No 4-address padding of native Wi-Fi headers (firmware feature). }
    NoNativeWifiPadding: Boolean;
    { The first MSDU's header, the A-MSDU bit of its QoS control cleared. }
    FirstHeader: array[0..ReceiveHeaderStatusBytes - 1] of Byte;
  end;

function ReadLe32(Data: PByte): LongWord; inline;
function ReadLe16(Data: PByte): Word; inline;
function DescriptorAttention(Descriptor: PByte): LongWord;
function DescriptorMsduEnd(Descriptor: PByte): LongWord;
function DescriptorMsduLength(Descriptor: PByte): LongWord;
function DescriptorDecapFormat(Descriptor: PByte): LongWord;
function DescriptorEncryptType(Descriptor: PByte): LongWord;
{ rx_frag_info's ring2_more_count: chained buffers after this one. }
function DescriptorChainedBuffers(Descriptor: PByte): LongWord;
{ ath10k_htt_rx_h_signal: -95 + rssi_comb. }
function DescriptorSignal(Descriptor: PByte): LongInt;
{ ieee80211_hdrlen. }
function Ieee80211HeaderLength(Header: PByte): LongWord;
{ ath10k_htt_rx_crypto_param_len, _mic_len, _icv_len. }
function CryptoParameterLength(EncryptType: LongWord): LongWord;
function CryptoMicLength(EncryptType: LongWord): LongWord;
function CryptoIcvLength(EncryptType: LongWord): LongWord;
{ ath10k_htt_rx_h_mpdu's view of the MPDU from its first and last MSDU's
  descriptors. }
procedure DescribeMpdu(First, Last: PByte; KeepCryptoHeader, NoNativeWifiPadding: Boolean; out Mpdu: TAtherosMpdu);
{ ath10k_htt_rx_validate_amsdu on the first MSDU's descriptor. }
function ValidAmsdu(First: PByte): Boolean;
{ The 802.11 frame of one MSDU (its descriptor, the MSDU's Length bytes
  at Payload) in Output (MaximumReceivedFrame bytes); False when it is
  dropped (as the WARN_ONs of the undecap routines return). }
function BuildReceivedFrame(const Mpdu: TAtherosMpdu; Descriptor, Payload: PByte; Length: LongWord;
  Output: PByte; out OutputLength: LongWord): Boolean;
{ ath10k_htt_rx_h_mpdu's status flags for the 802.11 layer
  (TWirelessReceiveInfo.Flags) of the MSDU Index of the MPDU: decrypted
  (RX_FLAG_DECRYPTED) with the IV kept (MIC and ICV stripped, the layer
  checks the PN) or stripped (the in-order firmware checked it); a
  frame of a cipher the hardware could not decrypt, or a TKIP MIC error,
  as a decrypt failure. }
function ReceiveFlagsOf(const Mpdu: TAtherosMpdu; Index: Integer): LongWord;

implementation

uses
  Wireless.Adapters,
  AtherosWireless.Bytes;

function ReceiveFlagsOf(const Mpdu: TAtherosMpdu; Index: Integer): LongWord;
begin
  Result := 0;
  if Mpdu.Decrypted then
  begin
    Result := ReceiveDecrypted;
    if Mpdu.KeepCryptoHeader then
      { MIC and ICV stripped, the IV kept: the layer checks its PN. }
      Result := Result or ReceiveSecurityHeaderPresent
    else
      { The in-order firmware reorders and checks the PN itself. }
      Result := Result or ReceiveReplayChecked;
    if Index > 0 then
      Result := Result or ReceiveAllowSamePacketNumber;
  end
  else if Mpdu.EncryptType <> EncryptNone then
    Result := ReceiveDecryptFailed;
  if Mpdu.TkipMicError then
    Result := Result or ReceiveDecryptFailed;
end;

const
  FrameControlToDs = $0100;
  FrameControlFromDs = $0200;
  FrameControlMoreFragments = $0400;
  FrameControlProtected = $4000;
  FrameControlOrder = $8000;
  QosAmsduPresent = $80;
  FcsBytes = 4;
  MichaelMicBytes = 8;
  EthernetHeaderBytes = 14;
  AmsduSubframeHeaderBytes = 14;
  Rfc1042HeaderBytes = 8;
  Rfc1042Header: array[0..5] of Byte = ($AA, $AA, $03, $00, $00, $00);

function ReadLe32(Data: PByte): LongWord; inline;
begin
  Result := LongWord(Data[0]) or (LongWord(Data[1]) shl 8) or (LongWord(Data[2]) shl 16) or
    (LongWord(Data[3]) shl 24);
end;

function ReadLe16(Data: PByte): Word; inline;
begin
  Result := Word(Data[0]) or (Word(Data[1]) shl 8);
end;

function DescriptorAttention(Descriptor: PByte): LongWord;
begin
  Result := ReadLe32(Descriptor + AttentionOffset);
end;

function DescriptorMsduEnd(Descriptor: PByte): LongWord;
begin
  { rx_msdu_end_common.info0 after 16 bytes of checksums, key id and
    WAPI PN. }
  Result := ReadLe32(Descriptor + MsduEndOffset + MsduEndInfo0Offset);
end;

function DescriptorMsduLength(Descriptor: PByte): LongWord;
begin
  Result := ReadLe32(Descriptor + MsduStartOffset) and MsduStartLengthMask;
end;

function DescriptorDecapFormat(Descriptor: PByte): LongWord;
begin
  Result := (ReadLe32(Descriptor + MsduStartOffset + MsduStartInfo1Offset) and MsduStartDecapFormatMask) shr
    MsduStartDecapFormatShift;
end;

function DescriptorEncryptType(Descriptor: PByte): LongWord;
begin
  Result := ReadLe32(Descriptor + MpduStartOffset) shr MpduStartEncryptTypeShift;
end;

function DescriptorChainedBuffers(Descriptor: PByte): LongWord;
begin
  { htt_rx.c: rx_desc_frag_info_common->ring2_more_count (the port read
    ring0_more_count). }
  Result := Descriptor[FragmentInfoOffset + FragmentRing2MoreCountOffset];
end;

function DescriptorSignal(Descriptor: PByte): LongInt;
begin
  Result := DefaultNoiseFloor + LongInt(Descriptor[PpduStartOffset + PpduStartCombinedRssiOffset]);
end;

function FrameControl(Header: PByte): Word; inline;
begin
  Result := ReadLe16(Header);
end;

function Ieee80211HeaderLength(Header: PByte): LongWord;
var
  Control: Word;
begin
  Control := FrameControl(Header);
  case (Control shr 2) and 3 of
    0:
      begin
        Result := 24;
        if (Control and FrameControlOrder) <> 0 then
          Inc(Result, 4);
      end;
    1:
      { ieee80211_hdrlen's control frames: CTS and ACK 10, others 16. }
      if ((Control and $00F0) = $00C0) or ((Control and $00F0) = $00D0) then
        Result := 10
      else
        Result := 16;
    2:
      begin
        Result := 24;
        if (Control and (FrameControlToDs or FrameControlFromDs)) = (FrameControlToDs or FrameControlFromDs) then
          Inc(Result, 6);
        if (Control and $0080) <> 0 then
        begin
          Inc(Result, 2);
          if (Control and FrameControlOrder) <> 0 then
            Inc(Result, 4);
        end;
      end;
  else
    Result := 24;
  end;
end;

function IsQosData(Header: PByte): Boolean;
begin
  Result := (FrameControl(Header) and $00FC) = $0088;
end;

function RoundUp(Value, Alignment: LongWord): LongWord; inline;
begin
  Result := (Value + Alignment - 1) div Alignment * Alignment;
end;

function CryptoParameterLength(EncryptType: LongWord): LongWord;
begin
  case EncryptType of
    EncryptWep40, EncryptWep104: Result := 4;
    EncryptTkipWithoutMic, EncryptTkip: Result := 8;
    EncryptCcmp, EncryptCcmp256, EncryptGcmp, EncryptGcmp256: Result := 8;
  else
    Result := 0;
  end;
end;

function CryptoMicLength(EncryptType: LongWord): LongWord;
begin
  case EncryptType of
    EncryptCcmp: Result := 8;
    EncryptCcmp256, EncryptGcmp, EncryptGcmp256: Result := 16;
  else
    Result := 0;
  end;
end;

function CryptoIcvLength(EncryptType: LongWord): LongWord;
begin
  case EncryptType of
    EncryptWep40, EncryptWep104, EncryptTkipWithoutMic, EncryptTkip: Result := 4;
  else
    Result := 0;
  end;
end;

{ The QoS control field of a QoS data header. }
function QosControl(Header: PByte): PByte;
begin
  Result := Header + Ieee80211HeaderLength(Header) - 2;
  if (FrameControl(Header) and FrameControlOrder) <> 0 then
    Dec(Result, 4);
end;

procedure DescribeMpdu(First, Last: PByte; KeepCryptoHeader, NoNativeWifiPadding: Boolean; out Mpdu: TAtherosMpdu);
var
  Attention: LongWord;
  PeerInvalid, CryptoError: Boolean;
begin
  FillChar(Mpdu, SizeOf(Mpdu), 0);
  Mpdu.KeepCryptoHeader := KeepCryptoHeader;
  Mpdu.NoNativeWifiPadding := NoNativeWifiPadding;
  Mpdu.Management := (DescriptorAttention(First) and AttentionManagementType) <> 0;
  Mpdu.EncryptType := DescriptorEncryptType(First);
  Move((First + HeaderStatusOffset)^, Mpdu.FirstHeader[0], ReceiveHeaderStatusBytes);
  if IsQosData(@Mpdu.FirstHeader[0]) then
    QosControl(@Mpdu.FirstHeader[0])^ := QosControl(@Mpdu.FirstHeader[0])^ and not QosAmsduPresent;
  { Some attention flags are valid only in the last MSDU. }
  Attention := DescriptorAttention(Last);
  Mpdu.FcsError := (Attention and AttentionFcsError) <> 0;
  CryptoError := (Attention and AttentionDecryptError) <> 0;
  Mpdu.TkipMicError := (Attention and AttentionTkipMicError) <> 0;
  PeerInvalid := (Attention and AttentionPeerIndexInvalid) <> 0;
  Mpdu.Decrypted := (Mpdu.EncryptType <> EncryptNone) and not Mpdu.FcsError and not CryptoError and not PeerInvalid;
end;

function ValidAmsdu(First: PByte): Boolean;
var
  MsduEnd: LongWord;
  Header, Subframe: PByte;
  Index: Integer;
begin
  MsduEnd := DescriptorMsduEnd(First);
  if ((MsduEnd and MsduEndFirstMsdu) <> 0) and ((MsduEnd and MsduEndLastMsdu) <> 0) then
    Exit(True);
  if (MsduEnd and MsduEndFirstMsdu) = 0 then
    Exit(False);
  Header := First + HeaderStatusOffset;
  Subframe := Header + RoundUp(Ieee80211HeaderLength(Header), DecapAlignBytes) +
    CryptoParameterLength(DescriptorEncryptType(First));
  { A destination address that is the RFC 1042 header: a single MSDU
    whose A-MSDU bit was flipped. }
  for Index := 0 to 5 do
    if Subframe[Index] <> Rfc1042Header[Index] then
      Exit(True);
  Result := False;
end;

{ ieee80211_get_DA and ieee80211_get_SA. }
function DestinationOffset(Header: PByte): Integer;
begin
  if (FrameControl(Header) and FrameControlToDs) <> 0 then
    Result := 16
  else
    Result := 4;
end;

function SourceOffset(Header: PByte): Integer;
var
  Control: Word;
begin
  Control := FrameControl(Header);
  if (Control and FrameControlFromDs) <> 0 then
  begin
    if (Control and FrameControlToDs) <> 0 then
      Result := 24
    else
      Result := 16;
  end
  else
    Result := 10;
end;

{ The original header (and, unless the IV was stripped, the crypto
  parameters after it) before Body, the DA and SA put back. }
function PushOriginalHeader(const Mpdu: TAtherosMpdu; Output: PByte; Prefix: PByte; PrefixLength: LongWord;
  Body: PByte; BodyLength: LongWord; Destination, Source: PByte; out OutputLength: LongWord): Boolean;
var
  HeaderLength, CryptoLength, Position: LongWord;
  Header: PByte;
begin
  Header := @Mpdu.FirstHeader[0];
  HeaderLength := Ieee80211HeaderLength(Header);
  CryptoLength := 0;
  if not (Mpdu.Decrypted and not Mpdu.KeepCryptoHeader) then
    CryptoLength := CryptoParameterLength(Mpdu.EncryptType);
  OutputLength := 0;
  if (RoundUp(HeaderLength, DecapAlignBytes) + CryptoLength > ReceiveHeaderStatusBytes) or
    (HeaderLength + CryptoLength + PrefixLength + BodyLength > MaximumReceivedFrame) then
    Exit(False);
  Move(Header^, Output^, HeaderLength);
  Position := HeaderLength;
  if CryptoLength > 0 then
  begin
    Move((Header + RoundUp(HeaderLength, DecapAlignBytes))^, (Output + Position)^, CryptoLength);
    Inc(Position, CryptoLength);
  end;
  if PrefixLength > 0 then
  begin
    Move(Prefix^, (Output + Position)^, PrefixLength);
    Inc(Position, PrefixLength);
  end;
  Move(Body^, (Output + Position)^, BodyLength);
  OutputLength := Position + BodyLength;
  if Destination <> nil then
    Move(Destination^, (Output + DestinationOffset(Output))^, 6);
  if Source <> nil then
    Move(Source^, (Output + SourceOffset(Output))^, 6);
  Result := True;
end;

function UndecapRaw(const Mpdu: TAtherosMpdu; Descriptor, Payload: PByte; Length: LongWord; Output: PByte;
  out OutputLength: LongWord): Boolean;
var
  MsduEnd, HeaderLength, CryptoLength, Trim: LongWord;
begin
  OutputLength := 0;
  MsduEnd := DescriptorMsduEnd(Descriptor);
  if ((MsduEnd and MsduEndFirstMsdu) = 0) or ((MsduEnd and MsduEndLastMsdu) = 0) then
    Exit(False);
  if (Length < FcsBytes) or (Length > MaximumReceivedFrame) then
    Exit(False);
  Dec(Length, FcsBytes);
  Move(Payload^, Output^, Length);
  OutputLength := Length;
  if not Mpdu.Decrypted then
    Exit(True);
  { The tail: with the IV stripped the MIC and ICV go too; else only what
    RX_FLAG_MIC_STRIPPED and RX_FLAG_ICV_STRIPPED say, both set with
    fill_crypt_header: the MIC and ICV go either way. }
  Trim := CryptoMicLength(Mpdu.EncryptType) + CryptoIcvLength(Mpdu.EncryptType);
  { RX_FLAG_MMIC_STRIPPED (not for management frames). }
  if not Mpdu.Management and ((FrameControl(Output) and FrameControlMoreFragments) = 0) and
    (Mpdu.EncryptType = EncryptTkip) then
    Inc(Trim, MichaelMicBytes);
  if Trim > OutputLength then
    Exit(False);
  Dec(OutputLength, Trim);
  if not Mpdu.KeepCryptoHeader then
  begin
    { The head: the crypto parameters after the header go. }
    HeaderLength := Ieee80211HeaderLength(Output);
    CryptoLength := CryptoParameterLength(Mpdu.EncryptType);
    if HeaderLength + CryptoLength > OutputLength then
      Exit(False);
    Move((Output + HeaderLength + CryptoLength)^, (Output + HeaderLength)^, OutputLength - HeaderLength - CryptoLength);
    Dec(OutputLength, CryptoLength);
  end;
  Result := True;
end;

function UndecapNativeWifi(const Mpdu: TAtherosMpdu; Payload: PByte; Length: LongWord; Output: PByte;
  out OutputLength: LongWord): Boolean;
var
  HeaderLength: LongWord;
  Destination, Source: array[0..5] of Byte;
begin
  OutputLength := 0;
  if Length < 24 then
    Exit(False);
  HeaderLength := Ieee80211HeaderLength(Payload);
  if not Mpdu.NoNativeWifiPadding then
    HeaderLength := RoundUp(HeaderLength, 4);
  if HeaderLength > Length then
    Exit(False);
  Move((Payload + DestinationOffset(Payload))^, Destination[0], 6);
  Move((Payload + SourceOffset(Payload))^, Source[0], 6);
  Result := PushOriginalHeader(Mpdu, Output, nil, 0, Payload + HeaderLength, Length - HeaderLength,
    @Destination[0], @Source[0], OutputLength);
end;

function UndecapEthernet(const Mpdu: TAtherosMpdu; Descriptor, Payload: PByte; Length: LongWord; Output: PByte;
  out OutputLength: LongWord): Boolean;
var
  MsduEnd, Offset: LongWord;
  Header: PByte;
  First, Last: Boolean;
begin
  OutputLength := 0;
  if Length < EthernetHeaderBytes then
    Exit(False);
  { ath10k_htt_rx_h_find_rfc1042. }
  MsduEnd := DescriptorMsduEnd(Descriptor);
  First := (MsduEnd and MsduEndFirstMsdu) <> 0;
  Last := (MsduEnd and MsduEndLastMsdu) <> 0;
  Header := Descriptor + HeaderStatusOffset;
  Offset := 0;
  if First then
    Offset := RoundUp(Ieee80211HeaderLength(Header), DecapAlignBytes) +
      RoundUp(CryptoParameterLength(Mpdu.EncryptType), DecapAlignBytes);
  if not (First and Last) then
    Inc(Offset, AmsduSubframeHeaderBytes);
  if Offset + Rfc1042HeaderBytes > ReceiveHeaderStatusBytes then
    Exit(False);
  Result := PushOriginalHeader(Mpdu, Output, Header + Offset, Rfc1042HeaderBytes, Payload + EthernetHeaderBytes,
    Length - EthernetHeaderBytes, Payload, Payload + 6, OutputLength);
end;

function UndecapSnap(const Mpdu: TAtherosMpdu; Payload: PByte; Length: LongWord; Output: PByte;
  out OutputLength: LongWord): Boolean;
begin
  OutputLength := 0;
  if Length < AmsduSubframeHeaderBytes then
    Exit(False);
  Result := PushOriginalHeader(Mpdu, Output, nil, 0, Payload + AmsduSubframeHeaderBytes,
    Length - AmsduSubframeHeaderBytes, nil, nil, OutputLength);
end;

function BuildReceivedFrame(const Mpdu: TAtherosMpdu; Descriptor, Payload: PByte; Length: LongWord;
  Output: PByte; out OutputLength: LongWord): Boolean;
var
  Control: Word;
begin
  OutputLength := 0;
  case DescriptorDecapFormat(Descriptor) of
    DecapRaw: Result := UndecapRaw(Mpdu, Descriptor, Payload, Length, Output, OutputLength);
    DecapNativeWifi: Result := UndecapNativeWifi(Mpdu, Payload, Length, Output, OutputLength);
    DecapEthernet: Result := UndecapEthernet(Mpdu, Descriptor, Payload, Length, Output, OutputLength);
  else
    Result := UndecapSnap(Mpdu, Payload, Length, Output, OutputLength);
  end;
  if not Result or (OutputLength < 10) then
    Exit(False);
  { Decrypted and the IV stripped: the Protected bit goes (data only). }
  if Mpdu.Decrypted and not Mpdu.Management and not Mpdu.KeepCryptoHeader then
  begin
    Control := FrameControl(Output) and not FrameControlProtected;
    Output[0] := Control and $FF;
    Output[1] := Control shr 8;
  end;
end;

end.
