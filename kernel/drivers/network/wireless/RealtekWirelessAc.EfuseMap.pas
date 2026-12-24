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
  The RTL8821C's efuse as rtw88 reads it, without the hardware (so the
  host test runs it):

    - rtw_dump_logical_efuse_map: the physical map's packets (a one or
      two byte header naming a block of 8 bytes and the words present)
      laid out in a 512-byte logical map that starts all 0xFF;
    - rtw8821c_read_efuse and rtw8821ce_efuse_parsing: the fields of
      struct rtw8821c_efuse (txpwr_idx_table at 0x10, channel plan at
      0xB8, RFE option at 0xCA, the PCIe MAC address at 0xD0);
    - rtw_chip_efuse_info_setup's defaults for blank (0xFF) fields and
      what it derives (BT coexistence, shared antenna, external PA/LNA);
    - rtw_dump_hw_feature's capability word and rtw_check_supported_rfe.
}
unit RealtekWirelessAc.EfuseMap;

{$mode objfpc}
{$pointermath on}

interface

const
  EfusePhysicalBytes = 512;
  EfuseLogicalBytes = 512;
  EfuseProtectedBytes = 96;
  EfuseTransmitPowerPaths = 4;
  EfuseTransmitPowerPathBytes = 42;
  EfuseTransmitPowerOffset = $10;
  Efuse2gBytes = 18;
  { The RFE options with tables (rtw8821c_rfe_defs: 0, 2, 4, 6 of 7). }
  RfeDefinitionCount = 7;
  { HW_FEATURE_LEN. }
  HardwareFeatureBytes = 13;

type
  { struct rtw_2g_txpwr_idx and rtw_5g_txpwr_idx, the 4-bit differences
    sign extended. Index 0 of the HT/VHT arrays is one stream. }
  TAcPathPower = record
    CckBase: array[0..5] of Byte;
    Bw40Base2g: array[0..4] of Byte;
    { 2.4 GHz: per stream count (1..4): OFDM, BW20, BW40, CCK diffs. }
    Ofdm2g, Bw20Diff2g, Bw40Diff2g, CckDiff2g: array[0..3] of ShortInt;
    Bw40Base5g: array[0..13] of Byte;
    Ofdm5g, Bw20Diff5g, Bw40Diff5g, Bw80Diff5g, Bw160Diff5g: array[0..3] of ShortInt;
  end;

  TAcEfuse = record
    Valid: Boolean;
    RtlId: Word;
    RfeOption: Byte;
    PackageType: Byte;
    RfeBtg: Boolean;
    RfBoardOption: Byte;
    CrystalCap: Byte;
    PaType2g, PaType5g: Byte;
    LnaType2g, LnaType5g: Byte;
    ChannelPlan: Byte;
    CountryCode: array[0..1] of Char;
    BluetoothSetting: Byte;
    Regulatory: Byte;
    ThermalMeter: Byte;
    TransmitSwing2g, TransmitSwing5g: Byte;
    BluetoothCoexistence: Boolean;
    SharedAntenna: Boolean;
    ExternalPa2g, ExternalLna2g, ExternalPa5g, ExternalLna5g: Boolean;
    Address: array[0..5] of Byte;
    AddressValid: Boolean;
    Power: array[0..EfuseTransmitPowerPaths - 1] of TAcPathPower;
  end;

  THardwareCapability = record
    Interface_: Byte;
    BandwidthField: Byte;
    { BIT(RTW_CHANNEL_WIDTH_*) (hw_bw_cap_to_bitamp). }
    Bandwidths: Byte;
    Streams: Byte;
    AntennaCount: Byte;
    Protocol: Byte;
  end;

{ rtw_dump_logical_efuse_map. False on a packet past the physical or
  logical size (Linux's -EINVAL). Logical starts filled with 0xFF. }
function BuildLogicalMap(Physical: PByte; PhysicalSize, ProtectSize: Integer; Logical: PByte;
  LogicalSize: Integer): Boolean;
{ rtw8821c_read_efuse, rtw8821ce_efuse_parsing and the defaults of
  rtw_chip_efuse_info_setup (all but the random MAC address, which the
  caller makes when AddressValid is False). }
procedure ParseLogicalMap(Logical: PByte; out Efuse: TAcEfuse);
{ rtw_check_supported_rfe. }
function RfeSupported(RfeOption: Byte): Boolean;
{ rtw8821c_rfe_defs' agc_btg_type: type 2 for RFE 2 and 4. }
function RfeUsesAgcBtgType2(RfeOption: Byte): Boolean;
{ rtw_dump_hw_feature: Report is the 13 bytes after C2HEVT's two. }
procedure ParseHardwareFeature(Report: PByte; out Capability: THardwareCapability);
{ is_valid_ether_addr. }
function ValidEthernetAddress(Address: PByte): Boolean;

implementation

uses
  IntelWireless.Bytes;

function BuildLogicalMap(Physical: PByte; PhysicalSize, ProtectSize: Integer; Logical: PByte;
  LogicalSize: Integer): Boolean;
var
  PhysicalIndex, LogicalIndex, Limit, Word_: Integer;
  Header1, Header2, Block, WordEnable: Byte;
begin
  FillChar(Logical^, LogicalSize, $FF);
  Limit := PhysicalSize - ProtectSize;
  PhysicalIndex := 0;
  while PhysicalIndex < Limit do
  begin
    Header1 := Physical[PhysicalIndex];
    Header2 := Physical[PhysicalIndex + 1];
    if (Header1 = $FF) or (((Header1 and $1F) = $0F) and (Header2 = $FF)) then
      Break;
    if (Header1 and $1F) = $0F then
    begin
      Block := ((Header2 and $F0) shr 1) or ((Header1 shr 5) and $07);
      WordEnable := Header2 and $0F;
      Inc(PhysicalIndex, 2);
    end
    else
    begin
      Block := (Header1 and $F0) shr 4;
      WordEnable := Header1 and $0F;
      Inc(PhysicalIndex, 1);
    end;
    for Word_ := 0 to 3 do
    begin
      if (WordEnable and (1 shl Word_)) <> 0 then
        Continue;
      LogicalIndex := (Integer(Block) shl 3) + (Word_ shl 1);
      if (PhysicalIndex + 1 > Limit) or (LogicalIndex + 1 > LogicalSize) then
        Exit(False);
      Logical[LogicalIndex] := Physical[PhysicalIndex];
      Logical[LogicalIndex + 1] := Physical[PhysicalIndex + 1];
      Inc(PhysicalIndex, 2);
    end;
  end;
  Result := True;
end;

{ A signed 4-bit field. }
function Nibble(Value: Byte; High: Boolean): ShortInt;
var
  Bits: Byte;
begin
  if High then
    Bits := Value shr 4
  else
    Bits := Value and $0F;
  if Bits >= 8 then
    Result := ShortInt(Integer(Bits) - 16)
  else
    Result := ShortInt(Bits);
end;

procedure ParsePathPower(Data: PByte; out Power: TAcPathPower);
var
  Index: Integer;
  Base5g: PByte;
begin
  FillChar(Power, SizeOf(Power), 0);
  { rtw_2g_txpwr_idx: cck_base[6], bw40_base[5], ht_1s_diff (ofdm low,
    bw20 high), ht_2s..4s_diff (bw20 low, bw40 high; cck low, ofdm
    high). }
  Move(Data[0], Power.CckBase, 6);
  Move(Data[6], Power.Bw40Base2g, 5);
  Power.Ofdm2g[0] := Nibble(Data[11], False);
  Power.Bw20Diff2g[0] := Nibble(Data[11], True);
  for Index := 1 to 3 do
  begin
    Power.Bw20Diff2g[Index] := Nibble(Data[12 + (Index - 1) * 2], False);
    Power.Bw40Diff2g[Index] := Nibble(Data[12 + (Index - 1) * 2], True);
    Power.CckDiff2g[Index] := Nibble(Data[13 + (Index - 1) * 2], False);
    Power.Ofdm2g[Index] := Nibble(Data[13 + (Index - 1) * 2], True);
  end;
  { rtw_5g_txpwr_idx: bw40_base[14], ht_1s_diff (ofdm low, bw20 high),
    ht_2s..4s_diff (bw20 low, bw40 high), ofdm_diff (ofdm_3s low,
    ofdm_2s high; ofdm_4s low), vht_1s..4s_diff (bw160 low, bw80
    high). }
  Base5g := Data + Efuse2gBytes;
  Move(Base5g[0], Power.Bw40Base5g, 14);
  Power.Ofdm5g[0] := Nibble(Base5g[14], False);
  Power.Bw20Diff5g[0] := Nibble(Base5g[14], True);
  for Index := 1 to 3 do
  begin
    Power.Bw20Diff5g[Index] := Nibble(Base5g[15 + Index - 1], False);
    Power.Bw40Diff5g[Index] := Nibble(Base5g[15 + Index - 1], True);
  end;
  Power.Ofdm5g[2] := Nibble(Base5g[18], False);
  Power.Ofdm5g[1] := Nibble(Base5g[18], True);
  Power.Ofdm5g[3] := Nibble(Base5g[19], False);
  for Index := 0 to 3 do
  begin
    Power.Bw160Diff5g[Index] := Nibble(Base5g[20 + Index], False);
    Power.Bw80Diff5g[Index] := Nibble(Base5g[20 + Index], True);
  end;
end;

function ValidEthernetAddress(Address: PByte): Boolean;
var
  Index: Integer;
  AnyBit: Boolean;
begin
  AnyBit := False;
  for Index := 0 to 5 do
    if Address[Index] <> 0 then
      AnyBit := True;
  Result := AnyBit and ((Address[0] and 1) = 0);
end;

procedure ParseLogicalMap(Logical: PByte; out Efuse: TAcEfuse);
var
  Path: Integer;
  PathB: TAcPathPower;
begin
  FillChar(Efuse, SizeOf(Efuse), 0);
  Efuse.Valid := True;
  Efuse.RtlId := Logical[0] or (Word(Logical[1]) shl 8);
  Efuse.RfeOption := Logical[$CA] and $1F;
  Efuse.RfBoardOption := Logical[$C1];
  Efuse.CrystalCap := Logical[$B9];
  Efuse.PaType2g := Logical[$BC];
  Efuse.PaType5g := Logical[$BC];
  Efuse.LnaType2g := Logical[$BD];
  Efuse.LnaType5g := Logical[$BF];
  Efuse.ChannelPlan := Logical[$B8];
  Efuse.CountryCode[0] := Char(Logical[$CB]);
  Efuse.CountryCode[1] := Char(Logical[$CC]);
  Efuse.BluetoothSetting := Logical[$C3];
  Efuse.Regulatory := Logical[$C1] and 7;
  Efuse.ThermalMeter := Logical[$BA];
  Efuse.TransmitSwing2g := Logical[$C6];
  Efuse.TransmitSwing5g := Logical[$C7];
  if (Logical[$CA] and $20) <> 0 then
    Efuse.PackageType := 1;
  Efuse.RfeBtg := Efuse.RfeOption in [$2, $4, $7, $A, $C, $F];
  for Path := 0 to EfuseTransmitPowerPaths - 1 do
    ParsePathPower(Logical + EfuseTransmitPowerOffset + Path * EfuseTransmitPowerPathBytes, Efuse.Power[Path]);
  if Efuse.RfeOption in [2, 4] then
  begin
    { pwr_idx_2g of path 0 from path 1. }
    ParsePathPower(Logical + EfuseTransmitPowerOffset + EfuseTransmitPowerPathBytes, PathB);
    Move(PathB.CckBase, Efuse.Power[0].CckBase, SizeOf(PathB.CckBase));
    Move(PathB.Bw40Base2g, Efuse.Power[0].Bw40Base2g, SizeOf(PathB.Bw40Base2g));
    Efuse.Power[0].Ofdm2g := PathB.Ofdm2g;
    Efuse.Power[0].Bw20Diff2g := PathB.Bw20Diff2g;
    Efuse.Power[0].Bw40Diff2g := PathB.Bw40Diff2g;
    Efuse.Power[0].CckDiff2g := PathB.CckDiff2g;
  end;
  Move(Logical[$D0], Efuse.Address, 6);

  { rtw_chip_efuse_info_setup. }
  if Efuse.CrystalCap = $FF then
    Efuse.CrystalCap := 0;
  if Efuse.PaType2g = $FF then
    Efuse.PaType2g := 0;
  if Efuse.PaType5g = $FF then
    Efuse.PaType5g := 0;
  if Efuse.LnaType2g = $FF then
    Efuse.LnaType2g := 0;
  if Efuse.LnaType5g = $FF then
    Efuse.LnaType5g := 0;
  if Efuse.ChannelPlan = $FF then
    Efuse.ChannelPlan := $7F;
  if Efuse.RfBoardOption = $FF then
    Efuse.RfBoardOption := 0;
  if (Efuse.BluetoothSetting and 1) <> 0 then
    Efuse.SharedAntenna := True;
  if Efuse.Regulatory = $FF then
    Efuse.Regulatory := 0;
  if Efuse.TransmitSwing2g = $FF then
    Efuse.TransmitSwing2g := 0;
  if Efuse.TransmitSwing5g = $FF then
    Efuse.TransmitSwing5g := 0;
  Efuse.BluetoothCoexistence := (Efuse.RfBoardOption and $E0) = $20;
  Efuse.ExternalPa2g := (Efuse.PaType2g and $10) <> 0;
  Efuse.ExternalLna2g := (Efuse.LnaType2g and $08) <> 0;
  Efuse.ExternalPa5g := (Efuse.PaType5g and $01) <> 0;
  Efuse.ExternalLna5g := (Efuse.LnaType5g and $08) <> 0;
  Efuse.AddressValid := ValidEthernetAddress(@Efuse.Address[0]);
end;

function RfeSupported(RfeOption: Byte): Boolean;
begin
  Result := (RfeOption < RfeDefinitionCount) and (RfeOption in [0, 2, 4, 6]);
end;

function RfeUsesAgcBtgType2(RfeOption: Byte): Boolean;
begin
  Result := RfeOption in [2, 4];
end;

procedure ParseHardwareFeature(Report: PByte; out Capability: THardwareCapability);
var
  Word1: LongWord;
begin
  FillChar(Capability, SizeOf(Capability), 0);
  Word1 := Report[4] or (LongWord(Report[5]) shl 8) or (LongWord(Report[6]) shl 16) or (LongWord(Report[7]) shl 24);
  Capability.Interface_ := Word1 and $0F;
  Capability.BandwidthField := (Word1 shr 16) and 7;
  Capability.Streams := (Word1 shr 19) and 3;
  Capability.AntennaCount := (Word1 shr 21) and 7;
  Capability.Protocol := (Word1 shr 26) and 3;
  { hw_bw_cap_to_bitamp: EFUSE_HW_CAP_IGNORE (0) and SUPP_BW80 (7)
    give 80/40/20, SUPP_BW40 (6) 40/20, anything else 20. }
  case Capability.BandwidthField of
    0, 7: Capability.Bandwidths := 7;
    6: Capability.Bandwidths := 3;
  else
    Capability.Bandwidths := 1;
  end;
end;

end.
