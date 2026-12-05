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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  Locks for threads of one process.

  A lock is one 32-bit word: 0 when free, else the id of the thread that
  holds it (with AddressLockWaiters set while others wait in the
  kernel). Taking a free lock and releasing an uncontended one are a
  single compare and exchange in user mode; only when that fails does
  the kernel step in (CallLockAddress, CallUnlockAddress). Since the
  word names the owner, a thread waiting for the lock lends the owner
  its priority until it releases it (priority inheritance): a busy
  thread of middling priority cannot keep a low-priority holder - and
  through it the waiter - off the processor. A lock whose holder ended
  is taken over by the next thread that asks for it.

  A lock must be released by the thread that took it. Locks are not
  recursive: a thread that takes a lock it already holds waits forever.
}
unit Sys.Locks;

{$mode objfpc}
{$ifdef CPUX86_64}
{$asmmode intel}
{$endif}

interface

type
  TLock = record
    State: LongInt;
  end;
  PLock = ^TLock;

{ A lock that is all zero is a valid free lock, so global locks need no
  initialization. }
procedure InitializeLock(out Lock: TLock);
procedure AcquireLock(var Lock: TLock);
{ Takes the lock only if it is free; True if it did. }
function TryAcquireLock(var Lock: TLock): Boolean;
procedure ReleaseLock(var Lock: TLock);

{ Atomic operations on 32-bit words. }
{ Stores NewValue if Target equals Comparand; returns the old value. }
function AtomicCompareExchange32(var Target: LongInt; NewValue, Comparand: LongInt): LongInt;
{ Stores NewValue and returns the old value. }
function AtomicExchange32(var Target: LongInt; NewValue: LongInt): LongInt;
{ Adds Amount and returns the new value. }
function AtomicAdd32(var Target: LongInt; Amount: LongInt): LongInt;

implementation

uses
  Abi.SystemCalls;

const
  LockFree = 0;

{ The word naming the calling thread as a lock's holder; 0 if its id
  does not fit (then the kernel does every step). }
function OwnerWord: LongInt; inline;
var
  Id: QWord;
begin
  Id := CurrentThreadId;
  if (Id = 0) or (Id > AddressLockOwnerMask) then
    Result := 0
  else
    Result := LongInt(Id);
end;

{$ifdef CPUX86_64}
function AtomicCompareExchange32(var Target: LongInt; NewValue, Comparand: LongInt): LongInt;
  assembler; nostackframe;
asm
  { Target in RDI, NewValue in ESI, Comparand in EDX. }
  mov eax, edx
  lock cmpxchg dword ptr [rdi], esi
end;

function AtomicExchange32(var Target: LongInt; NewValue: LongInt): LongInt;
  assembler; nostackframe;
asm
  mov eax, esi
  xchg dword ptr [rdi], eax
end;

function AtomicAdd32(var Target: LongInt; Amount: LongInt): LongInt; assembler; nostackframe;
asm
  mov eax, esi
  lock xadd dword ptr [rdi], eax
  add eax, esi
end;
{$else}
{ Other processors: the runtime's interlocked operations (exclusive
  load and store pairs on AArch64), which are full barriers. }
function AtomicCompareExchange32(var Target: LongInt; NewValue, Comparand: LongInt): LongInt;
begin
  Result := System.InterlockedCompareExchange(Target, NewValue, Comparand);
end;

function AtomicExchange32(var Target: LongInt; NewValue: LongInt): LongInt;
begin
  Result := System.InterlockedExchange(Target, NewValue);
end;

function AtomicAdd32(var Target: LongInt; Amount: LongInt): LongInt;
begin
  Result := System.InterlockedExchangeAdd(Target, Amount) + Amount;
end;
{$endif}

procedure InitializeLock(out Lock: TLock);
begin
  Lock.State := LockFree;
end;

function TryAcquireLock(var Lock: TLock): Boolean;
var
  Me: LongInt;
begin
  Me := OwnerWord;
  if Me = 0 then
    Exit(SystemCall(CallLockAddress, QWord(@Lock.State), 0, 0, 0, 0, 0) = 0);
  Result := AtomicCompareExchange32(Lock.State, Me, LockFree) = LockFree;
end;

{ A lock that cannot be had (the caller holds it already): waits for
  ever, as a thread that takes its own lock again always did. }
procedure WaitForever(var Lock: TLock);
var
  Nobody: LongInt;
begin
  Nobody := 0;
  while True do
    SystemCall(CallWaitOnAddress, QWord(@Nobody), 0, QWord(InfiniteWait), 0, 0, 0);
end;

procedure AcquireLock(var Lock: TLock);
var
  Me: LongInt;
  Status: Int64;
begin
  Me := OwnerWord;
  if (Me <> 0) and (AtomicCompareExchange32(Lock.State, Me, LockFree) = LockFree) then
    Exit;
  { Contended: the kernel queues the caller and lends the holder its
    priority until the lock is handed over. Asked to stop or end
    meanwhile (ErrorInterrupted), it asks again once it goes on. }
  repeat
    Status := SystemCall(CallLockAddress, QWord(@Lock.State), QWord(InfiniteWait), 0, 0, 0, 0);
    if Status = -ErrorDeadlock then
      WaitForever(Lock);
    { Out of memory for the kernel's record of the lock, say: again in
      a moment. }
    if (Status <> 0) and (Status <> -ErrorInterrupted) then
      SystemCall(CallSleep, 1, 0, 0, 0, 0, 0);
  until Status = 0;
end;

procedure ReleaseLock(var Lock: TLock);
var
  Me: LongInt;
begin
  Me := OwnerWord;
  if (Me <> 0) and (AtomicCompareExchange32(Lock.State, LockFree, Me) = Me) then
    Exit;
  { Others wait (or the kernel took it for this thread): the kernel
    hands it to the most important of them. }
  SystemCall(CallUnlockAddress, QWord(@Lock.State), 0, 0, 0, 0, 0);
end;

end.
