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
  Where the virtio IOMMUs are and which endpoints they translate, from
  the firmware: the ACPI VIOT table (Linux's drivers/acpi/viot.c) or
  the device tree (the PCI host's iommu-map and iommu-map-mask, a
  virtio-iommu PCI node "pci1af4,1057" under it, platform nodes'
  iommus; Linux's of_iommu.c and of_map_id).

  - an IOMMU is a PCI function (segment and bus/device/function) or a
    virtio-mmio device (its register base);
  - a PCI range maps requester ids [BdfStart, BdfEnd] of segments
    [SegmentStart, SegmentEnd] to endpoint ids from EndpointStart, as
    viot_pci_dev_iommu_init: ((segment - SegmentStart) << 16) +
    id - BdfStart + EndpointStart (the device tree's form: the id
    masked by iommu-map-mask first, one segment);
  - an MMIO endpoint is a platform device's register base and its id.

  Problems are kept as text (Problems, the first MaximumViotProblems)
  for the caller to log: the pure unit writes nothing. A node that
  overflows the table, an empty node or a PCI or MMIO node too short
  ends the reading (what was read stays), as acpi_viot_init stops; an
  unknown node type or a range naming no IOMMU is skipped.

  Plain Pascal (host test tools/IommuTest).
}
unit Firmware.ViotTable;

{$mode objfpc}
{$pointermath on}

interface

uses
  DeviceTree.Blob;

const
  MaximumViotIommus = 4;
  MaximumViotPciRanges = 16;
  MaximumViotMmioEndpoints = 16;
  MaximumViotProblems = 4;

  ViotIommuPci = 1;
  ViotIommuMmio = 2;

  { The VIOT's node types (acpi_viot_node_type). }
  ViotNodePciRange = 1;
  ViotNodeMmio = 2;
  ViotNodeVirtioIommuPci = 3;
  ViotNodeVirtioIommuMmio = 4;

type
  TViotIommu = record
    Kind: Byte;
    Segment: Word;
    { Bus << 8 | device << 3 | function. }
    Bdf: Word;
    BaseAddress: QWord;
    { The node's offset in the VIOT, or its phandle in the tree. }
    Reference: LongWord;
  end;

  TViotPciRange = record
    SegmentStart: Word;
    SegmentEnd: Word;
    BdfStart: Word;
    BdfEnd: Word;
    EndpointStart: LongWord;
    { The tree's iommu-map-mask ($FFFF: none). }
    Mask: Word;
    IommuIndex: Integer;
  end;

  PViotPciRange = ^TViotPciRange;

  TViotMmioEndpoint = record
    BaseAddress: QWord;
    Endpoint: LongWord;
    IommuIndex: Integer;
  end;

  TViotInformation = record
    IommuCount: Integer;
    Iommus: array[0..MaximumViotIommus - 1] of TViotIommu;
    PciRangeCount: Integer;
    PciRanges: array[0..MaximumViotPciRanges - 1] of TViotPciRange;
    MmioEndpointCount: Integer;
    MmioEndpoints: array[0..MaximumViotMmioEndpoints - 1] of TViotMmioEndpoint;
    ProblemCount: Integer;
    Problems: array[0..MaximumViotProblems - 1] of PChar;
  end;

{ Reads a VIOT (Table: its first byte, the ACPI header's). False if it
  is too short to be one; True with what could be read otherwise. }
function ParseViot(Table: PByte; Length: LongWord; out Information: TViotInformation): Boolean;
{ Reads the tree's virtio IOMMUs and the ids mapped to them; False if
  the tree names none. }
function ReadDeviceTreeViot(constref Tree: TDeviceTree; out Information: TViotInformation): Boolean;
{ The IOMMU and endpoint id requester Id of Segment has; False if no
  virtio IOMMU translates it (or it is an IOMMU itself: Linux's "we're
  not translating ourself"). }
function ViotPciEndpoint(constref Information: TViotInformation; Segment, RequesterId: Word;
  out IommuIndex: Integer; out Endpoint: LongWord): Boolean;
{ The other way, for fault reports: the first requester id that has
  Endpoint on IommuIndex. }
function ViotPciRequester(constref Information: TViotInformation; IommuIndex: Integer; Endpoint: LongWord;
  out Segment, RequesterId: Word): Boolean;
{ The endpoint id of the platform device whose registers are at
  BaseAddress. }
function ViotMmioEndpoint(constref Information: TViotInformation; BaseAddress: QWord;
  out IommuIndex: Integer; out Endpoint: LongWord): Boolean;

implementation

uses
  Runtime.Memory;

const
  HeaderLength = 48;
  NodeCountOffset = 36;
  NodeOffsetOffset = 38;
  NodeHeaderLength = 4;
  PciRangeLength = 24;
  MmioNodeLength = 24;
  IommuPciLength = 16;
  IommuMmioLength = 16;

function Read16(Address: PByte): Word;
begin
  Result := Word(Address[0]) or (Word(Address[1]) shl 8);
end;

function Read32(Address: PByte): LongWord;
begin
  Result := LongWord(Read16(Address)) or (LongWord(Read16(Address + 2)) shl 16);
end;

function Read64(Address: PByte): QWord;
begin
  Result := QWord(Read32(Address)) or (QWord(Read32(Address + 4)) shl 32);
end;

procedure AddProblem(var Information: TViotInformation; Text: PChar);
begin
  if Information.ProblemCount < MaximumViotProblems then
  begin
    Information.Problems[Information.ProblemCount] := Text;
    Inc(Information.ProblemCount);
  end;
end;

{ viot_check_bounds. }
function NodeIsInside(Table: PByte; Length: LongWord; NodeOffset: LongWord; Offset: QWord;
  var Information: TViotInformation): Boolean;
var
  Start: QWord;
begin
  Result := False;
  Start := HeaderLength;
  if NodeOffset > Start then
    Start := NodeOffset;
  if (Offset < Start) or (Offset + NodeHeaderLength > Length) then
  begin
    AddProblem(Information, 'node pointer overflows');
    Exit;
  end;
  if Read16(Table + Offset + 2) < NodeHeaderLength then
  begin
    AddProblem(Information, 'empty node');
    Exit;
  end;
  Result := True;
end;

{ viot_get_iommu: the IOMMU node at Offset, read once. }
function IommuAt(Table: PByte; Length, NodeOffset, Offset: LongWord; var Information: TViotInformation): Integer;
var
  Index: Integer;
  Node: PByte;
  NodeLength: Word;
  Iommu: TViotIommu;
begin
  for Index := 0 to Information.IommuCount - 1 do
    if Information.Iommus[Index].Reference = Offset then
      Exit(Index);
  Result := -1;
  if not NodeIsInside(Table, Length, NodeOffset, Offset, Information) then
    Exit;
  Node := Table + Offset;
  NodeLength := Read16(Node + 2);
  ZeroMemory(@Iommu, SizeOf(Iommu));
  Iommu.Reference := Offset;
  case Node[0] of
    ViotNodeVirtioIommuPci:
      begin
        if NodeLength < IommuPciLength then
          Exit;
        Iommu.Kind := ViotIommuPci;
        Iommu.Segment := Read16(Node + 4);
        Iommu.Bdf := Read16(Node + 6);
      end;
    ViotNodeVirtioIommuMmio:
      begin
        if NodeLength < IommuMmioLength then
          Exit;
        Iommu.Kind := ViotIommuMmio;
        Iommu.BaseAddress := Read64(Node + 8);
      end;
  else
    Exit;
  end;
  if Information.IommuCount >= MaximumViotIommus then
    Exit;
  Information.Iommus[Information.IommuCount] := Iommu;
  Result := Information.IommuCount;
  Inc(Information.IommuCount);
end;

function ParseViot(Table: PByte; Length: LongWord; out Information: TViotInformation): Boolean;
var
  NodeCount: Word;
  NodeOffset: Word;
  Offset: QWord;
  Index: Integer;
  Node: PByte;
  NodeLength: Word;
  Iommu: Integer;
begin
  ZeroMemory(@Information, SizeOf(Information));
  Result := False;
  if (Table = nil) or (Length < HeaderLength) then
    Exit;
  Result := True;
  NodeCount := Read16(Table + NodeCountOffset);
  NodeOffset := Read16(Table + NodeOffsetOffset);
  Offset := NodeOffset;
  for Index := 0 to Integer(NodeCount) - 1 do
  begin
    if not NodeIsInside(Table, Length, NodeOffset, Offset, Information) then
      Exit;
    Node := Table + Offset;
    NodeLength := Read16(Node + 2);
    case Node[0] of
      ViotNodeVirtioIommuPci, ViotNodeVirtioIommuMmio:
        ;
      ViotNodePciRange:
        begin
          if NodeLength < PciRangeLength then
          begin
            AddProblem(Information, 'invalid PCI node size');
            Exit;
          end;
          Iommu := IommuAt(Table, Length, NodeOffset, Read16(Node + 16), Information);
          if Iommu < 0 then
            AddProblem(Information, 'no IOMMU node found')
          else if Information.PciRangeCount < MaximumViotPciRanges then
          begin
            with Information.PciRanges[Information.PciRangeCount] do
            begin
              EndpointStart := Read32(Node + 4);
              SegmentStart := Read16(Node + 8);
              SegmentEnd := Read16(Node + 10);
              BdfStart := Read16(Node + 12);
              BdfEnd := Read16(Node + 14);
              Mask := $FFFF;
              IommuIndex := Iommu;
            end;
            Inc(Information.PciRangeCount);
          end;
        end;
      ViotNodeMmio:
        begin
          if NodeLength < MmioNodeLength then
          begin
            AddProblem(Information, 'invalid MMIO node size');
            Exit;
          end;
          Iommu := IommuAt(Table, Length, NodeOffset, Read16(Node + 16), Information);
          if Iommu < 0 then
            AddProblem(Information, 'no IOMMU node found')
          else if Information.MmioEndpointCount < MaximumViotMmioEndpoints then
          begin
            Information.MmioEndpoints[Information.MmioEndpointCount].Endpoint := Read32(Node + 4);
            Information.MmioEndpoints[Information.MmioEndpointCount].BaseAddress := Read64(Node + 8);
            Information.MmioEndpoints[Information.MmioEndpointCount].IommuIndex := Iommu;
            Inc(Information.MmioEndpointCount);
          end;
        end;
    else
      AddProblem(Information, 'unsupported node type');
    end;
    Inc(Offset, NodeLength);
  end;
end;

{ --- The device tree ----------------------------------------------------------- }

function CellsOf(constref Tree: TDeviceTree; Node: LongInt; Name: PChar; Default: LongWord): LongWord;
begin
  if (Node = NoNode) or not ReadCellProperty(Tree, Node, Name, Result) then
    Result := Default;
end;

function TreeIommuIndex(constref Tree: TDeviceTree; Phandle: LongWord; var Information: TViotInformation): Integer;
var
  Index: Integer;
  Node: LongInt;
  Parent: LongInt;
  Prop: TDeviceTreeProperty;
  Iommu: TViotIommu;
begin
  for Index := 0 to Information.IommuCount - 1 do
    if Information.Iommus[Index].Reference = Phandle then
      Exit(Index);
  Result := -1;
  Node := FindNodeByPhandle(Tree, Phandle);
  if Node = NoNode then
    Exit;
  ZeroMemory(@Iommu, SizeOf(Iommu));
  Iommu.Reference := Phandle;
  Parent := ParentNode(Tree, Node);
  if NodeIsCompatible(Tree, Node, 'pci1af4,1057') or NodeIsCompatible(Tree, Node, 'virtio,pci-iommu') then
  begin
    { A PCI child's reg: phys.hi has bus, device and function in bits
      23 to 8. }
    if not FindProperty(Tree, Node, 'reg', Prop) or (PropertyCellCount(Prop) < 1) then
      Exit;
    Iommu.Kind := ViotIommuPci;
    Iommu.Bdf := Word(PropertyCell(Prop, 0) shr 8);
    Iommu.Segment := Word(CellsOf(Tree, Parent, 'linux,pci-domain', 0));
  end
  else if NodeIsCompatible(Tree, Node, 'virtio,mmio') then
  begin
    if not FindProperty(Tree, Node, 'reg', Prop) then
      Exit;
    Iommu.Kind := ViotIommuMmio;
    Iommu.BaseAddress := ReadCells(Prop.Value, CellsOf(Tree, Parent, '#address-cells', 2));
  end
  else
    Exit;
  if Information.IommuCount >= MaximumViotIommus then
    Exit;
  Information.Iommus[Information.IommuCount] := Iommu;
  Result := Information.IommuCount;
  Inc(Information.IommuCount);
end;

procedure ReadIommuMap(constref Tree: TDeviceTree; Host: LongInt; var Information: TViotInformation);
var
  Prop: TDeviceTreeProperty;
  Count: LongWord;
  Entry: LongWord;
  Mask: LongWord;
  Iommu: Integer;
  Base: LongWord;
  Span: LongWord;
  Segment: Word;
  Range: PViotPciRange;
begin
  if not FindProperty(Tree, Host, 'iommu-map', Prop) then
    Exit;
  Count := PropertyCellCount(Prop);
  { of_map_id: a length that is not whole entries is bad. }
  if (Count = 0) or (Count mod 4 <> 0) then
  begin
    AddProblem(Information, 'bad iommu-map length');
    Exit;
  end;
  Mask := CellsOf(Tree, Host, 'iommu-map-mask', $FFFF);
  Segment := Word(CellsOf(Tree, Host, 'linux,pci-domain', 0));
  Entry := 0;
  while Entry < Count div 4 do
  begin
    Base := PropertyCell(Prop, Entry * 4);
    Span := PropertyCell(Prop, Entry * 4 + 3);
    Iommu := TreeIommuIndex(Tree, PropertyCell(Prop, Entry * 4 + 1), Information);
    if (Iommu >= 0) and (Span > 0) and (Information.PciRangeCount < MaximumViotPciRanges) then
    begin
      Range := @Information.PciRanges[Information.PciRangeCount];
      Range^.SegmentStart := Segment;
      Range^.SegmentEnd := Segment;
      Range^.BdfStart := Word(Base);
      if QWord(Base) + Span - 1 > $FFFF then
        Range^.BdfEnd := $FFFF
      else
        Range^.BdfEnd := Word(Base + Span - 1);
      Range^.EndpointStart := PropertyCell(Prop, Entry * 4 + 2);
      Range^.Mask := Word(Mask);
      Range^.IommuIndex := Iommu;
      Inc(Information.PciRangeCount);
    end;
    Inc(Entry);
  end;
end;

{ A platform node's "iommus = <&viommu id>" (one cell of id). }
procedure ReadIommusOf(constref Tree: TDeviceTree; Node: LongInt; var Information: TViotInformation);
var
  Prop: TDeviceTreeProperty;
  RegProp: TDeviceTreeProperty;
  Iommu: Integer;
begin
  if not FindProperty(Tree, Node, 'iommus', Prop) or (PropertyCellCount(Prop) < 2) then
    Exit;
  Iommu := TreeIommuIndex(Tree, PropertyCell(Prop, 0), Information);
  if (Iommu < 0) or not FindProperty(Tree, Node, 'reg', RegProp) or
     (Information.MmioEndpointCount >= MaximumViotMmioEndpoints) then
    Exit;
  Information.MmioEndpoints[Information.MmioEndpointCount].BaseAddress :=
    ReadCells(RegProp.Value, CellsOf(Tree, ParentNode(Tree, Node), '#address-cells', 2));
  Information.MmioEndpoints[Information.MmioEndpointCount].Endpoint := PropertyCell(Prop, 1);
  Information.MmioEndpoints[Information.MmioEndpointCount].IommuIndex := Iommu;
  Inc(Information.MmioEndpointCount);
end;

function ReadDeviceTreeViot(constref Tree: TDeviceTree; out Information: TViotInformation): Boolean;
var
  Node: LongInt;
  Depth: Integer;
begin
  ZeroMemory(@Information, SizeOf(Information));
  Depth := 0;
  Node := RootNode(Tree);
  while Node <> NoNode do
  begin
    if NodeIsEnabled(Tree, Node) then
    begin
      if NodeHasDeviceType(Tree, Node, 'pci') then
        ReadIommuMap(Tree, Node, Information);
      ReadIommusOf(Tree, Node, Information);
    end;
    Node := NextNode(Tree, Node, Depth);
  end;
  Result := Information.IommuCount > 0;
end;

{ --- Lookups -------------------------------------------------------------------- }

function IsAnIommu(constref Information: TViotInformation; Segment, RequesterId: Word): Boolean;
var
  Index: Integer;
begin
  Result := False;
  for Index := 0 to Information.IommuCount - 1 do
    if (Information.Iommus[Index].Kind = ViotIommuPci) and (Information.Iommus[Index].Segment = Segment) and
       (Information.Iommus[Index].Bdf = RequesterId) then
      Exit(True);
end;

function ViotPciEndpoint(constref Information: TViotInformation; Segment, RequesterId: Word;
  out IommuIndex: Integer; out Endpoint: LongWord): Boolean;
var
  Index: Integer;
  Id: Word;
  Range: ^TViotPciRange;
begin
  Result := False;
  IommuIndex := -1;
  Endpoint := 0;
  if IsAnIommu(Information, Segment, RequesterId) then
    Exit;
  for Index := 0 to Information.PciRangeCount - 1 do
  begin
    Range := @Information.PciRanges[Index];
    Id := RequesterId and Range^.Mask;
    if (Segment >= Range^.SegmentStart) and (Segment <= Range^.SegmentEnd) and (Id >= Range^.BdfStart) and
       (Id <= Range^.BdfEnd) then
    begin
      IommuIndex := Range^.IommuIndex;
      Endpoint := (LongWord(Segment - Range^.SegmentStart) shl 16) + LongWord(Id - Range^.BdfStart) +
        Range^.EndpointStart;
      Exit(True);
    end;
  end;
end;

function ViotPciRequester(constref Information: TViotInformation; IommuIndex: Integer; Endpoint: LongWord;
  out Segment, RequesterId: Word): Boolean;
var
  Index: Integer;
  Current: LongWord;
  First: QWord;
  Range: ^TViotPciRange;
begin
  Result := False;
  Segment := 0;
  RequesterId := 0;
  for Index := 0 to Information.PciRangeCount - 1 do
  begin
    Range := @Information.PciRanges[Index];
    if Range^.IommuIndex <> IommuIndex then
      Continue;
    Current := Range^.SegmentStart;
    while Current <= Range^.SegmentEnd do
    begin
      First := QWord(Range^.EndpointStart) + (QWord(Current - Range^.SegmentStart) shl 16);
      if (Endpoint >= First) and (Endpoint - First <= QWord(Range^.BdfEnd - Range^.BdfStart)) then
      begin
        Segment := Word(Current);
        RequesterId := Word(Range^.BdfStart + (Endpoint - First));
        Exit(True);
      end;
      Inc(Current);
    end;
  end;
end;

function ViotMmioEndpoint(constref Information: TViotInformation; BaseAddress: QWord;
  out IommuIndex: Integer; out Endpoint: LongWord): Boolean;
var
  Index: Integer;
begin
  Result := False;
  IommuIndex := -1;
  Endpoint := 0;
  for Index := 0 to Information.MmioEndpointCount - 1 do
    if Information.MmioEndpoints[Index].BaseAddress = BaseAddress then
    begin
      IommuIndex := Information.MmioEndpoints[Index].IommuIndex;
      Endpoint := Information.MmioEndpoints[Index].Endpoint;
      Exit(True);
    end;
end;

end.
