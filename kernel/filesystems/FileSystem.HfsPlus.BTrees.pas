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
  Reading the B-trees of HFS+ (TN1150 "B-Trees"): the catalog, the
  extents overflow file and the attributes file.

  A tree is a file of equal nodes; node 0 holds the header record. Each
  node starts with a descriptor and ends with the offsets of its
  records (from the end backwards, one more than there are records:
  where the free space starts). Index records are a key and the number
  of the child whose smallest key it is; leaf records a key and data;
  leaves are chained in key order. Keys are compared as each tree
  orders them: catalog keys by parent and name (FastUnicodeCompare, or
  units on case-sensitive HFSX), extent keys by file, fork and first
  block, attribute keys by file, name (units) and first block.

  Every node read is checked: its kind and height, record offsets
  within the node and in order, keys within their records. A search
  keeps the path it took, for the changes FileSystem.HfsPlus.BTreeEdit
  makes.
}
unit FileSystem.HfsPlus.BTrees;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types,
  FileSystem.HfsPlus.Structures,
  FileSystem.HfsPlus.Volume;

const
  MaximumTreeDepth = 16;
  MinimumNodeSize = 512;
  MaximumNodeSize = 32768;

type
  TTreeLevel = record
    Node: LongWord;
    { The record followed down (index nodes) or found (the leaf). }
    Index: LongInt;
  end;

  { Where a search ended: the leaf and the record with the key, or the
    record before which it would go (Found False). Path[0] is the
    root, Path[Depth - 1] the leaf. }
  TTreePosition = record
    Path: array[0..MaximumTreeDepth - 1] of TTreeLevel;
    Depth: LongInt;
    Node: LongWord;
    Index: LongInt;
    Found: Boolean;
  end;

{ Reads the header node and fills in the tree. }
function LoadTreeHeader(Volume: PVolume; var Tree: THfsTree): TFileSystemStatus;

{ A buffer for one node of Tree from the heap, or nil. }
function AllocateNodeBuffer(constref Tree: THfsTree): PByte;

{ Reads and checks node NodeNumber. }
function ReadTreeNode(Volume: PVolume; constref Tree: THfsTree; NodeNumber: LongWord; Buffer: PByte): TFileSystemStatus;

{ The descriptor of a node in Buffer (host order copies). }
function NodeKind(Buffer: PByte): ShortInt; inline;
function NodeHeight(Buffer: PByte): Byte; inline;
function NodeRecordCount(Buffer: PByte): Word; inline;
function NodeForwardLink(Buffer: PByte): LongWord; inline;

{ Record Index of a checked node: where it starts and how long it is. }
function NodeRecord(constref Tree: THfsTree; Buffer: PByte; Index: LongInt; out RecordStart: PByte;
  out RecordLength: LongWord): Boolean;
{ The size of a record's key (with its length field) and where the
  record's data starts; False if the key does not fit the record. }
function RecordKeySize(constref Tree: THfsTree; Buffer: PByte; RecordStart: PByte; RecordLength: LongWord;
  out KeySize: LongWord): Boolean;
{ The child number of an index record. }
function IndexRecordChild(constref Tree: THfsTree; Buffer: PByte; RecordStart: PByte; RecordLength: LongWord;
  out Child: LongWord): Boolean;

{ Orders two keys (each a record start: its key length first) as the
  tree orders them. }
function CompareTreeKeys(Hfs: PHfsVolume; constref Tree: THfsTree; First, Second: PByte): Integer;

{ Searches for Key (in on-disk form). Buffer (a node buffer) holds the
  leaf afterwards. StatusNotFound only for an empty tree. }
function SearchTree(Volume: PVolume; constref Tree: THfsTree; Key: PByte; Buffer: PByte;
  out Position: TTreePosition): TFileSystemStatus;

{ Moves Position to the next leaf record (reading the next leaf into
  Buffer when needed); StatusEndOfDirectory past the last one. }
function NextTreeRecord(Volume: PVolume; constref Tree: THfsTree; Buffer: PByte;
  var Position: TTreePosition): TFileSystemStatus;

{ --- Keys ------------------------------------------------------------- }

{ A catalog key for Name (UTF-16 in host order) in folder ParentId. }
procedure BuildCatalogKey(out Key: TCatalogKey; ParentId: LongWord; Name: PWord; NameLength: LongWord);
procedure BuildExtentKey(out Key: TExtentKey; FileId: LongWord; ForkType: Byte; StartBlock: LongWord);
procedure BuildAttributeKey(out Key: TAttributeKey; FileId: LongWord; Name: PWord; NameLength: LongWord;
  StartBlock: LongWord);
{ The parent and the name (host order, into Name: 255 units of room) of
  a catalog key in a record. False if malformed. }
function ReadCatalogKey(RecordStart: PByte; RecordLength: LongWord; out ParentId: LongWord; Name: PWord;
  out NameLength: LongWord): Boolean;

{ --- Forks ------------------------------------------------------------ }

{ Adds the extents of the overflow file to Fork (which holds those of
  its catalog record) until it maps TotalBlocks. }
function LoadOverflowExtents(Volume: PVolume; var Fork: THfsFork): TFileSystemStatus;

implementation

uses
  Runtime.Memory,
  Runtime.AppleUnicode,
  Memory.KernelHeap;

function NodeKind(Buffer: PByte): ShortInt; inline;
begin
  Result := PNodeDescriptor(Buffer)^.Kind;
end;

function NodeHeight(Buffer: PByte): Byte; inline;
begin
  Result := PNodeDescriptor(Buffer)^.Height;
end;

function NodeRecordCount(Buffer: PByte): Word; inline;
begin
  Result := BigEndian16(PNodeDescriptor(Buffer)^.RecordCount);
end;

function NodeForwardLink(Buffer: PByte): LongWord; inline;
begin
  Result := BigEndian32(PNodeDescriptor(Buffer)^.ForwardLink);
end;

function AllocateNodeBuffer(constref Tree: THfsTree): PByte;
begin
  Result := PByte(AllocateKernelMemory(Tree.NodeSize));
end;

function RecordOffset(constref Tree: THfsTree; Buffer: PByte; Index: LongInt): LongWord; inline;
begin
  Result := ReadBigEndian16(Buffer + Tree.NodeSize - 2 * LongWord(Index + 1));
end;

function NodeIsSound(constref Tree: THfsTree; Buffer: PByte): Boolean;
var
  Count: LongWord;
  Index: LongInt;
  Previous, Current: LongWord;
begin
  Result := False;
  Count := NodeRecordCount(Buffer);
  if (SizeOf(TNodeDescriptor) + 2 * (Count + 1) > Tree.NodeSize) then
    Exit;
  case NodeKind(Buffer) of
    NodeKindLeaf, NodeKindIndex, NodeKindHeader, NodeKindMap: ;
  else
    Exit;
  end;
  Previous := SizeOf(TNodeDescriptor);
  if RecordOffset(Tree, Buffer, 0) <> Previous then
    Exit;
  for Index := 1 to LongInt(Count) do
  begin
    Current := RecordOffset(Tree, Buffer, Index);
    if (Current < Previous) or (Current > Tree.NodeSize - 2 * (Count + 1)) then
      Exit;
    Previous := Current;
  end;
  Result := True;
end;

function ReadTreeNode(Volume: PVolume; constref Tree: THfsTree; NodeNumber: LongWord; Buffer: PByte): TFileSystemStatus;
begin
  if (NodeNumber >= Tree.TotalNodes) and (Tree.TotalNodes <> 0) then
    Exit(StatusCorrupted);
  if QWord(NodeNumber + 1) * Tree.NodeSize > Tree.Fork.LogicalSize then
    Exit(StatusCorrupted);
  Result := ReadForkBytes(Volume, Tree.Fork, QWord(NodeNumber) * Tree.NodeSize, Tree.NodeSize, Buffer);
  if (Result = StatusSuccess) and not NodeIsSound(Tree, Buffer) then
    Result := StatusCorrupted;
end;

function NodeRecord(constref Tree: THfsTree; Buffer: PByte; Index: LongInt; out RecordStart: PByte;
  out RecordLength: LongWord): Boolean;
var
  Start, Finish: LongWord;
begin
  RecordStart := nil;
  RecordLength := 0;
  if (Index < 0) or (Index >= LongInt(NodeRecordCount(Buffer))) then
    Exit(False);
  Start := RecordOffset(Tree, Buffer, Index);
  Finish := RecordOffset(Tree, Buffer, Index + 1);
  RecordStart := Buffer + Start;
  RecordLength := Finish - Start;
  Result := True;
end;

function RecordKeySize(constref Tree: THfsTree; Buffer: PByte; RecordStart: PByte; RecordLength: LongWord;
  out KeySize: LongWord): Boolean;
begin
  KeySize := 0;
  if RecordLength < 2 then
    Exit(False);
  if (NodeKind(Buffer) = NodeKindIndex) and ((Tree.Attributes and BTreeVariableIndexKeys) = 0) then
    KeySize := LongWord(Tree.MaximumKeyLength) + 2
  else
    KeySize := LongWord(ReadBigEndian16(RecordStart)) + 2;
  if (KeySize and 1) <> 0 then
    Inc(KeySize);
  Result := (KeySize <= RecordLength) and (ReadBigEndian16(RecordStart) <= Tree.MaximumKeyLength);
end;

function IndexRecordChild(constref Tree: THfsTree; Buffer: PByte; RecordStart: PByte; RecordLength: LongWord;
  out Child: LongWord): Boolean;
var
  KeySize: LongWord;
begin
  Child := 0;
  if not RecordKeySize(Tree, Buffer, RecordStart, RecordLength, KeySize) or (KeySize + 4 > RecordLength) then
    Exit(False);
  Child := ReadBigEndian32(RecordStart + KeySize);
  Result := Child < Tree.TotalNodes;
end;

{ --- Keys ------------------------------------------------------------- }

procedure BuildCatalogKey(out Key: TCatalogKey; ParentId: LongWord; Name: PWord; NameLength: LongWord);
var
  Index: LongWord;
begin
  if NameLength > 255 then
    NameLength := 255;
  Key.KeyLength := BigEndian16(Word(6 + 2 * NameLength));
  Key.ParentId := BigEndian32(ParentId);
  Key.NameLength := BigEndian16(Word(NameLength));
  for Index := 1 to NameLength do
    Key.Name[Index - 1] := BigEndian16(Name[Index - 1]);
end;

procedure BuildExtentKey(out Key: TExtentKey; FileId: LongWord; ForkType: Byte; StartBlock: LongWord);
begin
  Key.KeyLength := BigEndian16(ExtentKeyLength);
  Key.ForkType := ForkType;
  Key.Pad := 0;
  Key.FileId := BigEndian32(FileId);
  Key.StartBlock := BigEndian32(StartBlock);
end;

procedure BuildAttributeKey(out Key: TAttributeKey; FileId: LongWord; Name: PWord; NameLength: LongWord;
  StartBlock: LongWord);
var
  Index: LongWord;
begin
  if NameLength > MaximumAttributeNameUnits then
    NameLength := MaximumAttributeNameUnits;
  Key.KeyLength := BigEndian16(Word(12 + 2 * NameLength));
  Key.Pad := 0;
  Key.FileId := BigEndian32(FileId);
  Key.StartBlock := BigEndian32(StartBlock);
  Key.NameLength := BigEndian16(Word(NameLength));
  for Index := 1 to NameLength do
    Key.Name[Index - 1] := BigEndian16(Name[Index - 1]);
end;

function ReadCatalogKey(RecordStart: PByte; RecordLength: LongWord; out ParentId: LongWord; Name: PWord;
  out NameLength: LongWord): Boolean;
var
  KeyLength: LongWord;
  Index: LongWord;
begin
  ParentId := 0;
  NameLength := 0;
  if RecordLength < 8 then
    Exit(False);
  KeyLength := ReadBigEndian16(RecordStart);
  ParentId := ReadBigEndian32(RecordStart + 2);
  NameLength := ReadBigEndian16(RecordStart + 6);
  if (NameLength > 255) or (KeyLength < 6 + 2 * NameLength) or (KeyLength + 2 > RecordLength) then
    Exit(False);
  for Index := 1 to NameLength do
    Name[Index - 1] := ReadBigEndian16(RecordStart + 8 + 2 * (Index - 1));
  Result := True;
end;

function CompareNumbers(First, Second: QWord): Integer; inline;
begin
  if First < Second then
    Result := -1
  else if First > Second then
    Result := 1
  else
    Result := 0;
end;

{ Name units of a key as host order words; at most Capacity. }
function KeyNameUnits(Source: PByte; Count: LongWord; Units: PWord): LongWord;
var
  Index: LongWord;
begin
  for Index := 1 to Count do
    Units[Index - 1] := ReadBigEndian16(Source + 2 * (Index - 1));
  Result := Count;
end;

function CompareCatalogKeys(Hfs: PHfsVolume; First, Second: PByte): Integer;
var
  FirstUnits, SecondUnits: array[0..254] of Word;
  FirstCount, SecondCount: LongWord;
begin
  Result := CompareNumbers(ReadBigEndian32(First + 2), ReadBigEndian32(Second + 2));
  if Result <> 0 then
    Exit;
  FirstCount := ReadBigEndian16(First + 6);
  SecondCount := ReadBigEndian16(Second + 6);
  if FirstCount > 255 then
    FirstCount := 255;
  if SecondCount > 255 then
    SecondCount := 255;
  { Keys shorter than their names are cut to their length. }
  if 6 + 2 * FirstCount > ReadBigEndian16(First) then
    FirstCount := (ReadBigEndian16(First) - 6) div 2;
  if 6 + 2 * SecondCount > ReadBigEndian16(Second) then
    SecondCount := (ReadBigEndian16(Second) - 6) div 2;
  KeyNameUnits(First + 8, FirstCount, @FirstUnits[0]);
  KeyNameUnits(Second + 8, SecondCount, @SecondUnits[0]);
  if Hfs^.CaseSensitive then
    Result := HfsCompareBinary(@FirstUnits[0], FirstCount, @SecondUnits[0], SecondCount)
  else
    Result := HfsCompareFolded(@FirstUnits[0], FirstCount, @SecondUnits[0], SecondCount);
end;

function CompareExtentKeys(First, Second: PByte): Integer;
begin
  Result := CompareNumbers(ReadBigEndian32(First + 4), ReadBigEndian32(Second + 4));
  if Result = 0 then
    Result := CompareNumbers(First[2], Second[2]);
  if Result = 0 then
    Result := CompareNumbers(ReadBigEndian32(First + 8), ReadBigEndian32(Second + 8));
end;

function CompareAttributeKeys(First, Second: PByte): Integer;
var
  FirstUnits, SecondUnits: array[0..MaximumAttributeNameUnits - 1] of Word;
  FirstCount, SecondCount: LongWord;
begin
  Result := CompareNumbers(ReadBigEndian32(First + 4), ReadBigEndian32(Second + 4));
  if Result <> 0 then
    Exit;
  FirstCount := ReadBigEndian16(First + 12);
  SecondCount := ReadBigEndian16(Second + 12);
  if FirstCount > MaximumAttributeNameUnits then
    FirstCount := MaximumAttributeNameUnits;
  if SecondCount > MaximumAttributeNameUnits then
    SecondCount := MaximumAttributeNameUnits;
  if 12 + 2 * FirstCount > ReadBigEndian16(First) then
    FirstCount := (ReadBigEndian16(First) - 12) div 2;
  if 12 + 2 * SecondCount > ReadBigEndian16(Second) then
    SecondCount := (ReadBigEndian16(Second) - 12) div 2;
  KeyNameUnits(First + 14, FirstCount, @FirstUnits[0]);
  KeyNameUnits(Second + 14, SecondCount, @SecondUnits[0]);
  Result := HfsCompareBinary(@FirstUnits[0], FirstCount, @SecondUnits[0], SecondCount);
  if Result = 0 then
    Result := CompareNumbers(ReadBigEndian32(First + 8), ReadBigEndian32(Second + 8));
end;

function CompareTreeKeys(Hfs: PHfsVolume; constref Tree: THfsTree; First, Second: PByte): Integer;
begin
  case Tree.Kind of
    TreeCatalog: Result := CompareCatalogKeys(Hfs, First, Second);
    TreeExtents: Result := CompareExtentKeys(First, Second);
  else
    Result := CompareAttributeKeys(First, Second);
  end;
end;

{ Whether a record's key is long enough for its tree's comparison. }
function KeyIsComparable(constref Tree: THfsTree; RecordStart: PByte; RecordLength: LongWord): Boolean;
var
  KeyLength: LongWord;
begin
  KeyLength := ReadBigEndian16(RecordStart);
  case Tree.Kind of
    TreeCatalog: Result := (KeyLength >= 6) and (RecordLength >= 8);
    TreeExtents: Result := (KeyLength >= ExtentKeyLength) and (RecordLength >= 12);
  else
    Result := (KeyLength >= 12) and (RecordLength >= 14);
  end;
  Result := Result and (KeyLength + 2 <= RecordLength);
end;

{ --- Searching -------------------------------------------------------- }

function LoadTreeHeader(Volume: PVolume; var Tree: THfsTree): TFileSystemStatus;
var
  Descriptor: TNodeDescriptor;
  Header: THeaderRecord;
begin
  if Tree.Fork.LogicalSize < SizeOf(TNodeDescriptor) + SizeOf(THeaderRecord) then
    Exit(StatusCorrupted);
  Result := ReadForkBytes(Volume, Tree.Fork, 0, SizeOf(Descriptor), @Descriptor);
  if Result = StatusSuccess then
    Result := ReadForkBytes(Volume, Tree.Fork, SizeOf(Descriptor), SizeOf(Header), @Header);
  if Result <> StatusSuccess then
    Exit;
  if Descriptor.Kind <> NodeKindHeader then
    Exit(StatusCorrupted);
  Tree.NodeSize := BigEndian16(Header.NodeSize);
  Tree.MaximumKeyLength := BigEndian16(Header.MaximumKeyLength);
  Tree.Depth := BigEndian16(Header.TreeDepth);
  Tree.RootNode := BigEndian32(Header.RootNode);
  Tree.FirstLeafNode := BigEndian32(Header.FirstLeafNode);
  Tree.LastLeafNode := BigEndian32(Header.LastLeafNode);
  Tree.LeafRecords := BigEndian32(Header.LeafRecords);
  Tree.TotalNodes := BigEndian32(Header.TotalNodes);
  Tree.FreeNodes := BigEndian32(Header.FreeNodes);
  Tree.Attributes := BigEndian32(Header.Attributes);
  Tree.KeyCompareType := Header.KeyCompareType;
  if (Tree.NodeSize < MinimumNodeSize) or (Tree.NodeSize > MaximumNodeSize) or
     ((Tree.NodeSize and (Tree.NodeSize - 1)) <> 0) then
    Exit(StatusCorrupted);
  if (QWord(Tree.TotalNodes) * Tree.NodeSize > Tree.Fork.LogicalSize) or (Tree.FreeNodes > Tree.TotalNodes) or
     (Tree.Depth > MaximumTreeDepth) or ((Tree.Depth > 0) and (Tree.RootNode = 0)) or
     (Tree.RootNode >= Tree.TotalNodes) then
    Exit(StatusCorrupted);
  if (Tree.Attributes and BTreeBigKeys) = 0 then
    Exit(StatusCorrupted);
  case Tree.Kind of
    TreeCatalog:
      if (Tree.MaximumKeyLength < 6) or (Tree.MaximumKeyLength > MaximumCatalogKeyLength) then
        Exit(StatusCorrupted);
    TreeExtents:
      if Tree.MaximumKeyLength <> ExtentKeyLength then
        Exit(StatusCorrupted);
    TreeAttributes:
      if (Tree.MaximumKeyLength < 14) or (Tree.MaximumKeyLength > MaximumAttributeKeyLength) then
        Exit(StatusCorrupted);
  end;
  Tree.HeaderChanged := False;
  Result := StatusSuccess;
end;

function SearchTree(Volume: PVolume; constref Tree: THfsTree; Key: PByte; Buffer: PByte;
  out Position: TTreePosition): TFileSystemStatus;
var
  Hfs: PHfsVolume;
  NodeNumber: LongWord;
  Level: LongInt;
  Count, Lower, Upper, Middle: LongInt;
  RecordStart: PByte;
  RecordLength: LongWord;
  Comparison: Integer;
  Chosen: LongInt;
  Child: LongWord;
  ExpectedHeight: LongInt;
begin
  Hfs := HfsDataOf(Volume);
  ZeroMemory(@Position, SizeOf(Position));
  if (Tree.Depth = 0) or (Tree.RootNode = 0) then
    Exit(StatusNotFound);
  NodeNumber := Tree.RootNode;
  ExpectedHeight := Tree.Depth;
  Level := 0;
  repeat
    if Level >= MaximumTreeDepth then
      Exit(StatusCorrupted);
    Result := ReadTreeNode(Volume, Tree, NodeNumber, Buffer);
    if Result <> StatusSuccess then
      Exit;
    if NodeHeight(Buffer) <> ExpectedHeight then
      Exit(StatusCorrupted);
    if ((ExpectedHeight = 1) and (NodeKind(Buffer) <> NodeKindLeaf)) or
       ((ExpectedHeight > 1) and (NodeKind(Buffer) <> NodeKindIndex)) then
      Exit(StatusCorrupted);
    Count := NodeRecordCount(Buffer);
    if (Count = 0) and (ExpectedHeight > 1) then
      Exit(StatusCorrupted);
    { The last record whose key is not past Key (binary search). }
    Lower := 0;
    Upper := Count - 1;
    Chosen := -1;
    Comparison := 1;
    while Lower <= Upper do
    begin
      Middle := (Lower + Upper) div 2;
      if not NodeRecord(Tree, Buffer, Middle, RecordStart, RecordLength) or
         not KeyIsComparable(Tree, RecordStart, RecordLength) then
        Exit(StatusCorrupted);
      Comparison := CompareTreeKeys(Hfs, Tree, RecordStart, Key);
      if Comparison = 0 then
      begin
        Chosen := Middle;
        Break;
      end;
      if Comparison < 0 then
      begin
        Chosen := Middle;
        Lower := Middle + 1;
      end
      else
        Upper := Middle - 1;
    end;
    Position.Path[Level].Node := NodeNumber;
    if ExpectedHeight = 1 then
    begin
      Position.Found := (Chosen >= 0) and (Comparison = 0);
      if Position.Found then
        Position.Path[Level].Index := Chosen
      else
        Position.Path[Level].Index := Chosen + 1;
      Position.Depth := Level + 1;
      Position.Node := NodeNumber;
      Position.Index := Position.Path[Level].Index;
      Exit(StatusSuccess);
    end;
    { A key before every key of the node goes down its first child. }
    if Chosen < 0 then
      Chosen := 0;
    Position.Path[Level].Index := Chosen;
    if not NodeRecord(Tree, Buffer, Chosen, RecordStart, RecordLength) or
       not IndexRecordChild(Tree, Buffer, RecordStart, RecordLength, Child) or (Child = 0) then
      Exit(StatusCorrupted);
    NodeNumber := Child;
    Dec(ExpectedHeight);
    Inc(Level);
  until False;
end;

function NextTreeRecord(Volume: PVolume; constref Tree: THfsTree; Buffer: PByte;
  var Position: TTreePosition): TFileSystemStatus;
var
  Next: LongWord;
  Steps: LongWord;
begin
  Inc(Position.Index);
  Steps := 0;
  while Position.Index >= LongInt(NodeRecordCount(Buffer)) do
  begin
    Next := NodeForwardLink(Buffer);
    if Next = 0 then
      Exit(StatusEndOfDirectory);
    Inc(Steps);
    if Steps > Tree.TotalNodes then
      Exit(StatusCorrupted);
    Result := ReadTreeNode(Volume, Tree, Next, Buffer);
    if Result <> StatusSuccess then
      Exit;
    if NodeKind(Buffer) <> NodeKindLeaf then
      Exit(StatusCorrupted);
    Position.Node := Next;
    Position.Index := 0;
    Position.Found := False;
  end;
  Result := StatusSuccess;
end;

{ --- Forks ------------------------------------------------------------ }

function LoadOverflowExtents(Volume: PVolume; var Fork: THfsFork): TFileSystemStatus;
var
  Hfs: PHfsVolume;
  Key: TExtentKey;
  Buffer: PByte;
  Position: TTreePosition;
  RecordStart: PByte;
  RecordLength, KeySize: LongWord;
  Extents: PExtentRecord;
  Index: Integer;
  Count: LongWord;
  Mapped: QWord;
begin
  Hfs := HfsDataOf(Volume);
  if ForkMappedBlocks(Fork) >= Fork.TotalBlocks then
    Exit(StatusSuccess);
  { The extents file itself never overflows. }
  if (Fork.FileId = ExtentsFileId) or (Hfs^.Extents.Depth = 0) then
    Exit(StatusCorrupted);
  Buffer := AllocateNodeBuffer(Hfs^.Extents);
  if Buffer = nil then
    Exit(StatusOutOfMemory);
  Result := StatusSuccess;
  while (Result = StatusSuccess) and (ForkMappedBlocks(Fork) < Fork.TotalBlocks) do
  begin
    Mapped := ForkMappedBlocks(Fork);
    BuildExtentKey(Key, Fork.FileId, Fork.ForkType, LongWord(Mapped));
    Result := SearchTree(Volume, Hfs^.Extents, @Key, Buffer, Position);
    if (Result = StatusNotFound) or ((Result = StatusSuccess) and not Position.Found) then
      Result := StatusCorrupted;
    if Result <> StatusSuccess then
      Break;
    if not NodeRecord(Hfs^.Extents, Buffer, Position.Index, RecordStart, RecordLength) or
       not RecordKeySize(Hfs^.Extents, Buffer, RecordStart, RecordLength, KeySize) or
       (KeySize + SizeOf(TExtentRecord) > RecordLength) then
    begin
      Result := StatusCorrupted;
      Break;
    end;
    Extents := PExtentRecord(RecordStart + KeySize);
    for Index := 0 to MaximumExtentsPerRecord - 1 do
    begin
      Count := BigEndian32(Extents^[Index].BlockCount);
      if Count = 0 then
        Break;
      if (ForkMappedBlocks(Fork) + Count > Fork.TotalBlocks) or
         not AppendForkExtent(Fork, BigEndian32(Extents^[Index].StartBlock), Count) then
      begin
        Result := StatusCorrupted;
        Break;
      end;
    end;
    Fork.HasOverflowRecords := True;
    if (Result = StatusSuccess) and (ForkMappedBlocks(Fork) = Mapped) then
      Result := StatusCorrupted;
  end;
  FreeKernelMemory(Buffer);
end;

end.
