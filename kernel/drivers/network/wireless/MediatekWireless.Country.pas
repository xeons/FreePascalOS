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
  The country and transmit power given to the MT7921/MT7922's firmware,
  as mt7921's regulatory notifier does (mt7921/regd.c
  __mt7921_mcu_regd_update: SET_CLC, the channel update, the channel
  domain, mt7921_set_tx_sar_pwr's SET_RATE_TX_POWER):

    - at bring-up the CLC tables are taken from the RAM code (their
      power table chosen by the chip's encapsulation, MT_EE_HW_TYPE read
      with EFUSE_ACCESS) and the world ("00") is sent;
    - before each scan and join the country in force (Wireless.Regulatory:
      the firmware's hint, the user's, the access point's, else the
      world) is compared with the one sent and, when it changed, sent:
      the CLC rules of the country (or "00" indoor), the channels it
      allows with their flags (NO_IR for passive ones, RADAR for DFS;
      the UNII-4..8 channels the CLC answer did not allow left out), and
      each channel's power limit from its regulatory rule.

  No ACPI SAR tables are read for MediaTek (mt792x_acpi_sar), and the
  6 GHz power type stays unset.
}
unit MediatekWireless.Country;

{$mode objfpc}
{$pointermath on}

interface

uses
  MediatekWireless.Adapter;

{ Keeps the CLC tables of the RAM code (after the NIC capabilities). }
procedure LoadClcTables(Adapter: PMediatekAdapter);
{ Sends the country in force if it is not the one sent (Force: always). }
procedure ApplyCountry(Adapter: PMediatekAdapter; Force: Boolean);

implementation

uses
  IntelWireless.Bytes,
  Wireless.Definitions,
  Wireless.Adapters,
  Wireless.Regulatory,
  MediatekWireless.FirmwareFile,
  MediatekWireless.Messages,
  MediatekWireless.Commands,
  MediatekWireless.PowerTables,
  MediatekWireless.Device,
  Debug.Output;

const
  EfuseAccess = $01;
  HardwareTypeAddress = $55B;
  EepromBlockBytes = 16;
  { IEEE80211_CHAN_NO_IR and IEEE80211_CHAN_RADAR. }
  ChannelNoInitiatingRadiation = $02;
  ChannelRadar = $08;

function ReadHardwareEncapsulation(Adapter: PMediatekAdapter): Byte;
var
  Request: array[0..23] of Byte;
  Answer: array[0..63] of Byte;
  AnswerLength: Integer;
  Status: LongInt;
begin
  { mt7921_mcu_read_eeprom(MT_EE_HW_TYPE): the 16-byte block, then the
    byte; MT_EE_HW_TYPE_ENCAP is bit 0. }
  Result := 0;
  FillChar(Request, SizeOf(Request), 0);
  PutLong(@Request[0], 0, HardwareTypeAddress and not (EepromBlockBytes - 1));
  if SendMcuCommand(@Adapter^.Device, McuExtQuery(EfuseAccess), @Request[0], SizeOf(Request), True, Status,
    @Answer[0], SizeOf(Answer), AnswerLength) and (AnswerLength >= 8 + EepromBlockBytes) then
    Result := Answer[8 + HardwareTypeAddress mod EepromBlockBytes] and 1;
end;

procedure LoadClcTables(Adapter: PMediatekAdapter);
var
  Firmware: TMediatekFirmware;
  Offset, Length: LongWord;
  Encapsulation: Byte;
begin
  Adapter^.ClcChannelConfig := $FF;
  FillChar(Adapter^.Clc, SizeOf(Adapter^.Clc), 0);
  if (Adapter^.RamData = nil) or not ParseMediatekRam(Adapter^.RamData, Adapter^.RamSize, Firmware) or
    not FindClcRegion(Firmware, Offset, Length) then
  begin
    SayDevice(@Adapter^.Device, 'the RAM code has no CLC tables; the country is given by the channel domain only');
    SayEnd;
    Exit;
  end;
  Encapsulation := ReadHardwareEncapsulation(Adapter);
  if not ParseClcTables(Adapter^.RamData + Offset, Length, Encapsulation, Adapter^.Clc) then
  begin
    SayDevice(@Adapter^.Device, 'the RAM code''s CLC tables are malformed');
    SayEnd;
    FillChar(Adapter^.Clc, SizeOf(Adapter^.Clc), 0);
    Exit;
  end;
  SayDevice(@Adapter^.Device, 'CLC tables: ');
  DebugWriteDecimal(Adapter^.Clc.Count);
  DebugWrite(' (power table for encapsulation ');
  DebugWriteDecimal(Encapsulation);
  DebugWrite(')');
  SayEnd;
end;

function Send(Adapter: PMediatekAdapter; Command: LongWord; Length: Integer; Wait: Boolean): Boolean;
var
  Status: LongInt;
begin
  Result := (Length > 0) and SendMcu(@Adapter^.Device, Command, @Adapter^.CommandBuffer[0], Length, Wait, Status) and
    (Status = 0);
end;

{ __mt7921_mcu_set_clc for one table; False when the country has no
  rule in it. }
function SendClcTable(Adapter: PMediatekAdapter; Index: Integer; Code0, Code1: Char; Environment: Byte): Boolean;
var
  Position: LongWord;
  Rule: PByte;
  Capability, Config: Byte;
  Length, AnswerLength: Integer;
  Answer: array[0..127] of Byte;
  Status: LongInt;
begin
  Result := False;
  Capability := 0;
  if (Adapter^.Nic.ChipCapability and ChipCapabilityClcEvent) <> 0 then
    Capability := ClcCapabilityEvent;
  Position := 0;
  while NextClcRule(Adapter^.Clc, Index, Position, Code0, Code1, Rule) do
  begin
    FillChar(Adapter^.CommandBuffer, SizeOf(Adapter^.CommandBuffer), 0);
    Length := BuildClcCommand(@Adapter^.CommandBuffer[0], SizeOf(Adapter^.CommandBuffer), Index, Environment,
      Capability, Adapter^.PowerType, Rule);
    if Length = 0 then
      Continue;
    if Capability <> 0 then
    begin
      if SendMcuCommand(@Adapter^.Device, McuCeCommand(McuCeSetClc), @Adapter^.CommandBuffer[0], Length, True,
        Status, @Answer[0], SizeOf(Answer), AnswerLength) and ParseClcAnswer(@Answer[0], AnswerLength, Config) then
        Adapter^.ClcChannelConfig := Config;
    end
    else
      Send(Adapter, McuCeCommand(McuCeSetClc), Length, False);
    Result := True;
  end;
end;

procedure SendClc(Adapter: PMediatekAdapter; Code0, Code1: Char);
var
  Index: Integer;
begin
  for Index := 0 to ClcTableCount - 1 do
  begin
    if (Index = ClcRegulatory) or (Adapter^.Clc.Records[Index] = nil) then
      Continue;
    if not SendClcTable(Adapter, Index, Code0, Code1, EnvironmentAny) then
      SendClcTable(Adapter, Index, '0', '0', EnvironmentIndoor);
  end;
end;

{ mt76_connac_mcu_set_channel_domain with the country's channel flags. }
procedure SendDomain(Adapter: PMediatekAdapter; CountryIndex: Integer; Code0, Code1: Char);
var
  Channels: array[0..MaximumBandChannels * 3 - 1] of TDomainChannel;
  Count, Band, Index: Integer;
  Frequency: LongWord;
  Rule: PRegulatoryRule;
  Flags: LongWord;
begin
  Count := 0;
  for Band := 0 to 2 do
    for Index := 0 to Adapter^.Capabilities.Bands[Band].ChannelCount - 1 do
    begin
      Frequency := Adapter^.Capabilities.Bands[Band].Frequencies[Index];
      Rule := FindRegulatoryRule(CountryIndex, Frequency);
      if (Rule = nil) or ClcDisablesChannel(Adapter^.ClcChannelConfig, Frequency) then
        Continue;
      Flags := 0;
      if (Rule^.Flags and RegulatoryNoInitiatingRadiation) <> 0 then
        Flags := Flags or ChannelNoInitiatingRadiation;
      if (Rule^.Flags and RegulatoryDfs) <> 0 then
        Flags := Flags or ChannelRadar or ChannelNoInitiatingRadiation;
      Channels[Count].Channel := FrequencyToChannel(Frequency);
      Channels[Count].Band := Band + 1;
      Channels[Count].Flags := Flags;
      Inc(Count);
    end;
  FillChar(Adapter^.CommandBuffer, SizeOf(Adapter^.CommandBuffer), 0);
  Send(Adapter, McuCeCommand(McuCeSetChannelDomain), BuildChannelDomain(@Adapter^.CommandBuffer[0],
    SizeOf(Adapter^.CommandBuffer), Code0, Code1, Channels, Count), False);
end;

function AdapterListsChannel(Adapter: PMediatekAdapter; Band: Integer; Frequency: LongWord): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to Adapter^.Capabilities.Bands[Band].ChannelCount - 1 do
    if Adapter^.Capabilities.Bands[Band].Frequencies[Index] = Frequency then
      Exit(not ClcDisablesChannel(Adapter^.ClcChannelConfig, Frequency));
  Result := False;
end;

{ mt76_connac_mcu_set_rate_txpower. }
procedure SendRatePower(Adapter: PMediatekAdapter; CountryIndex: Integer; Code0, Code1: Char);
var
  Limits: array[0..127] of ShortInt;
  Band, Index, Batch, Length: Integer;
  Frequency: LongWord;
  Kind: LongWord;
  Rule: PRegulatoryRule;
  Last: Byte;
  Request: array[0..7] of Byte;
  Status: LongInt;
begin
  Last := RatePowerLastChannel(Adapter^.Capabilities.Bands[1].ChannelCount > 0,
    Adapter^.Capabilities.Bands[2].ChannelCount > 0);
  for Band := 1 to 3 do
  begin
    if Adapter^.Capabilities.Bands[Band - 1].ChannelCount = 0 then
      Continue;
    case Band of
      1: Kind := Band24Gigahertz;
      3: Kind := Band6Gigahertz;
    else
      Kind := Band5Gigahertz;
    end;
    for Index := 0 to RatePowerChannelCount(Band) - 1 do
    begin
      Frequency := ChannelToFrequency(RatePowerChannel(Band, Index), Kind);
      Rule := FindRegulatoryRule(CountryIndex, Frequency);
      if Rule <> nil then
        Limits[Index] := ChannelPowerLimit(AdapterListsChannel(Adapter, Band - 1, Frequency), True,
          Rule^.PowerMbm div 100)
      else
        Limits[Index] := ChannelPowerLimit(False, False, 0);
    end;
    for Batch := 0 to RatePowerBatchCount(Band) - 1 do
    begin
      Length := BuildRatePowerBatch(@Adapter^.CommandBuffer[0], SizeOf(Adapter^.CommandBuffer), Band, Batch, Code0,
        Code1, Last, Limits);
      if not Send(Adapter, McuCeCommand(McuCeSetRateTxPower), Length, False) then
      begin
        SayDevice(@Adapter^.Device, 'SET_RATE_TX_POWER was not sent');
        SayEnd;
        Exit;
      end;
      { mt76_connac_mcu_reg_rr(MT_PSE_BASE): a read to avoid a PSE buffer
        underflow. }
      FillChar(Request, SizeOf(Request), 0);
      PutLong(@Request[0], 0, PseBase);
      SendMcu(@Adapter^.Device, McuCeQuery(McuCeRegisterRead), @Request[0], SizeOf(Request), True, Status);
    end;
  end;
end;

procedure ApplyCountry(Adapter: PMediatekAdapter; Force: Boolean);
var
  CountryIndex: Integer;
  Code: array[0..1] of Char;
begin
  if not Adapter^.Running and not Force then
    Exit;
  CountryIndex := CurrentCountryIndex;
  if CountryIndex < 0 then
    CountryIndex := 0;
  Code := RegulatoryCountryAt(CountryIndex).Code;
  if not Force and Adapter^.CountrySent and (Code[0] = Adapter^.Country[0]) and (Code[1] = Adapter^.Country[1]) then
    Exit;
  Adapter^.Country := Code;
  Adapter^.CountrySent := True;
  if Adapter^.Clc.Count > 0 then
    SendClc(Adapter, Code[0], Code[1]);
  SendDomain(Adapter, CountryIndex, Code[0], Code[1]);
  SendRatePower(Adapter, CountryIndex, Code[0], Code[1]);
  SayDevice(@Adapter^.Device, 'country ');
  DebugWriteCharacter(Code[0]);
  DebugWriteCharacter(Code[1]);
  DebugWrite(' given to the firmware (CLC, channels, power limits)');
  if Adapter^.ClcChannelConfig <> $FF then
  begin
    DebugWrite(', UNII bands 0x');
    DebugWriteHex(Adapter^.ClcChannelConfig, 2);
  end;
  SayEnd;
end;

end.
