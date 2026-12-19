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
  NTFS nodes made from MFT records, and reparse points.

  A node's kind: a record with an $I30 index is a directory; a reparse
  point whose tag is a link (symbolic links, junctions and mount points,
  WSL's symbolic links) is a symbolic link; another reparse point on a
  file (deduplicated, cloud or WOF-compressed files, whose data lies
  elsewhere) is of its own kind (NodeKindOther). Times come from
  $STANDARD_INFORMATION (to 100 ns), the read-only attribute maps onto
  the permissions as on FAT (FileSystem.OwnerMapping).

  Link targets: a relative Windows link keeps its path with '/' for
  '\'; an absolute one ("\??\C:\dir\file", "\??\Volume<GUID>\dir") is
  taken to point into the same volume and becomes "/dir/file", which
  the VFS resolves from the volume's root (as ntfs-3g does without its
  drive letter folders).
}
unit FileSystem.Ntfs.Nodes;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types,
  FileSystem.Ntfs.Structures,
  FileSystem.Ntfs.Volume;

const
  { Permission bits as the driver reports them (FileSystem.OwnerMapping
    makes the real ones from the mount options). }
  ModeWritable = $1A4;
  ModeReadOnly = $124;
  ModeDirectory = $1ED;
  ModeLink = $1FF;

{ Makes the node of record RecordNumber (its contents in Buffer).
  StatusNotFound for a record not in use or an extension record. }
function BuildNode(Volume: PVolume; RecordNumber: QWord; Buffer: PByte; out Node: PNtfsNode): TFileSystemStatus;
procedure FreeNode(Node: PNtfsNode);

{ Re-reads the times, attributes and sizes of a node from its record
  (after a change the driver made). }
procedure FillNodeInformation(Node: PNtfsNode; Buffer: PByte);

{ Whether a reparse tag is a link. }
function ReparseTagIsLink(Tag: LongWord): Boolean;

{ The target of a link node as UTF-8. }
function ReadLinkTarget(Node: PNtfsNode; Target: PChar; Capacity: PtrUInt): TFileSystemStatus;

implementation

uses
  Runtime.Memory,
  Runtime.Unicode,
  Memory.KernelHeap,
  FileSystem.Ntfs.RunLists,
  FileSystem.Ntfs.Streams,
  FileSystem.Ntfs.Indexes;

const
  MaximumReparseBytes = 16 * 1024;

function ReparseTagIsLink(Tag: LongWord): Boolean;
begin
  Result := (Tag = ReparseTagSymbolicLink) or (Tag = ReparseTagMountPoint) or (Tag = ReparseTagLinuxSymbolicLink);
end;

procedure FreeNode(Node: PNtfsNode);
begin
  if Node = nil then
    Exit;
  ForgetDirectoryIndex(Node);
  FreeStream(Node^.Data);
  FreeKernelMemory(Node^.UnitCache);
  FreeKernelMemory(Node);
end;

{ Names of the file in its record (DOS names, the 8.3 companions, do
  not count). }
function CountNames(Buffer: PByte): LongWord;
var
  Attribute: PAttributeHeader;
  Corrupt: Boolean;
  Value: PByte;
  ValueLength: LongWord;
begin
  Result := 0;
  Attribute := FirstAttribute(Buffer, Corrupt);
  while Attribute <> nil do
  begin
    if Attribute^.AttributeType = AttributeFileName then
    begin
      Value := ResidentValue(Attribute, ValueLength);
      if (Value <> nil) and (ValueLength >= FileNameHeaderSize) and
         (PFileNameAttribute(Value)^.NameSpace <> NameSpaceDos) then
        Inc(Result);
    end;
    Attribute := NextAttribute(Buffer, Attribute, Corrupt);
  end;
end;

procedure SetTime(Time: QWord; out Seconds: Int64; out Nanoseconds: LongWord);
begin
  NtfsTimeToUnix(Time, Seconds, Nanoseconds);
end;

procedure FillNodeInformation(Node: PNtfsNode; Buffer: PByte);
var
  Information: ^TNodeInformation;
  Attribute: PAttributeHeader;
  Value: PByte;
  ValueLength: LongWord;
  Standard: PStandardInformation;
  Names: LongWord;
begin
  Information := @Node^.Common.Information;
  Attribute := FindRecordAttribute(Buffer, AttributeStandardInformation, nil, 0);
  Value := nil;
  if Attribute <> nil then
    Value := ResidentValue(Attribute, ValueLength);
  if (Value <> nil) and (ValueLength >= ShortStandardInformationSize) then
  begin
    Standard := PStandardInformation(Value);
    Node^.FileAttributes := Standard^.FileAttributes;
    SetTime(Standard^.ModificationTime, Information^.ModificationTime, Information^.ModificationNanoseconds);
    SetTime(Standard^.AccessTime, Information^.AccessTime, Information^.AccessNanoseconds);
    SetTime(Standard^.RecordChangeTime, Information^.ChangeTime, Information^.ChangeNanoseconds);
    SetTime(Standard^.CreationTime, Information^.BirthTime, Information^.BirthNanoseconds);
  end;
  Names := CountNames(Buffer);
  if Names = 0 then
    Names := PFileRecordHeader(Buffer)^.LinkCount;
  if Names = 0 then
    Names := 1;
  Information^.LinkCount := Names;
  if Node^.IsDirectory then
    Information^.LinkCount := 1;
  if Node^.HasData then
  begin
    Information^.SizeInBytes := Node^.Data.DataSize;
    if (Node^.Data.Flags and (AttributeFlagCompressionMask or AttributeFlagSparse)) <> 0 then
      Information^.AllocatedBytes := Node^.Data.CompressedSize
    else
      Information^.AllocatedBytes := Node^.Data.AllocatedSize;
  end;
  case Information^.Kind of
    NodeKindDirectory: Information^.Mode := ModeDirectory;
    NodeKindSymbolicLink: Information^.Mode := ModeLink;
  else
    if (Node^.FileAttributes and FileAttributeReadOnly) <> 0 then
      Information^.Mode := ModeReadOnly
    else
      Information^.Mode := ModeWritable;
  end;
end;

{ The reparse point of a record: its tag (0 without one). }
function ReadReparseTag(Volume: PVolume; RecordNumber: QWord; Buffer: PByte; out Tag: LongWord): TFileSystemStatus;
var
  Stream: TNtfsStream;
  Header: TReparseHeader;
begin
  Tag := 0;
  Result := LoadStream(Volume, RecordNumber, Buffer, AttributeReparsePoint, nil, 0, Stream);
  if Result = StatusNotFound then
    Exit(StatusSuccess);
  if Result <> StatusSuccess then
    Exit;
  if Stream.DataSize < SizeOf(TReparseHeader) then
    Result := StatusCorrupted
  else
    Result := ReadStreamSimply(Volume, Stream, 0, SizeOf(Header), @Header);
  if Result = StatusSuccess then
    Tag := Header.ReparseTag;
  FreeStream(Stream);
end;

function BuildNode(Volume: PVolume; RecordNumber: QWord; Buffer: PByte; out Node: PNtfsNode): TFileSystemStatus;
var
  Header: PFileRecordHeader;
  IsDirectory: Boolean;
  Tag: LongWord;
begin
  Node := nil;
  Header := PFileRecordHeader(Buffer);
  if ((Header^.Flags and RecordFlagInUse) = 0) or (ReferenceRecord(Header^.BaseRecord) <> 0) then
    Exit(StatusNotFound);
  if FindRecordAttribute(Buffer, AttributeStandardInformation, nil, 0) = nil then
    Exit(StatusCorrupted);
  IsDirectory := (Header^.Flags and RecordFlagDirectory) <> 0;
  Tag := 0;
  Result := ReadReparseTag(Volume, RecordNumber, Buffer, Tag);
  if Result <> StatusSuccess then
    Exit;

  Node := PNtfsNode(AllocateZeroedKernelMemory(SizeOf(TNtfsNode)));
  if Node = nil then
    Exit(StatusOutOfMemory);
  Node^.Common.Volume := Volume;
  Node^.Common.Information.NodeNumber := RecordNumber;
  Node^.RecordNumber := RecordNumber;
  Node^.SequenceNumber := Header^.SequenceNumber;
  Node^.IsDirectory := IsDirectory;
  Node^.ReparseTag := Tag;
  Node^.UnitCacheVcn := -1;
  InitializeStream(Node^.Data, AttributeData, nil, 0);

  if ReparseTagIsLink(Tag) then
    Node^.Common.Information.Kind := NodeKindSymbolicLink
  else if IsDirectory then
    Node^.Common.Information.Kind := NodeKindDirectory
  else if Tag <> 0 then
    Node^.Common.Information.Kind := NodeKindOther
  else
    Node^.Common.Information.Kind := NodeKindFile;

  if not IsDirectory then
  begin
    Result := LoadStream(Volume, RecordNumber, Buffer, AttributeData, nil, 0, Node^.Data);
    if Result = StatusSuccess then
      Node^.HasData := True
    else if Result = StatusNotFound then
    begin
      InitializeStream(Node^.Data, AttributeData, nil, 0);
      Result := StatusSuccess;
    end;
    if Result <> StatusSuccess then
    begin
      FreeNode(Node);
      Node := nil;
      Exit;
    end;
  end;
  FillNodeInformation(Node, Buffer);
  Result := StatusSuccess;
end;

{ --- Link targets ---------------------------------------------------- }

{ Appends UTF-16 path text as UTF-8 with '/' for '\'. }
procedure AppendPath(var Builder: TUtf8Builder; Units: PWord; UnitCount: LongWord);
var
  Index: LongWord;
  Start: LongWord;
  Slash: Word;
begin
  Slash := Ord('/');
  Start := 0;
  Index := 0;
  while Index < UnitCount do
  begin
    if Units[Index] = Ord('\') then
    begin
      if Index > Start then
        AppendUtf16(Builder, @Units[Start], Index - Start);
      AppendUtf16(Builder, @Slash, 1);
      Start := Index + 1;
    end;
    Inc(Index);
  end;
  if UnitCount > Start then
    AppendUtf16(Builder, @Units[Start], UnitCount - Start);
end;

function UnitsStartWith(Units: PWord; UnitCount: LongWord; Prefix: PChar): Boolean;
var
  Index: LongWord;
begin
  Index := 0;
  while Prefix[Index] <> #0 do
  begin
    if (Index >= UnitCount) or (Units[Index] <> Ord(Prefix[Index])) then
      Exit(False);
    Inc(Index);
  end;
  Result := True;
end;

{ Drops "\??\C:" or "\??\Volume<GUID>" (and "\\?\" forms) from an
  absolute target, leaving the path within the volume. }
procedure StripVolumePrefix(var Units: PWord; var UnitCount: LongWord);
var
  Index: LongWord;
begin
  if not (UnitsStartWith(Units, UnitCount, '\??\') or UnitsStartWith(Units, UnitCount, '\\?\')) then
    Exit;
  Units := Units + 4;
  UnitCount := UnitCount - 4;
  if (UnitCount >= 2) and (Units[1] = Ord(':')) then
  begin
    Units := Units + 2;
    UnitCount := UnitCount - 2;
  end
  else if UnitsStartWith(Units, UnitCount, 'Volume{') then
  begin
    Index := 0;
    while (Index < UnitCount) and (Units[Index] <> Ord('}')) do
      Inc(Index);
    if Index < UnitCount then
      Inc(Index);
    Units := Units + Index;
    UnitCount := UnitCount - Index;
  end;
end;

function DecodeWindowsLink(Data: PByte; DataLength: LongWord; HasFlags: Boolean;
  var Builder: TUtf8Builder): TFileSystemStatus;
var
  Link: PLinkReparseData;
  PathStart: LongWord;
  Flags: LongWord;
  Units: PWord;
  UnitCount: LongWord;
begin
  if DataLength < SizeOf(TLinkReparseData) + 4 then
    Exit(StatusCorrupted);
  Link := PLinkReparseData(Data);
  PathStart := SizeOf(TLinkReparseData);
  Flags := 0;
  if HasFlags then
  begin
    Flags := PLongWord(Data + SizeOf(TLinkReparseData))^;
    PathStart := PathStart + 4;
  end;
  { The substitute name is what the system follows. }
  if (QWord(PathStart) + Link^.SubstituteNameOffset + Link^.SubstituteNameLength > DataLength) or
     ((Link^.SubstituteNameLength and 1) <> 0) or (Link^.SubstituteNameLength = 0) then
    Exit(StatusCorrupted);
  Units := PWord(Data + PathStart + Link^.SubstituteNameOffset);
  UnitCount := Link^.SubstituteNameLength div 2;
  if (Flags and SymbolicLinkFlagRelative) = 0 then
  begin
    StripVolumePrefix(Units, UnitCount);
    if (UnitCount = 0) or (Units[0] <> Ord('\')) then
      AppendAsciiText(Builder, '/');
  end;
  AppendPath(Builder, Units, UnitCount);
  Result := StatusSuccess;
end;

function ReadLinkTarget(Node: PNtfsNode; Target: PChar; Capacity: PtrUInt): TFileSystemStatus;
var
  Volume: PVolume;
  Buffer: PByte;
  Stream: TNtfsStream;
  Data: PByte;
  Header: PReparseHeader;
  Builder: TUtf8Builder;
  DataLength: LongWord;
  Index: LongWord;
begin
  if not ReparseTagIsLink(Node^.ReparseTag) then
    Exit(StatusInvalidPath);
  Volume := Node^.Common.Volume;
  Buffer := AllocateRecordBuffer(Volume);
  if Buffer = nil then
    Exit(StatusOutOfMemory);
  Data := nil;
  Result := ReadMftRecord(Volume, Node^.RecordNumber, Buffer);
  if Result = StatusSuccess then
    Result := LoadStream(Volume, Node^.RecordNumber, Buffer, AttributeReparsePoint, nil, 0, Stream);
  FreeKernelMemory(Buffer);
  if Result <> StatusSuccess then
    Exit;
  if (Stream.DataSize < SizeOf(TReparseHeader)) or (Stream.DataSize > MaximumReparseBytes) then
    Result := StatusCorrupted
  else
  begin
    Data := PByte(AllocateKernelMemory(Stream.DataSize));
    if Data = nil then
      Result := StatusOutOfMemory
    else
      Result := ReadStreamSimply(Volume, Stream, 0, Stream.DataSize, Data);
  end;
  DataLength := LongWord(Stream.DataSize);
  FreeStream(Stream);
  if Result = StatusSuccess then
  begin
    Header := PReparseHeader(Data);
    if SizeOf(TReparseHeader) + LongWord(Header^.ReparseDataLength) > DataLength then
      Result := StatusCorrupted
    else
    begin
      DataLength := Header^.ReparseDataLength;
      BeginUtf8(Builder, Target, Capacity);
      case Header^.ReparseTag of
        ReparseTagSymbolicLink:
          Result := DecodeWindowsLink(Data + SizeOf(TReparseHeader), DataLength, True, Builder);
        ReparseTagMountPoint:
          Result := DecodeWindowsLink(Data + SizeOf(TReparseHeader), DataLength, False, Builder);
        ReparseTagLinuxSymbolicLink:
          begin
            { A version (2), then the target in UTF-8. }
            if DataLength <= 4 then
              Result := StatusCorrupted
            else
            begin
              Index := 4;
              while (Index < DataLength) and (Builder.Length + 1 < Builder.Capacity) do
              begin
                Target[Builder.Length] := Char(Data[SizeOf(TReparseHeader) + Index]);
                Inc(Builder.Length);
                Inc(Index);
              end;
              Target[Builder.Length] := #0;
              if Index < DataLength then
                Builder.Overflowed := True;
            end;
          end;
      else
        Result := StatusCorrupted;
      end;
      if (Result = StatusSuccess) and Builder.Overflowed then
        Result := StatusNameTooLong;
    end;
  end;
  FreeKernelMemory(Data);
end;

end.
