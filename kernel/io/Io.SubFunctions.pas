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
  Function sub-nodes (migration phase 3a; docs/architecture/device-nodes.md,
  "Function sub-nodes"): the functions of one device that one driver
  claims and other drivers drive, as Linux's auxiliary bus
  (drivers/base/auxiliary.c) and multi-function device cells do.

  The parent's driver makes them from its start (CreateSubFunctionNode):
  each a node of bus DeviceBusSubFunction below the parent's, named by
  the parent's driver and the function ("hd-audio.codec",
  "cros-ec.hwmon"), with the interface the parent hands down (a routine
  table and its context) as the node's bus device. Drivers bind them by
  the matcher (Io.SubFunctionMatching), each on its own: started,
  stopped, restarted, rebound and unbound without the others.

  The parent is their supplier: they start after it, and anything that
  stops the parent's driver stops theirs first (they are below it, so
  the stop plan has them). After the parent's driver was removed its
  sub-nodes are detached (DetachSubFunctionNodes: no interface, waiting
  for their parent's driver); its next start makes them again and gets
  the same nodes back (by their place: the parent and the instance
  name, and the same function and identifiers), so a restart keeps
  their identifiers, history and administrator's choices, as USB's
  detached nodes do. Those its start did not make again are removed
  when it returns (RemoveUnclaimedSubFunctionNodes). A node removed
  takes its sub-nodes and composites with it.

  The nodes are the kernel's (never freed); the interface is the
  parent driver's, in its ledger, freed by its removal (after the
  sub-nodes stopped). Passive level.
}
unit Io.SubFunctions;

{$mode objfpc}

interface

uses
  Io.SubFunctionMatching,
  Io.DeviceNodes;

{ A sub-node of Parent (whose driver is starting it, or started) for
  function Identity.Name, its place Instance ("codec0": unique among
  Parent's sub-nodes), shown as Name, with Interface (the routine table
  its driver gets). The detached node at the same place is reused if its
  identity is the same; nil if the list of nodes is full. The node is
  offered to the drivers; it starts once Parent is started. }
function CreateSubFunctionNode(Parent: PDeviceNode; Instance: PChar; constref Identity: TSubFunctionIdentity;
  Name: PChar; Interface_: Pointer): PDeviceNode;
{ What the parent's driver handed down (nil while detached). }
function SubFunctionInterface(Node: PDeviceNode): Pointer;
{ The node whose driver made Node (its parent), nil if Node is no
  sub-node. }
function SubFunctionParent(Node: PDeviceNode): PDeviceNode;
{ How many live sub-nodes Parent has. }
function SubFunctionCountOf(Parent: PDeviceNode): LongInt;
{ For Io.DeviceStopping: Parent's driver was removed; its sub-nodes
  (stopped already) lose their interface. }
procedure DetachSubFunctionNodes(Parent: PDeviceNode);

{ The device manager's hooks. }
procedure InitializeSubFunctions;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Io.TextBuffers,
  Io.DeviceMatching,
  Io.DeviceManager,
  Debug.Output;

function IsLiveSubNode(Node: PDeviceNode): Boolean;
begin
  Result := (Node <> nil) and (Node^.Bus = DeviceBusSubFunction) and (Node^.State <> DeviceStateRemoved);
end;

function SameIdentity(constref First, Second: TSubFunctionIdentity): Boolean;
begin
  Result := TextIsEqual(@First.Name[0], @Second.Name[0]) and (First.HasCodecIdentity = Second.HasCodecIdentity) and
    (First.VendorId = Second.VendorId) and (First.DeviceId = Second.DeviceId) and
    (First.Revision = Second.Revision) and (First.SubsystemVendorId = Second.SubsystemVendorId) and
    (First.SubsystemId = Second.SubsystemId) and TextIsEqual(@First.WmiGuid[0], @Second.WmiGuid[0]);
end;

procedure FormatLocation(Parent: PDeviceNode; Instance: PChar; Location: PChar; Capacity: PtrUInt);
begin
  Location[0] := #0;
  AppendText(Location, Capacity, @Parent^.Location[0]);
  AppendText(Location, Capacity, '/');
  AppendText(Location, Capacity, Instance);
end;

{ Parent's detached sub-node at Location, nil if none (the tree's lock
  held). }
function FindDetached(Parent: PDeviceNode; Location: PChar): PDeviceNode;
var
  Child: PDeviceNode;
begin
  Child := Parent^.FirstChild;
  while Child <> nil do
  begin
    if IsLiveSubNode(Child) and ((Child^.Flags and DeviceNodeFlagDetached) <> 0) and
       TextIsEqual(@Child^.Location[0], Location) then
      Exit(Child);
    Child := Child^.NextSibling;
  end;
  Result := nil;
end;

procedure SayNode(Node: PDeviceNode; What: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('devices');
  DebugWrite(@Node^.Location[0]);
  DebugWrite(': ');
  DebugWriteLine(What);
  DebugEndMessage;
end;

function CreateSubFunctionNode(Parent: PDeviceNode; Instance: PChar; constref Identity: TSubFunctionIdentity;
  Name: PChar; Interface_: Pointer): PDeviceNode;
var
  Location: array[0..DeviceLocationLength - 1] of Char;
  Identifiers: array[0..DeviceMaximumIdentifiers - 1] of TMatchText;
  Old: PDeviceNode;
  Index: LongInt;
begin
  Result := nil;
  if (Parent = nil) or (Instance = nil) then
    Exit;
  FormatLocation(Parent, Instance, @Location[0], SizeOf(Location));
  LockDeviceTree;
  Old := FindDetached(Parent, @Location[0]);
  if (Old <> nil) and SameIdentity(Old^.SubFunction, Identity) then
  begin
    { The same function back at its place: the node comes back. }
    Old^.BusDevice := Interface_;
    Old^.Flags := Old^.Flags and not DeviceNodeFlagDetached;
    if Name <> nil then
      CopyText(@Old^.Name[0], Name, SizeOf(Old^.Name));
    NoteDeviceTreeChange;
    UnlockDeviceTree;
    if Old^.State = DeviceStateWaiting then
      SetDeviceNodeState(Old, DeviceStateFound, DeviceStatusNone, nil, 0);
    Exit(Old);
  end;
  UnlockDeviceTree;
  if Old <> nil then
  begin
    { Something else at its place now (another codec at the address). }
    SayNode(Old, 'another function is in its place: removed');
    RemoveDeviceNode(Old);
  end;

  Result := CreateDeviceNode(Parent, DeviceBusSubFunction);
  if Result = nil then
    Exit;
  CopyText(@Result^.Location[0], @Location[0], SizeOf(Result^.Location));
  if Name <> nil then
    CopyText(@Result^.Name[0], Name, SizeOf(Result^.Name))
  else
    CopyText(@Result^.Name[0], @Identity.Name[0], SizeOf(Result^.Name));
  Result^.SubFunction := Identity;
  Result^.Flags := DeviceNodeFlagSubFunction;
  Result^.BusDevice := Interface_;
  Result^.Pci := Parent^.Pci;
  if Identity.HasCodecIdentity then
  begin
    Result^.Pci.VendorId := Identity.VendorId;
    Result^.Pci.DeviceId := Identity.DeviceId;
    Result^.Pci.SubsystemVendorId := Identity.SubsystemVendorId;
    Result^.Pci.SubsystemId := Identity.SubsystemId;
  end;
  Result^.IdentifierCount := FormatSubFunctionIdentifiers(DeviceBusSubFunction, Identity, @Identifiers[0],
    DeviceMaximumIdentifiers);
  for Index := 0 to Result^.IdentifierCount - 1 do
    Result^.Identifiers[Index] := Identifiers[Index];
  SetNodeTextProperty(Result, 'function', @Identity.Name[0]);
  SetNodeReferenceProperty(Result, 'parent', Parent);
  PublishDeviceNode(Result);
  LockDeviceTree;
  Parent^.Flags := Parent^.Flags or DeviceNodeFlagHasSubFunctions;
  NoteDeviceTreeChange;
  UnlockDeviceTree;
  OfferDeviceNode(Result);
end;

function SubFunctionInterface(Node: PDeviceNode): Pointer;
begin
  Result := nil;
  if (Node <> nil) and (Node^.Bus = DeviceBusSubFunction) then
    Result := Node^.BusDevice;
end;

function SubFunctionParent(Node: PDeviceNode): PDeviceNode;
begin
  Result := nil;
  if (Node <> nil) and (Node^.Bus = DeviceBusSubFunction) then
    Result := Node^.Parent;
end;

function SubFunctionCountOf(Parent: PDeviceNode): LongInt;
var
  Child: PDeviceNode;
begin
  Result := 0;
  if Parent = nil then
    Exit;
  LockDeviceTree;
  Child := Parent^.FirstChild;
  while Child <> nil do
  begin
    if IsLiveSubNode(Child) then
      Inc(Result);
    Child := Child^.NextSibling;
  end;
  UnlockDeviceTree;
end;

procedure DetachSubFunctionNodes(Parent: PDeviceNode);
var
  Child: PDeviceNode;
  Detached: array[0..63] of PDeviceNode;
  Count: LongInt;
  Index: LongInt;
begin
  if Parent = nil then
    Exit;
  Count := 0;
  LockDeviceTree;
  Child := Parent^.FirstChild;
  while (Child <> nil) and (Count < Length(Detached)) do
  begin
    if IsLiveSubNode(Child) and ((Child^.Flags and DeviceNodeFlagDetached) = 0) then
    begin
      Child^.BusDevice := nil;
      Child^.Flags := Child^.Flags or DeviceNodeFlagDetached;
      Detached[Count] := Child;
      Inc(Count);
    end;
    Child := Child^.NextSibling;
  end;
  if Count > 0 then
    NoteDeviceTreeChange;
  UnlockDeviceTree;
  for Index := 0 to Count - 1 do
    if Detached[Index]^.State = DeviceStateStarted then
      { Its driver should have stopped with the parent's (the stop plan
        has it): it keeps running with an interface that is gone. }
      SayNode(Detached[Index], 'detached while its driver runs')
    else if Detached[Index]^.State <> DeviceStateUnbound then
      SetDeviceNodeState(Detached[Index], DeviceStateWaiting, DeviceStatusWaitingBusDevice,
        'made again when its parent''s driver starts', 0);
end;

{ After Parent's driver started: the detached sub-nodes it did not make
  again are gone. }
procedure RemoveUnclaimedSubFunctionNodes(Parent: PDeviceNode);
var
  Child: PDeviceNode;
  Unclaimed: array[0..63] of PDeviceNode;
  Count: LongInt;
  Index: LongInt;
begin
  Count := 0;
  LockDeviceTree;
  Child := Parent^.FirstChild;
  while (Child <> nil) and (Count < Length(Unclaimed)) do
  begin
    if IsLiveSubNode(Child) and ((Child^.Flags and DeviceNodeFlagDetached) <> 0) then
    begin
      Unclaimed[Count] := Child;
      Inc(Count);
    end;
    Child := Child^.NextSibling;
  end;
  UnlockDeviceTree;
  for Index := 0 to Count - 1 do
  begin
    SayNode(Unclaimed[Index], 'its parent''s driver did not make it again: removed');
    RemoveDeviceNode(Unclaimed[Index]);
  end;
end;

{ A removed node's sub-nodes and the composites below it go with it. }
procedure RemoveDependentNodes(Node: PDeviceNode);
var
  Child: PDeviceNode;
  Dependent: array[0..63] of PDeviceNode;
  Count: LongInt;
  Index: LongInt;
begin
  Count := 0;
  LockDeviceTree;
  Child := Node^.FirstChild;
  while (Child <> nil) and (Count < Length(Dependent)) do
  begin
    if ((Child^.Bus = DeviceBusSubFunction) or (Child^.Bus = DeviceBusComposite)) and
       (Child^.State <> DeviceStateRemoved) then
    begin
      Dependent[Count] := Child;
      Inc(Count);
    end;
    Child := Child^.NextSibling;
  end;
  UnlockDeviceTree;
  for Index := 0 to Count - 1 do
    RemoveDeviceNode(Dependent[Index]);
end;

procedure InitializeSubFunctions;
var
  Hooks: TDeviceManagerHooks;
begin
  ZeroMemory(@Hooks, SizeOf(Hooks));
  Hooks.AfterStart := @RemoveUnclaimedSubFunctionNodes;
  Hooks.NodeRemoved := @RemoveDependentNodes;
  RegisterDeviceManagerHooks(Hooks);
end;

end.
