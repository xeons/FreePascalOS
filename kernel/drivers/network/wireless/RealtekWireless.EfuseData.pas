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
  What the RTL8852B's efuse and the firmware file's BB gain table give
  the receive and transmit paths: the efuse's RX gain offsets, TSSI
  offsets and thermal values (rtw8852bx_efuse, __rtw8852bx_read_efuse),
  the physical efuse's calibration bytes at 0x580 (phycap: TSSI trim,
  thermal and PA bias trim, gain compensation; __rtw8852bx_read_phycap)
  and the BB gain table's LNA/TIA gains and RPL offsets
  (rtw89_phy_config_bb_gain_ax). Pure: host tested.
}
unit RealtekWireless.EfuseData;

{$mode objfpc}

interface

uses
  RealtekWireless.ChannelPlan;

const
  RealtekPathCount = 2;
  LnaGainCount = 7;
  TiaGainCount = 2;
  RxSubchannels40 = 3;
  RxSubchannels80 = 13;
  TssiCckGroups = 6;
  TssiMcs2GhzGroups = 5;
  TssiMcs5GhzGroups = 14;
  TssiMcsGroups = TssiMcs2GhzGroups + TssiMcs5GhzGroups;
  TssiTrimGroups = 8;
  PhycapAddress = $580;
  PhycapBytes = 128;

type
  { struct rtw89_phy_bb_gain_info (the parts the AX chips use). }
  TBbGainInfo = record
    LnaGain: array[0..GainBandCount - 1, 0..RealtekPathCount - 1, 0..LnaGainCount - 1] of ShortInt;
    TiaGain: array[0..GainBandCount - 1, 0..RealtekPathCount - 1, 0..TiaGainCount - 1] of ShortInt;
    LnaGainBypass: array[0..GainBandCount - 1, 0..RealtekPathCount - 1, 0..LnaGainCount - 1] of ShortInt;
    LnaOp1db: array[0..GainBandCount - 1, 0..RealtekPathCount - 1, 0..LnaGainCount - 1] of ShortInt;
    TiaLnaOp1db: array[0..GainBandCount - 1, 0..RealtekPathCount - 1, 0..LnaGainCount] of ShortInt;
    RplOffset20: array[0..GainBandCount - 1, 0..RealtekPathCount - 1] of ShortInt;
    RplOffset40: array[0..GainBandCount - 1, 0..RealtekPathCount - 1, 0..RxSubchannels40 - 1] of ShortInt;
    RplOffset80: array[0..GainBandCount - 1, 0..RealtekPathCount - 1, 0..RxSubchannels80 - 1] of ShortInt;
    Entries: Integer;
  end;

  { rtw89_phy_efuse_gain, rtw89_tssi_info's efuse parts and
    rtw89_power_trim_info. }
  TRealtekEfuseData = record
    OffsetValid: Boolean;
    Offset: array[0..RealtekPathCount - 1, 0..GainOffsetCount - 1] of ShortInt;
    CompensationValid: Boolean;
    Compensation: array[0..RealtekPathCount - 1, 0..4] of ShortInt;
    { Read from the BB after its table (bb_sethw). }
    OffsetBase: Integer;
    RssiBase: Integer;
    Thermal: array[0..RealtekPathCount - 1] of Byte;
    TssiCck: array[0..RealtekPathCount - 1, 0..TssiCckGroups - 1] of ShortInt;
    TssiMcs: array[0..RealtekPathCount - 1, 0..TssiMcsGroups - 1] of ShortInt;
    TssiTrim: array[0..RealtekPathCount - 1, 0..TssiTrimGroups - 1] of ShortInt;
    PowerCalibrated: Boolean;
    ThermalTrimValid: Boolean;
    ThermalTrim: array[0..RealtekPathCount - 1] of Byte;
    PaBiasTrimValid: Boolean;
    PaBiasTrim: array[0..RealtekPathCount - 1] of Byte;
    CountryCode: array[0..1] of Char;
    CrystalCapacitance: Byte;
  end;

{ One pair of the BB gain table (rtw89_phy_config_bb_gain_ax). }
procedure AddBbGainPair(var Info: TBbGainInfo; Address, Data: LongWord; RfeType: Byte);
{ The RTL8852B's logical efuse map (at least 0x2E0 bytes). }
procedure ParseEfuse8852b(Logical: PByte; var Data: TRealtekEfuseData);
{ The RTL8852B's 128 phycap bytes from physical 0x580. }
procedure ParsePhycap8852b(Phycap: PByte; var Data: TRealtekEfuseData);
{ rtw8852bx_thermal_trim's register value. }
function ThermalTrimSetting(Raw: Byte): Byte;

implementation

uses
  IntelWireless.Bytes;

{ FIELD_GET_SIGNED of a 4-bit field. }
function SignedNibble(Value: Byte): ShortInt;
begin
  Value := Value and $F;
  if Value >= 8 then
    Result := ShortInt(Value) - 16
  else
    Result := Value;
end;

procedure AddBbGainPair(var Info: TBbGainInfo; Address, Data: LongWord; RfeType: Byte);
var
  Kind, Path, GainBand, ConfigType, RxStart, Width: Byte;
  Index: Integer;
begin
  Kind := Address and $FF;
  Path := (Address shr 8) and $FF;
  GainBand := (Address shr 16) and $FF;
  ConfigType := Address shr 24;
  if (GainBand >= GainBandCount) or (Path >= RealtekPathCount) then
    Exit;
  if (Address >= $F9) and (Address <= $FE) then
    Exit;
  Inc(Info.Entries);
  case ConfigType of
    0:
      case Kind of
        0: for Index := 0 to 3 do
            Info.LnaGain[GainBand, Path, Index] := ShortInt(Data shr (8 * Index));
        1: for Index := 4 to 6 do
            Info.LnaGain[GainBand, Path, Index] := ShortInt(Data shr (8 * (Index - 4)));
        2: for Index := 0 to 1 do
            Info.TiaGain[GainBand, Path, Index] := ShortInt(Data shr (8 * Index));
      end;
    1:
      begin
        RxStart := Kind and $F;
        Width := Kind shr 4;
        case Width of
          RealtekWidth20:
            Info.RplOffset20[GainBand, Path] := ShortInt(Data);
          RealtekWidth40:
            if RxStart = 0 then
              Info.RplOffset40[GainBand, Path, 0] := ShortInt(Data)
            else if RxStart = 1 then
              for Index := 0 to 1 do
                Info.RplOffset40[GainBand, Path, 1 + Index] := ShortInt(Data shr (8 * Index));
          RealtekWidth80:
            if RxStart = 0 then
              Info.RplOffset80[GainBand, Path, 0] := ShortInt(Data)
            else if RxStart = 1 then
              for Index := 0 to 3 do
                Info.RplOffset80[GainBand, Path, 1 + Index] := ShortInt(Data shr (8 * Index))
            else if RxStart = 9 then
              for Index := 0 to 1 do
                Info.RplOffset80[GainBand, Path, 9 + Index] := ShortInt(Data shr (8 * Index));
        end;
      end;
    2:
      case Kind of
        0: for Index := 0 to 3 do
            Info.LnaGainBypass[GainBand, Path, Index] := ShortInt(Data shr (8 * Index));
        1: for Index := 4 to 6 do
            Info.LnaGainBypass[GainBand, Path, Index] := ShortInt(Data shr (8 * (Index - 4)));
      end;
    3:
      case Kind of
        0: for Index := 0 to 3 do
            Info.LnaOp1db[GainBand, Path, Index] := ShortInt(Data shr (8 * Index));
        1: for Index := 4 to 6 do
            Info.LnaOp1db[GainBand, Path, Index] := ShortInt(Data shr (8 * (Index - 4)));
        2: for Index := 0 to 3 do
            Info.TiaLnaOp1db[GainBand, Path, Index] := ShortInt(Data shr (8 * Index));
        3: for Index := 4 to 7 do
            Info.TiaLnaOp1db[GainBand, Path, Index] := ShortInt(Data shr (8 * (Index - 4)));
      end;
  end;
end;

const
  { Offsets in struct rtw8852bx_efuse. }
  EfusePathATssi = $210;
  EfusePathBTssi = $23A;
  EfuseCrystal = $2B9;
  EfuseCountry = $2CB;
  EfusePathAThermal = $2D0;
  EfusePathBThermal = $2D1;
  EfuseRxGain2GhzOfdm = $2D4;
  EfuseRxGain2GhzCck = $2D6;
  EfuseRxGain5GhzLow = $2D8;
  EfuseRxGain5GhzMid = $2DA;
  EfuseRxGain5GhzHigh = $2DC;
  { In struct rtw8852bx_tssi_offset. }
  TssiCckOffset = 0;
  TssiBw40Offset = 6;
  TssiBw40Of5GhzOffset = 18;

function DecodeGain(Value: Byte; var High, Low: ShortInt): Boolean;
begin
  High := SignedNibble(Value shr 4);
  Low := SignedNibble(Value);
  Result := Value <> $FF;
end;

procedure ParseEfuse8852b(Logical: PByte; var Data: TRealtekEfuseData);
const
  GainBytes: array[0..4] of Word = (EfuseRxGain2GhzCck, EfuseRxGain2GhzOfdm, EfuseRxGain5GhzLow, EfuseRxGain5GhzMid,
    EfuseRxGain5GhzHigh);
  GainBands: array[0..4] of Byte = (GainOffset2GhzCck, GainOffset2GhzOfdm, GainOffset5GhzLow, GainOffset5GhzMid,
    GainOffset5GhzHigh);
  TssiBase: array[0..1] of Word = (EfusePathATssi, EfusePathBTssi);
var
  Index, Path: Integer;
  Valid: Boolean;
begin
  Data.CountryCode[0] := Char(Logical[EfuseCountry]);
  Data.CountryCode[1] := Char(Logical[EfuseCountry + 1]);
  Data.CrystalCapacitance := Logical[EfuseCrystal];
  Data.Thermal[0] := Logical[EfusePathAThermal];
  Data.Thermal[1] := Logical[EfusePathBThermal];
  for Path := 0 to RealtekPathCount - 1 do
  begin
    for Index := 0 to TssiCckGroups - 1 do
      Data.TssiCck[Path, Index] := ShortInt(Logical[TssiBase[Path] + TssiCckOffset + Index]);
    for Index := 0 to TssiMcs2GhzGroups - 1 do
      Data.TssiMcs[Path, Index] := ShortInt(Logical[TssiBase[Path] + TssiBw40Offset + Index]);
    for Index := 0 to TssiMcs5GhzGroups - 1 do
      Data.TssiMcs[Path, TssiMcs2GhzGroups + Index] := ShortInt(Logical[TssiBase[Path] + TssiBw40Of5GhzOffset + Index]);
  end;
  Valid := False;
  for Index := 0 to 4 do
    if DecodeGain(Logical[GainBytes[Index]], Data.Offset[0, GainBands[Index]], Data.Offset[1, GainBands[Index]]) then
      Valid := True;
  Data.OffsetValid := Valid;
end;

procedure ParsePhycap8852b(Phycap: PByte; var Data: TRealtekEfuseData);
const
  TssiTrimAddress: array[0..1] of Word = ($5D6, $5AB);
  ThermalTrimAddress: array[0..1] of Word = ($5DF, $5DC);
  PaBiasTrimAddress: array[0..1] of Word = ($5DE, $5DB);
  CompensationAddress: array[0..1, 0..4] of Word = (($5BB, $5BA, 0, $5B9, $5B8), ($590, $58F, 0, $58E, $58D));
var
  Path, Index: Integer;
  Programmed: Boolean;
  High: ShortInt;
begin
  Data.PowerCalibrated := Phycap[$5E9 - PhycapAddress] = $AA;
  Programmed := False;
  for Path := 0 to RealtekPathCount - 1 do
    for Index := 0 to TssiTrimGroups - 1 do
    begin
      Data.TssiTrim[Path, Index] := ShortInt(Phycap[TssiTrimAddress[Path] - PhycapAddress - Index]);
      if Phycap[TssiTrimAddress[Path] - PhycapAddress - Index] <> $FF then
        Programmed := True;
    end;
  if not Programmed then
    FillChar(Data.TssiTrim, SizeOf(Data.TssiTrim), 0);
  Data.ThermalTrimValid := False;
  Data.PaBiasTrimValid := False;
  for Path := 0 to RealtekPathCount - 1 do
  begin
    Data.ThermalTrim[Path] := Phycap[ThermalTrimAddress[Path] - PhycapAddress];
    if Data.ThermalTrim[Path] <> $FF then
      Data.ThermalTrimValid := True;
    Data.PaBiasTrim[Path] := Phycap[PaBiasTrimAddress[Path] - PhycapAddress];
    if Data.PaBiasTrim[Path] <> $FF then
      Data.PaBiasTrimValid := True;
  end;
  Data.CompensationValid := False;
  for Path := 0 to RealtekPathCount - 1 do
    for Index := 0 to 4 do
      if CompensationAddress[Path, Index] <> 0 then
        if DecodeGain(Phycap[CompensationAddress[Path, Index] - PhycapAddress], High,
          Data.Compensation[Path, Index]) then
          Data.CompensationValid := True;
end;

function ThermalTrimSetting(Raw: Byte): Byte;
begin
  Result := ((Raw and 1) shl 3) or ((Raw and $1F) shr 1);
end;

end.
