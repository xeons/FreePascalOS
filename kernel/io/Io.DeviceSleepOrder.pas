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
  The order system sleep and a driver stop walk devices in
  (docs/architecture/stop-and-start.md, "Order"): a node comes after
  its parent and after its suppliers, and among nodes free to go next
  the one started first goes first (Linux's dpm_list is probe order,
  device links move a consumer after its supplier). Sleep suspends in
  the reverse of this order and resumes in it; a stop stops the
  dependents of a node before the node.

  Plain Pascal, no kernel units: the host tests check it
  (tools/DeviceNodesTest).
}
unit Io.DeviceSleepOrder;

{$mode objfpc}

interface

const
  MaximumOrderedNodes = 512;
  MaximumOrderedSuppliers = 8;

type
  { One node as the order sees it; indexes into the same array. }
  TOrderedNode = record
    { -1 for none (or a parent not in the set). }
    Parent: LongInt;
    SupplierCount: LongInt;
    Suppliers: array[0..MaximumOrderedSuppliers - 1] of LongInt;
    { When its driver started (0: never, after every started node). }
    StartSequence: QWord;
  end;
  POrderedNode = ^TOrderedNode;

  TNodeOrder = array[0..MaximumOrderedNodes - 1] of LongInt;

{ Writes the indexes of Nodes[0..Count-1] into Order, each after its
  parent and suppliers. A cycle (links make none: the device manager
  drops a link that would close one) is broken by taking the earliest
  started of what is left. False if Count is too large. }
function OrderNodes(Nodes: POrderedNode; Count: LongInt; out Order: TNodeOrder): Boolean;
{ True if Order puts every node after its parent and suppliers. }
function OrderIsValid(Nodes: POrderedNode; Count: LongInt; constref Order: TNodeOrder): Boolean;

implementation

{$pointermath on}

function SequenceKey(Sequence: QWord): QWord;
begin
  if Sequence = 0 then
    Result := High(QWord)
  else
    Result := Sequence;
end;

function OrderNodes(Nodes: POrderedNode; Count: LongInt; out Order: TNodeOrder): Boolean;
var
  Placed: array[0..MaximumOrderedNodes - 1] of Boolean;
  Written: LongInt;
  Index: LongInt;
  Supplier: LongInt;
  Best: LongInt;
  BestAny: LongInt;
  Ready: Boolean;
begin
  Result := (Count >= 0) and (Count <= MaximumOrderedNodes);
  if not Result then
    Exit;
  for Index := 0 to Count - 1 do
    Placed[Index] := False;
  Written := 0;
  while Written < Count do
  begin
    Best := -1;
    BestAny := -1;
    for Index := 0 to Count - 1 do
    begin
      if Placed[Index] then
        Continue;
      if (BestAny < 0) or (SequenceKey(Nodes[Index].StartSequence) < SequenceKey(Nodes[BestAny].StartSequence)) then
        BestAny := Index;
      Ready := (Nodes[Index].Parent < 0) or (Nodes[Index].Parent >= Count) or Placed[Nodes[Index].Parent];
      for Supplier := 0 to Nodes[Index].SupplierCount - 1 do
        if (Nodes[Index].Suppliers[Supplier] >= 0) and (Nodes[Index].Suppliers[Supplier] < Count) and
           (Nodes[Index].Suppliers[Supplier] <> Index) and not Placed[Nodes[Index].Suppliers[Supplier]] then
          Ready := False;
      if Ready and ((Best < 0) or
         (SequenceKey(Nodes[Index].StartSequence) < SequenceKey(Nodes[Best].StartSequence))) then
        Best := Index;
    end;
    if Best < 0 then
      Best := BestAny;
    Placed[Best] := True;
    Order[Written] := Best;
    Inc(Written);
  end;
end;

function OrderIsValid(Nodes: POrderedNode; Count: LongInt; constref Order: TNodeOrder): Boolean;
var
  Position: array[0..MaximumOrderedNodes - 1] of LongInt;
  Index: LongInt;
  Supplier: LongInt;
  Other: LongInt;
begin
  Result := False;
  if (Count < 0) or (Count > MaximumOrderedNodes) then
    Exit;
  for Index := 0 to Count - 1 do
    Position[Index] := -1;
  for Index := 0 to Count - 1 do
  begin
    if (Order[Index] < 0) or (Order[Index] >= Count) or (Position[Order[Index]] >= 0) then
      Exit;
    Position[Order[Index]] := Index;
  end;
  for Index := 0 to Count - 1 do
  begin
    Other := Nodes[Index].Parent;
    if (Other >= 0) and (Other < Count) and (Position[Other] > Position[Index]) then
      Exit;
    for Supplier := 0 to Nodes[Index].SupplierCount - 1 do
    begin
      Other := Nodes[Index].Suppliers[Supplier];
      if (Other >= 0) and (Other < Count) and (Other <> Index) and (Position[Other] > Position[Index]) then
        Exit;
    end;
  end;
  Result := True;
end;

end.
