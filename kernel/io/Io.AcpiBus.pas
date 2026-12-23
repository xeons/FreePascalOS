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
  The ACPI bus's device nodes (migration phase 1, the ACPI step:
  docs/architecture/device-nodes.md, "ACPI").

  Once the namespace is loaded (Kernel.Startup, before the threads that
  read batteries and thermal zones start), CreateAcpiDeviceNodes:

  1. gives the PCI functions their companions (Io.PciBus), and each PCI
     root bus its root bridge (PNP0A08, PNP0A03: _SEG and _BBN): Linux's
     PCI root scan handler, so a root bridge is no node of its own;
  2. makes a node for every device the namespace walk described (each
     present device with a _HID, thermal zones as LNXTHERM, processor
     objects as LNXCPU: Io.PlatformDevices), except the root bridges,
     PCI functions' companions, and devices on a serial bus (an
     I2cSerialBusV2, SPI or UART resource): Linux's
     acpi_device_enumeration_by_parent leaves those to their bus's
     controller (Io.I2cBusNodes makes the I2C ones), but for the ids
     Linux lists in ignore_serial_bus_ids;
  3. the fixed power and sleep buttons of the FADT as LNXPWRBN and
     LNXSLPBN;
  4. their links (Io.AcpiLinks: _DEP by Linux's rules, GPIO lines), and
     the PCI companions' _DEP as weak links;
  5. offers them and binds what may start.

  A node's parent is the node of its nearest ancestor in the namespace
  that has one (an ACPI node, a PCI function whose companion the
  ancestor is, a root bus), else "LNXSYSTM:00", the namespace's own
  node. Its location is Linux's device name: the _HID and the instance
  ("PNP0C0A:00"); its name says what the ids are (Io.AcpiDeviceNames);
  the rest is Io.AcpiNodeDescription's.
}
unit Io.AcpiBus;

{$mode objfpc}

interface

uses
  Io.DeviceNodes;

procedure CreateAcpiDeviceNodes;
{ The namespace's own node (LNXSYSTM:00), nil before. }
function AcpiRootNode: PDeviceNode;
{ The ACPI or I2C node's platform device (nil for the root and the fixed
  buttons). }
function AcpiDeviceOfNode(Node: PDeviceNode): Pointer;
{ Linux's name of the next ACPI device of Id: "PNP0C0A:00", then
  "PNP0C0A:01" (the I2C devices' too). }
procedure NameAcpiInstance(Id: PChar; Text: PChar; Capacity: PtrUInt);

implementation

uses
  Abi.SystemCalls,
  Runtime.Text,
  Firmware.AmlNamespace,
  Firmware.AcpiDeviceWalk,
  Io.AcpiNamespace,
  Io.AcpiHardware,
  Io.AcpiMatching,
  Io.AcpiDeviceNames,
  Io.AcpiNodeDescription,
  Io.AcpiLinks,
  Io.DeviceManager,
  Io.PlatformDevices,
  Io.PciBus,
  Io.TextBuffers,
  Debug.Output;

const
  MaximumInstanceIds = 64;

  { drivers/acpi/scan.c, acpi_device_enumeration_by_parent's
    ignore_serial_bus_ids: platform devices with serial bus resources. }
  PlatformSerialBusIds: array[0..13] of PChar = (
    'AWDZ8399', 'BSG1160', 'BSG2150', 'CSC3551', 'CSC3554', 'CSC3556', 'CSC3557', 'INT33FE', 'INT3515',
    'TXNW2781', 'CLSA0100', 'CLSA0101', 'MSHW0028', 'BCM4752');

type
  TInstanceCount = record
    Id: TAcpiIdentityId;
    Count: LongInt;
  end;

var
  Root: PDeviceNode;
  Created: Boolean;
  Instances: array[0..MaximumInstanceIds - 1] of TInstanceCount;
  InstanceIdCount: LongInt;
  Made: array[0..MaximumPlatformDevices + 1] of PDeviceNode;
  MadeCount: LongInt;

function AcpiRootNode: PDeviceNode;
begin
  Result := Root;
end;

function AcpiDeviceOfNode(Node: PDeviceNode): Pointer;
begin
  Result := nil;
  if (Node <> nil) and ((Node^.Bus = DeviceBusAcpi) or (Node^.Bus = DeviceBusI2c)) then
    Result := Node^.BusDevice;
end;

{ Linux's "PNP0C0A:00": the id, then the how-manieth device of that id. }
procedure NameAcpiInstance(Id: PChar; Text: PChar; Capacity: PtrUInt);
var
  Index: LongInt;
  Number: LongInt;
begin
  Number := 0;
  Index := 0;
  while (Index < InstanceIdCount) and not TextIsEqual(@Instances[Index].Id[0], Id) do
    Inc(Index);
  if Index < InstanceIdCount then
  begin
    Number := Instances[Index].Count;
    Inc(Instances[Index].Count);
  end
  else if InstanceIdCount < MaximumInstanceIds then
  begin
    CopyText(@Instances[InstanceIdCount].Id[0], Id, AcpiIdentityIdLength);
    Instances[InstanceIdCount].Count := 1;
    Inc(InstanceIdCount);
  end;
  Text[0] := #0;
  AppendText(Text, Capacity, Id);
  AppendText(Text, Capacity, ':');
  AppendHexText(Text, Capacity, LongWord(Number), 2);
end;

procedure NoteMade(Node: PDeviceNode);
begin
  if MadeCount < Length(Made) then
  begin
    Made[MadeCount] := Node;
    Inc(MadeCount);
  end;
end;

{ A node the ACPI code drives itself (the namespace's root): started as
  it is made. }
procedure MakeRootNode;
var
  Node: PDeviceNode;
begin
  Node := CreateDeviceNode(nil, DeviceBusAcpi);
  if Node = nil then
    Exit;
  CopyText(@Node^.Location[0], 'LNXSYSTM:00', SizeOf(Node^.Location));
  CopyText(@Node^.Name[0], 'ACPI namespace', SizeOf(Node^.Name));
  ClearAcpiIdentity(Node^.Acpi);
  AddAcpiIdentityId(Node^.Acpi, 'LNXSYSTM');
  Node^.IdentifierCount := FormatAcpiIdentifiers(Node^.Acpi, @Node^.Identifiers[0][0], DeviceMaximumIdentifiers);
  SetNodeTextProperty(Node, 'acpi.path', '\');
  Node^.State := DeviceStateStarted;
  Node^.Flags := DeviceNodeFlagBus;
  PublishDeviceNode(Node);
  Root := Node;
end;

function IsRootBridge(Device: PPlatformDevice): Boolean;
begin
  Result := PlatformDeviceHasId(Device, 'PNP0A08') or PlatformDeviceHasId(Device, 'PNP0A03');
end;

{ A root bridge is its root bus's companion. }
procedure AttachRootBridge(Device: PPlatformDevice);
var
  Bus: QWord;
begin
  LockAmlInterpreter;
  Bus := ChildInteger(PAmlNode(Device^.Node), '_BBN', 0);
  UnlockAmlInterpreter;
  AttachPciRootBusCompanion(Device^.Segment, Byte(Bus), Device^.Node, @Device^.Path[0]);
end;

function IsSerialBusDevice(Device: PPlatformDevice): Boolean;
var
  Index: Integer;
begin
  Result := False;
  if Device^.Resources.SerialBusCount = 0 then
    Exit;
  for Index := 0 to High(PlatformSerialBusIds) do
    if PlatformDeviceHasId(Device, PlatformSerialBusIds[Index]) then
      Exit;
  Result := True;
end;

{ The node of the nearest ancestor that has one, else the root. }
function ParentNodeOf(Device: PPlatformDevice): PDeviceNode;
var
  Ancestor: PAmlNode;
begin
  Ancestor := PAmlNode(Device^.Node)^.Parent;
  while Ancestor <> nil do
  begin
    LockDeviceTree;
    Result := FindDeviceNodeOfCompanion(Ancestor);
    UnlockDeviceTree;
    if Result <> nil then
      Exit;
    Ancestor := Ancestor^.Parent;
  end;
  Result := Root;
end;

procedure MakeDeviceNode(Device: PPlatformDevice);
var
  Node: PDeviceNode;
begin
  Node := CreateDeviceNode(ParentNodeOf(Device), DeviceBusAcpi);
  if Node = nil then
    Exit;
  NameAcpiInstance(@Device^.HardwareId[0], @Node^.Location[0], SizeOf(Node^.Location));
  DescribeAcpiNode(Node, Device);
  CopyText(@Node^.Name[0], AcpiDeviceName(Node^.Acpi), SizeOf(Node^.Name));
  Device^.DeviceNode := Node;
  PublishDeviceNode(Node);
  NoteMade(Node);
end;

procedure MakeFixedButton(Id, Name: PChar);
var
  Node: PDeviceNode;
begin
  Node := CreateDeviceNode(Root, DeviceBusAcpi);
  if Node = nil then
    Exit;
  NameAcpiInstance(Id, @Node^.Location[0], SizeOf(Node^.Location));
  CopyText(@Node^.Name[0], Name, SizeOf(Node^.Name));
  ClearAcpiIdentity(Node^.Acpi);
  AddAcpiIdentityId(Node^.Acpi, Id);
  Node^.IdentifierCount := FormatAcpiIdentifiers(Node^.Acpi, @Node^.Identifiers[0][0], DeviceMaximumIdentifiers);
  SetNodeTextProperty(Node, 'acpi.fixed', 'the FADT''s fixed hardware event');
  PublishDeviceNode(Node);
  NoteMade(Node);
end;

procedure MakeFixedButtons;
var
  PowerButton: Boolean;
  SleepButton: Boolean;
begin
  if not ReadFixedButtons(PowerButton, SleepButton) then
    Exit;
  if PowerButton then
    MakeFixedButton('LNXPWRBN', 'Power button (fixed)');
  if SleepButton then
    MakeFixedButton('LNXSLPBN', 'Sleep button (fixed)');
end;

procedure ConsiderDevice(Device: PPlatformDevice);
begin
  if (Device^.Node = nil) or (Device^.DeviceNode <> nil) then
    Exit;
  if IsRootBridge(Device) then
  begin
    AttachRootBridge(Device);
    Exit;
  end;
  { A PCI function's companion with a _HID of its own. }
  LockDeviceTree;
  if FindDeviceNodeOfCompanion(Device^.Node) <> nil then
  begin
    UnlockDeviceTree;
    Exit;
  end;
  UnlockDeviceTree;
  if IsSerialBusDevice(Device) then
    Exit;
  MakeDeviceNode(Device);
end;

procedure AddPciCompanionLinks;
var
  Index: LongInt;
  Node: PDeviceNode;
begin
  for Index := 0 to DeviceNodeCount - 1 do
  begin
    Node := DeviceNodeAt(Index);
    if (Node^.Bus = DeviceBusPci) and (Node^.FirmwareCompanion <> nil) and (Node^.State <> DeviceStateRemoved) and
       (PciOfNode(Node) <> nil) then
      AddCompanionDependencyLinks(Node);
  end;
end;

procedure WriteSummary(Count: LongInt);
begin
  DebugBeginMessage;
  DebugWriteTag('devices');
  DebugWrite('ACPI: ');
  DebugWriteDecimal(Count);
  DebugWriteLine(' device nodes from the namespace');
  DebugEndMessage;
end;

procedure CreateAcpiDeviceNodes;
var
  Index: LongInt;
begin
  if Created or not AcpiNamespaceIsLoaded then
    Exit;
  Created := True;
  AttachPciFirmwareCompanions;
  MakeRootNode;
  if Root = nil then
    Exit;
  { Parents come before their children in the walk's list. }
  for Index := 0 to PlatformDeviceCount - 1 do
    ConsiderDevice(PlatformDeviceAt(Index));
  MakeFixedButtons;
  for Index := 0 to MadeCount - 1 do
    AddAcpiFirmwareLinks(Made[Index], PPlatformDevice(Made[Index]^.BusDevice));
  AddPciCompanionLinks;
  WriteSummary(MadeCount);
  for Index := 0 to MadeCount - 1 do
    OfferDeviceNode(Made[Index]);
  BindDevices;
end;

end.
