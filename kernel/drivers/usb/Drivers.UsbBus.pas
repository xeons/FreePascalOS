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
  The USB bus's device nodes (migration phase 1, the USB step:
  docs/architecture/device-nodes.md, "USB").

  A configured device gets a node, and each of its interfaces a node
  below it, as Linux has a usb_device with its usb_interfaces:

  - the device's node is below the node of the hub it is on, or of its
    controller's PCI function on a root port (the root of the tree for
    a platform controller, which has no node yet). Its location is
    Linux's name for it, the controller's number and the port path
    ("1-3.2"); its identity the device descriptor's vendor, product,
    release and class triple; its properties where it is (controller,
    root port, port path, depth, route string), its speed, its
    configuration and how many interfaces it has. The generic device
    driver "usb" (Linux's usb_generic) binds it: its configuration is
    chosen already;
  - an interface's node is at "1-3.2:1.0" (configuration 1, interface
    0), with the device's identity and the interface's class triple and
    number (setting 0's), its settings and endpoints as properties.
    Interface drivers bind it (Drivers.UsbInterfaces).

  The nodes are removed when the device is taken away (unplugged, its
  hub or controller gone, or failed): its interfaces' first, then its
  own, each posting its removal, after its class drivers were told.
  The device's record keeps pointers to its nodes until then, under the
  controller's port lock, so a node is read through its device only
  while the device is there.

  A device taken away by a stop (its controller's or its hub's, every
  driver below stopped first: docs/architecture/stop-and-start.md)
  keeps its nodes, detached: no device (BusDevice nil) and held
  (DEVICE-WAITING/BUS-DEVICE), so nothing starts them. The device set
  up in its place afterwards (the same parent node, location and
  vendor and product) takes them again, its interfaces' nodes too, so
  each keeps its id and what its class holds for it (a disk's name, a
  keyboard's input device). The controller's start, and a hub's first
  look at its ports, remove the nodes below them left detached.
}
unit Drivers.UsbBus;

{$mode objfpc}

interface

uses
  Io.DeviceNodes,
  Drivers.UsbDescriptors,
  Drivers.UsbCore;

{ Registers the generic device driver ("usb"), before any node is made. }
procedure RegisterUsbDeviceDriver;
{ Nodes for Device (its interfaces parsed) and its interfaces, published
  and offered to the drivers, not started. The caller holds the device
  binding (AcquireDeviceBinding). }
procedure CreateUsbNodes(Device: PUsbDevice);
{ The device was taken away: its interfaces' nodes and its own are
  removed. }
procedure RemoveUsbNodes(Device: PUsbDevice);
{ The device was taken away by a stop: its nodes are kept, detached
  (see above). }
procedure DetachUsbNodes(Device: PUsbDevice);
{ Removes the detached nodes below Below (a controller's or a hub's
  node) that no device took again. }
procedure RemoveDetachedUsbNodes(Below: PDeviceNode);

function UsbDeviceOfNode(Node: PDeviceNode): PUsbDevice;
{ An interface's node's interface, nil for a device's node. }
function UsbInterfaceOfNode(Node: PDeviceNode): PUsbInterfaceInfo;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Io.TextBuffers,
  Io.DeviceMatching,
  Io.DeviceManager,
  Io.UsbMatching,
  Drivers.UsbTopology,
  Drivers.UsbPower,
  Io.RecoveryPolicy,
  Io.DeviceRecovery,
  Debug.Output;

const
  UsbClassPerInterface = $00;
  UsbClassMiscellaneous = $EF;

var
  GenericMatches: array[0..1] of TDeviceMatch;
  GenericDriver: TDriverDescription;

function UsbDeviceOfNode(Node: PDeviceNode): PUsbDevice;
begin
  Result := nil;
  if (Node = nil) or (Node^.Bus <> DeviceBusUsb) then
    Exit;
  Result := PUsbDevice(Node^.BusDevice);
end;

function UsbInterfaceOfNode(Node: PDeviceNode): PUsbInterfaceInfo;
begin
  Result := nil;
  if (Node = nil) or (Node^.Bus <> DeviceBusUsb) or not Node^.Usb.IsInterface or (Node^.BusDevice = nil) then
    Exit;
  Result := @PUsbDevice(Node^.BusDevice)^.Interfaces.Interfaces[Node^.BusIndex];
end;

{ --- The generic device driver ------------------------------------------------- }

function StartUsbDevice(Node: PDeviceNode): TDeviceStartStatus;
var
  Device: PUsbDevice;
begin
  Device := UsbDeviceOfNode(Node);
  if (Device = nil) or Device^.IsGone or Device^.IsTakenAway then
  begin
    SetNodeReason(Node, 'the device is gone');
    Exit(DeviceStartFailed);
  end;
  Result := DeviceStartOk;
end;

{ The generic driver holds nothing of the device (its configuration is
  the controller driver's): its interfaces' drivers, below it, stop
  first. }
function StopUsbDevice(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
begin
  Result := True;
end;

procedure RemoveUsbDevice(Node: PDeviceNode);
begin
end;

{ --- Recovery (driver-framework-recovery.md) ------------------------------------- }

{ A failure of an interface is recovered at its device: every interface
  of it stops, as Linux's usb_reset_device calls every interface
  driver's pre_reset. }
function UsbRecoveryTarget(Node: PDeviceNode): PDeviceNode;
begin
  Result := Node;
  if Node^.Usb.IsInterface and (Node^.Parent <> nil) and (Node^.Parent^.Bus = DeviceBusUsb) then
    Result := Node^.Parent;
end;

{ The device's reset on its port, set up again in place (its address,
  configuration and endpoints), as usb_reset_device. }
function ResetUsbNode(Node: PDeviceNode; Strength: TRecoveryResetKind; Text: PChar; Capacity: PtrUInt): Boolean;
var
  Device: PUsbDevice;
begin
  Result := False;
  Device := UsbDeviceOfNode(Node);
  if (Device = nil) or Node^.Usb.IsInterface then
  begin
    CopyText(Text, 'no USB device to reset', Capacity);
    Exit;
  end;
  Result := UsbResetDevice(Device);
  if Result then
    CopyText(Text, 'reset on its port and set up again', Capacity)
  else
    CopyText(Text, 'its port reset failed: the device is taken away', Capacity);
end;

procedure RegisterUsbDeviceDriver;
begin
  RegisterBusRecovery(DeviceBusUsb, @UsbRecoveryTarget, @ResetUsbNode);
  GenericMatches[0] := UsbDeviceClassMatch(MatchAny, MatchAny, MatchAny, nil);
  GenericMatches[0].Rank := DeviceRankGenericFallback;
  GenericMatches[1] := EndOfMatches;
  RegisterBusDriver(GenericDriver, DeviceBusUsb, 'usb', @GenericMatches[0], DeviceServiceIoSystem, @StartUsbDevice);
  GenericDriver.Flags := DriverFlagUsbDevice;
  GenericDriver.StopDevice := @StopUsbDevice;
  GenericDriver.RemoveDevice := @RemoveUsbDevice;
  RegisterUsbRuntimePower;
end;

{ --- Making the nodes ---------------------------------------------------------- }

function DescriptorWord(Device: PUsbDevice; Offset: Integer): Word;
begin
  Result := Device^.DeviceDescriptor[Offset] or (Word(Device^.DeviceDescriptor[Offset + 1]) shl 8);
end;

procedure FillDeviceIdentity(Device: PUsbDevice; out Identity: TUsbIdentity);
begin
  ZeroMemory(@Identity, SizeOf(Identity));
  Identity.VendorId := DescriptorWord(Device, 8);
  Identity.ProductId := DescriptorWord(Device, 10);
  Identity.BcdDevice := DescriptorWord(Device, 12);
  Identity.DeviceClass := Device^.DeviceDescriptor[4];
  Identity.DeviceSubclass := Device^.DeviceDescriptor[5];
  Identity.DeviceProtocol := Device^.DeviceDescriptor[6];
end;

procedure AppendPortPath(Device: PUsbDevice; Text: PChar; Capacity: PtrUInt);
begin
  if Device^.Parent = nil then
    AppendDecimalText(Text, Capacity, Device^.PortNumber)
  else
  begin
    AppendPortPath(Device^.Parent, Text, Capacity);
    AppendText(Text, Capacity, '.');
    AppendDecimalText(Text, Capacity, Device^.ParentPort);
  end;
end;

{ "1-3.2". }
procedure FormatDeviceLocation(Device: PUsbDevice; Text: PChar; Capacity: PtrUInt);
begin
  Text[0] := #0;
  AppendDecimalText(Text, Capacity, UsbControllerNumber(Device));
  AppendText(Text, Capacity, '-');
  AppendPortPath(Device, Text, Capacity);
end;

procedure NameDevice(Node: PDeviceNode);
var
  Text: PChar;
begin
  Text := @Node^.Name[0];
  Text[0] := #0;
  case Node^.Usb.DeviceClass of
    UsbClassPerInterface: AppendText(Text, SizeOf(Node^.Name), 'USB device');
    UsbClassHub: AppendText(Text, SizeOf(Node^.Name), 'USB hub');
    UsbClassMiscellaneous: AppendText(Text, SizeOf(Node^.Name), 'USB composite device');
  else
    AppendText(Text, SizeOf(Node^.Name), 'USB device (');
    AppendText(Text, SizeOf(Node^.Name), UsbInterfaceKindName(Node^.Usb.DeviceClass, Node^.Usb.DeviceSubclass,
      Node^.Usb.DeviceProtocol));
    AppendText(Text, SizeOf(Node^.Name), ')');
  end;
end;

procedure SetDeviceProperties(Node: PDeviceNode; Device: PUsbDevice);
var
  Path: array[0..DevicePropertyTextLength - 1] of Char;
begin
  SetNodeIntegerProperty(Node, 'usb.vendor', Node^.Usb.VendorId);
  SetNodeIntegerProperty(Node, 'usb.product', Node^.Usb.ProductId);
  SetNodeIntegerProperty(Node, 'usb.release', Node^.Usb.BcdDevice);
  SetNodeIntegerProperty(Node, 'usb.class', Node^.Usb.DeviceClass);
  SetNodeIntegerProperty(Node, 'usb.subclass', Node^.Usb.DeviceSubclass);
  SetNodeIntegerProperty(Node, 'usb.protocol', Node^.Usb.DeviceProtocol);
  SetNodeIntegerProperty(Node, 'usb.controller', UsbControllerNumber(Device));
  SetNodeIntegerProperty(Node, 'usb.root-port', Device^.PortNumber);
  Path[0] := #0;
  AppendPortPath(Device, @Path[0], SizeOf(Path));
  SetNodeTextProperty(Node, 'usb.port-path', @Path[0]);
  SetNodeIntegerProperty(Node, 'usb.depth', Device^.Depth);
  SetNodeIntegerProperty(Node, 'usb.route-string', Device^.RouteString);
  SetNodeTextProperty(Node, 'usb.speed', UsbSpeedName(Device^.Speed));
  SetNodeIntegerProperty(Node, 'usb.configuration', Device^.ConfigurationValue);
  SetNodeIntegerProperty(Node, 'usb.interface-count', Device^.Interfaces.InterfaceCount);
end;

function IsDetached(Node: PDeviceNode): Boolean;
begin
  Result := (Node <> nil) and (Node^.Bus = DeviceBusUsb) and (Node^.BusDevice = nil) and
    (Node^.HeldStatus = DeviceStatusWaitingBusDevice) and (Node^.State <> DeviceStateRemoved);
end;

{ A detached node below Parent at Location, of a device (or interface)
  with Identity's vendor and product (and interface number); nil if
  none. }
function FindDetachedNode(Parent: PDeviceNode; Location: PChar; constref Identity: TUsbIdentity): PDeviceNode;
var
  Index: LongInt;
  Node: PDeviceNode;
begin
  Result := nil;
  if Parent = nil then
    Exit;
  LockDeviceTree;
  for Index := 0 to DeviceNodeCount - 1 do
  begin
    Node := DeviceNodeAt(Index);
    if IsDetached(Node) and (Node^.Parent = Parent) and TextIsEqual(@Node^.Location[0], Location) and
       (Node^.Usb.IsInterface = Identity.IsInterface) and (Node^.Usb.VendorId = Identity.VendorId) and
       (Node^.Usb.ProductId = Identity.ProductId) and
       (not Identity.IsInterface or (Node^.Usb.InterfaceNumber = Identity.InterfaceNumber)) then
    begin
      Result := Node;
      Break;
    end;
  end;
  UnlockDeviceTree;
end;

{ Node (a detached one) is the device's again. }
procedure Reattach(Node: PDeviceNode; Device: PUsbDevice);
begin
  Node^.BusDevice := Device;
  Node^.HeldStatus := 0;
end;

{ The device's node: a detached one in its place, taken again (Reused),
  or a new one. }
{ A device behind a hub depends on the hub's interface (its driver
  drives the port): a link, so that a stop of the hub's driver stops
  the device's drivers first and keeps their nodes (Io.DeviceStopping
  plans consumers), as the tree has the device below the hub's device,
  not below its interface. }
procedure LinkToHubInterface(Node: PDeviceNode; Device: PUsbDevice);
const
  UsbClassHub = 9;
var
  Hub: PUsbDevice;
  Index: Integer;
begin
  Hub := Device^.Parent;
  if Hub = nil then
    Exit;
  for Index := 0 to Hub^.Interfaces.InterfaceCount - 1 do
    if (Hub^.Interfaces.Interfaces[Index].InterfaceClass = UsbClassHub) and (Hub^.InterfaceNodes[Index] <> nil) then
    begin
      AddDeviceLink(Node, Hub^.InterfaceNodes[Index], DeviceLinkOrdering, 0, nil);
      Exit;
    end;
end;

function MakeDeviceNode(Device: PUsbDevice; out Reused: Boolean): PDeviceNode;
var
  Parent: PDeviceNode;
  Identity: TUsbIdentity;
  Location: array[0..DeviceLocationLength - 1] of Char;
begin
  if Device^.Parent <> nil then
    Parent := Device^.Parent^.Node
  else
    Parent := UsbControllerNode(Device);
  FillDeviceIdentity(Device, Identity);
  FormatDeviceLocation(Device, @Location[0], SizeOf(Location));
  Result := FindDetachedNode(Parent, @Location[0], Identity);
  Reused := Result <> nil;
  if not Reused then
  begin
    Result := CreateDeviceNode(Parent, DeviceBusUsb);
    if Result = nil then
      Exit;
    CopyText(@Result^.Location[0], @Location[0], SizeOf(Result^.Location));
    LinkToHubInterface(Result, Device);
  end
  else
    LockDeviceTree;
  Result^.Usb := Identity;
  NameDevice(Result);
  Result^.IdentifierCount := FormatUsbIdentifiers(Result^.Usb, @Result^.Identifiers[0][0], DeviceMaximumIdentifiers);
  SetDeviceProperties(Result, Device);
  Reattach(Result, Device);
  if Reused then
    UnlockDeviceTree;
end;

procedure SetInterfaceProperties(Node: PDeviceNode; UsbInterface: PUsbInterfaceInfo);
begin
  SetNodeIntegerProperty(Node, 'usb.interface', UsbInterface^.Number);
  SetNodeIntegerProperty(Node, 'usb.interface-class', UsbInterface^.InterfaceClass);
  SetNodeIntegerProperty(Node, 'usb.interface-subclass', UsbInterface^.Subclass);
  SetNodeIntegerProperty(Node, 'usb.interface-protocol', UsbInterface^.Protocol);
  SetNodeIntegerProperty(Node, 'usb.settings', UsbInterface^.SettingCount);
  SetNodeIntegerProperty(Node, 'usb.endpoints', UsbInterface^.EndpointCount);
  if UsbInterface^.HidReportLength <> 0 then
    SetNodeIntegerProperty(Node, 'usb.hid-report-length', UsbInterface^.HidReportLength);
end;

function MakeInterfaceNode(Device: PUsbDevice; DeviceNode: PDeviceNode; Index: Integer;
  out Reused: Boolean): PDeviceNode;
var
  UsbInterface: PUsbInterfaceInfo;
  Identity: TUsbIdentity;
  Location: array[0..DeviceLocationLength - 1] of Char;
begin
  UsbInterface := @Device^.Interfaces.Interfaces[Index];
  Identity := DeviceNode^.Usb;
  Identity.IsInterface := True;
  Identity.InterfaceClass := UsbInterface^.InterfaceClass;
  Identity.InterfaceSubclass := UsbInterface^.Subclass;
  Identity.InterfaceProtocol := UsbInterface^.Protocol;
  Identity.InterfaceNumber := UsbInterface^.Number;
  CopyText(@Location[0], @DeviceNode^.Location[0], SizeOf(Location));
  AppendText(@Location[0], SizeOf(Location), ':');
  AppendDecimalText(@Location[0], SizeOf(Location), Device^.ConfigurationValue);
  AppendText(@Location[0], SizeOf(Location), '.');
  AppendDecimalText(@Location[0], SizeOf(Location), UsbInterface^.Number);
  Result := FindDetachedNode(DeviceNode, @Location[0], Identity);
  Reused := Result <> nil;
  if not Reused then
  begin
    Result := CreateDeviceNode(DeviceNode, DeviceBusUsb);
    if Result = nil then
      Exit;
    CopyText(@Result^.Location[0], @Location[0], SizeOf(Result^.Location));
  end
  else
    LockDeviceTree;
  Result^.BusIndex := Index;
  Result^.Usb := Identity;
  CopyText(@Result^.Name[0], 'USB ', SizeOf(Result^.Name));
  AppendText(@Result^.Name[0], SizeOf(Result^.Name), UsbInterfaceKindName(UsbInterface^.InterfaceClass,
    UsbInterface^.Subclass, UsbInterface^.Protocol));
  Result^.IdentifierCount := FormatUsbIdentifiers(Result^.Usb, @Result^.Identifiers[0][0], DeviceMaximumIdentifiers);
  SetInterfaceProperties(Result, UsbInterface);
  Reattach(Result, Device);
  if Reused then
    UnlockDeviceTree;
end;

procedure SayNoRoom(Device: PUsbDevice);
begin
  DebugBeginMessage;
  DebugWriteTag('usb');
  WriteUsbDeviceLocation(Device);
  DebugWriteLine(': no room for its device nodes: not driven');
  DebugEndMessage;
end;

{ A new node is published and offered; one taken again is matched again
  and found, for the start that follows (as a stopped node is). }
procedure OfferNode(Node: PDeviceNode; Reused: Boolean);
begin
  if Reused then
    PrepareNodeForBinding(Node)
  else
  begin
    PublishDeviceNode(Node);
    OfferDeviceNode(Node);
  end;
end;

procedure CreateUsbNodes(Device: PUsbDevice);
var
  Node: PDeviceNode;
  Index: Integer;
  Reused: Boolean;
  DeviceReused: Boolean;
begin
  Node := MakeDeviceNode(Device, DeviceReused);
  if Node = nil then
  begin
    SayNoRoom(Device);
    Exit;
  end;
  Device^.Node := Node;
  { Runtime power (usb_new_device), before a driver can take it. }
  PrepareUsbDeviceNodePower(Device, DeviceReused);
  OfferNode(Node, DeviceReused);
  for Index := 0 to Device^.Interfaces.InterfaceCount - 1 do
  begin
    Node := MakeInterfaceNode(Device, Device^.Node, Index, Reused);
    if Node = nil then
    begin
      SayNoRoom(Device);
      Break;
    end;
    Device^.InterfaceNodes[Index] := Node;
    PrepareUsbInterfaceNodePower(Node);
    OfferNode(Node, Reused);
  end;
  { Interfaces of the device's last configuration it no longer has. }
  if DeviceReused then
    RemoveDetachedUsbNodes(Device^.Node);
end;

procedure Detach(Node: PDeviceNode);
begin
  Node^.BusDevice := nil;
  Node^.HeldStatus := DeviceStatusWaitingBusDevice;
  SetDeviceNodeState(Node, Node^.State, DeviceStatusWaitingBusDevice, 'its device is being set up again', 0);
end;

procedure DetachUsbNodes(Device: PUsbDevice);
var
  Index: Integer;
begin
  for Index := 0 to MaximumUsbInterfaces - 1 do
    if Device^.InterfaceNodes[Index] <> nil then
    begin
      Detach(Device^.InterfaceNodes[Index]);
      Device^.InterfaceNodes[Index] := nil;
    end;
  if Device^.Node <> nil then
  begin
    Detach(Device^.Node);
    Device^.Node := nil;
  end;
end;

{ How far below the root Node is. }
function NodeDepth(Node: PDeviceNode): LongInt;
begin
  Result := 0;
  while Node^.Parent <> nil do
  begin
    Node := Node^.Parent;
    Inc(Result);
  end;
end;

procedure RemoveDetachedUsbNodes(Below: PDeviceNode);
const
  MaximumAtOnce = 64;
var
  Found: array[0..MaximumAtOnce - 1] of PDeviceNode;
  Count: LongInt;
  Index: LongInt;
  Deepest: LongInt;
  Node: PDeviceNode;
begin
  if Below = nil then
    Exit;
  repeat
    { The deepest first: an interface's node before its device's. }
    Count := 0;
    Deepest := -1;
    LockDeviceTree;
    for Index := 0 to DeviceNodeCount - 1 do
    begin
      Node := DeviceNodeAt(Index);
      if not IsDetached(Node) or not NodeIsBelow(Node, Below) then
        Continue;
      if NodeDepth(Node) > Deepest then
      begin
        Deepest := NodeDepth(Node);
        Count := 0;
      end;
      if (NodeDepth(Node) = Deepest) and (Count < MaximumAtOnce) then
      begin
        Found[Count] := Node;
        Inc(Count);
      end;
    end;
    UnlockDeviceTree;
    for Index := 0 to Count - 1 do
      RemoveDeviceNode(Found[Index]);
  until Count = 0;
end;

procedure RemoveUsbNodes(Device: PUsbDevice);
var
  Index: Integer;
begin
  for Index := 0 to MaximumUsbInterfaces - 1 do
    if Device^.InterfaceNodes[Index] <> nil then
    begin
      RemoveDeviceNode(Device^.InterfaceNodes[Index]);
      Device^.InterfaceNodes[Index] := nil;
    end;
  if Device^.Node <> nil then
  begin
    RemoveDeviceNode(Device^.Node);
    Device^.Node := nil;
  end;
end;

end.
