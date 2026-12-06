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
  The Processors page's Details tab: a line per processor - its
  package, core and thread in the core, kind of core and capacity, its
  memory node, its level 2 and level 3 caches (the group sharing each
  and its size), and whether it runs, is offline or isolated - and
  below, the memory nodes with their processors, memory and the
  firmware's distances to each other node.
}
unit ControlPanel.ProcessorDetailsTab;

{$mode objfpc}
{$H+}

interface

uses
  Abi.SystemCalls,
  Controls.Base,
  Controls.ListView;

type
  TProcessorDetailsTab = class(TControl)
  private
    FProcessors: TListView;
    FNodes: TListView;
  protected
    procedure Layout; override;
  public
    constructor Create(AParent: TControl); override;
    procedure ShowTopology(const Topology: array of TAbiProcessorTopology);
  end;

implementation

uses
  SysUtils,
  Drawing.Rectangles,
  Windowing.Connection,
  Sys.Processors,
  SystemPanels.ProcessorLayout;

constructor TProcessorDetailsTab.Create(AParent: TControl);
begin
  inherited Create(AParent);
  FProcessors := TListView.Create(Self);
  FProcessors.AddColumn('CPU', 38);
  FProcessors.AddColumn('Package', 62);
  FProcessors.AddColumn('Core', 42);
  FProcessors.AddColumn('Thread', 54);
  FProcessors.AddColumn('Node', 46);
  FProcessors.AddColumn('Kind', 80);
  FProcessors.AddColumn('Capacity', 66);
  FProcessors.AddColumn('L2', 74);
  FProcessors.AddColumn('L3', 74);
  FProcessors.AddColumn('State', 64);
  FProcessors.SpringColumn := 9;
  FNodes := TListView.Create(Self);
  FNodes.AddColumn('Node', 44);
  FNodes.AddColumn('Processors', 74);
  FNodes.AddColumn('Memory', 80);
  FNodes.AddColumn('Distances', 200);
  FNodes.SpringColumn := 3;
end;

procedure TProcessorDetailsTab.Layout;
var
  Width, Height, NodesHeight: LongInt;
begin
  Width := Unscaled(RectangleWidth(PixelBounds));
  Height := Unscaled(RectangleHeight(PixelBounds));
  NodesHeight := 74;
  FProcessors.AssignBounds(4, 4, Width - 8, Height - NodesHeight - 14);
  FNodes.AssignBounds(4, Height - NodesHeight - 4, Width - 8, NodesHeight);
  inherited Layout;
end;

function IdText(Id: LongWord): string;
begin
  if Id = TopologyUnknown then
    Result := '-'
  else
    Result := IntToStr(Id);
end;

function CacheText(Group, KiB: LongWord): string;
begin
  if (Group = TopologyUnknown) or (KiB = 0) then
    Exit('-');
  Result := CacheSizeText(KiB) + ' #' + IntToStr(Group);
end;

function StateText(const Place: TAbiProcessorTopology): string;
begin
  if Place.Online = 0 then
    Result := 'offline'
  else if Place.Isolated <> 0 then
    Result := 'isolated'
  else
    Result := 'running';
end;

function MemoryText(Bytes: QWord): string;
begin
  if Bytes = 0 then
    Exit('-');
  if Bytes >= QWord(1) shl 30 then
    Result := FormatFloat('0.0', Bytes / (QWord(1) shl 30)) + ' GiB'
  else
    Result := IntToStr(Bytes shr 20) + ' MiB';
end;

procedure TProcessorDetailsTab.ShowTopology(const Topology: array of TAbiProcessorTopology);
var
  Index, Other: Integer;
  Place: TAbiProcessorTopology;
  Row: LongInt;
  Nodes: TNumaNodeArray;
  Distances: string;
  Kind: string;
begin
  while FProcessors.RowCount > 0 do
    FProcessors.DeleteRow(FProcessors.RowCount - 1);
  for Index := 0 to High(Topology) do
  begin
    Place := Topology[Index];
    Kind := CoreTypeName(Place.CoreType);
    if Kind = '' then
      Kind := '-';
    Row := FProcessors.AddRow([IntToStr(Place.ProcessorIndex)]);
    FProcessors.Cells[Row, 1] := IdText(Place.PackageId);
    FProcessors.Cells[Row, 2] := IdText(Place.CoreId);
    FProcessors.Cells[Row, 3] := IntToStr(Place.ThreadInCore) + ' of ' + IntToStr(Place.ThreadsInCore);
    FProcessors.Cells[Row, 4] := IdText(Place.NumaNode);
    FProcessors.Cells[Row, 5] := Kind;
    FProcessors.Cells[Row, 6] := IntToStr(Place.Capacity);
    FProcessors.Cells[Row, 7] := CacheText(Place.Level2Group, Place.Level2KiB);
    FProcessors.Cells[Row, 8] := CacheText(Place.Level3Group, Place.Level3KiB);
    FProcessors.Cells[Row, 9] := StateText(Place);
  end;
  while FNodes.RowCount > 0 do
    FNodes.DeleteRow(FNodes.RowCount - 1);
  Nodes := GetNumaNodes;
  for Index := 0 to High(Nodes) do
  begin
    Distances := '';
    for Other := 0 to High(Nodes) do
    begin
      if Other > 0 then
        Distances := Distances + ' ';
      Distances := Distances + IntToStr(Nodes[Index].Distances[Other]);
    end;
    Row := FNodes.AddRow([IntToStr(Nodes[Index].NodeId)]);
    FNodes.Cells[Row, 1] := IntToStr(Nodes[Index].ProcessorCount);
    FNodes.Cells[Row, 2] := MemoryText(Nodes[Index].MemoryBytes);
    FNodes.Cells[Row, 3] := Distances;
  end;
end;

end.
