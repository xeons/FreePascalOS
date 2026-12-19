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
  ext2, ext3 and ext4 file system driver.

  The three are one family. ext3 adds a journal to ext2; ext4 adds
  extents, 64-bit block numbers, flexible block groups, metadata
  checksums and more. This driver reads all of them and writes them as
  long as the volume uses no feature it cannot keep consistent; such
  volumes are mounted read-only.

  ext3 and ext4 volumes are written through their journal: every driver
  call that changes the volume joins the running transaction, which is
  committed to the journal (every few seconds, when it is big, or when a
  file or the volume is synced) before anything is written in place. A volume whose journal
  needs recovery (it was not unmounted cleanly) has its journal replayed
  when it is mounted, unless it is to be mounted read-only.

  Name lookups are exact (case sensitive).

  The work is split over several units:
    FileSystem.Ext.Structures    on-disk records and feature flags
    FileSystem.Ext.Volume        group descriptors, inodes
    FileSystem.Ext.Allocation    block and inode allocation
    FileSystem.Ext.Checksums     metadata checksums
    FileSystem.Ext.Blocks        block pointers and extent trees
    FileSystem.Ext.Directories   directory records
    FileSystem.Ext.Write         creating, writing, removing, renaming
    FileSystem.Ext.Attributes    permissions, owners, times, hard links
    FileSystem.Ext.JournalFormat the journal's on-disk format
    FileSystem.Ext.Transactions  transactions: calls joining them, reading
                                 and writing through them
    FileSystem.Ext.JournalLog    the journal record and its I/O
    FileSystem.Ext.RunningTransaction  the running transaction's tables
    FileSystem.Ext.CommitWriting committing and checkpointing
    FileSystem.Ext.FreedBlocks   blocks freed by the running transaction
    FileSystem.Ext.CommitTimer   committing transactions on idle volumes
    FileSystem.Ext.JournalRecovery  replaying the journal
    FileSystem.Ext.FastCommit    the journal's fast commit area
    FileSystem.Ext.FastCommitReplay  replaying fast commits
    FileSystem.Ext.Journal       finding and checking the journal
    FileSystem.Ext.Orphans       files removed while open, the orphan list
    FileSystem.Ext               (this unit) probing, mounting, reading
}
unit FileSystem.Ext;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types;

function ExtFileSystemDriver: PFileSystemDriver;

{ For tests: commits what the running transaction holds; the next
  transaction committed on Volume (with the changes made from now on)
  stops before it is written in place, as if the machine crashed right
  after the commit; nothing more is written to the volume, which becomes
  read-only. False if Volume has no journal being written. }
function SimulateCrashAfterNextCommit(Volume: PVolume): Boolean;

implementation

uses
  Runtime.Memory,
  Runtime.LinkedList,
  Runtime.Text,
  Runtime.Checksums,
  Memory.KernelHeap,
  Io.BlockDevice,
  Io.BlockCache,
  FileSystem.Ext.Structures,
  FileSystem.Ext.Volume,
  FileSystem.Ext.Allocation,
  FileSystem.Ext.Checksums,
  FileSystem.Ext.Blocks,
  FileSystem.Ext.Directories,
  FileSystem.Ext.Write,
  FileSystem.Ext.Attributes,
  FileSystem.Ext.JournalLog,
  FileSystem.Ext.RunningTransaction,
  FileSystem.Ext.CommitWriting,
  FileSystem.Ext.Transactions,
  FileSystem.Ext.CommitTimer,
  FileSystem.Ext.JournalRecovery,
  FileSystem.Ext.JournalFormat,
  FileSystem.Ext.FastCommit,
  FileSystem.Ext.FastCommitReplay,
  FileSystem.Ext.Journal,
  FileSystem.Ext.Orphans,
  FileSystem.Ext.OrphanFile,
  FileSystem.Ext.Quota,
  FileSystem.Ext.Encryption,
  FileSystem.Ext.EncryptedNames,
  FileSystem.EncryptionKeys,
  Kernel.Mutex,
  Debug.Output;

const
  { Incompatible features that can be read. }
  ReadableIncompatibleFeatures = IncompatibleFileType or IncompatibleNeedsRecovery or
    IncompatibleMetaBlockGroups or IncompatibleExtents or Incompatible64Bit or
    IncompatibleMultipleMountProtection or IncompatibleFlexibleBlockGroups or
    IncompatibleExtendedAttributeInodes or IncompatibleChecksumSeed or
    IncompatibleLargeDirectories or IncompatibleInlineData or IncompatibleEncryption or
    IncompatibleCaseFolding;

  { Incompatible features that prevent writing. }
  WriteBlockingIncompatibleFeatures = IncompatibleNeedsRecovery or
    IncompatibleMultipleMountProtection;

  { Read-only compatible features this driver keeps consistent. }
  WritableReadOnlyCompatibleFeatures = ReadOnlyCompatibleSparseSuper or ReadOnlyCompatibleLargeFile or
    $0004 { btree_dir, unused } or ReadOnlyCompatibleHugeFile or
    ReadOnlyCompatibleGroupDescriptorChecksum or ReadOnlyCompatibleDirectoryLinkCount or
    ReadOnlyCompatibleExtraInodeSize or ReadOnlyCompatibleMetadataChecksum or ReadOnlyCompatibleOrphanPresent or
    ReadOnlyCompatibleBigAllocation or ReadOnlyCompatibleQuota or ReadOnlyCompatibleProjectQuota;

  { Features that only exist from ext4 on. }
  Ext4OnlyIncompatibleFeatures = IncompatibleExtents or Incompatible64Bit or
    IncompatibleFlexibleBlockGroups or IncompatibleInlineData or IncompatibleLargeDirectories;
  Ext4OnlyReadOnlyCompatibleFeatures = ReadOnlyCompatibleHugeFile or
    ReadOnlyCompatibleGroupDescriptorChecksum or ReadOnlyCompatibleDirectoryLinkCount or
    ReadOnlyCompatibleExtraInodeSize or ReadOnlyCompatibleMetadataChecksum or ReadOnlyCompatibleBigAllocation;

  StateHasErrors = $0002;
  { The first inode that is not reserved on revision 0 volumes, and the
    lowest the superblock may name on later ones. }
  GoodOldFirstInode = 11;
  MaximumClusterShift = 16;
  ChecksumTypeCrc32c = 1;
  ChecksumTypeOffset = $175;
  { Case folding: the encoding (1: UTF-8, Unicode 12.1) and its flags. }
  SuperblockEncodingOffset = $27C;
  SuperblockEncodingFlagsOffset = $27E;
  EncodingUtf8Version12 = 1;
  EncodingFlagStrict = 1;

var
  Driver: TFileSystemDriver;

{ --- Nodes ----------------------------------------------------------- }

function LoadNode(Volume: PVolume; InodeNumber: LongWord; out Node: PExtNode): TFileSystemStatus;
begin
  Node := PExtNode(AllocateZeroedKernelMemory(SizeOf(TExtNode)));
  if Node = nil then
    Exit(StatusOutOfMemory);

  Result := ReadInodeBytes(Volume, InodeNumber, @Node^.InodeBytes[0]);
  if Result <> StatusSuccess then
  begin
    FreeKernelMemory(Node);
    Node := nil;
    Exit;
  end;

  Node^.Common.Volume := Volume;
  Node^.InodeNumber := InodeNumber;
  RefreshNodeInformation(Node);
end;

function KindFromFileType(FileType: Byte): TNodeKind;
begin
  case FileType of
    FileTypeRegular: Result := NodeKindFile;
    FileTypeDirectory: Result := NodeKindDirectory;
    FileTypeSymbolicLink: Result := NodeKindSymbolicLink;
    FileTypeFifo: Result := NodeKindFifo;
    FileTypeSocket: Result := NodeKindSocket;
  else
    Result := NodeKindOther;
  end;
end;

{ --- Reading --------------------------------------------------------- }

function ExtLookup(Directory: PNode; Name: PChar; out Found: PNode): TFileSystemStatus;
var
  Entry: TExtDirectoryEntry;
  Node: PExtNode;
begin
  Found := nil;
  if TextIsEqual(Name, '.') or TextIsEqual(Name, '..') then
    Exit(StatusNotFound);
  Result := FindDirectoryEntry(PExtNode(Directory), Name, Entry);
  if Result <> StatusSuccess then
    Exit;
  Result := LoadNode(Directory^.Volume, Entry.InodeNumber, Node);
  if Result = StatusSuccess then
    Found := @Node^.Common;
end;

function ExtReadDirectory(Directory: PNode; var Cursor: TDirectoryCursor;
  out Entry: TDirectoryEntry): TFileSystemStatus;
var
  ExtEntry: TExtDirectoryEntry;
begin
  Result := NextDirectoryEntry(PExtNode(Directory), Cursor, False, ExtEntry);
  if Result <> StatusSuccess then
    Exit;
  { Encrypted folders' names are shown decrypted (or in no-key form). }
  Result := ShownNameOf(PExtNode(Directory), PByte(@ExtEntry.Name[0]), ExtEntry.NameLength, @Entry.Name[0],
    MaximumNameBytes);
  if Result <> StatusSuccess then
    Exit;
  Entry.Kind := KindFromFileType(ExtEntry.FileType);
  Entry.NodeNumber := ExtEntry.InodeNumber;
end;

function ExtReadFile(Node: PNode; Offset: QWord; Buffer: Pointer; ByteCount: QWord;
  out BytesRead: QWord): TFileSystemStatus;
var
  FileSize: QWord;
begin
  BytesRead := 0;
  FileSize := Node^.Information.SizeInBytes;
  if Offset >= FileSize then
    Exit(StatusSuccess);
  if ByteCount > FileSize - Offset then
    ByteCount := FileSize - Offset;

  Result := ReadNodeData(PExtNode(Node), Offset, ByteCount, PByte(Buffer));
  if Result = StatusSuccess then
    BytesRead := ByteCount;
end;

{ An encrypted link's target: its stored bytes (in the inode or a
  block) decrypted. }
function ReadEncryptedLink(Node: PExtNode; StoredSize: QWord; Target: PChar; Capacity: PtrUInt): TFileSystemStatus;
var
  Stored: PByte;
begin
  if (StoredSize < 2) or (StoredSize > ExtVolumeOf(@Node^.Common)^.BlockSize) then
    Exit(StatusCorrupted);
  Stored := PByte(AllocateKernelMemory(StoredSize));
  if Stored = nil then
    Exit(StatusOutOfMemory);
  if IsFastSymbolicLink(@Node^.Common) then
  begin
    CopyMemory(Stored, @InodeRecord(Node)^.Block[0], StoredSize);
    Result := StatusSuccess;
  end
  else
    Result := ReadNodeData(Node, 0, StoredSize, Stored);
  if Result = StatusSuccess then
    Result := DecryptLinkTarget(Node, Stored, LongWord(StoredSize), Target, Capacity);
  FreeKernelMemory(Stored);
end;

function ExtReadSymbolicLink(Node: PNode; Target: PChar; Capacity: PtrUInt): TFileSystemStatus;
var
  ExtNode: PExtNode;
  LinkLength: QWord;
begin
  ExtNode := PExtNode(Node);
  LinkLength := InodeSize(InodeRecord(ExtNode)^);
  if NodeIsEncrypted(ExtNode) then
    Exit(ReadEncryptedLink(ExtNode, LinkLength, Target, Capacity));
  if LinkLength + 1 > Capacity then
    Exit(StatusNameTooLong);

  if IsFastSymbolicLink(Node) then
  begin
    CopyMemory(Target, @InodeRecord(ExtNode)^.Block[0], LinkLength);
    Result := StatusSuccess;
  end
  else
    Result := ReadNodeData(ExtNode, 0, LinkLength, PByte(Target));

  if Result = StatusSuccess then
    Target[LinkLength] := #0;
end;

procedure ExtReleaseNode(Node: PNode);
begin
  ForgetNodeKeys(PExtNode(Node));
  ForgetOrphan(Node);
  FreeKernelMemory(Node);
end;

{ --- Mounting -------------------------------------------------------- }

function ReadSuperblock(Device: PBlockDevice; out Superblock: TSuperblock): Boolean;
begin
  Result := CachedRead(Device, SuperblockOffset, SizeOf(TSuperblock), @Superblock) and
    (Superblock.Magic = ExtMagic);
end;

{ The superblock's geometry stays within what the driver can work with:
  blocks of 1 to 64 KiB, groups whose block and inode bitmaps fit in one
  block (as Linux requires), and the first ordinary inode after the
  reserved ones. Checked at every mount, also the one after a journal
  replay (which may have rewritten the superblock). }
function UsesBigAllocation(const Superblock: TSuperblock): Boolean;
begin
  Result := (Superblock.RevisionLevel <> GoodOldRevision) and
    ((Superblock.FeatureReadOnlyCompatible and ReadOnlyCompatibleBigAllocation) <> 0);
end;

{ Blocks per cluster as a shift: 0 without bigalloc. }
function ClusterShiftOf(const Superblock: TSuperblock): LongWord;
begin
  Result := 0;
  if UsesBigAllocation(Superblock) and (Superblock.LogClusterSize > Superblock.LogBlockSize) then
    Result := Superblock.LogClusterSize - Superblock.LogBlockSize;
end;

function SuperblockGeometryIsValid(const Superblock: TSuperblock; DeviceBytes: QWord): Boolean;
var
  BlockSize: QWord;
  BitsPerBitmap: QWord;
  Shift: LongWord;
begin
  if Superblock.LogBlockSize > 6 then
    Exit(False);
  BlockSize := QWord(1024) shl Superblock.LogBlockSize;
  BitsPerBitmap := BlockSize * 8;
  { With bigalloc: clusters of up to 2^MaximumClusterShift blocks, whole
    clusters to a group, a bitmap bit per cluster, and the clusters
    aligned from block 0 (the first data block is 0 there). }
  Shift := 0;
  if UsesBigAllocation(Superblock) then
  begin
    if (Superblock.LogClusterSize < Superblock.LogBlockSize) or
       (Superblock.LogClusterSize - Superblock.LogBlockSize > MaximumClusterShift) or
       (Superblock.FirstDataBlock <> 0) then
      Exit(False);
    Shift := ClusterShiftOf(Superblock);
    if (QWord(Superblock.ClustersPerGroup) shl Shift) <> Superblock.BlocksPerGroup then
      Exit(False);
  end;
  Result := (Superblock.BlocksPerGroup > 0) and ((Superblock.BlocksPerGroup shr Shift) <= BitsPerBitmap) and
    (Superblock.InodesPerGroup > 0) and (Superblock.InodesPerGroup <= BitsPerBitmap) and
    (DeviceBytes >= BlockSize) and
    ((Superblock.RevisionLevel = GoodOldRevision) or (Superblock.FirstInode >= GoodOldFirstInode));
end;

function ExtProbe(Device: PBlockDevice): Boolean;
var
  Superblock: TSuperblock;
begin
  Result := ReadSuperblock(Device, Superblock) and
    SuperblockGeometryIsValid(Superblock, BlockDeviceSizeInBytes(Device));
end;

procedure DetermineVariantName(Volume: PVolume; const Superblock: TSuperblock);
begin
  if ((Superblock.FeatureIncompatible and Ext4OnlyIncompatibleFeatures) <> 0) or
     ((Superblock.FeatureReadOnlyCompatible and Ext4OnlyReadOnlyCompatibleFeatures) <> 0) then
    CopyText(@Volume^.TypeName[0], 'ext4', FileSystemTypeNameLength)
  else if (Superblock.FeatureCompatible and CompatibleHasJournal) <> 0 then
    CopyText(@Volume^.TypeName[0], 'ext3', FileSystemTypeNameLength)
  else
    CopyText(@Volume^.TypeName[0], 'ext2', FileSystemTypeNameLength);
end;

procedure CopyVolumeName(Volume: PVolume; const Superblock: TSuperblock);
var
  Index: Integer;
begin
  Index := 0;
  while (Index < 16) and (Superblock.VolumeName[Index] <> #0) do
  begin
    Volume^.VolumeLabel[Index] := Superblock.VolumeName[Index];
    Inc(Index);
  end;
  Volume^.VolumeLabel[Index] := #0;
end;

procedure ReportReadOnlyReason(Volume: PVolume; Reason: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('ext');
  DebugWrite(@Volume^.Name[0]);
  DebugWrite(': mounting read-only: ');
  DebugWriteLine(Reason);
  DebugEndMessage;
end;

{ Decides whether this driver can write the volume without breaking it. }
procedure CheckWritability(Volume: PVolume; Ext: PExtVolume; const Superblock: TSuperblock;
  SuperblockBytes: PByte; ReplayingFastCommits: Boolean);
begin
  if Volume^.IsReadOnly then
    Exit;

  if HasIncompatibleFeature(Ext, IncompatibleNeedsRecovery) and not ReplayingFastCommits then
    ReportReadOnlyReason(Volume, 'the journal needs recovery')
  else if (Superblock.FeatureIncompatible and WriteBlockingIncompatibleFeatures and
           not IncompatibleNeedsRecovery) <> 0 then
    ReportReadOnlyReason(Volume, 'it uses features that cannot be written yet')
  else if (Superblock.FeatureReadOnlyCompatible and not WritableReadOnlyCompatibleFeatures) <> 0 then
    ReportReadOnlyReason(Volume, 'it has read-only compatible features that are not supported')
  else if HasIncompatibleFeature(Ext, IncompatibleCaseFolding) and not Ext^.FoldsCase then
    ReportReadOnlyReason(Volume, 'its file name encoding is unknown')
  else if (Superblock.LogClusterSize <> Superblock.LogBlockSize) and not UsesBigAllocation(Superblock) then
    ReportReadOnlyReason(Volume, 'its cluster size differs from its block size without bigalloc')
  else if (Ext^.ClusterRatio > 1) and ReplayingFastCommits then
    ReportReadOnlyReason(Volume, 'fast commits on bigalloc volumes are not replayed')
  else if ((Superblock.FeatureReadOnlyCompatible and ReadOnlyCompatibleQuota) <> 0) and ReplayingFastCommits then
    ReportReadOnlyReason(Volume, 'fast commits on volumes with quotas are not replayed')
  else if ((Superblock.FeatureIncompatible and IncompatibleEncryption) <> 0) and ReplayingFastCommits then
    ReportReadOnlyReason(Volume, 'fast commits on volumes with encryption are not replayed')
  else if (Superblock.State and StateHasErrors) <> 0 then
    ReportReadOnlyReason(Volume, 'it is marked as having errors')
  else if Ext^.HasMetadataChecksums and (SuperblockBytes[ChecksumTypeOffset] <> ChecksumTypeCrc32c) then
    ReportReadOnlyReason(Volume, 'unknown metadata checksum type')
  else
    Exit;
  Volume^.IsReadOnly := True;
end;

{ The per-group free counters are authoritative; the superblock copies
  are only updated lazily by some implementations. }
function SumFreeCounters(Volume: PVolume): TFileSystemStatus;
var
  Ext: PExtVolume;
  Descriptor: array[0..MaximumDescriptorSize - 1] of Byte;
  Group: LongWord;
  FreeInodes: QWord;
begin
  Ext := PExtVolume(Volume^.DriverData);
  Ext^.FreeClusterCount := 0;
  Ext^.FreeInodeCount := 0;
  FreeInodes := 0;
  Group := 0;
  while Group < Ext^.GroupCount do
  begin
    Result := ReadGroupDescriptor(Volume, Group, @Descriptor[0]);
    if Result <> StatusSuccess then
      Exit;
    Ext^.FreeClusterCount := Ext^.FreeClusterCount + DescriptorValue(Ext, @Descriptor[0],
      DescriptorOffsetFreeBlocksLow, DescriptorOffsetFreeBlocksHigh, False);
    FreeInodes := FreeInodes + DescriptorValue(Ext, @Descriptor[0],
      DescriptorOffsetFreeInodesLow, DescriptorOffsetFreeInodesHigh, False);
    Inc(Group);
  end;
  { Damaged descriptors may add up to more inodes than there are. }
  if FreeInodes > High(LongWord) then
    FreeInodes := High(LongWord);
  Ext^.FreeInodeCount := LongWord(FreeInodes);
  Result := StatusSuccess;
end;

procedure ReportJournal(Volume: PVolume; Text: PChar; Count: QWord; Tail: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('ext');
  DebugWrite(@Volume^.Name[0]);
  DebugWrite(': ');
  DebugWrite(Text);
  DebugWriteDecimal(Count);
  DebugWriteLine(Tail);
  DebugEndMessage;
end;

{ Replays the journal of a volume that needs recovery, then clears the
  mark; Replayed tells whether that happened (the volume must then be
  mounted afresh, as its metadata may have changed). Leaves the volume
  marked if it is to be mounted read-only or the journal cannot be
  replayed. }
function RecoverIfNeeded(Volume: PVolume; Ext: PExtVolume; const Superblock: TSuperblock;
  out Replayed: Boolean; out FastCommits: TFastCommitLog): TFileSystemStatus;
var
  Journal: PExtJournal;
  Reason: PChar;
  ReplayedBlocks: QWord;
begin
  Replayed := False;
  FillMemory(@FastCommits, SizeOf(FastCommits), 0);
  Result := StatusSuccess;
  if not HasIncompatibleFeature(Ext, IncompatibleNeedsRecovery) or
     ((Superblock.FeatureCompatible and CompatibleHasJournal) = 0) or Volume^.IsReadOnly then
    Exit;
  if LoadExtJournal(Volume, Superblock, Journal, Reason) <> StatusSuccess then
  begin
    ReportReadOnlyReason(Volume, Reason);
    Exit;
  end;
  if not JournalCanBeReplayed(Journal, Reason) then
  begin
    ReportReadOnlyReason(Volume, Reason);
    Volume^.IsReadOnly := True;
    FreeJournal(Journal);
    Exit;
  end;
  Result := RecoverJournal(Journal, ReplayedBlocks, FastCommits);
  FreeJournal(Journal);
  if Result <> StatusSuccess then
    Exit;
  Replayed := True;
  { The volume stays marked until its fast commits are replayed too. }
  if FastCommits.Length > 0 then
    Exit;
  if not SetNeedsRecovery(Volume, False, Ext^.HasMetadataChecksums) or
     not FlushCachedDevice(Volume^.Device) then
    Exit(StatusIoError);
  ReportJournal(Volume, 'journal recovered, ', ReplayedBlocks, ' blocks replayed');
  Replayed := True;
end;

{ Replays the fast commits of a volume mounted for that (its log's full
  commits replayed already, the volume still marked as needing
  recovery), then closes the log and clears the mark. }
function FinishFastCommitRecovery(Volume: PVolume; Ext: PExtVolume; const Superblock: TSuperblock;
  const FastCommits: TFastCommitLog): TFileSystemStatus;
var
  Journal: PExtJournal;
  Reason: PChar;
begin
  Result := ReplayFastCommits(Volume, FastCommits);
  if Result <> StatusSuccess then
    Exit;
  if not FlushCachedDevice(Volume^.Device) then
    Exit(StatusIoError);
  Result := LoadExtJournal(Volume, Superblock, Journal, Reason);
  if Result <> StatusSuccess then
    Exit;
  Result := CloseRecoveredLog(Journal, NextSequence(FastCommits.Sequence));
  FreeJournal(Journal);
  if Result <> StatusSuccess then
    Exit;
  if not SetNeedsRecovery(Volume, False, Ext^.HasMetadataChecksums) or
     not FlushCachedDevice(Volume^.Device) then
    Exit(StatusIoError);
  ReportJournal(Volume, 'fast commits replayed, ', FastCommits.Length, ' bytes of them');
end;

{ Opens the journal of a writable ext3/ext4 volume for transactions, or
  makes the volume read-only if it cannot be written. }
procedure OpenJournalForWriting(Volume: PVolume; Ext: PExtVolume; const Superblock: TSuperblock);
var
  Journal: PExtJournal;
  Reason: PChar;
begin
  if Volume^.IsReadOnly or ((Superblock.FeatureCompatible and CompatibleHasJournal) = 0) then
    Exit;
  if LoadExtJournal(Volume, Superblock, Journal, Reason) <> StatusSuccess then
  begin
    ReportReadOnlyReason(Volume, Reason);
    Volume^.IsReadOnly := True;
    Exit;
  end;
  if not JournalIsWritable(Journal, Reason) then
  begin
    ReportReadOnlyReason(Volume, Reason);
    Volume^.IsReadOnly := True;
    FreeJournal(Journal);
    Exit;
  end;
  if not PrepareJournalForWriting(Journal, Ext) then
  begin
    ReportReadOnlyReason(Volume, 'out of memory for the journal');
    Volume^.IsReadOnly := True;
    FreeJournal(Journal);
    Exit;
  end;
  Ext^.Journal := Journal;
end;

function JournalOfVolume(Volume: PVolume): PExtJournal; forward;
function FinishTransaction(Volume: PVolume; Status: TFileSystemStatus): TFileSystemStatus; forward;

{ Frees what files removed while open left behind when the volume was
  last used (it was not unmounted cleanly). }
procedure SettleOrphans(Volume: PVolume);
var
  Count: LongWord;
  Status: TFileSystemStatus;
  Reason: PChar;
begin
  if (OpenOrphanFile(Volume, Reason) <> StatusSuccess) and (Reason <> nil) then
  begin
    DebugBeginMessage;
    DebugWriteTag('ext');
    DebugWrite(@Volume^.Name[0]);
    DebugWrite(': ');
    DebugWrite(Reason);
    DebugWriteLine(', orphans go on the classic list');
    DebugEndMessage;
  end;
  BeginTransaction(JournalOfVolume(Volume));
  Status := FinishTransaction(Volume, ProcessOrphans(Volume, Count));
  if (Count > 0) or (Status <> StatusSuccess) then
  begin
    DebugBeginMessage;
    DebugWriteTag('ext');
    DebugWrite(@Volume^.Name[0]);
    DebugWrite(': ');
    DebugWriteDecimal(Count);
    DebugWrite(' orphaned inodes freed');
    if Status <> StatusSuccess then
    begin
      DebugWrite(', then ');
      DebugWrite(FileSystemStatusText(Status));
    end;
    DebugWriteLine('');
    DebugEndMessage;
  end;
end;

function LatestOf(First, Second: LongWord): LongWord;
begin
  if First > Second then
    Result := First
  else
    Result := Second;
end;

{ Mounts Volume; FastCommits, if not nil, are fast commits to replay
  first (the log's full commits are replayed already). }
function MountVolume(Volume: PVolume; FastCommits: PFastCommitLog): TFileSystemStatus;
var
  PendingFastCommits: TFastCommitLog;
  Superblock: TSuperblock;
  SuperblockBytes: array[0..SuperblockSize - 1] of Byte;
  Ext: PExtVolume;
  Root: PExtNode;
  UnsupportedFeatures: LongWord;
  Replayed: Boolean;
  GroupCount: QWord;
begin
  if not CachedRead(Volume^.Device, SuperblockOffset, SuperblockSize, @SuperblockBytes[0]) then
    Exit(StatusIoError);
  Superblock := PSuperblock(@SuperblockBytes[0])^;
  if Superblock.Magic <> ExtMagic then
    Exit(StatusCorrupted);
  { With metadata checksums a damaged superblock is refused, as Linux
    does. }
  if not SuperblockChecksumIsValid(@SuperblockBytes[0]) then
    Exit(StatusCorrupted);

  if Superblock.RevisionLevel = GoodOldRevision then
  begin
    Superblock.InodeSize := GoodOldInodeSize;
    Superblock.FirstInode := GoodOldFirstInode;
    Superblock.FeatureIncompatible := 0;
    Superblock.FeatureReadOnlyCompatible := 0;
    Superblock.FeatureCompatible := 0;
  end;

  { Everything below divides by, shifts by or sizes buffers from these. }
  if not SuperblockGeometryIsValid(Superblock, BlockDeviceSizeInBytes(Volume^.Device)) then
    Exit(StatusCorrupted);

  UnsupportedFeatures := Superblock.FeatureIncompatible and not ReadableIncompatibleFeatures;
  if UnsupportedFeatures <> 0 then
  begin
    DebugBeginMessage;
    DebugWriteTag('ext');
    DebugWrite(@Volume^.Name[0]);
    DebugWrite(': unsupported incompatible features 0x');
    DebugWriteHex(UnsupportedFeatures, 1);
    DebugWriteLine('');
    DebugEndMessage;
    Exit(StatusUnsupported);
  end;

  Ext := PExtVolume(AllocateZeroedKernelMemory(SizeOf(TExtVolume)));
  if Ext = nil then
    Exit(StatusOutOfMemory);

  Ext^.BlockSize := QWord(1024) shl Superblock.LogBlockSize;
  Ext^.InodeSize := Superblock.InodeSize;
  Ext^.InodesPerGroup := Superblock.InodesPerGroup;
  Ext^.BlocksPerGroup := Superblock.BlocksPerGroup;
  Ext^.ClusterShift := ClusterShiftOf(Superblock);
  Ext^.ClusterRatio := LongWord(1) shl Ext^.ClusterShift;
  Ext^.ClustersPerGroup := Superblock.BlocksPerGroup shr Ext^.ClusterShift;
  Ext^.FirstDataBlock := Superblock.FirstDataBlock;
  Ext^.FeatureCompatible := Superblock.FeatureCompatible;
  Ext^.FeatureIncompatible := Superblock.FeatureIncompatible;
  Ext^.FeatureReadOnlyCompatible := Superblock.FeatureReadOnlyCompatible;
  Ext^.FirstMetaBlockGroup := Superblock.FirstMetaBlockGroup;
  Ext^.FirstNonReservedInode := Superblock.FirstInode;
  Ext^.WantExtraInodeSize := Superblock.WantExtraInodeSize;
  Ext^.EarliestDeletionTime := LatestOf(Superblock.InodesCount,
    LatestOf(Superblock.WriteTime, Superblock.MakeFileSystemTime));
  CopyMemory(@Ext^.Uuid[0], @Superblock.Uuid[0], 16);
  CopyMemory(@Ext^.HashSeed[0], @Superblock.HashSeed[0], SizeOf(Ext^.HashSeed));
  Ext^.DefaultHashVersion := Superblock.DefaultHashVersion;
  Ext^.HashIsUnsigned := (PLongWord(@SuperblockBytes[SuperblockFlagsOffset])^ and SuperblockFlagUnsignedHash) <> 0;
  if HasIncompatibleFeature(Ext, IncompatibleCaseFolding) and
     (PWord(@SuperblockBytes[SuperblockEncodingOffset])^ = EncodingUtf8Version12) then
  begin
    Ext^.FoldsCase := True;
    Ext^.FoldingIsStrict := (PWord(@SuperblockBytes[SuperblockEncodingFlagsOffset])^ and EncodingFlagStrict) <> 0;
  end;
  Ext^.HasMetadataChecksums :=
    (Superblock.FeatureReadOnlyCompatible and ReadOnlyCompatibleMetadataChecksum) <> 0;
  Ext^.HasGroupDescriptorChecksums :=
    (Superblock.FeatureReadOnlyCompatible and ReadOnlyCompatibleGroupDescriptorChecksum) <> 0;
  if HasIncompatibleFeature(Ext, IncompatibleChecksumSeed) then
    Ext^.ChecksumSeed := PLongWord(@SuperblockBytes[SuperblockChecksumSeedOffset])^
  else
    Ext^.ChecksumSeed := Crc32cUpdate(Crc32InitialValue, @Superblock.Uuid[0], 16);

  Ext^.BlockCount := Superblock.BlocksCountLow;
  if HasIncompatibleFeature(Ext, Incompatible64Bit) then
    Ext^.BlockCount := Ext^.BlockCount or (QWord(Superblock.BlocksCountHigh) shl 32);

  if HasIncompatibleFeature(Ext, Incompatible64Bit) and (Superblock.DescriptorSize >= 64) then
    Ext^.DescriptorSize := Superblock.DescriptorSize
  else
    Ext^.DescriptorSize := 32;
  if Ext^.DescriptorSize > MaximumDescriptorSize then
    Ext^.DescriptorSize := MaximumDescriptorSize;
  Ext^.DescriptorsPerBlock := LongWord(Ext^.BlockSize div Ext^.DescriptorSize);

  if (Ext^.InodeSize < GoodOldInodeSize) or (Ext^.InodeSize > MaximumInodeSize) or
     (Ext^.InodeSize > Ext^.BlockSize) or (Ext^.BlockCount <= Ext^.FirstDataBlock) or
     (Ext^.BlockCount > BlockDeviceSizeInBytes(Volume^.Device) div Ext^.BlockSize) then
  begin
    FreeKernelMemory(Ext);
    Exit(StatusCorrupted);
  end;
  GroupCount := (Ext^.BlockCount - Ext^.FirstDataBlock + Ext^.BlocksPerGroup - 1) div Ext^.BlocksPerGroup;
  { Inode numbers are 32 bits, and every inode the superblock counts must
    have a group (the orphan list and allocation trust that count). }
  if (GroupCount > High(LongWord)) or (GroupCount * Ext^.InodesPerGroup > High(LongWord)) or
     (QWord(Superblock.InodesCount) > GroupCount * Ext^.InodesPerGroup) then
  begin
    FreeKernelMemory(Ext);
    Exit(StatusCorrupted);
  end;
  Ext^.GroupCount := LongWord(GroupCount);

  Volume^.DriverData := Ext;
  Volume^.TotalBytes := Ext^.BlockCount * Ext^.BlockSize;

  if FastCommits = nil then
  begin
    Result := RecoverIfNeeded(Volume, Ext, Superblock, Replayed, PendingFastCommits);
    if (Result <> StatusSuccess) or Replayed then
    begin
      FreeKernelMemory(Ext);
      Volume^.DriverData := nil;
      if Result <> StatusSuccess then
        Exit;
      { Everything may have changed, the superblock included. }
      if PendingFastCommits.Length = 0 then
        Exit(MountVolume(Volume, nil));
      Result := MountVolume(Volume, @PendingFastCommits);
      FreeFastCommitLog(PendingFastCommits);
      Exit;
    end;
  end;

  DetermineVariantName(Volume, Superblock);
  CopyVolumeName(Volume, Superblock);
  CheckWritability(Volume, Ext, Superblock, @SuperblockBytes[0], FastCommits <> nil);

  { Allocation needs the free counters, and so does reporting free space;
    only writing depends on them being readable. A damaged descriptor
    (its checksum wrong) leaves the volume readable where it is not. }
  Result := SumFreeCounters(Volume);
  if (Result = StatusCorrupted) and not Volume^.IsReadOnly then
  begin
    ReportReadOnlyReason(Volume, 'a group descriptor is damaged');
    Volume^.IsReadOnly := True;
  end;
  if Volume^.IsReadOnly then
    Result := StatusSuccess;
  { Fast commits are replayed on a volume that can be written (without
    its journal), which is then mounted afresh. On one that cannot, they
    stay in the journal. }
  if (FastCommits <> nil) and (Result = StatusSuccess) then
  begin
    if Volume^.IsReadOnly then
      ReportReadOnlyReason(Volume, 'the journal holds fast commits that are not replayed')
    else
    begin
      Result := FinishFastCommitRecovery(Volume, Ext, Superblock, FastCommits^);
      FreeKernelMemory(Ext);
      Volume^.DriverData := nil;
      if Result <> StatusSuccess then
        Exit;
      Exit(MountVolume(Volume, nil));
    end;
  end;
  OpenJournalForWriting(Volume, Ext, Superblock);
  if (Result = StatusSuccess) and not Volume^.IsReadOnly and (OpenQuotas(Volume) <> StatusSuccess) then
  begin
    ReportReadOnlyReason(Volume, 'its quota files cannot be used');
    Volume^.IsReadOnly := True;
  end;
  if Result = StatusSuccess then
    Result := LoadNode(Volume, RootInodeNumber, Root);
  if (Result = StatusSuccess) and (Root^.Common.Information.Kind <> NodeKindDirectory) then
  begin
    FreeKernelMemory(Root);
    Result := StatusCorrupted;
  end;
  if Result <> StatusSuccess then
  begin
    CloseQuotas(Volume);
    FreeJournal(Ext^.Journal);
    FreeKernelMemory(Ext);
    Volume^.DriverData := nil;
    Exit;
  end;

  Volume^.RootNode := @Root^.Common;
  if not Volume^.IsReadOnly then
    SettleOrphans(Volume);
end;

function ExtMount(Volume: PVolume): TFileSystemStatus;
begin
  { The key store is ready before an encrypted folder can be reached
    (the first mount comes at boot, before any other thread uses it). }
  InitializeEncryptionKeys;
  Result := MountVolume(Volume, nil);
  if Result = StatusSuccess then
    WatchJournal(PExtVolume(Volume^.DriverData)^.Journal);
end;

procedure ExtUnmount(Volume: PVolume);
var
  Ext: PExtVolume;
begin
  Ext := PExtVolume(Volume^.DriverData);
  if Ext <> nil then
  begin
    UnwatchJournal(Ext^.Journal);
    MarkJournalClean(Ext^.Journal);
    FreeJournal(Ext^.Journal);
    CloseOrphanFile(Volume);
    CloseQuotas(Volume);
  end;
  FreeKernelMemory(Volume^.RootNode);
  FreeKernelMemory(Volume^.DriverData);
  Volume^.RootNode := nil;
  Volume^.DriverData := nil;
end;

{ --- Remounting writable ------------------------------------------------ }

{ The node whose cache link Entry is (TNode.CacheLink). }
function NodeOfCacheLink(Entry: PListEntry): PExtNode;
begin
  Result := PExtNode(PByte(Entry) - PtrUInt(@PNode(nil)^.CacheLink));
end;

procedure RereadNode(Volume: PVolume; Node: PExtNode);
begin
  if ReadInodeBytes(Volume, Node^.InodeNumber, @Node^.InodeBytes[0]) = StatusSuccess then
  begin
    Node^.HasCachedExtent := False;
    RefreshNodeInformation(Node);
  end;
end;

{ Reads the inodes of the root and the nodes in use again: a journal
  replayed under them may have changed them. Volume lock held. }
procedure RereadNodesInUse(Volume: PVolume);
var
  Entry: PListEntry;
  Node: PExtNode;
begin
  RereadNode(Volume, PExtNode(Volume^.RootNode));
  Entry := Volume^.NodeCache.Next;
  while Entry <> @Volume^.NodeCache do
  begin
    Node := NodeOfCacheLink(Entry);
    if PNode(Node) <> Volume^.RootNode then
      RereadNode(Volume, Node);
    Entry := Entry^.Next;
  end;
end;

{ Reads the superblock for a remount; False if it is no longer an ext
  superblock or its checksum is wrong. }
function ReadSuperblockForRemount(Volume: PVolume; out Superblock: TSuperblock; Bytes: PByte): Boolean;
begin
  Result := CachedRead(Volume^.Device, SuperblockOffset, SuperblockSize, Bytes) and
    (PSuperblock(Bytes)^.Magic = ExtMagic) and SuperblockChecksumIsValid(Bytes);
  if not Result then
    Exit;
  Superblock := PSuperblock(Bytes)^;
  if Superblock.RevisionLevel = GoodOldRevision then
  begin
    Superblock.InodeSize := GoodOldInodeSize;
    Superblock.FirstInode := GoodOldFirstInode;
    Superblock.FeatureIncompatible := 0;
    Superblock.FeatureReadOnlyCompatible := 0;
    Superblock.FeatureCompatible := 0;
  end;
end;

{ Replays the journal of a volume mounted read-only while it needed
  recovery (its fast commits too), then reads the superblock and the
  nodes in use again. Volume^.IsReadOnly is False meanwhile. }
function RecoverForRemount(Volume: PVolume; Ext: PExtVolume; var Superblock: TSuperblock;
  SuperblockBytes: PByte): TFileSystemStatus;
var
  Replayed: Boolean;
  FastCommits: TFastCommitLog;
begin
  Result := RecoverIfNeeded(Volume, Ext, Superblock, Replayed, FastCommits);
  if (Result = StatusSuccess) and Replayed and (FastCommits.Length > 0) then
    Result := FinishFastCommitRecovery(Volume, Ext, Superblock, FastCommits);
  if Replayed then
    FreeFastCommitLog(FastCommits);
  if Result <> StatusSuccess then
    Exit;
  if not Replayed then
    Exit(StatusReadOnly); { the journal could not be replayed (reported) }
  if not ReadSuperblockForRemount(Volume, Superblock, SuperblockBytes) then
    Exit(StatusCorrupted);
  Ext^.FeatureCompatible := Superblock.FeatureCompatible;
  Ext^.FeatureIncompatible := Superblock.FeatureIncompatible;
  Ext^.FeatureReadOnlyCompatible := Superblock.FeatureReadOnlyCompatible;
  RereadNodesInUse(Volume);
end;

{ TFileSystemDriver.PrepareForWriting: a volume mounted read-only on
  request becomes writable. The first time in a mount, what mounting
  writable would have done is done now: the journal replayed if it
  needs it, the checks of CheckWritability, the free counters summed,
  the journal opened for transactions, the quota files opened and the
  orphans freed. Volume
  lock held; IsReadOnly is still True on entry and stays so on failure. }
function ExtPrepareForWriting(Volume: PVolume): TFileSystemStatus;
var
  Ext: PExtVolume;
  Superblock: TSuperblock;
  SuperblockBytes: array[0..SuperblockSize - 1] of Byte;
begin
  Ext := PExtVolume(Volume^.DriverData);
  if Volume^.HasBeenWritable then
  begin
    { Its journal is open (or it has none), its orphans are its own. }
    if (Ext^.Journal <> nil) and Ext^.Journal^.Halted then
      Exit(StatusReadOnly);
    Exit(StatusSuccess);
  end;
  if not ReadSuperblockForRemount(Volume, Superblock, @SuperblockBytes[0]) then
    Exit(StatusCorrupted);
  Volume^.IsReadOnly := False;
  Result := StatusSuccess;
  if HasIncompatibleFeature(Ext, IncompatibleNeedsRecovery) then
    Result := RecoverForRemount(Volume, Ext, Superblock, @SuperblockBytes[0]);
  if Result = StatusSuccess then
  begin
    CheckWritability(Volume, Ext, Superblock, @SuperblockBytes[0], False);
    if Volume^.IsReadOnly then
      Result := StatusReadOnly;
  end;
  if Result = StatusSuccess then
    Result := SumFreeCounters(Volume);
  if Result = StatusSuccess then
  begin
    OpenJournalForWriting(Volume, Ext, Superblock);
    if Volume^.IsReadOnly then
      Result := StatusReadOnly;
  end;
  { The quota files are kept up to date only on a writable mount. }
  if (Result = StatusSuccess) and (OpenQuotas(Volume) <> StatusSuccess) then
  begin
    ReportReadOnlyReason(Volume, 'its quota files cannot be used');
    Result := StatusReadOnly;
  end;
  if Result <> StatusSuccess then
  begin
    Volume^.IsReadOnly := True;
    Exit;
  end;
  SettleOrphans(Volume);
  WatchJournal(Ext^.Journal);
end;

{ --- Transactions -------------------------------------------------------- }

{ Every call that changes the volume joins the running transaction. }

function JournalOfVolume(Volume: PVolume): PExtJournal;
begin
  Result := PExtVolume(Volume^.DriverData)^.Journal;
end;

{ Ends the part in the running transaction of a call that ended with
  Status (committing it if it is due). What the call changed goes with
  the transaction even if it failed part way, as it was written in
  place before there was a journal. }
function FinishTransaction(Volume: PVolume; Status: TFileSystemStatus): TFileSystemStatus;
var
  CommitStatus: TFileSystemStatus;
begin
  { The superblock's free counters go with the transaction that changed
    them, so that the committed state is consistent as a whole (without
    a journal they are written when the volume is synced). }
  if JournalOfVolume(Volume) <> nil then
    SyncSuperblock(Volume);
  CommitStatus := EndTransaction(JournalOfVolume(Volume));
  if (JournalOfVolume(Volume) <> nil) and JournalOfVolume(Volume)^.Halted then
    Volume^.IsReadOnly := True;
  if (Status = StatusSuccess) and (CommitStatus <> StatusSuccess) then
    Result := CommitStatus
  else
    Result := Status;
end;

function JournaledCreateNode(Directory: PNode; Name: PChar; Kind: TNodeKind; LinkTarget: PChar;
  out Created: PNode): TFileSystemStatus;
begin
  BeginTransaction(JournalOfVolume(Directory^.Volume));
  Result := FinishTransaction(Directory^.Volume, ExtCreateNode(Directory, Name, Kind, LinkTarget, Created));
end;

function JournaledWriteFile(Node: PNode; Offset: QWord; Buffer: Pointer; ByteCount: QWord;
  out BytesWritten: QWord): TFileSystemStatus;
begin
  BeginTransaction(JournalOfVolume(Node^.Volume));
  Result := FinishTransaction(Node^.Volume, ExtWriteFile(Node, Offset, Buffer, ByteCount, BytesWritten));
end;

function JournaledSetFileSize(Node: PNode; NewSize: QWord): TFileSystemStatus;
begin
  BeginTransaction(JournalOfVolume(Node^.Volume));
  Result := FinishTransaction(Node^.Volume, ExtSetFileSize(Node, NewSize));
end;

function JournaledRemoveNode(Directory: PNode; Name: PChar; Node: PNode): TFileSystemStatus;
begin
  BeginTransaction(JournalOfVolume(Directory^.Volume));
  Result := FinishTransaction(Directory^.Volume, ExtRemoveNode(Directory, Name, Node));
end;

function JournaledRenameNode(SourceDirectory: PNode; SourceName: PChar; Node: PNode;
  TargetDirectory: PNode; TargetName: PChar): TFileSystemStatus;
begin
  BeginTransaction(JournalOfVolume(SourceDirectory^.Volume));
  Result := FinishTransaction(SourceDirectory^.Volume,
    ExtRenameNode(SourceDirectory, SourceName, Node, TargetDirectory, TargetName));
end;

function JournaledSetEncryptionPolicy(Node: PNode; const Policy: TEncryptionPolicy): TFileSystemStatus;
begin
  BeginTransaction(JournalOfVolume(Node^.Volume));
  Result := FinishTransaction(Node^.Volume, ExtSetEncryptionPolicy(Node, Policy));
end;

function JournaledSetAttributes(Node: PNode; const Changes: TAttributeChanges): TFileSystemStatus;
begin
  BeginTransaction(JournalOfVolume(Node^.Volume));
  Result := FinishTransaction(Node^.Volume, ExtSetAttributes(Node, Changes));
end;

function JournaledCreateHardLink(Directory: PNode; Name: PChar; Node: PNode): TFileSystemStatus;
begin
  BeginTransaction(JournalOfVolume(Directory^.Volume));
  Result := FinishTransaction(Directory^.Volume, ExtCreateHardLink(Directory, Name, Node));
end;

{ Syncing also empties the journal: afterwards the volume needs no
  recovery until it is changed again. }
function JournaledSync(Volume: PVolume): TFileSystemStatus;
begin
  BeginTransaction(JournalOfVolume(Volume));
  Result := FinishTransaction(Volume, ExtSync(Volume));
  if Result = StatusSuccess then
    Result := MarkJournalClean(JournalOfVolume(Volume));
end;

{ fsync and fdatasync: a file whose inode the running transaction holds
  (created, written, resized, renamed, ... since the last commit) needs
  that transaction committed; its commit writes the whole cache of the
  device out and flushes it. }
function JournaledSyncNode(Node: PNode; DataOnly: Boolean; out DeviceFlushed: Boolean): TFileSystemStatus;
var
  Journal: PExtJournal;
  Offset: QWord;
begin
  DeviceFlushed := False;
  Journal := JournalOfVolume(Node^.Volume);
  if (Journal = nil) or Journal^.Halted then
    Exit(StatusSuccess);
  Result := InodeOffset(Node^.Volume, PExtNode(Node)^.InodeNumber, Offset);
  if (Result <> StatusSuccess) or
     not TransactionHoldsBlock(Journal, Offset div PExtVolume(Node^.Volume^.DriverData)^.BlockSize) then
    Exit;
  Result := CommitRunningTransaction(Journal);
  if Journal^.Halted then
    Node^.Volume^.IsReadOnly := True;
  DeviceFlushed := Result = StatusSuccess;
end;

function JournaledRemoveOpenNode(Directory: PNode; Name: PChar; Node: PNode): TFileSystemStatus;
begin
  BeginTransaction(JournalOfVolume(Directory^.Volume));
  Result := FinishTransaction(Directory^.Volume, ExtRemoveOpenNode(Directory, Name, Node));
end;

function JournaledFinishRemoval(Node: PNode): TFileSystemStatus;
begin
  BeginTransaction(JournalOfVolume(Node^.Volume));
  Result := FinishTransaction(Node^.Volume, ExtFinishRemoval(Node));
end;

procedure BeginExtAtomicChange(Volume: PVolume);
begin
  BeginTransaction(JournalOfVolume(Volume));
end;

function EndExtAtomicChange(Volume: PVolume): TFileSystemStatus;
begin
  Result := FinishTransaction(Volume, StatusSuccess);
end;

function SimulateCrashAfterNextCommit(Volume: PVolume): Boolean;
var
  Journal: PExtJournal;
begin
  Result := False;
  if (Volume^.Driver <> @Driver) or (Volume^.DriverData = nil) then
    Exit;
  Journal := JournalOfVolume(Volume);
  if Journal = nil then
    Exit;
  { What runs already is committed (and checkpointed) first, so that
    the crash takes only the changes made from now on. }
  AcquireMutex(Volume^.Lock);
  Result := CommitRunningTransaction(Journal) = StatusSuccess;
  if Result then
    Journal^.StopBeforeCheckpoint := True;
  ReleaseMutex(Volume^.Lock);
end;

function ExtFileSystemDriver: PFileSystemDriver;
begin
  InitializeCommitTimer;
  Driver.Name := 'ext2/3/4';
  Driver.Probe := @ExtProbe;
  Driver.Mount := @ExtMount;
  Driver.Unmount := @ExtUnmount;
  Driver.PrepareForWriting := @ExtPrepareForWriting;
  Driver.Lookup := @ExtLookup;
  Driver.ReadDirectory := @ExtReadDirectory;
  Driver.ReadFile := @ExtReadFile;
  Driver.ReadSymbolicLink := @ExtReadSymbolicLink;
  Driver.ReleaseNode := @ExtReleaseNode;
  Driver.CreateNode := @JournaledCreateNode;
  Driver.WriteFile := @JournaledWriteFile;
  Driver.SetFileSize := @JournaledSetFileSize;
  Driver.RemoveNode := @JournaledRemoveNode;
  Driver.RenameNode := @JournaledRenameNode;
  Driver.Sync := @JournaledSync;
  Driver.SyncNode := @JournaledSyncNode;
  Driver.TrimFreeSpace := @TrimFreeBlocks;
  Driver.SetAttributes := @JournaledSetAttributes;
  Driver.CreateHardLink := @JournaledCreateHardLink;
  Driver.GetFreeSpace := @ExtGetFreeSpace;
  Driver.RemoveOpenNode := @JournaledRemoveOpenNode;
  Driver.FinishRemoval := @JournaledFinishRemoval;
  Driver.BeginAtomicChange := @BeginExtAtomicChange;
  Driver.EndAtomicChange := @EndExtAtomicChange;
  Driver.SetEncryptionPolicy := @JournaledSetEncryptionPolicy;
  Driver.GetEncryptionPolicy := @ExtGetEncryptionPolicy;
  Result := @Driver;
end;

end.
