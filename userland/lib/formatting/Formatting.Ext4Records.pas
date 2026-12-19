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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  ext4's on-disk records as a new volume has them: the superblock (and
  the copies in other groups), the 64-byte group descriptors, and the
  metadata checksums (CRC-32C) over them, the bitmaps and the inodes.

  The features are those the system's ext4 driver reads and writes:
  has_journal, ext_attr, dir_index; filetype, extent, 64bit, flex_bg;
  sparse_super, large_file, huge_file, dir_nlink, extra_isize and
  metadata_csum. There is no resize_inode: growing the volume later
  moves what follows the descriptor blocks (Formatting.Resizing).
}
unit Formatting.Ext4Records;

{$mode objfpc}{$H+}
{$pointermath on}

interface

uses
  Formatting.Identifiers,
  Formatting.Ext4Layout;

const
  Ext4SuperblockOffset = 1024;
  Ext4SuperblockSize = 1024;
  Ext4Magic = $EF53;

  Ext4CompatibleHasJournal = $0004;
  Ext4CompatibleExtendedAttributes = $0008;
  Ext4CompatibleDirectoryIndex = $0020;
  Ext4IncompatibleFileType = $0002;
  Ext4IncompatibleExtents = $0040;
  Ext4Incompatible64Bit = $0080;
  Ext4IncompatibleFlexGroups = $0200;
  Ext4ReadOnlySparseSuper = $0001;
  Ext4ReadOnlyLargeFile = $0002;
  Ext4ReadOnlyHugeFile = $0008;
  Ext4ReadOnlyDirectoryLinks = $0020;
  Ext4ReadOnlyExtraInodeSize = $0040;
  Ext4ReadOnlyMetadataChecksum = $0400;

  Ext4GroupInodeTableZeroed = $0004;

  Ext4InodeExtentsFlag = $00080000;
  Ext4ExtraInodeSize = 32;

  Ext4RootInode = 2;
  Ext4JournalInode = 8;
  Ext4LostAndFoundInode = 11;

type
  { What the superblock says beyond the geometry. }
  TExt4VolumeFacts = record
    Uuid: TVolumeUuid;
    HashSeed: TVolumeUuid;
    VolumeLabel: string;
    Time: Int64;
    FreeBlocks: QWord;
    FreeInodes: LongWord;
    HasJournal: Boolean;
    { The journal inode's i_block and size, kept in the superblock. }
    JournalBlockMap: array[0..14] of LongWord;
    JournalSizeInBytes: QWord;
  end;

  TExt4GroupFacts = record
    BlockBitmap: QWord;
    InodeBitmap: QWord;
    InodeTable: QWord;
    FreeBlocks: LongWord;
    FreeInodes: LongWord;
    UsedDirectories: LongWord;
    UnusedInodes: LongWord;
    Flags: Word;
    BlockBitmapChecksum: LongWord;
    InodeBitmapChecksum: LongWord;
  end;

{ The seed every metadata checksum starts from: CRC-32C of the UUID. }
function Ext4ChecksumSeed(const Uuid: TVolumeUuid): LongWord;
{ The superblock (Ext4SuperblockSize bytes) of the copy in Group. }
procedure BuildExt4Superblock(const Geometry: TExt4Geometry; const Facts: TExt4VolumeFacts;
  Group: LongWord; Buffer: PByte);
{ Group's descriptor (Ext4DescriptorSize bytes), with its checksum. }
procedure BuildExt4Descriptor(const Facts: TExt4GroupFacts; Seed: LongWord; Group: LongWord; Buffer: PByte);
{ The checksum of a bitmap of Count bytes. }
function Ext4BitmapChecksum(Seed: LongWord; Bitmap: PByte; Count: LongWord): LongWord;
{ The seed of an inode's own checksums (inode, directory blocks, extent
  blocks): the volume's seed over its number and generation. }
function Ext4InodeSeed(Seed: LongWord; Inode, Generation: LongWord): LongWord;
{ Puts the checksum into an inode record of Ext4InodeSize bytes. }
procedure SealExt4Inode(Seed: LongWord; Inode: LongWord; Buffer: PByte);

implementation

uses
  Formatting.Bytes,
  Formatting.Crc32c;

const
  SuperblockChecksumOffset = $3FC;
  DescriptorChecksumOffset = $1E;
  InodeChecksumLowOffset = $7C;
  InodeChecksumHighOffset = $82;
  InodeGenerationOffset = $64;

function Ext4ChecksumSeed(const Uuid: TVolumeUuid): LongWord;
begin
  Result := Crc32cContinue($FFFFFFFF, @Uuid[0], SizeOf(Uuid));
end;

procedure BuildExt4Superblock(const Geometry: TExt4Geometry; const Facts: TExt4VolumeFacts;
  Group: LongWord; Buffer: PByte);
var
  Compatible: LongWord;
  Index: Integer;
begin
  FillChar(Buffer^, Ext4SuperblockSize, 0);
  PutLittle32(Buffer, $00, Geometry.InodesPerGroup * Geometry.GroupCount);
  PutLittle32(Buffer, $04, LongWord(Geometry.BlockCount));
  PutLittle32(Buffer, $08, LongWord(Geometry.ReservedBlocks));
  PutLittle32(Buffer, $0C, LongWord(Facts.FreeBlocks));
  PutLittle32(Buffer, $10, Facts.FreeInodes);
  PutLittle32(Buffer, $14, Geometry.FirstDataBlock);
  PutLittle32(Buffer, $18, Geometry.LogBlockSize);
  PutLittle32(Buffer, $1C, Geometry.LogBlockSize);
  PutLittle32(Buffer, $20, Geometry.BlocksPerGroup);
  PutLittle32(Buffer, $24, Geometry.BlocksPerGroup);
  PutLittle32(Buffer, $28, Geometry.InodesPerGroup);
  PutLittle32(Buffer, $30, LongWord(Facts.Time));
  PutLittle16(Buffer, $36, $FFFF);           { no check by mount count }
  PutLittle16(Buffer, $38, Ext4Magic);
  PutLittle16(Buffer, $3A, 1);               { cleanly unmounted }
  PutLittle16(Buffer, $3C, 1);               { on errors: continue }
  PutLittle32(Buffer, $40, LongWord(Facts.Time));
  PutLittle32(Buffer, $4C, 1);               { dynamic revision }
  PutLittle32(Buffer, $54, Ext4FirstInode);
  PutLittle16(Buffer, $58, Ext4InodeSize);
  PutLittle16(Buffer, $5A, Word(Group));
  Compatible := Ext4CompatibleExtendedAttributes or Ext4CompatibleDirectoryIndex;
  if Facts.HasJournal then
    Compatible := Compatible or Ext4CompatibleHasJournal;
  PutLittle32(Buffer, $5C, Compatible);
  PutLittle32(Buffer, $60, Ext4IncompatibleFileType or Ext4IncompatibleExtents or
    Ext4Incompatible64Bit or Ext4IncompatibleFlexGroups);
  PutLittle32(Buffer, $64, Ext4ReadOnlySparseSuper or Ext4ReadOnlyLargeFile or Ext4ReadOnlyHugeFile or
    Ext4ReadOnlyDirectoryLinks or Ext4ReadOnlyExtraInodeSize or Ext4ReadOnlyMetadataChecksum);
  Move(Facts.Uuid[0], Buffer[$68], 16);
  PutText(Buffer, $78, Facts.VolumeLabel, 16, 0);
  if Facts.HasJournal then
    PutLittle32(Buffer, $E0, Ext4JournalInode);
  Move(Facts.HashSeed[0], Buffer[$EC], 16);
  Buffer[$FC] := 1;                          { half MD4 names hash }
  if Facts.HasJournal then
  begin
    Buffer[$FD] := 1;                        { journal inode blocks kept }
    for Index := 0 to 14 do
      PutLittle32(Buffer, $10C + 4 * Index, Facts.JournalBlockMap[Index]);
    PutLittle32(Buffer, $10C + 4 * 15, LongWord(Facts.JournalSizeInBytes shr 32));
    PutLittle32(Buffer, $10C + 4 * 16, LongWord(Facts.JournalSizeInBytes));
  end;
  PutLittle16(Buffer, $FE, Ext4DescriptorSize);
  PutLittle32(Buffer, $100, $000C);          { user extended attributes, ACLs }
  PutLittle32(Buffer, $108, LongWord(Facts.Time));
  PutLittle32(Buffer, $150, LongWord(Geometry.BlockCount shr 32));
  PutLittle32(Buffer, $154, LongWord(Geometry.ReservedBlocks shr 32));
  PutLittle32(Buffer, $158, LongWord(Facts.FreeBlocks shr 32));
  PutLittle16(Buffer, $15C, Ext4ExtraInodeSize);
  PutLittle16(Buffer, $15E, Ext4ExtraInodeSize);
  PutLittle32(Buffer, $160, $0001);          { names hashed as signed chars }
  Buffer[$174] := Ext4FlexGroupShift;
  Buffer[$175] := 1;                         { checksums are CRC-32C }
  PutLittle32(Buffer, SuperblockChecksumOffset,
    Crc32cContinue($FFFFFFFF, Buffer, SuperblockChecksumOffset));
end;

procedure BuildExt4Descriptor(const Facts: TExt4GroupFacts; Seed: LongWord; Group: LongWord; Buffer: PByte);
var
  Checksum: LongWord;
begin
  FillChar(Buffer^, Ext4DescriptorSize, 0);
  PutLittle32(Buffer, $00, LongWord(Facts.BlockBitmap));
  PutLittle32(Buffer, $04, LongWord(Facts.InodeBitmap));
  PutLittle32(Buffer, $08, LongWord(Facts.InodeTable));
  PutLittle16(Buffer, $0C, Word(Facts.FreeBlocks));
  PutLittle16(Buffer, $0E, Word(Facts.FreeInodes));
  PutLittle16(Buffer, $10, Word(Facts.UsedDirectories));
  PutLittle16(Buffer, $12, Facts.Flags);
  PutLittle16(Buffer, $18, Word(Facts.BlockBitmapChecksum));
  PutLittle16(Buffer, $1A, Word(Facts.InodeBitmapChecksum));
  PutLittle16(Buffer, $1C, Word(Facts.UnusedInodes));
  PutLittle32(Buffer, $20, LongWord(Facts.BlockBitmap shr 32));
  PutLittle32(Buffer, $24, LongWord(Facts.InodeBitmap shr 32));
  PutLittle32(Buffer, $28, LongWord(Facts.InodeTable shr 32));
  PutLittle16(Buffer, $2C, Word(Facts.FreeBlocks shr 16));
  PutLittle16(Buffer, $2E, Word(Facts.FreeInodes shr 16));
  PutLittle16(Buffer, $30, Word(Facts.UsedDirectories shr 16));
  PutLittle16(Buffer, $32, Word(Facts.UnusedInodes shr 16));
  PutLittle16(Buffer, $38, Word(Facts.BlockBitmapChecksum shr 16));
  PutLittle16(Buffer, $3A, Word(Facts.InodeBitmapChecksum shr 16));
  { The checksum field counts as zero, as it is now. }
  Checksum := Crc32cContinueLittle32(Seed, Group);
  Checksum := Crc32cContinue(Checksum, Buffer, Ext4DescriptorSize);
  PutLittle16(Buffer, DescriptorChecksumOffset, Word(Checksum));
end;

function Ext4BitmapChecksum(Seed: LongWord; Bitmap: PByte; Count: LongWord): LongWord;
begin
  Result := Crc32cContinue(Seed, Bitmap, Count);
end;

function Ext4InodeSeed(Seed: LongWord; Inode, Generation: LongWord): LongWord;
begin
  Result := Crc32cContinueLittle32(Crc32cContinueLittle32(Seed, Inode), Generation);
end;

procedure SealExt4Inode(Seed: LongWord; Inode: LongWord; Buffer: PByte);
var
  Checksum: LongWord;
begin
  PutLittle16(Buffer, InodeChecksumLowOffset, 0);
  PutLittle16(Buffer, InodeChecksumHighOffset, 0);
  Checksum := Ext4InodeSeed(Seed, Inode, GetLittle32(Buffer, InodeGenerationOffset));
  Checksum := Crc32cContinue(Checksum, Buffer, Ext4InodeSize);
  PutLittle16(Buffer, InodeChecksumLowOffset, Word(Checksum));
  PutLittle16(Buffer, InodeChecksumHighOffset, Word(Checksum shr 16));
end;

end.
