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
  (drivers/net/wireless/ath/ath10k) and the shared ath
  regulatory code (drivers/net/wireless/ath/regd.c), licensed ISC:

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
  The regulatory domain the EEPROM names (regd.c): __ath_regd_init's
  sanitising (0x8000 becomes 0x64), its validity check, the country
  code and regulatory pair it maps to (the default country becomes the
  United States when the EEPROM names none), the ISO name ("00" when
  no country maps to the pair); is_wwr_sku (a world SKU: 0x6X or WORLD,
  no country flag); the world domains' channel rules
  (ath_world_regdom_*), the radar range (ath_is_radar_freq, 5500-5700
  MHz in India) and the country lookup a country element uses
  (ath_regd_find_country_by_name). Pure: checked by the host test.
}
unit AtherosWireless.Regulatory;

{$mode objfpc}

interface

uses
  AtherosWireless.RegulatoryTables;

const
  CountryErdFlag = $8000;
  WorldwideRoamingFlag = $4000;
  WorldSkuMask = $00F0;
  WorldSkuPrefix = $0060;
  WorldRegulatoryDomain = $0199;
  CountryDefault = 0;
  CountryUnitedStates = 840;
  CountryIndia = 356;
  NoEnumeratedDomain = 0;

  { Per channel, as Wireless.Regulatory's ChannelDisabled/Active/Passive. }
  AtherosChannelDisabled = 0;
  AtherosChannelActive = 1;
  AtherosChannelPassive = 2;

type
  TAtherosRegulatory = record
    { ath_regulatory.current_rd (the EEPROM's, sanitised). }
    CurrentDomain: Word;
    CountryCode: Word;
    Pair: TAtherosRegulatoryPair;
    Alpha2: array[0..1] of Char;
    Valid: Boolean;
  end;

{ __ath_regd_init for EepromDomain (WMI service ready's eeprom_rd). False
  (Valid False) for EEPROM contents Linux refuses. }
function InitializeAtherosRegulatory(EepromDomain: Word; out Regulatory: TAtherosRegulatory): Boolean;
{ ath_is_world_regd. }
function IsAtherosWorldDomain(const Regulatory: TAtherosRegulatory): Boolean;
{ ath_regd_find_country_by_name: the country code of an ISO name, -1
  if the table has none. }
function FindAtherosCountryByName(Code0, Code1: Char): LongInt;
{ __ath_reg_dyn_country for a country element's (or the user's) name:
  current_rd becomes the country, the pair is looked up again. False:
  the name is unknown. }
function ApplyAtherosCountry(var Regulatory: TAtherosRegulatory; Code0, Code1: Char): Boolean;
{ ath_is_radar_freq. }
function IsAtherosRadarFrequency(const Regulatory: TAtherosRegulatory; Frequency: LongWord): Boolean;
{ What a 20 MHz channel may do under the custom world regulatory domain
  (ath_world_regdomain for a world SKU, ath_default_world_regdomain - 0x64 -
  otherwise), with the radar range always passive
  (ath_reg_apply_radar_flags). }
function AtherosWorldChannelPermission(const Regulatory: TAtherosRegulatory; Frequency: LongWord): Integer;

implementation

uses
  AtherosWireless.Bytes;

function EepromDomainOf(const Regulatory: TAtherosRegulatory): Word;
begin
  Result := Regulatory.CurrentDomain and not WorldwideRoamingFlag;
end;

function IsWorldSku(Domain: Word): Boolean;
begin
  Result := ((Domain and CountryErdFlag) <> CountryErdFlag) and
    (((Domain and WorldSkuMask) = WorldSkuPrefix) or (Domain = WorldRegulatoryDomain));
end;

function IsAtherosWorldDomain(const Regulatory: TAtherosRegulatory): Boolean;
begin
  Result := IsWorldSku(EepromDomainOf(Regulatory));
end;

function FindCountry(Code: Word): Integer;
var
  Index: Integer;
begin
  for Index := 0 to AtherosCountryCount - 1 do
    if AtherosCountries[Index].Code = Code then
      Exit(Index);
  Result := -1;
end;

function FindCountryByDomain(Domain: Word): Integer;
var
  Index: Integer;
begin
  for Index := 0 to AtherosCountryCount - 1 do
    if AtherosCountries[Index].Domain = Domain then
      Exit(Index);
  Result := -1;
end;

function FindPair(Domain: Word): Integer;
var
  Index: Integer;
begin
  Result := -1;
  if Domain = NoEnumeratedDomain then
    Exit;
  for Index := 0 to AtherosRegulatoryPairCount - 1 do
    if AtherosRegulatoryPairs[Index].Domain = Domain then
      Exit(Index);
end;

function FindAtherosCountryByName(Code0, Code1: Char): LongInt;
var
  Index: Integer;
begin
  for Index := 0 to AtherosCountryCount - 1 do
    if (AtherosCountries[Index].Name[0] = Code0) and (AtherosCountries[Index].Name[1] = Code1) then
      Exit(AtherosCountries[Index].Code);
  Result := -1;
end;

{ ath_regd_is_eeprom_valid. }
function EepromIsValid(const Regulatory: TAtherosRegulatory): Boolean;
var
  Domain: Word;
  Index: Integer;
begin
  Domain := EepromDomainOf(Regulatory);
  if (Domain and CountryErdFlag) <> 0 then
    Exit(FindCountry(Domain and not CountryErdFlag) >= 0);
  for Index := 0 to AtherosRegulatoryPairCount - 1 do
    if AtherosRegulatoryPairs[Index].Domain = Domain then
      Exit(True);
  Result := False;
end;

{ ath_regd_get_default_country. }
function DefaultCountry(Domain: Word): Word;
begin
  Result := CountryDefault;
  if ((Domain and CountryErdFlag) <> 0) and (FindCountry(Domain and not CountryErdFlag) >= 0) then
    Result := Domain and not CountryErdFlag;
end;

{ __ath_regd_init after the sanitising. }
function InitializeFromCurrent(var Regulatory: TAtherosRegulatory): Boolean;
var
  Domain: Word;
  Country, Pair: Integer;
begin
  Result := False;
  Regulatory.Valid := False;
  if not EepromIsValid(Regulatory) then
    Exit;
  Domain := EepromDomainOf(Regulatory);
  Regulatory.CountryCode := DefaultCountry(Domain);
  if (Regulatory.CountryCode = CountryDefault) and (Domain = CountryDefault) then
    Regulatory.CountryCode := CountryUnitedStates;
  Country := -1;
  if Regulatory.CountryCode <> CountryDefault then
  begin
    Country := FindCountry(Regulatory.CountryCode);
    if Country < 0 then
      Exit;
    Domain := AtherosCountries[Country].Domain;
  end;
  Pair := FindPair(Domain);
  if Pair < 0 then
    Exit;
  Regulatory.Pair := AtherosRegulatoryPairs[Pair];
  if Country < 0 then
    Country := FindCountryByDomain(Domain);
  if Country >= 0 then
  begin
    Regulatory.Alpha2[0] := AtherosCountries[Country].Name[0];
    Regulatory.Alpha2[1] := AtherosCountries[Country].Name[1];
  end
  else
  begin
    Regulatory.Alpha2[0] := '0';
    Regulatory.Alpha2[1] := '0';
  end;
  Regulatory.Valid := True;
  Result := True;
end;

function InitializeAtherosRegulatory(EepromDomain: Word; out Regulatory: TAtherosRegulatory): Boolean;
begin
  FillChar(Regulatory, SizeOf(Regulatory), 0);
  Regulatory.CurrentDomain := EepromDomain;
  { ath_regd_sanitize: 0x8000 alone is the Atheros world domain. }
  if Regulatory.CurrentDomain = CountryErdFlag then
    Regulatory.CurrentDomain := $64;
  Result := InitializeFromCurrent(Regulatory);
end;

function ApplyAtherosCountry(var Regulatory: TAtherosRegulatory; Code0, Code1: Char): Boolean;
var
  Code: LongInt;
  Saved: TAtherosRegulatory;
begin
  Result := False;
  Code := FindAtherosCountryByName(Code0, Code1);
  if Code < 0 then
    Exit;
  Saved := Regulatory;
  Regulatory.CurrentDomain := CountryErdFlag or Word(Code);
  if InitializeFromCurrent(Regulatory) then
    Exit(True);
  Regulatory := Saved;
end;

function IsAtherosRadarFrequency(const Regulatory: TAtherosRegulatory; Frequency: LongWord): Boolean;
begin
  if Regulatory.CountryCode = CountryIndia then
    Exit((Frequency >= 5500) and (Frequency <= 5700));
  Result := (Frequency >= 5260) and (Frequency <= 5700);
end;

{ The rules of ath_world_regdom_*: a channel's centre inside a rule's
  range (start - 10 to end + 10 MHz, 20 MHz wide channels: the centre
  10 MHz in from each edge). }
function InRange(Frequency, First, Last: LongWord): Boolean;
begin
  Result := (Frequency >= First) and (Frequency <= Last);
end;

function AtherosWorldChannelPermission(const Regulatory: TAtherosRegulatory; Frequency: LongWord): Integer;
var
  Domain: Word;
  Channels12To13, Channel14, MidBand: Boolean;
begin
  Domain := $64;
  if Regulatory.Valid and IsAtherosWorldDomain(Regulatory) then
    Domain := Regulatory.Pair.Domain;
  case Domain of
    $60, $61, $62:
      begin
        Channels12To13 := True;
        Channel14 := True;
        MidBand := True;
      end;
    $63, $65:
      begin
        Channels12To13 := True;
        Channel14 := False;
        MidBand := False;
      end;
    $66, $69:
      begin
        Channels12To13 := False;
        Channel14 := False;
        MidBand := True;
      end;
    $67, $68, $6A, $6C:
      begin
        Channels12To13 := True;
        Channel14 := False;
        MidBand := True;
      end;
  else
    { 0x64 and ath_default_world_regdomain. }
    Channels12To13 := False;
    Channel14 := False;
    MidBand := False;
  end;
  Result := AtherosChannelDisabled;
  if InRange(Frequency, 2412, 2462) then
    Result := AtherosChannelActive
  else if InRange(Frequency, 2467, 2472) then
  begin
    if Channels12To13 then
      Result := AtherosChannelPassive;
  end
  else if Frequency = 2484 then
  begin
    if Channel14 then
      Result := AtherosChannelPassive;
  end
  else if InRange(Frequency, 5150, 5350) then
    Result := AtherosChannelPassive
  else if MidBand and InRange(Frequency, 5470, 5850) then
    Result := AtherosChannelPassive
  else if (not MidBand) and InRange(Frequency, 5725, 5850) then
    Result := AtherosChannelPassive;
  if (Result = AtherosChannelActive) and IsAtherosRadarFrequency(Regulatory, Frequency) then
    Result := AtherosChannelPassive;
end;

end.
