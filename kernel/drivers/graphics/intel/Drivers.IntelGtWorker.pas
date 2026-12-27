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
  The GT worker (docs/architecture/intel-graphics.md, "Submission"): the GT's own thread,
  for what timers and interrupts find at dispatch level but must be done
  at passive level - an engine reset asked for (a preemption timeout, a
  CSB event that does not fit), the contexts an engine let go
  (dereferenced, which may free their GGTT memory), and the periodic
  GT housekeeping (Drivers.IntelGtPower's frequency and idle checks).
  Woken by Gpu^.WorkerWakeup, and every PeriodMilliseconds anyway.
}
unit Drivers.IntelGtWorker;

{$mode objfpc}

interface

uses
  Drivers.IntelGpuState;

type
  { Called on every round of the worker (passive level). }
  TIntelGtHousekeeping = procedure(Gpu: PIntelGpu);

{ Starts the worker; Housekeeping may be nil. False (logged) if no
  thread could be made. }
function StartIntelGtWorker(Gpu: PIntelGpu; Housekeeping: TIntelGtHousekeeping): Boolean;

implementation

uses
  Kernel.LedgerOwners,
  Kernel.Events,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Processes.Thread,
  Debug.Output,
  Drivers.IntelEngineTypes,
  Drivers.IntelEngineReset,
  Drivers.IntelExeclists;

const
  PeriodMilliseconds = 50;
  WorkerPriority = 13;

var
  HousekeepingRoutine: TIntelGtHousekeeping;

procedure ServeEngine(Gpu: PIntelGpu; Engine: PIntelEngine);
var
  PreviousLevel: TPriorityLevel;
  Reset: Boolean;
  Reason: PChar;
begin
  if not Engine^.Started then
    Exit;
  ReleaseIntelEngineContexts(Gpu, Engine);
  PreviousLevel := AcquireSpinLock(Engine^.Lock);
  Reset := Engine^.ResetRequested;
  Reason := Engine^.ResetReason;
  ReleaseSpinLock(Engine^.Lock, PreviousLevel);
  if Reset then
  begin
    DebugBeginMessage;
    DebugWriteTag('intel');
    DebugWrite(Engine^.Name);
    DebugWrite(': reset asked: ');
    DebugWriteLine(Reason);
    DebugEndMessage;
    ResetIntelEngine(Gpu, Engine);
    ReleaseIntelEngineContexts(Gpu, Engine);
  end;
end;

procedure RunWorker(Context: Pointer);
var
  Gpu: PIntelGpu;
  Index: LongInt;
begin
  Gpu := PIntelGpu(Context);
  while True do
  begin
    WaitForEventWithOptions(Gpu^.WorkerWakeup, PeriodMilliseconds, False);
    if Gpu^.ThreadsStopping then
      Break;
    for Index := 0 to MaximumIntelEngines - 1 do
      ServeEngine(Gpu, @Gpu^.Engines[Index]);
    if Assigned(HousekeepingRoutine) then
      HousekeepingRoutine(Gpu);
  end;
  EnterLedgerOwner(LedgerOwnerKernel);
  SignalEvent(Gpu^.WorkerEnded);
end;

function StartIntelGtWorker(Gpu: PIntelGpu; Housekeeping: TIntelGtHousekeeping): Boolean;
begin
  HousekeepingRoutine := Housekeeping;
  InitializeEvent(Gpu^.WorkerWakeup, EventKindSynchronization, False);
  InitializeEvent(Gpu^.WorkerEnded, EventKindNotification, False);
  Result := CreateSystemThread(@RunWorker, Gpu, WorkerPriority, 'IntelGtWorker', False) <> nil;
  Gpu^.WorkerRunning := Result;
  if not Result then
  begin
    DebugBeginMessage;
    DebugWriteTag('intel');
    DebugWriteLine('no thread for the GT worker: resets asked by timers will not happen');
    DebugEndMessage;
  end;
end;

end.
