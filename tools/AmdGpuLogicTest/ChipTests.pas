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
  AmdGpu.ChipFamilies (the PCI id ranges of Navi 2x, 3x and 4x, the
  generation a GC version picks, RDNA3's integrated GPUs refused),
  AmdGpu.FirmwareNames (each chip's files, Navi 48's as the driver named
  them before, Navi 3x's by IP version), AmdGpu.DisplayRegisters (the
  DCN each chip gets, its pipes) and linux-firmware's own Navi 3x files
  read with AmdGpu.FirmwareFiles: every file each Navi 3x chip names,
  its common header, and the secure OS files' parts. The files are
  looked for in the folder given as the test's argument, else in
  ~/Downloads/sources/linux-firmware; those not there are skipped.
}
unit ChipTests;

{$mode objfpc}

interface

procedure RunChipTests;
procedure RunNavi3xFirmwareTests;

implementation

uses
  SysUtils,
  AmdTestSupport,
  AmdGpu.Discovery,
  AmdGpu.ChipFamilies,
  AmdGpu.FirmwareNames,
  AmdGpu.FirmwareFiles,
  AmdGpu.DisplayRegisters,
  AmdGpu.RegisterTypes;

type
  TTestChip = record
    Name: string;
    Chip: TAmdFirmwareChip;
  end;

function MakeChip(Generation: TAmdGeneration; Gc, Mp0, Mp1, Dcn, Sdma, Vcn: LongWord): TAmdFirmwareChip;
begin
  Result.Generation := Generation;
  Result.GcVersion := Gc;
  Result.Mp0Version := Mp0;
  Result.Mp1Version := Mp1;
  Result.DcnVersion := Dcn;
  Result.SdmaVersion := Sdma;
  Result.VcnVersion := Vcn;
end;

{ The Navi 3x chips with the IP versions Linux's code expects of them. }
function Navi3xChips: specialize TArray<TTestChip>;
begin
  Result := nil;
  SetLength(Result, 3);
  Result[0].Name := 'Navi 31';
  Result[0].Chip := MakeChip(AmdGenerationNavi3x, AmdIpVersion(11, 0, 0), AmdIpVersion(13, 0, 0),
    AmdIpVersion(13, 0, 0), AmdIpVersion(3, 2, 0), AmdIpVersion(6, 0, 0), AmdIpVersion(4, 0, 0));
  Result[1].Name := 'Navi 32';
  Result[1].Chip := MakeChip(AmdGenerationNavi3x, AmdIpVersion(11, 0, 3), AmdIpVersion(13, 0, 10),
    AmdIpVersion(13, 0, 10), AmdIpVersion(3, 2, 0), AmdIpVersion(6, 0, 3), AmdIpVersion(4, 0, 0));
  Result[2].Name := 'Navi 33';
  Result[2].Chip := MakeChip(AmdGenerationNavi3x, AmdIpVersion(11, 0, 2), AmdIpVersion(13, 0, 7),
    AmdIpVersion(13, 0, 7), AmdIpVersion(3, 2, 1), AmdIpVersion(6, 0, 2), AmdIpVersion(4, 0, 4));
end;

function NameOf(constref Chip: TAmdFirmwareChip; Part: TAmdFirmwarePart): string;
var
  Name: TAmdFirmwareName;
begin
  if MakeAmdFirmwareName(Chip, Part, Name) then
    Result := StrPas(@Name[0])
  else
    Result := '(none)';
end;

procedure CheckName(constref Chip: TAmdFirmwareChip; Part: TAmdFirmwarePart; const Expected, What: string);
var
  Actual: string;
begin
  Actual := NameOf(Chip, Part);
  Check(Actual = Expected, What + ' is "' + Actual + '", expected "' + Expected + '"');
end;

procedure TestDeviceIds;
begin
  Check(AmdGenerationOfDeviceId($73DF) = AmdGenerationNavi2x, '73DF (RX 6700 XT) is Navi 2x');
  Check(AmdGenerationOfDeviceId($743F) = AmdGenerationNavi2x, '743F (Navi 24) is Navi 2x');
  Check(AmdGenerationOfDeviceId($7440) = AmdGenerationNavi3x, '7440 (Navi 31) is Navi 3x');
  Check(AmdGenerationOfDeviceId($744C) = AmdGenerationNavi3x, '744C (RX 7900 XTX) is Navi 3x');
  Check(AmdGenerationOfDeviceId($747E) = AmdGenerationNavi3x, '747E (Navi 32) is Navi 3x');
  Check(AmdGenerationOfDeviceId($7480) = AmdGenerationNavi3x, '7480 (Navi 33, RX 7700S) is Navi 3x');
  Check(AmdGenerationOfDeviceId($749F) = AmdGenerationNavi3x, '749F (the last Navi 33 id) is Navi 3x');
  Check(AmdGenerationOfDeviceId($74A0) = AmdGenerationUnknown, '74A0 is no Navi');
  Check(AmdGenerationOfDeviceId($7550) = AmdGenerationNavi4x, '7550 (RX 9070 XT) is Navi 4x');
  Check(AmdGenerationOfDeviceId($15BF) = AmdGenerationRdna3Apu, '15BF (Phoenix, Radeon 780M) is an RDNA3 integrated GPU');
  Check(AmdGenerationOfDeviceId($15C8) = AmdGenerationRdna3Apu, '15C8 (Phoenix 2) is an RDNA3 integrated GPU');
  Check(AmdGenerationOfDeviceId($1900) = AmdGenerationRdna3Apu, '1900 (Hawk Point) is an RDNA3 integrated GPU');
  Check(AmdGenerationOfDeviceId($1681) = AmdGenerationUnknown, '1681 (Rembrandt, integrated) is not taken');
end;

procedure TestGcVersions;
begin
  Check(AmdGenerationOfGc(AmdIpVersion(10, 3, 2)) = AmdGenerationNavi2x, 'GC 10.3.2 is Navi 2x');
  Check(AmdGenerationOfGc(AmdIpVersion(11, 0, 0)) = AmdGenerationNavi3x, 'GC 11.0.0 is Navi 3x');
  Check(AmdGenerationOfGc(AmdIpVersion(11, 0, 2) or $21) = AmdGenerationNavi3x,
    'GC 11.0.2 (with variant and sub-revision) is Navi 3x');
  Check(AmdGenerationOfGc(AmdIpVersion(11, 0, 3)) = AmdGenerationNavi3x, 'GC 11.0.3 is Navi 3x');
  Check(AmdGenerationOfGc(AmdIpVersion(11, 0, 1)) = AmdGenerationRdna3Apu, 'GC 11.0.1 (Phoenix) is integrated');
  Check(AmdGenerationOfGc(AmdIpVersion(11, 0, 4) or $10) = AmdGenerationRdna3Apu,
    'GC 11.0.4 (Phoenix 2, with a variant) is integrated');
  Check(AmdGenerationIsIntegrated(AmdGenerationRdna3Apu) and not AmdGenerationIsIntegrated(AmdGenerationNavi3x),
    'only the RDNA3 integrated generation is integrated');
  Check(StrComp(AmdChipName(AmdIpVersion(11, 0, 1)), 'Phoenix') = 0, 'GC 11.0.1 is Phoenix');
  Check(AmdIsChipWrittenFor(AmdIpVersion(11, 0, 1)), 'GC 11.0.1 is a chip the driver was written for');
  Check(AmdGenerationOfGc(AmdIpVersion(11, 5, 0)) = AmdGenerationUnknown, 'GC 11.5.0 (Strix) is refused');
  Check(AmdIsRdna3Apu(AmdIpVersion(11, 0, 1)) and AmdIsRdna3Apu(AmdIpVersion(11, 0, 4)),
    'GC 11.0.1 and 11.0.4 are named RDNA3 integrated GPUs');
  Check(not AmdIsRdna3Apu(AmdIpVersion(11, 0, 2)), 'GC 11.0.2 is not an integrated GPU');
  Check(AmdGenerationOfGc(AmdIpVersion(12, 0, 1)) = AmdGenerationNavi4x, 'GC 12.0.1 is Navi 4x');
  Check(StrComp(AmdChipName(AmdIpVersion(11, 0, 2)), 'Navi 33') = 0, 'GC 11.0.2 is Navi 33');
  Check(StrComp(AmdChipName(AmdIpVersion(11, 0, 3)), 'Navi 32') = 0, 'GC 11.0.3 is Navi 32');
  Check(StrComp(AmdChipName(AmdIpVersion(11, 0, 0)), 'Navi 31') = 0, 'GC 11.0.0 is Navi 31');
  Check(AmdIsChipWrittenFor(AmdIpVersion(11, 0, 2)), 'GC 11.0.2 is a chip the driver was written for');
  Check(not AmdIsChipWrittenFor(AmdIpVersion(10, 3, 0)), 'GC 10.3.0 is a sibling');
  Check(StrComp(AmdGenerationName(AmdGenerationNavi3x), 'Navi 3x (RDNA3)') = 0, 'Navi 3x''s name');
end;

{ Phoenix (the Framework Laptop 16's Radeon 780M): what Linux's
  MODULE_FIRMWARE lines name for GC 11.0.1, PSP 13.0.4, DCN 3.1.4, SDMA
  6.0.1 and VCN 4.0.2; no secure OS or SMU file. }
function PhoenixChip: TAmdFirmwareChip;
begin
  Result := MakeChip(AmdGenerationRdna3Apu, AmdIpVersion(11, 0, 1), AmdIpVersion(13, 0, 4), AmdIpVersion(13, 0, 4),
    AmdIpVersion(3, 1, 4), AmdIpVersion(6, 0, 1), AmdIpVersion(4, 0, 2));
end;

procedure CheckPhoenixNames;
var
  Phoenix: TAmdFirmwareChip;
begin
  Phoenix := PhoenixChip;
  CheckName(Phoenix, AmdFirmwareDmcub, 'amdgpu/dcn_3_1_4_dmcub.bin', 'Phoenix DMCUB');
  CheckName(Phoenix, AmdFirmwareToc, 'amdgpu/psp_13_0_4_toc.bin', 'Phoenix PSP TOC');
  CheckName(Phoenix, AmdFirmwareSecureOs, '(none)', 'Phoenix secure OS (the processor''s PSP runs)');
  CheckName(Phoenix, AmdFirmwareSmu, '(none)', 'Phoenix SMU (the platform''s firmware)');
  CheckName(Phoenix, AmdFirmwareMes, 'amdgpu/gc_11_0_1_mes_2.bin', 'Phoenix MES');
  CheckName(Phoenix, AmdFirmwareImu, 'amdgpu/gc_11_0_1_imu.bin', 'Phoenix IMU');
  CheckName(Phoenix, AmdFirmwareSdma, 'amdgpu/sdma_6_0_1.bin', 'Phoenix SDMA');
  CheckName(Phoenix, AmdFirmwareVcn, 'amdgpu/vcn_4_0_2.bin', 'Phoenix VCN');
end;

procedure TestFirmwareNames;
var
  Chips: specialize TArray<TTestChip>;
  Navi22: TAmdFirmwareChip;
  Navi48: TAmdFirmwareChip;
  Navi33: TAmdFirmwareChip;
begin
  Navi22 := MakeChip(AmdGenerationNavi2x, AmdIpVersion(10, 3, 2), AmdIpVersion(11, 0, 12), AmdIpVersion(11, 0, 12),
    AmdIpVersion(3, 0, 2), AmdIpVersion(5, 2, 2), AmdIpVersion(3, 0, 33));
  CheckName(Navi22, AmdFirmwareSecureOs, 'amdgpu/navy_flounder_sos.bin', 'Navi 22 SOS');
  CheckName(Navi22, AmdFirmwareSmu, 'amdgpu/navy_flounder_smc.bin', 'Navi 22 SMU');
  CheckName(Navi22, AmdFirmwareCe, 'amdgpu/navy_flounder_ce.bin', 'Navi 22 CE');
  CheckName(Navi22, AmdFirmwareMes, '(none)', 'Navi 22 MES');
  CheckName(Navi22, AmdFirmwareVcn, 'amdgpu/navy_flounder_vcn.bin', 'Navi 22 VCN');

  { Navi 48's names, as the driver's table had them. }
  Navi48 := MakeChip(AmdGenerationNavi4x, AmdIpVersion(12, 0, 1), AmdIpVersion(14, 0, 3), AmdIpVersion(14, 0, 3),
    AmdIpVersion(4, 0, 1), AmdIpVersion(7, 0, 1), AmdIpVersion(5, 0, 0));
  CheckName(Navi48, AmdFirmwareSecureOs, 'amdgpu/psp_14_0_3_sos.bin', 'Navi 48 SOS');
  CheckName(Navi48, AmdFirmwareSmu, 'amdgpu/smu_14_0_3.bin', 'Navi 48 SMU');
  CheckName(Navi48, AmdFirmwareDmcub, 'amdgpu/dcn_4_0_1_dmcub.bin', 'Navi 48 DMCUB');
  CheckName(Navi48, AmdFirmwareSdma, 'amdgpu/sdma_7_0_1.bin', 'Navi 48 SDMA');
  CheckName(Navi48, AmdFirmwareRlc, 'amdgpu/gc_12_0_1_rlc.bin', 'Navi 48 RLC');
  CheckName(Navi48, AmdFirmwareMe, 'amdgpu/gc_12_0_1_me.bin', 'Navi 48 ME');
  CheckName(Navi48, AmdFirmwarePfp, 'amdgpu/gc_12_0_1_pfp.bin', 'Navi 48 PFP');
  CheckName(Navi48, AmdFirmwareCe, '(none)', 'Navi 48 CE');
  CheckName(Navi48, AmdFirmwareMec, 'amdgpu/gc_12_0_1_mec.bin', 'Navi 48 MEC');
  CheckName(Navi48, AmdFirmwareMec2, '(none)', 'Navi 48 MEC2');
  CheckName(Navi48, AmdFirmwareMes, 'amdgpu/gc_12_0_1_mes.bin', 'Navi 48 MES');
  CheckName(Navi48, AmdFirmwareMesKiq, 'amdgpu/gc_12_0_1_mes1.bin', 'Navi 48 MES KIQ');
  CheckName(Navi48, AmdFirmwareImu, 'amdgpu/gc_12_0_1_imu.bin', 'Navi 48 IMU');
  CheckName(Navi48, AmdFirmwareToc, 'amdgpu/gc_12_0_1_toc.bin', 'Navi 48 TOC');
  CheckName(Navi48, AmdFirmwareVcn, 'amdgpu/vcn_5_0_0.bin', 'Navi 48 VCN');

  Chips := Navi3xChips;
  Navi33 := Chips[2].Chip;
  CheckName(Navi33, AmdFirmwareSecureOs, 'amdgpu/psp_13_0_7_sos.bin', 'Navi 33 SOS');
  CheckName(Navi33, AmdFirmwareSmu, 'amdgpu/smu_13_0_7.bin', 'Navi 33 SMU');
  CheckName(Navi33, AmdFirmwareDmcub, 'amdgpu/dcn_3_2_1_dmcub.bin', 'Navi 33 DMCUB');
  CheckName(Navi33, AmdFirmwareSdma, 'amdgpu/sdma_6_0_2.bin', 'Navi 33 SDMA');
  CheckName(Navi33, AmdFirmwareRlc, 'amdgpu/gc_11_0_2_rlc.bin', 'Navi 33 RLC');
  CheckName(Navi33, AmdFirmwareMes, 'amdgpu/gc_11_0_2_mes_2.bin', 'Navi 33 MES (GC 11''s "_2")');
  CheckName(Navi33, AmdFirmwareMesKiq, 'amdgpu/gc_11_0_2_mes1.bin', 'Navi 33 MES KIQ');
  CheckName(Navi33, AmdFirmwareImu, 'amdgpu/gc_11_0_2_imu.bin', 'Navi 33 IMU');
  CheckName(Navi33, AmdFirmwareToc, '(none)', 'Navi 33 TOC (with the PSP''s)');
  CheckName(Navi33, AmdFirmwareCe, '(none)', 'Navi 33 CE');
  CheckName(Navi33, AmdFirmwareVcn, 'amdgpu/vcn_4_0_4.bin', 'Navi 33 VCN');
  CheckName(Chips[0].Chip, AmdFirmwareSecureOs, 'amdgpu/psp_13_0_0_sos.bin', 'Navi 31 SOS');
  CheckName(Chips[0].Chip, AmdFirmwareDmcub, 'amdgpu/dcn_3_2_0_dmcub.bin', 'Navi 31 DMCUB');
  CheckName(Chips[1].Chip, AmdFirmwareSecureOs, 'amdgpu/psp_13_0_10_sos.bin', 'Navi 32 SOS');
  CheckName(Chips[1].Chip, AmdFirmwareSmu, 'amdgpu/smu_13_0_10.bin', 'Navi 32 SMU');
  CheckName(Chips[1].Chip, AmdFirmwareSdma, 'amdgpu/sdma_6_0_3.bin', 'Navi 32 SDMA');
  CheckPhoenixNames;
  { The variant and sub-revision of discovery's versions are not part
    of the name. }
  Navi33.SdmaVersion := Navi33.SdmaVersion or $21;
  CheckName(Navi33, AmdFirmwareSdma, 'amdgpu/sdma_6_0_2.bin', 'Navi 33 SDMA with variant bits');
  Navi33.Generation := AmdGenerationUnknown;
  CheckName(Navi33, AmdFirmwareSecureOs, '(none)', 'an unknown generation');
end;

procedure TestDisplayRegisters;
var
  Registers: TAmdDcnRegisters;
begin
  Check(ChooseAmdDcnRegisters(AmdGenerationNavi3x, AmdIpVersion(3, 2, 1), Registers), 'DCN 3.2.1 known');
  Check(StrComp(Registers.Name, 'DCN 3.2.1') = 0, 'Navi 33 gets DCN 3.2.1''s registers');
  CheckNumber(Registers.PipeCount, 4, 'DCN 3.2.1 pipes');
  CheckNumber(Registers.Pipes[0].OtgControl.Offset, $1B41, 'DCN 3.2.1 OTG0_OTG_CONTROL');
  CheckNumber(Registers.Pipes[3].OtgControl.Offset, $1CC1, 'DCN 3.2.1 OTG3_OTG_CONTROL');
  CheckNumber(Registers.Pipes[1].SurfaceAddress.Offset, $06E6, 'DCN 3.2.1 HUBPREQ1 primary surface address');
  CheckNumber(Registers.Pipes[0].OtgControl.Segment, 2, 'DCN 3.2.1 OTG segment');
  CheckNumber(Registers.FrameCount.Mask, $00FFFFFF, 'DCN 3.2.1 frame counter field');
  CheckNumber(GetRegisterField($00380780, Registers.ViewportWidth), $780, 'viewport width 1920');
  CheckNumber(GetRegisterField($04380780, Registers.ViewportHeight), $438, 'viewport height 1080');
  Check(ChooseAmdDcnRegisters(AmdGenerationNavi3x, AmdIpVersion(3, 2, 0), Registers) and
    (StrComp(Registers.Name, 'DCN 3.2.0') = 0) and (Registers.PipeCount = 4), 'Navi 31 and 32 get DCN 3.2.0, 4 pipes');
  Check(ChooseAmdDcnRegisters(AmdGenerationNavi2x, AmdIpVersion(3, 0, 2), Registers) and (Registers.PipeCount = 5),
    'Navi 2x keeps DCN 3.0.2''s five pipes');
  Check(ChooseAmdDcnRegisters(AmdGenerationNavi4x, AmdIpVersion(4, 0, 1), Registers) and (Registers.PipeCount = 4),
    'Navi 4x keeps DCN 4.0.1''s four pipes');
  Check(not ChooseAmdDcnRegisters(AmdGenerationUnknown, AmdIpVersion(3, 1, 4), Registers),
    'no registers for an unknown generation');
  { Phoenix: dcn_3_1_4_offset.h. }
  Check(ChooseAmdDcnRegisters(AmdGenerationRdna3Apu, AmdIpVersion(3, 1, 4), Registers) and
    (StrComp(Registers.Name, 'DCN 3.1.4') = 0), 'Phoenix gets DCN 3.1.4''s registers');
  CheckNumber(Registers.PipeCount, 4, 'DCN 3.1.4 pipes');
  CheckNumber(Registers.Pipes[0].OtgControl.Offset, $1B41, 'DCN 3.1.4 OTG0_OTG_CONTROL');
  CheckNumber(Registers.Pipes[0].OtgControl.Segment, 2, 'DCN 3.1.4 OTG segment');
  CheckNumber(Registers.DmcubControl.Offset, $01F6, 'DCN 3.1.4 DMCUB_CNTL');
  CheckNumber(Registers.DmcubBootStatus.Offset, $01E3, 'DCN 3.1.4 DMCUB_SCRATCH0 (the boot status)');
  CheckNumber(Registers.FlipType.Mask, $00000002, 'DCN 3.1.4 SURFACE_FLIP_TYPE');
  Check(not ChooseAmdDcnRegisters(AmdGenerationRdna3Apu, AmdIpVersion(3, 5, 0), Registers),
    'an integrated GPU with another DCN (Strix''s 3.5) is refused');
  Check(ChooseAmdDcnRegisters(AmdGenerationNavi3x, AmdIpVersion(3, 2, 1), Registers) and
    (Registers.DmcubBootStatus.Offset = 0), 'DCN 3.2.1 has no boot status register in its record');
end;

{ linux-firmware's Phoenix files: each one's common header. }
procedure RunPhoenixFirmwareTests;
var
  Part: TAmdFirmwarePart;
  Name: TAmdFirmwareName;
  Data: TBytes;
  Header: TAmdFirmwareHeader;
  Missing: Integer;
begin
  Missing := 0;
  for Part := Low(TAmdFirmwarePart) to High(TAmdFirmwarePart) do
  begin
    if not MakeAmdFirmwareName(PhoenixChip, Part, Name) then
      Continue;
    if not ReadWholeFile(LinuxFirmwareDirectory + StrPas(@Name[0]), Data) or (Length(Data) = 0) then
    begin
      Inc(Missing);
      Continue;
    end;
    CheckNumber(Ord(ParseAmdFirmwareHeader(@Data[0], Length(Data), Header)), Ord(FirmwareParsed),
      StrPas(@Name[0]) + ' common header');
    Check(Header.CodeBytes > 0, StrPas(@Name[0]) + ' has code');
  end;
  if Missing > 0 then
    WriteLn('amdgpu-logic-test: ', Missing, ' Phoenix firmware files are not in ', LinuxFirmwareDirectory, ', skipped');
end;

procedure RunChipTests;
begin
  RunPhoenixFirmwareTests;
  TestDeviceIds;
  TestGcVersions;
  TestFirmwareNames;
  TestDisplayRegisters;
end;

{ A secure OS file's parts as Linux's psp_init_sos_microcode finds them. }
procedure CheckSecureOs(Data: PByte; Size: LongWord; const ChipName: string; Mp0: LongWord);
var
  Sos: TPspSosFile;
  Mp0Revision: Byte;
begin
  CheckNumber(Ord(ParsePspSosFile(Data, Size, Sos)), Ord(FirmwareParsed), ChipName + ' SOS file parses');
  CheckNumber(Sos.Header.HeaderVersionMajor, 2, ChipName + ' SOS header v2');
  Check(Sos.Parts[PspPartKeyDatabase].Present and Sos.Parts[PspPartSystemDriver].Present and
    Sos.Parts[PspPartSos].Present and Sos.Parts[PspPartTableOfContents].Present,
    ChipName + ' SOS file has the KDB, the system driver, the SOS and the TOC');
  Mp0Revision := AmdIpRevision(Mp0);
  if Mp0Revision = 10 then
    { psp_13_0_10_sos.bin: no SPL; the SoC, interface, debug and RAS
      drivers instead. }
    Check(not Sos.Parts[PspPartSpl].Present and Sos.Parts[PspPartSocDriver].Present and
      Sos.Parts[PspPartInterfaceDriver].Present and Sos.Parts[PspPartDebugDriver].Present and
      Sos.Parts[PspPartRasDriver].Present, ChipName + ' SOS file: SoC, interface, debug and RAS drivers, no SPL')
  else
    Check(Sos.Parts[PspPartSpl].Present and not Sos.Parts[PspPartSocDriver].Present,
      ChipName + ' SOS file: an SPL, no SoC driver');
end;

procedure RunNavi3xFirmwareTests;
var
  Chips: specialize TArray<TTestChip>;
  ChipIndex: Integer;
  Part: TAmdFirmwarePart;
  Name: TAmdFirmwareName;
  Path: string;
  Data: TBytes;
  Header: TAmdFirmwareHeader;
  Found: Integer;
  Missing: Integer;
begin
  Chips := Navi3xChips;
  Found := 0;
  Missing := 0;
  for ChipIndex := 0 to High(Chips) do
    for Part := Low(TAmdFirmwarePart) to High(TAmdFirmwarePart) do
    begin
      if not MakeAmdFirmwareName(Chips[ChipIndex].Chip, Part, Name) then
        Continue;
      Path := LinuxFirmwareDirectory + StrPas(@Name[0]);
      if not ReadWholeFile(Path, Data) or (Length(Data) = 0) then
      begin
        Inc(Missing);
        Continue;
      end;
      Inc(Found);
      CheckNumber(Ord(ParseAmdFirmwareHeader(@Data[0], Length(Data), Header)), Ord(FirmwareParsed),
        StrPas(@Name[0]) + ' common header');
      Check(Header.CodeBytes > 0, StrPas(@Name[0]) + ' has code');
      if Part = AmdFirmwareSecureOs then
        CheckSecureOs(@Data[0], Length(Data), Chips[ChipIndex].Name, Chips[ChipIndex].Chip.Mp0Version);
    end;
  if Missing > 0 then
    WriteLn('amdgpu-logic-test: ', Missing, ' of ', Found + Missing, ' Navi 3x firmware files are not in ',
      LinuxFirmwareDirectory, ', skipped');
end;

end.
