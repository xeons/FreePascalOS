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
  Reading APFS objects and B-trees.

  Every object read is checked: its checksum, its type and (for a tree
  node) where its table, keys and values lie. A node's table of contents
  follows its header; keys count from the end of the table, values back
  from the end of the node (before the tree's information in a root).
  Index nodes hold the first key of each child and the child's id: a
  block for physical trees, a virtual id the volume's object map turns
  into a block for the file-system tree.

  APFS leaves link to no sibling: a cursor keeps the path from the root
  and walks up and down it to the next leaf. Searches either find the
  last record not past a key (object maps: the newest mapping not newer
  than a transaction) or the first record not before it (everything
  else, then read onwards).
}
unit FileSystem.Apfs.Trees;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types,
  FileSystem.Apfs.Structures;

const
  MaximumTreeDepth = 12;

type
  { Where a tree is and how its nodes are named. }
  TApfsTree = record
    { The root's block (physical trees) or virtual id. }
    Root: QWord;
    Physical: Boolean;
    { Records of fixed size (object maps, sealed volumes' extents). }
    KeySize: LongWord;
    ValueSize: LongWord;
    { The object map's tree (a physical one) for virtual nodes. }
    ObjectMapRoot: QWord;
    Transaction: QWord;
  end;

  { Compares a record's key with what is looked for: negative when the
    key comes first. }
  TKeyComparison = function(Context: Pointer; Key: PByte; KeyLength: LongWord): Integer;

  TSearchMode = (SearchLastNotAfter, SearchFirstNotBefore);

  TCursorLevel = record
    Node: PByte;
    Index: LongInt;
    Count: LongInt;
  end;

  TTreeCursor = record
    Depth: LongInt;
    Levels: array[0..MaximumTreeDepth - 1] of TCursorLevel;
  end;

{ The container's block size, for reading objects (set at mount). }
function ReadObject(Volume: PVolume; BlockSize: LongWord; Address: QWord; Buffer: PByte;
  ExpectedType: LongWord): TFileSystemStatus;

{ Looks Id up in the object map tree MapRoot for Transaction: the block
  of its newest version not newer. }
function LookUpObject(Volume: PVolume; BlockSize: LongWord; MapRoot: QWord; Id: QWord; Transaction: QWord;
  out Address: QWord): TFileSystemStatus;

procedure InitializeCursor(out Cursor: TTreeCursor);
procedure FreeCursor(var Cursor: TTreeCursor);

{ Puts Cursor on the record Mode asks for. StatusNotFound when there is
  none. }
function SearchTree(Volume: PVolume; BlockSize: LongWord; constref Tree: TApfsTree; Compare: TKeyComparison;
  Context: Pointer; Mode: TSearchMode; var Cursor: TTreeCursor): TFileSystemStatus;
{ Moves to the next record; StatusEndOfDirectory past the last. }
function NextRecord(Volume: PVolume; BlockSize: LongWord; constref Tree: TApfsTree;
  var Cursor: TTreeCursor): TFileSystemStatus;
{ The key and value of the record under Cursor. }
function CursorRecord(BlockSize: LongWord; constref Tree: TApfsTree; constref Cursor: TTreeCursor;
  out Key: PByte; out KeyLength: LongWord; out Value: PByte; out ValueLength: LongWord): Boolean;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap;

function ReadObject(Volume: PVolume; BlockSize: LongWord; Address: QWord; Buffer: PByte;
  ExpectedType: LongWord): TFileSystemStatus;
var
  Header: PObjectHeader;
begin
  if (Address = 0) or (Address > High(QWord) div BlockSize) then
    Exit(StatusCorrupted);
  if not VolumeRead(Volume, Address * BlockSize, BlockSize, Buffer) then
    Exit(StatusIoError);
  if not ObjectChecksumIsValid(Buffer, BlockSize) then
    Exit(StatusCorrupted);
  Header := PObjectHeader(Buffer);
  if (ExpectedType <> 0) and ((Header^.ObjectType and ObjectTypeMask) <> ExpectedType) then
    Exit(StatusCorrupted);
  Result := StatusSuccess;
end;

{ --- Nodes ---------------------------------------------------------------- }

function NodeOf(Buffer: PByte): PTreeNode; inline;
begin
  Result := PTreeNode(Buffer);
end;

function NodeIsLeaf(Buffer: PByte): Boolean; inline;
begin
  Result := (NodeOf(Buffer)^.Flags and NodeFlagLeaf) <> 0;
end;

{ Whether the node's table and areas lie inside it. }
function NodeIsSound(BlockSize: LongWord; constref Tree: TApfsTree; Buffer: PByte): Boolean;
var
  Node: PTreeNode;
  TableEnd, ValueEnd: LongWord;
  EntrySize: LongWord;
begin
  Node := NodeOf(Buffer);
  Result := False;
  if (Node^.Header.ObjectType and ObjectTypeMask) <> ObjectTypeBTree then
    if (Node^.Header.ObjectType and ObjectTypeMask) <> ObjectTypeBTreeNode then
      Exit;
  if (Node^.Flags and NodeFlagNoHeader) <> 0 then
    Exit;
  if ((Node^.Flags and NodeFlagFixedSize) <> 0) <> (Tree.KeySize <> 0) then
    Exit;
  if (Node^.Flags and NodeFlagFixedSize) <> 0 then
    EntrySize := 4
  else
    EntrySize := 8;
  TableEnd := NodeHeaderSize + LongWord(Node^.TableSpace.Offset) + Node^.TableSpace.Length;
  ValueEnd := BlockSize;
  if (Node^.Flags and NodeFlagRoot) <> 0 then
    ValueEnd := BlockSize - TreeInfoSize;
  if TableEnd > ValueEnd then
    Exit;
  if QWord(Node^.KeyCount) * EntrySize > Node^.TableSpace.Length then
    Exit;
  if (Node^.KeyCount = 0) and not ((Node^.Flags and NodeFlagRoot) <> 0) then
    Exit;
  Result := True;
end;

function NodeEntry(BlockSize: LongWord; constref Tree: TApfsTree; Buffer: PByte; Index: LongInt; out Key: PByte;
  out KeyLength: LongWord; out Value: PByte; out ValueLength: LongWord): Boolean;
var
  Node: PTreeNode;
  Table: PByte;
  KeyStart, ValueEnd: LongWord;
  KeyOffset, ValueOffset: LongWord;
begin
  Result := False;
  Key := nil;
  Value := nil;
  KeyLength := 0;
  ValueLength := 0;
  Node := NodeOf(Buffer);
  if (Index < 0) or (Index >= LongInt(Node^.KeyCount)) then
    Exit;
  Table := Buffer + NodeHeaderSize + Node^.TableSpace.Offset;
  KeyStart := NodeHeaderSize + LongWord(Node^.TableSpace.Offset) + Node^.TableSpace.Length;
  ValueEnd := BlockSize;
  if (Node^.Flags and NodeFlagRoot) <> 0 then
    ValueEnd := BlockSize - TreeInfoSize;
  if (Node^.Flags and NodeFlagFixedSize) <> 0 then
  begin
    KeyOffset := PWord(Table + 4 * Index)^;
    ValueOffset := PWord(Table + 4 * Index + 2)^;
    KeyLength := Tree.KeySize;
    if NodeIsLeaf(Buffer) then
      ValueLength := Tree.ValueSize
    else
      ValueLength := 8;
  end
  else
  begin
    KeyOffset := PWord(Table + 8 * Index)^;
    KeyLength := PWord(Table + 8 * Index + 2)^;
    ValueOffset := PWord(Table + 8 * Index + 4)^;
    ValueLength := PWord(Table + 8 * Index + 6)^;
  end;
  if (KeyLength < 8) or (KeyStart + KeyOffset + KeyLength > ValueEnd) then
    Exit;
  Key := Buffer + KeyStart + KeyOffset;
  { A ghost record (no value). }
  if ValueOffset = InvalidOffset then
  begin
    ValueLength := 0;
    Value := Buffer + ValueEnd;
    Exit(True);
  end;
  if (ValueOffset > ValueEnd) or (ValueLength > ValueOffset) or (ValueEnd - ValueOffset < KeyStart) then
    Exit;
  Value := Buffer + ValueEnd - ValueOffset;
  Result := True;
end;

{ The block of the child Id of an index node. }
function ChildAddress(Volume: PVolume; BlockSize: LongWord; constref Tree: TApfsTree; Id: QWord;
  out Address: QWord): TFileSystemStatus;
begin
  if Tree.Physical then
  begin
    Address := Id;
    Exit(StatusSuccess);
  end;
  Result := LookUpObject(Volume, BlockSize, Tree.ObjectMapRoot, Id, Tree.Transaction, Address);
end;

function ReadTreeNode(Volume: PVolume; BlockSize: LongWord; constref Tree: TApfsTree; Id: QWord;
  Buffer: PByte): TFileSystemStatus;
var
  Address: QWord;
begin
  Result := ChildAddress(Volume, BlockSize, Tree, Id, Address);
  if Result <> StatusSuccess then
    Exit;
  Result := ReadObject(Volume, BlockSize, Address, Buffer, 0);
  if (Result = StatusSuccess) and not NodeIsSound(BlockSize, Tree, Buffer) then
    Result := StatusCorrupted;
  if (Result = StatusSuccess) and not Tree.Physical and (PObjectHeader(Buffer)^.ObjectId <> Id) then
    Result := StatusCorrupted;
end;

{ --- Cursors ------------------------------------------------------------- }

procedure InitializeCursor(out Cursor: TTreeCursor);
begin
  ZeroMemory(@Cursor, SizeOf(Cursor));
end;

procedure FreeCursor(var Cursor: TTreeCursor);
var
  Level: LongInt;
begin
  for Level := 0 to MaximumTreeDepth - 1 do
  begin
    if Cursor.Levels[Level].Node <> nil then
      FreeKernelMemory(Cursor.Levels[Level].Node);
    Cursor.Levels[Level].Node := nil;
  end;
  Cursor.Depth := 0;
end;

function LevelBuffer(var Cursor: TTreeCursor; Level: LongInt; BlockSize: LongWord): PByte;
begin
  if Cursor.Levels[Level].Node = nil then
    Cursor.Levels[Level].Node := PByte(AllocateKernelMemory(BlockSize));
  Result := Cursor.Levels[Level].Node;
end;

function ChildIdOf(BlockSize: LongWord; constref Tree: TApfsTree; Buffer: PByte; Index: LongInt;
  out Id: QWord): Boolean;
var
  Key, Value: PByte;
  KeyLength, ValueLength: LongWord;
begin
  Result := NodeEntry(BlockSize, Tree, Buffer, Index, Key, KeyLength, Value, ValueLength) and (ValueLength >= 8);
  if Result then
    Id := PQWord(Value)^;
end;

{ Reads node Id into level Level of Cursor, checking it sits at
  ExpectedLevel (-1: any, for the root). }
function LoadLevel(Volume: PVolume; BlockSize: LongWord; constref Tree: TApfsTree; var Cursor: TTreeCursor;
  Level: LongInt; Id: QWord; ExpectedLevel: LongInt): TFileSystemStatus;
var
  Buffer: PByte;
  Node: PTreeNode;
begin
  if Level >= MaximumTreeDepth then
    Exit(StatusCorrupted);
  Buffer := LevelBuffer(Cursor, Level, BlockSize);
  if Buffer = nil then
    Exit(StatusOutOfMemory);
  Result := ReadTreeNode(Volume, BlockSize, Tree, Id, Buffer);
  if Result <> StatusSuccess then
    Exit;
  Node := NodeOf(Buffer);
  if (ExpectedLevel >= 0) and (Node^.Level <> ExpectedLevel) then
    Exit(StatusCorrupted);
  if (Node^.Level = 0) <> NodeIsLeaf(Buffer) then
    Exit(StatusCorrupted);
  if (Level = 0) <> ((Node^.Flags and NodeFlagRoot) <> 0) then
    Exit(StatusCorrupted);
  if Level + Node^.Level >= MaximumTreeDepth then
    Exit(StatusCorrupted);
  Cursor.Levels[Level].Count := Node^.KeyCount;
  Cursor.Levels[Level].Index := 0;
  Result := StatusSuccess;
end;

function CompareEntry(BlockSize: LongWord; constref Tree: TApfsTree; Buffer: PByte; Index: LongInt;
  Compare: TKeyComparison; Context: Pointer; out Comparison: Integer): Boolean;
var
  Key, Value: PByte;
  KeyLength, ValueLength: LongWord;
begin
  Result := NodeEntry(BlockSize, Tree, Buffer, Index, Key, KeyLength, Value, ValueLength);
  if Result then
    Comparison := Compare(Context, Key, KeyLength);
end;

{ The last entry of a node for which Compare is negative (or not
  positive when OrEqual); -1 if none. Binary search. }
function LastBefore(BlockSize: LongWord; constref Tree: TApfsTree; Buffer: PByte; Count: LongInt;
  Compare: TKeyComparison; Context: Pointer; OrEqual: Boolean; out Found: LongInt): Boolean;
var
  Lower, Upper, Middle: LongInt;
  Comparison: Integer;
begin
  Result := True;
  Found := -1;
  Lower := 0;
  Upper := Count - 1;
  while Lower <= Upper do
  begin
    Middle := (Lower + Upper) div 2;
    if not CompareEntry(BlockSize, Tree, Buffer, Middle, Compare, Context, Comparison) then
      Exit(False);
    if (Comparison < 0) or (OrEqual and (Comparison = 0)) then
    begin
      Found := Middle;
      Lower := Middle + 1;
    end
    else
      Upper := Middle - 1;
  end;
end;

function SearchTree(Volume: PVolume; BlockSize: LongWord; constref Tree: TApfsTree; Compare: TKeyComparison;
  Context: Pointer; Mode: TSearchMode; var Cursor: TTreeCursor): TFileSystemStatus;
var
  Level: LongInt;
  Buffer: PByte;
  Chosen: LongInt;
  Id: QWord;
begin
  Cursor.Depth := 0;
  Result := LoadLevel(Volume, BlockSize, Tree, Cursor, 0, Tree.Root, -1);
  if Result <> StatusSuccess then
    Exit;
  Level := 0;
  repeat
    Buffer := Cursor.Levels[Level].Node;
    Cursor.Depth := Level + 1;
    if NodeIsLeaf(Buffer) then
      Break;
    { The child holding the record: the last one starting before (or,
      for the last record not after, at) the key. }
    if not LastBefore(BlockSize, Tree, Buffer, Cursor.Levels[Level].Count, Compare, Context,
      Mode = SearchLastNotAfter, Chosen) then
      Exit(StatusCorrupted);
    if Chosen < 0 then
    begin
      if Mode = SearchLastNotAfter then
        Exit(StatusNotFound);
      Chosen := 0;
    end;
    Cursor.Levels[Level].Index := Chosen;
    if not ChildIdOf(BlockSize, Tree, Buffer, Chosen, Id) then
      Exit(StatusCorrupted);
    Result := LoadLevel(Volume, BlockSize, Tree, Cursor, Level + 1, Id, NodeOf(Buffer)^.Level - 1);
    if Result <> StatusSuccess then
      Exit;
    Inc(Level);
  until False;
  if Mode = SearchLastNotAfter then
  begin
    if not LastBefore(BlockSize, Tree, Buffer, Cursor.Levels[Level].Count, Compare, Context, True, Chosen) then
      Exit(StatusCorrupted);
    if Chosen < 0 then
      Exit(StatusNotFound);
    Cursor.Levels[Level].Index := Chosen;
    Exit(StatusSuccess);
  end;
  if not LastBefore(BlockSize, Tree, Buffer, Cursor.Levels[Level].Count, Compare, Context, False, Chosen) then
    Exit(StatusCorrupted);
  Cursor.Levels[Level].Index := Chosen + 1;
  if Chosen + 1 < Cursor.Levels[Level].Count then
    Exit(StatusSuccess);
  { Past this leaf's records: the next leaf's first. }
  Cursor.Levels[Level].Index := Cursor.Levels[Level].Count - 1;
  Result := NextRecord(Volume, BlockSize, Tree, Cursor);
  if Result = StatusEndOfDirectory then
    Result := StatusNotFound;
end;

function NextRecord(Volume: PVolume; BlockSize: LongWord; constref Tree: TApfsTree;
  var Cursor: TTreeCursor): TFileSystemStatus;
var
  Level: LongInt;
  Id: QWord;
begin
  if Cursor.Depth = 0 then
    Exit(StatusEndOfDirectory);
  Level := Cursor.Depth - 1;
  if Cursor.Levels[Level].Index + 1 < Cursor.Levels[Level].Count then
  begin
    Inc(Cursor.Levels[Level].Index);
    Exit(StatusSuccess);
  end;
  { Up to the first level with a next child, then down its first. }
  repeat
    if Level = 0 then
      Exit(StatusEndOfDirectory);
    Dec(Level);
  until Cursor.Levels[Level].Index + 1 < Cursor.Levels[Level].Count;
  Inc(Cursor.Levels[Level].Index);
  while Level < Cursor.Depth - 1 do
  begin
    if not ChildIdOf(BlockSize, Tree, Cursor.Levels[Level].Node, Cursor.Levels[Level].Index, Id) then
      Exit(StatusCorrupted);
    Result := LoadLevel(Volume, BlockSize, Tree, Cursor, Level + 1, Id,
      NodeOf(Cursor.Levels[Level].Node)^.Level - 1);
    if Result <> StatusSuccess then
      Exit;
    Inc(Level);
  end;
  if not NodeIsLeaf(Cursor.Levels[Level].Node) or (Cursor.Levels[Level].Count = 0) then
    Exit(StatusCorrupted);
  Result := StatusSuccess;
end;

function CursorRecord(BlockSize: LongWord; constref Tree: TApfsTree; constref Cursor: TTreeCursor;
  out Key: PByte; out KeyLength: LongWord; out Value: PByte; out ValueLength: LongWord): Boolean;
var
  Level: LongInt;
begin
  Key := nil;
  Value := nil;
  KeyLength := 0;
  ValueLength := 0;
  if Cursor.Depth = 0 then
    Exit(False);
  Level := Cursor.Depth - 1;
  Result := NodeEntry(BlockSize, Tree, Cursor.Levels[Level].Node, Cursor.Levels[Level].Index, Key, KeyLength,
    Value, ValueLength);
end;

{ --- Object maps ------------------------------------------------------------ }

type
  TMapTarget = record
    Id: QWord;
    Transaction: QWord;
  end;
  PMapTarget = ^TMapTarget;

function CompareMapKey(Context: Pointer; Key: PByte; KeyLength: LongWord): Integer;
var
  Target: PMapTarget;
  MapKey: PObjectMapKey;
begin
  Target := PMapTarget(Context);
  MapKey := PObjectMapKey(Key);
  if MapKey^.ObjectId <> Target^.Id then
  begin
    if MapKey^.ObjectId < Target^.Id then
      Exit(-1);
    Exit(1);
  end;
  if MapKey^.TransactionId = Target^.Transaction then
    Exit(0);
  if MapKey^.TransactionId < Target^.Transaction then
    Exit(-1);
  Result := 1;
end;

function LookUpObject(Volume: PVolume; BlockSize: LongWord; MapRoot: QWord; Id: QWord; Transaction: QWord;
  out Address: QWord): TFileSystemStatus;
var
  Tree: TApfsTree;
  Target: TMapTarget;
  Cursor: TTreeCursor;
  Key, Value: PByte;
  KeyLength, ValueLength: LongWord;
  MapValue: PObjectMapValue;
begin
  Address := 0;
  ZeroMemory(@Tree, SizeOf(Tree));
  Tree.Root := MapRoot;
  Tree.Physical := True;
  Tree.KeySize := SizeOf(TObjectMapKey);
  Tree.ValueSize := SizeOf(TObjectMapValue);
  Target.Id := Id;
  Target.Transaction := Transaction;
  InitializeCursor(Cursor);
  Result := SearchTree(Volume, BlockSize, Tree, @CompareMapKey, @Target, SearchLastNotAfter, Cursor);
  if Result = StatusSuccess then
  begin
    if not CursorRecord(BlockSize, Tree, Cursor, Key, KeyLength, Value, ValueLength) or
       (ValueLength < SizeOf(TObjectMapValue)) then
      Result := StatusCorrupted
    else if PObjectMapKey(Key)^.ObjectId <> Id then
      Result := StatusNotFound
    else
    begin
      MapValue := PObjectMapValue(Value);
      if (MapValue^.Flags and OmapValueDeleted) <> 0 then
        Result := StatusNotFound
      else if (MapValue^.Flags and (OmapValueEncrypted or OmapValueNoHeader)) <> 0 then
        Result := StatusUnsupported
      else
        Address := MapValue^.Address;
    end;
  end;
  if Result = StatusNotFound then
    Result := StatusCorrupted;
  FreeCursor(Cursor);
end;

end.
