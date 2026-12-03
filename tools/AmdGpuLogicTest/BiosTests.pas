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
  AmdGpu.AtomTables (a video BIOS image built here: the 55h AAh header,
  the ROM header, the master data table, the firmware information and
  the firmware's VRAM, the part number and version strings; damaged
  images), the VFCT table's images, and AmdGpu.FirmwareFiles (secure OS
  files with v1.3 and v2.0 headers built here, and linux-firmware's own
  navy_flounder_sos.bin and psp_14_0_3_sos.bin when they are in
  ~/Downloads/sources/linux-firmware).
}
unit BiosTests;

{$mode objfpc}

interface

procedure RunBiosTests;
procedure RunFirmwareFileTests;

implementation

uses
  SysUtils,
  AmdTestSupport,
  AmdGpu.AtomTables,
  AmdGpu.FirmwareFiles;

const
  RomBytes = 4096;
  RomHeader = $100;
  MasterData = $200;
  FirmwareInfo = $300;
  VramUsage = $340;

function BuildRom: TBytes;
var
  Data: PByte;
begin
  Result := nil;
  SetLength(Result, RomBytes);
  FillChar(Result[0], RomBytes, 0);
  Data := @Result[0];
  Data[0] := $55;
  Data[1] := $AA;
  Data[2] := RomBytes div 512;
  Put16(Data, $48, RomHeader);
  Put16(Data, $6E, $A0);
  PutText(Data, $80, '113-D5121100-100');
  PutText(Data, $C0, 'ATOMBIOSBK-AMD VER020.001.000.038.000000');
  { atom_rom_header_v2_2. }
  Put16(Data, RomHeader, 36);
  Data[RomHeader + 2] := 2;
  Data[RomHeader + 3] := 2;
  PutText(Data, RomHeader + 4, 'ATOM');
  Put16(Data, RomHeader + 24, $1DA2);
  Put16(Data, RomHeader + 26, $E445);
  Put16(Data, RomHeader + 30, $400);
  Put16(Data, RomHeader + 32, MasterData);
  { The master data table: firmware information and VRAM usage. }
  Put16(Data, MasterData, 4 + 35 * 2);
  Put16(Data, MasterData + 4 + AtomDataFirmwareInfo * 2, FirmwareInfo);
  Put16(Data, MasterData + 4 + AtomDataVramUsageByFirmware * 2, VramUsage);
  { atom_firmware_info_v3_4. }
  Put16(Data, FirmwareInfo, 64);
  Data[FirmwareInfo + 2] := 3;
  Data[FirmwareInfo + 3] := 4;
  Put32(Data, FirmwareInfo + 4, $00020001);
  Put32(Data, FirmwareInfo + 8, 50000);
  Put32(Data, FirmwareInfo + 12, 100000);
  Put32(Data, FirmwareInfo + 16, AtomFirmwareCapPosted or AtomFirmwareCapSramEcc);
  Put32(Data, FirmwareInfo + 24, $5C9);
  { vram_usagebyfirmware_v2_2. }
  Put16(Data, VramUsage, 48);
  Data[VramUsage + 2] := 2;
  Data[VramUsage + 3] := 2;
  Put32(Data, VramUsage + 4, 12 * 1024 * 1024 - 1024);
  Put16(Data, VramUsage + 8, 512);
  Put32(Data, VramUsage + 12, 12 * 1024 * 1024 - 2048);
  Put32(Data, VramUsage + 16, 1024);
end;

procedure TestAtom;
var
  Rom: TBytes;
  Bios: TAmdAtomBios;
begin
  Rom := BuildRom;
  CheckNumber(Ord(ParseAtomBios(@Rom[0], Length(Rom), Bios)), Ord(AtomBiosParsed), 'ATOM BIOS parses');
  CheckNumber(AtomImageSize(@Rom[0], Length(Rom)), RomBytes, 'image size from byte 2');
  CheckNumber(Bios.SubsystemVendorId, $1DA2, 'subsystem vendor');
  CheckNumber(Bios.SubsystemId, $E445, 'subsystem');
  CheckNumber(Bios.MasterDataTableOffset, MasterData, 'master data table');
  CheckNumber(Bios.Tables[AtomDataFirmwareInfo].Offset, FirmwareInfo, 'firmware information''s offset');
  CheckNumber(Bios.Tables[AtomDataFirmwareInfo].ContentRevision, 4, 'firmware information v3.4');
  Check(Bios.Tables[AtomDataVramInfo].Offset = 0, 'no VRAM information table');
  Check(StrComp(@Bios.PartNumber[0], '113-D5121100-100') = 0, 'part number "' + Bios.PartNumber + '"');
  Check(StrComp(@Bios.Version[0], '020.001.000.038.000000') = 0, 'version "' + Bios.Version + '"');
  Check(Bios.HasFirmwareInfo, 'firmware information read');
  CheckNumber(Bios.FirmwareRevision, $00020001, 'firmware revision');
  CheckNumber(Bios.BootEngineClock10Khz, 50000, 'boot engine clock');
  Check((Bios.FirmwareCapability and AtomFirmwareCapPosted) <> 0, 'posted');
  CheckNumber(Bios.BiosScratchStart, $5C9, 'BIOS_SCRATCH_0''s register (bios_scratch_reg_startaddr)');
  Check(Bios.HasVramUsage, 'firmware VRAM read');
  CheckNumber(Bios.FirmwareRegionKib, 512, 'firmware region');
  CheckNumber(Bios.DriverRegionKib, 1024, 'driver region (v2.2: 32 bits)');

  Rom := BuildRom;
  Rom[1] := 0;
  CheckNumber(Ord(CheckAtomBios(@Rom[0], Length(Rom))), Ord(AtomBiosNoSignature), 'no 55h AAh');
  Rom := BuildRom;
  PutText(@Rom[0], RomHeader + 4, 'ABCD');
  CheckNumber(Ord(CheckAtomBios(@Rom[0], Length(Rom))), Ord(AtomBiosNotAtom), 'not ATOM');
  Rom := BuildRom;
  PutText(@Rom[0], RomHeader + 4, 'MOTA');
  CheckNumber(Ord(CheckAtomBios(@Rom[0], Length(Rom))), Ord(AtomBiosParsed), '"MOTA" is taken too');
  Rom := BuildRom;
  Put16(@Rom[0], $48, RomBytes - 2);
  CheckNumber(Ord(CheckAtomBios(@Rom[0], Length(Rom))), Ord(AtomBiosBadHeader), 'header pointer past the end');
  Rom := BuildRom;
  Put16(@Rom[0], $48, 0);
  CheckNumber(Ord(CheckAtomBios(@Rom[0], Length(Rom))), Ord(AtomBiosNoHeader), 'no header pointer');
  CheckNumber(Ord(CheckAtomBios(@Rom[0], 16)), Ord(AtomBiosTooSmall), '16 bytes');

  { A data table pointing past the end is left out. }
  Rom := BuildRom;
  Put16(@Rom[0], MasterData + 4 + AtomDataFirmwareInfo * 2, RomBytes - 2);
  CheckNumber(Ord(ParseAtomBios(@Rom[0], Length(Rom), Bios)), Ord(AtomBiosParsed), 'parses with a bad table');
  Check(not Bios.HasFirmwareInfo and (Bios.Tables[AtomDataFirmwareInfo].Offset = 0),
    'a table past the end is not read');
end;

procedure PutVfctImage(Data: PByte; Offset: LongWord; Bus, Device, FunctionNumber: Byte; DeviceId: Word;
  Length: LongWord);
begin
  Put32(Data, Offset, Bus);
  Put32(Data, Offset + 4, Device);
  Put32(Data, Offset + 8, FunctionNumber);
  Put16(Data, Offset + 12, $1002);
  Put16(Data, Offset + 14, DeviceId);
  Put32(Data, Offset + 24, Length);
end;

procedure TestVfct;
var
  Table: TBytes;
  Offset: LongWord;
  Length_: LongWord;
  BusMatched: Boolean;
begin
  Table := nil;
  SetLength(Table, VfctHeaderBytes + 2 * VfctImageHeaderBytes + 300);
  FillChar(Table[0], System.Length(Table), 0);
  Put32(@Table[0], VfctImageOffsetField, VfctHeaderBytes);
  { An integrated GPU's image first, then the card's. }
  PutVfctImage(@Table[0], VfctHeaderBytes, 0, 8, 1, $164E, 100);
  PutVfctImage(@Table[0], VfctHeaderBytes + VfctImageHeaderBytes + 100, 3, 0, 0, $73DF, 200);
  Check(FindVfctImage(@Table[0], System.Length(Table), 3, 0, 0, $1002, $73DF, Offset, Length_, BusMatched),
    'VFCT: the card''s image');
  CheckNumber(Offset, VfctHeaderBytes + 2 * VfctImageHeaderBytes + 100, 'VFCT: image offset');
  CheckNumber(Length_, 200, 'VFCT: image length');
  Check(BusMatched, 'VFCT: bus matched');
  Check(FindVfctImage(@Table[0], System.Length(Table), 5, 0, 0, $1002, $73DF, Offset, Length_, BusMatched) and
    not BusMatched, 'VFCT: another bus number still matches the device');
  Check(not FindVfctImage(@Table[0], System.Length(Table), 3, 0, 0, $1002, $7550, Offset, Length_, BusMatched),
    'VFCT: no image of another device');
  Check(not FindVfctImage(@Table[0], System.Length(Table) - 1, 3, 0, 0, $1002, $73DF, Offset, Length_, BusMatched),
    'VFCT: a truncated image is refused');
  Check(not FindVfctImage(@Table[0], 40, 3, 0, 0, $1002, $73DF, Offset, Length_, BusMatched),
    'VFCT: a table shorter than its header');
end;

procedure RunBiosTests;
begin
  TestAtom;
  TestVfct;
end;

{ --- Firmware files ----------------------------------------------------------- }

procedure PutCommonHeader(Data: PByte; Total, HeaderBytes: LongWord; Major, Minor: Word; Version, CodeBytes: LongWord);
begin
  Put32(Data, 0, Total);
  Put32(Data, 4, HeaderBytes);
  Put16(Data, 8, Major);
  Put16(Data, 10, Minor);
  Put16(Data, 12, 11);
  Put16(Data, 14, 0);
  Put32(Data, 16, Version);
  Put32(Data, 20, CodeBytes);
  Put32(Data, 24, $100);
end;

procedure TestSyntheticSos;
var
  Data: TBytes;
  Sos: TPspSosFile;
begin
  Data := nil;
  SetLength(Data, $100 + $3000);
  FillChar(Data[0], Length(Data), 0);
  PutCommonHeader(@Data[0], Length(Data), $74, 1, 3, $22100C, $3000);
  { sos: version, offset, size; toc; kdb; spl; rl. }
  Put32(@Data[0], 32, 7);
  Put32(@Data[0], 36, $1000);
  Put32(@Data[0], 40, $1800);
  Put32(@Data[0], 44, 3);
  Put32(@Data[0], 48, $2800);
  Put32(@Data[0], 52, $100);
  Put32(@Data[0], 56, $1002200);
  Put32(@Data[0], 60, $2900);
  Put32(@Data[0], 64, $200);
  Put32(@Data[0], 68, $1002200);
  Put32(@Data[0], 72, $2B00);
  Put32(@Data[0], 76, $500);
  CheckNumber(Ord(ParsePspSosFile(@Data[0], Length(Data), Sos)), Ord(FirmwareParsed), 'SOS v1.3 parses');
  CheckNumber(Sos.Parts[PspPartSystemDriver].Offset, $100, 'v1.3: the system driver starts the code');
  CheckNumber(Sos.Parts[PspPartSystemDriver].Size, $1000, 'v1.3: its size is the SOS''s offset');
  CheckNumber(Sos.Parts[PspPartSos].Offset, $1100, 'v1.3: SOS offset');
  CheckNumber(Sos.Parts[PspPartSpl].Size, $500, 'v1.3: SPL size');
  CheckNumber(Sos.SosFeatureVersion, 7, 'v1.3: SOS feature version');
  Check(not Sos.Parts[PspPartRl].Present, 'v1.3: no RL');
  Put32(@Data[0], 76, $600);
  CheckNumber(Ord(ParsePspSosFile(@Data[0], Length(Data), Sos)), Ord(FirmwarePartOutside),
    'v1.3: a part running past the file');

  FillChar(Data[0], Length(Data), 0);
  PutCommonHeader(@Data[0], Length(Data), 36, 2, 0, $3A1214, $3000);
  Put32(@Data[0], 32, 3);
  Put32(@Data[0], 36, 3);
  Put32(@Data[0], 40, $703B0001);
  Put32(@Data[0], 44, 0);
  Put32(@Data[0], 48, $1000);
  Put32(@Data[0], 52, 2);
  Put32(@Data[0], 56, $3A1214);
  Put32(@Data[0], 60, $1000);
  Put32(@Data[0], 64, $1000);
  Put32(@Data[0], 68, 1);
  Put32(@Data[0], 72, $3A1214);
  Put32(@Data[0], 76, $2000);
  Put32(@Data[0], 80, $1000);
  CheckNumber(Ord(ParsePspSosFile(@Data[0], Length(Data), Sos)), Ord(FirmwareParsed), 'SOS v2.0 parses');
  CheckNumber(Sos.Parts[PspPartKeyDatabase].Offset, $100, 'v2.0: KDB offset');
  CheckNumber(Sos.Parts[PspPartSos].Offset, $2100, 'v2.0: SOS offset');
  CheckNumber(Sos.SosVersion, $3A1214, 'v2.0: SOS version');
  Put32(@Data[0], 32, 2);
  CheckNumber(Ord(ParsePspSosFile(@Data[0], Length(Data), Sos)), Ord(FirmwareMissingPart),
    'v2.0: without the SOS');
  Put32(@Data[0], 0, Length(Data) + 1);
  CheckNumber(Ord(ParsePspSosFile(@Data[0], Length(Data), Sos)), Ord(FirmwareSizeMismatch),
    'a header saying the file is longer');
end;

procedure TestRealSos(const Name: string; HeaderMajor: Word; ExpectSoc: Boolean);
var
  Path: string;
  Data: TBytes;
  Sos: TPspSosFile;
begin
  Path := LinuxFirmwareDirectory + 'amdgpu/' + Name;
  if not ReadWholeFile(Path, Data) then
  begin
    WriteLn('amdgpu-logic-test: ', Name, ' is not in linux-firmware here, skipped');
    Exit;
  end;
  CheckNumber(Ord(ParsePspSosFile(@Data[0], Length(Data), Sos)), Ord(FirmwareParsed), Name + ' parses');
  CheckNumber(Sos.Header.HeaderVersionMajor, HeaderMajor, Name + ' header version');
  Check(Sos.Parts[PspPartKeyDatabase].Present and Sos.Parts[PspPartSpl].Present, Name + ' has a KDB and an SPL');
  Check(Sos.Parts[PspPartSocDriver].Present = ExpectSoc, Name + ' SoC driver present: ' + BoolToStr(ExpectSoc, True));
end;

procedure RunFirmwareFileTests;
begin
  TestSyntheticSos;
  TestRealSos('navy_flounder_sos.bin', 1, False);
  TestRealSos('psp_14_0_3_sos.bin', 2, True);
end;

end.
