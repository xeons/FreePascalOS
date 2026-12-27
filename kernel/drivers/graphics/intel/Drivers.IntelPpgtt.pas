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

  The structure follows Linux's drivers/gpu/drm/i915/gt/gen8_ppgtt.c (four
  levels, scratch tables at every level, gen8_ppgtt_insert, gen8_ppgtt_clear):

  Copyright 2020 Intel Corporation

  Permission is hereby granted, free of charge, to any person obtaining a
  copy of this software and associated documentation files (the "Software"),
  to deal in the Software without restriction, including without limitation
  the rights to use, copy, modify, merge, publish, distribute, sublicense,
  and/or sell copies of the Software, and to permit persons to whom the
  Software is furnished to do so, subject to the following conditions:

  The above copyright notice and this permission notice (including the next
  paragraph) shall be included in all copies or substantial portions of the
  Software.

  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL
  THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
  FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS
  IN THE SOFTWARE.
}

{
  A per-process GPU address space (docs/architecture/intel-graphics.md, "PPGTT"): 48 bits in
  four levels of 512 entries (PML4, page directory pointers, page
  directories, page tables), each table one page of ordinary memory the
  GPU reads through the LLC. What nothing maps points at scratch tables
  and, at the bottom, a zeroed scratch page shared by every address
  space, so a stray access reads zeros instead of faulting. Tables are
  made as mappings need them and freed with the address space. Every
  table write is written back from the CPU caches (Linux clflushes after
  each, gen8_ppgtt.c and intel_gtt.c): a GT without an LLC (Gen9 LP)
  does not snoop its page walks. Mapping and unmapping take the address
  space's mutex (passive level).
}
unit Drivers.IntelPpgtt;

{$mode objfpc}

interface

uses
  Kernel.Mutex,
  Memory.Layout,
  Drivers.IntelCacheRules;

type
  PIntelPpgtt = ^TIntelPpgtt;
  TIntelPpgtt = record
    Pml4: TPhysicalAddress;
    { Before Gen12 a PAT index is the cache level (gen8_pte_encode);
      from Gen12 its bits go into the entry (gen12_pte_encode). }
    Platform: TIntelCachePlatform;
    Lock: TMutex;
    References: Int64;
    TablePages: QWord;
  end;

{ The scratch page and tables (once, for every address space); False if
  memory is short. ReadOnly (vm->has_read_only, every graphics version
  but 11 and 12) maps the scratch page read-only, so a stray GPU write
  cannot leave data in the page every address space shares. }
function InitializePpgttScratch(ReadOnly: Boolean): Boolean;
{ A new address space with one reference for Platform's entries; nil if
  memory is short. }
function CreatePpgtt(const Platform: TIntelCachePlatform): PIntelPpgtt;
procedure ReferencePpgtt(Ppgtt: PIntelPpgtt);
procedure DereferencePpgtt(Ppgtt: PIntelPpgtt);
{ Maps PageCount pages (physical addresses) at GPU address Address (page
  aligned, below 2^48) with PAT index Pat (i915_gem_get_pat_index's);
  False if a table could not be made (what was mapped stays). }
function MapPpgttPages(Ppgtt: PIntelPpgtt; Address: QWord; Pages: PPhysicalAddress; PageCount: QWord;
  Pat: LongWord; ReadOnly: Boolean): Boolean;
{ Points PageCount pages at Address back at the scratch page. }
procedure UnmapPpgttPages(Ppgtt: PIntelPpgtt; Address: QWord; PageCount: QWord);
{ The physical page mapped at Address, 0 if none (tests and dumps). }
function LookupPpgttPage(Ppgtt: PIntelPpgtt; Address: QWord): TPhysicalAddress;

implementation

uses
  Runtime.Atomic,
  Memory.PhysicalPages,
  Memory.KernelHeap,
  Drivers.IntelGttEntries,
  Drivers.IntelCacheFlush;

const
  Levels = 4;
  AddressLimit = QWord(1) shl 48;

var
  { Scratch[0] the page; Scratch[N] a table of level N - 1 whose entries
    all point at Scratch[N - 1]. }
  Scratch: array[0..Levels - 1] of TPhysicalAddress;
  { gen8_init_scratch's pte_flags (PTE_READ_ONLY when has_read_only). }
  ScratchReadOnly: Boolean;

function ScratchPageEntry: QWord;
begin
  Result := EncodePpgttEntryWithBits(Scratch[0], PpatUncached, ScratchReadOnly);
end;

function TableOf(Physical: TPhysicalAddress): PQWord;
begin
  Result := PQWord(PhysicalToVirtual(Physical));
end;

procedure FillTable(Table: PQWord; Entry: QWord);
var
  Index: LongInt;
begin
  for Index := 0 to GttEntriesPerTable - 1 do
    Table[Index] := Entry;
end;

{ A new table of Level (0: page table) full of scratch entries. }
function NewTable(Level: LongInt): TPhysicalAddress;
begin
  Result := AllocateZeroedPhysicalPage(PageUsageGeneral);
  if Result = 0 then
    Exit;
  { gen8_init_scratch: the scratch page and tables uncached (the same
    bits before and from Gen12). }
  if Level = 0 then
    FillTable(TableOf(Result), ScratchPageEntry)
  else
    FillTable(TableOf(Result), EncodeUncachedDirectoryEntry(Scratch[Level]));
  FlushCacheRange(TableOf(Result), GttPageSize);
end;

{ Entries First to Last (inclusive) of a table written back. }
procedure FlushEntries(Table: TPhysicalAddress; First, Last: LongWord);
begin
  if (Table <> 0) and (Last >= First) then
    FlushCacheRange(@TableOf(Table)[First], QWord(Last - First + 1) * SizeOf(QWord));
end;

function InitializePpgttScratch(ReadOnly: Boolean): Boolean;
var
  Level: LongInt;
begin
  Result := Scratch[Levels - 1] <> 0;
  if Result then
    Exit;
  ScratchReadOnly := ReadOnly;
  if Scratch[0] = 0 then
    Scratch[0] := AllocateZeroedPhysicalPage(PageUsageGeneral);
  if Scratch[0] = 0 then
    Exit;
  FlushCacheRange(TableOf(Scratch[0]), GttPageSize);
  for Level := 1 to Levels - 1 do
  begin
    if Scratch[Level] = 0 then
      Scratch[Level] := NewTable(Level - 1);
    if Scratch[Level] = 0 then
      Exit;
  end;
  Result := True;
end;

function CreatePpgtt(const Platform: TIntelCachePlatform): PIntelPpgtt;
begin
  Result := nil;
  if not InitializePpgttScratch(IntelPpgttHasReadOnly(Platform)) then
    Exit;
  Result := AllocateZeroedKernelMemory(SizeOf(TIntelPpgtt));
  if Result = nil then
    Exit;
  Result^.Pml4 := NewTable(Levels - 1);
  if Result^.Pml4 = 0 then
  begin
    FreeKernelMemory(Result);
    Exit(nil);
  end;
  Result^.Platform := Platform;
  InitializeMutex(Result^.Lock);
  Result^.References := 1;
  Result^.TablePages := 1;
end;

procedure ReferencePpgtt(Ppgtt: PIntelPpgtt);
begin
  AtomicIncrement(Ppgtt^.References);
end;

{ Frees a table of Level and the tables below it (not the scratch ones,
  nor the mapped pages, which belong to buffers). }
procedure FreeTable(Physical: TPhysicalAddress; Level: LongInt);
var
  Table: PQWord;
  Index: LongInt;
  Child: TPhysicalAddress;
begin
  if Level > 0 then
  begin
    Table := TableOf(Physical);
    for Index := 0 to GttEntriesPerTable - 1 do
    begin
      Child := GgttEntryAddress(Table[Index]);
      if Child <> Scratch[Level] then
        FreeTable(Child, Level - 1);
    end;
  end;
  FreePhysicalPage(Physical);
end;

procedure DereferencePpgtt(Ppgtt: PIntelPpgtt);
begin
  if (Ppgtt = nil) or (AtomicDecrement(Ppgtt^.References) <> 0) then
    Exit;
  FreeTable(Ppgtt^.Pml4, Levels - 1);
  FreeKernelMemory(Ppgtt);
end;

{ The page table holding Address's entry, made on the way if Create;
  0 if there is none (or no memory). Lock held. }
function PageTableOf(Ppgtt: PIntelPpgtt; Address: QWord; Create: Boolean): TPhysicalAddress;
var
  Level: LongInt;
  Table: TPhysicalAddress;
  Entries: PQWord;
  Index: LongWord;
  Child: TPhysicalAddress;
begin
  Table := Ppgtt^.Pml4;
  for Level := Levels - 1 downto 1 do
  begin
    Entries := TableOf(Table);
    Index := PpgttTableIndex(Address, Level);
    Child := GgttEntryAddress(Entries[Index]);
    if Child = Scratch[Level] then
    begin
      if not Create then
        Exit(0);
      Child := NewTable(Level - 1);
      if Child = 0 then
        Exit(0);
      Inc(Ppgtt^.TablePages);
      Entries[Index] := EncodePageDirectoryEntry(Child);
      FlushCacheRange(@Entries[Index], SizeOf(QWord));
    end;
    Table := Child;
  end;
  Result := Table;
end;

function MapPpgttPages(Ppgtt: PIntelPpgtt; Address: QWord; Pages: PPhysicalAddress; PageCount: QWord;
  Pat: LongWord; ReadOnly: Boolean): Boolean;
var
  Done: QWord;
  Table: TPhysicalAddress;
  Current: QWord;
  First: LongWord;
  Index: LongWord;
  CacheBits: QWord;
begin
  Result := (Address and (GttPageSize - 1)) = 0;
  if not Result or (Address + PageCount * GttPageSize > AddressLimit) then
    Exit(False);
  CacheBits := IntelPpgttCacheBits(Ppgtt^.Platform, Pat);
  AcquireMutex(Ppgtt^.Lock);
  Done := 0;
  Table := 0;
  First := 0;
  Index := 0;
  while Done < PageCount do
  begin
    Current := Address + Done * GttPageSize;
    if (Table = 0) or (PpgttTableIndex(Current, 0) = 0) then
    begin
      if Table <> 0 then
        FlushEntries(Table, First, Index);
      Table := PageTableOf(Ppgtt, Current, True);
      First := PpgttTableIndex(Current, 0);
    end;
    if Table = 0 then
    begin
      Result := False;
      Break;
    end;
    Index := PpgttTableIndex(Current, 0);
    TableOf(Table)[Index] := EncodePpgttEntryWithBits(Pages[Done], CacheBits, ReadOnly);
    Inc(Done);
  end;
  if Table <> 0 then
    FlushEntries(Table, First, Index);
  ReleaseMutex(Ppgtt^.Lock);
end;

procedure UnmapPpgttPages(Ppgtt: PIntelPpgtt; Address: QWord; PageCount: QWord);
var
  Done: QWord;
  Table: TPhysicalAddress;
  Current: QWord;
  Index: LongWord;
begin
  AcquireMutex(Ppgtt^.Lock);
  Done := 0;
  Table := 0;
  while Done < PageCount do
  begin
    Current := Address + Done * GttPageSize;
    if (Table = 0) or (PpgttTableIndex(Current, 0) = 0) then
      Table := PageTableOf(Ppgtt, Current, False);
    if Table <> 0 then
    begin
      Index := PpgttTableIndex(Current, 0);
      TableOf(Table)[Index] := ScratchPageEntry;
      FlushEntries(Table, Index, Index);
    end;
    Inc(Done);
  end;
  ReleaseMutex(Ppgtt^.Lock);
end;

function LookupPpgttPage(Ppgtt: PIntelPpgtt; Address: QWord): TPhysicalAddress;
var
  Table: TPhysicalAddress;
begin
  AcquireMutex(Ppgtt^.Lock);
  Table := PageTableOf(Ppgtt, Address, False);
  Result := 0;
  if Table <> 0 then
    Result := GgttEntryAddress(TableOf(Table)[PpgttTableIndex(Address, 0)]);
  if Result = Scratch[0] then
    Result := 0;
  ReleaseMutex(Ppgtt^.Lock);
end;

end.
