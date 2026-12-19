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
  Writing HFS+ file data and sizes, syncing, discarding free space, and
  marking the volume in use while it is mounted writable.

  File data is written in place, not journaled (as on the Mac); the
  catalog record with the fork's new size and extents is. Space a file
  grows into is zeroed from its old end up to where the write starts.

  A writable mount clears the volume header's "unmounted" bit (and sets
  the last-mounted version: 'HFSJ' on journaled volumes, as the Mac
  does, else 'fpos', this driver), so that a crash leaves the volume
  marked for checking; unmounting sets it again and writes the
  alternate header.

  Files the Mac compressed (decmpfs) are read only: writing one is
  refused (TODO: decompress it into its data fork first).
}
unit FileSystem.HfsPlus.FileData;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types;

function HfsWriteFile(Node: PNode; Offset: QWord; Buffer: Pointer; ByteCount: QWord;
  out BytesWritten: QWord): TFileSystemStatus;
function HfsSetFileSize(Node: PNode; NewSize: QWord): TFileSystemStatus;
function HfsSync(Volume: PVolume): TFileSystemStatus;
function HfsTrimFreeSpace(Volume: PVolume; var Discarded: QWord): TFileSystemStatus;
procedure HfsBeginAtomicChange(Volume: PVolume);
function HfsEndAtomicChange(Volume: PVolume): TFileSystemStatus;

{ Marks the volume in use (mounting or remounting writable) and settles
  what a crash left; StopWriting marks it unmounted again. }
function StartWriting(Volume: PVolume): TFileSystemStatus;
procedure StopWriting(Volume: PVolume);
{ Lets go of the root node. }
procedure HfsUnmountNodes(Volume: PVolume);

implementation

uses
  Memory.KernelHeap,
  Io.BlockCache,
  FileSystem.Discards,
  FileSystem.HfsPlus.Structures,
  FileSystem.HfsPlus.Volume,
  FileSystem.HfsPlus.BTrees,
  FileSystem.HfsPlus.Catalog,
  FileSystem.HfsPlus.Allocation,
  FileSystem.HfsPlus.BTreeEdit,
  FileSystem.HfsPlus.Journal,
  FileSystem.HfsPlus.Write;

const
  { The largest file size HFS+ keeps (signed 64 bits). }
  MaximumFileSize = QWord($7FFFFFFFFFFFFFFF);

{ Stores the node's data fork (and the dates of a change to its
  contents) in its catalog record. }
function StoreDataFork(Node: PHfsNode): TFileSystemStatus;
var
  Volume: PVolume;
  Entry: PCatalogEntry;
  FileRecord: PCatalogFile;
  Key: TCatalogKey;
  Now: LongWord;
begin
  Volume := Node^.Common.Volume;
  Entry := PCatalogEntry(AllocateKernelMemory(SizeOf(TCatalogEntry)));
  if Entry = nil then
    Exit(StatusOutOfMemory);
  Result := FindCatalogEntryById(Volume, Node^.CatalogId, Entry^);
  if (Result = StatusSuccess) and (Entry^.RecordType <> RecordFile) then
    Result := StatusCorrupted;
  if Result = StatusSuccess then
  begin
    FileRecord := PCatalogFile(@Entry^.Data[0]);
    StoreForkRecord(Node^.Data, FileRecord^.DataFork);
    Now := BigEndian32(CurrentMacDate);
    FileRecord^.ContentModifyDate := Now;
    FileRecord^.AttributeModifyDate := Now;
    BuildCatalogKey(Key, Entry^.ParentId, @Entry^.Name[0], Entry^.NameLength);
    Result := ReplaceTreeRecord(Volume, HfsDataOf(Volume)^.Catalog, @Key, @Entry^.Data[0], SizeOf(TCatalogFile));
  end;
  if Result = StatusSuccess then
    FillNodeInformation(Node, Entry^);
  FreeKernelMemory(Entry);
end;

{ Writes Length bytes (zeros when Buffer is nil) at Offset of the data
  fork, whose blocks are there. }
function TransferData(Node: PHfsNode; Offset: QWord; Buffer: PByte; Length: QWord): TFileSystemStatus;
var
  Volume: PVolume;
  Hfs: PHfsVolume;
  Done, Block, VolumeBlock, Run, Within, Piece: QWord;
  Success: Boolean;
begin
  Volume := Node^.Common.Volume;
  Hfs := HfsDataOf(Volume);
  Done := 0;
  while Done < Length do
  begin
    Block := (Offset + Done) shr Hfs^.BlockShift;
    Within := (Offset + Done) and (Hfs^.BlockSize - 1);
    if not MapForkBlock(Node^.Data, Block, VolumeBlock, Run) then
      Exit(StatusCorrupted);
    Piece := (Run shl Hfs^.BlockShift) - Within;
    if Piece > Length - Done then
      Piece := Length - Done;
    if Buffer = nil then
      Success := WriteDataZeros(Volume, BlockOffset(Hfs, VolumeBlock) + Within, Piece)
    else
      Success := WriteDataBytes(Volume, BlockOffset(Hfs, VolumeBlock) + Within, Piece, Buffer + Done);
    if not Success then
      Exit(StatusIoError);
    Inc(Done, Piece);
  end;
  Result := StatusSuccess;
end;

function BlocksFor(Hfs: PHfsVolume; Size: QWord): QWord; inline;
begin
  Result := (Size + Hfs^.BlockSize - 1) shr Hfs^.BlockShift;
end;

{ Makes the data fork NewSize bytes long: blocks taken or given back,
  the space between the old end and Fill zeroed. }
function ResizeData(Node: PHfsNode; NewSize: QWord; Fill: QWord): TFileSystemStatus;
var
  Hfs: PHfsVolume;
  Blocks: QWord;
  OldSize: QWord;
begin
  Hfs := HfsDataOf(Node^.Common.Volume);
  Blocks := BlocksFor(Hfs, NewSize);
  if (NewSize > MaximumFileSize) or (Blocks > High(LongWord)) then
    Exit(StatusNoSpace);
  OldSize := Node^.Data.LogicalSize;
  Result := ResizeFork(Node^.Common.Volume, Node^.Data, LongWord(Blocks));
  if Result <> StatusSuccess then
    Exit;
  if Fill > NewSize then
    Fill := NewSize;
  if Fill > OldSize then
    Result := TransferData(Node, OldSize, nil, Fill - OldSize);
  if Result = StatusSuccess then
    Node^.Data.LogicalSize := NewSize;
end;

function CheckWritable(Node: PNode): TFileSystemStatus;
begin
  if Node^.Information.Kind = NodeKindDirectory then
    Exit(StatusIsADirectory);
  if Node^.Information.Kind = NodeKindOther then
    Exit(StatusUnsupported);
  if PHfsNode(Node)^.IsCompressed then
    Exit(StatusUnsupported);
  Result := StatusSuccess;
end;

function WriteData(Node: PNode; Offset: QWord; Buffer: Pointer; ByteCount: QWord;
  out BytesWritten: QWord): TFileSystemStatus;
var
  HfsNode: PHfsNode;
  Finish: QWord;
begin
  BytesWritten := 0;
  HfsNode := PHfsNode(Node);
  Result := CheckWritable(Node);
  if (Result <> StatusSuccess) or (ByteCount = 0) then
    Exit;
  Finish := Offset + ByteCount;
  if (Finish < Offset) or (Finish > MaximumFileSize) then
    Exit(StatusNoSpace);
  if Finish > HfsNode^.Data.LogicalSize then
    Result := ResizeData(HfsNode, Finish, Offset);
  if Result = StatusSuccess then
    Result := TransferData(HfsNode, Offset, PByte(Buffer), ByteCount);
  if Result = StatusSuccess then
    BytesWritten := ByteCount;
  if Result = StatusSuccess then
    Result := StoreDataFork(HfsNode);
end;

function HfsWriteFile(Node: PNode; Offset: QWord; Buffer: Pointer; ByteCount: QWord;
  out BytesWritten: QWord): TFileSystemStatus;
begin
  BeginChange(Node^.Volume);
  Result := FinishChange(Node^.Volume, WriteData(Node, Offset, Buffer, ByteCount, BytesWritten));
end;

function SetSize(Node: PNode; NewSize: QWord): TFileSystemStatus;
begin
  Result := CheckWritable(Node);
  if Result = StatusSuccess then
    Result := ResizeData(PHfsNode(Node), NewSize, NewSize);
  if Result = StatusSuccess then
    Result := StoreDataFork(PHfsNode(Node));
end;

function HfsSetFileSize(Node: PNode; NewSize: QWord): TFileSystemStatus;
begin
  BeginChange(Node^.Volume);
  Result := FinishChange(Node^.Volume, SetSize(Node, NewSize));
end;

procedure SetMountedState(Volume: PVolume; InUse: Boolean); forward;

{ Writes everything out and, on a volume marked in use, marks it
  unmounted (as NTFS's sync marks its volume clean), so a system that
  stops without unmounting leaves it clean; the next change marks it in
  use again (BeginChange). }
function HfsSync(Volume: PVolume): TFileSystemStatus;
var
  Hfs: PHfsVolume;
begin
  Hfs := HfsDataOf(Volume);
  BeginChange(Volume);
  Hfs^.HeaderChanged := True;
  if Hfs^.MarkedInUse then
    SetMountedState(Volume, False);
  Result := FinishChange(Volume, StatusSuccess);
  if Hfs^.MarkedInUse and (Result = StatusSuccess) then
    Hfs^.MarkedCleanBySync := True;
  if (Result = StatusSuccess) and not WriteAlternateHeaders(Volume) then
    Result := StatusIoError;
  if (Result = StatusSuccess) and not FlushCachedDevice(Volume^.Device) then
    Result := StatusIoError;
end;

type
  TTrimContext = record
    Volume: PVolume;
    Discarded: QWord;
  end;
  PTrimContext = ^TTrimContext;

function TrimRun(Context: Pointer; Start, Count: LongWord): Boolean;
var
  Trim: PTrimContext;
  Hfs: PHfsVolume;
begin
  Trim := PTrimContext(Context);
  Hfs := HfsDataOf(Trim^.Volume);
  Result := TrimFreeRange(Trim^.Volume, BlockOffset(Hfs, Start), QWord(Count) shl Hfs^.BlockShift, Trim^.Discarded);
end;

function HfsTrimFreeSpace(Volume: PVolume; var Discarded: QWord): TFileSystemStatus;
var
  Context: TTrimContext;
begin
  Context.Volume := Volume;
  Context.Discarded := Discarded;
  Result := VisitFreeRuns(Volume, @TrimRun, @Context);
  Discarded := Context.Discarded;
end;

procedure HfsBeginAtomicChange(Volume: PVolume);
begin
  BeginChange(Volume);
end;

function HfsEndAtomicChange(Volume: PVolume): TFileSystemStatus;
begin
  Result := FinishChange(Volume, StatusSuccess);
end;

{ --- Mounting writable --------------------------------------------------------- }

procedure SetMountedState(Volume: PVolume; InUse: Boolean);
var
  Hfs: PHfsVolume;
  Attributes: LongWord;
begin
  Hfs := HfsDataOf(Volume);
  Attributes := BigEndian32(Hfs^.Header.Attributes);
  if InUse then
  begin
    Attributes := Attributes and not LongWord(VolumeUnmountedBit);
    if Hfs^.Journal <> nil then
      Hfs^.Header.LastMountedVersion := BigEndian32(LastMountedVersionJournaled)
    else
      Hfs^.Header.LastMountedVersion := BigEndian32(LastMountedVersionOurs);
    Hfs^.Header.WriteCount := BigEndian32(BigEndian32(Hfs^.Header.WriteCount) + 1);
  end
  else
    Attributes := Attributes or VolumeUnmountedBit;
  Hfs^.Header.Attributes := BigEndian32(Attributes);
  Hfs^.HeaderChanged := True;
end;

function StartWriting(Volume: PVolume): TFileSystemStatus;
var
  Hfs: PHfsVolume;
begin
  Hfs := HfsDataOf(Volume);
  Result := PrepareJournalForWriting(Volume);
  if Result <> StatusSuccess then
    Exit;
  BeginChange(Volume);
  SetMountedState(Volume, True);
  Result := FinishChange(Volume, StatusSuccess);
  if (Result = StatusSuccess) and not FlushCachedDevice(Volume^.Device) then
    Result := StatusIoError;
  if Result <> StatusSuccess then
    Exit;
  Hfs^.MarkedInUse := True;
  Result := RemoveLeftoverFiles(Volume);
end;

procedure StopWriting(Volume: PVolume);
var
  Hfs: PHfsVolume;
begin
  Hfs := HfsDataOf(Volume);
  if (Hfs = nil) or not Hfs^.MarkedInUse then
    Exit;
  BeginChange(Volume);
  SetMountedState(Volume, False);
  if FinishChange(Volume, StatusSuccess) = StatusSuccess then
    WriteAlternateHeaders(Volume);
  FlushCachedDevice(Volume^.Device);
  Hfs^.MarkedInUse := False;
  Hfs^.MarkedCleanBySync := False;
end;

procedure HfsUnmountNodes(Volume: PVolume);
begin
  if Volume^.RootNode <> nil then
    FreeNode(PHfsNode(Volume^.RootNode));
  Volume^.RootNode := nil;
end;

end.
