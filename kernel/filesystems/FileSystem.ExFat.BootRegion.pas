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
  The exFAT boot region: checking it and falling back to the backup.

  The main boot region is sectors 0 to 11: the boot sector, eight
  extended boot sectors, the OEM parameters, a reserved sector and a
  sector full of the region's checksum (over sectors 0 to 10, leaving
  out the volume flags and the percentage in use, which change while
  the volume is mounted). Sectors 12 to 23 are the backup region, the
  same twelve sectors.

  The main region is used if its boot sector carries the signature and
  the "EXFAT   " name, describes a layout that fits the device
  (BootSectorGeometryIsValid) and its checksum matches; otherwise the
  backup region is tried the same way, for each sector size from 512
  bytes to 4 KiB (its boot sector must give the size it was found at).
  Without either the volume is refused, as Linux refuses a bad checksum.

  A volume mounted writable from the backup gets the main region
  written back from it (RepairMainBootRegion); the VFS reports which was
  used (TVolume.UsedBackupBootSector).
}
unit FileSystem.ExFat.BootRegion;

{$mode objfpc}
{$pointermath on}

interface

uses
  Io.BlockDevice,
  FileSystem.Types,
  FileSystem.ExFat.Structures;

const
  BootRegionSectors = 12;

type
  TChosenBootRegion = record
    BootSector: TBootSector;
    { Read from the backup region (sectors 12 to 23). }
    IsBackup: Boolean;
  end;

{ The layout the boot sector describes fits together and fits the
  device: sectors of 512 bytes to 4 KiB, clusters up to 32 MiB, cluster
  numbers below the end-of-chain values, a FAT with an entry for every
  cluster, and a cluster heap that ends on the device. }
function BootSectorGeometryIsValid(const BootSector: TBootSector; DeviceBytes: QWord): Boolean;
{ The checksum of a boot region's first eleven sectors. }
function BootRegionChecksum(Region: PByte; BytesPerSector: LongWord): LongWord;
{ Finds a usable boot region (see above): StatusSuccess,
  StatusOutOfMemory or StatusCorrupted. }
function ChooseBootRegion(Device: PBlockDevice; out Chosen: TChosenBootRegion): TFileSystemStatus;
{ Writes the backup region over the main one; the volume's lock held. }
function RepairMainBootRegion(Volume: PVolume; BytesPerSector: LongWord): Boolean;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  Io.BlockCache;

const
  { Clusters 2 .. $FFFFFFF6: from $FFFFFFF7 on, FAT entries mean "bad
    cluster" and "end of chain". }
  MaximumClusterCount = $FFFFFFF5;
  ChecksummedSectors = 11;
  VolumeFlagsOffset = 106;
  PercentInUseOffset = 112;
  SmallestSectorShift = 9;
  LargestSectorShift = 12;

function BootSectorGeometryIsValid(const BootSector: TBootSector; DeviceBytes: QWord): Boolean;
var
  BytesPerSector: QWord;
  BytesPerCluster: QWord;
  HeapEnd: QWord;
begin
  Result := False;
  if (BootSector.BytesPerSectorShift < SmallestSectorShift) or
     (BootSector.BytesPerSectorShift > LargestSectorShift) or
     (BootSector.SectorsPerClusterShift > 25 - BootSector.BytesPerSectorShift) then
    Exit;
  BytesPerSector := QWord(1) shl BootSector.BytesPerSectorShift;
  BytesPerCluster := BytesPerSector shl BootSector.SectorsPerClusterShift;
  if (BootSector.ClusterCount = 0) or (BootSector.ClusterCount > MaximumClusterCount) then
    Exit;
  if QWord(BootSector.FatLength) * BytesPerSector < (QWord(BootSector.ClusterCount) + 2) * 4 then
    Exit;
  if (QWord(BootSector.FatOffset) + BootSector.FatLength) * BytesPerSector > DeviceBytes then
    Exit;
  HeapEnd := QWord(BootSector.ClusterHeapOffset) * BytesPerSector +
    QWord(BootSector.ClusterCount) * BytesPerCluster;
  Result := HeapEnd <= DeviceBytes;
end;

function BootRegionChecksum(Region: PByte; BytesPerSector: LongWord): LongWord;
var
  Index: LongWord;
begin
  Result := 0;
  for Index := 0 to ChecksummedSectors * BytesPerSector - 1 do
  begin
    if (Index = VolumeFlagsOffset) or (Index = VolumeFlagsOffset + 1) or (Index = PercentInUseOffset) then
      Continue;
    Result := ((Result and 1) shl 31) + (Result shr 1) + Region[Index];
  end;
end;

{ The region at Offset: its boot sector usable, of sectors of
  1 shl Shift bytes (any size when Shift is 0), and its checksum right. }
function RegionIsUsable(Device: PBlockDevice; Offset: QWord; Shift: Byte; out BootSector: TBootSector;
  out Status: TFileSystemStatus): Boolean;
var
  Signature: Word;
  BytesPerSector: LongWord;
  Region: PByte;
  Checksum: LongWord;
  Index: LongWord;
  ChecksumSector: PLongWord;
begin
  Result := False;
  Status := StatusCorrupted;
  if not CachedRead(Device, Offset, SizeOf(TBootSector), @BootSector) or
     not CachedRead(Device, Offset + BootSignatureOffset, 2, @Signature) or
     (Signature <> BootSignature) or
     not MemoryIsEqual(@BootSector.FileSystemName[0], PChar(FileSystemNameText), 8) or
     ((Shift <> 0) and (BootSector.BytesPerSectorShift <> Shift)) or
     not BootSectorGeometryIsValid(BootSector, BlockDeviceSizeInBytes(Device)) then
    Exit;
  BytesPerSector := LongWord(1) shl BootSector.BytesPerSectorShift;
  Region := PByte(AllocateKernelMemory(BootRegionSectors * BytesPerSector));
  if Region = nil then
  begin
    Status := StatusOutOfMemory;
    Exit;
  end;
  if CachedRead(Device, Offset, BootRegionSectors * BytesPerSector, Region) then
  begin
    Checksum := BootRegionChecksum(Region, BytesPerSector);
    ChecksumSector := PLongWord(Region + ChecksummedSectors * BytesPerSector);
    Result := True;
    for Index := 0 to BytesPerSector div 4 - 1 do
      if ChecksumSector[Index] <> Checksum then
      begin
        Result := False;
        Break;
      end;
  end;
  FreeKernelMemory(Region);
  if Result then
    Status := StatusSuccess;
end;

function ChooseBootRegion(Device: PBlockDevice; out Chosen: TChosenBootRegion): TFileSystemStatus;
var
  Shift: Byte;
begin
  FillMemory(@Chosen, SizeOf(Chosen), 0);
  if RegionIsUsable(Device, 0, 0, Chosen.BootSector, Result) or (Result = StatusOutOfMemory) then
    Exit;
  for Shift := SmallestSectorShift to LargestSectorShift do
    if RegionIsUsable(Device, QWord(BootRegionSectors) shl Shift, Shift, Chosen.BootSector, Result) then
    begin
      Chosen.IsBackup := True;
      Exit;
    end
    else if Result = StatusOutOfMemory then
      Exit;
  FillMemory(@Chosen, SizeOf(Chosen), 0);
  Result := StatusCorrupted;
end;

function RepairMainBootRegion(Volume: PVolume; BytesPerSector: LongWord): Boolean;
var
  Region: Pointer;
  RegionBytes: LongWord;
begin
  RegionBytes := BootRegionSectors * BytesPerSector;
  Region := AllocateKernelMemory(RegionBytes);
  if Region = nil then
    Exit(False);
  Result := VolumeRead(Volume, RegionBytes, RegionBytes, Region) and VolumeWrite(Volume, 0, RegionBytes, Region);
  FreeKernelMemory(Region);
end;

end.
