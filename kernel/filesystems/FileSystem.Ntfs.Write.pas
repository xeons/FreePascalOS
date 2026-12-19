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
  Creating, renaming and removing files and folders on NTFS.

  A new file or folder gets a record (FileSystem.Ntfs.Allocation) with
  $STANDARD_INFORMATION (the time now, the root's security identifier,
  or where the root has none an own descriptor letting everyone in),
  one $FILE_NAME and an empty $DATA or $INDEX_ROOT, and an entry in its
  folder's index. Names are kept in the Win32 name space when Windows
  could make them too, else in the POSIX one; no DOS (8.3) names are
  made (ntfs-3g does not make them either, and Windows does without).
  Removing a name takes its DOS companion with it.

  The index entries change before the record (a name is added to the
  index first and taken out of it first), so that an interrupted change
  leaves at worst a record that chkdsk gives a name in found.000, never
  an entry naming a record that is gone.

  Not yet: symbolic links (a reparse point would need an entry in
  $Extend\$Reparse), and hard links (only the VFS's optional
  CreateHardLink is missing; removing and renaming handle files with
  several names).
}
unit FileSystem.Ntfs.Write;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types;

function NtfsCreateNode(Directory: PNode; Name: PChar; Kind: TNodeKind; LinkTarget: PChar;
  out Created: PNode): TFileSystemStatus;
function NtfsRemoveNode(Directory: PNode; Name: PChar; Node: PNode): TFileSystemStatus;
function NtfsRemoveOpenNode(Directory: PNode; Name: PChar; Node: PNode): TFileSystemStatus;
function NtfsFinishRemoval(Node: PNode): TFileSystemStatus;
function NtfsRenameNode(SourceDirectory: PNode; SourceName: PChar; Node: PNode;
  TargetDirectory: PNode; TargetName: PChar): TFileSystemStatus;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  FileSystem.Ntfs.Structures,
  FileSystem.Ntfs.RunLists,
  FileSystem.Ntfs.Volume,
  FileSystem.Ntfs.Streams,
  FileSystem.Ntfs.Names,
  FileSystem.Ntfs.Indexes,
  FileSystem.Ntfs.IndexEdit,
  FileSystem.Ntfs.Nodes,
  FileSystem.Ntfs.Journal,
  FileSystem.Ntfs.Allocation,
  FileSystem.Ntfs.RecordEdit,
  FileSystem.Ntfs.Metadata;

type
  TNameUnits = array[0..MaximumNameCharacters] of Word;

const
  { The security descriptor new files get where the root has no
    security identifier ($Secure) to share (volumes made by mkntfs):
    owner and group Administrators, Everyone allowed everything,
    inherited by what is made inside (as ntfs-3g's ntfs_sd_add_everyone
    makes it). }
  EveryoneDescriptor: array[0..79] of Byte = (
    $01, $00, $04, $80, $14, $00, $00, $00, $24, $00, $00, $00, $00, $00, $00, $00,
    $34, $00, $00, $00,
    $01, $02, $00, $00, $00, $00, $00, $05, $20, $00, $00, $00, $20, $02, $00, $00,
    $01, $02, $00, $00, $00, $00, $00, $05, $20, $00, $00, $00, $20, $02, $00, $00,
    $02, $00, $1C, $00, $01, $00, $00, $00,
    $00, $03, $14, $00, $FF, $01, $1F, $00, $01, $01, $00, $00, $00, $00, $00, $01,
    $00, $00, $00, $00);

{ --- Names ----------------------------------------------------------- }

function ReadName(Name: PChar; out Units: TNameUnits; out UnitCount: LongWord): TFileSystemStatus;
begin
  Result := NameFromUtf8(Name, @Units[0], UnitCount);
  if (Result = StatusSuccess) and ((UnitCount = 0) or not NameIsPortable(@Units[0], UnitCount)) then
    Result := StatusInvalidName;
end;

{ Win32 names may not end in a space or a dot. }
function NameSpaceFor(Units: PWord; UnitCount: LongWord): Byte;
begin
  if (Units[UnitCount - 1] = Ord(' ')) or (Units[UnitCount - 1] = Ord('.')) then
    Result := NameSpacePosix
  else
    Result := NameSpaceWin32;
end;

function FileNameOf(Attribute: PAttributeHeader): PFileNameAttribute;
var
  Value: PByte;
  ValueLength: LongWord;
begin
  Result := nil;
  if Attribute^.AttributeType <> AttributeFileName then
    Exit;
  Value := ResidentValue(Attribute, ValueLength);
  if (Value = nil) or (ValueLength < FileNameHeaderSize) or
     (FileNameValueLength(PFileNameAttribute(Value)^.NameLength) > ValueLength) then
    Exit;
  Result := PFileNameAttribute(Value);
end;

{ The $FILE_NAME of the name Units in folder Parent (the exact name,
  else one equal but for case); DOS names are not looked at. }
function FindOwnName(Ntfs: PNtfsVolume; Buffer: PByte; Parent: QWord; Units: PWord; UnitCount: LongWord): PAttributeHeader;
var
  Attribute: PAttributeHeader;
  Corrupt: Boolean;
  FileName: PFileNameAttribute;
  IgnoreCase: Boolean;
begin
  for IgnoreCase := False to True do
  begin
    Attribute := FirstAttribute(Buffer, Corrupt);
    while Attribute <> nil do
    begin
      FileName := FileNameOf(Attribute);
      if (FileName <> nil) and (FileName^.NameSpace <> NameSpaceDos) and
         (ReferenceRecord(FileName^.ParentDirectory) = Parent) and
         (CompareNames(Ntfs, Units, UnitCount, @FileName^.Name[0], FileName^.NameLength, IgnoreCase) = 0) then
        Exit(Attribute);
      Attribute := NextAttribute(Buffer, Attribute, Corrupt);
    end;
  end;
  Result := nil;
end;

{ The DOS companion of a Win32 name in folder Parent. }
function FindDosName(Buffer: PByte; Parent: QWord): PAttributeHeader;
var
  Corrupt: Boolean;
  FileName: PFileNameAttribute;
begin
  Result := FirstAttribute(Buffer, Corrupt);
  while Result <> nil do
  begin
    FileName := FileNameOf(Result);
    if (FileName <> nil) and (FileName^.NameSpace = NameSpaceDos) and
       (ReferenceRecord(FileName^.ParentDirectory) = Parent) then
      Exit;
    Result := NextAttribute(Buffer, Result, Corrupt);
  end;
end;

function CountOwnNames(Buffer: PByte): LongWord;
var
  Attribute: PAttributeHeader;
  Corrupt: Boolean;
  FileName: PFileNameAttribute;
begin
  Result := 0;
  Attribute := FirstAttribute(Buffer, Corrupt);
  while Attribute <> nil do
  begin
    FileName := FileNameOf(Attribute);
    if (FileName <> nil) and (FileName^.NameSpace <> NameSpaceDos) then
      Inc(Result);
    Attribute := NextAttribute(Buffer, Attribute, Corrupt);
  end;
end;

{ Takes a name (and its DOS companion) out of the folder's index and out
  of the record in Buffer (not yet written). }
function DropName(Volume: PVolume; Buffer: PByte; Directory: QWord; Units: PWord; UnitCount: LongWord;
  RecordNumber: QWord): TFileSystemStatus;
var
  Ntfs: PNtfsVolume;
  Attribute: PAttributeHeader;
  Dos: PAttributeHeader;
  FileName: PFileNameAttribute;
  Header: PFileRecordHeader;
begin
  Ntfs := NtfsDataOf(Volume);
  Attribute := FindOwnName(Ntfs, Buffer, Directory, Units, UnitCount);
  if Attribute = nil then
    Exit(StatusUnsupported);
  FileName := FileNameOf(Attribute);
  Result := RemoveIndexEntry(Volume, Directory, @FileName^.Name[0], FileName^.NameLength, RecordNumber);
  if Result <> StatusSuccess then
    Exit;
  Header := PFileRecordHeader(Buffer);
  Dos := nil;
  if FileName^.NameSpace = NameSpaceWin32 then
    Dos := FindDosName(Buffer, Directory);
  RemoveAttribute(Buffer, Attribute);
  if Header^.LinkCount > 0 then
    Header^.LinkCount := Header^.LinkCount - 1;
  if Dos <> nil then
  begin
    { The record moved up past the name taken out. }
    Dos := FindDosName(Buffer, Directory);
    FileName := FileNameOf(Dos);
    Result := RemoveIndexEntry(Volume, Directory, @FileName^.Name[0], FileName^.NameLength, RecordNumber);
    if (Result <> StatusSuccess) and (Result <> StatusNotFound) then
      Exit;
    RemoveAttribute(Buffer, Dos);
    if Header^.LinkCount > 0 then
      Header^.LinkCount := Header^.LinkCount - 1;
  end;
  Result := StatusSuccess;
end;

{ --- Records --------------------------------------------------------- }

{ Gives back the clusters of every non-resident attribute in a record. }
function FreeAttributeClusters(Volume: PVolume; Buffer: PByte): TFileSystemStatus;
var
  Attribute: PAttributeHeader;
  Corrupt: Boolean;
  NonResident: PNonResidentAttribute;
  Runs: TNtfsRunList;
  OutOfMemory: Boolean;
  Index: LongWord;
begin
  Result := StatusSuccess;
  Attribute := FirstAttribute(Buffer, Corrupt);
  while Attribute <> nil do
  begin
    if Attribute^.NonResident <> 0 then
    begin
      NonResident := PNonResidentAttribute(Attribute);
      InitializeRunList(Runs);
      if (NonResident^.MappingPairsOffset >= Attribute^.Length) or
         not DecodeMappingPairs(Runs, PByte(Attribute) + NonResident^.MappingPairsOffset,
           Attribute^.Length - NonResident^.MappingPairsOffset, NonResident^.LowestVcn, NonResident^.HighestVcn,
           OutOfMemory) then
      begin
        FreeRunList(Runs);
        if OutOfMemory then
          Exit(StatusOutOfMemory);
        Exit(StatusCorrupted);
      end;
      Index := 0;
      while (Result = StatusSuccess) and (Index < Runs.Count) do
      begin
        if Runs.Runs[Index].Lcn <> NoCluster then
          Result := FreeClusterRun(Volume, QWord(Runs.Runs[Index].Lcn), Runs.Runs[Index].Length);
        Inc(Index);
      end;
      FreeRunList(Runs);
      if Result <> StatusSuccess then
        Exit;
    end;
    Attribute := NextAttribute(Buffer, Attribute, Corrupt);
  end;
end;

{ Marks a record unused (its sequence number moves on, so references
  to it go stale) and gives it back. }
function ReleaseRecord(Volume: PVolume; RecordNumber: QWord; Buffer: PByte): TFileSystemStatus;
var
  Header: PFileRecordHeader;
begin
  Header := PFileRecordHeader(Buffer);
  Header^.Flags := Header^.Flags and not (RecordFlagInUse or RecordFlagDirectory);
  Header^.SequenceNumber := Header^.SequenceNumber + 1;
  if Header^.SequenceNumber = 0 then
    Header^.SequenceNumber := 1;
  Result := WriteMftRecord(Volume, RecordNumber, Buffer);
  if Result = StatusSuccess then
    Result := FreeRecord(Volume, RecordNumber);
end;

{ The extension records an attribute list names. }
function ReleaseExtensionRecords(Volume: PVolume; RecordNumber: QWord; Buffer: PByte): TFileSystemStatus;
var
  List: PByte;
  ListLength: LongWord;
  Offset: LongWord;
  Entry: PAttributeListEntry;
  Extension: QWord;
  Other: PByte;
  Header: PFileRecordHeader;
begin
  if FindRecordAttribute(Buffer, AttributeAttributeList, nil, 0) = nil then
    Exit(StatusSuccess);
  Result := LoadAttributeList(Volume, Buffer, List, ListLength);
  if Result <> StatusSuccess then
    Exit;
  Other := AllocateRecordBuffer(Volume);
  if Other = nil then
  begin
    FreeKernelMemory(List);
    Exit(StatusOutOfMemory);
  end;
  Offset := 0;
  while (Result = StatusSuccess) and (Offset + SizeOf(TAttributeListEntry) <= ListLength) do
  begin
    Entry := PAttributeListEntry(@List[Offset]);
    if Entry^.Length < SizeOf(TAttributeListEntry) then
      Break;
    Offset := Offset + Entry^.Length;
    Extension := ReferenceRecord(Entry^.Reference);
    if Extension = RecordNumber then
      Continue;
    Result := ReadMftRecord(Volume, Extension, Other);
    if Result <> StatusSuccess then
      Break;
    Header := PFileRecordHeader(Other);
    { Several attributes share an extension record: it is let go once. }
    if ((Header^.Flags and RecordFlagInUse) = 0) or (ReferenceRecord(Header^.BaseRecord) <> RecordNumber) then
      Continue;
    Result := FreeAttributeClusters(Volume, Other);
    if Result = StatusSuccess then
      Result := ReleaseRecord(Volume, Extension, Other);
  end;
  FreeKernelMemory(Other);
  FreeKernelMemory(List);
end;

{ Frees all a nameless node holds: its clusters and records. }
function DeleteNodeStorage(Node: PNtfsNode): TFileSystemStatus;
var
  Volume: PVolume;
  Buffer: PByte;
begin
  Volume := Node^.Common.Volume;
  Buffer := AllocateRecordBuffer(Volume);
  if Buffer = nil then
    Exit(StatusOutOfMemory);
  Result := ReadMftRecord(Volume, Node^.RecordNumber, Buffer);
  if Result = StatusSuccess then
    Result := ReleaseExtensionRecords(Volume, Node^.RecordNumber, Buffer);
  if Result = StatusSuccess then
    Result := FreeAttributeClusters(Volume, Buffer);
  if Result = StatusSuccess then
    Result := ReleaseRecord(Volume, Node^.RecordNumber, Buffer);
  FreeKernelMemory(Buffer);
  if Result = StatusSuccess then
  begin
    { What the node still holds is gone from the disk. }
    FreeStream(Node^.Data);
    InitializeStream(Node^.Data, AttributeData, nil, 0);
    Node^.HasData := False;
  end;
end;

{ --- Creating -------------------------------------------------------- }

{ Builds the record of a new file or folder in Buffer. }
function BuildRecord(Volume: PVolume; Buffer: PByte; RecordNumber: QWord; Sequence: Word; IsDirectory: Boolean;
  constref FileName: TFileNameAttribute): TFileSystemStatus;
var
  Ntfs: PNtfsVolume;
  Standard: TStandardInformation;
  Attribute: PAttributeHeader;
begin
  Ntfs := NtfsDataOf(Volume);
  FormatRecord(Volume, Buffer, RecordNumber, Sequence, IsDirectory);
  PFileRecordHeader(Buffer)^.LinkCount := 1;
  ZeroMemory(@Standard, SizeOf(Standard));
  Standard.CreationTime := FileName.CreationTime;
  Standard.ModificationTime := FileName.ModificationTime;
  Standard.RecordChangeTime := FileName.RecordChangeTime;
  Standard.AccessTime := FileName.AccessTime;
  Standard.FileAttributes := FileName.FileAttributes and not FileAttributeHasFileNameIndex;
  Standard.SecurityId := Ntfs^.DefaultSecurityId;
  Result := InsertResidentAttribute(Buffer, AttributeStandardInformation, nil, 0, @Standard, SizeOf(Standard),
    Attribute);
  if Result <> StatusSuccess then
    Exit;
  Result := InsertResidentAttribute(Buffer, AttributeFileName, nil, 0, @FileName,
    FileNameValueLength(FileName.NameLength), Attribute);
  if Result <> StatusSuccess then
    Exit;
  PResidentAttribute(Attribute)^.ResidentFlags := ResidentFlagIndexed;
  if Ntfs^.DefaultSecurityId = 0 then
  begin
    Result := InsertResidentAttribute(Buffer, AttributeSecurityDescriptor, nil, 0, @EveryoneDescriptor[0],
      SizeOf(EveryoneDescriptor), Attribute);
    if Result <> StatusSuccess then
      Exit;
  end;
  if IsDirectory then
    Result := InsertEmptyIndexRoot(Volume, Buffer)
  else
    Result := InsertResidentAttribute(Buffer, AttributeData, nil, 0, nil, 0, Attribute);
end;

{ The sequence number a record taken for a new node gets: the one it
  has (moved on when it was freed), or 1 for a record never used. }
function ReadSequence(Volume: PVolume; RecordNumber: QWord; Buffer: PByte; out Sequence: Word): TFileSystemStatus;
var
  Header: PFileRecordHeader;
begin
  Sequence := 1;
  Header := PFileRecordHeader(Buffer);
  Result := ReadMftRecord(Volume, RecordNumber, Buffer);
  if Result = StatusSuccess then
  begin
    if (Header^.Flags and RecordFlagInUse) <> 0 then
      Exit(StatusCorrupted);
    if Header^.SequenceNumber <> 0 then
      Sequence := Header^.SequenceNumber;
    Exit;
  end;
  { Never written (or unreadable): made anew. }
  ZeroMemory(Buffer, NtfsDataOf(Volume)^.MftRecordSize);
  Result := StatusSuccess;
end;

function NtfsCreateNode(Directory: PNode; Name: PChar; Kind: TNodeKind; LinkTarget: PChar;
  out Created: PNode): TFileSystemStatus;
var
  Volume: PVolume;
  Parent: PNtfsNode;
  Units: TNameUnits;
  UnitCount: LongWord;
  FileName: TFileNameAttribute;
  Now: QWord;
  RecordNumber: QWord;
  Sequence: Word;
  Buffer: PByte;
  Node: PNtfsNode;
  IsDirectory: Boolean;
begin
  Created := nil;
  Volume := Directory^.Volume;
  Parent := PNtfsNode(Directory);
  if (Kind <> NodeKindFile) and (Kind <> NodeKindDirectory) then
    Exit(StatusUnsupported);
  IsDirectory := Kind = NodeKindDirectory;
  Result := ReadName(Name, Units, UnitCount);
  if Result <> StatusSuccess then
    Exit;
  Result := BeginVolumeChange(Volume);
  if Result <> StatusSuccess then
    Exit;

  Now := CurrentNtfsTime;
  ZeroMemory(@FileName, SizeOf(FileName));
  FileName.ParentDirectory := MakeReference(Parent^.RecordNumber, Parent^.SequenceNumber);
  FileName.CreationTime := Now;
  FileName.ModificationTime := Now;
  FileName.RecordChangeTime := Now;
  FileName.AccessTime := Now;
  if IsDirectory then
    FileName.FileAttributes := FileAttributeHasFileNameIndex
  else
    FileName.FileAttributes := FileAttributeArchive;
  FileName.NameLength := Byte(UnitCount);
  FileName.NameSpace := NameSpaceFor(@Units[0], UnitCount);
  CopyMemory(@FileName.Name[0], @Units[0], UnitCount * 2);

  Buffer := AllocateRecordBuffer(Volume);
  if Buffer = nil then
    Exit(StatusOutOfMemory);
  Result := AllocateRecord(Volume, RecordNumber);
  if Result <> StatusSuccess then
  begin
    FreeKernelMemory(Buffer);
    Exit;
  end;
  Result := ReadSequence(Volume, RecordNumber, Buffer, Sequence);
  if Result = StatusSuccess then
    Result := BuildRecord(Volume, Buffer, RecordNumber, Sequence, IsDirectory, FileName);
  if Result = StatusSuccess then
    Result := WriteMftRecord(Volume, RecordNumber, Buffer);
  if Result = StatusSuccess then
  begin
    Result := AddIndexEntry(Volume, Parent^.RecordNumber, @FileName, FileNameValueLength(UnitCount),
      MakeReference(RecordNumber, Sequence));
    ForgetDirectoryIndex(Parent);
    if Result <> StatusSuccess then
      ReleaseRecord(Volume, RecordNumber, Buffer);
  end
  else
    FreeRecord(Volume, RecordNumber);
  if Result = StatusSuccess then
    Result := BuildNode(Volume, RecordNumber, Buffer, Node);
  FreeKernelMemory(Buffer);
  if Result <> StatusSuccess then
    Exit;
  TouchNode(Parent, False);
  Created := @Node^.Common;
end;

{ --- Removing -------------------------------------------------------- }

{ Takes the name away; Remaining tells how many names are left. }
function UnlinkName(Directory: PNtfsNode; Name: PChar; Node: PNtfsNode; out Remaining: LongWord): TFileSystemStatus;
var
  Volume: PVolume;
  Units: TNameUnits;
  UnitCount: LongWord;
  Buffer: PByte;
begin
  Remaining := 1;
  Volume := Node^.Common.Volume;
  if (Node^.RecordNumber < FirstUserRecord) or (Node^.RecordNumber = RecordRoot) then
    Exit(StatusAccessDenied);
  Result := NameFromUtf8(Name, @Units[0], UnitCount);
  if Result <> StatusSuccess then
    Exit;
  Result := BeginVolumeChange(Volume);
  if Result <> StatusSuccess then
    Exit;
  Buffer := AllocateRecordBuffer(Volume);
  if Buffer = nil then
    Exit(StatusOutOfMemory);
  Result := ReadMftRecord(Volume, Node^.RecordNumber, Buffer);
  if Result = StatusSuccess then
    Result := DropName(Volume, Buffer, Directory^.RecordNumber, @Units[0], UnitCount, Node^.RecordNumber);
  ForgetDirectoryIndex(Directory);
  if Result = StatusSuccess then
  begin
    Remaining := CountOwnNames(Buffer);
    Result := WriteMftRecord(Volume, Node^.RecordNumber, Buffer);
  end;
  if Result = StatusSuccess then
    FillNodeInformation(Node, Buffer);
  FreeKernelMemory(Buffer);
  if Result = StatusSuccess then
    TouchNode(Directory, False);
end;

function NtfsRemoveNode(Directory: PNode; Name: PChar; Node: PNode): TFileSystemStatus;
var
  NtfsNode: PNtfsNode;
  IsEmpty: Boolean;
  Remaining: LongWord;
begin
  NtfsNode := PNtfsNode(Node);
  if NtfsNode^.IsDirectory then
  begin
    Result := IndexIsEmpty(Node^.Volume, NtfsNode^.RecordNumber, IsEmpty);
    if Result <> StatusSuccess then
      Exit;
    if not IsEmpty then
      Exit(StatusDirectoryNotEmpty);
  end;
  Result := UnlinkName(PNtfsNode(Directory), Name, NtfsNode, Remaining);
  if (Result = StatusSuccess) and (Remaining = 0) then
    Result := DeleteNodeStorage(NtfsNode);
end;

function NtfsRemoveOpenNode(Directory: PNode; Name: PChar; Node: PNode): TFileSystemStatus;
var
  NtfsNode: PNtfsNode;
  Remaining: LongWord;
begin
  NtfsNode := PNtfsNode(Node);
  if NtfsNode^.IsDirectory then
    Exit(StatusInUse);
  Result := UnlinkName(PNtfsNode(Directory), Name, NtfsNode, Remaining);
  if (Result = StatusSuccess) and (Remaining = 0) then
  begin
    NtfsNode^.IsDetached := True;
    Node^.RemovalPending := True;
  end;
end;

function NtfsFinishRemoval(Node: PNode): TFileSystemStatus;
begin
  Node^.RemovalPending := False;
  Result := BeginVolumeChange(Node^.Volume);
  if Result = StatusSuccess then
    Result := DeleteNodeStorage(PNtfsNode(Node));
end;

{ --- Renaming -------------------------------------------------------- }

function NtfsRenameNode(SourceDirectory: PNode; SourceName: PChar; Node: PNode;
  TargetDirectory: PNode; TargetName: PChar): TFileSystemStatus;
var
  Volume: PVolume;
  Ntfs: PNtfsVolume;
  NtfsNode: PNtfsNode;
  Source: PNtfsNode;
  Target: PNtfsNode;
  OldUnits: TNameUnits;
  OldCount: LongWord;
  NewUnits: TNameUnits;
  NewCount: LongWord;
  Buffer: PByte;
  OldAttribute: PAttributeHeader;
  Dos: PAttributeHeader;
  FileName: TFileNameAttribute;
  Freed: LongWord;
  Attribute: PAttributeHeader;
begin
  Volume := Node^.Volume;
  Ntfs := NtfsDataOf(Volume);
  NtfsNode := PNtfsNode(Node);
  Source := PNtfsNode(SourceDirectory);
  Target := PNtfsNode(TargetDirectory);
  if (NtfsNode^.RecordNumber < FirstUserRecord) then
    Exit(StatusAccessDenied);
  Result := NameFromUtf8(SourceName, @OldUnits[0], OldCount);
  if Result = StatusSuccess then
    Result := ReadName(TargetName, NewUnits, NewCount);
  if Result <> StatusSuccess then
    Exit;
  Result := BeginVolumeChange(Volume);
  if Result <> StatusSuccess then
    Exit;
  Buffer := AllocateRecordBuffer(Volume);
  if Buffer = nil then
    Exit(StatusOutOfMemory);
  Result := ReadMftRecord(Volume, NtfsNode^.RecordNumber, Buffer);
  OldAttribute := nil;
  if Result = StatusSuccess then
  begin
    OldAttribute := FindOwnName(Ntfs, Buffer, Source^.RecordNumber, @OldUnits[0], OldCount);
    if OldAttribute = nil then
      Result := StatusUnsupported;
  end;
  if Result = StatusSuccess then
  begin
    { The new name must fit in the record once the old ones are out. }
    Freed := OldAttribute^.Length;
    if FileNameOf(OldAttribute)^.NameSpace = NameSpaceWin32 then
    begin
      Dos := FindDosName(Buffer, Source^.RecordNumber);
      if Dos <> nil then
        Freed := Freed + Dos^.Length;
    end;
    if RecordFreeSpace(Buffer) + Freed < ((24 + FileNameValueLength(NewCount) + 7) and not LongWord(7)) then
      Result := StatusNoSpace;
  end;
  if Result = StatusSuccess then
  begin
    ZeroMemory(@FileName, SizeOf(FileName));
    CopyMemory(@FileName, FileNameOf(OldAttribute), FileNameHeaderSize);
    CopyNodeFacts(NtfsNode, Buffer, FileName);
    FileName.ParentDirectory := MakeReference(Target^.RecordNumber, Target^.SequenceNumber);
    FileName.NameLength := Byte(NewCount);
    FileName.NameSpace := NameSpaceFor(@NewUnits[0], NewCount);
    CopyMemory(@FileName.Name[0], @NewUnits[0], NewCount * 2);
    { The new entry first, then the old ones go. }
    Result := AddIndexEntry(Volume, Target^.RecordNumber, @FileName, FileNameValueLength(NewCount),
      MakeReference(NtfsNode^.RecordNumber, NtfsNode^.SequenceNumber));
    ForgetDirectoryIndex(Target);
  end;
  if Result = StatusSuccess then
  begin
    Result := DropName(Volume, Buffer, Source^.RecordNumber, @OldUnits[0], OldCount, NtfsNode^.RecordNumber);
    ForgetDirectoryIndex(Source);
    if Result = StatusSuccess then
    begin
      Result := InsertResidentAttribute(Buffer, AttributeFileName, nil, 0, @FileName,
        FileNameValueLength(NewCount), Attribute);
      if Result = StatusSuccess then
      begin
        PResidentAttribute(Attribute)^.ResidentFlags := ResidentFlagIndexed;
        PFileRecordHeader(Buffer)^.LinkCount := PFileRecordHeader(Buffer)^.LinkCount + 1;
        Result := WriteMftRecord(Volume, NtfsNode^.RecordNumber, Buffer);
      end;
    end
    else
      { Back as it was: the new entry goes again. }
      RemoveIndexEntry(Volume, Target^.RecordNumber, @NewUnits[0], NewCount, NtfsNode^.RecordNumber);
  end;
  if Result = StatusSuccess then
    FillNodeInformation(NtfsNode, Buffer);
  FreeKernelMemory(Buffer);
  if Result = StatusSuccess then
  begin
    TouchNode(Source, False);
    if Target <> Source then
      TouchNode(Target, False);
  end;
end;

end.
