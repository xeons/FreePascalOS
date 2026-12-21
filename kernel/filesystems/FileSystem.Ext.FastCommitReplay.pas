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
  Replaying the fast commits of an ext4 journal (FileSystem.Ext.FastCommit
  reads and checks them) on the mounted volume, after the log's full
  commits are replayed and before the journal is written again. Changes
  are written in place, so the tags are applied in a way that can be
  repeated: a replay cut short is done again from the start.

  The tags, in the order they were logged:
    inode         the inode as it was (all but its block map: an extent
                  mapped inode keeps the tree on the disk, which the range
                  tags bring up to date; a new one starts with an empty
                  tree)
    add range     maps logical blocks to physical ones (an extent)
    delete range  unmaps logical blocks and frees what they mapped
    create        names a new inode in a folder (a new folder gets its
                  "." and ".." entries)
    link, unlink  adds or removes a name; the link count follows, and an
                  inode left without a name is freed

  Directory blocks are not in fast commits (they are journaled metadata),
  which is why names are replayed into the folder blocks on the disk.
  Blocks a range tag maps are claimed in the block bitmap before
  anything else, so that new extent tree blocks are never taken from
  them; at the end, everything the changed inodes map is claimed again.
}
unit FileSystem.Ext.FastCommitReplay;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types,
  FileSystem.Ext.FastCommit;

function ReplayFastCommits(Volume: PVolume; const Log: TFastCommitLog): TFileSystemStatus;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  FileSystem.Ext.Structures,
  FileSystem.Ext.Volume,
  FileSystem.Ext.Allocation,
  FileSystem.Ext.ExtentList,
  FileSystem.Ext.Blocks,
  FileSystem.Ext.Directories,
  FileSystem.Ext.Write;

const
  { Where i_block starts in an inode, and what follows it. }
  InodeBlockMapOffset = 40;
  InodeAfterBlockMapOffset = 100;
  InodeBlockMapSize = InodeAfterBlockMapOffset - InodeBlockMapOffset;
  MaximumNameLength = 255;

type
  TReplay = record
    Volume: PVolume;
    Ext: PExtVolume;
    Log: PFastCommitLog;
    { The inodes the tags changed. }
    Touched: PLongWord;
    TouchedCount: LongWord;
    TouchedCapacity: LongWord;
  end;

  { A range tag: an extent of an inode. }
  TRangeTag = record
    InodeNumber: LongWord;
    Logical: LongWord;
    Count: LongWord;
    Physical: QWord;
    IsUnwritten: Boolean;
  end;

function ReadLittle16(Data: PByte): Word;
begin
  Result := Word(Data[0]) or (Word(Data[1]) shl 8);
end;

function ReadLittle32(Data: PByte): LongWord;
begin
  Result := LongWord(Data[0]) or (LongWord(Data[1]) shl 8) or (LongWord(Data[2]) shl 16) or
    (LongWord(Data[3]) shl 24);
end;

procedure ReadAddRange(const Tag: TFastCommitTag; out Range: TRangeTag);
var
  RawLength: Word;
begin
  Range.InodeNumber := ReadLittle32(Tag.Body);
  Range.Logical := ReadLittle32(Tag.Body + 4);
  RawLength := ReadLittle16(Tag.Body + 8);
  Range.IsUnwritten := RawLength > ExtentMaximumLength;
  Range.Count := ExtentLength(RawLength);
  Range.Physical := (QWord(ReadLittle16(Tag.Body + 10)) shl 32) or ReadLittle32(Tag.Body + 12);
end;

function RangeIsValid(Ext: PExtVolume; const Range: TRangeTag): Boolean;
begin
  Result := (Range.Physical >= Ext^.FirstDataBlock) and (Range.Physical < Ext^.BlockCount) and
    (Range.Count <= Ext^.BlockCount - Range.Physical) and
    (QWord(Range.Logical) + Range.Count <= QWord(High(LongWord)) + 1);
end;

{ --- Inodes ------------------------------------------------------------- }

function OpenInode(var Replay: TReplay; InodeNumber: LongWord; out Node: PExtNode): TFileSystemStatus;
begin
  Node := PExtNode(AllocateZeroedKernelMemory(SizeOf(TExtNode)));
  if Node = nil then
    Exit(StatusOutOfMemory);
  Node^.Common.Volume := Replay.Volume;
  Node^.InodeNumber := InodeNumber;
  Result := ReadInodeBytes(Replay.Volume, InodeNumber, @Node^.InodeBytes[0]);
  if Result <> StatusSuccess then
  begin
    FreeKernelMemory(Node);
    Node := nil;
    Exit;
  end;
  RefreshNodeInformation(Node);
end;

procedure CloseInode(Node: PExtNode);
begin
  if Node <> nil then
    FreeKernelMemory(Node);
end;

function NoteTouched(var Replay: TReplay; InodeNumber: LongWord): TFileSystemStatus;
var
  Index: LongWord;
  Grown: PLongWord;
begin
  for Index := 1 to Replay.TouchedCount do
    if Replay.Touched[Index - 1] = InodeNumber then
      Exit(StatusSuccess);
  if Replay.TouchedCount = Replay.TouchedCapacity then
  begin
    Grown := PLongWord(AllocateKernelMemory((Replay.TouchedCapacity * 2 + 16) * SizeOf(LongWord)));
    if Grown = nil then
      Exit(StatusOutOfMemory);
    if Replay.TouchedCount > 0 then
      CopyMemory(Grown, Replay.Touched, Replay.TouchedCount * SizeOf(LongWord));
    if Replay.Touched <> nil then
      FreeKernelMemory(Replay.Touched);
    Replay.Touched := Grown;
    Replay.TouchedCapacity := Replay.TouchedCapacity * 2 + 16;
  end;
  Replay.Touched[Replay.TouchedCount] := InodeNumber;
  Inc(Replay.TouchedCount);
  Result := StatusSuccess;
end;

function IsDirectoryInode(Node: PExtNode): Boolean;
begin
  Result := (InodeRecord(Node)^.Mode and ModeTypeMask) = ModeTypeDirectory;
end;

function UsesExtentTree(Node: PExtNode): Boolean;
begin
  Result := NodeUsesExtents(Node) and ((InodeRecord(Node)^.Flags and InodeFlagInlineData) = 0);
end;

{ Sets the inode's block count from what it maps, its tree and its
  attribute block. }
function RecountBlocks(Node: PExtNode): TFileSystemStatus;
var
  List: TExtentList;
  Blocks: QWord;
  Index: LongWord;
begin
  if not UsesExtentTree(Node) then
    Exit(StatusSuccess);
  Result := LoadExtentList(Node, List);
  if Result <> StatusSuccess then
    Exit;
  Blocks := List.TreeBlockCount;
  for Index := 1 to List.Count do
    Blocks := Blocks + ExtentLength(List.Extents[Index - 1].RawLength);
  FreeExtentList(List);
  if (InodeRecord(Node)^.FileAclLow <> 0) or (InodeRecord(Node)^.FileAclHigh <> 0) then
    Inc(Blocks);
  SetOwnedBlocks(Node, Blocks);
end;

function ReplayInode(var Replay: TReplay; const Tag: TFastCommitTag): TFileSystemStatus;
var
  InodeNumber: LongWord;
  Raw: PByte;
  RawLength: LongWord;
  Node: PExtNode;
  Bytes: PByte;
  InUse: Boolean;
  KeepsTree: Boolean;
  OldHeader: PExtentHeader;
begin
  InodeNumber := ReadLittle32(Tag.Body);
  Raw := Tag.Body + 4;
  RawLength := Tag.BodyLength - 4;
  if RawLength > Replay.Ext^.InodeSize then
    RawLength := Replay.Ext^.InodeSize;
  Result := InodeIsInUse(Replay.Volume, InodeNumber, InUse);
  if Result <> StatusSuccess then
    Exit;
  Result := OpenInode(Replay, InodeNumber, Node);
  { An inode that was free may hold anything: it is written over. }
  if (Result = StatusCorrupted) and not InUse then
  begin
    Node := PExtNode(AllocateZeroedKernelMemory(SizeOf(TExtNode)));
    if Node = nil then
      Exit(StatusOutOfMemory);
    Node^.Common.Volume := Replay.Volume;
    Node^.InodeNumber := InodeNumber;
    Result := StatusSuccess;
  end;
  if Result <> StatusSuccess then
    Exit;

  Bytes := @Node^.InodeBytes[0];
  OldHeader := PExtentHeader(Bytes + InodeBlockMapOffset);
  KeepsTree := InUse and UsesExtentTree(Node) and (OldHeader^.Magic = ExtentMagic);
  CopyMemory(Bytes, Raw, InodeBlockMapOffset);
  CopyMemory(Bytes + InodeAfterBlockMapOffset, Raw + InodeAfterBlockMapOffset,
    RawLength - InodeAfterBlockMapOffset);
  if not UsesExtentTree(Node) then
    CopyMemory(Bytes + InodeBlockMapOffset, Raw + InodeBlockMapOffset, InodeBlockMapSize)
  else if not KeepsTree then
    InitializeEmptyExtentTree(Node);
  RefreshNodeInformation(Node);
  Result := RecountBlocks(Node);
  if Result = StatusSuccess then
    Result := WriteNodeInode(Node);
  if (Result = StatusSuccess) and (InodeRecord(Node)^.LinksCount > 0) then
    Result := ClaimInode(Replay.Volume, InodeNumber, IsDirectoryInode(Node));
  CloseInode(Node);
  if Result = StatusSuccess then
    Result := NoteTouched(Replay, InodeNumber);
end;

{ --- Ranges ------------------------------------------------------------- }

{ Whether a range tag of the log maps Block (it must then not be freed). }
function LogMapsBlock(const Replay: TReplay; Block: QWord): Boolean;
var
  Position: LongWord;
  Tag: TFastCommitTag;
  Range: TRangeTag;
begin
  Position := 0;
  while NextFastCommitTag(Replay.Log^, Position, Tag) do
    if Tag.TagType = FastCommitTagAddRange then
    begin
      ReadAddRange(Tag, Range);
      if (Block >= Range.Physical) and (Block - Range.Physical < Range.Count) then
        Exit(True);
    end;
  Result := False;
end;

{ Opens the inode of a range tag; Node stays nil for one not in use
  (its ranges are passed over, as it may have been freed since). }
function OpenRangeInode(var Replay: TReplay; InodeNumber: LongWord; out Node: PExtNode): TFileSystemStatus;
var
  InUse: Boolean;
begin
  Node := nil;
  Result := InodeIsInUse(Replay.Volume, InodeNumber, InUse);
  if (Result <> StatusSuccess) or not InUse then
    Exit;
  Result := OpenInode(Replay, InodeNumber, Node);
  if (Result = StatusSuccess) and not UsesExtentTree(Node) then
  begin
    CloseInode(Node);
    Node := nil;
    Result := StatusCorrupted;
  end;
end;

function ReplayAddRange(var Replay: TReplay; const Tag: TFastCommitTag): TFileSystemStatus;
var
  Range: TRangeTag;
  Node: PExtNode;
  List: TExtentList;
begin
  ReadAddRange(Tag, Range);
  if Range.Count = 0 then
    Exit(StatusSuccess);
  if not RangeIsValid(Replay.Ext, Range) then
    Exit(StatusCorrupted);
  Result := OpenRangeInode(Replay, Range.InodeNumber, Node);
  if (Result <> StatusSuccess) or (Node = nil) then
    Exit;
  Result := LoadExtentList(Node, List);
  if Result = StatusSuccess then
  begin
    if not MapListRange(List, Range.Logical, Range.Count, Range.Physical, Range.IsUnwritten) then
      Result := StatusOutOfMemory
    else
      Result := StoreExtentList(Node, List);
    FreeExtentList(List);
  end;
  if Result = StatusSuccess then
    Result := ClaimBlocks(Replay.Volume, Range.Physical, Range.Count);
  if Result = StatusSuccess then
    Result := RecountBlocks(Node);
  if Result = StatusSuccess then
    Result := WriteNodeInode(Node);
  CloseInode(Node);
  if Result = StatusSuccess then
    Result := NoteTouched(Replay, Range.InodeNumber);
end;

{ Frees what List maps from First (Count blocks), except blocks the log
  maps again. }
function FreeMappedBlocks(var Replay: TReplay; const List: TExtentList; First, Count: LongWord): TFileSystemStatus;
var
  Index: LongWord;
  Extent: TExtentRecord;
  Logical, Last, ExtentEnd: QWord;
  Physical: QWord;
begin
  Result := StatusSuccess;
  Last := QWord(First) + Count;
  for Index := 1 to List.Count do
  begin
    Extent := List.Extents[Index - 1];
    ExtentEnd := QWord(Extent.LogicalBlock) + ExtentLength(Extent.RawLength);
    Logical := Extent.LogicalBlock;
    if Logical < First then
      Logical := First;
    while (Logical < ExtentEnd) and (Logical < Last) do
    begin
      Physical := Extent.PhysicalBlock + (Logical - Extent.LogicalBlock);
      if not LogMapsBlock(Replay, Physical) then
      begin
        Result := FreeBlock(Replay.Volume, Physical);
        if Result <> StatusSuccess then
          Exit;
      end;
      Inc(Logical);
    end;
  end;
end;

function ReplayDeleteRange(var Replay: TReplay; const Tag: TFastCommitTag): TFileSystemStatus;
var
  InodeNumber, First, Count: LongWord;
  Node: PExtNode;
  List: TExtentList;
begin
  InodeNumber := ReadLittle32(Tag.Body);
  First := ReadLittle32(Tag.Body + 4);
  Count := ReadLittle32(Tag.Body + 8);
  if QWord(First) + Count > QWord(High(LongWord)) + 1 then
    Count := LongWord(QWord(High(LongWord)) + 1 - First);
  if Count = 0 then
    Exit(StatusSuccess);
  Result := OpenRangeInode(Replay, InodeNumber, Node);
  if (Result <> StatusSuccess) or (Node = nil) then
    Exit;
  Result := LoadExtentList(Node, List);
  if Result = StatusSuccess then
  begin
    Result := FreeMappedBlocks(Replay, List, First, Count);
    if (Result = StatusSuccess) and not UnmapListRange(List, First, Count) then
      Result := StatusOutOfMemory;
    if Result = StatusSuccess then
      Result := StoreExtentList(Node, List);
    FreeExtentList(List);
  end;
  if Result = StatusSuccess then
    Result := RecountBlocks(Node);
  if Result = StatusSuccess then
    Result := WriteNodeInode(Node);
  CloseInode(Node);
  if Result = StatusSuccess then
    Result := NoteTouched(Replay, InodeNumber);
end;

{ --- Names -------------------------------------------------------------- }

function FileTypeOfMode(Mode: Word): Byte;
begin
  case Mode and ModeTypeMask of
    ModeTypeRegular: Result := FileTypeRegular;
    ModeTypeDirectory: Result := FileTypeDirectory;
    ModeTypeSymbolicLink: Result := FileTypeSymbolicLink;
    ModeTypeFifo: Result := FileTypeFifo;
    ModeTypeSocket: Result := FileTypeSocket;
  else
    Result := FileTypeUnknown;
  end;
end;

{ The name of a create, link or unlink tag, as a C string; False for one
  no folder may hold. }
function ReadName(const Tag: TFastCommitTag; out Name: array of Char): Boolean;
var
  Index: Integer;
  Length: LongWord;
begin
  Length := Tag.BodyLength - 8;
  if (Length = 0) or (Length > MaximumNameLength) then
    Exit(False);
  for Index := 0 to Length - 1 do
  begin
    Name[Index] := Char(Tag.Body[8 + Index]);
    if (Name[Index] = #0) or (Name[Index] = '/') then
      Exit(False);
  end;
  Name[Length] := #0;
  Result := not ((Length <= 2) and (Name[0] = '.') and ((Length = 1) or (Name[1] = '.')));
end;

{ A new folder's "." and ".." (its first block, or its inline data). }
function InitializeNewDirectory(Directory: PExtNode; ParentInode: LongWord): TFileSystemStatus;
var
  Physical: QWord;
begin
  if (InodeRecord(Directory)^.Flags and InodeFlagInlineData) <> 0 then
    Exit(SetParentEntry(Directory, ParentInode));
  Result := MapLogicalBlock(Directory, 0, Physical);
  if (Result = StatusSuccess) and (Physical = 0) then
    Result := AllocateBlockRange(Directory, 0, 1);
  if Result = StatusSuccess then
    Result := WriteInitialDirectoryBlock(Directory, ParentInode);
  if Result = StatusSuccess then
    Result := WriteNodeInode(Directory);
end;

function AddName(Parent, Child: PExtNode; Name: PChar; IsCreate: Boolean): TFileSystemStatus;
var
  Entry: TExtDirectoryEntry;
  Inode: PInode;
  NameIsTaken: Boolean;
begin
  Result := FindDirectoryEntry(Parent, Name, Entry);
  NameIsTaken := Result = StatusSuccess;
  if NameIsTaken and (Entry.InodeNumber = Child^.InodeNumber) then
    Exit(StatusSuccess);
  if not NameIsTaken and (Result <> StatusNotFound) then
    Exit;
  Result := PrepareDirectoryForChange(Parent);
  if Result <> StatusSuccess then
    Exit;
  { The name of another inode (written by an earlier commit) goes. }
  if NameIsTaken then
  begin
    Result := RemoveDirectoryEntry(Parent, Name);
    if Result <> StatusSuccess then
      Exit;
  end;

  Inode := InodeRecord(Child);
  if IsCreate then
  begin
    Result := ClaimInode(Child^.Common.Volume, Child^.InodeNumber, IsDirectoryInode(Child));
    if (Result = StatusSuccess) and IsDirectoryInode(Child) then
      Result := InitializeNewDirectory(Child, Parent^.InodeNumber);
    if Result <> StatusSuccess then
      Exit;
    if Inode^.LinksCount = 0 then
      Inode^.LinksCount := 1;
  end
  else if Inode^.LinksCount < High(Word) then
    Inc(Inode^.LinksCount);
  Result := AddDirectoryEntry(Parent, Name, Child^.InodeNumber, FileTypeOfMode(Inode^.Mode));
  if Result = StatusSuccess then
    Result := WriteNodeInode(Child);
  if Result = StatusSuccess then
    Result := WriteNodeInode(Parent);
end;

function RemoveName(Parent, Child: PExtNode; Name: PChar): TFileSystemStatus;
var
  Entry: TExtDirectoryEntry;
  Inode: PInode;
begin
  Result := FindDirectoryEntry(Parent, Name, Entry);
  if (Result = StatusNotFound) or ((Result = StatusSuccess) and (Entry.InodeNumber <> Child^.InodeNumber)) then
    Exit(StatusSuccess);
  if Result <> StatusSuccess then
    Exit;
  Result := PrepareDirectoryForChange(Parent);
  if Result = StatusSuccess then
    Result := RemoveDirectoryEntry(Parent, Name);
  if Result = StatusSuccess then
    Result := WriteNodeInode(Parent);
  if Result <> StatusSuccess then
    Exit;
  { A folder has one name only; a file goes with its last one. }
  Inode := InodeRecord(Child);
  if IsDirectoryInode(Child) or (Inode^.LinksCount <= 1) then
    DiscardInode(Child, IsDirectoryInode(Child))
  else
  begin
    Dec(Inode^.LinksCount);
    Result := WriteNodeInode(Child);
  end;
end;

function ReplayName(var Replay: TReplay; const Tag: TFastCommitTag): TFileSystemStatus;
var
  Name: array[0..MaximumNameLength] of Char;
  Parent, Child: PExtNode;
begin
  if not ReadName(Tag, Name) then
    Exit(StatusCorrupted);
  Result := OpenInode(Replay, ReadLittle32(Tag.Body), Parent);
  if Result <> StatusSuccess then
    Exit;
  Result := OpenInode(Replay, ReadLittle32(Tag.Body + 4), Child);
  if Result <> StatusSuccess then
  begin
    CloseInode(Parent);
    Exit;
  end;
  if not IsDirectoryInode(Parent) or (Child^.InodeNumber = Parent^.InodeNumber) then
    Result := StatusCorrupted
  else if Tag.TagType = FastCommitTagUnlink then
    Result := RemoveName(Parent, Child, @Name[0])
  else
    Result := AddName(Parent, Child, @Name[0], Tag.TagType = FastCommitTagCreate);
  CloseInode(Child);
  CloseInode(Parent);
end;

{ --- Bitmaps ------------------------------------------------------------ }

function ClaimRangesOfLog(var Replay: TReplay): TFileSystemStatus;
var
  Position: LongWord;
  Tag: TFastCommitTag;
  Range: TRangeTag;
begin
  Result := StatusSuccess;
  Position := 0;
  while NextFastCommitTag(Replay.Log^, Position, Tag) do
    if Tag.TagType = FastCommitTagAddRange then
    begin
      ReadAddRange(Tag, Range);
      if Range.Count = 0 then
        Continue;
      if not RangeIsValid(Replay.Ext, Range) then
        Exit(StatusCorrupted);
      Result := ClaimBlocks(Replay.Volume, Range.Physical, Range.Count);
      if Result <> StatusSuccess then
        Exit;
    end;
end;

{ Everything an inode in use maps, its tree and attribute block too. }
function ClaimBlocksOfInode(var Replay: TReplay; InodeNumber: LongWord): TFileSystemStatus;
var
  Node: PExtNode;
  List: TExtentList;
  Index: LongWord;
  AttributeBlock: QWord;
begin
  Result := OpenInode(Replay, InodeNumber, Node);
  if Result <> StatusSuccess then
    Exit;
  if InodeRecord(Node)^.LinksCount = 0 then
  begin
    CloseInode(Node);
    Exit(StatusSuccess);
  end;
  AttributeBlock := InodeRecord(Node)^.FileAclLow or (QWord(InodeRecord(Node)^.FileAclHigh) shl 32);
  if AttributeBlock <> 0 then
    Result := ClaimBlocks(Replay.Volume, AttributeBlock, 1);
  if (Result = StatusSuccess) and UsesExtentTree(Node) then
  begin
    Result := LoadExtentList(Node, List);
    if Result = StatusSuccess then
    begin
      for Index := 1 to List.Count do
        if Result = StatusSuccess then
          Result := ClaimBlocks(Replay.Volume, List.Extents[Index - 1].PhysicalBlock,
            ExtentLength(List.Extents[Index - 1].RawLength));
      for Index := 1 to List.TreeBlockCount do
        if Result = StatusSuccess then
          Result := ClaimBlocks(Replay.Volume, List.TreeBlocks[Index - 1], 1);
      FreeExtentList(List);
    end;
  end;
  CloseInode(Node);
end;

function ReplayFastCommits(Volume: PVolume; const Log: TFastCommitLog): TFileSystemStatus;
var
  Replay: TReplay;
  Position: LongWord;
  Tag: TFastCommitTag;
  Index: LongWord;
begin
  FillMemory(@Replay, SizeOf(Replay), 0);
  Replay.Volume := Volume;
  Replay.Ext := PExtVolume(Volume^.DriverData);
  Replay.Log := @Log;
  Result := ClaimRangesOfLog(Replay);
  Position := 0;
  while (Result = StatusSuccess) and NextFastCommitTag(Log, Position, Tag) do
    case Tag.TagType of
      FastCommitTagInode: Result := ReplayInode(Replay, Tag);
      FastCommitTagAddRange: Result := ReplayAddRange(Replay, Tag);
      FastCommitTagDeleteRange: Result := ReplayDeleteRange(Replay, Tag);
      FastCommitTagCreate, FastCommitTagLink, FastCommitTagUnlink: Result := ReplayName(Replay, Tag);
    end;
  Index := 0;
  while (Result = StatusSuccess) and (Index < Replay.TouchedCount) do
  begin
    Result := ClaimBlocksOfInode(Replay, Replay.Touched[Index]);
    Inc(Index);
  end;
  if Replay.Touched <> nil then
    FreeKernelMemory(Replay.Touched);
  if Result = StatusSuccess then
    Result := SyncSuperblock(Volume);
end;

end.
