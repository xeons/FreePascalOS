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
  Write support for FAT12, FAT16 and FAT32.

  Creating a name writes an entry set (long name records, if needed,
  followed by the short record) into the first run of free records in the
  directory, growing the directory by a cluster when there is no room.
  File data grows a cluster at a time; new clusters are zero filled so a
  gap written past the end of a file reads back as zeros.

  Every allocation table change is written to all copies of the table.
  On FAT32 the FSInfo sector's free cluster count is kept up to date by
  Sync.
}
unit FileSystem.Fat.Write;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types;

function FatCreateNode(Directory: PNode; Name: PChar; Kind: TNodeKind; LinkTarget: PChar;
  out Created: PNode): TFileSystemStatus;
function FatWriteFile(Node: PNode; Offset: QWord; Buffer: Pointer; ByteCount: QWord;
  out BytesWritten: QWord): TFileSystemStatus;
function FatSetFileSize(Node: PNode; NewSize: QWord): TFileSystemStatus;
function FatRemoveNode(Directory: PNode; Name: PChar; Node: PNode): TFileSystemStatus;
{ Removes the records of an open file; its clusters stay until it is
  closed (a crash in between leaves them lost, for fsck to reclaim). }
function FatRemoveOpenNode(Directory: PNode; Name: PChar; Node: PNode): TFileSystemStatus;
function FatFinishRemoval(Node: PNode): TFileSystemStatus;
function FatRenameNode(SourceDirectory: PNode; SourceName: PChar; Node: PNode;
  TargetDirectory: PNode; TargetName: PChar): TFileSystemStatus;
function FatSync(Volume: PVolume): TFileSystemStatus;

implementation

uses
  Runtime.Memory,
  Runtime.Time,
  Kernel.Clock,
  FileSystem.Fat.Structures,
  FileSystem.Fat.Names,
  FileSystem.Fat.Volume;

const
  MaximumNumericTail = 999999;
  { Tails settled in one pass over the folder (CollectTakenTails). }
  NumericTailWindow = 4096;
  MaximumEntrySetSize = MaximumLongNameEntries + 1;

{ --- Short names ----------------------------------------------------- }

type
  TTakenTails = array[0..NumericTailWindow div 8 - 1] of Byte;

function ShortNameExists(Directory: PFatNode; const ShortName: TShortName;
  out Exists: Boolean): TFileSystemStatus;
var
  Index: QWord;
  DirectoryRecord: TDirectoryRecord;
  Reader: TDirectoryReader;
begin
  Exists := False;
  Index := 0;
  StartDirectoryReading(Reader, Directory);
  repeat
    Result := ReadRecordThrough(Reader, Index, DirectoryRecord);
    if Result = StatusEndOfDirectory then
      Exit(StatusSuccess);
    if Result <> StatusSuccess then
      Exit;
    if DirectoryRecord.Name[0] = EntryEndOfDirectory then
      Exit(StatusSuccess);
    if (DirectoryRecord.Name[0] <> EntryDeleted) and not RecordIsLongNamePart(DirectoryRecord) and
       MemoryIsEqual(@DirectoryRecord.Name[0], @ShortName[0], ShortNameLength) then
    begin
      Exists := True;
      Exit(StatusSuccess);
    end;
    Inc(Index);
  until False;
end;

{ The number after "~" in a short name's base (0: none). }
function NumericTailOf(const ShortName: TShortName): LongWord;
var
  Index: Integer;
begin
  Result := 0;
  Index := 0;
  while (Index < 8) and (ShortName[Index] <> Ord('~')) do
    Inc(Index);
  Inc(Index);
  while (Index < 8) and (ShortName[Index] >= Ord('0')) and (ShortName[Index] <= Ord('9')) do
  begin
    Result := Result * 10 + LongWord(ShortName[Index] - Ord('0'));
    Inc(Index);
  end;
end;

{ Marks in Taken the tails below NumericTailWindow that names made from
  BasisName already have in Directory: one pass over the folder, rather
  than one for each number tried. }
function CollectTakenTails(Directory: PFatNode; const BasisName: TShortName;
  var Taken: TTakenTails): TFileSystemStatus;
var
  Index: QWord;
  DirectoryRecord: TDirectoryRecord;
  Reader: TDirectoryReader;
  Number: LongWord;
  Candidate: TShortName;
begin
  FillMemory(@Taken, SizeOf(Taken), 0);
  Index := 0;
  StartDirectoryReading(Reader, Directory);
  repeat
    Result := ReadRecordThrough(Reader, Index, DirectoryRecord);
    if Result = StatusEndOfDirectory then
      Exit(StatusSuccess);
    if Result <> StatusSuccess then
      Exit;
    if DirectoryRecord.Name[0] = EntryEndOfDirectory then
      Exit(StatusSuccess);
    if (DirectoryRecord.Name[0] <> EntryDeleted) and not RecordIsLongNamePart(DirectoryRecord) then
    begin
      Number := NumericTailOf(DirectoryRecord.Name);
      if (Number > 0) and (Number < NumericTailWindow) then
      begin
        Candidate := BasisName;
        ApplyNumericTailTo(Candidate, Number);
        if MemoryIsEqual(@DirectoryRecord.Name[0], @Candidate[0], ShortNameLength) then
          Taken[Number div 8] := Taken[Number div 8] or (1 shl (Number mod 8));
      end;
    end;
    Inc(Index);
  until False;
end;

{ Settles the short name of Plan so that it is unique in Directory. }
function ChooseShortName(Directory: PFatNode; var Plan: TNamePlan): TFileSystemStatus;
var
  BasisName: TShortName;
  Exists: Boolean;
  Number: LongWord;
  Taken: TTakenTails;
begin
  if not Plan.NeedsNumericTail then
  begin
    Result := ShortNameExists(Directory, Plan.ShortName, Exists);
    if (Result <> StatusSuccess) or not Exists then
      Exit;
    { The plain form is taken: fall back to a numbered form, which only
      a long name can explain. }
    Plan.NeedsLongName := True;
    Plan.CaseFlags := 0;
  end;

  BasisName := Plan.ShortName;
  Result := CollectTakenTails(Directory, BasisName, Taken);
  if Result <> StatusSuccess then
    Exit;
  for Number := 1 to NumericTailWindow - 1 do
    if (Taken[Number div 8] and (1 shl (Number mod 8))) = 0 then
    begin
      Plan.ShortName := BasisName;
      ApplyNumericTail(Plan, Number);
      Exit(StatusSuccess);
    end;
  { Every number of the window is taken: try the rest one by one. }
  for Number := NumericTailWindow to MaximumNumericTail do
  begin
    Plan.ShortName := BasisName;
    ApplyNumericTail(Plan, Number);
    Result := ShortNameExists(Directory, Plan.ShortName, Exists);
    if Result <> StatusSuccess then
      Exit;
    if not Exists then
      Exit(StatusSuccess);
  end;
  Result := StatusAlreadyExists;
end;

{ --- Directory space ------------------------------------------------- }

{ Finds Count consecutive free records in Directory, growing it if
  needed. Returns the index of the first. }
function FindFreeRecords(Directory: PFatNode; Count: Integer; out FirstIndex: QWord): TFileSystemStatus;
var
  Volume: PVolume;
  Index: QWord;
  RunStart: QWord;
  RunLength: Integer;
  DirectoryRecord: TDirectoryRecord;
  ClusterCount: LongWord;
  LastCluster: LongWord;
  NewCluster: LongWord;
  Reader: TDirectoryReader;
begin
  Volume := Directory^.Common.Volume;
  FirstIndex := 0;
  Index := 0;
  RunStart := 0;
  RunLength := 0;
  StartDirectoryReading(Reader, Directory);

  repeat
    Result := ReadRecordThrough(Reader, Index, DirectoryRecord);
    if Result = StatusEndOfDirectory then
    begin
      { Out of records: add a cluster, whose records are all free. }
      if Directory^.IsFixedRoot then
        Exit(StatusNoSpace);
      Result := MeasureChain(Directory, ClusterCount, LastCluster);
      if Result <> StatusSuccess then
        Exit;
      Result := AllocateCluster(Volume, LastCluster, NewCluster);
      if Result <> StatusSuccess then
        Exit;
      Continue;
    end;
    if Result <> StatusSuccess then
      Exit;

    if (DirectoryRecord.Name[0] = EntryEndOfDirectory) or (DirectoryRecord.Name[0] = EntryDeleted) then
    begin
      if RunLength = 0 then
        RunStart := Index;
      Inc(RunLength);
      if RunLength = Count then
      begin
        FirstIndex := RunStart;
        Exit(StatusSuccess);
      end;
    end
    else
      RunLength := 0;
    Inc(Index);
  until False;
end;

{ Writes the long name records (if any) and the short record at
  FirstIndex. Returns the index of the short record. }
function WriteEntrySet(Directory: PFatNode; FirstIndex: QWord; const Plan: TNamePlan;
  const ShortRecord: TDirectoryRecord; out ShortIndex: QWord): TFileSystemStatus;
var
  LongNameRecords: Integer;
  Checksum: Byte;
  Part: Integer;
  DirectoryRecord: TDirectoryRecord;
  Index: QWord;
begin
  LongNameRecords := LongNameRecordCount(Plan);
  Checksum := ShortNameChecksum(ShortRecord.Name);
  Index := FirstIndex;

  { The record with the highest ordinal comes first. }
  for Part := LongNameRecords downto 1 do
  begin
    BuildLongNameRecord(Plan, Part, Checksum, DirectoryRecord);
    Result := WriteDirectoryRecord(Directory, Index, DirectoryRecord);
    if Result <> StatusSuccess then
      Exit;
    Inc(Index);
  end;

  Result := WriteDirectoryRecord(Directory, Index, ShortRecord);
  ShortIndex := Index;
end;

function MarkRecordsDeleted(Directory: PFatNode; FirstIndex, LastIndex: QWord): TFileSystemStatus;
var
  Index: QWord;
  DirectoryRecord: TDirectoryRecord;
begin
  Index := FirstIndex;
  while Index <= LastIndex do
  begin
    Result := ReadDirectoryRecord(Directory, Index, DirectoryRecord);
    if Result <> StatusSuccess then
      Exit;
    DirectoryRecord.Name[0] := EntryDeleted;
    Result := WriteDirectoryRecord(Directory, Index, DirectoryRecord);
    if Result <> StatusSuccess then
      Exit;
    Inc(Index);
  end;
  Result := StatusSuccess;
end;

{ Plans Name and places it in Directory with ShortRecord's contents. }
function PlaceName(Directory: PFatNode; Name: PChar; var ShortRecord: TDirectoryRecord;
  out SetFirstIndex: QWord; out ShortIndex: QWord): TFileSystemStatus;
var
  Plan: TNamePlan;
begin
  Result := PlanName(Name, Plan);
  if Result <> StatusSuccess then
    Exit;
  Result := ChooseShortName(Directory, Plan);
  if Result <> StatusSuccess then
    Exit;

  ShortRecord.Name := Plan.ShortName;
  ShortRecord.CaseFlags := Plan.CaseFlags;

  Result := FindFreeRecords(Directory, LongNameRecordCount(Plan) + 1, SetFirstIndex);
  if Result <> StatusSuccess then
    Exit;
  Result := WriteEntrySet(Directory, SetFirstIndex, Plan, ShortRecord, ShortIndex);
end;

{ --- Helpers --------------------------------------------------------- }

function DirectoryClusterForDotDot(Directory: PFatNode): LongWord;
begin
  { ".." of a directory in the root points at cluster 0, even on FAT32. }
  if Directory^.IsRoot then
    Result := 0
  else
    Result := Directory^.FirstCluster;
end;

function IsDotDotRecord(const DirectoryRecord: TDirectoryRecord): Boolean;
var
  Index: Integer;
begin
  Result := (DirectoryRecord.Name[0] = Ord('.')) and (DirectoryRecord.Name[1] = Ord('.')) and
    ((DirectoryRecord.Attributes and AttributeDirectory) <> 0);
  for Index := 2 to 10 do
    if DirectoryRecord.Name[Index] <> Ord(' ') then
      Result := False;
end;

procedure StampRecord(var DirectoryRecord: TDirectoryRecord; Time: TUnixTime);
var
  DateWord: Word;
  TimeWord: Word;
begin
  UnixTimeToDosDateTime(Time, DateWord, TimeWord);
  DirectoryRecord.CreationDate := DateWord;
  DirectoryRecord.CreationTime := TimeWord;
  DirectoryRecord.CreationTimeTenths := 0;
  DirectoryRecord.WriteDate := DateWord;
  DirectoryRecord.WriteTime := TimeWord;
  DirectoryRecord.LastAccessDate := DateWord;
end;

function WriteDotEntries(Volume: PVolume; DirectoryCluster: LongWord; ParentCluster: LongWord;
  const Template: TDirectoryRecord): TFileSystemStatus;
var
  Fat: PFatVolume;
  DotRecord: TDirectoryRecord;
begin
  Fat := PFatVolume(Volume^.DriverData);

  DotRecord := Template;
  FillMemory(@DotRecord.Name[0], ShortNameLength, Ord(' '));
  DotRecord.Name[0] := Ord('.');
  DotRecord.CaseFlags := 0;
  DotRecord.Attributes := AttributeDirectory;
  DotRecord.FileSize := 0;
  SetRecordFirstCluster(DotRecord, DirectoryCluster);
  if not VolumeWrite(Volume, ClusterOffset(Fat, DirectoryCluster), DirectoryEntrySize, @DotRecord) then
    Exit(StatusIoError);

  DotRecord.Name[1] := Ord('.');
  SetRecordFirstCluster(DotRecord, ParentCluster);
  if not VolumeWrite(Volume, ClusterOffset(Fat, DirectoryCluster) + DirectoryEntrySize,
    DirectoryEntrySize, @DotRecord) then
    Exit(StatusIoError);
  Result := StatusSuccess;
end;

{ Makes sure Node owns enough clusters for NewSize bytes. }
{ Grows Node's chain to hold NewSize bytes. Clusters it adds are zeroed
  (AllocateCluster); ZeroedFrom is where they start in the file, so
  zeroing a gap past the old size can stop there. }
function EnsureCapacity(Node: PFatNode; NewSize: QWord; out ZeroedFrom: QWord): TFileSystemStatus;
var
  Fat: PFatVolume;
  Volume: PVolume;
  NeededClusters: QWord;
  ClusterCount: LongWord;
  LastCluster: LongWord;
  NewCluster: LongWord;
begin
  Volume := Node^.Common.Volume;
  Fat := PFatVolume(Volume^.DriverData);
  NeededClusters := (NewSize + Fat^.BytesPerCluster - 1) div Fat^.BytesPerCluster;

  Result := MeasureChain(Node, ClusterCount, LastCluster);
  ZeroedFrom := QWord(ClusterCount) * Fat^.BytesPerCluster;
  if Result <> StatusSuccess then
    Exit;

  while ClusterCount < NeededClusters do
  begin
    Result := AllocateCluster(Volume, LastCluster, NewCluster);
    if Result <> StatusSuccess then
      Exit;
    if Node^.FirstCluster = 0 then
      Node^.FirstCluster := NewCluster;
    LastCluster := NewCluster;
    Inc(ClusterCount);
  end;
  Result := StatusSuccess;
end;

{ Writes Count bytes from Source (or zeros when Source is nil) into the
  node's clusters at Offset. The clusters must exist. }
function WriteIntoClusters(Node: PFatNode; Offset: QWord; Source: PByte; Count: QWord;
  out Written: QWord): TFileSystemStatus;
var
  Fat: PFatVolume;
  Volume: PVolume;
  Cluster: LongWord;
  OffsetInCluster: QWord;
  ChunkBytes: QWord;
  WriteSucceeded: Boolean;
begin
  Volume := Node^.Common.Volume;
  Fat := PFatVolume(Volume^.DriverData);
  Written := 0;

  while Count > 0 do
  begin
    Result := FindClusterOfChain(Node, LongWord(Offset div Fat^.BytesPerCluster), Cluster);
    if Result = StatusEndOfDirectory then
      Exit(StatusCorrupted);
    if Result <> StatusSuccess then
      Exit;

    OffsetInCluster := Offset mod Fat^.BytesPerCluster;
    ChunkBytes := Fat^.BytesPerCluster - OffsetInCluster;
    if ChunkBytes > Count then
      ChunkBytes := Count;

    if Source <> nil then
      WriteSucceeded := VolumeWrite(Volume, ClusterOffset(Fat, Cluster) + OffsetInCluster, ChunkBytes, Source)
    else
      WriteSucceeded := VolumeWriteZeros(Volume, ClusterOffset(Fat, Cluster) + OffsetInCluster, ChunkBytes);
    if not WriteSucceeded then
      Exit(StatusIoError);

    if Source <> nil then
      Source := Source + ChunkBytes;
    Offset := Offset + ChunkBytes;
    Count := Count - ChunkBytes;
    Written := Written + ChunkBytes;
  end;
  Result := StatusSuccess;
end;

function DirectoryIsEmpty(Directory: PFatNode; out IsEmpty: Boolean): TFileSystemStatus;
var
  Cursor: TDirectoryCursor;
  Entry: TFatEntry;
begin
  Cursor.Position := 0;
  Cursor.Extra := 0;
  Result := NextEntry(Directory, Cursor, Entry);
  IsEmpty := Result = StatusEndOfDirectory;
  if (Result = StatusEndOfDirectory) or (Result = StatusSuccess) then
    Result := StatusSuccess;
end;

{ --- Driver routines ------------------------------------------------- }

function FatCreateNode(Directory: PNode; Name: PChar; Kind: TNodeKind; LinkTarget: PChar;
  out Created: PNode): TFileSystemStatus;
var
  Parent: PFatNode;
  Volume: PVolume;
  ShortRecord: TDirectoryRecord;
  NewCluster: LongWord;
  Entry: TFatEntry;
  Node: PFatNode;
begin
  Created := nil;
  if (Kind <> NodeKindFile) and (Kind <> NodeKindDirectory) then
    Exit(StatusUnsupported); { FAT has no symbolic links }

  Parent := PFatNode(Directory);
  Volume := Directory^.Volume;

  FillMemory(@ShortRecord, SizeOf(ShortRecord), 0);
  StampRecord(ShortRecord, CurrentWallClockTime);
  NewCluster := 0;
  if Kind = NodeKindDirectory then
  begin
    ShortRecord.Attributes := AttributeDirectory;
    Result := AllocateCluster(Volume, 0, NewCluster);
    if Result <> StatusSuccess then
      Exit;
    SetRecordFirstCluster(ShortRecord, NewCluster);
    Result := WriteDotEntries(Volume, NewCluster, DirectoryClusterForDotDot(Parent), ShortRecord);
    if Result <> StatusSuccess then
    begin
      FreeClusterChain(Volume, NewCluster);
      Exit;
    end;
  end
  else
    ShortRecord.Attributes := AttributeArchive;

  Result := PlaceName(Parent, Name, ShortRecord, Entry.SetFirstIndex, Entry.ShortEntryIndex);
  if Result = StatusSuccess then
    Result := DirectoryRecordOffset(Parent, Entry.ShortEntryIndex, Entry.EntryOffset);
  if Result <> StatusSuccess then
  begin
    if NewCluster <> 0 then
      FreeClusterChain(Volume, NewCluster);
    Exit;
  end;

  Entry.DirectoryRecord := ShortRecord;
  Node := CreateNodeFromEntry(Volume, Entry);
  if Node = nil then
    Exit(StatusOutOfMemory);
  Created := @Node^.Common;
end;

{ Frees the clusters of Node's chain past those Size bytes need. }
function CutChain(Node: PFatNode; Size: QWord): TFileSystemStatus;
var
  Volume: PVolume;
  Fat: PFatVolume;
  KeepClusters: QWord;
  LastKept: LongWord;
  FirstFreed: LongWord;
begin
  Volume := Node^.Common.Volume;
  Fat := PFatVolume(Volume^.DriverData);
  KeepClusters := (Size + Fat^.BytesPerCluster - 1) div Fat^.BytesPerCluster;
  Node^.ChainHint := 0;
  if KeepClusters = 0 then
  begin
    Result := StatusSuccess;
    if Node^.FirstCluster <> 0 then
      Result := FreeClusterChain(Volume, Node^.FirstCluster);
    Node^.FirstCluster := 0;
    Exit;
  end;
  Result := FindClusterOfChain(Node, LongWord(KeepClusters - 1), LastKept);
  Node^.ChainHint := 0;
  if Result <> StatusSuccess then
    Exit;
  if not ReadFatEntry(Volume, LastKept, FirstFreed) then
    Exit(StatusIoError);
  if IsEndOfChain(Fat, FirstFreed) then
    Exit;
  if not WriteFatEntry(Volume, LastKept, Fat^.EndOfChainMarker) then
    Exit(StatusIoError);
  Result := FreeClusterChain(Volume, FirstFreed);
end;

function FatWriteFile(Node: PNode; Offset: QWord; Buffer: Pointer; ByteCount: QWord;
  out BytesWritten: QWord): TFileSystemStatus;
var
  FatNode: PFatNode;
  OldSize: QWord;
  NewEnd: QWord;
  GapWritten: QWord;
  ZeroedFrom: QWord;
  UpdateStatus: TFileSystemStatus;
begin
  BytesWritten := 0;
  FatNode := PFatNode(Node);
  OldSize := Node^.Information.SizeInBytes;
  if (Offset > MaximumFatFileSize) or (ByteCount > MaximumFatFileSize - Offset) then
    Exit(StatusNoSpace);
  NewEnd := Offset + ByteCount;

  Result := EnsureCapacity(FatNode, NewEnd, ZeroedFrom);
  if ZeroedFrom > Offset then
    ZeroedFrom := Offset;
  if (Result = StatusSuccess) and (ZeroedFrom > OldSize) then
    Result := WriteIntoClusters(FatNode, OldSize, nil, ZeroedFrom - OldSize, GapWritten);
  if Result = StatusSuccess then
    Result := WriteIntoClusters(FatNode, Offset, PByte(Buffer), ByteCount, BytesWritten);

  { The size grows only over what was written: a write past the end
    that got no clusters (out of space) leaves the size, and gives back
    the clusters it took. }
  if (BytesWritten > 0) and (Offset + BytesWritten > OldSize) then
    Node^.Information.SizeInBytes := Offset + BytesWritten
  else if NewEnd > OldSize then
    CutChain(FatNode, OldSize);
  UpdateStatus := UpdateNodeRecord(FatNode, True);
  if Result = StatusSuccess then
    Result := UpdateStatus;
end;

function FatSetFileSize(Node: PNode; NewSize: QWord): TFileSystemStatus;
var
  FatNode: PFatNode;
  OldSize: QWord;
  Written: QWord;
  ZeroedFrom: QWord;
begin
  FatNode := PFatNode(Node);
  OldSize := Node^.Information.SizeInBytes;
  if NewSize > MaximumFatFileSize then
    Exit(StatusNoSpace);

  if NewSize > OldSize then
  begin
    Result := EnsureCapacity(FatNode, NewSize, ZeroedFrom);
    if ZeroedFrom > NewSize then
      ZeroedFrom := NewSize;
    if (Result = StatusSuccess) and (ZeroedFrom > OldSize) then
      Result := WriteIntoClusters(FatNode, OldSize, nil, ZeroedFrom - OldSize, Written);
    if Result <> StatusSuccess then
    begin
      { Out of space part of the way: the clusters taken go back. }
      CutChain(FatNode, OldSize);
      Exit;
    end;
  end
  else if NewSize < OldSize then
  begin
    Result := CutChain(FatNode, NewSize);
    if Result <> StatusSuccess then
      Exit;
  end;

  Node^.Information.SizeInBytes := NewSize;
  Result := UpdateNodeRecord(FatNode, True);
end;

function FatRemoveNode(Directory: PNode; Name: PChar; Node: PNode): TFileSystemStatus;
var
  FatNode: PFatNode;
  IsEmpty: Boolean;
begin
  FatNode := PFatNode(Node);
  if FatNode^.IsRoot then
    Exit(StatusInvalidPath);

  if Node^.Information.Kind = NodeKindDirectory then
  begin
    Result := DirectoryIsEmpty(FatNode, IsEmpty);
    if Result <> StatusSuccess then
      Exit;
    if not IsEmpty then
      Exit(StatusDirectoryNotEmpty);
  end;

  Result := MarkRecordsDeleted(PFatNode(Directory), FatNode^.SetFirstIndex, FatNode^.ShortEntryIndex);
  if Result <> StatusSuccess then
    Exit;
  if FatNode^.FirstCluster <> 0 then
    Result := FreeClusterChain(Node^.Volume, FatNode^.FirstCluster);
  FatNode^.FirstCluster := 0;
  FatNode^.ChainHint := 0;
end;

function FatRemoveOpenNode(Directory: PNode; Name: PChar; Node: PNode): TFileSystemStatus;
var
  FatNode: PFatNode;
begin
  FatNode := PFatNode(Node);
  if Node^.Information.Kind = NodeKindDirectory then
    Exit(StatusInUse);
  Result := MarkRecordsDeleted(PFatNode(Directory), FatNode^.SetFirstIndex, FatNode^.ShortEntryIndex);
  if Result <> StatusSuccess then
    Exit;
  FatNode^.IsDetached := True;
  Node^.RemovalPending := True;
end;

function FatFinishRemoval(Node: PNode): TFileSystemStatus;
var
  FatNode: PFatNode;
begin
  FatNode := PFatNode(Node);
  Result := StatusSuccess;
  if FatNode^.FirstCluster <> 0 then
    Result := FreeClusterChain(Node^.Volume, FatNode^.FirstCluster);
  FatNode^.FirstCluster := 0;
  FatNode^.ChainHint := 0;
  Node^.RemovalPending := False;
end;

function FatRenameNode(SourceDirectory: PNode; SourceName: PChar; Node: PNode;
  TargetDirectory: PNode; TargetName: PChar): TFileSystemStatus;
var
  FatNode: PFatNode;
  Source: PFatNode;
  Target: PFatNode;
  Volume: PVolume;
  Fat: PFatVolume;
  SavedRecords: array[0..MaximumEntrySetSize - 1] of TDirectoryRecord;
  SavedCount: QWord;
  Index: QWord;
  ShortRecord: TDirectoryRecord;
  DotDotRecord: TDirectoryRecord;
  NewSetFirst: QWord;
  NewShortIndex: QWord;
  NewOffset: QWord;
begin
  FatNode := PFatNode(Node);
  Source := PFatNode(SourceDirectory);
  Target := PFatNode(TargetDirectory);
  Volume := Node^.Volume;
  Fat := PFatVolume(Volume^.DriverData);

  { Keep the old records so they can be put back if the new name does
    not fit. }
  SavedCount := FatNode^.ShortEntryIndex - FatNode^.SetFirstIndex + 1;
  if (SavedCount = 0) or (SavedCount > MaximumEntrySetSize) then
    Exit(StatusCorrupted);
  for Index := 0 to SavedCount - 1 do
  begin
    Result := ReadDirectoryRecord(Source, FatNode^.SetFirstIndex + Index, SavedRecords[Index]);
    if Result <> StatusSuccess then
      Exit;
  end;
  ShortRecord := SavedRecords[SavedCount - 1];

  Result := MarkRecordsDeleted(Source, FatNode^.SetFirstIndex, FatNode^.ShortEntryIndex);
  if Result <> StatusSuccess then
    Exit;

  Result := PlaceName(Target, TargetName, ShortRecord, NewSetFirst, NewShortIndex);
  if Result = StatusSuccess then
    Result := DirectoryRecordOffset(Target, NewShortIndex, NewOffset);
  if Result <> StatusSuccess then
  begin
    for Index := 0 to SavedCount - 1 do { unsigned-loop: SavedCount >= 1 (checked above) }
      WriteDirectoryRecord(Source, FatNode^.SetFirstIndex + Index, SavedRecords[Index]);
    Exit;
  end;

  { A directory moved to a new parent must point its ".." there. }
  if (Node^.Information.Kind = NodeKindDirectory) and (Source <> Target) and
     IsValidDataCluster(Fat, FatNode^.FirstCluster) then
  begin
    if not VolumeRead(Volume, ClusterOffset(Fat, FatNode^.FirstCluster) + DirectoryEntrySize,
      DirectoryEntrySize, @DotDotRecord) then
      Exit(StatusIoError);
    { Only a real ".." record is rewritten; a damaged directory keeps
      what it has rather than losing a record of someone else's. }
    if not IsDotDotRecord(DotDotRecord) then
      Exit(StatusCorrupted);
    SetRecordFirstCluster(DotDotRecord, DirectoryClusterForDotDot(Target));
    if not VolumeWrite(Volume, ClusterOffset(Fat, FatNode^.FirstCluster) + DirectoryEntrySize,
      DirectoryEntrySize, @DotDotRecord) then
      Exit(StatusIoError);
  end;

  FatNode^.SetFirstIndex := NewSetFirst;
  FatNode^.ShortEntryIndex := NewShortIndex;
  FatNode^.EntryOffset := NewOffset;
  Node^.Information.NodeNumber := NewOffset;
  Result := StatusSuccess;
end;

function FatSync(Volume: PVolume): TFileSystemStatus;
var
  Fat: PFatVolume;
  Information: TFileSystemInformationSector;
begin
  Fat := PFatVolume(Volume^.DriverData);
  if Fat^.FileSystemInformationOffset = 0 then
    Exit(StatusSuccess);

  if not VolumeRead(Volume, Fat^.FileSystemInformationOffset, SizeOf(Information), @Information) then
    Exit(StatusIoError);
  if (Information.LeadSignature <> FileSystemInformationLeadSignature) or
     (Information.StructSignature <> FileSystemInformationStructSignature) or
     (Information.TrailSignature <> FileSystemInformationTrailSignature) then
    Exit(StatusSuccess); { not a valid FSInfo sector; leave it alone }

  Information.FreeCount := Fat^.FreeClusterCount;
  Information.NextFree := Fat^.NextFreeHint;
  if not VolumeWrite(Volume, Fat^.FileSystemInformationOffset, SizeOf(Information), @Information) then
    Exit(StatusIoError);
  Result := StatusSuccess;
end;

end.
