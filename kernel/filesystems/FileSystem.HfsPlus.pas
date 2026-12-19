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
  HFS+ and HFSX file system driver (Mac OS Extended, Apple's TN1150).
  Read-only by default: the driver can write, but the VFS mounts HFS+
  read-only unless the write policy allows it (FileSystem.WritePolicy:
  the setting FileSystems/HFSPlus/AllowWrite or the kernel option
  fswrite=hfsplus), and even then only a volume left clean (or whose
  journal could be replayed), not locked and not inside an HFS wrapper.

  Owners and permissions are the BSD information of the catalog
  records. Resource forks and other extended attributes are not shown
  (the VFS has none yet); files compressed by the Mac (decmpfs) read
  uncompressed.

  The work is split over several units:
    FileSystem.HfsPlus.Structures   on-disk records
    FileSystem.HfsPlus.Volume       volume state, forks, pending blocks
    FileSystem.HfsPlus.BTrees       reading B-trees, keys
    FileSystem.HfsPlus.BTreeEdit    inserting and removing records
    FileSystem.HfsPlus.Catalog      records, nodes, hard links, listing
    FileSystem.HfsPlus.Attributes   extended attributes (decmpfs)
    FileSystem.HfsPlus.Journal      replay and transactions
    FileSystem.HfsPlus.Allocation   the allocation bitmap, fork growth
    FileSystem.HfsPlus.Write        creating, renaming, removing
    FileSystem.HfsPlus.FileData     file data, sizes, attributes, sync
    FileSystem.HfsPlus              (this unit) probing, mounting, reading
}
unit FileSystem.HfsPlus;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types;

function HfsPlusFileSystemDriver: PFileSystemDriver;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Runtime.AppleUnicode,
  Memory.KernelHeap,
  Io.BlockDevice,
  Io.BlockCache,
  Debug.Output,
  FileSystem.Decmpfs,
  FileSystem.HfsPlus.Structures,
  FileSystem.HfsPlus.Volume,
  FileSystem.HfsPlus.BTrees,
  FileSystem.HfsPlus.Catalog,
  FileSystem.HfsPlus.Journal,
  FileSystem.HfsPlus.Allocation,
  FileSystem.HfsPlus.Write,
  FileSystem.HfsPlus.FileData;

var
  Driver: TFileSystemDriver;

{ --- Finding the volume header ------------------------------------------- }

type
  THfsLocation = record
    VolumeStart: QWord;
    VolumeBytes: QWord;
    InWrapper: Boolean;
  end;

function IsPowerOfTwo(Value: QWord): Boolean;
begin
  Result := (Value <> 0) and ((Value and (Value - 1)) = 0);
end;

function HeaderIsSound(constref Header: TVolumeHeader; VolumeBytes: QWord): Boolean;
var
  Signature, Version: Word;
  BlockSize: LongWord;
begin
  Signature := BigEndian16(Header.Signature);
  Version := BigEndian16(Header.Version);
  BlockSize := BigEndian32(Header.BlockSize);
  Result := (((Signature = SignatureHfsPlus) and (Version = VersionHfsPlus)) or
    ((Signature = SignatureHfsx) and (Version = VersionHfsx))) and
    (BlockSize >= 512) and (BlockSize <= 64 * 1024 * 1024) and IsPowerOfTwo(BlockSize) and
    (BigEndian32(Header.TotalBlocks) > 0) and
    (QWord(BigEndian32(Header.TotalBlocks)) * BlockSize <= VolumeBytes) and
    (BigEndian32(Header.FreeBlocks) <= BigEndian32(Header.TotalBlocks));
end;

{ Finds the HFS+ volume on the device: at its start, or inside an HFS
  wrapper (an HFS volume holding it as an embedded volume). }
function LocateVolume(Device: PBlockDevice; out Location: THfsLocation; out Header: TVolumeHeader): Boolean;
var
  DeviceBytes: QWord;
  Wrapper: TWrapperBlock;
  AllocationBlockSize: LongWord;
begin
  Result := False;
  ZeroMemory(@Location, SizeOf(Location));
  ZeroMemory(@Header, SizeOf(Header));
  DeviceBytes := BlockDeviceSizeInBytes(Device);
  if DeviceBytes < VolumeHeaderOffset + 512 then
    Exit;
  if not CachedRead(Device, VolumeHeaderOffset, SizeOf(Header), @Header) then
    Exit;
  Location.VolumeBytes := DeviceBytes;
  if HeaderIsSound(Header, DeviceBytes) then
    Exit(True);
  { An HFS master directory block with an embedded HFS+ volume. }
  Wrapper := PWrapperBlock(@Header)^;
  if (BigEndian16(Wrapper.Signature) <> SignatureHfs) or
     (BigEndian16(Wrapper.EmbeddedSignature) <> SignatureHfsPlus) then
    Exit;
  AllocationBlockSize := BigEndian32(Wrapper.AllocationBlockSize);
  if (AllocationBlockSize < 512) or (AllocationBlockSize mod 512 <> 0) then
    Exit;
  Location.VolumeStart := QWord(BigEndian16(Wrapper.FirstAllocationBlock)) * 512 +
    QWord(BigEndian16(Wrapper.EmbeddedStartBlock)) * AllocationBlockSize;
  Location.VolumeBytes := QWord(BigEndian16(Wrapper.EmbeddedBlockCount)) * AllocationBlockSize;
  Location.InWrapper := True;
  if (Location.VolumeBytes < VolumeHeaderOffset + 512) or (Location.VolumeStart + Location.VolumeBytes > DeviceBytes) then
    Exit;
  if not CachedRead(Device, Location.VolumeStart + VolumeHeaderOffset, SizeOf(Header), @Header) then
    Exit;
  Result := HeaderIsSound(Header, Location.VolumeBytes);
end;

{ --- Reading --------------------------------------------------------------- }

function NameUnitsOf(Name: PChar; Units: PWord; out UnitCount: LongWord): TFileSystemStatus;
begin
  if TextLength(Name) > MaximumNameBytes then
    Exit(StatusNameTooLong);
  if not HfsNameFromUtf8(Name, TextLength(Name), Units, UnitCount) or (UnitCount = 0) then
    Exit(StatusNotFound);
  Result := StatusSuccess;
end;

function HfsLookup(Directory: PNode; Name: PChar; out Found: PNode): TFileSystemStatus;
var
  Hfs: PHfsVolume;
  Units: array[0..MaximumHfsNameUnits - 1] of Word;
  UnitCount: LongWord;
  Entry: PCatalogEntry;
  Node: PHfsNode;
begin
  Found := nil;
  Hfs := HfsVolumeOf(Directory);
  Result := NameUnitsOf(Name, @Units[0], UnitCount);
  if Result <> StatusSuccess then
    Exit;
  if NameIsHidden(Hfs, PHfsNode(Directory)^.CatalogId, @Units[0], UnitCount) then
    Exit(StatusNotFound);
  Entry := PCatalogEntry(AllocateKernelMemory(SizeOf(TCatalogEntry)));
  if Entry = nil then
    Exit(StatusOutOfMemory);
  Result := FindCatalogEntry(Directory^.Volume, PHfsNode(Directory)^.CatalogId, @Units[0], UnitCount, Entry^);
  if (Result = StatusSuccess) and (Entry^.RecordType <> RecordFile) and (Entry^.RecordType <> RecordFolder) then
    Result := StatusCorrupted;
  if Result = StatusSuccess then
    Result := ResolveHardLink(Directory^.Volume, Entry^);
  if Result = StatusSuccess then
    Result := BuildNode(Directory^.Volume, Entry^, Node);
  FreeKernelMemory(Entry);
  if Result = StatusSuccess then
    Found := @Node^.Common;
end;

function HfsReadDirectory(Directory: PNode; var Cursor: TDirectoryCursor;
  out Entry: TDirectoryEntry): TFileSystemStatus;
begin
  Result := NextDirectoryEntry(Directory^.Volume, PHfsNode(Directory)^.CatalogId, Cursor, Entry);
end;

function ReadResourceForkOf(Context: Pointer; Offset: QWord; Length: QWord; Buffer: PByte): TFileSystemStatus;
var
  Node: PHfsNode;
begin
  Node := PHfsNode(Context);
  if (Offset > Node^.Resource.LogicalSize) or (Length > Node^.Resource.LogicalSize - Offset) then
    Exit(StatusCorrupted);
  Result := ReadForkBytes(Node^.Common.Volume, Node^.Resource, Offset, Length, Buffer);
end;

function HfsReadFile(Node: PNode; Offset: QWord; Buffer: Pointer; ByteCount: QWord;
  out BytesRead: QWord): TFileSystemStatus;
var
  HfsNode: PHfsNode;
begin
  BytesRead := 0;
  HfsNode := PHfsNode(Node);
  if Node^.Information.Kind = NodeKindDirectory then
    Exit(StatusIsADirectory);
  if Node^.Information.Kind = NodeKindOther then
    Exit(StatusUnsupported);
  if HfsNode^.IsCompressed then
  begin
    if HfsNode^.CompressionUnsupported then
      Exit(StatusUnsupported);
    Exit(ReadCompressed(HfsNode^.Compression, Offset, PByte(Buffer), ByteCount, BytesRead, @ReadResourceForkOf,
      HfsNode));
  end;
  if Offset >= HfsNode^.Data.LogicalSize then
    Exit(StatusSuccess);
  if ByteCount > HfsNode^.Data.LogicalSize - Offset then
    ByteCount := HfsNode^.Data.LogicalSize - Offset;
  Result := ReadForkBytes(Node^.Volume, HfsNode^.Data, Offset, ByteCount, PByte(Buffer));
  if Result = StatusSuccess then
    BytesRead := ByteCount;
end;

function HfsReadSymbolicLink(Node: PNode; Target: PChar; Capacity: PtrUInt): TFileSystemStatus;
begin
  Result := ReadLinkTarget(Node^.Volume, PHfsNode(Node), Target, Capacity);
end;

procedure HfsReleaseNode(Node: PNode);
begin
  FreeNode(PHfsNode(Node));
end;

function HfsGetFreeSpace(Volume: PVolume; out FreeBytes: QWord): TFileSystemStatus;
var
  Hfs: PHfsVolume;
begin
  Hfs := HfsDataOf(Volume);
  FreeBytes := QWord(Hfs^.FreeBlocks) shl Hfs^.BlockShift;
  Result := StatusSuccess;
end;

{ --- Mounting -------------------------------------------------------------- }

function HfsProbe(Device: PBlockDevice): Boolean;
var
  Location: THfsLocation;
  Header: TVolumeHeader;
begin
  Result := LocateVolume(Device, Location, Header);
end;

procedure ReleaseVolumeData(Volume: PVolume);
var
  Hfs: PHfsVolume;
begin
  Hfs := HfsDataOf(Volume);
  if Hfs = nil then
    Exit;
  CloseJournal(Volume);
  ClearPendingBlocks(Hfs^.Pending);
  FreeFork(Hfs^.Catalog.Fork);
  FreeFork(Hfs^.Extents.Fork);
  FreeFork(Hfs^.Attributes.Fork);
  FreeFork(Hfs^.Allocation);
  FreeKernelMemory(Hfs);
  Volume^.DriverData := nil;
end;

function ShiftOf(Value: QWord): Byte;
begin
  Result := 0;
  while (QWord(1) shl Result) < Value do
    Inc(Result);
end;

{ Sets up a special file's fork from the volume header (its extents
  past the first eight from the extents overflow file). }
function LoadSpecialFork(Volume: PVolume; var Fork: THfsFork; FileId: LongWord; constref Data: TForkData): TFileSystemStatus;
var
  Hfs: PHfsVolume;
begin
  Hfs := HfsDataOf(Volume);
  InitializeFork(Fork, FileId, ForkData);
  if not TakeForkRecord(Fork, Data) then
    Exit(StatusCorrupted);
  if FileId = ExtentsFileId then
  begin
    if ForkMappedBlocks(Fork) < Fork.TotalBlocks then
      Exit(StatusCorrupted);
  end
  else
  begin
    Result := LoadOverflowExtents(Volume, Fork);
    if Result <> StatusSuccess then
      Exit;
  end;
  if Fork.LogicalSize > QWord(Fork.TotalBlocks) shl Hfs^.BlockShift then
    Exit(StatusCorrupted);
  Result := StatusSuccess;
end;

function LoadTrees(Volume: PVolume): TFileSystemStatus;
var
  Hfs: PHfsVolume;
begin
  Hfs := HfsDataOf(Volume);
  Hfs^.Extents.Kind := TreeExtents;
  Hfs^.Catalog.Kind := TreeCatalog;
  Hfs^.Attributes.Kind := TreeAttributes;
  Result := LoadSpecialFork(Volume, Hfs^.Extents.Fork, ExtentsFileId, Hfs^.Header.ExtentsFile);
  if Result = StatusSuccess then
    Result := LoadTreeHeader(Volume, Hfs^.Extents);
  if Result = StatusSuccess then
    Result := LoadSpecialFork(Volume, Hfs^.Catalog.Fork, CatalogFileId, Hfs^.Header.CatalogFile);
  if Result = StatusSuccess then
    Result := LoadTreeHeader(Volume, Hfs^.Catalog);
  if (Result = StatusSuccess) and (BigEndian32(Hfs^.Header.AttributesFile.TotalBlocks) > 0) then
  begin
    Result := LoadSpecialFork(Volume, Hfs^.Attributes.Fork, AttributesFileId, Hfs^.Header.AttributesFile);
    if Result = StatusSuccess then
      Result := LoadTreeHeader(Volume, Hfs^.Attributes);
    Hfs^.HasAttributes := Result = StatusSuccess;
  end;
  if Result = StatusSuccess then
    Result := LoadSpecialFork(Volume, Hfs^.Allocation, AllocationFileId, Hfs^.Header.AllocationFile);
  if (Result = StatusSuccess) and (Hfs^.Allocation.LogicalSize < (QWord(Hfs^.TotalBlocks) + 7) div 8) then
    Result := StatusCorrupted;
  if Result <> StatusSuccess then
    Exit;
  { HFSX names compare by their units when the catalog says so; HFS+
    always folds case. }
  Hfs^.CaseSensitive := Hfs^.IsHfsx and (Hfs^.Catalog.KeyCompareType = KeyCompareBinary);
end;

{ The volume's name: the name of the root folder, in its thread. }
procedure LoadVolumeLabel(Volume: PVolume);
var
  Entry: PCatalogEntry;
  Thread: PCatalogThread;
  Units: array[0..254] of Word;
  Count, Index: LongWord;
begin
  Entry := PCatalogEntry(AllocateKernelMemory(SizeOf(TCatalogEntry)));
  if Entry = nil then
    Exit;
  if (FindCatalogEntry(Volume, RootFolderId, nil, 0, Entry^) = StatusSuccess) and
     (Entry^.RecordType = RecordFolderThread) then
  begin
    Thread := PCatalogThread(@Entry^.Data[0]);
    Count := BigEndian16(Thread^.NameLength);
    if (Count <= 255) and (SizeOf(TCatalogThread) + 2 * Count <= Entry^.DataLength) then
    begin
      for Index := 1 to Count do
        Units[Index - 1] := ReadBigEndian16(@Entry^.Data[SizeOf(TCatalogThread) + 2 * (Index - 1)]);
      NameToUtf8(@Units[0], Count, @Volume^.VolumeLabel[0], VolumeLabelLength);
    end;
  end;
  FreeKernelMemory(Entry);
end;

function LoadRoot(Volume: PVolume): TFileSystemStatus;
var
  Entry: PCatalogEntry;
  Root: PHfsNode;
begin
  Entry := PCatalogEntry(AllocateKernelMemory(SizeOf(TCatalogEntry)));
  if Entry = nil then
    Exit(StatusOutOfMemory);
  Result := FindCatalogEntryById(Volume, RootFolderId, Entry^);
  if Result = StatusNotFound then
    Result := StatusCorrupted;
  if (Result = StatusSuccess) and (Entry^.RecordType <> RecordFolder) then
    Result := StatusCorrupted;
  if Result = StatusSuccess then
    Result := BuildNode(Volume, Entry^, Root);
  FreeKernelMemory(Entry);
  if Result = StatusSuccess then
    Volume^.RootNode := @Root^.Common;
end;

procedure ReportReadOnly(Volume: PVolume);
begin
  DebugBeginMessage;
  DebugWriteTag('fs');
  DebugWrite(@Volume^.Name[0]);
  DebugWrite(': HFS+ volume ');
  DebugWrite(WriteRefusalText(HfsDataOf(Volume)^.WriteRefusal));
  DebugWriteLine('; mounted read-only');
  DebugEndMessage;
end;

{ Why the volume may not be written, from its header and journal. }
function FindWriteRefusal(Volume: PVolume; InWrapper: Boolean; JournalUsable: Boolean): LongWord;
var
  Hfs: PHfsVolume;
  Attributes: LongWord;
begin
  Hfs := HfsDataOf(Volume);
  Attributes := BigEndian32(Hfs^.Header.Attributes);
  if InWrapper then
    Exit(WriteRefusedWrapper);
  if (Attributes and (VolumeSoftwareLockBit or VolumeHardwareLockBit)) <> 0 then
    Exit(WriteRefusedLocked);
  if (Attributes and VolumeJournaledBit) <> 0 then
  begin
    if not JournalUsable then
      Exit(WriteRefusedJournal);
  end
  else if ((Attributes and VolumeUnmountedBit) = 0) or ((Attributes and VolumeInconsistentBit) <> 0) then
    Exit(WriteRefusedDirty);
  if (Attributes and VolumeInconsistentBit) <> 0 then
    Exit(WriteRefusedDirty);
  Result := WriteAllowed;
end;

{ Opens the journal of a journaled volume and replays it: onto the disk
  when Writable, else into memory. False (leaving the volume as it is)
  when it cannot be used. }
function SettleJournal(Volume: PVolume; Writable: Boolean): Boolean;
var
  Hfs: PHfsVolume;
  Status: TFileSystemStatus;
begin
  Hfs := HfsDataOf(Volume);
  Result := True;
  if (BigEndian32(Hfs^.Header.Attributes) and VolumeJournaledBit) = 0 then
    Exit;
  Status := OpenJournal(Volume);
  if Status <> StatusSuccess then
    Exit(False);
  Hfs^.Pending.UnitSize := PHfsJournal(Hfs^.Journal)^.HeaderSize;
  if not JournalHasTransactions(Volume) then
    Exit;
  Status := ReplayJournal(Volume, not Writable);
  if Status <> StatusSuccess then
  begin
    ClearPendingBlocks(Hfs^.Pending);
    Exit(False);
  end;
  { The volume header may be among what was replayed. }
  if not ReadVolumeBytes(Volume, Hfs^.VolumeStart + VolumeHeaderOffset, SizeOf(Hfs^.Header), @Hfs^.Header) then
    Exit(False);
end;

{ The volume's geometry from its header, if the header is sound. }
function TakeGeometry(Volume: PVolume): Boolean;
var
  Hfs: PHfsVolume;
begin
  Hfs := HfsDataOf(Volume);
  if not HeaderIsSound(Hfs^.Header, Hfs^.VolumeBytes) then
    Exit(False);
  Hfs^.IsHfsx := BigEndian16(Hfs^.Header.Signature) = SignatureHfsx;
  Hfs^.BlockSize := BigEndian32(Hfs^.Header.BlockSize);
  Hfs^.BlockShift := ShiftOf(Hfs^.BlockSize);
  Hfs^.TotalBlocks := BigEndian32(Hfs^.Header.TotalBlocks);
  Hfs^.FreeBlocks := BigEndian32(Hfs^.Header.FreeBlocks);
  Hfs^.NextAllocationHint := BigEndian32(Hfs^.Header.NextAllocation);
  Result := True;
end;

function HfsMount(Volume: PVolume): TFileSystemStatus;
var
  Location: THfsLocation;
  Header: TVolumeHeader;
  Hfs: PHfsVolume;
  JournalUsable: Boolean;
begin
  if not LocateVolume(Volume^.Device, Location, Header) then
    Exit(StatusCorrupted);
  Hfs := PHfsVolume(AllocateZeroedKernelMemory(SizeOf(THfsVolume)));
  if Hfs = nil then
    Exit(StatusOutOfMemory);
  Volume^.DriverData := Hfs;
  Hfs^.VolumeStart := Location.VolumeStart;
  Hfs^.VolumeBytes := Location.VolumeBytes;
  Hfs^.Header := Header;
  Hfs^.Pending.UnitSize := 512;
  Hfs^.WriteRefusal := WriteAllowed;

  { The journal is found through the header as it is; the header the
    journal held is checked again. }
  if not TakeGeometry(Volume) then
  begin
    ReleaseVolumeData(Volume);
    Exit(StatusCorrupted);
  end;
  JournalUsable := SettleJournal(Volume, not Volume^.IsReadOnly and not Location.InWrapper);
  if not JournalUsable then
    CloseJournal(Volume);
  if not TakeGeometry(Volume) then
  begin
    ReleaseVolumeData(Volume);
    Exit(StatusCorrupted);
  end;
  Volume^.TotalBytes := QWord(Hfs^.TotalBlocks) shl Hfs^.BlockShift;
  if Hfs^.IsHfsx then
    CopyText(@Volume^.TypeName[0], 'hfsx', FileSystemTypeNameLength)
  else
    CopyText(@Volume^.TypeName[0], 'hfsplus', FileSystemTypeNameLength);

  Result := LoadTrees(Volume);
  if Result = StatusSuccess then
    Result := FindPrivateFolders(Volume);
  if Result = StatusSuccess then
    Result := LoadRoot(Volume);
  if Result <> StatusSuccess then
  begin
    ReleaseVolumeData(Volume);
    Exit;
  end;
  LoadVolumeLabel(Volume);

  Hfs^.WriteRefusal := FindWriteRefusal(Volume, Location.InWrapper, JournalUsable);
  if (Hfs^.WriteRefusal <> WriteAllowed) and not Volume^.IsReadOnly then
  begin
    Volume^.IsReadOnly := True;
    ReportReadOnly(Volume);
  end;
  if not Volume^.IsReadOnly then
  begin
    Result := StartWriting(Volume);
    if Result <> StatusSuccess then
    begin
      HfsUnmountNodes(Volume);
      ReleaseVolumeData(Volume);
    end;
  end;
end;

{ Remounting writable: the volume must still be safe to write; a
  journal replayed into memory goes onto the disk now. }
function HfsPrepareForWriting(Volume: PVolume): TFileSystemStatus;
var
  Hfs: PHfsVolume;
  Location: THfsLocation;
  Header: TVolumeHeader;
  JournalUsable: Boolean;
begin
  Hfs := HfsDataOf(Volume);
  if not LocateVolume(Volume^.Device, Location, Header) then
    Exit(StatusCorrupted);
  JournalUsable := True;
  if Hfs^.Journal <> nil then
  begin
    ClearPendingBlocks(Hfs^.Pending);
    CloseJournal(Volume);
    Hfs^.Header := Header;
    JournalUsable := SettleJournal(Volume, not Location.InWrapper);
    if not JournalUsable then
      CloseJournal(Volume);
    if not TakeGeometry(Volume) then
      Exit(StatusCorrupted);
  end
  else if (BigEndian32(Header.Attributes) and VolumeJournaledBit) <> 0 then
    JournalUsable := False;
  Hfs^.WriteRefusal := FindWriteRefusal(Volume, Location.InWrapper, JournalUsable);
  if Hfs^.WriteRefusal <> WriteAllowed then
  begin
    ReportReadOnly(Volume);
    Exit(StatusReadOnly);
  end;
  Result := StartWriting(Volume);
end;

procedure HfsUnmount(Volume: PVolume);
begin
  if not Volume^.IsReadOnly then
    StopWriting(Volume);
  HfsUnmountNodes(Volume);
  ReleaseVolumeData(Volume);
end;

function HfsPlusFileSystemDriver: PFileSystemDriver;
begin
  Driver.Name := 'HFSPlus';
  Driver.Probe := @HfsProbe;
  Driver.Mount := @HfsMount;
  Driver.Unmount := @HfsUnmount;
  Driver.Lookup := @HfsLookup;
  Driver.ReadDirectory := @HfsReadDirectory;
  Driver.ReadFile := @HfsReadFile;
  Driver.ReadSymbolicLink := @HfsReadSymbolicLink;
  Driver.ReleaseNode := @HfsReleaseNode;
  Driver.CreateNode := @HfsCreateNode;
  Driver.WriteFile := @HfsWriteFile;
  Driver.SetFileSize := @HfsSetFileSize;
  Driver.RemoveNode := @HfsRemoveNode;
  Driver.RenameNode := @HfsRenameNode;
  Driver.Sync := @HfsSync;
  Driver.SetAttributes := @HfsSetAttributes;
  Driver.CreateHardLink := @HfsCreateHardLink;
  Driver.GetFreeSpace := @HfsGetFreeSpace;
  Driver.RemoveOpenNode := @HfsRemoveOpenNode;
  Driver.FinishRemoval := @HfsFinishRemoval;
  Driver.BeginAtomicChange := @HfsBeginAtomicChange;
  Driver.EndAtomicChange := @HfsEndAtomicChange;
  Driver.TrimFreeSpace := @HfsTrimFreeSpace;
  Driver.PrepareForWriting := @HfsPrepareForWriting;
  Driver.IsReadOnlyByDefault := True;
  Result := @Driver;
end;

end.
