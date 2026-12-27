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
  The I2C devices the ACPI namespace places on a controller, as device
  nodes below the controller's (migration phase 1, the I2C step:
  docs/architecture/device-nodes.md, "I2C").

  When a controller's driver registers its bus (Io.I2cBuses, from the
  driver's start: Drivers.DesignWareI2c for an ACPI controller,
  Drivers.IntelLpssI2c for a PCI function), every ACPI device whose
  first I2cSerialBusV2 resource names that controller gets a node of
  bus I2C, as Linux's i2c_acpi_register_devices makes an i2c_client for
  each (one per device: further connections are
  serial-multi-instantiate's, which we do not have). Its location is
  Linux's client name ("i2c-PNP0C50:00"); its identity is the ACPI
  device's (Io.AcpiNodeDescription) with the client's name: a PRP0001
  device's first compatible string after the vendor's comma, any other
  the ACPI device's name (so i2c_device_id tables match PRP0001 devices
  only, as in Linux). Properties i2c.address, i2c.speed, i2c.ten-bit,
  i2c.controller; resources and links (its GPIO interrupt line) as for
  an ACPI node.

  The nodes are offered from inside the controller's start, so they
  start after it (their parent) has started, in the same round of the
  device manager.

  When the controller's driver stops (docs/architecture/stop-and-start.md),
  its bus is unregistered and the nodes are removed after their drivers
  stopped (the stop plan stops what is below a node first), as Linux's
  i2c_del_adapter unregisters its clients; the controller's next start
  makes them again, new nodes for the same devices.
}
unit Io.I2cBusNodes;

{$mode objfpc}

interface

uses
  Io.DeviceNodes,
  Io.PlatformDevices;

{ The nodes of the devices on the controller whose ACPI device is
  Controller (its platform device: Bus.Device), below ControllerNode;
  returns how many it made. }
function CreateI2cDeviceNodes(Controller: PPlatformDevice; ControllerNode: PDeviceNode): Integer;
{ Removes the nodes of the devices below ControllerNode; False, and
  none removed, while a driver has one of them. }
function RemoveI2cDeviceNodes(ControllerNode: PDeviceNode): Boolean;

implementation

uses
  Abi.SystemCalls,
  Runtime.Text,
  Io.TextBuffers,
  Firmware.AmlNamespace,
  Firmware.AcpiConnections,
  Io.AcpiNamespace,
  Io.AcpiMatching,
  Io.AcpiBus,
  Io.AcpiDeviceNames,
  Io.AcpiNodeDescription,
  Io.AcpiLinks,
  Io.DeviceManager;

{ The device's first I2C connection, -1 if none. }
function FirstI2cConnection(Device: PPlatformDevice): Integer;
var
  Index: Integer;
begin
  for Index := 0 to Device^.Resources.SerialBusCount - 1 do
    if Device^.Resources.SerialBuses[Index].BusType = SerialBusI2c then
      Exit(Index);
  Result := -1;
end;

function ConnectionNames(Device: PPlatformDevice; Connection: Integer; Controller: PAmlNode): Boolean;
var
  Target: PAmlNode;
begin
  LockAmlInterpreter;
  Target := LookupText(PAmlNode(Device^.Node), @Device^.Resources.SerialBuses[Connection].Source[0]);
  UnlockAmlInterpreter;
  Result := (Target <> nil) and (Target = Controller);
end;

function MakeI2cNode(Device: PPlatformDevice; Connection: Integer; Controller: PPlatformDevice;
  ControllerNode: PDeviceNode): PDeviceNode;
var
  Node: PDeviceNode;
  Instance: array[0..DeviceLocationLength - 1] of Char;
  Link: ^TAcpiSerialBusConnection;
begin
  Result := nil;
  Node := CreateDeviceNode(ControllerNode, DeviceBusI2c);
  if Node = nil then
    Exit;
  NameAcpiInstance(@Device^.HardwareId[0], @Instance[0], SizeOf(Instance));
  CopyText(@Node^.Location[0], 'i2c-', SizeOf(Node^.Location));
  AppendText(@Node^.Location[0], SizeOf(Node^.Location), @Instance[0]);
  DescribeAcpiNode(Node, Device);
  if AcpiIdentityHasDeviceTreeId(Node^.Acpi) and (Node^.Acpi.CompatibleCount > 0) then
    I2cNameOfCompatible(@Node^.Acpi.Compatibles[0][0], Node^.Acpi.I2cName)
  else
    CopyText(@Node^.Acpi.I2cName[0], @Instance[0], SizeOf(Node^.Acpi.I2cName));
  Node^.IdentifierCount := FormatAcpiIdentifiers(Node^.Acpi, @Node^.Identifiers[0][0], DeviceMaximumIdentifiers);
  CopyText(@Node^.Name[0], AcpiDeviceName(Node^.Acpi), SizeOf(Node^.Name));
  Node^.BusIndex := Connection;
  Link := @Device^.Resources.SerialBuses[Connection];
  SetNodeIntegerProperty(Node, 'i2c.address', Link^.Address);
  SetNodeIntegerProperty(Node, 'i2c.speed', Link^.Speed);
  if Link^.TenBitAddressing then
    SetNodeIntegerProperty(Node, 'i2c.ten-bit', 1);
  SetNodeTextProperty(Node, 'i2c.controller', @Controller^.Path[0]);
  Device^.DeviceNode := Node;
  PublishDeviceNode(Node);
  AddAcpiFirmwareLinks(Node, Device);
  Result := Node;
end;

function CreateI2cDeviceNodes(Controller: PPlatformDevice; ControllerNode: PDeviceNode): Integer;
var
  Index: Integer;
  Device: PPlatformDevice;
  Connection: Integer;
  Node: PDeviceNode;
begin
  Result := 0;
  if (Controller = nil) or (Controller^.Node = nil) or (ControllerNode = nil) or not AcpiNamespaceIsLoaded then
    Exit;
  for Index := 0 to PlatformDeviceCount - 1 do
  begin
    Device := PlatformDeviceAt(Index);
    if (Device^.Node = nil) or (Device^.DeviceNode <> nil) or (Device = Controller) then
      Continue;
    Connection := FirstI2cConnection(Device);
    if (Connection < 0) or not ConnectionNames(Device, Connection, PAmlNode(Controller^.Node)) then
      Continue;
    Node := MakeI2cNode(Device, Connection, Controller, ControllerNode);
    if Node = nil then
      Continue;
    OfferDeviceNode(Node);
    Inc(Result);
  end;
end;

function IsDeviceOnBus(Node, ControllerNode: PDeviceNode): Boolean;
begin
  Result := (Node <> nil) and (Node^.Parent = ControllerNode) and (Node^.Bus = DeviceBusI2c) and
    (Node^.State <> DeviceStateRemoved);
end;

function RemoveI2cDeviceNodes(ControllerNode: PDeviceNode): Boolean;
var
  Index: LongInt;
  Node: PDeviceNode;
  Device: PPlatformDevice;
begin
  Result := True;
  if ControllerNode = nil then
    Exit;
  for Index := 0 to DeviceNodeCount - 1 do
  begin
    Node := DeviceNodeAt(Index);
    if IsDeviceOnBus(Node, ControllerNode) and ((Node^.State = DeviceStateStarted) or
       (Node^.State = DeviceStateStarting) or (Node^.State = DeviceStateStopping)) then
      Exit(False);
  end;
  for Index := 0 to DeviceNodeCount - 1 do
  begin
    Node := DeviceNodeAt(Index);
    if not IsDeviceOnBus(Node, ControllerNode) then
      Continue;
    Device := PPlatformDevice(Node^.BusDevice);
    if Device <> nil then
    begin
      Device^.DeviceNode := nil;
      Device^.DriverName := nil;
    end;
    RemoveDeviceNode(Node);
  end;
end;

end.
