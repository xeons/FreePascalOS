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
  The names of the firmware files an AMD GPU needs (docs/architecture/amd-graphics.md,
  "Firmware: the PSP loads it"), as linux-firmware has them and Linux's
  MODULE_FIRMWARE lines request them: Navi 22 by its code name
  (navy_flounder_sos.bin), the chips after it by the version of the IP
  block each file is for (psp_13_0_7_sos.bin, smu_13_0_7.bin,
  gc_11_0_2_rlc.bin, dcn_3_2_1_dmcub.bin, sdma_6_0_2.bin, vcn_4_0_4.bin),
  so Navi 3x and Navi 4x need no table per chip. Phoenix's integrated
  GPU has no secure OS or SMU file (the processor's PSP and SMU run the
  platform's own firmware); its PSP's table of contents is
  psp_13_0_4_toc.bin. Pure, for the host tests.

  The names follow Linux's drivers/gpu/drm/amd/amdgpu/amdgpu_ucode.c
  (amdgpu_ucode_ip_version_decode), amdgpu_mes.c (amdgpu_mes_init_microcode:
  GC 11's scheduler firmware is "_mes_2"), psp_v13_0.c, psp_v14_0.c,
  gfx_v11_0.c, gfx_v12_0.c, imu_v11_0.c, sdma_v6_0.c, amdgpu_vcn.c and
  display/amdgpu_dm/amdgpu_dm.c, which carry this notice:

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
unit AmdGpu.FirmwareNames;

{$mode objfpc}

interface

uses
  AmdGpu.ChipFamilies;

const
  AmdFirmwareNameLength = 63;

type
  { The files the driver loads. }
  TAmdFirmwarePart = (AmdFirmwareSecureOs, AmdFirmwareSmu, AmdFirmwareDmcub, AmdFirmwareSdma, AmdFirmwareRlc,
    AmdFirmwareMe, AmdFirmwarePfp, AmdFirmwareCe, AmdFirmwareMec, AmdFirmwareMec2, AmdFirmwareMes,
    AmdFirmwareMesKiq, AmdFirmwareImu, AmdFirmwareToc, AmdFirmwareVcn);

  { What picks the names: the generation and the IP versions (as
    AmdIpVersionOf gives them). }
  TAmdFirmwareChip = record
    Generation: TAmdGeneration;
    GcVersion: LongWord;
    Mp0Version: LongWord;
    Mp1Version: LongWord;
    DcnVersion: LongWord;
    SdmaVersion: LongWord;
    VcnVersion: LongWord;
  end;

  TAmdFirmwareName = array[0..AmdFirmwareNameLength] of Char;

{ The file's name under /lib/firmware ("amdgpu/..."), False when the chip
  has no such part (Navi 3x and 4x have no CE or MEC2, Navi 2x no MES or
  IMU) or its generation is unknown. }
function MakeAmdFirmwareName(constref Chip: TAmdFirmwareChip; Part: TAmdFirmwarePart;
  out Name: TAmdFirmwareName): Boolean;

function AmdFirmwarePartName(Part: TAmdFirmwarePart): PChar;

implementation

uses
  AmdGpu.Discovery;

const
  PartNames: array[TAmdFirmwarePart] of PChar = ('secure OS', 'SMU', 'DMCUB', 'SDMA', 'RLC', 'ME', 'PFP', 'CE',
    'MEC', 'MEC2', 'MES', 'MES KIQ', 'IMU', 'TOC', 'VCN');

  { Navi 22 (Linux's navy_flounder names). }
  Navi22Names: array[TAmdFirmwarePart] of PChar = ('navy_flounder_sos', 'navy_flounder_smc',
    'navy_flounder_dmcub', 'navy_flounder_sdma', 'navy_flounder_rlc', 'navy_flounder_me', 'navy_flounder_pfp',
    'navy_flounder_ce', 'navy_flounder_mec', 'navy_flounder_mec2', nil, nil, nil, nil, 'navy_flounder_vcn');

type
  TNameBuilder = record
    Name: ^TAmdFirmwareName;
    Length: LongInt;
  end;

procedure Add(var Builder: TNameBuilder; Text: PChar);
var
  Index: LongInt;
begin
  Index := 0;
  while (Text[Index] <> #0) and (Builder.Length < AmdFirmwareNameLength) do
  begin
    Builder.Name^[Builder.Length] := Text[Index];
    Inc(Builder.Length);
    Inc(Index);
  end;
  Builder.Name^[Builder.Length] := #0;
end;

procedure AddNumber(var Builder: TNameBuilder; Value: Byte);
var
  Digits: array[0..3] of Char;
  Count: LongInt;
  Index: LongInt;
begin
  Count := 0;
  repeat
    Digits[Count] := Char(Ord('0') + Value mod 10);
    Value := Value div 10;
    Inc(Count);
  until Value = 0;
  for Index := Count - 1 downto 0 do
    if Builder.Length < AmdFirmwareNameLength then
    begin
      Builder.Name^[Builder.Length] := Digits[Index];
      Inc(Builder.Length);
    end;
  Builder.Name^[Builder.Length] := #0;
end;

{ amdgpu_ucode_ip_version_decode: "gc_11_0_2". }
procedure AddPrefix(var Builder: TNameBuilder; Block: PChar; Version: LongWord);
begin
  Add(Builder, Block);
  Add(Builder, '_');
  AddNumber(Builder, AmdIpMajor(Version));
  Add(Builder, '_');
  AddNumber(Builder, AmdIpMinor(Version));
  Add(Builder, '_');
  AddNumber(Builder, AmdIpRevision(Version));
end;

{ The name after "amdgpu/" for a chip named by IP versions; False when it
  has no such part. }
function AddVersionedName(var Builder: TNameBuilder; constref Chip: TAmdFirmwareChip;
  Part: TAmdFirmwarePart): Boolean;
var
  Gc: LongWord;
  Gc11: Boolean;
begin
  Gc := AmdIpVersionBase(Chip.GcVersion);
  Gc11 := AmdIpMajor(Gc) = 11;
  Result := True;
  case Part of
    AmdFirmwareSecureOs:
      begin
        AddPrefix(Builder, 'psp', AmdIpVersionBase(Chip.Mp0Version));
        Add(Builder, '_sos');
      end;
    AmdFirmwareSmu: AddPrefix(Builder, 'smu', AmdIpVersionBase(Chip.Mp1Version));
    AmdFirmwareDmcub:
      begin
        AddPrefix(Builder, 'dcn', AmdIpVersionBase(Chip.DcnVersion));
        Add(Builder, '_dmcub');
      end;
    AmdFirmwareSdma: AddPrefix(Builder, 'sdma', AmdIpVersionBase(Chip.SdmaVersion));
    AmdFirmwareVcn: AddPrefix(Builder, 'vcn', AmdIpVersionBase(Chip.VcnVersion));
    AmdFirmwareRlc, AmdFirmwareMe, AmdFirmwarePfp, AmdFirmwareMec, AmdFirmwareMes, AmdFirmwareMesKiq,
    AmdFirmwareImu, AmdFirmwareToc:
      begin
        { The TOC of the RLC's autoload is a file of its own on GC 12
          only (GC 11's comes with the PSP's). }
        if (Part = AmdFirmwareToc) and Gc11 then
          Exit(False);
        AddPrefix(Builder, 'gc', Gc);
        case Part of
          AmdFirmwareRlc: Add(Builder, '_rlc');
          AmdFirmwareMe: Add(Builder, '_me');
          AmdFirmwarePfp: Add(Builder, '_pfp');
          AmdFirmwareMec: Add(Builder, '_mec');
          AmdFirmwareMes:
            if Gc11 then
              Add(Builder, '_mes_2')
            else
              Add(Builder, '_mes');
          AmdFirmwareMesKiq: Add(Builder, '_mes1');
          AmdFirmwareImu: Add(Builder, '_imu');
          AmdFirmwareToc: Add(Builder, '_toc');
        end;
      end;
  else
    Result := False;
  end;
end;

function MakeAmdFirmwareName(constref Chip: TAmdFirmwareChip; Part: TAmdFirmwarePart;
  out Name: TAmdFirmwareName): Boolean;
var
  Builder: TNameBuilder;
begin
  Name[0] := #0;
  Builder.Name := @Name;
  Builder.Length := 0;
  Add(Builder, 'amdgpu/');
  case Chip.Generation of
    AmdGenerationNavi2x:
      begin
        Result := Navi22Names[Part] <> nil;
        if Result then
          Add(Builder, Navi22Names[Part]);
      end;
    AmdGenerationNavi3x, AmdGenerationNavi4x: Result := AddVersionedName(Builder, Chip, Part);
    { psp_v13_0_init_microcode for MP0 13.0.4 asks for the TOC and the
      trusted applications only; smu_v13_0_4 has no firmware file. }
    AmdGenerationRdna3Apu:
      case Part of
        AmdFirmwareSecureOs, AmdFirmwareSmu: Result := False;
        AmdFirmwareToc:
          begin
            AddPrefix(Builder, 'psp', AmdIpVersionBase(Chip.Mp0Version));
            Add(Builder, '_toc');
            Result := True;
          end;
      else
        Result := AddVersionedName(Builder, Chip, Part);
      end;
  else
    Result := False;
  end;
  if Result then
    Add(Builder, '.bin')
  else
    Name[0] := #0;
end;

function AmdFirmwarePartName(Part: TAmdFirmwarePart): PChar;
begin
  Result := PartNames[Part];
end;

end.
