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
  The blocks of an ext directory and the records in them, for the
  linear directory code (FileSystem.Ext.Directories) and the htree index
  (FileSystem.Ext.DirectoryIndex).

  A directory block ("leaf") holds variable length records: inode
  number, record length, name length, file type and the name. Records
  never cross a block, and the last one reaches the end of the usable
  part. With metadata checksums every leaf ends in a 12-byte tail that
  looks like an empty record and holds the block's CRC32C; the index
  blocks of an htree directory carry their own checksum instead.

  Every block is checked as it is loaded: on volumes with checksums a
  block whose checksum is wrong is StatusCorrupted and is not used.
}
unit FileSystem.Ext.DirectoryBlocks;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types,
  FileSystem.Ext.Structures,
  FileSystem.Ext.Volume;

const
  MaximumExtNameLength = 255;

  { What a loaded block is expected to be, for its checksum. }
  DirectoryBlockLeaf = 0;
  DirectoryBlockIndex = 1;
  { Leaf or index block, as the block itself shows (linear readers of an
    indexed directory). }
  DirectoryBlockEither = 2;

type
  { A record found in a block. }
  TDirectoryRecord = record
    Offset: LongWord;
    RecordLength: LongWord;
    NameLength: LongWord;
    InodeNumber: LongWord;
    FileType: Byte;
  end;

function HasFileTypes(Ext: PExtVolume): Boolean;
function EntryNameLength(Ext: PExtVolume; const Header: TDirectoryEntryHeader): LongWord;
{ Where the records of a leaf end (before the checksum tail). }
function UsableBlockBytes(Ext: PExtVolume): LongWord;
{ The directory's size in blocks. }
function DirectoryBlockCount(Directory: PExtNode): LongWord;

{ Reads logical block LogicalBlock of Directory into a new heap buffer,
  checking its checksum as a block of kind Kind (Verify False skips the
  check, for a block checked already). }
function LoadDirectoryBlock(Directory: PExtNode; LogicalBlock: LongWord; Kind: Integer; Verify: Boolean;
  out Buffer: PByte; out PhysicalBlock: QWord): TFileSystemStatus;
{ Writes a leaf, rewriting its checksum tail on volumes with checksums. }
function StoreDirectoryBlock(Directory: PExtNode; PhysicalBlock: QWord; Buffer: PByte): TFileSystemStatus;
{ Adds an empty block to the end of Directory (its size grows by one
  block, its inode is written by the caller). }
function AppendDirectoryBlock(Directory: PExtNode; out LogicalBlock: LongWord;
  out PhysicalBlock: QWord): TFileSystemStatus;

{ The record at Offset of a leaf whose records end at Limit, checked:
  False if it is damaged. }
function ReadRecordAt(Ext: PExtVolume; Buffer: PByte; Offset, Limit: LongWord;
  out Found: TDirectoryRecord): Boolean;
procedure WriteEntryAt(Ext: PExtVolume; Buffer: PByte; Offset: LongWord; InodeNumber: LongWord;
  RecordLength: LongWord; Name: PByte; NameLength: LongWord; FileType: Byte);
{ Puts a record for the name into free room in a leaf; False if there is
  none (or the block is damaged). }
function TryPlaceInBlock(Ext: PExtVolume; Buffer: PByte; Name: PByte; NameLength: LongWord;
  InodeNumber: LongWord; FileType: Byte): Boolean;
{ Removes the record at OffsetInBlock: the one before it takes its room,
  or it becomes empty if it is the first. }
function RemoveRecordAt(Ext: PExtVolume; Buffer: PByte; OffsetInBlock: LongWord): TFileSystemStatus;

implementation

uses
  FileSystem.Ext.Checksums,
  Runtime.Memory,
  Memory.KernelHeap,
  FileSystem.Ext.Blocks,
  FileSystem.Ext.DirectoryIndex;

function HasFileTypes(Ext: PExtVolume): Boolean;
begin
  Result := HasIncompatibleFeature(Ext, IncompatibleFileType);
end;

function EntryNameLength(Ext: PExtVolume; const Header: TDirectoryEntryHeader): LongWord;
begin
  if HasFileTypes(Ext) then
    Result := Header.NameLength
  else
    Result := Header.NameLength or (LongWord(Header.FileType) shl 8);
end;

function UsableBlockBytes(Ext: PExtVolume): LongWord;
begin
  Result := LongWord(Ext^.BlockSize);
  if Ext^.HasMetadataChecksums then
    Result := Result - DirectoryTailSize;
end;

function DirectoryBlockCount(Directory: PExtNode): LongWord;
var
  Blocks: QWord;
begin
  Blocks := InodeSize(InodeRecord(Directory)^) div ExtVolumeOf(@Directory^.Common)^.BlockSize;
  if Blocks > High(LongWord) then
    Blocks := High(LongWord);
  Result := LongWord(Blocks);
end;

{ --- Checksums ------------------------------------------------------- }

function LeafTailIsPresent(Ext: PExtVolume; Buffer: PByte): Boolean;
var
  Tail: PDirectoryEntryHeader;
begin
  Tail := PDirectoryEntryHeader(Buffer + Ext^.BlockSize - DirectoryTailSize);
  Result := (Tail^.InodeNumber = 0) and (Tail^.RecordLength = DirectoryTailSize) and
    (Tail^.NameLength = 0) and (Tail^.FileType = DirectoryTailFileType);
end;

function LeafChecksumIsValid(Directory: PExtNode; Buffer: PByte): Boolean;
var
  Ext: PExtVolume;
  TailOffset: QWord;
begin
  Ext := ExtVolumeOf(@Directory^.Common);
  if not LeafTailIsPresent(Ext, Buffer) then
    Exit(False);
  TailOffset := Ext^.BlockSize - DirectoryTailSize;
  Result := PLongWord(Buffer + TailOffset + 8)^ = NodeBlockChecksum(Directory, Buffer, TailOffset);
end;

{ An index block other than the root starts with an empty record that
  spans the whole block. }
function LooksLikeIndexNode(Ext: PExtVolume; Buffer: PByte): Boolean;
var
  Header: PDirectoryEntryHeader;
begin
  Header := PDirectoryEntryHeader(Buffer);
  Result := (Header^.InodeNumber = 0) and (Header^.RecordLength = Ext^.BlockSize) and
    (Header^.NameLength = 0);
end;

function BlockChecksumIsValid(Directory: PExtNode; LogicalBlock: LongWord; Kind: Integer;
  Buffer: PByte): Boolean;
var
  Ext: PExtVolume;
  IsIndexBlock: Boolean;
begin
  Ext := ExtVolumeOf(@Directory^.Common);
  if not Ext^.HasMetadataChecksums then
    Exit(True);
  case Kind of
    DirectoryBlockLeaf: IsIndexBlock := False;
    DirectoryBlockIndex: IsIndexBlock := True;
  else
    IsIndexBlock := DirectoryUsesIndex(Directory) and
      ((LogicalBlock = 0) or LooksLikeIndexNode(Ext, Buffer));
  end;
  if IsIndexBlock then
    Result := IndexBlockChecksumIsValid(Directory, LogicalBlock, Buffer)
  else
    Result := LeafChecksumIsValid(Directory, Buffer);
end;

{ --- Loading and storing --------------------------------------------- }

function LoadDirectoryBlock(Directory: PExtNode; LogicalBlock: LongWord; Kind: Integer; Verify: Boolean;
  out Buffer: PByte; out PhysicalBlock: QWord): TFileSystemStatus;
var
  Ext: PExtVolume;
begin
  Ext := ExtVolumeOf(@Directory^.Common);
  Buffer := nil;
  Result := MapLogicalBlock(Directory, LogicalBlock, PhysicalBlock);
  if Result <> StatusSuccess then
    Exit;
  if PhysicalBlock = 0 then
    Exit(StatusCorrupted); { directories have no holes }
  Buffer := PByte(AllocateKernelMemory(Ext^.BlockSize));
  if Buffer = nil then
    Exit(StatusOutOfMemory);
  if not ExtRead(Directory^.Common.Volume, PhysicalBlock * Ext^.BlockSize, Ext^.BlockSize, Buffer) then
    Result := StatusIoError
  else if Verify and not BlockChecksumIsValid(Directory, LogicalBlock, Kind, Buffer) then
    Result := StatusCorrupted;
  if Result <> StatusSuccess then
  begin
    FreeKernelMemory(Buffer);
    Buffer := nil;
  end;
end;

function StoreDirectoryBlock(Directory: PExtNode; PhysicalBlock: QWord; Buffer: PByte): TFileSystemStatus;
var
  Ext: PExtVolume;
  Tail: PDirectoryEntryHeader;
  TailOffset: QWord;
begin
  Ext := ExtVolumeOf(@Directory^.Common);
  if Ext^.HasMetadataChecksums then
  begin
    TailOffset := Ext^.BlockSize - DirectoryTailSize;
    Tail := PDirectoryEntryHeader(Buffer + TailOffset);
    Tail^.InodeNumber := 0;
    Tail^.RecordLength := DirectoryTailSize;
    Tail^.NameLength := 0;
    Tail^.FileType := DirectoryTailFileType;
    PLongWord(Buffer + TailOffset + 8)^ := NodeBlockChecksum(Directory, Buffer, TailOffset);
  end;
  if ExtWriteMetadata(Directory^.Common.Volume, PhysicalBlock * Ext^.BlockSize, Ext^.BlockSize, Buffer) then
    Result := StatusSuccess
  else
    Result := StatusIoError;
end;

function AppendDirectoryBlock(Directory: PExtNode; out LogicalBlock: LongWord;
  out PhysicalBlock: QWord): TFileSystemStatus;
var
  Ext: PExtVolume;
begin
  Ext := ExtVolumeOf(@Directory^.Common);
  PhysicalBlock := 0;
  LogicalBlock := DirectoryBlockCount(Directory);
  if LogicalBlock = High(LongWord) then
    Exit(StatusNoSpace);
  Result := AllocateBlockRange(Directory, LogicalBlock, 1);
  if Result <> StatusSuccess then
    Exit;
  SetInodeSize(InodeRecord(Directory)^, QWord(LogicalBlock + 1) * Ext^.BlockSize);
  Directory^.Common.Information.SizeInBytes := InodeSize(InodeRecord(Directory)^);
  Result := MapLogicalBlock(Directory, LogicalBlock, PhysicalBlock);
  if (Result = StatusSuccess) and (PhysicalBlock = 0) then
    Result := StatusCorrupted;
end;

{ --- Records --------------------------------------------------------- }

function ReadRecordAt(Ext: PExtVolume; Buffer: PByte; Offset, Limit: LongWord;
  out Found: TDirectoryRecord): Boolean;
var
  Header: PDirectoryEntryHeader;
begin
  Result := False;
  FillMemory(@Found, SizeOf(Found), 0);
  if Offset + DirectoryEntryHeaderSize > Limit then
    Exit;
  Header := PDirectoryEntryHeader(Buffer + Offset);
  if (Header^.RecordLength < DirectoryEntryHeaderSize) or ((Header^.RecordLength mod 4) <> 0) or
     (Offset + Header^.RecordLength > Limit) then
    Exit;
  Found.Offset := Offset;
  Found.RecordLength := Header^.RecordLength;
  Found.InodeNumber := Header^.InodeNumber;
  Found.NameLength := EntryNameLength(Ext, Header^);
  { Without the file type feature the name length has 16 bits, but no
    name is longer than 255 bytes. }
  if Found.NameLength > MaximumExtNameLength then
    Exit;
  if HasFileTypes(Ext) then
    Found.FileType := Header^.FileType
  else
    Found.FileType := FileTypeUnknown;
  { An unused record (or one whose name does not fit it) holds no name. }
  if (Found.InodeNumber = 0) or (Found.NameLength + DirectoryEntryHeaderSize > Found.RecordLength) then
  begin
    Found.InodeNumber := 0;
    Found.NameLength := 0;
  end;
  Result := True;
end;

procedure WriteEntryAt(Ext: PExtVolume; Buffer: PByte; Offset: LongWord; InodeNumber: LongWord;
  RecordLength: LongWord; Name: PByte; NameLength: LongWord; FileType: Byte);
var
  Header: PDirectoryEntryHeader;
begin
  Header := PDirectoryEntryHeader(Buffer + Offset);
  Header^.InodeNumber := InodeNumber;
  Header^.RecordLength := Word(RecordLength);
  Header^.NameLength := Byte(NameLength);
  if HasFileTypes(Ext) then
    Header^.FileType := FileType
  else
    Header^.FileType := Byte(NameLength shr 8);
  CopyMemory(Buffer + Offset + DirectoryEntryHeaderSize, Name, NameLength);
end;

function TryPlaceInBlock(Ext: PExtVolume; Buffer: PByte; Name: PByte; NameLength: LongWord;
  InodeNumber: LongWord; FileType: Byte): Boolean;
var
  Offset: LongWord;
  Usable: LongWord;
  Needed: LongWord;
  Found: TDirectoryRecord;
  UsedBytes: LongWord;
begin
  Result := False;
  Usable := UsableBlockBytes(Ext);
  Needed := DirectoryRecordLength(NameLength);
  Offset := 0;
  while Offset < Usable do
  begin
    if not ReadRecordAt(Ext, Buffer, Offset, Usable, Found) then
      Exit; { damaged block; leave it alone }
    if Found.InodeNumber = 0 then
      UsedBytes := 0
    else
      UsedBytes := DirectoryRecordLength(Found.NameLength);
    if Found.RecordLength - UsedBytes >= Needed then
    begin
      if UsedBytes = 0 then
        { Reuse the empty record as a whole. }
        WriteEntryAt(Ext, Buffer, Offset, InodeNumber, Found.RecordLength, Name, NameLength, FileType)
      else
      begin
        { Split the slack off the end of the existing record. }
        WriteEntryAt(Ext, Buffer, Offset + UsedBytes, InodeNumber, Found.RecordLength - UsedBytes,
          Name, NameLength, FileType);
        PDirectoryEntryHeader(Buffer + Offset)^.RecordLength := Word(UsedBytes);
      end;
      Exit(True);
    end;
    Offset := Offset + Found.RecordLength;
  end;
end;

function RemoveRecordAt(Ext: PExtVolume; Buffer: PByte; OffsetInBlock: LongWord): TFileSystemStatus;
var
  Offset: LongWord;
  PreviousOffset: LongInt;
  Found: TDirectoryRecord;
  Usable: LongWord;
  Previous: PDirectoryEntryHeader;
begin
  Usable := UsableBlockBytes(Ext);
  PreviousOffset := -1;
  Offset := 0;
  while Offset < OffsetInBlock do
  begin
    if not ReadRecordAt(Ext, Buffer, Offset, Usable, Found) then
      Exit(StatusCorrupted);
    PreviousOffset := LongInt(Offset);
    Offset := Offset + Found.RecordLength;
  end;
  if (Offset <> OffsetInBlock) or not ReadRecordAt(Ext, Buffer, Offset, Usable, Found) then
    Exit(StatusCorrupted);
  if PreviousOffset >= 0 then
  begin
    Previous := PDirectoryEntryHeader(Buffer + PreviousOffset);
    Previous^.RecordLength := Word(Previous^.RecordLength + Found.RecordLength);
  end
  else
    PDirectoryEntryHeader(Buffer + OffsetInBlock)^.InodeNumber := 0;
  Result := StatusSuccess;
end;

end.
