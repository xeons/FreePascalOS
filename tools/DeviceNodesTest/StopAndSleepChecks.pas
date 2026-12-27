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
  Phase 3's decisions (docs/architecture/stop-and-start.md): a device
  queue's modes and fencing (Io.DeviceQueueRules), simulated request by
  request, and the order system sleep goes through the tree and links
  (Io.DeviceSleepOrder).
}
unit StopAndSleepChecks;

{$mode objfpc}
{$H+}

interface

uses
  DeviceTreeNodeChecks;

procedure TestDeviceQueues(Check: TCheckRoutine);
procedure TestSleepOrder(Check: TCheckRoutine);

implementation

uses
  SysUtils,
  Io.DeviceQueueRules,
  Io.DeviceSleepOrder;

{ --- Queues --------------------------------------------------------------- }

type
  { A queue as Io.DeviceQueues keeps it, with numbered requests. }
  TSimulatedQueue = record
    Counts: TDeviceQueueCounts;
    Waiting: array[0..63] of Integer;
    InDriver: array[0..63] of Integer;
    Dispatched: array[0..63] of Integer;
    DispatchedCount: Integer;
    Failed: Integer;
  end;

procedure StartQueue(out Queue: TSimulatedQueue; Mode: TDeviceQueueMode; Limit: LongInt);
begin
  FillChar(Queue, SizeOf(Queue), 0);
  Queue.Counts.Mode := Mode;
  Queue.Counts.Limit := Limit;
  Queue.Counts.State := DeviceQueueRunning;
end;

procedure Dispatch(var Queue: TSimulatedQueue; Request: Integer);
begin
  Queue.InDriver[Queue.Counts.InDriver] := Request;
  Inc(Queue.Counts.InDriver);
  Queue.Dispatched[Queue.DispatchedCount] := Request;
  Inc(Queue.DispatchedCount);
end;

function TakeOldest(var Queue: TSimulatedQueue): Integer;
var
  Index: Integer;
begin
  Result := Queue.Waiting[0];
  for Index := 1 to Queue.Counts.Waiting - 1 do
    Queue.Waiting[Index - 1] := Queue.Waiting[Index];
  Dec(Queue.Counts.Waiting);
end;

procedure DispatchWaiting(var Queue: TSimulatedQueue);
begin
  while MayDispatchWaiting(Queue.Counts) do
    Dispatch(Queue, TakeOldest(Queue));
end;

procedure Submit(var Queue: TSimulatedQueue; Request: Integer);
begin
  case DecideArrival(Queue.Counts) of
    QueueArrivalDispatch: Dispatch(Queue, Request);
    QueueArrivalWait:
      begin
        Queue.Waiting[Queue.Counts.Waiting] := Request;
        Inc(Queue.Counts.Waiting);
      end;
    QueueArrivalFail: Inc(Queue.Failed);
  end;
end;

procedure Complete(var Queue: TSimulatedQueue; Request: Integer);
var
  Index: Integer;
  Found: Integer;
begin
  Found := -1;
  for Index := 0 to Queue.Counts.InDriver - 1 do
    if Queue.InDriver[Index] = Request then
      Found := Index;
  if Found < 0 then
    Exit;
  for Index := Found + 1 to Queue.Counts.InDriver - 1 do
    Queue.InDriver[Index - 1] := Queue.InDriver[Index];
  Dec(Queue.Counts.InDriver);
  DispatchWaiting(Queue);
end;

procedure Fence(var Queue: TSimulatedQueue; Restart: Boolean);
begin
  Queue.Counts.State := StateForStop(Restart);
  if Queue.Counts.State = DeviceQueueFailing then
  begin
    Inc(Queue.Failed, Queue.Counts.Waiting);
    Queue.Counts.Waiting := 0;
  end;
end;

procedure Release(var Queue: TSimulatedQueue);
begin
  Queue.Counts.State := DeviceQueueRunning;
  DispatchWaiting(Queue);
end;

procedure TestDeviceQueues(Check: TCheckRoutine);
var
  Queue: TSimulatedQueue;
  Request: Integer;
  InOrder: Boolean;
begin
  { Sequential: one at a time, in order. }
  StartQueue(Queue, DeviceQueueSequential, 0);
  for Request := 1 to 4 do
    Submit(Queue, Request);
  Check((Queue.Counts.InDriver = 1) and (Queue.Counts.Waiting = 3), 'sequential: one in the driver, three wait');
  Check(DriverRequestLimit(Queue.Counts) = 1, 'sequential: its limit is one');
  for Request := 1 to 4 do
    Complete(Queue, Request);
  InOrder := Queue.DispatchedCount = 4;
  for Request := 0 to Queue.DispatchedCount - 1 do
    InOrder := InOrder and (Queue.Dispatched[Request] = Request + 1);
  Check(InOrder, 'sequential: dispatched in arrival order');
  Check((Queue.Counts.InDriver = 0) and (Queue.Counts.Waiting = 0), 'sequential: all done');

  { Parallel: up to the limit, then in order as they complete. }
  StartQueue(Queue, DeviceQueueParallel, 3);
  for Request := 1 to 6 do
    Submit(Queue, Request);
  Check((Queue.Counts.InDriver = 3) and (Queue.Counts.Waiting = 3), 'parallel: three in the driver, three wait');
  Complete(Queue, 2);
  Check((Queue.Counts.InDriver = 3) and (Queue.Dispatched[3] = 4), 'parallel: a completion lets the oldest in');
  StartQueue(Queue, DeviceQueueParallel, 0);
  Check(DriverRequestLimit(Queue.Counts) = 1, 'parallel: a limit under one is one');

  { Manual: nothing is pushed to the driver. }
  StartQueue(Queue, DeviceQueueManual, 0);
  Submit(Queue, 1);
  Submit(Queue, 2);
  Check((Queue.Counts.InDriver = 0) and (Queue.Counts.Waiting = 2), 'manual: requests wait for the driver');
  Check(MayTakeWaiting(Queue.Counts), 'manual: the driver may take one');
  Check(not MayDispatchWaiting(Queue.Counts), 'manual: none is dispatched');

  { Hold (a restart): new ones wait, those in the driver drain, release
    goes on in order. }
  StartQueue(Queue, DeviceQueueParallel, 2);
  Submit(Queue, 1);
  Submit(Queue, 2);
  Submit(Queue, 3);
  Fence(Queue, True);
  Check(Queue.Counts.State = DeviceQueueHolding, 'a restart holds');
  Submit(Queue, 4);
  Check((Queue.Counts.Waiting = 2) and (Queue.Failed = 0), 'holding: new requests wait');
  Check(not QueueIsDrained(Queue.Counts), 'holding: not drained while two are in the driver');
  Complete(Queue, 1);
  Check(Queue.Counts.InDriver = 1, 'holding: a completion lets nothing in');
  Complete(Queue, 2);
  Check(QueueIsDrained(Queue.Counts), 'holding: drained once the driver gave all back');
  Release(Queue);
  Check((Queue.Counts.InDriver = 2) and (Queue.Dispatched[2] = 3) and (Queue.Dispatched[3] = 4),
    'release: the held ones go on in order');

  { Fail (an unbind): waiting and new ones fail, in-driver ones drain. }
  StartQueue(Queue, DeviceQueueSequential, 0);
  Submit(Queue, 1);
  Submit(Queue, 2);
  Submit(Queue, 3);
  Fence(Queue, False);
  Check((Queue.Counts.State = DeviceQueueFailing) and (Queue.Failed = 2), 'an unbind fails what waits');
  Submit(Queue, 4);
  Check(Queue.Failed = 3, 'failing: a new request fails');
  Check(not QueueIsDrained(Queue.Counts), 'failing: not drained with one in the driver');
  Complete(Queue, 1);
  Check(QueueIsDrained(Queue.Counts) and (Queue.Counts.InDriver = 0), 'failing: drained, nothing dispatched');
  Check(not QueueIsDrained(Default(TDeviceQueueCounts)), 'a running queue is never drained');
  Check((ModeName(DeviceQueueParallel) = 'parallel') and (StateName(DeviceQueueHolding) = 'holding'),
    'queue names');
end;

{ --- Sleep order ------------------------------------------------------- }

procedure SetNode(var Node: TOrderedNode; Parent: LongInt; Sequence: QWord);
begin
  FillChar(Node, SizeOf(Node), 0);
  Node.Parent := Parent;
  Node.StartSequence := Sequence;
end;

procedure AddSupplier(var Node: TOrderedNode; Supplier: LongInt);
begin
  Node.Suppliers[Node.SupplierCount] := Supplier;
  Inc(Node.SupplierCount);
end;

function PlaceOf(constref Order: TNodeOrder; Count, Node: LongInt): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to Count - 1 do
    if Order[Index] = Node then
      Exit(Index);
  Result := -1;
end;

procedure TestSleepOrder(Check: TCheckRoutine);
var
  Nodes: array[0..7] of TOrderedNode;
  Order: TNodeOrder;
  Index: LongInt;
  Many: array of TOrderedNode;
begin
  { 0 root; 1 PCI bridge; 2 a controller under it started first; 3 a
    disk on 2; 4 a node supplied by 3 started before it (a link,
    not the start, decides); 5 started never; 6 a cycle 6 <-> 7. }
  SetNode(Nodes[0], -1, 1);
  SetNode(Nodes[1], 0, 2);
  SetNode(Nodes[2], 1, 3);
  SetNode(Nodes[3], 2, 6);
  SetNode(Nodes[4], 0, 4);
  AddSupplier(Nodes[4], 3);
  SetNode(Nodes[5], 0, 0);
  SetNode(Nodes[6], 0, 7);
  AddSupplier(Nodes[6], 7);
  SetNode(Nodes[7], 0, 8);
  AddSupplier(Nodes[7], 6);
  Check(OrderNodes(@Nodes[0], 8, Order), 'sleep order: made');
  Check(PlaceOf(Order, 8, 0) < PlaceOf(Order, 8, 1), 'sleep order: a parent before its child');
  Check(PlaceOf(Order, 8, 2) < PlaceOf(Order, 8, 3), 'sleep order: the controller before its disk');
  Check(PlaceOf(Order, 8, 3) < PlaceOf(Order, 8, 4), 'sleep order: a supplier before its consumer, though it started later');
  Check(PlaceOf(Order, 8, 5) > PlaceOf(Order, 8, 4), 'sleep order: a never started node after the started ones');
  Check((PlaceOf(Order, 8, 6) >= 0) and (PlaceOf(Order, 8, 7) >= 0), 'sleep order: a cycle is broken, both placed');
  Check(PlaceOf(Order, 8, 6) < PlaceOf(Order, 8, 7), 'sleep order: a cycle starts with the earliest started');
  for Index := 0 to 7 do
    Check(PlaceOf(Order, 8, Index) >= 0, 'sleep order: node ' + IntToStr(Index) + ' placed once');

  { Without the cycle the order is valid. }
  Check(OrderNodes(@Nodes[0], 6, Order) and OrderIsValid(@Nodes[0], 6, Order), 'sleep order: valid without cycles');

  SetLength(Many, MaximumOrderedNodes + 1);
  for Index := 0 to MaximumOrderedNodes do
    SetNode(Many[Index], -1, Index + 1);
  Check(not OrderNodes(@Many[0], MaximumOrderedNodes + 1, Order), 'sleep order: too many nodes refused');
  { A chain at the limit: each the child of the one before, started in reverse. }
  for Index := 0 to MaximumOrderedNodes - 1 do
    SetNode(Many[Index], Index - 1, MaximumOrderedNodes - Index);
  Check(OrderNodes(@Many[0], MaximumOrderedNodes, Order) and OrderIsValid(@Many[0], MaximumOrderedNodes, Order),
    'sleep order: a long chain, against its start order');
end;

end.
