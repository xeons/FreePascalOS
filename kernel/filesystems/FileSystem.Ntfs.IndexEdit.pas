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
  Changing NTFS directory indexes: adding a name, removing one, and
  rewriting the copy of a file's sizes and times its entry keeps.

  The B+ tree is changed the way ntfs-3g's index.c changes it (this
  follows its ntfs_ie_add, ntfs_ib_split, ntfs_ir_reparent and
  ntfs_index_rm):

    Adding goes into the leaf where the name belongs. A full index
    block is split around its middle entry, which moves up into the
    parent (split first if it is full too); a root that outgrows the
    directory's record moves all its entries into a new block and keeps
    only a last entry pointing there. After either, the search starts
    again from the root.

    Removing an entry of an inner node puts its successor (the first
    entry of the leftmost leaf right of it) in its place. A leaf block
    left empty is freed: the parent's entry that pointed to it is taken
    out and added again from the root (or, when that was the parent's
    last entry, the entry before it gives the last entry its child and
    is added again); a root left with no child becomes a leaf again.

  Nodes are read afresh for every step and written as soon as they are
  changed, and the directory's record (which holds the root) is read
  again after anything that may have changed it (allocating a block
  grows $INDEX_ALLOCATION and $BITMAP there). A parent is found by the
  child pointer it holds, not by remembered offsets.

  The directory's $INDEX_ROOT must be in its base record and its
  $INDEX_ALLOCATION and $BITMAP held by one record each.
}
unit FileSystem.Ntfs.IndexEdit;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types,
  FileSystem.Ntfs.Structures,
  FileSystem.Ntfs.Volume;

{ Adds an entry naming Reference with the key FileName (a $FILE_NAME
  value of KeyLength bytes) to the directory. StatusAlreadyExists if the
  name is there. }
function AddIndexEntry(Volume: PVolume; Directory: QWord; FileName: PFileNameAttribute; KeyLength: LongWord;
  Reference: QWord): TFileSystemStatus;

{ Removes the entry of Name that names record RecordNumber. }
function RemoveIndexEntry(Volume: PVolume; Directory: QWord; Name: PWord; NameLength: LongWord;
  RecordNumber: QWord): TFileSystemStatus;

{ Copies the sizes, times and attributes of FileName into the entry of
  its name that names RecordNumber (StatusNotFound if there is none). }
function UpdateIndexEntry(Volume: PVolume; Directory: QWord; FileName: PFileNameAttribute;
  RecordNumber: QWord): TFileSystemStatus;

{ Makes the empty index of a new directory record: a $INDEX_ROOT of
  file names with no entries. }
function InsertEmptyIndexRoot(Volume: PVolume; Buffer: PByte): TFileSystemStatus;

{ Whether a directory has no entries (only its END entries). }
function IndexIsEmpty(Volume: PVolume; Directory: QWord; out IsEmpty: Boolean): TFileSystemStatus;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  FileSystem.Ntfs.RunLists,
  FileSystem.Ntfs.Streams,
  FileSystem.Ntfs.StreamWrite,
  FileSystem.Ntfs.RecordEdit,
  FileSystem.Ntfs.Names,
  FileSystem.Ntfs.Indexes;

const
  RootVcn = Int64(-1);
  EntryHeaderSize = SizeOf(TIndexEntryHeader);
  BlockHeaderSize = 24;
  { How often an operation starts again after a split, a reparent or a
    re-added entry before the tree is taken for damaged. }
  MaximumRetries = 64;
  { Record space the root leaves free: for $INDEX_ALLOCATION and $BITMAP
    when the directory has no blocks yet, else for their run list and
    bitmap to grow. }
  RootReserveWithoutAllocation = 160;
  RootReserveWithAllocation = 32;

type
  TIndexEditor = record
    Volume: PVolume;
    Directory: QWord;
    { The directory's base record (holding $INDEX_ROOT). }
    RecordBuffer: PByte;
    BlockSize: LongWord;
    VcnShift: Byte;
    Allocation: TNtfsStream;
    Bitmap: TNtfsStream;
    HasAllocation: Boolean;
  end;

  { One node: the root (Vcn = RootVcn) or a block (in Buffer). }
  TIndexNode = record
    Vcn: Int64;
    Buffer: PByte;
    Header: PIndexHeader;
  end;

  TNodePath = record
    Vcns: array[0..MaximumIndexDepth] of Int64;
    Depth: Integer;
  end;

{ --- The editor ------------------------------------------------------ }

function RootAttribute(var Editor: TIndexEditor): PAttributeHeader;
begin
  Result := FindRecordAttribute(Editor.RecordBuffer, AttributeIndexRoot, @IndexName[0], Length(IndexName));
end;

function RootValue(var Editor: TIndexEditor): PIndexRoot;
var
  Attribute: PAttributeHeader;
  ValueLength: LongWord;
  Value: PByte;
begin
  Result := nil;
  Attribute := RootAttribute(Editor);
  if Attribute = nil then
    Exit;
  Value := ResidentValue(Attribute, ValueLength);
  if (Value = nil) or (ValueLength < SizeOf(TIndexRoot)) then
    Exit;
  Result := PIndexRoot(Value);
end;

function LoadStreams(var Editor: TIndexEditor): TFileSystemStatus;
begin
  FreeStream(Editor.Allocation);
  FreeStream(Editor.Bitmap);
  Editor.HasAllocation := False;
  Result := LoadStream(Editor.Volume, Editor.Directory, Editor.RecordBuffer, AttributeIndexAllocation,
    @IndexName[0], Length(IndexName), Editor.Allocation);
  if Result = StatusNotFound then
  begin
    InitializeStream(Editor.Allocation, AttributeIndexAllocation, @IndexName[0], Length(IndexName));
    InitializeStream(Editor.Bitmap, AttributeBitmap, @IndexName[0], Length(IndexName));
    Exit(StatusSuccess);
  end;
  if Result <> StatusSuccess then
    Exit;
  Result := LoadStream(Editor.Volume, Editor.Directory, Editor.RecordBuffer, AttributeBitmap,
    @IndexName[0], Length(IndexName), Editor.Bitmap);
  if Result = StatusNotFound then
    Result := StatusCorrupted;
  if Result <> StatusSuccess then
    Exit;
  if (Editor.Allocation.ExtentCount <> 1) or (Editor.Bitmap.ExtentCount <> 1) or Editor.Allocation.IsResident then
    Exit(StatusUnsupported);
  Editor.HasAllocation := True;
end;

{ Reads the directory's record (and its index streams) again. }
function ReloadRecord(var Editor: TIndexEditor): TFileSystemStatus;
begin
  Result := ReadMftRecord(Editor.Volume, Editor.Directory, Editor.RecordBuffer);
  if Result <> StatusSuccess then
    Exit;
  if RootValue(Editor) = nil then
    Exit(StatusUnsupported);
  Result := LoadStreams(Editor);
end;

procedure CloseEditor(var Editor: TIndexEditor);
begin
  FreeKernelMemory(Editor.RecordBuffer);
  Editor.RecordBuffer := nil;
  FreeStream(Editor.Allocation);
  FreeStream(Editor.Bitmap);
end;

function OpenEditor(Volume: PVolume; Directory: QWord; out Editor: TIndexEditor): TFileSystemStatus;
var
  Root: PIndexRoot;
  Ntfs: PNtfsVolume;
begin
  ZeroMemory(@Editor, SizeOf(Editor));
  Editor.Volume := Volume;
  Editor.Directory := Directory;
  InitializeStream(Editor.Allocation, AttributeIndexAllocation, @IndexName[0], Length(IndexName));
  InitializeStream(Editor.Bitmap, AttributeBitmap, @IndexName[0], Length(IndexName));
  Editor.RecordBuffer := AllocateRecordBuffer(Volume);
  if Editor.RecordBuffer = nil then
    Exit(StatusOutOfMemory);
  Result := ReloadRecord(Editor);
  if Result <> StatusSuccess then
  begin
    CloseEditor(Editor);
    Exit;
  end;
  Ntfs := NtfsDataOf(Volume);
  Root := RootValue(Editor);
  Editor.BlockSize := Root^.IndexBlockSize;
  if (Root^.IndexedAttributeType <> AttributeFileName) or (Root^.CollationRule <> CollationFileName) or
     (Editor.BlockSize < 512) or (Editor.BlockSize > 65536) or ((Editor.BlockSize and (Editor.BlockSize - 1)) <> 0) then
  begin
    CloseEditor(Editor);
    Exit(StatusCorrupted);
  end;
  if Editor.BlockSize >= Ntfs^.BytesPerCluster then
    Editor.VcnShift := Ntfs^.ClusterShift
  else
    Editor.VcnShift := 9;
end;

{ --- Nodes ----------------------------------------------------------- }

function RootHeaderOf(var Editor: TIndexEditor): PIndexHeader;
var
  Root: PIndexRoot;
begin
  Root := RootValue(Editor);
  if Root = nil then
    Exit(nil);
  Result := @Root^.Index;
end;

procedure FreeIndexNode(var Node: TIndexNode);
begin
  FreeKernelMemory(Node.Buffer);
  Node.Buffer := nil;
end;

function LoadNode(var Editor: TIndexEditor; Vcn: Int64; out Node: TIndexNode): TFileSystemStatus;
var
  Block: PIndexBlockHeader;
  Offset: QWord;
begin
  Node.Vcn := Vcn;
  Node.Buffer := nil;
  Node.Header := nil;
  if Vcn = RootVcn then
  begin
    Node.Header := RootHeaderOf(Editor);
    if Node.Header = nil then
      Exit(StatusCorrupted);
    Exit(StatusSuccess);
  end;
  if not Editor.HasAllocation then
    Exit(StatusCorrupted);
  Offset := QWord(Vcn) shl Editor.VcnShift;
  if Offset + Editor.BlockSize > Editor.Allocation.DataSize then
    Exit(StatusCorrupted);
  Node.Buffer := PByte(AllocateKernelMemory(Editor.BlockSize));
  if Node.Buffer = nil then
    Exit(StatusOutOfMemory);
  Result := ReadStreamSimply(Editor.Volume, Editor.Allocation, Offset, Editor.BlockSize, Node.Buffer);
  Block := PIndexBlockHeader(Node.Buffer);
  if (Result = StatusSuccess) and ((Block^.Magic <> RecordMagicIndex) or
     not RemoveFixups(Node.Buffer, Editor.BlockSize) or (Block^.IndexBlockVcn <> QWord(Vcn)) or
     (Block^.Index.AllocatedSize > Editor.BlockSize - BlockHeaderSize) or
     (Block^.Index.IndexLength > Block^.Index.AllocatedSize)) then
    Result := StatusCorrupted;
  if Result <> StatusSuccess then
  begin
    FreeIndexNode(Node);
    Exit;
  end;
  Node.Header := @Block^.Index;
end;

function StoreNode(var Editor: TIndexEditor; var Node: TIndexNode): TFileSystemStatus;
var
  Copy: PByte;
  Block: PIndexBlockHeader;
begin
  if Node.Vcn = RootVcn then
    Exit(WriteMftRecord(Editor.Volume, Editor.Directory, Editor.RecordBuffer));
  Copy := PByte(AllocateKernelMemory(Editor.BlockSize));
  if Copy = nil then
    Exit(StatusOutOfMemory);
  CopyMemory(Copy, Node.Buffer, Editor.BlockSize);
  if not ApplyFixups(Copy, Editor.BlockSize) then
  begin
    FreeKernelMemory(Copy);
    Exit(StatusCorrupted);
  end;
  Block := PIndexBlockHeader(Node.Buffer);
  PWord(@Node.Buffer[Block^.UpdateSequenceOffset])^ := PWord(@Copy[Block^.UpdateSequenceOffset])^;
  Result := WriteStreamBytes(Editor.Volume, Editor.Allocation, QWord(Node.Vcn) shl Editor.VcnShift,
    Editor.BlockSize, Copy);
  FreeKernelMemory(Copy);
end;

{ Room left in a node. The root may grow while its record has room,
  less what giving the directory its first index block (or a longer run
  list) takes. }
function NodeRoom(var Editor: TIndexEditor; constref Node: TIndexNode): LongWord;
var
  Reserve: LongWord;
begin
  if Node.Vcn = RootVcn then
  begin
    Reserve := RootReserveWithAllocation;
    if not Editor.HasAllocation then
      Reserve := RootReserveWithoutAllocation;
    Result := RecordFreeSpace(Editor.RecordBuffer);
    if Result <= Reserve then
      Result := 0
    else
      Result := Result - Reserve;
  end
  else if Node.Header^.IndexLength >= Node.Header^.AllocatedSize then
    Result := 0
  else
    Result := Node.Header^.AllocatedSize - Node.Header^.IndexLength;
end;

{ Grows or shrinks the root's value by Delta bytes at its end (its
  index header pointer stays valid: the root does not move). }
function ResizeRoot(var Editor: TIndexEditor; Delta: LongInt): TFileSystemStatus;
var
  Attribute: PAttributeHeader;
  ValueLength: LongWord;
begin
  Attribute := RootAttribute(Editor);
  if Attribute = nil then
    Exit(StatusCorrupted);
  if ResidentValue(Attribute, ValueLength) = nil then
    Exit(StatusCorrupted);
  Result := ResizeResidentValue(Editor.RecordBuffer, Attribute, LongWord(LongInt(ValueLength) + Delta));
end;

{ --- Entries --------------------------------------------------------- }

function EntryKey(Entry: PIndexEntryHeader): PFileNameAttribute;
begin
  Result := EntryFileName(Entry);
end;

function IsLast(Entry: PIndexEntryHeader): Boolean; inline;
begin
  Result := (Entry^.Flags and IndexEntryFlagLast) <> 0;
end;

function HasChild(Entry: PIndexEntryHeader): Boolean; inline;
begin
  Result := (Entry^.Flags and IndexEntryFlagHasChild) <> 0;
end;

procedure SetChild(Entry: PIndexEntryHeader; Vcn: QWord); inline;
begin
  PQWord(PByte(Entry) + Entry^.Length - 8)^ := Vcn;
end;

function EntriesStart(Header: PIndexHeader): PIndexEntryHeader; inline;
begin
  Result := PIndexEntryHeader(PByte(Header) + Header^.EntriesOffset);
end;

function NextEntry(Entry: PIndexEntryHeader): PIndexEntryHeader; inline;
begin
  Result := PIndexEntryHeader(PByte(Entry) + Entry^.Length);
end;

{ Walks a node's entries checking each; nil past the end or at damage. }
function CheckedNext(Header: PIndexHeader; Entry: PIndexEntryHeader): PIndexEntryHeader;
var
  Corrupt: Boolean;
begin
  Result := NextIndexEntry(Header, Header^.AllocatedSize, Entry, Corrupt);
end;

function CheckedFirst(Header: PIndexHeader): PIndexEntryHeader;
var
  Corrupt: Boolean;
begin
  Result := FirstIndexEntry(Header, Header^.AllocatedSize, Corrupt);
end;

{ The number of entries with keys in a node. }
function KeyCount(Header: PIndexHeader): LongWord;
var
  Entry: PIndexEntryHeader;
begin
  Result := 0;
  Entry := CheckedFirst(Header);
  while (Entry <> nil) and not IsLast(Entry) do
  begin
    Inc(Result);
    Entry := CheckedNext(Header, Entry);
  end;
end;

{ Inserts the entry Source (Source^.Length bytes) before Position; the
  caller made room. }
procedure PutEntry(Header: PIndexHeader; Position: PIndexEntryHeader; Source: PIndexEntryHeader);
var
  Offset: LongWord;
  Size: LongWord;
begin
  Offset := LongWord(PByte(Position) - PByte(Header));
  Size := Source^.Length;
  MoveMemory(PByte(Header) + Offset + Size, PByte(Header) + Offset, Header^.IndexLength - Offset);
  CopyMemory(PByte(Header) + Offset, Source, Size);
  Header^.IndexLength := Header^.IndexLength + Size;
end;

procedure DropEntry(Header: PIndexHeader; Entry: PIndexEntryHeader);
var
  Offset: LongWord;
  Size: LongWord;
begin
  Offset := LongWord(PByte(Entry) - PByte(Header));
  Size := Entry^.Length;
  MoveMemory(PByte(Header) + Offset, PByte(Header) + Offset + Size, Header^.IndexLength - Offset - Size);
  Header^.IndexLength := Header^.IndexLength - Size;
end;

{ A heap copy of an entry with (WithChild) or without a child pointer. }
function CopyEntry(Entry: PIndexEntryHeader; WithChild: Boolean; Child: QWord): PIndexEntryHeader;
var
  BaseLength: LongWord;
  NewLength: LongWord;
begin
  BaseLength := Entry^.Length;
  if HasChild(Entry) then
    BaseLength := BaseLength - 8;
  NewLength := BaseLength;
  if WithChild then
    NewLength := NewLength + 8;
  Result := PIndexEntryHeader(AllocateZeroedKernelMemory(NewLength));
  if Result = nil then
    Exit;
  CopyMemory(Result, Entry, BaseLength);
  Result^.Length := Word(NewLength);
  if WithChild then
  begin
    Result^.Flags := Result^.Flags or IndexEntryFlagHasChild;
    SetChild(Result, Child);
  end
  else
    Result^.Flags := Result^.Flags and not IndexEntryFlagHasChild;
end;

{ Compares the key sought with an entry's (the last entry is after
  every key). }
function CompareWithEntry(Ntfs: PNtfsVolume; Name: PWord; NameLength: LongWord; Entry: PIndexEntryHeader;
  out Order: Integer): Boolean;
var
  Key: PFileNameAttribute;
begin
  if IsLast(Entry) then
  begin
    Order := -1;
    Exit(True);
  end;
  Key := EntryKey(Entry);
  if Key = nil then
    Exit(False);
  Order := CompareNames(Ntfs, Name, NameLength, @Key^.Name[0], Key^.NameLength, False);
  Result := True;
end;

{ --- Searching ------------------------------------------------------- }

type
  TSearchResult = record
    Path: TNodePath;
    { The entry found (or before which the key goes), as an offset in the
      deepest node. }
    EntryOffset: LongWord;
    Found: Boolean;
  end;

{ Walks down to Name: to its entry if there (Found), else to the leaf
  position where it belongs. With RecordNumber <> 0, only an entry
  naming that record counts as found. }
function SearchKey(var Editor: TIndexEditor; Name: PWord; NameLength: LongWord; RecordNumber: QWord;
  out Search: TSearchResult): TFileSystemStatus;
var
  Ntfs: PNtfsVolume;
  Node: TIndexNode;
  Entry: PIndexEntryHeader;
  Order: Integer;
  Vcn: Int64;
begin
  Ntfs := NtfsDataOf(Editor.Volume);
  ZeroMemory(@Search, SizeOf(Search));
  Vcn := RootVcn;
  repeat
    if Search.Path.Depth > MaximumIndexDepth then
      Exit(StatusCorrupted);
    Search.Path.Vcns[Search.Path.Depth] := Vcn;
    Result := LoadNode(Editor, Vcn, Node);
    if Result <> StatusSuccess then
      Exit;
    Entry := CheckedFirst(Node.Header);
    while Entry <> nil do
    begin
      if not CompareWithEntry(Ntfs, Name, NameLength, Entry, Order) then
      begin
        FreeIndexNode(Node);
        Exit(StatusCorrupted);
      end;
      if (Order = 0) and ((RecordNumber = 0) or (ReferenceRecord(Entry^.Reference) = RecordNumber)) then
      begin
        Search.Found := True;
        Search.EntryOffset := LongWord(PByte(Entry) - PByte(Node.Header));
        FreeIndexNode(Node);
        Exit(StatusSuccess);
      end;
      if Order < 0 then
        Break;
      if IsLast(Entry) then
        Break;
      Entry := CheckedNext(Node.Header, Entry);
    end;
    if Entry = nil then
    begin
      FreeIndexNode(Node);
      Exit(StatusCorrupted);
    end;
    Search.EntryOffset := LongWord(PByte(Entry) - PByte(Node.Header));
    if not HasChild(Entry) then
    begin
      FreeIndexNode(Node);
      Exit(StatusSuccess);
    end;
    Vcn := Int64(PQWord(PByte(Entry) + Entry^.Length - 8)^);
    FreeIndexNode(Node);
    Inc(Search.Path.Depth);
  until False;
end;

{ The entry of a node whose child is ChildVcn, or nil. }
function EntryPointingTo(Header: PIndexHeader; ChildVcn: Int64): PIndexEntryHeader;
begin
  Result := CheckedFirst(Header);
  while Result <> nil do
  begin
    if HasChild(Result) and (Int64(PQWord(PByte(Result) + Result^.Length - 8)^) = ChildVcn) then
      Exit;
    if IsLast(Result) then
      Exit(nil);
    Result := CheckedNext(Header, Result);
  end;
end;

{ --- Blocks ---------------------------------------------------------- }

{ Gives the directory $INDEX_ALLOCATION and $BITMAP (it had only a root). }
function CreateAllocation(var Editor: TIndexEditor): TFileSystemStatus;
var
  Attribute: PAttributeHeader;
  Empty: TNtfsStream;
  Zero: QWord;
begin
  Zero := 0;
  Result := InsertResidentAttribute(Editor.RecordBuffer, AttributeBitmap, @IndexName[0], Length(IndexName),
    @Zero, 8, Attribute);
  if Result <> StatusSuccess then
    Exit;
  Result := InsertResidentAttribute(Editor.RecordBuffer, AttributeIndexAllocation, @IndexName[0],
    Length(IndexName), nil, 0, Attribute);
  if Result <> StatusSuccess then
    Exit;
  InitializeStream(Empty, AttributeIndexAllocation, @IndexName[0], Length(IndexName));
  Result := MakeNonResident(Editor.Volume, Editor.RecordBuffer, Attribute, Empty);
  if Result <> StatusSuccess then
    Exit;
  Result := WriteMftRecord(Editor.Volume, Editor.Directory, Editor.RecordBuffer);
  if Result = StatusSuccess then
    Result := ReloadRecord(Editor);
end;

function BitmapBit(var Editor: TIndexEditor; Block: QWord; out IsSet: Boolean): TFileSystemStatus;
var
  Value: Byte;
begin
  IsSet := True;
  if Block div 8 >= Editor.Bitmap.DataSize then
    Exit(StatusSuccess);
  Result := ReadStreamSimply(Editor.Volume, Editor.Bitmap, Block div 8, 1, @Value);
  IsSet := (Value and (1 shl (Block mod 8))) <> 0;
end;

function ChangeBitmapBit(var Editor: TIndexEditor; Block: QWord; Value: Boolean): TFileSystemStatus;
var
  Bits: Byte;
begin
  Result := ReadStreamSimply(Editor.Volume, Editor.Bitmap, Block div 8, 1, @Bits);
  if Result <> StatusSuccess then
    Exit;
  if Value then
    Bits := Bits or Byte(1 shl (Block mod 8))
  else
    Bits := Bits and not Byte(1 shl (Block mod 8));
  Result := WriteStreamBytes(Editor.Volume, Editor.Bitmap, Block div 8, 1, @Bits);
end;

{ Takes a free index block (the allocation grows by one when none is
  free) and returns its VCN. The directory's record changes. }
function AllocateBlock(var Editor: TIndexEditor; out Vcn: Int64): TFileSystemStatus;
var
  Blocks: QWord;
  Block: QWord;
  IsSet: Boolean;
begin
  Vcn := 0;
  if not Editor.HasAllocation then
  begin
    Result := CreateAllocation(Editor);
    if Result <> StatusSuccess then
      Exit;
  end;
  Blocks := Editor.Allocation.DataSize div Editor.BlockSize;
  Block := 0;
  Result := StatusSuccess;
  while Block < Blocks do
  begin
    Result := BitmapBit(Editor, Block, IsSet);
    if Result <> StatusSuccess then
      Exit;
    if not IsSet then
      Break;
    Inc(Block);
  end;
  if Block = Blocks then
  begin
    Result := SetStreamSize(Editor.Volume, Editor.Allocation, (Blocks + 1) * Editor.BlockSize);
    if Result = StatusSuccess then
      Result := InitializeWholeStream(Editor.Volume, Editor.Allocation);
    if (Result = StatusSuccess) and (Editor.Bitmap.DataSize * 8 < Blocks + 1) then
      Result := SetStreamSize(Editor.Volume, Editor.Bitmap, Editor.Bitmap.DataSize + 8);
    if (Result = StatusSuccess) and not Editor.Bitmap.IsResident then
      Result := InitializeWholeStream(Editor.Volume, Editor.Bitmap);
    if Result <> StatusSuccess then
      Exit;
  end;
  Result := ChangeBitmapBit(Editor, Block, True);
  if Result <> StatusSuccess then
    Exit;
  Vcn := Int64((Block * Editor.BlockSize) shr Editor.VcnShift);
  Result := ReloadRecord(Editor);
end;

function FreeBlock(var Editor: TIndexEditor; Vcn: Int64): TFileSystemStatus;
begin
  Result := ChangeBitmapBit(Editor, (QWord(Vcn) shl Editor.VcnShift) div Editor.BlockSize, False);
  if Result = StatusSuccess then
    Result := ReloadRecord(Editor);
end;

{ A new block in memory holding Entries (EntriesLength bytes, ending in
  a last entry). }
function BuildBlock(var Editor: TIndexEditor; Vcn: Int64; Entries: PByte; EntriesLength: LongWord;
  IsInnerNode: Boolean; out Node: TIndexNode): TFileSystemStatus;
var
  Block: PIndexBlockHeader;
  SequenceCount: LongWord;
begin
  Node.Vcn := Vcn;
  Node.Buffer := PByte(AllocateZeroedKernelMemory(Editor.BlockSize));
  Node.Header := nil;
  if Node.Buffer = nil then
    Exit(StatusOutOfMemory);
  Block := PIndexBlockHeader(Node.Buffer);
  SequenceCount := Editor.BlockSize div UpdateSequenceStride + 1;
  Block^.Magic := RecordMagicIndex;
  Block^.UpdateSequenceOffset := $28;
  Block^.UpdateSequenceCount := Word(SequenceCount);
  Block^.IndexBlockVcn := QWord(Vcn);
  Block^.Index.EntriesOffset := (($28 + 2 * SequenceCount + 7) and not LongWord(7)) - BlockHeaderSize;
  Block^.Index.AllocatedSize := Editor.BlockSize - BlockHeaderSize;
  if Block^.Index.EntriesOffset + EntriesLength > Block^.Index.AllocatedSize then
  begin
    FreeIndexNode(Node);
    Exit(StatusCorrupted);
  end;
  Block^.Index.IndexLength := Block^.Index.EntriesOffset + EntriesLength;
  if IsInnerNode then
    Block^.Index.Flags := IndexHeaderFlagHasChildren;
  CopyMemory(PByte(@Block^.Index) + Block^.Index.EntriesOffset, Entries, EntriesLength);
  Node.Header := @Block^.Index;
  Result := StatusSuccess;
end;

{ --- Growing the tree ------------------------------------------------ }

{ Moves every entry of the root into a new block; the root keeps only a
  last entry pointing there. }
function ReparentRoot(var Editor: TIndexEditor): TFileSystemStatus;
var
  NewVcn: Int64;
  Header: PIndexHeader;
  EntriesLength: LongWord;
  Entries: PByte;
  Block: TIndexNode;
  IsInner: Boolean;
  Last: PIndexEntryHeader;
begin
  Result := AllocateBlock(Editor, NewVcn);
  if Result <> StatusSuccess then
    Exit;
  Header := RootHeaderOf(Editor);
  if Header = nil then
    Exit(StatusCorrupted);
  EntriesLength := Header^.IndexLength - Header^.EntriesOffset;
  IsInner := (Header^.Flags and IndexHeaderFlagHasChildren) <> 0;
  Entries := PByte(AllocateKernelMemory(EntriesLength));
  if Entries = nil then
    Exit(StatusOutOfMemory);
  CopyMemory(Entries, PByte(Header) + Header^.EntriesOffset, EntriesLength);
  Result := BuildBlock(Editor, NewVcn, Entries, EntriesLength, IsInner, Block);
  FreeKernelMemory(Entries);
  if Result <> StatusSuccess then
    Exit;
  Result := StoreNode(Editor, Block);
  FreeIndexNode(Block);
  if Result <> StatusSuccess then
    Exit;
  { The root: one last entry with a child. }
  Result := ResizeRoot(Editor, LongInt(EntryHeaderSize + 8) - LongInt(EntriesLength));
  if Result <> StatusSuccess then
    Exit;
  Header := RootHeaderOf(Editor);
  Last := EntriesStart(Header);
  ZeroMemory(Last, EntryHeaderSize + 8);
  Last^.Length := EntryHeaderSize + 8;
  Last^.Flags := IndexEntryFlagLast or IndexEntryFlagHasChild;
  SetChild(Last, QWord(NewVcn));
  Header^.IndexLength := Header^.EntriesOffset + EntryHeaderSize + 8;
  Header^.AllocatedSize := Header^.IndexLength;
  Header^.Flags := IndexHeaderFlagHasChildren;
  Result := WriteMftRecord(Editor.Volume, Editor.Directory, Editor.RecordBuffer);
end;

{ The entry in the middle of a node (by count). }
function MedianEntry(Header: PIndexHeader): PIndexEntryHeader;
var
  Count: LongWord;
  Index: LongWord;
begin
  Count := KeyCount(Header);
  Result := CheckedFirst(Header);
  Index := 0;
  while (Result <> nil) and (Index < Count div 2) do
  begin
    Result := CheckedNext(Header, Result);
    Inc(Index);
  end;
  if (Result <> nil) and IsLast(Result) then
    Result := nil;
end;

function SplitNode(var Editor: TIndexEditor; constref Path: TNodePath; Depth: Integer): TFileSystemStatus; forward;

{ Makes room for Needed bytes in the node at Path depth Depth (a split
  or a reparent); the caller starts again afterwards. }
function MakeRoom(var Editor: TIndexEditor; constref Path: TNodePath; Depth: Integer): TFileSystemStatus;
begin
  if Path.Vcns[Depth] = RootVcn then
    Result := ReparentRoot(Editor)
  else
    Result := SplitNode(Editor, Path, Depth);
end;

{ Splits the block at Path depth Depth around its median entry, which
  moves up into its parent. }
function SplitNode(var Editor: TIndexEditor; constref Path: TNodePath; Depth: Integer): TFileSystemStatus;
var
  Left: TIndexNode;
  Right: TIndexNode;
  Parent: TIndexNode;
  Median: PIndexEntryHeader;
  MedianCopy: PIndexEntryHeader;
  Pointer: PIndexEntryHeader;
  RightVcn: Int64;
  IsInner: Boolean;
  TailStart: LongWord;
  TailLength: LongWord;
  NewLast: TIndexEntryHeader;
  NewLastChild: QWord;
  LastLength: LongWord;
  Needed: LongWord;
begin
  if Depth = 0 then
    Exit(StatusCorrupted);
  Result := LoadNode(Editor, Path.Vcns[Depth], Left);
  if Result <> StatusSuccess then
    Exit;
  Median := MedianEntry(Left.Header);
  if Median = nil then
  begin
    FreeIndexNode(Left);
    Exit(StatusCorrupted);
  end;
  IsInner := (Left.Header^.Flags and IndexHeaderFlagHasChildren) <> 0;
  { The parent must take the median (with a child pointer). }
  Needed := Median^.Length;
  if not HasChild(Median) then
    Needed := Needed + 8;
  Result := LoadNode(Editor, Path.Vcns[Depth - 1], Parent);
  if Result <> StatusSuccess then
  begin
    FreeIndexNode(Left);
    Exit;
  end;
  if NodeRoom(Editor, Parent) < Needed then
  begin
    FreeIndexNode(Left);
    FreeIndexNode(Parent);
    Exit(MakeRoom(Editor, Path, Depth - 1));
  end;
  FreeIndexNode(Parent);
  MedianCopy := CopyEntry(Median, True, QWord(Path.Vcns[Depth]));
  if MedianCopy = nil then
  begin
    FreeIndexNode(Left);
    Exit(StatusOutOfMemory);
  end;
  { The right half: everything after the median. }
  Result := AllocateBlock(Editor, RightVcn);
  if Result = StatusSuccess then
  begin
    TailStart := LongWord(PByte(Median) - PByte(Left.Header)) + Median^.Length;
    TailLength := Left.Header^.IndexLength - TailStart;
    Result := BuildBlock(Editor, RightVcn, PByte(Left.Header) + TailStart, TailLength, IsInner, Right);
    if Result = StatusSuccess then
    begin
      Result := StoreNode(Editor, Right);
      FreeIndexNode(Right);
    end;
  end;
  if Result = StatusSuccess then
  begin
    { The left half: everything before the median, then a last entry
      taking the median's child. }
    ZeroMemory(@NewLast, SizeOf(NewLast));
    NewLast.Flags := IndexEntryFlagLast;
    LastLength := EntryHeaderSize;
    NewLastChild := 0;
    if IsInner then
    begin
      NewLast.Flags := NewLast.Flags or IndexEntryFlagHasChild;
      LastLength := LastLength + 8;
      NewLastChild := PQWord(PByte(Median) + Median^.Length - 8)^;
    end;
    NewLast.Length := Word(LastLength);
    Left.Header^.IndexLength := LongWord(PByte(Median) - PByte(Left.Header));
    CopyMemory(Median, @NewLast, EntryHeaderSize);
    if IsInner then
      SetChild(Median, NewLastChild);
    Left.Header^.IndexLength := Left.Header^.IndexLength + LastLength;
    Result := StoreNode(Editor, Left);
  end;
  FreeIndexNode(Left);
  if Result = StatusSuccess then
  begin
    { The parent: its pointer to the block now names the right half, and
      the median (pointing to the left half) goes before it. }
    Result := LoadNode(Editor, Path.Vcns[Depth - 1], Parent);
    if Result = StatusSuccess then
    begin
      Pointer := EntryPointingTo(Parent.Header, Path.Vcns[Depth]);
      if Pointer = nil then
        Result := StatusCorrupted
      else if NodeRoom(Editor, Parent) < MedianCopy^.Length then
        Result := StatusCorrupted
      else
      begin
        SetChild(Pointer, QWord(RightVcn));
        if Parent.Vcn = RootVcn then
        begin
          { Growing the root's value moves nothing before its end. }
          Result := ResizeRoot(Editor, MedianCopy^.Length);
          if Result = StatusSuccess then
          begin
            Parent.Header := RootHeaderOf(Editor);
            Pointer := EntryPointingTo(Parent.Header, RightVcn);
            PutEntry(Parent.Header, Pointer, MedianCopy);
            Parent.Header^.AllocatedSize := Parent.Header^.IndexLength;
          end;
        end
        else
          PutEntry(Parent.Header, Pointer, MedianCopy);
        if Result = StatusSuccess then
          Result := StoreNode(Editor, Parent);
      end;
      FreeIndexNode(Parent);
    end;
  end;
  FreeKernelMemory(MedianCopy);
end;

{ Adds Entry (a complete index entry without a child) once there is
  room; a split or reparent makes the search start again. }
function InsertEntry(var Editor: TIndexEditor; Entry: PIndexEntryHeader): TFileSystemStatus;
var
  Search: TSearchResult;
  Key: PFileNameAttribute;
  Node: TIndexNode;
  Position: PIndexEntryHeader;
  Attempt: Integer;
  Room: LongWord;
begin
  Key := PFileNameAttribute(PByte(Entry) + EntryHeaderSize);
  for Attempt := 1 to MaximumRetries do
  begin
    Result := SearchKey(Editor, @Key^.Name[0], Key^.NameLength, 0, Search);
    if Result <> StatusSuccess then
      Exit;
    if Search.Found then
      Exit(StatusAlreadyExists);
    Result := LoadNode(Editor, Search.Path.Vcns[Search.Path.Depth], Node);
    if Result <> StatusSuccess then
      Exit;
    Room := NodeRoom(Editor, Node);
    if Room < Entry^.Length then
    begin
      FreeIndexNode(Node);
      Result := MakeRoom(Editor, Search.Path, Search.Path.Depth);
      if Result <> StatusSuccess then
        Exit;
      Continue;
    end;
    if Node.Vcn = RootVcn then
    begin
      Result := ResizeRoot(Editor, Entry^.Length);
      if Result = StatusSuccess then
      begin
        Node.Header := RootHeaderOf(Editor);
        Position := PIndexEntryHeader(PByte(Node.Header) + Search.EntryOffset);
        PutEntry(Node.Header, Position, Entry);
        Node.Header^.AllocatedSize := Node.Header^.IndexLength;
      end;
    end
    else
    begin
      Position := PIndexEntryHeader(PByte(Node.Header) + Search.EntryOffset);
      PutEntry(Node.Header, Position, Entry);
    end;
    if Result = StatusSuccess then
      Result := StoreNode(Editor, Node);
    FreeIndexNode(Node);
    Exit;
  end;
  Result := StatusCorrupted;
end;

{ --- Shrinking the tree ---------------------------------------------- }

function RemoveEntryAt(var Editor: TIndexEditor; Name: PWord; NameLength: LongWord;
  RecordNumber: QWord): TFileSystemStatus; forward;

{ Drops an entry from a node and writes it (the root shrinks). }
function DropAndStore(var Editor: TIndexEditor; var Node: TIndexNode; Entry: PIndexEntryHeader): TFileSystemStatus;
var
  Size: LongWord;
begin
  Size := Entry^.Length;
  DropEntry(Node.Header, Entry);
  if Node.Vcn = RootVcn then
  begin
    Node.Header^.AllocatedSize := Node.Header^.IndexLength;
    Result := ResizeRoot(Editor, -LongInt(Size));
    if Result <> StatusSuccess then
      Exit;
    Node.Header := RootHeaderOf(Editor);
  end;
  Result := StoreNode(Editor, Node);
end;

{ Takes Entry out of Node and adds it again from the root. }
function TakeOutAndAddAgain(var Editor: TIndexEditor; var Node: TIndexNode; Entry: PIndexEntryHeader): TFileSystemStatus;
var
  Copy: PIndexEntryHeader;
begin
  Copy := CopyEntry(Entry, False, 0);
  if Copy = nil then
    Exit(StatusOutOfMemory);
  Result := DropAndStore(Editor, Node, Entry);
  if Result = StatusSuccess then
    Result := InsertEntry(Editor, Copy);
  FreeKernelMemory(Copy);
end;

{ The leaf block at Path depth Depth lost its last entry: it goes. }
function RemoveEmptyLeaf(var Editor: TIndexEditor; constref Path: TNodePath; Depth: Integer): TFileSystemStatus;
var
  Parent: TIndexNode;
  Pointer: PIndexEntryHeader;
  Previous: PIndexEntryHeader;
  Entry: PIndexEntryHeader;
  LeafVcn: Int64;
begin
  if Depth = 0 then
    Exit(StatusCorrupted);
  LeafVcn := Path.Vcns[Depth];
  Result := FreeBlock(Editor, LeafVcn);
  if Result <> StatusSuccess then
    Exit;
  Result := LoadNode(Editor, Path.Vcns[Depth - 1], Parent);
  if Result <> StatusSuccess then
    Exit;
  Pointer := EntryPointingTo(Parent.Header, LeafVcn);
  if Pointer = nil then
    Result := StatusCorrupted
  else if not IsLast(Pointer) then
    { Its key is added again from the root. }
    Result := TakeOutAndAddAgain(Editor, Parent, Pointer)
  else if KeyCount(Parent.Header) = 0 then
  begin
    if Parent.Vcn = RootVcn then
    begin
      { The root becomes a leaf. }
      Pointer^.Flags := Pointer^.Flags and not IndexEntryFlagHasChild;
      Pointer^.Length := EntryHeaderSize;
      Parent.Header^.IndexLength := Parent.Header^.IndexLength - 8;
      Parent.Header^.AllocatedSize := Parent.Header^.IndexLength;
      Parent.Header^.Flags := Parent.Header^.Flags and not IndexHeaderFlagHasChildren;
      Result := ResizeRoot(Editor, -8);
      if Result = StatusSuccess then
        Result := StoreNode(Editor, Parent);
    end
    else
      Result := RemoveEmptyLeaf(Editor, Path, Depth - 1);
  end
  else
  begin
    { The entry before the last one gives it its child and is added
      again from the root. }
    Previous := CheckedFirst(Parent.Header);
    Entry := Previous;
    while (Entry <> nil) and (Entry <> Pointer) do
    begin
      Previous := Entry;
      Entry := CheckedNext(Parent.Header, Entry);
    end;
    if (Entry = nil) or (Previous = Pointer) or not HasChild(Previous) then
      Result := StatusCorrupted
    else
    begin
      SetChild(Pointer, PQWord(PByte(Previous) + Previous^.Length - 8)^);
      Result := TakeOutAndAddAgain(Editor, Parent, Previous);
    end;
  end;
  FreeIndexNode(Parent);
end;

{ Removes an entry of an inner node: its successor takes its place.
  StatusInUse asks the caller to start again (a node was split). }
function RemoveInnerEntry(var Editor: TIndexEditor; constref Search: TSearchResult): TFileSystemStatus;
var
  Node: TIndexNode;
  Leaf: TIndexNode;
  Entry: PIndexEntryHeader;
  Next: PIndexEntryHeader;
  Successor: PIndexEntryHeader;
  Replacement: PIndexEntryHeader;
  Path: TNodePath;
  Vcn: Int64;
  Growth: LongInt;
begin
  Path := Search.Path;
  Result := LoadNode(Editor, Path.Vcns[Path.Depth], Node);
  if Result <> StatusSuccess then
    Exit;
  Entry := PIndexEntryHeader(PByte(Node.Header) + Search.EntryOffset);
  Next := CheckedNext(Node.Header, Entry);
  if (Next = nil) or not HasChild(Next) then
  begin
    FreeIndexNode(Node);
    Exit(StatusCorrupted);
  end;
  { Down the leftmost path right of the entry. }
  Vcn := Int64(PQWord(PByte(Next) + Next^.Length - 8)^);
  repeat
    if Path.Depth >= MaximumIndexDepth then
    begin
      FreeIndexNode(Node);
      Exit(StatusCorrupted);
    end;
    Inc(Path.Depth);
    Path.Vcns[Path.Depth] := Vcn;
    Result := LoadNode(Editor, Vcn, Leaf);
    if Result <> StatusSuccess then
    begin
      FreeIndexNode(Node);
      Exit;
    end;
    Successor := CheckedFirst(Leaf.Header);
    if (Successor = nil) or (HasChild(Successor) = False) then
      Break;
    Vcn := Int64(PQWord(PByte(Successor) + Successor^.Length - 8)^);
    FreeIndexNode(Leaf);
  until False;
  if (Successor = nil) or IsLast(Successor) then
  begin
    FreeIndexNode(Leaf);
    FreeIndexNode(Node);
    Exit(StatusCorrupted);
  end;
  Replacement := CopyEntry(Successor, True, PQWord(PByte(Entry) + Entry^.Length - 8)^);
  if Replacement = nil then
  begin
    FreeIndexNode(Leaf);
    FreeIndexNode(Node);
    Exit(StatusOutOfMemory);
  end;
  Growth := LongInt(Replacement^.Length) - LongInt(Entry^.Length);
  if (Growth > 0) and (NodeRoom(Editor, Node) < LongWord(Growth)) then
  begin
    FreeKernelMemory(Replacement);
    FreeIndexNode(Leaf);
    FreeIndexNode(Node);
    Result := MakeRoom(Editor, Search.Path, Search.Path.Depth);
    if Result = StatusSuccess then
      Result := StatusInUse;
    Exit;
  end;
  { The replacement goes in the entry's place. }
  if Node.Vcn = RootVcn then
  begin
    if Growth > 0 then
    begin
      Result := ResizeRoot(Editor, Growth);
      Node.Header := RootHeaderOf(Editor);
      Entry := PIndexEntryHeader(PByte(Node.Header) + Search.EntryOffset);
    end;
    if Result = StatusSuccess then
    begin
      DropEntry(Node.Header, Entry);
      PutEntry(Node.Header, Entry, Replacement);
      Node.Header^.AllocatedSize := Node.Header^.IndexLength;
      if Growth < 0 then
      begin
        Result := ResizeRoot(Editor, Growth);
        Node.Header := RootHeaderOf(Editor);
      end;
    end;
  end
  else
  begin
    DropEntry(Node.Header, Entry);
    PutEntry(Node.Header, Entry, Replacement);
  end;
  if Result = StatusSuccess then
    Result := StoreNode(Editor, Node);
  FreeKernelMemory(Replacement);
  FreeIndexNode(Node);
  { The successor leaves its leaf. }
  if Result = StatusSuccess then
  begin
    FreeIndexNode(Leaf);
    Result := LoadNode(Editor, Path.Vcns[Path.Depth], Leaf);
    if Result = StatusSuccess then
    begin
      Successor := CheckedFirst(Leaf.Header);
      if KeyCount(Leaf.Header) > 1 then
        Result := DropAndStore(Editor, Leaf, Successor)
      else
        Result := RemoveEmptyLeaf(Editor, Path, Path.Depth);
    end;
  end;
  FreeIndexNode(Leaf);
end;

function RemoveEntryAt(var Editor: TIndexEditor; Name: PWord; NameLength: LongWord;
  RecordNumber: QWord): TFileSystemStatus;
var
  Search: TSearchResult;
  Node: TIndexNode;
  Entry: PIndexEntryHeader;
  Attempt: Integer;
begin
  for Attempt := 1 to MaximumRetries do
  begin
    Result := SearchKey(Editor, Name, NameLength, RecordNumber, Search);
    if Result <> StatusSuccess then
      Exit;
    if not Search.Found then
      Exit(StatusNotFound);
    Result := LoadNode(Editor, Search.Path.Vcns[Search.Path.Depth], Node);
    if Result <> StatusSuccess then
      Exit;
    Entry := PIndexEntryHeader(PByte(Node.Header) + Search.EntryOffset);
    if HasChild(Entry) then
    begin
      FreeIndexNode(Node);
      Result := RemoveInnerEntry(Editor, Search);
      if Result = StatusInUse then
        Continue;
      Exit;
    end;
    if (Node.Vcn = RootVcn) or (KeyCount(Node.Header) > 1) then
      Result := DropAndStore(Editor, Node, Entry)
    else
      Result := RemoveEmptyLeaf(Editor, Search.Path, Search.Path.Depth);
    FreeIndexNode(Node);
    Exit;
  end;
  Result := StatusCorrupted;
end;

{ --- The interface --------------------------------------------------- }

function AddIndexEntry(Volume: PVolume; Directory: QWord; FileName: PFileNameAttribute; KeyLength: LongWord;
  Reference: QWord): TFileSystemStatus;
var
  Editor: TIndexEditor;
  Entry: PIndexEntryHeader;
  EntryLength: LongWord;
begin
  EntryLength := (EntryHeaderSize + KeyLength + 7) and not LongWord(7);
  Entry := PIndexEntryHeader(AllocateZeroedKernelMemory(EntryLength));
  if Entry = nil then
    Exit(StatusOutOfMemory);
  Entry^.Reference := Reference;
  Entry^.Length := Word(EntryLength);
  Entry^.KeyLength := Word(KeyLength);
  CopyMemory(PByte(Entry) + EntryHeaderSize, FileName, KeyLength);
  Result := OpenEditor(Volume, Directory, Editor);
  if Result = StatusSuccess then
  begin
    Result := InsertEntry(Editor, Entry);
    CloseEditor(Editor);
  end;
  FreeKernelMemory(Entry);
end;

function RemoveIndexEntry(Volume: PVolume; Directory: QWord; Name: PWord; NameLength: LongWord;
  RecordNumber: QWord): TFileSystemStatus;
var
  Editor: TIndexEditor;
begin
  Result := OpenEditor(Volume, Directory, Editor);
  if Result <> StatusSuccess then
    Exit;
  Result := RemoveEntryAt(Editor, Name, NameLength, RecordNumber);
  CloseEditor(Editor);
end;

function UpdateIndexEntry(Volume: PVolume; Directory: QWord; FileName: PFileNameAttribute;
  RecordNumber: QWord): TFileSystemStatus;
var
  Editor: TIndexEditor;
  Search: TSearchResult;
  Node: TIndexNode;
  Entry: PIndexEntryHeader;
  Key: PFileNameAttribute;
begin
  Result := OpenEditor(Volume, Directory, Editor);
  if Result <> StatusSuccess then
    Exit;
  Result := SearchKey(Editor, @FileName^.Name[0], FileName^.NameLength, RecordNumber, Search);
  if (Result = StatusSuccess) and not Search.Found then
    Result := StatusNotFound;
  if Result = StatusSuccess then
    Result := LoadNode(Editor, Search.Path.Vcns[Search.Path.Depth], Node);
  if Result = StatusSuccess then
  begin
    Entry := PIndexEntryHeader(PByte(Node.Header) + Search.EntryOffset);
    Key := EntryKey(Entry);
    if Key = nil then
      Result := StatusCorrupted
    else
    begin
      { Everything but the parent, the name's length, space and name. }
      Key^.CreationTime := FileName^.CreationTime;
      Key^.ModificationTime := FileName^.ModificationTime;
      Key^.RecordChangeTime := FileName^.RecordChangeTime;
      Key^.AccessTime := FileName^.AccessTime;
      Key^.AllocatedSize := FileName^.AllocatedSize;
      Key^.DataSize := FileName^.DataSize;
      Key^.FileAttributes := FileName^.FileAttributes;
      Key^.ReparseTagOrExtendedAttributeSize := FileName^.ReparseTagOrExtendedAttributeSize;
      Result := StoreNode(Editor, Node);
    end;
    FreeIndexNode(Node);
  end;
  CloseEditor(Editor);
end;

function InsertEmptyIndexRoot(Volume: PVolume; Buffer: PByte): TFileSystemStatus;
var
  Ntfs: PNtfsVolume;
  Value: array[0..SizeOf(TIndexRoot) + EntryHeaderSize - 1] of Byte;
  Root: PIndexRoot;
  Last: PIndexEntryHeader;
  Attribute: PAttributeHeader;
begin
  Ntfs := NtfsDataOf(Volume);
  ZeroMemory(@Value, SizeOf(Value));
  Root := PIndexRoot(@Value[0]);
  Root^.IndexedAttributeType := AttributeFileName;
  Root^.CollationRule := CollationFileName;
  Root^.IndexBlockSize := Ntfs^.DefaultIndexBlockSize;
  if Ntfs^.DefaultIndexBlockSize >= Ntfs^.BytesPerCluster then
    Root^.ClustersPerIndexBlock := Byte(Ntfs^.DefaultIndexBlockSize shr Ntfs^.ClusterShift)
  else
    Root^.ClustersPerIndexBlock := Byte(Ntfs^.DefaultIndexBlockSize div 512);
  Root^.Index.EntriesOffset := SizeOf(TIndexHeader);
  Root^.Index.IndexLength := SizeOf(TIndexHeader) + EntryHeaderSize;
  Root^.Index.AllocatedSize := Root^.Index.IndexLength;
  Last := PIndexEntryHeader(@Value[SizeOf(TIndexRoot)]);
  Last^.Length := EntryHeaderSize;
  Last^.Flags := IndexEntryFlagLast;
  Result := InsertResidentAttribute(Buffer, AttributeIndexRoot, @IndexName[0], Length(IndexName),
    @Value[0], SizeOf(Value), Attribute);
end;

function IndexIsEmpty(Volume: PVolume; Directory: QWord; out IsEmpty: Boolean): TFileSystemStatus;
var
  Editor: TIndexEditor;
  Header: PIndexHeader;
  First: PIndexEntryHeader;
begin
  IsEmpty := False;
  Result := OpenEditor(Volume, Directory, Editor);
  if Result <> StatusSuccess then
    Exit;
  Header := RootHeaderOf(Editor);
  First := CheckedFirst(Header);
  if First = nil then
    Result := StatusCorrupted
  else
    { A tree's keys all sit in nodes the root leads to: a root with
      only a last entry and no child holds none. }
    IsEmpty := IsLast(First) and not HasChild(First);
  CloseEditor(Editor);
end;

end.
