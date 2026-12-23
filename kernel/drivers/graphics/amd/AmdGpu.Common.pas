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
  The AMD driver's second stage, "common" (docs/architecture/amd-graphics.md, "Order of
  bring-up and options", step 2): the bus interface set up the way
  Linux's nv_common_hw_init (Navi 2x, NBIO 3.3 through nbio_v2_3),
  soc21_common_hw_init (Navi 3x, NBIO 4.3) and soc24_common_hw_init
  (Navi 4x, NBIF 6.3.1) do it - bus mastering, the
  HDP flush registers remapped into the hole at the top of the register
  BAR's first 512 KiB, the doorbell aperture on - and the host data path
  (HDP) flush and invalidate the other stages use around the
  processor's accesses to VRAM. ASPM and the PCIe read-request tweak of
  init_registers are left as the firmware set them (on NBIO 4.3.0 that
  is the soft-reset strap of the USB-C function only).

  Translated from Linux's drivers/gpu/drm/amd/amdgpu/nbio_v2_3.c
  (remap_hdp_registers, enable_doorbell_aperture, set_reg_remap),
  nbio_v4_3.c and nbif_v6_3_1.c (the same), soc21.c
  (soc21_common_hw_init), amdgpu_hdp.c (amdgpu_hdp_generic_flush) and
  hdp_v5_0.c (hdp_v5_0_invalidate_hdp; HDP 6.0 and 7.0 have no read
  cache to invalidate), which carry this notice:

  Copyright 2019 Advanced Micro Devices, Inc.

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
unit AmdGpu.Common;

{$mode objfpc}

interface

uses
  AmdGpu.Device;

const
  { MMIO_REG_HOLE_OFFSET: where the HDP flush registers are remapped
    (bytes into the register BAR), and their places in that page
    (KFD_MMIO_REMAP_HDP_MEM_FLUSH_CNTL, ..._REG_FLUSH_CNTL). }
  AmdRegisterHoleOffset = $80000 - 4096;
  AmdRemapHdpMemoryFlush = 0;
  AmdRemapHdpRegisterFlush = 4;

{ Stage 2. }
function StartAmdCommon(Gpu: PAmdGpu): Boolean;

{ Writes of the processor to VRAM through the BAR reach memory (before
  the GPU is told to read them). }
procedure FlushAmdHostDataPath(Gpu: PAmdGpu);
{ Reads of the processor from VRAM see what the GPU wrote since. }
procedure InvalidateAmdHostDataPath(Gpu: PAmdGpu);

implementation

uses
  Io.Pci,
  Debug.Output,
  AmdGpu.Discovery,
  AmdGpu.RegisterTypes,
  AmdGpu.Registers,
  AmdGpu.Log,
  AmdGpu.ChipFamilies,
  AmdGpu.Reg.Nbio23,
  AmdGpu.Reg.Nbio430,
  AmdGpu.Reg.Nbif631,
  AmdGpu.Reg.Hdp500;

procedure FlushAmdHostDataPath(Gpu: PAmdGpu);
begin
  WriteRegisterDword(Gpu, (AmdRegisterHoleOffset + AmdRemapHdpMemoryFlush) div 4, 0);
  { A read after the write makes sure it is done (Linux reads the memory
    size register). }
  ReadRegisterDword(Gpu, AmdRccConfigMemsizeFixed);
end;

procedure InvalidateAmdHostDataPath(Gpu: PAmdGpu);
begin
  { HDP 6 (Navi 3x) and HDP 7 (Navi 4x) have no read cache to
    invalidate. }
  if Gpu^.Generation <> AmdGenerationNavi2x then
    Exit;
  WriteIpRegister(Gpu, AmdIpHdp, AmdGpu.Reg.Hdp500.RegHdpReadCacheInvalidate, 1);
  ReadIpRegister(Gpu, AmdIpHdp, AmdGpu.Reg.Hdp500.RegHdpReadCacheInvalidate);
end;

type
  { The bus interface's registers this stage writes. }
  TBusInterfaceRegisters = record
    RemapMemoryFlush: TAmdRegister;
    RemapRegisterFlush: TAmdRegister;
    DoorbellApertureEnable: TAmdRegister;
    DoorbellApertureEnableField: TAmdRegisterField;
  end;

{ NBIO 3.3 (Navi 2x), NBIO 4.3 (Navi 3x) or NBIF 6.3.1 (Navi 4x). }
procedure ChooseBusInterfaceRegisters(Gpu: PAmdGpu; out Registers: TBusInterfaceRegisters);
begin
  case Gpu^.Generation of
    AmdGenerationNavi2x:
      begin
        Registers.RemapMemoryFlush := AmdGpu.Reg.Nbio23.RegRemapHdpMemFlushCntl;
        Registers.RemapRegisterFlush := AmdGpu.Reg.Nbio23.RegRemapHdpRegFlushCntl;
        Registers.DoorbellApertureEnable := AmdGpu.Reg.Nbio23.RegRccDev0Epf0RccDoorbellAperEn;
        Registers.DoorbellApertureEnableField := AmdGpu.Reg.Nbio23.FieldRccDev0Epf0RccDoorbellAperEnBifDoorbellAperEn;
      end;
    AmdGenerationNavi3x:
      begin
        Registers.RemapMemoryFlush := AmdGpu.Reg.Nbio430.RegRemapHdpMemFlushCntl;
        Registers.RemapRegisterFlush := AmdGpu.Reg.Nbio430.RegRemapHdpRegFlushCntl;
        Registers.DoorbellApertureEnable := AmdGpu.Reg.Nbio430.RegRccDev0Epf0RccDoorbellAperEn;
        Registers.DoorbellApertureEnableField :=
          AmdGpu.Reg.Nbio430.FieldRccDev0Epf0RccDoorbellAperEnBifDoorbellAperEn;
      end;
  else
    begin
      Registers.RemapMemoryFlush := AmdGpu.Reg.Nbif631.RegRemapHdpMemFlushCntl;
      Registers.RemapRegisterFlush := AmdGpu.Reg.Nbif631.RegRemapHdpRegFlushCntl;
      Registers.DoorbellApertureEnable := AmdGpu.Reg.Nbif631.RegRccDev0Epf0RccDoorbellAperEn;
      Registers.DoorbellApertureEnableField := AmdGpu.Reg.Nbif631.FieldRccDev0Epf0RccDoorbellAperEnBifDoorbellAperEn;
    end;
  end;
end;

procedure RemapHostDataPathRegisters(Gpu: PAmdGpu; constref Registers: TBusInterfaceRegisters);
begin
  WriteIpRegister(Gpu, AmdIpNbio, Registers.RemapMemoryFlush, AmdRegisterHoleOffset + AmdRemapHdpMemoryFlush);
  WriteIpRegister(Gpu, AmdIpNbio, Registers.RemapRegisterFlush, AmdRegisterHoleOffset + AmdRemapHdpRegisterFlush);
end;

procedure EnableDoorbellAperture(Gpu: PAmdGpu; constref Registers: TBusInterfaceRegisters);
begin
  WriteIpRegisterField(Gpu, AmdIpNbio, Registers.DoorbellApertureEnable, Registers.DoorbellApertureEnableField, 1);
end;

function StartAmdCommon(Gpu: PAmdGpu): Boolean;
var
  Registers: TBusInterfaceRegisters;
begin
  Result := False;
  if Gpu^.RegistersBytes < AmdRegisterHoleOffset + 4096 then
  begin
    AmdLog(Gpu, 'the register BAR is smaller than 512 KiB: no room for the HDP flush registers');
    Exit;
  end;
  { The PSP, the IH and later the engines read and write system memory. }
  ClaimPciDevice(Gpu^.Pci, 'amdgpu');
  PciEnableDevice(Gpu^.Pci, True);
  ChooseBusInterfaceRegisters(Gpu, Registers);
  RemapHostDataPathRegisters(Gpu, Registers);
  EnableDoorbellAperture(Gpu, Registers);
  AmdLogBegin(Gpu);
  DebugWrite('bus mastering on, HDP flush remapped to register offset 0x');
  DebugWriteHex(AmdRegisterHoleOffset, 1);
  DebugWriteLine(', doorbell aperture on');
  AmdLogEnd;
  Result := True;
end;

end.
