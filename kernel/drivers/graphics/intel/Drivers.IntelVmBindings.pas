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
  bound in it (docs/Graphics.md, "PPGTT"). Mesa chooses every buffer's GPU
  address itself (softpin); execbuffer binds each buffer of a job at its
  address the first time it appears there. A binding holds a reference
  to its buffer, so the pages the PPGTT points at stay the buffer's until
  another buffer is bound at that address or the address space goes;
  bindings are kept sorted by address. Passive level (the address
  space's mutex).
}
unit Drivers.IntelVmBindings;

{$mode objfpc}

interface

uses
  Kernel.Mutex,
  Graphics.Types,
  Drivers.IntelPpgtt;

type
  TIntelBinding = record
    Start: QWord;
    PageCount: QWord;
    Buffer: PGraphicsBufferObject;
  end;
  PIntelBinding = ^TIntelBinding;

  PIntelVm = ^TIntelVm;
  TIntelVm = record
    Ppgtt: PIntelPpgtt;
    Lock: TMutex;
    References: Int64;
    Bindings: PIntelBinding;
    Count: LongWord;
    Capacity: LongWord;
  end;

{ A new address space with one reference; nil if memory is short. }
function CreateIntelVm: PIntelVm;
procedure ReferenceIntelVm(Vm: PIntelVm);
procedure DereferenceIntelVm(Vm: PIntelVm);
{ Binds Buffer at Address (page aligned) unless it is bound there
  already; False if a table or memory ran out. }
function BindIntelVmBuffer(Vm: PIntelVm; Buffer: PGraphicsBufferObject; Address: QWord): Boolean;

implementation

uses
  Runtime.Atomic,
  Runtime.Memory,
  Memory.KernelHeap,
  Graphics.BufferObjects,
  Drivers.IntelGttEntries;

const
  InitialCapacity = 64;

function CreateIntelVm: PIntelVm;
begin
  Result := AllocateZeroedKernelMemory(SizeOf(TIntelVm));
  if Result = nil then
    Exit;
  Result^.Ppgtt := CreatePpgtt;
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

procedure DereferenceIntelVm(Vm: PIntelVm);
var
  Index: LongWord;
begin
  if (Vm = nil) or (AtomicDecrement(Vm^.References) <> 0) then
    Exit;
  for Index := 1 to Vm^.Count do
    DereferenceBufferObject(Vm^.Bindings[Index - 1].Buffer);
  if Vm^.Bindings <> nil then
    FreeKernelMemory(Vm^.Bindings);
  DereferencePpgtt(Vm^.Ppgtt);
  FreeKernelMemory(Vm);
end;

{ The index of the binding at Start, or where it would go. }
function Search(Vm: PIntelVm; Start: QWord; out Found: Boolean): LongWord;
var
  Low: LongWord;
  High: LongWord;
  Middle: LongWord;
begin
  Low := 0;
  High := Vm^.Count;
  while Low < High do
  begin
    Middle := (Low + High) div 2;
    if Vm^.Bindings[Middle].Start < Start then
      Low := Middle + 1
    else
      High := Middle;
  end;
  Found := (Low < Vm^.Count) and (Vm^.Bindings[Low].Start = Start);
  Result := Low;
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

function BindIntelVmBuffer(Vm: PIntelVm; Buffer: PGraphicsBufferObject; Address: QWord): Boolean;
var
  Index: LongWord;
  Found: Boolean;
  Binding: PIntelBinding;
begin
  AcquireMutex(Vm^.Lock);
  Index := Search(Vm, Address, Found);
  if Found and (Vm^.Bindings[Index].Buffer = Buffer) then
  begin
    ReleaseMutex(Vm^.Lock);
    Exit(True);
  end;
  Result := MapPpgttPages(Vm^.Ppgtt, Address, Buffer^.Pages, Buffer^.PageCount, IntelPatWriteBack, False);
  if Result then
  begin
    ReferenceBufferObject(Buffer);
    if Found then
    begin
      Binding := @Vm^.Bindings[Index];
      DereferenceBufferObject(Binding^.Buffer);
    end
    else
    begin
      if (Vm^.Count = Vm^.Capacity) and not Grow(Vm) then
      begin
        DereferenceBufferObject(Buffer);
        ReleaseMutex(Vm^.Lock);
        Exit(False);
      end;
      if Index < Vm^.Count then
        MoveMemory(@Vm^.Bindings[Index + 1], @Vm^.Bindings[Index], QWord(Vm^.Count - Index) * SizeOf(TIntelBinding));
      Inc(Vm^.Count);
      Binding := @Vm^.Bindings[Index];
    end;
    Binding^.Start := Address;
    Binding^.PageCount := Buffer^.PageCount;
    Binding^.Buffer := Buffer;
  end;
  ReleaseMutex(Vm^.Lock);
end;

end.
