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
  The device tree as a bus (docs/architecture/device-nodes.md, "The
  device tree"): a device node for each of the tree's devices
  (Io.DeviceTreePopulation: the root's children with a "compatible",
  and those of the simple buses below, as Linux's of_platform_populate
  makes platform devices), each with its platform device
  (Io.DeviceTreeDevices).

  - Location: the node's path ("/soc@107c000000/serial@7d001000");
    name: the node's name and its first compatible string.
  - Identifiers: the compatible strings in order ("dt:arm,pl011-axi",
    "dt:arm,pl011", "dt:arm,primecell"), what drivers' rules match
    (Io.DeviceTreeMatching).
  - Properties: dt.phandle, dma-coherent, pci.segment of a PCI host.
  - Resources: the memory ranges and interrupts Io.DeviceTreeDevices
    translated (an interrupt numbered by another controller, as RP1's
    peripherals' are, marked local).
  - Parent: the node made for the nearest tree node above it, else the
    root ("This computer").
  - Links: each node's suppliers (Io.DeviceTreeLinks, Linux's
    fw_devlink), made once every node of the step exists and was
    offered: a supplier no driver matches never starts, and its link
    is relaxed (kept, not waited for), as Linux relaxes such links once
    its drivers are registered.

  The nodes below a device that is no simple bus are its driver's to
  make, with CreateDeviceTreeChildNodes when it starts, as Linux's
  drivers populate their nodes: the firmware's (its clocks, below its
  node), and those below a PCI host, which describe PCI devices: the
  driver of the PCI function the tree describes (Drivers.Rp1) makes
  RP1's peripherals below RP1's node. That function's tree node is its
  companion: the peripherals' links to it (their interrupt controller)
  are links to their parent, so no link.
}
unit Io.DeviceTreeBus;

{$mode objfpc}

interface

uses
  Io.DeviceNodes,
  Io.PlatformDevices;

{ Nodes for the tree's devices, offered, with their links. Returns how
  many were made. }
function CreateDeviceTreeNodes: LongInt;
{ For a driver populating its tree node Companion (the firmware's), or
  that of the PCI function it drives (RP1's, then Companion's node):
  nodes for Companion's children, children of Parent, offered, with
  their links. }
function CreateDeviceTreeChildNodes(Parent: PDeviceNode; Companion: LongInt): LongInt;
{ The removal of such a driver (docs/architecture/stop-and-start.md):
  the nodes CreateDeviceTreeChildNodes made are removed, their devices
  free for the next start's (which moves the links other nodes had to
  them to the new ones). False, and nothing removed, while a driver is
  still on one (the stop plan stops them first). }
function RemoveDeviceTreeChildNodes(Parent: PDeviceNode; Companion: LongInt): Boolean;

{ The platform device of a device tree node, nil for another bus's. }
function PlatformDeviceOfNode(Node: PDeviceNode): PPlatformDevice;
{ The device node of tree node TreeNode, nil if none was made. }
function DeviceNodeOfTreeNode(TreeNode: LongInt): PDeviceNode;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  DeviceTree.Blob,
  Firmware.DeviceTree,
  Io.DeviceTreePopulation,
  Io.TextBuffers,
  Io.DeviceTreeMatching,
  Io.DeviceTreeLinks,
  Io.DeviceManager,
  Io.FirmwareGraph,
  Debug.Output;

const
  MaximumCompanions = 16;
  MaximumMade = MaximumPlatformDevices;

type
  TCompanion = record
    TreeNode: LongInt;
    Node: PDeviceNode;
  end;

var
  Companions: array[0..MaximumCompanions - 1] of TCompanion;
  CompanionCount: LongInt;
  { The nodes of the step under way (their links come after). }
  Made: array[0..MaximumMade - 1] of PDeviceNode;
  MadeCount: LongInt;

function PlatformDeviceOfNode(Node: PDeviceNode): PPlatformDevice;
begin
  if (Node = nil) or (Node^.Bus <> DeviceBusDeviceTree) then
    Exit(nil);
  Result := PPlatformDevice(Node^.BusDevice);
end;

function DeviceNodeOfTreeNode(TreeNode: LongInt): PDeviceNode;
var
  Index: Integer;
  Device: PPlatformDevice;
begin
  Result := nil;
  if TreeNode = NoNode then
    Exit;
  for Index := 0 to CompanionCount - 1 do
    if Companions[Index].TreeNode = TreeNode then
      Exit(Companions[Index].Node);
  for Index := 0 to PlatformDeviceCount - 1 do
  begin
    Device := PlatformDeviceAt(Index);
    if (Device^.DeviceTreeNode = TreeNode) and (Device^.DeviceNode <> nil) then
      Exit(PDeviceNode(Device^.DeviceNode));
  end;
end;

{ --- One node ------------------------------------------------------------ }

{ The node made for the nearest tree node above TreeNode, Fallback if
  none. }
function ParentOf(Tree: PDeviceTree; TreeNode: LongInt; Fallback: PDeviceNode): PDeviceNode;
var
  Step: Integer;
begin
  Step := 0;
  TreeNode := ParentNode(Tree^, TreeNode);
  while (TreeNode <> NoNode) and (Step < MaximumDeviceTreeDepth) do
  begin
    Result := DeviceNodeOfTreeNode(TreeNode);
    if Result <> nil then
      Exit;
    TreeNode := ParentNode(Tree^, TreeNode);
    Inc(Step);
  end;
  Result := Fallback;
end;

procedure NameNode(Node: PDeviceNode; Tree: PDeviceTree; TreeNode: LongInt);
var
  Name: PChar;
  Index: Integer;
begin
  Name := NodeName(Tree^, TreeNode);
  Index := 0;
  while (Name[Index] <> #0) and (Name[Index] <> '@') and (Index < High(Node^.Name) - 1) do
  begin
    Node^.Name[Index] := Name[Index];
    Inc(Index);
  end;
  Node^.Name[Index] := #0;
  if Node^.Compatible.Count > 0 then
  begin
    AppendText(@Node^.Name[0], SizeOf(Node^.Name), ' (');
    AppendText(@Node^.Name[0], SizeOf(Node^.Name), @Node^.Compatible.Strings[0][0]);
    AppendText(@Node^.Name[0], SizeOf(Node^.Name), ')');
  end;
end;

procedure DescribeIdentity(Node: PDeviceNode; Device: PPlatformDevice);
var
  Index: Integer;
begin
  AddCompatibleString(Node^.Compatible, @Device^.HardwareId[0]);
  for Index := 0 to Device^.CompatibleIdCount - 1 do
    AddCompatibleString(Node^.Compatible, @Device^.CompatibleIds[Index][0]);
  Node^.IdentifierCount := FormatCompatibleIdentifiers(Node^.Compatible, @Node^.Identifiers[0][0],
    DeviceMaximumIdentifiers);
end;

procedure DescribeResources(Node: PDeviceNode; Device: PPlatformDevice);
var
  Index: Integer;
  Flags: LongWord;
begin
  Node^.ResourceCount := 0;
  for Index := 0 to Device^.Resources.MemoryCount - 1 do
    AddNodeResource(Node, DeviceResourceMemory, LongWord(Index), 0, Device^.Resources.Memory[Index].Start,
      Device^.Resources.Memory[Index].Length);
  for Index := 0 to Device^.Resources.InterruptCount - 1 do
  begin
    Flags := 0;
    if Device^.Resources.Interrupts[Index].LevelTriggered then
      Flags := Flags or DeviceResourceLevelTriggered;
    if Device^.Resources.Interrupts[Index].ActiveLow then
      Flags := Flags or DeviceResourceActiveLow;
    if Assigned(Device^.InterruptConnect) then
      Flags := Flags or DeviceResourceInterruptLocal;
    AddNodeResource(Node, DeviceResourceInterrupt, LongWord(Index), Flags, Device^.Resources.Interrupts[Index].Number,
      0);
  end;
end;

procedure DescribeProperties(Node: PDeviceNode; Device: PPlatformDevice; Tree: PDeviceTree);
var
  Phandle: LongWord;
begin
  Phandle := NodePhandle(Tree^, Device^.DeviceTreeNode);
  if Phandle <> 0 then
    SetNodeIntegerProperty(Node, 'dt.phandle', Phandle);
  if Device^.HasCoherencyObject and Device^.Dma.Coherent then
    SetNodeIntegerProperty(Node, 'dma-coherent', 1);
  if NodeHasProperty(Tree^, Device^.DeviceTreeNode, 'linux,pci-domain') then
    SetNodeIntegerProperty(Node, 'pci.segment', Device^.Segment);
  DescribeFirmwareGraph(Node);
end;

function MakeNode(Device: PPlatformDevice; Parent: PDeviceNode): PDeviceNode;
var
  Tree: PDeviceTree;
  Previous: PDeviceNode;
begin
  Result := nil;
  if MadeCount >= MaximumMade then
    Exit;
  Tree := SystemDeviceTree;
  { The node a removal left (nodes are never freed). }
  Previous := FindDeviceNodeOfBusDevice(DeviceBusDeviceTree, Device);
  if (Previous <> nil) and (Previous^.State <> DeviceStateRemoved) then
    Previous := nil;
  Result := CreateDeviceNode(Parent, DeviceBusDeviceTree);
  if Result = nil then
    Exit;
  CopyText(@Result^.Location[0], @Device^.Path[0], SizeOf(Result^.Location));
  Result^.BusDevice := Device;
  Result^.BusIndex := Device^.DeviceTreeNode;
  DescribeIdentity(Result, Device);
  NameNode(Result, Tree, Device^.DeviceTreeNode);
  DescribeProperties(Result, Device, Tree);
  DescribeResources(Result, Device);
  PublishDeviceNode(Result);
  Device^.DeviceNode := Result;
  if Previous <> nil then
    MoveDeviceLinksToNode(Previous, Result);
  Made[MadeCount] := Result;
  Inc(MadeCount);
end;

{ --- Links ------------------------------------------------------------------ }

function DeviceOfTreeNode(Context: Pointer; TreeNode: LongInt): Pointer;
begin
  Result := DeviceNodeOfTreeNode(TreeNode);
end;

function DeviceIsBelow(Context: Pointer; Device, Ancestor: Pointer): Boolean;
begin
  Result := NodeIsBelow(PDeviceNode(Device), PDeviceNode(Ancestor));
end;

{ "/soc@107c000000/clocks" of TreeNode, into Path. }
procedure PathOf(Tree: PDeviceTree; TreeNode: LongInt; Path: PChar; Capacity: PtrUInt);
var
  Chain: array[0..MaximumDeviceTreeDepth - 1] of LongInt;
  Depth: Integer;
  Index: Integer;
begin
  Path[0] := #0;
  Depth := 0;
  while (TreeNode <> NoNode) and (TreeNode <> RootNode(Tree^)) and (Depth < MaximumDeviceTreeDepth) do
  begin
    Chain[Depth] := TreeNode;
    Inc(Depth);
    TreeNode := ParentNode(Tree^, TreeNode);
  end;
  for Index := Depth - 1 downto 0 do
  begin
    AppendText(Path, Capacity, '/');
    AppendText(Path, Capacity, NodeName(Tree^, Chain[Index]));
  end;
  if Path[0] = #0 then
    AppendText(Path, Capacity, '/');
end;

procedure AddLinksOf(Node: PDeviceNode);
var
  Source: TDeviceTreeLinkSource;
  Links: TDeviceTreeLinks;
  Index: LongInt;
  Supplier: PDeviceNode;
  Flags: LongWord;
  Path: array[0..DevicePropertyTextLength - 1] of Char;
begin
  Source.Tree := SystemDeviceTree;
  Source.DeviceOf := @DeviceOfTreeNode;
  Source.IsBelow := @DeviceIsBelow;
  Source.Context := nil;
  DeriveDeviceTreeLinks(Source, Node^.BusIndex, Node, Links);
  for Index := 0 to Links.Count - 1 do
  begin
    Supplier := PDeviceNode(Links.Items[Index].Supplier);
    Flags := 0;
    if (Links.Items[Index].Flags and DeviceTreeLinkOptional) <> 0 then
      Flags := DeviceLinkOptional;
    { No driver matches the supplier: it never starts (Linux relaxes the
      link once its drivers are registered; ours all are). }
    if (Supplier <> nil) and (Supplier^.State = DeviceStateNoDriver) and
       (Supplier^.StatusCode = DeviceStatusNoDriverMatch) then
      Flags := Flags or DeviceLinkRelaxed;
    PathOf(Source.Tree, Links.Items[Index].TargetNode, @Path[0], SizeOf(Path));
    AddDeviceLink(Node, Supplier, Links.Items[Index].Kind, Flags, @Path[0]);
  end;
  if Links.Dropped > 0 then
  begin
    DebugBeginMessage;
    DebugWriteTag('devices');
    DebugWrite(@Node^.Location[0]);
    DebugWrite(': ');
    DebugWriteDecimal(Links.Dropped);
    DebugWriteLine(' more suppliers than a node keeps links for: not linked');
    DebugEndMessage;
  end;
end;

{ Offers the step's nodes, then links them (a supplier's state is known
  once it was offered). }
function FinishStep: LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to MadeCount - 1 do
    OfferDeviceNode(Made[Index]);
  for Index := 0 to MadeCount - 1 do
    AddLinksOf(Made[Index]);
  Result := MadeCount;
  MadeCount := 0;
end;

{ --- The steps ------------------------------------------------------------- }

function CreateDeviceTreeNodes: LongInt;
var
  Index: Integer;
  Device: PPlatformDevice;
  Tree: PDeviceTree;
begin
  Result := 0;
  if not DeviceTreeIsAvailable then
    Exit;
  Tree := SystemDeviceTree;
  MadeCount := 0;
  { Depth first, so a parent is made before its children. }
  for Index := 0 to PlatformDeviceCount - 1 do
  begin
    Device := PlatformDeviceAt(Index);
    if (Device^.DeviceTreeNode = NoDeviceTreeNode) or (Device^.DeviceNode <> nil) or
       not NodeIsPopulatedBelow(Tree^, Device^.DeviceTreeNode, RootNode(Tree^), False) then
      Continue;
    MakeNode(Device, ParentOf(Tree, Device^.DeviceTreeNode, nil));
  end;
  Result := FinishStep;
end;

function CreateDeviceTreeChildNodes(Parent: PDeviceNode; Companion: LongInt): LongInt;
var
  Index: Integer;
  Device: PPlatformDevice;
  Tree: PDeviceTree;
begin
  Result := 0;
  if not DeviceTreeIsAvailable or (Parent = nil) or (Companion = NoNode) then
    Exit;
  Tree := SystemDeviceTree;
  { Another bus's node (RP1's PCI function): the tree node is its
    companion, whose path is its firmware path. }
  if (Parent^.Bus <> DeviceBusDeviceTree) and (CompanionCount < MaximumCompanions) then
  begin
    LockDeviceTree;
    PathOf(Tree, Companion, @Parent^.FirmwarePath[0], SizeOf(Parent^.FirmwarePath));
    NoteDeviceTreeChange;
    UnlockDeviceTree;
    Companions[CompanionCount].TreeNode := Companion;
    Companions[CompanionCount].Node := Parent;
    Inc(CompanionCount);
  end;
  MadeCount := 0;
  for Index := 0 to PlatformDeviceCount - 1 do
  begin
    Device := PlatformDeviceAt(Index);
    if (Device^.DeviceTreeNode = NoDeviceTreeNode) or (Device^.DeviceNode <> nil) or
       not NodeIsPopulatedBelow(Tree^, Device^.DeviceTreeNode, Companion, True) then
      Continue;
    MakeNode(Device, ParentOf(Tree, Device^.DeviceTreeNode, Parent));
  end;
  Result := FinishStep;
end;

function IsMadeBelow(Device: PPlatformDevice; Companion: LongInt): Boolean;
begin
  { What CreateDeviceTreeChildNodes made nodes for. }
  Result := (Device^.DeviceTreeNode <> NoDeviceTreeNode) and (Device^.DeviceNode <> nil) and
    NodeIsPopulatedBelow(SystemDeviceTree^, Device^.DeviceTreeNode, Companion, True);
end;

function RemoveDeviceTreeChildNodes(Parent: PDeviceNode; Companion: LongInt): Boolean;
var
  Index: Integer;
  Kept: Integer;
  Device: PPlatformDevice;
  Node: PDeviceNode;
begin
  Result := True;
  if not DeviceTreeIsAvailable or (Parent = nil) or (Companion = NoNode) then
    Exit;
  for Index := 0 to PlatformDeviceCount - 1 do
  begin
    Device := PlatformDeviceAt(Index);
    if not IsMadeBelow(Device, Companion) then
      Continue;
    Node := PDeviceNode(Device^.DeviceNode);
    if (Node^.State = DeviceStateStarted) or (Node^.State = DeviceStateStarting) or
       (Node^.State = DeviceStateStopping) then
      Exit(False);
  end;
  for Index := 0 to PlatformDeviceCount - 1 do
  begin
    Device := PlatformDeviceAt(Index);
    if not IsMadeBelow(Device, Companion) then
      Continue;
    Node := PDeviceNode(Device^.DeviceNode);
    Device^.DeviceNode := nil;
    Device^.DriverName := nil;
    RemoveDeviceNode(Node);
  end;
  Kept := 0;
  for Index := 0 to CompanionCount - 1 do
    if Companions[Index].Node <> Parent then
    begin
      Companions[Kept] := Companions[Index];
      Inc(Kept);
    end;
  CompanionCount := Kept;
end;

end.
