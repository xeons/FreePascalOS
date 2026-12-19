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
  Reading NTFS directories: the $I30 index, a B+ tree of $FILE_NAME
  keys in collation order.

  The tree's root is the resident $INDEX_ROOT; when it has children its
  entries point at index blocks ("INDX", IndexBlockSize bytes each) in
  $INDEX_ALLOCATION, whose $BITMAP says which blocks are in use. Every
  entry but the last of a node names a file; an entry with a child
  points at the node holding the keys before it, the last entry (no
  key) at the node holding the keys after the node's others.

  Listing walks the nodes in storage order (the root, then every block
  in use) rather than in collation order: every entry of every node is a
  file, so each is listed once. The cursor is the node (0: the root, N:
  block N - 1) and the entry within it.

  Names only in the DOS name space (the 8.3 companions of long names)
  are not listed, and the format's own files (records below 16) are
  neither listed nor found.
}
unit FileSystem.Ntfs.Indexes;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types,
  FileSystem.Ntfs.Structures,
  FileSystem.Ntfs.Volume;

const
  { Deepest tree walked (a loop in a damaged index ends there). }
  MaximumIndexDepth = 32;

type
  { An open directory index. }
  TIndexReader = record
    Volume: PVolume;
    Directory: QWord;
    { A copy of the $INDEX_ROOT value. }
    Root: PByte;
    RootLength: LongWord;
    BlockSize: LongWord;
    { VCNs of index blocks are counted in clusters, or in 512-byte units
      when blocks are smaller than clusters. }
    VcnShift: Byte;
    Allocation: TNtfsStream;
    HasAllocation: Boolean;
    { The $BITMAP of the index (a copy), BitmapLength bytes. }
    Bitmap: PByte;
    BitmapLength: LongWord;
    { One block, read last (its number in BlockNumber, -1: none). }
    Block: PByte;
    BlockNumber: Int64;
  end;

  PIndexReader = ^TIndexReader;

  { A name found in a directory. }
  TIndexMatch = record
    Reference: QWord;
    FileName: TFileNameAttribute;
  end;

function OpenIndex(Volume: PVolume; Directory: QWord; out Reader: TIndexReader): TFileSystemStatus;
procedure CloseIndex(var Reader: TIndexReader);

{ The index of a directory node, kept with the node until it changes. }
function DirectoryIndex(Node: PNtfsNode; out Reader: PIndexReader): TFileSystemStatus;
{ Drops what DirectoryIndex kept (the directory changed, or the node
  goes). }
procedure ForgetDirectoryIndex(Node: PNtfsNode);

{ The index header of the root, checked. }
function RootHeader(var Reader: TIndexReader): PIndexHeader;
{ Reads block BlockNumber (counted in blocks) into Reader.Block and
  returns its index header, checked; StatusCorrupted if damaged. }
function ReadIndexBlock(var Reader: TIndexReader; BlockNumber: QWord; out Header: PIndexHeader): TFileSystemStatus;
{ The block a child pointer (a VCN) names. }
function BlockOfVcn(constref Reader: TIndexReader; Vcn: QWord): QWord;
function BlockIsInUse(constref Reader: TIndexReader; BlockNumber: QWord): Boolean;

{ The entries of a node: the first, the next; nil after the last one
  (which has no key) or at damage (Corrupt). The last entry itself is
  returned too: test IndexEntryFlagLast. }
function FirstIndexEntry(Header: PIndexHeader; Limit: LongWord; out Corrupt: Boolean): PIndexEntryHeader;
function NextIndexEntry(Header: PIndexHeader; Limit: LongWord; Entry: PIndexEntryHeader;
  out Corrupt: Boolean): PIndexEntryHeader;
{ The child VCN of an entry with IndexEntryFlagHasChild. }
function EntryChildVcn(Entry: PIndexEntryHeader): QWord;
{ The key of an entry ($FILE_NAME), nil if it has none or it is too
  short. }
function EntryFileName(Entry: PIndexEntryHeader): PFileNameAttribute;

{ Finds Name in the directory: an exact match first, then one that
  differs in case only. StatusNotFound if there is none. DOS-only names
  match too when AllowDosNames is set. }
function FindName(var Reader: TIndexReader; Name: PWord; NameLength: LongWord; AllowDosNames: Boolean;
  out Match: TIndexMatch): TFileSystemStatus;

{ The next name to list at Cursor (TDirectoryCursor semantics). }
function NextListedName(var Reader: TIndexReader; var Cursor: TDirectoryCursor;
  out Match: TIndexMatch): TFileSystemStatus;

{ Whether a name of a directory is listed and found. }
function NameIsVisible(constref Match: TIndexMatch): Boolean;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  FileSystem.Ntfs.RunLists,
  FileSystem.Ntfs.Streams,
  FileSystem.Ntfs.Names;

const
  IndexEntryHeaderSize = SizeOf(TIndexEntryHeader);

function OpenIndex(Volume: PVolume; Directory: QWord; out Reader: TIndexReader): TFileSystemStatus;
var
  Ntfs: PNtfsVolume;
  Buffer: PByte;
  RootStream: TNtfsStream;
  BitmapStream: TNtfsStream;
  Root: PIndexRoot;
begin
  ZeroMemory(@Reader, SizeOf(Reader));
  Reader.Volume := Volume;
  Reader.Directory := Directory;
  Reader.BlockNumber := -1;
  InitializeStream(Reader.Allocation, AttributeIndexAllocation, @IndexName[0], Length(IndexName));
  Ntfs := NtfsDataOf(Volume);
  Buffer := AllocateRecordBuffer(Volume);
  if Buffer = nil then
    Exit(StatusOutOfMemory);
  Result := ReadMftRecord(Volume, Directory, Buffer);
  if (Result = StatusSuccess) and ((PFileRecordHeader(Buffer)^.Flags and RecordFlagInUse) = 0) then
    Result := StatusCorrupted;
  if Result = StatusSuccess then
  begin
    Result := LoadStream(Volume, Directory, Buffer, AttributeIndexRoot, @IndexName[0], Length(IndexName), RootStream);
    if Result = StatusNotFound then
      Result := StatusNotADirectory;
  end;
  if Result = StatusSuccess then
  begin
    if not RootStream.IsResident or (RootStream.DataSize < SizeOf(TIndexRoot)) then
    begin
      FreeStream(RootStream);
      Result := StatusCorrupted;
    end
    else
    begin
      Reader.Root := RootStream.ResidentValue;
      Reader.RootLength := LongWord(RootStream.DataSize);
      RootStream.ResidentValue := nil;
      FreeStream(RootStream);
    end;
  end;
  if Result = StatusSuccess then
  begin
    Root := PIndexRoot(Reader.Root);
    Reader.BlockSize := Root^.IndexBlockSize;
    if (Root^.IndexedAttributeType <> AttributeFileName) or (Root^.CollationRule <> CollationFileName) or
       (Reader.BlockSize < 512) or (Reader.BlockSize > 65536) or
       ((Reader.BlockSize and (Reader.BlockSize - 1)) <> 0) then
      Result := StatusCorrupted;
    if Reader.BlockSize >= Ntfs^.BytesPerCluster then
      Reader.VcnShift := Ntfs^.ClusterShift
    else
      Reader.VcnShift := 9;
  end;
  if Result = StatusSuccess then
  begin
    Result := LoadStream(Volume, Directory, Buffer, AttributeIndexAllocation, @IndexName[0], Length(IndexName),
      Reader.Allocation);
    if Result = StatusSuccess then
    begin
      Reader.HasAllocation := True;
      if Reader.Allocation.IsResident then
        Result := StatusCorrupted;
    end
    else if Result = StatusNotFound then
      Result := StatusSuccess;
  end;
  if (Result = StatusSuccess) and Reader.HasAllocation then
  begin
    Result := LoadStream(Volume, Directory, Buffer, AttributeBitmap, @IndexName[0], Length(IndexName), BitmapStream);
    if Result = StatusSuccess then
    begin
      if BitmapStream.DataSize > MaximumAttributeListBytes then
        Result := StatusCorrupted
      else
      begin
        Reader.BitmapLength := LongWord(BitmapStream.DataSize);
        Reader.Bitmap := PByte(AllocateKernelMemory(Reader.BitmapLength + 1));
        if Reader.Bitmap = nil then
          Result := StatusOutOfMemory
        else
          Result := ReadStreamSimply(Volume, BitmapStream, 0, Reader.BitmapLength, Reader.Bitmap);
      end;
      FreeStream(BitmapStream);
    end
    else if Result = StatusNotFound then
      Result := StatusCorrupted;
  end;
  FreeKernelMemory(Buffer);
  if Result <> StatusSuccess then
    CloseIndex(Reader);
end;

procedure CloseIndex(var Reader: TIndexReader);
begin
  FreeKernelMemory(Reader.Root);
  Reader.Root := nil;
  FreeKernelMemory(Reader.Bitmap);
  Reader.Bitmap := nil;
  FreeKernelMemory(Reader.Block);
  Reader.Block := nil;
  FreeStream(Reader.Allocation);
end;

function DirectoryIndex(Node: PNtfsNode; out Reader: PIndexReader): TFileSystemStatus;
begin
  Reader := PIndexReader(Node^.IndexCache);
  if Reader <> nil then
    Exit(StatusSuccess);
  Reader := PIndexReader(AllocateKernelMemory(SizeOf(TIndexReader)));
  if Reader = nil then
    Exit(StatusOutOfMemory);
  Result := OpenIndex(Node^.Common.Volume, Node^.RecordNumber, Reader^);
  if Result <> StatusSuccess then
  begin
    FreeKernelMemory(Reader);
    Reader := nil;
    Exit;
  end;
  Node^.IndexCache := Reader;
end;

procedure ForgetDirectoryIndex(Node: PNtfsNode);
var
  Reader: PIndexReader;
begin
  Reader := PIndexReader(Node^.IndexCache);
  if Reader = nil then
    Exit;
  Node^.IndexCache := nil;
  CloseIndex(Reader^);
  FreeKernelMemory(Reader);
end;

{ Checks an index header that may use Limit bytes from its start. }
function HeaderIsSound(Header: PIndexHeader; Limit: LongWord): Boolean;
begin
  Result := (Header^.EntriesOffset >= SizeOf(TIndexHeader)) and ((Header^.EntriesOffset and 7) = 0) and
    (Header^.IndexLength <= Header^.AllocatedSize) and (Header^.AllocatedSize <= Limit) and
    (Header^.EntriesOffset + IndexEntryHeaderSize <= Header^.IndexLength);
end;

function RootHeader(var Reader: TIndexReader): PIndexHeader;
begin
  Result := @PIndexRoot(Reader.Root)^.Index;
  if not HeaderIsSound(Result, Reader.RootLength - 16) then
    Result := nil;
end;

function BlockOfVcn(constref Reader: TIndexReader; Vcn: QWord): QWord;
begin
  Result := (Vcn shl Reader.VcnShift) div Reader.BlockSize;
end;

function BlockIsInUse(constref Reader: TIndexReader; BlockNumber: QWord): Boolean;
begin
  Result := (BlockNumber div 8 < Reader.BitmapLength) and
    ((Reader.Bitmap[BlockNumber div 8] and (1 shl (BlockNumber mod 8))) <> 0);
end;

function ReadIndexBlock(var Reader: TIndexReader; BlockNumber: QWord; out Header: PIndexHeader): TFileSystemStatus;
var
  Offset: QWord;
  Block: PIndexBlockHeader;
begin
  Header := nil;
  if not Reader.HasAllocation then
    Exit(StatusCorrupted);
  Offset := BlockNumber * Reader.BlockSize;
  if (Offset >= Reader.Allocation.DataSize) or (Offset + Reader.BlockSize > Reader.Allocation.DataSize) then
    Exit(StatusCorrupted);
  if Reader.Block = nil then
  begin
    Reader.Block := PByte(AllocateKernelMemory(Reader.BlockSize));
    if Reader.Block = nil then
      Exit(StatusOutOfMemory);
  end;
  if Reader.BlockNumber <> Int64(BlockNumber) then
  begin
    Reader.BlockNumber := -1;
    Result := ReadStreamSimply(Reader.Volume, Reader.Allocation, Offset, Reader.BlockSize, Reader.Block);
    if Result <> StatusSuccess then
      Exit;
    Block := PIndexBlockHeader(Reader.Block);
    if (Block^.Magic <> RecordMagicIndex) or not RemoveFixups(Reader.Block, Reader.BlockSize) or
       ((Block^.IndexBlockVcn shl Reader.VcnShift) <> Offset) then
      Exit(StatusCorrupted);
    Reader.BlockNumber := Int64(BlockNumber);
  end;
  Block := PIndexBlockHeader(Reader.Block);
  if not HeaderIsSound(@Block^.Index, Reader.BlockSize - 24) then
    Exit(StatusCorrupted);
  Header := @Block^.Index;
  Result := StatusSuccess;
end;

function EntryAt(Header: PIndexHeader; Limit: LongWord; Offset: LongWord; out Corrupt: Boolean): PIndexEntryHeader;
var
  Entry: PIndexEntryHeader;
begin
  Result := nil;
  Corrupt := True;
  if Offset + IndexEntryHeaderSize > Header^.IndexLength then
    Exit;
  Entry := PIndexEntryHeader(PByte(Header) + Offset);
  if (Entry^.Length < IndexEntryHeaderSize) or ((Entry^.Length and 7) <> 0) or
     (QWord(Offset) + Entry^.Length > Header^.IndexLength) or
     (IndexEntryHeaderSize + LongWord(Entry^.KeyLength) > Entry^.Length) then
    Exit;
  if ((Entry^.Flags and IndexEntryFlagHasChild) <> 0) and
     (IndexEntryHeaderSize + ((LongWord(Entry^.KeyLength) + 7) and not LongWord(7)) + 8 > Entry^.Length) then
    Exit;
  Corrupt := False;
  Result := Entry;
end;

function FirstIndexEntry(Header: PIndexHeader; Limit: LongWord; out Corrupt: Boolean): PIndexEntryHeader;
begin
  Result := EntryAt(Header, Limit, Header^.EntriesOffset, Corrupt);
end;

function NextIndexEntry(Header: PIndexHeader; Limit: LongWord; Entry: PIndexEntryHeader;
  out Corrupt: Boolean): PIndexEntryHeader;
begin
  Corrupt := False;
  if (Entry^.Flags and IndexEntryFlagLast) <> 0 then
    Exit(nil);
  Result := EntryAt(Header, Limit, LongWord(PByte(Entry) - PByte(Header)) + Entry^.Length, Corrupt);
end;

function EntryChildVcn(Entry: PIndexEntryHeader): QWord;
begin
  Result := PQWord(PByte(Entry) + Entry^.Length - 8)^;
end;

function EntryFileName(Entry: PIndexEntryHeader): PFileNameAttribute;
begin
  Result := nil;
  if ((Entry^.Flags and IndexEntryFlagLast) <> 0) or (Entry^.KeyLength < FileNameHeaderSize) then
    Exit;
  Result := PFileNameAttribute(PByte(Entry) + IndexEntryHeaderSize);
  if FileNameHeaderSize + LongWord(Result^.NameLength) * 2 > Entry^.KeyLength then
    Result := nil;
end;

function NameIsVisible(constref Match: TIndexMatch): Boolean;
begin
  Result := (Match.FileName.NameSpace <> NameSpaceDos) and
    (ReferenceRecord(Match.Reference) >= FirstUserRecord);
end;

procedure TakeMatch(Entry: PIndexEntryHeader; Key: PFileNameAttribute; out Match: TIndexMatch);
begin
  Match.Reference := Entry^.Reference;
  ZeroMemory(@Match.FileName, SizeOf(Match.FileName));
  CopyMemory(@Match.FileName, Key, FileNameHeaderSize + LongWord(Key^.NameLength) * 2);
end;

{ Walks from the root down to a matching key. }
function SearchTree(var Reader: TIndexReader; Name: PWord; NameLength: LongWord; IgnoreCase: Boolean;
  AllowDosNames: Boolean; out Match: TIndexMatch): TFileSystemStatus;
var
  Ntfs: PNtfsVolume;
  Header: PIndexHeader;
  Limit: LongWord;
  Entry: PIndexEntryHeader;
  Key: PFileNameAttribute;
  Corrupt: Boolean;
  Order: Integer;
  Depth: Integer;
  Descend: Boolean;
  Child: QWord;
begin
  Ntfs := NtfsDataOf(Reader.Volume);
  Header := RootHeader(Reader);
  if Header = nil then
    Exit(StatusCorrupted);
  Limit := Reader.RootLength - 16;
  for Depth := 0 to MaximumIndexDepth do
  begin
    Entry := FirstIndexEntry(Header, Limit, Corrupt);
    Descend := False;
    Child := 0;
    while Entry <> nil do
    begin
      Key := EntryFileName(Entry);
      if (Entry^.Flags and IndexEntryFlagLast) = 0 then
      begin
        if Key = nil then
          Exit(StatusCorrupted);
        Order := CompareNames(Ntfs, Name, NameLength, @Key^.Name[0], Key^.NameLength, IgnoreCase);
        if (Order = 0) and (AllowDosNames or (Key^.NameSpace <> NameSpaceDos)) then
        begin
          TakeMatch(Entry, Key, Match);
          Exit(StatusSuccess);
        end;
        { A DOS name equal to the one sought (ignoring case) sits next
          to the long one: keep looking to the right. }
        if Order < 0 then
        begin
          Descend := (Entry^.Flags and IndexEntryFlagHasChild) <> 0;
          if Descend then
            Child := EntryChildVcn(Entry);
          Break;
        end;
      end
      else
      begin
        Descend := (Entry^.Flags and IndexEntryFlagHasChild) <> 0;
        if Descend then
          Child := EntryChildVcn(Entry);
        Break;
      end;
      Entry := NextIndexEntry(Header, Limit, Entry, Corrupt);
    end;
    if Corrupt then
      Exit(StatusCorrupted);
    if not Descend then
      Exit(StatusNotFound);
    Result := ReadIndexBlock(Reader, BlockOfVcn(Reader, Child), Header);
    if Result <> StatusSuccess then
      Exit;
    Limit := Reader.BlockSize - 24;
  end;
  Result := StatusCorrupted;
end;

function FindName(var Reader: TIndexReader; Name: PWord; NameLength: LongWord; AllowDosNames: Boolean;
  out Match: TIndexMatch): TFileSystemStatus;
begin
  Result := SearchTree(Reader, Name, NameLength, False, AllowDosNames, Match);
  if Result = StatusNotFound then
    Result := SearchTree(Reader, Name, NameLength, True, AllowDosNames, Match);
end;

function NextListedName(var Reader: TIndexReader; var Cursor: TDirectoryCursor;
  out Match: TIndexMatch): TFileSystemStatus;
var
  Header: PIndexHeader;
  Limit: LongWord;
  Entry: PIndexEntryHeader;
  Key: PFileNameAttribute;
  Corrupt: Boolean;
  Index: QWord;
  BlockCount: QWord;
begin
  BlockCount := 0;
  if Reader.HasAllocation then
    BlockCount := Reader.Allocation.DataSize div Reader.BlockSize;
  repeat
    if Cursor.Position = 0 then
    begin
      Header := RootHeader(Reader);
      if Header = nil then
        Exit(StatusCorrupted);
      Limit := Reader.RootLength - 16;
    end
    else
    begin
      if Cursor.Position - 1 >= BlockCount then
        Exit(StatusEndOfDirectory);
      if not BlockIsInUse(Reader, Cursor.Position - 1) then
      begin
        Inc(Cursor.Position);
        Cursor.Extra := 0;
        Continue;
      end;
      Result := ReadIndexBlock(Reader, Cursor.Position - 1, Header);
      if Result <> StatusSuccess then
        Exit;
      Limit := Reader.BlockSize - 24;
    end;
    Index := 0;
    Entry := FirstIndexEntry(Header, Limit, Corrupt);
    while (Entry <> nil) and ((Entry^.Flags and IndexEntryFlagLast) = 0) do
    begin
      if Index >= Cursor.Extra then
      begin
        Key := EntryFileName(Entry);
        if Key = nil then
          Exit(StatusCorrupted);
        Cursor.Extra := Index + 1;
        TakeMatch(Entry, Key, Match);
        if NameIsVisible(Match) then
          Exit(StatusSuccess);
      end;
      Inc(Index);
      Entry := NextIndexEntry(Header, Limit, Entry, Corrupt);
    end;
    if Corrupt then
      Exit(StatusCorrupted);
    if not Reader.HasAllocation then
      Exit(StatusEndOfDirectory);
    Inc(Cursor.Position);
    Cursor.Extra := 0;
  until False;
end;

end.
