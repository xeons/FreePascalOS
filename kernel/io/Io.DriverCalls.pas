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
  Calls into a driver with a deadline (docs/architecture/stop-and-start.md,
  "Deadlines"): the device manager's watchdog on StopDevice and
  RemoveDevice. The routine runs on a worker thread, as the node's
  ledger owner; the caller waits for it at most the deadline. A routine
  that does not return in time is abandoned: its worker stays where it
  is (it never runs another call), the node is failed by the caller,
  and the next call gets a new worker. Correctness beats freeing memory
  (driver-framework-recovery.md, "What cannot be swapped").

  The watchdog hook (SetDriverCallWatchdog) is told of every call that
  missed its deadline: recovery (phase 9) builds on it.
}
unit Io.DriverCalls;

{$mode objfpc}

interface

uses
  Io.DeviceNodes;

const
  { The design's deadline for a stop or a power routine. }
  DriverCallDeadlineMilliseconds = 10000;

type
  { Returns the driver's answer. }
  TDriverCallRoutine = function(Node: PDeviceNode; Argument: PtrInt): Boolean;
  { Node's driver did not return from What within the deadline. }
  TDriverCallWatchdog = procedure(Node: PDeviceNode; What: PChar);
  TDriverCallFaultReport = procedure(Node: PDeviceNode);

{ Runs Routine(Node, Argument) as Node's owner, waits at most
  Milliseconds (a quarter of it for a driver in checking mode). True if
  it returned in time, with its answer in Answer. Passive level; one
  call at a time (the device manager's bind lock serializes them). }
function CallDriverWithDeadline(Routine: TDriverCallRoutine; Node: PDeviceNode; Argument: PtrInt;
  Milliseconds: QWord; What: PChar; out Answer: Boolean): Boolean;
procedure SetDriverCallWatchdog(Watchdog: TDriverCallWatchdog);
{ Told of a call that faulted (unwound at its recovery point). }
procedure SetDriverCallFaultReport(Report: TDriverCallFaultReport);
{ Calls that missed their deadline this boot. }
function AbandonedDriverCallCount: LongWord;

implementation

uses
  Runtime.Atomic,
  Kernel.RecoveryPoints,
  Kernel.Events,
  Kernel.Threads,
  Kernel.LedgerOwners,
  Memory.KernelHeap,
  Processes.Thread;

const
  WorkerPriority = 20;

type
  PDriverCallJob = ^TDriverCallJob;
  TDriverCallJob = record
    Routine: TDriverCallRoutine;
    Node: PDeviceNode;
    Argument: PtrInt;
    Answer: Boolean;
    Finished: TEvent;
    { Set by the caller that stopped waiting: the worker frees the job
      and ends when (if) the routine returns. }
    Abandoned: PtrUInt;
  end;

  PDriverCallWorker = ^TDriverCallWorker;
  TDriverCallWorker = record
    Wake: TEvent;
    Job: PDriverCallJob;
  end;

var
  Worker: PDriverCallWorker;
  Watchdog: TDriverCallWatchdog;
  FaultReport: TDriverCallFaultReport;
  Abandoned: LongWord;

procedure RunJob(Argument: Pointer);
begin
  PDriverCallJob(Argument)^.Answer := PDriverCallJob(Argument)^.Routine(PDriverCallJob(Argument)^.Node,
    PDriverCallJob(Argument)^.Argument);
end;

procedure RunWorker(Context: Pointer);
var
  Current: PDriverCallWorker;
  Job: PDriverCallJob;
  Previous: TLedgerOwner;
  Point: TRecoveryPoint;
begin
  Current := PDriverCallWorker(Context);
  repeat
    WaitForEvent(Current^.Wake);
    Job := Current^.Job;
    if Job = nil then
      Continue;
    Current^.Job := nil;
    Previous := EnterLedgerOwner(LongWord(Job^.Node^.Id));
    { A fault in the routine is unwound here: the call answers False and
      the device goes to the recovery ladder. }
    if not CallWithRecoveryPoint(@RunJob, Job, Point) then
    begin
      Job^.Answer := False;
      SayRecoveredFault(Point, @Job^.Node^.Location[0], 'routine');
      if Assigned(FaultReport) then
        FaultReport(Job^.Node);
    end;
    LeaveLedgerOwner(Previous);
    if AtomicCompareExchange(Job^.Abandoned, 2, 0) <> 0 then
    begin
      { The caller gave up on this call: this worker was replaced, so it
        ends here. }
      FreeKernelMemory(Job);
      Exit;
    end;
    SignalEvent(Job^.Finished);
  until False;
end;

function StartWorker: Boolean;
var
  Previous: TLedgerOwner;
  Created: PDriverCallWorker;
begin
  Previous := EnterLedgerOwner(LedgerOwnerKernel);
  Created := PDriverCallWorker(AllocateZeroedKernelMemory(SizeOf(TDriverCallWorker)));
  if Created <> nil then
  begin
    InitializeEvent(Created^.Wake, EventKindSynchronization, False);
    if CreateSystemThread(@RunWorker, Created, WorkerPriority, 'DriverCalls', False) = nil then
    begin
      FreeKernelMemory(Created);
      Created := nil;
    end;
  end;
  LeaveLedgerOwner(Previous);
  Worker := Created;
  Result := Worker <> nil;
end;

function CallDriverWithDeadline(Routine: TDriverCallRoutine; Node: PDeviceNode; Argument: PtrInt;
  Milliseconds: QWord; What: PChar; out Answer: Boolean): Boolean;
var
  Job: PDriverCallJob;
  Previous: TLedgerOwner;
begin
  Answer := False;
  if (Node^.Driver <> nil) and Node^.Driver^.Checked then
    Milliseconds := Milliseconds div 4;
  if (Worker = nil) and not StartWorker then
  begin
    { No thread to run it on: run it here, with no deadline. }
    Previous := EnterLedgerOwner(LongWord(Node^.Id));
    Answer := Routine(Node, Argument);
    LeaveLedgerOwner(Previous);
    Exit(True);
  end;
  Previous := EnterLedgerOwner(LedgerOwnerKernel);
  Job := PDriverCallJob(AllocateZeroedKernelMemory(SizeOf(TDriverCallJob)));
  LeaveLedgerOwner(Previous);
  if Job = nil then
    Exit(False);
  Job^.Routine := Routine;
  Job^.Node := Node;
  Job^.Argument := Argument;
  InitializeEvent(Job^.Finished, EventKindNotification, False);
  Worker^.Job := Job;
  SignalEvent(Worker^.Wake);
  if WaitForEventWithOptions(Job^.Finished, Milliseconds, False) = WaitSignaled then
  begin
    Answer := Job^.Answer;
    FreeKernelMemory(Job);
    Exit(True);
  end;
  if AtomicCompareExchange(Job^.Abandoned, 1, 0) <> 0 then
  begin
    { It returned just now, after all. }
    WaitForEvent(Job^.Finished);
    Answer := Job^.Answer;
    FreeKernelMemory(Job);
    Exit(True);
  end;
  { The worker is the stuck routine's now; the next call gets a new one. }
  Worker := nil;
  Inc(Abandoned);
  if Assigned(Watchdog) then
    Watchdog(Node, What);
  Result := False;
end;

procedure SetDriverCallWatchdog(Watchdog: TDriverCallWatchdog);
begin
  Io.DriverCalls.Watchdog := Watchdog;
end;

procedure SetDriverCallFaultReport(Report: TDriverCallFaultReport);
begin
  FaultReport := Report;
end;

function AbandonedDriverCallCount: LongWord;
begin
  Result := Abandoned;
end;

end.
