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
  The decisions of composite nodes (migration phase 3a;
  docs/architecture/device-nodes.md, "Composite nodes"), apart from the
  device tree so the host tests (tools/DeviceNodesTest) can model the
  parts (a GPU's display and an HD Audio codec) and check them.

  A composite is described by its parts, each with a role, whether the
  composite needs it, and a test of the node that plays it. Which node
  plays a part: the first live node (in node order) the part's test
  takes that plays no other part of the same composite, as Linux's
  component framework takes the first component a match entry
  compares equal to. A part keeps its node until that node goes (it is
  removed, or its driver fails or stops): then the part is empty again
  and is filled anew by the next node that passes the test.

  The composite may start (its driver be bound, Linux's aggregate
  driver's bind) only when every required part has a node and each
  such node is started; until then it waits, naming every part that
  is missing and how the others are. A part that is lost while the
  composite runs stops the composite first (Linux's
  take_down_aggregate_device).
}
unit Io.CompositeAssembly;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls;

const
  MaximumCompositeParts = DeviceMaximumParts;

type
  { How the node of a part is. }
  TPartCondition = (
    PartWithoutNode,
    { Its node has no started driver yet (found, waiting, starting). }
    PartPending,
    PartStarted,
    { Its node's driver failed, or it has none (a part nothing drives). }
    PartNotWorking);

  TCompositeReadiness = (
    { A required part has no node. }
    CompositeMissingParts,
    { Every required part has a node; some are not started. }
    CompositeWaitingForParts,
    CompositeReady);

  TCompositePartView = record
    Required: Boolean;
    Condition: TPartCondition;
  end;

  { The device tree as the parts' search sees it; nodes are the
    caller's handles. }
  TCompositeGraph = record
    Context: Pointer;
    NodeCount: function(Context: Pointer): LongInt;
    NodeAt: function(Context: Pointer; Index: LongInt): Pointer;
    { Removed (never a part). }
    IsGone: function(Context: Pointer; Node: Pointer): Boolean;
    { Part Index of Composite would take Node. }
    PartTakes: function(Context: Pointer; Composite: Pointer; PartIndex: LongInt; Node: Pointer): Boolean;
  end;

function CompositeReadinessOf(const Parts: array of TCompositePartView; Count: LongInt): TCompositeReadiness;
{ The first required part without a node, else the first required part
  not started; -1 if none. }
function FirstPartWaitedFor(const Parts: array of TCompositePartView; Count: LongInt): LongInt;
{ The node part PartIndex of Composite should get: the first live one
  its test takes that is not in Taken (the other parts' nodes, Count of
  them; the composite itself never), nil if none. }
function FindPartNode(constref Graph: TCompositeGraph; Composite: Pointer; PartIndex: LongInt;
  const Taken: array of Pointer; TakenCount: LongInt): Pointer;
{ A part's node going stops the composite first when it runs and the
  part is required; an optional part's loss is told to its driver. }
function PartLossStopsComposite(CompositeStarted, PartRequired: Boolean): Boolean;
{ "waits for its parts: display (no node yet), codec (starting)" into
  Text (Capacity); Roles the parts' role names. }
procedure DescribeCompositeWait(const Parts: array of TCompositePartView; const Roles: array of PChar;
  Count: LongInt; Text: PChar; Capacity: PtrUInt);

implementation

uses
  Io.TextBuffers;

function CompositeReadinessOf(const Parts: array of TCompositePartView; Count: LongInt): TCompositeReadiness;
var
  Index: LongInt;
begin
  Result := CompositeReady;
  for Index := 0 to Count - 1 do
  begin
    if not Parts[Index].Required then
      Continue;
    if Parts[Index].Condition = PartWithoutNode then
      Exit(CompositeMissingParts);
    if Parts[Index].Condition <> PartStarted then
      Result := CompositeWaitingForParts;
  end;
end;

function FirstPartWaitedFor(const Parts: array of TCompositePartView; Count: LongInt): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to Count - 1 do
    if Parts[Index].Required and (Parts[Index].Condition = PartWithoutNode) then
      Exit(Index);
  for Index := 0 to Count - 1 do
    if Parts[Index].Required and (Parts[Index].Condition <> PartStarted) then
      Exit(Index);
  Result := -1;
end;

function IsTaken(Node: Pointer; const Taken: array of Pointer; TakenCount: LongInt): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to TakenCount - 1 do
    if Taken[Index] = Node then
      Exit(True);
  Result := False;
end;

function FindPartNode(constref Graph: TCompositeGraph; Composite: Pointer; PartIndex: LongInt;
  const Taken: array of Pointer; TakenCount: LongInt): Pointer;
var
  Index: LongInt;
  Node: Pointer;
begin
  for Index := 0 to Graph.NodeCount(Graph.Context) - 1 do
  begin
    Node := Graph.NodeAt(Graph.Context, Index);
    if (Node = nil) or (Node = Composite) or Graph.IsGone(Graph.Context, Node) or IsTaken(Node, Taken, TakenCount) then
      Continue;
    if Graph.PartTakes(Graph.Context, Composite, PartIndex, Node) then
      Exit(Node);
  end;
  Result := nil;
end;

function PartLossStopsComposite(CompositeStarted, PartRequired: Boolean): Boolean;
begin
  Result := CompositeStarted and PartRequired;
end;

function ConditionText(Condition: TPartCondition): PChar;
begin
  case Condition of
    PartWithoutNode: Result := 'no node yet';
    PartPending: Result := 'not started';
    PartStarted: Result := 'started';
  else
    Result := 'not working';
  end;
end;

procedure DescribeCompositeWait(const Parts: array of TCompositePartView; const Roles: array of PChar;
  Count: LongInt; Text: PChar; Capacity: PtrUInt);
var
  Index: LongInt;
  Listed: Boolean;
begin
  Text[0] := #0;
  AppendText(Text, Capacity, 'waits for its parts: ');
  Listed := False;
  { The missing first, then those not started. }
  for Index := 0 to Count - 1 do
    if Parts[Index].Required and (Parts[Index].Condition = PartWithoutNode) then
    begin
      if Listed then
        AppendText(Text, Capacity, ', ');
      AppendText(Text, Capacity, Roles[Index]);
      AppendText(Text, Capacity, ' (no node yet)');
      Listed := True;
    end;
  for Index := 0 to Count - 1 do
    if Parts[Index].Required and (Parts[Index].Condition <> PartWithoutNode) and
       (Parts[Index].Condition <> PartStarted) then
    begin
      if Listed then
        AppendText(Text, Capacity, ', ');
      AppendText(Text, Capacity, Roles[Index]);
      AppendText(Text, Capacity, ' (');
      AppendText(Text, Capacity, ConditionText(Parts[Index].Condition));
      AppendText(Text, Capacity, ')');
      Listed := True;
    end;
  if not Listed then
    AppendText(Text, Capacity, 'none');
end;

end.
