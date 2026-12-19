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
  The inodes a new ext4 volume starts with, and what they point at: an
  inode record, its extent tree (in the inode, or one leaf block below
  it when more than four runs make up the data), and directory blocks
  with their checksum tails.
}
unit Formatting.Ext4Inodes;

{$mode objfpc}{$H+}
{$pointermath on}

interface

uses
  Formatting.BlockRuns;

const
  Ext4ExtentsInInode = 4;
  Ext4MaximumExtentLength = 32768;
  Ext4DirectoryTailSize = 12;
  Ext4FileTypeDirectory = 2;
  Ext4ModeDirectory = $4000;
  Ext4ModeRegular = $8000;

type
  TExt4InodeFields = record
    Mode: Word;
    LinksCount: Word;
    SizeInBytes: QWord;
    Time: Int64;
    { Blocks of data and of the extent tree, counted in 512-byte units. }
    SectorCount: QWord;
  end;

  TExt4DirectoryEntry = record
    Inode: LongWord;
    Name: string;
    FileType: Byte;
  end;

{ How many extents Runs make (each at most Ext4MaximumExtentLength). }
function Ext4ExtentCount(const Runs: array of TBlockRun): Integer;
{ An inode record (Ext4InodeSize bytes, without its checksum) whose
  data is Runs, in order from the file's first block. With more than
  Ext4ExtentsInInode extents the tree's leaf is LeafBlock, filled into
  Leaf (BlockSize bytes) with its checksum. }
procedure BuildExt4Inode(const Fields: TExt4InodeFields; const Runs: array of TBlockRun;
  LeafBlock: QWord; Leaf: PByte; BlockSize: LongWord; InodeSeed: LongWord; Buffer: PByte);
{ A directory block holding Entries (none for an empty block of a
  larger directory), with the checksum tail. }
procedure BuildExt4DirectoryBlock(const Entries: array of TExt4DirectoryEntry; BlockSize: LongWord;
  InodeSeed: LongWord; Buffer: PByte);

implementation

uses
  Formatting.Bytes,
  Formatting.Crc32c,
  Formatting.Ext4Layout,
  Formatting.Ext4Records,
  Formatting.Targets;

const
  ExtentMagic = $F30A;
  ExtentHeaderSize = 12;
  ExtentEntrySize = 12;

type
  TExtent = record
    Logical: LongWord;
    Length: Word;
    Physical: QWord;
  end;

function Ext4ExtentCount(const Runs: array of TBlockRun): Integer;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 0 to High(Runs) do
    Inc(Result, Integer(DivideRoundingUp(Runs[Index].Count, Ext4MaximumExtentLength)));
end;

function SplitIntoExtents(const Runs: array of TBlockRun): specialize TArray<TExtent>;
var
  Index, Count: Integer;
  Logical: QWord;
  First, Left, Part: QWord;
begin
  Result := nil;
  SetLength(Result, Ext4ExtentCount(Runs));
  Count := 0;
  Logical := 0;
  for Index := 0 to High(Runs) do
  begin
    First := Runs[Index].First;
    Left := Runs[Index].Count;
    while Left > 0 do
    begin
      Part := Left;
      if Part > Ext4MaximumExtentLength then
        Part := Ext4MaximumExtentLength;
      Result[Count].Logical := LongWord(Logical);
      Result[Count].Length := Word(Part);
      Result[Count].Physical := First;
      Inc(Count);
      Inc(Logical, Part);
      Inc(First, Part);
      Dec(Left, Part);
    end;
  end;
end;

procedure PutExtentHeader(Buffer: PByte; Entries, Maximum, Depth: Word);
begin
  PutLittle16(Buffer, 0, ExtentMagic);
  PutLittle16(Buffer, 2, Entries);
  PutLittle16(Buffer, 4, Maximum);
  PutLittle16(Buffer, 6, Depth);
  PutLittle32(Buffer, 8, 0);
end;

procedure PutExtent(Buffer: PByte; const Extent: TExtent);
begin
  PutLittle32(Buffer, 0, Extent.Logical);
  PutLittle16(Buffer, 4, Extent.Length);
  PutLittle16(Buffer, 6, Word(Extent.Physical shr 32));
  PutLittle32(Buffer, 8, LongWord(Extent.Physical));
end;

procedure BuildExtentTree(const Runs: array of TBlockRun; LeafBlock: QWord; Leaf: PByte;
  BlockSize: LongWord; InodeSeed: LongWord; Root: PByte);
var
  Extents: specialize TArray<TExtent>;
  Index: Integer;
  LeafMaximum: Word;
  TailOffset: LongWord;
begin
  Extents := SplitIntoExtents(Runs);
  if Length(Extents) <= Ext4ExtentsInInode then
  begin
    PutExtentHeader(Root, Length(Extents), Ext4ExtentsInInode, 0);
    for Index := 0 to High(Extents) do
      PutExtent(Root + ExtentHeaderSize + ExtentEntrySize * Index, Extents[Index]);
    Exit;
  end;

  LeafMaximum := (BlockSize - ExtentHeaderSize) div ExtentEntrySize;
  if Length(Extents) > LeafMaximum then
    raise EFormatError.CreateFmt('%d extents do not fit one leaf block', [Length(Extents)]);
  FillChar(Leaf^, BlockSize, 0);
  PutExtentHeader(Leaf, Length(Extents), LeafMaximum, 0);
  for Index := 0 to High(Extents) do
    PutExtent(Leaf + ExtentHeaderSize + ExtentEntrySize * Index, Extents[Index]);
  TailOffset := ExtentHeaderSize + ExtentEntrySize * LeafMaximum;
  PutLittle32(Leaf, TailOffset, Crc32cContinue(InodeSeed, Leaf, TailOffset));

  { The root: one index entry for the leaf. }
  PutExtentHeader(Root, 1, Ext4ExtentsInInode, 1);
  PutLittle32(Root, ExtentHeaderSize, 0);
  PutLittle32(Root, ExtentHeaderSize + 4, LongWord(LeafBlock));
  PutLittle16(Root, ExtentHeaderSize + 8, Word(LeafBlock shr 32));
end;

procedure BuildExt4Inode(const Fields: TExt4InodeFields; const Runs: array of TBlockRun;
  LeafBlock: QWord; Leaf: PByte; BlockSize: LongWord; InodeSeed: LongWord; Buffer: PByte);
var
  Time: LongWord;
begin
  FillChar(Buffer^, Ext4InodeSize, 0);
  Time := LongWord(Fields.Time);
  PutLittle16(Buffer, $00, Fields.Mode);
  PutLittle32(Buffer, $04, LongWord(Fields.SizeInBytes));
  PutLittle32(Buffer, $08, Time);
  PutLittle32(Buffer, $0C, Time);
  PutLittle32(Buffer, $10, Time);
  PutLittle16(Buffer, $1A, Fields.LinksCount);
  PutLittle32(Buffer, $1C, LongWord(Fields.SectorCount));
  PutLittle32(Buffer, $6C, LongWord(Fields.SizeInBytes shr 32));
  PutLittle16(Buffer, $74, Word(Fields.SectorCount shr 32));
  PutLittle16(Buffer, $80, Ext4ExtraInodeSize);
  PutLittle32(Buffer, $90, Time);
  if Fields.Mode <> 0 then
  begin
    PutLittle32(Buffer, $20, Ext4InodeExtentsFlag);
    BuildExtentTree(Runs, LeafBlock, Leaf, BlockSize, InodeSeed, Buffer + $28);
  end;
end;

procedure BuildExt4DirectoryBlock(const Entries: array of TExt4DirectoryEntry; BlockSize: LongWord;
  InodeSeed: LongWord; Buffer: PByte);
var
  Index: Integer;
  Offset, EntryLength, Usable: LongWord;
begin
  FillChar(Buffer^, BlockSize, 0);
  Usable := BlockSize - Ext4DirectoryTailSize;
  Offset := 0;
  if Length(Entries) = 0 then
    { One empty entry over the whole block. }
    PutLittle16(Buffer, 4, Word(Usable))
  else
    for Index := 0 to High(Entries) do
    begin
      EntryLength := LongWord(AlignUp(8 + Length(Entries[Index].Name), 4));
      if Index = High(Entries) then
        EntryLength := Usable - Offset;
      PutLittle32(Buffer, Offset, Entries[Index].Inode);
      PutLittle16(Buffer, Offset + 4, Word(EntryLength));
      Buffer[Offset + 6] := Length(Entries[Index].Name);
      Buffer[Offset + 7] := Entries[Index].FileType;
      PutText(Buffer, Offset + 8, Entries[Index].Name, Length(Entries[Index].Name), 0);
      Inc(Offset, EntryLength);
    end;
  { The tail: an entry of inode 0 and length 12 whose type is $DE. }
  PutLittle16(Buffer, Usable + 4, Ext4DirectoryTailSize);
  Buffer[Usable + 7] := $DE;
  PutLittle32(Buffer, Usable + 8, Crc32cContinue(InodeSeed, Buffer, Usable));
end;

end.
