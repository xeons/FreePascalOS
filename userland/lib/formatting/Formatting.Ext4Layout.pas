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
  The shape of a new ext4 volume: block size, block groups, inodes,
  descriptor blocks, the journal's size, and which groups keep a copy
  of the superblock (sparse_super: groups 0, 1 and the powers of 3, 5
  and 7). Pure arithmetic, so it can be checked on its own.

  The choices follow the common ext4 defaults: 4 KiB blocks, one inode
  per 16 KiB, 256-byte inodes, groups of 8 x block size blocks,
  flexible groups of 16, 5% reserved for the administrator, and a
  journal of 4 MiB to 1 GiB by size (none below 2048 blocks).
}
unit Formatting.Ext4Layout;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Formatting.Targets;

const
  Ext4InodeSize = 256;
  Ext4DescriptorSize = 64;
  Ext4FirstInode = 11;
  Ext4FlexGroupShift = 4;
  Ext4BytesPerInode = 16384;
  Ext4ReservedPercent = 5;
  Ext4MinimumBlocks = 1024;
  { Bytes of lost+found's first blocks (as other systems make it, so
    that a check has room to put entries without allocating). }
  Ext4LostAndFoundBytes = 16384;

type
  TExt4Geometry = record
    BlockSize: LongWord;
    { log2(BlockSize) - 10, the superblock's s_log_block_size. }
    LogBlockSize: LongWord;
    BlockCount: QWord;
    FirstDataBlock: LongWord;
    BlocksPerGroup: LongWord;
    GroupCount: LongWord;
    InodesPerGroup: LongWord;
    InodeTableBlocks: LongWord;
    DescriptorsPerBlock: LongWord;
    DescriptorBlocks: LongWord;
    FlexGroupSize: LongWord;
    ReservedBlocks: QWord;
    JournalBlocks: LongWord;
  end;

{ The geometry for SizeInBytes; BlockSize 0 for the default. Raises
  EFormatError when the size is too small or the block size is not
  1024, 2048 or 4096. }
function ComputeExt4Geometry(SizeInBytes: QWord; BlockSize: LongWord; WithJournal: Boolean): TExt4Geometry;
function Ext4GroupHasSuperblock(Group: LongWord): Boolean;
function Ext4GroupFirstBlock(const Geometry: TExt4Geometry; Group: LongWord): QWord;
function Ext4GroupBlockCount(const Geometry: TExt4Geometry; Group: LongWord): LongWord;
{ The default journal size in blocks for a volume of BlockCount blocks. }
function Ext4DefaultJournalBlocks(BlockCount: QWord; BlockSize: LongWord): LongWord;

implementation

uses
  Formatting.Bytes;

function IsPowerOf(Value, Base: LongWord): Boolean;
begin
  while (Value > 1) and (Value mod Base = 0) do
    Value := Value div Base;
  Result := Value = 1;
end;

function Ext4GroupHasSuperblock(Group: LongWord): Boolean;
begin
  Result := (Group <= 1) or IsPowerOf(Group, 3) or IsPowerOf(Group, 5) or IsPowerOf(Group, 7);
end;

function Ext4GroupFirstBlock(const Geometry: TExt4Geometry; Group: LongWord): QWord;
begin
  Result := QWord(Geometry.FirstDataBlock) + QWord(Group) * Geometry.BlocksPerGroup;
end;

function Ext4GroupBlockCount(const Geometry: TExt4Geometry; Group: LongWord): LongWord;
begin
  if Group + 1 < Geometry.GroupCount then
    Result := Geometry.BlocksPerGroup
  else
    Result := LongWord(Geometry.BlockCount - Ext4GroupFirstBlock(Geometry, Group));
end;

function Ext4DefaultJournalBlocks(BlockCount: QWord; BlockSize: LongWord): LongWord;
var
  Megabytes: QWord;
  Volume: QWord;
begin
  if BlockCount < 2048 then
    Exit(0);
  Volume := BlockCount * BlockSize;
  if Volume < QWord(128) shl 20 then
    Megabytes := 4
  else if Volume < QWord(1) shl 30 then
    Megabytes := 16
  else if Volume < QWord(2) shl 30 then
    Megabytes := 32
  else if Volume < QWord(16) shl 30 then
    Megabytes := 64
  else if Volume < QWord(32) shl 30 then
    Megabytes := 128
  else if Volume < QWord(64) shl 30 then
    Megabytes := 256
  else if Volume < QWord(128) shl 30 then
    Megabytes := 512
  else
    Megabytes := 1024;
  Result := LongWord((Megabytes shl 20) div BlockSize);
  { Never more than a quarter of a small volume. }
  if Result > BlockCount div 4 then
    Result := LongWord(BlockCount div 4);
  if Result < 1024 then
    Result := 1024;
end;

function ComputeExt4Geometry(SizeInBytes: QWord; BlockSize: LongWord; WithJournal: Boolean): TExt4Geometry;
var
  InodeCount, InodesPerBlock: QWord;
  LastGroupBlocks: QWord;
begin
  Result := Default(TExt4Geometry);
  if BlockSize = 0 then
    BlockSize := 4096;
  case BlockSize of
    1024: Result.LogBlockSize := 0;
    2048: Result.LogBlockSize := 1;
    4096: Result.LogBlockSize := 2;
  else
    raise EFormatError.CreateFmt('ext4 blocks of %d bytes are not made (1024, 2048 or 4096)', [BlockSize]);
  end;
  Result.BlockSize := BlockSize;
  Result.BlockCount := SizeInBytes div BlockSize;
  if Result.BlockCount > QWord(1) shl 48 then
    Result.BlockCount := QWord(1) shl 48;
  if Result.BlockCount < Ext4MinimumBlocks then
    raise EFormatError.CreateFmt('%d bytes is too small for ext4 (at least %d)',
      [SizeInBytes, Ext4MinimumBlocks * BlockSize]);
  if BlockSize = 1024 then
    Result.FirstDataBlock := 1;
  Result.BlocksPerGroup := 8 * BlockSize;
  Result.GroupCount := LongWord(DivideRoundingUp(Result.BlockCount - Result.FirstDataBlock,
    Result.BlocksPerGroup));
  { A last group too small to hold its own bitmaps, inode table and a
    superblock copy is left out. }
  LastGroupBlocks := Result.BlockCount - Ext4GroupFirstBlock(Result, Result.GroupCount - 1);
  if (Result.GroupCount > 1) and (LastGroupBlocks < 1024) then
  begin
    Dec(Result.GroupCount);
    Result.BlockCount := Ext4GroupFirstBlock(Result, Result.GroupCount);
  end;

  InodesPerBlock := BlockSize div Ext4InodeSize;
  InodeCount := (Result.BlockCount * BlockSize) div Ext4BytesPerInode;
  if InodeCount < 64 then
    InodeCount := 64;
  Result.InodesPerGroup := LongWord(DivideRoundingUp(InodeCount, Result.GroupCount));
  { Whole inode table blocks; a multiple of 8 for the bitmap. }
  Result.InodesPerGroup := LongWord(AlignUp(Result.InodesPerGroup, InodesPerBlock));
  Result.InodesPerGroup := LongWord(AlignUp(Result.InodesPerGroup, 8));
  if Result.InodesPerGroup > Result.BlocksPerGroup then
    Result.InodesPerGroup := Result.BlocksPerGroup;
  if QWord(Result.InodesPerGroup) * Result.GroupCount > High(LongWord) then
    Result.InodesPerGroup := LongWord((QWord(High(LongWord)) div Result.GroupCount) and not QWord(InodesPerBlock - 1));
  if QWord(Result.InodesPerGroup) * Result.GroupCount <= Ext4FirstInode then
    raise EFormatError.Create('too few inodes for ext4');
  Result.InodeTableBlocks := LongWord(QWord(Result.InodesPerGroup) div InodesPerBlock);

  Result.DescriptorsPerBlock := BlockSize div Ext4DescriptorSize;
  Result.DescriptorBlocks := LongWord(DivideRoundingUp(Result.GroupCount, Result.DescriptorsPerBlock));
  Result.FlexGroupSize := 1 shl Ext4FlexGroupShift;
  Result.ReservedBlocks := Result.BlockCount * Ext4ReservedPercent div 100;
  if WithJournal then
    Result.JournalBlocks := Ext4DefaultJournalBlocks(Result.BlockCount, BlockSize);
end;

end.
