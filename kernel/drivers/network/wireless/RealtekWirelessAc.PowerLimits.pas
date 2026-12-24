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
  The transmit power index of each rate as rtw88's phy.c works it out,
  without the hardware (the host test runs it):

    - rtw_phy_init_tx_power, rtw_parse_tbl_bb_pg (the by-rate table, BCD
      values on the RTL8821C: is_pwr_by_rate_dec), rtw_parse_tbl_txpwr_
      lmt (each limit clamped to +-63, the worldwide entry the smallest
      of all; a domain the table leaves out takes its alternative
      (rtw_regd_alt) or the worldwide limits; HT and VHT 5 GHz limits
      cross-referenced), rtw_phy_tx_power_by_rate_config (offsets from
      each section's base rate) and rtw_phy_tx_power_limit_config;
    - rtw_get_channel_group, rtw_phy_get_2g/5g_tx_power_index (the efuse
      base and differences), rtw_phy_get_tx_power_limit (the smallest
      from 20 MHz up to the bandwidth used), rtw_phy_get_tx_power_index
      (base + min(by rate, limit, SAR), at most 0x3F).
}
unit RealtekWirelessAc.PowerLimits;

{$mode objfpc}
{$pointermath on}

interface

uses
  RealtekWirelessAc.EfuseMap;

type
  PAcSmallInt = ^SmallInt;

const
  PowerPathCount = 4;
  PowerRateCount = $54;
  PowerSectionCount = 10;
  PowerRegulatoryCount = 13;
  PowerRegulatoryWorldwide = 12;
  PowerBandwidthCount = 3;
  PowerChannels2g = 14;
  PowerChannels5g = 49;
  MaximumPowerIndex = $3F;

  { DESC_RATE*. }
  Rate1m = $00;
  Rate11m = $03;
  Rate6m = $04;
  Rate54m = $0B;
  RateMcs0 = $0C;
  RateMcs7 = $13;
  RateMcs8 = $14;
  RateMcs15 = $1B;
  RateMcs16 = $1C;
  RateMcs24 = $24;
  RateMcs31 = $2B;
  RateVht1ssMcs0 = $2C;
  RateVht1ssMcs7 = $33;
  RateVht1ssMcs8 = $34;
  RateVht1ssMcs9 = $35;
  RateVht2ssMcs0 = $36;
  RateVht3ssMcs0 = $40;
  RateVht4ssMcs0 = $4A;
  RateVht4ssMcs9 = $53;

type
  TAcPowerTables = record
    ByRate2g, ByRate5g: array[0..PowerPathCount - 1, 0..PowerRateCount - 1] of ShortInt;
    ByRateBase2g, ByRateBase5g: array[0..PowerPathCount - 1, 0..PowerSectionCount - 1] of ShortInt;
    Limit2g: array[0..PowerRegulatoryCount - 1, 0..PowerBandwidthCount - 1, 0..PowerSectionCount - 1,
      0..PowerChannels2g - 1] of ShortInt;
    Limit5g: array[0..PowerRegulatoryCount - 1, 0..PowerBandwidthCount - 1, 0..PowerSectionCount - 1,
      0..PowerChannels5g - 1] of ShortInt;
  end;
  PAcPowerTables = ^TAcPowerTables;

  { One rtw_phy_pg_cfg_pair (band, path, tx_num, addr, bitmask, data). }
  TByRateEntry = array[0..5] of LongWord;
  { One rtw_txpwr_lmt_cfg_pair (regd, band, bw, rs, ch, txpwr_lmt). }
  TLimitEntry = array[0..5] of SmallInt;

{ rtw_phy_init_tx_power. }
procedure InitializePowerTables(var Tables: TAcPowerTables);
{ rtw_parse_tbl_bb_pg (Values: Count entries of 6). }
procedure LoadByRateTable(var Tables: TAcPowerTables; Values: PLongWord; Count: Integer);
{ rtw_parse_tbl_txpwr_lmt (Values: Count entries of 6). }
procedure LoadLimitTable(var Tables: TAcPowerTables; Values: PAcSmallInt; Count: Integer);
{ rtw_phy_tx_power_by_rate_config, then rtw_phy_tx_power_limit_config. }
procedure ConfigurePowerTables(var Tables: TAcPowerTables);

{ rtw_rate_section / rtw_rate_size. }
function SectionSize(Section: Integer): Integer;
function SectionRate(Section, Index: Integer): Byte;
{ rtw_phy_rate_to_rate_section (PowerSectionCount if none). }
function RateSection(Rate: Byte): Integer;
function ChannelGroup(Channel, Rate: Byte): Byte;
{ rtw_channel_to_idx (2.4 GHz band 0, 5 GHz band 1); -1 if none. }
function ChannelIndex(Band, Channel: Byte): Integer;
{ rtw_phy_get_tx_power_index. CenterByBandwidth is hal->cch_by_bw. }
function TransmitPowerIndex(const Tables: TAcPowerTables; constref Power: TAcPathPower; Path, Rate,
  Bandwidth, Channel, Regulatory: Byte; constref CenterByBandwidth: array of Byte): Byte;

implementation

uses
  IntelWireless.Bytes;

const
  SectionSizes: array[0..PowerSectionCount - 1] of Byte = (4, 8, 8, 8, 10, 10, 8, 8, 10, 10);
  SectionFirstRates: array[0..PowerSectionCount - 1] of Byte = (
    Rate1m, Rate6m, RateMcs0, RateMcs8, RateVht1ssMcs0, RateVht2ssMcs0, RateMcs16, RateMcs24,
    RateVht3ssMcs0, RateVht4ssMcs0);
  Channels5g: array[0..PowerChannels5g - 1] of Byte = (
    36, 38, 40, 42, 44, 46, 48, 52, 54, 56, 58, 60, 62, 64,
    100, 102, 104, 106, 108, 110, 112, 116, 118, 120, 122, 124, 126, 128,
    132, 134, 136, 138, 140, 142, 144, 149, 151, 153, 155, 157, 159, 161,
    165, 167, 169, 171, 173, 175, 177);
  { rtw_regd_alt: IC, KCC, ACMA, CHILE, UKRAINE, MEXICO, CN, QATAR, UK;
    255 for none. }
  RegulatoryAlternatives: array[0..PowerRegulatoryCount - 1] of Byte = (
    255, 255, 255, 0, 2, 2, 0, 2, 0, 2, 2, 2, 255);

function SectionSize(Section: Integer): Integer;
begin
  Result := SectionSizes[Section];
end;

function SectionRate(Section, Index: Integer): Byte;
begin
  Result := SectionFirstRates[Section] + Index;
end;

function RateSection(Rate: Byte): Integer;
begin
  if Rate <= Rate11m then
    Result := 0
  else if Rate <= Rate54m then
    Result := 1
  else if Rate <= RateMcs7 then
    Result := 2
  else if Rate <= RateMcs15 then
    Result := 3
  else if Rate < RateMcs24 then
    Result := 6
  else if Rate <= RateMcs31 then
    Result := 7
  else if Rate <= RateVht1ssMcs9 then
    Result := 4
  else if Rate < RateVht3ssMcs0 then
    Result := 5
  else if Rate < RateVht4ssMcs0 then
    Result := 8
  else if Rate <= RateVht4ssMcs9 then
    Result := 9
  else
    Result := PowerSectionCount;
end;

function ChannelIndex(Band, Channel: Byte): Integer;
var
  Index: Integer;
begin
  if Band = 0 then
  begin
    Result := Integer(Channel) - 1;
    if (Result < 0) or (Result >= PowerChannels2g) then
      Result := -1;
    Exit;
  end;
  for Index := 0 to PowerChannels5g - 1 do
    if Channels5g[Index] = Channel then
      Exit(Index);
  Result := -1;
end;

procedure InitializePowerTables(var Tables: TAcPowerTables);
begin
  FillChar(Tables.ByRate2g, SizeOf(Tables.ByRate2g), 0);
  FillChar(Tables.ByRate5g, SizeOf(Tables.ByRate5g), 0);
  FillChar(Tables.ByRateBase2g, SizeOf(Tables.ByRateBase2g), 0);
  FillChar(Tables.ByRateBase5g, SizeOf(Tables.ByRateBase5g), 0);
  FillChar(Tables.Limit2g, SizeOf(Tables.Limit2g), MaximumPowerIndex);
  FillChar(Tables.Limit5g, SizeOf(Tables.Limit5g), MaximumPowerIndex);
end;

{ bcd2bin of byte Index of Value. }
function BcdByte(Value: LongWord; Index: Integer): ShortInt;
var
  Bits: Byte;
begin
  Bits := (Value shr (Index * 8)) and $FF;
  Result := ShortInt((Bits and $0F) + (Bits shr 4) * 10);
end;

{ rtw_phy_get_rate_values_of_txpwr_by_rate for the addresses the
  RTL8821C's table has (0xC20-0xC44; the four bytes of each hold four
  rates; the 0x830-0x868 and 0xE00-0xE1C words of the older chips the
  same), the 0x838, 0x86C and 0xE08 words of fewer rates aside (no
  RTL8821C table has them). }
procedure StoreByRate(var Tables: TAcPowerTables; Band, Path, Address, Data: LongWord);
var
  First: Byte;
  Count, Index: Integer;
begin
  Count := 4;
  case Address of
    $C20, $E20, $1820, $1A20: First := Rate1m;
    $C24, $E24, $1824, $1A24, $E00, $830: First := Rate6m;
    $C28, $E28, $1828, $1A28, $E04, $834: First := Rate6m + 4;
    $C2C, $E2C, $182C, $1A2C, $E10, $83C: First := RateMcs0;
    $C30, $E30, $1830, $1A30, $E14, $848: First := RateMcs0 + 4;
    $C34, $E34, $1834, $1A34, $E18, $84C: First := RateMcs8;
    $C38, $E38, $1838, $1A38, $E1C, $868: First := RateMcs8 + 4;
    $C3C, $E3C, $183C, $1A3C: First := RateVht1ssMcs0;
    $C40, $E40, $1840, $1A40: First := RateVht1ssMcs0 + 4;
    $C44, $E44, $1844, $1A44: First := RateVht1ssMcs8;
    $C48, $E48, $1848, $1A48: First := RateVht2ssMcs0 + 2;
  else
    Exit;
  end;
  if (Path >= PowerPathCount) or (Band > 1) then
    Exit;
  for Index := 0 to Count - 1 do
    if Band = 0 then
      Tables.ByRate2g[Path][First + Index] := BcdByte(Data, Index)
    else
      Tables.ByRate5g[Path][First + Index] := BcdByte(Data, Index);
end;

procedure LoadByRateTable(var Tables: TAcPowerTables; Values: PLongWord; Count: Integer);
var
  Index: Integer;
  Entry: PLongWord;
begin
  for Index := 0 to Count - 1 do
  begin
    Entry := Values + Index * 6;
    if (Entry[3] = $FE) or (Entry[3] = $FFE) then
      Continue;
    StoreByRate(Tables, Entry[0], Entry[1], Entry[3], Entry[5]);
  end;
end;

procedure SetLimit(var Tables: TAcPowerTables; Regulatory, Band, Bandwidth, Section, Channel: Integer; Limit: Integer);
var
  ChannelSlot: Integer;
  Clamped: ShortInt;
begin
  if Limit > MaximumPowerIndex then
    Limit := MaximumPowerIndex;
  if Limit < -MaximumPowerIndex then
    Limit := -MaximumPowerIndex;
  Clamped := ShortInt(Limit);
  ChannelSlot := ChannelIndex(Band, Channel);
  if (Regulatory < 0) or (Regulatory >= PowerRegulatoryCount) or (Bandwidth < 0) or
    (Bandwidth >= PowerBandwidthCount) or (Section < 0) or (Section >= PowerSectionCount) or (ChannelSlot < 0) then
    Exit;
  if Band = 0 then
  begin
    Tables.Limit2g[Regulatory][Bandwidth][Section][ChannelSlot] := Clamped;
    if Tables.Limit2g[PowerRegulatoryWorldwide][Bandwidth][Section][ChannelSlot] > Clamped then
      Tables.Limit2g[PowerRegulatoryWorldwide][Bandwidth][Section][ChannelSlot] := Clamped;
  end
  else if Band = 1 then
  begin
    Tables.Limit5g[Regulatory][Bandwidth][Section][ChannelSlot] := Clamped;
    if Tables.Limit5g[PowerRegulatoryWorldwide][Bandwidth][Section][ChannelSlot] > Clamped then
      Tables.Limit5g[PowerRegulatoryWorldwide][Bandwidth][Section][ChannelSlot] := Clamped;
  end;
end;

procedure CopyLimits(var Tables: TAcPowerTables; Regulatory, Alternative: Integer);
begin
  Move(Tables.Limit2g[Alternative], Tables.Limit2g[Regulatory], SizeOf(Tables.Limit2g[0]));
  Move(Tables.Limit5g[Alternative], Tables.Limit5g[Regulatory], SizeOf(Tables.Limit5g[0]));
end;

procedure CrossReferenceLimits(var Tables: TAcPowerTables);
const
  HtSections: array[0..3] of Byte = (2, 3, 6, 7);
  VhtSections: array[0..3] of Byte = (4, 5, 8, 9);
var
  Regulatory, Bandwidth, ChannelSlot, Pair: Integer;
  Ht, Vht: ShortInt;
begin
  for Regulatory := 0 to PowerRegulatoryCount - 1 do
    for Bandwidth := 0 to 1 do
      for ChannelSlot := 0 to PowerChannels5g - 1 do
        for Pair := 0 to 3 do
        begin
          Ht := Tables.Limit5g[Regulatory][Bandwidth][HtSections[Pair]][ChannelSlot];
          Vht := Tables.Limit5g[Regulatory][Bandwidth][VhtSections[Pair]][ChannelSlot];
          if Ht = Vht then
            Continue;
          if Ht = MaximumPowerIndex then
            Tables.Limit5g[Regulatory][Bandwidth][HtSections[Pair]][ChannelSlot] := Vht
          else if Vht = MaximumPowerIndex then
            Tables.Limit5g[Regulatory][Bandwidth][VhtSections[Pair]][ChannelSlot] := Ht;
        end;
end;

procedure LoadLimitTable(var Tables: TAcPowerTables; Values: PAcSmallInt; Count: Integer);
var
  Index, Regulatory: Integer;
  Configured: LongWord;
  Entry: PAcSmallInt;
  Alternative: Byte;
begin
  Configured := 0;
  for Index := 0 to Count - 1 do
  begin
    Entry := Values + Index * 6;
    if (Entry[0] >= 0) and (Entry[0] < 32) then
      Configured := Configured or (LongWord(1) shl Entry[0]);
    SetLimit(Tables, Entry[0], Entry[1], Entry[2], Entry[3], Entry[4], Entry[5]);
  end;
  for Regulatory := 0 to PowerRegulatoryCount - 1 do
  begin
    if Regulatory = PowerRegulatoryWorldwide then
      Continue;
    if (Configured and (LongWord(1) shl Regulatory)) <> 0 then
      Continue;
    Alternative := RegulatoryAlternatives[Regulatory];
    if (Alternative <> 255) and ((Configured and (LongWord(1) shl Alternative)) <> 0) then
      CopyLimits(Tables, Regulatory, Alternative)
    else
      CopyLimits(Tables, Regulatory, PowerRegulatoryWorldwide);
  end;
  CrossReferenceLimits(Tables);
end;

procedure ConfigurePowerTables(var Tables: TAcPowerTables);
var
  Path, Section, Index, Regulatory, Bandwidth, ChannelSlot: Integer;
  BaseRate, Rate: Byte;
  Base2g, Base5g: ShortInt;
begin
  for Path := 0 to PowerPathCount - 1 do
    for Section := 0 to PowerSectionCount - 1 do
    begin
      if SectionSizes[Section] = 10 then
        BaseRate := SectionRate(Section, SectionSizes[Section] - 3)
      else
        BaseRate := SectionRate(Section, SectionSizes[Section] - 1);
      Base2g := Tables.ByRate2g[Path][BaseRate];
      Base5g := Tables.ByRate5g[Path][BaseRate];
      Tables.ByRateBase2g[Path][Section] := Base2g;
      Tables.ByRateBase5g[Path][Section] := Base5g;
      for Index := 0 to SectionSizes[Section] - 1 do
      begin
        Rate := SectionRate(Section, Index);
        Tables.ByRate2g[Path][Rate] := ShortInt(Tables.ByRate2g[Path][Rate] - Base2g);
        Tables.ByRate5g[Path][Rate] := ShortInt(Tables.ByRate5g[Path][Rate] - Base5g);
      end;
    end;
  for Regulatory := 0 to PowerRegulatoryCount - 1 do
    for Bandwidth := 0 to PowerBandwidthCount - 1 do
      for Section := 0 to PowerSectionCount - 1 do
      begin
        for ChannelSlot := 0 to PowerChannels2g - 1 do
          Tables.Limit2g[Regulatory][Bandwidth][Section][ChannelSlot] :=
            ShortInt(Tables.Limit2g[Regulatory][Bandwidth][Section][ChannelSlot] - Tables.ByRateBase2g[0][Section]);
        for ChannelSlot := 0 to PowerChannels5g - 1 do
          Tables.Limit5g[Regulatory][Bandwidth][Section][ChannelSlot] :=
            ShortInt(Tables.Limit5g[Regulatory][Bandwidth][Section][ChannelSlot] - Tables.ByRateBase5g[0][Section]);
      end;
end;

function ChannelGroup(Channel, Rate: Byte): Byte;
begin
  case Channel of
    1, 2, 36, 38, 40, 42: Result := 0;
    3, 4, 5, 44, 46, 48, 50: Result := 1;
    6, 7, 8, 52, 54, 56, 58: Result := 2;
    9, 10, 11, 60, 62, 64: Result := 3;
    12, 13, 100, 102, 104, 106: Result := 4;
    14:
      if Rate <= Rate11m then
        Result := 5
      else
        Result := 4;
    108, 110, 112, 114: Result := 5;
    116, 118, 120, 122: Result := 6;
    124, 126, 128, 130: Result := 7;
    132, 134, 136, 138: Result := 8;
    140, 142, 144: Result := 9;
    149, 151, 153, 155: Result := 10;
    157, 159, 161: Result := 11;
    165, 167, 169, 171: Result := 12;
    173, 175, 177: Result := 13;
  else
    Result := 0;
  end;
end;

function McsRate(Rate: Byte): Boolean;
begin
  Result := ((Rate >= RateMcs0) and (Rate <= RateMcs31)) or ((Rate >= RateVht1ssMcs0) and (Rate <= RateVht4ssMcs9));
end;

{ How many streams past one the rate uses (above_2ss/3ss/4ss). }
function ExtraStreams(Rate: Byte): Integer;
begin
  Result := 0;
  if ((Rate >= RateMcs8) and (Rate <= RateMcs31)) or (Rate >= RateVht2ssMcs0) then
    Inc(Result);
  if ((Rate >= RateMcs16) and (Rate <= RateMcs31)) or (Rate >= RateVht3ssMcs0) then
    Inc(Result);
  if ((Rate >= RateMcs24) and (Rate <= RateMcs31)) or (Rate >= RateVht4ssMcs0) then
    Inc(Result);
end;

function PowerIndex2g(constref Power: TAcPathPower; Bandwidth, Rate, Group: Byte): Integer;
var
  Stream: Integer;
begin
  if Rate <= Rate11m then
    Result := Power.CckBase[Group]
  else
    Result := Power.Bw40Base2g[Group];
  if (Rate >= Rate6m) and (Rate <= Rate54m) then
    Inc(Result, Power.Ofdm2g[0]);
  if not McsRate(Rate) then
    Exit;
  if Bandwidth = 1 then
  begin
    for Stream := 1 to ExtraStreams(Rate) do
      Inc(Result, Power.Bw40Diff2g[Stream]);
  end
  else
  begin
    Inc(Result, Power.Bw20Diff2g[0]);
    for Stream := 1 to ExtraStreams(Rate) do
      Inc(Result, Power.Bw20Diff2g[Stream]);
  end;
end;

function PowerIndex5g(constref Power: TAcPathPower; Bandwidth, Rate, Group: Byte): Integer;
var
  Stream: Integer;
begin
  Result := Power.Bw40Base5g[Group];
  if not McsRate(Rate) then
    Exit(Result + Power.Ofdm5g[0]);
  case Bandwidth of
    1:
      for Stream := 1 to ExtraStreams(Rate) do
        Inc(Result, Power.Bw40Diff5g[Stream]);
    2:
      begin
        Result := (Integer(Power.Bw40Base5g[Group]) + Power.Bw40Base5g[Group + 1]) div 2;
        for Stream := 0 to ExtraStreams(Rate) do
          Inc(Result, Power.Bw80Diff5g[Stream]);
      end;
  else
    Inc(Result, Power.Bw20Diff5g[0]);
    for Stream := 1 to ExtraStreams(Rate) do
      Inc(Result, Power.Bw20Diff5g[Stream]);
  end;
end;

function PowerLimit(const Tables: TAcPowerTables; Band, Bandwidth, Rate, Regulatory: Byte;
  constref CenterByBandwidth: array of Byte): ShortInt;
var
  Section, Width, ChannelSlot: Integer;
  Channel: Byte;
  Limit: ShortInt;
begin
  Result := MaximumPowerIndex;
  if Regulatory > PowerRegulatoryWorldwide then
    Exit;
  Section := RateSection(Rate);
  if Section = PowerSectionCount then
    Exit;
  if Section in [0, 1] then
    Bandwidth := 0;
  if (Rate >= RateMcs0) and (Rate <= RateMcs31) and (Bandwidth > 1) then
    Bandwidth := 1;
  for Width := 0 to Bandwidth do
  begin
    Channel := CenterByBandwidth[Width];
    ChannelSlot := ChannelIndex(Band, Channel);
    if ChannelSlot < 0 then
      Exit(MaximumPowerIndex);
    if Channel <= PowerChannels2g then
      Limit := Tables.Limit2g[Regulatory][Width][Section][ChannelSlot]
    else
      Limit := Tables.Limit5g[Regulatory][Width][Section][ChannelSlot];
    if Limit < Result then
      Result := Limit;
  end;
end;

function TransmitPowerIndex(const Tables: TAcPowerTables; constref Power: TAcPathPower; Path, Rate,
  Bandwidth, Channel, Regulatory: Byte; constref CenterByBandwidth: array of Byte): Byte;
var
  Group, Band: Byte;
  Base, Offset, Limit, Total: Integer;
begin
  Group := ChannelGroup(Channel, Rate);
  if Channel <= 14 then
  begin
    Band := 0;
    Base := PowerIndex2g(Power, Bandwidth, Rate, Group);
    Offset := Tables.ByRate2g[Path][Rate];
  end
  else
  begin
    Band := 1;
    Base := PowerIndex5g(Power, Bandwidth, Rate, Group);
    Offset := Tables.ByRate5g[Path][Rate];
  end;
  { tx_power is a u8: the base wraps as Linux's does. }
  Base := Base and $FF;
  Limit := PowerLimit(Tables, Band, Bandwidth, Rate, Regulatory, CenterByBandwidth);
  if Limit < Offset then
    Offset := Limit;
  { No SAR source: rtw_query_sar gives max_power_index. }
  if MaximumPowerIndex < Offset then
    Offset := MaximumPowerIndex;
  { The remnant (txagc_remnant_*) stays 0 without power tracking. }
  Total := (Base + Offset) and $FF;
  if Total > MaximumPowerIndex then
    Total := MaximumPowerIndex;
  Result := Total;
end;

end.
