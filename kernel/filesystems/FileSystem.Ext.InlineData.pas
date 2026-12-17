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
  ext4 inline data: small files and directories kept inside their inode.

  The first 60 bytes live in the inode's block array; the rest in the
  value of the extended attribute "system.data", which lives in the
  inode too, after its extra fields. Directories keep their parent's
  inode number in the first 4 bytes and records after it; the records
  in the attribute value form a second run that ends with the value.

  Inline data is read as it is. To change such a file or directory the
  driver moves it into blocks first, as Linux does when inline data no
  longer fits: the attribute is removed and the inline flag cleared.
}
unit FileSystem.Ext.InlineData;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types,
  FileSystem.Ext.Structures,
  FileSystem.Ext.Volume;

const
  { The parent's inode number at the start of an inline directory. }
  InlineDirectoryParentSize = 4;

function NodeHasInlineData(Node: PExtNode): Boolean;

{ Where the "system.data" value is in the node's inode bytes, and how
  long it is (0 and False if there is none). False also when the
  attribute area is damaged. }
function FindInlineDataValue(Node: PExtNode; out ValueOffset, ValueSize: LongWord): Boolean;
{ Where the "system.data" value is: StatusCorrupted if the attribute
  area is damaged (a value past the inode, names running past it, a
  list that does not end) or the size is more than the data holds;
  ValueSize 0 if there is no value. }
function InlineDataLayout(Node: PExtNode; out ValueOffset, ValueSize: LongWord): TFileSystemStatus;
{ How many bytes the inline data can hold: 60 plus the attribute value. }
function InlineDataCapacityOf(Node: PExtNode): LongWord;

{ Reads ByteCount bytes at Offset of an inline file (zeros past what is
  stored, up to the file size). }
function ReadInlineData(Node: PExtNode; Offset, ByteCount: QWord; Buffer: PByte): TFileSystemStatus;

{ The records of an inline directory as one buffer: "." and "..", then
  the records in the block array, then those in the attribute value.
  RunEnds are where each run of records ends (a record never crosses
  one). The caller frees Buffer. }
const
  InlineDirectoryRuns = 3;
type
  TInlineDirectoryImage = record
    Buffer: PByte;
    Size: LongWord;
    RunEnds: array[0..InlineDirectoryRuns - 1] of LongWord;
  end;
function LoadInlineDirectory(Directory: PExtNode; out Image: TInlineDirectoryImage): TFileSystemStatus;
{ Where the run holding Offset ends. }
function InlineRunEnd(const Image: TInlineDirectoryImage; Offset: LongWord): LongWord;

{ Moves an inline file's data into a block and makes it an ordinary
  file (the inode is written). }
function MoveInlineFileToBlocks(Node: PExtNode): TFileSystemStatus;
{ Clears the inline data: the attribute goes, the flag is cleared and
  the block array starts as an empty extent tree (or block map). The
  inode is not written. }
procedure DropInlineData(Node: PExtNode);

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  FileSystem.Ext.Blocks;

const
  InodeAttributeMagic = $EA020000;
  AttributeEntryHeaderSize = 16;
  { e_name_index of "system." names. }
  AttributeIndexSystem = 7;
  DataAttributeName: array[0..3] of Char = ('d', 'a', 't', 'a');

type
  TAttributeEntry = packed record
    NameLength: Byte;
    NameIndex: Byte;
    ValueOffset: Word;
    ValueInode: LongWord;
    ValueSize: LongWord;
    Hash: LongWord;
  end;
  PAttributeEntry = ^TAttributeEntry;

function NodeHasInlineData(Node: PExtNode): Boolean;
begin
  Result := (InodeRecord(Node)^.Flags and InodeFlagInlineData) <> 0;
end;

{ The in-inode attribute area: where its entries start (after the
  magic) and where it ends. False if the inode has none. }
function AttributeArea(Node: PExtNode; out First, Limit: LongWord): Boolean;
var
  Ext: PExtVolume;
  ExtraSize: LongWord;
begin
  Ext := ExtVolumeOf(@Node^.Common);
  First := 0;
  Limit := 0;
  if Ext^.InodeSize <= GoodOldInodeSize then
    Exit(False);
  ExtraSize := PWord(@Node^.InodeBytes[InodeExtraSizeOffset])^;
  if (ExtraSize mod 4 <> 0) or (GoodOldInodeSize + ExtraSize + 4 > Ext^.InodeSize) then
    Exit(False);
  if PLongWord(@Node^.InodeBytes[GoodOldInodeSize + ExtraSize])^ <> InodeAttributeMagic then
    Exit(False);
  First := GoodOldInodeSize + ExtraSize + 4;
  Limit := Ext^.InodeSize;
  Result := True;
end;

function EntrySize(NameLength: LongWord): LongWord;
begin
  Result := (AttributeEntryHeaderSize + NameLength + 3) and not LongWord(3);
end;

{ Walks the entries: Index is the entry's offset; False when the list
  is damaged. Found tells whether "system.data" was found at Index. }
function FindDataEntry(Node: PExtNode; out Index: LongWord; out Found: Boolean): Boolean;
var
  First, Limit: LongWord;
  Entry: PAttributeEntry;
  Steps: LongWord;
begin
  Found := False;
  Index := 0;
  if not AttributeArea(Node, First, Limit) then
    Exit(True);
  Index := First;
  Steps := 0;
  while True do
  begin
    if Index + 4 > Limit then
      Exit(False);
    if PLongWord(@Node^.InodeBytes[Index])^ = 0 then
      Exit(True); { the end of the list }
    if Index + AttributeEntryHeaderSize > Limit then
      Exit(False);
    Entry := PAttributeEntry(@Node^.InodeBytes[Index]);
    if Index + EntrySize(Entry^.NameLength) > Limit then
      Exit(False);
    if (Entry^.NameIndex = AttributeIndexSystem) and (Entry^.NameLength = 4) and
       MemoryIsEqual(@Node^.InodeBytes[Index + AttributeEntryHeaderSize], @DataAttributeName[0], 4) then
    begin
      Found := True;
      Exit(True);
    end;
    Index := Index + EntrySize(Entry^.NameLength);
    Inc(Steps);
    if Steps > MaximumInodeSize then
      Exit(False);
  end;
end;

function FindInlineDataValue(Node: PExtNode; out ValueOffset, ValueSize: LongWord): Boolean;
var
  First, Limit: LongWord;
  Index: LongWord;
  Found: Boolean;
  Entry: PAttributeEntry;
begin
  ValueOffset := 0;
  ValueSize := 0;
  if not FindDataEntry(Node, Index, Found) or not Found then
    Exit(False);
  AttributeArea(Node, First, Limit);
  Entry := PAttributeEntry(@Node^.InodeBytes[Index]);
  { The value is in the inode (never in another inode), after the
    entries' start. }
  if (Entry^.ValueInode <> 0) or (QWord(First) + Entry^.ValueOffset + Entry^.ValueSize > Limit) then
    Exit(False);
  ValueOffset := First + Entry^.ValueOffset;
  ValueSize := Entry^.ValueSize;
  Result := True;
end;

function InlineDataLayout(Node: PExtNode; out ValueOffset, ValueSize: LongWord): TFileSystemStatus;
var
  Index: LongWord;
  Found: Boolean;
begin
  ValueOffset := 0;
  ValueSize := 0;
  if not FindDataEntry(Node, Index, Found) then
    Exit(StatusCorrupted);
  if Found and not FindInlineDataValue(Node, ValueOffset, ValueSize) then
    Exit(StatusCorrupted);
  if InodeSize(InodeRecord(Node)^) > InlineDataCapacity + ValueSize then
    Exit(StatusCorrupted);
  Result := StatusSuccess;
end;

function InlineDataCapacityOf(Node: PExtNode): LongWord;
var
  ValueOffset, ValueSize: LongWord;
begin
  Result := InlineDataCapacity;
  if FindInlineDataValue(Node, ValueOffset, ValueSize) then
    Result := Result + ValueSize;
end;

{ Copies the stored bytes Offset .. Offset + ByteCount (within the
  capacity) of the inline data. }
procedure CopyStoredBytes(Node: PExtNode; Offset, ByteCount: LongWord; Buffer: PByte);
var
  ValueOffset, ValueSize: LongWord;
  InBlockArray: LongWord;
begin
  InBlockArray := 0;
  if Offset < InlineDataCapacity then
  begin
    InBlockArray := InlineDataCapacity - Offset;
    if InBlockArray > ByteCount then
      InBlockArray := ByteCount;
    CopyMemory(Buffer, PByte(@InodeRecord(Node)^.Block[0]) + Offset, InBlockArray);
  end;
  if InBlockArray = ByteCount then
    Exit;
  FindInlineDataValue(Node, ValueOffset, ValueSize);
  CopyMemory(Buffer + InBlockArray, @Node^.InodeBytes[ValueOffset + (Offset + InBlockArray - InlineDataCapacity)],
    ByteCount - InBlockArray);
end;

function ReadInlineData(Node: PExtNode; Offset, ByteCount: QWord; Buffer: PByte): TFileSystemStatus;
var
  Capacity: LongWord;
  Stored: QWord;
  ValueOffset, ValueSize: LongWord;
begin
  Result := InlineDataLayout(Node, ValueOffset, ValueSize);
  if Result <> StatusSuccess then
    Exit;
  Capacity := InlineDataCapacity + ValueSize;
  if Offset < Capacity then
  begin
    Stored := Capacity - Offset;
    if Stored > ByteCount then
      Stored := ByteCount;
    CopyStoredBytes(Node, LongWord(Offset), LongWord(Stored), Buffer);
  end
  else
    Stored := 0;
  if Stored < ByteCount then
    ZeroMemory(Buffer + Stored, ByteCount - Stored);
  Result := StatusSuccess;
end;

{ --- Directories ------------------------------------------------------ }

procedure WriteDotRecord(Buffer: PByte; InodeNumber: LongWord; Dots: LongWord);
var
  Header: PDirectoryEntryHeader;
begin
  Header := PDirectoryEntryHeader(Buffer);
  Header^.InodeNumber := InodeNumber;
  Header^.RecordLength := 12;
  Header^.NameLength := Byte(Dots);
  Header^.FileType := FileTypeDirectory;
  Buffer[DirectoryEntryHeaderSize] := Ord('.');
  if Dots = 2 then
    Buffer[DirectoryEntryHeaderSize + 1] := Ord('.');
end;

function LoadInlineDirectory(Directory: PExtNode; out Image: TInlineDirectoryImage): TFileSystemStatus;
var
  ValueOffset, ValueSize: LongWord;
  InBlockArray: LongWord;
  Size: QWord;
begin
  FillMemory(@Image, SizeOf(Image), 0);
  Result := InlineDataLayout(Directory, ValueOffset, ValueSize);
  if Result <> StatusSuccess then
    Exit;
  { The directory's size says how much of the capacity holds records. }
  Size := InodeSize(InodeRecord(Directory)^);
  if (Size < InlineDataCapacity) or (Size > InlineDataCapacity + ValueSize) then
    Exit(StatusCorrupted);
  ValueSize := LongWord(Size) - InlineDataCapacity;
  InBlockArray := InlineDataCapacity - InlineDirectoryParentSize;
  Image.Size := 24 + InBlockArray + ValueSize;
  Image.Buffer := PByte(AllocateZeroedKernelMemory(Image.Size));
  if Image.Buffer = nil then
    Exit(StatusOutOfMemory);
  WriteDotRecord(Image.Buffer, Directory^.InodeNumber, 1);
  WriteDotRecord(Image.Buffer + 12, PLongWord(@InodeRecord(Directory)^.Block[0])^, 2);
  CopyMemory(Image.Buffer + 24, PByte(@InodeRecord(Directory)^.Block[0]) + InlineDirectoryParentSize,
    InBlockArray);
  if ValueSize > 0 then
    CopyMemory(Image.Buffer + 24 + InBlockArray, @Directory^.InodeBytes[ValueOffset], ValueSize);
  Image.RunEnds[0] := 24;
  Image.RunEnds[1] := 24 + InBlockArray;
  Image.RunEnds[2] := Image.Size;
  Result := StatusSuccess;
end;

function InlineRunEnd(const Image: TInlineDirectoryImage; Offset: LongWord): LongWord;
var
  Run: Integer;
begin
  for Run := 0 to InlineDirectoryRuns - 1 do
    if Offset < Image.RunEnds[Run] then
      Exit(Image.RunEnds[Run]);
  Result := Image.Size;
end;

{ --- Leaving the inode ------------------------------------------------- }

{ Removes the "system.data" entry and its value; the other entries
  and values keep their bytes (values are moved, offsets fixed). }
procedure RemoveDataAttribute(Node: PExtNode);
var
  First, Limit: LongWord;
  Index: LongWord;
  Found: Boolean;
  Entry: PAttributeEntry;
  RemovedSize: LongWord;
  RemovedOffset: Word;
  RemovedValueSize: LongWord;
  RemovedValueRoom: LongWord;
  Cursor: LongWord;
  Other: PAttributeEntry;
  Steps: LongWord;
begin
  if not FindDataEntry(Node, Index, Found) or not Found then
    Exit;
  AttributeArea(Node, First, Limit);
  Entry := PAttributeEntry(@Node^.InodeBytes[Index]);
  RemovedSize := EntrySize(Entry^.NameLength);
  RemovedOffset := Entry^.ValueOffset;
  RemovedValueSize := Entry^.ValueSize;
  RemovedValueRoom := (RemovedValueSize + 3) and not LongWord(3);
  { The entries after it move up (the end marker with them). }
  MoveMemory(@Node^.InodeBytes[Index], @Node^.InodeBytes[Index + RemovedSize], Limit - Index - RemovedSize);
  FillMemory(@Node^.InodeBytes[Limit - RemovedSize], RemovedSize, 0);
  { Its value's room is cleared; values stored before it (lower) move
    up into it so the values stay packed at the end. }
  if (RemovedValueSize > 0) and (QWord(First) + RemovedOffset + RemovedValueRoom <= Limit) then
  begin
    Cursor := First;
    Steps := 0;
    while (Cursor + 4 <= Limit) and (PLongWord(@Node^.InodeBytes[Cursor])^ <> 0) and (Steps < MaximumInodeSize) do
    begin
      Other := PAttributeEntry(@Node^.InodeBytes[Cursor]);
      if (Other^.ValueSize > 0) and (Other^.ValueInode = 0) and (Other^.ValueOffset < RemovedOffset) then
        Other^.ValueOffset := Other^.ValueOffset + RemovedValueRoom;
      Cursor := Cursor + EntrySize(Other^.NameLength);
      Inc(Steps);
    end;
    { Bytes between the entries' end and the removed value shift up. }
    Cursor := First;
    while (Cursor + 4 <= Limit) and (PLongWord(@Node^.InodeBytes[Cursor])^ <> 0) do
      Cursor := Cursor + EntrySize(PAttributeEntry(@Node^.InodeBytes[Cursor])^.NameLength);
    Cursor := Cursor + 4;
    if First + RemovedOffset > Cursor then
      MoveMemory(@Node^.InodeBytes[Cursor + RemovedValueRoom], @Node^.InodeBytes[Cursor],
        First + RemovedOffset - Cursor);
    FillMemory(@Node^.InodeBytes[Cursor], RemovedValueRoom, 0);
  end;
end;

procedure DropInlineData(Node: PExtNode);
var
  Ext: PExtVolume;
begin
  Ext := ExtVolumeOf(@Node^.Common);
  RemoveDataAttribute(Node);
  InodeRecord(Node)^.Flags := InodeRecord(Node)^.Flags and not InodeFlagInlineData;
  FillMemory(@InodeRecord(Node)^.Block[0], BlockPointerSlots * 4, 0);
  if HasIncompatibleFeature(Ext, IncompatibleExtents) then
    InitializeEmptyExtentTree(Node);
end;

function MoveInlineFileToBlocks(Node: PExtNode): TFileSystemStatus;
var
  Size: QWord;
  Data: PByte;
  Ext: PExtVolume;
begin
  Ext := ExtVolumeOf(@Node^.Common);
  Size := InodeSize(InodeRecord(Node)^);
  Data := nil;
  if Size > 0 then
  begin
    Data := PByte(AllocateKernelMemory(Size));
    if Data = nil then
      Exit(StatusOutOfMemory);
    Result := ReadInlineData(Node, 0, Size, Data);
    if Result <> StatusSuccess then
    begin
      FreeKernelMemory(Data);
      Exit;
    end;
  end;
  DropInlineData(Node);
  Result := StatusSuccess;
  if Size > 0 then
  begin
    Result := AllocateBlockRange(Node, 0, LongWord((Size + Ext^.BlockSize - 1) div Ext^.BlockSize));
    if Result = StatusSuccess then
      Result := WriteNodeData(Node, 0, Size, Data);
  end;
  FreeKernelMemory(Data);
  if Result = StatusSuccess then
    Result := WriteNodeInode(Node);
end;

end.
