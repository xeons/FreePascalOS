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
  (drivers/net/wireless/ath/ath10k and drivers/net/wireless/ath/regd.c),
  licensed ISC:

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
  What cfg80211 and mac80211 make of a channel's regulatory rule for
  ath10k, pure (the host test checks it):

  - The channel's power (handle_channel_custom for the world SKUs'
    ath_world_regdom_*: max_power = max_reg_power = the rule's EIRP, 20
    dBm in 2.4 GHz and 30 dBm in 5 GHz; a country SKU's country rules
    under REGULATORY_STRICT_REG the same way), which
    ath10k_update_channel_list and ath10k_vdev_start_restart double.
  - Whether a channel may be the lower half of a 40 MHz pair
    (reg_process_ht_flags_channel: IEEE80211_CHAN_NO_HT40PLUS unless the
    channel 20 MHz up exists and both allow 40 MHz, from the rule's
    bandwidth, NL80211_RRF_AUTO_BW's from the adjacent rules).
  - The access point's power level (mlme.c ieee80211_handle_pwr_constr:
    the country element's limit for the channel less the power
    constraint element, with spectrum management or radio measurement
    in the capability; Cisco's DTPC element; the smaller one) and the
    level mac80211 gives the driver (__ieee80211_recalc_txpower: the
    channel's max_power, cut by the access point's).
}
unit AtherosWireless.ChannelRules;

{$mode objfpc}
{$pointermath on}

interface

const
  { ATH_2GHZ_CH01_11 and the others: 20 dBm; ATH_5GHZ_*: 30 dBm. }
  WorldPower24GhzDbm = 20;
  WorldPower5GhzDbm = 30;
  ElementPowerConstraint = 32;
  ElementCountryCode = 7;
  ElementCiscoVendor = 150;
  CapabilitySpectrumManagement = $0100;
  CapabilityRadioMeasurement = $1000;

{ The channel's max_power (= max_reg_power) in dBm: World for a world
  SKU (or a country the table does not know: ath_default_world_regdomain),
  else the rule of the country at CountryIndex (Wireless.Regulatory). }
function ChannelMaximumPower(World: Boolean; CountryIndex: Integer; Frequency: LongWord): LongInt;
{ Whether the rules let 40 MHz use the channel at Frequency (is_ht40_allowed
  of the rules; whether the channel exists is the caller's). }
function RuleAllowsHt40(World: Boolean; CountryIndex: Integer; Frequency: LongWord): Boolean;
{ ieee80211_handle_pwr_constr's level from an access point's elements
  (Capability its capability field) for the channel at Frequency;
  False when it gives none. }
function AccessPointPowerLevel(Elements: PByte; Length: Integer; Capability: Word; Frequency: LongWord;
  out Level: LongInt): Boolean;
{ __ieee80211_recalc_txpower for a 20 MHz or wider channel. }
function ConnectionPower(ChannelPower: LongInt; HasAccessPointLevel: Boolean; AccessPointLevel: LongInt): LongInt;

implementation

uses
  Wireless.Regulatory;

const
  { IEEE80211_COUNTRY_IE_MIN_LEN, IEEE80211_COUNTRY_EXTENSION_ID. }
  CountryElementMinimumLength = 6;
  CountryExtensionId = 201;

function WorldPower(Frequency: LongWord): LongInt;
begin
  if Frequency < 3000 then
    Result := WorldPower24GhzDbm
  else
    Result := WorldPower5GhzDbm;
end;

function ChannelMaximumPower(World: Boolean; CountryIndex: Integer; Frequency: LongWord): LongInt;
var
  Rule: PRegulatoryRule;
begin
  Result := WorldPower(Frequency);
  if World then
    Exit;
  Rule := FindRegulatoryRule(CountryIndex, Frequency);
  if Rule <> nil then
    { MBM_TO_DBM. }
    Result := Rule^.PowerMbm div 100;
end;

{ reg_get_max_bandwidth_from_range: the span of the rules touching the
  one at Index (the country's FirstRule to Last). }
function AutomaticBandwidth(First, Last, Index: Integer): LongWord;
var
  Position: Integer;
  StartKilohertz, EndKilohertz: LongWord;
begin
  Position := Index;
  StartKilohertz := RegulatoryRuleAt(Index)^.StartKilohertz;
  while Position > First do
  begin
    if RegulatoryRuleAt(Position - 1)^.EndKilohertz < StartKilohertz then
      Break;
    Dec(Position);
    StartKilohertz := RegulatoryRuleAt(Position)^.StartKilohertz;
  end;
  Position := Index;
  EndKilohertz := RegulatoryRuleAt(Index)^.EndKilohertz;
  while Position < Last do
  begin
    if RegulatoryRuleAt(Position + 1)^.StartKilohertz > EndKilohertz then
      Break;
    Inc(Position);
    EndKilohertz := RegulatoryRuleAt(Position)^.EndKilohertz;
  end;
  Result := EndKilohertz - StartKilohertz;
end;

function RuleAllowsHt40(World: Boolean; CountryIndex: Integer; Frequency: LongWord): Boolean;
var
  Rule: PRegulatoryRule;
  Country: TRegulatoryCountry;
  Index: Integer;
  Bandwidth: LongWord;
begin
  { The world domains' rules are 40 MHz (2.4 GHz) and 80 MHz wide. }
  if World then
    Exit(True);
  Rule := FindRegulatoryRule(CountryIndex, Frequency);
  if Rule = nil then
    Exit(False);
  Bandwidth := Rule^.BandwidthKilohertz;
  if (Rule^.Flags and RegulatoryAutoBandwidth) <> 0 then
  begin
    Country := RegulatoryCountryAt(CountryIndex);
    for Index := Country.FirstRule to Country.FirstRule + Country.RuleCount - 1 do
      if RegulatoryRuleAt(Index) = Rule then
        Bandwidth := AutomaticBandwidth(Country.FirstRule, Country.FirstRule + Country.RuleCount - 1, Index);
  end;
  Result := Bandwidth >= 40000;
end;

function FrequencyChannel(Frequency: LongWord; out FiveGigahertz: Boolean): LongInt;
begin
  FiveGigahertz := Frequency >= 5000;
  if Frequency = 2484 then
    Result := 14
  else if Frequency < 2484 then
    Result := (LongInt(Frequency) - 2407) div 5
  else
    Result := (LongInt(Frequency) - 5000) div 5;
end;

{ ieee80211_find_80211h_pwr_constr. }
function CountryChannelPower(Country: PByte; CountryLength: Integer; PowerConstraint: PByte; Frequency: LongWord;
  out ChannelPower, Reduction: LongInt): Boolean;
var
  Channel, Increment, Position, Index: LongInt;
  FiveGigahertz: Boolean;
  Triplet: PByte;
begin
  Result := False;
  ChannelPower := 0;
  Reduction := 0;
  if ((CountryLength mod 2) <> 0) or (CountryLength < CountryElementMinimumLength) then
    Exit;
  Channel := FrequencyChannel(Frequency, FiveGigahertz);
  if FiveGigahertz then
    Increment := 4
  else
    Increment := 1;
  Position := 3;
  while (CountryLength - Position >= 3) and not Result do
  begin
    Triplet := Country + Position;
    if Triplet[0] < CountryExtensionId then
      for Index := 0 to LongInt(Triplet[1]) - 1 do
        if LongInt(Triplet[0]) + Index * Increment = Channel then
        begin
          Result := True;
          ChannelPower := Triplet[2];
          Break;
        end;
    Inc(Position, 3);
  end;
  if Result and (PowerConstraint <> nil) then
    Reduction := PowerConstraint^;
end;

function AccessPointPowerLevel(Elements: PByte; Length: Integer; Capability: Word; Frequency: LongWord;
  out Level: LongInt): Boolean;
var
  Position, ElementLength: Integer;
  Identifier: Byte;
  Body, Country, Constraint, Dtpc: PByte;
  CountryLength: Integer;
  HasCountryPower: Boolean;
  ChannelPower, Reduction, CountryLevel, DtpcLevel: LongInt;
begin
  Level := 0;
  Country := nil;
  CountryLength := 0;
  Constraint := nil;
  Dtpc := nil;
  Position := 0;
  while (Elements <> nil) and (Position + 2 <= Length) do
  begin
    Identifier := Elements[Position];
    ElementLength := Elements[Position + 1];
    if Position + 2 + ElementLength > Length then
      Break;
    Body := Elements + Position + 2;
    { The first country and power constraint elements (a repeat is a
      parse error mac80211 skips); the last DTPC element. }
    case Identifier of
      ElementCountryCode:
        if Country = nil then
        begin
          Country := Body;
          CountryLength := ElementLength;
        end;
      ElementPowerConstraint:
        if (Constraint = nil) and (ElementLength = 1) then
          Constraint := Body;
      ElementCiscoVendor:
        if (ElementLength = 6) and (Body[0] = $00) and (Body[1] = $40) and (Body[2] = $96) and (Body[3] = $00) then
          Dtpc := Body;
    end;
    Inc(Position, 2 + ElementLength);
  end;
  HasCountryPower := False;
  CountryLevel := 0;
  if (Country <> nil) and ((Capability and (CapabilitySpectrumManagement or CapabilityRadioMeasurement)) <> 0) then
  begin
    HasCountryPower := CountryChannelPower(Country, CountryLength, Constraint, Frequency, ChannelPower, Reduction);
    CountryLevel := ChannelPower - Reduction;
    if CountryLevel < 0 then
      CountryLevel := 0;
  end;
  DtpcLevel := 0;
  if Dtpc <> nil then
    DtpcLevel := ShortInt(Dtpc[4]);
  if not HasCountryPower and (Dtpc = nil) then
    Exit(False);
  if HasCountryPower and ((Dtpc = nil) or (CountryLevel <= DtpcLevel)) then
    Level := CountryLevel
  else
    Level := DtpcLevel;
  Result := True;
end;

function ConnectionPower(ChannelPower: LongInt; HasAccessPointLevel: Boolean; AccessPointLevel: LongInt): LongInt;
begin
  Result := ChannelPower;
  if HasAccessPointLevel and (AccessPointLevel < Result) then
    Result := AccessPointLevel;
end;

end.
