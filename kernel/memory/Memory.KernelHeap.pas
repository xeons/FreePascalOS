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
  General purpose kernel memory allocator.

  Small requests are served from size classes (32 bytes up to 2 KiB).
  Each class carves whole physical pages into equal blocks and keeps the
  free blocks on a list. These pages are used through the physical memory
  window, so small allocations never touch the page tables.

  Larger requests get their own run of pages in the kernel dynamic region,
  mapped page by page, so they do not need physically contiguous memory.

  Every block starts with a 16-byte header recording how it was allocated,
  which lets FreeKernelMemory work with nothing but the pointer and catch
  double frees and stray pointers.

  Modules get their own (docs/architecture/driver-framework-recovery.md,
  "Separated allocations"; Linux's per-user kmem_cache and
  CONFIG_RANDOM_KMALLOC_CACHES, whose kmalloc picks a copy of the
  caches by the caller's address): an allocation whose caller is a
  module's code is served by that module's arena, size classes of its
  own carved from slabs of SlabPages pages in its own window of the
  dynamic region, each slab followed by an unmapped guard page; its
  large blocks have a guard page before and after. A module's stray
  write past a block reaches its own blocks or faults, never the
  kernel's or another module's. The kernel's own allocations (and a
  module's made through a kernel routine) stay in the kernel's size
  classes.

  With the kernel option "heapchecks" (Memory.HeapChecks) blocks are
  filled when they are allocated and when they are freed, small blocks
  carry a guard after the requested bytes, and freed small blocks wait
  in a quarantine before they are reused (Memory.KernelHeapChecks). A
  large block's pages are unmapped when it is freed, so a stale pointer
  faults; with the quarantine its address range waits too, so that
  nothing is mapped there again soon.

  The allocator may be called at or below DispatchLevel. When memory
  runs out, an allocation that may wait (at passive level, interrupts
  on) asks the reclaimer (Memory.Pressure sets it: the caches shrink)
  and tries once more; otherwise, and if that fails too, it returns nil
  and the caller copes.
}
unit Memory.KernelHeap;

{$mode objfpc}
{$pointermath on}

interface

procedure InitializeKernelHeap;

{ Returns 16-byte aligned memory, or nil if memory ran out. }
function AllocateKernelMemory(ByteCount: QWord): Pointer;
function AllocateZeroedKernelMemory(ByteCount: QWord): Pointer;
procedure FreeKernelMemory(Block: Pointer);

{ Checks and releases every block and address range waiting in the heap
  check quarantine, so that a measurement sees nothing held back. }
procedure FlushKernelHeapQuarantine;

procedure WriteKernelHeapSummary;

{ The pages the heap holds: its size classes' and its large
  allocations'. }
function KernelHeapPagesOwned: QWord;

type
  { Frees memory for an allocation of PageCount pages that failed;
    returns False where it cannot (wrong level, nothing to free). }
  TKernelHeapReclaimer = function(PageCount: QWord): Boolean;

procedure SetKernelHeapReclaimer(Reclaimer: TKernelHeapReclaimer);

type
  { Fault injection's alloc-fail= (Io.FaultInjection): True if this
    allocation for Owner (never the kernel's) fails. Lock free, any
    level the heap is called at. }
  TKernelHeapInjection = function(Owner: LongWord): Boolean;

procedure SetKernelHeapInjection(Injection: TKernelHeapInjection);

const
  { Arena 0 is the kernel's; 1 .. KernelHeapArenaLimit modules'. }
  KernelHeapArenaLimit = 128;

type
  { The arena of an allocation made from code at Caller (a return
    address): 0 for the kernel's, 1 .. KernelHeapArenaLimit for a
    module's. Lock free, any level the heap is called at. }
  TKernelHeapArenaQuery = function(Caller: QWord): LongInt;

{ Turns the modules' arenas on (the module loader, before the first
  module): their windows reserved. False if the address space is not
  there. Passive level. }
function SetKernelHeapArenas(Query: TKernelHeapArenaQuery): Boolean;
{ The arena Block (from AllocateKernelMemory) came from; -1 if none. }
function KernelHeapArenaOf(Block: Pointer): LongInt;
{ What a module's arena holds: blocks in use and pages (its slabs'). }
procedure KernelHeapArenaUse(Arena: LongInt; out Blocks, Pages: QWord);
{ The address range of Arena's window (its slabs; its large blocks are
  elsewhere in the dynamic region, KernelHeapArenaLargeBlock lists them);
  False when arenas are off or Arena is not one. }
function KernelHeapArenaWindow(Arena: LongInt; out First, Limit: QWord): Boolean;
{ The part of Arena's window its slabs use now (from its start to the
  next slab's place): what a pointer into its heap can point at (the
  reference scan at unload, Modules.References). }
function KernelHeapArenaSlabRange(Arena: LongInt; out First, Limit: QWord): Boolean;
{ Arena's Index'th large block (its data and the bytes its pages hold;
  Data nil for an entry no longer used), False past the last. The heap lock is not held: the caller knows the
  arena's module cannot free it meanwhile (it is being unloaded). }
function KernelHeapArenaLargeBlock(Arena: LongInt; Index: LongInt; out Data: Pointer; out Bytes: QWord): Boolean;

type
  { The module unloader's (Modules.Unload): what an arena held when it was
    given back. }
  TKernelHeapArenaRelease = record
    { Blocks still allocated, and their bytes (large blocks: their pages). }
    Blocks: QWord;
    Bytes: QWord;
    { Of them, those a device node owned (the ledger reclaims these at the
      node's removal, so they are the module's own leaks) rather than the
      kernel (the module's own globals, never freed by a module without
      an exit routine). }
    NodeBlocks: QWord;
    { The pages unmapped and freed (slabs and large blocks with their
      guard pages' address ranges). }
    Pages: QWord;
    { Large blocks the arena could not list (more than it keeps track
      of): left allocated, never freed. }
    Untracked: QWord;
  end;

{ Gives a module's arena back whole: every slab unmapped and its pages
  freed, every large block it lists freed, its window ready for the next
  module of that slot. Only once nothing can use its blocks any more
  (the module is unloaded and no reference into the arena is left:
  Modules.References). Passive level. }
procedure ReleaseKernelHeapArena(Arena: LongInt; out Release: TKernelHeapArenaRelease);

type
  { A block in use (Data, its Bytes), in Arena (0: the kernel's), owned by
    Owner (0 for a large block of the kernel's, whose header is not read). }
  TKernelHeapBlockVisitor = procedure(Data: PByte; Bytes: QWord; Arena: LongInt; Context: Pointer);

{ Every block in use in every arena but SkipArena (-1: none skipped): the
  kernel's small blocks and large blocks' pages through the physical
  memory window, the modules' slabs and listed large blocks. Unlocked
  but for each module large block (it may be freed by its module
  meanwhile): blocks may change while the walk goes. Passive level. }
procedure VisitKernelHeapBlocks(SkipArena: LongInt; Visit: TKernelHeapBlockVisitor; Context: Pointer);
{ Where the heap's own tables of the module arenas are (their free lists
  and large block lists point into the arenas): the reference scan skips
  them. }
procedure KernelHeapTablesBounds(out First, Limit: QWord);
{ Where the variable holding the arenas' windows' start is (it names
  the first arena's first slab: the reference scan skips it too). }
procedure KernelHeapWindowsStartBounds(out First, Limit: QWord);

type
  { The resource ledger's (Io.ResourceLedger) record of a block taken or
    given back by an owner whose driver is in checking mode: Frame is
    the frame pointer of the heap's entry, for the taker's back trace. }
  TKernelHeapLedgerTaken = procedure(Block: Pointer; ByteCount: QWord; Owner: LongWord; Frame: QWord);
  TKernelHeapLedgerGiven = procedure(Block: Pointer; Owner: LongWord; Kind: LongWord; Caller: QWord);
  { SetKernelMemoryOwner moved Block (ByteCount bytes) from Owner to
    NewOwner. }
  TKernelHeapLedgerMoved = procedure(Block: Pointer; ByteCount: QWord; Owner, NewOwner: LongWord);

procedure SetKernelHeapLedgerRoutines(Taken: TKernelHeapLedgerTaken; Given: TKernelHeapLedgerGiven;
  Moved: TKernelHeapLedgerMoved);
{ What Owner's blocks hold now: how many, and the bytes asked for
  (large blocks: their pages). }
procedure KernelHeapUseOf(Owner: LongWord; out Blocks: LongInt; out Bytes: QWord);
{ Block (from AllocateKernelMemory) counts for Owner from now on: a
  framework keeping it for every device (a pool slot) gives it to the
  kernel (0). }
procedure SetKernelMemoryOwner(Block: Pointer; Owner: LongWord);
{ Block is the resource ledger's entry of Kind (DeviceLedger*: a
  firmware file) too: freeing it gives the entry back. }
procedure SetKernelMemoryLedgerKind(Block: Pointer; Kind: Byte);

implementation

uses
  Runtime.Memory,
  Memory.Layout,
  Memory.PhysicalPages,
  Memory.VirtualRanges,
  Memory.PageMapping,
  Memory.Arch.PageTables,
  Memory.HeapChecks,
  Memory.KernelHeapBlocks,
  Memory.KernelHeapChecks,
  Kernel.Arch.Cpu,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.Panic,
  Kernel.LedgerOwners,
  Debug.Output;

type
  TSizeClass = record
    FreeList: PBlockHeader;
    BlocksInUse: QWord;
    PagesOwned: QWord;
  end;

const
  { A module arena's slab: pages carved into one class's blocks, then
    an unmapped guard page. }
  SlabPages = 4;
  { Each module arena's window of the dynamic region: 1 GiB. }
  ArenaWindowBytes = QWord(1) shl 30;
  { How many large blocks a module arena lists (for its release); one
    past them is never freed (TKernelHeapArenaRelease.Untracked). }
  ArenaLargeBlockLimit = 256;

type
  TModuleArena = record
    Classes: array[0..SizeClassCount - 1] of TSizeClass;
    { The next slab's address in its window. }
    NextSlab: QWord;
    Slabs: QWord;
    { Its large blocks' headers (0: a free entry), and those it could not
      list. }
    Large: array[0..ArenaLargeBlockLimit - 1] of QWord;
    LargeListed: LongInt;
    LargeUntracked: QWord;
  end;

var
  SizeClasses: array[0..SizeClassCount - 1] of TSizeClass;
  HeapLock: TSpinLock;
  { The modules' arenas: their windows one after another from
    ArenaWindowsStart. }
  ModuleArenas: array[1..KernelHeapArenaLimit] of TModuleArena;
  ArenaWindowsStart: QWord = 0;
  ArenaQuery: TKernelHeapArenaQuery = nil;
  LargeAllocationCount: QWord;
  LargeAllocationPages: QWord;
  HeapReclaimer: TKernelHeapReclaimer;
  { Per owner (heap lock): blocks and bytes held. }
  OwnerBlocks: array[0..LedgerOwnerLimit] of LongInt;
  OwnerBytes: array[0..LedgerOwnerLimit] of QWord;
  LedgerTaken: TKernelHeapLedgerTaken;
  LedgerGiven: TKernelHeapLedgerGiven;
  LedgerMoved: TKernelHeapLedgerMoved;
  HeapInjection: TKernelHeapInjection = nil;

procedure SetKernelHeapLedgerRoutines(Taken: TKernelHeapLedgerTaken; Given: TKernelHeapLedgerGiven;
  Moved: TKernelHeapLedgerMoved);
begin
  LedgerTaken := Taken;
  LedgerGiven := Given;
  LedgerMoved := Moved;
end;

{ Heap lock held. }
procedure CountForOwner(Block: PBlockHeader; Owner: LongWord; Bytes: QWord);
begin
  if Owner > LedgerOwnerLimit then
    Owner := LedgerOwnerKernel;
  Block^.LedgerOwner := Word(Owner);
  Block^.LedgerKind := 0;
  Inc(OwnerBlocks[Owner]);
  OwnerBytes[Owner] := OwnerBytes[Owner] + Bytes;
end;

{ Heap lock held. }
procedure UncountForOwner(Block: PBlockHeader; Bytes: QWord);
var
  Owner: LongWord;
begin
  Owner := Block^.LedgerOwner;
  if OwnerBlocks[Owner] > 0 then
    Dec(OwnerBlocks[Owner]);
  if OwnerBytes[Owner] >= Bytes then
    OwnerBytes[Owner] := OwnerBytes[Owner] - Bytes
  else
    OwnerBytes[Owner] := 0;
end;

function BlockBytes(Block: PBlockHeader): QWord;
begin
  if Block^.Magic = HeaderMagicLargeAllocated then
    Result := Block^.PageCount * PageSize
  else
    Result := Block^.RequestedBytes;
end;

procedure KernelHeapUseOf(Owner: LongWord; out Blocks: LongInt; out Bytes: QWord);
var
  PreviousLevel: TPriorityLevel;
begin
  Blocks := 0;
  Bytes := 0;
  if Owner > LedgerOwnerLimit then
    Exit;
  PreviousLevel := AcquireSpinLock(HeapLock);
  Blocks := OwnerBlocks[Owner];
  Bytes := OwnerBytes[Owner];
  ReleaseSpinLock(HeapLock, PreviousLevel);
end;

procedure SetKernelMemoryOwner(Block: Pointer; Owner: LongWord);
var
  Header: PBlockHeader;
  PreviousLevel: TPriorityLevel;
  Bytes: QWord;
  Kind: Byte;
  OldOwner: LongWord;
begin
  if Block = nil then
    Exit;
  Header := PBlockHeader(Block) - 1;
  if (Header^.Magic <> HeaderMagicSmallAllocated) and (Header^.Magic <> HeaderMagicLargeAllocated) then
    Exit;
  PreviousLevel := AcquireSpinLock(HeapLock);
  Bytes := BlockBytes(Header);
  Kind := Header^.LedgerKind;
  OldOwner := Header^.LedgerOwner;
  UncountForOwner(Header, Bytes);
  CountForOwner(Header, Owner, Bytes);
  Header^.LedgerKind := Kind;
  ReleaseSpinLock(HeapLock, PreviousLevel);
  if Assigned(LedgerMoved) and (OldOwner <> Owner) and
     (LedgerOwnerIsChecked(OldOwner) or LedgerOwnerIsChecked(Owner)) then
    LedgerMoved(Block, Bytes, OldOwner, Owner);
end;

procedure SetKernelMemoryLedgerKind(Block: Pointer; Kind: Byte);
var
  Header: PBlockHeader;
begin
  if Block = nil then
    Exit;
  Header := PBlockHeader(Block) - 1;
  if (Header^.Magic = HeaderMagicSmallAllocated) or (Header^.Magic = HeaderMagicLargeAllocated) then
    Header^.LedgerKind := Kind;
end;

procedure WriteHeapCheckLevel;
begin
  DebugBeginMessage;
  DebugWriteTag('heap');
  DebugWrite('heap checks: ');
  DebugWriteLine(HeapCheckLevelName(KernelHeapCheckLevel));
  DebugEndMessage;
end;

procedure InitializeKernelHeap;
var
  ClassIndex: Integer;
begin
  InitializeSpinLock(HeapLock);
  { Decided before the first allocation, so that every block is handled
    the same way from allocation to free. }
  InitializeHeapChecks;
  InitializeKernelHeapQuarantine;
  if KernelHeapCheckLevel <> HeapChecksOff then
    WriteHeapCheckLevel;
  for ClassIndex := 0 to SizeClassCount - 1 do
  begin
    SizeClasses[ClassIndex].FreeList := nil;
    SizeClasses[ClassIndex].BlocksInUse := 0;
    SizeClasses[ClassIndex].PagesOwned := 0;
  end;
  LargeAllocationCount := 0;
  LargeAllocationPages := 0;
end;

function SizeClassFor(TotalBytes: QWord): Integer;
var
  ClassIndex: Integer;
begin
  for ClassIndex := 0 to SizeClassCount - 1 do
  begin
    if TotalBytes <= SizeClassBytes[ClassIndex] then
      Exit(ClassIndex);
  end;
  Result := -1;
end;

{ Puts a small block on its class's free list. Called with the heap
  lock held. }
{ The arena of a small block's address: 0 outside the windows. }
function ArenaOfAddress(Address: QWord): LongInt;
begin
  Result := 0;
  if (ArenaWindowsStart <> 0) and (Address >= ArenaWindowsStart) and
     (Address - ArenaWindowsStart < QWord(KernelHeapArenaLimit) * ArenaWindowBytes) then
    Result := LongInt((Address - ArenaWindowsStart) div ArenaWindowBytes) + 1;
end;

type
  PSizeClass = ^TSizeClass;

{ The size class Block's arena keeps it in. }
function ClassOf(Block: PBlockHeader): PSizeClass;
var
  Arena: LongInt;
begin
  Arena := ArenaOfAddress(QWord(Block));
  if Arena = 0 then
    Result := @SizeClasses[Block^.SizeClass]
  else
    Result := @ModuleArenas[Arena].Classes[Block^.SizeClass];
end;

procedure PushFreeSmallBlock(Block: PBlockHeader);
var
  SizeClass: PSizeClass;
begin
  SizeClass := ClassOf(Block);
  Block^.Magic := HeaderMagicFree;
  Block^.NextFree := SizeClass^.FreeList;
  SizeClass^.FreeList := Block;
end;

{ Splits a fresh page into blocks for the class. Called with the heap
  lock held. }
procedure CarveBlocks(ClassIndex: Integer; Start: PByte; Bytes: QWord);
var
  BlockSize: QWord;
  Offset: QWord;
  Block: PBlockHeader;
begin
  BlockSize := SizeClassBytes[ClassIndex];
  Offset := 0;
  while Offset + BlockSize <= Bytes do
  begin
    Block := PBlockHeader(Start + Offset);
    Block^.SizeClass := Byte(ClassIndex);
    if KernelHeapCheckLevel <> HeapChecksOff then
      FillNewFreeBlock(Block);
    PushFreeSmallBlock(Block);
    Offset := Offset + BlockSize;
  end;
end;

function RefillSizeClass(ClassIndex: Integer): Boolean;
var
  PagePhysical: QWord;
begin
  PagePhysical := AllocatePhysicalPage(PageUsageKernelHeap);
  if PagePhysical = 0 then
    Exit(False);
  CarveBlocks(ClassIndex, PByte(PhysicalToVirtual(PagePhysical)), PageSize);
  Inc(SizeClasses[ClassIndex].PagesOwned);
  Result := True;
end;

{ A module arena's next slab for ClassIndex: mapped outside the heap
  lock (taken again here), its guard page left unmapped. Called and
  returns with the heap lock held (PreviousLevel: the level to go back
  to). }
function RefillArenaClass(Arena: LongInt; ClassIndex: Integer; var PreviousLevel: TPriorityLevel): Boolean;
var
  Slab: QWord;
begin
  Result := False;
  Slab := ModuleArenas[Arena].NextSlab;
  if Slab + (SlabPages + 1) * PageSize > ArenaWindowsStart + QWord(Arena) * ArenaWindowBytes then
    Exit;
  ModuleArenas[Arena].NextSlab := Slab + (SlabPages + 1) * PageSize;
  ReleaseSpinLock(HeapLock, PreviousLevel);
  Result := MapNewPages(Slab, SlabPages, PageUsageModuleHeap, MappingWritable);
  PreviousLevel := AcquireSpinLock(HeapLock);
  if not Result then
    Exit;
  CarveBlocks(ClassIndex, PByte(Slab), SlabPages * PageSize);
  Inc(ModuleArenas[Arena].Classes[ClassIndex].PagesOwned, SlabPages);
  Inc(ModuleArenas[Arena].Slabs);
end;

function AllocateSmallBlock(ClassIndex: Integer; ByteCount: QWord; Owner: LongWord; Arena: LongInt): Pointer;
var
  PreviousLevel: TPriorityLevel;
  Block: PBlockHeader;
  SizeClass: PSizeClass;
  Refilled: Boolean;
begin
  PreviousLevel := AcquireSpinLock(HeapLock);
  if Arena = 0 then
    SizeClass := @SizeClasses[ClassIndex]
  else
    SizeClass := @ModuleArenas[Arena].Classes[ClassIndex];

  { (A slab mapped outside the lock: another may have filled the list
    meanwhile, which is as good.) }
  if SizeClass^.FreeList = nil then
  begin
    if Arena = 0 then
      Refilled := RefillSizeClass(ClassIndex)
    else
      Refilled := RefillArenaClass(Arena, ClassIndex, PreviousLevel) or (SizeClass^.FreeList <> nil);
    if not Refilled then
    begin
      ReleaseSpinLock(HeapLock, PreviousLevel);
      Exit(nil);
    end;
  end;

  Block := SizeClass^.FreeList;
  if Block^.Magic <> HeaderMagicFree then
    KernelPanicWithCode(PanicHeapCorruption, 'kernel heap free list is corrupted',
      QWord(Block), Block^.Magic, QWord(ClassIndex), QWord(Arena));

  SizeClass^.FreeList := Block^.NextFree;
  Inc(SizeClass^.BlocksInUse);

  if KernelHeapCheckLevel <> HeapChecksOff then
    CheckFreeBlockBeforeReuse(Block);
  Block^.Magic := HeaderMagicSmallAllocated;
  Block^.RequestedBytes := ByteCount;
  CountForOwner(Block, Owner, ByteCount);

  ReleaseSpinLock(HeapLock, PreviousLevel);
  if KernelHeapCheckLevel <> HeapChecksOff then
    FillNewSmallBlock(Block);
  Result := BlockData(Block);
end;

{ Allocates PageCount pages of virtual space backed by physical pages.
  Returns zero on failure. }
function AllocateMappedPages(PageCount: QWord; Usage: TPageUsage): QWord;
var
  StartAddress: QWord;
begin
  StartAddress := AllocateVirtualRange(PageCount);
  if StartAddress = 0 then
    Exit(0);

  if not MapNewPages(StartAddress, PageCount, Usage, MappingWritable) then
  begin
    FreeVirtualRange(StartAddress, PageCount);
    Exit(0);
  end;

  Result := StartAddress;
end;

{ A module's large block: an unmapped guard page before and after. }
function AllocateGuardedPages(PageCount: QWord): QWord;
var
  RangeStart: QWord;
begin
  Result := 0;
  RangeStart := AllocateVirtualRange(PageCount + 2);
  if RangeStart = 0 then
    Exit;
  if not MapNewPages(RangeStart + PageSize, PageCount, PageUsageModuleHeap, MappingWritable) then
  begin
    FreeVirtualRange(RangeStart, PageCount + 2);
    Exit;
  end;
  Result := RangeStart + PageSize;
end;

{ Heap lock held: Block is one of Arena's large blocks (listed if there
  is room). }
procedure ListArenaLargeBlock(Arena: LongInt; Block: QWord);
var
  Index: LongInt;
begin
  for Index := 0 to ArenaLargeBlockLimit - 1 do
    if ModuleArenas[Arena].Large[Index] = 0 then
    begin
      ModuleArenas[Arena].Large[Index] := Block;
      if Index >= ModuleArenas[Arena].LargeListed then
        ModuleArenas[Arena].LargeListed := Index + 1;
      Exit;
    end;
  Inc(ModuleArenas[Arena].LargeUntracked);
end;

{ Heap lock held: Block is no longer one of Arena's. }
procedure UnlistArenaLargeBlock(Arena: LongInt; Block: QWord);
var
  Index: LongInt;
begin
  for Index := 0 to ModuleArenas[Arena].LargeListed - 1 do
    if ModuleArenas[Arena].Large[Index] = Block then
    begin
      ModuleArenas[Arena].Large[Index] := 0;
      Exit;
    end;
  if ModuleArenas[Arena].LargeUntracked > 0 then
    Dec(ModuleArenas[Arena].LargeUntracked);
end;

{ A large block's SizeClass holds its arena (not 0: guarded). }
function AllocateLargeBlock(TotalBytes: QWord; Owner: LongWord; Arena: LongInt): Pointer;
var
  PageCount: QWord;
  StartAddress: QWord;
  Block: PBlockHeader;
  PreviousLevel: TPriorityLevel;
begin
  PageCount := PagesForBytes(TotalBytes);
  if Arena <> 0 then
    StartAddress := AllocateGuardedPages(PageCount)
  else
    StartAddress := AllocateMappedPages(PageCount, PageUsageKernelHeapLarge);
  if StartAddress = 0 then
    Exit(nil);

  Block := PBlockHeader(StartAddress);
  Block^.Magic := HeaderMagicLargeAllocated;
  Block^.SizeClass := Byte(Arena);
  Block^.PageCount := PageCount;

  PreviousLevel := AcquireSpinLock(HeapLock);
  Inc(LargeAllocationCount);
  LargeAllocationPages := LargeAllocationPages + PageCount;
  CountForOwner(Block, Owner, PageCount * PageSize);
  if Arena <> 0 then
    ListArenaLargeBlock(Arena, QWord(Block));
  ReleaseSpinLock(HeapLock, PreviousLevel);

  { The pages come zeroed; with heap checks they hold junk instead, as
    small blocks do. }
  if KernelHeapCheckLevel <> HeapChecksOff then
    FillMemory(BlockData(Block), PageCount * PageSize - SizeOf(TBlockHeader), HeapAllocationFill);

  Result := BlockData(Block);
end;

procedure SetKernelHeapInjection(Injection: TKernelHeapInjection);
begin
  HeapInjection := Injection;
end;

procedure SetKernelHeapReclaimer(Reclaimer: TKernelHeapReclaimer);
begin
  HeapReclaimer := Reclaimer;
end;

function TryAllocate(ByteCount, TotalBytes: QWord; Owner: LongWord; Arena: LongInt): Pointer;
begin
  if TotalBytes <= LargestSmallBlock then
    Result := AllocateSmallBlock(SizeClassFor(TotalBytes), ByteCount, Owner, Arena)
  else
    Result := AllocateLargeBlock(TotalBytes, Owner, Arena);
end;

function SetKernelHeapArenas(Query: TKernelHeapArenaQuery): Boolean;
var
  Arena: LongInt;
begin
  if ArenaWindowsStart = 0 then
  begin
    ArenaWindowsStart := AllocateVirtualRange(QWord(KernelHeapArenaLimit) * (ArenaWindowBytes div PageSize));
    if ArenaWindowsStart = 0 then
      Exit(False);
    for Arena := 1 to KernelHeapArenaLimit do
    begin
      FillMemory(@ModuleArenas[Arena], SizeOf(TModuleArena), 0);
      ModuleArenas[Arena].NextSlab := ArenaWindowsStart + QWord(Arena - 1) * ArenaWindowBytes;
    end;
  end;
  ArenaQuery := Query;
  Result := True;
end;

function ArenaOfCaller(Caller: QWord): LongInt;
var
  Query: TKernelHeapArenaQuery;
begin
  Result := 0;
  Query := ArenaQuery;
  if Assigned(Query) then
  begin
    Result := Query(Caller);
    if (Result < 0) or (Result > KernelHeapArenaLimit) then
      Result := 0;
  end;
end;

function KernelHeapArenaOf(Block: Pointer): LongInt;
var
  Header: PBlockHeader;
begin
  Result := -1;
  if Block = nil then
    Exit;
  Header := PBlockHeader(Block) - 1;
  if Header^.Magic = HeaderMagicSmallAllocated then
    Result := ArenaOfAddress(QWord(Header))
  else if Header^.Magic = HeaderMagicLargeAllocated then
    Result := Header^.SizeClass;
end;

procedure KernelHeapArenaUse(Arena: LongInt; out Blocks, Pages: QWord);
var
  ClassIndex: Integer;
  PreviousLevel: TPriorityLevel;
begin
  Blocks := 0;
  Pages := 0;
  if (Arena < 1) or (Arena > KernelHeapArenaLimit) then
    Exit;
  PreviousLevel := AcquireSpinLock(HeapLock);
  for ClassIndex := 0 to SizeClassCount - 1 do
  begin
    Blocks := Blocks + ModuleArenas[Arena].Classes[ClassIndex].BlocksInUse;
    Pages := Pages + ModuleArenas[Arena].Classes[ClassIndex].PagesOwned;
  end;
  ReleaseSpinLock(HeapLock, PreviousLevel);
end;

{ Frame: the public entry's frame pointer (the ledger's back trace of
  the taker starts at it); Caller: its return address (the arena). }
function AllocateFor(ByteCount: QWord; Frame, Caller: QWord): Pointer;
var
  TotalBytes: QWord;
  Reclaimer: TKernelHeapReclaimer;
  Owner: LongWord;
  Arena: LongInt;
begin
  if ByteCount = 0 then
    Exit(nil);

  Owner := CurrentLedgerOwner;
  if (Owner <> LedgerOwnerKernel) and Assigned(HeapInjection) and HeapInjection(Owner) then
    Exit(nil);
  Arena := ArenaOfCaller(Caller);
  TotalBytes := ByteCount + SizeOf(TBlockHeader);
  Result := TryAllocate(ByteCount, TotalBytes, Owner, Arena);
  if Result = nil then
  begin
    Reclaimer := HeapReclaimer;
    if Assigned(Reclaimer) and Reclaimer(PagesForBytes(TotalBytes) + 1) then
      Result := TryAllocate(ByteCount, TotalBytes, Owner, Arena);
  end;
  if (Result <> nil) and Assigned(LedgerTaken) and LedgerOwnerIsChecked(Owner) then
    LedgerTaken(Result, ByteCount, Owner, Frame);
end;

{ Built with a frame (rbp chain): the return address in it is the
  caller's. }
{$push}
{$stackframes on}
function AllocateKernelMemory(ByteCount: QWord): Pointer;
var
  Frame: QWord;
begin
  Frame := ReadFramePointer;
  Result := AllocateFor(ByteCount, Frame, PQWord(Frame + QWord(SizeOf(QWord)))^);
end;

function AllocateZeroedKernelMemory(ByteCount: QWord): Pointer;
var
  Frame: QWord;
begin
  Frame := ReadFramePointer;
  Result := AllocateFor(ByteCount, Frame, PQWord(Frame + QWord(SizeOf(QWord)))^);
  if Result <> nil then
    ZeroMemory(Result, ByteCount);
end;
{$pop}

procedure CheckSizeClass(Block: PBlockHeader);
begin
  if Block^.SizeClass >= SizeClassCount then
    KernelPanicWithCode(PanicHeapCorruption, 'kernel heap block has an invalid size class',
      QWord(Block), Block^.SizeClass, 0, 0);
end;

{ Puts a chain of blocks (linked through NextFree) back on their free
  lists. }
procedure PushFreeSmallBlocks(Chain: PBlockHeader);
var
  PreviousLevel: TPriorityLevel;
  Next: PBlockHeader;
begin
  if Chain = nil then
    Exit;
  PreviousLevel := AcquireSpinLock(HeapLock);
  while Chain <> nil do
  begin
    Next := Chain^.NextFree;
    PushFreeSmallBlock(Chain);
    Chain := Next;
  end;
  ReleaseSpinLock(HeapLock, PreviousLevel);
end;

procedure FreeSmallBlock(Block: PBlockHeader; Caller: QWord);
var
  PreviousLevel: TPriorityLevel;
begin
  CheckSizeClass(Block);
  PreviousLevel := AcquireSpinLock(HeapLock);
  UncountForOwner(Block, Block^.RequestedBytes);
  ReleaseSpinLock(HeapLock, PreviousLevel);
  if KernelHeapCheckLevel <> HeapChecksOff then
    PrepareFreedSmallBlock(Block, Caller);

  PreviousLevel := AcquireSpinLock(HeapLock);
  Dec(ClassOf(Block)^.BlocksInUse);
  if KernelHeapCheckLevel <> HeapChecksQuarantine then
    PushFreeSmallBlock(Block);
  ReleaseSpinLock(HeapLock, PreviousLevel);

  { With the quarantine the block waits, and the oldest waiting blocks
    are reused instead. }
  if KernelHeapCheckLevel = HeapChecksQuarantine then
    PushFreeSmallBlocks(QuarantineSmallBlock(Block, Caller));
end;

procedure FreeLargeBlock(Block: PBlockHeader);
var
  PreviousLevel: TPriorityLevel;
  StartAddress: QWord;
  PageCount: QWord;
  Guarded: Boolean;
begin
  StartAddress := QWord(Block);
  PageCount := Block^.PageCount;
  Guarded := Block^.SizeClass <> 0;
  Block^.Magic := HeaderMagicFree;

  PreviousLevel := AcquireSpinLock(HeapLock);
  UncountForOwner(Block, PageCount * PageSize);
  Dec(LargeAllocationCount);
  LargeAllocationPages := LargeAllocationPages - PageCount;
  if Guarded and (Block^.SizeClass <= KernelHeapArenaLimit) then
    UnlistArenaLargeBlock(Block^.SizeClass, StartAddress);
  ReleaseSpinLock(HeapLock, PreviousLevel);

  UnmapAndFreePages(StartAddress, PageCount);
  { A guarded block's range: its guard pages too. }
  if Guarded then
  begin
    StartAddress := StartAddress - PageSize;
    PageCount := PageCount + 2;
  end;
  if KernelHeapCheckLevel = HeapChecksQuarantine then
    QuarantineAddressRange(StartAddress, PageCount)
  else
    FreeVirtualRange(StartAddress, PageCount);
end;

{ Built with a frame (rbp chain) so that it can find its return
  address. }
{$push}
{$stackframes on}
procedure FreeKernelMemory(Block: Pointer);
var
  Header: PBlockHeader;
  Caller: QWord;
begin
  if Block = nil then
    Exit;

  { The return address in this procedure's frame: who freed the block,
    for the heap check reports. }
  Caller := PQWord(ReadFramePointer + QWord(SizeOf(QWord)))^;
  Header := PBlockHeader(Block) - 1;
  if Assigned(LedgerGiven) and
     ((Header^.Magic = HeaderMagicSmallAllocated) or (Header^.Magic = HeaderMagicLargeAllocated)) and
     ((Header^.LedgerKind <> 0) or LedgerOwnerIsChecked(Header^.LedgerOwner)) then
    LedgerGiven(Block, Header^.LedgerOwner, Header^.LedgerKind, Caller);
  case Header^.Magic of
    HeaderMagicSmallAllocated:
      FreeSmallBlock(Header, Caller);
    HeaderMagicLargeAllocated:
      FreeLargeBlock(Header);
    HeaderMagicFree, HeaderMagicQuarantined:
      ReportDoubleFree(Block, Header^.Magic, Caller);
  else
    ReportBadFree('freeing a pointer that did not come from the kernel heap',
      Block, Header^.Magic, Caller, 0);
  end;
end;
{$pop}

procedure KernelHeapTablesBounds(out First, Limit: QWord);
begin
  First := QWord(@ModuleArenas);
  Limit := First + SizeOf(ModuleArenas);
end;

procedure KernelHeapWindowsStartBounds(out First, Limit: QWord);
begin
  First := QWord(@ArenaWindowsStart);
  Limit := First + SizeOf(ArenaWindowsStart);
end;

function KernelHeapArenaWindow(Arena: LongInt; out First, Limit: QWord): Boolean;
begin
  First := 0;
  Limit := 0;
  Result := (ArenaWindowsStart <> 0) and (Arena >= 1) and (Arena <= KernelHeapArenaLimit);
  if not Result then
    Exit;
  First := ArenaWindowsStart + QWord(Arena - 1) * ArenaWindowBytes;
  Limit := First + ArenaWindowBytes;
end;

function KernelHeapArenaSlabRange(Arena: LongInt; out First, Limit: QWord): Boolean;
begin
  Result := KernelHeapArenaWindow(Arena, First, Limit);
  if Result then
    Limit := ModuleArenas[Arena].NextSlab;
end;

function KernelHeapArenaLargeBlock(Arena: LongInt; Index: LongInt; out Data: Pointer; out Bytes: QWord): Boolean;
var
  Block: PBlockHeader;
begin
  Data := nil;
  Bytes := 0;
  Result := False;
  if (ArenaWindowsStart = 0) or (Arena < 1) or (Arena > KernelHeapArenaLimit) then
    Exit;
  Result := (Index >= 0) and (Index < ModuleArenas[Arena].LargeListed);
  if not Result then
    Exit;
  Block := PBlockHeader(ModuleArenas[Arena].Large[Index]);
  if Block <> nil then
  begin
    Data := BlockData(Block);
    Bytes := Block^.PageCount * PageSize - SizeOf(TBlockHeader);
  end;
end;

{ A module arena's slab page is mapped: RefillArenaClass moves NextSlab
  past a slab before it maps it outside the heap lock, and leaves it
  unmapped (a hole below NextSlab) when the mapping fails, so a walk up
  to NextSlab meets pages that are not (yet) there. }
function SlabPageIsMapped(Page: QWord): Boolean;
var
  Physical: TPhysicalAddress;
begin
  Result := TranslateVirtualAddress(Page, Physical);
end;

{ Calls Visit for each allocated block of the small block page Page (all
  of one size class: the first block's header says which). }
procedure VisitSmallBlockPage(Page: PByte; Arena: LongInt; Visit: TKernelHeapBlockVisitor; Context: Pointer);
var
  Header: PBlockHeader;
  BlockSize: QWord;
  Offset: QWord;
  Bytes: QWord;
begin
  Header := PBlockHeader(Page);
  if ((Header^.Magic <> HeaderMagicSmallAllocated) and (Header^.Magic <> HeaderMagicFree) and
      (Header^.Magic <> HeaderMagicQuarantined)) or (Header^.SizeClass >= SizeClassCount) then
    Exit;
  BlockSize := SizeClassBytes[Header^.SizeClass];
  Offset := 0;
  while Offset + BlockSize <= PageSize do
  begin
    Header := PBlockHeader(Page + Offset);
    if Header^.Magic = HeaderMagicSmallAllocated then
    begin
      Bytes := Header^.RequestedBytes;
      if Bytes > BlockSize - SizeOf(TBlockHeader) then
        Bytes := BlockSize - SizeOf(TBlockHeader);
      Visit(BlockData(Header), Bytes, Arena, Context);
    end;
    Offset := Offset + BlockSize;
  end;
end;

type
  TPageWalk = record
    Visit: TKernelHeapBlockVisitor;
    Context: Pointer;
  end;
  PPageWalk = ^TPageWalk;

procedure VisitKernelSmallPage(PhysicalAddress: QWord; Context: Pointer);
begin
  VisitSmallBlockPage(PByte(PhysicalToVirtual(PhysicalAddress)), 0, PPageWalk(Context)^.Visit,
    PPageWalk(Context)^.Context);
end;

{ A page of one of the kernel's large blocks: all of it is the block's
  (the first page's header is read as data, which does no harm). }
procedure VisitKernelLargePage(PhysicalAddress: QWord; Context: Pointer);
begin
  PPageWalk(Context)^.Visit(PByte(PhysicalToVirtual(PhysicalAddress)), PageSize, 0, PPageWalk(Context)^.Context);
end;

procedure VisitKernelHeapBlocks(SkipArena: LongInt; Visit: TKernelHeapBlockVisitor; Context: Pointer);
var
  Walk: TPageWalk;
  Arena: LongInt;
  Slab: QWord;
  Page: QWord;
  First: QWord;
  Index: LongInt;
  Block: PBlockHeader;
  PreviousLevel: TPriorityLevel;
begin
  Walk.Visit := Visit;
  Walk.Context := Context;
  if SkipArena <> 0 then
  begin
    VisitPhysicalPagesOfUsage(PageUsageKernelHeap, @VisitKernelSmallPage, @Walk);
    VisitPhysicalPagesOfUsage(PageUsageKernelHeapLarge, @VisitKernelLargePage, @Walk);
  end;
  if ArenaWindowsStart = 0 then
    Exit;
  for Arena := 1 to KernelHeapArenaLimit do
  begin
    if Arena = SkipArena then
      Continue;
    { Slabs stay mapped until their arena is given back (the unloader's
      own work, one at a time). }
    First := ArenaWindowsStart + QWord(Arena - 1) * ArenaWindowBytes;
    Slab := First;
    while Slab < ModuleArenas[Arena].NextSlab do
    begin
      Page := Slab;
      while Page < Slab + SlabPages * PageSize do
      begin
        if SlabPageIsMapped(Page) then
          VisitSmallBlockPage(PByte(Page), Arena, Visit, Context);
        Page := Page + PageSize;
      end;
      Slab := Slab + (SlabPages + 1) * PageSize;
    end;
    { A large block may be freed by its module meanwhile: each is read
      under the heap lock. }
    for Index := 0 to ModuleArenas[Arena].LargeListed - 1 do
    begin
      PreviousLevel := AcquireSpinLock(HeapLock);
      Block := PBlockHeader(ModuleArenas[Arena].Large[Index]);
      if (Block <> nil) and (Block^.Magic = HeaderMagicLargeAllocated) then
        Visit(BlockData(Block), Block^.PageCount * PageSize - SizeOf(TBlockHeader), Arena, Context);
      ReleaseSpinLock(HeapLock, PreviousLevel);
    end;
  end;
end;

{ An allocated block given up with its arena: its owner's counts and its
  ledger entry (a checked owner's, or a firmware file's) go. }
procedure ForgetArenaBlock(Header: PBlockHeader; Bytes: QWord; var Release: TKernelHeapArenaRelease);
var
  PreviousLevel: TPriorityLevel;
begin
  Inc(Release.Blocks);
  Release.Bytes := Release.Bytes + Bytes;
  if Header^.LedgerOwner <> LedgerOwnerKernel then
    Inc(Release.NodeBlocks);
  if Assigned(LedgerGiven) and ((Header^.LedgerKind <> 0) or LedgerOwnerIsChecked(Header^.LedgerOwner)) then
    LedgerGiven(BlockData(Header), Header^.LedgerOwner, Header^.LedgerKind, 0);
  PreviousLevel := AcquireSpinLock(HeapLock);
  UncountForOwner(Header, Bytes);
  ReleaseSpinLock(HeapLock, PreviousLevel);
end;

procedure ReleaseKernelHeapArena(Arena: LongInt; out Release: TKernelHeapArenaRelease);
var
  First: QWord;
  Slab: QWord;
  Page: QWord;
  Offset: QWord;
  BlockSize: QWord;
  Header: PBlockHeader;
  Index: LongInt;
  Block: PBlockHeader;
  PageCount: QWord;
  ClassIndex: Integer;
  PreviousLevel: TPriorityLevel;
  Limit: QWord;
begin
  FillMemory(@Release, SizeOf(Release), 0);
  if (ArenaWindowsStart = 0) or (Arena < 1) or (Arena > KernelHeapArenaLimit) then
    Exit;
  { The heap check quarantine may hold its freed blocks: they go back to
    their lists first (which are dropped with the slabs). }
  if KernelHeapCheckLevel = HeapChecksQuarantine then
    FlushKernelHeapQuarantine;
  First := ArenaWindowsStart + QWord(Arena - 1) * ArenaWindowBytes;
  Limit := ModuleArenas[Arena].NextSlab;
  Slab := First;
  while Slab < Limit do
  begin
    Page := Slab;
    while Page < Slab + SlabPages * PageSize do
    begin
      Header := PBlockHeader(Page);
      if SlabPageIsMapped(Page) and (Header^.SizeClass < SizeClassCount) and
         ((Header^.Magic = HeaderMagicSmallAllocated) or
         (Header^.Magic = HeaderMagicFree) or (Header^.Magic = HeaderMagicQuarantined)) then
      begin
        BlockSize := SizeClassBytes[Header^.SizeClass];
        Offset := 0;
        while Offset + BlockSize <= PageSize do
        begin
          Header := PBlockHeader(Page + Offset);
          if Header^.Magic = HeaderMagicSmallAllocated then
            ForgetArenaBlock(Header, Header^.RequestedBytes, Release);
          Offset := Offset + BlockSize;
        end;
      end;
      Page := Page + PageSize;
    end;
    UnmapAndFreePages(Slab, SlabPages);
    Release.Pages := Release.Pages + SlabPages;
    Slab := Slab + (SlabPages + 1) * PageSize;
  end;
  for Index := 0 to ModuleArenas[Arena].LargeListed - 1 do
  begin
    Block := PBlockHeader(ModuleArenas[Arena].Large[Index]);
    if Block = nil then
      Continue;
    ModuleArenas[Arena].Large[Index] := 0;
    PageCount := Block^.PageCount;
    ForgetArenaBlock(Block, PageCount * PageSize, Release);
    Block^.Magic := HeaderMagicFree;
    PreviousLevel := AcquireSpinLock(HeapLock);
    Dec(LargeAllocationCount);
    LargeAllocationPages := LargeAllocationPages - PageCount;
    ReleaseSpinLock(HeapLock, PreviousLevel);
    UnmapAndFreePages(QWord(Block), PageCount);
    FreeVirtualRange(QWord(Block) - PageSize, PageCount + 2);
    Release.Pages := Release.Pages + PageCount;
  end;
  PreviousLevel := AcquireSpinLock(HeapLock);
  Release.Untracked := ModuleArenas[Arena].LargeUntracked;
  for ClassIndex := 0 to SizeClassCount - 1 do
  begin
    ModuleArenas[Arena].Classes[ClassIndex].FreeList := nil;
    ModuleArenas[Arena].Classes[ClassIndex].BlocksInUse := 0;
    ModuleArenas[Arena].Classes[ClassIndex].PagesOwned := 0;
  end;
  ModuleArenas[Arena].NextSlab := First;
  ModuleArenas[Arena].Slabs := 0;
  ModuleArenas[Arena].LargeListed := 0;
  ModuleArenas[Arena].LargeUntracked := 0;
  ReleaseSpinLock(HeapLock, PreviousLevel);
end;

procedure FlushKernelHeapQuarantine;
begin
  PushFreeSmallBlocks(ReleaseWholeQuarantine);
end;

function KernelHeapPagesOwned: QWord;
var
  ClassIndex: Integer;
  Arena: LongInt;
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(HeapLock);
  Result := LargeAllocationPages;
  for ClassIndex := 0 to SizeClassCount - 1 do
    Result := Result + SizeClasses[ClassIndex].PagesOwned;
  if ArenaWindowsStart <> 0 then
    for Arena := 1 to KernelHeapArenaLimit do
      Result := Result + ModuleArenas[Arena].Slabs * SlabPages;
  ReleaseSpinLock(HeapLock, PreviousLevel);
end;

procedure WriteKernelHeapSummary;
var
  ClassIndex: Integer;
  SmallPages: QWord;
  SmallBlocks: QWord;
  Arena: LongInt;
  ArenaSlabs, ArenaBlocks: QWord;
begin
  SmallPages := 0;
  SmallBlocks := 0;
  for ClassIndex := 0 to SizeClassCount - 1 do
  begin
    SmallPages := SmallPages + SizeClasses[ClassIndex].PagesOwned;
    SmallBlocks := SmallBlocks + SizeClasses[ClassIndex].BlocksInUse;
  end;

  DebugBeginMessage;
  DebugWriteTag('heap');
  DebugWriteDecimal(SmallBlocks);
  DebugWrite(' small blocks in ');
  DebugWriteDecimal(SmallPages);
  DebugWrite(' pages, ');
  DebugWriteDecimal(LargeAllocationCount);
  DebugWrite(' large allocations in ');
  DebugWriteDecimal(LargeAllocationPages);
  DebugWrite(' pages');
  ArenaSlabs := 0;
  ArenaBlocks := 0;
  if ArenaWindowsStart <> 0 then
    for Arena := 1 to KernelHeapArenaLimit do
    begin
      ArenaSlabs := ArenaSlabs + ModuleArenas[Arena].Slabs;
      for ClassIndex := 0 to SizeClassCount - 1 do
        ArenaBlocks := ArenaBlocks + ModuleArenas[Arena].Classes[ClassIndex].BlocksInUse;
    end;
  if ArenaSlabs > 0 then
  begin
    DebugWrite(', modules'' arenas ');
    DebugWriteDecimal(ArenaBlocks);
    DebugWrite(' blocks in ');
    DebugWriteDecimal(ArenaSlabs * SlabPages);
    DebugWrite(' pages');
  end;
  DebugWriteLine('');
  if KernelHeapCheckLevel = HeapChecksQuarantine then
    WriteKernelHeapQuarantineSummary;
  DebugEndMessage;
end;

end.
