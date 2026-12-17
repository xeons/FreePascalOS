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
  Block and inode allocation on a mounted ext2/3/4 volume: the bitmaps
  of the block groups and the free counters that go with them.

  A group mke2fs left uninitialized (BLOCK_UNINIT, INODE_UNINIT: nothing
  in it in use) gets its bitmap made when it is first changed. Bitmaps
  read with a wrong checksum are StatusCorrupted, and allocation passes
  such groups over.
}
unit FileSystem.Ext.Allocation;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types,
  FileSystem.Ext.Volume;

{ Allocates one zero filled block, preferably close to Goal. }
function AllocateBlock(Volume: PVolume; Goal: QWord; out Block: QWord): TFileSystemStatus;
function FreeBlock(Volume: PVolume; Block: QWord): TFileSystemStatus;
{ Marks Count blocks from First in use (those that are not already). }
function ClaimBlocks(Volume: PVolume; First, Count: QWord): TFileSystemStatus;
{ Allocates an inode, preferably in PreferredGroup. }
function AllocateInode(Volume: PVolume; PreferredGroup: LongWord; IsDirectory: Boolean;
  out InodeNumber: LongWord): TFileSystemStatus;
function FreeInode(Volume: PVolume; InodeNumber: LongWord; IsDirectory: Boolean): TFileSystemStatus;
{ Marks an inode in use if it is not already. }
function ClaimInode(Volume: PVolume; InodeNumber: LongWord; IsDirectory: Boolean): TFileSystemStatus;
{ Whether the inode bitmap has the inode in use. }
function InodeIsInUse(Volume: PVolume; InodeNumber: LongWord; out InUse: Boolean): TFileSystemStatus;

{ fstrim: discards every run of free blocks (groups whose block bitmap
  is still uninitialized are left alone). }
function TrimFreeBlocks(Volume: PVolume; var Discarded: QWord): TFileSystemStatus;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  FileSystem.Discards,
  FileSystem.Ext.Structures,
  FileSystem.Ext.Transactions,
  FileSystem.Ext.Checksums;

type
  { One group's bitmap, being changed: its descriptor and the bitmap. }
  TGroupBitmap = record
    Group: LongWord;
    IsInodeBitmap: Boolean;
    Descriptor: array[0..MaximumDescriptorSize - 1] of Byte;
    BitmapBlock: QWord;
    Bitmap: PByte;
  end;

function LoadBitmap(Volume: PVolume; Descriptor: PByte; IsInodeBitmap: Boolean; BitmapBlock: QWord;
  out Bitmap: PByte): TFileSystemStatus;
var
  Ext: PExtVolume;
begin
  Ext := PExtVolume(Volume^.DriverData);
  Bitmap := nil;
  { A damaged descriptor must not have a bitmap written over the boot
    block, the superblock or past the end. }
  if (BitmapBlock = 0) or (BitmapBlock >= Ext^.BlockCount) then
    Exit(StatusCorrupted);
  Bitmap := PByte(AllocateKernelMemory(Ext^.BlockSize));
  if Bitmap = nil then
    Exit(StatusOutOfMemory);
  if not ExtRead(Volume, BitmapBlock * Ext^.BlockSize, Ext^.BlockSize, Bitmap) then
  begin
    FreeKernelMemory(Bitmap);
    Bitmap := nil;
    Exit(StatusIoError);
  end;
  if not BitmapChecksumIsValid(Ext, Descriptor, Bitmap, IsInodeBitmap) then
  begin
    FreeKernelMemory(Bitmap);
    Bitmap := nil;
    Exit(StatusCorrupted);
  end;
  Result := StatusSuccess;
end;

function BitIsSet(Bitmap: PByte; Index: LongWord): Boolean;
begin
  Result := (Bitmap[Index div 8] and (1 shl (Index mod 8))) <> 0;
end;

procedure SetBit(Bitmap: PByte; Index: LongWord; Value: Boolean);
begin
  if Value then
    Bitmap[Index div 8] := Bitmap[Index div 8] or Byte(1 shl (Index mod 8))
  else
    Bitmap[Index div 8] := Bitmap[Index div 8] and not Byte(1 shl (Index mod 8));
end;

function BlocksInGroup(Ext: PExtVolume; Group: LongWord): LongWord;
var
  GroupStart: QWord;
begin
  GroupStart := QWord(Ext^.FirstDataBlock) + QWord(Group) * Ext^.BlocksPerGroup;
  if GroupStart + Ext^.BlocksPerGroup > Ext^.BlockCount then
    Result := LongWord(Ext^.BlockCount - GroupStart)
  else
    Result := Ext^.BlocksPerGroup;
end;

{ Marks in Bitmap the blocks from First (an absolute block, Count of
  them) that lie in the group starting at GroupFirst; how many it marked
  that were not marked yet. }
function MarkBlocksInGroup(Bitmap: PByte; GroupFirst: QWord; Limit: LongWord; First, Count: QWord): LongWord;
var
  Block: QWord;
begin
  Result := 0;
  Block := First;
  while Block < First + Count do
  begin
    if (Block >= GroupFirst) and (Block < GroupFirst + Limit) and not BitIsSet(Bitmap, LongWord(Block - GroupFirst)) then
    begin
      SetBit(Bitmap, LongWord(Block - GroupFirst), True);
      Inc(Result);
    end;
    Inc(Block);
  end;
end;

{ The block bitmap of a group mke2fs left uninitialized (BLOCK_UNINIT:
  nothing in it is allocated but its own metadata), as ext4 computes it:
  the bitmaps and inode tables of any group that lie in it (flex_bg puts
  them together in the first groups), and at its start the superblock
  backup with the descriptor and reserved descriptor blocks. The blocks
  in use must come to what the descriptor says (the group's blocks less
  its free count); if they do not, the group is left alone. }
function InitializeBlockBitmap(Volume: PVolume; Group: LongWord; FreeInGroup: QWord;
  Bitmap: PByte): TFileSystemStatus;
var
  Ext: PExtVolume;
  Other: array[0..MaximumDescriptorSize - 1] of Byte;
  GroupFirst: QWord;
  Limit, Index, OtherGroup: LongWord;
  Expected, Marked, AtStart: QWord;
  TableBlocks: QWord;
begin
  Ext := PExtVolume(Volume^.DriverData);
  GroupFirst := QWord(Ext^.FirstDataBlock) + QWord(Group) * Ext^.BlocksPerGroup;
  Limit := BlocksInGroup(Ext, Group);
  if FreeInGroup > Limit then
    Exit(StatusCorrupted);
  Expected := Limit - FreeInGroup;
  FillMemory(Bitmap, Ext^.BlockSize, 0);
  { Past the group's last block (the volume's last group) the bits are set. }
  Index := Limit;
  while Index < LongWord(Ext^.BlockSize * 8) do
  begin
    SetBit(Bitmap, Index, True);
    Inc(Index);
  end;
  TableBlocks := (QWord(Ext^.InodesPerGroup) * Ext^.InodeSize + Ext^.BlockSize - 1) div Ext^.BlockSize;
  Marked := 0;
  OtherGroup := 0;
  while OtherGroup < Ext^.GroupCount do
  begin
    Result := ReadGroupDescriptor(Volume, OtherGroup, @Other[0]);
    if Result <> StatusSuccess then
      Exit;
    Inc(Marked, MarkBlocksInGroup(Bitmap, GroupFirst, Limit, DescriptorValue(Ext, @Other[0],
      DescriptorOffsetBlockBitmapLow, DescriptorOffsetBlockBitmapHigh, True), 1));
    Inc(Marked, MarkBlocksInGroup(Bitmap, GroupFirst, Limit, DescriptorValue(Ext, @Other[0],
      DescriptorOffsetInodeBitmapLow, DescriptorOffsetInodeBitmapHigh, True), 1));
    Inc(Marked, MarkBlocksInGroup(Bitmap, GroupFirst, Limit, DescriptorValue(Ext, @Other[0],
      DescriptorOffsetInodeTableLow, DescriptorOffsetInodeTableHigh, True), TableBlocks));
    Inc(OtherGroup);
  end;
  if Marked > Expected then
    Exit(StatusNoSpace);
  { The rest is the superblock backup and the descriptor blocks, which
    begin the group. }
  AtStart := Expected - Marked;
  if (AtStart > 0) and not GroupHasSuperblockBackup(Ext, Group) then
    Exit(StatusNoSpace);
  if MarkBlocksInGroup(Bitmap, GroupFirst, Limit, GroupFirst, AtStart) <> AtStart then
    Exit(StatusNoSpace);
  Result := StatusSuccess;
end;

{ Reads the descriptor of Group and its block or inode bitmap; an
  uninitialized bitmap is made (and its flag cleared in the descriptor,
  to be written with the bitmap). }
function OpenGroupBitmap(Volume: PVolume; Group: LongWord; IsInodeBitmap: Boolean;
  out Bits: TGroupBitmap): TFileSystemStatus;
var
  Ext: PExtVolume;
  Flags: Word;
  FreeInGroup: QWord;
begin
  Ext := PExtVolume(Volume^.DriverData);
  Bits.Group := Group;
  Bits.IsInodeBitmap := IsInodeBitmap;
  Bits.Bitmap := nil;
  Result := ReadGroupDescriptor(Volume, Group, @Bits.Descriptor[0]);
  if Result <> StatusSuccess then
    Exit;
  Flags := PWord(@Bits.Descriptor[DescriptorOffsetFlags])^;
  if IsInodeBitmap then
    Bits.BitmapBlock := DescriptorValue(Ext, @Bits.Descriptor[0], DescriptorOffsetInodeBitmapLow,
      DescriptorOffsetInodeBitmapHigh, True)
  else
    Bits.BitmapBlock := DescriptorValue(Ext, @Bits.Descriptor[0], DescriptorOffsetBlockBitmapLow,
      DescriptorOffsetBlockBitmapHigh, True);
  Result := LoadBitmap(Volume, @Bits.Descriptor[0], IsInodeBitmap, Bits.BitmapBlock, Bits.Bitmap);
  if Result <> StatusSuccess then
    Exit;

  if IsInodeBitmap and ((Flags and GroupFlagInodesUninitialized) <> 0) then
  begin
    { Nothing in use; the part of the block past the group's inodes is
      padded with ones. }
    FillMemory(Bits.Bitmap, Ext^.BlockSize, $FF);
    FillMemory(Bits.Bitmap, Ext^.InodesPerGroup div 8, 0);
    Flags := Flags and not GroupFlagInodesUninitialized;
  end
  else if not IsInodeBitmap and ((Flags and GroupFlagBlocksUninitialized) <> 0) then
  begin
    FreeInGroup := DescriptorValue(Ext, @Bits.Descriptor[0], DescriptorOffsetFreeBlocksLow,
      DescriptorOffsetFreeBlocksHigh, False);
    Result := InitializeBlockBitmap(Volume, Group, FreeInGroup, Bits.Bitmap);
    if Result <> StatusSuccess then
    begin
      FreeKernelMemory(Bits.Bitmap);
      Bits.Bitmap := nil;
      Exit;
    end;
    Flags := Flags and not GroupFlagBlocksUninitialized;
  end;
  PWord(@Bits.Descriptor[DescriptorOffsetFlags])^ := Flags;
end;

procedure CloseGroupBitmap(var Bits: TGroupBitmap);
begin
  if Bits.Bitmap <> nil then
    FreeKernelMemory(Bits.Bitmap);
  Bits.Bitmap := nil;
end;

{ Writes the changed bitmap and its descriptor, and closes it. }
function SaveGroupBitmap(Volume: PVolume; var Bits: TGroupBitmap): TFileSystemStatus;
var
  Ext: PExtVolume;
begin
  Ext := PExtVolume(Volume^.DriverData);
  if not ExtWriteMetadata(Volume, Bits.BitmapBlock * Ext^.BlockSize, Ext^.BlockSize, Bits.Bitmap) then
  begin
    CloseGroupBitmap(Bits);
    Exit(StatusIoError);
  end;
  if Bits.IsInodeBitmap then
    UpdateBitmapChecksum(Ext, @Bits.Descriptor[0], Bits.Bitmap, Ext^.InodesPerGroup div 8,
      DescriptorOffsetInodeBitmapChecksumLow, DescriptorOffsetInodeBitmapChecksumHigh)
  else
    UpdateBitmapChecksum(Ext, @Bits.Descriptor[0], Bits.Bitmap, Ext^.BlocksPerGroup div 8,
      DescriptorOffsetBlockBitmapChecksumLow, DescriptorOffsetBlockBitmapChecksumHigh);
  CloseGroupBitmap(Bits);
  Result := WriteGroupDescriptor(Volume, Bits.Group, @Bits.Descriptor[0]);
end;

{ Adds Delta (which may be negative) to a counter of the descriptor. }
procedure ChangeDescriptorCount(Ext: PExtVolume; var Bits: TGroupBitmap; LowOffset, HighOffset: Integer;
  Delta: Int64);
var
  Value: QWord;
begin
  Value := DescriptorValue(Ext, @Bits.Descriptor[0], LowOffset, HighOffset, False);
  if (Delta < 0) and (Value < QWord(-Delta)) then
    Value := 0
  else
    Value := QWord(Int64(Value) + Delta);
  SetDescriptorValue(Ext, @Bits.Descriptor[0], LowOffset, HighOffset, False, Value);
end;

{ --- Blocks ------------------------------------------------------------ }

{ Searches one group for a free block at or after StartIndex and takes it. }
function TryAllocateInGroup(Volume: PVolume; Group: LongWord; StartIndex: LongWord;
  out Block: QWord): TFileSystemStatus;
var
  Ext: PExtVolume;
  Descriptor: array[0..MaximumDescriptorSize - 1] of Byte;
  Bits: TGroupBitmap;
  Index: LongWord;
  Limit: LongWord;
  Found: Boolean;
begin
  Ext := PExtVolume(Volume^.DriverData);
  Block := 0;
  { A full group is passed over without reading its bitmap. }
  Result := ReadGroupDescriptor(Volume, Group, @Descriptor[0]);
  if Result <> StatusSuccess then
    Exit;
  if DescriptorValue(Ext, @Descriptor[0], DescriptorOffsetFreeBlocksLow, DescriptorOffsetFreeBlocksHigh, False) = 0 then
    Exit(StatusNoSpace);
  Result := OpenGroupBitmap(Volume, Group, False, Bits);
  if Result <> StatusSuccess then
    Exit;

  Limit := BlocksInGroup(Ext, Group);
  Found := False;
  Index := StartIndex;
  while Index < Limit do
  begin
    if not BitIsSet(Bits.Bitmap, Index) then
    begin
      Found := True;
      Break;
    end;
    Inc(Index);
  end;
  if not Found then
  begin
    Index := 0;
    while Index < StartIndex do
    begin
      if not BitIsSet(Bits.Bitmap, Index) then
      begin
        Found := True;
        Break;
      end;
      Inc(Index);
    end;
  end;
  if not Found then
  begin
    CloseGroupBitmap(Bits);
    Exit(StatusNoSpace);
  end;

  SetBit(Bits.Bitmap, Index, True);
  Block := QWord(Ext^.FirstDataBlock) + QWord(Group) * Ext^.BlocksPerGroup + Index;
  ChangeDescriptorCount(Ext, Bits, DescriptorOffsetFreeBlocksLow, DescriptorOffsetFreeBlocksHigh, -1);
  Result := SaveGroupBitmap(Volume, Bits);
end;

function AllocateBlock(Volume: PVolume; Goal: QWord; out Block: QWord): TFileSystemStatus;
var
  Ext: PExtVolume;
  StartGroup: LongWord;
  StartIndex: LongWord;
  Attempt: LongWord;
  Group: LongWord;
  SawDamagedGroup: Boolean;
begin
  Ext := PExtVolume(Volume^.DriverData);
  Block := 0;
  SawDamagedGroup := False;
  if Ext^.FreeBlockCount = 0 then
    Exit(StatusNoSpace);

  if (Goal < Ext^.FirstDataBlock) or (Goal >= Ext^.BlockCount) then
    Goal := Ext^.FirstDataBlock;
  StartGroup := GroupOfBlock(Ext, Goal);
  StartIndex := LongWord((Goal - Ext^.FirstDataBlock) mod Ext^.BlocksPerGroup);

  for Attempt := 0 to Ext^.GroupCount - 1 do
  begin
    Group := (StartGroup + Attempt) mod Ext^.GroupCount;
    Result := TryAllocateInGroup(Volume, Group, StartIndex, Block);
    if Result = StatusSuccess then
    begin
      Dec(Ext^.FreeBlockCount);
      Ext^.SuperblockNeedsWriting := True;
      { Its discard, if still waiting, must not reach what goes in now. }
      CancelVolumeDiscard(Volume, Block * Ext^.BlockSize, Ext^.BlockSize);
      { A data write: the block may become file data, which is never
        journaled; metadata written to it later is. }
      if not ExtWriteData(Volume, Block * Ext^.BlockSize, Ext^.BlockSize, nil) then
        Exit(StatusIoError);
      Exit;
    end;
    { A group with a damaged descriptor or bitmap is passed over. }
    if Result = StatusCorrupted then
      SawDamagedGroup := True
    else if Result <> StatusNoSpace then
      Exit;
    StartIndex := 0;
  end;
  if SawDamagedGroup then
    Result := StatusCorrupted
  else
    Result := StatusNoSpace;
end;

function FreeBlock(Volume: PVolume; Block: QWord): TFileSystemStatus;
var
  Ext: PExtVolume;
  Bits: TGroupBitmap;
  Index: LongWord;
begin
  Ext := PExtVolume(Volume^.DriverData);
  if (Block < Ext^.FirstDataBlock) or (Block >= Ext^.BlockCount) then
    Exit(StatusCorrupted);
  Index := LongWord((Block - Ext^.FirstDataBlock) mod Ext^.BlocksPerGroup);
  Result := OpenGroupBitmap(Volume, GroupOfBlock(Ext, Block), False, Bits);
  if Result <> StatusSuccess then
    Exit;
  if not BitIsSet(Bits.Bitmap, Index) then
  begin
    CloseGroupBitmap(Bits);
    Exit;
  end;
  SetBit(Bits.Bitmap, Index, False);
  ChangeDescriptorCount(Ext, Bits, DescriptorOffsetFreeBlocksLow, DescriptorOffsetFreeBlocksHigh, 1);
  JournalNoteFreedBlock(Ext^.Journal, Block);
  Result := SaveGroupBitmap(Volume, Bits);
  Inc(Ext^.FreeBlockCount);
  Ext^.SuperblockNeedsWriting := True;
  { On a journaled volume only once the transaction has committed. }
  QueueVolumeDiscard(Volume, Block * Ext^.BlockSize, Ext^.BlockSize, Ext^.Journal <> nil);
end;

function ClaimBlocks(Volume: PVolume; First, Count: QWord): TFileSystemStatus;
var
  Ext: PExtVolume;
  Bits: TGroupBitmap;
  Group: LongWord;
  GroupFirst: QWord;
  Marked: LongWord;
  Last: QWord;
begin
  Ext := PExtVolume(Volume^.DriverData);
  if (First < Ext^.FirstDataBlock) or (First >= Ext^.BlockCount) or (Count > Ext^.BlockCount - First) then
    Exit(StatusCorrupted);
  Result := StatusSuccess;
  Last := First + Count;
  while First < Last do
  begin
    Group := GroupOfBlock(Ext, First);
    GroupFirst := QWord(Ext^.FirstDataBlock) + QWord(Group) * Ext^.BlocksPerGroup;
    Result := OpenGroupBitmap(Volume, Group, False, Bits);
    if Result <> StatusSuccess then
      Exit;
    Marked := MarkBlocksInGroup(Bits.Bitmap, GroupFirst, BlocksInGroup(Ext, Group), First, Last - First);
    if Marked = 0 then
      CloseGroupBitmap(Bits)
    else
    begin
      ChangeDescriptorCount(Ext, Bits, DescriptorOffsetFreeBlocksLow, DescriptorOffsetFreeBlocksHigh, -Int64(Marked));
      Result := SaveGroupBitmap(Volume, Bits);
      if Ext^.FreeBlockCount >= Marked then
        Dec(Ext^.FreeBlockCount, Marked)
      else
        Ext^.FreeBlockCount := 0;
      Ext^.SuperblockNeedsWriting := True;
      if Result <> StatusSuccess then
        Exit;
    end;
    First := GroupFirst + Ext^.BlocksPerGroup;
  end;
end;

{ Discards the free runs of one group's block bitmap. }
function TrimGroup(Volume: PVolume; Group: LongWord; var Discarded: QWord): TFileSystemStatus;
var
  Ext: PExtVolume;
  Descriptor: array[0..MaximumDescriptorSize - 1] of Byte;
  BitmapBlock: QWord;
  Bitmap: PByte;
  Limit: LongWord;
  Index: LongWord;
  RunStart: LongWord;
  GroupFirst: QWord;
begin
  Ext := PExtVolume(Volume^.DriverData);
  Result := ReadGroupDescriptor(Volume, Group, @Descriptor[0]);
  if Result <> StatusSuccess then
    Exit;
  if (PWord(@Descriptor[DescriptorOffsetFlags])^ and GroupFlagBlocksUninitialized) <> 0 then
    Exit(StatusSuccess);
  BitmapBlock := DescriptorValue(Ext, @Descriptor[0], DescriptorOffsetBlockBitmapLow,
    DescriptorOffsetBlockBitmapHigh, True);
  Result := LoadBitmap(Volume, @Descriptor[0], False, BitmapBlock, Bitmap);
  if Result <> StatusSuccess then
    Exit;
  GroupFirst := QWord(Ext^.FirstDataBlock) + QWord(Group) * Ext^.BlocksPerGroup;
  Limit := BlocksInGroup(Ext, Group);
  Index := 0;
  while Index < Limit do
  begin
    if BitIsSet(Bitmap, Index) then
    begin
      Inc(Index);
      Continue;
    end;
    RunStart := Index;
    while (Index < Limit) and not BitIsSet(Bitmap, Index) do
      Inc(Index);
    if not TrimFreeRange(Volume, (GroupFirst + RunStart) * Ext^.BlockSize,
      QWord(Index - RunStart) * Ext^.BlockSize, Discarded) then
      Result := StatusIoError;
  end;
  FreeKernelMemory(Bitmap);
end;

function TrimFreeBlocks(Volume: PVolume; var Discarded: QWord): TFileSystemStatus;
var
  Ext: PExtVolume;
  Group: LongWord;
  Status: TFileSystemStatus;
begin
  Ext := PExtVolume(Volume^.DriverData);
  Result := StatusSuccess;
  Group := 0;
  while Group < Ext^.GroupCount do
  begin
    Status := TrimGroup(Volume, Group, Discarded);
    if Status <> StatusSuccess then
      Result := Status;
    Inc(Group);
  end;
end;

{ --- Inodes ------------------------------------------------------------- }

{ Marks the inode at Index of a group's open inode bitmap in use. }
procedure TakeInode(Ext: PExtVolume; var Bits: TGroupBitmap; Index: LongWord; IsDirectory: Boolean);
var
  UnusedInGroup: QWord;
begin
  SetBit(Bits.Bitmap, Index, True);
  ChangeDescriptorCount(Ext, Bits, DescriptorOffsetFreeInodesLow, DescriptorOffsetFreeInodesHigh, -1);
  if IsDirectory then
    ChangeDescriptorCount(Ext, Bits, DescriptorOffsetUsedDirectoriesLow, DescriptorOffsetUsedDirectoriesHigh, 1);
  { Inodes past (InodesPerGroup - unused) count as never used; using one
    moves that boundary. }
  if Ext^.HasMetadataChecksums or Ext^.HasGroupDescriptorChecksums then
  begin
    UnusedInGroup := DescriptorValue(Ext, @Bits.Descriptor[0], DescriptorOffsetUnusedInodesLow,
      DescriptorOffsetUnusedInodesHigh, False);
    if Index >= Ext^.InodesPerGroup - UnusedInGroup then
      SetDescriptorValue(Ext, @Bits.Descriptor[0], DescriptorOffsetUnusedInodesLow,
        DescriptorOffsetUnusedInodesHigh, False, Ext^.InodesPerGroup - Index - 1);
  end;
end;

function TryAllocateInodeInGroup(Volume: PVolume; Group: LongWord; IsDirectory: Boolean;
  out InodeNumber: LongWord): TFileSystemStatus;
var
  Ext: PExtVolume;
  Descriptor: array[0..MaximumDescriptorSize - 1] of Byte;
  Bits: TGroupBitmap;
  Index: LongWord;
begin
  Ext := PExtVolume(Volume^.DriverData);
  InodeNumber := 0;
  Result := ReadGroupDescriptor(Volume, Group, @Descriptor[0]);
  if Result <> StatusSuccess then
    Exit;
  if DescriptorValue(Ext, @Descriptor[0], DescriptorOffsetFreeInodesLow, DescriptorOffsetFreeInodesHigh, False) = 0 then
    Exit(StatusNoSpace);
  Result := OpenGroupBitmap(Volume, Group, True, Bits);
  if Result <> StatusSuccess then
    Exit;

  { The reserved inodes at the start of group 0 are never handed out. }
  Index := 0;
  if Group = 0 then
    Index := Ext^.FirstNonReservedInode - 1;
  while (Index < Ext^.InodesPerGroup) and BitIsSet(Bits.Bitmap, Index) do
    Inc(Index);
  if Index >= Ext^.InodesPerGroup then
  begin
    CloseGroupBitmap(Bits);
    Exit(StatusNoSpace);
  end;

  TakeInode(Ext, Bits, Index, IsDirectory);
  Result := SaveGroupBitmap(Volume, Bits);
  InodeNumber := Group * Ext^.InodesPerGroup + Index + 1;
end;

function AllocateInode(Volume: PVolume; PreferredGroup: LongWord; IsDirectory: Boolean;
  out InodeNumber: LongWord): TFileSystemStatus;
var
  Ext: PExtVolume;
  Attempt: LongWord;
  Group: LongWord;
  SawDamagedGroup: Boolean;
begin
  Ext := PExtVolume(Volume^.DriverData);
  InodeNumber := 0;
  SawDamagedGroup := False;
  if Ext^.FreeInodeCount = 0 then
    Exit(StatusNoSpace);

  for Attempt := 0 to Ext^.GroupCount - 1 do
  begin
    Group := (PreferredGroup + Attempt) mod Ext^.GroupCount;
    Result := TryAllocateInodeInGroup(Volume, Group, IsDirectory, InodeNumber);
    if Result = StatusSuccess then
    begin
      Dec(Ext^.FreeInodeCount);
      Ext^.SuperblockNeedsWriting := True;
      Exit;
    end;
    if Result = StatusCorrupted then
      SawDamagedGroup := True
    else if Result <> StatusNoSpace then
      Exit;
  end;
  if SawDamagedGroup then
    Result := StatusCorrupted
  else
    Result := StatusNoSpace;
end;

function InodeNumberIsValid(Ext: PExtVolume; InodeNumber: LongWord): Boolean;
begin
  Result := (InodeNumber <> 0) and (QWord(InodeNumber) <= QWord(Ext^.InodesPerGroup) * Ext^.GroupCount);
end;

function FreeInode(Volume: PVolume; InodeNumber: LongWord; IsDirectory: Boolean): TFileSystemStatus;
var
  Ext: PExtVolume;
  Bits: TGroupBitmap;
  Index: LongWord;
begin
  Ext := PExtVolume(Volume^.DriverData);
  if not InodeNumberIsValid(Ext, InodeNumber) then
    Exit(StatusCorrupted);
  Index := (InodeNumber - 1) mod Ext^.InodesPerGroup;
  Result := OpenGroupBitmap(Volume, GroupOfInode(Ext, InodeNumber), True, Bits);
  if Result <> StatusSuccess then
    Exit;
  if not BitIsSet(Bits.Bitmap, Index) then
  begin
    CloseGroupBitmap(Bits);
    Exit;
  end;
  SetBit(Bits.Bitmap, Index, False);
  ChangeDescriptorCount(Ext, Bits, DescriptorOffsetFreeInodesLow, DescriptorOffsetFreeInodesHigh, 1);
  if IsDirectory then
    ChangeDescriptorCount(Ext, Bits, DescriptorOffsetUsedDirectoriesLow, DescriptorOffsetUsedDirectoriesHigh, -1);
  Result := SaveGroupBitmap(Volume, Bits);
  if Ext^.FreeInodeCount < High(LongWord) then
    Inc(Ext^.FreeInodeCount);
  Ext^.SuperblockNeedsWriting := True;
end;

function ClaimInode(Volume: PVolume; InodeNumber: LongWord; IsDirectory: Boolean): TFileSystemStatus;
var
  Ext: PExtVolume;
  Bits: TGroupBitmap;
  Index: LongWord;
begin
  Ext := PExtVolume(Volume^.DriverData);
  if not InodeNumberIsValid(Ext, InodeNumber) then
    Exit(StatusCorrupted);
  Index := (InodeNumber - 1) mod Ext^.InodesPerGroup;
  Result := OpenGroupBitmap(Volume, GroupOfInode(Ext, InodeNumber), True, Bits);
  if Result <> StatusSuccess then
    Exit;
  if BitIsSet(Bits.Bitmap, Index) then
  begin
    CloseGroupBitmap(Bits);
    Exit;
  end;
  TakeInode(Ext, Bits, Index, IsDirectory);
  Result := SaveGroupBitmap(Volume, Bits);
  if Ext^.FreeInodeCount > 0 then
    Dec(Ext^.FreeInodeCount);
  Ext^.SuperblockNeedsWriting := True;
end;

function InodeIsInUse(Volume: PVolume; InodeNumber: LongWord; out InUse: Boolean): TFileSystemStatus;
var
  Ext: PExtVolume;
  Bits: TGroupBitmap;
begin
  Ext := PExtVolume(Volume^.DriverData);
  InUse := False;
  if not InodeNumberIsValid(Ext, InodeNumber) then
    Exit(StatusCorrupted);
  Result := OpenGroupBitmap(Volume, GroupOfInode(Ext, InodeNumber), True, Bits);
  if Result <> StatusSuccess then
    Exit;
  InUse := BitIsSet(Bits.Bitmap, (InodeNumber - 1) mod Ext^.InodesPerGroup);
  CloseGroupBitmap(Bits);
end;

end.
