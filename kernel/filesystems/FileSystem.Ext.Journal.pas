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
  Finding and checking the journal of an ext3/ext4 volume when it is
  mounted (see FileSystem.Ext.Transactions for how it is written and
  FileSystem.Ext.JournalRecovery for how it is replayed).

  The journal is the file of inode 8 (the superblock names it). Where its
  blocks are on the disk is worked out once, as runs of consecutive
  blocks, so that the log can be written without going through the
  inode's block map again.

  A journal on its own device (the superblock names no inode, but the
  journal's UUID) is looked for among the block devices: one holding an
  ext superblock with the journal device feature and that UUID, the same
  block size, and a journal superblock (in the block after the ext
  superblock) whose one user is this volume. Its blocks are numbered as
  the device's. Without it the volume stays read-only (and is not
  replayed).

  Writing a journal also needs its format to be one this driver writes:
  a version 2 superblock (any checksum version; a journal with fast
  commits gets only full commits, its fast commit area left). The revoke
  feature is switched on (recovery then honours the revoke records this
  driver writes), and so are 64-bit block numbers on 64-bit volumes, as
  Linux does.
}
unit FileSystem.Ext.Journal;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types,
  FileSystem.Ext.Structures,
  FileSystem.Ext.Volume,
  FileSystem.Ext.JournalLog,
  FileSystem.Ext.RunningTransaction;

{ Loads the journal the volume's Superblock names: its blocks,
  superblock and format. Reason explains a failure (a journal that
  cannot even be replayed, or is not there). }
function LoadExtJournal(Volume: PVolume; const Superblock: TSuperblock; out Journal: PExtJournal;
  out Reason: PChar): TFileSystemStatus;
{ False for a journal whose device cannot be written (its log is then
  left alone); Reason explains why. }
function JournalCanBeReplayed(Journal: PExtJournal; out Reason: PChar): Boolean;
{ True if this driver can write transactions to Journal; Reason explains
  why not. }
function JournalIsWritable(Journal: PExtJournal; out Reason: PChar): Boolean;
{ Makes a loaded journal ready for transactions. }
function PrepareJournalForWriting(Journal: PExtJournal; Ext: PExtVolume): Boolean;

implementation

uses
  Runtime.Memory,
  Runtime.Checksums,
  Memory.KernelHeap,
  Io.BlockDevice,
  Io.BlockCache,
  FileSystem.Ext.Blocks,
  FileSystem.Ext.FastCommit,
  FileSystem.Ext.JournalFormat;

{ Works out the runs of the journal file's first BlockCount blocks. }
function MapJournalFile(Journal: PExtJournal; Node: PExtNode; BlockCount: QWord): TFileSystemStatus;
var
  Logical: QWord;
  Physical: QWord;
  Capacity: LongWord;
  Grown: PJournalRun;
  Last: PJournalRun;
begin
  Capacity := 0;
  Logical := 0;
  while Logical < BlockCount do
  begin
    Result := MapLogicalBlock(Node, LongWord(Logical), Physical);
    if Result <> StatusSuccess then
      Exit;
    if Physical = 0 then
      Exit(StatusCorrupted);
    Last := nil;
    if Journal^.RunCount > 0 then
      Last := @Journal^.Runs[Journal^.RunCount - 1];
    if (Last <> nil) and (Last^.PhysicalStart + Last^.Count = Physical) then
      Inc(Last^.Count)
    else
    begin
      if Journal^.RunCount = Capacity then
      begin
        Grown := PJournalRun(AllocateKernelMemory((Capacity * 2 + 8) * SizeOf(TJournalRun)));
        if Grown = nil then
          Exit(StatusOutOfMemory);
        if Journal^.RunCount > 0 then
          CopyMemory(Grown, Journal^.Runs, Journal^.RunCount * SizeOf(TJournalRun));
        FreeKernelMemory(Journal^.Runs);
        Journal^.Runs := Grown;
        Capacity := Capacity * 2 + 8;
      end;
      Journal^.Runs[Journal^.RunCount].LogicalStart := Logical;
      Journal^.Runs[Journal^.RunCount].PhysicalStart := Physical;
      Journal^.Runs[Journal^.RunCount].Count := 1;
      Inc(Journal^.RunCount);
    end;
    Inc(Logical);
  end;
  Result := StatusSuccess;
end;

const
  { Far larger than any journal mke2fs makes (at most a few hundred
    thousand blocks); a damaged length beyond it would have the mount map
    and scan billions of blocks. }
  MaximumJournalBlocks = 16 * 1024 * 1024;

function ReadJournalFormat(Journal: PExtJournal; Ext: PExtVolume; FileBlocks: QWord;
  out Reason: PChar): TFileSystemStatus;
var
  Superblock: PByte;
  BlockType: LongWord;
  FastCommitBlocks: LongWord;
begin
  Superblock := @Journal^.Superblock[0];
  Result := StatusCorrupted;
  BlockType := ReadBigEndian32(Superblock + JournalHeaderBlockType);
  if (ReadBigEndian32(Superblock + JournalHeaderMagic) <> JournalMagic) or
     ((BlockType <> JournalBlockSuperblockVersion1) and (BlockType <> JournalBlockSuperblockVersion2)) then
  begin
    Reason := 'the journal superblock is damaged';
    Exit;
  end;
  Journal^.Format.BlockSize := ReadBigEndian32(Superblock + JournalSuperblockBlockSize);
  Journal^.TotalBlocks := ReadBigEndian32(Superblock + JournalSuperblockMaximumLength);
  Journal^.FirstLogBlock := ReadBigEndian32(Superblock + JournalSuperblockFirst);
  if (Journal^.Format.BlockSize <> Ext^.BlockSize) or (Journal^.TotalBlocks > FileBlocks) or
     (Journal^.TotalBlocks > MaximumJournalBlocks) or
     (Journal^.FirstLogBlock <= Journal^.SuperblockBlock) or (Journal^.FirstLogBlock >= Journal^.TotalBlocks) then
  begin
    Reason := 'the journal superblock does not fit the journal';
    Exit;
  end;
  if BlockType = JournalBlockSuperblockVersion2 then
  begin
    Journal^.Format.Compatible := ReadBigEndian32(Superblock + JournalSuperblockCompatible);
    Journal^.Format.Incompatible := ReadBigEndian32(Superblock + JournalSuperblockIncompatible);
  end;
  if (Journal^.Format.Incompatible and not JournalReadableIncompatible) <> 0 then
  begin
    Reason := 'the journal uses features that cannot be replayed';
    Exit(StatusUnsupported);
  end;
  { The fast commit area at the end, the log before it. }
  Journal^.LogLimit := Journal^.TotalBlocks;
  if HasFastCommits(Journal^.Format) then
  begin
    FastCommitBlocks := ReadBigEndian32(Superblock + JournalSuperblockFastCommitBlocks);
    if FastCommitBlocks = 0 then
      FastCommitBlocks := DefaultFastCommitBlocks;
    if FastCommitBlocks >= Journal^.TotalBlocks - Journal^.FirstLogBlock then
    begin
      Reason := 'the journal superblock does not fit the journal';
      Exit;
    end;
    Journal^.LogLimit := Journal^.TotalBlocks - FastCommitBlocks;
  end;
  CopyMemory(@Journal^.Format.Uuid[0], Superblock + JournalSuperblockUuid, JournalUuidSize);
  Journal^.Format.ChecksumSeed := Crc32cUpdate(Crc32InitialValue, @Journal^.Format.Uuid[0], JournalUuidSize);
  if HasBlockChecksums(Journal^.Format) and
     ((Superblock[JournalSuperblockChecksumType] <> JournalChecksumTypeCrc32c) or
      (ReadBigEndian32(Superblock + JournalSuperblockChecksum) <> JournalSuperblockChecksumOf(Superblock))) then
  begin
    Reason := 'the journal superblock checksum is wrong';
    Exit;
  end;
  Journal^.Sequence := ReadBigEndian32(Superblock + JournalSuperblockSequence);
  Result := StatusSuccess;
end;

function NewJournal(Volume: PVolume; Ext: PExtVolume): PExtJournal;
begin
  Result := PExtJournal(AllocateZeroedKernelMemory(SizeOf(TExtJournal)));
  if Result = nil then
    Exit;
  Result^.Volume := Volume;
  Result^.VolumeHasMetadataChecksums := Ext^.HasMetadataChecksums;
end;

{ --- A journal device ---------------------------------------------------- }

const
  ExtSuperblockMagicOffset = $38;
  ExtSuperblockLogBlockSizeOffset = $18;
  ExtSuperblockIncompatibleOffset = $60;
  ExtSuperblockUuidOffset = $68;
  ExtMagicValue = $EF53;

function UuidsAreEqual(Left, Right: PByte): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to 15 do
    if Left[Index] <> Right[Index] then
      Exit(False);
  Result := True;
end;

{ Whether Device holds the journal device with this UUID and block size. }
function IsJournalDevice(Device: PBlockDevice; Uuid: PByte; BlockSize: QWord): Boolean;
var
  ExtSuperblock: array[0..SuperblockSize - 1] of Byte;
  LogBlockSize: LongWord;
begin
  Result := False;
  if BlockDeviceSizeInBytes(Device) < 2 * SuperblockOffset + SuperblockSize then
    Exit;
  if not CachedRead(Device, SuperblockOffset, SuperblockSize, @ExtSuperblock[0]) then
    Exit;
  LogBlockSize := PLongWord(@ExtSuperblock[ExtSuperblockLogBlockSizeOffset])^;
  Result := (PWord(@ExtSuperblock[ExtSuperblockMagicOffset])^ = ExtMagicValue) and
    ((PLongWord(@ExtSuperblock[ExtSuperblockIncompatibleOffset])^ and IncompatibleJournalDevice) <> 0) and
    (LogBlockSize < 7) and ((QWord(1024) shl LogBlockSize) = BlockSize) and
    UuidsAreEqual(@ExtSuperblock[ExtSuperblockUuidOffset], Uuid);
end;

function FindJournalDevice(Volume: PVolume; Uuid: PByte; BlockSize: QWord): PBlockDevice;
var
  Index: Integer;
  Device: PBlockDevice;
begin
  for Index := 0 to BlockDeviceCount - 1 do
  begin
    Device := BlockDeviceAt(Index);
    if (Device <> nil) and (Device <> Volume^.Device) and not BlockDeviceIsRemoved(Device) and
       IsJournalDevice(Device, Uuid, BlockSize) then
      Exit(Device);
  end;
  Result := nil;
end;

{ The journal superblock names this volume as its only user. }
function VolumeIsOnlyUser(Journal: PExtJournal; Ext: PExtVolume): Boolean;
begin
  Result := (ReadBigEndian32(@Journal^.Superblock[JournalSuperblockUserCount]) = 1) and
    UuidsAreEqual(@Journal^.Superblock[JournalSuperblockUsers], @Ext^.Uuid[0]);
end;

function LoadJournalDevice(Volume: PVolume; Ext: PExtVolume; const Superblock: TSuperblock;
  out Journal: PExtJournal; out Reason: PChar): TFileSystemStatus;
var
  Device: PBlockDevice;
  DeviceBlocks: QWord;
begin
  Journal := nil;
  Device := FindJournalDevice(Volume, @Superblock.JournalUuid[0], Ext^.BlockSize);
  if Device = nil then
  begin
    Reason := 'its journal device is not present';
    Exit(StatusUnsupported);
  end;
  Journal := NewJournal(Volume, Ext);
  if Journal = nil then
    Exit(StatusOutOfMemory);
  Journal^.Runs := PJournalRun(AllocateZeroedKernelMemory(SizeOf(TJournalRun)));
  if Journal^.Runs = nil then
  begin
    FreeJournal(Journal);
    Journal := nil;
    Exit(StatusOutOfMemory);
  end;
  Journal^.Device := Device;
  Journal^.SuperblockBlock := SuperblockOffset div Ext^.BlockSize + 1;
  DeviceBlocks := BlockDeviceSizeInBytes(Device) div Ext^.BlockSize;
  Journal^.Runs[0].Count := DeviceBlocks;
  Journal^.RunCount := 1;

  Reason := 'the journal cannot be read';
  Result := StatusIoError;
  if ReadJournalBytes(Journal, Journal^.SuperblockBlock * Ext^.BlockSize, JournalSuperblockSize,
    @Journal^.Superblock[0]) then
    Result := ReadJournalFormat(Journal, Ext, DeviceBlocks, Reason);
  if (Result = StatusSuccess) and not VolumeIsOnlyUser(Journal, Ext) then
  begin
    Reason := 'the journal device belongs to another volume, or is shared';
    Result := StatusUnsupported;
  end;
  if Result <> StatusSuccess then
  begin
    FreeJournal(Journal);
    Journal := nil;
  end;
end;

{ --- A journal file -------------------------------------------------------- }

function LoadJournalFile(Volume: PVolume; Ext: PExtVolume; JournalInode: LongWord; out Journal: PExtJournal;
  out Reason: PChar): TFileSystemStatus;
var
  Node: PExtNode;
  FileBlocks: QWord;
  SuperblockAddress: QWord;
begin
  Journal := nil;
  Reason := 'the journal cannot be read';
  Node := PExtNode(AllocateZeroedKernelMemory(SizeOf(TExtNode)));
  Journal := NewJournal(Volume, Ext);
  if (Node = nil) or (Journal = nil) then
  begin
    FreeKernelMemory(Node);
    FreeKernelMemory(Journal);
    Journal := nil;
    Exit(StatusOutOfMemory);
  end;
  Node^.Common.Volume := Volume;
  Node^.InodeNumber := JournalInode;

  Result := ReadInodeBytes(Volume, JournalInode, @Node^.InodeBytes[0]);
  if Result = StatusSuccess then
  begin
    FileBlocks := InodeSize(InodeRecord(Node)^) div Ext^.BlockSize;
    { The superblock first, to learn how much of the file is the journal. }
    Result := MapJournalFile(Journal, Node, 1);
  end;
  if Result = StatusSuccess then
  begin
    SuperblockAddress := Journal^.Runs[0].PhysicalStart * Ext^.BlockSize;
    if not ReadJournalBytes(Journal, SuperblockAddress, JournalSuperblockSize, @Journal^.Superblock[0]) then
      Result := StatusIoError;
  end;
  if Result = StatusSuccess then
    Result := ReadJournalFormat(Journal, Ext, FileBlocks, Reason);
  if Result = StatusSuccess then
  begin
    Journal^.RunCount := 0;
    Result := MapJournalFile(Journal, Node, Journal^.TotalBlocks);
  end;
  FreeKernelMemory(Node);
  if Result <> StatusSuccess then
  begin
    FreeJournal(Journal);
    Journal := nil;
  end;
end;

function LoadExtJournal(Volume: PVolume; const Superblock: TSuperblock; out Journal: PExtJournal;
  out Reason: PChar): TFileSystemStatus;
var
  Ext: PExtVolume;
begin
  Ext := PExtVolume(Volume^.DriverData);
  if Superblock.JournalInode = 0 then
    Result := LoadJournalDevice(Volume, Ext, Superblock, Journal, Reason)
  else
    Result := LoadJournalFile(Volume, Ext, Superblock.JournalInode, Journal, Reason);
end;

function JournalCanBeReplayed(Journal: PExtJournal; out Reason: PChar): Boolean;
begin
  Result := (Journal^.Device = nil) or not BlockDeviceIsReadOnly(Journal^.Device);
  if not Result then
    Reason := 'its journal device is read-only';
end;

function JournalIsWritable(Journal: PExtJournal; out Reason: PChar): Boolean;
begin
  Result := False;
  if not JournalCanBeReplayed(Journal, Reason) then
    Exit
  else if ReadBigEndian32(@Journal^.Superblock[JournalHeaderBlockType]) <> JournalBlockSuperblockVersion2 then
    Reason := 'version 1 journals are not written'
  else if (Journal^.Format.Incompatible and not JournalWritableIncompatible) <> 0 then
    Reason := 'the journal uses features that cannot be written'
  else
    Result := True;
end;

function PrepareJournalForWriting(Journal: PExtJournal; Ext: PExtVolume): Boolean;
begin
  Journal^.Format.Incompatible := Journal^.Format.Incompatible or JournalIncompatibleRevoke;
  if HasIncompatibleFeature(Ext, Incompatible64Bit) then
    Journal^.Format.Incompatible := Journal^.Format.Incompatible or JournalIncompatible64Bit;
  { Written to the disk with the first transaction. }
  WriteBigEndian32(@Journal^.Superblock[JournalSuperblockIncompatible], Journal^.Format.Incompatible);
  { Only full commits are written: nothing left in the fast commit area
    (all of it replayed by now) may be taken for one of their fast
    commits later. }
  Result := ClearFastCommitArea(Journal) and StartJournal(Journal);
end;

end.
