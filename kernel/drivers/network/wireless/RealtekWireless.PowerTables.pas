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

  Translated in part from Linux's rtw89 driver
  (drivers/net/wireless/realtek/rtw89), dual licensed GPL-2.0 OR
  BSD-3-Clause, used here under its BSD licence:

  Copyright (c) 2019-2025 Realtek Corporation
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
  The transmit power tables of the rtw89 firmware file's elements (the
  by-rate powers, the limits and RU limits per regulatory domain, the
  transmit shapes; fw.c's rtw89_fw_recognize_txpwr_from_elm and
  rtw89_fw_load_txpwr_*), read where rtw89 copies them into tables:
  each value looked up in the chosen element's entries (the last
  matching entry wins, as the copying makes it); and the words
  rtw89_phy_set_txpwr_byrate/offset/limit/limit_ru_ax write, and
  rtw8852bx_bb_cal_txpwr_ref's reference. Pure: host tested.
}
unit RealtekWireless.PowerTables;

{$mode objfpc}
{$pointermath on}

interface

uses
  RealtekWireless.FirmwareFile,
  RealtekWireless.ChannelPlan;

const
  ElementTxPowerByRate = 9;
  ElementTxPowerLimit2Ghz = 10;
  ElementTxPowerLimit5Ghz = 11;
  ElementTxPowerLimit6Ghz = 12;
  ElementTxPowerLimitRu2Ghz = 13;
  ElementTxPowerLimitRu5Ghz = 14;
  ElementTxPowerLimitRu6Ghz = 15;
  ElementTxShapeLimit = 16;
  ElementRegulatory = 20;

  { enum rtw89_rate_section. }
  RateSectionCck = 0;
  RateSectionOfdm = 1;
  RateSectionMcs = 2;
  RateSectionHeDcm = 3;
  RateSectionOffset = 4;

  { enum rtw89_regulation_type: the worldwide domain. }
  RegulatoryWorldwide = 0;

  { Words of each table: the by-rate powers of two streams (CCK, OFDM,
    MCS, HE DCM), rtw89_txpwr_limit_ax (40 bytes per TX count),
    rtw89_txpwr_limit_ru_ax (24). }
  ByRateWords = 11;
  LimitWords = 10;
  LimitRuWords = 6;

type
  TPowerTable = record
    Present: Boolean;
    RfeType: Byte;
    EntryBytes: Byte;
    Count: LongWord;
    Entries: PByte;
  end;

  TRealtekPowerTables = record
    ByRate: TPowerTable;
    Limit: array[0..2] of TPowerTable;
    LimitRu: array[0..2] of TPowerTable;
    TxShape: TPowerTable;
  end;

  TPowerWords = array[0..ByRateWords - 1] of LongWord;

{ rtw89_fw_recognize_txpwr_from_elm for every element: for each table
  the element of the RFE type, else the default (RFE 0). }
procedure ChooseRealtekPowerTables(const Firmware: TRealtekFirmware; RfeType: Byte; out Tables: TRealtekPowerTables);
{ The regulatory domains (2.4, 5, 6 GHz) of a country in the REGD
  element (rtw89_fw_regd_entry: alpha2, rule per band); False (and
  worldwide) when the file or the element does not name it. }
function RegulatoryForCountry(const Firmware: TRealtekFirmware; First, Second: Char; out Regulatory: array of Byte):
  Boolean;
{ rtw89_phy_read_txpwr_byrate (rf units, 1/4 dB) for band and the
  20 MHz width: Section, Nss, Index (non-OFDMA). }
function ByRatePower(const Tables: TRealtekPowerTables; Band, Section, Nss, Index: Byte): ShortInt;
{ rtw89_phy_read_txpwr_limit in MAC units (1/2 dB), the regulatory
  domain's value or the worldwide one, at most 63. }
function PowerLimit(const Tables: TRealtekPowerTables; Band, Width, TxCount, Section, Beamforming, Regulatory,
  Channel: Byte): ShortInt;
function PowerLimitRu(const Tables: TRealtekPowerTables; Band, Ru, TxCount, Regulatory, Channel: Byte): ShortInt;
{ rtw89_get_tx_shape_idx (0 without the element). }
function TxShapeIndex(const Tables: TRealtekPowerTables; Band, Section, Regulatory: Byte): Byte;
{ rtw89_channel_to_idx. }
function PowerChannelIndex(Band, Channel: Byte): Byte;
{ The words of R_AX_PWR_BY_RATE (two streams) and the value of
  R_AX_PWR_RATE_OFST_CTRL's 20 bits. }
procedure ByRateWordsOf(const Tables: TRealtekPowerTables; Band: Byte; out Words: TPowerWords);
function RateOffsetWord(const Tables: TRealtekPowerTables; Band: Byte): LongWord;
{ The LimitWords words of R_AX_PWR_LMT and LimitRuWords of
  R_AX_PWR_RU_LMT for TxCount. }
procedure LimitWordsOf(const Tables: TRealtekPowerTables; const Channel: TRealtekChannel; TxCount, Regulatory: Byte;
  out Words: TPowerWords);
procedure LimitRuWordsOf(const Tables: TRealtekPowerTables; const Channel: TRealtekChannel; TxCount,
  Regulatory: Byte; out Words: TPowerWords);
{ rtw8852bx_bb_cal_txpwr_ref: the TSSI, power and reference fields. }
function TxPowerReference(Reference: SmallInt; OffsetDecrease: Word): LongWord;

implementation

uses
  IntelWireless.Bytes,
  RealtekWireless.Descriptors;

procedure ChooseRealtekPowerTables(const Firmware: TRealtekFirmware; RfeType: Byte; out Tables: TRealtekPowerTables);
var
  Index: Integer;
  Table: ^TPowerTable;
  Body: PByte;
begin
  FillChar(Tables, SizeOf(Tables), 0);
  for Index := 0 to Firmware.ElementCount - 1 do
  begin
    case Firmware.Elements[Index].Identifier of
      ElementTxPowerByRate: Table := @Tables.ByRate;
      ElementTxPowerLimit2Ghz..ElementTxPowerLimit6Ghz:
        Table := @Tables.Limit[Firmware.Elements[Index].Identifier - ElementTxPowerLimit2Ghz];
      ElementTxPowerLimitRu2Ghz..ElementTxPowerLimitRu6Ghz:
        Table := @Tables.LimitRu[Firmware.Elements[Index].Identifier - ElementTxPowerLimitRu2Ghz];
      ElementTxShapeLimit: Table := @Tables.TxShape;
    else
      Continue;
    end;
    if Firmware.Elements[Index].ApplicationId <> 0 then
      Continue;
    Body := Firmware.Elements[Index].Body;
    if not ((Body[2] = RfeType) or ((Body[2] = 0) and ((not Table^.Present) or (Table^.RfeType = 0)))) then
      Continue;
    Table^.Present := True;
    Table^.RfeType := Body[2];
    Table^.EntryBytes := Body[3];
    Table^.Count := GetLong(Body, 4);
    Table^.Entries := Body + 8;
    if (Table^.EntryBytes = 0) or (QWord(Table^.Count) * Table^.EntryBytes > Firmware.Elements[Index].Size) then
      Table^.Present := False;
  end;
end;

{ An entry longer than the structure is taken only when the extra bytes
  are zero (__fw_txpwr_entry_acceptable). }
function RegulatoryForCountry(const Firmware: TRealtekFirmware; First, Second: Char; out Regulatory: array of Byte):
  Boolean;
var
  Index, Band: Integer;
  Number: Integer;
  Count: LongWord;
  Body, Entry: PByte;
  EntryBytes: Byte;
begin
  Result := False;
  for Band := 0 to High(Regulatory) do
    Regulatory[Band] := RegulatoryWorldwide;
  for Index := 0 to Firmware.ElementCount - 1 do
  begin
    if Firmware.Elements[Index].Identifier <> ElementRegulatory then
      Continue;
    Body := Firmware.Elements[Index].Body;
    EntryBytes := Body[3];
    Count := GetLong(Body, 4);
    if (EntryBytes < 5) or (QWord(Count) * EntryBytes > Firmware.Elements[Index].Size) then
      Continue;
    for Number := 0 to Count - 1 do
    begin
      Entry := Body + 8 + Number * EntryBytes;
      if (Char(Entry[0]) <> First) or (Char(Entry[1]) <> Second) then
        Continue;
      for Band := 0 to High(Regulatory) do
        if Band <= 2 then
          Regulatory[Band] := Entry[2 + Band];
      Exit(True);
    end;
  end;
end;

function EntryAcceptable(Entry: PByte; EntryBytes, StructureBytes: Integer): Boolean;
var
  Index: Integer;
begin
  for Index := StructureBytes to EntryBytes - 1 do
    if Entry[Index] <> 0 then
      Exit(False);
  Result := True;
end;

function EntryByte(Entry: PByte; EntryBytes, Offset: Integer): Byte;
begin
  if Offset < EntryBytes then
    Result := Entry[Offset]
  else
    Result := 0;
end;

function ByRatePower(const Tables: TRealtekPowerTables; Band, Section, Nss, Index: Byte): ShortInt;
var
  Number, Count: Integer;
  Entry: PByte;
  Shift, Length: Byte;
  Data: LongWord;
begin
  Result := 0;
  if not Tables.ByRate.Present then
    Exit;
  if Section = RateSectionCck then
    Band := RealtekBand2Ghz;
  Count := Tables.ByRate.EntryBytes;
  { rtw89_fw_txpwr_byrate_entry: band, nss, rs, shf, len, data (4),
    bw, ofdma. }
  for Number := 0 to Tables.ByRate.Count - 1 do
  begin
    Entry := Tables.ByRate.Entries + Number * Count;
    if not EntryAcceptable(Entry, Count, 11) then
      Continue;
    if (EntryByte(Entry, Count, 0) <> Band) or (EntryByte(Entry, Count, 2) <> Section) or
      (EntryByte(Entry, Count, 9) <> 0) or (EntryByte(Entry, Count, 10) <> 0) then
      Continue;
    if (Section in [RateSectionMcs, RateSectionHeDcm]) and (EntryByte(Entry, Count, 1) <> Nss) then
      Continue;
    Shift := EntryByte(Entry, Count, 3);
    Length := EntryByte(Entry, Count, 4);
    if (Index < Shift) or (Index >= Shift + Length) or (Length > 4) then
      Continue;
    Data := LongWord(EntryByte(Entry, Count, 5)) or (LongWord(EntryByte(Entry, Count, 6)) shl 8) or
      (LongWord(EntryByte(Entry, Count, 7)) shl 16) or (LongWord(EntryByte(Entry, Count, 8)) shl 24);
    Result := ShortInt(Data shr (8 * (Index - Shift)));
  end;
end;

function PowerChannelIndex(Band, Channel: Byte): Byte;
begin
  if Band = RealtekBand6Ghz then
    case Channel of
      1..29: Exit((Channel - 1) div 2);
      33..61: Exit((Channel - 3) div 2);
      65..93: Exit((Channel - 5) div 2);
      97..125: Exit((Channel - 7) div 2);
      129..157: Exit((Channel - 9) div 2);
      161..189: Exit((Channel - 11) div 2);
      193..221: Exit((Channel - 13) div 2);
      225..253: Exit((Channel - 15) div 2);
    else
      Exit(0);
    end;
  case Channel of
    1..14: Result := Channel - 1;
    36..64: Result := (Channel - 36) div 2;
    100..144: Result := (Channel - 100) div 2 + 15;
    149..177: Result := (Channel - 149) div 2 + 38;
  else
    Result := 0;
  end;
end;

{ The entry's value for a key (Key[0..KeyLength-1] the bytes before the
  value; 255 matches anything) - the last match. }
function FindLimit(const Table: TPowerTable; const Key: array of Byte; out Value: ShortInt): Boolean;
var
  Number, Index, Count: Integer;
  Entry: PByte;
  Matches: Boolean;
begin
  Result := False;
  Value := 0;
  if not Table.Present then
    Exit;
  Count := Table.EntryBytes;
  for Number := 0 to Table.Count - 1 do
  begin
    Entry := Table.Entries + Number * Count;
    if not EntryAcceptable(Entry, Count, Length(Key) + 1) then
      Continue;
    Matches := True;
    for Index := 0 to High(Key) do
      if EntryByte(Entry, Count, Index) <> Key[Index] then
      begin
        Matches := False;
        Break;
      end;
    if Matches then
    begin
      Value := ShortInt(EntryByte(Entry, Count, Length(Key)));
      Result := True;
    end;
  end;
end;

function ToMac(Value: ShortInt): ShortInt;
begin
  { rtw89_phy_txpwr_rf_to_mac (factors 2 and 1), then min with the SAR
    and 6 GHz constraints (63 when there are none). }
  Result := ShiftRightSigned(Value, 1);
  if Result > 63 then
    Result := 63;
end;

function PowerLimit(const Tables: TRealtekPowerTables; Band, Width, TxCount, Section, Beamforming, Regulatory,
  Channel: Byte): ShortInt;
var
  Value: ShortInt;
  ChannelIndex: Byte;
begin
  Result := 0;
  if Band > RealtekBand5Ghz then
    Exit;
  ChannelIndex := PowerChannelIndex(Band, Channel);
  { rtw89_fw_txpwr_lmt_2ghz/5ghz_entry: bw, nt, rs, bf, regd, ch_idx, v. }
  FindLimit(Tables.Limit[Band], [Width, TxCount, Section, Beamforming, Regulatory, ChannelIndex], Value);
  if Value = 0 then
    FindLimit(Tables.Limit[Band], [Width, TxCount, Section, Beamforming, RegulatoryWorldwide, ChannelIndex], Value);
  Result := ToMac(Value);
end;

function PowerLimitRu(const Tables: TRealtekPowerTables; Band, Ru, TxCount, Regulatory, Channel: Byte): ShortInt;
var
  Value: ShortInt;
  ChannelIndex: Byte;
begin
  Result := 0;
  if Band > RealtekBand5Ghz then
    Exit;
  ChannelIndex := PowerChannelIndex(Band, Channel);
  { rtw89_fw_txpwr_lmt_ru_2ghz/5ghz_entry: ru, nt, regd, ch_idx, v. }
  FindLimit(Tables.LimitRu[Band], [Ru, TxCount, Regulatory, ChannelIndex], Value);
  if Value = 0 then
    FindLimit(Tables.LimitRu[Band], [Ru, TxCount, RegulatoryWorldwide, ChannelIndex], Value);
  Result := ToMac(Value);
end;

function TxShapeIndex(const Tables: TRealtekPowerTables; Band, Section, Regulatory: Byte): Byte;
var
  Value: ShortInt;
begin
  if Section > RateSectionOfdm then
    Section := RateSectionOfdm;
  { rtw89_fw_tx_shape_lmt_entry: band, tx_shape_rs, regd, v, reg6_pwr. }
  if FindLimit(Tables.TxShape, [Band, Section, Regulatory], Value) then
    Result := Byte(Value)
  else
    Result := 0;
end;

function Pack(A, B, C, D: ShortInt): LongWord;
begin
  Result := LongWord(Byte(A)) or (LongWord(Byte(B)) shl 8) or (LongWord(Byte(C)) shl 16) or
    (LongWord(Byte(D)) shl 24);
end;

function ByRateMac(const Tables: TRealtekPowerTables; Band, Section, Nss, Index: Byte): ShortInt;
begin
  Result := ShiftRightSigned(ByRatePower(Tables, Band, Section, Nss, Index), 1);
end;

procedure ByRateWordsOf(const Tables: TRealtekPowerTables; Band: Byte; out Words: TPowerWords);
const
  Sections: array[0..3] of Byte = (RateSectionCck, RateSectionOfdm, RateSectionMcs, RateSectionHeDcm);
  SectionRates: array[0..3] of Byte = (4, 8, 12, 4);
  SectionStreams: array[0..3] of Byte = (1, 1, 4, 2);
var
  Count, Nss, Section, Index: Integer;
  Values: array[0..3] of ShortInt;
begin
  FillChar(Words, SizeOf(Words), 0);
  Count := 0;
  for Nss := 0 to 1 do
    for Section := 0 to 3 do
    begin
      if Nss >= SectionStreams[Section] then
        Continue;
      for Index := 0 to SectionRates[Section] - 1 do
      begin
        Values[Index mod 4] := ByRateMac(Tables, Band, Sections[Section], Nss, Index);
        if (Index + 1) mod 4 = 0 then
        begin
          Words[Count] := Pack(Values[0], Values[1], Values[2], Values[3]);
          Inc(Count);
        end;
      end;
    end;
end;

function RateOffsetWord(const Tables: TRealtekPowerTables; Band: Byte): LongWord;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 0 to 4 do
    Result := Result or ((LongWord(Byte(ByRateMac(Tables, Band, RateSectionOffset, 0, Index))) and $F) shl
      (4 * Index));
end;

procedure LimitWordsOf(const Tables: TRealtekPowerTables; const Channel: TRealtekChannel; TxCount, Regulatory: Byte;
  out Words: TPowerWords);
var
  Bytes: array[0..39] of ShortInt;
  Band, Center, Primary: Byte;

  procedure Fill(Offset: Integer; Width, Section, Number: Byte);
  var
    Beamforming: Byte;
  begin
    for Beamforming := 0 to 1 do
      Bytes[Offset + Beamforming] := PowerLimit(Tables, Band, Width, TxCount, Section, Beamforming, Regulatory,
        Number);
  end;

  procedure FillMinimum(Offset: Integer; Low, High: Byte);
  var
    Beamforming: Byte;
    A, B: ShortInt;
  begin
    for Beamforming := 0 to 1 do
    begin
      A := PowerLimit(Tables, Band, RealtekWidth40, TxCount, RateSectionMcs, Beamforming, Regulatory, Low);
      B := PowerLimit(Tables, Band, RealtekWidth40, TxCount, RateSectionMcs, Beamforming, Regulatory, High);
      if A < B then
        Bytes[Offset + Beamforming] := A
      else
        Bytes[Offset + Beamforming] := B;
    end;
  end;

var
  Index: Integer;
begin
  { struct rtw89_txpwr_limit_ax: cck_20m 0, cck_40m 2, ofdm 4, mcs_20m
    6 (8 x 2), mcs_40m 22 (4 x 2), mcs_80m 30 (2 x 2), mcs_160m 34,
    mcs_40m_0p5 36, mcs_40m_2p5 38. }
  FillChar(Bytes, SizeOf(Bytes), 0);
  Band := Channel.Band;
  Center := Channel.Channel;
  Primary := Channel.PrimaryChannel;
  case Channel.Width of
    RealtekWidth20:
      begin
        Fill(0, RealtekWidth20, RateSectionCck, Center);
        Fill(2, RealtekWidth40, RateSectionCck, Center);
        Fill(4, RealtekWidth20, RateSectionOfdm, Center);
        Fill(6, RealtekWidth20, RateSectionMcs, Center);
      end;
    RealtekWidth40:
      begin
        Fill(0, RealtekWidth20, RateSectionCck, Center - 2);
        Fill(2, RealtekWidth40, RateSectionCck, Center);
        Fill(4, RealtekWidth20, RateSectionOfdm, Primary);
        Fill(6, RealtekWidth20, RateSectionMcs, Center - 2);
        Fill(8, RealtekWidth20, RateSectionMcs, Center + 2);
        Fill(22, RealtekWidth40, RateSectionMcs, Center);
      end;
    RealtekWidth80:
      begin
        Fill(4, RealtekWidth20, RateSectionOfdm, Primary);
        Fill(6, RealtekWidth20, RateSectionMcs, Center - 6);
        Fill(8, RealtekWidth20, RateSectionMcs, Center - 2);
        Fill(10, RealtekWidth20, RateSectionMcs, Center + 2);
        Fill(12, RealtekWidth20, RateSectionMcs, Center + 6);
        Fill(22, RealtekWidth40, RateSectionMcs, Center - 4);
        Fill(24, RealtekWidth40, RateSectionMcs, Center + 4);
        Fill(30, RealtekWidth80, RateSectionMcs, Center);
        FillMinimum(36, Center - 4, Center + 4);
      end;
    RealtekWidth160:
      begin
        Fill(4, RealtekWidth20, RateSectionOfdm, Primary);
        for Index := 0 to 7 do
          Fill(6 + Index * 2, RealtekWidth20, RateSectionMcs, Center - 14 + Index * 4);
        for Index := 0 to 3 do
          Fill(22 + Index * 2, RealtekWidth40, RateSectionMcs, Center - 12 + Index * 8);
        Fill(30, RealtekWidth80, RateSectionMcs, Center - 8);
        Fill(32, RealtekWidth80, RateSectionMcs, Center + 8);
        Fill(34, RealtekWidth160, RateSectionMcs, Center);
        FillMinimum(36, Center - 4, Center + 4);
        FillMinimum(38, Center - 8, Center + 8);
      end;
  end;
  FillChar(Words, SizeOf(Words), 0);
  for Index := 0 to 9 do
    Words[Index] := Pack(Bytes[Index * 4], Bytes[Index * 4 + 1], Bytes[Index * 4 + 2], Bytes[Index * 4 + 3]);
end;

procedure LimitRuWordsOf(const Tables: TRealtekPowerTables; const Channel: TRealtekChannel; TxCount,
  Regulatory: Byte; out Words: TPowerWords);
const
  Offsets20: array[0..0] of ShortInt = (0);
  Offsets40: array[0..1] of ShortInt = (-2, 2);
  Offsets80: array[0..3] of ShortInt = (-6, -2, 2, 6);
  Offsets160: array[0..7] of ShortInt = (-14, -10, -6, -2, 2, 6, 10, 14);
var
  Bytes: array[0..23] of ShortInt;
  Ru, Index, Count: Integer;
  Offset: ShortInt;
begin
  { struct rtw89_txpwr_limit_ru_ax: ru26[8], ru52[8], ru106[8]. }
  FillChar(Bytes, SizeOf(Bytes), 0);
  case Channel.Width of
    RealtekWidth40: Count := 2;
    RealtekWidth80: Count := 4;
    RealtekWidth160: Count := 8;
  else
    Count := 1;
  end;
  for Ru := 0 to 2 do
    for Index := 0 to Count - 1 do
    begin
      case Count of
        2: Offset := Offsets40[Index];
        4: Offset := Offsets80[Index];
        8: Offset := Offsets160[Index];
      else
        Offset := Offsets20[0];
      end;
      Bytes[Ru * 8 + Index] := PowerLimitRu(Tables, Channel.Band, Ru, TxCount, Regulatory,
        Byte(Channel.Channel + Offset));
    end;
  FillChar(Words, SizeOf(Words), 0);
  for Index := 0 to 5 do
    Words[Index] := Pack(Bytes[Index * 4], Bytes[Index * 4 + 1], Bytes[Index * 4 + 2], Bytes[Index * 4 + 3]);
end;

function TxPowerReference(Reference: SmallInt; OffsetDecrease: Word): LongWord;
const
  TssiCodeAt16Dbm = $12C;
  BaseCodeAt0Db = $27;
var
  Power: SmallInt;
  BbCode: Word;
  RfCode: SmallInt;
  TssiCode: LongWord;
begin
  Power := SmallInt((Reference shl 1) + (BaseCodeAt0Db shl 3) - OffsetDecrease);
  BbCode := Word(Power) and 7;
  RfCode := (Word(Power) shr 3) and $3F;
  if RfCode < 15 then
    RfCode := 15;
  if RfCode > 63 then
    RfCode := 63;
  TssiCode := LongWord(LongInt(TssiCodeAt16Dbm) + (Reference shl 1) - (16 shl 3)) - OffsetDecrease;
  Result := ((TssiCode and $1FF) shl 18) or ((((LongWord(RfCode) shl 3) or BbCode) and $1FF) shl 9) or
    (LongWord(Reference) and $1FF);
end;

end.
