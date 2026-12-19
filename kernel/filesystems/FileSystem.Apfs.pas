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
  The APFS driver (apfs), read-only, written from Apple's "Apple File
  System Reference".

  Mounting finds the newest valid checkpoint (the container superblock
  with the highest transaction in the checkpoint descriptor area whose
  checksum holds), the container's object map and its volumes. A device
  is one volume to the VFS, so one of the container's volumes is
  mounted: the first data volume (the Mac's user data), else the first
  without a role, else the first of any role, passing over encrypted
  ones (FileVault: unlocking them is not supported) - the others are
  listed in the log. Fusion containers (two devices) are refused.

  Reads: directories (names hashed or not, normalization- and case-
  insensitive or not), files (sparse, cloned), files the Mac compressed
  (zlib, LZVN, LZFSE, stored; FileSystem.Decmpfs), symbolic links, hard
  links, owners and modes, sealed volumes' extents. Snapshots are not
  shown.

  Writing is not supported: copy-on-write B-trees, the space manager,
  checkpoints and the object maps' transactions are not written. The
  driver is read-only by default (FileSystem.WritePolicy, name apfs) and
  stays read-only when writing is allowed: a writable mount or remount
  is refused with that reason.
}
unit FileSystem.Apfs;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types;

function ApfsFileSystemDriver: PFileSystemDriver;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Memory.KernelHeap,
  Io.BlockDevice,
  Debug.Output,
  FileSystem.Decmpfs,
  FileSystem.Apfs.Structures,
  FileSystem.Apfs.Trees,
  FileSystem.Apfs.Records;

var
  Driver: TFileSystemDriver;

procedure Report(Volume: PVolume; Text: PChar; Name: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('fs');
  DebugWrite(@Volume^.Name[0]);
  DebugWrite(': APFS ');
  if Name = nil then
    DebugWriteLine(Text)
  else
  begin
    DebugWrite(Text);
    DebugWrite(' ');
    DebugWriteLine(Name);
  end;
  DebugEndMessage;
end;

{ --- Nodes ------------------------------------------------------------------- }

function ApfsLookup(Directory: PNode; Name: PChar; out Found: PNode): TFileSystemStatus;
var
  Id: QWord;
  Node: PApfsNode;
begin
  Found := nil;
  if Directory^.Information.Kind <> NodeKindDirectory then
    Exit(StatusNotADirectory);
  Result := FindName(Directory^.Volume, PApfsNode(Directory)^.InodeId, Name, Id);
  if Result = StatusSuccess then
    Result := LoadNode(Directory^.Volume, Id, Node);
  if Result = StatusSuccess then
    Found := @Node^.Common;
end;

function ApfsReadDirectory(Directory: PNode; var Cursor: TDirectoryCursor;
  out Entry: TDirectoryEntry): TFileSystemStatus;
begin
  Result := NextEntry(Directory^.Volume, PApfsNode(Directory)^.InodeId, Cursor, Entry);
end;

function ApfsReadFile(Node: PNode; Offset: QWord; Buffer: Pointer; ByteCount: QWord;
  out BytesRead: QWord): TFileSystemStatus;
var
  ApfsNode: PApfsNode;
begin
  BytesRead := 0;
  ApfsNode := PApfsNode(Node);
  if Node^.Information.Kind = NodeKindDirectory then
    Exit(StatusIsADirectory);
  if Node^.Information.Kind <> NodeKindFile then
    Exit(StatusUnsupported);
  if ApfsNode^.IsCompressed then
  begin
    if ApfsNode^.CompressionUnsupported then
      Exit(StatusUnsupported);
    Exit(ReadCompressed(ApfsNode^.Compression, Offset, PByte(Buffer), ByteCount, BytesRead, @ReadResourceFork,
      ApfsNode));
  end;
  if Offset >= ApfsNode^.StreamSize then
    Exit(StatusSuccess);
  if ByteCount > ApfsNode^.StreamSize - Offset then
    ByteCount := ApfsNode^.StreamSize - Offset;
  Result := ReadStream(Node^.Volume, ApfsNode^.StreamId, ApfsNode^.StreamSize, Offset, PByte(Buffer), ByteCount);
  if Result = StatusSuccess then
    BytesRead := ByteCount;
end;

function ApfsReadSymbolicLink(Node: PNode; Target: PChar; Capacity: PtrUInt): TFileSystemStatus;
begin
  Result := ReadLinkTarget(PApfsNode(Node), Target, Capacity);
end;

procedure ApfsReleaseNode(Node: PNode);
begin
  FreeNode(PApfsNode(Node));
end;

function ApfsGetFreeSpace(Volume: PVolume; out FreeBytes: QWord): TFileSystemStatus;
begin
  FreeBytes := ApfsDataOf(Volume)^.FreeBytes;
  Result := StatusSuccess;
end;

{ --- The container ----------------------------------------------------------------- }

function BlockSizeIsSound(Size: LongWord): Boolean;
begin
  Result := (Size >= MinimumBlockSize) and (Size <= MaximumBlockSize) and ((Size and (Size - 1)) = 0);
end;

{ Reads the container superblock copy at block 0 (Buffer: room for the
  largest block). }
function ReadFirstSuperblock(Device: PBlockDevice; Buffer: PByte): Boolean;
var
  Superblock: PContainerSuperblock;
  Volume: TVolume;
begin
  ZeroMemory(@Volume, SizeOf(Volume));
  Volume.Device := Device;
  Result := False;
  if not VolumeRead(@Volume, 0, MinimumBlockSize, Buffer) then
    Exit;
  Superblock := PContainerSuperblock(Buffer);
  if (Superblock^.Magic <> ContainerMagic) or not BlockSizeIsSound(Superblock^.BlockSize) then
    Exit;
  if (Superblock^.BlockSize > MinimumBlockSize) and
     not VolumeRead(@Volume, 0, Superblock^.BlockSize, Buffer) then
    Exit;
  Result := ObjectChecksumIsValid(Buffer, Superblock^.BlockSize) and
    ((Superblock^.Header.ObjectType and ObjectTypeMask) = ObjectTypeContainer);
end;

function ApfsProbe(Device: PBlockDevice): Boolean;
var
  Buffer: PByte;
begin
  Buffer := PByte(AllocateKernelMemory(MaximumBlockSize));
  if Buffer = nil then
    Exit(False);
  Result := ReadFirstSuperblock(Device, Buffer);
  FreeKernelMemory(Buffer);
end;

{ Copies into Best the container superblock of the newest checkpoint
  in the descriptor area (Best starts as block 0's copy). }
procedure FindNewestCheckpoint(Volume: PVolume; Best: PByte; Scratch: PByte);
var
  First: PContainerSuperblock;
  Candidate: PContainerSuperblock;
  BlockSize: LongWord;
  Index: LongWord;
  Base, Count: QWord;
begin
  First := PContainerSuperblock(Best);
  BlockSize := First^.BlockSize;
  { TODO: a descriptor area kept as a B-tree (never seen in practice). }
  if (First^.DescriptorBlocks and CheckpointAreaIsTree) <> 0 then
    Exit;
  Base := First^.DescriptorBase;
  Count := First^.DescriptorBlocks;
  if (Count = 0) or (Base = 0) or (Base >= First^.BlockCount) or (Count > First^.BlockCount - Base) then
    Exit;
  for Index := 1 to Count do
  begin
    if ReadObject(Volume, BlockSize, Base + Index - 1, Scratch, ObjectTypeContainer) <> StatusSuccess then
      Continue;
    Candidate := PContainerSuperblock(Scratch);
    if (Candidate^.Magic <> ContainerMagic) or (Candidate^.BlockSize <> BlockSize) or
       (Candidate^.BlockCount <> First^.BlockCount) then
      Continue;
    if Candidate^.Header.TransactionId > PContainerSuperblock(Best)^.Header.TransactionId then
      CopyMemory(Best, Scratch, BlockSize);
  end;
end;

{ The free space, from the space manager the checkpoint's maps place. }
function FindFreeBytes(Volume: PVolume; Superblock: PContainerSuperblock; Scratch: PByte): QWord;
var
  BlockSize: LongWord;
  Index, Entry: LongWord;
  Map: PCheckpointMap;
  Mapping: PCheckpointMapping;
  Manager: PSpaceManager;
begin
  Result := 0;
  BlockSize := Superblock^.BlockSize;
  if (Superblock^.DescriptorBlocks and CheckpointAreaIsTree) <> 0 then
    Exit;
  for Index := 1 to Superblock^.DescriptorBlocks do
  begin
    if ReadObject(Volume, BlockSize, Superblock^.DescriptorBase + Index - 1, Scratch,
      ObjectTypeCheckpointMap) <> StatusSuccess then
      Continue;
    Map := PCheckpointMap(Scratch);
    if Map^.Header.TransactionId <> Superblock^.Header.TransactionId then
      Continue;
    if QWord(Map^.Count) * SizeOf(TCheckpointMapping) + SizeOf(TCheckpointMap) > BlockSize then
      Continue;
    for Entry := 1 to Map^.Count do
    begin
      Mapping := PCheckpointMapping(Scratch + SizeOf(TCheckpointMap) + (Entry - 1) * SizeOf(TCheckpointMapping));
      if Mapping^.ObjectId <> Superblock^.SpaceManagerId then
        Continue;
      if ReadObject(Volume, BlockSize, Mapping^.Address, Scratch, ObjectTypeSpaceManager) <> StatusSuccess then
        Exit;
      Manager := PSpaceManager(Scratch);
      Result := (Manager^.Devices[0].FreeCount + Manager^.Devices[1].FreeCount) * BlockSize;
      Exit;
    end;
  end;
end;

{ How much a volume is wanted (higher first); -1: not mountable. }
function VolumePreference(Superblock: PVolumeSuperblock): LongInt;
begin
  if (Superblock^.Flags and VolumeFlagUnencrypted) = 0 then
    Exit(-1);
  case Superblock^.Role of
    VolumeRoleData: Result := 4;
    VolumeRoleNone: Result := 3;
    VolumeRoleUser: Result := 2;
  else
    Result := 1;
  end;
end;

type
  TMountState = record
    Container: PContainerSuperblock;
    Chosen: PVolumeSuperblock;
    Scratch: PByte;
    ContainerMapRoot: QWord;
    EncryptedCount: LongInt;
  end;

{ The root of the object map at block Address. }
function ObjectMapRoot(Volume: PVolume; BlockSize: LongWord; Address: QWord; Scratch: PByte;
  out Root: QWord): TFileSystemStatus;
begin
  Root := 0;
  Result := ReadObject(Volume, BlockSize, Address, Scratch, ObjectTypeObjectMap);
  if Result <> StatusSuccess then
    Exit;
  if (PObjectMap(Scratch)^.TreeType and ObjectStorageMask) <> ObjectPhysical then
    Exit(StatusCorrupted);
  Root := PObjectMap(Scratch)^.TreeId;
end;

{ Chooses the volume to mount among the container's. }
function ChooseVolume(Volume: PVolume; var State: TMountState): TFileSystemStatus;
var
  BlockSize: LongWord;
  Index: LongWord;
  Address: QWord;
  Candidate: PVolumeSuperblock;
  Preference, BestPreference: LongInt;
  Count: LongWord;
begin
  BlockSize := State.Container^.BlockSize;
  BestPreference := -1;
  Count := State.Container^.MaximumFileSystems;
  if Count > MaximumVolumes then
    Count := MaximumVolumes;
  for Index := 1 to Count do
  begin
    if State.Container^.FileSystemIds[Index - 1] = 0 then
      Continue;
    if LookUpObject(Volume, BlockSize, State.ContainerMapRoot, State.Container^.FileSystemIds[Index - 1],
      State.Container^.Header.TransactionId, Address) <> StatusSuccess then
      Continue;
    if ReadObject(Volume, BlockSize, Address, State.Scratch, ObjectTypeVolume) <> StatusSuccess then
      Continue;
    Candidate := PVolumeSuperblock(State.Scratch);
    if Candidate^.Magic <> VolumeMagic then
      Continue;
    Candidate^.Name[High(Candidate^.Name)] := #0;
    Preference := VolumePreference(Candidate);
    if Preference < 0 then
    begin
      Inc(State.EncryptedCount);
      Report(Volume, 'volume is encrypted (FileVault; unlocking is not supported), passed over:',
        @Candidate^.Name[0]);
      Continue;
    end;
    if Preference > BestPreference then
    begin
      if BestPreference >= 0 then
        Report(Volume, 'volume not mounted (one device, one volume):', @State.Chosen^.Name[0]);
      BestPreference := Preference;
      CopyMemory(State.Chosen, Candidate, SizeOf(TVolumeSuperblock));
    end
    else
      Report(Volume, 'volume not mounted (one device, one volume):', @Candidate^.Name[0]);
  end;
  if BestPreference >= 0 then
    Exit(StatusSuccess);
  if State.EncryptedCount > 0 then
    Exit(StatusAccessDenied);
  Result := StatusCorrupted;
end;

function SetUpVolume(Volume: PVolume; var State: TMountState): TFileSystemStatus;
var
  Apfs: PApfsVolume;
  Chosen: PVolumeSuperblock;
  MapRoot: QWord;
  Root: PApfsNode;
begin
  Apfs := ApfsDataOf(Volume);
  Chosen := State.Chosen;
  if (Chosen^.IncompatibleFeatures and not QWord(VolumeIncompatibleKnown)) <> 0 then
  begin
    Report(Volume, 'volume uses features this driver does not know:', @Chosen^.Name[0]);
    Exit(StatusUnsupported);
  end;
  Result := ObjectMapRoot(Volume, Apfs^.BlockSize, Chosen^.ObjectMapId, State.Scratch, MapRoot);
  if Result <> StatusSuccess then
    Exit;
  Apfs^.CaseInsensitive := (Chosen^.IncompatibleFeatures and VolumeIncompatibleCaseInsensitive) <> 0;
  Apfs^.HashedNames := (Chosen^.IncompatibleFeatures and
    (VolumeIncompatibleCaseInsensitive or VolumeIncompatibleNormalizationInsensitive)) <> 0;
  Apfs^.FileTree.Root := Chosen^.RootTreeId;
  Apfs^.FileTree.Physical := (Chosen^.RootTreeType and ObjectStorageMask) = ObjectPhysical;
  Apfs^.FileTree.ObjectMapRoot := MapRoot;
  Apfs^.FileTree.Transaction := Apfs^.Transaction;
  Apfs^.Sealed := (Chosen^.IncompatibleFeatures and VolumeIncompatibleSealed) <> 0;
  if Apfs^.Sealed then
  begin
    Apfs^.ExtentTree.Root := Chosen^.FileExtentTreeId;
    Apfs^.ExtentTree.Physical := True;
    Apfs^.ExtentTree.KeySize := SizeOf(TFileExtentTreeKey);
    Apfs^.ExtentTree.ValueSize := SizeOf(TFileExtentTreeValue);
    if Apfs^.ExtentTree.Root = 0 then
      Exit(StatusCorrupted);
  end;
  Result := LoadNode(Volume, RootDirectoryInode, Root);
  if Result <> StatusSuccess then
    Exit;
  if Root^.Common.Information.Kind <> NodeKindDirectory then
  begin
    FreeNode(Root);
    Exit(StatusCorrupted);
  end;
  Volume^.RootNode := @Root^.Common;
  CopyText(@Volume^.VolumeLabel[0], @Chosen^.Name[0], SizeOf(Volume^.VolumeLabel));
  Report(Volume, 'volume mounted:', @Chosen^.Name[0]);
end;

function ApfsMount(Volume: PVolume): TFileSystemStatus;
var
  Apfs: PApfsVolume;
  State: TMountState;
  Container: PContainerSuperblock;
begin
  ZeroMemory(@State, SizeOf(State));
  State.Container := PContainerSuperblock(AllocateKernelMemory(MaximumBlockSize));
  State.Chosen := PVolumeSuperblock(AllocateKernelMemory(SizeOf(TVolumeSuperblock)));
  State.Scratch := PByte(AllocateKernelMemory(MaximumBlockSize));
  Apfs := PApfsVolume(AllocateZeroedKernelMemory(SizeOf(TApfsVolume)));
  Result := StatusOutOfMemory;
  if (State.Container <> nil) and (State.Chosen <> nil) and (State.Scratch <> nil) and (Apfs <> nil) then
    Result := StatusSuccess;
  if (Result = StatusSuccess) and not ReadFirstSuperblock(Volume^.Device, PByte(State.Container)) then
    Result := StatusCorrupted;
  if Result = StatusSuccess then
  begin
    Volume^.DriverData := Apfs;
    Container := State.Container;
    Apfs^.BlockSize := Container^.BlockSize;
    Apfs^.BlockCount := Container^.BlockCount;
    if QWord(Apfs^.BlockCount) * Apfs^.BlockSize > BlockDeviceSizeInBytes(Volume^.Device) then
      Result := StatusCorrupted;
  end;
  if Result = StatusSuccess then
  begin
    FindNewestCheckpoint(Volume, PByte(Container), State.Scratch);
    Apfs^.Transaction := Container^.Header.TransactionId;
    if (Container^.IncompatibleFeatures and ContainerIncompatibleFusion) <> 0 then
    begin
      Report(Volume, 'container is a Fusion drive (two devices): not supported', nil);
      Result := StatusUnsupported;
    end
    else if (Container^.IncompatibleFeatures and not QWord(ContainerIncompatibleVersion1 or
      ContainerIncompatibleVersion2)) <> 0 then
    begin
      Report(Volume, 'container uses features this driver does not know', nil);
      Result := StatusUnsupported;
    end;
  end;
  if Result = StatusSuccess then
    Result := ObjectMapRoot(Volume, Apfs^.BlockSize, Container^.ObjectMapId, State.Scratch, State.ContainerMapRoot);
  if Result = StatusSuccess then
    Result := ChooseVolume(Volume, State);
  if Result = StatusAccessDenied then
    Report(Volume, 'container: every volume is encrypted (FileVault; unlocking is not supported)', nil);
  if Result = StatusSuccess then
  begin
    Apfs^.FreeBytes := FindFreeBytes(Volume, Container, State.Scratch);
    Result := SetUpVolume(Volume, State);
  end;
  if Result = StatusSuccess then
  begin
    CopyText(@Volume^.TypeName[0], 'apfs', FileSystemTypeNameLength);
    Volume^.TotalBytes := Apfs^.BlockCount * Apfs^.BlockSize;
    if not Volume^.IsReadOnly then
    begin
      Report(Volume, 'writing is not supported (this driver reads only); mounted read-only', nil);
      Volume^.IsReadOnly := True;
    end;
  end
  else
  begin
    FreeKernelMemory(Apfs);
    Volume^.DriverData := nil;
  end;
  FreeKernelMemory(State.Container);
  FreeKernelMemory(State.Chosen);
  FreeKernelMemory(State.Scratch);
end;

function ApfsPrepareForWriting(Volume: PVolume): TFileSystemStatus;
begin
  Report(Volume, 'writing is not supported (this driver reads only)', nil);
  Result := StatusReadOnly;
end;

procedure ApfsUnmount(Volume: PVolume);
begin
  if Volume^.RootNode <> nil then
    FreeNode(PApfsNode(Volume^.RootNode));
  Volume^.RootNode := nil;
  FreeKernelMemory(Volume^.DriverData);
  Volume^.DriverData := nil;
end;

function ApfsFileSystemDriver: PFileSystemDriver;
begin
  Driver.Name := 'APFS';
  Driver.Probe := @ApfsProbe;
  Driver.Mount := @ApfsMount;
  Driver.Unmount := @ApfsUnmount;
  Driver.Lookup := @ApfsLookup;
  Driver.ReadDirectory := @ApfsReadDirectory;
  Driver.ReadFile := @ApfsReadFile;
  Driver.ReadSymbolicLink := @ApfsReadSymbolicLink;
  Driver.ReleaseNode := @ApfsReleaseNode;
  Driver.GetFreeSpace := @ApfsGetFreeSpace;
  Driver.PrepareForWriting := @ApfsPrepareForWriting;
  Driver.IsReadOnlyByDefault := True;
  Result := @Driver;
end;

end.
