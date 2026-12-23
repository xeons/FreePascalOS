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
  The USB devices for the Device Manager (HardwareDataUsbDevice and
  HardwareDataUsbConfiguration): where each is (controller, root port,
  the hub and port it is on, its route string, speed), its device
  descriptor, its configuration descriptor as the device sent it, and
  which driver is bound to each of its interfaces: the driver started
  on the interface's device node (Drivers.UsbBus), as the PCI list's
  comes from the function's node.

  The devices are visited under each controller's port lock
  (VisitUsbDevices), so a device read is whole; a device plugged in or
  out between two reads moves the numbers, which Generation shows.
  Nothing is sent to a device: everything comes from what the kernel
  kept when it set the device up.
}
unit Drivers.UsbReport;

{$mode objfpc}

interface

uses
  Abi.SystemCalls;

{ Device Index (from 0, every controller's in slot order). False past
  the last. }
function DescribeUsbDevice(Index: Integer; out Item: TAbiUsbDevice): Boolean;
{ Device Index's configuration descriptor, copied into a block of
  kernel memory (FreeKernelMemory it). nil past the last device or for
  a device without one. }
function CopyUsbConfiguration(Index: Integer; out Length: LongWord): PByte;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  Io.Pci,
  Io.DeviceNodes,
  Drivers.Xhci;

type
  TSearch = record
    Wanted: Integer;
    Seen: Integer;
    Found: Boolean;
    Item: PAbiUsbDevice;
    Configuration: PByte;
    ConfigurationLength: LongWord;
    WantConfiguration: Boolean;
  end;
  PSearch = ^TSearch;

procedure CopyName(Name: PChar; var Destination: array of Char);
var
  Index: Integer;
begin
  if Name = nil then
    Exit;
  Index := 0;
  while (Name[Index] <> #0) and (Index < High(Destination)) do
  begin
    Destination[Index] := Name[Index];
    Inc(Index);
  end;
  Destination[Index] := #0;
end;

{ The driver started on Node, nil if none (no node, no driver, or not
  started). Nodes are never freed and descriptions are static; the
  device's port lock keeps its node pointers. }
function StartedDriverName(Node: PDeviceNode): PChar;
begin
  Result := nil;
  if (Node <> nil) and (Node^.State = DeviceStateStarted) and (Node^.Driver <> nil) then
    Result := Node^.Driver^.Name;
end;

procedure FillItem(Device: PUsbDevice; ControllerNumber: LongWord; ControllerPci: PPciDevice;
  var Item: TAbiUsbDevice);
var
  Index: Integer;
begin
  Item.Controller := ControllerNumber;
  Item.SlotId := Device^.SlotId;
  Item.RootPort := Device^.PortNumber;
  Item.Depth := Device^.Depth;
  Item.RouteString := Device^.RouteString;
  if Device^.Parent <> nil then
    Item.ParentSlot := Device^.Parent^.SlotId;
  Item.ParentPort := Device^.ParentPort;
  Item.Speed := Device^.Speed;
  if Device^.Hub <> nil then
    Item.HubPortCount := Device^.HubPortCount;
  Item.ConfigurationLength := Device^.ConfigurationLength;
  Item.ConfigurationValue := Device^.ConfigurationValue;
  Item.InterfaceCount := LongWord(Device^.Interfaces.InterfaceCount);
  Item.ControllerSegment := $FFFF;
  if ControllerPci <> nil then
  begin
    Item.ControllerSegment := ControllerPci^.Segment;
    Item.ControllerBus := ControllerPci^.Bus;
    Item.ControllerDevice := ControllerPci^.Device;
    Item.ControllerFunction := ControllerPci^.FunctionNumber;
  end;
  CopyMemory(@Item.DeviceDescriptor[0], @Device^.DeviceDescriptor[0], SizeOf(Item.DeviceDescriptor));
  FormatUsbDeviceLocation(Device, @Item.Location[0], UsbLocationCapacity);
  for Index := 0 to Device^.Interfaces.InterfaceCount - 1 do
    if Index < UsbReportInterfaces then
    begin
      Item.InterfaceNumbers[Index] := Device^.Interfaces.Interfaces[Index].Number;
      CopyName(StartedDriverName(Device^.InterfaceNodes[Index]), Item.InterfaceDrivers[Index]);
    end;
end;

function VisitDevice(Device: PUsbDevice; ControllerNumber: LongWord; ControllerPci: PPciDevice;
  Context: Pointer): Boolean;
var
  Search: PSearch;
begin
  Search := PSearch(Context);
  if Search^.Seen <> Search^.Wanted then
  begin
    Inc(Search^.Seen);
    Exit(True);
  end;
  Search^.Found := True;
  if Search^.WantConfiguration then
  begin
    if (Device^.Configuration <> nil) and (Device^.ConfigurationLength > 0) then
    begin
      Search^.Configuration := PByte(AllocateKernelMemory(Device^.ConfigurationLength));
      if Search^.Configuration <> nil then
      begin
        CopyMemory(Search^.Configuration, Device^.Configuration, Device^.ConfigurationLength);
        Search^.ConfigurationLength := Device^.ConfigurationLength;
      end;
    end;
  end
  else
    FillItem(Device, ControllerNumber, ControllerPci, Search^.Item^);
  Result := False;
end;

function DescribeUsbDevice(Index: Integer; out Item: TAbiUsbDevice): Boolean;
var
  Search: TSearch;
begin
  ZeroMemory(@Item, SizeOf(Item));
  if Index < 0 then
    Exit(False);
  ZeroMemory(@Search, SizeOf(Search));
  Search.Wanted := Index;
  Search.Item := @Item;
  Item.Generation := UsbDeviceGeneration;
  VisitUsbDevices(@VisitDevice, @Search);
  Result := Search.Found;
end;

function CopyUsbConfiguration(Index: Integer; out Length: LongWord): PByte;
var
  Search: TSearch;
begin
  Length := 0;
  if Index < 0 then
    Exit(nil);
  ZeroMemory(@Search, SizeOf(Search));
  Search.Wanted := Index;
  Search.WantConfiguration := True;
  VisitUsbDevices(@VisitDevice, @Search);
  Length := Search.ConfigurationLength;
  Result := Search.Configuration;
end;

end.
