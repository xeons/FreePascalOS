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
  ACPI's data nodes and graphs, as Linux's drivers/acpi/property.c reads
  them:

  - A _DSD (or a data node's package) whose UUID dbb8e3e6-5886-4ba6-
    8795-1319f52a966b list holds links: a name and its target, a path
    (relative to the scope) to a named object that returns the node's
    own _DSD-like package, or that package itself where AML evaluated a
    reference in place (acpi_add_nondev_subnodes). A node is kept when
    it has device properties or kept children (acpi_nondev_subnode_extract);
    its scope for relative paths is the device holding its object.
  - A graph (acpi_graph_get_next_endpoint): ports are a device's data
    nodes named "port@N" with a "reg" property, or with a "port"
    property; endpoints a port's data nodes named "endpoint@N" with
    "reg", or with "endpoint". An endpoint's port and number are "reg"
    or else "port" and "endpoint" (acpi_fwnode_graph_parse_endpoint).
  - remote-endpoint (acpi_graph_get_remote_endpoint over
    acpi_fwnode_get_reference_args): a path string to the remote
    endpoint's object, or a package whose first entry is a device (a
    reference or a path) followed by two integers, the port's "port"
    and the endpoint's "endpoint" values below it; anything else is no
    remote.

  Plain Pascal over the interpreter's values and namespace routines the
  caller gives, so the host test builds it.
}
unit Firmware.AcpiDataNodes;

{$mode objfpc}
{$pointermath on}

interface

uses
  Firmware.AmlValues;

const
  MaximumAcpiDataNodes = 256;
  MaximumAcpiGraphDevices = 32;
  AcpiDataNodeNameLength = 32;
  NoAcpiDataNode = -1;

type
  { A named object for Path from Scope (nil if none). }
  TAcpiResolvePath = function(Context: Pointer; Scope: Pointer; Path: PChar): Pointer;
  { Evaluates a named object. The caller releases Value. }
  TAcpiEvaluateObject = function(Context: Pointer; Handle: Pointer; out Value: TAmlValue): Boolean;
  TAcpiObjectParent = function(Context: Pointer; Handle: Pointer): Pointer;
  { A device the namespace has (acpi_fetch_acpi_dev). }
  TAcpiObjectIsDevice = function(Context: Pointer; Handle: Pointer): Boolean;

  TAcpiNamespaceAccess = record
    Context: Pointer;
    Resolve: TAcpiResolvePath;
    Evaluate: TAcpiEvaluateObject;
    Parent: TAcpiObjectParent;
    IsDevice: TAcpiObjectIsDevice;
  end;

  TAcpiDataNode = record
    Name: array[0..AcpiDataNodeNameLength - 1] of Char;
    { The device whose _DSD it hangs from. }
    Device: Pointer;
    { Its named object (nil when the package was embedded). }
    Handle: Pointer;
    { Below another data node, or NoAcpiDataNode: below Device. }
    Parent: LongInt;
    { Its _DSD-like package (held). }
    Package: TAmlValue;
    { Neither properties nor kept children: not a node. }
    Dropped: Boolean;
  end;

  TAcpiDataForest = record
    Count: LongInt;
    Nodes: array[0..MaximumAcpiDataNodes - 1] of TAcpiDataNode;
    { Nodes past MaximumAcpiDataNodes were left out. }
    Full: Boolean;
    { The devices whose _DSD was read. }
    DeviceCount: LongInt;
    Devices: array[0..MaximumAcpiGraphDevices - 1] of Pointer;
  end;

{ The data nodes below Device from its _DSD. }
procedure AddAcpiDataNodes(var Forest: TAcpiDataForest; constref Access: TAcpiNamespaceAccess; Device: Pointer;
  constref Dsd: TAmlValue);
{ Device's data nodes, its _DSD evaluated, unless they are there. }
procedure AddAcpiDeviceDataNodes(var Forest: TAcpiDataForest; constref Access: TAcpiNamespaceAccess; Device: Pointer);
procedure ReleaseAcpiDataForest(var Forest: TAcpiDataForest);
{ The data node whose object is Handle. }
function FindAcpiDataNode(constref Forest: TAcpiDataForest; Handle: Pointer): LongInt;
{ The data node after Previous (NoAcpiDataNode: the first) below Device
  (Parent NoAcpiDataNode) or below data node Parent. }
function NextAcpiDataSubnode(constref Forest: TAcpiDataForest; Device: Pointer; Parent, Previous: LongInt): LongInt;
function AcpiDataNodeInteger(constref Forest: TAcpiDataForest; Node: LongInt; Name: PChar; out Number: QWord): Boolean;

{ The endpoint after Previous (NoAcpiDataNode: the first) of Device's
  graph. }
function NextAcpiGraphEndpoint(constref Forest: TAcpiDataForest; Device: Pointer; Previous: LongInt): LongInt;
procedure ParseAcpiGraphEndpoint(constref Forest: TAcpiDataForest; Endpoint: LongInt; out Port, Id: LongWord);
{ The endpoint Endpoint's remote-endpoint names, NoAcpiDataNode if none;
  the remote device's data nodes are added to Forest. }
function AcpiGraphRemoteEndpoint(var Forest: TAcpiDataForest; constref Access: TAcpiNamespaceAccess;
  Endpoint: LongInt): LongInt;
{ The device an endpoint's port belongs to. }
function AcpiGraphPortParent(constref Forest: TAcpiDataForest; Endpoint: LongInt): Pointer;

implementation

uses
  Runtime.Memory,
  Firmware.AcpiProperties;

const
  DataNodesUuid: array[0..15] of Byte = (
    $E6, $E3, $B8, $DB, $86, $58, $A6, $4B, $87, $95, $13, $19, $F5, $2A, $96, $6B);
  DevicePropertiesUuid: array[0..15] of Byte = (
    $14, $D8, $FF, $DA, $BA, $6E, $8C, $4D, $8A, $91, $BC, $9B, $BF, $4A, $A3, $01);
  MaximumDepth = 8;
  PathLength = 256;

function IsUuid(constref Value: TAmlValue; constref Uuid: array of Byte): Boolean;
var
  Index: LongInt;
begin
  Result := False;
  if (Value.Kind <> AmlBuffer) or (ValueLength(Value) <> 16) then
    Exit;
  for Index := 0 to 15 do
    if ValueData(Value)[Index] <> Uuid[Index] then
      Exit;
  Result := True;
end;

procedure TextOf(constref Value: TAmlValue; Text: PChar; Capacity: LongWord);
var
  Length: LongWord;
  Index: LongWord;
begin
  Length := ValueLength(Value);
  if Length > Capacity - 1 then
    Length := Capacity - 1;
  Index := 0;
  while (Index < Length) and (ValueData(Value)[Index] <> 0) do
  begin
    Text[Index] := Char(ValueData(Value)[Index]);
    Inc(Index);
  end;
  Text[Index] := #0;
end;

{ acpi_extract_properties found a property list (the device properties
  UUID with a package). }
function HasProperties(constref Package: TAmlValue): Boolean;
var
  Index: LongWord;
begin
  Result := False;
  if Package.Kind <> AmlPackage then
    Exit;
  Index := 0;
  while Index + 1 < Package.Package^.Count do
  begin
    if IsUuid(Package.Package^.Elements[Index], DevicePropertiesUuid) and
       (Package.Package^.Elements[Index + 1].Kind = AmlPackage) then
      Exit(True);
    Inc(Index, 2);
  end;
end;

procedure AddSubnodes(var Forest: TAcpiDataForest; constref Access: TAcpiNamespaceAccess; Device: Pointer;
  Scope: Pointer; constref Package: TAmlValue; Parent: LongInt; Depth: LongInt; out Kept: Boolean); forward;

{ acpi_nondev_subnode_extract. }
function Extract(var Forest: TAcpiDataForest; constref Access: TAcpiNamespaceAccess; Device: Pointer;
  constref Name: TAmlValue; Handle: Pointer; constref Package: TAmlValue; Parent: LongInt; Depth: LongInt): Boolean;
var
  Index: LongInt;
  Node: ^TAcpiDataNode;
  Scope: Pointer;
  Kept: Boolean;
begin
  Result := False;
  if Forest.Count >= MaximumAcpiDataNodes then
  begin
    Forest.Full := True;
    Exit;
  end;
  Index := Forest.Count;
  Inc(Forest.Count);
  Node := @Forest.Nodes[Index];
  ZeroMemory(Node, SizeOf(Node^));
  TextOf(Name, @Node^.Name[0], AcpiDataNodeNameLength);
  Node^.Device := Device;
  Node^.Handle := Handle;
  Node^.Parent := Parent;
  Node^.Package := ShareValue(Package);
  Scope := nil;
  if Handle <> nil then
    Scope := Access.Parent(Access.Context, Handle);
  AddSubnodes(Forest, Access, Device, Scope, Package, Index, Depth + 1, Kept);
  Result := HasProperties(Package) or Kept;
  Forest.Nodes[Index].Dropped := not Result;
end;

{ acpi_enumerate_nondev_subnodes with acpi_add_nondev_subnodes. }
procedure AddSubnodes(var Forest: TAcpiDataForest; constref Access: TAcpiNamespaceAccess; Device: Pointer;
  Scope: Pointer; constref Package: TAmlValue; Parent: LongInt; Depth: LongInt; out Kept: Boolean);
var
  Index: LongWord;
  Link: LongWord;
  Links: TAmlValue;
  Entry: TAmlValue;
  Target: TAmlValue;
  Path: array[0..PathLength - 1] of Char;
  Handle: Pointer;
  Value: TAmlValue;
begin
  Kept := False;
  if (Package.Kind <> AmlPackage) or (Depth > MaximumDepth) then
    Exit;
  Index := 0;
  while Index + 1 < Package.Package^.Count do
  begin
    Links := Package.Package^.Elements[Index + 1];
    if (Package.Package^.Elements[Index].Kind <> AmlBuffer) or (ValueLength(Package.Package^.Elements[Index]) <> 16) or
       (Links.Kind <> AmlPackage) then
      Exit;
    if IsUuid(Package.Package^.Elements[Index], DataNodesUuid) then
    begin
      for Link := 1 to Links.Package^.Count do
      begin
        Entry := Links.Package^.Elements[Link - 1];
        if (Entry.Kind <> AmlPackage) or (Entry.Package^.Count <> 2) or
           (Entry.Package^.Elements[0].Kind <> AmlString) then
          Continue;
        Target := Entry.Package^.Elements[1];
        case Target.Kind of
          AmlString:
            if Scope <> nil then
            begin
              TextOf(Target, @Path[0], PathLength);
              Handle := Access.Resolve(Access.Context, Scope, @Path[0]);
              if (Handle <> nil) and Access.Evaluate(Access.Context, Handle, Value) then
              begin
                if (Value.Kind = AmlPackage) and
                   Extract(Forest, Access, Device, Entry.Package^.Elements[0], Handle, Value, Parent, Depth) then
                  Kept := True;
                ReleaseValue(Value);
              end;
            end;
          AmlPackage:
            if Extract(Forest, Access, Device, Entry.Package^.Elements[0], nil, Target, Parent, Depth) then
              Kept := True;
        end;
      end;
      Exit;
    end;
    Inc(Index, 2);
  end;
end;

procedure AddAcpiDataNodes(var Forest: TAcpiDataForest; constref Access: TAcpiNamespaceAccess; Device: Pointer;
  constref Dsd: TAmlValue);
var
  Kept: Boolean;
  Index: LongInt;
begin
  for Index := 0 to Forest.DeviceCount - 1 do
    if Forest.Devices[Index] = Device then
      Exit;
  if Forest.DeviceCount >= MaximumAcpiGraphDevices then
  begin
    Forest.Full := True;
    Exit;
  end;
  Forest.Devices[Forest.DeviceCount] := Device;
  Inc(Forest.DeviceCount);
  AddSubnodes(Forest, Access, Device, Device, Dsd, NoAcpiDataNode, 0, Kept);
end;

procedure AddAcpiDeviceDataNodes(var Forest: TAcpiDataForest; constref Access: TAcpiNamespaceAccess; Device: Pointer);
var
  Index: LongInt;
  Handle: Pointer;
  Dsd: TAmlValue;
begin
  for Index := 0 to Forest.DeviceCount - 1 do
    if Forest.Devices[Index] = Device then
      Exit;
  Handle := Access.Resolve(Access.Context, Device, '_DSD');
  if (Handle <> nil) and Access.Evaluate(Access.Context, Handle, Dsd) then
  begin
    AddAcpiDataNodes(Forest, Access, Device, Dsd);
    ReleaseValue(Dsd);
  end
  else
  begin
    ZeroMemory(@Dsd, SizeOf(Dsd));
    AddAcpiDataNodes(Forest, Access, Device, Dsd);
  end;
end;

procedure ReleaseAcpiDataForest(var Forest: TAcpiDataForest);
var
  Index: LongInt;
begin
  for Index := 0 to Forest.Count - 1 do
    ReleaseValue(Forest.Nodes[Index].Package);
  Forest.Count := 0;
  Forest.Full := False;
  Forest.DeviceCount := 0;
end;

function FindAcpiDataNode(constref Forest: TAcpiDataForest; Handle: Pointer): LongInt;
var
  Index: LongInt;
begin
  if Handle <> nil then
    for Index := 0 to Forest.Count - 1 do
      if (Forest.Nodes[Index].Handle = Handle) and not Forest.Nodes[Index].Dropped then
        Exit(Index);
  Result := NoAcpiDataNode;
end;

function NextAcpiDataSubnode(constref Forest: TAcpiDataForest; Device: Pointer; Parent, Previous: LongInt): LongInt;
var
  Index: LongInt;
begin
  for Index := Previous + 1 to Forest.Count - 1 do
    if (Forest.Nodes[Index].Parent = Parent) and (Forest.Nodes[Index].Device = Device) and
       not Forest.Nodes[Index].Dropped then
      Exit(Index);
  Result := NoAcpiDataNode;
end;

function AcpiDataNodeInteger(constref Forest: TAcpiDataForest; Node: LongInt; Name: PChar; out Number: QWord): Boolean;
begin
  Number := 0;
  Result := (Node >= 0) and (Node < Forest.Count) and DevicePropertyInteger(Forest.Nodes[Node].Package, Name, Number);
end;

function PropertyPresent(constref Forest: TAcpiDataForest; Node: LongInt; Name: PChar): Boolean;
var
  Value: TAmlValue;
begin
  Result := FindDeviceProperty(Forest.Nodes[Node].Package, Name, Value);
end;

{ is_acpi_graph_node: "<Kind>@..." with "reg", or a <Kind> property. }
function IsGraphNode(constref Forest: TAcpiDataForest; Node: LongInt; Kind: PChar): Boolean;
var
  Index: LongInt;
  Name: PChar;
begin
  if Node = NoAcpiDataNode then
    Exit(False);
  Name := @Forest.Nodes[Node].Name[0];
  Index := 0;
  while (Kind[Index] <> #0) and (Name[Index] = Kind[Index]) do
    Inc(Index);
  Result := ((Kind[Index] = #0) and (Name[Index] = '@') and PropertyPresent(Forest, Node, 'reg')) or
    PropertyPresent(Forest, Node, Kind);
end;

function NextAcpiGraphEndpoint(constref Forest: TAcpiDataForest; Device: Pointer; Previous: LongInt): LongInt;
var
  Port: LongInt;
  Endpoint: LongInt;
begin
  if Previous = NoAcpiDataNode then
  begin
    Port := NoAcpiDataNode;
    repeat
      Port := NextAcpiDataSubnode(Forest, Device, NoAcpiDataNode, Port);
    until (Port = NoAcpiDataNode) or IsGraphNode(Forest, Port, 'port');
  end
  else
    Port := Forest.Nodes[Previous].Parent;
  if Port = NoAcpiDataNode then
    Exit(NoAcpiDataNode);
  repeat
    Endpoint := NextAcpiDataSubnode(Forest, Device, Port, Previous);
    if Endpoint <> NoAcpiDataNode then
      Break;
    Previous := NoAcpiDataNode;
    repeat
      Port := NextAcpiDataSubnode(Forest, Device, NoAcpiDataNode, Port);
    until (Port = NoAcpiDataNode) or IsGraphNode(Forest, Port, 'port');
  until Port = NoAcpiDataNode;
  if not IsGraphNode(Forest, Endpoint, 'endpoint') then
    Exit(NoAcpiDataNode);
  Result := Endpoint;
end;

procedure ParseAcpiGraphEndpoint(constref Forest: TAcpiDataForest; Endpoint: LongInt; out Port, Id: LongWord);
var
  Number: QWord;
  PortNode: LongInt;
begin
  Port := 0;
  Id := 0;
  PortNode := Forest.Nodes[Endpoint].Parent;
  if PortNode <> NoAcpiDataNode then
    if AcpiDataNodeInteger(Forest, PortNode, 'reg', Number) or AcpiDataNodeInteger(Forest, PortNode, 'port', Number) then
      Port := LongWord(Number);
  if AcpiDataNodeInteger(Forest, Endpoint, 'reg', Number) or AcpiDataNodeInteger(Forest, Endpoint, 'endpoint', Number) then
    Id := LongWord(Number);
end;

{ acpi_graph_get_child_prop_value over a device's or node's data nodes. }
function ChildWithValue(constref Forest: TAcpiDataForest; Device: Pointer; Parent: LongInt; Name: PChar;
  Value: QWord): LongInt;
var
  Number: QWord;
begin
  Result := NextAcpiDataSubnode(Forest, Device, Parent, NoAcpiDataNode);
  while Result <> NoAcpiDataNode do
  begin
    if AcpiDataNodeInteger(Forest, Result, Name, Number) and (Number = Value) then
      Exit;
    Result := NextAcpiDataSubnode(Forest, Device, Parent, Result);
  end;
end;

{ A reference's target: a device (Device set) or a data node. }
function TargetOf(var Forest: TAcpiDataForest; constref Access: TAcpiNamespaceAccess; Scope: Pointer;
  constref Value: TAmlValue; out Device: Pointer; out Node: LongInt): Boolean;
var
  Path: array[0..PathLength - 1] of Char;
  Handle: Pointer;
  Owner: Pointer;
begin
  Device := nil;
  Node := NoAcpiDataNode;
  case Value.Kind of
    AmlNodeReference:
      begin
        if not Access.IsDevice(Access.Context, Value.Node) then
          Exit(False);
        Device := Value.Node;
        AddAcpiDeviceDataNodes(Forest, Access, Device);
        Exit(True);
      end;
    AmlNamePath, AmlString:
      begin
        TextOf(Value, @Path[0], PathLength);
        if Value.Kind = AmlNamePath then
          Scope := Value.Node;
        Handle := Access.Resolve(Access.Context, Scope, @Path[0]);
        if Handle = nil then
          Exit(False);
        if Access.IsDevice(Access.Context, Handle) then
        begin
          Device := Handle;
          AddAcpiDeviceDataNodes(Forest, Access, Device);
          Exit(True);
        end;
        { A path in a package to anything but a device is a string
          reference only (acpi_parse_string_ref). }
        if Value.Kind = AmlNamePath then
          Exit(False);
        Owner := Access.Parent(Access.Context, Handle);
        while (Owner <> nil) and not Access.IsDevice(Access.Context, Owner) do
          Owner := Access.Parent(Access.Context, Owner);
        if Owner <> nil then
          AddAcpiDeviceDataNodes(Forest, Access, Owner);
        Node := FindAcpiDataNode(Forest, Handle);
        Exit(Node <> NoAcpiDataNode);
      end;
  end;
  Result := False;
end;

function AcpiGraphRemoteEndpoint(var Forest: TAcpiDataForest; constref Access: TAcpiNamespaceAccess;
  Endpoint: LongInt): LongInt;
var
  Value: TAmlValue;
  Device: Pointer;
  Node: LongInt;
  Arguments: array[0..1] of QWord;
  Count: LongWord;
  Index: LongWord;
begin
  Result := NoAcpiDataNode;
  if (Endpoint < 0) or (Endpoint >= Forest.Count) or
     not FindDeviceProperty(Forest.Nodes[Endpoint].Package, 'remote-endpoint', Value) then
    Exit;
  Count := 0;
  case Value.Kind of
    AmlString:
      if not TargetOf(Forest, Access, Forest.Nodes[Endpoint].Handle, Value, Device, Node) then
        Exit;
    AmlPackage:
      begin
        if (Value.Package^.Count = 0) or
           not TargetOf(Forest, Access, Forest.Nodes[Endpoint].Handle, Value.Package^.Elements[0], Device, Node) then
          Exit;
        { acpi_get_ref_args: the integers after the reference. }
        Index := 1;
        while Index < Value.Package^.Count do
        begin
          case Value.Package^.Elements[Index].Kind of
            AmlInteger:
              begin
                if Count < 2 then
                  Arguments[Count] := Value.Package^.Elements[Index].Integer;
                Inc(Count);
              end;
            AmlString, AmlNamePath, AmlNodeReference:
              Break;
          else
            Exit;
          end;
          Inc(Index);
        end;
      end;
  else
    Exit;
  end;
  if Device = nil then
  begin
    if Count = 0 then
      Result := Node;
    Exit;
  end;
  if Count <> 2 then
    Exit;
  Node := ChildWithValue(Forest, Device, NoAcpiDataNode, 'port', Arguments[0]);
  if Node = NoAcpiDataNode then
    Exit;
  Result := ChildWithValue(Forest, Device, Node, 'endpoint', Arguments[1]);
end;

function AcpiGraphPortParent(constref Forest: TAcpiDataForest; Endpoint: LongInt): Pointer;
begin
  Result := nil;
  if (Endpoint >= 0) and (Endpoint < Forest.Count) then
    Result := Forest.Nodes[Endpoint].Device;
end;

end.
