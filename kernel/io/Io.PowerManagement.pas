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
  Power handlers: what each part of the system does around suspend to
  RAM and suspend to idle.

  Suspend to RAM turns every device off, and waking resets them: only
  memory keeps its contents. Each part that owns hardware (PCI, drivers,
  frameworks) registers a handler with a suspend routine (quiet the
  hardware: no requests in flight, nothing running) and a resume
  routine (set the hardware up again from what memory still holds), and
  a stage saying where in the order it belongs. Io.DeviceSleep runs
  them: a handler registered while a driver starts a device node runs
  in that node's place in the tree's order, the rest by stage
  (Services first on suspend, Platform last; resume the other way
  round).
}
unit Io.PowerManagement;

{$mode objfpc}

interface

const
  { Resume order (suspend runs the other way round). }
  PowerStagePlatform = 0;    { PCI configuration space, message interrupts }
  PowerStageFirmware = 1;    { ACPI }
  PowerStageBuses = 2;       { controllers others sit on (USB) }
  PowerStageDevices = 3;     { drivers }
  PowerStageServices = 4;    { frameworks above drivers (audio, block I/O) }

type
  TPowerRoutine = procedure(Context: Pointer);
  { What the handlers are about to go through: suspend to RAM turns the
    devices off (waking resets them); suspend to idle keeps their power
    (a driver may put its device in a low power state itself, and the
    firmware's _PTS and _WAK are not run). }
  TSuspendKind = (SuspendKindRam, SuspendKindIdle);

{ A handler registered while a driver starts a device node (the current
  ledger owner is the node) is the node's: system sleep runs it in the
  node's place in the tree and link order (Io.DeviceSleep), and the
  node's driver removal drops it (UnregisterPowerHandlersOf). }
procedure RegisterPowerHandler(Name: PChar; Stage: Integer; Suspend, Resume: TPowerRoutine; Context: Pointer);
{ Drops Owner's handlers (a driver's removal: Io.DeviceStopping). How
  many there were. }
function UnregisterPowerHandlersOf(Owner: LongWord): Integer;
{ Drops the handlers with Context (a driver letting go of one of its
  instances before its node's removal). How many there were. Passive
  level, not from a handler. }
function UnregisterPowerHandlersWith(Context: Pointer): Integer;

{ For Io.DeviceSleep: the handlers in registration order. }
function PowerHandlerCount: Integer;
function PowerHandlerStage(Index: Integer): Integer;
function PowerHandlerOwner(Index: Integer): LongWord;
function PowerHandlerName(Index: Integer): PChar;
procedure RunPowerHandlerSuspend(Index: Integer);
procedure RunPowerHandlerResume(Index: Integer);
{ Io.DeviceSleep's bracket around the phases (DevicesAreSuspended). }
procedure NoteDevicesSuspended(Value: Boolean);

type
  { The driver hosts' system suspend (Relay.SystemPower): before
    programs are frozen, and after they are thawed. }
  THostSuspendRoutine = function: Boolean;
  THostResumeRoutine = procedure;

procedure SetHostPowerRoutines(Suspend: THostSuspendRoutine; Resume: THostResumeRoutine);
{ The suspend threads': nothing when no relay registered the routines. }
function SuspendDriverHosts: Boolean;
procedure ResumeDriverHosts;

{ Set before Io.DeviceSleep.SuspendDevices; the handlers ask SuspendingToIdle. }
procedure SetSuspendKind(Kind: TSuspendKind);
function SuspendingToIdle: Boolean;
{ True from the start of Io.DeviceSleep's suspend phase to the end of
  its resume: kernel threads that keep running through suspend
  to idle (the platform thread's polling) leave the devices alone. }
function DevicesAreSuspended: Boolean;

implementation

uses
  Runtime.Memory,
  Kernel.LedgerOwners,
  Kernel.Mutex,
  Debug.Output;

const
  MaximumHandlers = 64;

type
  TPowerHandler = record
    Name: PChar;
    Stage: Integer;
    Suspend: TPowerRoutine;
    Resume: TPowerRoutine;
    Context: Pointer;
    Owner: LongWord;
  end;

var
  { Registering and dropping handlers (drivers start and stop while the
    system runs). }
  HandlerLock: TMutex;
  HandlerLockReady: Boolean;
  Handlers: array[0..MaximumHandlers - 1] of TPowerHandler;
  HandlerCount: Integer;
  CurrentKind: TSuspendKind = SuspendKindRam;
  Suspended: Boolean = False;

var
  HostSuspend: THostSuspendRoutine;
  HostResume: THostResumeRoutine;

procedure SetHostPowerRoutines(Suspend: THostSuspendRoutine; Resume: THostResumeRoutine);
begin
  HostSuspend := Suspend;
  HostResume := Resume;
end;

function SuspendDriverHosts: Boolean;
begin
  Result := True;
  if Assigned(HostSuspend) then
    Result := HostSuspend();
end;

procedure ResumeDriverHosts;
begin
  if Assigned(HostResume) then
    HostResume();
end;

function DevicesAreSuspended: Boolean;
begin
  Result := Suspended;
end;

procedure SetSuspendKind(Kind: TSuspendKind);
begin
  CurrentKind := Kind;
end;

function SuspendingToIdle: Boolean;
begin
  Result := CurrentKind = SuspendKindIdle;
end;

procedure EnsureHandlerLock;
begin
  if not HandlerLockReady then
  begin
    InitializeMutex(HandlerLock);
    HandlerLockReady := True;
  end;
end;

procedure RegisterPowerHandler(Name: PChar; Stage: Integer; Suspend, Resume: TPowerRoutine; Context: Pointer);
begin
  EnsureHandlerLock;
  AcquireMutex(HandlerLock);
  if HandlerCount = MaximumHandlers then
  begin
    DebugBeginMessage;
    DebugWriteTag('power');
    DebugWrite('too many power handlers: ');
    DebugWriteLine(Name);
    DebugEndMessage;
    ReleaseMutex(HandlerLock);
    Exit;
  end;
  Handlers[HandlerCount].Name := Name;
  Handlers[HandlerCount].Stage := Stage;
  Handlers[HandlerCount].Suspend := Suspend;
  Handlers[HandlerCount].Resume := Resume;
  Handlers[HandlerCount].Context := Context;
  Handlers[HandlerCount].Owner := CurrentLedgerOwner;
  Inc(HandlerCount);
  ReleaseMutex(HandlerLock);
end;

{ The entries past Count left by a compaction: cleared, so no copy of a
  dropped handler's routines stays behind (the reference scan at a
  module's unload, Modules.References, would take it for one in use). }
procedure ClearHandlersFrom(Count: Integer);
begin
  while Count < HandlerCount do
  begin
    ZeroMemory(@Handlers[Count], SizeOf(Handlers[Count]));
    Inc(Count);
  end;
end;

function UnregisterPowerHandlersOf(Owner: LongWord): Integer;
var
  Index: Integer;
  Kept: Integer;
begin
  Result := 0;
  if Owner = LedgerOwnerKernel then
    Exit;
  EnsureHandlerLock;
  AcquireMutex(HandlerLock);
  Kept := 0;
  for Index := 0 to HandlerCount - 1 do
    if Handlers[Index].Owner = Owner then
      Inc(Result)
    else
    begin
      Handlers[Kept] := Handlers[Index];
      Inc(Kept);
    end;
  ClearHandlersFrom(Kept);
  HandlerCount := Kept;
  ReleaseMutex(HandlerLock);
end;

function UnregisterPowerHandlersWith(Context: Pointer): Integer;
var
  Index: Integer;
  Kept: Integer;
begin
  Result := 0;
  if Context = nil then
    Exit;
  EnsureHandlerLock;
  AcquireMutex(HandlerLock);
  Kept := 0;
  for Index := 0 to HandlerCount - 1 do
    if Handlers[Index].Context = Context then
      Inc(Result)
    else
    begin
      Handlers[Kept] := Handlers[Index];
      Inc(Kept);
    end;
  ClearHandlersFrom(Kept);
  HandlerCount := Kept;
  ReleaseMutex(HandlerLock);
end;

function PowerHandlerCount: Integer;
begin
  Result := HandlerCount;
end;

function PowerHandlerStage(Index: Integer): Integer;
begin
  Result := Handlers[Index].Stage;
end;

function PowerHandlerOwner(Index: Integer): LongWord;
begin
  Result := Handlers[Index].Owner;
end;

function PowerHandlerName(Index: Integer): PChar;
begin
  Result := Handlers[Index].Name;
end;

procedure RunPowerHandlerSuspend(Index: Integer);
begin
  if Assigned(Handlers[Index].Suspend) then
    Handlers[Index].Suspend(Handlers[Index].Context);
end;

procedure RunPowerHandlerResume(Index: Integer);
begin
  if Assigned(Handlers[Index].Resume) then
    Handlers[Index].Resume(Handlers[Index].Context);
end;

procedure NoteDevicesSuspended(Value: Boolean);
begin
  Suspended := Value;
end;

end.
