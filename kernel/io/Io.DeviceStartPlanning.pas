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
  Which device starts next, and what the others wait for
  (docs/architecture/driver-framework.md, "Dependencies between
  devices"): the device manager's decisions, without its locks and
  lists, so make device-nodes-test can check them on the build
  machine.

  The device manager describes every node that has a driver chosen but
  is not started as a TStartItem: its driver's registration order, its
  identifier (nodes are numbered as found, so parents and earlier
  functions come first), whether the kernel service its driver needs is
  running, and its suppliers (from its dependency links) with their
  states. A node may start when its service runs and every supplier
  that is not optional has started. Of those that may, the one whose
  driver was registered first starts first, then the lowest identifier:
  the order Io.Startup used to call the drivers in (AHCI's disks before
  NVMe's), so device names stay what they were.

  A node that may not start waits, and says for what: the service, or
  the first supplier in its list that is not started, with why (no
  driver, failed, disabled, removed, or just not started yet).

  A weak supplier (DeviceLinkWeak: an ACPI _DEP Linux only orders
  enumeration by, a GPIO line) is waited for only while it is pending
  and may start now itself (its plan item is not done and waits for
  nothing): it then starts first, and one that cannot start (no driver,
  failed, waiting itself, not in the plan) holds nobody. Without a plan
  (WaitReasonOf) a weak supplier never holds.

  Cycles: firmware descriptions contain them (two devices each naming
  the other in _DEP). LinkWouldCloseCycle answers before a link is
  added; the device manager keeps a link that would close one only as a
  record (DeviceLinkDroppedCycle), never waiting on it.
}
unit Io.DeviceStartPlanning;

{$mode objfpc}
{$pointermath on}

interface

type
  TSupplierState = (SupplierStarted, SupplierPending, SupplierNoDriver, SupplierFailed, SupplierDisabled,
    SupplierRemoved);

  TStartSupplier = record
    State: TSupplierState;
    { Never waited for. }
    Optional: Boolean;
    { Waited for only while it may start now (DeviceLinkWeak): its item
      in the plan (Item) is not done and waits for nothing itself. A
      weak supplier that is not in the plan (Item -1) holds nobody. }
    Weak: Boolean;
    Item: LongInt;
  end;
  PStartSupplier = ^TStartSupplier;

  TWaitReason = (WaitNone, WaitKernelService, WaitSupplierPending, WaitSupplierNoDriver, WaitSupplierFailed,
    WaitSupplierDisabled, WaitSupplierRemoved);

  TStartItem = record
    DriverOrder: LongInt;
    NodeOrder: QWord;
    ServiceReady: Boolean;
    { Suppliers[FirstSupplier .. FirstSupplier + SupplierCount - 1]. }
    FirstSupplier: LongInt;
    SupplierCount: LongInt;
    { Started, or given up on: not picked again. }
    Done: Boolean;
  end;
  PStartItem = ^TStartItem;

  { What a graph of links looks like to the cycle check: the suppliers
    of a node, by index. }
  TSupplierCountRoutine = function(Context: Pointer; Node: Pointer): LongInt;
  TSupplierAtRoutine = function(Context: Pointer; Node: Pointer; Index: LongInt): Pointer;

  TLinkGraph = record
    Context: Pointer;
    SupplierCount: TSupplierCountRoutine;
    SupplierAt: TSupplierAtRoutine;
  end;

const
  { Deeper than any real chain of suppliers; a walk this deep counts as
    a cycle (safe: the link is only recorded). }
  MaximumLinkDepth = 64;

{ What Item waits for; WaitNone when it may start. Blocking is the
  index (in Suppliers) of the supplier it waits for, -1 if none. Weak
  suppliers hold nobody here (there is no plan to look them up in). }
function WaitReasonOf(constref Item: TStartItem; Suppliers: PStartSupplier; out Blocking: LongInt): TWaitReason;
{ The same for Items[Index] of a plan: a weak supplier holds it while
  the supplier's own item may start. }
function WaitReasonInPlan(Items: PStartItem; Index: LongInt; Suppliers: PStartSupplier;
  out Blocking: LongInt): TWaitReason;
{ The item to start next, -1 if none may. }
function PickNextStart(Items: PStartItem; Count: LongInt; Suppliers: PStartSupplier): LongInt;

{ True if a link making Supplier a supplier of Consumer would close a
  cycle (Consumer is already among Supplier's suppliers, however far
  down), or the walk went deeper than MaximumLinkDepth. }
function LinkWouldCloseCycle(constref Graph: TLinkGraph; Consumer, Supplier: Pointer): Boolean;

implementation

function WeakSupplierHolds(Items: PStartItem; constref Supplier: TStartSupplier; Suppliers: PStartSupplier;
  Depth: LongInt): Boolean; forward;

function PlanWaitReason(Items: PStartItem; constref Item: TStartItem; Suppliers: PStartSupplier; Depth: LongInt;
  out Blocking: LongInt): TWaitReason;
var
  Index: LongInt;
  Supplier: PStartSupplier;
begin
  Blocking := -1;
  if not Item.ServiceReady then
    Exit(WaitKernelService);
  for Index := Item.FirstSupplier to Item.FirstSupplier + Item.SupplierCount - 1 do
  begin
    Supplier := @Suppliers[Index];
    if Supplier^.Optional or (Supplier^.State = SupplierStarted) then
      Continue;
    if Supplier^.Weak then
    begin
      if (Supplier^.State <> SupplierPending) or not WeakSupplierHolds(Items, Supplier^, Suppliers, Depth) then
        Continue;
      Blocking := Index;
      Exit(WaitSupplierPending);
    end;
    Blocking := Index;
    case Supplier^.State of
      SupplierNoDriver: Exit(WaitSupplierNoDriver);
      SupplierFailed: Exit(WaitSupplierFailed);
      SupplierDisabled: Exit(WaitSupplierDisabled);
      SupplierRemoved: Exit(WaitSupplierRemoved);
    else
      Exit(WaitSupplierPending);
    end;
  end;
  Result := WaitNone;
end;

{ A weak supplier holds its consumer while its own item may start now. }
function WeakSupplierHolds(Items: PStartItem; constref Supplier: TStartSupplier; Suppliers: PStartSupplier;
  Depth: LongInt): Boolean;
var
  Blocking: LongInt;
begin
  if (Items = nil) or (Supplier.Item < 0) or (Depth >= MaximumLinkDepth) then
    Exit(False);
  if Items[Supplier.Item].Done then
    Exit(False);
  Result := PlanWaitReason(Items, Items[Supplier.Item], Suppliers, Depth + 1, Blocking) = WaitNone;
end;

function WaitReasonOf(constref Item: TStartItem; Suppliers: PStartSupplier; out Blocking: LongInt): TWaitReason;
begin
  Result := PlanWaitReason(nil, Item, Suppliers, 0, Blocking);
end;

function WaitReasonInPlan(Items: PStartItem; Index: LongInt; Suppliers: PStartSupplier;
  out Blocking: LongInt): TWaitReason;
begin
  Result := PlanWaitReason(Items, Items[Index], Suppliers, 0, Blocking);
end;

function PickNextStart(Items: PStartItem; Count: LongInt; Suppliers: PStartSupplier): LongInt;
var
  Index: LongInt;
  Blocking: LongInt;
begin
  Result := -1;
  for Index := 0 to Count - 1 do
  begin
    if Items[Index].Done or (WaitReasonInPlan(Items, Index, Suppliers, Blocking) <> WaitNone) then
      Continue;
    if (Result < 0) or (Items[Index].DriverOrder < Items[Result].DriverOrder) or
       ((Items[Index].DriverOrder = Items[Result].DriverOrder) and
        (Items[Index].NodeOrder < Items[Result].NodeOrder)) then
      Result := Index;
  end;
end;

function Reaches(constref Graph: TLinkGraph; From, Target: Pointer; Depth: LongInt): Boolean;
var
  Index: LongInt;
  Next: Pointer;
begin
  if From = Target then
    Exit(True);
  if Depth >= MaximumLinkDepth then
    Exit(True);
  for Index := 0 to Graph.SupplierCount(Graph.Context, From) - 1 do
  begin
    Next := Graph.SupplierAt(Graph.Context, From, Index);
    if (Next <> nil) and Reaches(Graph, Next, Target, Depth + 1) then
      Exit(True);
  end;
  Result := False;
end;

function LinkWouldCloseCycle(constref Graph: TLinkGraph; Consumer, Supplier: Pointer): Boolean;
begin
  Result := Reaches(Graph, Supplier, Consumer, 0);
end;

end.
