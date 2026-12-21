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
  The resize bounds of an ext4 (or ext2/ext3) volume, from its
  superblock and group descriptors.

  MinimumBytes is a lower bound in the manner of resize2fs -P: enough
  groups for the inodes in use, and for the data blocks with the
  metadata of that many groups, plus room (5% and 4 MiB) for the extent
  blocks of moved data and the metadata flexible groups spread out. MinimumInPlaceBytes cuts
  off whole groups at the end that hold nothing but their own metadata
  (or that of other groups cut off with them). Growing in place is
  bounded by the groups the descriptor blocks (and resize_inode's
  reserved ones) can describe. Volumes with meta_bg are refused.
}
unit Formatting.Ext4Bounds;

{$mode objfpc}{$H+}
{$pointermath on}

interface

uses
  Formatting.Targets,
  Formatting.Bounds;

{ Superblock: the volume's 1024-byte superblock, already read. }
function GetExt4Bounds(Target: TBlockTarget; Superblock: PByte): TResizeBounds;

implementation

uses
  SysUtils,
  Formatting.Bytes,
  Formatting.Options,
  Formatting.Ext4Layout;

const
  Incompatible64Bit = $0080;
  IncompatibleMetaGroups = $0010;
  IncompatibleFlexGroups = $0200;
  ReadOnlySparseSuper = $0001;
  CompatibleResizeInode = $0010;

type
  TGroupRecord = record
    BlockBitmap, InodeBitmap, InodeTable: QWord;
    FreeBlocks, FreeInodes: QWord;
  end;

  TExt4Volume = record
    BlockSize, BlockCount, FirstDataBlock: QWord;
    BlocksPerGroup, InodesPerGroup, GroupCount: QWord;
    DescriptorSize, DescriptorsPerBlock, DescriptorBlocks, ReservedDescriptorBlocks: QWord;
    InodeTableBlocks, InodeCount: QWord;
    { Groups whose bitmaps and inode tables are packed together (1
      without flex_bg). }
    FlexGroupSize: QWord;
    Is64Bit, IsSparse: Boolean;
    Groups: array of TGroupRecord;
  end;

procedure ReadVolume(Target: TBlockTarget; Superblock: PByte; out Volume: TExt4Volume);
var
  Descriptors: array of Byte;
  Group: QWord;
  Descriptor: PByte;
begin
  Volume := Default(TExt4Volume);
  if (GetLittle32(Superblock, $60) and IncompatibleMetaGroups) <> 0 then
    raise EFormatError.Create('ext4 volumes with meta_bg are not measured');
  Volume.BlockSize := QWord(1024) shl (GetLittle32(Superblock, $18) and 15);
  Volume.Is64Bit := (GetLittle32(Superblock, $60) and Incompatible64Bit) <> 0;
  Volume.IsSparse := (GetLittle32(Superblock, $64) and ReadOnlySparseSuper) <> 0;
  Volume.BlockCount := GetLittle32(Superblock, $04);
  Volume.DescriptorSize := 32;
  if Volume.Is64Bit then
  begin
    Volume.BlockCount := Volume.BlockCount or (QWord(GetLittle32(Superblock, $150)) shl 32);
    Volume.DescriptorSize := GetLittle16(Superblock, $FE);
  end;
  Volume.FirstDataBlock := GetLittle32(Superblock, $14);
  Volume.BlocksPerGroup := GetLittle32(Superblock, $20);
  Volume.InodesPerGroup := GetLittle32(Superblock, $28);
  Volume.InodeCount := GetLittle32(Superblock, $00);
  if (Volume.BlocksPerGroup = 0) or (Volume.InodesPerGroup = 0) or (Volume.DescriptorSize < 32) or
    (Volume.DescriptorSize > Volume.BlockSize) or (Volume.BlockCount <= Volume.FirstDataBlock) or
    (Volume.BlockCount * Volume.BlockSize > Target.SizeInBytes) then
    raise EFormatError.Create('the ext4 superblock does not add up');
  Volume.GroupCount := DivideRoundingUp(Volume.BlockCount - Volume.FirstDataBlock, Volume.BlocksPerGroup);
  Volume.DescriptorsPerBlock := Volume.BlockSize div Volume.DescriptorSize;
  Volume.DescriptorBlocks := DivideRoundingUp(Volume.GroupCount, Volume.DescriptorsPerBlock);
  if (GetLittle32(Superblock, $5C) and CompatibleResizeInode) <> 0 then
    Volume.ReservedDescriptorBlocks := GetLittle16(Superblock, $CE);
  Volume.InodeTableBlocks := DivideRoundingUp(Volume.InodesPerGroup * GetLittle16(Superblock, $58),
    Volume.BlockSize);
  Volume.FlexGroupSize := 1;
  if ((GetLittle32(Superblock, $60) and IncompatibleFlexGroups) <> 0) and (Superblock[$174] < 31) then
    Volume.FlexGroupSize := QWord(1) shl Superblock[$174];

  SetLength(Descriptors, Volume.DescriptorBlocks * Volume.BlockSize);
  Target.ReadAt((Volume.FirstDataBlock + 1) * Volume.BlockSize, @Descriptors[0], Length(Descriptors));
  SetLength(Volume.Groups, Volume.GroupCount);
  for Group := 0 to Volume.GroupCount - 1 do { unsigned-loop: GroupCount >= 1 (BlockCount > FirstDataBlock, checked above) }
  begin
    Descriptor := @Descriptors[Group * Volume.DescriptorSize];
    with Volume.Groups[Group] do
    begin
      BlockBitmap := GetLittle32(Descriptor, $00);
      InodeBitmap := GetLittle32(Descriptor, $04);
      InodeTable := GetLittle32(Descriptor, $08);
      FreeBlocks := GetLittle16(Descriptor, $0C);
      FreeInodes := GetLittle16(Descriptor, $0E);
      if Volume.DescriptorSize >= 64 then
      begin
        Inc(BlockBitmap, QWord(GetLittle32(Descriptor, $20)) shl 32);
        Inc(InodeBitmap, QWord(GetLittle32(Descriptor, $24)) shl 32);
        Inc(InodeTable, QWord(GetLittle32(Descriptor, $28)) shl 32);
        Inc(FreeBlocks, QWord(GetLittle16(Descriptor, $2C)) shl 16);
        Inc(FreeInodes, QWord(GetLittle16(Descriptor, $2E)) shl 16);
      end;
    end;
  end;
end;

function GroupBlocks(const Volume: TExt4Volume; Group: QWord): QWord;
begin
  if Group + 1 < Volume.GroupCount then
    Result := Volume.BlocksPerGroup
  else
    Result := Volume.BlockCount - Volume.FirstDataBlock - Group * Volume.BlocksPerGroup;
end;

{ The superblock and descriptor copy of Group in a volume of
  TotalGroups groups. }
function BackupBlocks(const Volume: TExt4Volume; Group, TotalGroups: QWord): QWord;
begin
  Result := 0;
  if not Volume.IsSparse or Ext4GroupHasSuperblock(LongWord(Group)) then
    Result := 1 + DivideRoundingUp(TotalGroups, Volume.DescriptorsPerBlock) + Volume.ReservedDescriptorBlocks;
end;

{ The metadata of a volume of TotalGroups groups. With flex_bg a flex
  group's bitmaps and inode tables lie together in its first group and
  stay there when the volume shrinks into it, so they count for the
  whole flex group (as resize2fs reckons). }
function MetadataBlocks(const Volume: TExt4Volume; TotalGroups: QWord): QWord;
var
  Group, PackedGroups: QWord;
begin
  Result := 0;
  PackedGroups := DivideRoundingUp(TotalGroups, Volume.FlexGroupSize) * Volume.FlexGroupSize;
  if PackedGroups > Volume.GroupCount then
    PackedGroups := Volume.GroupCount;
  if PackedGroups < TotalGroups then
    PackedGroups := TotalGroups;
  Result := PackedGroups * (2 + Volume.InodeTableBlocks);
  for Group := 0 to TotalGroups - 1 do { unsigned-loop: TotalGroups >= 1 (both callers) }
    Inc(Result, BackupBlocks(Volume, Group, TotalGroups));
end;

{ The data blocks a shrink needs: those in use beyond the metadata,
  plus slack: a twentieth and 4 MiB for the blocks moved files need
  as their extent trees grow (each moved run may need a new extent),
  and no less than one extent block for each inode in use. }
function MinimumBlocks(const Volume: TExt4Volume; FreeBlocks, FreeInodes: QWord): QWord;
var
  DataBlocks, Overhead, Slack, Groups, InodesInUse: QWord;
begin
  Overhead := MetadataBlocks(Volume, Volume.GroupCount);
  DataBlocks := 0;
  if Volume.BlockCount - FreeBlocks > Overhead then
    DataBlocks := Volume.BlockCount - FreeBlocks - Overhead;
  InodesInUse := Volume.InodeCount - FreeInodes;
  Slack := DataBlocks div 20 + (QWord(4) shl 20) div Volume.BlockSize;
  if Slack < InodesInUse then
    Slack := InodesInUse;
  Groups := DivideRoundingUp(InodesInUse, Volume.InodesPerGroup);
  { No fewer groups than the data alone fills. }
  if Groups < DivideRoundingUp(DataBlocks + Slack, Volume.BlocksPerGroup) then
    Groups := DivideRoundingUp(DataBlocks + Slack, Volume.BlocksPerGroup);
  if Groups < 1 then
    Groups := 1;
  if Groups > Volume.GroupCount then
    Groups := Volume.GroupCount;
  repeat
    Result := Volume.FirstDataBlock + MetadataBlocks(Volume, Groups) + DataBlocks + Slack;
    if (Result <= Volume.FirstDataBlock + Groups * Volume.BlocksPerGroup) or (Groups >= Volume.GroupCount) then
      Break;
    Inc(Groups);
  until False;
  if Result > Volume.BlockCount then
    Result := Volume.BlockCount;
end;

{ Whole groups at the end holding no inodes and no blocks but their
  copies and the metadata of themselves or later groups. }
function InPlaceMinimumBlocks(const Volume: TExt4Volume): QWord;
var
  MetadataInside, LowestOwner: array of QWord;
  Kept, Group, Owner: QWord;

  procedure Attribute(First, Length: QWord);
  var
    Inside, Part: QWord;
  begin
    while Length > 0 do
    begin
      if (First < Volume.FirstDataBlock) or (First >= Volume.BlockCount) then
        Exit;
      Inside := (First - Volume.FirstDataBlock) div Volume.BlocksPerGroup;
      Part := Volume.FirstDataBlock + (Inside + 1) * Volume.BlocksPerGroup - First;
      if Part > Length then
        Part := Length;
      Inc(MetadataInside[Inside], Part);
      if Owner < LowestOwner[Inside] then
        LowestOwner[Inside] := Owner;
      Inc(First, Part);
      Dec(Length, Part);
    end;
  end;

begin
  SetLength(MetadataInside, Volume.GroupCount);
  SetLength(LowestOwner, Volume.GroupCount);
  for Group := 0 to Volume.GroupCount - 1 do { unsigned-loop: GroupCount >= 1 (ReadVolume refuses BlockCount <= FirstDataBlock) }
  begin
    MetadataInside[Group] := 0;
    LowestOwner[Group] := High(QWord);
  end;
  for Owner := 0 to Volume.GroupCount - 1 do { unsigned-loop: GroupCount >= 1 (ReadVolume refuses BlockCount <= FirstDataBlock) }
  begin
    Attribute(Volume.Groups[Owner].BlockBitmap, 1);
    Attribute(Volume.Groups[Owner].InodeBitmap, 1);
    Attribute(Volume.Groups[Owner].InodeTable, Volume.InodeTableBlocks);
  end;
  Kept := Volume.GroupCount;
  while Kept > 1 do
  begin
    Group := Kept - 1;
    if (Volume.Groups[Group].FreeInodes <> Volume.InodesPerGroup) or (LowestOwner[Group] < Group) or
      (Volume.Groups[Group].FreeBlocks + MetadataInside[Group] + BackupBlocks(Volume, Group, Volume.GroupCount) <>
       GroupBlocks(Volume, Group)) then
      Break;
    Dec(Kept);
  end;
  Result := Volume.FirstDataBlock + Kept * Volume.BlocksPerGroup;
  if Result > Volume.BlockCount then
    Result := Volume.BlockCount;
end;

function GetExt4Bounds(Target: TBlockTarget; Superblock: PByte): TResizeBounds;
var
  Volume: TExt4Volume;
  Group, FreeBlocks, FreeInodes: QWord;
begin
  ReadVolume(Target, Superblock, Volume);
  FreeBlocks := 0;
  FreeInodes := 0;
  for Group := 0 to Volume.GroupCount - 1 do { unsigned-loop: GroupCount >= 1 (ReadVolume refuses BlockCount <= FirstDataBlock) }
  begin
    Inc(FreeBlocks, Volume.Groups[Group].FreeBlocks);
    Inc(FreeInodes, Volume.Groups[Group].FreeInodes);
  end;
  if (FreeBlocks > Volume.BlockCount) or (FreeInodes > Volume.InodeCount) then
    raise EFormatError.Create('the ext4 group descriptors do not add up');

  Result := Default(TResizeBounds);
  Result.Kind := FileSystemExt4;
  Result.FormatName := 'ext4';
  Result.CurrentBytes := Volume.BlockCount * Volume.BlockSize;
  Result.UsedBytes := (Volume.BlockCount - FreeBlocks) * Volume.BlockSize;
  Result.MinimumBytes := MinimumBlocks(Volume, FreeBlocks, FreeInodes) * Volume.BlockSize;
  Result.MinimumInPlaceBytes := InPlaceMinimumBlocks(Volume) * Volume.BlockSize;
  if Result.MinimumBytes > Result.MinimumInPlaceBytes then
    Result.MinimumBytes := Result.MinimumInPlaceBytes;
  if Volume.Is64Bit then
    Result.MaximumBytes := (QWord(1) shl 48) * Volume.BlockSize
  else
    Result.MaximumBytes := (QWord(1) shl 32) * Volume.BlockSize;
  Result.MaximumInPlaceBytes := (Volume.FirstDataBlock + (Volume.DescriptorBlocks + Volume.ReservedDescriptorBlocks) *
    Volume.DescriptorsPerBlock * Volume.BlocksPerGroup) * Volume.BlockSize;
  if Result.MaximumInPlaceBytes > Result.MaximumBytes then
    Result.MaximumInPlaceBytes := Result.MaximumBytes;
  if Result.MaximumInPlaceBytes < Result.CurrentBytes then
    Result.MaximumInPlaceBytes := Result.CurrentBytes;
end;

end.
