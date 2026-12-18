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
  System calls for threads and thread synchronization (40-49 in
  Abi.SystemCalls): creating, ending and waiting for threads, the thread
  pointer, and waiting on an address (the kernel half of user-mode
  locks, see Processes.AddressWait).

  A thread handle refers to a thread of the calling process; closing it
  does not affect the thread.
}
unit Processes.ThreadCalls;

{$mode objfpc}

interface

procedure InitializeThreadCalls;

function PerformCreateThread(EntryPoint, Argument, StackSize: QWord): Int64;
procedure PerformExitThread(ExitCode: QWord);
function PerformWaitForThread(Handle: Int64; Timeout: Int64; ExitCodeAddress: QWord): Int64;
function PerformSetThreadPointer(Address: QWord): Int64;
function PerformGetThreadId(Handle: Int64): Int64;
function PerformWaitOnAddress(Address: QWord; ExpectedValue: QWord; Timeout: Int64): Int64;
function PerformWaitOnAddressFor(Address: QWord; ExpectedValue: QWord; Nanoseconds: Int64): Int64;
function PerformSleepFor(Nanoseconds: QWord; RemainingAddress: QWord): Int64;
function PerformWakeAddress(Address: QWord; Count: QWord): Int64;
function PerformLockAddress(Address: QWord; Timeout: Int64): Int64;
function PerformUnlockAddress(Address: QWord): Int64;

implementation

uses
  Abi.SystemCalls,
  Memory.Layout,
  Memory.Arch.PageTables,
  Kernel.Arch.Cpu,
  Kernel.Arch.ContextSwitch,
  Kernel.Mutex,
  Kernel.Scheduler,
  Kernel.Clock,
  Objects.Manager,
  Processes.Process,
  Processes.AddressSpace,
  Processes.UserRegions,
  Processes.Handles,
  Processes.Thread,
  Processes.UserThread,
  Processes.UserProcess,
  Processes.UserAccess,
  Processes.AddressWait,
  Processes.AddressLocks;

const
  { Where a new thread's stack ends: the entry point is entered as if
    called, so the stack pointer is 8 bytes off 16-byte alignment, and
    those 8 bytes hold a zero return address. }
  EntryStackOffset = 8;

function Failure(Error: LongInt): Int64;
begin
  Result := -Int64(Error);
end;

function KernelTimeoutFrom(Timeout: Int64): QWord;
begin
  if Timeout < 0 then
    Result := InfiniteTimeout
  else
    Result := QWord(Timeout);
end;

procedure InitializeThreadCalls;
begin
  InitializeAddressWaits;
  InitializeAddressLocks;
end;

{ Returns a referenced thread, or nil if Handle is not a thread handle. }
function ReferenceThreadHandle(Handle: Int64): PThread;
var
  Caller: PProcess;
  Kind: THandleKind;
  ObjectBody: Pointer;
begin
  Caller := CurrentProcess;
  AcquireMutex(Caller^.Lock);
  if LookupHandle(Caller^.Handles, Handle, Kind, ObjectBody) and (Kind = HandleKindThread) then
    ReferenceObject(ObjectBody)
  else
    ObjectBody := nil;
  ReleaseMutex(Caller^.Lock);
  Result := PThread(ObjectBody);
end;

function PerformCreateThread(EntryPoint, Argument, StackSize: QWord): Int64;
var
  Process: PProcess;
  StackStart: QWord;
  Thread: PThread;
  Error: LongInt;
  Handle: Integer;
begin
  Process := CurrentProcess;
  if (EntryPoint = 0) or (EntryPoint >= UserSpaceLimit) then
    Exit(Failure(ErrorInvalidArgument));
  if StackSize = 0 then
    StackSize := DefaultThreadStackSize;
  if StackSize > MaximumThreadStackSize then
    Exit(Failure(ErrorInvalidArgument));
  StackSize := RoundUpToPage(StackSize);

  { The handle first: a thread, once started, cannot be taken back, so
    the call must not fail after it. }
  AcquireMutex(Process^.Lock);
  Handle := ReserveHandle(Process^.Handles);
  ReleaseMutex(Process^.Lock);
  if Handle < 0 then
    Exit(Failure(ErrorTooManyHandles));
  Error := AllocateGuardedUserMemory(Process^.AddressSpace, StackSize, RegionKindStack, StackStart);
  if Error = ErrorNone then
  begin
    Error := StartUserThread(Process, EntryPoint, StackStart + StackSize - EntryStackOffset, Argument,
      StackStart, @Process^.Name[0], True, Thread);
    if Error <> ErrorNone then
      ReleaseUserRegion(Process^.AddressSpace, StackStart);
  end;
  AcquireMutex(Process^.Lock);
  if Error = ErrorNone then
    FillReservedHandle(Process^.Handles, Handle, HandleKindThread, Thread)
  else
    CancelReservedHandle(Process^.Handles, Handle);
  ReleaseMutex(Process^.Lock);
  if Error <> ErrorNone then
    Exit(Failure(Error));
  DereferenceObject(Thread);
  Result := Handle;
end;

procedure PerformExitThread(ExitCode: QWord);
begin
  ExitCurrentThread(LongInt(ExitCode));
end;

function PerformWaitForThread(Handle: Int64; Timeout: Int64; ExitCodeAddress: QWord): Int64;
var
  Thread: PThread;
  ExitCode: LongInt;
  Error: LongInt;
begin
  Thread := ReferenceThreadHandle(Handle);
  if Thread = nil then
    Exit(Failure(ErrorBadHandle));
  { Waiting for oneself would never end. }
  if Thread = CurrentThreadObject then
    Error := ErrorInvalidArgument
  else
    Error := WaitForThreadExit(Thread, KernelTimeoutFrom(Timeout), ExitCode);
  DereferenceObject(Thread);
  if (Error = ErrorNone) and (ExitCodeAddress <> 0) then
    Error := CopyToUser(ExitCodeAddress, @ExitCode, SizeOf(ExitCode));
  if Error <> ErrorNone then
    Exit(Failure(Error));
  Result := 0;
end;

function PerformSetThreadPointer(Address: QWord): Int64;
var
  WereEnabled: Boolean;
begin
  if Address >= UserSpaceLimit then
    Exit(Failure(ErrorInvalidArgument));
  { Together, so a switch never sees one without the other. }
  WereEnabled := SaveAndDisableInterrupts;
  CurrentThread^.UserThreadPointer := Address;
  ArchSetUserThreadPointer(Address);
  RestoreInterrupts(WereEnabled);
  Result := 0;
end;

function PerformGetThreadId(Handle: Int64): Int64;
var
  Thread: PThread;
begin
  if Handle = CurrentThreadHandle then
    Exit(Int64(CurrentThread^.ThreadId));
  Thread := ReferenceThreadHandle(Handle);
  if Thread = nil then
    Exit(Failure(ErrorBadHandle));
  Result := Int64(Thread^.ControlBlock.ThreadId);
  DereferenceObject(Thread);
end;

function PerformWaitOnAddress(Address: QWord; ExpectedValue: QWord; Timeout: Int64): Int64;
begin
  if Address >= UserSpaceLimit then
    Exit(Failure(ErrorBadAddress));
  Result := -Int64(WaitOnAddress(CurrentProcess^.AddressSpace, Address, LongWord(ExpectedValue),
    KernelTimeoutFrom(Timeout)));
end;

{ The ClockNanoseconds time Nanoseconds from now (NeverDue if that is
  beyond the clock's range). }
function DeadlineAfterNanoseconds(Nanoseconds: QWord): QWord;
var
  Now: QWord;
begin
  Now := ClockNanoseconds;
  if Nanoseconds >= NeverDue - Now then
    Result := NeverDue
  else
    Result := Now + Nanoseconds;
end;

function PerformWaitOnAddressFor(Address: QWord; ExpectedValue: QWord; Nanoseconds: Int64): Int64;
var
  Deadline: QWord;
begin
  if Address >= UserSpaceLimit then
    Exit(Failure(ErrorBadAddress));
  if Nanoseconds < 0 then
    Deadline := NeverDue
  else
    Deadline := DeadlineAfterNanoseconds(QWord(Nanoseconds));
  Result := -Int64(WaitOnAddressUntil(CurrentProcess^.AddressSpace, Address, LongWord(ExpectedValue), Deadline));
end;

function PerformSleepFor(Nanoseconds: QWord; RemainingAddress: QWord): Int64;
var
  Deadline: QWord;
  Now: QWord;
  Remaining: QWord;
begin
  Deadline := DeadlineAfterNanoseconds(Nanoseconds);
  if SleepAlertableUntil(Deadline) then
    Exit(0);
  Now := ClockNanoseconds;
  Remaining := 0;
  if Deadline > Now then
    Remaining := Deadline - Now;
  if RemainingAddress <> 0 then
  begin
    Result := -Int64(CopyToUser(RemainingAddress, @Remaining, SizeOf(Remaining)));
    if Result <> 0 then
      Exit;
  end;
  Result := Failure(ErrorInterrupted);
end;

function PerformWakeAddress(Address: QWord; Count: QWord): Int64;
begin
  if Address >= UserSpaceLimit then
    Exit(Failure(ErrorBadAddress));
  Result := Int64(WakeAddress(CurrentProcess^.AddressSpace, Address, Count));
end;

function PerformLockAddress(Address: QWord; Timeout: Int64): Int64;
begin
  if Address >= UserSpaceLimit then
    Exit(Failure(ErrorBadAddress));
  Result := -Int64(LockAddress(CurrentProcess, Address, KernelTimeoutFrom(Timeout)));
end;

function PerformUnlockAddress(Address: QWord): Int64;
begin
  if Address >= UserSpaceLimit then
    Exit(Failure(ErrorBadAddress));
  Result := -Int64(UnlockAddress(CurrentProcess, Address));
end;

end.
