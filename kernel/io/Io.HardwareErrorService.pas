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
  The hardware errors thread: where the sources' work that needs passive
  level runs.

  - It takes what the machine check handler and the interrupt handlers
    left in Io.HardwareErrorPending, has each entry's kind's decoder make
    a record of it, and submits it (Io.HardwareErrorRecords).
  - It runs the pollers: the machine check banks (Linux's
    machine_check_poll timer), the firmware's polled error sources, and
    whatever a source's deferred call asked for (PCI Express error
    recovery calls drivers, which may wait).

  It wakes at least once a second (so entries a machine check left,
  which can't wake anything, wait a second at most), when a deferred
  call asks (WakeHardwareErrorService), and when a poller is due.
}
unit Io.HardwareErrorService;

{$mode objfpc}

interface

uses
  Abi.SystemCalls,
  Io.HardwareErrorPending;

type
  { Makes Entry's record; False to drop it (a filtered erratum). After
    submitting, Finish (if assigned) is called with the record's final
    form (page retirement, recovery). }
  TPendingDecoder = function(constref Pending: TPendingHardwareError; out Entry: TAbiHardwareErrorRecord): Boolean;
  TRecordFinisher = procedure(constref Pending: TPendingHardwareError; var Entry: TAbiHardwareErrorRecord);
  { Called at every wake with the time (ClockNanoseconds); returns the
    time it wants to run again (0: only when woken). }
  THardwareErrorPoller = function(Now: QWord): QWord;

procedure RegisterPendingDecoder(Kind: LongWord; Decoder: TPendingDecoder; Finisher: TRecordFinisher);
procedure RegisterHardwareErrorPoller(Poller: THardwareErrorPoller);

{ Starts the thread (after the scheduler and the device manager). }
procedure StartHardwareErrorService;
function HardwareErrorServiceIsRunning: Boolean;

{ At or below dispatch level: run the pollers soon. }
procedure WakeHardwareErrorService;

{ Decodes and submits what is pending now, in the calling thread (at
  start, before the thread runs). Passive level. }
procedure DrainPendingHardwareErrors;

implementation

uses
  Kernel.Events,
  Kernel.Clock,
  Kernel.Threads,
  Processes.Thread,
  Debug.Output,
  Io.HardwareErrorRecords;

const
  MaximumPollers = 8;
  MaximumKinds = 4;
  { The longest the thread sleeps: what a machine check left waits at
    most this long. }
  WakeIntervalMilliseconds = 1000;
  NanosecondsPerMillisecond = 1000000;

var
  Decoders: array[0..MaximumKinds - 1] of TPendingDecoder;
  Finishers: array[0..MaximumKinds - 1] of TRecordFinisher;
  Pollers: array[0..MaximumPollers - 1] of THardwareErrorPoller;
  PollerDue: array[0..MaximumPollers - 1] of QWord;
  PollerCount: Integer;
  WakeEvent: TEvent;
  Running: Boolean;

procedure RegisterPendingDecoder(Kind: LongWord; Decoder: TPendingDecoder; Finisher: TRecordFinisher);
begin
  if Kind < MaximumKinds then
  begin
    Decoders[Kind] := Decoder;
    Finishers[Kind] := Finisher;
  end;
end;

procedure RegisterHardwareErrorPoller(Poller: THardwareErrorPoller);
begin
  if PollerCount < MaximumPollers then
  begin
    Pollers[PollerCount] := Poller;
    PollerDue[PollerCount] := 0;
    Inc(PollerCount);
  end;
end;

procedure WakeHardwareErrorService;
begin
  if Running then
    SignalEvent(WakeEvent);
end;

function HardwareErrorServiceIsRunning: Boolean;
begin
  Result := Running;
end;

procedure DrainPendingHardwareErrors;
var
  Pending: TPendingHardwareError;
  Entry: TAbiHardwareErrorRecord;
begin
  while TakePendingHardwareError(Pending) do
  begin
    if (Pending.Kind >= MaximumKinds) or not Assigned(Decoders[Pending.Kind]) then
      Continue;
    if not Decoders[Pending.Kind](Pending, Entry) then
      Continue;
    if Entry.TimeNanoseconds = 0 then
      Entry.TimeNanoseconds := Pending.TimeNanoseconds;
    SubmitHardwareErrorRecord(Entry);
    if Assigned(Finishers[Pending.Kind]) then
      Finishers[Pending.Kind](Pending, Entry);
  end;
end;

{ Runs the pollers that are due (or all, when woken); the earliest time
  one wants to run again. }
function RunPollers(Woken: Boolean): QWord;
var
  Index: Integer;
  Now: QWord;
  Next: QWord;
begin
  Result := 0;
  for Index := 0 to PollerCount - 1 do
  begin
    Now := ClockNanoseconds;
    if Woken or (PollerDue[Index] = 0) or (Now >= PollerDue[Index]) then
    begin
      Next := Pollers[Index](Now);
      PollerDue[Index] := Next;
    end;
    Next := PollerDue[Index];
    if (Next <> 0) and ((Result = 0) or (Next < Result)) then
      Result := Next;
  end;
end;

procedure ServiceMain(Context: Pointer);
var
  NextDue: QWord;
  Deadline: QWord;
  Woken: Boolean;
begin
  Woken := True;
  while True do
  begin
    DrainPendingHardwareErrors;
    NextDue := RunPollers(Woken);
    DrainPendingHardwareErrors;
    Deadline := ClockNanoseconds + QWord(WakeIntervalMilliseconds) * NanosecondsPerMillisecond;
    if (NextDue <> 0) and (NextDue < Deadline) then
      Deadline := NextDue;
    Woken := WaitForEventUntil(WakeEvent, Deadline, False) = WaitSignaled;
  end;
end;

procedure StartHardwareErrorService;
begin
  InitializeEvent(WakeEvent, EventKindSynchronization, False);
  Running := True;
  if CreateSystemThread(@ServiceMain, nil, DefaultThreadPriority, 'HardwareErrors', False) = nil then
  begin
    Running := False;
    DebugBeginMessage;
    DebugWriteTag('hardware');
    DebugWriteLine('could not start the hardware errors thread');
    DebugEndMessage;
  end;
end;

end.
