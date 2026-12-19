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
  The AMD GPU families the driver has routines for (docs/architecture/amd-graphics.md,
  "The AMD driver"): Navi 2x (RDNA2: GC 10.3), Navi 3x (RDNA3: GC 11.0.0,
  11.0.2, 11.0.3), Navi 4x (RDNA4: GC 12.0) and RDNA3's integrated GPUs
  (Phoenix: GC 11.0.1, Phoenix 2 and Hawk Point: GC 11.0.4), which share
  GC 11 but not the discrete chips' memory (a carve-out of system
  memory), PSP (the processor's own security processor) or display (DCN
  3.1.4): for them the driver has the display only. The PCI device id
  says which family a GPU may be, before anything is read from it; the
  GC version IP discovery gives decides. Pure, for the host tests.

  The ranges of device ids are those of Linux's
  drivers/gpu/drm/amd/amdgpu/amdgpu_drv.c for Navi 2x; Navi 3x and 4x
  chips Linux takes by class and IP discovery, and these are the ranges
  AMD gave them (Navi 31 7440-745F, Navi 32 7460-747F, Navi 33 7480-749F;
  Navi 44 and 48 7550-75BF; Phoenix 15BF, Phoenix 2 15C8, Hawk Point
  1900 and 1901, as Linux's pci.ids name them). The choice by GC version follows
  amdgpu_discovery_set_ip_blocks (amdgpu_discovery.c), which carries this
  notice:

  Copyright 2018 Advanced Micro Devices, Inc.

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
unit AmdGpu.ChipFamilies;

{$mode objfpc}

interface

const
  AmdVendorId = $1002;

type
  { The generations the driver has routines for. }
  TAmdGeneration = (AmdGenerationUnknown, AmdGenerationNavi2x, AmdGenerationNavi3x, AmdGenerationNavi4x,
    AmdGenerationRdna3Apu);

{ The family PCI device id DeviceId belongs to (AmdGenerationUnknown for
  every other AMD device: older chips, other integrated GPUs, compute
  cards). }
function AmdGenerationOfDeviceId(DeviceId: Word): TAmdGeneration;

{ The routines' generation from the GC version (as AmdIpVersionOf gives
  it; the variant and sub-revision are ignored). }
function AmdGenerationOfGc(GcVersion: LongWord): TAmdGeneration;

{ GC 11.0.1 or 11.0.4: an RDNA3 integrated GPU (Phoenix), whose display
  only the driver drives. }
function AmdIsRdna3Apu(GcVersion: LongWord): Boolean;

{ "Navi 33" for the GC versions the driver was written for and their
  siblings, nil for others. }
function AmdChipName(GcVersion: LongWord): PChar;

{ Whether GcVersion is one of the chips the routines were checked
  against (GC 10.3.2, 11.0.0, 11.0.1, 11.0.2, 11.0.3, 12.0.1); others of
  a known generation are siblings. }

{ Whether the generation is an integrated GPU: its memory is the
  system's, its PSP the processor's, and only its display is driven. }
function AmdGenerationIsIntegrated(Generation: TAmdGeneration): Boolean;
function AmdIsChipWrittenFor(GcVersion: LongWord): Boolean;

function AmdGenerationName(Generation: TAmdGeneration): PChar;

implementation

uses
  AmdGpu.Discovery;

function AmdGenerationOfDeviceId(DeviceId: Word): TAmdGeneration;
begin
  case DeviceId of
    $73A0..$743F: Result := AmdGenerationNavi2x;
    $7440..$749F: Result := AmdGenerationNavi3x;
    $7550..$75BF: Result := AmdGenerationNavi4x;
    $15BF, $15C8, $1900, $1901: Result := AmdGenerationRdna3Apu;
  else
    Result := AmdGenerationUnknown;
  end;
end;

function AmdGenerationOfGc(GcVersion: LongWord): TAmdGeneration;
var
  Gc: LongWord;
begin
  Gc := AmdIpVersionBase(GcVersion);
  if (AmdIpMajor(Gc) = 10) and (AmdIpMinor(Gc) = 3) then
    Result := AmdGenerationNavi2x
  else if (Gc = AmdIpVersion(11, 0, 0)) or (Gc = AmdIpVersion(11, 0, 2)) or (Gc = AmdIpVersion(11, 0, 3)) then
    Result := AmdGenerationNavi3x
  else if (AmdIpMajor(Gc) = 12) and (AmdIpMinor(Gc) = 0) then
    Result := AmdGenerationNavi4x
  else if AmdIsRdna3Apu(Gc) then
    Result := AmdGenerationRdna3Apu
  else
    Result := AmdGenerationUnknown;
end;

function AmdIsRdna3Apu(GcVersion: LongWord): Boolean;
var
  Gc: LongWord;
begin
  Gc := AmdIpVersionBase(GcVersion);
  Result := (Gc = AmdIpVersion(11, 0, 1)) or (Gc = AmdIpVersion(11, 0, 4));
end;

function AmdChipName(GcVersion: LongWord): PChar;
var
  Gc: LongWord;
begin
  Gc := AmdIpVersionBase(GcVersion);
  if Gc = AmdIpVersion(10, 3, 0) then
    Result := 'Navi 21'
  else if Gc = AmdIpVersion(10, 3, 2) then
    Result := 'Navi 22'
  else if Gc = AmdIpVersion(10, 3, 4) then
    Result := 'Navi 23'
  else if Gc = AmdIpVersion(10, 3, 5) then
    Result := 'Navi 24'
  else if Gc = AmdIpVersion(11, 0, 0) then
    Result := 'Navi 31'
  else if Gc = AmdIpVersion(11, 0, 3) then
    Result := 'Navi 32'
  else if Gc = AmdIpVersion(11, 0, 2) then
    Result := 'Navi 33'
  else if Gc = AmdIpVersion(11, 0, 1) then
    Result := 'Phoenix'
  else if Gc = AmdIpVersion(11, 0, 4) then
    Result := 'Phoenix 2'
  else if Gc = AmdIpVersion(12, 0, 0) then
    Result := 'Navi 44'
  else if Gc = AmdIpVersion(12, 0, 1) then
    Result := 'Navi 48'
  else
    Result := nil;
end;

function AmdIsChipWrittenFor(GcVersion: LongWord): Boolean;
var
  Gc: LongWord;
begin
  Gc := AmdIpVersionBase(GcVersion);
  Result := (Gc = AmdIpVersion(10, 3, 2)) or (AmdGenerationOfGc(Gc) = AmdGenerationNavi3x) or
    (Gc = AmdIpVersion(11, 0, 1)) or (Gc = AmdIpVersion(12, 0, 1));
end;

function AmdGenerationIsIntegrated(Generation: TAmdGeneration): Boolean;
begin
  Result := Generation = AmdGenerationRdna3Apu;
end;

function AmdGenerationName(Generation: TAmdGeneration): PChar;
begin
  case Generation of
    AmdGenerationNavi2x: Result := 'Navi 2x (RDNA2)';
    AmdGenerationNavi3x: Result := 'Navi 3x (RDNA3)';
    AmdGenerationNavi4x: Result := 'Navi 4x (RDNA4)';
    AmdGenerationRdna3Apu: Result := 'RDNA3 integrated (Phoenix)';
  else
    Result := 'unknown';
  end;
end;

end.
