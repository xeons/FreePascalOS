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
  What a device action stops, and in which order (migration phase 3;
  docs/architecture/stop-and-start.md, "Device actions"): the decisions
  of Io.DeviceStopping, apart from the device tree so the host tests
  (tools/DeviceNodesTest) can model a stack (a GPIO controller, the I2C
  controller and the touchpad whose line comes through it; a USB4 host
  interface and the PCIe ports its tunnels arrive at) and check them.

  The plan: the target, every node below it and every consumer of each
  through a link a stop follows, as far as they go. A stop follows a
  dependency link that is not weak and did not close a cycle, and a weak
  one the consumer's driver uses now (DeviceLinkInUse: a GPIO interrupt
  line connected through the supplier), as Linux unbinds the consumers
  of a managed device link before its supplier. A node below a bus
  driver that takes its children away itself (xHCI) goes with the bus
  and is not stopped by the plan.

  The order: a node stops after everything in the plan that depends on
  it (what is below it, its consumers), the latest started first.
}
unit Io.DeviceStopPlanning;

{$mode objfpc}
{$pointermath on}

interface

const
  MaximumStopPlanMembers = 128;

type
  TStopRelation = (StopRelationTarget, StopRelationChild, StopRelationConsumer);

  { The device tree as the plan sees it; nodes are the caller's
    handles. }
  TStopGraph = record
    Context: Pointer;
    NodeCount: function(Context: Pointer): LongInt;
    NodeAt: function(Context: Pointer; Index: LongInt): Pointer;
    ParentOf: function(Context: Pointer; Node: Pointer): Pointer;
    { Removed: neither planned nor stopped. }
    IsGone: function(Context: Pointer; Node: Pointer): Boolean;
    LinkCount: function(Context: Pointer; Node: Pointer): LongInt;
    { Node's Index-th link: its supplier and its kind and flags
      (DeviceLink*). }
    LinkAt: function(Context: Pointer; Node: Pointer; Index: LongInt; out Kind, Flags: LongWord): Pointer;
    { Its driver takes its children away itself on stop. }
    RemovesChildren: function(Context: Pointer; Node: Pointer): Boolean;
    { Started, with a driver: the plan stops it. }
    IsStarted: function(Context: Pointer; Node: Pointer): Boolean;
    StartSequence: function(Context: Pointer; Node: Pointer): QWord;
  end;

  TStopPlanMember = record
    Node: Pointer;
    Relation: TStopRelation;
    { Taken away by a bus driver that removes its children. }
    ByBus: Boolean;
    { Started now and not taken by a bus: the plan stops it. }
    Stops: Boolean;
  end;

  TStopPlan = record
    Count: LongInt;
    Overflow: Boolean;
    Members: array[0..MaximumStopPlanMembers - 1] of TStopPlanMember;
    { Indexes into Members, the first to stop first. }
    StopCount: LongInt;
    StopOrder: array[0..MaximumStopPlanMembers - 1] of LongInt;
  end;

{ A stop of a link's supplier stops its consumer first. }
function StopFollowsLink(Kind, Flags: LongWord): Boolean;
{ Consumer depends on Supplier through a link a stop follows. }
function ConsumerFollowsSupplier(constref Graph: TStopGraph; Consumer, Supplier: Pointer): Boolean;
{ Node is below Ancestor (not Ancestor itself). }
function StopNodeIsBelow(constref Graph: TStopGraph; Node, Ancestor: Pointer): Boolean;
{ The plan for Target: its members (Target first), then their stop
  order. }
procedure BuildStopPlan(constref Graph: TStopGraph; Target: Pointer; out Plan: TStopPlan);
procedure OrderStopPlan(constref Graph: TStopGraph; var Plan: TStopPlan);
{ The members' index of Node, -1 if it is not one. }
function StopPlanIndexOf(constref Plan: TStopPlan; Node: Pointer): LongInt;

implementation

uses
  Abi.SystemCalls;

function StopFollowsLink(Kind, Flags: LongWord): Boolean;
begin
  if (Kind = DeviceLinkParent) or ((Flags and DeviceLinkDroppedCycle) <> 0) then
    Exit(False);
  Result := ((Flags and DeviceLinkWeak) = 0) or ((Flags and DeviceLinkInUse) <> 0);
end;

function ConsumerFollowsSupplier(constref Graph: TStopGraph; Consumer, Supplier: Pointer): Boolean;
var
  Index: LongInt;
  Kind: LongWord;
  Flags: LongWord;
begin
  for Index := 0 to Graph.LinkCount(Graph.Context, Consumer) - 1 do
    if (Graph.LinkAt(Graph.Context, Consumer, Index, Kind, Flags) = Supplier) and StopFollowsLink(Kind, Flags) then
      Exit(True);
  Result := False;
end;

function StopNodeIsBelow(constref Graph: TStopGraph; Node, Ancestor: Pointer): Boolean;
var
  Above: Pointer;
  Depth: LongInt;
begin
  Above := Graph.ParentOf(Graph.Context, Node);
  Depth := 0;
  while (Above <> nil) and (Depth < 256) do
  begin
    if Above = Ancestor then
      Exit(True);
    Above := Graph.ParentOf(Graph.Context, Above);
    Inc(Depth);
  end;
  Result := False;
end;

function StopPlanIndexOf(constref Plan: TStopPlan; Node: Pointer): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to Plan.Count - 1 do
    if Plan.Members[Index].Node = Node then
      Exit(Index);
  Result := -1;
end;

procedure AddMember(constref Graph: TStopGraph; var Plan: TStopPlan; Node: Pointer; Relation: TStopRelation;
  ByBus: Boolean);
var
  Member: ^TStopPlanMember;
begin
  if StopPlanIndexOf(Plan, Node) >= 0 then
    Exit;
  if Plan.Count = MaximumStopPlanMembers then
  begin
    Plan.Overflow := True;
    Exit;
  end;
  Member := @Plan.Members[Plan.Count];
  Member^.Node := Node;
  Member^.Relation := Relation;
  Member^.ByBus := ByBus;
  Member^.Stops := not ByBus and Graph.IsStarted(Graph.Context, Node);
  Inc(Plan.Count);
end;

procedure BuildStopPlan(constref Graph: TStopGraph; Target: Pointer; out Plan: TStopPlan);
var
  Next: LongInt;
  Item: Pointer;
  Index: LongInt;
  Other: Pointer;
  RemovedByBus: Boolean;
begin
  Plan.Count := 0;
  Plan.Overflow := False;
  Plan.StopCount := 0;
  AddMember(Graph, Plan, Target, StopRelationTarget, False);
  Next := 0;
  while Next < Plan.Count do
  begin
    Item := Plan.Members[Next].Node;
    { A bus that removes its children takes them (and what is below
      them) away itself; a node taken away by a bus goes with it. }
    RemovedByBus := Plan.Members[Next].ByBus or Graph.RemovesChildren(Graph.Context, Item);
    for Index := 0 to Graph.NodeCount(Graph.Context) - 1 do
    begin
      Other := Graph.NodeAt(Graph.Context, Index);
      if (Other = nil) or (Other = Item) or Graph.IsGone(Graph.Context, Other) then
        Continue;
      if Graph.ParentOf(Graph.Context, Other) = Item then
        AddMember(Graph, Plan, Other, StopRelationChild, RemovedByBus)
      else if ConsumerFollowsSupplier(Graph, Other, Item) then
        AddMember(Graph, Plan, Other, StopRelationConsumer, False);
    end;
    Inc(Next);
  end;
end;

{ Member Item has a dependent in the plan that stops and is not ordered
  yet. }
function HasPendingDependent(constref Graph: TStopGraph; constref Plan: TStopPlan; Item: LongInt;
  constref Ordered: array of Boolean): Boolean;
var
  Index: LongInt;
  Node: Pointer;
  Other: Pointer;
begin
  Node := Plan.Members[Item].Node;
  for Index := 0 to Plan.Count - 1 do
  begin
    if (Index = Item) or Ordered[Index] or not Plan.Members[Index].Stops then
      Continue;
    Other := Plan.Members[Index].Node;
    if StopNodeIsBelow(Graph, Other, Node) or ConsumerFollowsSupplier(Graph, Other, Node) then
      Exit(True);
  end;
  Result := False;
end;

procedure OrderStopPlan(constref Graph: TStopGraph; var Plan: TStopPlan);
var
  Ordered: array[0..MaximumStopPlanMembers - 1] of Boolean;
  Index: LongInt;
  Best: LongInt;
  Remaining: LongInt;
  Sequence: QWord;
  BestSequence: QWord;
begin
  Remaining := 0;
  for Index := 0 to Plan.Count - 1 do
  begin
    Ordered[Index] := not Plan.Members[Index].Stops;
    if Plan.Members[Index].Stops then
      Inc(Remaining);
  end;
  Plan.StopCount := 0;
  while Remaining > 0 do
  begin
    Best := -1;
    BestSequence := 0;
    for Index := 0 to Plan.Count - 1 do
    begin
      if Ordered[Index] or HasPendingDependent(Graph, Plan, Index, Ordered) then
        Continue;
      Sequence := Graph.StartSequence(Graph.Context, Plan.Members[Index].Node);
      if (Best < 0) or (Sequence > BestSequence) then
      begin
        Best := Index;
        BestSequence := Sequence;
      end;
    end;
    if Best < 0 then
      { A cycle the device manager should have dropped: the latest. }
      for Index := 0 to Plan.Count - 1 do
      begin
        if Ordered[Index] then
          Continue;
        Sequence := Graph.StartSequence(Graph.Context, Plan.Members[Index].Node);
        if (Best < 0) or (Sequence > BestSequence) then
        begin
          Best := Index;
          BestSequence := Sequence;
        end;
      end;
    Ordered[Best] := True;
    Plan.StopOrder[Plan.StopCount] := Best;
    Inc(Plan.StopCount);
    Dec(Remaining);
  end;
end;

end.
