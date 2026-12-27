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
  What the framework counts for every device node, at no cost to its
  driver (Device Manager's Performance tab, devices counters; migration
  phase 8): the requests through its request queues (Io.DeviceQueues:
  started, completed, failed, timed out, the bytes read and written,
  how many are in its driver now, and how long each took, in buckets of
  powers of two microseconds), how often its queues were held, the
  interrupts of the vectors registered for it (the dispatcher's own
  counts, Kernel.Interrupts), its runtime power's suspends and resumes
  (Io.RuntimePower) and its recoveries (Io.DeviceRecovery). A driver
  may add up to eight counters of its own (RegisterDeviceCounter, then
  AddDeviceCounter: "frames dropped", "resets").

  Like Linux's per-device statistics that each subsystem keeps
  (/sys/block/*/stat, the network devices' rtnl_link_stats64,
  /proc/interrupts) and Windows' performance counters, but in one place
  for every bus. Counted with atomic adds and no lock, so at any level
  up to dispatch (a completion from a deferred call); nothing waits,
  locks or allocates (RegisterDeviceCounter, at passive level, takes
  the tree's lock). A shared line's
  interrupts are counted to the kernel (its dispatcher's vector), not
  to its sharers.
}
unit Io.DeviceCounters;

{$mode objfpc}

interface

uses
  Abi.SystemCalls,
  Io.Manager,
  Io.DeviceNodes;

{ A request queue gave Request to Node's driver (Node may be nil: the
  kernel's own queues). }
procedure CountRequestStarted(Node: PDeviceNode; var Request: TIoRequest);
{ ... and it finished with Status (bytes from Information for reads and
  writes). }
procedure CountRequestFinished(Node: PDeviceNode; var Request: TIoRequest; Status: LongInt);
{ The gate's callers (a block device's transfers, which pass no
  request): one in, one out with the bytes moved. }
procedure CountGateEntered(Node: PDeviceNode);
procedure CountGateLeft(Node: PDeviceNode; Status: LongInt; Write: Boolean; Bytes: QWord; StartedAt: QWord);
procedure CountQueueHold(Node: PDeviceNode);

{ A driver's own counter on Node, by name (found again after a restart:
  the count goes on); -1 when eight are taken. Passive level. }
function RegisterDeviceCounter(Node: PDeviceNode; Name: PChar): LongInt;
procedure AddDeviceCounter(Node: PDeviceNode; Counter: LongInt; Delta: Int64);

{ DevicePartCounters (the tree's lock not held). }
procedure DescribeNodeCounters(Node: PDeviceNode; var Counters: TAbiDeviceCounters);

implementation

uses
  Runtime.Text,
  Runtime.Atomic,
  Kernel.Clock,
  Kernel.Interrupts,
  Io.RuntimePowerEngine,
  Io.RuntimePower,
  Io.DeviceRecovery,
  Io.DeviceTrace;

function LatencyBucket(Nanoseconds: QWord): LongInt;
var
  Microseconds: QWord;
begin
  Microseconds := Nanoseconds div 1000;
  Result := 0;
  while (Result < DeviceLatencyBuckets - 1) and (Microseconds >= (QWord(1) shl Result)) do
    Inc(Result);
end;

procedure CountRequestStarted(Node: PDeviceNode; var Request: TIoRequest);
begin
  Request.CountedSince := ClockNanoseconds;
  if Node = nil then
    Exit;
  if Node^.TraceSlot <> 0 then
    TraceRequestStarted(Node, Request);
  AtomicIncrement(Node^.Counters.RequestsStarted);
  AtomicIncrement(Node^.Counters.InFlight);
end;

procedure CountFinish(Node: PDeviceNode; Status: LongInt; IsRead, IsWrite: Boolean; Bytes: QWord; StartedAt: QWord);
var
  Now: QWord;
begin
  AtomicDecrement(Node^.Counters.InFlight);
  if Status = ErrorNone then
  begin
    AtomicIncrement(Node^.Counters.RequestsCompleted);
    if IsRead then
      AtomicFetchAndAdd(Node^.Counters.BytesRead, Int64(Bytes))
    else if IsWrite then
      AtomicFetchAndAdd(Node^.Counters.BytesWritten, Int64(Bytes));
  end
  else if Status = ErrorTimedOut then
    AtomicIncrement(Node^.Counters.RequestsTimedOut)
  else
    AtomicIncrement(Node^.Counters.RequestsFailed);
  if StartedAt <> 0 then
  begin
    Now := ClockNanoseconds;
    if Now >= StartedAt then
      AtomicIncrement(Node^.Counters.Latency[LatencyBucket(Now - StartedAt)]);
  end;
end;

procedure CountRequestFinished(Node: PDeviceNode; var Request: TIoRequest; Status: LongInt);
var
  Bytes: QWord;
begin
  if Node = nil then
    Exit;
  Bytes := 0;
  if Request.Information > 0 then
    Bytes := QWord(Request.Information);
  if Node^.TraceSlot <> 0 then
    TraceRequestFinished(Node, Request, Status, ClockNanoseconds - Request.CountedSince);
  CountFinish(Node, Status, Request.Operation = IoFunctionRead, Request.Operation = IoFunctionWrite, Bytes,
    Request.CountedSince);
  Request.CountedSince := 0;
end;

procedure CountGateEntered(Node: PDeviceNode);
begin
  if Node = nil then
    Exit;
  if Node^.TraceSlot <> 0 then
    TraceTransfer(Node, False, 0, False, 0);
  AtomicIncrement(Node^.Counters.RequestsStarted);
  AtomicIncrement(Node^.Counters.InFlight);
end;

procedure CountGateLeft(Node: PDeviceNode; Status: LongInt; Write: Boolean; Bytes: QWord; StartedAt: QWord);
begin
  if Node = nil then
    Exit;
  if Node^.TraceSlot <> 0 then
    TraceTransfer(Node, True, Status, Write, Bytes);
  CountFinish(Node, Status, not Write, Write, Bytes, StartedAt);
end;

procedure CountQueueHold(Node: PDeviceNode);
begin
  if Node <> nil then
    AtomicIncrement(Node^.Counters.QueueHolds);
end;

function RegisterDeviceCounter(Node: PDeviceNode; Name: PChar): LongInt;
var
  Index: LongInt;
begin
  Result := -1;
  if (Node = nil) or (Name = nil) or (Name^ = #0) then
    Exit;
  LockDeviceTree;
  for Index := 0 to Node^.Counters.DriverCounterCount - 1 do
    if TextIsEqual(@Node^.Counters.DriverCounterNames[Index][0], Name) then
    begin
      UnlockDeviceTree;
      Exit(Index);
    end;
  if Node^.Counters.DriverCounterCount < DeviceMaximumDriverCounters then
  begin
    Result := Node^.Counters.DriverCounterCount;
    CopyText(@Node^.Counters.DriverCounterNames[Result][0], Name, DeviceCounterNameLength);
    Node^.Counters.DriverCounterValues[Result] := 0;
    Inc(Node^.Counters.DriverCounterCount);
  end;
  UnlockDeviceTree;
end;

procedure AddDeviceCounter(Node: PDeviceNode; Counter: LongInt; Delta: Int64);
begin
  if (Node = nil) or (Counter < 0) or (Counter >= DeviceMaximumDriverCounters) then
    Exit;
  AtomicFetchAndAdd(Node^.Counters.DriverCounterValues[Counter], Delta);
end;

procedure DescribeNodeCounters(Node: PDeviceNode; var Counters: TAbiDeviceCounters);
var
  Index: LongInt;
  Power: TRuntimePowerRecord;
  Recovery: TNodeRecoverySummary;
  InFlight: Int64;
begin
  Counters.Time := UptimeMilliseconds;
  Counters.Interrupts := InterruptCountOfOwner(LongWord(Node^.Id));
  Counters.RequestsStarted := QWord(Node^.Counters.RequestsStarted);
  Counters.RequestsCompleted := QWord(Node^.Counters.RequestsCompleted);
  Counters.RequestsFailed := QWord(Node^.Counters.RequestsFailed);
  Counters.RequestsTimedOut := QWord(Node^.Counters.RequestsTimedOut);
  Counters.BytesRead := QWord(Node^.Counters.BytesRead);
  Counters.BytesWritten := QWord(Node^.Counters.BytesWritten);
  InFlight := Node^.Counters.InFlight;
  if InFlight < 0 then
    InFlight := 0;
  Counters.InFlight := LongWord(InFlight);
  Counters.QueueHolds := LongWord(Node^.Counters.QueueHolds);
  ReadRuntimePowerRecord(Node, Power);
  Counters.PowerSuspends := Power.SuspendCount;
  Counters.PowerResumes := Power.ResumeCount;
  if DescribeNodeRecovery(Node, Recovery) then
    Counters.Recoveries := Recovery.Total;
  for Index := 0 to DeviceLatencyBuckets - 1 do
    Counters.Latency[Index] := QWord(Node^.Counters.Latency[Index]);
  LockDeviceTree;
  Counters.DriverCounterCount := LongWord(Node^.Counters.DriverCounterCount);
  for Index := 0 to Node^.Counters.DriverCounterCount - 1 do
  begin
    CopyText(@Counters.DriverCounters[Index].Name[0], @Node^.Counters.DriverCounterNames[Index][0],
      DeviceCounterNameLength);
    Counters.DriverCounters[Index].Value := QWord(Node^.Counters.DriverCounterValues[Index]);
  end;
  UnlockDeviceTree;
end;

end.
