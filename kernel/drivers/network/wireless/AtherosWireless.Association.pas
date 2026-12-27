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
  The station's peer as ath10k describes it to the firmware, from what
  the 802.11 layer settled with the access point: mac80211's view of
  the access point's HT and VHT capabilities (ieee80211_ht_cap_ie_to_
  sta_ht_cap, ieee80211_vht_cap_ie_to_sta_vht_cap, the receive streams
  of ieee80211_sta_nss_capability), then ath10k_peer_assoc_prepare
  (basic, crypto, rates, HT, phymode, VHT, QoS), chan_to_phymode, the
  SMPS state of ath10k_setup_peer_smps, the beamforming value of
  ath10k_mac_vif_recalc_txbf
  (the WMM parameters and our own capabilities are in
  AtherosWireless.Capabilities). No kernel units: the host tests use it.
}
unit AtherosWireless.Association;

{$mode objfpc}
{$pointermath on}

interface

uses
  Wireless.Adapters,
  AtherosWireless.Capabilities,
  AtherosWireless.WmiConstants,
  AtherosWireless.WmiCommands,
  AtherosWireless.WmiPeerCommands;

type
  { mac80211's ieee80211_sta_ht_cap and ieee80211_sta_vht_cap of the
    access point. }
  TAtherosPeerCapabilities = record
    HtSupported: Boolean;
    HtCapabilities: Word;
    AmpduFactor: Byte;
    AmpduDensity: Byte;
    HtReceiveMask: array[0..9] of Byte;
    VhtSupported: Boolean;
    VhtCapabilities: LongWord;
    VhtReceiveMcsMap: Word;
    VhtReceiveHighest: Word;
    VhtTransmitMcsMap: Word;
    VhtTransmitHighest: Word;
    ReceiveStreams: Integer;
  end;

  TAtherosPeerSettings = record
    Association: TWmiPeerAssociation;
    Peer: TAtherosPeerCapabilities;
    { ath10k_setup_peer_smps (only with HT). }
    HasSmps: Boolean;
    SmpsState: LongWord;
    { ath10k_mac_vif_recalc_txbf (only when the firmware beamforms). }
    HasBeamforming: Boolean;
    Beamforming: LongWord;
  end;

{ ath10k_peer_assoc_prepare and the values the association sets. }
procedure PreparePeerAssociation(const Own: TAtherosOwnCapabilities; const Association: TWirelessAssociation;
  VdevId: LongWord; out Settings: TAtherosPeerSettings);
implementation

uses
  AtherosWireless.Bytes,
  Wireless.Definitions,
  Wireless.Elements;

function ReadWord(Data: PByte): Word; inline;
begin
  Result := Data[0] or (Word(Data[1]) shl 8);
end;

function ReadLong(Data: PByte): LongWord; inline;
begin
  Result := Data[0] or (LongWord(Data[1]) shl 8) or (LongWord(Data[2]) shl 16) or (LongWord(Data[3]) shl 24);
end;

function FindIn(const Association: TWirelessAssociation; Identifier: Byte): PByte;
begin
  { mac80211 takes the capabilities from the association response. }
  Result := nil;
  if Association.ResponseElements <> nil then
    Result := FindElement(Association.ResponseElements, Association.ResponseElementsLength, Identifier, 0);
  if (Result = nil) and (Association.BssElements <> nil) then
    Result := FindElement(Association.BssElements, Association.BssElementsLength, Identifier, 0);
end;

{ ieee80211_ht_cap_ie_to_sta_ht_cap. }
procedure IntersectHt(const Own: TAtherosOwnCapabilities; Element: PByte; var Peer: TAtherosPeerCapabilities);
var
  Index: Integer;
  Body: PByte;
begin
  if (Element = nil) or (Element[1] < 26) or not Own.HtSupported then
    Exit;
  Body := Element + 2;
  Peer.HtSupported := True;
  Peer.HtCapabilities := ReadWord(Body) and (Own.HtCapabilities or not (HtCapabilityLdpc or HtCapabilityWidth40 or
    HtCapabilityGreenfield or HtCapabilityShortGuard20 or HtCapabilityShortGuard40 or HtCapabilityDsssCck40));
  if (Own.HtCapabilities and HtCapabilityTransmitStbc) = 0 then
    Peer.HtCapabilities := Peer.HtCapabilities and not HtCapabilityReceiveStbcMask;
  if (Own.HtCapabilities and HtCapabilityReceiveStbcMask) = 0 then
    Peer.HtCapabilities := Peer.HtCapabilities and not HtCapabilityTransmitStbc;
  Peer.AmpduFactor := Body[2] and 3;
  Peer.AmpduDensity := (Body[2] and $1C) shr 2;
  { Our TX parameters are TX_DEFINED alone: four streams compared, MCS
    32 only if both have it. }
  for Index := 0 to 3 do
    Peer.HtReceiveMask[Index] := Own.HtReceiveMask[Index] and Body[3 + Index];
  if (Own.HtReceiveMask[4] and Body[3 + 4] and 1) <> 0 then
    Peer.HtReceiveMask[4] := Peer.HtReceiveMask[4] or 1;
end;

{ ieee80211_vht_cap_ie_to_sta_vht_cap (Own's 5 GHz band has 80 MHz). }
procedure IntersectVht(const Own: TAtherosOwnCapabilities; Element: PByte; var Peer: TAtherosPeerCapabilities);
var
  Index: Integer;
  Information: LongWord;
  OwnReceive, OwnTransmit, PeerReceive, PeerTransmit: Word;
  ReceiveMap, TransmitMap: Word;
begin
  if not Peer.HtSupported or (Element = nil) or (Element[1] < 12) or not Own.VhtSupported then
    Exit;
  Information := ReadLong(Element + 2);
  Peer.VhtCapabilities := Information and (VhtReceiveLdpc or VhtTxopPowerSave or VhtHtcVht or VhtAmpduExponentMask or
    VhtLinkAdaptationMask or VhtReceiveAntennaPattern or VhtTransmitAntennaPattern);
  if (Information and VhtMaximumMpduMask) < (Own.VhtCapabilities and VhtMaximumMpduMask) then
    Peer.VhtCapabilities := Peer.VhtCapabilities or (Information and VhtMaximumMpduMask)
  else
    Peer.VhtCapabilities := Peer.VhtCapabilities or (Own.VhtCapabilities and VhtMaximumMpduMask);
  case Own.VhtCapabilities and VhtChannelWidthMask of
    VhtChannelWidth160: Peer.VhtCapabilities := Peer.VhtCapabilities or (Information and VhtChannelWidth160);
    VhtChannelWidth160And8080: Peer.VhtCapabilities := Peer.VhtCapabilities or (Information and VhtChannelWidthMask);
  end;
  Peer.VhtCapabilities := Peer.VhtCapabilities or (Information and Own.VhtCapabilities and
    (VhtShortGuard80 or VhtShortGuard160));
  if (Own.VhtCapabilities and VhtSuBeamformee) <> 0 then
    Peer.VhtCapabilities := Peer.VhtCapabilities or (Information and (VhtSuBeamformer or VhtSoundingDimensionsMask));
  if (Own.VhtCapabilities and VhtSuBeamformer) <> 0 then
    Peer.VhtCapabilities := Peer.VhtCapabilities or (Information and (VhtSuBeamformee or VhtBeamformeeStsMask));
  if (Own.VhtCapabilities and VhtMuBeamformer) <> 0 then
    Peer.VhtCapabilities := Peer.VhtCapabilities or (Information and VhtMuBeamformee);
  if (Own.VhtCapabilities and VhtMuBeamformee) <> 0 then
    Peer.VhtCapabilities := Peer.VhtCapabilities or (Information and VhtMuBeamformer);
  if (Own.VhtCapabilities and VhtTransmitStbc) <> 0 then
    Peer.VhtCapabilities := Peer.VhtCapabilities or (Information and VhtReceiveStbcMask);
  if (Own.VhtCapabilities and VhtReceiveStbcMask) <> 0 then
    Peer.VhtCapabilities := Peer.VhtCapabilities or (Information and VhtTransmitStbc);
  ReceiveMap := ReadWord(Element + 6);
  Peer.VhtReceiveHighest := ReadWord(Element + 8);
  TransmitMap := ReadWord(Element + 10);
  { No SUPPORTS_VHT_EXT_NSS_BW: bit 13 of tx_highest cleared. }
  Peer.VhtTransmitHighest := ReadWord(Element + 12) and not $2000;
  for Index := 0 to 7 do
  begin
    OwnReceive := (Own.VhtMcsMap shr (Index * 2)) and 3;
    OwnTransmit := OwnReceive;
    PeerReceive := (ReceiveMap shr (Index * 2)) and 3;
    PeerTransmit := (TransmitMap shr (Index * 2)) and 3;
    if PeerTransmit <> VhtMcsNotSupported then
      if OwnReceive = VhtMcsNotSupported then
        PeerTransmit := VhtMcsNotSupported
      else if OwnReceive < PeerTransmit then
        PeerTransmit := OwnReceive;
    if PeerReceive <> VhtMcsNotSupported then
      if OwnTransmit = VhtMcsNotSupported then
        PeerReceive := VhtMcsNotSupported
      else if OwnTransmit < PeerReceive then
        PeerReceive := OwnTransmit;
    ReceiveMap := (ReceiveMap and not (3 shl (Index * 2))) or (PeerReceive shl (Index * 2));
    TransmitMap := (TransmitMap and not (3 shl (Index * 2))) or (PeerTransmit shl (Index * 2));
  end;
  if ReceiveMap = $FFFF then
    Exit;
  Peer.VhtSupported := True;
  Peer.VhtReceiveMcsMap := ReceiveMap;
  Peer.VhtTransmitMcsMap := TransmitMap;
end;

{ ieee80211_sta_nss_capability (no HE or EHT here). }
function ReceiveStreams(const Peer: TAtherosPeerCapabilities): Integer;
var
  Index, Vht: Integer;
begin
  Result := 0;
  if Peer.HtSupported then
    for Index := 0 to 3 do
      if Peer.HtReceiveMask[Index] <> 0 then
        Inc(Result);
  Vht := 0;
  if Peer.VhtSupported then
    for Index := 7 downto 0 do
      if ((Peer.VhtReceiveMcsMap shr (Index * 2)) and 3) <> VhtMcsNotSupported then
      begin
        Vht := Index + 1;
        Break;
      end;
  if Vht > Result then
    Result := Vht;
  if Result < 1 then
    Result := 1;
end;

{ ath10k_parse_mpdudensity. }
function MpduDensity(Value: Byte): LongWord;
begin
  case Value of
    1, 2, 3: Result := 1;
    4: Result := 2;
    5: Result := 4;
    6: Result := 8;
    7: Result := 16;
  else
    Result := 0;
  end;
end;

{ ath10k_mac_bitrate_to_rate over the band's rates (500 kbit/s). }
function LegacyRate(Band: LongWord; Index: Integer): Byte;
const
  Rates24: array[0..11] of Byte = (2, 4, 11, 22, 12, 18, 24, 36, 48, 72, 96, 108);
  Rates5: array[0..7] of Byte = (12, 18, 24, 36, 48, 72, 96, 108);
begin
  if Band = Band24Gigahertz then
  begin
    Result := Rates24[Index];
    if Index < FirstOfdmRateIndex then
      Result := Result or $80;
  end
  else
    Result := Rates5[Index];
end;

procedure PreparePeerAssociation(const Own: TAtherosOwnCapabilities; const Association: TWirelessAssociation;
  VdevId: LongWord; out Settings: TAtherosPeerSettings);
var
  Arguments: ^TWmiPeerAssociation;
  Peer: ^TAtherosPeerCapabilities;
  Summary: TElementSummary;
  Index, RateCount, MaximumStreams, Count: Integer;
  Mask: LongWord;
  Stbc, VhtMpdu, Smps: LongWord;
  Width: LongWord;
begin
  FillChar(Settings, SizeOf(Settings), 0);
  Arguments := @Settings.Association;
  Peer := @Settings.Peer;
  Width := Association.ChannelWidth;
  if Association.UseHt then
    IntersectHt(Own, FindIn(Association, 45), Peer^);
  if Association.UseVht and (Association.Band = Band5Gigahertz) then
    IntersectVht(Own, FindIn(Association, 191), Peer^);
  Peer^.ReceiveStreams := ReceiveStreams(Peer^);
  { ath10k_peer_assoc_h_basic: a station's listen interval is 1. }
  Arguments^.Address := Association.Bssid;
  Arguments^.VdevId := VdevId;
  Arguments^.AssociationId := Association.AssociationId;
  Arguments^.Flags := PeerFlagAuthenticated;
  Arguments^.ListenInterval := 1;
  Arguments^.SpatialStreams := 1;
  Arguments^.Capabilities := Association.Capability;
  { ath10k_peer_assoc_h_crypto: from the BSS's RSN and WPA elements. }
  FillChar(Summary, SizeOf(Summary), 0);
  if Association.BssElements <> nil then
    ParseElements(Association.BssElements, Association.BssElementsLength, Summary);
  if Summary.HasRsn or Summary.HasWpa then
    Arguments^.Flags := Arguments^.Flags or PeerFlagNeedPtk4Way;
  if Summary.HasWpa then
    Arguments^.Flags := Arguments^.Flags or PeerFlagNeedGtk2Way;
  if Association.UseManagementProtection and Own.ManagementProtection then
    Arguments^.Flags := Arguments^.Flags or PeerFlagPmf;
  { ath10k_peer_assoc_h_rates. }
  if Association.Band = Band24Gigahertz then
    RateCount := 12
  else
    RateCount := 8;
  Mask := Association.SupportedRates;
  Arguments^.LegacyRateCount := 0;
  for Index := 0 to RateCount - 1 do
    if (Mask and (LongWord(1) shl Index)) <> 0 then
    begin
      Arguments^.LegacyRates[Arguments^.LegacyRateCount] := LegacyRate(Association.Band, Index);
      Inc(Arguments^.LegacyRateCount);
    end;
  { ath10k_peer_assoc_h_ht. }
  if Peer^.HtSupported then
  begin
    Arguments^.Flags := Arguments^.Flags or PeerFlagHt;
    Arguments^.MaximumMpdu := (LongWord(1) shl (HtMaximumAmpduFactor + Peer^.AmpduFactor)) - 1;
    Arguments^.MpduDensity := MpduDensity(Peer^.AmpduDensity);
    Arguments^.HtCapabilities := Peer^.HtCapabilities;
    Arguments^.RateCapabilities := Arguments^.RateCapabilities or RateCapabilityHt;
    if (Peer^.HtCapabilities and HtCapabilityLdpc) <> 0 then
      Arguments^.Flags := Arguments^.Flags or PeerFlagLdpc;
    if Width >= 40 then
    begin
      Arguments^.Flags := Arguments^.Flags or PeerFlag40Mhz;
      Arguments^.RateCapabilities := Arguments^.RateCapabilities or RateCapability40Mhz;
    end;
    if (Peer^.HtCapabilities and (HtCapabilityShortGuard20 or HtCapabilityShortGuard40)) <> 0 then
      Arguments^.RateCapabilities := Arguments^.RateCapabilities or RateCapabilityShortGuard;
    if (Peer^.HtCapabilities and HtCapabilityTransmitStbc) <> 0 then
    begin
      Arguments^.RateCapabilities := Arguments^.RateCapabilities or RateCapabilityTransmitStbc;
      Arguments^.Flags := Arguments^.Flags or PeerFlagStbc;
    end;
    if (Peer^.HtCapabilities and HtCapabilityReceiveStbcMask) <> 0 then
    begin
      Stbc := (Peer^.HtCapabilities and HtCapabilityReceiveStbcMask) shr HtCapabilityReceiveStbcShift;
      Arguments^.RateCapabilities := Arguments^.RateCapabilities or (Stbc shl RateCapabilityReceiveStbcShift);
      Arguments^.Flags := Arguments^.Flags or PeerFlagStbc;
    end;
    if (Peer^.HtReceiveMask[1] <> 0) and (Peer^.HtReceiveMask[2] <> 0) then
      Arguments^.RateCapabilities := Arguments^.RateCapabilities or RateCapabilityTripleStream
    else if Peer^.HtReceiveMask[1] <> 0 then
      Arguments^.RateCapabilities := Arguments^.RateCapabilities or RateCapabilityDualStream;
    Count := 0;
    MaximumStreams := 0;
    for Index := 0 to 77 do
      if (Peer^.HtReceiveMask[Index div 8] and (1 shl (Index mod 8))) <> 0 then
      begin
        MaximumStreams := Index div 8 + 1;
        if Count < MaximumRateSetEntries then
          Arguments^.HtRates[Count] := Index;
        Inc(Count);
      end;
    if Count = 0 then
    begin
      Arguments^.HtRateCount := 8;
      for Index := 0 to 7 do
        Arguments^.HtRates[Index] := Index;
    end
    else
    begin
      Arguments^.HtRateCount := Count;
      if Peer^.ReceiveStreams < MaximumStreams then
        Arguments^.SpatialStreams := Peer^.ReceiveStreams
      else
        Arguments^.SpatialStreams := MaximumStreams;
    end;
  end;
  { ath10k_peer_assoc_h_phymode (sta bandwidth: the channel's width). }
  if Association.Band = Band24Gigahertz then
  begin
    if Peer^.VhtSupported then
      if Width = 40 then
        Arguments^.PhyMode := Mode11AcVht40
      else
        Arguments^.PhyMode := Mode11AcVht20
    else if Peer^.HtSupported then
      if Width = 40 then
        Arguments^.PhyMode := Mode11NgHt40
      else
        Arguments^.PhyMode := Mode11NgHt20
    else if (Association.SupportedRates shr FirstOfdmRateIndex) <> 0 then
      Arguments^.PhyMode := Mode11G
    else
      Arguments^.PhyMode := Mode11B;
  end
  else if Association.Band = Band5Gigahertz then
  begin
    if Peer^.VhtSupported then
      case Width of
        160: Arguments^.PhyMode := Mode11AcVht160;
        80: Arguments^.PhyMode := Mode11AcVht80;
        40: Arguments^.PhyMode := Mode11AcVht40;
        20: Arguments^.PhyMode := Mode11AcVht20;
      else
        Arguments^.PhyMode := ModeUnknown;
      end
    else if Peer^.HtSupported then
      if Width >= 40 then
        Arguments^.PhyMode := Mode11NaHt40
      else
        Arguments^.PhyMode := Mode11NaHt20
    else
      Arguments^.PhyMode := Mode11A;
  end
  else
    Arguments^.PhyMode := ModeUnknown;
  { ath10k_peer_assoc_h_vht (the default masks change nothing). }
  if Peer^.VhtSupported then
  begin
    Arguments^.Flags := Arguments^.Flags or PeerFlagVht;
    Arguments^.VhtCapabilities := Peer^.VhtCapabilities;
    VhtMpdu := (Peer^.VhtCapabilities and VhtAmpduExponentMask) shr VhtAmpduExponentShift;
    if (LongWord(1) shl (HtMaximumAmpduFactor + VhtMpdu)) - 1 > Arguments^.MaximumMpdu then
      Arguments^.MaximumMpdu := (LongWord(1) shl (HtMaximumAmpduFactor + VhtMpdu)) - 1;
    if Width = 80 then
      Arguments^.Flags := Arguments^.Flags or PeerFlag80Mhz;
    if Width = 160 then
      Arguments^.Flags := Arguments^.Flags or PeerFlag160Mhz;
    MaximumStreams := 0;
    for Index := 0 to 7 do
      if ((Peer^.VhtReceiveMcsMap shr (2 * Index)) and 3) <> VhtMcsNotSupported then
        MaximumStreams := Index + 1;
    if Peer^.ReceiveStreams < MaximumStreams then
      Arguments^.SpatialStreams := Peer^.ReceiveStreams
    else
      Arguments^.SpatialStreams := MaximumStreams;
    Arguments^.VhtReceiveMaximumRate := Peer^.VhtReceiveHighest;
    Arguments^.VhtReceiveMcsSet := Peer^.VhtReceiveMcsMap;
    Arguments^.VhtTransmitMaximumRate := Peer^.VhtTransmitHighest;
    Arguments^.VhtTransmitMcsSet := Peer^.VhtTransmitMcsMap;
  end;
  { ath10k_peer_assoc_h_qos for a station. }
  if Association.UseQos then
    Arguments^.Flags := Arguments^.Flags or PeerFlagQos;
  { ath10k_setup_peer_smps and ath10k_smps_map. }
  if Peer^.HtSupported then
  begin
    Settings.HasSmps := True;
    Smps := (Peer^.HtCapabilities and HtCapabilitySmPowerSaveMask) shr HtCapabilitySmPowerSaveShift;
    case Smps of
      SmPowerSaveStatic: Settings.SmpsState := PeerSmpsStatic;
      SmPowerSaveDynamic: Settings.SmpsState := PeerSmpsDynamic;
    else
      Settings.SmpsState := PeerSmpsNone;
    end;
  end;
  { ath10k_mac_vif_recalc_txbf (TLV: after association). }
  if (Own.FirmwareVhtCapabilities and (VhtSuBeamformee or VhtMuBeamformee or VhtSuBeamformer or
    VhtMuBeamformer)) <> 0 then
  begin
    Settings.HasBeamforming := True;
    Mask := 0;
    if (Own.FirmwareVhtCapabilities and (VhtSuBeamformee or VhtMuBeamformee)) <> 0 then
    begin
      if (Peer^.VhtCapabilities and VhtSuBeamformer) <> 0 then
        Mask := Mask or TransmitBeamformingSuBeamformee;
      if (Peer^.VhtCapabilities and VhtMuBeamformer) <> 0 then
        Mask := Mask or TransmitBeamformingMuBeamformee;
    end;
    if (Own.FirmwareVhtCapabilities and (VhtSuBeamformer or VhtMuBeamformer)) <> 0 then
    begin
      if (Peer^.VhtCapabilities and VhtSuBeamformee) <> 0 then
        Mask := Mask or TransmitBeamformingSuBeamformer;
      if (Peer^.VhtCapabilities and VhtMuBeamformee) <> 0 then
        Mask := Mask or TransmitBeamformingMuBeamformer;
    end;
    if (Mask and TransmitBeamformingMuBeamformee) <> 0 then
      Mask := Mask or TransmitBeamformingSuBeamformee;
    if (Mask and TransmitBeamformingMuBeamformer) <> 0 then
      Mask := Mask or TransmitBeamformingSuBeamformer;
    Settings.Beamforming := Mask;
  end;
end;

end.
