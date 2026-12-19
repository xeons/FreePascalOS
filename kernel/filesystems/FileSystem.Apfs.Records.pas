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
  An APFS volume's file-system records: inodes, directory entries,
  extended attributes and file extents, and the nodes made from them.

  Records sort by object id, then record type, then (directory entries)
  the name's hash and the name, (extended attributes) the name, or
  (extents) the offset in the file. A name is looked up by its hash and
  compared normalized (and case-folded on case-insensitive volumes);
  volumes keeping names without hashes (normalization-sensitive ones)
  are searched name by name.

  A file's data is a stream of extents (its inode's private id); a hole
  is an extent at block zero, or no extent at all. Clones share blocks,
  which reading need not know. Extended attributes hold their value in
  the record or in a stream of their own: symbolic links keep their
  target in one, files the Mac compressed their decmpfs header and
  resource fork (FileSystem.Decmpfs).
}
unit FileSystem.Apfs.Records;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types,
  FileSystem.Decmpfs,
  FileSystem.Apfs.Structures,
  FileSystem.Apfs.Trees;

const
  MaximumAttributeValue = 4 * 1024 * 1024;
  MaximumApfsNameBytes = 255;

type
  TApfsVolume = record
    BlockSize: LongWord;
    BlockCount: QWord;
    Transaction: QWord;
    { The volume's file-system tree (virtual nodes through its object
      map) and, for sealed volumes, its file extent tree. }
    FileTree: TApfsTree;
    ExtentTree: TApfsTree;
    Sealed: Boolean;
    CaseInsensitive: Boolean;
    { Directory entries keyed by name hash. }
    HashedNames: Boolean;
    FreeBytes: QWord;
  end;
  PApfsVolume = ^TApfsVolume;

  TApfsNode = record
    Common: TNode;
    InodeId: QWord;
    { The data stream's id (the inode's private id) and size. }
    StreamId: QWord;
    StreamSize: QWord;
    IsCompressed: Boolean;
    CompressionUnsupported: Boolean;
    Compression: TCompressionState;
    ResourceStreamId: QWord;
    ResourceSize: QWord;
  end;
  PApfsNode = ^TApfsNode;

function ApfsDataOf(Volume: PVolume): PApfsVolume; inline;

{ Builds the node of inode Id. }
function LoadNode(Volume: PVolume; Id: QWord; out Node: PApfsNode): TFileSystemStatus;
procedure FreeNode(Node: PApfsNode);

{ The inode a name in directory DirectoryId names. }
function FindName(Volume: PVolume; DirectoryId: QWord; Name: PChar; out Id: QWord): TFileSystemStatus;

{ The next entry of directory DirectoryId (Cursor.Extra: the last
  name's hash and how many of that hash were listed). }
function NextEntry(Volume: PVolume; DirectoryId: QWord; var Cursor: TDirectoryCursor;
  out Entry: TDirectoryEntry): TFileSystemStatus;

{ Reads Length bytes at Offset of stream StreamId (Size bytes long);
  holes and the part past the last extent read as zeros. }
function ReadStream(Volume: PVolume; StreamId: QWord; Size: QWord; Offset: QWord; Buffer: PByte;
  Length: QWord): TFileSystemStatus;

{ Reads a compressed file's resource fork (a TResourceReader; Context:
  the node). }
function ReadResourceFork(Context: Pointer; Offset: QWord; Length: QWord; Buffer: PByte): TFileSystemStatus;

{ A symbolic link's target. }
function ReadLinkTarget(Node: PApfsNode; Target: PChar; Capacity: PtrUInt): TFileSystemStatus;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Runtime.Time,
  Runtime.AppleUnicode,
  Memory.KernelHeap;

type
  PNodeInformation = ^TNodeInformation;

const
  NanosecondsPerSecond = 1000000000;
  DecmpfsName = 'com.apple.decmpfs';
  ResourceForkName = 'com.apple.ResourceFork';

function ApfsDataOf(Volume: PVolume): PApfsVolume; inline;
begin
  Result := PApfsVolume(Volume^.DriverData);
end;

{ --- Keys ------------------------------------------------------------------ }

type
  { What a search looks for: an object's records of a type, from
    Secondary (a hash or an offset) and Name (when given). }
  TRecordTarget = record
    ObjectId: QWord;
    Kind: LongWord;
    Secondary: QWord;
    Name: PByte;
    NameLength: LongWord;
    HashedNames: Boolean;
  end;
  PRecordTarget = ^TRecordTarget;

function CompareNumbers(First, Second: QWord): Integer; inline;
begin
  if First = Second then
    Result := 0
  else if First < Second then
    Result := -1
  else
    Result := 1;
end;

{ Orders two names as strcmp does (a missing name first). }
function CompareNames(First: PByte; FirstLength: LongWord; Second: PByte; SecondLength: LongWord): Integer;
var
  Index: LongWord;
begin
  Index := 0;
  while (Index < FirstLength) and (Index < SecondLength) do
  begin
    if First[Index] <> Second[Index] then
      Exit(CompareNumbers(First[Index], Second[Index]));
    Inc(Index);
  end;
  Result := CompareNumbers(FirstLength, SecondLength);
end;

{ The parts of a record's key past its header: the secondary value and
  the name (without its terminating zero). False if malformed. }
function SplitKey(Key: PByte; KeyLength: LongWord; HashedNames: Boolean; out Secondary: QWord; out Name: PByte;
  out NameLength: LongWord): Boolean;
var
  Kind: LongWord;
  Stored: LongWord;
begin
  Result := False;
  Secondary := 0;
  Name := nil;
  NameLength := 0;
  Kind := RecordType(Key);
  case Kind of
    RecordTypeDirectoryEntry:
      if HashedNames then
      begin
        if KeyLength < 13 then
          Exit;
        Stored := PLongWord(Key + 8)^;
        Secondary := Stored shr DirectoryEntryHashShift;
        Name := Key + 12;
        NameLength := Stored and DirectoryEntryLengthMask;
        if (NameLength = 0) or (12 + NameLength > KeyLength) then
          Exit;
        Dec(NameLength);
      end
      else
      begin
        if KeyLength < 11 then
          Exit;
        Name := Key + 10;
        NameLength := PWord(Key + 8)^;
        if (NameLength = 0) or (10 + NameLength > KeyLength) then
          Exit;
        Dec(NameLength);
      end;
    RecordTypeExtendedAttribute:
      begin
        if KeyLength < 11 then
          Exit;
        Name := Key + 10;
        NameLength := PWord(Key + 8)^;
        if (NameLength = 0) or (10 + NameLength > KeyLength) then
          Exit;
        Dec(NameLength);
      end;
    RecordTypeFileExtent, RecordTypeSiblingLink:
      begin
        if KeyLength < 16 then
          Exit;
        Secondary := PQWord(Key + 8)^;
      end;
  end;
  Result := True;
end;

function CompareRecordKey(Context: Pointer; Key: PByte; KeyLength: LongWord): Integer;
var
  Target: PRecordTarget;
  Secondary: QWord;
  Name: PByte;
  NameLength: LongWord;
begin
  Target := PRecordTarget(Context);
  Result := CompareNumbers(RecordObjectId(Key), Target^.ObjectId);
  if Result <> 0 then
    Exit;
  Result := CompareNumbers(RecordType(Key), Target^.Kind);
  if Result <> 0 then
    Exit;
  { A malformed key sorts first: it is reported when read. }
  if not SplitKey(Key, KeyLength, Target^.HashedNames, Secondary, Name, NameLength) then
    Exit(-1);
  Result := CompareNumbers(Secondary, Target^.Secondary);
  if (Result <> 0) or (Target^.Name = nil) then
    Exit;
  Result := CompareNames(Name, NameLength, Target^.Name, Target^.NameLength);
end;

procedure SetTarget(Apfs: PApfsVolume; out Target: TRecordTarget; ObjectId: QWord; Kind: LongWord;
  Secondary: QWord; Name: PByte; NameLength: LongWord);
begin
  Target.ObjectId := ObjectId;
  Target.Kind := Kind;
  Target.Secondary := Secondary;
  Target.Name := Name;
  Target.NameLength := NameLength;
  Target.HashedNames := Apfs^.HashedNames;
end;

{ Puts Cursor on the first record not before Target. }
function SeekRecord(Volume: PVolume; constref Target: TRecordTarget; var Cursor: TTreeCursor): TFileSystemStatus;
var
  Apfs: PApfsVolume;
begin
  Apfs := ApfsDataOf(Volume);
  Result := SearchTree(Volume, Apfs^.BlockSize, Apfs^.FileTree, @CompareRecordKey, @Target, SearchFirstNotBefore,
    Cursor);
end;

function CurrentRecord(Volume: PVolume; constref Cursor: TTreeCursor; out Key: PByte; out KeyLength: LongWord;
  out Value: PByte; out ValueLength: LongWord): Boolean;
var
  Apfs: PApfsVolume;
begin
  Apfs := ApfsDataOf(Volume);
  Result := CursorRecord(Apfs^.BlockSize, Apfs^.FileTree, Cursor, Key, KeyLength, Value, ValueLength);
end;

{ Copies the value of the record ObjectId/Kind (Name) into Value
  (Capacity bytes; Length: its size). StatusNotFound if there is none. }
function FindRecord(Volume: PVolume; ObjectId: QWord; Kind: LongWord; Name: PChar; Value: PByte;
  Capacity: LongWord; out Length: LongWord): TFileSystemStatus;
var
  Apfs: PApfsVolume;
  Target: TRecordTarget;
  Cursor: TTreeCursor;
  Key, Data: PByte;
  KeyLength, DataLength: LongWord;
  Secondary: QWord;
  FoundName: PByte;
  FoundLength: LongWord;
begin
  Apfs := ApfsDataOf(Volume);
  Length := 0;
  if Name <> nil then
    SetTarget(Apfs, Target, ObjectId, Kind, 0, PByte(Name), TextLength(Name))
  else
    SetTarget(Apfs, Target, ObjectId, Kind, 0, nil, 0);
  InitializeCursor(Cursor);
  Result := SeekRecord(Volume, Target, Cursor);
  if Result = StatusSuccess then
  begin
    if not CurrentRecord(Volume, Cursor, Key, KeyLength, Data, DataLength) then
      Result := StatusCorrupted
    else if (RecordObjectId(Key) <> ObjectId) or (RecordType(Key) <> Kind) then
      Result := StatusNotFound
    else if Name <> nil then
    begin
      if not SplitKey(Key, KeyLength, Apfs^.HashedNames, Secondary, FoundName, FoundLength) then
        Result := StatusCorrupted
      else if CompareNames(FoundName, FoundLength, Target.Name, Target.NameLength) <> 0 then
        Result := StatusNotFound;
    end;
  end;
  if Result = StatusSuccess then
  begin
    if DataLength > Capacity then
      DataLength := Capacity;
    CopyMemory(Value, Data, DataLength);
    Length := DataLength;
  end;
  FreeCursor(Cursor);
end;

{ --- Streams ------------------------------------------------------------------ }

type
  TExtentTarget = record
    StreamId: QWord;
    Offset: QWord;
  end;
  PExtentTarget = ^TExtentTarget;

function CompareSealedExtent(Context: Pointer; Key: PByte; KeyLength: LongWord): Integer;
var
  Target: PExtentTarget;
begin
  Target := PExtentTarget(Context);
  Result := CompareNumbers(PFileExtentTreeKey(Key)^.PrivateId, Target^.StreamId);
  if Result = 0 then
    Result := CompareNumbers(PFileExtentTreeKey(Key)^.LogicalAddress, Target^.Offset);
end;

{ The extent of StreamId holding byte Offset: where it starts in the
  file, how long it is and its first block (0: a hole). StatusNotFound
  past the last extent. }
function FindExtent(Volume: PVolume; StreamId: QWord; Offset: QWord; out Start: QWord; out Length: QWord;
  out Block: QWord): TFileSystemStatus;
var
  Apfs: PApfsVolume;
  Target: TRecordTarget;
  SealedTarget: TExtentTarget;
  Cursor: TTreeCursor;
  Key, Value: PByte;
  KeyLength, ValueLength: LongWord;
begin
  Apfs := ApfsDataOf(Volume);
  Start := 0;
  Length := 0;
  Block := 0;
  InitializeCursor(Cursor);
  if Apfs^.Sealed then
  begin
    SealedTarget.StreamId := StreamId;
    SealedTarget.Offset := Offset;
    Result := SearchTree(Volume, Apfs^.BlockSize, Apfs^.ExtentTree, @CompareSealedExtent, @SealedTarget,
      SearchLastNotAfter, Cursor);
    if (Result = StatusSuccess) and (not CursorRecord(Apfs^.BlockSize, Apfs^.ExtentTree, Cursor, Key, KeyLength,
      Value, ValueLength) or (ValueLength < SizeOf(TFileExtentTreeValue))) then
      Result := StatusCorrupted;
    if (Result = StatusSuccess) and (PFileExtentTreeKey(Key)^.PrivateId <> StreamId) then
      Result := StatusNotFound;
    if Result = StatusSuccess then
    begin
      Start := PFileExtentTreeKey(Key)^.LogicalAddress;
      Length := PFileExtentTreeValue(Value)^.LengthAndFlags and FileExtentLengthMask;
      Block := PFileExtentTreeValue(Value)^.PhysicalBlock;
    end;
  end
  else
  begin
    SetTarget(Apfs, Target, StreamId, RecordTypeFileExtent, Offset, nil, 0);
    Result := SearchTree(Volume, Apfs^.BlockSize, Apfs^.FileTree, @CompareRecordKey, @Target, SearchLastNotAfter,
      Cursor);
    if (Result = StatusSuccess) and (not CurrentRecord(Volume, Cursor, Key, KeyLength, Value, ValueLength) or
       (KeyLength < 16)) then
      Result := StatusCorrupted;
    if (Result = StatusSuccess) and ((RecordObjectId(Key) <> StreamId) or
       (RecordType(Key) <> RecordTypeFileExtent)) then
      Result := StatusNotFound;
    if (Result = StatusSuccess) and (ValueLength < SizeOf(TFileExtentValue)) then
      Result := StatusCorrupted;
    if Result = StatusSuccess then
    begin
      Start := PQWord(Key + 8)^;
      Length := PFileExtentValue(Value)^.LengthAndFlags and FileExtentLengthMask;
      Block := PFileExtentValue(Value)^.PhysicalBlock;
    end;
  end;
  FreeCursor(Cursor);
  if (Result = StatusSuccess) and ((Offset >= Start + Length) or (Start + Length < Start)) then
    Result := StatusNotFound;
  if (Result = StatusSuccess) and (Block <> 0) and
     ((Block >= Apfs^.BlockCount) or ((Length + Apfs^.BlockSize - 1) div Apfs^.BlockSize > Apfs^.BlockCount - Block)) then
    Result := StatusCorrupted;
end;

function ReadStream(Volume: PVolume; StreamId: QWord; Size: QWord; Offset: QWord; Buffer: PByte;
  Length: QWord): TFileSystemStatus;
var
  Apfs: PApfsVolume;
  Start, ExtentLength, Block, Within, Piece: QWord;
begin
  Apfs := ApfsDataOf(Volume);
  if (Offset > Size) or (Length > Size - Offset) then
    Exit(StatusCorrupted);
  while Length > 0 do
  begin
    Result := FindExtent(Volume, StreamId, Offset, Start, ExtentLength, Block);
    if Result = StatusNotFound then
    begin
      { Past the last extent: zeros to the end. }
      ZeroMemory(Buffer, Length);
      Exit(StatusSuccess);
    end;
    if Result <> StatusSuccess then
      Exit;
    Within := Offset - Start;
    Piece := ExtentLength - Within;
    if Piece > Length then
      Piece := Length;
    if Block = 0 then
      ZeroMemory(Buffer, Piece)
    else if not VolumeRead(Volume, Block * Apfs^.BlockSize + Within, Piece, Buffer) then
      Exit(StatusIoError);
    Inc(Offset, Piece);
    Inc(Buffer, Piece);
    Dec(Length, Piece);
  end;
  Result := StatusSuccess;
end;

{ --- Extended attributes ------------------------------------------------------- }

{ The value of attribute Name of inode Id, read whole into a new
  buffer (FreeKernelMemory it). }
function ReadAttribute(Volume: PVolume; Id: QWord; Name: PChar; out Value: PByte;
  out ValueLength: LongWord): TFileSystemStatus;
var
  Raw: array[0..SizeOf(TAttributeValueHeader) + SizeOf(TAttributeStream) - 1] of Byte;
  Record_: PByte;
  RecordLength: LongWord;
  Header: PAttributeValueHeader;
  Stream: PAttributeStream;
begin
  Value := nil;
  ValueLength := 0;
  Record_ := PByte(AllocateKernelMemory(4096));
  if Record_ = nil then
    Exit(StatusOutOfMemory);
  Result := FindRecord(Volume, Id, RecordTypeExtendedAttribute, Name, Record_, 4096, RecordLength);
  if Result = StatusSuccess then
  begin
    Header := PAttributeValueHeader(Record_);
    if (RecordLength < SizeOf(TAttributeValueHeader)) or
       (SizeOf(TAttributeValueHeader) + LongWord(Header^.DataLength) > RecordLength) then
      Result := StatusCorrupted
    else if (Header^.Flags and AttributeDataEmbedded) <> 0 then
    begin
      ValueLength := Header^.DataLength;
      Value := PByte(AllocateKernelMemory(ValueLength + 1));
      if Value = nil then
        Result := StatusOutOfMemory
      else
        CopyMemory(Value, Record_ + SizeOf(TAttributeValueHeader), ValueLength);
    end
    else if ((Header^.Flags and AttributeDataStream) <> 0) and (Header^.DataLength >= SizeOf(TAttributeStream)) then
    begin
      CopyMemory(@Raw[0], Record_, SizeOf(Raw));
      Stream := PAttributeStream(@Raw[SizeOf(TAttributeValueHeader)]);
      if Stream^.Stream.Size > MaximumAttributeValue then
        Result := StatusUnsupported
      else
      begin
        ValueLength := Stream^.Stream.Size;
        Value := PByte(AllocateKernelMemory(ValueLength + 1));
        if Value = nil then
          Result := StatusOutOfMemory
        else
          Result := ReadStream(Volume, Stream^.StreamId, ValueLength, 0, Value, ValueLength);
      end;
    end
    else
      Result := StatusCorrupted;
  end;
  FreeKernelMemory(Record_);
  if (Result <> StatusSuccess) and (Value <> nil) then
  begin
    FreeKernelMemory(Value);
    Value := nil;
  end;
end;

{ The stream (id and size) of attribute Name of inode Id. }
function FindAttributeStream(Volume: PVolume; Id: QWord; Name: PChar; out StreamId: QWord;
  out Size: QWord): TFileSystemStatus;
var
  Raw: array[0..SizeOf(TAttributeValueHeader) + SizeOf(TAttributeStream) - 1] of Byte;
  RecordLength: LongWord;
  Header: PAttributeValueHeader;
  Stream: PAttributeStream;
begin
  StreamId := 0;
  Size := 0;
  Result := FindRecord(Volume, Id, RecordTypeExtendedAttribute, Name, @Raw[0], SizeOf(Raw), RecordLength);
  if Result <> StatusSuccess then
    Exit;
  Header := PAttributeValueHeader(@Raw[0]);
  if ((Header^.Flags and AttributeDataStream) = 0) or (RecordLength < SizeOf(Raw)) then
    Exit(StatusCorrupted);
  Stream := PAttributeStream(@Raw[SizeOf(TAttributeValueHeader)]);
  StreamId := Stream^.StreamId;
  Size := Stream^.Stream.Size;
end;

{ --- Nodes --------------------------------------------------------------------- }

procedure SetTime(Value: QWord; out Seconds: TUnixTime; out Nanoseconds: LongWord);
begin
  Seconds := TUnixTime(Value div NanosecondsPerSecond);
  Nanoseconds := LongWord(Value mod NanosecondsPerSecond);
end;

{ The data stream extended field of an inode value (the fields after
  its fixed part, each padded to eight bytes). }
function FindDataStream(Value: PByte; Length: LongWord; out Stream: TDataStream): Boolean;
var
  Count, Used: Word;
  Index: LongInt;
  Descriptor: PByte;
  DataOffset: LongWord;
  FieldSize: LongWord;
begin
  Result := False;
  ZeroMemory(@Stream, SizeOf(Stream));
  if Length < InodeFixedSize + 4 then
    Exit;
  Count := PWord(Value + InodeFixedSize)^;
  Used := PWord(Value + InodeFixedSize + 2)^;
  Descriptor := Value + InodeFixedSize + 4;
  DataOffset := InodeFixedSize + 4 + 4 * LongWord(Count);
  if DataOffset + Used > Length then
    Exit;
  for Index := 0 to LongInt(Count) - 1 do
  begin
    FieldSize := PWord(Descriptor + 4 * Index + 2)^;
    if DataOffset + FieldSize > Length then
      Exit;
    if (Descriptor[4 * Index] = ExtendedFieldDataStream) and (FieldSize >= SizeOf(TDataStream)) then
    begin
      CopyMemory(@Stream, Value + DataOffset, SizeOf(TDataStream));
      Exit(True);
    end;
    Inc(DataOffset, (FieldSize + 7) and not LongWord(7));
  end;
end;

procedure FillInformation(Node: PApfsNode; Inode: PInodeValue);
var
  Information: PNodeInformation;
begin
  Information := @Node^.Common.Information;
  case Inode^.Mode and ModeTypeMask of
    ModeDirectory: Information^.Kind := NodeKindDirectory;
    ModeRegular: Information^.Kind := NodeKindFile;
    ModeLink: Information^.Kind := NodeKindSymbolicLink;
    ModeFifo: Information^.Kind := NodeKindFifo;
    ModeSocket: Information^.Kind := NodeKindSocket;
  else
    Information^.Kind := NodeKindOther;
  end;
  Information^.NodeNumber := Node^.InodeId;
  Information^.Mode := Inode^.Mode and $FFF;
  Information^.OwnerId := Inode^.Owner;
  Information^.GroupId := Inode^.Group;
  if Information^.Kind = NodeKindDirectory then
    Information^.LinkCount := 2
  else if Inode^.ChildrenOrLinks > 0 then
    Information^.LinkCount := Inode^.ChildrenOrLinks
  else
    Information^.LinkCount := 1;
  SetTime(Inode^.ModificationTime, Information^.ModificationTime, Information^.ModificationNanoseconds);
  SetTime(Inode^.AccessTime, Information^.AccessTime, Information^.AccessNanoseconds);
  SetTime(Inode^.ChangeTime, Information^.ChangeTime, Information^.ChangeNanoseconds);
  SetTime(Inode^.CreateTime, Information^.BirthTime, Information^.BirthNanoseconds);
end;

function ReadResourceFork(Context: Pointer; Offset: QWord; Length: QWord; Buffer: PByte): TFileSystemStatus;
var
  Node: PApfsNode;
begin
  Node := PApfsNode(Context);
  if (Offset > Node^.ResourceSize) or (Length > Node^.ResourceSize - Offset) then
    Exit(StatusCorrupted);
  Result := ReadStream(Node^.Common.Volume, Node^.ResourceStreamId, Node^.ResourceSize, Offset, Buffer, Length);
end;

{ Sets up reading a compressed file; one compressed a way this driver
  does not know is listed (its size zero) but not read. }
procedure PrepareCompression(Volume: PVolume; Node: PApfsNode);
var
  Value: PByte;
  ValueLength: LongWord;
  Status: TFileSystemStatus;
begin
  Node^.IsCompressed := True;
  Status := ReadAttribute(Volume, Node^.InodeId, DecmpfsName, Value, ValueLength);
  if Status = StatusSuccess then
  begin
    Status := ParseDecmpfs(Value, ValueLength, Node^.Compression);
    FreeKernelMemory(Value);
  end;
  if (Status = StatusSuccess) and Node^.Compression.UsesResourceFork then
  begin
    Status := FindAttributeStream(Volume, Node^.InodeId, ResourceForkName, Node^.ResourceStreamId,
      Node^.ResourceSize);
    if Status = StatusSuccess then
      Status := LoadChunkTable(Node^.Compression, Node^.ResourceSize, @ReadResourceFork, Node);
  end;
  if Status <> StatusSuccess then
  begin
    FreeCompressionState(Node^.Compression);
    Node^.CompressionUnsupported := True;
    Node^.Common.Information.SizeInBytes := 0;
    Exit;
  end;
  Node^.Common.Information.SizeInBytes := Node^.Compression.UncompressedSize;
end;

function LoadNode(Volume: PVolume; Id: QWord; out Node: PApfsNode): TFileSystemStatus;
var
  Apfs: PApfsVolume;
  Value: PByte;
  ValueLength: LongWord;
  Inode: PInodeValue;
  Stream: TDataStream;
begin
  Node := nil;
  Apfs := ApfsDataOf(Volume);
  Value := PByte(AllocateKernelMemory(Apfs^.BlockSize));
  if Value = nil then
    Exit(StatusOutOfMemory);
  Result := FindRecord(Volume, Id, RecordTypeInode, nil, Value, Apfs^.BlockSize, ValueLength);
  if Result = StatusNotFound then
    Result := StatusCorrupted;
  if (Result = StatusSuccess) and (ValueLength < InodeFixedSize) then
    Result := StatusCorrupted;
  if Result = StatusSuccess then
  begin
    Node := PApfsNode(AllocateZeroedKernelMemory(SizeOf(TApfsNode)));
    if Node = nil then
      Result := StatusOutOfMemory;
  end;
  if Result = StatusSuccess then
  begin
    Inode := PInodeValue(Value);
    Node^.Common.Volume := Volume;
    Node^.InodeId := Id;
    Node^.StreamId := Inode^.PrivateId;
    FillInformation(Node, Inode);
    if FindDataStream(Value, ValueLength, Stream) then
    begin
      Node^.StreamSize := Stream.Size;
      Node^.Common.Information.AllocatedBytes := Stream.AllocatedSize;
    end;
    Node^.Common.Information.SizeInBytes := Node^.StreamSize;
    if (Node^.Common.Information.Kind = NodeKindFile) and ((Inode^.BsdFlags and CompressedFileFlag) <> 0) then
      PrepareCompression(Volume, Node);
  end;
  FreeKernelMemory(Value);
end;

procedure FreeNode(Node: PApfsNode);
begin
  if Node = nil then
    Exit;
  FreeCompressionState(Node^.Compression);
  FreeKernelMemory(Node);
end;

function ReadLinkTarget(Node: PApfsNode; Target: PChar; Capacity: PtrUInt): TFileSystemStatus;
var
  Value: PByte;
  ValueLength: LongWord;
begin
  if Node^.Common.Information.Kind <> NodeKindSymbolicLink then
    Exit(StatusInvalidPath);
  Result := ReadAttribute(Node^.Common.Volume, Node^.InodeId, SymbolicLinkAttribute, Value, ValueLength);
  if Result = StatusNotFound then
    Result := StatusCorrupted;
  if Result <> StatusSuccess then
    Exit;
  { The target ends with a zero. }
  while (ValueLength > 0) and (Value[ValueLength - 1] = 0) do
    Dec(ValueLength);
  if (ValueLength = 0) or (ValueLength >= Capacity) then
    Result := StatusNameTooLong
  else
  begin
    CopyMemory(Target, Value, ValueLength);
    Target[ValueLength] := #0;
  end;
  FreeKernelMemory(Value);
end;

{ --- Directories ------------------------------------------------------------------ }

function EntryKind(Flags: Word): TNodeKind;
begin
  case Flags and DirectoryEntryTypeMask of
    EntryTypeDirectory: Result := NodeKindDirectory;
    EntryTypeRegular: Result := NodeKindFile;
    EntryTypeLink: Result := NodeKindSymbolicLink;
    EntryTypeFifo: Result := NodeKindFifo;
    EntryTypeSocket: Result := NodeKindSocket;
  else
    Result := NodeKindOther;
  end;
end;

function FindName(Volume: PVolume; DirectoryId: QWord; Name: PChar; out Id: QWord): TFileSystemStatus;
var
  Apfs: PApfsVolume;
  Target: TRecordTarget;
  Cursor: TTreeCursor;
  Key, Value: PByte;
  KeyLength, ValueLength: LongWord;
  Hash, Secondary: QWord;
  Found: PByte;
  FoundLength, NameLength: LongWord;
begin
  Apfs := ApfsDataOf(Volume);
  Id := 0;
  NameLength := TextLength(Name);
  if NameLength = 0 then
    Exit(StatusNotFound);
  if NameLength > MaximumApfsNameBytes then
    Exit(StatusNameTooLong);
  Hash := 0;
  if Apfs^.HashedNames then
    Hash := ApfsNameHash(PByte(Name), NameLength, Apfs^.CaseInsensitive);
  SetTarget(Apfs, Target, DirectoryId, RecordTypeDirectoryEntry, Hash, nil, 0);
  InitializeCursor(Cursor);
  Result := SeekRecord(Volume, Target, Cursor);
  while Result = StatusSuccess do
  begin
    if not CurrentRecord(Volume, Cursor, Key, KeyLength, Value, ValueLength) then
    begin
      Result := StatusCorrupted;
      Break;
    end;
    if (RecordObjectId(Key) <> DirectoryId) or (RecordType(Key) <> RecordTypeDirectoryEntry) then
    begin
      Result := StatusNotFound;
      Break;
    end;
    if not SplitKey(Key, KeyLength, Apfs^.HashedNames, Secondary, Found, FoundLength) or
       (ValueLength < SizeOf(TDirectoryEntryValue)) then
    begin
      Result := StatusCorrupted;
      Break;
    end;
    if Secondary <> Hash then
    begin
      Result := StatusNotFound;
      Break;
    end;
    if (Apfs^.HashedNames and ApfsNamesMatch(Found, FoundLength, PByte(Name), NameLength, Apfs^.CaseInsensitive)) or
       (not Apfs^.HashedNames and (CompareNames(Found, FoundLength, PByte(Name), NameLength) = 0)) then
    begin
      Id := PDirectoryEntryValue(Value)^.FileId;
      Break;
    end;
    Result := NextRecord(Volume, Apfs^.BlockSize, Apfs^.FileTree, Cursor);
    if Result = StatusEndOfDirectory then
      Result := StatusNotFound;
  end;
  FreeCursor(Cursor);
end;

function NextEntry(Volume: PVolume; DirectoryId: QWord; var Cursor: TDirectoryCursor;
  out Entry: TDirectoryEntry): TFileSystemStatus;
var
  Apfs: PApfsVolume;
  Target: TRecordTarget;
  TreeCursor: TTreeCursor;
  Key, Value: PByte;
  KeyLength, ValueLength: LongWord;
  Hash, Secondary: QWord;
  Skip, Seen: QWord;
  Found: PByte;
  FoundLength: LongWord;
begin
  Apfs := ApfsDataOf(Volume);
  ZeroMemory(@Entry, SizeOf(Entry));
  Hash := Cursor.Extra shr 32;
  Skip := Cursor.Extra and $FFFFFFFF;
  SetTarget(Apfs, Target, DirectoryId, RecordTypeDirectoryEntry, Hash, nil, 0);
  InitializeCursor(TreeCursor);
  Result := SeekRecord(Volume, Target, TreeCursor);
  Seen := 0;
  while Result = StatusSuccess do
  begin
    if not CurrentRecord(Volume, TreeCursor, Key, KeyLength, Value, ValueLength) then
    begin
      Result := StatusCorrupted;
      Break;
    end;
    if (RecordObjectId(Key) <> DirectoryId) or (RecordType(Key) <> RecordTypeDirectoryEntry) then
    begin
      Result := StatusEndOfDirectory;
      Break;
    end;
    if not SplitKey(Key, KeyLength, Apfs^.HashedNames, Secondary, Found, FoundLength) or
       (ValueLength < SizeOf(TDirectoryEntryValue)) then
    begin
      Result := StatusCorrupted;
      Break;
    end;
    { The records of the last hash already listed are passed over. }
    if (Secondary = Hash) and (Seen < Skip) then
    begin
      Inc(Seen);
      Result := NextRecord(Volume, Apfs^.BlockSize, Apfs^.FileTree, TreeCursor);
      Continue;
    end;
    if (FoundLength = 0) or (FoundLength >= SizeOf(Entry.Name)) then
    begin
      Result := StatusCorrupted;
      Break;
    end;
    CopyMemory(@Entry.Name[0], Found, FoundLength);
    Entry.Name[FoundLength] := #0;
    Entry.NodeNumber := PDirectoryEntryValue(Value)^.FileId;
    Entry.Kind := EntryKind(PDirectoryEntryValue(Value)^.Flags);
    if Secondary = Hash then
      Cursor.Extra := (Hash shl 32) or (Skip + 1)
    else
      Cursor.Extra := (Secondary shl 32) or 1;
    Inc(Cursor.Position);
    Break;
  end;
  if Result = StatusNotFound then
    Result := StatusEndOfDirectory;
  FreeCursor(TreeCursor);
end;

end.
