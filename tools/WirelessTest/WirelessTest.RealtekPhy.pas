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
  The Realtek rtw89 driver's PHY computations: the channel description
  (rtw89_chan_create's primary index and subband, rtw89_phy_get_txsc,
  rtw89_encode_chan_idx, the SCO compensation), the efuse's RX gain and
  phycap decode, the BB gain table's pairs, the PPDU status parse, and
  the transmit power words for rtw8852b_fw-2.bin's tables against
  WirelessTest.RealtekPower.inc (make-rtw89-power.py computes them the
  way rtw89 copies and reads its tables).
}
unit WirelessTest.RealtekPhy;

{$mode objfpc}{$H+}

interface

procedure TestRealtekPhy(const Folder: string);

implementation

uses
  SysUtils,
  Classes,
  TestChecks,
  RealtekWireless.FirmwareFile,
  RealtekWireless.PhyTables,
  RealtekWireless.ChannelPlan,
  RealtekWireless.EfuseData,
  RealtekWireless.PowerTables,
  RealtekWireless.PhyStatus;

{$I WirelessTest.RealtekPower.inc}

function Hex(Value: LongWord): string;
begin
  Result := '$' + IntToHex(Value, 8);
end;

procedure TestChannels;
var
  Channel: TRealtekChannel;
begin
  Check(MakeRealtekChannel(2437, 0, 20, Channel) and (Channel.Channel = 6) and (Channel.Band = RealtekBand2Ghz) and
    (Channel.PrimaryIndex = SubchannelDontCare) and (Channel.Subband = Subband2Ghz), 'rtw89 channel: 2437 MHz is channel 6');
  Check(MakeRealtekChannel(5180, 5190, 40, Channel) and (Channel.Channel = 38) and (Channel.PrimaryChannel = 36) and
    (Channel.PrimaryIndex = Subchannel20Lower) and (TransmitSubchannel(Channel, RealtekWidth20) = 2),
    'rtw89 channel: 36 below 38 at 40 MHz (lower, txsc 2)');
  Check(MakeRealtekChannel(5220, 5210, 80, Channel) and (Channel.Channel = 42) and (Channel.PrimaryChannel = 44) and
    (Channel.PrimaryIndex = Subchannel20Upper) and (TransmitSubchannel(Channel, RealtekWidth20) = 1) and
    (TransmitSubchannel(Channel, RealtekWidth40) = 9) and (Channel.PrimarySubbandIndex = 2),
    'rtw89 channel: 44 in 42 at 80 MHz (upper, txsc 1 and 9, primary subband 2)');
  Check(MakeRealtekChannel(5180, 5210, 80, Channel) and (Channel.PrimaryIndex = Subchannel20Lowest) and
    (TransmitSubchannel(Channel, RealtekWidth20) = 4), 'rtw89 channel: 36 lowest in 42 (txsc 4)');
  Check(MakeRealtekChannel(5745, 0, 20, Channel) and (Channel.Subband = Subband5GhzBand4) and
    (BbGainBandOf(Channel.Subband) = GainBand5GhzHigh) and (GainOffsetBandOf(Channel.Subband) = GainOffset5GhzHigh),
    'rtw89 channel: 149 is subband 4, the high 5 GHz gain band');
  Check(MakeRealtekChannel(5500, 0, 20, Channel) and (Channel.Subband = Subband5GhzBand3),
    'rtw89 channel: 100 is subband 3');
  Check(EncodeChannelIndex(6, RealtekBand2Ghz) = $06, 'rtw89_encode_chan_idx: 2.4 GHz channel 6');
  Check(EncodeChannelIndex(153, RealtekBand5Ghz) = $52, 'rtw89_encode_chan_idx: 5 GHz 153 = base 5, offset 2');
  Check(EncodeChannelIndex(108, RealtekBand5Ghz) = $34, 'rtw89_encode_chan_idx: 5 GHz 108 = base 3, offset 4');
  Check(EncodeChannelIndex(37, RealtekBand6Ghz) = $82, 'rtw89_encode_chan_idx: 6 GHz 37 = base 8, offset 2');
  Check((ScoCompensation(1) = 109) and (ScoCompensation(42) = 50) and (ScoCompensation(155) = 45),
    'rtw8852bx_sco_mapping');
  Check((ShiftRightSigned(-1, 1) = -1) and (ShiftRightSigned(-3, 1) = -2) and (ShiftRightSigned(5, 1) = 2) and
    (ShiftRightSigned(-8, 2) = -2), 'signed shifts round down as C''s do');
end;

procedure TestEfuseData;
var
  Logical: array[0..1535] of Byte;
  Phycap: array[0..PhycapBytes - 1] of Byte;
  Data: TRealtekEfuseData;
begin
  FillChar(Logical, SizeOf(Logical), $FF);
  FillChar(Data, SizeOf(Data), 0);
  Logical[$2D4] := $1E;
  Logical[$2D0] := $22;
  Logical[$210] := $05;
  Logical[$23A + 6] := $F0;
  ParseEfuse8852b(@Logical[0], Data);
  Check(Data.OffsetValid and (Data.Offset[0, GainOffset2GhzOfdm] = 1) and (Data.Offset[1, GainOffset2GhzOfdm] = -2),
    'rtw8852b efuse: the 2.4 GHz OFDM RX gain offsets are signed nibbles (A high, B low)');
  Check((Data.Thermal[0] = $22) and (Data.TssiCck[0, 0] = 5) and (Data.TssiMcs[1, 0] = -16),
    'rtw8852b efuse: thermal and TSSI offsets');
  FillChar(Phycap, SizeOf(Phycap), $FF);
  Phycap[$5E9 - PhycapAddress] := $AA;
  Phycap[$5DF - PhycapAddress] := $13;
  Phycap[$5BB - PhycapAddress] := $0F;
  ParsePhycap8852b(@Phycap[0], Data);
  Check(Data.PowerCalibrated and Data.ThermalTrimValid and (ThermalTrimSetting(Data.ThermalTrim[0]) = $9) and
    Data.CompensationValid and (Data.Compensation[0, 0] = -1) and not Data.PaBiasTrimValid,
    'rtw8852b phycap: power calibration, thermal trim, gain compensation');
end;

procedure KeepGain(Context: Pointer; Address, Data: LongWord);
begin
  AddBbGainPair(TBbGainInfo(Context^), Address, Data, 1);
end;

procedure TestBbGain(const Folder: string);
var
  Info: TBbGainInfo;
  Data: TBytes;
  Firmware: TRealtekFirmware;
  Pairs: PByte;
  Index, Count, Path, Written: Integer;
  Stream: TFileStream;
begin
  FillChar(Info, SizeOf(Info), 0);
  AddBbGainPair(Info, $00010100, $FCFDFEFF, 0);
  AddBbGainPair(Info, $00030001, $00070605, 0);
  AddBbGainPair(Info, $01020121, $00000302, 0);
  AddBbGainPair(Info, $01000010, $000000F8, 0);
  Check((Info.LnaGain[1, 1, 0] = -1) and (Info.LnaGain[1, 1, 3] = -4) and (Info.LnaGain[3, 0, 6] = 7) and
    (Info.RplOffset80[2, 1, 1] = 2) and (Info.RplOffset80[2, 1, 2] = 3) and (Info.RplOffset40[0, 0, 0] = -8),
    'rtw89_phy_config_bb_gain_ax: LNA gains and RPL offsets');
  if not FileExists(IncludeTrailingPathDelimiter(Folder) + 'rtw89/rtw8852b_fw-2.bin') then
    Exit;
  Stream := TFileStream.Create(IncludeTrailingPathDelimiter(Folder) + 'rtw89/rtw8852b_fw-2.bin', fmOpenRead);
  try
    SetLength(Data, Stream.Size);
    Stream.ReadBuffer(Data[0], Stream.Size);
  finally
    Stream.Free;
  end;
  ParseRealtekContainer(@Data[0], Length(Data), Firmware);
  for Index := 0 to Firmware.ElementCount - 1 do
    if (Firmware.Elements[Index].Identifier = ElementBbGain) and
      RegisterTableOf(Firmware.Elements[Index], Pairs, Count, Path) then
    begin
      FillChar(Info, SizeOf(Info), 0);
      Check(WalkPhyTable(Pairs, Count, 1, 1, @KeepGain, @Info, Written) and (Info.Entries = Written) and
        (Info.LnaGain[GainBand2Ghz, 0, 0] <> 0) and (Info.LnaGain[GainBand5GhzHigh, 1, 6] <> 0),
        'rtw8852b BB gain table: ' + IntToStr(Written) + ' pairs, LNA gains for both bands and paths');
    end;
end;

procedure TestPpduStatus;
var
  Report: array[0..63] of Byte;
  Status: TPpduStatus;
  Channel, Band: Byte;
begin
  FillChar(Report, SizeOf(Report), 0);
  { MAC info: one user (data, MAC ID valid), no RX counters, no PLCP;
    padded to 8 bytes; then the PHY status: page 12 (legacy OFDM),
    valid, 5 x 8 bytes, RSSI 100; IE01 (32 bytes) with RPL 120 and
    channel index 0x52. }
  Report[0] := 1;
  Report[8] := 3;
  Report[16] := 12 or $80;
  Report[17] := 5;
  Report[19] := 100;
  Report[20] := 90;
  Report[21] := 96;
  Report[24] := 1;
  Report[25] := 120;
  Report[26] := $52;
  Check(ParsePpduStatus(@Report[0], 56, True, Status) and Status.Valid and Status.HasData and
    Status.HasChannelIndex and (Status.ChannelIndex = $52) and (Status.RawRssi = 120) and
    (Status.RawPathRssi[0] = 110) and (RawRssiToDbm(Status.RawRssi) = -50),
    'rtw89 PPDU status: user, IE01 RPL and channel, RSSI in dBm');
  DecodeChannelIndex($52, Channel, Band);
  Check((Channel = 153) and (Band = RealtekBand5Ghz), 'rtw89_decode_chan_idx: 0x52 is 5 GHz 153');
  Report[17] := 6;
  Check(not ParsePpduStatus(@Report[0], 56, True, Status), 'rtw89 PPDU status: a length mismatch is refused');
end;

procedure CheckWords(const Words: TPowerWords; const Expected: array of LongWord; const Name: string);
var
  Index: Integer;
  Same: Boolean;
  Detail: string;
begin
  Same := True;
  Detail := '';
  for Index := 0 to High(Expected) do
    if Words[Index] <> Expected[Index] then
    begin
      Same := False;
      Detail := ' (word ' + IntToStr(Index) + ' ' + Hex(Words[Index]) + ', rtw89 ' + Hex(Expected[Index]) + ')';
      Break;
    end;
  Check(Same, Name + Detail);
end;

procedure TestPowerFor(const Firmware: TRealtekFirmware; Rfe: Byte; const ByRate2, ByRate5: array of LongWord;
  Offset2, Offset5: LongWord; const L6a, L6b, R6a, R6b, L38a, L38b, R38a, R38b, L42a, L42b, R42a, R42b, L149a, L149b,
  R149a, R149b: array of LongWord; Shape2, Shape5: Byte);
var
  Tables: TRealtekPowerTables;
  Words: TPowerWords;
  Channel: TRealtekChannel;
  Name: string;

  procedure Limits(Primary, Center, Width: LongWord; const A, B, C, D: array of LongWord; const What: string);
  begin
    MakeRealtekChannel(Primary, Center, Width, Channel);
    LimitWordsOf(Tables, Channel, 0, RegulatoryWorldwide, Words);
    CheckWords(Words, A, Name + What + ' limits, one TX');
    LimitWordsOf(Tables, Channel, 1, RegulatoryWorldwide, Words);
    CheckWords(Words, B, Name + What + ' limits, two TX');
    LimitRuWordsOf(Tables, Channel, 0, RegulatoryWorldwide, Words);
    CheckWords(Words, C, Name + What + ' RU limits, one TX');
    LimitRuWordsOf(Tables, Channel, 1, RegulatoryWorldwide, Words);
    CheckWords(Words, D, Name + What + ' RU limits, two TX');
  end;

begin
  Name := 'rtw8852b TX power RFE ' + IntToStr(Rfe) + ': ';
  ChooseRealtekPowerTables(Firmware, Rfe, Tables);
  Check(Tables.ByRate.Present and Tables.Limit[0].Present and Tables.Limit[1].Present and Tables.LimitRu[0].Present
    and Tables.LimitRu[1].Present and Tables.TxShape.Present, Name + 'every table chosen');
  ByRateWordsOf(Tables, RealtekBand2Ghz, Words);
  CheckWords(Words, ByRate2, Name + '2.4 GHz by-rate words');
  ByRateWordsOf(Tables, RealtekBand5Ghz, Words);
  CheckWords(Words, ByRate5, Name + '5 GHz by-rate words');
  Check((RateOffsetWord(Tables, RealtekBand2Ghz) = Offset2) and (RateOffsetWord(Tables, RealtekBand5Ghz) = Offset5),
    Name + 'rate offsets');
  Limits(2437, 0, 20, L6a, L6b, R6a, R6b, 'channel 6');
  Limits(5180, 5190, 40, L38a, L38b, R38a, R38b, 'channel 36/40 MHz');
  Limits(5220, 5210, 80, L42a, L42b, R42a, R42b, 'channel 44/80 MHz');
  Limits(5745, 0, 20, L149a, L149b, R149a, R149b, 'channel 149');
  Check((TxShapeIndex(Tables, RealtekBand2Ghz, RateSectionCck, RegulatoryWorldwide) = Shape2) and
    (TxShapeIndex(Tables, RealtekBand5Ghz, RateSectionOfdm, RegulatoryWorldwide) = Shape5), Name + 'transmit shapes');
end;

procedure TestPower(const Folder: string);
var
  Data: TBytes;
  Firmware: TRealtekFirmware;
  Stream: TFileStream;
  Path: string;
  Domains: array[0..2] of Byte;
begin
  Check((TxPowerReference(0, 0) = TxReference0) and (TxPowerReference(0, 12) = TxReference12),
    'rtw8852bx_bb_cal_txpwr_ref');
  Path := IncludeTrailingPathDelimiter(Folder) + 'rtw89/rtw8852b_fw-2.bin';
  if not FileExists(Path) then
  begin
    WriteLn('skip rtw89/rtw8852b_fw-2.bin (make wifi-firmware)');
    Exit;
  end;
  Stream := TFileStream.Create(Path, fmOpenRead);
  try
    SetLength(Data, Stream.Size);
    Stream.ReadBuffer(Data[0], Stream.Size);
  finally
    Stream.Free;
  end;
  ParseRealtekContainer(@Data[0], Length(Data), Firmware);
  Check(RegulatoryForCountry(Firmware, 'U', 'S', Domains) and (Domains[0] = 2) and (Domains[1] = 2) and
    (Domains[2] = 4) and RegulatoryForCountry(Firmware, 'G', 'B', Domains) and (Domains[1] = 14) and
    not RegulatoryForCountry(Firmware, #$FF, #$FF, Domains) and (Domains[0] = RegulatoryWorldwide),
    'rtw8852b REGD element: US is FCC (6 GHz NA), GB is UK, an unprogrammed efuse is worldwide');
  TestPowerFor(Firmware, 1, Rfe1ByRate2Ghz, Rfe1ByRate5Ghz, Rfe1Offset2Ghz, Rfe1Offset5Ghz, Rfe1LimitCh6Tx0,
    Rfe1LimitCh6Tx1, Rfe1LimitRuCh6Tx0, Rfe1LimitRuCh6Tx1, Rfe1LimitCh38Tx0, Rfe1LimitCh38Tx1, Rfe1LimitRuCh38Tx0,
    Rfe1LimitRuCh38Tx1, Rfe1LimitCh42Tx0, Rfe1LimitCh42Tx1, Rfe1LimitRuCh42Tx0, Rfe1LimitRuCh42Tx1,
    Rfe1LimitCh149Tx0, Rfe1LimitCh149Tx1, Rfe1LimitRuCh149Tx0, Rfe1LimitRuCh149Tx1, Rfe1Shape2GhzCck,
    Rfe1Shape5GhzOfdm);
  TestPowerFor(Firmware, 11, Rfe11ByRate2Ghz, Rfe11ByRate5Ghz, Rfe11Offset2Ghz, Rfe11Offset5Ghz, Rfe11LimitCh6Tx0,
    Rfe11LimitCh6Tx1, Rfe11LimitRuCh6Tx0, Rfe11LimitRuCh6Tx1, Rfe11LimitCh38Tx0, Rfe11LimitCh38Tx1,
    Rfe11LimitRuCh38Tx0, Rfe11LimitRuCh38Tx1, Rfe11LimitCh42Tx0, Rfe11LimitCh42Tx1, Rfe11LimitRuCh42Tx0,
    Rfe11LimitRuCh42Tx1, Rfe11LimitCh149Tx0, Rfe11LimitCh149Tx1, Rfe11LimitRuCh149Tx0, Rfe11LimitRuCh149Tx1,
    Rfe11Shape2GhzCck, Rfe11Shape5GhzOfdm);
end;

procedure TestRealtekPhy(const Folder: string);
begin
  TestChannels;
  TestEfuseData;
  TestBbGain(Folder);
  TestPpduStatus;
  TestPower(Folder);
end;

end.
