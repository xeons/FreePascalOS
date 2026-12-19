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
  Allocation blocks of HFS+: the allocation file is a bitmap, one bit
  per block, the most significant bit of each byte first (TN1150
  "Allocation File"); the volume header counts the free blocks and
  keeps a hint of where to look next.

  Forks grow by runs taken from the hint on (the longest piece that is
  free there, then the next), and shrink from their end. Their extents
  past the first eight are kept in the extents overflow file, rewritten
  for the fork whenever its extents change (SaveOverflowExtents).
}
unit FileSystem.HfsPlus.Allocation;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types,
  FileSystem.HfsPlus.Structures,
  FileSystem.HfsPlus.Volume;

{ Takes a run of free blocks: up to Wanted, as long as the first free
  run found from the hint on allows. StatusNoSpace on a full volume. }
function AllocateRun(Volume: PVolume; Wanted: LongWord; out Start, Count: LongWord): TFileSystemStatus;
{ Gives blocks back. }
function ReleaseRun(Volume: PVolume; Start, Count: LongWord): TFileSystemStatus;

{ Grows Fork to TotalBlocks blocks (giving back what it took if that
  fails part way), or shrinks it, releasing the blocks past the end.
  The overflow records are brought up to date; the caller stores the
  fork's own record. }
function ResizeFork(Volume: PVolume; var Fork: THfsFork; TotalBlocks: LongWord): TFileSystemStatus;

{ Rewrites the overflow records of Fork: every extent past the first
  eight, eight to a record. }
function SaveOverflowExtents(Volume: PVolume; var Fork: THfsFork): TFileSystemStatus;

{ Releases every block of Fork and removes its overflow records. }
function ReleaseFork(Volume: PVolume; var Fork: THfsFork): TFileSystemStatus;

type
  TFreeRunVisitor = function(Context: Pointer; Start, Count: LongWord): Boolean;

{ Hands every run of free blocks to Visit (for discarding). }
function VisitFreeRuns(Volume: PVolume; Visit: TFreeRunVisitor; Context: Pointer): TFileSystemStatus;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  FileSystem.HfsPlus.BTrees,
  FileSystem.HfsPlus.BTreeEdit;

const
  { The bitmap is read and changed this much at a time. }
  BitmapChunkBytes = 4096;
  BitsPerChunk = BitmapChunkBytes * 8;

{ --- The bitmap ---------------------------------------------------------- }

function ReadBitmapChunk(Volume: PVolume; Chunk: LongWord; Buffer: PByte; out Length: LongWord): TFileSystemStatus;
var
  Hfs: PHfsVolume;
  Offset: QWord;
begin
  Hfs := HfsDataOf(Volume);
  Offset := QWord(Chunk) * BitmapChunkBytes;
  Length := BitmapChunkBytes;
  if Offset + Length > Hfs^.Allocation.LogicalSize then
    Length := LongWord(Hfs^.Allocation.LogicalSize - Offset);
  Result := ReadForkBytes(Volume, Hfs^.Allocation, Offset, Length, Buffer);
end;

{ Sets (Used) or clears the bits of Count blocks from Start. }
function MarkBlocks(Volume: PVolume; Start, Count: LongWord; Used: Boolean): TFileSystemStatus;
var
  Hfs: PHfsVolume;
  Buffer: PByte;
  Chunk, Length: LongWord;
  Block, Last: QWord;
  Bit: LongWord;
  Mask: Byte;
begin
  Hfs := HfsDataOf(Volume);
  if (Count = 0) then
    Exit(StatusSuccess);
  if QWord(Start) + Count > Hfs^.TotalBlocks then
    Exit(StatusCorrupted);
  Buffer := PByte(AllocateKernelMemory(BitmapChunkBytes));
  if Buffer = nil then
    Exit(StatusOutOfMemory);
  Result := StatusSuccess;
  Block := Start;
  Last := QWord(Start) + Count;
  while (Result = StatusSuccess) and (Block < Last) do
  begin
    Chunk := LongWord(Block div BitsPerChunk);
    Result := ReadBitmapChunk(Volume, Chunk, Buffer, Length);
    if Result <> StatusSuccess then
      Break;
    while (Block < Last) and (Block div BitsPerChunk = Chunk) do
    begin
      Bit := LongWord(Block mod BitsPerChunk);
      Mask := $80 shr (Bit and 7);
      if Used then
      begin
        if (Buffer[Bit shr 3] and Mask) <> 0 then
          Result := StatusCorrupted;
        Buffer[Bit shr 3] := Buffer[Bit shr 3] or Mask;
      end
      else
      begin
        if (Buffer[Bit shr 3] and Mask) = 0 then
          Result := StatusCorrupted;
        Buffer[Bit shr 3] := Buffer[Bit shr 3] and not Mask;
      end;
      Inc(Block);
    end;
    if Result <> StatusSuccess then
      Break;
    Result := WriteForkMetadata(Volume, Hfs^.Allocation, QWord(Chunk) * BitmapChunkBytes, Length, Buffer);
  end;
  FreeKernelMemory(Buffer);
  if Result = StatusSuccess then
  begin
    if Used then
      Dec(Hfs^.FreeBlocks, Count)
    else
      Inc(Hfs^.FreeBlocks, Count);
    Hfs^.HeaderChanged := True;
  end;
end;

{ The first free run in [From, Limit): its start and length (at most
  Wanted). Count 0 when there is none. }
function FindFreeRun(Volume: PVolume; From, Limit, Wanted: LongWord; Buffer: PByte;
  out Start, Count: LongWord): TFileSystemStatus;
var
  Block: LongWord;
  Chunk, LoadedChunk, Length: LongWord;
  Bit: LongWord;
  Used: Boolean;
begin
  Start := 0;
  Count := 0;
  LoadedChunk := High(LongWord);
  Block := From;
  Result := StatusSuccess;
  while Block < Limit do
  begin
    Chunk := Block div BitsPerChunk;
    if Chunk <> LoadedChunk then
    begin
      Result := ReadBitmapChunk(Volume, Chunk, Buffer, Length);
      if Result <> StatusSuccess then
        Exit;
      LoadedChunk := Chunk;
    end;
    Bit := Block mod BitsPerChunk;
    { Whole bytes of used blocks are passed over at once. }
    if (Count = 0) and ((Bit and 7) = 0) and (Buffer[Bit shr 3] = $FF) then
    begin
      Inc(Block, 8);
      Continue;
    end;
    Used := (Buffer[Bit shr 3] and ($80 shr (Bit and 7))) <> 0;
    if Used then
    begin
      if Count > 0 then
        Exit;
    end
    else
    begin
      if Count = 0 then
        Start := Block;
      Inc(Count);
      if Count = Wanted then
        Exit;
    end;
    Inc(Block);
  end;
end;

function AllocateRun(Volume: PVolume; Wanted: LongWord; out Start, Count: LongWord): TFileSystemStatus;
var
  Hfs: PHfsVolume;
  Buffer: PByte;
  Hint: LongWord;
begin
  Start := 0;
  Count := 0;
  Hfs := HfsDataOf(Volume);
  if (Wanted = 0) or (Hfs^.FreeBlocks = 0) then
    Exit(StatusNoSpace);
  Buffer := PByte(AllocateKernelMemory(BitmapChunkBytes));
  if Buffer = nil then
    Exit(StatusOutOfMemory);
  Hint := Hfs^.NextAllocationHint;
  if Hint >= Hfs^.TotalBlocks then
    Hint := 0;
  Result := FindFreeRun(Volume, Hint, Hfs^.TotalBlocks, Wanted, Buffer, Start, Count);
  if (Result = StatusSuccess) and (Count = 0) and (Hint > 0) then
    Result := FindFreeRun(Volume, 0, Hint, Wanted, Buffer, Start, Count);
  FreeKernelMemory(Buffer);
  if (Result = StatusSuccess) and (Count = 0) then
    Result := StatusNoSpace;
  if Result = StatusSuccess then
    Result := MarkBlocks(Volume, Start, Count, True);
  if Result = StatusSuccess then
    Hfs^.NextAllocationHint := Start + Count
  else
    Count := 0;
end;

function ReleaseRun(Volume: PVolume; Start, Count: LongWord): TFileSystemStatus;
begin
  Result := MarkBlocks(Volume, Start, Count, False);
end;

{ --- Forks ----------------------------------------------------------------- }

{ Releases the blocks of Fork past its first TotalBlocks. }
function ShrinkForkTo(Volume: PVolume; var Fork: THfsFork; TotalBlocks: LongWord): TFileSystemStatus;
var
  Last: PHfsExtent;
  Drop: LongWord;
begin
  Result := StatusSuccess;
  while Fork.TotalBlocks > TotalBlocks do
  begin
    if Fork.ExtentCount = 0 then
      Exit(StatusCorrupted);
    Last := @Fork.Extents[Fork.ExtentCount - 1];
    Drop := Fork.TotalBlocks - TotalBlocks;
    if Drop > Last^.BlockCount then
      Drop := Last^.BlockCount;
    Result := ReleaseRun(Volume, Last^.StartBlock + Last^.BlockCount - Drop, Drop);
    if Result <> StatusSuccess then
      Exit;
    Dec(Last^.BlockCount, Drop);
    Dec(Fork.TotalBlocks, Drop);
    if Last^.BlockCount = 0 then
      Dec(Fork.ExtentCount);
  end;
end;

function GrowFork(Volume: PVolume; var Fork: THfsFork; TotalBlocks: LongWord): TFileSystemStatus;
var
  Start, Count: LongWord;
  OldTotal: LongWord;
begin
  OldTotal := Fork.TotalBlocks;
  Result := StatusSuccess;
  while Fork.TotalBlocks < TotalBlocks do
  begin
    Result := AllocateRun(Volume, TotalBlocks - Fork.TotalBlocks, Start, Count);
    if Result <> StatusSuccess then
      Break;
    if not AppendForkExtent(Fork, Start, Count) then
    begin
      ReleaseRun(Volume, Start, Count);
      Result := StatusOutOfMemory;
      Break;
    end;
    Inc(Fork.TotalBlocks, Count);
  end;
  if Result <> StatusSuccess then
  begin
    ShrinkForkTo(Volume, Fork, OldTotal);
    Exit;
  end;
  if (Fork.ExtentCount > MaximumExtentsPerRecord) or Fork.HasOverflowRecords then
    Result := SaveOverflowExtents(Volume, Fork);
end;

function ResizeFork(Volume: PVolume; var Fork: THfsFork; TotalBlocks: LongWord): TFileSystemStatus;
begin
  if TotalBlocks > Fork.TotalBlocks then
    Exit(GrowFork(Volume, Fork, TotalBlocks));
  if TotalBlocks = Fork.TotalBlocks then
    Exit(StatusSuccess);
  Result := ShrinkForkTo(Volume, Fork, TotalBlocks);
  if (Result = StatusSuccess) and Fork.HasOverflowRecords then
    Result := SaveOverflowExtents(Volume, Fork);
end;

function ReleaseFork(Volume: PVolume; var Fork: THfsFork): TFileSystemStatus;
begin
  Result := ShrinkForkTo(Volume, Fork, 0);
  if (Result = StatusSuccess) and Fork.HasOverflowRecords then
    Result := SaveOverflowExtents(Volume, Fork);
end;

{ --- Overflow records -------------------------------------------------------- }

function RemoveOverflowRecords(Volume: PVolume; FileId: LongWord; ForkType: Byte): TFileSystemStatus;
var
  Hfs: PHfsVolume;
  Key: TExtentKey;
  Buffer: PByte;
  Position: TTreePosition;
  RecordStart: PByte;
  RecordLength: LongWord;
  Found: TExtentKey;
begin
  Hfs := HfsDataOf(Volume);
  if Hfs^.Extents.Depth = 0 then
    Exit(StatusSuccess);
  Buffer := AllocateNodeBuffer(Hfs^.Extents);
  if Buffer = nil then
    Exit(StatusOutOfMemory);
  repeat
    BuildExtentKey(Key, FileId, ForkType, 0);
    Result := SearchTree(Volume, Hfs^.Extents, @Key, Buffer, Position);
    if Result = StatusNotFound then
    begin
      Result := StatusSuccess;
      Break;
    end;
    if Result <> StatusSuccess then
      Break;
    { The search stops before the first record of the fork (or on it). }
    if Position.Index >= LongInt(NodeRecordCount(Buffer)) then
    begin
      Dec(Position.Index);
      Result := NextTreeRecord(Volume, Hfs^.Extents, Buffer, Position);
      if Result = StatusEndOfDirectory then
      begin
        Result := StatusSuccess;
        Break;
      end;
      if Result <> StatusSuccess then
        Break;
    end;
    if not NodeRecord(Hfs^.Extents, Buffer, Position.Index, RecordStart, RecordLength) or
       (RecordLength < SizeOf(TExtentKey)) then
    begin
      Result := StatusCorrupted;
      Break;
    end;
    MoveMemory(@Found, RecordStart, SizeOf(Found));
    if (BigEndian32(Found.FileId) <> FileId) or (Found.ForkType <> ForkType) then
      Break;
    Result := DeleteTreeRecord(Volume, Hfs^.Extents, @Found);
  until Result <> StatusSuccess;
  FreeKernelMemory(Buffer);
end;

function SaveOverflowExtents(Volume: PVolume; var Fork: THfsFork): TFileSystemStatus;
var
  Key: TExtentKey;
  Data: TExtentRecord;
  Index, Slot: LongWord;
  GroupStart: LongWord;
begin
  if Fork.FileId = ExtentsFileId then
  begin
    if Fork.ExtentCount > MaximumExtentsPerRecord then
      Exit(StatusNoSpace);
    Exit(StatusSuccess);
  end;
  Result := RemoveOverflowRecords(Volume, Fork.FileId, Fork.ForkType);
  if Result <> StatusSuccess then
    Exit;
  Fork.HasOverflowRecords := Fork.ExtentCount > MaximumExtentsPerRecord;
  Index := MaximumExtentsPerRecord;
  while Index < Fork.ExtentCount do
  begin
    ZeroMemory(@Data, SizeOf(Data));
    GroupStart := Fork.Extents[Index].LogicalBlock;
    Slot := 0;
    while (Slot < MaximumExtentsPerRecord) and (Index < Fork.ExtentCount) do
    begin
      Data[Slot].StartBlock := BigEndian32(Fork.Extents[Index].StartBlock);
      Data[Slot].BlockCount := BigEndian32(Fork.Extents[Index].BlockCount);
      Inc(Slot);
      Inc(Index);
    end;
    BuildExtentKey(Key, Fork.FileId, Fork.ForkType, GroupStart);
    Result := InsertTreeRecord(Volume, HfsDataOf(Volume)^.Extents, @Key, @Data, SizeOf(Data));
    if Result <> StatusSuccess then
      Exit;
  end;
end;

{ --- Free runs ------------------------------------------------------------------ }

function VisitFreeRuns(Volume: PVolume; Visit: TFreeRunVisitor; Context: Pointer): TFileSystemStatus;
var
  Hfs: PHfsVolume;
  Buffer: PByte;
  Block, Start, Count: LongWord;
begin
  Hfs := HfsDataOf(Volume);
  Buffer := PByte(AllocateKernelMemory(BitmapChunkBytes));
  if Buffer = nil then
    Exit(StatusOutOfMemory);
  Block := 0;
  Result := StatusSuccess;
  while Block < Hfs^.TotalBlocks do
  begin
    Result := FindFreeRun(Volume, Block, Hfs^.TotalBlocks, High(LongWord), Buffer, Start, Count);
    if (Result <> StatusSuccess) or (Count = 0) then
      Break;
    if not Visit(Context, Start, Count) then
    begin
      Result := StatusIoError;
      Break;
    end;
    Block := Start + Count;
  end;
  FreeKernelMemory(Buffer);
end;

end.
