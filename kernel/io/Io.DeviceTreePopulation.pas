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
  Which device tree nodes are devices, as Linux's of_platform_populate
  decides (drivers/of/platform.c, of_platform_default_populate_init and
  of_platform_bus_create):

  - The root's children with a "compatible", and /firmware's.
  - The children of such a node if it is a bus whose children are
    devices: "simple-bus", "simple-mfd", "isa", "arm,amba-bus" (not an
    AMBA device, "arm,primecell", whose children are left alone), and so
    on down.
  - Nothing else: the nodes below a device that is not such a bus (a
    UART's Bluetooth chip, an I2C controller's devices, a PCI host's
    functions, RP1's peripherals, the firmware's clocks) are the
    device's driver's to make; Linux's rp1 and raspberrypi-firmware
    drivers make their nodes' direct children devices
    (of_platform_populate with no bus table), as
    Io.DeviceTreeBus.CreateDeviceTreeChildNodes does.
  - Nodes that are not enabled, or below one that is not, are none; nor
    "operating-points-v2" tables (of_skipped_node_table).

  Plain Pascal: make device-nodes-test runs it on the build machine.
}
unit Io.DeviceTreePopulation;

{$mode objfpc}

interface

uses
  DeviceTree.Blob;

{ Node is a device below Top: Top's child with a "compatible", or below
  one through buses whose children are devices. Top RootNode: the
  devices of the tree (with /firmware's children). DirectOnly: Top's
  children only (a driver populating its node). }
function NodeIsPopulatedBelow(constref Tree: TDeviceTree; Node, Top: LongInt; DirectOnly: Boolean): Boolean;
{ Node's children are devices (a simple bus). }
function NodeIsDeviceBus(constref Tree: TDeviceTree; Node: LongInt): Boolean;

implementation

const
  DeviceBusCompatibles: array[0..3] of PChar = ('simple-bus', 'simple-mfd', 'isa', 'arm,amba-bus');

function NodeIsDeviceBus(constref Tree: TDeviceTree; Node: LongInt): Boolean;
var
  Index: Integer;
begin
  if NodeIsCompatible(Tree, Node, 'arm,primecell') then
    Exit(False);
  for Index := 0 to High(DeviceBusCompatibles) do
    if NodeIsCompatible(Tree, Node, DeviceBusCompatibles[Index]) then
      Exit(True);
  Result := False;
end;

{ A device by itself: enabled, with a compatible, not a skipped table. }
function NodeIsCandidate(constref Tree: TDeviceTree; Node: LongInt): Boolean;
begin
  Result := NodeIsEnabled(Tree, Node) and NodeHasProperty(Tree, Node, 'compatible') and
    not NodeIsCompatible(Tree, Node, 'operating-points-v2');
end;

{ /firmware: populated though it has no compatible. }
function IsFirmwareNode(constref Tree: TDeviceTree; Node: LongInt): Boolean;
begin
  Result := (ParentNode(Tree, Node) = RootNode(Tree)) and DeviceTreeTextIsEqual(NodeName(Tree, Node), 'firmware');
end;

function NodeIsPopulatedBelow(constref Tree: TDeviceTree; Node, Top: LongInt; DirectOnly: Boolean): Boolean;
var
  Parent: LongInt;
  Step: Integer;
begin
  Result := False;
  if (Node = NoNode) or (Node = Top) or not NodeIsCandidate(Tree, Node) then
    Exit;
  Step := 0;
  repeat
    Parent := ParentNode(Tree, Node);
    if Parent = NoNode then
      Exit(False);
    if Parent = Top then
      Exit(True);
    if (Top = RootNode(Tree)) and IsFirmwareNode(Tree, Parent) and NodeIsEnabled(Tree, Parent) then
      Exit(True);
    if DirectOnly or not NodeIsCandidate(Tree, Parent) or not NodeIsDeviceBus(Tree, Parent) then
      Exit(False);
    Node := Parent;
    Inc(Step);
  until Step >= MaximumDeviceTreeDepth;
end;

end.
