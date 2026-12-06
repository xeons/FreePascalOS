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

  Translated in part from Linux's iwlwifi driver
  (drivers/net/wireless/intel/iwlwifi), dual licensed GPL-2.0 OR
  BSD-3-Clause, used here under its BSD licence:

  Copyright (C) 2005-2014, 2018-2025 Intel Corporation
  Copyright (C) 2013-2015 Intel Mobile Communications GmbH
  Copyright (C) 2016-2017 Intel Deutschland GmbH
  All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted provided that the following conditions
  are met:

   * Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer.
   * Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in
     the documentation and/or other materials provided with the
     distribution.
   * Neither the name Intel Corporation nor the names of its
     contributors may be used to endorse or promote products derived
     from this software without specific prior written permission.

  THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
  "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
  LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
  A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
  OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
  SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
  LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
  DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
  THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
  OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
}

{
  The platform's power and regulatory tables for Intel Wi-Fi, as iwlwifi
  reads them from ACPI (fw/acpi.c) and sends them to the firmware
  (fw/regulatory.c, mvm/fw.c):

    WRDS  SAR profile 1: transmit power limits per chain and sub-band
          (revisions 0-3), and whether SAR is on;
    EWRD  SAR profiles 2-4;
    WGDS  geographic offsets (GEO profiles: per band the maximum power
          and the offsets of chains A and B; revisions 0-4);
    PPAG  per-platform antenna gain (revisions 0-5);
    WTAS  time-averaged SAR (TAS): enabled, IEC flags, countries where it
          must not be used;
    WRDD  the platform's country (iwlwifi takes only China);
    _DSM  functions of Intel's GUID F21202BF-8F78-4DC6-A5B3-1F738E285ADE:
          SRD channels, 6 GHz, 802.11ax, UNII-4, channel activation, ...
          for LARI_CONFIG_CHANGE.

  The kernel side (IntelWireless.PlatformAcpi) evaluates the methods and
  flattens each one's Wi-Fi package (domain 7) into TPlatformPackage;
  everything here is pure, checked by the host test against sample
  tables.

  Commands built: REDUCE_TX_POWER_CMD (v3-v8), PER_CHAIN_LIMIT_OFFSET_CMD
  (GEO, v1-v5), PER_PLATFORM_ANT_GAIN_CMD (PPAG v1, v5, v7, as Linux 7.3
  sends it), TAS_CONFIG (v2-v5), LARI_CONFIG_CHANGE (v1, v6, v8, v12).
}
unit IntelWireless.PowerTables;

{$mode objfpc}

interface

const
  MaximumPackageValues = 160;
  SarProfileCount = 4;
  SarChainCount = 4;
  SarSubBandCount = 12;
  GeoProfileCount = 8;
  GeoBandCount = 4;
  PpagSubBandCount = 12;
  TasBlockListMaximum = 16;
  DsmFunctionCount = 15;

  DsmQuery = 0;
  DsmDisableSrd = 1;
  DsmEnableIndonesia5G2 = 2;
  DsmEnable6E = 3;
  DsmRegulatoryConfig = 4;
  Dsm11axEnablement = 6;
  DsmEnableUnii4 = 7;
  DsmActivateChannel = 8;
  DsmForceDisableChannels = 9;
  DsmEnergyDetectionThreshold = 10;
  DsmRfiConfig = 11;
  DsmEnable11be = 12;

  { Bytes of each _DSM function's value (iwlwifi's acpi_dsm_size; 0: not
    read). }
  DsmFunctionBytes: array[0..DsmFunctionCount - 1] of Byte = (4, 1, 1, 4, 4, 0, 4, 4, 4, 4, 4, 4, 4, 4, 4);

  TableOk = 0;
  TableMissing = -1;
  TableInvalid = -2;

type
  { A method's Wi-Fi package, flattened: the table's revision (the outer
    package's first element) and the Wi-Fi package's elements, each an
    integer or not. }
  TPlatformPackage = record
    Present: Boolean;
    Revision: Int64;
    Count: Integer;
    Values: array[0..MaximumPackageValues - 1] of Int64;
    IsInteger: array[0..MaximumPackageValues - 1] of Boolean;
  end;

  TSarProfile = record
    Enabled: Boolean;
    Chains: array[0..SarChainCount - 1, 0..SarSubBandCount - 1] of Byte;
  end;

  TGeoBand = record
    Maximum: Byte;
    Chains: array[0..1] of Byte;
  end;

  TGeoProfile = record
    Bands: array[0..GeoBandCount - 1] of TGeoBand;
  end;

  TPowerTables = record
    SarProfiles: array[0..SarProfileCount - 1] of TSarProfile;
    HasWrds: Boolean;
    ReducedPowerFlags: LongWord;
    GeoEnabled: Boolean;
    GeoRevision: Integer;
    GeoProfileTotal: Integer;
    GeoProfiles: array[0..GeoProfileCount - 1] of TGeoProfile;
    PpagPresent: Boolean;
    PpagRevision: Integer;
    PpagFlags: LongWord;
    PpagGains: array[0..1, 0..PpagSubBandCount - 1] of ShortInt;
    TasPresent: Boolean;
    TasEnabled: Boolean;
    TasRevision: Integer;
    TasSelection: LongWord;
    TasBlockCount: Integer;
    TasBlockList: array[0..TasBlockListMaximum - 1] of Word;
    DsmValid: LongWord;
    DsmValues: array[0..DsmFunctionCount - 1] of LongWord;
    BiosCountry: array[0..1] of Char;
  end;

  { What the firmware lists that the encoders depend on. }
  TPowerCommandVersions = record
    ReduceTxPower: Integer;
    Geo: Integer;
    Ppag: Integer;
    Tas: Integer;
    Lari: Integer;
    ApiReduceTxPower: Boolean;
    ApiSarTableVersion: Boolean;
    CapabilityTxPowerAck: Boolean;
    CapabilitySetPpag: Boolean;
    CapabilityPpagChinaBios: Boolean;
    CapabilityTasConfig: Boolean;
    CapabilityCanadaTasUhb: Boolean;
    CapabilityChina22: Boolean;
    CapabilityRawDsm: Boolean;
    CapabilityOverride5G9ForCanada: Boolean;
    CapabilityOverrideUnii4UsCanada: Boolean;
    { The radio is HR or JF (Indonesia's 5.2 GHz switch applies). }
    RadioHrOrJf: Boolean;
  end;

procedure ClearPowerTables(out Tables: TPowerTables);

{ The parsers return TableOk, TableMissing (no package) or TableInvalid. }
function ParseWrds(const Package: TPlatformPackage; var Tables: TPowerTables): Integer;
function ParseEwrd(const Package: TPlatformPackage; var Tables: TPowerTables): Integer;
function ParseWgds(const Package: TPlatformPackage; var Tables: TPowerTables): Integer;
function ParsePpag(const Package: TPlatformPackage; var Tables: TPowerTables): Integer;
function ParseWtas(const Package: TPlatformPackage; var Tables: TPowerTables): Integer;
function ParseWrdd(const Package: TPlatformPackage; var Tables: TPowerTables): Integer;
{ A _DSM function's value (the integer, or a buffer's first bytes, little
  endian, as iwlwifi takes them). }
procedure StoreDsmValue(var Tables: TPowerTables; Func: Integer; Value: QWord);
function DsmValue(const Tables: TPowerTables; Func: Integer; out Value: LongWord): Boolean;

{ The commands: their length, or 0 when nothing is to be sent. }
function EncodeReduceTxPower(Buffer: PByte; const Versions: TPowerCommandVersions; const Tables: TPowerTables;
  ProfileA, ProfileB: Integer): Integer;
function EncodeGeoProfiles(Buffer: PByte; const Versions: TPowerCommandVersions;
  const Tables: TPowerTables): Integer;
function EncodePpag(Buffer: PByte; const Versions: TPowerCommandVersions; const Tables: TPowerTables;
  VendorApproved: Boolean): Integer;
function EncodeTas(Buffer: PByte; const Versions: TPowerCommandVersions; const Tables: TPowerTables;
  VendorApproved: Boolean): Integer;
function EncodeLari(Buffer: PByte; const Versions: TPowerCommandVersions; const Tables: TPowerTables): Integer;

{ fw/regulatory.c's lists of the system makers (SMBIOS) whose platforms
  are approved for PPAG and for TAS. }
function VendorApprovedForPpag(SystemVendor, BoardVendor: PChar): Boolean;
function VendorApprovedForTas(SystemVendor, BoardVendor: PChar): Boolean;

implementation

uses
  IntelWireless.Bytes,
  IntelWireless.Commands;

const
  WrdsSizes: array[0..3] of Integer = (2 + 2 * 5, 2 + 2 * 11, 2 + 4 * 11, 2 + 4 * 12);
  WrdsChains: array[0..3] of Integer = (2, 2, 4, 4);
  WrdsSubBands: array[0..3] of Integer = (5, 11, 11, 12);
  EwrdSizes: array[0..3] of Integer = (3 + 3 * 2 * 5, 3 + 3 * 2 * 11, 3 + 3 * 4 * 11, 3 + 3 * 4 * 12);
  EwrdSubBands: array[0..3] of Integer = (5, 11, 11, 12);
  SarEnableMask = $01;
  ReducePowerFlagsShift = 1;
  BiosMccChina = $434E;
  PpagEtsiChinaMask = 3;
  PpagRevision3Mask = $7FF;
  PpagCommandV1Mask = $03;
  PpagCommandV5Mask = $03 or $04 or $20;
  PpagEtsiMask = $01;
  PpagMinimumLow = -16;
  PpagMaximumLow = 24;
  PpagMinimumHigh = -16;
  PpagMaximumHigh = 40;
  WtasEnabledMask = $01;
  WtasOverrideIecMask = $02;
  WtasEnableIecMask = $04;
  WtasCanadaUhbMask = $8000;
  WtasUsaUhbMask = $10000;
  MccUnitedStates = $5553;
  MccCanada = $4341;
  TxPowerModeSetChains = 2;
  PerChainOffsetSetTables = 0;
  LariEtsiToPassive = $02;
  LariEtsiToDisabled = $04;
  LariIndonesia5G2 = $08;
  LariChina22 = $80;
  DsmSrdPassive = 1;
  DsmSrdDisable = 2;
  DsmIndonesiaEnable = 1;
  DsmChina22Mask = $04;
  Dsm11axAllow = $0F;
  DsmUnii4Allow = $3F;
  DsmUnii4CanadaBits = $30;
  ChannelActiveV12 = $7F;
  ChannelActiveV8 = $1F;
  Activate5G2Worldwide = $10;
  DsmForceDisableAllowed = $7FF;
  DsmEdtAllowed = $7FFFF0;

procedure ClearPowerTables(out Tables: TPowerTables);
begin
  FillChar(Tables, SizeOf(Tables), 0);
end;

function IntegerAt(const Package: TPlatformPackage; Index: Integer; out Value: Int64): Boolean;
begin
  Result := (Index >= 0) and (Index < Package.Count) and Package.IsInteger[Index];
  if Result then
    Value := Package.Values[Index]
  else
    Value := 0;
end;

{ iwl_acpi_parse_chains_table: Chains x SubBands bytes from Position;
  missing sub-bands stay 0. }
function ParseChains(const Package: TPlatformPackage; var Position: Integer; var Profile: TSarProfile;
  FirstChain, Chains, SubBands: Integer): Boolean;
var
  Chain, SubBand: Integer;
  Value: Int64;
begin
  Result := False;
  for Chain := FirstChain to FirstChain + Chains - 1 do
    for SubBand := 0 to SarSubBandCount - 1 do
      if SubBand >= SubBands then
        Profile.Chains[Chain, SubBand] := 0
      else
      begin
        if not IntegerAt(Package, Position, Value) or (Value < 0) or (Value > 255) then
          Exit;
        Profile.Chains[Chain, SubBand] := Byte(Value);
        Inc(Position);
      end;
  Result := True;
end;

function ParseWrds(const Package: TPlatformPackage; var Tables: TPowerTables): Integer;
var
  Revision, Position: Integer;
  Flags: Int64;
begin
  if not Package.Present then
    Exit(TableMissing);
  Result := TableInvalid;
  { The newest revision whose size matches, which must also be the
    revision the table says. }
  Revision := 3;
  while (Revision >= 0) and (Package.Count <> WrdsSizes[Revision]) do
    Dec(Revision);
  if (Revision < 0) or (Package.Revision <> Revision) then
    Exit;
  if not IntegerAt(Package, 1, Flags) then
    Exit;
  Tables.ReducedPowerFlags := LongWord(Flags) shr ReducePowerFlagsShift;
  Position := 2;
  if not ParseChains(Package, Position, Tables.SarProfiles[0], 0, WrdsChains[Revision], WrdsSubBands[Revision]) then
    Exit;
  Tables.SarProfiles[0].Enabled := (Flags and SarEnableMask) <> 0;
  Tables.HasWrds := True;
  Result := TableOk;
end;

function ParseEwrd(const Package: TPlatformPackage; var Tables: TPowerTables): Integer;
var
  Revision, Position, Index: Integer;
  Enabled, Profiles: Int64;
begin
  if not Package.Present then
    Exit(TableMissing);
  Result := TableInvalid;
  Revision := 3;
  while (Revision >= 0) and (Package.Count <> EwrdSizes[Revision]) do
    Dec(Revision);
  if (Revision < 0) or (Package.Revision <> Revision) then
    Exit;
  if not IntegerAt(Package, 1, Enabled) or not IntegerAt(Package, 2, Profiles) then
    Exit;
  if (Profiles < 0) or (Profiles >= SarProfileCount) then
    Exit;
  Position := 3;
  for Index := 0 to Profiles - 1 do
    if not ParseChains(Package, Position, Tables.SarProfiles[Index + 1], 0, 2, EwrdSubBands[Revision]) then
      Exit;
  { Revisions 2 and 3: the CDB chains of every profile follow. }
  if Revision >= 2 then
    for Index := 0 to Profiles - 1 do
      if not ParseChains(Package, Position, Tables.SarProfiles[Index + 1], 2, 2, EwrdSubBands[Revision]) then
        Exit;
  for Index := 0 to Profiles - 1 do
    Tables.SarProfiles[Index + 1].Enabled := Enabled <> 0;
  Result := TableOk;
end;

function ParseWgds(const Package: TPlatformPackage; var Tables: TPowerTables): Integer;
const
  { iwl_acpi_get_wgds_table's rev_data: the revisions each accepts, the
    bands, the profiles and the least profiles (0: a fixed count, no
    count in the table). }
  RevisionMasks: array[0..3] of Byte = ($10, $08, $04, $03);
  RevisionBands: array[0..3] of Integer = (4, 3, 3, 2);
  RevisionProfiles: array[0..3] of Integer = (8, 8, 3, 3);
  RevisionMinimum: array[0..3] of Integer = (3, 3, 0, 0);
var
  Row, HeaderSize, ProfileSize, MaximumSize, MinimumSize: Integer;
  Bands, Profiles, Entry, Profile, Band, Chain: Integer;
  Value: Int64;
  Found: Boolean;
begin
  if not Package.Present then
    Exit(TableMissing);
  Result := TableInvalid;
  Found := False;
  Bands := 0;
  Profiles := 0;
  Entry := 1;
  for Row := 0 to 3 do
  begin
    HeaderSize := 1 + Ord(RevisionMinimum[Row] <> 0);
    ProfileSize := 3 * RevisionBands[Row];
    MaximumSize := HeaderSize + ProfileSize * RevisionProfiles[Row];
    if RevisionMinimum[Row] = 0 then
      MinimumSize := MaximumSize
    else
      MinimumSize := HeaderSize + ProfileSize * RevisionMinimum[Row];
    if (Package.Count < MinimumSize) or (Package.Count > MaximumSize) then
      Continue;
    if (Package.Revision < 0) or (Package.Revision >= 8) or
      ((RevisionMasks[Row] and (1 shl Package.Revision)) = 0) then
      Continue;
    Bands := RevisionBands[Row];
    Profiles := RevisionProfiles[Row];
    if RevisionMinimum[Row] <> 0 then
    begin
      if not IntegerAt(Package, Entry, Value) or (Value > Profiles) or (Value < RevisionMinimum[Row]) then
        Exit;
      Inc(Entry);
      if Package.Count <> HeaderSize + ProfileSize * Profiles then
        Exit;
      Profiles := Value;
    end;
    Found := True;
    Break;
  end;
  if not Found then
    Exit(TableMissing);
  for Profile := 0 to Profiles - 1 do
    for Band := 0 to GeoBandCount - 1 do
    begin
      { Fewer bands in the table: the later ones repeat the 5 GHz one. }
      if Band >= Bands then
      begin
        Tables.GeoProfiles[Profile].Bands[Band] := Tables.GeoProfiles[Profile].Bands[1];
        Continue;
      end;
      if not IntegerAt(Package, Entry, Value) or (Value < 0) or (Value > 255) then
        Exit;
      Tables.GeoProfiles[Profile].Bands[Band].Maximum := Byte(Value);
      Inc(Entry);
      for Chain := 0 to 1 do
      begin
        if not IntegerAt(Package, Entry, Value) or (Value < 0) or (Value > 255) then
          Exit;
        Tables.GeoProfiles[Profile].Bands[Band].Chains[Chain] := Byte(Value);
        Inc(Entry);
      end;
    end;
  Tables.GeoRevision := Package.Revision;
  Tables.GeoProfileTotal := Profiles;
  Tables.GeoEnabled := True;
  Result := TableOk;
end;

function ParsePpag(const Package: TPlatformPackage; var Tables: TPowerTables): Integer;
var
  SubBands, Chain, SubBand, Entry: Integer;
  Value: Int64;
begin
  if not Package.Present then
    Exit(TableMissing);
  Result := TableInvalid;
  if Package.Count = 2 + 2 * 12 then
  begin
    if Package.Revision <> 5 then
      Exit;
    SubBands := 12;
  end
  else if Package.Count = 2 + 2 * 11 then
  begin
    if (Package.Revision < 1) or (Package.Revision > 4) then
      Exit;
    SubBands := 11;
  end
  else if Package.Count = 2 + 2 * 5 then
  begin
    if Package.Revision <> 0 then
      Exit;
    SubBands := 5;
  end
  else
    Exit(TableMissing);
  if not IntegerAt(Package, 1, Value) then
    Exit;
  Tables.PpagRevision := Package.Revision;
  { iwl_bios_get_ppag_flags. }
  if Package.Revision >= 4 then
    Tables.PpagFlags := LongWord(Value)
  else if Package.Revision < 3 then
    Tables.PpagFlags := LongWord(Value) and PpagEtsiChinaMask
  else
    Tables.PpagFlags := LongWord(Value) and PpagRevision3Mask;
  Entry := 2;
  for Chain := 0 to 1 do
    for SubBand := 0 to SubBands - 1 do
    begin
      if not IntegerAt(Package, Entry, Value) then
        Exit;
      Tables.PpagGains[Chain, SubBand] := ShortInt(Value);
      Inc(Entry);
    end;
  Tables.PpagPresent := True;
  Result := TableOk;
end;

function ParseWtas(const Package: TPlatformPackage; var Tables: TPowerTables): Integer;
var
  Selection, Count, Country: Int64;
  Index: Integer;
begin
  if not Package.Present or (Package.Count <> 3 + TasBlockListMaximum) then
    Exit(TableMissing);
  Result := TableInvalid;
  if (Package.Revision < 0) or (Package.Revision > 2) or not IntegerAt(Package, 1, Selection) then
    Exit;
  if not IntegerAt(Package, 2, Count) or (Count < 0) or (Count > TasBlockListMaximum) then
    Exit;
  for Index := 0 to Count - 1 do
  begin
    if not IntegerAt(Package, 3 + Index, Country) then
      Exit;
    Tables.TasBlockList[Index] := Word(Country);
  end;
  Tables.TasRevision := Package.Revision;
  Tables.TasSelection := LongWord(Selection);
  Tables.TasBlockCount := Count;
  Tables.TasEnabled := (Selection and WtasEnabledMask) <> 0;
  Tables.TasPresent := True;
  Result := TableOk;
end;

function ParseWrdd(const Package: TPlatformPackage; var Tables: TPowerTables): Integer;
var
  Mcc: Int64;
begin
  if not Package.Present or (Package.Count <> 2) then
    Exit(TableMissing);
  if (Package.Revision <> 0) or not IntegerAt(Package, 1, Mcc) or (Mcc <> BiosMccChina) then
    Exit(TableInvalid);
  Tables.BiosCountry[0] := Char((Mcc shr 8) and $FF);
  Tables.BiosCountry[1] := Char(Mcc and $FF);
  Result := TableOk;
end;

procedure StoreDsmValue(var Tables: TPowerTables; Func: Integer; Value: QWord);
begin
  if (Func < 0) or (Func >= DsmFunctionCount) then
    Exit;
  Tables.DsmValues[Func] := LongWord(Value);
  Tables.DsmValid := Tables.DsmValid or (LongWord(1) shl Func);
end;

function DsmValue(const Tables: TPowerTables; Func: Integer; out Value: LongWord): Boolean;
begin
  Result := (Func >= 0) and (Func < DsmFunctionCount) and ((Tables.DsmValid and (LongWord(1) shl Func)) <> 0);
  if Result then
    Value := Tables.DsmValues[Func]
  else
    Value := 0;
end;

{ --- Commands -------------------------------------------------------------- }

{ iwl_sar_fill_table for one table of two chains: 0 sent, 1 a profile
  is off (nothing to send), -1 refused. }
function FillSar(PerChain: PByte; const Tables: TPowerTables; SubBands: Integer; ProfileA, ProfileB: Integer): Integer;
var
  Profiles: array[0..1] of Integer;
  Chain, SubBand: Integer;
begin
  Profiles[0] := ProfileA;
  Profiles[1] := ProfileB;
  for Chain := 0 to 1 do
  begin
    if (Profiles[Chain] <= 0) or (Profiles[Chain] > SarProfileCount) then
      Exit(-1);
    if not Tables.SarProfiles[Profiles[Chain] - 1].Enabled then
      Exit(1);
    for SubBand := 0 to SubBands - 1 do
      PutWord(PerChain, (Chain * SubBands + SubBand) * 2, Tables.SarProfiles[Profiles[Chain] - 1].Chains[Chain, SubBand]);
  end;
  Result := 0;
end;

function EncodeReduceTxPower(Buffer: PByte; const Versions: TPowerCommandVersions; const Tables: TPowerTables;
  ProfileA, ProfileB: Integer): Integer;
var
  Length, SubBands: Integer;
const
  { iwl_dev_tx_power_cmd_v3_v8: common (set_mode, link_id,
    pwr_restriction: 10 bytes), per_band (6), then the version's part. }
  PerChainOffset = 16;
begin
  Result := 0;
  if not Tables.HasWrds then
    Exit;
  FillChar(Buffer^, 160, 0);
  PutLong(Buffer, 0, TxPowerModeSetChains);
  if Versions.ReduceTxPower = 8 then
  begin
    { v8: per_chain[2][2][11], enable_ack_reduction,
      per_chain_restriction_changed, reserved[2], timer_period, flags,
      tpc_vlp_backoff_level. }
    Length := 104;
    SubBands := 11;
    PutLong(Buffer, PerChainOffset + 2 * 2 * 11 * 2 + 8, Tables.ReducedPowerFlags);
  end
  else if Versions.ReduceTxPower >= 9 then
    { v9-v11 drop per_band; not listed by the AX210 family's firmware. }
    Exit
  else if Versions.ApiReduceTxPower then
  begin
    Length := 28;
    SubBands := 5;
  end
  else if Versions.CapabilityTxPowerAck then
  begin
    Length := 24;
    SubBands := 5;
  end
  else
  begin
    Length := 20;
    SubBands := 5;
  end;
  { iwlwifi fills one table (IWL_NUM_CHAIN_TABLES) of chains A and B. }
  if FillSar(Buffer + PerChainOffset, Tables, SubBands, ProfileA, ProfileB) <> 0 then
    Exit;
  Result := PerChainOffset + Length;
end;

function EncodeGeoProfiles(Buffer: PByte; const Versions: TPowerCommandVersions;
  const Tables: TPowerTables): Integer;
var
  Bands, Profiles, Profile, Band, Position, Length: Integer;
  TableRevision: LongWord;
  HasRevision: Boolean;
begin
  Result := 0;
  if not Tables.GeoEnabled then
    Exit;
  { iwl_geo_tx_power_profiles_cmd v1-v5: ops, table[profiles][bands] of
    iwl_per_chain_offset (max_tx_power, chain_a, chain_b), then
    table_revision from v2. }
  HasRevision := True;
  case Versions.Geo of
    5:
      begin
        Bands := 3;
        Profiles := GeoProfileCount;
      end;
    4:
      begin
        Bands := 2;
        Profiles := GeoProfileCount;
      end;
    3:
      begin
        Bands := 3;
        Profiles := 3;
      end;
  else
    begin
      Bands := 2;
      Profiles := 3;
      HasRevision := Versions.ApiSarTableVersion;
    end;
  end;
  Length := 4 + Profiles * Bands * 4;
  FillChar(Buffer^, Length + 4, 0);
  PutLong(Buffer, 0, PerChainOffsetSetTables);
  for Profile := 0 to Profiles - 1 do
    for Band := 0 to Bands - 1 do
    begin
      Position := 4 + (Profile * Bands + Band) * 4;
      PutWord(Buffer, Position, Tables.GeoProfiles[Profile].Bands[Band].Maximum);
      Buffer[Position + 2] := Tables.GeoProfiles[Profile].Bands[Band].Chains[0];
      Buffer[Position + 3] := Tables.GeoProfiles[Profile].Bands[Band].Chains[1];
    end;
  if HasRevision then
  begin
    if Tables.GeoRevision = 1 then
      TableRevision := 1
    else
      TableRevision := 0;
    PutLong(Buffer, Length, TableRevision);
    Inc(Length, 4);
  end;
  Result := Length;
end;

function PpagValueValid(const Tables: TPowerTables; Chain, SubBand: Integer): Boolean;
var
  Value: Integer;
begin
  Value := Tables.PpagGains[Chain, SubBand];
  if SubBand = 0 then
    Result := (Value <= PpagMaximumLow) and (Value >= PpagMinimumLow)
  else
    Result := (Value <= PpagMaximumHigh) and (Value >= PpagMinimumHigh);
end;

function EncodePpag(Buffer: PByte; const Versions: TPowerCommandVersions; const Tables: TPowerTables;
  VendorApproved: Boolean): Integer;
var
  SubBands, Chain, SubBand, GainOffset, Length: Integer;
  SendAlways: Boolean;
  Flags: LongWord;
begin
  Result := 0;
  if not VendorApproved or not Tables.PpagPresent or not Versions.CapabilitySetPpag then
    Exit;
  SendAlways := Versions.Ppag > 3;
  if not SendAlways and (Tables.PpagFlags = 0) then
    Exit;
  FillChar(Buffer^, 40, 0);
  case Versions.Ppag of
    1:
      begin
        { v1: flags, gain[2][5], reserved[2]. }
        SubBands := 5;
        GainOffset := 4;
        Length := 4 + 2 * 5 + 2;
        Flags := Tables.PpagFlags and PpagCommandV1Mask;
        if not Versions.CapabilityPpagChinaBios then
          Flags := Flags and PpagEtsiMask;
        PutLong(Buffer, 0, Flags);
      end;
    5:
      begin
        { v5: flags, gain[2][11], reserved[2]. }
        SubBands := 11;
        GainOffset := 4;
        Length := 4 + 2 * 11 + 2;
        PutLong(Buffer, 0, Tables.PpagFlags and PpagCommandV5Mask);
      end;
    7:
      begin
        { v7: ppag_config_info (hdr: table_source 1 = ACPI, revision;
          value), gain[2][11], reserved[2]. }
        SubBands := 11;
        GainOffset := 8;
        Length := 8 + 2 * 11 + 2;
        Buffer[0] := 1;
        Buffer[1] := Tables.PpagRevision;
        PutLong(Buffer, 4, Tables.PpagFlags);
      end;
  else
    { Linux 7.3 sends no other version. }
    Exit;
  end;
  for Chain := 0 to 1 do
    for SubBand := 0 to SubBands - 1 do
    begin
      if not SendAlways and not PpagValueValid(Tables, Chain, SubBand) then
        Exit;
      Buffer[GainOffset + Chain * SubBands + SubBand] := Byte(Tables.PpagGains[Chain, SubBand]);
    end;
  Result := Length;
end;

function AddToBlockList(var List: array of Word; var Count: Integer; Mcc: Word): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to Count - 1 do
    if List[Index] = Mcc then
      Exit(True);
  if Count >= TasBlockListMaximum then
    Exit(False);
  List[Count] := Mcc;
  Inc(Count);
  Result := True;
end;

function EncodeTas(Buffer: PByte; const Versions: TPowerCommandVersions; const Tables: TPowerTables;
  VendorApproved: Boolean): Integer;
var
  List: array[0..TasBlockListMaximum - 1] of Word;
  Count, Index: Integer;
  OverrideIec, EnableIec, UsaUhb, CanadaUhb: Byte;
const
  { iwl_tas_config_cmd_common: block_list_size, block_list_array[16]
    (32 bits each). }
  CommonBytes = 4 + 4 * TasBlockListMaximum;
begin
  Result := 0;
  if not Versions.CapabilityTasConfig or not Tables.TasPresent then
    Exit;
  if not Tables.TasEnabled and (Versions.Tas < 5) then
    Exit;
  Count := Tables.TasBlockCount;
  for Index := 0 to Count - 1 do
    List[Index] := Tables.TasBlockList[Index];
  { Not an approved maker: TAS stays off in the USA and Canada. }
  if not VendorApproved then
    if not AddToBlockList(List, Count, MccUnitedStates) or not AddToBlockList(List, Count, MccCanada) then
      Exit;
  FillChar(Buffer^, 80, 0);
  if Versions.Tas = 5 then
  begin
    { v5: block_list_size (16 bits), block_list_array[16] (16 bits),
      reserved[2], tas_config_info (hdr, value). }
    PutWord(Buffer, 0, Count);
    for Index := 0 to Count - 1 do
      PutWord(Buffer, 2 + Index * 2, List[Index]);
    Buffer[36] := 1;
    Buffer[37] := Tables.TasRevision;
    PutLong(Buffer, 40, Tables.TasSelection);
    Exit(44);
  end;
  if (Versions.Tas < 2) or (Versions.Tas > 4) then
    Exit;
  PutLong(Buffer, 0, Count);
  for Index := 0 to Count - 1 do
    PutLong(Buffer, 4 + Index * 4, List[Index]);
  { iwl_parse_tas_selection. }
  OverrideIec := 0;
  EnableIec := 0;
  UsaUhb := 0;
  CanadaUhb := 0;
  if Tables.TasRevision > 0 then
  begin
    UsaUhb := Ord((Tables.TasSelection and WtasUsaUhbMask) <> 0);
    OverrideIec := Ord((Tables.TasSelection and WtasOverrideIecMask) <> 0);
    EnableIec := Ord((Tables.TasSelection and WtasEnableIecMask) <> 0);
  end;
  if Tables.TasRevision > 1 then
    CanadaUhb := Ord((Tables.TasSelection and WtasCanadaUhbMask) <> 0);
  case Versions.Tas of
    4:
      begin
        Buffer[CommonBytes] := OverrideIec;
        Buffer[CommonBytes + 1] := EnableIec;
        Buffer[CommonBytes + 2] := UsaUhb;
        if Versions.CapabilityCanadaTasUhb and (CanadaUhb <> 0) then
          Buffer[CommonBytes + 3] := 1;
        Result := CommonBytes + 4;
      end;
    3:
      begin
        PutWord(Buffer, CommonBytes, OverrideIec);
        PutWord(Buffer, CommonBytes + 2, EnableIec);
        Result := CommonBytes + 4;
      end;
  else
    Result := CommonBytes;
  end;
end;

function EncodeLari(Buffer: PByte; const Versions: TPowerCommandVersions; const Tables: TPowerTables): Integer;
var
  Value, Bitmap: LongWord;
  Length: Integer;
  Any: Boolean;
begin
  FillChar(Buffer^, 48, 0);
  case Versions.Lari of
    12: Length := 36;
    8: Length := 28;
    6: Length := 24;
  else
    Length := 4;
  end;
  { iwl_mvm_get_lari_config_bitmap. }
  Bitmap := 0;
  if Versions.RadioHrOrJf and DsmValue(Tables, DsmEnableIndonesia5G2, Value) and (Value = DsmIndonesiaEnable) then
    Bitmap := Bitmap or LariIndonesia5G2;
  if DsmValue(Tables, DsmDisableSrd, Value) then
    if Value = DsmSrdPassive then
      Bitmap := Bitmap or LariEtsiToPassive
    else if Value = DsmSrdDisable then
      Bitmap := Bitmap or LariEtsiToDisabled;
  if Versions.CapabilityChina22 then
    if not DsmValue(Tables, DsmRegulatoryConfig, Value) or ((Value and DsmChina22Mask) <> 0) then
      Bitmap := Bitmap or LariChina22;
  PutLong(Buffer, 0, Bitmap);
  Any := Bitmap <> 0;
  { iwl_mvm_fill_lari_config: the words of iwl_lari_config_change_cmd. }
  if DsmValue(Tables, Dsm11axEnablement, Value) then
  begin
    if not Versions.CapabilityRawDsm then
      Value := Value and Dsm11axAllow;
    PutLong(Buffer, 8, Value);
    Any := Any or (Value <> 0);
  end;
  if DsmValue(Tables, DsmEnableUnii4, Value) then
  begin
    if not Versions.CapabilityRawDsm then
      Value := Value and DsmUnii4Allow;
    if not Versions.CapabilityRawDsm and (Versions.Lari < 12) and not Versions.CapabilityOverride5G9ForCanada then
      Value := Value and not LongWord(DsmUnii4CanadaBits);
    PutLong(Buffer, 12, Value);
    Any := Any or (Value <> 0);
  end;
  if DsmValue(Tables, DsmActivateChannel, Value) then
  begin
    if not Versions.CapabilityRawDsm then
      Value := Value and ChannelActiveV12;
    if not Versions.CapabilityRawDsm and (Versions.Lari < 8) then
      Value := Value and not LongWord(Activate5G2Worldwide);
    if not Versions.CapabilityRawDsm and (Versions.Lari < 12) and not Versions.CapabilityOverrideUnii4UsCanada then
      Value := Value and ChannelActiveV8;
    PutLong(Buffer, 16, Value);
    Any := Any or (Value <> 0);
  end;
  if DsmValue(Tables, DsmEnable6E, Value) then
  begin
    PutLong(Buffer, 4, Value);
    Any := Any or (Value <> 0);
  end;
  if DsmValue(Tables, DsmForceDisableChannels, Value) then
  begin
    if not Versions.CapabilityRawDsm then
      Value := Value and DsmForceDisableAllowed;
    PutLong(Buffer, 20, Value);
    Any := Any or (Value <> 0);
  end;
  if DsmValue(Tables, DsmEnergyDetectionThreshold, Value) then
  begin
    if not Versions.CapabilityRawDsm then
      Value := Value and DsmEdtAllowed;
    PutLong(Buffer, 24, Value);
    Any := Any or (Value <> 0);
  end;
  if DsmValue(Tables, DsmEnable11be, Value) then
  begin
    PutLong(Buffer, 32, Value);
    Any := Any or (Value <> 0);
  end;
  { Nothing to say: not sent (iwlwifi returns 1). }
  if not Any then
    Exit(0);
  Result := Length;
end;

{ --- Approved makers --------------------------------------------------------- }

{ DMI_MATCH: Expected anywhere in Text. }
function TextIs(Text, Expected: PChar): Boolean;
var
  Start, Index: Integer;
begin
  Result := False;
  if Text = nil then
    Exit;
  Start := 0;
  while Text[Start] <> #0 do
  begin
    Index := 0;
    while (Expected[Index] <> #0) and (Text[Start + Index] = Expected[Index]) do
      Inc(Index);
    if Expected[Index] = #0 then
      Exit(True);
    Inc(Start);
  end;
end;

function VendorApprovedForPpag(SystemVendor, BoardVendor: PChar): Boolean;
begin
  Result := TextIs(SystemVendor, 'HP') or TextIs(SystemVendor, 'SAMSUNG ELECTRONICS CO., LTD') or
    TextIs(SystemVendor, 'Microsoft Corporation') or TextIs(SystemVendor, 'ASUSTeK COMPUTER INC.') or
    TextIs(SystemVendor, 'ASUS') or TextIs(SystemVendor, 'Dell Inc.') or TextIs(SystemVendor, 'Alienware') or
    TextIs(SystemVendor, 'Razer') or TextIs(SystemVendor, 'HONOR') or TextIs(SystemVendor, 'WIKO') or
    TextIs(SystemVendor, 'XIAOMI') or
    (TextIs(SystemVendor, 'Google') and (TextIs(BoardVendor, 'HP') or TextIs(BoardVendor, 'ASUSTek COMPUTER INC.') or
    TextIs(BoardVendor, 'SAMSUNG ELECTRONICS CO., LTD')));
end;

function VendorApprovedForTas(SystemVendor, BoardVendor: PChar): Boolean;
begin
  Result := TextIs(SystemVendor, 'HP') or TextIs(SystemVendor, 'SAMSUNG ELECTRONICS CO., LTD') or
    TextIs(SystemVendor, 'LENOVO') or TextIs(SystemVendor, 'Dell Inc.') or
    TextIs(SystemVendor, 'Microsoft Corporation') or TextIs(SystemVendor, 'Acer') or
    TextIs(SystemVendor, 'ASUSTeK COMPUTER INC.') or TextIs(SystemVendor, 'ASUS') or
    TextIs(SystemVendor, 'Micro-Star International Co., Ltd.') or TextIs(SystemVendor, 'HONOR') or
    (TextIs(SystemVendor, 'Google') and TextIs(BoardVendor, 'HP'));
end;

end.
