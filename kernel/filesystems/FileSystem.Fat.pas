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
  FAT12, FAT16 and FAT32 file system driver.

  The FAT variant is decided purely by the number of data clusters, as
  the specification requires. Files and directories are chains of
  clusters linked through the allocation table; directories hold 32-byte
  records, with long file names (VFAT) in extra records in front of the
  short 8.3 record.

  Lookups ignore letter case, like every FAT implementation.

  The work is split over several units:
    FileSystem.Fat.Structures   on-disk records
    FileSystem.Fat.BootSector   the boot sector, its layout and backup
    FileSystem.Fat.Names        short and long names
    FileSystem.Fat.Volume       allocation table, clusters, directories
    FileSystem.Fat.Write        creating, writing, removing, renaming
    FileSystem.Fat.Attributes   read-only flag, times, free space
    FileSystem.Fat              (this unit) probing, mounting, reading
}
unit FileSystem.Fat;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types;

function FatFileSystemDriver: PFileSystemDriver;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Runtime.Unicode,
  Memory.KernelHeap,
  Io.BlockDevice,
  Io.BlockCache,
  FileSystem.Fat.Structures,
  FileSystem.Fat.BootSector,
  FileSystem.Fat.Names,
  FileSystem.Fat.Volume,
  FileSystem.Fat.Write,
  FileSystem.Fat.Attributes;

var
  Driver: TFileSystemDriver;

{ --- Reading --------------------------------------------------------- }

function FatLookup(Directory: PNode; Name: PChar; out Found: PNode): TFileSystemStatus;
var
  Cursor: TDirectoryCursor;
  Reader: TDirectoryReader;
  Entry: TFatEntry;
  Node: PFatNode;
begin
  Found := nil;
  Cursor.Position := 0;
  Cursor.Extra := 0;
  StartDirectoryReading(Reader, PFatNode(Directory));
  repeat
    Result := NextEntryThrough(Reader, Cursor, Entry);
    if Result = StatusEndOfDirectory then
      Exit(StatusNotFound);
    if Result <> StatusSuccess then
      Exit;
  until NamesAreEqualIgnoringCase(@Entry.Name[0], Name);

  Node := CreateNodeFromEntry(Directory^.Volume, Entry);
  if Node = nil then
    Exit(StatusOutOfMemory);
  Found := @Node^.Common;
end;

function FatReadDirectory(Directory: PNode; var Cursor: TDirectoryCursor;
  out Entry: TDirectoryEntry): TFileSystemStatus;
var
  FatEntry: TFatEntry;
begin
  Result := NextEntry(PFatNode(Directory), Cursor, FatEntry);
  if Result <> StatusSuccess then
    Exit;
  CopyText(@Entry.Name[0], @FatEntry.Name[0], MaximumNameBytes);
  if (FatEntry.DirectoryRecord.Attributes and AttributeDirectory) <> 0 then
    Entry.Kind := NodeKindDirectory
  else
    Entry.Kind := NodeKindFile;
  Entry.NodeNumber := FatEntry.EntryOffset;
end;

function FatReadFile(Node: PNode; Offset: QWord; Buffer: Pointer; ByteCount: QWord;
  out BytesRead: QWord): TFileSystemStatus;
var
  FatNode: PFatNode;
  Fat: PFatVolume;
  FileSize: QWord;
  Destination: PByte;
  Cluster: LongWord;
  OffsetInCluster: QWord;
  ChunkBytes: QWord;
begin
  BytesRead := 0;
  FatNode := PFatNode(Node);
  Fat := FatVolumeOf(Node);
  FileSize := Node^.Information.SizeInBytes;
  if Offset >= FileSize then
    Exit(StatusSuccess);
  if ByteCount > FileSize - Offset then
    ByteCount := FileSize - Offset;

  Destination := PByte(Buffer);
  while ByteCount > 0 do
  begin
    Result := FindClusterOfChain(FatNode, LongWord(Offset div Fat^.BytesPerCluster), Cluster);
    if Result = StatusEndOfDirectory then
      Exit(StatusCorrupted); { chain shorter than the file size says }
    if Result <> StatusSuccess then
      Exit;

    OffsetInCluster := Offset mod Fat^.BytesPerCluster;
    ChunkBytes := Fat^.BytesPerCluster - OffsetInCluster;
    if ChunkBytes > ByteCount then
      ChunkBytes := ByteCount;

    if not VolumeRead(Node^.Volume, ClusterOffset(Fat, Cluster) + OffsetInCluster, ChunkBytes,
      Destination) then
      Exit(StatusIoError);

    Destination := Destination + ChunkBytes;
    Offset := Offset + ChunkBytes;
    ByteCount := ByteCount - ChunkBytes;
    BytesRead := BytesRead + ChunkBytes;
  end;
  Result := StatusSuccess;
end;

procedure FatReleaseNode(Node: PNode);
begin
  FreeKernelMemory(Node);
end;

{ --- Mounting -------------------------------------------------------- }

function FatProbe(Device: PBlockDevice): Boolean;
var
  Chosen: TChosenBootSector;
begin
  Result := ChooseBootSector(Device, Chosen) = StatusSuccess;
end;

procedure CopyLabel(const Source: array of Char; var Destination: array of Char);
var
  Length: Integer;
  Index: Integer;
begin
  Length := 11;
  while (Length > 0) and (Source[Length - 1] = ' ') do
    Dec(Length);
  for Index := 0 to Length - 1 do
    Destination[Index] := Source[Index];
  Destination[Length] := #0;
  if TextIsEqual(@Destination[0], 'NO NAME') then
    Destination[0] := #0;
end;

{ The authoritative label is the volume ID record in the root directory. }
procedure ReadLabelFromRootDirectory(Volume: PVolume; Root: PFatNode);
var
  Index: QWord;
  DirectoryRecord: TDirectoryRecord;
  RawLabel: array[0..10] of Char;
  LabelText: array[0..11] of Char;
  CharacterIndex: Integer;
begin
  Index := 0;
  while ReadDirectoryRecord(Root, Index, DirectoryRecord) = StatusSuccess do
  begin
    if DirectoryRecord.Name[0] = EntryEndOfDirectory then
      Exit;
    if (DirectoryRecord.Name[0] <> EntryDeleted) and not RecordIsLongNamePart(DirectoryRecord) and
       ((DirectoryRecord.Attributes and AttributeVolumeId) <> 0) then
    begin
      for CharacterIndex := 0 to 10 do
        RawLabel[CharacterIndex] := Char(DirectoryRecord.Name[CharacterIndex]);
      CopyLabel(RawLabel, LabelText);
      CopyText(@Volume^.VolumeLabel[0], @LabelText[0], VolumeLabelLength);
      Exit;
    end;
    Inc(Index);
  end;
end;

function FatMount(Volume: PVolume): TFileSystemStatus;
var
  Chosen: TChosenBootSector;
  Fat: PFatVolume;
  LabelText: array[0..11] of Char;
  Root: PFatNode;
begin
  Result := ChooseBootSector(Volume^.Device, Chosen);
  if Result <> StatusSuccess then
    Exit;

  Fat := PFatVolume(AllocateZeroedKernelMemory(SizeOf(TFatVolume)));
  if Fat = nil then
    Exit(StatusOutOfMemory);
  if not LayOutVolume(Fat, Chosen.BootSector, 0) then
  begin
    FreeKernelMemory(Fat);
    Exit(StatusCorrupted);
  end;

  Volume^.DriverData := Fat;
  Volume^.TotalBytes := Fat^.TotalBytes;
  Volume^.UsedBackupBootSector := Chosen.SectorNumber <> 0;
  Fat^.BootSectorNumber := Chosen.SectorNumber;

  case Fat^.Variant of
    FatVariant12:
      begin
        CopyText(@Volume^.TypeName[0], 'fat12', FileSystemTypeNameLength);
        CopyLabel(Chosen.BootSector.VolumeLabel16, LabelText);
      end;
    FatVariant16:
      begin
        CopyText(@Volume^.TypeName[0], 'fat16', FileSystemTypeNameLength);
        CopyLabel(Chosen.BootSector.VolumeLabel16, LabelText);
      end;
  else
    begin
      CopyText(@Volume^.TypeName[0], 'fat32', FileSystemTypeNameLength);
      CopyLabel(Chosen.BootSector.VolumeLabel32, LabelText);
    end;
  end;
  CopyText(@Volume^.VolumeLabel[0], @LabelText[0], VolumeLabelLength);

  { Allocation needs to know how much space is free. }
  if not Volume^.IsReadOnly then
  begin
    Result := CountFreeClusters(Volume);
    if Result <> StatusSuccess then
    begin
      FreeKernelMemory(Fat);
      Volume^.DriverData := nil;
      Exit;
    end;
    { Mounted from the copy: the main boot sector is made whole again
      (the copy is what the volume was formatted with, as Windows and
      fsck.fat keep it). }
    if Volume^.UsedBackupBootSector and
       not RepairMainBootSector(Volume, Chosen.SectorNumber, Fat^.BytesPerSector) then
    begin
      FreeKernelMemory(Fat);
      Volume^.DriverData := nil;
      Exit(StatusIoError);
    end;
  end;

  Root := CreateRootNode(Volume);
  if Root = nil then
  begin
    FreeKernelMemory(Fat);
    Volume^.DriverData := nil;
    Exit(StatusOutOfMemory);
  end;
  Volume^.RootNode := @Root^.Common;
  ReadLabelFromRootDirectory(Volume, Root);
  Result := StatusSuccess;
end;

{ Remounting writable: what mounting writable does. }
function FatPrepareForWriting(Volume: PVolume): TFileSystemStatus;
var
  Fat: PFatVolume;
begin
  Fat := PFatVolume(Volume^.DriverData);
  Result := CountFreeClusters(Volume);
  if (Result = StatusSuccess) and Volume^.UsedBackupBootSector and
     not RepairMainBootSector(Volume, Fat^.BootSectorNumber, Fat^.BytesPerSector) then
    Result := StatusIoError;
end;

procedure FatUnmount(Volume: PVolume);
begin
  FreeKernelMemory(Volume^.RootNode);
  FreeKernelMemory(Volume^.DriverData);
  Volume^.RootNode := nil;
  Volume^.DriverData := nil;
end;

function FatFileSystemDriver: PFileSystemDriver;
begin
  Driver.Name := 'FAT';
  Driver.Probe := @FatProbe;
  Driver.Mount := @FatMount;
  Driver.Unmount := @FatUnmount;
  Driver.Lookup := @FatLookup;
  Driver.ReadDirectory := @FatReadDirectory;
  Driver.ReadFile := @FatReadFile;
  Driver.ReadSymbolicLink := nil;
  Driver.ReleaseNode := @FatReleaseNode;
  Driver.CreateNode := @FatCreateNode;
  Driver.WriteFile := @FatWriteFile;
  Driver.SetFileSize := @FatSetFileSize;
  Driver.RemoveNode := @FatRemoveNode;
  Driver.RenameNode := @FatRenameNode;
  Driver.Sync := @FatSync;
  Driver.TrimFreeSpace := @TrimFreeClusters;
  Driver.PrepareForWriting := @FatPrepareForWriting;
  Driver.SetAttributes := @FatSetAttributes;
  Driver.GetFreeSpace := @FatGetFreeSpace;
  Driver.RemoveOpenNode := @FatRemoveOpenNode;
  Driver.HasNoOwners := True;
  Driver.FinishRemoval := @FatFinishRemoval;
  Result := @Driver;
end;

end.
