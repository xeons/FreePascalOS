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
  The HFS+ catalog: files and folders by parent and name, threads (a
  record keyed by an ID and no name, giving the parent and name of that
  ID), and the nodes made from them.

  Names are UTF-16, decomposed (Runtime.AppleUnicode); a '/' in a name
  on disk is shown as ':' (the Mac's POSIX layer swaps the two). The
  folders holding the targets of hard links ("\0\0\0\0HFS+ Private
  Data" for files, ".HFS+ Private Directory Data\r" for folders) and the
  journal's files are not listed in the root.

  A file hard link is a file of type 'hlnk' and creator 'hfs+' whose
  BSD "special" field is the number of its inode, the file "iNodeN" in
  the private folder; a folder hard link is a file of type 'fdrp' and
  creator 'MACS' pointing at "dir_N" in the private directory folder.
  A node made through a link is the inode's node (its number is the
  inode's ID), so every link shares it.

  A symbolic link is a file with the mode of a link (or type 'slnk',
  creator 'rhap') whose data fork is the target.
}
unit FileSystem.HfsPlus.Catalog;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types,
  FileSystem.HfsPlus.Structures,
  FileSystem.HfsPlus.Volume,
  FileSystem.HfsPlus.BTrees;

const
  { The longest record of the catalog: a file record. }
  MaximumCatalogRecord = SizeOf(TCatalogFile);
  MaximumLinkTarget = 4096;

type
  PNodeInformation = ^TNodeInformation;

  { A catalog record found: a copy of its data, and where it was. }
  TCatalogEntry = record
    Data: array[0..MaximumCatalogRecord - 1] of Byte;
    DataLength: LongWord;
    RecordType: SmallInt;
    ParentId: LongWord;
    Name: array[0..254] of Word;
    NameLength: LongWord;
  end;
  PCatalogEntry = ^TCatalogEntry;

{ Finds Name (UTF-16, host order) in folder ParentId. }
function FindCatalogEntry(Volume: PVolume; ParentId: LongWord; Name: PWord; NameLength: LongWord;
  var Entry: TCatalogEntry): TFileSystemStatus;
{ Finds the file or folder with ID CatalogId (through its thread). }
function FindCatalogEntryById(Volume: PVolume; CatalogId: LongWord; var Entry: TCatalogEntry): TFileSystemStatus;

{ The ID of the record. }
function EntryCatalogId(constref Entry: TCatalogEntry): LongWord;

{ Follows a hard link (file or folder) to its inode's entry; leaves
  other entries as they are. }
function ResolveHardLink(Volume: PVolume; var Entry: TCatalogEntry): TFileSystemStatus;

{ Makes a node from a file or folder entry (hard links resolved). }
function BuildNode(Volume: PVolume; constref Entry: TCatalogEntry; out Node: PHfsNode): TFileSystemStatus;
procedure FreeNode(Node: PHfsNode);
{ Fills in the node's information from its record (again, after a
  change). }
procedure FillNodeInformation(Node: PHfsNode; constref Entry: TCatalogEntry);

{ Reads the target of a symbolic link node. }
function ReadLinkTarget(Volume: PVolume; Node: PHfsNode; Target: PChar; Capacity: PtrUInt): TFileSystemStatus;

{ The next name listed in a folder. }
function NextDirectoryEntry(Volume: PVolume; FolderId: LongWord; var Cursor: TDirectoryCursor;
  out Entry: TDirectoryEntry): TFileSystemStatus;

{ Looks up the private folders of hard links in the root. }
function FindPrivateFolders(Volume: PVolume): TFileSystemStatus;

{ Whether a name in the root is hidden (the private folders and the
  journal's files). }
function NameIsHidden(Hfs: PHfsVolume; ParentId: LongWord; Name: PWord; NameLength: LongWord): Boolean;

{ UTF-16 name (host order) to UTF-8 as listed ('/' shown as ':'). }
procedure NameToUtf8(Name: PWord; NameLength: LongWord; Text: PChar; Capacity: PtrUInt);

implementation

uses
  Runtime.Memory,
  Runtime.Unicode,
  Memory.KernelHeap,
  FileSystem.Decmpfs,
  FileSystem.HfsPlus.Attributes;

const
  FileLinkFolderName: array[0..20] of Word = (0, 0, 0, 0, Ord('H'), Ord('F'), Ord('S'), Ord('+'), Ord(' '),
    Ord('P'), Ord('r'), Ord('i'), Ord('v'), Ord('a'), Ord('t'), Ord('e'), Ord(' '), Ord('D'), Ord('a'),
    Ord('t'), Ord('a'));
  DirectoryLinkFolderText = '.HFS+ Private Directory Data'#13;
  JournalFileText = '.journal';
  JournalInfoFileText = '.journal_info_block';
  FileLinkPrefix = 'iNode';
  DirectoryLinkPrefix = 'dir_';
  { The most links followed from one name (a link to a link is damage). }
  DefaultFileMode = $1A4;
  DefaultDirectoryMode = $1ED;

function TextUnits(Text: PChar; Units: PWord): LongWord;
begin
  Result := 0;
  while Text[Result] <> #0 do
  begin
    Units[Result] := Ord(Text[Result]);
    Inc(Result);
  end;
end;

function SameUnits(First: PWord; FirstLength: LongWord; Second: PWord; SecondLength: LongWord): Boolean;
var
  Index: LongWord;
begin
  if FirstLength <> SecondLength then
    Exit(False);
  for Index := 1 to FirstLength do
    if First[Index - 1] <> Second[Index - 1] then
      Exit(False);
  Result := True;
end;

procedure NameToUtf8(Name: PWord; NameLength: LongWord; Text: PChar; Capacity: PtrUInt);
var
  Units: array[0..254] of Word;
  Index: LongWord;
  Builder: TUtf8Builder;
begin
  if NameLength > 255 then
    NameLength := 255;
  for Index := 1 to NameLength do
  begin
    Units[Index - 1] := Name[Index - 1];
    if Units[Index - 1] = Ord('/') then
      Units[Index - 1] := Ord(':');
  end;
  BeginUtf8(Builder, Text, Capacity);
  AppendUtf16(Builder, @Units[0], NameLength);
end;

function NameIsHidden(Hfs: PHfsVolume; ParentId: LongWord; Name: PWord; NameLength: LongWord): Boolean;
var
  Units: array[0..63] of Word;
  Count: LongWord;
begin
  if ParentId <> RootFolderId then
    Exit(False);
  if (NameLength > 0) and (Name[0] = 0) then
    Exit(True);
  Count := TextUnits(DirectoryLinkFolderText, @Units[0]);
  if SameUnits(Name, NameLength, @Units[0], Count) then
    Exit(True);
  { The journal's files are the journal's whatever their names, but
    these are the names Mac OS X gives them. }
  if (Hfs^.Header.Attributes and BigEndian32(VolumeJournaledBit)) <> 0 then
  begin
    Count := TextUnits(JournalFileText, @Units[0]);
    if SameUnits(Name, NameLength, @Units[0], Count) then
      Exit(True);
    Count := TextUnits(JournalInfoFileText, @Units[0]);
    if SameUnits(Name, NameLength, @Units[0], Count) then
      Exit(True);
  end;
  Result := False;
end;

{ --- Finding records ---------------------------------------------------- }

function TakeLeafRecord(constref Tree: THfsTree; Buffer: PByte; Index: LongInt; var Entry: TCatalogEntry): TFileSystemStatus;
var
  RecordStart: PByte;
  RecordLength, KeySize: LongWord;
  DataLength: LongWord;
begin
  if not NodeRecord(Tree, Buffer, Index, RecordStart, RecordLength) or
     not RecordKeySize(Tree, Buffer, RecordStart, RecordLength, KeySize) or
     not ReadCatalogKey(RecordStart, RecordLength, Entry.ParentId, @Entry.Name[0], Entry.NameLength) or
     (KeySize + 2 > RecordLength) then
    Exit(StatusCorrupted);
  DataLength := RecordLength - KeySize;
  if DataLength > MaximumCatalogRecord then
    DataLength := MaximumCatalogRecord;
  ZeroMemory(@Entry.Data, SizeOf(Entry.Data));
  MoveMemory(@Entry.Data[0], @RecordStart[KeySize], DataLength);
  Entry.DataLength := DataLength;
  Entry.RecordType := SmallInt(ReadBigEndian16(@Entry.Data[0]));
  case Entry.RecordType of
    RecordFolder:
      if DataLength < SizeOf(TCatalogFolder) then
        Exit(StatusCorrupted);
    RecordFile:
      if DataLength < SizeOf(TCatalogFile) then
        Exit(StatusCorrupted);
    RecordFolderThread, RecordFileThread:
      if DataLength < SizeOf(TCatalogThread) then
        Exit(StatusCorrupted);
  else
    Exit(StatusCorrupted);
  end;
  Result := StatusSuccess;
end;

function FindCatalogEntry(Volume: PVolume; ParentId: LongWord; Name: PWord; NameLength: LongWord;
  var Entry: TCatalogEntry): TFileSystemStatus;
var
  Hfs: PHfsVolume;
  Key: TCatalogKey;
  Buffer: PByte;
  Position: TTreePosition;
begin
  Hfs := HfsDataOf(Volume);
  BuildCatalogKey(Key, ParentId, Name, NameLength);
  Buffer := AllocateNodeBuffer(Hfs^.Catalog);
  if Buffer = nil then
    Exit(StatusOutOfMemory);
  Result := SearchTree(Volume, Hfs^.Catalog, @Key, Buffer, Position);
  if (Result = StatusSuccess) and not Position.Found then
    Result := StatusNotFound;
  if Result = StatusSuccess then
    Result := TakeLeafRecord(Hfs^.Catalog, Buffer, Position.Index, Entry);
  FreeKernelMemory(Buffer);
end;

function FindCatalogEntryById(Volume: PVolume; CatalogId: LongWord; var Entry: TCatalogEntry): TFileSystemStatus;
var
  Thread: PCatalogThread;
  ParentId: LongWord;
  Name: array[0..254] of Word;
  NameLength: LongWord;
  Index: LongWord;
begin
  Result := FindCatalogEntry(Volume, CatalogId, nil, 0, Entry);
  if Result <> StatusSuccess then
    Exit;
  if (Entry.RecordType <> RecordFolderThread) and (Entry.RecordType <> RecordFileThread) then
    Exit(StatusCorrupted);
  Thread := PCatalogThread(@Entry.Data[0]);
  ParentId := BigEndian32(Thread^.ParentId);
  NameLength := BigEndian16(Thread^.NameLength);
  if (NameLength > 255) or (SizeOf(TCatalogThread) + 2 * NameLength > Entry.DataLength) then
    Exit(StatusCorrupted);
  for Index := 1 to NameLength do
    Name[Index - 1] := ReadBigEndian16(@Entry.Data[SizeOf(TCatalogThread) + 2 * (Index - 1)]);
  Result := FindCatalogEntry(Volume, ParentId, @Name[0], NameLength, Entry);
  if Result = StatusNotFound then
    Result := StatusCorrupted;
  if (Result = StatusSuccess) and (EntryCatalogId(Entry) <> CatalogId) then
    Result := StatusCorrupted;
end;

function EntryCatalogId(constref Entry: TCatalogEntry): LongWord;
begin
  case Entry.RecordType of
    RecordFolder: Result := BigEndian32(PCatalogFolder(@Entry.Data[0])^.FolderId);
    RecordFile: Result := BigEndian32(PCatalogFile(@Entry.Data[0])^.FileId);
  else
    Result := 0;
  end;
end;

{ The link's inode name ("iNode123", "dir_45") as UTF-16. }
function LinkName(Prefix: PChar; Number: LongWord; Units: PWord): LongWord;
var
  Digits: array[0..11] of Word;
  DigitCount: LongWord;
begin
  Result := TextUnits(Prefix, Units);
  DigitCount := 0;
  repeat
    Digits[DigitCount] := Ord('0') + Number mod 10;
    Number := Number div 10;
    Inc(DigitCount);
  until Number = 0;
  while DigitCount > 0 do
  begin
    Dec(DigitCount);
    Units[Result] := Digits[DigitCount];
    Inc(Result);
  end;
end;

function ResolveHardLink(Volume: PVolume; var Entry: TCatalogEntry): TFileSystemStatus;
var
  Hfs: PHfsVolume;
  FileRecord: PCatalogFile;
  FileType, Creator: LongWord;
  Units: array[0..31] of Word;
  Count: LongWord;
  Number: LongWord;
begin
  Result := StatusSuccess;
  if Entry.RecordType <> RecordFile then
    Exit;
  Hfs := HfsDataOf(Volume);
  FileRecord := PCatalogFile(@Entry.Data[0]);
  FileType := BigEndian32(FileRecord^.UserInfo.FileType);
  Creator := BigEndian32(FileRecord^.UserInfo.FileCreator);
  Number := BigEndian32(FileRecord^.Permissions.Special);
  if (FileType = TypeHardLink) and (Creator = CreatorHardLink) and (Hfs^.FileLinkFolderId <> 0) then
  begin
    Count := LinkName(FileLinkPrefix, Number, @Units[0]);
    Result := FindCatalogEntry(Volume, Hfs^.FileLinkFolderId, @Units[0], Count, Entry);
  end
  else if (FileType = TypeDirectoryAlias) and (Creator = CreatorDirectoryAlias) and
          ((BigEndian16(FileRecord^.Flags) and CatalogHasLinkChain) <> 0) and (Hfs^.DirectoryLinkFolderId <> 0) then
  begin
    Count := LinkName(DirectoryLinkPrefix, Number, @Units[0]);
    Result := FindCatalogEntry(Volume, Hfs^.DirectoryLinkFolderId, @Units[0], Count, Entry);
  end
  else
    Exit;
  if Result = StatusNotFound then
    Result := StatusCorrupted;
  { The inode itself must not be a link again. }
  if (Result = StatusSuccess) and (Entry.RecordType = RecordFile) then
  begin
    FileRecord := PCatalogFile(@Entry.Data[0]);
    if BigEndian32(FileRecord^.UserInfo.FileType) = TypeHardLink then
      Result := StatusCorrupted;
  end;
end;

function FindPrivateFolders(Volume: PVolume): TFileSystemStatus;
var
  Hfs: PHfsVolume;
  Entry: PCatalogEntry;
  Units: array[0..63] of Word;
  Count: LongWord;
begin
  Hfs := HfsDataOf(Volume);
  Entry := PCatalogEntry(AllocateKernelMemory(SizeOf(TCatalogEntry)));
  if Entry = nil then
    Exit(StatusOutOfMemory);
  Result := FindCatalogEntry(Volume, RootFolderId, @FileLinkFolderName[0], Length(FileLinkFolderName), Entry^);
  if (Result = StatusSuccess) and (Entry^.RecordType = RecordFolder) then
    Hfs^.FileLinkFolderId := EntryCatalogId(Entry^);
  if Result = StatusNotFound then
    Result := StatusSuccess;
  if Result = StatusSuccess then
  begin
    Count := TextUnits(DirectoryLinkFolderText, @Units[0]);
    Result := FindCatalogEntry(Volume, RootFolderId, @Units[0], Count, Entry^);
    if (Result = StatusSuccess) and (Entry^.RecordType = RecordFolder) then
      Hfs^.DirectoryLinkFolderId := EntryCatalogId(Entry^);
    if Result = StatusNotFound then
      Result := StatusSuccess;
  end;
  FreeKernelMemory(Entry);
end;

{ --- Nodes ---------------------------------------------------------------- }

procedure FreeNode(Node: PHfsNode);
begin
  if Node = nil then
    Exit;
  FreeFork(Node^.Data);
  FreeFork(Node^.Resource);
  FreeCompressionState(Node^.Compression);
  FreeKernelMemory(Node);
end;

procedure SetTimes(var Information: TNodeInformation; CreateDate, ModifyDate, AttributeDate, AccessDate: LongWord);
begin
  Information.BirthTime := MacDateToUnix(BigEndian32(CreateDate));
  Information.ModificationTime := MacDateToUnix(BigEndian32(ModifyDate));
  Information.ChangeTime := MacDateToUnix(BigEndian32(AttributeDate));
  Information.AccessTime := MacDateToUnix(BigEndian32(AccessDate));
end;

function KindOfFile(constref Permissions: TBsdInfo; FileType, Creator: LongWord): TNodeKind;
begin
  case BigEndian16(Permissions.FileMode) and ModeTypeMask of
    ModeTypeDirectory: Result := NodeKindOther;
    ModeTypeSymbolicLink: Result := NodeKindSymbolicLink;
    ModeTypeFifo: Result := NodeKindFifo;
    ModeTypeSocket: Result := NodeKindSocket;
    ModeTypeCharacter, ModeTypeBlock: Result := NodeKindOther;
  else
    if (FileType = TypeSymbolicLink) and (Creator = CreatorSymbolicLink) then
      Result := NodeKindSymbolicLink
    else
      Result := NodeKindFile;
  end;
end;

procedure FillNodeInformation(Node: PHfsNode; constref Entry: TCatalogEntry);
var
  Information: PNodeInformation;
  Folder: PCatalogFolder;
  FileRecord: PCatalogFile;
  Mode: LongWord;
  Hfs: PHfsVolume;
begin
  Hfs := HfsVolumeOf(@Node^.Common);
  Information := @Node^.Common.Information;
  if Entry.RecordType = RecordFolder then
  begin
    Folder := PCatalogFolder(@Entry.Data[0]);
    Node^.Flags := BigEndian16(Folder^.Flags);
    Node^.Permissions := Folder^.Permissions;
    Information^.Kind := NodeKindDirectory;
    Information^.NodeNumber := BigEndian32(Folder^.FolderId);
    Information^.LinkCount := 1;
    Information^.SizeInBytes := 0;
    Information^.AllocatedBytes := 0;
    SetTimes(Information^, Folder^.CreateDate, Folder^.ContentModifyDate, Folder^.AttributeModifyDate,
      Folder^.AccessDate);
    Mode := BigEndian16(Folder^.Permissions.FileMode) and $FFF;
    if (BigEndian16(Folder^.Permissions.FileMode) and ModeTypeMask) = 0 then
      Mode := DefaultDirectoryMode;
  end
  else
  begin
    FileRecord := PCatalogFile(@Entry.Data[0]);
    Node^.Flags := BigEndian16(FileRecord^.Flags);
    Node^.Permissions := FileRecord^.Permissions;
    Node^.FinderType := BigEndian32(FileRecord^.UserInfo.FileType);
    Node^.FinderCreator := BigEndian32(FileRecord^.UserInfo.FileCreator);
    Information^.Kind := KindOfFile(FileRecord^.Permissions, Node^.FinderType, Node^.FinderCreator);
    Information^.NodeNumber := BigEndian32(FileRecord^.FileId);
    { An inode of hard links counts them in its special field. }
    Information^.LinkCount := 1;
    if (Hfs^.FileLinkFolderId <> 0) and (Entry.ParentId = Hfs^.FileLinkFolderId) and
       (BigEndian32(FileRecord^.Permissions.Special) > 0) then
      Information^.LinkCount := BigEndian32(FileRecord^.Permissions.Special);
    if Node^.IsCompressed then
      Information^.SizeInBytes := Node^.Compression.UncompressedSize
    else
      Information^.SizeInBytes := Node^.Data.LogicalSize;
    Information^.AllocatedBytes := (QWord(Node^.Data.TotalBlocks) + Node^.Resource.TotalBlocks) shl Hfs^.BlockShift;
    SetTimes(Information^, FileRecord^.CreateDate, FileRecord^.ContentModifyDate, FileRecord^.AttributeModifyDate,
      FileRecord^.AccessDate);
    Mode := BigEndian16(FileRecord^.Permissions.FileMode) and $FFF;
    if (BigEndian16(FileRecord^.Permissions.FileMode) and ModeTypeMask) = 0 then
    begin
      Mode := DefaultFileMode;
      if Information^.Kind = NodeKindSymbolicLink then
        Mode := $1FF;
    end;
    if (Node^.Flags and CatalogFileLocked) <> 0 then
      Mode := Mode and not LongWord($92);
  end;
  Information^.Mode := Mode;
  Information^.OwnerId := BigEndian32(Node^.Permissions.OwnerId);
  Information^.GroupId := BigEndian32(Node^.Permissions.GroupId);
end;

function ReadResourceFork(Context: Pointer; Offset: QWord; Length: QWord; Buffer: PByte): TFileSystemStatus;
var
  Node: PHfsNode;
begin
  Node := PHfsNode(Context);
  if (Offset > Node^.Resource.LogicalSize) or (Length > Node^.Resource.LogicalSize - Offset) then
    Exit(StatusCorrupted);
  Result := ReadForkBytes(Node^.Common.Volume, Node^.Resource, Offset, Length, Buffer);
end;

{ Reads the decmpfs attribute of a compressed file. }
function PrepareCompression(Volume: PVolume; Node: PHfsNode): TFileSystemStatus;
var
  Value: PByte;
  ValueLength: LongWord;
begin
  Result := ReadAttribute(Volume, Node^.CatalogId, DecmpfsAttributeName, Value, ValueLength);
  if Result = StatusNotFound then
  begin
    { The flag without the attribute: an ordinary file. }
    Node^.IsCompressed := False;
    Exit(StatusSuccess);
  end;
  if Result <> StatusSuccess then
    Exit;
  Result := ParseDecmpfs(Value, ValueLength, Node^.Compression);
  FreeKernelMemory(Value);
  if Result = StatusSuccess then
    Result := LoadChunkTable(Node^.Compression, Node^.Resource.LogicalSize, @ReadResourceFork, Node);
end;

function BuildNode(Volume: PVolume; constref Entry: TCatalogEntry; out Node: PHfsNode): TFileSystemStatus;
var
  Hfs: PHfsVolume;
  FileRecord: PCatalogFile;
  Folder: PCatalogFolder;
begin
  Hfs := HfsDataOf(Volume);
  Node := nil;
  if (Entry.RecordType <> RecordFolder) and (Entry.RecordType <> RecordFile) then
    Exit(StatusCorrupted);
  Node := PHfsNode(AllocateZeroedKernelMemory(SizeOf(THfsNode)));
  if Node = nil then
    Exit(StatusOutOfMemory);
  Node^.Common.Volume := Volume;
  Node^.Compression.ChunkCacheIndex := -1;
  Result := StatusSuccess;
  if Entry.RecordType = RecordFolder then
  begin
    Folder := PCatalogFolder(@Entry.Data[0]);
    Node^.IsDirectory := True;
    Node^.CatalogId := BigEndian32(Folder^.FolderId);
    InitializeFork(Node^.Data, Node^.CatalogId, ForkData);
    InitializeFork(Node^.Resource, Node^.CatalogId, ForkResource);
  end
  else
  begin
    FileRecord := PCatalogFile(@Entry.Data[0]);
    Node^.CatalogId := BigEndian32(FileRecord^.FileId);
    InitializeFork(Node^.Data, Node^.CatalogId, ForkData);
    InitializeFork(Node^.Resource, Node^.CatalogId, ForkResource);
    if not TakeForkRecord(Node^.Data, FileRecord^.DataFork) or
       not TakeForkRecord(Node^.Resource, FileRecord^.ResourceFork) then
      Result := StatusCorrupted;
    if Result = StatusSuccess then
      Result := LoadOverflowExtents(Volume, Node^.Data);
    if Result = StatusSuccess then
      Result := LoadOverflowExtents(Volume, Node^.Resource);
    if (Result = StatusSuccess) and ((Node^.Data.LogicalSize > QWord(Node^.Data.TotalBlocks) shl Hfs^.BlockShift) or
       (Node^.Resource.LogicalSize > QWord(Node^.Resource.TotalBlocks) shl Hfs^.BlockShift)) then
      Result := StatusCorrupted;
    if (Result = StatusSuccess) and ((FileRecord^.Permissions.OwnerFlags and CompressedFileFlag) <> 0) then
    begin
      Node^.IsCompressed := True;
      Result := PrepareCompression(Volume, Node);
      { A kind this driver cannot decode still lists and reads as
        unsupported. }
      if Result = StatusUnsupported then
      begin
        Node^.CompressionUnsupported := True;
        Result := StatusSuccess;
      end;
    end;
  end;
  if (Node^.CatalogId < RootFolderId) then
    Result := StatusCorrupted;
  if Result <> StatusSuccess then
  begin
    FreeNode(Node);
    Node := nil;
    Exit;
  end;
  FillNodeInformation(Node, Entry);
end;

function ReadLinkTarget(Volume: PVolume; Node: PHfsNode; Target: PChar; Capacity: PtrUInt): TFileSystemStatus;
var
  Length: QWord;
begin
  if Node^.Common.Information.Kind <> NodeKindSymbolicLink then
    Exit(StatusInvalidPath);
  Length := Node^.Data.LogicalSize;
  if (Length = 0) or (Length > MaximumLinkTarget) then
    Exit(StatusCorrupted);
  if Length + 1 > Capacity then
    Exit(StatusNameTooLong);
  Result := ReadForkBytes(Volume, Node^.Data, 0, Length, PByte(Target));
  if Result = StatusSuccess then
    Target[Length] := #0;
end;

{ --- Listing -------------------------------------------------------------- }

const
  HintNodeShift = 0;
  HintIndexShift = 32;
  HintGenerationShift = 48;

{ The top bit of the generation keeps a hint from ever being 0 (no
  hint). }
function MakeHint(Generation, Node: LongWord; Index: LongInt): QWord;
begin
  Result := (QWord(Node) shl HintNodeShift) or (QWord(Word(Index)) shl HintIndexShift) or
    (QWord(Word(Generation) or $8000) shl HintGenerationShift);
end;

function NextDirectoryEntry(Volume: PVolume; FolderId: LongWord; var Cursor: TDirectoryCursor;
  out Entry: TDirectoryEntry): TFileSystemStatus;
var
  Hfs: PHfsVolume;
  Buffer: PByte;
  Position: TTreePosition;
  Key: TCatalogKey;
  Skip: QWord;
  Hint: QWord;
  Record_: PCatalogEntry;
  Usable: Boolean;
  FileRecord: PCatalogFile;
  Kind: TNodeKind;
begin
  Hfs := HfsDataOf(Volume);
  ZeroMemory(@Entry, SizeOf(Entry));
  Buffer := AllocateNodeBuffer(Hfs^.Catalog);
  Record_ := PCatalogEntry(AllocateKernelMemory(SizeOf(TCatalogEntry)));
  if (Buffer = nil) or (Record_ = nil) then
  begin
    FreeKernelMemory(Buffer);
    FreeKernelMemory(Record_);
    Exit(StatusOutOfMemory);
  end;
  { Back where the last call stopped: the hinted record when nothing
    changed since, else the first record of the folder and as many on
    as were listed. }
  Usable := False;
  Hint := Cursor.Extra;
  if (Hint <> 0) and ((Hint shr HintGenerationShift) = (Word(Hfs^.CatalogGeneration) or $8000)) then
  begin
    ZeroMemory(@Position, SizeOf(Position));
    Position.Node := LongWord(Hint shr HintNodeShift);
    Position.Index := LongInt((Hint shr HintIndexShift) and $FFFF);
    Result := ReadTreeNode(Volume, Hfs^.Catalog, Position.Node, Buffer);
    Usable := (Result = StatusSuccess) and (NodeKind(Buffer) = NodeKindLeaf) and
      (Position.Index < LongInt(NodeRecordCount(Buffer)));
    Skip := 0;
  end;
  if not Usable then
  begin
    BuildCatalogKey(Key, FolderId, nil, 0);
    Result := SearchTree(Volume, Hfs^.Catalog, @Key, Buffer, Position);
    if Result = StatusNotFound then
      Result := StatusEndOfDirectory;
    Skip := Cursor.Position;
    { The search ends at the thread (found) or where it would be. }
    if (Result = StatusSuccess) and not Position.Found then
      Dec(Position.Index);
  end;
  while Result = StatusSuccess do
  begin
    Result := NextTreeRecord(Volume, Hfs^.Catalog, Buffer, Position);
    if Result <> StatusSuccess then
      Break;
    Result := TakeLeafRecord(Hfs^.Catalog, Buffer, Position.Index, Record_^);
    if Result <> StatusSuccess then
      Break;
    if Record_^.ParentId <> FolderId then
    begin
      Result := StatusEndOfDirectory;
      Break;
    end;
    if (Record_^.RecordType <> RecordFile) and (Record_^.RecordType <> RecordFolder) then
      Continue;
    if Skip > 0 then
    begin
      Dec(Skip);
      Continue;
    end;
    Inc(Cursor.Position);
    Cursor.Extra := MakeHint(Hfs^.CatalogGeneration, Position.Node, Position.Index);
    if NameIsHidden(Hfs, FolderId, @Record_^.Name[0], Record_^.NameLength) then
      Continue;
    NameToUtf8(@Record_^.Name[0], Record_^.NameLength, @Entry.Name[0], MaximumNameBytes);
    if Record_^.RecordType = RecordFolder then
    begin
      Entry.Kind := NodeKindDirectory;
      Entry.NodeNumber := EntryCatalogId(Record_^);
    end
    else
    begin
      FileRecord := PCatalogFile(@Record_^.Data[0]);
      Entry.NodeNumber := BigEndian32(FileRecord^.FileId);
      Kind := KindOfFile(FileRecord^.Permissions, BigEndian32(FileRecord^.UserInfo.FileType),
        BigEndian32(FileRecord^.UserInfo.FileCreator));
      { Hard links: the inode's kind and number. }
      if (BigEndian32(FileRecord^.UserInfo.FileType) = TypeHardLink) and
         (BigEndian32(FileRecord^.UserInfo.FileCreator) = CreatorHardLink) or
         (BigEndian32(FileRecord^.UserInfo.FileType) = TypeDirectoryAlias) and
         (BigEndian32(FileRecord^.UserInfo.FileCreator) = CreatorDirectoryAlias) then
      begin
        if ResolveHardLink(Volume, Record_^) = StatusSuccess then
        begin
          Entry.NodeNumber := EntryCatalogId(Record_^);
          if Record_^.RecordType = RecordFolder then
            Kind := NodeKindDirectory
          else
            Kind := KindOfFile(PCatalogFile(@Record_^.Data[0])^.Permissions,
              BigEndian32(PCatalogFile(@Record_^.Data[0])^.UserInfo.FileType),
              BigEndian32(PCatalogFile(@Record_^.Data[0])^.UserInfo.FileCreator));
        end;
      end;
      Entry.Kind := Kind;
    end;
    Break;
  end;
  FreeKernelMemory(Record_);
  FreeKernelMemory(Buffer);
end;

end.
