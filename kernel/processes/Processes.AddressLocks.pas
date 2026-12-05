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
  Priority-inheriting user locks: the kernel half of user-mode locks
  whose word names their owner (CallLockAddress, CallUnlockAddress).

  The word is 0 when free, else the owner's thread id
  (AddressLockOwnerMask) with AddressLockWaiters set while threads wait
  here. User mode takes and gives up an uncontended lock with one
  compare and exchange; the kernel is asked only when that fails. As
  the kernel knows the owner from the word, a waiter lends it its
  priority (Kernel.PriorityInheritance) - which plain address waits
  (Processes.AddressWait), whose words mean nothing to the kernel,
  cannot.

  A contended lock has a record here (TAddressLock), keyed by address
  space and address, made by its first waiter and freed when its last
  waiter leaves: its inheritance lock (owner and waiters) and nothing
  else.

  Locks, in this order:
    1. RecordLock: the records, and every change of a lock word made
       here, so the waiters and the word agree: waiters are added and
       removed, and locks handed over, only under it.
    2. The address space's lock, taken and released inside each
       exchange of a word (CompareExchangeInAddressSpace).
    3. The process's thread list lock, to find an owner by its id.
    4. The dispatcher lock: the inheritance locks, the waits.
  A word is made ready for writing (paged in, its own copy) at passive
  level before RecordLock is taken; if it went again meanwhile, the
  attempt starts over.

  Handing over: the unlocker picks the most important waiter, writes
  its id into the word (with AddressLockWaiters if others remain), makes
  it the owner of the inheritance lock and wakes it if it still waits.
  A waiter whose wait ended meanwhile (timeout, alert: woken, but not
  yet off the waiters) and that was picked owns the lock all the same:
  it sees Granted and reports success.

  A thread that ends gives its locks to their waiters, with
  AddressLockOwnerDied set (ReleaseAddressLocksOfThread); a lock naming
  a thread that no longer runs in the process is taken over the same
  way (the forked child of a process whose other thread held it, say),
  and may be given up by a thread of the process that does not own it.
}
unit Processes.AddressLocks;

{$mode objfpc}

interface

uses
  Kernel.Threads,
  Processes.Process,
  Processes.Thread;

{ CallLockAddress for the current thread of Process. }
function LockAddress(Process: PProcess; Address: QWord; TimeoutMilliseconds: QWord): LongInt;
{ CallUnlockAddress. }
function UnlockAddress(Process: PProcess; Address: QWord): LongInt;
{ Thread (the current one, still in its address space) ends: every lock
  it owns goes to its waiters, and a lock naming it is taken over from
  now on. }
procedure ReleaseAddressLocksOfThread(Thread: PThread);

procedure InitializeAddressLocks;

implementation

uses
  Runtime.LinkedList,
  Abi.SystemCalls,
  Memory.KernelHeap,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.Scheduler,
  Kernel.PriorityInheritance,
  Processes.AddressSpace;

type
  PAddressLock = ^TAddressLock;
  TAddressLock = record
    Link: TListEntry;
    Space: PAddressSpace;
    Address: QWord;
    Inheritance: TInheritanceLock;
  end;

  TAddressLockWaiter = record
    Inheritance: TInheritanceWaiter;
    { Dispatcher lock: it was handed the lock. }
    Granted: Boolean;
  end;
  PAddressLockWaiter = ^TAddressLockWaiter;

const
  { Starts over of one call (a word changing under it, its page going)
    before it gives up: far more than any real contention causes. }
  AttemptLimit = 10000;

var
  RecordLock: TSpinLock;
  Records: TListEntry;

procedure InitializeAddressLocks;
begin
  InitializeSpinLock(RecordLock);
  InitializeListHead(Records);
end;

function RecordFromLink(Entry: PListEntry): PAddressLock;
begin
  Result := PAddressLock(ContainingRecord(Entry, FieldOffset(PAddressLock(nil)^.Link)));
end;

function RecordFromInheritance(Lock: PInheritanceLock): PAddressLock;
begin
  Result := PAddressLock(PtrUInt(Lock) - FieldOffset(PAddressLock(nil)^.Inheritance));
end;

{ The waiter is the first field. }
function WaiterFromInheritance(Waiter: PInheritanceWaiter): PAddressLockWaiter;
begin
  Result := PAddressLockWaiter(Waiter);
end;

{ RecordLock held. }
function FindRecordLocked(Space: PAddressSpace; Address: QWord): PAddressLock;
var
  Entry: PListEntry;
begin
  Entry := Records.Next;
  while Entry <> @Records do
  begin
    Result := RecordFromLink(Entry);
    if (Result^.Space = Space) and (Result^.Address = Address) then
      Exit;
    Entry := Entry^.Next;
  end;
  Result := nil;
end;

type
  TOwnerSearch = record
    ThreadId: QWord;
    Found: PThread;
  end;
  POwnerSearch = ^TOwnerSearch;

procedure MatchThreadId(Thread: PThread; Context: Pointer);
var
  Search: POwnerSearch;
begin
  Search := POwnerSearch(Context);
  if (Thread^.ControlBlock.ThreadId = Search^.ThreadId) and Thread^.IsUserThread and
     not Thread^.AddressLocksReleased then
    Search^.Found := Thread;
end;

{ The live thread of Process with id ThreadId, or nil (RecordLock held,
  so a thread found cannot give up its locks before it is recorded as
  an owner). }
function FindOwnerLocked(Process: PProcess; ThreadId: QWord): PThreadControlBlock;
var
  Search: TOwnerSearch;
begin
  Search.ThreadId := ThreadId;
  Search.Found := nil;
  VisitProcessThreads(Process, @MatchThreadId, @Search);
  if Search.Found = nil then
    Result := nil
  else
    Result := @Search.Found^.ControlBlock;
end;

{ Makes the word ready for writing at passive level and gives its value. }
function PrepareWord(Space: PAddressSpace; Address: QWord; out Value: LongWord): LongInt;
var
  Ignored: LongWord;
begin
  Result := CompareExchangeInAddressSpace(Space, Address, 0, 0, Value);
  if (Result = ErrorNone) and (Value <> 0) then
    Result := CompareExchangeInAddressSpace(Space, Address, Value, Value, Ignored);
end;

{ RecordLock held: True if the word held Expected and now holds
  NewValue; Error says why not otherwise (ErrorNone: it held something
  else, ErrorBadAddress: the page is not ready, start over). }
function ExchangeWordLocked(Space: PAddressSpace; Address: QWord; Expected, NewValue: LongWord;
  out Error: LongInt): Boolean;
var
  Previous: LongWord;
begin
  Error := CompareExchangeInAddressSpace(Space, Address, Expected, NewValue, Previous);
  Result := (Error = ErrorNone) and (Previous = Expected);
end;

function ReadWordLocked(Space: PAddressSpace; Address: QWord; out Value: LongWord): LongInt;
begin
  Result := CompareExchangeInAddressSpace(Space, Address, 0, 0, Value);
end;

{ The word that hands a lock to Owner, with Waiters if threads still
  wait and OwnerDied if its previous owner ended. }
function WordFor(Owner: PThreadControlBlock; Waiters, OwnerDied: Boolean): LongWord;
begin
  Result := LongWord(Owner^.ThreadId) and AddressLockOwnerMask;
  if Waiters then
    Result := Result or AddressLockWaiters;
  if OwnerDied then
    Result := Result or AddressLockOwnerDied;
end;

{ Hands Lock (RecordLock held, its word read as Value) to its most
  important waiter, or frees it when nobody waits: the word first, then
  the inheritance and the wake. False if the word changed or its page
  went (start over). Sets Emptied when the record has no waiters left
  (taken off the list: the caller frees it after releasing RecordLock). }
function HandOverLocked(Lock: PAddressLock; Space: PAddressSpace; Address: QWord; Value: LongWord;
  OwnerDied: Boolean; out Emptied: Boolean; out Error: LongInt): Boolean;
var
  Waiter: PAddressLockWaiter;
  NewOwner: PThreadControlBlock;
  Remaining: Boolean;
  DispatcherLevel: TPriorityLevel;
  Chosen: PInheritanceWaiter;
  StillWaiting: Boolean;
begin
  Emptied := False;
  Chosen := nil;
  if Lock <> nil then
    Chosen := MostImportantInheritanceWaiterLocked(Lock^.Inheritance);
  if Chosen = nil then
  begin
    Result := ExchangeWordLocked(Space, Address, Value, 0, Error);
    if Result and (Lock <> nil) then
    begin
      DispatcherLevel := AcquireDispatcherLock;
      SetInheritanceLockOwnerLocked(Lock^.Inheritance, nil);
      ReleaseDispatcherLock(DispatcherLevel);
      RemoveListEntry(@Lock^.Link);
      Emptied := True;
    end;
    Exit;
  end;
  Waiter := WaiterFromInheritance(Chosen);
  NewOwner := Chosen^.Thread;
  { Others wait if the chosen one is not alone. }
  Remaining := Lock^.Inheritance.Waiters.Next^.Next <> @Lock^.Inheritance.Waiters;
  Result := ExchangeWordLocked(Space, Address, Value, WordFor(NewOwner, Remaining, OwnerDied), Error);
  if not Result then
    Exit;
  DispatcherLevel := AcquireDispatcherLock;
  { Still in its wait, or already woken by its timeout or an alert and
    on its way to take itself off (then it must not be readied again:
    it is queued or running). A waiter here is waiting for nothing
    else. }
  StillWaiting := NewOwner^.State = ThreadStateWaiting;
  RemoveInheritanceWaiterLocked(Lock^.Inheritance, Chosen^);
  SetInheritanceLockOwnerLocked(Lock^.Inheritance, NewOwner);
  Waiter^.Granted := True;
  if StillWaiting then
    WakeWaitingThreadLocked(NewOwner, WaitSignaled);
  ReleaseDispatcherLock(DispatcherLevel);
  if not Remaining then
  begin
    RemoveListEntry(@Lock^.Link);
    Emptied := True;
  end;
end;

function LockAddress(Process: PProcess; Address: QWord; TimeoutMilliseconds: QWord): LongInt;
var
  Space: PAddressSpace;
  Me: PThreadControlBlock;
  MyId: LongWord;
  Value: LongWord;
  OwnerId: LongWord;
  Owner: PThreadControlBlock;
  Lock: PAddressLock;
  Spare: PAddressLock;
  Waiter: TAddressLockWaiter;
  PreviousLevel: TPriorityLevel;
  DispatcherLevel: TPriorityLevel;
  WaitResult: TWaitResult;
  Emptied: Boolean;
  Done: Boolean;
  Attempts: Integer;
begin
  Space := Process^.AddressSpace;
  Me := CurrentThread;
  Attempts := 0;
  if (Me^.ThreadId = 0) or (Me^.ThreadId > AddressLockOwnerMask) then
    Exit(ErrorUnsupported);
  if (Address and 3) <> 0 then
    Exit(ErrorInvalidArgument);
  MyId := LongWord(Me^.ThreadId);
  Spare := nil;
  Done := False;
  Result := ErrorNone;
  repeat
    Result := PrepareWord(Space, Address, Value);
    if Result <> ErrorNone then
      Break;
    if (Spare = nil) and ((Value and AddressLockOwnerMask) <> 0) then
    begin
      { A record for the first waiter, made before the spin lock. }
      Spare := PAddressLock(AllocateKernelMemory(SizeOf(TAddressLock)));
      if Spare = nil then
      begin
        Result := ErrorOutOfMemory;
        Break;
      end;
    end;

    Inc(Attempts);
    if Attempts > AttemptLimit then
    begin
      Result := ErrorBadAddress;
      Break;
    end;
    PreviousLevel := AcquireSpinLock(RecordLock);
    Result := ReadWordLocked(Space, Address, Value);
    if Result <> ErrorNone then
    begin
      ReleaseSpinLock(RecordLock, PreviousLevel);
      Continue;
    end;
    OwnerId := Value and AddressLockOwnerMask;
    Lock := FindRecordLocked(Space, Address);
    if OwnerId = MyId then
    begin
      ReleaseSpinLock(RecordLock, PreviousLevel);
      Result := ErrorDeadlock;
      Break;
    end;
    Owner := nil;
    if OwnerId <> 0 then
      Owner := FindOwnerLocked(Process, OwnerId);
    if Owner = nil then
    begin
      { Free, or its owner ended: it is the caller's. }
      if ExchangeWordLocked(Space, Address, Value,
         MyId or (Value and AddressLockWaiters) or LongWord(Ord(OwnerId <> 0)) * AddressLockOwnerDied, Result) then
      begin
        if Lock <> nil then
        begin
          DispatcherLevel := AcquireDispatcherLock;
          SetInheritanceLockOwnerLocked(Lock^.Inheritance, Me);
          ReleaseDispatcherLock(DispatcherLevel);
        end;
        Done := True;
      end;
      ReleaseSpinLock(RecordLock, PreviousLevel);
      if Done then
        Break;
      Continue;
    end;
    { Held: the owner must call the kernel to give it up. }
    if (Value and AddressLockWaiters) = 0 then
      if not ExchangeWordLocked(Space, Address, Value, Value or AddressLockWaiters, Result) then
      begin
        ReleaseSpinLock(RecordLock, PreviousLevel);
        Continue;
      end;
    if Lock = nil then
    begin
      if Spare = nil then
      begin
        { Taken since the word was first looked at: start over with a
          record at hand. }
        ReleaseSpinLock(RecordLock, PreviousLevel);
        Continue;
      end;
      Lock := Spare;
      Spare := nil;
      Lock^.Space := Space;
      Lock^.Address := Address;
      InitializeInheritanceLock(Lock^.Inheritance, InheritanceLockAddress);
      InsertAtTail(Records, @Lock^.Link);
    end;

    Waiter.Granted := False;
    DispatcherLevel := AcquireDispatcherLock;
    if Lock^.Inheritance.Owner <> Owner then
      SetInheritanceLockOwnerLocked(Lock^.Inheritance, Owner);
    AddInheritanceWaiterLocked(Lock^.Inheritance, Waiter.Inheritance, Me);
    { Into the wait with the dispatcher lock alone: whoever hands the
      lock over needs it to wake this thread. }
    ReleaseSpinLockAtCurrentLevel(RecordLock);
    WaitResult := WaitCurrentThreadWithOptionsLocked(TimeoutMilliseconds, True);
    if Waiter.Granted then
    begin
      ReleaseDispatcherLock(DispatcherLevel);
      LowerPriorityLevel(PreviousLevel);
      Done := True;
      Result := ErrorNone;
      Break;
    end;
    ReleaseDispatcherLock(DispatcherLevel);

    { Timed out or alerted: off the waiters, unless handed the lock
      meanwhile. }
    AcquireSpinLockAtCurrentLevel(RecordLock);
    DispatcherLevel := AcquireDispatcherLock;
    if Waiter.Granted then
      Result := ErrorNone
    else
    begin
      RemoveInheritanceWaiterLocked(Lock^.Inheritance, Waiter.Inheritance);
      if WaitResult = WaitTimedOut then
        Result := ErrorTimedOut
      else
        Result := ErrorInterrupted;
    end;
    Emptied := not Waiter.Granted and not InheritanceLockHasWaiters(Lock^.Inheritance);
    if Emptied then
      SetInheritanceLockOwnerLocked(Lock^.Inheritance, nil);
    ReleaseDispatcherLock(DispatcherLevel);
    if Emptied then
      RemoveListEntry(@Lock^.Link);
    ReleaseSpinLock(RecordLock, PreviousLevel);
    { The word keeps AddressLockWaiters: the owner's unlock comes here,
      finds no record and frees it. }
    if Emptied then
      FreeKernelMemory(Lock);
    Done := True;
  until Done;
  if Spare <> nil then
    FreeKernelMemory(Spare);
end;

function UnlockAddress(Process: PProcess; Address: QWord): LongInt;
var
  Space: PAddressSpace;
  Me: PThreadControlBlock;
  Value: LongWord;
  OwnerId: LongWord;
  Lock: PAddressLock;
  PreviousLevel: TPriorityLevel;
  Emptied: Boolean;
  Done: Boolean;
begin
  Space := Process^.AddressSpace;
  Me := CurrentThread;
  if (Address and 3) <> 0 then
    Exit(ErrorInvalidArgument);
  repeat
    Result := PrepareWord(Space, Address, Value);
    if Result <> ErrorNone then
      Exit;
    PreviousLevel := AcquireSpinLock(RecordLock);
    Result := ReadWordLocked(Space, Address, Value);
    if Result <> ErrorNone then
    begin
      ReleaseSpinLock(RecordLock, PreviousLevel);
      Continue;
    end;
    OwnerId := Value and AddressLockOwnerMask;
    Emptied := False;
    if OwnerId = 0 then
    begin
      ReleaseSpinLock(RecordLock, PreviousLevel);
      Exit(ErrorNotPermitted);
    end;
    if (OwnerId <> (LongWord(Me^.ThreadId) and AddressLockOwnerMask)) and
       (FindOwnerLocked(Process, OwnerId) <> nil) then
    begin
      ReleaseSpinLock(RecordLock, PreviousLevel);
      Exit(ErrorNotPermitted);
    end;
    Lock := FindRecordLocked(Space, Address);
    Done := HandOverLocked(Lock, Space, Address, Value, False, Emptied, Result);
    ReleaseSpinLock(RecordLock, PreviousLevel);
    if Emptied then
      FreeKernelMemory(Lock);
    if not Done and (Result <> ErrorNone) and (Result <> ErrorBadAddress) then
      Exit;
  until Done;
  Result := ErrorNone;
end;

procedure ReleaseAddressLocksOfThread(Thread: PThread);
const
  { Tries at one lock whose page keeps going before its waiters are
    left to take it over themselves. }
  ReleaseAttemptLimit = 8;
var
  Me: PThreadControlBlock;
  Inheritance: PInheritanceLock;
  Lock: PAddressLock;
  Space: PAddressSpace;
  Address: QWord;
  Value: LongWord;
  PreviousLevel: TPriorityLevel;
  DispatcherLevel: TPriorityLevel;
  Emptied: Boolean;
  HandedOver: Boolean;
  Error: LongInt;
  Attempts: Integer;
begin
  Me := @Thread^.ControlBlock;
  Attempts := 0;
  repeat
    PreviousLevel := AcquireSpinLock(RecordLock);
    Thread^.AddressLocksReleased := True;
    DispatcherLevel := AcquireDispatcherLock;
    Inheritance := FirstOwnedInheritanceLockLocked(Me, InheritanceLockAddress);
    ReleaseDispatcherLock(DispatcherLevel);
    if Inheritance = nil then
    begin
      ReleaseSpinLock(RecordLock, PreviousLevel);
      Exit;
    end;
    Lock := RecordFromInheritance(Inheritance);
    Space := Lock^.Space;
    Address := Lock^.Address;
    Emptied := False;
    HandedOver := (ReadWordLocked(Space, Address, Value) = ErrorNone) and
      HandOverLocked(Lock, Space, Address, Value, True, Emptied, Error);
    if HandedOver then
      Attempts := 0
    else if Attempts >= ReleaseAttemptLimit then
    begin
      { The word cannot be written: the lock has no owner now, and the
        next thread to ask for it finds its owner gone and takes it. }
      DispatcherLevel := AcquireDispatcherLock;
      SetInheritanceLockOwnerLocked(Lock^.Inheritance, nil);
      ReleaseDispatcherLock(DispatcherLevel);
      Attempts := 0;
    end;
    ReleaseSpinLock(RecordLock, PreviousLevel);
    if Emptied then
      FreeKernelMemory(Lock);
    if not HandedOver and (Attempts < ReleaseAttemptLimit) then
    begin
      { Its page went: brought back for the next try. }
      Inc(Attempts);
      PrepareWord(Space, Address, Value);
    end;
  until False;
end;

end.
