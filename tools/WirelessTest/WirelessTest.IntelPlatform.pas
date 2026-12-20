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
  The Intel driver's platform tables: sample WRDS, EWRD, WGDS, PPAG,
  WTAS, WRDD packages and _DSM values (laid out as Intel's BIOS
  specification and iwlwifi's fw/acpi.c read them) parsed, and the
  commands built from them checked against iwlwifi's layouts; SMBIOS
  makers' names.
}
unit WirelessTest.IntelPlatform;

{$mode objfpc}{$H+}

interface

procedure TestIntelPlatform;

implementation

uses
  SysUtils,
  TestChecks,
  IntelWireless.Commands,
  IntelWireless.PowerTables,
  Firmware.SmbiosStrings;

{$i WirelessTest.IntelLayouts.inc}

var
  Buffer: TCommandBuffer;

procedure MakePackage(out Package: TPlatformPackage; Revision: Integer; const Values: array of Int64);
var
  Index: Integer;
begin
  FillChar(Package, SizeOf(Package), 0);
  Package.Present := True;
  Package.Revision := Revision;
  Package.Count := Length(Values);
  for Index := 0 to High(Values) do
  begin
    Package.Values[Index] := Values[Index];
    Package.IsInteger[Index] := True;
  end;
end;

{ A WRDS of revision 2: domain 7, flags (SAR on, reduced power flags 2),
  4 chains x 11 sub-bands; chain A counts up from 100, the others from
  120, 140, 160. }
procedure MakeWrds(out Package: TPlatformPackage);
var
  Values: array[0..2 + 44 - 1] of Int64;
  Chain, SubBand: Integer;
begin
  Values[0] := 7;
  Values[1] := 1 or (2 shl 1);
  for Chain := 0 to 3 do
    for SubBand := 0 to 10 do
      Values[2 + Chain * 11 + SubBand] := 100 + Chain * 20 + SubBand;
  MakePackage(Package, 2, Values);
end;

function FirmwareVersions89: TPowerCommandVersions;
begin
  { What iwlwifi-ty-a0-gf-a0-89.ucode lists. }
  FillChar(Result, SizeOf(Result), 0);
  Result.ReduceTxPower := 8;
  Result.Geo := 5;
  Result.Ppag := 5;
  Result.Tas := 4;
  Result.Lari := 8;
  Result.ApiReduceTxPower := True;
  Result.ApiSarTableVersion := True;
  Result.CapabilitySetPpag := True;
  Result.CapabilityTasConfig := True;
end;

procedure TestSar;
var
  Package: TPlatformPackage;
  Tables: TPowerTables;
  Versions: TPowerCommandVersions;
  Values: array[0..3 + 3 * 2 * 11 * 2 - 1] of Int64;
  Index, Length, PerChain: Integer;
begin
  ClearPowerTables(Tables);
  MakeWrds(Package);
  Check(ParseWrds(Package, Tables) = TableOk, 'WRDS revision 2 parses');
  Check(Tables.SarProfiles[0].Enabled and (Tables.ReducedPowerFlags = 2) and
    (Tables.SarProfiles[0].Chains[1, 10] = 130) and (Tables.SarProfiles[0].Chains[3, 0] = 160),
    'WRDS: SAR on, the flags, four chains of eleven sub-bands');
  Package.Revision := 1;
  Check(ParseWrds(Package, Tables) = TableInvalid, 'a WRDS whose revision does not fit its size is refused');
  MakeWrds(Package);
  Package.IsInteger[5] := False;
  Check(ParseWrds(Package, Tables) = TableInvalid, 'a WRDS with something else than an integer is refused');
  { EWRD revision 2: enabled, 2 profiles, then the non-CDB and CDB
    chains (11 sub-bands). }
  FillChar(Values, SizeOf(Values), 0);
  Values[0] := 7;
  Values[1] := 1;
  Values[2] := 2;
  for Index := 3 to High(Values) do
    Values[Index] := Index;
  MakePackage(Package, 2, Values);
  Check(ParseEwrd(Package, Tables) = TableOk, 'EWRD revision 2 parses');
  Check(Tables.SarProfiles[1].Enabled and Tables.SarProfiles[2].Enabled and not Tables.SarProfiles[3].Enabled and
    (Tables.SarProfiles[1].Chains[0, 0] = 3) and (Tables.SarProfiles[2].Chains[0, 0] = 25) and
    (Tables.SarProfiles[1].Chains[2, 0] = 47), 'EWRD: profiles 2 and 3, their CDB chains after');
  { REDUCE_TX_POWER v8 with profile 1 on both chains. }
  MakeWrds(Package);
  ParseWrds(Package, Tables);
  Versions := FirmwareVersions89;
  Length := EncodeReduceTxPower(@Buffer[0], Versions, Tables, 1, 1);
  Check(Length = IwlSize_iwl_dev_tx_power_cmd_v3_v8, 'REDUCE_TX_POWER v8 is ' + IntToStr(IwlSize_iwl_dev_tx_power_cmd_v3_v8) +
    ' bytes (got ' + IntToStr(Length) + ')');
  Check(GetLong(@Buffer[0], IwlAt_iwl_dev_tx_power_cmd_v3_v8_common) = 2, 'REDUCE_TX_POWER: set_mode SET_CHAINS');
  PerChain := IwlAt_iwl_dev_tx_power_cmd_v3_v8_v8_per_chain;
  Check((GetWord(@Buffer[0], PerChain) = 100) and (GetWord(@Buffer[0], PerChain + 10 * 2) = 110) and
    (GetWord(@Buffer[0], PerChain + 11 * 2) = 120), 'REDUCE_TX_POWER: chain A then chain B of profile 1');
  Check(GetLong(@Buffer[0], IwlAt_iwl_dev_tx_power_cmd_v3_v8_v8_flags) = 2, 'REDUCE_TX_POWER v8: the WRDS flags');
  Versions.ReduceTxPower := 6;
  Check(EncodeReduceTxPower(@Buffer[0], Versions, Tables, 1, 1) = IwlAt_iwl_dev_tx_power_cmd_v3_v8_per_band + 6 +
    IwlSize_iwl_dev_tx_power_cmd_v5, 'REDUCE_TX_POWER v6 is the v5 layout (older firmware)');
  Tables.SarProfiles[0].Enabled := False;
  Check(EncodeReduceTxPower(@Buffer[0], FirmwareVersions89, Tables, 1, 1) = 0,
    'with SAR off in WRDS nothing is sent');
end;

procedure TestGeo;
var
  Package: TPlatformPackage;
  Tables: TPowerTables;
  Values: array[0..2 + 3 * 3 * 8 - 1] of Int64;
  Index, Length: Integer;
begin
  { WGDS revision 3: domain, 8 profiles' count of 4 valid, 3 bands x
    (max, chain A, chain B) each. }
  ClearPowerTables(Tables);
  Values[0] := 7;
  Values[1] := 4;
  for Index := 2 to High(Values) do
    Values[Index] := Index;
  MakePackage(Package, 3, Values);
  Check(ParseWgds(Package, Tables) = TableOk, 'WGDS revision 3 parses');
  Check((Tables.GeoProfileTotal = 4) and (Tables.GeoProfiles[0].Bands[0].Maximum = 2) and
    (Tables.GeoProfiles[0].Bands[2].Chains[1] = 10) and (Tables.GeoProfiles[1].Bands[0].Maximum = 11) and
    (Tables.GeoProfiles[0].Bands[3].Maximum = Tables.GeoProfiles[0].Bands[1].Maximum),
    'WGDS: four profiles, three bands, the fourth band copies 5 GHz');
  Length := EncodeGeoProfiles(@Buffer[0], FirmwareVersions89, Tables);
  Check(Length = IwlSize_iwl_geo_tx_power_profiles_cmd_v5, 'PER_CHAIN_LIMIT_OFFSET v5 is ' +
    IntToStr(IwlSize_iwl_geo_tx_power_profiles_cmd_v5) + ' bytes (got ' + IntToStr(Length) + ')');
  Check((GetWord(@Buffer[0], IwlAt_iwl_geo_tx_power_profiles_cmd_v5_table) = 2) and
    (Buffer[IwlAt_iwl_geo_tx_power_profiles_cmd_v5_table + 2 * IwlSize_iwl_per_chain_offset +
    IwlAt_iwl_per_chain_offset_chain_b] = 10), 'GEO: profile 1''s bands in the table');
  Check(GetLong(@Buffer[0], IwlAt_iwl_geo_tx_power_profiles_cmd_v5_table_revision) = 0, 'GEO: table_revision 0');
  { The 3-profile revision 2 for older firmware (v3). }
  FillChar(Values, SizeOf(Values), 0);
  Values[0] := 7;
  MakePackage(Package, 2, Slice(Values, 1 + 3 * 3 * 3));
  ClearPowerTables(Tables);
  Check(ParseWgds(Package, Tables) = TableOk, 'WGDS revision 2 (three profiles) parses');
  Tables.GeoEnabled := True;
  Check(EncodeGeoProfiles(@Buffer[0], FirmwareVersions89, Tables) = IwlSize_iwl_geo_tx_power_profiles_cmd_v5,
    'GEO v5 from a three-profile table');
end;

procedure TestPpagTasLari;
var
  Package: TPlatformPackage;
  Tables: TPowerTables;
  Versions: TPowerCommandVersions;
  Values: array[0..2 + 2 * 11 - 1] of Int64;
  Tas: array[0..3 + 16 - 1] of Int64;
  Index: Integer;
begin
  ClearPowerTables(Tables);
  Values[0] := 7;
  Values[1] := $3F;
  for Index := 2 to High(Values) do
    Values[Index] := Index;
  MakePackage(Package, 2, Values);
  Check(ParsePpag(Package, Tables) = TableOk, 'PPAG revision 2 parses');
  Check(Tables.PpagFlags = 3, 'PPAG revision 2 keeps only the ETSI and China flags');
  Check(EncodePpag(@Buffer[0], FirmwareVersions89, Tables, True) = IwlSize_iwl_ppag_table_cmd_v5,
    'PER_PLATFORM_ANT_GAIN v5 is the size of iwl_ppag_table_cmd.v5');
  Check((GetLong(@Buffer[0], 0) = 3) and (Buffer[4] = 2) and (Buffer[4 + 11] = 13), 'PPAG v5: flags, gains');
  Check(EncodePpag(@Buffer[0], FirmwareVersions89, Tables, False) = 0, 'PPAG is not sent for other makers');
  Versions := FirmwareVersions89;
  Versions.Ppag := 4;
  Check(EncodePpag(@Buffer[0], Versions, Tables, True) = 0, 'PPAG v4 is not sent (Linux 7.3 does not)');

  FillChar(Tas, SizeOf(Tas), 0);
  Tas[0] := 7;
  Tas[1] := 1 or $02 or $10000;
  Tas[2] := 1;
  Tas[3] := $4652;
  MakePackage(Package, 1, Tas);
  Check(ParseWtas(Package, Tables) = TableOk, 'WTAS revision 1 parses');
  Check(EncodeTas(@Buffer[0], FirmwareVersions89, Tables, True) = IwlSize_iwl_tas_config_cmd_v2_v4_common +
    IwlSize_iwl_tas_config_cmd_v2_v4_v4,
    'TAS_CONFIG v4 is the common part and four bytes');
  Check((GetLong(@Buffer[0], IwlAt_iwl_tas_config_cmd_v2_v4_common_block_list_size) = 1) and
    (GetLong(@Buffer[0], IwlAt_iwl_tas_config_cmd_v2_v4_common_block_list_array) = $4652) and
    (Buffer[IwlAt_iwl_tas_config_cmd_v2_v4_v4_override_tas_iec] = 1) and
    (Buffer[IwlAt_iwl_tas_config_cmd_v2_v4_v4_usa_tas_uhb_allowed] = 1), 'TAS v4: the blocked country, IEC, USA UHB');
  EncodeTas(@Buffer[0], FirmwareVersions89, Tables, False);
  Check(GetLong(@Buffer[0], 0) = 3, 'TAS for other makers blocks the USA and Canada too');

  StoreDsmValue(Tables, DsmDisableSrd, 1);
  StoreDsmValue(Tables, DsmEnable6E, $55);
  StoreDsmValue(Tables, Dsm11axEnablement, $FF);
  Check(EncodeLari(@Buffer[0], FirmwareVersions89, Tables) = IwlSize_iwl_lari_config_change_cmd_v8,
    'LARI_CONFIG_CHANGE v8 is the size of iwl_lari_config_change_cmd_v8');
  Check((GetLong(@Buffer[0], IwlAt_iwl_lari_config_change_cmd_config_bitmap) = 2) and
    (GetLong(@Buffer[0], IwlAt_iwl_lari_config_change_cmd_oem_uhb_allow_bitmap) = $55) and
    (GetLong(@Buffer[0], IwlAt_iwl_lari_config_change_cmd_oem_11ax_allow_bitmap) = $0F),
    'LARI: SRD passive, 6 GHz, 11ax masked to its bits');
  Check(IwlSize_iwl_lari_config_change_cmd_v8 = 28, 'iwl_lari_config_change_cmd_v8 is 28 bytes');
  ClearPowerTables(Tables);
  Check(EncodeLari(@Buffer[0], FirmwareVersions89, Tables) = 0, 'no _DSM: LARI is not sent');

  FillChar(Values, SizeOf(Values), 0);
  MakePackage(Package, 0, [7, $434E]);
  Check((ParseWrdd(Package, Tables) = TableOk) and (Tables.BiosCountry[0] = 'C') and (Tables.BiosCountry[1] = 'N'),
    'WRDD: China');
  MakePackage(Package, 0, [7, $5553]);
  Check(ParseWrdd(Package, Tables) = TableInvalid, 'WRDD: another country is not taken (as iwlwifi)');
  Check(VendorApprovedForPpag('Dell Inc.', nil) and not VendorApprovedForPpag('LENOVO', nil) and
    VendorApprovedForTas('LENOVO', nil) and VendorApprovedForPpag('Google', 'HP'), 'the approved makers');
end;

procedure TestSmbios;
const
  Table: array[0..39] of Byte = (
    { Type 0 (BIOS), 4 bytes, no strings. }
    0, 4, 0, 0, 0, 0,
    { Type 1 (system), 8 bytes: manufacturer string 1, product 2. }
    1, 8, 1, 0, 1, 2, 0, 0,
    Ord('L'), Ord('E'), Ord('N'), Ord('O'), Ord('V'), Ord('O'), Ord(' '), 0, Ord('2'), Ord('1'), 0, 0,
    { Type 2 (board), 5 bytes: manufacturer 1. }
    2, 5, 2, 0, 1, Ord('X'), 0, 0,
    127, 4, 3, 0, 0, 0);
var
  Text: array[0..31] of Char;
begin
  Check(FindSmbiosString(@Table[0], SizeOf(Table), SmbiosTypeSystem, SmbiosManufacturerField, @Text[0],
    SizeOf(Text)) and (StrPas(@Text[0]) = 'LENOVO'), 'SMBIOS: the system''s maker, trailing space removed');
  Check(FindSmbiosString(@Table[0], SizeOf(Table), SmbiosTypeBoard, SmbiosManufacturerField, @Text[0],
    SizeOf(Text)) and (StrPas(@Text[0]) = 'X'), 'SMBIOS: the board''s maker');
  Check(not FindSmbiosString(@Table[0], SizeOf(Table), 3, 4, @Text[0], SizeOf(Text)), 'SMBIOS: no chassis');
end;

procedure TestIntelPlatform;
begin
  TestSar;
  TestGeo;
  TestPpagTasLari;
  TestSmbios;
end;

end.
