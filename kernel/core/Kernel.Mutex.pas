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
  Mutexes: sleeping locks with an owner.

  Unlike a spin lock, a thread that finds a mutex taken goes to sleep
  until it is released, so a mutex may be held for a long time (across
  disk I/O, for example) without wasting processor time. The owning
  thread may acquire it again recursively; it must release it as many
  times as it acquired it.

  When a mutex is released while threads are waiting, ownership passes
  directly to the first waiter, so waiters are served in arrival order.

  Priority inheritance (Kernel.PriorityInheritance): a thread that has
  to wait lends the owner its priority if the owner's is lower, and so
  on along a chain of owners waiting themselves, so a busy thread of
  middling priority cannot keep a less important owner - and through
  it the more important waiter - off the processor (the display
  server's thread waiting for a lock a page's renderer holds in the
  file system, say). On release the owner keeps what the waiters of
  the other mutexes it holds are owed, and the next owner inherits
  from the waiters that remain.

  Mutexes may only be used at PassiveLevel.
}
unit Kernel.Mutex;

{$mode objfpc}

interface

uses
  Kernel.Threads,
  Kernel.PriorityInheritance;

type
  TMutex = record
    { The owner and the waiting threads. }
    Inheritance: TInheritanceLock;
    RecursionCount: LongWord;
  end;
  PMutex = ^TMutex;

procedure InitializeMutex(out Mutex: TMutex);
procedure AcquireMutex(var Mutex: TMutex);
{ Acquires Mutex if no other thread owns it (True), without waiting. }
function TryAcquireMutex(var Mutex: TMutex): Boolean;
procedure ReleaseMutex(var Mutex: TMutex);
function MutexIsOwnedByCurrentThread(var Mutex: TMutex): Boolean;

implementation

uses
  Kernel.PriorityLevel,
  Kernel.Scheduler,
  Kernel.Panic;

procedure InitializeMutex(out Mutex: TMutex);
begin
  InitializeInheritanceLock(Mutex.Inheritance, InheritanceLockKernelMutex);
  Mutex.RecursionCount := 0;
end;

procedure AcquireMutex(var Mutex: TMutex);
var
  PreviousLevel: TPriorityLevel;
  Thread: PThreadControlBlock;
  Waiter: TInheritanceWaiter;
begin
  if CurrentPriorityLevel <> PassiveLevel then
    KernelPanicWithCode(PanicInvalidPriorityLevel, 'mutex acquired above passive level',
      CurrentPriorityLevel, QWord(@Mutex), 0, 0);

  PreviousLevel := AcquireDispatcherLock;
  Thread := CurrentThread;

  if Mutex.Inheritance.Owner = nil then
  begin
    Mutex.Inheritance.Owner := Thread;
    Mutex.RecursionCount := 1;
  end
  else if Mutex.Inheritance.Owner = Thread then
    Inc(Mutex.RecursionCount)
  else
  begin
    AddInheritanceWaiterLocked(Mutex.Inheritance, Waiter, Thread);
    WaitCurrentThreadLocked;
    { ReleaseMutex made this thread the owner (and took its waiter off)
      before waking it. }
    if Mutex.Inheritance.Owner <> Thread then
      KernelPanicWithCode(PanicSchedulerFailure, 'a mutex waiter woke without the mutex',
        QWord(@Mutex), QWord(Mutex.Inheritance.Owner), QWord(Thread), 0);
  end;
  if Thread <> nil then
    Inc(Thread^.HeldKernelMutexes);

  ReleaseDispatcherLock(PreviousLevel);
end;

function TryAcquireMutex(var Mutex: TMutex): Boolean;
var
  PreviousLevel: TPriorityLevel;
  Thread: PThreadControlBlock;
begin
  if CurrentPriorityLevel <> PassiveLevel then
    KernelPanicWithCode(PanicInvalidPriorityLevel, 'mutex acquired above passive level',
      CurrentPriorityLevel, QWord(@Mutex), 0, 0);

  PreviousLevel := AcquireDispatcherLock;
  Thread := CurrentThread;
  Result := True;
  if Mutex.Inheritance.Owner = nil then
  begin
    Mutex.Inheritance.Owner := Thread;
    Mutex.RecursionCount := 1;
  end
  else if Mutex.Inheritance.Owner = Thread then
    Inc(Mutex.RecursionCount)
  else
    Result := False;
  if Result and (Thread <> nil) then
    Inc(Thread^.HeldKernelMutexes);
  ReleaseDispatcherLock(PreviousLevel);
end;

procedure ReleaseMutex(var Mutex: TMutex);
var
  PreviousLevel: TPriorityLevel;
  Waiter: PInheritanceWaiter;
  NextOwner: PThreadControlBlock;
begin
  PreviousLevel := AcquireDispatcherLock;

  if Mutex.Inheritance.Owner <> CurrentThread then
  begin
    ReleaseDispatcherLock(PreviousLevel);
    KernelPanicWithCode(PanicSchedulerFailure, 'mutex released by a thread that does not own it',
      QWord(@Mutex), QWord(Mutex.Inheritance.Owner), QWord(CurrentThread), 0);
  end;

  if CurrentThread <> nil then
    Dec(CurrentThread^.HeldKernelMutexes);
  Dec(Mutex.RecursionCount);
  if Mutex.RecursionCount = 0 then
  begin
    { Handed to the first waiter; the priorities follow: this thread
      keeps what other mutexes' waiters are owed, the next owner
      inherits from the waiters left. }
    Waiter := FirstInheritanceWaiterLocked(Mutex.Inheritance);
    if Waiter = nil then
      SetInheritanceLockOwnerLocked(Mutex.Inheritance, nil)
    else
    begin
      NextOwner := Waiter^.Thread;
      RemoveInheritanceWaiterLocked(Mutex.Inheritance, Waiter^);
      Mutex.RecursionCount := 1;
      SetInheritanceLockOwnerLocked(Mutex.Inheritance, NextOwner);
      ReadyThreadLocked(NextOwner);
    end;
  end;

  ReleaseDispatcherLock(PreviousLevel);
end;

function MutexIsOwnedByCurrentThread(var Mutex: TMutex): Boolean;
begin
  Result := Mutex.Inheritance.Owner = CurrentThread;
end;

end.
