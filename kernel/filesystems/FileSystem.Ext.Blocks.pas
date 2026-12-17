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
  Mapping of file blocks for ext2/3/4: from a block number within a file
  (logical) to a block number on the volume (physical), for reading and
  for writing.

  Two schemes exist:

    Block pointers (ext2, ext3)  Blocks 0-11 are listed in the inode; slot
      12 points at a table of block numbers, slot 13 at a table of tables
      and slot 14 at a table of tables of tables.

    Extents (ext4)  The inode holds the root of a tree of extents, each
      describing a run of consecutive blocks. Leaves hold extents; index
      nodes point at lower levels.

  For writing extent files the whole extent list is loaded, changed and
  written back as a tree of whatever depth it needs
  (FileSystem.Ext.ExtentList). That keeps a single code path for
  appending, filling holes and truncating.

  A physical block number of zero means "not allocated" (a hole), which
  reads back as zeros. Every block a file owns, including indirect tables
  and extent tree blocks, is counted in the inode's block count (in
  512-byte units).
}
unit FileSystem.Ext.Blocks;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types,
  FileSystem.Ext.Structures,
  FileSystem.Ext.Volume;

function NodeUsesExtents(Node: PExtNode): Boolean;

function MapLogicalBlock(Node: PExtNode; LogicalBlock: LongWord; out PhysicalBlock: QWord): TFileSystemStatus;

{ Makes sure blocks FirstLogical .. FirstLogical + Count - 1 are allocated
  (newly allocated blocks are zero filled). }
function AllocateBlockRange(Node: PExtNode; FirstLogical: LongWord; Count: LongWord): TFileSystemStatus;

{ Releases every block at or after KeepBlocks (a block count). }
function ReleaseBlocksFrom(Node: PExtNode; KeepBlocks: LongWord): TFileSystemStatus;

{ Initializes the inode's block area as an empty extent tree. }
procedure InitializeEmptyExtentTree(Node: PExtNode);

{ Reads data of the node, treating holes as zeros. }
function ReadNodeData(Node: PExtNode; Offset: QWord; ByteCount: QWord; Buffer: PByte): TFileSystemStatus;
{ Writes data into already allocated blocks (Source = nil writes zeros). }
function WriteNodeData(Node: PExtNode; Offset: QWord; ByteCount: QWord; Source: PByte): TFileSystemStatus;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  FileSystem.Ext.ExtentList,
  FileSystem.Ext.InlineData,
  FileSystem.Ext.Allocation,
  FileSystem.Ext.Quota,
  FileSystem.Ext.Encryption;

function NodeUsesExtents(Node: PExtNode): Boolean;
begin
  Result := (InodeRecord(Node)^.Flags and InodeFlagExtents) <> 0;
end;

{ --- Reading: extent trees ------------------------------------------- }

{ The entry of a node that covers LogicalBlock: the last whose first
  block is at or before it (Count > 0). }
function ChooseExtentEntry(Entries: PExtentEntry; Count: LongWord; LogicalBlock: LongWord): LongWord;
var
  Lower, Upper, Middle: LongWord;
begin
  Lower := 1;
  Upper := Count;
  while Lower < Upper do
  begin
    Middle := Lower + (Upper - Lower) div 2;
    if Entries[Middle].LogicalBlock > LogicalBlock then
      Upper := Middle
    else
      Lower := Middle + 1;
  end;
  Result := Lower - 1;
end;

function MapThroughExtents(Node: PExtNode; LogicalBlock: LongWord; out PhysicalBlock: QWord): TFileSystemStatus;
var
  Ext: PExtVolume;
  Header: PExtentHeader;
  Entries: PExtentEntry;
  Entry: PExtentEntry;
  Data: PByte;
  Level: Integer;
  Length: LongWord;
  Child: QWord;
  ParentDepth: Word;
begin
  PhysicalBlock := 0;
  Ext := ExtVolumeOf(@Node^.Common);
  if Node^.HasCachedExtent and (LogicalBlock >= Node^.CachedLogical) and
     (LogicalBlock - Node^.CachedLogical < Node^.CachedLength) then
  begin
    if Node^.CachedPhysical <> 0 then
      PhysicalBlock := Node^.CachedPhysical + (LogicalBlock - Node^.CachedLogical);
    Exit(StatusSuccess);
  end;
  Header := PExtentHeader(@InodeRecord(Node)^.Block[0]);
  if not ExtentHeaderIsValid(Header^, ExtentRootCapacity) then
    Exit(StatusCorrupted);
  Data := nil;
  Result := StatusCorrupted; { deeper than any valid tree }
  for Level := 0 to MaximumExtentDepth do
  begin
    Entries := PExtentEntry(PByte(Header) + ExtentHeaderSize);
    if Header^.Entries = 0 then
    begin
      Result := StatusSuccess; { a hole }
      Break;
    end;
    Entry := @Entries[ChooseExtentEntry(Entries, Header^.Entries, LogicalBlock)];
    if Header^.Depth = 0 then
    begin
      Result := StatusSuccess;
      Length := ExtentLength(Entry^.Length);
      if (LogicalBlock < Entry^.LogicalBlock) or (LogicalBlock - Entry^.LogicalBlock >= Length) then
        Break; { a hole }
      Child := Entry^.StartLow or (QWord(Entry^.StartHigh) shl 32);
      if Child + Length > Ext^.BlockCount then
      begin
        Result := StatusCorrupted;
        Break;
      end;
      Node^.HasCachedExtent := True;
      Node^.CachedLogical := Entry^.LogicalBlock;
      Node^.CachedLength := Length;
      { An unwritten extent reads as zeros, like a hole. }
      if Entry^.Length > ExtentMaximumLength then
        Node^.CachedPhysical := 0
      else
      begin
        Node^.CachedPhysical := Child;
        PhysicalBlock := Child + (LogicalBlock - Entry^.LogicalBlock);
      end;
      Break;
    end;

    { Index node: down into the child, checked as it is read (into the
      buffer that may hold this node). }
    ParentDepth := Header^.Depth;
    Child := Entry^.ChildLow or (QWord(Entry^.ChildHigh) shl 32);
    if (Child < Ext^.FirstDataBlock) or (Child >= Ext^.BlockCount) then
      Break;
    if Data = nil then
    begin
      Data := PByte(AllocateKernelMemory(Ext^.BlockSize));
      if Data = nil then
      begin
        Result := StatusOutOfMemory;
        Break;
      end;
    end;
    if not ExtRead(Node^.Common.Volume, Child * Ext^.BlockSize, Ext^.BlockSize, Data) then
    begin
      Result := StatusIoError;
      Break;
    end;
    if not ExtentBlockIsValid(Node, Data, ParentDepth) then
      Break;
    Header := PExtentHeader(Data);
  end;
  FreeKernelMemory(Data);
end;

{ --- Reading: block pointers ----------------------------------------- }

function ReadBlockPointer(Volume: PVolume; TableBlock: QWord; Index: QWord; out Value: LongWord): Boolean;
var
  Ext: PExtVolume;
begin
  Ext := PExtVolume(Volume^.DriverData);
  Result := ExtRead(Volume, TableBlock * Ext^.BlockSize + Index * 4, 4, @Value);
end;

function WriteBlockPointer(Volume: PVolume; TableBlock: QWord; Index: QWord; Value: LongWord): Boolean;
var
  Ext: PExtVolume;
begin
  Ext := PExtVolume(Volume^.DriverData);
  Result := ExtWriteMetadata(Volume, TableBlock * Ext^.BlockSize + Index * 4, 4, @Value);
end;

{ Works out which inode slot and how many levels of tables lead to a
  logical block, and the block's position below that slot. }
function LocateBlockPointer(Ext: PExtVolume; LogicalBlock: LongWord; out Slot: Integer;
  out LevelCount: Integer; out Remaining: QWord): Boolean;
var
  PointersPerBlock: QWord;
begin
  PointersPerBlock := Ext^.BlockSize div 4;
  Remaining := LogicalBlock;
  Result := True;

  if Remaining < DirectBlockCount then
  begin
    Slot := Integer(Remaining);
    LevelCount := 0;
    Exit;
  end;
  Remaining := Remaining - DirectBlockCount;

  if Remaining < PointersPerBlock then
  begin
    Slot := SingleIndirectSlot;
    LevelCount := 1;
    Exit;
  end;
  Remaining := Remaining - PointersPerBlock;

  if Remaining < PointersPerBlock * PointersPerBlock then
  begin
    Slot := DoubleIndirectSlot;
    LevelCount := 2;
    Exit;
  end;
  Remaining := Remaining - PointersPerBlock * PointersPerBlock;

  Slot := TripleIndirectSlot;
  LevelCount := 3;
  Result := Remaining < PointersPerBlock * PointersPerBlock * PointersPerBlock;
end;

function BlocksCoveredPerEntry(Ext: PExtVolume; Level: Integer): QWord;
var
  Multiplication: Integer;
begin
  { An entry in a table at Level covers PointersPerBlock^(Level - 1). }
  Result := 1;
  for Multiplication := 2 to Level do
    Result := Result * (Ext^.BlockSize div 4);
end;

function MapThroughBlockPointers(Node: PExtNode; LogicalBlock: LongWord;
  out PhysicalBlock: QWord): TFileSystemStatus;
var
  Ext: PExtVolume;
  Slot: Integer;
  LevelCount: Integer;
  Level: Integer;
  Remaining: QWord;
  PerEntry: QWord;
  TableBlock: LongWord;
  NextBlock: LongWord;
begin
  PhysicalBlock := 0;
  Ext := ExtVolumeOf(@Node^.Common);
  if not LocateBlockPointer(Ext, LogicalBlock, Slot, LevelCount, Remaining) then
    Exit(StatusCorrupted);

  TableBlock := InodeRecord(Node)^.Block[Slot];
  for Level := LevelCount downto 1 do
  begin
    if TableBlock = 0 then
      Exit(StatusSuccess); { a hole }
    if TableBlock >= Ext^.BlockCount then
      Exit(StatusCorrupted);
    PerEntry := BlocksCoveredPerEntry(Ext, Level);
    if not ReadBlockPointer(Node^.Common.Volume, TableBlock, Remaining div PerEntry, NextBlock) then
      Exit(StatusIoError);
    Remaining := Remaining mod PerEntry;
    TableBlock := NextBlock;
  end;

  PhysicalBlock := TableBlock;
  Result := StatusSuccess;
end;

function MapLogicalBlock(Node: PExtNode; LogicalBlock: LongWord; out PhysicalBlock: QWord): TFileSystemStatus;
begin
  if NodeUsesExtents(Node) then
    Result := MapThroughExtents(Node, LogicalBlock, PhysicalBlock)
  else
    Result := MapThroughBlockPointers(Node, LogicalBlock, PhysicalBlock);
end;

{ --- Writing: block pointers ----------------------------------------- }

function GoalNear(Node: PExtNode; LogicalBlock: LongWord): QWord;
var
  Ext: PExtVolume;
  Previous: QWord;
begin
  Ext := ExtVolumeOf(@Node^.Common);
  if (LogicalBlock > 0) and (MapLogicalBlock(Node, LogicalBlock - 1, Previous) = StatusSuccess) and
     (Previous <> 0) then
    Exit(Previous + 1);
  Result := QWord(Ext^.FirstDataBlock) +
    QWord(GroupOfInode(Ext, Node^.InodeNumber)) * Ext^.BlocksPerGroup;
end;

function AllocateBlockPointer(Node: PExtNode; LogicalBlock: LongWord): TFileSystemStatus;
var
  Ext: PExtVolume;
  Volume: PVolume;
  Slot: Integer;
  LevelCount: Integer;
  Level: Integer;
  Remaining: QWord;
  PerEntry: QWord;
  Index: QWord;
  TableBlock: QWord;
  NextBlock: LongWord;
  NewBlock: QWord;
  Goal: QWord;
begin
  Ext := ExtVolumeOf(@Node^.Common);
  Volume := Node^.Common.Volume;
  if not LocateBlockPointer(Ext, LogicalBlock, Slot, LevelCount, Remaining) then
    Exit(StatusNoSpace);
  Goal := GoalNear(Node, LogicalBlock);

  { The inode slot itself. }
  if InodeRecord(Node)^.Block[Slot] = 0 then
  begin
    Result := AllocateBlock(Volume, Goal, NewBlock);
    if Result <> StatusSuccess then
      Exit;
    InodeRecord(Node)^.Block[Slot] := LongWord(NewBlock);
    AdjustBlockCount(Node, 1);
    Goal := NewBlock + 1;
  end;
  TableBlock := InodeRecord(Node)^.Block[Slot];

  for Level := LevelCount downto 1 do
  begin
    PerEntry := BlocksCoveredPerEntry(Ext, Level);
    Index := Remaining div PerEntry;
    Remaining := Remaining mod PerEntry;
    if not ReadBlockPointer(Volume, TableBlock, Index, NextBlock) then
      Exit(StatusIoError);
    if NextBlock = 0 then
    begin
      Result := AllocateBlock(Volume, Goal, NewBlock);
      if Result <> StatusSuccess then
        Exit;
      if not WriteBlockPointer(Volume, TableBlock, Index, LongWord(NewBlock)) then
        Exit(StatusIoError);
      AdjustBlockCount(Node, 1);
      NextBlock := LongWord(NewBlock);
      Goal := NewBlock + 1;
    end;
    TableBlock := NextBlock;
  end;
  Result := StatusSuccess;
end;

{ Releases blocks at or after KeepBlocks below one table. Returns in
  IsEmpty whether every pointer in the table is now zero. }
function ReleaseInTable(Node: PExtNode; TableBlock: QWord; Level: Integer; FirstLogical: QWord;
  KeepBlocks: QWord; out IsEmpty: Boolean): TFileSystemStatus;
var
  Ext: PExtVolume;
  Volume: PVolume;
  PointersPerBlock: QWord;
  PerEntry: QWord;
  Index: QWord;
  EntryBlock: LongWord;
  EntryFirstLogical: QWord;
  ChildIsEmpty: Boolean;
begin
  Ext := ExtVolumeOf(@Node^.Common);
  Volume := Node^.Common.Volume;
  PointersPerBlock := Ext^.BlockSize div 4;
  PerEntry := BlocksCoveredPerEntry(Ext, Level);
  IsEmpty := True;

  Index := 0;
  while Index < PointersPerBlock do
  begin
    if not ReadBlockPointer(Volume, TableBlock, Index, EntryBlock) then
      Exit(StatusIoError);
    EntryFirstLogical := FirstLogical + Index * PerEntry;

    if (EntryBlock <> 0) and (EntryFirstLogical + PerEntry > KeepBlocks) then
    begin
      if Level = 1 then
        ChildIsEmpty := True
      else
      begin
        Result := ReleaseInTable(Node, EntryBlock, Level - 1, EntryFirstLogical, KeepBlocks, ChildIsEmpty);
        if Result <> StatusSuccess then
          Exit;
      end;
      { A data block (level 1) at or past the cut, or a table emptied by
        the cut, is released. }
      if ((Level = 1) and (EntryFirstLogical >= KeepBlocks)) or ((Level > 1) and ChildIsEmpty) then
      begin
        Result := FreeBlock(Volume, EntryBlock);
        if Result <> StatusSuccess then
          Exit;
        AdjustBlockCount(Node, -1);
        if not WriteBlockPointer(Volume, TableBlock, Index, 0) then
          Exit(StatusIoError);
        EntryBlock := 0;
      end;
    end;

    if EntryBlock <> 0 then
      IsEmpty := False;
    Inc(Index);
  end;
  Result := StatusSuccess;
end;

function ReleaseBlockPointers(Node: PExtNode; KeepBlocks: LongWord): TFileSystemStatus;
var
  Ext: PExtVolume;
  Volume: PVolume;
  Inode: PInode;
  Slot: Integer;
  PointersPerBlock: QWord;
  FirstLogical: QWord;
  Level: Integer;
  TableIsEmpty: Boolean;
begin
  Ext := ExtVolumeOf(@Node^.Common);
  Volume := Node^.Common.Volume;
  Inode := InodeRecord(Node);
  PointersPerBlock := Ext^.BlockSize div 4;

  for Slot := 0 to DirectBlockCount - 1 do
  begin
    if (LongWord(Slot) >= KeepBlocks) and (Inode^.Block[Slot] <> 0) then
    begin
      Result := FreeBlock(Volume, Inode^.Block[Slot]);
      if Result <> StatusSuccess then
        Exit;
      AdjustBlockCount(Node, -1);
      Inode^.Block[Slot] := 0;
    end;
  end;

  FirstLogical := DirectBlockCount;
  for Level := 1 to 3 do
  begin
    Slot := SingleIndirectSlot + Level - 1;
    if Inode^.Block[Slot] <> 0 then
    begin
      Result := ReleaseInTable(Node, Inode^.Block[Slot], Level, FirstLogical, KeepBlocks, TableIsEmpty);
      if Result <> StatusSuccess then
        Exit;
      if TableIsEmpty then
      begin
        Result := FreeBlock(Volume, Inode^.Block[Slot]);
        if Result <> StatusSuccess then
          Exit;
        AdjustBlockCount(Node, -1);
        Inode^.Block[Slot] := 0;
      end;
    end;
    FirstLogical := FirstLogical + BlocksCoveredPerEntry(Ext, Level) * PointersPerBlock;
  end;
  Result := StatusSuccess;
end;

{ --- Writing: extent lists ------------------------------------------- }

function GoalFromList(Node: PExtNode; const List: TExtentList; LogicalBlock: LongWord): QWord;
var
  Previous: QWord;
begin
  { Right after the block before this one, if it is mapped. }
  Previous := 0;
  if LogicalBlock > 0 then
    Previous := ListPhysicalOf(List, LogicalBlock - 1);
  if Previous <> 0 then
    Result := Previous + 1
  else
    Result := GoalNearInode(Node);
end;

{ The tree could not be written (no room for its blocks): the blocks
  this call took for data in FirstLogical .. LastLogical go back, as the
  tree on the disk does not have them. }
procedure ReturnNewBlocks(Node: PExtNode; var List: TExtentList; FirstLogical, LastLogical: LongWord);
var
  LogicalBlock: LongWord;
  OnDisk: QWord;
  InList: QWord;
begin
  LogicalBlock := LastLogical + 1;
  while LogicalBlock > FirstLogical do
  begin
    Dec(LogicalBlock);
    InList := ListPhysicalOf(List, LogicalBlock);
    if (InList <> 0) and (MapThroughExtents(Node, LogicalBlock, OnDisk) = StatusSuccess) and (OnDisk = 0) then
    begin
      RemoveLastBlockFromList(List, LogicalBlock);
      { With bigalloc the cluster goes back once no block of it is left. }
      if ListClusterOf(List, ExtVolumeOf(@Node^.Common), LogicalBlock) = 0 then
      begin
        FreeBlock(Node^.Common.Volume, InList);
        AdjustBlockCount(Node, -1);
      end;
    end;
  end;
end;

{ A block for LogicalBlock: with bigalloc, in the cluster the file
  already has for that part of it if it has one (TookCluster False);
  otherwise a new cluster, the block at the same place in it as
  LogicalBlock in its logical cluster. }
function AllocateDataBlock(Node: PExtNode; const List: TExtentList; LogicalBlock: LongWord;
  out Block: QWord; out TookCluster: Boolean): TFileSystemStatus;
var
  Ext: PExtVolume;
  Cluster: QWord;
  Offset: LongWord;
begin
  Ext := ExtVolumeOf(@Node^.Common);
  Offset := LogicalBlock and (Ext^.ClusterRatio - 1);
  Cluster := ListClusterOf(List, Ext, LogicalBlock);
  TookCluster := Cluster = 0;
  if Cluster <> 0 then
  begin
    Block := Cluster + Offset;
    if Block >= Ext^.BlockCount then
      Exit(StatusCorrupted);
    Exit(ZeroNewBlock(Node^.Common.Volume, Block));
  end;
  Result := CheckNodeSpace(Node, Ext^.BlockSize shl Ext^.ClusterShift);
  if Result <> StatusSuccess then
    Exit;
  Result := AllocateBlock(Node^.Common.Volume, GoalFromList(Node, List, LogicalBlock), Block, Offset);
end;

function AllocateExtentRange(Node: PExtNode; FirstLogical: LongWord; Count: LongWord): TFileSystemStatus;
var
  List: TExtentList;
  Offset: LongWord;
  LogicalBlock: LongWord;
  NewBlock: QWord;
  Changed: Boolean;
  TookCluster: Boolean;
  StoreStatus: TFileSystemStatus;
begin
  Result := LoadExtentList(Node, List);
  if Result <> StatusSuccess then
  begin
    FreeExtentList(List);
    Exit;
  end;

  Changed := False;
  Offset := 0;
  while Offset < Count do
  begin
    LogicalBlock := FirstLogical + Offset;
    if not ListMapsBlock(List, LogicalBlock) then
    begin
      Result := AllocateDataBlock(Node, List, LogicalBlock, NewBlock, TookCluster);
      if Result <> StatusSuccess then
        Break;
      if TookCluster then
        AdjustBlockCount(Node, 1);
      if not AddBlockToList(List, LogicalBlock, NewBlock) then
      begin
        if TookCluster then
        begin
          FreeBlock(Node^.Common.Volume, NewBlock);
          AdjustBlockCount(Node, -1);
        end;
        Result := StatusOutOfMemory;
        Break;
      end;
      Changed := True;
    end;
    Inc(Offset);
  end;

  { Store even after a failure, so blocks already taken are recorded;
    if the tree itself finds no room, they are given back. }
  if Changed then
  begin
    StoreStatus := StoreExtentList(Node, List);
    if StoreStatus <> StatusSuccess then
    begin
      if Offset >= Count then
        Offset := Count - 1;
      ReturnNewBlocks(Node, List, FirstLogical, FirstLogical + Offset);
      if Result = StatusSuccess then
        Result := StoreStatus;
    end;
  end;
  FreeExtentList(List);
end;

{ The cluster number (block shr ClusterShift) that a block kept below
  KeepBlocks, in the logical cluster KeepBlocks is in, is mapped to;
  High(QWord) if none is. }
function KeptClusterOf(const List: TExtentList; Ext: PExtVolume; KeepBlocks: LongWord): QWord;
var
  Logical: LongWord;
  Physical: QWord;
begin
  Result := High(QWord);
  Logical := KeepBlocks and not (Ext^.ClusterRatio - 1);
  while Logical < KeepBlocks do
  begin
    if ListMapsBlock(List, Logical) then
    begin
      Physical := ListClusterOf(List, Ext, Logical);
      if Physical <> 0 then
        Result := Physical shr Ext^.ClusterShift;
      Exit;
    end;
    Inc(Logical);
  end;
end;

function ReleaseExtentsFrom(Node: PExtNode; KeepBlocks: LongWord): TFileSystemStatus;
var
  List: TExtentList;
  Index: LongWord;
  WriteIndex: LongWord;
  Extent: TExtentRecord;
  Length: LongWord;
  KeepLength: LongWord;
  BlockIndex: LongWord;
  IsUnwritten: Boolean;
  Ext: PExtVolume;
  Physical: QWord;
  SharedCluster: QWord;
  LastFreedCluster: QWord;
begin
  Result := LoadExtentList(Node, List);
  if Result <> StatusSuccess then
  begin
    FreeExtentList(List);
    Exit;
  end;

  { With bigalloc a cluster is freed once: not the one the kept part
    still has blocks in (the logical cluster of the last kept block),
    and each other only at the first of its blocks. }
  Ext := ExtVolumeOf(@Node^.Common);
  SharedCluster := High(QWord);
  if (Ext^.ClusterRatio > 1) and (KeepBlocks > 0) and ((KeepBlocks and (Ext^.ClusterRatio - 1)) <> 0) then
    SharedCluster := KeptClusterOf(List, Ext, KeepBlocks);
  LastFreedCluster := High(QWord);

  WriteIndex := 0;
  Index := 0;
  while Index < List.Count do
  begin
    Extent := List.Extents[Index];
    Length := ExtentLength(Extent.RawLength);
    IsUnwritten := Extent.RawLength > ExtentMaximumLength;

    if Extent.LogicalBlock >= KeepBlocks then
      KeepLength := 0
    else if Extent.LogicalBlock + Length > KeepBlocks then
      KeepLength := KeepBlocks - Extent.LogicalBlock
    else
      KeepLength := Length;

    BlockIndex := KeepLength;
    while BlockIndex < Length do
    begin
      Physical := Extent.PhysicalBlock + BlockIndex;
      if ((Physical shr Ext^.ClusterShift) <> SharedCluster) and
         ((Physical shr Ext^.ClusterShift) <> LastFreedCluster) then
      begin
        Result := FreeBlock(Node^.Common.Volume, Physical);
        if Result <> StatusSuccess then
        begin
          FreeExtentList(List);
          Exit;
        end;
        AdjustBlockCount(Node, -1);
        LastFreedCluster := Physical shr Ext^.ClusterShift;
      end;
      Inc(BlockIndex);
    end;

    if KeepLength > 0 then
    begin
      if IsUnwritten then
        Extent.RawLength := Word(KeepLength + ExtentMaximumLength)
      else
        Extent.RawLength := Word(KeepLength);
      List.Extents[WriteIndex] := Extent;
      Inc(WriteIndex);
    end;
    Inc(Index);
  end;
  List.Count := WriteIndex;

  Result := StoreExtentList(Node, List);
  FreeExtentList(List);
end;

procedure InitializeEmptyExtentTree(Node: PExtNode);
var
  Root: PExtentHeader;
begin
  Node^.HasCachedExtent := False;
  FillMemory(@InodeRecord(Node)^.Block[0], BlockPointerSlots * 4, 0);
  Root := PExtentHeader(@InodeRecord(Node)^.Block[0]);
  Root^.Magic := ExtentMagic;
  Root^.Entries := 0;
  Root^.Maximum := ExtentRootCapacity;
  Root^.Depth := 0;
  InodeRecord(Node)^.Flags := InodeRecord(Node)^.Flags or InodeFlagExtents;
end;

{ --- Public allocation routines -------------------------------------- }

function AllocateBlockRange(Node: PExtNode; FirstLogical: LongWord; Count: LongWord): TFileSystemStatus;
var
  Offset: LongWord;
  PhysicalBlock: QWord;
begin
  if Count = 0 then
    Exit(StatusSuccess);
  if (InodeRecord(Node)^.Flags and InodeFlagInlineData) <> 0 then
    Exit(StatusUnsupported);
  if NodeUsesExtents(Node) then
    Exit(AllocateExtentRange(Node, FirstLogical, Count));
  { Block maps cannot hold clusters (bigalloc needs extents). }
  if ExtVolumeOf(@Node^.Common)^.ClusterRatio > 1 then
    Exit(StatusUnsupported);

  Offset := 0;
  while Offset < Count do
  begin
    Result := MapThroughBlockPointers(Node, FirstLogical + Offset, PhysicalBlock);
    if Result <> StatusSuccess then
      Exit;
    if PhysicalBlock = 0 then
    begin
      Result := CheckNodeSpace(Node, ExtVolumeOf(@Node^.Common)^.BlockSize);
      if Result <> StatusSuccess then
        Exit;
      Result := AllocateBlockPointer(Node, FirstLogical + Offset);
      if Result <> StatusSuccess then
        Exit;
    end;
    Inc(Offset);
  end;
  Result := StatusSuccess;
end;

function ReleaseBlocksFrom(Node: PExtNode; KeepBlocks: LongWord): TFileSystemStatus;
begin
  { Inline data owns no blocks: freeing everything drops it; a cut
    elsewhere is the size's alone. }
  if NodeHasInlineData(Node) then
  begin
    if KeepBlocks = 0 then
      DropInlineData(Node);
    Exit(StatusSuccess);
  end;
  if NodeUsesExtents(Node) then
    Result := ReleaseExtentsFrom(Node, KeepBlocks)
  else
    Result := ReleaseBlockPointers(Node, KeepBlocks);
end;

{ --- Data access ----------------------------------------------------- }

function TransferNodeData(Node: PExtNode; Offset: QWord; ByteCount: QWord; Buffer: PByte;
  IsWrite: Boolean): TFileSystemStatus;
var
  Ext: PExtVolume;
  Volume: PVolume;
  LogicalBlock: QWord;
  OffsetInBlock: QWord;
  ChunkBytes: QWord;
  PhysicalBlock: QWord;
  Succeeded: Boolean;
  IsFileData: Boolean;
begin
  Ext := ExtVolumeOf(@Node^.Common);
  Volume := Node^.Common.Volume;
  { Regular files' contents are data; directories' and symbolic links'
    are metadata, journaled. }
  IsFileData := (InodeRecord(Node)^.Mode and ModeTypeMask) = ModeTypeRegular;

  { Small files may live inside the inode (FileSystem.Ext.InlineData);
    they are moved to blocks before they are written. Encrypted files
    never are (Linux keeps them out of the inode). }
  if NodeHasInlineData(Node) then
  begin
    if NodeIsEncrypted(Node) then
      Exit(StatusUnsupported);
    if IsWrite then
      Exit(StatusUnsupported);
    Exit(ReadInlineData(Node, Offset, ByteCount, Buffer));
  end;

  if IsFileData and NodeIsEncrypted(Node) then
    Exit(TransferEncryptedData(Node, Offset, ByteCount, Buffer, IsWrite));

  while ByteCount > 0 do
  begin
    LogicalBlock := Offset div Ext^.BlockSize;
    if LogicalBlock > High(LongWord) then
      Exit(StatusCorrupted);
    OffsetInBlock := Offset mod Ext^.BlockSize;
    ChunkBytes := Ext^.BlockSize - OffsetInBlock;
    if ChunkBytes > ByteCount then
      ChunkBytes := ByteCount;

    Result := MapLogicalBlock(Node, LongWord(LogicalBlock), PhysicalBlock);
    if Result <> StatusSuccess then
      Exit;

    if PhysicalBlock = 0 then
    begin
      if IsWrite then
        Exit(StatusCorrupted); { the caller should have allocated it }
      ZeroMemory(Buffer, ChunkBytes);
    end
    else
    begin
      if not IsWrite then
        Succeeded := ExtRead(Volume, PhysicalBlock * Ext^.BlockSize + OffsetInBlock, ChunkBytes, Buffer)
      else if IsFileData then
        Succeeded := ExtWriteData(Volume, PhysicalBlock * Ext^.BlockSize + OffsetInBlock, ChunkBytes, Buffer)
      else
        Succeeded := ExtWriteMetadata(Volume, PhysicalBlock * Ext^.BlockSize + OffsetInBlock, ChunkBytes,
          Buffer);
      if not Succeeded then
        Exit(StatusIoError);
    end;

    if Buffer <> nil then
      Buffer := Buffer + ChunkBytes;
    Offset := Offset + ChunkBytes;
    ByteCount := ByteCount - ChunkBytes;
  end;
  Result := StatusSuccess;
end;

function ReadNodeData(Node: PExtNode; Offset: QWord; ByteCount: QWord; Buffer: PByte): TFileSystemStatus;
begin
  Result := TransferNodeData(Node, Offset, ByteCount, Buffer, False);
end;

function WriteNodeData(Node: PExtNode; Offset: QWord; ByteCount: QWord; Source: PByte): TFileSystemStatus;
begin
  Result := TransferNodeData(Node, Offset, ByteCount, Source, True);
end;

end.
