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
  A memory manager for the fuzzers that puts every block of GuardSize
  bytes or more at the end of its own pages, followed by a page that
  cannot be touched: a parser reading or writing past the end of a
  buffer through a pointer (which range checks do not see) by more than
  a few bytes faults at once, and the runtime turns the fault into an
  access violation.

  Freed blocks are not given back at once: their pages are made
  untouchable and kept (up to QuarantineBytes), so using a buffer after
  freeing it faults too. Smaller blocks go to the runtime's own heap.
  The fuzzers are single-threaded; a spin lock keeps the tables right
  if a library starts a thread anyway.

  Must be the first unit of the program, so nothing is allocated from
  the runtime's heap and freed here (FreeMem looks blocks up in its own
  table and hands the rest back to the runtime's manager anyway).
}
unit Fuzz.GuardedHeap;

{$mode objfpc}
{$H+}
{$Q-}
{$R-}

interface

const
  GuardSize = 128;

{ Bytes in guarded blocks now in use (the runtime's heap reports the rest). }
function GuardedBytesInUse: PtrUInt;

implementation

uses
  BaseUnix, SysUtils;

const
  PageSize = 4096;
  TableBits = 20;
  TableSize = 1 shl TableBits;
  QuarantineBytes = 768 shl 20;
  QuarantineSlots = 16384;

type
  TGuardedBlock = record
    Block: Pointer;
    Base: Pointer;
    MapSize: PtrUInt;
    Size: PtrUInt;
  end;

var
  RuntimeManager: TMemoryManager;
  Blocks: array[0..TableSize - 1] of TGuardedBlock;
  BlockCount: PtrUInt;
  InUse: PtrUInt;
  Quarantine: array[0..QuarantineSlots - 1] of TGuardedBlock;
  QuarantineHead, QuarantineCount: LongInt;
  QuarantineTotal: PtrUInt;
  Lock: LongInt;

procedure Acquire;
begin
  while InterlockedExchange(Lock, 1) <> 0 do
    ;
end;

procedure Release;
begin
  InterlockedExchange(Lock, 0);
end;

function SlotOf(P: Pointer): PtrUInt; inline;
begin
  Result := ((PtrUInt(P) shr 4) * PtrUInt($9E3779B97F4A7C15)) shr (64 - TableBits);
end;

{ The table slot holding P, or -1. }
function FindBlock(P: Pointer): PtrInt;
var
  Slot: PtrUInt;
begin
  Slot := SlotOf(P);
  while Blocks[Slot].Block <> nil do
  begin
    if Blocks[Slot].Block = P then
      Exit(PtrInt(Slot));
    Slot := (Slot + 1) and (TableSize - 1);
  end;
  Result := -1;
end;

procedure InsertBlock(const Entry: TGuardedBlock);
var
  Slot: PtrUInt;
begin
  if BlockCount >= TableSize div 2 then
  begin
    WriteLn(StdErr, 'guarded heap: too many blocks');
    Halt(3);
  end;
  Slot := SlotOf(Entry.Block);
  while Blocks[Slot].Block <> nil do
    Slot := (Slot + 1) and (TableSize - 1);
  Blocks[Slot] := Entry;
  Inc(BlockCount);
end;

{ Linear probing: removing an entry moves the ones after it back. }
procedure RemoveSlot(Slot: PtrUInt);
var
  Next, Home: PtrUInt;
begin
  Blocks[Slot].Block := nil;
  Dec(BlockCount);
  Next := (Slot + 1) and (TableSize - 1);
  while Blocks[Next].Block <> nil do
  begin
    Home := SlotOf(Blocks[Next].Block);
    if ((Next - Home) and (TableSize - 1)) >= ((Next - Slot) and (TableSize - 1)) then
    begin
      Blocks[Slot] := Blocks[Next];
      Blocks[Next].Block := nil;
      Slot := Next;
    end;
    Next := (Next + 1) and (TableSize - 1);
  end;
end;

function GuardedGet(Size: PtrUInt): Pointer;
var
  Rounded, DataPages, MapSize: PtrUInt;
  Base: Pointer;
  Entry: TGuardedBlock;
begin
  { At least 8 bytes of slack: the compiler reads a byte near the end of
    an array with a 4- or 8-byte load, which is harmless and must not
    fault. }
  Rounded := (Size + 8 + 15) and not PtrUInt(15);
  if Rounded = 0 then
    Rounded := 16;
  DataPages := (Rounded + PageSize - 1) div PageSize;
  MapSize := (DataPages + 1) * PageSize;
  Base := Fpmmap(nil, MapSize, PROT_READ or PROT_WRITE, MAP_PRIVATE or MAP_ANONYMOUS, -1, 0);
  if (Base = MAP_FAILED) or (Base = nil) then
    Exit(nil);
  Fpmprotect(PByte(Base) + DataPages * PageSize, PageSize, PROT_NONE);
  Entry.Base := Base;
  Entry.MapSize := MapSize;
  Entry.Size := Size;
  Entry.Block := PByte(Base) + DataPages * PageSize - Rounded;
  InsertBlock(Entry);
  Inc(InUse, Size);
  Result := Entry.Block;
end;

procedure QuarantineBlock(const Entry: TGuardedBlock);
var
  Oldest: LongInt;
begin
  { Untouchable and its memory dropped, but the addresses stay taken. }
  Fpmmap(Entry.Base, Entry.MapSize, PROT_NONE, MAP_PRIVATE or MAP_ANONYMOUS or MAP_FIXED, -1, 0);
  while (QuarantineCount > 0) and
    ((QuarantineCount >= QuarantineSlots) or (QuarantineTotal + Entry.MapSize > QuarantineBytes)) do
  begin
    Oldest := (QuarantineHead - QuarantineCount + QuarantineSlots) mod QuarantineSlots;
    Fpmunmap(Quarantine[Oldest].Base, Quarantine[Oldest].MapSize);
    Dec(QuarantineTotal, Quarantine[Oldest].MapSize);
    Dec(QuarantineCount);
  end;
  Quarantine[QuarantineHead] := Entry;
  QuarantineHead := (QuarantineHead + 1) mod QuarantineSlots;
  Inc(QuarantineCount);
  Inc(QuarantineTotal, Entry.MapSize);
end;

function HeapGetMem(Size: PtrUInt): Pointer;
begin
  if Size < GuardSize then
    Exit(RuntimeManager.GetMem(Size));
  Acquire;
  Result := GuardedGet(Size);
  Release;
  if Result = nil then
    raise EOutOfMemory.Create('guarded heap: no memory');
end;

function HeapFreeMem(P: Pointer): PtrUInt;
var
  Slot: PtrInt;
  Entry: TGuardedBlock;
begin
  if P = nil then
    Exit(0);
  Acquire;
  Slot := FindBlock(P);
  if Slot < 0 then
  begin
    Release;
    Exit(RuntimeManager.FreeMem(P));
  end;
  Entry := Blocks[Slot];
  RemoveSlot(Slot);
  Dec(InUse, Entry.Size);
  QuarantineBlock(Entry);
  Release;
  Result := Entry.Size;
end;

function HeapFreeMemSize(P: Pointer; Size: PtrUInt): PtrUInt;
begin
  Result := HeapFreeMem(P);
end;

function HeapAllocMem(Size: PtrUInt): Pointer;
begin
  Result := HeapGetMem(Size);
  if Result <> nil then
    FillChar(Result^, Size, 0);
end;

function HeapMemSize(P: Pointer): PtrUInt;
var
  Slot: PtrInt;
begin
  Acquire;
  Slot := FindBlock(P);
  if Slot >= 0 then
    Result := Blocks[Slot].Size;
  Release;
  if Slot < 0 then
    Result := RuntimeManager.MemSize(P);
end;

function HeapReAllocMem(var P: Pointer; Size: PtrUInt): Pointer;
var
  OldSize: PtrUInt;
  Slot: PtrInt;
  Moved: Pointer;
begin
  if P = nil then
  begin
    P := HeapGetMem(Size);
    Exit(P);
  end;
  if Size = 0 then
  begin
    HeapFreeMem(P);
    P := nil;
    Exit(nil);
  end;
  Acquire;
  Slot := FindBlock(P);
  Release;
  if (Slot < 0) and (Size < GuardSize) then
    Exit(RuntimeManager.ReAllocMem(P, Size));
  if Slot >= 0 then
    OldSize := Blocks[Slot].Size
  else
    OldSize := RuntimeManager.MemSize(P);
  Moved := HeapGetMem(Size);
  if Moved = nil then
    Exit(nil);
  if OldSize < Size then
    Move(P^, Moved^, OldSize)
  else
    Move(P^, Moved^, Size);
  HeapFreeMem(P);
  P := Moved;
  Result := Moved;
end;

function GuardedBytesInUse: PtrUInt;
begin
  Result := InUse;
end;

var
  GuardedManager: TMemoryManager;

initialization
  GetMemoryManager(RuntimeManager);
  GuardedManager := RuntimeManager;
  GuardedManager.GetMem := @HeapGetMem;
  GuardedManager.FreeMem := @HeapFreeMem;
  GuardedManager.FreeMemSize := @HeapFreeMemSize;
  GuardedManager.AllocMem := @HeapAllocMem;
  GuardedManager.ReAllocMem := @HeapReAllocMem;
  GuardedManager.MemSize := @HeapMemSize;
  SetMemoryManager(GuardedManager);
end.
