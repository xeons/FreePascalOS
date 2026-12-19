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
  The state of a mounted HFS+ volume, its nodes and forks, and how the
  driver reads and writes the disk.

  Metadata (B-tree nodes, the allocation bitmap, the volume header) is
  read through ReadVolumeBytes and written through WriteMetadataBytes.
  Both see the volume's pending blocks (TPendingBlocks): the changes of
  the transaction being made on a journaled volume (written to the
  journal, then in place, when the driver call ends:
  FileSystem.HfsPlus.Journal), or the blocks of a journal that was not
  replayed, on a volume mounted read-only (so that it reads as it would
  after the replay, without writing). File data goes straight to the
  disk (WriteDataBytes), into a pending copy too where one covers it.
}
unit FileSystem.HfsPlus.Volume;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types,
  FileSystem.Decmpfs,
  FileSystem.HfsPlus.Structures;

const
  { Pending blocks are kept in pieces of the journal's sector size (or
    512 bytes); a volume mounted read-only replays at most this much of
    its journal into memory. }
  MaximumPendingBytes = 32 * 1024 * 1024;

type
  { Consecutive allocation blocks of a fork. }
  THfsExtent = record
    { The first block of the fork it covers. }
    LogicalBlock: LongWord;
    StartBlock: LongWord;
    BlockCount: LongWord;
  end;
  PHfsExtent = ^THfsExtent;

  { A fork (data or resource) or a B-tree file: all its extents, those
    of the catalog record and those from the extents overflow file. }
  THfsFork = record
    FileId: LongWord;
    ForkType: Byte;
    LogicalSize: QWord;
    ClumpSize: LongWord;
    TotalBlocks: LongWord;
    Extents: PHfsExtent;
    ExtentCount: LongWord;
    ExtentCapacity: LongWord;
    { Records of the extents overflow file may hold extents of the fork
      (they were read, or written since). }
    HasOverflowRecords: Boolean;
  end;
  PHfsFork = ^THfsFork;

  TTreeKind = (TreeCatalog, TreeExtents, TreeAttributes);

  THfsTree = record
    Kind: TTreeKind;
    Fork: THfsFork;
    NodeSize: LongWord;
    MaximumKeyLength: Word;
    Depth: Word;
    RootNode: LongWord;
    FirstLeafNode: LongWord;
    LastLeafNode: LongWord;
    LeafRecords: LongWord;
    TotalNodes: LongWord;
    FreeNodes: LongWord;
    Attributes: LongWord;
    KeyCompareType: Byte;
    { The header record changed since it was last written. }
    HeaderChanged: Boolean;
  end;
  PHfsTree = ^THfsTree;

  { A piece of the disk whose newer contents are in memory. }
  TPendingBlock = record
    DeviceOffset: QWord;
    Length: LongWord;
    Data: PByte;
  end;
  PPendingBlock = ^TPendingBlock;

  TPendingBlocks = record
    Items: PPendingBlock;
    Count: LongWord;
    Capacity: LongWord;
    TotalBytes: QWord;
    { The size and alignment of a piece. }
    UnitSize: LongWord;
  end;

  PHfsVolume = ^THfsVolume;
  THfsVolume = record
    { Where the HFS+ volume starts on the device (not 0 when an HFS
      wrapper holds it), and its size. }
    VolumeStart: QWord;
    VolumeBytes: QWord;
    BlockSize: LongWord;
    BlockShift: Byte;
    TotalBlocks: LongWord;
    FreeBlocks: LongWord;
    { The volume header as on disk (big-endian), kept up to date. }
    Header: TVolumeHeader;
    HeaderChanged: Boolean;
    IsHfsx: Boolean;
    { Names compared by their units (case-sensitive HFSX). }
    CaseSensitive: Boolean;
    Catalog: THfsTree;
    Extents: THfsTree;
    Attributes: THfsTree;
    HasAttributes: Boolean;
    Allocation: THfsFork;
    { The folders hard links point into (0 when absent). }
    FileLinkFolderId: LongWord;
    DirectoryLinkFolderId: LongWord;
    { Counts catalog changes: a directory cursor's hint is good while
      it has not moved. }
    CatalogGeneration: LongWord;
    { Journaled volumes: the journal (a PHfsJournal of
      FileSystem.HfsPlus.Journal) and the transaction being made. }
    Journal: Pointer;
    Pending: TPendingBlocks;
    InTransaction: Boolean;
    { Driver calls in progress (nested through atomic changes of the
      VFS): the outermost ends the transaction. }
    ChangeDepth: LongWord;
    { Why the volume may not be written (WriteAllowed if it may). }
    WriteRefusal: LongWord;
    { A writable mount marked the volume as in use on disk. }
    MarkedInUse: Boolean;
    { A sync marked it unmounted again (all written): the next change
      marks it in use first. }
    MarkedCleanBySync: Boolean;
    NextAllocationHint: LongWord;
  end;

  PHfsNode = ^THfsNode;
  THfsNode = record
    Common: TNode;
    { The catalog ID of the file or folder whose record this node was
      made from (the inode of a hard link). }
    CatalogId: LongWord;
    IsDirectory: Boolean;
    { The record's flags, BSD information and Finder information as on
      disk. }
    Flags: Word;
    Permissions: TBsdInfo;
    FinderType: LongWord;
    FinderCreator: LongWord;
    Data: THfsFork;
    Resource: THfsFork;
    IsCompressed: Boolean;
    { Compressed in a way this driver does not decode. }
    CompressionUnsupported: Boolean;
    Compression: TCompressionState;
    { Removed while open: its records go when it is let go. }
    IsDetached: Boolean;
  end;

const
  WriteAllowed = 0;
  WriteRefusedDirty = 1;
  WriteRefusedLocked = 2;
  WriteRefusedJournal = 3;
  WriteRefusedDamaged = 4;
  WriteRefusedWrapper = 5;

function HfsDataOf(Volume: PVolume): PHfsVolume; inline;
function HfsVolumeOf(Node: PNode): PHfsVolume; inline;

{ What WriteRefusal means, for the log. }
function WriteRefusalText(Refusal: LongWord): PChar;

{ --- The disk ------------------------------------------------------- }

{ Reads or writes bytes of the device (offsets from its start), seeing
  the pending blocks. }
function ReadVolumeBytes(Volume: PVolume; DeviceOffset: QWord; Length: QWord; Buffer: Pointer): Boolean;
function WriteMetadataBytes(Volume: PVolume; DeviceOffset: QWord; Length: QWord; Buffer: Pointer): Boolean;
function WriteDataBytes(Volume: PVolume; DeviceOffset: QWord; Length: QWord; Buffer: Pointer): Boolean;
function WriteDataZeros(Volume: PVolume; DeviceOffset: QWord; Length: QWord): Boolean;

{ The device offset of allocation block Block. }
function BlockOffset(Hfs: PHfsVolume; Block: QWord): QWord; inline;

{ Pending blocks: adding bytes (read first from the disk where a piece
  is new), and forgetting them all. }
function AddPendingBytes(Volume: PVolume; DeviceOffset: QWord; Length: QWord; Buffer: PByte): Boolean;
procedure ClearPendingBlocks(var Pending: TPendingBlocks);

{ --- Forks ---------------------------------------------------------- }

procedure InitializeFork(out Fork: THfsFork; FileId: LongWord; ForkType: Byte);
procedure FreeFork(var Fork: THfsFork);
{ Appends an extent (merged with the last one when it continues it). }
function AppendForkExtent(var Fork: THfsFork; StartBlock, BlockCount: LongWord): Boolean;
{ Takes the sizes and the eight extents of a catalog fork record. }
function TakeForkRecord(var Fork: THfsFork; constref Data: TForkData): Boolean;
{ Blocks covered by the extents. }
function ForkMappedBlocks(constref Fork: THfsFork): QWord;
{ The volume block holding the fork's LogicalBlock, and how many blocks
  follow it contiguously in the fork. False past the extents. }
function MapForkBlock(constref Fork: THfsFork; LogicalBlock: QWord; out VolumeBlock: QWord;
  out RunBlocks: QWord): Boolean;
{ Reads the fork's bytes (within its mapped blocks). }
function ReadForkBytes(Volume: PVolume; constref Fork: THfsFork; Offset: QWord; Length: QWord;
  Buffer: PByte): TFileSystemStatus;
{ Writes metadata into a fork's mapped blocks (B-tree nodes). }
function WriteForkMetadata(Volume: PVolume; constref Fork: THfsFork; Offset: QWord; Length: QWord;
  Buffer: PByte): TFileSystemStatus;
{ Copies the first eight extents and the sizes into a catalog fork
  record. }
procedure StoreForkRecord(constref Fork: THfsFork; out Data: TForkData);

{ --- Times ---------------------------------------------------------- }

function CurrentMacDate: LongWord;

{ Writes the volume header (through the transaction on a journaled
  volume); Alternate writes the copies near the end of the volume
  instead, outside any transaction. }
function WriteVolumeHeader(Volume: PVolume): Boolean;
function WriteAlternateHeaders(Volume: PVolume): Boolean;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  Kernel.WallClock;

function HfsDataOf(Volume: PVolume): PHfsVolume; inline;
begin
  Result := PHfsVolume(Volume^.DriverData);
end;

function HfsVolumeOf(Node: PNode): PHfsVolume; inline;
begin
  Result := PHfsVolume(Node^.Volume^.DriverData);
end;

function WriteRefusalText(Refusal: LongWord): PChar;
begin
  case Refusal of
    WriteRefusedDirty: Result := 'was not unmounted cleanly (run fsck_hfs on a Mac)';
    WriteRefusedLocked: Result := 'is locked (its software lock bit is set)';
    WriteRefusedJournal: Result := 'has a journal this driver cannot use';
    WriteRefusedDamaged: Result := 'looks damaged';
    WriteRefusedWrapper: Result := 'is held in an HFS wrapper whose layout this driver does not write';
  else
    Result := 'may be written';
  end;
end;

function BlockOffset(Hfs: PHfsVolume; Block: QWord): QWord; inline;
begin
  Result := Hfs^.VolumeStart + (Block shl Hfs^.BlockShift);
end;

{ --- Pending blocks --------------------------------------------------- }

procedure ClearPendingBlocks(var Pending: TPendingBlocks);
var
  Index: LongWord;
begin
  for Index := 1 to Pending.Count do
    FreeKernelMemory(Pending.Items[Index - 1].Data);
  FreeKernelMemory(Pending.Items);
  Pending.Items := nil;
  Pending.Count := 0;
  Pending.Capacity := 0;
  Pending.TotalBytes := 0;
end;

{ Copies the parts of the pending blocks within [Offset, Offset +
  Length) into Buffer (which holds that range). }
procedure OverlayPending(constref Pending: TPendingBlocks; Offset: QWord; Length: QWord; Buffer: PByte);
var
  Index: LongWord;
  Item: PPendingBlock;
  First, Last: QWord;
begin
  for Index := 1 to Pending.Count do
  begin
    Item := @Pending.Items[Index - 1];
    if (Item^.DeviceOffset >= Offset + Length) or (Item^.DeviceOffset + Item^.Length <= Offset) then
      Continue;
    First := Item^.DeviceOffset;
    if First < Offset then
      First := Offset;
    Last := Item^.DeviceOffset + Item^.Length;
    if Last > Offset + Length then
      Last := Offset + Length;
    MoveMemory(@Buffer[First - Offset], @Item^.Data[First - Item^.DeviceOffset], Last - First);
  end;
end;

{ Copies Buffer (the range [Offset, Offset + Length)) into every pending
  block it overlaps. }
procedure PatchPending(var Pending: TPendingBlocks; Offset: QWord; Length: QWord; Buffer: PByte);
var
  Index: LongWord;
  Item: PPendingBlock;
  First, Last: QWord;
begin
  for Index := 1 to Pending.Count do
  begin
    Item := @Pending.Items[Index - 1];
    if (Item^.DeviceOffset >= Offset + Length) or (Item^.DeviceOffset + Item^.Length <= Offset) then
      Continue;
    First := Item^.DeviceOffset;
    if First < Offset then
      First := Offset;
    Last := Item^.DeviceOffset + Item^.Length;
    if Last > Offset + Length then
      Last := Offset + Length;
    if Buffer = nil then
      ZeroMemory(@Item^.Data[First - Item^.DeviceOffset], Last - First)
    else
      MoveMemory(@Item^.Data[First - Item^.DeviceOffset], @Buffer[First - Offset], Last - First);
  end;
end;

function UnitIsPending(constref Pending: TPendingBlocks; Offset: QWord): Boolean;
var
  Index: LongWord;
begin
  for Index := 1 to Pending.Count do
    if (Pending.Items[Index - 1].DeviceOffset <= Offset) and
       (Pending.Items[Index - 1].DeviceOffset + Pending.Items[Index - 1].Length > Offset) then
      Exit(True);
  Result := False;
end;

function GrowPending(var Pending: TPendingBlocks): Boolean;
var
  Bigger: PPendingBlock;
  NewCapacity: LongWord;
begin
  if Pending.Count < Pending.Capacity then
    Exit(True);
  NewCapacity := Pending.Capacity * 2;
  if NewCapacity < 16 then
    NewCapacity := 16;
  Bigger := PPendingBlock(AllocateKernelMemory(QWord(NewCapacity) * SizeOf(TPendingBlock)));
  if Bigger = nil then
    Exit(False);
  if Pending.Count > 0 then
    MoveMemory(Bigger, Pending.Items, QWord(Pending.Count) * SizeOf(TPendingBlock));
  FreeKernelMemory(Pending.Items);
  Pending.Items := Bigger;
  Pending.Capacity := NewCapacity;
  Result := True;
end;

function AddPendingBytes(Volume: PVolume; DeviceOffset: QWord; Length: QWord; Buffer: PByte): Boolean;
var
  Hfs: PHfsVolume;
  UnitSize: QWord;
  First, Last, Run: QWord;
  Item: PPendingBlock;
begin
  Hfs := HfsDataOf(Volume);
  UnitSize := Hfs^.Pending.UnitSize;
  { What is already pending takes the new bytes in place. }
  PatchPending(Hfs^.Pending, DeviceOffset, Length, Buffer);
  First := DeviceOffset - DeviceOffset mod UnitSize;
  Last := DeviceOffset + Length;
  if Last mod UnitSize <> 0 then
    Last := Last + UnitSize - Last mod UnitSize;
  { Every run of units not pending yet becomes a new piece. }
  while First < Last do
  begin
    if UnitIsPending(Hfs^.Pending, First) then
    begin
      Inc(First, UnitSize);
      Continue;
    end;
    Run := First;
    while (Run < Last) and not UnitIsPending(Hfs^.Pending, Run) do
      Inc(Run, UnitSize);
    if (Hfs^.Pending.TotalBytes + (Run - First) > MaximumPendingBytes) or not GrowPending(Hfs^.Pending) then
      Exit(False);
    Item := @Hfs^.Pending.Items[Hfs^.Pending.Count];
    Item^.Data := PByte(AllocateKernelMemory(Run - First));
    if Item^.Data = nil then
      Exit(False);
    if not VolumeRead(Volume, First, Run - First, Item^.Data) then
    begin
      FreeKernelMemory(Item^.Data);
      Exit(False);
    end;
    Item^.DeviceOffset := First;
    Item^.Length := LongWord(Run - First);
    Inc(Hfs^.Pending.Count);
    Inc(Hfs^.Pending.TotalBytes, Run - First);
    PatchPending(Hfs^.Pending, DeviceOffset, Length, Buffer);
    First := Run;
  end;
  Result := True;
end;

{ --- The disk ------------------------------------------------------- }

function ReadVolumeBytes(Volume: PVolume; DeviceOffset: QWord; Length: QWord; Buffer: Pointer): Boolean;
var
  Hfs: PHfsVolume;
begin
  Hfs := HfsDataOf(Volume);
  Result := VolumeRead(Volume, DeviceOffset, Length, Buffer);
  if Result and (Hfs^.Pending.Count > 0) then
    OverlayPending(Hfs^.Pending, DeviceOffset, Length, PByte(Buffer));
end;

function WriteMetadataBytes(Volume: PVolume; DeviceOffset: QWord; Length: QWord; Buffer: Pointer): Boolean;
var
  Hfs: PHfsVolume;
begin
  Hfs := HfsDataOf(Volume);
  if Hfs^.InTransaction then
    Result := AddPendingBytes(Volume, DeviceOffset, Length, PByte(Buffer))
  else
    Result := VolumeWrite(Volume, DeviceOffset, Length, Buffer);
end;

function WriteDataBytes(Volume: PVolume; DeviceOffset: QWord; Length: QWord; Buffer: Pointer): Boolean;
var
  Hfs: PHfsVolume;
begin
  Hfs := HfsDataOf(Volume);
  if Hfs^.Pending.Count > 0 then
    PatchPending(Hfs^.Pending, DeviceOffset, Length, PByte(Buffer));
  Result := VolumeWrite(Volume, DeviceOffset, Length, Buffer);
end;

function WriteDataZeros(Volume: PVolume; DeviceOffset: QWord; Length: QWord): Boolean;
var
  Hfs: PHfsVolume;
begin
  Hfs := HfsDataOf(Volume);
  if Hfs^.Pending.Count > 0 then
    PatchPending(Hfs^.Pending, DeviceOffset, Length, nil);
  Result := VolumeWriteZeros(Volume, DeviceOffset, Length);
end;

{ --- Forks ---------------------------------------------------------- }

procedure InitializeFork(out Fork: THfsFork; FileId: LongWord; ForkType: Byte);
begin
  ZeroMemory(@Fork, SizeOf(Fork));
  Fork.FileId := FileId;
  Fork.ForkType := ForkType;
end;

procedure FreeFork(var Fork: THfsFork);
begin
  FreeKernelMemory(Fork.Extents);
  Fork.Extents := nil;
  Fork.ExtentCount := 0;
  Fork.ExtentCapacity := 0;
end;

function ForkMappedBlocks(constref Fork: THfsFork): QWord;
begin
  if Fork.ExtentCount = 0 then
    Exit(0);
  Result := QWord(Fork.Extents[Fork.ExtentCount - 1].LogicalBlock) + Fork.Extents[Fork.ExtentCount - 1].BlockCount;
end;

function AppendForkExtent(var Fork: THfsFork; StartBlock, BlockCount: LongWord): Boolean;
var
  Bigger: PHfsExtent;
  NewCapacity: LongWord;
  Last: PHfsExtent;
  Logical: QWord;
begin
  if BlockCount = 0 then
    Exit(True);
  Logical := ForkMappedBlocks(Fork);
  if Logical + BlockCount > High(LongWord) then
    Exit(False);
  if Fork.ExtentCount > 0 then
  begin
    Last := @Fork.Extents[Fork.ExtentCount - 1];
    if (QWord(Last^.StartBlock) + Last^.BlockCount = StartBlock) and (QWord(Last^.BlockCount) + BlockCount <= High(LongWord)) then
    begin
      Inc(Last^.BlockCount, BlockCount);
      Exit(True);
    end;
  end;
  if Fork.ExtentCount = Fork.ExtentCapacity then
  begin
    NewCapacity := Fork.ExtentCapacity * 2;
    if NewCapacity < 8 then
      NewCapacity := 8;
    Bigger := PHfsExtent(AllocateKernelMemory(QWord(NewCapacity) * SizeOf(THfsExtent)));
    if Bigger = nil then
      Exit(False);
    if Fork.ExtentCount > 0 then
      MoveMemory(Bigger, Fork.Extents, QWord(Fork.ExtentCount) * SizeOf(THfsExtent));
    FreeKernelMemory(Fork.Extents);
    Fork.Extents := Bigger;
    Fork.ExtentCapacity := NewCapacity;
  end;
  Fork.Extents[Fork.ExtentCount].LogicalBlock := LongWord(Logical);
  Fork.Extents[Fork.ExtentCount].StartBlock := StartBlock;
  Fork.Extents[Fork.ExtentCount].BlockCount := BlockCount;
  Inc(Fork.ExtentCount);
  Result := True;
end;

function TakeForkRecord(var Fork: THfsFork; constref Data: TForkData): Boolean;
var
  Index: Integer;
  Count: LongWord;
begin
  Fork.LogicalSize := BigEndian64(Data.LogicalSize);
  Fork.ClumpSize := BigEndian32(Data.ClumpSize);
  Fork.TotalBlocks := BigEndian32(Data.TotalBlocks);
  Fork.ExtentCount := 0;
  for Index := 0 to MaximumExtentsPerRecord - 1 do
  begin
    Count := BigEndian32(Data.Extents[Index].BlockCount);
    if Count = 0 then
      Break;
    if ForkMappedBlocks(Fork) + Count > Fork.TotalBlocks then
      Exit(False);
    if not AppendForkExtent(Fork, BigEndian32(Data.Extents[Index].StartBlock), Count) then
      Exit(False);
  end;
  Result := True;
end;

procedure StoreForkRecord(constref Fork: THfsFork; out Data: TForkData);
var
  Index: LongWord;
  Slot: LongWord;
  Start, Count: QWord;
begin
  ZeroMemory(@Data, SizeOf(Data));
  Data.LogicalSize := BigEndian64(Fork.LogicalSize);
  Data.ClumpSize := BigEndian32(Fork.ClumpSize);
  Data.TotalBlocks := BigEndian32(Fork.TotalBlocks);
  { An extent longer than a record allows never occurs: appended runs
    stay under 2^32 blocks. Records hold the extents in order, eight at
    a time; the first eight go in the catalog record. }
  Slot := 0;
  for Index := 1 to Fork.ExtentCount do
  begin
    if Slot >= MaximumExtentsPerRecord then
      Break;
    Start := Fork.Extents[Index - 1].StartBlock;
    Count := Fork.Extents[Index - 1].BlockCount;
    Data.Extents[Slot].StartBlock := BigEndian32(LongWord(Start));
    Data.Extents[Slot].BlockCount := BigEndian32(LongWord(Count));
    Inc(Slot);
  end;
end;

function MapForkBlock(constref Fork: THfsFork; LogicalBlock: QWord; out VolumeBlock: QWord;
  out RunBlocks: QWord): Boolean;
var
  Lower, Upper, Middle: LongInt;
  Extent: PHfsExtent;
begin
  VolumeBlock := 0;
  RunBlocks := 0;
  Lower := 0;
  Upper := LongInt(Fork.ExtentCount) - 1;
  while Lower <= Upper do
  begin
    Middle := (Lower + Upper) div 2;
    Extent := @Fork.Extents[Middle];
    if LogicalBlock < Extent^.LogicalBlock then
      Upper := Middle - 1
    else if LogicalBlock >= QWord(Extent^.LogicalBlock) + Extent^.BlockCount then
      Lower := Middle + 1
    else
    begin
      VolumeBlock := QWord(Extent^.StartBlock) + (LogicalBlock - Extent^.LogicalBlock);
      RunBlocks := QWord(Extent^.LogicalBlock) + Extent^.BlockCount - LogicalBlock;
      Exit(True);
    end;
  end;
  Result := False;
end;

type
  TForkTransfer = (TransferRead, TransferWriteMetadata);

function TransferFork(Volume: PVolume; constref Fork: THfsFork; Offset: QWord; Length: QWord; Buffer: PByte;
  Transfer: TForkTransfer): TFileSystemStatus;
var
  Hfs: PHfsVolume;
  Block, VolumeBlock, RunBlocks: QWord;
  WithinBlock, Piece, RunBytes: QWord;
  Done: QWord;
  Success: Boolean;
begin
  Hfs := HfsDataOf(Volume);
  Done := 0;
  while Done < Length do
  begin
    Block := (Offset + Done) shr Hfs^.BlockShift;
    WithinBlock := (Offset + Done) and (Hfs^.BlockSize - 1);
    if not MapForkBlock(Fork, Block, VolumeBlock, RunBlocks) then
      Exit(StatusCorrupted);
    if VolumeBlock + RunBlocks > Hfs^.TotalBlocks then
      Exit(StatusCorrupted);
    RunBytes := (RunBlocks shl Hfs^.BlockShift) - WithinBlock;
    Piece := Length - Done;
    if Piece > RunBytes then
      Piece := RunBytes;
    if Transfer = TransferRead then
      Success := ReadVolumeBytes(Volume, BlockOffset(Hfs, VolumeBlock) + WithinBlock, Piece, Buffer + Done)
    else
      Success := WriteMetadataBytes(Volume, BlockOffset(Hfs, VolumeBlock) + WithinBlock, Piece, Buffer + Done);
    if not Success then
      Exit(StatusIoError);
    Inc(Done, Piece);
  end;
  Result := StatusSuccess;
end;

function ReadForkBytes(Volume: PVolume; constref Fork: THfsFork; Offset: QWord; Length: QWord;
  Buffer: PByte): TFileSystemStatus;
begin
  Result := TransferFork(Volume, Fork, Offset, Length, Buffer, TransferRead);
end;

function WriteForkMetadata(Volume: PVolume; constref Fork: THfsFork; Offset: QWord; Length: QWord;
  Buffer: PByte): TFileSystemStatus;
begin
  Result := TransferFork(Volume, Fork, Offset, Length, Buffer, TransferWriteMetadata);
end;

function CurrentMacDate: LongWord;
begin
  Result := UnixToMacDate(WallClockNanoseconds div 1000000000);
end;

function WriteVolumeHeader(Volume: PVolume): Boolean;
var
  Hfs: PHfsVolume;
begin
  Hfs := HfsDataOf(Volume);
  Hfs^.Header.FreeBlocks := BigEndian32(Hfs^.FreeBlocks);
  Hfs^.Header.NextAllocation := BigEndian32(Hfs^.NextAllocationHint);
  Hfs^.Header.ModifyDate := BigEndian32(CurrentMacDate);
  Result := WriteMetadataBytes(Volume, Hfs^.VolumeStart + VolumeHeaderOffset, SizeOf(Hfs^.Header), @Hfs^.Header);
  if Result then
    Hfs^.HeaderChanged := False;
end;

{ The alternate header is 1024 bytes before the end of the volume (and
  of the device, where the volume does not fill it), as the Mac keeps
  both. }
function WriteAlternateHeaders(Volume: PVolume): Boolean;
var
  Hfs: PHfsVolume;
  VolumeEnd, DeviceEnd: QWord;
begin
  Hfs := HfsDataOf(Volume);
  VolumeEnd := Hfs^.VolumeStart + (QWord(Hfs^.TotalBlocks) shl Hfs^.BlockShift);
  DeviceEnd := Hfs^.VolumeStart + Hfs^.VolumeBytes;
  Result := VolumeWrite(Volume, VolumeEnd - 1024, SizeOf(Hfs^.Header), @Hfs^.Header);
  if Result and (DeviceEnd <> VolumeEnd) then
    Result := VolumeWrite(Volume, DeviceEnd - 1024, SizeOf(Hfs^.Header), @Hfs^.Header);
end;

end.
