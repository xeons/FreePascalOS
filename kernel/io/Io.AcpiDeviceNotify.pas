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
  Device notify handlers for drivers (Linux's acpi_install_notify_handler
  with ACPI_DEVICE_NOTIFY, acpi_dev_install_notify_handler): a driver
  installs a routine for its device's namespace node, and a Notify of
  that node (values 80h and up, the device's own) runs the routine on
  the "AcpiNotify" thread, as Linux runs notify handlers on its kacpi
  notify workqueue. The Notify itself happens while AML runs (the
  interpreter's lock held, Io.AcpiEvents): it is only queued there, so
  the routine may log, evaluate AML, report input and wait. Passive
  level for install and removal.
}
unit Io.AcpiDeviceNotify;

{$mode objfpc}

interface

type
  { Value: the Notify value. On the AcpiNotify thread. }
  TAcpiDeviceNotifyRoutine = procedure(Context: Pointer; Value: LongWord);

{ From a driver's registration (before the ACPI events start): the
  Notify handler is registered once. }
procedure PrepareAcpiDeviceNotify;
{ False if the table is full or Node has a handler already. }
function InstallAcpiDeviceNotify(Node: Pointer; Routine: TAcpiDeviceNotifyRoutine; Context: Pointer): Boolean;
{ After it returns no routine of Node's runs any more. }
procedure RemoveAcpiDeviceNotify(Node: Pointer);

implementation

uses
  Runtime.Atomic,
  Kernel.Events,
  Kernel.Mutex,
  Kernel.LedgerOwners,
  Processes.Thread,
  Io.AcpiNamespace,
  Io.AcpiEvents;

const
  MaximumHandlers = 24;
  QueueLength = 64;
  DeviceNotifyFirst = $80;
  NotifyPriority = 18;
  NotifyStackSize = 256 * 1024;

type
  THandler = record
    Node: Pointer;
    Routine: TAcpiDeviceNotifyRoutine;
    Context: Pointer;
  end;

  TQueued = record
    Node: Pointer;
    Value: LongWord;
  end;

var
  { Read by Notify; written under the interpreter's lock. }
  Handlers: array[0..MaximumHandlers - 1] of THandler;
  Queue: array[0..QueueLength - 1] of TQueued;
  QueueHead: PtrUInt;
  QueueTail: PtrUInt;
  Work: TEvent;
  { Held while a routine runs, so removal waits for it. }
  RunLock: TMutex;
  Prepared: Boolean;
  Started: Boolean;

function NoteDeviceNotify(Node: Pointer; Value: QWord): Boolean;
var
  Index: Integer;
  Head: PtrUInt;
begin
  Result := False;
  if Value < DeviceNotifyFirst then
    Exit;
  for Index := 0 to MaximumHandlers - 1 do
    if (Handlers[Index].Node = Node) and Assigned(Handlers[Index].Routine) then
      Result := True;
  if not Result then
    Exit;
  Head := AtomicLoad(QueueHead);
  if Head - AtomicLoad(QueueTail) >= QueueLength then
    Exit;
  Queue[Head mod QueueLength].Node := Node;
  Queue[Head mod QueueLength].Value := LongWord(Value);
  AtomicStore(QueueHead, Head + 1);
  SignalEvent(Work);
end;

procedure RunQueued(Node: Pointer; Value: LongWord);
var
  Index: Integer;
  Routine: TAcpiDeviceNotifyRoutine;
  Context: Pointer;
begin
  AcquireMutex(RunLock);
  Routine := nil;
  Context := nil;
  LockAmlInterpreter;
  for Index := 0 to MaximumHandlers - 1 do
    if Handlers[Index].Node = Node then
    begin
      Routine := Handlers[Index].Routine;
      Context := Handlers[Index].Context;
    end;
  UnlockAmlInterpreter;
  if Assigned(Routine) then
    Routine(Context, Value);
  ReleaseMutex(RunLock);
end;

procedure RunAcpiNotify(Context: Pointer);
var
  Tail: PtrUInt;
  Node: Pointer;
  Value: LongWord;
begin
  while True do
  begin
    WaitForEvent(Work);
    Tail := AtomicLoad(QueueTail);
    while Tail <> AtomicLoad(QueueHead) do
    begin
      Node := Queue[Tail mod QueueLength].Node;
      Value := Queue[Tail mod QueueLength].Value;
      Inc(Tail);
      AtomicStore(QueueTail, Tail);
      RunQueued(Node, Value);
    end;
  end;
end;

procedure PrepareAcpiDeviceNotify;
begin
  if Prepared then
    Exit;
  Prepared := True;
  InitializeEvent(Work, EventKindSynchronization, False);
  InitializeMutex(RunLock);
  RegisterNotifyHandler(@NoteDeviceNotify);
end;

procedure EnsureStarted;
var
  Previous: TLedgerOwner;
begin
  PrepareAcpiDeviceNotify;
  if Started then
    Exit;
  { The kernel's thread, though the first driver to install a handler
    starts it: it outlives that driver's stop. }
  Previous := EnterLedgerOwner(LedgerOwnerKernel);
  Started := CreateSystemThread(@RunAcpiNotify, nil, NotifyPriority, 'AcpiNotify', False, NotifyStackSize) <> nil;
  LeaveLedgerOwner(Previous);
end;

function InstallAcpiDeviceNotify(Node: Pointer; Routine: TAcpiDeviceNotifyRoutine; Context: Pointer): Boolean;
var
  Index: Integer;
  Free: Integer;
begin
  Result := False;
  if Node = nil then
    Exit;
  EnsureStarted;
  if not Started then
    Exit;
  LockAmlInterpreter;
  Free := -1;
  for Index := MaximumHandlers - 1 downto 0 do
  begin
    if Handlers[Index].Node = Node then
    begin
      UnlockAmlInterpreter;
      Exit;
    end;
    if Handlers[Index].Node = nil then
      Free := Index;
  end;
  if Free >= 0 then
  begin
    Handlers[Free].Routine := Routine;
    Handlers[Free].Context := Context;
    Handlers[Free].Node := Node;
    Result := True;
  end;
  UnlockAmlInterpreter;
end;

procedure RemoveAcpiDeviceNotify(Node: Pointer);
var
  Index: Integer;
begin
  if not Started then
    Exit;
  LockAmlInterpreter;
  for Index := 0 to MaximumHandlers - 1 do
    if Handlers[Index].Node = Node then
    begin
      Handlers[Index].Node := nil;
      Handlers[Index].Routine := nil;
      Handlers[Index].Context := nil;
    end;
  UnlockAmlInterpreter;
  { A routine running now ends before this returns. }
  AcquireMutex(RunLock);
  ReleaseMutex(RunLock);
end;

end.
