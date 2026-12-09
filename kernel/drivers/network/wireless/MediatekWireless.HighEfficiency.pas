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
  802.11ax (HE) for the MT7921/MT7922, as mt76 does it:

    - the HE capabilities offered (mt7921/main.c mt7921_init_he_caps
      for a station: the MAC and PHY capability bits, the MCS/NSS maps
      for the chip's streams, the 160 MHz bits of the MT7922, the PPE
      thresholds of mt76_connac_gen_ppe_thresh) and the 6 GHz band
      capabilities (from the HT/VHT A-MPDU and MPDU limits);
    - the access point's HE capabilities element read and its MCS maps
      intersected with ours (what mac80211 hands mt76 as the station's
      he_cap);
    - the station record's HE parts (mt76_connac_mcu_sta_he_tlv,
      _sta_he_tlv_v2, STA_REC_HE_6G);
    - the BSS's HE basic and BSS colour records
      (mt76_connac_mcu_uni_add_bss, mt76_connac_mcu_uni_bss_he_tlv).

  One capabilities element serves every band (the 802.11 layer has one):
  it carries the 2.4 GHz and the 5 GHz channel width bits together and
  the 5 GHz PPE thresholds.

  Pure: the host test checks the records against mt76's layouts.
}
unit MediatekWireless.HighEfficiency;

{$mode objfpc}
{$pointermath on}

interface

const
  { STA_REC_HE_CAP_*. }
  HeCapHtc = $01;
  HeCapBqr = $02;
  HeCapBsr = $04;
  HeCapOm = $08;
  HeCapAmsduInAmpdu = $10;
  HeCapLdpc = $40;
  HeCapTriggerCqi = $80;
  HeCapPartialBandwidthExtRange = $100;
  HeCapLe80TxStbc = $200;
  HeCapLe80RxStbc = $400;
  HeCapGt80TxStbc = $800;
  HeCapGt80RxStbc = $1000;
  HeCapSuPpdu1Ltf8usGi = $2000;
  HeCapSuMuPpdu4Ltf8usGi = $4000;
  HeCapErSuPpdu1Ltf8usGi = $8000;
  HeCapErSuPpdu4Ltf8usGi = $10000;
  HeCapNdp4Ltf3dot2usGi = $20000;
  HeCapBw20Ru242 = $40000;
  HeCapTx1024QamUnderRu242 = $80000;
  HeCapRx1024QamUnderRu242 = $100000;

  { The records' sizes (checked against mt76 by the host test). }
  StationHeBytes = 28;
  StationHeV2Bytes = 28;
  StationHe6GhzBytes = 8;
  BssHeRequestBytes = 4 + 16 + 8;

  { Element identifiers. }
  ElementExtension = 255;
  ExtensionHeCapabilities = 35;
  ExtensionHeOperation = 36;
  ExtensionHe6GhzCapabilities = 59;

  { An MCS map with no stream supported. }
  HeMcsNone = $FFFF;

type
  { An HE capabilities element's contents. }
  THeCapabilities = record
    Present: Boolean;
    MacCapabilities: array[0..5] of Byte;
    PhyCapabilities: array[0..10] of Byte;
    ReceiveMcs80: Word;
    TransmitMcs80: Word;
    ReceiveMcs160: Word;
    TransmitMcs160: Word;
    ReceiveMcs8080: Word;
    TransmitMcs8080: Word;
  end;

{ The element whose extension identifier is ExtensionId in Elements
  (Body: after the extension identifier). }
function FindExtensionElement(Elements: PByte; Length: Integer; ExtensionId: Byte; out Body: PByte;
  out BodyLength: Integer): Boolean;
{ An HE capabilities element's body (after the extension identifier). }
function ParseHeCapabilities(Body: PByte; Length: Integer; out Capabilities: THeCapabilities): Boolean;
{ The BSS colour from an HE operation element's body; False when the
  colour is disabled or the element is too short. }
function ParseHeOperationColor(Body: PByte; Length: Integer; out Color: Byte): Boolean;
{ ieee80211_he_mcs_intersection: per stream the lower of the two (3,
  not supported, wins). }
function IntersectHeMcs(First, Second: Word): Word;
{ What mac80211 gives as the station's capabilities: the peer's element
  with its receive maps limited by our transmit maps and the reverse. }
procedure IntersectHeCapabilities(const Peer, Own: THeCapabilities; out Station: THeCapabilities);

{ mt7921_init_he_caps (a station's): Chip ChipMt7921 or ChipMt7922,
  Streams 1 or 2. }
function OwnHeCapabilities(Chip: Integer; Streams: Byte): THeCapabilities;
{ The same as an element (identifier, length, extension identifier
  first, the PPE thresholds last) at Element; returns its length. }
function BuildOwnHeCapabilities(Element: PByte; Chip: Integer; Streams: Byte): Integer;
{ The 6 GHz band capabilities element (5 bytes) from the HT A-MPDU
  density and the VHT capabilities (A-MPDU exponent, maximum MPDU
  length, antenna patterns); SM power save disabled, as mac80211 sets
  it. }
function BuildOwnHe6GhzCapabilities(Element: PByte; AmpduDensity: Byte; VhtCapability: LongWord): Integer;

{ The bodies of STA_REC_HE, STA_REC_HE_V2 and STA_REC_HE_6G (Tlv: the
  record, its tag and length already written). Width160: the station's
  bandwidth is 160 MHz. }
procedure FillStationHe(Tlv: PByte; const Station: THeCapabilities; Width160: Boolean);
procedure FillStationHeV2(Tlv: PByte; const Station: THeCapabilities; Width160: Boolean);
procedure FillStationHe6Ghz(Tlv: PByte; Capability: Word);
{ mt76_connac_mcu_uni_add_bss's HE request: HE basic (PE duration 4,
  RTS threshold 1023, our transmit maps) and the BSS colour. }
function BuildBssHe(Buffer: PByte; BssIndex: Byte; Enable: Boolean; ColorEnabled: Boolean; Color: Byte;
  const Own: THeCapabilities): Integer;

implementation

uses
  IntelWireless.Bytes,
  MediatekWireless.Messages;

const
  ChipMt7922 = 2;
  UniBssInfoBssColor = 4;
  UniBssInfoHeBasic = 5;
  DefaultPeDuration = 4;
  DefaultRtsThreshold = 1023;
  { IEEE80211_HE_MCS_SUPPORT_0_11 and IEEE80211_HE_MCS_NOT_SUPPORTED. }
  McsSupport0To11 = 2;
  McsNotSupported = 3;
  PpeThresholds: array[0..2] of Byte = ($1C, $C7, $71);

function FindExtensionElement(Elements: PByte; Length: Integer; ExtensionId: Byte; out Body: PByte;
  out BodyLength: Integer): Boolean;
var
  Offset, Size: Integer;
begin
  Offset := 0;
  if Elements <> nil then
    while Offset + 2 <= Length do
    begin
      Size := Elements[Offset + 1];
      if Offset + 2 + Size > Length then
        Break;
      if (Elements[Offset] = ElementExtension) and (Size >= 1) and (Elements[Offset + 2] = ExtensionId) then
      begin
        Body := Elements + Offset + 3;
        BodyLength := Size - 1;
        Exit(True);
      end;
      Inc(Offset, 2 + Size);
    end;
  Body := nil;
  BodyLength := 0;
  Result := False;
end;

function ParseHeCapabilities(Body: PByte; Length: Integer; out Capabilities: THeCapabilities): Boolean;
var
  Offset: Integer;
begin
  FillChar(Capabilities, SizeOf(Capabilities), 0);
  Capabilities.ReceiveMcs160 := HeMcsNone;
  Capabilities.TransmitMcs160 := HeMcsNone;
  Capabilities.ReceiveMcs8080 := HeMcsNone;
  Capabilities.TransmitMcs8080 := HeMcsNone;
  Result := (Body <> nil) and (Length >= 6 + 11 + 4);
  if not Result then
    Exit;
  Move(Body[0], Capabilities.MacCapabilities[0], 6);
  Move(Body[6], Capabilities.PhyCapabilities[0], 11);
  Capabilities.ReceiveMcs80 := GetWord(Body, 17);
  Capabilities.TransmitMcs80 := GetWord(Body, 19);
  Offset := 21;
  if (Capabilities.PhyCapabilities[0] and $08) <> 0 then
  begin
    if Offset + 4 > Length then
      Exit(False);
    Capabilities.ReceiveMcs160 := GetWord(Body, Offset);
    Capabilities.TransmitMcs160 := GetWord(Body, Offset + 2);
    Inc(Offset, 4);
  end;
  if (Capabilities.PhyCapabilities[0] and $10) <> 0 then
  begin
    if Offset + 4 > Length then
      Exit(False);
    Capabilities.ReceiveMcs8080 := GetWord(Body, Offset);
    Capabilities.TransmitMcs8080 := GetWord(Body, Offset + 2);
  end;
  Capabilities.Present := True;
end;

function ParseHeOperationColor(Body: PByte; Length: Integer; out Color: Byte): Boolean;
begin
  { he_oper_params (3 bytes), then the BSS colour information: the
    colour in bits 0-5, "disabled" in bit 7. }
  Color := 0;
  Result := (Body <> nil) and (Length >= 4);
  if not Result then
    Exit;
  Color := Body[3] and $3F;
  Result := (Body[3] and $80) = 0;
end;

function IntersectHeMcs(First, Second: Word): Word;
var
  Stream: Integer;
  A, B: Word;
begin
  Result := 0;
  for Stream := 0 to 7 do
  begin
    A := (First shr (Stream * 2)) and 3;
    B := (Second shr (Stream * 2)) and 3;
    if (A = McsNotSupported) or (B = McsNotSupported) then
      A := McsNotSupported
    else if B < A then
      A := B;
    Result := Result or Word(A shl (Stream * 2));
  end;
end;

procedure IntersectHeCapabilities(const Peer, Own: THeCapabilities; out Station: THeCapabilities);
begin
  Station := Peer;
  Station.ReceiveMcs80 := IntersectHeMcs(Peer.ReceiveMcs80, Own.TransmitMcs80);
  Station.TransmitMcs80 := IntersectHeMcs(Peer.TransmitMcs80, Own.ReceiveMcs80);
  Station.ReceiveMcs160 := IntersectHeMcs(Peer.ReceiveMcs160, Own.TransmitMcs160);
  Station.TransmitMcs160 := IntersectHeMcs(Peer.TransmitMcs160, Own.ReceiveMcs160);
  Station.ReceiveMcs8080 := IntersectHeMcs(Peer.ReceiveMcs8080, Own.TransmitMcs8080);
  Station.TransmitMcs8080 := IntersectHeMcs(Peer.TransmitMcs8080, Own.ReceiveMcs8080);
end;

function McsMapFor(Streams: Byte): Word;
var
  Stream: Integer;
begin
  Result := 0;
  for Stream := 0 to 7 do
    if Stream < Streams then
      Result := Result or Word(McsSupport0To11 shl (Stream * 2))
    else
      Result := Result or Word(McsNotSupported shl (Stream * 2));
end;

{ mt76_connac_gen_ppe_thresh for 5 GHz (the four RU sizes): the
  thresholds at Target; returns their length. }
function BuildPpeThresholds(Target: PByte; Streams: Byte): Integer;
var
  Bits, Size, Index: Integer;
begin
  Target[0] := ((Streams - 1) and 7) or ($0F shl 3);
  Bits := 3 * Streams * 4 * 2;
  Size := (Bits + 7) div 8;
  for Index := 0 to Size - 2 do
    Target[Index + 1] := PpeThresholds[Index mod 3];
  Index := Size - 1;
  Target[Index + 1] := PpeThresholds[Index mod 3] and ($FF shr (8 - (Bits - 1) mod 8));
  Result := Size + 1;
end;

function OwnHeCapabilities(Chip: Integer; Streams: Byte): THeCapabilities;
var
  Map: Word;
begin
  FillChar(Result, SizeOf(Result), 0);
  if (Streams < 1) or (Streams > 2) then
    Streams := 2;
  Result.Present := True;
  { MAC: +HTC-HE; trigger frame padding 16 us; OM control and the
    A-MPDU exponent extension 3; A-MSDU in A-MPDU. }
  Result.MacCapabilities[0] := $01;
  Result.MacCapabilities[1] := $08;
  Result.MacCapabilities[3] := $02 or $18;
  Result.MacCapabilities[4] := $40;
  { PHY: 40 MHz in 2.4 GHz, 40/80 MHz in 5 GHz, RU mapping in both;
    LDPC, device class A, 0.8 us GI with 1x LTF; NDP 4x LTF, STBC under
    80 MHz, UL MU-MIMO; DCM QPSK; SU beamformee with 4 STS; NG16; the
    codebooks, triggered CQI, partial bandwidth extended range, PPE
    thresholds; power boost, 4x LTF with 0.8 us GI; 20 MHz in 40 MHz,
    DCM up to RU 484; SIG-B, CQI and 1024-QAM under RU 242. }
  Result.PhyCapabilities[0] := $02 or $04 or $20 or $40;
  Result.PhyCapabilities[1] := $20 or $10 or $40;
  Result.PhyCapabilities[2] := $02 or $04 or $08 or $40 or $80;
  Result.PhyCapabilities[3] := $02 or $10;
  Result.PhyCapabilities[4] := $01 or $0C;
  Result.PhyCapabilities[5] := $40 or $80;
  Result.PhyCapabilities[6] := $01 or $02 or $10 or $20 or $80;
  Result.PhyCapabilities[7] := $02 or $04;
  Result.PhyCapabilities[8] := $02 or $40;
  Result.PhyCapabilities[9] := $01 or $02 or $04 or $08 or $10 or $20;
  Map := McsMapFor(Streams);
  Result.ReceiveMcs80 := Map;
  Result.TransmitMcs80 := Map;
  { The maps of widths not supported stay 0, as mt76 leaves them (the
    element carries them only with the width's bit). }
  if Chip = ChipMt7922 then
  begin
    Result.PhyCapabilities[0] := Result.PhyCapabilities[0] or $08;
    Result.PhyCapabilities[4] := Result.PhyCapabilities[4] or $60;
    Result.PhyCapabilities[8] := Result.PhyCapabilities[8] or $04 or $08;
    Result.ReceiveMcs160 := Map;
    Result.TransmitMcs160 := Map;
  end;
end;

function BuildOwnHeCapabilities(Element: PByte; Chip: Integer; Streams: Byte): Integer;
var
  Own: THeCapabilities;
  Offset: Integer;
begin
  if (Streams < 1) or (Streams > 2) then
    Streams := 2;
  Own := OwnHeCapabilities(Chip, Streams);
  Element[0] := ElementExtension;
  Element[2] := ExtensionHeCapabilities;
  Move(Own.MacCapabilities[0], Element[3], 6);
  Move(Own.PhyCapabilities[0], Element[9], 11);
  PutWord(Element, 20, Own.ReceiveMcs80);
  PutWord(Element, 22, Own.TransmitMcs80);
  Offset := 24;
  if (Own.PhyCapabilities[0] and $08) <> 0 then
  begin
    PutWord(Element, Offset, Own.ReceiveMcs160);
    PutWord(Element, Offset + 2, Own.TransmitMcs160);
    Inc(Offset, 4);
  end;
  Inc(Offset, BuildPpeThresholds(Element + Offset, Streams));
  Element[1] := Offset - 2;
  Result := Offset;
end;

function BuildOwnHe6GhzCapabilities(Element: PByte; AmpduDensity: Byte; VhtCapability: LongWord): Integer;
var
  Capability: Word;
begin
  Capability := (AmpduDensity and 7) or (((VhtCapability shr 23) and 7) shl 3) or ((VhtCapability and 3) shl 6) or
    (3 shl 9);
  if (VhtCapability and $10000000) <> 0 then
    Capability := Capability or $1000;
  if (VhtCapability and $20000000) <> 0 then
    Capability := Capability or $2000;
  Element[0] := ElementExtension;
  Element[1] := 3;
  Element[2] := ExtensionHe6GhzCapabilities;
  PutWord(Element, 3, Capability);
  Result := 5;
end;

procedure FillStationHe(Tlv: PByte; const Station: THeCapabilities; Width160: Boolean);
var
  Mac, Phy: PByte;
  Capability: LongWord;
begin
  Mac := @Station.MacCapabilities[0];
  Phy := @Station.PhyCapabilities[0];
  Capability := 0;
  if (Mac[0] and $01) <> 0 then
    Capability := Capability or HeCapHtc;
  if (Mac[2] and $08) <> 0 then
    Capability := Capability or HeCapBsr;
  if (Mac[3] and $02) <> 0 then
    Capability := Capability or HeCapOm;
  if (Mac[4] and $40) <> 0 then
    Capability := Capability or HeCapAmsduInAmpdu;
  if (Mac[4] and $04) <> 0 then
    Capability := Capability or HeCapBqr;
  if (Phy[0] and ($20 or $40)) <> 0 then
    Capability := Capability or HeCapBw20Ru242;
  if (Phy[1] and $20) <> 0 then
    Capability := Capability or HeCapLdpc;
  if (Phy[1] and $40) <> 0 then
    Capability := Capability or HeCapSuPpdu1Ltf8usGi;
  if (Phy[2] and $02) <> 0 then
    Capability := Capability or HeCapNdp4Ltf3dot2usGi;
  if (Phy[2] and $04) <> 0 then
    Capability := Capability or HeCapLe80TxStbc;
  if (Phy[2] and $08) <> 0 then
    Capability := Capability or HeCapLe80RxStbc;
  if (Phy[6] and $20) <> 0 then
    Capability := Capability or HeCapPartialBandwidthExtRange;
  if (Phy[7] and $04) <> 0 then
    Capability := Capability or HeCapSuMuPpdu4Ltf8usGi;
  if (Phy[7] and $40) <> 0 then
    Capability := Capability or HeCapGt80TxStbc;
  if (Phy[7] and $80) <> 0 then
    Capability := Capability or HeCapGt80RxStbc;
  if (Phy[8] and $01) <> 0 then
    Capability := Capability or HeCapErSuPpdu4Ltf8usGi;
  if (Phy[8] and $10) <> 0 then
    Capability := Capability or HeCapErSuPpdu1Ltf8usGi;
  if (Phy[9] and $02) <> 0 then
    Capability := Capability or HeCapTriggerCqi;
  if (Phy[9] and $04) <> 0 then
    Capability := Capability or HeCapTx1024QamUnderRu242;
  if (Phy[9] and $08) <> 0 then
    Capability := Capability or HeCapRx1024QamUnderRu242;
  PutLong(Tlv, 4, Capability);
  if Width160 then
  begin
    if (Phy[0] and $10) <> 0 then
      PutWord(Tlv, 20 + 4, Station.ReceiveMcs8080);
    PutWord(Tlv, 20 + 2, Station.ReceiveMcs160);
  end;
  PutWord(Tlv, 20, Station.ReceiveMcs80);
  { t_frame_dur, max_ampdu_exp, bw_set, device_class, dcm_tx_mode,
    dcm_tx_max_nss, dcm_rx_mode, dcm_rx_max_nss, dcm_max_ru,
    punc_pream_rx: each field of the element as u8_get_bits gives it. }
  Tlv[8] := (Mac[1] and $0C) shr 2;
  Tlv[9] := (Mac[3] and $18) shr 3;
  Tlv[10] := (Phy[0] and $FE) shr 1;
  Tlv[11] := (Phy[1] and $10) shr 4;
  Tlv[12] := Phy[3] and $03;
  Tlv[13] := (Phy[3] and $04) shr 2;
  Tlv[14] := (Phy[3] and $18) shr 3;
  Tlv[15] := (Phy[3] and $20) shr 5;
  Tlv[16] := (Phy[8] and $C0) shr 6;
  Tlv[17] := Phy[1] and $0F;
  Tlv[18] := 2;
end;

procedure FillStationHeV2(Tlv: PByte; const Station: THeCapabilities; Width160: Boolean);
begin
  Move(Station.MacCapabilities[0], Tlv[4], 6);
  Move(Station.PhyCapabilities[0], Tlv[10], 11);
  { pkt_ext: IEEE80211_HE_PHY_CAP9_NOMINAL_PKT_PADDING_16US. }
  Tlv[21] := 2;
  if Width160 then
  begin
    if (Station.PhyCapabilities[0] and $10) <> 0 then
      PutWord(Tlv, 22 + 4, Station.ReceiveMcs8080);
    PutWord(Tlv, 22 + 2, Station.ReceiveMcs160);
  end;
  PutWord(Tlv, 22, Station.ReceiveMcs80);
end;

procedure FillStationHe6Ghz(Tlv: PByte; Capability: Word);
begin
  PutWord(Tlv, 4, Capability);
end;

function BuildBssHe(Buffer: PByte; BssIndex: Byte; Enable: Boolean; ColorEnabled: Boolean; Color: Byte;
  const Own: THeCapabilities): Integer;
var
  Tlv: PByte;
begin
  Buffer[0] := BssIndex;
  Tlv := Buffer + 4;
  PutWord(Tlv, 0, UniBssInfoHeBasic);
  PutWord(Tlv, 2, 16);
  PutWord(Tlv, 4, DefaultRtsThreshold);
  Tlv[6] := DefaultPeDuration;
  PutWord(Tlv, 8, Own.TransmitMcs80);
  PutWord(Tlv, 10, Own.TransmitMcs160);
  PutWord(Tlv, 12, Own.TransmitMcs8080);
  Tlv := Buffer + 20;
  PutWord(Tlv, 0, UniBssInfoBssColor);
  PutWord(Tlv, 2, 8);
  if Enable then
  begin
    Tlv[4] := Ord(ColorEnabled);
    Tlv[5] := Color;
  end;
  Result := BssHeRequestBytes;
end;

end.
