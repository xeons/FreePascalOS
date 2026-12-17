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
  The quota files of an ext4 volume (the quota feature): one per kind
  (user, group, project), each a hidden inode in the quota tree format
  (format 2, revision 1) that Linux and e2fsprogs use.

  The file is made of 1 KiB quota blocks. Block 0 holds the header (a
  magic per kind, the revision) and the grace times with the bookkeeping
  of free blocks. From block 1, the root, a tree four levels deep leads
  by the bytes of the id (most significant first) through blocks of 256
  block numbers to data blocks, which hold 14 records of 72 bytes after
  a header linking the data blocks that have a free record. A record
  gives an id's limits (blocks of 1 KiB, inodes), its use (bytes,
  inodes) and when the grace of its soft limits ends.

  Records are found, added and changed here; they are never removed (a
  record with no use and no limits is what e2fsck expects as much as
  none). The file's blocks are read and written as metadata (journaled
  with the change that charged them).
}
unit FileSystem.Ext.QuotaFile;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types,
  FileSystem.Ext.Volume;

const
  QuotaKindUser = 0;
  QuotaKindGroup = 1;
  QuotaKindProject = 2;
  QuotaKindCount = 3;
  { Limits on space count blocks of this size. }
  QuotaLimitUnit = 1024;

type
  TQuotaRecord = packed record
    Id: LongWord;
    Padding: LongWord;
    InodeHardLimit: QWord;
    InodeSoftLimit: QWord;
    Inodes: QWord;
    SpaceHardLimit: QWord;
    SpaceSoftLimit: QWord;
    { In bytes. }
    Space: QWord;
    { When the grace of the soft limit ends (Unix time), 0 when it is
      not running. }
    SpaceGraceEnds: QWord;
    InodeGraceEnds: QWord;
  end;

  PQuotaFile = ^TQuotaFile;
  TQuotaFile = record
    Node: TExtNode;
    Kind: LongWord;
    { Seconds of grace past the soft limits. }
    SpaceGrace: LongWord;
    InodeGrace: LongWord;
    { Quota blocks in the file, the first of the chain of free ones, and
      the first data block with a free record. }
    BlockCount: LongWord;
    FreeBlock: LongWord;
    FreeEntry: LongWord;
  end;

{ Opens the quota file of Kind in inode InodeNumber; StatusCorrupted if
  it is not one. }
function OpenQuotaFile(Volume: PVolume; InodeNumber: LongWord; Kind: LongWord;
  out QuotaFile: PQuotaFile): TFileSystemStatus;
procedure CloseQuotaFile(var QuotaFile: PQuotaFile);

{ Where Id's record is in the file, 0 if it has none. }
function FindQuotaRecord(QuotaFile: PQuotaFile; Id: LongWord; out Offset: QWord): TFileSystemStatus;
{ Adds an empty record for Id (which has none). }
function AddQuotaRecord(QuotaFile: PQuotaFile; Id: LongWord; out Offset: QWord): TFileSystemStatus;
function ReadQuotaRecord(QuotaFile: PQuotaFile; Offset: QWord; out QuotaRecord: TQuotaRecord): TFileSystemStatus;
function WriteQuotaRecord(QuotaFile: PQuotaFile; Offset: QWord; const QuotaRecord: TQuotaRecord): TFileSystemStatus;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  FileSystem.Ext.Structures,
  FileSystem.Ext.Blocks;

const
  QuotaBlockSize = 1024;
  QuotaRevision = 1;
  TreeRoot = 1;
  TreeDepth = 4;
  ReferencesPerBlock = QuotaBlockSize div 4;
  DataHeaderSize = 16;
  RecordSize = SizeOf(TQuotaRecord);
  RecordsPerBlock = (QuotaBlockSize - DataHeaderSize) div RecordSize;
  { The header: magic and revision, then the grace times, flags, block
    count, first free block and first block with a free record. }
  HeaderInfo = 8;
  QuotaMagic: array[0..QuotaKindCount - 1] of LongWord = ($D9C01F11, $D9C01927, $D9C03F14);
  { Quota files larger than this are taken as damaged. }
  MaximumQuotaBlocks = 1 shl 24;

type
  TQuotaHeader = packed record
    Magic: LongWord;
    Revision: LongWord;
    SpaceGrace: LongWord;
    InodeGrace: LongWord;
    Flags: LongWord;
    BlockCount: LongWord;
    FreeBlock: LongWord;
    FreeEntry: LongWord;
  end;

  { The start of a data block (and of a free block, chained by NextFree). }
  TDataHeader = packed record
    NextFree: LongWord;
    PreviousFree: LongWord;
    Entries: Word;
    Padding: Word;
    Padding2: LongWord;
  end;

  TQuotaBlock = array[0..QuotaBlockSize - 1] of Byte;

{ --- File access -------------------------------------------------------- }

{ The disk offset of byte Offset of the file (within a quota block). }
function DiskOffsetOf(QuotaFile: PQuotaFile; Offset: QWord; out DiskOffset: QWord): TFileSystemStatus;
var
  Ext: PExtVolume;
  Physical: QWord;
begin
  Ext := ExtVolumeOf(@QuotaFile^.Node.Common);
  DiskOffset := 0;
  if Offset div Ext^.BlockSize > High(LongWord) then
    Exit(StatusCorrupted);
  Result := MapLogicalBlock(@QuotaFile^.Node, LongWord(Offset div Ext^.BlockSize), Physical);
  if Result <> StatusSuccess then
    Exit;
  if (Physical = 0) or (Physical >= Ext^.BlockCount) then
    Exit(StatusCorrupted);
  DiskOffset := Physical * Ext^.BlockSize + Offset mod Ext^.BlockSize;
end;

function ReadFileBytes(QuotaFile: PQuotaFile; Offset: QWord; Count: LongWord; Buffer: Pointer): TFileSystemStatus;
var
  DiskOffset: QWord;
begin
  Result := DiskOffsetOf(QuotaFile, Offset, DiskOffset);
  if Result <> StatusSuccess then
    Exit;
  if not ExtRead(QuotaFile^.Node.Common.Volume, DiskOffset, Count, Buffer) then
    Result := StatusIoError;
end;

function WriteFileBytes(QuotaFile: PQuotaFile; Offset: QWord; Count: LongWord; Buffer: Pointer): TFileSystemStatus;
var
  DiskOffset: QWord;
begin
  Result := DiskOffsetOf(QuotaFile, Offset, DiskOffset);
  if Result <> StatusSuccess then
    Exit;
  if not ExtWriteMetadata(QuotaFile^.Node.Common.Volume, DiskOffset, Count, Buffer) then
    Result := StatusIoError;
end;

function ReadQuotaBlock(QuotaFile: PQuotaFile; Block: LongWord; out Data: TQuotaBlock): TFileSystemStatus;
begin
  if (Block = 0) or (Block >= QuotaFile^.BlockCount) then
    Exit(StatusCorrupted);
  Result := ReadFileBytes(QuotaFile, QWord(Block) * QuotaBlockSize, QuotaBlockSize, @Data[0]);
end;

function WriteQuotaBlock(QuotaFile: PQuotaFile; Block: LongWord; const Data: TQuotaBlock): TFileSystemStatus;
begin
  if (Block = 0) or (Block >= QuotaFile^.BlockCount) then
    Exit(StatusCorrupted);
  Result := WriteFileBytes(QuotaFile, QWord(Block) * QuotaBlockSize, QuotaBlockSize, @Data[0]);
end;

function WriteHeaderInfo(QuotaFile: PQuotaFile): TFileSystemStatus;
var
  Header: TQuotaHeader;
begin
  Result := ReadFileBytes(QuotaFile, 0, SizeOf(Header), @Header);
  if Result <> StatusSuccess then
    Exit;
  Header.BlockCount := QuotaFile^.BlockCount;
  Header.FreeBlock := QuotaFile^.FreeBlock;
  Header.FreeEntry := QuotaFile^.FreeEntry;
  Result := WriteFileBytes(QuotaFile, 0, SizeOf(Header), @Header);
end;

{ --- Opening -------------------------------------------------------------- }

function OpenQuotaFile(Volume: PVolume; InodeNumber: LongWord; Kind: LongWord;
  out QuotaFile: PQuotaFile): TFileSystemStatus;
var
  Ext: PExtVolume;
  Header: TQuotaHeader;
  Size: QWord;
begin
  Ext := PExtVolume(Volume^.DriverData);
  QuotaFile := nil;
  if (Kind >= QuotaKindCount) or (InodeNumber = 0) or
     (QWord(InodeNumber) > QWord(Ext^.InodesPerGroup) * Ext^.GroupCount) then
    Exit(StatusCorrupted);
  QuotaFile := PQuotaFile(AllocateZeroedKernelMemory(SizeOf(TQuotaFile)));
  if QuotaFile = nil then
    Exit(StatusOutOfMemory);
  QuotaFile^.Kind := Kind;
  QuotaFile^.Node.Common.Volume := Volume;
  QuotaFile^.Node.InodeNumber := InodeNumber;
  Result := ReadInodeBytes(Volume, InodeNumber, @QuotaFile^.Node.InodeBytes[0]);
  if Result = StatusSuccess then
  begin
    RefreshNodeInformation(@QuotaFile^.Node);
    Size := QuotaFile^.Node.Common.Information.SizeInBytes;
    if (QuotaFile^.Node.Common.Information.Kind <> NodeKindFile) or
       ((InodeRecord(@QuotaFile^.Node)^.Flags and InodeFlagInlineData) <> 0) or
       (Size < 2 * QuotaBlockSize) then
      Result := StatusCorrupted;
  end;
  if Result = StatusSuccess then
    Result := ReadFileBytes(QuotaFile, 0, SizeOf(Header), @Header);
  if (Result = StatusSuccess) and
     ((Header.Magic <> QuotaMagic[Kind]) or (Header.Revision <> QuotaRevision) or
      (Header.BlockCount <= TreeRoot) or (Header.BlockCount > MaximumQuotaBlocks) or
      (QWord(Header.BlockCount) * QuotaBlockSize > Size + Ext^.BlockSize) or
      (Header.FreeBlock >= Header.BlockCount) or (Header.FreeEntry >= Header.BlockCount)) then
    Result := StatusCorrupted;
  if Result <> StatusSuccess then
  begin
    CloseQuotaFile(QuotaFile);
    Exit;
  end;
  QuotaFile^.SpaceGrace := Header.SpaceGrace;
  QuotaFile^.InodeGrace := Header.InodeGrace;
  QuotaFile^.BlockCount := Header.BlockCount;
  QuotaFile^.FreeBlock := Header.FreeBlock;
  QuotaFile^.FreeEntry := Header.FreeEntry;
end;

procedure CloseQuotaFile(var QuotaFile: PQuotaFile);
begin
  if QuotaFile <> nil then
    FreeKernelMemory(QuotaFile);
  QuotaFile := nil;
end;

{ --- Finding ------------------------------------------------------------ }

{ Which of a tree block's 256 references leads on to Id at Depth. }
function IndexAtDepth(Id: LongWord; Depth: LongWord): LongWord;
begin
  Result := (Id shr ((TreeDepth - 1 - Depth) * 8)) and $FF;
end;

function RecordIsUnused(const Data: TQuotaBlock; Slot: LongWord): Boolean;
var
  Index: LongWord;
begin
  for Index := 0 to RecordSize - 1 do
    if Data[DataHeaderSize + Slot * RecordSize + Index] <> 0 then
      Exit(False);
  Result := True;
end;

function FindQuotaRecord(QuotaFile: PQuotaFile; Id: LongWord; out Offset: QWord): TFileSystemStatus;
var
  Data: TQuotaBlock;
  Block: LongWord;
  Depth: LongWord;
  Slot: LongWord;
  Header: ^TDataHeader;
begin
  Offset := 0;
  Block := TreeRoot;
  for Depth := 0 to TreeDepth - 1 do
  begin
    Result := ReadQuotaBlock(QuotaFile, Block, Data);
    if Result <> StatusSuccess then
      Exit;
    Block := PLongWord(@Data[0])[IndexAtDepth(Id, Depth)];
    if Block = 0 then
      Exit(StatusSuccess);
  end;
  Result := ReadQuotaBlock(QuotaFile, Block, Data);
  if Result <> StatusSuccess then
    Exit;
  Header := @Data[0];
  if Header^.Entries > RecordsPerBlock then
    Exit(StatusCorrupted);
  for Slot := 0 to RecordsPerBlock - 1 do
    if (PLongWord(@Data[DataHeaderSize + Slot * RecordSize])^ = Id) and not RecordIsUnused(Data, Slot) then
    begin
      Offset := QWord(Block) * QuotaBlockSize + DataHeaderSize + Slot * RecordSize;
      Exit(StatusSuccess);
    end;
  { The tree leads here, but the block does not have the id. }
  Result := StatusCorrupted;
end;

{ --- Adding -------------------------------------------------------------- }

{ A zeroed quota block: one from the chain of free blocks, or one more at
  the end of the file (growing it when its last block is full). }
function TakeFreeBlock(QuotaFile: PQuotaFile; out Block: LongWord): TFileSystemStatus;
var
  Ext: PExtVolume;
  Data: TQuotaBlock;
  NeededBytes: QWord;
begin
  Ext := ExtVolumeOf(@QuotaFile^.Node.Common);
  Block := 0;
  if QuotaFile^.FreeBlock <> 0 then
  begin
    Block := QuotaFile^.FreeBlock;
    Result := ReadQuotaBlock(QuotaFile, Block, Data);
    if Result <> StatusSuccess then
      Exit;
    QuotaFile^.FreeBlock := TDataHeader((@Data[0])^).NextFree;
    if QuotaFile^.FreeBlock >= QuotaFile^.BlockCount then
      Exit(StatusCorrupted);
  end
  else
  begin
    if QuotaFile^.BlockCount >= MaximumQuotaBlocks then
      Exit(StatusNoSpace);
    Block := QuotaFile^.BlockCount;
    NeededBytes := QWord(Block + 1) * QuotaBlockSize;
    if NeededBytes > QuotaFile^.Node.Common.Information.SizeInBytes then
    begin
      { Quota files are never charged to a quota. }
      Result := AllocateBlockRange(@QuotaFile^.Node, LongWord((NeededBytes - 1) div Ext^.BlockSize), 1);
      if Result <> StatusSuccess then
        Exit;
      SetInodeSize(InodeRecord(@QuotaFile^.Node)^, NeededBytes);
      RefreshNodeInformation(@QuotaFile^.Node);
      Result := WriteNodeInode(@QuotaFile^.Node);
      if Result <> StatusSuccess then
        Exit;
    end;
    Inc(QuotaFile^.BlockCount);
  end;
  FillMemory(@Data[0], QuotaBlockSize, 0);
  Result := WriteQuotaBlock(QuotaFile, Block, Data);
  if Result = StatusSuccess then
    Result := WriteHeaderInfo(QuotaFile);
end;

{ Puts data block Block (read into Data) at the head of the chain of
  blocks with a free record. }
function LinkFreeEntryBlock(QuotaFile: PQuotaFile; Block: LongWord; var Data: TQuotaBlock): TFileSystemStatus;
var
  Next: TQuotaBlock;
begin
  TDataHeader((@Data[0])^).NextFree := QuotaFile^.FreeEntry;
  TDataHeader((@Data[0])^).PreviousFree := 0;
  if QuotaFile^.FreeEntry <> 0 then
  begin
    Result := ReadQuotaBlock(QuotaFile, QuotaFile^.FreeEntry, Next);
    if Result <> StatusSuccess then
      Exit;
    TDataHeader((@Next[0])^).PreviousFree := Block;
    Result := WriteQuotaBlock(QuotaFile, QuotaFile^.FreeEntry, Next);
    if Result <> StatusSuccess then
      Exit;
  end;
  QuotaFile^.FreeEntry := Block;
  Result := WriteHeaderInfo(QuotaFile);
end;

{ Takes data block Block (read into Data, now full) off that chain. }
function UnlinkFreeEntryBlock(QuotaFile: PQuotaFile; Block: LongWord; var Data: TQuotaBlock): TFileSystemStatus;
var
  Other: TQuotaBlock;
  Next, Previous: LongWord;
begin
  Next := TDataHeader((@Data[0])^).NextFree;
  Previous := TDataHeader((@Data[0])^).PreviousFree;
  if Next <> 0 then
  begin
    Result := ReadQuotaBlock(QuotaFile, Next, Other);
    if Result <> StatusSuccess then
      Exit;
    TDataHeader((@Other[0])^).PreviousFree := Previous;
    Result := WriteQuotaBlock(QuotaFile, Next, Other);
    if Result <> StatusSuccess then
      Exit;
  end;
  if Previous <> 0 then
  begin
    Result := ReadQuotaBlock(QuotaFile, Previous, Other);
    if Result <> StatusSuccess then
      Exit;
    TDataHeader((@Other[0])^).NextFree := Next;
    Result := WriteQuotaBlock(QuotaFile, Previous, Other);
    if Result <> StatusSuccess then
      Exit;
  end
  else if QuotaFile^.FreeEntry = Block then
  begin
    QuotaFile^.FreeEntry := Next;
    Result := WriteHeaderInfo(QuotaFile);
    if Result <> StatusSuccess then
      Exit;
  end;
  TDataHeader((@Data[0])^).NextFree := 0;
  TDataHeader((@Data[0])^).PreviousFree := 0;
  Result := StatusSuccess;
end;

{ Puts Id's record into a data block with room (a new one if none has
  any); Block is that data block. }
function PlaceRecord(QuotaFile: PQuotaFile; Id: LongWord; out Block: LongWord; out Offset: QWord): TFileSystemStatus;
var
  Data: TQuotaBlock;
  Slot: LongWord;
  Header: ^TDataHeader;
  QuotaRecord: TQuotaRecord;
begin
  Offset := 0;
  if QuotaFile^.FreeEntry <> 0 then
  begin
    Block := QuotaFile^.FreeEntry;
    Result := ReadQuotaBlock(QuotaFile, Block, Data);
  end
  else
  begin
    Result := TakeFreeBlock(QuotaFile, Block);
    if Result = StatusSuccess then
      Result := ReadQuotaBlock(QuotaFile, Block, Data);
    if Result = StatusSuccess then
      Result := LinkFreeEntryBlock(QuotaFile, Block, Data);
  end;
  if Result <> StatusSuccess then
    Exit;
  Header := @Data[0];
  if Header^.Entries >= RecordsPerBlock then
    Exit(StatusCorrupted);
  Slot := 0;
  while (Slot < RecordsPerBlock) and not RecordIsUnused(Data, Slot) do
    Inc(Slot);
  if Slot >= RecordsPerBlock then
    Exit(StatusCorrupted);
  Inc(Header^.Entries);
  if Header^.Entries = RecordsPerBlock then
  begin
    Result := UnlinkFreeEntryBlock(QuotaFile, Block, Data);
    if Result <> StatusSuccess then
      Exit;
  end;
  { An empty record for id 0 would read as unused: its inode grace time
    is 1 then (read back as 0). }
  FillMemory(@QuotaRecord, SizeOf(QuotaRecord), 0);
  QuotaRecord.Id := Id;
  if Id = 0 then
    QuotaRecord.InodeGraceEnds := 1;
  CopyMemory(@Data[DataHeaderSize + Slot * RecordSize], @QuotaRecord, RecordSize);
  Result := WriteQuotaBlock(QuotaFile, Block, Data);
  Offset := QWord(Block) * QuotaBlockSize + DataHeaderSize + Slot * RecordSize;
end;

{ Follows the tree down from the root to Id's data block, making the
  tree blocks that are missing, and puts the record there. }
function AddQuotaRecord(QuotaFile: PQuotaFile; Id: LongWord; out Offset: QWord): TFileSystemStatus;
var
  Data: TQuotaBlock;
  Block, Reference, Index, Depth: LongWord;
begin
  Offset := 0;
  Block := TreeRoot;
  for Depth := 0 to TreeDepth - 1 do
  begin
    Result := ReadQuotaBlock(QuotaFile, Block, Data);
    if Result <> StatusSuccess then
      Exit;
    Index := IndexAtDepth(Id, Depth);
    Reference := PLongWord(@Data[0])[Index];
    if Reference = 0 then
    begin
      { The last level leads to data blocks, shared by many ids. }
      if Depth = TreeDepth - 1 then
        Result := PlaceRecord(QuotaFile, Id, Reference, Offset)
      else
        Result := TakeFreeBlock(QuotaFile, Reference);
      if Result <> StatusSuccess then
        Exit;
      { Read again: the new block may have come off the chain through it. }
      Result := ReadQuotaBlock(QuotaFile, Block, Data);
      if Result <> StatusSuccess then
        Exit;
      PLongWord(@Data[0])[Index] := Reference;
      Result := WriteQuotaBlock(QuotaFile, Block, Data);
      if (Result <> StatusSuccess) or (Depth = TreeDepth - 1) then
        Exit;
    end
    else if Depth = TreeDepth - 1 then
      { The last level is the id's own (its last byte): taken, it has a
        record already. }
      Exit(StatusCorrupted);
    Block := Reference;
  end;
  Result := StatusCorrupted;
end;

{ --- Records ------------------------------------------------------------- }

function ReadQuotaRecord(QuotaFile: PQuotaFile; Offset: QWord; out QuotaRecord: TQuotaRecord): TFileSystemStatus;
begin
  FillMemory(@QuotaRecord, SizeOf(QuotaRecord), 0);
  Result := ReadFileBytes(QuotaFile, Offset, RecordSize, @QuotaRecord);
  if (Result = StatusSuccess) and (QuotaRecord.Id = 0) and (QuotaRecord.InodeGraceEnds = 1) and
     (QuotaRecord.Inodes = 0) and (QuotaRecord.Space = 0) and (QuotaRecord.InodeHardLimit = 0) and
     (QuotaRecord.InodeSoftLimit = 0) and (QuotaRecord.SpaceHardLimit = 0) and
     (QuotaRecord.SpaceSoftLimit = 0) and (QuotaRecord.SpaceGraceEnds = 0) then
    QuotaRecord.InodeGraceEnds := 0;
end;

function WriteQuotaRecord(QuotaFile: PQuotaFile; Offset: QWord; const QuotaRecord: TQuotaRecord): TFileSystemStatus;
var
  Stored: TQuotaRecord;
begin
  Stored := QuotaRecord;
  if (Stored.Id = 0) and (Stored.Inodes = 0) and (Stored.Space = 0) and (Stored.InodeHardLimit = 0) and
     (Stored.InodeSoftLimit = 0) and (Stored.SpaceHardLimit = 0) and (Stored.SpaceSoftLimit = 0) and
     (Stored.SpaceGraceEnds = 0) and (Stored.InodeGraceEnds = 0) then
    Stored.InodeGraceEnds := 1;
  Result := WriteFileBytes(QuotaFile, Offset, RecordSize, @Stored);
end;

end.
