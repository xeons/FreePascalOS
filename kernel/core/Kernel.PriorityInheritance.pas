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
  Priority inheritance: locks whose owner the kernel knows.

  A thread that waits for a lock owned by a less important thread
  lends the owner its priority, so a busy thread of middling priority
  cannot keep the owner - and through it the more important waiter -
  off the processor. The kernel's mutexes (Kernel.Mutex) and user-mode
  locks that name their owner (Processes.AddressLocks) are such locks.

  An inheritance lock has an owner and its waiters. While it has
  waiters it is on its owner's list of contended locks
  (TThreadControlBlock.OwnedInheritanceLocks), and each waiter records
  the lock it waits for (BlockingInheritanceLock). A thread's inherited
  priority (InheritedPriority) is the highest priority of the waiters
  of all the locks on its list, recomputed whenever a waiter comes or
  goes, a lock changes hands, or a waiter's priority changes - so a
  thread holding several contended locks keeps what the remaining
  waiters are owed when it releases one, rather than dropping at the
  first. Its current priority never falls below the inherited one
  (Kernel.PriorityBoosts.PriorityFloor: a slice's decay, a fair-share
  penalty and the end of a starvation boost all stop there).

  Chains: when the owner itself waits for another lock, its new
  priority passes on to that lock's owner, and so on, at most
  MaximumInheritanceChainDepth steps (which also ends the walk around
  a cycle of threads deadlocked on each other).

  Everything here holds the dispatcher lock, like every wait queue.
}
unit Kernel.PriorityInheritance;

{$mode objfpc}

interface

uses
  Runtime.LinkedList,
  Kernel.Threads;

const
  MaximumInheritanceChainDepth = 8;

  { TInheritanceLock.Kind. }
  InheritanceLockKernelMutex = 0;
  InheritanceLockAddress = 1;

type
  PInheritanceLock = ^TInheritanceLock;
  TInheritanceLock = record
    { InheritanceLockKernelMutex or InheritanceLockAddress. }
    Kind: LongWord;
    Owner: PThreadControlBlock;
    { TInheritanceWaiter.Link, in the order they came. }
    Waiters: TListEntry;
    { On Owner^.OwnedInheritanceLocks while it has an owner and waiters. }
    OwnerLink: TListEntry;
    IsLinkedToOwner: Boolean;
  end;

  { A waiting thread's entry in a lock's waiters; lives on its stack
    for the wait. }
  PInheritanceWaiter = ^TInheritanceWaiter;
  TInheritanceWaiter = record
    Link: TListEntry;
    Thread: PThreadControlBlock;
  end;

procedure InitializeInheritanceLock(out Lock: TInheritanceLock; Kind: LongWord);
{ Sets up the inheritance fields of a new thread. }
procedure InitializeThreadInheritance(Thread: PThreadControlBlock);

{ All the rest: dispatcher lock held. }

{ Thread starts waiting for Lock (it blocks afterwards): Lock's owner,
  and the owners along the chain, inherit its priority. }
procedure AddInheritanceWaiterLocked(var Lock: TInheritanceLock; var Waiter: TInheritanceWaiter;
  Thread: PThreadControlBlock);
{ Waiter stops waiting (it got the lock, or its wait ended otherwise):
  what the owner inherits is recomputed. }
procedure RemoveInheritanceWaiterLocked(var Lock: TInheritanceLock; var Waiter: TInheritanceWaiter);
{ The first waiter, or the most important one (the first of the
  highest priority); nil for none. }
function FirstInheritanceWaiterLocked(var Lock: TInheritanceLock): PInheritanceWaiter;
function MostImportantInheritanceWaiterLocked(var Lock: TInheritanceLock): PInheritanceWaiter;
function InheritanceLockHasWaiters(var Lock: TInheritanceLock): Boolean;
{ The first contended lock of kind Kind Thread owns, or nil. }
function FirstOwnedInheritanceLockLocked(Thread: PThreadControlBlock; Kind: LongWord): PInheritanceLock;
{ Lock changes hands (NewOwner may be nil): the old owner keeps only
  what its other locks' waiters are owed, the new one inherits from
  the waiters that remain. }
procedure SetInheritanceLockOwnerLocked(var Lock: TInheritanceLock; NewOwner: PThreadControlBlock);
{ What Thread inherits is recomputed and its priority changed to
  match, passed along the chain of owners if it waits itself. }
procedure RecomputeInheritedPriorityLocked(Thread: PThreadControlBlock);
{ Passes Thread's (new) priority on to the owner of the lock it waits
  for, if any (its priority was changed: SetThreadPriority). }
procedure PropagateWaiterPriorityLocked(Thread: PThreadControlBlock);

implementation

uses
  Kernel.PriorityBoosts,
  Kernel.Scheduler;

function WaiterFromLink(Entry: PListEntry): PInheritanceWaiter;
begin
  Result := PInheritanceWaiter(ContainingRecord(Entry, FieldOffset(PInheritanceWaiter(nil)^.Link)));
end;

function LockFromOwnerLink(Entry: PListEntry): PInheritanceLock;
begin
  Result := PInheritanceLock(ContainingRecord(Entry, FieldOffset(PInheritanceLock(nil)^.OwnerLink)));
end;

procedure InitializeInheritanceLock(out Lock: TInheritanceLock; Kind: LongWord);
begin
  Lock.Kind := Kind;
  Lock.Owner := nil;
  InitializeListHead(Lock.Waiters);
  InitializeListHead(Lock.OwnerLink);
  Lock.IsLinkedToOwner := False;
end;

procedure InitializeThreadInheritance(Thread: PThreadControlBlock);
begin
  Thread^.InheritedPriority := 0;
  InitializeListHead(Thread^.OwnedInheritanceLocks);
  Thread^.BlockingInheritanceLock := nil;
end;

function InheritanceLockHasWaiters(var Lock: TInheritanceLock): Boolean;
begin
  Result := not ListIsEmpty(Lock.Waiters);
end;

function FirstOwnedInheritanceLockLocked(Thread: PThreadControlBlock; Kind: LongWord): PInheritanceLock;
var
  Entry: PListEntry;
begin
  Entry := Thread^.OwnedInheritanceLocks.Next;
  while Entry <> @Thread^.OwnedInheritanceLocks do
  begin
    Result := LockFromOwnerLink(Entry);
    if Result^.Kind = Kind then
      Exit;
    Entry := Entry^.Next;
  end;
  Result := nil;
end;

function HighestWaiterPriority(var Lock: TInheritanceLock): LongWord;
var
  Entry: PListEntry;
  Priority: LongWord;
begin
  Result := 0;
  Entry := Lock.Waiters.Next;
  while Entry <> @Lock.Waiters do
  begin
    Priority := WaiterFromLink(Entry)^.Thread^.Priority;
    if Priority > Result then
      Result := Priority;
    Entry := Entry^.Next;
  end;
end;

function InheritedPriorityOf(Thread: PThreadControlBlock): LongWord;
var
  Entry: PListEntry;
  Priority: LongWord;
begin
  Result := 0;
  Entry := Thread^.OwnedInheritanceLocks.Next;
  while Entry <> @Thread^.OwnedInheritanceLocks do
  begin
    Priority := HighestWaiterPriority(LockFromOwnerLink(Entry)^);
    if Priority > Result then
      Result := Priority;
    Entry := Entry^.Next;
  end;
end;

procedure LinkToOwner(var Lock: TInheritanceLock);
begin
  if (Lock.Owner = nil) or Lock.IsLinkedToOwner or ListIsEmpty(Lock.Waiters) then
    Exit;
  InsertAtTail(Lock.Owner^.OwnedInheritanceLocks, @Lock.OwnerLink);
  Lock.IsLinkedToOwner := True;
end;

procedure UnlinkFromOwner(var Lock: TInheritanceLock);
begin
  if not Lock.IsLinkedToOwner then
    Exit;
  RemoveListEntry(@Lock.OwnerLink);
  Lock.IsLinkedToOwner := False;
end;

procedure RecomputeInheritedPriorityLocked(Thread: PThreadControlBlock);
var
  Depth: Integer;
  OldInherited: LongWord;
  NewInherited: LongWord;
  Target: LongWord;
  Blocking: PInheritanceLock;
begin
  Depth := 0;
  while (Thread <> nil) and (Depth < MaximumInheritanceChainDepth) do
  begin
    OldInherited := Thread^.InheritedPriority;
    NewInherited := InheritedPriorityOf(Thread);
    Thread^.InheritedPriority := NewInherited;
    Target := PriorityAfterInheritanceChange(Thread^.BasePriority, Thread^.Priority,
      OldInherited, NewInherited);
    if Target > HighestThreadPriority then
      Target := HighestThreadPriority;
    { What the next owner inherits depends only on this one's priority. }
    if Target = Thread^.Priority then
      Exit;
    ChangeCurrentPriorityLocked(Thread, Target);
    Blocking := PInheritanceLock(Thread^.BlockingInheritanceLock);
    if Blocking = nil then
      Exit;
    Thread := Blocking^.Owner;
    Inc(Depth);
  end;
end;

procedure PropagateWaiterPriorityLocked(Thread: PThreadControlBlock);
var
  Blocking: PInheritanceLock;
begin
  Blocking := PInheritanceLock(Thread^.BlockingInheritanceLock);
  if Blocking <> nil then
    RecomputeInheritedPriorityLocked(Blocking^.Owner);
end;

procedure AddInheritanceWaiterLocked(var Lock: TInheritanceLock; var Waiter: TInheritanceWaiter;
  Thread: PThreadControlBlock);
begin
  Waiter.Thread := Thread;
  InsertAtTail(Lock.Waiters, @Waiter.Link);
  Thread^.BlockingInheritanceLock := @Lock;
  LinkToOwner(Lock);
  if Lock.Owner <> nil then
    RecomputeInheritedPriorityLocked(Lock.Owner);
end;

procedure RemoveInheritanceWaiterLocked(var Lock: TInheritanceLock; var Waiter: TInheritanceWaiter);
begin
  RemoveListEntry(@Waiter.Link);
  Waiter.Thread^.BlockingInheritanceLock := nil;
  if ListIsEmpty(Lock.Waiters) then
    UnlinkFromOwner(Lock);
  if Lock.Owner <> nil then
    RecomputeInheritedPriorityLocked(Lock.Owner);
end;

function FirstInheritanceWaiterLocked(var Lock: TInheritanceLock): PInheritanceWaiter;
begin
  if ListIsEmpty(Lock.Waiters) then
    Exit(nil);
  Result := WaiterFromLink(Lock.Waiters.Next);
end;

function MostImportantInheritanceWaiterLocked(var Lock: TInheritanceLock): PInheritanceWaiter;
var
  Entry: PListEntry;
  Candidate: PInheritanceWaiter;
begin
  Result := nil;
  Entry := Lock.Waiters.Next;
  while Entry <> @Lock.Waiters do
  begin
    Candidate := WaiterFromLink(Entry);
    if (Result = nil) or (Candidate^.Thread^.Priority > Result^.Thread^.Priority) then
      Result := Candidate;
    Entry := Entry^.Next;
  end;
end;

procedure SetInheritanceLockOwnerLocked(var Lock: TInheritanceLock; NewOwner: PThreadControlBlock);
var
  OldOwner: PThreadControlBlock;
begin
  OldOwner := Lock.Owner;
  if OldOwner = NewOwner then
    Exit;
  UnlinkFromOwner(Lock);
  Lock.Owner := NewOwner;
  LinkToOwner(Lock);
  if OldOwner <> nil then
    RecomputeInheritedPriorityLocked(OldOwner);
  if NewOwner <> nil then
    RecomputeInheritedPriorityLocked(NewOwner);
end;

end.
