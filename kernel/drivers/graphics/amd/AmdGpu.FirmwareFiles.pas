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
  The headers of AMD's firmware files (docs/architecture/amd-graphics.md, "Firmware: the
  PSP loads it"): every file in linux-firmware's amdgpu folder starts
  with the common header (its size, the header's version, the IP version
  it is for, the firmware's version, where its code is); the PSP's
  secure OS file packs the bootloader's parts (KDB, SPL, system driver,
  SOS, TOC and on PSP 13 and 14 the SoC, interface, debug and RAS
  drivers, PSP 14's key manager and PSP 13's SPDM driver), in two
  layouts (v1: fixed descriptors; v2: a list of typed descriptors). Pure: checked on the host (tools/AmdGpuLogicTest)
  with headers like the real files'. Every part must lie inside the file.

  Translated from Linux's drivers/gpu/drm/amd/amdgpu/amdgpu_ucode.h
  (common_firmware_header, psp_firmware_header_v1_x and v2_x,
  psp_fw_bin_desc, enum psp_fw_type) and amdgpu_psp.c
  (psp_init_sos_microcode, psp_init_sos_base_fw,
  parse_sos_bin_descriptor), which carry this notice:

  Copyright 2014 Advanced Micro Devices, Inc.

  Permission is hereby granted, free of charge, to any person obtaining a
  copy of this software and associated documentation files (the "Software"),
  to deal in the Software without restriction, including without limitation
  the rights to use, copy, modify, merge, publish, distribute, sublicense,
  and/or sell copies of the Software, and to permit persons to whom the
  Software is furnished to do so, subject to the following conditions:

  The above copyright notice and this permission notice shall be included in
  all copies or substantial portions of the Software.

  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL
  THE COPYRIGHT HOLDER(S) OR AUTHOR(S) BE LIABLE FOR ANY CLAIM, DAMAGES OR
  OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE,
  ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR
  OTHER DEALINGS IN THE SOFTWARE.
}
unit AmdGpu.FirmwareFiles;

{$mode objfpc}

interface

const
  { The common header's bytes. }
  AmdFirmwareHeaderBytes = 32;
  { UCODE_MAX_PSP_PACKAGING. }
  MaximumPspPackedParts = 16;

type
  TAmdFirmwareHeader = record
    TotalBytes: LongWord;
    HeaderBytes: LongWord;
    HeaderVersionMajor: Word;
    HeaderVersionMinor: Word;
    IpVersionMajor: Word;
    IpVersionMinor: Word;
    FirmwareVersion: LongWord;
    CodeBytes: LongWord;
    { From the start of the file. }
    CodeOffset: LongWord;
    Crc32: LongWord;
  end;

  { The parts of the PSP's secure OS file (enum psp_fw_type's order). }
  TPspPart = (PspPartSos, PspPartSystemDriver, PspPartKeyDatabase, PspPartTableOfContents, PspPartSpl,
    PspPartRl, PspPartSocDriver, PspPartInterfaceDriver, PspPartDebugDriver, PspPartRasDriver,
    PspPartKeyManagerDriver, PspPartSpdmDriver);

  TPspPartPlace = record
    Present: Boolean;
    { Where it is in the file, its bytes and version. }
    Offset: LongWord;
    Size: LongWord;
    Version: LongWord;
  end;

  TPspSosFile = record
    Header: TAmdFirmwareHeader;
    { The secure OS's version (the header's) and feature version. }
    SosVersion: LongWord;
    SosFeatureVersion: LongWord;
    Parts: array[TPspPart] of TPspPartPlace;
  end;

  TAmdFirmwareResult = (FirmwareParsed, FirmwareTooSmall, FirmwareSizeMismatch, FirmwareCodeOutside,
    FirmwareUnknownHeader, FirmwarePartOutside, FirmwareTooManyParts, FirmwareMissingPart);

{ The common header, checked: the header and the code lie in the file and
  the header says the file's size (or less). }
function ParseAmdFirmwareHeader(Data: PByte; Size: LongWord; out Header: TAmdFirmwareHeader): TAmdFirmwareResult;

{ A PSP secure OS file (navy_flounder_sos.bin: header 1.3;
  psp_13_0_x_sos.bin and psp_14_0_3_sos.bin: 2.0). The system driver
  and the SOS must be there. }
function ParsePspSosFile(Data: PByte; Size: LongWord; out Sos: TPspSosFile): TAmdFirmwareResult;

function AmdFirmwareResultText(Result_: TAmdFirmwareResult): PChar;
function PspPartName(Part: TPspPart): PChar;

implementation

uses
  Runtime.Memory;

const
  PartNames: array[TPspPart] of PChar = ('SOS', 'system driver', 'KDB', 'TOC', 'SPL', 'RL', 'SoC driver',
    'interface driver', 'debug driver', 'RAS driver', 'key manager', 'SPDM driver');

  { psp_firmware_header_v1_x: the descriptors (version, offset, size),
    after the common header. }
  LegacySos = 32;
  LegacyToc = 44;
  LegacyKdb = 56;
  LegacyV12Kdb = 56;
  LegacySpl = 68;
  LegacyRl = 80;
  LegacyDescriptorBytes = 12;

  { psp_firmware_header_v2_x. }
  V2PartCount = 32;
  V2Parts = 36;
  V21AuxIndex = 36;
  V21Parts = 40;
  V2DescriptorBytes = 16;

function Read16(Data: PByte; Offset: LongWord): Word;
begin
  Result := Word(Data[Offset]) or (Word(Data[Offset + 1]) shl 8);
end;

function Read32(Data: PByte; Offset: LongWord): LongWord;
begin
  Result := LongWord(Data[Offset]) or (LongWord(Data[Offset + 1]) shl 8) or (LongWord(Data[Offset + 2]) shl 16) or
    (LongWord(Data[Offset + 3]) shl 24);
end;

function Fits(Offset, Count, Size: QWord): Boolean;
begin
  Result := Offset + Count <= Size;
end;

function ParseAmdFirmwareHeader(Data: PByte; Size: LongWord; out Header: TAmdFirmwareHeader): TAmdFirmwareResult;
begin
  ZeroMemory(@Header, SizeOf(Header));
  if (Data = nil) or (Size < AmdFirmwareHeaderBytes) then
    Exit(FirmwareTooSmall);
  Header.TotalBytes := Read32(Data, 0);
  Header.HeaderBytes := Read32(Data, 4);
  Header.HeaderVersionMajor := Read16(Data, 8);
  Header.HeaderVersionMinor := Read16(Data, 10);
  Header.IpVersionMajor := Read16(Data, 12);
  Header.IpVersionMinor := Read16(Data, 14);
  Header.FirmwareVersion := Read32(Data, 16);
  Header.CodeBytes := Read32(Data, 20);
  Header.CodeOffset := Read32(Data, 24);
  Header.Crc32 := Read32(Data, 28);
  if (Header.TotalBytes > Size) or (Header.HeaderBytes < AmdFirmwareHeaderBytes) or
     (Header.HeaderBytes > Size) then
    Exit(FirmwareSizeMismatch);
  if not Fits(Header.CodeOffset, Header.CodeBytes, Size) then
    Exit(FirmwareCodeOutside);
  Result := FirmwareParsed;
end;

{ A part at Offset (from the code's start) of Bytes bytes. }
function SetPart(var Sos: TPspSosFile; Size: LongWord; Part: TPspPart; Offset, Bytes, Version: LongWord): Boolean;
var
  Start: QWord;
begin
  Start := QWord(Sos.Header.CodeOffset) + Offset;
  if not Fits(Start, Bytes, Size) then
    Exit(False);
  Sos.Parts[Part].Present := Bytes <> 0;
  Sos.Parts[Part].Offset := LongWord(Start);
  Sos.Parts[Part].Size := Bytes;
  Sos.Parts[Part].Version := Version;
  Result := True;
end;

function SetLegacyPart(var Sos: TPspSosFile; Data: PByte; Size: LongWord; Part: TPspPart;
  Descriptor: LongWord): Boolean;
begin
  if not Fits(Descriptor, LegacyDescriptorBytes, Sos.Header.HeaderBytes) then
    Exit(False);
  Result := SetPart(Sos, Size, Part, Read32(Data, Descriptor + 4), Read32(Data, Descriptor + 8),
    Read32(Data, Descriptor));
end;

{ psp_init_sos_base_fw and the v1.1-v1.3 descriptors: the system driver
  is the start of the code, the SOS follows it. }
function ParseLegacy(Data: PByte; Size: LongWord; var Sos: TPspSosFile): TAmdFirmwareResult;
var
  SosOffset: LongWord;
begin
  if Sos.Header.HeaderBytes < LegacySos + LegacyDescriptorBytes then
    Exit(FirmwareUnknownHeader);
  Sos.SosVersion := Sos.Header.FirmwareVersion;
  Sos.SosFeatureVersion := Read32(Data, LegacySos);
  SosOffset := Read32(Data, LegacySos + 4);
  if not SetPart(Sos, Size, PspPartSystemDriver, 0, SosOffset, Sos.Header.FirmwareVersion) or
     not SetPart(Sos, Size, PspPartSos, SosOffset, Read32(Data, LegacySos + 8), Sos.SosFeatureVersion) then
    Exit(FirmwarePartOutside);
  case Sos.Header.HeaderVersionMinor of
    1:
      if not SetLegacyPart(Sos, Data, Size, PspPartTableOfContents, LegacyToc) or
         not SetLegacyPart(Sos, Data, Size, PspPartKeyDatabase, LegacyKdb) then
        Exit(FirmwarePartOutside);
    2:
      if not SetLegacyPart(Sos, Data, Size, PspPartKeyDatabase, LegacyV12Kdb) then
        Exit(FirmwarePartOutside);
    3:
      if not SetLegacyPart(Sos, Data, Size, PspPartTableOfContents, LegacyToc) or
         not SetLegacyPart(Sos, Data, Size, PspPartKeyDatabase, LegacyKdb) or
         not SetLegacyPart(Sos, Data, Size, PspPartSpl, LegacySpl) or
         not SetLegacyPart(Sos, Data, Size, PspPartRl, LegacyRl) then
        Exit(FirmwarePartOutside);
  end;
  Result := FirmwareParsed;
end;

function PartOfType(FirmwareType: LongWord; out Part: TPspPart): Boolean;
begin
  Result := True;
  case FirmwareType of
    1: Part := PspPartSos;
    2: Part := PspPartSystemDriver;
    3: Part := PspPartKeyDatabase;
    4: Part := PspPartTableOfContents;
    5: Part := PspPartSpl;
    6: Part := PspPartRl;
    7: Part := PspPartSocDriver;
    8: Part := PspPartInterfaceDriver;
    9: Part := PspPartDebugDriver;
    10: Part := PspPartRasDriver;
    11: Part := PspPartKeyManagerDriver;
    12: Part := PspPartSpdmDriver;
  else
    Part := PspPartSos;
    Result := False;
  end;
end;

{ psp_init_sos_microcode's version 2: typed descriptors (2.1 has the
  index where the alternative "aux" parts start, not used: the first
  set is the one loaded). }
function ParseVersion2(Data: PByte; Size: LongWord; var Sos: TPspSosFile): TAmdFirmwareResult;
var
  Count: LongWord;
  First: LongWord;
  Index: LongWord;
  Descriptor: LongWord;
  Part: TPspPart;
begin
  if not Fits(V2Parts, 0, Sos.Header.HeaderBytes) then
    Exit(FirmwareUnknownHeader);
  Count := Read32(Data, V2PartCount);
  if Count >= MaximumPspPackedParts then
    Exit(FirmwareTooManyParts);
  First := V2Parts;
  if Sos.Header.HeaderVersionMinor = 1 then
  begin
    if Read32(Data, V21AuxIndex) <= Count then
      Count := Count - Read32(Data, V21AuxIndex);
    First := V21Parts;
  end;
  Index := 0;
  while Index < Count do
  begin
    Descriptor := First + Index * V2DescriptorBytes;
    if not Fits(Descriptor, V2DescriptorBytes, Size) then
      Exit(FirmwarePartOutside);
    if PartOfType(Read32(Data, Descriptor), Part) then
      if not SetPart(Sos, Size, Part, Read32(Data, Descriptor + 8), Read32(Data, Descriptor + 12),
                     Read32(Data, Descriptor + 4)) then
        Exit(FirmwarePartOutside);
    Inc(Index);
  end;
  Sos.SosVersion := Sos.Parts[PspPartSos].Version;
  Sos.SosFeatureVersion := Sos.Parts[PspPartSos].Version;
  Result := FirmwareParsed;
end;

function ParsePspSosFile(Data: PByte; Size: LongWord; out Sos: TPspSosFile): TAmdFirmwareResult;
begin
  ZeroMemory(@Sos, SizeOf(Sos));
  Result := ParseAmdFirmwareHeader(Data, Size, Sos.Header);
  if Result <> FirmwareParsed then
    Exit;
  case Sos.Header.HeaderVersionMajor of
    1: Result := ParseLegacy(Data, Size, Sos);
    2: Result := ParseVersion2(Data, Size, Sos);
  else
    Result := FirmwareUnknownHeader;
  end;
  if Result <> FirmwareParsed then
    Exit;
  if not Sos.Parts[PspPartSos].Present or not Sos.Parts[PspPartSystemDriver].Present then
    Result := FirmwareMissingPart;
end;

function AmdFirmwareResultText(Result_: TAmdFirmwareResult): PChar;
begin
  case Result_ of
    FirmwareParsed: Result := 'good';
    FirmwareTooSmall: Result := 'too small for its header';
    FirmwareSizeMismatch: Result := 'its header gives sizes beyond the file';
    FirmwareCodeOutside: Result := 'its code lies outside the file';
    FirmwareUnknownHeader: Result := 'a header version the driver does not know';
    FirmwarePartOutside: Result := 'a part lies outside the file';
    FirmwareTooManyParts: Result := 'too many parts';
    FirmwareMissingPart: Result := 'a part it needs is missing';
  else
    Result := '?';
  end;
end;

function PspPartName(Part: TPspPart): PChar;
begin
  Result := PartNames[Part];
end;

end.
