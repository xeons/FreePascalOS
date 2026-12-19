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
  Where VRAM is in an AMD GPU's memory controller (MC) address space
  (docs/architecture/amd-graphics.md, "Memory: VRAM, the GART, GPU addresses"), as the
  video BIOS set the MMHUB up: the MMHUB's registers for it per version
  (MMHUB 2.0 on Navi 2x, 3.0.0 on Navi 31 and 32, 3.0.2 on Navi 33 - the
  same registers at other offsets - 3.0.1 on Phoenix and 3.3 on Phoenix
  2, whose "VRAM" is a carve-out of system memory, and 4.1.0 on Navi 4x)
  and the
  arithmetic from their values: FB_BASE and FB_OFFSET are in 16 MiB
  units, VRAM ends its size (RCC_CONFIG_MEMSIZE) after its base. Pure:
  AmdGpu.Identify reads the registers, the host tests check the
  arithmetic.

  Translated from Linux's drivers/gpu/drm/amd/amdgpu/gmc_v11_0.c
  (gmc_v11_0_vram_gtt_location, gmc_v11_0_set_mmhub_funcs),
  mmhub_v3_0.c, mmhub_v3_0_1.c, mmhub_v3_0_2.c and mmhub_v3_3.c
  (get_fb_location, get_mc_fb_offset),
  and amdgpu_gmc.c (amdgpu_gmc_vram_location), which carry this notice:

  Copyright 2021 Advanced Micro Devices, Inc.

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
unit AmdGpu.VramLocation;

{$mode objfpc}

interface

uses
  AmdGpu.RegisterTypes,
  AmdGpu.ChipFamilies;

type
  { The MMHUB registers that say where VRAM is. }
  TAmdMmhubRegisters = record
    { "MMHUB 3.0.2", for the log. }
    Name: PChar;
    FbLocationBase: TAmdRegister;
    FbLocationTop: TAmdRegister;
    FbOffset: TAmdRegister;
    FbBase: TAmdRegisterField;
    FbTop: TAmdRegisterField;
    FbOffsetField: TAmdRegisterField;
  end;

  TAmdVramLocation = record
    { The MC addresses of VRAM's first and last bytes. }
    McBase: QWord;
    McTop: QWord;
    { Where VRAM is for the memory controller's own physical addresses
      (MC_VM_FB_OFFSET; Linux's vm_manager.vram_base_offset). }
    BaseOffset: QWord;
  end;

{ The registers of the generation's MMHUB (MmhubVersion as
  AmdIpVersionOf gives it); False for a generation the driver does not
  know. }
function ChooseAmdMmhubRegisters(Generation: TAmdGeneration; MmhubVersion: LongWord;
  out Registers: TAmdMmhubRegisters): Boolean;

{ VRAM's place from the three registers' values and VRAM's size in bytes
  (RCC_CONFIG_MEMSIZE); with no size, FB_TOP gives the end. }
procedure ComputeAmdVramLocation(constref Registers: TAmdMmhubRegisters; BaseValue, TopValue, OffsetValue: LongWord;
  VramBytes: QWord; out Location: TAmdVramLocation);

implementation

uses
  Runtime.Memory,
  AmdGpu.Discovery,
  AmdGpu.Reg.Mmhub200,
  AmdGpu.Reg.Mmhub300,
  AmdGpu.Reg.Mmhub301,
  AmdGpu.Reg.Mmhub302,
  AmdGpu.Reg.Mmhub330,
  AmdGpu.Reg.Mmhub410;

const
  { FB_BASE, FB_TOP and FB_OFFSET count 16 MiB units. }
  FbUnitShift = 24;
  FbUnitLast = $FFFFFF;

function ChooseAmdMmhubRegisters(Generation: TAmdGeneration; MmhubVersion: LongWord;
  out Registers: TAmdMmhubRegisters): Boolean;
begin
  Result := True;
  case Generation of
    AmdGenerationNavi2x:
      begin
        Registers.Name := 'MMHUB 2.0';
        Registers.FbLocationBase := AmdGpu.Reg.Mmhub200.RegMmmcVmFbLocationBase;
        Registers.FbLocationTop := AmdGpu.Reg.Mmhub200.RegMmmcVmFbLocationTop;
        Registers.FbOffset := AmdGpu.Reg.Mmhub200.RegMmmcVmFbOffset;
        Registers.FbBase := AmdGpu.Reg.Mmhub200.FieldMmmcVmFbLocationBaseFbBase;
        Registers.FbTop := AmdGpu.Reg.Mmhub200.FieldMmmcVmFbLocationTopFbTop;
        Registers.FbOffsetField := AmdGpu.Reg.Mmhub200.FieldMmmcVmFbOffsetFbOffset;
      end;
    AmdGenerationNavi3x:
      { gmc_v11_0_set_mmhub_funcs: 3.0.2 has its own unit, the other
        discrete chips' MMHUB is 3.0.0's. }
      if AmdIpVersionBase(MmhubVersion) = AmdIpVersion(3, 0, 2) then
      begin
        Registers.Name := 'MMHUB 3.0.2';
        Registers.FbLocationBase := AmdGpu.Reg.Mmhub302.RegMmmcVmFbLocationBase;
        Registers.FbLocationTop := AmdGpu.Reg.Mmhub302.RegMmmcVmFbLocationTop;
        Registers.FbOffset := AmdGpu.Reg.Mmhub302.RegMmmcVmFbOffset;
        Registers.FbBase := AmdGpu.Reg.Mmhub302.FieldMmmcVmFbLocationBaseFbBase;
        Registers.FbTop := AmdGpu.Reg.Mmhub302.FieldMmmcVmFbLocationTopFbTop;
        Registers.FbOffsetField := AmdGpu.Reg.Mmhub302.FieldMmmcVmFbOffsetFbOffset;
      end
      else
      begin
        Registers.Name := 'MMHUB 3.0.0';
        Registers.FbLocationBase := AmdGpu.Reg.Mmhub300.RegMmmcVmFbLocationBase;
        Registers.FbLocationTop := AmdGpu.Reg.Mmhub300.RegMmmcVmFbLocationTop;
        Registers.FbOffset := AmdGpu.Reg.Mmhub300.RegMmmcVmFbOffset;
        Registers.FbBase := AmdGpu.Reg.Mmhub300.FieldMmmcVmFbLocationBaseFbBase;
        Registers.FbTop := AmdGpu.Reg.Mmhub300.FieldMmmcVmFbLocationTopFbTop;
        Registers.FbOffsetField := AmdGpu.Reg.Mmhub300.FieldMmmcVmFbOffsetFbOffset;
      end;
    AmdGenerationRdna3Apu:
      { gmc_v11_0_set_mmhub_funcs: 3.0.1 is Phoenix's (mmhub_v3_0_1.c),
        3.3.x Phoenix 2's and Hawk Point's (mmhub_v3_3.c). }
      if AmdIpVersionBase(MmhubVersion) = AmdIpVersion(3, 0, 1) then
      begin
        Registers.Name := 'MMHUB 3.0.1';
        Registers.FbLocationBase := AmdGpu.Reg.Mmhub301.RegMmmcVmFbLocationBase;
        Registers.FbLocationTop := AmdGpu.Reg.Mmhub301.RegMmmcVmFbLocationTop;
        Registers.FbOffset := AmdGpu.Reg.Mmhub301.RegMmmcVmFbOffset;
        Registers.FbBase := AmdGpu.Reg.Mmhub301.FieldMmmcVmFbLocationBaseFbBase;
        Registers.FbTop := AmdGpu.Reg.Mmhub301.FieldMmmcVmFbLocationTopFbTop;
        Registers.FbOffsetField := AmdGpu.Reg.Mmhub301.FieldMmmcVmFbOffsetFbOffset;
      end
      else if (AmdIpMajor(MmhubVersion) = 3) and (AmdIpMinor(MmhubVersion) = 3) then
      begin
        Registers.Name := 'MMHUB 3.3';
        Registers.FbLocationBase := AmdGpu.Reg.Mmhub330.RegMmmcVmFbLocationBase;
        Registers.FbLocationTop := AmdGpu.Reg.Mmhub330.RegMmmcVmFbLocationTop;
        Registers.FbOffset := AmdGpu.Reg.Mmhub330.RegMmmcVmFbOffset;
        Registers.FbBase := AmdGpu.Reg.Mmhub330.FieldMmmcVmFbLocationBaseFbBase;
        Registers.FbTop := AmdGpu.Reg.Mmhub330.FieldMmmcVmFbLocationTopFbTop;
        Registers.FbOffsetField := AmdGpu.Reg.Mmhub330.FieldMmmcVmFbOffsetFbOffset;
      end
      else
      begin
        ZeroMemory(@Registers, SizeOf(Registers));
        Result := False;
      end;
    AmdGenerationNavi4x:
      begin
        Registers.Name := 'MMHUB 4.1.0';
        Registers.FbLocationBase := AmdGpu.Reg.Mmhub410.RegMmmcVmFbLocationBase;
        Registers.FbLocationTop := AmdGpu.Reg.Mmhub410.RegMmmcVmFbLocationTop;
        Registers.FbOffset := AmdGpu.Reg.Mmhub410.RegMmmcVmFbOffset;
        Registers.FbBase := AmdGpu.Reg.Mmhub410.FieldMmmcVmFbLocationBaseFbBase;
        Registers.FbTop := AmdGpu.Reg.Mmhub410.FieldMmmcVmFbLocationTopFbTop;
        Registers.FbOffsetField := AmdGpu.Reg.Mmhub410.FieldMmmcVmFbOffsetFbOffset;
      end;
  else
    ZeroMemory(@Registers, SizeOf(Registers));
    Result := False;
  end;
end;

procedure ComputeAmdVramLocation(constref Registers: TAmdMmhubRegisters; BaseValue, TopValue, OffsetValue: LongWord;
  VramBytes: QWord; out Location: TAmdVramLocation);
begin
  Location.McBase := QWord(GetRegisterField(BaseValue, Registers.FbBase)) shl FbUnitShift;
  Location.BaseOffset := QWord(GetRegisterField(OffsetValue, Registers.FbOffsetField)) shl FbUnitShift;
  { amdgpu_gmc_vram_location: the end is the base plus the size. }
  if VramBytes <> 0 then
    Location.McTop := Location.McBase + VramBytes - 1
  else
    Location.McTop := (QWord(GetRegisterField(TopValue, Registers.FbTop)) shl FbUnitShift) or FbUnitLast;
end;

end.
