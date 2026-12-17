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
  Directories on ext2/3/4: reading, finding, adding and removing names.

  Small directories are linear: their blocks are searched one after
  another (FileSystem.Ext.DirectoryBlocks has the records). Large ones
  may have an htree index (FileSystem.Ext.DirectoryIndex), used to find
  and add names; it is read linearly for listing (its index blocks look
  like empty records). A damaged index is not trusted: names are then
  looked up linearly, and adding to the directory is refused.
}
unit FileSystem.Ext.Directories;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types,
  FileSystem.Ext.Structures,
  FileSystem.Ext.Volume;

type
  TExtDirectoryEntry = record
    Name: TFileName;
    NameLength: LongWord;
    InodeNumber: LongWord;
    FileType: Byte;
    { Byte offset of the record within the directory. }
    Offset: QWord;
  end;

{ Returns the next live entry at or after Cursor.Position, skipping "."
  and ".." unless IncludeDots is set. }
function NextDirectoryEntry(Directory: PExtNode; var Cursor: TDirectoryCursor;
  IncludeDots: Boolean; out Entry: TExtDirectoryEntry): TFileSystemStatus;
function FindDirectoryEntry(Directory: PExtNode; Name: PChar;
  out Entry: TExtDirectoryEntry): TFileSystemStatus;
function DirectoryIsEmpty(Directory: PExtNode; out IsEmpty: Boolean): TFileSystemStatus;

function AddDirectoryEntry(Directory: PExtNode; Name: PChar; InodeNumber: LongWord;
  FileType: Byte): TFileSystemStatus;
function RemoveDirectoryEntry(Directory: PExtNode; Name: PChar): TFileSystemStatus;
{ Points the ".." entry of Directory at NewParent. }
function SetParentEntry(Directory: PExtNode; NewParent: LongWord): TFileSystemStatus;

{ Fills a new directory's first block with "." and ".." (and the
  checksum tail) and writes it. The block must already be allocated. }
function WriteInitialDirectoryBlock(Directory: PExtNode; ParentInode: LongWord): TFileSystemStatus;

{ Readies a directory for a name to be added or removed: an inline one
  (ext4 inline data) is moved into a block first. }
function PrepareDirectoryForChange(Directory: PExtNode): TFileSystemStatus;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Memory.KernelHeap,
  FileSystem.Ext.Blocks,
  FileSystem.Ext.DirectoryBlocks,
  FileSystem.Ext.DirectoryIndex,
  FileSystem.Ext.DirectoryNames,
  FileSystem.Ext.EncryptedNames,
  FileSystem.Ext.Encryption,
  FileSystem.Ext.InlineData;

{ The name of a record is "." or "..". }
function IsDotRecord(Name: PChar; Length: LongWord): Boolean;
begin
  Result := ((Length = 1) and (Name[0] = '.')) or ((Length = 2) and (Name[0] = '.') and (Name[1] = '.'));
end;

{ A key for the stored name (a long no-key name matched through its
  digest). }
function OpenStoredNameKey(Directory: PExtNode; const Stored: TStoredName; out Key: PNameKey;
  ExactOnly: Boolean = False): TFileSystemStatus;
begin
  Result := OpenNameKey(Directory, @Stored.Bytes[0], Stored.Length, Key, ExactOnly);
  if (Result = StatusSuccess) and Stored.UsesNoKey then
    Key^.NoKey := @Stored.NoKey;
end;

procedure CopyStoredName(const Stored: TStoredName; var Entry: TExtDirectoryEntry);
begin
  CopyMemory(@Entry.Name[0], @Stored.Bytes[0], Stored.Length);
  Entry.Name[Stored.Length] := #0;
  Entry.NameLength := Stored.Length;
end;

{ --- Reading --------------------------------------------------------- }

{ The next entry of an inline directory: its records are read from the
  inode each time (they are few). }
function NextInlineEntry(Directory: PExtNode; var Cursor: TDirectoryCursor;
  IncludeDots: Boolean; out Entry: TExtDirectoryEntry): TFileSystemStatus;
var
  Ext: PExtVolume;
  Image: TInlineDirectoryImage;
  Item: TDirectoryRecord;
  Offset: LongWord;
begin
  Ext := ExtVolumeOf(@Directory^.Common);
  Result := LoadInlineDirectory(Directory, Image);
  if Result <> StatusSuccess then
    Exit;
  Result := StatusEndOfDirectory;
  while Cursor.Position < Image.Size do
  begin
    Offset := LongWord(Cursor.Position);
    if not ReadRecordAt(Ext, Image.Buffer, Offset, InlineRunEnd(Image, Offset), Item) then
    begin
      Result := StatusCorrupted;
      Break;
    end;
    Cursor.Position := Cursor.Position + Item.RecordLength;
    if Item.InodeNumber = 0 then
      Continue;
    CopyMemory(@Entry.Name[0], Image.Buffer + Offset + DirectoryEntryHeaderSize, Item.NameLength);
    Entry.Name[Item.NameLength] := #0;
    Entry.NameLength := Item.NameLength;
    Entry.InodeNumber := Item.InodeNumber;
    Entry.Offset := Offset;
    Entry.FileType := Item.FileType;
    if (not IncludeDots) and (Offset < Image.RunEnds[0]) then
      Continue;
    Result := StatusSuccess;
    Break;
  end;
  FreeKernelMemory(Image.Buffer);
end;

function FindInlineEntry(Directory: PExtNode; const Stored: TStoredName; out Entry: TExtDirectoryEntry): TFileSystemStatus;
var
  Cursor: TDirectoryCursor;
  Key: PNameKey;
begin
  Result := OpenStoredNameKey(Directory, Stored, Key);
  if Result <> StatusSuccess then
    Exit;
  Cursor.Position := 0;
  Cursor.Extra := 0;
  repeat
    Result := NextInlineEntry(Directory, Cursor, True, Entry);
    if Result = StatusEndOfDirectory then
      Result := StatusNotFound;
  until (Result <> StatusSuccess) or NameKeyMatches(Key, @Entry.Name[0], Entry.NameLength);
  CloseNameKey(Key);
end;

function NextDirectoryEntry(Directory: PExtNode; var Cursor: TDirectoryCursor;
  IncludeDots: Boolean; out Entry: TExtDirectoryEntry): TFileSystemStatus;
var
  Ext: PExtVolume;
  BlockCount: LongWord;
  LogicalBlock: QWord;
  OffsetInBlock: LongWord;
  Buffer: PByte;
  PhysicalBlock: QWord;
  Item: TDirectoryRecord;
  Limit: LongWord;
begin
  Ext := ExtVolumeOf(@Directory^.Common);
  if NodeHasInlineData(Directory) then
    Exit(NextInlineEntry(Directory, Cursor, IncludeDots, Entry));
  BlockCount := DirectoryBlockCount(Directory);
  Buffer := nil;
  Result := StatusEndOfDirectory;
  repeat
    LogicalBlock := Cursor.Position div Ext^.BlockSize;
    if LogicalBlock >= BlockCount then
    begin
      Result := StatusEndOfDirectory;
      Break;
    end;
    OffsetInBlock := LongWord(Cursor.Position mod Ext^.BlockSize);
    if Buffer = nil then
    begin
      { Cursor.Extra remembers the block whose checksum was checked. }
      Result := LoadDirectoryBlock(Directory, LongWord(LogicalBlock), DirectoryBlockEither,
        Cursor.Extra <> LogicalBlock + 1, Buffer, PhysicalBlock);
      if Result <> StatusSuccess then
        Break;
      Cursor.Extra := LogicalBlock + 1;
    end;
    { The records end before the tail, except where a record (an index
      block's) spans the whole block. }
    Limit := LongWord(Ext^.BlockSize);
    if not ReadRecordAt(Ext, Buffer, OffsetInBlock, Limit, Item) then
    begin
      Result := StatusCorrupted;
      Break;
    end;
    Cursor.Position := Cursor.Position + Item.RecordLength;
    if Item.InodeNumber <> 0 then
    begin
      CopyMemory(@Entry.Name[0], Buffer + OffsetInBlock + DirectoryEntryHeaderSize, Item.NameLength);
      Entry.Name[Item.NameLength] := #0;
      Entry.NameLength := Item.NameLength;
      Entry.InodeNumber := Item.InodeNumber;
      Entry.Offset := LogicalBlock * Ext^.BlockSize + OffsetInBlock;
      Entry.FileType := Item.FileType;
    end;
    if (Cursor.Position mod Ext^.BlockSize) = 0 then
    begin
      FreeKernelMemory(Buffer);
      Buffer := nil;
    end;
    if Item.InodeNumber = 0 then
      Continue;
    if (not IncludeDots) and IsDotRecord(@Entry.Name[0], Entry.NameLength) then
      Continue;
    Result := StatusSuccess;
    Break;
  until False;
  FreeKernelMemory(Buffer);
end;

{ The name of a record matches the name looked for. }
function RecordNameMatches(Buffer: PByte; const Item: TDirectoryRecord; Key: PNameKey): Boolean;
begin
  Result := (Item.InodeNumber <> 0) and
    NameKeyMatches(Key, Buffer + Item.Offset + DirectoryEntryHeaderSize, Item.NameLength);
end;

{ Searches every block in turn. }
function FindLinearly(Directory: PExtNode; const Stored: TStoredName; out Entry: TExtDirectoryEntry;
  ExactOnly: Boolean = False): TFileSystemStatus;
var
  Ext: PExtVolume;
  BlockCount: LongWord;
  LogicalBlock: LongWord;
  Buffer: PByte;
  PhysicalBlock: QWord;
  Offset: LongWord;
  Item: TDirectoryRecord;
  Key: PNameKey;
begin
  Ext := ExtVolumeOf(@Directory^.Common);
  BlockCount := DirectoryBlockCount(Directory);
  Result := OpenStoredNameKey(Directory, Stored, Key, ExactOnly);
  if Result <> StatusSuccess then
    Exit;
  LogicalBlock := 0;
  while LogicalBlock < BlockCount do
  begin
    Result := LoadDirectoryBlock(Directory, LogicalBlock, DirectoryBlockEither, True, Buffer, PhysicalBlock);
    if Result <> StatusSuccess then
    begin
      CloseNameKey(Key);
      Exit;
    end;
    Offset := 0;
    while Offset < Ext^.BlockSize do
    begin
      if not ReadRecordAt(Ext, Buffer, Offset, LongWord(Ext^.BlockSize), Item) then
      begin
        FreeKernelMemory(Buffer);
        CloseNameKey(Key);
        Exit(StatusCorrupted);
      end;
      if RecordNameMatches(Buffer, Item, Key) then
      begin
        CopyStoredName(Stored, Entry);
        Entry.InodeNumber := Item.InodeNumber;
        Entry.FileType := Item.FileType;
        Entry.Offset := QWord(LogicalBlock) * Ext^.BlockSize + Offset;
        FreeKernelMemory(Buffer);
        CloseNameKey(Key);
        Exit(StatusSuccess);
      end;
      Offset := Offset + Item.RecordLength;
    end;
    FreeKernelMemory(Buffer);
    Inc(LogicalBlock);
  end;
  CloseNameKey(Key);
  Result := StatusNotFound;
end;

{ Finds the entry of a stored name. }
function FindStoredEntry(Directory: PExtNode; const Stored: TStoredName;
  out Entry: TExtDirectoryEntry): TFileSystemStatus;
var
  Ext: PExtVolume;
  Indexed: TIndexedEntry;
begin
  Ext := ExtVolumeOf(@Directory^.Common);
  if (Stored.Length = 0) or (Stored.Length > MaximumExtNameLength) then
    Exit(StatusNotFound);
  if NodeHasInlineData(Directory) then
    Exit(FindInlineEntry(Directory, Stored, Entry));
  { "." and ".." are in block 0, not in the index; a long no-key name
    has no hash to follow. }
  if DirectoryUsesIndex(Directory) and not IsDotRecord(PChar(@Stored.Bytes[0]), Stored.Length) and
     not Stored.UsesNoKey then
  begin
    Result := FindIndexedEntry(Directory, @Stored.Bytes[0], Stored.Length, Indexed);
    if Result = StatusSuccess then
    begin
      CopyStoredName(Stored, Entry);
      Entry.InodeNumber := Indexed.InodeNumber;
      Entry.FileType := Indexed.FileType;
      Entry.Offset := QWord(Indexed.LogicalBlock) * Ext^.BlockSize + Indexed.OffsetInBlock;
    end;
    { A damaged index: the names may still all be there. }
    if Result <> StatusCorrupted then
      Exit;
  end;
  Result := FindLinearly(Directory, Stored, Entry);
end;

function FindDirectoryEntry(Directory: PExtNode; Name: PChar;
  out Entry: TExtDirectoryEntry): TFileSystemStatus;
var
  Stored: TStoredName;
  NameLength: LongWord;
begin
  NameLength := TextLength(Name);
  if (NameLength = 0) or (NameLength > MaximumExtNameLength) then
    Exit(StatusNotFound);
  Result := StoredNameForLookup(Directory, Name, Stored);
  if Result = StatusSuccess then
    Result := FindStoredEntry(Directory, Stored, Entry);
  if Result = StatusSuccess then
  begin
    CopyMemory(@Entry.Name[0], Name, NameLength);
    Entry.Name[NameLength] := #0;
    Entry.NameLength := NameLength;
  end;
end;

function DirectoryIsEmpty(Directory: PExtNode; out IsEmpty: Boolean): TFileSystemStatus;
var
  Cursor: TDirectoryCursor;
  Entry: TExtDirectoryEntry;
begin
  Cursor.Position := 0;
  Cursor.Extra := 0;
  Result := NextDirectoryEntry(Directory, Cursor, False, Entry);
  IsEmpty := Result = StatusEndOfDirectory;
  if (Result = StatusEndOfDirectory) or (Result = StatusSuccess) then
    Result := StatusSuccess;
end;

{ --- Writing --------------------------------------------------------- }

type
  TMovedEntry = record
    InodeNumber: LongWord;
    FileType: Byte;
    Name: TFileName;
    NameLength: LongWord;
  end;
  PMovedEntry = ^TMovedEntry;

function AddLinearly(Directory: PExtNode; Name: PByte; NameLength: LongWord; InodeNumber: LongWord;
  FileType: Byte): TFileSystemStatus; forward;

{ Moves an inline directory into a block of its own: "." and "..", then
  its names in their order. }
function MoveInlineDirectoryToBlock(Directory: PExtNode): TFileSystemStatus;
var
  Ext: PExtVolume;
  Cursor: TDirectoryCursor;
  Entry: TExtDirectoryEntry;
  Entries: PMovedEntry;
  Count: LongWord;
  Capacity: LongWord;
  Parent: LongWord;
  Index: LongWord;
begin
  Ext := ExtVolumeOf(@Directory^.Common);
  Parent := PLongWord(@InodeRecord(Directory)^.Block[0])^;
  { An inline directory holds less than an inode's size of records. }
  Capacity := Ext^.InodeSize div DirectoryRecordLength(1) + 1;
  Entries := PMovedEntry(AllocateKernelMemory(QWord(Capacity) * SizeOf(TMovedEntry)));
  if Entries = nil then
    Exit(StatusOutOfMemory);
  Count := 0;
  Cursor.Position := 0;
  Cursor.Extra := 0;
  repeat
    Result := NextInlineEntry(Directory, Cursor, False, Entry);
    if Result = StatusSuccess then
    begin
      if Count >= Capacity then
      begin
        Result := StatusCorrupted;
        Break;
      end;
      Entries[Count].InodeNumber := Entry.InodeNumber;
      Entries[Count].FileType := Entry.FileType;
      Entries[Count].Name := Entry.Name;
      Entries[Count].NameLength := Entry.NameLength;
      Inc(Count);
    end;
  until Result <> StatusSuccess;
  if Result = StatusEndOfDirectory then
    Result := StatusSuccess;

  if Result = StatusSuccess then
  begin
    DropInlineData(Directory);
    SetInodeSize(InodeRecord(Directory)^, 0);
    Result := AllocateBlockRange(Directory, 0, 1);
  end;
  if Result = StatusSuccess then
  begin
    SetInodeSize(InodeRecord(Directory)^, Ext^.BlockSize);
    Result := WriteInitialDirectoryBlock(Directory, Parent);
  end;
  Index := 0;
  while (Result = StatusSuccess) and (Index < Count) do
  begin
    Result := AddLinearly(Directory, PByte(@Entries[Index].Name[0]), Entries[Index].NameLength,
      Entries[Index].InodeNumber, Entries[Index].FileType);
    Inc(Index);
  end;
  FreeKernelMemory(Entries);
  RefreshNodeInformation(Directory);
  if Result = StatusSuccess then
    Result := WriteNodeInode(Directory);
end;

function PrepareDirectoryForChange(Directory: PExtNode): TFileSystemStatus;
begin
  if NodeHasInlineData(Directory) then
    Result := MoveInlineDirectoryToBlock(Directory)
  else
    Result := StatusSuccess;
end;

{ Adds Name to a linear directory: into the first block with room, or a
  new block at the end. }
function AddLinearly(Directory: PExtNode; Name: PByte; NameLength: LongWord; InodeNumber: LongWord;
  FileType: Byte): TFileSystemStatus;
var
  Ext: PExtVolume;
  BlockCount: LongWord;
  LogicalBlock: LongWord;
  Buffer: PByte;
  PhysicalBlock: QWord;
begin
  Ext := ExtVolumeOf(@Directory^.Common);
  BlockCount := DirectoryBlockCount(Directory);
  LogicalBlock := 0;
  while LogicalBlock < BlockCount do
  begin
    Result := LoadDirectoryBlock(Directory, LogicalBlock, DirectoryBlockLeaf, True, Buffer, PhysicalBlock);
    if Result <> StatusSuccess then
      Exit;
    if TryPlaceInBlock(Ext, Buffer, Name, NameLength, InodeNumber, FileType) then
    begin
      Result := StoreDirectoryBlock(Directory, PhysicalBlock, Buffer);
      FreeKernelMemory(Buffer);
      Exit;
    end;
    FreeKernelMemory(Buffer);
    Inc(LogicalBlock);
  end;

  { No room anywhere: add a block holding just this entry. }
  Result := AppendDirectoryBlock(Directory, LogicalBlock, PhysicalBlock);
  if Result <> StatusSuccess then
    Exit;
  Buffer := PByte(AllocateZeroedKernelMemory(Ext^.BlockSize));
  if Buffer = nil then
    Exit(StatusOutOfMemory);
  WriteEntryAt(Ext, Buffer, 0, InodeNumber, UsableBlockBytes(Ext), Name, NameLength, FileType);
  Result := StoreDirectoryBlock(Directory, PhysicalBlock, Buffer);
  FreeKernelMemory(Buffer);
  if Result = StatusSuccess then
    Result := WriteNodeInode(Directory);
end;

{ An index flag on a volume without the feature: the directory is
  linear (as e2fsck would have it), and a linear change outdates the
  index, so the flag goes. }
function DropUnusableIndexFlag(Directory: PExtNode): TFileSystemStatus;
begin
  Result := StatusSuccess;
  if ((InodeRecord(Directory)^.Flags and InodeFlagIndexedDirectory) <> 0) and
     not DirectoryUsesIndex(Directory) then
  begin
    InodeRecord(Directory)^.Flags := InodeRecord(Directory)^.Flags and not InodeFlagIndexedDirectory;
    Result := WriteNodeInode(Directory);
  end;
end;

{ True when a linear directory of one full block should become indexed
  before this name is added. }
function NeedsIndexFor(Directory: PExtNode; Name: PByte; NameLength: LongWord): Boolean;
var
  Ext: PExtVolume;
  Buffer: PByte;
  PhysicalBlock: QWord;
  Probe: array[0..MaximumExtNameLength] of Char;
begin
  Ext := ExtVolumeOf(@Directory^.Common);
  Result := False;
  if DirectoryBlockCount(Directory) <> 1 then
    Exit;
  if LoadDirectoryBlock(Directory, 0, DirectoryBlockLeaf, True, Buffer, PhysicalBlock) <> StatusSuccess then
    Exit;
  { Trial placement in a copy that is thrown away. }
  CopyMemory(@Probe[0], Name, NameLength);
  Result := not TryPlaceInBlock(Ext, Buffer, PByte(@Probe[0]), NameLength, 1, 0);
  FreeKernelMemory(Buffer);
end;

function AddDirectoryEntry(Directory: PExtNode; Name: PChar; InodeNumber: LongWord;
  FileType: Byte): TFileSystemStatus;
var
  Stored: TStoredName;
  NameLength: LongWord;
  Converted: Boolean;
begin
  Result := PrepareDirectoryForChange(Directory);
  if Result <> StatusSuccess then
    Exit;
  NameLength := TextLength(Name);
  if (NameLength = 0) or (NameLength > MaximumExtNameLength) or
     not NameIsAcceptable(Directory, PByte(Name), NameLength) then
    Exit(StatusInvalidName);
  Result := StoredNameForAdding(Directory, Name, Stored);
  if Result <> StatusSuccess then
    Exit;
  Result := DropUnusableIndexFlag(Directory);
  if Result <> StatusSuccess then
    Exit;
  if not DirectoryUsesIndex(Directory) and NeedsIndexFor(Directory, @Stored.Bytes[0], Stored.Length) then
  begin
    Result := ConvertToIndexedDirectory(Directory, Converted);
    if Result <> StatusSuccess then
      Exit;
  end;
  if DirectoryUsesIndex(Directory) then
    Result := AddIndexedEntry(Directory, @Stored.Bytes[0], Stored.Length, InodeNumber, FileType)
  else
    Result := AddLinearly(Directory, @Stored.Bytes[0], Stored.Length, InodeNumber, FileType);
end;

function RemoveDirectoryEntry(Directory: PExtNode; Name: PChar): TFileSystemStatus;
var
  Ext: PExtVolume;
  Stored: TStoredName;
  Entry: TExtDirectoryEntry;
  Indexed: TIndexedEntry;
  Offset: QWord;
  Buffer: PByte;
  PhysicalBlock: QWord;
begin
  Ext := ExtVolumeOf(@Directory^.Common);
  Result := PrepareDirectoryForChange(Directory);
  if Result = StatusSuccess then
    Result := DropUnusableIndexFlag(Directory);
  if Result = StatusSuccess then
    Result := StoredNameForLookup(Directory, Name, Stored);
  if Result <> StatusSuccess then
    Exit;
  { Through the index only: changing a directory whose index is damaged
    would make it worse. }
  { The very name first: in a folder that folds case another may fold
    the same (a rename that changes only case adds it before this goes). }
  if DirectoryUsesIndex(Directory) and not Stored.UsesNoKey then
  begin
    Result := FindIndexedEntry(Directory, @Stored.Bytes[0], Stored.Length, Indexed, True);
    if (Result = StatusNotFound) and DirectoryFoldsCase(Directory) then
      Result := FindIndexedEntry(Directory, @Stored.Bytes[0], Stored.Length, Indexed);
    Offset := QWord(Indexed.LogicalBlock) * Ext^.BlockSize + Indexed.OffsetInBlock;
  end
  else
  begin
    Result := FindLinearly(Directory, Stored, Entry, True);
    if (Result = StatusNotFound) and DirectoryFoldsCase(Directory) then
      Result := FindLinearly(Directory, Stored, Entry);
    Offset := Entry.Offset;
  end;
  if Result <> StatusSuccess then
    Exit;
  Result := LoadDirectoryBlock(Directory, LongWord(Offset div Ext^.BlockSize), DirectoryBlockLeaf, True,
    Buffer, PhysicalBlock);
  if Result <> StatusSuccess then
    Exit;
  Result := RemoveRecordAt(Ext, Buffer, LongWord(Offset mod Ext^.BlockSize));
  if Result = StatusSuccess then
    Result := StoreDirectoryBlock(Directory, PhysicalBlock, Buffer);
  FreeKernelMemory(Buffer);
end;

function SetParentEntry(Directory: PExtNode; NewParent: LongWord): TFileSystemStatus;
var
  Ext: PExtVolume;
  Buffer: PByte;
  PhysicalBlock: QWord;
  First: PDirectoryEntryHeader;
  Second: PDirectoryEntryHeader;
begin
  Ext := ExtVolumeOf(@Directory^.Common);
  { An inline directory keeps its parent in its first 4 bytes. }
  if NodeHasInlineData(Directory) then
  begin
    PLongWord(@InodeRecord(Directory)^.Block[0])^ := NewParent;
    Exit(WriteNodeInode(Directory));
  end;
  Result := LoadDirectoryBlock(Directory, 0, DirectoryBlockEither, True, Buffer, PhysicalBlock);
  if Result <> StatusSuccess then
    Exit;

  { ".." is always the second record of the first block. }
  First := PDirectoryEntryHeader(Buffer);
  if (First^.RecordLength < DirectoryEntryHeaderSize) or
     (First^.RecordLength + DirectoryEntryHeaderSize > UsableBlockBytes(Ext)) then
  begin
    FreeKernelMemory(Buffer);
    Exit(StatusCorrupted);
  end;
  Second := PDirectoryEntryHeader(Buffer + First^.RecordLength);
  if Second^.NameLength <> 2 then
    Result := StatusCorrupted
  else
  begin
    Second^.InodeNumber := NewParent;
    { Block 0 of an indexed directory is the index root. }
    if DirectoryUsesIndex(Directory) then
      Result := StoreIndexRoot(Directory, PhysicalBlock, Buffer)
    else
      Result := StoreDirectoryBlock(Directory, PhysicalBlock, Buffer);
  end;
  FreeKernelMemory(Buffer);
end;

function WriteInitialDirectoryBlock(Directory: PExtNode; ParentInode: LongWord): TFileSystemStatus;
const
  DotRecordLength = 12;
var
  Ext: PExtVolume;
  Buffer: PByte;
  PhysicalBlock: QWord;
begin
  Ext := ExtVolumeOf(@Directory^.Common);
  Result := MapLogicalBlock(Directory, 0, PhysicalBlock);
  if Result <> StatusSuccess then
    Exit;
  if PhysicalBlock = 0 then
    Exit(StatusCorrupted);

  Buffer := PByte(AllocateZeroedKernelMemory(Ext^.BlockSize));
  if Buffer = nil then
    Exit(StatusOutOfMemory);
  WriteEntryAt(Ext, Buffer, 0, Directory^.InodeNumber, DotRecordLength, PByte(PChar('.')), 1,
    FileTypeDirectory);
  WriteEntryAt(Ext, Buffer, DotRecordLength, ParentInode, UsableBlockBytes(Ext) - DotRecordLength,
    PByte(PChar('..')), 2, FileTypeDirectory);
  Result := StoreDirectoryBlock(Directory, PhysicalBlock, Buffer);
  FreeKernelMemory(Buffer);
end;

end.
