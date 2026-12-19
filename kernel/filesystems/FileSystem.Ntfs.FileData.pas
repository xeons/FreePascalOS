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
  Writing file contents and attributes on NTFS, and syncing.

  File data is the unnamed $DATA (FileSystem.Ntfs.StreamWrite does the
  work; compressed, sparse and encrypted files cannot be written yet).
  As on FAT and exFAT the permissions map onto the read-only attribute
  and owners cannot be set. Times keep 100 ns steps.

  Sync writes everything out and marks the volume clean again
  (FileSystem.Ntfs.Journal); the next change marks it dirty first.
}
unit FileSystem.Ntfs.FileData;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types;

function NtfsWriteFile(Node: PNode; Offset: QWord; Buffer: Pointer; ByteCount: QWord;
  out BytesWritten: QWord): TFileSystemStatus;
function NtfsSetFileSize(Node: PNode; NewSize: QWord): TFileSystemStatus;
function NtfsSetAttributes(Node: PNode; const Changes: TAttributeChanges): TFileSystemStatus;
function NtfsSync(Volume: PVolume): TFileSystemStatus;

implementation

uses
  Memory.KernelHeap,
  FileSystem.Ntfs.Structures,
  FileSystem.Ntfs.Volume,
  FileSystem.Ntfs.Streams,
  FileSystem.Ntfs.StreamWrite,
  FileSystem.Ntfs.RecordEdit,
  FileSystem.Ntfs.Journal,
  FileSystem.Ntfs.Metadata;

const
  { Larger files than Windows makes (16 TiB less 64 KiB) are refused. }
  MaximumFileBytes = (QWord(1) shl 44) - 65536;
  AnyWritePermission = $92;

{ A file without $DATA (made by some other system) gets an empty one. }
function EnsureData(Node: PNtfsNode): TFileSystemStatus;
var
  Volume: PVolume;
  Buffer: PByte;
  Attribute: PAttributeHeader;
begin
  if Node^.HasData then
    Exit(StatusSuccess);
  Volume := Node^.Common.Volume;
  Buffer := AllocateRecordBuffer(Volume);
  if Buffer = nil then
    Exit(StatusOutOfMemory);
  Result := ReadMftRecord(Volume, Node^.RecordNumber, Buffer);
  if Result = StatusSuccess then
    Result := InsertResidentAttribute(Buffer, AttributeData, nil, 0, nil, 0, Attribute);
  if Result = StatusSuccess then
    Result := WriteMftRecord(Volume, Node^.RecordNumber, Buffer);
  if Result = StatusSuccess then
  begin
    FreeStream(Node^.Data);
    Result := LoadStream(Volume, Node^.RecordNumber, Buffer, AttributeData, nil, 0, Node^.Data);
    Node^.HasData := Result = StatusSuccess;
  end;
  FreeKernelMemory(Buffer);
end;

function PrepareDataChange(Node: PNode): TFileSystemStatus;
var
  NtfsNode: PNtfsNode;
begin
  NtfsNode := PNtfsNode(Node);
  if Node^.Information.Kind = NodeKindDirectory then
    Exit(StatusIsADirectory);
  if Node^.Information.Kind <> NodeKindFile then
    Exit(StatusUnsupported);
  Result := BeginVolumeChange(Node^.Volume);
  if Result = StatusSuccess then
    Result := EnsureData(NtfsNode);
  if Result = StatusSuccess then
    Result := StreamIsWritable(NtfsNode^.Data);
end;

{ After the data changed: the modification time, and the directory
  entries when the sizes changed. }
function FinishDataChange(Node: PNtfsNode; OldSize, OldAllocated: QWord): TFileSystemStatus;
var
  Change: TMetadataChange;
begin
  Change.Fields := MetadataModification;
  if (Node^.Data.DataSize <> OldSize) or (Node^.Data.AllocatedSize <> OldAllocated) then
    Change.Fields := Change.Fields or MetadataIndexCopies;
  Change.ModificationTime := CurrentNtfsTime;
  Change.AccessTime := 0;
  Change.FileAttributes := 0;
  Result := ChangeMetadata(Node, Change);
end;

function NtfsWriteFile(Node: PNode; Offset: QWord; Buffer: Pointer; ByteCount: QWord;
  out BytesWritten: QWord): TFileSystemStatus;
var
  NtfsNode: PNtfsNode;
  OldSize: QWord;
  OldAllocated: QWord;
begin
  BytesWritten := 0;
  NtfsNode := PNtfsNode(Node);
  if ByteCount = 0 then
    Exit(StatusSuccess);
  if (Offset > MaximumFileBytes) or (ByteCount > MaximumFileBytes - Offset) then
    Exit(StatusNoSpace);
  Result := PrepareDataChange(Node);
  if Result <> StatusSuccess then
    Exit;
  OldSize := NtfsNode^.Data.DataSize;
  OldAllocated := NtfsNode^.Data.AllocatedSize;
  Result := WriteStreamData(Node^.Volume, NtfsNode^.Data, Offset, ByteCount, PByte(Buffer));
  if Result = StatusSuccess then
    BytesWritten := ByteCount;
  if (Result = StatusSuccess) or (NtfsNode^.Data.DataSize <> OldSize) then
    FinishDataChange(NtfsNode, OldSize, OldAllocated);
end;

function NtfsSetFileSize(Node: PNode; NewSize: QWord): TFileSystemStatus;
var
  NtfsNode: PNtfsNode;
  OldSize: QWord;
  OldAllocated: QWord;
begin
  NtfsNode := PNtfsNode(Node);
  if NewSize > MaximumFileBytes then
    Exit(StatusNoSpace);
  Result := PrepareDataChange(Node);
  if Result <> StatusSuccess then
    Exit;
  OldSize := NtfsNode^.Data.DataSize;
  OldAllocated := NtfsNode^.Data.AllocatedSize;
  Result := SetStreamSize(Node^.Volume, NtfsNode^.Data, NewSize);
  if (Result = StatusSuccess) or (NtfsNode^.Data.DataSize <> OldSize) then
    FinishDataChange(NtfsNode, OldSize, OldAllocated);
end;

function NtfsSetAttributes(Node: PNode; const Changes: TAttributeChanges): TFileSystemStatus;
var
  NtfsNode: PNtfsNode;
  Change: TMetadataChange;
  Nanoseconds: LongWord;
begin
  NtfsNode := PNtfsNode(Node);
  if (((Changes.Fields and AttributeChangeOwner) <> 0) and (Changes.OwnerId <> 0)) or
     (((Changes.Fields and AttributeChangeGroup) <> 0) and (Changes.GroupId <> 0)) then
    Exit(StatusUnsupported);
  if NtfsNode^.IsDetached then
    Exit(StatusSuccess);
  Result := BeginVolumeChange(Node^.Volume);
  if Result <> StatusSuccess then
    Exit;
  Change.Fields := MetadataIndexCopies;
  Change.ModificationTime := 0;
  Change.AccessTime := 0;
  Change.FileAttributes := NtfsNode^.FileAttributes;
  if ((Changes.Fields and AttributeChangeMode) <> 0) and not NtfsNode^.IsDirectory then
  begin
    Change.Fields := Change.Fields or MetadataAttributes;
    if (Changes.Mode and AnyWritePermission) = 0 then
      Change.FileAttributes := Change.FileAttributes or FileAttributeReadOnly
    else
      Change.FileAttributes := Change.FileAttributes and not FileAttributeReadOnly;
  end;
  if (Changes.Fields and AttributeChangeModificationTime) <> 0 then
  begin
    Nanoseconds := 0;
    if (Changes.Fields and AttributeChangeNanoseconds) <> 0 then
      Nanoseconds := Changes.ModificationNanoseconds mod 1000000000;
    Change.Fields := Change.Fields or MetadataModification;
    Change.ModificationTime := UnixToNtfsTime(Changes.ModificationTime, Nanoseconds);
  end;
  if (Changes.Fields and AttributeChangeAccessTime) <> 0 then
  begin
    Nanoseconds := 0;
    if (Changes.Fields and AttributeChangeNanoseconds) <> 0 then
      Nanoseconds := Changes.AccessNanoseconds mod 1000000000;
    Change.Fields := Change.Fields or MetadataAccess;
    Change.AccessTime := UnixToNtfsTime(Changes.AccessTime, Nanoseconds);
  end;
  Result := ChangeMetadata(NtfsNode, Change);
end;

function NtfsSync(Volume: PVolume): TFileSystemStatus;
begin
  Result := EndVolumeChanges(Volume);
end;

end.
