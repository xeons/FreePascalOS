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
  The device tree's graphs (ports and endpoints), as Linux's
  drivers/of/property.c walks them: a device's ports are its "port"
  children, or those of its "ports" child (of_graph_get_next_port); a
  port's endpoints its "endpoint" children (names compared up to the
  "@", as of_node_name_eq does); an endpoint's port and number are the
  port's and its own "reg", 0 without (of_graph_parse_endpoint); the
  remote endpoint is the "remote-endpoint" phandle; the device a port
  belongs to is the port's parent, or the one above "ports", "in-ports"
  or "out-ports" (of_graph_get_port_parent).

  Plain Pascal over the shared device tree units, built by the host
  tests.
}
unit Firmware.DeviceTreeGraph;

{$mode objfpc}
{$pointermath on}

interface

uses
  DeviceTree.Blob;

{ The endpoint after Previous (NoNode: the first) of Parent's graph
  (of_graph_get_next_endpoint). }
function NextDeviceTreeEndpoint(constref Tree: TDeviceTree; Parent, Previous: LongInt): LongInt;
procedure ParseDeviceTreeEndpoint(constref Tree: TDeviceTree; Endpoint: LongInt; out Port, Id: LongWord);
function DeviceTreeRemoteEndpoint(constref Tree: TDeviceTree; Endpoint: LongInt): LongInt;
{ The device an endpoint's port belongs to. }
function DeviceTreePortParent(constref Tree: TDeviceTree; Endpoint: LongInt): LongInt;
{ The port numbered Id of Parent (of_graph_get_port_by_id). }
function DeviceTreePortById(constref Tree: TDeviceTree; Parent: LongInt; Id: LongWord): LongInt;
{ A node's name up to its "@" is Name (of_node_name_eq). }
function DeviceTreeNodeNameIs(constref Tree: TDeviceTree; Node: LongInt; Name: PChar): Boolean;

implementation

function DeviceTreeNodeNameIs(constref Tree: TDeviceTree; Node: LongInt; Name: PChar): Boolean;
var
  Text: PChar;
  Index: LongInt;
begin
  Result := False;
  if Node = NoNode then
    Exit;
  Text := NodeName(Tree, Node);
  if Text = nil then
    Exit;
  Index := 0;
  while (Name[Index] <> #0) and (Text[Index] = Name[Index]) do
    Inc(Index);
  Result := (Name[Index] = #0) and ((Text[Index] = #0) or (Text[Index] = '@'));
end;

function ChildNamed(constref Tree: TDeviceTree; Parent: LongInt; Name: PChar; After: LongInt): LongInt;
begin
  if After = NoNode then
    Result := FirstChildNode(Tree, Parent)
  else
    Result := NextSiblingNode(Tree, After);
  while (Result <> NoNode) and not DeviceTreeNodeNameIs(Tree, Result, Name) do
    Result := NextSiblingNode(Tree, Result);
end;

{ of_graph_get_next_port. }
function NextPort(constref Tree: TDeviceTree; Parent, Previous: LongInt): LongInt;
var
  Ports: LongInt;
begin
  if Previous = NoNode then
  begin
    Ports := ChildNamed(Tree, Parent, 'ports', NoNode);
    if Ports <> NoNode then
      Parent := Ports;
    Exit(ChildNamed(Tree, Parent, 'port', NoNode));
  end;
  Result := ChildNamed(Tree, ParentNode(Tree, Previous), 'port', Previous);
end;

{ of_graph_get_next_port_endpoint: the next child, endpoints only. }
function NextPortEndpoint(constref Tree: TDeviceTree; Port, Previous: LongInt): LongInt;
begin
  Result := ChildNamed(Tree, Port, 'endpoint', Previous);
end;

function NextDeviceTreeEndpoint(constref Tree: TDeviceTree; Parent, Previous: LongInt): LongInt;
var
  Port: LongInt;
begin
  if Parent = NoNode then
    Exit(NoNode);
  if Previous = NoNode then
    Port := NextPort(Tree, Parent, NoNode)
  else
    Port := ParentNode(Tree, Previous);
  while Port <> NoNode do
  begin
    Result := NextPortEndpoint(Tree, Port, Previous);
    if Result <> NoNode then
      Exit;
    Previous := NoNode;
    Port := NextPort(Tree, Parent, Port);
  end;
  Result := NoNode;
end;

procedure ParseDeviceTreeEndpoint(constref Tree: TDeviceTree; Endpoint: LongInt; out Port, Id: LongWord);
begin
  if not ReadCellProperty(Tree, ParentNode(Tree, Endpoint), 'reg', Port) then
    Port := 0;
  if not ReadCellProperty(Tree, Endpoint, 'reg', Id) then
    Id := 0;
end;

function DeviceTreeRemoteEndpoint(constref Tree: TDeviceTree; Endpoint: LongInt): LongInt;
var
  Prop: TDeviceTreeProperty;
begin
  Result := NoNode;
  if (Endpoint <> NoNode) and FindProperty(Tree, Endpoint, 'remote-endpoint', Prop) and
     (PropertyCellCount(Prop) >= 1) then
    Result := FindNodeByPhandle(Tree, PropertyCell(Prop, 0));
end;

function DeviceTreePortParent(constref Tree: TDeviceTree; Endpoint: LongInt): LongInt;
var
  Depth: LongInt;
begin
  Result := Endpoint;
  for Depth := 3 downto 1 do
  begin
    if Result = NoNode then
      Exit;
    Result := ParentNode(Tree, Result);
    if (Depth = 2) and not DeviceTreeNodeNameIs(Tree, Result, 'ports') and
       not DeviceTreeNodeNameIs(Tree, Result, 'in-ports') and not DeviceTreeNodeNameIs(Tree, Result, 'out-ports') then
      Break;
  end;
end;

function DeviceTreePortById(constref Tree: TDeviceTree; Parent: LongInt; Id: LongWord): LongInt;
var
  Ports: LongInt;
  PortId: LongWord;
begin
  Ports := ChildNamed(Tree, Parent, 'ports', NoNode);
  if Ports <> NoNode then
    Parent := Ports;
  Result := ChildNamed(Tree, Parent, 'port', NoNode);
  while Result <> NoNode do
  begin
    if not ReadCellProperty(Tree, Result, 'reg', PortId) then
      PortId := 0;
    if PortId = Id then
      Exit;
    Result := ChildNamed(Tree, Parent, 'port', Result);
  end;
end;

end.
