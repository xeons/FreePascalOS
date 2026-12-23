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
  The decisions of a device request queue (Io.DeviceQueues;
  docs/architecture/driver-framework.md, "Request queues"), without its
  locks and lists, so make device-nodes-test checks them on the build
  machine.

  A queue has a dispatch mode, after the Windows driver frameworks' I/O
  queues:

  - sequential: the driver gets the next request when it completes the
    one before (one in the driver at a time);
  - parallel: up to Limit requests in the driver at once (a disk's
    command slots), the rest wait in order;
  - manual: requests wait until the driver takes them (input that
    arrives by itself).

  and a state, which is how the queue fences the driver during a stop
  (Io.DeviceStopping):

  - running: requests reach the driver as the mode says;
  - holding: none reach it; new ones wait (a restart or a rebind: they
    go on with the driver started again);
  - failing: none reach it; new ones and those waiting fail (an unbind,
    a removal).

  Draining is waiting, in either of the last two, for the requests
  already in the driver to come back: then the driver may be stopped.
}
unit Io.DeviceQueueRules;

{$mode objfpc}

interface

type
  TDeviceQueueMode = (DeviceQueueSequential, DeviceQueueParallel, DeviceQueueManual);
  TDeviceQueueState = (DeviceQueueRunning, DeviceQueueHolding, DeviceQueueFailing);

  { What a queue knows to decide. }
  TDeviceQueueCounts = record
    Mode: TDeviceQueueMode;
    State: TDeviceQueueState;
    { Parallel: at most this many in the driver (at least 1). }
    Limit: LongInt;
    { Given to the driver and not completed yet. }
    InDriver: LongInt;
    { Waiting in the queue. }
    Waiting: LongInt;
  end;

  TDeviceQueueArrival = (
    { Hand it to the driver now. }
    QueueArrivalDispatch,
    { Put it at the end of the queue. }
    QueueArrivalWait,
    { Complete it with the queue's failure status. }
    QueueArrivalFail);

{ How many requests the driver may have at once: 1 sequential, Limit
  (at least 1) parallel; manual has no limit of the queue's own (the
  driver takes what it wants), 0 here. }
function DriverRequestLimit(constref Counts: TDeviceQueueCounts): LongInt;
{ A request arrives. Requests wait behind those already waiting, so
  order is kept. }
function DecideArrival(constref Counts: TDeviceQueueCounts): TDeviceQueueArrival;
{ After a completion, a release or a new limit: whether the oldest
  waiting request goes to the driver now (never in manual mode: the
  driver takes it). }
function MayDispatchWaiting(constref Counts: TDeviceQueueCounts): Boolean;
{ Manual mode: whether the driver may take the oldest waiting one. }
function MayTakeWaiting(constref Counts: TDeviceQueueCounts): Boolean;
{ Holding or failing with nothing in the driver: it may be stopped. }
function QueueIsDrained(constref Counts: TDeviceQueueCounts): Boolean;
{ The state change for a stop: Restart (a restart or rebind) holds,
  otherwise the queue fails. Waiting requests fail at once only when
  failing. }
function StateForStop(Restart: Boolean): TDeviceQueueState;
function ModeName(Mode: TDeviceQueueMode): PChar;
function StateName(State: TDeviceQueueState): PChar;

implementation

function DriverRequestLimit(constref Counts: TDeviceQueueCounts): LongInt;
begin
  case Counts.Mode of
    DeviceQueueSequential: Result := 1;
    DeviceQueueParallel:
      if Counts.Limit < 1 then
        Result := 1
      else
        Result := Counts.Limit;
  else
    Result := 0;
  end;
end;

function DecideArrival(constref Counts: TDeviceQueueCounts): TDeviceQueueArrival;
begin
  case Counts.State of
    DeviceQueueFailing: Exit(QueueArrivalFail);
    DeviceQueueHolding: Exit(QueueArrivalWait);
  end;
  if Counts.Mode = DeviceQueueManual then
    Exit(QueueArrivalWait);
  if (Counts.Waiting = 0) and (Counts.InDriver < DriverRequestLimit(Counts)) then
    Result := QueueArrivalDispatch
  else
    Result := QueueArrivalWait;
end;

function MayDispatchWaiting(constref Counts: TDeviceQueueCounts): Boolean;
begin
  Result := (Counts.State = DeviceQueueRunning) and (Counts.Mode <> DeviceQueueManual) and
    (Counts.Waiting > 0) and (Counts.InDriver < DriverRequestLimit(Counts));
end;

function MayTakeWaiting(constref Counts: TDeviceQueueCounts): Boolean;
begin
  Result := (Counts.State = DeviceQueueRunning) and (Counts.Mode = DeviceQueueManual) and (Counts.Waiting > 0);
end;

function QueueIsDrained(constref Counts: TDeviceQueueCounts): Boolean;
begin
  Result := (Counts.State <> DeviceQueueRunning) and (Counts.InDriver = 0);
end;

function StateForStop(Restart: Boolean): TDeviceQueueState;
begin
  if Restart then
    Result := DeviceQueueHolding
  else
    Result := DeviceQueueFailing;
end;

function ModeName(Mode: TDeviceQueueMode): PChar;
begin
  case Mode of
    DeviceQueueSequential: Result := 'sequential';
    DeviceQueueParallel: Result := 'parallel';
  else
    Result := 'manual';
  end;
end;

function StateName(State: TDeviceQueueState): PChar;
begin
  case State of
    DeviceQueueRunning: Result := 'running';
    DeviceQueueHolding: Result := 'holding';
  else
    Result := 'failing';
  end;
end;

end.
