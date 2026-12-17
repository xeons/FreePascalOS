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
  Extent trees of ext4 files, for writing: the whole tree is loaded as a
  sorted list of extents, changed, and written back as a tree.

  The tree is as deep as the list needs: up to four extents fit in the
  inode itself; more go to leaf blocks (a few hundred extents each),
  whose index goes in the inode while there are at most four of them;
  beyond that index blocks make more levels (five at most, which no
  file system reaches). Leaves are filled in order, so a file that
  grows at its end changes only its last leaf and the index above it.
  Each tree block keeps its level where it can, and a block whose new
  contents are what it holds already is not written again.

  Loading checks everything the list relies on: headers, depths that go
  down one level at a time, children inside the volume, extents in
  order without overlap, extent block checksums, and no more tree
  blocks than the inode counts.
}
unit FileSystem.Ext.ExtentList;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types,
  FileSystem.Ext.Structures,
  FileSystem.Ext.Volume;

type
  TExtentRecord = record
    LogicalBlock: LongWord;
    { The raw on-disk length: above ExtentMaximumLength marks an extent
      that is allocated but not yet written (it reads as zeros). }
    RawLength: Word;
    PhysicalBlock: QWord;
  end;
  PExtentRecord = ^TExtentRecord;

  { All extents of a file plus the tree blocks that held them. }
  TExtentList = record
    Extents: PExtentRecord;
    Count: LongWord;
    Capacity: LongWord;
    TreeBlocks: PQWord;
    { The level of each tree block (0 for leaves). }
    TreeLevels: PByte;
    TreeBlockCount: LongWord;
    TreeBlockCapacity: LongWord;
  end;

function ExtentLength(RawLength: Word): LongWord;
{ How many entries fit in a tree block (after its header, before the
  checksum tail). }
function TreeBlockCapacity(Ext: PExtVolume): LongWord;
{ A header read from the disk can be trusted only this far: its magic,
  no more entries than its node holds (Capacity) and a depth no valid
  tree has beyond. }
function ExtentHeaderIsValid(const Header: TExtentHeader; Capacity: LongWord): Boolean;
{ The checksum of an extent tree block is right (always, without
  metadata checksums). }
function ExtentBlockChecksumIsValid(Node: PExtNode; Data: PByte): Boolean;
{ A tree block read from the disk, one level below a node of depth
  ParentDepth: header, depth and checksum. }
function ExtentBlockIsValid(Node: PExtNode; Data: PByte; ParentDepth: Word): Boolean;

function LoadExtentList(Node: PExtNode; out List: TExtentList): TFileSystemStatus;
{ Writes List back as the node's extent tree (the inode is written by
  the caller). }
function StoreExtentList(Node: PExtNode; var List: TExtentList): TFileSystemStatus;
procedure FreeExtentList(var List: TExtentList);

{ Records that LogicalBlock now lives at PhysicalBlock, extending the
  extent before it when they are adjacent. The list stays sorted. }
function AddBlockToList(var List: TExtentList; LogicalBlock: LongWord; PhysicalBlock: QWord): Boolean;
{ Takes Count blocks from First off the list (splitting extents). }
function UnmapListRange(var List: TExtentList; First, Count: LongWord): Boolean;
{ Maps Count blocks from First to the blocks from Physical (unwritten:
  allocated, reading as zeros), replacing what mapped them before. Count
  must fit one extent. }
function MapListRange(var List: TExtentList; First, Count: LongWord; Physical: QWord;
  IsUnwritten: Boolean): Boolean;
{ Takes LogicalBlock, the last block of its extent, off the list. }
procedure RemoveLastBlockFromList(var List: TExtentList; LogicalBlock: LongWord);
function ListMapsBlock(const List: TExtentList; LogicalBlock: LongWord): Boolean;
{ Where LogicalBlock is in the list, 0 if it is not (or unwritten). }
function ListPhysicalOf(const List: TExtentList; LogicalBlock: LongWord): QWord;

{ With bigalloc, the first block of the cluster that the list already
  gives the logical cluster of LogicalBlock (through any other block of
  it, unwritten ones too: a file's logical cluster lives in one
  physical cluster); 0 if none of it is mapped. }
function ListClusterOf(const List: TExtentList; Ext: PExtVolume; LogicalBlock: LongWord): QWord;

{ Counts BlockDelta allocation units (clusters, which are blocks
  without bigalloc) more (or fewer) in the inode. }
procedure AdjustBlockCount(Node: PExtNode; BlockDelta: LongInt);
{ Sets the count of file system blocks the inode owns. }
procedure SetOwnedBlocks(Node: PExtNode; Blocks: QWord);
{ Where a new block of the file should go: near its inode's group. }
function GoalNearInode(Node: PExtNode): QWord;

implementation

uses
  FileSystem.Ext.Checksums,
  Runtime.Memory,
  Memory.KernelHeap,
  FileSystem.Ext.Allocation,
  FileSystem.Ext.Quota;

function ExtentLength(RawLength: Word): LongWord;
begin
  if RawLength > ExtentMaximumLength then
    Result := RawLength - ExtentMaximumLength
  else
    Result := RawLength;
end;

function TreeBlockCapacity(Ext: PExtVolume): LongWord;
begin
  Result := LongWord((Ext^.BlockSize - ExtentHeaderSize - ExtentTailSize) div ExtentEntrySize);
end;

function ExtentHeaderIsValid(const Header: TExtentHeader; Capacity: LongWord): Boolean;
begin
  Result := (Header.Magic = ExtentMagic) and (Header.Entries <= Capacity) and
    (Header.Depth <= MaximumExtentDepth);
end;

function ExtentTailOffset(Data: PByte): QWord;
begin
  Result := ExtentHeaderSize + QWord(PExtentHeader(Data)^.Maximum) * ExtentEntrySize;
end;

function ExtentBlockChecksumIsValid(Node: PExtNode; Data: PByte): Boolean;
var
  Ext: PExtVolume;
  TailOffset: QWord;
begin
  Ext := ExtVolumeOf(@Node^.Common);
  if not Ext^.HasMetadataChecksums then
    Exit(True);
  TailOffset := ExtentTailOffset(Data);
  if TailOffset + ExtentTailSize > Ext^.BlockSize then
    Exit(False);
  Result := PLongWord(Data + TailOffset)^ = NodeBlockChecksum(Node, Data, TailOffset);
end;

function ExtentBlockIsValid(Node: PExtNode; Data: PByte; ParentDepth: Word): Boolean;
var
  Header: PExtentHeader;
begin
  Header := PExtentHeader(Data);
  Result := ExtentHeaderIsValid(Header^, TreeBlockCapacity(ExtVolumeOf(@Node^.Common))) and
    (Header^.Maximum <= TreeBlockCapacity(ExtVolumeOf(@Node^.Common))) and (Header^.Entries <= Header^.Maximum) and
    (Header^.Depth + 1 = ParentDepth) and ExtentBlockChecksumIsValid(Node, Data);
end;

function SectorsPerBlock(Ext: PExtVolume): LongWord;
begin
  Result := LongWord(Ext^.BlockSize div 512);
end;

procedure AdjustBlockCount(Node: PExtNode; BlockDelta: LongInt);
var
  Inode: PInode;
  Sectors: QWord;
  Ext: PExtVolume;
begin
  Inode := InodeRecord(Node);
  Ext := ExtVolumeOf(@Node^.Common);
  Sectors := Inode^.BlocksLow or (QWord(Inode^.BlocksHigh) shl 32);
  Sectors := QWord(Int64(Sectors) + Int64(BlockDelta) * (Int64(SectorsPerBlock(Ext)) shl Ext^.ClusterShift));
  Inode^.BlocksLow := LongWord(Sectors);
  Inode^.BlocksHigh := Word(Sectors shr 32);
  { The quotas follow; what failed to be counted e2fsck puts right. }
  ChargeNode(Node, Int64(BlockDelta) * (Int64(Ext^.BlockSize) shl Ext^.ClusterShift), 0);
end;

procedure SetOwnedBlocks(Node: PExtNode; Blocks: QWord);
var
  Inode: PInode;
  Units: QWord;
begin
  Inode := InodeRecord(Node);
  if (Inode^.Flags and InodeFlagHugeFile) <> 0 then
    Units := Blocks
  else
    Units := Blocks * SectorsPerBlock(ExtVolumeOf(@Node^.Common));
  Inode^.BlocksLow := LongWord(Units);
  Inode^.BlocksHigh := Word(Units shr 32);
end;

function GoalNearInode(Node: PExtNode): QWord;
var
  Ext: PExtVolume;
begin
  Ext := ExtVolumeOf(@Node^.Common);
  Result := QWord(Ext^.FirstDataBlock) + QWord(GroupOfInode(Ext, Node^.InodeNumber)) * Ext^.BlocksPerGroup;
end;

{ The file system blocks the inode says it owns. }
function OwnedBlocks(Node: PExtNode): QWord;
var
  Inode: PInode;
  Units: QWord;
begin
  Inode := InodeRecord(Node);
  Units := Inode^.BlocksLow or (QWord(Inode^.BlocksHigh) shl 32);
  if (Inode^.Flags and InodeFlagHugeFile) <> 0 then
    Result := Units
  else
    Result := Units div SectorsPerBlock(ExtVolumeOf(@Node^.Common));
end;

{ --- The list ------------------------------------------------------------- }

function GrowExtentList(var List: TExtentList): Boolean;
var
  NewCapacity: LongWord;
  NewExtents: PExtentRecord;
begin
  NewCapacity := List.Capacity * 2;
  if NewCapacity < 16 then
    NewCapacity := 16;
  NewExtents := PExtentRecord(AllocateKernelMemory(NewCapacity * SizeOf(TExtentRecord)));
  if NewExtents = nil then
    Exit(False);
  if List.Count > 0 then
    CopyMemory(NewExtents, List.Extents, List.Count * SizeOf(TExtentRecord));
  FreeKernelMemory(List.Extents);
  List.Extents := NewExtents;
  List.Capacity := NewCapacity;
  Result := True;
end;

function AppendTreeBlock(var List: TExtentList; Block: QWord; Level: Byte): Boolean;
var
  NewCapacity: LongWord;
  NewBlocks: PQWord;
  NewLevels: PByte;
begin
  if List.TreeBlockCount = List.TreeBlockCapacity then
  begin
    NewCapacity := List.TreeBlockCapacity * 2;
    if NewCapacity < 8 then
      NewCapacity := 8;
    NewBlocks := PQWord(AllocateKernelMemory(NewCapacity * SizeOf(QWord)));
    NewLevels := PByte(AllocateKernelMemory(NewCapacity));
    if (NewBlocks = nil) or (NewLevels = nil) then
    begin
      FreeKernelMemory(NewBlocks);
      FreeKernelMemory(NewLevels);
      Exit(False);
    end;
    if List.TreeBlockCount > 0 then
    begin
      CopyMemory(NewBlocks, List.TreeBlocks, List.TreeBlockCount * SizeOf(QWord));
      CopyMemory(NewLevels, List.TreeLevels, List.TreeBlockCount);
    end;
    FreeKernelMemory(List.TreeBlocks);
    FreeKernelMemory(List.TreeLevels);
    List.TreeBlocks := NewBlocks;
    List.TreeLevels := NewLevels;
    List.TreeBlockCapacity := NewCapacity;
  end;
  List.TreeBlocks[List.TreeBlockCount] := Block;
  List.TreeLevels[List.TreeBlockCount] := Level;
  Inc(List.TreeBlockCount);
  Result := True;
end;

procedure FreeExtentList(var List: TExtentList);
begin
  FreeKernelMemory(List.Extents);
  FreeKernelMemory(List.TreeBlocks);
  FreeKernelMemory(List.TreeLevels);
  FillMemory(@List, SizeOf(List), 0);
end;

function AddBlockToList(var List: TExtentList; LogicalBlock: LongWord; PhysicalBlock: QWord): Boolean;
var
  InsertAt: LongWord;
  Lower, Upper, Middle: LongWord;
  Previous: PExtentRecord;
begin
  { The first extent starting after the block. }
  Lower := 0;
  Upper := List.Count;
  while Lower < Upper do
  begin
    Middle := Lower + (Upper - Lower) div 2;
    if List.Extents[Middle].LogicalBlock < LogicalBlock then
      Lower := Middle + 1
    else
      Upper := Middle;
  end;
  InsertAt := Lower;

  if InsertAt > 0 then
  begin
    Previous := @List.Extents[InsertAt - 1];
    if (Previous^.RawLength < ExtentMaximumLength) and
       (Previous^.LogicalBlock + Previous^.RawLength = LogicalBlock) and
       (Previous^.PhysicalBlock + Previous^.RawLength = PhysicalBlock) then
    begin
      Inc(Previous^.RawLength);
      Exit(True);
    end;
  end;

  if (List.Count >= List.Capacity) and not GrowExtentList(List) then
    Exit(False);
  if InsertAt < List.Count then
    MoveMemory(@List.Extents[InsertAt + 1], @List.Extents[InsertAt],
      (List.Count - InsertAt) * SizeOf(TExtentRecord));
  List.Extents[InsertAt].LogicalBlock := LogicalBlock;
  List.Extents[InsertAt].RawLength := 1;
  List.Extents[InsertAt].PhysicalBlock := PhysicalBlock;
  Inc(List.Count);
  Result := True;
end;

function RawLengthOf(Length: LongWord; IsUnwritten: Boolean): Word;
begin
  if IsUnwritten then
    Result := Word(Length + ExtentMaximumLength)
  else
    Result := Word(Length);
end;

function UnmapListRange(var List: TExtentList; First, Count: LongWord): Boolean;
var
  Kept: PExtentRecord;
  KeptCount: LongWord;
  Index: LongWord;
  Extent: TExtentRecord;
  Length: LongWord;
  ExtentEnd, RangeEnd: QWord;
  IsUnwritten: Boolean;

  procedure Keep(Logical, KeepLength: LongWord; Physical: QWord);
  begin
    Kept[KeptCount].LogicalBlock := Logical;
    Kept[KeptCount].RawLength := RawLengthOf(KeepLength, IsUnwritten);
    Kept[KeptCount].PhysicalBlock := Physical;
    Inc(KeptCount);
  end;

begin
  { Cutting a hole in one extent leaves one more. }
  Kept := PExtentRecord(AllocateKernelMemory((List.Count + 1) * SizeOf(TExtentRecord)));
  if Kept = nil then
    Exit(False);
  KeptCount := 0;
  RangeEnd := QWord(First) + Count;
  Index := 0;
  while Index < List.Count do
  begin
    Extent := List.Extents[Index];
    Length := ExtentLength(Extent.RawLength);
    IsUnwritten := Extent.RawLength > ExtentMaximumLength;
    ExtentEnd := QWord(Extent.LogicalBlock) + Length;
    if (ExtentEnd <= First) or (Extent.LogicalBlock >= RangeEnd) then
    begin
      Kept[KeptCount] := Extent;
      Inc(KeptCount);
    end
    else
    begin
      if Extent.LogicalBlock < First then
        Keep(Extent.LogicalBlock, First - Extent.LogicalBlock, Extent.PhysicalBlock);
      if ExtentEnd > RangeEnd then
        Keep(LongWord(RangeEnd), LongWord(ExtentEnd - RangeEnd),
          Extent.PhysicalBlock + (RangeEnd - Extent.LogicalBlock));
    end;
    Inc(Index);
  end;
  FreeKernelMemory(List.Extents);
  List.Extents := Kept;
  List.Count := KeptCount;
  List.Capacity := List.Count + 1;
  Result := True;
end;

function MapListRange(var List: TExtentList; First, Count: LongWord; Physical: QWord;
  IsUnwritten: Boolean): Boolean;
var
  InsertAt: LongWord;
begin
  if (Count = 0) or (Count > ExtentMaximumLength) or (IsUnwritten and (Count = ExtentMaximumLength)) then
    Exit(False);
  if not UnmapListRange(List, First, Count) then
    Exit(False);
  if (List.Count >= List.Capacity) and not GrowExtentList(List) then
    Exit(False);
  InsertAt := 0;
  while (InsertAt < List.Count) and (List.Extents[InsertAt].LogicalBlock < First) do
    Inc(InsertAt);
  if InsertAt < List.Count then
    MoveMemory(@List.Extents[InsertAt + 1], @List.Extents[InsertAt],
      (List.Count - InsertAt) * SizeOf(TExtentRecord));
  List.Extents[InsertAt].LogicalBlock := First;
  List.Extents[InsertAt].RawLength := RawLengthOf(Count, IsUnwritten);
  List.Extents[InsertAt].PhysicalBlock := Physical;
  Inc(List.Count);
  Result := True;
end;

{ The index of the extent holding LogicalBlock, or Count. }
function FindExtent(const List: TExtentList; LogicalBlock: LongWord): LongWord;
var
  Lower, Upper, Middle: LongWord;
begin
  Lower := 0;
  Upper := List.Count;
  while Lower < Upper do
  begin
    Middle := Lower + (Upper - Lower) div 2;
    if List.Extents[Middle].LogicalBlock <= LogicalBlock then
      Lower := Middle + 1
    else
      Upper := Middle;
  end;
  if Lower = 0 then
    Exit(List.Count);
  Result := Lower - 1;
  if LogicalBlock >= List.Extents[Result].LogicalBlock + ExtentLength(List.Extents[Result].RawLength) then
    Result := List.Count;
end;

function ListMapsBlock(const List: TExtentList; LogicalBlock: LongWord): Boolean;
begin
  Result := FindExtent(List, LogicalBlock) < List.Count;
end;

function ListPhysicalOf(const List: TExtentList; LogicalBlock: LongWord): QWord;
var
  Index: LongWord;
begin
  Result := 0;
  Index := FindExtent(List, LogicalBlock);
  if (Index < List.Count) and (List.Extents[Index].RawLength <= ExtentMaximumLength) then
    Result := List.Extents[Index].PhysicalBlock + (LogicalBlock - List.Extents[Index].LogicalBlock);
end;

function ListClusterOf(const List: TExtentList; Ext: PExtVolume; LogicalBlock: LongWord): QWord;
var
  First, Last: LongWord;
  Lower, Upper, Middle: LongWord;
  Extent: PExtentRecord;
  Mapped: LongWord;
begin
  Result := 0;
  if Ext^.ClusterRatio <= 1 then
    Exit;
  First := LogicalBlock and not (Ext^.ClusterRatio - 1);
  Last := First + (Ext^.ClusterRatio - 1);
  { The extents that start at or before Last, from the last of them back
    while they reach into the cluster. }
  Lower := 0;
  Upper := List.Count;
  while Lower < Upper do
  begin
    Middle := Lower + (Upper - Lower) div 2;
    if List.Extents[Middle].LogicalBlock <= Last then
      Lower := Middle + 1
    else
      Upper := Middle;
  end;
  while Lower > 0 do
  begin
    Dec(Lower);
    Extent := @List.Extents[Lower];
    if QWord(Extent^.LogicalBlock) + ExtentLength(Extent^.RawLength) <= First then
      Exit;
    if ExtentLength(Extent^.RawLength) = 0 then
      Continue;
    { A block of the extent inside the cluster. }
    if Extent^.LogicalBlock >= First then
      Mapped := Extent^.LogicalBlock
    else
      Mapped := First;
    { (A damaged tree may put it before the volume's start.) }
    if Extent^.PhysicalBlock + (Mapped - Extent^.LogicalBlock) >= Mapped - First then
      Result := Extent^.PhysicalBlock + (Mapped - Extent^.LogicalBlock) - (Mapped - First);
    Exit;
  end;
end;

procedure RemoveLastBlockFromList(var List: TExtentList; LogicalBlock: LongWord);
var
  Index: LongWord;
  Extent: PExtentRecord;
begin
  Index := FindExtent(List, LogicalBlock);
  if Index >= List.Count then
    Exit;
  Extent := @List.Extents[Index];
  if Extent^.LogicalBlock + ExtentLength(Extent^.RawLength) - 1 <> LogicalBlock then
    Exit;
  Dec(Extent^.RawLength);
  if ExtentLength(Extent^.RawLength) = 0 then
  begin
    if Index + 1 < List.Count then
      MoveMemory(@List.Extents[Index], @List.Extents[Index + 1], (List.Count - Index - 1) * SizeOf(TExtentRecord));
    Dec(List.Count);
  end;
end;

{ --- Loading -------------------------------------------------------------- }

type
  TLoadState = record
    Node: PExtNode;
    Ext: PExtVolume;
    { No more tree blocks than this (the inode's own count). }
    TreeBlockBudget: QWord;
    { Where the last extent ended: the next must start there or later. }
    NextLogical: QWord;
  end;

function AppendExtent(var State: TLoadState; var List: TExtentList; const Entry: TExtentEntry): TFileSystemStatus;
var
  Physical: QWord;
  Length: LongWord;
begin
  Physical := Entry.StartLow or (QWord(Entry.StartHigh) shl 32);
  Length := ExtentLength(Entry.Length);
  if (Length = 0) or (Entry.LogicalBlock < State.NextLogical) or (Physical < State.Ext^.FirstDataBlock) or
     (Physical + Length > State.Ext^.BlockCount) then
    Exit(StatusCorrupted);
  if (List.Count >= List.Capacity) and not GrowExtentList(List) then
    Exit(StatusOutOfMemory);
  List.Extents[List.Count].LogicalBlock := Entry.LogicalBlock;
  List.Extents[List.Count].RawLength := Entry.Length;
  List.Extents[List.Count].PhysicalBlock := Physical;
  Inc(List.Count);
  State.NextLogical := QWord(Entry.LogicalBlock) + Length;
  Result := StatusSuccess;
end;

function CollectEntries(var State: TLoadState; var List: TExtentList; Entries: PExtentEntry;
  Count: LongWord; Depth: Word): TFileSystemStatus; forward;

{ Loads the tree block a parent entry of depth ParentDepth names, and
  goes through it. }
function CollectChild(var State: TLoadState; var List: TExtentList; Block: QWord;
  ParentDepth: Word): TFileSystemStatus;
var
  Data: PByte;
  Header: PExtentHeader;
begin
  if (Block < State.Ext^.FirstDataBlock) or (Block >= State.Ext^.BlockCount) then
    Exit(StatusCorrupted);
  if List.TreeBlockCount >= State.TreeBlockBudget then
    Exit(StatusCorrupted); { more tree blocks than the inode owns }
  if not AppendTreeBlock(List, Block, Byte(ParentDepth - 1)) then
    Exit(StatusOutOfMemory);
  Data := PByte(AllocateKernelMemory(State.Ext^.BlockSize));
  if Data = nil then
    Exit(StatusOutOfMemory);
  Header := PExtentHeader(Data);
  if not ExtRead(State.Node^.Common.Volume, Block * State.Ext^.BlockSize, State.Ext^.BlockSize, Data) then
    Result := StatusIoError
  else if not ExtentBlockIsValid(State.Node, Data, ParentDepth) then
    Result := StatusCorrupted
  else
    Result := CollectEntries(State, List, PExtentEntry(Data + ExtentHeaderSize), Header^.Entries, Header^.Depth);
  FreeKernelMemory(Data);
end;

function CollectEntries(var State: TLoadState; var List: TExtentList; Entries: PExtentEntry;
  Count: LongWord; Depth: Word): TFileSystemStatus;
var
  Index: LongWord;
begin
  Result := StatusSuccess;
  Index := 0;
  while (Index < Count) and (Result = StatusSuccess) do
  begin
    if Depth = 0 then
      Result := AppendExtent(State, List, Entries[Index])
    else
      Result := CollectChild(State, List, Entries[Index].ChildLow or (QWord(Entries[Index].ChildHigh) shl 32),
        Depth);
    Inc(Index);
  end;
end;

function LoadExtentList(Node: PExtNode; out List: TExtentList): TFileSystemStatus;
var
  State: TLoadState;
  Root: PExtentHeader;
begin
  FillMemory(@List, SizeOf(List), 0);
  Root := PExtentHeader(@InodeRecord(Node)^.Block[0]);
  if not ExtentHeaderIsValid(Root^, ExtentRootCapacity) then
    Exit(StatusCorrupted);
  State.Node := Node;
  State.Ext := ExtVolumeOf(@Node^.Common);
  State.TreeBlockBudget := OwnedBlocks(Node);
  State.NextLogical := 0;
  Result := CollectEntries(State, List, PExtentEntry(PByte(Root) + ExtentHeaderSize), Root^.Entries, Root^.Depth);
end;

{ --- Storing -------------------------------------------------------------- }

procedure EncodeExtent(const Extent: TExtentRecord; out Entry: TExtentEntry);
begin
  Entry.LogicalBlock := Extent.LogicalBlock;
  Entry.Length := Extent.RawLength;
  Entry.StartHigh := Word(Extent.PhysicalBlock shr 32);
  Entry.StartLow := LongWord(Extent.PhysicalBlock);
end;

procedure EncodeIndex(LogicalBlock: LongWord; Child: QWord; out Entry: TExtentEntry);
begin
  Entry.LogicalBlock := LogicalBlock;
  Entry.ChildLow := LongWord(Child);
  Entry.ChildHigh := Word(Child shr 32);
  Entry.Unused := 0;
end;

type
  { The shape of the tree a list needs: how many nodes at each level
    below the root (level 0: leaves). }
  TTreeShape = record
    Depth: LongWord;
    Nodes: array[0..MaximumExtentDepth - 1] of LongWord;
  end;

function DivideRoundingUp(Value, Divisor: LongWord): LongWord;
begin
  Result := (Value + Divisor - 1) div Divisor;
end;

function ShapeFor(Ext: PExtVolume; Count: LongWord; out Shape: TTreeShape): Boolean;
var
  Entries: LongWord;
begin
  FillMemory(@Shape, SizeOf(Shape), 0);
  Entries := Count;
  while Entries > ExtentRootCapacity do
  begin
    if Shape.Depth >= MaximumExtentDepth then
      Exit(False);
    Shape.Nodes[Shape.Depth] := DivideRoundingUp(Entries, TreeBlockCapacity(Ext));
    Entries := Shape.Nodes[Shape.Depth];
    Inc(Shape.Depth);
  end;
  Result := True;
end;

{ Takes a tree block for a node at Level: one of the list's blocks that
  was at that level, else any it has left, else a new one (IsNew).
  Taken is where the list's blocks still to hand out start (they are
  moved in front of it as they are handed out). }
function TakeTreeBlock(Node: PExtNode; var List: TExtentList; var Taken: LongWord; Level: Byte;
  out Block: QWord; out IsNew: Boolean): TFileSystemStatus;
var
  Index: LongWord;
  Chosen: LongWord;
  SwapBlock: QWord;
begin
  IsNew := False;
  Chosen := List.TreeBlockCount;
  Index := Taken;
  while Index < List.TreeBlockCount do
  begin
    if List.TreeLevels[Index] = Level then
    begin
      Chosen := Index;
      Break;
    end;
    Inc(Index);
  end;
  if (Chosen = List.TreeBlockCount) and (Taken < List.TreeBlockCount) then
    Chosen := Taken;
  if Chosen = List.TreeBlockCount then
  begin
    Result := AllocateBlock(Node^.Common.Volume, GoalNearInode(Node), Block);
    if Result <> StatusSuccess then
      Exit;
    if not AppendTreeBlock(List, Block, Level) then
    begin
      FreeBlock(Node^.Common.Volume, Block);
      Exit(StatusOutOfMemory);
    end;
    IsNew := True;
  end;
  { Move the chosen block to position Taken. }
  SwapBlock := List.TreeBlocks[Chosen];
  List.TreeBlocks[Chosen] := List.TreeBlocks[Taken];
  List.TreeLevels[Chosen] := List.TreeLevels[Taken];
  List.TreeBlocks[Taken] := SwapBlock;
  List.TreeLevels[Taken] := Level;
  Block := SwapBlock;
  Inc(Taken);
  Result := StatusSuccess;
end;

{ Writes a tree block unless it holds this already. }
function WriteTreeBlock(Node: PExtNode; Block: QWord; Data, Scratch: PByte): TFileSystemStatus;
var
  Ext: PExtVolume;
  TailOffset: QWord;
  Volume: PVolume;
begin
  Ext := ExtVolumeOf(@Node^.Common);
  Volume := Node^.Common.Volume;
  if Ext^.HasMetadataChecksums then
  begin
    TailOffset := ExtentTailOffset(Data);
    PLongWord(Data + TailOffset)^ := NodeBlockChecksum(Node, Data, TailOffset);
  end;
  if ExtRead(Volume, Block * Ext^.BlockSize, Ext^.BlockSize, Scratch) and
     MemoryIsEqual(Scratch, Data, Ext^.BlockSize) then
    Exit(StatusSuccess);
  if ExtWriteMetadata(Volume, Block * Ext^.BlockSize, Ext^.BlockSize, Data) then
    Result := StatusSuccess
  else
    Result := StatusIoError;
end;

type
  { Building the tree: the blocks of all its nodes, level by level (the
    leaves first), and the first logical block each node covers. }
  TTreeBuild = record
    Shape: TTreeShape;
    NodeCount: LongWord;
    Blocks: PQWord;
    Starts: PLongWord;
    { Where each level's nodes start in Blocks and Starts. }
    LevelStart: array[0..MaximumExtentDepth] of LongWord;
    Data: PByte;
    Scratch: PByte;
  end;

procedure ReleaseBuild(var Build: TTreeBuild);
begin
  FreeKernelMemory(Build.Blocks);
  FreeKernelMemory(Build.Starts);
  FreeKernelMemory(Build.Data);
  FreeKernelMemory(Build.Scratch);
end;

function PrepareBuild(Ext: PExtVolume; Count: LongWord; out Build: TTreeBuild): TFileSystemStatus;
var
  Level: LongWord;
begin
  FillMemory(@Build, SizeOf(Build), 0);
  if not ShapeFor(Ext, Count, Build.Shape) then
    Exit(StatusNoSpace);
  for Level := 0 to Build.Shape.Depth do
  begin
    Build.LevelStart[Level] := Build.NodeCount;
    if Level < Build.Shape.Depth then
      Build.NodeCount := Build.NodeCount + Build.Shape.Nodes[Level];
  end;
  Result := StatusSuccess;
  if Build.NodeCount = 0 then
    Exit;
  Build.Blocks := PQWord(AllocateKernelMemory(QWord(Build.NodeCount) * SizeOf(QWord)));
  Build.Starts := PLongWord(AllocateKernelMemory(QWord(Build.NodeCount) * SizeOf(LongWord)));
  Build.Data := PByte(AllocateKernelMemory(Ext^.BlockSize));
  Build.Scratch := PByte(AllocateKernelMemory(Ext^.BlockSize));
  if (Build.Blocks = nil) or (Build.Starts = nil) or (Build.Data = nil) or (Build.Scratch = nil) then
    Result := StatusOutOfMemory;
end;

{ Phase one: a block for every node. If the volume runs out, the blocks
  taken are given back and nothing has changed. }
function AssignTreeBlocks(Node: PExtNode; var List: TExtentList; var Build: TTreeBuild;
  out Taken: LongWord): TFileSystemStatus;
var
  Level: LongWord;
  Index: LongWord;
  IsNew: Boolean;
  NewCount: LongWord;
  NewBlocks: PQWord;
begin
  Taken := 0;
  Result := StatusSuccess;
  if Build.NodeCount = 0 then
    Exit;
  NewCount := 0;
  NewBlocks := PQWord(AllocateKernelMemory(QWord(Build.NodeCount) * SizeOf(QWord)));
  if NewBlocks = nil then
    Exit(StatusOutOfMemory);
  for Level := 0 to Build.Shape.Depth - 1 do
    for Index := 0 to Build.Shape.Nodes[Level] - 1 do
      if Result = StatusSuccess then
      begin
        Result := TakeTreeBlock(Node, List, Taken, Byte(Level), Build.Blocks[Build.LevelStart[Level] + Index],
          IsNew);
        if (Result = StatusSuccess) and IsNew then
        begin
          NewBlocks[NewCount] := Build.Blocks[Build.LevelStart[Level] + Index];
          Inc(NewCount);
        end;
      end;
  if Result = StatusSuccess then
    AdjustBlockCount(Node, LongInt(NewCount))
  else
    while NewCount > 0 do
    begin
      Dec(NewCount);
      FreeBlock(Node^.Common.Volume, NewBlocks[NewCount]);
    end;
  FreeKernelMemory(NewBlocks);
end;

procedure StartNode(Data: PByte; Ext: PExtVolume; Level: LongWord; Entries: LongWord);
var
  Header: PExtentHeader;
begin
  FillMemory(Data, Ext^.BlockSize, 0);
  Header := PExtentHeader(Data);
  Header^.Magic := ExtentMagic;
  Header^.Entries := Word(Entries);
  Header^.Maximum := Word(TreeBlockCapacity(Ext));
  Header^.Depth := Word(Level);
end;

{ Fills Entries (Count of them, from entry First of the level below or
  of the list) for a node at Level. }
procedure EncodeNodeEntries(const List: TExtentList; const Build: TTreeBuild; Level: LongWord;
  First, Count: LongWord; Entries: PExtentEntry);
var
  Index: LongWord;
  Below: LongWord;
begin
  for Index := 0 to Count - 1 do
    if Level = 0 then
      EncodeExtent(List.Extents[First + Index], Entries[Index])
    else
    begin
      Below := Build.LevelStart[Level - 1] + First + Index;
      EncodeIndex(Build.Starts[Below], Build.Blocks[Below], Entries[Index]);
    end;
end;

{ Phase two: every node written, the leaves first. }
function WriteTreeNodes(Node: PExtNode; const List: TExtentList; var Build: TTreeBuild): TFileSystemStatus;
var
  Ext: PExtVolume;
  Capacity: LongWord;
  Level: LongWord;
  Index: LongWord;
  First: LongWord;
  Below: LongWord;
  Count: LongWord;
  Slot: LongWord;
begin
  Ext := ExtVolumeOf(@Node^.Common);
  Capacity := TreeBlockCapacity(Ext);
  Result := StatusSuccess;
  Level := 0;
  while (Result = StatusSuccess) and (Level < Build.Shape.Depth) do
  begin
    if Level = 0 then
      Below := List.Count
    else
      Below := Build.Shape.Nodes[Level - 1];
    First := 0;
    Index := 0;
    while (Result = StatusSuccess) and (Index < Build.Shape.Nodes[Level]) do
    begin
      Count := Below - First;
      if Count > Capacity then
        Count := Capacity;
      Slot := Build.LevelStart[Level] + Index;
      StartNode(Build.Data, Ext, Level, Count);
      EncodeNodeEntries(List, Build, Level, First, Count, PExtentEntry(Build.Data + ExtentHeaderSize));
      Build.Starts[Slot] := PExtentEntry(Build.Data + ExtentHeaderSize)^.LogicalBlock;
      Result := WriteTreeBlock(Node, Build.Blocks[Slot], Build.Data, Build.Scratch);
      First := First + Count;
      Inc(Index);
    end;
    Inc(Level);
  end;
end;

function StoreExtentList(Node: PExtNode; var List: TExtentList): TFileSystemStatus;
var
  Ext: PExtVolume;
  Build: TTreeBuild;
  Taken: LongWord;
  Root: PExtentHeader;
  TopCount: LongWord;
begin
  Ext := ExtVolumeOf(@Node^.Common);
  Node^.HasCachedExtent := False;
  Result := PrepareBuild(Ext, List.Count, Build);
  if Result = StatusSuccess then
    Result := AssignTreeBlocks(Node, List, Build, Taken);
  if Result = StatusSuccess then
    Result := WriteTreeNodes(Node, List, Build);
  { Tree blocks no longer needed go back. }
  while (Result = StatusSuccess) and (List.TreeBlockCount > Taken) do
  begin
    Dec(List.TreeBlockCount);
    Result := FreeBlock(Node^.Common.Volume, List.TreeBlocks[List.TreeBlockCount]);
    if Result = StatusSuccess then
      AdjustBlockCount(Node, -1);
  end;
  if Result = StatusSuccess then
  begin
    FillMemory(@InodeRecord(Node)^.Block[0], BlockPointerSlots * 4, 0);
    Root := PExtentHeader(@InodeRecord(Node)^.Block[0]);
    if Build.Shape.Depth = 0 then
      TopCount := List.Count
    else
      TopCount := Build.Shape.Nodes[Build.Shape.Depth - 1];
    Root^.Magic := ExtentMagic;
    Root^.Maximum := ExtentRootCapacity;
    Root^.Depth := Word(Build.Shape.Depth);
    Root^.Entries := Word(TopCount);
    if TopCount > 0 then
      EncodeNodeEntries(List, Build, Build.Shape.Depth, 0, TopCount, PExtentEntry(PByte(Root) + ExtentHeaderSize));
  end;
  ReleaseBuild(Build);
end;

end.
