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
  An i915 address space (GEM_VM_CREATE, or a context's own) and what is
  bound in it (docs/architecture/intel-graphics.md, "PPGTT"). Mesa chooses every buffer's GPU
  address itself (softpin); execbuffer binds each buffer of a job at its
  address the first time it appears there, unbinding whatever overlapped
  that range. A binding does not keep its buffer alive: each buffer keeps
  the list of address spaces it is bound in (TIntelBufferBindings, in its
  Intel record), and a buffer going is unbound from every one of them -
  its PPGTT entries pointed back at the scratch page - before its pages
  are freed. A job holds references to its buffers until it is done, so
  no running job loses a page; the next job's TLB invalidation drops what
  the engine may still have cached. An address space going drops its
  records from its buffers' lists.

  One mutex (BindingLock) guards both directions; an address space's own
  mutex is taken inside it. Bindings are kept sorted by address
  (Drivers.IntelBindingRanges). Passive level.
}
unit Drivers.IntelVmBindings;

{$mode objfpc}

interface

uses
  Kernel.Mutex,
  Graphics.Types,
  Drivers.IntelCacheRules,
  Drivers.IntelPpgtt;

type
  PIntelVm = ^TIntelVm;

  { Where a buffer is bound: in which address space, at which address. }
  TIntelBufferBinding = record
    Vm: PIntelVm;
    Start: QWord;
  end;
  PIntelBufferBinding = ^TIntelBufferBinding;

  { A buffer's bindings (in its Intel record). }
  TIntelBufferBindings = record
    Entries: PIntelBufferBinding;
    Count: LongWord;
    Capacity: LongWord;
  end;
  PIntelBufferBindings = ^TIntelBufferBindings;

  { Start and PageCount first: Drivers.IntelBindingRanges reads them. }
  TIntelBinding = record
    Start: QWord;
    PageCount: QWord;
    { The buffer (not referenced) and its list of bindings. }
    Buffer: PGraphicsBufferObject;
    Owner: PIntelBufferBindings;
    { The PAT index its entries have (the buffer's cache level when it
      was bound). }
    PatIndex: LongWord;
  end;
  PIntelBinding = ^TIntelBinding;

  TIntelVm = record
    Ppgtt: PIntelPpgtt;
    Lock: TMutex;
    References: Int64;
    Bindings: PIntelBinding;
    Count: LongWord;
    Capacity: LongWord;
  end;

{ Once, before any address space is made. }
procedure InitializeIntelVmBindings;
{ A new address space with one reference, entries as Platform has
  them; nil if memory is short. }
function CreateIntelVm(const Platform: TIntelCachePlatform): PIntelVm;
procedure ReferenceIntelVm(Vm: PIntelVm);
procedure DereferenceIntelVm(Vm: PIntelVm);
{ Binds Buffer (whose bindings list is BufferBindings) at Address (page
  aligned) with PAT index PatIndex unless it is bound there already with
  it (a cache level changed since: its entries are written again, as
  i915 rebinds a VMA after set_cache_level), unbinding what overlapped;
  False if a table or memory ran out. }
function BindIntelVmBuffer(Vm: PIntelVm; Buffer: PGraphicsBufferObject; BufferBindings: PIntelBufferBindings;
  Address: QWord; PatIndex: LongWord): Boolean;
{ Unbinds a buffer from every address space it is bound in (it is going). }
procedure UnbindIntelBuffer(BufferBindings: PIntelBufferBindings);

implementation

uses
  Runtime.Atomic,
  Runtime.Memory,
  Memory.KernelHeap,
  Drivers.IntelBindingRanges;

const
  InitialCapacity = 64;
  InitialBufferCapacity = 2;

var
  BindingLock: TMutex;

procedure InitializeIntelVmBindings;
begin
  InitializeMutex(BindingLock);
end;

function CreateIntelVm(const Platform: TIntelCachePlatform): PIntelVm;
begin
  Result := AllocateZeroedKernelMemory(SizeOf(TIntelVm));
  if Result = nil then
    Exit;
  Result^.Ppgtt := CreatePpgtt(Platform);
  if Result^.Ppgtt = nil then
  begin
    FreeKernelMemory(Result);
    Exit(nil);
  end;
  InitializeMutex(Result^.Lock);
  Result^.References := 1;
end;

procedure ReferenceIntelVm(Vm: PIntelVm);
begin
  AtomicIncrement(Vm^.References);
end;

{ --- A buffer's list (BindingLock held) --------------------------------------- }

function AddBufferRecord(Bindings: PIntelBufferBindings; Vm: PIntelVm; Start: QWord): Boolean;
var
  Capacity: LongWord;
  Entries: PIntelBufferBinding;
begin
  if Bindings^.Count = Bindings^.Capacity then
  begin
    Capacity := Bindings^.Capacity * 2;
    if Capacity = 0 then
      Capacity := InitialBufferCapacity;
    Entries := AllocateKernelMemory(QWord(Capacity) * SizeOf(TIntelBufferBinding));
    if Entries = nil then
      Exit(False);
    if Bindings^.Count > 0 then
      CopyMemory(Entries, Bindings^.Entries, QWord(Bindings^.Count) * SizeOf(TIntelBufferBinding));
    if Bindings^.Entries <> nil then
      FreeKernelMemory(Bindings^.Entries);
    Bindings^.Entries := Entries;
    Bindings^.Capacity := Capacity;
  end;
  Bindings^.Entries[Bindings^.Count].Vm := Vm;
  Bindings^.Entries[Bindings^.Count].Start := Start;
  Inc(Bindings^.Count);
  Result := True;
end;

procedure RemoveBufferRecord(Bindings: PIntelBufferBindings; Vm: PIntelVm; Start: QWord);
var
  Index: LongWord;
begin
  for Index := 1 to Bindings^.Count do
    if (Bindings^.Entries[Index - 1].Vm = Vm) and (Bindings^.Entries[Index - 1].Start = Start) then
    begin
      Bindings^.Entries[Index - 1] := Bindings^.Entries[Bindings^.Count - 1];
      Dec(Bindings^.Count);
      Exit;
    end;
end;

{ --- An address space's bindings (BindingLock and the space's lock held) ------ }

{ Removes Count bindings from First: their PPGTT entries back to scratch,
  their records out of their buffers' lists. }
procedure RemoveBindings(Vm: PIntelVm; First, Count: LongWord);
var
  Index: Integer;
  Binding: PIntelBinding;
begin
  if Count = 0 then
    Exit;
  for Index := First to First + Count - 1 do
  begin
    Binding := @Vm^.Bindings[Index];
    UnmapPpgttPages(Vm^.Ppgtt, Binding^.Start, Binding^.PageCount);
    RemoveBufferRecord(Binding^.Owner, Vm, Binding^.Start);
  end;
  if First + Count < Vm^.Count then
    MoveMemory(@Vm^.Bindings[First], @Vm^.Bindings[First + Count],
      QWord(Vm^.Count - First - Count) * SizeOf(TIntelBinding));
  Dec(Vm^.Count, Count);
end;

function Grow(Vm: PIntelVm): Boolean;
var
  Capacity: LongWord;
  Bindings: PIntelBinding;
begin
  Capacity := Vm^.Capacity * 2;
  if Capacity = 0 then
    Capacity := InitialCapacity;
  Bindings := AllocateKernelMemory(QWord(Capacity) * SizeOf(TIntelBinding));
  if Bindings = nil then
    Exit(False);
  if Vm^.Count > 0 then
    CopyMemory(Bindings, Vm^.Bindings, QWord(Vm^.Count) * SizeOf(TIntelBinding));
  if Vm^.Bindings <> nil then
    FreeKernelMemory(Vm^.Bindings);
  Vm^.Bindings := Bindings;
  Vm^.Capacity := Capacity;
  Result := True;
end;

procedure DereferenceIntelVm(Vm: PIntelVm);
var
  Index: LongWord;
begin
  if (Vm = nil) or (AtomicDecrement(Vm^.References) <> 0) then
    Exit;
  AcquireMutex(BindingLock);
  for Index := 1 to Vm^.Count do
    RemoveBufferRecord(Vm^.Bindings[Index - 1].Owner, Vm, Vm^.Bindings[Index - 1].Start);
  ReleaseMutex(BindingLock);
  if Vm^.Bindings <> nil then
    FreeKernelMemory(Vm^.Bindings);
  DereferencePpgtt(Vm^.Ppgtt);
  FreeKernelMemory(Vm);
end;

function BindIntelVmBuffer(Vm: PIntelVm; Buffer: PGraphicsBufferObject; BufferBindings: PIntelBufferBindings;
  Address: QWord; PatIndex: LongWord): Boolean;
var
  Index: LongWord;
  Found: Boolean;
  OverlapFirst: LongWord;
  OverlapCount: LongWord;
  Binding: PIntelBinding;
begin
  AcquireMutex(BindingLock);
  AcquireMutex(Vm^.Lock);
  Index := SearchBindingRange(PBindingRange(Vm^.Bindings), Vm^.Count, SizeOf(TIntelBinding), Address, Found);
  if Found and (Vm^.Bindings[Index].Buffer = Buffer) and (Vm^.Bindings[Index].PageCount = Buffer^.PageCount) then
  begin
    Result := True;
    if Vm^.Bindings[Index].PatIndex <> PatIndex then
    begin
      { Every page is mapped already: no table is made. }
      Result := MapPpgttPages(Vm^.Ppgtt, Address, Buffer^.Pages, Buffer^.PageCount, PatIndex, False);
      if Result then
        Vm^.Bindings[Index].PatIndex := PatIndex;
    end;
    ReleaseMutex(Vm^.Lock);
    ReleaseMutex(BindingLock);
    Exit;
  end;
  FindOverlappingRanges(PBindingRange(Vm^.Bindings), Vm^.Count, SizeOf(TIntelBinding), Address, Buffer^.PageCount,
    OverlapFirst, OverlapCount);
  RemoveBindings(Vm, OverlapFirst, OverlapCount);
  Result := ((Vm^.Count < Vm^.Capacity) or Grow(Vm)) and
    AddBufferRecord(BufferBindings, Vm, Address);
  if Result then
  begin
    Result := MapPpgttPages(Vm^.Ppgtt, Address, Buffer^.Pages, Buffer^.PageCount, PatIndex, False);
    if not Result then
    begin
      { What did get mapped points back at scratch. }
      UnmapPpgttPages(Vm^.Ppgtt, Address, Buffer^.PageCount);
      RemoveBufferRecord(BufferBindings, Vm, Address);
    end;
  end;
  if Result then
  begin
    Index := SearchBindingRange(PBindingRange(Vm^.Bindings), Vm^.Count, SizeOf(TIntelBinding), Address, Found);
    if Index < Vm^.Count then
      MoveMemory(@Vm^.Bindings[Index + 1], @Vm^.Bindings[Index], QWord(Vm^.Count - Index) * SizeOf(TIntelBinding));
    Inc(Vm^.Count);
    Binding := @Vm^.Bindings[Index];
    Binding^.Start := Address;
    Binding^.PageCount := Buffer^.PageCount;
    Binding^.Buffer := Buffer;
    Binding^.Owner := BufferBindings;
    Binding^.PatIndex := PatIndex;
  end;
  ReleaseMutex(Vm^.Lock);
  ReleaseMutex(BindingLock);
end;

procedure UnbindIntelBuffer(BufferBindings: PIntelBufferBindings);
var
  Vm: PIntelVm;
  Start: QWord;
  Index: LongWord;
  Found: Boolean;
begin
  AcquireMutex(BindingLock);
  while BufferBindings^.Count > 0 do
  begin
    Vm := BufferBindings^.Entries[BufferBindings^.Count - 1].Vm;
    Start := BufferBindings^.Entries[BufferBindings^.Count - 1].Start;
    AcquireMutex(Vm^.Lock);
    Index := SearchBindingRange(PBindingRange(Vm^.Bindings), Vm^.Count, SizeOf(TIntelBinding), Start, Found);
    if Found and (Vm^.Bindings[Index].Owner = BufferBindings) then
      { Takes the record out of the buffer's list too. }
      RemoveBindings(Vm, Index, 1)
    else
      RemoveBufferRecord(BufferBindings, Vm, Start);
    ReleaseMutex(Vm^.Lock);
  end;
  if BufferBindings^.Entries <> nil then
    FreeKernelMemory(BufferBindings^.Entries);
  BufferBindings^.Entries := nil;
  BufferBindings^.Capacity := 0;
  ReleaseMutex(BindingLock);
end;

end.
