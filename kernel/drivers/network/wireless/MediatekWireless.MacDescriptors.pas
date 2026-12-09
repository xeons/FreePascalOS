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
  The connac2 data path's descriptors (mt76_connac2_mac.h,
  mt76_connac_mac.c mt76_connac2_mac_write_txwi and
  mt76_connac_write_hw_txp, mt7921/mac.c mt7921_mac_fill_rx and
  mt7921_mac_tx_free):

    - transmit: the 32-byte TXD (cut-through packet format, the LMAC
      queue, the WTBL index and own MAC, 802.11 header format with its
      length in words and the TID, frame type and subtype, multicast,
      a fixed basic rate for management and group frames, protect,
      no-ack) and the TXP after it (the token as MSDU id, the frame's
      address and length, "last");
    - receive: the RXD (its groups 4, 1, 2, 3 and 5 skipped as present,
      the header padding), the channel, the decryption state, the IV
      (to put the CCMP/GCMP header back so the 802.11 layer can check
      packet numbers), the signal from the P-RXV's RCPIs;
    - the transmit-free report: the tokens the firmware is done with.

  Pure: the host test builds and parses them.
}
unit MediatekWireless.MacDescriptors;

{$mode objfpc}
{$pointermath on}

interface

const
  TxdBytes = 32;
  TxpBytes = 32;
  { LMAC queues: the access categories (mt76_connac_lmac_mapping) and
    the one for management frames (MT_LMAC_ALTX0). }
  LmacQueueAltx0 = $10;
  LmacQueueBeacon0 = $12;
  { MT_PHY_TYPE_CCK / OFDM in a rate value. }
  RateModeCck = 0;
  RateModeOfdm = 1;

type
  TTransmitDescription = record
    WlanIndex: Word;
    OwnMacIndex: Byte;
    WmmIndex: Byte;
    { Protect with the installed key. }
    Protect: Boolean;
    { The band's lowest basic rate: index into mt76_rates (0-11; 4 and
      up are OFDM), used for management and group frames. }
    BasicRateIndex: Integer;
    FiveGigahertz: Boolean;
    AntennaMask: Byte;
    { A beacon for the firmware's beacon offload (MT_LMAC_BCN0, the
      firmware packet format). }
    Beacon: Boolean;
  end;

  TReceivedFrame = record
    { Where the 802.11 frame starts and how long it is. }
    Offset: Integer;
    Length: Integer;
    Channel: Byte;
    Frequency: LongWord;
    SignalDbm: LongInt;
    HasSignal: Boolean;
    Decrypted: Boolean;
    DecryptFailed: Boolean;
    { The packet number (IV bytes in frame order: PN0..PN5) and key id,
      when group 1 carried them. }
    HasIv: Boolean;
    PacketNumber: array[0..5] of Byte;
    KeyId: Byte;
    SecurityMode: Byte;
    WlanIndex: Word;
  end;

{ The 802.11 header's length (24, +2 QoS, +6 four addresses, +4 HT
  control in a protected/ordered QoS data frame). }
function Ieee80211HeaderLength(Frame: PByte; Length: Integer): Integer;
{ mt76_connac2_mac_write_txwi (802.11 frames) and
  mt76_connac_write_hw_txp: Buffer gets the TXD and TXP; the frame (at
  FrameAddress) is Length bytes. }
procedure WriteTransmitDescriptor(Buffer: PByte; Frame: PByte; Length: Integer; const Description: TTransmitDescription;
  Token: Word; FrameAddress: QWord);
{ mt7921_mac_fill_rx for a frame without header translation; False if
  it is to be dropped (bad FCS, wrong band, too short). }
function ParseReceivedFrame(Data: PByte; Length: Integer; out Frame: TReceivedFrame): Boolean;
{ mt7921_mac_tx_free: calls Release for each token in the report. }
type
  TTokenRelease = procedure(Context: Pointer; Token: Word);
procedure ParseTransmitFree(Data: PByte; Length: Integer; Release: TTokenRelease; Context: Pointer);
{ The connac2 rate value (MT_TX_RATE_*) of mt76_rates[Index]. }
function LegacyRateValue(Index: Integer): Word;

implementation

uses
  IntelWireless.Bytes,
  MediatekWireless.Messages;

const
  { mt76_rates: CCK 1, 2, 5.5, 11 (indexes 0-3), OFDM 6, 9, 12, 18, 24,
    36, 48, 54 (hardware indexes 11, 15, 10, 14, 9, 13, 8, 12). }
  RateHardware: array[0..11] of Word = ($000, $001, $002, $003, $10B, $10F, $10A, $10E, $109, $10D, $108, $10C);
  SpatialExtensionIndex: array[0..15] of Byte = (0, 0, 1, 0, 3, 2, 4, 0, 9, 8, 6, 10, 16, 12, 18, 0);

function Ieee80211HeaderLength(Frame: PByte; Length: Integer): Integer;
var
  FrameType: Byte;
begin
  Result := 24;
  if Length < 2 then
    Exit(0);
  FrameType := (Frame[0] shr 2) and 3;
  if FrameType = 1 then
  begin
    { Control frames: ACK/CTS 10, the rest 16. }
    case Frame[0] shr 4 of
      12, 13: Exit(10);
    else
      Exit(16);
    end;
  end;
  if FrameType = 2 then
  begin
    if (Frame[1] and 3) = 3 then
      Inc(Result, 6);
    if (Frame[0] and $80) <> 0 then
    begin
      Inc(Result, 2);
      if (Frame[1] and $80) <> 0 then
        Inc(Result, 4);
    end;
  end
  else if (FrameType = 0) and ((Frame[1] and $80) <> 0) then
    Inc(Result, 4);
  if Result > Length then
    Result := 0;
end;

function LegacyRateValue(Index: Integer): Word;
begin
  if (Index < 0) or (Index > 11) then
    Index := 0;
  { MT_TX_RATE_MODE (bits 9-6) and MT_TX_RATE_IDX (bits 5-0). }
  Result := ((RateHardware[Index] shr 8) shl 6) or (RateHardware[Index] and $3F);
end;

procedure WriteTransmitDescriptor(Buffer: PByte; Frame: PByte; Length: Integer; const Description: TTransmitDescription;
  Token: Word; FrameAddress: QWord);
var
  Words: array[0..7] of LongWord;
  HeaderLength, Index, RateIndex: Integer;
  FrameType, SubType, Tid, QueueIndex: Byte;
  Multicast, IsData, FixedRate: Boolean;
  Txp: PByte;
begin
  for Index := 0 to 7 do
    Words[Index] := 0;
  HeaderLength := Ieee80211HeaderLength(Frame, Length);
  FrameType := (Frame[0] shr 2) and 3;
  SubType := Frame[0] shr 4;
  IsData := FrameType = 2;
  Multicast := (Frame[4] and 1) <> 0;
  Tid := 0;
  if IsData and ((Frame[0] and $80) <> 0) and (HeaderLength >= 26) then
    Tid := Frame[HeaderLength - 2 - Ord((Frame[1] and $80) <> 0) * 4] and 7;
  if not IsData then
    QueueIndex := LmacQueueAltx0
  else
  begin
    { mac80211's access category of the TID (BE 2, BK 3, VI 1, VO 0),
      reversed for the LMAC. }
    case Tid of
      1, 2: QueueIndex := 0;
      4, 5: QueueIndex := 2;
      6, 7: QueueIndex := 3;
    else
      QueueIndex := 1;
    end;
    QueueIndex := Description.WmmIndex * 4 + QueueIndex;
  end;
  if Description.Beacon then
    QueueIndex := LmacQueueBeacon0;
  { TXD0: TX_BYTES (frame and TXD), PKT_FMT cut-through (0; a beacon
    MT_TX_TYPE_FW, 3), Q_IDX. }
  Words[0] := LongWord((Length + TxdBytes) and $FFFF) or (LongWord(QueueIndex) shl 25);
  if Description.Beacon then
    Words[0] := Words[0] or (LongWord(3) shl 23);
  { TXD1: long format, WLAN index, own MAC, 802.11 header, its length
    in words, TID. }
  Words[1] := $80000000 or (Description.WlanIndex and $3FF) or (LongWord(Description.OwnMacIndex and $3F) shl 24) or
    (LongWord(2) shl 16) or (LongWord((HeaderLength div 2) and $1F) shl 11) or (LongWord(Tid) shl 20);
  { TXD2: frame type and subtype, multicast. }
  FixedRate := (not IsData) or Multicast;
  Words[2] := (LongWord(FrameType) shl 4) or SubType;
  if Multicast then
    Words[2] := Words[2] or $400;
  if FixedRate then
    Words[2] := Words[2] or $80000000;
  { TXD3: remaining transmit count 15, protect, no-ack for group frames. }
  Words[3] := LongWord(15) shl 11;
  if Description.Protect then
    Words[3] := Words[3] or $02;
  if Multicast then
    Words[3] := Words[3] or $01;
  if (FrameType = 0) and (SubType = 8) then
    Words[3] := Words[3] or ($1F shl 11);
  { TXD7: the frame type again for the MMIO path. }
  Words[7] := (LongWord(FrameType) shl 20) or (LongWord(SubType) shl 16);
  if FixedRate then
  begin
    RateIndex := Description.BasicRateIndex;
    if RateIndex < 0 then
      RateIndex := 0;
    if Description.FiveGigahertz then
      Inc(RateIndex, 4);
    if RateIndex > 11 then
      RateIndex := 4;
    { HTC valid (the hardware adds none for these), BA disabled, the
      fixed bandwidth and rate, the spatial extension index. }
    Words[2] := Words[2] or $2000;
    Words[3] := Words[3] or $10000000;
    Words[6] := $04 or (LongWord(LegacyRateValue(RateIndex)) shl 16);
    Index := SpatialExtensionIndex[Description.AntennaMask and $0F];
    if (Index = 0) and (Description.AntennaMask in [3, 5, 6, 9, 10, 12]) then
      Index := 24;
    Words[7] := Words[7] or (LongWord(Index and $1F) shl 11);
  end;
  for Index := 0 to 7 do
    PutLong(Buffer, Index * 4, Words[Index]);
  { mt76_connac_hw_txp: msdu_id[4], ptr[2] (buf0, len0, len1, buf1). }
  Txp := Buffer + TxdBytes;
  for Index := 0 to TxpBytes - 1 do
    Txp[Index] := 0;
  PutWord(Txp, 0, Token or $8000);
  PutLong(Txp, 8, LongWord(FrameAddress));
  PutWord(Txp, 12, (Length and $0FFF) or $8000);
end;

function ParseReceivedFrame(Data: PByte; Length: Integer; out Frame: TReceivedFrame): Boolean;
var
  Rxd0, Rxd1, Rxd2, Rxd3, Rcpi: LongWord;
  Offset, Chain, Signal: Integer;
  Pad: Integer;
  Channel: Byte;
begin
  FillChar(Frame, SizeOf(Frame), 0);
  Result := False;
  if Length < 24 then
    Exit;
  Rxd0 := GetLong(Data, 0);
  Rxd1 := GetLong(Data, 4);
  Rxd2 := GetLong(Data, 8);
  Rxd3 := GetLong(Data, 12);
  if (Rxd0 and $FFFF) < LongWord(Length) then
    Length := Rxd0 and $FFFF;
  { Band 1, an A-MSDU error, a frame the hardware translated (not asked
    for), a bad FCS, a length error. }
  if ((Rxd1 and $10000000) <> 0) or ((Rxd2 and $00800000) <> 0) or ((Rxd2 and $2000) <> 0) or
    ((Rxd1 and $08000000) <> 0) or ((Rxd2 and $01000000) <> 0) then
    Exit;
  Frame.WlanIndex := Rxd1 and $3FF;
  Frame.SecurityMode := (Rxd1 shr 16) and $1F;
  Frame.KeyId := (Rxd1 shr 21) and 3;
  Frame.DecryptFailed := (Rxd1 and $02000000) <> 0;
  Frame.Decrypted := (Frame.SecurityMode <> 0) and ((Rxd1 and ($01000000 or $00800000)) = 0) and
    not Frame.DecryptFailed;
  Channel := (Rxd3 shr 8) and $FF;
  { mt792x_get_status_freq_info. }
  if Channel > 180 then
  begin
    Frame.Channel := (Channel - 181) * 4 + 1;
    Frame.Frequency := 5950 + 5 * LongWord(Frame.Channel);
  end
  else if Channel > 14 then
  begin
    Frame.Channel := Channel;
    Frame.Frequency := 5000 + 5 * LongWord(Channel);
  end
  else
  begin
    Frame.Channel := Channel;
    if Channel = 14 then
      Frame.Frequency := 2484
    else
      Frame.Frequency := 2407 + 5 * LongWord(Channel);
  end;
  Pad := (Rxd2 shr 14) and 3;
  Offset := 24;
  { Group 4: frame control, TA, sequence, QoS (4 words). }
  if (Rxd1 and $4000) <> 0 then
    Inc(Offset, 16);
  { Group 1: the IV (4 words). }
  if (Rxd1 and $0800) <> 0 then
  begin
    if Offset + 16 > Length then
      Exit;
    if Frame.Decrypted then
      case Frame.SecurityMode of
        4, 9, 10, 2, 3, 11, 12:
          begin
            { CCMP, CCMP-CCX, CCMP-256, TKIP, TKIP without MIC, GCMP,
              GCMP-256: data[0..5] is PN5..PN0. }
            Frame.PacketNumber[0] := Data[Offset + 5];
            Frame.PacketNumber[1] := Data[Offset + 4];
            Frame.PacketNumber[2] := Data[Offset + 3];
            Frame.PacketNumber[3] := Data[Offset + 2];
            Frame.PacketNumber[4] := Data[Offset + 1];
            Frame.PacketNumber[5] := Data[Offset + 0];
            Frame.HasIv := True;
          end;
      end;
    Inc(Offset, 16);
  end;
  { Group 2: the timestamp (2 words). }
  if (Rxd1 and $1000) <> 0 then
    Inc(Offset, 8);
  { Group 3: the P-RXV (2 words), then group 5 (18 words). }
  if (Rxd1 and $2000) <> 0 then
  begin
    if Offset + 8 > Length then
      Exit;
    Rcpi := GetLong(Data, Offset + 4);
    Inc(Offset, 8);
    if (Rxd1 and $8000) <> 0 then
    begin
      if Offset + 72 > Length then
        Exit;
      Rcpi := GetLong(Data, Offset + 24);
      Inc(Offset, 72);
    end;
    Frame.SignalDbm := -128;
    for Chain := 0 to 3 do
    begin
      Signal := (LongInt((Rcpi shr (8 * Chain)) and $FF) - 220) div 2;
      if (Signal < 0) and (Signal > Frame.SignalDbm) and (((Rcpi shr (8 * Chain)) and $FF) <> 0) then
        Frame.SignalDbm := Signal;
    end;
    Frame.HasSignal := Frame.SignalDbm > -128;
  end;
  Inc(Offset, 2 * Pad);
  if Offset + 10 > Length then
    Exit;
  Frame.Offset := Offset;
  Frame.Length := Length - Offset;
  Result := True;
end;

procedure ParseTransmitFree(Data: PByte; Length: Integer; Release: TTokenRelease; Context: Pointer);
var
  Count, Index: Integer;
  Info: LongWord;
begin
  if Length < 8 then
    Exit;
  { mt76_connac_tx_free: rx_byte_cnt, ctrl (MSDU count in bits 9-0),
    txd; then a word per MSDU or WCID pair. }
  Count := GetWord(Data, 2) and $3FF;
  Index := 0;
  while (Index < Count) and (8 + (Index + 1) * 4 <= Length) do
  begin
    Info := GetLong(Data, 8 + Index * 4);
    Inc(Index);
    if (Info and $80000000) <> 0 then
    begin
      { A new WCID pair: does not count as an MSDU. }
      Inc(Count);
      Continue;
    end;
    Release(Context, (Info shr 16) and $7FFF);
  end;
end;

end.
