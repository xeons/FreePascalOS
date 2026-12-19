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
  A node's times and attributes on NTFS, and the copies of them its
  directory entries keep.

  The times and attributes live in $STANDARD_INFORMATION. Every name of
  a file has an entry in its directory's index whose key (a $FILE_NAME
  value) repeats the times, the attributes and the sizes; the driver
  brings those copies up to date whenever the sizes or attributes
  change or attributes are set (as ntfs-3g does when a file is closed),
  so that a directory listing on Windows shows the right sizes. The
  $FILE_NAME attributes in the file's own record are left as they were
  made, as Windows leaves them.
}
unit FileSystem.Ntfs.Metadata;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types,
  FileSystem.Ntfs.Structures,
  FileSystem.Ntfs.Volume;

const
  { TMetadataChange.Fields }
  MetadataModification = $01;
  MetadataAccess = $02;
  MetadataAttributes = $04;
  { Bring the directory entries' copies up to date as well. }
  MetadataIndexCopies = $08;

type
  TMetadataChange = record
    Fields: LongWord;
    ModificationTime: QWord;
    AccessTime: QWord;
    FileAttributes: LongWord;
  end;

{ Changes the times and attributes of a node (the change time becomes
  now) and refreshes its information. }
function ChangeMetadata(Node: PNtfsNode; constref Change: TMetadataChange): TFileSystemStatus;

{ Sets the modification time of a node to now (directories, after an
  entry was added or removed). }
function TouchNode(Node: PNtfsNode; WithIndexCopies: Boolean): TFileSystemStatus;

{ The file attributes a $FILE_NAME of the node carries. }
function NameAttributes(Node: PNtfsNode): LongWord;

{ Fills in the times, sizes and attributes of a $FILE_NAME value from a
  node's record (in Buffer) and its data. }
procedure CopyNodeFacts(Node: PNtfsNode; Buffer: PByte; var FileName: TFileNameAttribute);

{ The byte length of a $FILE_NAME value with NameLength units. }
function FileNameValueLength(NameLength: LongWord): LongWord; inline;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  FileSystem.Ntfs.Nodes,
  FileSystem.Ntfs.IndexEdit;

function FileNameValueLength(NameLength: LongWord): LongWord;
begin
  Result := FileNameHeaderSize + 2 * NameLength;
end;

function StandardInformationOf(Buffer: PByte): PStandardInformation;
var
  Attribute: PAttributeHeader;
  Value: PByte;
  ValueLength: LongWord;
begin
  Result := nil;
  Attribute := FindRecordAttribute(Buffer, AttributeStandardInformation, nil, 0);
  if Attribute = nil then
    Exit;
  Value := ResidentValue(Attribute, ValueLength);
  if (Value <> nil) and (ValueLength >= ShortStandardInformationSize) then
    Result := PStandardInformation(Value);
end;

function NameAttributes(Node: PNtfsNode): LongWord;
begin
  Result := Node^.FileAttributes;
  if Node^.IsDirectory then
    Result := Result or FileAttributeHasFileNameIndex;
end;

procedure CopyNodeFacts(Node: PNtfsNode; Buffer: PByte; var FileName: TFileNameAttribute);
var
  Standard: PStandardInformation;
begin
  Standard := StandardInformationOf(Buffer);
  if Standard <> nil then
  begin
    FileName.CreationTime := Standard^.CreationTime;
    FileName.ModificationTime := Standard^.ModificationTime;
    FileName.RecordChangeTime := Standard^.RecordChangeTime;
    FileName.AccessTime := Standard^.AccessTime;
    FileName.FileAttributes := Standard^.FileAttributes;
  end;
  if Node^.IsDirectory then
  begin
    FileName.FileAttributes := FileName.FileAttributes or FileAttributeHasFileNameIndex;
    FileName.AllocatedSize := 0;
    FileName.DataSize := 0;
  end
  else if Node^.HasData then
  begin
    if (Node^.Data.Flags and (AttributeFlagCompressionMask or AttributeFlagSparse)) <> 0 then
      FileName.AllocatedSize := Node^.Data.CompressedSize
    else
      FileName.AllocatedSize := Node^.Data.AllocatedSize;
    FileName.DataSize := Node^.Data.DataSize;
  end
  else
  begin
    FileName.AllocatedSize := 0;
    FileName.DataSize := 0;
  end;
  if (FileName.FileAttributes and FileAttributeReparsePoint) <> 0 then
    FileName.ReparseTagOrExtendedAttributeSize := Node^.ReparseTag;
end;

{ Rewrites the index entries of every name in the record. }
function RefreshIndexCopies(Node: PNtfsNode; Buffer: PByte): TFileSystemStatus;
var
  Attribute: PAttributeHeader;
  Corrupt: Boolean;
  Value: PByte;
  ValueLength: LongWord;
  FileName: PFileNameAttribute;
  Copy: TFileNameAttribute;
  Status: TFileSystemStatus;
begin
  Result := StatusSuccess;
  Attribute := FirstAttribute(Buffer, Corrupt);
  while Attribute <> nil do
  begin
    if Attribute^.AttributeType = AttributeFileName then
    begin
      Value := ResidentValue(Attribute, ValueLength);
      if (Value <> nil) and (ValueLength >= FileNameHeaderSize) then
      begin
        FileName := PFileNameAttribute(Value);
        if FileNameValueLength(FileName^.NameLength) <= ValueLength then
        begin
          ZeroMemory(@Copy, SizeOf(Copy));
          CopyMemory(@Copy, FileName, FileNameValueLength(FileName^.NameLength));
          CopyNodeFacts(Node, Buffer, Copy);
          Status := UpdateIndexEntry(Node^.Common.Volume, ReferenceRecord(FileName^.ParentDirectory), @Copy,
            Node^.RecordNumber);
          { A name without an entry is left for chkdsk to see. }
          if (Status <> StatusSuccess) and (Status <> StatusNotFound) and (Result = StatusSuccess) then
            Result := Status;
        end;
      end;
    end;
    Attribute := NextAttribute(Buffer, Attribute, Corrupt);
  end;
end;

function ChangeMetadata(Node: PNtfsNode; constref Change: TMetadataChange): TFileSystemStatus;
var
  Buffer: PByte;
  Standard: PStandardInformation;
begin
  Buffer := AllocateRecordBuffer(Node^.Common.Volume);
  if Buffer = nil then
    Exit(StatusOutOfMemory);
  Result := ReadMftRecord(Node^.Common.Volume, Node^.RecordNumber, Buffer);
  if Result = StatusSuccess then
  begin
    Standard := StandardInformationOf(Buffer);
    if Standard = nil then
      Result := StatusCorrupted
    else
    begin
      if (Change.Fields and MetadataModification) <> 0 then
        Standard^.ModificationTime := Change.ModificationTime;
      if (Change.Fields and MetadataAccess) <> 0 then
        Standard^.AccessTime := Change.AccessTime;
      if (Change.Fields and MetadataAttributes) <> 0 then
        Standard^.FileAttributes := Change.FileAttributes;
      Standard^.RecordChangeTime := CurrentNtfsTime;
      Result := WriteMftRecord(Node^.Common.Volume, Node^.RecordNumber, Buffer);
    end;
  end;
  if Result = StatusSuccess then
  begin
    FillNodeInformation(Node, Buffer);
    if ((Change.Fields and MetadataIndexCopies) <> 0) and not Node^.IsDetached then
      Result := RefreshIndexCopies(Node, Buffer);
  end;
  FreeKernelMemory(Buffer);
end;

function TouchNode(Node: PNtfsNode; WithIndexCopies: Boolean): TFileSystemStatus;
var
  Change: TMetadataChange;
begin
  Change.Fields := MetadataModification;
  if WithIndexCopies then
    Change.Fields := Change.Fields or MetadataIndexCopies;
  Change.ModificationTime := CurrentNtfsTime;
  Change.AccessTime := 0;
  Change.FileAttributes := 0;
  Result := ChangeMetadata(Node, Change);
end;

end.
