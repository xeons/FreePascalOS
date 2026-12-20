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
  The access point as mac80211 keeps it once associated (link_sta and
  bss_conf), from its elements: what iwlmvm programs the firmware from.
  The capabilities are intersected with ours as mac80211 does
  (ht.c ieee80211_ht_cap_ie_to_sta_ht_cap, vht.c
  ieee80211_vht_cap_ie_to_sta_vht_cap and ieee80211_sta_init_nss, he.c
  ieee80211_he_cap_ie_to_sta_he_cap), "ours" being what iwlwifi's NVM
  parsing gives an AX210-family station (iwl-nvm-parse.c). The BSS
  parameters follow mlme.c: ERP (ieee80211_handle_bss_capability), the
  HT operation mode, the WMM parameters (_ieee80211_sta_wmm_params, the
  defaults of util.c ieee80211_set_wmm_default), MU EDCA, the HE
  operation, UORA, protected TWT (RSNX) and the operating mode
  notification. Each element is taken from the association response,
  else from the beacon or probe response. Pure.
}
unit IntelWireless.PeerCapabilities;

{$mode objfpc}

interface

const
  { Element ids, and the extension ids under 255. }
  ElementErp = 42;
  ElementHtCapabilities = 45;
  ElementHtOperation = 61;
  ElementVhtCapabilities = 191;
  ElementOperatingModeNotification = 199;
  ElementVendor = 221;
  ElementRsnExtension = 244;
  ElementExtension = 255;
  ExtensionHeCapabilities = 35;
  ExtensionHeOperation = 36;
  ExtensionUora = 37;
  ExtensionMuEdca = 29;

  { HT capability information bits. }
  HtCapLdpc = $0001;
  HtCapWidth40 = $0002;
  HtCapGreenfield = $0010;
  HtCapShortGi20 = $0020;
  HtCapShortGi40 = $0040;
  HtCapTxStbc = $0080;
  HtCapRxStbc = $0300;
  HtCapMaxAmsdu = $0800;
  HtCapDsssCck40 = $1000;
  { VHT capability information bits. }
  VhtCapMaxMpduMask = $00000003;
  VhtCapWidthMask = $0000000C;
  VhtCapRxLdpc = $00000010;
  VhtCapShortGi80 = $00000020;
  VhtCapShortGi160 = $00000040;
  VhtCapTxStbc = $00000080;
  VhtCapRxStbcMask = $00000700;
  VhtCapMaxAmpduShift = 23;
  VhtCapMaxAmpduMask = $03800000;
  VhtCapExtNssMask = $C0000000;
  { HE PHY capability bits (byte, bit). }
  HePhy0Width40In24 = $02;
  HePhy0Width80In5 = $04;
  HePhy0Width160In5 = $08;
  HePhy0Width80Plus80 = $10;
  HePhy6PpePresent = $80;

  { mac80211's ACs in the firmware's order (iwl_mvm_mac80211_ac_to_ucode_ac). }
  AcBackground = 0;
  AcBestEffort = 1;
  AcVideo = 2;
  AcVoice = 3;

type
  { Our radio: the band and the antennas. }
  TOwnRadio = record
    TwoGigahertz: Boolean;
    SixGigahertz: Boolean;
    TxChains: Byte;
    RxChains: Byte;
  end;

  { An AC's EDCA (ieee80211_tx_queue_params): the TXOP in 32 us units. }
  TEdcaParameters = record
    CwMin: Word;
    CwMax: Word;
    Aifsn: Byte;
    Txop: Word;
  end;

  { An AC's MU EDCA record (ieee80211_he_mu_edca_param_ac_rec). }
  TMuEdcaRecord = record
    Aifsn: Byte;
    EcwMinMax: Byte;
    Timer: Byte;
  end;

  TPeerCapabilities = record
    { link_sta: the capabilities, intersected with ours. }
    HtSupported: Boolean;
    HtCapability: Word;
    AmpduFactor: Byte;
    AmpduDensity: Byte;
    HtRxMask: array[0..3] of Byte;
    VhtSupported: Boolean;
    VhtCapability: LongWord;
    VhtRxMcsMap: Word;
    HeSupported: Boolean;
    HeMac: array[0..5] of Byte;
    HePhy: array[0..10] of Byte;
    HeRxMcs80: Word;
    HeTxMcs80: Word;
    HeRxMcs160: Word;
    HeTxMcs160: Word;
    HePpe: array[0..24] of Byte;
    RxNss: Byte;
    { The width the station receives at (link_sta->bandwidth), MHz. }
    Bandwidth: Word;
    { sta->wme: the response has the WMM parameters. }
    Wme: Boolean;
    { bss_conf. }
    Qos: Boolean;
    Edca: array[0..3] of TEdcaParameters;
    MuEdca: Boolean;
    MuEdcaRecords: array[0..3] of TMuEdcaRecord;
    UseCtsProtection: Boolean;
    ShortPreamble: Boolean;
    ShortSlot: Boolean;
    HtOperationMode: Word;
    HeOperationParameters: LongWord;
    UoraPresent: Boolean;
    UoraOcwRange: Byte;
    ProtectedTwt: Boolean;
  end;
  PPeerCapabilities = ^TPeerCapabilities;

  { What the stack decided and what the elements are. }
  TPeerSource = record
    Response: PByte;
    ResponseLength: Integer;
    Bss: PByte;
    BssLength: Integer;
    UseHt: Boolean;
    UseVht: Boolean;
    UseHe: Boolean;
    { The operating width (MHz) and the capability field. }
    ChannelWidth: Word;
    Capability: Word;
    { The AP has a rate above 11 Mbps (mac80211's operating_11g_mode,
      2.4 GHz). }
    HasOfdmRates: Boolean;
  end;

{ Our capabilities as iwlwifi builds them for a station. }
function OwnHtCapability(const Own: TOwnRadio): Word;
function OwnHtRxMask(const Own: TOwnRadio; Index: Integer): Byte;
function OwnVhtMcsMap(const Own: TOwnRadio): Word;
function OwnHeMcsMap(const Own: TOwnRadio): Word;
function OwnHe160(const Own: TOwnRadio): Boolean;
function AntennaCount(Chains: Byte): Integer;

{ The EDCA of ieee80211_set_wmm_default: QoS or not, 802.11b or not. }
procedure DefaultEdca(Qos, Use11b: Boolean; out Edca: array of TEdcaParameters);

{ An element's body: Id, or ElementExtension with ExtensionId (the body
  then starts after it). }
function FindElement(Elements: PByte; Length: Integer; Id: Byte; ExtensionId: Integer; out Body: PByte;
  out Size: Integer): Boolean;
function FindWmmParameters(Elements: PByte; Length: Integer; out Body: PByte; out Size: Integer): Boolean;

procedure ParsePeerCapabilities(const Source: TPeerSource; const Own: TOwnRadio; out Peer: TPeerCapabilities);

implementation

uses
  IntelWireless.Bytes;

function AntennaCount(Chains: Byte): Integer;
begin
  Result := Ord((Chains and 1) <> 0) + Ord((Chains and 2) <> 0) + Ord((Chains and 4) <> 0);
end;

function OwnHtCapability(const Own: TOwnRadio): Word;
begin
  { iwl_init_ht_hw_capab: SGI 20/40, DSSS/CCK 40, max A-MSDU, SMPS
    disabled, RX STBC one stream, LDPC, TX STBC with two antennas,
    40 MHz. }
  Result := HtCapShortGi20 or HtCapShortGi40 or HtCapDsssCck40 or HtCapMaxAmsdu or $000C or $0100 or HtCapLdpc or
    HtCapWidth40;
  if AntennaCount(Own.TxChains) > 1 then
    Result := Result or HtCapTxStbc;
end;

function OwnHtRxMask(const Own: TOwnRadio; Index: Integer): Byte;
begin
  Result := 0;
  if Index < AntennaCount(Own.RxChains) then
    Result := $FF;
end;

function OwnVhtMcsMap(const Own: TOwnRadio): Word;
begin
  { MCS 0-9 for each receive antenna, the rest not supported; the TX
    map is the same (iwl_init_vht_hw_capab). }
  if AntennaCount(Own.RxChains) >= 2 then
    Result := $FFFA
  else
    Result := $FFFE;
end;

function OwnHeMcsMap(const Own: TOwnRadio): Word;
begin
  { 0xfffa, or one stream when the chains are not A and B
    (iwl_nvm_fixup_sband_iftd). }
  if (Own.TxChains and Own.RxChains and 3) = 3 then
    Result := $FFFA
  else
    Result := $FFFE;
end;

function OwnHe160(const Own: TOwnRadio): Boolean;
begin
  Result := not Own.TwoGigahertz;
end;

procedure DefaultEdca(Qos, Use11b: Boolean; out Edca: array of TEdcaParameters);
var
  Index: Integer;
  CwMin: Word;
begin
  if Use11b then
    CwMin := 31
  else
    CwMin := 15;
  for Index := 0 to High(Edca) do
  begin
    Edca[Index].CwMin := CwMin;
    Edca[Index].CwMax := 1023;
    Edca[Index].Aifsn := 2;
    Edca[Index].Txop := 0;
  end;
  if not Qos or (High(Edca) < AcVoice) then
    Exit;
  Edca[AcBackground].Aifsn := 7;
  Edca[AcBestEffort].Aifsn := 3;
  Edca[AcVideo].CwMax := CwMin;
  Edca[AcVideo].CwMin := (CwMin + 1) div 2 - 1;
  Edca[AcVoice].CwMax := (CwMin + 1) div 2 - 1;
  Edca[AcVoice].CwMin := (CwMin + 1) div 4 - 1;
  if Use11b then
  begin
    Edca[AcVideo].Txop := 6016 div 32;
    Edca[AcVoice].Txop := 3264 div 32;
  end
  else
  begin
    Edca[AcVideo].Txop := 3008 div 32;
    Edca[AcVoice].Txop := 1504 div 32;
  end;
end;

function FindElement(Elements: PByte; Length: Integer; Id: Byte; ExtensionId: Integer; out Body: PByte;
  out Size: Integer): Boolean;
var
  Offset, ElementSize: Integer;
begin
  Body := nil;
  Size := 0;
  Result := False;
  if Elements = nil then
    Exit;
  Offset := 0;
  while Offset + 2 <= Length do
  begin
    ElementSize := Elements[Offset + 1];
    if Offset + 2 + ElementSize > Length then
      Exit;
    if Elements[Offset] = Id then
    begin
      if ExtensionId < 0 then
      begin
        Body := @Elements[Offset + 2];
        Size := ElementSize;
        Exit(True);
      end;
      if (ElementSize >= 1) and (Elements[Offset + 2] = ExtensionId) then
      begin
        Body := @Elements[Offset + 3];
        Size := ElementSize - 1;
        Exit(True);
      end;
    end;
    Inc(Offset, 2 + ElementSize);
  end;
end;

function FindWmmParameters(Elements: PByte; Length: Integer; out Body: PByte; out Size: Integer): Boolean;
var
  Offset, ElementSize: Integer;
  Data: PByte;
begin
  Body := nil;
  Size := 0;
  Result := False;
  if Elements = nil then
    Exit;
  Offset := 0;
  while Offset + 2 <= Length do
  begin
    ElementSize := Elements[Offset + 1];
    if Offset + 2 + ElementSize > Length then
      Exit;
    Data := @Elements[Offset + 2];
    { The WMM Parameter element: OUI 00:50:F2, type 2, subtype 1. }
    if (Elements[Offset] = ElementVendor) and (ElementSize >= 7) and (Data[0] = $00) and (Data[1] = $50) and
      (Data[2] = $F2) and (Data[3] = 2) and (Data[4] = 1) then
    begin
      Body := Data;
      Size := ElementSize;
      Exit(True);
    end;
    Inc(Offset, 2 + ElementSize);
  end;
end;

{ From the response, else from the beacon. }
function FindEither(const Source: TPeerSource; Id: Byte; ExtensionId: Integer; out Body: PByte;
  out Size: Integer): Boolean;
begin
  Result := FindElement(Source.Response, Source.ResponseLength, Id, ExtensionId, Body, Size) or
    FindElement(Source.Bss, Source.BssLength, Id, ExtensionId, Body, Size);
end;

function ReadWord(Data: PByte): Word;
begin
  Result := Data[0] or (Word(Data[1]) shl 8);
end;

function ReadLong(Data: PByte): LongWord;
begin
  Result := Data[0] or (LongWord(Data[1]) shl 8) or (LongWord(Data[2]) shl 16) or (LongWord(Data[3]) shl 24);
end;

{ ieee80211_he_mcs_intersection (and the VHT one) for one pair: the peer's RX map
  limited by our TX map (the peer's TX by our RX the same way). }
function LimitMcsMap(PeerMap, OwnMap: Word): Word;
var
  Stream: Integer;
  Peer, Ours: Word;
begin
  Result := 0;
  for Stream := 0 to 7 do
  begin
    Peer := (PeerMap shr (Stream * 2)) and 3;
    Ours := (OwnMap shr (Stream * 2)) and 3;
    if Peer <> 3 then
    begin
      if Ours = 3 then
        Peer := 3
      else if Ours < Peer then
        Peer := Ours;
    end;
    Result := Result or (Peer shl (Stream * 2));
  end;
end;

function HighestStream(Map: Word): Integer;
var
  Stream: Integer;
begin
  Result := 0;
  for Stream := 7 downto 0 do
    if ((Map shr (Stream * 2)) and 3) <> 3 then
      Exit(Stream + 1);
end;

function PopCount(Value: Byte): Integer;
begin
  Result := 0;
  while Value <> 0 do
  begin
    Inc(Result, Value and 1);
    Value := Value shr 1;
  end;
end;

procedure ParseHt(const Source: TPeerSource; const Own: TOwnRadio; var Peer: TPeerCapabilities);
var
  Body: PByte;
  Size, Index: Integer;
  OwnCap: Word;
begin
  if not Source.UseHt or Own.SixGigahertz then
    Exit;
  if not FindEither(Source, ElementHtCapabilities, -1, Body, Size) or (Size < 26) then
    Exit;
  OwnCap := OwnHtCapability(Own);
  Peer.HtSupported := True;
  Peer.HtCapability := ReadWord(Body) and (OwnCap or not (HtCapLdpc or HtCapWidth40 or HtCapGreenfield or
    HtCapShortGi20 or HtCapShortGi40 or HtCapDsssCck40));
  if (OwnCap and HtCapTxStbc) = 0 then
    Peer.HtCapability := Peer.HtCapability and not HtCapRxStbc;
  if (OwnCap and HtCapRxStbc) = 0 then
    Peer.HtCapability := Peer.HtCapability and not HtCapTxStbc;
  Peer.AmpduFactor := Body[2] and 3;
  Peer.AmpduDensity := (Body[2] shr 2) and 7;
  { Our TX MCS set is "defined" and equal to the RX one: four streams. }
  for Index := 0 to 3 do
    Peer.HtRxMask[Index] := OwnHtRxMask(Own, Index) and Body[3 + Index];
end;

procedure ParseVht(const Source: TPeerSource; const Own: TOwnRadio; var Peer: TPeerCapabilities);
var
  Body: PByte;
  Size: Integer;
  Info, OwnCap: LongWord;
begin
  { iwlwifi has VHT on 5 GHz only. }
  if not Source.UseVht or not Peer.HtSupported or Own.TwoGigahertz or Own.SixGigahertz then
    Exit;
  if not FindEither(Source, ElementVhtCapabilities, -1, Body, Size) or (Size < 12) then
    Exit;
  { iwl_init_vht_hw_capab: 11454, 160 MHz, RX LDPC, SGI 80 and 160, TX
    STBC with two antennas, RX STBC 1, SU beamformee, A-MPDU 1M. }
  OwnCap := $2 or $4 or VhtCapRxLdpc or VhtCapShortGi80 or VhtCapShortGi160 or $100 or $1000 or (7 shl 23);
  if AntennaCount(Own.TxChains) > 1 then
    OwnCap := OwnCap or VhtCapTxStbc;
  Info := ReadLong(Body);
  Peer.VhtSupported := True;
  Peer.VhtCapability := Info and (VhtCapRxLdpc or $00200000 or $00400000 or VhtCapMaxAmpduMask or $0C000000 or
    $30000000);
  if (Info and VhtCapMaxMpduMask) < (OwnCap and VhtCapMaxMpduMask) then
    Peer.VhtCapability := Peer.VhtCapability or (Info and VhtCapMaxMpduMask)
  else
    Peer.VhtCapability := Peer.VhtCapability or (OwnCap and VhtCapMaxMpduMask);
  { Our width is "160": the peer's 160 bit stays. }
  Peer.VhtCapability := Peer.VhtCapability or (Info and $4);
  Peer.VhtCapability := Peer.VhtCapability or (Info and OwnCap and (VhtCapShortGi80 or VhtCapShortGi160));
  { SU beamformee: the peer's beamformer bit and sounding dimensions. }
  Peer.VhtCapability := Peer.VhtCapability or (Info and ($800 or $70000));
  if (OwnCap and VhtCapTxStbc) <> 0 then
    Peer.VhtCapability := Peer.VhtCapability or (Info and VhtCapRxStbcMask);
  Peer.VhtCapability := Peer.VhtCapability or (Info and VhtCapTxStbc);
  { iwlwifi sets SUPPORTS_VHT_EXT_NSS_BW: the extended NSS stays. }
  Peer.VhtCapability := Peer.VhtCapability or (Info and VhtCapExtNssMask);
  Peer.VhtRxMcsMap := LimitMcsMap(ReadWord(Body + 4), OwnVhtMcsMap(Own));
  if Peer.VhtRxMcsMap = $FFFF then
  begin
    Peer.VhtSupported := False;
    Peer.VhtCapability := 0;
    Peer.VhtRxMcsMap := 0;
  end;
end;

procedure ParseHe(const Source: TPeerSource; const Own: TOwnRadio; var Peer: TPeerCapabilities);
var
  Body: PByte;
  Size, McsSize, PpeSize, Bits: Integer;
  OwnMap: Word;
  Peer160: Boolean;
begin
  if not Source.UseHe then
    Exit;
  if not FindEither(Source, ElementExtension, ExtensionHeCapabilities, Body, Size) or (Size < 17 + 4) then
    Exit;
  McsSize := 4;
  if (Body[6] and HePhy0Width160In5) <> 0 then
    Inc(McsSize, 4);
  if (Body[6] and HePhy0Width80Plus80) <> 0 then
    Inc(McsSize, 4);
  PpeSize := 0;
  if (Body[6 + 6] and HePhy6PpePresent) <> 0 then
  begin
    if Size < 17 + McsSize + 1 then
      Exit;
    Bits := PopCount(Body[17 + McsSize] and $78) * (1 + (Body[17 + McsSize] and 7)) * 6 + 7;
    PpeSize := (Bits + 7) div 8;
  end;
  if Size < 17 + McsSize + PpeSize then
    Exit;
  Peer.HeSupported := True;
  Move(Body[0], Peer.HeMac[0], 6);
  Move(Body[6], Peer.HePhy[0], 11);
  Peer.HeRxMcs80 := ReadWord(Body + 17);
  Peer.HeTxMcs80 := ReadWord(Body + 19);
  if McsSize >= 8 then
  begin
    Peer.HeRxMcs160 := ReadWord(Body + 21);
    Peer.HeTxMcs160 := ReadWord(Body + 23);
  end;
  if (PpeSize > 0) and (PpeSize <= Length(Peer.HePpe)) then
    Move(Body[17 + McsSize], Peer.HePpe[0], PpeSize);
  OwnMap := OwnHeMcsMap(Own);
  Peer.HeRxMcs80 := LimitMcsMap(Peer.HeRxMcs80, OwnMap);
  Peer.HeTxMcs80 := LimitMcsMap(Peer.HeTxMcs80, OwnMap);
  Peer160 := (Peer.HePhy[0] and HePhy0Width160In5) <> 0;
  if Peer160 and OwnHe160(Own) then
  begin
    Peer.HeRxMcs160 := LimitMcsMap(Peer.HeRxMcs160, OwnMap);
    Peer.HeTxMcs160 := LimitMcsMap(Peer.HeTxMcs160, OwnMap);
  end
  else if Peer160 then
  begin
    Peer.HeRxMcs160 := $FFFF;
    Peer.HeTxMcs160 := $FFFF;
    Peer.HePhy[0] := Peer.HePhy[0] and not HePhy0Width160In5;
  end;
end;

{ ieee80211_sta_init_nss, then the operating mode notification. }
procedure ComputeNss(const Source: TPeerSource; var Peer: TPeerCapabilities);
var
  HtNss, VhtNss, HeNss, Rx80, Rx160, Index: Integer;
  Body: PByte;
  Size: Integer;
  Nss: Integer;
begin
  HtNss := 0;
  VhtNss := 0;
  HeNss := 0;
  if Peer.HeSupported then
  begin
    Rx80 := HighestStream(Peer.HeRxMcs80);
    Rx160 := HighestStream(Peer.HeRxMcs160);
    if (Peer.HePhy[0] and HePhy0Width160In5) <> 0 then
    begin
      if Rx160 < Rx80 then
        HeNss := Rx160
      else
        HeNss := Rx80;
    end
    else
      HeNss := Rx80;
  end;
  if Peer.HtSupported then
    for Index := 0 to 3 do
      if Peer.HtRxMask[Index] <> 0 then
        Inc(HtNss);
  if Peer.VhtSupported then
    VhtNss := HighestStream(Peer.VhtRxMcsMap);
  Nss := HtNss;
  if VhtNss > Nss then
    Nss := VhtNss;
  if HeNss > Nss then
    Nss := HeNss;
  if Nss < 1 then
    Nss := 1;
  Peer.RxNss := Nss;
  if FindElement(Source.Response, Source.ResponseLength, ElementOperatingModeNotification, -1, Body, Size) and
    (Size >= 1) and ((Body[0] and $80) = 0) then
    Peer.RxNss := ((Body[0] shr 4) and 7) + 1;
end;

{ ieee80211_sta_cap_rx_bw within the operating width. }
procedure ComputeBandwidth(const Source: TPeerSource; const Own: TOwnRadio; var Peer: TPeerCapabilities);
var
  Capable: Word;
begin
  Capable := 20;
  if Peer.HeSupported then
  begin
    if Own.TwoGigahertz then
    begin
      if (Peer.HePhy[0] and HePhy0Width40In24) <> 0 then
        Capable := 40;
    end
    else if (Peer.HePhy[0] and HePhy0Width160In5) <> 0 then
      Capable := 160
    else if (Peer.HePhy[0] and HePhy0Width80In5) <> 0 then
      Capable := 80;
  end
  else if Peer.VhtSupported then
  begin
    if ((Peer.VhtCapability and VhtCapWidthMask) <> 0) or ((Peer.VhtCapability and VhtCapExtNssMask) <> 0) then
      Capable := 160
    else
      Capable := 80;
  end
  else if Peer.HtSupported and ((Peer.HtCapability and HtCapWidth40) <> 0) then
    Capable := 40;
  if Source.ChannelWidth < Capable then
    Peer.Bandwidth := Source.ChannelWidth
  else
    Peer.Bandwidth := Capable;
  if Peer.Bandwidth < 20 then
    Peer.Bandwidth := 20;
end;

{ _ieee80211_sta_wmm_params; False keeps the defaults. }
function ParseWmm(Body: PByte; Size: Integer; MuEdca: PByte; MuEdcaSize: Integer;
  var Peer: TPeerCapabilities): Boolean;
var
  Offset, Aci, Ac: Integer;
  Found: array[0..3] of Boolean;
  Edca: array[0..3] of TEdcaParameters;
  Records: array[0..3] of TMuEdcaRecord;
  Ecw: Byte;
begin
  Result := False;
  if (Body = nil) or (Size < 8) or (Body[5] <> 1) then
    Exit;
  FillChar(Found, SizeOf(Found), 0);
  FillChar(Edca, SizeOf(Edca), 0);
  FillChar(Records, SizeOf(Records), 0);
  Offset := 8;
  while Offset + 4 <= Size do
  begin
    Aci := (Body[Offset] shr 5) and 3;
    case Aci of
      1: Ac := AcBackground;
      2: Ac := AcVideo;
      3: Ac := AcVoice;
    else
      Ac := AcBestEffort;
    end;
    Edca[Ac].Aifsn := Body[Offset] and $0F;
    if Edca[Ac].Aifsn < 2 then
      Edca[Ac].Aifsn := 2;
    Ecw := Body[Offset + 1];
    Edca[Ac].CwMax := (Word(1) shl (Ecw shr 4)) - 1;
    Edca[Ac].CwMin := (Word(1) shl (Ecw and $0F)) - 1;
    Edca[Ac].Txop := ReadWord(Body + Offset + 2);
    if (Edca[Ac].CwMin = 0) or (Edca[Ac].CwMin > Edca[Ac].CwMax) then
      Exit;
    Found[Ac] := True;
    Inc(Offset, 4);
  end;
  for Ac := 0 to 3 do
    if not Found[Ac] then
      Exit;
  { MU EDCA records: BE, BK, VI, VO after the QoS info byte. }
  if (MuEdca <> nil) and (MuEdcaSize >= 13) then
  begin
    Records[AcBestEffort].Aifsn := MuEdca[1];
    Records[AcBestEffort].EcwMinMax := MuEdca[2];
    Records[AcBestEffort].Timer := MuEdca[3];
    Records[AcBackground].Aifsn := MuEdca[4];
    Records[AcBackground].EcwMinMax := MuEdca[5];
    Records[AcBackground].Timer := MuEdca[6];
    Records[AcVideo].Aifsn := MuEdca[7];
    Records[AcVideo].EcwMinMax := MuEdca[8];
    Records[AcVideo].Timer := MuEdca[9];
    Records[AcVoice].Aifsn := MuEdca[10];
    Records[AcVoice].EcwMinMax := MuEdca[11];
    Records[AcVoice].Timer := MuEdca[12];
    Peer.MuEdca := True;
  end;
  Move(Edca, Peer.Edca, SizeOf(Edca));
  Move(Records, Peer.MuEdcaRecords, SizeOf(Records));
  Result := True;
end;

procedure ParseBss(const Source: TPeerSource; const Own: TOwnRadio; var Peer: TPeerCapabilities);
var
  Body, MuEdca: PByte;
  Size, MuEdcaSize: Integer;
  ErpValid: Boolean;
  Erp: Byte;
  Use11b: Boolean;
begin
  { ERP (2.4 GHz). }
  ErpValid := Own.TwoGigahertz and FindEither(Source, ElementErp, -1, Body, Size) and (Size >= 1);
  Erp := 0;
  if ErpValid then
    Erp := Body[0];
  if ErpValid then
  begin
    Peer.UseCtsProtection := (Erp and $02) <> 0;
    Peer.ShortPreamble := (Erp and $04) = 0;
  end
  else
    Peer.ShortPreamble := (Source.Capability and $0020) <> 0;
  Peer.ShortSlot := ((Source.Capability and $0400) <> 0) or not Own.TwoGigahertz;
  if Peer.HtSupported and FindEither(Source, ElementHtOperation, -1, Body, Size) and (Size >= 22) then
    Peer.HtOperationMode := ReadWord(Body + 2);
  { WMM: the response's parameters (with MU EDCA); without them QoS
    defaults when the AP does WMM, non-QoS ones when it does not. }
  Use11b := Own.TwoGigahertz and not Source.HasOfdmRates;
  MuEdca := nil;
  MuEdcaSize := 0;
  if Peer.HeSupported then
    FindElement(Source.Response, Source.ResponseLength, ElementExtension, ExtensionMuEdca, MuEdca, MuEdcaSize);
  if FindWmmParameters(Source.Response, Source.ResponseLength, Body, Size) then
  begin
    Peer.Wme := True;
    Peer.Qos := ParseWmm(Body, Size, MuEdca, MuEdcaSize, Peer);
    if not Peer.Qos then
    begin
      Peer.Qos := True;
      DefaultEdca(True, Use11b, Peer.Edca);
    end;
  end
  else if FindWmmParameters(Source.Bss, Source.BssLength, Body, Size) then
  begin
    Peer.Qos := True;
    DefaultEdca(True, Use11b, Peer.Edca);
  end
  else
    DefaultEdca(False, Use11b, Peer.Edca);
  if Peer.HeSupported then
  begin
    if FindEither(Source, ElementExtension, ExtensionHeOperation, Body, Size) and (Size >= 4) then
      Peer.HeOperationParameters := ReadLong(Body);
    { UORA and RSNX as ieee80211_assoc_config_link reads them: from the
      response only. }
    if FindElement(Source.Response, Source.ResponseLength, ElementExtension, ExtensionUora, Body, Size) and
      (Size >= 1) then
    begin
      Peer.UoraPresent := True;
      Peer.UoraOcwRange := Body[0];
    end;
    { Protected TWT: RSNX capabilities bit 4 (the firmware has
      IWL_UCODE_TLV_CAPA_PROTECTED_TWT). }
    if FindElement(Source.Response, Source.ResponseLength, ElementRsnExtension, -1, Body, Size) and
      (Size >= 1) then
      Peer.ProtectedTwt := (Body[0] and $10) <> 0;
  end;
end;

procedure ParsePeerCapabilities(const Source: TPeerSource; const Own: TOwnRadio; out Peer: TPeerCapabilities);
begin
  FillChar(Peer, SizeOf(Peer), 0);
  ParseHt(Source, Own, Peer);
  ParseVht(Source, Own, Peer);
  ParseHe(Source, Own, Peer);
  ComputeNss(Source, Peer);
  ComputeBandwidth(Source, Own, Peer);
  ParseBss(Source, Own, Peer);
end;

end.
