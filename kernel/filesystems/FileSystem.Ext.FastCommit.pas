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
  The fast commit area of an ext4 journal: reading and checking it.

  With the fast commit feature the journal's last blocks (the journal
  superblock says how many, 256 if it says none; the first of them is
  left unused) hold fast commits: instead of whole blocks they log what
  changed, as tags. Each tag is a little-endian header (type and length,
  16 bits each) and a body; tags never cross a block, a pad tag fills
  what is left of one. The first tag is the head (features, which must
  be none, and the transaction's sequence number); a tail ends each fast
  commit with the sequence number and a CRC32C (seeded with zero) of
  everything since the head or the last tail, up to the tail's own
  checksum. Several fast commits may follow each other in the area.

  Fast commits belong to the transaction after the last one the log
  committed: only tags with that sequence number, and only up to the
  last tail whose checksum is right, are replayed
  (FileSystem.Ext.FastCommitReplay applies them).

  The driver writes full commits only; once a journal it writes to has
  been recovered, the area is cleared so that nothing stale in it can be
  replayed later.
}
unit FileSystem.Ext.FastCommit;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types,
  FileSystem.Ext.Transactions;

const
  FastCommitTagAddRange = 1;
  FastCommitTagDeleteRange = 2;
  FastCommitTagCreate = 3;
  FastCommitTagLink = 4;
  FastCommitTagUnlink = 5;
  FastCommitTagInode = 6;
  FastCommitTagPad = 7;
  FastCommitTagTail = 8;
  FastCommitTagHead = 9;

  FastCommitTagHeaderSize = 4;

type
  PFastCommitLog = ^TFastCommitLog;
  TFastCommitLog = record
    { The area's blocks as read, and how many bytes from the start hold
      fast commits that are complete and checked (0: none). }
    Data: PByte;
    Length: LongWord;
    BlockSize: LongWord;
    { The transaction they belong to. }
    Sequence: LongWord;
  end;

  { One tag: its type, its body and the body's length. }
  TFastCommitTag = record
    TagType: Word;
    Body: PByte;
    BodyLength: LongWord;
  end;

{ The journal blocks of the fast commit area (Count 0 without one). }
procedure FastCommitArea(Journal: PExtJournal; out First, Count: QWord);
{ Reads the fast commit area and keeps the fast commits of transaction
  Sequence. }
function ReadFastCommits(Journal: PExtJournal; Sequence: LongWord; out Log: TFastCommitLog): TFileSystemStatus;
procedure FreeFastCommitLog(var Log: TFastCommitLog);
{ Steps through the tags of a checked log: start with Position 0. }
function NextFastCommitTag(const Log: TFastCommitLog; var Position: LongWord; out Tag: TFastCommitTag): Boolean;
{ Zeroes the area's first block, so that nothing in it is replayed. }
function ClearFastCommitArea(Journal: PExtJournal): Boolean;

implementation

uses
  Runtime.Memory,
  Runtime.Checksums,
  Memory.KernelHeap,
  FileSystem.Ext.JournalFormat;

const
  HeadBodySize = 8;
  TailBodySize = 8;
  RangeAddBodySize = 16;
  RangeDeleteBodySize = 12;
  { Parent and inode number, and at least one byte of name. }
  NameBodyMinimumSize = 9;
  { The inode number and at least the first 128 bytes of the inode. }
  InodeBodyMinimumSize = 4 + 128;

procedure FastCommitArea(Journal: PExtJournal; out First, Count: QWord);
begin
  First := 0;
  Count := 0;
  if not HasFastCommits(Journal^.Format) or (Journal^.LogLimit + 1 >= Journal^.TotalBlocks) then
    Exit;
  First := Journal^.LogLimit + 1;
  Count := Journal^.TotalBlocks - First;
end;

function ReadLittle16(Data: PByte): Word;
begin
  Result := Word(Data[0]) or (Word(Data[1]) shl 8);
end;

function ReadLittle32(Data: PByte): LongWord;
begin
  Result := LongWord(Data[0]) or (LongWord(Data[1]) shl 8) or (LongWord(Data[2]) shl 16) or
    (LongWord(Data[3]) shl 24);
end;

{ The tag at Position, moving to the next block when this one has no
  room for another header. False past Limit or for a tag that would
  cross its block. }
function TagAt(Data: PByte; BlockSize, Limit: LongWord; var Position: LongWord; out Tag: TFastCommitTag): Boolean;
var
  InBlock: LongWord;
begin
  InBlock := Position mod BlockSize;
  if InBlock + FastCommitTagHeaderSize > BlockSize then
    Position := Position - InBlock + BlockSize;
  if Position + FastCommitTagHeaderSize > Limit then
    Exit(False);
  Tag.TagType := ReadLittle16(Data + Position);
  Tag.BodyLength := ReadLittle16(Data + Position + 2);
  Tag.Body := Data + Position + FastCommitTagHeaderSize;
  Result := (Position mod BlockSize) + FastCommitTagHeaderSize + Tag.BodyLength <= BlockSize;
end;

function BodyIsLongEnough(const Tag: TFastCommitTag): Boolean;
begin
  case Tag.TagType of
    FastCommitTagHead: Result := Tag.BodyLength >= HeadBodySize;
    FastCommitTagTail: Result := Tag.BodyLength >= TailBodySize;
    FastCommitTagAddRange: Result := Tag.BodyLength >= RangeAddBodySize;
    FastCommitTagDeleteRange: Result := Tag.BodyLength >= RangeDeleteBodySize;
    FastCommitTagCreate, FastCommitTagLink, FastCommitTagUnlink:
      Result := Tag.BodyLength >= NameBodyMinimumSize;
    FastCommitTagInode: Result := Tag.BodyLength >= InodeBodyMinimumSize;
    FastCommitTagPad: Result := True;
  else
    Result := False;
  end;
end;

function ReadFastCommits(Journal: PExtJournal; Sequence: LongWord; out Log: TFastCommitLog): TFileSystemStatus;
var
  First, Count: QWord;
  BlockSize: LongWord;
  BlockIndex: LongWord;
  Address: QWord;
  Position, Limit: LongWord;
  Tag: TFastCommitTag;
  Crc: LongWord;
  Finished: Boolean;
begin
  FillMemory(@Log, SizeOf(Log), 0);
  FastCommitArea(Journal, First, Count);
  if Count = 0 then
    Exit(StatusSuccess);
  BlockSize := Journal^.Format.BlockSize;
  Log.BlockSize := BlockSize;
  Log.Data := PByte(AllocateZeroedKernelMemory(Count * BlockSize));
  if Log.Data = nil then
    Exit(StatusOutOfMemory);

  Crc := 0;
  Position := 0;
  Finished := False;
  BlockIndex := 0;
  while not Finished and (BlockIndex < Count) do
  begin
    Address := JournalBlockAddress(Journal, First + BlockIndex);
    if (Address = 0) or
       not VolumeRead(Journal^.Volume, Address, BlockSize, Log.Data + BlockIndex * BlockSize) then
    begin
      FreeFastCommitLog(Log);
      Exit(StatusIoError);
    end;
    Inc(BlockIndex);
    Limit := BlockIndex * BlockSize;
    while TagAt(Log.Data, BlockSize, Limit, Position, Tag) do
    begin
      { The head comes first, and only there. }
      if (Tag.TagType = FastCommitTagHead) <> (Position = 0) then
        Finished := True
      else if not BodyIsLongEnough(Tag) then
        Finished := True
      else if (Tag.TagType = FastCommitTagHead) and
              ((ReadLittle32(Tag.Body) <> 0) or (ReadLittle32(Tag.Body + 4) <> Sequence)) then
        Finished := True
      else if Tag.TagType = FastCommitTagTail then
      begin
        Crc := Crc32cUpdate(Crc, Log.Data + Position, FastCommitTagHeaderSize + 4);
        if (ReadLittle32(Tag.Body) <> Sequence) or (ReadLittle32(Tag.Body + 4) <> Crc) then
          Finished := True
        else
        begin
          Position := Position + FastCommitTagHeaderSize + Tag.BodyLength;
          Log.Length := Position;
          Crc := 0;
          Continue;
        end;
      end;
      if Finished then
        Break;
      Crc := Crc32cUpdate(Crc, Log.Data + Position, FastCommitTagHeaderSize + Tag.BodyLength);
      Position := Position + FastCommitTagHeaderSize + Tag.BodyLength;
    end;
    { A tag that would cross the block ends the fast commits too. }
    if not Finished and (Position < Limit) then
      Finished := True;
  end;
  if Log.Length = 0 then
    FreeFastCommitLog(Log);
  Result := StatusSuccess;
end;

procedure FreeFastCommitLog(var Log: TFastCommitLog);
begin
  if Log.Data <> nil then
    FreeKernelMemory(Log.Data);
  Log.Data := nil;
  Log.Length := 0;
end;

function NextFastCommitTag(const Log: TFastCommitLog; var Position: LongWord; out Tag: TFastCommitTag): Boolean;
begin
  Result := TagAt(Log.Data, Log.BlockSize, Log.Length, Position, Tag);
  if Result then
    Position := Position + FastCommitTagHeaderSize + Tag.BodyLength;
end;

function ClearFastCommitArea(Journal: PExtJournal): Boolean;
var
  First, Count: QWord;
  Address: QWord;
begin
  FastCommitArea(Journal, First, Count);
  if Count = 0 then
    Exit(True);
  Address := JournalBlockAddress(Journal, First);
  Result := (Address <> 0) and VolumeWriteZeros(Journal^.Volume, Address, Journal^.Format.BlockSize);
end;

end.
