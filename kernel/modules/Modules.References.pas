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
  The reference scan at a module's unload (migration phase 7,
  docs/architecture/driver-framework-recovery.md, "As built (phase 7)"):
  after its drivers stopped, its finalization ran and the grace period
  passed, does anything outside the copy still point into it? A
  registration its code forgot to undo (a routine pointer in a kernel
  table, a callback in another module), an object of its heap linked
  into the kernel's lists.

  Every aligned eight bytes of the kernel's data and bss, of every block
  of the kernel heap (the kernel arena and every other module's arena)
  and of every other loaded copy's data is read; a value keeps the copy
  if it is one of its routines' starts, or inside its data, its thunks
  or its heap (Modules.Lifetime.ValueKeepsModule). A value in the middle
  of its code is a return address kept for a report (a fault's back
  trace, a recovery point's address): it is not called, so it does not
  keep the copy. Skipped: the loader's own table of copies, the module
  area's table of free ranges, the heap's
  arena tables, the copy's own symbol and export tables (freed with it),
  the boot interrupt stacks, the processors' idle stacks and every
  thread's kernel stack (what is live there the stack scan reads; the
  rest are dead values), and the profiler's last sample of each
  processor.

  Linux has no such scan: module_put's count is trusted, and a stale
  pointer after rmmod is a use after free. This kernel's design asks for
  "correctness beats freeing memory": a copy found referenced is kept
  (its memory never reused) and reported with what pointed at it.
}
unit Modules.References;

{$mode objfpc}

interface

uses
  Modules.Lifetime;

const
  ReferenceHitCapacity = 8;

type
  TReferenceWhere = (ReferenceInKernelData, ReferenceInKernelHeap, ReferenceInModule);

  TReferenceScan = record
    Found: Boolean;
    Where: TReferenceWhere;
    { The address of the value found, the value, what it points at. }
    At: QWord;
    Value: QWord;
    Kind: TModuleReferenceKind;
    { ReferenceInKernelHeap: the block's arena (0 the kernel's); in a
      module: its slot. }
    Arena: LongInt;
    Bytes: QWord;
    { Where the range read starts (a heap block's start). }
    BlockStart: QWord;
    { The first ReferenceHitCapacity values found (the first is the one
      above), for the report. }
    Hits: array[0..ReferenceHitCapacity - 1] of record
      Where: TReferenceWhere;
      At, Value, BlockStart, Bytes: QWord;
      Kind: TModuleReferenceKind;
      { As Arena above. }
      Arena: LongInt;
    end;
    HitCount: LongInt;
  end;

{ True if nothing outside the copy in Slot points into Ranges. }
function ScanReferencesToModule(Slot: LongInt; constref Ranges: TModuleRanges; out Scan: TReferenceScan): Boolean;

implementation

uses
  Runtime.Memory,
  Memory.Layout,
  Memory.Arch.PageTables,
  Memory.KernelHeap,
  Modules.Area,
  Modules.Loader,
  Processes.Process,
  Processes.Thread,
  Kernel.Threads,
  Kernel.Processors{$ifdef CPUX86_64},
  Kernel.Arch.DescriptorTables{$endif};

var
  KernelDataStart: Byte; external name 'KernelDataStart';
  KernelImageEnd: Byte; external name 'KernelImageEnd';

const
  { The tables, the large block lists, the threads' stacks, and for each
  range mapped outside the physical memory window its pages there (the
  kernel heap's pages are read through the window). }
  MaximumSkips = 16384;

type
  TSkip = record
    First, Limit: QWord;
  end;

  PScanWork = ^TScanWork;
  TScanWork = record
    Ranges: ^TModuleRanges;
    Scan: ^TReferenceScan;
    Skips: array[0..MaximumSkips - 1] of TSkip;
    SkipCount: LongInt;
    OwnSymbols: Pointer;
    OwnExports: Pointer;
  end;

procedure AddPlainSkip(var Work: TScanWork; First, Limit: QWord);
begin
  if (Work.SkipCount >= MaximumSkips) or (First >= Limit) then
    Exit;
  { Contiguous with the last one (the pages of a block): one range. }
  if (Work.SkipCount > 0) and (Work.Skips[Work.SkipCount - 1].Limit = First) then
  begin
    Work.Skips[Work.SkipCount - 1].Limit := Limit;
    Exit;
  end;
  Work.Skips[Work.SkipCount].First := First;
  Work.Skips[Work.SkipCount].Limit := Limit;
  Inc(Work.SkipCount);
end;

{ [First, Limit) skipped, and where it is mapped outside the physical
  memory window (the heap's large blocks, kernel stacks) its pages'
  addresses in the window too: the kernel heap's pages are read there. }
procedure AddSkip(var Work: TScanWork; First, Limit: QWord);
var
  Page: QWord;
  PartFirst: QWord;
  PartLimit: QWord;
  Physical: TPhysicalAddress;
begin
  if First >= Limit then
    Exit;
  AddPlainSkip(Work, First, Limit);
  if IsInPhysicalWindow(Pointer(First)) then
    Exit;
  Page := First and not QWord(PageSize - 1);
  while Page < Limit do
  begin
    PartFirst := Page;
    if PartFirst < First then
      PartFirst := First;
    PartLimit := Page + PageSize;
    if PartLimit > Limit then
      PartLimit := Limit;
    if TranslateVirtualAddress(Page, Physical) then
    begin
      Physical := Physical and not TPhysicalAddress(PageSize - 1);
      AddPlainSkip(Work, QWord(PhysicalToVirtual(Physical)) + (PartFirst - Page),
        QWord(PhysicalToVirtual(Physical)) + (PartLimit - Page));
    end;
    Page := Page + PageSize;
  end;
end;

{ Sorted by start and overlapping ones merged (NextSkip's binary
  search). }
procedure SortSkips(var Work: TScanWork);
var
  Gap: LongInt;
  Index: LongInt;
  Place: LongInt;
  Moving: TSkip;
  Kept: LongInt;
begin
  Gap := Work.SkipCount div 2;
  while Gap > 0 do
  begin
    for Index := Gap to Work.SkipCount - 1 do
    begin
      Moving := Work.Skips[Index];
      Place := Index;
      while (Place >= Gap) and (Work.Skips[Place - Gap].First > Moving.First) do
      begin
        Work.Skips[Place] := Work.Skips[Place - Gap];
        Dec(Place, Gap);
      end;
      Work.Skips[Place] := Moving;
    end;
    Gap := Gap div 2;
  end;
  if Work.SkipCount = 0 then
    Exit;
  Kept := 0;
  for Index := 1 to Work.SkipCount - 1 do
    if Work.Skips[Index].First <= Work.Skips[Kept].Limit then
    begin
      if Work.Skips[Index].Limit > Work.Skips[Kept].Limit then
        Work.Skips[Kept].Limit := Work.Skips[Index].Limit;
    end
    else
    begin
      Inc(Kept);
      Work.Skips[Kept] := Work.Skips[Index];
    end;
  Work.SkipCount := Kept + 1;
end;

{ The first skipped range past Address that starts below Limit, or
  Limit: where the scan of [Address, Limit) must stop next. }
function NextSkip(constref Work: TScanWork; Address, Limit: QWord; out SkipEnd: QWord): QWord;
var
  Low: LongInt;
  High: LongInt;
  Middle: LongInt;
begin
  Result := Limit;
  SkipEnd := Limit;
  { The first (sorted, disjoint) skip ending past Address. }
  Low := 0;
  High := Work.SkipCount;
  while Low < High do
  begin
    Middle := (Low + High) div 2;
    if Work.Skips[Middle].Limit <= Address then
      Low := Middle + 1
    else
      High := Middle;
  end;
  if Low >= Work.SkipCount then
    Exit;
  if Work.Skips[Low].First <= Address then
  begin
    Result := Address;
    SkipEnd := Work.Skips[Low].Limit;
  end
  else if Work.Skips[Low].First < Limit then
  begin
    Result := Work.Skips[Low].First;
    SkipEnd := Work.Skips[Low].Limit;
  end;
end;

{ Reads [First, Limit) less the skipped ranges; True if a value keeps
  the copy (recorded in the scan). }
function ScanRange(var Work: TScanWork; First, Limit: QWord; Where: TReferenceWhere; Arena: LongInt;
  Bytes: QWord): Boolean;
var
  Address: QWord;
  Stop: QWord;
  SkipEnd: QWord;
  Value: QWord;
  Kind: TModuleReferenceKind;
begin
  Result := False;
  Address := (First + 7) and not QWord(7);
  while Address + 8 <= Limit do
  begin
    Stop := NextSkip(Work, Address, Limit, SkipEnd);
    while Address + 8 <= Stop do
    begin
      Value := PQWord(Address)^;
      Kind := ClassifyModuleReference(Work.Ranges^, Value);
      if ValueKeepsModule(Kind) then
      begin
        if not Work.Scan^.Found then
        begin
          Work.Scan^.Found := True;
          Work.Scan^.Where := Where;
          Work.Scan^.At := Address;
          Work.Scan^.Value := Value;
          Work.Scan^.Kind := Kind;
          Work.Scan^.Arena := Arena;
          Work.Scan^.Bytes := Bytes;
          Work.Scan^.BlockStart := First;
        end;
        Work.Scan^.Hits[Work.Scan^.HitCount].Where := Where;
        Work.Scan^.Hits[Work.Scan^.HitCount].At := Address;
        Work.Scan^.Hits[Work.Scan^.HitCount].Value := Value;
        Work.Scan^.Hits[Work.Scan^.HitCount].BlockStart := First;
        Work.Scan^.Hits[Work.Scan^.HitCount].Bytes := Bytes;
        Work.Scan^.Hits[Work.Scan^.HitCount].Kind := Kind;
        Work.Scan^.Hits[Work.Scan^.HitCount].Arena := Arena;
        Inc(Work.Scan^.HitCount);
        if Work.Scan^.HitCount >= ReferenceHitCapacity then
          Exit(True);
      end;
      Inc(Address, 8);
    end;
    if Stop >= Limit then
      Break;
    Address := (SkipEnd + 7) and not QWord(7);
  end;
end;

{ A thread's kernel stack: what is live in it the stack scan read
  (Modules.GracePeriod); below its stack pointer are values left from
  calls that returned, not references. }
procedure SkipThreadStack(Thread: PThread; Context: Pointer);
begin
  if Thread^.ControlBlock.StackBase <> 0 then
    AddSkip(PScanWork(Context)^, Thread^.ControlBlock.StackBase, Thread^.ControlBlock.StackTop);
end;

procedure SkipProcessStacks(Process: PProcess; Context: Pointer);
begin
  if Process <> SystemProcess then
    VisitProcessThreads(Process, @SkipThreadStack, Context);
end;

procedure VisitBlock(Data: PByte; Bytes: QWord; Arena: LongInt; Context: Pointer);
var
  Work: PScanWork;
begin
  Work := PScanWork(Context);
  if (Work^.Scan^.HitCount >= ReferenceHitCapacity) or (Data = nil) or (Pointer(Data) = Work^.OwnSymbols) or (Pointer(Data) = Work^.OwnExports) then
    Exit;
  ScanRange(Work^, QWord(Data), QWord(Data) + Bytes, ReferenceInKernelHeap, Arena, Bytes);
end;

function ScanReferencesToModule(Slot: LongInt; constref Ranges: TModuleRanges; out Scan: TReferenceScan): Boolean;
var
  Work: ^TScanWork;
  First: QWord;
  Limit: QWord;
{$ifdef CPUX86_64}
  Stack: LongInt;
{$endif}
  Index: LongInt;
  Processor: PProcessor;
  Other: LongInt;
  SymbolsBytes: QWord;
  ExportsBytes: QWord;
begin
  ZeroMemory(@Scan, SizeOf(Scan));
  Result := False;
  { Large (the skip list): from the heap, itself skipped. }
  Work := AllocateKernelMemory(SizeOf(TScanWork));
  if Work = nil then
    Exit;
  Work^.Ranges := @Ranges;
  Work^.Scan := @Scan;
  Work^.SkipCount := 0;
  AddSkip(Work^, QWord(Work), QWord(Work) + SizeOf(TScanWork));
  ModuleTableBounds(First, Limit);
  AddSkip(Work^, First, Limit);
  ModuleAreaTableBounds(First, Limit);
  AddSkip(Work^, First, Limit);
  KernelHeapTablesBounds(First, Limit);
  AddSkip(Work^, First, Limit);
  KernelHeapWindowsStartBounds(First, Limit);
  AddSkip(Work^, First, Limit);
{$ifdef CPUX86_64}
  for Stack := 0 to 2 do
    if BootInterruptStackAt(Stack) <> nil then
      AddSkip(Work^, QWord(BootInterruptStackAt(Stack)), QWord(BootInterruptStackAt(Stack)) + InterruptStackSize);
{$endif}
  Index := 0;
  while LongWord(Index) < ProcessorTotal do
  begin
    Processor := ProcessorByIndex(LongWord(Index));
    if (Processor <> nil) and (Processor^.IdleThread <> nil) then
      AddSkip(Work^, Processor^.IdleThread^.StackBase, Processor^.IdleThread^.StackTop);
    { The profiler's last sample of the processor (where it was
      interrupted, its stack): old values, not references. }
    if Processor <> nil then
      AddSkip(Work^, QWord(@Processor^.InterruptedAddress),
        QWord(@Processor^.InterruptedStack) + SizeOf(Processor^.InterruptedStack));
    Inc(Index);
  end;
  { The caller's large block lists, if they are in the heap. }
  if Ranges.LargeFirst <> nil then
    AddSkip(Work^, QWord(Ranges.LargeFirst), QWord(Ranges.LargeFirst) + QWord(Ranges.LargeCount) * 8 + 8);
  if Ranges.LargeLimit <> nil then
    AddSkip(Work^, QWord(Ranges.LargeLimit), QWord(Ranges.LargeLimit) + QWord(Ranges.LargeCount) * 8 + 8);
  VisitProcessThreads(SystemProcess, @SkipThreadStack, Work);
  LockProcessRegistryShared;
  VisitRunningProcessesLocked(@SkipProcessStacks, Work);
  UnlockProcessRegistry;
  GetModuleOwnBlocks(Slot, Work^.OwnSymbols, Work^.OwnExports, SymbolsBytes, ExportsBytes);
  { Read page by page where they are large blocks of the kernel's: skipped
    as ranges. }
  if Work^.OwnSymbols <> nil then
    AddSkip(Work^, QWord(Work^.OwnSymbols), QWord(Work^.OwnSymbols) + SymbolsBytes);
  if Work^.OwnExports <> nil then
    AddSkip(Work^, QWord(Work^.OwnExports), QWord(Work^.OwnExports) + ExportsBytes);
  SortSkips(Work^);

  if not ScanRange(Work^, QWord(@KernelDataStart), QWord(@KernelImageEnd), ReferenceInKernelData, 0, 0) then
    VisitKernelHeapBlocks(Slot + 1, @VisitBlock, Work);
  Other := 0;
  while (Scan.HitCount < ReferenceHitCapacity) and (Other < LoadedModuleCount) do
  begin
    if (Other <> Slot) and GetModuleDataRegion(Other, First, Limit) then
      ScanRange(Work^, First, Limit, ReferenceInModule, Other, 0);
    Inc(Other);
  end;
  FreeKernelMemory(Work);
  Result := not Scan.Found;
end;

end.
