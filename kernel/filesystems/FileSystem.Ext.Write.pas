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
  Write support for ext2, ext3 and ext4.

  On ext3 and ext4 every call here runs in a journal transaction
  (FileSystem.Ext wraps them; see FileSystem.Ext.Transactions), so its
  metadata changes reach the disk all together or not at all. Every
  change keeps the metadata consistent as e2fsck sees it: bitmaps,
  free counters in the group descriptors and superblock, link counts,
  block counts and, on ext4, all metadata checksums.

  Files are created with extents on volumes that have the extents
  feature, and with block pointers otherwise. Writing past the end of a
  file leaves a hole, which reads back as zeros.
}
unit FileSystem.Ext.Write;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types,
  FileSystem.Ext.Volume;

function ExtCreateNode(Directory: PNode; Name: PChar; Kind: TNodeKind; LinkTarget: PChar;
  out Created: PNode): TFileSystemStatus;
function ExtWriteFile(Node: PNode; Offset: QWord; Buffer: Pointer; ByteCount: QWord;
  out BytesWritten: QWord): TFileSystemStatus;
function ExtSetFileSize(Node: PNode; NewSize: QWord): TFileSystemStatus;
function ExtRemoveNode(Directory: PNode; Name: PChar; Node: PNode): TFileSystemStatus;
function ExtRenameNode(SourceDirectory: PNode; SourceName: PChar; Node: PNode;
  TargetDirectory: PNode; TargetName: PChar): TFileSystemStatus;
function ExtSync(Volume: PVolume): TFileSystemStatus;

{ True for symbolic links whose target is stored in the inode itself. }
function IsFastSymbolicLink(Node: PNode): Boolean;

{ The directory entry file type for a node kind. }
function FileTypeOf(Kind: TNodeKind): Byte;

{ Frees the blocks and the inode of a node that has no names left. }
procedure DiscardInode(Node: PExtNode; IsDirectory: Boolean);
{ Sets the change time (and the modification time if Modified) to now. }
procedure StampTimes(Node: PExtNode; Modified: Boolean);

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Memory.KernelHeap,
  Runtime.Time,
  Kernel.Clock,
  FileSystem.Ext.Structures,
  FileSystem.Ext.Blocks,
  FileSystem.Ext.InlineData,
  FileSystem.Ext.AttributeBlock,
  FileSystem.Ext.Times,
  FileSystem.Ext.Directories,
  FileSystem.Ext.Allocation,
  FileSystem.Ext.QuotaFile,
  FileSystem.Ext.Quota,
  FileSystem.Ext.Encryption,
  FileSystem.Encryption,
  FileSystem.Security;

const
  PermissionsFile = $1A4;          { rw-r--r-- }
  PermissionsDirectory = $1ED;     { rwxr-xr-x }
  PermissionsSymbolicLink = $1FF;  { rwxrwxrwx }

var
  NextGeneration: LongWord = 0;

function FileTypeOf(Kind: TNodeKind): Byte;
begin
  case Kind of
    NodeKindFile: Result := FileTypeRegular;
    NodeKindDirectory: Result := FileTypeDirectory;
    NodeKindSymbolicLink: Result := FileTypeSymbolicLink;
    NodeKindFifo: Result := FileTypeFifo;
    NodeKindSocket: Result := FileTypeSocket;
  else
    Result := FileTypeUnknown;
  end;
end;

function IsFastSymbolicLink(Node: PNode): Boolean;
var
  ExtNode: PExtNode;
  Ext: PExtVolume;
  Inode: PInode;
  ExtendedAttributeBlocks: LongWord;
begin
  ExtNode := PExtNode(Node);
  Ext := ExtVolumeOf(Node);
  Inode := InodeRecord(ExtNode);
  if (Inode^.Mode and ModeTypeMask) <> ModeTypeSymbolicLink then
    Exit(False);
  if (Inode^.Flags and (InodeFlagExtents or InodeFlagInlineData)) <> 0 then
    Exit(False);
  if InodeSize(Inode^) >= InlineDataCapacity then
    Exit(False);
  ExtendedAttributeBlocks := 0;
  if Inode^.FileAclLow <> 0 then
    ExtendedAttributeBlocks := LongWord(Ext^.BlockSize div 512) shl Ext^.ClusterShift;
  Result := Inode^.BlocksLow = ExtendedAttributeBlocks;
end;

procedure StampTimes(Node: PExtNode; Modified: Boolean);
var
  Seconds: Int64;
  Nanoseconds: LongWord;
begin
  CurrentTime(Seconds, Nanoseconds);
  StoreInodeTime(Node, InodeTimeChange, Seconds, Nanoseconds);
  if Modified then
    StoreInodeTime(Node, InodeTimeModification, Seconds, Nanoseconds);
end;

{ Zeroes the bytes after the end of file in its last block, so growing
  the file later cannot expose old data. }
function ZeroTailOfLastBlock(Node: PExtNode; FileSize: QWord): TFileSystemStatus;
var
  Ext: PExtVolume;
  BytesIntoBlock: QWord;
  PhysicalBlock: QWord;
begin
  Ext := ExtVolumeOf(@Node^.Common);
  BytesIntoBlock := FileSize mod Ext^.BlockSize;
  { No block lies past the last 32-bit block number (a damaged size). }
  if (BytesIntoBlock = 0) or (FileSize div Ext^.BlockSize > High(LongWord)) then
    Exit(StatusSuccess);
  Result := MapLogicalBlock(Node, LongWord(FileSize div Ext^.BlockSize), PhysicalBlock);
  if (Result <> StatusSuccess) or (PhysicalBlock = 0) then
    Exit;
  { An encrypted block is decrypted, cleared and encrypted again. }
  if NodeIsEncrypted(Node) then
    Exit(WriteNodeData(Node, FileSize, Ext^.BlockSize - BytesIntoBlock, nil));
  if not ExtWriteData(Node^.Common.Volume, PhysicalBlock * Ext^.BlockSize + BytesIntoBlock,
    Ext^.BlockSize - BytesIntoBlock, nil) then
    Result := StatusIoError;
end;

{ --- Creating -------------------------------------------------------- }

procedure InitializeInode(Node: PExtNode; Kind: TNodeKind);
var
  Ext: PExtVolume;
  Inode: PInode;
  Now: LongWord;
  Seconds: Int64;
  Nanoseconds: LongWord;
begin
  Ext := ExtVolumeOf(@Node^.Common);
  Inode := InodeRecord(Node);
  FillMemory(@Node^.InodeBytes[0], Ext^.InodeSize, 0);
  Now := LongWord(CurrentWallClockTime);

  case Kind of
    NodeKindDirectory:
      begin
        Inode^.Mode := ModeTypeDirectory or PermissionsDirectory;
        Inode^.LinksCount := 2; { its name in the parent, and "." }
      end;
    NodeKindSymbolicLink:
      begin
        Inode^.Mode := ModeTypeSymbolicLink or PermissionsSymbolicLink;
        Inode^.LinksCount := 1;
      end;
    NodeKindFifo:
      begin
        Inode^.Mode := ModeTypeFifo or PermissionsFile;
        Inode^.LinksCount := 1;
      end;
    NodeKindSocket:
      begin
        Inode^.Mode := ModeTypeSocket or PermissionsFile;
        Inode^.LinksCount := 1;
      end;
  else
    begin
      Inode^.Mode := ModeTypeRegular or PermissionsFile;
      Inode^.LinksCount := 1;
    end;
  end;
  if NextGeneration = 0 then
    NextGeneration := Now;
  Inc(NextGeneration);
  Inode^.Generation := NextGeneration;

  if Ext^.InodeSize > GoodOldInodeSize then
    PWord(@Node^.InodeBytes[InodeExtraSizeOffset])^ := InodeExtraFieldsSize;
  CurrentTime(Seconds, Nanoseconds);
  StoreInodeTime(Node, InodeTimeAccess, Seconds, Nanoseconds);
  StoreInodeTime(Node, InodeTimeChange, Seconds, Nanoseconds);
  StoreInodeTime(Node, InodeTimeModification, Seconds, Nanoseconds);
  StoreInodeTime(Node, InodeTimeCreation, Seconds, Nanoseconds);

  { Fast symbolic links keep their target where the block map would be;
    named pipes have no data at all (e2fsck rejects an extent tree). }
  if HasIncompatibleFeature(Ext, IncompatibleExtents) and (Kind <> NodeKindSymbolicLink) and
     (Kind <> NodeKindFifo) and (Kind <> NodeKindSocket) then
    InitializeEmptyExtentTree(Node);
end;

function WriteLinkTarget(Node: PExtNode; LinkTarget: PChar): TFileSystemStatus;
var
  Ext: PExtVolume;
  TargetLength: QWord;
  Stored: array[0..MaximumEncryptedNameSize + 2] of Byte;
  StoredSize: LongWord;
begin
  Ext := ExtVolumeOf(@Node^.Common);
  { An encrypted link stores its target encrypted, behind its length. }
  if NodeIsEncrypted(Node) then
  begin
    Result := EncryptLinkTarget(Node, LinkTarget, @Stored[0], StoredSize);
    if Result <> StatusSuccess then
      Exit;
    LinkTarget := PChar(@Stored[0]);
    TargetLength := StoredSize;
  end
  else
    TargetLength := TextLength(LinkTarget);
  if TargetLength < InlineDataCapacity then
  begin
    CopyMemory(@InodeRecord(Node)^.Block[0], LinkTarget, TargetLength);
    SetInodeSize(InodeRecord(Node)^, TargetLength);
    Exit(StatusSuccess);
  end;

  if TargetLength > Ext^.BlockSize - 1 then
    Exit(StatusNameTooLong);
  if HasIncompatibleFeature(Ext, IncompatibleExtents) then
    InitializeEmptyExtentTree(Node);
  Result := AllocateBlockRange(Node, 0, 1);
  if Result = StatusSuccess then
    Result := WriteNodeData(Node, 0, TargetLength, PByte(LinkTarget));
  SetInodeSize(InodeRecord(Node)^, TargetLength);
end;

{ The deletion time for a freed inode: now, but never so early that it
  could be taken for an orphan list link (see EarliestDeletionTime). }
function DeletionTimeNow(Ext: PExtVolume): LongWord;
var
  Now: TUnixTime;
begin
  Now := CurrentWallClockTime;
  if (Now < 0) or (Now > High(LongWord)) then
    Now := 0;
  Result := LongWord(Now);
  if Result < Ext^.EarliestDeletionTime then
    Result := Ext^.EarliestDeletionTime;
end;

{ Gives back everything a half created or deleted inode owns. }
procedure DiscardInode(Node: PExtNode; IsDirectory: Boolean);
begin
  if not IsFastSymbolicLink(@Node^.Common) then
    ReleaseBlocksFrom(Node, 0);
  ReleaseAttributeBlock(Node);
  InodeRecord(Node)^.LinksCount := 0;
  InodeRecord(Node)^.DeletionTime := DeletionTimeNow(ExtVolumeOf(@Node^.Common));
  SetInodeSize(InodeRecord(Node)^, 0);
  WriteNodeInode(Node);
  ChargeNode(Node, 0, -1);
  FreeInode(Node^.Common.Volume, Node^.InodeNumber, IsDirectory);
end;

{ The owner, group and project a new node in Parent gets: the caller's,
  and the folder's project if it hands it down. }
procedure ChooseNewNodeIds(Parent: PExtNode; out Ids: TQuotaIds);
begin
  if not CallerCreationIds(Ids[QuotaKindUser], Ids[QuotaKindGroup]) then
  begin
    Ids[QuotaKindUser] := 0;
    Ids[QuotaKindGroup] := 0;
  end;
  Ids[QuotaKindProject] := 0;
  if (InodeRecord(Parent)^.Flags and InodeFlagProjectInherit) <> 0 then
    Ids[QuotaKindProject] := ProjectIdOf(Parent);
end;

procedure ApplyNewNodeIds(Node, Parent: PExtNode; Kind: TNodeKind; const Ids: TQuotaIds);
var
  Inode: PInode;
begin
  Inode := InodeRecord(Node);
  Inode^.UserId := Word(Ids[QuotaKindUser] and $FFFF);
  Inode^.UserIdHigh := Word(Ids[QuotaKindUser] shr 16);
  Inode^.GroupId := Word(Ids[QuotaKindGroup] and $FFFF);
  Inode^.GroupIdHigh := Word(Ids[QuotaKindGroup] shr 16);
  SetProjectId(Node, Ids[QuotaKindProject]);
  { Folders in a case-insensitive folder are case-insensitive too; files
    and folders keep handing the project down. }
  if (Kind = NodeKindDirectory) and ((InodeRecord(Parent)^.Flags and InodeFlagCaseFold) <> 0) then
    Inode^.Flags := Inode^.Flags or InodeFlagCaseFold;
  if (Kind in [NodeKindDirectory, NodeKindFile]) and
     ((InodeRecord(Parent)^.Flags and InodeFlagProjectInherit) <> 0) then
    Inode^.Flags := Inode^.Flags or InodeFlagProjectInherit;
end;

function ExtCreateNode(Directory: PNode; Name: PChar; Kind: TNodeKind; LinkTarget: PChar;
  out Created: PNode): TFileSystemStatus;
var
  Ext: PExtVolume;
  Parent: PExtNode;
  Node: PExtNode;
  InodeNumber: LongWord;
  IsDirectory: Boolean;
  Ids: TQuotaIds;
  ParentKeys: PFileKeys;
begin
  Created := nil;
  Parent := PExtNode(Directory);
  Ext := ExtVolumeOf(Directory);
  if not (Kind in [NodeKindFile, NodeKindDirectory, NodeKindSymbolicLink, NodeKindFifo, NodeKindSocket]) then
    Exit(StatusUnsupported);
  if TextLength(Name) > 255 then
    Exit(StatusNameTooLong);
  Result := PrepareDirectoryForChange(Parent);
  if Result <> StatusSuccess then
    Exit;

  IsDirectory := Kind = NodeKindDirectory;
  if IsDirectory and (InodeRecord(Parent)^.LinksCount >= MaximumLinkCount) then
    Exit(StatusTooManyLinks);
  { A new name in an encrypted folder needs its key. }
  if NodeIsEncrypted(Parent) then
  begin
    Result := NodeKeysOf(Parent, ParentKeys);
    if Result <> StatusSuccess then
      Exit;
  end;
  ChooseNewNodeIds(Parent, Ids);
  Result := CheckQuota(Directory^.Volume, Ids, 0, 1);
  if Result <> StatusSuccess then
    Exit;
  Result := AllocateInode(Directory^.Volume, GroupOfInode(Ext, Parent^.InodeNumber), IsDirectory,
    InodeNumber);
  if Result <> StatusSuccess then
    Exit;

  Node := PExtNode(AllocateZeroedKernelMemory(SizeOf(TExtNode)));
  if Node = nil then
  begin
    FreeInode(Directory^.Volume, InodeNumber, IsDirectory);
    Exit(StatusOutOfMemory);
  end;
  Node^.Common.Volume := Directory^.Volume;
  Node^.InodeNumber := InodeNumber;
  InitializeInode(Node, Kind);
  ApplyNewNodeIds(Node, Parent, Kind, Ids);
  { Charged before anything can fail: DiscardInode gives it back. }
  ChargeNode(Node, 0, 1);

  Result := InheritEncryption(Parent, Node);
  if Result = StatusSuccess then
  case Kind of
    NodeKindDirectory:
      begin
        Result := AllocateBlockRange(Node, 0, 1);
        if Result = StatusSuccess then
        begin
          SetInodeSize(InodeRecord(Node)^, Ext^.BlockSize);
          Result := WriteInitialDirectoryBlock(Node, Parent^.InodeNumber);
        end;
      end;
    NodeKindSymbolicLink:
      Result := WriteLinkTarget(Node, LinkTarget);
  else
    Result := StatusSuccess;
  end;

  if Result = StatusSuccess then
    Result := WriteNodeInode(Node);
  if Result = StatusSuccess then
    Result := AddDirectoryEntry(Parent, Name, InodeNumber, FileTypeOf(Kind));

  if Result <> StatusSuccess then
  begin
    DiscardInode(Node, IsDirectory);
    ForgetNodeKeys(Node);
    FreeKernelMemory(Node);
    Exit;
  end;

  { The new directory's ".." is a link to the parent. }
  if IsDirectory then
    Inc(InodeRecord(Parent)^.LinksCount);
  StampTimes(Parent, True);
  RefreshNodeInformation(Parent);
  Result := WriteNodeInode(Parent);

  RefreshNodeInformation(Node);
  Created := @Node^.Common;
end;

{ --- Data ------------------------------------------------------------ }

{ A write that failed (out of space part of the way) leaves the size as
  it was, so the blocks it took past the end go back: the file must not
  own blocks beyond its size (e2fsck: "end of extent exceeds allowed
  value"), and their space is the caller's to use again. Blocks it
  filled in holes inside the file stay (they read as zeros). }
procedure ReleaseBlocksPastEnd(Node: PExtNode; Size: QWord; LastBlock: QWord);
var
  KeepBlocks: QWord;
begin
  if NodeHasInlineData(Node) then
    Exit;
  KeepBlocks := (Size + ExtVolumeOf(@Node^.Common)^.BlockSize - 1) div ExtVolumeOf(@Node^.Common)^.BlockSize;
  if LastBlock >= KeepBlocks then
    ReleaseBlocksFrom(Node, LongWord(KeepBlocks));
end;

function ExtWriteFile(Node: PNode; Offset: QWord; Buffer: Pointer; ByteCount: QWord;
  out BytesWritten: QWord): TFileSystemStatus;
var
  ExtNode: PExtNode;
  Ext: PExtVolume;
  OldSize: QWord;
  FirstBlock: QWord;
  LastBlock: QWord;
begin
  BytesWritten := 0;
  ExtNode := PExtNode(Node);
  Ext := ExtVolumeOf(Node);
  OldSize := InodeSize(InodeRecord(ExtNode)^);
  if ByteCount = 0 then
    Exit(StatusSuccess);

  if ByteCount > High(QWord) - Offset then
    Exit(StatusNoSpace);
  FirstBlock := Offset div Ext^.BlockSize;
  LastBlock := (Offset + ByteCount - 1) div Ext^.BlockSize;
  if LastBlock > High(LongWord) then
    Exit(StatusNoSpace);

  Result := StatusSuccess;
  if NodeHasInlineData(ExtNode) then
    Result := MoveInlineFileToBlocks(ExtNode);
  if (Result = StatusSuccess) and (Offset > OldSize) then
    Result := ZeroTailOfLastBlock(ExtNode, OldSize);
  if Result = StatusSuccess then
    Result := AllocateBlockRange(ExtNode, LongWord(FirstBlock), LongWord(LastBlock - FirstBlock + 1));
  if Result = StatusSuccess then
    Result := WriteNodeData(ExtNode, Offset, ByteCount, PByte(Buffer));
  if Result = StatusSuccess then
  begin
    BytesWritten := ByteCount;
    if Offset + ByteCount > OldSize then
      SetInodeSize(InodeRecord(ExtNode)^, Offset + ByteCount);
  end
  else
    ReleaseBlocksPastEnd(ExtNode, OldSize, LastBlock);

  { Even after a failure the inode records the blocks taken so far. }
  StampTimes(ExtNode, True);
  RefreshNodeInformation(ExtNode);
  if Result = StatusSuccess then
    Result := WriteNodeInode(ExtNode)
  else
    WriteNodeInode(ExtNode);
end;

{ The largest size a file can have: one past its last 32-bit block. }
function MaximumFileBytes(Ext: PExtVolume): QWord;
begin
  Result := (QWord(High(LongWord)) + 1) * Ext^.BlockSize;
end;

function ExtSetFileSize(Node: PNode; NewSize: QWord): TFileSystemStatus;
var
  ExtNode: PExtNode;
  Ext: PExtVolume;
  OldSize: QWord;
  KeepBlocks: QWord;
begin
  ExtNode := PExtNode(Node);
  Ext := ExtVolumeOf(Node);
  OldSize := InodeSize(InodeRecord(ExtNode)^);
  { Block numbers within a file are 32 bits. }
  if NewSize > MaximumFileBytes(Ext) then
    Exit(StatusNoSpace);

  if NodeHasInlineData(ExtNode) then
  begin
    Result := MoveInlineFileToBlocks(ExtNode);
    if Result <> StatusSuccess then
      Exit;
  end;
  if NewSize < OldSize then
  begin
    KeepBlocks := (NewSize + Ext^.BlockSize - 1) div Ext^.BlockSize;
    if KeepBlocks > High(LongWord) then
      Result := StatusSuccess { every block number is below the cut }
    else
      Result := ReleaseBlocksFrom(ExtNode, LongWord(KeepBlocks));
  end
  else
    { The new part is a hole; only the old last block needs clearing. }
    Result := ZeroTailOfLastBlock(ExtNode, OldSize);
  if Result <> StatusSuccess then
    Exit;

  SetInodeSize(InodeRecord(ExtNode)^, NewSize);
  StampTimes(ExtNode, True);
  RefreshNodeInformation(ExtNode);
  Result := WriteNodeInode(ExtNode);
end;

{ --- Removing and renaming ------------------------------------------- }

function ExtRemoveNode(Directory: PNode; Name: PChar; Node: PNode): TFileSystemStatus;
var
  Parent: PExtNode;
  ExtNode: PExtNode;
  IsDirectory: Boolean;
  IsEmpty: Boolean;
begin
  Parent := PExtNode(Directory);
  ExtNode := PExtNode(Node);
  IsDirectory := Node^.Information.Kind = NodeKindDirectory;
  if ExtNode^.InodeNumber = RootInodeNumber then
    Exit(StatusInvalidPath);

  if IsDirectory then
  begin
    Result := DirectoryIsEmpty(ExtNode, IsEmpty);
    if Result <> StatusSuccess then
      Exit;
    if not IsEmpty then
      Exit(StatusDirectoryNotEmpty);
  end;

  Result := RemoveDirectoryEntry(Parent, Name);
  if Result <> StatusSuccess then
    Exit;

  if IsDirectory then
  begin
    { Its ".." no longer links to the parent. }
    if InodeRecord(Parent)^.LinksCount > 2 then
      Dec(InodeRecord(Parent)^.LinksCount);
    DiscardInode(ExtNode, True);
  end
  else
  begin
    if InodeRecord(ExtNode)^.LinksCount > 0 then
      Dec(InodeRecord(ExtNode)^.LinksCount);
    if InodeRecord(ExtNode)^.LinksCount = 0 then
      DiscardInode(ExtNode, False)
    else
    begin
      StampTimes(ExtNode, False);
      WriteNodeInode(ExtNode);
    end;
  end;
  RefreshNodeInformation(ExtNode);

  StampTimes(Parent, True);
  RefreshNodeInformation(Parent);
  Result := WriteNodeInode(Parent);
end;

function ExtRenameNode(SourceDirectory: PNode; SourceName: PChar; Node: PNode;
  TargetDirectory: PNode; TargetName: PChar): TFileSystemStatus;
var
  Source: PExtNode;
  Target: PExtNode;
  ExtNode: PExtNode;
  IsDirectory: Boolean;
begin
  Source := PExtNode(SourceDirectory);
  Target := PExtNode(TargetDirectory);
  ExtNode := PExtNode(Node);
  IsDirectory := Node^.Information.Kind = NodeKindDirectory;

  Result := PrepareDirectoryForChange(Source);
  if Result = StatusSuccess then
    Result := PrepareDirectoryForChange(Target);
  if Result <> StatusSuccess then
    Exit;
  if IsDirectory and (Source <> Target) and (InodeRecord(Target)^.LinksCount >= MaximumLinkCount) then
    Exit(StatusTooManyLinks);
  if not ProjectAccepts(Target, ExtNode) or not EncryptionAcceptsNode(Target, ExtNode) then
    Exit(StatusCrossesVolumes);

  { Add the new name first, so the file is never without a name. }
  Result := AddDirectoryEntry(Target, TargetName, ExtNode^.InodeNumber,
    FileTypeOf(Node^.Information.Kind));
  if Result <> StatusSuccess then
    Exit;
  Result := RemoveDirectoryEntry(Source, SourceName);
  if Result <> StatusSuccess then
  begin
    RemoveDirectoryEntry(Target, TargetName);
    Exit;
  end;

  if IsDirectory and (Source <> Target) then
  begin
    Result := SetParentEntry(ExtNode, Target^.InodeNumber);
    if Result <> StatusSuccess then
      Exit;
    if InodeRecord(Source)^.LinksCount > 2 then
      Dec(InodeRecord(Source)^.LinksCount);
    Inc(InodeRecord(Target)^.LinksCount);
  end;

  StampTimes(ExtNode, False);
  WriteNodeInode(ExtNode);
  StampTimes(Source, True);
  RefreshNodeInformation(Source);
  Result := WriteNodeInode(Source);
  if (Result = StatusSuccess) and (Target <> Source) then
  begin
    StampTimes(Target, True);
    RefreshNodeInformation(Target);
    Result := WriteNodeInode(Target);
  end;
end;

function ExtSync(Volume: PVolume): TFileSystemStatus;
begin
  Result := SyncSuperblock(Volume);
end;

end.
