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
  The AMD GPU's page table entries (docs/architecture/amd-graphics.md, "Memory: VRAM, the
  GART, GPU addresses"): the GART's one-level table (VMID 0) and the
  programs' four-level tables (48-bit addresses: PDB2, PDB1, PDB0, PTB,
  9 bits each over 4 KiB pages), as GMC 10 (Navi 2x) and GMC 12 (Navi
  4x) lay them out; GMC 11 (Navi 3x) uses GMC 10's layout. The two differ
  in where the memory type, the "PDE is a PTE" bit and the block fragment
  size are. Pure, tested on the host against values worked out from
  Linux's macros.

  Entry formats (Linux's comments in gmc_v10_0.c and gmc_v12_0.c):

    PTE, GMC 10: 58 no-alloc, 56 F, 55 L, 51 T (PRT), 50:48 memory type,
                 47:12 page address, 11:7 fragment, 6 write, 5 read,
                 4 execute, 3 TMZ, 2 snooped, 1 system, 0 valid
    PTE, GMC 12: 63 is-PTE, 58 DCC, 56 PRT, 55:54 memory type, the rest
                 as GMC 10
    PDE, GMC 10: 63:59 block fragment size, 54 P (PDE acting as a PTE),
                 47:6 address, 2 C, 1 system, 0 valid
    PDE, GMC 12: 63 P, 62:58 block fragment size, the rest as GMC 10

  Translated from Linux's drivers/gpu/drm/amd/amdgpu/amdgpu_vm.h (the
  AMDGPU_PTE_* and AMDGPU_PDE_* bits), gmc_v10_0.c, gmc_v11_0.c (whose
  get_vm_pte and get_vm_pde use GMC 10's AMDGPU_PTE_MTYPE_NV10 and
  AMDGPU_PDE_PTE) and gmc_v12_0.c (get_vm_pde, get_vm_pte) and
  amdgpu_vm_pt.c (amdgpu_vm_pte_fragment,
  the level shifts), which carry this notice:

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
unit AmdGpu.PageTables;

{$mode objfpc}

interface

uses
  AmdGpu.ChipFamilies;

const
  AmdGpuPageSize = 4096;
  AmdGpuPageShift = 12;
  { Entries in a page directory or table (9 bits a level). }
  AmdPageTableEntries = 512;
  AmdPageTableLevelBits = 9;

  AmdPteValid: QWord = $0000000000000001;
  AmdPteSystem: QWord = $0000000000000002;
  AmdPteSnooped: QWord = $0000000000000004;
  AmdPteTmz: QWord = $0000000000000008;
  AmdPteExecutable: QWord = $0000000000000010;
  AmdPteReadable: QWord = $0000000000000020;
  AmdPteWriteable: QWord = $0000000000000040;
  AmdPtePrtGmc10: QWord = $0008000000000000;
  AmdPdePteGmc10: QWord = $0040000000000000;
  AmdPteLog: QWord = $0080000000000000;
  AmdPteTranslateFurther: QWord = $0100000000000000;
  AmdPteNoAlloc: QWord = $0400000000000000;
  AmdPtePrtGmc12: QWord = $0100000000000000;
  AmdPteDccGmc12: QWord = $0400000000000000;
  AmdPteIsPteGmc12: QWord = QWord($8000000000000000);
  AmdPdePteGmc12: QWord = QWord($8000000000000000);
  { The page address bits of an entry (47:12) and of a PDE (47:6). }
  AmdPteAddressMask: QWord = $0000FFFFFFFFF000;
  AmdPdeAddressMask: QWord = $0000FFFFFFFFFFC0;

  { Memory types (navi10_enum.h, soc24_enum.h). }
  AmdMemoryTypeNonCoherent = 0;
  AmdMemoryTypeWriteCombined = 1;
  AmdMemoryTypeCacheCoherent = 2;
  AmdMemoryTypeUncached = 3;

type
  TAmdPageTableGeneration = (PageTablesGmc10, PageTablesGmc12);

  { The levels, from the root (amdgpu_vm_level). }
  TAmdPageTableLevel = (PageLevelPdb2, PageLevelPdb1, PageLevelPdb0, PageLevelPtb);

  { What a page is: get_vm_pte's inputs, as booleans. }
  TAmdPageAttributes = record
    System: Boolean;
    Snooped: Boolean;
    Readable: Boolean;
    Writeable: Boolean;
    Executable: Boolean;
    MemoryType: Byte;
    { log2 of the pages the entry's run covers (0: 4 KiB, 9: 2 MiB). }
    Fragment: Byte;
    NoAlloc: Boolean;
    { A partially resident texture's page: not valid, reads give zero. }
    PartiallyResident: Boolean;
  end;

{ The layout of a generation's entries: GMC 10's for Navi 2x and Navi
  3x (GMC 11), GMC 12's for Navi 4x. }
function AmdPageTableGenerationOf(Generation: TAmdGeneration): TAmdPageTableGeneration;

{ The memory type bits of Flags replaced by MemoryType. }
function SetMemoryType(Generation: TAmdPageTableGeneration; Flags: QWord; MemoryType: Byte): QWord;
function GetMemoryType(Generation: TAmdPageTableGeneration; Flags: QWord): Byte;

{ A page table entry for the page at Address (a bus address for system
  pages, a VRAM offset as the MMHUB sees it otherwise). }
function MakePageTableEntry(Generation: TAmdPageTableGeneration; Address: QWord;
  const Attributes: TAmdPageAttributes): QWord;

{ A page directory entry at Level pointing at the table (or, with
  ActsAsPte, the 2 MiB/1 GiB page) at Address. TranslateFurther: the
  hub's "translate further" mode (gmc.translate_further, set when
  the fragment size at PDB0 is used). }
function MakePageDirectoryEntry(Generation: TAmdPageTableGeneration; Level: TAmdPageTableLevel; Address: QWord;
  System, ActsAsPte, TranslateFurther: Boolean): QWord;

{ The index into the table at Level of GPU virtual address Address. }
function PageTableIndex(Address: QWord; Level: TAmdPageTableLevel): LongWord;
{ The bytes one entry at Level covers. }
function PageTableEntrySpan(Level: TAmdPageTableLevel): QWord;

{ amdgpu_vm_pte_fragment: the largest fragment (log2 of pages, at most
  MaximumFragment) that the run of pages [FirstPage, LastPage) can start
  with, aligned to it, and the page where that fragment ends. }
procedure LargestFragment(FirstPage, LastPage: QWord; MaximumFragment: Byte; out Fragment: Byte;
  out FragmentEnd: QWord);

{ The entry the GART gives a system page (VMID 0): valid, readable,
  writeable, executable, system, snooped, uncached (amdgpu_ttm_tt_pte_flags
  with the gart_pte_flags of gmc_v10_0_gart_init and gmc_v12_0_gart_init). }
function MakeGartEntry(Generation: TAmdPageTableGeneration; BusAddress: QWord): QWord;

implementation

uses
  Runtime.Memory;

function AmdPageTableGenerationOf(Generation: TAmdGeneration): TAmdPageTableGeneration;
begin
  if Generation = AmdGenerationNavi4x then
    Result := PageTablesGmc12
  else
    Result := PageTablesGmc10;
end;

function SetMemoryType(Generation: TAmdPageTableGeneration; Flags: QWord; MemoryType: Byte): QWord;
begin
  if Generation = PageTablesGmc10 then
    Result := (Flags and not (QWord(7) shl 48)) or (QWord(MemoryType and 7) shl 48)
  else
    Result := (Flags and not (QWord(3) shl 54)) or (QWord(MemoryType and 3) shl 54);
end;

function GetMemoryType(Generation: TAmdPageTableGeneration; Flags: QWord): Byte;
begin
  if Generation = PageTablesGmc10 then
    Result := (Flags shr 48) and 7
  else
    Result := (Flags shr 54) and 3;
end;

function MakePageTableEntry(Generation: TAmdPageTableGeneration; Address: QWord;
  const Attributes: TAmdPageAttributes): QWord;
begin
  Result := (Address and AmdPteAddressMask) or AmdPteValid;
  if Attributes.System then
    Result := Result or AmdPteSystem;
  if Attributes.Snooped then
    Result := Result or AmdPteSnooped;
  if Attributes.Readable then
    Result := Result or AmdPteReadable;
  if Attributes.Writeable then
    Result := Result or AmdPteWriteable;
  if Attributes.Executable then
    Result := Result or AmdPteExecutable;
  Result := Result or (QWord(Attributes.Fragment and $1F) shl 7);
  Result := SetMemoryType(Generation, Result, Attributes.MemoryType);
  if Attributes.NoAlloc then
    Result := Result or AmdPteNoAlloc;
  if Generation = PageTablesGmc12 then
    Result := Result or AmdPteIsPteGmc12;
  if Attributes.PartiallyResident then
  begin
    if Generation = PageTablesGmc10 then
      Result := Result or AmdPtePrtGmc10 or AmdPteLog
    else
      Result := Result or AmdPtePrtGmc12;
    Result := (Result or AmdPteSnooped or AmdPteSystem) and not AmdPteValid;
  end;
end;

function MakePageDirectoryEntry(Generation: TAmdPageTableGeneration; Level: TAmdPageTableLevel; Address: QWord;
  System, ActsAsPte, TranslateFurther: Boolean): QWord;
var
  PdeAsPteBit: QWord;
begin
  if Generation = PageTablesGmc10 then
    PdeAsPteBit := AmdPdePteGmc10
  else
    PdeAsPteBit := AmdPdePteGmc12;
  Result := (Address and AmdPdeAddressMask) or AmdPteValid;
  if System then
    Result := Result or AmdPteSystem;
  if ActsAsPte then
    Result := Result or PdeAsPteBit;
  if not TranslateFurther then
    Exit;
  if Level = PageLevelPdb1 then
  begin
    { The block fragment size of the tables below: 2 MiB. }
    if not ActsAsPte then
      if Generation = PageTablesGmc10 then
        Result := Result or (QWord(9) shl 59)
      else
        Result := Result or (QWord(9) shl 58);
  end
  else if Level = PageLevelPdb0 then
  begin
    if ActsAsPte then
      Result := Result and not PdeAsPteBit
    else if Generation = PageTablesGmc10 then
      Result := Result or AmdPteTranslateFurther;
  end;
end;

function LevelShift(Level: TAmdPageTableLevel): LongWord;
begin
  Result := AmdGpuPageShift + AmdPageTableLevelBits * (Ord(PageLevelPtb) - Ord(Level));
end;

function PageTableIndex(Address: QWord; Level: TAmdPageTableLevel): LongWord;
begin
  Result := (Address shr LevelShift(Level)) and (AmdPageTableEntries - 1);
end;

function PageTableEntrySpan(Level: TAmdPageTableLevel): QWord;
begin
  Result := QWord(1) shl LevelShift(Level);
end;

{ The index of the lowest set bit (Value not 0). }
function LowestBit(Value: QWord): Byte;
begin
  Result := 0;
  while (Value and 1) = 0 do
  begin
    Value := Value shr 1;
    Inc(Result);
  end;
end;

{ The index of the highest set bit (Value not 0). }
function HighestBit(Value: QWord): Byte;
begin
  Result := 0;
  while Value > 1 do
  begin
    Value := Value shr 1;
    Inc(Result);
  end;
end;

procedure LargestFragment(FirstPage, LastPage: QWord; MaximumFragment: Byte; out Fragment: Byte;
  out FragmentEnd: QWord);
var
  ByAlignment: Byte;
  BySize: Byte;
begin
  if LastPage <= FirstPage then
  begin
    Fragment := 0;
    FragmentEnd := LastPage;
    Exit;
  end;
  if FirstPage = 0 then
    ByAlignment := 63
  else
    ByAlignment := LowestBit(FirstPage);
  BySize := HighestBit(LastPage - FirstPage);
  Fragment := ByAlignment;
  if BySize < Fragment then
    Fragment := BySize;
  if Fragment >= MaximumFragment then
  begin
    Fragment := MaximumFragment;
    FragmentEnd := LastPage and not ((QWord(1) shl Fragment) - 1);
  end
  else
    FragmentEnd := FirstPage + (QWord(1) shl Fragment);
end;

function MakeGartEntry(Generation: TAmdPageTableGeneration; BusAddress: QWord): QWord;
var
  Attributes: TAmdPageAttributes;
begin
  ZeroMemory(@Attributes, SizeOf(Attributes));
  Attributes.System := True;
  Attributes.Snooped := True;
  Attributes.Readable := True;
  Attributes.Writeable := True;
  Attributes.Executable := True;
  Attributes.MemoryType := AmdMemoryTypeUncached;
  { GMC 12's entries carry the is-PTE bit, the GART's too. }
  Result := MakePageTableEntry(Generation, BusAddress, Attributes);
end;

end.
