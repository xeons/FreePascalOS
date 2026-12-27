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
  A device tree node's dependency links, as Linux's fw_devlink makes
  device links from its fwnode links (drivers/base/core.c,
  fw_devlink_create_devlink; drivers/of/property.c, of_link_to_phandle):

  - Each supplier Firmware.DeviceTreeSuppliers finds names a tree node;
    the supplier device is the device of that node, or of the nearest
    node above it that is one (a pin configuration below its pin
    controller, a clock output below its controller:
    fwnode_get_next_parent_dev).
  - A supplier that is the consumer itself (a property naming a node of
    its own) is no link; nor is one that is above the consumer in the
    device tree: a parent is a supplier of its children already.
  - A device named several times (three clocks of one controller) is
    one link, of the kind it was first named for (device_link_add
    returns the link there is).
  - A target with no device on it or above it gets an unresolved link
    (the device manager records it and does not wait), with the
    target's node, so the firmware's path can be shown.
  - Linux's optional bindings (iommus, iommu-map, dmas) give optional
    links.

  Whether a supplier can ever start (a node no driver matches, whose
  links Linux relaxes once the drivers are registered) is the device
  manager's to decide, from the supplier's state.

  Plain Pascal: make device-nodes-test runs it on the build machine.
}
unit Io.DeviceTreeLinks;

{$mode objfpc}
{$pointermath on}

interface

uses
  DeviceTree.Blob;

const
  MaximumDeviceTreeLinks = 16;
  { TDeviceTreeLink.Flags (the device manager's DeviceLink* flags). }
  DeviceTreeLinkOptional = $1;
  DeviceTreeLinkUnresolved = $4;

type
  { The device made for TreeNode, nil if it is none. }
  TDeviceOfTreeNode = function(Context: Pointer; TreeNode: LongInt): Pointer;
  { Device is below Ancestor in the device tree (a child, a grandchild). }
  TDeviceIsBelow = function(Context: Pointer; Device, Ancestor: Pointer): Boolean;

  TDeviceTreeLink = record
    { nil for an unresolved link. }
    Supplier: Pointer;
    { The tree node the property names. }
    TargetNode: LongInt;
    { DeviceLink*. }
    Kind: LongWord;
    Flags: LongWord;
    PropertyName: PChar;
  end;

  TDeviceTreeLinks = record
    Count: LongInt;
    { Suppliers that did not fit. }
    Dropped: LongInt;
    Items: array[0..MaximumDeviceTreeLinks - 1] of TDeviceTreeLink;
  end;

  TDeviceTreeLinkSource = record
    Tree: PDeviceTree;
    DeviceOf: TDeviceOfTreeNode;
    IsBelow: TDeviceIsBelow;
    Context: Pointer;
  end;

{ The links of Consumer, the device made for tree node ConsumerNode. }
procedure DeriveDeviceTreeLinks(constref Source: TDeviceTreeLinkSource; ConsumerNode: LongInt; Consumer: Pointer;
  out Links: TDeviceTreeLinks);
{ The device of TreeNode or of the nearest node above it; nil if none. }
function DeviceAtOrAbove(constref Source: TDeviceTreeLinkSource; TreeNode: LongInt): Pointer;

implementation

uses
  Firmware.DeviceTreeSuppliers;

type
  TDerivation = record
    Source: ^TDeviceTreeLinkSource;
    ConsumerNode: LongInt;
    Consumer: Pointer;
    Links: ^TDeviceTreeLinks;
  end;
  PDerivation = ^TDerivation;

function DeviceAtOrAbove(constref Source: TDeviceTreeLinkSource; TreeNode: LongInt): Pointer;
var
  Step: Integer;
begin
  Result := nil;
  Step := 0;
  while (TreeNode <> NoNode) and (Step < MaximumDeviceTreeDepth) do
  begin
    Result := Source.DeviceOf(Source.Context, TreeNode);
    if Result <> nil then
      Exit;
    TreeNode := ParentNode(Source.Tree^, TreeNode);
    Inc(Step);
  end;
  Result := nil;
end;

{ Node is Ancestor or below it in the tree. }
function TreeNodeIsWithin(constref Tree: TDeviceTree; Node, Ancestor: LongInt): Boolean;
var
  Step: Integer;
begin
  Step := 0;
  while (Node <> NoNode) and (Step < MaximumDeviceTreeDepth) do
  begin
    if Node = Ancestor then
      Exit(True);
    Node := ParentNode(Tree, Node);
    Inc(Step);
  end;
  Result := False;
end;

procedure AddLink(var Links: TDeviceTreeLinks; Supplier: Pointer; constref Found: TDeviceTreeSupplier);
var
  Index: LongInt;
begin
  for Index := 0 to Links.Count - 1 do
    if ((Supplier <> nil) and (Links.Items[Index].Supplier = Supplier)) or
       ((Supplier = nil) and (Links.Items[Index].Supplier = nil) and
        (Links.Items[Index].TargetNode = Found.Node)) then
    begin
      { Named again by a binding that is not optional: then it is not. }
      if not Found.Optional then
        Links.Items[Index].Flags := Links.Items[Index].Flags and not DeviceTreeLinkOptional;
      Exit;
    end;
  if Links.Count >= MaximumDeviceTreeLinks then
  begin
    Inc(Links.Dropped);
    Exit;
  end;
  Links.Items[Links.Count].Supplier := Supplier;
  Links.Items[Links.Count].TargetNode := Found.Node;
  Links.Items[Links.Count].Kind := Found.Kind;
  Links.Items[Links.Count].Flags := 0;
  if Found.Optional then
    Links.Items[Links.Count].Flags := DeviceTreeLinkOptional;
  if Supplier = nil then
    Links.Items[Links.Count].Flags := Links.Items[Links.Count].Flags or DeviceTreeLinkUnresolved;
  Links.Items[Links.Count].PropertyName := Found.PropertyName;
  Inc(Links.Count);
end;

procedure SupplierFound(Context: Pointer; constref Found: TDeviceTreeSupplier);
var
  Derivation: PDerivation;
  Supplier: Pointer;
begin
  Derivation := PDerivation(Context);
  { A node of the consumer's own (its interrupt controller part, its
    ports) is no supplier. }
  if TreeNodeIsWithin(Derivation^.Source^.Tree^, Found.Node, Derivation^.ConsumerNode) then
    Exit;
  Supplier := DeviceAtOrAbove(Derivation^.Source^, Found.Node);
  if Supplier = Derivation^.Consumer then
    Exit;
  if (Supplier <> nil) and Derivation^.Source^.IsBelow(Derivation^.Source^.Context, Derivation^.Consumer,
     Supplier) then
    Exit;
  AddLink(Derivation^.Links^, Supplier, Found);
end;

procedure DeriveDeviceTreeLinks(constref Source: TDeviceTreeLinkSource; ConsumerNode: LongInt; Consumer: Pointer;
  out Links: TDeviceTreeLinks);
var
  Derivation: TDerivation;
begin
  Links.Count := 0;
  Links.Dropped := 0;
  Derivation.Source := @Source;
  Derivation.ConsumerNode := ConsumerNode;
  Derivation.Consumer := Consumer;
  Derivation.Links := @Links;
  FindDeviceTreeSuppliers(Source.Tree^, ConsumerNode, @SupplierFound, @Derivation);
end;

end.
