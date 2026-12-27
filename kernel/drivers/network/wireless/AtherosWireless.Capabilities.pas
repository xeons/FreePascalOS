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
  What ath10k offers: its HT and VHT capabilities (ath10k_get_ht_cap,
  ath10k_create_vht_cap) and the elements mac80211 makes of them,
  chan_to_phymode, and the WMM parameters given to ath10k_conf_tx
  (mac80211's _ieee80211_sta_wmm_params and ieee80211_set_wmm_default).
  No kernel units: the host tests use it.
}
unit AtherosWireless.Capabilities;

{$mode objfpc}
{$pointermath on}

interface

uses
  Wireless.Adapters,
  AtherosWireless.WmiConstants,
  AtherosWireless.WmiPeerCommands;

const
  { IEEE80211_HT_CAP_* and IEEE80211_VHT_CAP_*. }
  HtCapabilityLdpc = $0001;
  HtCapabilityWidth40 = $0002;
  HtCapabilitySmPowerSaveMask = $000C;
  HtCapabilitySmPowerSaveShift = 2;
  HtCapabilityGreenfield = $0010;
  HtCapabilityShortGuard20 = $0020;
  HtCapabilityShortGuard40 = $0040;
  HtCapabilityTransmitStbc = $0080;
  HtCapabilityReceiveStbcMask = $0300;
  HtCapabilityReceiveStbcShift = 8;
  HtCapabilityMaximumAmsdu = $0800;
  HtCapabilityDsssCck40 = $1000;
  HtCapabilityLsigTxop = $8000;
  { WLAN_HT_CAP_SM_PS_*. }
  SmPowerSaveStatic = 0;
  SmPowerSaveDynamic = 1;
  SmPowerSaveDisabled = 3;
  VhtMaximumMpduMask = $00000003;
  VhtChannelWidthMask = $0000000C;
  VhtChannelWidth160 = $00000004;
  VhtChannelWidth160And8080 = $00000008;
  VhtReceiveLdpc = $00000010;
  VhtShortGuard80 = $00000020;
  VhtShortGuard160 = $00000040;
  VhtTransmitStbc = $00000080;
  VhtReceiveStbcMask = $00000700;
  VhtSuBeamformer = $00000800;
  VhtSuBeamformee = $00001000;
  VhtBeamformeeStsShift = 13;
  VhtBeamformeeStsMask = $0000E000;
  VhtSoundingDimensionsShift = 16;
  VhtSoundingDimensionsMask = $00070000;
  VhtMuBeamformer = $00080000;
  VhtMuBeamformee = $00100000;
  VhtTxopPowerSave = $00200000;
  VhtHtcVht = $00400000;
  VhtAmpduExponentShift = 23;
  VhtAmpduExponentMask = $03800000;
  VhtLinkAdaptationMask = $0C000000;
  VhtReceiveAntennaPattern = $10000000;
  VhtTransmitAntennaPattern = $20000000;
  VhtMcsNotSupported = 3;
  VhtMcsZeroToNine = 2;
  { IEEE80211_HT_MAX_AMPDU_FACTOR. }
  HtMaximumAmpduFactor = 13;
  { mac80211's access categories. }
  AccessCategoryVoice = 0;
  AccessCategoryVideo = 1;
  AccessCategoryBestEffort = 2;
  AccessCategoryBackground = 3;
  { ATH10K_MAC_FIRST_OFDM_RATE_IDX. }
  FirstOfdmRateIndex = 4;

type
  { What ath10k advertises (the band's ht_cap and vht_cap). }
  TAtherosOwnCapabilities = record
    HtSupported: Boolean;
    HtCapabilities: Word;
    AmpduFactor: Byte;
    AmpduDensity: Byte;
    HtReceiveMask: array[0..9] of Byte;
    VhtSupported: Boolean;
    VhtCapabilities: LongWord;
    VhtMcsMap: Word;
    { The firmware's vht_cap_info (ar->vht_cap_info). }
    FirmwareVhtCapabilities: LongWord;
    { ATH10K_FW_FEATURE_MFP_SUPPORT. }
    ManagementProtection: Boolean;
  end;

{ ath10k_get_ht_cap and ath10k_create_vht_cap from the service ready
  event's capabilities, RfChains (num_rf_chains) and ChainMask. }
procedure BuildOwnCapabilities(HtInfo, VhtInfo, RfChains, ChainMask: LongWord; Mfp: Boolean;
  out Own: TAtherosOwnCapabilities);
{ The HT and VHT capability elements (identifier and length first) of
  Own, as mac80211 builds them for probe and association requests. }
procedure BuildCapabilityElements(const Own: TAtherosOwnCapabilities; HasVhtBand: Boolean;
  var Capabilities: TWirelessCapabilities);
{ chan_to_phymode: Band 2 or 5, Width in MHz (0: without HT). }
function ChannelPhyMode(Band, Width: LongWord; NoOfdm: Boolean): LongWord;
{ _ieee80211_sta_wmm_params: False when the elements have no usable
  WMM parameter element (mac80211 then keeps the defaults). Indexed by
  mac80211's access category. }
function ParseWmmParameters(Elements: PByte; ElementsLength: Integer;
  out Parameters: array of TWmiWmmAccessCategory): Boolean;
{ ieee80211_set_wmm_default for one access category. }
procedure DefaultWmmParameters(AccessCategory: Integer; EnableQos, Use11b: Boolean;
  out Parameters: TWmiWmmAccessCategory);

implementation

uses
  AtherosWireless.Bytes,
  Wireless.Definitions;

function ReadWord(Data: PByte): Word; inline;
begin
  Result := Data[0] or (Word(Data[1]) shl 8);
end;

function ReadLong(Data: PByte): LongWord; inline;
begin
  Result := Data[0] or (LongWord(Data[1]) shl 8) or (LongWord(Data[2]) shl 16) or (LongWord(Data[3]) shl 24);
end;

procedure PutWord(Data: PByte; Value: Word); inline;
begin
  Data[0] := Byte(Value);
  Data[1] := Byte(Value shr 8);
end;

procedure PutLong(Data: PByte; Value: LongWord); inline;
begin
  Data[0] := Byte(Value);
  Data[1] := Byte(Value shr 8);
  Data[2] := Byte(Value shr 16);
  Data[3] := Byte(Value shr 24);
end;

procedure BuildOwnCapabilities(HtInfo, VhtInfo, RfChains, ChainMask: LongWord; Mfp: Boolean;
  out Own: TAtherosOwnCapabilities);
var
  Index: Integer;
  Value: LongWord;
  Map: Word;
begin
  FillChar(Own, SizeOf(Own), 0);
  Own.FirmwareVhtCapabilities := VhtInfo;
  Own.ManagementProtection := Mfp;
  { ath10k_get_ht_cap. }
  if (HtInfo and WmiHtEnabled) <> 0 then
  begin
    Own.HtSupported := True;
    { IEEE80211_HT_MAX_AMPDU_64K, IEEE80211_HT_MPDU_DENSITY_8. }
    Own.AmpduFactor := 3;
    Own.AmpduDensity := 6;
    Own.HtCapabilities := HtCapabilityWidth40 or HtCapabilityDsssCck40 or
      (SmPowerSaveDisabled shl HtCapabilitySmPowerSaveShift);
    if (HtInfo and WmiHtHt20ShortGuard) <> 0 then
      Own.HtCapabilities := Own.HtCapabilities or HtCapabilityShortGuard20;
    if (HtInfo and WmiHtHt40ShortGuard) <> 0 then
      Own.HtCapabilities := Own.HtCapabilities or HtCapabilityShortGuard40;
    if (HtInfo and WmiHtDynamicSmps) <> 0 then
      { |= of the dynamic value over the disabled one, as ath10k does. }
      Own.HtCapabilities := Own.HtCapabilities or (SmPowerSaveDynamic shl HtCapabilitySmPowerSaveShift);
    if ((HtInfo and WmiHtTransmitStbc) <> 0) and (ChainMask > 1) then
      Own.HtCapabilities := Own.HtCapabilities or HtCapabilityTransmitStbc;
    if (HtInfo and WmiHtReceiveStbc) <> 0 then
    begin
      Value := (HtInfo and WmiHtReceiveStbc) shr WmiHtReceiveStbcShift;
      Own.HtCapabilities := Own.HtCapabilities or
        ((Value shl HtCapabilityReceiveStbcShift) and HtCapabilityReceiveStbcMask);
    end;
    if ((HtInfo and WmiHtLdpc) <> 0) or (((HtInfo and WmiHtReceiveLdpc) <> 0) and
      ((HtInfo and WmiHtTransmitLdpc) <> 0)) then
      Own.HtCapabilities := Own.HtCapabilities or HtCapabilityLdpc;
    if (HtInfo and WmiHtLsigTxopProtection) <> 0 then
      Own.HtCapabilities := Own.HtCapabilities or HtCapabilityLsigTxop;
    if (VhtInfo and WmiVhtMaximumMpduMask) <> 0 then
      Own.HtCapabilities := Own.HtCapabilities or HtCapabilityMaximumAmsdu;
    for Index := 0 to Integer(RfChains) - 1 do
      if (Index < 10) and ((ChainMask and (LongWord(1) shl Index)) <> 0) then
        Own.HtReceiveMask[Index] := $FF;
  end;
  { ath10k_create_vht_cap. }
  Own.VhtSupported := True;
  Own.VhtCapabilities := VhtInfo;
  if (VhtInfo and (VhtSuBeamformee or VhtMuBeamformee)) <> 0 then
  begin
    Value := (VhtInfo and VhtBeamformeeStsMask) shr VhtBeamformeeStsShift;
    if Value = 0 then
      Value := 3;
    Own.VhtCapabilities := Own.VhtCapabilities or ((Value shl VhtBeamformeeStsShift) and VhtBeamformeeStsMask);
  end;
  if (VhtInfo and (VhtSuBeamformer or VhtMuBeamformer)) <> 0 then
  begin
    Value := (VhtInfo and VhtSoundingDimensionsMask) shr VhtSoundingDimensionsShift;
    if Value = 0 then
      Value := 1;
    Own.VhtCapabilities := Own.VhtCapabilities or
      ((Value shl VhtSoundingDimensionsShift) and VhtSoundingDimensionsMask);
  end;
  Map := 0;
  for Index := 0 to 7 do
    if (LongWord(Index) < RfChains) and ((ChainMask and (LongWord(1) shl Index)) <> 0) then
      Map := Map or (VhtMcsZeroToNine shl (Index * 2))
    else
      Map := Map or (VhtMcsNotSupported shl (Index * 2));
  if ChainMask <= 1 then
    Own.VhtCapabilities := Own.VhtCapabilities and not VhtTransmitStbc;
  Own.VhtMcsMap := Map;
end;

procedure BuildCapabilityElements(const Own: TAtherosOwnCapabilities; HasVhtBand: Boolean;
  var Capabilities: TWirelessCapabilities);
var
  Element: PByte;
begin
  Capabilities.HtCapabilitiesLength := 0;
  Capabilities.VhtCapabilitiesLength := 0;
  if Own.HtSupported then
  begin
    Element := @Capabilities.HtCapabilities[0];
    FillChar(Element^, 28, 0);
    Element[0] := 45;
    Element[1] := 26;
    PutWord(Element + 2, Own.HtCapabilities);
    Element[4] := Own.AmpduFactor or (Own.AmpduDensity shl 2);
    Move(Own.HtReceiveMask[0], Element[5], 10);
    { IEEE80211_HT_MCS_TX_DEFINED. }
    Element[17] := $01;
    Capabilities.HtCapabilitiesLength := 28;
    Capabilities.Flags := Capabilities.Flags or CapabilityHighThroughput;
  end;
  if Own.VhtSupported and Own.HtSupported and HasVhtBand then
  begin
    Element := @Capabilities.VhtCapabilities[0];
    FillChar(Element^, 14, 0);
    Element[0] := 191;
    Element[1] := 12;
    PutLong(Element + 2, Own.VhtCapabilities);
    PutWord(Element + 6, Own.VhtMcsMap);
    PutWord(Element + 10, Own.VhtMcsMap);
    Capabilities.VhtCapabilitiesLength := 14;
    Capabilities.Flags := Capabilities.Flags or CapabilityVeryHighThroughput;
  end;
end;

function ChannelPhyMode(Band, Width: LongWord; NoOfdm: Boolean): LongWord;
begin
  Result := ModeUnknown;
  if Band = Band24Gigahertz then
    case Width of
      0:
        if NoOfdm then
          Result := Mode11B
        else
          Result := Mode11G;
      20: Result := Mode11NgHt20;
      40: Result := Mode11NgHt40;
    end
  else if Band = Band5Gigahertz then
    case Width of
      0: Result := Mode11A;
      20: Result := Mode11NaHt20;
      40: Result := Mode11NaHt40;
      80: Result := Mode11AcVht80;
      160: Result := Mode11AcVht160;
    end;
end;

function FindWmmElement(Elements: PByte; Length: Integer; out Body: PByte; out Size: Integer): Boolean;
var
  Offset, ElementSize: Integer;
  Data: PByte;
begin
  Body := nil;
  Size := 0;
  Result := False;
  Offset := 0;
  while (Elements <> nil) and (Offset + 2 <= Length) do
  begin
    ElementSize := Elements[Offset + 1];
    if Offset + 2 + ElementSize > Length then
      Exit;
    Data := @Elements[Offset + 2];
    { The WMM parameter element: 00:50:F2, type 2, subtype 1. }
    if (Elements[Offset] = 221) and (ElementSize >= 7) and (Data[0] = $00) and (Data[1] = $50) and
      (Data[2] = $F2) and (Data[3] = 2) and (Data[4] = 1) then
    begin
      Body := Data;
      Size := ElementSize;
      Exit(True);
    end;
    Inc(Offset, 2 + ElementSize);
  end;
end;

function ParseWmmParameters(Elements: PByte; ElementsLength: Integer;
  out Parameters: array of TWmiWmmAccessCategory): Boolean;
var
  Body, Position: PByte;
  Size, Left, Category, Index: Integer;
  Found: array[0..3] of Boolean;
begin
  Result := False;
  for Index := 0 to High(Parameters) do
    FillChar(Parameters[Index], SizeOf(TWmiWmmAccessCategory), 0);
  if (High(Parameters) < 3) or not FindWmmElement(Elements, ElementsLength, Body, Size) then
    Exit;
  if (Size < 8) or (Body[5] <> 1) then
    Exit;
  FillChar(Found, SizeOf(Found), 0);
  Position := Body + 8;
  Left := Size - 8;
  while Left >= 4 do
  begin
    case (Position[0] shr 5) and 3 of
      1: Category := AccessCategoryBackground;
      2: Category := AccessCategoryVideo;
      3: Category := AccessCategoryVoice;
    else
      Category := AccessCategoryBestEffort;
    end;
    Parameters[Category].Aifs := Position[0] and $0F;
    if Parameters[Category].Aifs < 2 then
      Parameters[Category].Aifs := 2;
    Parameters[Category].ContentionWindowMaximum := (LongWord(1) shl ((Position[1] and $F0) shr 4)) - 1;
    Parameters[Category].ContentionWindowMinimum := (LongWord(1) shl (Position[1] and $0F)) - 1;
    Parameters[Category].Txop := ReadWord(Position + 2);
    Parameters[Category].Acm := (Position[0] shr 4) and 1;
    if (Parameters[Category].ContentionWindowMinimum = 0) or
      (Parameters[Category].ContentionWindowMinimum > Parameters[Category].ContentionWindowMaximum) then
      Exit;
    Found[Category] := True;
    Inc(Position, 4);
    Dec(Left, 4);
  end;
  for Index := 0 to 3 do
    if not Found[Index] then
      Exit;
  Result := True;
end;

procedure DefaultWmmParameters(AccessCategory: Integer; EnableQos, Use11b: Boolean;
  out Parameters: TWmiWmmAccessCategory);
var
  Minimum, Maximum: LongWord;
begin
  FillChar(Parameters, SizeOf(Parameters), 0);
  Maximum := 1023;
  if Use11b then
    Minimum := 31
  else
    Minimum := 15;
  Parameters.ContentionWindowMaximum := Maximum;
  Parameters.ContentionWindowMinimum := Minimum;
  Parameters.Aifs := 2;
  if not EnableQos then
    Exit;
  case AccessCategory of
    AccessCategoryBackground:
      Parameters.Aifs := 7;
    AccessCategoryVideo:
      begin
        Parameters.ContentionWindowMaximum := Minimum;
        Parameters.ContentionWindowMinimum := (Minimum + 1) div 2 - 1;
        if Use11b then
          Parameters.Txop := 6016 div 32
        else
          Parameters.Txop := 3008 div 32;
      end;
    AccessCategoryVoice:
      begin
        Parameters.ContentionWindowMaximum := (Minimum + 1) div 2 - 1;
        Parameters.ContentionWindowMinimum := (Minimum + 1) div 4 - 1;
        if Use11b then
          Parameters.Txop := 3264 div 32
        else
          Parameters.Txop := 1504 div 32;
      end;
  else
    Parameters.Aifs := 3;
  end;
end;

end.
