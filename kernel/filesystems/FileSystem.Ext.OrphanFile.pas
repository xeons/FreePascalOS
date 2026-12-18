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
  The ext4 orphan file (feature orphan_file): a file (named by the
  superblock) whose blocks are arrays of inode numbers, the orphans,
  instead of the classic list through the inodes. Each block ends in a
  tail: a magic number and the block's checksum (CRC32C seeded with the
  file's inode number and generation and the block's number on the
  volume). While any slot is used, the superblock carries the
  orphan_present feature, so other systems know to look.

  The file is checked when the volume is mounted for writing; a damaged
  one is not used (orphans then go on the classic list).
}
unit FileSystem.Ext.OrphanFile;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types,
  FileSystem.Ext.Volume;

const
  CompatibleOrphanFile = $1000;
  ReadOnlyCompatibleOrphanPresent = $10000;

{ Opens the orphan file of a volume that has one (Ext^.OrphanFile; nil
  if it has none or it is damaged, said by Reason). }
function OpenOrphanFile(Volume: PVolume; out Reason: PChar): TFileSystemStatus;
procedure CloseOrphanFile(Volume: PVolume);
function OrphanFileIsOpen(Volume: PVolume): Boolean;

{ How many slots the file has. }
function OrphanSlotCount(Volume: PVolume): LongWord;
function ReadOrphanSlot(Volume: PVolume; Slot: LongWord; out InodeNumber: LongWord): TFileSystemStatus;
{ Puts InodeNumber (0: frees the slot) in Slot; the orphan_present
  feature follows whether any slot is used. }
function WriteOrphanSlot(Volume: PVolume; Slot: LongWord; InodeNumber: LongWord): TFileSystemStatus;
{ A free slot, or StatusNoSpace. }
function FindFreeOrphanSlot(Volume: PVolume; out Slot: LongWord): TFileSystemStatus;

implementation

uses
  Runtime.Memory,
  Runtime.Checksums,
  Memory.KernelHeap,
  FileSystem.Ext.Structures,
  FileSystem.Ext.Checksums,
  FileSystem.Ext.Blocks;

const
  SuperblockOrphanFileInodeOffset = $280;
  OrphanBlockMagic = $0B10CA04;
  OrphanTailSize = 8;
  { Larger orphan files are refused (mke2fs makes them up to 8 MiB). }
  MaximumOrphanFileBlocks = 65536;

type
  TOrphanFile = record
    Node: TExtNode;
    BlockCount: LongWord;
    { Where each block is on the volume. }
    Blocks: PQWord;
    { Slots in use. }
    Used: LongWord;
  end;
  POrphanFile = ^TOrphanFile;

function OrphanFileOf(Volume: PVolume): POrphanFile;
begin
  Result := POrphanFile(PExtVolume(Volume^.DriverData)^.OrphanFile);
end;

function OrphanFileIsOpen(Volume: PVolume): Boolean;
begin
  Result := OrphanFileOf(Volume) <> nil;
end;

function SlotsPerBlock(Ext: PExtVolume): LongWord;
begin
  Result := LongWord((Ext^.BlockSize - OrphanTailSize) div 4);
end;

function OrphanSlotCount(Volume: PVolume): LongWord;
var
  OrphanFile: POrphanFile;
begin
  OrphanFile := OrphanFileOf(Volume);
  if OrphanFile = nil then
    Exit(0);
  Result := OrphanFile^.BlockCount * SlotsPerBlock(PExtVolume(Volume^.DriverData));
end;

function OrphanBlockChecksum(Volume: PVolume; OrphanFile: POrphanFile; Block: QWord; Data: PByte): LongWord;
var
  Ext: PExtVolume;
  Value: LongWord;
begin
  Ext := PExtVolume(Volume^.DriverData);
  Value := OrphanFile^.Node.InodeNumber;
  Result := Crc32cUpdate(Ext^.ChecksumSeed, @Value, 4);
  Value := InodeRecord(@OrphanFile^.Node)^.Generation;
  Result := Crc32cUpdate(Result, @Value, 4);
  Result := Crc32cUpdate(Result, @Block, 8);
  Result := Crc32cUpdate(Result, Data, SlotsPerBlock(Ext) * 4);
end;

function OrphanBlockIsValid(Volume: PVolume; OrphanFile: POrphanFile; Block: QWord; Data: PByte): Boolean;
var
  Ext: PExtVolume;
  Tail: PLongWord;
begin
  Ext := PExtVolume(Volume^.DriverData);
  Tail := PLongWord(Data + Ext^.BlockSize - OrphanTailSize);
  Result := Tail[0] = OrphanBlockMagic;
  if Result and Ext^.HasMetadataChecksums then
    Result := Tail[1] = OrphanBlockChecksum(Volume, OrphanFile, Block, Data);
end;

{ Sets or clears orphan_present in the superblock. }
function SetOrphanPresent(Volume: PVolume; Present: Boolean): TFileSystemStatus;
var
  Ext: PExtVolume;
  Buffer: array[0..SuperblockSize - 1] of Byte;
  Superblock: PSuperblock;
begin
  Ext := PExtVolume(Volume^.DriverData);
  if Present = ((Ext^.FeatureReadOnlyCompatible and ReadOnlyCompatibleOrphanPresent) <> 0) then
    Exit(StatusSuccess);
  if not ExtRead(Volume, SuperblockOffset, SuperblockSize, @Buffer[0]) then
    Exit(StatusIoError);
  Superblock := PSuperblock(@Buffer[0]);
  if Present then
    Superblock^.FeatureReadOnlyCompatible := Superblock^.FeatureReadOnlyCompatible or ReadOnlyCompatibleOrphanPresent
  else
    Superblock^.FeatureReadOnlyCompatible :=
      Superblock^.FeatureReadOnlyCompatible and not ReadOnlyCompatibleOrphanPresent;
  if Ext^.HasMetadataChecksums then
    PLongWord(@Buffer[SuperblockChecksumOffset])^ := SuperblockChecksumOf(@Buffer[0]);
  if not ExtWriteMetadata(Volume, SuperblockOffset, SuperblockSize, @Buffer[0]) then
    Exit(StatusIoError);
  Ext^.FeatureReadOnlyCompatible := Superblock^.FeatureReadOnlyCompatible;
  Result := StatusSuccess;
end;

procedure FreeOrphanFile(OrphanFile: POrphanFile);
begin
  if OrphanFile = nil then
    Exit;
  FreeKernelMemory(OrphanFile^.Blocks);
  FreeKernelMemory(OrphanFile);
end;

{ Maps and checks every block, and counts the slots in use. }
function CheckOrphanBlocks(Volume: PVolume; OrphanFile: POrphanFile; out Reason: PChar): TFileSystemStatus;
var
  Ext: PExtVolume;
  Data: PByte;
  Index: LongWord;
  Slot: LongWord;
begin
  Ext := PExtVolume(Volume^.DriverData);
  Reason := 'the orphan file is damaged';
  Data := PByte(AllocateKernelMemory(Ext^.BlockSize));
  if Data = nil then
    Exit(StatusOutOfMemory);
  Result := StatusSuccess;
  Index := 0;
  while (Result = StatusSuccess) and (Index < OrphanFile^.BlockCount) do
  begin
    Result := MapLogicalBlock(@OrphanFile^.Node, Index, OrphanFile^.Blocks[Index]);
    if (Result = StatusSuccess) and (OrphanFile^.Blocks[Index] = 0) then
      Result := StatusCorrupted;
    if (Result = StatusSuccess) and
       not ExtRead(Volume, OrphanFile^.Blocks[Index] * Ext^.BlockSize, Ext^.BlockSize, Data) then
      Result := StatusIoError;
    if (Result = StatusSuccess) and not OrphanBlockIsValid(Volume, OrphanFile, OrphanFile^.Blocks[Index], Data) then
      Result := StatusCorrupted;
    if Result = StatusSuccess then
      for Slot := 0 to SlotsPerBlock(Ext) - 1 do
        if PLongWord(Data)[Slot] <> 0 then
          Inc(OrphanFile^.Used);
    Inc(Index);
  end;
  FreeKernelMemory(Data);
end;

function OpenOrphanFile(Volume: PVolume; out Reason: PChar): TFileSystemStatus;
var
  Ext: PExtVolume;
  InodeNumber: LongWord;
  OrphanFile: POrphanFile;
  Size: QWord;
begin
  Ext := PExtVolume(Volume^.DriverData);
  Reason := nil;
  Ext^.OrphanFile := nil;
  if (Ext^.FeatureCompatible and CompatibleOrphanFile) = 0 then
    Exit(StatusSuccess);
  if not ExtRead(Volume, SuperblockOffset + SuperblockOrphanFileInodeOffset, 4, @InodeNumber) then
    Exit(StatusIoError);
  Reason := 'the orphan file is damaged';
  if (InodeNumber = 0) or (QWord(InodeNumber) > QWord(Ext^.InodesPerGroup) * Ext^.GroupCount) then
    Exit(StatusCorrupted);
  OrphanFile := POrphanFile(AllocateZeroedKernelMemory(SizeOf(TOrphanFile)));
  if OrphanFile = nil then
    Exit(StatusOutOfMemory);
  OrphanFile^.Node.Common.Volume := Volume;
  OrphanFile^.Node.InodeNumber := InodeNumber;
  Result := ReadInodeBytes(Volume, InodeNumber, @OrphanFile^.Node.InodeBytes[0]);
  Size := InodeSize(InodeRecord(@OrphanFile^.Node)^);
  if (Result = StatusSuccess) and
     (((InodeRecord(@OrphanFile^.Node)^.Mode and ModeTypeMask) <> ModeTypeRegular) or (Size = 0) or
      ((Size mod Ext^.BlockSize) <> 0) or (Size div Ext^.BlockSize > MaximumOrphanFileBlocks)) then
    Result := StatusCorrupted;
  if Result = StatusSuccess then
  begin
    RefreshNodeInformation(@OrphanFile^.Node);
    OrphanFile^.BlockCount := LongWord(Size div Ext^.BlockSize);
    OrphanFile^.Blocks := PQWord(AllocateKernelMemory(QWord(OrphanFile^.BlockCount) * SizeOf(QWord)));
    if OrphanFile^.Blocks = nil then
      Result := StatusOutOfMemory
    else
      Result := CheckOrphanBlocks(Volume, OrphanFile, Reason);
  end;
  if Result <> StatusSuccess then
  begin
    FreeOrphanFile(OrphanFile);
    Exit;
  end;
  Ext^.OrphanFile := OrphanFile;
  Reason := nil;
end;

procedure CloseOrphanFile(Volume: PVolume);
begin
  if Volume^.DriverData = nil then
    Exit;
  FreeOrphanFile(OrphanFileOf(Volume));
  PExtVolume(Volume^.DriverData)^.OrphanFile := nil;
end;

{ Reads the block holding Slot. }
function LoadSlotBlock(Volume: PVolume; Slot: LongWord; out Data: PByte; out Block: QWord;
  out Index: LongWord): TFileSystemStatus;
var
  Ext: PExtVolume;
  OrphanFile: POrphanFile;
begin
  Ext := PExtVolume(Volume^.DriverData);
  OrphanFile := OrphanFileOf(Volume);
  Data := nil;
  Block := 0;
  Index := 0;
  if (OrphanFile = nil) or (Slot >= OrphanSlotCount(Volume)) then
    Exit(StatusCorrupted);
  Block := OrphanFile^.Blocks[Slot div SlotsPerBlock(Ext)];
  Index := Slot mod SlotsPerBlock(Ext);
  Data := PByte(AllocateKernelMemory(Ext^.BlockSize));
  if Data = nil then
    Exit(StatusOutOfMemory);
  if not ExtRead(Volume, Block * Ext^.BlockSize, Ext^.BlockSize, Data) then
    Result := StatusIoError
  else if not OrphanBlockIsValid(Volume, OrphanFile, Block, Data) then
    Result := StatusCorrupted
  else
    Exit(StatusSuccess);
  FreeKernelMemory(Data);
  Data := nil;
end;

function ReadOrphanSlot(Volume: PVolume; Slot: LongWord; out InodeNumber: LongWord): TFileSystemStatus;
var
  Data: PByte;
  Block: QWord;
  Index: LongWord;
begin
  InodeNumber := 0;
  Result := LoadSlotBlock(Volume, Slot, Data, Block, Index);
  if Result <> StatusSuccess then
    Exit;
  InodeNumber := PLongWord(Data)[Index];
  FreeKernelMemory(Data);
end;

function WriteOrphanSlot(Volume: PVolume; Slot: LongWord; InodeNumber: LongWord): TFileSystemStatus;
var
  Ext: PExtVolume;
  OrphanFile: POrphanFile;
  Data: PByte;
  Block: QWord;
  Index: LongWord;
  Previous: LongWord;
begin
  Ext := PExtVolume(Volume^.DriverData);
  OrphanFile := OrphanFileOf(Volume);
  Result := LoadSlotBlock(Volume, Slot, Data, Block, Index);
  if Result <> StatusSuccess then
    Exit;
  Previous := PLongWord(Data)[Index];
  PLongWord(Data)[Index] := InodeNumber;
  if Ext^.HasMetadataChecksums then
    PLongWord(Data + Ext^.BlockSize - OrphanTailSize)[1] := OrphanBlockChecksum(Volume, OrphanFile, Block, Data);
  if not ExtWriteMetadata(Volume, Block * Ext^.BlockSize, Ext^.BlockSize, Data) then
    Result := StatusIoError;
  FreeKernelMemory(Data);
  if Result <> StatusSuccess then
    Exit;
  if (Previous = 0) and (InodeNumber <> 0) then
    Inc(OrphanFile^.Used)
  else if (Previous <> 0) and (InodeNumber = 0) and (OrphanFile^.Used > 0) then
    Dec(OrphanFile^.Used);
  Result := SetOrphanPresent(Volume, OrphanFile^.Used > 0);
end;

function FindFreeOrphanSlot(Volume: PVolume; out Slot: LongWord): TFileSystemStatus;
var
  Ext: PExtVolume;
  OrphanFile: POrphanFile;
  Data: PByte;
  BlockIndex: LongWord;
  Index: LongWord;
begin
  Ext := PExtVolume(Volume^.DriverData);
  OrphanFile := OrphanFileOf(Volume);
  Slot := 0;
  if OrphanFile = nil then
    Exit(StatusNoSpace);
  Data := PByte(AllocateKernelMemory(Ext^.BlockSize));
  if Data = nil then
    Exit(StatusOutOfMemory);
  Result := StatusNoSpace;
  BlockIndex := 0;
  while (Result = StatusNoSpace) and (BlockIndex < OrphanFile^.BlockCount) do
  begin
    if not ExtRead(Volume, OrphanFile^.Blocks[BlockIndex] * Ext^.BlockSize, Ext^.BlockSize, Data) then
      Result := StatusIoError
    else
      for Index := 0 to SlotsPerBlock(Ext) - 1 do
        if PLongWord(Data)[Index] = 0 then
        begin
          Slot := BlockIndex * SlotsPerBlock(Ext) + Index;
          Result := StatusSuccess;
          Break;
        end;
    Inc(BlockIndex);
  end;
  FreeKernelMemory(Data);
end;

end.
