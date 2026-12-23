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
}
unit Drivers.UsbBus;

{$mode objfpc}

interface

uses
  Io.DeviceNodes,
  Drivers.UsbDescriptors,
  Drivers.Xhci;

{ Registers the generic device driver ("usb"), before any node is made. }
procedure RegisterUsbDeviceDriver;
{ Nodes for Device (its interfaces parsed) and its interfaces, published
  and offered to the drivers, not started. The caller holds the device
  binding (AcquireDeviceBinding). }
procedure CreateUsbNodes(Device: PUsbDevice);
{ The device was taken away: its interfaces' nodes and its own are
  removed. }
procedure RemoveUsbNodes(Device: PUsbDevice);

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
  if (Node = nil) or (Node^.Bus <> DeviceBusUsb) or not Node^.Usb.IsInterface then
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

procedure RegisterUsbDeviceDriver;
begin
  GenericMatches[0] := UsbDeviceClassMatch(MatchAny, MatchAny, MatchAny, nil);
  GenericMatches[0].Rank := DeviceRankGenericFallback;
  GenericMatches[1] := EndOfMatches;
  RegisterBusDriver(GenericDriver, DeviceBusUsb, 'usb', @GenericMatches[0], DeviceServiceIoSystem, @StartUsbDevice);
  GenericDriver.Flags := DriverFlagUsbDevice;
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

function MakeDeviceNode(Device: PUsbDevice): PDeviceNode;
var
  Parent: PDeviceNode;
begin
  if Device^.Parent <> nil then
    Parent := Device^.Parent^.Node
  else
    Parent := UsbControllerNode(Device);
  Result := CreateDeviceNode(Parent, DeviceBusUsb);
  if Result = nil then
    Exit;
  Result^.BusDevice := Device;
  FillDeviceIdentity(Device, Result^.Usb);
  FormatDeviceLocation(Device, @Result^.Location[0], SizeOf(Result^.Location));
  NameDevice(Result);
  Result^.IdentifierCount := FormatUsbIdentifiers(Result^.Usb, @Result^.Identifiers[0][0], DeviceMaximumIdentifiers);
  SetDeviceProperties(Result, Device);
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

function MakeInterfaceNode(Device: PUsbDevice; DeviceNode: PDeviceNode; Index: Integer): PDeviceNode;
var
  UsbInterface: PUsbInterfaceInfo;
begin
  UsbInterface := @Device^.Interfaces.Interfaces[Index];
  Result := CreateDeviceNode(DeviceNode, DeviceBusUsb);
  if Result = nil then
    Exit;
  Result^.BusDevice := Device;
  Result^.BusIndex := Index;
  Result^.Usb := DeviceNode^.Usb;
  Result^.Usb.IsInterface := True;
  Result^.Usb.InterfaceClass := UsbInterface^.InterfaceClass;
  Result^.Usb.InterfaceSubclass := UsbInterface^.Subclass;
  Result^.Usb.InterfaceProtocol := UsbInterface^.Protocol;
  Result^.Usb.InterfaceNumber := UsbInterface^.Number;
  CopyText(@Result^.Location[0], @DeviceNode^.Location[0], SizeOf(Result^.Location));
  AppendText(@Result^.Location[0], SizeOf(Result^.Location), ':');
  AppendDecimalText(@Result^.Location[0], SizeOf(Result^.Location), Device^.ConfigurationValue);
  AppendText(@Result^.Location[0], SizeOf(Result^.Location), '.');
  AppendDecimalText(@Result^.Location[0], SizeOf(Result^.Location), UsbInterface^.Number);
  CopyText(@Result^.Name[0], 'USB ', SizeOf(Result^.Name));
  AppendText(@Result^.Name[0], SizeOf(Result^.Name), UsbInterfaceKindName(UsbInterface^.InterfaceClass,
    UsbInterface^.Subclass, UsbInterface^.Protocol));
  Result^.IdentifierCount := FormatUsbIdentifiers(Result^.Usb, @Result^.Identifiers[0][0], DeviceMaximumIdentifiers);
  SetInterfaceProperties(Result, UsbInterface);
end;

procedure SayNoRoom(Device: PUsbDevice);
begin
  DebugBeginMessage;
  DebugWriteTag('usb');
  WriteUsbDeviceLocation(Device);
  DebugWriteLine(': no room for its device nodes: not driven');
  DebugEndMessage;
end;

procedure CreateUsbNodes(Device: PUsbDevice);
var
  Node: PDeviceNode;
  Index: Integer;
begin
  Node := MakeDeviceNode(Device);
  if Node = nil then
  begin
    SayNoRoom(Device);
    Exit;
  end;
  PublishDeviceNode(Node);
  Device^.Node := Node;
  OfferDeviceNode(Node);
  for Index := 0 to Device^.Interfaces.InterfaceCount - 1 do
  begin
    Node := MakeInterfaceNode(Device, Device^.Node, Index);
    if Node = nil then
    begin
      SayNoRoom(Device);
      Break;
    end;
    PublishDeviceNode(Node);
    Device^.InterfaceNodes[Index] := Node;
    OfferDeviceNode(Node);
  end;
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
