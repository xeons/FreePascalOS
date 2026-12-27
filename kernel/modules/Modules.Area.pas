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
  The module area (docs/architecture/module-loader.md, "The module
  area"): the gigabyte above the kernel image's two, as Linux's
  MODULES_VADDR on x86-64 (arch/x86/include/asm/pgtable_64_types.h:
  after the kernel image, below the fixed maps), so that every module is
  within 2 GiB of the kernel and of every other module and the 32-bit
  PC-relative calls and addresses Free Pascal emits for -mcmodel=kernel
  code reach (on arm64 within the 4 GiB of ADRP, its far calls through
  veneers).

    FFFF_FFFF_8000_0000 .. FFFF_FFFF_BFFF_FFFF   the kernel image
    FFFF_FFFF_C000_0000 .. FFFF_FFFF_FEFF_FFFF   modules
    (the last 16 MiB left alone)

  A module's block is allocated whole and mapped read-write, not
  executable, while the loader copies and relocates it; then each
  region gets its own permissions, as Linux's module_enable_rodata_ro,
  module_enable_text_rox and module_enable_nx (kernel/module/strict_rwx.c):
  code read and execute, read-only data (with the relocated .fpos.init
  and arm64's address table) read only, data read-write. No page of
  the area is ever writable and executable.

  A small list of free ranges, taken next fit (a freed copy's addresses
  wait until the area wraps around before another copy gets them); the
  loader's mutex is held around every call.
}
unit Modules.Area;

{$mode objfpc}

interface

const
  ModuleAreaBase = QWord($FFFFFFFFC0000000);
  ModuleAreaEnd = QWord($FFFFFFFFFF000000);

type
  TModuleProtection = (ModuleProtectionCode, ModuleProtectionReadOnly, ModuleProtectionData);

procedure InitializeModuleArea;
{ A block of PageCount zeroed pages, mapped read-write and not
  executable, an unmapped guard page after it; 0 if the area or memory
  is used up. }
function AllocateModuleBlock(PageCount: QWord): QWord;
{ Gives PageCount pages from Address the permissions of Protection. }
function ProtectModulePages(Address, PageCount: QWord; Protection: TModuleProtection): Boolean;
{ Unmaps a block, frees its pages and gives its addresses back. }
procedure FreeModuleBlock(Address, PageCount: QWord);
{ True if Address is inside a block of the area. }
function AddressIsInModuleArea(Address: QWord): Boolean;
function ModuleAreaPagesInUse: QWord;
{ Where the area's table of free ranges is: it names addresses of the
  area (the start of a free range may be the end of a copy's block, or
  a stale entry past the count the base of a live one), never routines,
  so the reference scan skips it (Modules.References). }
procedure ModuleAreaTableBounds(out First, Limit: QWord);

implementation

uses
  Memory.Layout,
  Memory.PhysicalPages,
  Memory.PageMapping,
  Memory.Arch.PageTables;

const
  MaximumFreeRanges = 64;

type
  TFreeRange = record
    Start: QWord;
    PageCount: QWord;
  end;

var
  FreeRanges: array[0..MaximumFreeRanges - 1] of TFreeRange;
  FreeRangeCount: LongInt;
  PagesInUse: QWord;
  { Where the next block is looked for first (TakeRange). }
  NextFit: QWord;

procedure InitializeModuleArea;
begin
  FreeRanges[0].Start := ModuleAreaBase;
  FreeRanges[0].PageCount := (ModuleAreaEnd - ModuleAreaBase) div PageSize;
  FreeRangeCount := 1;
  PagesInUse := 0;
  NextFit := ModuleAreaBase;
end;

{ Takes PageCount pages from the free range at Index, starting at From
  (inside it); the pages before From stay free as a range of their own
  (False, nothing taken, if the table has no room for it). }
function TakeFromRange(Index: LongInt; From, PageCount: QWord): Boolean;
var
  Inner: LongInt;
  Before: QWord;
begin
  Result := False;
  Before := (From - FreeRanges[Index].Start) div PageSize;
  if Before > 0 then
  begin
    if FreeRangeCount >= MaximumFreeRanges then
      Exit;
    for Inner := FreeRangeCount downto Index + 1 do
      FreeRanges[Inner] := FreeRanges[Inner - 1];
    Inc(FreeRangeCount);
    FreeRanges[Index].PageCount := Before;
    Inc(Index);
    FreeRanges[Index].Start := From;
    FreeRanges[Index].PageCount := FreeRanges[Index].PageCount - Before;
  end;
  FreeRanges[Index].Start := FreeRanges[Index].Start + PageCount * PageSize;
  FreeRanges[Index].PageCount := FreeRanges[Index].PageCount - PageCount;
  if FreeRanges[Index].PageCount = 0 then
  begin
    for Inner := Index to FreeRangeCount - 2 do
      FreeRanges[Inner] := FreeRanges[Inner + 1];
    Dec(FreeRangeCount);
    FreeRanges[FreeRangeCount].Start := 0;
    FreeRanges[FreeRangeCount].PageCount := 0;
  end;
  Result := True;
end;

{ Next fit: from where the last block ended, then (the area used up to
  its end) from its start again. A freed copy's addresses are so not
  used again until the area wraps around: a stale value of a freed copy
  (a return address into its code, left in memory the heap gives out
  again without clearing it) could otherwise fall into a later copy's
  data and keep that copy at its unload (recovery-pks-qemu-test: a
  return address after HandleNvmeInterrupt's QueueDeferredCall in the
  boot set's nvme kept a later nvme copy placed over it). }
function TakeRange(PageCount: QWord): QWord;
var
  Pass: LongInt;
  Index: LongInt;
  From: QWord;
  RangeEnd: QWord;
begin
  Result := 0;
  for Pass := 0 to 1 do
  begin
    for Index := 0 to FreeRangeCount - 1 do
    begin
      RangeEnd := FreeRanges[Index].Start + FreeRanges[Index].PageCount * PageSize;
      From := FreeRanges[Index].Start;
      if (Pass = 0) and (From < NextFit) then
        From := NextFit;
      if (From >= RangeEnd) or ((RangeEnd - From) div PageSize < PageCount) then
        Continue;
      if not TakeFromRange(Index, From, PageCount) then
        Continue;
      Result := From;
      NextFit := From + PageCount * PageSize;
      Exit;
    end;
  end;
end;

{ Gives a range back, joined with its neighbours; a range that cannot
  be kept (the list full) is lost to the area, not to memory. }
procedure GiveRange(Start, PageCount: QWord);
var
  Index: LongInt;
  Inner: LongInt;
  Place: LongInt;
begin
  Place := FreeRangeCount;
  for Index := 0 to FreeRangeCount - 1 do
    if FreeRanges[Index].Start > Start then
    begin
      Place := Index;
      Break;
    end;
  if (Place > 0) and (FreeRanges[Place - 1].Start + FreeRanges[Place - 1].PageCount * PageSize = Start) then
  begin
    FreeRanges[Place - 1].PageCount := FreeRanges[Place - 1].PageCount + PageCount;
    if (Place < FreeRangeCount) and
       (FreeRanges[Place - 1].Start + FreeRanges[Place - 1].PageCount * PageSize = FreeRanges[Place].Start) then
    begin
      FreeRanges[Place - 1].PageCount := FreeRanges[Place - 1].PageCount + FreeRanges[Place].PageCount;
      for Inner := Place to FreeRangeCount - 2 do
        FreeRanges[Inner] := FreeRanges[Inner + 1];
      Dec(FreeRangeCount);
      FreeRanges[FreeRangeCount].Start := 0;
      FreeRanges[FreeRangeCount].PageCount := 0;
    end;
    Exit;
  end;
  if (Place < FreeRangeCount) and (Start + PageCount * PageSize = FreeRanges[Place].Start) then
  begin
    FreeRanges[Place].Start := Start;
    FreeRanges[Place].PageCount := FreeRanges[Place].PageCount + PageCount;
    Exit;
  end;
  if FreeRangeCount >= MaximumFreeRanges then
    Exit;
  for Inner := FreeRangeCount downto Place + 1 do
    FreeRanges[Inner] := FreeRanges[Inner - 1];
  FreeRanges[Place].Start := Start;
  FreeRanges[Place].PageCount := PageCount;
  Inc(FreeRangeCount);
end;

function AllocateModuleBlock(PageCount: QWord): QWord;
begin
  Result := 0;
  if PageCount = 0 then
    Exit;
  { An unmapped guard page after every block: a module's stray write
    past its data faults instead of reaching the next module
    (driver-framework-recovery.md, "Separated allocations"). }
  Result := TakeRange(PageCount + 1);
  if Result = 0 then
    Exit;
  { The kernel's general pages: those of the kernel image are never freed,
    a refused or (later) unloaded module's are. }
  if not MapNewPages(Result, PageCount, PageUsageGeneral, MappingWritable) then
  begin
    GiveRange(Result, PageCount + 1);
    Exit(0);
  end;
  PagesInUse := PagesInUse + PageCount;
end;

function ProtectModulePages(Address, PageCount: QWord; Protection: TModuleProtection): Boolean;
var
  Done: QWord;
  RunLength: LongWord;
  RunIndex: LongInt;
  Pages: TPhysicalPageRun;
  Attributes: LongWord;
begin
  Result := True;
  case Protection of
    ModuleProtectionCode: Attributes := MappingExecutable;
    ModuleProtectionReadOnly: Attributes := 0;
  else
    Attributes := MappingWritable;
  end;
  if Protection = ModuleProtectionData then
    Exit;
  Done := 0;
  while Done < PageCount do
  begin
    RunLength := MaximumPagesPerRun;
    if PageCount - Done < RunLength then
      RunLength := LongWord(PageCount - Done);
    UnmapKernelPageRun(Address + Done * PageSize, RunLength, Pages);
    for RunIndex := 0 to LongInt(RunLength) - 1 do
      if (Pages[RunIndex] = 0) or
         not MapKernelPage(Address + (Done + QWord(RunIndex)) * PageSize, Pages[RunIndex], Attributes) then
        Result := False;
    Done := Done + RunLength;
  end;
end;

procedure FreeModuleBlock(Address, PageCount: QWord);
begin
  if (Address = 0) or (PageCount = 0) then
    Exit;
  UnmapAndFreePages(Address, PageCount);
  GiveRange(Address, PageCount + 1);
  PagesInUse := PagesInUse - PageCount;
end;

function AddressIsInModuleArea(Address: QWord): Boolean;
begin
  Result := (Address >= ModuleAreaBase) and (Address < ModuleAreaEnd);
end;

function ModuleAreaPagesInUse: QWord;
begin
  Result := PagesInUse;
end;

procedure ModuleAreaTableBounds(out First, Limit: QWord);
begin
  First := QWord(@FreeRanges[0]);
  Limit := First + SizeOf(FreeRanges);
end;

end.
