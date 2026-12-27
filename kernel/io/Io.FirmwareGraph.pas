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
  A device node's firmware graph (ports and endpoints, and the device at
  the other end of each), as Linux's fwnode_graph_* (drivers/base/
  property.c) gives a driver its device's links to others: a camera
  sensor and its CSI-2 receiver, a USB-C connector and its controllers,
  a display bridge and its panel, an audio codec and its interface.

  From ACPI, the _DSD data nodes and graph of Firmware.AcpiDataNodes
  (drivers/acpi/property.c); from a device tree, Firmware.
  DeviceTreeGraph's (drivers/of/property.c). The remote device is the
  node whose firmware companion (ACPI) or tree node (device tree) is
  the remote port's parent, or with a device tree the nearest node
  above it that is a device.

  Shown on the node as graph.endpointN properties ("port 0 endpoint 0:
  \_SB_.PC00.CAM0 port 0 endpoint 0"). Passive level; it takes the AML
  interpreter's lock.
}
unit Io.FirmwareGraph;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls,
  Io.DeviceNodes;

const
  MaximumShownEndpoints = 4;

type
  TFirmwareGraphEndpoint = record
    Port: LongWord;
    Id: LongWord;
    HasRemote: Boolean;
    RemotePort: LongWord;
    RemoteId: LongWord;
    { The remote port's device, nil if it has no node (yet). }
    RemoteDevice: PDeviceNode;
    { Its firmware path. }
    RemotePath: array[0..DevicePropertyTextLength - 1] of Char;
  end;

{ Endpoint Index of Node's graph, in fwnode_graph_get_next_endpoint's
  order. }
function GetFirmwareGraphEndpoint(Node: PDeviceNode; Index: LongInt; out Endpoint: TFirmwareGraphEndpoint): Boolean;
{ The device at the other end of Node's endpoint Id of port Port
  (fwnode_graph_get_remote_node), nil if none. }
function FirmwareGraphRemoteDevice(Node: PDeviceNode; Port, Id: LongWord): PDeviceNode;
{ Node's graph.endpointN properties. }
procedure DescribeFirmwareGraph(Node: PDeviceNode);

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Memory.KernelHeap,
  Io.TextBuffers,
  Io.AcpiNamespace,
  Io.PlatformDevices,
  Firmware.AmlValues,
  Firmware.AmlNamespace,
  Firmware.AmlInterpreter,
  Firmware.AcpiDataNodes,
  Firmware.DeviceTree,
  Firmware.DeviceTreeGraph,
  DeviceTree.Blob;

{ --- the namespace for Firmware.AcpiDataNodes ------------------------------------------ }

{ acpi_get_handle: from Scope, no search upwards. }
function ResolvePath(Context: Pointer; Scope: Pointer; Path: PChar): Pointer;
var
  Node: PAmlNode;
  Segment: array[0..4] of Char;
  Length: LongInt;
begin
  Node := PAmlNode(Scope);
  if Path[0] = '\' then
  begin
    Node := NamespaceRoot;
    Inc(Path);
  end;
  while (Path[0] = '^') and (Node <> nil) do
  begin
    Node := Node^.Parent;
    Inc(Path);
  end;
  while (Node <> nil) and (Path[0] <> #0) do
  begin
    Length := 0;
    while (Path[0] <> #0) and (Path[0] <> '.') do
    begin
      if Length >= 4 then
        Exit(nil);
      Segment[Length] := Path[0];
      Inc(Length);
      Inc(Path);
    end;
    Segment[Length] := #0;
    if Length = 0 then
      Exit(nil);
    Node := FindChild(Node, SegmentOf(@Segment[0]));
    if Path[0] = '.' then
      Inc(Path);
  end;
  Result := Node;
end;

function EvaluateObject(Context: Pointer; Handle: Pointer; out Value: TAmlValue): Boolean;
begin
  Result := EvaluateNode(PAmlNode(Handle), nil, 0, Value);
end;

function ObjectParent(Context: Pointer; Handle: Pointer): Pointer;
begin
  Result := PAmlNode(Handle)^.Parent;
end;

function ObjectIsDevice(Context: Pointer; Handle: Pointer): Boolean;
begin
  Result := (Handle <> nil) and (PAmlNode(Handle)^.Kind in [NodeDevice, NodeProcessor, NodeThermalZone]);
end;

procedure MakeAccess(out Access: TAcpiNamespaceAccess);
begin
  Access.Context := nil;
  Access.Resolve := @ResolvePath;
  Access.Evaluate := @EvaluateObject;
  Access.Parent := @ObjectParent;
  Access.IsDevice := @ObjectIsDevice;
end;

function AcpiEndpoint(Node: PDeviceNode; Index: LongInt; out Endpoint: TFirmwareGraphEndpoint): Boolean;
var
  Forest: ^TAcpiDataForest;
  Access: TAcpiNamespaceAccess;
  Current: LongInt;
  Remote: LongInt;
  Seen: LongInt;
begin
  Result := False;
  Forest := AllocateZeroedKernelMemory(SizeOf(TAcpiDataForest));
  if Forest = nil then
    Exit;
  MakeAccess(Access);
  LockAmlInterpreter;
  AddAcpiDeviceDataNodes(Forest^, Access, Node^.FirmwareCompanion);
  Current := NextAcpiGraphEndpoint(Forest^, Node^.FirmwareCompanion, NoAcpiDataNode);
  Seen := 0;
  while (Current <> NoAcpiDataNode) and (Seen < Index) do
  begin
    Current := NextAcpiGraphEndpoint(Forest^, Node^.FirmwareCompanion, Current);
    Inc(Seen);
  end;
  if Current <> NoAcpiDataNode then
  begin
    Result := True;
    ParseAcpiGraphEndpoint(Forest^, Current, Endpoint.Port, Endpoint.Id);
    Remote := AcpiGraphRemoteEndpoint(Forest^, Access, Current);
    if Remote <> NoAcpiDataNode then
    begin
      Endpoint.HasRemote := True;
      ParseAcpiGraphEndpoint(Forest^, Remote, Endpoint.RemotePort, Endpoint.RemoteId);
      NodePathText(PAmlNode(AcpiGraphPortParent(Forest^, Remote)), @Endpoint.RemotePath[0],
        SizeOf(Endpoint.RemotePath));
      Endpoint.RemoteDevice := FindDeviceNodeOfCompanion(AcpiGraphPortParent(Forest^, Remote));
    end;
  end;
  ReleaseAcpiDataForest(Forest^);
  UnlockAmlInterpreter;
  FreeKernelMemory(Forest);
end;

{ --- device trees --------------------------------------------------------------------- }

procedure TreePath(constref Tree: TDeviceTree; TreeNode: LongInt; Text: PChar; Capacity: PtrUInt);
var
  Chain: array[0..31] of LongInt;
  Depth: LongInt;
  Index: LongInt;
begin
  Text[0] := #0;
  Depth := 0;
  while (TreeNode <> NoNode) and (TreeNode <> RootNode(Tree)) and (Depth < Length(Chain)) do
  begin
    Chain[Depth] := TreeNode;
    Inc(Depth);
    TreeNode := ParentNode(Tree, TreeNode);
  end;
  if Depth = 0 then
    AppendText(Text, Capacity, '/');
  for Index := Depth - 1 downto 0 do
  begin
    AppendText(Text, Capacity, '/');
    AppendText(Text, Capacity, NodeName(Tree, Chain[Index]));
  end;
end;

{ The device of a tree node, or of the nearest one above it. }
function DeviceOfTreeNode(constref Tree: TDeviceTree; TreeNode: LongInt): PDeviceNode;
var
  Index: LongInt;
  Candidate: PDeviceNode;
begin
  while TreeNode <> NoNode do
  begin
    for Index := 0 to DeviceNodeCount - 1 do
    begin
      Candidate := DeviceNodeAt(Index);
      if (Candidate <> nil) and (Candidate^.Bus = DeviceBusDeviceTree) and (Candidate^.BusIndex = TreeNode) and
         (Candidate^.State <> DeviceStateRemoved) then
        Exit(Candidate);
    end;
    TreeNode := ParentNode(Tree, TreeNode);
  end;
  Result := nil;
end;

function TreeEndpoint(Node: PDeviceNode; Index: LongInt; out Endpoint: TFirmwareGraphEndpoint): Boolean;
var
  Tree: PDeviceTree;
  Current: LongInt;
  Remote: LongInt;
  Seen: LongInt;
begin
  Result := False;
  Tree := SystemDeviceTree;
  if Tree = nil then
    Exit;
  Current := NextDeviceTreeEndpoint(Tree^, Node^.BusIndex, NoNode);
  Seen := 0;
  while (Current <> NoNode) and (Seen < Index) do
  begin
    Current := NextDeviceTreeEndpoint(Tree^, Node^.BusIndex, Current);
    Inc(Seen);
  end;
  if Current = NoNode then
    Exit;
  Result := True;
  ParseDeviceTreeEndpoint(Tree^, Current, Endpoint.Port, Endpoint.Id);
  Remote := DeviceTreeRemoteEndpoint(Tree^, Current);
  if Remote = NoNode then
    Exit;
  Endpoint.HasRemote := True;
  ParseDeviceTreeEndpoint(Tree^, Remote, Endpoint.RemotePort, Endpoint.RemoteId);
  TreePath(Tree^, DeviceTreePortParent(Tree^, Remote), @Endpoint.RemotePath[0], SizeOf(Endpoint.RemotePath));
  Endpoint.RemoteDevice := DeviceOfTreeNode(Tree^, DeviceTreePortParent(Tree^, Remote));
end;

{ --- the graph ------------------------------------------------------------------------ }

function GetFirmwareGraphEndpoint(Node: PDeviceNode; Index: LongInt; out Endpoint: TFirmwareGraphEndpoint): Boolean;
begin
  ZeroMemory(@Endpoint, SizeOf(Endpoint));
  Result := False;
  if (Node = nil) or (Index < 0) then
    Exit;
  if Node^.Bus = DeviceBusDeviceTree then
    Result := TreeEndpoint(Node, Index, Endpoint)
  else if (Node^.FirmwareCompanion <> nil) and AcpiNamespaceIsLoaded then
    Result := AcpiEndpoint(Node, Index, Endpoint);
end;

function FirmwareGraphRemoteDevice(Node: PDeviceNode; Port, Id: LongWord): PDeviceNode;
var
  Index: LongInt;
  Endpoint: TFirmwareGraphEndpoint;
begin
  Index := 0;
  while GetFirmwareGraphEndpoint(Node, Index, Endpoint) do
  begin
    if (Endpoint.Port = Port) and (Endpoint.Id = Id) then
      Exit(Endpoint.RemoteDevice);
    Inc(Index);
  end;
  Result := nil;
end;

procedure DescribeFirmwareGraph(Node: PDeviceNode);
var
  Index: LongInt;
  Endpoint: TFirmwareGraphEndpoint;
  Name: array[0..31] of Char;
  Text: array[0..DevicePropertyTextLength - 1] of Char;
begin
  Index := 0;
  while (Index < MaximumShownEndpoints) and GetFirmwareGraphEndpoint(Node, Index, Endpoint) do
  begin
    Text[0] := #0;
    AppendText(@Text[0], SizeOf(Text), 'port ');
    AppendDecimalText(@Text[0], SizeOf(Text), Endpoint.Port);
    AppendText(@Text[0], SizeOf(Text), ' endpoint ');
    AppendDecimalText(@Text[0], SizeOf(Text), Endpoint.Id);
    if Endpoint.HasRemote then
    begin
      AppendText(@Text[0], SizeOf(Text), ': ');
      AppendText(@Text[0], SizeOf(Text), @Endpoint.RemotePath[0]);
      AppendText(@Text[0], SizeOf(Text), ' port ');
      AppendDecimalText(@Text[0], SizeOf(Text), Endpoint.RemotePort);
      AppendText(@Text[0], SizeOf(Text), ' endpoint ');
      AppendDecimalText(@Text[0], SizeOf(Text), Endpoint.RemoteId);
    end;
    Name[0] := #0;
    AppendText(@Name[0], SizeOf(Name), 'graph.endpoint');
    AppendDecimalText(@Name[0], SizeOf(Name), LongWord(Index));
    SetNodeTextProperty(Node, @Name[0], @Text[0]);
    Inc(Index);
  end;
end;

end.
