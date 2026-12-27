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
  The channels (mac.c's ath10k_2ghz_channels and ath10k_5ghz_channels)
  as the regulatory domain leaves them, the channel list given to the
  firmware (ath10k_update_channel_list), the domain itself
  (ath10k_regd_update), the management rate (ath10k_recalculate_mgmt_rate)
  and the transmit power limit (ath10k_mac_txpower_setup).

  cfg80211 would apply the regulatory rules to the channels; here the
  world domain's (ath_world_regdomain, AtherosWorldChannelPermission)
  are applied directly, and for a country SKU every channel is offered
  with the radar range passive, the 802.11 layer applying the country's
  rules once the driver hints the country (WirelessRegulatoryHint). The
  channels' power and 40 MHz pairs come from the same rules
  (AtherosWireless.ChannelRules): the world domains' 20 dBm in 2.4 GHz
  and 30 dBm in 5 GHz, or the country's.
}
unit AtherosWireless.Channels;

{$mode objfpc}
{$pointermath on}

interface

uses
  AtherosWireless.Types,
  AtherosWireless.WmiCommands;

{ The bands of Device^.Capabilities from the regulatory domain (the
  rates and capability elements are the caller's). }
procedure FillBands(Device: PAtherosDevice);
{ ath10k_update_channel_list: every channel the bands have. }
function UpdateChannelList(Device: PAtherosDevice): Integer;
{ ath10k_regd_update: the channel list, then the domain pair. }
function UpdateRegulatory(Device: PAtherosDevice): Integer;
{ The channel list's entry for Frequency (False: not in it). }
function FindChannel(Device: PAtherosDevice; Frequency: LongWord; out Channel: TWmiChannel): Boolean;
{ ath10k_recalculate_mgmt_rate: the lowest basic rate (BasicRates in the
  band's rate order) as the vdev's management rate. }
function SetManagementRate(Device: PAtherosDevice; Band, BasicRates: LongWord): Integer;
{ ath10k_mac_txpower_setup (dBm). }
function SetTransmitPower(Device: PAtherosDevice; PowerDbm: LongInt): Integer;
{ The channel's max_power (dBm) as the rules give it. }
function ChannelPowerOf(Device: PAtherosDevice; Frequency: LongWord): LongInt;

implementation

uses
  AtherosWireless.Bytes,
  Wireless.Definitions,
  Wireless.Adapters,
  AtherosWireless.WmiConstants,
  Wireless.Regulatory,
  AtherosWireless.Regulatory,
  AtherosWireless.ChannelRules,
  AtherosWireless.Wmi,
  AtherosWireless.Commands;

const
  Channels24: array[0..13] of Byte = (1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14);
  Channels5: array[0..26] of Byte = (36, 40, 44, 48, 52, 56, 60, 64, 100, 104, 108, 112, 116, 120, 124, 128,
    132, 136, 140, 144, 149, 153, 157, 161, 165, 169, 173);
  { ath10k_rates' hw_value in their order (1, 2, 5.5, 11, 6, 9, 12, 18,
    24, 36, 48, 54 Mb/s), CCK with WMI_RATE_PREAMBLE_CCK << 6. }
  RateCodes: array[0..11] of Byte = ($43, $42, $41, $40, 3, 7, 2, 6, 1, 5, 0, 4);
  { The 5 GHz band's rates start at 6 Mb/s (ath10k_a_rates). }
  FirstOfdmRate = 4;
  VdevManagementRate = $19;

procedure AddChannels(Device: PAtherosDevice; var Band: TWirelessBand; const Channels: array of Byte;
  Kind: LongWord);
var
  Index: Integer;
  Frequency: LongWord;
  Permission: Integer;
  Flags: Byte;
  World: Boolean;
begin
  Band.ChannelCount := 0;
  World := IsAtherosWorldDomain(Device^.Regulatory);
  for Index := 0 to High(Channels) do
  begin
    Frequency := ChannelToFrequency(Channels[Index], Kind);
    if World then
      Permission := AtherosWorldChannelPermission(Device^.Regulatory, Frequency)
    else if IsAtherosRadarFrequency(Device^.Regulatory, Frequency) then
      Permission := 2
    else
      Permission := 1;
    if Permission = 0 then
      Continue;
    Flags := 0;
    if Permission = 2 then
      Flags := BandChannelPassive;
    if IsAtherosRadarFrequency(Device^.Regulatory, Frequency) then
      Flags := Flags or BandChannelDfs or BandChannelPassive;
    if Band.ChannelCount >= MaximumBandChannels then
      Break;
    Band.Frequencies[Band.ChannelCount] := Frequency;
    Band.ChannelFlags[Band.ChannelCount] := Flags;
    Inc(Band.ChannelCount);
  end;
end;

procedure FillBands(Device: PAtherosDevice);
begin
  FillChar(Device^.Capabilities.Bands, SizeOf(Device^.Capabilities.Bands), 0);
  if (Device^.ServiceReady.PhyCapability and PhyCapability11G) <> 0 then
    AddChannels(Device, Device^.Capabilities.Bands[0], Channels24, Band24Gigahertz);
  if (Device^.ServiceReady.PhyCapability and PhyCapability11A) <> 0 then
    AddChannels(Device, Device^.Capabilities.Bands[1], Channels5, Band5Gigahertz);
end;

function HasFrequency(Device: PAtherosDevice; Frequency: LongWord): Boolean;
var
  BandNumber, Index: Integer;
begin
  Result := False;
  for BandNumber := 0 to 1 do
    for Index := 0 to Device^.Capabilities.Bands[BandNumber].ChannelCount - 1 do
      if Device^.Capabilities.Bands[BandNumber].Frequencies[Index] = Frequency then
        Exit(True);
end;

{ The rules in force for the channels: the world SKU's, else the
  country's (a country the table lacks: ath_default_world_regdomain's). }
procedure RulesOf(Device: PAtherosDevice; out World: Boolean; out CountryIndex: Integer);
begin
  World := IsAtherosWorldDomain(Device^.Regulatory);
  CountryIndex := -1;
  if not World then
    CountryIndex := FindRegulatoryCountry(Device^.Regulatory.Alpha2[0], Device^.Regulatory.Alpha2[1]);
  if CountryIndex < 0 then
    World := True;
end;

function ChannelPowerOf(Device: PAtherosDevice; Frequency: LongWord): LongInt;
var
  World: Boolean;
  CountryIndex: Integer;
begin
  RulesOf(Device, World, CountryIndex);
  Result := ChannelMaximumPower(World, CountryIndex, Frequency);
end;

{ reg_process_ht_flags_channel's IEEE80211_CHAN_NO_HT40PLUS: the channel
  20 MHz up must be there and the rules must allow 40 MHz on both. }
function Ht40PlusAllowed(Device: PAtherosDevice; Frequency: LongWord): Boolean;
var
  World: Boolean;
  CountryIndex: Integer;
begin
  RulesOf(Device, World, CountryIndex);
  Result := HasFrequency(Device, Frequency + 20) and RuleAllowsHt40(World, CountryIndex, Frequency) and
    RuleAllowsHt40(World, CountryIndex, Frequency + 20);
end;

function UpdateChannelList(Device: PAtherosDevice): Integer;
var
  BandNumber, Index: Integer;
  Kind: LongWord;
  Band: ^TWirelessBand;
  Channel: ^TWmiChannel;
  Buffer: PByte;
begin
  Device^.ChannelCount := 0;
  for BandNumber := 0 to 1 do
  begin
    Band := @Device^.Capabilities.Bands[BandNumber];
    if BandNumber = 0 then
      Kind := Band24Gigahertz
    else
      Kind := Band5Gigahertz;
    for Index := 0 to Band^.ChannelCount - 1 do
    begin
      if Device^.ChannelCount >= MaximumWmiChannels then
        Break;
      Channel := @Device^.Channels[Device^.ChannelCount];
      FillChar(Channel^, SizeOf(Channel^), 0);
      Channel^.AllowHt := True;
      Channel^.AllowVht := True;
      Channel^.AllowIbss := (Band^.ChannelFlags[Index] and BandChannelPassive) = 0;
      Channel^.Ht40Plus := Ht40PlusAllowed(Device, Band^.Frequencies[Index]);
      Channel^.Radar := (Band^.ChannelFlags[Index] and BandChannelDfs) <> 0;
      Channel^.Passive := (Band^.ChannelFlags[Index] and BandChannelPassive) <> 0;
      Channel^.Frequency := Band^.Frequencies[Index];
      Channel^.CenterFrequency1 := Band^.Frequencies[Index];
      Channel^.MinimumPower := 0;
      Channel^.MaximumPower := ChannelPowerOf(Device, Band^.Frequencies[Index]) * 2;
      Channel^.MaximumRegulatoryPower := Channel^.MaximumPower;
      Channel^.MaximumAntennaGain := 0;
      if Kind = Band24Gigahertz then
        Channel^.Mode := Mode11G
      else
        Channel^.Mode := Mode11A;
      Inc(Device^.ChannelCount);
    end;
  end;
  Buffer := WmiBegin(Device);
  Result := WmiSend(Device, WmiScanChannelListCommand, BuildScanChannelList(Buffer, Device^.Channels,
    Device^.ChannelCount));
end;

function UpdateRegulatory(Device: PAtherosDevice): Integer;
var
  Buffer: PByte;
begin
  Result := UpdateChannelList(Device);
  if Result <> 0 then
    ReportNumber(Device, 'failed to update channel list: ', Result);
  { The DFS domain (WMI_UNINIT_DFS_DOMAIN) has no field in the TLV
    command. }
  Buffer := WmiBegin(Device);
  Result := WmiSend(Device, WmiPdevSetRegulatoryDomainCommand, BuildPdevSetRegulatoryDomain(Buffer,
    Device^.Regulatory.Pair.Domain, Device^.Regulatory.Pair.Domain, Device^.Regulatory.Pair.Domain,
    Device^.Regulatory.Pair.Control2Ghz, Device^.Regulatory.Pair.Control5Ghz));
  if Result <> 0 then
    ReportNumber(Device, 'failed to set pdev regdomain: ', Result);
end;

function FindChannel(Device: PAtherosDevice; Frequency: LongWord; out Channel: TWmiChannel): Boolean;
var
  Index: Integer;
begin
  FillChar(Channel, SizeOf(Channel), 0);
  for Index := 0 to Device^.ChannelCount - 1 do
    if Device^.Channels[Index].Frequency = Frequency then
    begin
      Channel := Device^.Channels[Index];
      Exit(True);
    end;
  Result := False;
end;

function SetManagementRate(Device: PAtherosDevice; Band, BasicRates: LongWord): Integer;
var
  Index: Integer;
begin
  if BasicRates = 0 then
    Exit(ErrorInvalid);
  Index := 0;
  while (BasicRates and (LongWord(1) shl Index)) = 0 do
    Inc(Index);
  if Band = Band5Gigahertz then
    Inc(Index, FirstOfdmRate);
  if Index > High(RateCodes) then
  begin
    Report(Device, 'bitrate not supported');
    Exit(ErrorInvalid);
  end;
  Result := SetVdevParameter(Device, VdevManagementRate, RateCodes[Index]);
  if Result <> 0 then
    ReportNumber(Device, 'failed to set mgmt tx rate: ', Result);
end;

function SetTransmitPower(Device: PAtherosDevice; PowerDbm: LongInt): Integer;
begin
  { No SAR limits (tx_power_2g_limit, _5g_limit) are set. }
  Result := SetPdevParameter(Device, PdevTransmitPowerLimit2Ghz, LongWord(PowerDbm * 2));
  if Result <> 0 then
  begin
    ReportNumber(Device, 'failed to set 2g txpower: ', Result);
    Exit;
  end;
  Result := SetPdevParameter(Device, PdevTransmitPowerLimit5Ghz, LongWord(PowerDbm * 2));
  if Result <> 0 then
    ReportNumber(Device, 'failed to set 5g txpower: ', Result);
end;

end.
