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
  Changing the B-trees of HFS+: inserting, removing and replacing leaf
  records.

  A change is made to the records of one node in memory (a record
  list), then stored: in the node when they fit, else split over the
  node and a new one (linked in after it). Going up the path the search
  took, the parent's index record for the node gets the node's new
  first key where that changed, one for the new node after it, or loses
  the node's record when the node became empty (and was freed). A root
  that splits gets a new root above it; a root index node left with one
  child gives way to that child. Nodes are not merged when they get
  emptier, which the format allows.

  Nodes are taken from and given back to the map in the header node
  (and the map nodes after it); a tree with no free node grows by its
  clump size. Free nodes are kept zeroed, as the volume header's
  "unused nodes zeroed" attribute promises.
}
unit FileSystem.HfsPlus.BTreeEdit;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types,
  FileSystem.HfsPlus.Structures,
  FileSystem.HfsPlus.Volume;

{ Inserts a leaf record: Key (in on-disk form, its length first) and
  DataLength bytes of Data. StatusAlreadyExists if the key is there. }
function InsertTreeRecord(Volume: PVolume; var Tree: THfsTree; Key: PByte; Data: Pointer;
  DataLength: LongWord): TFileSystemStatus;
{ Removes the leaf record with Key; StatusNotFound if there is none. }
function DeleteTreeRecord(Volume: PVolume; var Tree: THfsTree; Key: PByte): TFileSystemStatus;
{ Replaces the data of the leaf record with Key (in place when its size
  stays). }
function ReplaceTreeRecord(Volume: PVolume; var Tree: THfsTree; Key: PByte; Data: Pointer;
  DataLength: LongWord): TFileSystemStatus;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  FileSystem.HfsPlus.BTrees,
  FileSystem.HfsPlus.Allocation;

type
  { The records of a node being changed. Removed records leave their
    bytes behind; the data area has room for the changes of one
    operation. }
  TRecordList = record
    Data: PByte;
    Used: LongWord;
    Capacity: LongWord;
    Starts: PLongWord;
    Lengths: PLongWord;
    Count: LongWord;
    Room: LongWord;
  end;

function InitializeList(out List: TRecordList; NodeSize: LongWord): Boolean;
begin
  List.Capacity := 4 * NodeSize;
  List.Room := NodeSize;
  List.Used := 0;
  List.Count := 0;
  List.Data := PByte(AllocateKernelMemory(List.Capacity));
  List.Starts := PLongWord(AllocateKernelMemory(QWord(List.Room) * SizeOf(LongWord)));
  List.Lengths := PLongWord(AllocateKernelMemory(QWord(List.Room) * SizeOf(LongWord)));
  Result := (List.Data <> nil) and (List.Starts <> nil) and (List.Lengths <> nil);
end;

procedure FreeList(var List: TRecordList);
begin
  FreeKernelMemory(List.Data);
  FreeKernelMemory(List.Starts);
  FreeKernelMemory(List.Lengths);
  List.Data := nil;
  List.Starts := nil;
  List.Lengths := nil;
end;

function ListInsert(var List: TRecordList; Index: LongWord; RecordData: PByte; Length: LongWord): Boolean;
var
  Position: LongWord;
begin
  if (List.Count >= List.Room) or (List.Used + Length > List.Capacity) or (Index > List.Count) then
    Exit(False);
  MoveMemory(@List.Data[List.Used], RecordData, Length);
  Position := List.Count;
  while Position > Index do
  begin
    List.Starts[Position] := List.Starts[Position - 1];
    List.Lengths[Position] := List.Lengths[Position - 1];
    Dec(Position);
  end;
  List.Starts[Index] := List.Used;
  List.Lengths[Index] := Length;
  Inc(List.Used, Length);
  Inc(List.Count);
  Result := True;
end;

procedure ListRemove(var List: TRecordList; Index: LongWord);
begin
  while Index + 1 < List.Count do
  begin
    List.Starts[Index] := List.Starts[Index + 1];
    List.Lengths[Index] := List.Lengths[Index + 1];
    Inc(Index);
  end;
  Dec(List.Count);
end;

function ListRecord(constref List: TRecordList; Index: LongWord): PByte; inline;
begin
  Result := List.Data + List.Starts[Index];
end;

function LoadList(constref Tree: THfsTree; Buffer: PByte; var List: TRecordList): Boolean;
var
  Index: LongInt;
  RecordStart: PByte;
  RecordLength: LongWord;
begin
  List.Count := 0;
  List.Used := 0;
  for Index := 0 to LongInt(NodeRecordCount(Buffer)) - 1 do
    if not NodeRecord(Tree, Buffer, Index, RecordStart, RecordLength) or
       not ListInsert(List, List.Count, RecordStart, RecordLength) then
      Exit(False);
  Result := True;
end;

{ The bytes records First..First + Count - 1 take in a node. }
function ListBytes(constref List: TRecordList; First, Count: LongWord): LongWord;
var
  Index: LongInt;
begin
  Result := SizeOf(TNodeDescriptor) + 2 * (Count + 1);
  for Index := LongInt(First) to LongInt(First + Count) - 1 do
    Inc(Result, List.Lengths[Index]);
end;

procedure FillNode(constref Tree: THfsTree; constref List: TRecordList; First, Count: LongWord; Buffer: PByte;
  Kind: ShortInt; Height: Byte; ForwardLink, BackwardLink: LongWord);
var
  Descriptor: PNodeDescriptor;
  Index: LongInt;
  Offset: LongWord;
begin
  ZeroMemory(Buffer, Tree.NodeSize);
  Descriptor := PNodeDescriptor(Buffer);
  Descriptor^.ForwardLink := BigEndian32(ForwardLink);
  Descriptor^.BackwardLink := BigEndian32(BackwardLink);
  Descriptor^.Kind := Kind;
  Descriptor^.Height := Height;
  Descriptor^.RecordCount := BigEndian16(Word(Count));
  Offset := SizeOf(TNodeDescriptor);
  for Index := 0 to LongInt(Count) - 1 do
  begin
    WriteBigEndian16(Buffer + Tree.NodeSize - 2 * (Index + 1), Word(Offset));
    MoveMemory(@Buffer[Offset], ListRecord(List, First + Index), List.Lengths[First + Index]);
    Inc(Offset, List.Lengths[First + Index]);
  end;
  WriteBigEndian16(Buffer + Tree.NodeSize - 2 * (Count + 1), Word(Offset));
end;

{ --- Nodes on disk ----------------------------------------------------------- }

function WriteNode(Volume: PVolume; constref Tree: THfsTree; Number: LongWord; Buffer: PByte): TFileSystemStatus;
begin
  Result := WriteForkMetadata(Volume, Tree.Fork, QWord(Number) * Tree.NodeSize, Tree.NodeSize, Buffer);
end;

{ Reads node Number without checking it (the header and map nodes). }
function ReadRawNode(Volume: PVolume; constref Tree: THfsTree; Number: LongWord; Buffer: PByte): TFileSystemStatus;
begin
  if QWord(Number + 1) * Tree.NodeSize > Tree.Fork.LogicalSize then
    Exit(StatusCorrupted);
  Result := ReadForkBytes(Volume, Tree.Fork, QWord(Number) * Tree.NodeSize, Tree.NodeSize, Buffer);
end;

function WriteTreeHeader(Volume: PVolume; var Tree: THfsTree): TFileSystemStatus;
var
  Buffer: PByte;
  Header: PHeaderRecord;
begin
  Buffer := AllocateNodeBuffer(Tree);
  if Buffer = nil then
    Exit(StatusOutOfMemory);
  Result := ReadRawNode(Volume, Tree, 0, Buffer);
  if Result = StatusSuccess then
  begin
    Header := PHeaderRecord(Buffer + SizeOf(TNodeDescriptor));
    Header^.TreeDepth := BigEndian16(Tree.Depth);
    Header^.RootNode := BigEndian32(Tree.RootNode);
    Header^.LeafRecords := BigEndian32(Tree.LeafRecords);
    Header^.FirstLeafNode := BigEndian32(Tree.FirstLeafNode);
    Header^.LastLeafNode := BigEndian32(Tree.LastLeafNode);
    Header^.TotalNodes := BigEndian32(Tree.TotalNodes);
    Header^.FreeNodes := BigEndian32(Tree.FreeNodes);
    Result := WriteNode(Volume, Tree, 0, Buffer);
  end;
  FreeKernelMemory(Buffer);
  Tree.HeaderChanged := False;
end;

{ The map record of a header node (record 2) or map node (record 0). }
function MapRecord(constref Tree: THfsTree; Buffer: PByte; out Bits: PByte; out BitCount: LongWord): Boolean;
var
  Index: LongInt;
  RecordLength: LongWord;
begin
  if NodeKind(Buffer) = NodeKindHeader then
    Index := 2
  else
    Index := 0;
  Result := (LongInt(NodeRecordCount(Buffer)) > Index) and NodeRecord(Tree, Buffer, Index, Bits, RecordLength);
  BitCount := RecordLength * 8;
end;

{ Sets (Used) or clears the map bit of node Number. }
function MarkNode(Volume: PVolume; var Tree: THfsTree; Number: LongWord; Used: Boolean; Buffer: PByte): TFileSystemStatus;
var
  MapNode: LongWord;
  Base: LongWord;
  Bits: PByte;
  BitCount: LongWord;
  Steps: LongWord;
  Mask: Byte;
begin
  MapNode := 0;
  Base := 0;
  Steps := 0;
  repeat
    Result := ReadRawNode(Volume, Tree, MapNode, Buffer);
    if Result <> StatusSuccess then
      Exit;
    if not MapRecord(Tree, Buffer, Bits, BitCount) then
      Exit(StatusCorrupted);
    if Number < Base + BitCount then
    begin
      Mask := $80 shr ((Number - Base) and 7);
      if Used then
        Bits[(Number - Base) shr 3] := Bits[(Number - Base) shr 3] or Mask
      else
        Bits[(Number - Base) shr 3] := Bits[(Number - Base) shr 3] and not Mask;
      Exit(WriteNode(Volume, Tree, MapNode, Buffer));
    end;
    Inc(Base, BitCount);
    MapNode := NodeForwardLink(Buffer);
    Inc(Steps);
  until (MapNode = 0) or (Steps > Tree.TotalNodes);
  Result := StatusNoSpace;
end;

{ The first node the map says is free (below TotalNodes); False if none. }
function FindFreeNode(Volume: PVolume; constref Tree: THfsTree; Buffer: PByte; out Number: LongWord;
  out Status: TFileSystemStatus): Boolean;
var
  MapNode: LongWord;
  Base, Bit: LongWord;
  Bits: PByte;
  BitCount: LongWord;
  Steps: LongWord;
begin
  Number := 0;
  MapNode := 0;
  Base := 0;
  Steps := 0;
  Result := False;
  repeat
    Status := ReadRawNode(Volume, Tree, MapNode, Buffer);
    if Status <> StatusSuccess then
      Exit;
    if not MapRecord(Tree, Buffer, Bits, BitCount) then
    begin
      Status := StatusCorrupted;
      Exit;
    end;
    Bit := 0;
    while (Bit < BitCount) and (Base + Bit < Tree.TotalNodes) do
    begin
      if ((Bit and 7) = 0) and (Bits[Bit shr 3] = $FF) then
      begin
        Inc(Bit, 8);
        Continue;
      end;
      if (Bits[Bit shr 3] and ($80 shr (Bit and 7))) = 0 then
      begin
        Number := Base + Bit;
        Exit(True);
      end;
      Inc(Bit);
    end;
    Inc(Base, BitCount);
    MapNode := NodeForwardLink(Buffer);
    Inc(Steps);
  until (MapNode = 0) or (Base >= Tree.TotalNodes) or (Steps > Tree.TotalNodes);
  Status := StatusSuccess;
end;

{ The bits the map of the tree has room for. }
function MapCapacity(Volume: PVolume; constref Tree: THfsTree; Buffer: PByte; out Capacity: LongWord): TFileSystemStatus;
var
  MapNode: LongWord;
  Bits: PByte;
  BitCount: LongWord;
  Steps: LongWord;
begin
  Capacity := 0;
  MapNode := 0;
  Steps := 0;
  repeat
    Result := ReadRawNode(Volume, Tree, MapNode, Buffer);
    if Result <> StatusSuccess then
      Exit;
    if not MapRecord(Tree, Buffer, Bits, BitCount) then
      Exit(StatusCorrupted);
    Inc(Capacity, BitCount);
    MapNode := NodeForwardLink(Buffer);
    Inc(Steps);
  until (MapNode = 0) or (Steps > Tree.TotalNodes);
end;

{ Stores a special file's fork in the volume header. }
procedure StoreSpecialFork(Volume: PVolume; constref Tree: THfsTree);
var
  Hfs: PHfsVolume;
begin
  Hfs := HfsDataOf(Volume);
  case Tree.Kind of
    TreeCatalog: StoreForkRecord(Tree.Fork, Hfs^.Header.CatalogFile);
    TreeExtents: StoreForkRecord(Tree.Fork, Hfs^.Header.ExtentsFile);
    TreeAttributes: StoreForkRecord(Tree.Fork, Hfs^.Header.AttributesFile);
  end;
  Hfs^.HeaderChanged := True;
end;

{ Grows the tree file by its clump (new nodes zeroed). }
function GrowTree(Volume: PVolume; var Tree: THfsTree; Buffer: PByte): TFileSystemStatus;
var
  Hfs: PHfsVolume;
  Capacity: LongWord;
  OldBlocks, AddedBlocks: LongWord;
  OldSize, NewSize: QWord;
  NewNodes: QWord;
  Block, Volumeblock, Run: QWord;
begin
  Hfs := HfsDataOf(Volume);
  Result := MapCapacity(Volume, Tree, Buffer, Capacity);
  if Result <> StatusSuccess then
    Exit;
  AddedBlocks := Tree.Fork.ClumpSize shr Hfs^.BlockShift;
  if (QWord(AddedBlocks) shl Hfs^.BlockShift) < Tree.NodeSize then
    AddedBlocks := (Tree.NodeSize + Hfs^.BlockSize - 1) shr Hfs^.BlockShift;
  if AddedBlocks = 0 then
    AddedBlocks := 1;
  OldBlocks := Tree.Fork.TotalBlocks;
  OldSize := Tree.Fork.LogicalSize;
  NewSize := QWord(OldBlocks + AddedBlocks) shl Hfs^.BlockShift;
  NewNodes := NewSize div Tree.NodeSize;
  { TODO: add map nodes; until then a tree does not outgrow its map. }
  if NewNodes > Capacity then
  begin
    NewNodes := Capacity;
    NewSize := NewNodes * Tree.NodeSize;
    AddedBlocks := LongWord((NewSize + Hfs^.BlockSize - 1) shr Hfs^.BlockShift) - OldBlocks;
    if (NewNodes <= Tree.TotalNodes) or (AddedBlocks = 0) then
      Exit(StatusNoSpace);
  end;
  Result := ResizeFork(Volume, Tree.Fork, OldBlocks + AddedBlocks);
  if Result <> StatusSuccess then
    Exit;
  Tree.Fork.LogicalSize := NewNodes * Tree.NodeSize;
  { The new space is zeroed straight on the disk: it was free, so
    nothing a replay restores refers to it. }
  Block := OldSize shr Hfs^.BlockShift;
  while Block < Tree.Fork.TotalBlocks do
  begin
    if not MapForkBlock(Tree.Fork, Block, Volumeblock, Run) then
      Exit(StatusCorrupted);
    if not WriteDataZeros(Volume, BlockOffset(Hfs, Volumeblock), Run shl Hfs^.BlockShift) then
      Exit(StatusIoError);
    Inc(Block, Run);
  end;
  Inc(Tree.FreeNodes, LongWord(NewNodes) - Tree.TotalNodes);
  Tree.TotalNodes := LongWord(NewNodes);
  StoreSpecialFork(Volume, Tree);
  Result := StatusSuccess;
end;

function AllocateTreeNode(Volume: PVolume; var Tree: THfsTree; out Number: LongWord): TFileSystemStatus;
var
  Buffer: PByte;
begin
  Number := 0;
  Buffer := AllocateNodeBuffer(Tree);
  if Buffer = nil then
    Exit(StatusOutOfMemory);
  if not FindFreeNode(Volume, Tree, Buffer, Number, Result) and (Result = StatusSuccess) then
  begin
    Result := GrowTree(Volume, Tree, Buffer);
    if (Result = StatusSuccess) and not FindFreeNode(Volume, Tree, Buffer, Number, Result) and
       (Result = StatusSuccess) then
      Result := StatusNoSpace;
  end;
  if Result = StatusSuccess then
    Result := MarkNode(Volume, Tree, Number, True, Buffer);
  if Result = StatusSuccess then
  begin
    Dec(Tree.FreeNodes);
    Tree.HeaderChanged := True;
  end;
  FreeKernelMemory(Buffer);
end;

function FreeTreeNode(Volume: PVolume; var Tree: THfsTree; Number: LongWord): TFileSystemStatus;
var
  Buffer: PByte;
begin
  Buffer := AllocateNodeBuffer(Tree);
  if Buffer = nil then
    Exit(StatusOutOfMemory);
  Result := MarkNode(Volume, Tree, Number, False, Buffer);
  if Result = StatusSuccess then
  begin
    ZeroMemory(Buffer, Tree.NodeSize);
    Result := WriteNode(Volume, Tree, Number, Buffer);
    Inc(Tree.FreeNodes);
    Tree.HeaderChanged := True;
  end;
  FreeKernelMemory(Buffer);
end;

{ Sets the backward (Backward) or forward link of node Number. }
function SetNodeLink(Volume: PVolume; constref Tree: THfsTree; Number: LongWord; Backward: Boolean; Value: LongWord;
  Buffer: PByte): TFileSystemStatus;
begin
  if Number = 0 then
    Exit(StatusSuccess);
  Result := ReadTreeNode(Volume, Tree, Number, Buffer);
  if Result <> StatusSuccess then
    Exit;
  if Backward then
    PNodeDescriptor(Buffer)^.BackwardLink := BigEndian32(Value)
  else
    PNodeDescriptor(Buffer)^.ForwardLink := BigEndian32(Value);
  Result := WriteNode(Volume, Tree, Number, Buffer);
end;

{ --- Index records ------------------------------------------------------------- }

{ The index record for a node whose first record is FirstRecord: its key
  (all of it where index keys vary, else padded to the longest key) and
  the node's number. }
function BuildIndexRecord(constref Tree: THfsTree; FirstRecord: PByte; Child: LongWord; Output: PByte): LongWord;
var
  KeySize: LongWord;
begin
  KeySize := LongWord(ReadBigEndian16(FirstRecord)) + 2;
  if (Tree.Attributes and BTreeVariableIndexKeys) <> 0 then
  begin
    MoveMemory(Output, FirstRecord, KeySize);
    Result := KeySize;
    if (Result and 1) <> 0 then
    begin
      Output[Result] := 0;
      Inc(Result);
    end;
  end
  else
  begin
    ZeroMemory(Output, Tree.MaximumKeyLength + 2);
    MoveMemory(Output, FirstRecord, KeySize);
    WriteBigEndian16(Output, Tree.MaximumKeyLength);
    Result := Tree.MaximumKeyLength + 2;
  end;
  WriteBigEndian32(Output + Result, Child);
  Inc(Result, 4);
end;

{ --- Storing a changed node and its ancestors ----------------------------------- }

{ Where the records fit best in two nodes: the first record of the
  second. 0 when no split fits. }
function SplitPoint(constref Tree: THfsTree; constref List: TRecordList): LongWord;
var
  Index: LongInt;
  Left, Right, Best, Difference: LongWord;
begin
  Result := 0;
  Best := High(LongWord);
  for Index := 1 to LongInt(List.Count) - 1 do
  begin
    Left := ListBytes(List, 0, Index);
    Right := ListBytes(List, Index, List.Count - Index);
    if (Left > Tree.NodeSize) or (Right > Tree.NodeSize) then
      Continue;
    if Left > Right then
      Difference := Left - Right
    else
      Difference := Right - Left;
    if Difference < Best then
    begin
      Best := Difference;
      Result := Index;
    end;
  end;
end;

{ Stores List as the records of the node at Level of Position (and up
  the path). FirstKeyChanged: the node's first key is not the one its
  parent holds. }
function StoreLevels(Volume: PVolume; var Tree: THfsTree; var Position: TTreePosition; var List: TRecordList;
  FirstKeyChanged: Boolean): TFileSystemStatus;
var
  Level: LongInt;
  Node, NewNode, NewRoot: LongWord;
  Height: Byte;
  Kind: ShortInt;
  Buffer, Scratch: PByte;
  ForwardLink, BackwardLink: LongWord;
  Split, Removed: Boolean;
  At: LongWord;
  IndexRecord: array[0..MaximumCatalogKeyLength + 8] of Byte;
  IndexLength: LongWord;
  ParentList: TRecordList;
  ParentIndex: LongWord;
  ParentFirstChanged: Boolean;
  Child: LongWord;
  RecordStart: PByte;
  RecordLength: LongWord;
  Index: LongInt;
begin
  Buffer := AllocateNodeBuffer(Tree);
  Scratch := AllocateNodeBuffer(Tree);
  if (Buffer = nil) or (Scratch = nil) or not InitializeList(ParentList, Tree.NodeSize) then
  begin
    FreeKernelMemory(Buffer);
    FreeKernelMemory(Scratch);
    FreeList(ParentList);
    Exit(StatusOutOfMemory);
  end;
  Result := StatusSuccess;
  Level := Position.Depth - 1;
  while Level >= 0 do
  begin
    Node := Position.Path[Level].Node;
    Height := Tree.Depth - Level;
    if Height = 1 then
      Kind := NodeKindLeaf
    else
      Kind := NodeKindIndex;
    Result := ReadTreeNode(Volume, Tree, Node, Buffer);
    if Result <> StatusSuccess then
      Break;
    ForwardLink := NodeForwardLink(Buffer);
    BackwardLink := BigEndian32(PNodeDescriptor(Buffer)^.BackwardLink);
    Removed := List.Count = 0;
    Split := not Removed and (ListBytes(List, 0, List.Count) > Tree.NodeSize);
    NewNode := 0;
    At := 0;
    if Removed then
    begin
      Result := SetNodeLink(Volume, Tree, BackwardLink, False, ForwardLink, Scratch);
      if Result = StatusSuccess then
        Result := SetNodeLink(Volume, Tree, ForwardLink, True, BackwardLink, Scratch);
      if Kind = NodeKindLeaf then
      begin
        if Tree.FirstLeafNode = Node then
          Tree.FirstLeafNode := ForwardLink;
        if Tree.LastLeafNode = Node then
          Tree.LastLeafNode := BackwardLink;
      end;
      if Result = StatusSuccess then
        Result := FreeTreeNode(Volume, Tree, Node);
    end
    else if Split then
    begin
      At := SplitPoint(Tree, List);
      if At = 0 then
        Result := StatusUnsupported;
      if Result = StatusSuccess then
        Result := AllocateTreeNode(Volume, Tree, NewNode);
      if Result = StatusSuccess then
      begin
        FillNode(Tree, List, 0, At, Buffer, Kind, Height, NewNode, BackwardLink);
        Result := WriteNode(Volume, Tree, Node, Buffer);
      end;
      if Result = StatusSuccess then
      begin
        FillNode(Tree, List, At, List.Count - At, Buffer, Kind, Height, ForwardLink, Node);
        Result := WriteNode(Volume, Tree, NewNode, Buffer);
      end;
      if Result = StatusSuccess then
        Result := SetNodeLink(Volume, Tree, ForwardLink, True, NewNode, Scratch);
      if (Kind = NodeKindLeaf) and (Tree.LastLeafNode = Node) then
        Tree.LastLeafNode := NewNode;
    end
    else
    begin
      FillNode(Tree, List, 0, List.Count, Buffer, Kind, Height, ForwardLink, BackwardLink);
      Result := WriteNode(Volume, Tree, Node, Buffer);
    end;
    if Result <> StatusSuccess then
      Break;

    if Level = 0 then
    begin
      if Removed then
      begin
        Tree.Depth := 0;
        Tree.RootNode := 0;
        Tree.FirstLeafNode := 0;
        Tree.LastLeafNode := 0;
      end
      else if Split then
      begin
        { A new root above the two halves. }
        Result := AllocateTreeNode(Volume, Tree, NewRoot);
        if Result <> StatusSuccess then
          Break;
        ParentList.Count := 0;
        ParentList.Used := 0;
        IndexLength := BuildIndexRecord(Tree, ListRecord(List, 0), Node, @IndexRecord[0]);
        ListInsert(ParentList, 0, @IndexRecord[0], IndexLength);
        IndexLength := BuildIndexRecord(Tree, ListRecord(List, At), NewNode, @IndexRecord[0]);
        ListInsert(ParentList, 1, @IndexRecord[0], IndexLength);
        FillNode(Tree, ParentList, 0, 2, Buffer, NodeKindIndex, Height + 1, 0, 0);
        Result := WriteNode(Volume, Tree, NewRoot, Buffer);
        Tree.RootNode := NewRoot;
        Inc(Tree.Depth);
      end;
      Break;
    end;

    { The parent's records for this node. }
    Result := ReadTreeNode(Volume, Tree, Position.Path[Level - 1].Node, Buffer);
    if (Result = StatusSuccess) and not LoadList(Tree, Buffer, ParentList) then
      Result := StatusCorrupted;
    if Result <> StatusSuccess then
      Break;
    ParentIndex := Position.Path[Level - 1].Index;
    if ParentIndex >= ParentList.Count then
    begin
      Result := StatusCorrupted;
      Break;
    end;
    ParentFirstChanged := False;
    if Removed then
    begin
      ListRemove(ParentList, ParentIndex);
      ParentFirstChanged := (ParentIndex = 0) and (ParentList.Count > 0);
    end
    else
    begin
      if FirstKeyChanged then
      begin
        IndexLength := BuildIndexRecord(Tree, ListRecord(List, 0), Node, @IndexRecord[0]);
        ListRemove(ParentList, ParentIndex);
        if not ListInsert(ParentList, ParentIndex, @IndexRecord[0], IndexLength) then
          Result := StatusNoSpace;
        ParentFirstChanged := ParentIndex = 0;
      end;
      if Split then
      begin
        IndexLength := BuildIndexRecord(Tree, ListRecord(List, At), NewNode, @IndexRecord[0]);
        if not ListInsert(ParentList, ParentIndex + 1, @IndexRecord[0], IndexLength) then
          Result := StatusNoSpace;
      end;
      if not FirstKeyChanged and not Split then
        Break;
    end;
    if Result <> StatusSuccess then
      Break;
    { Up a level, with the parent's records. }
    List.Count := 0;
    List.Used := 0;
    for Index := 0 to LongInt(ParentList.Count) - 1 do
      ListInsert(List, Index, ListRecord(ParentList, Index), ParentList.Lengths[Index]);
    FirstKeyChanged := ParentFirstChanged;
    Dec(Level);
  end;

  { A root index node with one child gives way to it. }
  while (Result = StatusSuccess) and (Tree.Depth > 1) do
  begin
    Result := ReadTreeNode(Volume, Tree, Tree.RootNode, Buffer);
    if Result <> StatusSuccess then
      Break;
    if NodeRecordCount(Buffer) <> 1 then
      Break;
    if not NodeRecord(Tree, Buffer, 0, RecordStart, RecordLength) or
       not IndexRecordChild(Tree, Buffer, RecordStart, RecordLength, Child) then
    begin
      Result := StatusCorrupted;
      Break;
    end;
    Result := FreeTreeNode(Volume, Tree, Tree.RootNode);
    Tree.RootNode := Child;
    Dec(Tree.Depth);
  end;
  FreeList(ParentList);
  FreeKernelMemory(Buffer);
  FreeKernelMemory(Scratch);
  if Result = StatusSuccess then
    Result := WriteTreeHeader(Volume, Tree);
end;

{ --- Operations --------------------------------------------------------------- }

function KeySizeOf(Key: PByte): LongWord; inline;
begin
  Result := LongWord(ReadBigEndian16(Key)) + 2;
  if (Result and 1) <> 0 then
    Inc(Result);
end;

function InsertTreeRecord(Volume: PVolume; var Tree: THfsTree; Key: PByte; Data: Pointer;
  DataLength: LongWord): TFileSystemStatus;
var
  Buffer: PByte;
  Position: TTreePosition;
  List: TRecordList;
  RecordData: PByte;
  RecordLength: LongWord;
  Root: LongWord;
begin
  RecordLength := KeySizeOf(Key) + DataLength;
  { Any two records must fit in a node. }
  if SizeOf(TNodeDescriptor) + 6 + 2 * RecordLength > Tree.NodeSize then
    Exit(StatusUnsupported);
  Buffer := AllocateNodeBuffer(Tree);
  RecordData := PByte(AllocateKernelMemory(RecordLength));
  if (Buffer = nil) or (RecordData = nil) or not InitializeList(List, Tree.NodeSize) then
  begin
    FreeKernelMemory(Buffer);
    FreeKernelMemory(RecordData);
    FreeList(List);
    Exit(StatusOutOfMemory);
  end;
  ZeroMemory(RecordData, KeySizeOf(Key));
  MoveMemory(RecordData, Key, LongWord(ReadBigEndian16(Key)) + 2);
  MoveMemory(@RecordData[KeySizeOf(Key)], Data, DataLength);
  Result := SearchTree(Volume, Tree, Key, Buffer, Position);
  if Result = StatusNotFound then
  begin
    { The first record: a root leaf. }
    Result := AllocateTreeNode(Volume, Tree, Root);
    if Result = StatusSuccess then
    begin
      ListInsert(List, 0, RecordData, RecordLength);
      FillNode(Tree, List, 0, 1, Buffer, NodeKindLeaf, 1, 0, 0);
      Result := WriteNode(Volume, Tree, Root, Buffer);
    end;
    if Result = StatusSuccess then
    begin
      Tree.Depth := 1;
      Tree.RootNode := Root;
      Tree.FirstLeafNode := Root;
      Tree.LastLeafNode := Root;
      Tree.LeafRecords := 1;
      Result := WriteTreeHeader(Volume, Tree);
    end;
  end
  else if Result = StatusSuccess then
  begin
    if Position.Found then
      Result := StatusAlreadyExists
    else if not LoadList(Tree, Buffer, List) or
            not ListInsert(List, LongWord(Position.Index), RecordData, RecordLength) then
      Result := StatusCorrupted
    else
    begin
      Inc(Tree.LeafRecords);
      Result := StoreLevels(Volume, Tree, Position, List, Position.Index = 0);
    end;
  end;
  FreeList(List);
  FreeKernelMemory(RecordData);
  FreeKernelMemory(Buffer);
end;

function DeleteTreeRecord(Volume: PVolume; var Tree: THfsTree; Key: PByte): TFileSystemStatus;
var
  Buffer: PByte;
  Position: TTreePosition;
  List: TRecordList;
begin
  Buffer := AllocateNodeBuffer(Tree);
  if (Buffer = nil) or not InitializeList(List, Tree.NodeSize) then
  begin
    FreeKernelMemory(Buffer);
    FreeList(List);
    Exit(StatusOutOfMemory);
  end;
  Result := SearchTree(Volume, Tree, Key, Buffer, Position);
  if (Result = StatusSuccess) and not Position.Found then
    Result := StatusNotFound;
  if Result = StatusSuccess then
  begin
    if not LoadList(Tree, Buffer, List) then
      Result := StatusCorrupted
    else
    begin
      ListRemove(List, LongWord(Position.Index));
      if Tree.LeafRecords > 0 then
        Dec(Tree.LeafRecords);
      Result := StoreLevels(Volume, Tree, Position, List, (Position.Index = 0) and (List.Count > 0));
    end;
  end;
  FreeList(List);
  FreeKernelMemory(Buffer);
end;

function ReplaceTreeRecord(Volume: PVolume; var Tree: THfsTree; Key: PByte; Data: Pointer;
  DataLength: LongWord): TFileSystemStatus;
var
  Buffer: PByte;
  Position: TTreePosition;
  RecordStart: PByte;
  RecordLength, KeySize: LongWord;
begin
  Buffer := AllocateNodeBuffer(Tree);
  if Buffer = nil then
    Exit(StatusOutOfMemory);
  Result := SearchTree(Volume, Tree, Key, Buffer, Position);
  if (Result = StatusSuccess) and not Position.Found then
    Result := StatusNotFound;
  if (Result = StatusSuccess) and
     (not NodeRecord(Tree, Buffer, Position.Index, RecordStart, RecordLength) or
      not RecordKeySize(Tree, Buffer, RecordStart, RecordLength, KeySize)) then
    Result := StatusCorrupted;
  if Result = StatusSuccess then
  begin
    if RecordLength - KeySize = DataLength then
    begin
      MoveMemory(@RecordStart[KeySize], Data, DataLength);
      Result := WriteNode(Volume, Tree, Position.Node, Buffer);
    end
    else
    begin
      Result := DeleteTreeRecord(Volume, Tree, Key);
      if Result = StatusSuccess then
        Result := InsertTreeRecord(Volume, Tree, Key, Data, DataLength);
    end;
  end;
  FreeKernelMemory(Buffer);
end;

end.
