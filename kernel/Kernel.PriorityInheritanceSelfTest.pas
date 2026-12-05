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
  Priority inheritance through kernel mutexes (Kernel.PriorityInheritance),
  run at every boot. The testing thread itself is the less important
  owner; more important threads wait for the mutexes it holds:

  * Several mutexes: owning two, waited for at 12 and at 10, it runs at
    12; releasing the first leaves it at 10 (what the other waiter is
    owed), not at its base; releasing the second, at its base.
  * A chain: a thread at 6 owning a second mutex waits for the tester's;
    a thread at 12 waits for the second mutex: the middle thread, and
    through it the tester, run at 12 until the tester releases.
  * A waiter's priority changing: raised, the owner follows; lowered,
    the owner drops to what is still owed.
  * A new owner: handed a mutex that a more important thread still
    waits for, the next owner inherits that priority at once.
}
unit Kernel.PriorityInheritanceSelfTest;

{$mode objfpc}

interface

procedure RunPriorityInheritanceSelfTests;

implementation

uses
  Runtime.Atomic,
  Kernel.Threads,
  Kernel.Scheduler,
  Kernel.Mutex,
  Kernel.Events,
  Kernel.Clock,
  Kernel.PriorityInheritance,
  Objects.Manager,
  Processes.Thread,
  Kernel.SelfTest;

const
  OwnerPriority = 4;
  MiddlePriority = 6;
  WaiterPriority = 10;
  HighPriority = 12;
  RaisedPriority = 14;
  WaitLimitMilliseconds = 2000;

var
  FirstMutex: TMutex;
  SecondMutex: TMutex;
  WaitersDone: Int64;

{ Waits until Thread waits for Mutex, at most WaitLimitMilliseconds. }
function WaitUntilBlockedOn(Thread: PThread; var Mutex: TMutex): Boolean;
var
  Deadline: QWord;
begin
  Deadline := DeadlineAfterMilliseconds(WaitLimitMilliseconds);
  while (PInheritanceLock(Thread^.ControlBlock.BlockingInheritanceLock) <> @Mutex.Inheritance) or
        (Thread^.ControlBlock.State <> ThreadStateWaiting) do
  begin
    if ClockNanoseconds >= Deadline then
      Exit(False);
    SleepMilliseconds(1);
  end;
  Result := True;
end;

function WaitForDone(Count: Int64): Boolean;
var
  Deadline: QWord;
begin
  Deadline := DeadlineAfterMilliseconds(WaitLimitMilliseconds);
  while AtomicFetchAndAdd(WaitersDone, 0) < Count do
  begin
    if ClockNanoseconds >= Deadline then
      Exit(False);
    SleepMilliseconds(1);
  end;
  Result := True;
end;

procedure TakeFirstMutexMain(Context: Pointer);
begin
  AcquireMutex(FirstMutex);
  ReleaseMutex(FirstMutex);
  AtomicIncrement(WaitersDone);
end;

procedure TakeSecondMutexMain(Context: Pointer);
begin
  AcquireMutex(SecondMutex);
  ReleaseMutex(SecondMutex);
  AtomicIncrement(WaitersDone);
end;

{ The middle of the chain: owns the second mutex while it waits for
  the first. }
procedure ChainMiddleMain(Context: Pointer);
begin
  AcquireMutex(SecondMutex);
  AtomicIncrement(WaitersDone);
  AcquireMutex(FirstMutex);
  ReleaseMutex(FirstMutex);
  ReleaseMutex(SecondMutex);
  AtomicIncrement(WaitersDone);
end;

function Start(Routine: TThreadStartRoutine; Priority: LongWord; Name: PChar): PThread;
begin
  Result := CreateSystemThread(Routine, nil, Priority, Name, True);
  Check(Result <> nil, 'could not create a priority inheritance test thread');
end;

function OwnPriority: LongWord;
begin
  Result := CurrentThread^.Priority;
end;

procedure TestSeveralMutexes;
var
  High, Waiter: PThread;
begin
  WaitersDone := 0;
  AcquireMutex(FirstMutex);
  AcquireMutex(SecondMutex);
  High := Start(@TakeFirstMutexMain, HighPriority, 'InheritHigh');
  Waiter := Start(@TakeSecondMutexMain, WaiterPriority, 'InheritWaiter');
  Check(WaitUntilBlockedOn(High, FirstMutex), 'a mutex waiter did not wait');
  Check(WaitUntilBlockedOn(Waiter, SecondMutex), 'a second mutex waiter did not wait');
  Check(OwnPriority = HighPriority, 'the owner of two mutexes did not inherit its most important waiter''s priority');
  ReleaseMutex(FirstMutex);
  Check(OwnPriority = WaiterPriority,
    'releasing one of two contended mutexes dropped what the other''s waiter is owed');
  ReleaseMutex(SecondMutex);
  Check(OwnPriority = OwnerPriority, 'the owner did not drop to its base after its last release');
  Check(WaitForDone(2), 'the mutex waiters never finished');
  DereferenceObject(High);
  DereferenceObject(Waiter);
  ReportPassed('priority inheritance: several mutexes, recomputed on each release');
end;

procedure TestChain;
var
  Middle, High: PThread;
begin
  WaitersDone := 0;
  AcquireMutex(FirstMutex);
  Middle := Start(@ChainMiddleMain, MiddlePriority, 'InheritMiddle');
  Check(WaitUntilBlockedOn(Middle, FirstMutex), 'the middle of the chain did not wait');
  Check(OwnPriority = MiddlePriority, 'the owner did not inherit from the middle of the chain');
  High := Start(@TakeSecondMutexMain, HighPriority, 'InheritChainHigh');
  Check(WaitUntilBlockedOn(High, SecondMutex), 'the head of the chain did not wait');
  Check(Middle^.ControlBlock.Priority = HighPriority, 'a waiting owner did not inherit');
  Check(OwnPriority = HighPriority, 'an inherited priority did not pass along the chain');

  { A waiter's priority changes: the chain follows. }
  SetThreadPriority(@High^.ControlBlock, RaisedPriority);
  Check(OwnPriority = RaisedPriority, 'a raised waiter''s priority did not reach the end of the chain');
  SetThreadPriority(@High^.ControlBlock, HighPriority);
  Check(OwnPriority = HighPriority, 'a lowered waiter''s priority did not reach the end of the chain');

  ReleaseMutex(FirstMutex);
  Check(OwnPriority = OwnerPriority, 'the end of the chain kept an inherited priority after releasing');
  Check(WaitForDone(3), 'the chain''s threads never finished');
  DereferenceObject(Middle);
  DereferenceObject(High);
  ReportPassed('priority inheritance: a chain of owners, waiters'' priority changes');
end;

{ The next owner of a mutex a more important thread still waits for
  inherits at once: a low thread queued first, then a high one. }
var
  LowGotMutexPriority: LongWord;

procedure LowQueuedFirstMain(Context: Pointer);
begin
  AcquireMutex(FirstMutex);
  LowGotMutexPriority := CurrentThread^.Priority;
  ReleaseMutex(FirstMutex);
  AtomicIncrement(WaitersDone);
end;

procedure TestNewOwnerInherits;
var
  Low, High: PThread;
begin
  WaitersDone := 0;
  LowGotMutexPriority := 0;
  AcquireMutex(FirstMutex);
  Low := Start(@LowQueuedFirstMain, OwnerPriority + 1, 'InheritLowFirst');
  Check(WaitUntilBlockedOn(Low, FirstMutex), 'the first waiter did not wait');
  High := Start(@TakeFirstMutexMain, HighPriority, 'InheritHighSecond');
  Check(WaitUntilBlockedOn(High, FirstMutex), 'the second waiter did not wait');
  ReleaseMutex(FirstMutex);
  Check(WaitForDone(2), 'the waiters of a handed over mutex never finished');
  Check(LowGotMutexPriority = HighPriority,
    'the next owner of a mutex did not inherit from the waiter still queued');
  Check(OwnPriority = OwnerPriority, 'the previous owner kept an inherited priority');
  DereferenceObject(Low);
  DereferenceObject(High);
  ReportPassed('priority inheritance: the next owner inherits from the remaining waiters');
end;

procedure RunPriorityInheritanceSelfTests;
var
  SavedPriority: LongWord;
begin
  InitializeMutex(FirstMutex);
  InitializeMutex(SecondMutex);
  SavedPriority := CurrentThread^.BasePriority;
  SetThreadPriority(CurrentThread, OwnerPriority);
  TestSeveralMutexes;
  TestChain;
  TestNewOwnerInherits;
  SetThreadPriority(CurrentThread, SavedPriority);
end;

end.
