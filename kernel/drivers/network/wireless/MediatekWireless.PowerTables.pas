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
  The MT7921/MT7922's country and transmit power commands (mt7921/mcu.c
  mt7921_load_clc, __mt7921_mcu_set_clc; mt76_connac_mcu.c
  mt76_connac_mcu_rate_txpower_band, mt76_connac_mcu_build_sku,
  mt76_connac_get_ch_power):

    - the CLC tables (country limits) that ride in the RAM code file as a
      region not to download (FW_TYPE_CLC with FW_FEATURE_NON_DL): a run
      of records (length, index, version, number of countries, type),
      each a run of rules (country, type, length, data); the power table
      is kept only when its type matches the chip's encapsulation
      (MT_EE_HW_TYPE);
    - SET_CLC: one command per rule of the country, from every record
      but the regulatory one; "00" (indoor) when the country has none;
    - SET_RATE_TX_POWER: per band, batches of 8 channels from mt76's
      channel lists, each channel with its 161 rate limits (CCK, OFDM,
      HT, VHT, HE RU) in half-dB units. Without a device tree's power
      tables (PCs have none) every rate gets the channel's limit: twice
      the regulatory maximum in dBm, at most 127.

  Pure: the host test parses linux-firmware's CLC tables and checks the
  commands against mt76's layouts.
}
unit MediatekWireless.PowerTables;

{$mode objfpc}
{$pointermath on}

interface

uses
  MediatekWireless.FirmwareFile;

const
  { mt792x.h: the CLC records' indexes. }
  ClcPower = 0;
  ClcPowerExtended = 1;
  ClcBeControl = 2;
  ClcRegulatory = 3;
  ClcTableCount = 4;
  { cfg80211's environment_cap. }
  EnvironmentAny = 0;
  EnvironmentIndoor = 1;
  EnvironmentOutdoor = 2;
  { CLC_CAP_EVT_EN: the firmware answers with the UNII bands allowed. }
  ClcCapabilityEvent = $01;
  { MT792x_CHIP_CAP_CLC_EVT_EN in the NIC capabilities' chip_cap. }
  ChipCapabilityClcEvent = $01;
  { FW_TYPE_CLC. }
  RegionTypeClc = 2;

  ClcHeaderBytes = 16;
  ClcRuleHeaderBytes = 6;
  ClcRequestBytes = 76;
  { MT_SKU_POWER_LIMIT and the per-channel entry with its channel. }
  SkuLimitBytes = 161;
  SkuEntryBytes = 1 + SkuLimitBytes;
  RatePowerHeaderBytes = 44;
  RatePowerBatchChannels = 8;
  MaximumPower = 127;
  { MT_PSE_BASE: read after each batch (a PSE buffer underflow). }
  PseBase = $820C8000;

type
  { The CLC records kept from the RAM code (pointers into Data). }
  TClcTables = record
    Data: PByte;
    Records: array[0..ClcTableCount - 1] of PByte;
    Lengths: array[0..ClcTableCount - 1] of LongWord;
    Count: Integer;
  end;

{ The CLC region of a parsed RAM code (False when it has none). }
function FindClcRegion(const Firmware: TMediatekFirmware; out Offset, Length: LongWord): Boolean;
{ mt7921_load_clc's walk over the region (Data, Length bytes, kept by
  the caller): the records by index; the power table only when its type
  bit 0 equals HardwareEncapsulation. False if a record is malformed. }
function ParseClcTables(Data: PByte; Length: LongWord; HardwareEncapsulation: Byte; out Tables: TClcTables): Boolean;
{ The next rule of table Index for the country from Position (0 at the
  start; moved past it): Rule points at its header. }
function NextClcRule(const Tables: TClcTables; Index: Integer; var Position: LongWord; Code0, Code1: Char;
  out Rule: PByte): Boolean;
{ __mt7921_mcu_set_clc's request for one rule: the header and the
  rule's data. Returns the length (0 if it does not fit). }
function BuildClcCommand(Buffer: PByte; Capacity: Integer; Index, Environment, Capability, PowerType: Byte;
  Rule: PByte): Integer;
{ The answer's chan_conf (the UNII-4..8 bands allowed), after the
  event's 4-byte header. }
function ParseClcAnswer(Data: PByte; Length: Integer; out ChannelConfig: Byte): Boolean;
{ Whether a channel is in a UNII band the CLC answer did not allow
  (mt7921_regd_channel_update). }
function ClcDisablesChannel(ChannelConfig: Byte; Frequency: LongWord): Boolean;

{ mt76's channel lists for the rate power command (Band 1: 2.4 GHz, 2:
  5 GHz, 3: 6 GHz). }
function RatePowerChannelCount(Band: Byte): Integer;
function RatePowerChannel(Band: Byte; Index: Integer): Byte;
function RatePowerBatchCount(Band: Byte): Integer;
{ The last channel of the highest band the chip has (the "last
  message" marker). }
function RatePowerLastChannel(Has5Ghz, Has6Ghz: Boolean): Byte;
{ mt76_connac_get_ch_power without SAR: twice the regulatory maximum
  (dBm), at most 127; 127 for a channel the adapter does not list or
  that is disabled. }
function ChannelPowerLimit(Listed, Allowed: Boolean; MaximumDbm: LongInt): ShortInt;
{ mt76_connac_mcu_build_sku with every rate at Limit (161 bytes). }
procedure BuildSku(Sku: PByte; Band: Byte; Limit: ShortInt);
{ One SET_RATE_TX_POWER batch: Limits[i] is the limit of channel i of
  the band's list. Returns the length. }
function BuildRatePowerBatch(Buffer: PByte; Capacity: Integer; Band: Byte; Batch: Integer; Code0, Code1: Char;
  LastChannel: Byte; const Limits: array of ShortInt): Integer;

implementation

uses
  IntelWireless.Bytes,
  MediatekWireless.Messages;

const
  Channels24: array[0..13] of Byte = (1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14);
  Channels5: array[0..47] of Byte = (36, 38, 40, 42, 44, 46, 48, 50, 52, 54, 56, 58, 60, 62, 64, 100, 102, 104,
    106, 108, 110, 112, 114, 116, 118, 120, 122, 124, 126, 128, 132, 134, 136, 138, 140, 142, 144, 149, 151, 153,
    155, 157, 159, 161, 165, 169, 173, 177);
  Channels6: array[0..108] of Byte = (1, 3, 5, 7, 9, 11, 13, 15, 17, 19, 21, 23, 25, 27, 29, 33, 35, 37, 39, 41, 43,
    45, 47, 49, 51, 53, 55, 57, 59, 61, 65, 67, 69, 71, 73, 75, 77, 79, 81, 83, 85, 87, 89, 91, 93, 97, 99, 101, 103,
    105, 107, 109, 111, 113, 115, 117, 119, 121, 123, 125, 129, 131, 133, 135, 137, 139, 141, 143, 145, 147, 149,
    151, 153, 155, 157, 161, 163, 165, 167, 169, 171, 173, 175, 177, 179, 181, 183, 185, 187, 189, 193, 195, 197,
    199, 201, 203, 205, 207, 209, 211, 213, 215, 217, 219, 221, 225, 227, 229, 233);

function FindClcRegion(const Firmware: TMediatekFirmware; out Offset, Length: LongWord): Boolean;
var
  Index: Integer;
begin
  Offset := 0;
  Length := 0;
  for Index := 0 to Firmware.RegionCount - 1 do
    if Firmware.Regions[Index].Skip and (Firmware.Regions[Index].RegionType = RegionTypeClc) then
    begin
      Offset := Firmware.Regions[Index].Offset;
      Length := Firmware.Regions[Index].Length;
      Exit(Length >= ClcHeaderBytes);
    end;
  Result := False;
end;

function ParseClcTables(Data: PByte; Length: LongWord; HardwareEncapsulation: Byte; out Tables: TClcTables): Boolean;
var
  Offset, RecordLength: LongWord;
  Index: Byte;
begin
  FillChar(Tables, SizeOf(Tables), 0);
  Tables.Data := Data;
  Result := False;
  Offset := 0;
  while Offset < Length do
  begin
    if Length - Offset < ClcHeaderBytes then
      Exit;
    RecordLength := GetLong(Data, Offset);
    if (RecordLength < ClcHeaderBytes) or (RecordLength > Length - Offset) then
      Exit;
    Index := Data[Offset + 4];
    { Newer firmware may add records this driver does not use. }
    if (Index < ClcTableCount) and (Tables.Records[Index] = nil) and
      ((Index <> ClcPower) or ((Data[Offset + 7] and 1) = (HardwareEncapsulation and 1))) then
    begin
      Tables.Records[Index] := Data + Offset;
      Tables.Lengths[Index] := RecordLength;
      Inc(Tables.Count);
    end;
    Inc(Offset, RecordLength);
  end;
  Result := True;
end;

function NextClcRule(const Tables: TClcTables; Index: Integer; var Position: LongWord; Code0, Code1: Char;
  out Rule: PByte): Boolean;
var
  Clc, Candidate: PByte;
  Remaining, Size: LongWord;
begin
  Rule := nil;
  Result := False;
  if (Index < 0) or (Index >= ClcTableCount) or (Tables.Records[Index] = nil) then
    Exit;
  Clc := Tables.Records[Index];
  if Position > Tables.Lengths[Index] - ClcHeaderBytes then
    Exit;
  Remaining := Tables.Lengths[Index] - ClcHeaderBytes - Position;
  while Remaining > 16 do
  begin
    Candidate := Clc + ClcHeaderBytes + Position;
    Size := GetWord(Candidate, 4) + ClcRuleHeaderBytes;
    if Remaining < Size then
      Exit;
    Inc(Position, Size);
    Dec(Remaining, Size);
    if (Char(Candidate[0]) = Code0) and (Char(Candidate[1]) = Code1) then
    begin
      Rule := Candidate;
      Exit(True);
    end;
  end;
end;

function BuildClcCommand(Buffer: PByte; Capacity: Integer; Index, Environment, Capability, PowerType: Byte;
  Rule: PByte): Integer;
var
  DataLength: Integer;
begin
  Result := 0;
  DataLength := GetWord(Rule, 4);
  if ClcRequestBytes + DataLength > Capacity then
    Exit;
  FillChar(Buffer^, ClcRequestBytes, 0);
  Buffer[0] := 1;
  PutWord(Buffer, 2, ClcRequestBytes + DataLength);
  Buffer[4] := Index;
  Buffer[5] := Environment;
  { acpi_conf: no ACPI SAR tables are read for MediaTek yet. }
  Buffer[6] := 0;
  Buffer[7] := Capability;
  Buffer[8] := Rule[0];
  Buffer[9] := Rule[1];
  Buffer[10] := Rule[2];
  Buffer[11] := Rule[3];
  Buffer[12] := PowerType;
  { mtcl_conf: MT792X_ACPI_MTCL_INVALID as a byte. }
  Buffer[13] := $FF;
  Move(Rule[ClcRuleHeaderBytes], Buffer[ClcRequestBytes], DataLength);
  Result := ClcRequestBytes + DataLength;
end;

function ParseClcAnswer(Data: PByte; Length: Integer; out ChannelConfig: Byte): Boolean;
begin
  { mt7921_clc_info_tlv after 4 bytes: tag, len, chan_conf. }
  ChannelConfig := $FF;
  Result := Length >= 4 + 5;
  if Result then
    ChannelConfig := Data[4 + 4];
end;

function ClcDisablesChannel(ChannelConfig: Byte; Frequency: LongWord): Boolean;

  function Invalid(Bit: Integer; Low, High: LongWord): Boolean;
  begin
    Result := ((ChannelConfig and (1 shl Bit)) = 0) and (Frequency >= Low) and (Frequency <= High);
  end;

begin
  if Frequency < 5925 then
    Result := Invalid(0, 5845, 5925)
  else
    Result := Invalid(1, 5925, 6425) or Invalid(2, 6425, 6525) or Invalid(3, 6525, 6875) or
      Invalid(4, 6875, 7125);
end;

function RatePowerChannelCount(Band: Byte): Integer;
begin
  case Band of
    1: Result := Length(Channels24);
    3: Result := Length(Channels6);
  else
    Result := Length(Channels5);
  end;
end;

function RatePowerChannel(Band: Byte; Index: Integer): Byte;
begin
  case Band of
    1: Result := Channels24[Index];
    3: Result := Channels6[Index];
  else
    Result := Channels5[Index];
  end;
end;

function RatePowerBatchCount(Band: Byte): Integer;
begin
  Result := (RatePowerChannelCount(Band) + RatePowerBatchChannels - 1) div RatePowerBatchChannels;
end;

function RatePowerLastChannel(Has5Ghz, Has6Ghz: Boolean): Byte;
begin
  if Has6Ghz then
    Result := Channels6[High(Channels6)]
  else if Has5Ghz then
    Result := Channels5[High(Channels5)]
  else
    Result := Channels24[High(Channels24)];
end;

function ChannelPowerLimit(Listed, Allowed: Boolean; MaximumDbm: LongInt): ShortInt;
begin
  Result := MaximumPower;
  if Listed and Allowed and (2 * MaximumDbm < MaximumPower) then
  begin
    if 2 * MaximumDbm < -128 then
      Result := -128
    else
      Result := 2 * MaximumDbm;
  end;
end;

procedure BuildSku(Sku: PByte; Band: Byte; Limit: ShortInt);
var
  Offset, Index: Integer;
begin
  FillChar(Sku^, SkuLimitBytes, Byte(MaximumPower));
  { CCK (2.4 GHz only), OFDM, HT 20 and 40 (8 each, then MCS 32), VHT
    (10 rates in each 12-byte stream block), HE (7 RU sizes of 12). }
  if Band = 1 then
    FillChar(Sku^, 4, Byte(Limit));
  FillChar(Sku[4], 8 + 16 + 1, Byte(Limit));
  Offset := 4 + 8 + 16 + 1;
  for Index := 0 to 3 do
  begin
    FillChar(Sku[Offset], 10, Byte(Limit));
    Inc(Offset, 12);
  end;
  FillChar(Sku[Offset], 7 * 12, Byte(Limit));
end;

function BuildRatePowerBatch(Buffer: PByte; Capacity: Integer; Band: Byte; Batch: Integer; Code0, Code1: Char;
  LastChannel: Byte; const Limits: array of ShortInt): Integer;
var
  Count, First, Index: Integer;
  Entry: PByte;
  Channel: Byte;
begin
  Result := 0;
  First := Batch * RatePowerBatchChannels;
  Count := RatePowerChannelCount(Band) - First;
  if Count > RatePowerBatchChannels then
    Count := RatePowerBatchChannels;
  if (Count <= 0) or (RatePowerHeaderBytes + Count * SkuEntryBytes > Capacity) then
    Exit;
  FillChar(Buffer^, RatePowerHeaderBytes, 0);
  Buffer[4] := Count;
  Buffer[5] := Band;
  Buffer[8] := Ord(Code0);
  Buffer[9] := Ord(Code1);
  for Index := 0 to Count - 1 do
  begin
    Channel := RatePowerChannel(Band, First + Index);
    { last_msg: whether the batch's last channel is the last one. }
    Buffer[6] := Ord(Channel = LastChannel);
    Entry := Buffer + RatePowerHeaderBytes + Index * SkuEntryBytes;
    Entry[0] := Channel;
    if First + Index <= High(Limits) then
      BuildSku(Entry + 1, Band, Limits[First + Index])
    else
      BuildSku(Entry + 1, Band, MaximumPower);
  end;
  Result := RatePowerHeaderBytes + Count * SkuEntryBytes;
end;

end.
