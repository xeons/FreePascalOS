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
  ext metadata checksums: computing them for writing and checking them
  for reading.

  With "metadata_csum" every piece of metadata carries a CRC32C seeded
  from the volume's checksum seed (the CRC32C of the volume UUID, or a
  stored seed); per-inode structures (the inode itself, directory,
  extent and extended attribute blocks) are seeded further with the
  inode number and generation (attribute blocks with their block
  number). Volumes with only the older "gdt_csum" feature protect group
  descriptors with a CRC16.

  Everything read is checked where it is read; a mismatch makes the
  read StatusCorrupted.
}
unit FileSystem.Ext.Checksums;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Ext.Structures,
  FileSystem.Ext.Volume;

function Crc32cOfLongWord(Seed: LongWord; Value: LongWord): LongWord;

{ --- Superblock --- }
function SuperblockChecksumOf(Superblock: PByte): LongWord;
{ The superblock's checksum is right (always, without metadata
  checksums). }
function SuperblockChecksumIsValid(Superblock: PByte): Boolean;

{ --- Inodes and their blocks --- }
function InodeChecksumSeed(Ext: PExtVolume; InodeNumber: LongWord; Generation: LongWord): LongWord;
procedure UpdateInodeChecksum(Ext: PExtVolume; InodeNumber: LongWord; InodeBytes: PByte);
{ An inode's checksum is right, or the inode was never used (all
  zeros), or the volume has no metadata checksums. }
function InodeChecksumIsValid(Ext: PExtVolume; InodeNumber: LongWord; InodeBytes: PByte): Boolean;
{ Checksum of a block owned by Node (directory leaf or extent block):
  the CRC32C, seeded per inode, of the first ByteCount bytes. }
function NodeBlockChecksum(Node: PExtNode; Data: PByte; ByteCount: QWord): LongWord;

{ --- Group descriptors --- }
function GroupDescriptorChecksum(Ext: PExtVolume; Group: LongWord; Descriptor: PByte): Word;
function GroupDescriptorChecksumIsValid(Ext: PExtVolume; Group: LongWord; Descriptor: PByte): Boolean;

{ --- Bitmaps --- }
{ Bitmap checksums cover clusters (or inodes) per group, in bytes. }
procedure UpdateBitmapChecksum(Ext: PExtVolume; Descriptor: PByte; Bitmap: PByte;
  ByteCount: LongWord; LowOffset, HighOffset: Integer);
{ The block bitmap (IsInodeBitmap False) or inode bitmap of a group,
  as read, matches the checksum its descriptor holds; a bitmap the
  group marks as never written is taken as it is. }
function BitmapChecksumIsValid(Ext: PExtVolume; Descriptor: PByte; Bitmap: PByte;
  IsInodeBitmap: Boolean): Boolean;

{ --- Extended attribute blocks --- }
function AttributeBlockChecksumIsValid(Ext: PExtVolume; Block: QWord; Data: PByte): Boolean;
procedure UpdateAttributeBlockChecksum(Ext: PExtVolume; Block: QWord; Data: PByte);

implementation

uses
  Runtime.Memory,
  Runtime.Checksums;

const
  { The checksum of an extended attribute block, in its header. }
  AttributeBlockChecksumOffset = 16;

function Crc32cOfLongWord(Seed: LongWord; Value: LongWord): LongWord;
begin
  Result := Crc32cUpdate(Seed, @Value, 4);
end;

function SuperblockChecksumOf(Superblock: PByte): LongWord;
begin
  Result := Crc32cUpdate(Crc32InitialValue, Superblock, SuperblockChecksumOffset);
end;

function SuperblockChecksumIsValid(Superblock: PByte): Boolean;
begin
  if (PSuperblock(Superblock)^.FeatureReadOnlyCompatible and ReadOnlyCompatibleMetadataChecksum) = 0 then
    Exit(True);
  Result := PLongWord(Superblock + SuperblockChecksumOffset)^ = SuperblockChecksumOf(Superblock);
end;

function InodeChecksumSeed(Ext: PExtVolume; InodeNumber: LongWord; Generation: LongWord): LongWord;
begin
  Result := Crc32cOfLongWord(Crc32cOfLongWord(Ext^.ChecksumSeed, InodeNumber), Generation);
end;

{ The checksum's high half only exists when the extra inode area is
  large enough to hold it. }
function InodeHasChecksumHigh(Ext: PExtVolume; InodeBytes: PByte): Boolean;
begin
  Result := (Ext^.InodeSize > GoodOldInodeSize) and
    (GoodOldInodeSize + PWord(InodeBytes + InodeExtraSizeOffset)^ >= InodeChecksumHighOffset + 2);
end;

{ The inode checksum covers the whole inode with the checksum fields
  counted as zero. }
function ComputeInodeChecksum(Ext: PExtVolume; InodeNumber: LongWord; InodeBytes: PByte): LongWord;
var
  Inode: PInode;
  SavedLow, SavedHigh: Word;
  HasHigh: Boolean;
begin
  Inode := PInode(InodeBytes);
  HasHigh := InodeHasChecksumHigh(Ext, InodeBytes);
  SavedLow := Inode^.ChecksumLow;
  SavedHigh := 0;
  Inode^.ChecksumLow := 0;
  if HasHigh then
  begin
    SavedHigh := PWord(InodeBytes + InodeChecksumHighOffset)^;
    PWord(InodeBytes + InodeChecksumHighOffset)^ := 0;
  end;
  Result := Crc32cUpdate(InodeChecksumSeed(Ext, InodeNumber, Inode^.Generation), InodeBytes, Ext^.InodeSize);
  Inode^.ChecksumLow := SavedLow;
  if HasHigh then
    PWord(InodeBytes + InodeChecksumHighOffset)^ := SavedHigh;
end;

procedure UpdateInodeChecksum(Ext: PExtVolume; InodeNumber: LongWord; InodeBytes: PByte);
var
  Checksum: LongWord;
begin
  if not Ext^.HasMetadataChecksums then
    Exit;
  Checksum := ComputeInodeChecksum(Ext, InodeNumber, InodeBytes);
  PInode(InodeBytes)^.ChecksumLow := Word(Checksum and $FFFF);
  if InodeHasChecksumHigh(Ext, InodeBytes) then
    PWord(InodeBytes + InodeChecksumHighOffset)^ := Word(Checksum shr 16);
end;

function IsAllZero(Data: PByte; ByteCount: LongWord): Boolean;
var
  Index: LongWord;
begin
  for Index := 1 to ByteCount do
    if Data[Index - 1] <> 0 then
      Exit(False);
  Result := True;
end;

function InodeChecksumIsValid(Ext: PExtVolume; InodeNumber: LongWord; InodeBytes: PByte): Boolean;
var
  Checksum: LongWord;
begin
  if not Ext^.HasMetadataChecksums then
    Exit(True);
  Checksum := ComputeInodeChecksum(Ext, InodeNumber, InodeBytes);
  if InodeHasChecksumHigh(Ext, InodeBytes) then
    Result := (PInode(InodeBytes)^.ChecksumLow = Word(Checksum and $FFFF)) and
      (PWord(InodeBytes + InodeChecksumHighOffset)^ = Word(Checksum shr 16))
  else
    Result := PInode(InodeBytes)^.ChecksumLow = Word(Checksum and $FFFF);
  if not Result then
    Result := IsAllZero(InodeBytes, Ext^.InodeSize);
end;

function NodeBlockChecksum(Node: PExtNode; Data: PByte; ByteCount: QWord): LongWord;
var
  Ext: PExtVolume;
begin
  Ext := ExtVolumeOf(@Node^.Common);
  Result := Crc32cUpdate(InodeChecksumSeed(Ext, Node^.InodeNumber, InodeRecord(Node)^.Generation),
    Data, ByteCount);
end;

function GroupDescriptorChecksum(Ext: PExtVolume; Group: LongWord; Descriptor: PByte): Word;
var
  Crc32Value: LongWord;
  Crc16Value: Word;
  Zero: Word;
  AfterChecksum: LongWord;
begin
  Zero := 0;
  AfterChecksum := DescriptorOffsetChecksum + 2;
  if Ext^.HasMetadataChecksums then
  begin
    Crc32Value := Crc32cOfLongWord(Ext^.ChecksumSeed, Group);
    Crc32Value := Crc32cUpdate(Crc32Value, Descriptor, DescriptorOffsetChecksum);
    Crc32Value := Crc32cUpdate(Crc32Value, @Zero, 2);
    if AfterChecksum < Ext^.DescriptorSize then
      Crc32Value := Crc32cUpdate(Crc32Value, Descriptor + AfterChecksum, Ext^.DescriptorSize - AfterChecksum);
    Result := Word(Crc32Value and $FFFF);
  end
  else
  begin
    Crc16Value := Crc16Update($FFFF, @Ext^.Uuid[0], 16);
    Crc16Value := Crc16Update(Crc16Value, @Group, 4);
    Crc16Value := Crc16Update(Crc16Value, Descriptor, DescriptorOffsetChecksum);
    if HasIncompatibleFeature(Ext, Incompatible64Bit) and (AfterChecksum < Ext^.DescriptorSize) then
      Crc16Value := Crc16Update(Crc16Value, Descriptor + AfterChecksum, Ext^.DescriptorSize - AfterChecksum);
    Result := Crc16Value;
  end;
end;

function GroupDescriptorChecksumIsValid(Ext: PExtVolume; Group: LongWord; Descriptor: PByte): Boolean;
begin
  if not (Ext^.HasMetadataChecksums or Ext^.HasGroupDescriptorChecksums) then
    Exit(True);
  Result := PWord(Descriptor + DescriptorOffsetChecksum)^ = GroupDescriptorChecksum(Ext, Group, Descriptor);
end;

procedure UpdateBitmapChecksum(Ext: PExtVolume; Descriptor: PByte; Bitmap: PByte;
  ByteCount: LongWord; LowOffset, HighOffset: Integer);
var
  Checksum: LongWord;
begin
  if not Ext^.HasMetadataChecksums then
    Exit;
  Checksum := Crc32cUpdate(Ext^.ChecksumSeed, Bitmap, ByteCount);
  PWord(Descriptor + LowOffset)^ := Word(Checksum and $FFFF);
  if Ext^.DescriptorSize >= MaximumDescriptorSize then
    PWord(Descriptor + HighOffset)^ := Word(Checksum shr 16);
end;

function BitmapChecksumIsValid(Ext: PExtVolume; Descriptor: PByte; Bitmap: PByte;
  IsInodeBitmap: Boolean): Boolean;
var
  Expected: array[0..MaximumDescriptorSize - 1] of Byte;
  UninitializedFlag: Word;
  ByteCount: LongWord;
  LowOffset, HighOffset: Integer;
begin
  if not Ext^.HasMetadataChecksums then
    Exit(True);
  if IsInodeBitmap then
  begin
    UninitializedFlag := GroupFlagInodesUninitialized;
    ByteCount := Ext^.InodesPerGroup div 8;
    LowOffset := DescriptorOffsetInodeBitmapChecksumLow;
    HighOffset := DescriptorOffsetInodeBitmapChecksumHigh;
  end
  else
  begin
    UninitializedFlag := GroupFlagBlocksUninitialized;
    ByteCount := Ext^.ClustersPerGroup div 8;
    LowOffset := DescriptorOffsetBlockBitmapChecksumLow;
    HighOffset := DescriptorOffsetBlockBitmapChecksumHigh;
  end;
  if (PWord(Descriptor + DescriptorOffsetFlags)^ and UninitializedFlag) <> 0 then
    Exit(True);
  FillMemory(@Expected[0], SizeOf(Expected), 0);
  UpdateBitmapChecksum(Ext, @Expected[0], Bitmap, ByteCount, LowOffset, HighOffset);
  Result := PWord(Descriptor + LowOffset)^ = PWord(@Expected[LowOffset])^;
  if Ext^.DescriptorSize >= MaximumDescriptorSize then
    Result := Result and (PWord(Descriptor + HighOffset)^ = PWord(@Expected[HighOffset])^);
end;

function AttributeBlockChecksum(Ext: PExtVolume; Block: QWord; Data: PByte): LongWord;
var
  Saved: LongWord;
  BlockBytes: QWord;
begin
  Saved := PLongWord(Data + AttributeBlockChecksumOffset)^;
  PLongWord(Data + AttributeBlockChecksumOffset)^ := 0;
  BlockBytes := Block;
  Result := Crc32cUpdate(Crc32cUpdate(Ext^.ChecksumSeed, @BlockBytes, 8), Data, Ext^.BlockSize);
  PLongWord(Data + AttributeBlockChecksumOffset)^ := Saved;
end;

function AttributeBlockChecksumIsValid(Ext: PExtVolume; Block: QWord; Data: PByte): Boolean;
begin
  if not Ext^.HasMetadataChecksums then
    Exit(True);
  Result := PLongWord(Data + AttributeBlockChecksumOffset)^ = AttributeBlockChecksum(Ext, Block, Data);
end;

procedure UpdateAttributeBlockChecksum(Ext: PExtVolume; Block: QWord; Data: PByte);
begin
  if Ext^.HasMetadataChecksums then
    PLongWord(Data + AttributeBlockChecksumOffset)^ := AttributeBlockChecksum(Ext, Block, Data);
end;

end.
