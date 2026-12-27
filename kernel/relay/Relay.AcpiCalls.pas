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
  The ACPI work of user-mode drivers' grants (a device's methods, its
  _DSM, its power state: Relay.AcpiGrant) runs AML, which needs a large
  stack and the interpreter's lock; a driver host's thread in a system
  call has neither. So it is done by one kernel thread ("RelayAcpi",
  256 KiB of stack, made at the first call and kept), one call at a
  time, the caller waiting for its call to be done. A call's record is
  the caller's (on its stack): the caller waits until the thread is
  through with it, whatever happens to its process meanwhile.
}
unit Relay.AcpiCalls;

{$mode objfpc}

interface

type
  TAcpiCallRoutine = procedure(Context: Pointer);

{ Runs Routine(Context) on the ACPI thread with the interpreter's lock
  held, and returns when it ran; False if the thread could not be made. }
function RunAcpiCall(Routine: TAcpiCallRoutine; Context: Pointer): Boolean;

implementation

uses
  Kernel.Events,
  Kernel.Mutex,
  Kernel.LedgerOwners,
  Processes.Thread,
  Io.AcpiNamespace;

const
  AcpiThreadStack = 256 * 1024;
  AcpiThreadPriority = 12;

type
  PAcpiCall = ^TAcpiCall;
  TAcpiCall = record
    Routine: TAcpiCallRoutine;
    Context: Pointer;
    Done: TEvent;
  end;

var
  { One call at a time: taken by the caller from handing the call over
    to its end. }
  CallLock: TMutex;
  Wanted: TEvent;
  Current: PAcpiCall;
  Started: Boolean = False;
  StartLock: TMutex;
  StartLockReady: Boolean = False;

procedure AcpiThreadMain(Context: Pointer);
var
  Call: PAcpiCall;
begin
  repeat
    WaitForEvent(Wanted);
    Call := Current;
    if Call = nil then
      Continue;
    LockAmlInterpreter;
    Call^.Routine(Call^.Context);
    UnlockAmlInterpreter;
    Current := nil;
    SignalEvent(Call^.Done);
  until False;
end;

function EnsureThread: Boolean;
var
  PreviousOwner: TLedgerOwner;
begin
  if Started then
    Exit(True);
  if not StartLockReady then
  begin
    InitializeMutex(StartLock);
    StartLockReady := True;
  end;
  AcquireMutex(StartLock);
  if not Started then
  begin
    InitializeMutex(CallLock);
    InitializeEvent(Wanted, EventKindSynchronization, False);
    { The thread is the kernel's (it serves every relay). }
    PreviousOwner := EnterLedgerOwner(LedgerOwnerKernel);
    Started := CreateSystemThread(@AcpiThreadMain, nil, AcpiThreadPriority, 'RelayAcpi', False,
      AcpiThreadStack) <> nil;
    LeaveLedgerOwner(PreviousOwner);
  end;
  ReleaseMutex(StartLock);
  Result := Started;
end;

function RunAcpiCall(Routine: TAcpiCallRoutine; Context: Pointer): Boolean;
var
  Call: TAcpiCall;
begin
  Result := EnsureThread;
  if not Result then
    Exit;
  Call.Routine := Routine;
  Call.Context := Context;
  InitializeEvent(Call.Done, EventKindNotification, False);
  AcquireMutex(CallLock);
  Current := @Call;
  SignalEvent(Wanted);
  WaitForEvent(Call.Done);
  ReleaseMutex(CallLock);
end;

end.
