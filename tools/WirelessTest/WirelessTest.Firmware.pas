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
  The Intel driver's pure units on the host: the models and firmware
  names, the firmware files (linux-firmware's own .ucode and .pnvm files
  when the folder has them: the TLV records, sections, IML, versions,
  command versions, the PNVM's SKU sections), the command encoders'
  sizes and fields against iwlwifi's packed structures, and the NVM
  response's channel map.
}
unit WirelessTest.Firmware;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  IntelWireless.Commands;

procedure TestFirmwareFiles(const Folder: string);
{ Command values for the size and offset checks. }
function SampleTlc: TTlcValues;
function SampleStation(AssociationId: Word): TStationValues;
function SamplePower: TMacPowerValues;

implementation

uses
  SysUtils,
  Classes,
  TestChecks,
  Wireless.Adapters,
  IntelWireless.Registers,
  IntelWireless.Models,
  IntelWireless.FirmwareFile,
  IntelWireless.Nvm;

procedure TestModels;
var
  Name: array[0..95] of Char;
begin
  Check(FindIntelWirelessModel($51F0) <> nil, 'the AX211 CNVi 8086:51F0 is taken');
  Check((FindIntelWirelessModel($2725) <> nil) and not FindIntelWirelessModel($2725)^.Integrated,
    'the AX210 8086:2725 is a discrete card');
  Check(FindIntelWirelessModel($1234) = nil, 'other devices are not');
  Check(StrPas(FirmwareStem(MacTypeSo, RadioTypeGf)) = 'iwlwifi-so-a0-gf-a0', 'So + GF: so-a0-gf-a0');
  Check(StrPas(FirmwareStem(MacTypeTy, RadioTypeGf)) = 'iwlwifi-ty-a0-gf-a0', 'Ty + GF: ty-a0-gf-a0');
  Check(StrPas(FirmwareStem(MacTypeSo, RadioTypeHr2)) = 'iwlwifi-so-a0-hr-b0', 'So + HR: so-a0-hr-b0');
  FirmwareName(FirmwareStem(MacTypeSo, RadioTypeGf), 89, @Name[0]);
  Check(StrPas(@Name[0]) = 'intel/iwlwifi/iwlwifi-so-a0-gf-a0-89.ucode', 'the firmware file''s name');
  PnvmName(FirmwareStem(MacTypeTy, RadioTypeGf), @Name[0]);
  Check(StrPas(@Name[0]) = 'intel/iwlwifi/iwlwifi-ty-a0-gf-a0.pnvm', 'the PNVM file''s name');
  Check((MacTypeOf($00000370) = MacTypeSo) and (RadioTypeOf($0010D000) = RadioTypeGf), 'MAC and radio types');
end;

function LoadFile(const Path: string; out Data: TBytes): Boolean;
var
  Stream: TFileStream;
begin
  Result := False;
  if not FileExists(Path) then
    Exit;
  Stream := TFileStream.Create(Path, fmOpenRead);
  try
    SetLength(Data, Stream.Size);
    if Stream.Size > 0 then
      Stream.ReadBuffer(Data[0], Stream.Size);
    Result := True;
  finally
    Stream.Free;
  end;
end;

procedure TestUcode(const Path, Stem: string);
var
  Data: TBytes;
  Image: ^TFirmwareImage;
begin
  if not LoadFile(Path, Data) then
  begin
    WriteLn('note: ', Path, ' is not there; its checks are skipped');
    Exit;
  end;
  New(Image);
  ParseFirmwareFile(@Data[0], Length(Data), Image^);
  Check(Image^.Valid, Stem + ': the TLV firmware file parses');
  Check(Copy(StrPas(@Image^.VersionText[0]), 1, 3) = '89.', Stem + ': version 89.x (' +
    StrPas(@Image^.VersionText[0]) + ')');
  Check((Image^.LmacCount > 0) and (Image^.UmacCount > 0), Stem + ': LMAC and UMAC sections (' +
    IntToStr(Image^.LmacCount) + ', ' + IntToStr(Image^.UmacCount) + ', paging ' + IntToStr(Image^.PagingCount) + ')');
  Check(Image^.LmacCount + Image^.UmacCount + Image^.PagingCount + 2 <= Image^.SectionCount,
    Stem + ': the separators between them');
  Check((Image^.Iml <> nil) and (Image^.ImlLength > 1000), Stem + ': an IML');
  Check(Image^.NumberOfCpus = 2, Stem + ': two CPUs');
  Check(CommandVersion(Image^, GroupLong, CommandScanRequest, 0) = 17, Stem + ': SCAN_REQ_UMAC version 17');
  Check(CommandVersion(Image^, GroupLong, CommandPhyContext, 0) = 4, Stem + ': PHY_CONTEXT version 4');
  Check(CommandVersion(Image^, GroupDataPath, CommandScdQueueConfig, 0) = 3, Stem + ': SCD_QUEUE_CONFIG version 3');
  Check(CommandVersion(Image^, GroupDataPath, CommandSecurityKey, 0) = 1, Stem + ': SEC_KEY version 1');
  Check(CommandVersion(Image^, GroupMacConfiguration, CommandMacConfig, 0) = 2, Stem + ': MAC_CONFIG version 2');
  Check(NotificationVersion(Image^, GroupLegacy, CommandAlive, 0) = 6, Stem + ': ALIVE notification version 6');
  Check(NotificationVersion(Image^, GroupRegulatory, CommandNvmGetInfo, 0) = 4,
    Stem + ': NVM_GET_INFO answer version 4');
  Check(HasCapability(Image^, CapabilityUmacScan) and HasCapability(Image^, CapabilityMldApi) and
    HasCapability(Image^, CapabilityLarSupport), Stem + ': UMAC scan, LAR and MLD API capabilities');
  Dispose(Image);
end;

function ReadLong(const Data: TBytes; Offset: Integer): LongWord;
begin
  Result := Data[Offset] or (LongWord(Data[Offset + 1]) shl 8) or (LongWord(Data[Offset + 2]) shl 16) or
    (LongWord(Data[Offset + 3]) shl 24);
end;

procedure TestPnvm(const Path, Stem: string; MacType: LongWord);
var
  Data: TBytes;
  Position, Length_: Integer;
  Sku: array[0..2] of LongWord;
  Pnvm: TPnvmImage;
  Found: Boolean;
  Sections: Integer;
begin
  if not LoadFile(Path, Data) then
  begin
    WriteLn('note: ', Path, ' is not there; its checks are skipped');
    Exit;
  end;
  { Take each SKU record in turn and look it up as the alive's SKU id. }
  Position := 0;
  Found := False;
  Sections := 0;
  while Position + 8 <= Length(Data) do
  begin
    Length_ := ReadLong(Data, Position + 4);
    if ReadLong(Data, Position) = 64 then
    begin
      Inc(Sections);
      Sku[0] := ReadLong(Data, Position + 8);
      Sku[1] := ReadLong(Data, Position + 12);
      Sku[2] := ReadLong(Data, Position + 16);
      if ParsePnvmFile(@Data[0], Length(Data), Sku, MacType, RadioTypeGf, Pnvm) then
        Found := True;
    end;
    Inc(Position, 8 + ((Length_ + 3) and not 3));
  end;
  Check(Sections > 0, Stem + '.pnvm: SKU sections (' + IntToStr(Sections) + ')');
  Check(Found and (Pnvm.ChunkCount > 0), Stem + '.pnvm: a section for this MAC and the GF radio, ' +
    IntToStr(Pnvm.ChunkCount) + ' chunks');
  Sku[0] := $DEADBEEF;
  Check(not ParsePnvmFile(@Data[0], Length(Data), Sku, MacType, RadioTypeGf, Pnvm), Stem +
    '.pnvm: an unknown SKU finds nothing');
end;

function SampleTlc: TTlcValues;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.Mode := TlcModeHe;
  Result.MaximumWidth := TlcWidth80;
  Result.Chains := 3;
  Result.NonHtRates := $FF0;
  Result.HtRates[0, 0] := $FFF;
  Result.HtRates[1, 0] := $FFF;
  Result.MaximumMpdu := 3895;
end;

function SampleStation(AssociationId: Word): TStationValues;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.AssociationId := AssociationId;
  Result.ManagementProtection := True;
  Result.Mimo := True;
  Result.AmpduMaximumSize := 3;
end;

function SamplePower: TMacPowerValues;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.Flags := 3;
  Result.KeepAliveSeconds := 30;
  Result.RxDataTimeout := 100000;
  Result.TxDataTimeout := 100000;
end;

procedure TestCommands;
var
  Buffer: TCommandBuffer;
  Scan: TScanParameters;
  Link: TLinkParameters;
  Address: array[0..5] of Byte = ($02, $11, $22, $33, $44, $55);
  Key: array[0..15] of Byte;
begin
  FillChar(Scan, SizeOf(Scan), 0);
  Scan.Uid := 7;
  Scan.ChannelCount := 2;
  Scan.Channels[0].Channel := 6;
  Scan.Channels[0].Band := PhyBand24;
  Scan.Channels[1].Channel := 37;
  Scan.Channels[1].Band := PhyBand6;
  Scan.SsidCount := 1;
  Check(EncodeScanRequest(@Buffer[0], Scan) = 1940, 'SCAN_REQ_UMAC v17 is 1940 bytes (iwl_scan_req_umac_v17)');
  Check(GetLong(@Buffer[0], 0) = 7, 'the scan''s uid first');
  Check((Buffer[44 + 1] = 2) and (Buffer[48 + 4] = 6) and (GetLong(@Buffer[0], 48) shr 30 = PhyBand24),
    'the channel list (count, channel 6, its band in flags bits 30-31)');
  Check((Buffer[56 + 4] = 37) and (GetLong(@Buffer[0], 56) shr 30 = PhyBand6) and
    ((GetLong(@Buffer[0], 56) and $3FFFFFFF) = 0),
    '6 GHz channel 37 in a regular scan (the passive 6 GHz scan): only the band, as iwl_mvm_scan_umac_fill_ch_p_v7');
  Check((GetWord(@Buffer[0], 8) and $1000) = 0, 'a regular scan does not set TRIGGER_UHB_SCAN (iwlwifi sets it only for scheduled scans)');
  Check(EncodePhyContext(@Buffer[0], ActionAdd, 36, PhyBand5, 0, 0) = 32, 'PHY_CONTEXT v4 is 32 bytes');
  Check((GetLong(@Buffer[0], 8) = 36) and (Buffer[12] = PhyBand5), 'PHY_CONTEXT: channel and band');
  Check(EncodeMacConfig(@Buffer[0], ActionAdd, Address, True, 3, True, False, 0) = 52, 'MAC_CONFIG v2 is 52 bytes');
  Check((GetLong(@Buffer[0], 8) = 5) and (Buffer[12] = $02) and (Buffer[36] = 1) and (GetWord(@Buffer[0], 40) = 3),
    'MAC_CONFIG: a BSS station, its address, associated with id 3');
  FillChar(Link, SizeOf(Link), 0);
  Link.Action := ActionAdd;
  Check(EncodeLinkConfig(@Buffer[0], Link) = 208, 'LINK_CONFIG is 208 bytes');
  Check(GetLong(@Buffer[0], 12) = InvalidContext, 'a link without its PHY says so');
  Check(EncodeStaConfig(@Buffer[0], Address, SampleStation(9)) = 96, 'STA_CONFIG v1 is 96 bytes');
  Check((Buffer[16] = $02) and (GetLong(@Buffer[0], 28) = 9) and (GetLong(@Buffer[0], 36) = 1),
    'STA_CONFIG: the peer, association id, MFP');
  FillChar(Key, SizeOf(Key), $AB);
  Check(EncodeSecurityKey(@Buffer[0], 1, 1, 4, True, @Key[0], 16, 5) = 80, 'SEC_KEY v1 is 80 bytes');
  Check((GetLong(@Buffer[0], 12) = $42) and (Buffer[16] = $AB) and (GetLong(@Buffer[0], 64) = 0) and
    (GetLong(@Buffer[0], 72) = 5), 'SEC_KEY: CCMP multicast flags, the key, rx_seq 0 and the transmit counter');
  Check(EncodeQueueAdd(@Buffer[0], 1, 15, 5, $1000, $2000) = 36, 'SCD_QUEUE_CONFIG v3 is 36 bytes');
  Check((Buffer[8] = 15) and (GetLong(@Buffer[0], 20) = $1000) and (GetLong(@Buffer[0], 28) = $2000),
    'SCD_QUEUE_CONFIG: the TID and the two addresses');
  Check(EncodeTlcConfig(@Buffer[0], 0, SampleTlc) = 28,
    'TLC_MNG_CONFIG v4 is 28 bytes');
  Check(EncodeSessionProtection(@Buffer[0], ActionAdd, 900) = 24, 'SESSION_PROTECTION is 24 bytes');
  Check(EncodeBeaconFiltering(@Buffer[0], True, True) = 60, 'BEACON_FILTERING is 60 bytes');
  Check(EncodeMacPower(@Buffer[0], SamplePower) = 40, 'MAC_PM_POWER_TABLE is 40 bytes (iwl_mac_power_cmd_v2)');
  Check(EncodeSocConfiguration(@Buffer[0], False, True, 2, 12000) = 8, 'SOC_CONFIGURATION is 8 bytes');
  Check(GetLong(@Buffer[0], 0) = (2 or (2 shl 2)), 'SOC_CONFIGURATION: low latency and the 2.5 ms LTR delay');
end;

procedure TestNvm;
var
  Response: array[0..28 + 110 * 4 - 1] of Byte;
  Summary: TNvmSummary;
  Capabilities: TWirelessCapabilities;
  Options: TNvmOptions;
begin
  FillChar(Response, SizeOf(Response), 0);
  { SKU: 2.4, 5, n, ac, ax; two antennas; 110 channels. }
  Response[8] := $1F;
  Response[12] := 3;
  Response[16] := 3;
  Response[24] := 110;
  { Channel 1 active, channel 36 active and 160 MHz, channel 52 radar,
    6 GHz channel 5 valid (passive). }
  Response[28 + 0 * 4] := $09;
  Response[28 + 14 * 4] := $09;
  Response[28 + 14 * 4 + 1] := $0E;
  Response[28 + 18 * 4] := $19;
  Response[28 + 52 * 4] := $01;
  FillChar(Capabilities, SizeOf(Capabilities), 0);
  FillChar(Options, SizeOf(Options), 0);
  Check(ParseNvmInfo(@Response[0], SizeOf(Response), Options, Summary, Capabilities), 'an NVM answer parses');
  Check((Capabilities.Bands[0].ChannelCount = 1) and (Capabilities.Bands[0].Frequencies[0] = 2412),
    'NVM: 2.4 GHz channel 1');
  Check((Capabilities.Bands[1].ChannelCount = 2) and (Capabilities.Bands[1].Frequencies[0] = 5180) and
    ((Capabilities.Bands[1].ChannelFlags[0] and BandChannelNo160) = 0), 'NVM: channel 36 with 160 MHz');
  Check((Capabilities.Bands[1].ChannelFlags[1] and BandChannelDfs) <> 0, 'NVM: channel 52 is DFS');
  Check((Capabilities.Bands[2].ChannelCount = 1) and (Capabilities.Bands[2].Frequencies[0] = 5975) and
    ((Capabilities.Bands[2].ChannelFlags[0] and BandChannelPassive) <> 0), 'NVM: 6 GHz channel 5, passive');
  Check((Capabilities.Flags and CapabilityHighEfficiency) <> 0, 'NVM: 802.11ax');
  Check((Capabilities.HeCapabilitiesLength = 28) and (Capabilities.He6GhzCapabilitiesLength = 5),
    'the HE and HE 6 GHz capability elements');
  Options.No6Ghz := True;
  Options.NoHe := True;
  ParseNvmInfo(@Response[0], SizeOf(Response), Options, Summary, Capabilities);
  Check((Capabilities.Bands[2].ChannelCount = 0) and ((Capabilities.Flags and CapabilityHighEfficiency) = 0),
    'iwl.6ghz=off and iwl.he=off take them away');
end;

procedure TestFirmwareFiles(const Folder: string);
var
  Base: string;
begin
  TestModels;
  TestCommands;
  TestNvm;
  Base := Folder;
  if Base = '' then
    Base := GetEnvironmentVariable('HOME') + '/Downloads/sources/linux-firmware';
  Base := IncludeTrailingPathDelimiter(Base) + 'intel/iwlwifi/';
  TestUcode(Base + 'iwlwifi-so-a0-gf-a0-89.ucode', 'so-a0-gf-a0-89');
  TestUcode(Base + 'iwlwifi-ty-a0-gf-a0-89.ucode', 'ty-a0-gf-a0-89');
  TestPnvm(Base + 'iwlwifi-so-a0-gf-a0.pnvm', 'so-a0-gf-a0', MacTypeSo);
  TestPnvm(Base + 'iwlwifi-ty-a0-gf-a0.pnvm', 'ty-a0-gf-a0', MacTypeTy);
end;

end.
