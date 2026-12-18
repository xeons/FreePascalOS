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
  Indexed ("htree") directories of ext3/ext4.

  A large directory keeps an index of its names' hashes (see
  FileSystem.Ext.DirectoryHash) so that a name is found by reading a
  few blocks rather than all of them:

    block 0     "." and ".." (whose record covers the rest of the
                block), then the root: the hash version and the number
                of index levels below it, then sorted (hash, block)
                entries
    index nodes one more level of (hash, block) entries, behind an
                empty record that spans the block (so that linear
                readers skip them)
    leaves      ordinary directory blocks

  Entry 0 of each node has no hash (it covers everything below the next
  one); its place holds the node's capacity and count. An entry's hash
  is where the names of its block begin; its lowest bit says that the
  block continues the names of the same hash from the block before
  (names with equal hashes never span blocks otherwise). With metadata
  checksums each index block ends in an 8-byte tail with the CRC32C of
  its used part.

  Adding a name to a full leaf splits it: the upper half of its names
  by hash go to a new block at the end of the directory, and the
  index gets an entry for it. A full index node is split in two the
  same way, and a full root moves its entries to a new node below it,
  one more level (two levels at most, three with the large_dir
  feature). Removing names leaves the index as it is, as Linux does. A
  linear directory of one block that is full becomes indexed when the
  volume has the dir_index feature.
}
unit FileSystem.Ext.DirectoryIndex;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types,
  FileSystem.Ext.Structures,
  FileSystem.Ext.Volume;

type
  { A name found in a leaf: its record, and the leaf. }
  TIndexedEntry = record
    LogicalBlock: LongWord;
    OffsetInBlock: LongWord;
    InodeNumber: LongWord;
    FileType: Byte;
  end;

{ True when Directory has an index this driver uses (the volume must
  have the dir_index feature). }
function DirectoryUsesIndex(Directory: PExtNode): Boolean;

{ The checksum of an index block (block 0 is the root). }
function IndexBlockChecksumIsValid(Directory: PExtNode; LogicalBlock: LongWord; Buffer: PByte): Boolean;

{ Writes block 0 of an indexed directory (changed outside the index,
  its ".." entry), with the index checksum. }
function StoreIndexRoot(Directory: PExtNode; PhysicalBlock: QWord; Buffer: PByte): TFileSystemStatus;

{ Finds Name through the index: StatusNotFound if it is not there,
  StatusCorrupted if the index is damaged (the caller may read the
  directory linearly instead). }
function FindIndexedEntry(Directory: PExtNode; Name: PByte; NameLength: LongWord;
  out Found: TIndexedEntry; ExactOnly: Boolean = False): TFileSystemStatus;

{ Adds a record for Name, splitting leaves and index nodes as needed. }
function AddIndexedEntry(Directory: PExtNode; Name: PByte; NameLength: LongWord; InodeNumber: LongWord;
  FileType: Byte): TFileSystemStatus;

{ Turns a full linear directory of one block into an indexed one (its
  names move to a new block 1); False with StatusSuccess when it cannot
  be (another shape), the directory unchanged. }
function ConvertToIndexedDirectory(Directory: PExtNode; out Converted: Boolean): TFileSystemStatus;

implementation

uses
  FileSystem.Ext.Checksums,
  Runtime.Memory,
  Runtime.Checksums,
  Memory.KernelHeap,
  FileSystem.Ext.Blocks,
  FileSystem.Ext.DirectoryHash,
  FileSystem.Ext.DirectoryNames,
  FileSystem.Ext.DirectoryBlocks;

const
  RootInfoOffset = 24;
  RootEntriesOffset = 32;
  NodeEntriesOffset = 8;
  IndexEntrySize = 8;
  IndexTailSize = 8;
  RootInfoLength = 8;
  { The record lengths of "." and ".." before the root. }
  DotRecordLength = 12;

  { Frames: the root and up to two levels of nodes. }
  MaximumIndexFrames = 3;
  { Rounds of splitting before a name must have found room. }
  MaximumAddAttempts = 16;

type
  TIndexFrame = record
    LogicalBlock: LongWord;
    PhysicalBlock: QWord;
    Data: PByte;
    EntriesOffset: LongWord;
    { The entry followed down from this frame. }
    Position: LongWord;
  end;

  TIndexPath = record
    Frames: array[0..MaximumIndexFrames - 1] of TIndexFrame;
    FrameCount: LongWord;
    HashVersion: Byte;
    Hash: LongWord;
  end;

  { A name of a leaf being split, with its hash. }
  TSplitRecord = record
    Offset: LongWord;
    Size: LongWord;
    Hash: LongWord;
  end;
  PSplitRecord = ^TSplitRecord;

function DirectoryUsesIndex(Directory: PExtNode): Boolean;
var
  Ext: PExtVolume;
begin
  Ext := ExtVolumeOf(@Directory^.Common);
  Result := ((InodeRecord(Directory)^.Flags and InodeFlagIndexedDirectory) <> 0) and
    ((Ext^.FeatureCompatible and CompatibleDirectoryIndex) <> 0) and
    ((InodeRecord(Directory)^.Flags and InodeFlagInlineData) = 0);
end;

{ --- Index blocks --------------------------------------------------------- }

function EntriesOffsetOf(LogicalBlock: LongWord): LongWord;
begin
  if LogicalBlock = 0 then
    Result := RootEntriesOffset
  else
    Result := NodeEntriesOffset;
end;

{ How many entries a node holds, its checksum tail left out. }
function IndexLimit(Ext: PExtVolume; EntriesOffset: LongWord): LongWord;
var
  Space: QWord;
begin
  Space := Ext^.BlockSize - EntriesOffset;
  if Ext^.HasMetadataChecksums then
    Space := Space - IndexTailSize;
  Result := LongWord(Space div IndexEntrySize);
end;

function LimitOf(Data: PByte; EntriesOffset: LongWord): LongWord;
begin
  Result := PWord(Data + EntriesOffset)^;
end;

function CountOf(Data: PByte; EntriesOffset: LongWord): LongWord;
begin
  Result := PWord(Data + EntriesOffset + 2)^;
end;

procedure SetLimit(Data: PByte; EntriesOffset: LongWord; Value: LongWord);
begin
  PWord(Data + EntriesOffset)^ := Word(Value);
end;

procedure SetCount(Data: PByte; EntriesOffset: LongWord; Value: LongWord);
begin
  PWord(Data + EntriesOffset + 2)^ := Word(Value);
end;

function HashAt(Data: PByte; EntriesOffset, Index: LongWord): LongWord;
begin
  if Index = 0 then
    Result := 0
  else
    Result := PLongWord(Data + EntriesOffset + Index * IndexEntrySize)^;
end;

function BlockAt(Data: PByte; EntriesOffset, Index: LongWord): LongWord;
begin
  Result := PLongWord(Data + EntriesOffset + Index * IndexEntrySize + 4)^;
end;

procedure SetEntry(Data: PByte; EntriesOffset, Index: LongWord; Hash, Block: LongWord);
begin
  if Index > 0 then
    PLongWord(Data + EntriesOffset + Index * IndexEntrySize)^ := Hash;
  PLongWord(Data + EntriesOffset + Index * IndexEntrySize + 4)^ := Block;
end;

{ The CRC32C of the used part of an index block (header and Count
  entries), then the tail's reserved word and a zero checksum. }
function IndexChecksum(Directory: PExtNode; Data: PByte; EntriesOffset: LongWord): LongWord;
var
  TailOffset: LongWord;
  Zero: LongWord;
begin
  Zero := 0;
  TailOffset := EntriesOffset + LimitOf(Data, EntriesOffset) * IndexEntrySize;
  Result := NodeBlockChecksum(Directory, Data, EntriesOffset + CountOf(Data, EntriesOffset) * IndexEntrySize);
  Result := Crc32cUpdate(Result, Data + TailOffset, 4);
  Result := Crc32cUpdate(Result, @Zero, 4);
end;

function IndexBlockChecksumIsValid(Directory: PExtNode; LogicalBlock: LongWord; Buffer: PByte): Boolean;
var
  Ext: PExtVolume;
  EntriesOffset: LongWord;
  TailOffset: QWord;
begin
  Ext := ExtVolumeOf(@Directory^.Common);
  if not Ext^.HasMetadataChecksums then
    Exit(True);
  EntriesOffset := EntriesOffsetOf(LogicalBlock);
  { The checksum covers what the counts say: they must be sane first. }
  if (LimitOf(Buffer, EntriesOffset) <> IndexLimit(Ext, EntriesOffset)) or
     (CountOf(Buffer, EntriesOffset) > LimitOf(Buffer, EntriesOffset)) then
    Exit(False);
  TailOffset := EntriesOffset + QWord(LimitOf(Buffer, EntriesOffset)) * IndexEntrySize;
  if TailOffset + IndexTailSize > Ext^.BlockSize then
    Exit(False);
  Result := PLongWord(Buffer + TailOffset + 4)^ = IndexChecksum(Directory, Buffer, EntriesOffset);
end;

function StoreIndexBlock(Directory: PExtNode; const Frame: TIndexFrame): TFileSystemStatus;
var
  Ext: PExtVolume;
  TailOffset: LongWord;
begin
  Ext := ExtVolumeOf(@Directory^.Common);
  if Ext^.HasMetadataChecksums then
  begin
    TailOffset := Frame.EntriesOffset + LimitOf(Frame.Data, Frame.EntriesOffset) * IndexEntrySize;
    PLongWord(Frame.Data + TailOffset)^ := 0;
    PLongWord(Frame.Data + TailOffset + 4)^ := IndexChecksum(Directory, Frame.Data, Frame.EntriesOffset);
  end;
  if ExtWriteMetadata(Directory^.Common.Volume, Frame.PhysicalBlock * Ext^.BlockSize, Ext^.BlockSize,
    Frame.Data) then
    Result := StatusSuccess
  else
    Result := StatusIoError;
end;

function StoreIndexRoot(Directory: PExtNode; PhysicalBlock: QWord; Buffer: PByte): TFileSystemStatus;
var
  Frame: TIndexFrame;
begin
  FillMemory(@Frame, SizeOf(Frame), 0);
  Frame.PhysicalBlock := PhysicalBlock;
  Frame.EntriesOffset := RootEntriesOffset;
  Frame.Data := Buffer;
  Result := StoreIndexBlock(Directory, Frame);
end;

{ --- Hashes --------------------------------------------------------------- }

function RootHashVersion(Ext: PExtVolume; Root: PByte): Byte;
begin
  Result := Root[RootInfoOffset + 4];
  if (Result <= DirectoryHashTea) and Ext^.HashIsUnsigned then
    Result := Result + DirectoryHashUnsignedOffset;
end;

function HashName(Directory: PExtNode; Version: Byte; Name: PByte; NameLength: LongWord;
  out Hash: LongWord): Boolean;
begin
  Result := HashNameInDirectory(Directory, Version, Name, NameLength, Hash);
end;

{ --- Walking the index ---------------------------------------------------- }

procedure ReleasePath(var Path: TIndexPath);
var
  Index: LongWord;
begin
  for Index := 1 to Path.FrameCount do
  begin
    FreeKernelMemory(Path.Frames[Index - 1].Data);
    Path.Frames[Index - 1].Data := nil;
  end;
  Path.FrameCount := 0;
end;

function MaximumFrames(Ext: PExtVolume): LongWord;
begin
  if HasIncompatibleFeature(Ext, IncompatibleLargeDirectories) then
    Result := 3
  else
    Result := 2;
end;

{ Loads an index block into Frame and checks what the walk relies on:
  its counts, and (for nodes) the empty record in front. }
function LoadFrame(Directory: PExtNode; LogicalBlock: LongWord; out Frame: TIndexFrame): TFileSystemStatus;
var
  Ext: PExtVolume;
  Header: PDirectoryEntryHeader;
  Count: LongWord;
begin
  Ext := ExtVolumeOf(@Directory^.Common);
  FillMemory(@Frame, SizeOf(Frame), 0);
  Frame.LogicalBlock := LogicalBlock;
  Frame.EntriesOffset := EntriesOffsetOf(LogicalBlock);
  Result := LoadDirectoryBlock(Directory, LogicalBlock, DirectoryBlockIndex, True, Frame.Data,
    Frame.PhysicalBlock);
  if Result <> StatusSuccess then
    Exit;
  Count := CountOf(Frame.Data, Frame.EntriesOffset);
  if (LimitOf(Frame.Data, Frame.EntriesOffset) <> IndexLimit(Ext, Frame.EntriesOffset)) or
     (Count = 0) or (Count > LimitOf(Frame.Data, Frame.EntriesOffset)) then
    Result := StatusCorrupted;
  if LogicalBlock <> 0 then
  begin
    Header := PDirectoryEntryHeader(Frame.Data);
    if (Header^.InodeNumber <> 0) or (Header^.RecordLength <> Ext^.BlockSize) then
      Result := StatusCorrupted;
  end;
  if Result <> StatusSuccess then
  begin
    FreeKernelMemory(Frame.Data);
    Frame.Data := nil;
  end;
end;

{ The last entry of a node whose hash is at or below Hash. }
function ChooseEntry(const Frame: TIndexFrame; Hash: LongWord): LongWord;
var
  Lower, Upper, Middle: LongWord;
begin
  { Entries 1 .. Count - 1 are sorted; entry 0 covers from hash 0. }
  Lower := 1;
  Upper := CountOf(Frame.Data, Frame.EntriesOffset);
  while Lower < Upper do
  begin
    Middle := Lower + (Upper - Lower) div 2;
    if HashAt(Frame.Data, Frame.EntriesOffset, Middle) > Hash then
      Upper := Middle
    else
      Lower := Middle + 1;
  end;
  Result := Lower - 1;
end;

{ A child block named by an index entry: inside the directory, and not
  the root. }
function ChildIsValid(Directory: PExtNode; Block: LongWord): Boolean;
begin
  Result := (Block <> 0) and (Block < DirectoryBlockCount(Directory));
end;

{ Loads the root and works out the hash version and levels. }
function LoadRoot(Directory: PExtNode; var Path: TIndexPath; out IndirectLevels: LongWord): TFileSystemStatus;
var
  Ext: PExtVolume;
  Root: PByte;
begin
  Ext := ExtVolumeOf(@Directory^.Common);
  IndirectLevels := 0;
  Result := LoadFrame(Directory, 0, Path.Frames[0]);
  if Result <> StatusSuccess then
    Exit;
  Path.FrameCount := 1;
  Root := Path.Frames[0].Data;
  IndirectLevels := Root[RootInfoOffset + 6];
  if (PLongWord(Root + RootInfoOffset)^ <> 0) or (Root[RootInfoOffset + 5] <> RootInfoLength) or
     (IndirectLevels + 1 > MaximumFrames(Ext)) then
    Exit(StatusCorrupted);
  Path.HashVersion := RootHashVersion(Ext, Root);
end;

{ Walks from the root to the leaf whose hash range holds Hash. }
function ProbeIndex(Directory: PExtNode; Name: PByte; NameLength: LongWord;
  out Path: TIndexPath): TFileSystemStatus;
var
  Ext: PExtVolume;
  IndirectLevels: LongWord;
  Level: LongWord;
  Frame: ^TIndexFrame;
  Child: LongWord;
begin
  Ext := ExtVolumeOf(@Directory^.Common);
  FillMemory(@Path, SizeOf(Path), 0);
  Result := LoadRoot(Directory, Path, IndirectLevels);
  if Result <> StatusSuccess then
    Exit;
  if not HashName(Directory, Path.HashVersion, Name, NameLength, Path.Hash) then
    Exit(StatusCorrupted);
  Level := 0;
  repeat
    Frame := @Path.Frames[Level];
    Frame^.Position := ChooseEntry(Frame^, Path.Hash);
    if Level = IndirectLevels then
      Break;
    Child := BlockAt(Frame^.Data, Frame^.EntriesOffset, Frame^.Position);
    if not ChildIsValid(Directory, Child) then
      Exit(StatusCorrupted);
    Inc(Level);
    Result := LoadFrame(Directory, Child, Path.Frames[Level]);
    if Result <> StatusSuccess then
      Exit;
    Path.FrameCount := Level + 1;
  until False;
  if not ChildIsValid(Directory, BlockAt(Frame^.Data, Frame^.EntriesOffset, Frame^.Position)) then
    Result := StatusCorrupted;
end;

function LeafOf(const Path: TIndexPath): LongWord;
var
  Frame: ^TIndexFrame;
begin
  Frame := @Path.Frames[Path.FrameCount - 1];
  Result := BlockAt(Frame^.Data, Frame^.EntriesOffset, Frame^.Position);
end;

{ Moves the path to the next leaf if it continues the names of Hash
  (its starting hash, low bit cleared, is Hash). }
function AdvanceToContinuation(Directory: PExtNode; var Path: TIndexPath; out Advanced: Boolean): TFileSystemStatus;
var
  Level: LongInt;
  Frame: ^TIndexFrame;
  Child: LongWord;
  Below: LongWord;
begin
  Advanced := False;
  Result := StatusSuccess;
  { The lowest frame that has an entry after its position. }
  Level := LongInt(Path.FrameCount) - 1;
  while (Level >= 0) and (Path.Frames[Level].Position + 1 >= CountOf(Path.Frames[Level].Data,
    Path.Frames[Level].EntriesOffset)) do
    Dec(Level);
  if Level < 0 then
    Exit;
  Frame := @Path.Frames[Level];
  Inc(Frame^.Position);
  if (HashAt(Frame^.Data, Frame^.EntriesOffset, Frame^.Position) and not LongWord(1)) <> Path.Hash then
    Exit;
  { Down again along the first entries. }
  Below := LongWord(Level) + 1;
  while Below < Path.FrameCount do
  begin
    Child := BlockAt(Path.Frames[Below - 1].Data, Path.Frames[Below - 1].EntriesOffset,
      Path.Frames[Below - 1].Position);
    if not ChildIsValid(Directory, Child) then
      Exit(StatusCorrupted);
    FreeKernelMemory(Path.Frames[Below].Data);
    Path.Frames[Below].Data := nil;
    Result := LoadFrame(Directory, Child, Path.Frames[Below]);
    if Result <> StatusSuccess then
    begin
      { The frame count stays; a frame without data is skipped when
        the path is released. }
      Exit;
    end;
    Path.Frames[Below].Position := 0;
    Inc(Below);
  end;
  if not ChildIsValid(Directory, LeafOf(Path)) then
    Exit(StatusCorrupted);
  Advanced := True;
end;

{ --- Looking names up ----------------------------------------------------- }

{ Searches one leaf for Name. }
function SearchLeaf(Directory: PExtNode; LogicalBlock: LongWord; Key: PNameKey;
  out Found: TIndexedEntry; out IsFound: Boolean): TFileSystemStatus;
var
  Ext: PExtVolume;
  Buffer: PByte;
  PhysicalBlock: QWord;
  Offset: LongWord;
  Usable: LongWord;
  Item: TDirectoryRecord;
begin
  Ext := ExtVolumeOf(@Directory^.Common);
  IsFound := False;
  FillMemory(@Found, SizeOf(Found), 0);
  Result := LoadDirectoryBlock(Directory, LogicalBlock, DirectoryBlockLeaf, True, Buffer, PhysicalBlock);
  if Result <> StatusSuccess then
    Exit;
  Usable := UsableBlockBytes(Ext);
  Offset := 0;
  while Offset < Usable do
  begin
    if not ReadRecordAt(Ext, Buffer, Offset, Usable, Item) then
    begin
      Result := StatusCorrupted;
      Break;
    end;
    if (Item.InodeNumber <> 0) and
       NameKeyMatches(Key, Buffer + Offset + DirectoryEntryHeaderSize, Item.NameLength) then
    begin
      IsFound := True;
      Found.LogicalBlock := LogicalBlock;
      Found.OffsetInBlock := Offset;
      Found.InodeNumber := Item.InodeNumber;
      Found.FileType := Item.FileType;
      Break;
    end;
    Offset := Offset + Item.RecordLength;
  end;
  FreeKernelMemory(Buffer);
end;

function FindIndexedEntry(Directory: PExtNode; Name: PByte; NameLength: LongWord;
  out Found: TIndexedEntry; ExactOnly: Boolean): TFileSystemStatus;
var
  Path: TIndexPath;
  IsFound: Boolean;
  Advanced: Boolean;
  Leaves: LongWord;
  Key: PNameKey;
begin
  FillMemory(@Found, SizeOf(Found), 0);
  Result := OpenNameKey(Directory, Name, NameLength, Key, ExactOnly);
  if Result <> StatusSuccess then
    Exit;
  Result := ProbeIndex(Directory, Name, NameLength, Path);
  Leaves := 0;
  while Result = StatusSuccess do
  begin
    Result := SearchLeaf(Directory, LeafOf(Path), Key, Found, IsFound);
    if (Result <> StatusSuccess) or IsFound then
      Break;
    { A chain of continuing leaves is never longer than the directory. }
    Inc(Leaves);
    if Leaves > DirectoryBlockCount(Directory) then
    begin
      Result := StatusCorrupted;
      Break;
    end;
    Result := AdvanceToContinuation(Directory, Path, Advanced);
    if (Result = StatusSuccess) and not Advanced then
      Result := StatusNotFound;
  end;
  ReleasePath(Path);
  CloseNameKey(Key);
end;

{ --- Splitting ------------------------------------------------------------ }

procedure SortByHash(Records: PSplitRecord; Count: LongWord);
var
  Gap: LongWord;
  Index: LongWord;
  Back: LongWord;
  Moving: TSplitRecord;
begin
  { Shell sort: leaves hold at most a few thousand names. }
  Gap := Count div 2;
  while Gap > 0 do
  begin
    for Index := Gap to Count - 1 do
    begin
      Moving := Records[Index];
      Back := Index;
      while (Back >= Gap) and ((Records[Back - Gap].Hash > Moving.Hash) or
        ((Records[Back - Gap].Hash = Moving.Hash) and (Records[Back - Gap].Offset > Moving.Offset))) do
      begin
        Records[Back] := Records[Back - Gap];
        Back := Back - Gap;
      end;
      Records[Back] := Moving;
    end;
    Gap := Gap div 2;
  end;
end;

{ Lists the names of a leaf with their hashes. }
function ListLeaf(Directory: PExtNode; Version: Byte; Buffer: PByte; out Records: PSplitRecord;
  out Count: LongWord): TFileSystemStatus;
var
  Ext: PExtVolume;
  Usable: LongWord;
  Offset: LongWord;
  Item: TDirectoryRecord;
begin
  Ext := ExtVolumeOf(@Directory^.Common);
  Count := 0;
  Usable := UsableBlockBytes(Ext);
  Records := PSplitRecord(AllocateKernelMemory(QWord(Usable div DirectoryEntryHeaderSize + 1) *
    SizeOf(TSplitRecord)));
  if Records = nil then
    Exit(StatusOutOfMemory);
  Offset := 0;
  while Offset < Usable do
  begin
    if not ReadRecordAt(Ext, Buffer, Offset, Usable, Item) then
      Exit(StatusCorrupted);
    if Item.InodeNumber <> 0 then
    begin
      Records[Count].Offset := Offset;
      Records[Count].Size := DirectoryRecordLength(Item.NameLength);
      if not HashName(Directory, Version, Buffer + Offset + DirectoryEntryHeaderSize, Item.NameLength,
        Records[Count].Hash) then
        Exit(StatusCorrupted);
      Inc(Count);
    end;
    Offset := Offset + Item.RecordLength;
  end;
  Result := StatusSuccess;
end;

{ Writes Count records (in their order) packed from the start of a
  leaf, the last one taking the rest of the block. }
procedure PackRecords(Ext: PExtVolume; Source: PByte; Records: PSplitRecord; Count: LongWord;
  Target: PByte);
var
  Index: LongWord;
  Offset: LongWord;
  Header: PDirectoryEntryHeader;
  Usable: LongWord;
begin
  Usable := UsableBlockBytes(Ext);
  FillMemory(Target, Ext^.BlockSize, 0);
  Offset := 0;
  Header := nil;
  for Index := 1 to Count do
  begin
    CopyMemory(Target + Offset, Source + Records[Index - 1].Offset, Records[Index - 1].Size);
    Header := PDirectoryEntryHeader(Target + Offset);
    Header^.RecordLength := Word(Records[Index - 1].Size);
    Offset := Offset + Records[Index - 1].Size;
  end;
  if Header = nil then
  begin
    { An empty leaf: one unused record. }
    Header := PDirectoryEntryHeader(Target);
    Header^.RecordLength := Word(Usable);
  end
  else
    Header^.RecordLength := Word(Header^.RecordLength + (Usable - Offset));
end;

{ Inserts (Hash, Block) after the position of Frame. }
procedure InsertEntryAfterPosition(var Frame: TIndexFrame; Hash, Block: LongWord);
var
  Count: LongWord;
  Index: LongWord;
begin
  Count := CountOf(Frame.Data, Frame.EntriesOffset);
  Index := Count;
  while Index > Frame.Position + 1 do
  begin
    SetEntry(Frame.Data, Frame.EntriesOffset, Index, HashAt(Frame.Data, Frame.EntriesOffset, Index - 1),
      BlockAt(Frame.Data, Frame.EntriesOffset, Index - 1));
    Dec(Index);
  end;
  SetEntry(Frame.Data, Frame.EntriesOffset, Frame.Position + 1, Hash, Block);
  SetCount(Frame.Data, Frame.EntriesOffset, Count + 1);
end;

{ Moves the upper half of a full leaf (by size, in hash order) to a new
  block and enters it in the lowest index node, which has room. }
function SplitLeaf(Directory: PExtNode; var Path: TIndexPath; Leaf: PByte; LeafPhysical: QWord): TFileSystemStatus;
var
  Ext: PExtVolume;
  Records: PSplitRecord;
  Count: LongWord;
  Split: LongWord;
  Moved: LongWord;
  Total: LongWord;
  Index: LongInt;
  SplitHash: LongWord;
  NewLogical: LongWord;
  NewPhysical: QWord;
  Lower: PByte;
  Upper: PByte;
begin
  Ext := ExtVolumeOf(@Directory^.Common);
  Result := ListLeaf(Directory, Path.HashVersion, Leaf, Records, Count);
  if (Result = StatusSuccess) and (Count < 2) then
    Result := StatusCorrupted; { a full leaf holds at least two names }
  if Result <> StatusSuccess then
  begin
    FreeKernelMemory(Records);
    Exit;
  end;
  SortByHash(Records, Count);

  { From the top, names move while they take less than half the block. }
  Total := 0;
  Moved := 0;
  Index := LongInt(Count) - 1;
  while (Index > 0) and (Total + Records[Index].Size div 2 <= Ext^.BlockSize div 2) do
  begin
    Total := Total + Records[Index].Size;
    Inc(Moved);
    Dec(Index);
  end;
  if Moved = 0 then
    Moved := 1;
  Split := Count - Moved;
  SplitHash := Records[Split].Hash;
  { Names of one hash on both sides: the new block continues it. }
  if Records[Split - 1].Hash = SplitHash then
    SplitHash := SplitHash or 1;

  Lower := PByte(AllocateKernelMemory(Ext^.BlockSize));
  Upper := PByte(AllocateKernelMemory(Ext^.BlockSize));
  if (Lower = nil) or (Upper = nil) then
    Result := StatusOutOfMemory
  else
    Result := AppendDirectoryBlock(Directory, NewLogical, NewPhysical);
  if Result = StatusSuccess then
  begin
    PackRecords(Ext, Leaf, Records, Split, Lower);
    PackRecords(Ext, Leaf, @Records[Split], Moved, Upper);
    Result := StoreDirectoryBlock(Directory, LeafPhysical, Lower);
    if Result = StatusSuccess then
      Result := StoreDirectoryBlock(Directory, NewPhysical, Upper);
    if Result = StatusSuccess then
    begin
      InsertEntryAfterPosition(Path.Frames[Path.FrameCount - 1], SplitHash, NewLogical);
      Result := StoreIndexBlock(Directory, Path.Frames[Path.FrameCount - 1]);
    end;
  end;
  FreeKernelMemory(Lower);
  FreeKernelMemory(Upper);
  FreeKernelMemory(Records);
end;

{ Makes an index node frame at the end of the directory: the empty
  record, and room for entries. }
function AppendIndexNode(Directory: PExtNode; out Frame: TIndexFrame): TFileSystemStatus;
var
  Ext: PExtVolume;
  Header: PDirectoryEntryHeader;
begin
  Ext := ExtVolumeOf(@Directory^.Common);
  FillMemory(@Frame, SizeOf(Frame), 0);
  Frame.EntriesOffset := NodeEntriesOffset;
  Frame.Data := PByte(AllocateZeroedKernelMemory(Ext^.BlockSize));
  if Frame.Data = nil then
    Exit(StatusOutOfMemory);
  Result := AppendDirectoryBlock(Directory, Frame.LogicalBlock, Frame.PhysicalBlock);
  if Result <> StatusSuccess then
  begin
    FreeKernelMemory(Frame.Data);
    Frame.Data := nil;
    Exit;
  end;
  Header := PDirectoryEntryHeader(Frame.Data);
  Header^.InodeNumber := 0;
  Header^.RecordLength := Word(Ext^.BlockSize);
  SetLimit(Frame.Data, Frame.EntriesOffset, IndexLimit(Ext, Frame.EntriesOffset));
end;

{ Splits the full node at Level (not the root) in two; its parent has
  room for the new half. }
function SplitIndexNode(Directory: PExtNode; var Path: TIndexPath; Level: LongWord): TFileSystemStatus;
var
  Frame: ^TIndexFrame;
  NewNode: TIndexFrame;
  Count: LongWord;
  Keep: LongWord;
  Index: LongWord;
  SplitHash: LongWord;
begin
  Frame := @Path.Frames[Level];
  Result := AppendIndexNode(Directory, NewNode);
  if Result <> StatusSuccess then
    Exit;
  Count := CountOf(Frame^.Data, Frame^.EntriesOffset);
  Keep := Count div 2;
  SplitHash := HashAt(Frame^.Data, Frame^.EntriesOffset, Keep);
  for Index := Keep to Count - 1 do
    SetEntry(NewNode.Data, NewNode.EntriesOffset, Index - Keep, HashAt(Frame^.Data, Frame^.EntriesOffset, Index),
      BlockAt(Frame^.Data, Frame^.EntriesOffset, Index));
  SetCount(NewNode.Data, NewNode.EntriesOffset, Count - Keep);
  SetCount(Frame^.Data, Frame^.EntriesOffset, Keep);
  Result := StoreIndexBlock(Directory, Frame^);
  if Result = StatusSuccess then
    Result := StoreIndexBlock(Directory, NewNode);
  if Result = StatusSuccess then
  begin
    InsertEntryAfterPosition(Path.Frames[Level - 1], SplitHash, NewNode.LogicalBlock);
    Result := StoreIndexBlock(Directory, Path.Frames[Level - 1]);
  end;
  FreeKernelMemory(NewNode.Data);
end;

{ The root is full: its entries move to a new node below it. }
function AddIndexLevel(Directory: PExtNode; var Path: TIndexPath): TFileSystemStatus;
var
  Root: ^TIndexFrame;
  NewNode: TIndexFrame;
  Count: LongWord;
  Index: LongWord;
begin
  Root := @Path.Frames[0];
  Result := AppendIndexNode(Directory, NewNode);
  if Result <> StatusSuccess then
    Exit;
  Count := CountOf(Root^.Data, Root^.EntriesOffset);
  for Index := 0 to Count - 1 do
    SetEntry(NewNode.Data, NewNode.EntriesOffset, Index, HashAt(Root^.Data, Root^.EntriesOffset, Index),
      BlockAt(Root^.Data, Root^.EntriesOffset, Index));
  SetCount(NewNode.Data, NewNode.EntriesOffset, Count);
  Result := StoreIndexBlock(Directory, NewNode);
  if Result = StatusSuccess then
  begin
    SetCount(Root^.Data, Root^.EntriesOffset, 1);
    SetEntry(Root^.Data, Root^.EntriesOffset, 0, 0, NewNode.LogicalBlock);
    Inc(Root^.Data[RootInfoOffset + 6]);
    Result := StoreIndexBlock(Directory, Root^);
  end;
  FreeKernelMemory(NewNode.Data);
end;

{ The lowest node of the path is full: splits the highest full node of
  the run of full ones above it, or adds a level if the root is full. }
function MakeRoomInIndex(Directory: PExtNode; var Path: TIndexPath): TFileSystemStatus;
var
  Ext: PExtVolume;
  Level: LongInt;
begin
  Ext := ExtVolumeOf(@Directory^.Common);
  Level := LongInt(Path.FrameCount) - 1;
  while (Level > 0) and (CountOf(Path.Frames[Level - 1].Data, Path.Frames[Level - 1].EntriesOffset) >=
    LimitOf(Path.Frames[Level - 1].Data, Path.Frames[Level - 1].EntriesOffset)) do
    Dec(Level);
  if Level > 0 then
    Exit(SplitIndexNode(Directory, Path, LongWord(Level)));
  if Path.FrameCount >= MaximumFrames(Ext) then
    Exit(StatusNoSpace); { the index is as deep as it may be, and full }
  Result := AddIndexLevel(Directory, Path);
end;

{ --- Adding names --------------------------------------------------------- }

function AddIndexedEntry(Directory: PExtNode; Name: PByte; NameLength: LongWord; InodeNumber: LongWord;
  FileType: Byte): TFileSystemStatus;
var
  Ext: PExtVolume;
  Path: TIndexPath;
  Attempt: Integer;
  Leaf: PByte;
  LeafPhysical: QWord;
  Bottom: ^TIndexFrame;
  Placed: Boolean;
begin
  Ext := ExtVolumeOf(@Directory^.Common);
  Result := StatusNoSpace;
  for Attempt := 1 to MaximumAddAttempts do
  begin
    Result := ProbeIndex(Directory, Name, NameLength, Path);
    if Result <> StatusSuccess then
    begin
      ReleasePath(Path);
      Exit;
    end;
    Result := LoadDirectoryBlock(Directory, LeafOf(Path), DirectoryBlockLeaf, True, Leaf, LeafPhysical);
    if Result <> StatusSuccess then
    begin
      ReleasePath(Path);
      Exit;
    end;
    Placed := TryPlaceInBlock(Ext, Leaf, Name, NameLength, InodeNumber, FileType);
    if Placed then
      Result := StoreDirectoryBlock(Directory, LeafPhysical, Leaf)
    else
    begin
      Bottom := @Path.Frames[Path.FrameCount - 1];
      if CountOf(Bottom^.Data, Bottom^.EntriesOffset) < LimitOf(Bottom^.Data, Bottom^.EntriesOffset) then
        Result := SplitLeaf(Directory, Path, Leaf, LeafPhysical)
      else
        Result := MakeRoomInIndex(Directory, Path);
    end;
    FreeKernelMemory(Leaf);
    ReleasePath(Path);
    { Splitting grew the directory. }
    if (Result = StatusSuccess) and not Placed then
      Result := WriteNodeInode(Directory);
    if (Result <> StatusSuccess) or Placed then
      Exit;
  end;
  Result := StatusNoSpace;
end;

{ --- Indexing a linear directory ------------------------------------------ }

function ConvertToIndexedDirectory(Directory: PExtNode; out Converted: Boolean): TFileSystemStatus;
var
  Ext: PExtVolume;
  Block0: PByte;
  Leaf: PByte;
  Physical0: QWord;
  LeafLogical: LongWord;
  LeafPhysical: QWord;
  Dot: TDirectoryRecord;
  DotDot: TDirectoryRecord;
  Usable: LongWord;
  Offset: LongWord;
  Item: TDirectoryRecord;
  Records: PSplitRecord;
  Count: LongWord;
  Root: TIndexFrame;
begin
  Ext := ExtVolumeOf(@Directory^.Common);
  Converted := False;
  if ((Ext^.FeatureCompatible and CompatibleDirectoryIndex) = 0) or (DirectoryBlockCount(Directory) <> 1) or
     ((InodeRecord(Directory)^.Flags and (InodeFlagIndexedDirectory or InodeFlagInlineData)) <> 0) or
     (Ext^.DefaultHashVersion > DirectoryHashTea) then
    Exit(StatusSuccess);
  Result := LoadDirectoryBlock(Directory, 0, DirectoryBlockLeaf, True, Block0, Physical0);
  if Result <> StatusSuccess then
    Exit;
  Usable := UsableBlockBytes(Ext);
  { "." in 12 bytes, then "..": the root goes where they leave off. }
  if not ReadRecordAt(Ext, Block0, 0, Usable, Dot) or (Dot.RecordLength <> DotRecordLength) or
     (Dot.NameLength <> 1) or (Block0[DirectoryEntryHeaderSize] <> Ord('.')) or
     not ReadRecordAt(Ext, Block0, DotRecordLength, Usable, DotDot) or (DotDot.NameLength <> 2) or
     (DotDot.RecordLength < DirectoryRecordLength(2)) then
  begin
    FreeKernelMemory(Block0);
    Exit(StatusSuccess);
  end;

  Records := PSplitRecord(AllocateKernelMemory(QWord(Usable div DirectoryEntryHeaderSize + 1) *
    SizeOf(TSplitRecord)));
  Leaf := PByte(AllocateKernelMemory(Ext^.BlockSize));
  Root.Data := nil;
  if (Records = nil) or (Leaf = nil) then
    Result := StatusOutOfMemory;
  Count := 0;
  Offset := DotRecordLength + DotDot.RecordLength;
  while (Result = StatusSuccess) and (Offset < Usable) do
  begin
    if not ReadRecordAt(Ext, Block0, Offset, Usable, Item) then
      Result := StatusCorrupted
    else
    begin
      if Item.InodeNumber <> 0 then
      begin
        Records[Count].Offset := Offset;
        Records[Count].Size := DirectoryRecordLength(Item.NameLength);
        Records[Count].Hash := 0;
        Inc(Count);
      end;
      Offset := Offset + Item.RecordLength;
    end;
  end;

  if Result = StatusSuccess then
    Result := AppendDirectoryBlock(Directory, LeafLogical, LeafPhysical);
  if Result = StatusSuccess then
  begin
    PackRecords(Ext, Block0, Records, Count, Leaf);
    Result := StoreDirectoryBlock(Directory, LeafPhysical, Leaf);
  end;
  if Result = StatusSuccess then
  begin
    { Block 0 becomes the root: ".." spans the block, the root info and
      one entry for the leaf follow. }
    FillMemory(Block0 + DotRecordLength + DirectoryRecordLength(2), Ext^.BlockSize - DotRecordLength -
      DirectoryRecordLength(2), 0);
    PDirectoryEntryHeader(Block0 + DotRecordLength)^.RecordLength := Word(Ext^.BlockSize - DotRecordLength);
    Block0[RootInfoOffset + 4] := Ext^.DefaultHashVersion;
    Block0[RootInfoOffset + 5] := RootInfoLength;
    Root.LogicalBlock := 0;
    Root.PhysicalBlock := Physical0;
    Root.EntriesOffset := RootEntriesOffset;
    Root.Data := Block0;
    SetLimit(Block0, RootEntriesOffset, IndexLimit(Ext, RootEntriesOffset));
    SetCount(Block0, RootEntriesOffset, 1);
    SetEntry(Block0, RootEntriesOffset, 0, 0, LeafLogical);
    Result := StoreIndexBlock(Directory, Root);
  end;
  if Result = StatusSuccess then
  begin
    InodeRecord(Directory)^.Flags := InodeRecord(Directory)^.Flags or InodeFlagIndexedDirectory;
    Result := WriteNodeInode(Directory);
    Converted := Result = StatusSuccess;
  end;
  FreeKernelMemory(Records);
  FreeKernelMemory(Leaf);
  FreeKernelMemory(Block0);
end;

end.
