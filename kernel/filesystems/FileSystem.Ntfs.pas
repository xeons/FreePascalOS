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
  NTFS file system driver (NTFS 3.1, as Windows XP to 11 write it).

  Read-only by default: the driver can write, but the VFS mounts NTFS
  read-only unless the write policy allows it (FileSystem.WritePolicy:
  the setting FileSystems/NTFS/AllowWrite or the kernel option
  fswrite=ntfs), and even then only a volume Windows left clean
  (FileSystem.Ntfs.Journal).

  Like FAT and exFAT, NTFS's owners (Windows security descriptors) are
  not mapped: nodes get the owner and permissions of the mount options
  (FileSystem.OwnerMapping), the read-only attribute taking the write
  permissions away.

  The work is split over several units:
    FileSystem.Ntfs.Structures   on-disk records
    FileSystem.Ntfs.RunLists     run lists (mapping pairs)
    FileSystem.Ntfs.Volume       volume state, MFT records, times
    FileSystem.Ntfs.Streams      attribute values (lists, holes, LZNT1)
    FileSystem.Ntfs.Compression  LZNT1
    FileSystem.Ntfs.Names        $UpCase and the collation of names
    FileSystem.Ntfs.Indexes      reading directory indexes
    FileSystem.Ntfs.Nodes        nodes and reparse points (links)
    FileSystem.Ntfs.Journal      when writing is safe; $LogFile, dirty flag
    FileSystem.Ntfs.Allocation   clusters and MFT records
    FileSystem.Ntfs.RecordEdit   changing records in memory
    FileSystem.Ntfs.StreamWrite  writing attribute values
    FileSystem.Ntfs.IndexEdit    adding and removing index entries
    FileSystem.Ntfs.Metadata     times, attributes, directory entry copies
    FileSystem.Ntfs.Write        creating, renaming, removing
    FileSystem.Ntfs.FileData     writing file data and attributes, sync
    FileSystem.Ntfs              (this unit) probing, mounting, reading
}
unit FileSystem.Ntfs;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types;

function NtfsFileSystemDriver: PFileSystemDriver;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Runtime.Unicode,
  Memory.KernelHeap,
  Io.BlockDevice,
  Io.BlockCache,
  Debug.Output,
  FileSystem.Ntfs.Structures,
  FileSystem.Ntfs.RunLists,
  FileSystem.Ntfs.Volume,
  FileSystem.Ntfs.Streams,
  FileSystem.Ntfs.Names,
  FileSystem.Ntfs.Indexes,
  FileSystem.Ntfs.Nodes,
  FileSystem.Ntfs.Journal,
  FileSystem.Ntfs.Allocation,
  FileSystem.Ntfs.Write,
  FileSystem.Ntfs.FileData;

var
  Driver: TFileSystemDriver;

{ --- Boot sector ----------------------------------------------------- }

type
  TNtfsGeometry = record
    BytesPerSector: LongWord;
    BytesPerCluster: LongWord;
    ClusterShift: Byte;
    TotalSectors: QWord;
    ClusterCount: QWord;
    MftRecordSize: LongWord;
    IndexBlockSize: LongWord;
    MftCluster: QWord;
    MftMirrorCluster: QWord;
    SerialNumber: QWord;
  end;

function IsPowerOfTwo(Value: QWord): Boolean;
begin
  Result := (Value <> 0) and ((Value and (Value - 1)) = 0);
end;

function ShiftOf(Value: QWord): Byte;
begin
  Result := 0;
  while (QWord(1) shl Result) < Value do
    Inc(Result);
end;

{ The size of an MFT record or index block from its boot sector field. }
function UnitSize(Field: ShortInt; BytesPerCluster: LongWord): QWord;
begin
  if Field > 0 then
    Result := QWord(Field) * BytesPerCluster
  else if (Field < 0) and (Field >= -31) then
    Result := QWord(1) shl (-Field)
  else
    Result := 0;
end;

function ReadGeometry(Device: PBlockDevice; out Geometry: TNtfsGeometry): Boolean;
var
  Boot: TNtfsBootSector;
  SectorsPerCluster: QWord;
  ClusterBytes: QWord;
begin
  ZeroMemory(@Geometry, SizeOf(Geometry));
  Result := False;
  if BlockDeviceSizeInBytes(Device) < SizeOf(Boot) then
    Exit;
  if not CachedRead(Device, 0, SizeOf(Boot), @Boot) then
    Exit;
  if not MemoryIsEqual(@Boot.OemIdentifier[0], PChar(NtfsOemIdentifier), 8) or (Boot.EndMarker <> BootSignature) then
    Exit;
  if (Boot.BytesPerSector < 256) or (Boot.BytesPerSector > 4096) or not IsPowerOfTwo(Boot.BytesPerSector) then
    Exit;
  if Boot.SectorsPerCluster > $80 then
  begin
    if 256 - LongWord(Boot.SectorsPerCluster) > 20 then
      Exit;
    SectorsPerCluster := QWord(1) shl (256 - LongWord(Boot.SectorsPerCluster));
  end
  else
    SectorsPerCluster := Boot.SectorsPerCluster;
  if not IsPowerOfTwo(SectorsPerCluster) then
    Exit;
  ClusterBytes := SectorsPerCluster * Boot.BytesPerSector;
  if ClusterBytes > 2 * 1024 * 1024 then
    Exit;
  Geometry.BytesPerSector := Boot.BytesPerSector;
  Geometry.BytesPerCluster := LongWord(ClusterBytes);
  Geometry.ClusterShift := ShiftOf(ClusterBytes);
  Geometry.TotalSectors := Boot.TotalSectors;
  Geometry.ClusterCount := Boot.TotalSectors div SectorsPerCluster;
  Geometry.MftRecordSize := LongWord(UnitSize(Boot.ClustersPerMftRecord, Geometry.BytesPerCluster));
  Geometry.IndexBlockSize := LongWord(UnitSize(Boot.ClustersPerIndexBlock, Geometry.BytesPerCluster));
  Geometry.MftCluster := Boot.MftCluster;
  Geometry.MftMirrorCluster := Boot.MftMirrorCluster;
  Geometry.SerialNumber := Boot.VolumeSerialNumber;
  if (Geometry.ClusterCount < 16) or (Geometry.MftCluster >= Geometry.ClusterCount) or
     (Geometry.MftMirrorCluster >= Geometry.ClusterCount) or
     (Geometry.MftRecordSize < 256) or (Geometry.MftRecordSize > 65536) or
     not IsPowerOfTwo(Geometry.MftRecordSize) or (Geometry.IndexBlockSize < 512) or
     (Geometry.IndexBlockSize > 65536) or not IsPowerOfTwo(Geometry.IndexBlockSize) then
    Exit;
  Result := True;
end;

{ --- Reading --------------------------------------------------------- }

function NtfsLookup(Directory: PNode; Name: PChar; out Found: PNode): TFileSystemStatus;
var
  Reader: PIndexReader;
  Units: array[0..MaximumNameCharacters] of Word;
  UnitCount: LongWord;
  Match: TIndexMatch;
  Buffer: PByte;
  Node: PNtfsNode;
  RecordNumber: QWord;
begin
  Found := nil;
  Result := NameFromUtf8(Name, @Units[0], UnitCount);
  if Result <> StatusSuccess then
    Exit;
  Result := DirectoryIndex(PNtfsNode(Directory), Reader);
  if Result <> StatusSuccess then
    Exit;
  Result := FindName(Reader^, @Units[0], UnitCount, False, Match);
  if Result <> StatusSuccess then
    Exit;
  if not NameIsVisible(Match) then
    Exit(StatusNotFound);
  RecordNumber := ReferenceRecord(Match.Reference);
  Buffer := AllocateRecordBuffer(Directory^.Volume);
  if Buffer = nil then
    Exit(StatusOutOfMemory);
  Result := ReadMftRecord(Directory^.Volume, RecordNumber, Buffer);
  if (Result = StatusSuccess) and (ReferenceSequence(Match.Reference) <> 0) and
     (ReferenceSequence(Match.Reference) <> PFileRecordHeader(Buffer)^.SequenceNumber) then
    Result := StatusCorrupted;
  if Result = StatusSuccess then
  begin
    Result := BuildNode(Directory^.Volume, RecordNumber, Buffer, Node);
    if Result = StatusNotFound then
      Result := StatusCorrupted;
  end;
  FreeKernelMemory(Buffer);
  if Result = StatusSuccess then
    Found := @Node^.Common;
end;

function NtfsReadDirectory(Directory: PNode; var Cursor: TDirectoryCursor;
  out Entry: TDirectoryEntry): TFileSystemStatus;
var
  Reader: PIndexReader;
  Match: TIndexMatch;
  Builder: TUtf8Builder;
begin
  Result := DirectoryIndex(PNtfsNode(Directory), Reader);
  if Result <> StatusSuccess then
    Exit;
  Result := NextListedName(Reader^, Cursor, Match);
  if Result <> StatusSuccess then
    Exit;
  BeginUtf8(Builder, @Entry.Name[0], MaximumNameBytes);
  AppendUtf16(Builder, @Match.FileName.Name[0], Match.FileName.NameLength);
  Entry.NodeNumber := ReferenceRecord(Match.Reference);
  if (Match.FileName.FileAttributes and FileAttributeReparsePoint) <> 0 then
  begin
    if ReparseTagIsLink(Match.FileName.ReparseTagOrExtendedAttributeSize) then
      Entry.Kind := NodeKindSymbolicLink
    else if (Match.FileName.FileAttributes and FileAttributeHasFileNameIndex) <> 0 then
      Entry.Kind := NodeKindDirectory
    else
      Entry.Kind := NodeKindOther;
  end
  else if (Match.FileName.FileAttributes and FileAttributeHasFileNameIndex) <> 0 then
    Entry.Kind := NodeKindDirectory
  else
    Entry.Kind := NodeKindFile;
end;

function NtfsReadFile(Node: PNode; Offset: QWord; Buffer: Pointer; ByteCount: QWord;
  out BytesRead: QWord): TFileSystemStatus;
var
  NtfsNode: PNtfsNode;
begin
  BytesRead := 0;
  NtfsNode := PNtfsNode(Node);
  if Node^.Information.Kind = NodeKindOther then
    Exit(StatusUnsupported);
  if not NtfsNode^.HasData then
    Exit(StatusSuccess);
  Result := ReadStream(Node^.Volume, NtfsNode^.Data, Offset, ByteCount, PByte(Buffer), BytesRead,
    NtfsNode^.UnitCache, NtfsNode^.UnitCacheVcn);
end;

function NtfsReadSymbolicLink(Node: PNode; Target: PChar; Capacity: PtrUInt): TFileSystemStatus;
begin
  Result := ReadLinkTarget(PNtfsNode(Node), Target, Capacity);
end;

procedure NtfsReleaseNode(Node: PNode);
begin
  FreeNode(PNtfsNode(Node));
end;

function NtfsGetFreeSpace(Volume: PVolume; out FreeBytes: QWord): TFileSystemStatus;
var
  Ntfs: PNtfsVolume;
begin
  FreeBytes := 0;
  Ntfs := NtfsDataOf(Volume);
  if not Ntfs^.FreeClustersCounted then
  begin
    Result := CountFreeClusters(Volume);
    if Result <> StatusSuccess then
      Exit;
  end;
  FreeBytes := Ntfs^.FreeClusters shl Ntfs^.ClusterShift;
  Result := StatusSuccess;
end;

{ --- Mounting -------------------------------------------------------- }

function NtfsProbe(Device: PBlockDevice): Boolean;
var
  Geometry: TNtfsGeometry;
begin
  Result := ReadGeometry(Device, Geometry);
end;

procedure ReleaseVolumeData(Volume: PVolume);
var
  Ntfs: PNtfsVolume;
begin
  Ntfs := NtfsDataOf(Volume);
  if Ntfs = nil then
    Exit;
  FreeStream(Ntfs^.Mft);
  FreeStream(Ntfs^.MftBitmap);
  FreeStream(Ntfs^.ClusterBitmap);
  FreeKernelMemory(Ntfs^.Upcase);
  FreeKernelMemory(Ntfs);
  Volume^.DriverData := nil;
end;

{ Reads the $MFT's own description from its first record: the first
  extent of its $DATA, then (through an attribute list, read with what
  the first extent maps) the rest. }
function LoadMft(Volume: PVolume; Buffer: PByte): TFileSystemStatus;
var
  Ntfs: PNtfsVolume;
  Attribute: PAttributeHeader;
  Partial: TNtfsStream;
  Full: TNtfsStream;
  RecordClusters: QWord;
begin
  Ntfs := NtfsDataOf(Volume);
  { Enough of a run list to read record 0 itself. }
  InitializeStream(Ntfs^.Mft, AttributeData, nil, 0);
  RecordClusters := (Ntfs^.MftRecordSize + Ntfs^.BytesPerCluster - 1) shr Ntfs^.ClusterShift;
  if not AppendRun(Ntfs^.Mft.Runs, 0, Int64(Ntfs^.MftCluster), RecordClusters) then
    Exit(StatusOutOfMemory);
  Ntfs^.Mft.DataSize := Ntfs^.MftRecordSize;
  Ntfs^.Mft.InitializedSize := Ntfs^.MftRecordSize;
  Result := ReadMftRecord(Volume, RecordMft, Buffer);
  if Result <> StatusSuccess then
    Exit;
  Attribute := FindRecordAttribute(Buffer, AttributeData, nil, 0);
  if (Attribute = nil) or (Attribute^.NonResident = 0) then
    Exit(StatusCorrupted);
  InitializeStream(Partial, AttributeData, nil, 0);
  Result := TakeFirstExtent(Volume, Partial, Attribute);
  Partial.HomeRecord := RecordMft;
  if Result <> StatusSuccess then
  begin
    FreeStream(Partial);
    Exit;
  end;
  FreeStream(Ntfs^.Mft);
  Ntfs^.Mft := Partial;
  if FindRecordAttribute(Buffer, AttributeAttributeList, nil, 0) <> nil then
  begin
    Result := LoadStream(Volume, RecordMft, Buffer, AttributeData, nil, 0, Full);
    if Result <> StatusSuccess then
      Exit;
    FreeStream(Ntfs^.Mft);
    Ntfs^.Mft := Full;
  end
  else if RunListEnd(Ntfs^.Mft.Runs) shl Ntfs^.ClusterShift < Ntfs^.Mft.AllocatedSize then
    Exit(StatusCorrupted);
  if Ntfs^.Mft.InitializedSize < FirstUserRecord * Ntfs^.MftRecordSize then
    Exit(StatusCorrupted);
  Result := LoadStream(Volume, RecordMft, Buffer, AttributeBitmap, nil, 0, Ntfs^.MftBitmap);
end;

{ $MFTMirr's size: how many records it mirrors. }
function LoadMirror(Volume: PVolume; Buffer: PByte): TFileSystemStatus;
var
  Ntfs: PNtfsVolume;
  Mirror: TNtfsStream;
begin
  Ntfs := NtfsDataOf(Volume);
  Result := ReadMftRecord(Volume, RecordMftMirror, Buffer);
  if Result = StatusSuccess then
    Result := LoadStream(Volume, RecordMftMirror, Buffer, AttributeData, nil, 0, Mirror);
  if Result <> StatusSuccess then
    Exit;
  Ntfs^.MirroredRecords := LongWord(Mirror.DataSize div Ntfs^.MftRecordSize);
  { The mirror must be where the boot sector says, in one run. }
  if (Mirror.IsResident) or (Mirror.Runs.Count = 0) or (Mirror.Runs.Runs[0].Lcn <> Int64(Ntfs^.MftMirrorCluster)) or
     (Mirror.Runs.Runs[0].Length shl Ntfs^.ClusterShift < QWord(Ntfs^.MirroredRecords) * Ntfs^.MftRecordSize) then
    Ntfs^.MirroredRecords := 0;
  FreeStream(Mirror);
end;

{ Version, flags and label from $Volume. }
function LoadVolumeInformation(Volume: PVolume; Buffer: PByte): TFileSystemStatus;
var
  Ntfs: PNtfsVolume;
  Attribute: PAttributeHeader;
  Value: PByte;
  ValueLength: LongWord;
  Builder: TUtf8Builder;
begin
  Ntfs := NtfsDataOf(Volume);
  Result := ReadMftRecord(Volume, RecordVolume, Buffer);
  if Result <> StatusSuccess then
    Exit;
  Attribute := FindRecordAttribute(Buffer, AttributeVolumeInformation, nil, 0);
  Value := nil;
  if Attribute <> nil then
    Value := ResidentValue(Attribute, ValueLength);
  if (Value = nil) or (ValueLength < SizeOf(TVolumeInformation)) then
    Exit(StatusCorrupted);
  Ntfs^.MajorVersion := PVolumeInformation(Value)^.MajorVersion;
  Ntfs^.MinorVersion := PVolumeInformation(Value)^.MinorVersion;
  Ntfs^.VolumeFlags := PVolumeInformation(Value)^.Flags;
  Attribute := FindRecordAttribute(Buffer, AttributeVolumeName, nil, 0);
  if Attribute <> nil then
  begin
    Value := ResidentValue(Attribute, ValueLength);
    if Value <> nil then
    begin
      BeginUtf8(Builder, @Volume^.VolumeLabel[0], VolumeLabelLength);
      AppendUtf16(Builder, PWord(Value), ValueLength div 2);
    end;
  end;
end;

function LoadClusterBitmap(Volume: PVolume; Buffer: PByte): TFileSystemStatus;
var
  Ntfs: PNtfsVolume;
begin
  Ntfs := NtfsDataOf(Volume);
  Result := ReadMftRecord(Volume, RecordBitmap, Buffer);
  if Result = StatusSuccess then
    Result := LoadStream(Volume, RecordBitmap, Buffer, AttributeData, nil, 0, Ntfs^.ClusterBitmap);
  if (Result = StatusSuccess) and (Ntfs^.ClusterBitmap.DataSize < (Ntfs^.ClusterCount + 7) div 8) then
    Result := StatusCorrupted;
end;

function LoadRoot(Volume: PVolume; Buffer: PByte): TFileSystemStatus;
var
  Ntfs: PNtfsVolume;
  Root: PNtfsNode;
  Attribute: PAttributeHeader;
  Value: PByte;
  ValueLength: LongWord;
begin
  Ntfs := NtfsDataOf(Volume);
  Result := ReadMftRecord(Volume, RecordRoot, Buffer);
  if Result = StatusSuccess then
    Result := BuildNode(Volume, RecordRoot, Buffer, Root);
  if Result = StatusNotFound then
    Result := StatusCorrupted;
  if Result <> StatusSuccess then
    Exit;
  if Root^.Common.Information.Kind <> NodeKindDirectory then
  begin
    FreeNode(Root);
    Exit(StatusCorrupted);
  end;
  Attribute := FindRecordAttribute(Buffer, AttributeStandardInformation, nil, 0);
  Value := nil;
  if Attribute <> nil then
    Value := ResidentValue(Attribute, ValueLength);
  if (Value <> nil) and (ValueLength >= SizeOf(TStandardInformation)) then
    Ntfs^.DefaultSecurityId := PStandardInformation(Value)^.SecurityId;
  Volume^.RootNode := @Root^.Common;
end;

procedure ReportReadOnly(Volume: PVolume);
begin
  DebugBeginMessage;
  DebugWriteTag('fs');
  DebugWrite(@Volume^.Name[0]);
  DebugWrite(': NTFS volume ');
  DebugWrite(WriteRefusalText(NtfsDataOf(Volume)^.WriteRefusal));
  DebugWriteLine('; mounted read-only');
  DebugEndMessage;
end;

function NtfsMount(Volume: PVolume): TFileSystemStatus;
var
  Geometry: TNtfsGeometry;
  Ntfs: PNtfsVolume;
  Buffer: PByte;
begin
  if not ReadGeometry(Volume^.Device, Geometry) then
    Exit(StatusCorrupted);
  Ntfs := PNtfsVolume(AllocateZeroedKernelMemory(SizeOf(TNtfsVolume)));
  if Ntfs = nil then
    Exit(StatusOutOfMemory);
  Volume^.DriverData := Ntfs;
  Ntfs^.BytesPerSector := Geometry.BytesPerSector;
  Ntfs^.BytesPerCluster := Geometry.BytesPerCluster;
  Ntfs^.ClusterShift := Geometry.ClusterShift;
  Ntfs^.ClusterCount := Geometry.ClusterCount;
  Ntfs^.MftRecordSize := Geometry.MftRecordSize;
  Ntfs^.DefaultIndexBlockSize := Geometry.IndexBlockSize;
  Ntfs^.MftCluster := Geometry.MftCluster;
  Ntfs^.MftMirrorCluster := Geometry.MftMirrorCluster;
  Ntfs^.SerialNumber := Geometry.SerialNumber;
  Ntfs^.NextRecordHint := FirstAllocatedRecord;
  Ntfs^.NextClusterHint := Geometry.MftCluster + Geometry.ClusterCount div 8;
  if Ntfs^.NextClusterHint >= Geometry.ClusterCount then
    Ntfs^.NextClusterHint := 0;
  InitializeStream(Ntfs^.Mft, AttributeData, nil, 0);
  InitializeStream(Ntfs^.MftBitmap, AttributeBitmap, nil, 0);
  InitializeStream(Ntfs^.ClusterBitmap, AttributeData, nil, 0);
  Volume^.TotalBytes := Geometry.TotalSectors * Geometry.BytesPerSector;
  CopyText(@Volume^.TypeName[0], 'ntfs', FileSystemTypeNameLength);

  Buffer := AllocateRecordBuffer(Volume);
  if Buffer = nil then
  begin
    ReleaseVolumeData(Volume);
    Exit(StatusOutOfMemory);
  end;
  Result := LoadMft(Volume, Buffer);
  if Result = StatusSuccess then
    Result := LoadMirror(Volume, Buffer);
  if Result = StatusSuccess then
    Result := LoadVolumeInformation(Volume, Buffer);
  if Result = StatusSuccess then
    Result := LoadUpcaseTable(Volume);
  if Result = StatusSuccess then
    Result := LoadClusterBitmap(Volume, Buffer);
  if Result = StatusSuccess then
    Result := LoadRoot(Volume, Buffer);
  FreeKernelMemory(Buffer);
  if Result <> StatusSuccess then
  begin
    ReleaseVolumeData(Volume);
    Exit;
  end;

  Ntfs^.WriteRefusal := FindWriteRefusal(Volume);
  if (Ntfs^.WriteRefusal = WriteAllowed) and (Ntfs^.MirroredRecords = 0) then
    Ntfs^.WriteRefusal := WriteRefusedDamaged;
  if (Ntfs^.WriteRefusal <> WriteAllowed) and not Volume^.IsReadOnly then
  begin
    Volume^.IsReadOnly := True;
    ReportReadOnly(Volume);
  end;
end;

{ Remounting writable: the volume must still be safe to write. }
function NtfsPrepareForWriting(Volume: PVolume): TFileSystemStatus;
var
  Ntfs: PNtfsVolume;
begin
  Ntfs := NtfsDataOf(Volume);
  Ntfs^.WriteRefusal := FindWriteRefusal(Volume);
  if Ntfs^.WriteRefusal <> WriteAllowed then
  begin
    ReportReadOnly(Volume);
    Exit(StatusReadOnly);
  end;
  Result := CountFreeClusters(Volume);
end;

procedure NtfsUnmount(Volume: PVolume);
begin
  if Volume^.RootNode <> nil then
    FreeNode(PNtfsNode(Volume^.RootNode));
  Volume^.RootNode := nil;
  ReleaseVolumeData(Volume);
end;

function NtfsFileSystemDriver: PFileSystemDriver;
begin
  Driver.Name := 'NTFS';
  Driver.Probe := @NtfsProbe;
  Driver.Mount := @NtfsMount;
  Driver.Unmount := @NtfsUnmount;
  Driver.Lookup := @NtfsLookup;
  Driver.ReadDirectory := @NtfsReadDirectory;
  Driver.ReadFile := @NtfsReadFile;
  Driver.ReadSymbolicLink := @NtfsReadSymbolicLink;
  Driver.ReleaseNode := @NtfsReleaseNode;
  Driver.CreateNode := @NtfsCreateNode;
  Driver.WriteFile := @NtfsWriteFile;
  Driver.SetFileSize := @NtfsSetFileSize;
  Driver.RemoveNode := @NtfsRemoveNode;
  Driver.RenameNode := @NtfsRenameNode;
  Driver.Sync := @NtfsSync;
  Driver.SetAttributes := @NtfsSetAttributes;
  Driver.GetFreeSpace := @NtfsGetFreeSpace;
  Driver.RemoveOpenNode := @NtfsRemoveOpenNode;
  Driver.FinishRemoval := @NtfsFinishRemoval;
  Driver.TrimFreeSpace := @TrimFreeClusters;
  Driver.PrepareForWriting := @NtfsPrepareForWriting;
  Driver.HasNoOwners := True;
  Driver.IsReadOnlyByDefault := True;
  Result := @Driver;
end;

end.
