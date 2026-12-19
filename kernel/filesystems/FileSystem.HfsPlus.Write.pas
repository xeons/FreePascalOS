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
  Changing the HFS+ catalog: creating, renaming and removing files,
  folders and links, hard links, attributes.

  Every file and folder is a record keyed by its parent and name and a
  thread keyed by its ID; the parent folder counts its children
  (valence; on HFSX also its folders) and the volume header counts
  files and folders. A file given a second name becomes an inode: its
  record moves into the private folder as "iNode<ID>" (keeping its ID)
  and each name becomes a hard link record pointing at it, the links
  chained from the inode (newest first), as Mac OS X 10.5 and later
  make them. A file removed while open moves to the private folder as
  "temp<ID>" until it is closed, as the Mac does; a writable mount
  removes such files left by a crash.

  Every call is one change (FileSystem.HfsPlus.Journal): on a journaled
  volume it reaches the disk as one transaction.
}
unit FileSystem.HfsPlus.Write;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types;

function HfsCreateNode(Directory: PNode; Name: PChar; Kind: TNodeKind; LinkTarget: PChar;
  out Created: PNode): TFileSystemStatus;
function HfsRemoveNode(Directory: PNode; Name: PChar; Node: PNode): TFileSystemStatus;
function HfsRenameNode(SourceDirectory: PNode; SourceName: PChar; Node: PNode;
  TargetDirectory: PNode; TargetName: PChar): TFileSystemStatus;
function HfsCreateHardLink(Directory: PNode; Name: PChar; Node: PNode): TFileSystemStatus;
function HfsRemoveOpenNode(Directory: PNode; Name: PChar; Node: PNode): TFileSystemStatus;
function HfsFinishRemoval(Node: PNode): TFileSystemStatus;
function HfsSetAttributes(Node: PNode; const Changes: TAttributeChanges): TFileSystemStatus;

{ Removes the files a crash left in the private folder (removed while
  open). }
function RemoveLeftoverFiles(Volume: PVolume): TFileSystemStatus;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Runtime.AppleUnicode,
  Memory.KernelHeap,
  FileSystem.HfsPlus.Structures,
  FileSystem.HfsPlus.Volume,
  FileSystem.HfsPlus.BTrees,
  FileSystem.HfsPlus.BTreeEdit,
  FileSystem.HfsPlus.Catalog,
  FileSystem.HfsPlus.Allocation,
  FileSystem.HfsPlus.Journal;

const
  FileLinkFolderUnits: array[0..20] of Word = (0, 0, 0, 0, Ord('H'), Ord('F'), Ord('S'), Ord('+'), Ord(' '),
    Ord('P'), Ord('r'), Ord('i'), Ord('v'), Ord('a'), Ord('t'), Ord('e'), Ord(' '), Ord('D'), Ord('a'),
    Ord('t'), Ord('a'));
  { Finder flags of the private folder: invisible, name locked. }
  PrivateFolderFinderFlags = $5000;
  DefaultFileMode = ModeTypeFile or $1A4;
  DefaultDirectoryMode = ModeTypeDirectory or $1ED;
  SymbolicLinkMode = ModeTypeSymbolicLink or $1ED;
  TemporaryPrefix = 'temp';
  InodePrefix = 'iNode';

{ --- Small helpers ---------------------------------------------------------- }

function RecordSizeOf(constref Entry: TCatalogEntry): LongWord;
begin
  if Entry.RecordType = RecordFolder then
    Result := SizeOf(TCatalogFolder)
  else
    Result := SizeOf(TCatalogFile);
end;

function NewEntry: PCatalogEntry;
begin
  Result := PCatalogEntry(AllocateZeroedKernelMemory(SizeOf(TCatalogEntry)));
end;

function NameUnits(Name: PChar; Units: PWord; out Count: LongWord): TFileSystemStatus;
begin
  if not HfsNameFromUtf8(Name, TextLength(Name), Units, Count) or (Count = 0) then
  begin
    if TextLength(Name) > MaximumHfsNameUnits then
      Exit(StatusNameTooLong);
    Exit(StatusInvalidName);
  end;
  Result := StatusSuccess;
end;

{ "iNode123" or "temp123" as UTF-16. }
function NumberedName(Prefix: PChar; Number: LongWord; Units: PWord): LongWord;
var
  Digits: array[0..11] of Word;
  DigitCount: LongWord;
begin
  Result := 0;
  while Prefix[Result] <> #0 do
  begin
    Units[Result] := Ord(Prefix[Result]);
    Inc(Result);
  end;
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

function StoreEntry(Volume: PVolume; constref Entry: TCatalogEntry): TFileSystemStatus;
var
  Key: TCatalogKey;
begin
  BuildCatalogKey(Key, Entry.ParentId, @Entry.Name[0], Entry.NameLength);
  Result := ReplaceTreeRecord(Volume, HfsDataOf(Volume)^.Catalog, @Key, @Entry.Data[0], RecordSizeOf(Entry));
  Inc(HfsDataOf(Volume)^.CatalogGeneration);
end;

function ThreadKindOf(constref Entry: TCatalogEntry): SmallInt;
begin
  if Entry.RecordType = RecordFolder then
    Result := RecordFolderThread
  else
    Result := RecordFileThread;
end;

function WriteThread(Volume: PVolume; constref Entry: TCatalogEntry; Insert: Boolean): TFileSystemStatus;
var
  Key: TCatalogKey;
  Thread: array[0..SizeOf(TCatalogThread) + 2 * 255 - 1] of Byte;
  Header: PCatalogThread;
  Index: LongWord;
  Length: LongWord;
begin
  ZeroMemory(@Thread, SizeOf(Thread));
  Header := PCatalogThread(@Thread[0]);
  Header^.RecordType := SmallInt(BigEndian16(Word(ThreadKindOf(Entry))));
  Header^.ParentId := BigEndian32(Entry.ParentId);
  Header^.NameLength := BigEndian16(Word(Entry.NameLength));
  for Index := 1 to Entry.NameLength do
    WriteBigEndian16(@Thread[SizeOf(TCatalogThread) + 2 * (Index - 1)], Entry.Name[Index - 1]);
  Length := SizeOf(TCatalogThread) + 2 * Entry.NameLength;
  BuildCatalogKey(Key, EntryCatalogId(Entry), nil, 0);
  if Insert then
    Result := InsertTreeRecord(Volume, HfsDataOf(Volume)^.Catalog, @Key, @Thread[0], Length)
  else
    Result := ReplaceTreeRecord(Volume, HfsDataOf(Volume)^.Catalog, @Key, @Thread[0], Length);
end;

{ Adds a record (and its thread) at its parent and name. }
function InsertEntry(Volume: PVolume; constref Entry: TCatalogEntry): TFileSystemStatus;
var
  Key: TCatalogKey;
begin
  BuildCatalogKey(Key, Entry.ParentId, @Entry.Name[0], Entry.NameLength);
  Result := InsertTreeRecord(Volume, HfsDataOf(Volume)^.Catalog, @Key, @Entry.Data[0], RecordSizeOf(Entry));
  if Result <> StatusSuccess then
    Exit;
  Result := WriteThread(Volume, Entry, True);
  if Result <> StatusSuccess then
    DeleteTreeRecord(Volume, HfsDataOf(Volume)^.Catalog, @Key);
  Inc(HfsDataOf(Volume)^.CatalogGeneration);
end;

{ Removes a record and its thread. }
function DeleteEntry(Volume: PVolume; constref Entry: TCatalogEntry): TFileSystemStatus;
var
  Key: TCatalogKey;
begin
  BuildCatalogKey(Key, Entry.ParentId, @Entry.Name[0], Entry.NameLength);
  Result := DeleteTreeRecord(Volume, HfsDataOf(Volume)^.Catalog, @Key);
  if Result = StatusSuccess then
  begin
    BuildCatalogKey(Key, EntryCatalogId(Entry), nil, 0);
    Result := DeleteTreeRecord(Volume, HfsDataOf(Volume)^.Catalog, @Key);
  end;
  Inc(HfsDataOf(Volume)^.CatalogGeneration);
end;

procedure SetEntryName(var Entry: TCatalogEntry; ParentId: LongWord; Name: PWord; NameLength: LongWord);
var
  Index: LongWord;
begin
  Entry.ParentId := ParentId;
  Entry.NameLength := NameLength;
  for Index := 1 to NameLength do
    Entry.Name[Index - 1] := Name[Index - 1];
end;

function NewCatalogId(Volume: PVolume; out Id: LongWord): TFileSystemStatus;
var
  Hfs: PHfsVolume;
begin
  Hfs := HfsDataOf(Volume);
  Id := BigEndian32(Hfs^.Header.NextCatalogId);
  { TODO: reuse IDs (the "IDs reused" attribute) once they run out. }
  if (Id < FirstUserCatalogId) or (Id = High(LongWord)) then
    Exit(StatusNoSpace);
  Hfs^.Header.NextCatalogId := BigEndian32(Id + 1);
  Hfs^.HeaderChanged := True;
  Result := StatusSuccess;
end;

procedure CountVolumeEntries(Volume: PVolume; FileDelta, FolderDelta: LongInt);
var
  Hfs: PHfsVolume;
begin
  Hfs := HfsDataOf(Volume);
  Hfs^.Header.FileCount := BigEndian32(LongWord(LongInt(BigEndian32(Hfs^.Header.FileCount)) + FileDelta));
  Hfs^.Header.FolderCount := BigEndian32(LongWord(LongInt(BigEndian32(Hfs^.Header.FolderCount)) + FolderDelta));
  Hfs^.HeaderChanged := True;
end;

{ Changes a folder's counts by the deltas and marks it changed now;
  refreshes its node if one is given. }
function AdjustFolder(Volume: PVolume; FolderId: LongWord; ValenceDelta, FolderDelta: LongInt;
  FolderNode: PNode): TFileSystemStatus;
var
  Entry: PCatalogEntry;
  Folder: PCatalogFolder;
  Now: LongWord;
begin
  Entry := NewEntry;
  if Entry = nil then
    Exit(StatusOutOfMemory);
  Result := FindCatalogEntryById(Volume, FolderId, Entry^);
  if (Result = StatusSuccess) and (Entry^.RecordType <> RecordFolder) then
    Result := StatusCorrupted;
  if Result = StatusSuccess then
  begin
    Folder := PCatalogFolder(@Entry^.Data[0]);
    Folder^.Valence := BigEndian32(LongWord(LongInt(BigEndian32(Folder^.Valence)) + ValenceDelta));
    if (BigEndian16(Folder^.Flags) and CatalogHasFolderCount) <> 0 then
      Folder^.FolderCount := BigEndian32(LongWord(LongInt(BigEndian32(Folder^.FolderCount)) + FolderDelta));
    Now := BigEndian32(CurrentMacDate);
    Folder^.ContentModifyDate := Now;
    Folder^.AttributeModifyDate := Now;
    Result := StoreEntry(Volume, Entry^);
    if (Result = StatusSuccess) and (FolderNode <> nil) then
      FillNodeInformation(PHfsNode(FolderNode), Entry^);
  end;
  FreeKernelMemory(Entry);
end;

{ The private folder of file hard links, made when it is missing. }
function PrivateFolder(Volume: PVolume; out FolderId: LongWord; out FolderDate: LongWord): TFileSystemStatus;
var
  Hfs: PHfsVolume;
  Entry: PCatalogEntry;
  Folder: PCatalogFolder;
  Now: LongWord;
begin
  Hfs := HfsDataOf(Volume);
  FolderId := Hfs^.FileLinkFolderId;
  FolderDate := 0;
  Entry := NewEntry;
  if Entry = nil then
    Exit(StatusOutOfMemory);
  if FolderId <> 0 then
  begin
    Result := FindCatalogEntryById(Volume, FolderId, Entry^);
    if Result = StatusSuccess then
      FolderDate := PCatalogFolder(@Entry^.Data[0])^.CreateDate;
    FreeKernelMemory(Entry);
    Exit;
  end;
  Result := NewCatalogId(Volume, FolderId);
  if Result = StatusSuccess then
  begin
    Entry^.RecordType := RecordFolder;
    SetEntryName(Entry^, RootFolderId, @FileLinkFolderUnits[0], Length(FileLinkFolderUnits));
    Folder := PCatalogFolder(@Entry^.Data[0]);
    Folder^.RecordType := SmallInt(BigEndian16(RecordFolder));
    if Hfs^.IsHfsx then
      Folder^.Flags := BigEndian16(CatalogHasFolderCount);
    Folder^.FolderId := BigEndian32(FolderId);
    Now := BigEndian32(CurrentMacDate);
    Folder^.CreateDate := Now;
    Folder^.ContentModifyDate := Now;
    Folder^.AttributeModifyDate := Now;
    Folder^.AccessDate := Now;
    Folder^.Permissions.FileMode := BigEndian16(ModeTypeDirectory);
    WriteBigEndian16(@Folder^.UserInfo[8], PrivateFolderFinderFlags);
    FolderDate := Now;
    Result := InsertEntry(Volume, Entry^);
  end;
  if Result = StatusSuccess then
  begin
    Hfs^.FileLinkFolderId := FolderId;
    CountVolumeEntries(Volume, 0, 1);
    Result := AdjustFolder(Volume, RootFolderId, 1, 1, Volume^.RootNode);
  end;
  FreeKernelMemory(Entry);
end;

{ Moves a record to a new parent and name (its thread follows). }
function MoveEntry(Volume: PVolume; var Entry: TCatalogEntry; ParentId: LongWord; Name: PWord;
  NameLength: LongWord): TFileSystemStatus;
var
  Key: TCatalogKey;
begin
  BuildCatalogKey(Key, Entry.ParentId, @Entry.Name[0], Entry.NameLength);
  Result := DeleteTreeRecord(Volume, HfsDataOf(Volume)^.Catalog, @Key);
  if Result <> StatusSuccess then
    Exit;
  SetEntryName(Entry, ParentId, Name, NameLength);
  BuildCatalogKey(Key, Entry.ParentId, @Entry.Name[0], Entry.NameLength);
  Result := InsertTreeRecord(Volume, HfsDataOf(Volume)^.Catalog, @Key, @Entry.Data[0], RecordSizeOf(Entry));
  if Result = StatusSuccess then
    Result := WriteThread(Volume, Entry, False);
  Inc(HfsDataOf(Volume)^.CatalogGeneration);
end;

function IsFileHardLink(constref Entry: TCatalogEntry): Boolean;
var
  FileRecord: PCatalogFile;
begin
  FileRecord := PCatalogFile(@Entry.Data[0]);
  Result := (Entry.RecordType = RecordFile) and (BigEndian32(FileRecord^.UserInfo.FileType) = TypeHardLink) and
    (BigEndian32(FileRecord^.UserInfo.FileCreator) = CreatorHardLink);
end;

function IsDirectoryHardLink(constref Entry: TCatalogEntry): Boolean;
var
  FileRecord: PCatalogFile;
begin
  FileRecord := PCatalogFile(@Entry.Data[0]);
  Result := (Entry.RecordType = RecordFile) and
    (BigEndian32(FileRecord^.UserInfo.FileType) = TypeDirectoryAlias) and
    (BigEndian32(FileRecord^.UserInfo.FileCreator) = CreatorDirectoryAlias) and
    ((BigEndian16(FileRecord^.Flags) and CatalogHasLinkChain) <> 0);
end;

{ --- Storage ------------------------------------------------------------------- }

{ Removes every attribute record of FileId (with the blocks of those
  held in forks). }
function RemoveAttributes(Volume: PVolume; FileId: LongWord): TFileSystemStatus;
var
  Hfs: PHfsVolume;
  Key: TAttributeKey;
  Found: TAttributeKey;
  Buffer: PByte;
  Position: TTreePosition;
  RecordStart: PByte;
  RecordLength, KeySize: LongWord;
  Fork: THfsFork;
  Index: Integer;
  Extents: PExtentRecord;
begin
  Hfs := HfsDataOf(Volume);
  if not Hfs^.HasAttributes or (Hfs^.Attributes.Depth = 0) then
    Exit(StatusSuccess);
  Buffer := AllocateNodeBuffer(Hfs^.Attributes);
  if Buffer = nil then
    Exit(StatusOutOfMemory);
  repeat
    BuildAttributeKey(Key, FileId, nil, 0, 0);
    Result := SearchTree(Volume, Hfs^.Attributes, @Key, Buffer, Position);
    if Result = StatusNotFound then
    begin
      Result := StatusSuccess;
      Break;
    end;
    if Result <> StatusSuccess then
      Break;
    if not Position.Found then
    begin
      Dec(Position.Index);
      Result := NextTreeRecord(Volume, Hfs^.Attributes, Buffer, Position);
      if Result = StatusEndOfDirectory then
      begin
        Result := StatusSuccess;
        Break;
      end;
      if Result <> StatusSuccess then
        Break;
    end;
    if not NodeRecord(Hfs^.Attributes, Buffer, Position.Index, RecordStart, RecordLength) or
       not RecordKeySize(Hfs^.Attributes, Buffer, RecordStart, RecordLength, KeySize) or
       (KeySize + 4 > RecordLength) or (KeySize > SizeOf(Found)) then
    begin
      Result := StatusCorrupted;
      Break;
    end;
    ZeroMemory(@Found, SizeOf(Found));
    MoveMemory(@Found, RecordStart, KeySize);
    if BigEndian32(Found.FileId) <> FileId then
      Break;
    { Blocks of values held in forks go back to the free space. }
    case ReadBigEndian32(RecordStart + KeySize) of
      AttributeForkData:
        if KeySize + SizeOf(TAttributeFork) <= RecordLength then
        begin
          InitializeFork(Fork, FileId, ForkData);
          Extents := @PAttributeFork(RecordStart + KeySize)^.Fork.Extents;
          for Index := 0 to MaximumExtentsPerRecord - 1 do
            if BigEndian32(Extents^[Index].BlockCount) <> 0 then
              ReleaseRun(Volume, BigEndian32(Extents^[Index].StartBlock), BigEndian32(Extents^[Index].BlockCount));
          FreeFork(Fork);
        end;
      AttributeExtents:
        if KeySize + SizeOf(TAttributeExtents) <= RecordLength then
        begin
          Extents := @PAttributeExtents(RecordStart + KeySize)^.Extents;
          for Index := 0 to MaximumExtentsPerRecord - 1 do
            if BigEndian32(Extents^[Index].BlockCount) <> 0 then
              ReleaseRun(Volume, BigEndian32(Extents^[Index].StartBlock), BigEndian32(Extents^[Index].BlockCount));
        end;
    end;
    Result := DeleteTreeRecord(Volume, Hfs^.Attributes, @Found);
  until Result <> StatusSuccess;
  FreeKernelMemory(Buffer);
end;

{ Gives back everything a file record holds: its forks and attributes. }
function ReleaseFileStorage(Volume: PVolume; constref Entry: TCatalogEntry): TFileSystemStatus;
var
  FileRecord: PCatalogFile;
  Fork: THfsFork;
  Id: LongWord;
begin
  FileRecord := PCatalogFile(@Entry.Data[0]);
  Id := BigEndian32(FileRecord^.FileId);
  InitializeFork(Fork, Id, ForkData);
  if not TakeForkRecord(Fork, FileRecord^.DataFork) then
    Result := StatusCorrupted
  else
    Result := LoadOverflowExtents(Volume, Fork);
  if Result = StatusSuccess then
    Result := ReleaseFork(Volume, Fork);
  FreeFork(Fork);
  if Result <> StatusSuccess then
    Exit;
  InitializeFork(Fork, Id, ForkResource);
  if not TakeForkRecord(Fork, FileRecord^.ResourceFork) then
    Result := StatusCorrupted
  else
    Result := LoadOverflowExtents(Volume, Fork);
  if Result = StatusSuccess then
    Result := ReleaseFork(Volume, Fork);
  FreeFork(Fork);
  if (Result = StatusSuccess) and ((BigEndian16(FileRecord^.Flags) and CatalogHasAttributes) <> 0) then
    Result := RemoveAttributes(Volume, Id);
end;

{ Removes a file record for good: storage, record, thread, counts. }
function DestroyFile(Volume: PVolume; constref Entry: TCatalogEntry; ParentNode: PNode): TFileSystemStatus;
begin
  Result := ReleaseFileStorage(Volume, Entry);
  if Result = StatusSuccess then
    Result := DeleteEntry(Volume, Entry);
  if Result = StatusSuccess then
  begin
    CountVolumeEntries(Volume, -1, 0);
    Result := AdjustFolder(Volume, Entry.ParentId, -1, 0, ParentNode);
  end;
end;

{ --- Creating ------------------------------------------------------------------- }

procedure FillNewFile(var Entry: TCatalogEntry; Id: LongWord; Mode: Word; FileType, Creator: LongWord);
var
  FileRecord: PCatalogFile;
  Now: LongWord;
begin
  ZeroMemory(@Entry.Data, SizeOf(Entry.Data));
  Entry.RecordType := RecordFile;
  FileRecord := PCatalogFile(@Entry.Data[0]);
  FileRecord^.RecordType := SmallInt(BigEndian16(RecordFile));
  FileRecord^.Flags := BigEndian16(CatalogThreadExists);
  FileRecord^.FileId := BigEndian32(Id);
  Now := BigEndian32(CurrentMacDate);
  FileRecord^.CreateDate := Now;
  FileRecord^.ContentModifyDate := Now;
  FileRecord^.AttributeModifyDate := Now;
  FileRecord^.AccessDate := Now;
  FileRecord^.Permissions.FileMode := BigEndian16(Mode);
  FileRecord^.UserInfo.FileType := BigEndian32(FileType);
  FileRecord^.UserInfo.FileCreator := BigEndian32(Creator);
end;

procedure FillNewFolder(Volume: PVolume; var Entry: TCatalogEntry; Id: LongWord);
var
  Folder: PCatalogFolder;
  Now: LongWord;
begin
  ZeroMemory(@Entry.Data, SizeOf(Entry.Data));
  Entry.RecordType := RecordFolder;
  Folder := PCatalogFolder(@Entry.Data[0]);
  Folder^.RecordType := SmallInt(BigEndian16(RecordFolder));
  { fsck_hfs wants every folder of an HFSX volume to count its folders. }
  if HfsDataOf(Volume)^.IsHfsx then
    Folder^.Flags := BigEndian16(CatalogHasFolderCount);
  Folder^.FolderId := BigEndian32(Id);
  Now := BigEndian32(CurrentMacDate);
  Folder^.CreateDate := Now;
  Folder^.ContentModifyDate := Now;
  Folder^.AttributeModifyDate := Now;
  Folder^.AccessDate := Now;
  Folder^.Permissions.FileMode := BigEndian16(DefaultDirectoryMode);
end;

{ Writes a symbolic link's target as its data fork. }
function WriteLinkData(Volume: PVolume; var Entry: TCatalogEntry; Target: PChar): TFileSystemStatus;
var
  Hfs: PHfsVolume;
  Fork: THfsFork;
  Length: QWord;
  Done, Block, VolumeBlock, Run, Piece: QWord;
  FileRecord: PCatalogFile;
begin
  Hfs := HfsDataOf(Volume);
  Length := TextLength(Target);
  if (Length = 0) or (Length > MaximumLinkTarget) then
    Exit(StatusInvalidPath);
  FileRecord := PCatalogFile(@Entry.Data[0]);
  InitializeFork(Fork, BigEndian32(FileRecord^.FileId), ForkData);
  Result := ResizeFork(Volume, Fork, LongWord((Length + Hfs^.BlockSize - 1) shr Hfs^.BlockShift));
  Done := 0;
  while (Result = StatusSuccess) and (Done < Length) do
  begin
    Block := Done shr Hfs^.BlockShift;
    if not MapForkBlock(Fork, Block, VolumeBlock, Run) then
    begin
      Result := StatusCorrupted;
      Break;
    end;
    Piece := Run shl Hfs^.BlockShift;
    if Piece > Length - Done then
      Piece := Length - Done;
    if not WriteDataBytes(Volume, BlockOffset(Hfs, VolumeBlock), Piece, Target + Done) then
      Result := StatusIoError;
    Inc(Done, Piece);
  end;
  if Result = StatusSuccess then
  begin
    Fork.LogicalSize := Length;
    StoreForkRecord(Fork, FileRecord^.DataFork);
  end
  else
    ReleaseFork(Volume, Fork);
  FreeFork(Fork);
end;

function CreateEntryNode(Directory: PNode; Name: PChar; Kind: TNodeKind; LinkTarget: PChar;
  out Created: PNode): TFileSystemStatus;
var
  Volume: PVolume;
  Units: array[0..MaximumHfsNameUnits - 1] of Word;
  UnitCount: LongWord;
  Entry: PCatalogEntry;
  Id: LongWord;
  Node: PHfsNode;
  IsFolder: Boolean;
begin
  Created := nil;
  Volume := Directory^.Volume;
  Result := NameUnits(Name, @Units[0], UnitCount);
  if Result <> StatusSuccess then
    Exit;
  if NameIsHidden(HfsDataOf(Volume), PHfsNode(Directory)^.CatalogId, @Units[0], UnitCount) then
    Exit(StatusInvalidName);
  Entry := NewEntry;
  if Entry = nil then
    Exit(StatusOutOfMemory);
  Result := NewCatalogId(Volume, Id);
  if Result = StatusSuccess then
  begin
    IsFolder := Kind = NodeKindDirectory;
    case Kind of
      NodeKindDirectory: FillNewFolder(Volume, Entry^, Id);
      NodeKindFile: FillNewFile(Entry^, Id, DefaultFileMode, 0, 0);
      NodeKindSymbolicLink: FillNewFile(Entry^, Id, SymbolicLinkMode, TypeSymbolicLink, CreatorSymbolicLink);
      NodeKindFifo: FillNewFile(Entry^, Id, ModeTypeFifo or $1A4, 0, 0);
      NodeKindSocket: FillNewFile(Entry^, Id, ModeTypeSocket or $1A4, 0, 0);
    else
      Result := StatusUnsupported;
    end;
  end;
  SetEntryName(Entry^, PHfsNode(Directory)^.CatalogId, @Units[0], UnitCount);
  if (Result = StatusSuccess) and (Kind = NodeKindSymbolicLink) then
    Result := WriteLinkData(Volume, Entry^, LinkTarget);
  if Result = StatusSuccess then
  begin
    Result := InsertEntry(Volume, Entry^);
    if (Result <> StatusSuccess) and (Kind = NodeKindSymbolicLink) then
      ReleaseFileStorage(Volume, Entry^);
  end;
  if Result = StatusSuccess then
  begin
    if IsFolder then
      CountVolumeEntries(Volume, 0, 1)
    else
      CountVolumeEntries(Volume, 1, 0);
    Result := AdjustFolder(Volume, Entry^.ParentId, 1, Ord(IsFolder), Directory);
  end;
  if Result = StatusSuccess then
    Result := BuildNode(Volume, Entry^, Node);
  FreeKernelMemory(Entry);
  if Result = StatusSuccess then
    Created := @Node^.Common;
end;

function HfsCreateNode(Directory: PNode; Name: PChar; Kind: TNodeKind; LinkTarget: PChar;
  out Created: PNode): TFileSystemStatus;
begin
  BeginChange(Directory^.Volume);
  Result := FinishChange(Directory^.Volume, CreateEntryNode(Directory, Name, Kind, LinkTarget, Created));
end;

{ --- Hard links ---------------------------------------------------------------------- }

{ Sets the previous (Previous) or next link ID of link record LinkId. }
function SetLinkNeighbour(Volume: PVolume; LinkId: LongWord; Previous: Boolean; Value: LongWord): TFileSystemStatus;
var
  Entry: PCatalogEntry;
  FileRecord: PCatalogFile;
begin
  if LinkId = 0 then
    Exit(StatusSuccess);
  Entry := NewEntry;
  if Entry = nil then
    Exit(StatusOutOfMemory);
  Result := FindCatalogEntryById(Volume, LinkId, Entry^);
  if (Result = StatusSuccess) and not IsFileHardLink(Entry^) then
    Result := StatusCorrupted;
  if Result = StatusSuccess then
  begin
    FileRecord := PCatalogFile(@Entry^.Data[0]);
    { The chain lives in the owner and group fields of link records. }
    if Previous then
      FileRecord^.Permissions.OwnerId := BigEndian32(Value)
    else
      FileRecord^.Permissions.GroupId := BigEndian32(Value);
    Result := StoreEntry(Volume, Entry^);
  end;
  FreeKernelMemory(Entry);
end;

{ A new link record named Name in folder ParentId, pointing at inode
  InodeId, first in the inode's chain (before FirstLink). }
function AddLinkRecord(Volume: PVolume; ParentId: LongWord; Name: PWord; NameLength: LongWord; InodeId: LongWord;
  FirstLink: LongWord; FolderDate: LongWord; out LinkId: LongWord): TFileSystemStatus;
var
  Entry: PCatalogEntry;
  FileRecord: PCatalogFile;
begin
  Entry := NewEntry;
  if Entry = nil then
    Exit(StatusOutOfMemory);
  Result := NewCatalogId(Volume, LinkId);
  if Result = StatusSuccess then
  begin
    FillNewFile(Entry^, LinkId, ModeTypeFile, TypeHardLink, CreatorHardLink);
    FileRecord := PCatalogFile(@Entry^.Data[0]);
    FileRecord^.Flags := BigEndian16(CatalogThreadExists or CatalogHasLinkChain);
    { fsck_hfs wants a link made when its private folder was. }
    if FolderDate <> 0 then
      FileRecord^.CreateDate := FolderDate;
    FileRecord^.Permissions.Special := BigEndian32(InodeId);
    FileRecord^.Permissions.OwnerId := 0;
    FileRecord^.Permissions.GroupId := BigEndian32(FirstLink);
    SetEntryName(Entry^, ParentId, Name, NameLength);
    Result := InsertEntry(Volume, Entry^);
  end;
  if Result = StatusSuccess then
    Result := SetLinkNeighbour(Volume, FirstLink, True, LinkId);
  if Result = StatusSuccess then
    CountVolumeEntries(Volume, 1, 0);
  FreeKernelMemory(Entry);
end;

function CreateHardLink(Directory: PNode; Name: PChar; Node: PNode): TFileSystemStatus;
var
  Volume: PVolume;
  Hfs: PHfsVolume;
  HfsNode: PHfsNode;
  Units: array[0..MaximumHfsNameUnits - 1] of Word;
  UnitCount: LongWord;
  InodeUnits: array[0..31] of Word;
  InodeUnitCount: LongWord;
  Inode: PCatalogEntry;
  OriginalParent: LongWord;
  OriginalName: array[0..254] of Word;
  OriginalLength: LongWord;
  FolderId, FolderDate: LongWord;
  FileRecord: PCatalogFile;
  FirstLink, LinkId, LinkCount: LongWord;
  Index: LongWord;
begin
  Volume := Directory^.Volume;
  Hfs := HfsDataOf(Volume);
  HfsNode := PHfsNode(Node);
  if HfsNode^.IsDirectory then
    Exit(StatusIsADirectory);
  Result := NameUnits(Name, @Units[0], UnitCount);
  if Result <> StatusSuccess then
    Exit;
  if NameIsHidden(Hfs, PHfsNode(Directory)^.CatalogId, @Units[0], UnitCount) then
    Exit(StatusInvalidName);
  Inode := NewEntry;
  if Inode = nil then
    Exit(StatusOutOfMemory);
  Result := PrivateFolder(Volume, FolderId, FolderDate);
  if Result = StatusSuccess then
    Result := FindCatalogEntryById(Volume, HfsNode^.CatalogId, Inode^);
  if (Result = StatusSuccess) and (Inode^.RecordType <> RecordFile) then
    Result := StatusCorrupted;
  if Result <> StatusSuccess then
  begin
    FreeKernelMemory(Inode);
    Exit;
  end;
  FileRecord := PCatalogFile(@Inode^.Data[0]);
  if Inode^.ParentId <> FolderId then
  begin
    { The first second name: the file becomes an inode and its name a
      link. }
    OriginalParent := Inode^.ParentId;
    OriginalLength := Inode^.NameLength;
    for Index := 1 to OriginalLength do
      OriginalName[Index - 1] := Inode^.Name[Index - 1];
    InodeUnitCount := NumberedName(InodePrefix, HfsNode^.CatalogId, @InodeUnits[0]);
    FileRecord^.Flags := BigEndian16(BigEndian16(FileRecord^.Flags) or CatalogHasLinkChain);
    FileRecord^.Permissions.Special := BigEndian32(1);
    Result := MoveEntry(Volume, Inode^, FolderId, @InodeUnits[0], InodeUnitCount);
    if Result = StatusSuccess then
      Result := AdjustFolder(Volume, FolderId, 1, 0, nil);
    if Result = StatusSuccess then
      Result := AddLinkRecord(Volume, OriginalParent, @OriginalName[0], OriginalLength, HfsNode^.CatalogId, 0,
        FolderDate, FirstLink);
    { The original name stays in its folder: as a link now. }
    if Result = StatusSuccess then
    begin
      FileRecord^.FirstLinkId := BigEndian32(FirstLink);
      Result := StoreEntry(Volume, Inode^);
    end;
  end;
  if Result = StatusSuccess then
  begin
    FirstLink := BigEndian32(FileRecord^.FirstLinkId);
    Result := AddLinkRecord(Volume, PHfsNode(Directory)^.CatalogId, @Units[0], UnitCount, HfsNode^.CatalogId,
      FirstLink, FolderDate, LinkId);
  end;
  if Result = StatusSuccess then
    Result := AdjustFolder(Volume, PHfsNode(Directory)^.CatalogId, 1, 0, Directory);
  if Result = StatusSuccess then
  begin
    LinkCount := BigEndian32(FileRecord^.Permissions.Special) + 1;
    FileRecord^.Permissions.Special := BigEndian32(LinkCount);
    FileRecord^.FirstLinkId := BigEndian32(LinkId);
    FileRecord^.AttributeModifyDate := BigEndian32(CurrentMacDate);
    Result := StoreEntry(Volume, Inode^);
  end;
  if Result = StatusSuccess then
    FillNodeInformation(HfsNode, Inode^);
  FreeKernelMemory(Inode);
end;

function HfsCreateHardLink(Directory: PNode; Name: PChar; Node: PNode): TFileSystemStatus;
begin
  BeginChange(Directory^.Volume);
  Result := FinishChange(Directory^.Volume, CreateHardLink(Directory, Name, Node));
end;

{ Removes link record Link (its chain closed around it) and counts its
  inode down. Last: that was the inode's last link (the inode stays). }
function RemoveLink(Volume: PVolume; constref Link: TCatalogEntry; DirectoryNode: PNode; Inode: PCatalogEntry;
  out Last: Boolean): TFileSystemStatus;
var
  LinkRecord, InodeRecord: PCatalogFile;
  LinkId, Previous, Following, Count: LongWord;
begin
  Last := False;
  LinkRecord := PCatalogFile(@Link.Data[0]);
  LinkId := BigEndian32(LinkRecord^.FileId);
  Result := FindCatalogEntryById(Volume, BigEndian32(LinkRecord^.Permissions.Special), Inode^);
  if (Result = StatusSuccess) and (Inode^.RecordType <> RecordFile) then
    Result := StatusCorrupted;
  if Result <> StatusSuccess then
    Exit;
  InodeRecord := PCatalogFile(@Inode^.Data[0]);
  if (BigEndian16(LinkRecord^.Flags) and CatalogHasLinkChain) <> 0 then
  begin
    Previous := BigEndian32(LinkRecord^.Permissions.OwnerId);
    Following := BigEndian32(LinkRecord^.Permissions.GroupId);
    Result := SetLinkNeighbour(Volume, Previous, False, Following);
    if Result = StatusSuccess then
      Result := SetLinkNeighbour(Volume, Following, True, Previous);
    if (Result = StatusSuccess) and (BigEndian32(InodeRecord^.FirstLinkId) = LinkId) then
      InodeRecord^.FirstLinkId := BigEndian32(Following);
  end;
  if Result = StatusSuccess then
    Result := DeleteEntry(Volume, Link);
  if Result = StatusSuccess then
  begin
    CountVolumeEntries(Volume, -1, 0);
    Result := AdjustFolder(Volume, Link.ParentId, -1, 0, DirectoryNode);
  end;
  if Result <> StatusSuccess then
    Exit;
  Count := BigEndian32(InodeRecord^.Permissions.Special);
  if Count > 0 then
    Dec(Count);
  InodeRecord^.Permissions.Special := BigEndian32(Count);
  InodeRecord^.AttributeModifyDate := BigEndian32(CurrentMacDate);
  Last := Count = 0;
  Result := StoreEntry(Volume, Inode^);
end;

{ --- Removing -------------------------------------------------------------------------- }

function FindNamedEntry(Directory: PNode; Name: PChar; Entry: PCatalogEntry): TFileSystemStatus;
var
  Units: array[0..MaximumHfsNameUnits - 1] of Word;
  UnitCount: LongWord;
begin
  Result := NameUnits(Name, @Units[0], UnitCount);
  if Result = StatusSuccess then
    Result := FindCatalogEntry(Directory^.Volume, PHfsNode(Directory)^.CatalogId, @Units[0], UnitCount, Entry^);
  if (Result = StatusSuccess) and (Entry^.RecordType <> RecordFile) and (Entry^.RecordType <> RecordFolder) then
    Result := StatusCorrupted;
end;

{ Moves a file whose last name went while it is open to the private
  folder as "temp<ID>". }
function Detach(Volume: PVolume; var Entry: TCatalogEntry; DirectoryNode: PNode; Node: PNode): TFileSystemStatus;
var
  FolderId, FolderDate: LongWord;
  OldParent: LongWord;
  Units: array[0..31] of Word;
  UnitCount: LongWord;
begin
  Result := PrivateFolder(Volume, FolderId, FolderDate);
  if Result <> StatusSuccess then
    Exit;
  OldParent := Entry.ParentId;
  UnitCount := NumberedName(TemporaryPrefix, EntryCatalogId(Entry), @Units[0]);
  Result := MoveEntry(Volume, Entry, FolderId, @Units[0], UnitCount);
  if (Result = StatusSuccess) and (OldParent <> FolderId) then
  begin
    Result := AdjustFolder(Volume, OldParent, -1, 0, DirectoryNode);
    if Result = StatusSuccess then
      Result := AdjustFolder(Volume, FolderId, 1, 0, nil);
  end;
  if Result = StatusSuccess then
  begin
    PHfsNode(Node)^.IsDetached := True;
    Node^.RemovalPending := True;
    Node^.Information.LinkCount := 0;
  end;
end;

function RemoveName(Directory: PNode; Name: PChar; Node: PNode; NodeIsOpen: Boolean): TFileSystemStatus;
var
  Volume: PVolume;
  Entry, Inode: PCatalogEntry;
  Folder: PCatalogFolder;
  Last: Boolean;
begin
  Volume := Directory^.Volume;
  Entry := NewEntry;
  Inode := NewEntry;
  if (Entry = nil) or (Inode = nil) then
  begin
    FreeKernelMemory(Entry);
    FreeKernelMemory(Inode);
    Exit(StatusOutOfMemory);
  end;
  Result := FindNamedEntry(Directory, Name, Entry);
  if Result = StatusSuccess then
  begin
    if Entry^.RecordType = RecordFolder then
    begin
      Folder := PCatalogFolder(@Entry^.Data[0]);
      if BigEndian32(Folder^.Valence) <> 0 then
        Result := StatusDirectoryNotEmpty
      else
      begin
        Result := DeleteEntry(Volume, Entry^);
        if Result = StatusSuccess then
        begin
          CountVolumeEntries(Volume, 0, -1);
          Result := AdjustFolder(Volume, Entry^.ParentId, -1, -1, Directory);
        end;
      end;
    end
    else if IsDirectoryHardLink(Entry^) then
      { TODO: remove folder hard links (made by Time Machine). }
      Result := StatusUnsupported
    else if IsFileHardLink(Entry^) then
    begin
      Result := RemoveLink(Volume, Entry^, Directory, Inode, Last);
      if (Result = StatusSuccess) and Last then
      begin
        if NodeIsOpen then
          Result := Detach(Volume, Inode^, nil, Node)
        else
          Result := DestroyFile(Volume, Inode^, nil);
      end
      else if Result = StatusSuccess then
        FillNodeInformation(PHfsNode(Node), Inode^);
    end
    else if NodeIsOpen then
      Result := Detach(Volume, Entry^, Directory, Node)
    else
      Result := DestroyFile(Volume, Entry^, Directory);
  end;
  FreeKernelMemory(Entry);
  FreeKernelMemory(Inode);
end;

function HfsRemoveNode(Directory: PNode; Name: PChar; Node: PNode): TFileSystemStatus;
begin
  BeginChange(Directory^.Volume);
  Result := FinishChange(Directory^.Volume, RemoveName(Directory, Name, Node, False));
end;

function HfsRemoveOpenNode(Directory: PNode; Name: PChar; Node: PNode): TFileSystemStatus;
begin
  if Node^.Information.Kind = NodeKindDirectory then
    Exit(StatusIsADirectory);
  BeginChange(Directory^.Volume);
  Result := FinishChange(Directory^.Volume, RemoveName(Directory, Name, Node, True));
end;

function FinishRemoval(Node: PNode): TFileSystemStatus;
var
  Volume: PVolume;
  Entry: PCatalogEntry;
begin
  Volume := Node^.Volume;
  if not PHfsNode(Node)^.IsDetached then
    Exit(StatusSuccess);
  Entry := NewEntry;
  if Entry = nil then
    Exit(StatusOutOfMemory);
  Result := FindCatalogEntryById(Volume, PHfsNode(Node)^.CatalogId, Entry^);
  if Result = StatusSuccess then
    Result := DestroyFile(Volume, Entry^, nil);
  if Result = StatusSuccess then
    PHfsNode(Node)^.IsDetached := False;
  FreeKernelMemory(Entry);
end;

function HfsFinishRemoval(Node: PNode): TFileSystemStatus;
begin
  BeginChange(Node^.Volume);
  Result := FinishChange(Node^.Volume, FinishRemoval(Node));
end;

function RemoveLeftoverFiles(Volume: PVolume): TFileSystemStatus;
var
  Hfs: PHfsVolume;
  Cursor: TDirectoryCursor;
  Listed: TDirectoryEntry;
  Entry: PCatalogEntry;
  Name: array[0..31] of Word;
  Index: LongWord;
  Found: Boolean;
begin
  Hfs := HfsDataOf(Volume);
  if Hfs^.FileLinkFolderId = 0 then
    Exit(StatusSuccess);
  Entry := NewEntry;
  if Entry = nil then
    Exit(StatusOutOfMemory);
  BeginChange(Volume);
  Result := StatusSuccess;
  repeat
    Found := False;
    ZeroMemory(@Cursor, SizeOf(Cursor));
    while NextDirectoryEntry(Volume, Hfs^.FileLinkFolderId, Cursor, Listed) = StatusSuccess do
    begin
      if (Listed.Kind = NodeKindDirectory) or (Listed.Name[0] <> 't') or (Listed.Name[1] <> 'e') or
         (Listed.Name[2] <> 'm') or (Listed.Name[3] <> 'p') then
        Continue;
      Index := 0;
      while (Listed.Name[Index] <> #0) and (Index < 31) do
      begin
        Name[Index] := Ord(Listed.Name[Index]);
        Inc(Index);
      end;
      Result := FindCatalogEntry(Volume, Hfs^.FileLinkFolderId, @Name[0], Index, Entry^);
      if (Result = StatusSuccess) and (Entry^.RecordType = RecordFile) then
      begin
        Result := DestroyFile(Volume, Entry^, nil);
        Found := Result = StatusSuccess;
      end;
      Break;
    end;
  until not Found;
  Result := FinishChange(Volume, Result);
  FreeKernelMemory(Entry);
end;

{ --- Renaming ----------------------------------------------------------------------- }

function RenameEntry(SourceDirectory: PNode; SourceName: PChar; Node: PNode; TargetDirectory: PNode;
  TargetName: PChar): TFileSystemStatus;
var
  Volume: PVolume;
  Entry: PCatalogEntry;
  Units: array[0..MaximumHfsNameUnits - 1] of Word;
  UnitCount: LongWord;
  IsFolder: Boolean;
  Now: LongWord;
begin
  Volume := SourceDirectory^.Volume;
  Result := NameUnits(TargetName, @Units[0], UnitCount);
  if Result <> StatusSuccess then
    Exit;
  if NameIsHidden(HfsDataOf(Volume), PHfsNode(TargetDirectory)^.CatalogId, @Units[0], UnitCount) then
    Exit(StatusInvalidName);
  Entry := NewEntry;
  if Entry = nil then
    Exit(StatusOutOfMemory);
  Result := FindNamedEntry(SourceDirectory, SourceName, Entry);
  if Result = StatusSuccess then
  begin
    IsFolder := Entry^.RecordType = RecordFolder;
    Now := BigEndian32(CurrentMacDate);
    if IsFolder then
      PCatalogFolder(@Entry^.Data[0])^.AttributeModifyDate := Now
    else
      PCatalogFile(@Entry^.Data[0])^.AttributeModifyDate := Now;
    Result := MoveEntry(Volume, Entry^, PHfsNode(TargetDirectory)^.CatalogId, @Units[0], UnitCount);
  end;
  if Result = StatusSuccess then
  begin
    if PHfsNode(SourceDirectory)^.CatalogId <> PHfsNode(TargetDirectory)^.CatalogId then
    begin
      Result := AdjustFolder(Volume, PHfsNode(SourceDirectory)^.CatalogId, -1, -Ord(IsFolder), SourceDirectory);
      if Result = StatusSuccess then
        Result := AdjustFolder(Volume, PHfsNode(TargetDirectory)^.CatalogId, 1, Ord(IsFolder), TargetDirectory);
    end
    else
      Result := AdjustFolder(Volume, PHfsNode(SourceDirectory)^.CatalogId, 0, 0, SourceDirectory);
  end;
  if (Result = StatusSuccess) and (EntryCatalogId(Entry^) = PHfsNode(Node)^.CatalogId) then
    FillNodeInformation(PHfsNode(Node), Entry^);
  FreeKernelMemory(Entry);
end;

function HfsRenameNode(SourceDirectory: PNode; SourceName: PChar; Node: PNode;
  TargetDirectory: PNode; TargetName: PChar): TFileSystemStatus;
begin
  BeginChange(SourceDirectory^.Volume);
  Result := FinishChange(SourceDirectory^.Volume,
    RenameEntry(SourceDirectory, SourceName, Node, TargetDirectory, TargetName));
end;

{ --- Attributes ------------------------------------------------------------------------ }

function SetAttributes(Node: PNode; const Changes: TAttributeChanges): TFileSystemStatus;
var
  Volume: PVolume;
  Entry: PCatalogEntry;
  Permissions: ^TBsdInfo;
  ContentDate, AccessDate, AttributeDate: ^LongWord;
begin
  Volume := Node^.Volume;
  Entry := NewEntry;
  if Entry = nil then
    Exit(StatusOutOfMemory);
  Result := FindCatalogEntryById(Volume, PHfsNode(Node)^.CatalogId, Entry^);
  if Result = StatusSuccess then
  begin
    if Entry^.RecordType = RecordFolder then
    begin
      Permissions := @PCatalogFolder(@Entry^.Data[0])^.Permissions;
      ContentDate := @PCatalogFolder(@Entry^.Data[0])^.ContentModifyDate;
      AccessDate := @PCatalogFolder(@Entry^.Data[0])^.AccessDate;
      AttributeDate := @PCatalogFolder(@Entry^.Data[0])^.AttributeModifyDate;
    end
    else
    begin
      Permissions := @PCatalogFile(@Entry^.Data[0])^.Permissions;
      ContentDate := @PCatalogFile(@Entry^.Data[0])^.ContentModifyDate;
      AccessDate := @PCatalogFile(@Entry^.Data[0])^.AccessDate;
      AttributeDate := @PCatalogFile(@Entry^.Data[0])^.AttributeModifyDate;
    end;
    if (Changes.Fields and AttributeChangeMode) <> 0 then
    begin
      if (BigEndian16(Permissions^.FileMode) and ModeTypeMask) = 0 then
      begin
        if Entry^.RecordType = RecordFolder then
          Permissions^.FileMode := BigEndian16(ModeTypeDirectory)
        else
          Permissions^.FileMode := BigEndian16(ModeTypeFile);
      end;
      Permissions^.FileMode := BigEndian16((BigEndian16(Permissions^.FileMode) and ModeTypeMask) or
        (Changes.Mode and $0FFF));
    end;
    if (Changes.Fields and AttributeChangeOwner) <> 0 then
      Permissions^.OwnerId := BigEndian32(Changes.OwnerId);
    if (Changes.Fields and AttributeChangeGroup) <> 0 then
      Permissions^.GroupId := BigEndian32(Changes.GroupId);
    if (Changes.Fields and AttributeChangeModificationTime) <> 0 then
      ContentDate^ := BigEndian32(UnixToMacDate(Changes.ModificationTime));
    if (Changes.Fields and AttributeChangeAccessTime) <> 0 then
      AccessDate^ := BigEndian32(UnixToMacDate(Changes.AccessTime));
    AttributeDate^ := BigEndian32(CurrentMacDate);
    Result := StoreEntry(Volume, Entry^);
  end;
  if Result = StatusSuccess then
    FillNodeInformation(PHfsNode(Node), Entry^);
  FreeKernelMemory(Entry);
end;

function HfsSetAttributes(Node: PNode; const Changes: TAttributeChanges): TFileSystemStatus;
begin
  BeginChange(Node^.Volume);
  Result := FinishChange(Node^.Volume, SetAttributes(Node, Changes));
end;

end.
