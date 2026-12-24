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

  Translated in part from Linux's rtw88 driver
  (drivers/net/wireless/realtek/rtw88), dual licensed GPL-2.0 OR
  BSD-3-Clause, used here under its BSD licence:

  Copyright (c) 2018-2019 Realtek Corporation
  All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted provided that the following conditions
  are met:

  1. Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer.
  2. Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in the
     documentation and/or other materials provided with the distribution.
  3. Neither the name of the copyright holder nor the names of its
     contributors may be used to endorse or promote products derived
     from this software without specific prior written permission.

  THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
  "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
  LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
  A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
  HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
  SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
  LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
  DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
  THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
  OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
}

{
  The access point as rtw88 rates it, without the hardware (the host
  test runs it):

    - its HT and VHT capabilities as mac80211 keeps them for the
      station (ieee80211_ht_cap_ie_to_sta_ht_cap: LDPC, 40 MHz and the
      short guard intervals only if we have them too, its RX STBC
      dropped as we have no TX STBC, the RX MCS mask ANDed with ours;
      ieee80211_vht_cap_ie_to_sta_vht_cap: RXLDPC as given, the 80 MHz
      short guard interval if both, its RX MCS map limited by our TX
      map);
    - rtw_update_sta_info: the RA mask (get_vht_ra_mask or the HT MCS
      masks, the band's legacy rates, the band and mode masks, one
      stream), the wireless set, get_rate_id, the bandwidth and short
      guard interval, STBC and LDPC, rtw_rate_mask_rssi and
      rtw_rate_mask_recover;
    - rtw_tx_data_pkt_info_update's rate (get_highest_vht_tx_rate,
      get_highest_ht_tx_rate, 11M or 54M).
}
unit RealtekWirelessAc.RateSelection;

{$mode objfpc}
{$pointermath on}

interface

type
  TPeerCapabilities = record
    HasHt: Boolean;
    HtCapability: Word;
    HtAmpduParameters: Byte;
    HtReceiveMask: array[0..9] of Byte;
    HasVht: Boolean;
    VhtCapability: LongWord;
    VhtReceiveMap: Word;
    VhtTransmitMap: Word;
  end;

  TRateAdaptation = record
    Mask: QWord;
    RateId: Byte;
    Bandwidth: Byte;
    ShortGi: Boolean;
    Stbc: Byte;
    Ldpc: Byte;
    Vht: Boolean;
    { rtw_tx_data_pkt_info_update's rate for data frames. }
    DataRate: Byte;
    AmpduFactor, AmpduDensity: Byte;
  end;

{ Finds the HT (45) and VHT (191) capability elements in Elements and
  keeps them as mac80211 would for the station (our own capabilities:
  the RTL8821C's, OwnWidth40 if the hardware does 40 MHz). }
procedure ParsePeerCapabilities(Elements: PByte; Length: Integer; OwnWidth40: Boolean; out Peer: TPeerCapabilities);
{ rtw_update_sta_info. Band: 0 2.4 GHz, 1 5 GHz; SupportedRates the
  band's legacy rate bits (mac80211's supp_rates); Bandwidth
  RTW_CHANNEL_WIDTH_*; Streams the hardware's (hw_cap.nss). }
procedure SelectRates(constref Peer: TPeerCapabilities; Band: Byte; SupportedRates: LongWord; Bandwidth, Streams,
  RssiLevel: Byte; out Rates: TRateAdaptation);
{ rtw_phy_get_rssi_level. }
function RssiLevel(OldLevel, Rssi: Byte): Byte;
{ The rate of a DESC_RATE* in 100 kbit/s, as rtw_fw_ra_report_iter has
  cfg80211_calculate_bitrate find it: Bandwidth 0/1/2 (20/40/80 MHz), the
  short guard interval a tenth more; 0 for no rate. }
function DescriptorRateBitrate(Rate, Bandwidth: Byte; ShortGi: Boolean): LongWord;

implementation

uses
  IntelWireless.Bytes;

const
  HtCapLdpc = $0001;
  HtCapWidth40 = $0002;
  HtCapGreenField = $0010;
  HtCapShortGi20 = $0020;
  HtCapShortGi40 = $0040;
  HtCapReceiveStbc = $0300;
  HtCapDssCck40 = $1000;
  { rtw_init_ht_cap for the RTL8821C: SGI 20, the 7935-byte A-MSDU, one
    RX STBC stream; no LDPC, no TX STBC. }
  OwnHtCapability = $0020 or $0800 or $0100;
  OwnHtCapability40 = $0002 or $1000 or $0040;
  VhtCapReceiveLdpc = $10;
  VhtCapShortGi80 = $20;
  VhtCapReceiveStbcMask = $700;
  VhtMcsNotSupported = 3;

  WirelessCck = 1;
  WirelessOfdm = 2;
  WirelessHt = 4;
  WirelessVht = 8;

  MaskCckRates = $0000F;
  MaskOfdmRates = $00FF0;
  MaskHtRates1ss = QWord($FF000);
  MaskHtRates2ss = QWord($FF000) shl 8;
  MaskHtRates3ss = QWord($FF000) shl 16;
  MaskHtRates = MaskHtRates1ss or MaskHtRates2ss or MaskHtRates3ss;
  MaskVhtRates1ss = QWord($3FF000);
  MaskVhtRates2ss = QWord($3FF000) shl 10;
  MaskVhtRates3ss = QWord($3FF000) shl 20;
  MaskVhtRates = MaskVhtRates1ss or MaskVhtRates2ss or MaskVhtRates3ss;
  MaskCckInBg = $00005;
  MaskCckInHt = $00005;
  MaskCckInVht = $00005;
  MaskOfdmInVht = $00010;
  MaskOfdmInHt2g = $00010;
  MaskOfdmInHt5g = $00030;

  { RTW_RATEID_*. }
  RateIdBgn40m2ss = 0;
  RateIdBgn40m1ss = 1;
  RateIdBgn20m2ss = 2;
  RateIdBgn20m1ss = 3;
  RateIdGnN2ss = 4;
  RateIdGnN1ss = 5;
  RateIdBg = 6;
  RateIdG = 7;
  RateIdB20m = 8;
  RateIdArfr0Ac2ss = 9;
  RateIdArfr1Ac1ss = 10;
  RateIdArfr2Ac2g1ss = 11;
  RateIdArfr3Ac2g2ss = 12;
  RateIdArfr4Ac3ss = 13;
  RateIdArfr5N3ss = 14;
  RateIdArfr7N4ss = 15;
  RateIdArfr6Ac4ss = 16;

  ChannelWidth20 = 0;
  ChannelWidth40 = 1;
  ChannelWidth80 = 2;

  DescRate11m = $03;
  DescRate54m = $0B;
  DescRateMcs7 = $13;
  DescRateVht1ssMcs7 = $33;
  DescRateVht1ssMcs8 = $34;
  DescRateVht1ssMcs9 = $35;

procedure ParsePeerCapabilities(Elements: PByte; Length: Integer; OwnWidth40: Boolean; out Peer: TPeerCapabilities);
var
  Position, Id, Size, Index: Integer;
  Own: Word;
  PeerRx, OwnTx: Word;
begin
  FillChar(Peer, SizeOf(Peer), 0);
  Own := OwnHtCapability;
  if OwnWidth40 then
    Own := Own or OwnHtCapability40;
  Position := 0;
  while (Elements <> nil) and (Position + 2 <= Length) do
  begin
    Id := Elements[Position];
    Size := Elements[Position + 1];
    if Position + 2 + Size > Length then
      Break;
    if (Id = 45) and (Size >= 26) then
    begin
      Peer.HasHt := True;
      Peer.HtCapability := Elements[Position + 2] or (Word(Elements[Position + 3]) shl 8);
      Peer.HtCapability := Peer.HtCapability and (Own or not (HtCapLdpc or HtCapWidth40 or HtCapGreenField or
        HtCapShortGi20 or HtCapShortGi40 or HtCapDssCck40));
      { No TX STBC: the peer's RX STBC goes; we have RX STBC, its TX
        STBC stays. }
      Peer.HtCapability := Peer.HtCapability and not HtCapReceiveStbc;
      Peer.HtAmpduParameters := Elements[Position + 4];
      { Our RX mask: 0xFF for the one stream, MCS 32. }
      Peer.HtReceiveMask[0] := Elements[Position + 5];
      Peer.HtReceiveMask[4] := Elements[Position + 9] and 1;
    end
    else if (Id = 191) and (Size >= 12) then
    begin
      Peer.HasVht := True;
      Peer.VhtCapability := Elements[Position + 2] or (LongWord(Elements[Position + 3]) shl 8) or
        (LongWord(Elements[Position + 4]) shl 16) or (LongWord(Elements[Position + 5]) shl 24);
      Peer.VhtReceiveMap := Elements[Position + 6] or (Word(Elements[Position + 7]) shl 8);
      Peer.VhtTransmitMap := Elements[Position + 10] or (Word(Elements[Position + 11]) shl 8);
      { Our TX and RX maps: MCS 0-9 for stream 1, none for the rest. }
      for Index := 0 to 7 do
      begin
        PeerRx := (Peer.VhtReceiveMap shr (Index * 2)) and 3;
        if Index = 0 then
          OwnTx := 2
        else
          OwnTx := VhtMcsNotSupported;
        if PeerRx <> VhtMcsNotSupported then
        begin
          if OwnTx = VhtMcsNotSupported then
            PeerRx := VhtMcsNotSupported
          else if OwnTx < PeerRx then
            PeerRx := OwnTx;
        end;
        Peer.VhtReceiveMap := (Peer.VhtReceiveMap and not (3 shl (Index * 2))) or (PeerRx shl (Index * 2));
        PeerRx := (Peer.VhtTransmitMap shr (Index * 2)) and 3;
        if PeerRx <> VhtMcsNotSupported then
        begin
          if OwnTx = VhtMcsNotSupported then
            PeerRx := VhtMcsNotSupported
          else if OwnTx < PeerRx then
            PeerRx := OwnTx;
        end;
        Peer.VhtTransmitMap := (Peer.VhtTransmitMap and not (3 shl (Index * 2))) or (PeerRx shl (Index * 2));
      end;
      { The capabilities mac80211 keeps that rtw88 looks at: RXLDPC as
        given, SGI 80 if both, RX STBC only with our TX STBC (none). }
      Peer.VhtCapability := Peer.VhtCapability and (VhtCapReceiveLdpc or VhtCapShortGi80);
      if Peer.VhtReceiveMap = $FFFF then
        Peer.HasVht := False;
    end;
    Inc(Position, 2 + Size);
  end;
end;

function VhtRateMask(Map: Word): QWord;
var
  Index, Shift: Integer;
begin
  Result := 0;
  Shift := 12;
  for Index := 0 to 3 do
  begin
    case Map and 3 of
      2: Result := Result or (QWord($3FF) shl Shift);
      1: Result := Result or (QWord($1FF) shl Shift);
      0: Result := Result or (QWord($0FF) shl Shift);
    end;
    Map := Map shr 2;
    Inc(Shift, 10);
  end;
end;

function RateId(WirelessSet, Bandwidth, Streams: Byte): Byte;
begin
  Result := 0;
  case WirelessSet of
    WirelessCck: Result := RateIdB20m;
    WirelessOfdm: Result := RateIdG;
    WirelessCck or WirelessOfdm: Result := RateIdBg;
    WirelessOfdm or WirelessHt:
      case Streams of
        1: Result := RateIdGnN1ss;
        2: Result := RateIdGnN2ss;
        3: Result := RateIdArfr5N3ss;
      end;
    WirelessCck or WirelessOfdm or WirelessHt:
      if Bandwidth = ChannelWidth40 then
        case Streams of
          1: Result := RateIdBgn40m1ss;
          2: Result := RateIdBgn40m2ss;
          3: Result := RateIdArfr5N3ss;
          4: Result := RateIdArfr7N4ss;
        end
      else
        case Streams of
          1: Result := RateIdBgn20m1ss;
          2: Result := RateIdBgn20m2ss;
          3: Result := RateIdArfr5N3ss;
          4: Result := RateIdArfr7N4ss;
        end;
    WirelessOfdm or WirelessVht:
      case Streams of
        1: Result := RateIdArfr1Ac1ss;
        2: Result := RateIdArfr0Ac2ss;
        3: Result := RateIdArfr4Ac3ss;
        4: Result := RateIdArfr6Ac4ss;
      end;
    WirelessCck or WirelessOfdm or WirelessVht:
      if Bandwidth >= ChannelWidth80 then
        case Streams of
          1: Result := RateIdArfr1Ac1ss;
          2: Result := RateIdArfr0Ac2ss;
          3: Result := RateIdArfr4Ac3ss;
          4: Result := RateIdArfr6Ac4ss;
        end
      else
        case Streams of
          1: Result := RateIdArfr2Ac2g1ss;
          2: Result := RateIdArfr3Ac2g2ss;
          3: Result := RateIdArfr4Ac3ss;
          4: Result := RateIdArfr6Ac4ss;
        end;
  end;
end;

function RssiMask(WirelessSet, Level: Byte): QWord;
begin
  if WirelessSet = WirelessCck then
    Exit(QWord($FFFFFFFFFFFFFFFF));
  case Level of
    0: Result := QWord($FFFFFFFFFFFFFFFF);
    1: Result := QWord($FFFFFFFFFFFFFFF0);
    2: Result := QWord($FFFFFFFFFFFFEFE0);
    3: Result := QWord($FFFFFFFFFFFFCFC0);
    4: Result := QWord($FFFFFFFFFFFF8F80);
  else
    Result := QWord($FFFFFFFFFFFF0F00);
  end;
end;

function RecoverMask(Mask, Backup: QWord): QWord;
begin
  Result := Mask;
  if (Result and not QWord(MaskCckRates or MaskOfdmRates)) = 0 then
    Result := Result or (Backup and not QWord(MaskCckRates or MaskOfdmRates));
  if Result = 0 then
    Result := Result or (Backup and QWord(MaskCckRates or MaskOfdmRates));
end;

procedure SelectRates(constref Peer: TPeerCapabilities; Band: Byte; SupportedRates: LongWord; Bandwidth, Streams,
  RssiLevel: Byte; out Rates: TRateAdaptation);
var
  Mask, Backup: QWord;
  WirelessSet, TransmitStreams: Byte;
begin
  FillChar(Rates, SizeOf(Rates), 0);
  Mask := 0;
  if Peer.HasVht then
  begin
    Rates.Vht := True;
    Mask := Mask or VhtRateMask(Peer.VhtReceiveMap);
    if (Peer.VhtCapability and VhtCapReceiveStbcMask) <> 0 then
      Rates.Stbc := 2;
    if (Peer.VhtCapability and VhtCapReceiveLdpc) <> 0 then
      Rates.Ldpc := 2;
  end
  else if Peer.HasHt then
  begin
    Mask := Mask or (QWord(Peer.HtReceiveMask[3]) shl 36) or (QWord(Peer.HtReceiveMask[2]) shl 28) or
      (QWord(Peer.HtReceiveMask[1]) shl 20) or (QWord(Peer.HtReceiveMask[0]) shl 12);
    if (Peer.HtCapability and HtCapReceiveStbc) <> 0 then
      Rates.Stbc := 1;
    if (Peer.HtCapability and HtCapLdpc) <> 0 then
      Rates.Ldpc := 1;
  end;
  if Streams = 1 then
    Mask := Mask and (MaskVhtRates1ss or MaskHtRates1ss)
  else if Streams = 2 then
    Mask := Mask and (MaskVhtRates2ss or MaskHtRates2ss or MaskVhtRates1ss or MaskHtRates1ss);
  if Band = 1 then
  begin
    Mask := Mask or (QWord(SupportedRates) shl 4);
    Backup := Mask;
    if Peer.HasVht then
    begin
      Mask := Mask and (MaskVhtRates or MaskOfdmInVht);
      WirelessSet := WirelessOfdm or WirelessVht;
    end
    else if Peer.HasHt then
    begin
      Mask := Mask and (MaskHtRates or MaskOfdmInHt5g);
      WirelessSet := WirelessOfdm or WirelessHt;
    end
    else
      WirelessSet := WirelessOfdm;
  end
  else
  begin
    Mask := Mask or SupportedRates;
    Backup := Mask;
    if Peer.HasVht then
    begin
      Mask := Mask and (MaskVhtRates or MaskCckInVht or MaskOfdmInVht);
      WirelessSet := WirelessCck or WirelessOfdm or WirelessHt or WirelessVht;
    end
    else if Peer.HasHt then
    begin
      Mask := Mask and (MaskHtRates or MaskCckInHt or MaskOfdmInHt2g);
      WirelessSet := WirelessCck or WirelessOfdm or WirelessHt;
    end
    else if SupportedRates <= $F then
      WirelessSet := WirelessCck
    else
    begin
      Mask := Mask and (MaskOfdmRates or MaskCckInBg);
      WirelessSet := WirelessCck or WirelessOfdm;
    end;
  end;
  case Bandwidth of
    ChannelWidth80:
      begin
        Rates.Bandwidth := ChannelWidth80;
        Rates.ShortGi := Peer.HasVht and ((Peer.VhtCapability and VhtCapShortGi80) <> 0);
      end;
    ChannelWidth40:
      begin
        Rates.Bandwidth := ChannelWidth40;
        Rates.ShortGi := Peer.HasHt and ((Peer.HtCapability and HtCapShortGi40) <> 0);
      end;
  else
    Rates.Bandwidth := ChannelWidth20;
    Rates.ShortGi := Peer.HasHt and ((Peer.HtCapability and HtCapShortGi20) <> 0);
  end;
  TransmitStreams := 1;
  if Peer.HasVht or Peer.HasHt then
    TransmitStreams := Streams;
  Rates.RateId := RateId(WirelessSet, Rates.Bandwidth, TransmitStreams);
  Mask := Mask and RssiMask(WirelessSet, RssiLevel);
  Rates.Mask := RecoverMask(Mask, Backup);
  { rtw_tx_data_pkt_info_update (one stream, so MCS 7 for HT). }
  if Peer.HasVht then
    case Peer.VhtTransmitMap and 3 of
      0: Rates.DataRate := DescRateVht1ssMcs7;
      1: Rates.DataRate := DescRateVht1ssMcs8;
    else
      Rates.DataRate := DescRateVht1ssMcs9;
    end
  else if Peer.HasHt then
    Rates.DataRate := DescRateMcs7
  else if SupportedRates <= $F then
    Rates.DataRate := DescRate11m
  else
    Rates.DataRate := DescRate54m;
  Rates.AmpduFactor := (4 shl (Peer.HtAmpduParameters and 3)) - 1;
  Rates.AmpduDensity := (Peer.HtAmpduParameters shr 2) and 7;
end;

function RssiLevel(OldLevel, Rssi: Byte): Byte;
const
  Table: array[0..6] of Byte = (20, 34, 38, 42, 46, 50, 100);
var
  Index: Integer;
  Threshold: Integer;
begin
  Result := 0;
  for Index := 0 to 6 do
  begin
    Threshold := Table[Index];
    if Index >= OldLevel then
      Inc(Threshold, 3);
    if Rssi < Threshold then
      Exit(Index);
  end;
end;

function DescriptorRateBitrate(Rate, Bandwidth: Byte; ShortGi: Boolean): LongWord;
const
  { DESC_RATE1M..54M. }
  LegacyRates: array[0..11] of Word = (10, 20, 55, 110, 60, 90, 120, 180, 240, 360, 480, 540);
  { One stream's rates (cfg80211_calculate_bitrate_ht and _vht's bases),
    MCS 0-9 at 20, 40 and 80 MHz, long guard interval. }
  StreamRates: array[0..2, 0..9] of Word = (
    (65, 130, 195, 260, 390, 520, 585, 650, 780, 867),
    (135, 270, 405, 540, 810, 1080, 1215, 1350, 1620, 1800),
    (293, 585, 878, 1170, 1755, 2340, 2633, 2925, 3510, 3900));
var
  Mcs, Streams: Integer;
begin
  if Rate < 12 then
    Exit(LegacyRates[Rate]);
  if (Rate >= $0C) and (Rate <= $2B) then
  begin
    { DESC_RATEMCS0..31: eight per stream, 20 or 40 MHz. }
    Mcs := (Rate - $0C) and 7;
    Streams := (Rate - $0C) shr 3 + 1;
    if Bandwidth > 1 then
      Bandwidth := 1;
  end
  else if (Rate >= $2C) and (Rate <= $53) then
  begin
    { DESC_RATEVHT1SS_MCS0..VHT4SS_MCS9. }
    Mcs := (Rate - $2C) mod 10;
    Streams := (Rate - $2C) div 10 + 1;
    if Bandwidth > 2 then
      Bandwidth := 2;
  end
  else
    Exit(0);
  Result := LongWord(StreamRates[Bandwidth, Mcs]) * LongWord(Streams);
  if ShortGi then
    Result := Result * 10 div 9;
end;

end.
