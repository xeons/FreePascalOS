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
  The AMD video BIOS's ATOM tables (docs/architecture/amd-graphics.md, "The video BIOS"):
  the checks that an image is an ATOM BIOS, its ROM header, the master
  data table, the firmware information (the firmware revision, the boot
  clocks, "posted"), the VRAM the firmware keeps for itself, the part
  number and version strings; and finding the image of a PCI function in
  ACPI's VFCT table. Pure, so tested on the host (tools/AmdGpuLogicTest);
  AmdGpu.VideoBios fetches the bytes. Every offset is checked against the
  image's size.

  No ATOM command table is run: the cards are posted by the GOP.

  Translated from Linux's drivers/gpu/drm/amd/amdgpu/amdgpu_bios.c
  (check_atom_bios, amdgpu_acpi_vfct_bios), atom.c (atom_get_vbios_pn,
  atom_get_vbios_version, amdgpu_atom_parse_data_header),
  amdgpu_atomfirmware.c (amdgpu_atomfirmware_allocate_fb_scratch,
  amdgpu_atomfirmware_scratch_regs_init) and the
  layouts of drivers/gpu/drm/amd/include/atomfirmware.h and atombios.h,
  which carry this notice:

  Copyright 2016 Advanced Micro Devices, Inc.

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
unit AmdGpu.AtomTables;

{$mode objfpc}

interface

const
  { The master data table's entries (atom_master_list_of_data_tables_v2_1). }
  AtomDataUtilityPipeline = 0;
  AtomDataMultimediaInfo = 1;
  AtomDataSmcDpmInfo = 2;
  AtomDataFirmwareInfo = 4;
  AtomDataLcdInfo = 6;
  AtomDataSmuInfo = 8;
  AtomDataVramUsageByFirmware = 11;
  AtomDataGpioPinLut = 12;
  AtomDataGfxInfo = 14;
  AtomDataPowerPlayInfo = 15;
  AtomDataDisplayObjectInfo = 22;
  AtomDataIndirectIoAccess = 23;
  AtomDataUmcInfo = 24;
  AtomDataDceInfo = 27;
  AtomDataVramInfo = 28;
  AtomDataIntegratedSystemInfo = 30;
  AtomDataAsicProfilingInfo = 31;
  AtomDataVoltageObjectInfo = 32;
  AtomDataTableCount = 35;

  { atom_firmware_info's firmware_capability. }
  AtomFirmwareCapPosted = $00000001;
  AtomFirmwareCapVirtualization = $00000002;
  AtomFirmwareCapSramEcc = $00000200;

  { BIOS_SCRATCH_7's bit for ASIC init done (ATOM_S7_ASIC_INIT_COMPLETE_MASK). }
  AtomScratch7AsicInitComplete = $00000200;

  AtomStringLength = 43;
  AtomVersionLength = 32;

  { The VFCT table: its image list's offset, and each image's header. }
  VfctImageOffsetField = $34;
  VfctHeaderBytes = $4C;
  VfctImageHeaderBytes = 28;

type
  TAtomDataTable = record
    Offset: Word;
    Size: Word;
    FormatRevision: Byte;
    ContentRevision: Byte;
  end;

  TAmdAtomBios = record
    RomHeaderOffset: Word;
    SubsystemVendorId: Word;
    SubsystemId: Word;
    MasterCommandTableOffset: Word;
    MasterDataTableOffset: Word;
    Tables: array[0..AtomDataTableCount - 1] of TAtomDataTable;
    PartNumber: array[0..AtomStringLength] of Char;
    Version: array[0..AtomVersionLength] of Char;
    { The firmware information (v3.x). }
    HasFirmwareInfo: Boolean;
    FirmwareRevision: LongWord;
    BootEngineClock10Khz: LongWord;
    BootMemoryClock10Khz: LongWord;
    FirmwareCapability: LongWord;
    { The register (an absolute dword offset) of BIOS_SCRATCH_0, whose
      seventh neighbour says whether the firmware ran ASIC init; 0 when
      not given. }
    BiosScratchStart: LongWord;
    { The VRAM the firmware uses (vram_usagebyfirmware v2.1 or v2.2), in
      KiB from the start of VRAM; 0 when not given. }
    HasVramUsage: Boolean;
    FirmwareRegionStartKib: LongWord;
    FirmwareRegionKib: LongWord;
    DriverRegionStartKib: LongWord;
    DriverRegionKib: LongWord;
  end;

  TAtomBiosResult = (AtomBiosParsed, AtomBiosTooSmall, AtomBiosNoSignature, AtomBiosNoHeader,
    AtomBiosNotAtom, AtomBiosBadHeader);

{ check_atom_bios: the 55h AAh signature, the ROM header's pointer at 48h
  and "ATOM" (or "MOTA") 4 bytes into the header. }
function CheckAtomBios(Data: PByte; Size: LongWord): TAtomBiosResult;

{ Reads the header, the data tables' places, the strings, the firmware
  information and the firmware's VRAM. }
function ParseAtomBios(Data: PByte; Size: LongWord; out Bios: TAmdAtomBios): TAtomBiosResult;

function AtomBiosResultText(Result_: TAtomBiosResult): PChar;

{ The ROM's size as its header says (byte 2, in 512-byte units). }
function AtomImageSize(Data: PByte; Size: LongWord): LongWord;

{ In a VFCT table of TableLength bytes, the image of the PCI function
  (the bus may differ, as Linux allows, when the rest matches: BusMatched
  tells). False if there is none or the table is truncated. }
function FindVfctImage(Table: PByte; TableLength: LongWord; Bus, Device, FunctionNumber: Byte;
  VendorId, DeviceId: Word; out ImageOffset, ImageLength: LongWord; out BusMatched: Boolean): Boolean;

implementation

uses
  Runtime.Memory;

const
  RomHeaderPointer = $48;
  StringCountOffset = $2F;
  StringStartOffset = $6E;
  PartNumberOffset = $80;

  { atom_rom_header_v2_2's fields. }
  RomHeaderSubsystemVendor = 24;
  RomHeaderSubsystem = 26;
  RomHeaderMasterCommand = 30;
  RomHeaderMasterData = 32;
  RomHeaderMinimumBytes = 36;

function Read16(Data: PByte; Offset: LongWord): Word;
begin
  Result := Word(Data[Offset]) or (Word(Data[Offset + 1]) shl 8);
end;

function Read32(Data: PByte; Offset: LongWord): LongWord;
begin
  Result := LongWord(Data[Offset]) or (LongWord(Data[Offset + 1]) shl 8) or (LongWord(Data[Offset + 2]) shl 16) or
    (LongWord(Data[Offset + 3]) shl 24);
end;

function Fits(Offset, Count, Size: LongWord): Boolean;
begin
  Result := QWord(Offset) + Count <= Size;
end;

function MatchesAt(Data: PByte; Size, Offset: LongWord; Text: PChar): Boolean;
var
  Index: LongWord;
begin
  Index := 0;
  while Text[Index] <> #0 do
  begin
    if (Offset + Index >= Size) or (Char(Data[Offset + Index]) <> Text[Index]) then
      Exit(False);
    Inc(Index);
  end;
  Result := True;
end;

{ atom_find_str_in_rom: Text between Start and End, every Step bytes...
  Linux tries every offset; so does this. }
function FindText(Data: PByte; Size: LongWord; Text: PChar; Start, Finish: LongWord; out Found: LongWord): Boolean;
var
  Offset: LongWord;
begin
  Offset := Start;
  while (Offset < Finish) and (Offset < Size) do
  begin
    if MatchesAt(Data, Size, Offset, Text) then
    begin
      Found := Offset;
      Exit(True);
    end;
    Inc(Offset);
  end;
  Found := 0;
  Result := False;
end;

function CheckAtomBios(Data: PByte; Size: LongWord): TAtomBiosResult;
var
  HeaderStart: Word;
begin
  if (Data = nil) or (Size <= RomHeaderPointer + 1) then
    Exit(AtomBiosTooSmall);
  if (Data[0] <> $55) or (Data[1] <> $AA) then
    Exit(AtomBiosNoSignature);
  HeaderStart := Read16(Data, RomHeaderPointer);
  if HeaderStart = 0 then
    Exit(AtomBiosNoHeader);
  if not Fits(HeaderStart + 4, 4, Size) then
    Exit(AtomBiosBadHeader);
  if MatchesAt(Data, Size, HeaderStart + 4, 'ATOM') or MatchesAt(Data, Size, HeaderStart + 4, 'MOTA') then
    Result := AtomBiosParsed
  else
    Result := AtomBiosNotAtom;
end;

function AtomImageSize(Data: PByte; Size: LongWord): LongWord;
begin
  if Size < 3 then
    Exit(0);
  Result := LongWord(Data[2]) * 512;
end;

{ atom_get_vbios_pn. }
procedure ReadPartNumber(Data: PByte; Size: LongWord; var Bios: TAmdAtomBios);
var
  Start: LongWord;
  Found: LongWord;
  Count: LongWord;
begin
  Bios.PartNumber[0] := #0;
  if Data[StringCountOffset] <> 0 then
    Start := Read16(Data, StringStartOffset)
  else
    Start := PartNumberOffset;
  if (Start >= Size) or (Data[Start] = 0) then
  begin
    if not FindText(Data, Size, 'ATOMBIOS', 3, 1024, Found) then
      Exit;
    Start := Found + 8;
    if Start >= Size then
      Exit;
  end;
  if Data[Start] = 0 then
    Inc(Start);
  Count := 0;
  while (Count < AtomStringLength) and (Start + Count < Size) and (Data[Start + Count] >= Ord(' ')) and
        (Data[Start + Count] <= Ord('z')) do
  begin
    Bios.PartNumber[Count] := Char(Data[Start + Count]);
    Inc(Count);
  end;
  Bios.PartNumber[Count] := #0;
end;

{ atom_get_vbios_version: the 32 characters after "ATOMBIOSBK-AMD VER". }
procedure ReadVersion(Data: PByte; Size: LongWord; var Bios: TAmdAtomBios);
var
  Start: LongWord;
  Finish: LongWord;
  Found: LongWord;
  Index: LongWord;
begin
  Bios.Version[0] := #0;
  Start := Read16(Data, StringStartOffset);
  Finish := Read16(Data, RomHeaderPointer);
  if Finish <= Start then
  begin
    Start := 3;
    Finish := 1024;
  end;
  if not FindText(Data, Size, 'ATOMBIOSBK-AMD', Start, Finish, Found) then
    Exit;
  Found := Found + 18;
  if not Fits(Found, AtomVersionLength, Size) then
    Exit;
  for Index := 0 to AtomVersionLength - 1 do
  begin
    if (Data[Found + Index] < Ord(' ')) or (Data[Found + Index] > Ord('~')) then
      Break;
    Bios.Version[Index] := Char(Data[Found + Index]);
    Bios.Version[Index + 1] := #0;
  end;
end;

procedure ReadFirmwareInfo(Data: PByte; Size: LongWord; var Bios: TAmdAtomBios);
var
  Table: TAtomDataTable;
begin
  Table := Bios.Tables[AtomDataFirmwareInfo];
  { v3.x: header, revision, two clocks, capability. }
  if (Table.Offset = 0) or (Table.FormatRevision <> 3) or not Fits(Table.Offset, 20, Size) then
    Exit;
  Bios.HasFirmwareInfo := True;
  Bios.FirmwareRevision := Read32(Data, Table.Offset + 4);
  Bios.BootEngineClock10Khz := Read32(Data, Table.Offset + 8);
  Bios.BootMemoryClock10Khz := Read32(Data, Table.Offset + 12);
  Bios.FirmwareCapability := Read32(Data, Table.Offset + 16);
  { amdgpu_atomfirmware_scratch_regs_init: bios_scratch_reg_startaddr. }
  if Fits(Table.Offset, 28, Size) then
    Bios.BiosScratchStart := Read32(Data, Table.Offset + 24);
end;

procedure ReadVramUsage(Data: PByte; Size: LongWord; var Bios: TAmdAtomBios);
var
  Table: TAtomDataTable;
begin
  Table := Bios.Tables[AtomDataVramUsageByFirmware];
  if (Table.Offset = 0) or (Table.FormatRevision <> 2) then
    Exit;
  if Table.ContentRevision = 1 then
  begin
    if not Fits(Table.Offset, 12, Size) then
      Exit;
    Bios.FirmwareRegionStartKib := Read32(Data, Table.Offset + 4);
    Bios.FirmwareRegionKib := Read16(Data, Table.Offset + 8);
    Bios.DriverRegionKib := Read16(Data, Table.Offset + 10);
  end
  else
  begin
    if not Fits(Table.Offset, 20, Size) then
      Exit;
    Bios.FirmwareRegionStartKib := Read32(Data, Table.Offset + 4);
    Bios.FirmwareRegionKib := Read16(Data, Table.Offset + 8);
    Bios.DriverRegionStartKib := Read32(Data, Table.Offset + 12);
    Bios.DriverRegionKib := Read32(Data, Table.Offset + 16);
  end;
  Bios.HasVramUsage := True;
end;

function ParseAtomBios(Data: PByte; Size: LongWord; out Bios: TAmdAtomBios): TAtomBiosResult;
var
  Header: LongWord;
  Master: LongWord;
  Index: LongWord;
  TableOffset: Word;
begin
  ZeroMemory(@Bios, SizeOf(Bios));
  Result := CheckAtomBios(Data, Size);
  if Result <> AtomBiosParsed then
    Exit;
  Header := Read16(Data, RomHeaderPointer);
  if not Fits(Header, RomHeaderMinimumBytes, Size) then
    Exit(AtomBiosBadHeader);
  Bios.RomHeaderOffset := Header;
  Bios.SubsystemVendorId := Read16(Data, Header + RomHeaderSubsystemVendor);
  Bios.SubsystemId := Read16(Data, Header + RomHeaderSubsystem);
  Bios.MasterCommandTableOffset := Read16(Data, Header + RomHeaderMasterCommand);
  Bios.MasterDataTableOffset := Read16(Data, Header + RomHeaderMasterData);
  Master := Bios.MasterDataTableOffset;
  if (Master <> 0) and Fits(Master, 4 + AtomDataTableCount * 2, Size) then
    for Index := 0 to AtomDataTableCount - 1 do
    begin
      TableOffset := Read16(Data, Master + 4 + Index * 2);
      if (TableOffset = 0) or not Fits(TableOffset, 4, Size) then
        Continue;
      Bios.Tables[Index].Offset := TableOffset;
      Bios.Tables[Index].Size := Read16(Data, TableOffset);
      Bios.Tables[Index].FormatRevision := Data[TableOffset + 2];
      Bios.Tables[Index].ContentRevision := Data[TableOffset + 3];
    end;
  ReadPartNumber(Data, Size, Bios);
  ReadVersion(Data, Size, Bios);
  ReadFirmwareInfo(Data, Size, Bios);
  ReadVramUsage(Data, Size, Bios);
end;

function AtomBiosResultText(Result_: TAtomBiosResult): PChar;
begin
  case Result_ of
    AtomBiosParsed: Result := 'an ATOM BIOS';
    AtomBiosTooSmall: Result := 'too small';
    AtomBiosNoSignature: Result := 'no 55h AAh signature';
    AtomBiosNoHeader: Result := 'no ROM header';
    AtomBiosNotAtom: Result := 'not an ATOM BIOS';
    AtomBiosBadHeader: Result := 'the ROM header lies outside the image';
  else
    Result := '?';
  end;
end;

function FindVfctImage(Table: PByte; TableLength: LongWord; Bus, Device, FunctionNumber: Byte;
  VendorId, DeviceId: Word; out ImageOffset, ImageLength: LongWord; out BusMatched: Boolean): Boolean;
var
  Offset: QWord;
  Header: LongWord;
  Length: LongWord;
begin
  Result := False;
  ImageOffset := 0;
  ImageLength := 0;
  BusMatched := False;
  if (Table = nil) or (TableLength < VfctHeaderBytes) then
    Exit;
  Offset := Read32(Table, VfctImageOffsetField);
  while Offset < TableLength do
  begin
    Header := Offset;
    Offset := Offset + VfctImageHeaderBytes;
    if Offset > TableLength then
      Exit;
    Length := Read32(Table, Header + 24);
    Offset := Offset + Length;
    if Offset > TableLength then
      Exit;
    if (Length <> 0) and (Read16(Table, Header + 12) = VendorId) and (Read16(Table, Header + 14) = DeviceId) and
       (Read32(Table, Header + 4) = Device) and (Read32(Table, Header + 8) = FunctionNumber) then
    begin
      BusMatched := Read32(Table, Header) = Bus;
      ImageOffset := Header + VfctImageHeaderBytes;
      ImageLength := Length;
      Exit(True);
    end;
  end;
end;

end.
