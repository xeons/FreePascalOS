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
  MediaTek connac2 (MT7921, MT7922, MT7925) Wi-Fi: the models, their
  firmware files, and the chip address map of the MT7921 family's PCIe
  BAR (mt76's mt7921/pci.c __mt7921_reg_addr, mt7921.h
  mt7921_reg_map_l1; mt76_connac_mcu.c mt76_connac2_load_patch and
  mt76_connac2_load_ram):

    - the ROM patch (WIFI_MT7922_patch_mcu_1_1_hdr.bin ...): a header
      (build date, platform, hardware/software and patch versions, the
      descriptor with the number of regions, big endian) and the region
      descriptors (type 2 "info": target address, length, the security
      key index that gives the download mode);
    - the RAM code (WIFI_RAM_CODE_MT7922_1.bin ...): a trailer at the end
      (chip id, ECO, the number of regions, firmware version and build
      date) after the region descriptors (address, length, feature set:
      encrypted, key index, override address, not to download), the
      regions' data one after another from the file's start;
    - addresses: below 1 MiB as they are; the fixed windows of the BAR
      (CONN_INFRA, the WFDMA, the host CSRs, the MCU and MAC blocks);
      else through the L1 remap window (MT_HIF_REMAP_L1).

  Pure: the host test parses linux-firmware's own files.
}
unit MediatekWireless.FirmwareFile;

{$mode objfpc}
{$pointermath on}

interface

const
  MediatekVendorId = $14C3;
  ChipMt7921 = 1;
  ChipMt7922 = 2;
  ChipMt7925 = 3;
  MaximumFirmwareRegions = 16;

  { mt76_connac_mcu.h: download modes. }
  DownloadModeEncrypt = $01;
  DownloadModeResetSecurityIv = $08;
  DownloadModeWorkingPdaCr4 = $10;
  DownloadConfigEncryptMode = $40;
  DownloadModeNeedResponse = $80000000;
  FeatureEncrypt = $01;
  FeatureKeyIndexMask = $06;
  FeatureEncryptMode = $10;
  FeatureOverrideAddress = $20;
  FeatureNotDownloaded = $40;

type
  PMediatekModel = ^TMediatekModel;
  TMediatekModel = record
    DeviceId: Word;
    Chip: Integer;
    Name: PChar;
    PatchFile: PChar;
    RamFile: PChar;
    { The MT7921 family's address map (the MT7925 has another). }
    Mt7921Map: Boolean;
  end;

  TMediatekRegion = record
    Address: LongWord;
    Length: LongWord;
    { Where the region's data is in the file. }
    Offset: LongWord;
    Mode: LongWord;
    Skip: Boolean;
    Override: Boolean;
    { The RAM code's region type (FW_TYPE_*: 2 the CLC tables). }
    RegionType: Byte;
  end;

  TMediatekFirmware = record
    Valid: Boolean;
    Problem: PChar;
    RegionCount: Integer;
    Regions: array[0..MaximumFirmwareRegions - 1] of TMediatekRegion;
    { The patch: its versions and build date; the RAM code: the chip id,
      ECO, version text and build date. }
    HardwareSoftwareVersion: LongWord;
    PatchVersion: LongWord;
    ChipId: Byte;
    EcoCode: Byte;
    Version: array[0..15] of Char;
    BuildDate: array[0..16] of Char;
  end;

const
  MediatekModelCount = 7;
  MediatekModels: array[0..MediatekModelCount - 1] of TMediatekModel = (
    (DeviceId: $7961; Chip: ChipMt7921; Name: 'MediaTek MT7921'; PatchFile: 'mediatek/WIFI_MT7961_patch_mcu_1_2_hdr.bin';
      RamFile: 'mediatek/WIFI_RAM_CODE_MT7961_1.bin'; Mt7921Map: True),
    (DeviceId: $0608; Chip: ChipMt7921; Name: 'MediaTek MT7921'; PatchFile: 'mediatek/WIFI_MT7961_patch_mcu_1_2_hdr.bin';
      RamFile: 'mediatek/WIFI_RAM_CODE_MT7961_1.bin'; Mt7921Map: True),
    (DeviceId: $7922; Chip: ChipMt7922; Name: 'MediaTek MT7922'; PatchFile: 'mediatek/WIFI_MT7922_patch_mcu_1_1_hdr.bin';
      RamFile: 'mediatek/WIFI_RAM_CODE_MT7922_1.bin'; Mt7921Map: True),
    (DeviceId: $0616; Chip: ChipMt7922; Name: 'MediaTek MT7922'; PatchFile: 'mediatek/WIFI_MT7922_patch_mcu_1_1_hdr.bin';
      RamFile: 'mediatek/WIFI_RAM_CODE_MT7922_1.bin'; Mt7921Map: True),
    (DeviceId: $7925; Chip: ChipMt7925; Name: 'MediaTek MT7925';
      PatchFile: 'mediatek/mt7925/WIFI_MT7925_PATCH_MCU_1_1_hdr.bin';
      RamFile: 'mediatek/mt7925/WIFI_RAM_CODE_MT7925_1_1.bin'; Mt7921Map: False),
    (DeviceId: $0717; Chip: ChipMt7925; Name: 'MediaTek MT7925';
      PatchFile: 'mediatek/mt7925/WIFI_MT7925_PATCH_MCU_1_1_hdr.bin';
      RamFile: 'mediatek/mt7925/WIFI_RAM_CODE_MT7925_1_1.bin'; Mt7921Map: False),
    (DeviceId: $0000; Chip: 0; Name: nil; PatchFile: nil; RamFile: nil; Mt7921Map: False));

function FindMediatekModel(DeviceId: Word): PMediatekModel;
function ParseMediatekPatch(Data: PByte; Size: LongWord; out Firmware: TMediatekFirmware): Boolean;
function ParseMediatekRam(Data: PByte; Size: LongWord; out Firmware: TMediatekFirmware): Boolean;

const
  { The L1 remap window (mt7921/regs.h). }
  Mt7921RemapL1 = $FE000 + $24C;
  Mt7921RemapBaseL1 = $40000;

{ The BAR offset of chip address Address on the MT7921 family; Remap the
  value for MT_HIF_REMAP_L1's low 16 bits when the L1 window is needed
  (UsesRemap), else the address is in a fixed window. False if the
  address is not reachable. }
function Mt7921BarOffset(Address: LongWord; out Offset: LongWord; out UsesRemap: Boolean;
  out Remap: Word): Boolean;

implementation

uses
  IntelWireless.Bytes;

const
  PatchHeaderBytes = 16 + 4 + 4 + 4 + 2 + 2 + 4 * 5 + 4 * 11;
  PatchSectionBytes = 4 * 3 + 4 * 13;
  PatchSectionTypeMask = $FFFF;
  PatchSectionTypeInfo = 2;
  PatchSecurityNotSupported = $FFFFFFFF;
  TrailerBytes = 1 + 1 + 1 + 1 + 1 + 2 + 10 + 15 + 4;
  RegionBytes = 4 + 4 + 4 + 4 + 4 + 4 + 1 + 1 + 14;

type
  TFixedWindow = record
    Physical, Mapped, Size: LongWord;
  end;

const
  FixedWindows: array[0..44] of TFixedWindow = (
    (Physical: $820D0000; Mapped: $30000; Size: $10000), (Physical: $820ED000; Mapped: $24800; Size: $00800),
    (Physical: $820E4000; Mapped: $21000; Size: $00400), (Physical: $820E7000; Mapped: $21E00; Size: $00200),
    (Physical: $820EB000; Mapped: $24200; Size: $00400), (Physical: $820E2000; Mapped: $20800; Size: $00400),
    (Physical: $820E3000; Mapped: $20C00; Size: $00400), (Physical: $820E5000; Mapped: $21400; Size: $00800),
    (Physical: $00400000; Mapped: $80000; Size: $10000), (Physical: $00410000; Mapped: $90000; Size: $10000),
    (Physical: $40000000; Mapped: $70000; Size: $10000), (Physical: $54000000; Mapped: $02000; Size: $01000),
    (Physical: $55000000; Mapped: $03000; Size: $01000), (Physical: $58000000; Mapped: $06000; Size: $01000),
    (Physical: $59000000; Mapped: $07000; Size: $01000), (Physical: $7C000000; Mapped: $F0000; Size: $10000),
    (Physical: $7C020000; Mapped: $D0000; Size: $10000), (Physical: $7C060000; Mapped: $E0000; Size: $10000),
    (Physical: $80020000; Mapped: $B0000; Size: $10000), (Physical: $81020000; Mapped: $C0000; Size: $10000),
    (Physical: $820C0000; Mapped: $08000; Size: $04000), (Physical: $820C8000; Mapped: $0C000; Size: $02000),
    (Physical: $820CC000; Mapped: $0E000; Size: $01000), (Physical: $820CD000; Mapped: $0F000; Size: $01000),
    (Physical: $74030000; Mapped: $10000; Size: $10000), (Physical: $820CE000; Mapped: $21C00; Size: $00200),
    (Physical: $820CF000; Mapped: $22000; Size: $01000), (Physical: $820E0000; Mapped: $20000; Size: $00400),
    (Physical: $820E1000; Mapped: $20400; Size: $00200), (Physical: $820E9000; Mapped: $23400; Size: $00200),
    (Physical: $820EA000; Mapped: $24000; Size: $00200), (Physical: $820EC000; Mapped: $24600; Size: $00200),
    (Physical: $820F0000; Mapped: $A0000; Size: $00400), (Physical: $820F1000; Mapped: $A0600; Size: $00200),
    (Physical: $820F2000; Mapped: $A0800; Size: $00400), (Physical: $820F3000; Mapped: $A0C00; Size: $00400),
    (Physical: $820F4000; Mapped: $A1000; Size: $00400), (Physical: $820F5000; Mapped: $A1400; Size: $00800),
    (Physical: $820F7000; Mapped: $A1E00; Size: $00200), (Physical: $820F9000; Mapped: $A3400; Size: $00200),
    (Physical: $820FA000; Mapped: $A4000; Size: $00200), (Physical: $820FB000; Mapped: $A4200; Size: $00400),
    (Physical: $820FC000; Mapped: $A4600; Size: $00200), (Physical: $820FD000; Mapped: $A4800; Size: $00800),
    (Physical: $FFFFFFFF; Mapped: 0; Size: 0));

function FindMediatekModel(DeviceId: Word): PMediatekModel;
var
  Index: Integer;
begin
  for Index := 0 to MediatekModelCount - 1 do
    if (MediatekModels[Index].Name <> nil) and (MediatekModels[Index].DeviceId = DeviceId) then
      Exit(@MediatekModels[Index]);
  Result := nil;
end;

function BigEndianLong(Data: PByte; Offset: LongWord): LongWord;
begin
  Result := (LongWord(Data[Offset]) shl 24) or (LongWord(Data[Offset + 1]) shl 16) or
    (LongWord(Data[Offset + 2]) shl 8) or Data[Offset + 3];
end;

function LittleEndianLong(Data: PByte; Offset: LongWord): LongWord;
begin
  Result := Data[Offset] or (LongWord(Data[Offset + 1]) shl 8) or (LongWord(Data[Offset + 2]) shl 16) or
    (LongWord(Data[Offset + 3]) shl 24);
end;

procedure CopyText(Source: PByte; Count: Integer; var Target: array of Char);
var
  Index: Integer;
begin
  for Index := 0 to High(Target) do
    Target[Index] := #0;
  for Index := 0 to Count - 1 do
  begin
    if (Index >= High(Target)) or (Source[Index] = 0) then
      Break;
    Target[Index] := Char(Source[Index]);
  end;
end;

{ mt76_connac2_get_data_mode for a patch region's security info. }
function PatchDownloadMode(Info: LongWord): LongWord;
begin
  Result := DownloadModeNeedResponse;
  if Info = PatchSecurityNotSupported then
    Exit;
  case Info shr 24 of
    1: Result := Result or DownloadModeEncrypt or ((Info and $FF) shl 1 and $06) or DownloadModeResetSecurityIv;
    2: Result := Result or DownloadModeEncrypt or DownloadConfigEncryptMode or DownloadModeResetSecurityIv;
  end;
end;

function ParseMediatekPatch(Data: PByte; Size: LongWord; out Firmware: TMediatekFirmware): Boolean;
var
  Count, Index: Integer;
  Section: LongWord;
begin
  FillChar(Firmware, SizeOf(Firmware), 0);
  Result := False;
  if Size < PatchHeaderBytes then
  begin
    Firmware.Problem := 'the patch header is truncated';
    Exit;
  end;
  CopyText(Data, 16, Firmware.BuildDate);
  Firmware.HardwareSoftwareVersion := BigEndianLong(Data, 20);
  Firmware.PatchVersion := BigEndianLong(Data, 24);
  Count := BigEndianLong(Data, 32 + 12);
  if (Count <= 0) or (Count > MaximumFirmwareRegions) or
    (PatchHeaderBytes + LongWord(Count) * PatchSectionBytes > Size) then
  begin
    Firmware.Problem := 'the patch''s region count is out of range';
    Exit;
  end;
  for Index := 0 to Count - 1 do
  begin
    Section := PatchHeaderBytes + LongWord(Index) * PatchSectionBytes;
    if (BigEndianLong(Data, Section) and PatchSectionTypeMask) <> PatchSectionTypeInfo then
    begin
      Firmware.Problem := 'a patch region is not of the info type';
      Exit;
    end;
    Firmware.Regions[Index].Offset := BigEndianLong(Data, Section + 4);
    Firmware.Regions[Index].Address := BigEndianLong(Data, Section + 12);
    Firmware.Regions[Index].Length := BigEndianLong(Data, Section + 16);
    Firmware.Regions[Index].Mode := PatchDownloadMode(BigEndianLong(Data, Section + 20));
    if Firmware.Regions[Index].Offset + Firmware.Regions[Index].Length > Size then
    begin
      Firmware.Problem := 'a patch region runs past the file';
      Exit;
    end;
  end;
  Firmware.RegionCount := Count;
  Firmware.Valid := True;
  Result := True;
end;

function ParseMediatekRam(Data: PByte; Size: LongWord; out Firmware: TMediatekFirmware): Boolean;
var
  Trailer, Region, Offset, Length: LongWord;
  Count, Index: Integer;
  Feature: Byte;
begin
  FillChar(Firmware, SizeOf(Firmware), 0);
  Result := False;
  if Size < TrailerBytes then
  begin
    Firmware.Problem := 'the RAM code is too short for its trailer';
    Exit;
  end;
  Trailer := Size - TrailerBytes;
  Firmware.ChipId := Data[Trailer];
  Firmware.EcoCode := Data[Trailer + 1];
  Count := Data[Trailer + 2];
  CopyText(Data + Trailer + 7, 10, Firmware.Version);
  CopyText(Data + Trailer + 17, 15, Firmware.BuildDate);
  if (Count <= 0) or (Count > MaximumFirmwareRegions) or (LongWord(Count) * RegionBytes > Trailer) then
  begin
    Firmware.Problem := 'the RAM code''s region count is out of range';
    Exit;
  end;
  { mt76_connac_mcu_send_ram_firmware: the descriptors just before the
    trailer, the data from the start. }
  Offset := 0;
  for Index := 0 to Count - 1 do
  begin
    Region := Trailer - LongWord(Count - Index) * RegionBytes;
    Length := LittleEndianLong(Data, Region + 20);
    Feature := Data[Region + 24];
    Firmware.Regions[Index].Address := LittleEndianLong(Data, Region + 16);
    Firmware.Regions[Index].Length := Length;
    Firmware.Regions[Index].Offset := Offset;
    Firmware.Regions[Index].Skip := (Feature and FeatureNotDownloaded) <> 0;
    Firmware.Regions[Index].Override := (Feature and FeatureOverrideAddress) <> 0;
    Firmware.Regions[Index].RegionType := Data[Region + 25];
    { mt76_connac_mcu_gen_dl_mode (the WM image). }
    Firmware.Regions[Index].Mode := DownloadModeNeedResponse or LongWord((Feature and FeatureKeyIndexMask));
    if (Feature and FeatureEncrypt) <> 0 then
      Firmware.Regions[Index].Mode := Firmware.Regions[Index].Mode or DownloadModeEncrypt or
        DownloadModeResetSecurityIv;
    if (Feature and FeatureEncryptMode) <> 0 then
      Firmware.Regions[Index].Mode := Firmware.Regions[Index].Mode or DownloadConfigEncryptMode;
    Inc(Offset, Length);
    if Offset > Trailer then
    begin
      Firmware.Problem := 'the RAM code''s regions run past the file';
      Exit;
    end;
  end;
  Firmware.RegionCount := Count;
  Firmware.Valid := True;
  Result := True;
end;

function Mt7921BarOffset(Address: LongWord; out Offset: LongWord; out UsesRemap: Boolean;
  out Remap: Word): Boolean;
var
  Index: Integer;
begin
  Result := True;
  UsesRemap := False;
  Remap := 0;
  Offset := 0;
  if Address < $100000 then
  begin
    Offset := Address;
    Exit;
  end;
  Index := 0;
  while FixedWindows[Index].Physical <> $FFFFFFFF do
  begin
    if (Address >= FixedWindows[Index].Physical) and (Address - FixedWindows[Index].Physical <= FixedWindows[Index].Size) then
    begin
      Offset := FixedWindows[Index].Mapped + (Address - FixedWindows[Index].Physical);
      Exit;
    end;
    Inc(Index);
  end;
  if ((Address >= $18000000) and (Address < $18C00000)) or ((Address >= $70000000) and (Address < $78000000)) or
    ((Address >= $7C000000) and (Address < $7C400000)) then
  begin
    UsesRemap := True;
    Remap := Address shr 16;
    Offset := Mt7921RemapBaseL1 + (Address and $FFFF);
    Exit;
  end;
  Result := False;
end;

end.
