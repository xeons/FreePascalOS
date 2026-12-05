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
  The calling processor's place on AArch64. Its MPIDR gives the
  hardware id; the device tree, when there is one, the rest: the
  /cpus/cpu-map (socket, cluster, core, thread nodes naming the cpu
  nodes), the caches the cpu node's next-level-cache chain leads to,
  capacity-dmips-mhz (big.LITTLE capacities) and numa-node-id. Without
  a cpu-map the MPIDR's affinity fields stand in (Aff1 the cluster and
  Aff0 the core; with the MT bit, Aff0 the thread and Aff1 the core).
  ACPI's PPTT (servers booted through ACPI) is not read: there the
  MPIDR alone gives the layout.
}
unit Kernel.Arch.ProcessorTopology;

{$mode objfpc}

interface

uses
  Kernel.TopologyDefinitions;

procedure ArchReadProcessorTopology(out Raw: TRawProcessorTopology);

implementation

uses
  DeviceTree.Blob,
  DeviceTree.Addresses,
  Firmware.DeviceTree,
  Kernel.Arch.Cpu;

const
  AffinityMask = $FFFFFF;
  MultithreadBit = QWord(1) shl 24;

function FindCpuNode(Tree: PDeviceTree; Affinity: LongWord): LongInt;
var
  Cpus: LongInt;
  Node: LongInt;
  AddressCells: LongWord;
  Prop: TDeviceTreeProperty;
begin
  Result := NoNode;
  Cpus := FindNodeByPath(Tree^, '/cpus');
  if Cpus = NoNode then
    Exit;
  AddressCells := NodeAddressCells(Tree^, Cpus);
  Node := FirstChildNode(Tree^, Cpus);
  while Node <> NoNode do
  begin
    if NodeHasDeviceType(Tree^, Node, 'cpu') and FindProperty(Tree^, Node, 'reg', Prop) and
       (AddressCells >= 1) and (PropertyCellCount(Prop) >= AddressCells) and
       (LongWord(ReadCells(Prop.Value, AddressCells) and AffinityMask) = Affinity) then
      Exit(Node);
    Node := NextSiblingNode(Tree^, Node);
  end;
end;

{ Searches the cpu-map below Node for a "cpu" property naming Phandle;
  on the way down notes the socket, cluster and core nodes passed. }
function SearchCpuMap(Tree: PDeviceTree; Node: LongInt; Phandle: LongWord;
  var Socket, Cluster, Core, Thread: LongInt): Boolean;
var
  Child: LongInt;
  Name: PChar;
  Prop: TDeviceTreeProperty;
begin
  Result := False;
  if FindProperty(Tree^, Node, 'cpu', Prop) and (PropertyCellCount(Prop) >= 1) and
     (PropertyCell(Prop, 0) = Phandle) then
    Exit(True);
  Child := FirstChildNode(Tree^, Node);
  while Child <> NoNode do
  begin
    if SearchCpuMap(Tree, Child, Phandle, Socket, Cluster, Core, Thread) then
    begin
      Name := NodeName(Tree^, Child);
      if (Name <> nil) and (Name[0] = 's') then
        Socket := Child
      else if (Name <> nil) and (Name[0] = 'c') and (Name[1] = 'l') then
      begin
        if Cluster = NoNode then
          Cluster := Child;
      end
      else if (Name <> nil) and (Name[0] = 'c') and (Name[1] = 'o') then
        Core := Child
      else if (Name <> nil) and (Name[0] = 't') then
        Thread := Child;
      Exit(True);
    end;
    Child := NextSiblingNode(Tree^, Child);
  end;
end;

function CountChildren(Tree: PDeviceTree; Node: LongInt): LongWord;
var
  Child: LongInt;
begin
  Result := 0;
  Child := FirstChildNode(Tree^, Node);
  while Child <> NoNode do
  begin
    Inc(Result);
    Child := NextSiblingNode(Tree^, Child);
  end;
end;

{ Follows next-level-cache from Node: the level 2 and level 3 caches
  (their node offsets are the keys). }
procedure ReadCaches(Tree: PDeviceTree; Node: LongInt; var Raw: TRawProcessorTopology);
var
  Level: LongWord;
  Next: LongWord;
  Cache: LongInt;
  Size: LongWord;
  Given: LongWord;
  Steps: Integer;
begin
  Level := 1;
  Cache := Node;
  for Steps := 1 to 4 do
  begin
    if not ReadCellProperty(Tree^, Cache, 'next-level-cache', Next) then
      Exit;
    Cache := FindNodeByPhandle(Tree^, Next);
    if Cache = NoNode then
      Exit;
    Inc(Level);
    if ReadCellProperty(Tree^, Cache, 'cache-level', Given) then
      Level := Given;
    Size := 0;
    if not ReadCellProperty(Tree^, Cache, 'cache-size', Size) then
      Size := 0;
    if Level = 2 then
    begin
      Raw.Level2Key := LongWord(Cache);
      Raw.Level2KiB := Size div 1024;
    end
    else if Level = 3 then
    begin
      Raw.Level3Key := LongWord(Cache);
      Raw.Level3KiB := Size div 1024;
    end;
  end;
end;

procedure ArchReadProcessorTopology(out Raw: TRawProcessorTopology);
var
  Mpidr: QWord;
  Affinity: LongWord;
  Tree: PDeviceTree;
  Node: LongInt;
  Map: LongInt;
  Socket, Cluster, Core, Thread: LongInt;
  Value: LongWord;
begin
  ClearRawTopology(Raw);
  Mpidr := ReadProcessorAffinity;
  Affinity := LongWord(Mpidr and AffinityMask);
  Raw.HardwareId := Affinity;
  { The MPIDR's own say. }
  if (Mpidr and MultithreadBit) <> 0 then
  begin
    Raw.ThreadInCore := Affinity and $FF;
    Raw.CoreKey := Affinity shr 8;
    Raw.PackageKey := Affinity shr 16;
  end
  else
  begin
    Raw.CoreKey := Affinity;
    Raw.PackageKey := Affinity shr 16;
  end;
  Raw.Source := 'MPIDR';
  if not DeviceTreeIsAvailable then
    Exit;
  Tree := SystemDeviceTree;
  Node := FindCpuNode(Tree, Affinity);
  if Node = NoNode then
    Exit;
  Map := FindNodeByPath(Tree^, '/cpus/cpu-map');
  Socket := NoNode;
  Cluster := NoNode;
  Core := NoNode;
  Thread := NoNode;
  if (Map <> NoNode) and SearchCpuMap(Tree, Map, NodePhandle(Tree^, Node), Socket, Cluster, Core, Thread) and
     (Core <> NoNode) then
  begin
    Raw.CoreKey := LongWord(Core);
    if Socket <> NoNode then
      Raw.PackageKey := LongWord(Socket)
    else
      Raw.PackageKey := 0;
    Raw.ThreadInCore := 0;
    Raw.ThreadsPerCore := 1;
    if Thread <> NoNode then
    begin
      Raw.ThreadsPerCore := CountChildren(Tree, Core);
      Value := 0;
      { Threads are numbered in the order they are listed. }
      Map := FirstChildNode(Tree^, Core);
      while (Map <> NoNode) and (Map <> Thread) do
      begin
        Inc(Value);
        Map := NextSiblingNode(Tree^, Map);
      end;
      Raw.ThreadInCore := Value;
    end;
    { Without a cache description, the cluster shares the level 2. }
    if Cluster <> NoNode then
      Raw.Level2Key := LongWord(Cluster);
    Raw.Source := 'device tree cpu-map';
  end;
  ReadCaches(Tree, Node, Raw);
  if ReadCellProperty(Tree^, Node, 'capacity-dmips-mhz', Value) then
    Raw.CapacityHint := Value;
  if ReadCellProperty(Tree^, Node, 'numa-node-id', Value) then
    Raw.NodeHint := Value;
end;

end.
