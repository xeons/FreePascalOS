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
  Spin locks.

  A spin lock is held at a raised priority level, which keeps the holder
  from being preempted or interrupted (on its own processor) by code that
  could try to take the same lock. The usual level is DispatchLevel; locks
  that interrupt handlers also take must be acquired at the handler's level
  or above.

  Typical use:

    PreviousLevel := AcquireSpinLock(SomeLock);
    ... touch the protected data ...
    ReleaseSpinLock(SomeLock, PreviousLevel);
}
unit Kernel.SpinLock;

{$mode objfpc}

interface

uses
  Kernel.PriorityLevel;

type
  TSpinLock = record
    State: PtrUInt;
  end;

procedure InitializeSpinLock(out Lock: TSpinLock);

{ Raises to DispatchLevel, acquires the lock and returns the previous level. }
function AcquireSpinLock(var Lock: TSpinLock): TPriorityLevel;
procedure ReleaseSpinLock(var Lock: TSpinLock; PreviousLevel: TPriorityLevel);

{ Raises to Level (which must not be below the current level), acquires the
  lock and returns the previous level. }
function AcquireSpinLockAtLevel(var Lock: TSpinLock; Level: TPriorityLevel): TPriorityLevel;

{ For callers that are already running at a suitable level. }
procedure AcquireSpinLockAtCurrentLevel(var Lock: TSpinLock);
procedure ReleaseSpinLockAtCurrentLevel(var Lock: TSpinLock);

function TryAcquireSpinLockAtCurrentLevel(var Lock: TSpinLock): Boolean;

{ Called by the panic once it has stopped the other processors: a lock
  one of them held is never released, so from then on a waiter that has
  spun for a while takes the lock anyway (the panic's output, its log
  flush and the emulator exit are best effort and must not hang). }
procedure BreakSpinLocksForPanic;
{ From now on the raising forms count the locks each thread holds
  (TThreadControlBlock.HeldSpinLocks): once the boot processor's block
  is in place (every processor sets its own before its first lock). }
procedure StartSpinLockAccounting;
function SpinLockIsHeld(var Lock: TSpinLock): Boolean;

implementation

uses
  Runtime.Atomic,
  Kernel.Arch.Cpu,
  Kernel.Arch.ProcessorBlock,
  Kernel.Threads;

const
  LockIsFree = 0;
  LockIsHeld = 1;
  { Waiting rounds before a lock is taken anyway during a panic (a few
    milliseconds at most on any processor). }
  PanicSpinLimit = 4 * 1000 * 1000;

var
  SpinLocksBreakable: Boolean = False;
  SpinLockAccounting: Boolean = False;

procedure StartSpinLockAccounting;
begin
  SpinLockAccounting := True;
end;

procedure CountHeldSpinLock(Delta: LongInt); inline;
var
  Thread: PThreadControlBlock;
begin
  if not SpinLockAccounting then
    Exit;
  Thread := PThreadControlBlock(ArchCurrentThreadBlock);
  if Thread <> nil then
    Inc(Thread^.HeldSpinLocks, Delta);
end;

procedure BreakSpinLocksForPanic;
begin
  SpinLocksBreakable := True;
end;

procedure InitializeSpinLock(out Lock: TSpinLock);
begin
  Lock.State := LockIsFree;
end;

function TryAcquireSpinLockAtCurrentLevel(var Lock: TSpinLock): Boolean;
begin
  Result := AtomicExchange(Lock.State, LockIsHeld) = LockIsFree;
end;

procedure AcquireSpinLockAtCurrentLevel(var Lock: TSpinLock);
var
  Rounds: LongWord;
begin
  Rounds := 0;
  while not TryAcquireSpinLockAtCurrentLevel(Lock) do
  begin
    { Wait with plain reads so the cache line is not bounced between
      processors while another one holds the lock. }
    while AtomicLoad(Lock.State) <> LockIsFree do
    begin
      CpuRelax;
      if SpinLocksBreakable then
      begin
        Inc(Rounds);
        if Rounds >= PanicSpinLimit then
        begin
          AtomicStore(Lock.State, LockIsHeld);
          Exit;
        end;
      end;
    end;
  end;
end;

procedure ReleaseSpinLockAtCurrentLevel(var Lock: TSpinLock);
begin
  AtomicStore(Lock.State, LockIsFree);
end;

function AcquireSpinLockAtLevel(var Lock: TSpinLock; Level: TPriorityLevel): TPriorityLevel;
begin
  Result := RaisePriorityLevel(Level);
  AcquireSpinLockAtCurrentLevel(Lock);
  CountHeldSpinLock(1);
end;

function AcquireSpinLock(var Lock: TSpinLock): TPriorityLevel;
begin
  Result := AcquireSpinLockAtLevel(Lock, DispatchLevel);
end;

procedure ReleaseSpinLock(var Lock: TSpinLock; PreviousLevel: TPriorityLevel);
begin
  CountHeldSpinLock(-1);
  ReleaseSpinLockAtCurrentLevel(Lock);
  LowerPriorityLevel(PreviousLevel);
end;

function SpinLockIsHeld(var Lock: TSpinLock): Boolean;
begin
  Result := AtomicLoad(Lock.State) <> LockIsFree;
end;

end.
