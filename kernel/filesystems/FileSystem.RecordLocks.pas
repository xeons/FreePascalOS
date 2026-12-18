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
  POSIX record locks (fcntl F_SETLK, F_SETLKW, F_GETLK): advisory read
  and write locks on byte ranges of a file, owned by a process.

  A process holds at most one kind of lock on any byte: locking a range
  again replaces what it held there (splitting or joining its ranges),
  unlocking a range takes it out of them. Read locks of several
  processes may overlap; a write lock overlaps no other process's lock.
  Locks are the process's, not an open file's: every descriptor of the
  file in the process sees them, a child of fork has none, and closing
  any descriptor of the file gives up all of the process's locks on it
  (ReleaseProcessRecordLocks, from the handle table) - so a process that
  ends leaves none. They are apart from flock's whole-file locks
  (FileSystem.Locks), as on Linux.

  Waiting (F_SETLKW): the waiter notes which process holds the lock in
  its way, and is woken by every change to the file's locks to look
  again. Before it waits it follows the chain of processes waiting for
  one another; if the chain comes back to it, waiting would never end,
  and the request fails with ErrorDeadlock (EDEADLK).

  Ranges are [Start, Last], Last inclusive; RecordLockToEnd as the
  length is "to the end of the file, however long it grows".

  The ranges live with the node (TNode.RecordLockState), made at the
  first lock and freed when none are held or waited for. One mutex
  covers all of them.
}
unit FileSystem.RecordLocks;

{$mode objfpc}

interface

uses
  FileSystem.Types;

const
  RecordLockToEnd = High(QWord);

type
  TRecordLockKind = (RecordKindNone, RecordKindRead, RecordKindWrite);

  TRecordLockResult = (
    RecordLockGranted,
    { Another process's lock is in the way and the caller would not wait. }
    RecordLockBusy,
    RecordLockInterrupted,
    RecordLockDeadlock,
    RecordLockOutOfMemory
  );

  { A lock as F_GETLK describes the one in the way. }
  TRecordLockDescription = record
    Kind: TRecordLockKind;
    Start: QWord;
    { RecordLockToEnd: to the end of the file. }
    Length: QWord;
    ProcessId: QWord;
  end;

procedure InitializeRecordLocks;

{ Sets Owner's lock on [Start, Start + Length) of Node's file to Kind
  (RecordKindNone unlocks); Length RecordLockToEnd: to the end. Waits
  while another process's lock is in the way if Wait is set. }
function SetRecordLock(Node: PNode; Owner: QWord; Kind: TRecordLockKind; Start, Length: QWord;
  Wait: Boolean): TRecordLockResult;
{ The first lock of another process than Owner that would be in the way
  of a lock of Kind on the range; Description.Kind RecordKindNone if
  none. }
procedure FindConflictingRecordLock(Node: PNode; Owner: QWord; Kind: TRecordLockKind; Start, Length: QWord;
  out Description: TRecordLockDescription);
{ Gives up all of Owner's locks on Node's file. }
procedure ReleaseProcessRecordLocks(Node: PNode; Owner: QWord);

implementation

uses
  Runtime.LinkedList,
  Kernel.Mutex,
  Kernel.Threads,
  Kernel.Events,
  Kernel.Scheduler,
  Memory.KernelHeap;

type
  PRecordLock = ^TRecordLock;
  TRecordLock = record
    Link: TListEntry;
    Owner: QWord;
    Kind: TRecordLockKind;
    Start: QWord;
    Last: QWord;
  end;

  PRecordLockWaiter = ^TRecordLockWaiter;
  TRecordLockWaiter = record
    { In the file's waiters, and in AllWaiters. }
    Link: TListEntry;
    GlobalLink: TListEntry;
    Owner: QWord;
    { The process whose lock it waits for. }
    BlockedBy: QWord;
    Changed: TEvent;
  end;

  PRecordLockState = ^TRecordLockState;
  TRecordLockState = record
    { Sorted by Start. }
    Locks: TListEntry;
    Waiters: TListEntry;
  end;

var
  RecordLocksLock: TMutex;
  { Every waiter of every file, for the deadlock check. }
  AllWaiters: TListEntry;

procedure InitializeRecordLocks;
begin
  InitializeMutex(RecordLocksLock);
  InitializeListHead(AllWaiters);
end;

function LockFromLink(Entry: PListEntry): PRecordLock;
begin
  Result := PRecordLock(ContainingRecord(Entry, FieldOffset(PRecordLock(nil)^.Link)));
end;

function WaiterFromLink(Entry: PListEntry): PRecordLockWaiter;
begin
  Result := PRecordLockWaiter(ContainingRecord(Entry, FieldOffset(PRecordLockWaiter(nil)^.Link)));
end;

function LastOf(Start, Length: QWord): QWord;
begin
  if (Length = RecordLockToEnd) or (Length > High(QWord) - Start) then
    Result := High(QWord)
  else
    Result := Start + Length - 1;
end;

function StateOfNode(Node: PNode; Make: Boolean): PRecordLockState;
begin
  Result := PRecordLockState(Node^.RecordLockState);
  if (Result <> nil) or not Make then
    Exit;
  Result := PRecordLockState(AllocateZeroedKernelMemory(SizeOf(TRecordLockState)));
  if Result = nil then
    Exit;
  InitializeListHead(Result^.Locks);
  InitializeListHead(Result^.Waiters);
  Node^.RecordLockState := Result;
end;

procedure FreeStateIfUnused(Node: PNode);
var
  State: PRecordLockState;
begin
  State := PRecordLockState(Node^.RecordLockState);
  if (State <> nil) and ListIsEmpty(State^.Locks) and ListIsEmpty(State^.Waiters) then
  begin
    Node^.RecordLockState := nil;
    FreeKernelMemory(State);
  end;
end;

{ Wakes every waiter of the file to look again. }
procedure NotifyWaitersLocked(State: PRecordLockState);
var
  Entry: PListEntry;
begin
  Entry := State^.Waiters.Next;
  while Entry <> @State^.Waiters do
  begin
    SignalEvent(WaiterFromLink(Entry)^.Changed);
    Entry := Entry^.Next;
  end;
end;

function Conflicts(Lock: PRecordLock; Owner: QWord; Kind: TRecordLockKind; Start, Last: QWord): Boolean;
begin
  Result := (Lock^.Owner <> Owner) and (Lock^.Start <= Last) and (Start <= Lock^.Last) and
    ((Kind = RecordKindWrite) or (Lock^.Kind = RecordKindWrite));
end;

function FirstConflictLocked(State: PRecordLockState; Owner: QWord; Kind: TRecordLockKind;
  Start, Last: QWord): PRecordLock;
var
  Entry: PListEntry;
begin
  Result := nil;
  if State = nil then
    Exit;
  Entry := State^.Locks.Next;
  while Entry <> @State^.Locks do
  begin
    if Conflicts(LockFromLink(Entry), Owner, Kind, Start, Last) then
      Exit(LockFromLink(Entry));
    Entry := Entry^.Next;
  end;
end;

{ The process Owner waits for, 0 if it waits for none. }
function BlockerOfLocked(Owner: QWord): QWord;
var
  Entry: PListEntry;
  Waiter: PRecordLockWaiter;
begin
  Result := 0;
  Entry := AllWaiters.Next;
  while Entry <> @AllWaiters do
  begin
    Waiter := PRecordLockWaiter(ContainingRecord(Entry, FieldOffset(PRecordLockWaiter(nil)^.GlobalLink)));
    Entry := Entry^.Next;
    if Waiter^.Owner = Owner then
      Exit(Waiter^.BlockedBy);
  end;
end;

{ True if waiting for Holder would close a circle back to Owner. }
function WouldDeadlockLocked(Owner, Holder: QWord): Boolean;
var
  Steps: LongInt;
begin
  Steps := 0;
  while (Holder <> 0) and (Steps < 1024) do
  begin
    if Holder = Owner then
      Exit(True);
    Holder := BlockerOfLocked(Holder);
    Inc(Steps);
  end;
  Result := False;
end;

procedure InsertSortedLocked(State: PRecordLockState; Lock: PRecordLock);
var
  Entry: PListEntry;
begin
  Entry := State^.Locks.Next;
  while (Entry <> @State^.Locks) and (LockFromLink(Entry)^.Start <= Lock^.Start) do
    Entry := Entry^.Next;
  InsertBefore(Entry, @Lock^.Link);
end;

function NewLock(Owner: QWord; Kind: TRecordLockKind; Start, Last: QWord): PRecordLock;
begin
  Result := PRecordLock(AllocateZeroedKernelMemory(SizeOf(TRecordLock)));
  if Result = nil then
    Exit;
  Result^.Owner := Owner;
  Result^.Kind := Kind;
  Result^.Start := Start;
  Result^.Last := Last;
end;

{ Takes [Start, Last] out of Owner's locks (splitting one that covers
  more on both sides: Spare is that second piece, given by the caller
  so this cannot fail); returns whether Spare was used. }
function CarveOutLocked(State: PRecordLockState; Owner: QWord; Start, Last: QWord; Spare: PRecordLock): Boolean;
var
  Entry, Next: PListEntry;
  Lock: PRecordLock;
begin
  Result := False;
  Entry := State^.Locks.Next;
  while Entry <> @State^.Locks do
  begin
    Next := Entry^.Next;
    Lock := LockFromLink(Entry);
    if (Lock^.Owner = Owner) and (Lock^.Start <= Last) and (Start <= Lock^.Last) then
    begin
      if (Lock^.Start < Start) and (Lock^.Last > Last) then
      begin
        { The range lies inside: the part after it becomes Spare. }
        Spare^.Owner := Owner;
        Spare^.Kind := Lock^.Kind;
        Spare^.Start := Last + 1;
        Spare^.Last := Lock^.Last;
        Lock^.Last := Start - 1;
        InsertSortedLocked(State, Spare);
        Result := True;
      end
      else if Lock^.Start < Start then
        Lock^.Last := Start - 1
      else if Lock^.Last > Last then
      begin
        RemoveListEntry(@Lock^.Link);
        Lock^.Start := Last + 1;
        InsertSortedLocked(State, Lock);
      end
      else
      begin
        RemoveListEntry(@Lock^.Link);
        FreeKernelMemory(Lock);
      end;
    end;
    Entry := Next;
  end;
end;

{ Joins Lock with Owner's locks of the same kind it touches. }
procedure MergeLocked(State: PRecordLockState; Lock: PRecordLock);
var
  Entry, Next: PListEntry;
  Other: PRecordLock;
begin
  Entry := State^.Locks.Next;
  while Entry <> @State^.Locks do
  begin
    Next := Entry^.Next;
    Other := LockFromLink(Entry);
    if (Other <> Lock) and (Other^.Owner = Lock^.Owner) and (Other^.Kind = Lock^.Kind) and
       ((Other^.Last = Lock^.Start - 1) and (Lock^.Start > 0) or
        (Lock^.Last <> High(QWord)) and (Other^.Start = Lock^.Last + 1)) then
    begin
      if Other^.Start < Lock^.Start then
        Lock^.Start := Other^.Start;
      if Other^.Last > Lock^.Last then
        Lock^.Last := Other^.Last;
      RemoveListEntry(@Other^.Link);
      FreeKernelMemory(Other);
    end;
    Entry := Next;
  end;
  RemoveListEntry(@Lock^.Link);
  InsertSortedLocked(State, Lock);
end;

function SetRecordLock(Node: PNode; Owner: QWord; Kind: TRecordLockKind; Start, Length: QWord;
  Wait: Boolean): TRecordLockResult;
var
  State: PRecordLockState;
  Last: QWord;
  Blocker: PRecordLock;
  Waiter: TRecordLockWaiter;
  Lock, Spare: PRecordLock;
  WaitResult: TWaitResult;
begin
  if Length = 0 then
    Exit(RecordLockGranted);
  Last := LastOf(Start, Length);
  Lock := nil;
  if Kind <> RecordKindNone then
  begin
    Lock := NewLock(Owner, Kind, Start, Last);
    if Lock = nil then
      Exit(RecordLockOutOfMemory);
  end;
  Spare := NewLock(Owner, RecordKindNone, 0, 0);
  if Spare = nil then
  begin
    FreeKernelMemory(Lock);
    Exit(RecordLockOutOfMemory);
  end;

  AcquireMutex(RecordLocksLock);
  State := StateOfNode(Node, Kind <> RecordKindNone);
  if State = nil then
  begin
    ReleaseMutex(RecordLocksLock);
    FreeKernelMemory(Spare);
    FreeKernelMemory(Lock);
    if Kind = RecordKindNone then
      Exit(RecordLockGranted);
    Exit(RecordLockOutOfMemory);
  end;
  if Kind <> RecordKindNone then
  begin
    repeat
      Blocker := FirstConflictLocked(State, Owner, Kind, Start, Last);
      if Blocker = nil then
        Break;
      if not Wait then
        Result := RecordLockBusy
      else if WouldDeadlockLocked(Owner, Blocker^.Owner) then
        Result := RecordLockDeadlock
      else
      begin
        Waiter.Owner := Owner;
        Waiter.BlockedBy := Blocker^.Owner;
        InitializeEvent(Waiter.Changed, EventKindNotification, False);
        InsertAtTail(State^.Waiters, @Waiter.Link);
        InsertAtTail(AllWaiters, @Waiter.GlobalLink);
        ReleaseMutex(RecordLocksLock);
        WaitResult := WaitForEventWithOptions(Waiter.Changed, InfiniteTimeout, True);
        AcquireMutex(RecordLocksLock);
        RemoveListEntry(@Waiter.Link);
        RemoveListEntry(@Waiter.GlobalLink);
        if WaitResult <> WaitAlerted then
          Continue;
        Result := RecordLockInterrupted;
      end;
      FreeStateIfUnused(Node);
      ReleaseMutex(RecordLocksLock);
      FreeKernelMemory(Spare);
      FreeKernelMemory(Lock);
      Exit;
    until False;
  end;
  if not CarveOutLocked(State, Owner, Start, Last, Spare) then
    FreeKernelMemory(Spare);
  if Lock <> nil then
  begin
    InsertSortedLocked(State, Lock);
    MergeLocked(State, Lock);
  end;
  NotifyWaitersLocked(State);
  FreeStateIfUnused(Node);
  ReleaseMutex(RecordLocksLock);
  Result := RecordLockGranted;
end;

procedure FindConflictingRecordLock(Node: PNode; Owner: QWord; Kind: TRecordLockKind; Start, Length: QWord;
  out Description: TRecordLockDescription);
var
  Blocker: PRecordLock;
begin
  Description.Kind := RecordKindNone;
  Description.Start := 0;
  Description.Length := 0;
  Description.ProcessId := 0;
  if (Length = 0) or (Kind = RecordKindNone) then
    Exit;
  AcquireMutex(RecordLocksLock);
  Blocker := FirstConflictLocked(PRecordLockState(Node^.RecordLockState), Owner, Kind, Start,
    LastOf(Start, Length));
  if Blocker <> nil then
  begin
    Description.Kind := Blocker^.Kind;
    Description.Start := Blocker^.Start;
    if Blocker^.Last = High(QWord) then
      Description.Length := RecordLockToEnd
    else
      Description.Length := Blocker^.Last - Blocker^.Start + 1;
    Description.ProcessId := Blocker^.Owner;
  end;
  ReleaseMutex(RecordLocksLock);
end;

procedure ReleaseProcessRecordLocks(Node: PNode; Owner: QWord);
var
  State: PRecordLockState;
  Entry, Next: PListEntry;
  Lock: PRecordLock;
  Released: Boolean;
begin
  if (Node = nil) or (Node^.RecordLockState = nil) then
    Exit;
  AcquireMutex(RecordLocksLock);
  State := PRecordLockState(Node^.RecordLockState);
  if State <> nil then
  begin
    Released := False;
    Entry := State^.Locks.Next;
    while Entry <> @State^.Locks do
    begin
      Next := Entry^.Next;
      Lock := LockFromLink(Entry);
      if Lock^.Owner = Owner then
      begin
        RemoveListEntry(@Lock^.Link);
        FreeKernelMemory(Lock);
        Released := True;
      end;
      Entry := Next;
    end;
    if Released then
      NotifyWaitersLocked(State);
    FreeStateIfUnused(Node);
  end;
  ReleaseMutex(RecordLocksLock);
end;

end.
