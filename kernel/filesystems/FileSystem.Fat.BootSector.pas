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
  The FAT boot sector: checking it, laying the volume out from it, and
  falling back to the backup copy.

  A boot sector is taken only if it looks like one (the 55AA signature,
  a jump, sector and cluster sizes that are powers of two) and the
  layout it describes holds together (GeometryIsConsistent): a damaged
  boot sector is not used just because its signature survived.

  FAT32 keeps a copy of its boot sector in the reserved sectors, at the
  sector BPB_BkBootSec names (6, as every formatter writes it). When the
  main boot sector is not usable the copy is tried: at the sector the
  main one names if that much of it is readable, else at sector 6, for
  each sector size from 512 bytes to 4 KiB (the copy must give the same
  size). The copy must describe a FAT32 volume that fits the device,
  and the device must not carry an ext or exFAT signature instead (a
  FAT32 volume overwritten by another format may keep a stale copy).
  FAT12 and FAT16 keep no copy: a damaged boot sector refuses the volume.

  A volume mounted writable from the copy gets its main boot sector
  written back from it (RepairMainBootSector); the VFS reports which one
  was used (TVolume.UsedBackupBootSector).
}
unit FileSystem.Fat.BootSector;

{$mode objfpc}

interface

uses
  Io.BlockDevice,
  FileSystem.Types,
  FileSystem.Fat.Structures,
  FileSystem.Fat.Volume;

const
  { Clusters 2 .. $0FFFFFF6: from $0FFFFFF7 on, FAT32 entries mean "bad
    cluster" and "end of chain". }
  MaximumFat32Clusters = $0FFFFFF5;
  StandardBackupBootSector = 6;

type
  { The boot sector chosen, and where it was found. }
  TChosenBootSector = record
    BootSector: TBootSector;
    { 0 for the main boot sector, else the backup's sector number. }
    SectorNumber: LongWord;
  end;

{ Finds a usable boot sector (see above): StatusSuccess, StatusIoError
  or StatusCorrupted. }
function ChooseBootSector(Device: PBlockDevice; out Chosen: TChosenBootSector): TFileSystemStatus;
{ Lays the volume out from BootSector into Fat (sizes, offsets, variant,
  mirroring, root); False if the layout does not hold together. }
function LayOutVolume(Fat: PFatVolume; const BootSector: TBootSector; DeviceBytes: QWord): Boolean;
{ Writes the backup boot sector (sector SectorNumber) over the main one;
  the volume's lock held. }
function RepairMainBootSector(Volume: PVolume; SectorNumber: LongWord; BytesPerSector: LongWord): Boolean;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  Io.BlockCache;

const
  ExtMagicOffset = 1080;
  ExtMagic = $EF53;
  ExFatNameOffset = 3;
  ExFatName = 'EXFAT   ';
  SmallestSectorSize = 512;
  LargestSectorSize = 4096;

function IsPowerOfTwo(Value: LongWord): Boolean;
begin
  Result := (Value <> 0) and ((Value and (Value - 1)) = 0);
end;

function ReadBootSectorAt(Device: PBlockDevice; Offset: QWord; out BootSector: TBootSector;
  out Signature: Word): Boolean;
begin
  Result := CachedRead(Device, Offset, SizeOf(TBootSector), @BootSector) and
    CachedRead(Device, Offset + BootSignatureOffset, 2, @Signature);
end;

function BootSectorLooksValid(const BootSector: TBootSector; Signature: Word): Boolean;
begin
  Result := (Signature = BootSignature) and
    ((BootSector.JumpInstruction[0] = $EB) or (BootSector.JumpInstruction[0] = $E9)) and
    (BootSector.BytesPerSector >= SmallestSectorSize) and (BootSector.BytesPerSector <= LargestSectorSize) and
    IsPowerOfTwo(BootSector.BytesPerSector) and
    IsPowerOfTwo(BootSector.SectorsPerCluster) and
    (BootSector.ReservedSectorCount > 0) and
    (BootSector.NumberOfFats > 0) and
    ((BootSector.FatSize16 <> 0) or (BootSector.FatSize32 <> 0)) and
    ((BootSector.TotalSectors16 <> 0) or (BootSector.TotalSectors32 <> 0));
end;

procedure DetermineVariant(Fat: PFatVolume);
begin
  if Fat^.ClusterCount < 4085 then
  begin
    Fat^.Variant := FatVariant12;
    Fat^.EndOfChainMinimum := $FF8;
    Fat^.EndOfChainMarker := $FFF;
  end
  else if Fat^.ClusterCount < 65525 then
  begin
    Fat^.Variant := FatVariant16;
    Fat^.EndOfChainMinimum := $FFF8;
    Fat^.EndOfChainMarker := $FFFF;
  end
  else
  begin
    Fat^.Variant := FatVariant32;
    Fat^.EndOfChainMinimum := $0FFFFFF8;
    Fat^.EndOfChainMarker := $0FFFFFFF;
  end;
end;

{ The allocation table must have an entry for every cluster, FAT32
  cluster numbers must stay below the values that mean "end of chain" or
  "bad", and the active table of a FAT32 volume that does not mirror its
  tables must be one of them. Linux refuses such volumes too. }
function GeometryIsConsistent(Fat: PFatVolume; const BootSector: TBootSector; FatSize: QWord): Boolean;
var
  EntryBytesNeeded: QWord;
  Entries: QWord;
begin
  Entries := QWord(Fat^.ClusterCount) + 2;
  case Fat^.Variant of
    FatVariant12: EntryBytesNeeded := (Entries * 3 + 1) div 2;
    FatVariant16: EntryBytesNeeded := Entries * 2;
  else
    EntryBytesNeeded := Entries * 4;
  end;
  Result := (Fat^.ClusterCount > 0) and (Fat^.ClusterCount <= MaximumFat32Clusters) and
    (FatSize * Fat^.BytesPerSector >= EntryBytesNeeded);
  if Result and (Fat^.Variant = FatVariant32) and ((BootSector.ExtendedFlags and $80) <> 0) then
    Result := (BootSector.ExtendedFlags and $0F) < BootSector.NumberOfFats;
end;

function LayOutVolume(Fat: PFatVolume; const BootSector: TBootSector; DeviceBytes: QWord): Boolean;
var
  FatSize: QWord;
  TotalSectors: QWord;
  RootDirectorySectors: QWord;
  FirstDataSector: QWord;
begin
  if BootSector.FatSize16 <> 0 then
    FatSize := BootSector.FatSize16
  else
    FatSize := BootSector.FatSize32;
  if BootSector.TotalSectors16 <> 0 then
    TotalSectors := BootSector.TotalSectors16
  else
    TotalSectors := BootSector.TotalSectors32;

  Fat^.BytesPerSector := BootSector.BytesPerSector;
  Fat^.BytesPerCluster := Fat^.BytesPerSector * BootSector.SectorsPerCluster;
  Fat^.RootEntryCount := BootSector.RootEntryCount;
  Fat^.NumberOfFats := BootSector.NumberOfFats;
  Fat^.FatSizeInBytes := FatSize * Fat^.BytesPerSector;
  Fat^.FirstFatOffset := QWord(BootSector.ReservedSectorCount) * Fat^.BytesPerSector;
  Fat^.TotalBytes := TotalSectors * Fat^.BytesPerSector;

  RootDirectorySectors := (QWord(BootSector.RootEntryCount) * DirectoryEntrySize +
    Fat^.BytesPerSector - 1) div Fat^.BytesPerSector;
  FirstDataSector := BootSector.ReservedSectorCount + BootSector.NumberOfFats * FatSize +
    RootDirectorySectors;
  if FirstDataSector >= TotalSectors then
    Exit(False);
  Fat^.ClusterCount := LongWord((TotalSectors - FirstDataSector) div BootSector.SectorsPerCluster);
  DetermineVariant(Fat);
  if not GeometryIsConsistent(Fat, BootSector, FatSize) then
    Exit(False);

  { FAT32 may mirror all tables or use just one active table. }
  Fat^.MirrorFats := True;
  Fat^.ActiveFat := 0;
  if (Fat^.Variant = FatVariant32) and ((BootSector.ExtendedFlags and $80) <> 0) then
  begin
    Fat^.MirrorFats := False;
    Fat^.ActiveFat := BootSector.ExtendedFlags and $0F;
  end;
  Fat^.RootDirectoryOffset := Fat^.FirstFatOffset + BootSector.NumberOfFats * Fat^.FatSizeInBytes;
  Fat^.DataOffset := FirstDataSector * Fat^.BytesPerSector;
  Fat^.RootCluster := BootSector.RootCluster;
  Fat^.FileSystemInformationOffset := 0;
  if Fat^.Variant = FatVariant32 then
  begin
    if BootSector.FileSystemInformationSector <> 0 then
      Fat^.FileSystemInformationOffset := QWord(BootSector.FileSystemInformationSector) *
        Fat^.BytesPerSector;
    if not IsValidDataCluster(Fat, Fat^.RootCluster) then
      Exit(False);
  end;
  { DeviceBytes 0: not known (the probe of a device without a size). }
  Result := (DeviceBytes = 0) or (Fat^.TotalBytes <= DeviceBytes);
end;

{ The boot sector at Offset is usable, and describes Variant32 if
  MustBeFat32. }
function BootSectorIsUsable(Device: PBlockDevice; Offset: QWord; MustBeFat32: Boolean;
  out BootSector: TBootSector): Boolean;
var
  Signature: Word;
  Layout: TFatVolume;
begin
  Result := False;
  if not ReadBootSectorAt(Device, Offset, BootSector, Signature) or
     not BootSectorLooksValid(BootSector, Signature) then
    Exit;
  FillMemory(@Layout, SizeOf(Layout), 0);
  { The main boot sector is held to the device size only where a copy
    would be: a FAT that claims more than its partition has long been
    mounted as it is. }
  if MustBeFat32 then
    Result := LayOutVolume(@Layout, BootSector, BlockDeviceSizeInBytes(Device)) and
      (Layout.Variant = FatVariant32)
  else
    Result := LayOutVolume(@Layout, BootSector, 0);
end;

{ Another format's signature is on the device (where a copy would be
  stale). }
function DeviceHoldsOtherFormat(Device: PBlockDevice): Boolean;
var
  ExtMagicValue: Word;
  Name: array[0..7] of Char;
begin
  Result := (CachedRead(Device, ExtMagicOffset, 2, @ExtMagicValue) and (ExtMagicValue = ExtMagic)) or
    (CachedRead(Device, ExFatNameOffset, 8, @Name[0]) and MemoryIsEqual(@Name[0], PChar(ExFatName), 8));
end;

function TryBackup(Device: PBlockDevice; SectorNumber: LongWord; var Chosen: TChosenBootSector): Boolean;
var
  SectorSize: LongWord;
begin
  Result := False;
  if SectorNumber = 0 then
    Exit;
  SectorSize := SmallestSectorSize;
  while SectorSize <= LargestSectorSize do
  begin
    if BootSectorIsUsable(Device, QWord(SectorNumber) * SectorSize, True, Chosen.BootSector) and
       (Chosen.BootSector.BytesPerSector = SectorSize) and
       (Chosen.BootSector.BackupBootSector = SectorNumber) and
       (SectorNumber < Chosen.BootSector.ReservedSectorCount) then
    begin
      Chosen.SectorNumber := SectorNumber;
      Exit(True);
    end;
    SectorSize := SectorSize * 2;
  end;
end;

function ChooseBootSector(Device: PBlockDevice; out Chosen: TChosenBootSector): TFileSystemStatus;
var
  Main: TBootSector;
  Signature: Word;
  NamedBackup: LongWord;
begin
  FillMemory(@Chosen, SizeOf(Chosen), 0);
  if BootSectorIsUsable(Device, 0, False, Chosen.BootSector) then
    Exit(StatusSuccess);
  if not ReadBootSectorAt(Device, 0, Main, Signature) then
    Exit(StatusIoError);
  if DeviceHoldsOtherFormat(Device) then
    Exit(StatusCorrupted);
  { The sector the main boot sector names, if it names a plausible one. }
  NamedBackup := 0;
  if (Main.FatSize16 = 0) and (Main.BackupBootSector <> StandardBackupBootSector) and
     (Main.BackupBootSector < 32) then
    NamedBackup := Main.BackupBootSector;
  if TryBackup(Device, NamedBackup, Chosen) or TryBackup(Device, StandardBackupBootSector, Chosen) then
    Exit(StatusSuccess);
  FillMemory(@Chosen, SizeOf(Chosen), 0);
  Result := StatusCorrupted;
end;

function RepairMainBootSector(Volume: PVolume; SectorNumber: LongWord; BytesPerSector: LongWord): Boolean;
var
  Sector: Pointer;
begin
  Sector := AllocateKernelMemory(BytesPerSector);
  if Sector = nil then
    Exit(False);
  Result := VolumeRead(Volume, QWord(SectorNumber) * BytesPerSector, BytesPerSector, Sector) and
    VolumeWrite(Volume, 0, BytesPerSector, Sector);
  FreeKernelMemory(Sector);
end;

end.
