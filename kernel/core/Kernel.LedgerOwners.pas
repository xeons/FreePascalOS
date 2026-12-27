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
  Who owns what the kernel hands out (docs/architecture/resource-ledger.md):
  the resource ledger's owners, for the parts of the kernel below the
  device manager (the heap, threads, timers, deferred calls, interrupt
  vectors).

  An owner is a number: a device node's identifier (1 the root, at
  most LedgerOwnerLimit), 0 the kernel itself. Each thread has a
  current owner (TThreadControlBlock.LedgerOwner): the device manager
  sets it to the node it starts while the driver's start runs
  (EnterLedgerOwner, LeaveLedgerOwner), a thread created then inherits
  it (a driver's worker belongs to the device), and a deferred call
  runs with the owner it was initialized under, so what the routine
  takes is the device's too. What a thread takes is recorded against
  its current owner.

  Per owner this unit keeps two flags readable at any level: removed
  (the node is gone; set by the device manager) and checked (its driver
  is in checking mode, driver.check=), and a counter of uses after
  removal found where nothing may be logged (queueing a deferred call
  or setting a timer from an interrupt handler): the ledger's thread
  reports them later.
}
unit Kernel.LedgerOwners;

{$mode objfpc}

interface

const
  LedgerOwnerKernel = 0;
  { A device node's identifier is at most this (Io.DeviceNodes'
    list). }
  LedgerOwnerLimit = 4096;

type
  TLedgerOwner = LongWord;

{ From here on (the scheduler runs) the current thread's owner is read;
  before, everything is the kernel's. }
procedure StartLedgerOwners;
function CurrentLedgerOwner: TLedgerOwner;
{ Makes Owner the current thread's; the owner before, for
  LeaveLedgerOwner. }
function EnterLedgerOwner(Owner: TLedgerOwner): TLedgerOwner;
procedure LeaveLedgerOwner(Previous: TLedgerOwner);

procedure MarkLedgerOwnerRemoved(Owner: TLedgerOwner);
{ A driver starts on Owner's node again (after an unbind or a rebind):
  no longer removed. }
procedure ClearLedgerOwnerRemoved(Owner: TLedgerOwner);
function LedgerOwnerIsRemoved(Owner: TLedgerOwner): Boolean;
procedure MarkLedgerOwnerChecked(Owner: TLedgerOwner);
function LedgerOwnerIsChecked(Owner: TLedgerOwner): Boolean;

{ Counts a use of Owner's after its removal found at a level where it
  cannot be reported (any level, interrupt handlers too): Where is the
  code address. }
procedure NoteLateLedgerUse(Owner: TLedgerOwner; Where: QWord);
{ The uses counted since the last call, and the last one's address. }
function TakeLateLedgerUses(Owner: TLedgerOwner; out Where: QWord): LongInt;
{ Raised by NoteLateLedgerUse: the ledger's thread looks when it moved. }
function LateLedgerUseGeneration: Int64;

implementation

uses
  Runtime.Atomic,
  Kernel.Threads,
  Kernel.Arch.ProcessorBlock;

const
  OwnerRemoved = 1;
  OwnerChecked = 2;

var
  Started: Boolean = False;
  Flags: array[0..LedgerOwnerLimit] of Byte;
  LateUses: array[0..LedgerOwnerLimit] of Int64;
  LateWhere: array[0..LedgerOwnerLimit] of QWord;
  LateGeneration: Int64 = 0;

procedure StartLedgerOwners;
begin
  Started := True;
end;

function CurrentLedgerOwner: TLedgerOwner;
var
  Thread: PThreadControlBlock;
begin
  if not Started then
    Exit(LedgerOwnerKernel);
  Thread := PThreadControlBlock(ArchCurrentThreadBlock);
  if Thread = nil then
    Exit(LedgerOwnerKernel);
  Result := Thread^.LedgerOwner;
end;

function EnterLedgerOwner(Owner: TLedgerOwner): TLedgerOwner;
var
  Thread: PThreadControlBlock;
begin
  Result := LedgerOwnerKernel;
  if not Started then
    Exit;
  Thread := PThreadControlBlock(ArchCurrentThreadBlock);
  if Thread = nil then
    Exit;
  Result := Thread^.LedgerOwner;
  if Owner > LedgerOwnerLimit then
    Owner := LedgerOwnerKernel;
  Thread^.LedgerOwner := Owner;
end;

procedure LeaveLedgerOwner(Previous: TLedgerOwner);
var
  Thread: PThreadControlBlock;
begin
  if not Started then
    Exit;
  Thread := PThreadControlBlock(ArchCurrentThreadBlock);
  if Thread <> nil then
    Thread^.LedgerOwner := Previous;
end;

procedure MarkLedgerOwnerRemoved(Owner: TLedgerOwner);
begin
  if (Owner <> LedgerOwnerKernel) and (Owner <= LedgerOwnerLimit) then
    Flags[Owner] := Flags[Owner] or OwnerRemoved;
end;

procedure ClearLedgerOwnerRemoved(Owner: TLedgerOwner);
begin
  if (Owner <> LedgerOwnerKernel) and (Owner <= LedgerOwnerLimit) then
    Flags[Owner] := Flags[Owner] and not OwnerRemoved;
end;

function LedgerOwnerIsRemoved(Owner: TLedgerOwner): Boolean;
begin
  Result := (Owner <> LedgerOwnerKernel) and (Owner <= LedgerOwnerLimit) and
    ((Flags[Owner] and OwnerRemoved) <> 0);
end;

procedure MarkLedgerOwnerChecked(Owner: TLedgerOwner);
begin
  if (Owner <> LedgerOwnerKernel) and (Owner <= LedgerOwnerLimit) then
    Flags[Owner] := Flags[Owner] or OwnerChecked;
end;

function LedgerOwnerIsChecked(Owner: TLedgerOwner): Boolean;
begin
  Result := (Owner <> LedgerOwnerKernel) and (Owner <= LedgerOwnerLimit) and
    ((Flags[Owner] and OwnerChecked) <> 0);
end;

procedure NoteLateLedgerUse(Owner: TLedgerOwner; Where: QWord);
begin
  if (Owner = LedgerOwnerKernel) or (Owner > LedgerOwnerLimit) then
    Exit;
  LateWhere[Owner] := Where;
  AtomicIncrement(LateUses[Owner]);
  AtomicIncrement(LateGeneration);
end;

function TakeLateLedgerUses(Owner: TLedgerOwner; out Where: QWord): LongInt;
begin
  Where := 0;
  if (Owner = LedgerOwnerKernel) or (Owner > LedgerOwnerLimit) then
    Exit(0);
  Where := LateWhere[Owner];
  Result := LongInt(AtomicExchange(PtrUInt(LateUses[Owner]), 0));
end;

function LateLedgerUseGeneration: Int64;
begin
  Result := LateGeneration;
end;

end.
