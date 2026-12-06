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
}

{
  Regulatory rules: which frequencies may be used, how wide and how
  loud, and where this station may only listen (no initiating radiation:
  passive scanning, no probing) - from wireless-regdb, compiled into a
  table (Wireless.RegulatoryRules.inc, scripts/make-regulatory-table.py).

  The country in force is the firmware's where its location-aware
  regulatory reports one (WirelessRegulatoryHint), else the user's
  (WirelessSetCountry, kept by the
  wireless service in the settings), else the one the access point we
  are associated with announces in its country element, else the world
  rules ("00": 2.4 GHz channels 1-11 active, the rest passive). Leaving
  the access point drops its country.

  The lookups are pure apart from the current country, which the
  caller's lock (the wireless lock) guards; the host tests use them.
}
unit Wireless.Regulatory;

{$mode objfpc}

interface

type
  TRegulatoryCountry = record
    Code: array[0..1] of Char;
    FirstRule: Word;
    RuleCount: Word;
  end;

  TRegulatoryRule = record
    StartKilohertz: LongWord;
    EndKilohertz: LongWord;
    BandwidthKilohertz: LongWord;
    PowerMbm: LongInt;
    Flags: Byte;
  end;
  PRegulatoryRule = ^TRegulatoryRule;

const
  RegulatoryNoOutdoor = $01;
  RegulatoryDfs = $02;
  RegulatoryNoInitiatingRadiation = $04;
  RegulatoryNoOfdm = $08;
  RegulatoryAutoBandwidth = $20;

  CountrySourceWorld = 0;
  CountrySourceUser = 1;
  CountrySourceAccessPoint = 2;
  { The firmware's location-aware regulatory (Intel's MCC): it rules over
    the others, as Linux's self-managed drivers do. }
  CountrySourceFirmware = 3;

  { What a channel may do in the country in force. }
  ChannelDisabled = 0;
  ChannelActive = 1;
  { Only listen: passive scan, join only after hearing a beacon. }
  ChannelPassive = 2;

{ The country's index in the table, -1 if it is not there. }
function FindRegulatoryCountry(Code0, Code1: Char): Integer;
{ What a 20 MHz channel at Frequency (MHz) may do in the country
  CountryIndex (ChannelDisabled, ChannelActive or ChannelPassive). DFS
  channels are passive for a station. }
function ChannelPermission(CountryIndex: Integer; Frequency: LongWord): Integer;
{ The rule covering a 20 MHz channel at Frequency, nil if none does. }
function FindRegulatoryRule(CountryIndex: Integer; Frequency: LongWord): PRegulatoryRule;
function RegulatoryRuleAt(Index: Integer): PRegulatoryRule;
function RegulatoryCountryAt(Index: Integer): TRegulatoryCountry;

{ The current country (the wireless lock held). }
procedure SetUserCountry(Code0, Code1: Char);
procedure SetAccessPointCountry(Code0, Code1: Char);
procedure ClearAccessPointCountry;
{ "00", "ZZ" or an unknown code clears it. }
procedure SetFirmwareCountry(Code0, Code1: Char);
function CurrentCountryIndex: Integer;
function CurrentCountrySource: Integer;
{ What a channel may do now. }
function CurrentChannelPermission(Frequency: LongWord): Integer;

implementation

{$include Wireless.RegulatoryRules.inc}

var
  UserCountry: Integer = -1;
  AccessPointCountry: Integer = -1;
  FirmwareCountry: Integer = -1;

function UpperCase(Character: Char): Char;
begin
  if (Character >= 'a') and (Character <= 'z') then
    Result := Char(Ord(Character) - 32)
  else
    Result := Character;
end;

function FindRegulatoryCountry(Code0, Code1: Char): Integer;
var
  Index: Integer;
begin
  Code0 := UpperCase(Code0);
  Code1 := UpperCase(Code1);
  for Index := 0 to RegulatoryCountryCount - 1 do
    if (RegulatoryCountries[Index].Code[0] = Code0) and (RegulatoryCountries[Index].Code[1] = Code1) then
      Exit(Index);
  Result := -1;
end;

function RegulatoryRuleAt(Index: Integer): PRegulatoryRule;
begin
  Result := @RegulatoryRules[Index];
end;

function RegulatoryCountryAt(Index: Integer): TRegulatoryCountry;
begin
  Result := RegulatoryCountries[Index];
end;

function FindRegulatoryRule(CountryIndex: Integer; Frequency: LongWord): PRegulatoryRule;
var
  Index: Integer;
  Low, High: LongWord;
  Rule: PRegulatoryRule;
begin
  Result := nil;
  if (CountryIndex < 0) or (CountryIndex >= RegulatoryCountryCount) then
    Exit;
  Low := Frequency * 1000 - 10000;
  High := Frequency * 1000 + 10000;
  for Index := RegulatoryCountries[CountryIndex].FirstRule to
    RegulatoryCountries[CountryIndex].FirstRule + RegulatoryCountries[CountryIndex].RuleCount - 1 do
  begin
    Rule := @RegulatoryRules[Index];
    if (Rule^.StartKilohertz <= Low) and (Rule^.EndKilohertz >= High) and (Rule^.BandwidthKilohertz >= 20000) then
      Exit(Rule);
  end;
end;

function ChannelPermission(CountryIndex: Integer; Frequency: LongWord): Integer;
var
  Rule: PRegulatoryRule;
begin
  Rule := FindRegulatoryRule(CountryIndex, Frequency);
  if Rule = nil then
    Exit(ChannelDisabled);
  if (Rule^.Flags and (RegulatoryNoInitiatingRadiation or RegulatoryDfs)) <> 0 then
    Result := ChannelPassive
  else
    Result := ChannelActive;
end;

procedure SetUserCountry(Code0, Code1: Char);
begin
  UserCountry := FindRegulatoryCountry(Code0, Code1);
end;

procedure SetAccessPointCountry(Code0, Code1: Char);
begin
  AccessPointCountry := FindRegulatoryCountry(Code0, Code1);
end;

procedure ClearAccessPointCountry;
begin
  AccessPointCountry := -1;
end;

procedure SetFirmwareCountry(Code0, Code1: Char);
begin
  FirmwareCountry := FindRegulatoryCountry(Code0, Code1);
end;

function CurrentCountryIndex: Integer;
begin
  if FirmwareCountry > 0 then
    Result := FirmwareCountry
  else if UserCountry > 0 then
    Result := UserCountry
  else if AccessPointCountry > 0 then
    Result := AccessPointCountry
  else
    Result := 0;
end;

function CurrentCountrySource: Integer;
begin
  if FirmwareCountry > 0 then
    Result := CountrySourceFirmware
  else if UserCountry > 0 then
    Result := CountrySourceUser
  else if AccessPointCountry > 0 then
    Result := CountrySourceAccessPoint
  else
    Result := CountrySourceWorld;
end;

function CurrentChannelPermission(Frequency: LongWord): Integer;
begin
  Result := ChannelPermission(CurrentCountryIndex, Frequency);
end;

end.
