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
  Mounted ext2/3/4 volume state: geometry, group descriptors and inodes
  (block and inode allocation is in FileSystem.Ext.Allocation).

  Checksums are computed and checked by FileSystem.Ext.Checksums:
  descriptors and inodes read here with a wrong one are StatusCorrupted.
}
unit FileSystem.Ext.Volume;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types,
  FileSystem.Ext.Structures,
  FileSystem.Ext.DirectoryHash,
  FileSystem.Ext.JournalLog,
  FileSystem.Ext.Transactions;

type
  PExtVolume = ^TExtVolume;
  TExtVolume = record
    BlockSize: QWord;
    InodeSize: LongWord;
    InodesPerGroup: LongWord;
    BlocksPerGroup: LongWord;
    { Allocation is by clusters of ClusterRatio blocks (1 << ClusterShift;
      more than one with bigalloc); the bitmaps have a bit per cluster. }
    ClusterRatio: LongWord;
    ClusterShift: LongWord;
    ClustersPerGroup: LongWord;
    FirstDataBlock: LongWord;
    GroupCount: LongWord;
    DescriptorSize: LongWord;
    DescriptorsPerBlock: LongWord;
    FirstMetaBlockGroup: LongWord;
    FeatureCompatible: LongWord;
    FeatureIncompatible: LongWord;
    FeatureReadOnlyCompatible: LongWord;
    BlockCount: QWord;
    FirstNonReservedInode: LongWord;
    WantExtraInodeSize: Word;
    HasMetadataChecksums: Boolean;
    HasGroupDescriptorChecksums: Boolean;
    ChecksumSeed: LongWord;
    Uuid: array[0..15] of Byte;
    { Indexed directories: the hash seed, the hash new indexes get, and
      whether names hash as unsigned chars. }
    HashSeed: TDirectoryHashSeed;
    DefaultHashVersion: Byte;
    HashIsUnsigned: Boolean;
    { Case folding (utf8-12.1) for folders with the casefold flag, and
      whether names that cannot be folded are refused there. }
    FoldsCase: Boolean;
    FoldingIsStrict: Boolean;
    { Free counters, written to the superblock by SyncSuperblock. }
    FreeClusterCount: QWord;
    FreeInodeCount: LongWord;
    SuperblockNeedsWriting: Boolean;
    { The journal being written, nil for volumes written in place. }
    Journal: PExtJournal;
    { Files removed while open, newest first: the in-memory copy of the
      orphan list that starts at the superblock (FileSystem.Ext.Orphans). }
    FirstOrphan: Pointer;
    { The orphan file (FileSystem.Ext.OrphanFile), nil if the volume has
      none or it is not used. }
    OrphanFile: Pointer;
    { The quota files (FileSystem.Ext.Quota), nil without quotas or on a
      volume that is not written. }
    Quotas: Pointer;
    { The earliest deletion time written into a freed inode: the
      superblock's inode count at least, since e2fsck reads a smaller
      deletion time as a link of the orphan list (a damaged one, as the
      inode is not on it), and not before the volume was made or last
      written. The wall clock starts at zero on machines without a
      real-time clock, so the uptime alone is no deletion time. }
    EarliestDeletionTime: LongWord;
  end;

  PExtNode = ^TExtNode;
  TExtNode = record
    Common: TNode;
    InodeNumber: LongWord;
    { The complete on-disk inode (InodeSize bytes); its first part is
      reached through InodeRecord. }
    InodeBytes: array[0..MaximumInodeSize - 1] of Byte;
    { On the orphan list: removed while open; the next one on it. }
    IsOrphan: Boolean;
    NextOrphan: PExtNode;
    { Its slot in the orphan file plus one (0: not there; it is on the
      classic list if IsOrphan). }
    OrphanSlot: LongWord;
    { The extent last mapped (extent files): blocks CachedLogical and
      CachedLength after it are at CachedPhysical on (0: read as zeros).
      Cleared whenever the tree changes. }
    HasCachedExtent: Boolean;
    CachedLogical: LongWord;
    CachedLength: LongWord;
    CachedPhysical: QWord;
    { The keys of an encrypted file or folder (FileSystem.Encryption.
      PFileKeys), derived on first use; freed with the node. }
    Keys: Pointer;
  end;

function ExtVolumeOf(Node: PNode): PExtVolume;

{ All of the driver's disk accesses go through these. Reads see the
  running transaction; metadata writes go into it (on journaled
  volumes); file data is written in place. A nil Buffer writes zeros. }
function ExtRead(Volume: PVolume; Offset, ByteCount: QWord; Buffer: Pointer): Boolean;
function ExtWriteMetadata(Volume: PVolume; Offset, ByteCount: QWord; Buffer: Pointer): Boolean;
function ExtWriteData(Volume: PVolume; Offset, ByteCount: QWord; Buffer: Pointer): Boolean;

function InodeRecord(Node: PExtNode): PInode;
function HasIncompatibleFeature(Ext: PExtVolume; Feature: LongWord): Boolean;

{ --- Group descriptors --- }
function GroupDescriptorOffset(Ext: PExtVolume; Group: LongWord): QWord;
{ Reads a group descriptor; one whose checksum is wrong is
  StatusCorrupted. }
function ReadGroupDescriptor(Volume: PVolume; Group: LongWord; Descriptor: PByte): TFileSystemStatus;
{ Recomputes the descriptor checksum and writes it. }
function WriteGroupDescriptor(Volume: PVolume; Group: LongWord; Descriptor: PByte): TFileSystemStatus;
function DescriptorValue(Ext: PExtVolume; Descriptor: PByte; LowOffset, HighOffset: Integer;
  IsWide: Boolean): QWord;
procedure SetDescriptorValue(Ext: PExtVolume; Descriptor: PByte; LowOffset, HighOffset: Integer;
  IsWide: Boolean; Value: QWord);

{ --- Inodes --- }
{ Copies the inode's type, size, links, mode and time into the node's
  generic information. }
procedure RefreshNodeInformation(Node: PExtNode);
{ Reads an inode; one whose checksum is wrong is StatusCorrupted (an
  inode never used, all zeros, is taken as it is). }
function ReadInodeBytes(Volume: PVolume; InodeNumber: LongWord; Destination: PByte): TFileSystemStatus;
{ Writes Node's inode back, updating its checksum. }
function WriteNodeInode(Node: PExtNode): TFileSystemStatus;
{ Where an inode is on the disk, in bytes. }
function InodeOffset(Volume: PVolume; InodeNumber: LongWord; out Offset: QWord): TFileSystemStatus;
{ True if the inode is large enough to hold the 32-bit field at
  FieldOffset. }
function InodeHasField(Node: PExtNode; FieldOffset: LongWord): Boolean;
{ The bytes of storage the inode owns (its i_blocks). }
function AllocatedBytesOf(Node: PExtNode): QWord;

{ --- Groups --- }
function GroupHasSuperblockBackup(Ext: PExtVolume; Group: LongWord): Boolean;
function GroupOfInode(Ext: PExtVolume; InodeNumber: LongWord): LongWord;
function GroupOfBlock(Ext: PExtVolume; Block: QWord): LongWord;

{ Brings the superblock's free counters and checksum up to date. }
function SyncSuperblock(Volume: PVolume): TFileSystemStatus;

implementation

uses
  Runtime.Memory,
  Runtime.Checksums,
  Memory.KernelHeap,
  FileSystem.Ext.Checksums;

function ExtVolumeOf(Node: PNode): PExtVolume;
begin
  Result := PExtVolume(Node^.Volume^.DriverData);
end;

function JournalOf(Volume: PVolume): PExtJournal;
begin
  Result := PExtVolume(Volume^.DriverData)^.Journal;
end;

function ExtRead(Volume: PVolume; Offset, ByteCount: QWord; Buffer: Pointer): Boolean;
begin
  Result := JournalRead(JournalOf(Volume), Volume, Offset, ByteCount, Buffer);
end;

function ExtWriteMetadata(Volume: PVolume; Offset, ByteCount: QWord; Buffer: Pointer): Boolean;
begin
  Result := JournalWriteMetadata(JournalOf(Volume), Volume, Offset, ByteCount, Buffer);
end;

function ExtWriteData(Volume: PVolume; Offset, ByteCount: QWord; Buffer: Pointer): Boolean;
begin
  Result := JournalWriteData(JournalOf(Volume), Volume, Offset, ByteCount, Buffer);
end;

function InodeRecord(Node: PExtNode): PInode;
begin
  Result := PInode(@Node^.InodeBytes[0]);
end;

function HasIncompatibleFeature(Ext: PExtVolume; Feature: LongWord): Boolean;
begin
  Result := (Ext^.FeatureIncompatible and Feature) <> 0;
end;

{ --- Group descriptors ----------------------------------------------- }

function IsPowerOf(Value, Base: LongWord): Boolean;
begin
  while (Value > 1) and ((Value mod Base) = 0) do
    Value := Value div Base;
  Result := Value = 1;
end;

{ With the sparse superblock feature only groups 0, 1 and powers of 3, 5
  and 7 hold superblock (and descriptor) backups. }
function GroupHasSuperblockBackup(Ext: PExtVolume; Group: LongWord): Boolean;
begin
  if (Ext^.FeatureReadOnlyCompatible and ReadOnlyCompatibleSparseSuper) = 0 then
    Exit(True);
  Result := (Group <= 1) or IsPowerOf(Group, 3) or IsPowerOf(Group, 5) or IsPowerOf(Group, 7);
end;

function GroupDescriptorOffset(Ext: PExtVolume; Group: LongWord): QWord;
var
  MetaGroup: LongWord;
  FirstGroupOfMeta: LongWord;
  DescriptorBlock: QWord;
  SuperblockBlock: QWord;
begin
  { The descriptors follow the block the superblock is in (with bigalloc
    the first data block is 0 even with 1 KiB blocks, and the superblock
    is in block 1 then). }
  SuperblockBlock := SuperblockOffset div Ext^.BlockSize;
  if (not HasIncompatibleFeature(Ext, IncompatibleMetaBlockGroups)) or
     (Group < Ext^.FirstMetaBlockGroup * Ext^.DescriptorsPerBlock) then
    Exit((SuperblockBlock + 1) * Ext^.BlockSize + QWord(Group) * Ext^.DescriptorSize);

  { With META_BG each run of DescriptorsPerBlock groups keeps its single
    descriptor block in the first group of the run. }
  MetaGroup := Group div Ext^.DescriptorsPerBlock;
  FirstGroupOfMeta := MetaGroup * Ext^.DescriptorsPerBlock;
  DescriptorBlock := QWord(Ext^.FirstDataBlock) + QWord(FirstGroupOfMeta) * Ext^.BlocksPerGroup;
  if FirstGroupOfMeta = 0 then
    DescriptorBlock := SuperblockBlock;
  if GroupHasSuperblockBackup(Ext, FirstGroupOfMeta) then
    Inc(DescriptorBlock);
  Result := DescriptorBlock * Ext^.BlockSize + QWord(Group mod Ext^.DescriptorsPerBlock) * Ext^.DescriptorSize;
end;

function ReadGroupDescriptor(Volume: PVolume; Group: LongWord; Descriptor: PByte): TFileSystemStatus;
var
  Ext: PExtVolume;
begin
  Ext := PExtVolume(Volume^.DriverData);
  FillMemory(Descriptor, MaximumDescriptorSize, 0);
  if Group >= Ext^.GroupCount then
    Exit(StatusCorrupted);
  if not ExtRead(Volume, GroupDescriptorOffset(Ext, Group), Ext^.DescriptorSize, Descriptor) then
    Exit(StatusIoError);
  if not GroupDescriptorChecksumIsValid(Ext, Group, Descriptor) then
    Exit(StatusCorrupted);
  Result := StatusSuccess;
end;

function WriteGroupDescriptor(Volume: PVolume; Group: LongWord; Descriptor: PByte): TFileSystemStatus;
var
  Ext: PExtVolume;
begin
  Ext := PExtVolume(Volume^.DriverData);
  if Ext^.HasMetadataChecksums or Ext^.HasGroupDescriptorChecksums then
    PWord(Descriptor + DescriptorOffsetChecksum)^ := GroupDescriptorChecksum(Ext, Group, Descriptor);
  if not ExtWriteMetadata(Volume, GroupDescriptorOffset(Ext, Group), Ext^.DescriptorSize, Descriptor) then
    Exit(StatusIoError);
  Result := StatusSuccess;
end;

{ Descriptor fields are split into a low part and, in 64-byte
  descriptors, a high part. IsWide selects 32-bit (True) or 16-bit
  halves. }
function DescriptorValue(Ext: PExtVolume; Descriptor: PByte; LowOffset, HighOffset: Integer;
  IsWide: Boolean): QWord;
begin
  if IsWide then
  begin
    Result := PLongWord(Descriptor + LowOffset)^;
    if Ext^.DescriptorSize >= MaximumDescriptorSize then
      Result := Result or (QWord(PLongWord(Descriptor + HighOffset)^) shl 32);
  end
  else
  begin
    Result := PWord(Descriptor + LowOffset)^;
    if Ext^.DescriptorSize >= MaximumDescriptorSize then
      Result := Result or (QWord(PWord(Descriptor + HighOffset)^) shl 16);
  end;
end;

procedure SetDescriptorValue(Ext: PExtVolume; Descriptor: PByte; LowOffset, HighOffset: Integer;
  IsWide: Boolean; Value: QWord);
begin
  if IsWide then
  begin
    PLongWord(Descriptor + LowOffset)^ := LongWord(Value);
    if Ext^.DescriptorSize >= MaximumDescriptorSize then
      PLongWord(Descriptor + HighOffset)^ := LongWord(Value shr 32);
  end
  else
  begin
    PWord(Descriptor + LowOffset)^ := Word(Value);
    if Ext^.DescriptorSize >= MaximumDescriptorSize then
      PWord(Descriptor + HighOffset)^ := Word(Value shr 16);
  end;
end;

{ --- Inodes ---------------------------------------------------------- }

function GroupOfInode(Ext: PExtVolume; InodeNumber: LongWord): LongWord;
begin
  Result := (InodeNumber - 1) div Ext^.InodesPerGroup;
end;

function GroupOfBlock(Ext: PExtVolume; Block: QWord): LongWord;
begin
  Result := LongWord((Block - Ext^.FirstDataBlock) div Ext^.BlocksPerGroup);
end;

function InodeOffset(Volume: PVolume; InodeNumber: LongWord; out Offset: QWord): TFileSystemStatus;
var
  Ext: PExtVolume;
  Descriptor: array[0..MaximumDescriptorSize - 1] of Byte;
  Group: LongWord;
  TableBlock: QWord;
begin
  Ext := PExtVolume(Volume^.DriverData);
  Offset := 0;
  if (InodeNumber = 0) or (QWord(InodeNumber) > QWord(Ext^.InodesPerGroup) * Ext^.GroupCount) then
    Exit(StatusCorrupted);

  Group := GroupOfInode(Ext, InodeNumber);
  Result := ReadGroupDescriptor(Volume, Group, @Descriptor[0]);
  if Result <> StatusSuccess then
    Exit;
  TableBlock := DescriptorValue(Ext, @Descriptor[0], DescriptorOffsetInodeTableLow,
    DescriptorOffsetInodeTableHigh, True);
  if (TableBlock = 0) or (TableBlock >= Ext^.BlockCount) then
    Exit(StatusCorrupted);

  Offset := TableBlock * Ext^.BlockSize + QWord((InodeNumber - 1) mod Ext^.InodesPerGroup) * Ext^.InodeSize;
end;

{ i_blocks counts 512-byte sectors, or file system blocks for inodes
  with the huge file flag. }
function AllocatedBytesOf(Node: PExtNode): QWord;
var
  Inode: PInode;
  Blocks: QWord;
begin
  Inode := InodeRecord(Node);
  Blocks := Inode^.BlocksLow or (QWord(Inode^.BlocksHigh) shl 32);
  if (Inode^.Flags and InodeFlagHugeFile) <> 0 then
    Result := Blocks * ExtVolumeOf(@Node^.Common)^.BlockSize
  else
    Result := Blocks * 512;
end;

const
  { The extra time fields of a large inode: nanoseconds (bits 2-31)
    and two more bits of seconds (0-1) after each 32-bit time. }
  InodeChangeTimeExtra = $84;
  InodeModificationTimeExtra = $88;
  InodeAccessTimeExtra = $8C;
  InodeCreationTimeExtra = $94;

{ True if the inode is large enough to hold the 32-bit field at
  FieldOffset. }
function InodeHasField(Node: PExtNode; FieldOffset: LongWord): Boolean;
var
  ExtraSize: Word;
begin
  if ExtVolumeOf(@Node^.Common)^.InodeSize <= GoodOldInodeSize then
    Exit(False);
  ExtraSize := PWord(@Node^.InodeBytes[InodeExtraSizeOffset])^;
  Result := GoodOldInodeSize + ExtraSize >= FieldOffset + 4;
end;

{ Applies an extra time field to Seconds (from the base field) and
  gives its nanoseconds. }
procedure ApplyExtraTime(Node: PExtNode; ExtraOffset: LongWord; var Seconds: Int64;
  out Nanoseconds: LongWord);
var
  Extra: LongWord;
begin
  Nanoseconds := 0;
  if not InodeHasField(Node, ExtraOffset) then
    Exit;
  Extra := PLongWord(@Node^.InodeBytes[ExtraOffset])^;
  Nanoseconds := Extra shr 2;
  if Nanoseconds > 999999999 then
    Nanoseconds := 0;
  if (Extra and 3) <> 0 then
    Seconds := Int64(LongInt(LongWord(Seconds))) + (Int64(Extra and 3) shl 32);
end;

{ The nanoseconds and the time the inode was made (crtime), where the
  inode is large enough to have them. }
procedure RefreshExtraTimes(Node: PExtNode);
var
  Information: ^TNodeInformation;
  Birth: Int64;
begin
  Information := @Node^.Common.Information;
  ApplyExtraTime(Node, InodeChangeTimeExtra, Information^.ChangeTime, Information^.ChangeNanoseconds);
  ApplyExtraTime(Node, InodeModificationTimeExtra, Information^.ModificationTime,
    Information^.ModificationNanoseconds);
  ApplyExtraTime(Node, InodeAccessTimeExtra, Information^.AccessTime, Information^.AccessNanoseconds);
  Information^.BirthTime := 0;
  Information^.BirthNanoseconds := 0;
  if InodeHasField(Node, InodeCreationTimeOffset) then
  begin
    Birth := PLongWord(@Node^.InodeBytes[InodeCreationTimeOffset])^;
    ApplyExtraTime(Node, InodeCreationTimeExtra, Birth, Information^.BirthNanoseconds);
    Information^.BirthTime := Birth;
  end;
end;

procedure RefreshNodeInformation(Node: PExtNode);
var
  Inode: PInode;
begin
  Inode := InodeRecord(Node);
  case Inode^.Mode and ModeTypeMask of
    ModeTypeDirectory: Node^.Common.Information.Kind := NodeKindDirectory;
    ModeTypeRegular: Node^.Common.Information.Kind := NodeKindFile;
    ModeTypeSymbolicLink: Node^.Common.Information.Kind := NodeKindSymbolicLink;
    ModeTypeFifo: Node^.Common.Information.Kind := NodeKindFifo;
    ModeTypeSocket: Node^.Common.Information.Kind := NodeKindSocket;
  else
    Node^.Common.Information.Kind := NodeKindOther;
  end;
  Node^.Common.Information.SizeInBytes := InodeSize(Inode^);
  Node^.Common.Information.NodeNumber := Node^.InodeNumber;
  Node^.Common.Information.LinkCount := Inode^.LinksCount;
  Node^.Common.Information.Mode := Inode^.Mode and ModePermissionMask;
  Node^.Common.Information.OwnerId := Inode^.UserId or (LongWord(Inode^.UserIdHigh) shl 16);
  Node^.Common.Information.GroupId := Inode^.GroupId or (LongWord(Inode^.GroupIdHigh) shl 16);
  Node^.Common.Information.ModificationTime := Inode^.ModificationTime;
  Node^.Common.Information.AccessTime := Inode^.AccessTime;
  Node^.Common.Information.ChangeTime := Inode^.ChangeTime;
  RefreshExtraTimes(Node);
  Node^.Common.Information.AllocatedBytes := AllocatedBytesOf(Node);
end;

function ReadInodeBytes(Volume: PVolume; InodeNumber: LongWord; Destination: PByte): TFileSystemStatus;
var
  Ext: PExtVolume;
  Offset: QWord;
begin
  Ext := PExtVolume(Volume^.DriverData);
  Result := InodeOffset(Volume, InodeNumber, Offset);
  if Result <> StatusSuccess then
    Exit;
  if not ExtRead(Volume, Offset, Ext^.InodeSize, Destination) then
    Result := StatusIoError
  else if not InodeChecksumIsValid(Ext, InodeNumber, Destination) then
    Result := StatusCorrupted;
end;

function WriteNodeInode(Node: PExtNode): TFileSystemStatus;
var
  Ext: PExtVolume;
  Offset: QWord;
begin
  Ext := ExtVolumeOf(@Node^.Common);
  Result := InodeOffset(Node^.Common.Volume, Node^.InodeNumber, Offset);
  if Result <> StatusSuccess then
    Exit;
  UpdateInodeChecksum(Ext, Node^.InodeNumber, @Node^.InodeBytes[0]);
  if not ExtWriteMetadata(Node^.Common.Volume, Offset, Ext^.InodeSize, @Node^.InodeBytes[0]) then
    Result := StatusIoError;
end;

{ --- Bitmaps --------------------------------------------------------- }

{ Reads a whole bitmap block of the group Descriptor describes into a
  heap buffer; a bitmap whose checksum is wrong is StatusCorrupted. }
{ --- Superblock ------------------------------------------------------ }

function SyncSuperblock(Volume: PVolume): TFileSystemStatus;
var
  Ext: PExtVolume;
  Buffer: PByte;
  Superblock: PSuperblock;
  Checksum: LongWord;
  FreeBlocks: QWord;
begin
  Ext := PExtVolume(Volume^.DriverData);
  if not Ext^.SuperblockNeedsWriting then
    Exit(StatusSuccess);

  Buffer := PByte(AllocateKernelMemory(SuperblockSize));
  if Buffer = nil then
    Exit(StatusOutOfMemory);
  if not ExtRead(Volume, SuperblockOffset, SuperblockSize, Buffer) then
  begin
    FreeKernelMemory(Buffer);
    Exit(StatusIoError);
  end;

  Superblock := PSuperblock(Buffer);
  { The superblock counts free blocks, the descriptors free clusters. }
  FreeBlocks := Ext^.FreeClusterCount shl Ext^.ClusterShift;
  Superblock^.FreeBlocksCountLow := LongWord(FreeBlocks);
  if HasIncompatibleFeature(Ext, Incompatible64Bit) then
    Superblock^.FreeBlocksCountHigh := LongWord(FreeBlocks shr 32);
  Superblock^.FreeInodesCount := Ext^.FreeInodeCount;

  if Ext^.HasMetadataChecksums then
  begin
    Checksum := Crc32cUpdate(Crc32InitialValue, Buffer, SuperblockChecksumOffset);
    PLongWord(Buffer + SuperblockChecksumOffset)^ := Checksum;
  end;

  if ExtWriteMetadata(Volume, SuperblockOffset, SuperblockSize, Buffer) then
  begin
    Ext^.SuperblockNeedsWriting := False;
    Result := StatusSuccess;
  end
  else
    Result := StatusIoError;
  FreeKernelMemory(Buffer);
end;

end.
